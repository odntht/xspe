;;;; rspthr.lisp - the RSP on its own thread, and in turns with the CPU, ends where the RSP in step ends: a program in IMEM,
;;;; its DMA, an RDP list.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; src/sys/n64/rspthr.lisp: a run on host threads gives the RSP windows of
;;;; time on a thread of its own, and the CPU takes what it left (MI lines,
;;;; DMA's RDRAM lines) at the edges. An RSP program that adds 0 to 19999 in
;;;; a loop (about 80000 instructions, five windows), stores the sum in
;;;; DMEM, sends it to RDRAM by DMA, sends the RDP a list from DMEM (XBUS)
;;;; with a SYNC_FULL (the DP interrupt) and BREAKs (the SP interrupt), runs
;;;; once in step (*SCHED-HOST* 0), once on its thread (1) and once in
;;;; turns (*RSP-TURNS* 1), the CPU
;;;; stepping NOPs 997 PClocks each. All runs must end in the same state:
;;;; the RSP's instructions, the sum in DMEM and in RDRAM, SP_STATUS,
;;;; MI_INTR, DPC_STATUS and the CPU's pc. Evaluated (n64_rspthr) the
;;;; reference has no thread: the second run says so and takes turns;
;;;; lowered (lower_n64_rspthr) the RSP's thread runs it.

(in-package :sys.n64)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rspthr-word (name &rest fields)
    "the RSP's instruction NAME with FIELDS (isa-encode's plist)"
    (apply #'isa-encode 'isa.mips::rsp (find-symbol (symbol-name name) :isa.mips) fields)))

(defmacro rspthr-program ()
  "the program's words, in IMEM's order"
  `(make-array 24 :element-type '(unsigned-byte 32) :initial-contents
       ',(list (rspthr-word 'addiu :rt 1 :rs 0 :imm 0)          ; 0   i = 0
               (rspthr-word 'addiu :rt 2 :rs 0 :imm 20000)      ; 1   n
               (rspthr-word 'addiu :rt 3 :rs 0 :imm 0)          ; 2   sum = 0
               (rspthr-word 'addu :rd 3 :rs 3 :rt 1)            ; 3   sum += i
               (rspthr-word 'addiu :rt 1 :rs 1 :imm 1)          ; 4   i++
               (rspthr-word 'bne :rs 1 :rt 2 :offset -3)        ; 5   to 3 while i /= n
               0                                                ; 6   its delay slot
               (rspthr-word 'sw :rt 3 :rs 0 :imm 0)             ; 7   DMEM[0] = sum
               (rspthr-word 'mtc0 :rt 0 :rd 0)                  ; 8   SP_MEM_ADDR 0
               (rspthr-word 'lui :rt 4 :imm #x0020)             ; 9
               (rspthr-word 'mtc0 :rt 4 :rd 1)                  ; 10  SP_DRAM_ADDR 200000h
               (rspthr-word 'addiu :rt 5 :rs 0 :imm 7)          ; 11
               (rspthr-word 'mtc0 :rt 5 :rd 3)                  ; 12  SP_WR_LEN: 8 bytes to RDRAM
               (rspthr-word 'lui :rt 6 :imm #x2900)             ; 13  SYNC_FULL
               (rspthr-word 'sw :rt 6 :rs 0 :imm #x100)         ; 14
               (rspthr-word 'sw :rt 0 :rs 0 :imm #x104)         ; 15
               (rspthr-word 'addiu :rt 7 :rs 0 :imm 2)          ; 16
               (rspthr-word 'mtc0 :rt 7 :rd 11)                 ; 17  DPC_STATUS: set XBUS
               (rspthr-word 'addiu :rt 8 :rs 0 :imm #x100)      ; 18
               (rspthr-word 'mtc0 :rt 8 :rd 8)                  ; 19  DPC_START 100h
               (rspthr-word 'addiu :rt 9 :rs 0 :imm #x108)      ; 20
               (rspthr-word 'mtc0 :rt 9 :rd 9)                  ; 21  DPC_END 108h: the RDP runs the list
               (rspthr-word 'break)                             ; 22
               0)))

(declaim (type (simple-array u32 (24)) *rspthr-prog*) (type (simple-array u64 (21)) *rspthr-seen*))
(defparameter *rspthr-prog* (rspthr-program))
(defparameter *rspthr-seen* (make-array 21 :element-type '(unsigned-byte 64) :initial-element 0)
  "each run's state: 7 values, the in-step run's, the thread's, then the turns'")

(defun rspthr-run (mode)
  "the program on a reset machine, the RSP in step (MODE 0), on its thread (1) or in turns (2) -> the values, kept"
  (declare (type u8 mode))
  (setq sched:*sched-host* (if (= mode 1) 1 0) *rsp-turns* (if (= mode 2) 1 0) *rsp-windows* 0)
  (n64-reset)
  (rsp-thread-start)
  (dotimes (i 24) (mem-write 32 (+ +imem+ (* 4 i)) (aref *rspthr-prog* i)))
  (dotimes (i 512) (mem-write 64 (+ +dmem+ (* 8 i)) 0))
  (mem-write 64 #x200000 0)
  (bus-write32 #x04080000 0 #xFFFFFFFF)               ; SP_PC 0
  (bus-write32 #x0430000C #x802 #xFFFFFFFF)           ; MI_MASK: the SP's and the DP's lines
  (bus-write32 #x04040010 #x101 #xFFFFFFFF)           ; SP_STATUS: run, interrupt on BREAK
  (setq *cpi* 997 *frame-limit* 0 *insn-limit* 400)
  (n64-run)
  (let ((at (* 7 mode)))
    (setf (aref *rspthr-seen* at) *rsp-insns*
          (aref *rspthr-seen* (+ at 1)) (mem-read 32 +dmem+)
          (aref *rspthr-seen* (+ at 2)) (mem-read 32 #x200000)
          (aref *rspthr-seen* (+ at 3)) *sp-status*
          (aref *rspthr-seen* (+ at 4)) *mi-intr*
          (aref *rspthr-seen* (+ at 5)) *dpc-status*
          (aref *rspthr-seen* (+ at 6)) (mips-pc *cpu*))
    (host-write-string (if (= mode 0) "in step:" (if (= mode 1) "its thread:" "in turns:")))
    (host-write-string " rsp ") (host-write-udec (aref *rspthr-seen* at))
    (host-write-string " dmem ") (host-write-hex (aref *rspthr-seen* (+ at 1)) 8)
    (host-write-string " rdram ") (host-write-hex (aref *rspthr-seen* (+ at 2)) 8)
    (host-write-string " sp ") (host-write-hex (aref *rspthr-seen* (+ at 3)) 4)
    (host-write-string " mi ") (host-write-hex (aref *rspthr-seen* (+ at 4)) 2)
    (host-write-string " dpc ") (host-write-hex (aref *rspthr-seen* (+ at 5)) 4)
    (host-write-string " pc ") (host-write-hex (aref *rspthr-seen* (+ at 6)) 8)
    (host-newline))
  nil)

(define-entry main "main" ()
  (setq *fmt-verbose* 0)
  (n64-power-on)
  (rspthr-run 0)
  (rspthr-run 1)
  (host-write-string (if (= *rsp-thread* 1) "the RSP's thread ran " "the RSP took turns: no thread, "))
  (host-write-string (if (> *rsp-windows* 0) "windows" "no window"))
  (host-newline)
  (rspthr-run 2)
  (host-write-string "the RSP took ") (host-write-udec *rsp-windows*) (host-write-string " turns")
  (host-newline)
  (let ((same t))
    (dotimes (k 14) (unless (= (aref *rspthr-seen* (mod k 7)) (aref *rspthr-seen* (+ k 7))) (setq same nil)))
    (host-write-string (if same "the same state" "DIFFER"))
    (host-newline))
  0)
