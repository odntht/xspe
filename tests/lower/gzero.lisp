;;;; gzero.lisp - a large global that is mostly zeros, lowered
;; ctil gives a global of at least 65536 leaves with at most 4096 nonzero ones no initialiser (it is
;; in .bss, not in the binary's data) and stores its nonzero leaves in a constructor. Each leaf
;; kind: integers, booleans, floats (-0.0 is not zero), an included struct, an array of structs.
;; Another large global with more nonzero leaves keeps its initialiser. tests/CMakeLists.txt:
;; lower_gzero (the values, tests/golden/lower_gzero.out) and lower_gzero_c (the C).
(in-package :core)

(defstruct (gz-base (:conc-name gzb-))
  (id 7 :type (unsigned-byte 32)))

(defstruct (gz-pt (:conc-name gzp-))
  (x 0 :type (signed-byte 32))
  (y -3 :type (signed-byte 32)))

(defstruct (gz (:conc-name gz-) (:include gz-base))
  (big (let ((a (make-array 70000 :element-type '(unsigned-byte 16) :initial-element 0)))
         (setf (aref a 1) #xBEEF (aref a 69999) 1)
         a)
   :type (simple-array (unsigned-byte 16) (70000)))
  (on t :type boolean)
  (off nil :type boolean)
  (half 1.5 :type single-float)
  (negz -0.0d0 :type double-float)
  (pts (make-array 3 :initial-contents (list (make-gz-pt) (make-gz-pt :x 9) (make-gz-pt :y 0)))
   :type (simple-array gz-pt (3)))
  (top #xFFFFFFFF :type (unsigned-byte 32)))

(defvar *gz* (make-gz))
(declaim (type gz *gz*))

(defvar *gz-dense* (let ((a (make-array 70000 :element-type '(unsigned-byte 8) :initial-element 0)))
                     (dotimes (i 70000 a) (setf (aref a i) (logand (+ i 1) 255)))))
(declaim (type (simple-array (unsigned-byte 8) (70000)) *gz-dense*))

(defun show (what v)
  (declare (type (unsigned-byte 64) v))
  (host-write-string what)
  (host-write-string " ")
  (host-write-hex v 16)
  (host-newline))


;; an all-zero aggregate: C takes one {0} for it, and asks for no more braces
;; around it (-Wmissing-braces is an error). The {0} branch of lower.c only
;; stands for a value that emit_init writes as zero on every leaf, so a
;; shorter array, a boolean that holds an integer, or a nonzero leaf each keep
;; their own initialiser.
(defstruct (z-empty (:conc-name ze-))
  (a 0 :type (unsigned-byte 32))
  (b 0 :type (unsigned-byte 16)))

(defstruct (z-nest (:conc-name zn-) (:include z-empty))
  (c 0 :type (unsigned-byte 8))
  (d 0 :type single-float))

(defparameter *z-empty-vec* (make-array 8 :element-type 'z-nest :initial-contents (loop repeat 8 collect (make-z-nest))))
(declaim (type (simple-array z-nest (8)) *z-empty-vec*))

(defparameter *z-bool* (make-array 4 :element-type 'boolean :initial-contents (list 0 0)))
(declaim (type (simple-array boolean (4)) *z-bool*))

(define-entry main "main" ()
  (show "id" (gzb-id *gz*))
  (show "big 0" (aref (gz-big *gz*) 0))
  (show "big 1" (aref (gz-big *gz*) 1))
  (show "big 69999" (aref (gz-big *gz*) 69999))
  (show "on" (if (gz-on *gz*) 1 0))
  (show "off" (if (gz-off *gz*) 1 0))
  (show "half" (f32-bits (gz-half *gz*)))
  (show "negz" (f64-bits (gz-negz *gz*)))
  (dotimes (i 3)
    (show "pt x" (wrap 32 (gzp-x (aref (gz-pts *gz*) i))))
    (show "pt y" (wrap 32 (gzp-y (aref (gz-pts *gz*) i)))))
  (show "top" (gz-top *gz*))
  (show "dense 0" (aref *gz-dense* 0))
  (show "dense 69999" (aref *gz-dense* 69999))
  (dotimes (i 8)
    (show "empty a" (ze-a (aref *z-empty-vec* i)))
    (show "empty c" (zn-c (aref *z-empty-vec* i))))
  (dotimes (i 4)
    (show "bool" (if (aref *z-bool* i) 1 0))))
