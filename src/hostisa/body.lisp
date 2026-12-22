;;;; body.lisp - a DEFHOST's function in a kit, written in Lisp in the place of a resolute's C.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A DEFHOST (src/core/host.lisp) declares a function that the platform provides; its own body is the reference
;;;; that the evaluator runs, and a kit calls the C of the same name in tools/ctil/resolute/. A host layer whose
;;;; answer is no call of the system (a constant, a global, a field) says it here instead: ctil compiles it with the
;;;; description, so the value is plain code where it is asked, and a test on it folds.
;;;;
;;;; A layer is a file that the kit alone loads, after the description and before its main (cmake/kit.cmake), in the
;;;; place of the C it replaces. What loads the description without the layer (the tests, a plan search) has the
;;;; reference bodies; what loads it has the layer's in the evaluator too.
;;;;
;;;; Refused by name: a body for what is no DEFHOST of the build, a second body, another count of parameters, a rule
;;;; that no DEFHOST answers to or that has no value for a result. A DEFHOST with neither a body nor a C function
;;;; stops the C compiler at its name; one with both stops tools/ci/check-hosts.py.

(in-package :core)

;; exported here, not in core's package.lisp: only a kit with a layer has them
(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(defhost-body defhost-bodies)))

(defmacro defhost-body (name params &body body)
  "the function of the DEFHOST NAME in this kit: PARAMS names its parameters, whose types and result are the DEFHOST's"
  (let ((host (assoc name *ctil-hosts*)))
    (cond ((get name :host-body)
           (error "defhost-body ~S: it has a body already" name))
          ((null host)
           (error "defhost-body ~S: no DEFHOST of this build has that name" name))
          ((/= (length params) (length (second host)))
           (error "defhost-body ~S: ~D parameters, and its DEFHOST has ~D" name (length params) (length (second host)))))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (setf (get ',name :host-body) t)
         (setq *ctil-hosts* (remove ',name *ctil-hosts* :key #'car)))
       (declaim (notinline ,name))
       (defun ,name ,params
         (declare ,@(mapcar (lambda (v p) `(type ,(second p) ,v)) params (second host)) (ignorable ,@params))
         ,@(if (third host) `((the ,(third host) (progn ,@body))) `(,@body nil))))))

(defmacro defhost-if (pkg name params &body body)
  "Like DEFHOST-BODY, but only when package PKG is loaded and PKG::NAME is a DEFHOST of this build.
   For host layers that cover optional subsystems (sched, rec, run, kmd, present) without forcing them loaded."
  (let* ((p (find-package pkg))
         (sym (and p (find-symbol name p))))
    (when (and sym (assoc sym *ctil-hosts*))
      `(defhost-body ,sym ,params ,@body))))

(defmacro defhost-bodies (prefixes &key signed unsigned)
  "one answer for a whole interface: each DEFHOST of the build whose name starts with one of PREFIXES gives SIGNED or
   UNSIGNED, by its result's type, and does nothing"
  (let ((hosts (remove-if-not (lambda (h)
                                (some (lambda (p) (eql (search p (symbol-name (first h))) 0)) prefixes))
                              *ctil-hosts*)))
    (unless hosts
      (error "defhost-bodies: no DEFHOST of this build has a name that starts with ~{~A~^ or ~}" prefixes))
    `(progn
       ,@(mapcar (lambda (h)
                   (destructuring-bind (name params result) h
                     `(defhost-body ,name ,(mapcar #'first params)
                        ,@(cond ((null result) nil)
                                ((typep -1 result) (list signed))
                                ((typep 0 result) (list unsigned))
                                (t (error "defhost-bodies: ~S gives ~S, and the rule has a value for integers only"
                                          name result))))))
                 hosts))))
