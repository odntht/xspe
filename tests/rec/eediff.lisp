;; The PS2's R5900 recompiled (src/rec/mips.lisp, ps2.lisp: blocks of x86-64 code from the isel's plans,
;; src/isel/mipsx86.lisp) against its interpreter, on the PS2 machine itself (src/sys/ps2): the same programs run by
;; the machine's CPU-STEPS with the recompiler off (R5900-RUN, as an interpreted build) and on, from the same state,
;; for the same count of instructions, must end in the same state: the CPU (its 64-bit registers and their high
;; halves, HI and LO and the second pipeline's, SA, the delay slot's marks, the exception, the instructions retired),
;; the instructions run and the data the programs wrote.
;;
;; The programs: straight code at 00900000h (and at 80900000h, kseg0, every third), ending in a jump back to its
;; start, run for a fixed count of instructions or to their first exception (a misaligned access, an overflow): the
;; instructions of *DRAWN-NAMES* (a fixed list, not the plans a build has), loads at r29 (RAM, 00A00000h) and
;; r28 (its uncached mirror,
;; 20A00000h) and r27 (the scratchpad, 70000000h), aligned and at times not, which have a native way (LQ too), and at r26 (RAM
;; through 30A00000h), which the interpreter runs; stores at the same bases (those at r29, r28 and r27, SQ too,
;; have a native way: RAM's after the test of its code line), LWL LWR LDL LDR, the multipliers, the
;; multimedia moves (PCPYLD, PCPYUD, PADDW), MTSA and MFSA, MFC0 of Count (the clock the machine reads in the middle
;; of a slice, from the instructions retired), ADD DADD and their immediates (an overflow at times),
;; forward branches and jumps of 1 to 4 words, likely ones too (never in a delay slot), random register fields
;; (r0 among them, and equal fields) of r1 to r25, random immediates. The registers start as random 64-bit values,
;; half of them sign-extended 32-bit ones, their high halves random. Then a program that rewrites an instruction
;; of its own loop each time round (a store into translated code: the block leaves, its line's blocks are dropped
;; and made again from the new word), and an address error in the delay slot of a branch not taken, then taken,
;; and a loop that rewrites a block that a block of another line goes on into (the blocks link: the cell that
;; names the dropped block is emptied, or the old code runs). Then the multimedia programs: straight code of the
;; 128-bit instructions (*MMI-NAMES*: those that read and write both halves of their GPRs, the plans of a
;; build's 128-bit results, src/isel/front.lisp's GUEST-JOIN-WRITES, among them), with ADDU OR DSLL32 DSRA (a low
;; half alone) and LQ and SQ at r29 drawn among them. Each line says how many times blocks were entered
;; from the run loop and how many of those runs went on into another block through a link. The last line counts
;; the interpreter calls a block makes through the step that fetches and decodes again: none, since every word of
;; the programs decodes, so each call goes to its instruction's own entry (src/rec/mips.lisp,
;; DEFINE-MIPS-REC-STEPS), and the interpreter calls the blocks made at run time.
;; VCALLMS and VCALLMSR, which start VU0's program before the next read of the bus, must stay outside the
;; blocks (the R5900 model's :serial-effects): a line says so when a block holds one.

(in-package :rec)

(defconstant +org+ #x00900000 "the code's physical address")
(defconstant +data+ #x00A00000 "the data's physical address (r29)")
(defconstant +nrandom+ 24)
(defconstant +rlen+ 48)
(defconstant +steps+ 6000 "instructions each program runs, at the most")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *seed* 20261209)
  (defun lcg (n)
    "a deterministic pseudo-random integer below N (the same in every Lisp)"
    (setq *seed* (ldb (byte 64 0) (+ (* *seed* 6364136223846793005) 1442695040888963407)))
    (mod (ash *seed* -24) n))

  (defparameter *mem-names* '("LW" "LB" "LBU" "LH" "LHU" "LWU" "LD" "LWL" "LWR" "LDL" "LDR" "LQ"
                              "SW" "SB" "SH" "SD" "SQ"))
  (defparameter *other-names* '("MULT" "MULTU" "DIV" "DIVU" "MFHI" "MFLO" "MTHI" "MTLO" "MULT1" "DIV1" "MFHI1"
                                "MFLO1" "ADD" "ADDI" "DADD" "DADDI" "SUB" "DSUB" "SRAV" "DSRAV" "PADDW" "PCPYLD"
                                "PCPYUD" "MTSA" "MFSA" "MFC0"))

  (defparameter *drawn-names*
    '("ADDIU" "ADDU" "AND" "ANDI" "DADDIU" "DADDU" "DSLL" "DSLL32" "DSLLV" "DSRA" "DSRA32" "DSRAV" "DSRL"
      "DSRL32" "DSRLV" "DSUBU" "LUI" "MOVN" "MOVZ" "NOR" "OR" "ORI" "PLZCW" "SLL" "SLLV" "SLT" "SLTI" "SLTIU"
      "SLTU" "SRA" "SRAV" "SRL" "SRLV" "SUBU" "XOR" "XORI")
    "the instructions the random programs draw from: a fixed list of the description's names (those
     with plans on the all-features host, src/isa/x86/hostall.lisp, when it was written), so that the
     programs, and the golden file, are the same whatever plans a build's CPU and cost model give
     (REC-COVERED-NAMES differs between them); what has no plan in a build is interpreted in its blocks")

  (defun ee-names ()
    (append *drawn-names* *mem-names* *mem-names* *other-names*))

  (defun mem-size (n)
    (cond ((member n '("LQ" "SQ") :test #'string=) 16)
          ((member n '("LD" "SD" "LDL" "LDR") :test #'string=) 8)
          ((member n '("LW" "LWU" "SW" "LWL" "LWR") :test #'string=) 4)
          ((member n '("LH" "LHU" "SH") :test #'string=) 2)
          (t 1)))

  (defun random-insn ()
    (let* ((names (ee-names))
           (insn (find-insn 'isa.mips::r5900 (intern (nth (lcg (length names)) names) :isa.mips)))
           (name (symbol-name (insn-name insn)))
           (mem (member name *mem-names* :test #'string=))
           ;; the base: RAM mostly, its uncached mirror, the scratchpad or RAM through 30000000h at times
           (base (cond ((not mem) 0)
                       ((= (lcg 8) 0) 27)
                       ((= (lcg 8) 0) 26)
                       ((= (lcg 4) 0) 28)
                       (t 29))))
      (apply #'isa-encode 'isa.mips::r5900 (insn-name insn)
             (loop for (f nil w) in (insn-fields insn)
                   for n = (symbol-name f)
                   append (list (intern n :keyword)
                                (cond ((and mem (string= n "RS")) base)
                                      ((and mem (string= n "IMM"))
                                       ;; misaligned at times (an address error ends the program)
                                       (+ (* (mem-size name) (lcg 32)) (if (= (lcg 64) 0) 1 0)))
                                      ;; MFC0 reads Count: the clock in the middle of a slice
                                      ((and (string= name "MFC0") (string= n "RD")) 9)
                                      ((member n '("RS" "RT" "RD") :test #'string=)
                                       (if (= (lcg 6) 0) 0 (1+ (lcg 25))))
                                      (t (lcg (ash 1 w)))))))))

  (defparameter *branch-names* '("BEQ" "BNE" "BLEZ" "BGTZ" "BLTZ" "BGEZ" "BLTZAL" "BGEZAL" "J" "JAL"
                                 "BEQL" "BNEL" "BLEZL" "BGTZL" "BLTZL" "BGEZL" "BLTZALL" "BGEZALL"))

  (defun random-branch (org i)
    "a forward branch or jump at the program's I-th word (the program at ORG), 1 to 4 words past its slot"
    (let* ((insn (find-insn 'isa.mips::r5900 (intern (nth (lcg (length *branch-names*)) *branch-names*) :isa.mips)))
           (off (1+ (lcg 4))))
      (apply #'isa-encode 'isa.mips::r5900 (insn-name insn)
             (loop for (f nil w) in (insn-fields insn)
                   for n = (symbol-name f)
                   append (list (intern n :keyword)
                                (cond ((string= n "OFFSET") off)
                                      ((string= n "TARGET") (ldb (byte 26 0) (ash (+ org (* 4 (+ i 1 off))) -2)))
                                      ((member n '("RS" "RT") :test #'string=)
                                       (if (= (lcg 4) 0) 0 (1+ (lcg 25))))
                                      (t (lcg (ash 1 w)))))))))

  (defun zero-word (name)
    "the word of the R5900's instruction NAME with each field 0"
    (apply #'isa-encode 'isa.mips::r5900 name
           (loop for (f nil nil) in (insn-fields (find-insn 'isa.mips::r5900 name))
                 append (list (intern (symbol-name f) :keyword) 0))))

  (defun program-org (k)
    "the virtual address of program K: kseg0 for every third, else the user's segment"
    (+ (if (= (mod k 3) 2) #x80000000 0) +org+))

  (defun all-programs ()
    "straight code with a branch at times (never in a delay slot), then J back to its start and a NOP"
    (loop for k below +nrandom+
          collect (let ((prev nil) (org (program-org k)))
                    (append
                     (loop for i below (- +rlen+ 2)
                           collect (if (and (not prev) (< i (- +rlen+ 5)) (= (lcg 5) 0))
                                       (progn (setq prev t) (random-branch org i))
                                       (progn (setq prev nil) (random-insn))))
                     (isa.mips::mips-assemble :r5900 (list (list 'j org) '(sll 0 0 0)) (+ org (* 4 (- +rlen+ 2))))))))

  ;; r1 counts the rounds: the word at LOOP is ADDIU r1, r0, n, rewritten each round with n the round's number
  (defparameter *selfmod*
    (isa.mips::mips-assemble
     :r5900
     '(start (lui 20 #x0090) (ori 20 20 #x2000) (lui 4 #x2401) (addu 3 0 0)
       loop (addiu 1 0 0) (addiu 3 3 1) (addu 5 4 3) (sw 5 #x10 20) (addu 6 6 1) (j loop) (sll 0 0 0))
     #x00902000))

  ;; an address error in the delay slot of a branch not taken, then of one taken: the slot the interpreter runs
  ;; in a block gets bd as the branch's step leaves it (the R5900's: whether it was taken)
  (defparameter *slotexc*
    (append (isa.mips::mips-assemble :r5900 '(start (addiu 2 0 5) (bne 0 0 out) (lw 1 1 29) (addiu 3 0 7)
                                              out (j start) (sll 0 0 0))
                                     #x00903000)
            (isa.mips::mips-assemble :r5900 '(start (addiu 2 0 5) (beq 0 0 out) (lw 1 1 29) (addiu 3 0 7)
                                              out (j start) (sll 0 0 0))
                                     #x00903100)))

  ;; the self-modifying loop's rewrite, made by a block of the next line, FAR (00904100h, which a drop of LOOP's
  ;; line keeps), whose second block goes on into LOOP through its cell
  (defparameter *selfmod-far*
    (isa.mips::mips-assemble
     :r5900
     (append '(start (lui 20 #x0090) (ori 20 20 #x4000) (lui 4 #x2401) (addu 3 0 0)
               loop (addiu 1 0 0) (addu 6 6 1) (j far) (sll 0 0 0))
             (loop repeat 56 collect 0)
             '(far (addiu 3 3 1) (addu 5 4 3) (sw 5 #x10 20) (addu 7 7 6) (j loop) (sll 0 0 0)))
     #x00904000))

  ;; instructions whose description writes nothing (SYNC, SYNC.P, PREF, CACHE) among ALU ones, in a loop: a block
  ;; runs them natively, with no code, and calls the interpreter for none of them
  (defparameter *noops*
    (isa.mips::mips-assemble
     :r5900
     '(start (addiu 1 1 1) (sync) (addu 2 2 1) (pref 0 16 29) (sync.p) (cache 7 0 29) (xor 3 3 2)
       (sync) (j start) (pref 1 32 29))
     #x00905000))

  ;; register jumps (JR, JALR) a block holds with their delay slots: calls through JALR of two functions that
  ;; return through JR, one whose slot is native, one whose slot reads Count (MFC0, the interpreter's: the
  ;; instructions retired before it) and one whose slot writes the jump's own register; then a jump to a
  ;; misaligned address (an address error at the target, after the slot)
  (defparameter *regjumps*
    (isa.mips::mips-assemble
     :r5900
     '(start (lui 20 #x0090) (ori 20 20 #x5134) (lui 21 #x0090) (ori 21 21 #x5140)
       loop (addiu 1 1 1) (jalr 31 20) (addu 2 2 1) (addu 3 3 2) (jalr 22 21) (mfc0 6 9) (addu 7 7 6)
       (j loop) (sll 0 0 0)
       f1 (xor 4 4 1) (jr 31) (addiu 5 5 3)
       f2 (or 8 8 4) (jr 22) (addiu 22 22 8))
     #x00905100))
  (defparameter *regjump-err*
    (isa.mips::mips-assemble :r5900 '(start (lui 20 #x0090) (ori 20 20 #x5203) (jr 20) (addiu 1 1 1)) #x00905200))

  ;; loads and stores in delay slots, natively: RAM (r29), the scratchpad (r27) and RAM through 30000000h (r26, the
  ;; interpreter's way: the slot's), after branches taken and not, and a jump's
  (defparameter *slotmem*
    (isa.mips::mips-assemble
     :r5900
     '(start (addiu 9 0 0)
       loop (addiu 9 9 1) (andi 10 9 1)
       (beq 10 0 skip) (lw 11 8 29) (addu 12 12 11)
       skip (bne 10 0 s2) (sw 9 16 29) (xor 13 13 9)
       s2 (beq 0 0 s3) (ld 14 0 27)
       s3 (bne 0 0 s4) (lw 15 4 26) (addu 16 16 15)
       s4 (beq 0 0 s5) (sw 9 20 26)
       s5 (addu 17 17 14) (j loop) (sd 9 24 29))
     #x00905300))

  ;; the multimedia programs: straight code of the 128-bit instructions (a fixed list, as *DRAWN-NAMES*), with
  ;; 64-bit ones that write a GPR's low half only and LQ and SQ at r29 among them
  (defconstant +nmmi+ 8)
  (defparameter *mmi-names*
    '("PADDW" "PADDH" "PADDB" "PSUBW" "PSUBH" "PSUBB" "PADDSH" "PADDSB" "PSUBSH" "PSUBSB" "PADDUH" "PADDUB"
      "PSUBUH" "PSUBUB" "PCEQW" "PCEQH" "PCEQB" "PCGTW" "PCGTH" "PCGTB" "PMAXW" "PMAXH" "PMINW" "PMINH" "PABSW"
      "PABSH" "PAND" "POR" "PXOR" "PNOR" "PSLLH" "PSRLH" "PSRAH" "PSLLW" "PSRLW" "PSRAW" "PEXTLB" "PEXTUB"
      "PEXTLH" "PEXTUH" "PEXTLW" "PEXTUW" "PPACB" "PPACH" "PPACW" "PCPYLD" "PCPYUD" "PCPYH" "PEXT5" "PPAC5"
      "PADDSW" "PSUBUW"))
  (defparameter *mmi-other-names* '("ADDU" "OR" "DSLL32" "DSRA" "LQ" "SQ"))

  (defun random-mmi-insn ()
    (let* ((names (append *mmi-names* *mmi-names* *mmi-other-names*))
           (insn (find-insn 'isa.mips::r5900 (intern (nth (lcg (length names)) names) :isa.mips)))
           (mem (member (symbol-name (insn-name insn)) '("LQ" "SQ") :test #'string=)))
      (apply #'isa-encode 'isa.mips::r5900 (insn-name insn)
             (loop for (f nil w) in (insn-fields insn)
                   for n = (symbol-name f)
                   append (list (intern n :keyword)
                                (cond ((and mem (string= n "RS")) 29)
                                      ((and mem (string= n "IMM")) (* 16 (lcg 32)))
                                      ((member n '("RS" "RT" "RD") :test #'string=)
                                       (if (= (lcg 8) 0) 0 (1+ (lcg 25))))
                                      (t (lcg (ash 1 w)))))))))

  (defun mmi-programs ()
    "straight code, then J back to its start and a NOP"
    (loop for k below +nmmi+
          collect (let ((org (program-org k)))
                    (append (loop for i below (- +rlen+ 2) collect (random-mmi-insn))
                            (isa.mips::mips-assemble :r5900 (list (list 'j org) '(sll 0 0 0))
                                                     (+ org (* 4 (- +rlen+ 2))))))))

  (defun random-registers (n)
    "N programs' registers (half of them sign-extended 32-bit values), then their high halves"
    (loop repeat (* 64 n)
          collect (let ((lo (lcg (ash 1 32))) (hi (lcg (ash 1 32))))
                    (if (= (lcg 2) 0)
                        (ldb (byte 64 0) (- lo (if (logbitp 31 lo) (ash 1 32) 0)))
                        (logior (ash hi 32) lo))))))

(defmacro define-programs ()
  ;; drawn in this order: the multimedia programs after the others' registers, which stay as they were
  (let* ((progs (all-programs)) (init (random-registers (length progs)))
         (mmi (mmi-programs)) (mmi-init (random-registers +nmmi+))
         (words (append (apply #'append progs) *selfmod* *slotexc* *selfmod-far* (apply #'append mmi) *noops* *regjumps* *regjump-err* *slotmem*)))
    `(progn
       (defconstant +nprogs+ ,(length progs))
       (defconstant +selfmod-at+ ,(* +rlen+ (length progs)) "where the self-modifying loop's words are in *WORDS*")
       (defconstant +selfmod-len+ ,(length *selfmod*))
       (defconstant +slotexc-at+ ,(+ (* +rlen+ (length progs)) (length *selfmod*)) "the delay-slot programs' words")
       (defconstant +slotexc-len+ ,(floor (length *slotexc*) 2))
       (defconstant +selfmod-far-at+ ,(+ (* +rlen+ (length progs)) (length *selfmod*) (length *slotexc*))
         "the far self-modifying loop's words")
       (defconstant +selfmod-far-len+ ,(length *selfmod-far*))
       (defconstant +mmi-at+ ,(+ (* +rlen+ (length progs)) (length *selfmod*) (length *slotexc*) (length *selfmod-far*))
         "the multimedia programs' words")
       (defconstant +noops-at+ ,(- (length words) (length *noops*) (length *regjumps*) (length *regjump-err*)
                                   (length *slotmem*))
         "the no-effect loop's words")
       (defconstant +regjumps-at+ ,(- (length words) (length *regjumps*) (length *regjump-err*) (length *slotmem*))
         "the register jumps'")
       (defconstant +regjumps-len+ ,(length *regjumps*))
       (defconstant +regjump-err-at+ ,(- (length words) (length *regjump-err*) (length *slotmem*))
         "the misaligned register jump's")
       (defconstant +slotmem-at+ ,(- (length words) (length *slotmem*)) "the delay slots' accesses'")
       (defconstant +slotmem-len+ ,(length *slotmem*))
       (defconstant +regjump-err-len+ ,(length *regjump-err*))
       (defconstant +noops-len+ ,(length *noops*))
       (declaim (type (simple-array u32 (,(length words))) *words*)
                (type (simple-array u64 (,(* 64 (+ (length progs) +nmmi+)))) *init*))
       (defparameter *words* (make-array ,(length words) :element-type '(unsigned-byte 32) :initial-contents ',words))
       ;; each program's 32 registers (half of them sign-extended 32-bit values) then their 32 high halves, the
       ;; multimedia programs' last
       (defparameter *init*
         (make-array ,(* 64 (+ (length progs) +nmmi+)) :element-type '(unsigned-byte 64)
                     :initial-contents ',(append init mmi-init))))))

(define-programs)

(defun put-program (at from n)
  "the N words of *WORDS* from FROM at AT"
  (declare (type u32 at from n))
  (dotimes (i n) (isa.mips::mips-bus-write32 (+ at (* 4 i)) (aref *words* (+ from i)))))

(defun machine-start (pc k)
  "the data's and the scratchpad's words written, the CPU at PC with program K's registers (K -1: zero), the bases
   r26 to r29, no exception"
  (declare (type u32 pc) (type s32 k))
  (let ((cpu sys.ps2:*ee*))
    (rec-reset)
    (dotimes (i 512) (isa.mips::mips-bus-write32 (+ +data+ (* 4 i)) (wrap 32 (* (+ i 1) #x9E3779B9))))
    (dotimes (i 256) (isa.mips::mips-bus-write32 (+ #x70000000 (* 4 i)) (wrap 32 (* (+ i 7) #x7F4A7C15))))
    (isa.mips::mips-reset cpu pc)
    (setf (isa.mips::mips-hi cpu) 0 (isa.mips::mips-lo cpu) 0 (isa.mips::mips-hi1 cpu) 0 (isa.mips::mips-lo1 cpu) 0
          (isa.mips::mips-sa cpu) 0 (isa.mips::mips-retired cpu) 0)
    (dotimes (i 32)
      (setf (aref (isa.mips::mips-gpr cpu) i) (if (< k 0) 0 (aref *init* (+ (* 64 k) i)))
            (aref (isa.mips::mips-gprhi cpu) i) (if (< k 0) 0 (aref *init* (+ (* 64 k) 32 i)))))
    (setf (aref (isa.mips::mips-gpr cpu) 0) 0 (aref (isa.mips::mips-gprhi cpu) 0) 0
          (aref (isa.mips::mips-gpr cpu) 26) #x30A00000
          (aref (isa.mips::mips-gpr cpu) 27) #x70000000
          (aref (isa.mips::mips-gpr cpu) 28) #x20A00000
          (aref (isa.mips::mips-gpr cpu) 29) +data+)
    nil))

(declaim (type u64 *ran*))
(defparameter *ran* 0 "the instructions the last arm ran")

(defun machine-run (n)
  "the machine's CPU-STEPS (run.lisp), as its run loop calls it, until N instructions ran or an exception"
  (declare (type u32 n))
  (setq *ran* 0)
  (loop
    (when (or (>= *ran* n) (/= (isa.mips::mips-exc sys.ps2:*ee*) 0)) (return))
    (setq *ran* (+ *ran* (sys.ps2::cpu-steps sys.ps2:*ee* (min 1000 (- n *ran*))))))
  nil)

(defun mix (h x)
  (declare (type u64 h x))
  (wrap 64 (+ (* h 31) (logxor x (ash h -17)))))

;; the state compared, a part a value: the CPU's registers, its other slots, the data
(defconstant +parts+ 50)
(declaim (type (simple-array u64 (50)) *got* *was*))
(defparameter *got* (make-array 50 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *was* (make-array 50 :element-type '(unsigned-byte 64) :initial-element 0))

(defun state-parts ()
  "*GOT* = the state, a part a value: 0-31 the GPRs, then their high halves (one hash), hi lo hi1 lo1 sa pc npc nnpc
   bd jmp exc, the instructions retired, the instructions run, the data, the scratchpad"
  (let ((cpu sys.ps2:*ee*) (h 0))
    (declare (type u64 h))
    (dotimes (i 32) (setf (aref *got* i) (aref (isa.mips::mips-gpr cpu) i)))
    (dotimes (i 32) (setq h (mix h (aref (isa.mips::mips-gprhi cpu) i))))
    (setf (aref *got* 32) h h 0)
    (setf (aref *got* 33) (isa.mips::mips-hi cpu) (aref *got* 34) (isa.mips::mips-lo cpu)
          (aref *got* 35) (isa.mips::mips-hi1 cpu) (aref *got* 36) (isa.mips::mips-lo1 cpu)
          (aref *got* 37) (isa.mips::mips-sa cpu) (aref *got* 38) (isa.mips::mips-pc cpu)
          (aref *got* 39) (isa.mips::mips-npc cpu) (aref *got* 40) (isa.mips::mips-nnpc cpu)
          (aref *got* 41) (isa.mips::mips-bd cpu) (aref *got* 42) (isa.mips::mips-jmp cpu)
          (aref *got* 43) (isa.mips::mips-exc cpu) (aref *got* 44) (isa.mips::mips-retired cpu)
          (aref *got* 45) *ran*)
    (dotimes (i 512) (setq h (mix h (isa.mips::mips-bus-read32 (+ +data+ (* 4 i))))))
    (setf (aref *got* 46) h h 0)
    (dotimes (i 256) (setq h (mix h (isa.mips::mips-bus-read32 (+ #x70000000 (* 4 i))))))
    (setf (aref *got* 47) h)
    (setf (aref *got* 48) (aref (isa.mips::mips-cop0 cpu) 14) (aref *got* 49) (aref (isa.mips::mips-cop0 cpu) 13)))
  nil)

(defun parts-hash (a)
  (declare (type (simple-array u64 (50)) a))
  (let ((h 0))
    (declare (type u64 h))
    (dotimes (i +parts+) (setq h (mix h (aref a i))))
    h))

(defun say-part (i)
  "the name of part I (STATE-PARTS)"
  (declare (type u32 i))
  (cond ((< i 32) (host-write-string "r") (host-write-dec i))
        ((= i 32) (host-write-string "gprhi")) ((= i 33) (host-write-string "hi")) ((= i 34) (host-write-string "lo"))
        ((= i 35) (host-write-string "hi1")) ((= i 36) (host-write-string "lo1")) ((= i 37) (host-write-string "sa"))
        ((= i 38) (host-write-string "pc")) ((= i 39) (host-write-string "npc")) ((= i 40) (host-write-string "nnpc"))
        ((= i 41) (host-write-string "bd")) ((= i 42) (host-write-string "jmp")) ((= i 43) (host-write-string "exc"))
        ((= i 44) (host-write-string "retired")) ((= i 45) (host-write-string "ran")) ((= i 46) (host-write-string "data"))
        ((= i 47) (host-write-string "scratchpad")) ((= i 48) (host-write-string "epc"))
        (t (host-write-string "cause")))
  nil)

(defun arm (pc from n k on)
  "the program of the N words of *WORDS* from FROM at PC, with program K's registers, run with the recompiler ON
   or off: its state in *GOT*"
  (declare (type u32 pc from n on) (type s32 k))
  (machine-start pc k)
  (put-program (logand pc #x1FFFFFFF) from n)
  (setq *rec-enabled* on)
  (machine-run +steps+)
  (setq *rec-enabled* 1)
  (state-parts))

(defun compare (pc from n k)
  "the program (ARM's) interpreted, then recompiled: the state's hash, and whether they agree, else each part that
   differs, interpreted then recompiled"
  (declare (type u32 pc from n) (type s32 k))
  (arm pc from n k 0)
  (dotimes (i +parts+) (setf (aref *was* i) (aref *got* i)))
  (let ((e0 (rec-entered)) (l0 (rec-linked)) (same t))
    (declare (type u64 e0 l0))
    (arm pc from n k 1)
    (dotimes (i +parts+) (unless (= (aref *was* i) (aref *got* i)) (setq same nil)))
    (host-write-string ": state ") (host-write-hex (parts-hash *was*) 16)
    (host-write-string ", pc ") (host-write-hex (aref *was* 38) 8)
    (host-write-string ", ran ") (host-write-udec (aref *was* 45))
    (host-write-string ", exc ") (host-write-udec (aref *was* 43))
    (if same
        (progn (host-write-string ": same, entered ") (host-write-udec (- (rec-entered) e0))
               (host-write-string " times, ") (host-write-udec (- (rec-linked) l0)) (host-write-string " through links"))
        (progn
          (host-write-string ": DIFFER")
          (dotimes (i +parts+)
            (unless (= (aref *was* i) (aref *got* i))
              (host-write-string " ") (say-part i) (host-write-string " ")
              (host-write-hex (aref *was* i) 16) (host-write-string "/") (host-write-hex (aref *got* i) 16)))))
    (host-newline)))

(defmacro vu0-starts-outside-p ()
  "are VCALLMS and VCALLMSR outside the blocks (REC-OUTSIDE-P)?"
  `(and (rec-outside-p ,(zero-word 'isa.mips::vcallms)) (rec-outside-p ,(zero-word 'isa.mips::vcallmsr))))

;; every instruction's emitter within the registers its count says (needs.lisp)
(define-needs-check ee-needs isa.mips::r5900 rec isa.mips::r5900-decode isa.mips::daddu :begin nil)
(define-needs-check ee-needs-la isa.mips::r5900 rec isa.mips::r5900-decode nil :begin nil :native rec-load-addr
  :what "load addresses")
(define-needs-check ee-needs-lv isa.mips::r5900 rec isa.mips::r5900-decode nil :begin nil :native rec-load-value
  :what "load values")
(define-needs-check ee-needs-sa isa.mips::r5900 rec isa.mips::r5900-decode nil :begin nil :native rec-store-addr
  :what "store addresses")
(define-needs-check ee-needs-sv isa.mips::r5900 rec isa.mips::r5900-decode nil :begin nil :native rec-store-value
  :what "store values")

(define-entry main "main" ()
  (unless (vu0-starts-outside-p)
    (host-write-string "VCALLMS or VCALLMSR held by a block, not stepped by the run loop") (host-newline))
  (dotimes (k +nprogs+)
    (host-write-string "prog ") (host-write-dec k)
    (compare (+ (if (= (mod k 3) 2) #x80000000 0) +org+) (* k +rlen+) +rlen+ k))
  (host-write-string "self-modifying loop")
  (compare #x00902000 +selfmod-at+ +selfmod-len+ -1)
  (host-write-string "address error in the slot of a branch not taken")
  (compare #x00903000 +slotexc-at+ +slotexc-len+ -1)
  (host-write-string "address error in the slot of a branch taken")
  (compare #x00903100 (+ +slotexc-at+ +slotexc-len+) +slotexc-len+ -1)
  (host-write-string "a loop rewritten from another line")
  (compare #x00904000 +selfmod-far-at+ +selfmod-far-len+ -1)
  (dotimes (k +nmmi+)
    (host-write-string "multimedia prog ") (host-write-dec k)
    (compare (+ (if (= (mod k 3) 2) #x80000000 0) +org+) (+ +mmi-at+ (* k +rlen+)) +rlen+ (+ +nprogs+ k)))
  (host-write-string "instructions that write nothing")
  (let ((c0 *rec-calls-run*))
    (declare (type u64 c0))
    (compare #x00905000 +noops-at+ +noops-len+ -1)
    (host-write-string "  their interpreter calls ") (host-write-udec (- *rec-calls-run* c0)) (host-newline))
  (host-write-string "register jumps")
  (compare #x00905100 +regjumps-at+ +regjumps-len+ -1)
  (host-write-string "a register jump to a misaligned address")
  (compare #x00905200 +regjump-err-at+ +regjump-err-len+ -1)
  (host-write-string "loads and stores in delay slots")
  (let ((c0 *rec-calls-run*))
    (declare (type u64 c0))
    (compare #x00905300 +slotmem-at+ +slotmem-len+ -1)
    (host-write-string "  their interpreter calls ") (host-write-udec (- *rec-calls-run* c0)) (host-newline))
  (host-write-string "blocks ") (host-write-udec *rec-blocks*)
  (host-write-string "; instructions native ") (host-write-udec *rec-native*)
  (host-write-string ", interpreted ") (host-write-udec *rec-fallback*)
  (host-write-string " (through the step that decodes ") (host-write-udec *rec-decoding-steps*)
  (host-write-string "), interpreter calls run ") (host-write-udec *rec-calls-run*)
  (host-write-string "; branches ") (host-write-udec *rec-branches*)
  (host-write-string " (native slots ") (host-write-udec *rec-slots-native*) (host-write-string ")")
  (host-write-string ", lines dropped ") (host-write-udec *rec-dropped*)
  (host-write-string ", cells emptied for a dropped block ") (host-write-udec *rec-unlinked*)
  (host-newline)
  (needs-say-taken-back)
  (ee-needs)
  (ee-needs-la)
  (ee-needs-lv)
  (ee-needs-sa)
  (ee-needs-sv))

#-ctil (main)
