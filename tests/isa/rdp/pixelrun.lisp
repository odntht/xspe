;;;; pixelrun.lisp - loaded after pixel.lisp: its judges run, an instruction at a time on one pixel.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.rdp)

;; tests/grv/run.lisp calls it by this name
(define-entry isel::main "main" ()
  (let ((bad (+ (rdp-attributes-judge) (rdp-pixel-judge))) (refused (rdpx-refused *p*)) (taken 0))
    (declare (type u32 bad refused taken))
    (host-write-string "words without a rule: ") (host-write-udec refused) (host-newline)
    (setq taken (undescribed))
    (host-write-string "states not described that were taken: ") (host-write-udec taken) (host-newline)
    (if (= (+ bad refused taken) 0) 0 1)))
#-ctil (isel::main)
