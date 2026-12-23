;;;; spublock.lisp - a program of the SPU made by src/rec/emitspu.lisp, run in the SPU's own executor.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What the loop of spuloop.lisp leaves in the local store is compared, every byte of it, with the same loop in
;;;; Lisp; the words and the instructions they are stand in the golden file.

(in-package :rec)

;;; ---- run and compare -------------------------------------------------------------------------------

(defun spu-lane-loop-run (words lane-fn count &key (in #x0000) (out #x1000) (code #x4000) (back #x3000))
  "run WORDS over COUNT quadwords -> wrong bytes of the whole local store, and the instructions run"
  (let ((cpu (isa.spu::make-spu)) (want nil) (bad 0) (seed 1))
    (dotimes (i 8192)
      (setq seed (logand (+ (* seed 1103515245) 12345) #x7FFFFFFF))
      (setf (aref (isa.spu::spu-ls cpu) i) (logand (ash seed -16) 255)))
    ;; the first lanes: the ends of the range
    (isa.spu::spu-ls-store cpu in 8 #xFFFF7FFF80000000)
    (isa.spu::spu-load-words cpu words code)
    (isa.spu::spu-load-words cpu (isa.spu::spu-assemble '((isa.spu::stop 0))) back)
    (setq want (copy-seq (isa.spu::spu-ls cpu)))
    (dotimes (k (* 8 count))
      (let ((v (funcall lane-fn (logior (ash (aref want (+ in (* 2 k))) 8) (aref want (+ in (* 2 k) 1))))))
        (setf (aref want (+ out (* 2 k))) (ldb (byte 8 8) v) (aref want (+ out (* 2 k) 1)) (ldb (byte 8 0) v))))
    (loop for (r . v) in (list (cons 3 in) (cons 4 out) (cons 5 count) (cons 0 back))
          do (setf (aref (isa.spu::spu-gpr cpu) r) (ash v 96)))
    (isa.spu::spu-start cpu code)
    (let ((n (isa.spu::spu-run cpu 100000)))
      (unless (= (isa.spu::spu-status cpu) isa.spu::+spu-stopped+)
        (error "the program did not return: status ~X at ~X" (isa.spu::spu-status cpu) (isa.spu::spu-pc cpu)))
      (dotimes (i (length want)) (unless (= (aref want i) (aref (isa.spu::spu-ls cpu) i)) (incf bad)))
      ;; less the stop it returned to
      (values bad (- n 1)))))

(defun spu-lane-loop-report (hint)
  (spu-lane-loop '(vmap 16 (lambda (a) (wrap 16 (+ a 1))) (:reg x)) :hint hint)
  (let ((words (spu-program-words 0)))
    (format t "words:~{ ~8,'0X~}~%" words)
    (dolist (i (reverse *spu-code*))
      (cond ((null (cdr i)) (format t "~(~A~):~%" (car i)))
            ((eq (car i) :hint) (format t "  a hint: ~(~A~) goes to ~(~A~)~%" (second i) (third i)))
            (t (format t "  ~(~A~)~{ ~(~A~)~}~%" (car i)
                       (loop for (f . v) in (cdr i)
                             collect (format nil "~A=~A" f (cond ((or (integerp v) (spu-label-p v)) v) (t (format nil "r~D" (spu-register v))))))))))
    (format t "registers changed: r6 to r~D~%" (spu-program-top))
    (multiple-value-bind (wrong n) (spu-hints-wrong words) (format t "~D hint~:P, ~D wrong~%" n (length wrong)))
    (dolist (count '(1 2 7 256))
      (multiple-value-bind (bad n) (spu-lane-loop-run words (lambda (a) (logand (+ a 1) #xFFFF)) count)
        (format t "~D quadword~:P: ~D wrong bytes, ~D instructions~%" count bad n)))))

(let ((*print-pretty* nil))
  (spu-lane-loop-report nil)
  (spu-lane-loop-report t))
