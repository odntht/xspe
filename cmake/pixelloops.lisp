;;;; pixelloops.lisp - a machine's loops over a line of pixels, written into a file for the kit.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A kit has no search in it, and DEFINE-PIXEL-LOOPS (src/core/pixelloops.lisp) needs its ranges. So the form is expanded once for
;;;; a build, by ctil on the files that the search needs, and what it defines is written into a file that the kit loads
;;;; (cmake/kit.cmake, XSPE_MACHINE_LOOPS). Loaded after pixelnodes.lisp and before the file that has the form.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *loops-taken* nil "((name . what its DEFINE-PIXEL-LOOPS defines) ...)")
  (setq core::*pixel-loops-take* (lambda (name code) (push (cons name code) *loops-taken*)))

  (defun dump-pixel-loops (name)
    "print what the loops NAME define as a file of Lisp of its own"
    (let ((form (written-names (cdr (or (assoc name *loops-taken*) (error "pixelloops: no file of XSPE_MACHINE_LOOPS defines ~S" name)))
                               ;; a macro of the generator's own, which no kit has
                               (lambda (x named) (when (and (consp x) (eq (car x) 'core::loops-choice)) (funcall named (macroexpand-1 x))))))
          (*package* (symbol-package name)))
      (format t ";;;; the loops ~(~A~), written by cmake/pixelloops.lisp~%(in-package ~S)~%" name (intern (package-name *package*) :keyword))
      (dolist (f (cdr form)) (format t "~S~%" f)))))
