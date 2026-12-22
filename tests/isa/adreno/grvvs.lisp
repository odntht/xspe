;;;; grvvs.lisp - vsgraphs.lisp's graphs through grvadreno.lisp's vertex stage, run on the guest Adreno against grvrun.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Eight vertices. Inputs 0 to 2 a position, 12 to 15 a colour, each in the register component the draw's fetch puts it
;;;; (*AD-INLOC*: from r3); the position leaves in r0, output slot 3 in r1, slot 1 in r2 (*AD-OUTLOC*), and slot 2, which
;;;; nobody reads, not at all. Constant bank 0 the program's constants, those it asks for loaded (*AD-CB-SRC*).

(in-package :present)

(defvar *gvs-banks* (make-array 4096 :element-type 'u32 :initial-element 0))
(dotimes (i 2048) (setf (aref *gvs-banks* i) (gvs-bank-word i)))
(defparameter *bad* 0)
(defparameter *slots* 3 "the output slots the draw reads")

(defun gvs-word (k l) "vertex L's input component K" (f32-bits (/ (- (mod (+ (* 13 l) (* 7 k)) 32) 11) 4.0)))

(defun gvs-run (g)
  (let ((frame (make-array 8192 :element-type 'u32 :initial-element 0)) (n 0) (code nil))
    (gvs-graph g)
    (isel::grv-dead)
    (dotimes (k 16) (dotimes (l 8) (setf (aref frame (+ isel::+gf-in+ (* 8 k) l)) (gvs-word k l))))
    (setf (aref frame isel::+gf-ctl+) 255 (aref frame (+ isel::+gf-ctl+ 1)) 255)
    (isel::grvrun frame *gvs-banks*)
    (gvs-graph g)
    (setq n (isel::grvadreno-compile-vs *slots*))
    (when (= n 0)
      (format t "graph ~D: refused, why ~D~%" g isel::*grvadreno-why*)
      (return-from gvs-run n))
    (setq code (subseq isel::*ad-code* 0 n))
    (let ((consts (make-array 1024 :initial-element 0)) (wrong 0) (late (isa.adreno::ir3-check-delays code n)))
      (dotimes (s isel::*ad-cb-n*) (setf (aref consts (+ isel::+ad-cb-base+ s)) (aref *gvs-banks* (aref isel::*ad-cb-src* s))))
      (isa.adreno::ir3-exec code n 1 8 consts (make-array 16 :initial-element 0) (vector 0 0 0 0) nil
                            (lambda (gpr l)
                              (dotimes (k 12) (setf (aref gpr k) #xDEAD))
                              (dolist (k '(0 1 2 12 13 14 15)) (setf (aref gpr (aref isel::*ad-inloc* k)) (gvs-word k l)))))
      (dotimes (k 16)
        (let ((at (aref isel::*ad-outloc* k)))
          (unless (= at isel::+ad-no-inloc+)
            (dotimes (l 8)
              (let ((ours (aref (aref isa.adreno::*ix-regs* l) at)) (ref (aref frame (+ isel::+gf-out+ (* 8 k) l))))
                (unless (= ours ref)
                  (when (< (incf wrong) 4) (format t "[output ~D vertex ~D: ~8,'0X not ~8,'0X] " k l ours ref))))))))
      (when late (format t "a result read too soon: ~A~%" late))
      (when (or late (> wrong 0)) (incf *bad*))
      (format t "graph ~D: ~D instructions, ~D constants, ~D registers: ~:[~D differ~;grvrun's~]~%"
              g n isel::*ad-cb-n* isel::*ad-footprint* (= wrong 0) wrong))
    n))

(dotimes (k 64) (setf (aref isel::*ad-inloc* k) isel::+ad-no-inloc+ (aref isel::*ad-outloc* k) isel::+ad-no-inloc+))
(loop for k in '(0 1 2 12 13 14 15) for at from 12 do (setf (aref isel::*ad-inloc* k) at))
(dotimes (c 4) (setf (aref isel::*ad-outloc* c) c (aref isel::*ad-outloc* (+ 12 c)) (+ 4 c) (aref isel::*ad-outloc* (+ 4 c)) (+ 8 c)))
(gvs-run 0)
(gvs-run 1)
(gvs-run 2)
;; the slot nobody read, read: the program is longer, its inputs a register on
(loop for k in '(0 1 2 12 13 14 15) for at from 16 do (setf (aref isel::*ad-inloc* k) at))
(dotimes (c 4) (setf (aref isel::*ad-outloc* (+ 8 c)) (+ 12 c)))
(setq *slots* 4)
(gvs-run 0)
;; an input the draw does not give
(setf (aref isel::*ad-inloc* 13) isel::+ad-no-inloc+)
(gvs-run 0)
;; the fragment stage after them, as before: its colour in r1
(isel::grv-reset)
(isel::grv-root (isel::grv "output" (isel::grv "state0" :imm 0) (gvs-c 1) :imm 0))
(format t "a fragment program after them: ~D instructions, ~D registers~%" (isel::grvadreno-compile-fs) isel::*ad-footprint*)
(format t "~D wrong~%" *bad*)
(when (> *bad* 0) (error "adreno_grvvs: ~D wrong" *bad*))
