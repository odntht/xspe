;;;; rspspu.lisp - a program of the N64's RSP in an SPU's words, run in the SPU's own executor and judged by the RSP's.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Both begin with the same state and the same DMEM (rspmix.lisp). Afterwards all of DMEM and what the RSP can see of
;;;; its state must be the same, byte for byte (rspstate.lisp), and the SPU's side must say how many instructions it ran.

(in-package :rec)

(defun rsp-bytes-differ (a b pieces)
  "the places in PIECES, (first . past the last), where the pages A and B are not the same"
  (loop for (from . to) in pieces append (loop for i from from below to unless (= (aref a i) (aref b i)) collect i)))

(defun rsp-field-at (i)
  "the name of the state's field that has byte I"
  (let ((f (find-if (lambda (f) (<= (second f) i)) isa.mips::*rsp-state-offsets* :from-end t)))
    (if (fourth f) (format nil "~(~A~) ~D" (first f) (floor (- i (second f)) (third f))) (format nil "~(~A~)" (first f)))))

(defconstant +rsp-left+ #x2F80)          ; how many instructions may run; behind it, why the run stopped and how many ran
(defconstant +rsp-back+ #x2FC0)          ; where the program comes back to

(defvar *spu-clock* nil "nil, or (cycles instructions pairs surprises) so far: the runs go by SPU-TIMED-RUN (sputime.lisp) then")

(defun rsp-on-spu (cpu program left &optional before)
  "PROGRAM, (words origin entry), run on CPU's state and DMEM for LEFT instructions at most -> the state's page, DMEM's
   page, why it stopped, the RSP's instructions run, the SPU's. BEFORE is given the local store before the run"
  (destructuring-bind (words origin entry) program
    (let ((spu (isa.spu::make-spu)) (dmem (isa.mips::rsp-dmem-page)) (state (isa.mips::rsp-state-page cpu)))
      (flet ((word (at) (isa.spu::spu-ls-load spu at 4)))
        (dotimes (i 4096)
          (setf (aref (isa.spu::spu-ls spu) i) (aref dmem i) (aref (isa.spu::spu-ls spu) (+ #x2000 i)) (aref state i)))
        (isa.spu::spu-ls-store spu +rsp-left+ 4 left)
        (when before (funcall before (isa.spu::spu-ls spu)))
        (isa.spu::spu-load-words spu words origin)
        (isa.spu::spu-load-words spu (isa.spu::spu-assemble '((isa.spu::stop 0))) +rsp-back+)
        (setf (aref (isa.spu::spu-gpr spu) 0) (ash +rsp-back+ 96))
        (isa.spu::spu-start spu entry)
        (let ((n (if *spu-clock*
                     (let ((l (multiple-value-list (funcall 'spu-timed-run spu 1000000))))
                       (setq *spu-clock* (mapcar #'+ *spu-clock* l))
                       (second l))
                     (isa.spu::spu-run spu 1000000))))
          (unless (and (= (isa.spu::spu-status spu) isa.spu::+spu-stopped+)
                       (= (logand (isa.spu::spu-pc spu) #x3FFF8) +rsp-back+))
            (error "the program did not come back: status ~X at ~5,'0X after ~D" (isa.spu::spu-status spu)
                   (isa.spu::spu-pc spu) n))
          (values (subseq (isa.spu::spu-ls spu) #x2000 #x3000) (subseq (isa.spu::spu-ls spu) 0 #x1000)
                  (word (+ +rsp-left+ 4)) (word (+ +rsp-left+ 8)) (- n 1)))))))

(defun rsp-program (words &rest options)
  "the RSP's WORDS, from IMEM address 0 on, as (words origin entry) for an SPU; OPTIONS are SPU-GUEST-PROGRAM's"
  (let ((imem (make-array 1024 :initial-element 0)))
    (loop for w in words for i from 0 do (setf (aref imem i) w))
    (multiple-value-bind (code entry table) (apply #'spu-guest-program 'isa.mips::rsp imem '(0) options)
      (list (coerce code 'list) table entry))))

(defun rsp-judge (name make program)
  "MAKE's start (a function of a fresh CPU) on both sides, each result compared -> T when nothing differs"
  (let ((cpu (isa.mips::make-mips)))
    (funcall make cpu)
    (multiple-value-bind (state dmem why k n) (rsp-on-spu cpu program 100000)
      (let* ((ran (isa.mips::rsp-mix-run cpu))
             (s (rsp-bytes-differ state (isa.mips::rsp-state-page cpu) isa.mips::*rsp-state-seen*))
             (d (rsp-bytes-differ dmem (isa.mips::rsp-dmem-page) '((0 . 4096)))))
        (format t "~A: ~D instructions of the RSP's in ~D of the SPU's, stopped for ~D after ~D; ~D bytes of the state differ, ~D of DMEM~%"
                name ran n why k (length s) (length d))
        (when s (format t "  the state: ~{~A~^, ~}~%" (remove-duplicates (mapcar #'rsp-field-at s) :test #'string=)))
        (when d (format t "  DMEM from ~3,'0X~%" (first d)))
        (and (null s) (null d) (= k ran))))))
