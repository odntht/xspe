;;;; bits.lisp - the canonical bit vocabulary of every semantics body.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Guest ISAs (PPU, SPU) and host helper ISAs (x86-64, SPIR-V) describe their
;;;; operations with the SAME forms, so ctil can match a guest operation's
;;;; meaning against host operations (instruction selection). Prefer these
;;;; macros over ad-hoc spellings of the same thing: one meaning, one form.
;;;;
;;;; Bit positions here are LSB-0 (bit 0 = least significant). An ISA whose
;;;; manuals number bits MSB-0 (PowerPC) converts in its own helpers.
;;;; Every width argument N must be a constant.

;; x modulo 2^n: the result of an n-bit register operation

(in-package :core)

(defmacro wrap (n x) `(ldb (byte ,n 0) ,x))

;; the low n bits of x read as a two's complement signed integer (past 128
;; bits as the complement of the complement's field: v - 2^n would need a
;; constant of n + 1 bits, more than a run-time value of 256 bits holds;
;; past 256 bits as the field's low n - 1 bits with -2^(n-1) above them:
;; the field's mask, 2^n - 1, is past ctil's transpile-time integers, which
;; stop at 511 bits and a sign, and -2^(n-1) is not).
;; N may be a run-time width (a field's value, for example): then a width of
;; 0 gives 0, and the width is at most 128
(defmacro sext (n x)
  (let ((v (gensym "V")))
    (if (integerp n)
        `(let ((,v (ldb (byte ,n 0) ,x)))
           (the (signed-byte ,n)
                (if (logbitp ,(1- n) ,v)
                    ,(cond ((> n 256) `(logior (ldb (byte ,(1- n) 0) ,v) ,(ash -1 (1- n))))
                           ((> n 128) `(lognot (logxor ,v ,(1- (ash 1 n)))))
                           (t `(- ,v ,(ash 1 n))))
                    ,v)))
        (let ((w (gensym "W")))
          `(let* ((,w ,n) (,v (ldb (byte ,w 0) ,x)))
             (if (and (> ,w 0) (logbitp (- ,w 1) ,v)) (- ,v (ash 1 ,w)) ,v))))))

;; bits [pos, pos+width) of x, LSB-0
(defmacro bit-field (x pos width) `(ldb (byte ,width ,pos) ,x))

;; 1 if bit pos of x is set, else 0
(defmacro bit-at (x pos) `(ldb (byte 1 ,pos) ,x))

;; 1 for true, 0 for false
(defmacro b2i (test) `(if ,test 1 0))

;; n-bit rotates; the count is taken modulo n
(defmacro rotl (n x k)
  (let ((v (gensym "V")) (s (gensym "S")))
    `(let ((,v (ldb (byte ,n 0) ,x)) (,s (mod ,k ,n)))
       (ldb (byte ,n 0) (logior (ash ,v ,s) (ash ,v (- ,s ,n)))))))

(defmacro rotr (n x k) `(rotl ,n ,x (- ,n (mod ,k ,n))))

;; reverse the bytes of an n-bit value (n a multiple of 8)
(defmacro bswap (n x)
  (let ((v (gensym "V")))
    `(let ((,v ,x))
       (logior ,@(loop for i below (floor n 8)
                       collect `(ash (ldb (byte 8 ,(* 8 i)) ,v) ,(* 8 (- (floor n 8) 1 i))))))))

;; count leading zeros of an n-bit value
(defmacro clz (n x) `(- ,n (integer-length (ldb (byte ,n 0) ,x))))

;; count trailing zeros of an n-bit value (n when zero)
(defmacro ctz (n x)
  (let ((v (gensym "V")))
    `(let ((,v (ldb (byte ,n 0) ,x)))
       (if (= ,v 0) ,n (1- (integer-length (logand ,v (- ,v))))))))

;; population count of an n-bit value
(defmacro popcnt (n x) `(logcount (ldb (byte ,n 0) ,x)))

;; a mask of n ones at bit pos, no step wider than the mask (ctil computes 1023 bits at most)
(defmacro ones (n &optional (pos 0)) `(ash (lognot (ash -1 ,n)) ,pos))

;; carry out of an n-bit addition a + b + cin
(defmacro carry-out (n a b &optional (cin 0))
  `(ldb (byte 1 ,n) (+ (ldb (byte ,n 0) ,a) (ldb (byte ,n 0) ,b) ,cin)))

;; signed overflow of an n-bit addition a + b + cin
(defmacro add-overflow (n a b &optional (cin 0))
  `(b2i (/= (+ (sext ,n ,a) (sext ,n ,b) ,cin)
            (sext ,n (+ ,a ,b ,cin)))))

;; saturate integer x into [lo, hi]
(defmacro saturate (lo hi x)
  (let ((v (gensym "V")))
    `(let ((,v ,x)) (cond ((< ,v ,lo) ,lo) ((> ,v ,hi) ,hi) (t ,v)))))

;;; ---- arithmetic helpers every ISA shares (docs/norm.md, topic 7) ------------------
;;; Moved here from the ISAs that had them under their own names; a
;;; signedness argument is the keyword :unsigned (default) or :signed.

;; the borrow out of an n-bit subtraction a - b - bin (x86's CF of SUB, the
;; complement of PowerPC's CA of subf): the complement of the carry of
;; a + ~b + (1 - bin)
(defmacro borrow-out (n a b &optional (bin 0))
  `(logxor 1 (carry-out ,n ,a (lognot ,b) (- 1 ,bin))))

;; signed overflow of an n-bit subtraction a - b - bin
(defmacro sub-overflow (n a b &optional (bin 0))
  `(add-overflow ,n ,a (lognot ,b) (- 1 ,bin)))

;; 1 when the low n bits of x have an even number of ones (x86's PF, n = 8)
(defmacro even-parity (n x)
  `(logxor 1 (logand 1 (popcnt ,n ,x))))

;; the integer x clamped to the signed / unsigned w-bit range
(defmacro sats (w x) `(saturate ,(- (ash 1 (1- w))) ,(1- (ash 1 (1- w))) ,x))
(defmacro satu (w x) `(saturate 0 ,(1- (ash 1 w)) ,x))

;; 1 when that clamp changes x (a saturation flag: VSCR.SAT, the GTE's)
(defmacro sats-p (w x)
  (let ((v (gensym "V")))
    `(let ((,v ,x)) (b2i (or (< ,v ,(- (ash 1 (1- w)))) (> ,v ,(1- (ash 1 (1- w)))))))))
(defmacro satu-p (w x)
  (let ((v (gensym "V")))
    `(let ((,v ,x)) (b2i (or (< ,v 0) (> ,v ,(1- (ash 1 w))))))))

;; the w-bit value a read signed or unsigned
(defmacro as-int (w a sign)
  (ecase sign (:unsigned `(wrap ,w ,a)) (:signed `(sext ,w ,a))))

;; floor((a + b + 1) / 2) of w-bit a and b, read SIGN (an integer)
(defmacro avgr (w a b &optional (sign :unsigned))
  `(ash (+ (as-int ,w ,a ,sign) (as-int ,w ,b ,sign) 1) -1))

;; |a - b| of w-bit a and b, read SIGN (an integer)
(defmacro absdiff (w a b &optional (sign :unsigned))
  `(abs (- (as-int ,w ,a ,sign) (as-int ,w ,b ,sign))))

;; the number of leading bits of the n-bit x equal to its sign bit, the sign
;; bit excluded (AArch64's CLS; MIPS MMI's PLZCW)
(defmacro cls (n x)
  (let ((v (gensym "V")))
    `(let ((,v (ldb (byte ,n 0) ,x)))
       (1- (clz ,n (if (logbitp ,(1- n) ,v) (logxor ,v ,(ones n)) ,v))))))

;; the n-bit x with its bits reversed
(defmacro bitrev (n x)
  (let ((v (gensym "V")))
    `(let ((,v ,x))
       (logior ,@(loop for i below n collect `(ash (ldb (byte 1 ,i) ,v) ,(- n 1 i)))))))

;; the high n bits of the 2n-bit product of n-bit a and b, as an n-bit
;; pattern; SIGN :unsigned, :signed, or :signed-unsigned (a signed, b unsigned)
(defmacro mulh (n a b &optional (sign :unsigned))
  (multiple-value-bind (sa sb)
      (ecase sign (:unsigned (values :unsigned :unsigned)) (:signed (values :signed :signed))
                  (:signed-unsigned (values :signed :unsigned)))
    `(ldb (byte ,n ,n) (* (as-int ,n ,a ,sa) (as-int ,n ,b ,sb)))))

;; the three-input logic function of the n-bit a, b and c whose truth table
;; is TABLE: bit i of the result is bit (4 a_i + 2 b_i + c_i) of TABLE
;; (NVIDIA's LOP3 and PLOP3, [SCARLETNX] lut3.sail; x86's VPTERNLOG reads its
;; table the same way). A constant TABLE is folded when the form expands:
;; the result is a plain expression of LOGAND, LOGIOR, LOGXOR and the n-bit
;; complement (LUT3-EXPRESSION), so that a cover sees the logic operation
;; and no table (step 9's H7, the Switch 2 plan). A run-time TABLE gives the
;; sum of its minterms. A constant outside 0-255 is refused by name.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun lut3-not (n x)
    (cond ((eql x 0) (ones n))
          ((eql x (ones n)) 0)
          ((and (consp x) (eq (car x) 'wrap) (eql (second x) n) (consp (third x)) (eq (car (third x)) 'lognot))
           (second (third x)))
          (t `(wrap ,n (lognot ,x)))))

  (defun lut3-size (x) (if (atom x) 0 (+ 1 (reduce #'+ (mapcar #'lut3-size (cdr x))))))

  (defun lut3-two (n tt y z)
    "the expression of the two-input function of Y and Z whose table TT has bit (2 y + z)"
    (ecase tt
      (0 0) (15 (ones n)) (12 y) (10 z) (3 (lut3-not n y)) (5 (lut3-not n z))
      (8 `(logand ,y ,z)) (14 `(logior ,y ,z)) (6 `(logxor ,y ,z))
      (7 (lut3-not n `(logand ,y ,z))) (1 (lut3-not n `(logior ,y ,z))) (9 (lut3-not n `(logxor ,y ,z)))
      (2 `(logand ,(lut3-not n y) ,z)) (4 `(logand ,y ,(lut3-not n z)))
      (11 `(logior ,(lut3-not n y) ,z)) (13 `(logior ,y ,(lut3-not n z)))))

  (defun lut3-split (n table x y z place)
    "TABLE split on X (the variable whose bit PLACE of the index is): the two halves over Y and Z joined"
    (let ((t0 0) (t1 0))
      (dotimes (k 4)
        (let* ((hi (ash (logand k 2) -1)) (lo (logand k 1))
               ;; the index of (x, y, z) in the order a, b, c: x's bit at PLACE, y and z in the others
               (i0 (ecase place (2 (+ (* 2 hi) lo)) (1 (+ (* 4 hi) lo)) (0 (+ (* 4 hi) (* 2 lo))))))
          (setf t0 (logior t0 (ash (ldb (byte 1 i0) table) k))
                t1 (logior t1 (ash (ldb (byte 1 (+ i0 (ash 1 place))) table) k)))))
      (let ((f0 (lut3-two n t0 y z)) (f1 (lut3-two n t1 y z)))
        (cond ((= t0 t1) f0)
              ((= t0 0) (if (= t1 15) x `(logand ,x ,f1)))
              ((= t1 0) (if (= t0 15) (lut3-not n x) `(logand ,(lut3-not n x) ,f0)))
              ((= t1 15) `(logior ,x ,f0))
              ((= t0 15) `(logior ,(lut3-not n x) ,f1))
              ((= t1 (logxor t0 15)) `(logxor ,x ,f0))
              (t `(logior (logand ,x ,f1) (logand ,(lut3-not n x) ,f0)))))))

  (defun lut3-expression (n table a b c)
    "the plain logic expression of A, B and C (n bits) whose truth table is the constant TABLE: the smallest of
     its splits on A, on B and on C"
    (unless (and (integerp table) (<= 0 table 255))
      (error "LUT3's table ~S is not an 8-bit constant" table))
    (let ((best nil))
      (dolist (e (list (lut3-split n table a b c 2) (lut3-split n table b a c 1) (lut3-split n table c a b 0)) best)
        (when (or (null best) (< (lut3-size e) (lut3-size best))) (setq best e))))))

(defmacro lut3 (n table a b c)
  (let ((va (gensym "A")) (vb (gensym "B")) (vc (gensym "C")))
    (if (integerp table)
        `(let ((,va ,a) (,vb ,b) (,vc ,c))
           (declare (ignorable ,va ,vb ,vc))
           ,(lut3-expression n table va vb vc))
        (let ((tb (gensym "T")))
          `(let ((,tb ,table) (,va ,a) (,vb ,b) (,vc ,c))
             (logior ,@(loop for i below 8
                             collect `(if (= (bit-at ,tb ,i) 1)
                                          (logand ,(if (logbitp 2 i) va (lut3-not n va))
                                                  ,(if (logbitp 1 i) vb (lut3-not n vb))
                                                  ,(if (logbitp 0 i) vc (lut3-not n vc)))
                                          0))))))))

(defmacro lut3-bits (n table a b c)
  "Branchless 8-minterm LUT3 of N-bit operands so arbitrary symbolic TABLE solves in one plan."
  (let ((tb (gensym "T")) (va (gensym "A")) (vb (gensym "B")) (vc (gensym "C"))
        (na (gensym "NA")) (nb (gensym "NB")) (nc (gensym "NC")))
    (flet ((minterm (i)
             (let ((bit `(logand ,(if (= i 0) tb `(ash ,tb ,(- i))) 1)))
               `(logand ,(if (= n 1) bit `(wrap ,n (- 0 ,bit)))
                        (logand (logand ,(if (logbitp 2 i) va na)
                                        ,(if (logbitp 1 i) vb nb))
                                ,(if (logbitp 0 i) vc nc))))))
      (if (integerp table)
          `(let ((,va ,a) (,vb ,b) (,vc ,c))
             (declare (ignorable ,va ,vb ,vc))
             ,(lut3-expression n table va vb vc))
          `(let* ((,tb ,table) (,va ,a) (,vb ,b) (,vc ,c)
                  (,na ,(if (= n 1) `(- 1 ,va) `(wrap ,n (lognot ,va))))
                  (,nb ,(if (= n 1) `(- 1 ,vb) `(wrap ,n (lognot ,vb))))
                  (,nc ,(if (= n 1) `(- 1 ,vc) `(wrap ,n (lognot ,vc)))))
             (logior (logior (logior ,(minterm 0) ,(minterm 1))
                             (logior ,(minterm 2) ,(minterm 3)))
                     (logior (logior ,(minterm 4) ,(minterm 5))
                             (logior ,(minterm 6) ,(minterm 7)))))))))

;;; ---- expression tree helpers -----------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun tree-unfolds-past-p (e limit)
    "does E unfold to more than LIMIT conses? Counted once per shared cons (an EQ table), capped at LIMIT + 1"
    (let ((memo (make-hash-table :test 'eq)))
      (labels ((size (x)
                 (if (atom x)
                     0
                     (multiple-value-bind (n found) (gethash x memo)
                       (if found
                           n
                           (setf (gethash x memo) (min (+ limit 1) (+ 1 (size (car x)) (size (cdr x))))))))))
        (> (size e) limit))))

  (defun mentions-name-p (x name)
    "does X mention a symbol named NAME (any package), outside a quote?"
    (cond ((symbolp x) (string= (symbol-name x) name))
          ((consp x) (and (not (eq (car x) 'quote)) (some (lambda (y) (mentions-name-p y name)) x)))
          (t nil)))

  (defun bool-expr-p (expr)
    "true when EXPR yields a Lisp boolean (or NIL) rather than an integer value"
    (cond ((or (null expr) (eq expr t)) t)
          ((atom expr) nil)
          ((member (car expr) '(= /= < > <= >= and or not null logbitp logtest
                                zerop plusp minusp oddp evenp eql eq equal
                                when unless))
           t)
          ((eq (car expr) 'if)
           (or (< (length expr) 4)
               (bool-expr-p (third expr))
               (bool-expr-p (fourth expr))))
          ((eq (car expr) 'cond)
           (or (null (cdr expr))
               (not (eq (car (car (last (cdr expr)))) t))
               (some (lambda (c) (bool-expr-p (car (last c)))) (cdr expr))))
          (t nil))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun alpha-equal (a b &optional (pairs (list nil)))
    "are A and B the same expression up to the names of their uninterned
     symbols, one for one?"
    (cond ((and (symbolp a) (symbolp b) a b (null (symbol-package a)) (null (symbol-package b)))
           (let ((ab (assoc a (car pairs))) (ba (rassoc b (car pairs))))
             (cond (ab (eq (cdr ab) b))
                   (ba nil)
                   (t (push (cons a b) (car pairs)) t))))
          ((and (consp a) (consp b))
           (and (alpha-equal (car a) (car b) pairs) (alpha-equal (cdr a) (cdr b) pairs)))
          (t (equal a b))))

  (defun cond-as-if (x)
    "X with each COND a chain of IFs. A clause that is its test alone gives what the test gives; one of several forms is
     no value: what the others do would be lost"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          ((eq (car x) 'cond)
           (let ((clauses (cdr x)))
             (if (null clauses) 0
                 (let* ((c (first clauses)) (v (if (rest c) (second c) (first c))))
                   (when (cddr c) (error "a COND's clause of more than one form is no value: ~S" c))
                   (if (eq (first c) t)
                       (cond-as-if v)
                       (let ((then (cond-as-if v)) (else (cond-as-if (cons 'cond (rest clauses)))))
                         (if (equal then else) then `(if ,(cond-as-if (first c)) ,then ,else))))))))
          (t (cons (cond-as-if (car x)) (mapcar #'cond-as-if (cdr x))))))

  (defun let-inline (x)
    "X with each LET and LET* of it replaced by its body, the bound values
     substituted in (side-effect-free expressions; leading DECLAREs skipped),
     preserving DAG sharing"
    (let ((memo (make-hash-table :test 'eq)))
      (labels ((walk (e env)
                 (cond ((atom e) (if env (let ((p (assoc e env))) (if p (cdr p) e)) e))
                       ((eq (car e) 'quote) e)
                       ((and (null env) (nth-value 1 (gethash e memo))) (gethash e memo))
                       (t (let ((res
                                  (if (and (member (car e) '(let let*)) (listp (second e))
                                           (let ((forms (remove-if (lambda (f) (and (consp f) (eq (car f) 'declare))) (cddr e))))
                                             (= (length forms) 1)))
                                      (let ((body (first (remove-if (lambda (f) (and (consp f) (eq (car f) 'declare))) (cddr e))))
                                            (e2 env) (star (eq (car e) 'let*)))
                                        (dolist (b (second e))
                                          (let ((name (if (consp b) (first b) b))
                                                (val (if (consp b) (walk (second b) (if star e2 env)) nil)))
                                            (push (cons name val) e2)))
                                        (walk body e2))
                                      (let ((a (walk (car e) env)) (d (mapcar (lambda (y) (walk y env)) (cdr e))))
                                        (if (and (eq a (car e)) (every #'eq d (cdr e))) e (cons a d))))))
                            (when (null env) (setf (gethash e memo) res))
                            res)))))
        (walk x nil))))

  (defun plan-node-id (plan eq-ids struct-ids counter)
    "Canonical integer ID for PLAN in EQ-IDS/STRUCT-IDS (O(1) amortized; COUNTER is (count))."
    (labels ((pid (p)
               (cond ((atom p) p)
                     ((gethash p eq-ids))
                     (t (let ((sk (cond ((member (car p) '(:leaf :call)) p)
                                        ((eq (car p) :static) (list :static (second p) (pid (third p)) (pid (fourth p))))
                                        (t (list* (second p) (third p) (fourth p) (mapcar #'pid (cddddr p)))))))
                          (setf (gethash p eq-ids)
                                (or (gethash sk struct-ids) (setf (gethash sk struct-ids) (incf (car counter))))))))))
      (pid plan)))

  (defun vmap-param-order (params body)
    "PARAMS ordered by their first appearance in BODY (unused params last), walking a DAG once."
    (let ((seen nil) (visited (make-hash-table :test 'eq)))
      (labels ((walk (x)
                 (cond ((member x params) (pushnew x seen))
                       ((and (consp x) (not (eq (car x) 'quote)) (not (gethash x visited)))
                        (setf (gethash x visited) t) (mapc #'walk x)))))
        (walk body))
      (let ((used (nreverse seen)))
        (append used (remove-if (lambda (p) (member p used)) params)))))

  (defun sublis-shared (alist tree &optional (memo (make-hash-table :test 'eq)))
    "SUBLIS's answer (EQL keys), its forms shared: a form met again is not walked again, and a form in which
     nothing changes is TREE's own, so that a DAG stays one"
    (let ((p (assoc tree alist)))
      (cond (p (cdr p))
            ((atom tree) tree)
            (t (multiple-value-bind (hit found) (gethash tree memo)
                 (if found hit
                     (setf (gethash tree memo)
                           (let ((a (sublis-shared alist (car tree) memo)) (d (sublis-shared alist (cdr tree) memo)))
                             (if (and (eq a (car tree)) (eq d (cdr tree))) tree (cons a d))))))))))

  (defun simplify-bit-slice (expr width-fn)
    "exact bit-slice simplification of EXPR for split wide/:join register halves: strips bits shifted at or
     above W under (wrap W ...), distributes right shifts (ash ... -N) across bitwise ops and cancels matching
     left shifts, and drops subterms whose unsigned width (WIDTH-FN) is at most N"
    (labels ((combine (op args)
               (let ((xs (if (member op '(logior logxor)) (remove 0 args) args)))
                 (cond ((and (eq op 'logand) (member 0 args)) 0)
                       ((null xs) 0)
                       ((null (cdr xs)) (car xs))
                       (t (cons op xs)))))
             (strip-low (x w)
               (cond ((atom x) x)
                     ((and (eq (car x) 'ash) (= (length x) 3) (integerp (third x)) (>= (third x) w)) 0)
                     ((and (eq (car x) 'wrap) (= (length x) 3) (integerp (second x)) (>= (second x) w))
                      (strip-low (third x) w))
                     ((member (car x) '(logior logxor logand))
                      (combine (car x) (mapcar (lambda (y) (strip-low y w)) (cdr x))))
                     ((and (eq (car x) 'lognot) (= (length x) 2))
                      (list 'lognot (strip-low (second x) w)))
                     (t x)))
             (shift-right (x n)
               (cond ((integerp x) (ash x (- n)))
                     ((atom x) (let ((uw (funcall width-fn x))) (if (and uw (<= uw n)) 0 (list 'ash x (- n)))))
                     ((and (eq (car x) 'ash) (= (length x) 3) (integerp (third x)) (>= (third x) 0))
                      (let ((d (- (third x) n)))
                        (cond ((= d 0) (second x))
                              ((> d 0) (list 'ash (second x) d))
                              (t (shift-right (second x) (- d))))))
                     ((member (car x) '(logior logxor logand))
                      (combine (car x) (mapcar (lambda (y) (shift-right y n)) (cdr x))))
                     ((and (eq (car x) 'lognot) (= (length x) 2))
                      (list 'lognot (shift-right (second x) n)))
                     ((and (eq (car x) 'wrap) (= (length x) 3) (integerp (second x)))
                      (if (<= (second x) n) 0 (list 'wrap (- (second x) n) (shift-right (third x) n))))
                     (t (let ((uw (funcall width-fn x))) (if (and uw (<= uw n)) 0 (list 'ash x (- n))))))))
      (cond ((and (consp expr) (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr)) (> (second expr) 0))
             (let* ((w (second expr)) (a (third expr))
                    (inner (if (and (consp a) (eq (car a) 'ash) (= (length a) 3) (integerp (third a)) (< (third a) 0))
                               (shift-right (second a) (- (third a)))
                               a))
                    (r (strip-low inner w)))
               (if (eq r a) expr (list 'wrap w r))))
            ((and (consp expr) (eq (car expr) 'ash) (= (length expr) 3) (integerp (third expr)) (< (third expr) 0))
             (shift-right (second expr) (- (third expr))))
            (t expr))))

  (defun mentions-form-p (x form)
    "does X hold FORM (EQUAL)?"
    (or (equal x form)
        (and (consp x) (not (eq (car x) 'quote))
             (some (lambda (y) (mentions-form-p y form)) (if (symbolp (car x)) (cdr x) x)))))

  (defun guest-proof-guard-implied-p (g guards)
    "is static guard G present in GUARDS, or equivalent via (not (= a b)) <-> (/= a b)?"
    (or (member g guards :test #'equal)
        (and (consp g) (eq (car g) 'not) (= (length g) 2)
             (consp (second g)) (eq (car (second g)) '=) (= (length (second g)) 3)
             (member `(/= ,(second (second g)) ,(third (second g))) guards :test #'equal))))

  (defun equal-lists-walk ()
    "a function of a list, or of anything -> (number . it with its equal lists one list each): what has the same number is the
     same tree, conses and vectors element by element, strings by their characters, the rest EQL. Each list is walked once,
     however often it is shared: a plan is a graph, and as a tree it may be a million times its size. A list's rest is
     walked in the same call: a call for each cons went past the evaluator's 16384 frames on a long plan"
    (let ((atoms (make-hash-table :test 'equal)) (pairs (make-hash-table :test 'equal)) (seen (make-hash-table :test 'eq)) (n 0))
      (labels ((leaf (y) (cons (or (gethash y atoms) (setf (gethash y atoms) (incf n))) y))
               (walk (y)
                 (let ((spine nil) (end nil))
                   (loop while (and (consp y) (not (gethash y seen))) do (push y spine) (setq y (cdr y)))
                   (setq end (cond ((consp y) (gethash y seen))
                                   ((and (vectorp y) (not (stringp y)))
                                    (or (gethash y seen)
                                        (setf (gethash y seen) (cons (car (walk (list :vector (length y) (coerce y 'list)))) y))))
                                   (t (leaf y))))
                   (dolist (c spine end)
                     (let* ((a (walk (car c))) (key (cons (car a) (car end))))
                       (setq end (or (gethash key pairs) (setf (gethash key pairs) (cons (incf n) (cons (cdr a) (cdr end))))))
                       (setf (gethash c seen) end))))))
        #'walk)))

  (defun same-plans-p (a b)
    "A and B the same tree (EQUAL-LISTS-WALK)"
    (let ((walk (equal-lists-walk))) (eql (car (funcall walk a)) (car (funcall walk b)))))

  (defun search-cache-text (plans)
    "PLANS serialized with explicit packages and read-back circularity"
    (let ((*package* (find-package :keyword)) (*print-pretty* nil) (*print-circle* t) (*print-readably* t))
      (prin1-to-string plans)))

  (defun search-cache-plans (text)
    (let ((*package* (find-package :keyword))) (read-from-string text)))

  (defvar *keyed-plans-kept* 0 "how many names KEYED-PLANS took from the search cache")
  (defvar *keyed-plans-searched* nil "the names KEYED-PLANS searched, the last first")

  ;; here, before what keeps the plans, and not in worker.lisp, which core loads after this file
  (defmacro with-run-errors (&body body)
    "BODY's first value. An error in it ends the run, also in an item of a WORKER-MAP with FAILED, which would
     have the item failed: for work that says nothing of the item, as keeping its result in a cache"
    (let ((was (gensym "WAS")) (r (gensym "R")))
      `(let* ((,was #+ctil (%worker-run-errors t) #-ctil nil)
              (,r (progn ,@body)))
         (declare (ignorable ,was))
         #+ctil (%worker-run-errors ,was)
         ,r)))

  ;; One commit's searches have one name on every machine (ctil's %INPUT-DIGEST), so an entry may come from another
  ;; build of ctil: another compiler's, another system's. Each entry ends with a line for each build that found it,
  ;; "; <digest of the binary> <system> <processor>" (%CTIL-BUILD), and the seconds of its search. An entry
  ;; with no line of this build's is another's word: one in *SEARCH-DOUBT* of those, by its name, is searched again, once
  ;; by each build, but for a search of more than *SEARCH-DOUBT-MOST* seconds, which is believed, and that said
  (defvar *search-doubt* 20 "of how many entries that another build of ctil found, one is searched again")
  (defvar *search-doubt-most* 120 "the seconds that the search of an entry may have taken to be done again")
  (defvar *keep-clock* 0 "when this process began the search whose result KEEP-PLANS gets next")

  (defun search-seconds (from) (round (- (get-internal-real-time) from) internal-time-units-per-second))

  (defun search-entry-seconds (text)
    "the seconds that the search of the entry TEXT took, as the build that found it wrote; 0 when it did not"
    (let* ((at (search (format nil "~%; ") text)) (end (and at (position #\Newline text :start (1+ at))))
           (n (and end (string= (subseq text (- end 2) end) " s") (- end 2)))
           (from (and n (1+ (position #\Space text :end n :from-end t)))))
      (if (and from (< from n) (every #'digit-char-p (subseq text from n))) (parse-integer text :start from :end n) 0)))

  (defun search-entry-foreign-p (text)
    "whether this build of ctil neither found nor checked the entry TEXT"
    (not (search (format nil "~%; ~A" #+ctil (subseq (%ctil-build) 0 16) #-ctil "") text)))

  (defun search-entry-doubt-p (file text)
    "whether FILE's entry TEXT is one to search again"
    (let ((at (1+ (or (position #\/ file :from-end t) -1))) (took (search-entry-seconds text)))
      (and (search-entry-foreign-p text)
           (= (mod (parse-integer file :start at :end (+ at 8) :radix 16) *search-doubt*) 0)
           (or (<= took *search-doubt-most*)
               (progn #+ctil (%say (format nil "~A: another build's, believed: its search took ~D s, and one of more than ~D s is not done again"
                                           file took *search-doubt-most*))
                      nil)))))

  (defun search-entry-keep (what file text took)
    "TEXT, WHAT's entry, in FILE with this build's line, its search of TOOK seconds; the value it reads back as"
    (declare (ignorable file took))
    #+ctil (%cache-write file (format nil "~A~A; ~A ~D s~%" text (if (search (format nil "~%; ") text) "" #\Newline) (%ctil-build) took))
    #+ctil (when (search (format nil "~%; ") text) (%say (format nil "~A: another build's plans, searched again: the same" what)))
    (search-cache-plans text))

  (defun search-entry-check (what file text new took)
    "NEW, this build's own search, held to what FILE's entry TEXT holds: another is an error that names both"
    (unless (same-plans-p (search-cache-plans text) new)
      (error "~A: ~A holds other plans than this ctil (~A) finds; it was written by~A: remove it, and find what its name does not say"
             what file #+ctil (%ctil-build) #-ctil "" (substitute #\Space #\Newline (subseq text (search (format nil "~%; ") text)))))
    (search-entry-keep what file text took))

  (defun search-entry-new (what file value took)
    "VALUE, the result WHAT names, kept in FILE: refused when its printed form does not read back the same"
    (let ((text (search-cache-text value)))
      (unless (same-plans-p (search-cache-plans text) value)
        (error "the ~A do not read back as they print: the search cache cannot keep them" what))
      (search-entry-keep what file text took)
      value))

  (defun kept-search (what file search &key (doubt #'search-entry-doubt-p))
    "SEARCH's result, from FILE of the search cache when it has it (nil: nothing is kept), kept there when not.
     DOUBT, of the file and its text: whether to search all the same and hold the entry to it"
    (let ((text (and file (%cache-read file))) (t0 (get-internal-real-time)))
      (cond ((not file) (funcall search))
            ((not text) (let ((new (funcall search))) (search-entry-new (format nil "~A plans" what) file new (search-seconds t0))))
            ((funcall doubt file text) (let ((new (funcall search))) (search-entry-check what file text new (search-seconds t0))))
            (t (search-cache-plans text)))))

  (defvar *plan-files* nil "while KEYED-PLANS searches: ((name . file) ...), each name's file of the search cache")

  (defun plans-kept (name)
    "NAME's (plans . refusals) that its file of *PLAN-FILES* holds, or nil: another search found it meanwhile"
    (let ((file (cdr (assoc name *plan-files*))))
      (with-run-errors (let ((s (and file (%cache-read file)))) (and s (search-cache-plans s))))))

  (defun keep-plans (name entry &optional (file (cdr (assoc name *plan-files*))))
    "ENTRY, NAME's (plans . refusals), kept in its FILE of the search cache when it has one. A search calls it as it
     finds each name's, so that one that is stopped has kept what it found, and another that runs at the same time finds
     it. In its worker an error here ends the run (WITH-RUN-ERRORS): as the item's it would be a refusal, kept in place
     of the plans"
    (when file (with-run-errors (search-entry-new (format nil "plans of ~S" name) file entry (search-seconds *keep-clock*))))
    (setq *keep-clock* (get-internal-real-time))
    entry)

  (defun keyed-plans (names file-of search)
    "(plans . refusals) of NAMES, their entries (name ...) in NAMES's order: a name's from its file of the
     build's search cache (FILE-OF a name, nil when the build keeps none) when it is there and in no doubt
     (SEARCH-ENTRY-DOUBT-P), the others' from SEARCH (of those names -> (plans . refusals)), then kept in their files
     (those that SEARCH has not kept itself: KEEP-PLANS)"
    (let* ((files (mapcar file-of names))
           (texts (with-run-errors (loop for f in files collect (and f (%cache-read f)))))
           (doubts (loop for f in files for text in texts collect (and text (search-entry-doubt-p f text))))
           (todo (loop for n in names for text in texts for d in doubts when (or d (not text)) collect n))
           (new (if todo
                    (let ((*keep-clock* (get-internal-real-time))
                          (*plan-files* (loop for n in names for f in files for text in texts
                                              when (and f (not text)) collect (cons n f))))
                      (funcall search todo))
                    (cons nil nil)))
           (each (loop for n in names for f in files for text in texts for d in doubts
                       collect (if (and text (not d))
                                   (search-cache-plans text)
                                   (let* ((mine (lambda (e) (eq (first e) n)))
                                          (r (cons (remove-if-not mine (car new)) (remove-if-not mine (cdr new)))))
                                     (cond (d (with-run-errors (search-entry-check n f text r (search-entry-seconds text))))
                                           ((and f (%cache-read f)) r)
                                           (t (keep-plans n r f))))))))
      (incf *keyed-plans-kept* (- (length names) (length todo)))
      (setq *keyed-plans-searched* (append (reverse todo) *keyed-plans-searched*))
      (cons (loop for r in each append (car r)) (loop for r in each append (cdr r)))))

  ;; A plan set (cmake/planset.cmake; --set plan-set=DIR, --set plan-set-out=DIR writes one): what another machine's searches
  ;; found, a file of (plans . refusals) for each search. Who takes one proves it. What a set gives may not be the
  ;; cheapest here, so it is kept apart from a search's own, under a name with the set's words for that instruction
  ;; (PLAN-SET-ENTRY): the same plan in the next set is not proved again, and a plan that was searched is the search's,
  ;; whichever build did it
  (defun plan-set-file (dir what)
    "the file of the search WHAT in DIR: WHAT in small letters and digits, a hyphen for what is between"
    (let ((out nil))
      (loop for c across (string-downcase what)
            do (cond ((find c "abcdefghijklmnopqrstuvwxyz0123456789") (push c out))
                     ((and out (char/= (car out) #\-)) (push #\- out))))
      (format nil "~A/~A.lisp" dir (string-right-trim "-" (coerce (nreverse out) 'string)))))

  (defun plan-set-read (what)
    "the plan set's (plans . refusals) of the search WHAT, or nil: read as data, nothing in it is evaluated"
    (let* ((dir (%setting "plan-set")) (text (and dir (string/= dir "") (%cache-read (plan-set-file dir what)))))
      (and text (let ((*read-eval* nil)) (search-cache-plans text)))))

  (defun plan-set-write (what plans)
    "PLANS of the search WHAT as its file in the folder that --set plan-set-out names; nothing without one"
    (let ((out (%setting "plan-set-out")))
      (when (and out (string/= out "")) (%cache-write (plan-set-file out what) (search-cache-text plans)))))

  (defun plan-set-search (what from)
    "the name that the search WHAT is kept under when it is taken FROM a set, or from an instruction's entry in one; WHAT from none"
    (if from (format nil "~A, from ~A" what (if (stringp from) from (search-cache-text from))) what))

  (defun equal-lists-once (x)
    "X with its equal lists one list each, so that it prints with the same #n= labels however it was made: which of them
     a search shares follows from what its worker did before"
    (cdr (funcall (equal-lists-walk) x)))

  (defun plan-set-entry (set name)
    "(plans . refusals) of the instruction NAME alone in SET, as a text that is the same for equal plans; nil when SET does not
     name it"
    (flet ((mine (entries) (loop for e in entries when (eq (first e) name) collect e)))
      (let ((plans (mine (car set))) (notes (mine (cdr set))))
        (and (or plans notes) (search-cache-text (equal-lists-once (cons plans notes)))))))

  (defun plan-set-held (set names check limit)
    "((name . (plans . refusals)) ...) of those of NAMES whose every plan in SET holds here (PLAN-SET-HOLDS): CHECK, of the
     set's (name plan ...), gives CHECKED-PLANS' list. A check that ends in an error, or takes LIMIT seconds, holds nothing"
    (remove nil (worker-map (lambda (e) (plan-set-holds set e (funcall check e)))
                            (loop for n in names for e = (assoc n (car set)) when e collect e)
                            :what "the plan set's proofs" :name #'first :limit limit
                            :failed (lambda (e message) (declare (ignore e message)) nil))))

  (defun search-cache-form-file (name tag)
    "the search cache's file of the search NAME, after what ctil read so far less the forms of other tags than TAG; nil without a cache"
    (let ((dir (%setting "search-cache")))
      (and dir (string/= dir "") (format nil "~A/~A.lisp" dir (%form-digest name tag)))))

  (defun plan-set-plans (what set names limit file-of check search)
    "(plans . refusals) of NAMES for the search WHAT: with a SET those that hold (PLAN-SET-HELD: CHECK, LIMIT), none for a
     name that SET says has none (it runs in the interpreter, which is right whoever says so), and SEARCH's (KEYED-PLANS')
     for the others, which are counted. FILE-OF: a name's file of the search cache, of it and of SET's entry for it, nil
     for a search's own"
    (flet ((searched (names) (keyed-plans names (lambda (n) (funcall file-of n nil)) search)))
      (if (null set)
          (searched names)
          (keyed-plans names (lambda (n) (funcall file-of n (plan-set-entry set n)))
                       (lambda (todo)
                         (let* ((held (plan-set-held set todo check limit))
                                (none (loop for x in (cdr set) when (and (member (first x) todo) (not (assoc (first x) (car set)))) collect x))
                                (left (remove-if (lambda (n) (or (assoc n held) (assoc n none))) todo))
                                (bad (count-if (lambda (n) (assoc n (car set))) left))
                                (new (if left (searched left) (cons nil nil))))
                           #+ctil
                           (%say (format nil "~A: the plan set: plans of ~D instructions proved here, ~D without a plan, ~D kept from before; left to the search: ~D whose plan does not hold here, ~D it does not name"
                                         what (length held) (length none) (- (length names) (length todo)) bad (- (length left) bad)))
                           (cons (append (loop for h in held append (second h)) (car new))
                                 (append none (loop for h in held append (cddr h)) (cdr new))))))))))

;; 128-bit byte-bitgather expression matchers: pure syntax over core bit forms
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun bitgather-flatten-logior (expr)
    "all non-LOGIOR operands of a nested LOGIOR tree"
    (if (and (consp expr) (eq (car expr) 'logior))
        (mapcan #'bitgather-flatten-logior (cdr expr))
        (list expr)))

  (defun bitgather-source (x bit)
    "if X BIT reads bit B (0..7) of LE byte J (0..15) of a 128-bit value SRC, -> (values SRC J B)"
    (cond ((minusp bit) (values nil nil nil))
          ((and (consp x) (eq (car x) 'wrap) (integerp (second x)) (< bit (second x)))
           (bitgather-source (third x) bit))
          ((and (consp x) (eq (car x) 'ash) (integerp (third x)))
           (let ((b (- bit (third x))))
             (and (<= 0 b 127) (or (<= (third x) 0) (>= bit (third x)))
                  (bitgather-source (second x) b))))
          ((and (consp x) (eq (car x) 'lane-le) (integerp (second x)) (integerp (fourth x))
                (>= (fourth x) 0) (< bit (second x)))
           (let ((b (+ bit (* (second x) (fourth x)))))
             (and (< b 128) (bitgather-source (third x) b))))
          ((and (consp x) (eq (car x) 'bit-field) (integerp (third x)) (integerp (fourth x))
                (< bit (fourth x)))
           (let ((b (+ bit (third x))))
             (and (<= 0 b 127) (bitgather-source (second x) b))))
          ((and (consp x) (eq (car x) 'ldb) (consp (second x)) (eq (car (second x)) 'byte)
                (integerp (second (second x))) (integerp (third (second x))) (< bit (second (second x))))
           (let ((b (+ bit (third (second x)))))
             (and (<= 0 b 127) (bitgather-source (third x) b))))
          ((<= 0 bit 127)
           (values x (floor bit 8) (mod bit 8)))
          (t (values nil nil nil))))

  (defun bitgather-term (tm)
    "if TM extracts bit B (0..7) of LE byte J (0..15) of SRC placed at bit POS (0..15),
     -> (values POS SRC J B)"
    (let ((pos 0) (val tm))
      (when (and (consp tm) (eq (car tm) 'ash) (= (length tm) 3) (integerp (third tm)) (<= 0 (third tm) 15))
        (setq pos (third tm) val (second tm)))
      (flet ((lane-bit (x)
               (cond ((and (consp x) (eq (car x) 'bit-at) (= (length x) 3) (integerp (third x)))
                      (values (second x) (third x)))
                     ((and (consp x) (eq (car x) 'bit-field) (= (length x) 4)
                           (integerp (third x)) (eql (fourth x) 1))
                      (values (second x) (third x)))
                     (t (values nil nil)))))
        (multiple-value-bind (inner raw-b) (lane-bit val)
          (if inner
              (multiple-value-bind (s j b) (bitgather-source inner raw-b)
                (if s (values pos s j b) (values nil nil nil nil)))
              (values nil nil nil nil))))))

  (defun bitgather-match (expr)
    "if EXPR gathers the same bit (0..7) of 16 LE bytes (in identity or permuted byte order) of one
     128-bit value SRC into bits 0..15, -> (values SRC BIT BYTES); nil otherwise"
    (when (and (consp expr) (eq (car expr) 'gather-bits) (eql (second expr) 8))
      (return-from bitgather-match (values (third expr) 0 (loop for i below 16 collect i))))
    (when (and (consp expr) (member (car expr) '(logior wrap)))
      (let ((inner (if (and (eq (car expr) 'wrap) (integerp (second expr)) (>= (second expr) 16))
                       (third expr)
                       expr)))
        (when (and (consp inner) (eq (car inner) 'logior))
          (let ((terms (bitgather-flatten-logior inner)))
            (when (= (length terms) 16)
              (let ((src nil) (bit nil) (seen 0) (bytes (make-array 16 :initial-element nil)) (ok t))
                (dolist (tm terms)
                  (multiple-value-bind (pos s j b) (bitgather-term tm)
                    (unless (and pos (not (logbitp pos seen)) (or (null src) (equal s src)) (or (null bit) (= b bit)))
                      (setq ok nil)
                      (return))
                    (setf src s bit b seen (logior seen (ash 1 pos)) (aref bytes pos) j)))
                (when (and ok (= seen #xFFFF))
                  (values src bit (coerce bytes 'list)))))))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; ---- bit-field extraction and merging ----------------------------------------------------

  (defun field-of (x)
    "X as a field (source position size): (bit-field v p s), (bit-at v p), (ldb (byte s p) v), (wrap s v);
     nil when it is none"
    (cond ((atom x) nil)
          ((and (eq (car x) 'bit-field) (= (length x) 4) (integerp (third x)) (integerp (fourth x))
                (>= (third x) 0) (> (fourth x) 0))
           (list (second x) (third x) (fourth x)))
          ((and (eq (car x) 'bit-at) (= (length x) 3) (integerp (third x)) (>= (third x) 0))
           (list (second x) (third x) 1))
          ((and (eq (car x) 'ldb) (= (length x) 3) (consp (second x)) (eq (car (second x)) 'byte)
                (integerp (second (second x))) (integerp (third (second x))) (> (second (second x)) 0)
                (>= (third (second x)) 0))
           (list (third x) (third (second x)) (second (second x))))
          ((and (eq (car x) 'wrap) (= (length x) 3) (integerp (second x)) (> (second x) 0))
           (list (third x) 0 (second x)))
          (t nil)))

  (defun field-low-zeros (x)
    "how many low bits of X are 0 whatever its operands' values (at most 4096)"
    (cond ((integerp x) (if (zerop x) 4096 (1- (integer-length (logand x (- x))))))
          ((atom x) 0)
          ((and (eq (car x) 'ash) (= (length x) 3) (integerp (third x)) (>= (third x) 0))
           (min 4096 (+ (field-low-zeros (second x)) (third x))))
          ((and (member (car x) '(+ - logior logxor)) (cdr x)) (reduce #'min (mapcar #'field-low-zeros (cdr x))))
          ((and (eq (car x) 'logand) (cdr x)) (reduce #'max (mapcar #'field-low-zeros (cdr x))))
          ((and (eq (car x) 'if) (= (length x) 4)) (min (field-low-zeros (third x)) (field-low-zeros (fourth x))))
          (t 0)))

  (defun field-merge (terms)
    "TERMS ((form . shift) ...) with each two fields of one value that lie next to each other there, and are
     moved by the same count, one field -> the terms, and whether two were merged"
    (let ((merged nil))
      (loop
        (let ((hit nil))
          (loop for a in terms until hit
                do (let ((fa (field-of (car a))))
                     (when fa
                       (loop for b in terms until hit
                             do (let ((fb (field-of (car b))))
                                  (when (and fb (not (eq a b)) (equal (first fa) (first fb))
                                             (= (second fb) (+ (second fa) (third fa)))
                                             (= (cdr b) (+ (cdr a) (third fa))))
                                    (setq hit (list a b (cons `(bit-field ,(first fa) ,(second fa) ,(+ (third fa) (third fb)))
                                                              (cdr a))))))))))
          (if hit
              (setq merged t terms (substitute (third hit) (first hit) (remove (second hit) terms :test #'eq) :test #'eq))
              (return (values terms merged)))))))

  ;; ---- pure integer saturation algebra -----------------------------------------------------

  (defun sat-bounds-kind (lo hi)
    "When [LO, HI] is the exact signed or unsigned k-bit integer range (k in {8,16,32,64}),
     return (values signed-p k); else nil."
    (when (and (integerp lo) (integerp hi))
      (cond ((and (zerop lo) (> hi 0) (zerop (logand hi (1+ hi))))
             (let ((k (integer-length hi)))
               (when (member k '(8 16 32 64)) (values nil k))))
            ((and (< lo 0) (= hi (1- (- lo))) (zerop (logand (- lo) (1- (- lo)))))
             (let ((k (1+ (integer-length hi))))
               (when (member k '(8 16 32 64)) (values t k)))))))

  (defun sat-same-mod-p (a b k)
    "True when A and B are equal up to stripping (sext k ...) or (wrap k ...)."
    (labels ((strip (x)
               (cond ((atom x) x)
                     ((and (member (car x) '(sext wrap)) (= (length x) 3) (eql (second x) k))
                      (strip (third x)))
                     (t (cons (car x) (mapcar #'strip (cdr x)))))))
      (or (equal a b) (equal (strip a) (strip b)))))

  (defun sat-spec (expr)
    "Parse a saturating value form (sats/satu k e) or (if (< e lo) lo (if (> e hi) hi e)),
     optionally wrapped in (wrap ww ...) (or with wrap pushed into the if branches).
     Returns (values signed-p k e wrap-w) or nil."
    (let* ((wrap-w (and (consp expr) (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr)) (second expr)))
           (inner (if wrap-w (third expr) expr)))
      ;; Unwrap redundant nested (wrap k ...) matching outer wrap-w
      (when (and wrap-w (consp inner) (eq (car inner) 'wrap) (= (length inner) 3) (eql (second inner) wrap-w))
        (setq inner (third inner)))
      (when (consp inner)
        (cond ((and (member (car inner) '(sats satu)) (= (length inner) 3) (integerp (second inner)))
               (values (eq (car inner) 'sats) (second inner) (third inner) (or wrap-w (second inner))))
              ((and (eq (car inner) 'if) (= (length inner) 4)
                    (consp (second inner)) (eq (car (second inner)) '<) (= (length (second inner)) 3)
                    (integerp (third (second inner)))
                    (consp (fourth inner)) (eq (car (fourth inner)) 'if) (= (length (fourth inner)) 4)
                    (consp (second (fourth inner))) (eq (car (second (fourth inner))) '>)
                    (= (length (second (fourth inner))) 3)
                    (integerp (third (second (fourth inner))))
                    (equal (second (second inner)) (second (second (fourth inner)))))
               (let* ((e (second (second inner)))
                      (lo (third (second inner)))
                      (hi (third (second (fourth inner))))
                      (lo-br (third inner))
                      (hi-br (third (fourth inner)))
                      (el-br (fourth (fourth inner))))
                 (multiple-value-bind (signed-p k) (sat-bounds-kind lo hi)
                   (when (and k
                              (or (eql lo-br lo) (equal lo-br `(wrap ,k ,lo))
                                  (eql lo-br (logand lo (1- (ash 1 k)))))
                              (or (eql hi-br hi) (equal hi-br `(wrap ,k ,hi)))
                              (sat-same-mod-p el-br e k))
                     (values signed-p k e (or wrap-w k))))))))))

  (defun sat-flag-spec (expr)
    "Parse a saturation overflow predicate form: (sats-p/satu-p k e), (= (sats-p/satu-p k e) 1),
     (b2i (= (sats-p/satu-p k e) 1)), (or (< e lo) (> e hi)), or (if (< e lo) (< e lo) (> e hi)),
     optionally wrapped in (wrap ww ...). Returns (values signed-p k e bool-p wrap-w) or nil."
    (let* ((wrap-w (and (consp expr) (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr)) (second expr)))
           (x (if wrap-w (third expr) expr))
           (as-int (and (consp x) (eq (car x) 'b2i) (= (length x) 2))))
      (when as-int (setq x (second x)))
      (when (consp x)
        (cond ((and (member (car x) '(sats-p satu-p)) (= (length x) 3) (integerp (second x)) (not as-int))
               (values (eq (car x) 'sats-p) (second x) (third x) nil wrap-w))
              ((and (eq (car x) '=) (= (length x) 3) (eql (third x) 1)
                    (consp (second x)) (member (car (second x)) '(sats-p satu-p))
                    (= (length (second x)) 3) (integerp (second (second x))))
               (values (eq (car (second x)) 'sats-p) (second (second x)) (third (second x)) (not as-int) wrap-w))
              ((and (or (and (eq (car x) 'or) (= (length x) 3))
                        (and (eq (car x) 'if) (= (length x) 4) (equal (second x) (third x))))
                    (let ((a (second x)) (b (if (eq (car x) 'or) (third x) (fourth x))))
                      (and (consp a) (eq (car a) '<) (= (length a) 3) (integerp (third a))
                           (consp b) (eq (car b) '>) (= (length b) 3) (integerp (third b))
                           (equal (second a) (second b)))))
               (let* ((a (second x)) (b (if (eq (car x) 'or) (third x) (fourth x))))
                 (multiple-value-bind (signed-p k) (sat-bounds-kind (third a) (third b))
                   (when k (values signed-p k (second a) (not as-int) wrap-w)))))))))

  (defun parse-signed-var-shift (body k fits-fn)
    "If BODY is a signed-count k-bit shift (if (< s 0) r-shift l-shift) with
     s = (max -(k+1) (min (sext 8 y8) k)), return (values vx y8 signed-p round-p)."
    (when (and (consp body) (eq (car body) 'if) (= (length body) 4)
               (consp (second body)) (eq (car (second body)) '<) (= (length (second body)) 3)
               (eql (third (second body)) 0))
      (let* ((s (second (second body))) (rb (third body)) (lb (fourth body)))
        (when (and (consp s) (eq (car s) 'max) (= (length s) 3) (eql (second s) (- (1+ k)))
                   (consp (third s)) (eq (car (third s)) 'min) (= (length (third s)) 3)
                   (eql (third (third s)) k)
                   (consp (second (third s))) (eq (car (second (third s))) 'sext)
                   (eql (second (second (third s))) 8)
                   (consp lb) (eq (car lb) 'ash) (= (length lb) 3) (equal (third lb) s)
                   (consp rb) (eq (car rb) 'ash) (= (length rb) 3)
                   (or (equal (third rb) s) (equal (third rb) `(- (- ,s)))))
          (let* ((y8 (third (second (third s))))
                 (lx (second lb))
                 (vx (if (and (consp lx) (eq (car lx) 'sext) (eql (second lx) k)) (third lx) lx))
                 (rval (second rb))
                 (rnd (and (consp rval) (eq (car rval) '+) (= (length rval) 3)
                           (or (equal (third rval) `(ash 1 (- (- ,s) 1)))
                               (equal (third rval) `(ash 1 (- (- (- ,s)) 1))))))
                 (rx (cond (rnd (second rval))
                           ((and (consp rval) (eq (car rval) '+) (= (length rval) 3) (eql (third rval) 0))
                            (second rval))
                           (t rval)))
                 (signed (and (consp rx) (eq (car rx) 'sext) (eql (second rx) k) (equal (third rx) vx))))
            (when (or signed (equal rx vx))
              (let ((nvx (if (funcall fits-fn vx) vx `(wrap ,k ,vx)))
                    (ny8 (if (funcall fits-fn y8) y8 `(wrap 8 ,y8))))
                (values nvx ny8 signed rnd))))))))

  (defun sat-wrap-e (k e)
    "Wrap E to K bits, turning a doubled product (* 2 a b) into (wrap k (ash (wrap k (* a b)) 1))."
    (if (and (consp e) (eq (car e) '*) (= (length e) 4) (eql (second e) 2))
        `(wrap ,k (ash (wrap ,k (* ,(third e) ,(fourth e))) 1))
        `(wrap ,k ,e)))

  (defun sat-single-top-rewrite (expr range-fn)
    "Rewrite signed single-top saturation (xl > -2^(k-1), xh = 2^(k-1)) in EXPR when E contains
     a narrower (sext v ...) (v < k), before widening register extraction discards that bound.
     Leave a standalone top-level saturation flag intact for vector-level saturation-flags-differ.
     Preserves DAG sharing via EQ memoization and leaves unrelated subgraphs untouched."
    (let ((memo (make-hash-table :test 'eq))
          (sext-memo (make-hash-table :test 'eq)))
      (labels ((min-sext (x)
                 (cond ((or (atom x) (eq (car x) 'quote)) nil)
                       (t (multiple-value-bind (hit ok) (gethash x sext-memo)
                            (if ok hit
                                (let ((m (if (and (eq (car x) 'sext) (integerp (second x))) (second x) nil)))
                                  (dolist (z (cdr x))
                                    (let ((zm (min-sext z)))
                                      (when (and zm (or (null m) (< zm m))) (setq m zm))))
                                  (setf (gethash x sext-memo) m)))))))
               (narrow-sext-in-p (x k)
                 (let ((m (min-sext x))) (and m (< m k))))
               (walk (x top-p)
                 (cond ((or (atom x) (eq (car x) 'quote)) x)
                       ((and (not top-p) (nth-value 1 (gethash x memo))) (gethash x memo))
                       (t (let* ((kids (cdr x))
                                 (nkids (mapcar (lambda (z) (walk z nil)) kids))
                                 (same (every #'eq kids nkids))
                                 (y (if same x (cons (car x) nkids)))
                                 (res y))
                            (multiple-value-bind (sp k e ww) (sat-spec y)
                              (when (and sp k (eql ww k) (narrow-sext-in-p e k))
                                (multiple-value-bind (xl xh) (funcall range-fn e)
                                  (let ((top (ash 1 (1- k))) (ones (1- (ash 1 k))) (we (sat-wrap-e k e)))
                                    (when (and xl (> xl (- top)) (= xh top))
                                      (setq res `(wrap ,k (+ ,we (if (= ,we ,top) ,ones 0)))))))))
                            (when (and (eq res y) (not top-p))
                              (multiple-value-bind (sp k e bp ww) (sat-flag-spec y)
                                (when (and sp k (not bp) (narrow-sext-in-p e k))
                                  (multiple-value-bind (xl xh) (funcall range-fn e)
                                    (let ((top (ash 1 (1- k))) (we (sat-wrap-e k e)))
                                      (when (and xl (> xl (- top)) (= xh top))
                                        (let ((f `(b2i (= ,we ,top))))
                                          (setq res (if ww `(wrap ,ww ,f) f)))))))))
                            (unless top-p (setf (gethash x memo) res))
                            res)))))
        (walk expr t))))

  (defun sat-flags-differ-form (w params body args range-fn &optional let-inline-fn)
    "Given a lane map's (W PARAMS BODY ARGS) whose BODY is a saturation flag (SATS-P/SATU-P K X, K <= W),
     return a vector expression nonzero iff any lane saturates, or NIL.
     For signed single-top overflow (xl > -2^(k-1), xh = 2^(k-1)), emit a direct per-lane compare
     against 2^(k-1) instead of XORing saturated and wrapped copies."
    (let ((flag (if (and (consp body) (eq (car body) 'wrap) (eql (second body) w)) (third body) body)))
      (when let-inline-fn (setq flag (funcall let-inline-fn flag)))
      (when (and (consp flag) (eq (car flag) 'b2i) (consp (second flag)) (eq (car (second flag)) '=)
                 (eql (third (second flag)) 1))
        (setq flag (second (second flag))))
      (when (and (consp flag) (member (car flag) '(satu-p sats-p)) (= (length flag) 3) (integerp (second flag))
                 (<= (second flag) w))
        (let* ((signed-p (eq (car flag) 'sats-p))
               (k (second flag)) (x (third flag))
               (lo (if signed-p (- (ash 1 (1- k))) 0))
               (hi (if signed-p (1- (ash 1 (1- k))) (1- (ash 1 k)))))
          (multiple-value-bind (xl xh) (funcall range-fn x)
            (cond ((and xl signed-p (> xl lo) (= xh (1+ hi)))
                   (let ((top (ash 1 (1- k))) (ones (1- (ash 1 w))) (we (sat-wrap-e w x)))
                     `(vmap ,w (lambda ,params (if (= ,we ,top) ,ones 0)) ,@args)))
                  ((and xl (> xl (- lo (ash 1 w))) (< xh (+ hi (ash 1 w))))
                   `(logxor (vmap ,w (lambda ,params (wrap ,w (,(if signed-p 'sats 'satu) ,k ,x))) ,@args)
                            (vmap ,w (lambda ,params (wrap ,w ,x)) ,@args)))))))))

  (defun sat-shift-left-forms (dst-signed k vx src-signed sh w lane-p &optional sh-lt-k)
    "Return (values sat-val ov-test) for saturating left shift of k-bit VX (signed if SRC-SIGNED)
     by non-negative count SH (0 <= SH <= k), saturated to k bits (signed if DST-SIGNED)."
    (let* ((ones (1- (ash 1 k))) (top (ash 1 (1- k))) (hi (1- top))
           (static-sh (and (integerp sh) (<= 0 sh k)))
           (lt-k (or sh-lt-k (and static-sh (< sh k))))
           (shc (if (or lane-p static-sh) sh `(logand ,sh 63)))
           (shl-raw (cond ((and static-sh (= sh k)) 0)
                          ((or lane-p (= k 64)) `(wrap ,k (ash ,vx ,shc)))
                          (t `(logand (wrap 64 (ash ,vx ,shc)) ,ones))))
           (shl (if (or lt-k (and static-sh (= sh k))) shl-raw `(if (< ,sh ,k) ,shl-raw 0)))
           (sext-shl (if (or lane-p (= k 64)) `(sext ,k ,shl) `(sext 64 (wrap 64 (sext ,k ,shl)))))
           (back-raw (cond ((and static-sh (= sh k)) 0)
                           (static-sh
                            (if dst-signed
                                (if (or lane-p (= k 64))
                                    `(wrap ,k (ash ,sext-shl ,(- sh)))
                                    `(logand (wrap 64 (ash ,sext-shl ,(- sh))) ,ones))
                                (if lane-p `(wrap ,k (ash ,shl ,(- sh))) `(ash ,shl ,(- sh)))))
                           (dst-signed
                            (if (or lane-p (= k 64))
                                `(wrap ,k (ash ,sext-shl (- ,shc)))
                                `(logand (wrap 64 (ash ,sext-shl (- ,shc))) ,ones)))
                           (lane-p `(wrap ,k (ash ,shl (- ,shc))))
                           (t `(ash ,shl (- ,shc)))))
           (back (cond ((or lt-k (and static-sh (= sh k))) back-raw)
                       ((and dst-signed lane-p) back-raw)
                       ((and (not dst-signed) lane-p) `(if (> ,sh ,(1- k)) 0 ,back-raw))
                       (t `(if (< ,sh ,k) ,back-raw 0))))
           (ov `(/= ,back ,vx))
           (vx-neg (if lane-p `(> (sext ,k 0) (sext ,k ,vx)) `(/= (bit-at ,vx ,(1- k)) 0))))
      (cond ((and src-signed (not dst-signed))
             (values `(if ,vx-neg 0 (if ,ov ,ones ,shl))
                     `(or ,vx-neg ,ov)))
            (dst-signed
             (values `(if ,ov (if ,vx-neg ,top ,hi) ,shl) ov))
            (t (values `(if ,ov ,ones ,shl) ov)))))

  (defun sat-var-shift-forms (dst-signed k vx y8 src-signed rnd w lane-p)
    "Return (values sat-val flag-expr) for saturating signed-count shift of k-bit VX by signed byte Y8."
    (let* ((ones (1- (ash 1 k)))
           (y (if (and (consp y8) (eq (car y8) 'logand) (= (length y8) 3) (eql (third y8) 255))
                  (second y8) y8))
           (r8 (if lane-p
                   (if (= k 8) `(wrap 8 (- 0 ,y)) `(logand (wrap ,k (- 0 ,y)) 255))
                   `(logand (wrap 64 (- 0 ,y8)) 255)))
           (r8m1 `(logxor ,y8 255))
           (vx-s64 (if (= k 64) `(sext 64 ,vx) `(sext 64 (wrap 64 (sext ,k ,vx)))))
           (mask-k (lambda (e) (if (= k 64) e `(logand ,e ,ones))))
           (r-base (if lane-p
                       (if src-signed
                           `(wrap ,k (ash (sext ,k ,vx) (- ,r8)))
                           `(if (> ,r8 ,(1- k)) 0 (wrap ,k (ash ,vx (- ,r8)))))
                       (if src-signed
                           (funcall mask-k `(wrap 64 (ash ,vx-s64 (- (logand (if (< ,r8 ,k) ,r8 ,(1- k)) 63)))))
                           `(if (< ,r8 ,k) (ash ,vx (- (logand ,r8 63))) 0))))
           (r-expr (if rnd
                       (let ((rb2 (if lane-p
                                      (if src-signed
                                          `(wrap ,k (ash (sext ,k ,vx) (- ,r8m1)))
                                          `(if (> ,r8m1 ,(1- k)) 0 (wrap ,k (ash ,vx (- ,r8m1)))))
                                      (if src-signed
                                          `(wrap 64 (ash ,vx-s64 (- (logand (if (< ,r8m1 ,k) ,r8m1 ,(1- k)) 63))))
                                          `(if (< ,r8m1 ,k) (ash ,vx (- (logand ,r8m1 63))) 0)))))
                         (if lane-p
                             `(wrap ,k (+ ,r-base (logand ,rb2 1)))
                             (funcall mask-k `(wrap 64 (+ ,r-base (logand ,rb2 1))))))
                       r-base)))
      (multiple-value-bind (l-sat ov) (sat-shift-left-forms dst-signed k vx src-signed y8 w lane-p)
        (if lane-p
            (let ((mask `(if (> (sext ,k 0) (sext ,k ,(if (= k 8) y `(wrap ,k (ash ,y ,(- k 8)))))) ,ones 0)))
              (values `(logior (logand ,mask ,r-expr) (logand (logxor ,mask ,ones) ,l-sat))
                      `(logand (logxor ,mask ,ones) (b2i ,ov))))
            (let ((neg `(/= (bit-at ,y8 7) 0)))
              (values `(if ,neg ,r-expr ,l-sat)
                      `(if ,neg 0 (b2i ,ov))))))))

  (defun sat-value-alts (expr w range-fn fits-fn &optional lane-p)
    "Pure arch-neutral alternatives for saturating integer value expressions at width W."
    (multiple-value-bind (signed-p k e wrap-w) (sat-spec expr)
      (when (and k (<= k w))
        (let* ((lo (if signed-p (- (ash 1 (1- k))) 0))
               (hi (if signed-p (1- (ash 1 (1- k))) (1- (ash 1 k))))
               (top (ash 1 (1- k)))
               (ones (1- (ash 1 k)))
               (op (if signed-p 'sats 'satu))
               (out nil))
          (flet ((wrap-out (v) (if (= wrap-w w) `(wrap ,w ,v) `(wrap ,wrap-w ,v))))
            ;; 0. Standard saturate form (matches native k-bit saturating lane tiles directly)
            (when (and lane-p (= wrap-w w) (= k w) (consp expr) (eq (car expr) 'wrap)
                       (consp (third expr)) (member (car (third expr)) '(sats satu)))
              (push `(wrap ,w (saturate ,lo ,hi ,e)) out))
            ;; 1. In-range elimination & single-top overflow & fits-in-w clamp
            (multiple-value-bind (xl xh) (funcall range-fn e)
              (when xl
                (cond ((and (>= xl lo) (<= xh hi))
                       (push (wrap-out e) out))
                      ((and signed-p (> xl lo) (= xh (1+ hi)))
                       (push (cond ((and lane-p (= wrap-w k))
                                    `(wrap ,k (+ (wrap ,k ,e) (if (= (wrap ,k ,e) ,top) ,ones 0))))
                                   ((= wrap-w k)
                                    `(if (= (wrap ,k ,e) ,top) ,hi (wrap ,k ,e)))
                                   (t `(wrap ,wrap-w (if (= (wrap ,k ,e) ,top) ,hi ,e))))
                             out))
                      ((or (< k w) (not lane-p))
                       (cond ((and (>= xl 0) (< xh (ash 1 w)))
                              (if lane-p
                                  (push `(wrap ,w (min ,hi ,e)) out)
                                  (let ((eu `(wrap 64 ,e)))
                                    (push (wrap-out `(if (> ,eu ,hi) ,hi ,eu)) out))))
                             ((and (>= xl (- (ash 1 (1- w)))) (< xh (ash 1 (1- w))))
                              (let ((lw (logand lo (1- (ash 1 w))))
                                    (hw (logand hi (1- (ash 1 w)))))
                                (if lane-p
                                    (let ((ew (if (and (consp e) (eq (car e) 'sext) (eql (second e) w))
                                                  (third e) `(wrap ,w ,e))))
                                      (push `(wrap ,w (max (sext ,w ,lw)
                                                           (sext ,w (wrap ,w (min (sext ,w ,hw)
                                                                                  (sext ,w ,ew))))))
                                            out))
                                    (let ((es (if (and (consp e) (eq (car e) 'sext) (eql (second e) 64))
                                                  e `(sext 64 (wrap 64 ,e)))))
                                      (push (wrap-out `(if (< ,es ,lo) ,(logand lo (1- (ash 1 wrap-w)))
                                                           (if (> ,es ,hi) ,hi (wrap ,wrap-w ,e))))
                                            out))))))))))
            ;; 2. Signed-count variable shift (must precede generic if-distribution)
            (multiple-value-bind (vx y8 src-s rnd) (parse-signed-var-shift e k fits-fn)
              (when (and vx (eq src-s signed-p))
                (multiple-value-bind (sv) (sat-var-shift-forms signed-p k vx y8 src-s rnd w lane-p)
                  (push (if (= wrap-w k) sv `(wrap ,wrap-w ,sv)) out))))
            ;; 3. Distribute saturation over (if c a b)
            (when (and (consp e) (eq (car e) 'if) (= (length e) 4)
                       (not (parse-signed-var-shift e k fits-fn)))
              (push `(if ,(second e) ,(wrap-out `(,op ,k ,(third e))) ,(wrap-out `(,op ,k ,(fourth e)))) out))
            ;; 4. Width-general saturating +, -, mixed-sign + (k == wrap-w)
            (when (and (= wrap-w k) (consp e) (member (car e) '(+ -)) (= (length e) 3))
              (flet ((sext-k (x)
                       (when (and (consp x) (eq (car x) 'sext) (eql (second x) k))
                         (let ((y (third x))) (if (funcall fits-fn y) y `(wrap ,k ,y))))))
                (let* ((a (second e)) (b (third e))
                       (sa (sext-k a)) (sb (sext-k b)))
                (cond
                  ;; unsigned a + b (only where no native 8/16 saturating lane tile)
                  ((and (not signed-p) (or (not lane-p) (>= k 32))
                        (eq (car e) '+) (funcall fits-fn a) (funcall fits-fn b))
                   (push `(wrap ,k (+ ,a (min ,b (logxor ,a ,ones)))) out))
                  ;; unsigned a - b (only where no native 8/16 saturating lane tile)
                  ((and (not signed-p) (or (not lane-p) (>= k 32))
                        (eq (car e) '-) (funcall fits-fn a) (funcall fits-fn b))
                   (push `(wrap ,k (- (max ,a ,b) ,b)) out))
                  ;; mixed signed + unsigned -> signed: sats(sext(z) + x) = satu((z^top) + x) ^ top
                  ((and signed-p (eq (car e) '+) sa (funcall fits-fn b))
                   (push `(logxor (wrap ,k (satu ,k (+ (logxor ,sa ,top) ,b))) ,top) out))
                  ((and signed-p (eq (car e) '+) sb (funcall fits-fn a))
                   (push `(logxor (wrap ,k (satu ,k (+ (logxor ,sb ,top) ,a))) ,top) out))
                  ;; mixed unsigned + signed -> unsigned: satu(z + sext(x))
                  ((and (not signed-p) (eq (car e) '+) (funcall fits-fn a) sb)
                   (let ((neg (if lane-p `(> (sext ,k 0) (sext ,k ,sb)) `(/= (bit-at ,sb ,(1- k)) 0))))
                     (push `(if ,neg
                                (wrap ,k (satu ,k (- ,a (wrap ,k (- 0 ,sb)))))
                                (wrap ,k (satu ,k (+ ,a ,sb))))
                           out)))
                  ((and (not signed-p) (eq (car e) '+) (funcall fits-fn b) sa)
                   (let ((neg (if lane-p `(> (sext ,k 0) (sext ,k ,sa)) `(/= (bit-at ,sa ,(1- k)) 0))))
                     (push `(if ,neg
                                (wrap ,k (satu ,k (- ,b (wrap ,k (- 0 ,sa)))))
                                (wrap ,k (satu ,k (+ ,b ,sa))))
                           out)))
                  ;; signed a + b (k >= 32 or scalar)
                  ((and signed-p (or (not lane-p) (>= k 32)) (eq (car e) '+) sa sb)
                   (let* ((s `(wrap ,k (+ ,sa ,sb)))
                          (ov-val `(logand (logxor ,sa ,s) (logxor ,sb ,s)))
                          (ov (if lane-p `(> (sext ,k 0) (sext ,k ,ov-val)) `(/= (bit-at ,ov-val ,(1- k)) 0)))
                          (clamp (if lane-p
                                     `(logxor ,top (wrap ,k (ash (sext ,k ,s) ,(- 1 k))))
                                     `(if (/= (bit-at ,s ,(1- k)) 0) ,hi ,top))))
                     (push `(if ,ov ,clamp ,s) out)))
                  ;; signed a - b (k >= 32 or scalar)
                  ((and signed-p (or (not lane-p) (>= k 32)) (eq (car e) '-) sa sb)
                   (let* ((d `(wrap ,k (- ,sa ,sb)))
                          (ov-val `(logand (logxor ,sa ,sb) (logxor ,sa ,d)))
                          (ov (if lane-p `(> (sext ,k 0) (sext ,k ,ov-val)) `(/= (bit-at ,ov-val ,(1- k)) 0)))
                          (clamp (if lane-p
                                     `(logxor ,top (wrap ,k (ash (sext ,k ,d) ,(- 1 k))))
                                     `(if (/= (bit-at ,d ,(1- k)) 0) ,hi ,top))))
                     (push `(if ,ov ,clamp ,d) out)))))))
            ;; 5. Saturating left shift (ash v sh), 0 <= sh <= k
            (when (and (= wrap-w k) (consp e) (eq (car e) 'ash) (= (length e) 3))
              (let* ((v (second e)) (sh (third e))
                     (sv (and (consp v) (eq (car v) 'sext) (eql (second v) k)
                              (let ((y (third v))) (if (funcall fits-fn y) y `(wrap ,k ,y)))))
                     (vx (or sv (and (funcall fits-fn v) v))))
                (when vx
                  (multiple-value-bind (slo shi) (funcall range-fn sh)
                    (when (and slo (>= slo 0) (<= shi k))
                      (multiple-value-bind (val) (sat-shift-left-forms signed-p k vx (and sv t) sh w lane-p (< shi k))
                        (push val out)))))))
            (nreverse out))))))

  (defun sat-flag-alts (expr w range-fn fits-fn &optional lane-p)
    "Pure arch-neutral alternatives for saturation overflow flag predicates at width W."
    (let* ((if-ww (and (consp expr) (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr)) (second expr)))
           (if-e (if if-ww (third expr) expr)))
      (when (and (consp if-e) (eq (car if-e) 'if) (= (length if-e) 4)
                 (sat-flag-spec (second if-e)))
        (return-from sat-flag-alts
          (loop for test in (sat-flag-alts (second if-e) w range-fn fits-fn lane-p)
                for r = `(if ,test ,(third if-e) ,(fourth if-e))
                collect (if if-ww `(wrap ,if-ww ,r) r)))))
    (multiple-value-bind (signed-p k e bool-p wrap-w) (sat-flag-spec expr)
      (when (and k (<= k w))
        (let* ((lo (if signed-p (- (ash 1 (1- k))) 0))
               (hi (if signed-p (1- (ash 1 (1- k))) (1- (ash 1 k))))
               (top (ash 1 (1- k)))
               (ones (1- (ash 1 k)))
               (fop (if signed-p 'sats-p 'satu-p))
               (out nil))
          (flet ((emit-test (test)
                   (push (cond (bool-p test)
                               (wrap-w `(wrap ,wrap-w (b2i ,test)))
                               (t `(b2i ,test)))
                         out))
                 (emit-int (v)
                   (push (cond (bool-p `(/= ,v 0))
                               (wrap-w `(wrap ,wrap-w ,v))
                               (t v))
                         out)))
            ;; 1. In-range elimination, single-top overflow (scalar), fits-in-w bounds (scalar)
            ;;    (In lane mode, vector-level saturation-flags-differ already handles k < w and single-top.)
            (multiple-value-bind (xl xh) (funcall range-fn e)
              (when xl
                (cond ((and (>= xl lo) (<= xh hi))
                       (emit-int 0))
                      ((and (not lane-p) signed-p (> xl lo) (= xh (1+ hi)))
                       (emit-test `(= (wrap ,k ,e) ,top)))
                      ((not lane-p)
                       (cond ((and (>= xl 0) (< xh (ash 1 w)))
                              (emit-test `(> (wrap 64 ,e) ,hi)))
                             ((and (>= xl (- (ash 1 (1- w)))) (< xh (ash 1 (1- w))))
                              (let ((es (if (and (consp e) (eq (car e) 'sext) (eql (second e) 64))
                                            e `(sext 64 (wrap 64 ,e)))))
                                (if (>= xl lo)
                                    (emit-test `(> ,es ,hi))
                                    (emit-test `(or (< ,es ,lo) (> ,es ,hi)))))))))))
            ;; 2. Signed-count variable shift
            (multiple-value-bind (vx y8 src-s rnd) (parse-signed-var-shift e k fits-fn)
              (when (and vx (eq src-s signed-p))
                (multiple-value-bind (sv fl) (sat-var-shift-forms signed-p k vx y8 src-s rnd w lane-p)
                  (declare (ignore sv))
                  (emit-int fl))))
            ;; 3. Distribute over (if c a b)
            (when (and (consp e) (eq (car e) 'if) (= (length e) 4)
                       (not (parse-signed-var-shift e k fits-fn)))
              (emit-int `(if ,(second e) (,fop ,k ,(third e)) (,fop ,k ,(fourth e)))))
            ;; 4. Width-general +, - (only for scalar or k >= 32 where no 8/16 lane tile exists)
            (when (and (or (not lane-p) (>= k 32)) (consp e) (member (car e) '(+ -)) (= (length e) 3))
              (flet ((sext-k (x)
                       (when (and (consp x) (eq (car x) 'sext) (eql (second x) k))
                         (let ((y (third x))) (if (funcall fits-fn y) y `(wrap ,k ,y))))))
                (let* ((a (second e)) (b (third e))
                       (sa (sext-k a)) (sb (sext-k b)))
                  (cond ((and (not signed-p) (eq (car e) '+) (funcall fits-fn a) (funcall fits-fn b))
                         (emit-test `(> ,b (logxor ,a ,ones))))
                        ((and (not signed-p) (eq (car e) '-) (funcall fits-fn a) (funcall fits-fn b))
                         (emit-test `(< ,a ,b)))
                        ((and signed-p (eq (car e) '+) sa sb)
                         (let* ((s `(wrap ,k (+ ,sa ,sb)))
                                (ov-val `(logand (logxor ,sa ,s) (logxor ,sb ,s))))
                           (emit-test (if lane-p `(> (sext ,k 0) (sext ,k ,ov-val)) `(/= (bit-at ,ov-val ,(1- k)) 0)))))
                        ((and signed-p (eq (car e) '-) sa sb)
                         (let* ((d `(wrap ,k (- ,sa ,sb)))
                                (ov-val `(logand (logxor ,sa ,sb) (logxor ,sa ,d))))
                           (emit-test (if lane-p `(> (sext ,k 0) (sext ,k ,ov-val)) `(/= (bit-at ,ov-val ,(1- k)) 0)))))))))
            ;; 5. Saturating left shift (ash v sh), 0 <= sh <= k
            (when (and (consp e) (eq (car e) 'ash) (= (length e) 3))
              (let* ((v (second e)) (sh (third e))
                     (sv (and (consp v) (eq (car v) 'sext) (eql (second v) k)
                              (let ((y (third v))) (if (funcall fits-fn y) y `(wrap ,k ,y)))))
                     (vx (or sv (and (funcall fits-fn v) v))))
                (when vx
                  (multiple-value-bind (slo shi) (funcall range-fn sh)
                    (when (and slo (>= slo 0) (<= shi k))
                      (multiple-value-bind (val ov) (sat-shift-left-forms signed-p k vx (and sv t) sh w lane-p (< shi k))
                        (declare (ignore val))
                        (emit-test ov)))))))
            (nreverse out))))))

  (defun mulh-double-alts (expr w fits-fn &optional range-fn lane-p)
    "Pure arch-neutral alternatives for doubled products (* 2 a b), doubled high-half
     signed products, and 64-bit scalar rounding right shifts."
    (when (consp expr)
      (let* ((ww (and (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr)) (second expr)))
             (inner (if ww (third expr) expr))
             (out nil))
        ;; (wrap ww (* 2 a b)) -> (wrap ww (ash (wrap ww (* a b)) 1))
        (when (and ww (consp inner) (eq (car inner) '*) (= (length inner) 4) (eql (second inner) 2))
          (push `(wrap ,ww (ash (wrap ,ww (* ,(third inner) ,(fourth inner))) 1)) out))
        ;; Scalar narrow (sext k y) normalization for wider operands and binary +, - (and 32-bit *)
        (when (and (not lane-p) (= w 64) (member ww '(32 64)) (consp inner))
          (when (and (eq (car inner) 'sext) (= (length inner) 3) (integerp (second inner))
                     (< (second inner) ww) (not (funcall fits-fn (third inner))))
            (push `(wrap ,ww (sext ,(second inner) (wrap ,(second inner) ,(third inner)))) out))
          (when (and (or (member (car inner) '(+ -)) (and (eq (car inner) '*) (eql ww 32)))
                     (= (length inner) 3))
            (flet ((norm-sext (x)
                     (if (and (consp x) (eq (car x) 'sext) (= (length x) 3)
                              (integerp (second x)) (< (second x) ww))
                         (let ((y (third x)))
                           `(wrap ,ww (sext ,(second x) ,(if (funcall fits-fn y) y `(wrap ,(second x) ,y)))))
                         x)))
              (let ((na (norm-sext (second inner))) (nb (norm-sext (third inner))))
                (unless (and (equal na (second inner)) (equal nb (third inner)))
                  (push `(wrap ,ww (,(car inner) ,na ,nb)) out))))))
        ;; (wrap 64 (* (sext 32 a) (sext 32 b))) -> 32x32->64 widening multiply (scalar or lane bit-field)
        (when (and (not lane-p) (eql ww 64) (= w 64) (consp inner) (eq (car inner) '*) (= (length inner) 3)
                   (consp (second inner)) (eq (car (second inner)) 'sext) (eql (second (second inner)) 32)
                   (consp (third inner)) (eq (car (third inner)) 'sext) (eql (second (third inner)) 32)
                   (not (and (consp (third (second inner))) (eq (car (third (second inner))) 'bit-field))))
          (let ((a (third (second inner))) (b (third (third inner))))
            (push `(wrap 64 (vmap 64 (lambda (%m0 %m1) (wrap 64 (* (sext 32 %m0) (sext 32 %m1)))) ,a ,b)) out)
            (when (and (funcall fits-fn a) (funcall fits-fn b))
              (push `(wrap 64 (* (sext 32 (bit-field ,a 0 32)) (sext 32 (bit-field ,b 0 32)))) out))))
        ;; Scalar 64-bit rounding right shift: (wrap 64 (ash (+ x (ash 1 (- n 1))) (- n))), 1 <= n <= 63
        ;; avoids 65-bit overflow of (+ x 2^(n-1)) via (x >> n) + ((x >> (n-1)) & 1)
        (when (and (not lane-p) (eql ww 64) (= w 64) range-fn (consp inner) (eq (car inner) 'ash) (= (length inner) 3)
                   (consp (second inner)) (eq (car (second inner)) '+) (= (length (second inner)) 3)
                   (consp (third inner)) (eq (car (third inner)) '-) (= (length (third inner)) 2))
          (let* ((x (second (second inner))) (rnd (third (second inner))) (n (second (third inner)))
                 (sx (and (consp x) (eq (car x) 'sext) (integerp (second x)) (<= (second x) 64))))
            (when (and (equal rnd `(ash 1 (- ,n 1))) (or (funcall fits-fn x) sx)
                       (multiple-value-bind (nlo nhi) (funcall range-fn n)
                         (and nlo (>= nlo 1) (<= nhi 63))))
              (let ((x64 (if sx
                             `(sext 64 (wrap 64 ,(if (= (second x) 64) (third x) x)))
                             x)))
                (if sx
                    (push `(wrap 64 (+ (wrap 64 (ash ,x64 (- (logand ,n 63))))
                                       (logand (wrap 64 (ash ,x64 (- (logand (- ,n 1) 63)))) 1)))
                          out)
                    (push `(wrap 64 (+ (ash ,x64 (- (logand ,n 63)))
                                       (logand (ash ,x64 (- (logand (- ,n 1) 63))) 1)))
                          out))))))
        ;; Doubled high-half signed product: (wrap k (ash (+ (* 2 (sext k a) (sext k b)) round) -k))
        (when (and ww (consp inner) (eq (car inner) 'ash) (= (length inner) 3) (eql (third inner) (- ww)))
          (let* ((arg (second inner))
                 (rnd (and (consp arg) (eq (car arg) '+) (= (length arg) 3) (integerp (third arg)) (third arg)))
                 (prod (if rnd (second arg) arg)))
            (when (and (or (null rnd) (eql rnd 0) (eql rnd (ash 1 (1- ww))))
                       (consp prod) (eq (car prod) '*) (= (length prod) 4) (eql (second prod) 2)
                       (consp (third prod)) (eq (car (third prod)) 'sext) (eql (second (third prod)) ww)
                       (consp (fourth prod)) (eq (car (fourth prod)) 'sext) (eql (second (fourth prod)) ww))
              (let* ((a0 (third (third prod))) (b0 (third (fourth prod)))
                     (a (if (funcall fits-fn a0) a0 `(wrap ,ww ,a0)))
                     (b (if (funcall fits-fn b0) b0 `(wrap ,ww ,b0)))
                     (r (or rnd 0)))
                (cond ((and (= ww 16) (= w 16) (= r 32768))
                       (push `(wrap 16 (ash (+ (ash (* (sext 16 ,a) (sext 16 ,b)) -14) 1) -1)) out))
                      ((and (= ww 16) (= w 16) (= r 0))
                       (push `(wrap 16 (logior (wrap 16 (ash (wrap 16 (ash (* (sext 16 ,a) (sext 16 ,b)) -16)) 1))
                                               (ash (wrap 16 (* ,a ,b)) -15)))
                             out)))
                (when (and (member ww '(16 32)) (= w 64))
                  (let* ((pw (if lane-p 64 (* 2 ww)))
                         (p (cond ((and lane-p (= ww 32))
                                   `(wrap 64 (* (sext 32 (bit-field ,a 0 32)) (sext 32 (bit-field ,b 0 32)))))
                                  (lane-p `(wrap 64 (* (sext ,ww ,a) (sext ,ww ,b))))
                                  ((= ww 32) `(wrap 64 (* (sext 32 ,a0) (sext 32 ,b0))))
                                  (t `(wrap 32 (* (sext 16 ,a) (sext 16 ,b))))))
                         (d `(wrap ,pw (ash ,p 1)))
                         (s (if (zerop r) d `(wrap ,pw (+ ,d ,r)))))
                    (push `(wrap ,ww (ash ,s ,(- ww))) out)))))))
        (nreverse out))))

  ;;; ---- shallow DAG hash-consing & pure expression normalizers ----------------------

  (defun make-hcons ()
    "A shallow expression hash-cons store: (hcons-equal-table . node-id-eq-table)."
    (cons (make-hash-table :test 'equal) (make-hash-table :test 'eq)))

  (defun hcons-clear (pair)
    "Clear both tables of shallow hash-cons store PAIR."
    (clrhash (car pair))
    (clrhash (cdr pair)))

  (defun hcons-key (expr pair)
    "Shallow key for proper list EXPR using unique uninterned symbols for consp children, avoiding recursive EQUAL hashing on DAGs."
    (let ((ids (cdr pair)))
      (cons (car expr)
            (mapcar (lambda (c)
                      (if (consp c)
                          (or (gethash c ids) (setf (gethash c ids) (make-symbol "N")))
                          c))
                    (cdr expr)))))

  (defun hcons-record (key val pair)
    "Record VAL under shallow KEY in PAIR, registering VAL's identity symbol when VAL is a cons."
    (when (and (consp val) (not (gethash val (cdr pair))))
      (setf (gethash val (cdr pair)) (make-symbol "N")))
    (setf (gethash key (car pair)) val))

  (defun lognot-expr-p (x static-fn)
    "True when X is a non-static (lognot ...) or (wrap W (lognot ...))."
    (and (consp x) (not (funcall static-fn x))
         (or (eq (car x) 'lognot)
             (and (eq (car x) 'wrap) (consp (third x)) (eq (car (third x)) 'lognot)))))

  (defun commute-pair-needed-p (a b static-fn never-static asym-ops)
    "True when commuting a binary associative-commutative form (op A B) can expose an asymmetric operand."
    (or (lognot-expr-p a static-fn)
        (lognot-expr-p b static-fn)
        (and (consp a) (member (car a) never-static))
        (and (funcall static-fn a) (not (funcall static-fn b)))
        (and (consp b) (member (car b) asym-ops))))

  (defun narrow-wrap-form (x w static-fn uwidth-fn &optional mask-int-p)
    "Narrow expression X to W bits without double-wrapping an existing (wrap V ...)."
    (cond ((and mask-int-p (integerp x)) (logand x (1- (ash 1 w))))
          ((or (and static-fn (funcall static-fn x))
               (let ((u (funcall uwidth-fn x))) (and u (<= u w))))
           x)
          ((and (consp x) (eq (car x) 'wrap) (integerp (second x)))
           (if (<= (second x) w) x (list 'wrap w (third x))))
          (t (list 'wrap w x))))

  (defun wrap-as-mask-p (w x uwidth-fn)
    "is (logand X (2^W - 1)) a spelling to offer for (wrap W X), X of at most 128 bits: where the mask clears
     bits of X; and where it clears none but X is a part shifted down out of a register wider than 64 bits,
     its top lane, for a vector register's lane read has the mask in its body (x86's PEXTRD)"
    (let ((u (funcall uwidth-fn x)))
      (and u (or (< w u 129)
                 (and (= u w) (consp x) (eq (car x) 'ash) (> (or (funcall uwidth-fn (second x)) 0) 64))))))

  (defun low-bits-only-p (x p w &optional (low t))
    "does the integer form X, of which its low W bits count (LOW) or its whole value, read no more of the variable P than
     P's low W bits? Sums, products and the bitwise words keep to them, and so does a shift up; a WRAP, a SEXT or a mask
     of at most W bits asks no more of what is in it; a comparison, a shift down or a division reads P whole"
    (flet ((all (xs low) (every (lambda (y) (low-bits-only-p y p w low)) xs)))
      (cond ((atom x) (or low (not (eq x p))))
            ((eq (car x) 'quote) t)
            ((and (member (car x) '(wrap sext)) (integerp (second x))) (all (cddr x) (or low (<= (second x) w))))
            ((and (eq (car x) 'logand) (some (lambda (m) (and (integerp m) (<= 0 m (1- (ash 1 w))))) (cdr x))) (all (cdr x) t))
            ((not low) (all (cdr x) nil))
            ((member (car x) '(+ - * logand logior logxor lognot)) (all (cdr x) t))
            ((and (eq (car x) 'ash) (if (consp (third x)) (not (eq (car (third x)) '-)) (or (symbolp (third x)) (>= (third x) 0))))
             (and (all (list (second x)) t) (all (cddr x) nil)))
            ((eq (car x) 'if) (and (all (list (second x)) nil) (all (cddr x) t)))
            (t (all (cdr x) nil)))))

  (defun wrap-mask-redundant-p (expr w)
    "True when EXPR is a binary LOGAND with the all-ones W-bit mask (2^W - 1)."
    (and (consp expr) (eq (car expr) 'logand) (= (length expr) 3)
         (let ((m (1- (ash 1 w))))
           (or (eql (second expr) m) (eql (third expr) m)))))

  (defun unwrap-wide-target (raw w uwidth-fn)
    "Unwrap (wrap V inner) when V > W and inner already fits in W bits."
    (if (and (consp raw) (eq (car raw) 'wrap) (integerp (second raw)) (> (second raw) w)
             (let ((u (funcall uwidth-fn (third raw)))) (and u (<= u w))))
        (third raw)
        raw))

  (defun funnel-shift-forms (expr uwidth-fn range-fn)
    "Rewrite a 128-bit rotate or shift by N < 64 into a 64-bit lane map only when the value exceeds 64 bits."
    (flet ((small (n) (multiple-value-bind (lo hi) (funcall range-fn n) (and lo (>= lo 0) (<= hi 63) hi)))
           (wide (x &optional (add 0)) (let ((u (funcall uwidth-fn x))) (and u (<= u 128) (> (+ u add) 64))))
           (sub64 (k) (if (integerp k) (- 64 k) `(- 64 ,k))))
      (cond ((and (eq (car expr) 'rotl) (eql (second expr) 128) (small (fourth expr)))
             (let ((x (third expr)) (n (fourth expr)))
               (list `(vmap 64 (lambda (a b) (logior (wrap 64 (ash a ,n)) (ash b (- ,(sub64 n))))) ,x (rotl 128 ,x 64)))))
            ((and (eq (car expr) 'wrap) (eql (second expr) 128) (consp (third expr))
                  (eq (car (third expr)) 'ash)
                  (let ((hi (small (third (third expr))))) (and hi (wide (second (third expr)) hi))))
             (let ((x (second (third expr))) (n (third (third expr))))
               (list `(vmap 64 (lambda (a b) (logior (wrap 64 (ash a ,n)) (ash b (- ,(sub64 n))))) ,x (wrap 128 (ash ,x 64))))))
            ((and (eq (car expr) 'ash) (wide (second expr)) (consp (third expr)) (eq (car (third expr)) '-)
                  (= (length (third expr)) 2) (small (second (third expr))))
             (let ((x (second expr)) (k (second (third expr))))
               (list `(vmap 64 (lambda (a b) (logior (ash a (- ,k)) (wrap 64 (ash b ,(sub64 k))))) ,x (ash ,x -64))))))))

  (defun crc32-le-forms (expr)
    "Alternative forms for (crc32-le C V BITS POLY): explicit operand wraps and carryless Barrett reduction for IEEE 802.3."
    (when (and (eq (car expr) 'crc32-le) (= (length expr) 5) (integerp (fourth expr)) (integerp (fifth expr)))
      (let* ((c (second expr)) (v (third expr)) (bits (fourth expr)) (poly (fifth expr))
             (cw (if (and (consp c) (eq (car c) 'wrap) (eql (second c) 32)) c `(wrap 32 ,c)))
             (vw (if (or (>= bits 64) (and (consp v) (eq (car v) 'wrap) (eql (second v) bits)))
                     v `(wrap ,bits ,v)))
             (out nil))
        (unless (and (equal cw c) (equal vw v)) (push `(crc32-le ,cw ,vw ,bits ,poly) out))
        (when (and (= poly #xEDB88320) (member bits '(8 16 32 64)))
          (let* ((mask (1- (ash 1 bits)))
                 (inv (logand #xb4e5b025f7011641 mask))
                 (m (cond ((= bits 64) `(logxor (wrap 32 ,c) (wrap 64 ,v)))
                          ((= bits 32) `(wrap 32 (logxor (wrap 32 ,c) (wrap 32 ,v))))
                          (t `(logand (logxor (wrap 32 ,c) ,v) ,mask))))
                 (q (if (= bits 64)
                        `(wrap 64 (clmul 64 (wrap 64 ,m) ,inv))
                        `(logand (wrap 64 (clmul 64 (wrap 64 ,m) ,inv)) ,mask)))
                 (p `(clmul 64 (wrap 64 ,q) #x1db710641)))
            (if (= bits 64)
                (push `(wrap 32 (wrap 128 (ash ,p -64))) out)
                (push `(wrap 32 (logxor (wrap 32 (wrap 128 (ash ,p ,(- bits))))
                                        (ash (wrap 32 ,c) ,(- bits))))
                      out))))
        (nreverse out)))))
