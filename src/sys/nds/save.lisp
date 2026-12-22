;;;; save.lisp - the card's save memory (bytes, file, the chip on the card's AUXSPI) and lle's firmware settings file.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2016-2026 melonDS team
;;;; Copyright 2026 the ScarletNX contributors
;;;;
;;;; The bytes are at +SAVE-STORE+ (params.lisp), FFh where nothing was
;;;; written. With --saves they are FS-ROOT/nds/<game code>.sav: read at the
;;;; boot, written at the vertical blank after a change. The HLE ARM7 reads
;;;; and writes them for the game's requests (arm7/pxi.lisp); a program that
;;;; drives the hardware reaches them through the chip below, on the CPU that
;;;; has the card slot (io.lisp, io7.lisp).
;;;;
;;;; AUXSPICNT (040001A0h): bits 0-1 the baud (4 MHz >> n), 6 the chip select
;;;; held after the byte, 7 busy, 13 the serial bus (0 the card's commands),
;;;; 14 the card's interrupt, 15 the slot on. A byte written to AUXSPIDATA
;;;; (040001A2h) goes out as the chip's answer comes in, 8 bits at 8 << n
;;;; cycles each. The chip is ported from [MELONDS] src/NDSCart.cpp and
;;;; src/NDSCart/CartRetail.cpp:
;;;;
;;;;   512 bytes          an EEPROM with one address byte: 03h, 0Bh read, 02h,
;;;;                      0Ah write (0Bh and 0Ah the upper 256)
;;;;   8, 64, 128 KiB     an EEPROM with two address bytes (128 KiB: three):
;;;;                      03h read, 02h write
;;;;   256, 512, 1024 KiB a flash with three: 03h, 0Bh read, 0Ah write, 02h
;;;;                      program (it clears bits only), DBh, D8h erase 256
;;;;                      bytes, 64 KiB
;;;;
;;;; and for all 06h, 04h write enable and disable, 05h the status, 01h its
;;;; write (EEPROMs), 9Fh the ID (FFh). melonDS programs and erases to 0; a
;;;; flash's erased byte is FFh, as here *(unverified: no chip read)*.
;;;;
;;;; A write (02h, 0Ah) that runs past its page's end goes on at the page's
;;;; start; a read goes on into the next page. The pages [NDSSAVE], by the
;;;; chip's bytes (which chip a card has is GBATEK's, and unknown for 128
;;;; KiB and most flashes): 512 16, 8 KiB 32, 64 KiB 128, 128 KiB 256,
;;;; flash 256. When nobody named the chip a write goes on: a page too small
;;;; would spoil the save.
;;;;
;;;; An EEPROM's status bits 2-3 (BP0, BP1) protect from writes: 1 the upper
;;;; quarter, 2 the upper half, 3 all [NDSSAVE]. Its status write needs the
;;;; write enable, which ends with it. A write that was not taken at a
;;;; protected address ends the write enable as any other *(unverified)*.
;;;;
;;;; A card does not say which chip it has, and xspe keeps no list of games.
;;;; The chip is, in this order:
;;;;
;;;; - what --save-size says
;;;; - what the game says: the SDK asks the ARM7's save service (11) with a
;;;;   block whose +04h is the kind (1 an EEPROM *(unverified)*, 2 a flash)
;;;;   and, in bits 8-15, the size's log2, and whose +18h is the size; both
;;;;   have to agree (SAVE-NAMED; as three cards' requests have it). The
;;;;   ARM9's words are read as they pass, whichever ARM7 answers them
;;;; - the save file's size, when it is one of these; an address past its
;;;;   end proves it wrong: 8 KiB is then 64 KiB, another keeps its file
;;;; - 8 KiB, or the next of these sizes for a file of another size: a
;;;;   guess, which writes no file and says that --save-size is wanted
;;;;
;;;; The choice is said at the chip's first command. A file that is there is
;;;; never made shorter: one longer than --save-size, or than 1 MiB, stops
;;;; the run at the boot; one longer than the game's chip (a flash card's, of
;;;; 512 KiB whatever the game) is written with its bytes past the chip kept.
;;;;
;;;; A save file that is there and cannot be read stops the run at the boot; a
;;;; game code that can be in no file's name runs, its save not kept
;;;; (src/lib/savefile.lisp).
;;;;
;;;; In lle with --saves what the firmware writes of its flash from 3FA00h to
;;;; its end (600h bytes: the Wi-Fi access points and the two copies of the
;;;; user settings) is kept in FS-ROOT/nds/firmware-<ID>.sav, where ID is the
;;;; CRC-32 of the user's firmware below that place: another console's has its
;;;; own Wi-Fi calibration and MAC address there, and so a file of its own. It
;;;; is read at the boot over the user's firmware, written at the vertical
;;;; blank and at the power off after a change. The firmware's own file is
;;;; never written.
;;;;
;;;; Not described: the status bits kept over runs (a chip keeps BP0, BP1 and
;;;; SRWD without power) and its /W pin, a write's time, the 8 MiB chips and
;;;; more (NAND).

(in-package :sys.nds)

;; the guest file system (as src/sys/n64/save.lisp declares it again)
(defhost host-fs-open ((path u32) (len u32) (flags u32)) s32 -1)
(defhost host-fs-close ((h u32)) s32 0)
(defhost host-fs-read ((h u32) (ea u32) (n u64)) s64 0)
(defhost host-fs-size ((h u32)) s64 0)
(defhost host-fs-mkdir ((path u32) (len u32)) s32 0)

(declaim (type u8 *save-dirty* *save-hold* *save-told* *save-sure* *save-wrote* *save-ask* *save-cmd* *save-status*
               *auxspidata*)
         (type u32 *save-size* *save-path* *save-pos* *save-addr* *save-chip* *save-block* *save-judged*)
         (type u64 *opt-save-size* *auxspi-until*))
(defparameter *save-size* 0)             ; the bytes the file has or gets
(defparameter *save-dirty* 0)
(defparameter *save-hold* 0)             ; 1: the chip is a guess that must not write the file
(defparameter *save-told* 0)             ; 1: --save-size, the game or a file of its size said the chip, no guess
(defparameter *save-judged* 0)           ; the chip that *SAVE-HOLD* was judged for, and its *SAVE-TOLD* in bit 0: a
                                         ; loaded state may bring another
(defparameter *save-sure* 0)             ; 1: --save-size or the game named the chip
(defparameter *save-wrote* 0)            ; 1: the chip was written to
(defparameter *save-ask* 0)              ; 1: the save service's next word is its block's address
(defparameter *save-block* 0)            ; that address, 0 none yet
(defparameter *save-path* 0)
(define-run-variables *save-path* *save-size* *save-hold* *save-judged*)   ; this run's file, and an address
(defparameter *opt-save-size* 0)         ; --save-size: the chip's bytes, 0 not given
(defparameter *auxspidata* #xFF)
(defparameter *auxspi-until* 0)          ; the cycle a byte's transfer ends at
(defparameter *save-chip* 0)             ; the chip's bytes, 0 until its first command
(defparameter *save-pos* 0)              ; the byte of the command, 0 its first
(defparameter *save-cmd* 0)
(defparameter *save-addr* 0)
(defparameter *save-status* 0)

(defun save-path ()
  "\"/nds/<game code>.sav\" in staging -> its length"
  (when (= *save-path* 0) (setq *save-path* (stage-alloc 64)))
  (put-literal *save-path* "/nds/")
  (guest-move (+ *save-path* 5) (+ +card-base+ 12) 4)
  (put-literal (+ *save-path* 9) ".sav")
  13)

(defun saves-open ()
  "--saves: the save memory from the card's file; one that does not fit stops the run"
  (when (= *save-path* 0) (setq *save-path* (stage-alloc 64)))
  (put-literal *save-path* "/nds")
  (host-fs-mkdir *save-path* 4)
  (when (save-code-p (+ +card-base+ 12) 1)
    (let* ((h (save-file-open *save-path* (save-path))) (got h) (more 0))
      (declare (type s32 h) (type s64 got more))
      (when (>= h 0)
        (setq got (save-file-read h *save-path* 13 +save-store+ +save-max+))
        ;; a byte after the most there can be
        (when (= got +save-max+) (setq more (host-fs-read h (+ *save-path* 32) 1)))
        (host-fs-close h))
      (when (>= got 0)
        (setq *save-size* (wrap 32 got))
        (say 1 "save: " (udec *save-size*) " bytes from " (text *save-path* 13))
        (when (or (> more 0) (and (/= *opt-save-size* 0) (> *save-size* *opt-save-size*)))
          (say-on 0 "save: " (text *save-path* 13) " has ")
          (when (> more 0) (say-on 0 "more than "))
          (say 0 (udec *save-size*)
               " bytes, the save memory " (udec (if (> more 0) +save-max+ (wrap 32 *opt-save-size*)))
               ": nothing is run, the file stays as it is")
          (setq *board-stop* 3)))
      (when (= got -2) (setq *board-stop* 3))))
  nil)

;;; ---- lle: the firmware's settings ----------------------------------------------------------------------------

(defconstant +fw-kept-at+ #x3FA00)       ; the flash's place the file starts at
(defconstant +fw-kept+ #x600)            ; its bytes, to the flash's end

(declaim (type u8 *fw-keep* *fw-dirty*) (type u32 *fw-path* *fw-id*))
(defparameter *fw-id* 0)                 ; the CRC-32 of --firmware's image below 3FA00h, where each console's differs
(defparameter *fw-keep* 0)               ; 1: the file is written after a change
(defparameter *fw-dirty* 0)
(defparameter *fw-path* 0)               ; in staging, the file's bytes read 64 after it
(define-run-variables *fw-keep* *fw-path*)   ; the user's --saves and what this run found of the file, an address

(defun fw-save-path ()
  "\"/nds/firmware-<*FW-ID*>.sav\" in staging -> its length"
  (put-literal *fw-path* "/nds/firmware-")
  (dotimes (i 8)
    (let ((d (logand (ash *fw-id* (- (* 4 (- 7 i)))) #xF)))
      (mem-write 8 (+ *fw-path* 14 i) (if (< d 10) (+ 48 d) (+ 55 d)))))
  (put-literal (+ *fw-path* 22) ".sav")
  26)

(defun fw-saves-open ()
  "lle's boot: with --saves the flash's kept bytes from their file; a file of another size stays as it is"
  (setq *fw-keep* 0 *fw-dirty* 0)
  (when (= *opt-saves* 1)
    (when (= *fw-path* 0) (setq *fw-path* (stage-alloc (+ 64 +fw-kept+))))
    (put-literal *fw-path* "/nds")
    (host-fs-mkdir *fw-path* 4)
    (setq *fw-keep* 1)
    (let ((h (host-fs-open *fw-path* (fw-save-path) 0)))
      (when (>= h 0)
        (let* ((size (host-fs-size h))
               (got (if (= size +fw-kept+) (host-fs-read h (+ *fw-path* 64) +fw-kept+) 0)))
          (declare (type s64 size got))
          (if (= got +fw-kept+)
              (progn (guest-move (+ +flash-store+ +fw-kept-at+) (+ *fw-path* 64) +fw-kept+)
                     (say 1 "save: the firmware's settings from " (text *fw-path* 26)))
              (progn (setq *fw-keep* 0)
                     (say 0 "save: " (text *fw-path* 26) " has " (udec (wrap 32 size)) " bytes, and is not read as the "
                          (udec +fw-kept+) " of the firmware's settings: it stays as it is, and this run keeps none"))))
        (host-fs-close h))))
  nil)

(defun fw-flush ()
  (when (and (= *fw-keep* 1) (= *fw-dirty* 1))
    (let ((len (fw-save-path)))
      (setq *fw-dirty* (save-file-flush 1 *fw-path* len (+ +flash-store+ +fw-kept-at+) +fw-kept+))))
  nil)

;;; ---- the files' writing --------------------------------------------------------------------------------------

(defun saves-flush ()
  "the files that changed, written: the card's save memory, the GBA slot's cartridge's, the firmware's settings"
  (fw-flush)
  (gba-save-flush)
  (when (and (= *opt-saves* 1) (= *save-dirty* 1) (/= *save-chip* 0) (save-code-p (+ +card-base+ 12) 0))
    (save-judge)
    (when (= *save-hold* 0)
      (setq *save-size* (max *save-size* *save-chip*))
      (let ((len (save-path)))
        (setq *save-dirty* (save-file-flush 0 *save-path* len +save-store+ *save-size*)))))
  nil)

(defun save-reset ()
  "the save memory at the boot, from its file with --saves"
  (setq *save-size* 0 *save-dirty* 0 *save-hold* 0 *save-told* 0 *save-judged* 0 *save-sure* 0 *save-wrote* 0
        *save-ask* 0 *save-block* 0
        *auxspicnt* 0 *auxspidata* #xFF *auxspi-until* 0 *save-chip* 0
        *save-pos* 0 *save-cmd* 0 *save-addr* 0 *save-status* 0)
  (dotimes (i (ash +save-max+ -3)) (mem-write 64 (+ +save-store+ (* 8 i)) #xFFFFFFFFFFFFFFFF :le))
  (when (and (= *opt-saves* 1) (/= *card-size* 0)) (saves-open))
  nil)

;;; ---- the chip --------------------------------------------------------------------------------------------

(defun save-request-seen (word)
  "a word the ARM9 sends the ARM7: the save service's request 0 gives, in its second word, the block of the others"
  (declare (type u32 word))
  (when (= (logand word #x3F) #x2B)
    (let ((data (ash word -6)))
      (cond ((= *save-ask* 1) (setq *save-ask* 0 *save-block* data))
            ((= data 0) (setq *save-ask* 1)))))
  nil)

(defun save-named ()
  "the chip's bytes as the game's request block names it, 0 when it names none of ours"
  (let ((b *save-block*))
    (declare (type u32 b))
    (if (or (/= (logand b 3) 0) (< b #x02000000) (>= b #x02800000))
        0
        (let* ((at (+ +main-base+ (logand b (- +main-size+ 1)))) (type (mem-read 32 (+ at 4) :le))
               (size (mem-read 32 (+ at #x18) :le)) (kind (logand type #xFF)) (log2 (logand (ash type -8) #xFF)))
          (declare (type u32 at type size kind log2))
          (if (and (or (and (= kind 1) (or (= log2 9) (= log2 13) (= log2 16) (= log2 17)))
                       (and (= kind 2) (>= log2 18) (<= log2 20)))
                   (= size (ash 1 log2)))
              size
              0)))))

(defun save-chip-pick ()
  "the chip, at its first command or the game's first request: its size, who says it, and whether the file is written"
  (let* ((opt (wrap 32 *opt-save-size*)) (named (save-named)) (file *save-size*)
         (n (cond ((/= opt 0) opt) ((/= named 0) named) (t file))))
    (declare (type u32 opt named file n))
    (setq *save-chip* (cond ((= n 0) #x2000) ((<= n #x200) #x200) ((<= n #x2000) #x2000) ((<= n #x10000) #x10000)
                            ((<= n #x20000) #x20000) ((<= n #x40000) #x40000) ((<= n #x80000) #x80000) (t #x100000)))
    (setq *save-sure* (if (or (/= opt 0) (/= named 0)) 1 0)
          *save-told* (if (= n *save-chip*) 1 0)
          *save-hold* (- 1 *save-told*)
          *save-judged* (logior *save-chip* *save-told*))
    (say-on 0 "save: the card's save memory is taken as " (udec *save-chip*) " bytes of ")
    (if (> *save-chip* #x20000) (say-on 0 "flash, ") (say-on 0 "EEPROM, "))
    (cond ((/= opt 0) (say 0 "as --save-size says"))
          ((and (/= named 0) (> file named))
           (say 0 "as the game says; its file has " (udec file) " and keeps those past that as they are"))
          ((/= named 0) (say 0 "as the game says"))
          ((= n 0)
           (say 0 "a guess with no file to tell: none is written; --save-size with the game's own keeps its save"))
          ((= *save-hold* 0) (say 0 "its file's size"))
          (t (say 0 "a guess from its file's " (udec n)
                  " bytes: the file is not written in this run; --save-size with the game's own keeps its save"))))
  nil)

(defun save-judge ()
  "the chip is a loaded state's and not the one this run judged: whether this run's file is written is asked again, by
   its own --save-size, the game's word and its own file. A file that this run said it leaves alone stays so. With no
   file there is none to spoil: it is made with the state's chip, unless that was a guess too"
  (let ((said (logior *save-chip* *save-told*)))
    (declare (type u32 said))
    (when (/= *save-judged* said)
      (setq *save-judged* said)
      (let* ((opt (wrap 32 *opt-save-size*)) (named (save-named))
             (n (cond ((/= opt 0) opt) ((/= named 0) named) (t *save-size*))))
        (declare (type u32 opt named n))
        (cond ((= n 0)
               (setq *save-hold* (- 1 *save-told*))
               (say-on 0 "save: the state's save memory has " (udec *save-chip*) " bytes and there is no file: ")
               (if (= *save-told* 1)
                   (say 0 "the game's next save makes one of that size")
                   (say 0 "a guess, none is written; --save-size with the game's own keeps its save")))
              ((and (= *save-hold* 0) (/= n *save-chip*))
               (setq *save-hold* 1)
               (say-on 0 "save: the state's save memory has " (udec *save-chip*) " bytes, ")
               (cond ((/= opt 0) (say-on 0 "--save-size says " (udec opt)))
                     ((/= named 0) (say-on 0 "the game says " (udec named)))
                     (t (say-on 0 "this run's file " (udec n))))
               (say 0 ": the file is not written in this run; --save-size with the game's own keeps its save"))))))
  nil)

(defun save-past-end (a)
  "an address past the end of a chip that nobody named: its size was wrong"
  (declare (type u32 a))
  (when (and (= *save-sure* 0) (>= a *save-chip*))
    (save-judge)
    (if (and (= *save-chip* #x2000) (< a #x10000))
        (progn (setq *save-chip* #x10000)
               (say 0 "save: the game asks for address " (hex a 1) "h: the save memory is taken as 65536 bytes"))
        (progn
          (setq *save-told* 0)
          (when (= *save-hold* 0)
            (setq *save-hold* 1)
            (say 0 "save: the game asks for address " (hex a 1) "h, past the end of " (udec *save-chip*)
                 " bytes: the file is not written any more; --save-size with the game's own keeps its save"))))
    (setq *save-judged* (logior *save-chip* *save-told*)))
  nil)

(defmacro save-at (a) `(+ +save-store+ (logand ,a (- *save-chip* 1))))

(defun save-page ()
  "the bytes of the chip's page, which a write does not leave; the whole chip when nobody named it"
  (let ((n *save-chip*))
    (declare (type u32 n))
    (cond ((= *save-sure* 0) n) ((= n #x200) 16) ((= n #x2000) 32) ((= n #x10000) 128) (t 256))))

(defun save-protected (a)
  "1: an EEPROM's address A is under its block protect bits (none, the upper quarter, the upper half, all)"
  (declare (type u32 a))
  (let ((bp (logand (ash *save-status* -2) 3)) (n *save-chip*))
    (declare (type u8 bp) (type u32 n))
    (if (and (<= n #x20000) (/= bp 0) (>= (logand a (- n 1)) (- n (ash (ash n -3) bp)))) 1 0)))

(defun save-put (a v)
  "the chip's byte at A, when writes are enabled and A is not protected"
  (declare (type u32 a) (type u8 v))
  (when (and (logbitp 1 *save-status*) (= (save-protected a) 1) (once 60))
    (say 0 "save: a write at " (hex a 1) "h is refused: the save memory's protect bits (status " (hex *save-status* 2)
         "h) cover it"))
  (when (and (logbitp 1 *save-status*) (= (save-protected a) 0))
    (mem-write 8 (save-at a) v)
    (setq *save-wrote* 1)
    (save-judge)
    (when (= *save-hold* 0) (setq *save-dirty* 1 *save-size* (max *save-size* *save-chip*))))
  nil)

(defun save-erase (from bytes)
  (declare (type u32 from bytes))
  (let ((a (logand from (lognot (- bytes 1)))))
    (declare (type u32 a))
    (dotimes (i bytes) (save-put (+ a i) #xFF)))
  nil)

(defun save-byte (v)
  "the byte V of a command after its first -> the chip's answer"
  (declare (type u8 v))
  (let* ((c *save-cmd*) (flash (> *save-chip* #x20000)) (tiny (= *save-chip* #x200)) (pos *save-pos*)
         (abytes (cond (tiny 1) ((> *save-chip* #x10000) 3) (t 2)))
         (read (or (= c #x03) (and (= c #x0B) (or flash tiny))))
         (write (or (= c #x02) (and (= c #x0A) (or flash tiny))))
         (erase (and flash (or (= c #xDB) (= c #xD8)))))
    (declare (type u8 c abytes) (type u32 pos))
    (cond ((= c #x05) (if tiny (logior *save-status* #xF0) *save-status*))
          ((and (= c #x01) (not flash))
           (when (and (= pos 1) (logbitp 1 *save-status*))
             (setq *save-status* (logior (logand *save-status* 3) (logand v #x0C))))
           0)
          ((not (or read write erase)) #xFF)
          ((<= pos abytes)
           (setq *save-addr* (logior (wrap 32 (ash *save-addr* 8)) v))
           (when (= pos abytes)
             (when (and tiny (>= c #x0A)) (setq *save-addr* (+ *save-addr* #x100)))
             (save-past-end *save-addr*)
             (when erase (save-erase *save-addr* (if (= c #xDB) #x100 #x10000))))
           0)
          (erase 0)
          ;; a flash's fast read: a byte before the first
          ((and flash (= c #x0B) (= pos 4)) 0)
          (read (let ((a *save-addr*))
                  (declare (type u32 a))
                  (setq *save-addr* (wrap 32 (+ a 1)))
                  (mem-read 8 (save-at a))))
          ;; a write: the next address is in the same page
          (t (let ((a *save-addr*) (in (- (save-page) 1)))
               (declare (type u32 a in))
               (setq *save-addr* (logior (logand a (lognot in)) (logand (+ a 1) in)))
               (save-put a (if (and flash (= c #x02)) (logand v (mem-read 8 (save-at a))) v))
               0)))))

(defun save-release ()
  "the chip select goes up: a write that was under way ends, and with it the write enable"
  (when (or (and (> *save-pos* 0)
                 (or (= *save-cmd* #x02) (= *save-cmd* #x0A) (= *save-cmd* #xDB) (= *save-cmd* #xD8)))
            ;; an EEPROM's status write, once its byte is in
            (and (= *save-cmd* #x01) (> *save-pos* 1) (<= *save-chip* #x20000)))
    (setq *save-status* (logand *save-status* #xFD)))
  (setq *save-pos* 0 *save-cmd* 0)
  nil)

(defun save-exchange (v)
  "a byte to the chip -> the byte it answers"
  (declare (type u8 v))
  ;; a guess is made again when the game has named its chip since, unless it was written to
  (when (and (= *save-pos* 0)
             (or (= *save-chip* 0) (and (= *save-sure* 0) (= *save-wrote* 0) (/= (save-named) 0))))
    (save-chip-pick))
  (cond ((/= *save-pos* 0)
         (let ((r (save-byte v))) (declare (type u8 r)) (setq *save-pos* (+ *save-pos* 1)) r))
        ((= v #x04) (setq *save-status* (logand *save-status* #xFD)) 0)
        ((= v #x06) (setq *save-status* (logior *save-status* 2)) 0)
        (t (setq *save-cmd* v *save-addr* 0 *save-pos* 1) #xFF)))

;;; ---- its bus ---------------------------------------------------------------------------------------------

(defmacro slot-clock () "the cycle of the CPU that runs" '(if (= *running-cpu* 1) *arm7-cycles* *cycles*))

(defun auxspicnt-read () (logior *auxspicnt* (if (< (slot-clock) *auxspi-until*) #x80 0)))

(defun auxspicnt-write (v)
  (declare (type u16 v))
  ;; bit 13 cleared: the chip select goes up
  (when (and (logbitp 13 *auxspicnt*) (not (logbitp 13 v))) (save-release))
  (setq *auxspicnt* (logand v #xE043))
  nil)

(defun auxspidata-read ()
  (if (and (logbitp 15 *auxspicnt*) (logbitp 13 *auxspicnt*) (>= (slot-clock) *auxspi-until*)) *auxspidata* 0))

(defun auxspidata-write (v)
  (declare (type u8 v))
  (when (and (logbitp 15 *auxspicnt*) (logbitp 13 *auxspicnt*) (>= (slot-clock) *auxspi-until*))
    (setq *auxspidata* (if (= *card-size* 0) 0 (save-exchange v)))
    (unless (logbitp 6 *auxspicnt*) (save-release))
    (setq *auxspi-until* (+ (slot-clock) (ash 64 (ldb (byte 2 0) *auxspicnt*)))))
  nil)
