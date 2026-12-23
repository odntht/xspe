;;;; pixelnodes.lisp - the search as core's pass over a pixel's rules takes it, and a set of rules written as the nodes' function.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A kit has no search in it, so it does not expand DEFINE-PIXEL-NODES (src/core/grvpixel.lisp): that is done once for a
;;;; build, by ctil on the files that the search needs, and the function is written into a file that the kit loads
;;;; (cmake/kit.cmake, XSPE_MACHINE_PIXELS). It names no host: what reads a memory is a call that the host defines.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (setq *body-range* (lambda (x facts) (let ((*range-facts* facts)) (const-range x)))
        *body-cover* (lambda (steps kinds) (grv-op-plan steps :u32 kinds))
        *body-nodes* (lambda (plan leafmap) (grv-op-form plan :u32 leafmap))
        *body-prover* #'op-prove-plan-eq)

  (defun written-names (form &optional (each (constantly nil)))
    "FORM with a name in CORE for each symbol without a home, by its place in the text, so that one text gives one file: such a
     symbol reads as another one each time it stands there. EACH, of a part of FORM and what names its parts, gives what
     stands there in its place, or nil"
    (let ((names nil))
      (labels ((named (x)
                 (cond ((funcall each x #'named))
                       ((consp x) (cons (named (car x)) (named (cdr x))))
                       ((and (symbolp x) x (null (symbol-package x)))
                        (or (cdr (assoc x names)) (let ((s (intern (format nil "%N~D" (length names)) :core))) (push (cons x s) names) s)))
                       (t x))))
        (named form))))

  (defun written-pixel-nodes (name isa)
    "(DEFINE-PIXEL-NODES NAME ISA) written out, each read of a memory (PIXEL-WORD number bits place), its names all in CORE"
    (let* ((key (isa-state (find-isa isa)))
           (form (macroexpand-1 `(define-pixel-nodes ,name ,isa :read a-memory-read)))
           ;; the entry that the form makes in *PIXEL-PROGRAMS*
           (storages (labels ((entry (x) (cond ((atom x) nil) ((and (eq (car x) 'quote) (consp (second x)) (eq (car (second x)) name)) (second x))
                                               (t (or (entry (car x)) (entry (cdr x)))))))
                       (fourth (or (entry form) (error "pixelnodes: ~S has no entry in what it expands to" name))))))
      (written-names form
                     (lambda (x named)
                       (when (and (consp x) (eq (car x) 'a-memory-read))
                         (list 'pixel-word (position (body-storage key (second x)) storages) (core::rf-width (regs-file key (second x)))
                               (funcall named (third x))))))))

  (defun dump-pixel-nodes (name isa)
    "print WRITTEN-PIXEL-NODES as a file of Lisp of its own"
    (let ((form (written-pixel-nodes name isa)) (*package* (find-package :core)))
      (format t ";;;; the nodes of ~(~A~), written by cmake/pixelnodes.lisp~%(in-package :core)~%" isa)
      (dolist (f (cdr form)) (format t "~S~%" f)))))
