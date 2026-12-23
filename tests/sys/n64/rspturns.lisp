;;;; rspturns.lisp - the RSP's blocks in turns with the CPU's: the RSP gets each PClock once, and when it does is the guest's
;;;; to say, not the host's.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; src/sys/n64/loop.lisp, RSP-TURN; a part of rsprec.lisp's program (lower_n64_rsprec), with both processors in blocks.
;;;;
;;;; Each PClock once: the RSP counts for longer than a field, so a vertical blank comes while it runs. The blank syncs with
;;;; *NOW* at its deadline, and the CPU takes a window and more for an instruction, so it has always passed the deadline and
;;;; the RSP has always had its turn. The RSP's instructions are read in the middle of its run: PClocks given twice show
;;;; there, and no longer after its BREAK.
;;;;
;;;; The guest's to say: the CPU runs 64 small blocks one after another, so that a code region of 2 KiB fills up all the
;;;; time, and takes the RSP's interrupt: how far it was, and Count, go to RDRAM. If a full region gave the RSP a turn, the
;;;; interrupt would come at another time than with room for every block.

(in-package :sys.n64)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun turns-word (isa name &rest fields)
    (apply #'isa-encode isa (find-symbol (symbol-name name) :isa.mips) fields)))

(defmacro turns-words (n &rest forms)
  "N words, the FORMS' and zeros behind them"
  `(make-array ,n :element-type '(unsigned-byte 32) :initial-contents
       ',(let ((w (mapcar (lambda (f) (if (consp f) (apply #'turns-word f) f)) (mapcar (lambda (f) (if (consp f) (mapcar #'eval f) f)) forms))))
           (append w (loop repeat (- n (length w)) collect 0)))))

(declaim (type (simple-array u32 (16)) *turns-rsp* *turns-irq*))
(defparameter *turns-rsp*
  (turns-words 16
    ('isa.mips::rsp 'addiu :rt 1 :rs 0 :imm 0)
    ('isa.mips::rsp 'lui :rt 2 :imm 6)                 ; 393216 rounds: 2.4 million PClocks
    ('isa.mips::rsp 'addiu :rt 3 :rs 0 :imm 0)
    ('isa.mips::rsp 'addu :rd 3 :rs 3 :rt 1)
    ('isa.mips::rsp 'addiu :rt 1 :rs 1 :imm 1)
    ('isa.mips::rsp 'bne :rs 1 :rt 2 :offset -3)
    0
    ('isa.mips::rsp 'sw :rt 3 :rs 0 :imm 0)
    ('isa.mips::rsp 'break)))
(defparameter *turns-irq*
  ;; the exception vector: t0 and Count to 80003000h, then a count of its own in t2
  (turns-words 16
    ('isa.mips::vr4300 'lui :rt 26 :imm #x8000)
    ('isa.mips::vr4300 'mfc0 :rt 27 :rd 9)
    ('isa.mips::vr4300 'sw :rt 8 :rs 26 :imm #x3000)
    ('isa.mips::vr4300 'sw :rt 27 :rs 26 :imm #x3004)
    ('isa.mips::vr4300 'addiu :rt 10 :rs 10 :imm 1)
    ('isa.mips::vr4300 'beq :rs 0 :rt 0 :offset -2)
    0))

(defmacro turns-cpu-word (i k)
  "word K of the CPU's block I at 80001000h: t0 += 1, t1 += t0, on to the next, its slot"
  `(case ,k
     (0 ,(turns-word 'isa.mips::vr4300 'addiu :rt 8 :rs 8 :imm 1))
     (1 ,(turns-word 'isa.mips::vr4300 'addu :rd 9 :rs 9 :rt 8))
     (2 (logior ,(turns-word 'isa.mips::vr4300 'j :target 0) (logand (ash (+ #x1000 (* 16 (logand (+ ,i 1) 63))) -2) #x3FFFFFF)))
     (t 0)))

(defun turns-start (turns region cpi)
  "the programs on a reset machine, the RSP in step (TURNS 0) or in turns (1), with REGION bytes for code, CPI PClocks an instruction"
  (declare (type u8 turns) (type u32 region cpi))
  (setq sched:*sched-host* 0 *rsp-turns* turns rec::*rsp-rec-enabled* 1 rec::*rec-region-limit* region rec::*rec-room-wanted* 0)
  (rec:rec-reset)
  (n64-reset)
  (rsp-thread-start)
  (dotimes (i 16) (mem-write 32 (+ +imem+ (* 4 i)) (aref *turns-rsp* i)) (mem-write 32 (+ #x180 (* 4 i)) (aref *turns-irq* i)))
  (rsp-imem-written 0 64)
  (dotimes (i 64) (dotimes (k 4) (mem-write 32 (+ #x1000 (* 16 i) (* 4 k)) (turns-cpu-word i k))))
  (mem-write 64 #x3000 0)
  (mips-reset *cpu* #x80001000)
  (dotimes (r 32) (setf (aref (mips-gpr *cpu*) r) 0))
  (setf (aref (mips-cop0 *cpu*) 12) #x401)            ; Status: the RCP's interrupt taken
  (bus-write32 #x04400018 #x20D #xFFFFFFFF)           ; VI_V_SYNC: NTSC's 525 half lines
  (bus-write32 #x0440001C #xC15 #xFFFFFFFF)           ; VI_H_SYNC
  (bus-write32 #x04080000 0 #xFFFFFFFF)               ; SP_PC 0
  (bus-write32 #x0430000C #x2 #xFFFFFFFF)             ; MI_MASK: the SP's line
  (setq *cpi* cpi *frame-limit* 0 *n64-stop* 0)
  nil)

(defun turns-middle (turns region)
  "the RSP's instructions after 120 of the CPU's, a field among them, while it still runs"
  (declare (type u8 turns) (type u32 region))
  (turns-start turns region 16400)
  (bus-write32 #x04040010 #x101 #xFFFFFFFF)           ; SP_STATUS: run, interrupt on BREAK
  (setq *insn-limit* 120)
  (n64-run)
  (host-write-string (if (= turns 0) "in step:" "in turns:"))
  (host-write-string " the RSP at ") (host-write-udec *rsp-insns*)
  (host-write-string " after ") (host-write-udec *frames*) (host-write-string (if (= (logand *sp-status* sp-halt) 0) " fields, still running" " fields, halted"))
  (host-newline)
  *rsp-insns*)

(defun turns-interrupt (region)
  "in turns: when the RSP's interrupt reached the CPU, as Count and how far the CPU was"
  (declare (type u32 region))
  (turns-start 1 region 997)
  (bus-write32 #x04040010 #x101 #xFFFFFFFF)
  (setq *insn-limit* 2800)
  (n64-run)
  (host-write-string (if (= region 2048) "in turns, 2 KiB of code:" "in turns:"))
  (host-write-string " the interrupt at t0 ") (host-write-udec (mem-read 32 #x3000))
  (host-write-string " Count ") (host-write-hex (mem-read 32 #x3004) 8)
  (host-write-string ", then ") (host-write-udec (aref (mips-gpr *cpu*) 10)) (host-write-string " rounds")
  (host-newline)
  (mem-read 64 #x3000))

(defun turns-main ()
  (let* ((all rec::*rec-region-limit*) (step (turns-middle 0 0)) (turns (turns-middle 1 0)) (at (turns-interrupt 0)) (resets rec::*rec-resets*)
         (small (turns-interrupt 2048)))
    (declare (type u32 all) (type u64 step turns at resets small))
    (setq rec::*rec-region-limit* all *rsp-turns* 0)
    (host-write-string "each PClock once: ") (host-write-string (if (= step turns) "yes" "NO"))
    (host-write-string "; every block dropped again and again: ") (host-write-string (if (> rec::*rec-resets* (+ resets 10)) "yes" "NO"))
    (host-write-string ", and nothing changes by it: ") (host-write-string (if (= at small) "yes" "NO"))
    (host-newline))
  nil)
