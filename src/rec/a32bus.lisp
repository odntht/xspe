;;;; a32bus.lisp - an A32 load or store through a machine's bus, taken apart: its address, and what the bus is asked.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; With the a32-bus switch every access is a call of the machine's own bus (ARM-BUS-READn, ARM-BUS-WRITEn), which counts
;;;; its cycles, and no plan can hold that call: an instruction with one goes to the interpreter, which costs the block all
;;;; its registers' way to the state and back. A block keeps them in registers that a C function preserves, so a call that
;;;; takes an address and gives a value needs none of that (#4259).
;;;;
;;;; What a load gives is a function of its address alone (A32-BUS-LOAD): the rotation of an unaligned LDR and the sign are in
;;;; it. The ten Thumb loads are five such functions. So a block needs a plan for the address, and for a store one for the
;;;; value (A32-BUS-STORE); both are covers of a write to a kept register, as MIPS's are (isel's MIPS-REC-SEARCH).
;;;;
;;;; Nothing loads this file yet. Next: the entries, one for each of the five functions and one for each width of a store
;;;; (REC-BOARD-BEFORE, the bus, REC-BOARD-AFTER; the pc in the state before them), and the emitter in a32.lisp.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(a32-bus-load a32-bus-store a32-bus-cover))

  (defun a32-bus-call-p (x)
    (and (consp x) (symbolp (car x))
         (let ((n (symbol-name (car x)))) (or (eql 0 (search "ARM-BUS-READ" n)) (eql 0 (search "ARM-BUS-WRITE" n))))))

  (defun a32-bus-calls (x)
    (cond ((atom x) nil) ((a32-bus-call-p x) (list x)) (t (append (a32-bus-calls (car x)) (a32-bus-calls (cdr x))))))

  (defun a32-no-pc (x)
    "X where no register field is 15: a Thumb field of three bits never is, and an A32 variant is guarded so"
    (cond ((atom x) x)
          ((and (eq (car x) 'if) (consp (second x)) (eq (car (second x)) '=) (symbolp (second (second x))) (eql (third (second x)) 15))
           (a32-no-pc (fourth x)))
          (t (cons (a32-no-pc (car x)) (a32-no-pc (cdr x))))))

  (defun a32-bus-address (e)
    "the address E of a call, without the wraps that repeat one another"
    (loop while (and (consp e) (eq (car e) 'wrap) (eql (second e) 32) (consp (third e)) (eq (car (third e)) 'wrap)) do (setq e (third e)))
    e)

  (defun a32-bus-load (insn)
    "of a load of one register whose reads are all at one address: (values RT ADDRESS VALUE), VALUE an expression of the
     symbol ADDR alone; nil for another instruction"
    (let ((w (find-if (lambda (x) (and (consp (car x)) (eq (caar x) :reg) (a32-bus-calls (cdr x)))) (a32-writes insn nil 0))))
      (when w
        (let* ((v (a32-no-pc (cdr w))) (at (remove-duplicates (mapcar #'second (a32-bus-calls v)) :test #'equal))
               (a (a32-bus-address (first at)))
               (f (subst 'addr '(wrap 32 addr) (subst 'addr a v :test #'equal) :test #'equal)))
          (labels ((reg-p (x) (and (consp x) (or (eq (car x) :reg) (reg-p (car x)) (reg-p (cdr x))))))
            (when (and (null (cdr at)) (not (reg-p f)))
              (values (second (car w)) a f)))))))

  (defun a32-bus-store (insn)
    "of a store of one register by one write of the bus: (values BITS ADDRESS VALUE); nil for another instruction"
    (let ((calls (loop for (p . v) in (a32-writes insn nil 0)
                       when (and (consp p) (eq (car p) :effect)) collect (a32-no-pc v))))
      (when (and (= (length calls) 1) (a32-bus-call-p (first calls)) (third (first calls)))
        (let* ((c (first calls)) (n (symbol-name (car c))))
          (values (parse-integer n :start (length "ARM-BUS-WRITE")) (a32-bus-address (second c)) (third c))))))

  (defun a32-bus-cover (insn host kept e)
    "the variants of HOST's tiles that put E of INSN into the kept register KEPT"
    (with-isel-host (host)
      (let ((*uwidth-leaf* #'a32-uwidth-leaf) (*field-widths* (a32-field-widths insn)))
        (search-variants insn (lambda (i) (list (list (guest-assumptions i) (list (cons (list :keep kept) e)) (lambda () nil))))
                         (normal-cover-strategy (a32-field-widths insn)))))))
