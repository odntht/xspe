;;;; starlet_lle_boot2_crypto.lisp - Wii LLE Slice 11: Starlet NAND erase/program/read + chained AES-128-CBC/SHA-1 boot2 verification.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.wii.lle)

(gc-reset)
(starlet-reset)

;; 1. Verify NAND Block Erase (cmd D0h) erases NAND data without clobbering SEEPROM.
(starlet-set-seeprom-word 0 #x5A3C)
(starlet-nand-poke8 1 0 #x12)
(sys.gc::hw-write32 #x10000 #x9C600000) ; start | 3 address bytes | 60h
(sys.gc::hw-write32 #x10000 #x80D08000) ; start | D0h | wait
(format t "erase-seeprom: ~4,'0X nand-erased ~2,'0X~%"
        (sys.gc::hw-get-seeprom-word 0)
        (aref sys.gc::*hw-nand-data* (ash 1 11)))

;; 2. Seed 128-byte plaintext boot2 payload (32 words = 8 AES blocks = 2 SHA-1 blocks) in MEM2 staging.
(let ((magic #xB0072002))
  (dotimes (i 32)
    (let ((w (if (= i 0) magic (wrap 32 (+ #x20020000 i))))
          (pa (+ #x10008000 (ash i 2))))
      (sys.gc::gc-write32 pa w))))

;; Compute expected SHA-1 digest of plaintext boot2 (2 blocks = 128B) and store in OTP words 0..4.
(sys.gc::hw-write32 #x30008 #x67452301)
(sys.gc::hw-write32 #x3000C #xEFCDAB89)
(sys.gc::hw-write32 #x30010 #x98BADCFE)
(sys.gc::hw-write32 #x30014 #x10325476)
(sys.gc::hw-write32 #x30018 #xC3D2E1F0)
(sys.gc::hw-write32 #x30004 #x10008000)
(sys.gc::hw-write32 #x30000 #x80000001) ; EXEC | 2 blocks (128B)
(dotimes (i 5)
  (starlet-set-otp-word i (sys.gc::hw-read32 (+ #x30008 (ash i 2)))))

;; Seed boot2 AES-128 key into OTP words 5..8, encrypt 128B with zero IV, and program NAND page 1 via HW_NAND_CTRL.
(let ((key-words '(#x11223344 #x55667788 #x99AABBCC #xDDEEFF00))
      (slot 5))
  (dolist (k key-words)
    (starlet-set-otp-word slot k)
    (sys.gc::hw-write32 #x2000C k)
    (setq slot (+ slot 1))))
(dotimes (i 4) (sys.gc::hw-write32 #x20010 0))
(sys.gc::hw-write32 #x20004 #x10008000)
(sys.gc::hw-write32 #x20008 #x10008100)
(sys.gc::hw-write32 #x20000 #x90000007) ; EXEC | ENABLE | ENC | 8 blocks (128B)

(sys.gc::hw-write32 #x038 #xFFFFFFFF)
(sys.gc::hw-write32 #x10008 #x00000000)
(sys.gc::hw-write32 #x1000C #x00000001) ; page 1
(sys.gc::hw-write32 #x10010 #x10008100) ; encrypted staging buf
(sys.gc::hw-write32 #x10000 #x9F804080) ; start | 5 address bytes | 80h | to the chip | 128 bytes
(sys.gc::hw-write32 #x10000 #xC0108000) ; start | interrupt | 10h | wait
(format t "nand-prog-irq: ~8,'0X~%"
        (sys.gc::hw-read32 #x038))

;; Scrub AES key/IV/cur-IV and SHA state so Starlet must read OTP and decrypt/hash SRAM itself.
(dotimes (i 4)
  (sys.gc::hw-write32 #x2000C 0)
  (sys.gc::hw-write32 #x20010 0))
(dotimes (i 16)
  (setf (aref sys.gc::*hw-aes-cur-iv* i) 0))
(dotimes (i 5)
  (sys.gc::hw-write32 (+ #x30008 (ash i 2)) 0))
(sys.gc::hw-write32 #x038 #xFFFFFFFF)

;; 3. Disable boot0 ROM so FFFF0000h exposes Starlet SRAM offset 0.
(sys.gc::hw-write32 #x18C #x1000)

;; Vector table at FFFF0000h:
(starlet-sram-write32 #x00 #xEA000006) ; Reset -> B 0x20
(starlet-sram-write32 #x04 #xEAFFFFFE) ; UNDEF -> B .
(starlet-sram-write32 #x08 #xEAFFFFFE) ; SVC   -> B .
(starlet-sram-write32 #x0C #xEAFFFFFE) ; PABT  -> B .
(starlet-sram-write32 #x10 #xEAFFFFFE) ; DABT  -> B .
(starlet-sram-write32 #x14 #xEAFFFFFE)
(starlet-sram-write32 #x18 #xEAFFFFFE) ; IRQ   -> B .
(starlet-sram-write32 #x1C #xEAFFFFFE) ; FIQ   -> B .

;; Starlet ARM926EJ-S boot1 -> boot2 chained crypto verification program at FFFF0020h:
(starlet-sram-write32 #x020 #xE59FA158) ; LDR R10, =0D800000h (HW_BASE)
(starlet-sram-write32 #x024 #xE59FB158) ; LDR R11, =0D010000h (NAND_BASE)
(starlet-sram-write32 #x028 #xE59FC158) ; LDR R12, =0D020000h (AES_BASE)
(starlet-sram-write32 #x02C #xE59F9158) ; LDR R9,  =0D030000h (SHA_BASE)
(starlet-sram-write32 #x030 #xE59F8158) ; LDR R8,  =0D400400h (BUF_PA)
(starlet-sram-write32 #x034 #xE59F7158) ; LDR R7,  =0D400800h (OUT_PA)
(starlet-sram-write32 #x038 #xE59F017C) ; LDR R0,  =FFFFFFFFh
(starlet-sram-write32 #x03C #xE58A0038) ; STR R0,  [R10, #0x38] (clear HW_ARMIRQFLAG)
(starlet-sram-write32 #x040 #xE3A02005) ; MOV R2, #5
(starlet-sram-write32 #x044 #xE3820102) ; ORR R0, R2, #0x80000000
(starlet-sram-write32 #x048 #xE58A01EC) ; STR R0, [R10, #0x1EC] (HW_OTP_CMD)
(starlet-sram-write32 #x04C #xE59A11F0) ; LDR R1, [R10, #0x1F0] (HW_OTP_DATA)
(starlet-sram-write32 #x050 #xE58C100C) ; STR R1, [R12, #0x0C]  (HW_AES_KEY)
(starlet-sram-write32 #x054 #xE2822001) ; ADD R2, R2, #1
(starlet-sram-write32 #x058 #xE3520009) ; CMP R2, #9
(starlet-sram-write32 #x05C #xBAFFFFF8) ; BLT otp_loop
(starlet-sram-write32 #x060 #xE3A00000) ; MOV R0, #0
(starlet-sram-write32 #x064 #xE58C0010) ; STR R0, [R12, #0x10] (IV0=0)
(starlet-sram-write32 #x068 #xE58C0010) ; STR R0, [R12, #0x10] (IV1=0)
(starlet-sram-write32 #x06C #xE58C0010) ; STR R0, [R12, #0x10] (IV2=0)
(starlet-sram-write32 #x070 #xE58C0010) ; STR R0, [R12, #0x10] (IV3=0)
(starlet-sram-write32 #x074 #xE58B0008) ; STR R0, [R11, #0x08] (ADDR0=0)
(starlet-sram-write32 #x078 #xE3A01001) ; MOV R1, #1
(starlet-sram-write32 #x07C #xE58B100C) ; STR R1, [R11, #0x0C] (ADDR1=1)
(starlet-sram-write32 #x080 #xE58B8010) ; STR R8, [R11, #0x10] (DATABUF=0D400400h)
(starlet-sram-write32 #x084 #xE59F110C) ; LDR R1, =D0300080h
(starlet-sram-write32 #x088 #xE58B1000) ; STR R1, [R11, #0x00] (NAND EXEC)
(starlet-sram-write32 #x08C #xE59A1038) ; LDR R1, [R10, #0x38] (HW_ARMIRQFLAG)
(starlet-sram-write32 #x090 #xE5871000) ; STR R1, [R7, #0x00]  (save nand-irq)
(starlet-sram-write32 #x094 #xE3A01002) ; MOV R1, #2 (+hw-irq-nand+)
(starlet-sram-write32 #x098 #xE58A1038) ; STR R1, [R10, #0x38] (W1C nand-irq)
(starlet-sram-write32 #x09C #xE58C8004) ; STR R8, [R12, #0x04] (AES_SRC=0D400400h)
(starlet-sram-write32 #x0A0 #xE58C8008) ; STR R8, [R12, #0x08] (AES_DST=0D400400h)
(starlet-sram-write32 #x0A4 #xE59F10F0) ; LDR R1, =D8000003h (fresh IV, 64B)
(starlet-sram-write32 #x0A8 #xE58C1000) ; STR R1, [R12, #0x00] (AES EXEC 0)
(starlet-sram-write32 #x0AC #xE3A01004) ; MOV R1, #4 (+hw-irq-aes+)
(starlet-sram-write32 #x0B0 #xE58A1038) ; STR R1, [R10, #0x38] (W1C aes-irq 0)
(starlet-sram-write32 #x0B4 #xE59F10E4) ; LDR R1, =DC000003h (CHAIN_IV=1, 64B)
(starlet-sram-write32 #x0B8 #xE58C1000) ; STR R1, [R12, #0x00] (AES EXEC 1)
(starlet-sram-write32 #x0BC #xE59A1038) ; LDR R1, [R10, #0x38] (HW_ARMIRQFLAG)
(starlet-sram-write32 #x0C0 #xE5871004) ; STR R1, [R7, #0x04]  (save aes-irq)
(starlet-sram-write32 #x0C4 #xE3A01004) ; MOV R1, #4 (+hw-irq-aes+)
(starlet-sram-write32 #x0C8 #xE58A1038) ; STR R1, [R10, #0x38] (W1C aes-irq 1)
(starlet-sram-write32 #x0CC #xE59F10D4) ; LDR R1, =67452301h
(starlet-sram-write32 #x0D0 #xE5891008) ; STR R1, [R9, #0x08]
(starlet-sram-write32 #x0D4 #xE59F10D0) ; LDR R1, =EFCDAB89h
(starlet-sram-write32 #x0D8 #xE589100C) ; STR R1, [R9, #0x0C]
(starlet-sram-write32 #x0DC #xE59F10CC) ; LDR R1, =98BADCFEh
(starlet-sram-write32 #x0E0 #xE5891010) ; STR R1, [R9, #0x10]
(starlet-sram-write32 #x0E4 #xE59F10C8) ; LDR R1, =10325476h
(starlet-sram-write32 #x0E8 #xE5891014) ; STR R1, [R9, #0x14]
(starlet-sram-write32 #x0EC #xE59F10C4) ; LDR R1, =C3D2E1F0h
(starlet-sram-write32 #x0F0 #xE5891018) ; STR R1, [R9, #0x18]
(starlet-sram-write32 #x0F4 #xE5898004) ; STR R8, [R9, #0x04]  (SHA_SRC=0D400400h)
(starlet-sram-write32 #x0F8 #xE59F10A4) ; LDR R1, =C0000001h (2 blocks, IRQ)
(starlet-sram-write32 #x0FC #xE5891000) ; STR R1, [R9, #0x00]  (SHA EXEC)
(starlet-sram-write32 #x100 #xE59A1038) ; LDR R1, [R10, #0x38] (HW_ARMIRQFLAG)
(starlet-sram-write32 #x104 #xE5871008) ; STR R1, [R7, #0x08]  (save sha-irq)
(starlet-sram-write32 #x108 #xE3A01008) ; MOV R1, #8 (+hw-irq-sha+)
(starlet-sram-write32 #x10C #xE58A1038) ; STR R1, [R10, #0x38] (W1C sha-irq)
(starlet-sram-write32 #x110 #xE3A02000) ; MOV R2, #0
(starlet-sram-write32 #x114 #xE3A04000) ; MOV R4, #0 (diff accumulator)
(starlet-sram-write32 #x118 #xE2895008) ; ADD R5, R9, #8 (HW_SHA_H0)
(starlet-sram-write32 #x11C #xE3820102) ; ORR R0, R2, #0x80000000
(starlet-sram-write32 #x120 #xE58A01EC) ; STR R0, [R10, #0x1EC] (HW_OTP_CMD)
(starlet-sram-write32 #x124 #xE59A11F0) ; LDR R1, [R10, #0x1F0] (HW_OTP_DATA)
(starlet-sram-write32 #x128 #xE7956102) ; LDR R6, [R5, R2, LSL #2]
(starlet-sram-write32 #x12C #xE0211006) ; EOR R1, R1, R6
(starlet-sram-write32 #x130 #xE1844001) ; ORR R4, R4, R1
(starlet-sram-write32 #x134 #xE2822001) ; ADD R2, R2, #1
(starlet-sram-write32 #x138 #xE3520005) ; CMP R2, #5
(starlet-sram-write32 #x13C #xBAFFFFF6) ; BLT sha_loop
(starlet-sram-write32 #x140 #xE3540000) ; CMP R4, #0
(starlet-sram-write32 #x144 #x1A000002) ; BNE fail
(starlet-sram-write32 #x148 #xE3A01001) ; MOV R1, #1
(starlet-sram-write32 #x14C #xE587100C) ; STR R1, [R7, #0x0C] (sha-ok=1)
(starlet-sram-write32 #x150 #xEAFFFFFE) ; B .
(starlet-sram-write32 #x154 #xE3A01000) ; MOV R1, #0
(starlet-sram-write32 #x158 #xE587100C) ; STR R1, [R7, #0x0C] (sha-ok=0)
(starlet-sram-write32 #x15C #xEAFFFFFE) ; B .

;; Literal pool at FFFF0180h:
(starlet-sram-write32 #x180 #x0D800000) ; HW_BASE
(starlet-sram-write32 #x184 #x0D010000) ; NAND_BASE
(starlet-sram-write32 #x188 #x0D020000) ; AES_BASE
(starlet-sram-write32 #x18C #x0D030000) ; SHA_BASE
(starlet-sram-write32 #x190 #x0D400400) ; BUF_PA
(starlet-sram-write32 #x194 #x0D400800) ; OUT_PA
(starlet-sram-write32 #x198 #xC0302080) ; NAND_CMD
(starlet-sram-write32 #x19C #xD8000003) ; AES_DEC0
(starlet-sram-write32 #x1A0 #xDC000003) ; AES_DEC1
(starlet-sram-write32 #x1A4 #xC0000001) ; SHA_CMD
(starlet-sram-write32 #x1A8 #x67452301) ; H0
(starlet-sram-write32 #x1AC #xEFCDAB89) ; H1
(starlet-sram-write32 #x1B0 #x98BADCFE) ; H2
(starlet-sram-write32 #x1B4 #x10325476) ; H3
(starlet-sram-write32 #x1B8 #xC3D2E1F0) ; H4
(starlet-sram-write32 #x1BC #xFFFFFFFF) ; ALL_ONES

(sys.gc::hw-write32 #x10000 #x9F000000) ; start | 5 address bytes | 00h: the page that the program's 30h reads
(starlet-step 200)

(format t "boot2: magic ~8,'0X nand-irq ~8,'0X aes-irq ~8,'0X sha-irq ~8,'0X sha-ok ~D~%"
        (starlet-sram-read32 #x400)
        (starlet-sram-read32 #x800)
        (starlet-sram-read32 #x804)
        (starlet-sram-read32 #x808)
        (starlet-sram-read32 #x80C))
(format t "err: starlet-unmapped ~D gc-unmapped ~D unknown ~D~%"
        *starlet-unmapped* sys.gc::*gc-unmapped* sys.gc::*io-unknown-count*)
