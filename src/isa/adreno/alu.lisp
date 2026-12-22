;;;; alu.lisp - ir3's ALU semantics: what the conversions (cat1) and the cat2, cat3 and cat4 instructions compute.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;;   (defir3sem "add.f" (32 16) :float "fadd"
;;;;     (ir3-fres ir3-fmt (ir3-sat) (fadd ir3-fmt :rne (ir3-fin ir3-fmt (ir3-s 0)) (ir3-fin ir3-fmt (ir3-s 1)))))
;;;;
;;;; One instruction's value at each width it runs at (32: full registers; 16: half registers), in the core
;;;; vocabulary (docs/norm.md; the IEEE primitives of docs/float.md on bit patterns) and these forms:
;;;;
;;;;   ir3-w, ir3-fmt   the width (32 or 16) and its float format (:f32 or :f16), constants once registered
;;;;   (ir3-s i)        source i as the instruction reads it: a pattern of the width, its modifier applied
;;;;   (ir3-sat)        the (sat) flag, 0 or 1
;;;;   (ir3-cond)       a compare's condition, the #cond enum's value (lt le gt ge eq ne: 0 to 5)
;;;;   (ir3-round)      a conversion's rounding, the #round enum's value
;;;;   (ir3-sign), (ir3-pack)   a dot product's SRC_SIGN (#signedness) and SRC_PACK (#8bitvec2pack), 0 or 1
;;;;
;;;; Qualcomm documents none of this. The facts are Mesa's ([MESAFD], MIT): its ir3 compiler turns each NIR
;;;; operation into the instruction that computes it (ir3_compiler_nir.c's emit_alu and create_cov), so an
;;;; instruction's value on those operands is the NIR operation's, and the fourth argument of DEFIR3SEM names
;;;; that operation (or the other fact the body is written from). The widths are checked against the
;;;; encoding (the leaf's FULL: a bit of the word, or fixed by the leaf). What Mesa states about the instruction
;;;; itself is kept with it: which sources take which modifier (ir3.c's ir3_cat2_absneg and ir3_cat3_absneg),
;;;; what a modifier does and in which order (ir3_shader.c's ir3_evaluate_src_mods), which instructions take
;;;; (sat) (instr-a3xx.h's is_sat_compatible), the widths (ir3.h's cat3_half_opc and cat4_half_opc; ir3_cf.c:
;;;; "mul.s24/u24 always return 32b result", "mad.x24 doesn't work with 16-bit in/out"), denormals
;;;; (ir3_shader.c: "float ALU input and outputs flush", the modifiers do not; tu_device.cc: 32-bit ones
;;;; always, 16-bit ones up to the a7xx). An instruction Mesa's compiler never emits has no fact to be
;;;; written from: IR3-ALU-NOT-DESCRIBED lists each with why.
;;;;
;;;; The judge is NIR's constant folding (tests/isa/adreno/alujudge.lisp, REGEN mode), run on Mesa's own libnir.
;;;; What it cannot judge is written as what it is: a value NIR calls poison (a float out of the integer's
;;;; range) is (undefined w); a result within a bound is FAPPROX; and README.md lists what only a device
;;;; settles (which NaN a NaN result is, the rounding of a conversion that names none).
;;;;
;;;;   (find-ir3-sem "add.f" 32)        the semantics (an IR3-SEM) of the instruction at that width, or nil
;;;;   (ir3-sem-list)                   every one, by name and width
;;;;   (ir3-sem-form sem &key srcs mods sat cond round)   its value form, the state forms replaced: SRCS the
;;;;                                    sources' forms, MODS each source's modifiers ((:fneg) (:fabs :fneg) ...)
;;;;   (find-ir3-cov "f32" "f16")       a conversion's (cat1 mov with SRC_TYPE and DST_TYPE, the #type names)
;;;; From these and the leaves come the ISA's DEFINSNs, one a leaf (DEFINE-IR3-ALU-INSNS, at the end).
;;;;
;;;;   (ir3-alu-not-described)          ((name why) ...): the model's cat2, cat3 and cat4 instructions with no
;;;;                                    semantics here

(in-package :isa.adreno)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *ir3-op-classes* '(:flow :mov :interp :vec :tex :mem :sync)
    "non-ALU instruction semantic classes registered by DEFIR3SEM (ir3sem.lisp)")
  (defstruct (ir3-sem (:conc-name ir3s-)) name width class mods fact body)
  (defstruct (ir3-op-sem (:conc-name ir3o-)) name category class widths fact body)
  (defvar *ir3-sems* (make-hash-table :test 'equal) "\"name/width\" -> IR3-SEM")
  (defvar *ir3-sem-order* nil "the keys of *IR3-SEMS*, the last defined first")
  (defvar *ir3-op-sems* (make-hash-table :test 'equal) "\"name\" -> IR3-OP-SEM")
  (defvar *ir3-op-sem-order* nil "the keys of *IR3-OP-SEMS*, the last defined first")
  (defvar *ir3-covs* nil "((src dst fact body) ...), the last defined first")
  (defvar *ir3-alu-none* nil "((name why) ...), the last defined first")
  (defvar *ir3-op-none* nil "((name why) ...), the last defined first")

  (defun ir3-f16-flushes-p ()
    "whether the model's 16-bit float instructions flush denormals (tu_device.cc: up to the a7xx)"
    (let ((v (model-prop (adreno-model) :f16-denormals)))
      (ecase v (:flush t) (:keep nil))))

  (defun ir3-class-mods (class nsrc)
    "the modifiers each of NSRC sources may carry, by the instruction's class (ir3_cat2_absneg,
     ir3_cat3_absneg): a list of lists"
    (if (consp class)
        class
        (make-list nsrc :initial-element
                   (ecase class
                     (:float '(:fabs :fneg))  ; cat2's float instructions
                     (:fneg '(:fneg))         ; cat3's float instructions
                     (:sint '(:sabs :sneg))   ; absneg.s
                     (:bit '(:bnot))          ; cat2's bitwise instructions
                     ;; sel.b's (neg) flips the sign bit; the a7xx on, and the a6xx gen 4 (has_sel_b_fneg)
                     (:sel (when (>= (ir3-gen) 700) '(:fneg)))
                     (:none nil)))))

  (defun ir3-count-srcs (body)
    "one more than the highest i of an (ir3-s i) in BODY"
    (let ((n 0))
      (labels ((walk (x)
                 (when (consp x)
                   (if (and (eq (car x) 'ir3-s) (integerp (second x)))
                       (setq n (max n (1+ (second x))))
                       (progn (walk (car x)) (walk (cdr x)))))))
        (walk body))
      n))

  (defun ir3-encoded-widths (name)
    "the widths instruction NAME's encoding has: both where FULL is a field of the word (cat2, cat4, cat3's
     shrm and its kin), one where the leaf fixes it (cat3's pairs: mad.f32 and mad.f16); and whether (sat) is
     a field of it"
    (let ((ls (remove-if-not (lambda (l) (and (string= (ir3-leaf-name l) name) (string= (ir3-leaf-root l) "#instruction")))
                             *ir3-all-leaves*))
          (widths nil) (sat nil))
      (unless ls (error "defir3sem ~A: no ir3 instruction of that name (gen/ir3.lisp)" name))
      (dolist (l ls (values (sort widths #'>) sat))
        (when (find "SAT" (ir3-leaf-fields l) :key #'first :test #'string=) (setq sat t))
        (let ((d (find "FULL" (ir3-leaf-prop l :derived) :key #'first :test #'string=)))
          (cond ((find "FULL" (ir3-leaf-fields l) :key #'first :test #'string=) (pushnew 32 widths) (pushnew 16 widths))
                ((and d (string= (second d) "#true")) (pushnew 32 widths))
                ((and d (string= (second d) "#false")) (pushnew 16 widths))
                (t (error "defir3sem ~A: its leaf has no FULL, field or derived (gen/ir3.lisp)" name)))))))

  (defun ir3-reads-p (body form)
    (labels ((walk (x) (and (consp x) (or (equal x form) (walk (car x)) (walk (cdr x))))))
      (walk body)))

  (defun register-ir3-sem (name widths class fact body)
    (multiple-value-bind (encoded sat) (ir3-encoded-widths name)
      (when (and (ir3-reads-p body '(ir3-sat)) (not sat))
        (error "defir3sem ~A reads (ir3-sat), and the instruction's word has no SAT field" name))
      (dolist (w widths name)
        (unless (member w encoded)
          (error "defir3sem ~A: width ~S given, and its encoding has ~{~D~^ and ~} bits (the leaf's FULL)" name w encoded))
        (let* ((b (sublis `((ir3-w . ,w) (ir3-fmt . ,(if (= w 32) :f32 :f16))) body))
               (key (format nil "~A/~D" name w)))
          (unless (gethash key *ir3-sems*) (push key *ir3-sem-order*))
          (setf (gethash key *ir3-sems*)
                (make-ir3-sem :name name :width w :class class :mods (ir3-class-mods class (ir3-count-srcs b))
                              :fact fact :body b))))))

  (defun find-ir3-sem (name width)
    "the semantics of instruction NAME at WIDTH (32 or 16), or nil"
    (gethash (format nil "~A/~D" name width) *ir3-sems*))

  (defun ir3-sem-list ()
    "every semantics, in the order written"
    (mapcar (lambda (k) (gethash k *ir3-sems*)) (reverse *ir3-sem-order*)))

  (defun ir3-mod-form (mod w x)
    "the form of X (a W-bit pattern) under the source modifier MOD, as ir3_evaluate_src_mods has it: the
     float ones touch the sign bit alone (no flush, a NaN kept), the integer ones wrap to the width"
    (let ((sign (ash 1 (1- w))))
      (ecase mod
        (:fabs `(logand ,x ,(1- sign)))
        (:fneg `(logxor ,x ,sign))
        (:sabs `(wrap ,w (abs (sext ,w ,x))))
        (:sneg `(wrap ,w (- ,x)))
        (:bnot `(wrap ,w (lognot ,x))))))

  (defun ir3-apply-mods (name w allowed mods x)
    "X under MODS, applied in ir3_evaluate_src_mods's order (abs before neg); a modifier the source does not
     take is refused, naming it and those it takes"
    (dolist (m mods)
      (unless (member m allowed)
        (error "~A at ~D bits: a source that takes ~:[no modifier~;~:*~{~(~S~)~^, ~}~] was given ~(~S~)" name w
               allowed m)))
    (dolist (m '(:sabs :fabs :sneg :fneg :bnot) x)
      (when (member m mods) (setq x (ir3-mod-form m w x)))))

  (defun ir3-subst-state (body alist)
    "BODY with each state form ((ir3-s 0), (ir3-sat) ...) replaced by its form in ALIST"
    (labels ((walk (x)
               (cond ((atom x) x)
                     ((assoc x alist :test #'equal) (cdr (assoc x alist :test #'equal)))
                     (t (cons (walk (car x)) (walk (cdr x)))))))
      (walk body)))

  (defun ir3-sem-form (sem &key (srcs '(s0 s1 s2)) mods (sat 0) (cond 0) (round 0) (sign 0) (pack 0))
    "SEM's value as a form: (ir3-s i) is the i-th of SRCS under the i-th of MODS, (ir3-sat), (ir3-cond),
     (ir3-round), (ir3-sign) and (ir3-pack) the forms given"
    (ir3-subst-state
     (ir3s-body sem)
     (append (loop for allowed in (ir3s-mods sem) for i from 0
                   collect (cons `(ir3-s ,i)
                                 (ir3-apply-mods (ir3s-name sem) (ir3s-width sem) allowed (nth i mods) (nth i srcs))))
             `(((ir3-sat) . ,sat) ((ir3-cond) . ,cond) ((ir3-round) . ,round) ((ir3-sign) . ,sign)
               ((ir3-pack) . ,pack)))))

  (defparameter *ir3-types*
    '(("f16" 16 :float) ("f32" 32 :float) ("u16" 16 :unsigned) ("u32" 32 :unsigned) ("s16" 16 :signed)
      ("s32" 32 :signed))
    "the #type names a conversion is described for: width and kind (the 8-bit types are not: README.md)")

  (defun ir3-type (name)
    (or (assoc name *ir3-types* :test #'string=)
        (error "the ir3 type ~A has no conversion described (those that have: ~{~A~^ ~})" name
               (mapcar #'first *ir3-types*))))

  (defun find-ir3-cov (src dst)
    "the conversion from type SRC to type DST: (src dst fact body), BODY over (ir3-s 0) and (ir3-round); nil
     when the pair has none (the same type is a move)"
    (ir3-type src)
    (ir3-type dst)
    (find-if (lambda (c) (and (string= (first c) src) (string= (second c) dst))) *ir3-covs*))

  (defun ir3-cov-form (cov &key (src 's0) (round 0))
    (ir3-subst-state (fourth cov) `(((ir3-s 0) . ,src) ((ir3-round) . ,round))))

  (defun ir3-leaf-category (leaf)
    "the ir3 category keyword (:cat0 .. :cat7) of instruction LEAF"
    (let ((chain (ir3-leaf-prop leaf :chain)) (name (ir3-leaf-name leaf)))
      (cond ((member "#instruction-cat0" chain :test #'string=) :cat0)
            ((member "#instruction-cat1" chain :test #'string=) :cat1)
            ((member "#instruction-cat2" chain :test #'string=) :cat2)
            ((member "#instruction-cat3-base" chain :test #'string=) :cat3)
            ((member "#instruction-cat4" chain :test #'string=) :cat4)
            ((member "#instruction-cat5" chain :test #'string=) :cat5)
            ((member "#instruction-cat6" chain :test #'string=) :cat6)
            ((member "#instruction-cat7" chain :test #'string=) :cat7)
            ((string= name "tcinv") :cat5)
            ((string= name "alias") :cat7)
            (t (error "ir3 instruction ~A has no known category (~{~A~^ ~})" name chain)))))

  (defun ir3-class-category-ok-p (class cat)
    (ecase class
      (:flow (eq cat :cat0))
      (:mov (eq cat :cat1))
      (:interp (eq cat :cat2))
      (:vec (eq cat :cat3))
      (:tex (eq cat :cat5))
      (:mem (eq cat :cat6))
      (:sync (eq cat :cat7))))

  (defun ir3-leaf-field-names (leaves)
    "every field or derived-field name present on any of LEAVES (including override cases)"
    (let ((names nil))
      (dolist (l leaves names)
        (dolist (f (ir3-leaf-fields l)) (pushnew (first f) names :test #'string=))
        (dolist (d (ir3-leaf-prop l :derived)) (pushnew (first d) names :test #'string=))
        (dolist (c (ir3-leaf-prop l :cases))
          (dolist (f (getf c :fields)) (pushnew (first f) names :test #'string=))
          (dolist (d (getf c :derived)) (pushnew (first d) names :test #'string=))))))

  (defun ir3-check-op-fields (name leaves body)
    "refuse any (ir3-fld NAME) in BODY that no leaf of instruction NAME defines"
    (let ((known (ir3-leaf-field-names leaves)))
      (labels ((walk (x)
                 (when (consp x)
                   (if (and (eq (car x) 'ir3-fld) (stringp (second x)))
                       (unless (member (second x) known :test #'string=)
                         (error "defir3sem ~A: references field ~A, which no leaf of ~A defines (fields: ~{~A~^ ~})"
                                name (second x) name (sort (copy-list known) #'string<)))
                       (progn (walk (car x)) (walk (cdr x)))))))
        (walk body))))

  (defun register-ir3-op-sem (name widths class fact body)
    (let ((ls (remove-if-not (lambda (l) (and (string= (ir3-leaf-name l) name)
                                              (string= (ir3-leaf-root l) "#instruction")))
                             *ir3-all-leaves*)))
      (unless ls (error "defir3sem ~A: no ir3 instruction of that name (gen/ir3.lisp)" name))
      (let ((cat (ir3-leaf-category (first ls))))
        (unless (ir3-class-category-ok-p class cat)
          (error "defir3sem ~A: class ~S does not match category ~S" name class cat))
        (ir3-check-op-fields name ls body)
        (unless (gethash name *ir3-op-sems*) (push name *ir3-op-sem-order*))
        (setf (gethash name *ir3-op-sems*)
              (make-ir3-op-sem :name name :category cat :class class :widths widths :fact fact :body body))
        name)))

  (defun find-ir3-op-sem (name)
    "the non-ALU semantics (an IR3-OP-SEM) of instruction NAME, or nil"
    (gethash name *ir3-op-sems*))

  (defun ir3-op-sem-list ()
    "every non-ALU semantics, in the order written"
    (mapcar (lambda (k) (gethash k *ir3-op-sems*)) (reverse *ir3-op-sem-order*)))

  (defun ir3-op-not-described ()
    "((name why) ...): every instruction of the model with neither ALU nor non-ALU semantics, in gen/ir3.lisp's order"
    (let ((out nil))
      (dolist (l (ir3-leaves) (nreverse out))
        (let* ((name (ir3-leaf-name l))
               (why (or (second (assoc name *ir3-op-none* :test #'string=))
                        (second (assoc name *ir3-alu-none* :test #'string=))))
               (has (or (find-ir3-sem name 32) (find-ir3-sem name 16) (find-ir3-op-sem name))))
          (cond ((and (assoc name *ir3-op-none* :test #'string=) has)
                 (error "~A has a semantics and a defir3opnone reason (~A)" name why))
                (has nil)
                (why (push (list name why) out))
                (t (error "the ir3 instruction ~A has neither a semantics nor a reason for none" name)))))))

  (defun ir3-no-source (name)
    "why instruction NAME has neither an ALU nor a non-ALU semantics (DEFIR3NONE, DEFIR3OPNONE), or nil when it has one"
    (let ((why (or (assoc name *ir3-op-none* :test #'string=) (assoc name *ir3-alu-none* :test #'string=))))
      (and why (not (find-ir3-op-sem name)) (second why))))

  (defun ir3-alu-not-described ()
    "((name why) ...): the model's cat2, cat3 and cat4 instructions this file gives no semantics, and those
     it gives one at one width only, in gen/ir3.lisp's order"
    (let ((out nil))
      (dolist (l (ir3-leaves) (nreverse out))
        (let ((name (ir3-leaf-name l)))
          (when (intersection '("#instruction-cat2" "#instruction-cat3-base" "#instruction-cat4")
                              (ir3-leaf-prop l :chain) :test #'string=)
            (let ((why (second (assoc name *ir3-alu-none* :test #'string=)))
                  (has (or (find-ir3-sem name 32) (find-ir3-sem name 16))))
              (cond ((and why has) (error "~A has a semantics and a reason for none (~A)" name why))
                    (why (push (list name why) out))
                    ((not has) (error "the ir3 instruction ~A has neither a semantics nor a reason for none ~
                                       (src/isa/adreno/alu.lisp)" name))))))))))

(defmacro defir3sem (name widths class fact &body body)
  "the semantics of instruction NAME at each of WIDTHS; CLASS is either an ALU modifier class (:float :fneg
   :sint :bit :none, or a list of each source's) or a non-ALU instruction class (:flow :mov :interp :vec :tex
   :mem :sync); FACT names what the body is written from"
  (unless (= (length body) 1) (error "defir3sem ~A: one value form, not ~D" name (length body)))
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     ,(if (member class *ir3-op-classes*)
          `(register-ir3-op-sem ,name ',widths ',class ,fact ',(first body))
          `(register-ir3-sem ,name ',widths ',class ,fact ',(first body)))))

(defmacro defir3cov (src dst fact &body body)
  "the conversion from type SRC to type DST (a cat1 mov whose types differ: Mesa's cov)"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (ir3-type ,src)
     (ir3-type ,dst)
     (push (list ,src ,dst ,fact ',(first body)) *ir3-covs*)
     ,dst))

(defmacro defir3none (why &rest names)
  "cat2, cat3 and cat4 instructions with no pure ALU semantics here, and why"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (dolist (n ',names) (push (list n ,why) *ir3-alu-none*))))

(defmacro defir3opnone (why &rest names)
  "non-ALU instructions with no semantics here, and why"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (dolist (n ',names) (push (list n ,why) *ir3-op-none*))))

;;; ---- floats: denormals, (sat), the minimum and maximum ------------------------------------------------
;;; "Float ALU input and outputs flush" (ir3_shader.c): a denormal operand is read as a zero of its sign and
;;; a denormal result written as one; 32-bit ones on every chip, 16-bit ones where the model says so.

(defmacro ir3-fin (fmt x)
  "the float operand X as a float instruction reads it"
  (if (or (eq fmt :f32) (ir3-f16-flushes-p)) `(fdaz ,fmt ,x) x))

(defmacro ir3-fout (fmt x)
  "the float result X as a float instruction writes it"
  (if (or (eq fmt :f32) (ir3-f16-flushes-p)) `(fftz ,fmt ,x) x))

;; (sat) on a float result clamps it to [0, 1]: emit_alu writes NIR's fsat as (sat) on the instruction that
;; made the value, or as max.f x, x with (sat). fsat is min(max(x, 0), 1) with a NaN giving the other
;; operand: a NaN and -0 give +0.
(defmacro ir3-fsat (fmt x)
  (let ((v (gensym "V")) (one (ecase fmt (:f32 #x3F800000) (:f16 #x3C00))))
    `(let ((,v ,x))
       (cond ((fnan-p ,fmt ,v) 0)
             ((= (fle ,fmt ,v 0) 1) 0)
             ((= (fle ,fmt ,one ,v) 1) ,one)
             (t ,v)))))

(defmacro ir3-fres (fmt sat x)
  "the float result X written: flushed, and clamped to [0, 1] when SAT is 1"
  (let ((r (gensym "R")))
    `(let ((,r (ir3-fout ,fmt ,x)))
       (if (= ,sat 1) (ir3-fsat ,fmt ,r) ,r))))

;; NIR's fmin and fmax (util_min_num, util_max_num): a NaN gives the other operand, quiet or signaling; two
;; NaNs a NaN; -0 is below +0.
(defmacro ir3-fmin (fmt a b)
  (let ((x (gensym "X")) (y (gensym "Y")))
    `(let ((,x ,a) (,y ,b))
       (cond ((fnan-p ,fmt ,x) ,y) ((fnan-p ,fmt ,y) ,x) (t (fmin ,fmt ,x ,y))))))
(defmacro ir3-fmax (fmt a b)
  (let ((x (gensym "X")) (y (gensym "Y")))
    `(let ((,x ,a) (,y ,b))
       (cond ((fnan-p ,fmt ,x) ,y) ((fnan-p ,fmt ,y) ,x) (t (fmax ,fmt ,x ,y))))))

;; a compare's condition on the order of two values: X < Y, X = Y and "neither is a NaN" as 0 or 1. With a
;; NaN lt, le, gt, ge and eq are 0 and ne is 1 (NIR's flt, fge, feq and fneu, the four emit_alu uses; le and
;; gt are read the same way from their names).
(defmacro ir3-cond-value (cond lt eq ordered)
  (let ((l (gensym "L")) (e (gensym "E")) (o (gensym "O")))
    `(let ((,l ,lt) (,e ,eq) (,o ,ordered))
       (case ,cond
         (0 ,l)
         (1 (logior ,l ,e))
         (2 (logand ,o (logxor 1 (logior ,l ,e))))
         (3 (logand ,o (logxor 1 ,l)))
         (4 ,e)
         (5 (logxor 1 ,e))
         (t (undefined 1))))))

;;; ---- cat2: floats ----------------------------------------------------------------------------------------

(defir3sem "add.f" (32 16) :float "fadd; fsub with (neg) on the second source"
  (ir3-fres ir3-fmt (ir3-sat) (fadd ir3-fmt :rne (ir3-fin ir3-fmt (ir3-s 0)) (ir3-fin ir3-fmt (ir3-s 1)))))
(defir3sem "mul.f" (32 16) :float "fmul"
  (ir3-fres ir3-fmt (ir3-sat) (fmul ir3-fmt :rne (ir3-fin ir3-fmt (ir3-s 0)) (ir3-fin ir3-fmt (ir3-s 1)))))
(defir3sem "min.f" (32 16) :float "fmin"
  (ir3-fres ir3-fmt (ir3-sat) (ir3-fmin ir3-fmt (ir3-fin ir3-fmt (ir3-s 0)) (ir3-fin ir3-fmt (ir3-s 1)))))
(defir3sem "max.f" (32 16) :float "fmax; fsat as max.f x, x with (sat)"
  (ir3-fres ir3-fmt (ir3-sat) (ir3-fmax ir3-fmt (ir3-fin ir3-fmt (ir3-s 0)) (ir3-fin ir3-fmt (ir3-s 1)))))
;; fsign: a NaN gives +0, a zero itself, any other value 1 with its sign
(defir3sem "sign.f" (32 16) :float "fsign"
  (ir3-fres ir3-fmt (ir3-sat)
            (let ((x (ir3-fin ir3-fmt (ir3-s 0))))
              (cond ((fnan-p ir3-fmt x) 0)
                    ((fzero-p ir3-fmt x) x)
                    (t (fcopysign ir3-fmt (int-to-f ir3-fmt :rne 1) x))))))
;; the compare's 1 or 0 is an integer of the width (NIR's booleans, kept as 0 and 1 in a register)
(defir3sem "cmps.f" (32 16) :float "flt, fge, feq, fneu (COND lt, ge, eq, ne)"
  (let ((x (ir3-fin ir3-fmt (ir3-s 0))) (y (ir3-fin ir3-fmt (ir3-s 1))))
    (ir3-cond-value (ir3-cond) (flt ir3-fmt x y) (feq ir3-fmt x y) (logxor 1 (funord ir3-fmt x y)))))
(defir3sem "absneg.f" (32 16) :float "fneg and fabs: the source's (neg) and (abs)"
  (ir3-fres ir3-fmt (ir3-sat) (ir3-fin ir3-fmt (ir3-s 0))))
(defir3sem "floor.f" (32 16) :float "ffloor"
  (ir3-fres ir3-fmt (ir3-sat) (fround-int ir3-fmt :rdn (ir3-fin ir3-fmt (ir3-s 0)))))
(defir3sem "ceil.f" (32 16) :float "fceil"
  (ir3-fres ir3-fmt (ir3-sat) (fround-int ir3-fmt :rup (ir3-fin ir3-fmt (ir3-s 0)))))
(defir3sem "rndne.f" (32 16) :float "fround_even"
  (ir3-fres ir3-fmt (ir3-sat) (fround-int ir3-fmt :rne (ir3-fin ir3-fmt (ir3-s 0)))))
(defir3sem "trunc.f" (32 16) :float "ftrunc"
  (ir3-fres ir3-fmt (ir3-sat) (fround-int ir3-fmt :rtz (ir3-fin ir3-fmt (ir3-s 0)))))

;;; ---- cat2: integers --------------------------------------------------------------------------------------
;;; add.u and add.s, sub.u and sub.s differ under (sat) alone: the unsigned or the signed range.

(defir3sem "add.u" (32 16) :none "iadd; uadd_sat with (sat)"
  (if (= (ir3-sat) 1)
      (satu ir3-w (+ (ir3-s 0) (ir3-s 1)))
      (wrap ir3-w (+ (ir3-s 0) (ir3-s 1)))))
(defir3sem "add.s" (32 16) :none "iadd_sat with (sat); without, the wrapped sum (add.u's, ir3_try_swap_signedness)"
  (if (= (ir3-sat) 1)
      (wrap ir3-w (sats ir3-w (+ (sext ir3-w (ir3-s 0)) (sext ir3-w (ir3-s 1)))))
      (wrap ir3-w (+ (ir3-s 0) (ir3-s 1)))))
(defir3sem "sub.u" (32 16) :none "isub; usub_sat with (sat)"
  (if (= (ir3-sat) 1)
      (satu ir3-w (- (ir3-s 0) (ir3-s 1)))
      (wrap ir3-w (- (ir3-s 0) (ir3-s 1)))))
(defir3sem "sub.s" (32 16) :none "isub_sat with (sat); without, the wrapped difference (sub.u's)"
  (if (= (ir3-sat) 1)
      (wrap ir3-w (sats ir3-w (- (sext ir3-w (ir3-s 0)) (sext ir3-w (ir3-s 1)))))
      (wrap ir3-w (- (ir3-s 0) (ir3-s 1)))))
(defir3sem "cmps.u" (32 16) :none "ult, uge (COND lt, ge)"
  (ir3-cond-value (ir3-cond) (b2i (< (ir3-s 0) (ir3-s 1))) (b2i (= (ir3-s 0) (ir3-s 1))) 1))
(defir3sem "cmps.s" (32 16) :none "ilt, ige, ieq, ine (COND lt, ge, eq, ne)"
  (ir3-cond-value (ir3-cond) (b2i (< (sext ir3-w (ir3-s 0)) (sext ir3-w (ir3-s 1)))) (b2i (= (ir3-s 0) (ir3-s 1))) 1))
(defir3sem "min.u" (32 16) :none "umin" (min (ir3-s 0) (ir3-s 1)))
(defir3sem "max.u" (32 16) :none "umax" (max (ir3-s 0) (ir3-s 1)))
(defir3sem "min.s" (32 16) :none "imin"
  (wrap ir3-w (min (sext ir3-w (ir3-s 0)) (sext ir3-w (ir3-s 1)))))
(defir3sem "max.s" (32 16) :none "imax"
  (wrap ir3-w (max (sext ir3-w (ir3-s 0)) (sext ir3-w (ir3-s 1)))))
(defir3sem "absneg.s" (32 16) :sint "ineg and iabs: the source's (neg) and (abs)" (ir3-s 0))
(defir3sem "and.b" (32 16) :bit "iand" (logand (ir3-s 0) (ir3-s 1)))
(defir3sem "or.b" (32 16) :bit "ior" (logior (ir3-s 0) (ir3-s 1)))
(defir3sem "xor.b" (32 16) :bit "ixor" (logxor (ir3-s 0) (ir3-s 1)))
(defir3sem "not.b" (32 16) :bit "inot" (wrap ir3-w (lognot (ir3-s 0))))
;; the 24-bit multiplies give 32 bits whatever their sources' size (ir3_cf.c); emit_alu uses mul.s24 for a
;; 16-bit imul too, whose 16 bits are the product's low ones
(defir3sem "mul.u24" (32) :none "umul24"
  (wrap 32 (* (wrap 24 (ir3-s 0)) (wrap 24 (ir3-s 1)))))
(defir3sem "mul.s24" (32) :none "imul24"
  (wrap 32 (* (sext 24 (ir3-s 0)) (sext 24 (ir3-s 1)))))
(defir3sem "mul.s24" (16) :none "imul at 16 bits (the low 16 bits of the 32 the instruction gives)"
  (wrap 16 (* (ir3-s 0) (ir3-s 1))))
(defir3sem "mull.u" (32) :none "umul_16x16"
  (* (wrap 16 (ir3-s 0)) (wrap 16 (ir3-s 1))))
(defir3sem "bfrev.b" (32 16) :bit "bitfield_reverse" (bitrev ir3-w (ir3-s 0)))
;; no bit set gives -1 (ufind_msb_rev: nir_opt_algebraic's ufind_msb and emit_alu's find_lsb, clz.b of
;; bfrev.b, both rest on it)
(defir3sem "clz.b" (32) :bit "ufind_msb_rev; find_lsb as clz.b of bfrev.b"
  (if (= (ir3-s 0) 0) #xFFFFFFFF (clz 32 (ir3-s 0))))
;; the first bit from the top that differs from the sign bit; 0 and -1 have none: -1
(defir3sem "clz.s" (32) :none "ifind_msb_rev"
  (if (or (= (ir3-s 0) 0) (= (ir3-s 0) #xFFFFFFFF)) #xFFFFFFFF (+ 1 (cls 32 (ir3-s 0)))))
;; a shift's amount is the second source's low bits, as many as index the width ("what the hardware does for
;; a half operand", resize_shift_amount)
(defir3sem "shl.b" (32 16) :bit "ishl"
  (wrap ir3-w (ash (ir3-s 0) (logand (ir3-s 1) (- ir3-w 1)))))
(defir3sem "shr.b" (32 16) :bit "ushr"
  (ash (ir3-s 0) (- (logand (ir3-s 1) (- ir3-w 1)))))
(defir3sem "ashr.b" (32 16) :bit "ishr"
  (wrap ir3-w (ash (sext ir3-w (ir3-s 0)) (- (logand (ir3-s 1) (- ir3-w 1))))))
(defir3sem "mgen.b" (32) :bit "bfm: a mask of (source 0's low 5 bits) ones at (source 1's low 5 bits)"
  (wrap 32 (ash (- (ash 1 (logand (ir3-s 0) 31)) 1) (logand (ir3-s 1) 31))))
(defir3sem "getbit.b" (32 16) :bit "bitnz; bitz with (not) on the first source"
  (logand 1 (ash (ir3-s 0) (- (logand (ir3-s 1) (- ir3-w 1))))))
;; emit_alu counts a 32-bit value's bits 16 at a time from the a5xx on: only the 16-bit form is a fact
(defir3sem "cbits.b" (16) :bit "bit_count, 16 bits at a time" (logcount (ir3-s 0)))

;;; ---- cat3 ------------------------------------------------------------------------------------------------
;;; The 16-bit forms are instructions of their own (cat3_half_opc): mad.f16, sel.b16, sad.s16.

;; "at least on a6xx+ mad is unfused" (emit_alu): the product rounded and flushed, then the sum
(defir3sem "mad.f32" (32) :fneg "fmad"
  (ir3-fres :f32 (ir3-sat)
            (fadd :f32 :rne (ir3-fout :f32 (fmul :f32 :rne (ir3-fin :f32 (ir3-s 0)) (ir3-fin :f32 (ir3-s 1))))
                  (ir3-fin :f32 (ir3-s 2)))))
(defir3sem "mad.f16" (16) :fneg "fmad at 16 bits"
  (ir3-fres :f16 (ir3-sat)
            (fadd :f16 :rne (ir3-fout :f16 (fmul :f16 :rne (ir3-fin :f16 (ir3-s 0)) (ir3-fin :f16 (ir3-s 1))))
                  (ir3-fin :f16 (ir3-s 2)))))
(defir3sem "mad.s24" (32) :none "imad24_ir3"
  (wrap 32 (+ (* (sext 24 (ir3-s 0)) (sext 24 (ir3-s 1))) (ir3-s 2))))
;; the low half of source 0 times the high half of source 1, shifted up 16, plus source 2: emit_alu's own
;; expansion for the scalar ALU (shr.b, mull.u, shl.b, add.u), and the middle terms of ir3_nir_imul.py's
;; 32-bit product. NIR's folding of imadsh_mix16 gives source 2 alone (README.md's erratum M-6).
(defir3sem "madsh.m16" (32) :none "imadsh_mix16, as emit_alu expands it for the scalar ALU"
  (wrap 32 (+ (ash (* (wrap 16 (ir3-s 0)) (ash (ir3-s 1) -16)) 16) (ir3-s 2))))
;; the second source chooses: the first when it is not zero, else the third. No flush: "source modifiers
;; don't flush for mov and sel". (neg) on a source where the model has it (has_sel_b_fneg: the a6xx gen 4 on).
(defir3sem "sel.b32" (32) :sel "bcsel; icsel_eqz with the first and third sources exchanged"
  (if (/= (ir3-s 1) 0) (ir3-s 0) (ir3-s 2)))
(defir3sem "sel.b16" (16) :sel "bcsel at 16 bits"
  (if (/= (ir3-s 1) 0) (ir3-s 0) (ir3-s 2)))
;; the sum of three; (neg) on the second alone. Mesa emits it where the chip has_sad (the a6xx gen 4 on).
(defir3sem "sad.s32" (32) (nil (:sneg) nil) "iadd3"
  (wrap 32 (+ (ir3-s 0) (ir3-s 1) (ir3-s 2))))
(defir3sem "sad.s16" (16) (nil (:sneg) nil) "iadd3 at 16 bits"
  (wrap 16 (+ (ir3-s 0) (ir3-s 1) (ir3-s 2))))
;; a shift and a logic operation in one: the first source is the amount (its low bits, as a shift's), the
;; second the value, the third the mask or the bits merged
(defir3sem "shrm" (32 16) :none "shrm_ir3 (value, amount, mask as sources 1, 0, 2)"
  (logand (ash (ir3-s 1) (- (logand (ir3-s 0) (- ir3-w 1)))) (ir3-s 2)))
(defir3sem "shlm" (32 16) :none "shlm_ir3"
  (logand (wrap ir3-w (ash (ir3-s 1) (logand (ir3-s 0) (- ir3-w 1)))) (ir3-s 2)))
(defir3sem "shrg" (32 16) :none "shrg_ir3"
  (logior (ash (ir3-s 1) (- (logand (ir3-s 0) (- ir3-w 1)))) (ir3-s 2)))
(defir3sem "shlg" (32 16) :none "shlg_ir3"
  (logior (wrap ir3-w (ash (ir3-s 1) (logand (ir3-s 0) (- ir3-w 1)))) (ir3-s 2)))
(defir3sem "andg" (32 16) :none "andg_ir3"
  (logior (logand (ir3-s 0) (ir3-s 1)) (ir3-s 2)))

;;; The 8-bit dot products (emit_alu_dot_4x8_as_dp4acc, _as_dp2acc): the first two sources are four bytes
;;; each, the third the sum they are added to. SRC_SIGN says how the first source's bytes are read ("the LHS
;;; signedness attribute": .unsigned, or .mixed for signed); the second's are unsigned.

(defmacro ir3-dot8 (a b from count a-signed b-signed)
  "the sum of the products of bytes FROM to FROM + COUNT - 1 of A and B, each read signed where its flag is 1"
  (let ((x (gensym "X")) (y (gensym "Y")))
    `(let ((,x ,a) (,y ,b))
       (+ ,@(loop for k from from below (+ from count)
                  collect `(* (if (= ,a-signed 1) (sext 8 (ash ,x ,(* -8 k))) (wrap 8 (ash ,x ,(* -8 k))))
                              (if (= ,b-signed 1) (sext 8 (ash ,y ,(* -8 k))) (wrap 8 (ash ,y ,(* -8 k))))))))))

;; dp4acc on a chip Mesa calls compliant (has_compliant_dp4acc, the a7xx gen 3 on): SRC_PACK is there "the
;; RHS signedness attribute" (.high: the second source's bytes signed, OpSDot), and (sat) clamps the sum,
;; to the unsigned range for unsigned bytes. On the others Mesa writes neither: "for some reason (sat)
;; doesn't work in unsigned case", and no signed second source. What Mesa never writes is (undefined 32).
(defmacro ir3-dp4-result (sign pack sat dot acc)
  (let ((d (gensym "D")) (c (gensym "C")))
    `(let ((,d ,dot) (,c ,acc))
       (cond ,@(if (model-prop (adreno-model) :dp4acc-compliant)
                   `(((and (= ,sign 0) (= ,pack 1)) (undefined 32)))
                   `(((= ,pack 1) (undefined 32))
                     ((and (= ,sign 0) (= ,sat 1)) (undefined 32))))
             ((= ,sat 0) (wrap 32 (+ ,d ,c)))
             ((= ,sign 0) (satu 32 (+ ,d ,c)))
             (t (wrap 32 (sats 32 (+ ,d (sext 32 ,c)))))))))

(defir3sem "dp4acc" (32) :none "udot_4x8_uadd, sudot_4x8_iadd, sdot_4x8_iadd, and with (sat) their _sat"
  (ir3-dp4-result (ir3-sign) (ir3-pack) (ir3-sat) (ir3-dot8 (ir3-s 0) (ir3-s 1) 0 4 (ir3-sign) (ir3-pack)) (ir3-s 2)))
;; two of the four products: SRC_PACK .low the low two bytes', .high the high two; emit_alu writes one of
;; each, the second adding to the first, and never (sat)
(defir3sem "dp2acc" (32) :none "udot_4x8_uadd and sudot_4x8_iadd as two dp2acc, .low then .high"
  (wrap 32 (+ (if (= (ir3-pack) 0)
                  (ir3-dot8 (ir3-s 0) (ir3-s 1) 0 2 (ir3-sign) 0)
                  (ir3-dot8 (ir3-s 0) (ir3-s 1) 2 2 (ir3-sign) 0))
              (ir3-s 2))))

;;; ---- cat4 ------------------------------------------------------------------------------------------------
;;; The functions. Mesa states no precision; turnip passes Vulkan's conformance with them, so Vulkan's bounds
;;; ([VKSPEC], "Precision of individual operations") hold where it states one: 2.5 ULP for the reciprocal, 2 ULP
;;; for the inverse square root; the others' bounds depend on the operand (FAPPROX's :none). The special
;;; values are the exact function's. (sat) "doesn't work on cat4" on the a6xx (is_sat_compatible): not read.
;;; The source takes the float modifiers (ir3_valid_flags refuses a cat4 the integer ones alone).
;;; The 16-bit forms of rsq, log2 and exp2 are hrsq, hlog2 and hexp2 (cat4_half_opc).

(defir3sem "rcp" (32 16) :float "frcp"
  (ir3-fout ir3-fmt (fapprox ir3-fmt :ulp 25 (fdiv ir3-fmt :rne (int-to-f ir3-fmt :rne 1) (ir3-fin ir3-fmt (ir3-s 0))))))
(defir3sem "rsq" (32) :float "frsq"
  (ir3-fout :f32 (fapprox :f32 :ulp 20 (fdiv :f32 :rne (int-to-f :f32 :rne 1) (fsqrt :f32 :rne (ir3-fin :f32 (ir3-s 0)))))))
(defir3sem "hrsq" (16) :float "frsq at 16 bits"
  (ir3-fout :f16 (fapprox :f16 :ulp 20 (fdiv :f16 :rne (int-to-f :f16 :rne 1) (fsqrt :f16 :rne (ir3-fin :f16 (ir3-s 0)))))))
(defir3sem "sqrt" (32 16) :float "fsqrt"
  (ir3-fout ir3-fmt (fapprox ir3-fmt :none 0 (fsqrt ir3-fmt :rne (ir3-fin ir3-fmt (ir3-s 0))))))
;; the core's local helpers work on 32 and 64 bits: a 16-bit operand is widened (exact) and the result rounded
(defir3sem "log2" (32) :float "flog2"
  (ir3-fout :f32 (fapprox :f32 :none 0 (flog2 :f32 (ir3-fin :f32 (ir3-s 0))))))
(defir3sem "hlog2" (16) :float "flog2 at 16 bits"
  (ir3-fout :f16 (fapprox :f16 :none 0 (fcvt :f16 :f32 :rne (flog2 :f32 (fcvt :f32 :f16 :rne (ir3-fin :f16 (ir3-s 0))))))))
(defir3sem "exp2" (32) :float "fexp2"
  (ir3-fout :f32 (fapprox :f32 :none 0 (fexp2 :f32 (ir3-fin :f32 (ir3-s 0))))))
(defir3sem "hexp2" (16) :float "fexp2 at 16 bits"
  (ir3-fout :f16 (fapprox :f16 :none 0 (fcvt :f16 :f32 :rne (fexp2 :f32 (fcvt :f32 :f16 :rne (ir3-fin :f16 (ir3-s 0))))))))
(defir3sem "sin" (32) :float "fsin"
  (ir3-fout :f32 (fapprox :f32 :none 0 (fsin :f32 (ir3-fin :f32 (ir3-s 0))))))
(defir3sem "sin" (16) :float "fsin at 16 bits"
  (ir3-fout :f16 (fapprox :f16 :none 0 (fcvt :f16 :f32 :rne (fsin :f32 (fcvt :f32 :f16 :rne (ir3-fin :f16 (ir3-s 0))))))))
(defir3sem "cos" (32) :float "fcos"
  (ir3-fout :f32 (fapprox :f32 :none 0 (fcos :f32 (ir3-fin :f32 (ir3-s 0))))))
(defir3sem "cos" (16) :float "fcos at 16 bits"
  (ir3-fout :f16 (fapprox :f16 :none 0 (fcvt :f16 :f32 :rne (fcos :f32 (fcvt :f32 :f16 :rne (ir3-fin :f16 (ir3-s 0))))))))

;;; ---- no pure single-register ALU semantics, and why (described as non-ALU ops in ir3sem.lisp) ------------

(defir3none "interpolation, not arithmetic: the varyings' part of the programs (ir3sem.lisp)" "bary.f" "flat.b")
(defir3none "multi-register vector matrix multiply, described in ir3sem.lisp" "wmm" "wmm.accu")

;; What no source says. [MESAFD] gives each one's name, encoding and operands' types, and its compiler builds none.
;; The values that stood here (bd1586c09) were read off the names: write one again only from a source of the result.
(defir3none "[MESAFD]: name and encoding only; what it writes where the compare holds is not said"
  "cmpv.f" "cmpv.u" "cmpv.s")
(defir3none "[MESAFD]: name and encoding only; to the nearest with ties away from zero, or always away, is not said"
  "rndaz.f")
(defir3none "[MESAFD]: name and encoding only; the modes' codes and what reads the mode are not said" "setrm")
(defir3none "[MESAFD]: name and encoding only; the shift's unit, direction and range are not said" "shb")
(defir3none "[MESAFD]: name and encoding only; which source masks a byte, and by what value, is not said" "msad")
(defir3none "[MESAFD]: name and encoding only; whether it scales before or after the rounding is not said"
  "mul.f.mul2" "add.f.mul2" "mul.f.div2" "add.f.div2" "mad.f16.mul2" "mad.f32.mul2" "mad.f16.div2" "mad.f32.div2")
(defir3none "[MESAFD]: name and encoding only; the result's width and what (sat) clamps are not said" "mad.u16" "mad.s16")
(defir3none "[MESAFD]: name and encoding only; which halves it multiplies is not said" "madsh.u16")
(defir3none "[MESAFD]: name and encoding only; what it takes of a source's high 8 bits is not said" "mad.u24")
(defir3none "[MESAFD]: name and encoding only; the test it makes of SRC2 is not said" "sel.s16" "sel.s32" "sel.f16" "sel.f32")

;;; ---- cat1: the conversions -------------------------------------------------------------------------------
;;; A mov whose SRC_TYPE and DST_TYPE differ (Mesa prints cov). ROUND: 0 is Mesa's ROUND_ZERO, what
;;; create_cov leaves for f2f16_rtz; 1 (even) what it sets for f2f16_rtne and for a conversion to float
;;; under SPIR-V's RTE; 2 and 3 by the enum's names.

(defmacro ir3-round-mode (round)
  "the core's rounding mode code of the #round value ROUND"
  `(case ,round (0 2) (1 0) (2 3) (t 4)))

(defir3cov "f32" "f16" "f2f16_rtne, f2f16_rtz"
  (ir3-fout :f16 (fcvt :f16 :f32 (ir3-round-mode (ir3-round)) (ir3-fin :f32 (ir3-s 0)))))
(defir3cov "f16" "f32" "f2f32" (ir3-fout :f32 (fcvt :f32 :f16 :rne (ir3-fin :f16 (ir3-s 0)))))
;; a float to an integer: toward zero. NIR's rule is SPIR-V's: a NaN, a value that truncates outside the
;; integer's range and, for an unsigned integer, any value below zero are poison; Mesa says nothing of what
;; the GPU gives there: (undefined w)
(defmacro ir3-f2i (fmt w signed x)
  (let ((lo (if signed (- (ash 1 (1- w))) 0)) (hi (if signed (1- (ash 1 (1- w))) (1- (ash 1 w)))) (v (gensym "V")))
    `(let ((,v ,x))
       (if (and (= (logand (fflags fcvt-to-int ,fmt :rtz ,v ,lo ,hi) 1) 0)
                ,@(unless signed `((= (flt ,fmt ,v 0) 0))))
           (wrap ,w (fcvt-to-int ,fmt :rtz ,v ,lo ,hi))
           (undefined ,w)))))

(defmacro define-ir3-covs ()
  "the conversions between a float and an integer type, and between integer types, from *IR3-TYPES*"
  (let ((forms nil))
    (dolist (s *ir3-types*)
      (dolist (d *ir3-types*)
        (destructuring-bind (sn sw sk) s
          (destructuring-bind (dn dw dk) d
            (let ((sf (if (= sw 32) :f32 :f16)) (df (if (= dw 32) :f32 :f16)))
              (cond ((string= sn dn))
                    ((and (eq sk :float) (eq dk :float)))  ; written above
                    ((eq sk :float)
                     (push `(defir3cov ,sn ,dn ,(format nil "f2~:[u~;i~]~D" (eq dk :signed) dw)
                              (ir3-f2i ,sf ,dw ,(eq dk :signed) (ir3-fin ,sf (ir3-s 0))))
                           forms))
                    ((eq dk :float)
                     (push `(defir3cov ,sn ,dn
                                ,(format nil "~:[u~;i~]2f~D under RTE~:[~;; b2f~D from the booleans' type~]"
                                         (eq sk :signed) dw (string= sn "u16") dw)
                              (ir3-fout ,df (int-to-f ,df (ir3-round-mode (ir3-round))
                                                      ,(if (eq sk :signed) `(sext ,sw (ir3-s 0)) '(ir3-s 0)))))
                           forms))
                    ((< dw sw)
                     (push `(defir3cov ,sn ,dn
                                ,(cond ((and (eq sk :signed) (eq dk :signed)) "i2i16: the low bits")
                                       ((and (eq sk :unsigned) (eq dk :unsigned)) "u2u16: the low bits")
                                       (t "the low bits: \"mismatches on the signedness don't matter when narrowing\" (ir3_cf.c); not judged"))
                              (wrap ,dw (ir3-s 0)))
                           forms))
                    ((= dw sw)
                     (push `(defir3cov ,sn ,dn
                                ,(if (and (string= sn "u16") (string= dn "s16"))
                                     "b2i16 from the booleans' type: the same bits"
                                     "the same bits; not judged")
                              (ir3-s 0))
                           forms))
                    (t
                     (push `(defir3cov ,sn ,dn
                                ,(cond ((and (eq sk :signed) (eq dk :signed)) "i2i32: the sign extended")
                                       ((eq sk :signed) "the sign extended, by the source's type as i2i32; not judged")
                                       ((eq dk :unsigned) "u2u32: zeros above")
                                       (t "b2i32 from the booleans' type: zeros above"))
                              ,(if (eq sk :signed) `(wrap ,dw (sext ,sw (ir3-s 0))) '(ir3-s 0)))
                           forms))))))))
    `(progn ,@(nreverse forms))))

(define-ir3-covs)

;;; ---- the DEFINSNs --------------------------------------------------------------------------------------------
;;; Every cat2, cat3 and cat4 instruction, and cat1's mov, on its leaf's bits (IR3-ENCODING): the operands read as the
;;; word says (ir3.lisp's forms), DEFIR3SEM's value at the word's width, (sat), and the result converted and written.
;;; What the word can say and no source gives is UNSOURCED there. SY, SS, JP, UL, EI and LAST change no value. With
;;; REPEAT 0 the (r) bits are the nops after it (#cat2-cat3-nop-encoding); else a source with (r) steps with the
;;; destination.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ir3-output-type (name)
    "what DST_CONV converts instruction NAME's result from, a letter of #type's names (ir3_output_conv_type), or nil"
    (cond ((member name '("add.f" "mul.f" "mad.f32" "mad.f16") :test #'string=) "f")
          ((member name '("add.u" "sub.u" "min.u" "max.u" "and.b" "or.b" "not.b" "xor.b" "mul.u24" "mull.u" "shl.b" "shr.b"
                          "ashr.b" "shrm" "shlm" "shrg" "shlg" "andg" "cmps.f" "cmps.u" "cmps.s") :test #'string=) "u")
          ((member name '("add.s" "sub.s" "min.s" "max.s" "absneg.s" "mul.s24") :test #'string=) "s")))

  (defun ir3-output-form (name from to v)
    "V, NAME's result of FROM bits, as its destination of TO bits takes it: a cov that rounds toward zero (ir3_cf.c)"
    (let ((ty (ir3-output-type name)))
      (cond ((= from to) v)
            (ty (ir3-cov-form (find-ir3-cov (format nil "~A~D" ty from) (format nil "~A~D" ty to)) :src v :round 0))
            (t '(unsourced "[MESAFD]: what a destination of the other size gets is not said")))))

  (defun ir3-step-of (r k)
    "how far a source is on at step K of a repeat: K with its (r) bit R, else 0"
    (if (= k 0) 0 `(if (= ,r 1) ,k 0)))

  (defun ir3-operand-form (leaf w float i k)
    "source I of ALU instruction LEAF read at W bits at step K, and its modifier's code: cat3's have a bit each,
     #multisrc two"
    (flet ((field (fmt) (let ((n (format nil fmt (1+ i))))
                          (and (find n (ir3-leaf-fields leaf) :key #'first :test #'string=) (intern n :isa.adreno))))
           (part (src p) (intern (format nil "~A_~A" src p) :isa.adreno)))
      (let* ((src (or (field "SRC~D") 'src)) (step (ir3-step-of (or (field "SRC~D_R") 'src_r) k)))
        (cond ((not (eq (ir3-leaf-category leaf) :cat3))
               (values `(ir3-multisrc ,w ,float ,(part src "K") ,(part src "N") ,step) (part src "M")))
              ((= i 1) (values `(ir3-reg ,w (ir3-on ,src ,step 256)) (or (field "SRC~D_NEG") 0)))
              (t (values `(ir3-cat3src ,w ,float ,(equal (second (assoc "IMMED_ENCODING" (ir3-leaf-prop leaf :derived)
                                                                        :test #'string=))
                                                         "#true")
                                       ,(part src "K") ,(part src "N") ,step)
                         (or (field "SRC~D_NEG") 0)))))))

  (defun ir3-modified-form (w allowed code x)
    "X under the modifier CODE (bit 0 neg or not, bit 1 abs) of a source that takes ALLOWED, abs first"
    (let ((none '(unsourced "[MESAFD]: this source takes no such modifier")))
      (flet ((mod-form (bit kinds x)
               (let ((m (find-if (lambda (k) (member k allowed)) kinds)))
                 `(if (logbitp ,bit ,code) ,(if m (ir3-mod-form m w x) none) ,x))))
        (cond ((eql code 0) x)
              ((null allowed) `(if (= ,code 0) ,x ,none))
              (t `(let* ((x ,x) (x ,(mod-form 1 '(:fabs :sabs) 'x))) ,(mod-form 0 '(:fneg :sneg :bnot) 'x)))))))

  (defun ir3-alu-step (leaf w k)
    "step K of ALU instruction LEAF with sources of W bits"
    (let* ((name (ir3-leaf-name leaf))
           ;; "mul.s24/u24 always return 32b result regardless of its sources size" (ir3_cf.c)
           (wide (and (= w 16) (cdr (assoc name '(("mul.s24" . sext) ("mul.u24" . wrap)) :test #'string=))))
           (rw (if wide 32 w)) (sem (find-ir3-sem name rw))
           (fields (mapcar #'first (ir3-leaf-fields leaf))) (srcs '(s0 s1 s2)))
      (flet ((has (f) (member f fields :test #'string=)))
        (if (null sem)
            `(unsourced ,(format nil "[MESAFD]: what it gives with ~:[half~;full~] sources is not said" (= w 32)))
            (let* ((float (and (member (ir3s-class sem) '(:float :fneg)) t))
                   (value (ir3-sem-form sem :srcs srcs :sat 'sat :cond 'cond :sign 'src_sign :pack 'src_pack))
                   (value (if (or (not (has "SAT")) (ir3-reads-p (ir3s-body sem) '(ir3-sat)))
                              value
                              `(if (= sat 1) (unsourced "[MESAFD]: (sat) is not said to work here") ,value)))
                   (conv (if (has "DST_CONV") 'dst_conv 0)))
              `(let* (,@(loop for allowed in (ir3s-mods sem) for s in srcs for i from 0
                              collect (multiple-value-bind (x code) (ir3-operand-form leaf w float i k)
                                        (let ((x (ir3-modified-form w allowed code x)))
                                          (list s (if wide `(wrap 32 (,wide 16 ,x)) x)))))
                      (v ,value) (d (ir3-on dst ,k 256)))
                 (cond ((or (= (ash d -2) 62) ,@(when (eq (ir3-leaf-category leaf) :cat2) '((= (ash d -2) 61))))
                        ;; p0.c, or a0.c, which a cat2 writes as p0.c on the scalar ALU (#dst-gpr-cat2)
                        (set-reg gpr (logior 248 (logand d 3))
                                 (if (<= v 1) v (unsourced "[MESAFD]: a predicate is written from 0 or 1 alone"))))
                       ((= ,(if (= w 32) 1 0) ,conv) (ir3-set-reg 16 d ,(ir3-output-form name rw 16 'v)))
                       (t (ir3-set-reg 32 d ,(ir3-output-form name rw 32 'v))))))))))

  (defun ir3-leaf-form (leaf x)
    "X with each (ir3-fld NAME) the variable of LEAF's field NAME in its DEFINSN"
    (cond ((atom x) x)
          ((eq (car x) 'ir3-fld) (intern (first (ir3-field-of leaf (second x))) :isa.adreno))
          (t (cons (ir3-leaf-form leaf (car x)) (ir3-leaf-form leaf (cdr x))))))

  (defun ir3-steps (step)
    "(STEP k) for k 0 to the word's REPEAT, each a case of the field: what isel reads"
    `(progn ,(funcall step 0) ,@(loop for k from 1 below 4 collect `(when (>= repeat ,k) ,(funcall step k)))))

  (defun ir3-alu-body (leaf)
    (let ((full (second (assoc "FULL" (ir3-leaf-prop leaf :derived) :test #'string=))))
      (flet ((at (w) (ir3-steps (lambda (k) (ir3-alu-step leaf w k)))))
        (cond ((ir3-no-source (ir3-leaf-name leaf)) `(unsourced ,(ir3-no-source (ir3-leaf-name leaf))))
              ((null full) `(if (= full 1) ,(at 32) ,(at 16)))
              (t (at (if (string= full "#true") 32 16))))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ir3-form-fields (name &key cond mods)
    "-> ((field . value) ...) for each field of instruction NAME's DEFINSN in its plain form at full width, registers for
     operands, COND the compare's condition and MODS the sources' modifiers ((:fneg) for (neg)), and its sources'
     fields in order: how a host layer asks isel for that form's value"
    (let* ((names (mapcar #'first (insn-fields (find-insn 'adreno (ir3-insn-name name)))))
           (at (lambda (i &rest suffixes)
                 (some (lambda (x) (find (format nil "SRC~@[~D~]~A" (and (not (member 'src_n names)) (1+ i)) x) names :test #'string=))
                       suffixes)))
           (srcs (loop for i below 3 for f = (funcall at i "_N" "") while f collect f until (eq f 'src_n)))
           (negs (loop for m in mods for i from 0 when (equal m '(:fneg)) collect (funcall at i "_M" "_NEG"))))
      (values (loop for f in names
                    collect (cons f (cond ((eq f 'full) 1) ((string= f "COND") (or cond 0)) ((member f negs) 1)
                                          ((member f srcs) (+ 2 (position f srcs))) ((eq f 'dst) 1) (t 0))))
              srcs))))

(defmacro ir3-convert (st dt round v)
  "V, a pattern of #type ST's bits, as #type DT: itself where they are one, else DEFIR3COV's conversion"
  (let ((names '("f16" "f32" "u16" "u32" "s16" "s32")))
    `(case ,st
       ,@(loop for s in names for i from 0
               collect `(,i (case ,dt
                              ,@(loop for d in names for j from 0
                                      collect `(,j ,(if (= i j) v (ir3-cov-form (find-ir3-cov s d) :src v :round round))))
                              (t (unsourced "[MESAFD]: create_cov works round the 8-bit types' conversions")))))
       (t (unsourced "[MESAFD]: create_cov works round the 8-bit types' conversions")))))

(defmacro ir3-half-type-p (type) "is #type TYPE of 16 bits (f16, u16, s16)?" `(= (logand ,type 1) 0))

(defmacro ir3-steps-of (form)
  "FORM for each step of the word's REPEAT, STEP in it the step's number"
  (ir3-steps (lambda (k) (subst k 'step form))))

(defmacro ir3-mov-dst ()
  "cat1's destination: DST, or r<a0.x + DST>"
  `(if (= dst_rel 1) (logand (+ (sext 16 (wrap 16 (reg gpr 244))) dst) 255) dst))

(defmacro ir3-mov (src)
  "cat1's mov (cov where the types differ): SRC, over W (SRC_TYPE's width) and STEP (how far the source is on), converted
   and written. On the a8xx DST_REL with a0.x is mova.r's word (README.md, erratum M-2)"
  (let ((body (ir3-steps (lambda (k)
                           (flet ((src (w) (sublis `((w . ,w) (step . ,(ir3-step-of 'src_r k))) src)))
                             `(let* ((s (if (ir3-half-type-p src_type) ,(src 16) ,(src 32)))
                                     (v (ir3-convert src_type dst_type round s)) (d (ir3-on (ir3-mov-dst) ,k 256)))
                                (if (ir3-half-type-p dst_type) (ir3-set-reg 16 d v) (ir3-set-reg 32 d v))))))))
    (if (>= (ir3-gen) 800)
        `(if (and (= dst_rel 1) (= dst 244)) (unsourced ,(ir3-no-source "mova-r-gpr")) ,body)
        body)))

(defmacro ir3-peer (w fiber n)
  "component N of FIBER's registers as they were before the instruction, at W bits"
  (if (= w 32)
      `(reg peers (+ (* 256 ,fiber) ,n))
      `(wrap 16 (ash (reg peers (+ (* 256 ,fiber) (ash ,n -1))) (- (* 16 (logand ,n 1)))))))

(defmacro ir3-parallel-mov (dsts srcs)
  "SRCS read, then each converted into its place of DSTS (swz, gat, sct)"
  (let ((vs (loop for s in srcs collect (gensym "V"))))
    `(let ,(loop for v in vs for s in srcs collect `(,v (if (ir3-half-type-p src_type) (ir3-reg 16 ,s) (ir3-reg 32 ,s))))
       ,@(loop for v in vs for d in dsts
               collect `(let ((r (ir3-convert src_type dst_type round ,v)))
                          (if (ir3-half-type-p dst_type) (ir3-set-reg 16 ,d r) (ir3-set-reg 32 ,d r)))))))

(defmacro define-ir3-alu-insns ()
  `(progn
     ,@(loop for l in (ir3-leaves)
             for name = (ir3-leaf-name l)
             when (and (member (ir3-leaf-category l) '(:cat2 :cat3 :cat4))
                       (not (member name '("bary.f" "flat.b" "wmm" "wmm.accu") :test #'string=)))
               collect `(definsn adreno ,(ir3-insn-name name) ,(ir3-encoding l) (:doc ,name) ,(ir3-alu-body l)))))
(define-ir3-alu-insns)

(defmacro define-ir3-op-insns (&rest categories)
  "the DEFINSNs of ir3sem.lisp's instructions of CATEGORIES, DEFIR3SEM's body on the leaf's bits, and of each other one
   no source describes. mova.r has none: its words are the movs' (above)"
  `(progn
     ,@(loop for l in (ir3-leaves)
             for name = (ir3-leaf-name l)
             for sem = (find-ir3-op-sem name)
             for why = (ir3-no-source name)
             for body = (cond ((or (member name '("mova-r-immed" "mova-r-gpr") :test #'string=)
                                   (member (ir3-leaf-category l) '(:cat2 :cat3 :cat4)))
                               nil)
                              (why `(unsourced ,why))
                              ((and sem (member (ir3-leaf-category l) categories)) (ir3-leaf-form l (ir3o-body sem))))
             when body collect `(definsn adreno ,(ir3-insn-name name) ,(ir3-encoding l) (:doc ,name) ,body))))
