;;;; ym.lisp - the Mega Drive's YM2612: status register, timers A and B, 6-channel 4-op FM synthesis,
;;;;           Channel 3 special mode, LFO (AM/PM), SSG-EG, DAC and 48 kHz stereo mixer.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [GENSOFT] "Sound", [NEMESIS-YM2612], [SPRITESMIND] YM2612 hardware notes:
;;;; the YM2612 sits at A04000h-A04003h (Z80 4000h-4003h): address and data
;;;; ports for Part I (channels 0-2, global regs 22h-2Bh) and Part II
;;;; (channels 3-5).
;;;;
;;;; Timers A and B: one YM2612 FM sample is 144 of its clocks (1008 master
;;;; clocks); Timer A overflows every (1024 - N) x 1008 master clocks,
;;;; Timer B every (256 - N) x 16 x 1008 master clocks.
;;;;
;;;; Phase generator: 20-bit accumulator per operator, base frequency
;;;; ((fnum << block) >> 1) with 5-bit keycode, DT1 detune (4 x 32 table),
;;;; LFO PM modulation, and MUL (0 -> 0.5x, 1..15 -> 1..15x). Channel 3
;;;; (index 2) supports per-operator frequencies in regs A8h-AEh when reg 27h
;;;; bits 7-6 are non-zero.
;;;;
;;;; Envelope generator: clocked every 3 FM samples with a 12-bit counter,
;;;; rate-shift divider, 64 x 8 attenuation increment pattern table, KSR from
;;;; keycode and RS, exponential attack (~eg * inc >> 4), linear decay /
;;;; sustain / release, and SSG-EG (90h).
;;;;
;;;; Modulation & mixer: 14-bit signed operator outputs (-8191..+8191),
;;;; phase modulation input (mod >> 1), op0 feedback ((fb0 + fb1) >> (10-fb)),
;;;; all 8 FM algorithms, L/R panning, LFO AM (22h/B4h/60h), Channel 6 DAC
;;;; (2Ah/2Bh), and 48 kHz stereo mixing with the SN76489 PSG (psg.lisp).

(in-package :sys.md)

(defconstant +ym-sample-clocks+ 1008)   ; master clocks per YM2612 FM sample (144 * 7)

;; Compile-time sine (1024 entries, 14-bit signed -8191..+8191) and exp attenuation tables (1024 entries, 0..4096)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun make-ym-sin-list ()
    (loop for i below 1024
          collect (round (* 8191.0d0 (sin (/ (* 6.283185307179586d0 i) 1024.0d0))))))
  (defun make-ym-exp-list ()
    (loop for i below 1024
          collect (if (>= i 1000) 0 (round (* 4096.0d0 (expt 2.0d0 (/ (- i) 64.0d0)))))))
  ;; Exact Nemesis/YM2612 64 x 8 EG attenuation increment table (flattened to 512 entries)
  (defun make-ym-eg-inc-list ()
    (let ((rows '((0 0 0 0 0 0 0 0)       ; 0..1: silent/stopped
                  (0 1 0 1 0 1 0 1)       ; q=0
                  (0 1 0 1 1 1 0 1)       ; q=1
                  (0 1 1 1 0 1 1 1)       ; q=2
                  (0 1 1 1 1 1 1 1)       ; q=3
                  (1 1 1 1 1 1 1 1)       ; 48
                  (1 1 1 2 1 1 1 2)       ; 49
                  (1 2 1 2 1 2 1 2)       ; 50
                  (1 2 2 2 1 2 2 2)       ; 51
                  (2 2 2 2 2 2 2 2)       ; 52
                  (2 2 2 4 2 2 2 4)       ; 53
                  (2 4 2 4 2 4 2 4)       ; 54
                  (2 4 4 4 2 4 4 4)       ; 55
                  (4 4 4 4 4 4 4 4)       ; 56
                  (4 4 4 8 4 4 4 8)       ; 57
                  (4 8 4 8 4 8 4 8)       ; 58
                  (4 8 8 8 4 8 8 8)       ; 59
                  (8 8 8 8 8 8 8 8))))    ; 60..63
      (loop for r below 64
            append (cond ((< r 2) (nth 0 rows))
                         ((< r 4) (nth 1 rows))
                         ((< r 48) (nth (+ 1 (logand r 3)) rows))
                         ((< r 60) (nth (+ 5 (- r 48)) rows))
                         (t (nth 17 rows)))))))

(defmacro define-ym-tables ()
  `(progn
     (declaim (type (simple-array (signed-byte 16) (1024)) *ym-sin*)
              (type (simple-array (unsigned-byte 16) (1024)) *ym-exp*)
              (type (simple-array (unsigned-byte 8) (512)) *ym-eg-inc*))
     (defparameter *ym-sin*
       (make-array 1024 :element-type '(signed-byte 16) :initial-contents ',(make-ym-sin-list)))
     (defparameter *ym-exp*
       (make-array 1024 :element-type '(unsigned-byte 16) :initial-contents ',(make-ym-exp-list)))
     (defparameter *ym-eg-inc*
       (make-array 512 :element-type '(unsigned-byte 8) :initial-contents ',(make-ym-eg-inc-list)))))

(define-ym-tables)

;; Keycode low 2 bits from top 4 bits of 11-bit F-number [NEMESIS-YM2612]
(declaim (type (simple-array (unsigned-byte 8) (16)) *ym-kc-tab*)
         (type (simple-array (unsigned-byte 8) (128)) *ym-dt-tab*)
         (type (simple-array (unsigned-byte 8) (8)) *ym-lfo-div*)
         (type (simple-array (unsigned-byte 8) (64)) *ym-pm-tab*))

(defparameter *ym-kc-tab*
  (make-array 16 :element-type '(unsigned-byte 8)
              :initial-contents '(0 0 0 0 0 0 0 1 2 3 3 3 3 3 3 3)))

;; DT1 detune magnitude table (4 rows x 32 keycodes) [NEMESIS-YM2612]
(defparameter *ym-dt-tab*
  (make-array 128 :element-type '(unsigned-byte 8)
              :initial-contents
              '(0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
                0 0 0 0 1 1 1 1 1 1 1 1 2 2 2 2 2 3 3 3 3 4 4 4 5 5 6 6 7 8 8 8
                1 1 1 1 2 2 2 2 2 3 3 3 4 4 4 5 5 6 6 7 8 8 9 10 11 12 13 14 16 16 16 16
                2 2 2 2 2 3 3 3 4 4 4 5 5 6 6 7 8 8 9 10 11 12 13 14 16 17 19 20 22 22 22 22)))

;; LFO divider periods in FM samples (reg 22h bits 2..0) [NEMESIS-YM2612]
(defparameter *ym-lfo-div*
  (make-array 8 :element-type '(unsigned-byte 8)
              :initial-contents '(108 77 71 67 62 44 8 5)))

;; LFO PM quarter-wave table (8 FMS values x 8 phase steps) [NEMESIS-YM2612]
(defparameter *ym-pm-tab*
  (make-array 64 :element-type '(unsigned-byte 8)
              :initial-contents
              '(0 0 0 0 0 0 0 0
                0 0 0 0 1 1 1 1
                0 0 0 1 1 1 2 2
                0 0 1 1 2 2 3 3
                0 0 1 2 2 2 3 4
                0 0 2 3 4 4 5 6
                0 0 4 6 8 8 10 12
                0 0 8 12 16 16 20 24)))

(declaim (type (simple-array (unsigned-byte 8) (512)) *ym-reg*)
         (type u16 *ym-addr* *ym-eg-cnt*)
         (type u8 *ym-status* *ym-ctl* *ym-dac* *ym-dac-on* *audio-on*
               *ym-eg-div* *ym-lfo-on* *ym-lfo-freq* *ym-lfo-sub* *ym-lfo-cnt*)
         (type u64 *ym-a-next* *ym-b-next* *aud-master* *aud-acc* *ym-clk-acc* *psg-clk-acc*)
         ;; Per-channel (6 channels)
         (type (simple-array (unsigned-byte 16) (6)) *ym-fnum*)
         (type (simple-array (unsigned-byte 8) (6)) *ym-blk* *ym-fnum-hi* *ym-alg* *ym-fb* *ym-pan* *ym-ams* *ym-fms*)
         (type (simple-array (signed-byte 16) (6)) *ym-fb0* *ym-fb1*)
         ;; Channel 3 special mode per-operator frequencies (slots 0=S1, 1=S2, 2=S3; S4 uses ch 2)
         (type (simple-array (unsigned-byte 16) (3)) *ym-ch3-fnum*)
         (type (simple-array (unsigned-byte 8) (3)) *ym-ch3-blk* *ym-ch3-hi*)
         ;; Per-operator (24 operators: ch*4 + op, op 0..3 = S1, S2, S3, S4)
         (type (simple-array (unsigned-byte 32) (24)) *ym-phase*)
         (type (simple-array (unsigned-byte 16) (24)) *ym-eg*)
         (type (simple-array (unsigned-byte 8) (24))
               *ym-eg-state* *ym-dt* *ym-mul* *ym-tl* *ym-rs* *ym-ar* *ym-am* *ym-d1r* *ym-d2r* *ym-d1l* *ym-rr*
               *ym-ssg* *ym-ssg-inv*)
         (type s32 *ym-out-l* *ym-out-r*))

(defparameter *ym-reg* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-addr* 0)
(defparameter *ym-status* 0)
(defparameter *ym-ctl* 0)
(defparameter *ym-a-next* 0)
(defparameter *ym-b-next* 0)
(defparameter *ym-dac* #x80)
(defparameter *ym-dac-on* 0)
(defparameter *audio-on* 1)
(defparameter *aud-master* 0)
(defparameter *aud-acc* 0)
(defparameter *ym-clk-acc* 0)
(defparameter *psg-clk-acc* 0)
(defparameter *ym-eg-div* 0)
(defparameter *ym-eg-cnt* 0)
(defparameter *ym-lfo-on* 0)
(defparameter *ym-lfo-freq* 0)
(defparameter *ym-lfo-sub* 0)
(defparameter *ym-lfo-cnt* 0)
(defparameter *ym-out-l* 0)
(defparameter *ym-out-r* 0)

(defparameter *ym-fnum* (make-array 6 :element-type '(unsigned-byte 16) :initial-element 0))
(defparameter *ym-blk* (make-array 6 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-fnum-hi* (make-array 6 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-alg* (make-array 6 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-fb* (make-array 6 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-pan* (make-array 6 :element-type '(unsigned-byte 8) :initial-element 3))
(defparameter *ym-ams* (make-array 6 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-fms* (make-array 6 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-fb0* (make-array 6 :element-type '(signed-byte 16) :initial-element 0))
(defparameter *ym-fb1* (make-array 6 :element-type '(signed-byte 16) :initial-element 0))

(defparameter *ym-ch3-fnum* (make-array 3 :element-type '(unsigned-byte 16) :initial-element 0))
(defparameter *ym-ch3-blk* (make-array 3 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-ch3-hi* (make-array 3 :element-type '(unsigned-byte 8) :initial-element 0))

(defparameter *ym-phase* (make-array 24 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *ym-eg* (make-array 24 :element-type '(unsigned-byte 16) :initial-element 1023))
(defparameter *ym-eg-state* (make-array 24 :element-type '(unsigned-byte 8) :initial-element 3))
(defparameter *ym-dt* (make-array 24 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-mul* (make-array 24 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-tl* (make-array 24 :element-type '(unsigned-byte 8) :initial-element 127))
(defparameter *ym-rs* (make-array 24 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-ar* (make-array 24 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-am* (make-array 24 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-d1r* (make-array 24 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-d2r* (make-array 24 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-d1l* (make-array 24 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-rr* (make-array 24 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-ssg* (make-array 24 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ym-ssg-inv* (make-array 24 :element-type '(unsigned-byte 8) :initial-element 0))

;;; ---- timers A and B -------------------------------------------------------------------------------

(defun ym-a-period ()
  (* (- 1024 (logior (ash (aref *ym-reg* #x24) 2) (logand (aref *ym-reg* #x25) 3))) +ym-sample-clocks+))

(defun ym-b-period ()
  (* (- 256 (aref *ym-reg* #x26)) 16 +ym-sample-clocks+))

(defun ym-catch-up ()
  "the running timers' overflows up to now: their flags (when enabled) and their next overflow"
  (when (and (logbitp 0 *ym-ctl*) (>= *now* *ym-a-next*))
    (let ((p (ym-a-period)))
      (declare (type u64 p))
      (setq *ym-a-next* (+ *ym-a-next* (* p (+ (floor (- *now* *ym-a-next*) p) 1))))
      (when (logbitp 2 *ym-ctl*) (setq *ym-status* (logior *ym-status* 1)))))
  (when (and (logbitp 1 *ym-ctl*) (>= *now* *ym-b-next*))
    (let ((p (ym-b-period)))
      (declare (type u64 p))
      (setq *ym-b-next* (+ *ym-b-next* (* p (+ (floor (- *now* *ym-b-next*) p) 1))))
      (when (logbitp 3 *ym-ctl*) (setq *ym-status* (logior *ym-status* 2)))))
  nil)

(defun ym-ctl-write (v)
  "register 27h: timers A/B control and Channel 3 mode (bits 7-6)"
  (declare (type u8 v))
  (ym-catch-up)
  (when (and (logbitp 0 v) (not (logbitp 0 *ym-ctl*))) (setq *ym-a-next* (+ *now* (ym-a-period))))
  (when (and (logbitp 1 v) (not (logbitp 1 *ym-ctl*))) (setq *ym-b-next* (+ *now* (ym-b-period))))
  (when (logbitp 4 v) (setq *ym-status* (logand *ym-status* 2)))
  (when (logbitp 5 v) (setq *ym-status* (logand *ym-status* 1)))
  (setq *ym-ctl* (logand v #xCF))
  nil)

;;; ---- keycode, phase increment, LFO, envelope generator -------------------------------------------

(defun ym-op-fnum (ch op)
  "11-bit F-number for channel CH, operator OP (handles Channel 3 special mode)"
  (declare (type u8 ch op))
  (if (and (= ch 2) (/= (logand *ym-ctl* #xC0) 0) (< op 3))
      (aref *ym-ch3-fnum* op)
      (aref *ym-fnum* ch)))

(defun ym-op-blk (ch op)
  "3-bit block for channel CH, operator OP (handles Channel 3 special mode)"
  (declare (type u8 ch op))
  (if (and (= ch 2) (/= (logand *ym-ctl* #xC0) 0) (< op 3))
      (aref *ym-ch3-blk* op)
      (aref *ym-blk* ch)))

(defun ym-keycode (fnum blk)
  "5-bit YM2612 keycode from 11-bit F-number and 3-bit block [NEMESIS-YM2612]"
  (declare (type u16 fnum) (type u8 blk))
  (logior (ash blk 2) (aref *ym-kc-tab* (logand (ash fnum -7) #xF))))

(defun ym-lfo-pm-delta (fnum fms)
  "signed F-number delta from LFO PM [NEMESIS-YM2612]"
  (declare (type u16 fnum) (type u8 fms))
  (if (or (= *ym-lfo-on* 0) (= fms 0))
      0
      (let* ((step (logand (ash *ym-lfo-cnt* -2) #x1F))
             (q (logand step 7))
             (idx (if (logbitp 3 step) (- 7 q) q))
             (mag (aref *ym-pm-tab* (logior (ash fms 3) idx)))
             (delta (ash (* (ash fnum -4) mag) -5)))
        (declare (type u8 step q idx mag) (type s32 delta))
        (if (logbitp 4 step) (- delta) delta))))

(defun ym-phase-inc (ch op)
  "20-bit phase increment for channel CH, operator OP: ((fnum << blk) >> 1) +- DT1, then * MUL"
  (declare (type u8 ch op))
  (let* ((idx (+ (* ch 4) op))
         (fnum0 (ym-op-fnum ch op))
         (blk (ym-op-blk ch op))
         (fnum (logand (+ fnum0 (ym-lfo-pm-delta fnum0 (aref *ym-fms* ch))) #x7FF))
         (kc (ym-keycode fnum blk))
         (base (ash (ash fnum blk) -1))
         (dt (aref *ym-dt* idx))
         (dt-mag (aref *ym-dt-tab* (logior (ash (logand dt 3) 5) kc)))
         (freq (logand (if (logbitp 2 dt) (- base dt-mag) (+ base dt-mag)) #x1FFFF))
         (mul (aref *ym-mul* idx)))
    (declare (type u8 idx blk kc dt dt-mag mul) (type u16 fnum0 fnum) (type u32 base freq))
    (if (= mul 0)
        (ash freq -1)
        (logand (* freq mul) #xFFFFF))))

(defun ym-key-on (v)
  "register 28h: key on/off for channel V&7, operator mask bits 7..4 (S4..S1)"
  (declare (type u8 v))
  (let ((c (logand v 3)))
    (declare (type u8 c))
    (when (< c 3)
      (let ((ch (+ c (if (logbitp 2 v) 3 0))))
        (declare (type u8 ch))
        (dotimes (op 4)
          (let ((idx (+ (* ch 4) op))
                (on (logbitp (+ 4 op) v)))
            (declare (type u8 idx))
            (if on
                (when (= (aref *ym-eg-state* idx) 3)
                  (let* ((kc (ym-keycode (ym-op-fnum ch op) (ym-op-blk ch op)))
                         (ksr (ash kc (- (aref *ym-rs* idx) 3)))
                         (ar (aref *ym-ar* idx))
                         (eff (if (= ar 0) 0 (min 63 (+ (* ar 2) ksr)))))
                    (declare (type u8 kc ksr ar eff))
                    (setf (aref *ym-phase* idx) 0
                          (aref *ym-ssg-inv* idx) 0)
                    (if (>= eff 62)
                        (setf (aref *ym-eg* idx) 0 (aref *ym-eg-state* idx) 1)
                        (setf (aref *ym-eg-state* idx) 0))))
                (progn
                  ;; Key-off: if SSG-EG was inverted, un-invert attenuation before release
                  (when (and (logbitp 3 (aref *ym-ssg* idx)) (= (aref *ym-ssg-inv* idx) 1))
                    (setf (aref *ym-eg* idx) (logand (- #x200 (aref *ym-eg* idx)) #x3FF)
                          (aref *ym-ssg-inv* idx) 0))
                  (setf (aref *ym-eg-state* idx) 3))))))))
  nil)

(defun ym-op-write (part reg v)
  "operator register 30h..9Fh in PART (0 or 1); slot order: +0=S1(0), +4=S3(2), +8=S2(1), +12=S4(3)"
  (declare (type u8 part reg v))
  (let ((c (logand reg 3)))
    (declare (type u8 c))
    (when (< c 3)
      (let* ((slot (case (logand (ash reg -2) 3) (0 0) (1 2) (2 1) (t 3)))
             (idx (+ (* (+ c (* part 3)) 4) slot)))
        (declare (type u8 slot idx))
        (case (logand reg #xF0)
          (#x30 (setf (aref *ym-dt* idx) (logand (ash v -4) 7)
                      (aref *ym-mul* idx) (logand v #x0F)))
          (#x40 (setf (aref *ym-tl* idx) (logand v #x7F)))
          (#x50 (setf (aref *ym-rs* idx) (logand (ash v -6) 3)
                      (aref *ym-ar* idx) (logand v #x1F)))
          (#x60 (setf (aref *ym-am* idx) (ash v -7)
                      (aref *ym-d1r* idx) (logand v #x1F)))
          (#x70 (setf (aref *ym-d2r* idx) (logand v #x1F)))
          (#x80 (let ((sl (ash v -4)))
                  (declare (type u8 sl))
                  (setf (aref *ym-d1l* idx) (if (= sl 15) 31 sl)
                        (aref *ym-rr* idx) (logand v #x0F))))
          (#x90 (setf (aref *ym-ssg* idx) (logand v #x0F)))
          (t nil)))))
  nil)

(defun ym-ch-write (part reg v)
  "channel register A0h..B7h in PART (0 or 1), including Ch3 special mode A8h..AEh in Part I"
  (declare (type u8 part reg v))
  (cond
    ;; Channel 3 special mode per-operator frequencies in Part I: A8/AC=S3(2), A9/AD=S1(0), AA/AE=S2(1)
    ((and (= part 0) (>= reg #xA8) (<= reg #xAE) (/= (logand reg 3) 3))
     (let ((slot (case (logand reg 3) (0 2) (1 0) (t 1))))
       (declare (type u8 slot))
       (if (logbitp 2 reg)
           (setf (aref *ym-ch3-hi* slot) v)
           (let ((hi (aref *ym-ch3-hi* slot)))
             (declare (type u8 hi))
             (setf (aref *ym-ch3-fnum* slot) (logior v (ash (logand hi 7) 8))
                   (aref *ym-ch3-blk* slot) (logand (ash hi -3) 7))))))
    (t
     (let ((c (logand reg 3)))
       (declare (type u8 c))
       (when (< c 3)
         (let ((ch (+ c (* part 3))))
           (declare (type u8 ch))
           (case (logand reg #xFC)
             (#xA4 (setf (aref *ym-fnum-hi* ch) v))
             (#xA0 (let ((hi (aref *ym-fnum-hi* ch)))
                     (declare (type u8 hi))
                     (setf (aref *ym-fnum* ch) (logior v (ash (logand hi 7) 8))
                           (aref *ym-blk* ch) (logand (ash hi -3) 7))))
             (#xB0 (setf (aref *ym-alg* ch) (logand v 7)
                         (aref *ym-fb* ch) (logand (ash v -3) 7)))
             (#xB4 (setf (aref *ym-pan* ch) (ash v -6)
                         (aref *ym-ams* ch) (logand (ash v -4) 3)
                         (aref *ym-fms* ch) (logand v 7)))
             (t nil)))))))
  nil)

(defun ym-eg-step-inc (eff)
  "attenuation increment for effective rate EFF (0..63) at current 12-bit *YM-EG-CNT* [NEMESIS-YM2612]"
  (declare (type u8 eff))
  (if (< eff 2)
      0
      (let* ((q (ash eff -2))
             (shift (if (>= q 11) 0 (- 11 q)))
             (mask (- (ash 1 shift) 1)))
        (declare (type u8 q shift) (type u16 mask))
        (if (= (logand *ym-eg-cnt* mask) 0)
            (aref *ym-eg-inc* (logior (ash eff 3) (logand (ash *ym-eg-cnt* (- shift)) 7)))
            0))))

(defun ym-step-eg (ch op)
  "advance operator (CH, OP)'s envelope generator using 12-bit *YM-EG-CNT*, KSR and SSG-EG"
  (declare (type u8 ch op))
  (let* ((idx (+ (* ch 4) op))
         (st (aref *ym-eg-state* idx))
         (eg (aref *ym-eg* idx))
         (kc (ym-keycode (ym-op-fnum ch op) (ym-op-blk ch op)))
         (ksr (ash kc (- (aref *ym-rs* idx) 3)))
         (ssg (aref *ym-ssg* idx)))
    (declare (type u8 idx st kc ksr ssg) (type u16 eg))
    ;; SSG-EG update on crossing 0x200 during Decay/Sustain
    (when (and (logbitp 3 ssg) (/= st 0) (/= st 3) (>= eg #x200))
      (if (logbitp 0 ssg)                                   ; Hold
          (progn
            (when (logbitp 1 ssg) (setf (aref *ym-ssg-inv* idx) 1))
            (setf (aref *ym-eg* idx) #x3FF)
            (return-from ym-step-eg nil))
          (progn
            (if (logbitp 1 ssg)                             ; Alternate
                (setf (aref *ym-ssg-inv* idx) (logxor (aref *ym-ssg-inv* idx) 1))
                (setf (aref *ym-phase* idx) 0))
            (let ((ar (aref *ym-ar* idx)))
              (declare (type u8 ar))
              (if (>= (if (= ar 0) 0 (min 63 (+ (* ar 2) ksr))) 62)
                  (setf (aref *ym-eg* idx) 0 (aref *ym-eg-state* idx) 1 eg 0 st 1)
                  (setf (aref *ym-eg-state* idx) 0 st 0))))))
    (case st
      (0 (let* ((ar (aref *ym-ar* idx))
                (eff (if (= ar 0) 0 (min 63 (+ (* ar 2) ksr))))
                (inc (ym-eg-step-inc eff)))
           (declare (type u8 ar eff inc))
           (when (> inc 0)
             ;; Hardware attack curve: eg += (~eg * inc) >> 4
             (let ((delta (ash (+ (* (+ eg 1) inc) 15) -4)))
               (declare (type u32 delta))
               (if (<= eg delta)
                   (setf (aref *ym-eg* idx) 0 (aref *ym-eg-state* idx) 1)
                   (setf (aref *ym-eg* idx) (- eg delta)))))))
      (1 (let* ((dr (aref *ym-d1r* idx))
                (eff (if (= dr 0) 0 (min 63 (+ (* dr 2) ksr))))
                (inc (ym-eg-step-inc eff))
                (step (if (logbitp 3 ssg) (ash inc 2) inc))
                (sl (ash (aref *ym-d1l* idx) 5))
                (next (min 1023 (+ eg step))))
           (declare (type u8 dr eff inc step) (type u16 sl next))
           (setf (aref *ym-eg* idx) next)
           (when (>= next sl) (setf (aref *ym-eg-state* idx) 2))))
      (2 (let* ((sr (aref *ym-d2r* idx))
                (eff (if (= sr 0) 0 (min 63 (+ (* sr 2) ksr))))
                (inc (ym-eg-step-inc eff))
                (step (if (logbitp 3 ssg) (ash inc 2) inc)))
           (declare (type u8 sr eff inc step))
           (setf (aref *ym-eg* idx) (min 1023 (+ eg step)))))
      (t (let* ((eff (min 63 (+ (* (aref *ym-rr* idx) 4) 2 ksr)))
                (inc (ym-eg-step-inc eff)))
           (declare (type u8 eff inc))
           (setf (aref *ym-eg* idx) (min 1023 (+ eg inc)))))))
  nil)

(defun ym-lfo-am ()
  "current LFO AM triangle value (0..126) [NEMESIS-YM2612]"
  (if (= *ym-lfo-on* 0)
      0
      (if (< *ym-lfo-cnt* 64) (ash *ym-lfo-cnt* 1) (ash (- 127 *ym-lfo-cnt*) 1))))

(defun ym-op-eval (ch op mod-in am-raw)
  "evaluate operator (CH, OP) with 14-bit phase modulation MOD-IN -> 14-bit signed (-8191..+8191)"
  (declare (type u8 ch op am-raw) (type s32 mod-in))
  (let* ((idx (+ (* ch 4) op))
         (eg0 (aref *ym-eg* idx))
         (ssg (aref *ym-ssg* idx))
         (inv (if (logbitp 3 ssg) (logxor (aref *ym-ssg-inv* idx) (logand (ash ssg -2) 1)) 0))
         (eg (if (= inv 1) (logand (- #x200 eg0) #x3FF) eg0))
         (am (if (= (aref *ym-am* idx) 1)
                 (case (aref *ym-ams* ch) (1 (ash am-raw -3)) (2 (ash am-raw -1)) (3 am-raw) (t 0))
                 0))
         (att (min 1023 (+ eg (ash (aref *ym-tl* idx) 3) am))))
    (declare (type u8 idx ssg inv am) (type u16 eg0 eg att))
    (if (>= att 1000)
        0
        (let* ((ph (logand (+ (ash (aref *ym-phase* idx) -10) (ash mod-in -1)) #x3FF))
               (s (aref *ym-sin* ph))
               (e (aref *ym-exp* att)))
          (declare (type u16 ph e) (type s16 s))
          (ash (* s e) -12)))))

(defun ym-step-sample ()
  "advance YM2612 by one FM sample (1008 master clocks) and update *YM-OUT-L*, *YM-OUT-R*"
  ;; LFO divider
  (when (= *ym-lfo-on* 1)
    (setq *ym-lfo-sub* (+ *ym-lfo-sub* 1))
    (when (>= *ym-lfo-sub* (aref *ym-lfo-div* *ym-lfo-freq*))
      (setq *ym-lfo-sub* 0
            *ym-lfo-cnt* (logand (+ *ym-lfo-cnt* 1) #x7F))))
  ;; 12-bit EG counter clocked every 3 FM samples
  (setq *ym-eg-div* (+ *ym-eg-div* 1))
  (let ((do-eg 0)
        (am-raw (ym-lfo-am))
        (out-l 0) (out-r 0))
    (declare (type u8 do-eg am-raw) (type s32 out-l out-r))
    (when (>= *ym-eg-div* 3)
      (setq *ym-eg-div* 0 do-eg 1 *ym-eg-cnt* (logand (+ *ym-eg-cnt* 1) #xFFF))
      (when (= *ym-eg-cnt* 0) (setq *ym-eg-cnt* 1)))
    (dotimes (ch 6)
      (let ((base (* ch 4)))
        (declare (type u8 base))
        (dotimes (op 4)
          (let ((idx (+ base op)))
            (declare (type u8 idx))
            (setf (aref *ym-phase* idx) (logand (+ (aref *ym-phase* idx) (ym-phase-inc ch op)) #xFFFFF))
            (when (= do-eg 1) (ym-step-eg ch op))))
        (let ((sample 0))
          (declare (type s32 sample))
          (if (and (= ch 5) (= *ym-dac-on* 1))
              (setq sample (ash (- *ym-dac* 128) 6))
              (let* ((fb (aref *ym-fb* ch))
                     (fbin (if (= fb 0) 0 (ash (+ (aref *ym-fb0* ch) (aref *ym-fb1* ch)) (- fb 9))))
                     (o0 (ym-op-eval ch 0 fbin am-raw)))
                (declare (type u8 fb) (type s32 fbin o0))
                (setf (aref *ym-fb1* ch) (aref *ym-fb0* ch) (aref *ym-fb0* ch) o0)
                (let ((alg (aref *ym-alg* ch)))
                  (declare (type u8 alg))
                  (case alg
                    (0 (let* ((o1 (ym-op-eval ch 1 o0 am-raw))
                              (o2 (ym-op-eval ch 2 o1 am-raw))
                              (o3 (ym-op-eval ch 3 o2 am-raw)))
                         (declare (type s32 o1 o2 o3))
                         (setq sample o3)))
                    (1 (let* ((o1 (ym-op-eval ch 1 0 am-raw))
                              (o2 (ym-op-eval ch 2 (+ o0 o1) am-raw))
                              (o3 (ym-op-eval ch 3 o2 am-raw)))
                         (declare (type s32 o1 o2 o3))
                         (setq sample o3)))
                    (2 (let* ((o1 (ym-op-eval ch 1 0 am-raw))
                              (o2 (ym-op-eval ch 2 o1 am-raw))
                              (o3 (ym-op-eval ch 3 (+ o0 o2) am-raw)))
                         (declare (type s32 o1 o2 o3))
                         (setq sample o3)))
                    (3 (let* ((o1 (ym-op-eval ch 1 o0 am-raw))
                              (o2 (ym-op-eval ch 2 0 am-raw))
                              (o3 (ym-op-eval ch 3 (+ o1 o2) am-raw)))
                         (declare (type s32 o1 o2 o3))
                         (setq sample o3)))
                    (4 (let* ((o1 (ym-op-eval ch 1 o0 am-raw))
                              (o2 (ym-op-eval ch 2 0 am-raw))
                              (o3 (ym-op-eval ch 3 o2 am-raw)))
                         (declare (type s32 o1 o2 o3))
                         (setq sample (+ o1 o3))))
                    (5 (let* ((o1 (ym-op-eval ch 1 o0 am-raw))
                              (o2 (ym-op-eval ch 2 o0 am-raw))
                              (o3 (ym-op-eval ch 3 o0 am-raw)))
                         (declare (type s32 o1 o2 o3))
                         (setq sample (+ o1 o2 o3))))
                    (6 (let* ((o1 (ym-op-eval ch 1 o0 am-raw))
                              (o2 (ym-op-eval ch 2 0 am-raw))
                              (o3 (ym-op-eval ch 3 0 am-raw)))
                         (declare (type s32 o1 o2 o3))
                         (setq sample (+ o1 o2 o3))))
                    (t (let* ((o1 (ym-op-eval ch 1 0 am-raw))
                              (o2 (ym-op-eval ch 2 0 am-raw))
                              (o3 (ym-op-eval ch 3 0 am-raw)))
                         (declare (type s32 o1 o2 o3))
                         (setq sample (+ o0 o1 o2 o3))))))))
          ;; Clamp each channel to 14-bit signed (-8192..+8191)
          (setq sample (max -8192 (min 8191 sample)))
          (let ((pan (aref *ym-pan* ch)))
            (declare (type u8 pan))
            (when (logbitp 1 pan) (setq out-l (+ out-l sample)))
            (when (logbitp 0 pan) (setq out-r (+ out-r sample)))))))
    (setq *ym-out-l* out-l *ym-out-r* out-r))
  nil)

(defun audio-catch-up ()
  "advance YM2612 and PSG to *NOW* and emit 48 kHz stereo samples when *AUDIO-ON* is 1"
  (when (> *now* *aud-master*)
    (let ((rem (- *now* *aud-master*)))
      (declare (type u64 rem))
      (setq *aud-master* *now*)
      (when (= *audio-on* 1)
        (let ((hz (if (= *pal* 1) 53203424 53693175)))
          (declare (type u64 hz))
          (loop while (> rem 0) do
            (let* ((need (floor (+ (- hz *aud-acc*) 47999) 48000))
                   (step (if (< rem need) rem need)))
              (declare (type u64 need step))
              (setq rem (- rem step)
                    *ym-clk-acc* (+ *ym-clk-acc* step)
                    *psg-clk-acc* (+ *psg-clk-acc* step)
                    *aud-acc* (+ *aud-acc* (* step 48000)))
              (loop while (>= *ym-clk-acc* +ym-sample-clocks+) do
                (setq *ym-clk-acc* (- *ym-clk-acc* +ym-sample-clocks+))
                (ym-step-sample))
              (loop while (>= *psg-clk-acc* +psg-clocks+) do
                (setq *psg-clk-acc* (- *psg-clk-acc* +psg-clocks+))
                (sn-step))
              (when (>= *aud-acc* hz)
                (setq *aud-acc* (- *aud-acc* hz))
                (let* ((psg (ash (sn-sample) -1))
                       (l (/ (float (max -32767 (min 32767 (+ *ym-out-l* psg))) 1.0) 32768.0))
                       (r (/ (float (max -32767 (min 32767 (+ *ym-out-r* psg))) 1.0) 32768.0)))
                  (declare (type s32 psg))
                  (audio-put l r)))))))))
  nil)

;;; ---- YM2612 ports ---------------------------------------------------------------------------------

(defun ym-read (a)
  "a read of port A (0-3): the status"
  (declare (type u32 a) (ignore a))
  (ym-catch-up)
  *ym-status*)

(defun ym-write (a v)
  "port A (0-3) written with V: 0 and 2 an address of part I and II, 1 and 3 a data write"
  (declare (type u32 a) (type u8 v))
  (audio-catch-up)
  (case (logand a 3)
    (0 (setq *ym-addr* v))
    (2 (setq *ym-addr* (+ #x100 v)))
    (t (let* ((part (if (= (logand a 3) 3) 1 0))
              (reg (logand *ym-addr* #xFF))
              (r (logior reg (if (= part 1) #x100 0))))
         (declare (type u8 part reg) (type u16 r))
         (setf (aref *ym-reg* r) v)
         (cond ((and (= part 0) (= reg #x22))
                (setq *ym-lfo-on* (if (logbitp 3 v) 1 0) *ym-lfo-freq* (logand v 7))
                (when (= *ym-lfo-on* 0) (setq *ym-lfo-sub* 0 *ym-lfo-cnt* 0)))
               ((and (= part 0) (= reg #x27)) (ym-ctl-write v))
               ((and (= part 0) (= reg #x28)) (ym-key-on v))
               ((and (= part 0) (= reg #x2A)) (setq *ym-dac* v))
               ((and (= part 0) (= reg #x2B)) (setq *ym-dac-on* (if (logbitp 7 v) 1 0)))
               ((and (>= reg #x30) (< reg #xA0)) (ym-op-write part reg v))
               ((and (>= reg #xA0) (< reg #xB8)) (ym-ch-write part reg v))
               (t nil)))))
  nil)

(defun ym-power-on ()
  (dotimes (k 512) (setf (aref *ym-reg* k) 0))
  (dotimes (ch 6)
    (setf (aref *ym-fnum* ch) 0 (aref *ym-blk* ch) 0 (aref *ym-fnum-hi* ch) 0
          (aref *ym-alg* ch) 0 (aref *ym-fb* ch) 0 (aref *ym-pan* ch) 3
          (aref *ym-ams* ch) 0 (aref *ym-fms* ch) 0
          (aref *ym-fb0* ch) 0 (aref *ym-fb1* ch) 0))
  (dotimes (s 3)
    (setf (aref *ym-ch3-fnum* s) 0 (aref *ym-ch3-blk* s) 0 (aref *ym-ch3-hi* s) 0))
  (dotimes (op 24)
    (setf (aref *ym-phase* op) 0 (aref *ym-eg* op) 1023 (aref *ym-eg-state* op) 3
          (aref *ym-dt* op) 0 (aref *ym-mul* op) 0 (aref *ym-tl* op) 127 (aref *ym-rs* op) 0
          (aref *ym-ar* op) 0 (aref *ym-am* op) 0 (aref *ym-d1r* op) 0 (aref *ym-d2r* op) 0
          (aref *ym-d1l* op) 0 (aref *ym-rr* op) 0 (aref *ym-ssg* op) 0 (aref *ym-ssg-inv* op) 0))
  (setq *ym-addr* 0 *ym-status* 0 *ym-ctl* 0 *ym-a-next* 0 *ym-b-next* 0
        *ym-dac* #x80 *ym-dac-on* 0 *aud-master* 0 *aud-acc* 0 *ym-clk-acc* 0 *psg-clk-acc* 0
        *ym-eg-div* 0 *ym-eg-cnt* 0 *ym-lfo-on* 0 *ym-lfo-freq* 0 *ym-lfo-sub* 0 *ym-lfo-cnt* 0
        *ym-out-l* 0 *ym-out-r* 0)
  nil)
