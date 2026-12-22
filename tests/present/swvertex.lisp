;;;; swvertex.lisp - GPU-free test (present_sw_vertex): the software path runs the vertex program once a draw for each vertex.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; An index buffer names a vertex of a mesh several times. The program here counts its runs and places vertex V of a grid; each
;;;; indexed draw is compared, pixel by pixel, with the same triangles drawn from vertices that are named once.

(in-package :present)

(defconstant +argb+ (texfmt-code isa.rsx::rsx-surf-a8r8g8b8))
(defconstant +at+ #x10000)
(defconstant +indices+ #x40000)
(defvar *g* (make-gfx))
(defparameter *bad* 0)
(defparameter *runs* 0 "the vertex program's runs")
(defparameter *alias* nil "the grid's vertex a vertex number stands for: a list for an array draw, else the number itself")
(defparameter *shift* 0.0 "added to every colour: the guest wrote its vertices again")

(defun want (what got expected)
  (unless (equal got expected) (incf *bad*))
  (format t "~:[WRONG~;ok   ~] ~A: ~A~@[, not ~A~]~%" (equal got expected) what got (and (not (equal got expected)) expected)))

(defun present-sw-program-begin (gfx)
  (declare (ignore gfx))
  (setq *sw-varying-mask* 1 *sw-fs-kills* 0 *sw-fs-writes-depth* 0)
  (setf (aref *sw-varying-interp* 0) (gfx-code shade-interp smooth))
  1)

(defun present-sw-vertex (gfx w v)
  "vertex V of a grid 5 wide over the target, its colour its place's (65536 more: the same place, another colour)"
  (declare (ignore gfx))
  (incf *runs*)
  (let* ((v (if *alias* (nth v *alias*) v)) (g (logand v #xFFFF)) (x (/ (mod g 5) 4.0)) (y (/ (floor g 5) 4.0)))
    (loop for c from 0 for p in (list (- (* 2.0 x) 1.0) (- (* 2.0 y) 1.0) 0.5 1.0) do (setf (sw-vs-out w 0 c) p))
    (loop for c from 0 for p in (list (+ *shift* (* 0.5 x)) (* 0.5 y) (if (< v 65536) 0.25 1.0) 1.0)
          do (setf (sw-vs-out w 1 c) p)))
  nil)

(defun present-sw-fragment (w)
  (dotimes (c 4) (setf (sw-fs-out w 0 c) (sw-fs-in w 0 c)))
  1)

(defun picture ()
  (loop for y below 16 append (loop for x below 16 collect (present-sw-surface-pixel +at+ x y))))

(defun draw (topology count &key indices (type (gfx-code index-type uint16)) (offset 0) restart)
  "a 16 x 16 target cleared and drawn to -> the picture and the runs"
  (let ((gfx *g*))
    (setf (gs pass x) 0 (gs pass y) 0 (gs pass width) 16 (gs pass height) 16 (gs color-target count) 1
          (gs color-target 0 format) +argb+ (gs attachment 0 address) +at+ (gs attachment 0 pitch) 64
          (gs blend 0 write-enable) 1 (gs blend 0 write-mask) 15
          (gs depth test) 0 (gs depth write) 0 (gs stencil test) 0)
    (gfx-clear-masked gfx 1 0 15 0.0 0.0 0.0 0.0 0.0 0 0 0 16 16)
    (present-sw-clear gfx)
    (setf (gs viewport 0 x) 0.0 (gs viewport 0 y) 0.0 (gs viewport 0 width) 16.0 (gs viewport 0 height) 16.0
          (gs viewport 0 min-depth) 0.0 (gs viewport 0 max-depth) 1.0
          (gs scissor 0 x) 0 (gs scissor 0 y) 0 (gs scissor 0 width) 16 (gs scissor 0 height) 16
          (gs primitive topology) topology (gs primitive restart) (if restart 1 0) (gs primitive restart-index) (or restart 0)
          (gs draw kind) (if indices (gfx-code draw-kind indexed) (gfx-code draw-kind direct))
          (gs draw first) 0 (gs draw count) count (gs draw instances) 1 (gs draw vertex-offset) offset
          (gs index type) type (gs index address) +indices+)
    (loop for i in indices for k from 0
          do (if (= type (gfx-code index-type uint16)) (mem-write 16 (+ +indices+ (* 2 k)) i)
                 (mem-write 32 (+ +indices+ (* 4 k)) i)))
    (setq *runs* 0)
    (let ((taken (present-sw-draw gfx)))
      (unless (= taken 1) (incf *bad*) (format t "WRONG a draw was skipped~%")))
    (list (picture) *runs*)))

(defun same (what topology indices runs &rest keys)
  "INDICES drawn as they are and as vertices each named once: one picture, not black, the program run RUNS times"
  (let ((got (apply #'draw topology (length indices) :indices indices keys)) (alone nil))
    (let ((*alias* (mapcar (lambda (i) (+ i (getf keys :offset 0))) indices))) (setq alone (draw topology (length indices))))
    (want (format nil "~A: the picture of vertices named once, not empty, the program's runs of ~D" what (second alone))
          (list (equal (first got) (first alone)) (> (count-if #'plusp (first got)) 100) (second got)) (list t t runs))))

(defparameter *mesh* (loop for y below 4 append (loop for x below 4 for v = (+ (* 5 y) x)
                                                      append (list v (+ v 1) (+ v 5) (+ v 1) (+ v 6) (+ v 5)))))

(present-open 16 16 2)
(let ((list (gfx-code topology triangle-list)) (strip (gfx-code topology triangle-strip)) (u32 (gfx-code index-type uint32)))
  (same "a grid of 32 triangles over 25 vertices" list *mesh* 25)
  (same "the same, the vertices 5 further on" list (loop for i in *mesh* when (>= i 5) collect (- i 5)) 20 :offset 5)
  (same "a strip that names two vertices again" strip '(0 4 20 24 4 0) 4)
  ;; vertices whose numbers begin their search at one place in the table: never mixed up
  (same "vertex numbers 65536 apart, 4 and 20 named again after them" list '(0 4 20 65540 65560 65556 0 4 20) 6 :type u32)
  ;; a restart inside a triangle of a list ends it, and the next index begins one
  (let ((cut (draw list 8 :indices '(0 4 20 7 #xFFFF 4 24 20) :restart #xFFFF)) (whole (draw list 6 :indices '(0 4 20 4 24 20))))
    (want "a list with a restart inside a triangle: the picture of the whole ones, the runs" (list (equal (first cut) (first whole)) (second cut))
          '(t 5)))
  ;; the guest writes its vertices again between two draws: nothing is kept
  (let ((before (draw list 96 :indices *mesh*)) (*shift* 0.5))
    (let ((after (draw list 96 :indices *mesh*)))
      (want "the vertices written again before the next draw: another picture, the runs"
            (list (equal (first before) (first after)) (second after)) '(nil 25)))))
(format t "~D wrong~%" *bad*)
(when (> *bad* 0) (error "present_sw_vertex: ~D wrong" *bad*))
