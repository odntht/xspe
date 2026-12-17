;;;; mipsx86.lisp - the VR4300, the R5900, the R3000A, the Allegrex and the RSP on x86-64: their coverings, proved.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The pairs of five models of src/isa/mips with the x86-64 host (x86.lisp):
;;;; the VR4300 (an N64 build's), the R5900 (a PS2 build's), the R3000A (a PS1
;;;; build's), the Allegrex (a PSP build's) and the RSP (an N64 build's other
;;;; MIPS). For each
;;;; instruction with one GPR result, each conditional branch a block holds
;;;; and each load it runs from the machine's memory (guest-mips.lisp), the
;;;; guest side gives the value it writes, the generic matcher covers it
;;;; with the build's x86-64 tiles, priced by its cost model, and
;;;; PRINT-MIPS-REC (and -BRANCHES, -LOADS) of :x86 proves each plan equal
;;;; to what the instruction writes as symexec finds it (prove.lisp: SAT),
;;;; for every value of its registers and fields. The searches, proofs and
;;;; listings are the ones the IA-32 pair shares (guest-mips.lisp); this file
;;;; gives each model's terms on the host.
;;;;
;;;; The VR4300's terms. A guest GPR is 64 bits, as a host register is: (:reg
;;;; f) is a 64-bit leaf and a result is written whole, (wrap 64 v). A 32-bit
;;;; operation's (wrap 64 (sext 32 x)) is the cover's to find (a 32-bit form
;;;; and a sign extension), as every other form: this file states only the
;;;; guest's value. On IA-32 the same guest is two halves of 32 bits
;;;; (mipsi386.lisp).
;;;;
;;;;  - a conditional branch: its condition (b2i C) into nnpc, the 32-bit slot
;;;;    where a block keeps it (src/rec/mips.lisp);
;;;;  - a load from RDRAM: the address VA, 64 bits, which the block tests
;;;;    itself (a sign-extended 32-bit KSEG0 or KSEG1 address, aligned, in
;;;;    RDRAM), and the value V, the loaded bits as the register (:reg +LOADED-REG+).
;;;;
;;;; The R5900's terms are the VR4300's: its GPRs are 128 bits, a GPR's
;;;; low 64 bits a host register and its high 64 (the state's gprhi) a
;;;; register of a file, (:rf gprhi f), which the block reads from and
;;;; writes to the state. A multimedia instruction writes both halves
;;;; (guest-mips.lisp, MIPS-GUEST-WIDE): one write of the whole register of
;;;; the :join view gprq, (:rf gprq f) (guest.lisp, JOIN-VIEW-FOLD), its
;;;; operands gprq's registers too, covered by the vector tiles as the
;;;; PPU's (:rf vr n) are; else the low into the GPR, (wrap 64 LO), and the
;;;; high into gprhi's register, (wrap 64 HI). A store to the machine's memory
;;;; (guest-mips.lisp, MIPS-STORE-INFO): the address VA into (:keep 0), as
;;;; a load's, and the value whose low bits it writes into (:keep 1). SQ's
;;;; value is the register's low 64 bits, and the block reads the high 64
;;;; from the state; LQ's value is the read's low 64 bits, and the block
;;;; writes the high 64 to the state.
;;;;
;;;; The R3000A's terms. A guest GPR is 32 bits [R3000]; a host register of
;;;; 64 holds it in its low half, and its high half is not the guest's: the
;;;; state's slot keeps the value zero-extended, and the recompiler loads and
;;;; stores the low word only (src/rec/mipsx86m.lisp's :gpr-bits 32), so an
;;;; alias may hold anything above. So the guest's read of register f is, in
;;;; the host's terms, (wrap 32 (:reg f)) of a 64-bit leaf (R3000A-X86-VIEW,
;;;; the proofs' view too), and a plan reads its operands as 32-bit values:
;;;; an unsigned compare of 64 bits over them is refuted, a CMP r32 proved. A
;;;; result is the guest's 32-bit value, (wrap 64 (wrap 32 v)), as every
;;;; 32-bit form writes it.
;;;;
;;;;  - a conditional branch: (b2i C) into nnpc, as the VR4300's;
;;;;  - a load: the address VA, 32 bits (the block tests it: RAM, aligned),
;;;;    and the value V in flight, into the slot mips-ldv as the R3000A's load
;;;;    writes it (its load delay: the block lands it after the next
;;;;    instruction, src/rec/mips.lisp), all 64 bits of the slot: V
;;;;    zero-extended.
;;;;
;;;; The Allegrex's terms are the R3000A's: its registers are 32 bits too
;;;; (:xlen 32, zero-extended in the state), but it has no load delay, so a
;;;; load's value goes to its register as an ALU result does.
;;;;
;;;; The RSP's terms (the N64's other MIPS, model rsp: src/isa/mips/rsp.lisp)
;;;; are the R3000A's, its registers 32 bits too, but for its loads and
;;;; stores: they reach DMEM, a window of guest memory whose offset wraps at
;;;; 4 KiB (guest-mips.lisp, "Windows"): the offset A, 12 bits, which the
;;;; block tests and reads at, and a store's register (:keep 1), both
;;;; zero-extended as a result is.
;;;;
;;;; A trap condition (ADD's overflow) is part of a plan, tested before it;
;;;; the recompiler leaves such an instruction to the interpreter (no plan
;;;; tests one yet), as on IA-32.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; a model with 64-bit registers (the VR4300, the R5900) in the terms above
  (defun mips-x86-64-value (insn dest e) (list (cons (list :gpr dest) (mips-normal `(wrap 64 ,e) insn 64))))
  (defun mips-x86-64-cond (insn c) (mips-normal `(b2i ,c) insn 64))
  (defun mips-x86-64-address (insn va base)
    (declare (ignore base))
    (list (cons '(:keep 0) (mips-normal `(wrap 64 ,va) insn 64))))

  ;; In kernel mode (Status, its guard), KSEG0 and KSEG1 are unmapped, the low 512 MiB of physical
  ;; addresses [VR4300, 5.2.4]; and a jump's 64-bit target is its 32-bit pc slot where it is a sign-extended
  ;; 32-bit address (vrdefs.lisp, VR4300-PC-TARGET). Elsewhere each call is the interpreter's.
  (define-guest-address-map isa.mips::vr4300 isa.mips:vr4300-translate :address 1 :size 3
    :ranges ((#xFFFFFFFF80000000 #xFFFFFFFFBFFFFFFF (logand va #x1FFFFFFF)))
    :when (let ((status (aref (isa.mips::mips-cop0 cpu) 12)))
            (or (/= (logand status 6) 0) (= (logand status #x18) 0))))
  (define-guest-address-map isa.mips::vr4300 isa.mips::vr4300-pc-target :address 1
    :ranges ((0 #x7FFFFFFF (wrap 32 va)) (#xFFFFFFFF80000000 #xFFFFFFFFFFFFFFFF (wrap 32 va))))

  (define-mips-rec-host :x86 :vr4300
    :title (lambda () "x86-64")
    :bits 64
    :value #'mips-x86-64-value
    :cond #'mips-x86-64-cond
    :address #'mips-x86-64-address)

  (define-mips-rec-host :x86 :r5900
    :title (lambda () "x86-64")
    :bits 64
    :value #'mips-x86-64-value
    :cond #'mips-x86-64-cond
    :address #'mips-x86-64-address
    :stored (lambda (insn x) (list (cons '(:keep 1) (mips-normal `(wrap 64 ,x) insn 64))))
    :wide (lambda (insn dest lo file hi whole)
            (if whole
                (list (cons (car whole)
                            (mips-normal (join-view-fold `(wrap 128 ,(cdr whole)) (insn-isa insn)) insn 64)))
                (list (cons (list :gpr dest) (mips-normal `(wrap 64 ,lo) insn 64))
                      (cons (list :rf file dest) (mips-normal `(wrap 64 ,hi) insn 64))))))

  (defun r3000a-x86-view (insn)
    "((guest (:reg f)) . (wrap 32 (:reg f))) for each register field of
     INSN: an R3000A register in a host register's low half (header)"
    (loop for f in (insn-fields insn)
          collect (cons (list :reg (first f)) `(wrap 32 (:reg ,(first f))))))

  (defun r3000a-x86-value (insn e)
    "E, a 32-bit value of R3000A instruction INSN, as the 64 bits a host
     register gets: its registers through the view, the value zero-extended"
    (mips-normal `(wrap 64 (wrap 32 ,(sublis (r3000a-x86-view insn) e :test #'equal))) insn 64))

  ;; a model with 32-bit registers (the R3000A, the Allegrex, the RSP) in the terms above
  (defun mips-x86-32-value (insn dest e) (list (cons (list :gpr dest) (r3000a-x86-value insn e))))
  (defun mips-x86-32-cond (insn c) (mips-normal `(b2i ,(sublis (r3000a-x86-view insn) c :test #'equal)) insn 64))
  (defun mips-x86-32-address (insn va base)
    (declare (ignore base))
    (list (cons '(:keep 0) (r3000a-x86-value insn va))))
  (defun mips-x86-32-view (insn loaded) (declare (ignore loaded)) (r3000a-x86-view insn))

  (define-mips-rec-host :x86 :r3000a
    :title (lambda () "x86-64")
    :note "a register in a host register's low half"
    :bits 64
    :value #'mips-x86-32-value
    :inflight (lambda (insn e) (list (cons (list :slot 'ldv 64) (r3000a-x86-value insn e))))
    :cond #'mips-x86-32-cond
    :address #'mips-x86-32-address
    :view #'mips-x86-32-view)

  (define-mips-rec-host :x86 :allegrex
    :title (lambda () "x86-64")
    :note "a register in a host register's low half"
    :bits 64
    :value #'mips-x86-32-value
    :cond #'mips-x86-32-cond
    :address #'mips-x86-32-address
    :view #'mips-x86-32-view)

  (export '(rsp-x86-tilings verify-rsp-x86 prove-rsp-variant prove-rsp-x86
            print-rsp-x86 print-rsp-x86-proofs rspx86-plans rspx86-refusals))

  (define-mips-rec-host :x86 :rsp
    :title (lambda () "x86-64")
    :note "a register in a host register's low half"
    :bits 64
    :value #'mips-x86-32-value
    :cond #'mips-x86-32-cond
    :address #'mips-x86-32-address
    :stored (lambda (insn x) (list (cons '(:keep 1) (r3000a-x86-value insn x))))
    :view #'mips-x86-32-view)

  (defvar *rsp-x86-tilings* nil
    "precomputed RSP -> x86-64 auto plans when generated at build time")

  (defun rsp-x86-tilings ()
    "the RSP -> x86-64 auto plans (RSPX86-PLANS)"
    (or *rsp-x86-tilings* (setq *rsp-x86-tilings* (rspx86-plans))))

  (defun rsp-x86-tilings-of (&optional names)
    "the RSP -> x86-64 auto plans for NAMES, or all plans when NAMES is nil"
    (let ((all (rsp-x86-tilings)))
      (if names
          (remove-if-not (lambda (p) (member (first p) names)) all)
          all)))

  (defun verify-rsp-x86 (name variant samples)
    (verify-guest-variant 'isa.mips::rsp (isel-host :x86) name variant samples))

  (defun prove-rsp-variant (name variant)
    (prove-guest-variant 'isa.mips::rsp (isel-host :x86) name variant))

  (defun prove-rsp-x86 (&optional (tilings (rsp-x86-tilings)))
    (prove-guest-tilings 'isa.mips::rsp (isel-host :x86) tilings))

  (defun print-rsp-x86 (&optional (samples 0) names)
    (print-guest-tilings 'isa.mips::rsp (isel-host :x86)
                         (rsp-x86-tilings-of names) :samples samples))

  (defun print-rsp-x86-proofs (&optional names)
    (print-guest-proofs "rsp -> x86-64" 'isa.mips::rsp (isel-host :x86)
                        (rsp-x86-tilings-of names))))

;; Auto plans for every RSP instruction (scalar + VU) onto x86-64, verified and proved per op
(define-auto-pair "rspx86" :guest isa.mips::rsp :host :x86 :var *rspx86-auto*)
