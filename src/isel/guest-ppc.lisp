;;;; guest-ppc.lisp - the PowerPC as a guest: what its pairs (ppcx86*.lisp, ppci386.lisp) share.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(ppu-writes *ppu-addr-slots*))

  (defparameter *ppu-extra-readers*
    (mapcar (lambda (n) (find-symbol n :isa.ppc))
            '("PPU-RESERVE-ADDR" "PPU-RESERVE-VALID" "PPU-RESERVE-DATA"))
    "reservation struct slots outside DEFREGS that PPU bodies read")

  (defun ppu-readers ()
    (guest-readers 'isa.ppc::ppu :extra *ppu-extra-readers*))

  (defun ppu-writes (insn &optional (assume (guest-assumptions insn)))
    "what INSN writes (GUEST-WRITES) under ASSUME, the PPU's state readers pure"
    (let ((*pure-fns* (ppu-readers)))
      (guest-writes insn assume)))

  ;; the PPU's state and seeds every pair onto a host plans with (ppcx86.lisp's and ppca64.lisp's)

  (defparameter *ppu-slots*
    (guest-slots 'isa.ppc::ppu :exclude '(fpscr))
    "the PPU state slots plans read and write, derived from DEFREGS and DEFCONTROL: all but FPSCR, whose
     flags every float operation writes. VSCR is one, which mfvscr and mtvscr read and write whole, and
     its NJ is also a seed, so the floats that read it only there are planned under NJ = 1")

  (defparameter *ppu-files* '(fpr vr)
    "the PPU register files plans read and write: the FPRs (named (:fpr n), as the recompiler knows them) and
     the vector registers ((:rf vr n), 128 bits)")

  (defparameter *ppu-seeds* '((fpscr 0 2 0) (vscr 16 1 1))
    "the fields of FPSCR, which the pair leaves out, and of VSCR, which it holds, that a plan may take as a
     seed (front.lisp), checked when the instruction runs: FPSCR[RN] (bits 0-1: 0 round to nearest, FPSCR's
     reset value, and the mode games run in) and VSCR[NJ] (bit 16: 1, denormals flushed, as lv2 starts every
     thread: src/sys/ps3/lv2/thread.lisp)")

  (defparameter *ppu-addr-slots* '("NPC")
    "the PPU 64-bit control slot whose high word is 0 on 32-bit PS3/HLE pairs (ppci386): only NPC is
     32-bit on Cell/PS3; LR and CTR are 64-bit 2x32 limbs like GPRs")

  (defun ppu-uwidth-leaf (x)
    (funcall (guest-uwidth-leaf-for 'isa.ppc::ppu :slots *ppu-slots*) x))

  (defun ppu-guards (insn &optional (base (guest-assumptions insn)))
    "GUEST-GUARDS of INSN's PPU-WRITES under BASE"
    (guest-guards insn #'ppu-writes base))

  (defun ppu-field-widths (insn)
    (guest-field-widths 'isa.ppc::ppu insn)))
