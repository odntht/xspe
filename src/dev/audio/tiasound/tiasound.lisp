;;;; tiasound.lisp - the Atari TIA's two sound channels: a divider, a noise register and a pulse register each.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Described as the chip has it, after [MISSINGNO]'s model of the die (crates/systems/vcs/src/tia/audio.rs, MIT:
;;;; the two registers, their decodes and the names below); the sixteen waveforms of AUDC come out of it, and the
;;;; test compares them with those [2K6SPECS] prints ("AUDC Pattern Shapes"). [STELLA-TIA] has the same structure.
;;;;
;;;; Each channel is clocked twice a scanline (TIASOUND-STEP). Its divider counts up and passes one clock in
;;;; AUDF + 1. On that clock:
;;;;
;;;;   noise (5 bits, shifts right): what comes in at the top is bit 2 xor bit 0, 31 states; with AUDC's low two
;;;;     bits 0, the inverted low bit of the pulse register takes bit 2's place, and both are one loop of 511
;;;;   pulse (4 bits, shifts right, or holds): AUDC's low two bits say when it shifts: 0 and 1 each time, 2 when the
;;;;     noise's bits 4-1 are 0001 (twice in the 31 states, 18 and 13 apart), 3 when the noise's low bit is 1.
;;;;     AUDC's high two bits say what comes in: 0 the 4-bit noise of its bits 1 and 0, 1 its inverted top bit (a
;;;;     square), 2 the inverted low bit of the noise, 3 the divider by three
;;;;
;;;; The output is AUDV while the pulse's low bit is 0. AUDC 0 holds that bit at 0: AUDV alone is the level, which
;;;; is how samples are played.
;;;;
;;;; Registers (TIASOUND-WRITE): 0, 1 AUDC0, AUDC1; 2, 3 AUDF0, AUDF1; 4, 5 AUDV0, AUDV1.

(in-package :dev.audio.tiasound)

(declaim (type (simple-array u8 (2)) *tia-audc* *tia-audf* *tia-audv* *tia-div* *tia-noise* *tia-pulse*))

(defparameter *tia-audc*  (make-array 2 :element-type 'u8 :initial-element 0))
(defparameter *tia-audf*  (make-array 2 :element-type 'u8 :initial-element 0))
(defparameter *tia-audv*  (make-array 2 :element-type 'u8 :initial-element 0))
(defparameter *tia-div*   (make-array 2 :element-type 'u8 :initial-element 0))
(defparameter *tia-noise* (make-array 2 :element-type 'u8 :initial-element #x1F))
(defparameter *tia-pulse* (make-array 2 :element-type 'u8 :initial-element 0))

(defun tiasound-reset ()
  "both channels at the state AUDC 0 rests in"
  (dotimes (ch 2)
    (setf (aref *tia-audc* ch) 0
          (aref *tia-audf* ch) 0
          (aref *tia-audv* ch) 0
          (aref *tia-div* ch) 0
          (aref *tia-noise* ch) #x1F
          (aref *tia-pulse* ch) 0))
  nil)

(defun tiasound-write (reg val)
  "write sound register REG (0=AUDC0, 1=AUDC1, 2=AUDF0, 3=AUDF1, 4=AUDV0, 5=AUDV1)"
  (declare (type u8 reg val))
  (let ((ch (logand reg 1)))
    (declare (type u8 ch))
    (case (ash reg -1)
      (0 (setf (aref *tia-audc* ch) (logand val #x0F)))
      (1 (setf (aref *tia-audf* ch) (logand val #x1F)))
      (2 (setf (aref *tia-audv* ch) (logand val #x0F)))
      (t nil)))
  nil)

(defun tia-noise-in (audc noise pulse)
  "the bit that enters the noise register: 1 from the all-zero state, which would stay, and with AUDC 0"
  (declare (type u8 audc noise pulse))
  (let ((loop9 (= (logand audc 3) 0)))
    (if (or (= audc 0)
            (and (= noise 0) (or (not loop9) (= pulse #x0F))))
        1
        (logand (logxor noise (if loop9 (logxor pulse 1) (ash noise -2))) 1))))

(defun tia-pulse-shifts-p (audc noise)
  "1 when the pulse register shifts on this clock"
  (declare (type u8 audc noise))
  (case (logand audc 3)
    ((0 1) 1)
    (2 (if (= (logand noise #x1E) #x02) 1 0))
    (t (logand noise 1))))

(defun tia-pulse-in (audc noise pulse)
  "the bit that enters the pulse register"
  (declare (type u8 audc noise pulse))
  (if (= audc 0)
      0
      (case (ash audc -2)
        (0 (if (= pulse #x0F) 0 (logxor (logand (logxor pulse (ash pulse -1)) 1) 1)))
        (1 (logxor (ash pulse -3) 1))
        (2 (logxor (logand noise 1) 1))
        (t (if (and (= (logand pulse 2) 0) (or (= (logand pulse 4) 0) (= (logand pulse 8) 8))) 1 0)))))

(defun tiasound-step ()
  "advance both channels by one audio clock (two a scanline)"
  (dotimes (ch 2)
    (let ((div (aref *tia-div* ch)))
      (declare (type u8 div))
      (if (/= div (aref *tia-audf* ch))
          (setf (aref *tia-div* ch) (logand (+ div 1) #x1F))
          (let* ((audc (aref *tia-audc* ch))
                 (noise (aref *tia-noise* ch))
                 (pulse (aref *tia-pulse* ch)))
            (declare (type u8 audc noise pulse))
            (setf (aref *tia-div* ch) 0
                  (aref *tia-noise* ch) (logior (ash noise -1) (ash (tia-noise-in audc noise pulse) 4)))
            (when (= (tia-pulse-shifts-p audc noise) 1)
              (setf (aref *tia-pulse* ch)
                    (logior (ash pulse -1) (ash (tia-pulse-in audc noise pulse) 3))))))))
  nil)

(defun tiasound-level (ch)
  "channel CH's level now, 0..15"
  (declare (type u8 ch))
  (if (= (logand (aref *tia-pulse* ch) 1) 0) (aref *tia-audv* ch) 0))
