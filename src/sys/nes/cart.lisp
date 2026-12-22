;;;; cart.lisp - the NES's cartridge: an iNES image read in, its PRG RAM's save.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [NESDEV] "INES", "NES 2.0", "NROM", "Mirroring". An image is a 16-byte
;;;; header ("NES" $1A; PRG ROM in 16 KiB units, CHR ROM in 8 KiB units; flags 6:
;;;; bit 0 the nametables' wiring, 1 a battery, 2 a 512-byte trainer, 3 four
;;;; screens, 4-7 the mapper's low nibble; flags 7: 4-7 its high nibble, 2-3
;;;; $08 for NES 2.0; byte 8 iNES's PRG RAM in 8 KiB units, 0 meaning 8 KiB; byte
;;;; 10 NES 2.0's PRG RAM and battery RAM, 64 << n bytes each; NES 2.0's other bits
;;;; this reads as zero), the trainer, PRG ROM, CHR ROM (none: 8 KiB of CHR RAM).
;;;; So an iNES image has PRG RAM at $6000 whatever its mapper, as the format
;;;; says and AccuracyCoin's notes allow; a NES 2.0 one has what its header gives.
;;;;
;;;; The mappers 0 to 4 (NROM, MMC1, UxROM, CNROM, MMC3) are mapper.lisp's; an
;;;; image with another is refused by its number.
;;;;
;;;; The saves (--saves): a battery's PRG RAM in the file nes/NAME.sav of the
;;;; platform's file system root, NAME the image's file name, read at power on
;;;; (none yet: the RAM starts at 0) and written back once a frame when the RAM
;;;; changed (lib's DEFINE-CARTRIDGE-SAVE, the Game Boy's too: whole beside the
;;;; old one, what a longer file has past the RAM kept; one that cannot be read
;;;; stops the run at the boot).

(in-package :sys.nes)

(defconstant +prg-rom-max+ (* 4 1024 1024))
(defconstant +chr-max+ (* 1024 1024))

(declaim (type u32 *prg-size* *chr-size* *prg-ram-size* *cart-name* *cart-name-len*)
         (type u16 *mapper*) (type u8 *chr-ram* *mirror* *battery*))
(defparameter *prg-size* 0)             ; PRG ROM's bytes
(defparameter *chr-size* 0)             ; CHR's bytes (ROM, or 8 KiB of RAM)
(defparameter *chr-ram* 0)              ; 1: CHR is RAM
(defparameter *prg-ram-size* 0)         ; PRG RAM's bytes at $6000 (0: none)
(defparameter *mapper* 0)
(defparameter *mirror* 0)               ; 0 horizontal, 1 vertical, 2 four screens
(defparameter *battery* 0)
(defparameter *cart-name* 0)            ; staging: the image's file name (the saves')
(defparameter *cart-name-len* 0)
(declaim (type u8 *saves* *cart-dirty*) (type u32 *save-buf*))
(defparameter *saves* 0)                ; --saves
(defparameter *cart-dirty* 0)           ; 1: PRG RAM written since the last save
(defparameter *save-buf* 0)             ; staging: the save's path

(defun say-mapper-name (m)
  "the common name of mapper M, when it has one the README lists"
  (declare (type u16 m))
  (host-write-string (case m (1 "(MMC1) ") (2 "(UxROM) ") (3 "(CNROM) ") (4 "(MMC3) ") (7 "(AxROM) ") (t "")))
  nil)

(defun prg-ram-bytes (head)
  "PRG RAM's size from the iNES header at HEAD: NES 2.0's byte 10 (64 << n bytes of RAM, low nibble, and of
   battery RAM, high nibble; 0 none), else iNES's byte 8 in 8 KiB units, 0 meaning 8 KiB; at most 32 KiB"
  (declare (type u32 head))
  (let ((b8 (mem-read 8 (+ head 8))) (b10 (mem-read 8 (+ head 10))))
    (declare (type u8 b8 b10))
    (min 32768
         (if (= (logand (mem-read 8 (+ head 7)) #x0C) #x08)
             (+ (if (= (logand b10 15) 0) 0 (ash 64 (logand b10 15)))
                (if (= (ash b10 -4) 0) 0 (ash 64 (ash b10 -4))))
             (* (max b8 1) 8192)))))

(defun cart-load (i)
  "the image named by command-line argument I -> 0, or an error (said): not an iNES image, too large, or a mapper
   that is not described"
  (declare (type u32 i))
  (let* ((name (stage-alloc 4096)) (len (host-arg i name 4000)) (h (if (< len 0) -1 (host-file-open name len)))
         (head (stage-alloc 16)))
    (if (< h 0)
        (progn (say 0 "cart: cannot open the cartridge image") fmt-e-io)
        (let ((size (host-file-size h)))
          (if (or (< size 16) (< (host-file-read h 0 head 16) 16)
                  (/= (mem-read 32 head :le) #x1A53454E))
              (progn (host-file-close h)
                     (say 0 "cart: the image is no iNES image (its first bytes are not \"NES\" $1A)")
                     fmt-e-format)
              (let* ((f6 (mem-read 8 (+ head 6))) (f7 (mem-read 8 (+ head 7)))
                     (prg (* (mem-read 8 (+ head 4)) 16384)) (chr (* (mem-read 8 (+ head 5)) 8192))
                     (skip (+ 16 (if (logbitp 2 f6) 512 0)))
                     (m (logior (ash f6 -4) (logand f7 #xF0))))
                (declare (type u8 f6 f7) (type u32 prg chr skip) (type u16 m))
                (cond ((or (= prg 0) (> prg +prg-rom-max+) (> chr +chr-max+) (< size (+ skip prg chr)))
                       (host-file-close h)
                       (say 0 "cart: the header gives " (udec prg) " bytes of PRG ROM and " (udec chr)
                            " of CHR ROM, which the image's " (dec size) " bytes do not hold")
                       fmt-e-format)
                      ((> m 4)
                       (host-file-close h)
                       (host-write-string "cart: mapper ")
                       (host-write-udec m)
                       (host-write-string " ")
                       (say-mapper-name m)
                       (say 0 "is not described yet (0 NROM, 1 MMC1, 2 UxROM, 3 CNROM and 4 MMC3 are; "
                            "src/sys/nes/README.md)")
                       fmt-e-unsupported)
                      (t
                       (host-file-read h skip +prg-rom+ prg)
                       (when (> chr 0) (host-file-read h (+ skip prg) +chr+ chr))
                       (host-file-close h)
                       (setq *prg-size* prg *chr-size* (if (= chr 0) 8192 chr) *chr-ram* (if (= chr 0) 1 0)
                             *mapper* m *mirror* (if (logbitp 3 f6) 2 (logand f6 1)) *battery* (bit-at f6 1)
                             *prg-ram-size* (prg-ram-bytes head)
                             *cart-name* (path-name-start name len)
                             *cart-name-len* (- len (- (path-name-start name len) name)))
                       0))))))))

(defun cart-say ()
  "the cartridge as loaded, at --log 1"
  (when (>= *fmt-verbose* 1)
    (host-write-string "cart: mapper ")
    (host-write-udec *mapper*)
    (host-write-string ", PRG ROM ")
    (host-write-udec (floor *prg-size* 1024))
    (host-write-string (if (= *chr-ram* 1) " KiB, CHR RAM " " KiB, CHR ROM "))
    (host-write-udec (floor *chr-size* 1024))
    (host-write-string (case *mirror* (0 " KiB, nametables horizontal") (1 " KiB, nametables vertical")
                         (t " KiB, four screens")))
    (host-write-string (if (= *battery* 1) ", battery" ""))
    (host-newline))
  nil)

;;; ---- the saves (--saves) -------------------------------------------------------------------------

(define-cartridge-save save-file-load save-file-store "nes" *cart-name* *cart-name-len* *save-buf* +prg-ram+)

(defun cart-save-load ()
  "the battery's PRG RAM from the save, with --saves; --saves with no battery said -> 0, or FMT-E-IO for a save that is
   there and cannot be read (said)"
  (dotimes (j *prg-ram-size*) (mem-write 8 (+ +prg-ram+ j) 0))
  (cond ((= *saves* 0) nil)
        ((= *battery* 0)
         (say 0 "cart: --saves given, but the cartridge has no battery: nothing of this image is saved"))
        (t
         (let ((n (save-file-load *prg-ram-size*)))
           (declare (type s64 n))
           (cond ((= n -2) (return-from cart-save-load fmt-e-io))
                 ((< n 0)
                  (say 1 "cart: no save yet (nes/" (text *cart-name* *cart-name-len*) ".sav): the PRG RAM starts at 0"))
                 ((< n *prg-ram-size*)
                  (say 0 "cart: the save has " (dec n) " bytes of the PRG RAM's " (udec *prg-ram-size*)
                       ": the rest stays 0"))
                 (t nil)))))
  (setq *cart-dirty* 0)
  0)

(defun cart-save ()
  "the battery's PRG RAM back to the save, once a frame when it changed (--saves)"
  (when (and (= *saves* 1) (= *battery* 1) (= *cart-dirty* 1))
    (setq *cart-dirty* (save-file-store *prg-ram-size*)))
  nil)
