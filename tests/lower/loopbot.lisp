;;;; loopbot.lisp - an IF with one branch an endless LOOP left only by RETURN-FROM keeps the other branch's value
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;; The LOOP's BLOCK NIL never ends by its own end and no RETURN leaves it: its type is that of no value (bottom),
;; and ctil gave it no C expression, so the IF around it took the branch as one without a usable value and the
;; whole IF as giving none: "integer expected, got a value of type <no value>" where the function's result was
;; compared (src/isa/s390/dat.lisp, S370-PROBE). tests/CMakeLists.txt: lower_loopbot
;; (tests/golden/lower_loopbot.out).
(in-package :core)

(defun lb-find (start)
  "0 when START is 0; else 1 when the words from START reach a 9 before a 0, 2 when they reach a 0 first"
  (declare (type (unsigned-byte 32) start))
  (if (= start 0)
      0
      (let ((at start))
        (declare (type (unsigned-byte 32) at))
        (loop
          (when (= (mem-read 32 at) 9) (return-from lb-find 1))
          (when (= (mem-read 32 at) 0) (return-from lb-find 2))
          (setq at (+ at 4))))))

(defstruct (lbs (:conc-name lbs-)) (lim 0 :type (unsigned-byte 32)) (key 0 :type (unsigned-byte 8)))
(defparameter *lb* (make-lbs))

(defun lb-ok (s a)
  "#xFFFFFFFF when word A is 0, else A"
  (declare (type lbs s) (type (unsigned-byte 32) a) (ignore s))
  (if (= (mem-read 32 a) 0) #xFFFFFFFF a))

(defun lb-probe (s a len)
  "as S370-PROBE: 0 when LEN is 0 or the words from A to A+LEN-1 by 2K are all not 0, else 1"
  (declare (type lbs s) (type (unsigned-byte 64) a) (type (unsigned-byte 32) len))
  (if (or (= len 0) (and (= (lbs-key s) 7) (= (lbs-lim s) 0)))
      0
      (let ((p (logand a #xFFFFFF)) (end (wrap 64 (+ (logand a #xFFFFFF) len -1))))
        (declare (type (unsigned-byte 64) p end))
        (loop
          (when (= (lb-ok s (wrap 32 (logand p #xFFFFFF))) #xFFFFFFFF) (return-from lb-probe 1))
          (when (= (ash p -11) (ash end -11)) (return-from lb-probe 0))
          (setq p (wrap 64 (logand (+ p #x800) (lognot #x7FF))))
          (when (> p end) (setq p end))))))

(defun lb-sem (a)
  (declare (type (unsigned-byte 32) a))
  (block sem
    (unless (= (lb-probe *lb* a (* 4 (+ (logand (- 3 1) 15) 1))) 0) (return-from sem 9))
    5))

(define-entry main "main" ()
  (mem-write 32 #x1000 4) (mem-write 32 #x1004 9)
  (mem-write 32 #x2000 4) (mem-write 32 #x2004 0)
  (host-write-string "none: ") (host-write-udec (lb-find 0)) (host-newline)
  (host-write-string "4 9: ") (host-write-udec (lb-find #x1000)) (host-newline)
  (host-write-string "4 0: ") (host-write-udec (if (= (lb-find #x2000) 2) 2 7)) (host-newline)
  (host-write-string "probe 4: ") (host-write-udec (lb-sem #x1000)) (host-newline)
  (host-write-string "probe 0: ") (host-write-udec (lb-sem #x2004)) (host-newline))

#-ctil (main)
