;;;; bus.lisp - an S/370 machine's storage under the instructions: every access translated and checked (XSPE_S390_BUS).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded right after dat.lisp, before any DEFS390 body expands, when the build's
;;;; machine sets XSPE_S390_BUS (src/sys/s390). The ISA's tests run without it,
;;;; on the flat memory. With it, the memory is declared again with the bus
;;;; S390-ACC, so core's MEM and SET-MEM in each instruction's body become
;;;;
;;;;   (s390-acc-read32 a)     -> (s370-vread cpu a 32 +acc-fetch+)
;;;;   (s390-acc-write32 a v)  -> (s370-vwrite cpu a 32 v)
;;;;
;;;; (dat.lisp: DAT, prefixing, the main storage's size, key protection, the R and C
;;;; bits), each followed by the architecture's rule that an access exception ends
;;;; the instruction ([S370POP] 6-28, "Recognition of Access Exceptions"): the body
;;;; leaves (RAISE's exit, the S390-SEM block) with the exception that dat.lisp set,
;;;; so nothing after the access is done. They are macros, not functions, because
;;;; the exit is the body's own: a bus function cannot leave the instruction.
;;;; Nullification and suppression (the instruction's address in the old PSW) are
;;;; the interruption's (psw.lisp); an instruction that stores more than once
;;;; probes its operands first (S370-PROBE, the PROBE-STORE form below), so the
;;;; storage is not changed when an exception is found.

(in-package :isa.s390)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (setq *s390-bus-on* t))

(defmacro s390-acc-exit ()
  `(unless (= (s390-exc cpu) 0) (return-from s390-sem 0)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun s390-acc-read-form (n a)
    (let ((v (gensym "V")))
      `(let ((,v (wrap ,n (s370-vread cpu ,a ,n +acc-fetch+))))
         (s390-acc-exit)
         ,v)))
  (defun s390-acc-write-form (n a v)
    `(progn (s370-vwrite cpu ,a ,n (wrap 64 ,v)) (s390-acc-exit) nil)))

(defmacro s390-acc-read8 (a) (s390-acc-read-form 8 a))
(defmacro s390-acc-read16 (a) (s390-acc-read-form 16 a))
(defmacro s390-acc-read32 (a) (s390-acc-read-form 32 a))
(defmacro s390-acc-read64 (a) (s390-acc-read-form 64 a))
(defmacro s390-acc-write8 (a v) (s390-acc-write-form 8 a v))
(defmacro s390-acc-write16 (a v) (s390-acc-write-form 16 a v))
(defmacro s390-acc-write32 (a v) (s390-acc-write-form 32 a v))
(defmacro s390-acc-write64 (a v) (s390-acc-write-form 64 a v))

(defmacro s390-acc-read128 (a)
  (let ((g (gensym "A")))
    `(let ((,g ,a))
       (logior (ash (s390-acc-read64 ,g) 64) (s390-acc-read64 (wrap 64 (+ ,g 8)))))))

(defmacro s390-acc-write128 (a v)
  (let ((g (gensym "A")) (w (gensym "V")))
    `(let ((,g ,a) (,w ,v))
       (s390-acc-write64 ,g (bit-field ,w 64 64))
       (s390-acc-write64 (wrap 64 (+ ,g 8)) (wrap 64 ,w)))))

;; the memory again, through the bus: (mem 32 a) is (s390-acc-read32 a)
(defmem s390 :order :be :addr-width 64 :bus s390-acc)
