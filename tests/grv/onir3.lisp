;;;; onir3.lisp - the judge's back end ir3: a machine's graph lowered by src/isel/grvadreno.lisp and run by the guest Adreno, no phone needed.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after judge.lisp, the model's files with ir3exec.lisp, src/isel/grvadreno.lisp and the build's plans of it, and
;;;; before the machine's file. Evaluated only, as ir3exec.lisp is. The kernel draws 64 pixels a work group in the one
;;;; buffer (JUDGE-DWORD), c0.x the line; a program whose delays the hardware would not keep is refused too, since the
;;;; interpreter has no latencies (IR3-CHECK-DELAYS).

(in-package :isel)

(defparameter *judge-ir3-code* #() "the program's words")

(defun judge-ir3-prepare ()
  (let* ((n (grvadreno-compile)) (code (make-array n)))
    (dotimes (i n) (setf (aref code i) (aref *ad-code* i)))
    (setq *judge-ir3-code* code)
    (cond ((= n 0)
           ;; reasons 1 and 6 to 9 name a kind (grvadreno.lisp)
           (format t "ir3: the graph is refused, reason ~D~@[, kind ~A~]~%" *grvadreno-why*
                   (and (member *grvadreno-why* '(1 6 7 8 9)) (first (nth (- *grvadreno-why-kind* 1) (grv-kind-list)))))
           0)
          ((isa.adreno::ir3-check-delays code n)
           (format t "ir3: the program breaks a delay, ~S~%" (isa.adreno::ir3-check-delays code n))
           0)
          (t 1))))

(defun judge-ir3-line (y w)
  (let* ((n (judge-buffer-dwords)) (mem (make-array n)) (consts (make-array 1024 :initial-element 0)))
    (dotimes (i n) (setf (aref mem i) (judge-buffer-dword i)))
    (setf (aref consts 0) y)
    (let ((ended (isa.adreno::ir3-exec *judge-ir3-code* (length *judge-ir3-code*) (ceiling w 64) 64 consts mem (vector 0 0 0 0))))
      (dotimes (x w ended)
        (dotimes (k 4) (setf (aref *judge-line* (+ (* +judge-width+ k) x)) (aref mem (+ (* 256 x) 128 k))))))))

(define-judge-host "ir3" :stage 2 :group 6 :prepare judge-ir3-prepare :line judge-ir3-line)
