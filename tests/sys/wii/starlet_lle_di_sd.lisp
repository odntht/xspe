;;;; starlet_lle_di_sd.lisp - Wii LLE Slice 8: Starlet Hollywood DI (0D806000h) & SD0 (0D070000h) bus/IRQ routing.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.wii.lle)

(gc-reset)
(starlet-reset)

;; Disable boot0 ROM so FFFF0000h exposes Starlet SRAM offset 0.
(sys.gc::hw-write32 #x18C #x1000)

;; Mount tiny synthetic 512-byte disc image so DI commands execute and DI_CVR reads closed (0).
(let ((img (make-array #x200 :element-type '(unsigned-byte 8) :initial-element 0)))
  (ref-host-file-put "starlet_di.gcm" img)
  (setq *ref-host-args* '("starlet_di.gcm")))
(let* ((name (stage-alloc 64))
       (nlen (host-arg 0 name 64))
       (h (host-file-open name (wrap 32 nlen))))
  (sys.gc::di-mount-handle h #x200))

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
;; Phase 1: DI (0D806000h & 0D006000h mirror) Inquiry (12000000h) -> +hw-irq-di+ (bit 18) + W1C ack.
;; Phase 2: SD0 (0D070000h) CAPABILITIES/HOST_VERSION/CLOCK_CONTROL + CMD0/CMD8 -> +hw-irq-sdhc+ (bit 7) + W1C ack.
(starlet-sram-write32 #x20 #xE59FA0F8) ; LDR R10, =0D800000h (HW_BASE)
(starlet-sram-write32 #x24 #xE59FB0F8) ; LDR R11, =0D806000h (DI_BASE)
(starlet-sram-write32 #x28 #xE59FC0F8) ; LDR R12, =0D006000h (DI_MIRROR)
(starlet-sram-write32 #x2C #xE59F90F8) ; LDR R9,  =0D070000h (SD0_BASE)
(starlet-sram-write32 #x30 #xE59F00FC) ; LDR R0,  =FFFFFFFFh
(starlet-sram-write32 #x34 #xE58A0038) ; STR R0, [R10, #0x38] (clear HW_ARMIRQFLAG)
(starlet-sram-write32 #x38 #xE59F010C) ; LDR R0, =00040080h (+hw-irq-di+ | +hw-irq-sdhc+)
(starlet-sram-write32 #x3C #xE58A003C) ; STR R0, [R10, #0x3C] (HW_ARMIRQMASK)
(starlet-sram-write32 #x40 #xE59C1004) ; LDR R1, [R12, #0x04] (DI_CVR via mirror -> 0)
(starlet-sram-write32 #x44 #xE3A00008) ; MOV R0, #0x08 (TCINTMSK)
(starlet-sram-write32 #x48 #xE58B0000) ; STR R0, [R11, #0x00] (DI_SR)
(starlet-sram-write32 #x4C #xE59F00E4) ; LDR R0, =12000000h (INQUIRY)
(starlet-sram-write32 #x50 #xE58B0008) ; STR R0, [R11, #0x08] (DI_CMDBUF0)
(starlet-sram-write32 #x54 #xE59F00E0) ; LDR R0, =00010000h (DI_MAR)
(starlet-sram-write32 #x58 #xE58B0014) ; STR R0, [R11, #0x14] (DI_MAR)
(starlet-sram-write32 #x5C #xE3A00020) ; MOV R0, #0x20 (32 bytes)
(starlet-sram-write32 #x60 #xE58B0018) ; STR R0, [R11, #0x18] (DI_LENGTH)
(starlet-sram-write32 #x64 #xE3A00003) ; MOV R0, #0x03 (DMA | TSTART)
(starlet-sram-write32 #x68 #xE58B001C) ; STR R0, [R11, #0x1C] (DI_CR execute)
(starlet-sram-write32 #x6C #xE59B2000) ; LDR R2, [R11, #0x00] (DI_SR -> 00000018)
(starlet-sram-write32 #x70 #xE59A3038) ; LDR R3, [R10, #0x38] (HW_ARMIRQFLAG -> 00040000)
(starlet-sram-write32 #x74 #xE3A00018) ; MOV R0, #0x18 (W1C TCINT, keep TCINTMSK)
(starlet-sram-write32 #x78 #xE58B0000) ; STR R0, [R11, #0x00] (DI_SR ack)
(starlet-sram-write32 #x7C #xE3A00701) ; MOV R0, #0x40000 (W1C +hw-irq-di+)
(starlet-sram-write32 #x80 #xE58A0038) ; STR R0, [R10, #0x38] (HW_ARMIRQFLAG ack)
(starlet-sram-write32 #x84 #xE59A4038) ; LDR R4, [R10, #0x38] (HW_ARMIRQFLAG -> 00000000)
(starlet-sram-write32 #x88 #xE5995040) ; LDR R5, [R9, #0x40] (CAPABILITIES -> 010032B2)
(starlet-sram-write32 #x8C #xE59960FC) ; LDR R6, [R9, #0xFC] (HOST_VERSION -> 00000000)
(starlet-sram-write32 #x90 #xE59F00A8) ; LDR R0, =000E0101h
(starlet-sram-write32 #x94 #xE589002C) ; STR R0, [R9, #0x2C] (CLOCK_CONTROL)
(starlet-sram-write32 #x98 #xE599702C) ; LDR R7, [R9, #0x2C] (CLOCK_CONTROL -> 000E0103)
(starlet-sram-write32 #x9C #xE3A00001) ; MOV R0, #0x01 (CMD_COMPLETE)
(starlet-sram-write32 #xA0 #xE5890034) ; STR R0, [R9, #0x34] (INT_STATUS_EN)
(starlet-sram-write32 #xA4 #xE5890038) ; STR R0, [R9, #0x38] (INT_SIGNAL_EN)
(starlet-sram-write32 #xA8 #xE3A00000) ; MOV R0, #0
(starlet-sram-write32 #xAC #xE5890008) ; STR R0, [R9, #0x08] (ARGUMENT = 0)
(starlet-sram-write32 #xB0 #xE589000C) ; STR R0, [R9, #0x0C] (COMMAND = CMD0)
(starlet-sram-write32 #xB4 #xE59A8038) ; LDR R8, [R10, #0x38] (HW_ARMIRQFLAG -> 00000080)
(starlet-sram-write32 #xB8 #xE3A00001) ; MOV R0, #0x01
(starlet-sram-write32 #xBC #xE5890030) ; STR R0, [R9, #0x30] (INT_STATUS W1C)
(starlet-sram-write32 #xC0 #xE3A00080) ; MOV R0, #0x80
(starlet-sram-write32 #xC4 #xE58A0038) ; STR R0, [R10, #0x38] (HW_ARMIRQFLAG W1C)
(starlet-sram-write32 #xC8 #xE59F0074) ; LDR R0, =000001AAh
(starlet-sram-write32 #xCC #xE5890008) ; STR R0, [R9, #0x08] (ARGUMENT = 0x1AA)
(starlet-sram-write32 #xD0 #xE59F0070) ; LDR R0, =08020000h (CMD8, 48-bit resp)
(starlet-sram-write32 #xD4 #xE589000C) ; STR R0, [R9, #0x0C] (COMMAND = CMD8)
(starlet-sram-write32 #xD8 #xE59FD050) ; LDR R13, =0D400400h (SRAM scratch)
(starlet-sram-write32 #xDC #xE5990010) ; LDR R0, [R9, #0x10] (RESPONSE0 -> 000001AA)
(starlet-sram-write32 #xE0 #xE58D0000) ; STR R0, [R13, #0x00]
(starlet-sram-write32 #xE4 #xE59A0038) ; LDR R0, [R10, #0x38] (HW_ARMIRQFLAG -> 00000080)
(starlet-sram-write32 #xE8 #xE58D0004) ; STR R0, [R13, #0x04]
(starlet-sram-write32 #xEC #xE3A00001) ; MOV R0, #0x01
(starlet-sram-write32 #xF0 #xE5890030) ; STR R0, [R9, #0x30] (INT_STATUS W1C)
(starlet-sram-write32 #xF4 #xE3A00080) ; MOV R0, #0x80
(starlet-sram-write32 #xF8 #xE58A0038) ; STR R0, [R10, #0x38] (HW_ARMIRQFLAG W1C)
(starlet-sram-write32 #xFC #xE59A0038) ; LDR R0, [R10, #0x38] (HW_ARMIRQFLAG -> 00000000)
(starlet-sram-write32 #x100 #xE58D0008) ; STR R0, [R13, #0x08]
(starlet-sram-write32 #x104 #xEAFFFFFE) ; B .

;; Literal pool at FFFF0120h:
(starlet-sram-write32 #x120 #x0D800000) ; HW_BASE
(starlet-sram-write32 #x124 #x0D806000) ; DI_BASE
(starlet-sram-write32 #x128 #x0D006000) ; DI_MIRROR
(starlet-sram-write32 #x12C #x0D070000) ; SD0_BASE
(starlet-sram-write32 #x130 #x0D400400) ; SRAM_OUT
(starlet-sram-write32 #x134 #xFFFFFFFF) ; ALL_ONES
(starlet-sram-write32 #x138 #x12000000) ; DI_CMD_INQUIRY
(starlet-sram-write32 #x13C #x00010000) ; DI_MAR
(starlet-sram-write32 #x140 #x000E0101) ; SD_CLK_EN
(starlet-sram-write32 #x144 #x000001AA) ; SD_CMD8_ARG
(starlet-sram-write32 #x148 #x08020000) ; SD_CMD8_CMD
(starlet-sram-write32 #x14C #x00040080) ; DI and SD0 interrupts

(starlet-step 60)

(format t "di: cvr ~8,'0X sr ~8,'0X irq ~8,'0X ack ~8,'0X mar ~8,'0X len ~8,'0X~%"
        (aref (arm-r *starlet*) 1)
        (aref (arm-r *starlet*) 2)
        (aref (arm-r *starlet*) 3)
        (aref (arm-r *starlet*) 4)
        (starlet-phys-read32 #x0D806014)
        (starlet-phys-read32 #x0D006018))
(format t "sd0: cap ~8,'0X/~8,'0X ver ~8,'0X clk ~8,'0X cmd0-irq ~8,'0X~%"
        (aref (arm-r *starlet*) 5)
        (starlet-phys-read32 #x0D870040)
        (aref (arm-r *starlet*) 6)
        (aref (arm-r *starlet*) 7)
        (aref (arm-r *starlet*) 8))
(format t "sd0-cmd8: resp0 ~8,'0X irq ~8,'0X ack ~8,'0X line ~D~%"
        (starlet-sram-read32 #x400)
        (starlet-sram-read32 #x404)
        (starlet-sram-read32 #x408)
        (arm-irq-line *starlet*))
(format t "err: starlet-unmapped ~D gc-unmapped ~D unknown ~D~%"
        *starlet-unmapped* sys.gc::*gc-unmapped* sys.gc::*io-unknown-count*)
