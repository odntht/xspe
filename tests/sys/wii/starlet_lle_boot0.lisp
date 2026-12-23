;;;; starlet_lle_boot0.lisp - Wii LLE Slice 5: Starlet SRAM DMA (NAND/AES/SHA), HW_RESETS Broadway reset-line control, and boot0 -> boot1 coldboot.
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

;; 1. Seed plaintext boot1 (64 bytes = 16 ARM words = 4 AES blocks = 1 SHA-1 block) into MEM2 staging:
;;      0D400400: LDR R0, [PC, #0x18]  ; -> 0D400800h (status scratch)
;;      0D400404: LDR R1, [PC, #0x18]  ; -> B0071001h (boot1 magic)
;;      0D400408: STR R1, [R0, #0]
;;      0D40040C: LDR R2, [PC, #0x14]  ; -> 0D800194h (HW_RESETS)
;;      0D400410: LDR R3, [R2, #0]
;;      0D400414: ORR R3, R3, #0x30    ; release RSTB_CPU (bit 4) + SRSTB_CPU (bit 5)
;;      0D400418: STR R3, [R2, #0]
;;      0D40041C: B .
(let ((boot1-words '(#xE59F0018 #xE59F1018 #xE5801000 #xE59F2014
                     #xE5923000 #xE3833030 #xE5823000 #xEAFFFFFE
                     #x0D400800 #xB0071001 #x0D800194 #x00000000
                     #x00000000 #x00000000 #x00000000 #x00000000))
      (off 0))
  (dolist (w boot1-words)
    (sys.gc::gc-write32 (+ #x10008000 off) w)
    (setq off (+ off 4))))

;; Compute expected SHA-1 digest of plaintext boot1 and store in OTP words 0..4.
(sys.gc::hw-write32 #x30008 #x67452301)
(sys.gc::hw-write32 #x3000C #xEFCDAB89)
(sys.gc::hw-write32 #x30010 #x98BADCFE)
(sys.gc::hw-write32 #x30014 #x10325476)
(sys.gc::hw-write32 #x30018 #xC3D2E1F0)
(sys.gc::hw-write32 #x30004 #x10008000)
(sys.gc::hw-write32 #x30000 #x80000000)
(dotimes (i 5)
  (starlet-set-otp-word i (sys.gc::hw-read32 (+ #x30008 (ash i 2)))))

;; Seed boot1 AES-128 key into OTP words 5..8, encrypt boot1 (zero IV), and poke into NAND page 0.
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

;; Scrub AES key/IV and SHA state so boot0 must read OTP and hash SRAM itself.
(dotimes (i 4)
  (sys.gc::hw-write32 #x2000C 0)
  (sys.gc::hw-write32 #x20010 0))
(dotimes (i 5)
  (sys.gc::hw-write32 (+ #x30008 (ash i 2)) 0))
(sys.gc::hw-write32 #x038 #xFFFFFFFF)

;; 2. Load ARM926EJ-S boot0 ROM at FFFF0000h:
;;    - Reads boot1 AES key from OTP words 5..8 into HW_AES_KEY (0D02000Ch), zero IV
;;    - DMAs encrypted boot1 (64B) from NAND page 0 into SRAM 0D400400h, records +hw-irq-nand+
;;    - Decrypts boot1 in-place in SRAM via Hollywood AES, records +hw-irq-aes+
;;    - Hashes decrypted boot1 in SRAM via Hollywood SHA-1, records +hw-irq-sha+
;;    - Verifies H0..H4 against OTP words 0..4, writes match flag to SRAM 0D400810h
;;    - Emits 2-insn unmap+jump trampoline at SRAM 0D4003F0h to set HW_BOOT0 bit 12 and BX boot1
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

;; 3. Place Broadway test program at physical 00004000h (EA 80004000h) and hold Broadway in reset.
(write-ppc-words
 #x00004000
 (sys.gc::ppu-assemble
  '((lis 3 #x8000)
    (lis 4 #xCAFE)
    (ori 4 4 #x0001)
    (stw 4 #x1000 3)
    spin
    (b spin))
  #x80004000))
(sys.gc::gc-write32 #x00001000 0)
(setf (sys.gc::ppu-pc sys.gc::*cpu*) #x80004000)
(sys.gc::hw-write32 #x194 (logandc2 #xFFFFFFFF #x30)) ; hold Broadway in reset (RSTB_CPU=0, SRSTB_CPU=0)

;; 4. Step 16 dual ticks: boot0 is running, Broadway must remain halted in reset.
(sys.gc::hw-write32 #x10000 #x9F000000) ; start | 5 address bytes | 00h: the page that the program's 30h reads
(starlet-step-dual 16 1)
(format t "pre-reset: in-reset ~D ppc-pc ~8,'0X mem1 ~8,'0X boot0-reg ~8,'0X boot0-w0 ~8,'0X~%"
        (if (sys.gc::hw-ppc-in-reset-p) 1 0)
        (sys.gc::ppu-pc sys.gc::*cpu*)
        (sys.gc::gc-read32 #x00001000)
        (sys.gc::hw-read32 #x18C)
        (arm-bus-read32 #xFFFF0000))

;; 5. Step 128 dual ticks (256 ARM insns): boot0 finishes -> unmaps boot0 -> boot1 releases Broadway -> Broadway runs.
(starlet-step-dual 128 2)
(format t "boot0-stage: nand-irq ~8,'0X aes-irq ~8,'0X sha-irq ~8,'0X sha-ok ~D boot0-reg ~8,'0X ffff0000 ~8,'0X~%"
        (starlet-sram-read32 #x804)
        (starlet-sram-read32 #x808)
        (starlet-sram-read32 #x80C)
        (starlet-sram-read32 #x810)
        (sys.gc::hw-read32 #x18C)
        (arm-bus-read32 #xFFFF0000))
(format t "boot1-ppc: boot1-magic ~8,'0X in-reset ~D resets ~8,'0X mem1 ~8,'0X arm-unmap ~D gc-unmap ~D~%"
        (starlet-sram-read32 #x800)
        (if (sys.gc::hw-ppc-in-reset-p) 1 0)
        (sys.gc::hw-read32 #x194)
        (sys.gc::gc-read32 #x00001000)
        *starlet-unmapped*
        sys.gc::*gc-unmapped*)

;; 6. Verify Hollywood NAND Read ID DMA into high SRAM mirror FFFF0000h (now exposed after HW_BOOT0 bit 12).
(sys.gc::hw-write32 #x10010 #xFFFF0000)
(sys.gc::hw-write32 #x10000 #x81902004) ; start | 1 address byte | 90h | from the chip | 4 bytes
(format t "sram-mirror-dma: id ~8,'0X~%"
        (starlet-sram-read32 0))
