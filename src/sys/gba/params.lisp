;;;; params.lisp - the GBA's numbers: its clock, the display's timing, its memories and where the board keeps each.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The CPU's clock is 16.777216 MHz (2^24 Hz); a line of the display is 1232
;;;; of its cycles (308 dots of 4), its horizontal blank from cycle 1007; a
;;;; frame is 228 lines, 160 of them shown: 280896 cycles, 59.7275 frames a
;;;; second ([NBA] Sources/HW/PPU/PPU.cc).
;;;;
;;;; The memories (GBATEK "GBA Memory Map" *(unverified)*, as [SCARLETNX-AGB]
;;;; and [NBA] Sources/Bus/Bus.cc decode them): the BIOS 16 KiB at 0 (no image
;;;; here: the HLE BIOS is not code), the work RAM on the board (EWRAM) 256 KiB
;;;; at 02000000h, the work RAM in the CPU (IWRAM) 32 KiB at 03000000h, the
;;;; registers at 04000000h, the palette 1 KiB at 05000000h, VRAM 96 KiB at
;;;; 06000000h, the OAM 1 KiB at 07000000h, the cartridge's ROM up to 32 MiB at
;;;; 08000000h (and again at 0A000000h and 0C000000h), its save memory at
;;;; 0E000000h. Each is mirrored through its 16 MiB (bus.lisp).
;;;;
;;;; The core's flat guest memory holds them at their own addresses (their
;;;; first copy: bus.lisp folds a mirror onto it), the save memory at its own
;;;; too: the guest never reaches these addresses except through bus.lisp.

(in-package :sys.gba)

;;; ---- clocks --------------------------------------------------------------------------------------

(defconstant +cpu-hz+ 16777216)
(defconstant +line-cycles+ 1232)
(defconstant +hblank-cycle+ 1007)
(defconstant +frame-lines+ 228)
(defconstant +screen-lines+ 160)
(defconstant +screen-width+ 240)
(defconstant +frame-cycles+ (* +line-cycles+ +frame-lines+))

;;; ---- the memories at their addresses -------------------------------------------------------------

(defconstant +bios-size+ #x4000)
(defconstant +ewram-base+ #x02000000)
(defconstant +ewram-size+ #x40000)
(defconstant +iwram-base+ #x03000000)
(defconstant +iwram-size+ #x8000)
(defconstant +pal-base+ #x05000000)
(defconstant +pal-size+ #x400)
(defconstant +vram-base+ #x06000000)
(defconstant +vram-size+ #x18000)
(defconstant +oam-base+ #x07000000)
(defconstant +oam-size+ #x400)
(defconstant +rom-base+ #x08000000)
(defconstant +rom-max+ #x2000000)           ; 32 MiB, the cartridge's address space
(defconstant +save-base+ #x0E000000)        ; the chip's bytes, then what its file has past them (SAVE-FILE-MAX)
(defconstant +save-max+ #x20000)            ; 128 KiB, the largest flash

;;; ---- an access of a width known at run time (8, 16 or 32 bits), little-endian ---------------------

(defmacro mem-rd (width g)
  `(case ,width (8 (mem-read 8 ,g :le)) (16 (mem-read 16 ,g :le)) (t (mem-read 32 ,g :le))))
(defmacro mem-wr (width g v)
  `(case ,width (8 (mem-write 8 ,g (ldb (byte 8 0) ,v) :le)) (16 (mem-write 16 ,g (ldb (byte 16 0) ,v) :le))
     (t (mem-write 32 ,g ,v :le))))
