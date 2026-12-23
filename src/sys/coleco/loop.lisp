;;;; loop.lisp - ColecoVision power-on reset and NTSC scanline / VBlank NMI run loop.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.coleco)

(defun coleco-install-stub-bios ()
  "install minimal ColecoVision reset/RST/NMI vector trampoline into BIOS slot when no external BIOS is loaded"
  (dotimes (i #x2000) (mem-write 8 (+ +bios+ i) #xC9)) ; RET fill
  ;; 0000h: LD SP, 73B9h; JP *cart-entry*
  (mem-write 8 (+ +bios+ #x0000) #x31)
  (mem-write 8 (+ +bios+ #x0001) #xB9)
  (mem-write 8 (+ +bios+ #x0002) #x73)
  (mem-write 8 (+ +bios+ #x0003) #xC3)
  (mem-write 8 (+ +bios+ #x0004) (logand *cart-entry* #xFF))
  (mem-write 8 (+ +bios+ #x0005) (ash *cart-entry* -8))
  ;; Standard ColecoVision RST forwarding vectors to cartridge header (800Ch..801Eh)
  (dotimes (i 7)
    (let ((a (+ #x08 (* i 8)))
          (dst (+ #x0C (* i 3))))
      (declare (type u16 a dst))
      (mem-write 8 (+ +bios+ a) #xC3)
      (mem-write 8 (+ +bios+ a 1) dst)
      (mem-write 8 (+ +bios+ a 2) #x80)))
  ;; 0066h NMI trampoline: JP 8021h (standard ColecoVision cartridge NMI vector)
  (mem-write 8 (+ +bios+ #x0066) #xC3)
  (mem-write 8 (+ +bios+ #x0067) #x21)
  (mem-write 8 (+ +bios+ #x0068) #x80)
  nil)

(defun coleco-power-on (&optional (clear-ram 1))
  "reset Z80, TMS9918A, SN76489, controllers and 1 KiB Work RAM"
  (declare (type u8 clear-ram))
  (setq *cycles* 0 *insns* 0 *frames* 0 *coleco-stop* 0 *frame-done* 0
        *scanline* 0 *line-cycles* 0)
  (when (= clear-ram 1)
    (dotimes (i #x400) (mem-write 8 (+ +ram+ i) 0)))
  (when (= *bios-size* 0)
    (coleco-install-stub-bios))
  (tms-reset)
  (coleco-audio-power-on)
  (coleco-io-power-on)
  (z80-reset *cpu*)
  (setf (z80-pc *cpu*) 0
        (z80-sp *cpu*) #x73B9)
  nil)

(defun coleco-advance-line ()
  "render scanline, trigger VBlank NMI at line 192, wrap frame at line 262"
  (when (< *scanline* +screen-h+)
    (tms-line *scanline*))
  (setq *scanline* (+ *scanline* 1))
  (when (= *scanline* +screen-h+)
    (tms-vblank)
    (coleco-update-nmi))
  (when (>= *scanline* +lines-per-frame+)
    (setq *scanline* 0
          *frames* (wrap 64 (+ *frames* 1))
          *frame-done* 1)
    (coleco-frame))
  nil)

(defun coleco-step (cpu)
  "execute one Z80 instruction (or a recompiled block) and advance SN76489 audio and TMS9918A scanlines"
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
    (coleco-audio-advance dt)
    (loop while (>= *line-cycles* +cycles-per-line+) do
      (setq *line-cycles* (- *line-cycles* +cycles-per-line+))
      (coleco-advance-line)))
  nil)

(defun coleco-run ()
  "run until a frame completes or a limit is reached"
  (let ((cpu *cpu*))
    (declare (type z80 cpu))
    (coleco-pad-set 0 (logand (host-pad-state 0) #xFFFF))
    (coleco-pad-set 1 (logand (host-pad-state 1) #xFFFF))
    (run-until-frame-end (*coleco-stop* *frame-done* *insns* *insn-limit* *frames* *frame-limit*)
        (z80-step-or-fault cpu (coleco-step cpu) *coleco-stop*)))
  nil)
