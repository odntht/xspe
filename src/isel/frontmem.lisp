;;;; frontmem.lisp - the generic front's address translations: a declared range as the identity plus an offset.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A guest's load or store reaches memory through its own translation function (the VR4300's
;;;; VR4300-TRANSLATE: the TLB, the segments, the address errors), which symexec cannot follow: the
;;;; front refused every load and store of such a guest. A build declares what it knows of such a
;;;; function (DEFINE-GUEST-ADDRESS-MAP): in a range of virtual addresses the translation is an
;;;; expression of the address alone (the identity plus an offset, or a mask: the VR4300's KSEG0 and
;;;; KSEG1 are the low 512 MiB, unmapped), with no effect, for an access aligned to its size. The front
;;;; reads each call of the function as
;;;;
;;;;   (let ((va ADDRESS)) (if (not (and IN-A-RANGE ALIGNED)) (raise :address-map) PHYSICAL))
;;;;
;;;; and the trap conditions of the generic front (*TRAP-GUESTS*, docs/norm.md "Trap conditions in isel")
;;;; make the test a guard: the recompiled code tests it and leaves the access to the interpreter, which
;;;; runs the function (an address error, a TLB miss, an address of another segment). The proof holds the
;;;; plans to the guest's semantics with each call so read: the declaration is the build's axiom, not
;;;; proved here. At the start of an instruction no exception is pending, so the exceptions' place reads
;;;; 0 (the front's prefix), as GUEST-FLOW reads it.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(define-guest-address-map guest-address-maps guest-address-map-body guest-address-map-writes
            guest-address-map-sampling prove-guest-ram-window-read)))

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun guest-address-map-call (map form &optional env (guard t))
    "FORM, a call of MAP's function, as the header's guarded expression, or nil when its size is not a
     constant or its address is the translator's (below). ENV: ((variable . form) ...), the LET
     bindings in scope, for what a variable address reads"
    (destructuring-bind (isa fn address size ranges &optional (when t) windows) map
      (declare (ignore fn windows))
      (let* ((args (cdr form))
             (va (nth address args))
             (bytes (and size (nth size args)))
             (v (intern "VA" :isel)))
        ;; an address of the pc and the fields alone (a branch's target) is the translator's: the call stays,
        ;; and the translator runs it (frontflow.lisp)
        (when (and va (or (null size) (integerp bytes))
                   (flow-reads-state-p (sublis env va) (flow-control-names (find-control isa nil))))
          (let ((in (cons 'or (loop for (lo hi) in ranges collect `(and (<= ,lo ,v) (<= ,v ,hi)))))
                (phys (let ((x 0))
                        (dolist (r (reverse ranges) x)
                          (setq x (if (eq x 0)
                                      (subst v 'va (third r))
                                      `(if (and (<= ,(first r) ,v) (<= ,v ,(second r))) ,(subst v 'va (third r)) ,x)))))))
            (if guard
                `(let ((,v ,va))
                   (if (not (and ,@(and (not (eq when t)) (list when)) ,in
                                 ,@(and bytes (> bytes 1) (list `(= (logand ,v ,(1- bytes)) 0)))))
                       (core::raise :address-map)
                       ,phys))
                `(let ((,v ,va)) ,phys)))))))

  (defun guest-address-map-body (isa body &optional (guard t))
    "BODY (forms) with each call of ISA's declared address maps read as its guarded expression; BODY
     itself when ISA declares none or no call is rewritten. A second value: true when one was"
    (let ((maps (guest-address-maps isa)) (hit nil))
      (if (null maps)
          (values body nil)
          (labels ((walk (x env)
                     (cond ((atom x) x)
                           ((eq (car x) 'quote) x)
                           ;; a LET's bindings: each variable's form in scope after it (what an address
                           ;; read through a variable reads)
                           ((and (member (car x) '(let let*)) (listp (second x)))
                            (let ((inner env) (bs nil))
                              (dolist (b (second x))
                                (if (consp b)
                                    (let ((f (walk (second b) (if (eq (car x) 'let*) inner env))))
                                      (push (list (first b) f) bs)
                                      (push (cons (first b) (sublis inner f)) inner))
                                    (push b bs)))
                              (list* (car x) (nreverse bs) (mapcar (lambda (y) (walk y inner)) (cddr x)))))
                           (t (let* ((x (cons (walk (car x) env)
                                              (if (listp (cdr x)) (mapcar (lambda (y) (walk y env)) (cdr x)) (cdr x))))
                                     (m (and (symbolp (car x)) (find (car x) maps :key #'second)))
                                     (r (and m (guest-address-map-call m x env guard))))
                                (if r (progn (setq hit t) r) x))))))
            (let ((out (mapcar (lambda (y) (walk y nil)) body)))
              (values out hit))))))

  (defun guest-address-map-writes (isa w)
    "W (symexec's writes) without the exceptions' place's write of 0, the front's prefix (header)"
    (let* ((exc (find-exceptions isa nil))
           (place (and exc (list :place (core::exct-place exc)))))
      (if place
          (remove-if (lambda (p) (and (equal (car p) place) (eql (cdr p) 0))) w)
          w)))

  (defun guest-address-map-sampling (isa insn)
    "-> (values canon base) for the samples of INSN (VERIFY-PLANS's :canon and *VERIFY-BASE*) when ISA
     declares address maps: its body with each call its physical address (where the accesses are), and an
     address in the first range, so that the samples' addresses are ones the plans take; nil otherwise"
    (let ((maps (guest-address-maps isa)))
      (when maps
        (multiple-value-bind (canon hit) (guest-address-map-body isa (insn-canon insn) nil)
          (when hit
            (values canon (+ (first (first (fifth (or (find-if #'fourth maps) (first maps))))) #x1000))))))

  (defun prove-guest-ram-window-read (isa window n guest-expr host-expr &key assume fields (reg-width 64) slots)
    "miter verification on the in-window arm of WINDOW: prove GUEST-EXPR equals HOST-EXPR under ASSUME"
    (declare (ignore window n))
    (prove-same guest-expr host-expr :fields fields :reg-width reg-width :slots slots :assume assume :isa isa))))
