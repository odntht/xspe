;;;; starlet_lle_mmu_ddr.lisp - Wii LLE Slice 6: Starlet ARM926EJ-S 2-level MMU & Hollywood MEM2/DDR controller.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.wii.lle)

(gc-reset)
(starlet-reset)

;; Disable boot0 ROM so FFFF0000h exposes Starlet SRAM offset 0.
(sys.gc::hw-write32 #x18C #x1000)

;; Build ARMv5TEJ 2-level page tables in MEM1:
;;   L1 table: 00004000h (16 KiB, 4096 entries)
;;   L2 table: 00008000h (1 KiB, 256 entries, coarse table for VA 30000000h..300FFFFFh)
(mem-write 32 #x00007FFC #xFFF00C02) ; L1[0xFFF]: VA FFF00000h -> PA FFF00000h (1 MiB section, dom 0)
(mem-write 32 #x00004360 #x0D800C02) ; L1[0x0D8]: VA 0D800000h -> PA 0D800000h (1 MiB section, dom 0)
(mem-write 32 #x00004800 #x00100C02) ; L1[0x200]: VA 20000000h -> PA 00100000h (1 MiB section, dom 0)
(mem-write 32 #x00004C00 #x00008001) ; L1[0x300]: VA 30000000h -> Coarse L2 at 00008000h (dom 0)
(mem-write 32 #x00005400 #x00300C22) ; L1[0x500]: VA 50000000h -> PA 00300000h (1 MiB section, dom 1)

;; L2[1]: 4 KiB small page: VA 30001000h -> PA 00205000h (MEM1)
(mem-write 32 #x00008004 #x00205FF2)
;; L2[0x10..0x1F]: 64 KiB large page: VA 30010000h..3001FFFFh -> PA 10020000h..1002FFFFh (MEM2)
(dotimes (i 16)
  (mem-write 32 (+ #x00008040 (ash i 2)) #x10020FF1))

;; Place remapped code at physical MEM1 00100200h (executed via VA 20000200h):
;;   MOV R11, #0x42
;;   BX  LR
(mem-write 32 #x00100200 #xE3A0B042)
(mem-write 32 #x00100204 #xE12FFF1E)

;; Vector table at FFFF0000h (Starlet SRAM offset 0):
(starlet-sram-write32 #x00 #xEA000006) ; Reset -> B 0x20
(starlet-sram-write32 #x04 #xEAFFFFFE) ; UNDEF -> B .
(starlet-sram-write32 #x08 #xEAFFFFFE) ; SVC   -> B .
(starlet-sram-write32 #x0C #xEAFFFFFE) ; PABT  -> B .
(starlet-sram-write32 #x10 #xEAFFFFFE) ; DABT  -> B .
(starlet-sram-write32 #x14 #xEAFFFFFE)
(starlet-sram-write32 #x18 #xEAFFFFFE) ; IRQ   -> B .
(starlet-sram-write32 #x1C #xEAFFFFFE) ; FIQ   -> B .

;; Main Starlet program at FFFF0020h:
;; Phase 1 (29 steps): set TTBR0/DACR, enable MMU, R/W section + 4K + 64K(MEM2) + DDR regs, BLX VA 20000200h
(starlet-sram-write32 #x20 #xE59F0078) ; LDR R0, [PC, #0x78] -> 00004000h
(starlet-sram-write32 #x24 #xEE020F10) ; MCR p15, 0, R0, c2, c0, 0 (TTBR0)
(starlet-sram-write32 #x28 #xE3A00003) ; MOV R0, #3 (domain 0 manager, domains 1..15 no-access)
(starlet-sram-write32 #x2C #xEE030F10) ; MCR p15, 0, R0, c3, c0, 0 (DACR)
(starlet-sram-write32 #x30 #xEE110F10) ; MRC p15, 0, R0, c1, c0, 0 (SCTLR)
(starlet-sram-write32 #x34 #xE3800001) ; ORR R0, R0, #1 (SCTLR.M = 1)
(starlet-sram-write32 #x38 #xEE010F10) ; MCR p15, 0, R0, c1, c0, 0 (enable MMU)
(starlet-sram-write32 #x3C #xE59F1060) ; LDR R1, [PC, #0x60] -> 20000100h (1 MiB section)
(starlet-sram-write32 #x40 #xE59F2060) ; LDR R2, [PC, #0x60] -> 11223344h
(starlet-sram-write32 #x44 #xE5812000) ; STR R2, [R1, #0]
(starlet-sram-write32 #x48 #xE5913000) ; LDR R3, [R1, #0]
(starlet-sram-write32 #x4C #xE59F1058) ; LDR R1, [PC, #0x58] -> 30001234h (4 KiB small page)
(starlet-sram-write32 #x50 #xE59F2058) ; LDR R2, [PC, #0x58] -> 55667788h
(starlet-sram-write32 #x54 #xE5812000) ; STR R2, [R1, #0]
(starlet-sram-write32 #x58 #xE5914000) ; LDR R4, [R1, #0]
(starlet-sram-write32 #x5C #xE59F1050) ; LDR R1, [PC, #0x50] -> 30013450h (64 KiB large page -> MEM2)
(starlet-sram-write32 #x60 #xE59F2050) ; LDR R2, [PC, #0x50] -> 99AABBCCh
(starlet-sram-write32 #x64 #xE5812000) ; STR R2, [R1, #0]
(starlet-sram-write32 #x68 #xE5915000) ; LDR R5, [R1, #0]
(starlet-sram-write32 #x6C #xE59F6048) ; LDR R6, [PC, #0x48] -> 0D8B4200h (Hollywood MEM2/DDR base)
(starlet-sram-write32 #x70 #xE5967020) ; LDR R7, [R6, #0x20] -> MEM_DDR_INIT ready
(starlet-sram-write32 #x74 #xE59F2044) ; LDR R2, [PC, #0x44] -> 00010055h
(starlet-sram-write32 #x78 #xE5862008) ; STR R2, [R6, #0x08] -> MEM_COMPAT/MEM_PROT
(starlet-sram-write32 #x7C #xE5968008) ; LDR R8, [R6, #0x08] -> readback
(starlet-sram-write32 #x80 #xE59F003C) ; LDR R0, [PC, #0x3C] -> 20000200h (remapped code VA)
(starlet-sram-write32 #x84 #xE12FFF30) ; BLX R0
;; Phase 2 (3 steps): TLB invalidate + reload remapped 4 KiB page
(starlet-sram-write32 #x88 #xEE080F17) ; MCR p15, 0, R0, c8, c7, 0 (invalidate unified TLB)
(starlet-sram-write32 #x8C #xE59F1018) ; LDR R1, [PC, #0x18] -> 30001234h
(starlet-sram-write32 #x90 #xE5919000) ; LDR R9, [R1, #0]
;; Phase 3 (2 steps): unmapped VA 40000000h -> Section Translation Fault (Data Abort)
(starlet-sram-write32 #x94 #xE59F102C) ; LDR R1, [PC, #0x2C] -> 40000000h
(starlet-sram-write32 #x98 #xE591A000) ; LDR R10, [R1, #0]

;; Literal pool at FFFF00A0h:
(starlet-sram-write32 #xA0 #x00004000)
(starlet-sram-write32 #xA4 #x20000100)
(starlet-sram-write32 #xA8 #x11223344)
(starlet-sram-write32 #xAC #x30001234)
(starlet-sram-write32 #xB0 #x55667788)
(starlet-sram-write32 #xB4 #x30013450)
(starlet-sram-write32 #xB8 #x99AABBCC)
(starlet-sram-write32 #xBC #x0D8B4200)
(starlet-sram-write32 #xC0 #x00010055)
(starlet-sram-write32 #xC4 #x20000200)
(starlet-sram-write32 #xC8 #x40000000)

;; 1. Execute Phase 1 (29 steps) and verify MMU mappings, remapped code exec, and DDR init/readback.
(starlet-step 29)
(format t "mmu-phase1: r3 ~8,'0X r4 ~8,'0X r5 ~8,'0X r7 ~8,'0X r8 ~8,'0X r11 ~2,'0X pa-sec ~8,'0X pa-4k ~8,'0X pa-64k ~8,'0X~%"
        (aref (arm-r *starlet*) 3)
        (aref (arm-r *starlet*) 4)
        (aref (arm-r *starlet*) 5)
        (aref (arm-r *starlet*) 7)
        (aref (arm-r *starlet*) 8)
        (aref (arm-r *starlet*) 11)
        (starlet-phys-read32 #x00100100)
        (starlet-phys-read32 #x00205234)
        (starlet-phys-read32 #x10023450))

;; 2. Remap L2[1] from PA 00205000h to PA 00206000h and verify TLB hit before c8 invalidate & new PA after.
(mem-write 32 #x00206234 #xCAFEBABE)
(mem-write 32 #x00008004 #x00206FF2)
(let ((stale (arm-bus-read32 #x30001234)))
  (starlet-step 3)
  (format t "mmu-tlb: stale ~8,'0X fresh ~8,'0X~%"
          stale (aref (arm-r *starlet*) 9)))

;; 3. Execute Phase 3 (2 steps): unmapped VA 40000000h raises Data Abort with DFSR=5, FAR=40000000h.
(starlet-step 2)
(format t "mmu-tfault: pc ~8,'0X mode ~2,'0X lr ~8,'0X dfsr ~8,'0X far ~8,'0X faults ~D~%"
        (arm-pc *starlet*)
        (logand (arm-cpsr *starlet*) #x1F)
        (aref (arm-r *starlet*) 14)
        (aref (arm-cp15 *starlet*) +cp15-dfsr+)
        (aref (arm-cp15 *starlet*) +cp15-far+)
        *starlet-mmu-faults*)

;; 4. Verify Domain 1 no-access fault on VA 50000000h (DFSR=19h, FAR=50000000h).
(arm-bus-read32 #x50000000)
(format t "mmu-dfault: exc ~D dfsr ~8,'0X far ~8,'0X faults ~D~%"
        (arm-exc *starlet*)
        (aref (arm-cp15 *starlet*) +cp15-dfsr+)
        (aref (arm-cp15 *starlet*) +cp15-far+)
        *starlet-mmu-faults*)
(setf (arm-exc *starlet*) 0)

;; 5. Verify Hollywood MEM2/DDR controller 16-bit & 32-bit R/W and ready-bit retention.
(arm-bus-write16 #x0D8B420A #x0007)
(arm-bus-write16 #x0D8B420C #x1000)
(arm-bus-write16 #x0D8B420E #x13FF)
(arm-bus-write32 #x0D8B4220 #x00000010)
(format t "ddr-regs: prot ~8,'0X range ~8,'0X init ~8,'0X phy ~8,'0X unmapped ~D unknown ~D~%"
        (arm-bus-read32 #x0D8B4208)
        (arm-bus-read32 #x0D8B420C)
        (arm-bus-read32 #x0D8B4220)
        (arm-bus-read32 #x0D8B4288)
        *starlet-unmapped*
        sys.gc::*io-unknown-count*)
