;;;; waits.lisp - a program that only waits: its turns counted at once end where running each one ends (src/sys/n64/waits.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Our own programs in RDRAM (physical 1000h, run from kseg1). The machine runs each to an odd instruction limit twice: with
;;;; *IDLE-SKIP* 1, a turn that is proved to change nothing counted for all that follow it up to the next event, and with 0,
;;;; each instruction run. Both runs must end with the same instructions, registers, pc, cycles, Count, instructions retired
;;;; (which Random follows), time and frames. A loop that asks a device leaves with Count in T2, the time at which it saw the
;;;; change: a skip that is an instruction too long or too short shows there.
;;;;
;;;; Then the loops that change something, or that ask for what moves with time: no turn of theirs may be counted.

(in-package :sys.n64)

(defun wait-run (skip words r1 before)
  "WORDS at A000_1000h, R1 its R1, BEFORE called on the machine, run to 100001 instructions with *IDLE-SKIP* SKIP -> the
   machine's state after, the skips and the instructions counted"
  (n64-power-on)
  (n64-reset)
  (loop for w in words for a from #x1000 by 4 do (mem-write 32 a w))
  (mips-reset *cpu* #xA0001000)
  (setf (aref (mips-gpr *cpu*) 1) r1)
  (loop for (r v) in '((4 #xA4600000) (5 #xA4400000) (6 #xA4500000) (7 #xA4040000) (8 #xA4300000) (9 #xA0002000))
        do (setf (aref (mips-gpr *cpu*) r) (wrap 64 (sext 32 v))))
  (setq core::*wait-pause* 0 core::*wait-pass* 0 *rsp-thread* 0 *frame-limit* 0 *insn-limit* 100001 *cpi* 1 *idle-skip* skip *idle-skips* 0 *idle-insns* 0 *audio-on* 0)
  (funcall before)
  (n64-run)
  (list (list *insns* (mips-pc *cpu*) (mips-cycles *cpu*) (aref (mips-cop0 *cpu*) 9) (mips-retired *cpu*) *now* *frames*
              (mips-hi *cpu*) (mips-lo *cpu*) (coerce (mips-gpr *cpu*) 'list) *rsp-insns* *sp-status* *mi-intr*)
        *idle-skips* *idle-insns*))

(defun wait-case (name waits words &key (r1 0) (before (lambda () nil)))
  "WAITS: may its turns be counted?"
  (let ((on (wait-run 1 words r1 before)) (off (wait-run 0 words r1 before)))
    (format t "~A: ~A, ~A~%" name
            (if (equal (first on) (first off)) "the same end" "ANOTHER END")
            (cond ((and waits (> (second on) 0) (> (third on) 0)) "turns counted")
                  ((and (not waits) (= (second on) 0)) "none counted, as it must be")
                  (waits "NO TURN COUNTED") (t "TURNS COUNTED THAT ARE NOT ALIKE")))
    (unless (and (= (second off) 0) (= (third off) 0)) (format t "~A: counted with the skip off~%" name))
    (unless (equal (first on) (first off)) (format t "  with ~S~%  without ~S~%" on off))))

(defconstant mfc0-t2-count #x400A4800)
(defconstant wait-here #x1000FFFF)                        ; BEQ R0, R0, -1

(defun a-dma () (pi-write 0 #x10000) (pi-write 4 #x10001000) (pi-write #x14 #x40) (pi-write #x18 #x12) (pi-write #x1C 7) (pi-write #x20 3)
  (pi-write #xC #xFFF))
(defun a-sound () (ai-write 0 #x10000) (ai-write #x10 1000) (ai-write 8 1) (ai-write 4 #x400))
(defun a-picture () (vi-write #x18 525 #xFFFFFFFF) (vi-write #x1C 3093 #xFFFFFFFF))

;; only a branch
(wait-case "a branch to itself" t (list wait-here 0))
(wait-case "a branch to itself, a register computed in its slot" t (list wait-here #x24030007))              ; ADDIU V1, R0, 7
(wait-case "JALR R1, R1: its first turn links, its second leaves" nil '(#x00200809 0) :r1 #xFFFFFFFFA0001000)
;; a device asked until it changes: LW V0 / ANDI / BNE back / NOP, then Count
(wait-case "PI_STATUS until the DMA is over" t (list #x8C820010 #x30430003 #x1460FFFD 0 mfc0-t2-count wait-here 0) :before #'a-dma)
(wait-case "the same, the load in the branch's slot" t (list #x8C820010 #x30430003 #x1460FFFE #x8C820010 mfc0-t2-count wait-here 0) :before #'a-dma)
(wait-case "the same, a likely branch" t (list #x8C820010 #x30430003 #x5460FFFE #x8C820010 mfc0-t2-count wait-here 0) :before #'a-dma)
(wait-case "the boot program's: 28 NOPs, then the question" t
           (append (make-list 28 :initial-element 0) (list #x3C0BA460 #x8D6B0010 #x316B0001 #x1560FFE0 0 mfc0-t2-count wait-here 0)) :before #'a-dma)
(wait-case "MI_INTR until the PI's line" t (list #x8D020008 #x30430010 #x1060FFFD 0 mfc0-t2-count wait-here 0) :before #'a-dma)
(wait-case "the VI's line until 200" t (list #x8CA20010 #x284300C8 #x1460FFFD 0 mfc0-t2-count wait-here 0) :before #'a-picture)
(wait-case "two registers in a turn" t (list #x8D020008 #x8C830010 #x30630001 #x1460FFFC 0 mfc0-t2-count wait-here 0) :before #'a-dma)
(wait-case "a turn with a multiply" t (list #x8C820010 #x30430003 #x00420018 #x00001812 #x30430003 #x1460FFFA 0 mfc0-t2-count wait-here 0)
           :before #'a-dma)
;; the RSP runs beside it: a loop of 900 turns and its BREAK. In turns with the CPU it does nothing to the CPU before its
;; window's edge, but a read of its own registers brings it up to that moment; in step it may raise its interrupt at any
;; instruction
(defun an-rsp (thread)
  (lambda ()
    (a-dma)
    (loop for w in '(#x20080384 #x2108FFFF #x1500FFFE 0 #x0000000D) for a from +imem+ by 4 do (mem-write 32 a w))
    (rsp-imem-written 0 20)
    (setq *rsp-thread* thread *rsp-given* *now* *rsp-edge* (+ *now* +rsp-window+))
    (rsp-set-pc *rsp* 0)
    (sp-write #x10 #x101)))                               ; halt cleared, an interrupt on its break
(defparameter *ask-pi* (list #x8C820010 #x30430003 #x1460FFFD 0 mfc0-t2-count wait-here 0))
(defparameter *ask-sp* (list #x8CE20010 #x30430001 #x1060FFFD 0 mfc0-t2-count #x1000FFFF #x25290001))
(wait-case "PI_STATUS while the RSP takes turns" t *ask-pi* :before (an-rsp 2))
(wait-case "SP_STATUS while the RSP takes turns" nil *ask-sp* :before (an-rsp 2))
(wait-case "SP_STATUS while the RSP runs in step" nil *ask-sp* :before (an-rsp 0))
(wait-case "PI_STATUS while the RSP runs in step, then stands still" t *ask-pi* :before (an-rsp 0))
;; its interrupt, taken by a handler that keeps Count in T3 and waits: it comes at the RSP's BREAK, not at the next event
(defun and-listens (before)
  (lambda ()
    (funcall before)
    (loop for w in '(#x400B4800 #x1000FFFF 0) for a from #x180 by 4 do (mem-write 32 a w))      ; MFC0 T3, Count / here / NOP
    (mi-write #xC 2)                                                                            ; the SP's line enabled
    (setf (aref (mips-cop0 *cpu*) 12) #x401)))                                                  ; Status: IP2, interrupts on
(wait-case "the RSP's interrupt while PI_STATUS is asked, in step" t *ask-pi* :before (and-listens (an-rsp 0)))
(wait-case "the RSP's interrupt while PI_STATUS is asked, in turns" t *ask-pi* :before (and-listens (an-rsp 2)))
;; what may not be counted
(wait-case "AI_LEN, which moves with time" nil (list #x8CC20004 #x1440FFFE 0 mfc0-t2-count #x1000FFFF #x25290001) :before #'a-sound)
;; (taken before, and nobody gives it back)
(wait-case "the SP's semaphore, which a read takes" nil (list #x8CE2001C #x1440FFFE 0 mfc0-t2-count #x1000FFFF #x25290001)
           :before (lambda () (sp-read #x1C)))
(wait-case "a turn that counts itself" nil (list #x8C820010 #x25290001 #x30430003 #x1460FFFC 0 mfc0-t2-count #x1000FFFF #x25290001) :before #'a-dma)
(wait-case "a turn of 200 instructions" nil
           (append (make-list 195 :initial-element 0) (list #x3C0BA460 #x8D6B0010 #x316B0001 #x1560FF39 0 mfc0-t2-count #x1000FFFF #x25290001)) :before #'a-dma)
(wait-case "a turn that stores" nil (list #x8C820010 #xAD220000 #x30430003 #x1460FFFC 0 mfc0-t2-count #x1000FFFF #x25290001) :before #'a-dma)
(wait-case "a turn that asks Count" nil (list #x8C820010 #x40034800 #x24030000 #x30430003 #x1460FFFB 0 mfc0-t2-count #x1000FFFF #x25290001) :before #'a-dma)
(wait-case "the cartridge, asked again" nil (list #x3C0BB000 #x8D620000 #x1000FFFE #x25290001))
