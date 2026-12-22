;;;; saves.lisp - the NES cartridge's battery RAM in its file (cart.lisp), after onefile.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.nes)

(setq *fmt-verbose* 0 *cart-name* (stage-alloc 16) *cart-name-len* (put-literal *cart-name* "game.nes"))
(setq *saves* 1 *battery* 1 *prg-ram-size* 8192)
(lib::save-cases +prg-ram+ 8192 #'cart-save-load
                 (lambda (wrote) (when (= wrote 1) (setq *cart-dirty* 1)) (cart-save)))
