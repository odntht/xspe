;;;; rdplines.lisp - the machine's RDP draws its pixels in lines (src/isa/rdp/line.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; In the kit alone, after the loops that its build writes (XSPE_MACHINE_LOOPS). Where a card has the drawing (WITH-PAIR, state.lisp),
;;;; what it refuses is drawn here, and it has to hear of each halfword that changes (PAIR-WRITTEN), which the rules do not say:
;;;; SHADE-PIXEL draws then.

(in-package :isa.rdp)

(defun draw-pixels (rdp y base top rx flip scdiff)
  "the pixels BASE to TOP of row Y (raster.lisp), of the machine's one RDP"
  (declare (type rdp rdp) (type s32 y rx) (type s64 base top) (type boolean flip) (type (unsigned-byte 12) scdiff) (ignorable rdp))
  (with-pair rdp
    (shade-span rdp y base top rx flip scdiff)
    (line-span sys.n64::*rdp* y base top rx flip scdiff)))

(defun draw-pixels-end (rdp)
  "the primitive has no more pixels"
  (declare (type rdp rdp) (ignore rdp))
  (line-end sys.n64::*rdp*))
