;;;; psg.lisp - the Mega Drive's PSG: the shared device (src/dev/audio/sn76489, model segapsg) on the machine's clock.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [GENSOFT] "PSG": integrated in the 315-5313 VDP, clocked at master clock
;;;; / 15 / 16 (240 master clocks per PSG tick).

(in-package :sys.md)

(defconstant +psg-clocks+ 240)          ; master clocks per PSG tick (15 * 16)

(defun psg-write (v)
  "write byte V to the PSG port (C00011h / Z80 7F11h)"
  (declare (type u8 v))
  (audio-catch-up)
  (sn-write v))
