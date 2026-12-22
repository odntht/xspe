;;;; state.lisp - Zilog eZ80 architected state, ADL/Z80 addressing, stack and I/O helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [EZ80UM] chapters 1-3: 24-bit BC/DE/HL/IX/IY/SPL/PC registers, separate
;;;; 16-bit SPS stack pointer, 8-bit A/F/MBASE/R and 16-bit I registers,
;;;; alternate AF'/BC'/DE'/HL' bank, ADL and MADL mode bits, and per-instruction
;;;; L/IL mode overrides (.SIS 40h, .LIS 49h, .SIL 52h, .LIL 5Bh).

(in-package :isa.ez80)

(defisa ez80 :width 8 :endian :little :state ez80
  :doc "Zilog eZ80 main opcode page (with .SIS/.LIS/.SIL/.LIL suffixes)")
(defisa ez80cb :width 8 :endian :little :state ez80
  :doc "Zilog eZ80 CB-prefixed bit, shift and rotate page")
(defisa ez80ed :width 8 :endian :little :state ez80
  :doc "Zilog eZ80 ED-prefixed extended page (LEA/PEA/MLT/TST/IN0/OUT0/block I/O)")
(defisa ez80dd :width 8 :endian :little :state ez80
  :doc "Zilog eZ80 DD-prefixed IX-indexed page")
(defisa ez80fd :width 8 :endian :little :state ez80
  :doc "Zilog eZ80 FD-prefixed IY-indexed page")

(defstruct (ez80 (:conc-name ez80-))
  (a 0 :type (unsigned-byte 8))
  (f 0 :type (unsigned-byte 8))
  (a2 0 :type (unsigned-byte 8))
  (f2 0 :type (unsigned-byte 8))
  (bc 0 :type (unsigned-byte 32))
  (de 0 :type (unsigned-byte 32))
  (hl 0 :type (unsigned-byte 32))
  (bc2 0 :type (unsigned-byte 32))
  (de2 0 :type (unsigned-byte 32))
  (hl2 0 :type (unsigned-byte 32))
  (ix 0 :type (unsigned-byte 32))
  (iy 0 :type (unsigned-byte 32))
  (spl 0 :type (unsigned-byte 32))
  (sps 0 :type (unsigned-byte 16))
  (i 0 :type (unsigned-byte 16))
  (r 0 :type (unsigned-byte 8))
  (mbase 0 :type (unsigned-byte 8))
  (adl 1 :type (unsigned-byte 8))
  (madl 0 :type (unsigned-byte 8))
  (iff1 0 :type (unsigned-byte 8))
  (iff2 0 :type (unsigned-byte 8))
  (im 0 :type (unsigned-byte 8))
  (halt 0 :type (unsigned-byte 8))
  (slp 0 :type (unsigned-byte 8))
  (eidelay 0 :type (unsigned-byte 8))
  (op-l 1 :type (unsigned-byte 8))
  (op-il 1 :type (unsigned-byte 8))
  (has-sfx 0 :type (unsigned-byte 8))
  (pc 0 :type (unsigned-byte 32))
  (npc 0 :type (unsigned-byte 32))
  (io (make-array 65536 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (65536)))
  (exc 0 :type (unsigned-byte 8)))

(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)

(defexceptions ez80 :place (ez80-exc cpu) :kinds ((:illegal +exc-illegal+)))
(defexceptions ez80cb :place (ez80-exc cpu) :kinds ((:illegal +exc-illegal+)))
(defexceptions ez80ed :place (ez80-exc cpu) :kinds ((:illegal +exc-illegal+)))
(defexceptions ez80dd :place (ez80-exc cpu) :kinds ((:illegal +exc-illegal+)))
(defexceptions ez80fd :place (ez80-exc cpu) :kinds ((:illegal +exc-illegal+)))

(defregs ez80
  (a :width 8 :slot ez80-a)
  (f :width 8 :role :flags :codes t :slot ez80-f
     :fields ((cf 0) (nf 1) (pvf 2) (xf 3) (hf 4) (yf 5) (zf 6) (sf 7)))
  (bc :width 24 :slot ez80-bc)
  (de :width 24 :slot ez80-de)
  (hl :width 24 :slot ez80-hl)
  (ix :width 24 :slot ez80-ix)
  (iy :width 24 :slot ez80-iy)
  (spl :width 24 :slot ez80-spl)
  (sps :width 16 :slot ez80-sps)
  (i :width 16 :slot ez80-i)
  (r :width 8 :slot ez80-r)
  (mbase :width 8 :slot ez80-mbase))

(defcontrol ez80 :pc (ez80-pc cpu) :npc (ez80-npc cpu) :addr-width 24 :insn-bytes 1 :rel-base :pc)
(defmem ez80 :order :le :addr-width 24)

;;; ---- 24-bit ADL vs 16-bit MBASE address formation and fetch helpers -------

(defun ez80-mask24 (v)
  (declare (type (unsigned-byte 32) v))
  (logand v #xFFFFFF))

(defun ez80-ea (cpu addr)
  "Form effective 24-bit address under active op-l (24-bit if L=1, else {MBASE, addr16})."
  (declare (type ez80 cpu) (type (unsigned-byte 32) addr))
  (if (/= (ez80-op-l cpu) 0)
      (logand addr #xFFFFFF)
      (logior (ash (ez80-mbase cpu) 16) (logand addr #xFFFF))))

(defun ez80-ea-il (cpu addr)
  "Form effective 24-bit address under active op-il (24-bit if IL=1, else {MBASE, addr16})."
  (declare (type ez80 cpu) (type (unsigned-byte 32) addr))
  (if (/= (ez80-op-il cpu) 0)
      (logand addr #xFFFFFF)
      (logior (ash (ez80-mbase cpu) 16) (logand addr #xFFFF))))

(defun ez80-ea-pc (cpu addr)
  "Form PC address under active ADL (24-bit if ADL=1, else {MBASE, addr16})."
  (declare (type ez80 cpu) (type (unsigned-byte 32) addr))
  (if (/= (ez80-adl cpu) 0)
      (logand addr #xFFFFFF)
      (logior (ash (ez80-mbase cpu) 16) (logand addr #xFFFF))))

(defun ez80-inc-addr (cpu addr delta)
  "Advance ADDR by DELTA wrapping at 24 bits if op-l=1, else 16 bits preserving MBASE."
  (declare (type ez80 cpu) (type (unsigned-byte 32) addr) (type (signed-byte 32) delta))
  (if (/= (ez80-op-l cpu) 0)
      (logand (wrap 32 (+ addr delta)) #xFFFFFF)
      (logior (ash (ez80-mbase cpu) 16) (logand (wrap 32 (+ addr delta)) #xFFFF))))

(defun ez80-next-byte (cpu)
  "Fetch next instruction stream byte at NPC and advance NPC."
  (declare (type ez80 cpu))
  (let* ((addr (ez80-npc cpu))
         (b (mem-read 8 addr :le)))
    (setf (ez80-npc cpu)
          (if (/= (ez80-adl cpu) 0)
              (logand (+ addr 1) #xFFFFFF)
              (logior (ash (ez80-mbase cpu) 16) (logand (+ addr 1) #xFFFF))))
    b))

(defun ez80-next-nn (cpu)
  "Fetch 24-bit immediate when op-il=1, or 16-bit immediate when op-il=0 (little-endian)."
  (declare (type ez80 cpu))
  (let* ((b0 (ez80-next-byte cpu))
         (b1 (ez80-next-byte cpu)))
    (if (/= (ez80-op-il cpu) 0)
        (let ((b2 (ez80-next-byte cpu)))
          (logior b0 (ash b1 8) (ash b2 16)))
        (logior b0 (ash b1 8)))))

(defun ez80-read-word (cpu addr)
  "Read 24-bit value (op-l=1) or 16-bit value (op-l=0) from memory at ADDR (LE)."
  (declare (type ez80 cpu) (type (unsigned-byte 32) addr))
  (let* ((a0 (ez80-ea cpu addr))
         (a1 (ez80-inc-addr cpu a0 1))
         (b0 (mem-read 8 a0 :le))
         (b1 (mem-read 8 a1 :le)))
    (if (/= (ez80-op-l cpu) 0)
        (let* ((a2 (ez80-inc-addr cpu a0 2))
               (b2 (mem-read 8 a2 :le)))
          (logior b0 (ash b1 8) (ash b2 16)))
        (logior b0 (ash b1 8)))))

(defun ez80-write-word (cpu addr val)
  "Write 24-bit value (op-l=1) or 16-bit value (op-l=0) to memory at ADDR (LE)."
  (declare (type ez80 cpu) (type (unsigned-byte 32) addr val))
  (let* ((a0 (ez80-ea cpu addr))
         (a1 (ez80-inc-addr cpu a0 1)))
    (mem-write 8 a0 (logand val #xFF) :le)
    (mem-write 8 a1 (ldb (byte 8 8) val) :le)
    (when (/= (ez80-op-l cpu) 0)
      (let ((a2 (ez80-inc-addr cpu a0 2)))
        (mem-write 8 a2 (ldb (byte 8 16) val) :le))))
  nil)

;;; ---- Stack helpers (SPL for L=1, SPS for L=0, plus MADL call/ret) ---------

(defun ez80-push-spl8 (cpu b)
  (declare (type ez80 cpu) (type (unsigned-byte 8) b))
  (let ((sp (logand (wrap 32 (- (ez80-spl cpu) 1)) #xFFFFFF)))
    (setf (ez80-spl cpu) sp)
    (mem-write 8 sp b :le))
  nil)

(defun ez80-pop-spl8 (cpu)
  (declare (type ez80 cpu))
  (let* ((sp (ez80-spl cpu))
         (b (mem-read 8 sp :le)))
    (setf (ez80-spl cpu) (logand (+ sp 1) #xFFFFFF))
    b))

(defun ez80-push-sps8 (cpu b)
  (declare (type ez80 cpu) (type (unsigned-byte 8) b))
  (let* ((sp (logand (wrap 32 (- (ez80-sps cpu) 1)) #xFFFF))
         (ea (logior (ash (ez80-mbase cpu) 16) sp)))
    (setf (ez80-sps cpu) sp)
    (mem-write 8 ea b :le))
  nil)

(defun ez80-pop-sps8 (cpu)
  (declare (type ez80 cpu))
  (let* ((sp (ez80-sps cpu))
         (ea (logior (ash (ez80-mbase cpu) 16) sp))
         (b (mem-read 8 ea :le)))
    (setf (ez80-sps cpu) (logand (+ sp 1) #xFFFF))
    b))

(defun ez80-push-word (cpu val)
  "Push 3 bytes onto SPL (op-l=1) or 2 bytes onto SPS (op-l=0)."
  (declare (type ez80 cpu) (type (unsigned-byte 32) val))
  (if (/= (ez80-op-l cpu) 0)
      (progn
        (ez80-push-spl8 cpu (ldb (byte 8 16) val))
        (ez80-push-spl8 cpu (ldb (byte 8 8) val))
        (ez80-push-spl8 cpu (logand val #xFF)))
      (progn
        (ez80-push-sps8 cpu (ldb (byte 8 8) val))
        (ez80-push-sps8 cpu (logand val #xFF))))
  nil)

(defun ez80-pop-word (cpu)
  "Pop 3 bytes from SPL (op-l=1) or 2 bytes from SPS (op-l=0)."
  (declare (type ez80 cpu))
  (if (/= (ez80-op-l cpu) 0)
      (let* ((b0 (ez80-pop-spl8 cpu))
             (b1 (ez80-pop-spl8 cpu))
             (b2 (ez80-pop-spl8 cpu)))
        (logior b0 (ash b1 8) (ash b2 16)))
      (let* ((b0 (ez80-pop-sps8 cpu))
             (b1 (ez80-pop-sps8 cpu)))
        (logior b0 (ash b1 8)))))

(defun ez80-call-to (cpu target)
  "Push return PC (handling ADL/MADL and .SIS/.LIS/.SIL/.LIL suffixes) and branch."
  (declare (type ez80 cpu) (type (unsigned-byte 32) target))
  (let ((ret-pc (ez80-npc cpu))
        (old-adl (ez80-adl cpu))
        (new-adl (if (/= (ez80-has-sfx cpu) 0) (ez80-op-il cpu) (ez80-adl cpu))))
    (cond
      ((and (/= (ez80-has-sfx cpu) 0) (/= (ez80-madl cpu) 0))
       ;; Mixed-ADL call: push return PC on caller's stack, then mode marker on SPL ([EZ80UM])
       (if (/= old-adl 0)
           (progn
             (ez80-push-spl8 cpu (ldb (byte 8 16) ret-pc))
             (ez80-push-spl8 cpu (ldb (byte 8 8) ret-pc))
             (ez80-push-spl8 cpu (logand ret-pc #xFF)))
           (progn
             (ez80-push-sps8 cpu (ldb (byte 8 8) ret-pc))
             (ez80-push-sps8 cpu (logand ret-pc #xFF))))
       (ez80-push-spl8 cpu (+ 2 old-adl)))
      (t
       (if (/= (ez80-op-l cpu) 0)
           (progn
             (ez80-push-spl8 cpu (ldb (byte 8 16) ret-pc))
             (ez80-push-spl8 cpu (ldb (byte 8 8) ret-pc))
             (ez80-push-spl8 cpu (logand ret-pc #xFF)))
           (progn
             (ez80-push-sps8 cpu (ldb (byte 8 8) ret-pc))
             (ez80-push-sps8 cpu (logand ret-pc #xFF))))))
    (setf (ez80-adl cpu) new-adl)
    (setf (ez80-npc cpu)
          (if (/= new-adl 0)
              (logand target #xFFFFFF)
              (logior (ash (ez80-mbase cpu) 16) (logand target #xFFFF)))))
  nil)

(defun ez80-ret-from (cpu)
  "Pop return PC (handling ADL/MADL and .L/.S suffixes) and restore ADL if suffixed."
  (declare (type ez80 cpu))
  (cond
    ((and (/= (ez80-has-sfx cpu) 0) (/= (ez80-madl cpu) 0))
     (let* ((marker (if (/= (ez80-op-l cpu) 0) (ez80-pop-spl8 cpu) (ez80-pop-sps8 cpu)))
            (prev-adl (logand marker 1)))
       (setf (ez80-adl cpu) prev-adl)
       (setf (ez80-npc cpu)
             (if (/= prev-adl 0)
                 (let* ((b0 (ez80-pop-spl8 cpu))
                        (b1 (ez80-pop-spl8 cpu))
                        (b2 (ez80-pop-spl8 cpu)))
                   (logior b0 (ash b1 8) (ash b2 16)))
                 (let* ((b0 (ez80-pop-sps8 cpu))
                        (b1 (ez80-pop-sps8 cpu)))
                   (logior (ash (ez80-mbase cpu) 16) b0 (ash b1 8)))))))
    ((/= (ez80-has-sfx cpu) 0)
     (let ((new-adl (ez80-op-l cpu)))
       (setf (ez80-adl cpu) new-adl)
       (setf (ez80-npc cpu)
             (if (/= new-adl 0)
                 (let* ((b0 (ez80-pop-spl8 cpu))
                        (b1 (ez80-pop-spl8 cpu))
                        (b2 (ez80-pop-spl8 cpu)))
                   (logior b0 (ash b1 8) (ash b2 16)))
                 (let* ((b0 (ez80-pop-sps8 cpu))
                        (b1 (ez80-pop-sps8 cpu)))
                   (logior (ash (ez80-mbase cpu) 16) b0 (ash b1 8)))))))
    (t
     (setf (ez80-npc cpu)
           (if (/= (ez80-adl cpu) 0)
               (let* ((b0 (ez80-pop-spl8 cpu))
                      (b1 (ez80-pop-spl8 cpu))
                      (b2 (ez80-pop-spl8 cpu)))
                 (logior b0 (ash b1 8) (ash b2 16)))
               (let* ((b0 (ez80-pop-sps8 cpu))
                      (b1 (ez80-pop-sps8 cpu)))
                 (logior (ash (ez80-mbase cpu) 16) b0 (ash b1 8)))))))
  nil)

;;; ---- 8-bit & 16/24-bit register accessors, I/O and flag helpers -----------

(defun ez80-io-read (cpu port)
  (declare (type ez80 cpu) (type (unsigned-byte 32) port))
  (aref (ez80-io cpu) (logand port #xFFFF)))

(defun ez80-io-write (cpu port val)
  (declare (type ez80 cpu) (type (unsigned-byte 32) port) (type (unsigned-byte 8) val))
  (setf (aref (ez80-io cpu) (logand port #xFFFF)) val)
  nil)

(defun ez80-szp (v)
  "Compute S[7], Z[6], Y[5], X[3], P[2] flags for 8-bit result V."
  (declare (type (unsigned-byte 8) v))
  (logior (logand v #xA8)
          (if (= v 0) #x40 0)
          (if (= (even-parity 8 v) 1) #x04 0)))

(defun ez80-get-sp (cpu)
  (declare (type ez80 cpu))
  (if (/= (ez80-op-l cpu) 0) (ez80-spl cpu) (ez80-sps cpu)))

(defun ez80-set-sp (cpu v)
  (declare (type ez80 cpu) (type (unsigned-byte 32) v))
  (if (/= (ez80-op-l cpu) 0)
      (setf (ez80-spl cpu) (logand v #xFFFFFF))
      (setf (ez80-sps cpu) (logand v #xFFFF)))
  nil)

(defun ez80-merge-rp (cpu old val)
  "Return 24-bit VAL when op-l=1, else replace low 16 bits of OLD preserving bits 23:16."
  (declare (type ez80 cpu) (type (unsigned-byte 32) old val))
  (if (/= (ez80-op-l cpu) 0)
      (logand val #xFFFFFF)
      (logior (logand old #xFF0000) (logand val #xFFFF))))

(defun ez80-read-rp (cpu val)
  "Read 24-bit VAL when op-l=1, else low 16 bits."
  (declare (type ez80 cpu) (type (unsigned-byte 32) val))
  (if (/= (ez80-op-l cpu) 0) (logand val #xFFFFFF) (logand val #xFFFF)))
