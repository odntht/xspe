;;;; lanebits.lisp - a lane map read bit by bit, and other spellings of a lane's value.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Facts of the vocabulary's forms alone, which no ISA and no host has a part in: what a form reads
;;;; (FREE-SYMBOLS-P, PLAIN-CALLS-P), any bits of a body over vectors as a function of its operands' bits
;;;; (LANE-FIELD), and identities of one lane's value (LANE-VALUE-ALTERNATIVES), each proved for lanes of 16 and of
;;;; 32 bits by tests/isel/lanevalues.lisp. The selectors ask here; what a tile is, they know.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(*effectful-vocabulary* free-symbols-p core-macro-p plain-calls-p free-mention-p vmap-parts lane-normal *lane-field-memo*
            not-lanes lane-scalar lane-field lane-factor lane-value-alternatives lane-product-halves gather-bits-folded
            lane-low-fields lane-no-zeros number-as-lane))

  ;; ---- what a form reads -----------------------------------------------------------------------------------

  (defparameter *effectful-vocabulary*
    '("MEM-WRITE" "WMEM-WRITE" "SMEM-WRITE" "SET-MEM" "RAISE" "BRANCH-TO" "NULLIFY" "SET-REG-LOAD" "END-BLOCK"
      "PUSH-TOKEN" "POP-TOKEN" "UNSOURCED" "NO-CORE-BODY")
    "core vocabulary forms that have an effect (guest memory writes, an
     exception, a write of the next pc, the end of a block, a control
     stack's push and pop, what no source says: docs/norm.md)")

  (defun free-symbols-p (x)
    "does X mention a variable (a symbol that is not T, NIL or a keyword, in
     an argument position)? A form met again in a DAG is not walked again"
    (let ((seen nil) (n 0))
      (labels ((walk (x)
                 (cond ((null x) nil)
                       ((symbolp x) (not (or (eq x t) (keywordp x))))
                       ((atom x) nil)
                       ((eq (car x) 'quote) nil)
                       ((and seen (gethash x seen)) nil)
                       (t (when (and (null seen) (> (setq n (1+ n)) 64))
                            (setq seen (make-hash-table :test 'eq)))
                          (when seen (setf (gethash x seen) t))
                          (some #'walk (cdr x))))))
        (walk x))))

  (defun core-macro-p (f)
    "is F a macro of the core vocabulary with no effect (BIT-AT, BIT-FIELD,
     B2I ...), whose value on constants is a constant?"
    (and (symbolp f) (macro-function f) (symbol-package f)
         (string= (package-name (symbol-package f)) "CORE")
         (not (member (symbol-name f) *effectful-vocabulary* :test #'string=))))

  (defun plain-calls-p (x)
    "is X built only of calls to ordinary functions (or the core
     vocabulary's pure macros: a field's bit of a constant is one), numbers
     and quoted data?"
    (cond ((atom x) t)
          ((eq (car x) 'quote) t)
          (t (and (symbolp (car x)) (not (keywordp (car x))) (fboundp (car x))
                  (or (not (macro-function (car x))) (core-macro-p (car x)))
                  (not (special-operator-p (car x)))
                  (every #'plain-calls-p (cdr x))))))

  (defun free-mention-p (x vars)
    "does X read one of VARS that no LAMBDA in it binds again (the lane maps in it name their lanes alike)?"
    (cond ((atom x) (and (member x vars) t))
          ((eq (car x) 'quote) nil)
          ((eq (car x) 'lambda) (some (lambda (y) (free-mention-p y (set-difference vars (second x)))) (cddr x)))
          (t (some (lambda (y) (free-mention-p y vars)) (if (consp (car x)) x (cdr x))))))

  ;; ---- a lane map, its parts and its bits --------------------------------------------------------------------

  (defun vmap-parts (form)
    "-> width, lane params, lane body (one form), operands; or nil"
    (when (and (consp form) (eq (car form) 'vmap))
      (destructuring-bind (w (lam params &rest body) &rest args) (cdr form)
        (when (and (eq lam 'lambda) (integerp w) (= (length body) 1))
          (list w params (car body) args)))))

  (defun lane-normal (x)
    "a lane body with its LETs put in and its CONDs as IFs: a DAG, each LET's value one form
     at each of its reads (DAG-REWRITE)"
    (dag-rewrite (lambda (x walk)
                   (cond ((and (member (car x) '(let let*)) (every #'consp (second x)))
                          (let ((body (car (last x))))
                            (dolist (b (reverse (second x))) (setq body (dag-subst (second b) (first b) body)))
                            (values (funcall walk body) t)))
                         ((eq (car x) 'cond)
                          (values (funcall walk (reduce (lambda (clause rest) (if (eq (car clause) t) (second clause)
                                                                                  `(if ,(car clause) ,(second clause) ,rest)))
                                                        (cdr x) :from-end t :initial-value 0))
                                  t))
                         (t (values nil nil))))
                 x))

  (defvar *lane-field-memo* nil
    "an EQ table: a subexpression -> ((p . s) . its bits) known; shared subexpressions in
     a body DAG are read once per (p . s)")

  (defun lane-scalar (x vecs imms)
    "X, a non-vector value in a form's body, with every bit range of a vector operand in it
     read by LANE-FIELD"
    (when (and (consp x) (eq (car x) 'ldb) (consp (second x)) (eq (car (second x)) 'byte)
               (not (free-symbols-p (second x))) (plain-calls-p (second x))
               (not (and (integerp (second (second x))) (integerp (third (second x))))))
      (setq x (list 'ldb (list 'byte (eval (second (second x))) (eval (third (second x)))) (third x))))
    (cond ((member x vecs) (throw 'not-lanes nil))
          ((atom x) x)
          ((eq (car x) 'quote) x)
          ((and (eq (car x) 'bit-field) (integerp (third x)) (integerp (fourth x)))
           (lane-field (second x) (third x) (fourth x) vecs imms))
          ((and (eq (car x) 'wrap) (integerp (second x)))
           (lane-field (third x) 0 (second x) vecs imms))
          ((and (eq (car x) 'bit-at) (integerp (third x)))
           (lane-field (second x) (third x) 1 vecs imms))
          ((and (eq (car x) 'ldb) (consp (second x)) (eq (car (second x)) 'byte)
                (integerp (second (second x))) (integerp (third (second x))))
           (lane-field (third x) (third (second x)) (second (second x)) vecs imms))
          (t (cons (car x) (mapcar (lambda (y) (lane-scalar y vecs imms)) (cdr x))))))

  (defun lane-field (x p s vecs imms)
    "the bits [P, P+S) of X over vector operands VECS and immediates IMMS ((name . width) ...),
     as an S-bit expression in which a vector operand appears only as (bit-field v q r); throws
     NOT-LANES when the bits cannot be read as a function of operand bit ranges"
    (let ((memo (and (consp x) *lane-field-memo* (assoc (cons p s) (gethash x *lane-field-memo*) :test #'equal))))
      (if memo
          (cdr memo)
          (let ((v (lane-field-1 x p s vecs imms)))
            (when (and (consp x) *lane-field-memo*)
              (push (cons (cons p s) v) (gethash x *lane-field-memo*)))
            v))))

  (defun lane-field-1 (x p s vecs imms)
    (flet ((fld (y q r) (lane-field y q r vecs imms))
           (within (q r k) (and (>= q 0) (<= (+ q r) k))))
      (cond
        ((integerp x) (ldb (byte s p) x))
        ((member x vecs) `(bit-field ,x ,p ,s))
        ((assoc x imms)
         (let ((w (cdr (assoc x imms))))
           (cond ((>= p w) 0)
                 ((and (= p 0) (>= s w)) x)
                 (t `(bit-field ,x ,p ,s)))))
        ((atom x) (throw 'not-lanes nil))
        (t
         (case (car x)
           (dpb
            (destructuring-bind (v bs y) (cdr x)
              (when (and (consp bs) (eq (car bs) 'byte) (not (free-symbols-p bs)) (plain-calls-p bs)
                         (not (and (integerp (second bs)) (integerp (third bs)))))
                (setq bs (list 'byte (eval (second bs)) (eval (third bs)))))
              (unless (and (consp bs) (eq (car bs) 'byte) (integerp (second bs)) (integerp (third bs)))
                (throw 'not-lanes nil))
              (let ((size (second bs)) (pos (third bs)))
                (cond ((within (- p pos) s size) (fld v (- p pos) s))
                      ((or (<= (+ p s) pos) (>= p (+ pos size))) (fld y p s))
                      (t (throw 'not-lanes nil))))))
           ((bit-field wrap ldb)
            (multiple-value-bind (y q r)
                (case (car x)
                  (bit-field (values (second x) (third x) (fourth x)))
                  (wrap (values (third x) 0 (second x)))
                  (t (values (third x) (third (second x)) (second (second x)))))
              (when (and (not (integerp q)) (consp q) (not (free-symbols-p q)) (plain-calls-p q))
                (setq q (eval q)))
              (unless (integerp r) (throw 'not-lanes nil))
              (unless (integerp q)
                (if (and (= p 0) (= s r) (member y vecs))
                    (return-from lane-field-1 `(bit-field ,y ,(lane-scalar q vecs imms) ,r))
                    (throw 'not-lanes nil)))
              (cond ((<= (+ p s) r) (fld y (+ q p) s))
                    ((>= p r) 0)
                    (t (throw 'not-lanes nil)))))
           (ash
            (let ((k (if (and (consp (third x)) (not (free-symbols-p (third x))) (plain-calls-p (third x)))
                         (eval (third x)) (third x))))
              (cond ((not (integerp k))
                     (if (= p 0)
                         `(wrap ,s ,(lane-scalar x vecs imms))
                         `(bit-field ,(lane-scalar x vecs imms) ,p ,s)))
                    ((<= k 0) (fld (second x) (- p k) s))
                    ((>= p k) (fld (second x) (- p k) s))
                    ((<= (+ p s) k) 0)
                    (t (throw 'not-lanes nil)))))
           ((logand logior logxor)
            (cons (car x) (mapcar (lambda (y) (fld y p s)) (cdr x))))
           (lognot `(wrap ,s (lognot ,(fld (second x) p s))))
           (rotl
            (destructuring-bind (w y n) (cdr x)
              (when (and (consp n) (not (free-symbols-p n)) (plain-calls-p n)) (setq n (eval n)))
              (unless (and (integerp w) (integerp n) (<= (+ p s) w)) (throw 'not-lanes nil))
              (let ((q (mod (- p n) w)))
                (if (<= (+ q s) w) (fld y q s) (throw 'not-lanes nil)))))
           (bswap
            (let ((n (second x)))
              (unless (and (integerp n) (= (mod p 8) 0) (= s 8)) (throw 'not-lanes nil))
              (if (>= p n) 0 (fld (third x) (- n 8 p) 8))))
           (if (let ((c (lane-scalar (second x) vecs imms)))
                 (if (or (member c '(t nil)) (and (consp c) (not (free-symbols-p c)) (plain-calls-p c)))
                     (fld (if (eval c) (third x) (fourth x)) p s)
                     (let ((a (fld (third x) p s)) (b (fld (fourth x) p s)))
                       (if (equal a b) a (list 'if c a b))))))
           (vmap
            (let ((parts (vmap-parts x)))
              (unless parts (throw 'not-lanes nil))
              (destructuring-bind (w params body args) parts
                (unless (and (= s w) (= (mod p w) 0)) (throw 'not-lanes nil))
                `(wrap ,w ,(lane-scalar
                            (dag-sublis (mapcar (lambda (pa a) (cons pa (fld a p w))) params args) body)
                            vecs imms)))))
           (t (let ((y (lane-scalar x vecs imms)))
                (if (= p 0) `(wrap ,s ,y) `(bit-field ,y ,p ,s)))))))))

  ;; ---- a lane's value in other words ------------------------------------------------------------------------

  (defun lane-factor (x w fits)
    "factor X of a product cut to a lane of W bits as the field of a lane that it is, read with its sign or
     without: a lane shifted down is its top bits, one shifted up by as much first its low bits. FITS tells a value
     of at most W bits"
    (let* ((low (and (consp x) (member (car x) '(wrap logand bit-field sext)) (= (length x) (if (eq (car x) 'bit-field) 4 3))))
           (k (and (consp x) (eq (car x) 'ash) (integerp (third x)) (< (- w) (third x) 0) (- (third x))))
           (signed (and k (consp (second x)) (eq (car (second x)) 'sext) (eql (second (second x)) w)))
           (y (and k (if signed (third (second x)) (second x))))
           (z (if (and (consp y) (eq (car y) 'wrap) (eql (second y) w)) (third y) y)))
      (cond ((and low (eq (car x) 'wrap) (eql (second x) w)) (lane-factor (third x) w fits))
            ((and k (or signed (funcall fits y)))
             (let ((n (- w k)) (up (and (consp z) (eq (car z) 'ash) (eql (third z) k) (or signed (not (eq z y))))))
               (cond (up `(,(if signed 'sext 'wrap) ,n ,(second z)))
                     (signed `(sext ,n (bit-field ,y ,k ,n)))
                     (t `(bit-field ,y ,k ,n)))))
            ((and low (eq (car x) 'sext) (consp (third x)) (member (car (third x)) '(wrap bit-field logand)))
             (let ((f (lane-factor (third x) w fits))) (if (and (consp f) (eq (car f) 'wrap) (<= (second x) (second f))) `(sext ,(second x) ,(third f)) x)))
            ((and low (eq (car x) 'bit-field) (eql (third x) 0)) `(wrap ,(fourth x) ,(second x)))
            ((and low (eq (car x) 'logand) (integerp (third x)) (> (third x) 0) (= (logand (third x) (1+ (third x))) 0))
             `(wrap ,(integer-length (third x)) ,(second x)))
            (t x))))

  (defun lane-value-alternatives (expr w fits)
    "other spellings of EXPR, a lane of W bits, FITS telling a value of at most W bits:
       a product cut to the lane, each factor as the field of a lane it is (LANE-FACTOR); one of a half read with its
       sign and a half read without, as the product of both read with it and the first where the second's top bit is
       set, a half up;
       a comparison of a narrower number read with its sign, as of the lane that it fills;
       a constant added past half the lane, as the negative number of the same bits, which an immediate may be;
       a sum of two lanes past the largest lane, as the sum cut to the lane below either;
       a lane that is 0, as one that is not above it"
    (let ((out nil) (inner (and (consp expr) (eq (car expr) 'wrap) (eql (second expr) w) (consp (third expr)) (= (length (third expr)) 3) (third expr)))
          (test (and (consp expr) (eq (car expr) 'if) (= (length expr) 4) (consp (second expr)) (= (length (second expr)) 3) (second expr))))
      (when (and inner (eq (car inner) '*))
        (let ((a (lane-factor (second inner) w fits)) (b (lane-factor (third inner) w fits)) (n (floor w 2)))
          (unless (equal (list a b) (cdr inner)) (push `(wrap ,w (* ,a ,b)) out))
          (flet ((field (f sign) (and (consp f) (eq (car f) (if sign 'sext 'wrap)) (eql (second f) n) (third f)))
                 (top (f) (and (consp f) (eq (car f) 'bit-field) (eql (third f) n) (eql (fourth f) n) f)))
            (when (and (field b t) (or (field a nil) (top a))) (rotatef a b))
            (let ((x (field a t)) (y (or (field b nil) (top b))))
              (when (and x y)
                (push `(wrap ,w (+ (* ,a (sext ,n ,y)) (wrap ,w (ash (if (logbitp ,(1- n) ,y) ,x 0) ,n)))) out))))))
      (when (and inner (eq (car inner) '+) (integerp (third inner)) (<= (ash 1 (1- w)) (third inner) (1- (ash 1 w))))
        (push `(wrap ,w (+ ,(second inner) ,(- (third inner) (ash 1 w)))) out))
      (when (and test (member (car test) '(> <)))
        (let ((ops (mapcar (lambda (o) (if (and (consp o) (eq (car o) 'sext) (integerp (second o)) (< (second o) w)) `(sext ,w (wrap ,w ,o)) o))
                           (cdr test))))
          (unless (equal ops (cdr test)) (push `(if (,(car test) ,@ops) ,(third expr) ,(fourth expr)) out))))
      (when (and test (eq (car test) '=) (eql (third test) 0) (not (integerp (second test))) (funcall fits (second test)))
        (push `(if (> ,(second test) 0) ,(fourth expr) ,(third expr)) out))
      (when (and test (eq (car test) '>) (eql (third test) (1- (ash 1 w))) (consp (second test)) (eq (car (second test)) '+)
                 (= (length (second test)) 3) (every fits (cdr (second test))))
        (destructuring-bind (x y) (cdr (second test))
          (push `(if (> ,x (wrap ,w (+ ,x ,y))) ,(third expr) ,(fourth expr)) out)))
      (nreverse out)))

  (defun lane-product-halves (form)
    "FORM, a VMAP of W-bit lanes each the high or the low half of a product of two lanes, as a map of lanes twice as
     wide: the products of their upper halves and those of their lower ones, each exact, and the halves asked for put
     together; nil for any other. The low half is the same read with a sign or without, and is asked of the signed
     products, which a high half beside it has"
    (let* ((p (vmap-parts form)) (w (first p)) (body (and p (lane-normal (third p)))))
      (when (and p (member w '(8 16 32)))
        (let* ((x (if (and (consp body) (eq (car body) 'wrap) (eql (second body) w)) (third body) body))
               (high (and (consp x) (eq (car x) 'ash) (eql (third x) (- w)))) (m (if high (second x) x)) (w2 (* 2 w)) (ones (1- (ash 1 w))))
          (flet ((lane (f) (cond ((member f (second p)) (list f nil))
                                 ((and (consp f) (eq (car f) 'sext) (eql (second f) w) (member (third f) (second p))) (list (third f) t)))))
            (when (and (consp m) (eq (car m) '*) (= (length m) 3) (or high (not (eq x body))))
              (let ((a (lane (second m))) (b (lane (third m))))
                (when (and a b)
                  (flet ((part (f half) (let ((v (if half `(bit-field ,(first f) ,w ,w) (first f))))
                                          (if (or (second f) (not high)) `(sext ,w ,v) (if half v `(wrap ,w ,v))))))
                    (let ((even `(wrap ,w2 (* ,(part a t) ,(part b t)))) (odd `(wrap ,w2 (* ,(part a nil) ,(part b nil)))))
                      `(vmap ,w2 (lambda ,(second p)
                                   ,(if high `(logior (logand ,even ,(ash ones w)) (ash ,odd ,(- w)))
                                        `(logior (wrap ,w2 (ash ,even ,w)) (logand ,odd ,ones))))
                             ,@(fourth p))))))))))))

  (defun gather-bits-folded (form)
    "FORM, (ash (gather-bits W V) AT) for lanes of 8 or 16 bits and AT a whole byte, by logic and moves of bytes alone,
     for a host with no instruction that gathers bits; nil for any other. Each lane keeps the bit that is its own in
     the result; the register or'ed with itself moved up by 4, 2 and 1 lanes then has all eight in the last lane of
     each half (of a register of 16-bit lanes: of the whole), which are the result's bytes"
    (let* ((g (and (consp form) (eq (car form) 'ash) (second form))) (at (and g (third form))) (w (and (consp g) (eq (car g) 'gather-bits) (second g))))
      (when (and (member w '(8 16)) (integerp at) (<= 0 at 112) (zerop (mod at 8)))
        (let* ((iota (loop for i below 16 sum (ash i (* 8 i)))) (b (floor w 8))
               (x `(logand ,(third g) ,(loop for i below (floor 128 w) sum (ash (ash 1 (mod i 8)) (* w i))))))
          (dolist (n '(4 2 1))
            (setq x `(let ((r ,x)) (logior r (vmap 8 (lambda (l) (lane-le 8 r (logand (- l ,(* n b)) 15))) ,iota)))))
          (let ((k (floor at 8)))
            `(let ((r ,x)) (vmap 8 (lambda (l) (if (= l ,k) (lane-le 8 r ,(* 7 b)) ,(if (= w 8) `(if (= l ,(1+ k)) (lane-le 8 r 15) 0) 0))) ,iota)))))))

  (defun number-as-lane (x leaf-p constant-p)
    "X, a number computed from leaves (LEAF-P) and constants (CONSTANT-P), as what one lane computes: the same over a
     variable for each leaf, and ((variable . leaf) ...). On a machine that keeps a number in one lane of a vector
     register, whatever the lanes beside it hold, an operation on every lane by itself computes it"
    (let ((args nil))
      (labels ((walk (x)
                 (cond ((or (atom x) (eq (car x) 'quote) (funcall constant-p x)) x)
                       ((funcall leaf-p x)
                        (car (or (rassoc x args :test #'equal)
                                 (car (push (cons (intern (format nil "%NUMBER-~D" (length args)) :core) x) args)))))
                       (t (cons (car x) (mapcar #'walk (cdr x)))))))
        (let ((body (walk x))) (values body args)))))

  (defun lane-low-fields (x)
    "X, a lane's body, with a low field written one way, however it was read: (SEXT N V) and, of a lane, (WRAP N L)"
    (dag-rewrite (lambda (y walk)
                   (let ((z (if (eq (car y) 'sext) (third y) y)))
                     (when (and (consp z) (eq (car z) 'bit-field) (eql (third z) 0) (integerp (fourth z)))
                       (cond ((not (eq z y)) (when (eql (second y) (fourth z)) (values `(sext ,(second y) ,(funcall walk (second z))) t)))
                             ((and (symbolp (second z)) (>= (fourth z) 8)) (values `(wrap ,(fourth z) ,(second z)) t))))))
                 x))

  (defun lane-no-zeros (b)
    "B, a byte LANE-FIELD read, with what is and'ed with 0 as 0"
    (dag-rewrite (lambda (x walk) (declare (ignore walk)) (if (and (eq (car x) 'logand) (member 0 x)) (values 0 t) (values nil nil))) b))

  ;; the bits GATHER-BITS takes from the lanes, one term a lane, for a host whose tiles do not name the form
  (dolist (w '(8 16 32))
    (register-identity (list (intern (format nil "GATHER-BITS-~D" w) :core) '(v) `(gather-bits ,w v)
                             `(logior ,@(let ((n (floor 128 w))) (loop for i below n collect `(ash (bit-at (lane-le ,w v ,i) 0) ,i))))
                             nil nil t nil)))
  ;; and those of eight lanes as those of their low bytes, moved together
  (register-identity '(gather-bits-16-8 (v) (gather-bits 16 v)
                       (gather-bits 8 (vmap 8 (lambda (l) (if (< l 8) (lane-le 8 v (logand (* 2 l) 15)) 0)) #x0F0E0D0C0B0A09080706050403020100))
                       nil nil t nil)))
