;;;; ps1few.lisp - how many random primitives ps1rules.lisp draws.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :cl-user)
(defpackage :ps1-rules-test (:use :cl :core :isa.psxgpu :present))
(in-package :ps1-rules-test)
(defparameter *primitives* 240)
