;;;; large.lisp - how much of the MC6847's picture device.lisp shows: the whole picture.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(defpackage :mc6847-device-test (:use :cl :core :lib :isa.mc6847 :present))
(in-package :mc6847-device-test)
(defconstant +shown-w+ 256)
(defconstant +shown-h+ 192)
