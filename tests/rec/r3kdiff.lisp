;; The PS1's R3000A recompiled (src/rec/mips.lisp, ps1.lisp: blocks of x86-64 code from the isel's plans,
;; src/isel/mipsx86.lisp) against its interpreter, on the PS1 machine itself (src/sys/ps1): the same programs
;; run by the machine's run loop with the recompiler off (every instruction stepped, as an interpreted build) and
;; on, from the same state, must end in the same state and at the same time: the CPU (its registers, the load in
;; flight, the delay slot's marks, COP0's SR, Cause and EPC), the clock (*NOW*, the multiplier's and the GTE's busy
;; times), the instruction count, the instruction cache's tags and the data the programs wrote.
;;
;; The programs: straight code at 80010000h (KSEG0, cached) or A0010000h (KSEG1, uncached: 7 cycles a fetch, so the
;; event bound refuses more blocks), ending in a jump back to its start, run for a fixed count of instructions
;; with the machine's events (the video beam, the timers) between. Draw from the R3000A description, with
;; loads at r29 (RAM, 80040000h, aligned and at times not: an address
;; error) and at r28 (the scratchpad, 1F800000h: the interpreter's way), I_STAT at r27 (1F801000h: a device, which
;; the block leaves before), stores at r29, LWL and LWR (they merge with the load in flight), the multiplier (its
;; waits), ADD, ADDI and SUB (an overflow at times), forward branches and jumps of 1 to 4 words (never in a delay
;; slot), random register fields (r0 among them, and equal fields) of r1 to r25, random immediates. The registers
;; start as random 32-bit values. The exception handler at 80000080h returns past the instruction that raised
;; (its MFC0 lands after the NOP, its ADDIU then reads it), with RFE in JR's delay slot. Then a program that
;; rewrites an instruction of its own loop each time round (a store into translated code: the block leaves, its
;; line's blocks are dropped and made again from the new word), and one whose loop rewrites a block that a block of
;; another line goes on into (the blocks link: the cell that names the dropped block is emptied, or the old code
;; runs), and one whose stores run with the cache isolated and not. Each line says how many times blocks were entered from the run loop and how many of those runs went on
;; into another block through a link: a run of linked blocks is charged its cycles block after block, the cache's
;; tags as they go, and an interpreted instruction in a later block of the run finds them charged before it.
(in-package :rec)

(defconstant +org+ #x10000 "the code's physical address")
(defconstant +data+ #x40000 "the data's physical address (r29: KSEG0 80040000h)")
(defconstant +nrandom+ 24)
(defconstant +rlen+ 48)
(defconstant +steps+ 6000 "instructions each program runs")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *seed* 20261207)
  (defun lcg (n)
    "a deterministic pseudo-random integer below N (the same in every Lisp)"
    (setq *seed* (ldb (byte 64 0) (+ (* *seed* 6364136223846793005) 1442695040888963407)))
    (mod (ash *seed* -24) n))

  ;; Draw in ISA definition order, independent of the host's plans. RANDOM-BRANCH
  ;; supplies forward control flow. Keep indirect jumps, status changes and
  ;; raw coprocessor encodings out of the straight code.
  (defparameter *straight-insns*
    (loop for insn in (isa-insn-list 'isa.mips::r3000a)
          unless (or (intersection (mapcar #'car (insn-fields insn))
                                   '(isa.mips::offset isa.mips::target isa.mips::cofun))
                     (member (symbol-name (insn-name insn)) '("JR" "JALR" "MTC0" "RFE") :test #'string=))
            collect insn))

  ;; Keep extra draws for ordinary memory accesses, including the LW that can reach I_STAT.
  (defparameter *drawn-insns*
    (let ((memory (loop for name in '(isa.mips::lw isa.mips::lb isa.mips::lbu isa.mips::lh isa.mips::lhu
                                      isa.mips::lwl isa.mips::lwr isa.mips::sw isa.mips::sb isa.mips::sh)
                        collect (find-insn 'isa.mips::r3000a name))))
      (append *straight-insns* memory memory)))

  (defun mem-size (n)
    (cond ((member n '("LB" "LBU" "SB") :test #'string=) 1)
          ((member n '("LH" "LHU" "SH") :test #'string=) 2)
          (t 4)))

  (defun random-insn ()
    (let* ((insn (nth (lcg (length *drawn-insns*)) *drawn-insns*))
           (name (symbol-name (insn-name insn)))
           (flags (fifth (isa.mips::mips-encoding-entry (insn-name insn) :r3000a)))
           (mem (intersection flags '(:lm :cld :sm)))
           ;; the base: RAM mostly, the scratchpad at times, I_STAT for a word load now and then
           (base (cond ((not mem) 0)
                       ((and (string= name "LW") (= (lcg 4) 0)) 27)
                       ((= (lcg 4) 0) 28)
                       (t 29))))
      (apply #'isa-encode 'isa.mips::r3000a (insn-name insn)
             (loop for (f nil w) in (insn-fields insn)
                   for n = (symbol-name f)
                   append (list (intern n :keyword)
                                (cond ((and mem (string= n "RS")) base)
                                      ((and mem (string= n "IMM"))
                                       (if (= base 27)
                                           #x70
                                           (+ (* (mem-size name) (lcg 64)) (if (= (lcg 8) 0) 1 0))))
                                      ((member n '("RS" "RT" "RD") :test #'string=)
                                       (if (= (lcg 6) 0) 0 (1+ (lcg 25))))
                                      (t (lcg (ash 1 w)))))))))

  (defparameter *branch-names* '("BEQ" "BNE" "BLEZ" "BGTZ" "BLTZ" "BGEZ" "BLTZAL" "BGEZAL" "J" "JAL"))

  (defun random-branch (org i)
    "a forward branch or jump at the program's I-th word (the program at ORG), 1 to 4 words past its slot"
    (let* ((insn (find-insn 'isa.mips::r3000a (intern (nth (lcg (length *branch-names*)) *branch-names*) :isa.mips)))
           (off (1+ (lcg 4))))
      (apply #'isa-encode 'isa.mips::r3000a (insn-name insn)
             (loop for (f nil w) in (insn-fields insn)
                   for n = (symbol-name f)
                   append (list (intern n :keyword)
                                (cond ((string= n "OFFSET") off)
                                      ((string= n "TARGET") (ldb (byte 26 0) (ash (+ org (* 4 (+ i 1 off))) -2)))
                                      ((member n '("RS" "RT") :test #'string=)
                                       (if (= (lcg 4) 0) 0 (1+ (lcg 25))))
                                      (t (lcg (ash 1 w)))))))))

  (defun program-org (k)
    "the virtual address of program K: KSEG1 (uncached) for every third, else KSEG0"
    (+ (if (= (mod k 3) 2) #xA0000000 #x80000000) +org+))

  (defun all-programs ()
    "straight code with a branch at times (never in a delay slot), then J back to its start and a NOP"
    (loop for k below +nrandom+
          collect (let ((prev nil) (org (program-org k)))
                    (append
                     (loop for i below (- +rlen+ 2)
                           collect (if (and (not prev) (< i (- +rlen+ 5)) (= (lcg 5) 0))
                                       (progn (setq prev t) (random-branch org i))
                                       (progn (setq prev nil) (random-insn))))
                     (isa.mips::mips-assemble :r3000a (list (list 'j org) '(sll 0 0 0)) (+ org (* 4 (- +rlen+ 2))))))))

  (defparameter *handler*
    (isa.mips::mips-assemble :r3000a '((mfc0 26 14) (sll 0 0 0) (addiu 26 26 4) (jr 26) (rfe)) #x80000080))

  ;; r1 counts the rounds: the word at LOOP is ADDIU r1, r0, n, rewritten each round with n the round's number
  (defparameter *selfmod*
    (isa.mips::mips-assemble
     :r3000a
     '(start (lui 20 #x8001) (ori 20 20 #x2000) (lui 4 #x2401) (addu 3 0 0)
       loop (addiu 1 0 0) (addiu 3 3 1) (addu 5 4 3) (sw 5 #x10 20) (addu 6 6 1) (j loop) (sll 0 0 0))
     #x80012000))

  ;; the same rewrite, made by a block of the next line, FAR (80014100h, which a drop of LOOP's line keeps), whose
  ;; second block goes on into LOOP through its cell
  (defparameter *selfmod-far*
    (isa.mips::mips-assemble
     :r3000a
     (append '(start (lui 20 #x8001) (ori 20 20 #x4000) (lui 4 #x2401) (addu 3 0 0)
               loop (addiu 1 0 0) (addu 6 6 1) (j far) (sll 0 0 0))
             (loop repeat 56 collect 0)
             '(far (addiu 3 3 1) (addu 5 4 3) (sw 5 #x10 20) (addu 7 7 6) (j loop) (sll 0 0 0)))
     #x80014000))

  ;; The direct stack (src/rec/mips.lisp, "The direct guest stack"): a frame made and unmade by ADDIU (direct
  ;; loads and stores of each size), sp copied from fp (no fact: the generic way, and the test before a link), a
  ;; load put in flight to sp (the next instruction still reads the old one), an ADDIU of sp by 2 (no fact), sp
  ;; in KUSEG (another range: every block translated again) and in the scratchpad (none: the generic way), and a
  ;; store through sp into the loop's own code (the interpreter's way, the line's blocks dropped)
  (defparameter *stack*
    (isa.mips::mips-assemble
     :r3000a
     '(start (lui 20 #x8001) (ori 20 20 #x60E8) (addu 3 0 0) (lui 11 #x1F80) (ori 11 11 #x200) (lui 12 #x0004)
       (lui 13 #x8004) (lui 4 #x2401)
       loop (addiu 29 29 -32) (sw 31 28 29) (sw 3 0 29) (sh 3 6 29) (sb 3 9 29) (lw 7 0 29) (lh 8 6 29)
       (lbu 9 9 29) (addu 6 6 7) (addu 30 29 0) (addiu 29 29 -8) (sw 7 4 29) (lw 10 4 29) (addu 29 30 0)
       (lw 10 0 29) (sw 10 12 29) (sw 29 16 29) (lw 29 16 29) (lw 14 0 29) (addu 6 6 14) (addiu 29 29 2)
       (lw 15 2 29) (addiu 29 29 -2)
       ;; a load through the register a load just put in flight to, its old value (the address it reads) not RAM:
       ;; the interpreter's way reads the scratchpad, the old value's
       (sw 6 0 11) (addu 21 11 0) (lw 21 16 29) (lw 22 0 21) (addu 6 6 22)
       (addiu 29 29 32)
       ;; every eighth round, sp in KUSEG; every eighth but four, in the scratchpad; then back
       (andi 16 3 7) (bne 16 0 skip) (sll 0 0 0) (addu 29 12 0) (j kuseg) (sll 0 0 0) kuseg (sw 3 0 29) (lw 17 0 29) (addu 29 13 0)
       skip (addiu 16 16 -4) (bne 16 0 skip2) (sll 0 0 0) (addu 29 11 0) (j spad) (sll 0 0 0) spad (sw 3 0 29) (lw 17 0 29) (addu 29 13 0)
       skip2 (addiu 3 3 1)
       ;; the word at WORD rewritten through sp: ADDIU r1, r0, round
       (addu 18 29 0) (addu 29 20 0) (addu 5 4 3) (sw 5 0 29) (addu 29 18 0)
       (j word) (sll 0 0 0)
       word (addiu 1 0 0) (addu 6 6 1) (j loop) (sll 0 0 0))
     #x80016000))

  ;; Stores with SR.IsC set by an MTC0 of the same block (no store reaches RAM, each empties its line's valid bits)
  ;; and clear, through sp and through another register (r8), through KSEG1 (r10) and RAM's second mirror (r9), of
  ;; each size, and one at an unaligned address (it raises)
  (defparameter *isolated*
    (isa.mips::mips-assemble
     :r3000a
     '(start (lui 8 #x8004) (lui 9 #x8024) (lui 10 #xA004) (lui 4 #x0001) (addu 3 0 0)
       loop (addiu 3 3 1) (mtc0 4 12) (sw 3 #x40 29) (sw 3 #x44 8) (sh 3 #x48 8) (sb 3 #x4C 29) (mtc0 0 12)
       (sw 3 #x50 29) (sw 3 #x54 8) (sh 3 #x58 8) (sb 3 #x5D 8) (sw 3 #x60 9) (sh 3 #x66 10) (sw 3 #x6A 8)
       (j loop) (sll 0 0 0))
     #x80018000)))

(defmacro define-programs ()
  (let* ((progs (all-programs)) (words (append (apply #'append progs) *selfmod* *selfmod-far* *stack* *isolated*)))
    `(progn
       (defconstant +nprogs+ ,(length progs))
       (defconstant +selfmod-at+ ,(* +rlen+ (length progs)) "where the self-modifying loop's words are in *WORDS*")
       (defconstant +selfmod-len+ ,(length *selfmod*))
       (defconstant +selfmod-far-at+ ,(+ (* +rlen+ (length progs)) (length *selfmod*)) "and the far one's")
       (defconstant +selfmod-far-len+ ,(length *selfmod-far*))
       (defconstant +stack-at+ ,(+ (* +rlen+ (length progs)) (length *selfmod*) (length *selfmod-far*))
         "and the stack's")
       (defconstant +stack-len+ ,(length *stack*))
       (defconstant +isolated-at+ ,(+ (* +rlen+ (length progs)) (length *selfmod*) (length *selfmod-far*) (length *stack*))
         "and the isolated cache's")
       (defconstant +isolated-len+ ,(length *isolated*))
       (declaim (type (simple-array u32 (,(length words))) *words*)
                (type (simple-array u32 (,(* 32 (length progs)))) *init*)
                (type (simple-array u32 (5)) *handler-words*))
       (defparameter *words* (make-array ,(length words) :element-type '(unsigned-byte 32) :initial-contents ',words))
       (defparameter *init*
         (make-array ,(* 32 (length progs)) :element-type '(unsigned-byte 32)
                     :initial-contents ',(loop repeat (* 32 (length progs)) collect (lcg (ash 1 32)))))
       (defparameter *handler-words* (make-array 5 :element-type '(unsigned-byte 32) :initial-contents ',*handler*)))))

(define-programs)

(defun put-handler ()
  (dotimes (i 5) (isa.mips::mips-bus-write32 (+ #x80000080 (* 4 i)) (aref *handler-words* i))))

(defun put-program (at from n)
  "the N words of *WORDS* from FROM at AT"
  (declare (type u32 at from n))
  (dotimes (i n) (isa.mips::mips-bus-write32 (+ at (* 4 i)) (aref *words* (+ from i)))))

(defun machine-start (pc k)
  "the machine reset, the handler, the data and the scratchpad written, the CPU at PC with program K's registers
   (K -1: zero), HI, LO, the load in flight, COP0's BadVAddr, Cause and EPC and the last step's charge zero,
   kernel mode, interrupts off, the instruction cache on"
  (declare (type u32 pc) (type s32 k))
  (let ((cpu sys.ps1::*cpu*))
    (sys.ps1::ps1-reset)
    (rec-reset)
    (setq sys.ps1::*cache-ctl* #x804)
    (put-handler)
    (dotimes (i 256) (isa.mips::mips-bus-write32 (+ #x80000000 +data+ (* 4 i)) (wrap 32 (* (+ i 1) #x9E3779B9))))
    (dotimes (i 256) (isa.mips::mips-bus-write32 (+ #x1F800000 (* 4 i)) (wrap 32 (* (+ i 7) #x7F4A7C15))))
    (isa.mips::mips-reset cpu pc)
    ;; what neither reset sets: each arm starts from the same state, not the one the run before it left
    ;; Enable the GTE for random programs so its instructions run instead of trapping.
    (setf (aref (isa.mips::mips-cop0 cpu) 12) (if (< k 0) 0 #x40000000)
          (aref (isa.mips::mips-cop0 cpu) 8) 0 (aref (isa.mips::mips-cop0 cpu) 13) 0 (aref (isa.mips::mips-cop0 cpu) 14) 0
          (isa.mips::mips-hi cpu) 0 (isa.mips::mips-lo cpu) 0 (isa.mips::mips-ldv cpu) 0 (isa.mips::mips-lfv cpu) 0)
    ;; the last step's charge, which each step sets anew (sched.lisp PS1-CPU-STEP): as a step leaves it
    (setq sys.ps1::*fetch-cycles* 1 sys.ps1::*data-cycles* 0 sys.ps1::*fetch-word* 0)
    (dotimes (i 32)
      (setf (aref (isa.mips::mips-cop2d cpu) i) 0 (aref (isa.mips::mips-cop2c cpu) i) 0
            (aref (isa.mips::mips-gpr cpu) i) (if (< k 0) 0 (aref *init* (+ (* 32 k) i)))))
    (setf (aref (isa.mips::mips-gpr cpu) 0) 0
          (aref (isa.mips::mips-gpr cpu) 26) 0
          (aref (isa.mips::mips-gpr cpu) 27) #x1F801000
          (aref (isa.mips::mips-gpr cpu) 28) #x1F800000
          (aref (isa.mips::mips-gpr cpu) 29) (+ #x80000000 +data+))
    nil))

(defun machine-run (n)
  "the machine's run loop (sys.ps1's PS1-RUN, without its HLE) until the first event due after N instructions ran:
   where its instruction limit stops it (PS1-LIMITS)"
  (declare (type u64 n))
  (loop
    (when (>= sys.ps1::*now* sys.ps1::*next-event*)
      (sys.ps1::run-events)
      (when (>= sys.ps1::*insns* n) (return)))
    (sys.ps1::ps1-cpu-run sys.ps1::*cpu*))
  nil)

(defun mix (h x)
  (declare (type u64 h x))
  (wrap 64 (+ (* h 31) (logxor x (ash h -17)))))

;; the state compared, a part a value: the CPU's registers, its other slots, the clock, the cache's tags, the data
(defconstant +parts+ 60)
(declaim (type (simple-array u64 (60)) *got* *was*))
(defparameter *got* (make-array 60 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *was* (make-array 60 :element-type '(unsigned-byte 64) :initial-element 0))
;; each arm's state as it starts, which must be the same: what an arm leaves must not reach the next
(declaim (type (simple-array u64 (60)) *start-was* *start-got*))
(defparameter *start-was* (make-array 60 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *start-got* (make-array 60 :element-type '(unsigned-byte 64) :initial-element 0))

(defun state-parts ()
  "*GOT* = the state, a part a value: 0-31 the GPRs, then hi lo pc npc nnpc ldr ldv lfr lfv bd bt jmp exc, COP0's 8
   12 13 14, now insns muldiv-free gte-free fetch-cycles data-cycles fetch-word, the tags, the data, the scratchpad, the GTE"
  (let ((cpu sys.ps1::*cpu*) (h 0))
    (declare (type u64 h))
    (dotimes (i 32) (setf (aref *got* i) (aref (isa.mips::mips-gpr cpu) i)))
    (setf (aref *got* 32) (isa.mips::mips-hi cpu) (aref *got* 33) (isa.mips::mips-lo cpu)
          (aref *got* 34) (isa.mips::mips-pc cpu) (aref *got* 35) (isa.mips::mips-npc cpu)
          (aref *got* 36) (isa.mips::mips-nnpc cpu) (aref *got* 37) (isa.mips::mips-ldr cpu)
          (aref *got* 38) (isa.mips::mips-ldv cpu) (aref *got* 39) (isa.mips::mips-lfr cpu)
          (aref *got* 40) (isa.mips::mips-lfv cpu) (aref *got* 41) (isa.mips::mips-bd cpu)
          (aref *got* 42) (isa.mips::mips-bt cpu) (aref *got* 43) (isa.mips::mips-jmp cpu)
          (aref *got* 44) (isa.mips::mips-exc cpu) (aref *got* 45) (aref (isa.mips::mips-cop0 cpu) 8)
          (aref *got* 46) (aref (isa.mips::mips-cop0 cpu) 12) (aref *got* 47) (aref (isa.mips::mips-cop0 cpu) 13)
          (aref *got* 48) (aref (isa.mips::mips-cop0 cpu) 14) (aref *got* 49) sys.ps1::*now*
          (aref *got* 50) sys.ps1::*insns* (aref *got* 51) sys.ps1::*muldiv-free*
          (aref *got* 52) sys.ps1::*gte-free* (aref *got* 53) sys.ps1::*fetch-cycles*
          (aref *got* 54) sys.ps1::*data-cycles* (aref *got* 55) sys.ps1::*fetch-word*)
    (dotimes (i 256) (setq h (mix h (aref sys.ps1::*itag* i))))
    (setf (aref *got* 56) h h 0)
    (dotimes (i 256) (setq h (mix h (isa.mips::mips-bus-read32 (+ #x80000000 +data+ (* 4 i))))))
    (setf (aref *got* 57) h h 0)
    (dotimes (i 256) (setq h (mix h (isa.mips::mips-bus-read32 (+ #x1F800000 (* 4 i))))))
    (setf (aref *got* 58) h h 0)
    (dotimes (i 32)
      (setq h (mix h (aref (isa.mips::mips-cop2d cpu) i)))
      (setq h (mix h (aref (isa.mips::mips-cop2c cpu) i))))
    (setf (aref *got* 59) h))
  nil)

(defun parts-hash (a)
  (declare (type (simple-array u64 (60)) a))
  (let ((h 0))
    (declare (type u64 h))
    (dotimes (i +parts+) (setq h (mix h (aref a i))))
    h))

(defun say-part (i)
  "the name of part I (STATE-PARTS)"
  (declare (type u32 i))
  (cond ((< i 32) (host-write-string "r") (host-write-dec i))
        ((= i 32) (host-write-string "hi")) ((= i 33) (host-write-string "lo")) ((= i 34) (host-write-string "pc"))
        ((= i 35) (host-write-string "npc")) ((= i 36) (host-write-string "nnpc")) ((= i 37) (host-write-string "ldr"))
        ((= i 38) (host-write-string "ldv")) ((= i 39) (host-write-string "lfr")) ((= i 40) (host-write-string "lfv"))
        ((= i 41) (host-write-string "bd")) ((= i 42) (host-write-string "bt")) ((= i 43) (host-write-string "jmp"))
        ((= i 44) (host-write-string "exc")) ((= i 45) (host-write-string "badvaddr")) ((= i 46) (host-write-string "sr"))
        ((= i 47) (host-write-string "cause")) ((= i 48) (host-write-string "epc")) ((= i 49) (host-write-string "now"))
        ((= i 50) (host-write-string "insns")) ((= i 51) (host-write-string "muldiv-free"))
        ((= i 52) (host-write-string "gte-free")) ((= i 53) (host-write-string "fetch-cycles"))
        ((= i 54) (host-write-string "data-cycles")) ((= i 55) (host-write-string "fetch-word"))
        ((= i 56) (host-write-string "tags")) ((= i 57) (host-write-string "data"))
        ((= i 58) (host-write-string "scratchpad")) (t (host-write-string "gte")))
  nil)

(defun arm (pc from n k on)
  "the program of the N words of *WORDS* from FROM at PC, with program K's registers, run with the recompiler ON
   or off: its state in *GOT*"
  (declare (type u32 pc from n on) (type s32 k))
  (machine-start pc k)
  (put-program pc from n)
  (state-parts)
  (dotimes (i +parts+) (setf (aref (if (= on 0) *start-was* *start-got*) i) (aref *got* i)))
  (setq *rec-enabled* on)
  (machine-run +steps+)
  (setq *rec-enabled* 1)
  (state-parts))

(defun compare (pc from n k)
  "the program (ARM's) interpreted, then recompiled: the state's hash, and whether they agree, else each part that
   differs, interpreted then recompiled; first each part they started with that differs (START DIFFERS)"
  (declare (type u32 pc from n) (type s32 k))
  (arm pc from n k 0)
  (dotimes (i +parts+) (setf (aref *was* i) (aref *got* i)))
  (let ((e0 (rec-entered)) (l0 (rec-linked)) (same t))
    (declare (type u64 e0 l0))
    (arm pc from n k 1)
    (dotimes (i +parts+) (unless (= (aref *was* i) (aref *got* i)) (setq same nil)))
    (dotimes (i +parts+)
      (unless (= (aref *start-was* i) (aref *start-got* i))
        (setq same nil)
        (host-write-string ": START DIFFERS ") (say-part i) (host-write-string " ")
        (host-write-hex (aref *start-was* i) 8) (host-write-string "/") (host-write-hex (aref *start-got* i) 8)))
    (host-write-string ": state ")
    (host-write-hex (parts-hash *was*) 16)
    (host-write-string ", pc ") (host-write-hex (aref *was* 34) 8)
    (host-write-string ", insns ") (host-write-udec (aref *was* 50))
    (host-write-string ", now ") (host-write-udec (aref *was* 49))
    (if same
        (progn (host-write-string ": same, entered ") (host-write-udec (- (rec-entered) e0))
               (host-write-string " times, ") (host-write-udec (- (rec-linked) l0)) (host-write-string " through links"))
        (progn
          (host-write-string ": DIFFER")
          (dotimes (i +parts+)
            (unless (= (aref *was* i) (aref *got* i))
              (host-write-string " ") (say-part i) (host-write-string " ")
              (host-write-hex (aref *was* i) 8) (host-write-string "/") (host-write-hex (aref *got* i) 8)))))
    (host-newline)))

(define-entry main "main" ()
  ;; The decoded NOP must have an entry of its own, even on a model with slot state.
  (when (= (rec-step-address 0) (entry-address rec-step))
    (host-write-string "decoded instruction uses the full step")
    (return-from main 1))
  ;; a call into C from a block on a misaligned stack stops at its INT3 (emit.lisp), whatever the C compiler
  (setq *rec-stack-check* 1)
  (dotimes (k +nprogs+)
    (host-write-string "prog ") (host-write-dec k)
    (compare (if (= (mod k 3) 2) (+ #xA0000000 +org+) (+ #x80000000 +org+)) (* k +rlen+) +rlen+ k))
  (host-write-string "self-modifying loop")
  (compare #x80012000 +selfmod-at+ +selfmod-len+ -1)
  (host-write-string "a loop rewritten from another line")
  (compare #x80014000 +selfmod-far-at+ +selfmod-far-len+ -1)
  (host-write-string "the stack")
  (compare #x80016000 +stack-at+ +stack-len+ -1)
  (host-write-string "the isolated cache")
  (compare #x80018000 +isolated-at+ +isolated-len+ -1)
  (host-write-string "blocks ") (host-write-udec *rec-blocks*)
  (host-newline)
  (host-write-string "instructions native ") (host-write-udec *rec-native*)
  (host-newline)
  (host-write-string "instructions fallback ") (host-write-udec *rec-fallback*)
  (host-newline)
  (host-write-string "branches ") (host-write-udec *rec-branches*)
  (host-write-string " (native slots ") (host-write-udec *rec-slots-native*) (host-write-string ")")
  (host-write-string "; device exits ") (host-write-udec *rec-io-exits*)
  (host-write-string ", lines dropped ") (host-write-udec *rec-dropped*)
  (host-write-string ", stepped for an event ") (host-write-udec *rec-worst-steps*)
  (host-write-string ", cells emptied for a dropped block ") (host-write-udec *rec-unlinked*)
  (host-newline)
  (host-write-string "through sp: loads ") (host-write-udec *rec-sp-loads*)
  (host-write-string ", stores ") (host-write-udec *rec-sp-stores*)
  (host-write-string " direct, ") (host-write-udec *rec-sp-generic*)
  (host-write-string " generic; sp ranges changed ") (host-write-udec *rec-sp-switches*)
  (host-newline))

#-ctil (main)
