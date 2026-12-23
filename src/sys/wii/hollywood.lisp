;;;; hollywood.lisp - Hollywood registers, Broadway boot setup, IPC and minimal IOS HLE for the Wii.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after src/sys/gc (XSPE_MACHINE_BASE), defining again the hooks
;;;; left in bus.lisp and dol.lisp (HW-RESET, HW-READ32, HW-WRITE32,
;;;; DOL-BOOT-MORE).
;;;;
;;;; From [DOLPHIN] Source/Core/Core/HW/WII_IPC.cpp, HW/Memmap.cpp,
;;;; Boot/Boot_BS2Emu.cpp and IOS/IOS.cpp:
;;;;
;;;;   - MEM2: 64 MiB GDDR3 at physical 10000000h-13FFFFFFh, mapped by
;;;;     Broadway's secondary BATs (HID4[SBE] = 1, IBAT4/DBAT4 90000000h ->
;;;;     10000000h cached, DBAT5 D0000000h -> 10000000h uncached/guarded).
;;;;   - Hollywood registers at physical 0D000000h (mirrored at 0D800000h):
;;;;       000  HW_IPC_PPCMSG   Broadway -> Starlet IPC command physical address
;;;;       004  HW_IPC_PPCCTRL  X1 (0), Y2 (1, W1C), Y1 (2, W1C), X2 (3),
;;;;                            IY1 (4), IY2 (5)
;;;;       008  HW_IPC_ARMMSG   Starlet -> Broadway IPC reply physical address
;;;;       00C  HW_IPC_ARMCTRL  Starlet-side control (read-only mirror)
;;;;       010  HW_TIMER        free-running counter at 243 MHz / 128 (~1.898 MHz); write sets offset
;;;;       014  HW_ALARM        alarm compare register (kept as written)
;;;;       030  HW_PPCIRQFLAG   Hollywood IRQ flags to Broadway (W1C; bit 30 IPC)
;;;;       034  HW_PPCIRQMASK   Hollywood IRQ mask; raises PI +INT-ACR+ (bit 14)
;;;;       038  HW_ARMIRQFLAG, 03C HW_ARMIRQMASK (kept as written)
;;;;       040  HW_ARMFIQMASK  Starlet FIQ mask (kept as written; UNVERIFIED live)
;;;;       044  HW_IOPINTSTS   IOP interrupt status (kept as written; UNVERIFIED live)
;;;;       060  HW_SRNPROT     Starlet/IOP protection (default FFFFFFFFh)
;;;;       064  HW_AHBPROT     AHB access protection (default FFFFFFFFh)
;;;;       070  HW_AIPPROT      IOP/AHB protection (kept as written; UNVERIFIED)
;;;;       088  HW_USBFRCRST   USB force reset (kept as written; UNVERIFIED live)
;;;;       0C0-0DF  HW_GPIOB_* (PPC-accessible GPIO: OUT, DIR, IN, INTLVL,
;;;;                INTFLAG W1C, INTMASK, STRAPS, OWNER; IRQ bit 10; UNVERIFIED live)
;;;;       0E0-0FC  HW_GPIO_* (Starlet GPIO; kept as written, IN masks OUT by DIR)
;;;;       180  HW_SPARE0       spare / VISOLID (kept as written; UNVERIFIED live)
;;;;       184  HW_DIFLAGS      DI/DVD flags (kept as written; UNVERIFIED live)
;;;;       188  HW_SPARE1       spare register 1 (kept as written; UNVERIFIED live)
;;;;       190  HW_CLOCKS       system clocks control (kept as written; UNVERIFIED)
;;;;       194  HW_RESETS       system resets (default FFFFFFFFh)
;;;;       198  HW_COMPAT       compatibility flags (kept as written; UNVERIFIED)
;;;;       1CC  HW_PLLAIEXT     AI PLL extended config (kept as written; UNVERIFIED live)
;;;;       1D0  HW_PLLAI        AI PLL config (kept as written; UNVERIFIED live)
;;;;       214  HW_VERSION      Hollywood revision (00000021h)
;;;;   - Minimal synchronous IOS HLE over IPC (commands 1..7: Open, Close, Read,
;;;;     Write, Seek, Ioctl, Ioctlv) serving /dev/es, /dev/stm/immediate,
;;;;     /dev/stm/eventhook, /dev/fs, /dev/di, /dev/sha and /dev/aes. Unknown
;;;;     paths return IPC_ENOENT (-6); unsupported ioctls return IPC_EINVAL
;;;;     (-1017) and are logged once.

(in-package :sys.gc)

(defconstant +hw-irq-timer+ #x00000001) ; bit 0 of HW_PPCIRQFLAG/MASK: timer alarm (UNVERIFIED live)
(defconstant +hw-irq-nand+  #x00000002) ; bit 1 of HW_PPCIRQFLAG/MASK: NAND complete (UNVERIFIED live)
(defconstant +hw-irq-aes+   #x00000004) ; bit 2 of HW_PPCIRQFLAG/MASK: AES complete (UNVERIFIED live)
(defconstant +hw-irq-di+    #x00040000) ; bit 18 of HW_ARMIRQFLAG/MASK: the disc interface ([WIIBREW] Hollywood/Interrupts)
(defconstant +hw-irq-sha+   #x00000008) ; bit 3 of HW_PPCIRQFLAG/MASK: SHA complete (UNVERIFIED live)
(defconstant +hw-irq-ehci+  #x00000010) ; bit 4 of HW_PPCIRQFLAG/MASK: USB EHCI (UNVERIFIED live)
(defconstant +hw-irq-ohci0+ #x00000020) ; bit 5 of HW_PPCIRQFLAG/MASK: USB OHCI0 (UNVERIFIED live)
(defconstant +hw-irq-ohci1+ #x00000040) ; bit 6 of HW_PPCIRQFLAG/MASK: USB OHCI1 (UNVERIFIED live)
(defconstant +hw-irq-sd0+   #x00000080) ; bit 7 of HW_PPCIRQFLAG/MASK: SDHC0 interrupt (UNVERIFIED live)
(defconstant +hw-irq-sdhc+  #x00000080) ; bit 7 alias: SDHC0 interrupt (UNVERIFIED live)
(defconstant +hw-irq-sd1+   #x00000100) ; bit 8 of HW_PPCIRQFLAG/MASK: SDHC1/Wi-Fi interrupt (UNVERIFIED live)
(defconstant +hw-irq-sdhc1+ #x00000100) ; bit 8 alias: SDHC1/Wi-Fi interrupt (UNVERIFIED live)
(defconstant +hw-irq-gpio+  #x00000400) ; bit 10 of HW_PPCIRQFLAG/MASK: GPIOB interrupt (UNVERIFIED live)
(defconstant +hw-irq-ipc+   #x40000000) ; bit 30 of HW_PPCIRQFLAG/MASK: IPC interrupt
(defconstant +hw-irq-arm-ipc+ #x80000000) ; bit 31 of HW_ARMIRQFLAG/MASK: IPC interrupt, Starlet's side ([MINI] irq.h)
(defconstant +sdhc-caps+    #x010032B2) ; SDHC v1.0 capabilities (UNVERIFIED live)
(defconstant +hw-sdhc-data-size+ 8192)  ; 16 * 512B sectors per channel (UNVERIFIED live)
(defconstant +hw-timer-div+ 384)        ; 729 MHz / 384 = 243 MHz / 128 (~1.8984375 MHz)
(defconstant +ios-max-fds+ 32)
(defconstant +ipc-reply-q-size+ 16)

;; IOS device kinds held in *IOS-FD-KIND* (0 = closed)
(defconstant +ios-dev-none+ 0)
(defconstant +ios-dev-es+ 1)
(defconstant +ios-dev-stm+ 2)
(defconstant +ios-dev-fs+ 3)
(defconstant +ios-dev-di+ 4)
(defconstant +ios-dev-sha+ 5)
(defconstant +ios-dev-aes+ 6)
(defconstant +ios-dev-nand-file+ 7)
(defconstant +ios-dev-bt-usb+ 8)
(defconstant +ios-dev-stm-ev+ 9)
(defconstant +ios-dev-ncd+ 10)
(defconstant +ios-dev-kd+ 11)
(defconstant +ios-dev-so+ 12)
(defconstant +ios-dev-sdio+ 13)
(defconstant +ios-dev-usbv5+ 14)
(defconstant +ios-dev-oh0+ 15)
(defconstant +ios-dev-ssl+ 16)
(defconstant +ios-dev-wd+ 17)
(defconstant +ios-dev-kbd+ 18)
(defconstant +ios-dev-kd-time+ 19)

(defconstant +hw-nand-page-size+ 2048)
(defconstant +hw-nand-spare-page-size+ 64)
(defconstant +hw-nand-data-size+ 131072) ; 64 pages * 2048B (1 erase block)
(defconstant +hw-nand-spare-size+ 4096)  ; 64 pages * 64B spare/ECC
(defconstant +hw-gpio-eep-cs+   #x00000400) ; HW_GPIO bit 10: SEEPROM CS
(defconstant +hw-gpio-eep-clk+  #x00000800) ; HW_GPIO bit 11: SEEPROM CLK
(defconstant +hw-gpio-eep-mosi+ #x00001000) ; HW_GPIO bit 12: SEEPROM MOSI (DI)
(defconstant +hw-gpio-eep-miso+ #x00002000) ; HW_GPIO bit 13: SEEPROM MISO (DO)
(defconstant +hw-seeprom-words+ 128)        ; 93C56: 128 x 16-bit = 256 bytes

(declaim (type u8 *starlet-ipc-lle*
               *hw-seeprom-state* *hw-seeprom-bits* *hw-seeprom-clk*
               *hw-seeprom-miso* *hw-seeprom-ewen*)
         (type u32 *ipc-ppcmsg* *ipc-ppcctrl* *ipc-armmsg* *ipc-armctrl*
               *hw-timer-off* *hw-alarm* *hw-alarm-armed* *hw-ppc-irq-flag* *hw-ppc-irq-mask*
               *hw-arm-irq-flag* *hw-arm-irq-mask* *hw-arm-fiq-mask* *hw-iop-int-sts*
               *hw-srnprot* *hw-ahbprot* *hw-aipprot* *hw-usb-frc-rst* *hw-gpiob-ext-in*
               *hw-seeprom-cmd* *hw-seeprom-addr* *hw-seeprom-data*
               *hw-spare0* *hw-di-flags* *hw-spare1* *hw-clocks* *hw-resets* *hw-compat*
               *hw-pll-ai-ext* *hw-pll-ai*
               *hw-boot0* *hw-otp-cmd* *hw-otp-data*
               *hw-nand-ctrl* *hw-nand-conf* *hw-nand-addr0* *hw-nand-addr1*
               *hw-nand-databuf* *hw-nand-eccbuf*
               *hw-aes-ctrl* *hw-aes-src* *hw-aes-dst*
               *hw-sha-ctrl* *hw-sha-src*
               *hw-ehci-cmd* *hw-ehci-sts* *hw-ehci-intr* *hw-ehci-frindex*
               *hw-ehci-pbase* *hw-ehci-abase* *hw-ehci-cfgflag*
               *ipc-requests* *ios-said*
               *ipc-reply-head* *ipc-reply-tail* *ipc-reply-count*
               *stm-led-mode* *stm-led-flash* *stm-vi-dim*
               *stm-eh-pending* *stm-eh-req* *stm-eh-cmd*)
         (type (simple-array u8 (16)) *hw-aes-key* *hw-aes-iv*
               *hw-aes-cur-iv* *hw-aes-save-key* *hw-aes-save-iv*)
         (type (simple-array u32 (2)) *hw-ohci-ctrl* *hw-ohci-cmdsts*
               *hw-ohci-intsts* *hw-ohci-intena* *hw-ohci-hcca*
               *hw-ohci-fminterval* *hw-ohci-rhstatus*)
         (type (simple-array u32 (4)) *hw-ehci-portsc* *hw-ohci-rhport*)
         (type (simple-array u32 (5)) *hw-sha-h*)
         (type (simple-array u32 (16)) *hw-gpio* *ipc-reply-q* *ipc-reply-cmd-q* *ipc-reply-res-q*)
         (type (simple-array u32 (32)) *hw-sdhc* *hw-otp*)
         (type (simple-array u32 (256)) *hw-mem-ddr*)
         (type (simple-array u8 (32)) *ios-fd-kind* *ios-fd-mode*)
         (type (simple-array u32 (32)) *ios-fd-slot* *ios-fd-pos*)
         (type (simple-array u8 (131072)) *hw-nand-data*)
         (type (simple-array u8 (16384)) *hw-sdhc-data*)
         (type (simple-array u8 (4096)) *hw-nand-spare*)
         (type (simple-array u16 (128)) *hw-seeprom*))

(defparameter *starlet-ipc-lle* 0)
(defparameter *ipc-ppcmsg* 0)
(defparameter *ipc-ppcctrl* 0)
(defparameter *ipc-armmsg* 0)
(defparameter *ipc-armctrl* 0)
(defparameter *hw-timer-off* 0)
(defparameter *hw-alarm* 0)
(defparameter *hw-alarm-armed* 0)
(defparameter *hw-ppc-irq-flag* 0)
(defparameter *hw-ppc-irq-mask* 0)
(defparameter *hw-arm-irq-flag* 0)
(defparameter *hw-arm-irq-mask* 0)
(defparameter *hw-arm-fiq-mask* 0)
(defparameter *hw-iop-int-sts* 0)
(defparameter *hw-srnprot* #xFFFFFFFF)
(defparameter *hw-ahbprot* #xFFFFFFFF)
(defparameter *hw-aipprot* 0)
(defparameter *hw-usb-frc-rst* 0)
(defparameter *hw-gpiob-ext-in* 0)
(defparameter *hw-seeprom-state* 0)
(defparameter *hw-seeprom-bits* 0)
(defparameter *hw-seeprom-clk* 0)
(defparameter *hw-seeprom-miso* 0)
(defparameter *hw-seeprom-ewen* 0)
(defparameter *hw-seeprom-cmd* 0)
(defparameter *hw-seeprom-addr* 0)
(defparameter *hw-seeprom-data* 0)
(defparameter *hw-seeprom* (make-array 128 :element-type 'u16 :initial-element 0))
(defparameter *hw-spare0* 0)
(defparameter *hw-di-flags* 0)
(defparameter *hw-spare1* 0)
(defparameter *hw-clocks* 0)
(defparameter *hw-resets* #xFFFFFFFF)
(defparameter *hw-compat* 0)
(defparameter *hw-pll-ai-ext* 0)
(defparameter *hw-pll-ai* 0)
(defparameter *hw-boot0* 0)
(defparameter *hw-otp-cmd* 0)
(defparameter *hw-otp-data* 0)
(defparameter *hw-nand-ctrl* 0)
(defparameter *hw-nand-conf* 0)
(defparameter *hw-nand-addr0* 0)
(defparameter *hw-nand-addr1* 0)
(defparameter *hw-nand-databuf* 0)
(defparameter *hw-nand-eccbuf* 0)
(defparameter *hw-nand-data* (make-array 131072 :element-type 'u8 :initial-element #xFF))
(defparameter *hw-nand-spare* (make-array 4096 :element-type 'u8 :initial-element #xFF))
(defparameter *hw-aes-ctrl* 0)
(defparameter *hw-aes-src* 0)
(defparameter *hw-aes-dst* 0)
(defparameter *hw-sha-ctrl* 0)
(defparameter *hw-sha-src* 0)
(defparameter *hw-ehci-cmd* 0)
(defparameter *hw-ehci-sts* 0)
(defparameter *hw-ehci-intr* 0)
(defparameter *hw-ehci-frindex* 0)
(defparameter *hw-ehci-pbase* 0)
(defparameter *hw-ehci-abase* 0)
(defparameter *hw-ehci-cfgflag* 0)
(defparameter *hw-ehci-portsc* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *hw-ohci-ctrl* (make-array 2 :element-type 'u32 :initial-element 0))
(defparameter *hw-ohci-cmdsts* (make-array 2 :element-type 'u32 :initial-element 0))
(defparameter *hw-ohci-intsts* (make-array 2 :element-type 'u32 :initial-element 0))
(defparameter *hw-ohci-intena* (make-array 2 :element-type 'u32 :initial-element 0))
(defparameter *hw-ohci-hcca* (make-array 2 :element-type 'u32 :initial-element 0))
(defparameter *hw-ohci-fminterval* (make-array 2 :element-type 'u32 :initial-element 0))
(defparameter *hw-ohci-rhstatus* (make-array 2 :element-type 'u32 :initial-element 0))
(defparameter *hw-ohci-rhport* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *hw-aes-key* (make-array 16 :element-type 'u8 :initial-element 0))
(defparameter *hw-aes-iv* (make-array 16 :element-type 'u8 :initial-element 0))
(defparameter *hw-aes-cur-iv* (make-array 16 :element-type 'u8 :initial-element 0))
(defparameter *hw-aes-save-key* (make-array 16 :element-type 'u8 :initial-element 0))
(defparameter *hw-aes-save-iv* (make-array 16 :element-type 'u8 :initial-element 0))
(defparameter *hw-sha-h* (make-array 5 :element-type 'u32 :initial-element 0))
(defparameter *ipc-requests* 0)
(defparameter *ios-said* 0)
(defparameter *ipc-reply-head* 0)
(defparameter *ipc-reply-tail* 0)
(defparameter *ipc-reply-count* 0)
(defparameter *stm-led-mode* 0)
(defparameter *stm-led-flash* 0)
(defparameter *stm-vi-dim* 0)
(defparameter *stm-eh-pending* 0)
(defparameter *stm-eh-req* 0)
(defparameter *stm-eh-cmd* 0)
(defparameter *hw-gpio* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *hw-sdhc* (make-array 32 :element-type 'u32 :initial-element 0))
(defparameter *hw-sdhc-data* (make-array 16384 :element-type 'u8 :initial-element 0))
(defparameter *hw-otp* (make-array 32 :element-type 'u32 :initial-element 0))
(defparameter *hw-mem-ddr* (make-array 256 :element-type 'u32 :initial-element 0))
(defparameter *ipc-reply-q* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *ipc-reply-cmd-q* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *ipc-reply-res-q* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *ios-fd-kind* (make-array 32 :element-type 'u8 :initial-element 0))
(defparameter *ios-fd-mode* (make-array 32 :element-type 'u8 :initial-element 0))
(defparameter *ios-fd-slot* (make-array 32 :element-type 'u32 :initial-element 0))
(defparameter *ios-fd-pos* (make-array 32 :element-type 'u32 :initial-element 0))

(defun hw-update-irqs ()
  "drive PI +INT-ACR+ from HW_PPCIRQFLAG & HW_PPCIRQMASK"
  (pi-set +int-acr+ (if (/= (logand *hw-ppc-irq-flag* *hw-ppc-irq-mask*) 0) 1 0))
  nil)

(defun hw-ehci-update-irq ()
  "drive +HW-IRQ-EHCI+ (bit 4) from EHCI USBSTS & USBINTR (UNVERIFIED live)"
  (if (/= (logand (logand *hw-ehci-sts* #x3F) *hw-ehci-intr*) 0)
      (setq *hw-ppc-irq-flag* (logior *hw-ppc-irq-flag* +hw-irq-ehci+)
            *hw-arm-irq-flag* (logior *hw-arm-irq-flag* +hw-irq-ehci+))
      (setq *hw-ppc-irq-flag* (logandc2 *hw-ppc-irq-flag* +hw-irq-ehci+)
            *hw-arm-irq-flag* (logandc2 *hw-arm-irq-flag* +hw-irq-ehci+)))
  (hw-update-irqs)
  nil)

(defun hw-ohci-update-irq (i)
  "drive +HW-IRQ-OHCI0+/+HW-IRQ-OHCI1+ from OHCI HcInterruptStatus & HcInterruptEnable (gated by MIE bit 31; UNVERIFIED live)"
  (declare (type u32 i))
  (let ((bit (if (= i 0) +hw-irq-ohci0+ +hw-irq-ohci1+))
        (sts (aref *hw-ohci-intsts* i))
        (ena (aref *hw-ohci-intena* i)))
    (declare (type u32 bit sts ena))
    (if (and (logbitp 31 ena) (/= (logand sts ena #x7FFFFFFF) 0))
        (setq *hw-ppc-irq-flag* (logior *hw-ppc-irq-flag* bit)
              *hw-arm-irq-flag* (logior *hw-arm-irq-flag* bit))
        (setq *hw-ppc-irq-flag* (logandc2 *hw-ppc-irq-flag* bit)
              *hw-arm-irq-flag* (logandc2 *hw-arm-irq-flag* bit))))
  (hw-update-irqs)
  nil)

(defun hw-di-irq (on)
  "assert +HW-IRQ-DI+ (bit 2) in *HW-ARM-IRQ-FLAG* when DI raises an interrupt (UNVERIFIED live)"
  (declare (type u8 on))
  (when (= on 1)
    (setq *hw-arm-irq-flag* (logior *hw-arm-irq-flag* +hw-irq-di+)))
  nil)

(defun hw-sdhc-update-irq (ch)
  "drive +HW-IRQ-SD0+ (bit 7) or +HW-IRQ-SD1+ (bit 8) from INT_STATUS & INT_STATUS_EN & INT_SIGNAL_EN (UNVERIFIED live)"
  (declare (type u32 ch))
  (let* ((base (if (= ch 0) 0 16))
         (bit (if (= ch 0) +hw-irq-sd0+ +hw-irq-sd1+))
         (active (logand (aref *hw-sdhc* (+ base 11))
                         (aref *hw-sdhc* (+ base 12))
                         (aref *hw-sdhc* (+ base 13)))))
    (declare (type u32 base bit active))
    (if (/= active 0)
        (setq *hw-ppc-irq-flag* (logior *hw-ppc-irq-flag* bit)
              *hw-arm-irq-flag* (logior *hw-arm-irq-flag* bit))
        (setq *hw-ppc-irq-flag* (logandc2 *hw-ppc-irq-flag* bit)
              *hw-arm-irq-flag* (logandc2 *hw-arm-irq-flag* bit)))
    (hw-update-irqs))
  nil)

(defun hw-sdhc-read32 (ch reg)
  "read 32-bit SDHC0/SDHC1 register REG (000h-FFCh; UNVERIFIED live)"
  (declare (type u32 ch reg))
  (let ((base (if (= ch 0) 0 16)))
    (declare (type u32 base))
    (cond ((= reg #x00) (aref *hw-sdhc* (+ base 0)))
          ((= reg #x04) (aref *hw-sdhc* (+ base 1)))
          ((= reg #x08) (aref *hw-sdhc* (+ base 2)))
          ((= reg #x0C) (aref *hw-sdhc* (+ base 3)))
          ((= reg #x10) (aref *hw-sdhc* (+ base 4)))
          ((= reg #x14) (aref *hw-sdhc* (+ base 5)))
          ((= reg #x18) (aref *hw-sdhc* (+ base 6)))
          ((= reg #x1C) (aref *hw-sdhc* (+ base 7)))
          ((= reg #x24) (aref *hw-sdhc* (+ base 8)))
          ((= reg #x28) (aref *hw-sdhc* (+ base 9)))
          ((= reg #x2C) (aref *hw-sdhc* (+ base 10)))
          ((= reg #x30) (aref *hw-sdhc* (+ base 11)))
          ((= reg #x34) (aref *hw-sdhc* (+ base 12)))
          ((= reg #x38) (aref *hw-sdhc* (+ base 13)))
          ((= reg #x40) +sdhc-caps+)
          ((= reg #xFC) 0)
          (t (io-unknown +dev-hw+ (logior (if (= ch 0) #x70000 #x80000) reg) 32 0 0) 0))))

(defun hw-sdhc-dma (ch v)
  "execute SDHC0/SDHC1 block SDMA transfer for TRANSFER_MODE_COMMAND value V (UNVERIFIED live)"
  (declare (type u32 ch v))
  (let* ((base (if (= ch 0) 0 16))
         (cbase (if (= ch 0) 0 +hw-sdhc-data-size+))
         (sysaddr (aref *hw-sdhc* (+ base 0)))
         (blkreg (aref *hw-sdhc* (+ base 1)))
         (arg (aref *hw-sdhc* (+ base 2)))
         (blksize (logand blkreg #x0FFF))
         (blkcnt (logand (ash blkreg -16) #xFFFF))
         (cnt (if (/= (logand v #x02) 0) blkcnt 1))
         (total (wrap 32 (* blksize cnt)))
         (dir-read (/= (logand v #x10) 0))
         (card-start (logand (ash arg 9) (- +hw-sdhc-data-size+ 1))))
    (declare (type u32 base cbase sysaddr blkreg arg blksize blkcnt cnt total card-start))
    (when (> total 0)
      (dotimes (i total)
        (let ((pa (wrap 32 (+ sysaddr i)))
              (doff (+ cbase (logand (+ card-start i) (- +hw-sdhc-data-size+ 1)))))
          (declare (type u32 pa doff))
          (when (hw-dma-ram-p pa)
            (if dir-read
                (hw-dma-write8 pa (aref *hw-sdhc-data* doff))
                (setf (aref *hw-sdhc-data* doff) (hw-dma-read8 pa))))))
      (setf (aref *hw-sdhc* (+ base 0)) (wrap 32 (+ sysaddr total)))
      (when (/= (logand v #x02) 0)
        (setf (aref *hw-sdhc* (+ base 1)) blksize)))
    ;; Latch TRANSFER_COMPLETE (bit 1) when enabled in INT_STATUS_EN.
    (when (/= (logand (aref *hw-sdhc* (+ base 12)) #x02) 0)
      (setf (aref *hw-sdhc* (+ base 11))
            (logior (aref *hw-sdhc* (+ base 11)) #x02))))
  nil)

(defun hw-sdhc-write32 (ch reg v)
  "write 32-bit SDHC0/SDHC1 register REG (000h-FFCh; UNVERIFIED live)"
  (declare (type u32 ch reg v))
  (let ((base (if (= ch 0) 0 16)))
    (declare (type u32 base))
    (cond ((= reg #x00) (setf (aref *hw-sdhc* (+ base 0)) v))
          ((= reg #x04) (setf (aref *hw-sdhc* (+ base 1)) v))
          ((= reg #x08) (setf (aref *hw-sdhc* (+ base 2)) v))
          ((= reg #x0C)
           (setf (aref *hw-sdhc* (+ base 3)) v)
           (let ((cmd (ldb (byte 6 24) v))
                 (arg (aref *hw-sdhc* (+ base 2))))
             (declare (type u32 cmd arg))
             ;; Populate RESPONSE0..3 (CMD8 SEND_IF_COND echoes voltage/check pattern in R7).
             (setf (aref *hw-sdhc* (+ base 4)) (if (= cmd 8) (logand arg #x0FFF) 0)
                   (aref *hw-sdhc* (+ base 5)) 0
                   (aref *hw-sdhc* (+ base 6)) 0
                   (aref *hw-sdhc* (+ base 7)) 0)
             ;; Latch COMMAND_COMPLETE (bit 0) when enabled in INT_STATUS_EN.
             (when (/= (logand (aref *hw-sdhc* (+ base 12)) #x01) 0)
               (setf (aref *hw-sdhc* (+ base 11))
                     (logior (aref *hw-sdhc* (+ base 11)) #x01)))
             ;; Execute SDMA block transfer when DATA_PRESENT (bit 21) and DMA_EN (bit 0) are set.
             (when (and (/= (logand v #x00200000) 0)
                        (/= (logand v #x00000001) 0))
               (hw-sdhc-dma ch v))
             (hw-sdhc-update-irq ch)))
          ((and (>= reg #x10) (<= reg #x1C)) nil)  ; RESP0..3 are read-only
          ((= reg #x24) nil)                       ; PRESENT_STATE is read-only
          ((= reg #x28) (setf (aref *hw-sdhc* (+ base 9)) v))
          ((= reg #x2C)
           (if (/= (logand v #x01000000) 0)
               (progn
                 (dotimes (i 16) (setf (aref *hw-sdhc* (+ base i)) 0))
                 (hw-sdhc-update-irq ch))
               (let ((nv (logandc2 v #x07000000)))
                 (declare (type u32 nv))
                 (setq nv (if (/= (logand nv #x01) 0)
                              (logior nv #x02)
                              (logandc2 nv #x02)))
                 (setf (aref *hw-sdhc* (+ base 10)) nv))))
          ((= reg #x30)
           (setf (aref *hw-sdhc* (+ base 11)) (logandc2 (aref *hw-sdhc* (+ base 11)) v))
           (hw-sdhc-update-irq ch))
          ((= reg #x34)
           (setf (aref *hw-sdhc* (+ base 12)) v)
           (hw-sdhc-update-irq ch))
          ((= reg #x38)
           (setf (aref *hw-sdhc* (+ base 13)) v)
           (hw-sdhc-update-irq ch))
          ((= reg #x40) nil)                       ; CAPABILITIES is read-only
          ((= reg #xFC) nil)                       ; HOST_VER is read-only
          (t (io-unknown +dev-hw+ (logior (if (= ch 0) #x70000 #x80000) reg) 32 1 v))))
  nil)

(defun hw-gpiob-in ()
  "effective HW_GPIOB_IN: output pins from OUT (0), input pins from *HW-GPIOB-EXT-IN* (UNVERIFIED live)"
  (let ((dir (aref *hw-gpio* 1)))
    (declare (type u32 dir))
    (logior (logand (aref *hw-gpio* 0) dir)
            (logandc2 *hw-gpiob-ext-in* dir))))

(defun hw-gpiob-update-irq ()
  "drive +HW-IRQ-GPIO+ (bit 10) from HW_GPIOB_INTFLAG & HW_GPIOB_INTMASK (UNVERIFIED live)"
  (if (/= (logand (aref *hw-gpio* 4) (aref *hw-gpio* 5)) 0)
      (setq *hw-ppc-irq-flag* (logior *hw-ppc-irq-flag* +hw-irq-gpio+)
            *hw-arm-irq-flag* (logior *hw-arm-irq-flag* +hw-irq-gpio+))
      (setq *hw-ppc-irq-flag* (logandc2 *hw-ppc-irq-flag* +hw-irq-gpio+)
            *hw-arm-irq-flag* (logandc2 *hw-arm-irq-flag* +hw-irq-gpio+)))
  (hw-update-irqs)
  nil)

(defun hw-gpiob-drive (mask val)
  "drive external HW_GPIOB input pins selected by MASK to VAL and latch INTFLAG on matching edges (UNVERIFIED live)"
  (declare (type u32 mask val))
  (let ((old-in (hw-gpiob-in)))
    (declare (type u32 old-in))
    (setq *hw-gpiob-ext-in* (logior (logandc2 *hw-gpiob-ext-in* mask) (logand val mask)))
    (let* ((new-in (hw-gpiob-in))
           (changed (logxor old-in new-in))
           (lvl (aref *hw-gpio* 3))
           (match (logand (lognot (logxor new-in lvl)) #xFFFFFFFF))
           (hit (logand changed match)))
      (declare (type u32 new-in changed lvl match hit))
      (when (/= hit 0)
        (setf (aref *hw-gpio* 4) (logior (aref *hw-gpio* 4) hit))
        (hw-gpiob-update-irq))))
  nil)

(defun hw-set-seeprom-word (idx val)
  "Write 16-bit big-endian word VAL into 93C56 SEEPROM slot IDX (0..127)."
  (declare (type u32 idx) (type u16 val))
  (when (< idx +hw-seeprom-words+)
    (setf (aref *hw-seeprom* idx) val))
  nil)

(defun hw-get-seeprom-word (idx)
  "Read 16-bit word from 93C56 SEEPROM slot IDX (0..127)."
  (declare (type u32 idx))
  (if (< idx +hw-seeprom-words+)
      (aref *hw-seeprom* idx)
      0))

(defun hw-seeprom-step (out)
  "Advance 93C56 256-byte (128 x 16-bit) SEEPROM state machine from HW_GPIO_OUT pins (CS=10, CLK=11, MOSI=12, MISO=13)."
  (declare (type u32 out))
  (let ((cs   (if (/= (logand out +hw-gpio-eep-cs+) 0) 1 0))
        (clk  (if (/= (logand out +hw-gpio-eep-clk+) 0) 1 0))
        (mosi (if (/= (logand out +hw-gpio-eep-mosi+) 0) 1 0)))
    (declare (type u8 cs clk mosi))
    (cond
      ((= cs 0)
       (setq *hw-seeprom-state* 0
             *hw-seeprom-bits* 0
             *hw-seeprom-cmd* 0
             *hw-seeprom-miso* 0))
      ((and (= *hw-seeprom-clk* 0) (= clk 1))
       ;; Rising edge of CLK while CS is asserted
       (cond
         ((= *hw-seeprom-state* 0)
          ;; IDLE: wait for start bit = 1
          (when (= mosi 1)
            (setq *hw-seeprom-state* 1
                  *hw-seeprom-cmd* 1
                  *hw-seeprom-bits* 1
                  *hw-seeprom-miso* 0)))
         ((= *hw-seeprom-state* 1)
          ;; CMD: shift in 2-bit opcode + 7-bit word address (10 bits total including start bit)
          (let ((cmd (logand (logior (ash *hw-seeprom-cmd* 1) mosi) #x3FF))
                (nbits (+ *hw-seeprom-bits* 1)))
            (declare (type u32 cmd nbits))
            (setq *hw-seeprom-cmd* cmd
                  *hw-seeprom-bits* nbits)
            (when (= nbits 10)
              (let ((op (logand (ash cmd -7) 3))
                    (addr (logand cmd #x7F)))
                (declare (type u32 op addr))
                (cond
                  ((= op 2)             ; READ (110 + 7-bit addr)
                   (setq *hw-seeprom-addr* addr
                         *hw-seeprom-data* (aref *hw-seeprom* addr)
                         *hw-seeprom-bits* 16
                         *hw-seeprom-state* 2
                         *hw-seeprom-miso* 0))
                  ((= op 1)             ; WRITE (101 + 7-bit addr)
                   (setq *hw-seeprom-addr* addr
                         *hw-seeprom-data* 0
                         *hw-seeprom-bits* 16
                         *hw-seeprom-state* 3
                         *hw-seeprom-miso* 0))
                  ((= op 0)             ; EWEN (100 11xxxxx) / EWDS (100 00xxxxx)
                   (let ((sub (logand (ash addr -5) 3)))
                     (declare (type u32 sub))
                     (cond ((= sub 3) (setq *hw-seeprom-ewen* 1))
                           ((= sub 0) (setq *hw-seeprom-ewen* 0))))
                   (setq *hw-seeprom-state* 0
                         *hw-seeprom-bits* 0))
                  ((= op 3)             ; ERASE (111 + 7-bit addr)
                   (when (/= *hw-seeprom-ewen* 0)
                     (setf (aref *hw-seeprom* addr) #xFFFF))
                   (setq *hw-seeprom-state* 0
                         *hw-seeprom-bits* 0)))))))
         ((= *hw-seeprom-state* 2)
          ;; READ-OUT: shift out 16-bit big-endian word MSB-first on rising CLK edges
          (setq *hw-seeprom-miso* (if (/= (logand *hw-seeprom-data* #x8000) 0) 1 0)
                *hw-seeprom-data* (logand (ash *hw-seeprom-data* 1) #xFFFF)
                *hw-seeprom-bits* (- *hw-seeprom-bits* 1))
          (when (= *hw-seeprom-bits* 0)
            (setq *hw-seeprom-state* 0)))
         ((= *hw-seeprom-state* 3)
          ;; WRITE-IN: shift in 16-bit big-endian word MSB-first on rising CLK edges
          (setq *hw-seeprom-data* (logand (logior (ash *hw-seeprom-data* 1) mosi) #xFFFF)
                *hw-seeprom-bits* (- *hw-seeprom-bits* 1))
          (when (= *hw-seeprom-bits* 0)
            (when (/= *hw-seeprom-ewen* 0)
              (setf (aref *hw-seeprom* *hw-seeprom-addr*) (logand *hw-seeprom-data* #xFFFF)))
            (setq *hw-seeprom-state* 0
                  *hw-seeprom-miso* 1))))))
    (setq *hw-seeprom-clk* clk))
  nil)

(defun hw-timer-now ()
  "current 32-bit HW_TIMER value (~1.8984375 MHz)"
  (wrap 32 (+ *hw-timer-off* (ash (ppu-timebase) -5))))

(defun hw-check-alarm ()
  "if *HW-ALARM-ARMED* is set and HW_TIMER reached or passed *HW-ALARM* (unsigned), fire +HW-IRQ-TIMER+ once"
  (when (and (/= *hw-alarm-armed* 0)
             (< (wrap 32 (- (hw-timer-now) *hw-alarm*)) #x80000000))
    (setq *hw-ppc-irq-flag* (logior *hw-ppc-irq-flag* +hw-irq-timer+)
          *hw-arm-irq-flag* (logior *hw-arm-irq-flag* +hw-irq-timer+)
          *hw-alarm-armed* 0)
    (hw-update-irqs))
  nil)

(defun hw-ppc-in-reset-p ()
  "true if Broadway is held in reset via HW_RESETS active-low RSTB_CPU (bit 4) or SRSTB_CPU (bit 5)"
  (/= (logand *hw-resets* #x30) #x30))

(defun hw-nand-ram-p (pa)
  "true if PA points to DMA-accessible guest RAM"
  (declare (type u32 pa))
  (hw-dma-ram-p pa))

(defun hw-nand-erase-all ()
  "erase the 64-page NAND backing block (data and spare) to 0xFF"
  (dotimes (i +hw-nand-data-size+)
    (setf (aref *hw-nand-data* i) #xFF))
  (dotimes (i +hw-nand-spare-size+)
    (setf (aref *hw-nand-spare* i) #xFF))
  nil)

(defun hw-nand-read-page (page len ecc-p)
  "DMA up to LEN bytes from NAND PAGE (wrapped mod 64) into *HW-NAND-DATABUF*; write spare to *HW-NAND-ECCBUF* when ECC-P is non-zero or LEN > 2048"
  (declare (type u32 page len ecc-p))
  (let* ((idx (logand page 63))
         (dbase (the u32 (ash idx 11)))
         (sbase (the u32 (ash idx 6)))
         (dlen (if (< len +hw-nand-page-size+) len +hw-nand-page-size+))
         (slen (if (> len +hw-nand-page-size+)
                   (let ((rem (the u32 (- len +hw-nand-page-size+))))
                     (if (< rem +hw-nand-spare-page-size+) rem +hw-nand-spare-page-size+))
                   0)))
    (declare (type u32 idx dbase sbase dlen slen))
    (when (hw-nand-ram-p *hw-nand-databuf*)
      (dotimes (i dlen)
        (let ((pa (wrap 32 (+ *hw-nand-databuf* i))))
          (when (hw-nand-ram-p pa)
            (hw-dma-write8 pa (aref *hw-nand-data* (+ dbase i))))))
      (when (> slen 0)
        (dotimes (i slen)
          (let ((pa (wrap 32 (+ *hw-nand-databuf* +hw-nand-page-size+ i))))
            (when (hw-nand-ram-p pa)
              (hw-dma-write8 pa (aref *hw-nand-spare* (+ sbase i))))))))
    (when (and (or (/= ecc-p 0) (> slen 0))
               (/= *hw-nand-eccbuf* 0)
               (hw-nand-ram-p *hw-nand-eccbuf*))
      (let ((elen (if (> slen 0) slen +hw-nand-spare-page-size+)))
        (declare (type u32 elen))
        (dotimes (i elen)
          (let ((pa (wrap 32 (+ *hw-nand-eccbuf* i))))
            (when (hw-nand-ram-p pa)
              (hw-dma-write8 pa (aref *hw-nand-spare* (+ sbase i)))))))))
  nil)

(defun hw-nand-program-page (page len)
  "DMA up to LEN bytes from *HW-NAND-DATABUF* into NAND PAGE (ANDing bits like real flash)"
  (declare (type u32 page len))
  (let* ((idx (logand page 63))
         (dbase (the u32 (ash idx 11)))
         (sbase (the u32 (ash idx 6)))
         (dlen (if (< len +hw-nand-page-size+) len +hw-nand-page-size+))
         (slen (if (> len +hw-nand-page-size+)
                   (let ((rem (the u32 (- len +hw-nand-page-size+))))
                     (if (< rem +hw-nand-spare-page-size+) rem +hw-nand-spare-page-size+))
                   0)))
    (declare (type u32 idx dbase sbase dlen slen))
    (when (hw-nand-ram-p *hw-nand-databuf*)
      (dotimes (i dlen)
        (let ((pa (wrap 32 (+ *hw-nand-databuf* i))))
          (when (hw-nand-ram-p pa)
            (let ((off (+ dbase i)))
              (setf (aref *hw-nand-data* off)
                    (logand (aref *hw-nand-data* off) (hw-dma-read8 pa)))))))
      (when (> slen 0)
        (dotimes (i slen)
          (let ((pa (wrap 32 (+ *hw-nand-databuf* +hw-nand-page-size+ i))))
            (when (hw-nand-ram-p pa)
              (let ((off (+ sbase i)))
                (setf (aref *hw-nand-spare* off)
                      (logand (aref *hw-nand-spare* off) (hw-dma-read8 pa))))))))))
  nil)

(defun hw-reset ()
  "power-on state of Hollywood registers, IPC reply queue and IOS modules"
  (setq *starlet-ipc-lle* 0
        *ipc-ppcmsg* 0 *ipc-ppcctrl* 0 *ipc-armmsg* 0 *ipc-armctrl* 0
        *hw-timer-off* 0 *hw-alarm* 0 *hw-alarm-armed* 0 *hw-ppc-irq-flag* 0 *hw-ppc-irq-mask* 0
        *hw-arm-irq-flag* 0 *hw-arm-irq-mask* 0
        *hw-arm-fiq-mask* 0 *hw-iop-int-sts* 0
        *hw-srnprot* #xFFFFFFFF *hw-ahbprot* #xFFFFFFFF *hw-aipprot* 0
        *hw-usb-frc-rst* 0 *hw-gpiob-ext-in* 0
        *hw-seeprom-state* 0 *hw-seeprom-bits* 0 *hw-seeprom-clk* 0
        *hw-seeprom-miso* 0 *hw-seeprom-ewen* 0
        *hw-seeprom-cmd* 0 *hw-seeprom-addr* 0 *hw-seeprom-data* 0
        *hw-spare0* 0 *hw-di-flags* 0 *hw-spare1* 0
        *hw-clocks* 0 *hw-resets* #xFFFFFFFF *hw-compat* 0
        *hw-pll-ai-ext* 0 *hw-pll-ai* 0
        *hw-boot0* 0 *hw-otp-cmd* 0 *hw-otp-data* 0
        *hw-nand-ctrl* 0 *hw-nand-conf* 0 *hw-nand-addr0* 0 *hw-nand-addr1* 0
        *hw-nand-databuf* 0 *hw-nand-eccbuf* 0
        *hw-aes-ctrl* 0 *hw-aes-src* 0 *hw-aes-dst* 0
        *hw-sha-ctrl* 0 *hw-sha-src* 0
        *hw-ehci-cmd* 0 *hw-ehci-sts* 0 *hw-ehci-intr* 0 *hw-ehci-frindex* 0
        *hw-ehci-pbase* 0 *hw-ehci-abase* 0 *hw-ehci-cfgflag* 0
        *ipc-requests* 0 *ios-said* 0
        *ipc-reply-head* 0 *ipc-reply-tail* 0 *ipc-reply-count* 0
        *stm-led-mode* 0 *stm-led-flash* 0 *stm-vi-dim* 0
        *stm-eh-pending* 0 *stm-eh-req* 0 *stm-eh-cmd* 0)
  (dotimes (i 16)
    (setf (aref *hw-gpio* i) 0
          (aref *ipc-reply-q* i) 0
          (aref *ipc-reply-cmd-q* i) 0
          (aref *ipc-reply-res-q* i) 0
          (aref *hw-aes-key* i) 0
          (aref *hw-aes-iv* i) 0
          (aref *hw-aes-cur-iv* i) 0))
  (dotimes (i 5)
    (setf (aref *hw-sha-h* i) 0))
  (dotimes (i 2)
    (setf (aref *hw-ohci-ctrl* i) 0
          (aref *hw-ohci-cmdsts* i) 0
          (aref *hw-ohci-intsts* i) 0
          (aref *hw-ohci-intena* i) 0
          (aref *hw-ohci-hcca* i) 0
          (aref *hw-ohci-fminterval* i) 0
          (aref *hw-ohci-rhstatus* i) 0))
  (dotimes (i 4)
    (setf (aref *hw-ehci-portsc* i) 0
          (aref *hw-ohci-rhport* i) 0))
  ;; Deterministic stub OTP contents (word 9 = NG ID #x04030201; UNVERIFIED live)
  (dotimes (i 32)
    (setf (aref *hw-sdhc* i) 0
          (aref *hw-otp* i) (if (= i 9) #x04030201 (wrap 32 (+ #x57494900 i)))))
  (dotimes (i 16384)
    (setf (aref *hw-sdhc-data* i) 0))
  ;; Hollywood MEM2/DDR controller (0D8B4000h-0D8B43FFh; UNVERIFIED live):
  ;; clear all 256 words and mark DDR init/calibration ready at 0D8B4220h & 0D8B4288h.
  (dotimes (i 256)
    (setf (aref *hw-mem-ddr* i) 0))
  (setf (aref *hw-mem-ddr* #x88) 1       ; 0D8B4220h MEM_DDR_INIT ready
        (aref *hw-mem-ddr* #xA2) 1)      ; 0D8B4288h DDR PHY status ready
  (dotimes (i +ios-max-fds+)
    (setf (aref *ios-fd-kind* i) +ios-dev-none+
          (aref *ios-fd-mode* i) 0
          (aref *ios-fd-slot* i) 0
          (aref *ios-fd-pos* i) 0))
  (dotimes (i +hw-seeprom-words+)
    (setf (aref *hw-seeprom* i) 0))
  (hw-nand-erase-all)
  (ios-fs-reset)
  (ios-es-reset)
  (ios-bt-reset)
  (ios-crypto-reset)
  (ios-net-reset)
  (ios-sdio-reset)
  (hw-update-irqs)
  nil)

;;; ---- minimal synchronous IOS HLE over IPC ----------------------------------------------------

;; compare a NUL-terminated ASCII path in physical RAM at PA with literal S (no runtime allocation)
(defmacro ios-path-eq (pa s)
  (let ((a (gensym "PA")))
    `(let ((,a ,pa))
       (declare (type u32 ,a))
       (and ,@(loop for i from 0 below (length s)
                    collect `(= (gc-read8 (+ ,a ,i)) ,(char-code (char s i))))
            (= (gc-read8 (+ ,a ,(length s))) 0)))))

(defun ios-path-dev-p (pa)
  "1 if NUL-terminated path at PA begins with \"/dev/\", else 0"
  (declare (type u32 pa))
  (if (and (= (gc-read8 pa) 47)
           (= (gc-read8 (+ pa 1)) 100)
           (= (gc-read8 (+ pa 2)) 101)
           (= (gc-read8 (+ pa 3)) 118)
           (= (gc-read8 (+ pa 4)) 47))
      1
      0))

(defun ios-classify-path (pa)
  "IOS device kind for the NUL-terminated /dev/* path at physical PA, or +IOS-DEV-NONE+"
  (declare (type u32 pa))
  (cond ((ios-path-eq pa "/dev/es") +ios-dev-es+)
        ((ios-path-eq pa "/dev/stm/immediate") +ios-dev-stm+)
        ((ios-path-eq pa "/dev/stm/eventhook") +ios-dev-stm-ev+)
        ((ios-path-eq pa "/dev/fs") +ios-dev-fs+)
        ((ios-path-eq pa "/dev/di") +ios-dev-di+)
        ((ios-path-eq pa "/dev/sha") +ios-dev-sha+)
        ((ios-path-eq pa "/dev/aes") +ios-dev-aes+)
        ((ios-path-eq pa "/dev/usb/oh1/57e/305") +ios-dev-bt-usb+)
        ((ios-path-eq pa "/dev/net/ncd/manage") +ios-dev-ncd+)
        ((ios-path-eq pa "/dev/net/kd/request") +ios-dev-kd+)
        ((ios-path-eq pa "/dev/net/kd/time") +ios-dev-kd-time+)
        ((ios-path-eq pa "/dev/net/ip/top") +ios-dev-so+)
        ((ios-path-eq pa "/dev/net/ssl") +ios-dev-ssl+)
        ((ios-path-eq pa "/dev/net/wd/command") +ios-dev-wd+)
        ((ios-path-eq pa "/dev/wl0") +ios-dev-wd+)
        ((ios-path-eq pa "/dev/sdio/slot0") +ios-dev-sdio+)
        ((ios-path-eq pa "/dev/usb/ven") +ios-dev-usbv5+)
        ((ios-path-eq pa "/dev/usb/hid") +ios-dev-usbv5+)
        ((ios-path-eq pa "/dev/usb/oh0") +ios-dev-oh0+)
        ((ios-path-eq pa "/dev/usb/oh1") +ios-dev-oh0+)
        ((ios-path-eq pa "/dev/usb/kbd") +ios-dev-kbd+)
        (t +ios-dev-none+)))

(defun ios-alloc-fd (kind slot mode)
  (declare (type u8 kind mode) (type u32 slot))
  (let ((found #xFFFFFFFF))
    (declare (type u32 found))
    (dotimes (i +ios-max-fds+)
      (when (and (= found #xFFFFFFFF) (= (aref *ios-fd-kind* i) +ios-dev-none+))
        (setf (aref *ios-fd-kind* i) kind
              (aref *ios-fd-slot* i) slot
              (aref *ios-fd-pos* i) 0
              (aref *ios-fd-mode* i) mode)
        (setq found i)))
    (if (= found #xFFFFFFFF) +ipc-enoent+ found)))

(defun ios-open (path-pa mode)
  "allocate an IOS file descriptor for PATH-PA -> fd (>= 0), +FS-ENOENT+ or +IPC-ENOENT+"
  (declare (type u32 path-pa mode))
  (if (= (ios-path-dev-p path-pa) 1)
      (let ((kind (ios-classify-path path-pa)))
        (declare (type u8 kind))
        (if (= kind +ios-dev-none+)
            (progn
              (when (= (logand *ios-said* 1) 0)
                (setq *ios-said* (logior *ios-said* 1))
                (say 1 "wii: IOS_OPEN for an unimplemented device at " (hex path-pa 8) " returns IPC_ENOENT (-6)"))
              +ipc-enoent+)
            (let ((slot (if (and (= kind +ios-dev-usbv5+)
                                 (ios-path-eq path-pa "/dev/usb/hid"))
                            1 0)))
              (declare (type u32 slot))
              (when (= kind +ios-dev-usbv5+)
                (ios-usbv5-on-open slot))
              (ios-alloc-fd kind slot (logand mode #xFF)))))
      (if (= (gc-read8 path-pa) 47)
          (let ((slot (ios-fs-open-file path-pa)))
            (declare (type u32 slot))
            (if (= slot #xFFFFFFFF)
                +fs-enoent+
                (ios-alloc-fd +ios-dev-nand-file+ slot (logand mode #xFF))))
          +ipc-enoent+)))

(defun ios-close (fd)
  (declare (type u32 fd))
  (if (and (< fd +ios-max-fds+) (/= (aref *ios-fd-kind* fd) +ios-dev-none+))
      (progn
        (when (= (aref *ios-fd-kind* fd) +ios-dev-stm-ev+)
          (setq *stm-eh-pending* 0 *stm-eh-req* 0 *stm-eh-cmd* 0))
        (when (= (aref *ios-fd-kind* fd) +ios-dev-kbd+) (setq *kbd-wait* 0))
        (setf (aref *ios-fd-kind* fd) +ios-dev-none+
              (aref *ios-fd-slot* fd) 0
              (aref *ios-fd-pos* fd) 0
              (aref *ios-fd-mode* fd) 0)
        0)
      +ipc-einval+))

(defun ios-handle-di-ioctl (ioctl in-pa in-len out-pa out-len)
  "IOS_IOCTL handler for /dev/di (returns 1 on success, 2 on drive error)"
  (declare (type u32 ioctl in-pa in-len out-pa out-len))
  (case ioctl
    (#x12                               ; DVDLowInquiry
     (if (or (= out-pa 0) (< out-len 32))
         +ipc-einval+
         (progn
           (dotimes (i 8) (gc-write32 (+ out-pa (* 4 i)) 0))
           (gc-write32 out-pa #x00000002)
           (gc-write32 (+ out-pa 4) #x20080714)
           1)))
    (#x70                               ; DVDLowReadDiskID
     (cond ((or (= out-pa 0) (< out-len 32))
            +ipc-einval+)
           ((and (di-disc-present-p) (= (di-dma-read 0 out-pa 32) 0))
            (setq *di-error* +di-err-none+) 1)
           (t
            (setq *di-error* +di-err-out-of-range+) 2)))
    (#x71                               ; DVDLowRead (decrypted from open Wii partition)
     (if (and (/= in-pa 0) (>= in-len 12) (/= out-pa 0))
         (let* ((n (gc-read32 (+ in-pa 4)))
                (log-off (ash (the u64 (gc-read32 (+ in-pa 8))) 2)))
           (declare (type u32 n) (type u64 log-off))
           (if (and (<= n out-len) (= (wii-part-dma-read log-off out-pa n) 0))
               (progn (setq *di-error* +di-err-none+) 1)
               (progn (setq *di-error* +di-err-out-of-range+) 2)))
         +ipc-einval+))
    (#x79                               ; DVDLowWaitForCoverClose
     (if (di-disc-present-p) 1 +ipc-pending+))
    (#x7A                               ; DVDLowGetCoverRegister
     (if (or (= out-pa 0) (< out-len 4))
         +ipc-einval+
         (progn
           (gc-write32 out-pa (aref *di-regs* 1))
           1)))
    (#x7B                               ; DVDLowPrepareCoverRegister (no-op; UNVERIFIED)
     1)
    (#x7E                               ; DVDLowReadBCA (UNVERIFIED)
     (if (or (= out-pa 0) (< out-len 64))
         +ipc-einval+
         (progn
           (dotimes (i 16) (gc-write32 (+ out-pa (* 4 i)) 0))
           (gc-write8 (+ out-pa 55) 1)
           1)))
    (#x85                               ; DVDLowSetSpinupFlag (no-op; UNVERIFIED)
     1)
    (#x86                               ; DVDLowClearCoverInterrupt
     (setf (aref *di-regs* 1) (logandc2 (aref *di-regs* 1) +di-cvr-int+))
     (di-update-irq)
     1)
    (#x88                               ; DVDLowGetCoverStatus (2 = disc inserted, 1 = open)
     (if (or (= out-pa 0) (< out-len 4))
         +ipc-einval+
         (progn
           (gc-write32 out-pa (if (di-disc-present-p) 2 1))
           1)))
    (#x89                               ; DVDLowResetNotify (no-op; UNVERIFIED)
     1)
    (#x8A                               ; DVDLowReset
     (setq *di-error* +di-err-none+)
     1)
    (#x8C                               ; DVDLowClosePartition
     (setq *wii-part-open* 0 *di-sec-cache* #xFFFFFFFF)
     1)
    (#x8D                               ; DVDLowUnencryptedRead (raw disc read)
     (if (and (/= in-pa 0) (>= in-len 12) (/= out-pa 0))
         (let* ((n (gc-read32 (+ in-pa 4)))
                (disc-off (ash (the u64 (gc-read32 (+ in-pa 8))) 2)))
           (declare (type u32 n) (type u64 disc-off))
           (if (and (<= n out-len) (= (di-dma-read disc-off out-pa n) 0))
               (progn (setq *di-error* +di-err-none+) 1)
               (progn (setq *di-error* +di-err-out-of-range+) 2)))
         +ipc-einval+))
    (#x8E                               ; DVDLowEnableDVDVideo (no-op; UNVERIFIED)
     1)
    (#x95                               ; DVDLowGetStatusRegister
     (if (or (= out-pa 0) (< out-len 4))
         +ipc-einval+
         (progn
           (gc-write32 out-pa (aref *di-regs* 0))
           1)))
    (#x96                               ; DVDLowGetControlRegister
     (if (or (= out-pa 0) (< out-len 4))
         +ipc-einval+
         (progn
           (gc-write32 out-pa (aref *di-regs* 7))
           1)))
    (#xA4                               ; DVDLowSetMaximumRotation (no-op)
     1)
    (#xAB                               ; DVDLowSeek
     (if (and (di-disc-present-p) (/= in-pa 0) (>= in-len 8)
              (<= (ash (the u64 (gc-read32 (+ in-pa 4))) 2) *di-size*))
         (progn (setq *di-error* +di-err-none+) 1)
         (progn (setq *di-error* +di-err-out-of-range+) 2)))
    (#xDA                               ; DVDLowReadDiskBca
     (if (or (= out-pa 0) (< out-len 64))
         +ipc-einval+
         (progn
           (dotimes (i 16) (gc-write32 (+ out-pa (* 4 i)) 0))
           (gc-write8 (+ out-pa 55) 1)
           1)))
    (#xE0                               ; DVDLowRequestError
     (if (or (= out-pa 0) (< out-len 4))
         +ipc-einval+
         (progn
           (gc-write32 out-pa *di-error*)
           (setq *di-error* +di-err-none+)
           1)))
    (#xE3                               ; DVDLowStopMotor
     1)
    (#xE4                               ; DVDLowAudioBufferConfig (no-op; UNVERIFIED)
     1)
    (t
     (when (= (logand *ios-said* 2) 0)
       (setq *ios-said* (logior *ios-said* 2))
       (say 1 "wii: /dev/di IOS_IOCTL " (hex ioctl 4) " is not implemented"))
     +ipc-einval+)))

(defun ios-stm-ioctl (ioctl in-pa in-len out-pa out-len)
  "IOS_IOCTL handler for /dev/stm/immediate (power, LED, VI dimming, eventhook release; UNVERIFIED)"
  (declare (type u32 ioctl in-pa in-len out-pa out-len))
  (if (and (> out-len 0) (or (= out-pa 0) (< out-len 4)))
      +ipc-einval+
      (case ioctl
        ((#x2001 #x2002 #x2003 #x2004)  ; HOTRESET, HOTRESET_FOR_SHUTDOWN, SHUTDOWN_TO_SBY/IDL
         (when (and (/= out-pa 0) (>= out-len 4)) (gc-write32 out-pa 0))
         0)
        ((#x2005 #x6002)                ; IOCTL_STM_SET_LEDMODE / IOCTL_STM_LEDMODE
         (if (or (= in-pa 0) (< in-len 4))
             +ipc-einval+
             (progn
               (setq *stm-led-mode* (gc-read32 in-pa))
               (when (and (/= out-pa 0) (>= out-len 4)) (gc-write32 out-pa 0))
               0)))
        (#x3001                         ; IOCTL_STM_GET_IDLEMODE
         (if (or (= out-pa 0) (< out-len 4))
             +ipc-einval+
             (progn (gc-write32 out-pa 0) 0)))
        (#x3002                         ; IOCTL_STM_RELEASE_EH
         (when (= *stm-eh-pending* 1)
           (setq *stm-eh-pending* 2))
         (when (and (/= out-pa 0) (>= out-len 4)) (gc-write32 out-pa 0))
         0)
        (#x5001                         ; IOCTL_STM_VIDIMMING
         (if (or (= in-pa 0) (< in-len 4))
             +ipc-einval+
             (progn
               (setq *stm-vi-dim* (gc-read32 in-pa))
               (when (and (/= out-pa 0) (>= out-len 4)) (gc-write32 out-pa 0))
               0)))
        (#x5002                         ; IOCTL_STM_GET_VIDIMMING
         (if (or (= out-pa 0) (< out-len 4))
             +ipc-einval+
             (progn (gc-write32 out-pa *stm-vi-dim*) 0)))
        (#x6001                         ; IOCTL_STM_LEDFLASH
         (if (or (= in-pa 0) (< in-len 4))
             +ipc-einval+
             (progn
               (setq *stm-led-flash* (gc-read32 in-pa))
               (when (and (/= out-pa 0) (>= out-len 4)) (gc-write32 out-pa 0))
               0)))
        (#x7001                         ; IOCTL_STM_READVER
         (if (or (= out-pa 0) (< out-len 4))
             +ipc-einval+
             (progn (gc-write32 out-pa 0) 0)))
        (t
         (when (and (/= out-pa 0) (>= out-len 4)) (gc-write32 out-pa 0))
         0))))

(defun ios-handle-ioctl (req-pa fd kind ioctl in-pa in-len out-pa out-len)
  "IOS_IOCTL handler for device KIND"
  (declare (type u32 req-pa fd ioctl in-pa in-len out-pa out-len) (type u8 kind))
  (case kind
    (2                                  ; /dev/stm/immediate
     (ios-stm-ioctl ioctl in-pa in-len out-pa out-len))
    (3                                  ; /dev/fs
     (ios-fs-ioctl ioctl in-pa in-len out-pa out-len))
    (4                                  ; /dev/di
     (ios-handle-di-ioctl ioctl in-pa in-len out-pa out-len))
    (7                                  ; virtual NAND file FD
     (ios-fs-file-ioctl (aref *ios-fd-slot* fd) (aref *ios-fd-pos* fd) ioctl out-pa out-len))
    (9                                  ; /dev/stm/eventhook
     (cond ((and (> out-len 0) (or (= out-pa 0) (< out-len 4)))
            +ipc-einval+)
           ((= ioctl #x1000)
            (if (/= *stm-eh-pending* 0)
                +ipc-einval+
                (progn
                  (setq *stm-eh-pending* 1 *stm-eh-req* req-pa *stm-eh-cmd* (gc-read32 req-pa))
                  +ipc-pending+)))
           (t
            (when (and (/= out-pa 0) (>= out-len 4)) (gc-write32 out-pa 0))
            0)))
    (11                                 ; /dev/net/kd/request
     (ios-kd-ioctl ioctl in-pa in-len out-pa out-len))
    (12                                 ; /dev/net/ip/top
     (ios-so-ioctl ioctl in-pa in-len out-pa out-len))
    (13                                 ; /dev/sdio/slot0
     (ios-sdio-ioctl ioctl in-pa in-len out-pa out-len))
    (14                                 ; /dev/usb/ven, /dev/usb/hid
     (ios-usbv5-ioctl (aref *ios-fd-slot* fd) ioctl out-pa out-len))
    (15                                 ; /dev/usb/oh0
     (ios-usb-oh0-ioctl ioctl out-pa out-len))
    (17                                 ; /dev/net/wd/command
     (ios-wd-ioctl ioctl in-pa in-len out-pa out-len))
    (18                                 ; /dev/usb/kbd
     (ios-kbd-ioctl req-pa ioctl in-pa in-len out-pa out-len))
    (19                                 ; /dev/net/kd/time
     (ios-kd-time-ioctl ioctl in-pa in-len out-pa out-len))
    (t
     (when (= (logand *ios-said* 2) 0)
       (setq *ios-said* (logior *ios-said* 2))
       (say 1 "wii: IOS_IOCTL " (hex ioctl 4) " on device kind " (udec kind) " is not implemented"))
     +ipc-einval+)))

(defun ios-handle-di-ioctlv (ioctl in-cnt out-cnt vec-pa)
  "IOS_IOCTLV handler for /dev/di (DVDLowOpenPartition)"
  (declare (type u32 ioctl in-cnt out-cnt vec-pa))
  (if (or (> in-cnt 32)
          (> out-cnt 32)
          (and (= vec-pa 0) (or (> in-cnt 0) (> out-cnt 0))))
      #x80                              ; DI::BadArgument (128)
      (if (and (= ioctl #x8B) (> in-cnt 0))  ; DVDLowOpenPartition
          (let* ((in0-pa (gc-read32 vec-pa))
                 (in0-len (gc-read32 (+ vec-pa 4)))
                 (out0-off (* 8 in-cnt))
                 (out0-pa (if (> out-cnt 0) (gc-read32 (+ vec-pa out0-off)) 0))
                 (out0-len (if (> out-cnt 0) (gc-read32 (+ vec-pa out0-off 4)) 0)))
            (declare (type u32 in0-pa in0-len out0-off out0-pa out0-len))
            (if (and (/= in0-pa 0) (>= in0-len 8))
                (let ((part-off (ash (the u64 (gc-read32 (+ in0-pa 4))) 2)))
                  (declare (type u64 part-off))
                  (if (= (wii-open-partition part-off) 0)
                      (progn
                        (ios-es-sync-disc-title)
                        (when (and (> out-cnt 0) (/= out0-pa 0) (> out0-len 0) (> *wii-part-tmd-size* 0))
                          (let ((n (min out0-len *wii-part-tmd-size*)))
                            (declare (type u32 n))
                            (di-dma-read *wii-part-tmd-off* out0-pa n)))
                        (when (> out-cnt 1)
                          (let* ((out1-off (* 8 (+ in-cnt 1)))
                                 (out1-pa (gc-read32 (+ vec-pa out1-off)))
                                 (out1-len (gc-read32 (+ vec-pa out1-off 4))))
                            (declare (type u32 out1-off out1-pa out1-len))
                            (when (and (/= out1-pa 0) (>= out1-len 4))
                              (gc-write32 out1-pa 0))))
                        (setq *di-error* +di-err-none+)
                        1)
                      (progn
                        (setq *di-error* +di-err-out-of-range+)
                        2)))
                +ipc-einval+))
          (progn
            (when (= (logand *ios-said* 4) 0)
              (setq *ios-said* (logior *ios-said* 4))
              (say 1 "wii: /dev/di IOS_IOCTLV " (hex ioctl 4) " is not implemented"))
            +ipc-einval+))))

(defun ios-handle-ioctlv (req-pa kind ioctl in-cnt out-cnt vec-pa)
  "IOS_IOCTLV handler for device KIND"
  (declare (type u8 kind) (type u32 req-pa ioctl in-cnt out-cnt vec-pa))
  (case kind
    (1 (ios-es-ioctlv ioctl in-cnt out-cnt vec-pa))
    (3 (ios-fs-ioctlv ioctl in-cnt out-cnt vec-pa))
    (4 (ios-handle-di-ioctlv ioctl in-cnt out-cnt vec-pa))
    (5 (ios-sha-ioctlv ioctl in-cnt out-cnt vec-pa))
    (6 (ios-aes-ioctlv ioctl in-cnt out-cnt vec-pa))
    (8 (ios-bt-ioctlv req-pa ioctl in-cnt out-cnt vec-pa))
    (10 (ios-ncd-ioctlv ioctl in-cnt out-cnt vec-pa))
    (12 (ios-so-ioctlv ioctl in-cnt out-cnt vec-pa))
    (13 (ios-sdio-ioctlv ioctl))
    (14 (ios-usbv5-ioctlv ioctl in-cnt out-cnt vec-pa))
    (15 (ios-usb-oh0-ioctlv ioctl in-cnt out-cnt vec-pa))
    (16 (ios-ssl-ioctlv ioctl in-cnt out-cnt vec-pa))
    (17 (ios-wd-ioctlv ioctl in-cnt out-cnt vec-pa))
    (t
     (when (= (logand *ios-said* 4) 0)
       (setq *ios-said* (logior *ios-said* 4))
       (say 1 "wii: IOS_IOCTLV " (hex ioctl 4) " on device kind " (udec kind) " is not implemented"))
     +ipc-einval+)))

(define-swi-hook-macro defwii-ios
  :abi :ppc32-eabi
  :at #x0D000000
  :selector :imm
  :selector-mask #xFF
  :prefix "WII/IOS-"
  :package :sys.gc
  :cpu-sym nil
  :extra-params ((req-pa u32) (fd u32) (kind u8))
  :arg-type u32
  :return-value t
  :reg-form (lambda (idx) `(gc-read32 (+ req-pa ,(+ 12 (* 4 idx))))))

(defwii-ios 1 "IOS_Open" :ret :i32 :args ((path-pa :addr) (mode :u32))
  (ios-open path-pa mode))

(defwii-ios 2 "IOS_Close" :ret :i32 :args ()
  (ios-close fd))

(defwii-ios 3 "IOS_Read" :ret :i32 :args ((buf :addr) (len :u32))
  (cond ((= kind +ios-dev-nand-file+)
         (let ((n (ios-fs-read (aref *ios-fd-slot* fd) (aref *ios-fd-pos* fd) buf len)))
           (declare (type u32 n))
           (when (< n #x80000000)
             (setf (aref *ios-fd-pos* fd) (+ (aref *ios-fd-pos* fd) n)))
           n))
        ((= kind +ios-dev-kbd+)
         (ios-kbd-read buf len))
        ((/= kind +ios-dev-none+) 0)
        (t +ipc-einval+)))

(defwii-ios 4 "IOS_Write" :ret :i32 :args ((buf :addr) (len :u32))
  (cond ((= kind +ios-dev-nand-file+)
         (let ((n (ios-fs-write (aref *ios-fd-slot* fd) (aref *ios-fd-pos* fd) buf len)))
           (declare (type u32 n))
           (when (< n #x80000000)
             (setf (aref *ios-fd-pos* fd) (+ (aref *ios-fd-pos* fd) n)))
           n))
        ((/= kind +ios-dev-none+) len)
        (t +ipc-einval+)))

(defwii-ios 5 "IOS_Seek" :ret :i32 :args ((where :u32) (whence :u32))
  (cond ((= kind +ios-dev-nand-file+)
         (let ((r (ios-fs-seek (aref *ios-fd-slot* fd) (aref *ios-fd-pos* fd) where whence)))
           (declare (type u32 r))
           (when (< r #x80000000)
             (setf (aref *ios-fd-pos* fd) r))
           r))
        ((/= kind +ios-dev-none+) 0)
        (t +ipc-einval+)))

(defwii-ios 6 "IOS_Ioctl" :ret :i32
  :args ((ioctl :u32) (in-pa :addr) (in-len :u32) (out-pa :addr) (out-len :u32))
  (if (/= kind +ios-dev-none+) (ios-handle-ioctl req-pa fd kind ioctl in-pa in-len out-pa out-len) +ipc-einval+))

(defwii-ios 7 "IOS_Ioctlv" :ret :i32
  :args ((ioctl :u32) (in-cnt :u32) (out-cnt :u32) (vec-pa :addr))
  (if (/= kind +ios-dev-none+) (ios-handle-ioctlv req-pa kind ioctl in-cnt out-cnt vec-pa) +ipc-einval+))

(define-swi-dispatch wii-ios-dispatch
  :abi :ppc32-eabi
  :at #x0D000000
  :mask #xFF
  :cpu-sym nil
  :num-sym cmd
  :num-type u32
  :extra-params ((req-pa u32) (fd u32) (kind u8))
  :return-value t
  :doc "Dispatch Wii Hollywood IOS IPC command CMD (1..7) for command block at physical REQ-PA."
  :otherwise (+ipc-einval+))

(defun ios-dispatch (req-pa)
  "process the 32-byte IOS IPC command block at physical REQ-PA and return its result (or +IPC-PENDING+)"
  (declare (type u32 req-pa))
  (setq *ipc-requests* (+ *ipc-requests* 1))
  (let* ((cmd (gc-read32 req-pa))
         (fd (gc-read32 (+ req-pa 8)))
         (kind (if (< fd +ios-max-fds+) (aref *ios-fd-kind* fd) +ios-dev-none+)))
    (declare (type u32 cmd fd) (type u8 kind))
    (wii-ios-dispatch cmd req-pa fd kind)))

(defun ipc-push-reply (req-pa cmd res)
  "deliver 3-word reply for REQ-PA immediately when Y1=0, or enqueue in *IPC-REPLY-Q* when Y1=1"
  (declare (type u32 req-pa cmd res))
  (if (= (logand *ipc-ppcctrl* #x04) 0)
      (progn
        (ipc-write-reply req-pa cmd res)
        (setq *ipc-armmsg* req-pa
              *ipc-ppcctrl* (logior *ipc-ppcctrl* #x04))
        (when (/= (logand *ipc-ppcctrl* #x10) 0)
          (setq *hw-ppc-irq-flag* (logior *hw-ppc-irq-flag* +hw-irq-ipc+))))
      (when (< *ipc-reply-count* +ipc-reply-q-size+)
        (let ((tail *ipc-reply-tail*))
          (declare (type u32 tail))
          (setf (aref *ipc-reply-q* tail) req-pa
                (aref *ipc-reply-cmd-q* tail) cmd
                (aref *ipc-reply-res-q* tail) res)
          (setq *ipc-reply-tail* (logand (+ tail 1) 15)
                *ipc-reply-count* (+ *ipc-reply-count* 1)))))
  nil)

(defun ipc-pop-next-reply ()
  "deliver the next queued IPC reply if Y1=0 and *IPC-REPLY-Q* is non-empty"
  (when (and (= (logand *ipc-ppcctrl* #x04) 0) (> *ipc-reply-count* 0))
    (let* ((head *ipc-reply-head*)
           (next-pa (aref *ipc-reply-q* head))
           (next-cmd (aref *ipc-reply-cmd-q* head))
           (next-res (aref *ipc-reply-res-q* head)))
      (declare (type u32 head next-pa next-cmd next-res))
      (setq *ipc-reply-head* (logand (+ head 1) 15)
            *ipc-reply-count* (- *ipc-reply-count* 1))
      (ipc-write-reply next-pa next-cmd next-res)
      (setq *ipc-armmsg* next-pa
            *ipc-ppcctrl* (logior *ipc-ppcctrl* #x04))
      (when (/= (logand *ipc-ppcctrl* #x10) 0)
        (setq *hw-ppc-irq-flag* (logior *hw-ppc-irq-flag* +hw-irq-ipc+)))))
  nil)

(defun ios-bt-notify-acl ()
  "deliver deferred BLKMSG IN replies if ACL packets were pushed outside IPC dispatch"
  (let ((any 0))
    (declare (type u8 any))
    (loop while (= (ios-bt-has-ready-acl) 1)
          do (let ((bt-req (ios-bt-complete-acl-req)))
               (declare (type u32 bt-req))
               (ipc-push-reply bt-req (gc-read32 (+ bt-req 8)) (gc-read32 (+ bt-req 4))))
             (setq any 1))
    (when (= any 1)
      (hw-update-irqs)))
  nil)

(defun ios-bt-notify-intr ()
  "deliver deferred INTRMSG replies if HCI events were pushed outside IPC dispatch"
  (let ((any 0))
    (declare (type u8 any))
    (loop while (= (ios-bt-has-ready-intr) 1)
          do (let ((bt-req (ios-bt-complete-intr-req)))
               (declare (type u32 bt-req))
               (ipc-push-reply bt-req (gc-read32 (+ bt-req 8)) (gc-read32 (+ bt-req 4))))
             (setq any 1))
    (when (= any 1)
      (hw-update-irqs)))
  nil)

(defun ios-kbd-notify ()
  "a keyboard's message came: the request that waits for one is answered with it"
  (when (and (/= *kbd-wait* 0) (> *kbd-q-count* 0))
    (let ((req *kbd-wait*))
      (declare (type u32 req))
      (setq *kbd-wait* 0)
      (ios-kbd-read (gc-read32 (+ req 24)) (gc-read32 (+ req 28)))
      (ipc-push-reply req (gc-read32 req) 0)
      (hw-update-irqs)))
  nil)

(defun vi-bt-poll-field ()
  "an input report at the field's end: each field where the program asked for reports without a pause, else only when a
   button changed since the last one"
  (when (and (/= *bt-intr-scid* 0)
             (or (/= *wm-cont* 0)
                 ;; a full ring would drop the report, and the change with it: it goes out once the ring has room
                 (and (< *bt-acl-count* +bt-acl-slots+) (/= (bt-sample-wm-buttons) *wm-buttons*))))
    (ios-bt-push-input-report 0))
  nil)

;;; ---- Hollywood MMIO registers (0D000000h / 0D800000h) ----------------------------------------

(defun hw-aes-fifo-push (arr v)
  "shift 16-byte AES KEY/IV FIFO left by 4 bytes and append big-endian u32 V"
  (declare (type (simple-array u8 (16)) arr) (type u32 v))
  (dotimes (i 12)
    (setf (aref arr i) (aref arr (+ i 4))))
  (setf (aref arr 12) (logand (ash v -24) #xFF)
        (aref arr 13) (logand (ash v -16) #xFF)
        (aref arr 14) (logand (ash v -8) #xFF)
        (aref arr 15) (logand v #xFF))
  nil)

(defun hw-read32 (off)
  "read 32-bit Hollywood register at offset OFF (00000h-00FFCh, 10000h NAND, 20000h AES, 30000h SHA, 40000h EHCI, 50000h/60000h OHCI0/1, 70000h/80000h SDHC)"
  (declare (type u32 off))
  (cond ((= off #x000) *ipc-ppcmsg*)
        ((= off #x004) *ipc-ppcctrl*)
        ((= off #x008) *ipc-armmsg*)
        ((= off #x00C) *ipc-armctrl*)
        ((= off #x010) (hw-check-alarm) (hw-timer-now))
        ((= off #x014) *hw-alarm*)
        ((= off #x030) (hw-check-alarm) *hw-ppc-irq-flag*)
        ((= off #x034) *hw-ppc-irq-mask*)
        ((= off #x038) (hw-check-alarm) *hw-arm-irq-flag*)
        ((= off #x03C) *hw-arm-irq-mask*)
        ((= off #x040) *hw-arm-fiq-mask*)
        ((= off #x044) *hw-iop-int-sts*)
        ((= off #x060) *hw-srnprot*)
        ((= off #x064) *hw-ahbprot*)
        ((= off #x070) *hw-aipprot*)
        ((= off #x088) *hw-usb-frc-rst*)
        ((and (>= off #x0C0) (< off #x100))
         (let ((i (ash (- off #x0C0) -2)))
           (declare (type u32 i))
           (cond ((= i 2) (hw-gpiob-in))
                 ((= i 10)
                  (let* ((dir (aref *hw-gpio* 9))
                         (ext (logior (logandc2 (aref *hw-gpio* 10) +hw-gpio-eep-miso+)
                                      (if (/= *hw-seeprom-miso* 0) +hw-gpio-eep-miso+ 0))))
                    (declare (type u32 dir ext))
                    (logior (logand (aref *hw-gpio* 8) dir)
                            (logandc2 ext dir))))
                 (t (aref *hw-gpio* i)))))
        ((= off #x180) *hw-spare0*)      ; HW_SPARE0 (UNVERIFIED live)
        ((= off #x184) *hw-di-flags*)    ; HW_DIFLAGS (UNVERIFIED live)
        ((= off #x188) *hw-spare1*)      ; HW_SPARE1 (UNVERIFIED live)
        ((= off #x18C) *hw-boot0*)
        ((= off #x190) *hw-clocks*)
        ((= off #x194) *hw-resets*)
        ((= off #x198) *hw-compat*)
        ((= off #x1CC) *hw-pll-ai-ext*)  ; HW_PLLAIEXT (UNVERIFIED live)
        ((= off #x1D0) *hw-pll-ai*)      ; HW_PLLAI (UNVERIFIED live)
        ((= off #x1EC) *hw-otp-cmd*)
        ((= off #x1F0) *hw-otp-data*)
        ((= off #x214) #x00000021)      ; Hollywood revision 2.1
        ;; Hollywood DI MMIO window (0D806000h-0D80603Fh / 0D006000h-0D00603Fh)
        ((and (>= off #x6000) (< off #x6040)) (di-read32 (- off #x6000)))
        ;; Hollywood SI MMIO window (0D806400h-0D8064FFh / 0D006400h-0D0064FFh)
        ((and (>= off #x6400) (< off #x6500)) (si-read32 (- off #x6400)))
        ;; Hollywood EXI MMIO window (0D806800h-0D80683Fh / 0D006800h-0D00683Fh)
        ((and (>= off #x6800) (< off #x6840)) (exi-read32 (- off #x6800)))
        ;; Hollywood AI MMIO window (0D806C00h-0D806C0Fh / 0D006C00h-0D006C0Fh)
        ((and (>= off #x6C00) (< off #x6C10)) (ai-read32 (- off #x6C00)))
        ;; Minimal NAND MMIO window (0D010000h-0D010014h; UNVERIFIED live)
        ((= off #x10000) *hw-nand-ctrl*)
        ((= off #x10004) *hw-nand-conf*)
        ((= off #x10008) *hw-nand-addr0*)
        ((= off #x1000C) *hw-nand-addr1*)
        ((= off #x10010) *hw-nand-databuf*)
        ((= off #x10014) *hw-nand-eccbuf*)
        ;; Minimal AES MMIO window (0D020000h-0D02001Ch; UNVERIFIED live)
        ((= off #x20000) *hw-aes-ctrl*)
        ((= off #x20004) *hw-aes-src*)
        ((= off #x20008) *hw-aes-dst*)
        ((and (>= off #x2000C) (<= off #x2001C)) 0)
        ;; Minimal SHA MMIO window (0D030000h-0D03001Ch; UNVERIFIED live)
        ((= off #x30000) *hw-sha-ctrl*)
        ((= off #x30004) *hw-sha-src*)
        ((and (>= off #x30008) (<= off #x30018))
         (aref *hw-sha-h* (ash (- off #x30008) -2)))
        ((= off #x3001C) 0)
        ;; Minimal USB EHCI MMIO window (0D040000h-0D040050h; UNVERIFIED live)
        ((= off #x40000) #x01000010)    ; CAPLENGTH (0x10) / HCIVERSION (0x0100)
        ((= off #x40004) #x00001114)    ; HCSPARAMS (4 ports)
        ((= off #x40008) #x00000006)    ; HCCPARAMS
        ((= off #x40010) *hw-ehci-cmd*)
        ((= off #x40014)
         (logior (logand *hw-ehci-sts* #x3F)
                 (if (= (logand *hw-ehci-cmd* 1) 0) #x1000 0))) ; HCHalted when RS=0
        ((= off #x40018) *hw-ehci-intr*)
        ((= off #x4001C) *hw-ehci-frindex*)
        ((= off #x40024) *hw-ehci-pbase*)
        ((= off #x40028) *hw-ehci-abase*)
        ((= off #x40050) *hw-ehci-cfgflag*)
        ((and (>= off #x40054) (<= off #x40060) (= (logand off 3) 0))
         (aref *hw-ehci-portsc* (ash (- off #x40054) -2)))
        ;; Minimal USB OHCI0/OHCI1 MMIO windows (0D050000h/0D060000h; UNVERIFIED live)
        ((and (>= off #x50000) (< off #x70000))
         (let ((i (if (< off #x60000) 0 1))
               (r (logand off #xFFFF)))
           (declare (type u32 i r))
           (cond ((= r #x00) #x00000010) ; HcRevision 1.0
                 ((= r #x04) (aref *hw-ohci-ctrl* i))
                 ((= r #x08) (aref *hw-ohci-cmdsts* i))
                 ((= r #x0C) (aref *hw-ohci-intsts* i))
                 ((or (= r #x10) (= r #x14)) (aref *hw-ohci-intena* i))
                 ((= r #x18) (aref *hw-ohci-hcca* i))
                 ((= r #x34) (aref *hw-ohci-fminterval* i))
                 ((= r #x48) #x00000002) ; HcRhDescriptorA (2 ports)
                 ((= r #x50) (aref *hw-ohci-rhstatus* i))
                 ((or (= r #x54) (= r #x58))
                  (aref *hw-ohci-rhport* (+ (ash i 1) (ash (- r #x54) -2))))
                 (t (io-unknown +dev-hw+ off 32 0 0) 0))))
        ;; SDHC0 (0D070000h) / SDHC1 (0D080000h) MMIO windows (UNVERIFIED live)
        ((and (>= off #x70000) (< off #x71000)) (hw-sdhc-read32 0 (logand off #xFFC)))
        ((and (>= off #x80000) (< off #x81000)) (hw-sdhc-read32 1 (logand off #xFFC)))
        ;; Hollywood MEM2/DDR controller (0D8B4000h-0D8B43FFh; UNVERIFIED live)
        ((and (>= off #xB4000) (< off #xB4400))
         (aref *hw-mem-ddr* (ash (- off #xB4000) -2)))
        (t (io-unknown +dev-hw+ off 32 0 0) 0)))

(defun hw-write32 (off v)
  "write 32-bit Hollywood register at offset OFF (000h-FFCh)"
  (declare (type u32 off v))
  (cond ((= off #x000) (setq *ipc-ppcmsg* v))
        ((= off #x004)
         (if (/= *starlet-ipc-lle* 0)
             ;; LLE IPC mode: real dual-CPU Hollywood doorbell (no HLE ios-dispatch).
             ;; Y2 (bit 1) and Y1 (bit 2) are W1C; X1 (bit 0) and X2 (bit 3) are W1S; IY1/IY2 (bits 4..5) are R/W.
             (let ((ctrl (logior (logandc2 (logand *ipc-ppcctrl* #x0F) (logand v #x06))
                                 (logand v #x09)
                                 (logand v #x30))))
               (declare (type u32 ctrl))
               (setq *ipc-ppcctrl* ctrl
                     *ipc-armctrl* (logior (logand *ipc-armctrl* #x30) (logand ctrl #x0F)))
               (when (or (and (/= (logand v #x01) 0) (/= (logand *ipc-armctrl* #x10) 0))
                         (and (/= (logand v #x08) 0) (/= (logand *ipc-armctrl* #x20) 0)))
                 (setq *hw-arm-irq-flag* (logior *hw-arm-irq-flag* +hw-irq-arm-ipc+)))
               (hw-update-irqs))
             ;; HLE IPC mode (default): IY1 (bit 4) and IY2 (bit 5) are R/W; Y2 (bit 1) and Y1 (bit 2) are W1C
             (let ((ctrl (logior (logandc2 (logand *ipc-ppcctrl* #x06) (logand v #x06))
                                 (logand v #x30))))
               (declare (type u32 ctrl))
               (setq *ipc-ppcctrl* ctrl)
               ;; X1 (bit 0): Broadway submits a request in HW_IPC_PPCMSG
               (when (= (logand v 1) 1)
                 (let* ((req-pa *ipc-ppcmsg*)
                        (cmd (gc-read32 req-pa))
                        (res (ios-dispatch req-pa)))
                   (declare (type u32 req-pa cmd res))
                   ;; Always acknowledge request (Y2)
                   (setq *ipc-ppcctrl* (logior *ipc-ppcctrl* #x02))
                   (when (/= (logand *ipc-ppcctrl* #x20) 0)
                     (setq *hw-ppc-irq-flag* (logior *hw-ppc-irq-flag* +hw-irq-ipc+)))
                   ;; Synchronous reply (anything other than +IPC-PENDING+)
                   (when (/= res +ipc-pending+)
                     (ipc-push-reply req-pa cmd res))
                   ;; Deliver released /dev/stm/eventhook reply if IOCTL_STM_RELEASE_EH fired
                   (when (= *stm-eh-pending* 2)
                     (let* ((eh-req *stm-eh-req*)
                            (eh-cmd *stm-eh-cmd*)
                            (eh-out (gc-read32 (+ eh-req 24)))
                            (eh-olen (gc-read32 (+ eh-req 28))))
                       (declare (type u32 eh-req eh-cmd eh-out eh-olen))
                       (setq *stm-eh-pending* 0 *stm-eh-req* 0 *stm-eh-cmd* 0)
                       (when (and (/= eh-out 0) (>= eh-olen 4))
                         (gc-write32 eh-out 0))
                       (ipc-push-reply eh-req eh-cmd 0)))
                   ;; Deliver deferred Bluetooth INTRMSG requests if HCI events are now queued
                   (loop while (= (ios-bt-has-ready-intr) 1)
                         do (let ((bt-req (ios-bt-complete-intr-req)))
                              (declare (type u32 bt-req))
                              (ipc-push-reply bt-req (gc-read32 (+ bt-req 8)) (gc-read32 (+ bt-req 4)))))
                   ;; Deliver deferred Bluetooth BLKMSG IN requests if ACL packets are now queued
                   (loop while (= (ios-bt-has-ready-acl) 1)
                         do (let ((bt-req (ios-bt-complete-acl-req)))
                              (declare (type u32 bt-req))
                              (ipc-push-reply bt-req (gc-read32 (+ bt-req 8)) (gc-read32 (+ bt-req 4)))))))
               ;; When Y1 is cleared (W1C bit 2) or X2 (bit 3) is set, pop next queued reply
               (when (or (/= (logand v #x04) 0) (/= (logand v #x08) 0))
                 (ipc-pop-next-reply))
               ;; Level-enable check: assert IPC IRQ if (Y1 & IY1) or (Y2 & IY2) is non-zero
               (when (or (and (/= (logand *ipc-ppcctrl* #x04) 0) (/= (logand *ipc-ppcctrl* #x10) 0))
                         (and (/= (logand *ipc-ppcctrl* #x02) 0) (/= (logand *ipc-ppcctrl* #x20) 0)))
                 (setq *hw-ppc-irq-flag* (logior *hw-ppc-irq-flag* +hw-irq-ipc+)))
               (hw-update-irqs))))
        ((= off #x008) (setq *ipc-armmsg* v))
        ((= off #x00C)
         (when (= *starlet-ipc-lle* 0)
           (setq *ipc-armctrl* v)))
        ((= off #x010)
         (setq *hw-timer-off* (wrap 32 (- v (ash (ppu-timebase) -5))))
         (hw-check-alarm))
        ((= off #x014)
         (setq *hw-alarm* v
               *hw-alarm-armed* (if (/= v 0) 1 0))
         (hw-check-alarm))
        ((= off #x030)
         (setq *hw-ppc-irq-flag* (logandc2 *hw-ppc-irq-flag* v))
         (when (or (and (/= (logand *ipc-ppcctrl* #x04) 0) (/= (logand *ipc-ppcctrl* #x10) 0))
                   (and (/= (logand *ipc-ppcctrl* #x02) 0) (/= (logand *ipc-ppcctrl* #x20) 0)))
           (setq *hw-ppc-irq-flag* (logior *hw-ppc-irq-flag* +hw-irq-ipc+)))
         (hw-update-irqs))
        ((= off #x034)
         (setq *hw-ppc-irq-mask* v)
         (hw-update-irqs))
        ((= off #x038) (setq *hw-arm-irq-flag* (logandc2 *hw-arm-irq-flag* v)))
        ((= off #x03C) (setq *hw-arm-irq-mask* v))
        ((= off #x040) (setq *hw-arm-fiq-mask* v))
        ((= off #x044) (setq *hw-iop-int-sts* v))
        ((= off #x060) (setq *hw-srnprot* v))
        ((= off #x064) (setq *hw-ahbprot* v))
        ((= off #x070) (setq *hw-aipprot* v))
        ((= off #x088) (setq *hw-usb-frc-rst* v))
        ((and (>= off #x0C0) (< off #x100))
         (let ((i (ash (- off #x0C0) -2)))
           (declare (type u32 i))
           (cond ((= i 2) nil)          ; HW_GPIOB_IN is read-only
                 ((= i 4)               ; HW_GPIOB_INTFLAG is W1C
                  (setf (aref *hw-gpio* 4) (logandc2 (aref *hw-gpio* 4) v))
                  (hw-gpiob-update-irq))
                 ((= i 5)               ; HW_GPIOB_INTMASK
                  (setf (aref *hw-gpio* 5) v)
                  (hw-gpiob-update-irq))
                 ((= i 8)               ; HW_GPIO_OUT (drives 93C56 SEEPROM bit-bang)
                  (setf (aref *hw-gpio* 8) v)
                  (hw-seeprom-step v))
                 ((= i 12)              ; HW_GPIO_INTFLAG is W1C
                  (setf (aref *hw-gpio* 12) (logandc2 (aref *hw-gpio* 12) v)))
                 (t (setf (aref *hw-gpio* i) v)))))
        ((= off #x180) (setq *hw-spare0* v)) ; HW_SPARE0 (UNVERIFIED live)
        ((= off #x184) (setq *hw-di-flags* v)) ; HW_DIFLAGS (UNVERIFIED live)
        ((= off #x188) (setq *hw-spare1* v))   ; HW_SPARE1 (UNVERIFIED live)
        ((= off #x18C)                  ; HW_BOOT0: bit 12 (boot0 disable) is sticky-1
         (setq *hw-boot0* (logior v (logand *hw-boot0* #x1000))))
        ((= off #x190) (setq *hw-clocks* v))
        ((= off #x194) (setq *hw-resets* v))
        ((= off #x198) (setq *hw-compat* v))
        ((= off #x1CC) (setq *hw-pll-ai-ext* v)) ; HW_PLLAIEXT (UNVERIFIED live)
        ((= off #x1D0) (setq *hw-pll-ai* v))     ; HW_PLLAI (UNVERIFIED live)
        ((= off #x1EC)                  ; HW_OTP_CMD: bit 31 latches *hw-otp*[v & 31] (UNVERIFIED live)
         (setq *hw-otp-cmd* v)
         (when (/= (logand v #x80000000) 0)
           (setq *hw-otp-data* (aref *hw-otp* (logand v #x1F)))))
        ((= off #x1F0) nil)             ; HW_OTP_DATA is read-only
        ((= off #x214) nil)             ; HW_VERSION is read-only
        ;; Minimal NAND MMIO window (0D010000h-0D010014h; UNVERIFIED live)
        ((= off #x10000)
         (setq *hw-nand-ctrl* (logandc2 v #x80000000))
         (when (/= (logand v #x80000000) 0)
           (let ((cmd (logand (ash v -16) #xFF))
                 (len (logand v #xFFF)))
             (declare (type u32 cmd len))
             (cond
               ((= cmd #x90) ; Read ID
                (when (and (/= (logand v #x10000000) 0)
                           (>= len 4)
                           (hw-dma-ram-p *hw-nand-databuf*)
                           (hw-dma-ram-p (wrap 32 (+ *hw-nand-databuf* 3))))
                  (hw-dma-write8 *hw-nand-databuf* #xEC)
                  (hw-dma-write8 (wrap 32 (+ *hw-nand-databuf* 1)) #xDC)
                  (hw-dma-write8 (wrap 32 (+ *hw-nand-databuf* 2)) #x10)
                  (hw-dma-write8 (wrap 32 (+ *hw-nand-databuf* 3)) #x95)))
               ((= cmd #xFF) ; Reset
                nil)
               ((= cmd #x70) ; Read Status (ready, not write-protected, no error)
                (when (and (> len 0) (hw-nand-ram-p *hw-nand-databuf*))
                  (hw-dma-write8 *hw-nand-databuf* #xE0)))
               ((or (= cmd #x30) (and (= cmd #x00) (/= (logand v #x10000000) 0))) ; Page Read
                (when (and (/= (logand v #x10000000) 0) (> len 0))
                  (hw-nand-read-page *hw-nand-addr1* len (if (/= (logand v #x20000000) 0) 1 0))))
               ((= cmd #x00) ; Page Read setup phase (RD=0)
                nil)
               ((= cmd #x80) ; Page Program setup phase
                nil)
               ((= cmd #x10) ; Page Program execute phase
                (when (and (/= (logand v #x08000000) 0) (> len 0))
                  (hw-nand-program-page *hw-nand-addr1* len)))
               ((= cmd #x60) ; Block Erase setup phase
                nil)
               ((= cmd #xD0) ; Block Erase execute phase
                (hw-nand-erase-all))))
           (when (/= (logand v #x40000000) 0)
             (setq *hw-ppc-irq-flag* (logior *hw-ppc-irq-flag* +hw-irq-nand+)
                   *hw-arm-irq-flag* (logior *hw-arm-irq-flag* +hw-irq-nand+))
             (hw-update-irqs))))
        ((= off #x10004) (setq *hw-nand-conf* v))
        ((= off #x10008) (setq *hw-nand-addr0* v))
        ((= off #x1000C) (setq *hw-nand-addr1* v))
        ((= off #x10010) (setq *hw-nand-databuf* v))
        ((= off #x10014) (setq *hw-nand-eccbuf* v))
        ;; Minimal AES MMIO window (0D020000h-0D02001Ch; UNVERIFIED live)
        ((= off #x20000)
         (setq *hw-aes-ctrl* (logandc2 v #x80000000))
         (when (/= (logand v #x80000000) 0)
           (let ((nbytes (ash (+ 1 (logand v #xFFF)) 4)))
             (declare (type u32 nbytes))
             (if (/= (logand v #x10000000) 0)
                 (progn
                   (let ((iv-src (if (= (logand v #x04000000) 0) *hw-aes-iv* *hw-aes-cur-iv*)))
                     (dotimes (i 16)
                       (setf (aref *hw-aes-save-key* i) (aref *ios-aes-key* i)
                             (aref *hw-aes-save-iv* i) (aref *ios-aes-iv* i)
                             (aref *ios-aes-key* i) (aref *hw-aes-key* i)
                             (aref *ios-aes-iv* i) (aref iv-src i))))
                   (ios-aes-run (if (= (logand v #x08000000) 0) 1 0)
                                *hw-aes-src*
                                *hw-aes-dst*
                                nbytes)
                   (dotimes (i 16)
                     (setf (aref *hw-aes-cur-iv* i) (aref *ios-aes-iv* i)
                           (aref *ios-aes-key* i) (aref *hw-aes-save-key* i)
                           (aref *ios-aes-iv* i) (aref *hw-aes-save-iv* i))))
                 (dotimes (i nbytes)
                   (hw-dma-write8 (wrap 32 (+ *hw-aes-dst* i))
                                  (hw-dma-read8 (wrap 32 (+ *hw-aes-src* i))))))
             (setq *hw-aes-src* (wrap 32 (+ *hw-aes-src* nbytes))
                   *hw-aes-dst* (wrap 32 (+ *hw-aes-dst* nbytes))))
           (when (/= (logand v #x40000000) 0)
             (setq *hw-ppc-irq-flag* (logior *hw-ppc-irq-flag* +hw-irq-aes+)
                   *hw-arm-irq-flag* (logior *hw-arm-irq-flag* +hw-irq-aes+))
             (hw-update-irqs))))
        ((= off #x20004) (setq *hw-aes-src* v))
        ((= off #x20008) (setq *hw-aes-dst* v))
        ((= off #x2000C) (hw-aes-fifo-push *hw-aes-key* v))
        ((= off #x20010) (hw-aes-fifo-push *hw-aes-iv* v))
        ((and (>= off #x20014) (<= off #x2001C)) nil)
        ;; Minimal SHA MMIO window (0D030000h-0D03001Ch; UNVERIFIED live)
        ;; EXEC (bit 31) compresses (1 + (v & 3FFh)) 64-byte blocks from *HW-SHA-SRC*
        ;; into *HW-SHA-H* and advances *HW-SHA-SRC*.
        ((= off #x30000)
         (setq *hw-sha-ctrl* (logandc2 v #x80000000))
         (when (/= (logand v #x80000000) 0)
           (let ((blocks (+ 1 (logand v #x3FF)))
                 (s0 (aref *ios-sha-h* 0))
                 (s1 (aref *ios-sha-h* 1))
                 (s2 (aref *ios-sha-h* 2))
                 (s3 (aref *ios-sha-h* 3))
                 (s4 (aref *ios-sha-h* 4)))
             (declare (type u32 blocks s0 s1 s2 s3 s4))
             (let ((nbytes (ash blocks 6)))
               (declare (type u32 nbytes))
               (dotimes (i 5)
                 (setf (aref *ios-sha-h* i) (aref *hw-sha-h* i)))
               (ios-sha-compress-guest *hw-sha-src* nbytes)
               (dotimes (i 5)
                 (setf (aref *hw-sha-h* i) (aref *ios-sha-h* i)))
               (setf (aref *ios-sha-h* 0) s0
                     (aref *ios-sha-h* 1) s1
                     (aref *ios-sha-h* 2) s2
                     (aref *ios-sha-h* 3) s3
                     (aref *ios-sha-h* 4) s4)
               (setq *hw-sha-src* (wrap 32 (+ *hw-sha-src* nbytes)))))
           (when (/= (logand v #x40000000) 0)
             (setq *hw-ppc-irq-flag* (logior *hw-ppc-irq-flag* +hw-irq-sha+)
                   *hw-arm-irq-flag* (logior *hw-arm-irq-flag* +hw-irq-sha+))
             (hw-update-irqs))))
        ((= off #x30004) (setq *hw-sha-src* v))
        ((and (>= off #x30008) (<= off #x30018))
         (setf (aref *hw-sha-h* (ash (- off #x30008) -2)) v))
        ((= off #x3001C) nil)
        ;; Minimal USB EHCI MMIO window (0D040000h-0D040050h; UNVERIFIED live)
        ((or (= off #x40000) (= off #x40004) (= off #x40008)) nil) ; RO capability registers
        ((= off #x40010)
         (cond ((/= (logand v 2) 0)     ; HCRESET self-clears and resets operational state
                (setq *hw-ehci-cmd* 0 *hw-ehci-sts* 0 *hw-ehci-intr* 0 *hw-ehci-frindex* 0
                      *hw-ehci-pbase* 0 *hw-ehci-abase* 0 *hw-ehci-cfgflag* 0)
                (dotimes (p 4)
                  (setf (aref *hw-ehci-portsc* p) 0))
                (hw-ehci-update-irq))
               (t (setq *hw-ehci-cmd* v))))
        ((= off #x40014)                ; USBSTS bits 0..5 are W1C
         (setq *hw-ehci-sts* (logandc2 *hw-ehci-sts* (logand v #x3F)))
         (hw-ehci-update-irq))
        ((= off #x40018)
         (setq *hw-ehci-intr* v)
         (hw-ehci-update-irq))
        ((= off #x4001C) (setq *hw-ehci-frindex* (logand v #x3FFF)))
        ((= off #x40024) (setq *hw-ehci-pbase* v))
        ((= off #x40028) (setq *hw-ehci-abase* v))
        ((= off #x40050) (setq *hw-ehci-cfgflag* v))
        ((and (>= off #x40054) (<= off #x40060) (= (logand off 3) 0))
         (setf (aref *hw-ehci-portsc* (ash (- off #x40054) -2)) v))
        ;; Minimal USB OHCI0/OHCI1 MMIO windows (0D050000h/0D060000h; UNVERIFIED live)
        ((and (>= off #x50000) (< off #x70000))
         (let ((i (if (< off #x60000) 0 1))
               (r (logand off #xFFFF)))
           (declare (type u32 i r))
           (cond ((= r #x00) nil)       ; HcRevision is read-only
                 ((= r #x04) (setf (aref *hw-ohci-ctrl* i) v))
                 ((= r #x08)
                  (cond ((/= (logand v 1) 0) ; HCR self-clears and resets controller state
                         (setf (aref *hw-ohci-ctrl* i) 0
                               (aref *hw-ohci-cmdsts* i) 0
                               (aref *hw-ohci-intsts* i) 0
                               (aref *hw-ohci-intena* i) 0
                               (aref *hw-ohci-hcca* i) 0
                               (aref *hw-ohci-fminterval* i) 0
                               (aref *hw-ohci-rhstatus* i) 0
                               (aref *hw-ohci-rhport* (ash i 1)) 0
                               (aref *hw-ohci-rhport* (+ (ash i 1) 1)) 0)
                         (hw-ohci-update-irq i))
                        (t (setf (aref *hw-ohci-cmdsts* i) v))))
                 ((= r #x0C)            ; HcInterruptStatus is W1C
                  (setf (aref *hw-ohci-intsts* i) (logandc2 (aref *hw-ohci-intsts* i) v))
                  (hw-ohci-update-irq i))
                 ((= r #x10)            ; HcInterruptEnable is W1S
                  (setf (aref *hw-ohci-intena* i) (logior (aref *hw-ohci-intena* i) v))
                  (hw-ohci-update-irq i))
                 ((= r #x14)            ; HcInterruptDisable is W1C on enable mask
                  (setf (aref *hw-ohci-intena* i) (logandc2 (aref *hw-ohci-intena* i) v))
                  (hw-ohci-update-irq i))
                 ((= r #x18) (setf (aref *hw-ohci-hcca* i) v))
                 ((= r #x34) (setf (aref *hw-ohci-fminterval* i) v))
                 ((= r #x48) nil)       ; HcRhDescriptorA is read-only
                 ((= r #x50) (setf (aref *hw-ohci-rhstatus* i) v))
                 ((or (= r #x54) (= r #x58))
                  (setf (aref *hw-ohci-rhport* (+ (ash i 1) (ash (- r #x54) -2))) v))
                 (t (io-unknown +dev-hw+ off 32 1 v)))))
        ;; Hollywood DI MMIO window (0D806000h-0D80603Fh / 0D006000h-0D00603Fh)
        ((and (>= off #x6000) (< off #x6040)) (di-write32 (- off #x6000) v))
        ;; Hollywood SI MMIO window (0D806400h-0D8064FFh / 0D006400h-0D0064FFh)
        ((and (>= off #x6400) (< off #x6500)) (si-write32 (- off #x6400) v))
        ;; Hollywood EXI MMIO window (0D806800h-0D80683Fh / 0D006800h-0D00683Fh)
        ((and (>= off #x6800) (< off #x6840)) (exi-write32 (- off #x6800) v))
        ;; Hollywood AI MMIO window (0D806C00h-0D806C0Fh / 0D006C00h-0D006C0Fh)
        ((and (>= off #x6C00) (< off #x6C10)) (ai-write32 (- off #x6C00) v))
        ;; SDHC0 (0D070000h) / SDHC1 (0D080000h) MMIO windows (UNVERIFIED live)
        ((and (>= off #x70000) (< off #x71000)) (hw-sdhc-write32 0 (logand off #xFFC) v))
        ((and (>= off #x80000) (< off #x81000)) (hw-sdhc-write32 1 (logand off #xFFC) v))
        ;; Hollywood MEM2/DDR controller (0D8B4000h-0D8B43FFh; UNVERIFIED live)
        ;; 0D8B4220h (MEM_DDR_INIT) & 0D8B4288h (DDR PHY status) retain bit 0 ready.
        ((and (>= off #xB4000) (< off #xB4400))
         (let ((idx (ash (- off #xB4000) -2)))
           (declare (type u32 idx))
           (setf (aref *hw-mem-ddr* idx)
                 (if (or (= idx #x88) (= idx #xA2))
                     (logior v 1)
                     v))))
        (t (io-unknown +dev-hw+ off 32 1 v)))
  nil)

;;; ---- Broadway boot setup (hooked from src/sys/gc/dol.lisp) -----------------------------------

(defun dol-boot-more ()
  "Broadway high-BAT setup (MEM2 at 90000000h/D0000000h) and Wii low-memory globals ([DOLPHIN] Boot_BS2Emu.cpp)"
  (let ((cpu *cpu*))
    (setf (aref (ppu-spr cpu) 1011) #x82000000                   ; HID4: H4A (bit 31) + SBE (bit 25)
          (aref (ppu-spr cpu) 560) #x90001FFF (aref (ppu-spr cpu) 561) #x10000002 ; IBAT4: 90000000h -> MEM2
          (aref (ppu-spr cpu) 568) #x90001FFF (aref (ppu-spr cpu) 569) #x10000002 ; DBAT4: 90000000h -> MEM2
          (aref (ppu-spr cpu) 570) #xD0001FFF (aref (ppu-spr cpu) 571) #x1000002A) ; DBAT5: D0000000h -> MEM2 uncached
    ;; Wii retail low-memory globals
    (mem-write 32 #x2C #x20000001)                               ; retail Hollywood console type
    (mem-write 32 #xD0 0)                                        ; no ARAM on Wii
    (mem-write 32 #xF0 +mem1-size+)                              ; MEM1 simulated size (24 MiB)
    (mem-write 32 #xF8 #x0E7BE2C0)                               ; 243 MHz bus clock
    (mem-write 32 #xFC #x2B73A840)                               ; 729 MHz Broadway core clock
    ;; Wii OS globals at 3100h-3188h (only when the DOL did not load code/data over 3100h)
    (when (or (= (mem-read 32 #x3100) 0) (= (mem-read 32 #x3100) +mem1-size+))
      (mem-write 32 #x3100 +mem1-size+)                          ; MEM1 physical size
      (mem-write 32 #x3104 +mem1-size+)                          ; MEM1 simulated size
      (mem-write 32 #x3108 (if (= *gcm-boot* 1) *gcm-arena-hi* #x817FEFF0)) ; MEM1 arena end
      (mem-write 32 #x3118 +mem2-size+)                          ; MEM2 physical size (64 MiB)
      (mem-write 32 #x311C +mem2-size+)                          ; MEM2 simulated size
      (mem-write 32 #x3120 #x93400000)                           ; MEM2 arena end (below IOS)
      (mem-write 32 #x3124 #x90000800)                           ; MEM2 arena start
      (mem-write 32 #x3128 #x933E0000)                           ; MEM2 usable end
      (mem-write 32 #x3130 #x933E0000)                           ; IPC buffer start (128 KiB below IOS)
      (mem-write 32 #x3134 #x93400000)                           ; IPC buffer end
      (mem-write 32 #x3140 #x003A1920)                           ; IOS58 v6432
      (when (= *gcm-boot* 1)
        (mem-write 32 #x3180 (mem-read 32 0))                    ; GameID word
        (mem-write 32 #x3184 #x80000000))                        ; disc boot flag
      (mem-write 32 #x3188 #x003A1920)))
  nil)
