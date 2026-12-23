;;;; card.lisp - tests/hostisa/gpu/card.lisp's steps on Linux's reference kernel.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :card-test)

(loop for (name device arch impl) in '(("sm61" #x1C8D #x0130 #x07) ("sm86" #x2489 #x0170 #x04) ("sm89" #x2684 #x0190 #x02))
      do (hostisa.nvrm:nvrm-ref-enable :device device :arch arch :impl impl)
         (card-test name)
         (format t "left: ~D objects, ~D maps~%" (length hostisa.nvrm:*nvrm-ref-objects*) (length hostisa.nvrm::*nvrm-ref-maps*)))
