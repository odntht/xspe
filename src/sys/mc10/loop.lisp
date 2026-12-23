;;;; loop.lisp - TRS-80 MC-10 power-on reset, MC6803 timer/OCF IRQ & MC6847 frame loop.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.mc10)

(defun mc10-power-on (&optional (clear-ram 1))
  (declare (type u8 clear-ram))
  (setq *cycles* 0 *insns* 0 *frames* 0 *mc10-stop* 0 *frame-done* 0
        *scanline* 0 *line-cycles* 0)
  (dotimes (i 128) (mem-write 8 (+ +iram+ i) 0))
  (when (= clear-ram 1)
    (dotimes (i #x5000) (mem-write 8 (+ +ram+ i) 0)))
  (mc10-mem-power-on)
  (mc10-audio-power-on)
  (when (= *rom-size* 0)
    (mc10-install-default-rom))
  (m6800-reset *cpu*)
  (mc10-line 0)
  nil)

(defun mc10-advance (dt)
  (declare (type u32 dt))
  (setq *cycles* (wrap 64 (+ *cycles* dt))
        *line-cycles* (+ *line-cycles* dt))
  (mc10-timer-advance dt)
  (mc10-audio-advance dt)
  (loop while (>= *line-cycles* +cycles-per-line+) do
    (setq *line-cycles* (- *line-cycles* +cycles-per-line+)
          *scanline* (+ *scanline* 1))
    (when (>= *scanline* +lines-per-frame+)
      (setq *scanline* 0
            *frames* (wrap 64 (+ *frames* 1))
            *frame-done* 1)
      (mc10-frame))
    (when (< *scanline* +screen-h+) (mc10-line *scanline*)))
  nil)

(defun mc10-step (cpu)
  (declare (type m6800 cpu))
  (let ((c0 (m6800-cycles cpu)))
    (declare (type u64 c0))
    (m6800-step cpu)
    (setq *insns* (wrap 64 (+ *insns* 1)))
    (let ((dt (the u32 (- (m6800-cycles cpu) c0))))
      (declare (type u32 dt))
      (when (> dt 0) (mc10-advance dt))))
  nil)

(defun mc10-run ()
  (let ((cpu *cpu*))
    (declare (type m6800 cpu))
    (run-until-frame-end (*mc10-stop* *frame-done* *insns* *insn-limit* *frames* *frame-limit*)
        (progn
          (mc10-step cpu)
          (when (/= (m6800-exc cpu) 0)
            (say 0 "run: the 6803 stopped at $" (hex (m6800-pc cpu) 4) ": opcode $" (hex (m6800-refused cpu) 2))
            (setq *mc10-stop* 2)
            (return)))))
  nil)
