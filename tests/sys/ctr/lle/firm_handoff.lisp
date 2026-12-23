;;;; firm_handoff.lisp - Unit tests for 3DS LLE Boot9/Boot11 -> FIRM handoff, CFG9/CFG11, NDMA AES/SHA, and PXI sync.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.ctr.lle)

(declaim (type u32 *fail*))
(defparameter *fail* 0)

(defun check-eq (code got exp)
  (declare (type u32 code got exp))
  (unless (= got exp)
    (say 0 "FAIL #" (udec code) ": got " (hex got 8) " expected " (hex exp 8))
    (setq *fail* (+ *fail* 1)))
  nil)

(defun ndma-reg (ch off)
  (declare (type u32 ch off))
  (+ #x10002004 (* ch #x1C) off))

(defun gic-enable-spi (id)
  (declare (type u32 id))
  (let* ((word (ash id -5))
         (bit  (logand id 31))
         (tw   (logand id #xFFFFFFFC))
         (tb   (* (logand id 3) 8)))
    (declare (type u32 word bit tw tb))
    (lle-write32 0 #x17E01000 1)
    (lle-write32 0 (+ #x17E01100 (* word 4)) (ash 1 bit))
    (let ((taddr (+ #x17E01800 tw)))
      (declare (type u32 taddr))
      (lle-write32 0 taddr (logior (lle-read32 0 taddr) (ash 1 tb))))
    (lle-write32 0 #x17E00104 #xF0)
    (lle-write32 0 #x17E00100 1))
  nil)

(defun test-socinfo-and-extmemcnt9 ()
  (lle-reset)
  ;; Default N3DS SOCINFO = 7
  (check-eq 1 (lle-read32 0 #x10140FFC) #x00000007)
  (check-eq 2 (lle-read32 0 #x10000FFC) #x00000007)
  ;; CFG9_EXTMEMCNT9 starts at 0; ARM9 ext WRAM unmapped until bit 0 enabled
  (check-eq 3 (lle-read32 1 #x10000200) #x00000000)
  (let ((u0 *lle-unmapped*))
    (declare (type u64 u0))
    (check-eq 4 (lle-read32 1 #x08100000) 0)
    (check-eq 5 (if (> *lle-unmapped* u0) 1 0) 1))
  ;; Enable EXT WRAM bit 0 in N3DS mode
  (lle-write32 1 #x10000200 1)
  (check-eq 6 (lle-read32 1 #x10000200) #x00000001)
  (lle-write32 1 #x08100000 #x4649524D) ; "MRIF"
  (check-eq 7 (lle-read32 1 #x08100000) #x4649524D)
  ;; Switch to O3DS SOCINFO = 1 -> ext WRAM hidden even with EXTMEMCNT9=1
  (lle-write32 0 #x10140FFC 1)
  (check-eq 8 (lle-read32 0 #x10140FFC) #x00000001)
  (let ((u1 *lle-unmapped*))
    (declare (type u64 u1))
    (check-eq 9 (lle-read32 1 #x08100000) 0)
    (check-eq 10 (if (> *lle-unmapped* u1) 1 0) 1))
  ;; Back to N3DS SOCINFO = 7 -> ext WRAM visible again
  (lle-write32 0 #x10140FFC 7)
  (check-eq 11 (lle-read32 1 #x08100000) #x4649524D)
  nil)

(defun test-sysprot-combined-rw ()
  (lle-reset)
  ;; Seed Boot9/Boot11 upper 32 KiB
  (mem-write 32 (+ +boot9+ #x8000) #x13572468 :le)
  (mem-write 32 (+ +boot11+ #x8000) #x24681357 :le)
  (check-eq 20 (lle-read16 1 #x10000000) #x0000)
  ;; 16-bit write sets SYSPROT9=1 and SYSPROT11=1 together
  (lle-write16 1 #x10000000 #x0101)
  (check-eq 21 (lle-read8 1 #x10000000) #x01)
  (check-eq 22 (lle-read8 1 #x10000001) #x01)
  (check-eq 23 (lle-read16 1 #x10000000) #x0101)
  (check-eq 24 (lle-read32 1 #x10000000) #x00000101)
  ;; Upper 32 KiB of Boot9 and Boot11 are now locked out
  (check-eq 25 (lle-read32 1 #xFFFF8000) 0)
  (check-eq 26 (lle-read32 0 #xFFFF8000) 0)
  ;; Sticky-1: clearing write has no effect
  (lle-write16 1 #x10000000 #x0000)
  (check-eq 27 (lle-read16 1 #x10000000) #x0101)
  nil)

(defun test-ndma-copy-aes-sha ()
  (lle-reset)
  (lle-write32 1 #x10001004 #xFFFFFFFF)
  (lle-write32 1 #x10001000 #x000000FF)
  ;; Enable NDMA globally
  (lle-write32 1 #x10002000 #x00000001)

  ;; 1. Immediate NDMA memory copy (4 words) simulating FIRM section staging
  (dotimes (i 4)
    (lle-write32 1 (+ #x08005000 (* i 4)) (+ #x10203040 (* i #x01010101)))
    (lle-write32 1 (+ #x08005100 (* i 4)) 0))
  (lle-write32 1 (ndma-reg 0 #x00) #x08005000)
  (lle-write32 1 (ndma-reg 0 #x04) #x08005100)
  (lle-write32 1 (ndma-reg 0 #x08) 4)
  (lle-write32 1 (ndma-reg 0 #x0C) 4)
  (lle-write32 1 (ndma-reg 0 #x18) #xD0000000) ; ENABLE | IRQ_EN | IMMEDIATE
  (check-eq 30 (logand *irq9-if* 1) 1)
  (dotimes (i 4)
    (check-eq (+ 31 i)
              (lle-read32 1 (+ #x08005100 (* i 4)))
              (+ #x10203040 (* i #x01010101))))
  (lle-write32 1 #x10001004 1)

  ;; 2. AES-128 ECB via dual-channel NDMA (mode 8 WR + mode 9 RD)
  (lle-write8 1 #x10009011 4)
  (lle-write8 1 #x10009010 4)
  (lle-write32 1 #x10009100 #x2B7E1516)
  (lle-write32 1 #x10009100 #x28AED2A6)
  (lle-write32 1 #x10009100 #xABF71588)
  (lle-write32 1 #x10009100 #x09CF4F3C)
  ;; Reference encrypt via CPU
  (lle-write32 1 #x10009004 (ash 1 16))
  (lle-write32 1 #x10009000 #x38000000)
  (dotimes (w 4)
    (lle-write32 1 #x10009008 (lle-read32 1 (+ #x08005100 (* w 4)))))
  (dotimes (w 4)
    (lle-write32 1 (+ #x08005200 (* w 4)) (lle-read32 1 #x1000900C)))
  ;; Encrypt via NDMA ch2 (mode 8) + ch3 (mode 9)
  (lle-write32 1 #x10009004 (ash 1 16))
  (lle-write32 1 #x10009000 #x38000000)
  (lle-write32 1 (ndma-reg 3 #x00) #x1000900C)
  (lle-write32 1 (ndma-reg 3 #x04) #x08005300)
  (lle-write32 1 (ndma-reg 3 #x08) 4)
  (lle-write32 1 (ndma-reg 3 #x0C) 4)
  (lle-write32 1 (ndma-reg 3 #x18) #xC9004000) ; ENABLE | IRQ_EN | STARTUP=9 | SRC_FIXED
  (lle-write32 1 (ndma-reg 2 #x00) #x08005100)
  (lle-write32 1 (ndma-reg 2 #x04) #x10009008)
  (lle-write32 1 (ndma-reg 2 #x08) 4)
  (lle-write32 1 (ndma-reg 2 #x0C) 4)
  (lle-write32 1 (ndma-reg 2 #x18) #xC8000800) ; ENABLE | IRQ_EN | STARTUP=8 | DST_FIXED
  (check-eq 40 (logand *irq9-if* #x0C) #x0C)
  (dotimes (w 4)
    (check-eq (+ 41 w)
              (lle-read32 1 (+ #x08005300 (* w 4)))
              (lle-read32 1 (+ #x08005200 (* w 4)))))
  (lle-write32 1 #x10001004 #x0C)

  ;; 3. SHA-256 via NDMA ch4 (mode 10 WR) matching CPU digest
  (lle-write32 1 #x1000A000 #x00000009)
  (dotimes (i 16)
    (lle-write32 1 #x1000A080 (lle-read32 1 (+ #x08005000 (* (logand i 3) 4)))))
  (lle-write32 1 #x1000A000 #x0000000A)
  (dotimes (i 8)
    (lle-write32 1 (+ #x08005400 (* i 4)) (lle-read32 1 (+ #x1000A040 (* i 4)))))

  (dotimes (i 16)
    (lle-write32 1 (+ #x08005500 (* i 4)) (lle-read32 1 (+ #x08005000 (* (logand i 3) 4)))))
  (lle-write32 1 #x1000A000 #x00000009)
  (lle-write32 1 (ndma-reg 4 #x00) #x08005500)
  (lle-write32 1 (ndma-reg 4 #x04) #x1000A080)
  (lle-write32 1 (ndma-reg 4 #x08) 16)
  (lle-write32 1 (ndma-reg 4 #x0C) 16)
  (lle-write32 1 (ndma-reg 4 #x18) #xCA000800) ; ENABLE | IRQ_EN | STARTUP=10 | DST_FIXED
  (check-eq 50 (logand *irq9-if* (ash 1 4)) (ash 1 4))
  (lle-write32 1 #x1000A000 #x0000000A)
  (dotimes (i 8)
    (check-eq (+ 51 i)
              (lle-read32 1 (+ #x1000A040 (* i 4)))
              (lle-read32 1 (+ #x08005400 (* i 4)))))
  nil)

(defun test-firm-load-and-pxi-handoff ()
  (lle-reset)
  (gic-enable-spi #x50)
  (lle-write32 0 #x10163000 #x80000000) ; enable ARM11 PXI_SYNC IRQ

  ;; Build minimal FIRM image in FCRAM staging area (#x27000000)
  (let ((stage #x27000000))
    (declare (type u32 stage))
    (lle-zero-range stage #x400)
    (mem-write 32 stage #x4D524946 :le)          ; "FIRM"
    (mem-write 32 (+ stage #x08) #x1FF80100 :le)  ; ARM11 entry
    (mem-write 32 (+ stage #x0C) #x08000000 :le)  ; ARM9 entry
    ;; Section 0: ARM11 AXI WRAM (#x1FF80100, cm=0)
    (mem-write 32 (+ stage #x40) #x200 :le)
    (mem-write 32 (+ stage #x44) #x1FF80100 :le)
    (mem-write 32 (+ stage #x48) #x10 :le)
    (mem-write 32 (+ stage #x4C) 0 :le)
    (mem-write 32 (+ stage #x200) #xE3A00001 :le) ; ARM11 stub word
    ;; Section 1: ARM9 WRAM (#x08000000, cm=1)
    (mem-write 32 (+ stage #x70) #x240 :le)
    (mem-write 32 (+ stage #x74) #x08000000 :le)
    (mem-write 32 (+ stage #x78) #x10 :le)
    (mem-write 32 (+ stage #x7C) 1 :le)
    (mem-write 32 (+ stage #x240) #xE12FFF1E :le) ; ARM9 stub word
    (check-eq 60 (lle-load-firm-mem stage #x400) 1))

  ;; Verify FIRM load state, entry PCs, and BOOTENV=0 (a first start: [LIBN3DS] cfg9.h)
  (check-eq 61 (lle-read32 0 #x1FF80100) #xE3A00001)
  (check-eq 62 (lle-read32 1 #x08000000) #xE12FFF1E)
  (check-eq 63 (arm-pc *arm11-0*) #x1FF80100)
  (check-eq 64 (arm-pc *arm9*) #x08000000)
  (check-eq 65 (lle-read32 1 #x10010000) 0)

  ;; ARM9 signals ARM11 via PXI_SYNC9 byte + IRQ0 pulse (#x50)
  (lle-write32 1 #x10008000 #x20005A00)
  (check-eq 66 (logand (lle-read32 0 #x10163000) #xFF) #x5A)
  (check-eq 67 (arm-irq-line *arm11-0*) 1)
  (let ((iar (lle-read32 0 #x17E0010C)))
    (declare (type u32 iar))
    (check-eq 68 (logand iar #x3FF) #x50)
    (lle-write32 0 #x17E00110 iar))
  (check-eq 69 (arm-irq-line *arm11-0*) 0)
  nil)

(defun run-firm-handoff-tests ()
  (setq *fail* 0)
  (test-socinfo-and-extmemcnt9)
  (test-sysprot-combined-rw)
  (test-ndma-copy-aes-sha)
  (test-firm-load-and-pxi-handoff)
  (say 0 "ctr_lle_firm_handoff: " (udec *fail*) " failures")
  (if (= *fail* 0) 0 1))

(unless (= (run-firm-handoff-tests) 0)
  (error "ctr_lle_firm_handoff failed"))
