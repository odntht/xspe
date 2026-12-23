;;;; starlet_lle_boot0_boot2_sysmenu.lisp - Wii LLE Slice 21: full Starlet boot0 -> boot1 -> boot2 -> IOS -> Broadway PPC boot chain.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.wii.lle)

(defun write-ppc-words (pa words)
  (let ((a pa))
    (dolist (w words)
      (sys.gc::gc-write32 a w)
      (setq a (+ a 4)))))

(gc-reset)
(sys.gc::dol-boot)
(starlet-reset)

;; Hold Broadway in reset (active-low RSTB_CPU bit 4 | SRSTB_CPU bit 5 cleared).
(sys.gc::hw-write32 #x194 (logandc2 #xFFFFFFFF #x30))
;; Seed SEEPROM word 0 (boot2 key/version marker).
(starlet-set-seeprom-word 0 #x5A3C)

;; ---- Stage 1: Seed encrypted boot1 in NAND page 0 and boot0 ROM at FFFF0000h ----
;; boot1 (64B = 16 ARM words): writes B0071001h to SRAM 0D400800h and halts (keeps Broadway in reset).
(let ((boot1-words '(#xE59F0018 #xE59F1018 #xE5801000 #xE59F2014
                     #xE5923000 #xE3833030 #xE1A00000 #xEAFFFFFE
                     #x0D400800 #xB0071001 #x0D800194 #x00000000
                     #x00000000 #x00000000 #x00000000 #x00000000))
      (off 0))
  (dolist (w boot1-words)
    (sys.gc::gc-write32 (+ #x10008000 off) w)
    (setq off (+ off 4))))

;; Compute SHA-1(boot1) into OTP 0..4 and seed boot1 AES-128 key into OTP 5..8.
(sys.gc::hw-write32 #x30008 #x67452301)
(sys.gc::hw-write32 #x3000C #xEFCDAB89)
(sys.gc::hw-write32 #x30010 #x98BADCFE)
(sys.gc::hw-write32 #x30014 #x10325476)
(sys.gc::hw-write32 #x30018 #xC3D2E1F0)
(sys.gc::hw-write32 #x30004 #x10008000)
(sys.gc::hw-write32 #x30000 #x80000000)
(dotimes (i 5)
  (starlet-set-otp-word i (sys.gc::hw-read32 (+ #x30008 (ash i 2)))))

(let ((key-words '(#x00112233 #x44556677 #x8899AABB #xCCDDEEFF))
      (slot 5))
  (dolist (k key-words)
    (starlet-set-otp-word slot k)
    (sys.gc::hw-write32 #x2000C k)
    (setq slot (+ slot 1))))
(dotimes (i 4) (sys.gc::hw-write32 #x20010 0))
(sys.gc::hw-write32 #x20004 #x10008000)
(sys.gc::hw-write32 #x20008 #x10008100)
(sys.gc::hw-write32 #x20000 #x90000003)
(dotimes (i 64)
  (starlet-nand-poke8 0 i (sys.gc::gc-read8 (+ #x10008100 i))))

;; Scrub AES/SHA state and clear ARM IRQs so boot0 reads OTP itself.
(dotimes (i 4)
  (sys.gc::hw-write32 #x2000C 0)
  (sys.gc::hw-write32 #x20010 0))
(dotimes (i 16)
  (setf (aref sys.gc::*hw-aes-cur-iv* i) 0))
(dotimes (i 5)
  (sys.gc::hw-write32 (+ #x30008 (ash i 2)) 0))
(sys.gc::hw-write32 #x038 #xFFFFFFFF)

;; Load ARM926EJ-S boot0 ROM at FFFF0000h (unmaps boot0 via HW_BOOT0 bit 12 and jumps to boot1).
(let ((boot0-words
       '(#xE59FA140 #xE59FB140 #xE59FC140 #xE59F9140
         #xE59F8140 #xE59F7140 #xE59F0140 #xE58A0038
         #xE3A02005 #xE3820102 #xE58A01EC #xE59A11F0
         #xE58C100C #xE2822001 #xE3520009 #xBAFFFFF8
         #xE3A00000 #xE58C0010 #xE58C0010 #xE58C0010
         #xE58C0010 #xE58B0008 #xE58B000C #xE58B8010
         #xE59F10FC #xE58B1000 #xE59A1038 #xE5871004
         #xE3A01002 #xE58A1038 #xE58C8004 #xE58C8008
         #xE59F10E0 #xE58C1000 #xE59A1038 #xE5871008
         #xE3A01004 #xE58A1038 #xE59F10CC #xE5891008
         #xE59F10C8 #xE589100C #xE59F10C4 #xE5891010
         #xE59F10C0 #xE5891014 #xE59F10BC #xE5891018
         #xE5898004 #xE59F10B4 #xE5891000 #xE59A1038
         #xE587100C #xE3A01008 #xE58A1038 #xE3A02000
         #xE3A04000 #xE2895008 #xE3820102 #xE58A01EC
         #xE59A11F0 #xE1A03102 #xE7956003 #xE0211006
         #xE1844001 #xE2822001 #xE3520005 #xBAFFFFF5
         #xE3540000 #x1A000008 #xE3A01001 #xE5871010
         #xE59F305C #xE59F105C #xE5831000 #xE59F1058
         #xE5831004 #xE3A00C10 #xE12FFF13 #xE3A01000
         #xE5871010 #xEAFFFFFE #x0D800000 #x0D010000
         #x0D020000 #x0D030000 #x0D400400 #x0D400800
         #xFFFFFFFF #xC0302040 #xD8000003 #x67452301
         #xEFCDAB89 #x98BADCFE #x10325476 #xC3D2E1F0
         #xC0000000 #x0D4003F0 #xE58A018C #xE12FFF18))
      (off 0))
  (dolist (w boot0-words)
    (starlet-boot0-write32 off w)
    (setq off (+ off 4))))

(format t "pre-boot: in-reset ~D seeprom ~4,'0X boot0-reg ~8,'0X mem1-3100 ~8,'0X ios-ver ~8,'0X~%"
        (if (sys.gc::hw-ppc-in-reset-p) 1 0)
        (sys.gc::hw-get-seeprom-word 0)
        (sys.gc::hw-read32 #x18C)
        (sys.gc::gc-read32 #x00003100)
        (sys.gc::gc-read32 #x00003140))

;; Run boot0 -> boot1 (Broadway remains in reset).
(sys.gc::hw-write32 #x10000 #x9F000000) ; start | 5 address bytes | 00h: the page that the program's 30h reads
(starlet-step-dual 128 2)
(format t "boot0-boot1: nand-irq ~8,'0X aes-irq ~8,'0X sha-irq ~8,'0X sha-ok ~D boot0-reg ~8,'0X boot1-magic ~8,'0X in-reset ~D~%"
        (starlet-sram-read32 #x804)
        (starlet-sram-read32 #x808)
        (starlet-sram-read32 #x80C)
        (starlet-sram-read32 #x810)
        (sys.gc::hw-read32 #x18C)
        (starlet-sram-read32 #x800)
        (if (sys.gc::hw-ppc-in-reset-p) 1 0))

;; ---- Stage 2: boot2/IOS encrypted NAND page 1 -> AES-128-CBC + SHA-1 -> stage IOS in MEM2 + MEM2 prot ----
(let ((magic #xB0072002))
  (dotimes (i 32)
    (let ((w (if (= i 0) magic (wrap 32 (+ #x20020000 i))))
          (pa (+ #x10008000 (ash i 2))))
      (sys.gc::gc-write32 pa w))))

;; Compute SHA-1(boot2) into OTP 0..4 and seed boot2 AES-128 key into OTP 5..8.
(sys.gc::hw-write32 #x30008 #x67452301)
(sys.gc::hw-write32 #x3000C #xEFCDAB89)
(sys.gc::hw-write32 #x30010 #x98BADCFE)
(sys.gc::hw-write32 #x30014 #x10325476)
(sys.gc::hw-write32 #x30018 #xC3D2E1F0)
(sys.gc::hw-write32 #x30004 #x10008000)
(sys.gc::hw-write32 #x30000 #x80000001) ; EXEC | 2 blocks (128B)
(dotimes (i 5)
  (starlet-set-otp-word i (sys.gc::hw-read32 (+ #x30008 (ash i 2)))))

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

;; Program encrypted boot2 to NAND page 1 via HW_NAND_CTRL.
(sys.gc::hw-write32 #x038 #xFFFFFFFF)
(sys.gc::hw-write32 #x10008 #x00000000)
(sys.gc::hw-write32 #x1000C #x00000001)
(sys.gc::hw-write32 #x10010 #x10008100)
(sys.gc::hw-write32 #x10000 #x9F804080)
(sys.gc::hw-write32 #x10000 #xC0108000)

;; Scrub AES/SHA state and clear ARM IRQs.
(dotimes (i 4)
  (sys.gc::hw-write32 #x2000C 0)
  (sys.gc::hw-write32 #x20010 0))
(dotimes (i 16)
  (setf (aref sys.gc::*hw-aes-cur-iv* i) 0))
(dotimes (i 5)
  (sys.gc::hw-write32 (+ #x30008 (ash i 2)) 0))
(sys.gc::hw-write32 #x038 #xFFFFFFFF)

;; boot0 is already unmapped (HW_BOOT0 bit 12); load boot2 verifier in Starlet SRAM at FFFF0000h.
(starlet-sram-write32 #x00 #xEA000006) ; Reset -> B 0x20
(starlet-sram-write32 #x04 #xEAFFFFFE)
(starlet-sram-write32 #x08 #xEAFFFFFE)
(starlet-sram-write32 #x0C #xEAFFFFFE)
(starlet-sram-write32 #x10 #xEAFFFFFE)
(starlet-sram-write32 #x14 #xEAFFFFFE)
(starlet-sram-write32 #x18 #xEAFFFFFE)
(starlet-sram-write32 #x1C #xEAFFFFFE)

(starlet-sram-write32 #x020 #xE59FA158) ; LDR R10, =0D800000h
(starlet-sram-write32 #x024 #xE59FB158) ; LDR R11, =0D010000h
(starlet-sram-write32 #x028 #xE59FC158) ; LDR R12, =0D020000h
(starlet-sram-write32 #x02C #xE59F9158) ; LDR R9,  =0D030000h
(starlet-sram-write32 #x030 #xE59F8158) ; LDR R8,  =0D400400h
(starlet-sram-write32 #x034 #xE59F7158) ; LDR R7,  =0D400800h
(starlet-sram-write32 #x038 #xE59F017C) ; LDR R0,  =FFFFFFFFh
(starlet-sram-write32 #x03C #xE58A0038) ; STR R0,  [R10, #0x38]
(starlet-sram-write32 #x040 #xE3A02005) ; MOV R2, #5
(starlet-sram-write32 #x044 #xE3820102) ; ORR R0, R2, #0x80000000
(starlet-sram-write32 #x048 #xE58A01EC) ; STR R0, [R10, #0x1EC]
(starlet-sram-write32 #x04C #xE59A11F0) ; LDR R1, [R10, #0x1F0]
(starlet-sram-write32 #x050 #xE58C100C) ; STR R1, [R12, #0x0C]
(starlet-sram-write32 #x054 #xE2822001) ; ADD R2, R2, #1
(starlet-sram-write32 #x058 #xE3520009) ; CMP R2, #9
(starlet-sram-write32 #x05C #xBAFFFFF8) ; BLT otp_loop
(starlet-sram-write32 #x060 #xE3A00000) ; MOV R0, #0
(starlet-sram-write32 #x064 #xE58C0010)
(starlet-sram-write32 #x068 #xE58C0010)
(starlet-sram-write32 #x06C #xE58C0010)
(starlet-sram-write32 #x070 #xE58C0010)
(starlet-sram-write32 #x074 #xE58B0008)
(starlet-sram-write32 #x078 #xE3A01001)
(starlet-sram-write32 #x07C #xE58B100C)
(starlet-sram-write32 #x080 #xE58B8010)
(starlet-sram-write32 #x084 #xE59F110C)
(starlet-sram-write32 #x088 #xE58B1000)
(starlet-sram-write32 #x08C #xE59A1038)
(starlet-sram-write32 #x090 #xE5871000)
(starlet-sram-write32 #x094 #xE3A01002)
(starlet-sram-write32 #x098 #xE58A1038)
(starlet-sram-write32 #x09C #xE58C8004)
(starlet-sram-write32 #x0A0 #xE58C8008)
(starlet-sram-write32 #x0A4 #xE59F10F0)
(starlet-sram-write32 #x0A8 #xE58C1000)
(starlet-sram-write32 #x0AC #xE3A01004)
(starlet-sram-write32 #x0B0 #xE58A1038)
(starlet-sram-write32 #x0B4 #xE59F10E4)
(starlet-sram-write32 #x0B8 #xE58C1000)
(starlet-sram-write32 #x0BC #xE59A1038)
(starlet-sram-write32 #x0C0 #xE5871004)
(starlet-sram-write32 #x0C4 #xE3A01004)
(starlet-sram-write32 #x0C8 #xE58A1038)
(starlet-sram-write32 #x0CC #xE59F10D4)
(starlet-sram-write32 #x0D0 #xE5891008)
(starlet-sram-write32 #x0D4 #xE59F10D0)
(starlet-sram-write32 #x0D8 #xE589100C)
(starlet-sram-write32 #x0DC #xE59F10CC)
(starlet-sram-write32 #x0E0 #xE5891010)
(starlet-sram-write32 #x0E4 #xE59F10C8)
(starlet-sram-write32 #x0E8 #xE5891014)
(starlet-sram-write32 #x0EC #xE59F10C4)
(starlet-sram-write32 #x0F0 #xE5891018)
(starlet-sram-write32 #x0F4 #xE5898004)
(starlet-sram-write32 #x0F8 #xE59F10A4)
(starlet-sram-write32 #x0FC #xE5891000)
(starlet-sram-write32 #x100 #xE59A1038)
(starlet-sram-write32 #x104 #xE5871008)
(starlet-sram-write32 #x108 #xE3A01008)
(starlet-sram-write32 #x10C #xE58A1038)
(starlet-sram-write32 #x110 #xE3A02000)
(starlet-sram-write32 #x114 #xE3A04000)
(starlet-sram-write32 #x118 #xE2895008)
(starlet-sram-write32 #x11C #xE3820102)
(starlet-sram-write32 #x120 #xE58A01EC)
(starlet-sram-write32 #x124 #xE59A11F0)
(starlet-sram-write32 #x128 #xE7956102)
(starlet-sram-write32 #x12C #xE0211006)
(starlet-sram-write32 #x130 #xE1844001)
(starlet-sram-write32 #x134 #xE2822001)
(starlet-sram-write32 #x138 #xE3520005)
(starlet-sram-write32 #x13C #xBAFFFFF6)
(starlet-sram-write32 #x140 #xE3540000)
(starlet-sram-write32 #x144 #x1A000002)
(starlet-sram-write32 #x148 #xE3A01001)
(starlet-sram-write32 #x14C #xE587100C)
(starlet-sram-write32 #x150 #xEAFFFFFE)
(starlet-sram-write32 #x154 #xE3A01000)
(starlet-sram-write32 #x158 #xE587100C)
(starlet-sram-write32 #x15C #xEAFFFFFE)

(starlet-sram-write32 #x180 #x0D800000)
(starlet-sram-write32 #x184 #x0D010000)
(starlet-sram-write32 #x188 #x0D020000)
(starlet-sram-write32 #x18C #x0D030000)
(starlet-sram-write32 #x190 #x0D400400)
(starlet-sram-write32 #x194 #x0D400800)
(starlet-sram-write32 #x198 #xC0302080)
(starlet-sram-write32 #x19C #xD8000003)
(starlet-sram-write32 #x1A0 #xDC000003)
(starlet-sram-write32 #x1A4 #xC0000001)
(starlet-sram-write32 #x1A8 #x67452301)
(starlet-sram-write32 #x1AC #xEFCDAB89)
(starlet-sram-write32 #x1B0 #x98BADCFE)
(starlet-sram-write32 #x1B4 #x10325476)
(starlet-sram-write32 #x1B8 #xC3D2E1F0)
(starlet-sram-write32 #x1BC #xFFFFFFFF)

(setf (arm-pc *starlet*) +starlet-high-base+
      (arm-cpsr *starlet*) #xD3)
(sys.gc::hw-write32 #x10000 #x9F000000) ; start | 5 address bytes | 00h: the page that the program's 30h reads
(starlet-step 200)

;; Stage verified boot2/IOS kernel image into MEM2 (10010000h) and enable Hollywood MEM2 protection.
(dotimes (i 32)
  (sys.gc::gc-write32 (+ #x10010000 (ash i 2))
                      (starlet-sram-read32 (+ #x400 (ash i 2)))))
(starlet-phys-write32 #x0D8B4208 #x00010055)

(format t "boot2-ios: magic ~8,'0X nand-irq ~8,'0X aes-irq ~8,'0X sha-irq ~8,'0X sha-ok ~D mem2-ios ~8,'0X mem2-prot ~8,'0X~%"
        (starlet-sram-read32 #x400)
        (starlet-sram-read32 #x800)
        (starlet-sram-read32 #x804)
        (starlet-sram-read32 #x808)
        (starlet-sram-read32 #x80C)
        (sys.gc::gc-read32 #x10010000)
        (starlet-phys-read32 #x0D8B4208))

;; ---- Stage 3: IOS kernel -> Broadway PPC entry + HW_RESETS release + live IPC X1/Y1/Y2/X2 roundtrip ----
(starlet-set-ipc-lle 1)
(sys.gc::hw-write32 #x038 #xFFFFFFFF)
(setf (arm-pc *starlet*) +starlet-high-base+
      (arm-cpsr *starlet*) #xD3)

(starlet-sram-write32 #x00 #xEA00000E) ; Reset -> FFFF0040h
(starlet-sram-write32 #x04 #xEAFFFFFE)
(starlet-sram-write32 #x08 #xEAFFFFFE)
(starlet-sram-write32 #x0C #xEAFFFFFE)
(starlet-sram-write32 #x10 #xEAFFFFFE)
(starlet-sram-write32 #x14 #xEAFFFFFE)
(starlet-sram-write32 #x18 #xEA000018) ; IRQ   -> FFFF0080h
(starlet-sram-write32 #x1C #xEAFFFFFE)

;; Starlet IOS reset handler: enable IPC IRQs, release Broadway (HW_RESETS bits 4 & 5), WFI loop.
(starlet-sram-write32 #x40 #xE59F0028)
(starlet-sram-write32 #x44 #xE3A01030)
(starlet-sram-write32 #x48 #xE580100C)
(starlet-sram-write32 #x4C #xE3A01102)
(starlet-sram-write32 #x50 #xE580103C)
(starlet-sram-write32 #x54 #xE321F053)
(starlet-sram-write32 #x58 #xE5901194)
(starlet-sram-write32 #x5C #xE3811030)
(starlet-sram-write32 #x60 #xE5801194)
(starlet-sram-write32 #x64 #xE3A00000)
(starlet-sram-write32 #x68 #xEE070F90)
(starlet-sram-write32 #x6C #xEAFFFFFD)
(starlet-sram-write32 #x70 #x0D800000)

;; Starlet IOS IRQ handler: X1 doorbell reply (cmd ^ C0DE0000h) + X2 ack.
(starlet-sram-write32 #x80 #xE59F0068)
(starlet-sram-write32 #x84 #xE590400C)
(starlet-sram-write32 #x88 #xE3140001)
(starlet-sram-write32 #x8C #x0A00000A)
(starlet-sram-write32 #x90 #xE5901000)
(starlet-sram-write32 #x94 #xE5912000)
(starlet-sram-write32 #x98 #xE59F3054)
(starlet-sram-write32 #x9C #xE0222003)
(starlet-sram-write32 #xA0 #xE5812004)
(starlet-sram-write32 #xA4 #xE5912020)
(starlet-sram-write32 #xA8 #xE2822001)
(starlet-sram-write32 #xAC #xE5812020)
(starlet-sram-write32 #xB0 #xE5801008)
(starlet-sram-write32 #xB4 #xE3A03037)
(starlet-sram-write32 #xB8 #xE580300C)
(starlet-sram-write32 #xBC #xE3140008)
(starlet-sram-write32 #xC0 #x0A000005)
(starlet-sram-write32 #xC4 #xE5901008)
(starlet-sram-write32 #xC8 #xE5912024)
(starlet-sram-write32 #xCC #xE2822001)
(starlet-sram-write32 #xD0 #xE5812024)
(starlet-sram-write32 #xD4 #xE3A03038)
(starlet-sram-write32 #xD8 #xE580300C)
(starlet-sram-write32 #xDC #xE3A03102)
(starlet-sram-write32 #xE0 #xE5803038)
(starlet-sram-write32 #xE4 #xE25EF004)
(starlet-sram-write32 #xF0 #x0D800000)
(starlet-sram-write32 #xF4 #xC0DE0000)

(sys.gc::gc-write32 #x10004010 0)
(sys.gc::gc-write32 #x10004014 0)
(sys.gc::gc-write32 #x10004020 0)
(sys.gc::gc-write32 #x10004024 0)

;; Broadway external interrupt handler at 00000500h.
(write-ppc-words
 #x00000500
 (sys.gc::ppu-assemble
  '((lis 10 #x0D00)
    (lwz 11 #x08 10)
    (lwz 12 4 11)
    (stw 12 #x10 11)
    (li 9 1)
    (stw 9 #x14 11)
    (li 9 #x3E)
    (stw 9 #x04 10)
    (lis 9 #x4000)
    (stw 9 #x30 10)
    (lis 10 #x0C00) (ori 10 10 #x3000)
    (li 9 #x4000)
    (stw 9 0 10)
    (rfi))
  #x500))

;; Broadway entry image at 00004000h (EA 80004000h).
(write-ppc-words
 #x00004000
 (sys.gc::ppu-assemble
  '((lis 3 #xCC00) (ori 3 3 #x3000)
    (li 4 -1) (stw 4 0 3)
    (li 4 #x4000) (stw 4 4 3)
    (lis 3 #xCD00)
    (lis 4 #x4000) (stw 4 #x34 3)
    (mfmsr 4) (ori 4 4 #x8000) (mtmsr 4)
    (lis 5 #xD000) (ori 5 5 #x4000)
    (li 6 #x42) (stw 6 0 5)
    (li 6 -1) (stw 6 4 5)
    (li 6 0) (stw 6 #x14 5)
    (lis 6 #x1000) (ori 6 6 #x4000)
    (stw 6 0 3)
    (li 6 #x31) (stw 6 4 3)
    wait
    (lwz 7 #x14 5)
    (cmpwi 7 0)
    (beq wait)
    spin
    (b spin))
  #x80004000))

(setf (sys.gc::ppu-pc sys.gc::*cpu*) #x80004000)

(starlet-step-dual 4 1)
(format t "handoff-pre: in-reset ~D done ~D~%"
        (if (sys.gc::hw-ppc-in-reset-p) 1 0)
        (sys.gc::gc-read32 #x10004014))

(starlet-step-dual 512 2)
(format t "handoff-post: in-reset ~D reply-mem2 ~8,'0X reply-irq ~8,'0X done ~D count1 ~D count2 ~D~%"
        (if (sys.gc::hw-ppc-in-reset-p) 1 0)
        (sys.gc::gc-read32 #x10004004)
        (sys.gc::gc-read32 #x10004010)
        (sys.gc::gc-read32 #x10004014)
        (sys.gc::gc-read32 #x10004020)
        (sys.gc::gc-read32 #x10004024))
(format t "irq-clean: armirq ~8,'0X ppcirq ~8,'0X arm-unmap ~D gc-unmap ~D unknown ~D~%"
        (sys.gc::hw-read32 #x038)
        (sys.gc::hw-read32 #x030)
        *starlet-unmapped*
        sys.gc::*gc-unmapped*
        sys.gc::*io-unknown-count*)
