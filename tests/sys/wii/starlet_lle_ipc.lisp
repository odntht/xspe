;;;; starlet_lle_ipc.lisp - Wii LLE Slice 4: real dual-CPU Broadway<->Starlet Hollywood IPC, SVC vectoring, and HW_ALARM timer IRQ.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.wii.lle)

(defun write-ppc-words (pa words)
  (let ((a pa))
    (dolist (w words)
      (sys.gc::gc-write32 a w)
      (setq a (+ a 4)))))

;;; ==== Test 1: Real Dual-CPU Broadway <-> Starlet Hollywood IPC IRQ Round-Trip ====
(gc-reset)
(sys.gc::dol-boot)
(starlet-reset)
(starlet-set-ipc-lle 1)
;; Disable boot0 ROM so Starlet executes internal SRAM at FFFF0000h.
(sys.gc::hw-write32 #x18C #x1000)

;; Starlet vector table at FFFF0000h (SRAM offset 0):
(starlet-sram-write32 #x00 #xEA00000E)  ; Reset -> FFFF0040h
(starlet-sram-write32 #x04 #xEAFFFFFE)  ; UND   -> B .
(starlet-sram-write32 #x08 #xEA00002C)  ; SVC   -> FFFF00C0h
(starlet-sram-write32 #x0C #xEAFFFFFE)  ; PABT  -> B .
(starlet-sram-write32 #x10 #xEAFFFFFE)  ; DABT  -> B .
(starlet-sram-write32 #x14 #xEAFFFFFE)  ; rsvd  -> B .
(starlet-sram-write32 #x18 #xEA000018)  ; IRQ   -> FFFF0080h
(starlet-sram-write32 #x1C #xEAFFFFFE)  ; FIQ   -> B .

;; Starlet reset handler at FFFF0040h:
;;   enable HW_IPC_ARMCTRL.IX1 (#x10), HW_ARMIRQMASK = +hw-irq-ipc+, clear CPSR.I, enter WFI loop
(starlet-sram-write32 #x40 #xE59F0020)  ; LDR R0, [PC, #0x20]   ; -> 0D800000h
(starlet-sram-write32 #x44 #xE3A01010)  ; MOV R1, #0x10         ; IX1
(starlet-sram-write32 #x48 #xE580100C)  ; STR R1, [R0, #0x0C]   ; HW_IPC_ARMCTRL
(starlet-sram-write32 #x4C #xE3A01102)  ; MOV R1, #0x80000000   ; +hw-irq-arm-ipc+
(starlet-sram-write32 #x50 #xE580103C)  ; STR R1, [R0, #0x3C]   ; HW_ARMIRQMASK
(starlet-sram-write32 #x54 #xE321F053)  ; MSR CPSR_c, #0x53     ; SVC, IRQ enabled
(starlet-sram-write32 #x58 #xE3A00000)  ; MOV R0, #0
(starlet-sram-write32 #x5C #xEE070F90)  ; MCR p15,0,R0,c7,c0,4  ; WFI
(starlet-sram-write32 #x60 #xEAFFFFFD)  ; B FFFF005Ch
(starlet-sram-write32 #x68 #x0D800000)  ; Hollywood MMIO base

;; Starlet IRQ handler at FFFF0080h:
;;   read req_pa = HW_IPC_PPCMSG, [req_pa+4] = [req_pa+0] ^ A5A50000h,
;;   HW_IPC_ARMMSG = req_pa, HW_IPC_ARMCTRL = #x1D (IX1|Y2|X1|Y1: another word in Broadway's order), W1C HW_ARMIRQFLAG, SUBS PC, LR, #4
(starlet-sram-write32 #x80 #xE59F0028)  ; LDR R0, [PC, #0x28]   ; -> 0D800000h
(starlet-sram-write32 #x84 #xE5901000)  ; LDR R1, [R0, #0x00]   ; HW_IPC_PPCMSG
(starlet-sram-write32 #x88 #xE5912000)  ; LDR R2, [R1, #0x00]   ; cmd
(starlet-sram-write32 #x8C #xE59F3020)  ; LDR R3, [PC, #0x20]   ; -> A5A50000h
(starlet-sram-write32 #x90 #xE0222003)  ; EOR R2, R2, R3
(starlet-sram-write32 #x94 #xE5812004)  ; STR R2, [R1, #0x04]   ; reply
(starlet-sram-write32 #x98 #xE5801008)  ; STR R1, [R0, #0x08]   ; HW_IPC_ARMMSG
(starlet-sram-write32 #x9C #xE3A0301D)  ; MOV R3, #0x1D         ; IX1|Y2|X1|Y1
(starlet-sram-write32 #xA0 #xE580300C)  ; STR R3, [R0, #0x0C]   ; HW_IPC_ARMCTRL
(starlet-sram-write32 #xA4 #xE3A03102)  ; MOV R3, #0x80000000   ; +hw-irq-arm-ipc+
(starlet-sram-write32 #xA8 #xE5803038)  ; STR R3, [R0, #0x38]   ; W1C HW_ARMIRQFLAG
(starlet-sram-write32 #xAC #xE25EF004)  ; SUBS PC, LR, #4
(starlet-sram-write32 #xB0 #x0D800000)  ; Hollywood MMIO base
(starlet-sram-write32 #xB4 #xA5A50000)  ; XOR mask

;; Starlet SVC handler at FFFF00C0h:
(starlet-sram-write32 #xC0 #xE3A04055)  ; MOV R4, #0x55
(starlet-sram-write32 #xC4 #xE10F5000)  ; MRS R5, CPSR
(starlet-sram-write32 #xC8 #xE1B0F00E)  ; MOVS PC, LR

;; Starlet SVC test stub at FFFF0100h:
(starlet-sram-write32 #x100 #xEF000000) ; SVC #0
(starlet-sram-write32 #x104 #xE3A06077) ; MOV R6, #0x77
(starlet-sram-write32 #x108 #xEAFFFFFE) ; B .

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
    (lwz 9 #x04 10)
    (stw 9 #x18 11)                      ; HW_IPC_PPCCTRL as Broadway finds it, at 10004018h
    (li 9 #x16)
    (stw 9 #x04 10)                      ; HW_IPC_PPCCTRL = IY1|Y1|Y2 (ack both)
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
    (li 6 1) (stw 6 0 5)                ; cmd = 00000001h at 10004000h
    (li 6 -1) (stw 6 4 5)               ; reply sentinel at 10004004h
    (li 6 0) (stw 6 #x14 5)             ; done flag = 0 at 10004014h
    (lis 6 #x1000) (ori 6 6 #x4000)
    (stw 6 0 3)                         ; HW_IPC_PPCMSG = 10004000h
    (li 6 #x11) (stw 6 4 3)             ; HW_IPC_PPCCTRL = IY1|X1
    wait
    (lwz 7 #x14 5)
    (cmpwi 7 0)
    (beq wait)
    spin
    (b spin))
  #x80004000))

;; Start Broadway at 80004000h.
(setf (sys.gc::ppu-pc sys.gc::*cpu*) #x80004000)

;; Step Starlet first so it enables IY1/HW_ARMIRQMASK, clears CPSR.I, and enters WFI.
(starlet-step 10)
(let ((halted-pre (arm-halted *starlet*)))
  ;; Run real dual-CPU interleaved execution.
  (starlet-step-dual 256 2)
  (format t "dual-ipc: ppcctrl ~2,'0X halted-pre ~D reply-mem2 ~8,'0X reply-irq ~8,'0X done ~D armirq ~8,'0X ppcirq ~8,'0X arm-unmap ~D gc-unmap ~D~%"
          (sys.gc::gc-read32 #x10004018)
          halted-pre
          (sys.gc::gc-read32 #x10004004)
          (sys.gc::gc-read32 #x10004010)
          (sys.gc::gc-read32 #x10004014)
          (sys.gc::hw-read32 #x038)
          (sys.gc::hw-read32 #x030)
          *starlet-unmapped*
          sys.gc::*gc-unmapped*))

;;; ==== Test 2: Starlet SVC Vectoring ====
(setf (arm-halted *starlet*) 0
      (arm-cpsr *starlet*) #xD0          ; User mode, I=1, F=1
      (arm-pc *starlet*) #xFFFF0100
      (aref (arm-r *starlet*) 4) 0
      (aref (arm-r *starlet*) 5) 0
      (aref (arm-r *starlet*) 6) 0)
;; SVC #0 -> B #xFFFF00C0 -> MOV R4, #0x55 -> MRS R5, CPSR -> MOVS PC, LR -> MOV R6, #0x77
(starlet-step 6)
(format t "svc-vec: r4 ~2,'0X svc-mode ~2,'0X ret-cpsr ~2,'0X r6 ~2,'0X pc ~8,'0X~%"
        (aref (arm-r *starlet*) 4)
        (logand (aref (arm-r *starlet*) 5) #x1F)
        (logand (arm-cpsr *starlet*) #xFF)
        (aref (arm-r *starlet*) 6)
        (arm-pc *starlet*))

;;; ==== Test 3: HW_ALARM ARM Timer IRQ ====
(sys.gc::hw-write32 #x038 #xFFFFFFFF)    ; clear all HW_ARMIRQFLAG bits
(sys.gc::hw-write32 #x03C sys.gc::+hw-irq-timer+)
(let* ((t0 (sys.gc::hw-read32 #x010))
       (alarm (wrap 32 (+ t0 1))))
  (sys.gc::hw-write32 #x014 alarm)
  (starlet-step-dual 1 1)
  (let ((flag-pre (sys.gc::hw-read32 #x038))
        (line-pre (arm-irq-line *starlet*)))
    ;; Advance *now* / timebase past alarm via starlet-step-dual (1 HW_TIMER tick = 384 core cycles)
    (starlet-step-dual 512 1)
    (let ((flag-hit (sys.gc::hw-read32 #x038))
          (line-hit (arm-irq-line *starlet*)))
      (arm-bus-write32 #x0D800038 sys.gc::+hw-irq-timer+)
      (format t "hw-alarm: pre ~X/~D hit ~X/~D post ~X/~D~%"
              flag-pre line-pre
              flag-hit line-hit
              (sys.gc::hw-read32 #x038) (arm-irq-line *starlet*)))))
