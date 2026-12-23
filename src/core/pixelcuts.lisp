;;;; pixelcuts.lisp - an ISA's instructions cut at their memory reads (bodycut.lisp), and the ranges of what they are made of.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What the back ends of a pixel's rules have in common: the graph (grvpixel.lisp) and the loops (pixelloops.lisp).

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun pixel-cuts (isa)
    "((instruction steps operands) ...) of ISA's instructions; an error names the body that is refused"
    (loop for i in (isa-insn-list isa)
          collect (multiple-value-bind (steps operands) (let ((*isa-context* isa)) (body-cut (insn-body i) (isa-state (find-isa isa))))
                    (unless steps (error "~S's ~S is not cut: ~S" isa (insn-name i) *body-cut-why*))
                    (list i steps operands))))

  (defun pixel-width (key file) (rf-width (regs-file key file)))

  (defun pixel-bounds (x ranges)
    "-> lo, hi of the body X, which 32 bits have to hold"
    (multiple-value-bind (lo hi) (body-bounds x ranges)
      (unless (and lo (>= lo (- (ash 1 31))) (< hi (ash 1 (if (< lo 0) 31 32))))
        (body-cut-refuse "a value of more than 32 bits, from, to" x lo hi))
      (values lo hi)))

  (defun pixel-word-fields (steps)
    "((name at bits) ...) of the parts of the instruction's word that STEPS read as (ldb (byte bits at) insn), fields with
     no name, and STEPS with the names in their place"
    (let ((found nil))
      (labels ((walk (x)
                 (cond ((atom x) x)
                       ((and (eq (car x) 'ldb) (eq (third x) 'insn) (every #'integerp (cdr (second x))) (<= (second (second x)) 32))
                        (first (or (find (list (third (second x)) (second (second x))) found :key #'cdr :test #'equal)
                                   (first (push (list (intern (format nil "%INSN~D-~D" (third (second x)) (second (second x))) :core)
                                                      (third (second x)) (second (second x)))
                                                found)))))
                       (t (mapcar #'walk x)))))
        (let ((new (mapcar (lambda (s) (if (eq (car s) :value) (list :value (second s) (walk (third s))) s)) steps)))
          (values found new))))))
