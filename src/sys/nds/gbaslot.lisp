;;;; gbaslot.lisp - the GBA cartridge in the DS's second slot: its image, its SRAM or flash, its save file.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; --gba-card's image (.gba) is read whole to +GBACARD-BASE+ (params.lisp);
;;;; bus.lisp's SLOT-READ and SLOT-WRITE give it to the CPU that EXMEMCNT's
;;;; bit 7 names, after [MELONDS]'s src/GBACart.cpp and src/NDS.cpp. Without
;;;; the option the slot is empty.
;;;;
;;;; The save memory's kind is the tag in the image: SRAM of 32 KiB, or flash
;;;; of 64 or 128 KiB; with no tag it is SRAM. It is at 0A000000h, repeated
;;;; every 64 KiB, SRAM twice in each. The tags, SRAM and the flash's commands
;;;; are the GBA's own (src/sys/gbads/savemem.lisp, with their source).
;;;;
;;;; Kept as the GBA's here where [MELONDS]'s CartGame differs: SRAM's mirror and the untagged image's, a ROM read
;;;; past the end (the address, not 0), the flash's ID exit, chip erase, sector alignment and program.
;;;;
;;;; The memory reads FFh until written. With --saves it is
;;;; FS-ROOT/nds/<GBA game code>.gba.sav (save.lisp's way): what a file
;;;; longer than the memory has past it stays there; one of more than 1 MiB
;;;; stops the run, and stays as it is.
;;;;
;;;; Not described: the EEPROM and the GPIO port, both in the ROM's space.

(in-package :sys.nds)

(declaim (type u32 *gbacard-size* *gbasave-path*)
         (type u8 *gbacard-kind* *gbasave-dirty* *gbaflash-phase* *gbaflash-cmd* *gbaflash-id* *gbaflash-bank*))
(defparameter *gbacard-size* 0)          ; the image's bytes, 0 an empty slot
(defparameter *gbacard-kind* 0)          ; SAVE-TAG's
(defparameter *gbasave-dirty* 0)
(defparameter *gbasave-path* 0)
(define-run-variables *gbasave-path*)    ; an address this run gave out
(defparameter *gbaflash-phase* 0)
(defparameter *gbaflash-cmd* 0)
(defparameter *gbaflash-id* 0)
(defparameter *gbaflash-bank* 0)

(defun nds-load-gba-card (image-arg)
  "the GBA cartridge image named by command-line argument IMAGE-ARG into the second slot -> 0, or an error (said)"
  (declare (type u32 image-arg))
  (let* ((name (stage-alloc 4096)) (len (host-arg image-arg name 4000))
         (h (if (< len 0) -1 (host-file-open name len))))
    (if (< h 0)
        (progn (say 0 "gba card: cannot open the image") fmt-e-io)
        (let ((size (host-file-size h)))
          (cond ((or (< size #xC0) (> size +gbacard-max+))
                 (host-file-close h)
                 (say 0 "gba card: " (dec size) " bytes is no GBA cartridge image (192 bytes to 32 MiB)")
                 fmt-e-format)
                ((< (host-file-read h 0 +gbacard-base+ size) size)
                 (host-file-close h)
                 (say 0 "gba card: the image could not be read whole")
                 fmt-e-io)
                (t (host-file-close h)
                   ;; an odd size's last halfword
                   (when (< size +gbacard-max+) (mem-write 8 (+ +gbacard-base+ size) 0))
                   (setq *gbacard-size* size *gbacard-kind* (save-tag +gbacard-base+ (wrap 32 size)))
                   0))))))

(defun gba-card-say ()
  (when (/= *gbacard-size* 0)
    (say 1 "gba card: [" (text (+ +gbacard-base+ #xAC) 4) "], " (udec *gbacard-size*) " bytes"))
  nil)

(defun gba-rom-half (off decay)
  "the halfword at OFF of the slot's ROM space: the image's, past its end the open bus"
  (declare (type u32 off decay))
  (if (< off *gbacard-size*)
      (mem-read 16 (+ +gbacard-base+ off) :le)
      (logior (logand (ash off -1) #xFFFF) decay)))

;;; ---- the save memory -----------------------------------------------------------------------------------

(defun gbasave-kind ()
  "the kind of the save memory's chip: with no tag, SRAM"
  (if (= *gbacard-kind* +save-none+) +save-sram+ *gbacard-kind*))

(defun gbasave-bytes ()
  "the save memory's size, its file's; an EEPROM's is not described"
  (if (or (= *gbacard-size* 0) (= *gbacard-kind* +save-eeprom+))
      0
      (save-chip-bytes (gbasave-kind))))

(define-save-chip :at gbasave-at :read gbasave-chip-read :erase gbasave-erase :write gbasave-chip-write
                  :store +gbasave-store+ :kind (gbasave-kind) :size (gbasave-bytes) :phase *gbaflash-phase*
                  :cmd *gbaflash-cmd* :id *gbaflash-id* :bank *gbaflash-bank* :dirty *gbasave-dirty*)

(defun gba-save-read (a)
  "the byte at A (0A000000h-0AFFFFFFh)"
  (declare (type u32 a))
  (cond ((= *gbacard-size* 0) #xFF)
        ((= *gbacard-kind* +save-eeprom+) 0)   ; [MELONDS]'s SRAMRead_EEPROM
        (t (gbasave-chip-read a))))

(defun gba-card-write (a v)
  "the byte V written at A, in the save memory or in the ROM's space, by the CPU that has the slot"
  (declare (type u32 a) (type u8 v))
  (cond ((= *gbacard-size* 0) nil)
        ((= (ash a -25) 4)
         (when (once 62)
           (say 0 "gba card: a write to its ROM's space (at " (hex a 8)
                "h: an EEPROM, the GPIO port), not described: it is lost")))
        ((and (= (ash a -24) 10) (/= (gbasave-bytes) 0)) (gbasave-chip-write a v)))
  nil)

;;; ---- the file (--saves) ---------------------------------------------------------------------------------

(defun gbasave-path ()
  "\"/nds/<GBA game code>.gba.sav\" in staging -> its length"
  (when (= *gbasave-path* 0) (setq *gbasave-path* (stage-alloc 64)))
  (put-literal *gbasave-path* "/nds/")
  (guest-move (+ *gbasave-path* 5) (+ +gbacard-base+ #xAC) 4)
  (put-literal (+ *gbasave-path* 9) ".gba.sav")
  17)

(defun gbasave-open ()
  "--saves: the save memory from its file; what a longer one has past it stays there (GBA-SAVE-FLUSH)"
  (when (= *gbasave-path* 0) (setq *gbasave-path* (stage-alloc 64)))
  (put-literal *gbasave-path* "/nds")
  (save-file-mkdir *gbasave-path* 4)
  (when (save-code-p (+ +gbacard-base+ #xAC) 1)
    (let* ((h (save-file-open *gbasave-path* (gbasave-path))) (got h) (size 0) (n (gbasave-bytes)))
      (declare (type s32 h) (type s64 got size) (type u32 n))
      (when (>= h 0)
        (setq size (host-fs-size h) got (save-file-read h *gbasave-path* 17 +gbasave-store+ n))
        (save-file-close h))
      (cond ((= got -2) (setq *board-stop* 3))
            ((> size +gbasave-max+)
             (say 0 "save: " (text *gbasave-path* 17) " has " (udec (wrap 32 size)) " bytes, more than the "
                  (udec +gbasave-max+) " a GBA cartridge's can: nothing is run, the file stays as it is")
             (setq *board-stop* 3))
            ((>= got 0) (say 1 "save: " (udec (wrap 32 got)) " bytes from " (text *gbasave-path* 17))))))
  nil)

(defun gba-save-flush ()
  "--saves: the save memory to its file, after a change; what the file has past the chip's bytes is written with it"
  (when (and (= *opt-saves* 1) (= *gbasave-dirty* 1) (save-code-p (+ +gbacard-base+ #xAC) 0))
    (let* ((len (gbasave-path))
           (n (save-file-tail *gbasave-path* len +gbasave-store+ (gbasave-bytes) +gbasave-max+)))
      (setq *gbasave-dirty* (save-file-flush 2 *gbasave-path* len +gbasave-store+ n))))
  nil)

(defun gba-card-reset ()
  "the cartridge's save memory at the boot, from its file with --saves; every command ended"
  (setq *gbasave-dirty* 0 *gbaflash-phase* 0 *gbaflash-cmd* 0 *gbaflash-id* 0 *gbaflash-bank* 0)
  (when (/= *gbacard-size* 0)
    (dotimes (i #x4000) (mem-write 64 (+ +gbasave-store+ (* 8 i)) #xFFFFFFFFFFFFFFFF :le))
    (when (and (= *opt-saves* 1) (/= (gbasave-bytes) 0)) (gbasave-open)))
  nil)
