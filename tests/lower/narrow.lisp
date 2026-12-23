;;;; narrow.lisp - arithmetic modulo 2^32 in an independent loop, which ctil writes in 32 bits, against the ordinary loop's
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;; Every operation that ctil's modular lowering has (lw_mod, tools/btil/src/lower.c) on each pair of 32 edge values, by
;; counts of 0 to 31: a loop declared independent, whose C is arithmetic of 32 bits, and the same body in an ordinary
;; loop, whose C is arithmetic of 64. The words of both are compared one by one, and their sum is ECL's (lower_narrow).
;; What stays wide in an independent loop is here too: a product wanted modulo 2^64, a shift of a value of 40 bits.
;; The C of the first has the 32-bit shifts (lower_narrow_c). NW-HEAVY is a loop for lanes alone. tests/CMakeLists.txt.
(in-package :core)

(declaim (type (simple-array (unsigned-byte 32) (1024)) *nw-a* *nw-b* *nw-x* *nw-y*)
         (type (simple-array (unsigned-byte 64) (1024)) *nw-wx* *nw-wy*))
(defvar *nw-a* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0))
(defvar *nw-b* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0))
(defvar *nw-x* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0) "the independent loop's words")
(defvar *nw-y* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0) "the ordinary loop's")
(defvar *nw-wx* (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0))
(defvar *nw-wy* (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0))

(defun nw-edge (k)
  "edge value K of 32: 0, 1, 2, all ones, the sign's bit and its neighbours, 16 bits' and 17 bits' edges, then a hash"
  (declare (type (unsigned-byte 5) k))
  (case k
    (0 0) (1 1) (2 2) (3 #xFFFFFFFF) (4 #xFFFFFFFE) (5 #x80000000) (6 #x7FFFFFFF) (7 #x80000001)
    (8 #xFFFF) (9 #x10000) (10 #x10001) (11 #x8000) (12 #x7FFF) (13 #x1FFFF) (14 #xFFFF0000) (15 31)
    (t (logand (* (+ k 1) 2654435761) #xFFFFFFFF))))

(defmacro nw-op (name wide form)
  "(NW-NAME): FORM of A, B and the count N (0 to 31) by both loops -> the sum of its words, a line where they differ"
  (let ((x (if wide '*nw-wx* '*nw-x*)) (y (if wide '*nw-wy* '*nw-y*)))
    (flet ((body (out) `(let ((a (aref *nw-a* i)) (b (aref *nw-b* i)) (n (logand (+ i (ash i -5)) 31)))
                          (declare (type (unsigned-byte 32) a b) (type (unsigned-byte 5) n) (ignorable a b n))
                          (setf (aref ,out i) ,form))))
      `(defun ,name ()
         (dotimes (i 1024) (declare (independent)) ,(body x))
         (dotimes (i 1024) ,(body y))
         (let ((sum 0) (bad 0))
           (declare (type (unsigned-byte 64) sum) (type (unsigned-byte 32) bad))
           (dotimes (i 1024)
             (unless (= (aref ,x i) (aref ,y i)) (setq bad (+ bad 1)))
             (setq sum (logand (+ (* sum 31) (aref ,x i)) #xFFFFFFFFFFFF)))
           (host-write-string ,(format nil "~(~A~) " name)) (host-write-udec sum)
           (host-write-string ", differ ") (host-write-udec bad) (host-newline)
           bad)))))

(nw-op nw-sum nil (wrap 32 (+ a b 5)))
(nw-op nw-difference nil (wrap 32 (- a b)))
(nw-op nw-minus nil (wrap 32 (- (+ a b))))
(nw-op nw-product nil (wrap 32 (* a b)))
(nw-op nw-bits nil (wrap 32 (logxor (logand a (+ b 1)) (logior b (- a)) (lognot (* a 3)))))
(nw-op nw-low nil (ldb (byte 16 0) (+ (* a b) (- b a))))
(nw-op nw-left nil (wrap 32 (ash (+ a b) n)))
(nw-op nw-right nil (wrap 32 (ash a (- n))))
(nw-op nw-right-signed nil (wrap 32 (ash (sext 32 a) (- n))))
(nw-op nw-right-by-5 nil (wrap 32 (ash (sext 32 (+ a b)) -5)))
(nw-op nw-right-of-17 nil (wrap 32 (ash (sext 17 (- a b)) -5)))
(nw-op nw-right-by-31 nil (wrap 32 (ash (sext 32 a) -31)))
(nw-op nw-long-product t (wrap 64 (* a b)))
(nw-op nw-long-shift t (wrap 64 (ash (- (* a 256) b) (- n))))
(nw-op nw-long-left t (wrap 64 (ash a n)))
(nw-op nw-long-signed t (wrap 64 (ash (sext 32 a) (- n))))

(defmacro nw-rounds (h n)
  "N rounds of a hash of H, written out"
  (let ((names (loop for k to n collect (intern (format nil "NW~D" k) :core))))
    `(let* ((,(first names) ,h)
            ,@(loop for (x y) on names for k from 0 while y
                    collect `(,y (wrap 32 (+ (* ,(+ (* 2 k) 2654435761) (logxor ,x (ash ,x ,(- (1+ (mod k 13)))))) ,k)))))
       (declare (type (unsigned-byte 32) ,@names))
       ,(car (last names)))))
(defun nw-heavy (n)
  "a body dear enough for workers, in a loop that is declared for lanes alone (lower_narrow_c: the C has no worker)"
  (declare (type (integer 0 1024) n))
  (dotimes (i n)
    (declare (independent :lanes))
    (let ((h (aref *nw-a* i))) (declare (type (unsigned-byte 32) h)) (setf (aref *nw-x* i) (nw-rounds h 2000))))
  (let ((sum 0))
    (declare (type (unsigned-byte 32) sum))
    (dotimes (i n sum) (setq sum (wrap 32 (+ (* sum 31) (aref *nw-x* i)))))))

(define-entry main "main" ()
  (dotimes (i 1024)
    (setf (aref *nw-a* i) (nw-edge (logand i 31)) (aref *nw-b* i) (nw-edge (ash i -5))))
  (let ((bad 0))
    (declare (type (unsigned-byte 32) bad))
    (setq bad (+ (nw-sum) (nw-difference) (nw-minus) (nw-product) (nw-bits) (nw-low) (nw-left) (nw-right) (nw-right-signed)
                 (nw-right-by-5) (nw-right-of-17) (nw-right-by-31) (nw-long-product) (nw-long-shift) (nw-long-left) (nw-long-signed)))
    (host-write-string "lanes alone ") (host-write-udec (nw-heavy 1024)) (host-newline)
    (host-write-string "all, differ ") (host-write-udec bad) (host-newline)))
