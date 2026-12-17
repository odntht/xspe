;;;; mipsx86.lisp - the VR4300 and the RSP on x86-64: their coverings, proved; the R5900, Allegrex, and R3000A auto pairs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The pairs of five models of src/isa/mips with the x86-64 host (x86.lisp):
;;;; the VR4300 (an N64 build's) and the RSP (an N64 build's other MIPS); the
;;;; R5900 (a PS2 build's, "r5900x86"), the Allegrex (a PSP build's,
;;;; "allegrexx86"), and the R3000A (a PS1 build's, "r3000ax86") are auto pairs
;;;; (below). For each hand-paired model's instructions with one GPR result,
;;;; conditional branches and loads from the machine's memory
;;;; (guest-mips.lisp), the guest side gives the value it writes, the generic
;;;; matcher covers it with the build's x86-64 tiles, priced by its cost model,
;;;; and PRINT-MIPS-REC (and -BRANCHES, -LOADS) of :x86 proves each plan equal
;;;; to what the instruction writes as symexec finds it (prove.lisp: SAT),
;;;; for every value of its registers and fields. The searches, proofs and
;;;; listings are the ones the IA-32 pair shares (guest-mips.lisp); this file
;;;; gives each hand-paired model's terms on the host and declares the retired
;;;; auto pairs.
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
;;;; The R5900's pair is the auto pair "r5900x86" (DEFINE-AUTO-PAIR below,
;;;; autopair.lisp): every instruction is searched, sampled and proved against
;;;; the description. Its GPRs are 128 bits, a GPR's low 64 bits a host
;;;; register and its high 64 (the state's gprhi) a register of a file, (:rf
;;;; gprhi f); multimedia instructions fold into the :join view gprq, (:rf
;;;; gprq f) (guest.lisp, JOIN-VIEW-FOLD), covered by vector tiles. Bus loads
;;;; and stores through the machine's memory (guest-mips.lisp, MIPS-STORE-INFO)
;;;; continue through the generic host terms (MIPS-REC-DEFAULT-HOST).
;;;;
;;;; The R3000A (a PS1 build's, model r3000a: src/isa/mips/model/r3000a.lisp)
;;;; is the auto pair "r3000ax86" (DEFINE-AUTO-PAIR, autopair.lisp): no
;;;; terms of its own here. Its registers are 32 bits in a 64-bit host
;;;; register's low half, zero-extended in the state (src/rec/mipsx86m.lisp's
;;;; :gpr-bits 32), and its delayed loads fold into (:gpr-delayed rt).
;;;;
;;;; The Allegrex (the PSP's CPU, model allegrex: src/isa/mips/allegrex.lisp)
;;;; is the auto pair "allegrexx86" (DEFINE-AUTO-PAIR, autopair.lisp): no terms
;;;; of its own here. Its registers are 32 bits, as the R3000A's, with no
;;;; load delay; its fast-path RAM loads use the generic host terms
;;;; (MIPS-REC-DEFAULT-HOST in guest-mips.lisp) and psp.lisp's RAM map.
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

  (defun mips-x86-32-reg-view (insn)
    "((guest (:reg f)) . (wrap 32 (:reg f))) for each register field of
     INSN: a 32-bit MIPS register in a host register's low half (header)"
    (loop for f in (insn-fields insn)
          collect (cons (list :reg (first f)) `(wrap 32 (:reg ,(first f))))))

  (defun mips-x86-32-norm (insn e)
    "E, a 32-bit value of instruction INSN, as the 64 bits a host register
     gets: its registers through the view, the value zero-extended"
    (mips-normal `(wrap 64 (wrap 32 ,(sublis (mips-x86-32-reg-view insn) e :test #'equal))) insn 64))

  ;; a model with 32-bit registers (the RSP) in the terms above
  (defun mips-x86-32-value (insn dest e) (list (cons (list :gpr dest) (mips-x86-32-norm insn e))))
  (defun mips-x86-32-cond (insn c) (mips-normal `(b2i ,(sublis (mips-x86-32-reg-view insn) c :test #'equal)) insn 64))
  (defun mips-x86-32-address (insn va base)
    (declare (ignore base))
    (list (cons '(:keep 0) (mips-x86-32-norm insn va))))
  (defun mips-x86-32-view (insn loaded) (declare (ignore loaded)) (mips-x86-32-reg-view insn))

  (define-mips-rec-host :x86 :rsp
    :title (lambda () "x86-64")
    :note "a register in a host register's low half"
    :bits 64
    :value #'mips-x86-32-value
    :cond #'mips-x86-32-cond
    :address #'mips-x86-32-address
    :stored (lambda (insn x) (list (cons '(:keep 1) (mips-x86-32-norm insn x))))
    :view #'mips-x86-32-view))

(define-auto-pair "r5900x86" :guest isa.mips::r5900 :host :x86 :var *r5900x86-auto*)
(define-auto-pair "allegrexx86" :guest isa.mips::allegrex :host :x86 :var *allegrexx86-auto*)
(define-auto-pair "r3000ax86" :guest isa.mips::r3000a :host :x86 :var *r3000ax86-auto*)
