;;;; run.lisp - the entry of cards.lisp and of ncp.lisp under ctil --eval (the lowered program calls MAIN itself; ECL runs the file's
;;;; own #-ctil form).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.s390)
#+ctil (main)
