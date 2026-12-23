;;;; ccplex_rtc_i2c_pmc.lisp - T210 CCPLEX A57 RTC (0x7000E000), I2C5/PWR_I2C PMIC (0x7000D000),
;;;; and PMC (0x7000E400) bringup test: shadow seconds, alarms + GIC SPI 2 / LIC IRQ, MAX77620/MAX77621
;;;; packet transactions + GIC SPI 53 / LIC IRQ, powergate toggle/status, sticky scratch locks, and MAIN_RST.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; UNVERIFIED live boot.

(defpackage :test-nx-ccplex-rtc-i2c-pmc
  (:use :cl :core :lib :dev :dev.soc.tegra :sys.nx :sys.nx.soc :sys.nx.ccplex))
(in-package :test-nx-ccplex-rtc-i2c-pmc)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defconstant +all+   #xFFFFFFFF)
(defconstant +car+   #x60006000)
(defconstant +flow+  #x60007000)
(defconstant +sb+    #x6000C000)
(defconstant +rtc+   #x7000E000)
(defconstant +i2c5+  #x7000D000)
(defconstant +pmc+   #x7000E400)
(defconstant +tzram+ #x7C010000)
(defconstant +gicd-ispendr1+ #x50041204)
(defconstant +gicd-ispendr2+ #x50041208)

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

(defun emit-i2c5-write-reg (addr reg val)
  (emit-w32 #x50 4)
  (emit-w32 #x50 1)
  (emit-w32 #x50 (ash addr 1))
  (emit-w32 #x50 (logior (logand reg #xFF) (ash (logand val #xFF) 8))))

(defun emit-i2c5-read-reg (rd addr reg)
  ;; Repeated-start write of 1-byte register index, then 1-byte read.
  (emit-w32 #x50 4)
  (emit-w32 #x50 0)
  (emit-w32 #x50 (logior (ash addr 1) #x10000))
  (emit-w32 #x50 (logand reg #xFF))
  (emit-w32 #x50 4)
  (emit-w32 #x50 0)
  (emit-w32 #x50 (logior (ash addr 1) #x80000))
  (emit-r32 rd #x54))

(defun test-ccplex-rtc-alarm-irq ()
  (reset-for-a64)
  ;; Pass 1: verify RTC_BUSY RO and arm SEC_ALARM0 (5s), SEC_ALARM1 (8s), MSEC_ALARM0 (2500ms).
  (emit-begin)
  (emit-imm32 0 +rtc+)
  (emit-w32 #x04 #xFFFFFFFF) ; RTC_BUSY is RO
  (emit-r32 2 #x04)          ; x2 = RTC_BUSY (0)
  (emit-w32 #x14 5)          ; SEC_ALARM0 = 5s
  (emit-w32 #x18 8)          ; SEC_ALARM1 = 8s
  (emit-w32 #x1C 2500)       ; MSEC_ALARM0 = 2500ms
  (emit-w32 #x28 #x5)        ; INTR_MASK: SEC_ALARM0 | MSEC_ALARM0
  (emit-run-a64)
  (check "CCPLEX A57 RTC_BUSY ignores writes (RO)"
         (aref (isa.a64:a64-x (aref *ccplex* 0)) 2) 0)
  ;; Advance time to 3.4s: MSEC_ALARM0 fires, SHADOW_SECONDS latches only after ms read.
  (setq *soc-us* 3400000)
  (sys.nx.soc::soc-irqs)
  (ccplex-reset)
  (setq *soc-cpu* 0 *soc-ns* 0)
  (emit-begin)
  (emit-imm32 0 +rtc+)
  (emit-r32 2 #x0C) ; x2 = SHADOW_SECONDS before ms read (0)
  (emit-r32 3 #x10) ; x3 = MILLISECONDS (400), latches seconds
  (emit-r32 4 #x0C) ; x4 = SHADOW_SECONDS after ms read (3)
  (emit-r32 5 #x2C) ; x5 = INTR_STATUS (4 = MSEC_ALARM0)
  (emit-run-a64)
  (let ((c0 (aref *ccplex* 0)))
    (check "CCPLEX A57 RTC ms read returns 400 and latches SHADOW_SECONDS = 3"
           (list (aref (isa.a64:a64-x c0) 2)
                 (aref (isa.a64:a64-x c0) 3)
                 (aref (isa.a64:a64-x c0) 4))
           '(0 400 3))
    (check "CCPLEX A57 RTC MSEC_ALARM0 asserts INTR_STATUS, GIC SPI 2, and LIC bank 0 bit 2"
           (list (aref (isa.a64:a64-x c0) 5)
                 (ldb (byte 1 2) (r32 +gicd-ispendr1+))
                 (ldb (byte 1 2) (aref sys.nx.soc::*lic-isr* 0)))
           '(4 1 1)))
  ;; Pass 3: W1C clear MSEC_ALARM0 and verify IRQ deasserts.
  (ccplex-reset)
  (setq *soc-cpu* 0 *soc-ns* 0)
  (emit-begin)
  (emit-imm32 0 +rtc+)
  (emit-w32 #x2C 4)
  (emit-r32 2 #x2C)
  (emit-run-a64)
  (sys.nx.soc::soc-irqs)
  (check "CCPLEX A57 RTC W1C clears MSEC_ALARM0, GIC SPI 2, and LIC bank 0 bit 2"
         (list (aref (isa.a64:a64-x (aref *ccplex* 0)) 2)
               (ldb (byte 1 2) (r32 +gicd-ispendr1+))
               (ldb (byte 1 2) (aref sys.nx.soc::*lic-isr* 0)))
         '(0 0 0))
  ;; Advance to 5.2s: SEC_ALARM0 fires.
  (setq *soc-us* 5200000)
  (sys.nx.soc::soc-irqs)
  (check "CCPLEX A57 RTC SEC_ALARM0 raises INTR_STATUS bit 0, GIC SPI 2, and LIC bank 0 bit 2"
         (list (r32 (+ +rtc+ #x2C))
               (ldb (byte 1 2) (r32 +gicd-ispendr1+))
               (ldb (byte 1 2) (aref sys.nx.soc::*lic-isr* 0)))
         '(1 1 1)))

(defun test-ccplex-i2c5-pmic ()
  (reset-for-a64)
  ;; Pass 1: enable packet mode + IRQ, read MAX77620 CID4 (3Ch/5Ch -> 35h).
  (emit-begin)
  (emit-imm32 0 +i2c5+)
  (emit-w32 #x00 #xC00) ; packet mode + NEW_MASTER_FSM
  (emit-w32 #x64 #xC0)  ; packet-complete IRQ enable
  (emit-i2c5-read-reg 2 #x3C #x5C)
  (emit-r32 3 #x1C)     ; x3 = PKT_STATUS (NOACK low nibble)
  (emit-r32 4 #x68)     ; x4 = INT_STATUS
  (emit-run-a64)
  (sys.nx.soc::soc-irqs)
  (let ((c0 (aref *ccplex* 0)))
    (check "CCPLEX A57 I2C5 MAX77620 CID4 = 35h with NOACK=0"
           (list (logand (aref (isa.a64:a64-x c0) 2) #xFF)
                 (logand (aref (isa.a64:a64-x c0) 3) #xF))
           '(#x35 0))
    (check "CCPLEX A57 I2C5 packet complete asserts INT_STATUS, GIC SPI 53, and LIC bank 1 bit 21"
           (list (logand (aref (isa.a64:a64-x c0) 4) #xC0)
                 (ldb (byte 1 21) (r32 +gicd-ispendr2+))
                 (ldb (byte 1 21) (aref sys.nx.soc::*lic-isr* 1)))
           '(#xC0 1 1)))
  ;; Pass 2: W1C clear IRQ, write/readback MAX77620 LDO0_CFG2, probe MAX77621 CPU/GPU chip IDs.
  (ccplex-reset)
  (setq *soc-cpu* 0 *soc-ns* 0)
  (emit-begin)
  (emit-imm32 0 +i2c5+)
  (emit-i2c5-write-reg #x3C #x24 #x5A)
  (emit-i2c5-read-reg 2 #x3C #x24) ; x2 = LDO0_CFG2 (5Ah)
  (emit-i2c5-read-reg 3 #x1B #x05) ; x3 = MAX77621 CPU CHIPID1 (21h)
  (emit-i2c5-read-reg 4 #x1C #x06) ; x4 = MAX77621 GPU CHIPID2 (01h)
  (emit-w32 #x68 #xC0)             ; W1C INT_STATUS
  (emit-r32 5 #x68)                ; x5 = INT_STATUS after W1C
  (emit-run-a64)
  (sys.nx.soc::soc-irqs)
  (let ((c0 (aref *ccplex* 0)))
    (check "CCPLEX A57 I2C5 PMIC MAX77620 LDO0_CFG2 and MAX77621 CPU/GPU IDs"
           (list (logand (aref (isa.a64:a64-x c0) 2) #xFF)
                 (logand (aref (isa.a64:a64-x c0) 3) #xFF)
                 (logand (aref (isa.a64:a64-x c0) 4) #xFF))
           '(#x5A #x21 #x01))
    (check "CCPLEX A57 I2C5 W1C clears INT_STATUS, GIC SPI 53, and LIC bank 1 bit 21"
           (list (logand (aref (isa.a64:a64-x c0) 5) #xC0)
                 (ldb (byte 1 21) (r32 +gicd-ispendr2+))
                 (ldb (byte 1 21) (aref sys.nx.soc::*lic-isr* 1)))
           '(0 0 0))))

(defun test-ccplex-pmc-scratch-pwrgate ()
  (reset-for-a64)
  (let ((base-parts (logior 1 (ash 1 14) (ash 1 15)))) ; CRAIL | CE0 | C0NC
    (emit-begin)
    (emit-imm32 0 +pmc+)
    (emit-r32 2 #x38)              ; x2 = PWRGATE_STATUS before toggle
    (emit-w32 #x30 (logior #x100 2)) ; toggle PARTID 2 (VE) ON
    (emit-r32 3 #x30)              ; x3 = PWRGATE_TOGGLE after START self-clear
    (emit-r32 4 #x38)              ; x4 = PWRGATE_STATUS with bit 2 set
    ;; SECURE_SCRATCH0/1 (B0h, B4h) + sticky SEC_DISABLE write-lock, bit 4
    (emit-w32 #xB0 #x11223344)
    (emit-w32 #xB4 #x55667788)
    (emit-w32 #x04 #x10)           ; lock SECURE_SCRATCH0
    (emit-w32 #x04 0)              ; attempt clear (sticky-1)
    (emit-w32 #xB0 #xAABBCCDD)     ; ignored while locked
    (emit-w32 #xB4 #x99AABBCC)     ; sibling still writable
    (emit-r32 5 #x04)              ; x5 = SEC_DISABLE (#x10)
    (emit-r32 6 #xB0)              ; x6 = SECURE_SCRATCH0 (#x11223344)
    (emit-r32 7 #xB4)              ; x7 = SECURE_SCRATCH1 (#x99AABBCC)
    ;; SECURE_SCRATCH8 (300h) + SEC_DISABLE2 write-lock then read-lock
    (emit-w32 #x300 #xCAFEBABE)
    (emit-w32 #x2C4 1)             ; write-lock
    (emit-w32 #x300 #xDEADC0DE)    ; ignored
    (emit-r32 8 #x300)             ; x8 = #xCAFEBABE
    (emit-w32 #x2C4 2)             ; read-lock
    (emit-w32 #x2C4 0)             ; attempt clear (sticky-1)
    (emit-r32 9 #x2C4)             ; x9 = 3
    (emit-r32 10 #x300)            ; x10 = 0 (masked)
    ;; Request MAIN_RST via PMC_CNTRL bit 4
    (emit-w32 #x00 #x10)
    (emit-run-a64)
    (let ((c0 (aref *ccplex* 0)))
      (check "CCPLEX A57 PMC PWRGATE_TOGGLE self-clears and updates PWRGATE_STATUS"
             (list (aref (isa.a64:a64-x c0) 2)
                   (logand (aref (isa.a64:a64-x c0) 3) #x100)
                   (aref (isa.a64:a64-x c0) 4))
             (list base-parts 0 (logior base-parts (ash 1 2))))
      (check "CCPLEX A57 PMC SEC_DISABLE sticky-locks SECURE_SCRATCH0 while SECURE_SCRATCH1 stays writable"
             (list (aref (isa.a64:a64-x c0) 5)
                   (aref (isa.a64:a64-x c0) 6)
                   (aref (isa.a64:a64-x c0) 7))
             '(#x10 #x11223344 #x99AABBCC))
      (check "CCPLEX A57 PMC SEC_DISABLE2 write-locks then read-locks SECURE_SCRATCH8"
             (list (aref (isa.a64:a64-x c0) 8)
                   (aref (isa.a64:a64-x c0) 9)
                   (aref (isa.a64:a64-x c0) 10))
             '(#xCAFEBABE 3 0))
      (check "CCPLEX A57 PMC_CNTRL MAIN_RST sets *soc-pmc-reset-req*"
             *soc-pmc-reset-req* 1)))
  (check "no unmapped SoC accesses" *soc-unmapped* 0))

(test-ccplex-rtc-alarm-irq)
(test-ccplex-i2c5-pmic)
(test-ccplex-pmc-scratch-pwrgate)
(format t "nx_ccplex_rtc_i2c_pmc: all passed~%")
