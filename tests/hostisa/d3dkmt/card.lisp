;;;; card.lisp - tests/hostisa/gpu/card.lisp's steps on Windows' reference kernel.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :gpucard)
(define-cards (0 :hostisa.d3dkmt.nv))
(in-package :card-test)

(hostisa.d3dkmt.nv:d3dkmt-nv-ref-enable)
(card-test "sm89" 0 1)
(format t "left: ~D allocations, ~D queues~%" (length hostisa.d3dkmt:*d3dkmt-ref-sysmems*) (length hostisa.d3dkmt:*d3dkmt-ref-hwqs*))
;; one card in the build: another number does not reach it
(let ((one 1)) (format t "slot 1: ~D~%" (card-open one +any-place+)))
(format t "a block too large: ~D, " (progn (card-open 0 +any-place+) (channel-open 0 +work-compute+ #x10000) (block-open 0 #x10001 +block-direct+ 0)))
(card-say-refusal 0) (format t "~%")
(card-close 0)
(format t "by its place: ~D, " (card-open 0 (pci-place 0 1 0 0)))
(card-say-refusal 0)
(format t "~%")
