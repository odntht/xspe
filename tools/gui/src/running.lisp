;;;; running.lisp - a game runs beside the menu, and what it says is in Messages.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Where a system has windows and children (src/lib/hosts.lisp), the emulator is one: the menu stays, says that it runs, and
;;;; can stop it. Elsewhere, on a console or where the menu holds the whole screen, the emulator comes in the menu's place
;;;; (present.lisp, LAUNCH). One game runs at a time. While it does the ground stands still, which costs a slow computer less,
;;;; and the pads are the game's alone.
(in-package :gui.xmb)

(defconstant run-slot 1 "the game's place among the children")
(declaim (type u32 *running* *run-stopped*))
(defparameter *running* 0)
(defparameter *run-stopped* 0)          ; 1: from the menu

(defun add-running-name (ui) (declare (type xmb ui)) (add-text (slot-address ui run-name-slot)) nil)

(defun log-command (ui)
  "the words of the start among the messages"
  (declare (type xmb ui))
  (let ((at (slot-address ui argv-slot)) (end 0))
    (declare (type u32 at end))
    (log-add at 0)
    (setq *line-n* 0)
    (line-more "$")
    (loop while (< end (ui-launch-argv-len ui)) do
      (add-code 32) (add-text (+ at end))
      (setq end (+ end 1 (cstr-len (+ at end) slot-size))))
    (log-add *line* *line-n*))
  nil)

(defun run-start (ui)
  "the start that waits, beside the menu -> 1, or 0: this system has no children, and it still waits"
  (declare (type xmb ui))
  (let ((r (host-child-start run-slot (slot-address ui argv-slot) (ui-launch-argv-len ui))))
    (declare (type s32 r))
    (when (= r -3) (return-from run-start 0))
    (setf (ui-launch-pending ui) 0)
    (log-command ui)
    (if (= r 0)
        (progn (setq *running* 1 *run-stopped* 0)
               (mem-write 8 (slot-address ui run-part-slot) 0)
               (line-parts "Starting " (add-running-name ui) "."))
        (progn (line-parts "== it did not start: " (:text (slot-address ui argv-slot)))
               (log-add *line* *line-n*)
               (line-parts "The game did not start. Messages has the reason.")))
    (say-status ui)
    (lists-make ui)
    1))

(defun run-poll (ui)
  "takes what the game has said by now, and its end -> 1 when that is anything: then the lists are made new"
  (declare (type xmb ui))
  (when (= 0 *running*) (return-from run-poll 0))
  (let ((r (child-words ui run-slot run-part-slot 0)))
    (declare (type u32 r))
    (when (= r child-ended)
      (let ((status (host-child-end run-slot)))
        (declare (type s32 status))
        (setq *running* 0)
        (line-parts (add-running-name ui)
                    (cond ((= *run-stopped* 1) (line-more " was stopped."))
                          ((= status 0) (line-more " has stopped."))
                          (t (line-more " stopped with a problem. Messages has the details."))))
        (say-status ui)))
    (when (/= r child-quiet) (news-shown ui))
    (if (= r child-quiet) 0 1)))

(defun run-stop ()
  (when (= 1 *running*) (setq *run-stopped* 1) (host-child-stop run-slot))
  nil)

(defun children-quit ()
  "the menu ends: neither a builder nor a game stays behind"
  (make-quit)
  (when (= 1 *running*)
    (host-child-stop run-slot)
    (host-child-end run-slot)
    (setq *running* 0))
  (when (/= *sync-job* job-none)
    (host-child-stop sync-slot)
    (host-child-end sync-slot)
    (setq *sync-job* job-none))
  nil)
