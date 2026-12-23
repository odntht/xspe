;;;; run.lisp - the entry of sdio.lisp under ctil --eval (the lowered program calls MAIN itself).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :dev.storage.sdhci)
#+ctil (main)
