;;;; tiasound.lisp - the TIA's sound channels: the sixteen waveforms of AUDC as documented, the divider and the level.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The waveforms are the rows [2K6SPECS] prints under "AUDC Pattern Shapes" (70 clocks each, - high and _ low,
;;;; with the clocks they repeat after), not this device's output. A row is held by the lengths of its runs, in
;;;; order: which of its two levels conducts is no part of the table (AUDC 7 and 9 are one sound, a row each).
;;;; AUDC 2 is held by the table's text, "the duration of each Poly4 bit is thus multiplied by 18 or by 13": its
;;;; row opens with 68 high clocks, which no sum of those two makes.

(in-package :dev.audio.tiasound)

(defparameter *fails* 0)

(defun chk (what got want)
  (if (equal got want)
      (format t "~A: ok~%" what)
      (progn (setq *fails* (+ *fails* 1))
             (format t "~A: FAIL got ~S want ~S~%" what got want))))

(defparameter *poly4-row* "----___-__--_-_----___-__--_-_----___-__--_-_----___-__--_-_----___-__")
(defparameter *div2-row*  "-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_-_")
(defparameter *div31-row* "------------------_____________------------------_____________--------")
(defparameter *poly5-row* "-----___--_---_-_-____-__-_--__-----___--_---_-_-____-__-_--__-----___")
(defparameter *div6-row*  "---___---___---___---___---___---___---___---___---___---___---___---_")

(defparameter *rows*                    ; (AUDC repeat row)
  `((1 15 ,*poly4-row*)
    (3 465 "------______-___---__-----___-------___----___--__--_____---------___-")
    (4 2 ,*div2-row*) (5 2 ,*div2-row*)
    (6 31 ,*div31-row*) (10 31 ,*div31-row*)
    (7 31 ,*poly5-row*) (9 31 ,*poly5-row*)
    (8 511 "---------_____----_-----___-_---__--__-_____-__-_-__---_--_-___----__-")
    (12 6 ,*div6-row*) (13 6 ,*div6-row*)
    (14 93 "-------------------------------------------------_____________________")
    (15 93 "----------_____---_______----__________------___------____---------___")))

(defun runs (row)
  "the lengths of ROW's runs of equal letters, in order"
  (let ((out nil) (n 0))
    (dotimes (i (length row))
      (setq n (+ n 1))
      (when (or (= i (- (length row) 1)) (char/= (char row i) (char row (+ i 1))))
        (setq out (cons n out) n 0)))
    (reverse out)))

(defun wave (audc audf clocks)
  "CLOCKS levels of channel 0 at AUDV 15, - for 15 and _ for 0, once the registers have settled"
  (tiasound-reset)
  (tiasound-write 0 audc) (tiasound-write 2 audf) (tiasound-write 4 15)
  (dotimes (i 2048) (tiasound-step))
  (let ((s (make-string clocks)))
    (dotimes (i clocks)
      (setf (char s i) (if (= (tiasound-level 0) 15) #\- #\_))
      (tiasound-step))
    s))

(defun repeat (s)
  "the clocks S repeats after"
  (loop for p from 1 below (length s)
        when (string= (subseq s p) (subseq s 0 (- (length s) p))) return p))

(defun holds-p (want got)
  "T when the runs WANT stand one after another in the runs GOT, but for GOT's first, which began before"
  (loop for l on (rest got) thereis (and (>= (length l) (length want)) (equal (subseq l 0 (length want)) want))))

(defun test-waves ()
  (dolist (r *rows*)
    (let ((got (wave (first r) 0 1400)) (want (runs (third r))))
      (chk (format nil "AUDC ~D repeats after ~D clocks" (first r) (second r)) (repeat got) (second r))
      (chk (format nil "AUDC ~D has the documented runs" (first r)) (holds-p (butlast want) (runs got)) t)))
  ;; the 15 bits of the 4-bit noise, twice, each held 18 or 13 clocks in turn
  (let ((want (make-string 465)) (at 0))
    (dotimes (k 30)
      (dotimes (i (if (= (mod k 2) 0) 18 13))
        (setf (char want at) (char *poly4-row* (mod k 15)) at (+ at 1))))
    (let ((got (wave 2 0 1400)))
      (chk "AUDC 2 repeats after 465 clocks" (repeat got) 465)
      (chk "AUDC 2 holds each bit of AUDC 1's noise 18 or 13 clocks" (holds-p (butlast (rest (runs want))) (runs got)) t)))
  nil)

(defun test-level ()
  (tiasound-reset)
  (chk "silent after a reset" (list (tiasound-level 0) (tiasound-level 1)) '(0 0))
  ;; samples are played with AUDC 0 (or 11): the level is AUDV
  (tiasound-write 4 9)
  (dotimes (i 40) (tiasound-step))
  (chk "AUDC 0: the level is AUDV" (tiasound-level 0) 9)
  (chk "AUDC 11 is constant" (string= (wave 11 0 100) (make-string 100 :initial-element #\-)) t)
  ;; the divider passes one clock in AUDF + 1
  (chk "AUDC 4, AUDF 3 repeats after 8 clocks" (repeat (wave 4 3 100)) 8)
  (chk "AUDC 4, AUDF 31 repeats after 64 clocks" (repeat (wave 4 31 400)) 64)
  ;; the second channel has registers of its own
  (tiasound-reset)
  (tiasound-write 1 4) (tiasound-write 3 0) (tiasound-write 5 6)
  (dotimes (i 16) (tiasound-step))
  (let ((hi 0) (other 0))
    (dotimes (i 100)
      (tiasound-step)
      (setq hi (+ hi (tiasound-level 1)) other (+ other (tiasound-level 0))))
    (chk "channel 1 alone sounds" (list hi other) (list (* 6 50) 0)))
  nil)

(test-waves)
(test-level)
(format t "dev_tiasound: ~D failures~%" *fails*)
