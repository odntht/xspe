;; The VR4300 recompiled against the interpreter: random programs of
;; straight code run by vr4300-step and by the run loop's CPU-STEPS of
;; src/rec/mips.lisp (blocks made from the isel's plans: on IA-32,
;; src/isel/mipsi386.lisp, i486 code with a register as two 32-bit halves;
;; on x86-64, mipsx86.lisp, a register a host register) from the same state
;; must end in the same state. Lowered to C (tests/rec/tests.cmake: with
;; -m32 -march=i486 for IA-32) the blocks are real host code.
;;
;; The programs draw from the VR4300 description, with forward branches
;; and jumps of 1 to 4 words (never in a delay slot) and data accesses
;; at r29, which holds a KSEG0 data address. No instruction writes r29.
;; Register fields include r0 and equal fields. Immediates are random.
;; The registers start as random 64-bit values, half of them sign-extended 32-bit ones. Each
;; program runs whole, then again with budgets that end blocks early.
(in-package :rec)

(defconstant +org+ #x1000 "the code's physical address (KSEG0 80001000h)")
(defconstant +data+ #x40000 "the data's physical address (r29: KSEG0 80040000h)")
(defconstant +nrandom+ 40)
(defconstant +rlen+ 48)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *seed* 20261204)
  (defun lcg (n)
    "a deterministic pseudo-random integer below N (the same in every Lisp)"
    (setq *seed* (ldb (byte 64 0) (+ (* *seed* 6364136223846793005) 1442695040888963407)))
    (mod (ash *seed* -24) n))
  (defun lcg64 () (logior (ash (lcg (ash 1 32)) 32) (lcg (ash 1 32))))

  ;; Draw in ISA definition order, independent of the host's plans. RANDOM-BRANCH
  ;; supplies forward control flow. Keep indirect jumps, system state changes
  ;; and raw coprocessor encodings out of the straight code.
  (defparameter *straight-insns*
    (loop for insn in (isa-insn-list 'isa.mips::vr4300)
          unless (or (intersection (mapcar #'car (insn-fields insn))
                                   '(isa.mips::offset isa.mips::target isa.mips::cofun))
                     (member (symbol-name (insn-name insn))
                             '("JR" "JALR" "ERET" "RFE" "WAIT" "MTC0" "DMTC0" "CTC0" "TLBWI" "TLBWR"
                               "TLBR" "TLBP" "CACHE") :test #'string=))
            collect insn))

  (defun random-insn ()
    (let* ((insn (nth (lcg (length *straight-insns*)) *straight-insns*))
           (flags (fifth (isa.mips::mips-encoding-entry (insn-name insn) :vr4300)))
           (mem (intersection flags '(:lm :cld :sm))))
      (apply #'isa-encode 'isa.mips::vr4300 (insn-name insn)
             (loop for (f nil w) in (insn-fields insn)
                   for n = (symbol-name f)
                   append (list (intern n :keyword)
                                (cond ((and mem (string= n "RS")) 29)
                                      ((and mem (string= n "IMM")) (* 8 (lcg 32)))
                                      ;; Random and Count depend on retirement and clock accounting.
                                      ;; Read stable COP0 state in this instruction semantics test.
                                      ((and (string= n "RD")
                                            (member (symbol-name (insn-name insn)) '("MFC0" "DMFC0") :test #'string=))
                                       (nth (lcg 8) '(8 12 13 14 15 16 17 30)))
                                      ((member n '("RS" "RT" "RD") :test #'string=)
                                       (if (= (lcg 6) 0) 0 (1+ (lcg 28))))
                                      (t (lcg (ash 1 w)))))))))

  (defparameter *branch-names* '("BEQ" "BNE" "BLEZ" "BGTZ" "BLTZ" "BGEZ" "BEQL" "BNEL" "BLEZL" "BGTZL" "BLTZL"
                                 "BGEZL" "BLTZAL" "BGEZAL" "J" "JAL"))

  (defun random-branch (i)
    "a forward branch or jump at the program's I-th word, 1 to 4 words past its slot"
    (let* ((insn (find-insn 'isa.mips::vr4300 (intern (nth (lcg (length *branch-names*)) *branch-names*) :isa.mips)))
           (off (1+ (lcg 4))))
      (apply #'isa-encode 'isa.mips::vr4300 (insn-name insn)
             (loop for (f nil w) in (insn-fields insn)
                   for n = (symbol-name f)
                   append (list (intern n :keyword)
                                (cond ((string= n "OFFSET") off)
                                      ((string= n "TARGET")
                                       (ldb (byte 26 0) (ash (+ #x80000000 +org+ (* 4 (+ i 1 off))) -2)))
                                      ((member n '("RS" "RT") :test #'string=)
                                       (if (= (lcg 4) 0) 0 (1+ (lcg 28))))
                                      (t (lcg (ash 1 w)))))))))

  (defun all-programs ()
    "straight code with a branch at times (never in a delay slot)"
    (loop repeat +nrandom+
          collect (let ((prev nil))
                    (loop for i below +rlen+
                          collect (if (and (not prev) (< i (- +rlen+ 2)) (= (lcg 5) 0))
                                      (progn (setq prev t) (random-branch i))
                                      (progn (setq prev nil) (random-insn))))))))

(defmacro define-programs ()
  (let* ((progs (all-programs)) (words (apply #'append progs)))
    `(progn
       (defconstant +nprogs+ ,(length progs))
       (declaim (type (simple-array u32 (,(length words))) *words*)
                (type (simple-array u64 (,(* 32 (length progs)))) *init*))
       (defparameter *words* (make-array ,(length words) :element-type '(unsigned-byte 32)
                                                         :initial-contents ',words))
       (defparameter *init*
         (make-array ,(* 32 (length progs)) :element-type '(unsigned-byte 64)
                     :initial-contents ',(loop repeat (* 32 (length progs))
                                               collect (let ((v (lcg64)))
                                                         (if (= (lcg 2) 0)
                                                             (ldb (byte 64 0) (- (logand v #xFFFFFFFF)
                                                                                 (if (logbitp 31 v) (ash 1 32) 0)))
                                                             v))))))))

(define-programs)

;; one word of each VR4300 load a block may run natively
(defmacro define-load-words ()
  (let ((names '("lb" "lbu" "lh" "lhu" "lw" "ld" "lwu")))
    `(progn
       (declaim (type (simple-array u32 (,(length names))) *load-words*))
       (defparameter *load-words*
         (make-array ,(length names) :element-type '(unsigned-byte 32)
                     :initial-contents ',(mapcar (lambda (n) (isa-encode 'isa.mips::vr4300 (intern (string-upcase n) :isa.mips)
                                                                         :rs 29 :rt 1))
                                                 names)))
       (defun load-name (k)
         (declare (type u32 k))
         (case k ,@(loop for n in names for k from 0 collect `(,k ,n)) (t "?"))))))

;; the four VR4300 FP branches (offset 2, skipping one fall-through word past the delay slot)
(defmacro define-bc1-words ()
  (let ((names '("bc1f" "bc1t" "bc1fl" "bc1tl")))
    `(progn
       (declaim (type (simple-array u32 (,(length names))) *bc1-words*))
       (defparameter *bc1-words*
         (make-array ,(length names) :element-type '(unsigned-byte 32)
                     :initial-contents ',(mapcar (lambda (n) (isa-encode 'isa.mips::vr4300 (intern (string-upcase n) :isa.mips)
                                                                         :offset 2))
                                                 names))))))
(define-bc1-words)

(define-load-words)

(declaim (type isa.mips::mips *a* *b*))
(defvar *a* (isa.mips::make-mips))
(defvar *b* (isa.mips::make-mips))

(defun load-program (k)
  (declare (type u32 k))
  (dotimes (i +rlen+)
    (isa.mips::mips-bus-write32 (+ +org+ (* 4 i)) (aref *words* (+ (* k +rlen+) i)))))

(defun init (cpu k)
  "the state program K starts from, and its data"
  (declare (type isa.mips::mips cpu) (type u32 k))
  ;; Floating-point registers, coprocessor latches and LL/SC state must also start fresh.
  (isa.mips::vr4300-reset cpu)
  (isa.mips::mips-reset cpu #x80001000)
  (setf (aref (isa.mips::mips-cop0 cpu) 12) #x60000000)   ; Status: kernel mode, no interrupts, COP1 and COP2 usable
  (dotimes (i 32) (setf (aref (isa.mips::mips-gpr cpu) i) (aref *init* (+ (* 32 k) i))))
  (setf (aref (isa.mips::mips-gpr cpu) 0) 0
        (aref (isa.mips::mips-gpr cpu) 29) #xFFFFFFFF80040000)
  (dotimes (i 64) (isa.mips::mips-bus-write32 (+ +data+ (* 4 i)) (wrap 32 (* (+ i 1) #x9E3779B9))))
  ;; the exception vector (80000180h): back past the instruction that raised (a trap condition that held, an
  ;; overflow), so the program goes on: MFC0 k1, EPC; ADDIU k1, k1, 4; MTC0 k1, EPC; ERET
  (isa.mips::mips-bus-write32 #x180 #x401B7000)
  (isa.mips::mips-bus-write32 #x184 #x277B0004)
  (isa.mips::mips-bus-write32 #x188 #x409B7000)
  (isa.mips::mips-bus-write32 #x18C #x42000018))

(defun mix (h x)
  (declare (type u64 h x))
  (wrap 64 (+ (* h 31) (logxor x (ash h -17)))))

(defun state-hash (cpu)
  (declare (type isa.mips::mips cpu))
  (let ((h 0))
    (declare (type u64 h))
    (dotimes (i 32) (setq h (mix h (aref (isa.mips::mips-gpr cpu) i))))
    (dotimes (i 32) (setq h (mix h (aref (isa.mips::mips-fpd cpu) i))))
    (setq h (mix h (isa.mips::mips-fcr31 cpu)))
    (setq h (mix h (isa.mips::mips-cop2l cpu)))
    (setq h (mix h (isa.mips::mips-llbit cpu)))
    (setq h (mix h (isa.mips::mips-hi cpu)))
    (setq h (mix h (isa.mips::mips-lo cpu)))
    (setq h (mix h (isa.mips::mips-pc cpu)))
    (setq h (mix h (isa.mips::mips-npc cpu)))
    (setq h (mix h (isa.mips::mips-nnpc cpu)))
    (setq h (mix h (isa.mips::mips-exc cpu)))
    (dotimes (i 64) (setq h (mix h (isa.mips::mips-bus-read32 (+ +data+ (* 4 i))))))
    h))

(defun same-p (a b)
  (declare (type isa.mips::mips a b))
  (let ((ok t))
    (dotimes (i 32)
      (unless (= (aref (isa.mips::mips-gpr a) i) (aref (isa.mips::mips-gpr b) i))
        (setq ok nil)
        (host-write-string " r") (host-write-dec i) (host-write-string " ")
        (host-write-hex (aref (isa.mips::mips-gpr a) i) 16) (host-write-string "/")
        (host-write-hex (aref (isa.mips::mips-gpr b) i) 16)))
    (and ok (= (isa.mips::mips-hi a) (isa.mips::mips-hi b)) (= (isa.mips::mips-lo a) (isa.mips::mips-lo b))
         (= (isa.mips::mips-pc a) (isa.mips::mips-pc b)) (= (isa.mips::mips-npc a) (isa.mips::mips-npc b))
         (= (isa.mips::mips-nnpc a) (isa.mips::mips-nnpc b)) (= (isa.mips::mips-exc a) (isa.mips::mips-exc b)))))

(defun run-one (k budget)
  "program K interpreted, then recompiled with blocks of at most BUDGET instructions"
  (declare (type u32 k budget))
  (let ((n 0) (ha 0) (hb 0))
    (declare (type u32 n) (type u64 ha hb))
    (load-program k)
    (init *a* k)
    ;; the reference: the machine's run loop with the recompiler off, so an exception (a trap condition that
    ;; holds, an overflow) is taken as the recompiled run's interpreter way takes it
    (setq *rec-enabled* 0)
    (loop
      (when (>= n +rlen+) (return))
      (setq sys.n64::*budget* (- +rlen+ n))
      (setq n (+ n (sys.n64::cpu-steps *a* 1))))
    (setq *rec-enabled* 1 n 0)
    (setq ha (state-hash *a*))
    (init *b* k)
    (loop
      (when (>= n +rlen+) (return))
      (setq sys.n64::*budget* (min budget (- +rlen+ n)))
      (setq n (+ n (sys.n64::cpu-steps *b* 1))))
    (setq hb (state-hash *b*))
    (host-write-string "prog ") (host-write-dec k) (host-write-string " budget ") (host-write-dec budget)
    (host-write-string ": state ") (host-write-hex ha 16)
    (if (and (= n +rlen+) (= ha hb) (same-p *a* *b*))
        (host-write-string " same")
        (progn (host-write-string " DIFFER: rec ") (host-write-dec n) (host-write-string " steps, state ")
               (host-write-hex hb 16)))
    (host-newline)))

;; A jump to an unaligned address: the fetch there raises an address error
;; (AdEL) with BadVAddr the target, before any instruction at it runs. A
;; block must not start at such a pc (the table's key drops its low bits).
;; The run loop with the recompiler off, then on, from the same state: JR
;; r8 (r8 = KSEG0 8000100Ah, in the code), its slot a NOP; 200 steps (the
;; exception vector, 80000180h, is NOPs): the pc, BadVAddr and EPC after.
(defun unaligned-one (on)
  (declare (type u32 on))
  (let ((n 0))
    (declare (type u32 n))
    (isa.mips::mips-bus-write32 +org+ #x01000008)
    (dotimes (i 15) (isa.mips::mips-bus-write32 (+ +org+ (* 4 (+ i 1))) 0))
    ;; the words from 80001008h read from 8000100Ah and 8000100Eh as ADDIU
    ;; r9, r9, 1 (a block's own code, no interpreter call), from 80001012h
    ;; as JR r31, which ends the block early enough for the budget
    (isa.mips::mips-bus-write32 (+ +org+ 8) #x00002529)
    (isa.mips::mips-bus-write32 (+ +org+ 12) #x00012529)
    (isa.mips::mips-bus-write32 (+ +org+ 16) #x000103E0)
    (isa.mips::mips-bus-write32 (+ +org+ 20) #x00080000)
    (init *b* 0)
    (setf (aref (isa.mips::mips-gpr *b*) 8) #xFFFFFFFF8000100A)
    (setq *rec-enabled* on)
    (loop
      (when (>= n 200) (return))
      (setq sys.n64::*budget* (- 200 n))
      (setq n (+ n (sys.n64::cpu-steps *b* 1))))
    (setq *rec-enabled* 1)
    nil))

(defun unaligned-out (cpu)
  (declare (type isa.mips::mips cpu))
  (host-write-string " pc ") (host-write-hex (isa.mips::mips-pc cpu) 8)
  (host-write-string " BadVAddr ") (host-write-hex (aref (isa.mips::mips-cop0w cpu) 8) 16)
  (host-write-string " EPC ") (host-write-hex (aref (isa.mips::mips-cop0w cpu) 14) 16))

(defun run-unaligned ()
  (let ((pc 0) (bad 0) (epc 0))
    (declare (type u64 pc bad epc))
    (unaligned-one 0)
    (setq pc (isa.mips::mips-pc *b*) bad (aref (isa.mips::mips-cop0w *b*) 8) epc (aref (isa.mips::mips-cop0w *b*) 14))
    (host-write-string "unaligned jump:") (unaligned-out *b*)
    (rec-reset)
    (unaligned-one 1)
    (if (and (= pc (isa.mips::mips-pc *b*)) (= bad (aref (isa.mips::mips-cop0w *b*) 8))
             (= epc (aref (isa.mips::mips-cop0w *b*) 14)))
        (host-write-string " same")
        (progn (host-write-string " DIFFER: rec") (unaligned-out *b*)))
    (host-newline)))

;; A state slot of 8 bits or fewer from each kind of host register (rec-state-out): on IA-32 EAX and EBX
;; have a byte form, ESI and EDI go through AL. A block made by hand (no plan of the VR4300 writes such a
;; slot) stores ESI's low 4 bits, EDI's 8, EBX's 3 and EAX's 1 into the bytes of ldv (all ones before),
;; then each register's word into r1-r4: the bytes past the four and the registers must come out as they
;; went in. Only lowered code runs it: a Lisp runs no machine code.
(defun byte-slots ()
  (let ((off (rec-ldv-off)) (entry 0) (slot 0) (ok t))
    (declare (type u32 off entry slot))
    (rec-reset)
    (rec-lock)
    ;; run alone (host-code-run): no chain record, no position for an interpreter call
    (setq *rec-chain* 0 *rec-step-pos* 0)
    (setq entry (rec-emit-prologue))
    (rec-x86 (rec-form push.r64) 0 3 0 0)
    (rec-x86 (rec-form push.r64) 0 6 0 0)
    (rec-x86 (rec-form push.r64) 0 7 0 0)
    (rec-x86 (rec-form mov.r64.imm64) 0 0 0 #xA5A5A5A5)
    (rec-x86 (rec-form mov.r64.imm64) 0 3 0 #x2F)
    (rec-x86 (rec-form mov.r64.imm64) 0 6 0 #x12345678)
    (rec-x86 (rec-form mov.r64.imm64) 0 7 0 #x9ABCDEF0)
    (rec-state-out off 4 6)
    (rec-state-out (+ off 1) 8 7)
    (rec-state-out (+ off 2) 3 3)
    (rec-state-out (+ off 3) 1 0)
    (rec-x86-ctx (rec-form mov.r/m32.r32) 0 (rec-gpr-off 1))
    (rec-x86-ctx (rec-form mov.r/m32.r32) 3 (rec-gpr-off 2))
    (rec-x86-ctx (rec-form mov.r/m32.r32) 6 (rec-gpr-off 3))
    (rec-x86-ctx (rec-form mov.r/m32.r32) 7 (rec-gpr-off 4))
    (rec-x86 (rec-form pop.r64) 0 7 0 0)
    (rec-x86 (rec-form pop.r64) 0 6 0 0)
    (rec-x86 (rec-form pop.r64) 0 3 0 0)
    (rec-emit-jmp *rec-exit*)
    (setq slot (rec-commit-block #x80000000 1 entry 0))
    (host-rec-unlock)
    (setf (isa.mips::mips-ldv *b*) #xFFFFFFFFFFFFFFFF (isa.mips::mips-pc *b*) #x80000000)
    (dotimes (i 4) (setf (aref (isa.mips::mips-gpr *b*) (+ i 1)) 0))
    (host-code-run (aref *rec-entry* slot) *b*)
    (host-write-string "byte slots: ldv ") (host-write-hex (isa.mips::mips-ldv *b*) 16)
    (host-write-string ", r1-r4")
    (dotimes (i 4)
      (host-write-string " ") (host-write-hex (aref (isa.mips::mips-gpr *b*) (+ i 1)) 8))
    (unless (= (isa.mips::mips-ldv *b*) #xFFFFFFFF0107F008) (setq ok nil))
    (unless (and (= (aref (isa.mips::mips-gpr *b*) 1) #xA5A5A5A5) (= (aref (isa.mips::mips-gpr *b*) 2) #x2F)
                 (= (aref (isa.mips::mips-gpr *b*) 3) #x12345678) (= (aref (isa.mips::mips-gpr *b*) 4) #x9ABCDEF0))
      (setq ok nil))
    (host-write-string (if ok " same" " DIFFER: want ldv FFFFFFFF0107F008, r1-r4 A5A5A5A5 0000002F 12345678 9ABCDEF0"))
    (host-newline)
    (rec-reset)))

;; A linked block's interpreted instruction that leaves (emit.lisp's rec-emit-fallback with *rec-chain*): the
;; native instructions before it go into the run's chain record, which on IA-32 is the block's third argument
;; (rec-chain-arg), above its pushes, not at the stack pointer. A block made by hand, linked, whose one instruction,
;; SYSCALL, the interpreter runs (it raises, so the block leaves there), with 3 native ones said to come before it,
;; run through host-code-run-chain: it ran 1 instruction, and the run's record holds 3 natives. Only lowered code
;; runs it: a Lisp runs no machine code (n64.lisp's host-code-run-chain).

(defun linked-exit ()
  (let ((entry 0) (slot 0) (n 0) (native 0))
    (declare (type u32 entry slot n native))
    (rec-reset)
    (isa.mips::mips-bus-write32 0 #x0000000C)
    (rec-lock)
    (setq *rec-chain* 1 *rec-step-pos* 0 *rec-native-before* 3)
    (setq entry (rec-emit-prologue))
    (rec-emit-fallback #x80000000 0 #x0000000C)
    (rec-x86 (rec-form mov.r32.imm32) 0 0 0 1)
    (rec-emit-jmp *rec-exit*)
    (setq *rec-chain* 0 *rec-native-before* 0)
    (setq slot (rec-commit-block #x80000000 1 entry 0))
    (host-rec-unlock)
    (init *b* 0)
    (isa.mips::mips-reset *b* #x80000000)
    (setq n (host-code-run-chain (aref *rec-entry* slot) *b* 100) native (host-code-chain-native))
    (host-write-string "linked block left at an interpreted instruction: ran ") (host-write-udec n)
    (host-write-string ", natives ") (host-write-udec native)
    (host-write-string (if (and (= n 1) (= native 3) (/= (isa.mips::mips-exc *b*) 0))
                           " same"
                           " DIFFER: want ran 1, natives 3, the exception raised"))
    (host-newline)
    (setf (isa.mips::mips-exc *b*) 0)
    (rec-reset)))

;; VR4300 BC1F/BC1T/BC1FL/BC1TL translated as native delay-slot branches with their COP1-unusable trap:
;; each branch runs against the interpreter under CU1=1/C=0, CU1=1/C=1 (taken, not taken, likely nullify)
;; and CU1=0 (COP1 unusable exception, delay slot unexecuted, exact PC/Cause/EPC).
(defun bc1-run (cpu on cu1 c steps)
  (declare (type isa.mips::mips cpu) (type u32 on cu1 c steps))
  (let ((n 0))
    (declare (type u32 n))
    (init cpu 0)
    (setf (aref (isa.mips::mips-gpr cpu) 1) 0
          (aref (isa.mips::mips-gpr cpu) 2) 0
          (aref (isa.mips::mips-gpr cpu) 3) 0
          (aref (isa.mips::mips-gpr cpu) 4) 0
          (aref (isa.mips::mips-cop0 cpu) 12) (if (= cu1 1) #x20000000 0)
          (isa.mips::mips-fcr31 cpu) (if (= c 1) #x00800000 0))
    (setq *rec-enabled* on)
    (loop
      (when (>= n steps) (return))
      (setq sys.n64::*budget* (- steps n))
      (setq n (+ n (sys.n64::cpu-steps cpu 1))))
    (setq *rec-enabled* 1)
    n))

(defun bc1-branches ()
  (let ((native 0) (same 0) (total 0))
    (declare (type u32 native same total))
    (dotimes (b 4)
      (let ((w (aref *bc1-words* b)))
        (declare (type u32 w))
        (unless (= (rec-branch-kind w) 0) (setq native (+ native 1)))
        ;; 0: addiu r1, r1, 1  ; 1: bc1* +2  ; 2: addiu r2, r2, 1 (slot)
        ;; 3: addiu r3, r3, 10 (fall-through) ; 4: addiu r4, r4, 100 (target) ; 5: nop
        (isa.mips::mips-bus-write32 (+ +org+ 0)  #x24210001)
        (isa.mips::mips-bus-write32 (+ +org+ 4)  w)
        (isa.mips::mips-bus-write32 (+ +org+ 8)  #x24420001)
        (isa.mips::mips-bus-write32 (+ +org+ 12) #x2463000A)
        (isa.mips::mips-bus-write32 (+ +org+ 16) #x24840064)
        (isa.mips::mips-bus-write32 (+ +org+ 20) 0)
        (dotimes (mode 3)
          (let* ((cu1 (if (= mode 2) 0 1))
                 (c (if (= mode 1) 1 0))
                 (steps (if (= cu1 0) 2 4))
                 (na 0) (nb 0) (ha 0) (hb 0))
            (declare (type u32 cu1 c steps na nb) (type u64 ha hb))
            (rec-reset)
            (setq na (bc1-run *a* 0 cu1 c steps) ha (state-hash *a*))
            (setq nb (bc1-run *b* 1 cu1 c steps) hb (state-hash *b*))
            (setq total (+ total 1))
            (if (and (= na nb) (= ha hb) (same-p *a* *b*)
                     (= (aref (isa.mips::mips-cop0 *a*) 13) (aref (isa.mips::mips-cop0 *b*) 13))
                     (= (aref (isa.mips::mips-cop0 *a*) 14) (aref (isa.mips::mips-cop0 *b*) 14)))
                (setq same (+ same 1))
                (progn
                  (host-write-string "bc1 DIFFER b=") (host-write-udec b)
                  (host-write-string " mode=") (host-write-udec mode)
                  (host-write-string " na=") (host-write-udec na)
                  (host-write-string " nb=") (host-write-udec nb)
                  (host-newline)))))))
    (host-write-string "bc1 branches: ") (host-write-udec native)
    (host-write-string " native, ") (host-write-udec same)
    (host-write-string "/") (host-write-udec total)
    (host-write-string " cases same")
    (host-newline)
    (rec-reset)))

;; A branch to itself with a NOP in its slot is linked into no block: the run loop runs one turn and counts those that it
;; proves the same (src/sys/n64/waits.lisp). It must end where the interpreter ends that runs each, at an odd count of
;; instructions; the turns counted are said, so that a build that only runs them shows.
(defun self-loop-run (cpu on w r9)
  "201 instructions from the branch W, a NOP in its slot and NOPs after it; r8 is 5, r9 R9"
  (declare (type isa.mips::mips cpu) (type u32 on w r9))
  (let ((n 0))
    (declare (type u32 n))
    (dotimes (i 256) (isa.mips::mips-bus-write32 (+ +org+ (* 4 i)) 0))
    (isa.mips::mips-bus-write32 +org+ w)
    (init cpu 0)
    (setf (aref (isa.mips::mips-gpr cpu) 8) 5
          (aref (isa.mips::mips-gpr cpu) 9) r9)
    (setq *rec-enabled* on)
    (loop
      (when (>= n 201) (return))
      (setq sys.n64::*budget* (- 201 n))
      (setq n (+ n (sys.n64::cpu-steps cpu 1))))
    (setq *rec-enabled* 1)
    n))

(defun self-loops ()
  (let ((same 0) (idle *rec-idle*))
    (declare (type u32 same) (type u64 idle))
    (dotimes (k 5)
      (let ((w (case k (0 #x1000FFFF)                     ; BEQ r0, r0, itself
                       (1 #x08000400)                     ; J itself
                       (2 #x0C000400)                     ; JAL itself: the first turn changes r31, the next ones nothing
                       (t #x1109FFFF)))                   ; BEQ r8, r9, itself: taken, then not
            (r9 (if (= k 4) 6 5)) (na 0) (nb 0) (ha 0) (hb 0))
        (declare (type u32 w r9 na nb) (type u64 ha hb))
        (rec-reset)
        (setq na (self-loop-run *a* 0 w r9) ha (state-hash *a*))
        (setq nb (self-loop-run *b* 1 w r9) hb (state-hash *b*))
        (if (and (= na nb) (= ha hb) (same-p *a* *b*))
            (setq same (+ same 1))
            (progn (host-write-string "self-loop DIFFER ") (host-write-dec k) (host-write-string " na=") (host-write-udec na)
                   (host-write-string " nb=") (host-write-udec nb) (host-newline)))))
    (host-write-string "branches to themselves: ") (host-write-udec same)
    (host-write-string "/5 cases same, instructions counted ") (host-write-udec (- *rec-idle* idle))
    (host-newline)
    (rec-reset)))

(define-entry main "main" ()
  ;; The decoded NOP must have an entry of its own, even on a model with slot state.
  (when (= (rec-step-address 0) (entry-address rec-step))
    (host-write-string "decoded instruction uses the full step")
    (return-from main 1))
  ;; a call into C from a block on a misaligned stack stops at its INT3 (emit.lisp), whatever the C compiler
  (setq *rec-stack-check* 1)
  (run-unaligned)
  (dotimes (k +nprogs+)
    (rec-reset)
    (run-one k 1000)
    (run-one k (+ 3 (mod k 7))))
  (host-write-string "blocks ") (host-write-udec *rec-blocks*)
  (host-write-string ", run ") (host-write-udec *rec-entered*)
  (host-write-string " (went on through links ") (host-write-udec (rec-linked)) (host-write-string ")")
  (host-newline)
  (host-write-string "instructions native ") (host-write-udec *rec-native*)
  (host-newline)
  (host-write-string "instructions fallback ") (host-write-udec *rec-fallback*)
  (host-newline)
  (host-write-string "branches ") (host-write-udec *rec-branches*)
  (host-write-string " (native slots ") (host-write-udec *rec-slots-native*) (host-write-string ")")
  (host-newline)
  ;; the loads a block runs from RDRAM natively (REC-LOAD-BITS): one gone turns into the interpreter's
  (host-write-string "native loads:")
  (dotimes (k (length *load-words*))
    (unless (= (rec-load-bits (aref *load-words* k)) 0)
      (host-write-string " ") (host-write-string (load-name k))))
  (host-newline)
  (bc1-branches)
  (self-loops)
  #+ctil (byte-slots)
  #+ctil (linked-exit))

#-ctil (main)
