;;;; wholecode.lisp - what whole.c asks the RSX, printed as C: sums, products and comparisons of floats, whole numbers first
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A group is a list of expressions. Four of them make a fragment program, one for each component of a surface of 32-bit
;;;; floats, so that the exact bits come back. Their numbers are constants of the program's from outside grv's graph (bank
;;;; 1, put in behind the instruction that reads them): the chip works them out and not the compiler. What is right comes
;;;; from core's float arithmetic, rounded to the nearest. The last draws ask what becomes of a whole number between the
;;;; vertex program and the fragment program, and up to which one.
;;;; (rsxcode.lisp, before this file, has what the draws share)
(in-package :isel)

(setq *draw-size* 64 *draw-pixel* 16 *draw-format* 12)
(defparameter *whole-corners* '((-0.5 -0.5) (191.5 -0.5) (-0.5 191.5)) "every pixel's centre is inside")

(defparameter *whole-groups*
  (let ((m 16777215) (n 16777216))
    `(("WHICH COMPONENT IS WHERE" 1 2 3 4)
      ("SUMS TO 2 TO THE 24" (+ ,m 1) (- ,n 1) (+ 8388607 8388608) (- ,n ,m) (+ 8388608 8388608) (- 1 ,n) (+ 12345678 4321) (- 65536 16777215)
       (- (- 0 ,m) 1) (+ ,(- m) ,m) (+ 11184810 5592405) (- 5 7))
      ("PRODUCTS BELOW 2 TO THE 24" (* 4095 4096) (* 255 65793) (* 3 5592405) (* 4097 4095) (* 256 65535) (* 65535 -256) (* 2047 8191) (* 5 3355443))
      ("SHIFTS TO THE RIGHT" ,@(loop for k from 1 to 16 collect `(* ,m (:over 1 ,(ash 1 k)))))
      ("FLOORS OF THEM" ,@(loop for k from 1 to 16 collect `(floor (* ,m (:over 1 ,(ash 1 k)))))
       (floor (* -1 (:over 1 16))) (floor (* ,(- m) (:over 1 256))) (floor (* -16 (:over 1 16))) (floor 0) (floor (* -1 (:over 1 65536))) (floor (* 65535 (:over 1 65536))) (floor (* ,n (:over 1 65536))) (floor ,(- n)))
      ("COMPARISONS THERE" (< ,m ,n) (< ,n ,m) (= ,m ,n) (= ,m ,m) (<= ,n ,m) (<= ,n ,n) (< ,(- n) ,(- m)) (= ,(- m) ,(- n)))
      ("AT 2 TO THE 24 AND ABOVE" (+ ,n 1) (+ ,n 2) (+ ,n 3) (- ,n -1) (+ ,m 2) (+ ,m 3) (* 4096 4096) (* 4097 4097) (* 4099 4095) (* 3 5592406)
       (* 5793 5793) (+ 8388609 8388608))
      ;; not whole numbers any more: how the chip rounds, and whether its MAD does so once or twice
      ("ROUNDING OF A SUM" (+ 1 (:bits #x33800000)) (+ 1 (:bits #x34400000)) (+ 1 (:bits #x33800001)) (- 1 (:bits #x33000000)) (- 1 (:bits #x33000001))
       (+ ,n (:bits #x3F800001)) (- -1 (:bits #x33800001)) (+ (:over 1 3) (:over 2 3)))
      ("ROUNDING OF A PRODUCT" (* (:bits #x3F800001) (:bits #x3F800001)) (* (:bits #x3F800003) (:bits #x3F800003)) (* (:bits #x3FFFFFFF) (:bits #x3FFFFFFF))
       (* (:over 1 3) 3) (* (:bits #x3F800001) (:bits #x3FFFFFFE)) (* (:bits #x3FAAAAAB) (:bits #x3FAAAAAB)) (* (:over 1 10) 10) (* (:bits #x3F800003) (:bits #x3FC00001)))
      ("MAD" (mad (:bits #x3F800001) (:bits #x3F800001) (:bits #xBF800002)) (mad 4095 4096 4095) (mad 4097 4095 1) (mad (:bits #x3FFFFFFF) (:bits #x3FFFFFFF) -4))
      ("FRACTIONS, SMALL AND ODD ONES" (frac (:over 7 4)) (frac (:over -1 4)) (frac (* -1 (:over 1 65536))) (frac 5) (- 0 0) (mov (:bits #x80000000)) (mov (:bits #x00000001))
       (mov (:bits #x007FFFFF)) (+ (:bits #x00800000) (:bits #x80400000)) (* (:bits #x00800000) (:over 1 2)) (mov (:bits #x7FC00000)) (mov (:bits #x7F800000)))
      ("ONE BY" (rcp 3) (rcp 7) (rcp 4096) (rcp ,m)))))

(defun whole-bits (x)
  (cond ((numberp x) (f32-bits (float x 1.0))) ((eq (first x) :bits) (second x)) (t (f32-bits (/ (float (second x) 1.0) (third x))))))
(defun whole-number-p (x) (or (numberp x) (member (first x) '(:bits :over))))
(defun whole-one (p) (if p (f32-bits 1.0) 0))
(defun whole-value (x)
  "what is right for expression X, its bits"
  (if (whole-number-p x)
      (whole-bits x)
      (destructuring-bind (op a &optional b c) (cons (first x) (mapcar #'whole-value (rest x)))
        (ecase op
          (+ (fadd :f32 :rne a b)) (- (fadd :f32 :rne a (fneg :f32 b))) (* (fmul :f32 :rne a b)) (mad (fadd :f32 :rne (fmul :f32 :rne a b) c))
          (floor (fround-int :f32 :rdn a)) (frac (fsub :f32 :rne a (fround-int :f32 :rdn a))) (rcp (fdiv :f32 :rne (f32-bits 1.0) a)) (mov a)
          (< (whole-one (= (flt :f32 a b) 1))) (<= (whole-one (= (fle :f32 a b) 1))) (= (whole-one (= (feq :f32 a b) 1)))))))
(defvar *whole-numbers* nil "the words of bank 1 that a program reads, the last first")
(defun whole-node (x)
  "expression X as a node, its numbers words of bank 1"
  (if (whole-number-p x)
      (progn (push (whole-bits x) *whole-numbers*) (grv "cbank" (grv "const" :imm (1- (length *whole-numbers*))) :imm 1))
      (destructuring-bind (op a &optional b c) (cons (first x) (mapcar #'whole-node (rest x)))
        (flet ((as-float (p) (grv "select" p (grv "const" :imm (f32-bits 1.0)) (grv "const" :imm 0))))
          (ecase op
            (+ (grv "fadd" a b)) (- (grv "fadd" a (grv "xor" b (grv "const" :imm #x80000000)))) (* (grv "fmul" a b)) (mad (grv "fmad" a b c))
            (floor (grv "ffloor" a)) (frac (grv "ffract" a)) (rcp (grv "frcp" a)) (mov a)
            (< (as-float (grv "flt" a b))) (<= (as-float (grv "fle" a b))) (= (as-float (grv "feq" a b))))))))
(defun whole-text (x)
  (cond ((numberp x) (format nil "~A" x))
        ((eq (first x) :bits) (format nil "#~8,'0X" (second x)))
        ((eq (first x) :over) (format nil "~D/~D" (second x) (third x)))
        ((member (first x) '(+ - * < <= =)) (format nil "(~A ~A ~A)" (whole-text (second x)) (first x) (whole-text (third x))))
        (t (format nil "~(~A~)~{ ~A~}" (first x) (mapcar #'whole-text (rest x))))))

(defvar *whole-n* 0 "the draws printed")
(defvar *whole-table* nil)
(defun whole-draw (group texts wants base axis value vertex inputs outputs triangle)
  "one draw, its fragment program's component K node (VALUE K), printed; and its line of the table"
  (let* ((k *whole-n*) (at (+ *draw-fragment* (* #x1000 k))))
    (setq *whole-numbers* nil)
    (draw-graph (list 0 value))
    (let ((n (grvrsx-fp-compile 1)))
      (when (= n 0) (error "wholecode: ~A: no program, reason ~D, kind ~D" group *grx-why* *grx-why-kind*))
      ;; the numbers from outside, behind the instructions that read them
      (let ((numbers (reverse *whole-numbers*)))
        (dotimes (i *grx-npatches*) (setf (aref *grx-code* (aref *grx-patch-at* i)) (nth (aref *grx-patch-from* i) numbers))))
      (draw-c (format nil "whole_fragment_~D" k) (draw-words n #'grvrsx-fp-memory-word))
      (draw-state (format nil "whole_state_~D" k) vertex inputs outputs at (logior (ash (max 2 *grx-registers*) 24) #x400 #x40)))
    (push (format nil "{ \"~A\", 0x~X, WORDS(whole_fragment_~D, whole_state_~D, ~A), {~{ \"~A\",~} }, {~{ 0x~8,'0Xu,~} }, {~{ ~D,~} }, {~{ ~D,~} } },"
                  group at k k triangle texts wants base axis)
          *whole-table*)
    (incf *whole-n*)))

(flet ((position (k) (grv "input" :imm k)) (attribute-3 (k) (grv "input" :imm (+ 12 k))) (texcoord-0 (k) (grv "input" :imm (+ 16 k))))
  (let ((plain (draw-vertex 1 (list 0 #'position))) (passes (draw-vertex #x81 (list 0 #'position) (list 7 #'attribute-3))))
    (draw-triangle "whole_triangle" *whole-corners* nil)
    (loop for (group . questions) in *whole-groups*
          do (loop for four on questions by #'cddddr
                   for q = (loop for i below 4 collect (or (nth i four) 0))
                   do (whole-draw group (mapcar #'whole-text q) (mapcar #'whole-value q) '(0 0 0 0) '(0 0 0 0)
                                  (lambda (k) (whole-node (nth k q))) plain 1 #x20 "whole_triangle")))
    ;; axis: 0 the same everywhere, 1 one more a pixel to the right, 2 one more a pixel down
    (loop for (group base axis value) in (list (list "THE SAME NUMBER AT EACH CORNER" '(12345 65535 16777215 16777216) '(0 0 0 0) #'texcoord-0)
                                               (list "THE SAME NUMBER AT EACH CORNER" '(4095 16383 131071 262143) '(0 0 0 0) #'texcoord-0)
                                               (list "THE SAME NUMBER AT EACH CORNER" '(524287 1048575 2097151 4194303) '(0 0 0 0) #'texcoord-0)
                                               (list "THE SAME NUMBER AT EACH CORNER" '(8388607 8388608 12345678 1) '(0 0 0 0) #'texcoord-0)
                                               (list "ONE MORE FOR EACH PIXEL" '(0 65535 16777000 1024) '(1 1 1 2) #'texcoord-0)
                                               (list "ONE MORE, ROUNDED BY A FLOOR" '(0 65535 4194304 1024) '(1 1 1 2)
                                                     (lambda (k) (grv "ffloor" (grv "fadd" (texcoord-0 k) (grv "const" :imm (f32-bits 0.5)))))))
          for i from 0
          for name = (format nil "whole_corners_~D" i)
          do (draw-triangle name *whole-corners*
                            (loop for (x y) in *whole-corners*
                                  collect (loop for b in base for a in axis collect (float (+ b (case a (0 0) (1 (- x 0.5)) (t (- y 0.5)))) 1.0))))
             (whole-draw group (loop for b in base for a in axis collect (format nil "~D~A" b (nth a '("" " + x" " + y")))) (mapcar #'whole-bits base) base axis
                         value passes 9 #x4020 name))))
(draw-copy)
(format t "#define WHOLE_DRAWS \\~%~{~A \\~%~}~%" (reverse *whole-table*))
