;;;; save.lisp - the cartridge's save memory: SRAM, flash with its commands, the EEPROM a bit at a time; its file.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;;
;;;; A port of [SCARLETNX-AGB] src/agb/board/save.c (its facts GBATEK's "GBA
;;;; Cart Backup" sections *(unverified)*):
;;;;
;;;; - The kind is the tag the SDK leaves in the ROM: an EEPROM is 512 bytes,
;;;;   8 KiB once a block past them is named. With no tag, the window at
;;;;   0E000000h acts as SRAM.
;;;; - The tags, SRAM and flash's commands are src/sys/gbads/savemem.lisp's,
;;;;   the DS's GBA slot's too; the window is at 0E000000h.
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

(defconstant +save-eeprom8k+ 5)

(defconstant +ee-idle+ 0)
(defconstant +ee-kind+ 1)
(defconstant +ee-write+ 2)
(defconstant +ee-read-block+ 3)
(defconstant +ee-read+ 4)

(declaim (type u8 *save-kind* *flash-phase* *flash-cmd* *flash-id* *flash-bank* *save-dirty* *ee-state* *ee-left*)
         (type u16 *ee-block*) (type u64 *ee-busy-until*) (type u32 *save-path*))
(defparameter *save-kind* +save-none+)
(defparameter *flash-phase* 0)
(defparameter *flash-cmd* +flash-none+)
(defparameter *flash-id* 0)
(defparameter *flash-bank* 0)
(defparameter *save-dirty* 0)
(defparameter *ee-state* +ee-idle+)
(defparameter *ee-left* 0)               ; the bits a read's answer has left
(defparameter *ee-block* 0)
(defparameter *ee-busy-until* 0)
(defparameter *save-path* 0)
(define-run-variables *save-path*)       ; an address this run gave out

(defun save-size ()
  "the bytes the save kind holds, its file's size (none: 0)"
  (case *save-kind*
    (4 #x200) (5 #x2000) (t (save-chip-bytes *save-kind*))))

;; SAVE-READ and SAVE-WRITE: the byte at A (0E000000h-0FFFFFFFh)
(define-save-chip :at save-at :read save-read :erase flash-erase :write save-write :store +save-base+
                  :kind *save-kind* :size (save-size) :phase *flash-phase* :cmd *flash-cmd* :id *flash-id*
                  :bank *flash-bank* :dirty *save-dirty*)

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
  (save-file-mkdir *save-path* 4)
  (when (save-code-p (+ +rom-base+ #xAC) 1)
    (let* ((h (save-file-open *save-path* (save-path))) (got h))
      (declare (type s32 h) (type s64 got))
      (when (>= h 0)
        (setq got (save-file-read h *save-path* 13 +save-base+ +save-max+))
        (when (>= got 0) (say 1 "save: " (dec got) " bytes from " (text *save-path* 13)))
        ;; an EEPROM's file of 8 KiB is the larger chip's
        (when (and (= *save-kind* +save-eeprom+) (> got #x200)) (setq *save-kind* +save-eeprom8k+))
        (save-file-close h)
        (when (> (save-size) 0) (setq got (save-file-rest *save-path* 13 +save-base+ (save-size) got))))
      (when (= got -2) (setq *board-stop* 3))))
  nil)

(defun saves-flush ()
  "--saves: the save memory to its file, at the vertical blank after a change; what the file has past the chip's bytes
   stays in it"
  (when (and (= *opt-saves* 1) (= *save-dirty* 1) (> (save-size) 0) (save-code-p (+ +rom-base+ #xAC) 0))
    (let ((len (save-path)))
      (setq *save-dirty* (save-file-flush 0 *save-path* len +save-base+
                                          (save-file-tail *save-path* len +save-base+ (save-size) save-file-max)))))
  nil)

(defun save-reset ()
  "the save chip as the cartridge was inserted: its kind from the ROM, every command ended"
  (setq *save-kind* (save-tag +rom-base+ *rom-size*) *flash-phase* 0 *flash-cmd* +flash-none+
        *flash-id* 0 *flash-bank* 0 *save-dirty* 0 *ee-state* +ee-idle+ *ee-left* 0 *ee-block* 0 *ee-busy-until* 0)
  nil)
