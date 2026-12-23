;;;; gpu.lisp - the DS's display on the board: the 2D engines, the 3D engine, POWCNT1, the two screens' frame.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The glue between the nds board and the display areas: engine A and B
;;;; (src/isa/nds2d) and the 3D engine (src/isa/ndsgx). The board calls:
;;;;
;;;;   (nds-gpu-reset)                     at power on (the state at load is the same)
;;;;   (nds-gpu-io-read width addr)        the display registers: 4000000h-400006Fh (engine A,
;;;;   (nds-gpu-io-write width addr v)     DISP3DCNT at 4000060h), 4001000h-400106Fh (engine B),
;;;;                                       4000304h POWCNT1, 4000320h-40006A3h (the 3D engine,
;;;;                                       GXFIFO, the command ports); ADDR the full address.
;;;;                                       DISPSTAT and VCOUNT (4000004h-4000007h) stay the board's.
;;;;   (nds-gpu-line line)                 at the start of each line's HBlank, line 0-262
;;;;   (nds-gpu-vblank)                    at line 192, after nds-gpu-line 192
;;;;   (nds-gpu-draw textures)             at line 214; TEXTURES 1 when the 3D engine's
;;;;                                       textures or their palettes may have changed
;;;;   (nds-gx-fifo-wants-dma)             0 or 1: DMA start mode "geometry FIFO" may send
;;;;
;;;; and the display calls the board's NDS-VRAM-READ, NDS-VRAM-WRITE,
;;;; NDS-PAL-READ, NDS-OAM-READ and NDS-IRQ-RAISE (bit 21, GXFIFO: raised at
;;;; each line and after each 3D register write while GXSTAT's condition
;;;; holds; [GBATEK] "DS 3D Status" *(unverified)*: the interrupt is a level).
;;;; VBlank, HBlank and VCount IRQs are the board's, with DISPSTAT.
;;;;
;;;; The frame: 256 x 384, the upper screen above the lower; POWCNT1 bit 15
;;;; puts engine A on the upper screen ([GBATEK] "DS Power Control"
;;;; *(unverified)*, as [SCARLETNX-NDSGPU]'s compose.comp). Each line is made
;;;; at its HBlank with the registers as they are then. At the vblank the 3D
;;;; engine swaps and takes its registers, at line 214 it draws its picture,
;;;; which the next frame's lines show, and at the vblank the frame goes to NDS-GPU-SHOW, which the binary defines again over
;;;; the presenter (gpushow.lisp).

(in-package :sys.nds)

(declaim (type isa.ndsgx:gx *nds-gx*) (type isa.nds2d:e2d *nds-ea* *nds-eb*)
         (type (simple-array (unsigned-byte 32) (98304)) *nds-frame*)
         (type u32 *powcnt1*) (type u64 *gpu-frames*))
(defvar *nds-gx* (isa.ndsgx:make-gx))
(defvar *nds-ea* (isa.nds2d:make-e2d))
(defvar *nds-eb* (isa.nds2d:make-e2d :id 1))
(defvar *nds-frame* (make-array 98304 :element-type '(unsigned-byte 32) :initial-element 0))
(defvar *powcnt1* #x820F)                ; as nds-gpu-reset leaves it
(defvar *gpu-frames* 0)

;;; ---- the areas' hooks over the board's memories ----

(defun isa.ndsgx:gx-tex-read (gx width offset)
  (declare (type isa.ndsgx:gx gx) (type u8 width) (type u32 offset) (ignore gx))
  (nds-vram-read width +vram-tex+ offset))

(defun isa.ndsgx:gx-texpal-read (gx width offset)
  (declare (type isa.ndsgx:gx gx) (type u8 width) (type u32 offset) (ignore gx))
  (nds-vram-read width +vram-texpal+ offset))

(defun isa.nds2d:e2d-vram (e width space offset)
  (declare (type isa.nds2d:e2d e) (type u8 width space) (type u32 offset))
  (let ((b (isa.nds2d:e2d-id e)))
    (declare (type u8 b))
    (nds-vram-read width
                   (cond ((= space isa.nds2d:+sp-bg+) (if (= b 0) +vram-bga+ +vram-bgb+))
                         ((= space isa.nds2d:+sp-obj+) (if (= b 0) +vram-obja+ +vram-objb+))
                         ((= space isa.nds2d:+sp-bgext+) (if (= b 0) +vram-bgexta+ +vram-bgextb+))
                         ((= space isa.nds2d:+sp-objext+) (if (= b 0) +vram-objexta+ +vram-objextb+))
                         (t +vram-lcdc+))
                   offset)))

(defun isa.nds2d:e2d-vram-write (e width space offset value)
  (declare (type isa.nds2d:e2d e) (type u8 width space) (type u32 offset value) (ignore e space))
  (nds-vram-write width +vram-lcdc+ offset value))

(defun isa.nds2d:e2d-pal (e width offset)
  (declare (type isa.nds2d:e2d e) (type u8 width) (type u32 offset) (ignore e))
  (nds-pal-read width offset))

(defun isa.nds2d:e2d-oam (e width offset)
  (declare (type isa.nds2d:e2d e) (type u8 width) (type u32 offset) (ignore e))
  (nds-oam-read width offset))

(defun isa.nds2d:e2d-3d (e x y)
  (declare (type isa.nds2d:e2d e) (type u32 x y) (ignore e))
  (isa.ndsgx:gx-line-rgba *nds-gx* x y))

;;; ---- the registers ----

(defun set-powcnt1 (v)
  (declare (type u32 v))
  (setq *powcnt1* (logand v #x820F))
  (setf (isa.ndsgx:gx-powcnt *nds-gx*) (logand v #x0C)
        (isa.nds2d:e2d-on *nds-ea*) (bit-at v 1)
        (isa.nds2d:e2d-on *nds-eb*) (bit-at v 9))
  nil)

(defun gx-irq-check ()
  (when (= (isa.ndsgx:gx-irq-level *nds-gx*) 1) (board-irq-raise 21))
  nil)

(defun nds-gpu-io-read (width addr)
  "a read of WIDTH bits of the display register at ADDR"
  (declare (type u8 width) (type u32 addr))
  (let ((a (logand addr #xFFFFFF)))
    (declare (type u32 a))
    (cond ((and (>= a #x060) (< a #x064)) (isa.ndsgx:gx-io-read *nds-gx* width a))
          ((< a #x070) (isa.nds2d:e2d-io-read *nds-ea* width a))
          ((and (>= a #x1000) (< a #x1070)) (isa.nds2d:e2d-io-read *nds-eb* width (- a #x1000)))
          ((and (>= a #x304) (< a #x308)) (bit-field *powcnt1* (* 8 (- a #x304)) width))
          ((and (>= a #x320) (< a #x6A4)) (isa.ndsgx:gx-io-read *nds-gx* width a))
          (t 0))))

(defun nds-gpu-io-write (width addr value)
  "a write of WIDTH bits of VALUE to the display register at ADDR"
  (declare (type u8 width) (type u32 addr value))
  (let ((a (logand addr #xFFFFFF)))
    (declare (type u32 a))
    (cond ((and (>= a #x060) (< a #x064)) (isa.ndsgx:gx-io-write *nds-gx* width a value))
          ((< a #x070) (isa.nds2d:e2d-io-write *nds-ea* width a value))
          ((and (>= a #x1000) (< a #x1070)) (isa.nds2d:e2d-io-write *nds-eb* width (- a #x1000) value))
          ((= a #x304) (set-powcnt1 (if (= width 32) value (logior (logand *powcnt1* #xFFFF0000) (logand value #xFFFF)))))
          ((= a #x305) (set-powcnt1 (logior (logand *powcnt1* #xFF) (ash (logand value #xFF) 8))))
          ((and (>= a #x320) (< a #x6A4))
           (isa.ndsgx:gx-io-write *nds-gx* width a value)
           (gx-irq-check))))
  nil)

(defun nds-gx-fifo-wants-dma ()
  "1 while a DMA of start mode \"geometry FIFO\" may send (the FIFO less than half full)"
  (isa.ndsgx:gx-wants-dma *nds-gx*))

;;; ---- lines and frames ----

;; --check-bands defines them again (bands.lisp): no direct calls
(declaim (notinline bands-line bands-frame))
(defun bands-line (line) "before LINE is made" (declare (type u32 line) (ignore line)) nil)
(defun bands-frame () "after line 191, before the vertical blank's work" nil)

(defun nds-gpu-line (line)
  "the start of LINE's HBlank (0-262): lines 0-191 made; the frame begun again at 262"
  (declare (type u32 line))
  (when (< line 192)
    (bands-line line)
    (let* ((top-a (bit-at *powcnt1* 15))
           (ra (if (= top-a 1) line (+ line 192))) (rb (if (= top-a 1) (+ line 192) line)))
      (declare (type u32 top-a ra rb))
      (isa.nds2d:e2d-line *nds-ea* line)
      (isa.nds2d:e2d-line *nds-eb* line)
      (dotimes (x 256)
        (setf (aref *nds-frame* (+ (* ra 256) x)) (aref (isa.nds2d:e2d-out *nds-ea*) x)
              (aref *nds-frame* (+ (* rb 256) x)) (aref (isa.nds2d:e2d-out *nds-eb*) x)))))
  (when (= line 262)
    (isa.nds2d:e2d-frame-start *nds-ea*)
    (isa.nds2d:e2d-frame-start *nds-eb*))
  (gx-irq-check)
  nil)

;; the binary defines it again over the presenter (gpushow.lisp): no direct calls
(declaim (notinline nds-gpu-show))
(defun nds-gpu-show ()
  "show *nds-frame*: nothing without a presenter"
  nil)

(defun nds-gpu-vblank ()
  "line 192: the capture done; the 3D engine's swap and registers; the frame shown"
  (bands-frame)
  (isa.nds2d:e2d-vblank *nds-ea*)
  (isa.ndsgx:gx-vblank *nds-gx*)
  (gx-irq-check)
  (setq *gpu-frames* (+ *gpu-frames* 1))
  (nds-gpu-show)
  nil)

(defun nds-gpu-draw (textures)
  "line 214: the 3D engine's picture for the next frame; TEXTURES 1: its textures may have changed"
  (declare (type u8 textures))
  (isa.ndsgx:gx-draw-frame *nds-gx* textures)
  nil)

;; the frame's hash (lib/picture.lisp): both screens, 256 x 384, 6 bits a channel
(define-picture-hash nds-frame-hash (+ 256 (* 65536 384)) (x y) (aref *nds-frame* (+ x (* 256 y))))

(defun nds-gpu-reset ()
  (isa.ndsgx:gx-reset *nds-gx*)
  (isa.nds2d:e2d-reset *nds-ea* 0)
  (isa.nds2d:e2d-reset *nds-eb* 1)
  (set-powcnt1 #x820F)
  (setq *gpu-frames* 0)
  nil)
