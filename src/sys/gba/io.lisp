;;;; io.lisp - the registers at 04000000h: the keypad, the interrupts, the wait states, POSTFLG and HALTCNT, what each read gives.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; GBATEK's "GBA I/O Map" *(unverified)*. A register is a halfword here: a
;;;; byte's write merges into its halfword and a word's is two halfwords. The
;;;; window decodes 04000000h-040003FEh and the internal memory control at
;;;; 04000800h, both again every 64 KiB; nothing else answers there: a read
;;;; gives the open bus, a write is lost ([SCARLETNX-AGB] board.c, from mGBA).
;;;;
;;;; What a read gives ([SCARLETNX-AGB] board.c, from mGBA's test suite's
;;;; io-read on the console): the registers that read back, with their unused
;;;; bits 0 (IO-READ-MASK); the unused halfwords between them that read 0
;;;; (the sound's, DMAxCNT_L, a few past the serial port and the interrupts);
;;;; the open bus for every other one, the write-only ones (scrolls, the
;;;; affine parameters, the windows' edges, MOSAIC, BLDY, the FIFOs, the DMA
;;;; addresses) and the unused ones.
;;;;
;;;; The display's registers are gpu.lisp's (the 2D engine's), but DISPSTAT
;;;; and VCOUNT, lcd.lisp's; the sound's apu.lisp's (the FIFOs take each
;;;; access whole, a word, a halfword or a byte); the DMA channels'
;;;; dma.lisp's, the timers' timers.lisp's. The serial port's are kept here as
;;;; written until it is described. Each access first runs the board's
;;;; events due by now (RUN-EVENTS), so a timer's count, a DMA's end or an
;;;; interrupt lands within the instruction where the console has it.
;;;;
;;;; KEYINPUT (130h): 0 A, 1 B, 2 Select, 3 Start, 4 Right, 5 Left, 6 Up, 7
;;;; Down, 8 R, 9 L, a bit 0 while its key is held. KEYCNT (132h): the keys of
;;;; the keypad's interrupt, bit 14 on, bit 15 all of them held (AND), else any
;;;; (OR). WAITCNT (204h): bus.lisp's wait states; bit 15, the cartridge's
;;;; type, reads 0 (a GBA cartridge). POSTFLG (300h): bit 0, 1 after the
;;;; BIOS's boot. HALTCNT (301h, written): bit 7 0 halts the CPU until an
;;;; interrupt IE and IF share, 1 stops it until the keypad's, the serial
;;;; port's or the cartridge's (the display and the sound off: not described,
;;;; it halts as Halt does).

(in-package :sys.gba)

(defmacro io-reg (byte) `(aref *io* (ash ,byte -1)))

(declaim (type u16 *keyinput* *memcnt-lo* *memcnt-hi*))
(defparameter *keyinput* #x3FF)
(defparameter *memcnt-lo* #x0020)        ; 04000800h as the BIOS leaves it: 256 KiB of EWRAM, 2 wait states
(defparameter *memcnt-hi* #x0D00)

;;; ---- what a read gives -----------------------------------------------------------------------------

(defun io-kind (byte)
  "the register at BYTE (0-3FEh, even): 2 it reads back, 1 it reads 0, 0 it reads the open bus"
  (declare (type u32 byte))
  (cond ((or (<= byte #x00E) (and (>= byte #x048) (<= byte #x04A)) (= byte #x050) (= byte #x052)
             (and (>= byte #x060) (<= byte #x064)) (= byte #x068) (= byte #x06C) (and (>= byte #x070) (<= byte #x074))
             (= byte #x078) (= byte #x07C) (and (>= byte #x080) (<= byte #x084)) (= byte #x088)
             (and (>= byte #x090) (<= byte #x09E)) (= byte #x0BA) (= byte #x0C6) (= byte #x0D2) (= byte #x0DE)
             (and (>= byte #x100) (<= byte #x10E)) (and (>= byte #x120) (<= byte #x12A))
             (and (>= byte #x130) (<= byte #x134)) (= byte #x140) (and (>= byte #x150) (<= byte #x158))
             (and (>= byte #x200) (<= byte #x204)) (= byte #x208) (= byte #x300))
         2)
        (t (case byte
             ((#x066 #x06A #x06E #x076 #x07A #x07E #x086 #x08A #x0B8 #x0C4 #x0D0 #x0DC #x136 #x142 #x15A #x206 #x20A
               #x302)
              1)
             (t 0)))))

(defun io-read-mask (byte)
  "the bits of the register at BYTE a read gives back, the rest reading 0: BG0CNT's and BG1CNT's wrap bit, the
   windows' and the blend's unused bits, the sound's write-only lengths and resets, the DMA controls' unused
   bits and DMA0-2's cartridge request"
  (declare (type u32 byte))
  (case byte
    ((#x008 #x00A) #xDFFF)
    ((#x048 #x04A) #x3F3F)
    (#x050 #x3FFF)
    (#x052 #x1F1F)
    ((#x062 #x068) #xFFC0)
    (#x072 #xE000)
    (#x078 #xFF00)
    (#x082 #x770F)
    ((#x0BA #x0C6 #x0D2) #xF7E0)
    (#x0DE #xFFE0)
    (t #xFFFF)))

(defun io-value (byte)
  "the register at BYTE as the board holds it"
  (declare (type u32 byte))
  (cond ((= byte #x004) *dispstat*)
        ((= byte #x006) *vcount*)
        ((< byte #x060) (gba-gpu-io-read byte))
        ((< byte #x0A0) (apu-read byte))
        ((and (>= byte #x0B0) (< byte #x0E0)) (dma-read byte))
        ((and (>= byte #x100) (< byte #x110)) (timer-read byte))
        ((= byte #x130) *keyinput*)
        ((= byte #x200) *ie*)
        ((= byte #x202) *if*)
        ((= byte #x204) (logand (io-reg #x204) #x7FFF))
        ((= byte #x208) *ime*)
        ((= byte #x300) (logand (io-reg #x300) 1))
        (t (io-reg byte))))

(defun io-written (byte)
  "the register at BYTE as last written, which a byte's write merges into: a device's own copy where a read
   gives another value"
  (declare (type u32 byte))
  (cond ((and (< byte #x060) (/= byte #x004) (/= byte #x006)) (gba-gpu-written byte))
        ((and (>= byte #x0B0) (< byte #x0E0)) (dma-written byte))
        ((and (>= byte #x100) (< byte #x110)) (timer-written byte))
        (t (io-value byte))))

(defun io-read16 (a)
  "the halfword register at A (even), the board brought to now first"
  (declare (type u32 a))
  (run-events)
  (let ((byte (logand a #xFFFFFF)))
    (declare (type u32 byte))
    (cond ((= (logand a #xFFFC) #x800) (if (= (bit-at a 1) 0) *memcnt-lo* *memcnt-hi*))
          ((>= byte #x400) (open-bus 16 a))
          (t (case (io-kind byte)
               (2 (logand (io-value byte) (io-read-mask byte)))
               (1 0)
               (t (open-bus 16 a)))))))

(defun io-read (width a)
  (declare (type u8 width) (type u32 a))
  (case width
    (8 (bit-field (io-read16 (logand a (lognot 1))) (* 8 (logand a 1)) 8))
    (16 (io-read16 a))
    (t (logior (io-read16 a) (ash (io-read16 (+ a 2)) 16)))))

;;; ---- writes ----------------------------------------------------------------------------------------

(defun keypad-irq-check ()
  "the keypad's interrupt, when KEYCNT asks for it and its keys are held as it says"
  (let ((cnt (io-reg #x132)))
    (declare (type u16 cnt))
    (when (= (bit-at cnt 14) 1)
      (let ((held (logand (logxor *keyinput* #x3FF) cnt #x3FF)) (want (logand cnt #x3FF)))
        (declare (type u16 held want))
        (when (if (= (bit-at cnt 15) 1) (and (/= want 0) (= held want)) (/= held 0))
          (board-irq-raise +irq-keypad+)))))
  nil)

(defun io-write16 (a v mask)
  "the halfword register at A (even) written: the bits MASK selects of V; the board brought to now first"
  (declare (type u32 a) (type u16 v mask))
  (run-events)
  (let ((byte (logand a #xFFFFFF)))
    (declare (type u32 byte))
    (cond ((= (logand a #xFFFC) #x800)
           (if (= (bit-at a 1) 0)
               (setq *memcnt-lo* (logior (logand v mask) (logand *memcnt-lo* (lognot mask))))
               (setq *memcnt-hi* (logior (logand v mask) (logand *memcnt-hi* (lognot mask)))))
           ;; bits 24-27: 15 less EWRAM's wait states ([GBATEK] "Undocumented I/O Registers")
           (when (and (/= (bit-field *memcnt-hi* 8 4) 13) (once 3))
             (board-say 0 "04000800h asks for " (udec (- 15 (bit-field *memcnt-hi* 8 4)))
                        " wait states of the work RAM: that is not described, and it keeps 2")))
          ((>= byte #x400) nil)
          ((and (< byte #x060) (/= byte #x004) (/= byte #x006)) (gba-gpu-io-write byte v mask))
          ((and (>= byte #x060) (< byte #x0A0)) (apu-write byte v mask))
          ((and (>= byte #x0B0) (< byte #x0E0))
           (dma-write byte (logior (logand v mask) (logand (io-written byte) (lognot mask)))))
          ((and (>= byte #x100) (< byte #x110))
           (timer-write byte (logior (logand v mask) (logand (io-written byte) (lognot mask)))))
          (t (let ((merged (logior (logand v mask) (logand (io-written byte) (lognot mask)))))
               (declare (type u16 merged))
               (case byte
                 (#x004 (dispstat-write v mask))
                 ((#x006 #x130) nil)
                 (#x200 (setq *ie* merged))
                 (#x202 (setq *if* (logand *if* (lognot (logand v mask)))))
                 ;; the same value again changes no access's cycles, and keeps what the recompiler worked out from them
                 (#x204 (unless (= (io-reg #x204) (logand merged #x5FFF))
                          (setf (io-reg #x204) (logand merged #x5FFF))
                          (waitcnt-set merged)
                          (unit-set merged)))
                 (#x208 (setq *ime* (logand merged 1)))
                 (#x132 (setf (io-reg #x132) merged) (keypad-irq-check))
                 (#x300
                  (when (/= (logand mask #xFF) 0) (setf (io-reg #x300) (logand merged 1)))
                  ;; HALTCNT: halt (bit 7 clear) or stop
                  (when (/= (logand mask #xFF00) 0)
                    (when (and (= (bit-at v 15) 1) (once 2))
                      (say 0 "gba: HALTCNT asks for the stop mode (" (hex v 4) "): it halts as Halt does, the "
                           "display and the sound kept on"))
                    (setq *halted* 1)))
                 (t (setf (io-reg byte) merged)))))))
  nil)

(defun io-write (width a v)
  (declare (type u8 width) (type u32 a v))
  (if (and (>= (logand a #xFFFFFF) #x0A0) (< (logand a #xFFFFFF) #x0A8))
      ;; the FIFOs take each access whole: a word, a halfword or a byte pushes a word
      (progn (run-events) (apu-fifo-write (logand a #xFFFFFF) width v))
      (io-write-halves width a v))
  nil)

(defun io-write-halves (width a v)
  "WIDTH bits of V at A as halfword registers"
  (declare (type u8 width) (type u32 a v))
  (case width
    (8 (io-write16 (logand a (lognot 1)) (* (logand v #xFF) #x0101) (if (= (logand a 1) 0) #x00FF #xFF00)))
    (16 (io-write16 a (logand v #xFFFF) #xFFFF))
    (t (io-write16 a (logand v #xFFFF) #xFFFF) (io-write16 (+ a 2) (ash v -16) #xFFFF)))
  nil)

;;; ---- the keys --------------------------------------------------------------------------------------

;; the GBA's ten buttons (KEYINPUT 4000130h, active low: A B Select Start Right Left Up Down R L)
;; solved onto *HID-CONTROLS* (src/lib/hid.lisp)
(defhid-pad gba-pad
  (a      :button :place (40 0)    :bit 0 :low t)
  (b      :button :place (30 10)   :bit 1 :low t)
  (select :button :place (-10 -5)  :bit 2 :low t :role :select)
  (start  :button :place (10 -5)   :bit 3 :low t :role :start)
  (right  :button :place (-20 0)   :bit 4 :low t)
  (left   :button :place (-40 0)   :bit 5 :low t)
  (up     :button :place (-30 -10) :bit 6 :low t)
  (down   :button :place (-30 10)  :bit 7 :low t)
  (r      :button :place (30 -30)  :bit 8 :low t)
  (l      :button :place (-30 -30) :bit 9 :low t))

(defun board-keys-update ()
  "the keys from the abstract HID state (slot 0), once a frame"
  (let ((s (host-hid-sample 0)))
    (declare (type u64 s))
    (setq *keyinput* (hid-pad-buttons gba-pad s 0)))
  (keypad-irq-check)
  nil)

(defun io-reset ()
  "the registers as the BIOS leaves them for the cartridge ([SCARLETNX-AGB] board.c, from mGBA): the
   display in forced blank, the serial port in its general purpose mode (RCNT 8000h), the sound's bias at
   its middle (SOUNDBIAS 200h), the affine backgrounds unscaled, POSTFLG 1"
  (dotimes (i 512) (setf (aref *io* i) 0))
  (gba-gpu-reset)
  (gba-gpu-io-write #x000 #x0080 #xFFFF)
  (gba-gpu-io-write #x020 #x0100 #xFFFF) (gba-gpu-io-write #x026 #x0100 #xFFFF)
  (gba-gpu-io-write #x030 #x0100 #xFFFF) (gba-gpu-io-write #x036 #x0100 #xFFFF)
  (setf (io-reg #x134) #x8000 (io-reg #x300) 1)
  (setq *keyinput* #x3FF *memcnt-lo* #x0020 *memcnt-hi* #x0D00 *ie* 0 *if* 0 *ime* 0)
  (waitcnt-set 0)
  (unit-set 0)
  nil)
