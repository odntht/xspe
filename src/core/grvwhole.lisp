;;;; grvwhole.lisp - a graph of whole numbers for a host that has floats alone: each number held in a float that is it exactly.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine's pixel is whole numbers (a combiner, a blend, a texel's bits); the RSX, the x87 and the older Direct3D
;;;; have none. A float of 32 bits is every whole number from -2^24 to 2^24, and a sum, a difference or a product of such
;;;; numbers that is one of them again has no rounding (IEEE 754: the result is the exact one where a float is it). So a
;;;; node whose number stays within that limit becomes a float node with the same number, and nothing is approximate.
;;;; What takes several steps keeps each of them within the limit, not the last one alone; and a float made of a number has
;;;; +0 for 0, as grv's has (GW-MINUS-ZERO-P).
;;;;
;;;; Where each number stays, grv knows (GRV-P-BOUNDS: least and greatest, known bits). What does not fit is refused by
;;;; name and never rounded: *GRV-WHOLE-WHY*, *GRV-WHOLE-WHY-KIND*.
;;;;
;;;;   (grv-whole-begin limit)        after GRV-P-BOUNDS: numbers of -LIMIT to LIMIT are exact on the host (2^24)
;;;;   (grv-whole-given x y lo hi)    the u32 node X is the number that the float node Y holds, from LO to HI: an input or a
;;;;                                  texel that the host has as a float already
;;;;   (grv-whole-number x)           the float node that holds the number X. X is that number's 32 bits, so one below zero
;;;;                                  is meant where they are read with a sign; between -LIMIT and LIMIT there is one only
;;;;   (grv-whole-float x)            the node X, the bits of a float, with the whole numbers inside it held in floats
;;;;   (grv-whole-test x)             the bool node X likewise
;;;;
;;;; What a kind does is read from its meaning (DEFGRV-KIND's body): *GRV-WHOLE-WORDS* says which float kind each word of
;;;; it is. A shift by K is a product with a power of 2, to the right with the floor of it. A mask is taken in its runs of
;;;; ones: N bits from P are the floor of 2^N times the fraction of x / 2^(P + N), each step of it exact.
;;;; A division by a constant C is a product with 1 / C, whose rounding never passes a whole number (GW-QUOTIENT has why, and
;;;; isel_grvwhole_div tries each C with each number). It is for a graph that GRV-P-OPTIMIZE has not seen: that one makes the
;;;; high word of a product of it, which no float holds.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(grv-whole-begin grv-whole-given grv-whole-number grv-whole-float grv-whole-test *grv-whole-why* *grv-whole-why-kind*))

  (defparameter *grv-whole-words*
    '((+ "fadd") (- "fsub") (* "fmul") (< "flt") (<= "fle") (= "feq") (/= "fne"))
    "(word float-kind): the word of whole numbers is the float kind, exactly, where the operands and the result are exact")

  (defun grv-whole-narrow-p (name)
    "has the kind NAME no word of 64 bits?"
    (not (or (eq (grv-kind-prop name :type) :u64) (member :u64 (grv-kind-prop name :okinds)))))

  (defun grv-whole-meaning (name)
    "(word reading reading) of the kind NAME when its body is one of the words on its two operands, each READING :any (their
     low 32 bits decide), :unsigned or :signed; nil when it is not"
    (let* ((body (grv-kind-prop name :body)) (params (grv-kind-prop name :params))
           (test (and (consp body) (eq (car body) 'b2i))) (x (if (and (consp body) (member (car body) '(wrap b2i))) (car (last body)) body)))
      (when (and (consp x) (assoc (car x) *grv-whole-words*) (= (length x) 3))
        (let ((reads (loop for y in (cdr x) for p in params
                           collect (cond ((equal y p) (if (and test (not (member (car x) '(= /=)))) :unsigned :any))
                                         ((equal y `(sext 32 ,p)) :signed)
                                         (t nil)))))
          (and (every #'identity reads) (cons (car x) reads))))))

  (defparameter *grv-whole-plain*
    (loop for e in (grv-kind-list) for m = (and (grv-whole-narrow-p (first e)) (grv-whole-meaning (first e))) when m collect (cons (first e) m))
    "((kind word reading reading) ...): the kinds that are one word")

  (defparameter *grv-whole-floats*
    (loop for e in (grv-kind-list) for n = (first e)
          when (and (grv-kind-prop n :float) (not (member n '("f2i" "f2u" "i2f" "u2f" "f2h" "h2f" "fpack-unorm8" "funpack-unorm8") :test #'string=))
                    (grv-whole-narrow-p n))
            collect n)
    "the kinds whose operands and result are floats' bits, or a test of them"))

(defconstant +grv-whole-r-kind+ 1 "why a graph is refused: a kind that no float does")
(defconstant +grv-whole-r-range+ 2 "a number that can lie past the limit")
(defconstant +grv-whole-r-sign+ 3 "a number that is read without a sign and can lie below zero")
(defconstant +grv-whole-r-count+ 4 "a shift by a number of too many values")

(declaim (type (simple-array u32 (65536)) *gw-number* *gw-float*) (type (simple-array s32 (65536)) *gw-lo* *gw-hi*)
         (type u32 *grv-whole-why* *grv-whole-why-kind*) (type s64 *gw-limit* *gw-l* *gw-h*))
(defvar *gw-number* (make-array 65536 :element-type 'u32 :initial-element 0) "the float that holds a node's number, its node + 1; 0 not made")
(defvar *gw-float* (make-array 65536 :element-type 'u32 :initial-element 0) "a node of a float's bits or a test, rewritten, + 1")
(defvar *gw-lo* (make-array 65536 :element-type 's32 :initial-element 0) "the least that its number is")
(defvar *gw-hi* (make-array 65536 :element-type 's32 :initial-element 0))
(defparameter *gw-limit* 16777216)
(defparameter *gw-l* 0 "the least and the greatest of what was made last")
(defparameter *gw-h* 0)
(defparameter *grv-whole-why* 0)
(defparameter *grv-whole-why-kind* 0)

(defun grv-whole-begin (limit)
  (declare (type u32 limit))
  (dotimes (i 65536) (setf (aref *gw-number* i) 0 (aref *gw-float* i) 0))
  (setq *gw-limit* limit *grv-whole-why* 0 *grv-whole-why-kind* 0)
  nil)

(defun gw-refuse (why x)
  "the graph is refused for the node X -> a number all the same, for the walk to end on"
  (declare (type u32 why x))
  (when (= *grv-whole-why* 0) (setq *grv-whole-why* why *grv-whole-why-kind* (aref *grv-kind* x)))
  (setq *gw-l* 0 *gw-h* 0)
  (grv "const" :imm 0))

(defun gw-keep (x y lo hi)
  "the float node Y holds X's number, from LO to HI and where grv says; past the limit it is refused"
  (declare (type u32 x y) (type s64 lo hi))
  ;; below 2^31 in size the number is what X's bits are with a sign; and without one where they stay below 2^31
  (setq lo (max lo (the s64 (aref *grv-p-smin* x))) hi (min hi (the s64 (aref *grv-p-smax* x))))
  (when (< (aref *grv-p-umax* x) #x80000000)
    (setq lo (max lo (the s64 (aref *grv-p-umin* x))) hi (min hi (the s64 (aref *grv-p-umax* x)))))
  (when (or (< lo (- *gw-limit*)) (> hi *gw-limit*))
    (setq y (gw-refuse +grv-whole-r-range+ x) lo 0 hi 0))
  ;; after a refusal only the walk's end is wanted: what grv says of X and a number that is none have no range in common
  (when (/= *grv-whole-why* 0) (setq lo 0 hi 0))
  (setf (aref *gw-number* x) (+ y 1) (aref *gw-lo* x) (sext 32 (wrap 32 lo)) (aref *gw-hi* x) (sext 32 (wrap 32 hi)))
  (setq *gw-l* lo *gw-h* hi)
  y)

(defun grv-whole-given (x y lo hi)
  (declare (type u32 x y) (type s32 lo hi))
  (setf (aref *gw-number* x) (+ y 1) (aref *gw-lo* x) lo (aref *gw-hi* x) hi)
  nil)

;;; ---- numbers in floats

(defun gw-const (v)
  "the whole number V, -2^24 to 2^24, as a float"
  (declare (type s64 v))
  (setq *gw-l* v *gw-h* v)
  (grv-node (grv-kind "const") +grv-u32+ (int-to-f :f32 :rne (sext 32 (wrap 32 v))) 0 0 0 0))

(defun gw-power (k) "2^K, K from -31 to 31" (declare (type s32 k)) (grv-node (grv-kind "const") +grv-u32+ (wrap 32 (ash (+ 127 k) 23)) 0 0 0 0))
(defun gw-times (y k) "Y 2^K" (declare (type u32 y) (type s32 k)) (if (= k 0) y (grv "fmul" y (gw-power k))))
(defun gw-down (y k) "the floor of Y / 2^K" (declare (type u32 y) (type s32 k)) (if (= k 0) y (grv "ffloor" (gw-times y (- k)))))

(defun gw-picked (a b mask)
  "the bits MASK of A >> B, A constants or a choice of them, B of few values: a choice among numbers. +GRV-NONE+ when A is
   something else, or a number is past the limit"
  (declare (type u32 a b mask))
  (cond ((= (aref *grv-kind* a) (grv-kind "select"))
         (let* ((p (gw-picked (grv-arg-of a 1) b mask)) (l *gw-l*) (h *gw-h*) (q (gw-picked (grv-arg-of a 2) b mask)) (l2 *gw-l*) (h2 *gw-h*))
           (declare (type u32 p q) (type s64 l h l2 h2))
           (if (or (= p +grv-none+) (= q +grv-none+)) +grv-none+
               (let ((c (grv-whole-test (grv-arg-of a 0))))
                 (declare (type u32 c))
                 (setq *gw-l* (min l l2) *gw-h* (max h h2))
                 (grv "select" c p q)))))
        ((not (grv-const-p a)) +grv-none+)
        (t
         (let* ((y (grv-whole-number b)) (lo *gw-l*) (hi *gw-h*) (r +grv-none+) (n 0) (l 0) (h 0) (word (wrap 32 (grv-imm-of a))))
           (declare (type u32 y r n word) (type s64 lo hi l h))
           (when (or (< lo 0) (> hi 31)) (return-from gw-picked +grv-none+))
           (loop for v of-type u32 from (the u32 lo) to (the u32 hi) do
             (when (and (= (logand v (aref *grv-p-k0* b)) 0) (= (logand v (aref *grv-p-k1* b)) (aref *grv-p-k1* b)))
               (let ((e (logand (ash word (- v)) mask)))
                 (declare (type u32 e))
                 (incf n)
                 (when (or (> (the s64 e) *gw-limit*) (> n 32)) (return-from gw-picked +grv-none+))
                 (setq l (if (= n 1) (the s64 e) (min l (the s64 e))) h (max h (the s64 e)))
                 (let ((k (gw-const (the s64 e))))
                   (declare (type u32 k))
                   (setq r (if (= r +grv-none+) k (grv "select" (grv "feq" y (gw-const (the s64 v))) k r)))))))
           (setq *gw-l* l *gw-h* h)
           r))))

(defun gw-bits (y lo hi zero mask end)
  "the number of the bits MASK of Y, LO to HI, whose bits ZERO are 0. A run of ones up to bit END keeps Y's sign (32), or
   there is none such (33): *GW-L*, *GW-H*"
  (declare (type u32 y zero mask end) (type s64 lo hi))
  (let ((m (logand mask (wrap 32 (lognot zero)))) (sum +grv-none+) (sl 0) (sh 0) (p 0))
    (declare (type u32 m sum p) (type s64 sl sh))
    (cond ((= m 0) (gw-const 0))
          ;; every bit that can be there
          ((and (>= lo 0) (= (logior m zero) #xFFFFFFFF)) (setq *gw-l* lo *gw-h* hi) y)
          (t
           (loop while (and (< p 32) (/= (ash m (- p)) 0)) do
             (loop while (not (logbitp p m)) do (incf p))
             (let ((n 0))
               (declare (type u32 n))
               (loop while (and (< (+ p n) 32) (logbitp (+ p n) m)) do (incf n))
               (let* ((down (gw-down y p)) (dl (ash lo (- p))) (dh (ash hi (- p))) (top (if (< n 32) (- (ash 1 n) 1) #xFFFFFFFF)))
                 (declare (type u32 down top) (type s64 dl dh))
                 ;; the bits above the run go, where there can be any
                 (unless (or (= (+ p n) end) (and (>= dl 0) (<= dh top)))
                   ;; they are what is left of the whole ones at 2^(P + N): the fraction, which 24 bits hold; past them
                   ;; (bit 24 of a number below zero) the whole ones are taken off
                   (if (> (+ p n) 24)
                       (setq down (grv "fsub" down (gw-times (gw-down y (the s32 (+ p n))) n)))
                       (progn (setq down (gw-times (grv "ffract" (gw-times y (- (the s32 (+ p n))))) n))
                              (when (> p 0) (setq down (grv "ffloor" down)))))
                   (setq dl 0 dh top))
                 (setq down (gw-times down p) sl (+ sl (ash dl p)) sh (+ sh (ash dh p))
                       sum (if (= sum +grv-none+) down (grv "fadd" sum down))))
               (setq p (+ p n))))
           (setq *gw-l* sl *gw-h* (if (>= lo 0) (min sh hi) sh))
           sum))))

(defun gw-mask (a mask)
  "the number of the bits MASK of the node A; *GW-L*, *GW-H*"
  (declare (type u32 a mask))
  (when (= (aref *grv-kind* a) (grv-kind "shr"))
    (let ((b (grv-arg-of a 1)))
      (declare (type u32 b))
      (cond ((not (grv-const-p b))
             (let ((r (gw-picked (grv-arg-of a 0) b mask)))
               (declare (type u32 r))
               (when (/= r +grv-none+) (return-from gw-mask r))))
            ;; a mask of the bits that the shift has left: the number may lie below zero, its sign is none of them
            ((and (< (grv-imm-of b) 32) (= (ash (the u64 mask) (- (- 32 (the s32 (grv-imm-of b))))) 0))
             (let* ((n (grv-imm-of b)) (c (grv-arg-of a 0)) (y (grv-whole-number c)))
               (declare (type u32 n c y))
               (return-from gw-mask
                 (gw-bits (gw-down y (the s32 n)) (ash *gw-l* (- n)) (ash *gw-h* (- n)) (ash (aref *grv-p-k0* c) (- n)) mask 33)))))))
  (let ((y (grv-whole-number a)))
    (declare (type u32 y))
    (gw-bits y *gw-l* *gw-h* (aref *grv-p-k0* a) mask 32)))

(defun gw-powers (b sign x)
  "2^B, or 2^-B with SIGN -1, B a node of few values: a choice among them"
  (declare (type u32 b x) (type s32 sign))
  (let* ((y (grv-whole-number b)) (lo *gw-l*) (hi *gw-h*) (r +grv-none+) (count 0))
    (declare (type u32 y r count) (type s64 lo hi))
    (if (or (< lo 0) (> hi 31))
        (gw-refuse +grv-whole-r-count+ x)
        (progn
          (loop for v of-type u32 from (the u32 lo) to (the u32 hi) do
            ;; those that B's known bits allow
            (when (and (= (logand v (aref *grv-p-k0* b)) 0) (= (logand v (aref *grv-p-k1* b)) (aref *grv-p-k1* b)))
              (incf count)
              (let ((p (gw-power (* sign (the s32 v)))))
                (declare (type u32 p))
                (setq r (if (= r +grv-none+) p (grv "select" (grv "feq" y (gw-const (the s64 v))) p r))))))
          (if (or (= count 0) (> count 16)) (gw-refuse +grv-whole-r-count+ x) r)))))

(defun gw-shift (x a b right)
  "A shifted by B, to the RIGHT (1) or to the left"
  (declare (type u32 x a b right))
  (let* ((y (grv-whole-number a)) (lo *gw-l*) (hi *gw-h*) (l2 0) (h2 0) (r 0))
    (declare (type u32 y r) (type s64 lo hi l2 h2))
    (if (grv-const-p b)
        (let ((k (logand (grv-imm-of b) 31)))
          (declare (type u32 k))
          (setq l2 k h2 k r (if (= right 1) (gw-down y (the s32 k)) (gw-times y (the s32 k)))))
        (let ((p (gw-powers b (if (= right 1) -1 1) x)))
          (declare (type u32 p))
          (grv-whole-number b)
          (setq l2 *gw-l* h2 *gw-h* r (grv "fmul" y p))
          (when (= right 1) (setq r (grv "ffloor" r)))))
    (when (or (< l2 0) (> h2 31)) (setq l2 0 h2 0))
    (if (= right 1)
        (gw-keep x r (min (ash lo (- l2)) (ash lo (- h2))) (max (ash hi (- l2)) (ash hi (- h2))))
        (gw-real x r (min (ash lo l2) (ash lo h2)) (max (ash hi l2) (ash hi h2))))))

(defun gw-real (x y lo hi)
  "X is Y's number, LO to HI, as long as 32 bits hold it"
  (declare (type u32 x y) (type s64 lo hi))
  (if (or (<= lo (- (ash 1 31))) (>= hi (ash 1 31)))
      (gw-keep x (gw-refuse +grv-whole-r-range+ x) 0 0)
      (gw-keep x y lo hi)))

(defun gw-word (x word)
  "X by the float kind WORD on its operands' numbers: 0 a sum, 1 a difference, 2 a product"
  (declare (type u32 x word))
  (let* ((a (grv-whole-number (grv-arg-of x 0))) (al *gw-l*) (ah *gw-h*) (b (grv-whole-number (grv-arg-of x 1))) (bl *gw-l*) (bh *gw-h*))
    (declare (type u32 a b) (type s64 al ah bl bh))
    (case word
      (0 (gw-real x (grv "fadd" a b) (+ al bl) (+ ah bh)))
      (1 (gw-real x (grv "fsub" a b) (- al bh) (- ah bl)))
      (otherwise (let ((p (* al bl)) (q (* al bh)) (r (* ah bl)) (s (* ah bh)))
                   (declare (type s64 p q r s))
                   (gw-real x (grv "fmul" a b) (min p (min q (min r s))) (max p (max q (max r s)))))))))

(defun gw-zeros (a)
  "the bits of the node A that are 0: grv's, and those above the greatest that its number is, which is made"
  (declare (type u32 a))
  (grv-whole-number a)
  (the u32 (if (< *gw-l* 0) (aref *grv-p-k0* a)
               (logior (aref *grv-p-k0* a) (wrap 32 (lognot (- (ash 1 (integer-length (the u32 (wrap 32 *gw-h*)))) 1)))))))

(defun gw-with (a c op)
  "the number of the node A and, or, exclusive or (OP 0, 1, 2) the constant C; *GW-L*, *GW-H*. +GRV-NONE+ past the limit"
  (declare (type u32 a c op))
  (if (= op 0)
      (gw-mask a c)
      ;; the bits of A that are not in the constant stay; those that are become ones, or turn over. Each step is a number
      ;; within the limit: the constant's bits that A has not, and for OP 2 A's that the constant has not
      (let* ((y (grv-whole-number a)) (lo *gw-l*) (hi *gw-h*) (both (gw-mask a c)) (bl *gw-l*) (bh *gw-h*) (v (sext 32 c)))
        (declare (type u32 y both) (type s64 lo hi bl bh) (type s32 v))
        (if (or (< v (- *gw-limit*)) (> v *gw-limit*))
            +grv-none+
            (let ((k (gw-const (the s64 v))) (n (if (= op 1) 1 2)))
              (declare (type u32 k) (type s64 n))
              (setq *gw-l* (+ (- lo (* n bh)) v) *gw-h* (+ (- hi (* n bl)) v))
              (cond ((= c 0) y)
                    ;; none of them is ever set in A
                    ((and (= bl 0) (= bh 0)) (grv "fadd" y k))
                    ((= op 1) (grv "fadd" y (grv "fsub" k both)))
                    (t (grv "fadd" (grv "fsub" y both) (grv "fsub" k both)))))))))

(defun gw-choice (a b op)
  "GW-WITH for B a constant or a choice of such, else +GRV-NONE+"
  (declare (type u32 a b op))
  (cond ((grv-const-p b) (gw-with a (wrap 32 (grv-imm-of b)) op))
        ((= (aref *grv-kind* b) (grv-kind "select"))
         (let* ((p (gw-choice a (grv-arg-of b 1) op)) (l *gw-l*) (h *gw-h*) (q (gw-choice a (grv-arg-of b 2) op)) (l2 *gw-l*) (h2 *gw-h*))
           (declare (type u32 p q) (type s64 l h l2 h2))
           (if (or (= p +grv-none+) (= q +grv-none+)) +grv-none+
               (let ((c (grv-whole-test (grv-arg-of b 0))))
                 (declare (type u32 c))
                 (setq *gw-l* (min l l2) *gw-h* (max h h2))
                 (grv "select" c p q)))))
        (t +grv-none+)))

(defun gw-shared (a b bits)
  "the number of A and B, of whose bits only BITS can be set in both: each such bit of A where B has it"
  (declare (type u32 a b bits))
  (let ((sum +grv-none+) (h 0))
    (declare (type u32 sum) (type s64 h))
    (dotimes (k 32)
      (when (logbitp k bits)
        (let* ((m (wrap 32 (ash 1 k))) (p (gw-mask a m)) (q (gw-times (gw-mask b m) (- (the s32 k)))) (y (grv "fmul" p q)))
          (declare (type u32 m p q y))
          (setq h (+ h (the s64 m)) sum (if (= sum +grv-none+) y (grv "fadd" sum y))))))
    (setq *gw-l* 0 *gw-h* h)
    (the u32 (if (= sum +grv-none+) (gw-const 0) sum))))

(defun gw-bitwise (x op)
  "X the bitwise OP of its operands: 0 and, 1 or, 2 xor. By a constant, or a choice of them, by its mask; two words by the
   bits that both can have, eight at most: their sum less those once, or twice, taken off first, as the sum alone can pass
   the limit"
  (declare (type u32 x op))
  (let* ((a (grv-arg-of x 0)) (b (grv-arg-of x 1)) (y (gw-choice a b op)))
    (declare (type u32 a b y))
    (when (= y +grv-none+) (setq y (gw-choice b a op)))
    (if (/= y +grv-none+)
        (gw-real x y *gw-l* *gw-h*)
        (let* ((bits (logand (wrap 32 (lognot (gw-zeros a))) (wrap 32 (lognot (gw-zeros b))))) (p (grv-whole-number a)) (l *gw-l*) (h *gw-h*)
               (q (grv-whole-number b)) (l2 *gw-l*) (h2 *gw-h*))
          (declare (type u32 bits p q) (type s64 l h l2 h2))
          (if (> (logcount bits) 8)
              (gw-keep x (gw-refuse +grv-whole-r-kind+ x) 0 0)
              (let* ((both (gw-shared a b bits)) (bh *gw-h*))
                (declare (type u32 both) (type s64 bh))
                (cond ((= op 0) (gw-real x both 0 bh))
                      ((= bits 0) (gw-real x (grv "fadd" p q) (+ l l2) (+ h h2)))
                      ;; from the one that is never below zero
                      ((= op 1) (gw-real x (if (>= l2 0) (grv "fadd" p (grv "fsub" q both)) (grv "fadd" q (grv "fsub" p both)))
                                         (- (+ l l2) bh) (+ h h2)))
                      (t (gw-real x (grv "fadd" (grv "fsub" p both) (grv "fsub" q both)) (- (+ l l2) (* 2 bh)) (+ h h2))))))))))

;;; ---- division by a constant

(defun gw-over (c towards-zero)
  "1 / C as a float, to the nearest or TOWARDS-ZERO (1)"
  (declare (type u32 c towards-zero))
  (let ((d (int-to-f :f32 :rne c)))
    (declare (type u32 d))
    (grv-node (grv-kind "const") +grv-u32+ (if (= towards-zero 1) (fdiv :f32 :rtz #x3F800000 d) (fdiv :f32 :rne #x3F800000 d)) 0 0 0 0)))

(defun gw-quotient (y hi c)
  "the floor of Y / C, Y a number from 0 to HI, C from 1 to the limit.
   Up to a quarter of the limit, 2^22: the floor of (Y + 1/2) R, R the float next to 1 / C. (Y + 1/2) / C is 1 / 2C or more
   from every whole number; R and the product each err by 2^-24 of it at most, together by less than 1 / 2C there.
   Above it: with R cut off toward zero the product is never above Y / C, and rounding it does not reach the next whole number,
   which is 1 / C or more away and 2^-24 of Y / C less than that. It is at most 3 / C below, so its floor is the quotient or one
   less, and what is left of Y, exact, says which. How a host breaks a tie does not matter"
  (declare (type u32 y c) (type s64 hi))
  (cond ((< hi (the s64 c)) (grv "const" :imm 0))
        ((= (logand c (- c 1)) 0) (gw-down y (- (integer-length c) 1)))
        ((< hi (ash *gw-limit* -2)) (grv "ffloor" (grv "fmul" (grv "fadd" y (grv "const" :imm #x3F000000)) (gw-over c 0))))
        (t (let* ((k (gw-const (the s64 c))) (q (grv "ffloor" (grv "fmul" y (gw-over c 1)))) (rest (grv "fsub" y (grv "fmul" q k))))
             (declare (type u32 k q rest))
             (grv "fadd" q (grv "select" (grv "fle" k rest) (gw-const 1) (grv "const" :imm 0)))))))

(defun gw-divide (x signed remainder)
  "X its first operand by its second, a constant, SIGNED or not: the quotient, or the REMAINDER with the first one's sign"
  (declare (type u32 x signed remainder))
  (let* ((b (grv-arg-of x 1)) (y (grv-whole-number (grv-arg-of x 0))) (lo *gw-l*) (hi *gw-h*) (word (wrap 32 (grv-imm-of b)))
         (below (if (and (= signed 1) (logbitp 31 word)) 1 0)) (c (if (= below 1) (wrap 32 (- word)) word)) (zero (grv "const" :imm 0)))
    (declare (type u32 b y word below c zero) (type s64 lo hi))
    (cond ((or (not (grv-const-p b)) (= c 0)) (gw-keep x (gw-refuse +grv-whole-r-kind+ x) 0 0))
          ((and (= signed 0) (< lo 0)) (gw-keep x (gw-refuse +grv-whole-r-sign+ x) 0 0))
          ;; more than any number here: nothing goes into it
          ((> (the s64 c) *gw-limit*) (if (= remainder 1) (gw-keep x y lo hi) (gw-keep x zero 0 0)))
          (t
           (let* ((most (max hi (- lo))) (minus (if (< lo 0) (gw-below y lo) +grv-none+))
                  (size (cond ((>= lo 0) y) ((<= hi 0) (grv "fsub" zero y)) (t (grv "select" minus (grv "fsub" zero y) y))))
                  (q (gw-quotient size most c)) (l 0) (h 0))
             (declare (type u32 minus size q) (type s64 most l h))
             (setq l (- (floor (max 0 (- lo)) (the s64 c))) h (floor (max 0 hi) (the s64 c)))
             (cond ((= remainder 1)
                    (let ((r (grv "fsub" size (grv "fmul" q (gw-const (the s64 c))))) (top (- (the s64 c) 1)))
                      (declare (type u32 r) (type s64 top))
                      (cond ((>= lo 0) (gw-keep x r 0 (min hi top)))
                            (t (gw-keep x (if (<= hi 0) (grv "fsub" zero r) (grv "select" minus (grv "fsub" zero r) r))
                                        (max lo (- top)) (if (<= hi 0) 0 (min hi top)))))))
                   ;; below zero when one of the two is
                   ((>= lo 0) (if (= below 1) (gw-keep x (grv "fsub" zero q) (- h) 0) (gw-keep x q 0 h)))
                   ((<= hi 0) (if (= below 1) (gw-keep x q 0 (- l)) (gw-keep x (grv "fsub" zero q) l 0)))
                   (t (let ((n (grv "fsub" zero q)))
                        (declare (type u32 n))
                        (if (= below 1) (gw-keep x (grv "select" minus q n) (- h) (- l)) (gw-keep x (grv "select" minus n q) l h))))))))))

(defun grv-whole-number (x)
  (declare (type u32 x))
  (let ((made (aref *gw-number* x)))
    (declare (type u32 made))
    (when (/= made 0)
      (setq *gw-l* (aref *gw-lo* x) *gw-h* (aref *gw-hi* x))
      (return-from grv-whole-number (- made 1))))
  (let ((k (aref *grv-kind* x)))
    (declare (type u32 k))
    (macrolet ((plain ()
                 `(cond ,@(loop for (name word) in *grv-whole-plain* for place = (position word '(+ - *))
                                when place collect `((= k (grv-kind ,name)) (gw-word x ,place)))
                        (t (gw-keep x (gw-refuse +grv-whole-r-kind+ x) 0 0)))))
      (cond ((= k (grv-kind "const"))
             (let ((v (sext 32 (grv-imm-of x))))
               (declare (type s32 v))
               (if (or (< v (- *gw-limit*)) (> v *gw-limit*))
                   (gw-keep x (gw-refuse +grv-whole-r-range+ x) 0 0)
                   (gw-keep x (gw-const (the s64 v)) (the s64 v) (the s64 v)))))
            ((= k (grv-kind "select"))
             (let* ((c (grv-whole-test (grv-arg-of x 0))) (a (grv-whole-number (grv-arg-of x 1))) (l *gw-l*) (h *gw-h*)
                    (b (grv-whole-number (grv-arg-of x 2))))
               (declare (type u32 c a b) (type s64 l h))
               (gw-keep x (grv "select" c a b) (min l *gw-l*) (max h *gw-h*))))
            ((= k (grv-kind "and")) (gw-bitwise x 0))
            ((= k (grv-kind "or")) (gw-bitwise x 1))
            ((= k (grv-kind "xor")) (gw-bitwise x 2))
            ((= k (grv-kind "not"))
             (let* ((a (grv-whole-number (grv-arg-of x 0))) (l *gw-l*) (h *gw-h*))
               (declare (type u32 a) (type s64 l h))
               (gw-real x (grv "fsub" (gw-const -1) a) (- -1 h) (- -1 l))))
            ((= k (grv-kind "udiv")) (gw-divide x 0 0)) ((= k (grv-kind "urem")) (gw-divide x 0 1))
            ((= k (grv-kind "sdiv")) (gw-divide x 1 0)) ((= k (grv-kind "srem")) (gw-divide x 1 1))
            ((= k (grv-kind "shl")) (gw-shift x (grv-arg-of x 0) (grv-arg-of x 1) 0))
            ((= k (grv-kind "asr")) (gw-shift x (grv-arg-of x 0) (grv-arg-of x 1) 1))
            ((= k (grv-kind "shr"))
             (let* ((b (grv-arg-of x 1)) (y (grv-whole-number (grv-arg-of x 0))) (lo *gw-l*) (hi *gw-h*))
               (declare (type u32 b y) (type s64 lo hi))
               (cond ((>= lo 0) (gw-shift x (grv-arg-of x 0) b 1))
                     ;; below zero it is 2^32 more without its sign, of which 2^(32 - K) is left
                     ((and (grv-const-p b) (>= (grv-imm-of b) 1) (<= (grv-imm-of b) 31))
                      (let* ((n (grv-imm-of b)) (more (ash 1 (- 32 n))))
                        (declare (type u32 n) (type s64 more))
                        (if (> more *gw-limit*)
                            (gw-keep x (gw-refuse +grv-whole-r-sign+ x) 0 0)
                            (gw-keep x (grv "fadd" (gw-down y (the s32 n)) (grv "select" (gw-below y lo) (gw-const more) (grv "const" :imm 0)))
                                     (if (< hi 0) (+ (ash lo (- n)) more) (min 0 (ash hi (- n)))) (max (- more 1) (ash hi (- n)))))))
                     (t (gw-keep x (gw-refuse +grv-whole-r-sign+ x) 0 0)))))
            (t (plain))))))

;;; ---- floats and tests, with numbers inside

(defun gw-again (x)
  "the node X on its operands, each rewritten"
  (declare (type u32 x))
  (let* ((n (aref *grv-nargs* x)) (a 0) (b 0) (c 0))
    (declare (type u32 n a b c))
    (when (> n 0) (setq a (grv-whole-float (grv-arg-of x 0))))
    (when (> n 1) (setq b (grv-whole-float (grv-arg-of x 1))))
    (when (> n 2) (setq c (grv-whole-float (grv-arg-of x 2))))
    (grv-node (aref *grv-kind* x) (aref *grv-type* x) (aref *grv-imm* x) a b c n)))

(defun gw-minus-zero-p (y fuel)
  "can the number 0 be -0 in the float node Y? Only a product with a number below zero makes one; a sum with anything else
   loses it. True where the walk of FUEL steps does not say"
  (declare (type u32 y fuel))
  (let ((k (aref *grv-kind* y)))
    (declare (type u32 k))
    (flet ((in (i) (declare (type u32 i)) (gw-minus-zero-p (grv-arg-of y i) (- fuel 1))))
      (cond ((= fuel 0) t)
            ;; a product of two constants is one already
            ((= k (grv-kind "const")) (= (grv-imm-of y) #x80000000))
            ((= k (grv-kind "fmul"))
             (let ((c (grv-arg-of y 1)))
               (declare (type u32 c))
               ;; by a constant above zero, as a shift's, 0 keeps its sign
               (or (not (grv-const-p c)) (= (grv-imm-of c) 0) (logbitp 31 (grv-imm-of c)) (in 0))))
            ((or (= k (grv-kind "ffloor")) (= k (grv-kind "fsub"))) (in 0))
            ((= k (grv-kind "fadd")) (and (in 0) (in 1)))
            ((= k (grv-kind "select")) (or (in 1) (in 2)))
            (t nil)))))

(defun grv-whole-float (x)
  (declare (type u32 x))
  (when (= (aref *grv-type* x) +grv-bool+) (return-from grv-whole-float (grv-whole-test x)))
  (when (/= (aref *gw-float* x) 0) (return-from grv-whole-float (- (aref *gw-float* x) 1)))
  (let* ((k (aref *grv-kind* x)) (r x))
    (declare (type u32 k r))
    (macrolet ((float-p () `(or ,@(loop for n in *grv-whole-floats* collect `(= k (grv-kind ,n))))))
      (cond ((or (= k (grv-kind "const")) (= k (grv-kind "input")) (= k (grv-kind "cbank")) (= k (grv-kind "param"))) nil)
            ((or (float-p) (= k (grv-kind "select"))) (setq r (gw-again x)))
            ((or (= k (grv-kind "u2f")) (= k (grv-kind "i2f")))
             (setq r (grv-whole-number (grv-arg-of x 0)))
             (when (and (= k (grv-kind "u2f")) (< *gw-l* 0)) (setq r (gw-refuse +grv-whole-r-sign+ x)))
             ;; a number has one 0, and a float made of it is +0
             (when (and (<= *gw-l* 0) (>= *gw-h* 0) (gw-minus-zero-p r 12)) (setq r (grv "fadd" r (grv "const" :imm 0)))))
            (t (setq r (gw-refuse +grv-whole-r-kind+ x)))))
    (setf (aref *gw-float* x) (+ r 1))
    r))

(defun gw-below (y lo)
  "is the number Y, LO or more, below zero? A bool node, or +GRV-NONE+ when it never is"
  (declare (type u32 y) (type s64 lo))
  (if (< lo 0) (grv "flt" y (grv "const" :imm 0)) +grv-none+))

(defun gw-turned (test by)
  "TEST, turned over where the bool BY holds"
  (declare (type u32 test by))
  (if (= by +grv-none+) test (grv "bxor" test by)))

(defun grv-whole-test (x)
  (declare (type u32 x))
  (when (/= (aref *gw-float* x) 0) (return-from grv-whole-test (- (aref *gw-float* x) 1)))
  (let* ((k (aref *grv-kind* x)) (r x))
    (declare (type u32 k r))
    (macrolet ((plain ()
                 `(cond ,@(loop for (name word reading) in *grv-whole-plain*
                                when (member word '(< <= = /=))
                                  collect `((= k (grv-kind ,name))
                                            (let* ((a (grv-whole-number (grv-arg-of x 0))) (al *gw-l*) (b (grv-whole-number (grv-arg-of x 1))) (bl *gw-l*))
                                              (declare (type u32 a b) (type s64 al bl) (ignorable al bl))
                                              (setq r (grv ,(second (assoc word *grv-whole-words*)) a b))
                                              ;; without a sign a number below zero is above all others
                                              ,@(when (eq reading :unsigned)
                                                  '((setq r (gw-turned (gw-turned r (gw-below a al)) (gw-below b bl))))))))
                        (t (setq r (gw-again x))))))
      (if (= k (grv-kind "const")) nil (plain)))
    (setf (aref *gw-float* x) (+ r 1))
    r))
