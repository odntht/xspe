;;;; boot.lisp - the Mega Drive at power on.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Power on: the work RAM and the Z80's RAM at 0 (the console's are not; a
;;;; choice), the VDP's registers and memories at 0 with its first line due
;;;; at once, the I/O chip's registers at their power-on values, the YM2612's
;;;; at 0, the Z80 held in reset with its bus free, the battery RAM mapped
;;;; as cart.lisp says; then the 68000's reset: its supervisor stack pointer
;;;; and its PC from the vectors at 0 and 4 [M68000PM] *(unverified)*. No
;;;; boot ROM runs: a console with TMSS shows its licence screen first, from
;;;; its own ROM (not described; this machine is a version 0 console,
;;;; mem.lisp). The reset button is not described.

(in-package :sys.md)

(defun md-power-on ()
  "the console's power switch"
  (setq *now* 0 *insns* 0 *frames* 0 *md-stop* 0 *frame-done* 0
        *z80-busreq* 0 *z80-reset* 1 *said-z80* 0 *said-unmapped* 0 *tmss* 0 *unmapped* 0 *code-dirty* 0)
  (dotimes (k 256) (setf (aref *code-lines* k) 0))
  (dotimes (k #x10000) (mem-write 8 (+ +ram+ k) 0))
  (dotimes (k #x2000) (mem-write 8 (+ +zram+ k) 0))
  (vdp-power-on)
  (io-power-on)
  (sn-reset)
  (ym-power-on)
  (z80-power-on)
  (setf (m68k-irq *cpu*) 0 (m68k-ivec *cpu*) +ivec-autovector+)
  (isa.m68k::m68000-reset *cpu*)
  nil)
