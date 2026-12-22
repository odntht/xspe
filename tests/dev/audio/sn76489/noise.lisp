;;;; noise.lisp - the PSG's first 64 noise bits, white and periodic, against the published recurrence, for its model.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The bits are worked out from the text of [PSGNOTES], not from the device: a register of N bits starts with
;;;; only its top bit set and shifts right, so its output s begins with N-1 zeros and a one, and then
;;;;   s(n+N) = s(n)                     periodic noise
;;;;   s(n+15) = s(n) xor s(n+1)         white noise, TI's chip (N 15, bits 0 and 1)
;;;;   s(n+16) = s(n) xor s(n+3)         white noise, the PSG in Sega's VDPs (N 16, bits 0 and 3)
;;;; The device is read at its output: the tones are silent, so the sample's sign is the noise bit.

(in-package :dev.audio.sn76489)

(defun noise-bits (ctrl)
  "the first 64 noise bits after the noise control CTRL is written, a string of 0 and 1"
  (sn-reset)
  (sn-write (logior #xE0 ctrl))
  (sn-write #xF0)                       ; the noise at its loudest, the tones silent since the reset
  (let ((bits (make-string 64)))
    (dotimes (k 64)
      (setf (char bits k) (if (> (sn-sample) 0) #\1 #\0))
      (dotimes (i 32) (sn-step)))       ; rate 0: the counter runs out each 16 ticks, two of them a shift
    bits))

(defun check-noise (what ctrl want)
  (let ((got (noise-bits ctrl)))
    (format t "~A: ~A~%" what (if (string= got want) "ok" (format nil "FAIL~%  got  ~A~%  want ~A" got want)))))

(let ((model (first (family-models 'sn-psg))))
  (format t "~(~A~): ~A~%" model (model-prop model :doc))
  (cond ((eq model 'sn76489)
         (check-noise "white" 4 "0000000000000010000000000000110000000000001010000000000011110000")
         (check-noise "periodic" 0 "0000000000000010000000000000010000000000000010000000000000010000"))
        (t
         (check-noise "white" 4 "0000000000000001000000000000100100000000010000010000001001001001")
         (check-noise "periodic" 0 "0000000000000001000000000000000100000000000000010000000000000001"))))
