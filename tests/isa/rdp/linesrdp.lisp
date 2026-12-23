;;;; linesrdp.lisp - the machine's one RDP, for src/sys/n64/rdplines.lisp without the machine.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(defpackage :sys.n64 (:use :cl :core))
(in-package :sys.n64)
(declaim (type isa.rdp::rdpx *rdp*))
(defvar *rdp* (isa.rdp::make-rdpx))
