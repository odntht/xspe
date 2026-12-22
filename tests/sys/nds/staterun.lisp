;;;; staterun.lisp - whether a run writes the user's save files, and the staged names of them, are the run's: a save
;;;; state made with --saves must not turn the writing on in a run without it, nor for a file that this run found of
;;;; another size and leaves as it is.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.nds)

(format t "in no save state: ~{~A~^ ~}~%"
        (sort (mapcar #'symbol-name (remove-duplicates *ctil-state-except*)) #'string<))
