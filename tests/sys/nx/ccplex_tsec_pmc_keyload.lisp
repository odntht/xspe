;;;; ccplex_tsec_pmc_keyload.lisp - T210 CCPLEX A57 Bootrom->Pkg1 LLE slice:
;;;; Fuse/SKU/SBK inspection, TSEC Falcon DMA + mailbox + HLE keygen slot provisioning (12/13),
;;;; SE keyslot-to-keyslot derivation (slot 12 -> slot 8) + sticky lock + AES-128 ECB decrypt
;;;; of a synthetic Pkg1/keyblob block (and SBK slot 14 verify), and PMC scratch/secure_scratch handoff.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; UNVERIFIED live boot.

(defpackage :test-nx-ccplex-tsec-pmc-keyload
  (:use :cl :core :lib :dev :dev.soc.tegra :isa.a64 :sys.nx :sys.nx.soc :sys.nx.ccplex))
(in-package :test-nx-ccplex-tsec-pmc-keyload)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defconstant +all+   #xFFFFFFFF)
(defconstant +tsec+  #x54500000)
(defconstant +car+   #x60006000)
(defconstant +flow+  #x60007000)
(defconstant +sb+    #x6000C000)
(defconstant +pmc+   #x7000E400)
(defconstant +fuse+  #x7000F800)
(defconstant +se+    #x70012000)
(defconstant +tzram+ #x7C010000)

(defun w32 (pa v) (soc-write32 pa v +all+))
(defun r32 (pa) (soc-read32 pa))

(defun read-words (pa count)
  (loop for i below count collect (dev-dma-read32 (+ pa (* 4 i)))))

(defun write-words (pa words)
  (loop for w in words for i from 0 do (dev-dma-write32 (+ pa (* 4 i)) w)))

(defun se-ll (ll-pa buf-pa size)
  (dev-dma-write32 ll-pa 0)
  (dev-dma-write32 (+ ll-pa 4) buf-pa)
  (dev-dma-write32 (+ ll-pa 8) size))

;; Minimal AArch64 instruction encoders.
(defun a64-movz (rd imm16 hw)
  (logior #xD2800000 (ash hw 21) (ash (logand imm16 #xFFFF) 5) rd))
(defun a64-movk (rd imm16 hw)
  (logior #xF2800000 (ash hw 21) (ash (logand imm16 #xFFFF) 5) rd))
(defun a64-strw (rt rn off)
  (logior #xB9000000 (ash (ash off -2) 10) (ash rn 5) rt))
(defun a64-ldrw (rt rn off)
  (logior #xB9400000 (ash (ash off -2) 10) (ash rn 5) rt))

(defvar *emit-pc* 0)
(defvar *emit-n* 0)
(defvar *ccplex-powered* nil)

(defun emit-begin ()
  (setq *emit-pc* +tzram+ *emit-n* 0))

(defun emit (insn)
  (w32 *emit-pc* insn)
  (setq *emit-pc* (+ *emit-pc* 4) *emit-n* (+ *emit-n* 1)))

(defun emit-imm32 (rd val)
  (emit (a64-movz rd (logand val #xFFFF) 0))
  (let ((hi (logand (ash val -16) #xFFFF)))
    (when (/= hi 0)
      (emit (a64-movk rd hi 1)))))

(defun emit-w32 (base-reg off val)
  (emit-imm32 1 val)
  (emit (a64-strw 1 base-reg off)))

(defun emit-r32 (rd base-reg off)
  (emit (a64-ldrw rd base-reg off)))

(defun emit-se-key-r (rd base-reg slot word)
  (emit-w32 base-reg #x31C (logior (ash slot 4) word))
  (emit-r32 rd base-reg #x320))

(defun power-on-parts (parts)
  (dolist (p parts) (w32 (+ +pmc+ #x30) (logior #x100 p))))

(defun emit-run-a64 ()
  (emit #x14000000) ; b .
  (unless *ccplex-powered*
    (power-on-parts '(0 15 14))
    (w32 (+ +flow+ #x040) 1)     ; FLOW_CTLR_RAM_REPAIR
    (w32 (+ +sb+ #x230) +tzram+) ; SB_AA64_RESET_LOW
    (w32 (+ +sb+ #x234) 0)       ; SB_AA64_RESET_HIGH
    (w32 (+ +car+ #x454) (logior 1 (ash 1 16) (ash 1 29)))
    (setq *ccplex-powered* t))
  (dotimes (i (max 256 (+ *emit-n* 16))) (ccplex-step)))

(defun reset-for-a64 ()
  (soc-reset)
  (ccplex-reset)
  (setq *soc-cpu* 0 *soc-ns* 0 *ccplex-powered* nil))

(defparameter *test-tsec-key*  '(#x01020304 #x05060708 #x090A0B0C #x0D0E0F10))
(defparameter *test-tsec-root* '(#x11121314 #x15161718 #x191A1B1C #x1D1E1F20))
(defparameter *test-sbk*       '(#x21222324 #x25262728 #x292A2B2C #x2D2E2F30))

(defun seed-synthetic-keys ()
  (loop for w in *test-tsec-key*  for i from 0 do (setf (aref *tsec-keys* i) w))
  (loop for w in *test-tsec-root* for i from 0 do (setf (aref *tsec-keys* (+ 4 i)) w))
  (loop for w in *test-sbk*       for i from 0 do (setf (aref *tsec-keys* (+ 8 i)) w))
  (soc-sbk))

(defun test-fuse-sbk-tsec-keyprovision ()
  (reset-for-a64)
  (seed-synthetic-keys)
  (setf (ttsec-answer *tsec*) 1)
  ;; Stage synthetic 256-byte Falcon firmware image in DRAM at 0x80101000
  (dotimes (i 64)
    (dev-dma-write32 (+ #x80101000 (* 4 i)) (logior #xF0000000 i)))
  (emit-begin)
  ;; x0 = FUSE, x10 = TSEC, x11 = SE
  (emit-imm32 0 +fuse+)
  (emit-imm32 10 +tsec+)
  (emit-imm32 11 +se+)
  ;; Read FUSE_SKU_INFO (110h), FUSE_RESERVED_ODM4 (1D8h), FUSE_PRIVATE_KEY0 (1A4h)
  (emit-r32 2 0 #x110)
  (emit-r32 3 0 #x1D8)
  (emit-r32 4 0 #x1A4)
  ;; TSEC Falcon DMA 256 bytes from 0x80101000 -> IMEM offset 0
  (emit-w32 10 #x1110 (ash #x80101000 -8)) ; DMATRFBASE
  (emit-w32 10 #x1114 0)                   ; DMATRFMOFFS
  (emit-w32 10 #x111C 0)                   ; DMATRFFBOFFS
  (emit-w32 10 #x1118 (logior (ash 6 8) (ash 1 4))) ; 256B, IMEM
  ;; Enable TSEC IRQ bit 4, seed MAILBOX0, trigger STARTCPU
  (emit-w32 10 #x1010 #x10)
  (emit-w32 10 #x1040 #x11223344)
  (emit-w32 10 #x1100 2)                   ; CPUCTL.STARTCPU
  ;; Capture MAILBOX0/1, CPUCTL, IRQSTAT, then W1C clear IRQSTAT
  (emit-r32 5 10 #x1040)
  (emit-r32 6 10 #x1044)
  (emit-r32 7 10 #x1100)
  (emit-r32 8 10 #x1008)
  (emit-w32 10 #x1004 #x10)
  (emit-r32 9 10 #x1008)
  ;; Read back SE keyslot 12 word 0 and keyslot 13 word 0 provisioned by TSEC HLE answer
  (emit-se-key-r 12 11 12 0)
  (emit-se-key-r 13 11 13 0)
  (emit-se-key-r 14 11 14 0)
  (emit-run-a64)
  (let ((c0 (aref *ccplex* 0)))
    (check "FUSE SKU_INFO, ODM4, and mirrored SBK PRIVATE_KEY0 read by A57"
           (list (aref (a64-x c0) 2) (aref (a64-x c0) 3) (aref (a64-x c0) 4))
           (list #x83 #x204 (first *test-sbk*)))
    (check "TSEC Falcon IMEM DMA transferred 256 bytes from DRAM"
           (list (aref (ttsec-imem *tsec*) 0)
                 (aref (ttsec-imem *tsec*) 3)
                 (aref (ttsec-imem *tsec*) 252))
           '(#x00 #xF0 #x3F))
    (check "TSEC STARTCPU halted with MAILBOX1=B0B0B0B0 and W1C IRQSTAT"
           (list (aref (a64-x c0) 5) (aref (a64-x c0) 6) (aref (a64-x c0) 7)
                 (aref (a64-x c0) 8) (aref (a64-x c0) 9) (ttsec-answered *tsec*))
           '(0 #xB0B0B0B0 #x10 #x10 0 1))
    (check "SE keyslots 12 (TSEC), 13 (TSEC root), and 14 (SBK) provisioned"
           (list (aref (a64-x c0) 12) (aref (a64-x c0) 13) (aref (a64-x c0) 14))
           (list (first *test-tsec-key*) (first *test-tsec-root*) (first *test-sbk*)))))

(defun test-se-keyderive-and-pmc-handoff ()
  ;; Keep SoC state with provisioned SE keyslots 12, 13, 14; restart core 0
  (ccplex-reset)
  (setq *soc-cpu* 0 *soc-ns* 0)
  (let ((wrapped-seed '(#xA0A1A2A3 #xA4A5A6A7 #xA8A9AAAB #xACADAEAF))
        (pkg1-plain   '(#x504B3131 #x00010000 #xDEADBEEF #xCAFEBABE))
        (sbk-plain    '(#x314B504B #x11223344 #x55667788 #x99AABBCC)))
    (write-words #x80100200 wrapped-seed)
    (write-words #x80100300 pkg1-plain)
    (write-words #x80100500 sbk-plain)
    ;; LLs for: (1) slot12->slot8 key derive, (2) slot8 enc pkg1, (3) slot8 dec pkg1,
    ;;          (4) slot14 enc sbk-block, (5) slot14 dec sbk-block
    (se-ll #x80100000 #x80100200 16) ; IN: wrapped seed
    (se-ll #x80100020 #x80100300 16) ; IN: pkg1 plaintext
    (se-ll #x80100040 #x80100340 16) ; OUT/IN: pkg1 ciphertext
    (se-ll #x80100060 #x80100380 16) ; OUT: pkg1 decrypted
    (se-ll #x80100080 #x80100500 16) ; IN: sbk plaintext
    (se-ll #x801000A0 #x80100540 16) ; OUT/IN: sbk ciphertext
    (se-ll #x801000C0 #x80100580 16) ; OUT: sbk decrypted
    (emit-begin)
    ;; x0 = SE, x10 = PMC
    (emit-imm32 0 +se+)
    (emit-imm32 10 +pmc+)
    ;; 1) Derive session key into slot 8 by decrypting wrapped-seed under TSEC slot 12
    (emit-w32 0 #x014 (logior (ash 1 8) (ash 2 2))) ; ALG_AES 128b dec, DST=KEYTABLE
    (emit-w32 0 #x330 (ash 8 8))                    ; KEYTABLE_DST: slot 8, quad 0
    (emit-w32 0 #x304 (ash 12 24))                  ; slot 12, enc=0, ECB
    (emit-w32 0 #x318 0)                            ; 1 block
    (emit-w32 0 #x018 #x80100000)
    (emit-w32 0 #x008 1)
    ;; Lock slot 12 (TSEC key): clear KEYREAD (0) & KEYUPDATE (1), verify sticky lock
    (emit-w32 0 #x2B4 #x7C)
    (emit-r32 2 0 #x2B4)
    (emit-se-key-r 3 0 12 0)
    (emit-w32 0 #x2B4 #x7F)
    (emit-r32 4 0 #x2B4)
    ;; 2) Encrypt synthetic Pkg1 block with derived slot 8
    (emit-w32 0 #x014 (ash 1 12))                   ; ALG_AES 128b enc, DST=memory
    (emit-w32 0 #x304 (logior (ash 8 24) (ash 1 8)))
    (emit-w32 0 #x318 0)
    (emit-w32 0 #x018 #x80100020)
    (emit-w32 0 #x024 #x80100040)
    (emit-w32 0 #x008 1)
    ;; 3) Decrypt synthetic Pkg1 block back with derived slot 8
    (emit-w32 0 #x014 (ash 1 8))                    ; ALG_AES 128b dec, DST=memory
    (emit-w32 0 #x304 (ash 8 24))
    (emit-w32 0 #x318 0)
    (emit-w32 0 #x018 #x80100040)
    (emit-w32 0 #x024 #x80100060)
    (emit-w32 0 #x008 1)
    ;; 4) Encrypt/decrypt synthetic keyblob block using SBK slot 14
    (emit-w32 0 #x014 (ash 1 12))
    (emit-w32 0 #x304 (logior (ash 14 24) (ash 1 8)))
    (emit-w32 0 #x018 #x80100080)
    (emit-w32 0 #x024 #x801000A0)
    (emit-w32 0 #x008 1)
    (emit-w32 0 #x014 (ash 1 8))
    (emit-w32 0 #x304 (ash 14 24))
    (emit-w32 0 #x018 #x801000A0)
    (emit-w32 0 #x024 #x801000C0)
    (emit-w32 0 #x008 1)
    ;; 5) PMC SECURE_SCRATCH0 + SECURE_SCRATCH8 handoff and sticky write-lock
    (emit-w32 10 #x0B0 #x5EC0B007)
    (emit-w32 10 #x300 #xA11CE123)
    (emit-w32 10 #x004 #x10)                        ; SEC_DISABLE wlock SECURE_SCRATCH0
    (emit-w32 10 #x2C4 1)                           ; SEC_DISABLE2 wlock SECURE_SCRATCH8
    (emit-w32 10 #x0B0 #xBAD00001)                  ; ignored
    (emit-w32 10 #x300 #xBAD00002)                  ; ignored
    (emit-r32 5 10 #x0B0)
    (emit-r32 6 10 #x300)
    (emit-r32 7 10 #x004)
    (emit-r32 8 10 #x2C4)
    (emit-run-a64)
    (let ((c0 (aref *ccplex* 0)))
      (check "SE keyslot 12 sticky lock blocks read and re-set after deriving slot 8"
             (list (aref (a64-x c0) 2) (aref (a64-x c0) 3) (aref (a64-x c0) 4))
             '(#x7C 0 #x7C))
      (check "derived keyslot 8 AES-128 ECB ciphertext differs from Pkg1 plaintext"
             (not (equal (read-words #x80100340 4) pkg1-plain))
             t)
      (check "derived keyslot 8 AES-128 ECB decrypt matches Pkg1 plaintext"
             (read-words #x80100380 4)
             pkg1-plain)
      (check "SBK keyslot 14 AES-128 ECB round-trip matches synthetic keyblob block"
             (read-words #x80100580 4)
             sbk-plain)
      (check "PMC SECURE_SCRATCH0 and 8 handoff locked against overwrite"
             (list (aref (a64-x c0) 5) (aref (a64-x c0) 6)
                   (aref (a64-x c0) 7) (aref (a64-x c0) 8))
             '(#x5EC0B007 #xA11CE123 #x10 1)))))

(test-fuse-sbk-tsec-keyprovision)
(test-se-keyderive-and-pmc-handoff)
(check "no unmapped SoC accesses" *soc-unmapped* 0)
(format t "nx_ccplex_tsec_pmc_keyload: all passed~%")
