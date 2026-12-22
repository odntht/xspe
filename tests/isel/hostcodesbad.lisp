;;;; hostcodesbad.lisp - the table of hostcodes.lisp with a tile that reads a clobbered code: refused, exit 1.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :isel)
(let ((host (insn-host 'isa.cch::cch
                       :tiles (lambda () (append (insn-tiles 'isa.cch::cch) (list *cch-read-tile*))))))
  (funcall (host-entry host :tiles))
  (format t "not refused~%"))
