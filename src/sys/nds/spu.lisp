;;;; spu.lisp - the sound hardware: sixteen channels (PCM8, PCM16, IMA-ADPCM, six square waves, two noise channels), the mixer, the output to the host.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2016-2026 melonDS team
;;;; Copyright 2026 the ScarletNX contributors
;;;;
;;;; A port of [SCARLETNX-NDS] src/nds/audio/spu.c, which follows melonDS's
;;;; SPU.cpp at 497aa6c (GPL-3.0-or-later); the register layout is GBATEK's
;;;; "DS Sound" *(unverified)*. The registers (04000400h-0400051Fh) are the
;;;; ARM7's: the ARM9 cannot reach them, the ARM7's side (the HLE sound
;;;; driver, arm7/sound.lisp) writes them through SPU-READ and SPU-WRITE.
;;;;
;;;; Per channel (04000400h + 10h n): SOUNDCNT (bits 0-6 the volume, 8-9 its
;;;; divider 1, 2, 4, 16, 16-22 the pan, 24-26 a square wave's duty, 27-28 the
;;;; repeat: 1 loop, 2 once; 29-30 the format: PCM8, PCM16, IMA-ADPCM, PSG or
;;;; noise; 31 on), the source (in main memory), the timer (the low half of
;;;; +8: the sample's period, 10000h - n in 16.756 MHz cycles) and the loop's
;;;; start (its high half, in words), the length after the loop (+0Ch, in
;;;; words). SOUNDCNT (04000500h): the master volume, 8-9 the left output's source
;;;; and 10-11 the right's (0 that side of the mixer, 1 channel 1, 2 channel 3,
;;;; 3 their sum, each panned to the side as in the mixer), bits 12 and 13
;;;; channels 1 and 3 kept out of the mixer, 15 on. SOUNDBIAS: kept.
;;;;
;;;; The two capture units (SNDCAPCNT 04000508h, a byte each: bit 2 once, else
;;;; again from the start, 3 PCM8, else PCM16, 7 on, cleared at the end of one
;;;; that runs once) write the mixer's left (unit 0) and right (unit 1) side,
;;;; before the master volume, to memory as the ARM7 sees it: the address at
;;;; 04000510h + 8k, the length in words at 04000514h + 8k (0 is 1), a sample
;;;; each time channel 1's or 3's timer runs out (their +8's low half). The
;;;; facts are melonDS's SPUCaptureUnit. A program that plays the buffer on
;;;; those channels while it is captured hears the samples of one buffer
;;;; before: melonDS's channels read their memory ahead. Here they read it as
;;;; they play, so a unit writes 16 bytes once 32 wait, behind the channel that
;;;; follows it. Bit 1, the source a channel instead of the mixer, and bit 0,
;;;; its sum, are not described, by melonDS either: said once, the mixer is
;;;; captured. SOUNDCNT's output source does not change what the units take.
;;;;
;;;; The mix is a sample every 1024 bus cycles (32728.5 Hz): each channel's
;;;; timer runs 512 of its cycles a sample, the channels' samples are panned,
;;;; summed, scaled by the master volume and clamped to 16 bits. The mix runs
;;;; up to the board's time before each register write (what played until
;;;; then is mixed as it was) and at each frame's end. It goes to the host as
;;;; the other machines' sound does (host-audio-block, host-audio-period,
;;;; src/lib/hosts.lisp, as src/sys/n64/interfaces.lisp sends it): 48 kHz stereo f32
;;;; frames, 256 a block, each mix sample repeated as the rates' ratio says
;;;; (the nearest one; no filter).

(in-package :sys.nds)

(defconstant +spu-sample-cycles+ 1024)
;; 48000 Hz over 32728.5 Hz in 16.16: the output frames of one mixed sample
(defconstant +spu-step+ (floor (* 48000 65536 +spu-sample-cycles+) +bus-hz+))

(defmacro def16 (name init) `(defparameter ,name (make-array 16 :element-type 'u32 :initial-element ,init)))

(declaim (type (simple-array u32 (16)) *ch-cnt* *ch-src* *ch-loop* *ch-len* *ch-reload* *ch-timer* *ch-noise*
               *ch-byte* *ch-keyon* *ch-vol* *ch-shift* *ch-pan*)
         (type (simple-array s32 (16)) *ch-pos* *ch-cur* *ch-adv* *ch-adi* *ch-adlv* *ch-adli*)
         (type (simple-array u8 (2)) *cap-cnt*) (type (simple-array u32 (2)) *cap-to* *cap-len* *cap-timer* *cap-pos* *cap-out* *cap-word* *cap-n*)
         (type (simple-array u32 (16)) *cap-wait*)
         (type u16 *soundcnt* *soundbias*) (type u64 *spu-mixed-to* *spu-samples* *spu-periods*)
         (type u32 *spu-out-buf* *spu-out-n* *spu-acc*) (type u8 *audio-on*))
(def16 *ch-cnt* 0)
(def16 *ch-src* 0)
(def16 *ch-loop* 0)                      ; the loop's start, bytes
(def16 *ch-len* 0)                       ; the length after it, bytes
(def16 *ch-reload* 0)
(def16 *ch-timer* 0)
(def16 *ch-noise* #x7FFF)
(def16 *ch-byte* 0)                      ; ADPCM: the byte being read
(def16 *ch-keyon* 0)
(def16 *ch-vol* 0)
(def16 *ch-shift* 0)
(def16 *ch-pan* 0)
(defmacro defs16 (name) `(defparameter ,name (make-array 16 :element-type 's32 :initial-element 0)))
(defs16 *ch-pos*)
(defs16 *ch-cur*)                        ; the current sample
(defs16 *ch-adv*)                        ; ADPCM: the value, its index, at the loop's start
(defs16 *ch-adi*)
(defs16 *ch-adlv*)
(defs16 *ch-adli*)
(defparameter *cap-cnt* (make-array 2 :element-type 'u8 :initial-element 0))
(defparameter *cap-to* (make-array 2 :element-type 'u32 :initial-element 0))
(defparameter *cap-len* (make-array 2 :element-type 'u32 :initial-element 0))
(defparameter *cap-timer* (make-array 2 :element-type 'u32 :initial-element 0))
(defparameter *cap-pos* (make-array 2 :element-type 'u32 :initial-element 0))    ; the next sample's byte
(defparameter *cap-out* (make-array 2 :element-type 'u32 :initial-element 0))    ; the next word written's byte
(defparameter *cap-word* (make-array 2 :element-type 'u32 :initial-element 0))   ; the word being filled
(defparameter *cap-n* (make-array 2 :element-type 'u32 :initial-element 0))      ; the words that wait
(defparameter *cap-wait* (make-array 16 :element-type 'u32 :initial-element 0))  ; they, 8 a unit, the oldest first
(defparameter *soundcnt* 0)
(defparameter *soundbias* #x200)
(defparameter *spu-mixed-to* 0)          ; the bus cycle the mix reached
(defparameter *spu-samples* 0)
(defparameter *spu-periods* 0)
(defparameter *spu-out-buf* 0)           ; staging: a block of 256 frames, f32 stereo
(defparameter *spu-out-n* 0)
(defparameter *spu-acc* 0)
(defparameter *audio-on* 1)

(defun adpcm-step (i)
  "the IMA-ADPCM step of index I (0-88)"
  (declare (type u32 i))
  ;; [SCARLETNX-NDS] spu.c's adpcm_table, the IMA ADPCM steps
  (case i
    (0 7) (1 8) (2 9) (3 10) (4 11) (5 12) (6 13) (7 14) (8 16) (9 17) (10 19) (11 21) (12 23)
    (13 25) (14 28) (15 31) (16 34) (17 37) (18 41) (19 45) (20 50) (21 55) (22 60) (23 66) (24 73) (25 80)
    (26 88) (27 97) (28 107) (29 118) (30 130) (31 143) (32 157) (33 173) (34 190) (35 209) (36 230) (37 253) (38 279)
    (39 307) (40 337) (41 371) (42 408) (43 449) (44 494) (45 544) (46 598) (47 658) (48 724) (49 796) (50 876) (51 963)
    (52 1060) (53 1166) (54 1282) (55 1411) (56 1552) (57 1707) (58 1878) (59 2066) (60 2272) (61 2499) (62 2749)
    (63 3024) (64 3327) (65 3660) (66 4026) (67 4428) (68 4871) (69 5358) (70 5894) (71 6484) (72 7132) (73 7845)
    (74 8630) (75 9493) (76 10442) (77 11487) (78 12635) (79 13899) (80 15289) (81 16818) (82 18500) (83 20350)
    (84 22385) (85 24623) (86 27086) (87 29794) (t 32767)))

(defmacro snd8 (a) `(mem-read 8 (main-at ,a)))

(defun spu-start (i)
  (declare (type u32 i))
  (setf (aref *ch-timer* i) (aref *ch-reload* i)
        (aref *ch-pos* i) (if (= (ldb (byte 2 29) (aref *ch-cnt* i)) 3) -1 -3)
        (aref *ch-noise* i) #x7FFF
        (aref *ch-cur* i) 0)
  nil)

(defun spu-stop (i) (declare (type u32 i)) (setf (aref *ch-cur* i) 0 (aref *ch-cnt* i) (logand (aref *ch-cnt* i) #x7FFFFFFF)) nil)

(defun spu-next (i fmt)
  "channel I's next sample in format FMT"
  (declare (type u32 i fmt))
  (let ((rep (ldb (byte 2 27) (aref *ch-cnt* i))) (end (+ (aref *ch-loop* i) (aref *ch-len* i))) (src (aref *ch-src* i)))
    (declare (type u32 rep end src))
    (setf (aref *ch-pos* i) (+ (aref *ch-pos* i) 1))
    (cond
      ((= fmt 3)
       (cond ((>= i 14)
              (setf (aref *ch-pos* i) (- (aref *ch-pos* i) 1))
              (if (logbitp 0 (aref *ch-noise* i))
                  (setf (aref *ch-noise* i) (logxor (ash (aref *ch-noise* i) -1) #x6000) (aref *ch-cur* i) -32767)
                  (setf (aref *ch-noise* i) (ash (aref *ch-noise* i) -1) (aref *ch-cur* i) 32767)))
             ((>= i 8)
              (let* ((duty (ldb (byte 3 24) (aref *ch-cnt* i))) (high (if (= duty 7) 8 (- 7 duty))))
                (setf (aref *ch-cur* i) (if (>= (logand (aref *ch-pos* i) 7) high) 32767 -32767))))
             (t (setf (aref *ch-cur* i) 0))))
      ((< fmt 2)
       (unless (< (aref *ch-pos* i) 0)
         (let ((stopped 0))
           (declare (type u8 stopped))
           (when (>= (if (= fmt 1) (ash (aref *ch-pos* i) 1) (aref *ch-pos* i)) end)
             (cond ((logbitp 0 rep)
                    (setf (aref *ch-pos* i) (if (= fmt 1) (ash (aref *ch-loop* i) -1) (aref *ch-loop* i))))
                   ((logbitp 1 rep) (spu-stop i) (setq stopped 1))))
           (when (= stopped 0)
             (if (= fmt 1)
                 (let ((a (+ src (ash (aref *ch-pos* i) 1))))
                   (setf (aref *ch-cur* i) (sext 16 (logior (snd8 a) (ash (snd8 (+ a 1)) 8)))))
                 (setf (aref *ch-cur* i) (* 256 (sext 8 (snd8 (+ src (aref *ch-pos* i)))))))))))
      ((< (aref *ch-pos* i) 8)
       (when (= (aref *ch-pos* i) 0)
         (setf (aref *ch-adv* i) (sext 16 (logior (snd8 src) (ash (snd8 (+ src 1)) 8)))
               (aref *ch-adi* i) (min 88 (logand (snd8 (+ src 2)) #x7F)))
         (setf (aref *ch-adlv* i) (aref *ch-adv* i) (aref *ch-adli* i) (aref *ch-adi* i))))
      ((>= (ash (aref *ch-pos* i) -1) end)
       (cond ((logbitp 0 rep)
              (setf (aref *ch-pos* i) (ash (aref *ch-loop* i) 1)
                    (aref *ch-adv* i) (aref *ch-adlv* i) (aref *ch-adi* i) (aref *ch-adli* i)
                    (aref *ch-byte* i) (snd8 (+ src (aref *ch-loop* i))))
              (setf (aref *ch-cur* i) (aref *ch-adv* i)))
             ((logbitp 1 rep) (spu-stop i))
             (t (setf (aref *ch-cur* i) (aref *ch-adv* i)))))
      (t
       (if (logbitp 0 (aref *ch-pos* i))
           (setf (aref *ch-byte* i) (ash (aref *ch-byte* i) -4))
           (setf (aref *ch-byte* i) (snd8 (+ src (ash (aref *ch-pos* i) -1)))))
       (let* ((b (aref *ch-byte* i)) (step (adpcm-step (aref *ch-adi* i))) (diff (ash step -3)))
         (declare (type u32 b step) (type s32 diff))
         (when (logbitp 0 b) (setq diff (+ diff (ash step -2))))
         (when (logbitp 1 b) (setq diff (+ diff (ash step -1))))
         (when (logbitp 2 b) (setq diff (+ diff step)))
         (setf (aref *ch-adv* i) (if (logbitp 3 b)
                                     (max -32767 (- (aref *ch-adv* i) diff))
                                     (min 32767 (+ (aref *ch-adv* i) diff))))
         (setf (aref *ch-adi* i) (min 88 (max 0 (+ (aref *ch-adi* i) (case (logand b 7) (4 2) (5 4) (6 6) (7 8) (t -1))))))
         (when (= (aref *ch-pos* i) (ash (aref *ch-loop* i) 1))
           (setf (aref *ch-adlv* i) (aref *ch-adv* i) (aref *ch-adli* i) (aref *ch-adi* i))))
       (setf (aref *ch-cur* i) (aref *ch-adv* i)))))
  nil)

(defun spu-channel (i)
  "channel I's output for one mixed sample: 512 of its timer's cycles"
  (declare (type u32 i))
  (let ((fmt (ldb (byte 2 29) (aref *ch-cnt* i))))
    (declare (type u32 fmt))
    (if (or (not (logbitp 31 (aref *ch-cnt* i))) (and (< fmt 3) (< (+ (aref *ch-len* i) (aref *ch-loop* i)) 16)))
        0
        (progn
          (when (= (aref *ch-keyon* i) 1) (spu-start i) (setf (aref *ch-keyon* i) 0))
          (setf (aref *ch-timer* i) (+ (aref *ch-timer* i) 512))
          (loop while (and (/= (ash (aref *ch-timer* i) -16) 0) (logbitp 31 (aref *ch-cnt* i)))
                do (setf (aref *ch-timer* i) (+ (aref *ch-reload* i) (- (aref *ch-timer* i) #x10000)))
                   (spu-next i fmt))
          (* (aref *ch-cur* i) (ash 1 (aref *ch-shift* i)) (aref *ch-vol* i))))))

(defun spu-out (l r)
  "a mixed sample (16 bits each side) to the host's 48 kHz blocks"
  (declare (type s32 l r))
  (setq *spu-acc* (+ *spu-acc* +spu-step+))
  (loop while (>= *spu-acc* #x10000)
        do (setq *spu-acc* (- *spu-acc* #x10000))
           (let ((ea (+ *spu-out-buf* (* 8 *spu-out-n*))))
             (mem-write 32 ea (f32-bits (/ (float l 1.0) 32768.0)))
             (mem-write 32 (+ ea 4) (f32-bits (/ (float r 1.0) 32768.0))))
           (setq *spu-out-n* (+ *spu-out-n* 1))
           (when (>= *spu-out-n* 256)
             (host-audio-block 0 *spu-out-buf* 2 #x3F800000)
             (host-audio-period *spu-periods*)
             (setq *spu-periods* (+ *spu-periods* 1) *spu-out-n* 0)))
  nil)

;;; ---- the capture units ------------------------------------------------------------------------------------

(defun cap-bytes (k) (declare (type u32 k)) (* 4 (max 1 (aref *cap-len* k))))

(defun cap-flush (k count)
  "the COUNT oldest words of unit K to memory"
  (declare (type u32 k count))
  (let ((n (aref *cap-n* k)) (at (* 8 k)))
    (declare (type u32 n at))
    (dotimes (i count)
      (let ((g (mem7-addr (wrap 32 (+ (aref *cap-to* k) (aref *cap-out* k))))))
        (plain-write 32 g (aref *cap-wait* (+ at i))))
      (setf (aref *cap-out* k) (+ (aref *cap-out* k) 4))
      (when (>= (aref *cap-out* k) (cap-bytes k)) (setf (aref *cap-out* k) 0)))
    (loop for i from count below n do (setf (aref *cap-wait* (- (+ at i) count)) (aref *cap-wait* (+ at i))))
    (setf (aref *cap-n* k) (- n count)))
  nil)

(defun cap-sample (k v)
  "the 16-bit sample V into unit K's buffer"
  (declare (type u32 k) (type s32 v))
  (let* ((pcm8 (logbitp 3 (aref *cap-cnt* k))) (pos (aref *cap-pos* k)) (sh (* 8 (logand pos 3)))
         (bits (if pcm8 (logand (ash v -8) #xFF) (logand v #xFFFF))))
    (declare (type u32 pos sh bits))
    (setf (aref *cap-word* k) (logior (aref *cap-word* k) (wrap 32 (ash bits sh))))
    (setq pos (+ pos (if pcm8 1 2)))
    (when (= (logand pos 3) 0)
      (setf (aref *cap-wait* (+ (* 8 k) (aref *cap-n* k))) (aref *cap-word* k) (aref *cap-word* k) 0)
      (setf (aref *cap-n* k) (+ (aref *cap-n* k) 1))
      (when (= (aref *cap-n* k) 8) (cap-flush k 4)))
    (when (>= pos (cap-bytes k))
      (setq pos 0)
      (when (logbitp 2 (aref *cap-cnt* k))
        (cap-flush k (aref *cap-n* k))
        (setf (aref *cap-cnt* k) (logand (aref *cap-cnt* k) #x7F))))
    (setf (aref *cap-pos* k) pos))
  nil)

(defun cap-run (k v)
  "unit K over one mixed sample, V its side of the mixer: 512 of its timer's cycles"
  (declare (type u32 k) (type s32 v))
  (setf (aref *cap-timer* k) (+ (aref *cap-timer* k) 512))
  (loop while (and (/= (ash (aref *cap-timer* k) -16) 0) (logbitp 7 (aref *cap-cnt* k)))
        do (setf (aref *cap-timer* k) (+ (aref *ch-reload* (+ 1 (* 2 k))) (- (aref *cap-timer* k) #x10000)))
           (cap-sample k v))
  nil)

(defun cap-cnt-set (k v)
  "unit K's control: one turned on starts"
  (declare (type u32 k v))
  (when (and (logbitp 7 v) (not (logbitp 7 (aref *cap-cnt* k))))
    (setf (aref *cap-timer* k) (aref *ch-reload* (+ 1 (* 2 k)))
          (aref *cap-pos* k) 0 (aref *cap-out* k) 0 (aref *cap-word* k) 0 (aref *cap-n* k) 0)
    (when (and (/= (logand v 3) 0) (once 53))
      (say 0 "spu: a capture unit asks for a channel's samples (bits 0-1), not described: it takes the mixer's")))
  (setf (aref *cap-cnt* k) (logand v (if (logbitp 7 v) #x8F #x8E)))
  nil)

(defun spu-side (source mix one three)
  "one side of the output by SOURCE (SOUNDCNT's two bits for it): the MIX, or channels 1 and 3's shares of that side"
  (declare (type u32 source) (type s64 mix one three))
  (case source (0 mix) (1 one) (2 three) (t (+ one three))))

(defun spu-run ()
  "the samples up to the board's time now, mixed and sent"
  (loop while (>= (- *cycles* *spu-mixed-to*) +spu-sample-cycles+)
        do (setq *spu-mixed-to* (+ *spu-mixed-to* +spu-sample-cycles+) *spu-samples* (+ *spu-samples* 1))
           (let ((left 0) (right 0) (one 0) (three 0))
             (declare (type s64 left right one three))
             (when (logbitp 15 *soundcnt*)
               (dotimes (i 16)
                 (let ((v (spu-channel i)))
                   (declare (type s64 v))
                   (cond ((= i 1) (setq one v)) ((= i 3) (setq three v)))
                   (unless (or (and (= i 1) (logbitp 12 *soundcnt*)) (and (= i 3) (logbitp 13 *soundcnt*)))
                     (setq left (+ left (ash (* v (- 128 (aref *ch-pan* i))) -10))
                           right (+ right (ash (* v (aref *ch-pan* i)) -10))))))
               (when (logbitp 7 (aref *cap-cnt* 0)) (cap-run 0 (max -32768 (min 32767 (ash left -8)))))
               (when (logbitp 7 (aref *cap-cnt* 1)) (cap-run 1 (max -32768 (min 32767 (ash right -8)))))
               (let ((pan1 (aref *ch-pan* 1)) (pan3 (aref *ch-pan* 3)))
                 (declare (type u32 pan1 pan3))
                 (setq left (spu-side (ldb (byte 2 8) *soundcnt*) left
                                      (ash (* one (- 128 pan1)) -10) (ash (* three (- 128 pan3)) -10))
                       right (spu-side (ldb (byte 2 10) *soundcnt*) right
                                       (ash (* one pan1) -10) (ash (* three pan3) -10)))))
             (let ((master (if (= (logand *soundcnt* #x7F) 127) 128 (logand *soundcnt* #x7F))))
               (setq left (max -32768 (min 32767 (ash (ash (* left master) -7) -8)))
                     right (max -32768 (min 32767 (ash (ash (* right master) -7) -8)))))
             (when (= *audio-on* 1) (spu-out left right))))
  nil)

(defun ch-cnt-set (i v)
  (declare (type u32 i v))
  (let ((old (aref *ch-cnt* i)) (c (logand v #xFF7F837F)))
    (declare (type u32 old c))
    (setf (aref *ch-cnt* i) c
          (aref *ch-vol* i) (if (= (logand c #x7F) 127) 128 (logand c #x7F))
          (aref *ch-shift* i) (case (ldb (byte 2 8) c) (0 4) (1 3) (2 2) (t 0))
          (aref *ch-pan* i) (if (= (ldb (byte 7 16) c) 127) 128 (ldb (byte 7 16) c)))
    (when (and (logbitp 31 v) (not (logbitp 31 old))) (setf (aref *ch-keyon* i) 1)))
  nil)

(defun spu-read (width a)
  "WIDTH bits of the sound register at A"
  (declare (type u8 width) (type u32 a))
  ;; a program waits for a capture unit's end here: the mix up to now
  (when (= (logand a #xFFC) #x508) (spu-run))
  (let* ((off (logand a #xFFF)) (w (logand off #xFFC))
         (v (cond ((and (>= off #x400) (< off #x500)) (if (= (logand off #xC) 0) (aref *ch-cnt* (ldb (byte 4 4) off)) 0))
                  ((= w #x500) *soundcnt*)
                  ((= w #x504) *soundbias*)
                  ((= w #x508) (logior (aref *cap-cnt* 0) (ash (aref *cap-cnt* 1) 8)))
                  ((or (= w #x510) (= w #x518)) (aref *cap-to* (ldb (byte 1 3) off)))
                  (t 0)))
         (s (ash v (- (* 8 (logand off 3))))))
    (declare (type u32 v s))
    (case width (8 (logand s #xFF)) (16 (logand s #xFFFF)) (t s))))

(defun spu-write (width a value)
  "WIDTH bits of VALUE to the sound register at A"
  (declare (type u8 width) (type u32 a value))
  (let* ((off (logand a #xFFF)) (sh (* 8 (logand off 3)))
         (mask (wrap 32 (ash (case width (8 #xFF) (16 #xFFFF) (t #xFFFFFFFF)) sh)))
         (v (logand (wrap 32 (ash value sh)) mask)) (w (logand off #xFFC)))
    (declare (type u32 sh mask v w))
    (spu-run)
    (cond ((and (>= off #x400) (< off #x500))
           (let ((i (ldb (byte 4 4) off)))
             (case (logand off #xC)
               (0 (ch-cnt-set i (logior (logand (aref *ch-cnt* i) (lognot mask)) v)))
               (4 (setf (aref *ch-src* i) (logand (logior (logand (aref *ch-src* i) (lognot mask)) v) #x07FFFFFC)))
               (8 (let ((both (logior (logand (logior (ash (ash (aref *ch-loop* i) -2) 16) (aref *ch-reload* i))
                                              (lognot mask))
                                      v)))
                    (declare (type u32 both))
                    (setf (aref *ch-reload* i) (ldb (byte 16 0) both) (aref *ch-loop* i) (ash (ash both -16) 2))))
               (t (setf (aref *ch-len* i)
                        (ash (logand (logior (logand (ash (aref *ch-len* i) -2) (lognot mask)) v) #x003FFFFF) 2))))))
          ((= w #x500) (setq *soundcnt* (logand (logior (logand *soundcnt* (lognot mask)) v) #xBF7F)))
          ((= w #x504) (setq *soundbias* (logand (logior (logand *soundbias* (lognot mask)) v) #x3FF)))
          ((= w #x508)
           (when (/= (logand mask #xFF) 0) (cap-cnt-set 0 (logand v #xFF)))
           (when (/= (logand mask #xFF00) 0) (cap-cnt-set 1 (logand (ash v -8) #xFF))))
          ((or (= w #x510) (= w #x518))
           (let ((k (ldb (byte 1 3) off)))
             (setf (aref *cap-to* k) (logand (logior (logand (aref *cap-to* k) (lognot mask)) v) #x07FFFFFC))))
          ((or (= w #x514) (= w #x51C)) (setf (aref *cap-len* (ldb (byte 1 3) off)) (logand v #xFFFF)))
          (t nil)))
  nil)

(defun spu-playing-p (i)
  "is channel I on?"
  (declare (type u32 i))
  (logbitp 31 (aref *ch-cnt* i)))

(defun spu-reset ()
  (dotimes (i 16)
    (setf (aref *ch-cnt* i) 0 (aref *ch-src* i) 0 (aref *ch-loop* i) 0 (aref *ch-len* i) 0 (aref *ch-reload* i) 0
          (aref *ch-timer* i) 0 (aref *ch-noise* i) #x7FFF (aref *ch-byte* i) 0 (aref *ch-keyon* i) 0
          (aref *ch-vol* i) 0 (aref *ch-shift* i) 4 (aref *ch-pan* i) 0 (aref *ch-pos* i) 0 (aref *ch-cur* i) 0
          (aref *ch-adv* i) 0 (aref *ch-adi* i) 0 (aref *ch-adlv* i) 0 (aref *ch-adli* i) 0))
  (dotimes (k 2) (setf (aref *cap-cnt* k) 0 (aref *cap-to* k) 0 (aref *cap-len* k) 0 (aref *cap-timer* k) 0
                        (aref *cap-pos* k) 0 (aref *cap-out* k) 0 (aref *cap-word* k) 0 (aref *cap-n* k) 0))
  (dotimes (i 16) (setf (aref *cap-wait* i) 0))
  (setq *soundcnt* 0 *soundbias* #x200 *spu-mixed-to* *cycles* *spu-samples* 0 *spu-out-n* 0 *spu-acc* 0)
  (when (= *spu-out-buf* 0) (setq *spu-out-buf* (stage-alloc 2048)))
  nil)
