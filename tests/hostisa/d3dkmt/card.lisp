;;;; card.lisp - tests/hostisa/gpu/card.lisp's steps on Windows' reference kernel.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :card-test)

(hostisa.d3dkmt.nv:d3dkmt-nv-ref-enable)
(card-test "sm89")
(format t "left: ~D allocations, ~D queues~%" (length hostisa.d3dkmt:*d3dkmt-ref-sysmems*) (length hostisa.d3dkmt:*d3dkmt-ref-hwqs*))
