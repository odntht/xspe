;;;; branch.lisp - PPU branches, CR logical ops, SPR moves, system call, sync.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Next-instruction convention (defcontrol ppu, util.lisp): the step
;;;; function (exec.lisp) sets npc to pc + 4 before it runs an instruction
;;;; and moves npc to pc afterwards. Only a taken branch writes npc (core's
;;;; branch-to); every other instruction leaves it as pc + 4. Link forms
;;;; (LK = 1) set LR to pc + 4 whether or not the branch is taken.

(in-package :isa.ppc)

;; the address after this instruction (32-bit wrapped in 32-bit mode on :oea64)
(defmacro sf-addr (a)
  (if (ppu-model-has :oea64)
      (let ((x (gensym "A")))
        `(let ((,x ,a)) (if (= (reg-field msr sf) 0) (wrap 32 ,x) ,x)))
      a))

(defmacro next-pc () `(sf-addr (xwrap (link-address))))

;; BO, MSB-0: 0 ignore CR, 1 the CR value wanted, 2 do not decrement CTR,
;; 3 branch when CTR = 0 (else when CTR /= 0), 4 a prediction hint.
;; Decrements CTR when BO2 = 0 and yields the "condition met" test.
;; On :oea64 in 32-bit mode (MSR[SF] = 0), CTR's low 32 bits are tested ([PPCISA] Book I).
(defmacro bo-cond (bo bi)
  `(progn
     (when (= (msb-bit 5 ,bo 2) 0)
       (set-reg ctr (xwrap (- (reg ctr) 1))))
     (and (or (= (msb-bit 5 ,bo 2) 1)
              (/= (b2i (/= ,(if (ppu-model-has :oea64)
                                '(if (= (reg-field msr sf) 0) (wrap 32 (reg ctr)) (reg ctr))
                                '(reg ctr))
                            0))
                  (msb-bit 5 ,bo 3)))
          (or (= (msb-bit 5 ,bo 0) 1)
              (= (cr-bit ,bi) (msb-bit 5 ,bo 1))))))

(defppu b ((18 6) "li:24 aa:1 lk:1") (:asm "b" (rel li)) (:doc "Branch")
  (let ((off (sext 26 (ash li 2))))
    (when (= lk 1) (set-reg lr (next-pc)))
    (branch-to (sf-addr (if (= aa 1) off (pc-rel off))))))

;; BO hint encoding depends on the PowerPC generation:
;;   - PowerISA 2.02+ (Cell/ppc64le, no :oea): 2-bit `at` hint, located at BO[3:4] (mask 3:
;;     0 none, 2 not-taken, 3 taken) for condition-only forms (BO[0]=0, BO[2]=1), and at
;;     BO[1] & BO[4] (mask 9: 0 none, 8 not-taken, 9 taken) for counter-only forms
;;     (BO[0]=1, BO[2]=0). Combined CR+CTR forms carry no hint ([PPCISA] Book I 2.4).
;;   - PowerPC 750 family (:oea: gekko/broadway/espresso): 1-bit `y` hint at BO[4] (mask 1:
;;     0 static default, 1 reverse static default; [PPC32PEM] 4.2.4.2).
(defmacro defppu-br (name pieces doc ctr-p &body body)
  `(defppu ,name ,pieces
     (:asm ,(string-downcase (symbol-name name))
           ,@(case name
               (bc '(bo bi (rel bd)))
               (t '(bo bi bh))))
     (:doc ,doc)
     (:props :branch-hint
             ,(if (ppu-model-has :oea)
                  '(:kind :in-word :field bo :mode :reverse-default :mask 1 :default 0 :reverse 1
                    :ref "[PPC32PEM] 4.2.4.2")
                  `(:kind :in-word :field bo
                    :forms ((:kind :cond :when (:mask 20 :value 4) :mask 3 :none 0 :not-taken 2 :taken 3)
                            ,@(when ctr-p
                                '((:kind :ctr :when (:mask 20 :value 16) :mask 9 :none 0 :not-taken 8 :taken 9))))
                    :ref "[PPCISA] Book I 2.4")))
     ,@body))

(defppu-br bc ((16 6) "bo:5 bi:5 bd:14 aa:1 lk:1") "Branch Conditional" t
  (let ((off (sext 16 (ash bd 2))) (taken (bo-cond bo bi)))
    (when (= lk 1) (set-reg lr (next-pc)))
    (when taken (branch-to (sf-addr (if (= aa 1) off (pc-rel off)))))))

(defppu-br bclr ((19 6) "bo:5 bi:5 000 bh:2" (16 10) "lk:1") "Branch Conditional to Link Register" t
  (let ((target (sf-addr (logand (reg lr) (wrap 64 (lognot 3))))) (taken (bo-cond bo bi)))
    (when (= lk 1) (set-reg lr (next-pc)))
    (when taken (branch-to target))))

;; BO2 = 0 is an invalid form for bcctr: CTR is never decremented here
(defppu-br bcctr ((19 6) "bo:5 bi:5 000 bh:2" (528 10) "lk:1") "Branch Conditional to Count Register" nil
  (let ((target (sf-addr (logand (reg ctr) (wrap 64 (lognot 3))))))
    (when (= lk 1) (set-reg lr (next-pc)))
    (when (or (= (msb-bit 5 bo 0) 1) (= (cr-bit bi) (msb-bit 5 bo 1)))
      (branch-to target))))

;;; CR logical

(defmacro defcrop (name xo doc expr)
  `(defppu ,name ((19 6) "bt:5 ba:5 bb:5" (,xo 10) ".") (:asm ,(string-downcase (symbol-name name)) bt ba bb)
     (:doc ,doc)
     (let ((a (cr-bit ba)) (b (cr-bit bb)))
       (declare (ignorable b))
       (set-cr-bit bt ,expr))))

(defcrop crand 257 "Condition Register AND" (logand a b))
(defcrop cror 449 "Condition Register OR" (logior a b))
(defcrop crxor 193 "Condition Register XOR" (logxor a b))
(defcrop crnand 225 "Condition Register NAND" (- 1 (logand a b)))
(defcrop crnor 33 "Condition Register NOR" (- 1 (logior a b)))
(defcrop creqv 289 "Condition Register Equivalent" (- 1 (logxor a b)))
(defcrop crandc 129 "Condition Register AND with Complement" (logand a (- 1 b)))
(defcrop crorc 417 "Condition Register OR with Complement" (logior a (- 1 b)))

(defppu mcrf ((19 6) "bf:3 .. bfa:3 .. ....." (0 10) ".") (:asm "mcrf" bf bfa)
  (:doc "Move Condition Register Field")
  (set-cr-field bf (cr-field bfa)))

;;; CR and SPR moves

;; one = 0: mfcr, the whole CR. one = 1: mfocrf, the one field FXM selects;
;; Book I leaves the other bits undefined, and all of them when FXM does not
;; select exactly one field
(defppu mfocrf ((31 6) "rt:5 one:1 fxm:8 ." (19 10) ".") (:asm "mfocrf" rt fxm (const one 1))
  (:doc "Move From (One) Condition Register Field")
  (if (= one 0)
      (set-reg gpr rt (reg cr))
      (let ((m 0))
        (dotimes (i 8)
          (when (= (msb-bit 8 fxm i) 1)
            (setq m (logior m (ones 4 (* 4 (- 7 i)))))))
        (set-reg gpr rt (if (= (popcnt 8 fxm) 1)
                            (logior (logand (reg cr) m) (logandc2 (xundefined) m))
                            (xundefined))))))

;; the CR mask of FXM: the four bits of field i where FXM's bit i (MSB-0) is set, written out with no loop
;; so that it reads as one value of FXM (an immediate when the instruction is translated)
(defmacro fxm-mask (fxm)
  `(logior ,@(loop for i below 8 collect `(* (msb-bit 8 ,fxm ,i) ,(ones 4 (* 4 (- 7 i)))))))

;; mtcrf and mtocrf (one = 1, a single FXM bit): the fields FXM selects
(defppu mtocrf ((31 6) "rs:5 one:1 fxm:8 ." (144 10) ".") (:asm "mtocrf" fxm rs (const one 1))
  (:doc "Move To (One) Condition Register Field(s)")
  (let ((m (fxm-mask fxm)))
    (set-reg cr (logior (logand (wrap 32 (reg gpr rs)) m)
                        (logand (reg cr) (wrap 32 (lognot m)))))))

;; the SPR number of an mfspr/mtspr/mftb field: its two 5-bit halves swapped
(defmacro spr-number (f) `(logior (ash (bit-field ,f 0 5) 5) (bit-field ,f 5 5)))

(defconstant +spr-xer+ 1)
(defconstant +spr-lr+ 8)
(defconstant +spr-ctr+ 9)
(defconstant +spr-vrsave+ 256)
(defconstant +spr-tb+ 268)
(defconstant +spr-tbu+ 269)

;; The time base: a 64-bit counter at the model's frequency
;; ((model-value :timebase-hz): the Cell's 79.8 MHz). The reference
;; returns a deterministic counter that advances by one per read, so tests
;; give the same results everywhere; a resolute returns the real time base.
(defvar *reference-timebase* 0)
(defhost host-timebase () (unsigned-byte 64)
  (setq *reference-timebase* (wrap 64 (+ *reference-timebase* 1))))

;; what mftb and mfspr read: the host's time base. A system whose threads
;; run on a virtual clock defines it again from that clock, so that a run on
;; it reads the same time base every time (src/sys/ps3/lv2/sched.lisp)
(defconstant +ppu-timebase-hz+ (with-isa (ppu) (model-value :timebase-hz)))
(declaim (notinline ppu-timebase))
(defun ppu-timebase () (host-timebase))

;; Fast calibrated host-TSC timebase (when tb-mode bit 0 is set on host threads), falling
;; back to ppu-timebase on deterministic virtual clocks or hosts without invariant TSC.
(defmacro ppu-fast-timebase ()
  '(if (= (bit-at (reg tb-mode) 0) 1)
       (wrap 64 (+ (reg tb-offset) (ash (* (wrap 64 (host-tsc)) (reg tb-scale)) -64)))
       (ppu-timebase)))

;; The SPR moves: a model with :oea moves the 750's SPRs (oea.lisp's
;; OEA-MFSPR and OEA-MTSPR); the others XER, LR, CTR, VRSAVE and the time
;; base, :privileged for any other SPR (the HLE has nothing behind it)
(defmacro mfspr-body ()
  (if (or (ppu-model-has :oea) (ppu-model-has :oea64))
      (if (ppu-model-has :oea64) '(oea64-mfspr) '(oea-mfspr))
      '(cond ((= n +spr-xer+) (set-reg gpr rt (reg xer)))
             ((= n +spr-lr+) (set-reg gpr rt (reg lr)))
             ((= n +spr-ctr+) (set-reg gpr rt (reg ctr)))
             ((= n +spr-vrsave+) (set-reg gpr rt (reg vrsave)))
             ((= n +spr-tb+) (set-reg gpr rt (gpr-value (ppu-fast-timebase))))
             ((= n +spr-tbu+) (set-reg gpr rt (ash (ppu-fast-timebase) -32)))
             (t (raise :privileged)))))

(defmacro mtspr-body ()
  (if (or (ppu-model-has :oea) (ppu-model-has :oea64))
      (if (ppu-model-has :oea64) '(oea64-mtspr) '(oea-mtspr))
      '(cond ((= n +spr-xer+) (set-reg xer (logand v #xE000007F)))
             ((= n +spr-lr+) (set-reg lr v))
             ((= n +spr-ctr+) (set-reg ctr v))
             ((= n +spr-vrsave+) (set-reg vrsave (wrap 32 v)))
             (t (raise :privileged)))))

;; the time base a program reads: with :oea, moved by what mttbl and mttbu wrote
(defmacro mftb-value ()
  (cond ((ppu-model-has :oea64) '(oea64-timebase))
        ((ppu-model-has :oea) '(oea-timebase))
        (t '(ppu-fast-timebase))))

(defppu mfspr ((31 6) "rt:5 spr:10" (339 10) ".") (:asm "mfspr" rt (spr spr))
  (:doc "Move From Special Purpose Register")
  (let ((n (spr-number spr)))
    (mfspr-body)))

(defppu mtspr ((31 6) "rs:5 spr:10" (467 10) ".") (:asm "mtspr" (spr spr) rs)
  (:doc "Move To Special Purpose Register")
  (let ((n (spr-number spr)) (v (reg gpr rs)))
    (mtspr-body)))

(defppu mftb ((31 6) "rt:5 tbr:10" (371 10) ".") (:asm "mftb" rt (spr tbr))
  (:doc "Move From Time Base")
  (let ((n (spr-number tbr)))
    (cond ((= n +spr-tb+) (set-reg gpr rt (gpr-value (mftb-value))))
          ((= n +spr-tbu+) (set-reg gpr rt (gpr-value (ash (mftb-value) -32))))
          (t (raise :privileged)))))

;;; system call, traps elsewhere (alu.lisp)

;; lv2-syscall is defined by src/sys/ps3/lv2: syscall number in r11, arguments in
;; r3..r10, result in r3. A model with :oea raises :syscall instead, the
;; system call exception its own kernel takes (oea.lisp)
(defmacro sc-action ()
  (cond ((ppu-model-has :oea64) '(sc64-action))
        ((ppu-model-has :oea) '(raise :syscall))
        (t '(lv2-syscall cpu))))
(defppu sc ((17 6) "..... ..... .... lev:7 ... 1 .") (:asm "sc" lev) (:doc "System Call")
  (sc-action))

;; Primary opcode 1 is not a PowerPC instruction. The HLE writes it into the
;; thunks that stand for firmware functions (src/sys/ps3/lv2/abi.lisp): the low 26
;; bits number the function, and hle-trap, which src/sys/ps3/lv2 defines, runs it.
;; A model with :oea runs the console's own system: no thunks, the word is illegal.
(defmacro def-hletrap ()
  (unless (or (ppu-model-has :oea) (ppu-model-has :oea64))
    '(defppu hletrap ((1 6) "index:26") (:asm "hletrap" index) (:doc "HLE function trap (emulator)")
      (hle-trap cpu index))))
(def-hletrap)

;;; synchronization and cache hints: no architectural effect on one thread
;;; with coherent memory (dcbz, which zeroes a line, is in ldst.lisp)

;; What each barrier orders for the other threads ([PPCISA] Book II 1.7.1 and 3.3.3, core's order.lisp). sync's L (the
;; field RT's low two bits): 0 is sync, 2 ptesync, 1 lwsync, which leaves a store and a later load. eieio orders two sets of
;; accesses, each in itself: the stores to plain memory, which is what stands here, and every pair of accesses to caching
;; inhibited, guarded memory, a device's registers. Those the machine orders (the lle's under its lock); where an hle holds
;; them in plain memory (the RSX's PUT and GET) they get the order of the stores alone. isync lets no later instruction start before the branch in front of it is decided,
;; so that a load the branch hangs on comes before what follows: the acquire of a lock. One thread alone needs none, and
;; in a build whose guest threads never run at once they are no instruction (ORDER-ACCESSES)
(defmacro def-barrier (name pieces asm doc form)
  `(defppu ,name ,pieces (:asm ,asm) (:doc ,doc) ,@(when (build-has :threads-host) (list form))))
(def-barrier sync ((31 6) "..... ..... ....." (598 10) ".") "sync" "Synchronize"
  (case (ldb (byte 2 21) insn)
    (1 (order-accesses :ll :ls :ss))
    (t (order-accesses :ll :ls :ss :sl))))
(def-barrier eieio ((31 6) "..... ..... ....." (854 10) ".") "eieio" "Enforce In-order Execution of I/O"
  (order-accesses :ss))
(def-barrier isync ((19 6) "..... ..... ....." (150 10) ".") "isync" "Instruction Synchronize"
  (order-accesses :ll :ls))

;; icbi does nothing for a thread that has memory to itself. On a model with :oea64 the core's two threads may
;; run on two host threads (src/sys/ps3/hw), and the machine is told (slb.lisp, the hooks)
(defmacro def-synchronizer (name pieces asm doc form &optional flat)
  "FORM on a model with :oea64; FLAT, when given, on another whose fetches come from flat memory (no *PPC-BUS*)"
  `(defppu ,name ,pieces (:asm ,@asm) (:doc ,doc)
     ,@(cond ((ppu-model-has :oea64) (list form))
             ((and flat (not *ppc-bus*)) (list flat)))))

;; icbi in flat memory (the PS3's HLE and MLE). The interpreter keeps nothing of the code it fetched, so there is no
;; line to invalidate: the hook does nothing and answers 0. The recompiler (src/rec/ppc.lisp, loaded after this)
;; defines it again, to drop the blocks made of the line's old code: 1 when it has some, and the block that runs is
;; left after the icbi. A machine with its bus under the fetches watches the stores to its code itself.
(declaim (notinline code-line-gone))
(defun code-line-gone (ea)
  "the instruction cache line that holds the byte at EA was invalidated: its code may be other code now"
  (declare (type (unsigned-byte 64) ea) (ignorable ea))
  0)
;; the call's effect declared, so no translator takes icbi for an instruction that does nothing: CODE-LINE-GONE's
;; own body here is empty, and is another one where a recompiler runs. The stores before it are in memory by then.
(defcall ppu-icbi (cpu ppu) ((ea (unsigned-byte 64))) nil
  (:memory (:read (:mem) :write nil) :channels (:read nil :write (code-gone))
   :blocking (:stall nil :halt nil :yield t :slots (code-gone) :exit-mask (code-gone 1))
   :registers nil :flags nil :end-block nil
   :doc "icbi: the instruction cache line that holds EA is invalidated, the code there may be other code now")
  (setf (ppu-code-gone cpu) (code-line-gone ea)))

(defppu dcbt ((31 6) "..... ra:5 rb:5" (278 10) ".") (:asm "dcbt" ra rb) (:doc "Data Cache Block Touch"))
(defppu dcbtst ((31 6) "..... ra:5 rb:5" (246 10) ".") (:asm "dcbtst" ra rb)
  (:doc "Data Cache Block Touch for Store"))
(defppu dcbf ((31 6) "..... ra:5 rb:5" (86 10) ".") (:asm "dcbf" ra rb) (:doc "Data Cache Block Flush"))
(defppu dcbst ((31 6) "..... ra:5 rb:5" (54 10) ".") (:asm "dcbst" ra rb) (:doc "Data Cache Block Store"))
(def-synchronizer icbi ((31 6) "..... ra:5 rb:5" (982 10) ".") ("icbi" ra rb) "Instruction Cache Block Invalidate"
  (ppc-icbi cpu (ea (+ (reg0 gpr ra) (reg gpr rb))))
  (ppu-icbi cpu (ea (+ (reg0 gpr ra) (reg gpr rb)))))
(defppu dst ((31 6) "..... ..... ....." (342 10) ".") (:asm "dst") (:feature :vmx) (:doc "Data Stream Touch"))
(defppu dstst ((31 6) "..... ..... ....." (374 10) ".") (:asm "dstst") (:feature :vmx)
  (:doc "Data Stream Touch for Store"))
(defppu dss ((31 6) "..... ..... ....." (822 10) ".") (:asm "dss") (:feature :vmx) (:doc "Data Stream Stop"))

;;; ---- ABI relocation facts (src/core/reloc.lisp) ---------------------------

(defabi-relocs ppc64-elf
  :isa ppc
  :ref "[PPC64ELF] 4.5 (Relocation); [PPCISA] Book II 1.8"
  :elf (:machine 21 :abs64 38 :call-reloc 10 :call-addend 0
        :addr-reloc 252 :addr-addend 0 :addr-lo-reloc 250 :addr-lo-pcrel nil :pad-byte 0)
  :entries
  ((:name :b24 :role :jump :insns (b)
    :slices ((li (2 24))) :live-patch :atomic-word
    :ref "[PPC64ELF] R_PPC64_REL24; [PPCISA] Book I 2.4")
   (:name :bc14 :role :cond-branch :insns (bc)
    :slices ((bd (2 14))) :live-patch :atomic-word
    :ref "[PPC64ELF] R_PPC64_REL14; [PPCISA] Book I 2.4")
   (:name :pool-ha :role :pool-hi :insns (addis)
    :slices ((si (16 16))) :bias #x8000 :pc-delta -4 :reach (-2147483648 2147450879) :align 1 :live-patch nil
    :ref "[PPC64ELF] R_PPC64_REL16_HA")
   (:name :pool-lo :role :pool-lo :insns (addi)
    :slices ((si (0 16))) :pc-delta -8 :reach (-2147483648 2147450879) :align 1 :live-patch nil
    :ref "[PPC64ELF] R_PPC64_REL16_LO")))

(defabi-relocs ppc64-elfv2
  :isa ppc
  :ref "[PPC64ELFV2] 3.5 (Relocation); [PPCISA] Book II 1.8"
  :elf (:machine 21 :abs64 38 :call-reloc 10 :call-addend 0
        :addr-reloc 252 :addr-addend 0 :addr-lo-reloc 250 :addr-lo-pcrel nil :pad-byte 0)
  :entries
  ((:name :b24 :role :jump :insns (b)
    :slices ((li (2 24))) :live-patch :atomic-word
    :ref "[PPC64ELFV2] R_PPC64_REL24; [PPCISA] Book I 2.4")
   (:name :bc14 :role :cond-branch :insns (bc)
    :slices ((bd (2 14))) :live-patch :atomic-word
    :ref "[PPC64ELFV2] R_PPC64_REL14; [PPCISA] Book I 2.4")
   (:name :pool-ha :role :pool-hi :insns (addis)
    :slices ((si (16 16))) :bias #x8000 :pc-delta -4 :reach (-2147483648 2147450879) :align 1 :live-patch nil
    :ref "[PPC64ELFV2] R_PPC64_REL16_HA")
   (:name :pool-lo :role :pool-lo :insns (addi)
    :slices ((si (0 16))) :pc-delta -8 :reach (-2147483648 2147450879) :align 1 :live-patch nil
    :ref "[PPC64ELFV2] R_PPC64_REL16_LO")))
