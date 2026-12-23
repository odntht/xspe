;;;; starlet_lle_ios_handoff.lisp - Wii LLE Slice 12: Starlet HW_RESETS Broadway handoff & bidirectional IOS IPC (X1/Y1/Y2/X2) IRQ roundtrip.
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
(starlet-set-ipc-lle 1)

;; Disable boot0 ROM so Starlet executes internal SRAM at FFFF0000h.
(sys.gc::hw-write32 #x18C #x1000)

;; Hold Broadway in reset (active-low RSTB_CPU bit 4 | SRSTB_CPU bit 5 cleared).
(sys.gc::hw-write32 #x194 (logandc2 #xFFFFFFFF #x30))

;; Starlet vector table at FFFF0000h (SRAM offset 0):
(starlet-sram-write32 #x00 #xEA00000E) ; Reset -> FFFF0040h
(starlet-sram-write32 #x04 #xEAFFFFFE) ; UND   -> B .
(starlet-sram-write32 #x08 #xEAFFFFFE) ; SVC   -> B .
(starlet-sram-write32 #x0C #xEAFFFFFE) ; PABT  -> B .
(starlet-sram-write32 #x10 #xEAFFFFFE) ; DABT  -> B .
(starlet-sram-write32 #x14 #xEAFFFFFE) ; rsvd  -> B .
(starlet-sram-write32 #x18 #xEA000018) ; IRQ   -> FFFF0080h
(starlet-sram-write32 #x1C #xEAFFFFFE) ; FIQ   -> B .

;; Starlet reset handler at FFFF0040h:
;;   enable HW_IPC_ARMCTRL = IX1|IX2 (#x30), HW_ARMIRQMASK = +hw-irq-ipc+,
;;   clear CPSR.I, release Broadway via HW_RESETS (bits 4 & 5), then enter WFI loop.
(starlet-sram-write32 #x40 #xE59F0028) ; LDR R0, =0D800000h (HW_BASE)
(starlet-sram-write32 #x44 #xE3A01030) ; MOV R1, #0x30 (IY1|IY2)
(starlet-sram-write32 #x48 #xE580100C) ; STR R1, [R0, #0x0C] (HW_IPC_ARMCTRL)
(starlet-sram-write32 #x4C #xE3A01102) ; MOV R1, #0x80000000 ; +hw-irq-arm-ipc+
(starlet-sram-write32 #x50 #xE580103C) ; STR R1, [R0, #0x3C] (HW_ARMIRQMASK)
(starlet-sram-write32 #x54 #xE321F053) ; MSR CPSR_c, #0x53 (SVC, IRQ enabled)
(starlet-sram-write32 #x58 #xE5901194) ; LDR R1, [R0, #0x194] (HW_RESETS)
(starlet-sram-write32 #x5C #xE3811030) ; ORR R1, R1, #0x30 (release RSTB_CPU|SRSTB_CPU)
(starlet-sram-write32 #x60 #xE5801194) ; STR R1, [R0, #0x194] (HW_RESETS)
(starlet-sram-write32 #x64 #xE3A00000) ; MOV R0, #0
(starlet-sram-write32 #x68 #xEE070F90) ; MCR p15,0,R0,c7,c0,4 (WFI)
(starlet-sram-write32 #x6C #xEAFFFFFD) ; B FFFF0068h
(starlet-sram-write32 #x70 #x0D800000) ; HW_BASE

;; Starlet IRQ handler at FFFF0080h:
;;   Handles X1 request (computes reply = cmd ^ C0DE0000h, count1++, ARMMSG = req_pa,
;;   ARMCTRL = IX2|IX1|Y2|X1|Y1) and X2 reply-ack (count2++, ARMCTRL = IX2|IX1|X2). Starlet has
;;   the flags in an order of its own: Y1 (0), X2 (1), X1 (2), Y2 (3) ([MINI] ipc.c).
(starlet-sram-write32 #x80 #xE59F0068) ; LDR R0, =0D800000h (HW_BASE)
(starlet-sram-write32 #x84 #xE590400C) ; LDR R4, [R0, #0x0C] (HW_IPC_ARMCTRL)
(starlet-sram-write32 #x88 #xE3140004) ; TST R4, #0x04 (X1 request?)
(starlet-sram-write32 #x8C #x0A00000A) ; BEQ check_x2
(starlet-sram-write32 #x90 #xE5901000) ; LDR R1, [R0, #0x00] (HW_IPC_PPCMSG)
(starlet-sram-write32 #x94 #xE5912000) ; LDR R2, [R1, #0x00] (cmd)
(starlet-sram-write32 #x98 #xE59F3054) ; LDR R3, =C0DE0000h (XOR mask)
(starlet-sram-write32 #x9C #xE0222003) ; EOR R2, R2, R3
(starlet-sram-write32 #xA0 #xE5812004) ; STR R2, [R1, #0x04] (reply)
(starlet-sram-write32 #xA4 #xE5912020) ; LDR R2, [R1, #0x20] (count1)
(starlet-sram-write32 #xA8 #xE2822001) ; ADD R2, R2, #1
(starlet-sram-write32 #xAC #xE5812020) ; STR R2, [R1, #0x20] (count1)
(starlet-sram-write32 #xB0 #xE5801008) ; STR R1, [R0, #0x08] (HW_IPC_ARMMSG)
(starlet-sram-write32 #xB4 #xE3A0303D) ; MOV R3, #0x3D (IX2|IX1|Y2|X1|Y1)
(starlet-sram-write32 #xB8 #xE580300C) ; STR R3, [R0, #0x0C] (HW_IPC_ARMCTRL)
(starlet-sram-write32 #xBC #xE3140002) ; TST R4, #0x02 (X2 reply ack?)
(starlet-sram-write32 #xC0 #x0A000005) ; BEQ irq_done
(starlet-sram-write32 #xC4 #xE5901008) ; LDR R1, [R0, #0x08] (HW_IPC_ARMMSG)
(starlet-sram-write32 #xC8 #xE5912024) ; LDR R2, [R1, #0x24] (count2)
(starlet-sram-write32 #xCC #xE2822001) ; ADD R2, R2, #1
(starlet-sram-write32 #xD0 #xE5812024) ; STR R2, [R1, #0x24] (count2)
(starlet-sram-write32 #xD4 #xE3A03032) ; MOV R3, #0x32 (IX2|IX1|X2)
(starlet-sram-write32 #xD8 #xE580300C) ; STR R3, [R0, #0x0C] (HW_IPC_ARMCTRL)
(starlet-sram-write32 #xDC #xE3A03102) ; MOV R3, #0x80000000 ; +hw-irq-arm-ipc+
(starlet-sram-write32 #xE0 #xE5803038) ; STR R3, [R0, #0x38] (W1C HW_ARMIRQFLAG)
(starlet-sram-write32 #xE4 #xE25EF004) ; SUBS PC, LR, #4
(starlet-sram-write32 #xF0 #x0D800000) ; HW_BASE
(starlet-sram-write32 #xF4 #xC0DE0000) ; XOR mask

;; Initialize MEM2 IPC mailbox counters & done flag.
(sys.gc::gc-write32 #x10004010 0)
(sys.gc::gc-write32 #x10004014 0)
(sys.gc::gc-write32 #x10004020 0)
(sys.gc::gc-write32 #x10004024 0)

;; Broadway external interrupt handler at physical 00000500h (runs in real mode, MSR[DR]=0):
(write-ppc-words
 #x00000500
 (sys.gc::ppu-assemble
  '((lis 10 #x0D00)
    (lwz 11 #x08 10)                     ; HW_IPC_ARMMSG (10004000h)
    (lwz 12 4 11)                        ; reply = [req_pa + 4]
    (stw 12 #x10 11)                     ; save reply at 10004010h
    (li 9 1)
    (stw 9 #x14 11)                      ; done flag at 10004014h
    (li 9 #x3E)
    (stw 9 #x04 10)                      ; HW_IPC_PPCCTRL = IY2|IY1|X2|Y1|Y2
    (lis 9 #x4000)
    (stw 9 #x30 10)                      ; W1C HW_PPCIRQFLAG (+hw-irq-ipc+)
    (lis 10 #x0C00) (ori 10 10 #x3000)
    (li 9 #x4000)
    (stw 9 0 10)                         ; W1C PI_INTSR (+int-acr+)
    (rfi))
  #x500))

;; Broadway main at physical 00004000h (EA 80004000h):
(write-ppc-words
 #x00004000
 (sys.gc::ppu-assemble
  '((lis 3 #xCC00) (ori 3 3 #x3000)
    (li 4 -1) (stw 4 0 3)               ; clear PI_INTSR
    (li 4 #x4000) (stw 4 4 3)           ; PI_INTMR = +int-acr+
    (lis 3 #xCD00)
    (lis 4 #x4000) (stw 4 #x34 3)       ; HW_PPCIRQMASK = +hw-irq-ipc+
    (mfmsr 4) (ori 4 4 #x8000) (mtmsr 4) ; MSR[EE] = 1
    (lis 5 #xD000) (ori 5 5 #x4000)
    (li 6 #x42) (stw 6 0 5)             ; cmd = 00000042h at 10004000h
    (li 6 -1) (stw 6 4 5)               ; reply sentinel at 10004004h
    (li 6 0) (stw 6 #x14 5)             ; done flag = 0 at 10004014h
    (lis 6 #x1000) (ori 6 6 #x4000)
    (stw 6 0 3)                         ; HW_IPC_PPCMSG = 10004000h
    (li 6 #x31) (stw 6 4 3)             ; HW_IPC_PPCCTRL = IY2|IY1|X1
    wait
    (lwz 7 #x14 5)
    (cmpwi 7 0)
    (beq wait)
    spin
    (b spin))
  #x80004000))

(sys.gc::broadway-start-at #x80004000)

;; 1. Verify Broadway stays in reset before Starlet writes HW_RESETS.
(starlet-step-dual 4 1)
(format t "pre-handoff: in-reset ~D done ~D~%"
        (if (sys.gc::hw-ppc-in-reset-p) 1 0)
        (sys.gc::gc-read32 #x10004014))

;; 2. Run dual-CPU interleaved execution through handoff and full X1/Y1/Y2/X2 doorbell roundtrip.
(starlet-step-dual 512 2)
(format t "post-handoff: in-reset ~D reply-mem2 ~8,'0X reply-irq ~8,'0X done ~D count1 ~D count2 ~D~%"
        (if (sys.gc::hw-ppc-in-reset-p) 1 0)
        (sys.gc::gc-read32 #x10004004)
        (sys.gc::gc-read32 #x10004010)
        (sys.gc::gc-read32 #x10004014)
        (sys.gc::gc-read32 #x10004020)
        (sys.gc::gc-read32 #x10004024))
(format t "irq-clean: armirq ~8,'0X ppcirq ~8,'0X arm-unmap ~D gc-unmap ~D~%"
        (sys.gc::hw-read32 #x038)
        (sys.gc::hw-read32 #x030)
        *starlet-unmapped*
        sys.gc::*gc-unmapped*)
