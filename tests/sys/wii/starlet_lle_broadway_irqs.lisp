;;;; starlet_lle_broadway_irqs.lisp - Wii LLE Slice 14: Starlet->Broadway Hollywood IRQ & MEM2 protection/parity bringup.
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

;; Disable boot0 ROM so Starlet executes internal SRAM at FFFF0000h.
(sys.gc::hw-write32 #x18C #x1000)
;; Enable Starlet big-endian mode (CP15 SCTLR.B = 1) to match Broadway MEM2 word order.
(setf (aref (arm-cp15 *starlet*) +cp15-control+)
      (logior (aref (arm-cp15 *starlet*) +cp15-control+) #x80))

;; Hold Broadway in reset (active-low RSTB_CPU bit 4 | SRSTB_CPU bit 5 cleared).
(sys.gc::hw-write32 #x194 (logandc2 #xFFFFFFFF #x30))

;; Clear MEM2 mailbox area.
(dotimes (i 10)
  (sys.gc::gc-write32 (+ #x10006000 (ash i 2)) 0))

;; Starlet vector table at FFFF0000h (SRAM offset 0):
(starlet-sram-write32 #x00 #xEA000006) ; Reset -> B 0x20
(starlet-sram-write32 #x04 #xEAFFFFFE) ; UND   -> B .
(starlet-sram-write32 #x08 #xEAFFFFFE) ; SVC   -> B .
(starlet-sram-write32 #x0C #xEAFFFFFE) ; PABT  -> B .
(starlet-sram-write32 #x10 #xEAFFFFFE) ; DABT  -> B .
(starlet-sram-write32 #x14 #xEAFFFFFE)
(starlet-sram-write32 #x18 #xEAFFFFFE) ; IRQ   -> B .
(starlet-sram-write32 #x1C #xEAFFFFFE) ; FIQ   -> B .

;; Starlet configures HW_AHBPROT/HW_AIPPROT/HW_PPCIRQMASK, writes MEM2 test words,
;; triggers Hollywood timer alarm (+hw-irq-timer+ -> HW_PPCIRQFLAG -> PI +int-acr+),
;; clears its own HW_ARMIRQFLAG bit 0, then releases Broadway from reset.
(starlet-sram-write32 #x020 #xE59FA058) ; LDR R10, =0D800000h (HW_BASE)
(starlet-sram-write32 #x024 #xE59FB058) ; LDR R11, =10006000h (MEM2_BASE)
(starlet-sram-write32 #x028 #xE59F0058) ; LDR R0,  =FFFFFFFFh
(starlet-sram-write32 #x02C #xE58A0038) ; STR R0, [R10, #0x38] (clear HW_ARMIRQFLAG)
(starlet-sram-write32 #x030 #xE58A0030) ; STR R0, [R10, #0x30] (clear HW_PPCIRQFLAG)
(starlet-sram-write32 #x034 #xE3A00001) ; MOV R0, #1
(starlet-sram-write32 #x038 #xE58A0064) ; STR R0, [R10, #0x64] (HW_AHBPROT = 1)
(starlet-sram-write32 #x03C #xE58A0070) ; STR R0, [R10, #0x70] (HW_AIPPROT = 1)
(starlet-sram-write32 #x040 #xE58A0034) ; STR R0, [R10, #0x34] (HW_PPCIRQMASK = +hw-irq-timer+)
(starlet-sram-write32 #x044 #xE59F0040) ; LDR R0,  =CAFE1234h
(starlet-sram-write32 #x048 #xE58B0000) ; STR R0, [R11, #0x00] (MEM2[0])
(starlet-sram-write32 #x04C #xE59F003C) ; LDR R0,  =55AA33CCh
(starlet-sram-write32 #x050 #xE58B0008) ; STR R0, [R11, #0x08] (MEM2[8])
(starlet-sram-write32 #x054 #xE3A00010) ; MOV R0, #0x10
(starlet-sram-write32 #x058 #xE58A0010) ; STR R0, [R10, #0x10] (HW_TIMER = 10h)
(starlet-sram-write32 #x05C #xE58A0014) ; STR R0, [R10, #0x14] (HW_ALARM = 10h -> fire timer IRQ)
(starlet-sram-write32 #x060 #xE3A00001) ; MOV R0, #1 (+hw-irq-timer+)
(starlet-sram-write32 #x064 #xE58A0038) ; STR R0, [R10, #0x38] (W1C HW_ARMIRQFLAG only)
(starlet-sram-write32 #x068 #xE59A1194) ; LDR R1, [R10, #0x194] (HW_RESETS)
(starlet-sram-write32 #x06C #xE3811030) ; ORR R1, R1, #0x30 (release RSTB_CPU|SRSTB_CPU)
(starlet-sram-write32 #x070 #xE58A1194) ; STR R1, [R10, #0x194] (HW_RESETS)
(starlet-sram-write32 #x074 #xEAFFFFFE) ; B .

;; Literal pool at FFFF0080h:
(starlet-sram-write32 #x080 #x0D800000) ; HW_BASE
(starlet-sram-write32 #x084 #x10006000) ; MEM2_BASE
(starlet-sram-write32 #x088 #xFFFFFFFF) ; ALL_ONES
(starlet-sram-write32 #x08C #xCAFE1234) ; MEM2_MAGIC0
(starlet-sram-write32 #x090 #x55AA33CC) ; MEM2_MAGIC1

;; Broadway external interrupt handler at physical 00000500h (real mode, MSR[DR]=0):
(write-ppc-words
 #x00000500
 (sys.gc::ppu-assemble
  '((lis 10 #x0D00)
    (lwz 11 #x30 10)                     ; HW_PPCIRQFLAG -> 00000001
    (lis 12 #x1000) (ori 12 12 #x6000)
    (stw 11 #x1C 12)                     ; save HW_PPCIRQFLAG at 1000601Ch
    (li 9 1)
    (stw 9 #x20 12)                      ; done flag = 1 at 10006020h
    (stw 9 #x30 10)                      ; W1C HW_PPCIRQFLAG (+hw-irq-timer+)
    (lis 10 #x0C00) (ori 10 10 #x3000)
    (li 9 #x4000)
    (stw 9 0 10)                         ; W1C PI_INTSR (+int-acr+)
    (rfi))
  #x500))

;; Broadway main at physical 00004000h (EA 80004000h):
(write-ppc-words
 #x00004000
 (sys.gc::ppu-assemble
  '((lis 5 #x9000) (ori 5 5 #x6000)      ; DBAT4 cached MEM2
    (lis 6 #xD000) (ori 6 6 #x6000)      ; DBAT5 uncached MEM2
    (lwz 7 0 5)                          ; read CAFE1234 via DBAT4
    (ori 7 7 #xFFFF)                     ; CAFEFFFF
    (stw 7 4 6)                          ; write CAFEFFFF via DBAT5
    (lwz 8 8 6)                          ; read 55AA33CC via DBAT5
    (stw 8 #x0C 5)                       ; echo 55AA33CC via DBAT4
    (lis 3 #xCD00)
    (lwz 4 #x64 3) (stw 4 #x10 6)        ; HW_AHBPROT -> 10006010h
    (lwz 4 #x70 3) (stw 4 #x14 6)        ; HW_AIPPROT -> 10006014h
    (lwz 4 #x34 3) (stw 4 #x18 6)        ; HW_PPCIRQMASK -> 10006018h
    (lis 3 #xCC00) (ori 3 3 #x3000)
    (li 4 #x4000) (stw 4 4 3)            ; PI_INTMR = +int-acr+
    (mfmsr 4) (ori 4 4 #x8000) (mtmsr 4) ; MSR[EE] = 1
    wait
    (lwz 9 #x20 6)
    (cmpwi 9 0)
    (beq wait)
    spin
    (b spin))
  #x80004000))

(sys.gc::broadway-start-at #x80004000)

;; 1. Verify Broadway stays in reset before Starlet writes HW_RESETS.
(starlet-step-dual 4 1)
(format t "pre: in-reset ~D done ~D~%"
        (if (sys.gc::hw-ppc-in-reset-p) 1 0)
        (sys.gc::gc-read32 #x10006020))

;; 2. Run dual-CPU interleaved execution through Hollywood IRQ delivery and MEM2 verification.
(starlet-step-dual 256 2)
(format t "prot: ahb ~8,'0X aip ~8,'0X mask ~8,'0X~%"
        (sys.gc::gc-read32 #x10006010)
        (sys.gc::gc-read32 #x10006014)
        (sys.gc::gc-read32 #x10006018))
(format t "mem2: m0 ~8,'0X echo ~8,'0X m1 ~8,'0X m1-echo ~8,'0X~%"
        (sys.gc::gc-read32 #x10006000)
        (sys.gc::gc-read32 #x10006004)
        (sys.gc::gc-read32 #x10006008)
        (sys.gc::gc-read32 #x1000600C))
(format t "irq: flag ~8,'0X done ~D ppc-post ~8,'0X arm-post ~8,'0X in-reset ~D~%"
        (sys.gc::gc-read32 #x1000601C)
        (sys.gc::gc-read32 #x10006020)
        (sys.gc::hw-read32 #x030)
        (sys.gc::hw-read32 #x038)
        (if (sys.gc::hw-ppc-in-reset-p) 1 0))
(format t "err: arm-unmap ~D gc-unmap ~D unknown ~D~%"
        *starlet-unmapped* sys.gc::*gc-unmapped* sys.gc::*io-unknown-count*)
