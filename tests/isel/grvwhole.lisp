;;;; grvwhole.lisp - whole numbers held in floats (src/core/grvwhole.lisp): each number and its float, side by side in one graph.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; 1. Random graphs of grv's whole-number kinds on operands of 1 to 16 bits, some below zero: GRVRUN computes a number as
;;;;    grv has it and as the float that GRV-WHOLE-NUMBER gives, on eight lanes, and they have to be the same number. What is
;;;;    refused is counted by its reason; a graph that a float cannot hold must not pass.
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

(defvar *wleaves* nil "((node least greatest) ...): leaf K is input K, and input 32 + K the float that holds it")
(defun wleaf (lo hi)
  "a new operand, LO to HI"
  (let* ((k (length *wleaves*)) (n (if (>= lo 0) (grv "and" (winput k) (wconst (1- (ash 1 (integer-length hi))))) (winput k))))
    (setq *wleaves* (append *wleaves* (list (list n lo hi))))
    n))

(defun wrandom (depth)
  "a node of a random graph; its operands are leaves, constants and such nodes"
  (if (or (= depth 0) (= (wany 5) 0))
      (if (= (wany 4) 0) (wconst (nth (wany 12) '(0 1 2 3 7 8 31 255 256 4095 -1 -16))) (first (nth (wany (length *wleaves*)) *wleaves*)))
      (let ((a (wrandom (1- depth))))
        (case (wany 15)
          ((0 1) (wmake "add" a (wrandom (1- depth)))) ((2 3) (wmake "sub" a (wrandom (1- depth)))) (4 (wmake "mul" a (wrandom (1- depth))))
          (5 (wmake "and" a (wconst (nth (wany 8) '(1 7 15 255 240 #xF0F #xFFFFFFF0 #xFFFFFF)))))
          (6 (let ((k (lambda () (wconst (nth (wany 5) '(1 6 255 256 #xF0F))))))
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

(defun wcompare (x)
  "the node X as grv has it against its float -> :same, the lane's two values, or the reason and the kind that is refused"
  (grv-p-bounds)
  (grv-whole-begin 16777216)
  (loop for (n lo hi) in *wleaves* for k from 0 do (grv-whole-given n (winput (+ 32 k)) lo hi))
  (let* ((test (= (aref *grv-type* x) +grv-bool+)) (y (if test (grv-whole-test x) (grv-whole-number x))))
    (when (/= *grv-whole-why* 0)
      (return-from wcompare (list (nth *grv-whole-why* '(nil :kind :range :sign :count)) (nth *grv-whole-why-kind* (cons nil (mapcar #'first (grv-kind-list)))))))
    (let ((s (grv "state0" :imm 0)))
      (loop for v in (list x y) for i from 0
            do (setq s (grv-node (grv-kind "output") +grv-state+ i s (if test (grv "select" v (wconst 1) (wconst 0)) v) 0 2)))
      (grv-root s))
    (setf (aref *wframe* +gf-ctl+) 255 (aref *wframe* (+ +gf-ctl+ 1)) 255)
    (loop for (nil lo hi) in *wleaves* for k from 0
          do (dotimes (l 8)
               (let ((v (case l (0 lo) (1 hi) (t (+ lo (wany (1+ (- hi lo))))))))
                 (setf (aref *wframe* (+ +gf-in+ (* 8 k) l)) (ldb (byte 32 0) v) (aref *wframe* (+ +gf-in+ (* 8 (+ 32 k)) l)) (wfloat v)))))
    (grvrun-prepare)
    (grvrun-wave *wframe* *wbanks* 0 0 0 0)
    (dotimes (l 8 :same)
      (let* ((want (aref *wframe* (+ +gf-out+ l))) (got (aref *wframe* (+ +gf-out+ 8 l))))
        (unless (if test (= want got) (wsame want got))
          (return (list :different want got)))))))

(let ((same 0) (different 0) (refused nil))
  (dotimes (i 600)
    (grv-reset)
    (setq *wleaves* nil)
    (dotimes (k 4) (let ((w (1+ (wany 16)))) (if (= (wany 3) 0) (wleaf (- (ash 1 (1- w))) (1- (ash 1 (1- w)))) (wleaf 0 (1- (ash 1 w))))))
    (let ((r (wcompare (if (= (wany 4) 0) (wtest 3) (wrandom 4)))))
      (cond ((eq r :same) (incf same))
            ((eq (first r) :different) (incf different) (when (< different 6) (format t "graph ~D: ~S~%" i r)))
            (t (let ((e (assoc (first r) refused))) (if e (incf (cdr e)) (push (cons (first r) 1) refused)))))))
  (format t "random graphs: ~D the same number, ~D different; refused:~{ ~(~A~)~}~%" same different
          (mapcar (lambda (e) (format nil "~D ~A" (cdr e) (car e))) (sort refused #'string< :key (lambda (e) (symbol-name (car e)))))))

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
(wcase "a float's bits as a number" ((a 0 255)) (grv "add" (grv "fadd" (grv "u2f" a) (wc #x3F800000)) (wc 1)))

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
