;;;; io7.lisp - the ARM7's registers at 04000000h, for an ARM7 that runs its program.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2016-2026 melonDS team
;;;;
;;;; The ARM7's own registers where it has them, the board's shared devices
;;;; where they are one (GBATEK "DS I/O Map" *(unverified)*, [MELONDS]
;;;; src/NDS.cpp's ARM7IORead and ARM7IOWrite):
;;;;
;;;;   004h DISPSTAT   its own (lcd.lisp), 006h VCOUNT the line
;;;;   0B0h-0DFh       DMA 4-7, its four channels (dma7.lisp)
;;;;   100h-10Eh       its four timers (src/sys/gbads/timers.lisp: the
;;;;                   running CPU's, the board's second)
;;;;   130h KEYINPUT   the keys (io.lisp's), 132h KEYCNT its own, 134h RCNT
;;;;                   kept (it lets the RTC's interrupt through), 136h EXTKEYIN X, Y, the pen, the hinge (io.lisp's)
;;;;   138h RTC        the RTC chip's serial port (rtc.lisp)
;;;;   180h-188h       the IPC port's ARM7 side (ipc.lisp), 04100000h its
;;;;                   receive FIFO
;;;;   1A0h-1AFh, 04100010h  the card slot (card.lisp), while EXMEMCNT
;;;;                   gives it to the ARM7: bit 11
;;;;   1C0h SPICNT, 1C2h SPIDATA  the SPI bus (spi.lisp)
;;;;   204h EXMEMSTAT  EXMEMCNT: its low 7 bits the ARM7's own, the
;;;;                   others as the ARM9 set them
;;;;   208h IME, 210h IE, 214h IF  its own (the board's second CPU's: the
;;;;                   running CPU's *IME*, *IE*, *IF*)
;;;;   240h VRAMSTAT  which of the VRAM banks C and D it has (vram.lisp)
;;;;   241h WRAMSTAT   WRAMCNT, as the ARM9 set it
;;;;   300h POSTFLG, 301h HALTCNT (2 halts it, 3 is sleep), 304h POWCNT2,
;;;;                   308h BIOSPROT
;;;;   400h-51Fh       the sound (spu.lisp)
;;;;   04FFFA1Ch       no$gba's debug port, the ARM7's own line (io.lisp)
;;;;
;;;; The high halves of IME, IPCFIFOCNT and POWCNT2 read 0 and keep nothing
;;;; (a word's access reaches them). Every other register reads 0 and keeps
;;;; nothing: counted, its offset said
;;;; the first time (*IO7-UNKNOWN*), and each one at --log 2. So do the
;;;; Wi-Fi's (04800000h on) and HALTCNT's GBA mode.
;;;;
;;;; Sleep stops the whole board (arm7cpu.lisp). What wakes it is an interrupt
;;;; raised that the ARM7's IE has. Asleep, two are raised: the keypad's, by
;;;; the ARM7's KEYCNT (KEYPAD7-IRQ-CHECK), and the RTC's. [MELONDS] also
;;;; raises one when the lid opens (the ARM7's interrupt 22): xspe has no
;;;; input for the lid, which stays open (EXTKEYIN bit 7 is 0), so that one
;;;; is never raised.

(in-package :sys.nds)

(declaim (type u16 *keycnt7* *powcnt2* *biosprot*) (type u8 *postflg7*) (type u64 *io7-unknown*))
(defparameter *keycnt7* 0)
(defparameter *powcnt2* 0)
(defparameter *biosprot* 0)
(defparameter *postflg7* 1)
(defparameter *io7-unknown* 0)

(defun io7-reset ()
  (setq *keycnt7* 0 *rcnt7* #x8000 *powcnt2* 0 *biosprot* 0 *postflg7* 1 *io7-unknown* 0)
  (dma7-reset)
  (spi-reset)
  (rtc-reset)
  nil)

(defun io7-unknown (what a)
  "a register this file does not describe, read or written"
  (declare (type u32 a))
  (setq *io7-unknown* (+ *io7-unknown* 1))
  (when (once 4)
    (say 0 "nds: the ARM7 reaches registers not described (the first at " (hex a 8) "): they read 0, keep nothing"))
  (when (>= *fmt-verbose* 2)
    (if (= what 0) (say 2 "arm7 io: read " (hex a 8)) (say 2 "arm7 io: write " (hex a 8))))
  nil)

(defun io7-wifi (what a)
  "the Wi-Fi's registers and RAM (04800000h on), read or written: not described"
  (declare (type u32 a))
  (setq *io7-unknown* (+ *io7-unknown* 1))
  (when (once 13) (say 0 "nds: the ARM7 reaches the Wi-Fi (the first at " (hex a 8) "), not described: it reads 0, keeps nothing"))
  (when (>= *fmt-verbose* 2)
    (if (= what 0) (say 2 "arm7 wifi: read " (hex a 8)) (say 2 "arm7 wifi: write " (hex a 8))))
  nil)

(defmacro irq7-ie () "the ARM7's IE, whichever CPU runs" '(if (= *running-cpu* 1) *ie* (aref *irq-bank* 4)))

(defun haltcnt-write (mode)
  "HALTCNT's bits 6-7: 2 halts the ARM7 until IE AND IF; 3 is sleep (arm7cpu.lisp); 1 (the GBA mode) is not
   described"
  (declare (type u32 mode))
  (cond ((= mode 2) (setq *arm7-halted* 1))
        ((= mode 3)
         (setq *board-asleep* 1 *arm7-cycles* *cycles*)
         ;; asleep only the keypad's and the RTC's interrupts come (board-irq-raise-cpu)
         (when (and (= (logand (irq7-ie) (logior (ash 1 +irq-keypad+) (ash 1 +irq-rtc+))) 0) (once 61))
           (say 0 "nds: the ARM7 sleeps with neither the keypad nor the RTC in its IE (" (hex (irq7-ie) 8)
                "): nothing here wakes it")))
        ((/= mode 0)
         (setq *io7-unknown* (+ *io7-unknown* 1))
         (when (once 14)
           (say 0 "nds: the ARM7 writes HALTCNT's mode " (udec mode)
                " (the GBA mode), not described: it runs on"))))
  nil)

(defun read7-16 (off)
  "the ARM7's halfword register at OFF (even)"
  (declare (type u32 off))
  (cond ((= off #x004) (dispstat7-read))
        ((= off #x006) *vcount*)
        ((and (>= off #xB0) (< off #xE0)) (dma7-read (- off #xB0)))
        ((and (>= off #x100) (< off #x110)) (timer-read off))
        ((= off #x130) *keyinput*)
        ((= off #x132) *keycnt7*)
        ((= off #x134) *rcnt7*)
        ((= off #x136) *extkeyin*)
        ((= off #x138) (rtc-read))
        ((= off #x180) (ipc2-sync-read 1))
        ((= off #x184) (ipc2-cnt-read 1))
        ((= off #x1C0) (spicnt-read))
        ((= off #x1C2) (spidata-read))
        ((or (= off #x186) (= off #x20A) (= off #x306) (key2-seed-p off)) 0)
        ((card-reg-p off) (if (logbitp 11 *exmemcnt*) (read16 off) 0))
        ((= off #x204) (logior (logand *exmemcnt* #xFF80) *exmemcnt7*))
        ((= off #x208) *ime*)
        ((= off #x210) (logand *ie* #xFFFF))
        ((= off #x212) (ash *ie* -16))
        ((= off #x214) (logand *if* #xFFFF))
        ((= off #x216) (ash *if* -16))
        ((= off #x240) (logior (ash *wramcnt* 8) (vramstat)))
        ((= off #x300) *postflg7*)
        ((= off #x304) *powcnt2*)
        ((= off #x308) *biosprot*)
        (t (io7-unknown 0 (+ #x04000000 off)) 0)))

(defun keypad7-irq-check (before)
  "the ARM7's keypad interrupt, as [MELONDS]'s CheckKeyIRQ: raised as KEYCNT's condition comes to hold, KEYINPUT
   BEFORE and now"
  (declare (type u16 before))
  (when (logbitp 14 *keycnt7*)
    (let* ((want (logand *keycnt7* #x3FF)) (was (logand before want)) (is (logand *keyinput* want)))
      (when (if (logbitp 15 *keycnt7*)
                (and (/= was 0) (= is 0))                ; all of them held (a 0 bit)
                (and (= was want) (/= is want)))         ; any of them
        (board-irq-raise-cpu 1 +irq-keypad+))))
  nil)

;; OLD with the bits MASK of V written (V and MASK the caller's)
(defmacro merged (old) `(logior (logand ,old (lognot mask)) (logand v mask)))

(defun write7-16 (off v mask)
  "the ARM7's halfword register at OFF (even): the bits MASK of V"
  (declare (type u32 off) (type u16 v mask))
  (progn
    (cond ((= off #x004) (dispstat7-write v mask))
          ((= off #x006) nil)
          ((and (>= off #xB0) (< off #xE0)) (dma7-write (- off #xB0) v mask))
          ((and (>= off #x100) (< off #x110)) (timer-write off (merged (timer-written off))))
          ((= off #x130) nil)
          ((= off #x132) (setq *keycnt7* (merged *keycnt7*)))
          ((= off #x134) (setq *rcnt7* (merged *rcnt7*)))
          ((= off #x136) nil)
          ;; a byte written to 139h alone does nothing, as [MELONDS]'s ARM7IOWrite8 has it
          ((= off #x138) (unless (= mask #xFF00) (rtc-write v (if (= mask #xFFFF) 0 1))))
          ((= off #x180) (ipc2-sync-write 1 (merged (ipc2-sync-read 1))))
          ;; the error bit kept is no 1 written: a write to the other byte leaves it
          ((= off #x184) (ipc2-cnt-write 1 (logior (logand (aref *ipc2-cnt* 1) #xBFFF (lognot mask)) (logand v mask))))
          ((= off #x1C0) (spicnt-write (merged (logand *spicnt* #xCF03))))
          ((= off #x1C2) (when (/= (logand mask #xFF) 0) (spidata-write (logand v #xFF))))
          ((or (= off #x186) (= off #x20A) (= off #x306) (key2-seed-p off)) nil)
          ((card-reg-p off) (when (logbitp 11 *exmemcnt*) (write16 off v mask)))
          ((= off #x204) (setq *exmemcnt7* (logand (merged *exmemcnt7*) #x7F)))   ; the rest the ARM9's to write
          ((= off #x208) (setq *ime* (logand (merged *ime*) 1)))
          ((= off #x210) (setq *ie* (logior (logand *ie* #xFFFF0000) (merged (logand *ie* #xFFFF)))))
          ((= off #x212) (setq *ie* (logior (logand *ie* #xFFFF) (ash (merged (ash *ie* -16)) 16))))
          ((= off #x214) (setq *if* (logand *if* (lognot (logand v mask)))))
          ((= off #x216) (setq *if* (logand *if* (lognot (ash (logand v mask) 16)))))
          ((= off #x300)
           (when (/= (logand mask #xFF) 0) (setq *postflg7* (logior *postflg7* (logand v 1))))
           ;; HALTCNT, the high byte
           (when (/= (logand mask #xFF00) 0) (haltcnt-write (ldb (byte 2 14) v))))
          ((= off #x304) (setq *powcnt2* (logand (merged *powcnt2*) 3)))
          ((= off #x308) (when (= *biosprot* 0) (setq *biosprot* (merged *biosprot*))))
          (t (io7-unknown 1 (+ #x04000000 off)))))
  nil)

(defun io7-read (width a)
  "WIDTH bits of the ARM7's register at A (04xxxxxxh)"
  (declare (type u8 width) (type u32 a))
  (let ((off (logand a #xFFFFFF)))
    (cond ((= off #x100000) (ipc2-recv 1))
          ((= off #x100010) (if (logbitp 11 *exmemcnt*) (card-data-read) 0))
          ((>= off #x800000) (io7-wifi 0 a) 0)
          ((and (>= off #x400) (< off #x520)) (spu-read width a))
          ((>= off #x2000) (io7-unknown 0 a) 0)
          ((= width 32) (logior (read7-16 (logand off #xFFFFFC)) (ash (read7-16 (+ (logand off #xFFFFFC) 2)) 16)))
          ((= width 16) (read7-16 (logand off #xFFFFFE)))
          (t (logand (ash (read7-16 (logand off #xFFFFFE)) (- (* 8 (logand off 1)))) #xFF)))))

(defun io7-write (width a v)
  "WIDTH bits of V to the ARM7's register at A"
  (declare (type u8 width) (type u32 a v))
  (let ((off (logand a #xFFFFFF)))
    (cond ((= off #xFFFA1C) (debug-char 1 (logand v #xFF)))
          ((>= off #x800000) (io7-wifi 1 a))
          ((and (>= off #x400) (< off #x520)) (spu-write width a v))
          ((>= off #x2000) (io7-unknown 1 a))
          ((= width 32)
           (cond ((= off #x188) (ipc2-send 1 v))
                 ((= off #x1A4) (when (logbitp 11 *exmemcnt*) (card-romctrl-write v)))
                 (t (write7-16 off (ldb (byte 16 0) v) #xFFFF)
                    (write7-16 (+ off 2) (ldb (byte 16 16) v) #xFFFF))))
          ((= width 16) (write7-16 off (ldb (byte 16 0) v) #xFFFF))
          (t (let ((sh (* 8 (logand off 1))))
               (write7-16 (logand off #xFFFFFE) (ash (logand v #xFF) sh) (ash #xFF sh))))))
  nil)
