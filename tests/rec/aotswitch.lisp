;;;; aotswitch.lisp - a tree of compares as a jump by a table (tools/cbcaot/switch.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; First small functions, each with the tables the pass makes of it and the words it leaves unwritten: a dense switch, one
;;;; far from 0, a signed one around it, a range, holes, one case far off, cases that read what the tree works out, a case
;;;; that a branch from elsewhere goes to, a tree under a wider one. Then random trees as xcc writes them, of either sign and
;;;; width, run before and after: the words by an evaluator of the test's own, a root by its table. Each value near a constant,
;;;; the type's ends and random ones must end with the same r0.

(in-package :rec)

(defun rec-aot-switch-p () t)

(defun swt-load (program)
  "PROGRAM (cbc-assemble's) as the image's code, one function, its blocks marked and its liveness worked out"
  (let ((words (isa.cbc::cbc-assemble program #x10000)))
    (setq *aot-base* #x10000 *aot-ncode* (length words) *aot-words* (length words) *aot-entry* #x10000 *aot-nsyms* 1)
    (loop for w in words for i from 0
          do (aot-put-word (+ +aot-load+ (* 8 i)) w) (aot-put-word (+ +aot-fn+ (* 8 i)) 0))
    (loop for x in '(#x10000 1 0 0) for i from 0 do (aot-put-word (+ +aot-syms+ (* 8 i)) x))
    (aot-mark-all)
    (aot-live-fn 0 (length words))
    (coerce words 'vector)))

(defun swt-run (words x tables)
  "r0 at the return of WORDS with X in r1; by the tables where TABLES"
  (let ((r (make-array 256 :initial-element 0)) (i 0))
    (setf (aref r 1) x)
    (loop repeat 4000
          do (let* ((w (aref words i)) (op (ldb (byte 8 56) w)) (n (ash 8 (ldb (byte 4 52) w))) (d (ldb (byte 8 32) w))
                    (a (aref r (ldb (byte 8 16) w))) (b (aref r (ldb (byte 8 0) w))) (imm (sext 32 (ldb (byte 32 0) w)))
                    (s (and tables (position i *sw-root* :end *sw-ntable*))))
               (flet ((low (v) (ldb (byte n 0) v)) (signed (v) (let ((v (ldb (byte n 0) v))) (if (logbitp (- n 1) v) (- v (ash 1 n)) v))))
                 (cond (s (let* ((bits (if (= (aref *sw-w64* s) 1) 64 32))
                                 (e (ldb (byte bits 0) (- (aref r (aref *sw-x* s)) (aref *sw-low* s)))))
                            (setq i (if (< e (aref *sw-n* s)) (aref *sw-pool* (+ (aref *sw-pool-at* s) e)) (aref *sw-out* s)))))
                       ((= op #x35) (return (aref r 0)))
                       ((or (= op #x30) (and (= op #x31) (/= (aref r d) 0)) (and (= op #x32) (= (aref r d) 0))) (incf i (/ imm 8)))
                       ((<= #x31 op #x32) (incf i))
                       (t (setf (aref r d)
                                (ecase op
                                  (#x1A (ldb (byte 64 0) imm))
                                  (#x1B (logior (ash (ldb (byte 32 0) w) 32) (ldb (byte 32 0) (aref r d))))
                                  (#x1C (ldb (byte 64 0) (+ a (sext 16 (ldb (byte 16 0) w)))))
                                  (#x18 (low a)) (#x08 (low (logand a b))) (#x0C (ash (low a) (- (ldb (byte (if (= n 64) 6 5) 0) b)))) (#x01 (low (+ a b))) (#x02 (low (- a b)))
                                  (#x10 (if (= (low a) (low b)) 1 0)) (#x11 (if (= (low a) (low b)) 0 1))
                                  (#x12 (if (< (low a) (low b)) 1 0)) (#x13 (if (< (signed a) (signed b)) 1 0))
                                  (#x14 (if (<= (low a) (low b)) 1 0)) (#x15 (if (<= (signed a) (signed b)) 1 0))))
                          (incf i)))))
          finally (return :no-end))))

(defun swt-differs (words values)
  "how many of VALUES the tables send elsewhere than the words do"
  (count-if (lambda (x) (not (eql (swt-run words x nil) (swt-run words x t)))) values))

(defun swt-near (constants bits)
  (remove-duplicates (loop for c in (list* 0 (ash 1 (- bits 1)) constants)
                           append (loop for d from -3 to 3 collect (ldb (byte bits 0) (+ c d))))))

(defun swt-show (name constants bits program)
  (let ((words (swt-load program)))
    (rec-aot-switches 0 *aot-ncode*)
    (format t "~A: ~D words, ~D values wrong~%" name *aot-ncode* (swt-differs words (swt-near constants bits)))
    (dotimes (s *sw-ntable*)
      (format t "  word ~D: r~D, ~D bits, from ~X:~{ ~D~}, else ~D~%" (aref *sw-root* s) (aref *sw-x* s) (if (= (aref *sw-w64* s) 1) 64 32)
              (aref *sw-low* s) (loop for e below (aref *sw-n* s) collect (aref *sw-pool* (+ (aref *sw-pool-at* s) e))) (aref *sw-out* s)))
    (when (> *sw-ntable* 0)
      (format t "  written no more, the blocks at~{ ~D~}~%"
              (loop for i below *aot-ncode* when (logbitp 6 (aot-word (+ +aot-fn+ (* 8 i)))) collect i)))))

;;; ---- a switch as xcc writes it (tools/xcc/src/lstmt.lisp, case-tree)

(defun swt-li (r v bits)
  (let ((v (ldb (byte bits 0) v)))
    (if (or (= bits 32) (= v (ldb (byte 64 0) (sext 32 (ldb (byte 32 0) v)))))
        `((li ,r ,(sext 32 (ldb (byte 32 0) v))))
        `((li ,r ,(sext 32 (ldb (byte 32 0) v))) (lih ,r ,(sext 32 (ash v -32)))))))

(defun swt-op (name bits) (intern (format nil "~A~D" name bits) :isa.cbc))

(defun swt-tree (cases signed bits out)
  "the tree for CASES, (low high label) in order, values of the type; else to OUT"
  (let ((lt (swt-op (if signed 'lts 'ltu) bits)) (le (swt-op (if signed 'les 'leu) bits)) (eq (swt-op 'eq bits)) (leu (swt-op 'leu bits))
        (sub (swt-op 'sub bits)))
    (labels ((tree (cases)
               (if (> (length cases) 3)
                   (let* ((mid (floor (length cases) 2)) (left (gensym "LEFT")))
                     (append (swt-li 17 (first (nth mid cases)) bits) `((,lt 17 1 17) (bnz 17 ,left))
                             (tree (nthcdr mid cases)) (list left) (tree (subseq cases 0 mid))))
                   (append (loop for (lo hi label) in cases for k from 0
                                 append (cond ((= lo hi) `(,@(swt-li 17 lo bits) (,eq 17 1 17) (bnz 17 ,label)))
                                              ((and (= k 0) (= lo (if signed (- (ash 1 (- bits 1))) 0)))
                                               `(,@(swt-li 17 hi bits) (,le 17 1 17) (bnz 17 ,label)))
                                              (t `(,@(swt-li 18 lo bits) (,sub 18 1 18) ,@(swt-li 17 (- hi lo) bits) (,leu 17 18 17) (bnz 17 ,label)))))
                           `((br ,out))))))
      (tree cases))))

(defun swt-switch (cases signed bits &key before (else '((li 0 -1) (jr 254))))
  "a function that is a switch: CASES (low high) each load a number of its own"
  (let* ((labels (loop for nil in cases for k from 0 collect (intern (format nil "CASE~D" k) :rec)))
         (tree (swt-tree (loop for (lo hi) in cases for l in labels collect (list lo hi l)) signed bits 'else)))
    (append before tree (loop for l in labels for k from 100 append `(,l (li 0 ,k) (jr 254))) '(else) else)))

(defun swt-singles (&rest values) (mapcar (lambda (v) (list v v)) values))
(defun swt-ends (cases) (loop for (a b) in cases append (list a b)))

(loop for (name cases signed bits) in
      `(("dense from 0" ,(swt-singles 0 1 2 3 4 5 6 7) nil 32)
        ("dense from 1000, holes" ,(swt-singles 1000 1001 1003 1004 1006 1007 1008 1011) nil 32)
        ("signed around 0" ,(swt-singles -4 -3 -2 -1 0 1 3) t 32)
        ("ranges" ((0 3) (4 4) (5 5) (6 9) (10 10) (12 14) (15 15)) nil 32)
        ("64 bits" ,(swt-singles #x700000000 #x700000001 #x700000002 #x700000003 #x700000004 #x700000006) nil 64)
        ("the signed type's ends" ,(swt-singles -2147483648 -2147483647 -2147483646 2147483645 2147483646 2147483647) t 32)
        ("three cases: no table" ,(swt-singles 1 2 3) nil 32)
        ("far apart: no table" ,(swt-singles 1 100 10000 1000000 100000000 1000000000) nil 32)
        ("dense, and far ones above" ,(swt-singles 0 1 2 3 4 5 6 7 50000 60000 70000 80000) nil 32))
      do (swt-show name (swt-ends cases) bits (swt-switch cases signed bits)))
(swt-show "a range whose leaf reads x less its first value" '(10 30) 32
          (let ((p (swt-switch '((10 10) (11 11) (12 13) (14 14) (15 15) (16 16) (17 17) (18 18) (19 19) (20 20)) nil 32)))
            (loop for w in p for before = nil then last for last = w
                  collect (if (and (eq before 'case2) (consp w)) '(add64 0 18 18) w))))
(swt-show "a leaf that reads the tree's constant" '(0 7) 32
          (swt-switch (swt-singles 0 1 2 3 4 5 6 7) nil 32 :else '((add64 0 17 17) (jr 254))))
(swt-show "x under another name below the root" '(0 7) 32
          (let ((n 0))
            (append '((zext64 90 1))
                    (mapcar (lambda (w) (if (and (consp w) (fourth w) (eql (third w) 1) (> (incf n) 1)) (list (first w) (second w) 90 (fourth w)) w))
                            (swt-switch (swt-singles 0 1 2 3 4 5 6 7) nil 32)))))
(swt-show "and one that is written again after the copy: no table" '(0 7) 32
          (let ((n 0))
            (append '((zext64 90 1) (addi 90 90 3))
                    (mapcar (lambda (w) (if (and (consp w) (fourth w) (eql (third w) 1) (> (incf n) 1)) (list (first w) (second w) 90 (fourth w)) w))
                            (swt-switch (swt-singles 0 1 2 3 4 5 6 7) nil 32)))))
(swt-show "and x written again after the copy: no table" '(0 7) 32
          (let ((n 0))
            (append '((zext64 90 1) (addi 1 1 3))
                    (mapcar (lambda (w) (if (and (consp w) (fourth w) (eql (third w) 1) (> (incf n) 1)) (list (first w) (second w) 90 (fourth w)) w))
                            (swt-switch (swt-singles 0 1 2 3 4 5 6 7) nil 32)))))
(swt-show "x of six bits: no test" '(0 63) 32
          (append '((li 20 63) (and32 1 1 20)) (swt-switch (append (swt-singles 0 1 2 3 5 6 7 9 11) '((12 40) (43 43) (50 50) (63 63))) nil 32)))
(swt-show "dense at both ends of a wide tree" '(100 115 50000 80000) 32
          (swt-switch (append (swt-singles 100 101 102 103 104 105 106 107 108 109 110 111 112 113 114 115) (swt-singles 50000 60000 70000 80000)) nil 32))
(swt-show "a way to the tree's second word from elsewhere" '(0 7) 32
          (let ((p (swt-switch (swt-singles 0 1 2 3 4 5 6 7) nil 32)))
            `((bnz 2 inside) ,@(subseq p 0 3) inside ,@(nthcdr 3 p))))

;;; ---- random trees

(defvar *swt-seed* 1)
(defun swt-random (n)
  (setq *swt-seed* (logand (+ (* *swt-seed* 1103515245) 12345) #x7fffffff))
  (mod (ash *swt-seed* -8) n))

(let ((tables 0) (wrong 0) (values 0))
  (dotimes (k 120)
    (setq *swt-seed* (+ k 1))
    (let* ((bits (if (= (swt-random 3) 0) 64 32)) (signed (= (swt-random 2) 0)) (dense (+ 1 (swt-random 4)))
           (at (case (swt-random 4) (0 0) (1 (if signed (- (swt-random 60)) (swt-random 60)))
                 (2 (if signed (- (ash 1 (- bits 1))) (- (ash 1 bits) 400))) (t (swt-random 1000000))))
           (cases (loop repeat (+ 3 (swt-random 30))
                        collect (let* ((lo (+ at (swt-random dense))) (hi (+ lo (if (= (swt-random 5) 0) (swt-random 6) 0))))
                                  (setq at (+ hi 1 (if (= (swt-random 12) 0) (swt-random 5000) 0)))
                                  (list lo hi))))
           (top (if signed (- (ash 1 (- bits 1)) 1) (- (ash 1 bits) 1)))
           (cases (or (remove-if (lambda (c) (> (second c) top)) cases) '((1 1))))
           ;; x as the word before made it: anything, a mask's or a shift's few values, a byte
           (made (case (swt-random 6) (0 '((li 20 63) (and32 1 1 20))) (1 '((li 20 511) (and64 1 20 1))) (2 '((li 20 25) (shru32 1 1 20)))
                   (3 '((zext8 1 1)))))
           (words (swt-load (swt-switch cases signed bits :before made)))
           (near (append (swt-near (swt-ends cases) bits)
                         ;; the bits above a 32-bit switch's say nothing
                         (loop repeat 40 collect (logior (ash (swt-random 65536) 48) (ash (swt-random 65536) 16) (swt-random 65536))))))
      (rec-aot-switches 0 *aot-ncode*)
      (incf tables *sw-ntable*)
      (incf values (length near))
      (incf wrong (swt-differs words near))))
  (format t "120 random switches: ~D tables, ~D of ~D values wrong~%" tables wrong values))
