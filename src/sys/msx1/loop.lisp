;;;; loop.lisp - MSX1 power-on reset and NTSC scanline / VBlank IRQ run loop.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.msx1)

(defun msx1-power-on (&optional (clear-ram 1))
  "reset Z80, TMS9918A, AY-3-8910, i8255 PPI and slot configuration"
  (declare (type u8 clear-ram))
  (setq *cycles* 0 *insns* 0 *frames* 0 *msx1-stop* 0 *frame-done* 0
        *scanline* 0 *line-cycles* 0)
  (when (= clear-ram 1)
    (dotimes (i #x10000) (mem-write 8 (+ +ram+ i) 0)))
  (tms-reset)
  (ppi-reset)
  (msx1-audio-power-on)
  (msx1-io-power-on)
  ;; Standard MSX PPI mode: Port A out, Port B in, Port C out (82h)
  (ppi-write 3 #x82)
  (z80-reset *cpu*)
  (if (> *bios-size* 0)
      ;; Full BIOS boot: all 4 pages in Slot 0, PC = 0000h
      (ppi-write 0 #x00)
      ;; Standalone cartridge boot:
      ;;   Page 0 (0000h-3FFFh) = Slot 3 (RAM with minimal IM1/BIOS stubs)
      ;;   Page 1 (4000h-7FFFh) = Slot 1 (Cartridge ROM)
      ;;   Page 2 (8000h-BFFFh) = Slot 1 if cart > 16 KiB else Slot 3 (RAM)
      ;;   Page 3 (C000h-FFFFh) = Slot 3 (Main RAM)
      (let ((slot-cfg (if (> *cart-size* #x4000) #xD7 #xF7)))
        (declare (type u8 slot-cfg))
        (ppi-write 0 slot-cfg)
        ;; Default IM1 handler at 0038h: JP FD9Fh; default FD9Fh: EI; RET
        (mem-write 8 (+ +ram+ #x0038) #xC3)
        (mem-write 8 (+ +ram+ #x0039) #x9F)
        (mem-write 8 (+ +ram+ #x003A) #xFD)
        (mem-write 8 (+ +ram+ #xFD9F) #xFB) ; EI
        (mem-write 8 (+ +ram+ #xFDA0) #xC9) ; RET
        (setf (z80-pc *cpu*) *cart-entry*
              (z80-sp *cpu*) #xF380
              (z80-im *cpu*) 1)))
  nil)

(defun msx1-advance-line ()
  "render current scanline, trigger VBlank at line 192, wrap frame at line 262"
  (when (< *scanline* +screen-h+)
    (tms-line *scanline*))
  (setq *scanline* (+ *scanline* 1))
  (when (= *scanline* +screen-h+)
    (tms-vblank)
    (msx1-update-irq))
  (when (>= *scanline* +lines-per-frame+)
    (setq *scanline* 0
          *frames* (wrap 64 (+ *frames* 1))
          *frame-done* 1)
    (msx1-frame))
  nil)

(defun msx1-step (cpu)
  "execute one Z80 instruction (or a recompiled block) and advance audio and TMS9918A scanlines"
  (declare (type z80 cpu))
  (let* ((budget (if (> +cycles-per-line+ *line-cycles*) (- +cycles-per-line+ *line-cycles*) 0))
         (room (cond ((= *insn-limit* 0) 0)
                     ((> *insn-limit* *insns*)
                      (let ((left (- *insn-limit* *insns*)))
                        (declare (type u64 left))
                        (if (> left 64) 64 (wrap 32 left))))
                     (t 1)))
         (dt (z80-step-block-dt cpu budget room)))
    (declare (type u32 budget room dt))
    (setq *insns* (wrap 64 (+ *insns* *z80-last-ran*))
          *cycles* (wrap 64 (+ *cycles* dt))
          *line-cycles* (wrap 16 (+ *line-cycles* dt)))
    (msx1-audio-advance dt)
    (loop while (>= *line-cycles* +cycles-per-line+) do
      (setq *line-cycles* (- *line-cycles* +cycles-per-line+))
      (msx1-advance-line)))
  nil)

(defun msx1-run ()
  "run until a frame completes or a limit is reached"
  (let ((cpu *cpu*))
    (declare (type z80 cpu))
    (msx1-pad-set 0 (logand (host-pad-state 0) #xFFFF))
    (msx1-pad-set 1 (logand (host-pad-state 1) #xFFFF))
    (run-until-frame-end (*msx1-stop* *frame-done* *insns* *insn-limit* *frames* *frame-limit*)
        (z80-step-or-fault cpu (msx1-step cpu) *msx1-stop*)))
  nil)
