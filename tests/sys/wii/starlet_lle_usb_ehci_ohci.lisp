;;;; starlet_lle_usb_ehci_ohci.lisp - Wii LLE Slice 9: Starlet Hollywood USB EHCI/OHCI MMIO & IRQ routing.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.wii.lle)

(gc-reset)
(sys.gc::usb-reset)
(starlet-reset)

;; Disable boot0 ROM so FFFF0000h exposes Starlet SRAM offset 0.
(sys.gc::hw-write32 #x18C #x1000)

;; Vector table at FFFF0000h (Starlet SRAM offset 0):
(starlet-sram-write32 #x00 #xEA000006) ; Reset -> B 0x20
(starlet-sram-write32 #x04 #xEAFFFFFE) ; UNDEF -> B .
(starlet-sram-write32 #x08 #xEAFFFFFE) ; SVC   -> B .
(starlet-sram-write32 #x0C #xEAFFFFFE) ; PABT  -> B .
(starlet-sram-write32 #x10 #xEAFFFFFE) ; DABT  -> B .
(starlet-sram-write32 #x14 #xEAFFFFFE)
(starlet-sram-write32 #x18 #xEAFFFFFE) ; IRQ   -> B .
(starlet-sram-write32 #x1C #xEAFFFFFE) ; FIQ   -> B .

;; Main Starlet ARM926EJ-S program at FFFF0020h:
;; Phase 1: EHCI (0D040000h / 0D840000h) HCIVERSION/HCSPARAMS, HCRESET, CONFIGFLAG, USBCMD.RS, FRINDEX, PORTSC[0].
;; Phase 2: OHCI0 (0D050000h / 0D850000h) HcRevision, HCR self-clear, HcInterruptEnable W1S / Disable W1C, HcRhDescriptorA.
;; Phase 3: OHCI1 (0D060000h / 0D860000h) HcRevision, HCR self-clear, HcInterruptEnable W1S.
(starlet-sram-write32 #x20 #xE59FA0D8) ; LDR R10, =0D800000h (HW_BASE)
(starlet-sram-write32 #x24 #xE59FB0D8) ; LDR R11, =0D040000h (EHCI_BASE)
(starlet-sram-write32 #x28 #xE59FC0D8) ; LDR R12, =0D050000h (OHCI0_BASE)
(starlet-sram-write32 #x2C #xE59F90D8) ; LDR R9, =0D060000h (OHCI1_BASE)
(starlet-sram-write32 #x30 #xE59FD0D8) ; LDR R13, =0D400400h (SRAM_OUT)
(starlet-sram-write32 #x34 #xE59F00D8) ; LDR R0, =FFFFFFFFh (clear HW_ARMIRQFLAG)
(starlet-sram-write32 #x38 #xE58A0038) ; STR R0, [R10, #0x38] (HW_ARMIRQFLAG W1C)
(starlet-sram-write32 #x3C #xE3A00070) ; MOV R0, #0x70 (EHCI|OHCI0|OHCI1)
(starlet-sram-write32 #x40 #xE58A003C) ; STR R0, [R10, #0x3C] (HW_ARMIRQMASK)
(starlet-sram-write32 #x44 #xE59B1000) ; LDR R1, [R11, #0x00] (CAPLENGTH/HCIVERSION)
(starlet-sram-write32 #x48 #xE59B2004) ; LDR R2, [R11, #0x04] (HCSPARAMS)
(starlet-sram-write32 #x4C #xE3A00001) ; MOV R0, #1
(starlet-sram-write32 #x50 #xE58B0050) ; STR R0, [R11, #0x50] (CONFIGFLAG=1)
(starlet-sram-write32 #x54 #xE3A00002) ; MOV R0, #2 (HCRESET)
(starlet-sram-write32 #x58 #xE58B0010) ; STR R0, [R11, #0x10] (USBCMD.HCRESET)
(starlet-sram-write32 #x5C #xE59B3010) ; LDR R3, [R11, #0x10] (USBCMD after reset -> 0)
(starlet-sram-write32 #x60 #xE3A00001) ; MOV R0, #1
(starlet-sram-write32 #x64 #xE58B0050) ; STR R0, [R11, #0x50] (CONFIGFLAG=1)
(starlet-sram-write32 #x68 #xE58B0010) ; STR R0, [R11, #0x10] (USBCMD.RS=1)
(starlet-sram-write32 #x6C #xE59B4014) ; LDR R4, [R11, #0x14] (USBSTS -> 0, HCHalted cleared)
(starlet-sram-write32 #x70 #xE59F00A8) ; LDR R0, =00001234h (FRINDEX val)
(starlet-sram-write32 #x74 #xE58B001C) ; STR R0, [R11, #0x1C] (FRINDEX)
(starlet-sram-write32 #x78 #xE59F00A4) ; LDR R0, =00001005h (PORTSC0 val)
(starlet-sram-write32 #x7C #xE58B0054) ; STR R0, [R11, #0x54] (PORTSC[0])
(starlet-sram-write32 #x80 #xE59C5000) ; LDR R5, [R12, #0x00] (OHCI0 HcRevision -> 0x10)
(starlet-sram-write32 #x84 #xE3A00001) ; MOV R0, #1 (HCR)
(starlet-sram-write32 #x88 #xE58C0008) ; STR R0, [R12, #0x08] (OHCI0 HCR)
(starlet-sram-write32 #x8C #xE59C6008) ; LDR R6, [R12, #0x08] (OHCI0 HcCommandStatus -> 0)
(starlet-sram-write32 #x90 #xE59F0080) ; LDR R0, =80000006h (MIE|bits1,2)
(starlet-sram-write32 #x94 #xE58C0010) ; STR R0, [R12, #0x10] (OHCI0 HcInterruptEnable W1S)
(starlet-sram-write32 #x98 #xE3A00002) ; MOV R0, #2
(starlet-sram-write32 #x9C #xE58C0014) ; STR R0, [R12, #0x14] (OHCI0 HcInterruptDisable W1C)
(starlet-sram-write32 #xA0 #xE59C7010) ; LDR R7, [R12, #0x10] (OHCI0 HcInterruptEnable -> 80000004)
(starlet-sram-write32 #xA4 #xE59C0048) ; LDR R0, [R12, #0x48] (OHCI0 HcRhDescriptorA -> 01000202: 2 ports, always powered, good after 2 ms)
(starlet-sram-write32 #xA8 #xE58D0000) ; STR R0, [R13, #0x00]
(starlet-sram-write32 #xAC #xE5998000) ; LDR R8, [R9, #0x00] (OHCI1 HcRevision -> 0x10)
(starlet-sram-write32 #xB0 #xE3A00001) ; MOV R0, #1 (HCR)
(starlet-sram-write32 #xB4 #xE5890008) ; STR R0, [R9, #0x08] (OHCI1 HCR)
(starlet-sram-write32 #xB8 #xE59F005C) ; LDR R0, =80000040h (MIE|bit6)
(starlet-sram-write32 #xBC #xE5890010) ; STR R0, [R9, #0x10] (OHCI1 HcInterruptEnable W1S)
(starlet-sram-write32 #xC0 #xEAFFFFFE) ; B .

;; Literal pool at FFFF0100h:
(starlet-sram-write32 #x100 #x0D800000) ; HW_BASE
(starlet-sram-write32 #x104 #x0D040000) ; EHCI_BASE
(starlet-sram-write32 #x108 #x0D050000) ; OHCI0_BASE
(starlet-sram-write32 #x10C #x0D060000) ; OHCI1_BASE
(starlet-sram-write32 #x110 #x0D400400) ; SRAM_OUT
(starlet-sram-write32 #x114 #xFFFFFFFF) ; ALL_ONES
(starlet-sram-write32 #x118 #x80000006) ; OHCI0_ENA
(starlet-sram-write32 #x11C #x80000040) ; OHCI1_ENA
(starlet-sram-write32 #x120 #x00001234) ; FRIDX_VAL
(starlet-sram-write32 #x124 #x00001005) ; PORTSC0_VAL

(starlet-step 50)

(format t "ehci: ver ~8,'0X hcs ~8,'0X rst ~8,'0X sts ~8,'0X cf ~8,'0X fr ~8,'0X p0 ~8,'0X~%"
        (aref (arm-r *starlet*) 1)
        (aref (arm-r *starlet*) 2)
        (aref (arm-r *starlet*) 3)
        (aref (arm-r *starlet*) 4)
        (starlet-phys-read32 #x0D840050)
        (starlet-phys-read32 #x0D84001C)
        (starlet-phys-read32 #x0D840054))
(format t "ohci0: rev ~8,'0X hcr ~8,'0X ena ~8,'0X rha ~8,'0X~%"
        (aref (arm-r *starlet*) 5)
        (aref (arm-r *starlet*) 6)
        (aref (arm-r *starlet*) 7)
        (starlet-sram-read32 #x400))

;; The interrupt of a controller: a frame's start (HcInterruptStatus bit 2, [OHCI] 6.5.3) once it runs. The Hollywood's flag is
;; the controller's line: cleared alone it comes back, and goes when the controller's own status is cleared.
(defun frame-irq (name base bit)
  (starlet-phys-write32 (+ base #x18) #x00002000)     ; HcHCCA
  (starlet-phys-write32 (+ base #x34) #x27782EDF)     ; HcFmInterval, 1 ms
  (starlet-phys-write32 (+ base #x14) #x7FFFFFFF)
  (starlet-phys-write32 (+ base #x10) #x80000004)     ; MIE, SF
  (starlet-phys-write32 (+ base #x04) #x00000080)     ; USBOPERATIONAL
  (setq sys.gc::*now* (+ sys.gc::*now* 800000))       ; 1.1 ms of Broadway's 729 MHz
  (flet ((flag () (logand (starlet-phys-read32 #x0D800038) bit)))
    (let ((before (flag)) (status (starlet-phys-read32 (+ base #x0C))))
      (starlet-phys-write32 #x0D800038 bit)
      (let ((again (flag)) (line (arm-irq-line *starlet*)))
        (starlet-phys-write32 (+ base #x04) #x000000C0) ; USBSUSPEND: no frame more
        (starlet-phys-write32 (+ base #x0C) #x00000004)
        (starlet-phys-write32 #x0D800038 bit)
        (format t "~A-irq: before the time is seen ~2,'0X, status ~8,'0X, flag cleared alone ~2,'0X line ~D, both ~2,'0X line ~D~%"
                name before (logand status 4) again line (flag) (arm-irq-line *starlet*))))))
(frame-irq "ohci0" #x0D850000 #x20)

(format t "ohci1: rev ~8,'0X ena ~8,'0X~%"
        (aref (arm-r *starlet*) 8)
        (starlet-phys-read32 #x0D860010))

(frame-irq "ohci1" #x0D860000 #x40)

;; The Bluetooth module on the second one's first port, there from the reset on; nothing on the others
(format t "ports: ~8,'0X ~8,'0X, ~8,'0X ~8,'0X~%" (starlet-phys-read32 #x0D850054) (starlet-phys-read32 #x0D850058)
        (starlet-phys-read32 #x0D860054) (starlet-phys-read32 #x0D860058))

(format t "err: starlet-unmapped ~D gc-unmapped ~D unknown ~D~%"
        *starlet-unmapped* sys.gc::*gc-unmapped* sys.gc::*io-unknown-count*)
