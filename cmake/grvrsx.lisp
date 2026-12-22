;;;; grvrsx.lisp - print grv's plans and fusions on the forms of the RSX's two programs (src/isel/grvrules.lisp; cmake/isplans.cmake runs it).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :isel)
(grv-dump-host-plans :rsx-vp (isel-host :rsx-vp) 'define-grvrsx-vp-plans)
(grv-dump-host-plans :rsx-fp (isel-host :rsx-fp) 'define-grvrsx-fp-plans)
