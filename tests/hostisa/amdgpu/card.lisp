;;;; card.lisp - steps.lisp on Linux's reference kernel, and what only it can say: a lost card, a late one, a place.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :gpucard)
(setq *big* 16384 *rounds* 32)
(setq isa.rdna::*amdgpu-ref-mode* :amdgpu isa.rdna::*amdgpu-ref-trace* nil
      isa.rdna::*amdgpu-ref-nodes* (if (< (isa.rdna:rdna-gfx) 10) '((152 #x7550) (142 #x15D8)) '((152 #x7550) (144 #x1435)))
      isa.rdna::*amdgpu-ref-places* (list (list (pci-place 0 5 0 0) 1) (list (pci-place 0 3 0 0) 0))
      isa.rdna::*amdgpu-ref-run*
      (lambda (ip at bytes) (isa.rdna::cp-run (list (hostisa.amdgpu::cd-g *card-0*) (hostisa.amdgpu::cd-g *card-1*)) ip at bytes)))
(card-up 0 (pci-place 0 5 0 0))
(card-up 1 +any-place+)
(all-steps)
(format t "at an empty place: ~D, " (card-open 0 (pci-place 0 6 0 0))) (card-say-refusal 0)
(format t "~%another family's place: ~D, " (card-open 0 (pci-place 0 3 0 0))) (card-say-refusal 0)
(terpri)
;; a card that is late, and then lost
(card-open 0 +any-place+) (channel-open 0 +work-compute+ 65536)
(format t "3D without its channel: ~D~%" (submit 0 +work-3d+ 1 0 (work-align 0)))
(let ((value (send 0 +work-compute+ (isa.rdna:rdna-cp-body hw-words-set32 0 :compute (event-write :event 7 :index 4)))))
  (setq isa.rdna::*amdgpu-ref-wait* t)
  (format t "late: ~D, its channel does not stop: ~D~%" (wait 0 +work-compute+ value 10) (channel-stop 0))
  (setq isa.rdna::*amdgpu-ref-wait* '(125))
  (format t "lost: ~D, errno ~D, and now it stops: ~D~%" (wait 0 +work-compute+ value 10) (wait-reason 0) (channel-stop 0)))
(card-close 0)
(format t "the packets, at 4: ~D bytes:~{ ~8,'0X~}~%"
        (isa.rdna:rdna-cp-body hw-words-set32 4 :gfx (write-data :dst-sel 5 :confirm 1 :address #x123456789AB0 :data 7) (event-write :event 7 :index 4))
        (loop for i from 1 to 7 collect (hw-words-get32 (* 4 i))))
(format t "~D not so~%" *bad*)
(unless (= *bad* 0) (error "amdgpu_card: ~D not so" *bad*))
