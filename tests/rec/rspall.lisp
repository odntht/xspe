;;;; rspall.lisp - one instruction of the N64's RSP at a time, as an SPU's program, on random states against the RSP itself.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; For each instruction of the ISA's own description: sixteen words of it, every element among them, the other fields at
;;;; random; behind each a NOP, which is a branch's delay slot, and BREAKs. Each word runs from several states: a vector
;;;; register is one end of the range in every lane, or lanes of which half are such ends; VCO, VCC and VCE are all ones,
;;;; all zeros or random; the scalars and DMEM likewise. A line says how many runs the SPU did itself, how many ended
;;;; otherwise than RSP-STEP, and in what.

(in-package :rec)

(defvar *seed* 1)
(defun rnd (bits)
  (let ((v 0))
    (dotimes (i (ceiling bits 16) (ldb (byte bits 0) v))
      (setq *seed* (ldb (byte 31 0) (+ (* *seed* 1103515245) 12345)) v (logior (ash v 16) (ldb (byte 16 12) *seed*))))))
(defun pick (list) (nth (mod (rnd 16) (length list)) list))
(defun rnd-end () (pick '(0 1 #x7FFF #x8000 #xFFFF #xFFFE #x4000 #xC000)))
(defun rnd-word () (if (= (rnd 2) 0) (pick '(0 1 #x7FFFFFFF #x80000000 #xFFFFFFFF #xFF8 #xFFF #x1000)) (rnd 32)))
(defun rnd-vector ()
  (let ((v 0) (same (and (= (rnd 1) 0) (rnd-end))))
    (dotimes (i 8 v) (setq v (logior (ash v 16) (or same (if (= (rnd 1) 0) (rnd-end) (rnd 16))))))))
(defun rnd-flags (bits) (ldb (byte bits 0) (pick (list 0 #xFFFF (rnd 16)))))

(defun rsp-random-word (insn i)
  "the I-th word of INSN"
  (let ((w (insn-match insn)))
    (loop for (f pos width) in (insn-fields insn) for name = (symbol-name f)
          for v = (cond ((string= name "E") i)
                        ;; a branch or a jump to one of the BREAKs
                        ((and (string= name "OFFSET") (= width 16)) (+ 1 (rnd 1)))
                        ((string= name "TARGET") (logior (ash (rnd 16) 10) (* 8 (rnd 4)) 3))
                        ((string= name "RD") (if (member (symbol-name (insn-name insn)) '("MFC0" "MTC0") :test #'string=) i (rnd 5)))
                        ((and (string= name "IMM") (= (rnd 1) 0)) (pick '(0 1 #x7FFF #x8000 #xFFFF)))
                        (t (rnd width)))
          do (setq w (logior w (ash (ldb (byte width 0) v) pos))))
    w))

(defun rsp-random-registers (cpu pc)
  (dotimes (r 32) (setf (aref (isa.mips::mips-gpr cpu) r) (if (= r 0) 0 (rnd-word)) (aref (isa.mips::mips-rspvr cpu) r) (rnd-vector)))
  (setf (isa.mips::mips-rspacch cpu) (rnd-vector) (isa.mips::mips-rspaccm cpu) (rnd-vector) (isa.mips::mips-rspaccl cpu) (rnd-vector)
        (isa.mips::mips-rspvco cpu) (rnd-flags 16) (isa.mips::mips-rspvcc cpu) (rnd-flags 16) (isa.mips::mips-rspvce cpu) (rnd-flags 8)
        (isa.mips::mips-rspdivin cpu) (rnd 16) (isa.mips::mips-rspdivout cpu) (rnd 16) (isa.mips::mips-rspdph cpu) (rnd 1))
  (isa.mips::rsp-set-pc cpu pc)
  cpu)

(defparameter *seen-fields*
  (remove-if-not (lambda (f) (some (lambda (p) (and (<= (car p) (second f)) (< (second f) (cdr p)))) isa.mips::*rsp-state-seen*))
                 isa.mips::*rsp-state-offsets*)
  "the fields of the state that the RSP's instructions use")

(defun seen-values (cpu)
  "their values, one after another"
  (loop for (name nil nil n) in *seen-fields*
        for v = (funcall (symbol-function (intern (format nil "MIPS-~A" name) :isa.mips)) cpu)
        append (if n (loop for k below n collect (aref v k)) (list v))))

(defun seen-places ()
  "((name address bytes) ...) in the local store, in the same order"
  (loop for (name at bytes n) in *seen-fields*
        append (if n (loop for k below n collect (list (format nil "~(~A~) ~D" name k) (+ #x2000 at (* k bytes)) bytes))
                   (list (list (format nil "~(~A~)" name) (+ #x2000 at) bytes)))))

(defun rsp-judge-insn (name states)
  (let* ((insn (find-insn 'isa.mips::rsp (intern (string-upcase name) :isa.mips))) (imem (make-array 1024 :initial-element #xD))
         (*seed* (+ 1 (insn-match insn))) (runs 0) (native 0) (wrong 0) (cost 0) (where nil)
         (spu (isa.spu::make-spu)) (ls (isa.spu::spu-ls spu)) (cpu (isa.mips::make-mips)) (places (seen-places))
         (dmem (make-array 512)))
    (dotimes (i 16) (setf (aref imem (* 8 i)) (rsp-random-word insn i) (aref imem (+ 1 (* 8 i))) 0))
    (dotimes (i 1024) (mem-write 32 (+ isa.mips::+rsp-imem+ (* 4 i)) (aref imem i)))
    (dotimes (i 512)
      (setf (aref dmem i) (rnd 64))
      (mem-write 64 (+ isa.mips::+rsp-dmem+ (* 8 i)) (aref dmem i))
      (isa.spu::spu-ls-store spu (* 8 i) 8 (aref dmem i)))
    (multiple-value-bind (code entry table)
        (spu-guest-program 'isa.mips::rsp imem (loop for i below 16 collect (* 32 i)) :cells *rsp-cells*)
      (isa.spu::spu-load-words spu (coerce code 'list) table)
      (isa.spu::spu-load-words spu (isa.spu::spu-assemble '((isa.spu::stop 0))) +rsp-back+)
      (dotimes (i 16)
        (dotimes (s states)
          (rsp-random-registers cpu (* 32 i))
          (loop for (nil at bytes) in places for v in (seen-values cpu) do (isa.spu::spu-ls-store spu at bytes v))
          (isa.spu::spu-ls-store spu +rsp-left+ 4 1000)
          (setf (aref (isa.spu::spu-gpr spu) 0) (ash +rsp-back+ 96))
          (isa.spu::spu-start spu entry)
          (let* ((n (isa.spu::spu-run spu 1000000)) (k (isa.spu::spu-ls-load spu (+ +rsp-left+ 8) 4)) (bad nil))
            (unless (= (logand (isa.spu::spu-pc spu) #x3FFF8) +rsp-back+)
              (error "~A: the program did not come back: ~5,'0X" name (isa.spu::spu-pc spu)))
            (incf runs) (incf cost n)
            (when (> k 0) (incf native))
            (dotimes (j k) (isa.mips::rsp-step cpu))
            (loop for (what at bytes) in places for v in (seen-values cpu)
                  ;; where nothing ran, nnpc may be another: a step sets it before anything reads it (isa/mips/exec.lisp)
                  unless (or (= v (isa.spu::spu-ls-load spu at bytes)) (and (= k 0) (equal what "nnpc"))) do (push what bad))
            ;; DMEM: both sides against what it was, and then as it was again
            (dotimes (j 512)
              (let ((a (mem-read 64 (+ isa.mips::+rsp-dmem+ (* 8 j)))) (b (isa.spu::spu-ls-load spu (* 8 j) 8)) (was (aref dmem j)))
                (unless (= a b) (push (format nil "DMEM ~3,'0X" (* 8 j)) bad))
                (unless (= a was) (mem-write 64 (+ isa.mips::+rsp-dmem+ (* 8 j)) was))
                (unless (= b was) (isa.spu::spu-ls-store spu (* 8 j) 8 was))))
            (when bad
              (incf wrong)
              (unless where (setq where (format nil "word ~8,'0X: ~{~A~^, ~}" (aref imem (* 8 i)) (reverse bad)))))))))
    (format t "insn ~A runs ~D spu ~D wrong ~D cost ~D~@[ first ~A~]~%" name runs native wrong (floor cost runs) where)))
