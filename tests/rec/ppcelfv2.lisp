;;;; ppcelfv2.lisp - a build model with :ppc-elfv2, loaded before the recompiler for the rec_ppcemit_elfv2 test.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What cmake/switch.cmake writes for a PowerPC64 host whose compiler follows version 2 of the ELF ABI: the blocks'
;;;; calls of C code are then ppc64-elfv2's (src/core/abi.lisp).

(in-package :core)

(defmodel build :family build :role :build :mode :hle :features (:ppc-elfv2))
