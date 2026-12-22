;;;; grvwork.lisp - the work of a grv program counted in core's kinds (src/core/grvwork.lisp), on graphs small enough to count by hand.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(defvar *w-frame* (make-array 8192 :element-type 'u32 :initial-element 0))
(defvar *w-banks* (make-array 4096 :element-type 'u32 :initial-element 0))
(defvar *w-tally* nil)
(defvar *w-mem* (make-array 64 :element-type 'u32 :initial-element 0))
(defun grvrun-load (binding addr) (declare (type u32 binding addr) (ignorable binding)) (aref *w-mem* (logand (ash addr -2) 63)))
(defun grvrun-store (binding addr val)
  (declare (type u32 binding addr val) (ignorable binding))
  (setf (aref *w-mem* (logand (ash addr -2) 63)) val)
  nil)

(defun w-run (items wave block-items)
  "the graph on ITEMS items one at a time, told to a tally; BLOCK-ITEMS items in a row are a block"
  (setf (aref *w-frame* +gf-ctl+) 1)
  (grvrun-prepare)
  (setq *w-tally* (grv-tally-begin wave))
  (let ((run (symbol-function 'gr-node)))
    (setf (symbol-function 'gr-node)
          (lambda (x mask frame banks)
            (grv-tally-node *w-tally* x (lambda (a) (aref *gr-val* (* 8 a))))
            (funcall run x mask frame banks)))
    (dotimes (i items)
      (unless (= (grvrun-wave *w-frame* *w-banks* i 0 0 0) 0) (error "the graph did not run: ~D" *grvrun-why*))
      (grv-tally-item *w-tally* (floor i block-items)))
    (setf (symbol-function 'gr-node) run))
  (dolist (form '(:lane :wave :shared))
    (format t "  ~(~A~):~{ ~{~(~A~) ~,2F~}~}~%" form
            (mapcar (lambda (c) (list (car c) (cdr c))) (grv-work (grv-tally-runs *w-tally* form) items)))))

(defun w-out (v) (grv-root (grv "store" (grv "state0" :imm 1) (grv "const" :imm 0) v)))

;; 1. straight line: a division by a constant power of two is a shift, by another number a division
(format t "straight line~%")
(grv-reset)
(let ((id (grv "group-id" :imm 0)))
  (w-out (grv "add" (grv "udiv" id (grv "const" :imm 8)) (grv "udiv" id (grv "const" :imm 3)))))
(w-run 8 4 4)

;; 2. a loop of (id & 3) + 1 turns, one add and one compare a turn beside its counter's: 1 2 3 4 turns, 2.5 on average;
;;    a wave of 4 makes the longest's 4 for all. The loop branches once a turn
(format t "a loop of 1 to 4 turns~%")
(grv-reset)
(let* ((id (grv "group-id" :imm 0)) (one (grv "const" :imm 1)) (zero (grv "const" :imm 0))
       (n (grv "and" id (grv "const" :imm 3))) (r (grv-theta-open 2))
       (i (grv-arg r 0 +grv-u32+)) (s (grv-arg r 1 +grv-u32+)))
  (grv-stage 0 (grv "add" i one))
  (grv-stage 1 (grv "mul" s id))
  (grv-stage 2 (grv "ult" i n))
  (grv-region-close r 3)
  (grv-stage 0 zero)
  (grv-stage 1 one)
  (w-out (grv-out (grv-theta r 2) 1 +grv-u32+)))
(w-run 8 4 4)

;; 3. what a block shares: id >> 2 is one value for its 4 items, and the product made of it; the last add is each item's
(format t "a value of the block~%")
(grv-reset)
(let* ((id (grv "group-id" :imm 0)) (b (grv "shr" id (grv "const" :imm 2))))
  (w-out (grv "add" (grv "mul" b b) id)))
(w-run 8 4 4)

;; 4. a kind whose work is not known is refused by name
(format t "a kind of no known work~%")
(grv-reset)
(grv-root (grv "ddx" (grv "group-id" :imm 0)))
(grv-dead)
(multiple-value-bind (work why) (grv-work (make-array *grv-n* :initial-element 1) 1)
  (format t "  work ~A: ~A~%" work why))
