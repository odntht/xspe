;;;; small.lisp - how much of the MC6847's picture device.lisp shows: its first pixels, four rows of text's cells.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(defpackage :mc6847-device-test (:use :cl :core :lib :isa.mc6847 :present))
(in-package :mc6847-device-test)
(defconstant +shown-w+ 64)
(defconstant +shown-h+ 48)
