;;;; present_draw.lisp - nvrm_present_draw: the CPU draws a machine's pictures on XSPE_GPU=nvrm, with the card and without it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after tests/present/swdraw.lisp, which has drawn its pictures over a machine without /dev/nvidia*. They are
;;;; drawn again with the reference GA104, then with its device refused. The card runs none of the clears and draws.

(in-package :present)

(defun check-card-idle ()
  (unless (= 0 *nv-clears* *nv-draws* *nv-dispatches*)
    (error "nvrm_present_draw: the card ran a clear or a draw")))

(check-card-idle)
(present-close)
(hostisa.nvrm:nvrm-ref-enable :device #x2489 :arch #x0170 :impl #x04 :fb-size #x200000000)
(present-open 8 8 2)
(unless (= (present-nv-gpu) 1) (error "nvrm_present_draw: the reference GPU did not open"))
(swdraw-run)
(check-card-idle)
(present-close)
(setq hostisa.nvrm::*nvrm-ref-refuse-open* t)
(present-open 8 8 2)
(unless (= (present-nv-gpu) 0) (error "nvrm_present_draw: the refused device opened"))
(swdraw-run)
;; the frame's end takes the picture to show, as every presenter's does (src/sys/nx/gpucomp.lisp): 0 is black
(present-frame-end *present* 0)
(present-close)
