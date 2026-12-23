;;;; model.lisp - CPU and GPU models: one mechanism, several models per build, resolved at transpile time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; docs/norm.md, topic 9. What a specification leaves to the implementation,
;;;; or what differs between members of a family, is a model: a name, the
;;;; family (the description it instantiates), the ISA its instructions are
;;;; defined under, features (keywords) and properties (any other key).
;;;;
;;;;   (defmodel cell :family ppc :isa ppu :endian :big
;;;;     :features (:estimate-tables :fctiw-sext :vmx-left-right) :cache-line 128)
;;;;   (defmodel r3000a :family mips :xlen 32 :features (:load-delay :gte))   ; ISA R3000A
;;;;   (defmodel host :family x86 :isa x86 :role :host :features (:sse2 :avx2))
;;;;
;;;; :role is :cpu (the default), :host (the CPU the build is for: which host
;;;; forms exist), :gpu (a GPU device the build drives, whose instructions are
;;;; its commands and register writes: src/isa/voodoo's boards; assisted by the
;;;; build's CPU host, docs/gfx.md "Hybrid GPUs") or :cost (a cost model,
;;;; cost.lisp, registers itself so). The ISA of a :cpu, :host or :gpu model
;;;; resolves MODEL-CASE and the others to it.
;;;; Every model file loaded is a model of the build: the MIPS models
;;;; coexist, each its own ISA; PowerPC's build loads one, under the ISA PPU.
;;;; :isa may list several ISAs that share one state and one model (AArch32's
;;;; A32, T32 and T16: (defmodel a9 :family a32 :isa (a32 t32 t16) ...)).
;;;;
;;;; A build's models of a family (cmake/models.cmake: XSPE_<FAMILY>_MODELS, the
;;;; models' files in the list's order). A family that says so,
;;;;
;;;;   (define-model-family a32)         before its model files load
;;;;
;;;; has its description expanded once per model of the build: its definer
;;;; defines each instruction under every model's ISA, and it gives each model
;;;; its executors and step (WITH-FAMILY-MODELS). A model whose file names an
;;;; ISA that an earlier model of the family holds gets that ISA as
;;;; <ISA>-<MODEL> (AArch32's arm946e then arm7tdmi: A32, T32, T16 the first's,
;;;; A32-ARM7TDMI, T32-ARM7TDMI, T16-ARM7TDMI the second's), so the list's
;;;; order decides the names: the first model listed keeps the ISAs' names. A
;;;; family whose models each name their own ISA (MIPS's R3000A, R5900 ...)
;;;; renames nothing.
;;;;
;;;;   (family-models family)        the build's models of FAMILY, in load order
;;;;   (model-isa-of model isa)      the ISA MODEL has for the ISA its file names
;;;;   (with-family-models (m family) form...)
;;;;                                 FORMS evaluated when it expands, once per
;;;;                                 model of FAMILY with M its name, each
;;;;                                 giving a form: their PROGN
;;;;
;;;; In a body, with the ISA in scope (isa.lisp, WITH-ISA), these are
;;;; resolved for the ISA's model when they expand:
;;;;
;;;;   (model-case (:cell form...) ((:gekko :broadway) form...) (t form...))
;;;;   (feature-case (:mmi form...) (t form...))
;;;;   (model-value :xlen)         a property, a constant
;;;;   (model-has :load-delay)     t or nil, a constant
;;;;   (with-model (isa) body...)  BODY with ISA (so its model) in scope
;;;;
;;;; and (definsn isa name enc (:feature :zbb ...) ...) defines the
;;;; instruction only when the ISA's model has every feature listed.
;;;;
;;;; The build itself is a model too (docs/design.md, "Build switches"):
;;;; cmake/switch.cmake writes <build>/gen/build.lisp,
;;;;
;;;;   (defmodel build :family build :role :build :machine :ps1 :mode :hle
;;;;     :features (:hle :interp :mips-bus))
;;;;
;;;; whose features are the build's switches that are on. Anywhere, with no
;;;; ISA in scope, these are resolved when they expand:
;;;;
;;;;   (build-case (:hle form...) (t form...))
;;;;   (build-has :hle)            t or nil, a constant
;;;;   (build-value :mode :hle)    a property (:machine, :mode), else the default
;;;;
;;;; Without a build model (a test that loads core and one area) every
;;;; switch is off and build-value gives its default.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *models* nil "every model loaded, ((name . plist) ...), the last defined first")
  (defvar *models-by-name* (make-hash-table :test 'equal) "symbol-name -> model plist")
  (defvar *isa-models* (make-hash-table :test 'eq) "an ISA -> its CPU model's name")
  (defvar *model-families* nil "the families whose description expands once per model (DEFINE-MODEL-FAMILY)")

  (defun model-family-p (family)
    (member family *model-families* :test #'same-name-p))

  (defun own-isa (isa name family)
    "ISA for model NAME of FAMILY: ISA, or <ISA>-<NAME> when an earlier model of the family holds ISA"
    (let ((holder (gethash isa *isa-models*)))
      (if (and holder (not (same-name-p holder name)) (model-family-p family)
               (same-name-p (getf (find-model holder nil) :family) family))
          (intern (format nil "~A-~A" (symbol-name isa) (symbol-name name)) (symbol-package isa))
          isa)))

  (defun register-model (name props)
    (let ((props (copy-list props)))
      (unless (getf props :isa) (setf (getf props :isa) name))
      (unless (getf props :role) (setf (getf props :role) :cpu))
      (when (and (member (getf props :role) '(:cpu :host :gpu)) (model-family-p (getf props :family)))
        (let ((isas (getf props :isa)))
          (setf (getf props :file-isa) isas
                (getf props :isa) (if (listp isas)
                                      (mapcar (lambda (i) (own-isa i name (getf props :family))) isas)
                                      (own-isa isas name (getf props :family))))))
      (setq *models* (cons (cons name props)
                           (remove name *models* :key #'car :test #'same-name-p)))
      (setf (gethash (symbol-name name) *models-by-name*) props)
      (when (member (getf props :role) '(:cpu :host :gpu))
        (let ((isas (getf props :isa)))
          (dolist (isa (if (listp isas) isas (list isas)))
            (setf (gethash isa *isa-models*) name))))
      name))

  (defun find-model (name &optional (errorp t))
    "the plist of model NAME (any package or a keyword)"
    (or (and (symbolp name) (gethash (symbol-name name) *models-by-name*))
        (and errorp (error "no model ~S is loaded (DEFMODEL)" name))))

  (defun isa-model (isa &optional (errorp t))
    "the name of ISA's model"
    (or (gethash isa *isa-models*)
        (and errorp (error "the ISA ~S has no model (DEFMODEL ... :isa ~(~A~))" isa isa))))

  (defun model-prop (model key)
    "MODEL's property KEY. Optional cost hints default to zero (unknown or disabled).
     Capacities and lines are bytes, ways count associativity, decoded cache and loop
     buffer count native entries. Latencies and penalties are cycles. Alignment applies
     when a branch crosses or ends on a window boundary (bytes)."
    (let* ((props (find-model model))
           (v (getf props key :none)))
      (if (eq v :none)
          (case key
            ((:l1i-line :l1d-line :dcache-line-bytes)
             (if (eq key :dcache-line-bytes)
                 (getf props :l1d-line (getf props :cache-line 0))
                 (getf props :cache-line 0)))
            (:icache-bytes (getf props :l1i-size 0))
            (:uop-cache-uops (getf props :uop-cache-size 0))
            (:page-bytes 4096)
            (:hot-section-name ".stext")
            (:pipe-width (getf props :dispatch 0))
            (:pipe-queue (getf props :sched 0))
            ((:ports :port-caps :port-classes :macro-fusion :branch) nil)
            ((:l1i-size :l1d-size :l1i-ways :l1d-ways :load-use-latency
              :uop-cache-size :loop-buffer-size :mispredict :taken-branch-penalty
              :branch-align-window :branch-align-penalty :vector-regs :gpr-regs) 0)
            (t (error "the model ~(~A~) has no ~S" model key)))
          v)))

  (defun model-features (model) (getf (find-model model) :features))

  (defun model-has-all (model features)
    "does MODEL have every feature of FEATURES? (a :features of :all has all)"
    (let ((fs (model-features model)))
      (or (eq fs :all) (every (lambda (f) (member f fs)) features))))

  (defun family-models (family &optional role)
    "the names of FAMILY's models (of ROLE), in load order"
    (loop for (name . props) in (reverse *models*)
          when (and (same-name-p (getf props :family) family)
                    (or (null role) (eq (getf props :role) role)))
            collect name))

  (defun model-clause (clauses test)
    (find-if (lambda (c)
               (let ((k (car c)))
                 (or (eq k t) (and (keywordp k) (funcall test k))
                     (and (consp k) (some test k)))))
             clauses))

  (defun env-model (env form)
    (isa-model (isa-in-scope env form)))

  (defun model-isa-of (model isa)
    "the ISA MODEL has for ISA, the one its file names (its own when an earlier model of its family holds it)"
    (let* ((p (find-model model)) (file (getf p :file-isa (getf p :isa))) (own (getf p :isa)))
      (cond ((and (listp file) (member isa file)) (nth (position isa file) own))
            ((eq isa file) own)
            (t (error "the model ~(~A~) names no ISA ~S (~S)" model isa file))))))

(defmacro define-model-family (family)
  "FAMILY's description expands once per model of the build (see the header)"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (unless (model-family-p ',family) (push ',family *model-families*))
     ',family))

(defmacro with-family-models ((var family) &body forms)
  "FORMS evaluated when this expands, once per model of FAMILY in load order with VAR its name; each value a
   form, the expansion their PROGN"
  `(macrolet ((%each-model ()
                (cons 'progn (mapcar (lambda (,var) (progn ,@forms)) (family-models ',family)))))
     (%each-model)))

(defmacro defmodel (name &rest props)
  "define model NAME with PROPS (:family :isa :role :doc :features, any other
   property); see the header"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (register-model ',name ',props)
     ',name))

(defmacro with-model ((isa) &body body)
  `(with-isa (,isa) ,@body))

(defmacro model-case (&rest clauses &environment env)
  (let* ((m (env-model env '(model-case)))
         (c (model-clause clauses (lambda (k) (same-name-p k m)))))
    (and c `(progn ,@(cdr c)))))

(defmacro feature-case (&rest clauses &environment env)
  (let* ((m (env-model env '(feature-case)))
         (fs (model-features m))
         (c (model-clause clauses (lambda (k) (or (eq fs :all) (member k fs))))))
    (and c `(progn ,@(cdr c)))))

(defmacro model-value (key &environment env)
  (let ((v (model-prop (env-model env `(model-value ,key)) key)))
    (if (or (consp v) (and (symbolp v) (not (keywordp v)) v (not (eq v t)))) `',v v)))

(defmacro model-has (feature &environment env)
  (and (model-has-all (env-model env `(model-has ,feature)) (list feature)) t))

;; ---- the build (cmake/switch.cmake, <build>/gen/build.lisp) ----

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun build-features ()
    "the build's switches that are on (keywords); nil without a build model"
    (getf (find-model 'build nil) :features))

  (defun host-setting-active-p (when)
    "T when WHEN matches the current build model (defmodel build).
     WHEN is NIL (always active), a feature keyword, (:any s...), (:all s...), (:not s),
     (:machine m...), (:platform p...), or (:os o...)."
    (cond ((null when) t)
          ((keywordp when) (and (member when (build-features)) t))
          ((consp when)
           (ecase (first when)
             (:any (some #'host-setting-active-p (rest when)))
             (:all (every #'host-setting-active-p (rest when)))
             (:not (not (host-setting-active-p (second when))))
             (:machine (and (member (getf (find-model 'build nil) :machine) (rest when)) t))
             (:platform (and (member (getf (find-model 'build nil) :platform :unix) (rest when)) t))
             (:os (and (member (getf (find-model 'build nil) :os :unix) (rest when)) t))))
          (t (error "define-host-setting: bad :when spec ~S" when))))

  (defun active-host-settings ()
    "Active platform settings declared via DEFINE-HOST-SETTING as cli.lisp (:setting OPTION NAME META WHAT) forms."
    (loop for (name meta what when option) in *host-settings*
          when (host-setting-active-p when)
            collect (list :setting option name meta what))))

(defmacro build-case (&rest clauses)
  (let* ((fs (build-features))
         (c (model-clause clauses (lambda (k) (member k fs)))))
    (and c `(progn ,@(cdr c)))))

(defmacro build-has (switch)
  (and (member switch (build-features)) t))

(defmacro build-value (key &optional default)
  (let ((v (getf (find-model 'build nil) key default)))
    (if (or (consp v) (and (symbolp v) (not (keywordp v)) v (not (eq v t)))) `',v v)))
;; ---- the build's models of its host (cmake/buildmodel.cmake, <build>/gen/buildmodel.lisp) ----
;;
;;   (defmodel host-facts :role :facts :build-model "portable" :cpu :x86-64-v2 :gpu :dynamic :window :dynamic)
;;
;; One value per family of host facts (docs/build-models.md): :native (probed at configure time and
;; baked), a baseline's keyword (baked, no probe), or :dynamic (only the floor baked; the run checks
;; the rest). Resolved when they expand, as BUILD-CASE is:
;;
;;   (host-model :gpu)                     :native, :dynamic or the baseline, a constant
;;   (host-dynamic-p :gpu)                 t when the family is dynamic, a constant
;;   (host-model-case :gpu (:dynamic form...) (t form...))
;;
;; Without the file (a test that loads core and one area) every family is :native.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun host-model-of (family)
    "FAMILY's value (:cpu, :gpu, :window): :native, :dynamic or a baseline's keyword"
    (unless (member family '(:cpu :gpu :window))
      (error "no host fact family ~S (:cpu, :gpu or :window; cmake/buildmodel.cmake)" family))
    (getf (find-model 'host-facts nil) family :native)))

(defmacro host-model (family)
  (host-model-of family))

(defmacro host-dynamic-p (family)
  (eq (host-model-of family) :dynamic))

(defmacro host-model-case (family &rest clauses)
  (let* ((v (host-model-of family))
         (c (model-clause clauses (lambda (k) (eq k v)))))
    (and c `(progn ,@(cdr c)))))
