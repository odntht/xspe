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
