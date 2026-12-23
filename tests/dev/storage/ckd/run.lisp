;;;; run.lisp - the entry of ckd.lisp under ctil --eval (the lowered program calls MAIN itself; ECL runs the
;;;; file's own #-ctil form).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :dev.storage.ckd)
#+ctil (main)
