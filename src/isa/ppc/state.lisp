;;;; state.lisp - the PPU's architected state (the contract other areas use).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The HLE (src/sys/ps3/lv2) reads arguments from and writes results to this
;;;; struct, so these slot names are fixed. Slots may be added, not renamed.
;;;; Register files are indexed by register number; FPRs hold IEEE double
;;;; bits; VRs are v128 with big-endian lanes (src/core/vec.lisp). A model
;;;; with the feature :oea (the 750 family) has the slots of its operating
;;;; environment after these (OEA-SLOTS, oea.lisp), and one with
;;;; :paired-singles each FPR's second half (PS-SLOTS, ps.lisp); the others
;;;; have none.

(in-package :isa.ppc)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ppu-model-has (&rest features)
    "does the build's PowerPC model have FEATURES? (a constant at transpile time)"
    (model-has-all (isa-model 'ppu) features))
  ;; a model with :oea's own (oea.lisp): MSR, the SPRs by number, the
  ;; segment registers, the time base's offset and the decrementer's start
  (defun oea-slots ()
    '((msr 0 :type (unsigned-byte 32))
      (spr (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0)
       :type (simple-array (unsigned-byte 32) (1024)))
      (sr (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
       :type (simple-array (unsigned-byte 32) (16)))
      (tbo 0 :type (unsigned-byte 64))
      (dec-tb 0 :type (unsigned-byte 64))))
  ;; a model with :oea64's own (oea64.lisp, slb.lisp): the 64-bit MSR, the SPRs by number as
  ;; 64-bit values, the 64-entry SLB (the ESID word and the VSID word of each entry), the time base's
  ;; offset, the decrementer's and the hypervisor decrementer's start points, and the SRR1 cause bits
  ;; of the last instruction fetch fault (an ISI's, which the translation sets before the exception)
  (defun oea64-slots ()
    '((msr 0 :type (unsigned-byte 64))
      (spr (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0)
       :type (simple-array (unsigned-byte 64) (1024)))
      (slb-e (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0)
       :type (simple-array (unsigned-byte 64) (64)))
      (slb-v (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0)
       :type (simple-array (unsigned-byte 64) (64)))
      (tlb-ea (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0)
       :type (simple-array (unsigned-byte 64) (256)))
      (tlb-pa (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0)
       :type (simple-array (unsigned-byte 64) (256)))
      (tbo 0 :type (unsigned-byte 64))
      (dec-tb 0 :type (unsigned-byte 64))
      (hdec-tb 0 :type (unsigned-byte 64))
      (dec-due 1 :type (unsigned-byte 64))
      (hdec-due 1 :type (unsigned-byte 64))
      (link-ctx 0 :type (unsigned-byte 64))
      (mmu-gen 0 :type (unsigned-byte 64))
      (kern-gen 0 :type (unsigned-byte 64))
      (fault-srr1 0 :type (unsigned-byte 64))))
  ;; a model with :paired-singles' own (ps.lisp): each FPR's second half, ps1, as
  ;; double bits (the FPR itself is ps0)
  (defun ps-slots ()
    '((ps1 (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
       :type (simple-array (unsigned-byte 64) (32))))))

(defmacro define-ppu-state (&rest slots)
  `(defstruct (ppu (:conc-name ppu-))
     ,@slots
     ,@(when (ppu-model-has :oea) (oea-slots))
     ,@(when (ppu-model-has :oea64) (oea64-slots))
     ,@(when (ppu-model-has :paired-singles) (ps-slots))))

(define-ppu-state
  (gpr (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (fpr (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (vr (make-array 32 :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (32)))
  (cr 0 :type (unsigned-byte 32))       ; 8 fields of 4 bits, CR0 most significant
  (lr 0 :type (unsigned-byte 64))
  (ctr 0 :type (unsigned-byte 64))
  (xer 0 :type (unsigned-byte 64))      ; SO OV CA and the byte count, PowerPC layout
  (fpscr 0 :type (unsigned-byte 32))
  (vscr 0 :type (unsigned-byte 32))
  (pc 0 :type (unsigned-byte 64))       ; address of the instruction being executed
  (npc 0 :type (unsigned-byte 64))      ; address of the next instruction
  (reserve-addr 0 :type (unsigned-byte 64))   ; lwarx/ldarx reservation
  (reserve-valid 0 :type (unsigned-byte 1))
  ;; added by src/isa/ppc (not part of the HLE contract above)
  (reserve-data 0 :type (unsigned-byte 64))   ; value loaded by lwarx/ldarx
  (reserve-monitor 0 :type (unsigned-byte 64)) ; reserved line plus one, zero after a conflicting store
  (vrsave 0 :type (unsigned-byte 32))
  (exc 0 :type (unsigned-byte 8))       ; pending exception, see util.lisp
  (fpx 0 :type (unsigned-byte 8))       ; scratch: flags of the last FP operation (fpu.lisp)
  (tb-mode 0 :type (unsigned-byte 8))   ; 1 when invariant host TSC timebase scaling is active
  (tb-scale 0 :type (unsigned-byte 64)) ; floor(timebase_hz * 2^64 / host_tsc_hz)
  (tb-offset 0 :type (unsigned-byte 64)) ; guest TB offset synced to host monotonic clock
  (code-gone 0 :type (unsigned-byte 32)) ; 1 after an icbi whose line's old code a recompiled block still holds
  ;; the recompiler's spill area (rec/vec.lisp): what an instruction's plans hold past the scratch
  ;; registers, dead at the instruction's end; the interpreter never reads it
  (rec-spill (make-array 128 :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (128))))

;; The registers as docs/norm.md declares them: the struct's slots, the CR's
;; fields (CR0 the most significant nibble; CRB the 32 bits in the manual's
;; MSB-0 numbering) and XER's and VSCR's, LSB-0
(defmacro define-ppu-regs (&rest regs)
  `(defregs ppu
     ,@regs
     ,@(when (ppu-model-has :oea64)
         '((msr :width 64 :fields ((sf 63) (hv 60) (vec 25) (ee 15) (pr 14) (fp 13) (ir 5) (dr 4)))))))

(define-ppu-regs
  (gpr :count 32 :width 64 :role :gpr)
  (fpr :count 32 :width 64)
  (vr :count 32 :width 128)
  (cr :width 32 :fields ((crf 28 4 :count 8 :stride -4) (crb 31 1 :count 32 :stride -1)
                         (lt 31) (gt 30) (eq 29) (so 28)))
  (xer :width 64 :fields ((so 31) (ov 30) (ca 29) (count 0 7)))
  (lr :width 64)
  (ctr :width 64)
  (fpscr :width 32)
  (vscr :width 32 :fields ((sat 0) (nj 16)))
  (vrsave :width 32)
  (fpx :width 8 :scratch t)
  (tb-mode :width 8)
  (tb-scale :width 64)
  (tb-offset :width 64))

;; The PPU's sc instruction calls (lv2-syscall cpu), which src/sys/ps3/lv2 defines:
;; it reads the syscall number from r11 and arguments from r3..r10, and
;; writes the result to r3. Opcode 1 (an HLE thunk, see branch.lisp) calls
;; (hle-trap cpu index), which src/sys/ps3/lv2 defines too.
