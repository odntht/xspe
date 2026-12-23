;;;; statever.lisp - verify GameCube/Wii save state version 4 accepts matching states and refuses older ones (#4194).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.gc.main)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S want ~S" label got want)))

(check "state-version included in define-state"
       (not (null (member '*state-version* core::*ctil-state*)))
       t)
(check "gc-state-version is 4" gc-state-version 4)

;; Saving writes version 4; loading a matching version-4 state passes
(machine-before-save)
(check "before-save sets *state-version* to 4" *state-version* 4)
(check "matching version 4 state is accepted" (machine-state-check 0) 0)

;; Loading a state from before ARAM moved (no *state-version* in file -> stays 0 after before-load) is refused by name
(machine-before-load)
(check "before-load resets *state-version* to 0" *state-version* 0)
(check "old version 0 state is refused" (machine-state-check 0) -4)
;; One of version 1 lacks the addresses of the disc's reader
(setq *state-version* 1)
(check "version 1 state is refused" (machine-state-check 0) -4)

;; Host load failure stays rejected
(machine-before-save)
(check "host load error stays rejected" (machine-state-check -1) -1)
