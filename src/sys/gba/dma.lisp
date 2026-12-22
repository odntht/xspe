;;;; dma.lisp - the four DMA channels: 040000B0h-040000DFh.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;;
;;;; DMAxSAD, DMAxDAD, DMAxCNT_L (the units: 14 bits on DMA0-2, 16 on DMA3, 0
;;;; the most) and DMAxCNT_H (bits 5-6 the destination's step: up, down,
;;;; held, up and reloaded; 7-8 the source's: up, down, held; 9 repeat; 10
;;;; words, else halfwords; 12-13 the start: at once, the vertical blank, the
;;;; horizontal blank, the special one (DMA1 and DMA2: a sound FIFO's
;;;; request; DMA3: the video capture); 14 an interrupt at the end; 15 on)
;;;; (GBATEK "GBA DMA Transfers" *(unverified)*). The addresses' widths: DMA0
;;;; reads 27 bits (the console's own memory), the others 28; DMA3 writes 28
;;;; bits, the others 27. A port of [SCARLETNX-AGB] src/agb/board/dma.c:
;;;;
;;;; - A transfer runs whole when it starts; the bus is the DMA's until it
;;;;   ends, which the CPU waits out: a cycle to start and one to end, a read
;;;;   and a write each unit at their regions' cycles, each sequential but
;;;;   the first on the cartridge and one at a 128 KiB boundary there
;;;;   ([NBA] Sources/HW/DMA/DMA.cc); a unit from below EWRAM reads nothing,
;;;;   a cycle, and moves the unit the channel read last again (its latch, a
;;;;   halfword in both halves), as the console does in mGBA's suite.
;;;; - From the cartridge the source counts up whatever its step says.
;;;; - A sound FIFO's request moves four words to the FIFO, the destination
;;;;   held; repeat takes only a channel that waits for its moment: one that
;;;;   started at once ends, its bit 15 clear; at a repeat the count is
;;;;   DMAxCNT_L again and the destination is reloaded in its step 3.
;;;; - The video capture (DMA3, start 3) runs at the start of lines 2-161
;;;;   and stops at line 162 ([NBA] Sources/HW/PPU/PPU.cc).
;;;;
;;;; Not described: a channel of higher priority taking the bus from one
;;;; that runs (every transfer runs whole), the two cycles before a channel
;;;; starts, the cartridge's DMA request (DMA3's bit 11).

(in-package :sys.gba)

(defconstant +dma-now+ 0)
(defconstant +dma-vblank+ 1)
(defconstant +dma-hblank+ 2)
(defconstant +dma-special+ 3)
(defconstant +dma-fifo-a+ 4)              ; DMA-TRIGGER's other requests
(defconstant +dma-fifo-b+ 5)

(declaim (type (simple-array u32 (4)) *dma-src* *dma-dst* *dma-at-src* *dma-at-dst* *dma-left* *dma-latch*)
         (type (simple-array u16 (4)) *dma-count* *dma-control*) (type u64 *dma-units*))
(defparameter *dma-src* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *dma-dst* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *dma-at-src* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *dma-at-dst* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *dma-left* (make-array 4 :element-type 'u32 :initial-element 0))  ; the units the next transfer moves
(defparameter *dma-latch* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *dma-count* (make-array 4 :element-type 'u16 :initial-element 0))
(defparameter *dma-control* (make-array 4 :element-type 'u16 :initial-element 0))
(defparameter *dma-units* 0)             ; halfwords and words moved, for the summary

(defmacro dma-timing (c) `(ldb (byte 2 12) ,c))

(defun dma-units (ch)
  "the units a transfer of channel CH moves: DMAxCNT_L, 0 the most"
  (declare (type u8 ch))
  (let ((n (logand (aref *dma-count* ch) (if (= ch 3) #xFFFF #x3FFF))))
    (declare (type u32 n))
    (if (/= n 0) n (if (= ch 3) #x10000 #x4000))))

(defun dma-run (ch fifo)
  "channel CH's transfer, whole (FIFO 1: a sound FIFO's four words); then its end: the repeat or off, its interrupt"
  (declare (type u8 ch fifo))
  (let* ((c (aref *dma-control* ch)) (word (if (or (= fifo 1) (logbitp 10 c)) 1 0)) (width (if (= word 1) 32 16))
         (step (if (= word 1) 4 2)) (count (if (= fifo 1) 4 (aref *dma-left* ch)))
         (smode (ldb (byte 2 7) c)) (dmode (if (= fifo 1) 2 (ldb (byte 2 5) c)))
         (s (aref *dma-at-src* ch)) (d (aref *dma-at-dst* ch)) (cycles 2) (first 1))
    (declare (type u8 word width step smode dmode first) (type u32 count s d cycles))
    (dotimes (i count)
      (let* ((from-cart (if (>= s #x08000000) 1 0)) (to-cart (if (>= d #x08000000) 1 0))
             (read-seq (if (and (= first 1) (= from-cart 1)) 0 1))
             (write-seq (if (and (= first 1) (= to-cart 1) (= from-cart 0)) 0 1))
             (from (logand s (lognot (- step 1)))) (to (logand d (lognot (- step 1)))))
        (declare (type u8 from-cart to-cart read-seq write-seq) (type u32 from to))
        (when (or (= from-cart 1) (= to-cart 1))
          (setq first 0)
          ;; the cartridge's prefetch unit stops for it
          (setq cycles (+ cycles (unit-stops-late (+ *cycles* cycles))) *unit-next* 1))
        (setq cycles (+ cycles (if (>= s #x02000000) (access-cycles (page-of s) width s read-seq) 1)
                        (access-cycles (page-of d) width d write-seq)))
        (if (= word 1)
            (progn (when (>= from #x02000000) (setf (aref *dma-latch* ch) (bus-load 32 from)))
                   (bus-store 32 to (aref *dma-latch* ch)))
            (progn (when (>= from #x02000000) (setf (aref *dma-latch* ch) (* (bus-load 16 from) #x00010001)))
                   ;; to the EEPROM: the halfwords left say where its block's number ends
                   (if (and (= (page-of to) 13) (eeprom-at-p to))
                       (eeprom-write (logand (aref *dma-latch* ch) #xFFFF) (- count i))
                       (bus-store 16 to (bit-field (aref *dma-latch* ch) (* 8 (logand to 2)) 16)))))
        (setq s (wrap 32 (if (< (wrap 32 (- s #x08000000)) #x06000000)
                             (+ s step)
                             (case smode (1 (- s step)) (2 s) (t (+ s step)))))
              d (wrap 32 (case dmode (1 (- d step)) (2 d) (t (+ d step)))))))
    (setq *dma-units* (+ *dma-units* count) *cycles* (+ *cycles* cycles) *bus-next* 0)
    (setf (aref *dma-at-src* ch) s)
    (if (and (logbitp 9 c) (/= (dma-timing c) +dma-now+))
        (setf (aref *dma-at-dst* ch) (if (or (= fifo 1) (= dmode 3)) (aref *dma-dst* ch) d)
              (aref *dma-left* ch) (dma-units ch))
        (setf (aref *dma-control* ch) (logand c #x7FFF) (aref *dma-at-dst* ch) d))
    (when (logbitp 14 c) (board-irq-raise (+ +irq-dma0+ ch))))
  nil)

(defun dma-write (byte v)
  "the DMA register at BYTE (B0h-DEh) written"
  (declare (type u32 byte) (type u16 v))
  (let* ((at (- byte #xB0)) (ch (floor at 12)) (part (mod at 12))
         (smask (if (= ch 0) #x07FFFFFF #x0FFFFFFF)) (dmask (if (= ch 3) #x0FFFFFFF #x07FFFFFF)))
    (declare (type u32 at part smask dmask) (type u8 ch))
    (case part
      (0 (setf (aref *dma-src* ch) (logand (logior (logand (aref *dma-src* ch) #xFFFF0000) v) smask)))
      (2 (setf (aref *dma-src* ch) (logand (logior (logand (aref *dma-src* ch) #xFFFF) (ash v 16)) smask)))
      (4 (setf (aref *dma-dst* ch) (logand (logior (logand (aref *dma-dst* ch) #xFFFF0000) v) dmask)))
      (6 (setf (aref *dma-dst* ch) (logand (logior (logand (aref *dma-dst* ch) #xFFFF) (ash v 16)) dmask)))
      (8 (setf (aref *dma-count* ch) v))
      (t (let ((was (logbitp 15 (aref *dma-control* ch))))
           (setf (aref *dma-control* ch) v (aref *dma-at-src* ch) (aref *dma-src* ch)
                 (aref *dma-at-dst* ch) (aref *dma-dst* ch))
           (when (and (not was) (logbitp 15 v))
             (setf (aref *dma-left* ch) (dma-units ch))
             (when (= (dma-timing v) +dma-now+) (dma-run ch 0)))))))
  nil)

(defun dma-written (byte)
  "the DMA register at BYTE as last written (a byte's write merges into it)"
  (declare (type u32 byte))
  (let* ((at (- byte #xB0)) (ch (floor at 12)) (part (mod at 12)))
    (declare (type u32 at part) (type u8 ch))
    (case part
      (0 (logand (aref *dma-src* ch) #xFFFF))
      (2 (ash (aref *dma-src* ch) -16))
      (4 (logand (aref *dma-dst* ch) #xFFFF))
      (6 (ash (aref *dma-dst* ch) -16))
      (8 (aref *dma-count* ch))
      (t (aref *dma-control* ch)))))

(defun dma-read (byte)
  "the DMA register at BYTE as a read gives it: DMAxCNT_H (the others read 0 or the open bus, io.lisp)"
  (declare (type u32 byte))
  (if (= (mod (- byte #xB0) 12) 10) (aref *dma-control* (floor (- byte #xB0) 12)) 0))

(defun dma-trigger (what)
  "every channel on that waits for WHAT (+DMA-VBLANK+, +DMA-HBLANK+, +DMA-SPECIAL+: the video capture, or a
   sound FIFO's request: +DMA-FIFO-A+, +DMA-FIFO-B+) runs"
  (declare (type u8 what))
  (dotimes (ch 4)
    (let ((c (aref *dma-control* ch)))
      (when (logbitp 15 c)
        (let ((timing (dma-timing c)) (target (logand (aref *dma-at-dst* ch) #x0FFFFFFC)))
          (declare (type u32 timing target))
          (cond ((and (< what 3) (= timing what)) (dma-run ch 0))
                ((and (= what +dma-special+) (= ch 3) (= timing 3)) (dma-run ch 0))
                ((and (>= what 4) (or (= ch 1) (= ch 2)) (= timing 3)
                      (= target (if (= what +dma-fifo-a+) #x040000A0 #x040000A4)))
                 (dma-run ch 1)))))))
  nil)

(defun dma-video-stop ()
  "line 162: the video capture ends, DMA3 off"
  (when (= (dma-timing (aref *dma-control* 3)) 3)
    (setf (aref *dma-control* 3) (logand (aref *dma-control* 3) #x7FFF)))
  nil)

(defun dma-reset ()
  (dotimes (ch 4)
    (setf (aref *dma-src* ch) 0 (aref *dma-dst* ch) 0 (aref *dma-at-src* ch) 0 (aref *dma-at-dst* ch) 0
          (aref *dma-left* ch) 0 (aref *dma-latch* ch) 0 (aref *dma-count* ch) 0 (aref *dma-control* ch) 0))
  (setq *dma-units* 0)
  nil)
