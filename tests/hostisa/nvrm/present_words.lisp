;;;; present_words.lisp - the words that the Linux NVIDIA presenter hands to the card (tests/hostisa/gpu/nvwords.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(loop for (name device arch impl) in '(("sm61" #x1C8D #x0130 #x07) ("sm86" #x2489 #x0170 #x04) ("sm89" #x2684 #x0190 #x02))
      do (hostisa.nvrm:nvrm-ref-enable :device device :arch arch :impl impl)
         (format t "~A open: ~D~%" name (present-open 64 64 2))
         (nvw-run name #'hostisa.nvrm::nvrm-ref-gpu-read-u32 hostisa.nvrm::*nvrm-ref-gp-va* 1024
                  (lambda () hostisa.nvrm::*nvrm-ref-gp-put*) #'present-nv-clear #'present-nv-draw *nvrm-fill-gpu*)
         (present-close))
