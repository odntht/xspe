;;;; spurtaskcode.lisp - what spurtask.c is made with, printed as C: a whole task of the N64's RSP (tests/rec/rsptask.lisp) as a
;;;; script of an SPU's runs. The task is a game's: neither it nor what this prints belongs into a tree.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Between two runs the PPU answers what the RSP asked: a value of COP0, a DMA's bytes, an instruction of its own. In the
;;;; script these are the words of the two pages that are not as the run before left them. A run of it is: the program's
;;;; number, how many words, (index value) of each, and the sum (spurspallcode.lisp's) of what must come back.
(in-package :rec)

(defparameter *task-seen* (append '((0 . #x1000)) (mapcar (lambda (p) (cons (+ #x1000 (car p)) (+ #x1000 (cdr p)))) isa.mips::*rsp-state-seen*)
                                  '((#x1F00 . #x1F40) (#x1F80 . #x1F8C)))
  "the bytes of the two pages that say anything")

(defun page-word (page at) (logior (ash (aref page at) 24) (ash (aref page (+ at 1)) 16) (ash (aref page (+ at 2)) 8) (aref page (+ at 3))))

(defun print-task (task)
  (let ((programs nil) (last (make-array 2048 :initial-element 0)) (runs 0) (words 0))
    (format t "/* made by tests/lv2/spurtaskcode.lisp */~%static const uint32_t script[] = {~%")
    (setq *task-run*
          (lambda (program before state dmem)
            (let ((k (or (position program programs :test #'eq) (progn (setq programs (append programs (list program))) (1- (length programs)))))
                  (patches nil) (sum 0))
              (loop for (a . b) in *task-seen*
                    do (loop for at from a below b by 4
                             for i = (ash at -2)
                             for v = (page-word before (if (< at #x1000) at (+ at #x1000)))
                             for w = (if (< at #x1000) (page-word dmem at) (page-word state (- at #x1000)))
                             do (unless (= v (aref last i)) (push (cons i v) patches))
                                (setf (aref last i) w)
                                (incf sum (* w (sum-factor at)))))
              (format t "~Du, ~Du,~:{ ~Du,0x~X,~} 0x~8,'0Xu,~%" k (length patches) (mapcar (lambda (p) (list (car p) (cdr p))) (reverse patches)) (ldb (byte 32 0) sum))
              (incf runs) (incf words (length patches)))))
    (let ((right (task-judge task)))
      (format t "};~%")
      (unless right (error "task ~D does not end as the RSP did" (first task))))
    (loop for (code nil entry) in programs for k from 0
          do (print-words (format nil "jobs_~D" k) (coerce (spu-job-program entry) 'list))
             (print-words (format nil "code_~D" k) (append code (loop repeat (mod (- (length code)) 4) collect 0))))
    (format t "static const struct program programs[] = {~%")
    (loop for nil in programs for k from 0
          do (format t "{ \"program ~D\", jobs_~D, code_~D, ~D, sizeof jobs_~D, ~D, sizeof code_~D },~%" k k k +spu-jobs+ k #x3000 k))
    (format t "};~%#define SCRIPT_RUNS ~Du~%#define TASK_INSNS ~Du~%" runs (third task))
    (format t "static const uint32_t seen[][2] = {~{{~{~D, ~D~}}~^, ~}};~%" (mapcar (lambda (p) (list (car p) (cdr p))) *task-seen*))))

(print-task *task*)
