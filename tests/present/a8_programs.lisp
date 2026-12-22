;;;; a8_programs.lisp - GPU-free test (present_a8_programs_{a610,a830}): where the fragment programs lie, and when their store starts over.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A program begins at a multiple of 128 bytes. On an Adreno 830 a draw whose program began 64 bytes beside one had every
;;;; pixel wrong; the Adreno 610 runs both. Programs of several lengths, each draw's SP_PS_BASE as its commands have it. Then a
;;;; full store: it starts over once no draw of the ring can still read what lies there.

(in-package :present-a8-inplace-test)

(defparameter *program* 1 "the draw's program: its hash")
(defparameter *length* 2 "and its instructions")
(defun present::a8r-fp-hash () *program*)
(defun present::a8r-fp-compile ()
  (setf (aref isel::*ad-code* 0) (ir3-encode "bary.f" :full 1 :repeat 3 :ei 1 :src1_r 1 :dst 4
                                             :src1 (ir3-encode "#mulitsrc-immed" :immed 0)
                                             :src2 (ir3-encode "#multisrc-gpr" :src 0)))
  (loop for i from 1 below (- *length* 1) do (setf (aref isel::*ad-code* i) (ir3-encode "nop")))
  (setf (aref isel::*ad-code* (- *length* 1)) (ir3-encode "end")
        isel::*ad-footprint* 2 isel::*ad-stack* 0 isel::*ad-full-quad* 0 isel::*ad-cb-n* 0)
  *length*)

(defun program-address ()
  "SP_PS_BASE as the open command buffer leaves it, from the store's start"
  (let ((m (aref (isa.adreno::kmd-map present::*a8r-k*) 0)) (at present::*a8r-cmd-base*) (value nil))
    (loop while (< at present::*a8r-cmd-at*)
          do (let* ((w (isa.adreno::host-adreno-map-read32 m (* 4 at))) (n (if (= (ash w -28) 4) (logand w 127) (logand w 16383))))
               (when (= (ash w -28) 4)
                 (dotimes (i n)
                   (when (= (+ (ldb (byte 18 8) w) i) (isa.adreno:adreno-reg "SP_PS_BASE"))
                     (setq value (isa.adreno::host-adreno-map-read32 m (* 4 (+ at i 1)))))))
               (setq at (+ at n 1))))
    (- value (ldb (byte 32 0) (aref (isa.adreno::kmd-iova present::*a8r-k*) 1)))))

(defun in-flight () (count-if #'plusp present::*a8r-ring-ts*))

(let ((gfx (make-gfx)) (seen nil))
  (begin gfx)
  (loop for n in '(2 10 17 2 26 3) for p from 1
        do (setq *program* p *length* n)
           (want (format nil "a program of ~D instructions: taken" n) (draw gfx 0) 1)
           (want "it begins at a multiple of 128 bytes, at no other's place"
                 (list (mod (program-address) 128) (and (member (program-address) seen) t)) '(0 nil))
           (push (program-address) seen))
  (setq *program* 1)
  (draw gfx 0)
  (want "the first again: at its place" (program-address) (car (last seen)))
  ;; the store full, a batch in the ring and one open
  (present::a8r-flush-batch)
  (draw gfx 0)
  (want "one batch with the GPU, one open" (list (in-flight) present::*a8r-pending*) '(1 1))
  (setf present::*a8r-nprog* present::+a8r-programs+ *program* 7)
  (want "a program more than the store holds: taken" (draw gfx 0) 1)
  (want "at the store's start, no draw before it still in the ring" (list (program-address) (in-flight) present::*a8r-pending*) '(4096 0 1))
  ;; no room for the next program's bytes, and a ring that cannot be drained: no program at all, not one at the store's address 0
  (let ((flush (symbol-function 'present::a8r-flush-batch)) (next present::*a8r-prog-next*) (n present::*a8r-nprog*))
    (setf (symbol-function 'present::a8r-flush-batch) (lambda () 0) present::*a8r-prog-next* (- present::+a8r-prog-bytes+ 128) *program* 8)
    (want "no room and the ring not drained: the program, the programs held" (list (present::a8r-program gfx) (- present::*a8r-nprog* n))
          '(#xFFFFFFFF 0))
    (setf (symbol-function 'present::a8r-flush-batch) flush present::*a8r-prog-next* next)))
(done "present_a8_programs")
