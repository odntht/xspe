;;;; The C menu's text cases that end in Messages with what an emulator said (tools/gui/tests/xmb.txt), by the Lisp menu:
;;;; the emulator is xmb.sh's, a script that says its arguments, and runs beside the menu (tools/gui/src/running.lisp).
;;;; Lowered alone: the reference has no children.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :gui.xmb)

(defun key-press (key)
  "the key, and then the emulator that it starts until its end"
  (declare (type u32 key))
  (let ((ui *menu*))
    (declare (type xmb ui))
    (xmb-event ui key)
    (when (= 1 (ui-launch-pending ui))
      (when (= 0 (run-start ui)) (host-write-string "no children here") (host-newline) (setf (ui-launch-pending ui) 0))
      (dotimes (i 4000)
        (run-poll ui)
        (when (= 0 *running*) (return))
        (run:host-sleep-usec 5000))))
  nil)

(defmacro run-cases ()
  (let ((disk '("opt.xpsh266.lle.--hda=WORK/d/win.img" "ui.picker=builtin"))
        ;; Start it and the messages, and that twice
        (go '(enter (right 3) enter)) (again '(esc (left 3) enter (down 7)))
        ;; mark the disk, then choose another image
        (other '(enter right enter enter enter (down 3) enter)))
    (let ((twice (append go again go)))
      `(progn
         (case-of "disk_mark_run" ,disk page (down 8) enter right enter up ,@twice)
         (case-of "disk_mark_other_run" ,disk page (down 8) ,@other (down 7) ,@twice)
         (case-of "disk_mark_emptied" ("opt.xpsh266.lle.--hda=WORK/d/win.img" "ui.picker=builtin" "games.0=WORK/d")
                  page (down 8) enter right enter enter (right 3) enter enter (down 6) enter (down 7) ,@twice)
         (case-of "disk_mark_outside" ("opt.xpsh266.lle.--hda=WORK/d/data.img" "ui.picker=builtin"
                                       "commit.xpsh266.lle.hda=WORK/d/win.img") page (down 8) up ,@twice)
         (case-of "disk_mark_old" ("opt.xpsh266.lle.--hda=WORK/d/win.img" "ui.picker=builtin" "commit.xpsh266.lle.hda=1")
                  page (down 8) up ,@twice)
         (case-of "mem_run" ("opt.xpsh266.lle.-m=24") page (down 4) enter right enter down enter right enter (down 2) ,@go)
         (case-of "mine_run" ("opt.xpsh266.lle.-m=24" "mine.1=xpsh266" "mine.1.name=My XPS" "opt.xpsh266~1.lle.-m=48"
                              "opt.xpsh266~1.lle.-device#ne2k=ne2k") page esc down enter (down 7) ,@go)))))

(defun game-beside (ui)
  "a game that does not end by itself: what the menu says meanwhile, a second start, and the stop"
  (declare (type xmb ui))
  (file "WORK/tree/build-kit/xpsh266.lle/kit.xpsh266.pentium2.lle" "#!/bin/sh
echo runs
sleep 59
")
  (case-of "game_beside" ("games.0=WORK/g1") page (down 7))
  (xmb-event ui key-enter)
  (run-start ui)
  (dotimes (i 4000) (when (or (= 1 (run-poll ui)) (= 0 *running*)) (return)) (run:host-sleep-usec 5000))
  (host-write-string "== it runs") (host-newline)
  (dotimes (i 9) (xmb-event ui key-left))
  (xmb-dump ui)
  (host-write-string "== a second start") (host-newline)
  (host-write-udec (xmb-select-game ui 1 0)) (host-newline)
  (xmb-dump ui)
  (host-write-string "== stopped") (host-newline)
  (xmb-event ui key-home)
  (xmb-event ui key-enter)
  (dotimes (i 4000) (run-poll ui) (when (= 0 *running*) (return)) (run:host-sleep-usec 5000))
  (xmb-dump ui))

(define-entry main "main" ()
  (setq *system* (system-number "unix"))
  (test-files)
  (folder "WORK/tree/build-kit") (folder "WORK/tree/build-kit/xpsh266.lle")
  (file "WORK/tree/build-kit/xpsh266.lle/kit.xpsh266.pentium2.lle" "#!/bin/sh
echo \"kit: $*\"
")
  (host-file-chmod-exec #x1000 (put-literal #x1000 "WORK/tree/build-kit/xpsh266.lle/kit.xpsh266.pentium2.lle"))
  (run-cases)
  (host-write-string "system beside") (host-newline)
  (game-beside *menu*)
  0)
