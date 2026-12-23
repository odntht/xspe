;;;; mem.lisp - TRS-80 MC-10 memory map, MC6803 internal ports/RAM/timer & bus hooks.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; MC6803 64 KiB address space:
;;;;   0000h-001Fh  MC6803 internal I/O (Port 1/2 DDR & Data, TCSR 08h, FRC 09h-0Ah, OCR 0Bh-0Ch)
;;;;   0080h-00FFh  128-byte MC6803 internal scratchpad RAM
;;;;   4000h-8FFFh  20 KiB external RAM (4 KiB internal + 16 KiB RAM pack; VRAM at 4000h)
;;;;   9000h-BFFFh  Keyboard matrix read / VDG & 1-bit sound latch write (BFFFh)
;;;;   C000h-FFFFh  8 KiB System ROM (E000h-FFFFh, mirrored at C000h-DFFFh)

(in-package :sys.mc10)

(declaim (type u8 *p1-ddr* *p2-ddr* *p1-data* *p2-data* *tcsr* *tcsr-read* *kbd-cols*)
         (type u16 *timer-cnt* *timer-ocr* *timer-icr*))

(defparameter *p1-ddr* 0)
(defparameter *p2-ddr* 0)
(defparameter *p1-data* #xFF)
(defparameter *p2-data* #xFF)
(defparameter *tcsr* 0)
(defparameter *tcsr-read* 0)
(defparameter *kbd-cols* #xFF)
(defparameter *timer-cnt* 0)
(defparameter *timer-ocr* #xFFFF)
(defparameter *timer-icr* 0)

(defun mc10-mem-power-on ()
  (setq *p1-ddr* 0 *p2-ddr* 0 *p1-data* #xFF *p2-data* #xFF
        *tcsr* 0 *tcsr-read* 0 *kbd-cols* #xFF
        *timer-cnt* 0 *timer-ocr* #xFFFF *timer-icr* 0
        *vdg-latch* 0 *sound-bit* 0)
  nil)

(defun mc10-update-irqs ()
  (setf (m6800-ocf *cpu*) (if (and (logbitp 6 *tcsr*) (logbitp 3 *tcsr*)) 1 0)
        (m6800-tof *cpu*) (if (and (logbitp 5 *tcsr*) (logbitp 2 *tcsr*)) 1 0)
        (m6800-icf *cpu*) (if (and (logbitp 7 *tcsr*) (logbitp 4 *tcsr*)) 1 0))
  nil)

(defun mc10-timer-advance (dt)
  "advance MC6803 16-bit free-running counter by DT cycles and check OCR/TOF"
  (declare (type u32 dt))
  (let* ((old *timer-cnt*)
         (sum (+ (the u32 old) dt))
         (new (logand sum #xFFFF)))
    (declare (type u16 old new) (type u32 sum))
    ;; Check Output Compare match (OCR crossed in (old, old+dt])
    (let ((ocr *timer-ocr*))
      (declare (type u16 ocr))
      (when (or (and (< old ocr) (>= sum ocr))
                (and (>= sum #x10000) (<= ocr new)))
        (setq *tcsr* (logior *tcsr* #x40)))) ; OCF
    (when (>= sum #x10000)
      (setq *tcsr* (logior *tcsr* #x20)))   ; TOF
    (setq *timer-cnt* new)
    (mc10-update-irqs))
  nil)

(defun mc10-read8 (addr)
  (declare (type u16 addr))
  (cond
    ((< addr #x0020)
     (case addr
       (#x00 *p1-ddr*)
       (#x01 *p2-ddr*)
       (#x02 *p1-data*)
       (#x03 *p2-data*)
       (#x08 (setq *tcsr-read* 1) *tcsr*)
       (#x09
        (when (= *tcsr-read* 1)
          (setq *tcsr* (logand *tcsr* #xDF) *tcsr-read* 0)
          (mc10-update-irqs))
        (ash *timer-cnt* -8))
       (#x0A (logand *timer-cnt* #xFF))
       (#x0B (ash *timer-ocr* -8))
       (#x0C (logand *timer-ocr* #xFF))
       (#x0D (ash *timer-icr* -8))
       (#x0E (logand *timer-icr* #xFF))
       (t #xFF)))
    ((and (>= addr #x0080) (<= addr #x00FF))
     (mem-read 8 (+ +iram+ (- addr #x0080))))
    ((and (>= addr #x4000) (< addr #x9000))
     (mem-read 8 (+ +ram+ (- addr #x4000))))
    ((and (>= addr #x9000) (< addr #xC000))
     *kbd-cols*)
    ((>= addr #xC000)
     (mem-read 8 (+ +rom+ (logand addr #x1FFF))))
    (t #xFF)))

(defun mc10-write8 (addr v)
  (declare (type u16 addr) (type u8 v))
  (cond
    ((< addr #x0020)
     (case addr
       (#x00 (setq *p1-ddr* v))
       (#x01 (setq *p2-ddr* v))
       (#x02 (setq *p1-data* v))
       (#x03 (setq *p2-data* v))
       (#x08
        ;; Bits 7..5 are read-only status flags; bits 4..0 are writable control
        (setq *tcsr* (logior (logand *tcsr* #xE0) (logand v #x1F)))
        (mc10-update-irqs))
       (#x09 (setq *timer-cnt* #xFFF8)) ; writing FRC resets counter to FFF8h on MC6803
       (#x0B
        (setq *timer-ocr* (logior (ash v 8) (logand *timer-ocr* #xFF)))
        (when (= *tcsr-read* 1)
          (setq *tcsr* (logand *tcsr* #xBF) *tcsr-read* 0)
          (mc10-update-irqs)))
       (#x0C
        (setq *timer-ocr* (logior (logand *timer-ocr* #xFF00) v))
        (when (= *tcsr-read* 1)
          (setq *tcsr* (logand *tcsr* #xBF) *tcsr-read* 0)
          (mc10-update-irqs)))
       (t nil)))
    ((and (>= addr #x0080) (<= addr #x00FF))
     (mem-write 8 (+ +iram+ (- addr #x0080)) v))
    ((and (>= addr #x4000) (< addr #x9000))
     (mark-picture-page *ram-marks* 512 (- addr #x4000))
     (mem-write 8 (+ +ram+ (- addr #x4000)) v))
    ((and (>= addr #x9000) (< addr #xC000))
     (setq *vdg-latch* v
           *sound-bit* (if (logbitp 7 v) 1 0)))
    (t nil))
  nil)

;;; ---- MC6800/MC6803 bus callbacks (redefining src/isa/m6800/bus.lisp) --------------------------

(defun isa.m6800::m6800-bus-read8 (a)
  (declare (type u16 a))
  (mc10-read8 a))

(defun isa.m6800::m6800-bus-write8 (a v)
  (declare (type u16 a) (type u8 v))
  (mc10-write8 a v)
  nil)
