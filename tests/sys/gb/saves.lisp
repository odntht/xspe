;;;; saves.lisp - the Game Boy's battery RAM and its cartridge's clock in their file (cart.lisp), after onefile.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.gb)

(setq *fmt-verbose* 0 *cart-name* (stage-alloc 16) *cart-name-len* (put-literal *cart-name* "game.gb"))
(setq *saves* 1 *cart-battery* 1 *cart-ram-size* 8192 *cart-rtc* 1)
(lib::save-cases +cart-ram+ 8197 #'cart-save-load
                 (lambda (wrote) (when (= wrote 1) (setq *cart-dirty* 1)) (cart-save)))
;; the clock's five registers after the RAM
(setq lib::*file* (lib::a-file 8197))
(cart-save-load)
(format t "the clock: ~{~D~^ ~}, the file's: ~{~D~^ ~}~%" (coerce *rtc* 'list) (coerce (subseq lib::*file* 8192) 'list))
(setf (aref *rtc* 0) 59)
(setq *cart-dirty* 1)
(cart-save)
(format t "after a save: ~{~D~^ ~}~%" (coerce (subseq lib::*file* 8192) 'list))
