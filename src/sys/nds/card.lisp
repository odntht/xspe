;;;; card.lisp - the card: its image's loader (the header, the two programs, the secure area, the overlays) and the card slot.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The image (.nds) is read whole to +CARD-BASE+ (params.lisp): the card's
;;;; data port reads it there. Its layout is GBATEK's "DS Cartridge Header"
;;;; *(unverified)*, as [SCARLETNX-NDS] src/nds/cartridge/rom.c reads it:
;;;;
;;;;   000h title (12)  00Ch game code (4)  010h maker (2)  014h chip size (128 KiB << n)
;;;;   01Eh version     020h-02Ch the ARM9 program: its offset, entry, address, size
;;;;   030h-03Ch the ARM7 program, the same      040h, 044h the file name table (FNT)
;;;;   048h, 04Ch the file allocation table (FAT) 050h, 054h the ARM9's overlay table
;;;;   058h, 05Ch the ARM7's overlay table        06Ch the secure area's CRC-16
;;;;   15Eh the header's CRC-16 (of 000h-15Dh)
;;;;
;;;; The ARM9 program goes to main memory at its address. The SDK's start code
;;;; decompresses it backwards in place when its module parameters say so
;;;; (MIi_UncompressBackward): the loader does that here, and clears the word
;;;; the start code decompresses by, as [SCARLETNX-NDS] does. The module
;;;; parameters are found after the program in the image (the word E
;;;; DEC00621h, then their offset), else by the two words that end them
;;;; (DEC00621h, 2106C0DEh) in the program's first 16 KiB: 00h-08h the
;;;; autoload list's start, end and source, 14h the compressed program's end
;;;; (0: not compressed), 18h the SDK's version. The autoload blocks are the
;;;; start code's to copy (it runs). The ARM7 program is loaded too, to main
;;;; memory or to the ARM7's own work RAM (kept in +ARM7-WRAM-STORE+), and
;;;; not run: its side is the HLE ARM7's (arm7/).
;;;;
;;;; The overlays: each table entry (32 bytes: the overlay's ID, address,
;;;; size, BSS size, static initializers' start and end, its file's ID, and
;;;; its compressed size in bits 0-23 of the last word with bit 24 its
;;;; compression flag) names a file of the FAT (8 bytes each: start, end); the
;;;; SDK loads them from the card itself as the game plays. The loader checks
;;;; that every overlay's file is in the image, and counts them; the FNT's
;;;; first entry gives the number of directories.
;;;;
;;;; The secure area (key1.lisp): its first word 0 (the SDK leaves it out),
;;;; E7FFDEFFh (decrypted, the ID destroyed) or code (a homebrew program's)
;;;; is taken as it is; "encryObj" has its ID destroyed as the firmware does;
;;;; anything else is the card's encryption, which only the user's ARM7
;;;; BIOS (--bios7 FILE) decrypts: without it the image is refused, with a
;;;; message, as [SCARLETNX-NDS] does.
;;;;
;;;; The card slot (GBATEK "DS Cartridge Protocol" *(unverified)*,
;;;; [SCARLETNX-NDS] src/nds/board/card.c): the eight command bytes
;;;; (040001A8h), ROMCTRL (040001A4h: bits 24-26 the block size, 0 none, 1-6
;;;; 100h << n bytes, 7 four; bit 23 a word ready; bit 31 busy, written 1 to
;;;; start) and the data port (04100010h). A started game sends B7h (read the
;;;; image from the big-endian address in bytes 1-4; below 8000h the card
;;;; gives the 512 bytes at 8000h again) and B8h or 90h (the chip ID); every
;;;; other command reads FFh. The commands are taken plain, as the firmware
;;;; leaves the card after its KEY2 setup: the console's own hardware does
;;;; KEY2 on both ways, and its seeds (040001B0h-1BBh) are taken and not
;;;; used. In lle the card starts from its reset as a console's does
;;;; ([MELONDS] src/NDSCart/CartCommon.cpp): plain commands first (9Fh, 00h
;;;; the header, 90h the chip ID, 3Ch KEY1 on), then KEY1's, which the
;;;; firmware encrypts with the table of its own BIOS (1xh the chip ID, 2xh a
;;;; 4 KiB block of the secure area, 4xh KEY2 on, Axh the game's mode), then
;;;; the game's. Both CPUs share one ROMCTRL, AUXSPICNT and command here, where
;;;; the console has each its own. A block is there at once: a DMA
;;;; channel that waits for the card takes it whole. AUXSPICNT (040001A0h:
;;;; bit 14 the transfer-done interrupt, 15 the slot on) and AUXSPIDATA
;;;; (040001A2h): the save memory is on that serial bus (save.lisp).

(in-package :sys.nds)

;; the run interface's ARG-NONE (src/run/cli.lisp): no such argument
(defconstant +no-arg+ #xFFFFFFFF)

;;; ---- the image's facts ---------------------------------------------------------------------------

(declaim (type u32 *card-size* *gamecode* *chip-id* *arm9-entry* *arm9-addr* *arm9-size* *arm9-rom-size*
               *arm7-entry* *arm7-addr* *arm7-size* *sdk-version* *ovl9-count* *ovl7-count* *ovl-compressed*
               *fat-files* *fnt-dirs* *autoload-count* *blz-from*)
         (type u16 *header-crc* *secure-crc*) (type u8 *secure-kind*)
         (type u64 *card-hash*))
(defparameter *card-size* 0)
(defparameter *gamecode* 0)
(defparameter *chip-id* 0)
(defparameter *arm9-entry* 0)
(defparameter *arm9-addr* 0)
(defparameter *arm9-size* 0)             ; in main memory: decompressed
(defparameter *arm9-rom-size* 0)         ; in the image
(defparameter *arm7-entry* 0)
(defparameter *arm7-addr* 0)
(defparameter *arm7-size* 0)
(defparameter *sdk-version* 0)
(defparameter *ovl9-count* 0)
(defparameter *ovl7-count* 0)
(defparameter *ovl-compressed* 0)
(defparameter *fat-files* 0)
(defparameter *fnt-dirs* 0)
(defparameter *autoload-count* 0)
(defparameter *blz-from* 0)              ; the compressed program's size, 0 when it was not
(defparameter *header-crc* 0)
(defparameter *secure-crc* 0)
(defparameter *secure-kind* 0)           ; 0 none/zero, 1 destroyed ID, 2 code, 3 "encryObj", 4 decrypted with the BIOS
(defparameter *card-hash* 0)             ; the ARM9 program as main memory holds it after the load (FNV-1a)

(defmacro hdr32 (off) `(mem-read 32 (+ +card-base+ ,off) :le))
(defmacro hdr16 (off) `(mem-read 16 (+ +card-base+ ,off) :le))

(defun crc16 (crc ea n)
  "the BIOS's CRC-16 (the polynomial A001h, reflected) of the N guest bytes at EA, from CRC (GBATEK
   \"BIOS Misc Functions\", GetCRC16 *(unverified)*; [SCARLETNX-NDS] nds_crc16)"
  (declare (type u16 crc) (type u32 ea n))
  (let ((c crc))
    (declare (type u16 c))
    (dotimes (i n)
      (setq c (logxor c (mem-read 8 (+ ea i))))
      (dotimes (b 8) (setq c (if (logbitp 0 c) (logxor (ash c -1) #xA001) (ash c -1)))))
    c))

;;; ---- the backwards LZ of the SDK's programs and overlays -----------------------------------------

(defun blz-size (b compressed)
  "the size the stream of COMPRESSED bytes at guest B decompresses to, 0 when it has no footer"
  (declare (type u32 b compressed))
  (if (< compressed 8)
      0
      (let* ((bounds (mem-read 32 (+ b compressed -8) :le)) (extra (mem-read 32 (+ b compressed -4) :le))
             (top (ldb (byte 24 0) bounds)) (bottom (ldb (byte 8 24) bounds)))
        (if (or (< bottom 8) (> bottom top) (> top compressed) (> extra #x1000000))
            0
            (+ compressed extra)))))

(defun blz (b compressed capacity)
  "the stream at guest B decompressed in place into CAPACITY bytes ([SCARLETNX-NDS] nds_blz): from the
   stream's bottom down to its top, the output from the buffer's end down -> its size, 0 when damaged"
  (declare (type u32 b compressed capacity))
  (let ((size (blz-size b compressed)))
    (declare (type u32 size))
    (if (or (= size 0) (> size capacity))
        0
        (let* ((bounds (mem-read 32 (+ b compressed -8) :le))
               (src (- compressed (ldb (byte 8 24) bounds))) (stop (- compressed (ldb (byte 24 0) bounds)))
               (out size) (bad 0))
          (declare (type u32 src stop out) (type u8 bad))
          (loop while (and (> src stop) (= bad 0))
                do (setq src (- src 1))
                   (let ((flags (mem-read 8 (+ b src))) (bit 0))
                     (declare (type u32 flags bit))
                     (loop while (and (< bit 8) (> src stop) (= bad 0))
                           do (if (not (logbitp 7 flags))
                                  (if (= out 0)
                                      (setq bad 1)
                                      (progn (setq out (- out 1) src (- src 1))
                                             (mem-write 8 (+ b out) (mem-read 8 (+ b src)))))
                                  (if (< src (+ stop 2))
                                      (setq bad 1)
                                      (let* ((high (mem-read 8 (+ b (- src 1)))) (low (mem-read 8 (+ b (- src 2))))
                                             (dist (+ (logior (ash (logand high 15) 8) low) 3))
                                             (len (+ (ash high -4) 3)))
                                        (declare (type u32 dist len))
                                        (setq src (- src 2))
                                        (if (> len out)
                                            (setq bad 1)
                                            (dotimes (i len)
                                              (setq out (- out 1))
                                              (if (>= (+ out dist) size)
                                                  (setq bad 1)
                                                  (mem-write 8 (+ b out) (mem-read 8 (+ b out dist)))))))))
                              (setq flags (wrap 8 (ash flags 1)) bit (+ bit 1)))))
          (if (= bad 1) 0 size)))))

;;; ---- the loader ------------------------------------------------------------------------------------

(defun module-params ()
  "the ARM9 program's module parameters' address in main memory, 0 when it has none"
  (let ((after (+ +card-base+ (hdr32 #x20) *arm9-rom-size*)))
    (if (and (<= (+ (hdr32 #x20) *arm9-rom-size* 8) *card-size*) (= (mem-read 32 after :le) #xDEC00621)
             (/= (mem-read 32 (+ after 4) :le) 0) (<= (+ (mem-read 32 (+ after 4) :le) #x24) *arm9-rom-size*))
        (+ *arm9-addr* (mem-read 32 (+ after 4) :le))
        (let ((at 0) (found 0))
          (declare (type u32 at found))
          (loop while (and (= found 0) (<= (+ at 8) *arm9-rom-size*) (< at #x4000))
                do (when (and (= (mem-read 32 (+ *arm9-addr* at) :le) #xDEC00621)
                              (= (mem-read 32 (+ *arm9-addr* at 4) :le) #x2106C0DE) (>= at #x1C))
                     (setq found (+ *arm9-addr* (- at #x1C))))
                   (setq at (+ at 4)))
          found))))

(defun secure-area (bios7-arg)
  "the secure area's first 2 KiB, at the ARM9 program's start in main memory, as the firmware leaves them
   -> 0, or an error (said)"
  (declare (type u32 bios7-arg))
  (let* ((area *arm9-addr*) (first (mem-read 32 area :le)) (top (ldb (byte 8 24) first)))
    (cond ((or (= first 0) (= first +secure-destroyed+))
           (setq *secure-kind* (if (= first 0) 0 1)) 0)
          ((and (= first #x72636E65) (= (mem-read 32 (+ area 4) :le) #x6A624F79))
           (mem-write 32 area +secure-destroyed+ :le) (mem-write 32 (+ area 4) +secure-destroyed+ :le)
           (setq *secure-kind* 3) 0)
          ((or (= top #xEA) (= top #xE5) (= top #xE3) (= top #xE1))
           (setq *secure-kind* 2) 0)
          ((= bios7-arg +no-arg+)
           (say 0 "card: the image has its secure area encrypted, as the card holds it: give the DS's ARM7 BIOS"
                " (--bios7 FILE, 16384 bytes, CRC-32 1280F0D5) to decrypt it")
           fmt-e-nokey)
          (t
           (let* ((name (stage-alloc 4096)) (len (host-arg bios7-arg name 4000))
                  (h (if (< len 0) -1 (host-file-open name len))))
             (if (< h 0)
                 (progn (say 0 "card: cannot read the ARM7 BIOS (--bios7)") fmt-e-io)
                 (let* ((size (host-file-size h)) (b (stage-alloc +bios7-size+)))
                   (if (/= size +bios7-size+)
                       (progn (host-file-close h)
                              (say 0 "card: the file --bios7 names is not the DS's ARM7 BIOS: " (dec size)
                                   " bytes, the BIOS has 16384")
                              fmt-e-nokey)
                       (progn
                         (host-file-read h 0 b +bios7-size+)
                         (host-file-close h)
                         (let ((crc (crc32 b +bios7-size+)))
                           (cond ((/= crc +bios7-crc32+)
                                  (say 0 "card: the file --bios7 names is not the DS's ARM7 BIOS: its CRC-32 is "
                                       (hex crc 8) ", the BIOS's 1280F0D5")
                                  fmt-e-nokey)
                                 ((key1-secure-decrypt area (+ b +key1-table-at+) *gamecode*)
                                  (mem-write 32 area +secure-destroyed+ :le)
                                  (mem-write 32 (+ area 4) +secure-destroyed+ :le)
                                  (setq *secure-kind* 4) 0)
                                 (t (say 0 "card: the ARM7 BIOS does not decrypt the secure area with the game code: "
                                         "its ID reads " (hex (mem-read 32 area :le) 8) " "
                                         (hex (mem-read 32 (+ area 4) :le) 8) ", not encryObj; the image is damaged there")
                                    fmt-e-decrypt))))))))))))

(defun load-arm9 (bios7-arg)
  "the ARM9 program to main memory, its secure area, decompressed -> 0, or an error (said)"
  (declare (type u32 bios7-arg))
  (let ((off (hdr32 #x20)) (size (hdr32 #x2C)))
    (guest-move *arm9-addr* (+ +card-base+ off) size)
    (let ((r (if (and (>= off #x4000) (< off #x8000) (>= size #x800)) (secure-area bios7-arg) 0)))
      (if (/= r 0)
          r
          (let* ((params (module-params))
                 (ends (if (and (/= params 0) (<= (+ (- params *arm9-addr*) #x18) size))
                           (mem-read 32 (+ params #x14) :le) 0))
                 (compressed (if (and (> ends *arm9-addr*) (<= (- ends *arm9-addr*) size)) (- ends *arm9-addr*) 0)))
            (declare (type u32 params ends compressed))
            (when (and (/= params 0) (<= (+ (- params *arm9-addr*) #x1C) size))
              (setq *sdk-version* (mem-read 32 (+ params #x18) :le)))
            (setq *arm9-size* size)
            (cond ((= compressed 0) 0)
                  (t (let* ((whole (blz-size *arm9-addr* compressed))
                            (room (- (+ +main-base+ +main-size+) *arm9-addr*)))
                       (declare (type u32 whole room))
                       (cond ((= whole 0)
                              (say 0 "card: the ARM9 program says it is compressed up to " (hex ends 8)
                                   ", and has no footer there")
                              fmt-e-format)
                             ((> whole room)
                              (say 0 "card: the ARM9 program decompresses to " (hex whole 1)
                                   " bytes, more than main memory has above " (hex *arm9-addr* 8))
                              fmt-e-format)
                             ((= (blz *arm9-addr* compressed whole) 0)
                              (say 0 "card: the ARM9 program's compressed stream is damaged")
                              fmt-e-format)
                             (t
                              (mem-write 32 (+ params #x14) 0 :le)
                              (setq *blz-from* compressed *arm9-size* (max size whole))
                              ;; the autoload list: blocks of 12 bytes (to, size, BSS size)
                              (let ((list (mem-read 32 params :le)) (lend (mem-read 32 (+ params 4) :le)))
                                (when (and (>= list *arm9-addr*) (>= lend list) (<= (- lend list) #x100))
                                  (setq *autoload-count* (floor (- lend list) 12))
                                  (dotimes (i *autoload-count*)
                                    (let ((e (+ list (* 12 i))))
                                      (say 2 "card: autoload block to " (hex (mem-read 32 e :le) 8) ", "
                                           (hex (mem-read 32 (+ e 4) :le) 1) " bytes, BSS "
                                           (hex (mem-read 32 (+ e 8) :le) 1))))))
                              0))))))))))

(defun load-arm7 ()
  "the ARM7 program to its address: main memory, or the ARM7's work RAM (kept, not run)"
  (let ((off (hdr32 #x30)) (size (hdr32 #x3C)) (a *arm7-addr*))
    (cond ((and (>= a +main-base+) (<= (+ a size) (+ +main-base+ +main-size+)))
           (guest-move a (+ +card-base+ off) size))
          ((and (>= a #x037F8000) (<= (+ a size) #x03810000))
           (guest-move (+ +arm7-wram-store+ (- a #x037F8000)) (+ +card-base+ off) size))
          (t (say 1 "card: the ARM7 program's address " (hex a 8) " is neither main memory nor its work RAM:"
                  " not loaded"))))
  nil)

(defun overlay-table (off size)
  "the overlay table of SIZE bytes at image offset OFF: each overlay's file checked -> the count, or -1"
  (declare (type u32 off size))
  (let ((n 0) (bad 0) (at 0))
    (declare (type u32 n at) (type u8 bad))
    (loop while (and (<= (+ at 32) size) (= bad 0))
          do (let* ((e (+ off at)) (id (hdr32 e)) (file (hdr32 (+ e 24))) (flags (hdr32 (+ e 28)))
                    (fat (+ (hdr32 #x48) (* 8 file))))
               (if (or (>= file *fat-files*) (> (hdr32 (+ fat 4)) *card-size*) (< (hdr32 (+ fat 4)) (hdr32 fat)))
                   (progn (say 0 "card: overlay " (udec id) " names a file the image does not hold (" (udec file) ")")
                          (setq bad 1))
                   (progn (setq n (+ n 1))
                          (when (logbitp 24 flags) (setq *ovl-compressed* (+ *ovl-compressed* 1))))))
             (setq at (+ at 32)))
    (if (= bad 1) -1 n)))

(defun chip-id-of (size)
  "the chip ID a card of SIZE bytes answers with, as melonDS makes it (a Macronix one), [SCARLETNX-NDS] rom.c"
  (declare (type u32 size))
  (logior #xC2 (ash (if (and (>= size #x100000) (<= size #x8000000))
                        (- (ash size -20) 1)
                        (- #x100 (ash size -28)))
                    8)))

(defun card-read (image-arg)
  "the card image named by command-line argument IMAGE-ARG into +CARD-BASE+, *CARD-SIZE* its size -> 0, or an error
   (said)"
  (declare (type u32 image-arg))
  (let* ((name (stage-alloc 4096)) (len (host-arg image-arg name 4000))
         (h (if (< len 0) -1 (host-file-open name len))))
    (if (< h 0)
        (progn (say 0 "card: cannot open the image") fmt-e-io)
        (let ((size (host-file-size h)))
          (cond ((or (< size #x200) (> size +card-max+))
                 (host-file-close h)
                 (say 0 "card: " (dec size) " bytes is no DS card image (512 bytes to 512 MiB)")
                 fmt-e-format)
                ((< (host-file-read h 0 +card-base+ size) size)
                 (host-file-close h)
                 (say 0 "card: the image could not be read whole")
                 fmt-e-io)
                (t (host-file-close h)
                   (setq *card-size* size)
                   0))))))

(defun nds-load-card (image-arg bios7-arg)
  "CARD-READ of IMAGE-ARG, then its programs into memory (BIOS7-ARG: the ARM7 BIOS's argument, or +NO-ARG+) -> 0, or an
   error (said)"
  (declare (type u32 image-arg bios7-arg))
  (let ((r (card-read image-arg)))
    (if (= r 0) (card-parse bios7-arg) r)))

(defun card-parse (bios7-arg)
  (declare (type u32 bios7-arg))
  (setq *gamecode* (hdr32 #x0C) *arm9-entry* (hdr32 #x24) *arm9-addr* (hdr32 #x28) *arm9-rom-size* (hdr32 #x2C)
        *arm7-entry* (hdr32 #x34) *arm7-addr* (hdr32 #x38) *arm7-size* (hdr32 #x3C)
        *secure-crc* (hdr16 #x6C) *header-crc* (hdr16 #x15E)
        *fat-files* (floor (hdr32 #x4C) 8) *ovl-compressed* 0 *blz-from* 0 *autoload-count* 0 *sdk-version* 0)
  (setq *chip-id* (chip-id-of *card-size*))
  (let ((hc (crc16 #xFFFF +card-base+ #x15E)))
    (unless (= hc *header-crc*)
      (say 1 "card: the header's CRC-16 is " (hex hc 4) ", the header says " (hex *header-crc* 4) " (taken as it is)")))
  ;; the ROM size used (header 80h, GBATEK "DS Cartridge Header" *(unverified)*): an image cut shorter has lost
  ;; files, which read as FFh (an open bus) past its end; the game then fails in its own way
  (when (> (hdr32 #x80) *card-size*)
    (say 0 "card: the image is " (hex *card-size* 1) " bytes and its header says " (hex (hdr32 #x80) 1)
         " are used: it is cut short, and its files past the end read as FFh"))
  (cond ((or (> (+ (hdr32 #x20) *arm9-rom-size*) *card-size*) (< *arm9-addr* +main-base+)
             (> (+ *arm9-addr* *arm9-rom-size*) (+ +main-base+ +main-size+))
             (< *arm9-entry* *arm9-addr*) (>= *arm9-entry* (+ *arm9-addr* *arm9-rom-size*))
             (> (+ (hdr32 #x30) *arm7-size*) *card-size*)
             (> (+ (hdr32 #x48) (hdr32 #x4C)) *card-size*) (> (+ (hdr32 #x40) (hdr32 #x44)) *card-size*)
             (> (+ (hdr32 #x50) (hdr32 #x54)) *card-size*) (> (+ (hdr32 #x58) (hdr32 #x5C)) *card-size*))
         (say 0 "card: not a DS card image: its header names a program or a table outside it (ARM9 "
              (hex *arm9-addr* 8) " entry " (hex *arm9-entry* 8) " size " (hex *arm9-rom-size* 1) ")")
         fmt-e-format)
        (t
         (let ((r (load-arm9 bios7-arg)))
           (if (/= r 0)
               r
               (progn
                 (load-arm7)
                 ;; an ARM9 program with no SDK's module parameters is homebrew's: its ARM7 program (calico's,
                 ;; libnds') runs; the SDK's ARM7 is the HLE's (arm7/) in the hle mode, and runs too without it
                 (setq *arm7-lle* (build-case (:hle (if (= *sdk-version* 0) 1 0)) (t 1)))
                 (setq *fnt-dirs* (if (>= (hdr32 #x44) 8) (hdr16 (+ (hdr32 #x40) 6)) 0))
                 (let ((n9 (overlay-table (hdr32 #x50) (hdr32 #x54))) (n7 (overlay-table (hdr32 #x58) (hdr32 #x5C))))
                   (declare (type s32 n9 n7))
                   (if (or (< n9 0) (< n7 0))
                       fmt-e-format
                       (progn
                         (setq *ovl9-count* n9 *ovl7-count* n7)
                         (let ((h +gfx-fnv-offset+))
                           (declare (type u64 h))
                           (dotimes (i *arm9-size*) (setq h (gfx-mix h (mem-read 8 (+ *arm9-addr* i)))))
                           (setq *card-hash* h))
                         0)))))))))

(defun card-load-say ()
  "the card's lines: its title and code, its programs, its tables"
  (say 1 "card: '" (text +card-base+ (cstr-len +card-base+ 12)) "' [" (text (+ +card-base+ 12) 4) "] v"
       (udec (mem-read 8 (+ +card-base+ #x1E))) ", " (udec (ash *card-size* -10)) " KiB, chip ID " (hex *chip-id* 8))
  (say 1 "card: ARM9 at " (hex *arm9-addr* 8) " entry " (hex *arm9-entry* 8) ", " (hex *arm9-rom-size* 1)
       " bytes (compressed: " (hex *blz-from* 1) ", in memory " (hex *arm9-size* 1) "), SDK " (hex *sdk-version* 8)
       ", autoload blocks " (udec *autoload-count*))
  (say-on 1 "card: ARM7 at " (hex *arm7-addr* 8) " entry " (hex *arm7-entry* 8) ", " (hex *arm7-size* 1))
  (cond ((= *arm7-lle* 0) (say 1 " bytes (loaded; not run, the HLE ARM7 answers in its place)"))
        ((= *sdk-version* 0)
         (say 1 " bytes (run: the card has no SDK's module parameters, so its own ARM7 program)"))
        (t (say 1 " bytes (run: this build has no HLE ARM7, so the SDK's own ARM7 program)")))
  (say 1 "card: secure area " (udec *secure-kind*)
       " (0 zero, 1 decrypted, 2 code, 3 decrypted with its ID, 4 decrypted with the ARM7 BIOS); files " (udec *fat-files*) ", directories " (udec *fnt-dirs*) ", overlays ARM9 " (udec *ovl9-count*)
       " ARM7 " (udec *ovl7-count*) " (compressed " (udec *ovl-compressed*) ")")
  (say 1 "card: ARM9 program hash " (hex *card-hash* 16))
  nil)

;;; ---- the slot --------------------------------------------------------------------------------------

(declaim (type u32 *romctrl* *card-addr*) (type u8 *card-kind*) (type u16 *auxspicnt*)
         (type (simple-array u8 (8)) *card-cmd*) (type u64 *card-commands*))
(defparameter *romctrl* 0)
(defparameter *card-cmd* (make-array 8 :element-type 'u8 :initial-element 0))
(defparameter *card-addr* 0)             ; the next word's offset in the image
(defparameter *card-kind* 0)             ; what the block reads: 0 nothing (FFh), 1 the image, 2 the chip ID, 3 zeros
(declaim (type u8 *card-mode*))
(defparameter *card-mode* 2)             ; how the card takes commands: 0 plain, 1 KEY1, 2 as a started game's
(defparameter *auxspicnt* 0)            ; AUXSPICNT (save.lisp)
(defparameter *card-commands* 0)

(defun card-done ()
  (setq *romctrl* (logand *romctrl* (lognot #x80800000)) *card-left* 0)
  (when (logbitp 14 *auxspicnt*) (board-irq-raise-cpu (card-cpu) +irq-card-done+))
  nil)

(defmacro cmd32 (i)
  "the four command bytes from I, big-endian"
  `(logior (ash (aref *card-cmd* ,i) 24) (ash (aref *card-cmd* ,(+ i 1)) 16) (ash (aref *card-cmd* ,(+ i 2)) 8)
           (aref *card-cmd* ,(+ i 3))))

(defun card-start-command ()
  "lle: a command of the card's start, *CARD-MODE* 0 or 1 ([MELONDS] src/NDSCart/CartCommon.cpp's ROMCommandStart)"
  (setq *card-kind* 3)
  (cond ((= *card-size* 0) (setq *card-kind* 0))   ; no card: the bus reads FFh
        ((not (logbitp 29 *romctrl*)) nil)     ; held in its reset
        ((= *card-mode* 0)
         (case (aref *card-cmd* 0)
           (#x9F (setq *card-kind* 0))
           (#x00 (setq *card-kind* 1 *card-addr* (logand (cmd32 1) #xFFF)))
           (#x90 (setq *card-kind* 2))
           (#x3C (key1-init (+ +bios7-store+ +key1-table-at+) *gamecode* 2) (setq *card-mode* 1))
           (t nil)))
        (t
         (setq *k1-x* (cmd32 4) *k1-y* (cmd32 0))
         (key1-decrypt)
         (case (ldb (byte 4 28) *k1-y*)
           (1 (setq *card-kind* 2))
           ;; a 4 KiB block of the secure area, by its number in the bits 12-15 of the command
           (2 (setq *card-kind* 1 *card-addr* (logand *k1-y* #xF000)))
           (#xA (setq *card-mode* 2))
           (t nil))))                          ; 4: KEY2 on, which the console's hardware does and undoes
  nil)

(defun card-romctrl-write (v)
  "ROMCTRL written whole: bit 31 starts the command in the eight bytes; bit 29, the card's reset released, stays"
  (declare (type u32 v))
  (setq *romctrl* (logior (logand v #x7F7FFFFF) (logand *romctrl* #xA0800000)))
  (when (logbitp 31 v)
    (let* ((code (ldb (byte 3 24) v)) (bytes (case code (0 0) (7 4) (t (ash #x100 code)))) (c0 (aref *card-cmd* 0)))
      (declare (type u32 bytes))
      (setq *card-kind* 0 *card-commands* (+ *card-commands* 1))
      (cond ((/= *card-mode* 2) (card-start-command))
            ((= c0 #xB7)
             (let ((a (cmd32 1)))
               (declare (type u32 a))
               (setq *card-kind* 1 *card-addr* (if (< a #x8000) (+ #x8000 (logand a #x1FF)) a))))
            ((or (= c0 #xB8) (= c0 #x90)) (setq *card-kind* 2)))
      (setq *card-left* bytes *romctrl* (logior *romctrl* #x80000000))
      (if (= bytes 0)
          (card-done)
          (progn (setq *romctrl* (logior *romctrl* #x00800000))
                 (if (= (card-cpu) 0) (dma-trigger +dma-card+) (dma7-card))))))
  nil)

(defun card-data-read ()
  "the data port: the block's next word"
  (if (= *card-left* 0)
      #xFFFFFFFF
      (let ((v #xFFFFFFFF))
        (declare (type u32 v))
        (case *card-kind*
          (2 (setq v *chip-id*))
          (3 (setq v 0))
          (1 (let ((a *card-addr*))
               (setq v 0)
               (dotimes (i 4)
                 (setq v (logior v (ash (if (< (+ a i) *card-size*) (mem-read 8 (+ +card-base+ a i)) #xFF) (* 8 i)))))
               ;; a read goes round in its 4 KiB
               (setq *card-addr* (logior (logand a #xFFFFF000) (logand (+ a 4) #xFFF)))))
          (t nil))
        (setq *card-left* (if (> *card-left* 4) (- *card-left* 4) 0))
        (when (= *card-left* 0) (card-done))
        v)))

(defun card-reset ()
  (setq *romctrl* #x20000000 *card-left* 0 *card-addr* 0 *card-kind* 0 *card-mode* 2)
  (dotimes (i 8) (setf (aref *card-cmd* i) 0))
  nil)
