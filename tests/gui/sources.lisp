;;;; The update of xspe's sources and the list of its branches from the Lisp menu (tools/gui/src/sources.lisp), lowered: the
;;;; builder is a shell script that says what the real one says (tools/gui/front.c, front_sync). What the builder itself
;;;; does to a repository is tools/gui/tests/sync.sh's. A builder with libgit2 and one without, an update that works, one that
;;;; is refused, one that is stopped, a branch taken, a list that fails.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :gui.xmb)

(defun key-press (key) (declare (type u32 key)) (xmb-event *menu* key) nil)

(defun sync-wait (ui)
  "until the child has ended"
  (declare (type xmb ui))
  (dotimes (i 4000)
    (sync-poll ui)
    (when (= *sync-job* job-none) (return))
    (run:host-sleep-usec 5000))
  nil)

(defun said (ui what)
  (declare (type xmb ui) (type string what))
  (host-write-string "== ") (host-write-string what) (host-newline)
  (make-items ui cat-settings)
  (dotimes (i (tb-n *items*))
    (let ((act (aref (tb-act *items*) i)))
      (declare (type u32 act))
      (when (or (= act act-fetch) (= act act-branch))
        (host-write-string (if (= row-grey (aref (tb-state *items*) i)) "  off " "  item "))
        (write-text (aref (tb-title *items*) i)) (host-write-string " = ") (write-text (aref (tb-value *items*) i))
        (host-write-string ": ") (write-text (aref (tb-about *items*) i)) (host-newline))))
  (when (= 30 (ui-status ui)) (host-write-string "  said: ") (write-text (slot-address ui 30)) (host-newline))
  (setf (ui-status ui) 0)
  (lists-make ui)
  nil)

(defun begin (ui)
  "a menu on the settings in WORK/case.cfg, and what its builder says of itself"
  (declare (type xmb ui))
  (start ui)
  (setq *builder-here* 0 *builder-file* 0 *sync-can* 0 *sync-tree* 0 *branches* branches-none *branches-n* 0)
  (mem-write 8 (slot-address ui 5) 0)
  (builder-find ui)
  (sync-start ui job-status)
  (sync-wait ui)
  (setf (ui-category ui) *bar-n*)
  (lists-make ui)
  nil)

(define-entry main "main" ()
  (let ((ui *menu*))
    (declare (type xmb ui))
    (setq *system* (system-number "unix"))
    (test-files)
    ;; $2 is what it is to do. The first line of WORK/tree/how says how that goes
    (file "WORK/tree/syncer" "#!/bin/sh
how=$(cat WORK/tree/how)
t=$(printf '\\t')
case $2 in
status) if [ $how = without ]; then echo \"supported${t}0\"; else echo \"supported${t}1\"; fi
	echo \"repo${t}1\"; echo \"tree${t}$([ $how = none ] && echo 0 || echo 1)\"
	echo \"head${t}$([ $how = none ] || echo 0123456789ab)\"; echo \"dir${t}/home/of the/src\";;
branches) if [ $how = broken ]; then echo 'no route to the host'; exit 1; fi
	for b in zeta main dravee/gui/x maintenance; do echo \"@branch${t}$b\"; done
	if [ $how = refused ]; then echo \"@sync-done${t}-1${t}${t}the remote hung up\"; exit 1; fi
	echo \"@sync-done${t}0${t}${t}4 branches\";;
ensure) echo \"@sync${t}Fetching${t}3${t}10${t}4096\"; echo \"took: $*\"
	if [ $how = slow ]; then sleep 59; fi
	if [ $how = refused ]; then echo \"@sync-done${t}-2${t}${t}The sources have changes of your own: nothing was touched.\"; exit 1; fi
	echo \"@sync-done${t}0${t}fedcba987654${t}Updated to fedcba987654.\";;
esac
")
    (host-file-chmod-exec #x1000 (put-literal #x1000 "WORK/tree/syncer"))
    (file "WORK/case.cfg" "builder=WORK/tree/syncer
")
    (file "WORK/tree/how" "none")
    (begin ui)
    (said ui "no sources yet, where the builder would put them")
    ;; the settings' folder comes before that, also when it is not there
    (file "WORK/case.cfg" "builder=WORK/tree/syncer
src=WORK/no-tree
")
    (begin ui)
    (said ui "no sources yet, where the settings want them")
    (file "WORK/tree/how" "without")
    (begin ui)
    (said ui "a builder without libgit2")
    (file "WORK/tree/how" "works")
    (begin ui)
    (said ui "sources that are there")
    ;; the update
    (dotimes (i (tb-n *items*)) (when (= act-fetch (aref (tb-act *items*) i)) (setf (aref (ui-cursor ui) (+ 1 cat-settings)) (+ i 1))))
    (xmb-event ui key-enter)
    (sync-wait ui)
    (said ui "updated")
    (file "WORK/tree/how" "refused")
    (xmb-event ui key-enter)
    (sync-wait ui)
    (said ui "refused")
    (file "WORK/tree/how" "slow")
    (xmb-event ui key-enter)
    (dotimes (i 4000) (sync-poll ui) (when (> *sync-total* 0) (return)) (run:host-sleep-usec 5000))
    (said ui "in the middle")
    (xmb-event ui key-enter)
    (sync-wait ui)
    (said ui "stopped")
    ;; the branches
    (file "WORK/tree/how" "broken")
    (xmb-event ui key-down)
    (xmb-event ui key-enter)
    (write-rows *rows* (ui-row ui) 1 0)
    (sync-wait ui)
    (write-rows *rows* (ui-row ui) 1 0)
    (file "WORK/tree/how" "works")
    (xmb-event ui key-enter)
    (sync-wait ui)
    (write-text *list-title*) (host-write-string ": ") (write-text *list-status*) (host-newline)
    (write-rows *rows* (ui-row ui) 1 0)
    (xmb-event ui key-down)
    (xmb-event ui key-enter)
    (said ui "a branch is taken")
    (sync-wait ui)
    (said ui "and its commit")
    (xmb-event ui key-enter)
    (write-rows *rows* (ui-row ui) 1 0)
    (xmb-event ui key-home)
    (xmb-event ui key-enter)
    (sync-wait ui)
    (write-file "main again")
    (host-write-string "== the messages") (host-newline)
    (dotimes (i (log-kept)) (host-write-string "  log ") (write-text (log-row i)) (host-newline)))
  0)
