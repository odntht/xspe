;;;; nvrmsw.lisp - who draws a machine's pictures on Linux NVIDIA RM (XSPE_GPU=nvrm): the CPU, all of them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The shared software rasterizer (swraster.lisp) takes the machine's clears, draws and flips. It keeps a target as
;;;; its own surface in the CPU's memory from the first clear or draw until it is written back, and none of its
;;;; PRESENT-SW-GPU-* hooks is defined again here: the CPU owns every target all the time, the card none, and nothing is
;;;; copied between them. A clear on the card alone would need the surface sent there and back for the next draw.
;;;; So a machine without the device, or whose device is refused, draws the same pictures: only its compute is missing.
;;;; The card's fill, blit and triangle programs (nvframe.lisp) are run by the tests alone. A card that is to draw
;;;; defines those hooks here, as a8raster.lisp does, and then has to say for each surface whose copy is the right one.

(in-package :present)

(declaim (notinline present-nv-sw-status))
(defun present-nv-sw-status ()
  "The rasterizer's counts when the presenter closes, where a machine drew with it."
  (when (or (> *sw-clears* 0) (> *sw-draws* 0) (> *sw-skipped* 0))
    (host-write-string "present: nvrm: the machine's draws are the CPU's")
    (host-newline)
    (present-sw-status))
  nil)
