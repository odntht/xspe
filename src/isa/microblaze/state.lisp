;;;; state.lisp - MicroBlaze architected state, MSR/SPRs, IMM prefix and helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [MBREF] chapters 2-5: 32 32-bit GPRs (r0 hardwired 0), Machine Status
;;;; Register MSR (BE[0], IE[1], C[2], BIP[3], FSL[4], ICE[5], DZ[6], DCE[7],
;;;; EE[8], EIP[9], PVR[10], UM[11], UMS[12], VM[13], VMS[14], CC[31]=C),
;;;; EAR/ESR/FSR/BTR/EDR/PVR SPRs, 16-bit IMM prefix latch, LL/SC reservation
;;;; (lwx/swx), 16 FSL stream channels (get/put), and optional delay-slot branches.

(in-package :isa.microblaze)

(defisa microblaze :width 32 :endian :big :state microblaze
  :doc "Xilinx/AMD MicroBlaze 32-bit RISC soft processor")

(defstruct (microblaze (:conc-name mb-))
  (r (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (msr 0 :type (unsigned-byte 32))          ; Machine Status Register (C at bit 2 and bit 31)
  (ear 0 :type (unsigned-byte 32))          ; Exception Address Register (SPR #x0003)
  (esr 0 :type (unsigned-byte 32))          ; Exception Status Register (SPR #x0005)
  (fsr 0 :type (unsigned-byte 32))          ; Floating-Point Status Register (SPR #x0007)
  (btr 0 :type (unsigned-byte 32))          ; Branch Target Register (SPR #x000B)
  (edr 0 :type (unsigned-byte 32))          ; Exception Data Register (SPR #x000D)
  (imm-valid 0 :type (unsigned-byte 8))     ; 1 when previous instruction was IMM
  (imm-val 0 :type (unsigned-byte 32))      ; upper 16 bits latched by IMM (imm << 16)
  (imm-set 0 :type (unsigned-byte 8))       ; 1 if current instruction was IMM (keep latch)
  (lr-valid 0 :type (unsigned-byte 8))      ; atomic reservation valid (lwx/swx)
  (lr-addr 0 :type (unsigned-byte 32))      ; atomic reserved word address
  (fsl (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (spr (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (pc 0 :type (unsigned-byte 32))
  (npc 0 :type (unsigned-byte 32))
  (nnpc 0 :type (unsigned-byte 32))
  (jmp 0 :type (unsigned-byte 8))
  (exc 0 :type (unsigned-byte 8)))

(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)
(defconstant +exc-divzero+ 2)
(defconstant +exc-fpu+ 3)
(defconstant +exc-brk+ 4)

(defexceptions microblaze :place (mb-exc cpu)
  :kinds ((:illegal +exc-illegal+) (:divzero +exc-divzero+)
          (:fpu +exc-fpu+) (:brk +exc-brk+)))

(defregs microblaze
  (gpr :count 32 :width 32 :zero 0 :role :gpr :slot mb-r)
  (msr :width 32 :role :flags :codes (c dz cc) :slot mb-msr
       :fields ((be 0) (ie 1) (c 2) (bip 3) (fsl 4) (ice 5) (dz 6) (dce 7)
                (ee 8) (eip 9) (pvr 10) (um 11) (ums 12) (vm 13) (vms 14) (cc 31)))
  (ear :width 32 :slot mb-ear)
  (esr :width 32 :slot mb-esr)
  (fsr :width 32 :slot mb-fsr)
  (btr :width 32 :slot mb-btr)
  (edr :width 32 :slot mb-edr))

;; MicroBlaze has both delay-slot branches (branch-to) and non-delay branches (branch-now)
(defcontrol microblaze :pc (mb-pc cpu) :npc (mb-npc cpu) :nnpc (mb-nnpc cpu)
  :taken (mb-jmp cpu) :delay 1 :addr-width 32 :insn-bytes 4 :rel-base :pc
  :carried ((mb-jmp cpu) (mb-imm-valid cpu)))

(defmem microblaze :order :be :addr-width 32)

;;; ---- endianness-aware memory accessors (mbeb vs mbel, plus reverse ops) ---

(defun mb-load (n addr)
  "Load N-bit value in the active MicroBlaze model's native byte order."
  (declare (type (unsigned-byte 8) n) (type (unsigned-byte 32) addr))
  (with-isa (microblaze)
    (feature-case
      (:little-endian
       (case n
         (8 (mem-read 8 addr :le))
         (16 (mem-read 16 addr :le))
         (t (mem-read 32 addr :le))))
      (t
       (case n
         (8 (mem-read 8 addr :be))
         (16 (mem-read 16 addr :be))
         (t (mem-read 32 addr :be)))))))

(defun mb-load-rev (n addr)
  "Load N-bit value in the reversed byte order (lbur/lhur/lwr)."
  (declare (type (unsigned-byte 8) n) (type (unsigned-byte 32) addr))
  (with-isa (microblaze)
    (feature-case
      (:little-endian
       (case n
         (8 (mem-read 8 addr :be))
         (16 (mem-read 16 addr :be))
         (t (mem-read 32 addr :be))))
      (t
       (case n
         (8 (mem-read 8 addr :le))
         (16 (mem-read 16 addr :le))
         (t (mem-read 32 addr :le)))))))

(defun mb-store (n addr val)
  "Store N-bit VAL in the active MicroBlaze model's native byte order."
  (declare (type (unsigned-byte 8) n) (type (unsigned-byte 32) addr val))
  (with-isa (microblaze)
    (feature-case
      (:little-endian
       (case n
         (8 (mem-write 8 addr (wrap 8 val) :le))
         (16 (mem-write 16 addr (wrap 16 val) :le))
         (t (mem-write 32 addr (wrap 32 val) :le))))
      (t
       (case n
         (8 (mem-write 8 addr (wrap 8 val) :be))
         (16 (mem-write 16 addr (wrap 16 val) :be))
         (t (mem-write 32 addr (wrap 32 val) :be))))))
  nil)

(defun mb-store-rev (n addr val)
  "Store N-bit VAL in the reversed byte order (sbr/shr/swr)."
  (declare (type (unsigned-byte 8) n) (type (unsigned-byte 32) addr val))
  (with-isa (microblaze)
    (feature-case
      (:little-endian
       (case n
         (8 (mem-write 8 addr (wrap 8 val) :be))
         (16 (mem-write 16 addr (wrap 16 val) :be))
         (t (mem-write 32 addr (wrap 32 val) :be))))
      (t
       (case n
         (8 (mem-write 8 addr (wrap 8 val) :le))
         (16 (mem-write 16 addr (wrap 16 val) :le))
         (t (mem-write 32 addr (wrap 32 val) :le))))))
  nil)

;;; ---- IMM prefix, MSR Carry mirror and SPR helpers -------------------------

(defun mb-typeb-imm (cpu imm16)
  "Combine latched IMM upper 16 bits with IMM16 when imm-valid=1, else sign-extend IMM16."
  (declare (type microblaze cpu) (type (unsigned-byte 16) imm16))
  (if (/= (mb-imm-valid cpu) 0)
      (logior (mb-imm-val cpu) imm16)
      (wrap 32 (sext 16 imm16))))

(defmacro mb-set-carry (cval)
  "Update both MSR.C (bit 2) and its mirror MSR.CC (bit 31)."
  `(let ((cv (logand ,cval 1)))
     (set-reg-fields msr c cv cc cv)))

(defun mb-spr-read (cpu idx)
  "Read MicroBlaze special-purpose register IDX ([MBREF] MFS)."
  (declare (type microblaze cpu) (type (unsigned-byte 16) idx))
  (case idx
    (#x0000 (mb-pc cpu))
    (#x0001 (mb-msr cpu))
    (#x0003 (mb-ear cpu))
    (#x0005 (mb-esr cpu))
    (#x0007 (mb-fsr cpu))
    (#x000B (mb-btr cpu))
    (#x000D (mb-edr cpu))
    (t (aref (mb-spr cpu) (logand idx #x3F)))))

(defun mb-spr-write (cpu idx val)
  "Write MicroBlaze special-purpose register IDX ([MBREF] MTS)."
  (declare (type microblaze cpu) (type (unsigned-byte 16) idx) (type (unsigned-byte 32) val))
  (let ((v (wrap 32 val)))
    (case idx
      (#x0001
       (let ((cbit (bit-at v 2)))
         (setf (mb-msr cpu) (dpb cbit (byte 1 31) v))))
      (#x0003 (setf (mb-ear cpu) v))
      (#x0005 (setf (mb-esr cpu) v))
      (#x0007 (setf (mb-fsr cpu) (logand v #x1F)))
      (#x000B (setf (mb-btr cpu) v))
      (#x000D (setf (mb-edr cpu) v))
      (t (setf (aref (mb-spr cpu) (logand idx #x3F)) v))))
  nil)

(defun mb-fp-accrue (cpu cflags)
  "Accrue core float flags (NV=1 DZ=2 OF=4 UF=8) into FSR ([MBREF] FSR)."
  (declare (type microblaze cpu) (type (unsigned-byte 8) cflags))
  (let ((bits (logior (if (/= (logand cflags 1) 0) #x10 0)  ; IO (bit 4)
                      (if (/= (logand cflags 2) 0) #x08 0)  ; DZ (bit 3)
                      (if (/= (logand cflags 4) 0) #x04 0)  ; OF (bit 2)
                      (if (/= (logand cflags 8) 0) #x02 0)))) ; UF (bit 1)
    (setf (mb-fsr cpu) (logior (mb-fsr cpu) bits)))
  nil)
