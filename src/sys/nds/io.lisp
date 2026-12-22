;;;; io.lisp - the ARM9's registers at 04000000h: the keys, the interrupts, the divider, the square root, the IPC port, and where each other one goes.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; GBATEK's "DS I/O Map" *(unverified)*, as [SCARLETNX-NDS] src/nds/board/io.c
;;;; has it (the divider's and the FIFO's corner cases are melonDS's NDS.cpp
;;;; there). A register is a halfword here: a byte's write merges into it and
;;;; a word's is two halfwords, but for the ports that take a whole word (the
;;;; IPC send FIFO 04000188h, ROMCTRL 040001A4h, IME 04000208h) and the two
;;;; read ports (the IPC receive FIFO 04100000h, the card's data 04100010h).
;;;; The GPU's registers (04000000h-0400006Fh but DISPSTAT and VCOUNT,
;;;; 04001000h-0400106Fh, POWCNT1 04000304h, 04000320h-040006A3h) go to the
;;;; GPU's NDS-GPU-IO-READ and -WRITE as they come, at their width.
;;;;
;;;; The divider (DIVCNT 04000280h: bits 0-1 the mode, 32/32, 64/32, 64/64;
;;;; bit 14 a zero denominator; the operands at 04000290h and 04000298h, the
;;;; quotient and remainder at 040002A0h and 040002A8h) and the square root
;;;; (SQRTCNT 040002B0h: bit 0 a 64-bit operand; the result at 040002B4h, the
;;;; operand at 040002B8h) answer at once, never busy. A division by zero
;;;; gives what the hardware gives, as melonDS has it: the remainder is the
;;;; numerator, the quotient -1 (or +1 for a negative numerator), in the
;;;; 32-bit mode with its high word the other way round.
;;;;
;;;; The IPC port to the ARM7 (IPCSYNC 04000180h: bits 0-3 what the ARM7
;;;; shows, 8-11 what the ARM9 shows, 14 its interrupt on; IPCFIFOCNT
;;;; 04000184h: bit 0 the send FIFO empty, 1 full, 2 its interrupt, 3 its
;;;; clear, 8 the receive FIFO empty, 9 full, 10 its interrupt, 14 an error,
;;;; 15 the FIFOs on; its high half, 04000186h, reads 0 and keeps nothing: a
;;;; word's access reaches it). A word the ARM9 sends waits in the send FIFO (16
;;;; words) until the ARM7's side takes it (ARM7-SEND), +IPC-LATENCY+ bus
;;;; cycles after the one before it: the ARM7 is a CPU of its own that takes
;;;; an interrupt and serves the word, never in the same instant. A program's
;;;; thread that sends a request goes to sleep for its answer and lets the
;;;; others run, as on the console; an answer at once let none run (Animal
;;;; Crossing: Wild World's save reads, each done before the call that
;;;; started it looked, began again for ever). The words the ARM7 sends back
;;;; (NDS-IPC-REPLY) wait in the receive FIFO, 16 words and 48 more that the
;;;; console would hold on the ARM7's side.

(in-package :sys.nds)

;;; ---- the keys --------------------------------------------------------------------------------------

;; KEYINPUT (04000130h): 0 A, 1 B, 2 Select, 3 Start, 4 Right, 5 Left, 6 Up, 7 Down, 8 R, 9 L, a 0 bit
;; a key held; KEYCNT (04000132h): the keys of the keypad's interrupt, bit 14 on, bit 15 all of them (AND)
;; else any (OR). The ARM7's EXTKEYIN: 0 X, 1 Y, 6 the pen up, 7 the hinge closed (arm7/ reads it).
(declaim (type u16 *keyinput* *keycnt* *extkeyin* *touch-x* *touch-y*) (type u8 *touching*))
(defparameter *keyinput* #x3FF)
(defparameter *keycnt* 0)
(defparameter *extkeyin* #x7F)
(defparameter *touch-x* 0)               ; the pen on the lower screen, in its pixels
(defparameter *touch-y* 0)
(defparameter *touching* 0)

(defun keypad-irq-check ()
  (when (logbitp 14 *keycnt*)
    (let ((held (logand (logxor *keyinput* #x3FF) *keycnt* #x3FF)) (want (logand *keycnt* #x3FF)))
      (when (if (logbitp 15 *keycnt*) (and (/= want 0) (= held want)) (/= held 0))
        (board-irq-raise +irq-keypad+))))
  nil)

;; the DS's twelve buttons (KEYINPUT 4000130h bits 0-9, EXTKEYIN 4000136h bits 0-1 as bits 10-11,
;; active low) solved onto *HID-CONTROLS* (src/lib/hid.lisp)
(defhid-pad nds-pad
  (a      :button :place (40 0)    :bit 0 :low t)
  (b      :button :place (30 10)   :bit 1 :low t)
  (select :button :place (-10 -5)  :bit 2 :low t :role :select)
  (start  :button :place (10 -5)   :bit 3 :low t :role :start)
  (right  :button :place (-20 0)   :bit 4 :low t)
  (left   :button :place (-40 0)   :bit 5 :low t)
  (up     :button :place (-30 -10) :bit 6 :low t)
  (down   :button :place (-30 10)  :bit 7 :low t)
  (r      :button :place (30 -30)  :bit 8 :low t)
  (l      :button :place (-30 -30) :bit 9 :low t)
  (x      :button :place (30 -10)  :bit 10 :low t)
  (y      :button :place (20 0)    :bit 11 :low t))

(defun board-keys-update ()
  "the keys from the abstract HID state (slot 0) and the pen from HOST-POINTER, once a frame"
  (let* ((before *keyinput*) (s (host-hid-sample 0)) (p (host-pointer 0)) (k (hid-pad-buttons nds-pad s 0))
         (py (ldb (byte 16 0) p)) (px (ldb (byte 16 16) p)))
    (declare (type u16 before) (type u64 s p) (type u32 k py px))
    (setq *keyinput* (logand k #x3FF))
    (if (and (logbitp 32 p) (>= py #x8000))
        (setq *touching* 1 *touch-x* (min 255 (ash (* px 256) -16)) *touch-y* (min 191 (ash (* (- py #x8000) 384) -16)))
        (setq *touching* 0))
    (setq *extkeyin* (logior (ash (logand k #xC00) -10) #x3C (if (= *touching* 1) 0 #x40)))
    (keypad7-irq-check before))
  (keypad-irq-check)
  nil)

;;; ---- the divider and the square root -----------------------------------------------------------------

(declaim (type u16 *divcnt* *sqrtcnt*) (type u64 *div-numer* *div-denom* *div-quot* *div-rem* *sqrt-param*)
         (type u32 *sqrt-result*))
(defparameter *divcnt* 0)
(defparameter *sqrtcnt* 0)
(defparameter *div-numer* 0)
(defparameter *div-denom* 0)
(defparameter *div-quot* 0)
(defparameter *div-rem* 0)
(defparameter *sqrt-param* 0)
(defparameter *sqrt-result* 0)

(defun divide ()
  (setq *divcnt* (if (= *div-denom* 0) (logior *divcnt* #x4000) (logand *divcnt* (lognot #x4000))))
  (if (= (logand *divcnt* 3) 0)
      (let ((num (sext 32 (ldb (byte 32 0) *div-numer*))) (den (sext 32 (ldb (byte 32 0) *div-denom*))))
        (cond ((= den 0)
               (setq *div-quot* (if (< num 0) #xFFFFFFFF00000001 #x00000000FFFFFFFF) *div-rem* (wrap 64 num)))
              ((and (= num -2147483648) (= den -1)) (setq *div-quot* #x80000000 *div-rem* 0))
              (t (setq *div-quot* (wrap 64 (truncate num den)) *div-rem* (wrap 64 (rem num den))))))
      (let ((num (sext 64 *div-numer*))
            (den (if (= (logand *divcnt* 3) 2) (sext 64 *div-denom*) (sext 32 (ldb (byte 32 0) *div-denom*)))))
        (cond ((= den 0) (setq *div-quot* (if (< num 0) 1 #xFFFFFFFFFFFFFFFF) *div-rem* (wrap 64 num)))
              ((and (= num -9223372036854775808) (= den -1)) (setq *div-quot* #x8000000000000000 *div-rem* 0))
              (t (setq *div-quot* (wrap 64 (truncate num den)) *div-rem* (wrap 64 (rem num den)))))))
  nil)

(defun square-root ()
  "the integer square root, a bit at a time"
  (let ((v (if (logbitp 0 *sqrtcnt*) *sqrt-param* (ldb (byte 32 0) *sqrt-param*))) (root 0) (bit (ash 1 62)))
    (declare (type u64 v root bit))
    (loop while (> bit v) do (setq bit (ash bit -2)))
    (loop while (/= bit 0)
          do (if (>= v (+ root bit))
                 (setq v (- v (+ root bit)) root (+ (ash root -1) bit))
                 (setq root (ash root -1)))
             (setq bit (ash bit -2)))
    (setq *sqrt-result* (ldb (byte 32 0) root)))
  nil)

(defmacro part16 (v off) `(ldb (byte 16 (* 8 (logand ,off 6))) ,v))
(defmacro set-part16 (place off half mask)
  `(let* ((sh (* 8 (logand ,off 6))) (old (ldb (byte 16 sh) ,place)))
     (setq ,place (dpb (logior (logand old (lognot ,mask)) (logand ,half ,mask)) (byte 16 sh) ,place))))

;;; ---- the IPC port ------------------------------------------------------------------------------------

(declaim (type u16 *ipcsync* *ipcfifocnt*) (type (simple-array u32 (64)) *ipc-recv*)
         (type u32 *ipc-at* *ipc-count* *ipc-last*) (type u64 *ipc-sent* *ipc-replied*))
(defparameter *ipcsync* 0)
(defparameter *ipcfifocnt* 0)
(defparameter *ipc-recv* (make-array 64 :element-type 'u32 :initial-element 0))
(defparameter *ipc-at* 0)
(defparameter *ipc-count* 0)
(defparameter *ipc-last* 0)              ; what a read of the empty FIFO gives again
(defparameter *ipc-sent* 0)
(defparameter *ipc-replied* 0)

;; the bus cycles the ARM7 takes for a word the ARM9 sends: its interrupt's entry and its server's dispatch,
;; a guess *(unverified)* ([SCARLETNX-NDS] hle/pxi.c answers at once); the requests' own work (the save
;; memory's bus, the firmware's flash) is not timed
(defconstant +ipc-latency+ 512)
(declaim (type (simple-array u32 (16)) *ipc-send-q*) (type u32 *ipc-sq-at* *ipc-sq-count*))
(defparameter *ipc-send-q* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *ipc-sq-at* 0)
(defparameter *ipc-sq-count* 0)

(defun nds-ipc-reply (word)
  "a word from the ARM7 into the FIFO the ARM9 reads"
  (declare (type u32 word))
  (if (>= *ipc-count* 64)
      (when (once 2) (say 0 "nds: the ARM9 reads no answers of the ARM7: one is lost"))
      (progn
        (say 3 "ipc: the ARM7 answers " (hex word 8))
        (setf (aref *ipc-recv* (logand (+ *ipc-at* *ipc-count*) 63)) word)
        (setq *ipc-count* (+ *ipc-count* 1) *ipc-replied* (+ *ipc-replied* 1))
        (when (and (= *ipc-count* 1) (logbitp 10 *ipcfifocnt*)) (board-irq-raise +irq-ipc-recv+))))
  nil)

(defun nds-ipc-sync-in (v)
  "what the ARM7 shows in IPCSYNC's bits 0-3"
  (declare (type u16 v))
  (setq *ipcsync* (logior (logand *ipcsync* #xFFF0) (logand v 15)))
  nil)

(defun ipc-status ()
  (logior *ipcfifocnt* (cond ((= *ipc-sq-count* 0) 1) ((>= *ipc-sq-count* 16) 2) (t 0))
          (cond ((= *ipc-count* 0) #x100) ((>= *ipc-count* 16) #x200) (t 0))))

(defun ipc-recv-read ()
  (cond ((not (logbitp 15 *ipcfifocnt*)) *ipc-last*)
        ((= *ipc-count* 0) (setq *ipcfifocnt* (logior *ipcfifocnt* #x4000)) *ipc-last*)
        (t (setq *ipc-last* (aref *ipc-recv* *ipc-at*) *ipc-at* (logand (+ *ipc-at* 1) 63)
                 *ipc-count* (- *ipc-count* 1))
           *ipc-last*)))

(defun ipc-send (word)
  "a word into the send FIFO: the ARM7 takes it +IPC-LATENCY+ later (IPC-EVENT); a full FIFO's error"
  (declare (type u32 word))
  (when (logbitp 15 *ipcfifocnt*)
    (if (>= *ipc-sq-count* 16)
        (setq *ipcfifocnt* (logior *ipcfifocnt* #x4000))
        (progn
          (setq *ipc-sent* (+ *ipc-sent* 1))
          (say 3 "ipc: the ARM9 sends " (hex word 8) " at frame " (udec *frames*))
          (setf (aref *ipc-send-q* (logand (+ *ipc-sq-at* *ipc-sq-count*) 15)) word)
          (setq *ipc-sq-count* (+ *ipc-sq-count* 1))
          (when (= *ipc-sq-count* 1) (board-schedule +ev-ipc+ (+ *cycles* +ipc-latency+))))))
  nil)

(defun ipc-event ()
  "the ARM7 takes the oldest word of the send FIFO; the FIFO's interrupt when it is empty"
  (unless (= *ipc-sq-count* 0)
    (let ((w (aref *ipc-send-q* *ipc-sq-at*)))
      (setq *ipc-sq-at* (logand (+ *ipc-sq-at* 1) 15) *ipc-sq-count* (- *ipc-sq-count* 1))
      (arm7-send w)))
  (if (= *ipc-sq-count* 0)
      (when (logbitp 2 *ipcfifocnt*) (board-irq-raise +irq-ipc-send-empty+))
      (board-schedule +ev-ipc+ (+ *cycles* +ipc-latency+)))
  nil)

(defun ipcfifocnt-write (v mask)
  (declare (type u16 v mask))
  (let* ((old *ipcfifocnt*) (nv (logior (logand old (lognot mask)) (logand v mask))) (err (logand old #x4000)))
    (declare (type u16 old nv err))
    (when (logbitp 3 nv) (setq *ipc-sq-at* 0 *ipc-sq-count* 0) (board-schedule +ev-ipc+ +ev-never+))
    (when (and (logbitp 2 nv) (not (logbitp 2 old)) (= *ipc-sq-count* 0)) (board-irq-raise +irq-ipc-send-empty+))
    (when (and (logbitp 10 nv) (not (logbitp 10 old)) (/= *ipc-count* 0)) (board-irq-raise +irq-ipc-recv+))
    (when (logbitp 14 nv) (setq err 0))
    (setq *ipcfifocnt* (logior (logand nv #x8404) err)))
  nil)

;;; ---- the rest -----------------------------------------------------------------------------------------

(declaim (type u8 *postflg*) (type u64 *io-unknown*))
(defparameter *postflg* 1)
(defparameter *io-unknown* 0)

(defun io-say-unknown (what off v)
  (declare (type u8 what) (type u32 off v))
  (setq *io-unknown* (+ *io-unknown* 1))
  (when (and (>= *fmt-verbose* 2) (< *io-unknown* 32))
    (if (= what 0)
        (say 2 "nds io: a read of the unknown register " (hex (+ #x04000000 off) 8))
        (say 2 "nds io: a write of " (hex v 4) " to the unknown register " (hex (+ #x04000000 off) 8))))
  nil)

(defun key2-seed-p (off)
  "KEY2's seeds, 1B0h-1BBh, written only: the console's hardware does KEY2 on both ways, so nothing sees them"
  (declare (type u32 off))
  (and (>= off #x1B0) (< off #x1BC)))

(defun gpu-reg-p (off)
  "the GPU's register at OFF (04000000h + OFF): the brief's ranges"
  (declare (type u32 off))
  (or (and (< off #x70) (/= (logand off #xFFFC) 4))
      (and (>= off #x1000) (< off #x1070))
      (and (>= off #x304) (< off #x306))
      (and (>= off #x320) (< off #x6A4))))

(defun read16 (off)
  "the halfword register at OFF (even)"
  (declare (type u32 off))
  (cond ((= off 4) *dispstat*)
        ((= off 6) *vcount*)
        ((and (>= off #xB0) (< off #xE0))
         (let* ((ch (floor (- off #xB0) 12)) (r (mod (- off #xB0) 12))
                (v (cond ((< r 4) (aref *dma-src* ch)) ((< r 8) (aref *dma-dst* ch)) (t (aref *dma-cnt* ch)))))
           (ldb (byte 16 (if (logbitp 1 r) 16 0)) v)))
        ((and (>= off #xE0) (< off #xF0))
         (ldb (byte 16 (if (logbitp 1 off) 16 0)) (aref *dma-fill* (ash (- off #xE0) -2))))
        ((and (>= off #x100) (< off #x110))
         (timer-read off))
        ((and (>= off #x1A8) (< off #x1B0))
         (logior (aref *card-cmd* (- off #x1A8)) (ash (aref *card-cmd* (- off #x1A7)) 8)))
        ((and (>= off #x240) (< off #x24A))
         (let ((lo (- off #x240)))
           (logior (vramcnt-byte lo) (ash (vramcnt-byte (+ lo 1)) 8))))
        ((and (>= off #x290) (< off #x298)) (part16 *div-numer* off))
        ((and (>= off #x298) (< off #x2A0)) (part16 *div-denom* off))
        ((and (>= off #x2A0) (< off #x2A8)) (part16 *div-quot* off))
        ((and (>= off #x2A8) (< off #x2B0)) (part16 *div-rem* off))
        ((and (>= off #x2B8) (< off #x2C0)) (part16 *sqrt-param* off))
        ((key2-seed-p off) 0)
        (t (case off
             (#x130 *keyinput*)
             (#x132 *keycnt*)
             (#x180 (if (= *arm7-lle* 1) (ipc2-sync-read 0) *ipcsync*))
             (#x184 (if (= *arm7-lle* 1) (ipc2-cnt-read 0) (ipc-status)))
             (#x186 0)
             (#x1A0 (auxspicnt-read))
             (#x1A2 (auxspidata-read))
             (#x1A4 (ldb (byte 16 0) *romctrl*))
             (#x1A6 (ldb (byte 16 16) *romctrl*))
             (#x204 *exmemcnt*)
             (#x208 (logand *ime* 1))
             (#x20A 0)
             (#x210 (ldb (byte 16 0) *ie*))
             (#x212 (ldb (byte 16 16) *ie*))
             (#x214 (ldb (byte 16 0) *if*))
             (#x216 (ldb (byte 16 16) *if*))
             (#x280 *divcnt*)
             (#x2B0 *sqrtcnt*)
             (#x2B4 (ldb (byte 16 0) *sqrt-result*))
             (#x2B6 (ldb (byte 16 16) *sqrt-result*))
             (#x300 *postflg*)
             (t (io-say-unknown 0 off 0) 0)))))

(defun vramcnt-byte (i)
  "byte I (0-9) of 04000240h: VRAMCNT_A..G, WRAMCNT, VRAMCNT_H, I"
  (declare (type u32 i))
  (cond ((< i 7) (aref *vramcnt* i)) ((= i 7) *wramcnt*) (t (aref *vramcnt* (- i 1)))))

(defun write16 (off v mask)
  "the halfword register at OFF (even): the bits MASK of V"
  (declare (type u32 off) (type u16 v mask))
  (cond ((= off 4) (dispstat-write v mask))
        ((= off 6) nil)
        ((and (>= off #xB0) (< off #xE0))
         (let* ((ch (floor (- off #xB0) 12)) (r (mod (- off #xB0) 12)) (sh (if (logbitp 1 r) 16 0))
                (m32 (ash mask sh)) (v32 (ash v sh)))
           (declare (type u32 m32 v32))
           (cond ((< r 4) (setf (aref *dma-src* ch) (logior (logand (aref *dma-src* ch) (lognot m32)) (logand v32 m32))))
                 ((< r 8) (setf (aref *dma-dst* ch) (logior (logand (aref *dma-dst* ch) (lognot m32)) (logand v32 m32))))
                 (t (let ((c (logior (logand (aref *dma-cnt* ch) (lognot m32)) (logand v32 m32))))
                      (declare (type u32 c))
                      (if (logbitp 1 r)
                          (dma-control-write ch c)
                          (setf (aref *dma-cnt* ch) (logior (logand (aref *dma-cnt* ch) #x80000000)
                                                            (logand c #x7FFFFFFF)))))))))
        ((and (>= off #xE0) (< off #xF0))
         (let* ((i (ash (- off #xE0) -2)) (sh (if (logbitp 1 off) 16 0)) (m32 (ash mask sh)))
           (declare (type u32 m32))
           (setf (aref *dma-fill* i) (logior (logand (aref *dma-fill* i) (lognot m32)) (logand (ash v sh) m32)))))
        ((and (>= off #x100) (< off #x110))
         (timer-write off (logior (logand (timer-written off) (lognot mask)) (logand v mask))))
        ((and (>= off #x1A8) (< off #x1B0))
         (when (/= (logand mask #xFF) 0) (setf (aref *card-cmd* (- off #x1A8)) (ldb (byte 8 0) v)))
         (when (/= (logand mask #xFF00) 0) (setf (aref *card-cmd* (- off #x1A7)) (ldb (byte 8 8) v))))
        ((and (>= off #x240) (< off #x24A))
         (dotimes (k 2)
           (when (/= (ldb (byte 8 (* 8 k)) mask) 0)
             (let ((i (+ (- off #x240) k)) (b (ldb (byte 8 (* 8 k)) v)))
               (cond ((< i 7) (vramcnt-write i b))
                     ((= i 7) (setq *wramcnt* (logand b 3)))
                     (t (vramcnt-write (- i 1) b)))))))
        ((and (>= off #x290) (< off #x2A0))
         (if (< off #x298) (set-part16 *div-numer* off v mask) (set-part16 *div-denom* off v mask))
         (divide))
        ((and (>= off #x2B8) (< off #x2C0)) (set-part16 *sqrt-param* off v mask) (square-root))
        ((key2-seed-p off) nil)
        (t (case off
             (#x130 nil)
             (#x132 (setq *keycnt* (logior (logand *keycnt* (lognot mask)) (logand v mask))) (keypad-irq-check))
             (#x180 (say 3 "ipc: IPCSYNC " (hex v 4) " at frame " (udec *frames*))
                    (cond ((= *arm7-lle* 1)
                           (ipc2-sync-write 0 (logior (logand (ipc2-sync-read 0) (lognot mask)) (logand v mask))))
                          ((/= (logand mask #xFF00) 0)
                           (setq *ipcsync* (logior (logand *ipcsync* #x000F) (logand v #x4F00)))
                           (arm7-sync))))
             (#x184 (if (= *arm7-lle* 1)
                        ;; the error bit kept is no 1 written: a write to the other byte leaves it
                        (ipc2-cnt-write 0 (logior (logand (aref *ipc2-cnt* 0) #xBFFF (lognot mask)) (logand v mask)))
                        (ipcfifocnt-write v mask)))
             (#x186 nil)
             (#x1A0 (auxspicnt-write (logior (logand *auxspicnt* (lognot mask)) (logand v mask))))
             (#x1A2 (when (/= (logand mask #xFF) 0) (auxspidata-write (logand v #xFF))))
             (#x1A4 (setq *romctrl* (logior (logand *romctrl* #xFFFF0000)
                                            (logand (logior (logand *romctrl* (lognot mask)) (logand v mask)) #xFFFF))))
             (#x1A6 (card-romctrl-write
                     (logior (logand *romctrl* #x7F7FFFFF (lognot (ash mask 16))) (ash (logand v mask) 16))))
             (#x204 (setq *exmemcnt* (logior (logand *exmemcnt* (lognot mask)) (logand v mask))))
             (#x208 (when (logbitp 0 mask) (setq *ime* (logand v 1))))
             (#x20A nil)
             (#x210 (setq *ie* (logior (logand *ie* (lognot mask)) (logand v mask))))
             (#x212 (setq *ie* (logior (logand *ie* (lognot (ash mask 16))) (ash (logand v mask) 16))))
             (#x214 (setq *if* (logand *if* (lognot (logand v mask)))))
             (#x216 (setq *if* (logand *if* (lognot (ash (logand v mask) 16)))))
             (#x280 (setq *divcnt* (logior (logand *divcnt* #xC000) (logand v mask 3) (logand *divcnt* (lognot mask) 3)))
                    (divide))
             (#x2B0 (setq *sqrtcnt* (logior (logand v mask 1) (logand *sqrtcnt* (lognot mask) 1))) (square-root))
             (#x300 (when (/= (logand mask #xFF) 0) (setq *postflg* (logior (logand *postflg* 1) (logand v 3)))))
             (t (io-say-unknown 1 off v)))))
  nil)

;;; ---- the dispatch ---------------------------------------------------------------------------------------

(defun card-reg-p (off)
  "the card slot's registers (card.lisp): AUXSPI, ROMCTRL, the command"
  (declare (type u32 off))
  (and (>= off #x1A0) (< off #x1B0)))

;; the card slot the ARM7's: the ARM9 reads 0 there and writes nothing (as [MELONDS] src/NDS.cpp's ARM9IORead)
(defmacro card-shut (off) `(and (= (card-cpu) 1) (or (card-reg-p ,off) (= ,off #x100010))))

(defun io-read (width a)
  "WIDTH bits of the register at A (04xxxxxxh)"
  (declare (type u8 width) (type u32 a))
  (let ((off (logand a #xFFFFFF)))
    (cond ((gpu-reg-p off) (nds-gpu-io-read width a))
          ((card-shut off) 0)
          ((= off #x100000) (if (= *arm7-lle* 1) (ipc2-recv 0) (ipc-recv-read)))
          ((= off #x100010) (card-data-read))
          ((>= off #x2000) 0)
          ((= width 32) (logior (read16 (logand off #xFFFFFC)) (ash (read16 (+ (logand off #xFFFFFC) 2)) 16)))
          ((= width 16) (read16 off))
          (t (ldb (byte 8 (* 8 (logand off 1))) (read16 (logand off #xFFFFFE)))))))

(defun io-write (width a v)
  "WIDTH bits of V to the register at A"
  (declare (type u8 width) (type u32 a v))
  (let ((off (logand a #xFFFFFF)))
    (cond ((gpu-reg-p off) (nds-gpu-io-write width a v))
          ((card-shut off) nil)
          ((= off #xFFFA1C) (debug-char 0 (logand v #xFF)))
          ((>= off #x2000) nil)
          ((= width 32)
           (case off
             (#x188 (if (= *arm7-lle* 1) (ipc2-send 0 v) (ipc-send v)))
             (#x1A4 (card-romctrl-write v))
             (#x208 (setq *ime* (logand v 1)))
             (t (write16 off (ldb (byte 16 0) v) #xFFFF)
                (write16 (+ off 2) (ldb (byte 16 16) v) #xFFFF))))
          ((= width 16) (write16 off (ldb (byte 16 0) v) #xFFFF))
          (t (let ((sh (* 8 (logand off 1))))
               (write16 (logand off #xFFFFFE) (ash (logand v #xFF) sh) (ash #xFF sh))))))
  nil)

;;; ---- no$gba's debug port --------------------------------------------------------------------------------
;;; A character a write at 04FFFA1Ch, its low byte (no$gba's "Char Out", GBATEK "Debug Messages"
;;; *(unverified)*): homebrew's log (calico's and libnds' nocashWrite), which no$gba prints and a console
;;; ignores. The board says it a line at a time, "nds: debug: " and the line, at its line feed or at 4095
;;; characters (+DEBUG-STORE+ holds it): a report's line (Amberlith's longest, about 460) stays whole. Each CPU
;;; keeps its own line (CPU 0 the ARM9; 1 the ARM7, said as "nds: arm7 debug: "), so the two never mix.

(declaim (type (simple-array u32 (2)) *debug-len*))
(defparameter *debug-len* (make-array 2 :element-type 'u32 :initial-element 0))

(defun debug-say (cpu)
  (declare (type u8 cpu))
  (let ((n (aref *debug-len* cpu)))
    (if (= cpu 0)
        (say 0 "nds: debug: " (text +debug-store+ n))
        (say 0 "nds: arm7 debug: " (text (+ +debug-store+ #x1000) n))))
  (setf (aref *debug-len* cpu) 0)
  nil)

(defun debug-char (cpu c)
  "CPU writes the character C to the debug port"
  (declare (type u8 cpu) (type u32 c))
  (if (= c 10)
      (debug-say cpu)
      (let ((n (aref *debug-len* cpu)))
        (mem-write 8 (+ +debug-store+ (* cpu #x1000) n) c)
        (setf (aref *debug-len* cpu) (+ n 1))
        (when (= n 4094) (debug-say cpu))))
  nil)

(defun io-reset ()
  (setq *keyinput* #x3FF *keycnt* 0 *extkeyin* #x7F *touching* 0 *divcnt* 0 *sqrtcnt* 0 *div-numer* 0
        *div-denom* 0 *div-quot* 0 *div-rem* 0 *sqrt-param* 0 *sqrt-result* 0 *ipcsync* 0 *ipcfifocnt* 0
        *ipc-at* 0 *ipc-count* 0 *ipc-last* 0 *ipc-sq-at* 0 *ipc-sq-count* 0 *exmemcnt* #xE880 *exmemcnt7* 0 *postflg* 1 *ime* 0 *ie* 0 *if* 0 *wramcnt* 3)
  (dotimes (c 2) (setf (aref *debug-len* c) 0))
  nil)
