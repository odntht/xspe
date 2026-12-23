;;;; loop.lisp - Midway 8080 power-on reset and dual raster IM 0 interrupt (RST 1 / RST 2) loop.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.midway8080)

(defun mw-power-on (&optional (clear-ram 1))
  "reset CPU (IM 0, PC 0000h), 1 KiB Work RAM, 7 KiB VRAM, barrel shifter and sound latches"
  (declare (type u8 clear-ram))
  (setq *cycles* 0 *insns* 0 *frames* 0 *mw-stop* 0 *frame-done* 0
        *scanline* 0 *line-cycles* 0)
  (when (= clear-ram 1)
    (dotimes (i #x2000) (mem-write 8 (+ +ram+ i) 0)))
  (mw-latch-picture)
  (mw-io-power-on)
  (mw-audio-power-on)
  (z80-reset *cpu*)
  ;; IM 0 is default after z80-reset; PC = 0000h, SP = 2400h
  (setf (z80-pc *cpu*) 0
        (z80-sp *cpu*) #x2400
        (z80-im *cpu*) 0)
  nil)

(defun mw-advance-line ()
  "advance scanline counter, assert RST 1 (line 96) / RST 2 (line 224) and keep the picture at VBlank"
  (setq *scanline* (+ *scanline* 1))
  (cond
    ((= *scanline* +irq-mid-line+)
     ;; Mid-screen interrupt: IM 0 RST 1 (opcode CFh -> vector 0008h)
     (setf (z80-ivec *cpu*) #xCF (z80-irq *cpu*) 1))
    ((= *scanline* +irq-vbl-line+)
     ;; End-of-screen VBlank interrupt: keep the picture and assert IM 0 RST 2 (opcode D7h -> vector 0010h)
     (mw-latch-picture)
     (setf (z80-ivec *cpu*) #xD7 (z80-irq *cpu*) 1))
    ((>= *scanline* +lines-per-frame+)
     (setq *scanline* 0
           *frames* (wrap 64 (+ *frames* 1))
           *frame-done* 1)
     (mw-frame))
    (t nil))
  nil)

(defun mw-step (cpu)
  "execute one instruction (or a recompiled block), acknowledge pulsed IM 0 IRQ, advance audio and scanlines"
  (declare (type z80 cpu))
  (let* ((was-irq (z80-irq cpu))
         (was-iff (z80-iff1 cpu))
         (budget (if (> +cycles-per-line+ *line-cycles*) (- +cycles-per-line+ *line-cycles*) 0))
         (room (cond ((= *insn-limit* 0) 0)
                     ((> *insn-limit* *insns*)
                      (let ((left (- *insn-limit* *insns*)))
                        (declare (type u64 left))
                        (if (> left 64) 64 (wrap 32 left))))
                     (t 1)))
         (dt (z80-step-block-dt cpu budget room)))
    (declare (type u8 was-irq was-iff) (type u32 budget room dt))
    ;; Clear pulsed raster IRQ once acknowledged (IFF1 transitions 1->0)
    (when (and (= was-irq 1) (= was-iff 1) (= (z80-iff1 cpu) 0))
      (setf (z80-irq cpu) 0))
    (setq *insns* (wrap 64 (+ *insns* *z80-last-ran*))
          *cycles* (wrap 64 (+ *cycles* dt))
          *line-cycles* (wrap 16 (+ *line-cycles* dt)))
    (mw-audio-advance dt)
    (loop while (>= *line-cycles* +cycles-per-line+) do
      (setq *line-cycles* (- *line-cycles* +cycles-per-line+))
      (mw-advance-line)))
  nil)

(defun mw-run ()
  "run until a frame completes or a limit is reached"
  (let ((cpu *cpu*))
    (declare (type z80 cpu))
    (mw-pad-set 0 (logand (host-pad-state 0) #xFFFF))
    (mw-pad-set 1 (logand (host-pad-state 1) #xFFFF))
    (run-until-frame-end (*mw-stop* *frame-done* *insns* *insn-limit* *frames* *frame-limit*)
        (mw-step cpu)))
  nil)
