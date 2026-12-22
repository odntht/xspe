;;;; lcd.lisp - the display's timing: lines, the blanks, DISPSTAT, VCOUNT, their interrupts and DMA starts.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A line is 2130 bus cycles, its horizontal blank from cycle 1584; a frame
;;;; is 263 lines, 192 of them visible (params.lisp). As [SCARLETNX-NDS]
;;;; src/nds/board/lcd.c: at a line's horizontal blank DISPSTAT's bit 1 is set,
;;;; its interrupt raised (DISPSTAT bit 4), the channels of the start mode
;;;; "horizontal blank" run on a visible line, and the GPU's NDS-GPU-LINE is
;;;; called (every line, the brief's interface). At the next line's start
;;;; VCOUNT counts on; DISPSTAT's bit 2 says whether it matches the line DISPSTAT
;;;; bits 8-15 and 7 name, with its interrupt (bit 5); the channels of the
;;;; start mode "line start" run on lines 2 to 193 and those of the main
;;;; memory display on the visible lines; the ARM7 sees the line (arm7/). At
;;;; line 192 the vertical blank begins: DISPSTAT's bit 0, NDS-GPU-VBLANK, its
;;;; interrupt (bit 3), the channels of "vertical blank" (the ARM7's too,
;;;; dma7.lisp), and the frame is whole; bit 0 goes at line 262. VCOUNT is read only here (GBATEK
;;;; "DS Display Status" *(unverified)*: written, it moves the count; not
;;;; described yet).

(in-package :sys.nds)

(declaim (type u16 *dispstat* *vcount*) (type u8 *in-hblank*) (type u64 *line-start*))
(defparameter *dispstat* 0)
(defparameter *vcount* 0)
(defparameter *in-hblank* 0)
(defparameter *line-start* 0)            ; the cycle the line began at

(defun lcd-reset ()
  (setq *dispstat* 0 *dispstat7* 0 *vcount* 0 *in-hblank* 0 *line-start* *cycles*)
  (board-schedule +ev-lcd+ (+ *line-start* +hblank-cycle+))
  nil)

(defun dispstat-write (v mask)
  "DISPSTAT written: its interrupt enables and VCOUNT's match line (bits 3-5, 7-15), the flags are read only"
  (declare (type u16 v mask))
  (let ((m (logand mask #xFFB8)))
    (setq *dispstat* (logior (logand *dispstat* (lognot m)) (logand v m))))
  nil)

(defun dispstat7-read ()
  "the ARM7's DISPSTAT: the blanks' flags the ARM9's, its own match, interrupts and match line"
  (logior (logand *dispstat* 3) (logand *dispstat7* #xFFFC)))

(defun dispstat7-write (v mask)
  (declare (type u16 v mask))
  (let ((m (logand mask #xFFB8)))
    (setq *dispstat7* (logior (logand *dispstat7* (lognot m)) (logand v m))))
  nil)

(defun line-begins ()
  "a line begins: VCOUNT's match, the DMA starts, the ARM7's line, the vertical blank"
  (let ((line *vcount*) (match (logior (ash *dispstat* -8) (ash (logand *dispstat* #x80) 1))))
    (if (= line match)
        (progn (setq *dispstat* (logior *dispstat* 4))
               (when (logbitp 5 *dispstat*) (board-irq-raise +irq-vcount+)))
        (setq *dispstat* (logand *dispstat* (lognot 4))))
    ;; an ARM7 that runs its program: its own match and interrupts
    (when (= *arm7-lle* 1)
      (if (= line (logior (ash *dispstat7* -8) (ash (logand *dispstat7* #x80) 1)))
          (progn (setq *dispstat7* (logior *dispstat7* 4))
                 (when (logbitp 5 *dispstat7*) (board-irq-raise-cpu 1 +irq-vcount+)))
          (setq *dispstat7* (logand *dispstat7* (lognot 4))))
      (when (and (= line +screen-lines+) (logbitp 3 *dispstat7*)) (board-irq-raise-cpu 1 +irq-vblank+)))
    (when (and (>= line 2) (< line 194)) (dma-trigger +dma-line+))
    (when (< line +screen-lines+) (dma-trigger +dma-display+))
    (when (= *arm7-lle* 0) (arm7-line line))
    (when (= line +screen-lines+) (saves-flush))
    (cond ((= line +screen-lines+)
           (setq *dispstat* (logior *dispstat* 1))
           (nds-gpu-vblank)
           (when (logbitp 3 *dispstat*) (board-irq-raise +irq-vblank+))
           (dma-trigger +dma-vblank+)
           (dma7-vblank)
           (spu-run)
           (setq *frames* (+ *frames* 1) *frame-done* 1))
          ((= line (- +frame-lines+ 1))
           (setq *dispstat* (logand *dispstat* (lognot 1))))))
  nil)

(defun lcd-event ()
  "the line's horizontal blank, or its end"
  (if (= *in-hblank* 0)
      (let ((line *vcount*))
        (setq *in-hblank* 1 *dispstat* (logior *dispstat* 2))
        (nds-gpu-line line)
        (when (< line +screen-lines+) (dma-trigger +dma-hblank+))
        (when (logbitp 4 *dispstat*) (board-irq-raise +irq-hblank+))
        (when (and (= *arm7-lle* 1) (logbitp 4 *dispstat7*)) (board-irq-raise-cpu 1 +irq-hblank+))
        ;; a geometry FIFO channel takes the room the FIFO made
        (dma-trigger +dma-gxfifo+)
        (board-schedule +ev-lcd+ (+ *line-start* +line-cycles+)))
      (progn
        (setq *in-hblank* 0 *dispstat* (logand *dispstat* (lognot 2))
              *line-start* (+ *line-start* +line-cycles+)
              *vcount* (if (>= (+ *vcount* 1) +frame-lines+) 0 (+ *vcount* 1)))
        (board-schedule +ev-lcd+ (+ *line-start* +hblank-cycle+))
        (line-begins)))
  nil)
