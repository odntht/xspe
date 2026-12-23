;;;; run.lisp - the entry of wlan.lisp under ctil --eval (the lowered program calls MAIN itself).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :dev.net.wlan)
#+ctil (main)
