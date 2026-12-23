;;;; loop.lisp - TI-99/4A power-on reset, TMS9918A scanline/VBlank IRQ scheduler & frame loop.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.ti99)

(defun ti99-power-on (&optional (clear-ram 1))
  (declare (type u8 clear-ram))
  (setq *cycles* 0 *insns* 0 *frames* 0 *ti99-stop* 0 *frame-done* 0
        *scanline* 0 *line-cycles* 0)
  (when (= clear-ram 1)
    (dotimes (i #x2000) (mem-write 8 (+ +low-ram+ i) 0))
    (dotimes (i 256) (mem-write 8 (+ +scratch-ram+ i) 0))
    (dotimes (i #x6000) (mem-write 8 (+ +high-ram+ i) 0)))
  (ti99-mem-power-on)
  (tms-reset)
  (ti99-audio-power-on)
  (tms9900-reset *cpu*)
  nil)

(defun ti99-advance (dt)
  (declare (type u32 dt))
  (setq *cycles* (wrap 64 (+ *cycles* dt))
        *line-cycles* (+ *line-cycles* dt))
  (ti99-audio-advance dt)
  (loop while (>= *line-cycles* +cycles-per-line+) do
    (setq *line-cycles* (- *line-cycles* +cycles-per-line+))
    (when (< *scanline* +screen-h+)
      (tms-line *scanline*))
    (setq *scanline* (+ *scanline* 1))
    (when (= *scanline* +screen-h+)
      (tms-vblank)
      (when (and (/= (tms-irq-p) 0) (/= *vdp-irq-en* 0))
        (tms9900-irq *cpu* 1)))
    (when (>= *scanline* +lines-per-frame+)
      (setq *scanline* 0
            *frames* (wrap 64 (+ *frames* 1))
            *frame-done* 1)
      (ti99-frame)))
  nil)

(defun ti99-step (cpu)
  (declare (type tms9900 cpu))
  (let ((dt (tms9900-step cpu)))
    (declare (type u32 dt))
    (setq *insns* (wrap 64 (+ *insns* 1)))
    (ti99-advance (max 1 dt)))
  nil)

(defun ti99-run ()
  (let ((cpu *cpu*))
    (declare (type tms9900 cpu))
    (run-until-frame-end (*ti99-stop* *frame-done* *insns* *insn-limit* *frames* *frame-limit*)
        (progn
          (ti99-step cpu)
          (when (/= (tms9900-exc cpu) 0)
            (say 0 "run: the TMS9900 stopped at $" (hex (tms9900-pc cpu) 4))
            (setq *ti99-stop* 2)
            (return)))))
  nil)
