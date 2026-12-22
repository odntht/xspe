;;;; grvrsx.lisp - print grv's plans and fusions on the RSX vertex program's forms (src/isel/grvrules.lisp; cmake/isplans.cmake runs it).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :isel)
(grv-dump-host-plans :rsx-vp (isel-host :rsx-vp) 'define-grvrsx-vp-plans)
