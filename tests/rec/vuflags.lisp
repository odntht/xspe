;;;; vuflags.lisp - rec_vu1_flags' plans: a few uppers, as an hle build searches them (loaded before vuplans.lisp)
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; After eeps2.lisp, the PS2's hle build: there each upper has a plan more, without MAC and status (the weakening
;;;; VU-STATUS, docs/relaxations.md). The other uppers have no plan in this test and are called. rec_vu1_x86 has every
;;;; upper, exact.

(in-package :isel)

(defvar *vuplans-few* '(isa.vu::add isa.vu::mul isa.vu::mulbc isa.vu::madd isa.vu::maddbc isa.vu::msub isa.vu::adda isa.vu::maddabc))
