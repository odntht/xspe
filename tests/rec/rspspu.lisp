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

(defun rsp-on-spu (cpu words entry constants)
  "WORDS at 4000h run from ENTRY on CPU's state and DMEM -> the state's page, DMEM's page, the SPU, its instructions run"
  (let ((spu (isa.spu::make-spu)) (dmem (isa.mips::rsp-dmem-page)) (state (isa.mips::rsp-state-page cpu)))
    (dotimes (i 4096)
      (setf (aref (isa.spu::spu-ls spu) i) (aref dmem i) (aref (isa.spu::spu-ls spu) (+ #x2000 i)) (aref state i)))
    (loop for (r . v) in constants do (setf (aref (isa.spu::spu-gpr spu) r) v))
    (isa.spu::spu-load-words spu words #x4000)
    (isa.spu::spu-load-words spu (isa.spu::spu-assemble '((isa.spu::stop 0))) #x3000)
    (setf (aref (isa.spu::spu-gpr spu) 0) (ash #x3000 96))
    (isa.spu::spu-start spu entry)
    (let ((n (isa.spu::spu-run spu 1000000)))
      (unless (and (= (isa.spu::spu-status spu) isa.spu::+spu-stopped+) (= (logand (isa.spu::spu-pc spu) #x3FFF8) #x3000))
        (error "the program did not come back: status ~X at ~5,'0X after ~D" (isa.spu::spu-status spu) (isa.spu::spu-pc spu) n))
      (values (subseq (isa.spu::spu-ls spu) #x2000 #x3000) (subseq (isa.spu::spu-ls spu) 0 #x1000) spu (- n 1)))))

(defun rsp-judge (name make words entry constants)
  "MAKE's start (a function of a fresh CPU) on both sides, each result compared -> T when nothing differs"
  (let ((cpu (isa.mips::make-mips)))
    (funcall make cpu)
    (multiple-value-bind (state dmem spu n) (rsp-on-spu cpu words entry constants)
      (declare (ignore spu))
      (let* ((ran (isa.mips::rsp-mix-run cpu))
             (s (rsp-bytes-differ state (isa.mips::rsp-state-page cpu) isa.mips::*rsp-state-seen*))
             (d (rsp-bytes-differ dmem (isa.mips::rsp-dmem-page) '((0 . 4096)))))
        (format t "~A: ~D instructions of the RSP's in ~D of the SPU's; ~D bytes of the state differ, ~D of DMEM~%"
                name ran n (length s) (length d))
        (when s (format t "  the state: ~{~A~^, ~}~%" (remove-duplicates (mapcar #'rsp-field-at s) :test #'string=)))
        (when d (format t "  DMEM from ~3,'0X~%" (first d)))
        (and (null s) (null d))))))
