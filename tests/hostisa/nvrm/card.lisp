;;;; card.lisp - tests/hostisa/gpu/card.lisp's steps on Linux's reference kernel.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :gpucard)
(define-cards (0 :hostisa.nvrm) (1 :hostisa.nvrm) (5 :hostisa.nvrm))     ; three of a kind, one of them far up
(in-package :card-test)

(loop for (name device arch impl) in '(("sm61" #x1C8D #x0130 #x07) ("sm86" #x2489 #x0170 #x04) ("sm89" #x2684 #x0190 #x02))
      for slot in '(0 1 5)
      do (hostisa.nvrm:nvrm-ref-enable :device device :arch arch :impl impl)
         (card-test name slot 3)
         (format t "left: ~D objects, ~D maps~%" (length hostisa.nvrm:*nvrm-ref-objects*) (length hostisa.nvrm::*nvrm-ref-maps*)))
;; a card by its place: the one that is there opens, and another place is refused
(format t "at its place: ~D~%" (card-open 1 (pci-place 0 #x26 0 0)))
(card-close 1)
(format t "at an empty place: ~D, " (card-open 1 (pci-place 0 #x27 0 0)))
(card-say-refusal 1)
(let ((three 3))
  (format t "~%a slot that the build has not, known at the run: ~D, a wait ~D~%" (card-open three +any-place+) (wait three 1 1 0)))
