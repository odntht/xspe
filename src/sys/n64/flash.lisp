;;;; flash.lisp - the cartridge's save chip in domain 2: battery SRAM, or FlashRAM driven by commands.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [AETHER64] src/interfaces/flashram.c ([N64BREW] "FlashRAM").
;;;;
;;;; At 0800_0000h, cartridge domain 2 address 2: either plain battery SRAM
;;;; (read and written by PI DMA) or a 1 Mbit FlashRAM (Macronix
;;;; MX29L1100), told apart by use: the chip is SRAM until the game writes
;;;; its first FlashRAM command to +10000h, FlashRAM from then on. Both keep
;;;; their bytes in the same 128 KiB, so a save file is the same either
;;;; way. The commands (the top byte of a 32-bit write to +10000h):
;;;;
;;;;   4Bh  select page (low 16 bits; 128 bytes) for an erase
;;;;   78h  arm the erase of that page        3Ch  arm a chip erase
;;;;   D2h  run the armed erase               B4h  write mode: the next PI
;;;;   A5h  program the page buffer into the       DMA fills the page buffer
;;;;        page of the low 16 bits (flash only clears bits)
;;;;   E1h  status mode: reads return the status register
;;;;   F0h  read mode: PI DMA reads the array
;;;;
;;;; In read mode the PI's address is a halfword offset (a DMA reads from
;;;; twice it). The status register's high word reports the last operation
;;;; in its low byte (08h erase, 04h program); its low word is the chip's
;;;; ID (00C2_001Eh) libultra checks. A 32-bit read of the chip returns the
;;;; status's high word in status mode or at offset 0, else 0.
;;;;
;;;; The bytes live in guest memory at +SAVE-BASE+ (machine-private, outside
;;;; the N64's physical map), with the page buffer, the EEPROM and the
;;;; Controller Paks after them (pif.lisp); save.lisp keeps them in files.
;;;;
;;;; LLE only: nothing.

(in-package :sys.n64)

(defconstant +save-base+ #x20400000)
(defconstant +flash-size+ #x20000)
(defconstant +flash-page+ #x20420000)   ; the page buffer, 128 bytes
(defconstant +flash-id+ #x1111800100C2001E)

(defconstant fl-read 0)
(defconstant fl-status 1)
(defconstant fl-erase 2)
(defconstant fl-write 3)

(declaim (type u64 *flash-status*) (type u32 *flash-erase-at*) (type u8 *flash-mode* *flash-is* *flash-dirty*))
(defparameter *flash-status* +flash-id+)
(defparameter *flash-erase-at* 0)
(defparameter *flash-mode* 0)
(defparameter *flash-is* 0)            ; 1: a FlashRAM command was seen (until then SRAM)
(defparameter *flash-dirty* 0)         ; 1: changed since loaded or saved

(defun flash-reset ()
  "an erased chip (FFh), in read mode, taken for SRAM"
  (dotimes (i (ash +flash-size+ -3)) (mem-write 64 (+ +save-base+ (* 8 i)) #xFFFFFFFFFFFFFFFF))
  (dotimes (i 16) (mem-write 64 (+ +flash-page+ (* 8 i)) #xFFFFFFFFFFFFFFFF))
  (setq *flash-status* +flash-id+ *flash-erase-at* 0 *flash-mode* fl-read *flash-is* 0 *flash-dirty* 0)
  nil)

(defun flash-status-low (code)
  (declare (type u8 code))
  (setq *flash-status* (logior (logand *flash-status* #xFFFFFF00FFFFFFFF) (ash code 32)))
  nil)

(defun flash-read32 (off)
  (declare (type u32 off))
  (if (or (= *flash-mode* fl-status) (< off 4))
      (ash *flash-status* -32)
      0))

(defun flash-write32 (off v)
  (declare (type u32 off v))
  (when (>= off #x10000)                ; writes to the array's window are ignored
    (setq *flash-is* 1)                 ; only FlashRAM has a command register
    (let ((page (logand v #xFFFF)))
      (case (ash v -24)
        (#x4B (setq *flash-erase-at* (mod (* page 128) +flash-size+)))
        (#x78 (setq *flash-mode* fl-erase) (flash-status-low 8))
        (#x3C (setq *flash-mode* fl-erase *flash-erase-at* #xFFFFFFFF) (flash-status-low 8))
        (#xD2
         (when (= *flash-mode* fl-erase)
           (if (= *flash-erase-at* #xFFFFFFFF)
               (dotimes (i (ash +flash-size+ -3)) (mem-write 64 (+ +save-base+ (* 8 i)) #xFFFFFFFFFFFFFFFF))
               (dotimes (i 16) (mem-write 64 (+ +save-base+ *flash-erase-at* (* 8 i)) #xFFFFFFFFFFFFFFFF)))
           (setq *flash-dirty* 1))
         (setq *flash-mode* fl-read))
        (#xB4 (setq *flash-mode* fl-write))
        (#xA5
         (let ((at (+ +save-base+ (mod (* page 128) +flash-size+))))
           (dotimes (i 128)
             (mem-write 8 (+ at i) (logand (mem-read 8 (+ at i)) (mem-read 8 (+ +flash-page+ i))))))
         (setq *flash-dirty* 1)
         (flash-status-low 4))
        (#xE1 (setq *flash-mode* fl-status))
        (#xF0 (setq *flash-mode* fl-read))
        (t (say 2 "flash: unknown command " (hex v 8))))))
  nil)

(defun flash-dma-read (off dst n)
  "N bytes of the chip from OFF to guest DST (RDRAM)"
  (declare (type u32 off dst n))
  (cond ((= *flash-is* 0)                ; SRAM: plain memory
         (dotimes (i n) (mem-write 8 (+ dst i) (mem-read 8 (+ +save-base+ (mod (+ off i) +flash-size+))))))
        ((= *flash-mode* fl-status)
         (dotimes (i n) (mem-write 8 (+ dst i) (logand (ash *flash-status* (- (* 8 (- 7 (logand i 7))))) #xFF))))
        (t (let ((base (mod (* off 2) +flash-size+)))
             (dotimes (i n) (mem-write 8 (+ dst i) (mem-read 8 (+ +save-base+ (mod (+ base i) +flash-size+))))))))
  nil)

(defun flash-dma-write (off src n)
  "N bytes from guest SRC (RDRAM) to the chip at OFF"
  (declare (type u32 off src n))
  (cond ((= *flash-is* 0)
         (dotimes (i n) (mem-write 8 (+ +save-base+ (mod (+ off i) +flash-size+)) (mem-read 8 (+ src i))))
         (setq *flash-dirty* 1))
        ((/= *flash-mode* fl-write)
         (say 2 "flash: a DMA write outside write mode, ignored"))
        (t (guest-move +flash-page+ src (min n 128))))
  nil)
