;;;; pmove_bad.lisp - plan-parallel-move refuses a scratch register that appears in moves (src/core/pmove.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors

(in-package :core)

(format t "scratch in moves:~%")
(plan-parallel-move '((0 . 1) (1 . 0)) :scratch 0)
