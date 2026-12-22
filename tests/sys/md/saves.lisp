;;;; saves.lisp - the Mega Drive's battery RAM in its file (cart.lisp), after onefile.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.md)

(setq *fmt-verbose* 0 *cart-name* (stage-alloc 16) *cart-name-len* (put-literal *cart-name* "game.md"))
(setq *saves* 1 *sram-kind* 1 *sram-size* 8192)
(lib::save-cases +sram+ 8192 #'cart-save-load
                 (lambda (wrote) (when (= wrote 1) (setq *cart-dirty* 1)) (cart-save)))
