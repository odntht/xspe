;;;; starlet_lle_di_dvd_dma.lisp - Wii LLE Slice 15: Starlet/Broadway Hollywood DI DVD sector DMA, cover & IRQ verification.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.wii.lle)

(gc-reset)
(starlet-reset)

;; Disable boot0 ROM so FFFF0000h exposes Starlet SRAM offset 0.
(sys.gc::hw-write32 #x18C #x1000)

;; Pre-mount cover/config checks: cover reads open (1), DICFG reads default (1) and is read-only.
(let ((pre-cvr (starlet-phys-read32 #x0D806004))
      (cfg0 (starlet-phys-read32 #x0D806024)))
  (starlet-phys-write32 #x0D806024 #xDEAD)
  (let ((cfg1 (starlet-phys-read32 #x0D806024)))
    (format t "di-pre: cvr ~8,'0X cfg ~8,'0X/~8,'0X~%" pre-cvr cfg0 cfg1)))

;; Mount synthetic 4 KiB (2 x 2 KiB sector) disc image with deterministic pattern.
(let ((img (make-array #x1000 :element-type '(unsigned-byte 8) :initial-element 0)))
  (dotimes (i #x1000)
    (setf (aref img i) (logand (+ i (ash i -8) #x10) #xFF)))
  (ref-host-file-put "starlet_di_dvd.gcm" img)
  (setq *ref-host-args* '("starlet_di_dvd.gcm")))
(let* ((name (stage-alloc 64))
       (nlen (host-arg 0 name 64))
       (h (host-file-open name (wrap 32 nlen))))
  (sys.gc::di-mount-handle h #x1000))

;; Vector table at FFFF0000h (Starlet SRAM offset 0):
(starlet-sram-write32 #x000 #xEA000006) ; Reset -> B 0x20
(starlet-sram-write32 #x004 #xEAFFFFFE) ; UNDEF -> B .
(starlet-sram-write32 #x008 #xEAFFFFFE) ; SVC -> B .
(starlet-sram-write32 #x00C #xEAFFFFFE) ; PABT -> B .
(starlet-sram-write32 #x010 #xEAFFFFFE) ; DABT -> B .
(starlet-sram-write32 #x014 #xEAFFFFFE) ; RSVD -> B .
(starlet-sram-write32 #x018 #xEAFFFFFE) ; IRQ -> B .
(starlet-sram-write32 #x01C #xEAFFFFFE) ; FIQ -> B .

;; Main Starlet ARM926EJ-S program at FFFF0020h:
;;   1. Read sector 0 (off 0x000, len 0x800) -> MEM1 0x00010000, verify DI_SR/DI_MAR/DI_LENGTH/IRQ/ack.
;;   2. Read sector 1 (off 0x800, len 0x800) -> MEM2 0x10004000, verify DI_MAR/IRQ/ack.
;;   3. Out-of-range read (off 0x4000) -> DEINT + HW_ARMIRQFLAG bit 2 + REQUEST_ERROR (E0h) = 00052100.
(starlet-sram-write32 #x020 #xE59FA128) ; LDR R10, =0D800000h (HW_BASE)
(starlet-sram-write32 #x024 #xE59FB128) ; LDR R11, =0D806000h (DI_BASE)
(starlet-sram-write32 #x028 #xE59FC128) ; LDR R12, =0D006000h (DI_MIRROR)
(starlet-sram-write32 #x02C #xE59F9128) ; LDR R9,  =0D400400h (SRAM_OUT)
(starlet-sram-write32 #x030 #xE59F0128) ; LDR R0,  =FFFFFFFFh
(starlet-sram-write32 #x034 #xE58A0038) ; STR R0, [R10, #0x38] (W1C HW_ARMIRQFLAG)
(starlet-sram-write32 #x038 #xE3A00701) ; MOV R0, #0x40000 (+hw-irq-di+)
(starlet-sram-write32 #x03C #xE58A003C) ; STR R0, [R10, #0x3C] (HW_ARMIRQMASK)
(starlet-sram-write32 #x040 #xE59C1004) ; LDR R1, [R12, #0x04] (DI_CVR -> 0)
(starlet-sram-write32 #x044 #xE3A0000A) ; MOV R0, #0x0A (DEINTMSK|TCINTMSK)
(starlet-sram-write32 #x048 #xE58B0000) ; STR R0, [R11, #0x00] (DI_SR)
(starlet-sram-write32 #x04C #xE59F0110) ; LDR R0, =A8000000h (DVD READ)
(starlet-sram-write32 #x050 #xE58B0008) ; STR R0, [R11, #0x08] (DI_CMDBUF0)
(starlet-sram-write32 #x054 #xE3A00000) ; MOV R0, #0 (disc off 0)
(starlet-sram-write32 #x058 #xE58B000C) ; STR R0, [R11, #0x0C] (DI_CMDBUF1)
(starlet-sram-write32 #x05C #xE3A00C08) ; MOV R0, #0x800
(starlet-sram-write32 #x060 #xE58B0010) ; STR R0, [R11, #0x10] (DI_CMDBUF2)
(starlet-sram-write32 #x064 #xE58B0018) ; STR R0, [R11, #0x18] (DI_LENGTH)
(starlet-sram-write32 #x068 #xE59F00F8) ; LDR R0, =00010000h (MEM1 dst)
(starlet-sram-write32 #x06C #xE58B0014) ; STR R0, [R11, #0x14] (DI_MAR)
(starlet-sram-write32 #x070 #xE3A00003) ; MOV R0, #0x03 (DMA|TSTART)
(starlet-sram-write32 #x074 #xE58B001C) ; STR R0, [R11, #0x1C] (DI_CR execute)
(starlet-sram-write32 #x078 #xE59B2000) ; LDR R2, [R11, #0x00] (DI_SR -> 0000001A)
(starlet-sram-write32 #x07C #xE59A3038) ; LDR R3, [R10, #0x38] (HW_ARMIRQFLAG -> 00000004)
(starlet-sram-write32 #x080 #xE59C4014) ; LDR R4, [R12, #0x14] (DI_MAR mirror -> 00010800)
(starlet-sram-write32 #x084 #xE59C5018) ; LDR R5, [R12, #0x18] (DI_LENGTH mirror -> 00000000)
(starlet-sram-write32 #x088 #xE3A0001A) ; MOV R0, #0x1A (W1C TCINT, keep masks)
(starlet-sram-write32 #x08C #xE58B0000) ; STR R0, [R11, #0x00] (DI_SR ack)
(starlet-sram-write32 #x090 #xE3A00701) ; MOV R0, #0x40000 (W1C +hw-irq-di+)
(starlet-sram-write32 #x094 #xE58A0038) ; STR R0, [R10, #0x38] (HW_ARMIRQFLAG ack)
(starlet-sram-write32 #x098 #xE59A6038) ; LDR R6, [R10, #0x38] (HW_ARMIRQFLAG -> 00000000)
(starlet-sram-write32 #x09C #xE3A00C02) ; MOV R0, #0x200 (0x800 >> 2)
(starlet-sram-write32 #x0A0 #xE58B000C) ; STR R0, [R11, #0x0C] (DI_CMDBUF1)
(starlet-sram-write32 #x0A4 #xE3A00C08) ; MOV R0, #0x800
(starlet-sram-write32 #x0A8 #xE58B0010) ; STR R0, [R11, #0x10] (DI_CMDBUF2)
(starlet-sram-write32 #x0AC #xE58B0018) ; STR R0, [R11, #0x18] (DI_LENGTH)
(starlet-sram-write32 #x0B0 #xE59F00B4) ; LDR R0, =10004000h (MEM2 dst)
(starlet-sram-write32 #x0B4 #xE58B0014) ; STR R0, [R11, #0x14] (DI_MAR)
(starlet-sram-write32 #x0B8 #xE3A00003) ; MOV R0, #0x03 (DMA|TSTART)
(starlet-sram-write32 #x0BC #xE58B001C) ; STR R0, [R11, #0x1C] (DI_CR execute)
(starlet-sram-write32 #x0C0 #xE59C7014) ; LDR R7, [R12, #0x14] (DI_MAR mirror -> 10004800)
(starlet-sram-write32 #x0C4 #xE59A8038) ; LDR R8, [R10, #0x38] (HW_ARMIRQFLAG -> 00000004)
(starlet-sram-write32 #x0C8 #xE3A0001A) ; MOV R0, #0x1A (W1C TCINT)
(starlet-sram-write32 #x0CC #xE58B0000) ; STR R0, [R11, #0x00] (DI_SR ack)
(starlet-sram-write32 #x0D0 #xE3A00701) ; MOV R0, #0x40000 (W1C +hw-irq-di+)
(starlet-sram-write32 #x0D4 #xE58A0038) ; STR R0, [R10, #0x38] (HW_ARMIRQFLAG ack)
(starlet-sram-write32 #x0D8 #xE3A00C10) ; MOV R0, #0x1000 (0x4000 >> 2)
(starlet-sram-write32 #x0DC #xE58B000C) ; STR R0, [R11, #0x0C] (DI_CMDBUF1)
(starlet-sram-write32 #x0E0 #xE3A00C08) ; MOV R0, #0x800
(starlet-sram-write32 #x0E4 #xE58B0018) ; STR R0, [R11, #0x18] (DI_LENGTH)
(starlet-sram-write32 #x0E8 #xE3A00003) ; MOV R0, #0x03 (DMA|TSTART)
(starlet-sram-write32 #x0EC #xE58B001C) ; STR R0, [R11, #0x1C] (DI_CR execute)
(starlet-sram-write32 #x0F0 #xE59B0000) ; LDR R0, [R11, #0x00] (DI_SR -> 0000000E)
(starlet-sram-write32 #x0F4 #xE5890000) ; STR R0, [R9, #0x00] (SRAM err-sr)
(starlet-sram-write32 #x0F8 #xE59A0038) ; LDR R0, [R10, #0x38] (HW_ARMIRQFLAG -> 00000004)
(starlet-sram-write32 #x0FC #xE5890004) ; STR R0, [R9, #0x04] (SRAM err-irq)
(starlet-sram-write32 #x100 #xE3A0000E) ; MOV R0, #0x0E (W1C DEINT)
(starlet-sram-write32 #x104 #xE58B0000) ; STR R0, [R11, #0x00] (DI_SR ack)
(starlet-sram-write32 #x108 #xE3A00701) ; MOV R0, #0x40000 (W1C +hw-irq-di+)
(starlet-sram-write32 #x10C #xE58A0038) ; STR R0, [R10, #0x38] (HW_ARMIRQFLAG ack)
(starlet-sram-write32 #x110 #xE59F0058) ; LDR R0, =E0000000h (REQUEST_ERROR)
(starlet-sram-write32 #x114 #xE58B0008) ; STR R0, [R11, #0x08] (DI_CMDBUF0)
(starlet-sram-write32 #x118 #xE3A00001) ; MOV R0, #0x01 (TSTART)
(starlet-sram-write32 #x11C #xE58B001C) ; STR R0, [R11, #0x1C] (DI_CR execute)
(starlet-sram-write32 #x120 #xE59B0020) ; LDR R0, [R11, #0x20] (DI_IMM -> 00052100)
(starlet-sram-write32 #x124 #xE5890008) ; STR R0, [R9, #0x08] (SRAM err-code)
(starlet-sram-write32 #x128 #xE3A0001A) ; MOV R0, #0x1A (W1C TCINT)
(starlet-sram-write32 #x12C #xE58B0000) ; STR R0, [R11, #0x00] (DI_SR ack)
(starlet-sram-write32 #x130 #xE3A00701) ; MOV R0, #0x40000 (W1C +hw-irq-di+)
(starlet-sram-write32 #x134 #xE58A0038) ; STR R0, [R10, #0x38] (HW_ARMIRQFLAG ack)
(starlet-sram-write32 #x138 #xE59A0038) ; LDR R0, [R10, #0x38] (HW_ARMIRQFLAG -> 00000000)
(starlet-sram-write32 #x13C #xE589000C) ; STR R0, [R9, #0x0C] (SRAM err-ack)
(starlet-sram-write32 #x140 #xEAFFFFFE) ; B . (done)
(starlet-sram-write32 #x144 #xE1A00000) ; NOP
(starlet-sram-write32 #x148 #xE1A00000) ; NOP
(starlet-sram-write32 #x14C #xE1A00000) ; NOP
(starlet-sram-write32 #x150 #x0D800000) ; HW_BASE
(starlet-sram-write32 #x154 #x0D806000) ; DI_BASE
(starlet-sram-write32 #x158 #x0D006000) ; DI_MIRROR
(starlet-sram-write32 #x15C #x0D400400) ; SRAM_OUT
(starlet-sram-write32 #x160 #xFFFFFFFF) ; ALL_ONES
(starlet-sram-write32 #x164 #xA8000000) ; DVD_READ
(starlet-sram-write32 #x168 #x00010000) ; MEM1_DST
(starlet-sram-write32 #x16C #x10004000) ; MEM2_DST
(starlet-sram-write32 #x170 #xE0000000) ; REQUEST_ERROR

(starlet-step 100)

(format t "di-s0: cvr ~8,'0X sr ~8,'0X irq ~8,'0X ack ~8,'0X mar ~8,'0X len ~8,'0X~%"
        (aref (arm-r *starlet*) 1)
        (aref (arm-r *starlet*) 2)
        (aref (arm-r *starlet*) 3)
        (aref (arm-r *starlet*) 6)
        (aref (arm-r *starlet*) 4)
        (aref (arm-r *starlet*) 5))
(format t "di-s1: mar ~8,'0X/~8,'0X irq ~8,'0X m1 ~8,'0X/~8,'0X m2 ~8,'0X/~8,'0X~%"
        (aref (arm-r *starlet*) 7)
        (sys.gc::gc-read32 #x0C006014)
        (aref (arm-r *starlet*) 8)
        (sys.gc::gc-read32 #x00010000)
        (sys.gc::gc-read32 #x000107FC)
        (sys.gc::gc-read32 #x10004000)
        (sys.gc::gc-read32 #x100047FC))
(format t "di-err: sr ~8,'0X irq ~8,'0X imm ~8,'0X/~8,'0X ack ~8,'0X~%"
        (starlet-sram-read32 #x400)
        (starlet-sram-read32 #x404)
        (starlet-sram-read32 #x408)
        (sys.gc::gc-read32 #x0C006020)
        (starlet-sram-read32 #x40C))
;; Cover-open interrupt on unmount
(starlet-phys-write32 #x0D806004 #x02)
(sys.gc::di-unmount)
(let ((cvr-un (starlet-phys-read32 #x0D806004))
      (irq-un (starlet-phys-read32 #x0D800038)))
  (starlet-phys-write32 #x0D806004 #x06)
  (starlet-phys-write32 #x0D800038 sys.gc::+hw-irq-di+)
  (format t "di-cvr: un ~8,'0X irq ~8,'0X ack ~8,'0X/~8,'0X~%"
          cvr-un irq-un
          (starlet-phys-read32 #x0D806004)
          (starlet-phys-read32 #x0D800038)))
(format t "err: starlet-unmapped ~D gc-unmapped ~D unknown ~D~%"
        *starlet-unmapped* sys.gc::*gc-unmapped* sys.gc::*io-unknown-count*)
