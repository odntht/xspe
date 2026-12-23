;;;; grvwhole.lisp - whole numbers held in floats (src/core/grvwhole.lisp): each number and its float, side by side in one graph.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; 1. Random graphs of grv's whole-number kinds on operands of 1 to 16 bits, some below zero: GRVRUN computes a number as
;;;;    grv has it and as the float that GRV-WHOLE-NUMBER gives, on eight lanes, and they have to be the same number. What is
;;;;    refused is counted by its reason; a graph that a float cannot hold must not pass. A float made of the number (I2F) has
;;;;    to be the same bits, +0 for 0. Then again near the limit: operands of up to 24 bits, one of them known to lie below
;;;;    zero, constants and masks around 2^24, and -1 and 0 among the lanes.
;;;; 2. Cases at the limit of 2^24, on both sides of it, and each way of reading a sign.
;;;; 3. Floats and tests with whole numbers inside.

(in-package :isel)

(defvar *wseed* 20261222)
(declaim (type u64 *wseed*))
(defun wany (n)
  (setq *wseed* (ldb (byte 64 0) (+ (* *wseed* 6364136223846793005) 1442695040888963407)))
  (mod (ash *wseed* -24) n))
(defvar *wframe* (make-array 8192 :element-type 'u32 :initial-element 0))
(defvar *wbanks* (make-array 4096 :element-type 'u32 :initial-element 0))
(defun wfloat (v) (int-to-f :f32 :rne v))
(defun wconst (v) (grv-node (grv-kind "const") +grv-u32+ (ldb (byte 32 0) v) 0 0 0 0))
(defun winput (k) (grv-node (grv-kind "input") +grv-u32+ k 0 0 0 0))
(defun wmake (name &rest args)
  (grv-node (grv-kind-number name) (if (eq (grv-kind-prop name :type) :bool) +grv-bool+ +grv-u32+) 0
            (or (first args) 0) (or (second args) 0) (or (third args) 0) (length args)))

(defvar *wnumbers* '((0 1 2 3 7 8 31 255 256 4095 -1 -16) (1 7 15 255 240 #xF0F #xFFFFFFF0 #xFFFFFF) (1 6 255 256 #xF0F))
  "the random graphs' constants, masks, and constants of an OR or XOR")
(defvar *wnear* nil "true: near the limit")
(defun wpick (i) (let ((l (nth i *wnumbers*))) (wconst (nth (wany (length l)) l))))
(defvar *wleaves* nil "((node least greatest) ...): leaf K is input K, and input 32 + K the float that holds it")
(defun wleaf (lo hi)
  "a new operand, LO to HI"
  (let* ((k (length *wleaves*)) (n (if (>= lo 0) (grv "and" (winput k) (wconst (1- (ash 1 (integer-length hi))))) (winput k))))
    (setq *wleaves* (append *wleaves* (list (list n lo hi))))
    n))

(defun wrandom (depth)
  "a node of a random graph; its operands are leaves, constants and such nodes"
  (if (or (= depth 0) (= (wany 5) 0))
      (if (= (wany 4) 0) (wpick 0) (first (nth (wany (length *wleaves*)) *wleaves*)))
      (let ((a (wrandom (1- depth))))
        (case (wany 15)
          ((0 1) (wmake "add" a (wrandom (1- depth)))) ((2 3) (wmake "sub" a (wrandom (1- depth)))) (4 (wmake "mul" a (wrandom (1- depth))))
          (5 (wmake "and" a (wpick 1)))
          (6 (let ((k (lambda () (wpick 2))))
               (wmake (nth (wany 3) '("or" "xor" "and")) a (if (= (wany 2) 0) (funcall k) (wmake "select" (wtest 1) (funcall k) (funcall k))))))
          (7 (if (= (wany 2) 0) (wmake "not" a) (wmake (nth (wany 3) '("or" "xor" "and")) a (wrandom (1- depth))))) (8 (wmake "shl" a (wconst (wany 9)))) (9 (wmake "shr" a (wconst (wany 32)))) (10 (wmake "asr" a (wconst (wany 32))))
          (11 (wmake (if (= (wany 2) 0) "shr" "shl") a (grv "and" (wrandom (1- depth)) (wconst (nth (wany 3) '(3 7 12))))))
          ;; a field of a number that may lie below zero, up to its highest bit
          (12 (let ((n (1+ (wany 30)))) (wmake "and" (wmake "shr" a (wconst n)) (wconst (logand (ash (- #x100000000 (ash 1 (- 31 (wany 3)))) (- n)) #xFFFFFF)))))
          (13 (wmake "and" (wmake "shr" (wconst (wany #x100000000)) (grv "and" (wrandom (1- depth)) (wconst 28))) (wconst 15)))
          (t (wmake "select" (wtest (1- depth)) a (wrandom (1- depth))))))))
(defun wtest (depth)
  (case (wany 9)
    (0 (wmake "band" (wtest (max 0 (1- depth))) (wtest (max 0 (1- depth))))) (1 (wmake "bnot" (wtest (max 0 (1- depth)))))
    (t (wmake (nth (wany 6) '("eq" "ne" "ult" "ule" "slt" "sle")) (wrandom (max 0 (1- depth))) (wrandom (max 0 (1- depth)))))))

(defun wsame (want got)
  "is the float GOT the number that WANT's 32 bits are with a sign? The float is read as a number, not WANT as a float,
   which would round away what is looked for"
  (let ((n (fcvt-to-int :f32 :rtz got -2147483648 2147483647)))
    (and (= n (sext 32 want)) (or (= (wfloat n) got) (and (= n 0) (= got #x80000000))))))

(defvar *wvalues* nil "what the first operand is, one lane after the other; nil: its ends and some between them")
(defun wcompare (x)
  "the node X as grv has it against its float -> :same, the lane's two values, or the reason and the kind that is refused"
  (when (/= (aref *grv-type* x) +grv-bool+) (grv "i2f" x))      ; there before the bounds are taken
  (grv-p-bounds)
  (grv-whole-begin 16777216)
  (loop for (n lo hi) in *wleaves* for k from 0 do (grv-whole-given n (winput (+ 32 k)) lo hi))
  (let* ((test (= (aref *grv-type* x) +grv-bool+)) (y (if test (grv-whole-test x) (grv-whole-number x)))
         (more (if test nil (list (grv "i2f" x) (grv-whole-float (grv "i2f" x))))))
    (when (/= *grv-whole-why* 0)
      (return-from wcompare (list (nth *grv-whole-why* '(nil :kind :range :sign :count)) (nth *grv-whole-why-kind* (cons nil (mapcar #'first (grv-kind-list)))))))
    (let ((s (grv "state0" :imm 0)))
      (loop for v in (list* x y more) for i from 0
            do (setq s (grv-node (grv-kind "output") +grv-state+ i s (if test (grv "select" v (wconst 1) (wconst 0)) v) 0 2)))
      (grv-root s))
    (setf (aref *wframe* +gf-ctl+) 255 (aref *wframe* (+ +gf-ctl+ 1)) 255)
    (grvrun-prepare)
    (loop for values = *wvalues* then (nthcdr 8 values)
     do
    (loop for (nil lo hi) in *wleaves* for k from 0
          do (dotimes (l 8)
               (let ((v (cond ((and values (= k 0)) (or (nth l values) lo)) ((= l 0) lo) ((= l 1) hi) ((and *wnear* (< l 4)) (max lo (min hi (- l 3))))
                             (t (+ lo (wany (1+ (- hi lo))))))))
                 (setf (aref *wframe* (+ +gf-in+ (* 8 k) l)) (ldb (byte 32 0) v) (aref *wframe* (+ +gf-in+ (* 8 (+ 32 k)) l)) (wfloat v)))))
    (grvrun-wave *wframe* *wbanks* 0 0 0 0)
    (dotimes (l 8)
      (let* ((want (aref *wframe* (+ +gf-out+ l))) (got (aref *wframe* (+ +gf-out+ 8 l))))
        (unless (if test (= want got) (wsame want got))
          (return-from wcompare (list :different want got)))
        (when (and more (/= (aref *wframe* (+ +gf-out+ 16 l)) (aref *wframe* (+ +gf-out+ 24 l))))
          (return-from wcompare (list :different (aref *wframe* (+ +gf-out+ 16 l)) (aref *wframe* (+ +gf-out+ 24 l)))))))
     while (nthcdr 8 values))
    :same))

(defun wgraphs (name count bits)
  "COUNT random graphs on operands of 1 to BITS bits"
  (let ((same 0) (different 0) (refused nil))
    (dotimes (i count)
      (grv-reset)
      (setq *wleaves* nil)
      (dotimes (k 4) (let ((w (1+ (wany bits)))) (if (= (wany 3) 0) (wleaf (- (ash 1 (1- w))) (1- (ash 1 (1- w)))) (wleaf 0 (1- (ash 1 w))))))
      (when *wnear*
        (let* ((least (- (ash 1 (1+ (wany 23))))) (n (grv "or" (grv "and" (winput 4) (wconst (- -1 least))) (wconst least))))
          (setq *wleaves* (append *wleaves* (list (list n least -1))))))
      (let ((r (wcompare (if (= (wany 4) 0) (wtest 3) (wrandom 4)))))
        (cond ((eq r :same) (incf same))
              ((eq (first r) :different) (incf different) (when (< different 6) (format t "graph ~D: ~S~%" i r)))
              (t (let ((e (assoc (first r) refused))) (if e (incf (cdr e)) (push (cons (first r) 1) refused)))))))
    (format t "~A: ~D the same number, ~D different; refused:~{ ~(~A~)~}~%" name same different
            (mapcar (lambda (e) (format nil "~D ~A" (cdr e) (car e))) (sort refused #'string< :key (lambda (e) (symbol-name (car e))))))))
(wgraphs "random graphs" 600 16)
(let ((*wnear* t)
      (*wnumbers* '((0 1 2 3 7 255 256 -1 -16 -1024 #x7FFFFF #x800000 #xFF00FF #xFFFFFF #x1000000 #xFF000000 #xFF800000)
                    (1 7 255 240 #xFFFFFFF0 #x7FF00000 #x800000 #xFF8000 #xFF00FF #xFFFFFF #x1000000 #xFF000000)
                    (1 6 255 256 #xF0F0F0 #x7FFFFF #x800000 #xFFFFFF #x1000000 #xFF000000 #xFF800000 #xFFFFFC00 #xFFFFFFFF))))
  (wgraphs "near the limit" 600 24))

(defmacro wcase (name leaves form)
  "FORM on LEAVES ((variable least greatest) ...)"
  `(progn (grv-reset) (setq *wleaves* nil)
          (let* (,@(loop for (v lo hi) in leaves collect `(,v (wleaf ,lo ,hi)))) (format t "~A: ~(~S~)~%" ,name (wcompare ,form)))))
(defmacro wc (v) `(wconst ,v))
(wcase "a sum of 2^24" ((a 0 8388608) (b 0 8388608)) (grv "add" a b))
(wcase "a sum of 2^24 + 1" ((a 0 8388608) (b 0 8388609)) (grv "add" a b))
(wcase "a difference down to -2^24" ((a 0 5) (b 0 16777216)) (grv "sub" a b))
(wcase "a product of 2^24" ((a 0 4096) (b 0 4096)) (grv "mul" a b))
(wcase "a product past it" ((a 0 4096) (b 0 4097)) (grv "mul" a b))
(wcase "a product past it, of which a shift would leave little" ((a 0 65535) (b 0 65535)) (grv "shr" (grv "mul" a b) (wc 24)))
(wcase "an average that keeps its sign" ((a -1024 1023) (b -1024 1023)) (grv "asr" (grv "add" a b) (wc 1)))
(wcase "the sign bit of a number" ((a -1024 1023)) (grv "shr" a (wc 31)))
(wcase "a number below zero shifted down without its sign, 8 bits left" ((a -1024 1023)) (grv "shr" a (wc 24)))
(wcase "31 bits left" ((a -1024 1023)) (grv "shr" a (wc 1)))
(wcase "31 bits left, of which 8 are taken" ((a -1024 1023)) (grv "and" (grv "shr" a (wc 1)) (wc 255)))
(wcase "the low bits of a number below zero" ((a -1024 1023)) (grv "and" a (wc 15)))
(wcase "all but the low bits of it" ((a -1024 1023)) (grv "and" a (wc #xFFFFFFF0)))
(wcase "the highest bit alone, in its byte" ((a -1024 1023)) (grv "and" (grv "shr" a (wc 24)) (wc 128)))
(wcase "a table of 8 entries in a constant" ((a 0 7)) (grv "and" (grv "shr" (wc #x37265140) (grv "shl" a (wc 2))) (wc 15)))
(wcase "below without a sign, a number below zero" ((a -4 4) (b 0 4)) (grv "ult" a b))
(wcase "both below zero" ((a -4 4) (b -4 4)) (grv "ule" a b))
(wcase "a mask by a number" ((a 0 255) (b 0 255)) (grv "and" a b))
(wcase "one of more than 8 bits" ((a 0 511) (b 0 511)) (grv "and" a b))
(wcase "turned by a number of two bits" ((a 0 4095) (b 0 3)) (grv "xor" a (grv "shl" b (wc 1))))
(wcase "a number below zero, turned by one bit of another" ((a -512 511) (b 0 1)) (grv "xor" (grv "shl" b (wc 9)) a))
(wcase "two words with four bits in common" ((a 0 63) (b 0 63)) (grv "or" a (grv "shl" b (wc 2))))
(wcase "turned by a choice of constants" ((a 0 255) (b 0 1)) (grv "xor" a (grv "select" (grv "eq" b (wc 0)) (wc 3) (wc 0))))
(wcase "a mask by a choice of constants" ((a -128 127) (b 0 1)) (grv "and" (grv "select" (grv "eq" b (wc 0)) (wc 15) (wc 240)) a))
(wcase "a bit set above a number that never reaches it" ((a 0 200)) (grv "or" (grv "sub" (wc 200) a) (wc 256)))
(wcase "two halves with no bit in common" ((a 0 255) (b 0 255)) (grv "or" a (grv "shl" b (wc 8))))
;; the number fits, a sum on the way to it would not: each step has to stay within the limit
(defmacro wbelow (a) `(grv "or" (grv "and" ,a (wc 1023)) (wc -1024)))
(wcase "24 bits turned over in a number below zero" ((a 0 1023)) (grv "xor" (wbelow a) (wc #xFFFFFF)))
(wcase "bit 24 set in a number below zero" ((a 0 1023)) (grv "or" (wbelow a) (wc #x1000000)))
(wcase "bit 24 of a number down to -1" ((a -1 1023)) (grv "and" a (wc #x1000000)))
(wcase "two words of 24 bits that share the highest" ((a 0 4095) (b 0 2047))
       (grv "or" (grv "or" a (wc #x800000)) (grv "or" (grv "shl" b (wc 12)) (wc #x800000))))
(wcase "the same, exclusive" ((a 0 4095) (b 0 2047)) (grv "xor" (grv "or" a (wc #x800000)) (grv "or" (grv "shl" b (wc 12)) (wc #x800000))))
(wcase "0 times a number below zero, which as a float is +0" ((a 0 1)) (grv "mul" a (wc -3)))
(wcase "the same of a number that has no bit left" ((a 0 255)) (wmake "mul" (wmake "and" a (wc 256)) (wc -3)))
(wcase "a float's bits as a number" ((a 0 255)) (grv "add" (grv "fadd" (grv "u2f" a) (wc #x3F800000)) (wc 1)))

;; divisions by a constant: each way that there is one, at the ends of the numbers and on both sides of multiples
(let ((same 0) (tried 0))
  (dolist (kind '("udiv" "urem" "sdiv" "srem"))
    (dolist (c '(1 2 3 5 7 10 12 13 64 100 255 641 1000 4095 12345 65535 65537 4194303 8388607 16777213 16777216 16777219 -1 -3 -12 -4096 -16777216))
      (loop for (lo hi) in '((0 191) (0 65535) (0 4194303) (0 4194304) (0 16777216) (-191 191) (-4096 -1) (-16777216 16777216))
            when (or (>= lo 0) (char= (char kind 0) #\s))
              do (grv-reset) (setq *wleaves* nil)
                 (let* ((a (wleaf lo hi)) (size (abs c))
                        (*wvalues* (remove-if-not (lambda (v) (<= lo v hi))
                                                  (append (list lo hi 0 (1- hi) (1+ lo))
                                                          (loop for k in (list 1 2 3 (floor hi size) (1- (floor hi size)) (floor hi (* 2 size)) (floor lo size) (1+ (floor lo size)))
                                                                append (list (1- (* k size)) (* k size) (1+ (* k size)))))))
                        (r (wcompare (wmake kind a (wc c)))))
                   (incf tried)
                   (if (eq r :same) (incf same) (format t "~A of ~D to ~D by ~D: ~(~S~)~%" kind lo hi c r))))))
  (format t "divisions by a constant: ~D of ~D the same number~%" same tried))
(wcase "a number below zero divided without its sign" ((a -4 4)) (grv "udiv" a (wc 3)))
(wcase "a division by a number" ((a 0 255) (b 1 7)) (grv "udiv" a b))

;; a float made of a whole number, and a test of floats in a choice of numbers: 255 - A as a colour, one half and more
(grv-reset)
(setq *wleaves* nil)
(let* ((a (wleaf 0 255)) (f (grv "fmul" (grv "u2f" (grv "sub" (wc 255) a)) (wc #x3B808081))))
  (format t "a test of a float of a number: ~(~S~)~%" (wcompare (grv "select" (grv "flt" f (wc #x3F000000)) a (wc 7))))
  (let ((kinds nil) (y (grv-whole-float f)))
    (labels ((walk (x) (pushnew (first (nth (1- (aref *grv-kind* x)) (grv-kind-list))) kinds :test #'string=)
               (dotimes (i (aref *grv-nargs* x)) (walk (grv-arg-of x i)))))
      (walk y))
    (format t "that float is made of:~{ ~A~}~%" (sort kinds #'string<))))
