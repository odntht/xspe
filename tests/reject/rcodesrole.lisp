;; SPDX-License-Identifier: GPL-3.0-or-later
;; a :role :flags register that does not say which of its fields are condition codes (DEFREGS :codes)
(in-package :core)
(defregs rfx (sr :width 16 :role :flags :fields ((c 0) (lvl 4 3))))
(define-entry main "main" () nil)
