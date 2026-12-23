;;;; spurspcode.lisp - what spursp.c is made with, printed as C: a program of the N64's RSP in an SPU's words, and what a
;;;; run of it begins and must end with (core.cmake)
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What a run must end with is the RSP's own executor's (tests/rec/rspmix.lisp).
(in-package :rec)

(defun print-pages (name &rest pages)
  (format t "static const uint8_t ~A[~D] = {" name (* 4096 (length pages)))
  (dolist (p pages) (dotimes (i 4096) (when (= (mod i 32) 0) (terpri)) (format t "~D," (aref p i))))
  (format t "~%};~%"))

(defun print-rsp-job (programs make)
  "the header of spursp.c: PROGRAMS, each (name words origin entry), and MAKE's start and what a run must end with"
  (let ((cpu (isa.mips::make-mips)) (dmem nil) (state nil))
    (funcall make cpu)
    (setq dmem (isa.mips::rsp-dmem-page) state (isa.mips::rsp-state-page cpu))
    ;; as many instructions as it likes
    (loop for b in '(0 1 #x86 #xA0) for i from (- +rsp-left+ #x2000) do (setf (aref state i) b))
    (format t "/* made by tests/lv2/spurspcode.lisp */~%")
    (loop for (nil words nil entry) in programs for k from 0
          do (print-words (format nil "spu_jobs_~D" k) (coerce (spu-job-program entry) 'list))
             (print-words (format nil "spu_code_~D" k) (append words (loop repeat (mod (- (length words)) 4) collect 0))))
    (format t "static const struct program programs[] = {~%")
    (loop for (name nil origin nil) in programs for k from 0
          do (format t "{ \"~A\", spu_jobs_~D, spu_code_~D, ~D, sizeof spu_jobs_~D, ~D, sizeof spu_code_~D },~%"
                     name k k +spu-jobs+ k origin k))
    (format t "};~%")
    (print-pages "rsp_start" dmem state)
    (format t "#define RSP_INSNS ~Du~%" (isa.mips::rsp-mix-run cpu))
    (print-pages "rsp_want" (isa.mips::rsp-dmem-page) (isa.mips::rsp-state-page cpu))
    (format t "static const uint32_t rsp_seen[][2] = {{0, 4096}~{, {~{~D, ~D~}}~}};~%"
            (mapcar (lambda (p) (list (+ 4096 (car p)) (+ 4096 (cdr p)))) isa.mips::*rsp-state-seen*))))

(print-rsp-job (list (cons "ordered, no hint" (rsp-program isa.mips::*rsp-mix* :hints nil))
                     (cons "ordered, hinted" (rsp-program isa.mips::*rsp-mix*)))
               #'isa.mips::rsp-mix-state)
