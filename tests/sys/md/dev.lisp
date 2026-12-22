;;;; dev.lisp - the Mega Drive's hardware on hand-made cases: the memory map, SRAM, the Z80 bus request,
;;;; the I/O chip and the 3-button pad, the YM2612's timers, the VDP's ports, DMA, rendering, interrupts,
;;;; and a hand-assembled 68000 program on the bus.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.md)

(defparameter *fails* 0)

(defun check (what got expected)
  (if (eql got expected)
      (format t "~A: ok~%" what)
      (progn (setq *fails* (+ *fails* 1))
             (format t "~A: BAD, got ~X expected ~X~%" what got expected))))

(defun check-quiet (what got expected)
  (unless (eql got expected)
    (setq *fails* (+ *fails* 1))
    (format t "~A: BAD, got ~X expected ~X~%" what got expected)))

(defun fresh ()
  (setq *rom-size* #x1000 *sram-kind* 0 *sram-on* 0 *sram-wp* 0 *pal* 0 *overseas* 1 *fmt-verbose* 0 *audio-on* 0)
  (dotimes (k #x1000) (mem-write 8 (+ +rom+ k) 0))
  ;; reset vectors: SSP FF1000h, PC 000200h
  (mem-write 32 (+ +rom+ 0) #x00FF1000 :be)
  (mem-write 32 (+ +rom+ 4) #x00000200 :be)
  (md-power-on))

(defun vreg-set (r v)
  (md-write16 #xC00004 (logior #x8000 (ash r 8) v)))

(defun vcmd (code addr)
  (md-write16 #xC00004 (logior (ash (logand code 3) 14) (logand addr #x3FFF)))
  (md-write16 #xC00004 (logior (ash (logand code #x3C) 2) (ash (logand addr #xC000) -14))))

;;; ---- memory map, mirrors, Z80 window, TMSS, SRAM --------------------------------------------------

(fresh)
(md-write16 #xFF0000 #xCAFE)
(check "RAM mirror E00000 reads FF0000" (md-read16 #xE00000) #xCAFE)
(md-write8 #xE10001 #x5A)
(check "RAM mirror FF0001 reads E10001" (md-read8 #xFF0001) #x5A)

;; Z80 bus request and RAM mirror
(check "Z80 busreq idle reads 1" (logand (ash (md-read16 #xA11100) -8) 1) 1)
(md-write16 #xA11100 #x0100)
(check "Z80 busreq granted reads 0" (logand (ash (md-read16 #xA11100) -8) 1) 0)
(md-write8 #xA00042 #x77)
(check "Z80 RAM mirror A02042 reads A00042" (md-read8 #xA02042) #x77)
(check "Z80 word read duplicates byte" (md-read16 #xA00042) #x7777)
(md-write16 #xA00044 #xAB12)
(check "Z80 word write stores high byte" (md-read8 #xA00044) #xAB)

;; TMSS register
(md-write16 #xA14000 #x5345)
(md-write16 #xA14002 #x4741)
(check "TMSS holds SEGA" *tmss* #x53454741)

;; Unmapped access counted
(let ((before *unmapped*))
  (check "unmapped read gives 0" (md-read16 #x500000) 0)
  (check "unmapped read counted" (- *unmapped* before) 1))

;; SRAM (odd bytes at 200000h-2000FFh)
(fresh)
(setq *rom-size* #x200000 *sram-kind* 1 *sram-start* #x200000 *sram-end* #x2000FF *sram-size* #x80 *sram-on* 1 *sram-wp* 0)
(md-write8 #x200001 #x3C)
(check "SRAM odd byte write/read" (md-read8 #x200001) #x3C)
(md-write8 #xA130F1 #x03)              ; mapped + write-protected
(md-write8 #x200001 #x99)
(check "SRAM write-protect keeps old value" (md-read8 #x200001) #x3C)
(md-write8 #xA130F1 #x00)              ; unmapped: ROM answers
(check "SRAM unmapped reads ROM ($FF past end)" (md-read8 #x200001) #xFF)

;;; ---- I/O chip & 3-button pad (TH protocol) --------------------------------------------------------

(fresh)
(check "version register US (NTSC, export)" (md-read8 #xA10001) #xA0)
(setq *pal* 1 *overseas* 1)
(check "version register EU (PAL, export)" (md-read8 #xA10001) #xE0)
(setq *pal* 0 *overseas* 0)
(check "version register JP (NTSC, Japan)" (md-read8 #xA10001) #x20)

(fresh)
;; set TH=1 first, then configure TH (bit 6) as output on port 1 (no spurious falling edge)
(md-write8 #xA10003 #x40)
(md-write8 #xA10009 #x40)
;; press Up (bit 0), Right (bit 3), B (bit 4), Start (bit 7), Z (bit 8), X (bit 10)
(setf (aref *pad* 0) #x599)
(md-write8 #xA10003 #x40)              ; phase 0 TH=1: TH(1) C(1) B(0) R(0) L(1) D(1) U(0) -> #x66
(check "3-button pad TH=1" (logand (md-read8 #xA10003) #x7F) #x66)
(md-write8 #xA10003 #x00)              ; phase 1 TH=0: TH(0) Start(0) A(1) 0 0 D(1) U(0) -> #x12
(check "3-button pad TH=0" (logand (md-read8 #xA10003) #x7F) #x12)
;; Continue TH toggles to reach 6-button phase 5 (ID: low 4 bits 0) and phase 6 (Mode X Y Z)
(md-write8 #xA10003 #x40)              ; phase 2 TH=1
(md-write8 #xA10003 #x00)              ; phase 3 TH=0
(md-write8 #xA10003 #x40)              ; phase 4 TH=1
(md-write8 #xA10003 #x00)              ; phase 5 TH=0 -> 6-button signature (low nibble 0000)
(check "6-button pad phase 5 ID low nibble 0" (logand (md-read8 #xA10003) #x0F) 0)
(md-write8 #xA10003 #x40)              ; phase 6 TH=1 -> C(1) B(0) Mode(1) X(0) Y(1) Z(0) -> #x6A
(check "6-button pad phase 6 extra buttons" (logand (md-read8 #xA10003) #x7F) #x6A)
(md-write8 #xA10003 #x00)              ; phase 7 TH=0 -> low nibble 1111
(check "6-button pad phase 7 low nibble F" (logand (md-read8 #xA10003) #x0F) #x0F)
(check "port 2 idle reads #x7F" (logand (md-read8 #xA10005) #x7F) #x7F)

;;; ---- YM2612 timers A and B ------------------------------------------------------------------------

(fresh)
;; Timer A: N = 1020 -> period = 4 * 1008 = 4032 master clocks
(md-write8 #xA04000 #x24) (md-write8 #xA04001 #xFF)
(md-write8 #xA04000 #x25) (md-write8 #xA04001 #x00)
;; Timer B: N = 255 -> period = 1 * 16 * 1008 = 16128 master clocks
(md-write8 #xA04000 #x26) (md-write8 #xA04001 #xFF)
;; Load + enable both (bits 0..3 = #x0F)
(md-write8 #xA04000 #x27) (md-write8 #xA04001 #x0F)
(check "YM status before overflow" (md-read8 #xA04000) 0)
(md-cycles 4031)
(check "YM status 1 clock before timer A" (md-read8 #xA04000) 0)
(md-cycles 1)
(check "YM status at timer A overflow" (md-read8 #xA04000) 1)
(md-cycles 12096)
(check "YM status at timer B overflow" (md-read8 #xA04000) 3)
;; Reset timer A flag (bit 4), keep timer B flag
(md-write8 #xA04000 #x27) (md-write8 #xA04001 #x1F)
(check "YM status after timer A reset" (md-read8 #xA04000) 2)
;; Reset timer B flag (bit 5)
(md-write8 #xA04000 #x27) (md-write8 #xA04001 #x2F)
(check "YM status after timer B reset" (md-read8 #xA04000) 0)

;;; ---- VDP ports, VRAM/CRAM/VSRAM, DMA --------------------------------------------------------------

(fresh)
(vreg-set 15 2)                        ; auto-increment 2
(vcmd 1 #x0000)                        ; VRAM write at 0
(md-write16 #xC00000 #x1234)
(md-write16 #xC00000 #x5678)
(vcmd 0 #x0000)                        ; VRAM read at 0
(check "VRAM read word 0" (md-read16 #xC00000) #x1234)
(check "VRAM read word 1" (md-read16 #xC00000) #x5678)

;; Odd VRAM address swaps bytes
(vcmd 1 #x0005)
(md-write16 #xC00000 #xABCD)
(vcmd 0 #x0004)
(check "VRAM odd write swaps bytes" (md-read16 #xC00000) #xCDAB)

;; CRAM write & read
(vcmd 3 #x0002)
(md-write16 #xC00000 #x0E42)
(vcmd 8 #x0002)
(check "CRAM read masks to 0EEE" (md-read16 #xC00000) #x0E42)

;; VSRAM write & read
(vcmd 5 #x0000)
(md-write16 #xC00000 #x0123)
(vcmd 4 #x0000)
(check "VSRAM read" (md-read16 #xC00000) #x0123)

;; 68000 -> VRAM DMA
(vreg-set 1 #x54)                      ; display on, DMA on, mode 5
(md-write16 #xFF0100 #xDEAD)
(md-write16 #xFF0102 #xBEEF)
(vreg-set 19 2) (vreg-set 20 0)        ; length 2 words
(vreg-set 21 #x80) (vreg-set 22 #x00) (vreg-set 23 #x7F) ; src FF0100h >> 1 = 7F8080h
(vcmd #x21 #x0100)                     ; DMA to VRAM 0100h
(vcmd 0 #x0100)
(check "DMA 68k->VRAM word 0" (md-read16 #xC00000) #xDEAD)
(check "DMA 68k->VRAM word 1" (md-read16 #xC00000) #xBEEF)

;; VRAM Fill DMA
(vreg-set 15 1)                        ; auto-increment 1
(vreg-set 19 4) (vreg-set 20 0)        ; length 4
(vreg-set 23 #x80)                     ; fill mode
(vcmd #x21 #x0200)
(md-write16 #xC00000 #xAA55)           ; initial word AA55 at 0200, then 4 bytes of AA at 0201..0204
(check "DMA fill byte 0" (vram8 #x0200) #xAA)
(check "DMA fill byte 1" (vram8 #x0201) #xAA)
(check "DMA fill byte 4" (vram8 #x0204) #xAA)

;; VRAM Copy DMA
(vreg-set 15 1)
(vreg-set 19 2) (vreg-set 20 0)
(vreg-set 21 #x00) (vreg-set 22 #x01) (vreg-set 23 #xC0) ; copy from VRAM 0100h
(vcmd #x21 #x0300)
(check "DMA copy word" (vram16 #x0300) #xDEAD)

;;; ---- VDP rendering: planes, window, sprites, shadow/highlight -------------------------------------

(fresh)
(vreg-set 0 #x04)                      ; mode 5
(vreg-set 1 #x44)                      ; display on, mode 5
(vreg-set 2 #x30)                      ; plane A at C000h
(vreg-set 3 #x38)                      ; window at E000h
(vreg-set 4 #x07)                      ; plane B at E000h -> move B to A000h: reg 4 = 5
(vreg-set 4 #x05)                      ; plane B at A000h
(vreg-set 5 #x78)                      ; SAT at F000h
(vreg-set 7 #x00)                      ; backdrop colour 0
(vreg-set 11 #x00)                     ; full scroll
(vreg-set 12 #x81)                     ; H40 (320px), shadow/highlight off
(vreg-set 13 #x3C)                     ; hscroll at F000h -> move to F800h: reg 13 = #x3E
(vreg-set 13 #x3E)
(vreg-set 15 2)
(vreg-set 16 #x00)                     ; 32x32 cells
(vreg-set 17 #x00) (vreg-set 18 #x00)  ; window off

;; Palette 0: colour 0 = black (000), colour 1 = red (00E), colour 2 = green (0E0), colour 3 = blue (E00)
(vcmd 3 0)
(md-write16 #xC00000 #x0000)
(md-write16 #xC00000 #x000E)
(md-write16 #xC00000 #x00E0)
(md-write16 #xC00000 #x0E00)

;; Tile 1: solid colour 1 (red); Tile 2: solid colour 2 (green); Tile 3: solid colour 3 (blue)
(vcmd 1 32)  (dotimes (k 16) (md-write16 #xC00000 #x1111))
(vcmd 1 64)  (dotimes (k 16) (md-write16 #xC00000 #x2222))
(vcmd 1 96)  (dotimes (k 16) (md-write16 #xC00000 #x3333))

;; Plane B (A000h): cell (0,0) = tile 2 (green, low pri), cell (1,0) = tile 2 (green, high pri)
(vcmd 1 #xA000)
(md-write16 #xC00000 #x0002)
(md-write16 #xC00000 #x8002)

;; Plane A (C000h): cell (0,0) = tile 1 (red, low pri), cell (1,0) = tile 1 (red, low pri)
(vcmd 1 #xC000)
(md-write16 #xC00000 #x0001)
(md-write16 #xC00000 #x0001)

;; Sprite 0 at (16, 0), 1x1, tile 3 (blue, low pri), link 1
;; Sprite 1 at (16, 0), 1x1, tile 1 (red, high pri), link 0 (overlaps sprite 0 -> collision!)
(vcmd 1 #xF000)
(md-write16 #xC00000 128) (md-write16 #xC00000 #x0001) (md-write16 #xC00000 #x0003) (md-write16 #xC00000 (+ 128 16))
(md-write16 #xC00000 128) (md-write16 #xC00000 #x0000) (md-write16 #xC00000 #x8001) (md-write16 #xC00000 (+ 128 16))

(render-line 0)
(check "plane A over plane B (both low pri)" (screen-pixel 0 0) #xFF0000)
(check "plane B high pri over plane A low pri" (screen-pixel 8 0) #x00FF00)
(check "sprite 0 in front of sprite 1" (screen-pixel 16 0) #x0000FF)
(check "sprite collision flag set" *vcol* 1)
(check "backdrop where no tile/sprite" (screen-pixel 24 0) #x000000)

;; Window replaces plane A in leftmost 16px (reg 17 = #x01: RIGT=0, left of col 1 = x < 16)
(vcmd 1 #xE000) (md-write16 #xC00000 #x0003) ; window cell (0,0) = blue
(vreg-set 17 #x01)
(render-line 0)
(check "window replaces plane A at x=0" (screen-pixel 0 0) #x0000FF)
(vreg-set 17 #x00)

;; Shadow/highlight mode (reg 12 bit 3)
(vreg-set 12 #x89)
(render-line 0)
;; x=0: plane A low + plane B low -> shadowed red: level(7, 1) = floor(7*255/14) = 127 = #x7F
(check "shadow/highlight dims low-priority plane" (screen-pixel 0 0) #x7F0000)
;; x=8: plane B high -> normal green (#x00FF00)
(check "shadow/highlight keeps high-priority plane normal" (screen-pixel 8 0) #x00FF00)

;; Sprite overflow (21 sprites on line 0 in H40)
(vreg-set 12 #x81)
(vcmd 1 #xF000)
(dotimes (i 21)
  (md-write16 #xC00000 128)
  (md-write16 #xC00000 (if (< i 20) (+ i 1) 0))
  (md-write16 #xC00000 #x0003)
  (md-write16 #xC00000 (+ 128 (* i 8))))
(setq *vovr* 0)
(render-line 0)
(check "sprite overflow on 21st sprite in H40" *vovr* 1)

;;; ---- VDP timing, HV counter, H/V interrupts, 68000 on the bus -------------------------------------

(fresh)
(vreg-set 0 #x14)                      ; IE1 (H-int) on
(vreg-set 1 #x64)                      ; display on, IE0 (V-int) on, mode 5
(vreg-set 10 2)                        ; H-int reload = 2 (every 3 lines)
(setq *hint-counter* 2)
;; Run to line 0
(md-cycles 0)
(check "VDP starts at line 0" *vline* 0)
(check "VDP status HBlank clear at line start" (logand (vdp-status-read) 4) 0)
;; Advance into HBlank of line 0 (counter 2 -> 1)
(md-cycles (hblank-at))
(check "VDP status HBlank set" (logand (vdp-status-read) 4) 4)
(check "H-int not pending on line 0" *hint-pending* 0)
;; Advance 2 more lines to line 2's HBlank -> counter 1 -> 0 -> underflow -> H-int pending (level 4)
(md-cycles (* 2 +line-clocks+))
(check "H-int pending on line 2" *hint-pending* 1)
(check "68000 IRQ level 4 for H-int" (m68k-irq *cpu*) 4)
;; Acknowledge level 4
(m68k-bus-iack 4 +ivec-autovector+)
(check "H-int cleared on iack 4" *hint-pending* 0)
(check "68000 IRQ level 0 after iack 4" (m68k-irq *cpu*) 0)

;; Advance to line 224 (VBlank start)
(md-cycles (* 222 +line-clocks+))
(check "VBlank line 224 reached" *vline* 224)
(check "V-int pending at line 224" *vint-pending* 1)
(check "68000 IRQ level 6 for V-int" (m68k-irq *cpu*) 6)
(check "frame counted at VBlank" *frames* 1)

;; Hand-assembled 68000 program: enable interrupts (MOVE #$2000, SR), loop until V-int sets FF0000h = #x1234
(fresh)
;; Vector 30 (level 6 autovector, offset 78h): handler at 000300h
(mem-write 32 (+ +rom+ #x78) #x00000300 :be)
;; Main at 000200h:
;;   46FC 2000        MOVE.W #$2000, SR
;;   33FC 8164 00C00004  MOVE.W #$8164, $C00004   (display on, V-int on, mode 5)
;;   4E71             NOP
;;   60FC             BRA.S -4 (loop on NOP)
(mem-write 16 (+ +rom+ #x200) #x46FC :be) (mem-write 16 (+ +rom+ #x202) #x2000 :be)
(mem-write 16 (+ +rom+ #x204) #x33FC :be) (mem-write 16 (+ +rom+ #x206) #x8164 :be)
(mem-write 32 (+ +rom+ #x208) #x00C00004 :be)
(mem-write 16 (+ +rom+ #x20C) #x4E71 :be)
(mem-write 16 (+ +rom+ #x20E) #x60FC :be)
;; V-int handler at 000300h:
;;   33FC 1234 00FF0000  MOVE.W #$1234, $FF0000
;;   4E73             RTE
(mem-write 16 (+ +rom+ #x300) #x33FC :be) (mem-write 16 (+ +rom+ #x302) #x1234 :be)
(mem-write 32 (+ +rom+ #x304) #x00FF0000 :be)
(mem-write 16 (+ +rom+ #x308) #x4E73 :be)

(md-power-on)
(setq *frame-limit* 1 *insn-limit* 500000)
(md-run)
;; Step a few more instructions so the V-int handler runs and returns
(dotimes (k 10) (md-step *cpu*))
(check "68000 V-int handler ran on bus" (md-read16 #xFF0000) #x1234)
(check "68000 did not fault or refuse" (m68k-stop *cpu*) 0)

;;; ---- Z80 sound CPU running on the Mega Drive bus --------------------------------------------------

(fresh)
;; Put magic byte #x5C at 68000 ROM address #x000123 (bank 0, Z80 addr #x8123)
(mem-write 8 (+ +rom+ #x123) #x5C)
;; Request bus, upload Z80 program to Z80 RAM (A00000h):
;;   3A 23 81   LD A, (8123h)   ; read from 68000 bank 0 window
;;   32 00 10   LD (1000h), A   ; store in Z80 RAM 1000h
;;   76         HALT
(md-write16 #xA11100 #x0100)            ; BUSREQ = 1
(md-write16 #xA11200 #x0100)            ; RESET = 0 (released)
(let ((prog '(#x3A #x23 #x81 #x32 #x00 #x10 #x76)) (a #xA00000))
  (dolist (b prog) (md-write8 a b) (setq a (+ a 1))))
;; Release bus -> Z80 runs!
(md-write16 #xA11100 #x0000)
(md-cycles 2000)
(md-write16 #xA11100 #x0100)            ; request bus to read Z80 RAM
(check "Z80 read 68k ROM via bank window and wrote Z80 RAM" (md-read8 #xA01000) #x5C)
;; Direct Z80 defbusmap region checks (quiet on pass so md_dev golden output stays unchanged):
;; RAM mirror + 16-bit address masking, YM2612, bank register, PSG odd-byte mask, unmapped #xFF,
;; and 68000 bank window (including self-window blocking at A00000h-A0FFFFh).
(z80-bus-write8 #x0042 #xA7)
(check-quiet "Z80 RAM mirror 2042h reads 0042h" (z80-bus-read8 #x2042) #xA7)
(check-quiet "Z80 high-bit wrap 12042h reads 0042h" (z80-bus-read8 #x12042) #xA7)
(check-quiet "Z80 unmapped 6100h reads #xFF" (z80-bus-read8 #x6100) #xFF)
(check-quiet "Z80 unmapped 7EFFh reads #xFF" (z80-bus-read8 #x7EFF) #xFF)
(z80-bus-write8 #x6500 #x12)
(check-quiet "Z80 unmapped write ignored" (z80-bus-read8 #x6500) #xFF)
(check-quiet "Z80 bank reg read returns #xFF" (z80-bus-read8 #x6000) #xFF)
(check-quiet "Z80 PSG read returns #xFF" (z80-bus-read8 #x7F11) #xFF)
(let ((pw *sn-writes*))
  (z80-bus-write8 #x7F10 #x9F)
  (z80-bus-write8 #x7F18 #x9F)
  (check-quiet "Z80 non-PSG offsets do not write PSG" *sn-writes* pw)
  (z80-bus-write8 #x7F11 #x9F)
  (z80-bus-write8 #x7F17 #x9F)
  (check-quiet "Z80 PSG odd offsets write PSG" *sn-writes* (+ pw 2)))
(setq *z80-bank* 0)
(dolist (b '(0 0 0 0 0 0 1 0 1)) (z80-bus-write8 #x6000 b))
(check-quiet "Z80 bank register holds #x140" *z80-bank* #x140)
(check-quiet "Z80 bank self-window A00000h reads #xFF" (z80-bus-read8 #x8042) #xFF)
(z80-bus-write8 #x8042 #x00)
(check-quiet "Z80 bank self-window write blocked" (z80-bus-read8 #x0042) #xA7)
(setq *z80-bank* #x1FE)
(z80-bus-write8 #x8010 #x3D)
(check-quiet "Z80 bank window writes 68000 Work RAM" (md-read8 #xFF0010) #x3D)
(check-quiet "Z80 bank window reads 68000 Work RAM" (z80-bus-read8 #x8010) #x3D)

;;; ---- SN76489 PSG and YM2612 FM/DAC synthesis ------------------------------------------------------

(fresh)
(check "PSG silent at power on" (sn-sample) 0)
;; Latch ch 0 tone = 4 (low 4 bits = 4, high 6 bits = 0), volume = 0 (loudest: 2048)
(psg-write #x84) (psg-write #x00) (psg-write #x90)
(let ((s0 (sn-sample)))
  (dotimes (k 4) (sn-step))
  (check "PSG square wave positive half" s0 2048)
  (check "PSG square wave flips negative after period" (sn-sample) -2048))

;; YM2612 DAC mode on channel 6
(fresh)
(md-write8 #xA04000 #x2B) (md-write8 #xA04001 #x80) ; DAC enable
(md-write8 #xA04000 #x2A) (md-write8 #xA04001 #xC0) ; DAC = 192 -> (+64 << 6) = +4096
(ym-step-sample)
(check "YM2612 DAC left output" *ym-out-l* 4096)
(check "YM2612 DAC right output" *ym-out-r* 4096)

;; YM2612 FM phase generator: >> 1 base increment, MUL=0 (0.5x), keycode, DT1 detune, operator slot order
(fresh)
(md-write8 #xA04000 #xB0) (md-write8 #xA04001 #x07) ; alg 7
(md-write8 #xA04000 #xB4) (md-write8 #xA04001 #xC0) ; L+R
(md-write8 #xA04000 #x30) (md-write8 #xA04001 #x01) ; S1 (slot 0) MUL=1 DT=0
(md-write8 #xA04000 #x34) (md-write8 #xA04001 #x02) ; S3 (slot 2) MUL=2 DT=0
(md-write8 #xA04000 #x38) (md-write8 #xA04001 #x03) ; S2 (slot 1) MUL=3 DT=0
(md-write8 #xA04000 #x3C) (md-write8 #xA04001 #x00) ; S4 (slot 3) MUL=0 (0.5x) DT=0
(md-write8 #xA04000 #x40) (md-write8 #xA04001 #x00) ; S1 TL=0
(md-write8 #xA04000 #x50) (md-write8 #xA04001 #x1F) ; S1 AR=31
(md-write8 #xA04000 #xA4) (md-write8 #xA04001 #x22) ; blk=4, fnum hi=2
(md-write8 #xA04000 #xA0) (md-write8 #xA04001 #x00) ; fnum lo=0 -> 512
(check "YM2612 keycode (fnum=512, blk=4)" (ym-keycode 512 4) 16)
(check "YM2612 phase inc S1 ((512<<4)>>1 * 1)" (ym-phase-inc 0 0) 4096)
(check "YM2612 phase inc S2 (reg 38h -> slot 1, MUL=3)" (ym-phase-inc 0 1) 12288)
(check "YM2612 phase inc S3 (reg 34h -> slot 2, MUL=2)" (ym-phase-inc 0 2) 8192)
(check "YM2612 phase inc S4 (reg 3Ch -> slot 3, MUL=0 -> 0.5x)" (ym-phase-inc 0 3) 2048)
;; DT1 detune: DT=3 (+delta) vs DT=7 (-delta) at kc=16 (dt-tab[3*32+16]=8)
(md-write8 #xA04000 #x30) (md-write8 #xA04001 #x31) ; DT=3, MUL=1
(check "YM2612 DT1 positive detune" (ym-phase-inc 0 0) (+ 4096 8))
(md-write8 #xA04000 #x30) (md-write8 #xA04001 #x71) ; DT=7 (-3), MUL=1
(check "YM2612 DT1 negative detune" (ym-phase-inc 0 0) (- 4096 8))
(md-write8 #xA04000 #x30) (md-write8 #xA04001 #x01) ; restore DT=0
(md-write8 #xA04000 #x28) (md-write8 #xA04001 #x10) ; key on ch0 S1
(dotimes (k 8) (ym-step-sample))
(check "YM2612 FM channel 0 produces nonzero signal" (if (/= *ym-out-l* 0) 1 0) 1)

;; YM2612 Channel 3 special mode (reg 27h = #x40): per-operator frequencies A8h-AEh
(fresh)
(md-write8 #xA04000 #x27) (md-write8 #xA04001 #x40) ; Ch3 special mode on
(md-write8 #xA04000 #x32) (md-write8 #xA04001 #x01) ; ch2 S1 MUL=1
(md-write8 #xA04000 #x3A) (md-write8 #xA04001 #x01) ; ch2 S2 MUL=1
(md-write8 #xA04000 #x36) (md-write8 #xA04001 #x01) ; ch2 S3 MUL=1
(md-write8 #xA04000 #x3E) (md-write8 #xA04001 #x01) ; ch2 S4 MUL=1
(md-write8 #xA04000 #xAD) (md-write8 #xA04001 #x08) (md-write8 #xA04000 #xA9) (md-write8 #xA04001 #x64) ; S1: blk=1 fnum=100
(md-write8 #xA04000 #xAE) (md-write8 #xA04001 #x08) (md-write8 #xA04000 #xAA) (md-write8 #xA04001 #xC8) ; S2: blk=1 fnum=200
(md-write8 #xA04000 #xAC) (md-write8 #xA04001 #x08) (md-write8 #xA04000 #xA8) (md-write8 #xA04001 #xFA) ; S3: blk=1 fnum=250
(md-write8 #xA04000 #xA6) (md-write8 #xA04001 #x08) (md-write8 #xA04000 #xA2) (md-write8 #xA04001 #x32) ; S4: blk=1 fnum=50
(check "YM2612 Ch3 special S1 freq (A9/AD)" (ym-phase-inc 2 0) 100)
(check "YM2612 Ch3 special S2 freq (AA/AE)" (ym-phase-inc 2 1) 200)
(check "YM2612 Ch3 special S3 freq (A8/AC)" (ym-phase-inc 2 2) 250)
(check "YM2612 Ch3 special S4 freq (A2/A6)" (ym-phase-inc 2 3) 50)

;; YM2612 EG 12-bit counter: finite Attack -> Decay -> Sustain -> Release
(fresh)
(md-write8 #xA04000 #x50) (md-write8 #xA04001 #x18) ; AR=24 (eff=48: rate 1 per EG tick)
(md-write8 #xA04000 #x60) (md-write8 #xA04001 #x1C) ; D1R=28 (eff=56: rate 4 per EG tick)
(md-write8 #xA04000 #x70) (md-write8 #xA04001 #x00) ; D2R=0 (hold sustain)
(md-write8 #xA04000 #x80) (md-write8 #xA04001 #x4F) ; D1L=4 (sl=128), RR=15 (eff=62)
(md-write8 #xA04000 #x28) (md-write8 #xA04001 #x10) ; key on ch0 S1
(check "YM2612 EG starts in attack" (aref *ym-eg-state* 0) 0)
(dotimes (k 400) (ym-step-sample))
(check "YM2612 EG reaches sustain state" (aref *ym-eg-state* 0) 2)
(check "YM2612 EG holds at sustain level 128" (aref *ym-eg* 0) 128)
(md-write8 #xA04000 #x28) (md-write8 #xA04001 #x00) ; key off
(dotimes (k 450) (ym-step-sample))
(check "YM2612 EG releases to silence 1023" (aref *ym-eg* 0) 1023)

;; YM2612 SSG-EG (alternate mode 90h = #x0A: enable + alternate)
(fresh)
(md-write8 #xA04000 #x50) (md-write8 #xA04001 #x1F) ; AR=31 (instant)
(md-write8 #xA04000 #x60) (md-write8 #xA04001 #x1E) ; D1R=30 (fast decay, 4x in SSG-EG)
(md-write8 #xA04000 #x80) (md-write8 #xA04001 #xFF) ; D1L=15 (sl=992)
(md-write8 #xA04000 #x90) (md-write8 #xA04001 #x0A) ; SSG-EG enable + alternate
(md-write8 #xA04000 #x28) (md-write8 #xA04001 #x10) ; key on
(dotimes (k 80) (ym-step-sample))
(check "YM2612 SSG-EG alternate toggled invert" (aref *ym-ssg-inv* 0) 1)

;; YM2612 LFO (reg 22h = #x0F: enable, divider 5 FM samples)
(fresh)
(md-write8 #xA04000 #x22) (md-write8 #xA04001 #x0F)
(dotimes (k 40) (ym-step-sample))
(check "YM2612 LFO counter advanced (40 / 5 = 8)" *ym-lfo-cnt* 8)
(check "YM2612 LFO AM nonzero" (if (> (ym-lfo-am) 0) 1 0) 1)
(check "YM2612 LFO PM nonzero at FMS=7" (if (/= (ym-lfo-pm-delta 1024 7) 0) 1 0) 1)

(format t "md_dev: ~D failures~%" *fails*)
(when (/= *fails* 0) (error "md_dev: ~D failures" *fails*))
