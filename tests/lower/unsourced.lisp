;;;; unsourced.lisp - an instruction runs where a source describes it, and stops by name where none does.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; After tests/core/unsisa.lisp. Lowered, the program ends in a trap after the line that names the instruction and
;;;; why (lower_unsourced); evaluated, in ctil's error (core_unsourced, tests/core/unsourced.lisp).

(in-package :isa.prb)

(declaim (type prb *cpu*))
(defvar *cpu* (make-prb))

(define-entry main "main" ()
  (setf (aref (prb-gpr *cpu*) 1) 9 (aref (prb-gpr *cpu*) 2) 4)
  (prb-execute *cpu* #x6650)            ; part r3, r1, r2 with M 0
  (host-write-udec (aref (prb-gpr *cpu*) 3))
  (host-newline)
  (prb-execute *cpu* #x6654)            ; with M 1
  (host-write-string "past it")
  (host-newline))

#-ctil (main)
