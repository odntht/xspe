;;;; rsprec.lisp - the RSP's blocks on its own thread end where the RSP in step ends, a hundred times over.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; src/rec/n64x86.lisp recompiles the RSP, and in a run on host threads
;;;; its blocks are translated and run on the RSP's thread
;;;; (src/sys/n64/rspthr.lisp) while the CPU's thread translates and runs
;;;; the VR4300's, in one code region (src/rec/n64.lisp: the translation
;;;; lock, and a drop of every block only with the RSP's thread out of its
;;;; window). The RSP program of rspthr.lisp (a loop of 20000 adds in about
;;;; five windows, a store to DMEM, a DMA to RDRAM, an RDP list, BREAK) runs
;;;; while the CPU runs a loop of its own from RDRAM (KSEG0 80001000h),
;;;; recompiled too, 400 instructions of 997 PClocks. The code region is cut
;;;; to 2 KiB (*REC-REGION-LIMIT*), so that the blocks of both drop each
;;;; other again and again: the RSP's thread asks the CPU's for room, the
;;;; CPU's waits for the RSP's window before it drops them. Each run must
;;;; end in the same state: the RSP's instructions, the sum in DMEM and in
;;;; RDRAM, SP_STATUS, MI_INTR, DPC_STATUS, the CPU's pc, its loop's sum and
;;;; its instructions. The runs: the RSP interpreted in step (the
;;;; reference), its blocks in step, then its blocks on its thread a hundred
;;;; times. Then the blocks in turns with the CPU's, on one thread
;;;; (rspturns.lisp). Lowered only (lower_n64_rsprec): a reference Lisp has
;;;; no thread and runs no machine code.

(in-package :sys.n64)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rsprec-word (isa name &rest fields)
    "the instruction NAME of ISA (isa.mips::rsp, isa.mips::vr4300) with FIELDS (isa-encode's plist)"
    (apply #'isa-encode isa (find-symbol (symbol-name name) :isa.mips) fields)))

(defmacro rsprec-program ()
  "the RSP's words, in IMEM's order (rspthr.lisp's)"
  `(make-array 24 :element-type '(unsigned-byte 32) :initial-contents
       ',(let ((r 'isa.mips::rsp))
           (list (rsprec-word r 'addiu :rt 1 :rs 0 :imm 0)          ; 0   i = 0
                 (rsprec-word r 'addiu :rt 2 :rs 0 :imm 20000)      ; 1   n
                 (rsprec-word r 'addiu :rt 3 :rs 0 :imm 0)          ; 2   sum = 0
                 (rsprec-word r 'addu :rd 3 :rs 3 :rt 1)            ; 3   sum += i
                 (rsprec-word r 'addiu :rt 1 :rs 1 :imm 1)          ; 4   i++
                 (rsprec-word r 'bne :rs 1 :rt 2 :offset -3)        ; 5   to 3 while i /= n
                 0                                                  ; 6   its delay slot
                 (rsprec-word r 'sw :rt 3 :rs 0 :imm 0)             ; 7   DMEM[0] = sum
                 (rsprec-word r 'mtc0 :rt 0 :rd 0)                  ; 8   SP_MEM_ADDR 0
                 (rsprec-word r 'lui :rt 4 :imm #x0020)             ; 9
                 (rsprec-word r 'mtc0 :rt 4 :rd 1)                  ; 10  SP_DRAM_ADDR 200000h
                 (rsprec-word r 'addiu :rt 5 :rs 0 :imm 7)          ; 11
                 (rsprec-word r 'mtc0 :rt 5 :rd 3)                  ; 12  SP_WR_LEN: 8 bytes to RDRAM
                 (rsprec-word r 'lui :rt 6 :imm #x2900)             ; 13  SYNC_FULL
                 (rsprec-word r 'sw :rt 6 :rs 0 :imm #x100)         ; 14
                 (rsprec-word r 'sw :rt 0 :rs 0 :imm #x104)         ; 15
                 (rsprec-word r 'addiu :rt 7 :rs 0 :imm 2)          ; 16
                 (rsprec-word r 'mtc0 :rt 7 :rd 11)                 ; 17  DPC_STATUS: set XBUS
                 (rsprec-word r 'addiu :rt 8 :rs 0 :imm #x100)      ; 18
                 (rsprec-word r 'mtc0 :rt 8 :rd 8)                  ; 19  DPC_START 100h
                 (rsprec-word r 'addiu :rt 9 :rs 0 :imm #x108)      ; 20
                 (rsprec-word r 'mtc0 :rt 9 :rd 9)                  ; 21  DPC_END 108h: the RDP runs the list
                 (rsprec-word r 'break)                             ; 22
                 0))))

(defmacro rsprec-cpu-program ()
  "the CPU's loop at 80001000h: t0 counts, t1 sums it, forever"
  `(make-array 6 :element-type '(unsigned-byte 32) :initial-contents
       ',(let ((v 'isa.mips::vr4300))
           (list (rsprec-word v 'addiu :rt 8 :rs 8 :imm 1)          ; 0  t0++
                 (rsprec-word v 'addu :rd 9 :rs 9 :rt 8)            ; 1  t1 += t0
                 (rsprec-word v 'bne :rs 8 :rt 10 :offset -3)       ; 2  to 0 while t0 /= t2
                 0                                                  ; 3  its delay slot
                 (rsprec-word v 'beq :rs 0 :rt 0 :offset -5)        ; 4  to 0
                 0))))                                              ; 5  its delay slot

(defconstant +rsprec-runs+ 100 "runs with the RSP's blocks on its thread")

(declaim (type (simple-array u32 (24)) *rsprec-prog*) (type (simple-array u32 (6)) *rsprec-cpu*)
         (type (simple-array u64 (9)) *rsprec-ref* *rsprec-seen*))
(defparameter *rsprec-prog* (rsprec-program))
(defparameter *rsprec-cpu* (rsprec-cpu-program))
(defparameter *rsprec-ref* (make-array 9 :element-type '(unsigned-byte 64) :initial-element 0)
  "the reference run's state")
(defparameter *rsprec-seen* (make-array 9 :element-type '(unsigned-byte 64) :initial-element 0)
  "the last run's state")

(defun rsprec-run (mode rec reset)
  "the programs on a reset machine, the RSP in step (MODE 0) or on its thread (1), its blocks off (REC 0) or on
   (1), the code region cut to 2 KiB -> the state, in *rsprec-seen*. RESET 1 drops the code cache and clears
   *rec-room-wanted* first; 0 leaves the 2 KiB region and any open room request across consecutive threaded runs
   so a request raised late in one run is served on the next rather than wiped by a manual rec-reset."
  (declare (type u8 mode rec reset))
  (setq sched:*sched-host* mode rec::*rsp-rec-enabled* rec rec::*rec-region-limit* 2048)
  (when (= reset 1)
    (setq rec::*rec-room-wanted* 0)
    (rec:rec-reset))
  (n64-reset)
  (rsp-thread-start)
  (dotimes (i 24) (mem-write 32 (+ +imem+ (* 4 i)) (aref *rsprec-prog* i)))
  (rsp-imem-written 0 96)
  (dotimes (i 512) (mem-write 64 (+ +dmem+ (* 8 i)) 0))
  (mem-write 64 #x200000 0)
  (dotimes (i 6) (mem-write 32 (+ #x1000 (* 4 i)) (aref *rsprec-cpu* i)))
  (mips-reset *cpu* #x80001000)
  (setf (aref (mips-gpr *cpu*) 8) 0 (aref (mips-gpr *cpu*) 9) 0 (aref (mips-gpr *cpu*) 10) 37)
  (bus-write32 #x04080000 0 #xFFFFFFFF)               ; SP_PC 0
  (bus-write32 #x0430000C #x802 #xFFFFFFFF)           ; MI_MASK: the SP's and the DP's lines
  (bus-write32 #x04040010 #x101 #xFFFFFFFF)           ; SP_STATUS: run, interrupt on BREAK
  (setq *cpi* 997 *frame-limit* 0 *insn-limit* 400)
  (n64-run)
  (setf (aref *rsprec-seen* 0) *rsp-insns*
        (aref *rsprec-seen* 1) (mem-read 32 +dmem+)
        (aref *rsprec-seen* 2) (mem-read 32 #x200000)
        (aref *rsprec-seen* 3) *sp-status*
        (aref *rsprec-seen* 4) *mi-intr*
        (aref *rsprec-seen* 5) *dpc-status*
        (aref *rsprec-seen* 6) (mips-pc *cpu*)
        (aref *rsprec-seen* 7) (aref (mips-gpr *cpu*) 9)
        (aref *rsprec-seen* 8) *insns*)
  nil)

(defun rsprec-say (name)
  (host-write-string name)
  (host-write-string ": rsp ") (host-write-udec (aref *rsprec-seen* 0))
  (host-write-string " dmem ") (host-write-hex (aref *rsprec-seen* 1) 8)
  (host-write-string " rdram ") (host-write-hex (aref *rsprec-seen* 2) 8)
  (host-write-string " sp ") (host-write-hex (aref *rsprec-seen* 3) 4)
  (host-write-string " mi ") (host-write-hex (aref *rsprec-seen* 4) 2)
  (host-write-string " dpc ") (host-write-hex (aref *rsprec-seen* 5) 4)
  (host-write-string " pc ") (host-write-hex (aref *rsprec-seen* 6) 8)
  (host-write-string " sum ") (host-write-hex (aref *rsprec-seen* 7) 8)
  (host-write-string " insns ") (host-write-udec (aref *rsprec-seen* 8))
  (host-newline)
  nil)

(defun rsprec-same-p ()
  (let ((same t))
    (dotimes (k 9) (unless (= (aref *rsprec-ref* k) (aref *rsprec-seen* k)) (setq same nil)))
    same))

(define-entry main "main" ()
  (setq *fmt-verbose* 0)
  (n64-power-on)
  (rsprec-run 0 0 1)
  (dotimes (k 9) (setf (aref *rsprec-ref* k) (aref *rsprec-seen* k)))
  (rsprec-say "in step, interpreted")
  (rsprec-run 0 1 1)
  (rsprec-say "in step, blocks")
  (host-write-string (if (rsprec-same-p) "the same state" "DIFFER")) (host-newline)
  ;; keep the 2 KiB region and any open *rec-room-wanted* across the 100 threaded runs so an RSP room
  ;; request raised after the CPU's 400 instructions is served on the next run instead of being wiped
  (setq rec::*rec-room-wanted* 0)
  (rec:rec-reset)
  (let ((same 0) (blocks0 (rec::lcode-entered)) (resets0 rec::*rec-resets*))
    (declare (type u32 same) (type u64 blocks0 resets0))
    (dotimes (r +rsprec-runs+)
      (rsprec-run 1 1 0)
      (if (rsprec-same-p)
          (setq same (+ same 1))
          (rsprec-say "DIFFER: its thread, blocks")))
    (host-write-string (if (= *rsp-thread* 1) "the RSP's thread, blocks: " "no thread (the RSP in step), blocks: "))
    (host-write-udec same) (host-write-string " of ") (host-write-udec +rsprec-runs+)
    (host-write-string " runs the same state; its blocks ran ")
    (host-write-string (if (> (rec::lcode-entered) blocks0) "yes" "no"))
    (host-write-string ", every block dropped ")
    (host-write-string (if (> rec::*rec-resets* resets0) "yes" "no"))
    (host-newline))
  ;; and in turns with the CPU, on one thread (rspturns.lisp)
  (turns-main)
  0)
