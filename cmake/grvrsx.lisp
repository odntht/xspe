;;;; grvrsx.lisp - print grv's plans and fusions on the RSX fragment program's forms (src/isel/grvrules.lisp; cmake/isplans.cmake runs it).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :isel)
(grv-dump-host-plans :rsx (isel-host :rsx-fp) 'define-grvrsx-plans)
