;;;; a64vec.lisp - A64 scalar FP and 128-bit NEON (Advanced SIMD) tiles derived from src/isa/a64 DEFINSNs, and lane cover.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every scalar FP (:f32, :f64, GPR <-> FP) and 128-bit NEON (:v128, :lane8..:lane64) tile is derived
;;;; automatically by walking (ISA-INSN-LIST 'ISA.A64::A64): ZERO hand-authored mnemonic tables.
;;;;
;;;;   - Scalar FP and vector FP semantics in src/isa/a64/{fpu,vfp}.lisp call fp.lisp's DEFFP helpers
;;;;     with FPCR. Under reset FPCR = 0 (RMode = 00 :rne, FZ = 0, DN = 0, AHP = 0, cumulative FPSR
;;;;     flags ignored as in HLE/recompiled code), A64-FP-INLINE expands each ISA.A64 FP helper's own
;;;;     Lisp definition (%FN-LAMBDA) directly to core IEEE vocabulary (FADD, FSUB, FMUL, FDIV, FSQRT,
;;;;     FFMA, FCVT, FROUND-INT, INT-TO-F, FCVT-TO-INT, FMAX, FMIN, FEQ, FLT, FLE, FABS, FNEG).
;;;;   - Exact FP forms (FABS, FNEG, FMOV, FCMEQ/GE/GT/LE/LT, FACGE/GT, FCVT{N,A,P,M,Z}{S,U}, SCVTF,
;;;;     UCVTF, FRINT{N,A,P,M,Z,I}) keep their exact core bodies (:exact t); NaN-producing IEEE ops
;;;;     (FADD, FSUB, FMUL, FDIV, FSQRT, FMADD/MSUB/NMADD/NMSUB, FMAX/FMIN, FCVT) keep both their exact
;;;;     A64 FPCR=0 semantics (:raw, with A64 NaN propagation) and their clean IEEE primitive body
;;;;     (:body, :finite t) for the solver.
;;;;   - 128-bit NEON (Q = 1) integer, logical, compare, shift, permute, move and FP forms are derived
;;;;     by field signature and GUEST-WRITES. Element-wise VMAP forms carry :lanes entries for the lane
;;;;     cover (A64-VEC-LANE-COVER), and lane-width-independent bitwise forms (AND, ORR, EOR, BIC, ORN,
;;;;     NOT, BSL, BIT, BIF) provide both whole-vector :v128 bodies and lane bodies at all four widths
;;;;     (8, 16, 32, 64).
;;;;   - Secondary-space memory access (A64-SMEM / A64-SSTORE, registered via DEFINE-ISEL-HOST :memory)
;;;;     models guest declared memory spaces (e.g. the SPU's 256 KiB local store) with A64 LDR/STR Q
;;;;     and GPR forms.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(a64-fp-tiles a64-neon-tiles a64-smem a64-sstore a64-smem-tiles
            a64-vec-tiles a64-vec-width-tiles a64-vec-lane-cover a64-lane-alternatives
            a64-all-derived-tiles)))

(eval-when (:compile-toplevel :load-toplevel :execute)

  ;; ---- secondary-space memory (SPU local store, wide host memory) ----------------------------------------

  (defun a64-smem (w a space)
    "the W-bit little-endian value at address A in secondary SPACE (verification)"
    (cond ((eq space :wide)
           (let ((v 0))
             (dotimes (i (floor w 8) v)
               (setq v (logior v (ash (wmem-read 8 (ldb (byte 64 0) (+ a i)) :le) (* 8 i)))))))
          (*verify-space-read* (funcall *verify-space-read* w a space))
          (t (error "a64vec: no reader for secondary memory space ~S" space))))

  (defun a64-sstore (w a v space)
    "write V's low W bits little-endian at address A in secondary SPACE (verification)"
    (cond ((eq space :wide)
           (dotimes (i (floor w 8) nil)
             (wmem-write 8 (ldb (byte 64 0) (+ a i)) (ldb (byte 8 (* 8 i)) v) :le)))
          (*verify-space-write* (funcall *verify-space-write* w a v space))
          (t (error "a64vec: no writer for secondary memory space ~S" space))))

  (defun a64-derive-v128-memory-forms (&optional (isa 'isa.a64::a64))
    "Derive (values load128-insn store128-insn) for 128-bit register-offset SIMD load/store from ISA."
    (let ((load128 nil) (store128 nil))
      (dolist (i (isa-insn-list isa) (values load128 store128))
        (let ((fnames (mapcar #'first (insn-fields i))))
          (when (and (insn-body i)
                     (a64-has-fields-p fnames '(isa.a64::rt isa.a64::rn isa.a64::rm isa.a64::option isa.a64::s isa.a64::size)))
            (let* ((fixed '((isa.a64::option . 2) (isa.a64::s . 0) (isa.a64::size . 0)))
                   (base (remove-if (lambda (a) (assoc (car a) fixed)) (guest-assumptions i)))
                   (writes (latest-writes (guest-writes i (append fixed base)))))
              (when (= (length writes) 1)
                (let ((place (caar writes)) (rhs (cdar writes)))
                  (cond
                    ((and (null load128)
                          (equal place '(:place (:rf isa.a64::vreg isa.a64::rt)))
                          (eql (a64-find-mem-op rhs '(mem-read wmem-read smem-read)) 128))
                     (setq load128 (insn-name i)))
                    ((and (null store128)
                          (consp place) (member (car place) '(:effect :store))
                          (eql (a64-find-mem-op rhs '(mem-write wmem-write smem-write)) 128))
                     (setq store128 (insn-name i))))))))))))

  (defun a64-smem-tiles ()
    "secondary-space and 128-bit flat load/store tiles backed by DEFINSN-derived A64 register-offset forms"
    (multiple-value-bind (ldr128 str128) (a64-derive-v128-memory-forms)
      (append
       (loop for (w load store) in *a64-memory-forms*
             collect (list :op (list :smem :load w) :rkind :i64 :params '(addr space) :okinds '(:i64 :space)
                           :body `(a64-smem ,w addr space) :insn load :mem-width w)
             collect (list :op (list :smem :store w) :rkind :effect :params '(v addr space) :okinds '(:i64 :i64 :space)
                           :body (let ((*uwidth-leaf* (lambda (x) (and (member x '(v addr)) 64))))
                                   (simp (strip-operand-wraps `(a64-sstore ,w addr (wrap ,w v) space) '(v addr))))
                           :insn store :mem-width w)
             when (> w 8)
               collect (list :op (list :smem :store-whole w) :rkind :effect :params '(v addr space)
                             :okinds '(:i64 :i64 :space) :body `(a64-sstore ,w addr v space) :insn store :mem-width w))
       (when (and ldr128 str128)
         (list (list :op '(:smem :load 128) :rkind :v128 :params '(addr space) :okinds '(:i64 :space)
                     :body '(a64-smem 128 addr space) :insn ldr128 :mem-width 128)
               (list :op '(:smem :store 128) :rkind :effect :params '(v addr space) :okinds '(:v128 :i64 :space)
                     :body '(a64-sstore 128 addr v space) :insn str128 :mem-width 128)
               (list :op '(:mem :load 128) :rkind :v128 :params '(addr) :okinds '(:i64)
                     :body '(le-mem 128 addr) :insn ldr128 :mem-width 128)
               (list :op '(:mem :store 128) :rkind :effect :params '(v addr) :okinds '(:v128 :i64)
                     :body '(le-store 128 addr v) :insn str128 :mem-width 128))))))

  ;; ---- generic inliner for src/isa/a64/fp.lisp helpers under reset FPCR = 0 ------------------------------

  (defvar *a64-fp-fn-cache* (make-hash-table :test 'eq)
    "memo: ISA.A64 FP helper symbol -> (params . macroexpanded-body) or nil")

  (defun a64-fp-macroexpand (form)
    "Macroexpand ISA.A64 helper macros in FORM while preserving core vocabulary macros (FADD, WRAP, ...),
     dropping cumulative FPSR flag writes (FP-RAISE) and marking kept writes (FP-RAISE-KEPT)."
    (let ((core::*isa-context* 'isa.a64::a64))
      (labels ((walk (x)
                 (cond
                   ((atom x) x)
                   ((eq (car x) 'quote) x)
                   ((eq (car x) 'declare) nil)
                   ((eq (car x) 'the) (walk (third x)))
                   ((member (car x) '(block with-isa))
                    (let ((body (remove nil (mapcar #'walk (cddr x)))))
                      (cond ((null body) nil) ((= (length body) 1) (first body)) (t `(progn ,@body)))))
                   ((and (symbolp (car x)) (eq (car x) 'isa.a64::fp-raise)) nil)
                   ((and (symbolp (car x)) (eq (car x) 'isa.a64::fp-raise-kept)) :a64-kept-flag)
                   ((eq (car x) 'macrolet)
                    (let ((defs (second x)))
                      (labels ((expand-ml (y)
                                 (cond ((atom y) y)
                                       ((eq (car y) 'quote) y)
                                       ((assoc (car y) defs)
                                        (let* ((d (assoc (car y) defs))
                                               (fn (eval `(lambda ,(second d) ,@(cddr d)))))
                                          (expand-ml (apply fn (cdr y)))))
                                       (t (cons (car y) (mapcar #'expand-ml (cdr y)))))))
                        (let ((body (remove nil (mapcar (lambda (f) (walk (expand-ml f))) (cddr x)))))
                          (cond ((null body) nil) ((= (length body) 1) (first body)) (t `(progn ,@body)))))))
                   ((and (symbolp (car x)) (macro-function (car x))
                         (not (core-macro-p (car x)))
                         (not (member (car x) '(let let* if progn cond case when unless and or))))
                    (walk (macroexpand-1 x)))
                   ((member (car x) '(let let*))
                    (let ((binds (mapcar (lambda (b) (if (consp b) (list (first b) (walk (second b))) b)) (second x)))
                          (body (remove nil (mapcar #'walk (remove-if (lambda (f) (and (consp f) (eq (car f) 'declare)))
                                                                      (cddr x))))))
                      (list* (car x) binds body)))
                   ((eq (car x) 'progn)
                    (let ((body (remove nil (mapcar #'walk (cdr x)))))
                      (cond ((null body) nil) ((= (length body) 1) (first body)) (t (cons 'progn body)))))
                   ((eq (car x) 'when)
                    (let ((c (walk (second x))) (b (remove nil (mapcar #'walk (cddr x)))))
                      (if (null b) nil `(if ,c ,(if (= (length b) 1) (first b) `(progn ,@b)) nil))))
                   ((eq (car x) 'unless)
                    (let ((c (walk (second x))) (b (remove nil (mapcar #'walk (cddr x)))))
                      (if (null b) nil `(if ,c nil ,(if (= (length b) 1) (first b) `(progn ,@b))))))
                   ((eq (car x) 'cond)
                    (reduce (lambda (cl rest)
                              (let* ((test (walk (car cl)))
                                     (bs (remove nil (mapcar #'walk (cdr cl))))
                                     (then (cond ((null bs) test) ((= (length bs) 1) (first bs)) (t `(progn ,@bs)))))
                                (if (eq test t) then `(if ,test ,then ,rest))))
                            (cdr x) :from-end t :initial-value nil))
                   ((eq (car x) 'case)
                    (let ((key (walk (second x))) (v (gensym "K")))
                      `(let ((,v ,key))
                         ,(reduce (lambda (cl rest)
                                    (let* ((k (car cl))
                                           (bs (remove nil (mapcar #'walk (cdr cl))))
                                           (then (cond ((null bs) nil) ((= (length bs) 1) (first bs)) (t `(progn ,@bs)))))
                                      (cond ((member k '(t otherwise)) then)
                                            ((consp k) `(if (or ,@(mapcar (lambda (kk) `(= ,v ,kk)) k)) ,then ,rest))
                                            (t `(if (= ,v ,k) ,then ,rest)))))
                                  (cddr x) :from-end t :initial-value nil))))
                   ((eq (car x) 'and)
                    (let ((args (mapcar #'walk (cdr x))))
                      (cond ((null args) t) ((= (length args) 1) (first args)) (t (cons 'and args)))))
                   ((eq (car x) 'or)
                    (let ((args (mapcar #'walk (cdr x))))
                      (cond ((null args) nil) ((= (length args) 1) (first args)) (t (cons 'or args)))))
                   (t (cons (car x) (mapcar #'walk (cdr x)))))))
        (walk form))))

  (defun a64-fp-fn-def (fn)
    "-> (params . expanded-body) for an ISA.A64 DEFFP/FP helper taking (CPU C ...), or nil"
    (multiple-value-bind (hit found) (gethash fn *a64-fp-fn-cache*)
      (if found
          hit
          (setf (gethash fn *a64-fp-fn-cache*)
                (let ((def (and (symbolp fn) (eq (symbol-package fn) (find-package :isa.a64))
                                (fboundp fn) #+ctil (%fn-lambda fn) #-ctil nil)))
                  (when (and def (consp (car def)) (>= (length (car def)) 2)
                             (string= (symbol-name (first (car def))) "CPU")
                             (string= (symbol-name (second (car def))) "C"))
                    (let* ((params (car def))
                           (body-forms (remove-if (lambda (f) (and (consp f) (eq (car f) 'declare))) (cdr def)))
                           (expanded (a64-fp-macroexpand (if (= (length body-forms) 1)
                                                             (first body-forms)
                                                             `(progn ,@body-forms)))))
                      ;; skip table-based estimate functions (aref *recip-table* / *rsqrt-table*)
                      (unless (tree-has 'aref expanded)
                        (cons params expanded)))))))))

  (defun a64-rm-keyword (rm)
    (case rm (0 :rne) (1 :rna) (2 :rtz) (3 :rup) (4 :rdn) (t rm)))

  (defparameter *a64-fp-primitives*
    '(fadd fsub fmul fdiv fsqrt ffma fcvt fround-int int-to-f fcvt-to-int
      fmax fmin fabs fneg fsign feq flt fle funord fnan-p fsnan-p fzero-p finf-p
      fsubnormal-p fquiet fdaz fftz fflags)
    "core IEEE float vocabulary forms that A64-FP-INLINE never evaluates at derivation time")

  (defun a64-fp-inline (x &optional env)
    "Inline ISA.A64 FP helpers in X under reset FPCR = 0 (C = 0), folding constant branches and lets,
     and normalizing integer rounding codes to core keywords (:rne, :rna, :rtz, :rup, :rdn)."
    (cond
      ((symbolp x)
       (let ((b (assoc x env)))
         (if b (cdr b) x)))
      ((atom x) x)
      ((eq (car x) 'quote) x)
      ((equal x '(:rf isa.a64::fpcr)) 0)
      ((eq (car x) 'let)
       (let ((new-env env))
         (dolist (b (second x))
           (let ((v (if (consp b) (first b) b))
                 (e (if (consp b) (a64-fp-inline (second b) env) nil)))
             (push (cons v e) new-env)))
         (let ((res nil))
           (dolist (f (cddr x) res)
             (setq res (a64-fp-inline f new-env))))))
      ((eq (car x) 'let*)
       (let ((new-env env))
         (dolist (b (second x))
           (let ((v (if (consp b) (first b) b))
                 (e (if (consp b) (a64-fp-inline (second b) new-env) nil)))
             (push (cons v e) new-env)))
         (let ((res nil))
           (dolist (f (cddr x) res)
             (setq res (a64-fp-inline f new-env))))))
      ((eq (car x) 'progn)
       (let ((res nil))
         (dolist (f (cdr x) res)
           (setq res (a64-fp-inline f env)))))
      ((eq (car x) 'if)
       (let ((c (a64-fp-inline (second x) env)))
         (cond ((or (eq c t) (integerp c)) (a64-fp-inline (third x) env))
               ((null c) (a64-fp-inline (fourth x) env))
               (t (let ((a (a64-fp-inline (third x) env))
                        (b (a64-fp-inline (fourth x) env)))
                    (if (equal a b) a `(if ,c ,a ,b)))))))
      ((eq (car x) 'and)
       (let ((args nil))
         (dolist (a (cdr x) (cond ((null args) t) ((= (length args) 1) (first args)) (t (cons 'and (nreverse args)))))
           (let ((v (a64-fp-inline a env)))
             (cond ((null v) (return nil))
                   ((eq v t))
                   (t (push v args)))))))
      ((eq (car x) 'or)
       (let ((args nil))
         (dolist (a (cdr x) (cond ((null args) nil) ((= (length args) 1) (first args)) (t (cons 'or (nreverse args)))))
           (let ((v (a64-fp-inline a env)))
             (cond ((eq v t) (return t))
                   ((null v))
                   (t (push v args)))))))
      ((eq (car x) 'not)
       (let ((v (a64-fp-inline (second x) env)))
         (cond ((eq v t) nil)
               ((null v) t)
               (t `(not ,v)))))
      ;; Preserve lambda/vlanes-le binding while inlining inside its body
      ((eq (car x) 'lambda)
       (let ((inner (remove-if (lambda (b) (member (car b) (second x))) env)))
         (list* 'lambda (second x) (mapcar (lambda (f) (a64-fp-inline f inner)) (cddr x)))))
      ((and (eq (car x) 'vlanes-le) (= (length x) 5) (consp (fourth x)))
       (let ((inner (remove-if (lambda (b) (member (car b) (fourth x))) env)))
         (list 'vlanes-le (second x) (third x) (fourth x) (a64-fp-inline (fifth x) inner))))
      ((and (symbolp (car x)) (a64-fp-fn-def (car x)))
       (let* ((def (a64-fp-fn-def (car x)))
              (params (car def))
              (body (cdr def))
              (args (mapcar (lambda (a) (a64-fp-inline a env)) (cdr x))))
         (if (eql (second args) 0)
             (let ((call-env (loop for p in params for a in args collect (cons p a))))
               (a64-fp-inline body call-env))
             (cons (car x) args))))
      (t
       (let* ((op (car x))
              (args (mapcar (lambda (a) (a64-fp-inline a env)) (cdr x)))
              (y (cons op args)))
         ;; Normalize integer rounding mode codes to core keywords
         (cond
           ((and (member op '(fadd fsub fmul fdiv fsqrt ffma fround-int int-to-f fcvt-to-int))
                 (integerp (second args)))
            (setq y (list* op (first args) (a64-rm-keyword (second args)) (cddr args))))
           ((and (eq op 'fcvt) (integerp (third args)))
            (setq y (list* op (first args) (second args) (a64-rm-keyword (third args)) (cdddr args)))))
         ;; Lift equality/comparison tests over a small constant-valued IF (FP-COMPARE -> NZCV)
         (when (and (eq op '=) (= (length args) 2) (integerp (second args))
                    (consp (first args)) (eq (car (first args)) 'if))
           (return-from a64-fp-inline
             (a64-fp-inline `(if ,(second (first args))
                                 (= ,(third (first args)) ,(second args))
                                 (= ,(fourth (first args)) ,(second args)))
                            nil)))
         (when (and (eq op 'or) (some (lambda (a) (and (consp a) (eq (car a) 'if))) args))
           (return-from a64-fp-inline y))
         (if (and (not (free-symbols-p y)) (plain-calls-p y)
                  (not (member op *a64-fp-primitives*))
                  (not (member op '(vmap lane-le lane-be set-lane-le))))
             (let ((v (eval y))) (if (or (integerp v) (eq v t) (null v)) v y))
             y)))))

  (defun a64-fp-cmp-clean (x)
    "Simplify A64's inlined FP-CMP / FP-COMPARE decision trees to core FEQ/FLT/FLE predicates
     (exact, including NaN semantics: IEEE FEQ/FLT/FLE return 0 on any NaN)."
    (cond
      ((or (atom x) (eq (car x) 'quote)) x)
      (t
       (let ((x (cons (car x) (mapcar #'a64-fp-cmp-clean (cdr x)))))
         (cond
           ;; (if (= (if ... 1 0) 1) T E) -> (if (if ...) T E)
           ((and (eq (car x) 'if) (= (length x) 4)
                 (consp (second x)) (eq (car (second x)) '=) (eql (third (second x)) 1)
                 (consp (second (second x))) (eq (car (second (second x))) 'if)
                 (eql (third (second (second x))) 1) (eql (fourth (second (second x))) 0))
            (a64-fp-cmp-clean `(if ,(second (second (second x))) ,(third x) ,(fourth x))))
           ;; (or (= (feq fmt a b) 1) (= (flt fmt b a) 1)) -> (= (fle fmt b a) 1) (NEON FCMGE/FCMLE)
           ((and (eq (car x) 'or) (= (length x) 3)
                 (consp (second x)) (eq (car (second x)) '=) (eql (third (second x)) 1)
                 (consp (third x)) (eq (car (third x)) '=) (eql (third (third x)) 1)
                 (consp (second (second x))) (consp (second (third x))))
            (let ((p1 (second (second x))) (p2 (second (third x))))
              (cond ((and (eq (car p1) 'feq) (eq (car p2) 'flt) (eq (second p1) (second p2))
                          (or (and (equal (third p1) (third p2)) (equal (fourth p1) (fourth p2)))
                              (and (equal (third p1) (fourth p2)) (equal (fourth p1) (third p2)))))
                     `(= (fle ,(second p2) ,(third p2) ,(fourth p2)) 1))
                    ((and (eq (car p2) 'feq) (eq (car p1) 'flt) (eq (second p1) (second p2))
                          (or (and (equal (third p1) (third p2)) (equal (fourth p1) (fourth p2)))
                              (and (equal (third p1) (fourth p2)) (equal (fourth p1) (third p2)))))
                     `(= (fle ,(second p1) ,(third p1) ,(fourth p1)) 1))
                    (t x))))
           ;; (if (or (if c t nil) (if c t nil)) ...) or nested (or (if c a b) (if c d e))
           ((and (eq (car x) 'or) (= (length x) 3)
                 (consp (second x)) (eq (car (second x)) 'if)
                 (consp (third x)) (eq (car (third x)) 'if)
                 (equal (second (second x)) (second (third x))))
            (a64-fp-cmp-clean `(if ,(second (second x))
                                   (or ,(third (second x)) ,(third (third x)))
                                   (or ,(fourth (second x)) ,(fourth (third x))))))
           ;; (if (or (fnan-p fmt a) (fnan-p fmt b)) nil (if (= (feq fmt a b) 1) t nil)) -> (= (feq fmt a b) 1)
           ((and (eq (car x) 'if) (= (length x) 4) (null (third x))
                 (consp (second x)) (eq (car (second x)) 'or) (= (length (second x)) 3)
                 (consp (second (second x))) (eq (car (second (second x))) 'fnan-p)
                 (consp (third (second x))) (eq (car (third (second x))) 'fnan-p)
                 (consp (fourth x)) (eq (car (fourth x)) 'if))
            (let* ((fmt (second (second (second x))))
                   (a (third (second (second x))))
                   (b (third (third (second x))))
                   (inner (fourth x)))
              (cond
                ;; EQ: (if (= (feq fmt a b) 1) t nil)
                ((and (equal (second inner) `(= (feq ,fmt ,a ,b) 1))
                      (eq (third inner) t) (null (fourth inner)))
                 `(= (feq ,fmt ,a ,b) 1))
                ;; GE: (if (= (feq fmt a b) 1) t (if (= (flt fmt a b) 1) nil t)) -> (= (fle fmt b a) 1)
                ((and (equal (second inner) `(= (feq ,fmt ,a ,b) 1))
                      (eq (third inner) t)
                      (consp (fourth inner)) (eq (car (fourth inner)) 'if)
                      (equal (second (fourth inner)) `(= (flt ,fmt ,a ,b) 1))
                      (null (third (fourth inner))) (eq (fourth (fourth inner)) t))
                 `(= (fle ,fmt ,b ,a) 1))
                ;; GT: (if (= (feq fmt a b) 1) nil (if (= (flt fmt a b) 1) nil t)) -> (= (flt fmt b a) 1)
                ((and (equal (second inner) `(= (feq ,fmt ,a ,b) 1))
                      (null (third inner))
                      (consp (fourth inner)) (eq (car (fourth inner)) 'if)
                      (equal (second (fourth inner)) `(= (flt ,fmt ,a ,b) 1))
                      (null (third (fourth inner))) (eq (fourth (fourth inner)) t))
                 `(= (flt ,fmt ,b ,a) 1))
                ;; LT: (if (= (feq fmt a b) 1) nil (if (= (flt fmt a b) 1) t nil)) -> (= (flt fmt a b) 1)
                ((and (equal (second inner) `(= (feq ,fmt ,a ,b) 1))
                      (null (third inner))
                      (consp (fourth inner)) (eq (car (fourth inner)) 'if)
                      (equal (second (fourth inner)) `(= (flt ,fmt ,a ,b) 1))
                      (eq (third (fourth inner)) t) (null (fourth (fourth inner))))
                 `(= (flt ,fmt ,a ,b) 1))
                ;; LE: (if (= (feq fmt a b) 1) t (if (= (flt fmt a b) 1) t nil)) -> (= (fle fmt a b) 1)
                ((and (equal (second inner) `(= (feq ,fmt ,a ,b) 1))
                      (eq (third inner) t)
                      (consp (fourth inner)) (eq (car (fourth inner)) 'if)
                      (equal (second (fourth inner)) `(= (flt ,fmt ,a ,b) 1))
                      (eq (third (fourth inner)) t) (null (fourth (fourth inner))))
                 `(= (fle ,fmt ,a ,b) 1))
                (t x))))
           ;; (if (or (fnan-p fmt a) (fnan-p fmt b)) 0 (if (= (feq fmt a b) 1) 1 0)) -> (feq fmt a b)
           ((and (eq (car x) 'if) (= (length x) 4)
                 (consp (second x)) (eq (car (second x)) 'if))
            ;; lift (if (if c a b) T E)
            (let ((c (second (second x))) (a (third (second x))) (b (fourth (second x))))
              (cond ((and (eq a t) (null b)) (a64-fp-cmp-clean `(if ,c ,(third x) ,(fourth x))))
                    ((and (null a) (eq b t)) (a64-fp-cmp-clean `(if ,c ,(fourth x) ,(third x))))
                    (t x))))
           ;; (if (= (feq/flt/fle ...) 1) 1 0) -> (feq/flt/fle ...)
           ((and (eq (car x) 'if) (= (length x) 4) (eql (third x) 1) (eql (fourth x) 0)
                 (consp (second x)) (eq (car (second x)) '=) (eql (third (second x)) 1)
                 (consp (second (second x))) (member (car (second (second x))) '(feq flt fle)))
            (second (second x)))
           ;; (if (or (fnan-p fmt a) (fnan-p fmt b)) M E) where E is (if (= (feq...) 1) ...)
           ((and (eq (car x) 'if) (= (length x) 4) (eql (fourth x) 0) (integerp (third x))
                 (consp (second x)) (eq (car (second x)) '=) (eql (third (second x)) 1)
                 (consp (second (second x))) (eq (car (second (second x))) 'if))
            ;; handled when inner simplifies
            x)
           (t x))))))

  (defun a64-fp-strip-nan-guard (x)
    "Strip A64's outer NaN-propagation guard (IF (OR (FNAN-P ...) ...) nan-branch core-op) from an inlined
     FP expression, returning (values core-expr finite-p). Exact expressions without a NaN guard return
     (values x nil)."
    (labels ((nan-guard-p (c)
               (and (consp c)
                    (or (eq (car c) 'fnan-p)
                        (and (eq (car c) 'or) (every #'nan-guard-p (cdr c)))))))
      (cond
        ((and (consp x) (eq (car x) 'if) (= (length x) 4) (nan-guard-p (second x))
              (not (tree-has 'fnan-p (fourth x))))
         (values (fourth x) t))
        ;; (fneg fmt (if nan-guard ... core-op)) -> (fneg fmt core-op)
        ((and (consp x) (member (car x) '(fneg fabs)) (= (length x) 3))
         (multiple-value-bind (inner fin) (a64-fp-strip-nan-guard (third x))
           (values (list (car x) (second x) inner) fin)))
        ;; (wrap w (if nan-guard ... core-op)) -> (wrap w core-op)
        ((and (consp x) (eq (car x) 'wrap) (= (length x) 3))
         (multiple-value-bind (inner fin) (a64-fp-strip-nan-guard (third x))
           (values (list 'wrap (second x) inner) fin)))
        ;; FPMaxNum/FPMinNum: (if (and (fnan-p x) ...) y (if (and (fnan-p y) ...) x (if (or (fnan-p x) (fnan-p y)) ... (fmax/fmin x y))))
        ((and (consp x) (eq (car x) 'if) (= (length x) 4)
              (consp (second x)) (eq (car (second x)) 'and) (tree-has 'fnan-p (second x)))
         (multiple-value-bind (inner fin) (a64-fp-strip-nan-guard (fourth x))
           (if fin (values inner t) (values x nil))))
        (t (values x nil)))))

  (defun a64-fp-clean-wraps (x)
    "Remove redundant (wrap 32/64 ...) around core FP primitives whose result already has that width."
    (cond
      ((or (atom x) (eq (car x) 'quote)) x)
      (t
       (let ((x (cons (car x) (mapcar #'a64-fp-clean-wraps (cdr x)))))
         (cond
           ((and (eq (car x) 'wrap) (= (length x) 3) (integerp (second x)) (consp (third x)))
            (let* ((w (second x)) (e (third x))
                   (ew (cond ((and (member (car e) '(fadd fsub fmul fdiv fsqrt ffma fmax fmin fabs fneg fround-int int-to-f))
                                   (member (second e) '(:f32 :f64)))
                              (if (eq (second e) :f32) 32 64))
                             ((and (eq (car e) 'fcvt) (member (second e) '(:f32 :f64)))
                              (if (eq (second e) :f32) 32 64))
                             ((and (eq (car e) 'wrap) (eql (second e) w)) w)
                             (t nil))))
              (if (eql ew w) e x)))
           ;; (wrap 31 (wrap 32 v)) = (fabs :f32 v); (logxor v 2^31) = (fneg :f32 v)
           ((and (eq (car x) 'wrap) (eql (second x) 31) (= (length x) 3))
            `(fabs :f32 ,(if (and (consp (third x)) (eq (car (third x)) 'wrap) (eql (second (third x)) 32))
                             (third (third x)) (third x))))
           ((and (eq (car x) 'wrap) (eql (second x) 63) (= (length x) 3))
            `(fabs :f64 ,(if (and (consp (third x)) (eq (car (third x)) 'wrap) (eql (second (third x)) 64))
                             (third (third x)) (third x))))
           ((and (eq (car x) 'logxor) (= (length x) 3) (eql (third x) #x80000000))
            `(fneg :f32 ,(if (and (consp (second x)) (eq (car (second x)) 'wrap) (eql (second (second x)) 32))
                             (third (second x)) (second x))))
           ((and (eq (car x) 'logxor) (= (length x) 3) (eql (third x) #x8000000000000000))
            `(fneg :f64 ,(if (and (consp (second x)) (eq (car (second x)) 'wrap) (eql (second (second x)) 64))
                             (third (second x)) (second x))))
           (t x))))))

  ;; ---- deriving scalar FP tiles directly from src/isa/a64 DEFINSNs ---------------------------------------

  (defparameter *a64-scalar-fp-fields*
    '(isa.a64::rd isa.a64::rn isa.a64::rm isa.a64::ra
      isa.a64::ftype isa.a64::opc isa.a64::cond)
    "encoding fields of A64's scalar floating-point instructions")

  (defun a64-fp-kind-of-width (w)
    (case w (32 :f32) (64 :f64) (t nil)))

  (defun a64-filter-fp-writes (writes)
    "Keep only register writes from WRITES, dropping pure ISA.A64 FP helper effect entries (and VLANES-LE
     binder artifacts when symexec keeps VLANES-LE unexpanded around an FP helper) that A64-FP-INLINE inlines."
    (remove-if (lambda (w)
                 (and (consp (car w)) (eq (caar w) :effect)
                      (or (a64-fp-fn-def (second (car w)))
                          (and (consp (cdr w)) (= (length (cdr w)) 1) (eq (car (cdr w)) (second (car w)))))))
               writes))

  (defun a64-vlanes-to-vmap (x)
    "Convert a 128-bit (VLANES-LE W N (EVAR) BODY) (with W * N = 128) into (VMAP W (LAMBDA (EVAR) BODY) IDX-VEC)."
    (if (and (consp x) (eq (car x) 'vlanes-le) (= (length x) 5)
             (integerp (second x)) (integerp (third x)) (= (* (second x) (third x)) 128)
             (consp (fourth x)) (= (length (fourth x)) 1))
        (let* ((w (second x)) (n (third x)) (evar (first (fourth x))) (body (fifth x))
               (idx (loop for k below n sum (ash k (* k w)))))
          `(vmap ,w (lambda (,evar) ,body) ,idx))
        x))

  (defun a64-vreg-operand-width (f rhs)
    "Infer the scalar FP width (32 or 64) at which RHS reads (:rf isa.a64::vreg F), or 128 if read whole."
    (let ((found nil))
      (labels ((walk (x)
                 (when (consp x)
                   (cond
                     ((and (eq (car x) 'wrap) (= (length x) 3) (member (second x) '(32 64))
                           (equal (third x) (list :rf 'isa.a64::vreg f)))
                      (pushnew (second x) found))
                     ((equal x (list :rf 'isa.a64::vreg f))
                      (pushnew 128 found))
                     ((eq (car x) 'quote) nil)
                     (t (mapc #'walk (cdr x)))))))
        (walk rhs)
        (cond ((equal found '(32)) 32)
              ((equal found '(64)) 64)
              (t 128)))))

  (defun a64-build-scalar-fp-tile (op insn fixed0 &key bits)
    "Derive one scalar FP (or GPR <-> FP / GPR <-> V128) tile from DEFINSN INSN with FIXED0 fixed fields,
     inlining src/isa/a64/fp.lisp helpers at reset FPCR = 0."
    (flet ((a64-sym (f) (intern (symbol-name f) :isa.a64)))
      (let* ((fixed (loop for (f . v) in fixed0 collect (cons (a64-sym f) v)))
             (fnames (mapcar #'first (insn-fields insn)))
             (base (remove-if (lambda (a) (assoc (car a) fixed)) (guest-assumptions insn)))
             (assume (append fixed base))
             (*a64-fixed-bits* (cons (logior (insn-mask insn) (loop for (b . v) in bits sum (ash 1 b)))
                                     (logior (logandc2 (insn-match insn) (loop for (b . v) in bits sum (ash 1 b)))
                                             (loop for (b . v) in bits sum (ash v b))))))
        (multiple-value-bind (w0 traps) (tile-writes insn assume)
          (let* ((writes (a64-filter-fp-writes (latest-writes w0)))
                 (w (and (= (length writes) 1) (first writes)))
                 (place (and w (car w)))
                 (rhs0 (and w (cdr w))))
            (when (and w (not (eq rhs0 :unknown))
                       (or (equal place '(:reg isa.a64::rd))
                           (equal place '(:place (:rf isa.a64::vreg isa.a64::rd)))))
              (let* ((to-gpr (equal place '(:reg isa.a64::rd)))
                     (rhs (a64-fp-inline (let-inline (sublis fixed rhs0 :test #'equal))))
                     (live-traps (remove nil (mapcar (lambda (tr) (a64-fold (let-inline (sublis fixed tr :test #'equal))))
                                                     traps))))
                (when (and (null live-traps) (not (tree-has :a64-kept-flag rhs)))
                  ;; Check that no uninlined ISA.A64 FP helper or unmodelled state remains
                  (let* ((tied (and (not to-gpr) (tree-has '(:rf isa.a64::vreg isa.a64::rd) rhs)))
                         (src-specs
                           (append
                            (when tied
                              (list (list 'isa.a64::rd (list :rf 'isa.a64::vreg 'isa.a64::rd) :v128 128)))
                            (loop for f in *a64-source-fields*
                                  when (and (member f fnames) (not (assoc f fixed)))
                                    append
                                    (cond
                                      ((tree-has (list :reg f) rhs)
                                       (list (list f (list :reg f) :i64 64)))
                                      ((tree-has (list :rf 'isa.a64::vreg f) rhs)
                                       (let ((vw (a64-vreg-operand-width f rhs)))
                                         (list (list f (list :rf 'isa.a64::vreg f)
                                                     (or (a64-fp-kind-of-width vw) :v128) vw))))))))
                         (params (loop for i below (length src-specs)
                                       collect (intern (format nil "S~D" i) :isel)))
                         ;; Substitute both wrapped (wrap fw (:rf vreg f)) and bare (:rf vreg f) / (:reg f)
                         (sub (loop for (f pat kind vw) in src-specs for p in params
                                    append (if (member kind '(:f32 :f64))
                                               (list (cons (list 'wrap vw pat) p) (cons pat p))
                                               (list (cons pat p)))))
                         (raw (a64-fold (a64-fp-cmp-clean (a64-fp-inline (sublis sub rhs :test #'equal))))))
                    (when (and params (a64-body-closed-p raw))
                      (let* ((rkind (cond
                                      (to-gpr :i64)
                                      ;; FMOV X2D: (wrap 64 s0) writing Vreg -> :f64 (and :v128 zero-extended!)
                                      ((and (consp raw) (eq (car raw) 'wrap) (eql (second raw) 32)) :f32)
                                      ((and (consp raw) (eq (car raw) 'wrap) (eql (second raw) 64)) :f64)
                                      ((and (consp raw) (member (car raw) '(fabs fneg)) (eq (second raw) :f32)) :f32)
                                      ((and (consp raw) (member (car raw) '(fabs fneg)) (eq (second raw) :f64)) :f64)
                                      (t :v128))))
                        (multiple-value-bind (core fin) (a64-fp-strip-nan-guard raw)
                          (let* ((body0 (a64-fp-clean-wraps (a64-fp-cmp-clean core)))
                                 (body (let ((*uwidth-leaf* (lambda (x)
                                                              (let ((pos (position x params)))
                                                                (when pos (fourth (nth pos src-specs)))))))
                                         (simp (if to-gpr
                                                   (strip-operand-wraps body0 params)
                                                   body0)))))
                            (when (a64-body-closed-p body)
                              (list :op op :rkind rkind :params params :tied (and tied 0)
                                    :okinds (mapcar #'third src-specs)
                                    :body body :raw (a64-fp-clean-wraps raw)
                                    :finite fin :exact (not fin)
                                    :insn (insn-name insn) :fixed fixed
                                    :fields (mapcar #'first src-specs)
                                    :same nil :bits bits :exprs nil)))))))))))))))

  (defun a64-derive-scalar-fp-insn (insn all-insns)
    "Derive all scalar FP tiles for DEFINSN INSN from its field signature."
    (let* ((fields (insn-fields insn))
           (fnames (mapcar #'first fields)))
      (when (and (insn-body insn)
                 (member 'isa.a64::rd fnames)
                 (member 'isa.a64::ftype fnames)
                 (every (lambda (f) (member f *a64-scalar-fp-fields*)) fnames))
        (let* ((imm-fields (remove-if (lambda (f) (member f '(isa.a64::rd isa.a64::rn isa.a64::rm isa.a64::ra))) fnames))
               (bit-choices (a64-resolve-bits insn all-insns))
               (out nil))
          (flet ((emit (tl) (when tl (push tl out))))
            (dolist (bits bit-choices)
              (cond
                ;; (ftype) -> ftype 0 (:f32), 1 (:f64), 2 (top-half FMOV D[1])
                ((a64-has-fields-p imm-fields '(isa.a64::ftype))
                 (dolist (ft '(0 1 2))
                   (let ((tl (a64-build-scalar-fp-tile (a64-op-name insn (format nil "ft~D" ft)) insn
                                                       `((ftype . ,ft)) :bits bits)))
                     (when tl
                       (emit tl)
                       ;; GPR -> Vreg 64-bit move (FMOV Dd, Xn) clears top 64 bits of Vd, so it is also a :v128 tile
                       ;; (covers gpr-to-v128 in isel_glue and scalar->vector transfer for SPU/VMX)
                       (when (and (eq (getf tl :rkind) :f64) (equal (getf tl :okinds) '(:i64))
                                  (member (getf tl :body) '(s0 (wrap 64 s0)) :test #'equal))
                         (let ((vtl (copy-list tl)))
                           (setf (getf vtl :op) (a64-op-name insn "v128")
                                 (getf vtl :rkind) :v128
                                 (getf vtl :body) 's0)
                           (emit vtl)))))))
                ;; (ftype opc) -> FCVT between :f32 and :f64
                ((a64-has-fields-p imm-fields '(isa.a64::ftype isa.a64::opc))
                 (dolist (ft '(0 1))
                   (dolist (opc '(0 1))
                     (emit (a64-build-scalar-fp-tile (a64-op-name insn (format nil "ft~D-opc~D" ft opc)) insn
                                                     `((ftype . ,ft) (opc . ,opc)) :bits bits))))))))
          (nreverse out)))))

  ;; ---- scalar FP comparisons: derived from FCMP + CSINC / FCSEL DEFINSNs ---------------------------------

  (defun a64-derive-fcmp-forms (&optional (isa 'isa.a64::a64))
    "Derive (values fcmp-insn fcsel-insn) from ISA's scalar FP compare & select DEFINSNs."
    (let ((fcmp nil) (fcsel nil))
      (dolist (i (isa-insn-list isa) (values fcmp fcsel))
        (let ((fnames (mapcar #'first (insn-fields i))))
          (when (insn-body i)
            ;; 2-reg scalar FP compare writing NZCV (non-signaling FCMP preferred)
            (when (and (null fcmp)
                       (a64-has-fields-p fnames '(isa.a64::rn isa.a64::rm isa.a64::ftype)))
              (let* ((assume (cons '(isa.a64::ftype . 0)
                                   (remove-if (lambda (a) (eq (car a) 'isa.a64::ftype)) (guest-assumptions i))))
                     (writes (a64-filter-fp-writes (latest-writes (guest-writes i assume))))
                     (nzcv (a64-extract-nzcv-write writes)))
                (when (and nzcv
                           (tree-has '(:rf isa.a64::vreg isa.a64::rn) nzcv)
                           (tree-has '(:rf isa.a64::vreg isa.a64::rm) nzcv))
                  (setq fcmp i))))
            ;; Scalar FP conditional select reading NZCV and writing Vreg Rd
            (when (and (null fcsel)
                       (a64-has-fields-p fnames '(isa.a64::rd isa.a64::rn isa.a64::rm isa.a64::ftype cond)))
              (let* ((assume (append '((isa.a64::ftype . 0) (cond . 0))
                                     (remove-if (lambda (a) (member (car a) '(isa.a64::ftype cond)))
                                                (guest-assumptions i))))
                     (writes (a64-filter-fp-writes (latest-writes (guest-writes i assume)))))
                (when (and (= (length writes) 1)
                           (equal (caar writes) '(:place (:rf isa.a64::vreg isa.a64::rd)))
                           (tree-has 'isa.a64::nzcv (cdar writes)))
                  (setq fcsel i)))))))))

  (defun a64-fcmp-tiles (&optional (isa 'isa.a64::a64))
    "Derive scalar FP comparison tiles by composing FCMP's NZCV semantics with CSINC/FCSEL's
     derived CONDITION-HOLDS predicates and matching against IEEE FEQ/FLT/FLE/FUNORD on edge values."
    (multiple-value-bind (fcmp fcsel) (a64-derive-fcmp-forms isa)
      (multiple-value-bind (cset-name csel-name cond-preds) (a64-derive-cc-consumers isa)
        (declare (ignore csel-name))
        (when (and fcmp fcsel cset-name cond-preds)
          (let ((pred-fns (mapcar (lambda (cp)
                                    (cons (car cp)
                                          (eval `(function (lambda (nzcv) (if ,(cdr cp) 1 0))))))
                                  cond-preds))
                (out nil))
            (dolist (ft '(0 1) (nreverse out))
              (let* ((fmt (if (= ft 0) :f32 :f64))
                     (fw (if (= ft 0) 32 64))
                     (pool (if (= ft 0)
                               '(#x00000000 #x80000000 #x3F800000 #xBF800000 #x40000000
                                 #x7F800000 #xFF800000 #x7FC00001 #x7F800001)
                               '(#x0000000000000000 #x8000000000000000 #x3FF0000000000000
                                 #xBFF0000000000000 #x4000000000000000 #x7FF0000000000000
                                 #xFFF0000000000000 #x7FF8000000000001 #x7FF0000000000001)))
                     (pairs (loop for a in pool append (loop for b in pool collect (cons a b))))
                     (assume (cons (cons 'isa.a64::ftype ft)
                                   (remove-if (lambda (a) (eq (car a) 'isa.a64::ftype)) (guest-assumptions fcmp))))
                     (writes (a64-filter-fp-writes (latest-writes (guest-writes fcmp assume))))
                     (nzcv-raw (a64-extract-nzcv-write writes)))
                (when nzcv-raw
                  (let* ((sub (list (cons `(wrap ,fw (:rf isa.a64::vreg isa.a64::rn)) 'pa)
                                    (cons `(wrap ,fw (:rf isa.a64::vreg isa.a64::rm)) 'pb)
                                    (cons '(:rf isa.a64::vreg isa.a64::rn) 'pa)
                                    (cons '(:rf isa.a64::vreg isa.a64::rm) 'pb)))
                         (nzcv (a64-fp-inline (sublis sub nzcv-raw :test #'equal)))
                         (nzcv-fn (eval `(function (lambda (pa pb) ,nzcv))))
                         (nzcv-vals (mapcar (lambda (ab) (funcall nzcv-fn (car ab) (cdr ab))) pairs))
                         (cands (list `(= (feq ,fmt pa pb) 1)
                                      `(= (flt ,fmt pa pb) 1)
                                      `(= (fle ,fmt pa pb) 1)
                                      `(= (flt ,fmt pb pa) 1)
                                      `(= (fle ,fmt pb pa) 1)
                                      `(= (funord ,fmt pa pb) 1))))
                    (dolist (core-pred cands)
                      (let* ((cfn (eval `(function (lambda (pa pb) (if ,core-pred 1 0)))))
                             (cvals (mapcar (lambda (ab) (funcall cfn (car ab) (cdr ab))) pairs))
                             (hit (find-if (lambda (pf)
                                             (every #'= cvals (mapcar (cdr pf) nzcv-vals)))
                                           pred-fns)))
                        (when hit
                          (let* ((code (car hit))
                                 (cname (aref *a64-cond-names* code))
                                 (raw-pred (subst nzcv 'nzcv (cdr (assoc code cond-preds)))))
                            (push (list :op (list :fcc fmt cname :cset) :rkind :i64
                                        :params '(pa pb) :okinds (list fmt fmt)
                                        :body (simp `(b2i ,core-pred))
                                        :raw (simp `(b2i ,raw-pred))
                                        :exact t :insn (insn-name fcmp) :consumer cset-name
                                        :cond code :ftype ft)
                                  out)
                            (push (list :op (list :fcc fmt cname :fcsel) :rkind fmt
                                        :params '(pa pb src dest) :okinds (list fmt fmt fmt fmt)
                                        :body (simp `(if ,core-pred src dest))
                                        :raw (simp `(if ,raw-pred src dest))
                                        :exact t :insn (insn-name fcmp) :consumer (insn-name fcsel)
                                        :cond code :ftype ft)
                                  out))))))))))))))

  (defvar *a64-fp-tiles* nil)

  (defun a64-fp-tiles (&optional (isa 'isa.a64::a64))
    "Every scalar FP tile derived from ISA's DEFINSN descriptions, deduplicated by (rkind body okinds)"
    (or *a64-fp-tiles*
        (setq *a64-fp-tiles*
              (let* ((insns (isa-insn-list isa))
                     (best (make-hash-table :test #'equal))
                     (order nil))
                (dolist (i insns)
                  (dolist (tl (a64-derive-scalar-fp-insn i insns))
                    (let* ((key (list (getf tl :rkind) (getf tl :body) (getf tl :okinds)))
                           (old (gethash key best))
                           (c (a64-form-units (getf tl :insn))))
                      (cond ((null old)
                             (setf (gethash key best) (cons c tl))
                             (push key order))
                            ((< c (car old))
                             (setf (gethash key best) (cons c tl)))))))
                (append (loop for key in (nreverse order) collect (cdr (gethash key best)))
                        (a64-fcmp-tiles))))))

  ;; ---- exact A64 FP semantics & GPR-hosted scalar FP tiles (shared by scalar PPU & NEON lanes) ----------

  (defun a64-fp-invalid-guard (op fmt args)
    "IEEE 754 invalid-operation predicate for core FP primitive OP on non-NaN ARGS of format FMT."
    (case op
      (fadd (destructuring-bind (a b) args
              `(and (finf-p ,fmt ,a) (finf-p ,fmt ,b) (/= (fsign ,fmt ,a) (fsign ,fmt ,b)))))
      (fsub (destructuring-bind (a b) args
              `(and (finf-p ,fmt ,a) (finf-p ,fmt ,b) (= (fsign ,fmt ,a) (fsign ,fmt ,b)))))
      (fmul (destructuring-bind (a b) args
              `(or (and (finf-p ,fmt ,a) (fzero-p ,fmt ,b))
                   (and (fzero-p ,fmt ,a) (finf-p ,fmt ,b)))))
      (fdiv (destructuring-bind (a b) args
              `(or (and (fzero-p ,fmt ,a) (fzero-p ,fmt ,b))
                   (and (finf-p ,fmt ,a) (finf-p ,fmt ,b)))))
      (fsqrt (destructuring-bind (a) args
               `(and (not (fzero-p ,fmt ,a)) (= (fsign ,fmt ,a) 1))))
      (ffma (destructuring-bind (a b c) args
              `(or (and (finf-p ,fmt ,a) (fzero-p ,fmt ,b))
                   (and (fzero-p ,fmt ,a) (finf-p ,fmt ,b))
                   (and (or (finf-p ,fmt ,a) (finf-p ,fmt ,b))
                        (finf-p ,fmt ,c)
                        (/= (logxor (fsign ,fmt ,a) (fsign ,fmt ,b)) (fsign ,fmt ,c))))))
      (t nil)))

  (defun a64-fp-inject-invalid (expr)
    "Make ARMv8 default-NaN invalid-op result explicit around leaf IEEE primitives in derived :raw EXPR."
    (cond
      ((atom expr) expr)
      ((and (eq (car expr) 'if) (= (length expr) 4))
       `(if ,(second expr) ,(third expr) ,(a64-fp-inject-invalid (fourth expr))))
      ((and (eq (car expr) 'wrap) (= (length expr) 3))
       `(wrap ,(second expr) ,(a64-fp-inject-invalid (third expr))))
      ((and (member (car expr) '(fadd fsub fmul fdiv fsqrt ffma))
            (member (second expr) '(:f32 :f64)) (keywordp (third expr)))
       (let* ((fmt (second expr))
              (qnan (if (eq fmt :f32) #x7FC00000 #x7FF8000000000000))
              (inv (a64-fp-invalid-guard (car expr) fmt (cdddr expr))))
         (if inv `(if ,inv ,qnan ,expr) expr)))
      (t expr)))

  (defvar *a64-scalar-gpr-fp-tiles* nil)

  (defun a64-scalar-gpr-fp-tiles ()
    "Derived A64 scalar FP tiles wrapped on :i64 GPRs as (:xmm OP) for guests with :i64 FPR leaves (PPU)."
    (or *a64-scalar-gpr-fp-tiles*
        (setq *a64-scalar-gpr-fp-tiles*
              (loop for tl in (a64-fp-tiles)
                    for params = (getf tl :params)
                    for okinds = (getf tl :okinds)
                    for rkind = (getf tl :rkind)
                    unless (or (eq rkind :v128) (member :v128 okinds)
                               (member (getf tl :body) params)
                               (and (consp (getf tl :body)) (eq (car (getf tl :body)) 'wrap)
                                    (member (third (getf tl :body)) params)))
                      collect (let* ((widths (mapcar (lambda (k) (case k (:f64 64) (:f32 32) (t nil))) okinds))
                                     (sub (loop for p in params for w in widths when (eql w 32) collect (cons p `(wrap 32 ,p))))
                                     (base (if (getf tl :exact)
                                               (getf tl :body)
                                               (a64-fp-inject-invalid (or (getf tl :raw) (getf tl :body))))))
                                (list :op (list :xmm (getf tl :op)) :rkind :i64 :params params
                                      :okinds (mapcar (lambda (k) (if (and (consp k) (eq (car k) :imm)) k :i64)) okinds)
                                      :body (simp (sublis sub base)) :widths widths
                                      :rwidth (case rkind (:f64 64) (:f32 32) (t nil)) :exact t))))))

  (defvar *a64-exact-fp-tables* (make-hash-table :test 'eq) "tile-list -> hash-table of (op fmt mode) -> (:params :body)")

  (defun a64-exact-fp-inst (tiles op fmt mode args)
    "Instantiate a derived exact A64 FP tile from TILES matching (OP FMT MODE) on ARGS, or nil."
    (let ((ht (gethash tiles *a64-exact-fp-tables*)))
      (unless ht
        (setq ht (make-hash-table :test 'equal))
        (labels ((leaf-fp (x)
                   (cond ((atom x) nil)
                         ((and (eq (car x) 'if) (= (length x) 4)) (leaf-fp (fourth x)))
                         ((and (eq (car x) 'wrap) (= (length x) 3)) (leaf-fp (third x)))
                         ((and (member (car x) '(fadd fsub fmul fdiv fsqrt ffma))
                               (member (second x) '(:f32 :f64)) (keywordp (third x)))
                          (list (car x) (second x) (third x) (cdddr x)))
                         ((and (member (car x) '(fmax fmin)) (member (second x) '(:f32 :f64)))
                          (list (car x) (second x) nil (cddr x)))
                         (t nil))))
          (dolist (tl tiles)
            (when (getf tl :exact)
              (let ((spec (leaf-fp (getf tl :body))) (params (getf tl :params)))
                (when (and spec (every (lambda (a) (member a params)) (fourth spec))
                           (= (length (remove-duplicates (fourth spec))) (length (fourth spec))))
                  (let ((key (list (first spec) (second spec) (third spec))))
                    (unless (gethash key ht)
                      (setf (gethash key ht) (list :params (fourth spec) :body (getf tl :body))))))))))
        (setf (gethash tiles *a64-exact-fp-tables*) ht))
      (let ((e (gethash (list op fmt mode) ht)))
        (when e (sublis (mapcar #'cons (getf e :params) args) (getf e :body))))))

  (defun a64-scalar-fp-alternatives (expr kind)
    "Bridge guest binary64 exact-NaN FP expressions (first-NaN-quieted + #x7FF8000000000000 on invalid)
     to derived A64 (:xmm OP) exact scalar FP tiles."
    (when (and (eq kind :i64) (consp expr))
      (let ((parts (fp-guest-nan-form expr)))
        (when parts
          (destructuring-bind (test nan q tail) parts
            (let ((ops (fp-guest-operands tail)))
              (when (and ops (eql (fexact-constant q) #x7FF8000000000000) (fp-guest-nan-arm-p test nan ops nil))
                (let ((x (a64-exact-fp-inst (a64-scalar-gpr-fp-tiles) (car tail) :f64 (third tail) (cdddr tail))))
                  (when x
                    (let ((val (case (car tail)
                                 (fsqrt x)
                                 ((fadd fsub fmul fdiv)
                                  `(if ,(fp-nan-bits-p (first ops)) (logior ,(first ops) ,(ash 1 51)) ,x))
                                 (ffma
                                  `(if ,(fp-nan-bits-p (first ops)) (logior ,(first ops) ,(ash 1 51))
                                       (if ,(fp-nan-bits-p (second ops)) (logior ,(second ops) ,(ash 1 51)) ,x))))))
                      (when val
                        (list (if (every (lambda (a) (or (atom a) (keywordp (car a)))) (cdddr tail))
                                  (simp val) val)))))))))))))

  ;; ---- deriving 128-bit NEON (:v128) tiles directly from src/isa/a64 DEFINSNs ----------------------------

  (defparameter *a64-neon-fields*
    '(isa.a64::q isa.a64::rd isa.a64::rn isa.a64::rm
      isa.a64::size isa.a64::sz isa.a64::immh isa.a64::immb
      isa.a64::imm5 isa.a64::imm4 isa.a64::len)
    "encoding fields of A64's 128-bit Advanced SIMD (NEON) register/shift/permute instructions")

  (defun a64-identity-index-vec-p (w vec)
    "T when VEC is the 128-bit little-endian lane index vector (0, 1, ..., 128/W - 1) of width W"
    (and (integerp vec) (member w '(8 16 32 64))
         (let ((n (floor 128 w)))
           (and (= vec (loop for k below n sum (ash k (* k w))))))))

  (defun a64-pure-bitwise-p (x params w)
    "T when lane expression X is a pure bitwise function of PARAMS independent of lane width W"
    (cond
      ((member x params) t)
      ((eql x 0) t)
      ((and (integerp x) (= x (1- (ash 1 w)))) t)
      ((atom x) nil)
      ((and (eq (car x) 'wrap) (eql (second x) w) (= (length x) 3))
       (a64-pure-bitwise-p (third x) params w))
      ((member (car x) '(logand logior logxor lognot))
       (every (lambda (a) (a64-pure-bitwise-p a params w)) (cdr x)))
      (t nil)))

  (defun a64-rewrap-bitwise (x w new-w)
    "Rewrite pure bitwise expression X from lane width W to NEW-W (all-ones and wraps scaled)."
    (cond
      ((and (integerp x) (= x (1- (ash 1 w)))) (1- (ash 1 new-w)))
      ((atom x) x)
      ((eq (car x) 'quote) x)
      ((and (eq (car x) 'wrap) (eql (second x) w))
       (let ((inner (a64-rewrap-bitwise (third x) w new-w)))
         (if (and (consp inner) (member (car inner) '(logand logior logxor)))
             inner
             `(wrap ,new-w ,inner))))
      (t (cons (car x) (mapcar (lambda (a) (a64-rewrap-bitwise a w new-w)) (cdr x))))))

  (defun a64-lane-clean (x w params &optional whole-params)
    "Normalize a derived NEON lane body at width W into core vocabulary matching guest semantics."
    (let ((*uwidth-leaf* (lambda (v)
                           (cond ((member v whole-params) 128)
                                 ((member v params) w)
                                 (t nil)))))
      (labels ((clean (e)
                 (cond
                   ((or (atom e) (eq (car e) 'quote)) e)
                   (t
                    (let ((e (cons (car e) (mapcar #'clean (cdr e)))))
                      (case (car e)
                        ;; (if (= 0 1) a b) already folded, clean (+ 0 x) -> x
                        (+ (let ((args (remove 0 (cdr e))))
                             (cond ((null args) 0) ((null (cdr args)) (car args)) (t (cons '+ args)))))
                        ;; (wrap w (wrap w x)) -> (wrap w x); drop redundant wrap around w-bit ops
                        (wrap
                         (let ((ww (second e)) (inner (third e)))
                           (cond ((and (eql ww w) (consp inner) (eq (car inner) 'wrap) (eql (second inner) w))
                                  inner)
                                 ((and (eql ww w) (consp inner) (eq (car inner) 'if) (= (length inner) 4)
                                       (integerp (third inner)) (integerp (fourth inner))
                                       (>= (third inner) 0) (< (third inner) (ash 1 w))
                                       (>= (fourth inner) 0) (< (fourth inner) (ash 1 w)))
                                  inner)
                                 ((and (eql ww w) (consp inner) (eq (car inner) 'ash) (= (length inner) 3)
                                       (member (second inner) params) (integerp (third inner)) (< (third inner) 0))
                                  inner)
                                 ((and (eql ww w) (consp inner) (member (car inner) '(clz cls popcnt bitrev))
                                       (eql (second inner) w))
                                  inner)
                                 ((and (eql ww w) (consp inner) (member (car inner) '(max min))
                                       (every (lambda (a) (member a params)) (cdr inner)))
                                  inner)
                                 ((and (eql ww w) (consp inner) (eq (car inner) 'abs) (= (length inner) 2)
                                       (consp (second inner)) (eq (car (second inner)) '-)
                                       (every (lambda (a) (member a params)) (cdr (second inner))))
                                  inner)
                                 ((and (eql ww w) (consp inner) (member (car inner) '(logand logior logxor))
                                       (every (lambda (a) (or (member a params)
                                                              (and (integerp a) (>= a 0) (< a (ash 1 w)))))
                                              (cdr inner)))
                                  inner)
                                 (t e))))
                        ;; (logand (wrap w (lognot x)) ...) / (wrap w (lognot x))
                        (if
                         (cond
                           ;; (if (= (feq/flt/fle ...) 1) mask 0): keep clean
                           ((and (eql (fourth e) 0) (eql (third e) (1- (ash 1 w)))
                                 (consp (second e)) (eq (car (second e)) '=) (eql (third (second e)) 1)
                                 (consp (second (second e))) (member (car (second (second e))) '(feq flt fle)))
                            e)
                           (t e)))
                        (t e)))))))
        (simp (a64-fp-clean-wraps (a64-fp-cmp-clean (clean x)))))))

  (defun a64-extract-vmap-lanes (raw w params src-kinds)
    "Inspect RAW, a 128-bit (VMAP W (LAMBDA (E) BODY) IDX-VEC) expression over PARAMS.
     Returns (values whole-body lanes finite-p), where LANES is a list of (lane-w lane-params lane-body lane-okinds)."
    (when (and (consp raw) (eq (car raw) 'vmap) (= (length raw) 4)
               (eql (second raw) w)
               (consp (third raw)) (eq (car (third raw)) 'lambda)
               (= (length (second (third raw))) 1)
               (a64-identity-index-vec-p w (fourth raw)))
      (let* ((evar (first (second (third raw))))
             (lbody0 (let-inline (third (third raw))))
             ;; Substitute (lane-le w p evar) -> p for element-wise vector sources
             (lane-sub (loop for p in params for k in src-kinds
                             when (eq k :v128)
                               collect (cons `(lane-le ,w ,p ,evar) p)))
             (lbody1 (a64-fold (sublis lane-sub lbody0 :test #'equal))))
        ;; Case 1: Purely element-wise (evar no longer appears in lbody1!)
        (cond
          ((not (tree-has evar lbody1))
           (multiple-value-bind (core fin) (a64-fp-strip-nan-guard lbody1)
             ;; Determine whole-register params BEFORE simp/a64-lane-clean rewrites (lane-le w P const)!
             (let* ((whole-params (loop for p in params for k in src-kinds
                                        when (and (eq k :v128) (whole-only-p p core))
                                          collect p))
                    (lane-params (remove-if (lambda (p) (member p whole-params)) params))
                    (lbody (a64-lane-clean core w lane-params whole-params))
                    (used-params (remove-if-not (lambda (p) (tree-has p lbody)) params))
                    (lane-okinds
                      (mapcar (lambda (p)
                                (let ((k (nth (position p params) src-kinds)))
                                  (cond ((consp k) k)
                                        ((eq k :i64) :i64)
                                        ((member p whole-params) :v128)
                                        (t (lane-kind w)))))
                              used-params))
                    ;; Check if lane-width-independent pure bitwise op (AND, ORR, EOR, BIC, ORN, NOT, BSL, BIT, BIF)
                    (pure-bit (and (not fin)
                                   (every (lambda (k) (eq k (lane-kind w))) lane-okinds)
                                   (a64-pure-bitwise-p lbody used-params w))))
               (cond
                 (pure-bit
                  (let ((whole (simp (a64-rewrap-bitwise lbody w 128)))
                        (all-lanes (loop for lw in *lane-widths*
                                         collect (list lw used-params
                                                       (simp (a64-rewrap-bitwise lbody w lw))
                                                       (loop repeat (length used-params) collect (lane-kind lw))))))
                    (values whole all-lanes nil)))
                 ;; Constant splat from GPR (DUP Vd.T, Rn) or from a vector element (DUP Vd.T, Vn.T[idx])
                 ((and (= (length used-params) 1) (member (first lane-okinds) '(:i64 :v128)))
                  (values `(vsplat ,w ,lbody) nil nil))
                 ;; Whole-vector lane map (standard NEON ALU, compare, shift, FP, TBL):
                 ;; for :finite FP ops, keep the exact NaN-preserving :raw lane body on :v128 and expose both
                 ;; finite and exact lane views so exact-NaN guests (SPU dfa..dfnma, VMX FP) match natively.
                 ((every (lambda (k) (not (eq k :i64))) lane-okinds)
                  (let* ((vparams (loop for p in used-params for k in lane-okinds
                                        when (eq k (lane-kind w)) collect p))
                         ;; its invalid result (FPCR.DN = 0: the default NaN) written out, as the scalar tiles have
                         ;; it: the prover takes a host primitive's NaN as any value (BLAST-FLOAT)
                         (exact-lb (and fin (a64-lane-clean (a64-fp-inject-invalid lbody1) w lane-params whole-params)))
                         (exact-ok (and exact-lb (a64-vec-body-closed-p exact-lb)))
                         (wb (if exact-ok exact-lb lbody))
                         (whole (if vparams `(vmap ,w (lambda ,vparams ,wb) ,@vparams) raw))
                         (fin-lanes (list (list w used-params lbody lane-okinds)))
                         (ex-lanes (and exact-ok (list (list w used-params exact-lb lane-okinds)))))
                    (values whole fin-lanes fin ex-lanes)))
                 (t (values raw nil fin nil))))))

          ;; Case 2: Container byte/element reversal (REV16/REV32/REV64):
          ;; (lane-le w s0 (logxor e mask)) with mask = 1, 3, 7 -> container width c = w * (mask + 1)
          ((and (= (length params) 1) (equal src-kinds '(:v128))
                (consp lbody1) (eq (car lbody1) 'wrap) (eql (second lbody1) w)
                (consp (third lbody1)) (eq (car (third lbody1)) 'lane-le)
                (eql (second (third lbody1)) w) (eq (third (third lbody1)) (first params))
                (consp (fourth (third lbody1))) (eq (car (fourth (third lbody1))) 'logxor)
                (eq (second (fourth (third lbody1))) evar)
                (integerp (third (fourth (third lbody1)))))
           (let* ((mask (third (fourth (third lbody1))))
                  (c (* w (1+ mask)))
                  (p (first params)))
             (cond
               ;; Byte reverse of 16, 32, or 64-bit container -> (bswap c p)
               ((and (= w 8) (member c '(16 32 64)))
                (let ((lb `(bswap ,c ,p)))
                  (values `(vmap ,c (lambda (,p) ,lb) ,p)
                          (list (list c (list p) lb (list (lane-kind c))))
                          nil)))
               ;; Halfword swap in 32-bit word or word swap in 64-bit doubleword -> (rotl c p (/ c 2))
               ((and (= mask 1) (member c '(32 64)))
                (let ((lb `(rotl ,c ,p ,(floor c 2))))
                  (values `(vmap ,c (lambda (,p) ,lb) ,p)
                          (list (list c (list p) lb (list (lane-kind c))))
                          nil)))
               (t (values raw nil nil)))))

          (t (values raw nil nil))))))

  (defun a64-simplify-tbl-len0 (x rn-pat)
    "In TBL/TBX with LEN=0, inside (if (< idx 16) then else), (ash idx -4) is 0, so
     (:rf vreg (logand (+ rn (ash idx -4)) 31)) simplifies identically to (:rf vreg rn)."
    (labels ((in-lt16 (e idx)
               (cond ((atom e) e)
                     ((eq (car e) 'quote) e)
                     ;; (:rf isa.a64::vreg (logand (+ rn (ash idx -4)) 31)) -> rn-pat
                     ((and (eq (car e) :rf) (eq (second e) 'isa.a64::vreg)
                           (consp (third e)) (eq (car (third e)) 'logand) (eql (third (third e)) 31)
                           (consp (second (third e))) (eq (car (second (third e))) '+)
                           (equal (third (second (third e))) `(ash ,idx -4)))
                      rn-pat)
                     (t (cons (car e) (mapcar (lambda (y) (in-lt16 y idx)) (cdr e))))))
             (walk (e)
               (cond ((atom e) e)
                     ((eq (car e) 'quote) e)
                     ((and (eq (car e) 'if) (= (length e) 4)
                           (consp (second e)) (eq (car (second e)) '<) (eql (third (second e)) 16))
                      (let ((idx (second (second e))))
                        `(if ,(second e) ,(in-lt16 (walk (third e)) idx) ,(walk (fourth e)))))
                     (t (cons (car e) (mapcar #'walk (cdr e)))))))
      (walk x)))

  (defun a64-detect-ext-rotate (raw params same)
    "When RAW is EXT's 128-bit byte extract with Rn = Rm (SAME contains RN and RM), recognize its exact
     128-bit rotate semantics: (rotr 128 s0 (* 8 s1)) or (rotl 128 s0 (* 8 k)) or (rotl 128 s0 64)."
    (when (and same (consp raw) (eq (car raw) 'vmap) (eql (second raw) 8)
               (consp (third raw)) (eq (car (third raw)) 'lambda))
      (let* ((evar (first (second (third raw))))
             (b (let-inline (third (third raw))))
             (p0 (first params)))
        (when (and (consp b) (eq (car b) 'wrap) (eql (second b) 8)
                   (consp (third b)) (eq (car (third b)) 'if)
                   (consp (second (third b))) (eq (car (second (third b))) '<)
                   (eql (third (second (third b))) 16))
          (let ((idx (second (second (third b)))))
            (when (and (consp idx) (eq (car idx) '+) (eq (second idx) evar)
                       (equal (third (third b)) `(lane-le 8 ,p0 ,idx))
                       (equal (fourth (third b)) `(lane-le 8 ,p0 (- ,idx 16))))
              (let ((amt (third idx)))
                (cond
                  ;; Fixed imm4 = 8: swap 64-bit halves -> (rotl 128 s0 64)
                  ((eql amt 8) `(rotl 128 ,p0 64))
                  ;; Parameterized imm4 = s1: (rotr 128 s0 (* 8 s1))
                  ((and (= (length params) 2) (eq amt (second params)))
                   `(rotr 128 ,p0 (* 8 ,(second params))))
                  ;; Computed imm4 = (mod (- 16 s1) 16): (rotl 128 s0 (* 8 s1))
                  ((and (= (length params) 2)
                        (equal amt `(mod (- 16 ,(second params)) 16)))
                   `(rotl 128 ,p0 (* 8 ,(second params))))
                  (t nil)))))))))

  (defun a64-vec-body-closed-p (x &optional bound)
    "T when X references no unbound ISA.A64 field symbol, leftover guest state (:reg/:rf/:slot/:effect), or :unknown."
    (cond ((null x) t)
          ((eq x :unknown) nil)
          ((symbolp x)
           (or (member x bound)
               (not (eq (symbol-package x) (find-package :isa.a64)))))
          ((atom x) t)
          ((eq (car x) 'quote) t)
          ((eq (car x) 'lambda)
           (every (lambda (f) (a64-vec-body-closed-p f (append (second x) bound))) (cddr x)))
          ((member (car x) '(let let*))
           (let ((b bound))
             (and (every (lambda (bind)
                           (let ((ok (if (consp bind) (a64-vec-body-closed-p (second bind) b) t)))
                             (when (eq (car x) 'let*)
                               (push (if (consp bind) (first bind) bind) b))
                             ok))
                         (second x))
                  (let ((body-bound (append (mapcar (lambda (bind) (if (consp bind) (first bind) bind)) (second x)) bound)))
                    (every (lambda (f) (a64-vec-body-closed-p f body-bound)) (cddr x))))))
          ((member (car x) '(:reg :rf :slot :effect raise mem-read mem-write wmem-read wmem-write)) nil)
          (t (every (lambda (y) (a64-vec-body-closed-p y bound)) (cdr x)))))

  (defun a64-build-neon-tile (op insn fixed0 imms0 &key same bits widths exprs)
    "Derive one 128-bit NEON (or NEON <-> GPR) tile from DEFINSN INSN with FIXED0 fixed fields and IMMS0
     immediates, or nil when the specialisation traps, writes state other than Vd/Rd and its flags, or
     leaves unmodelled state. A flag it writes as well (FPSR.QC) is a clobber of the tile (:clobbers)."
    (flet ((a64-sym (f) (intern (symbol-name f) :isa.a64)))
      (let* ((fixed (loop for (f . v) in fixed0 collect (cons (a64-sym f) v)))
             (fnames (mapcar #'first (insn-fields insn)))
             (imms (mapcar #'a64-sym imms0))
             (widths (loop for (f . b) in widths collect (cons (a64-sym f) b)))
             (exprs (loop for (f . e) in exprs collect (cons (a64-sym f) (a64-sym-tree e))))
             (same (mapcar #'a64-sym same))
             (base0 (remove-if (lambda (a) (or (assoc (car a) fixed) (assoc (car a) exprs))) (guest-assumptions insn)))
             (base (if same
                       (let ((v (cdr (assoc (first same) base0))))
                         (loop for a in base0 collect (if (member (car a) (rest same)) (cons (car a) v) a)))
                       base0))
             (assume (append fixed base))
             (*a64-fixed-bits* (cons (logior (insn-mask insn) (loop for (b . v) in bits sum (ash 1 b)))
                                     (logior (logandc2 (insn-match insn) (loop for (b . v) in bits sum (ash 1 b)))
                                             (loop for (b . v) in bits sum (ash v b))))))
        (multiple-value-bind (w0 traps) (tile-writes insn assume)
          (let* ((writes (a64-filter-fp-writes (latest-writes w0)))
                 (result-p (lambda (x) (member (car x) '((:place (:rf isa.a64::vreg isa.a64::rd)) (:reg isa.a64::rd))
                                               :test #'equal)))
                 ;; a flag the form also writes (FPSR.QC where a lane saturates) is no result: the tile
                 ;; clobbers it (DISCARDABLE-SIDE-EFFECT-P, INSN-MULTI-RESULT-TILES' :clobbers)
                 (flag-p (lambda (x) (let ((k (car x)))
                                       (and (discardable-side-effect-p k)
                                            (or (eq (car k) :flag)
                                                (and (eq (car k) :place) (eq (car (second k)) :flag)))))))
                 (results (remove-if-not result-p writes))
                 (clobbers (mapcar #'car (remove-if result-p writes)))
                 (w (and (= (length results) 1) (every flag-p (remove-if result-p writes)) (first results)))
                 (place (and w (car w)))
                 (rhs0 (and w (cdr w))))
            (when (and w (not (eq rhs0 :unknown)))
              (let* ((to-gpr (equal place '(:reg isa.a64::rd)))
                     (rhs1 (a64-vlanes-to-vmap
                            (a64-simplify-tbl-len0
                             (a64-fp-inline (let-inline (sublis fixed rhs0 :test #'equal)))
                             '(:rf isa.a64::vreg isa.a64::rn))))
                     (tied (and (not to-gpr) (tree-has '(:rf isa.a64::vreg isa.a64::rd) rhs1)))
                     (src-specs
                       (append
                        (when tied
                          (list (list 'isa.a64::rd '(:rf isa.a64::vreg isa.a64::rd) :v128)))
                        (loop for f in *a64-source-fields*
                              when (and (member f fnames) (not (assoc f fixed)) (not (member f (rest same))))
                                append
                                (cond
                                  ((or (tree-has (list :reg f) rhs1)
                                       (some (lambda (sf) (tree-has (list :reg sf) rhs1)) (rest same)))
                                   (list (list f (list :reg f) :i64)))
                                  ((or (tree-has (list :rf 'isa.a64::vreg f) rhs1)
                                       (some (lambda (sf) (tree-has (list :rf 'isa.a64::vreg sf) rhs1)) (rest same)))
                                   (list (list f (list :rf 'isa.a64::vreg f) :v128)))))))
                     (nregs (length src-specs))
                     (params (loop for i below (+ nregs (length imms))
                                   collect (intern (format nil "S~D" i) :isel)))
                     (src-kinds (append (mapcar #'third src-specs)
                                        (loop for f in imms
                                              collect (list :imm (or (cdr (assoc f widths)) (a64-field-width insn f)) :zext))))
                     (sub (append (loop for spec in src-specs for p in params
                                        collect (cons (second spec) p))
                                  (loop for sf in (rest same)
                                        for p = (second (assoc (first same) (mapcar #'list (mapcar #'first src-specs) params)))
                                        when p collect (cons (list :rf 'isa.a64::vreg sf) p))
                                  (loop for f in imms for p in (nthcdr nregs params) collect (cons f p))))
                     (computed (loop for (f . e) in exprs collect (cons f (sublis sub e :test #'equal))))
                     (full-sub (append sub computed fixed))
                     (*a64-param-widths* (loop for f in imms for p in (nthcdr nregs params)
                                               collect (cons p (or (cdr (assoc f widths)) (a64-field-width insn f)))))
                     (live-traps (remove nil (mapcar (lambda (tr) (a64-fold (let-inline (sublis full-sub tr :test #'equal))))
                                                     traps))))
                (when (and (null live-traps) (not (tree-has :a64-kept-flag rhs1)))
                  (let* ((raw (a64-fp-cmp-clean (a64-fp-inline (sublis full-sub rhs1 :test #'equal)))))
                    (when (and params (a64-vec-body-closed-p raw))
                      (a64-tile-clobbers clobbers
                      (cond
                        ;; NEON -> GPR extraction (UMOV, SMOV): keep (lane-le w s0 idx) matching guest-effects
                        (to-gpr
                         (let* ((body (let ((*uwidth-leaf* (lambda (x) (and (member x params) 128))))
                                        (simp (strip-operand-wraps raw params)))))
                           (when (a64-vec-body-closed-p body)
                             (list :op op :rkind :i64 :params params :tied nil :okinds src-kinds
                                   :body body :raw raw :exact t
                                   :insn (insn-name insn) :fixed fixed
                                   :fields (append (mapcar #'first src-specs) imms)
                                   :same same :bits bits :exprs exprs))))
                        ;; 128-bit VMAP forms (Q = 1)
                        ((and (consp raw) (eq (car raw) 'vmap) (a64-identity-index-vec-p (second raw) (fourth raw)))
                         (let ((ext-rot (a64-detect-ext-rotate raw params same)))
                           (if ext-rot
                               (list :op op :rkind :v128 :params params :tied (and tied 0) :okinds src-kinds
                                     :body ext-rot :raw raw :exact t
                                     :insn (insn-name insn) :fixed fixed
                                     :fields (append (mapcar #'first src-specs) imms)
                                     :same same :bits bits :exprs exprs)
                               (multiple-value-bind (whole lanes fin exact-lanes)
                                   (a64-extract-vmap-lanes raw (second raw) params src-kinds)
                                 (when (and whole (a64-vec-body-closed-p whole))
                                   (list :op op :rkind :v128 :params params :tied (and tied 0) :okinds src-kinds
                                         :body whole :raw raw :lanes lanes :exact-lanes exact-lanes
                                         :finite nil :lane-finite fin :exact t
                                         :insn (insn-name insn) :fixed fixed
                                         :fields (append (mapcar #'first src-specs) imms)
                                         :same same :bits bits :exprs exprs))))))
                        ;; Lane-insert forms (INS general: GPR -> Vd lane)
                        ((and (consp raw) (eq (car raw) 'set-lane-le))
                         (let* ((body (let ((*uwidth-leaf* (lambda (x)
                                                             (let ((pos (position x params)))
                                                               (when pos
                                                                 (case (nth pos src-kinds)
                                                                   (:v128 128) (:i64 64) (t nil)))))))
                                        (simp (strip-operand-wraps raw params)))))
                           (when (a64-vec-body-closed-p body)
                             (list :op op :rkind :v128 :params params :tied (and tied 0) :okinds src-kinds
                                   :body body :raw raw :exact t
                                   :insn (insn-name insn) :fixed fixed
                                   :fields (append (mapcar #'first src-specs) imms)
                                   :same same :bits bits :exprs exprs))))
                        ;; Other 128-bit vector forms (e.g. VLONG/VNARROW/etc.)
                        (t nil)))))))))))))

  (defun a64-tile-clobbers (clobbers tile)
    "TILE with the places it CLOBBERS (writes no plan reads) under :clobbers, where it has any"
    (if (and tile clobbers) (append tile (list :clobbers clobbers)) tile))

  (defun a64-derive-neon-insn (insn all-insns)
    "Derive all 128-bit NEON (and NEON <-> GPR) tiles for DEFINSN INSN from its field signature."
    (let* ((fields (insn-fields insn))
           (fnames (mapcar #'first fields)))
      (when (and (insn-body insn)
                 (member 'isa.a64::rd fnames)
                 (or (member 'isa.a64::q fnames)
                     (and (member 'isa.a64::imm5 fnames) (member 'isa.a64::rn fnames)))
                 (every (lambda (f) (member f *a64-neon-fields*)) fnames))
        (let* ((imm-fields (remove-if (lambda (f) (member f '(isa.a64::rd isa.a64::rn isa.a64::rm))) fnames))
               (bit-choices (a64-resolve-bits insn all-insns))
               (out nil))
          (flet ((emit (tl) (when tl (push tl out))))
            (dolist (bits bit-choices)
              (cond
                ;; (q): bitwise logic (AND, ORR, EOR, BIC, ORN, NOT, RBIT, BSL, BIT, BIF)
                ((a64-has-fields-p imm-fields '(isa.a64::q))
                 (emit (a64-build-neon-tile (a64-op-name insn "q1") insn '((q . 1)) nil :bits bits)))

                ;; (q size): element-sized NEON integer/compare/permute/reduce/shift-reg
                ((a64-has-fields-p imm-fields '(isa.a64::q isa.a64::size))
                 (dotimes (sz 4)
                   (emit (a64-build-neon-tile (a64-op-name insn (format nil "q1-s~D" sz)) insn
                                              `((q . 1) (size . ,sz)) nil :bits bits))))

                ;; (q sz): NEON FP (f32 sz=0, f64 sz=1)
                ((a64-has-fields-p imm-fields '(isa.a64::q isa.a64::sz))
                 (dotimes (sz 2)
                   (emit (a64-build-neon-tile (a64-op-name insn (format nil "q1-f~D" (if (= sz 0) 32 64))) insn
                                              `((q . 1) (sz . ,sz)) nil :bits bits))))

                ;; (q immh immb): NEON immediate shifts (SHL, SSHR, USHR, SRSHR, URSHR, SSRA, USRA, SLI, SRI, fixed-pt CVT)
                ((a64-has-fields-p imm-fields '(isa.a64::q isa.a64::immh isa.a64::immb))
                 ;; Quick single probe at es=32, k=1 to skip saturating/narrow/long/tied forms immediately
                 (let ((quick (a64-build-neon-tile (a64-op-name insn "probe") insn
                                                   '((q . 1) (immh . 4) (immb . 1)) nil :bits bits)))
                   (when (and quick (not (getf quick :tied)))
                     (let* ((qlb (and (getf quick :lanes) (third (first (getf quick :lanes)))))
                            (pure-shift (and (consp qlb)
                                             (or (eq (car qlb) 'ash)
                                                 (and (eq (car qlb) 'wrap) (consp (third qlb))
                                                      (eq (car (third qlb)) 'ash))))))
                       (dolist (spec '((8 1 3) (16 2 4) (32 4 5) (64 8 6)))
                         (destructuring-bind (es base eb) spec
                           (let* ((probe (a64-build-neon-tile (a64-op-name insn (format nil "q1-e~D-imm" es)) insn
                                                              '((q . 1)) '(k)
                                                              :widths `((k . ,eb))
                                                              :exprs `((immh . (logior ,base (ash k -3)))
                                                                       (immb . (logand k 7)))
                                                              :bits bits))
                                  (is-shl (and probe (not (getf probe :tied))
                                               (let ((lb (and (getf probe :lanes) (third (first (getf probe :lanes))))))
                                                 (and lb (consp lb) (eq (car lb) 'wrap) (consp (third lb)) (eq (car (third lb)) 'ash)
                                                      (eq (third (third lb)) 's1)))))
                                  (base-ks (if pure-shift
                                               '(1 2 3 4 7 8 11 12 15 16 23 24 29 31 32 52 53 63)
                                               '(1 7 8 15 16 24 31 32 63)))
                                  (counts (remove-duplicates
                                           (loop for k in base-ks
                                                 when (and (>= k 1) (< k es)) collect k
                                                 when (and pure-shift (>= (- es k) 1) (< (- es k) es)) collect (- es k)))))
                             (when is-shl (emit probe))
                             ;; Constant shift counts for pure SHL/USHR/SSHR (and standard counts for other right-shifts)
                             (when (or is-shl (not is-shl))
                               (dolist (sh (if is-shl (if pure-shift counts nil) counts))
                                 (let* ((kk (if is-shl sh (- es sh)))
                                        (ih (logior base (ash kk -3)))
                                        (ib (logand kk 7)))
                                   (when (and (>= kk 0) (< kk es))
                                     (let ((tl (a64-build-neon-tile (a64-op-name insn (format nil "q1-e~D-k~D" es sh)) insn
                                                                    `((q . 1) (immh . ,ih) (immb . ,ib)) nil :bits bits)))
                                       (when (and tl (not (getf tl :tied))
                                                  (not (and (getf tl :lanes) (integerp (third (first (getf tl :lanes)))))))
                                         (emit tl))))))))))))))

                ;; (q imm5): DUP (element), DUP (general), UMOV, SMOV
                ((a64-has-fields-p imm-fields '(isa.a64::q isa.a64::imm5))
                 ;; Q = 1 (128-bit DUP, 64-bit UMOV/SMOV) and Q = 0 (8/16/32-bit UMOV/SMOV)
                 (dolist (qv '(1 0))
                   (let ((seen-gen nil))
                     (loop for imm5 from 1 below 32
                           when (or (= (logand imm5 1) 1) (= (logand imm5 3) 2)
                                    (= (logand imm5 7) 4) (= (logand imm5 15) 8))
                             do (let ((es (cond ((= (logand imm5 1) 1) 8) ((= (logand imm5 3) 2) 16)
                                                ((= (logand imm5 7) 4) 32) (t 64))))
                                  ;; Skip redundant imm5 indices for forms that ignore index (DUP general)
                                  (unless (member es seen-gen)
                                    (let ((tl (a64-build-neon-tile (a64-op-name insn (format nil "q~D-i~D" qv imm5)) insn
                                                                   `((q . ,qv) (imm5 . ,imm5)) nil :bits bits)))
                                      (when tl
                                        (emit tl)
                                        (when (equal (getf tl :okinds) '(:i64))
                                          (push es seen-gen))))))))))

                ;; (q imm4): EXT (general 2-reg byte extract + aliased Rn=Rm 128-bit byte rotate & 64-bit swap)
                ((and (a64-has-fields-p imm-fields '(isa.a64::q isa.a64::imm4))
                      (member 'isa.a64::rn fnames) (member 'isa.a64::rm fnames))
                 (emit (a64-build-neon-tile (a64-op-name insn "q1-ror") insn '((q . 1)) '(imm4)
                                            :same '(rn rm) :widths '((imm4 . 4)) :bits bits))
                 (emit (a64-build-neon-tile (a64-op-name insn "q1-rol") insn '((q . 1)) '(k)
                                            :same '(rn rm) :widths '((k . 4))
                                            :exprs '((imm4 . (mod (- 16 k) 16))) :bits bits))
                 (emit (a64-build-neon-tile (a64-op-name insn "q1-swap64") insn '((q . 1) (imm4 . 8)) nil
                                            :same '(rn rm) :bits bits)))

                ;; (imm5) without Q: INS (general) inserting GPR into Vd lane
                ((a64-has-fields-p imm-fields '(isa.a64::imm5))
                 (loop for imm5 from 1 below 32
                       when (or (= (logand imm5 1) 1) (= (logand imm5 3) 2)
                                (= (logand imm5 7) 4) (= (logand imm5 15) 8))
                         do (emit (a64-build-neon-tile (a64-op-name insn (format nil "i~D" imm5)) insn
                                                       `((imm5 . ,imm5)) nil :bits bits))))

                ;; (q len): TBL / TBX with LEN = 0 (single 128-bit table register!)
                ((a64-has-fields-p imm-fields '(isa.a64::q isa.a64::len))
                 (emit (a64-build-neon-tile (a64-op-name insn "q1-len0") insn '((q . 1) (len . 0)) nil :bits bits))))))
          (nreverse out)))))

  (defvar *a64-neon-tiles* nil)

  (defun a64-neon-tiles (&optional (isa 'isa.a64::a64))
    "Every 128-bit NEON (and NEON <-> GPR) tile derived from ISA's DEFINSN descriptions,
     deduplicated by (rkind body okinds)"
    (or *a64-neon-tiles*
        (setq *a64-neon-tiles*
              (let* ((insns (isa-insn-list isa))
                     (cands (remove-if-not
                             (lambda (i)
                               (let ((fnames (mapcar #'first (insn-fields i))))
                                 (and (insn-body i) (member 'isa.a64::rd fnames)
                                      (or (member 'isa.a64::q fnames)
                                          (and (member 'isa.a64::imm5 fnames) (member 'isa.a64::rn fnames)))
                                      (every (lambda (f) (member f *a64-neon-fields*)) fnames))))
                             insns))
                     (groups (worker-map (lambda (i) (a64-derive-neon-insn i insns)) cands
                                         :what "the A64 NEON tiles" :name #'insn-name))
                     (best (make-hash-table :test #'equal))
                     (order nil))
                (dolist (g groups)
                  (dolist (tl g)
                    (let* ((key (list (getf tl :rkind) (getf tl :body) (getf tl :okinds)))
                           (old (gethash key best))
                           (c (a64-form-units (getf tl :insn))))
                      (cond ((null old)
                             (setf (gethash key best) (cons c tl))
                             (push key order))
                            ((< c (car old))
                             (setf (gethash key best) (cons c tl)))))))
                (loop for key in (nreverse order) collect (cdr (gethash key best)))))))

  (defun a64-all-derived-tiles (&optional (isa 'isa.a64::a64))
    "All DEFINSN-derived A64 tiles: scalar integer + scalar FP + 128-bit NEON"
    (append (a64-insn-tiles isa) (a64-fp-tiles isa) (a64-neon-tiles isa)))

  ;; ---- lane views of the derived NEON :v128 tiles --------------------------------------------------------

  (defvar *a64-vec-tiles* nil "(neon-tiles . lane-tiles)")

  (defun a64-vec-tiles ()
    "Lane views of A64's derived :v128 NEON tiles: finite and exact lane views per tile."
    (let ((tiles (a64-neon-tiles)))
      (unless (eq (car *a64-vec-tiles*) tiles)
        (setq *a64-vec-tiles*
              (cons tiles
                    (loop for tl in tiles
                          for lfin = (getf tl :lane-finite)
                          append (loop for (w params body okinds) in (getf tl :lanes)
                                       collect (list :op (getf tl :op) :rkind (lane-kind w)
                                                     :params params :okinds okinds :body body
                                                     :finite lfin :exact (not lfin)
                                                     :insn (getf tl :insn)))
                          append (loop for (w params body okinds) in (getf tl :exact-lanes)
                                       collect (list :op (getf tl :op) :rkind (lane-kind w)
                                                     :params params :okinds okinds :body body
                                                     :finite nil :exact t
                                                     :insn (getf tl :insn)))))))
      (cdr *a64-vec-tiles*)))

  (defun a64-vec-width-tiles (w)
    (remove-if-not (lambda (tl) (eq (getf tl :rkind) (lane-kind w))) (a64-vec-tiles)))

  ;; ---- A64 NEON lane cover (A64-VEC-LANE-COVER) ----------------------------------------------------------
  ;; Shares the host-neutral lane-cover core (tile.lisp): LANE-ALTERNATIVES, LANE-REGISTERS,
  ;; NARROW-BIT-TESTS, LIFT-SCALARS, LANE-PLAN-V128, VEC-LANE-COVER-BODY. Only A64-specific
  ;; NEON spellings (USHL/SSHL signed shift counts, NEG/MLA/UABD/BIC/ORN/BSL shapes) and
  ;; static byte-shift TBL cover live here.

  ;; ---- semantic 1-operand byte-gather cover via derived NEON TBL ------------------------------------------

  (defvar *a64-tbl-tile* :none)
  (defvar *in-a64-gather* nil)

  (defun a64-tbl-tile ()
    "Discover A64's single-register 16-byte gather tile purely from its derived 8-bit lane body."
    (when (eq *a64-tbl-tile* :none)
      (setq *a64-tbl-tile*
            (find-if (lambda (tl)
                       (and (equal (getf tl :okinds) '(:v128 :v128))
                            (equal (getf tl :body)
                                   '(vmap 8 (lambda (s1) (if (< s1 16) (lane-le 8 s0 (logand s1 15)) 0)) s1))))
                     (a64-neon-tiles))))
    *a64-tbl-tile*)

  (defun a64-expr-small-p (x limit)
    "T when S-expression X has at most LIMIT cons cells."
    (labels ((walk (e n)
               (cond ((< n 0) -1)
                     ((atom e) n)
                     (t (let ((n1 (walk (car e) (1- n))))
                          (if (< n1 0) -1 (walk (cdr e) n1)))))))
      (>= (walk x limit) 0)))

  (defun a64-probe-byte-map (expr op-expr)
    "Evaluate EXPR (a 128-bit function of OP-EXPR) on 5 full-width probes (all-1s, all-0s, 0..15,
     255-k complement, and mixed-bit #xA5^(17*k)) to read its exact 16-byte gather map, or nil."
    (when (and (a64-expr-small-p expr 250)
               (not (some (lambda (f) (tree-has f expr))
                          '(bit-at fadd fsub fmul fdiv fsqrt ffma feq flt fle fcvt int-to-f fcvt-to-int fround-int fmax fmin))))
      (let* ((p3 (1- (ash 1 128)))
             (e3 (subst p3 op-expr expr :test #'equal)))
        (when (plain-calls-p e3)
          (let ((v3 (eval e3)))
            (when (and (integerp v3)
                       (loop for k below 16 for b = (ldb (byte 8 (* 8 k)) v3)
                             always (or (= b 0) (= b 255))))
              (let ((v4 (eval (subst 0 op-expr expr :test #'equal))))
                (when (eql v4 0)
                  (let* ((p0 (loop for k below 16 sum (ash k (* 8 k))))
                         (p1 (loop for k below 16 sum (ash (- 255 k) (* 8 k))))
                         (p2 (loop for k below 16 sum (ash (logxor #xA5 (ldb (byte 8 0) (* 17 k))) (* 8 k))))
                         (v0 (eval (subst p0 op-expr expr :test #'equal)))
                         (v1 (eval (subst p1 op-expr expr :test #'equal)))
                         (v2 (eval (subst p2 op-expr expr :test #'equal))))
                    (when (and (integerp v0) (integerp v1) (integerp v2))
                      (let ((map (make-array 16)))
                        (dotimes (k 16 map)
                          (let ((b3 (ldb (byte 8 (* 8 k)) v3))
                                (b0 (ldb (byte 8 (* 8 k)) v0))
                                (b1 (ldb (byte 8 (* 8 k)) v1))
                                (b2 (ldb (byte 8 (* 8 k)) v2)))
                            (cond ((and (= b3 0) (= b0 0) (= b1 0) (= b2 0))
                                   (setf (aref map k) :zero))
                                  ((and (= b3 255) (< b0 16) (= b1 (- 255 b0))
                                        (= b2 (logxor #xA5 (ldb (byte 8 0) (* 17 b0)))))
                                   (setf (aref map k) b0))
                                  (t (return nil))))))))))))))))

  (defun a64-tbl-ctrl (map)
    (loop for k below 16 sum (ash (if (eq (aref map k) :zero) 16 (aref map k)) (* 8 k))))

  (defun a64-vec-gather-cover (expr kind leaves memo)
    "Cover 1-operand 128-bit byte gathers (constant splats/swaps, static byte shifts, and dynamic 0..31
     byte shifts/rotates such as SPU rotqby/rotqmby/shlqby and PPU vslo/vsro/lvlx/lvrx/vsplt*) using
     A64's semantically discovered TBL tile."
    (when (and (eq kind :v128) (consp expr)
               (member (car expr) '(ash wrap rotl rotr vmap logior bit-field vsplat))
               (not (member expr *in-a64-gather* :test #'equal)))
      (let ((*in-a64-gather* (cons expr *in-a64-gather*))
            (tbl (a64-tbl-tile))
            (ops nil))
        (labels ((collect-ops (x)
                   (cond ((atom x) nil)
                         ((and (member (car x) '(:reg :slot :rf)) (not (static-p x)))
                          (pushnew x ops :test #'equal))
                         ((eq (car x) 'quote) nil)
                         (t (mapc #'collect-ops (cdr x))))))
          (collect-ops expr))
        (cond
          ((and tbl (= (length ops) 1) (eql (uwidth (first ops)) 128))
           (let ((src (first ops)))
             (if (not (free-symbols-p (subst 0 src expr :test #'equal)))
                 (let ((map (a64-probe-byte-map expr src)))
                   (when map
                     (multiple-value-bind (sc splan) (cover src :v128 leaves memo)
                       (when sc
                         (let ((ctrl (a64-tbl-ctrl map)))
                           (values (+ sc (a64-cost (getf tbl :op) :v128) (a64-leaf-cost ctrl :v128))
                                   (list :op (getf tbl :op) :v128 '(:v128 :v128) splan (list :leaf ctrl))))))))
                 (labels ((find-scnt (x)
                            (cond ((atom x) (and (symbolp x) (not (keywordp x)) (not (boundp x))
                                                 (not (member x '(t nil)))
                                                 (multiple-value-bind (lo hi) (const-range x)
                                                   (and lo hi (>= lo 0) (<= (- hi lo) 32) (list x lo hi)))))
                                  ((member (car x) '(:reg :slot :rf quote)) nil)
                                  ((and (static-p x) (not (integerp x)))
                                   (multiple-value-bind (lo hi) (const-range x)
                                     (if (and lo hi (>= lo 0) (<= (- hi lo) 32))
                                         (list x lo hi)
                                         (some #'find-scnt (cdr x)))))
                                  (t (some #'find-scnt (cdr x))))))
                   (let ((hit (find-scnt expr)))
                     (when (and hit (not (free-symbols-p (subst 0 (first hit) (subst 0 src expr :test #'equal) :test #'equal))))
                       (destructuring-bind (scnt lo hi) hit
                         (when (a64-probe-byte-map (subst lo scnt expr :test #'equal) src)
                           (let ((ctls (loop for v from lo to hi
                                             for m = (a64-probe-byte-map (subst v scnt expr :test #'equal) src)
                                             if m collect (cons v (a64-tbl-ctrl m)) else do (return nil))))
                             (when ctls
                               (multiple-value-bind (sc splan) (cover src :v128 leaves memo)
                                 (when sc
                                   (let ((ctrl (reduce (lambda (vc rest) `(if (= ,scnt ,(car vc)) ,(cdr vc) ,rest))
                                                       (butlast ctls) :from-end t :initial-value (cdr (car (last ctls))))))
                                     (values (+ sc (a64-cost (getf tbl :op) :v128) (a64-leaf-cost ctrl :v128))
                                             (list :op (getf tbl :op) :v128 '(:v128 :v128) splan (list :leaf ctrl))))))))))))))))
          ((and tbl (= (length ops) 2))
           (labels ((find-cnt (x)
                      (cond ((atom x) nil)
                            ((member (car x) '(:reg :slot :rf quote)) nil)
                            (t (multiple-value-bind (lo hi) (const-range x)
                                 (if (and lo hi (>= lo 0) (<= hi 31) (not (static-p x))
                                          (some (lambda (o) (tree-has o x)) ops)
                                          (not (every (lambda (o) (tree-has o x)) ops)))
                                     (cons x hi)
                                     (some #'find-cnt (cdr x))))))))
             (let* ((hit (find-cnt expr))
                    (cnt (car hit))
                    (hi (cdr hit))
                    (src (and cnt (find-if-not (lambda (o) (tree-has o cnt)) ops))))
               (when (and src (eql (uwidth src) 128) (not (tree-has src cnt))
                          (not (free-symbols-p (subst 0 cnt (subst 0 src expr :test #'equal) :test #'equal))))
                 (let* ((m0 (a64-probe-byte-map (subst 0 cnt expr :test #'equal) src))
                        (m1 (and m0 (>= hi 1) (a64-probe-byte-map (subst 1 cnt expr :test #'equal) src))))
                   (when m1
                     (let* ((iota #x0F0E0D0C0B0A09080706050403020100)
                            (rev-iota #x000102030405060708090A0B0C0D0E0F)
                            (cands
                              (list (cons (lambda (j k) (logand (- j k) 15))
                                          `(vmap 8 (lambda (i s) (logand (wrap 8 (- i s)) 15)) ,iota (vsplat 8 ,cnt)))
                                    (cons (lambda (j k) (logand (- j k) 255))
                                          `(vmap 8 (lambda (i s) (wrap 8 (- i s))) ,iota (vsplat 8 ,cnt)))
                                    (cons (lambda (j k) (logand (+ j k) 255))
                                          `(vmap 8 (lambda (i s) (wrap 8 (+ i s))) ,iota (vsplat 8 ,cnt)))
                                    (cons (lambda (j k) (logand (+ (- 15 j) k) 255))
                                          `(vmap 8 (lambda (i s) (wrap 8 (+ i s))) ,rev-iota (vsplat 8 ,cnt)))
                                    (cons (lambda (j k) (logand (- 15 j k) 255))
                                          `(vmap 8 (lambda (i s) (wrap 8 (- i s))) ,rev-iota (vsplat 8 ,cnt)))))
                            (match
                              (find-if (lambda (cand)
                                         (let ((fn (car cand)))
                                           (and (loop for j below 16
                                                      for b0 = (funcall fn j 0) for b1 = (funcall fn j 1)
                                                      always (and (eql (aref m0 j) (if (< b0 16) b0 :zero))
                                                                  (eql (aref m1 j) (if (< b1 16) b1 :zero))))
                                                (loop for k from 2 to hi
                                                      for mk = (a64-probe-byte-map (subst k cnt expr :test #'equal) src)
                                                      always (and mk (loop for j below 16 for bk = (funcall fn j k)
                                                                           always (eql (aref mk j) (if (< bk 16) bk :zero))))))))
                                       cands)))
                       (when match
                         (multiple-value-bind (sc splan) (cover src :v128 leaves memo)
                           (when sc
                             (multiple-value-bind (cc cplan) (cover (simp (cdr match)) :v128 leaves memo)
                               (when cc
                                 (values (+ sc cc (a64-cost (getf tbl :op) :v128))
                                         (list :op (getf tbl :op) :v128 '(:v128 :v128) splan cplan))))))))))))))))))

  ;; ---- widened 32->64 lane cover (SPU single-precision FP via NEON .2D) -----------------------------------

  (defun a64-widened-bind-target (outer)
    "Width-sound bind-target for widened 64-bit lanes: VEC-FINITE-BIND plus rejecting signed (sext ...)
     on non-modular :laneW operands."
    (let ((fin (vec-finite-bind outer)))
      (lambda (tile var kind sub)
        (let ((w (lane-kind-width kind)))
          (if (and w (consp sub) (eq (car sub) 'sext)
                   (not (modular-only-p var (getf tile :body) w)))
              :reject
              (funcall fin tile var kind sub))))))

  (defun a64-vec-widened-cover (params body arg-plans)
    "Cover a 32-bit lane BODY (known <= 32 bits) via 64-bit NEON (.2D) on even and odd lane halves."
    (let* ((outer-uwidth *uwidth-leaf*)
           (u (let ((*uwidth-leaf* (lambda (x) (if (member x params) 32 (and outer-uwidth (funcall outer-uwidth x))))))
                (uwidth body))))
      (when (and u (<= u 32))
        (let ((tiles (remove-if
                      (lambda (tl)
                        (let ((b (getf tl :body)))
                          (or (tree-has 'feq b) (tree-has 'flt b) (tree-has 'fle b)
                              (tree-has 'int-to-f b)
                              (and (getf tl :exact) (tree-has 'fnan-p b)))))
                      (a64-vec-width-tiles 64))))
          (multiple-value-bind (lc lplan)
              (cover-lane-body (simp body) 64 params tiles #'a64-vec-leaf-cost #'a64-lane-alternatives
                               :leaf-width 32 :bind-target #'a64-widened-bind-target)
            (when lc
              (multiple-value-bind (pack pc)
                  (vec-even-odd-plan 32 params body lplan arg-plans
                                     :require-written nil
                                     :whole-plan-fn (lambda (e holes)
                                                      (let ((*in-a64-gather* (cons e *in-a64-gather*)))
                                                        (vec-whole-plan e holes))))
                (when pack (values (+ (* 2 lc) pc) pack)))))))))

  (defun a64-vec-leaf-cost (expr kind)
    (cond
      ((eq kind :v128) 0)
      ((lane-kind-width kind)
       (if (and (static-p expr) (not (member expr *lane-leaves*)))
           (a64-leaf-cost 0 :v128)
           0))
      (t 0)))

  (defun a64-shift-range-p (n max-hi)
    "T when N has known non-negative range [0, MAX-HI]"
    (multiple-value-bind (lo hi) (const-range n)
      (if (and lo hi)
          (and (>= lo 0) (<= hi max-hi))
          (let ((u (uwidth n)))
            (and u (<= (1- (ash 1 u)) max-hi))))))

  (defun a64-ushl-shape (w x cnt signed)
    "Build the exact derived lane body of A64 USHL/SSHL (width W, source X, signed 8-bit count CNT)."
    (let* ((s8 (if (= w 8) `(sext 8 ,cnt) `(sext 8 (logand ,cnt 255))))
           (s `(max ,(- (1+ w)) (min ,s8 ,w)))
           (xv (if signed `(sext ,w ,x) x)))
      `(if (< ,s 0)
           (wrap ,w (ash ,xv (- (- ,s))))
           (wrap ,w (ash ,xv ,s)))))

  (defun a64-neg-shift-count (w k)
    "Rewrite negated shift count K in width W: (- c v) -> (wrap w (- v c)), (- v) -> v, integer -> mod 2^W."
    (cond ((integerp k) (ldb (byte w 0) (- k)))
          ((and (consp k) (eq (car k) '-) (= (length k) 3)) `(wrap ,w (- ,(third k) ,(second k))))
          ((and (consp k) (eq (car k) '-) (= (length k) 2))
           (if (eql (uwidth (second k)) w) (second k) `(wrap ,w ,(second k))))
          (t `(wrap ,w (- ,k)))))

  (defun a64-lane-host-alternatives (expr w)
    "A64 NEON-specific lane spellings (USHL/SSHL/immediate shifts, NEG/MLA/UABD/BIC/ORN/BSL/carry,
     and exact-FP bridges for SPU binary64 and VMX binary32) passed to tile.lisp's LANE-ALTERNATIVES."
    (let ((out nil))
      (case (car expr)
        (wrap
         (when (and (eql (second expr) w) (= (length expr) 3) (consp (third expr)))
           (let ((e (third expr)))
             (case (car e)
               ;; (wrap w (- x)) -> (wrap w (- (sext w x))) (matches NEON NEG)
               (-
                (when (and (= (length e) 2) (not (and (consp (second e)) (eq (car (second e)) 'sext))))
                  (push `(wrap ,w (- (sext ,w ,(second e)))) out)))
               ;; (wrap w (abs (- a b))) -> (abs (- a b)) when a, b fit in w bits (matches NEON UABD)
               (abs
                (when (and (= (length e) 2) (consp (second e)) (eq (car (second e)) '-) (= (length (second e)) 3))
                  (let ((u1 (uwidth (second (second e)))) (u2 (uwidth (third (second e)))))
                    (when (and u1 u2 (<= u1 w) (<= u2 w))
                      (push e out)))))
               ;; (wrap w (ash x n)): immediate SHL/SSHR, or variable USHL/SSHL
               (ash
                (when (and (= (length e) 3) (not (tree-has 'max e)))
                  (let ((x (second e)) (n (third e)))
                    (when (and (integerp n) (> n 0) (< n w) (consp x)
                               (not (and (eq (car x) 'wrap) (eql (second x) w))))
                      (push `(wrap ,w (ash (wrap ,w ,x) ,n)) out))
                    (when (and (not (and (consp x) (eq (car x) 'sext)))
                               (a64-shift-range-p n 127))
                      (push (a64-ushl-shape w x n nil) out))
                    (when (and (consp x) (eq (car x) 'sext) (eql (second x) w) (= (length x) 3))
                      (let ((v (third x))
                            (k (cond ((and (integerp n) (< n 0)) (- n))
                                     ((and (consp n) (eq (car n) '-) (= (length n) 2)) (second n))
                                     (t nil))))
                        (when (and (integerp k) (> k 0) (< k w))
                          (push `(wrap ,w (ash ,x ,(- k))) out))
                        (when (and k (a64-shift-range-p k 127))
                          (push (a64-ushl-shape w v (a64-neg-shift-count w k) t) out)))))))
               ;; MLA operand order and wrapped factors: (+ (* a b) c) -> (+ c (* (wrap w a) (wrap w b)))
               (+
                (when (= (length (cdr e)) 2)
                  (let ((a (second e)) (b (third e)))
                    (when (and (consp a) (eq (car a) '*) (= (length a) 3)
                               (not (and (consp (second a)) (eq (car (second a)) 'wrap) (eql (second (second a)) w)
                                         (consp (third a)) (eq (car (third a)) 'wrap) (eql (second (third a)) w))))
                      (let ((wa (if (and (consp (second a)) (eq (car (second a)) 'wrap) (eql (second (second a)) w))
                                    (second a) `(wrap ,w ,(second a))))
                            (wb (if (and (consp (third a)) (eq (car (third a)) 'wrap) (eql (second (third a)) w))
                                    (third a) `(wrap ,w ,(third a)))))
                        (push `(wrap ,w (+ ,b (* ,wa ,wb))) out)))
                    (unless (and (or (atom a) (and (eq (car a) 'wrap) (eql (second a) w)))
                                 (or (atom b) (and (eq (car b) 'wrap) (eql (second b) w))))
                      (let ((wa (if (or (atom a) (and (eq (car a) 'wrap) (eql (second a) w))) a `(wrap ,w ,a)))
                            (wb (if (or (atom b) (and (eq (car b) 'wrap) (eql (second b) w))) b `(wrap ,w ,b))))
                        (push `(wrap ,w (+ ,wa ,wb)) out))))))
               (*
                (when (= (length e) 3)
                  (let ((a (second e)) (b (third e)))
                    (unless (and (consp a) (eq (car a) 'wrap) (eql (second a) w)
                                 (consp b) (eq (car b) 'wrap) (eql (second b) w))
                      (let ((wa (if (and (consp a) (eq (car a) 'wrap) (eql (second a) w)) a `(wrap ,w ,a)))
                            (wb (if (and (consp b) (eq (car b) 'wrap) (eql (second b) w)) b `(wrap ,w ,b))))
                        (push `(wrap ,w (* ,wa ,wb)) out))))))))))
        ;; Logical right shift (ash x (- k)) -> immediate USHR or variable USHL
        (ash
         (when (and (= (length expr) 3) (not (tree-has 'max expr)))
           (let* ((x (second expr)) (n (third expr))
                  (k (cond ((and (integerp n) (< n 0)) (- n))
                           ((and (consp n) (eq (car n) '-) (= (length n) 2)) (second n))
                           (t nil))))
             (when (and (integerp k) (> k 0) (< k w))
               (push `(ash ,x ,(- k)) out))
             (when (and k (a64-shift-range-p k 127))
               (push (a64-ushl-shape w x (a64-neg-shift-count w k) nil) out)))))
        ;; Bitwise BIC: (logand a (wrap w (lognot b))) -> (logand a (lognot b))
        (logand
         (when (= (length expr) 3)
           (let ((a (second expr)) (b (third expr)))
             (when (and (consp b) (eq (car b) 'wrap) (eql (second b) w)
                        (consp (third b)) (eq (car (third b)) 'lognot) (= (length (third b)) 2))
               (push `(logand ,a (lognot ,(second (third b)))) out))
             (when (and (consp a) (eq (car a) 'wrap) (eql (second a) w)
                        (consp (third a)) (eq (car (third a)) 'lognot) (= (length (third a)) 2))
               (push `(logand ,b (lognot ,(second (third a)))) out)))))
        ;; Bitwise ORN & BSL
        (logior
         (when (= (length expr) 3)
           (let ((x (second expr)) (y (third expr)))
             (when (and (consp y) (eq (car y) 'wrap) (eql (second y) w)
                        (consp (third y)) (eq (car (third y)) 'lognot) (= (length (third y)) 2))
               (push `(logior ,x (lognot ,(second (third y)))) out))
             (when (and (consp x) (eq (car x) 'wrap) (eql (second x) w)
                        (consp (third x)) (eq (car (third x)) 'lognot) (= (length (third x)) 2))
               (push `(logior ,y (lognot ,(second (third x)))) out))
             (flet ((try-bsl (p1 p2)
                      (when (and (consp p1) (eq (car p1) 'logand) (= (length p1) 3)
                                 (consp p2) (eq (car p2) 'logand) (= (length p2) 3))
                        (dolist (c (list (second p1) (third p1)))
                          (let ((b (if (eq c (second p1)) (third p1) (second p1))))
                            (dolist (nc (list (second p2) (third p2)))
                              (let ((a (if (eq nc (second p2)) (third p2) (second p2))))
                                (when (or (equal nc `(lognot ,c))
                                          (equal nc `(wrap ,w (lognot ,c))))
                                  (push `(logxor ,a (logand (logxor ,a ,b) ,c)) out)))))))))
               (try-bsl x y)
               (try-bsl y x)))))
        ;; Carry-out as unsigned compare / OR of compares (cheaper with CMHI + USHL + ORR)
        (carry-out
         (when (and (= (length expr) 4) (eql (second expr) w))
           (push `(b2i (> ,(third expr) (wrap ,w (+ ,(third expr) ,(fourth expr))))) out))
         (when (and (= (length expr) 5) (eql (second expr) w))
           (let ((a (third expr)) (b (fourth expr)) (c (fifth expr)))
             (push `(logior (b2i (> ,a (wrap ,w (+ ,a ,b))))
                            (b2i (> (wrap ,w (+ ,a ,b)) (wrap ,w (+ (wrap ,w (+ ,a ,b)) ,c)))))
                   out))))
        ;; Borrow-extended exact identity: (>= y (+ x (- 1 b))) <-> (y > x) | ((y == x) & b)
        (b2i
         (when (= (length expr) 2)
           (let ((c (second expr)))
             (when (and (consp c) (eq (car c) '>=) (= (length c) 3)
                        (consp (third c)) (eq (car (third c)) '+) (= (length (third c)) 3)
                        (consp (third (third c))) (eq (car (third (third c))) '-)
                        (eql (second (third (third c))) 1) (= (length (third (third c))) 3))
               (let ((y (second c)) (x (second (third c))) (b (third (third (third c)))))
                 (push `(logior (b2i (> ,y ,x)) (logand (b2i (= ,y ,x)) ,b)) out))))))
        ;; Symmetric unsigned abs-diff for UABD/SABD
        (abs
         (when (and (= (length expr) 2) (consp (second expr)) (eq (car (second expr)) '-)
                    (= (length (second expr)) 3))
           (push `(abs (- ,(third (second expr)) ,(second (second expr)))) out)))
        ;; NEON TBL lane body shape: (lane-le 8 r idx) with idx in 0..15 -> (if (< idx 16) (lane-le 8 r (logand idx 15)) 0)
        (lane-le
         (when (and (= w 8) (eql (second expr) 8) (= (length expr) 4)
                    (not (and (consp (fourth expr)) (eq (car (fourth expr)) 'logand) (eql (third (fourth expr)) 15))))
           (multiple-value-bind (lo hi) (lane-range (fourth expr) 8)
             (when (and lo (>= lo 0) (<= hi 15))
               (push `(if (< ,(fourth expr) 16) (lane-le 8 ,(third expr) (logand ,(fourth expr) 15)) 0) out)))))
        ;; Lane rotate count modulo W so both shift counts fit in [0, W] for NEON USHL
        (rotl
         (when (and (eql (second expr) w) (= (length expr) 4)
                    (let ((u (uwidth (fourth expr)))) (or (null u) (> (ash 1 u) w))))
           (push `(rotl ,w ,(third expr) (logand ,(fourth expr) ,(1- w))) out)))
        ;; SPU binary64 default-NaN ops (dfa..dfnma; an invalid one is the tile's own default NaN) & non-NaN
        ;; binary32 VMX FMUL (vcfux/vcfsx) via derived exact NEON tiles
        ((fadd fsub fmul fdiv ffma)
         (cond
           ((and (= w 64) (eq (second expr) :f64) (keywordp (third expr)))
            (let* ((args (cdddr expr))
                   (x (a64-exact-fp-inst (funcall *tile-source*) (car expr) :f64 (third expr) args)))
              (when x
                (push `(if (or ,@(mapcar (lambda (a) `(fnan-p :f64 ,a)) args)) #x7FF8000000000000 ,x) out))))
           ((and (= w 32) (eq (car expr) 'fmul) (eq (second expr) :f32) (keywordp (third expr))
                 (= (length expr) 5)
                 (every (lambda (a)
                          (or (and (integerp a) (<= (logand a #x7FFFFFFF) #x7F800000))
                              (and (consp a) (eq (car a) 'int-to-f))
                              (and (consp a) (eq (car a) 'ash) (= (length a) 3) (eql (third a) 23)
                                   (multiple-value-bind (lo hi) (const-range (second a))
                                     (and lo (>= lo 0) (< hi 255))))))
                        (cdddr expr)))
            (let ((x (a64-exact-fp-inst (funcall *tile-source*) 'fmul :f32 (third expr) (cdddr expr))))
              (when x (push x out))))))
        ;; Saturating float->int of binary32 FMUL (VMX vctsxs/vctuxs): FCVT-TO-INT maps every NaN to 0,
        ;; so the scaled input FMUL can use A64's exact NEON FMUL directly
        (fcvt-to-int
         (when (and (= w 32) (= (length expr) 6) (eq (second expr) :f32)
                    (consp (fourth expr)) (eq (car (fourth expr)) 'fmul)
                    (eq (second (fourth expr)) :f32) (keywordp (third (fourth expr))))
           (let ((x (a64-exact-fp-inst (funcall *tile-source*) 'fmul :f32 (third (fourth expr)) (cdddr (fourth expr)))))
             (when x
               (push `(fcvt-to-int :f32 ,(third expr) ,x ,(fifth expr) ,(sixth expr)) out)))))
        ;; VMX binary32 FP NaN tests and NaN-guarded IEEE ops (inside REST no operand is NaN,
        ;; so core IEEE op == A64's exact NEON FP lane body identically)
        (if
         (when (and (= w 32) (= (length expr) 4) (consp (second expr)))
           (let ((c (second expr)))
             (cond
               ((and (eq (car c) 'fnan-p) (eq (second c) :f32) (= (length c) 3))
                (push `(if (> (logand ,(third c) #x7FFFFFFF) #x7F800000) ,(third expr) ,(fourth expr)) out))
               ((and (eq (car c) 'fsnan-p) (eq (second c) :f32) (= (length c) 3))
                (push `(if (and (> (logand ,(third c) #x7FFFFFFF) #x7F800000) (= (logand ,(third c) #x00400000) 0))
                           ,(third expr) ,(fourth expr))
                      out))
               ((and (eq (car c) 'or)
                     (every (lambda (p) (and (consp p) (eq (car p) 'fnan-p) (eq (second p) :f32) (= (length p) 3)))
                            (cdr c)))
                (let* ((guarded (mapcar #'third (cdr c)))
                       (rest (fourth expr))
                       (u (if (and (consp rest) (eq (car rest) 'wrap) (eql (second rest) 32)) (third rest) rest))
                       (flush (and (consp u) (eq (car u) 'fftz) (eq (second u) :f32)))
                       (u1 (if flush (third u) u))
                       (neg-nan (and (consp u1) (eq (car u1) 'if) (= (length u1) 4)
                                     (consp (second u1)) (eq (car (second u1)) 'fnan-p) (eq (second (second u1)) :f32)
                                     (equal (third (second u1)) (third u1))
                                     (equal (fourth u1) `(logxor ,(third u1) #x80000000))))
                       (op-form (if neg-nan (third u1) u1)))
                  (when (consp op-form)
                    (let* ((op (car op-form))
                           (args (cond ((and (member op '(fadd fsub fmul fdiv ffma)) (eq (second op-form) :f32)
                                             (keywordp (third op-form)))
                                        (cdddr op-form))
                                       ((and (member op '(fmax fmin)) (eq (second op-form) :f32))
                                        (cddr op-form))
                                       (t nil)))
                           (mode (if (member op '(fmax fmin)) nil (third op-form))))
                      (flet ((unneg (v)
                               (if (and (consp v) (eq (car v) 'logxor) (= (length v) 3) (eql (third v) #x80000000))
                                   (second v) v)))
                        (when (and args (every (lambda (v) (member (unneg v) guarded :test #'equal)) args))
                          (let ((x (a64-exact-fp-inst (funcall *tile-source*) op :f32 mode args)))
                            (when (and x (not (equal x expr)))
                              (let* ((x1 (if neg-nan `(if (fnan-p :f32 ,x) ,x (logxor ,x #x80000000)) x))
                                     (x2 (if flush `(fftz :f32 ,x1) x1)))
                                (push `(if ,c ,(third expr) ,x2) out)))))))))))))))
      (nreverse out)))

  (defun a64-lane-alternatives (expr kind)
    "Other spellings of EXPR as a lane of KIND: tile.lisp's host-neutral LANE-ALTERNATIVES with
     A64 NEON-specific spellings (A64-LANE-HOST-ALTERNATIVES)."
    (let ((w (lane-kind-width kind)))
      (when (and w (consp expr))
        (lane-alternatives expr w (a64-lane-host-alternatives expr w)))))

  (defun a64-vec-lane-cover (expr kind leaves memo)
    "A64 :lane-cover hook: 1-operand semantic TBL byte gathers and VMAP lane-body covering via
     tile.lisp's host-neutral core using A64's derived NEON tiles."
    (when (eq kind :v128)
      (multiple-value-bind (gc gplan) (a64-vec-gather-cover expr kind leaves memo)
        (when gc (return-from a64-vec-lane-cover (values gc gplan))))
      (let ((parts (vmap-parts (if (eq (car expr) 'vmap) expr (bitwise-as-lanes expr)))))
        (when (and parts (member (first parts) *lane-widths*))
          (destructuring-bind (w0 p0 b0 a0) parts
            ;; A VMAP whose every argument is static and whose body reads only params and static fields
            ;; (e.g. SPU FSMBI) is a static 128-bit constant vector leaf
            (when (and (every #'static-p a0)
                       (static-p (sublis (mapcar (lambda (p) (cons p 0)) p0) b0)))
              (return-from a64-vec-lane-cover (values (a64-leaf-cost expr :v128) (list :leaf expr)))))
          (vec-lane-cover-body parts leaves memo #'a64-vec-width-tiles #'a64-vec-leaf-cost
                               #'a64-lane-alternatives #'a64-vec-widened-cover))))))
