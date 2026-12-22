;;;; state.lisp - the CLIPPER state: the two integer register files, the FP registers, PSW, SSW, PC.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [DS100] p.10 to p.12 (the C300 is the same, [DS300] p.10 to p.12):
;;;;
;;;;   r      the 16 integer registers of the current mode, 32 bits each
;;;;   ralt   the 16 registers of the other mode: the user registers in the
;;;;          supervisor mode, and the supervisor registers in the user mode.
;;;;          A change of SSW's U bit exchanges R and RALT (CLIPPER-SET-MODE)
;;;;   f      the 8 FP registers, 64 bits each. A single value in an FP
;;;;          register "ha[s] zeros in the 29 least significant fraction bits
;;;;          and in the three most significant exponent bits" ([DS100]
;;;;          p.11): its sign at 63, its 8-bit exponent at 59-52, its 23-bit
;;;;          fraction at 51-29 (S->REG and REG->S)
;;;;   psw    N 0, Z 1, V 2, C 3, FX 4, FU 5, FD 6, FV 7, FI 8, EFX 9 .. EFI 13,
;;;;          EFT 14, FR 16-15, T 23, CTS 27-24, MTS 31-28 ([DS100] p.10
;;;;          figure 9). Bits 22-17 are 0 on the C100. On the C300 bit 22 is BIG,
;;;;          read only, from a pin; here 0 (little-endian, see the README)
;;;;   ssw    IN 3-0, IL 7-4, EI 8, ID 16-9 (C300, hardwired), FRD 22, TP 23,
;;;;          ECM 24, M 26, KU 27, UU 28, K 29, U 30, P 31 ([DS100] p.12 figure 10)
;;;;   pc     the address of the current instruction ([DS100] p.10)
;;;;   npc    the address of the next one (core's control)
;;;;
;;;; Memory is core's flat byte space, little-endian ([DS100] p.8 rules 1 to
;;;; 4). The C100 has no alignment trap. The CAMMUs (translation, the
;;;; caches, protection) are a part of a machine and are not described here.

(in-package :isa.clipper)

(defstruct (clipper (:conc-name clipper-))
  (r (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (ralt (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (f (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (8)))
  (psw 0 :type (unsigned-byte 32))
  (ssw 0 :type (unsigned-byte 32))
  (pc 0 :type (unsigned-byte 32))
  (npc 0 :type (unsigned-byte 32))
  (exc 0 :type (unsigned-byte 8))
  (code 0 :type (unsigned-byte 32))
  (steps 0 :type (unsigned-byte 64)))

;; The decoded word is the 4 parcels of the longest instruction: the first
;; parcel (at PC) in bits 63-48, the fourth in bits 15-0 ([DS100] p.16, 17
;; figure 12). A shorter instruction leaves the low parcels undecoded.
(defisa clipper :width 64 :endian :big :state clipper
  :doc "CLIPPER C100/C300: up to four 16-bit parcels, the first in the high bits")

(defmem clipper :order :le :addr-width 32)

;;; pending exceptions (clipper-exc); CODE holds the supervisor call's number
(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)     ; vector 0x300 ([DS100] p.32 table 7)
(defconstant +exc-privileged+ 2)  ; 0x308
(defconstant +exc-divide+ 3)      ; 0x208: integer divide by zero
(defconstant +exc-float+ 4)       ; 0x180 to 0x1C0: an enabled FP trap
(defconstant +exc-svc+ 5)         ; 0x400 + 8n: CALLS n
(defconstant +exc-wait+ 6)        ; WAIT: the CPU waits for an interrupt
(defconstant +exc-refused+ 7)     ; an instruction that the sources do not define (the README)

(defexceptions clipper :place (clipper-exc cpu)
  :record ((:address (clipper-code cpu) 32))
  :kinds ((:illegal +exc-illegal+) (:privileged +exc-privileged+) (:divide +exc-divide+)
          (:float +exc-float+) (:svc +exc-svc+) (:wait +exc-wait+) (:refused +exc-refused+)))

(defregs clipper
  (r :count 16 :width 32 :role :gpr :slot clipper-r)
  (f :count 8 :width 64 :slot clipper-f)
  (psw :width 32 :role :flags :codes (n z v c fx fu fd fv fi) :slot clipper-psw
       :fields ((n 0) (z 1) (v 2) (c 3) (fx 4) (fu 5) (fd 6) (fv 7) (fi 8)
                (efx 9) (efu 10) (efd 11) (efv 12) (efi 13) (eft 14) (tr 23)))
  (ssw :width 32 :slot clipper-ssw))

(defcontrol clipper :pc (clipper-pc cpu) :npc (clipper-npc cpu) :addr-width 32 :insn-bytes :variable)

(defun clipper-set-mode (cpu u)
  "SSW's U bit set to U (0 supervisor, 1 user): the register files change places when it changes"
  (declare (type clipper cpu) (type (unsigned-byte 32) u))
  (unless (= u (bit-at (clipper-ssw cpu) 30))
    (let ((a (clipper-r cpu)) (b (clipper-ralt cpu)))
      (dotimes (i 16)
        (let ((x (aref a i)))
          (setf (aref a i) (aref b i) (aref b i) x)))))
  (setf (clipper-ssw cpu) (dpb u (byte 1 30) (clipper-ssw cpu)))
  nil)
