;;;; params.lisp - the DS's numbers: its clocks, its memories, where the board keeps each memory in guest memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The clock and the display's timing are [SCARLETNX-NDS] src/nds/board/nds.h's:
;;;; the bus clock 33.513982 MHz, a dot 6 of its cycles, a line 355 dots (2130
;;;; cycles, its horizontal blank from cycle 256 * 6 + 48), a frame 263 lines:
;;;; 59.8261 frames a second. The ARM9 runs at twice the bus clock.
;;;;
;;;; The memories (GBATEK "DS Memory Map" *(unverified)*, as [SCARLETNX-NDS]
;;;; src/nds/board/memory.c maps them): main memory 4 MiB at 02000000h, the
;;;; shared work RAM 32 KiB at 03000000h, the ITCM 32 KiB and the DTCM 16 KiB
;;;; (placed by CP15), the palettes 2 KiB at 05000000h, the OAM 2 KiB at
;;;; 07000000h, the nine VRAM banks (656 KiB in all) where VRAMCNT puts them.
;;;;
;;;; The core's flat guest memory holds them. Main memory, the shared work
;;;; RAM, the palettes and the OAM are at their own addresses (their first
;;;; copy: bus.lisp folds a mirror onto it). What has no fixed address of its
;;;; own (the TCMs, the VRAM banks, the firmware's flash and the save memory
;;;; of the HLE ARM7, the card image) is kept above the DS's address space,
;;;; below the loaders' staging area (src/lib/util.lisp, 60000000h): the
;;;; guest never reaches these addresses except through bus.lisp.

(in-package :sys.nds)

;;; ---- clocks --------------------------------------------------------------------------------------

(defconstant +bus-hz+ 33513982)
(defconstant +line-cycles+ 2130)
(defconstant +hblank-cycle+ (+ (* 256 6) 48))
(defconstant +frame-lines+ 263)
(defconstant +screen-lines+ 192)
(defconstant +draw-line+ 214)           ; the 3D engine starts on the next frame ([GBATEK] "RDLINES_COUNT")
(defconstant +frame-cycles+ (* +line-cycles+ +frame-lines+))

;;; ---- the memories at their addresses -------------------------------------------------------------

(defconstant +main-base+ #x02000000)
(defconstant +main-size+ #x400000)
(defconstant +wram-base+ #x03000000)
(defconstant +wram-size+ #x8000)
(defconstant +pal-base+ #x05000000)
(defconstant +oam-base+ #x07000000)
(defconstant +pal-size+ #x800)
(defconstant +itcm-size+ #x8000)
(defconstant +dtcm-size+ #x4000)
(defconstant +bios-base+ #xFFFF0000)

;;; ---- the memories kept above the DS's address space ----------------------------------------------

(defconstant +itcm-store+ #x10000000)
(defconstant +dtcm-store+ #x10008000)
(defconstant +arm7-wram-store+ #x10010000)  ; the ARM7's own work RAM, 64 KiB (its program may be loaded there)
(defconstant +vram-store+ #x10100000)       ; the nine banks one after another, as the LCDC space has them
(defconstant +vram-size+ #xA4000)
(defconstant +flash-store+ #x10200000)      ; the firmware's flash, 256 KiB (arm7/pxi.lisp)
(defconstant +flash-size+ #x40000)
(defconstant +save-store+ #x10300000)       ; the card's save memory, at most 1 MiB (save.lisp)
(defconstant +save-max+ #x100000)
(defconstant +debug-store+ #x10400000)      ; the lines no$gba's debug port gathers, 4 KiB a CPU (io.lisp)
(defconstant +bios9-store+ #x10402000)      ; lle: the ARM9's BIOS, 4 KiB, and the ARM7's, 16 KiB (coldboot.lisp)
(defconstant +bios7-store+ #x10404000)
(defconstant +bands-store+ #x10500000)      ; --check-bands: a second copy of VRAM, palettes and OAM (bands.lisp)
(defconstant +card-base+ #x20000000)        ; the card image
(defconstant +card-max+ #x20000000)         ; 512 MiB, the largest card *(unverified)*
(defconstant +gbacard-base+ #x40000000)     ; the GBA slot's cartridge image (gbaslot.lisp)
(defconstant +gbacard-max+ #x2000000)       ; 32 MiB, the slot's ROM space
(defconstant +gbasave-store+ #x42000000)    ; its save memory, at most 128 KiB, then what its file has past it
(defconstant +gbasave-max+ #x100000)        ; the longest such file, 1 MiB

;; what the board keeps for itself above the DS's address space; the 512 MiB card image and the
;; GBA slot's 32 MiB ROM + 1 MiB save need the whole 4 GiB guest memory (a 1 GiB window puts
;; staging at 20000000h)
(own-memory (+itcm-store+ +itcm-size+)
            (+dtcm-store+ +dtcm-size+)
            (+arm7-wram-store+ #x10000)
            (+vram-store+ +vram-size+)
            (+flash-store+ +flash-size+)
            (+save-store+ +save-max+)
            (+debug-store+ #x2000)
            (+bios9-store+ #x1000)
            (+bios7-store+ #x4000)
            (+bands-store+ (+ +vram-size+ +pal-size+ +pal-size+))
            (+card-base+ +card-max+)
            (+gbacard-base+ +gbacard-max+)
            (+gbasave-store+ +gbasave-max+))

;;; ---- main memory ---------------------------------------------------------------------------------

;; where main memory's bus address A (02000000h-02FFFFFFh, 4 MiB mirrored) is in guest memory
(defmacro main-at (a) `(+ +main-base+ (logand ,a (- +main-size+ 1))))

