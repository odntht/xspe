;;;; a8_reads.lisp - GPU-free test (present_a8_reads_{a610,a830}): a vertex carries the varyings its draw's fragment program reads.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A pair that has 13 varyings, as the RSX's; each program reads one or two of them, or none. A triangle whose varyings all
;;;; differ goes into the vertex buffer, and the program, on the reference Adreno (ir3exec.lisp), gets its corners as the chip
;;;; would hand them over: each output is the varying the program names. The vertex is the position and what is read.

(in-package :present)

(defparameter *bad* 0)
(defparameter *program* nil "the draw's program: the pair's inputs its outputs are, 4 input + component; 63 the window position's w")

(defun want (what got expected)
  (unless (equal got expected) (incf *bad*))
  (format t "~:[WRONG~;ok   ~] ~A: ~A~@[, not ~A~]~%" (equal got expected) what got (and (not (equal got expected)) expected)))

;; the pair's hooks: input 0 the window position, 14 the facing, 15 none, the others varyings 0 to 12
(defun present-grv-fp-input (input back)
  (declare (ignore back))
  (case input (0 +grv-in-position+) (14 +grv-in-facing+) (15 255) (otherwise (- input 1))))
(defun present-grv-fp-hash () (+ 1 (reduce (lambda (h k) (+ (* 65 h) k 1)) *program* :initial-value 0)))
(defun present-grv-fp-writes-depth () 0)
(defun present-grv-fp-graph ()
  (isel::grv-reset)
  (let ((s (isel::grv "state0" :imm 0)))
    (loop for k in *program* for c from 0 do (setq s (isel::grv "output" s (isel::grv "input" :imm k) :imm c)))
    (unless *program* (setq s (isel::grv "output" s (isel::grv "const" :imm #x3F800000) :imm 0)))
    (isel::grv-root s))
  1)

(defun value (v c corner) (float (+ (* 100 v) (* 10 c) corner) 1.0))

(defun draw-program (program gfx)
  "PROGRAM's varyings, and its outputs at the triangle's corners"
  (setq *program* program)
  (let* ((p (a8r-program gfx)) (nvary (a8r-nvary)) (n (aref *a8r-p-n* p)) (code (make-array n))
         (vm (aref (isa.adreno::kmd-map *a8r-k*) 2)) (pm (aref (isa.adreno::kmd-map *a8r-k*) 1)) (inputs (make-array 1024 :initial-element 0)))
    (dotimes (r 3)
      (setf (aref (list-of-corners r) 0) r)
      (dotimes (k 3) (setf (sw-v r k) 0.0))
      (setf (sw-v r 3) (value 16 0 r))
      (dotimes (v 16) (dotimes (c 4) (setf (sw-v r (+ 4 (* 4 v) c)) (value v c r)))))
    (setq *sw-ntri* 1)
    (setf (aref *sw-tkind* 0) 0)
    (a8r-vertices-at nvary 0 0)
    (dotimes (r 3)
      (dotimes (k (* 4 nvary))
        (setf (aref inputs (+ (* 8 k) r)) (isa.adreno::host-adreno-map-read32 vm (+ *a8r-vtx-at* (* 16 (+ nvary 1) (isa.adreno::host-adreno-map-read32 vm (* 4 r)))
                                                                              16 (* 4 k))))))
    (dotimes (i n)
      (let ((at (+ (aref *a8r-p-at* p) (* 8 i))))
        (setf (aref code i) (logior (isa.adreno::host-adreno-map-read32 pm at) (ash (isa.adreno::host-adreno-map-read32 pm (+ at 4)) 32)))))
    (isa.adreno::ir3-exec code n 1 8 (make-array 1024 :initial-element 0) (make-array 16 :initial-element 0) (vector 0 0 0 0) inputs)
    (list nvary
          (loop for r below 3
                collect (loop for c below (length program) collect (bits-f32 (aref (aref isa.adreno::*ix-regs* r) (+ isel::+ad-fs-out+ c))))))))

(defun list-of-corners (r) (case r (0 *sw-ta*) (1 *sw-tb*) (t *sw-tc*)))

(defun check (what program varyings gfx)
  (want what (draw-program program gfx)
        (list varyings
              (loop for r below 3
                    collect (loop for k in program collect (if (= k 63) (value 16 0 r) (value (- (ash k -2) 1) (logand k 3) r)))))))

(setq isa.adreno::*kmd-kernel* :kgsl isa.adreno::*kmd-trace* nil isa.adreno::*kmd-maps* nil *a8r-dispatch-mode* 1)
(a8r-open)
(let ((gfx (make-gfx)))
  (dotimes (i 2)
    (check "input 4's x and y: one varying" '(16 17) 1 gfx)
    (check "inputs 9 and 2: two" '(36 11) 2 gfx)
    (check "input 5 and the window position's w: two" '(21 63) 2 gfx)
    (check "the last varying alone" '(55) 1 gfx)
    (check "no varying: one all the same" '() 1 gfx)))
(want "programs compiled, each once" *a8r-fp-compiled* 5)
(format t "~D wrong~%" *bad*)
(when (> *bad* 0) (error "present_a8_reads: ~D wrong" *bad*))
