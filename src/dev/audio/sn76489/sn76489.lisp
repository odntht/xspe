;;;; sn76489.lisp - Texas Instruments SN76489 / SN76496 Programmable Sound Generator, and Sega's of the same registers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Shared DCSG used by ColecoVision, SG-1000/SC-3000, Sega Master System,
;;;; Mega Drive, BBC Micro and TI-99/4A. Three 10-bit square-wave tone
;;;; channels + one noise channel (an LFSR with white or periodic feedback),
;;;; 4-bit logarithmic attenuation (0 loudest, 15 silent, 2 dB per step).
;;;;
;;;; The noise register [PSGNOTES]: a write of the noise control leaves only
;;;; its top bit set; it shifts right once for two underflows of its counter,
;;;; the bit shifted off the end is the output, and the bit that comes in at
;;;; the top is that same bit (periodic noise) or the parity of the tapped
;;;; bits (white noise). Its length and its taps are the model's
;;;; (model/<model>.lisp): TI's chip and the one in Sega's VDPs differ there.

(in-package :dev.audio.sn76489)

(defmacro sn-model-value (key)
  "the property KEY of the build's PSG model, a constant"
  `',(model-prop (first (family-models 'sn-psg)) key))

(defconstant +sn-noise-top+ (ash 1 (- (sn-model-value :noise-bits) 1)))

(defmacro sn-white-parity (lfsr)
  "the parity of LFSR's tapped bits, in bit 0"
  `(logand (logxor ,@(mapcar (lambda (bit) `(ash ,lfsr ,(- bit)))
                             (model-prop (first (family-models 'sn-psg)) :white-taps)))
           1))

(declaim (type (simple-array u16 (4)) *sn-tone* *sn-cnt*)
         (type (simple-array u8 (4)) *sn-vol* *sn-out*)
         (type (simple-array s16 (16)) *sn-vol-tab*)
         (type u8 *sn-latch* *sn-noise-ctrl*)
         (type u16 *sn-lfsr*)
         (type u64 *sn-writes*))

(defparameter *sn-tone* (make-array 4 :element-type 'u16 :initial-element 0))
(defparameter *sn-cnt* (make-array 4 :element-type 'u16 :initial-element 0))
(defparameter *sn-vol* (make-array 4 :element-type 'u8 :initial-element 15))
(defparameter *sn-out* (make-array 4 :element-type 'u8 :initial-element 1))
;; 2 dB per step attenuation table (0 = 2048, 15 = 0)
(defparameter *sn-vol-tab*
  (make-array 16 :element-type 's16
              :initial-contents '(2048 1627 1292 1026 815 648 514 409
                                  325 258 205 163 129 103 82 0)))
(defparameter *sn-latch* 0)
(defparameter *sn-noise-ctrl* 0)
(defparameter *sn-lfsr* +sn-noise-top+)
(defparameter *sn-writes* 0)

(defun sn-reset ()
  "reset all four SN76489 channels, latch and LFSR"
  (dotimes (ch 4)
    (setf (aref *sn-tone* ch) 0 (aref *sn-cnt* ch) 0
          (aref *sn-vol* ch) 15 (aref *sn-out* ch) 1))
  (setq *sn-latch* 0 *sn-noise-ctrl* 0 *sn-lfsr* +sn-noise-top+ *sn-writes* 0)
  nil)

(defun sn-write (v)
  "write byte V to the SN76489 latch/data port"
  (declare (type u8 v))
  (setq *sn-writes* (+ *sn-writes* 1))
  (if (logbitp 7 v)
      (let ((ch (logand (ash v -5) 3))
            (typ (logand (ash v -4) 1))
            (d (logand v #x0F)))
        (declare (type u8 ch typ d))
        (setq *sn-latch* (logior (ash ch 1) typ))
        (if (= typ 1)
            (setf (aref *sn-vol* ch) d)
            (if (= ch 3)
                (setq *sn-noise-ctrl* (logand d 7) *sn-lfsr* +sn-noise-top+)
                (setf (aref *sn-tone* ch) (logior (logand (aref *sn-tone* ch) #x3F0) d)))))
      (let ((ch (ash *sn-latch* -1))
            (typ (logand *sn-latch* 1)))
        (declare (type u8 ch typ))
        (if (= typ 1)
            (setf (aref *sn-vol* ch) (logand v #x0F))
            (if (= ch 3)
                (setq *sn-noise-ctrl* (logand v 7) *sn-lfsr* +sn-noise-top+)
                (setf (aref *sn-tone* ch) (logior (logand (aref *sn-tone* ch) #x00F)
                                                  (ash (logand v #x3F) 4)))))))
  nil)

(defun sn-noise-period ()
  (case (logand *sn-noise-ctrl* 3)
    (0 #x10)
    (1 #x20)
    (2 #x40)
    (t (aref *sn-tone* 2))))

(defun sn-step ()
  "advance the SN76489 by one PSG tick (input clock / 16)"
  (dotimes (ch 3)
    (let ((p (aref *sn-tone* ch)) (c (aref *sn-cnt* ch)))
      (declare (type u16 p c))
      (if (<= p 1)
          (setf (aref *sn-out* ch) 1)
          (if (<= c 1)
              (setf (aref *sn-cnt* ch) p
                    (aref *sn-out* ch) (logxor (aref *sn-out* ch) 1))
              (setf (aref *sn-cnt* ch) (- c 1))))))
  (let ((c (aref *sn-cnt* 3)))
    (declare (type u16 c))
    (if (<= c 1)
        (let ((p (sn-noise-period)))
          (declare (type u16 p))
          (setf (aref *sn-cnt* 3) (if (= p 0) 1 p))
          (let ((flip (logxor (aref *sn-out* 3) 1)))
            (declare (type u8 flip))
            (setf (aref *sn-out* 3) flip)
            (when (= flip 1)
              (let ((fb (if (logbitp 2 *sn-noise-ctrl*)
                            (sn-white-parity *sn-lfsr*)
                            (logand *sn-lfsr* 1))))
                (declare (type u16 fb))
                (setq *sn-lfsr* (logior (ash *sn-lfsr* -1) (if (= fb 1) +sn-noise-top+ 0)))))))
        (setf (aref *sn-cnt* 3) (- c 1))))
  nil)

(defun sn-sample ()
  "return current mixed signed mono sample across all 4 channels (range -8192..+8192)"
  (let ((sum 0))
    (declare (type s32 sum))
    (dotimes (ch 3)
      (let ((amp (aref *sn-vol-tab* (aref *sn-vol* ch))))
        (declare (type s16 amp))
        (setq sum (+ sum (if (= (aref *sn-out* ch) 1) amp (- amp))))))
    (let ((namp (aref *sn-vol-tab* (aref *sn-vol* 3))))
      (declare (type s16 namp))
      (setq sum (+ sum (if (= (logand *sn-lfsr* 1) 1) namp (- namp)))))
    sum))
