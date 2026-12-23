;;;; audio.lisp - the N64's AI as a stream of the audio state: its frames at the host's rate, against the AI's
;;;; interpolation before the audio state
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; No CPU runs: the case writes the AI's registers as a game would and runs the machine's events, so each
;;;; buffer that starts goes through the audio state's stream (src/sys/n64/interfaces.lisp) to the reference host's ring
;;;; at 48 kHz. The host asks for no rule (255), so the AI's own, LINEAR. Three buffers of a signal of our own
;;;; (a triangle on the left, an LCG's noise on the right) at about 32 kHz.
;;;;
;;;; Before the audio state, the AI interpolated itself: output k between the frame before I and frame I, I the
;;;; integer part of k x STEP, STEP the rate / 48000 in 16.16 (truncated), weight its fraction, x0 + ((x1 - x0) x
;;;; f) >> 16; then to f32 as s / 32768 and the platform's x 32767, truncated. The check: the same formula with
;;;; the phase exact (I = floor(k x rate / 48000), weight its remainder over 48000) gives the new frames in
;;;; every sample; the 16.16 phase (today's) differs only by its truncation, counted: its step is short of
;;;; the rate, so its phase falls further behind with each frame (about 20 ppm at 32006 Hz).

(in-package :sys.n64)

(setq *ref-aout-keep* t *ref-aout-interp* 255 *ref-aout-rate* 48000)
(setq *rdram-size* #x800000)
(n64-power-on)
(n64-reset)
(setq *audio-on* 1)

(defparameter *aud-seed* 1)
(defparameter *aud-in* (make-array 3072 :initial-element 0))   ; the input frames, L R as one u32 each

(dotimes (i 3072)
  (let* ((p (mod i 160)) (tri (* 400 (if (< p 80) (- p 40) (- 120 p))))
         (noise (- (logand (ash *aud-seed* -16) #xFFFF) 32768)))
    (setq *aud-seed* (ldb (byte 32 0) (+ (* *aud-seed* 1103515245) 12345)))
    (setf (aref *aud-in* i) (logior (ash (logand tri #xFFFF) 16) (logand noise #xFFFF)))
    (mem-write 32 (+ #x10000 (* 4 i)) (aref *aud-in* i))))

(defun wr32 (p v) (bus-write32 p v #xFFFFFFFF))
(defun advance (cycles) (setq *now* (+ *now* cycles)) (run-events))

(let ((per (floor 48681812 32000)))
  (wr32 #x04500010 (- per 1)))
(wr32 #x04500008 1)
(wr32 #x04500000 #x10000) (wr32 #x04500004 4096)            ; the first buffer starts (1024 frames)
(wr32 #x04500000 #x11000) (wr32 #x04500004 4096)            ; the second waits
(advance (+ *ai-duration* 1))                                ; the second starts
(wr32 #x04500000 #x12000) (wr32 #x04500004 4096)            ; the third waits
(advance (+ *ai-duration* 1))                                ; the third starts
(advance (+ *ai-duration* 1))

(let* ((rate (ai-rate)) (kept (coerce (reverse *ref-aout-kept*) 'vector)) (n (floor (length kept) 2))
       (step (floor (* rate 65536) 48000)) (exact-bad 0) (old-bad 0) (old-max 0))
  (flet ((side (w left) (sext 16 (if left (ash w -16) (logand w #xFFFF))))
         (old-out (x)                                  ; today's step to the file: s / 32768 x 32767, truncated
           (let ((y (* (/ (float x 1.0) 32768.0) 32767.0))) (truncate y))))
    (dotimes (k n)
      (dotimes (c 2)
        (let* ((left (= c 0)) (got (aref kept (+ (* 2 k) c)))
               (i (floor (* k rate) 48000)) (f (mod (* k rate) 48000))
               (x0 (if (= i 0) 0 (side (aref *aud-in* (- i 1)) left))) (x1 (side (aref *aud-in* i) left))
               (want (+ x0 (floor (* (- x1 x0) f) 48000)))
               (p16 (* k step)) (i16 (ash p16 -16)) (f16 (logand p16 #xFFFF))
               (y0 (if (= i16 0) 0 (side (aref *aud-in* (- i16 1)) left))) (y1 (side (aref *aud-in* i16) left))
               (old (old-out (+ y0 (ash (* (- y1 y0) f16) -16)))))
          (unless (= got want) (incf exact-bad))
          (unless (= (old-out got) old)
            (incf old-bad)
            (setq old-max (max old-max (abs (- (old-out got) old)))))))))
  (format t "AI at ~D Hz: 3 buffers of 1024 frames, ~D frames at ~D Hz in ~D periods, FNV-1a ~8,'0X~%"
          rate *ref-aout-frames* (aout-rate) *ref-aout-commits* *ref-aout-hash*)
  (format t "as the AI's interpolation with the exact phase: ~D samples differ~%" exact-bad)
  (format t "as today's (the 16.16 phase, the f32 step): ~D samples of ~D differ, by at most ~D: its step ~D for ~
             ~D / 48000, so its phase falls behind by ~D / (48000 x 65536) of an input frame each output frame~%"
          old-bad (* 2 n) old-max step (* rate 65536) (- (* rate 65536) (* step 48000))))
