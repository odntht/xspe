;;;; cart.lisp - the Mega Drive's cartridge: the ROM image read in, its header, its battery RAM.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [GENSOFT] "ROM header" and [PLUTIEDEV] "ROM header": the 68000's vectors
;;;; fill $000-$0FF; the header is $100-$1FF:
;;;;
;;;;   $100  the system's name, "SEGA MEGA DRIVE " or "SEGA GENESIS    "
;;;;   $120  the domestic name (48 bytes); $150 the overseas name (48 bytes)
;;;;   $180  the kind and the product code ("GM XXXXXXXX-XX")
;;;;   $18E  the checksum (not checked: the console does not check it)
;;;;   $1A0  the ROM's first and last addresses
;;;;   $1B0  "RA", the RAM's kind ($F8: odd bytes, battery; $B8 odd, none;
;;;;         $E0 / $F0 even bytes; $A0 / $E0 words), $20; $1B4 and $1B8 its
;;;;         first and last addresses
;;;;   $1F0  the regions: the old letters J, U and E, or a hexadecimal digit
;;;;         (bit 0 Japan, bit 2 the Americas, bit 3 Europe)
;;;;
;;;; *(unverified: the RAM kinds and the region digit are read from memory.)*
;;;; An image is the ROM as the 68000 sees it, big-endian (a ".md" or ".bin"
;;;; dump); the interleaved ".smd" form (a 512-byte header, 16 KiB blocks of
;;;; split bytes) is not described: such an image has no "SEGA" at $100,
;;;; which the load says, and the run goes on with the bytes as they are.
;;;;
;;;; With --saves the battery RAM is kept in the file md/NAME.sav of the platform's
;;;; file system root, NAME the image's file name (lib's DEFINE-CARTRIDGE-SAVE, as
;;;; the Game Boy's).

(in-package :sys.md)

(defconstant +rom-max+ #x400000)

(declaim (type u32 *rom-size* *sram-start* *sram-end* *sram-size* *cart-name* *cart-name-len* *save-buf*)
         (type u8 *sram-kind* *sram-on* *sram-wp* *saves* *cart-dirty*))
(defparameter *rom-size* 0)             ; the image's bytes
(defparameter *sram-start* 0)           ; the battery RAM's first and last 68000 addresses (0 0: none)
(defparameter *sram-end* 0)
(defparameter *sram-size* 0)            ; its bytes in guest memory at +SRAM+
(defparameter *sram-kind* 0)            ; 0 none, 1 odd bytes, 2 even bytes, 3 words
(defparameter *sram-on* 0)              ; 1: mapped over the ROM (A130F1's bit 0, on at power for a ROM of 2 MiB or less)
(defparameter *sram-wp* 0)              ; 1: written protected (A130F1's bit 1)
(defparameter *cart-name* 0)            ; staging: the image's file name (the saves')
(defparameter *cart-name-len* 0)
(defparameter *saves* 0)                ; --saves
(defparameter *cart-dirty* 0)           ; 1: SRAM written since the last save
(defparameter *save-buf* 0)             ; staging: the save's path

(defun rom8 (a)
  "the ROM's byte at A, $FF past its end"
  (declare (type u32 a))
  (if (< a *rom-size*) (mem-read 8 (+ +rom+ a)) #xFF))

(defun rom32 (a)
  (declare (type u32 a))
  (logior (ash (rom8 a) 24) (ash (rom8 (+ a 1)) 16) (ash (rom8 (+ a 2)) 8) (rom8 (+ a 3))))

(defun header-regions ()
  "the header's regions as bits: 1 Japan, 4 the Americas, 8 Europe (0: none said)"
  (let ((r 0))
    (declare (type u8 r))
    (dotimes (i 3)
      (let ((c (rom8 (+ #x1F0 i))))
        (declare (type u8 c))
        (cond ((= c #x4A) (setq r (logior r 1)))                     ; J
              ((= c #x55) (setq r (logior r 4)))                     ; U
              ((= c #x45) (setq r (logior r 8)))                     ; E
              ((and (= i 0) (>= c #x30) (<= c #x39)) (setq r (- c #x30)))   ; a digit
              ((and (= i 0) (>= c #x41) (<= c #x46)) (setq r (- c #x37)))   ; A-F (E is Europe above)
              (t nil))))
    r))

(defun sram-parse-at (base)
  "parse the battery RAM header at ROM offset BASE (0 for a normal cart, 200000h for a lock-on cart)"
  (declare (type u32 base))
  (when (and (< (+ base #x1BC) *rom-size*)
             (= (rom8 (+ base #x1B0)) #x52) (= (rom8 (+ base #x1B1)) #x41)) ; "RA"
    (let* ((kind (rom8 (+ base #x1B2)))
           (start (logand (rom32 (+ base #x1B4)) #xFFFFFF))
           (end (logand (rom32 (+ base #x1B8)) #xFFFFFF))
           (lanes (ash (logand kind #x18) -3)))
      (declare (type u8 kind lanes) (type u32 start end))
      (when (and (>= end start) (< (- end start) #x20000))
        (setq *sram-start* (logand start #xFFFFFE) *sram-end* (logior end 1)
              ;; bits 4-3: 3 odd bytes, 2 even bytes, else words
              *sram-kind* (case lanes (3 1) (2 2) (t 3))
              *sram-size* (min #x10000 (if (= *sram-kind* 3) (+ (- end start) 1) (+ (ash (- end start) -1) 1)))
              *sram-on* (if (<= *rom-size* #x200000) 1 0))
        (dotimes (k *sram-size*) (mem-write 8 (+ +sram+ k) #xFF)))))
  nil)

(defun sram-parse ()
  "the header's battery RAM (or a lock-on cartridge's at 200000h): its kind and its range"
  (setq *sram-start* 0 *sram-end* 0 *sram-size* 0 *sram-kind* 0 *sram-on* 0 *sram-wp* 0)
  (sram-parse-at 0)
  (when (and (= *sram-kind* 0) (> *rom-size* #x200000))
    (sram-parse-at #x200000))
  nil)

(defun cart-load (i)
  "the image named by command-line argument I -> 0, or an error (said)"
  (declare (type u32 i))
  (arg-file-load (size i +rom+ 512 +rom-max+ :name name :len len) "cart" "the cartridge image"
    (let ((base (path-name-start name len)))
      (declare (type u32 base))
      (setq *rom-size* size *cart-name* base *cart-name-len* (- len (- base name)) *cart-dirty* 0))
    (sram-parse)
    0))

(define-cartridge-save save-file-load save-file-store "md" *cart-name* *cart-name-len* *save-buf* +sram+)

(defun cart-save-load ()
  "load battery RAM from FS-ROOT/md/NAME.sav when --saves is given -> 0, or FMT-E-IO for one that is there and cannot
   be read (said)"
  (cond ((= *saves* 0) nil)
        ((= *sram-kind* 0)
         (say 0 "cart: --saves given, but the cartridge has no battery RAM: nothing of this image is saved"))
        (t
         (let ((n (save-file-load *sram-size*)))
           (declare (type s64 n))
           (cond ((= n -2) (return-from cart-save-load fmt-e-io))
                 ((< n 0)
                  (say 1 "cart: no save yet (md/" (text *cart-name* *cart-name-len*) ".sav): SRAM starts at $FF"))
                 ((< n *sram-size*)
                  (say 0 "cart: the save has " (dec n) " bytes of SRAM's " (udec *sram-size*) ": the rest stays $FF"))
                 (t (say 1 "cart: loaded " (dec n) " bytes of battery RAM"))))))
  (setq *cart-dirty* 0)
  0)

(defun cart-save ()
  "write battery RAM when --saves is set and SRAM changed"
  (when (and (= *saves* 1) (/= *sram-kind* 0) (= *cart-dirty* 1))
    (setq *cart-dirty* (save-file-store *sram-size*)))
  nil)

(defun sega-at-100-p ()
  "the header starts with \"SEGA\""
  (and (= (rom8 #x100) #x53) (= (rom8 #x101) #x45) (= (rom8 #x102) #x47) (= (rom8 #x103) #x41)))

(defun cart-say ()
  "the image's header on the log"
  (say-on 1 "cart: " (udec (ash *rom-size* -10)) " KiB, \"")
  (when (>= *fmt-verbose* 1)
    (host-write-bytes (+ +rom+ #x180) 14))
  (say-on 1 "\", regions " (hex (header-regions) 1) ", SP " (hex (rom32 0) 6) ", PC " (hex (rom32 4) 6))
  (if (= *sram-kind* 0)
      (say 1 ", no battery RAM")
      (say 1 ", battery RAM " (hex *sram-start* 6) "-" (hex *sram-end* 6) " (" (udec *sram-size*) " bytes)"))
  (unless (sega-at-100-p)
    (say 0 "cart: the header has no \"SEGA\" at $100: an interleaved .smd image is not described; the bytes run as they are"))
  nil)
