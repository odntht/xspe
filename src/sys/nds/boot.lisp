;;;; boot.lisp - the board's power on, and the state the firmware leaves a game it boots from the card (the direct boot).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; No firmware runs: a game starts in the state the DS's firmware leaves it
;;;; when it boots the card, as melonDS's NDS::SetupDirectBoot gives it and
;;;; [SCARLETNX-NDS] src/nds/board/board.c and cpu.c set it:
;;;;
;;;; - the card's header (170h bytes) at 027FFE00h; the chip ID at 027FF800h,
;;;;   027FF804h, 027FFC00h and 027FFC04h; the header's and the secure area's
;;;;   CRC-16 at 027FF808h, 027FF80Ah, 027FFC08h, 027FFC0Ah; 5835h at 027FF850h
;;;;   and 027FFC10h; FFFFh at 027FFC30h; 1 (booted from the card) at 027FFC40h;
;;;;   the Wi-Fi MAC address 00:09:BF:78:73:70 at 027FFCF4h *(unverified)*
;;;; - the user's settings at 027FFC80h (GBATEK "DS Firmware User Settings"
;;;;   *(unverified)*): version 5, colour 2, the birthday January 1, the name
;;;;   "xspe", the touch screen's calibration that makes a sample its pixel
;;;;   times 16 (as arm7/pxi.lisp samples it), English, the backlights at their
;;;;   brightest, the year 2026 (26)
;;;; - the ARM9 program in main memory (card.lisp), CP15's control 00052078h
;;;;   (the protection unit off, the DTCM and the ITCM on, the vectors high),
;;;;   the DTCM at 03000000h (16 KiB), the ITCM's size 32 MiB
;;;; - the ARM9 in system mode at the program's entry (R12 and LR too), its
;;;;   stack 03002F7Ch, the IRQ mode's 03003F80h, the supervisor's 03003FC0h
;;;; - KEYINPUT all released, POSTFLG 1, POWCNT1 820Fh (the GPU's register),
;;;;   WRAMCNT 3 (the shared work RAM the ARM7's), EXMEMCNT E880h, ROMCTRL's
;;;;   bit 29.

(in-package :sys.nds)

(defun board-power-on ()
  "every memory of the board zero, before the card is loaded"
  (guest-zero +main-base+ +main-size+)
  (guest-zero +wram-base+ +wram-size+)
  (guest-zero +pal-base+ +pal-size+)
  (guest-zero +oam-base+ +pal-size+)
  (guest-zero +itcm-store+ +itcm-size+)
  (guest-zero +dtcm-store+ +dtcm-size+)
  (guest-zero +arm7-wram-store+ #x18000)
  (guest-zero +vram-store+ +vram-size+)
  nil)

(defmacro w8 (a v) `(mem-write 8 (main-at ,a) ,v :le))
(defmacro w16 (a v) `(mem-write 16 (main-at ,a) ,v :le))
(defmacro w32 (a v) `(mem-write 32 (main-at ,a) ,v :le))

(defun user-settings ()
  "the user's settings as the firmware copies them to 027FFC80h ([SCARLETNX-NDS] board.c user_settings)"
  (let ((s #x027FFC80))
    (guest-zero (main-at s) #x70)
    (w16 s 5)                            ; the version
    (w8 (+ s 2) 2)                       ; the favourite colour
    (w8 (+ s 3) 1) (w8 (+ s 4) 1)        ; the birthday: January 1
    (w16 (+ s 6) 120) (w16 (+ s 8) 115) (w16 (+ s 10) 112) (w16 (+ s 12) 101)   ; the name, UTF-16: "xspe"
    (w16 (+ s #x1A) 4)                   ; its length
    (w16 (+ s #x58) 0) (w16 (+ s #x5A) 0) (w8 (+ s #x5C) 0) (w8 (+ s #x5D) 0)   ; the first calibration point
    (w16 (+ s #x5E) (* 255 16)) (w16 (+ s #x60) (* 191 16)) (w8 (+ s #x62) 255) (w8 (+ s #x63) 191)
    (w16 (+ s #x64) (logior 1 (ash 3 4)))  ; English, the backlights at their brightest
    (w8 (+ s #x66) 26))                  ; the year, from 2000
  nil)

(defun devices-reset ()
  "the board's devices from their reset"
  (setq *cycles* 0 *half* 0 *insns* 0 *frames* 0 *board-stop* 0 *frame-done* 0 *halted* 0 *swi-count* 0
        *irq-count* 0 *next-event* +ev-never+ *board-asleep* 0 *board-slept* 0)
  (dotimes (i +ev-count+) (setf (aref *ev-at* i) +ev-never+))
  (io-reset)
  (timers-reset)
  (dma-reset)
  (card-reset)
  (save-reset)
  (spu-reset)
  (dotimes (b 9) (setf (aref *vramcnt* b) 0))
  (vram-remap)
  (lcd-reset)
  nil)

(defun direct-boot ()
  "the direct boot's state, the card loaded (card.lisp): memory, CP15, the registers, the ARM9 at its entry"
  (devices-reset)
  ;; what the firmware leaves in main memory
  (guest-move (main-at #x027FFE00) +card-base+ #x170)
  (w32 #x027FF800 *chip-id*) (w32 #x027FF804 *chip-id*)
  (w16 #x027FF808 *header-crc*) (w16 #x027FF80A *secure-crc*)
  (w16 #x027FF850 #x5835)
  (w32 #x027FFC00 *chip-id*) (w32 #x027FFC04 *chip-id*)
  (w16 #x027FFC08 *header-crc*) (w16 #x027FFC0A *secure-crc*)
  (w16 #x027FFC10 #x5835)
  (w16 #x027FFC30 #xFFFF)
  (w16 #x027FFC40 1)
  (user-settings)
  ;; the Wi-Fi MAC address, from the firmware's header (36h), at 027FFCF4h *(unverified)*: never all zero on a
  ;; DS, and a commercial card ends itself at its second frame when it is
  ;; (the console maker's OUI 0009BFh, then "xsp")
  (w16 #x027FFCF4 #x0900) (w16 #x027FFCF6 #x78BF) (w16 #x027FFCF8 #x7073)
  ;; CP15 and the registers
  (nds-gpu-io-write 16 #x04000304 #x820F)
  ;; the ARM9: system mode, its stacks, at the entry
  (let ((c *cpu*))
    ;; CP15 as the firmware leaves it (the vectors high: written before the reset, src/isa/a32/README.md)
    (let ((r (arm-cp15 c)))
      (dotimes (i 32) (setf (aref r i) 0))
      (setf (aref r +cp15-control+) #x00052078 (aref r +cp15-dtcm+) #x0300000A (aref r +cp15-itcm+) #x00000020))
    (cp15-sync)
    (arm-reset c)
    (dotimes (i 15) (setf (gr i) 0))
    (arm-set-mode-r13 c +mode-irq+ #x03003F80)
    (arm-set-mode-r13 c +mode-svc+ #x03003FC0)
    (arm-write-cpsr c #x1F)
    (setf (arm-exc c) 0 (arm-irq-line c) 0 (arm-fiq-line c) 0 (arm-halted c) 0)
    (setf (gr 13) #x03002F7C (gr 12) *arm9-entry* (gr 14) *arm9-entry*)
    (cpu-jump *arm9-entry*))
  ;; the ARM7: its own program (arm7cpu.lisp), as the card loader chose, or the HLE's devices and events
  (setq *others-at* 0)
  (ipc2-reset)
  (io7-reset)
  (bios-reset)
  (if (= *arm7-lle* 1) (arm7-boot *arm7-entry*) (arm7-reset))
  nil)
