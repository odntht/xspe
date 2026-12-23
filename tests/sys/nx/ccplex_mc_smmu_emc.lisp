;;;; ccplex_mc_smmu_emc.lisp - T210 CCPLEX A57 MC (0x70019000), SMMU/TZDRAM/carveouts,
;;;; EMC (0x7001B000/E000/F000), and CAR (0x60006000) bringup test: sticky carveout locks,
;;;; TZDRAM NS RAZ/WI, SMMU translation/fault + GIC SPI 77 / LIC IRQ, EMC broadcast/MRR + GIC SPI 78,
;;;; and CAR CLK/RST SET/CLR mirrors + PLL lock bits.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; UNVERIFIED live boot.

(defpackage :test-nx-ccplex-mc-smmu-emc
  (:use :cl :core :lib :dev :dev.soc.tegra :sys.nx :sys.nx.soc :sys.nx.ccplex))
(in-package :test-nx-ccplex-mc-smmu-emc)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defconstant +all+    #xFFFFFFFF)
(defconstant +car+    #x60006000)
(defconstant +flow+   #x60007000)
(defconstant +sb+     #x6000C000)
(defconstant +pmc+    #x7000E400)
(defconstant +mc+     #x70019000)
(defconstant +emc-bc+ #x7001B000)
(defconstant +emc0+   #x7001E000)
(defconstant +emc1+   #x7001F000)
(defconstant +tzram+  #x7C010000)
(defconstant +gicd-ispendr3+ #x5004120C)
(defconstant +lic2-isr+      #x60004210)

(defun w32 (pa v) (soc-write32 pa v +all+))
(defun r32 (pa) (soc-read32 pa))

;; Minimal AArch64 instruction encoders (matched against ccplex_sdmmc_boot).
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

(defun emit-w32 (off val)
  (emit-imm32 1 val)
  (emit (a64-strw 1 0 off)))

(defun emit-r32 (rd off)
  (emit (a64-ldrw rd 0 off)))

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
  (dotimes (i (+ *emit-n* 2)) (ccplex-step)))

(defun reset-for-a64 ()
  (soc-reset)
  (ccplex-reset)
  (setq *soc-cpu* 0 *soc-ns* 0 *ccplex-powered* nil))

(defun test-ccplex-mc-carveout-and-tzdram ()
  (reset-for-a64)
  (w32 #x80100000 #xDEADBEEF)
  (w32 #x80200000 #x11223344)
  (emit-begin)
  (emit-imm32 0 +mc+)
  ;; Configure TZDRAM [0x80100000, 0x80200000)
  (emit-w32 #x070 #x80100000)
  (emit-w32 #x074 1)
  ;; VIDEO_PROTECT carveout + sticky lock
  (emit-w32 #x648 #xF8000000)
  (emit-w32 #x64C #x00000040)
  (emit-w32 #x650 1)
  (emit-w32 #x648 #x11111111)
  (emit-w32 #x650 0)
  ;; IRAM carveout + sticky lock
  (emit-w32 #x65C #x40010000)
  (emit-w32 #x660 #x40040000)
  (emit-w32 #x964 1)
  (emit-w32 #x65C #x33333333)
  ;; SEC_CARVEOUT + sticky lock
  (emit-w32 #x670 #x80300000)
  (emit-w32 #x674 1)
  (emit-w32 #x678 1)
  (emit-w32 #x670 #x55555555)
  ;; GPU_ASID / GPUB_ASID hardwired bit 31
  (emit-w32 #xAA8 #xFFFFFFFF)
  (emit-w32 #xAAC #x00000001)
  (emit-r32 2 #x648)
  (emit-r32 3 #x650)
  (emit-r32 4 #x65C)
  (emit-r32 5 #x670)
  (emit-r32 6 #xAA8)
  (emit-r32 7 #xAAC)
  (emit-run-a64)
  (let ((c0 (aref *ccplex* 0)))
    (check "CCPLEX A57 MC carveout sticky REG_CTRL locks hold"
           (list (aref (isa.a64:a64-x c0) 2)
                 (aref (isa.a64:a64-x c0) 3)
                 (aref (isa.a64:a64-x c0) 4)
                 (aref (isa.a64:a64-x c0) 5))
           '(#xF8000000 1 #x40010000 #x80300000))
    (check "CCPLEX A57 MC GPU_ASID/GPUB_ASID hardwire bit 31"
           (list (aref (isa.a64:a64-x c0) 6)
                 (aref (isa.a64:a64-x c0) 7))
           '(#x7FFFFFFF #x80000001)))
  ;; Verify NS DRAM access to TZDRAM is RAZ/WI while outside remains RW
  (setf *soc-ns* 1)
  (let ((ns-tz (r32 #x80100000))
        (ns-out (r32 #x80200000)))
    (w32 #x80100000 #x55667788)
    (setf *soc-ns* 0)
    (check "CCPLEX A57-configured TZDRAM denies NS read/write while preserving Secure word"
           (list ns-tz ns-out (r32 #x80100000))
           '(0 #x11223344 #xDEADBEEF))))

(defun test-ccplex-mc-smmu-and-irq ()
  (reset-for-a64)
  ;; ASID 1 page directory at 8010_0000h, 4 KiB page table at 8011_0000h
  (dev-dma-write32 (+ #x80100000 (* 4 #x201)) (logior #xE0000000 (ash #x80C00000 -12)))
  (dev-dma-write32 (+ #x80100000 (* 4 #x200)) (logior #xF0000000 (ash #x80110000 -12)))
  (dev-dma-write32 (+ #x80110000 (* 4 3))     (logior #xE0000000 (ash #x80234000 -12)))
  ;; Pass 1: program SMMU PTB/ASID/CONFIG and enable MC_INTMASK bit 10 (INVALID_SMMU_PAGE)
  (emit-begin)
  (emit-imm32 0 +mc+)
  (emit-w32 #x01C 1)
  (emit-w32 #x020 (logior #xE0000000 (ash #x80100000 -12)))
  (emit-w32 #x240 (logior #x80000000 1))
  (emit-w32 #x010 1)
  (emit-w32 #x004 #x400)
  (emit-run-a64)
  (check "CCPLEX A57 SMMU 4 MiB section and 4 KiB page translate"
         (list (tmc-translate *mc* #x240 #x80401234)
               (tmc-translate *mc* #x240 #x80003050))
         '(#x80C01234 #x80234050))
  ;; Trigger unmapped fault and verify GIC SPI 77 + LIC bank 2 bit 13
  (check "CCPLEX A57 SMMU unmapped fault returns VA"
         (tmc-translate *mc* #x240 #x80801234) #x80801234)
  (sys.nx.soc::soc-irqs)
  (check "CCPLEX A57 MC fault asserts GIC SPI 77 and LIC bank 2 bit 13"
         (list (ldb (byte 1 13) (r32 +gicd-ispendr3+))
               (ldb (byte 1 13) (aref sys.nx.soc::*lic-isr* 2))
               (ldb (byte 1 13) (r32 +lic2-isr+)))
         '(1 1 1))
  ;; Pass 2: read fault registers and W1C clear MC_INTSTATUS from A57
  (ccplex-reset)
  (setq *soc-cpu* 0 *soc-ns* 0)
  (emit-begin)
  (emit-imm32 0 +mc+)
  (emit-r32 2 #x00C) ; x2 = ERR_ADR
  (emit-r32 3 #x008) ; x3 = ERR_STATUS
  (emit-r32 4 #x000) ; x4 = INTSTATUS before W1C
  (emit-w32 #x000 #x400)
  (emit-r32 5 #x000) ; x5 = INTSTATUS after W1C
  (emit-run-a64)
  (sys.nx.soc::soc-irqs)
  (let ((c0 (aref *ccplex* 0)))
    (check "CCPLEX A57 MC fault regs and W1C clear GIC SPI 77 / LIC bank 2 bit 13"
           (list (aref (isa.a64:a64-x c0) 2)
                 (aref (isa.a64:a64-x c0) 3)
                 (aref (isa.a64:a64-x c0) 4)
                 (aref (isa.a64:a64-x c0) 5)
                 (ldb (byte 1 13) (r32 +gicd-ispendr3+))
                 (ldb (byte 1 13) (aref sys.nx.soc::*lic-isr* 2)))
           '(#x80801234 #x60000001 #x400 0 0 0))))

(defun test-ccplex-emc-and-car ()
  (reset-for-a64)
  ;; Latch EMC0 INTSTATUS bit 4 (CLKCHANGE_COMPLETE) in backing reg (temc-read ORs it on read only)
  (setf (dev-reg *emc0* #x00) #x10)
  ;; Pass 1: EMC broadcast, EMC0/EMC1 MRR & status, EMC0 IRQ mask, and CAR SET/CLR + PLL lock
  (emit-begin)
  (emit-imm32 0 +emc-bc+)
  (emit-w32 #x100 #x12345678)
  (emit-imm32 0 +emc0+)
  (emit-r32 2 #x100)            ; x2 = EMC0[100h] from broadcast
  (emit-w32 #x104 #xAAAAAAAA)
  (emit-w32 #x0EC (ash 6 16))   ; MR6 -> 05h
  (emit-r32 3 #x2B4)            ; x3 = EMC_STATUS with MRR bit 20
  (emit-r32 4 #x0EC)            ; x4 = MR6 data, clears bit 20
  (emit-r32 5 #x2B4)            ; x5 = EMC_STATUS after MRR read
  (emit-r32 6 #x2C4)            ; x6 = DIG_DLL_STATUS (#x28000)
  (emit-w32 #x004 #x10)         ; EMC0 INTMASK bit 4 (CLKCHANGE_COMPLETE already latched)
  (emit-imm32 0 +emc1+)
  (emit-r32 7 #x100)            ; x7 = EMC1[100h] from broadcast
  (emit-w32 #x104 #xBBBBBBBB)
  (emit-w32 #x0EC (ash 5 16))   ; MR5 -> 01h
  (emit-r32 8 #x0EC)            ; x8 = MR5 data
  (emit-imm32 0 +car+)
  (emit-w32 #x010 #x00000005)   ; CLK_OUT_ENB_L init
  (emit-w32 #x320 #x00000010)   ; SET
  (emit-w32 #x324 #x00000004)   ; CLR
  (emit-r32 9 #x010)            ; x9 = #x00000011
  (emit-w32 #x008 #x00000010)   ; RST_DEVICES_H init
  (emit-w32 #x308 #x00000060)   ; SET
  (emit-w32 #x30C #x00000020)   ; CLR
  (emit-r32 10 #x008)           ; x10 = #x00000050
  (emit-w32 #x080 (ash 1 30))   ; PLLC_BASE ENABLE
  (emit-r32 11 #x080)           ; x11 = PLLC_BASE (LOCK bit 27)
  (emit-w32 #x090 (ash 1 30))   ; PLLM_BASE ENABLE
  (emit-r32 12 #x090)           ; x12 = PLLM_BASE (LOCK bit 27)
  (emit-run-a64)
  (sys.nx.soc::soc-irqs)
  (let ((c0 (aref *ccplex* 0)))
    (check "CCPLEX A57 EMC broadcast propagates to EMC0/EMC1 while channels stay independent"
           (list (aref (isa.a64:a64-x c0) 2)
                 (aref (isa.a64:a64-x c0) 7)
                 (r32 (+ +emc0+ #x104))
                 (r32 (+ +emc1+ #x104)))
           '(#x12345678 #x12345678 #xAAAAAAAA #xBBBBBBBB))
    (check "CCPLEX A57 EMC0/EMC1 MRR, STATUS, and DIG_DLL_STATUS"
           (list (aref (isa.a64:a64-x c0) 3)
                 (aref (isa.a64:a64-x c0) 4)
                 (aref (isa.a64:a64-x c0) 5)
                 (aref (isa.a64:a64-x c0) 6)
                 (aref (isa.a64:a64-x c0) 8))
           '(#x100001 #x00060005 1 #x28000 #x00050001))
    (check "CCPLEX A57 EMC0 CLKCHANGE_COMPLETE asserts GIC SPI 78 and LIC bank 2 bit 14"
           (list (ldb (byte 1 14) (r32 +gicd-ispendr3+))
                 (ldb (byte 1 14) (aref sys.nx.soc::*lic-isr* 2)))
           '(1 1))
    (check "CCPLEX A57 CAR CLK/RST SET/CLR mirrors and PLLC/PLLM LOCK bits"
           (list (aref (isa.a64:a64-x c0) 9)
                 (aref (isa.a64:a64-x c0) 10)
                 (ldb (byte 1 27) (aref (isa.a64:a64-x c0) 11))
                 (ldb (byte 1 27) (aref (isa.a64:a64-x c0) 12)))
           '(#x00000011 #x00000050 1 1)))
  ;; Pass 2: W1C clear EMC0 INTSTATUS bit 4 and verify IRQ deasserts
  (ccplex-reset)
  (setq *soc-cpu* 0 *soc-ns* 0)
  (emit-begin)
  (emit-imm32 0 +emc0+)
  (emit-w32 #x000 #x10)
  (emit-run-a64)
  (sys.nx.soc::soc-irqs)
  (check "CCPLEX A57 EMC0 W1C clears GIC SPI 78 and LIC bank 2 bit 14"
         (list (ldb (byte 1 14) (r32 +gicd-ispendr3+))
               (ldb (byte 1 14) (aref sys.nx.soc::*lic-isr* 2)))
         '(0 0))
  (check "no unmapped SoC accesses" *soc-unmapped* 0))

(test-ccplex-mc-carveout-and-tzdram)
(test-ccplex-mc-smmu-and-irq)
(test-ccplex-emc-and-car)
(format t "nx_ccplex_mc_smmu_emc: all passed~%")
