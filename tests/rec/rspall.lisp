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

(defun rsp-random-state (cpu imem pc)
  (dotimes (i 512) (mem-write 64 (+ isa.mips::+rsp-dmem+ (* 8 i)) (rnd 64)))
  (dotimes (i 1024) (mem-write 32 (+ isa.mips::+rsp-imem+ (* 4 i)) (aref imem i)))
  (dotimes (r 32) (setf (aref (isa.mips::mips-gpr cpu) r) (if (= r 0) 0 (rnd-word)) (aref (isa.mips::mips-rspvr cpu) r) (rnd-vector)))
  (setf (isa.mips::mips-rspacch cpu) (rnd-vector) (isa.mips::mips-rspaccm cpu) (rnd-vector) (isa.mips::mips-rspaccl cpu) (rnd-vector)
        (isa.mips::mips-rspvco cpu) (rnd-flags 16) (isa.mips::mips-rspvcc cpu) (rnd-flags 16) (isa.mips::mips-rspvce cpu) (rnd-flags 8)
        (isa.mips::mips-rspdivin cpu) (rnd 16) (isa.mips::mips-rspdivout cpu) (rnd 16) (isa.mips::mips-rspdph cpu) (rnd 1))
  (isa.mips::rsp-set-pc cpu pc)
  cpu)

(defun rsp-judge-insn (name states)
  (let* ((insn (find-insn 'isa.mips::rsp (intern (string-upcase name) :isa.mips))) (imem (make-array 1024 :initial-element #xD))
         (*seed* (+ 1 (insn-match insn))) (runs 0) (native 0) (wrong 0) (cost 0) (where nil))
    (dotimes (i 16) (setf (aref imem (* 8 i)) (rsp-random-word insn i) (aref imem (+ 1 (* 8 i))) 0))
    (multiple-value-bind (code entry table)
        (spu-guest-program 'isa.mips::rsp imem (loop for i below 16 collect (* 32 i)) :cells *rsp-cells*)
      (let ((program (list (coerce code 'list) table entry)))
        (dotimes (i 16)
          (dotimes (s states)
            (let ((cpu (rsp-random-state (isa.mips::make-mips) imem (* 32 i))))
              (multiple-value-bind (state dmem why k n) (rsp-on-spu cpu program 100000)
                (declare (ignore why))
                (incf runs) (incf cost n)
                (when (> k 0) (incf native))
                (dotimes (j k) (isa.mips::rsp-step cpu))
                (let ((a (rsp-bytes-differ state (isa.mips::rsp-state-page cpu) isa.mips::*rsp-state-seen*))
                      (b (rsp-bytes-differ dmem (isa.mips::rsp-dmem-page) '((0 . 4096)))))
                  (when (or a b)
                    (incf wrong)
                    (unless where
                      (setq where (format nil "word ~8,'0X: ~{~A~^, ~}~@[ DMEM ~3,'0X~]" (aref imem (* 8 i))
                                          (remove-duplicates (mapcar #'rsp-field-at a) :test #'string=) (first b))))))))))
        (format t "insn ~A runs ~D spu ~D wrong ~D cost ~D~@[ first ~A~]~%" name runs native wrong (floor cost runs) where)))))
