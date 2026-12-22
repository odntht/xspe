;; SPDX-License-Identifier: GPL-3.0-or-later
;; a condition code (DEFREGS :codes) that is no field of its register
(in-package :core)
(defregs rcx (sr :width 16 :role :flags :codes (c v) :fields ((c 0) (lvl 4 3))))
(define-entry main "main" () nil)
