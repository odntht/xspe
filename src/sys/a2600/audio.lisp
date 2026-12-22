;;;; audio.lisp - the TIA's two sound channels (src/dev/audio/tiasound) on the colour clock, and 48 kHz host output.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The channels are clocked at colour clock / 114, twice a line (~31.4 kHz
;;;; NTSC, ~31.1 kHz PAL/SECAM). Their two 4-bit levels sum to 0..30 and are
;;;; resampled to 48 kHz stereo f32 blocks of 256 frames (host-audio-block,
;;;; host-audio-period).

(in-package :sys.a2600)

(declaim (type u8 *audio-on* *aud-clk*)
         (type u32 *aud-out-buf* *aud-out-n*)
         (type u64 *aud-phase* *aud-periods*))

(defparameter *audio-on* 1)
(defparameter *aud-clk* 0)             ; colour-clock divider, 0..113
(defparameter *aud-out-buf* 0)         ; 256 stereo f32 frames in staging memory
(defparameter *aud-out-n* 0)
(defparameter *aud-phase* 0)           ; 48 kHz resampler accumulator
(defparameter *aud-periods* 0)

(defun tia-audio-power-on ()
  "reset both TIA audio channels and the 48 kHz resampler"
  (setq *aud-clk* 0 *aud-out-n* 0 *aud-phase* 0 *aud-periods* 0)
  (tiasound-reset)
  nil)

(defun tia-audio-write (r v)
  "handle writes to AUDC0/1 ($15/$16), AUDF0/1 ($17/$18), AUDV0/1 ($19/$1A)"
  (declare (type u8 r v))
  (tiasound-write (- r #x15) v))

(defun tia-audio-sample ()
  "current mixed TIA audio level, 0..30"
  (+ (tiasound-level 0) (tiasound-level 1)))

(defun tia-audio-emit (level)
  "emit one 48 kHz stereo f32 frame from mixed level 0..30"
  (declare (type u8 level))
  (when (= *aud-out-buf* 0)
    (setq *aud-out-buf* (stage-alloc 2048)))
  (let* ((s (- (/ (float level 1.0) 30.0) 0.5))
         (bits (f32-bits s))
         (ea (+ *aud-out-buf* (* 8 *aud-out-n*))))
    (declare (type u32 bits ea))
    (mem-write 32 ea bits)
    (mem-write 32 (+ ea 4) bits))
  (setq *aud-out-n* (+ *aud-out-n* 1))
  (when (>= *aud-out-n* 256)
    (host-audio-block 0 *aud-out-buf* 2 #x3F800000)
    (host-audio-period *aud-periods*)
    (setq *aud-periods* (+ *aud-periods* 1) *aud-out-n* 0))
  nil)

(defun tia-audio-tick ()
  "advance TIA audio by one colour clock (~3.58 MHz)"
  (setq *aud-clk* (+ *aud-clk* 1))
  (when (>= *aud-clk* 114)
    (setq *aud-clk* 0)
    (tiasound-step)
    (when (= *audio-on* 1)
      (let ((rate (if (= *region* +ntsc+) 31400 31113))
            (lvl (tia-audio-sample)))
        (declare (type u64 rate) (type u8 lvl))
        (setq *aud-phase* (+ *aud-phase* 48000))
        (loop while (>= *aud-phase* rate) do
          (setq *aud-phase* (- *aud-phase* rate))
          (tia-audio-emit lvl)))))
  nil)
