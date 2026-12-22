;;;; arm7cpu.lisp - the ARM7 run from its own program: its state, its clock beside the ARM9's, its steps.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2016-2026 melonDS team
;;;;
;;;; A card whose ARM9 program carries no SDK's module parameters (homebrew,
;;;; with calico's or libnds' ARM7 program) has its ARM7 program run, as the
;;;; PS2's IOP runs beside its EE (src/sys/ps2/iopcpu.lisp): *ARM7* is a second
;;;; AArch32 state, run on the build's second AArch32 model, arm7tdmi (ARMv4T:
;;;; ARM-STEP-OF, src/isa/a32/exec.lisp), its accesses go through its own map while it runs
;;;; (bus7.lisp, *ARM7-BUS* 1), and its interrupt controller and timers are
;;;; the board's second CPU's (src/sys/gbads/board.lisp, timers.lisp). A card
;;;; with the SDK's ARM7 program keeps the HLE ARM7 (arm7/) in its place.
;;;;
;;;; Its clock: the ARM7 runs at the bus clock, here an instruction a bus
;;;; cycle (its memories' wait states are not described) *(unverified)*. The
;;;; board's loop (src/sys/gbads/cpu.lisp) runs the ARM9 at most +BOARD-SLICE+
;;;; bus cycles, then the ARM7 up to the ARM9's time (BOARD-RUN-OTHERS).
;;;; Halted (HALTCNT, the BIOS's waits), it waits for IE AND IF, whatever IME
;;;; says. Its vectors are at 0, in the BIOS7, which is no code here: a pc
;;;; below 4000h is the HLE BIOS7's (bios/bios7.lisp, BIOS7-CALL).
;;;;
;;;; Sleep (HALTCNT's mode 3; [MELONDS] src/NDS.cpp's EnterSleepMode, SetIRQ
;;;; and RunFrame): the whole board stops, not the ARM7 alone. *CYCLES* stays,
;;;; so neither CPU runs, no timer counts, no line of the display passes and
;;;; no sample is mixed; frames still pass, a frame's time each, the screens
;;;; keeping what they held, and the RTC goes on. An interrupt raised for the
;;;; ARM7 whose bit its IE has wakes it, whatever IME says; one that was in IF
;;;; before the sleep does not. The frame then goes on where it stopped, the
;;;; ARM7 after its write.

(in-package :sys.nds)

(defmacro gr7 (n) "register N of the ARM7" `(aref (arm-r *arm7*) ,n))

;; the HLE BIOS7 (bios/bios7.lisp defines it again)
(declaim (notinline bios7-call))
(defun bios7-call (pc)
  (declare (type u32 pc))
  (when (once 2) (say 0 "nds: the ARM7 reached its BIOS at " (hex pc 8) ", and this build has no BIOS (hle off)"))
  nil)

(defun arm7-say-stop ()
  "the ARM7 raised an exception the machine does not take: what, where, its registers"
  (let* ((c *arm7*) (pc (arm-pc c)) (thumb (logbitp 5 (arm-cpsr c))))
    (host-write-string "nds: the ARM7 stopped: exception ")
    (host-write-udec (arm-exc c))
    (host-write-string (if thumb " at (thumb) " " at (arm) "))
    (say 0 (hex pc 8) ": " (hex (if thumb (bus7-read 16 pc) (bus7-read 32 pc)) 8) " after " (udec *arm7-insns*)
         " instructions")
    (host-write-string "arm7:")
    (dotimes (i 15) (host-write-string " r") (host-write-udec i) (host-write-string "=") (host-write-hex (gr7 i) 8))
    (host-write-string " cpsr=") (host-write-hex (arm-cpsr c) 8)
    (host-newline))
  nil)

(defun arm7-step ()
  "one instruction of the ARM7, or its BIOS's code at a pc below 4000h"
  (let* ((c *arm7*) (pc (arm-pc c)))
    (setq *arm7-insns* (+ *arm7-insns* 1))
    (if (build-case (:services (< pc #x4000)) (t nil))
        (unless (bios7-call pc)
          (say 0 "nds: the ARM7 is in its BIOS at " (hex pc 8) " (lr " (hex (gr7 14) 8) "), which runs no code there")
          (setq *board-stop* 3))
        (progn
          (arm-step-of arm7tdmi c)
          (unless (= (arm-exc c) 0)
            (if (= (arm-exc c) +exc-syscall+)
                (arm-take-exception c)
                (progn (arm7-say-stop) (setq *board-stop* 3)))))))
  nil)

(defun board-run-others ()
  "the ARM7 up to the ARM9's time: its interrupts taken, halted until IE AND IF. While it runs it is the board's
   running CPU (*RUNNING-CPU* 1): the board's BIOS code (src/sys/gbads) works on its state, its interrupts"
  (when (= *arm7-lle* 1)
    (let ((c *arm7*))
      (board-cpu-switch 1)
      (setq *arm7-bus* 1)
      (loop while (and (< *arm7-cycles* *cycles*) (= *board-stop* 0) (= *board-asleep* 0))
            do (cond ((= *arm7-halted* 1)
                      (if (/= (logand *ie* *if*) 0) (setq *arm7-halted* 0) (setq *arm7-cycles* *cycles*)))
                     ((irq-taken-p c) nil)
                     (t (arm7-step) (setq *arm7-cycles* (+ *arm7-cycles* 1)))))
      (setq *arm7-bus* 0)
      (board-cpu-switch 0)))
  nil)

(defun board-sleep ()
  "a frame's time asleep: the RTC's, and the frame counted unless it woke the board, which then ends the frame it
   slept in"
  (rtc-sleep +frame-cycles+)
  (when (= *board-asleep* 1)
    ;; no vertical blank comes: a save written just before
    (saves-flush)
    (nds-gpu-show)
    (setq *frames* (+ *frames* 1) *frame-done* 1))
  nil)

(defun arm7-boot (entry)
  "the ARM7 at its program's ENTRY as the firmware leaves it: system mode, its stacks in its WRAM (GBATEK \"DS
   Memory Map\" *(unverified)*: supervisor 0380FFDCh, IRQ 0380FFB0h, system 0380FF00h)"
  (declare (type u32 entry))
  (setq *arm7-cycles* *cycles* *arm7-insns* 0 *arm7-halted* 0 *arm7-bus* 0)
  (let ((c *arm7*))
    (arm-reset c)
    (dotimes (i 15) (setf (aref (arm-r c) i) 0))
    (setf (arm-vbase c) 0)
    (arm-set-mode-r13 c +mode-irq+ #x0380FFB0)
    (arm-set-mode-r13 c +mode-svc+ #x0380FFDC)
    (arm-write-cpsr c #x1F)
    (setf (arm-exc c) 0 (arm-irq-line c) 0 (arm-fiq-line c) 0 (arm-halted c) 0)
    (setf (aref (arm-r c) 13) #x0380FF00 (aref (arm-r c) 12) entry (aref (arm-r c) 14) entry)
    (setf (arm-pc c) (logand entry #xFFFFFFFE)))
  nil)
