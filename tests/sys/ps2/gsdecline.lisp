;;;; gsdecline.lisp - a host to local transfer the device declines marks its pixels newer here (show.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Under --gs gpu and check (src/sys/ps2/show.lisp's GS-TRANSFER-BEGUN) a transfer the device takes
;;;; (GSVK-XFER-BEGIN 0) is the device's; one it declines (src/present/gsvk.lisp's XFER-ALONE-P: two of its
;;;; pixels may share bits) is stored by the reference alone, and its pages must be marked newer here
;;;; (*GS-NEWER*, GS-WRITTEN) so that they go up before the device next draws. Evaluated, under --gs check
;;;; (the gpu mode's sync and pull need a device; GSVK-XFER-BEGIN does not), PSMCT32 rectangles: 64 x 32 at
;;;; (64, 32) in a 640-wide buffer at 0 (taken), 64 wide at x 32 in a 64-wide buffer (declined: pages 0 and
;;;; 1), 16 wide at x 2040 in a 2048-wide one (declined, across the 2048 edge: pages 31 and 0).

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun newer-pages ()
  (loop for p below 512 when (= (aref *gs-newer* p) 1) collect p))

(defun transfer (dbp dbw dx dy w h)
  "a host to local transfer of a W x H PSMCT32 rectangle at (DX, DY) in a buffer at DBP, DBW wide, begun"
  (let ((g (isa.gs:make-gsm)))
    (fill *gs-newer* 0)
    (setf (aref (isa.gs:gsm-reg g) #x50) (logior (ash dbp 32) (ash dbw 48))
          (aref (isa.gs:gsm-reg g) #x51) (logior (ash dx 32) (ash dy 48))
          (aref (isa.gs:gsm-reg g) #x52) (logior w (ash h 32)))
    (gs-transfer-begun g)
    (newer-pages)))

(setq *gs-mode* 2)
(check "a transfer the device takes: no page newer here" (transfer 0 10 64 32 64 32) nil)
(check "a transfer wider than its buffer, declined: its pages newer here" (transfer 0 1 32 0 64 32) '(0 1))
(check "a transfer across the 2048 edge, declined: its pages on both sides" (transfer 0 32 2040 0 16 32) '(0 31))
(setq *gs-mode* 0)
(check "--gs cpu: nothing marked" (transfer 0 1 32 0 64 32) nil)
