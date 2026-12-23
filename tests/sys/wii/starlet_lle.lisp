;;;; starlet_lle.lisp - Wii LLE Slice 3: Starlet ARM926EJ-S boot0 window, SRAM, MEM1, and IPC IRQ.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.wii.lle)

(gc-reset)
(starlet-reset)

;; 0. The core's two pins at reset: the high vectors (SCTLR.V, bit 13) and big-endian (SCTLR.B, bit 7).
(let ((c (aref (arm-cp15 *starlet*) +cp15-control+)))
  (format t "starlet-reset: hivecs ~D big-endian ~D~%" (ldb (byte 1 13) c) (ldb (byte 1 7) c)))

;; 1. Populate boot0 ROM word 0 and Starlet SRAM program at offset 0 (FFFF0000h when boot0 disabled).
(starlet-boot0-write32 0 #xB0070001)
;;   FFFF0000: LDR R0, [PC, #0x20]   ; -> 00001000h (MEM1 addr)
;;   FFFF0004: LDR R1, [PC, #0x20]   ; -> CAFEBABEh (magic payload)
;;   FFFF0008: STR R1, [R0, #0]      ; MEM1[1000h] = CAFEBABEh, the word Broadway reads
;;   FFFF000C: LDR R2, [PC, #0x1C]   ; -> 0D800000h (Hollywood MMIO base)
;;   FFFF0010: STR R0, [R2, #8]      ; HW_IPC_ARMMSG = 00001000h
;;   FFFF0014: MOV R3, #0x04         ; Y1 (bit 2)
;;   FFFF0018: STR R3, [R2, #0x0C]   ; HW_IPC_ARMCTRL = Y1 -> raises PPC IPC IRQ
;;   FFFF001C: B .
(starlet-sram-write32 #x00 #xE59F0020)
(starlet-sram-write32 #x04 #xE59F1020)
(starlet-sram-write32 #x08 #xE5801000)
(starlet-sram-write32 #x0C #xE59F201C)
(starlet-sram-write32 #x10 #xE5820008)
(starlet-sram-write32 #x14 #xE3A03004)
(starlet-sram-write32 #x18 #xE582300C)
(starlet-sram-write32 #x1C #xEAFFFFFE)
(starlet-sram-write32 #x28 #x00001000)
(starlet-sram-write32 #x2C #xCAFEBABE)
(starlet-sram-write32 #x30 #x0D800000)

;; 2. Verify boot0 ROM window is active while HW_BOOT0 bit 12 is clear, and read-only.
(let ((before (arm-bus-read32 #xFFFF0000)))
  (arm-bus-write32 #xFFFF0000 #xDEADBEEF)
  (format t "boot0-active: before ~8,'0X after-write ~8,'0X~%"
          before (arm-bus-read32 #xFFFF0000)))

;; 3. Set HW_BOOT0 bit 12 to disable boot0 ROM and expose Starlet SRAM at FFFF0000h.
(sys.gc::hw-write32 #x18C #x1000)
(format t "boot0-disabled: ffff0000 ~8,'0X sram0 ~8,'0X~%"
        (arm-bus-read32 #xFFFF0000) (arm-bus-read32 #x0D400000))

;; 4. Clear pending PI causes and enable Broadway IPC IRQ (IY1 in HW_IPC_PPCCTRL, +hw-irq-ipc+ in HW_PPCIRQMASK).
(gc-write32 #x0C003000 #xFFFFFFFF)
(sys.gc::hw-write32 #x034 sys.gc::+hw-irq-ipc+)
(sys.gc::hw-write32 #x004 #x10)

;; 5. Step Starlet through the SRAM program.
(starlet-step 8)
(format t "starlet-run: insns ~D mem1 ~8,'0X armmsg ~8,'0X ppcctrl ~2,'0X irqflag ~8,'0X pi ~8,'0X~%"
        *starlet-insns*
        (gc-read32 #x00001000)
        (sys.gc::hw-read32 #x008)
        (sys.gc::hw-read32 #x004)
        (sys.gc::hw-read32 #x030)
        (gc-read32 #x0C003000))

;; 6. Verify Starlet IRQ line reflects (HW_ARMIRQFLAG & HW_ARMIRQMASK).
(arm-bus-write32 #x0D80003C sys.gc::+hw-irq-arm-ipc+)
(setq sys.gc::*hw-arm-irq-flag* sys.gc::+hw-irq-arm-ipc+)
(starlet-update-irqs)
(let ((raised (arm-irq-line *starlet*)))
  (arm-bus-write32 #x0D800038 sys.gc::+hw-irq-arm-ipc+)
  (format t "starlet-irq: raised ~D cleared ~D unmapped ~D~%"
          raised (arm-irq-line *starlet*) *starlet-unmapped*))

;; 7. HW_SRNPROT bit 5 (#x20) changes over the SRAM's two parts in the mirror at FFFE0000h-FFFFFFFFh ([MINI] memory.c
;; dma_addr, mini.ld): set, FFFF0000h is the SRAM's start, its 64 KiB whole, and FFFE0000h the 32 KiB behind them.
(starlet-sram-write32 #x10000 #xAABBCCDD)
(starlet-sram-write32 #x0FFFC #x0FF0FFFC)
(starlet-sram-write32 #x17FFC #x17FF7FFC)
(defun mirror (bit)
  (sys.gc::hw-write32 #x060 bit)
  (loop for a in '(#xFFFE0000 #xFFFE7FFC #xFFFEFFFC #xFFFF0000 #xFFFF7FFC #xFFFFFFFC) collect (arm-bus-read32 a)))
(let ((n *starlet-unmapped*))
  (format t "srnprot-mirror: set~{ ~8,'0X~}~%" (mirror #x20))
  ;; the bit clear: what the code does, and no source: *(unverified)*. [WIIBREW] says of the bit "Enables the SRAM mirror at
  ;; 0xfffe0000 when set", by which the first three words here would be answered by nothing
  (format t "srnprot-mirror: clr~{ ~8,'0X~}~%" (mirror #x00))
  (sys.gc::hw-write32 #x060 #x20)
  (format t "srnprot-mirror: ~D of the 12 answered by nothing~%" (- *starlet-unmapped* n))
  (setq *starlet-unmapped* n))

;; 8. A word is the same to Broadway and to Starlet, and a half or a byte counts from its top.
(arm-bus-write32 #x00002000 #x11223344)
(arm-bus-write16 #x00002004 #x5566)
(arm-bus-write8 #x00002007 #x88)
(arm-bus-write32 #x0D400100 #x99AABBCC)
(format t "starlet-endian: mem1 ~8,'0X ~8,'0X half ~4,'0X ~4,'0X byte ~2,'0X ~2,'0X sram ~4,'0X ~2,'0X~%"
        (gc-read32 #x00002000) (gc-read32 #x00002004)
        (arm-bus-read16 #x00002000) (arm-bus-read16 #x00002002) (arm-bus-read8 #x00002000) (arm-bus-read8 #x00002003)
        (arm-bus-read16 #x0D400100) (arm-bus-read8 #x0D400103))

;; 9. Bytes and halves of a register: the lowest address is its top ([MINI] hollywood.h MEM_FLUSHREQ, MEM_FLUSHACK: two
;; halves of one word, 0D8B4228h and 0D8B422Ah).
(arm-bus-write32 #x0D800008 #x00000000)
(arm-bus-write8 #x0D800008 #x34)
(arm-bus-write8 #x0D800009 #x12)
(arm-bus-write16 #x0D80000A #xABCD)
(format t "mmio-subword: val ~8,'0X halves ~4,'0X ~4,'0X unmapped ~D~%"
        (arm-bus-read32 #x0D800008) (arm-bus-read16 #x0D800008) (arm-bus-read16 #x0D80000A) *starlet-unmapped*)

;; 10. Verify HW_ARMFIQMASK (#x040) asserts/clears Starlet FIQ line.
(arm-bus-write32 #x0D800040 sys.gc::+hw-irq-arm-ipc+)
(setq sys.gc::*hw-arm-irq-flag* sys.gc::+hw-irq-arm-ipc+)
(starlet-update-irqs)
(let ((raised (arm-fiq-line *starlet*)))
  (arm-bus-write32 #x0D800038 sys.gc::+hw-irq-arm-ipc+)
  (format t "starlet-fiq: raised ~D cleared ~D unmapped ~D~%"
          raised (arm-fiq-line *starlet*) *starlet-unmapped*))
