;;;; pvtlow.lisp - the PICA translator lowered to C (lower_picaspvt): its modules' sizes and hashes.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Programs of our own (the operations of the plans and by hand, the flow
;;;; control) translated via src/isel/guest-pica.lisp + src/isel/grvspv.lisp
;;;; in the test harness and as a vertex shader, and a program refused (DST).
;;;; Prints each module's word count, why it failed (0: it did not), and an
;;;; FNV-1a hash of its words; evaluated, (MAIN) prints the same.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun low-pa (name &rest fields) (apply #'isa.pica:pica-assemble (intern (symbol-name name) :isa.pica) fields))
  (defun low-program ()
    "64 words: arithmetic, the address registers, a loop, IF, CALL, a forward jump"
    (let ((p (make-list 64 :initial-element (low-pa 'nop))))
      (loop for (at w) in
            (list (list 0 (low-pa 'mad :dest #x10 :src1 0 :src2 #x21 :src3 1 :desc 3))
                  (list 1 (low-pa 'dp4 :dest #x11 :src1 #x23 :src2 4 :desc 0))
                  (list 2 (low-pa 'dphi :dest #x12 :src1 5 :src2 #x24 :desc 2))
                  (list 3 (low-pa 'mova :src1 0 :desc 4))
                  (list 4 (low-pa 'mov :dest #x13 :src1 #x25 :addr 1 :desc 0))
                  (list 5 (low-pa 'cmp :src1 0 :src2 1 :cmpx 2 :cmpy 5 :desc 0))
                  (list 6 (low-pa 'ifc :refx 1 :refy 1 :cond 1 :dest 8 :num 1))
                  (list 7 (low-pa 'rcp :dest 1 :src1 2 :desc 0))
                  (list 8 (low-pa 'rsq :dest 1 :src1 2 :desc 0))
                  (list 9 (low-pa 'loop :id 1 :dest 11))
                  (list 10 (low-pa 'add :dest #x14 :src1 #x20 :addr 3 :src2 #x14 :desc 0))
                  (list 11 (low-pa 'breakc :refx 1 :refy 0 :cond 2))
                  (list 12 (low-pa 'callu :id 5 :dest 40 :num 2))
                  (list 13 (low-pa 'jmpu :id 3 :num 1 :dest 15))
                  (list 14 (low-pa 'mov :dest 2 :src1 7 :desc 0))
                  (list 15 (low-pa 'mul :dest 0 :src1 #x10 :src2 #x11 :desc 0))
                  (list 16 (low-pa 'end))
                  (list 40 (low-pa 'add :dest #x15 :src1 10 :src2 11 :desc 0))
                  (list 41 (low-pa 'call :dest 46 :num 1))
                  (list 46 (low-pa 'flr :dest 3 :src1 #x15 :desc 1))
                  (list 50 (low-pa 'dst :dest 3 :src1 0 :src2 1 :desc 0))
                  (list 51 (low-pa 'end)))
            do (setf (nth at p) w))
      p))
  (defun low-descs ()
    (list (isa.pica:pica-opdesc-word) (isa.pica:pica-opdesc-word :src1 "wzyx" :neg1 1 :src2 "yxwz")
          (isa.pica:pica-opdesc-word :mask "xz" :src1 "xxyy" :src2 "zwzw" :neg2 1)
          (isa.pica:pica-opdesc-word :src3 "yzwx" :neg3 1) (isa.pica:pica-opdesc-word :mask "xy"))))

(defmacro low-array (form)
  (let ((w (eval form)))
    `(make-array ,(length w) :element-type '(unsigned-byte 32) :initial-contents ',w)))

(defparameter *low-program* (low-array (low-program)))
(defparameter *low-descs* (low-array (low-descs)))
(declaim (type (simple-array (unsigned-byte 32) (64)) *low-program*)
         (type (simple-array (unsigned-byte 32) (5)) *low-descs*))
(defvar *low-cpu* (isa.pica:make-pica))
(declaim (type isa.pica:pica *low-cpu*))

(defun low-report (name n)
  (declare (type u32 n))
  (let ((h #xCBF29CE484222325))
    (declare (type (unsigned-byte 64) h))
    (dotimes (i n) (setq h (wrap 64 (* (logxor h (aref *gs-words* i)) #x100000001B3))))
    (host-write-string name)
    (host-write-string " words ")
    (host-write-dec n)
    (host-write-string " why ")
    (host-write-dec *pg-why*)
    (host-write-string " at ")
    (host-write-dec *pg-fail-pc*)
    (host-write-string " hash ")
    (host-write-hex h 16)
    (host-newline)))

(define-entry main "main" ()
  (let ((cpu *low-cpu*))
    (dotimes (i 64) (setf (aref (isa.pica:pica-code cpu) i) (aref *low-program* i)))
    (dotimes (i 5) (setf (aref (isa.pica:pica-opdesc cpu) i) (aref *low-descs* i)))
    (low-report "harness" (if (= (pica-grv-translate cpu 0 1 255) 1) (grvspv-compile) 0))
    (low-report "vertex" (if (= (pica-grv-translate cpu 0 0 0) 1) (grvspv-compile-vs) 0))
    (low-report "refused" (if (= (pica-grv-translate cpu 50 0 0) 1) (grvspv-compile-vs) 0))))
