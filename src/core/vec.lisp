;;;; vec.lisp - 128-bit vector values and their lanes.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A vector register value is a v128, an (unsigned-byte 128); a v256 (a ymm)
;;;; and a v512 (a zmm, ctil's <prefix>_u512) are the wider classes, integers
;;;; as wide: their bit operations are also the GF(2) maps a solver reads
;;;; (LOGXOR is addition, LOGAND with a constant a projection). Lanes are
;;;; numbered big-endian, as both Cell manuals do: lane 0 of width w is the
;;;; most significant w bits. Lane-wise operations are written with VMAP or
;;;; VLANES: those are the canonical forms that a selector matches against host
;;;; vector operations (src/isel), and VMAP does a map on all lanes at once in
;;;; the C where it can, so write a lane-wise operation with them rather than
;;;; with hand-made shifts.

(in-package :core)

(deftype v128 () '(unsigned-byte 128))
(deftype v256 () '(unsigned-byte 256))
(deftype v512 () '(unsigned-byte 512))

;; lane i (0 = most significant) of width w of the v128 v
(defmacro lane (w v i)
  `(ldb (byte ,w (* ,w (- ,(1- (floor 128 w)) ,i))) ,v))

;; v with lane i of width w replaced by x (truncated to w bits)
(defmacro set-lane (w v i x)
  `(dpb ,x (byte ,w (* ,w (- ,(1- (floor 128 w)) ,i))) ,v))

;; (vlanes w (i) expr): the v128 whose lane i (width w) is (wrap w expr)
(defmacro vlanes (w (i) expr)
  `(logior ,@(loop for k below (floor 128 w)
                   collect `(ash (ldb (byte ,w 0) (let ((,i ,k)) (declare (ignorable ,i)) ,expr))
                                 ,(* w (- (floor 128 w) 1 k))))))

;; (vmap w (lambda (a b ...) expr) va vb ...): apply expr lane-wise; each
;; argument is bound to the lane value as (unsigned-byte w)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun lanes-at-once (w body vars)
    "BODY, a lane of W bits over the lane variables of VARS ((lane . vector) ...), for all lanes of a v128 together, as
     sums, logic and constant shifts of 128 bits, no lane taken out [LAMPORT75]; nil when a form of it has no such
     spelling here (a product, a shift by a count, a call).
     Two kinds of 128-bit value, and each step keeps to them, so a body is right as its steps are, whatever it is made
     of (tests/isel/lanesatonce.lisp proves each step for every operand): LANE's holds each lane's value; TEST's holds
     a test of each lane in the lane's top bit, 0 beside it. A sum keeps the lanes' top bits apart, so that no carry
     and no borrow leaves its lane"
    (let* ((ones (1- (ash 1 128))) (top (1- w)))
      (labels ((splat (k) (loop for at from 0 below 128 by w sum (ash (ldb (byte w 0) k) at)))
               (high () (splat (ash 1 top)))
               (low () (splat (1- (ash 1 top))))
               (none () (return-from lanes-at-once nil))
               (named (x fn)            ; X computed once: FN's form over its name
                 (if (atom x) (funcall fn x)
                     (let ((v (gensym "L"))) `(let ((,v ,x)) (declare (type (unsigned-byte 128) ,v)) ,(funcall fn v)))))
               (tops (x) `(logand ,x ,(high)))
               (flip (x) `(logxor ,x ,(high)))
               (spread (x)              ; a test as lanes of all ones and of 0
                 (named x (lambda (x) `(logior ,x (wrap 128 (- ,x (ash ,x ,(- top))))))))
               (add (a b)
                 (named a (lambda (a) (named b (lambda (b) `(logxor (wrap 128 (+ (logand ,a ,(low)) (logand ,b ,(low)))) ,(tops `(logxor ,a ,b))))))))
               (sub (a b)
                 (named a (lambda (a) (named b (lambda (b) `(logxor (wrap 128 (- (logior ,a ,(high)) (logand ,b ,(low)))) ,(tops `(logxor ,a ,b ,ones))))))))
               (above (a b)             ; A > B, unsigned: the borrow of B - A
                 (named a (lambda (a)
                            (named b (lambda (b)
                                       (named (sub b a) (lambda (d) (tops `(logior (logand ,a (logxor ,b ,ones)) (logand (logior ,a (logxor ,b ,ones)) ,d))))))))))
               (nonzero (x) (named x (lambda (x) (tops `(logior ,x (wrap 128 (+ (logand ,x ,(low)) ,(low))))))))
               (differ (a b) (nonzero (cond ((eql b 0) (lane a)) ((eql a 0) (lane b)) (t `(logxor ,(lane a) ,(lane b))))))
               (down (x k) `(logand (ash ,x ,(- k)) ,(splat (1- (ash 1 (- w k))))))
               (signed-p (x) (and (consp x) (eq (car x) 'sext) (eql (second x) w)))
               (lane (x)                ; a value of 0 to 2^W - 1
                 (cond ((integerp x) (if (<= 0 x (1- (ash 1 w))) (splat x) (none)))
                       ((atom x) (or (cdr (assoc x vars)) (none)))
                       (t (case (car x)
                            ((logand logior logxor) (cons (car x) (mapcar #'lane (cdr x))))
                            (if (choice (spread (test (second x))) (third x) (fourth x)))
                            (wrap (cond ((eql (second x) w) (cut (third x)))
                                        ((and (integerp (second x)) (< 0 (second x) w)) `(logand ,(cut (third x)) ,(splat (1- (ash 1 (second x))))))
                                        (t (none))))
                            (ash (if (and (integerp (third x)) (< (- w) (third x) 0)) (down (lane (second x)) (- (third x))) (none)))
                            (t (none))))))
               (choice (m a b)
                 (cond ((and (eql a (1- (ash 1 w))) (eql b 0)) m)
                       ((and (eql a 0) (eql b (1- (ash 1 w)))) `(logxor ,m ,ones))
                       ((eql b 0) `(logand ,m ,(lane a)))
                       ((eql a 0) `(logand (logxor ,m ,ones) ,(lane b)))
                       (t (named (lane b) (lambda (b) `(logxor ,b (logand ,m (logxor ,(lane a) ,b))))))))
               (cut (x)                 ; any value, modulo 2^W
                 (cond ((integerp x) (splat x))
                       ((atom x) (lane x))
                       (t (case (car x)
                            (+ (reduce #'add (mapcar #'cut (cdr x))))
                            (- (if (cddr x) (reduce #'sub (mapcar #'cut (cdr x))) (sub 0 (cut (second x)))))
                            (lognot `(logxor ,(cut (second x)) ,ones))
                            (sext (if (signed-p x) (cut (third x)) (none)))
                            (ash (let ((k (third x)))
                                   (cond ((not (integerp k)) (none))
                                         ((<= 0 k top) `(ash (logand ,(cut (second x)) ,(splat (1- (ash 1 (- w k))))) ,k))
                                         ((and (signed-p (second x)) (< (- w) k 0)) ; the sign over the K bits left free
                                          (named (cut (third (second x)))
                                                 (lambda (v) `(logior ,(down v (- k)) (logand ,(spread (tops v)) ,(splat (- (ash 1 w) (ash 1 (+ w k)))))))))
                                         (t (lane x)))))
                            (t (lane x))))))
               (order (a b)             ; the test A > B
                 (flet ((side (x) (cond ((signed-p x) (flip (cut (third x)))) ((and (integerp x) (<= (- (ash 1 top)) x (1- (ash 1 top)))) (flip (splat x))) (t (none)))))
                   (if (or (signed-p a) (signed-p b)) (above (side a) (side b)) (above (lane a) (lane b)))))
               (test (x)
                 (if (atom x) (none)
                     (case (car x)
                       (> (order (second x) (third x)))
                       (< (order (third x) (second x)))
                       (<= (flip (order (second x) (third x))))
                       (>= (flip (order (third x) (second x))))
                       (/= (differ (second x) (third x)))
                       (= (flip (differ (second x) (third x))))
                       (logbitp (if (and (integerp (second x)) (<= 0 (second x) top)) `(ash (logand ,(lane (third x)) ,(splat (ash 1 (second x)))) ,(- top (second x))) (none)))
                       (not (flip (test (second x))))
                       (and (if (cdr x) (cons 'logand (mapcar #'test (cdr x))) (none)))
                       (or (if (cdr x) (cons 'logior (mapcar #'test (cdr x))) (none)))
                       (t (none))))))
        (lane body)))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun lanes-one-by-one (w fn vectors)
    "what (vmap W FN VECTORS...) is: each lane of the vectors taken out, FN's body on them, its value put back. The
     prover reads a lane map so, whatever VMAP makes of it"
    (let ((vars (loop for v in vectors collect (gensym "V"))) (i (gensym "I")))
      `(let ,(mapcar #'list vars vectors)
         (vlanes ,w (,i)
           (let ,(mapcar (lambda (p v) `(,p (lane ,w ,v ,i))) (cadr fn) vars)
             (declare (type (unsigned-byte ,w) ,@(cadr fn)))
             ,@(cddr fn)))))))

;; Lanes of 8 and of 16 bits are taken together where they can be; those of 32 and of 64 are quicker one by one, as a C
;; compiler vectorizes four or two of them itself.
(defmacro vmap (w fn &rest vectors)
  (unless (and (consp fn) (eq (car fn) 'lambda))
    (error "VMAP wants a literal (lambda ...), got ~S" fn))
  (let* ((vars (loop for v in vectors collect (gensym "V")))
         (all (and (member w '(8 16)) (= (length fn) 3) (lanes-at-once w (third fn) (mapcar #'cons (cadr fn) vars)))))
    (if all
        `(let ,(mapcar #'list vars vectors) (declare (type (unsigned-byte 128) ,@vars) (ignorable ,@vars)) ,all)
        (lanes-one-by-one w fn vectors))))

;; splat: x in every lane of width w
(defmacro vsplat (w x)
  (let ((v (gensym "V")) (i (gensym "I")))
    `(let ((,v ,x)) (vlanes ,w (,i) ,v))))

;;; ---- the lane numbering (docs/norm.md, topic 5) ----------------------------------
;;;
;;; The canonical numbering is LSB-0: lane 0 is the least significant W
;;; bits, as the core numbers bits, whatever the vector's total width (128,
;;; 256, a 64-bit half). Big-endian element numbering (PowerPC VMX, the SPU,
;;; the kit's SPIR-V composites) is a view of it with the total width given.
;;; LANE, SET-LANE and VLANES above number big-endian: deprecated spellings
;;; of the -BE forms, until every ISA spells its lanes with -LE or -BE; then
;;; they become the canonical names.

;; lane i (LSB-0) of width w of v
(defmacro lane-le (w v i) `(ldb (byte ,w (* ,w ,i)) ,v))

;; v with lane i (LSB-0) of width w replaced by x (truncated to w bits)
(defmacro set-lane-le (w v i x) `(dpb ,x (byte ,w (* ,w ,i)) ,v))

;; (vlanes-le w n (i) expr): the n-lane vector whose lane i (LSB-0) is (wrap w expr)
(defmacro vlanes-le (w n (i) expr)
  `(logior ,@(loop for k below n
                   collect `(ash (ldb (byte ,w 0) (let ((,i ,k)) (declare (ignorable ,i)) ,expr))
                                 ,(* w k)))))

;; element i of width w, numbered from the most significant, of a TOTAL-bit v
(defmacro lane-be (w v i &optional (total 128))
  `(lane-le ,w ,v (- ,(1- (floor total w)) ,i)))

(defmacro set-lane-be (w v i x &optional (total 128))
  `(set-lane-le ,w ,v (- ,(1- (floor total w)) ,i) ,x))

;; (vlanes-be w (i) expr &optional total): element i (from the most significant) is (wrap w expr)
(defmacro vlanes-be (w (i) expr &optional (total 128))
  (let ((n (floor total w)) (k (gensym "K")))
    `(vlanes-le ,w ,n (,k) (let ((,i (- ,(1- n) ,k))) (declare (ignorable ,i)) ,expr))))

(defmacro gather-bits (w v)
  "the low bits of the W-bit lanes of V as one number, element 0 (big-endian numbering) its top bit: one term a
   lane, so that a translator reads it as a value of the lanes"
  (let ((x (gensym "X")) (n (floor 128 w)))
    `(let ((,x ,v))
       (logior ,@(loop for i below n collect `(ash (bit-at (lane-be ,w ,x ,i) 0) ,(- n 1 i)))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vext-form (kind v w x h)
    "Expression widening the 128/W lanes of width V from slice H of X to width W (KIND :z or :s)."
    (let* ((n (floor 128 w))
           (s (if (eql h 0) x `(ash ,x ,(- (* h n v)))))
           (acc 0))
      (dotimes (k n)
        (let* ((elt (if (= k 0) (if (eq kind :s) s `(wrap ,v ,s)) `(bit-field ,s ,(* k v) ,v)))
               (ext (if (eq kind :s) `(sext ,v ,elt) elt)))
          (setq acc `(dpb ,ext (byte ,w ,(* k w)) ,acc))))
      `(wrap 128 (dpb ,acc (byte 128 0) 0))))

  (defun lane-sub-kind (v w js)
    "Classify narrower sub-lane index list JS (V -> W): (:packed . off), (:half . h), or nil."
    (let ((n (floor 128 w)))
      (when (and (< v w) (zerop (mod w v)) (= (length js) n) (every #'integerp js))
        (let ((off (mod (* (first js) v) w))
              (h (and (zerop (mod (first js) n)) (floor (first js) n))))
          (cond ((loop for j in js for k from 0
                       always (and (= (floor (* j v) w) k) (= (mod (* j v) w) off)))
                 (cons :packed off))
                ((and h (<= 0 h) (<= (* (1+ h) n v) 128)
                      (loop for j in js for k from 0 always (= j (+ k (* h n)))))
                 (cons :half h)))))))

  (defun iota-p (a w)
    "-> :be or :le when A is the 128-bit vector of lane indices of width W in that numbering"
    (let ((n (floor 128 w)) (be 0) (le 0))
      (dotimes (k n) (setq be (logior be (ash k (* w (- n 1 k)))) le (logior le (ash k (* w k)))))
      (cond ((eql a be) :be) ((eql a le) :le) (t nil))))

  (defun lane-as-field (x)
    "X, a lane at a constant index ((lane-le 32 R 3)), as the bit field it is; X itself otherwise"
    (if (and (consp x) (eq (car x) 'lane-le) (integerp (second x)) (integerp (fourth x)))
        `(bit-field ,(third x) ,(* (second x) (fourth x)) ,(second x))
        x))

  (defun explicit-conditions (form)
    "(if TEST a b) as (if (= (b2i TEST) 1) a b), recursively, preserving DAG sharing and EQ identity"
    (let ((memo (make-hash-table :test 'eq)))
      (labels ((walk (x)
                 (cond ((atom x) x)
                       ((eq (car x) 'quote) x)
                       (t (multiple-value-bind (hit found) (gethash x memo)
                            (if found hit
                                (setf (gethash x memo)
                                      (if (and (eq (car x) 'if) (= (length x) 4)
                                               (not (and (consp (second x)) (eq (car (second x)) '=)
                                                         (eql (third (second x)) 1))))
                                          (list 'if (list '= (list 'b2i (walk (second x))) 1)
                                                (walk (third x)) (walk (fourth x)))
                                          (let ((new (mapcar #'walk x)))
                                            (if (every #'eq new x) x new))))))))))
        (walk form))))

  (defun pack-dpb-lanes (w lanes)
    "Build (wrap 128 (dpb l0 (byte w 0) ... 0)) from LANES of width W."
    (let ((acc 0))
      (loop for l in (reverse lanes)
            for off from (* w (1- (length lanes))) downto 0 by w
            do (setq acc `(dpb ,l (byte ,w ,off) ,acc)))
      `(wrap 128 ,acc)))

  (defun collect-add-terms (x)
    "Flatten nested W-bit additions in X into a list of summands."
    (let ((u (if (and (consp x) (eq (car x) 'wrap) (= (length x) 3)) (third x) x)))
      (if (and (consp u) (eq (car u) '+))
          (mapcan #'collect-add-terms (cdr u))
          (list x))))

  (defun pass-through-lane-of (x)
    "the value whose lane X passes through at its own place, (ash (wrap w (ash v (- s))) s) or, at place 0,
     (wrap w v), or a bit-field lane (bit-field v ...) / (ash (bit-field v ...) s): its V; else nil"
    (cond ((and (consp x) (eq (car x) 'ash) (= (length x) 3) (integerp (third x)) (>= (third x) 0))
           (let ((y (second x)) (s (third x)))
             (cond ((and (consp y) (eq (car y) 'bit-field) (= (length y) 4)) (second y))
                   ((and (consp y) (eq (car y) 'wrap) (= (length y) 3) (integerp (second y)))
                    (let ((z (third y)))
                      (cond ((and (consp z) (eq (car z) 'ash) (= (length z) 3) (eql (third z) (- s))) (second z))
                            ((= s 0) z)))))))
          ((and (consp x) (eq (car x) 'bit-field) (= (length x) 4)) (second x))
          ((and (consp x) (eq (car x) 'wrap) (= (length x) 3) (integerp (second x))) (third x))))

  (defun pass-through-lanes-p (args)
    "do two or more of ARGS (an OR's operands) pass lanes of one value through at their own place
     (PASS-THROUGH-LANE-OF)?"
    (let ((vs (remove nil (mapcar #'pass-through-lane-of args))))
      (loop for (v . rest) on vs thereis (member v rest :test #'equal))))

  (defun lane-slice-form (v w k)
    "Canonical W-bit slice of lane K of vector V."
    (if (= k 0) `(wrap ,w ,v) `(bit-field ,v ,(* w k) ,w)))

  (defun normalize-packed-lane (x &optional (lane-w 32) uwidth-fn)
    "Normalize bit-extract, rotate, and multi-arg XOR subterms into canonical form."
    (cond ((atom x) x)
          ((and (eq (car x) 'rotr) (= (length x) 4) (integerp (second x)) (integerp (fourth x)))
           (let* ((w (second x)) (nx (normalize-packed-lane `(wrap ,w ,(third x)) lane-w uwidth-fn)) (k (mod (fourth x) w)))
             `(wrap ,w (logior (ash ,nx ,(- k)) (ash ,nx ,(- w k))))))
          ((and (eq (car x) 'logxor) (> (length x) 3))
           (reduce (lambda (a b) `(logxor ,a ,b))
                   (mapcar (lambda (c) (normalize-packed-lane c lane-w uwidth-fn)) (cdr x))))
          ((and (eq (car x) 'wrap) (= (length x) 3) (eql (second x) lane-w))
           (let ((inner (third x)))
             (if (and (consp inner) (eq (car inner) 'ash) (= (length inner) 3) (integerp (third inner))
                      (< (third inner) 0) (zerop (mod (- (third inner)) lane-w)) (< (- (third inner)) 128))
                 `(bit-field ,(normalize-packed-lane (second inner) lane-w uwidth-fn) ,(- (third inner)) ,lane-w)
                 (let ((nx (normalize-packed-lane inner lane-w uwidth-fn)))
                   (if (and (consp nx) (member (car nx) '(wrap bit-field)))
                       nx
                       `(wrap ,lane-w ,nx))))))
          ((and (eq (car x) 'ash) (= (length x) 3) (integerp (third x))
                (< (third x) 0) (zerop (mod (- (third x)) lane-w)) (< (- (third x)) 128)
                uwidth-fn (let ((u (funcall uwidth-fn (second x)))) (and u (<= u (+ (- (third x)) lane-w)))))
           `(bit-field ,(normalize-packed-lane (second x) lane-w uwidth-fn) ,(- (third x)) ,lane-w))
          ((and (eq (car x) 'lane-le) (= (length x) 4) (integerp (second x)) (integerp (fourth x)))
           (lane-slice-form (normalize-packed-lane (third x) lane-w uwidth-fn) (second x) (fourth x)))
          (t (cons (car x) (mapcar (lambda (c) (normalize-packed-lane c lane-w uwidth-fn)) (cdr x))))))

  (defun guard-fixed-fields (guards field-widths)
    "Alist ((field . int-value) ...) for every (= f k) or (eql f 'k) in GUARDS where f is in FIELD-WIDTHS."
    (loop for g in guards
          when (and (consp g) (member (car g) '(= eql)) (= (length g) 3) (symbolp (second g))
                    (assoc (second g) field-widths)
                    (let ((k (third g))) (or (integerp k) (and (consp k) (eq (car k) 'quote) (integerp (second k))))))
            collect (cons (second g) (let ((k (third g))) (if (consp k) (second k) k)))))

  (defun subst-guard-fields (expr guards field-widths field-value-fn)
    "Substitute all guard-fixed fields from GUARDS into EXPR via FIELD-VALUE-FN."
    (reduce (lambda (y fk) (funcall field-value-fn y (car fk) (cdr fk)))
            (guard-fixed-fields guards field-widths)
            :initial-value expr))

  (defun lane-index-mask-form (w idx uwidth-fn static-p-fn)
    "Index IDX wrapped to the lane-count bits of width W in a 128-bit vector when IDX is a non-constant
     static expression whose unsigned width fits in those bits; nil otherwise."
    (when (and (member w '(8 16 32 64)) (not (integerp idx)) (funcall static-p-fn idx))
      (let ((k (integer-length (1- (floor 128 w))))
            (uw (funcall uwidth-fn idx)))
        (when (and uw (<= uw k))
          (if (= k 1) `(bit-at ,idx 0) `(wrap ,k ,idx))))))

  (defun lane-insert-dpb-form (expr uwidth-fn static-p-fn)
    "128-bit DPB spelling of (wrap 128 (set-lane-le w vec idx val)) or (set-lane-le w vec idx val)
     with a non-constant static lane index IDX that fits in 128/w lanes; nil otherwise."
    (let ((inner (if (and (consp expr) (eq (car expr) 'wrap) (= (length expr) 3) (eql (second expr) 128))
                     (third expr) expr)))
      (when (and (consp inner) (eq (car inner) 'set-lane-le) (= (length inner) 5))
        (let* ((w (second inner)) (vec (third inner)) (idx (fourth inner)) (val (fifth inner))
               (iw (lane-index-mask-form w idx uwidth-fn static-p-fn)))
          (when iw
            (let ((vw (cond ((< w 64) `(wrap ,w ,val))
                            ((and (consp val) (eq (car val) 'wrap) (= (length val) 3) (eql (second val) 64))
                             (third val))
                            (t val))))
              `(wrap 128 (dpb ,vw (byte ,w (* ,w ,iw)) ,vec))))))))

  (defun lane-extract-shift-form (expr uwidth-fn static-p-fn)
    "Shift-and-mask spelling of (lane-le w vec idx) with a non-constant static lane index IDX that fits
     in 128/w lanes; nil otherwise."
    (when (and (consp expr) (eq (car expr) 'lane-le) (= (length expr) 4))
      (let* ((w (second expr)) (vec (third expr)) (idx (fourth expr))
             (iw (lane-index-mask-form w idx uwidth-fn static-p-fn)))
        (when iw
          `(logand (ash ,vec (- (* ,iw ,w))) ,(1- (ash 1 w)))))))

  (defun byte-concat-shift-form (expr uwidth-fn static-p-fn)
    "Shift-of-concatenation spelling of a byte VMAP (or its 64-bit low half) that extracts
     contiguous bytes starting at a static offset S from two vectors A and B; nil otherwise."
    (let* ((half (and (consp expr) (eq (car expr) 'wrap) (= (length expr) 3) (eql (second expr) 64)))
           (m (if half (third expr) expr))
           (want-n (if half 8 16)))
      (when (and (consp m) (eq (car m) 'vmap) (= (length m) 4) (eql (second m) 8)
                 (consp (third m)) (eq (car (third m)) 'lambda) (= (length (second (third m))) 1)
                 (eql (fourth m) #x0F0E0D0C0B0A09080706050403020100))
        (let* ((l (first (second (third m))))
               (raw (let-inline (third (third m))))
               (b (loop with x = raw
                        while (and (consp x) (eq (car x) 'wrap) (= (length x) 3) (eql (second x) 8))
                        do (setq x (third x))
                        finally (return x))))
          (when (and (consp b) (eq (car b) 'if) (= (length b) 4)
                     (consp (second b)) (eq (car (second b)) '<) (= (length (second b)) 3)
                     (eql (third (second b)) want-n))
            (let* ((sum (second (second b)))
                   (s (cond ((eq sum l) 0)
                            ((and (consp sum) (eq (car sum) '+) (= (length sum) 3) (eq (second sum) l)) (third sum))
                            ((and (consp sum) (eq (car sum) '+) (= (length sum) 3) (eq (third sum) l)) (second sum))
                            (t :no)))
                   (t1 (third b)) (t2 (fourth b)))
              (when (and (not (eq s :no))
                         (or (integerp s)
                             (and (funcall static-p-fn s)
                                  (let ((uw (funcall uwidth-fn s))) (and uw (<= uw 4)))))
                         (consp t1) (eq (car t1) 'lane-le) (= (length t1) 4) (eql (second t1) 8)
                         (equal (fourth t1) sum)
                         (consp t2) (eq (car t2) 'lane-le) (= (length t2) 4) (eql (second t2) 8)
                         (equal (fourth t2) `(- ,sum ,want-n)))
                (let ((va (third t1)) (vb (third t2)))
                  (if half
                      `(wrap 64 (wrap 128 (ash (logior (ash 0 128)
                                                       (wrap 128 (dpb (wrap 64 ,vb) (byte 64 64)
                                                                      (dpb (wrap 64 ,va) (byte 64 0) 0))))
                                               (- (* ,s 8)))))
                      `(wrap 128 (ash (logior (ash ,vb 128) ,va) (- (* ,s 8)))))))))))))

  (defun guarded-store-parts (expr)
    "When EXPR is a one-sided conditional store (if test store :none) or (if test :none store),
     return (values cond-b2i store-expr); nil otherwise."
    (when (and (consp expr) (eq (car expr) 'if) (= (length expr) 4)
               (or (eq (third expr) :none) (eq (fourth expr) :none))
               (not (and (eq (third expr) :none) (eq (fourth expr) :none))))
      (if (eq (fourth expr) :none)
          (values `(b2i ,(second expr)) (third expr))
          (values `(b2i (not ,(second expr))) (fourth expr)))))

  (defun narrowing-vlanes-vmap (expr &optional (pkg *package*))
    "If EXPR is a 64-bit narrowing (vlanes-le w n (e) body) with w*n = 64 reading
     (lane-le 2w R e), return (values src-vmap w n) where src-vmap computes the
     body in 2w-bit lanes; else nil."
    (let ((expr (if (and (consp expr) (eq (car expr) 'wrap) (eql (second expr) 128))
                    (third expr)
                    expr)))
      (when (and (consp expr) (eq (car expr) 'vlanes-le) (= (length expr) 5)
                 (member (second expr) '(8 16 32)) (integerp (third expr))
                 (= (* (second expr) (third expr)) 64)
                 (consp (fourth expr)) (= (length (fourth expr)) 1)
                 (symbolp (car (fourth expr))))
        (let* ((w (second expr)) (n (third expr)) (e (car (fourth expr)))
               (body (fifth expr)) (w2 (* 2 w)) (regs nil) (params nil))
          (labels ((walk (x)
                     (cond ((eq x e) (values nil nil))
                           ((or (atom x) (eq (car x) 'quote)) (values x t))
                           ((and (eq (car x) 'lane-le) (= (length x) 4) (eql (second x) w2)
                                 (or (eq (fourth x) e) (equal (fourth x) `(+ ,e 0)))
                                 (not (mentions-form-p (third x) e)))
                            (let ((pos (position (third x) regs :test #'equal)))
                              (unless pos
                                (setq pos (length regs))
                                (setq regs (nconc regs (list (third x)))
                                      params (nconc params (list (intern (format nil "%NL~D" pos) pkg)))))
                              (values (nth pos params) t)))
                           (t (let ((args nil))
                                (dolist (a (cdr x) (values (cons (car x) (nreverse args)) t))
                                  (multiple-value-bind (r ok) (walk a)
                                    (unless ok (return-from walk (values nil nil)))
                                    (push r args))))))))
            (multiple-value-bind (rw ok) (walk body)
              (when (and ok regs (<= (length regs) 4))
                (let ((src (if (symbolp rw)
                               (first regs)
                               (let ((inner (if (and (consp rw) (eq (car rw) 'ash) (= (length rw) 3)
                                                     (integerp (third rw)) (<= (- w) (third rw) 0))
                                                (let ((arg (second rw)))
                                                  (when (and (consp arg) (eq (car arg) '+) (= (length arg) 3)
                                                             (consp (second arg)) (member (car (second arg)) '(+ -)))
                                                    (setq arg `(+ (wrap ,w2 ,(second arg)) ,(third arg))))
                                                  `(wrap ,w2 (ash (wrap ,w2 ,arg) ,(third rw))))
                                                (if (and (consp rw) (eq (car rw) 'satu) (eql (second rw) w))
                                                    `(wrap ,w2 (wrap ,w ,rw))
                                                    `(wrap ,w2 ,rw)))))
                                 `(vmap ,w2 (lambda ,params ,inner) ,@regs)))))
                  (values src w n))))))))))

;; (vext kind v w x h): widen the 128/W lanes of width V from slice H of X to width W (:z or :s)
(defmacro vext (kind v w x h) (vext-form kind v w x h))
