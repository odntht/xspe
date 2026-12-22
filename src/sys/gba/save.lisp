;;;; save.lisp - the cartridge's save memory: SRAM, flash with its commands, the EEPROM a bit at a time; its file.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;;
;;;; A port of [SCARLETNX-AGB] src/agb/board/save.c (its facts GBATEK's "GBA
;;;; Cart Backup" sections *(unverified)*):
;;;;
;;;; - The kind is the tag the SDK leaves in the ROM: FLASH1M_V (flash of 128
;;;;   KiB), FLASH512_V or FLASH_V (64 KiB), SRAM_V (32 KiB), EEPROM_V (512
;;;;   bytes, 8 KiB once a block past them is named); the first tag in the
;;;;   image, and at one place the first of that list. With none, the window
;;;;   at 0E000000h acts as SRAM.
;;;; - SRAM and flash are on the 8-bit bus at 0E000000h, repeated every 64
;;;;   KiB; a 32 KiB SRAM has no 16th address line and repeats twice in it.
;;;; - Flash: each command written after the unlock (AAh at 5555h, 55h at
;;;;   2AAAh), at 5555h: 80h an erase's setup (then, unlocked again, 10h the
;;;;   chip or 30h at a 4 KiB sector), 90h and F0h the ID mode in and out (its
;;;;   two bytes: Panasonic's 32h 1Bh for 64 KiB, Sanyo's 62h 13h for 128 KiB),
;;;;   A0h a byte's program (it can only clear bits), B0h the bank (written at
;;;;   0) of a 128 KiB chip. A write out of sequence ends the command pending.
;;;; - EEPROM, at 0D000000h (its last 256 bytes for a ROM over 16 MiB, GBATEK):
;;;;   a request is a bit a halfword, 1 0 to write and 1 1 to read, the number
;;;;   of a 64-bit block (its 10 low bits count), a write's 64 bits and a 0,
;;;;   or a read's 0; the transfer's length says where the number ends (the
;;;;   DMA gives the halfwords it has left, the CPU's store 1). A read is
;;;;   answered by the next 68 reads: 4 that mean nothing, then the block's
;;;;   bits, the most significant first; a write keeps the chip busy, reading
;;;;   0, for 115000 cycles (mGBA's time), then 1.
;;;;
;;;; The memory reads FFh until written. With --saves it is read at the boot
;;;; from the platform's file system root, gba/<game code>.sav, and written
;;;; back there at the vertical blank after a change, as the DS's and the
;;;; N64's saves are; without it (the default) it is kept for the run only.

(in-package :sys.gba)

;; the platform's guest file system (unix: below --fs-root), as src/sys/nds/arm7/pxi.lisp declares it
(defhost host-fs-open ((path u32) (len u32) (flags u32)) s32 -1)
(defhost host-fs-close ((h u32)) s32 0)
(defhost host-fs-read ((h u32) (ea u32) (n u64)) s64 0)
(defhost host-fs-mkdir ((path u32) (len u32)) s32 0)

(defconstant +save-none+ 0)
(defconstant +save-sram+ 1)
(defconstant +save-flash64+ 2)
(defconstant +save-flash128+ 3)
(defconstant +save-eeprom+ 4)
(defconstant +save-eeprom8k+ 5)

(defconstant +flash-none+ 0)
(defconstant +flash-erase+ 1)
(defconstant +flash-program+ 2)
(defconstant +flash-bank+ 3)

(defconstant +ee-idle+ 0)
(defconstant +ee-kind+ 1)
(defconstant +ee-write+ 2)
(defconstant +ee-read-block+ 3)
(defconstant +ee-read+ 4)

(declaim (type u8 *save-kind* *flash-phase* *flash-cmd* *flash-id* *flash-bank* *save-dirty* *ee-state* *ee-left*)
         (type u16 *ee-block*) (type u64 *ee-busy-until*) (type u32 *save-path*))
(defparameter *save-kind* +save-none+)
(defparameter *flash-phase* 0)           ; the unlock: AAh seen (1), then 55h (2)
(defparameter *flash-cmd* +flash-none+)  ; the command waiting for its write
(defparameter *flash-id* 0)
(defparameter *flash-bank* 0)
(defparameter *save-dirty* 0)            ; written since the file was
(defparameter *ee-state* +ee-idle+)
(defparameter *ee-left* 0)               ; the bits a read's answer has left
(defparameter *ee-block* 0)
(defparameter *ee-busy-until* 0)
(defparameter *save-path* 0)

(defun save-detect ()
  "the save kind the ROM's tag names"
  (let ((end (if (> *rom-size* 10) (- *rom-size* 10) 0)) (i 0) (kind +save-none+) (found 0))
    (declare (type u32 end i) (type u8 kind found))
    (loop while (and (= found 0) (< i end))
          do (let* ((a (+ +rom-base+ i)) (c (mem-read 8 a :le)))
               (declare (type u32 a c))
               (cond ((and (= c 70) (bytes= a "FLASH1M_V")) (setq kind +save-flash128+ found 1))
                     ((and (= c 70) (bytes= a "FLASH512_V")) (setq kind +save-flash64+ found 1))
                     ((and (= c 70) (bytes= a "FLASH_V")) (setq kind +save-flash64+ found 1))
                     ((and (= c 83) (bytes= a "SRAM_V")) (setq kind +save-sram+ found 1))
                     ((and (= c 69) (bytes= a "EEPROM_V")) (setq kind +save-eeprom+ found 1))))
             (setq i (+ i 1)))
    kind))

(defun save-size ()
  "the bytes the save kind holds, its file's size (none: 0)"
  (case *save-kind*
    (1 #x8000) (2 #x10000) (3 #x20000) (4 #x200) (5 #x2000) (t 0)))

(defun save-offset (a)
  (declare (type u32 a))
  (let ((o (logand a #xFFFF)))
    (declare (type u32 o))
    (cond ((= *save-kind* +save-sram+) (logand o #x7FFF))
          ((= *save-kind* +save-flash128+) (logior o (ash *flash-bank* 16)))
          (t o))))

(defun save-read (a)
  "the save memory's byte at A (0E000000h-0FFFFFFFh)"
  (declare (type u32 a))
  (if (= *flash-id* 1)
      (case (logand a #xFF)
        (0 (if (= *save-kind* +save-flash128+) #x62 #x32))
        (1 (if (= *save-kind* +save-flash128+) #x13 #x1B))
        (t #xFF))
      (mem-read 8 (+ +save-base+ (save-offset a)) :le)))

(defun flash-erase (a chip)
  (declare (type u32 a) (type u8 chip))
  (if (= chip 1)
      (dotimes (i (save-size)) (mem-write 8 (+ +save-base+ i) #xFF :le))
      (let ((base (+ +save-base+ (if (= *save-kind* +save-flash128+) (ash *flash-bank* 16) 0) (logand a #xF000))))
        (declare (type u32 base))
        (dotimes (i #x1000) (mem-write 8 (+ base i) #xFF :le))))
  (setq *save-dirty* 1)
  nil)

(defun save-write (a v)
  "the byte V written to the save memory at A: SRAM's, or a flash command's"
  (declare (type u32 a) (type u8 v))
  (if (or (= *save-kind* +save-none+) (= *save-kind* +save-sram+))
      (let ((g (+ +save-base+ (save-offset a))))
        (declare (type u32 g))
        (unless (= (mem-read 8 g :le) v) (setq *save-dirty* 1))
        (mem-write 8 g v :le))
      (let ((o (logand a #xFFFF)))
        (declare (type u32 o))
        (cond ((= *flash-cmd* +flash-program+)
               (let ((g (+ +save-base+ (save-offset a))))
                 (declare (type u32 g))
                 (mem-write 8 g (logand (mem-read 8 g :le) v) :le))
               (setq *save-dirty* 1 *flash-cmd* +flash-none+ *flash-phase* 0))
              ((= *flash-cmd* +flash-bank+)
               (when (= o 0) (setq *flash-bank* (logand v 1)))
               (setq *flash-cmd* +flash-none+ *flash-phase* 0))
              ((and (= o #x5555) (= v #xAA) (= *flash-phase* 0)) (setq *flash-phase* 1))
              ((and (= o #x2AAA) (= v #x55) (= *flash-phase* 1)) (setq *flash-phase* 2))
              ((and (= *flash-phase* 2) (= v #x30))
               (when (= *flash-cmd* +flash-erase+) (flash-erase a 0))
               (setq *flash-cmd* +flash-none+ *flash-phase* 0))
              ((and (= *flash-phase* 2) (= o #x5555))
               (let ((erase (= *flash-cmd* +flash-erase+)))
                 (setq *flash-cmd* +flash-none+ *flash-phase* 0)
                 (case v
                   (#x10 (when erase (flash-erase a 1)))
                   (#x80 (setq *flash-cmd* +flash-erase+))
                   (#x90 (setq *flash-id* 1))
                   (#xF0 (setq *flash-id* 0))
                   (#xA0 (setq *flash-cmd* +flash-program+))
                   (#xB0 (setq *flash-cmd* +flash-bank+))
                   (t nil))))
              (t (setq *flash-cmd* +flash-none+ *flash-phase* 0)))))
  nil)

;;; ---- the EEPROM ----------------------------------------------------------------------------------------

(defun eeprom-at-p (a)
  "the halfword at A (0D000000h-0DFFFFFFh) is the EEPROM's: the save is one, and A is in its window"
  (declare (type u32 a))
  (and (>= *save-kind* +save-eeprom+)
       (or (<= *rom-size* #x1000000) (>= (logand a #xFFFFFF) #xFFFF00))))

(defun eeprom-reach (block)
  "a block past the 512-byte chip's 64 makes it the 8 KiB one"
  (declare (type u16 block))
  (when (and (>= block #x40) (= *save-kind* +save-eeprom+)) (setq *save-kind* +save-eeprom8k+))
  nil)

(defun eeprom-write (v left)
  "a bit of a request (V's bit 0), LEFT the halfwords of its transfer left counting this one"
  (declare (type u32 v left))
  (let ((bit (logand v 1)))
    (declare (type u32 bit))
    (case *ee-state*
      (1 (setq *ee-state* (if (= bit 1) +ee-read-block+ +ee-write+) *ee-block* 0))
      (2 (cond ((> left 65) (setq *ee-block* (logand (logior (ash *ee-block* 1) bit) #x3FF)))
               ((> left 1)
                (let* ((at (- 65 left)) (g (+ +save-base+ (* *ee-block* 8) (ash at -3)))
                       (mask (ash #x80 (- (logand at 7)))) (old (mem-read 8 g :le)))
                  (declare (type u32 at g mask old))
                  (eeprom-reach *ee-block*)
                  (mem-write 8 g (if (= bit 1) (logior old mask) (logand old (logxor mask #xFF))) :le)
                  (unless (= (mem-read 8 g :le) old) (setq *save-dirty* 1))
                  (setq *ee-busy-until* (+ *cycles* 115000))))
               (t (setq *ee-state* +ee-idle+))))
      (3 (if (> left 1)
             (setq *ee-block* (logand (logior (ash *ee-block* 1) bit) #x3FF))
             (progn (eeprom-reach *ee-block*) (setq *ee-state* +ee-read+ *ee-left* 68))))
      (t (setq *ee-state* (if (= bit 1) +ee-kind+ +ee-idle+)))))
  nil)

(defun eeprom-read ()
  "a bit read: 0 while a write is busy and 1 after, or a read request's answer"
  (if (/= *ee-state* +ee-read+)
      (if (< *cycles* *ee-busy-until*) 0 1)
      (let ((at (- 68 *ee-left*)))
        (declare (type u32 at))
        (setq *ee-left* (- *ee-left* 1))
        (when (= *ee-left* 0) (setq *ee-state* +ee-idle+))
        (if (< at 4)
            0
            (let ((k (- at 4)))
              (declare (type u32 k))
              (logand (ash (mem-read 8 (+ +save-base+ (* *ee-block* 8) (ash k -3)) :le) (- (- 7 (logand k 7)))) 1))))))

;;; ---- the file (--saves) ---------------------------------------------------------------------------------

(defun save-path ()
  "\"/gba/<game code>.sav\" in staging -> its length"
  (when (= *save-path* 0) (setq *save-path* (stage-alloc 64)))
  (put-literal *save-path* "/gba/")
  (guest-move (+ *save-path* 5) (+ +rom-base+ #xAC) 4)
  (put-literal (+ *save-path* 9) ".sav")
  13)

(defun saves-open ()
  "--saves: the save memory from its file, when there is one"
  (when (= *save-path* 0) (setq *save-path* (stage-alloc 64)))
  (put-literal *save-path* "/gba")
  (host-fs-mkdir *save-path* 4)
  (let ((h (host-fs-open *save-path* (save-path) 0)))
    (when (>= h 0)
      (let ((got (host-fs-read h +save-base+ +save-max+)))
        (say 1 "save: " (dec got) " bytes from " (text *save-path* 13))
        ;; an EEPROM's file of 8 KiB is the larger chip's
        (when (and (= *save-kind* +save-eeprom+) (> got #x200)) (setq *save-kind* +save-eeprom8k+)))
      (host-fs-close h))
    ;; -1, no such file, is a new save; one that is there and cannot be opened is the user's
    (when (< h -1)
      (say 0 "save: " (text *save-path* 13) " is there and cannot be opened: nothing is run, the file stays as it is")
      (setq *board-stop* 3)))
  nil)

(defun saves-flush ()
  "--saves: the save memory to its file, at the vertical blank after a change"
  (when (and (= *opt-saves* 1) (= *save-dirty* 1) (> (save-size) 0))
    (let ((len (save-path)))
      (setq *save-dirty* (save-file-flush 0 *save-path* len +save-base+ (save-size)))))
  nil)

(defun save-reset ()
  "the save chip as the cartridge was inserted: its kind from the ROM, every command ended"
  (setq *save-kind* (save-detect) *flash-phase* 0 *flash-cmd* +flash-none+ *flash-id* 0 *flash-bank* 0
        *save-dirty* 0 *ee-state* +ee-idle+ *ee-left* 0 *ee-block* 0 *ee-busy-until* 0)
  nil)
