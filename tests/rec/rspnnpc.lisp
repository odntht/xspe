;;;; rspnnpc.lisp - the RSP's nnpc is nobody's between two steps: a step sets it to npc + 4 before anything reads it
;;;; (src/isa/mips/exec.lisp). Each instruction, sixteen words of it, steps from one state with three values of nnpc, as a
;;;; next instruction and in a taken branch's slot; everything after the step is the same.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :rec)

(defun step-from (cpu word pc slot nnpc)
  "all of CPU's state after a step of WORD at PC with NNPC there; SLOT: in the slot of a branch to 800h"
  (let ((*seed* (+ word pc)))
    (rsp-random-registers cpu pc)
    (mem-write 32 (+ isa.mips::+rsp-imem+ pc) word)
    (dotimes (i 512) (mem-write 64 (+ isa.mips::+rsp-dmem+ (* 8 i)) (* (+ i 1) #x0123456789ABCD)))
    (when slot (setf (isa.mips::mips-bd cpu) 1 (isa.mips::mips-npc cpu) #x800))
    (setf (isa.mips::mips-nnpc cpu) nnpc)
    (isa.mips::rsp-step cpu)
    (list (coerce (isa.mips::rsp-state-page cpu) 'list) (loop for i below 512 collect (mem-read 64 (+ isa.mips::+rsp-dmem+ (* 8 i)))))))

(let ((cpu (isa.mips::make-mips)) (steps 0) (read nil))
  (dolist (insn (isa-insn-list 'isa.mips::rsp))
    (let ((*seed* 1))
      (dotimes (i 16)
        (let ((word (rsp-random-word insn i)) (pc (* 32 i)))
          (dolist (slot '(nil t))
            (let ((first (step-from cpu word pc slot (logand (+ pc 8) #xFFC))))
              (dolist (nnpc '(0 #x5A8))
                (incf steps)
                (unless (equal first (step-from cpu word pc slot nnpc)) (pushnew (insn-name insn) read)))))))))
  (format t "~D instructions, ~D steps with another nnpc: ~:[~:*~{~(~A~)~^ ~} read it~;none reads it~]~%"
          (length (isa-insn-list 'isa.mips::rsp)) steps (null read)))
