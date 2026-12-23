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

(defun shell (n)
  "the N bytes at #x1000 as the text of a script, which runs to its end"
  (declare (type u32 n))
  (guest-move #x4000 #x1000 n)
  (let ((h (host-file-create #x1000 (put-literal #x1000 "WORK/tree/do")))
        (len (put-literal #x1000 "WORK/tree/do")))
    (declare (type s32 h) (type u32 len))
    (host-file-write (wrap 32 h) 0 #x4000 n)
    (host-file-close (wrap 32 h))
    (host-file-chmod-exec #x1000 len)
    (mem-write 8 (+ #x1000 len) 0)
    (when (/= 0 (host-child-start 2 #x1000 (+ len 1))) (host-write-string "no script ran") (host-newline)))
  (dotimes (i 2000) (when (< (host-child-read 2 #x5000 64) 0) (return)) (run:host-sleep-usec 2000))
  (host-child-end 2)
  nil)
(defmacro sh (&rest lines) `(shell (put-literal #x1000 ,(format nil "#!/bin/sh~%~{~a~%~}" lines))))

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
                                       "commit.xpsh266.lle.hda=0 946684800 WORK/d/win.img") page (down 8) up ,@twice)
         (case-of "disk_mark_old" ("opt.xpsh266.lle.--hda=WORK/d/win.img" "ui.picker=builtin" "commit.xpsh266.lle.hda=1")
                  page (down 8) up ,@twice)
         ;; both keys of a disk with two images, in both orders
         ,@(let ((rw "opt.xpsh266.lle.--hda-rw=WORK/d/data.img") (ro "opt.xpsh266.lle.--hda=WORK/d/win.img")
                 (win "commit.xpsh266.lle.hda=0 946684800 WORK/d/win.img") (data "commit.xpsh266.lle.hda=0 946684800 WORK/d/data.img"))
             `((case-of "disk_two_run" ("ui.picker=builtin" ,ro ,rw ,win) page (down 8) up ,@twice)
               (case-of "disk_two_order" ("ui.picker=builtin" ,rw ,ro ,win) page (down 8) up ,@twice)
               (case-of "disk_two_marked" ("ui.picker=builtin" ,rw ,ro ,data) page (down 8) up ,@twice)
               (case-of "disk_two_remove" ("ui.picker=builtin" ,ro ,rw ,data) page (down 8) enter (right 2) enter up ,@twice)))
         (case-of "disk_mark_path" ("opt.xpsh266.lle.--hda=WORK/d/win.img" "ui.picker=builtin"
                                    "commit.xpsh266.lle.hda=WORK/d/win.img") page (down 8) up ,@twice)
         ;; marked and kept by the menu itself, then another file under the image's name, and a menu that starts on that
         ,@(flet ((case-with (name change &rest keys)
                    `((sh "rm -f WORK/d/w.img" ": > WORK/d/w.img" "TZ=UTC touch -t 200001010000 WORK/d/w.img")
                      (case-to ("opt.xpsh266.lle.--hda=WORK/d/w.img" "ui.picker=builtin") page (down 8) enter right enter)
                      (sh ,@change)
                      (case-of ,name :kept page (down 8) ,@keys))))
             (let ((touch "TZ=UTC touch -t 200001010000 WORK/d/w.img"))
               (append
                '((overlay (put-literal #x1000 "WORK/d/w.img.xov") 12))
                (case-with "replaced_time_page" '("touch WORK/d/w.img"))
                (apply #'case-with "replaced_time_run" '("touch WORK/d/w.img") 'up twice)
                (apply #'case-with "replaced_again_run" '("touch WORK/d/w.img") 'enter 'right 'enter 'up twice)
                (apply #'case-with "replaced_size_run" (list "echo > WORK/d/w.img" touch) 'up twice)
                (apply #'case-with "replaced_link_run" '("echo > WORK/d/other" "rm WORK/d/w.img" "ln -s other WORK/d/w.img") 'up twice)
                (apply #'case-with "replaced_same_run" (list "rm WORK/d/w.img" ": > WORK/d/w.img" touch) 'up twice)
                ;; a used mark that is in the settings again (a power cut after the run took it out): the commit has changed the image
                (apply #'case-with "replaced_used_run" '("cp WORK/case.cfg WORK/tree/used") 'up go)
                '((sh "touch WORK/d/w.img" "cp WORK/tree/used WORK/case.cfg"))
                `((case-of "replaced_used_again" :kept page (down 8) up ,@twice)
                  ;; (the lists' test has this folder too)
                  (sh "rm -f WORK/d/w.img WORK/d/w.img.xov WORK/d/other")))))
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

;;; the settings can't be written (tools/gui/tests/xmb.sh has the C menu's cases): the file stays as it was, the reason is said, and
;;; a marked disk is not committed, for its mark would stay and commit it again

(defmacro presses (&rest them)
  `(progn ,@(loop for (k n) in them collect `(dotimes (i ,n) (key-press ,k)))))
(defmacro start-it () '(presses (key-enter 1) (key-right 3) (key-enter 1)))
(defmacro start-it-again () '(progn (presses (key-esc 1) (key-left 3) (key-enter 1) (key-down 7)) (start-it)))

(defun saves (ui)
  (declare (type xmb ui))
  (macrolet ((at-disk (name &rest settings)
               `(progn (case-of ,name ("opt.xpsh266.lle.--hda=WORK/d/win.img" ,@settings) page (down 7))
                       (host-write-string "-- and then") (host-newline)))
             (after (name) `(progn (xmb-dump ui) (write-file ,name))))
    (at-disk "save_mark")
    (presses (key-down 1) (key-enter 1) (key-right 1) (key-enter 1))
    (after "save_mark")
    (at-disk "save_in_place")
    (presses (key-down 1) (key-enter 1) (key-right 2) (key-enter 1))
    (after "save_in_place")
    ;; no file beside the settings: a folder has its name
    (at-disk "save_no_beside" "commit.xpsh266.lle.hda=0 946684800 WORK/d/win.img")
    (sh "rm -f WORK/case.cfg.new" "mkdir WORK/case.cfg.new")
    (start-it) (start-it-again)
    (after "save_no_beside")
    ;; both keys of a disk, and neither can go
    (sh "rmdir WORK/case.cfg.new")
    (at-disk "save_two_keys" "opt.xpsh266.lle.--hda-rw=WORK/d/data.img" "commit.xpsh266.lle.hda=0 946684800 WORK/d/data.img")
    (sh "rm -f WORK/case.cfg.new" "mkdir WORK/case.cfg.new")
    (start-it)
    (after "save_two_keys")
    (sh "rmdir WORK/case.cfg.new")
    ;; the settings file itself: another menu would read what stands beside it, so nothing of this one may be left there
    (at-disk "save_no_file" "commit.xpsh266.lle.hda=0 946684800 WORK/d/win.img")
    (sh "mv WORK/case.cfg WORK/case.was" "mkdir WORK/case.cfg")
    (start-it)
    (sh "rmdir WORK/case.cfg" "mv WORK/case.was WORK/case.cfg" "test ! -s WORK/case.cfg.new || cp WORK/case.cfg.new WORK/case.cfg")
    (after "save_no_file")
    ;; a full disk, and then room again
    (at-disk "save_full" "commit.xpsh266.lle.hda=0 946684800 WORK/d/win.img")
    (sh "rm -f WORK/case.cfg.new" "ln -s /dev/full WORK/case.cfg.new")
    (start-it)
    (write-file "save_full")
    (sh "rm WORK/case.cfg.new")
    (start-it-again)
    (after "save_full"))
  nil)

(defun show-text (n)
  "the file whose N-byte name is at #x1000"
  (declare (type u32 n))
  (let ((h (host-file-open #x1000 n)))
    (declare (type s32 h))
    (when (>= h 0)
      (let ((k (host-file-read (wrap 32 h) 0 #x4000 4096)))
        (declare (type s64 k))
        (host-file-close (wrap 32 h))
        (dotimes (i (wrap 32 (max 0 k))) (host-write-char (mem-read 8 (+ #x4000 i)))))))
  nil)

(defun home-length ()
  "the bytes of the user's own folder, its path at #x2800, when it is this test's gui-home and the settings are in it, else 0.
   tests.cmake gives it as HOME, and no XDG_CONFIG_HOME. Without that, these are somebody's, and nothing here may touch them"
  (let ((n (host-user-dir user-home #x2800 1000)) (k (put-literal #x2700 "/gui-home")))
    (declare (type s32 n) (type u32 k))
    (if (and (> n (wrap 32 k)) (dotimes (i k t) (when (/= (mem-read 8 (+ #x2700 i)) (mem-read 8 (+ #x2800 (- n k) i))) (return nil)))
             (> (host-user-dir user-settings #x3400 1000) n)
             (dotimes (i (wrap 32 n) t) (when (/= (mem-read 8 (+ #x3400 i)) (mem-read 8 (+ #x2800 i))) (return nil))))
        (wrap 32 n)
        0)))

(defmacro choose (path)
  "the browser at the folder PATH, and \"Use this folder\""
  `(progn (copy-text (slot-address ui 2) #x1000 (put-literal #x1000 ,path)) (setf (ui-length ui) ,(length path))
          (select-folder ui)
          (lists-make ui)))

(defun two-menus (ui)
  "the settings' file changed by another program while the menu is open: a save here keeps what the other one did"
  (declare (type xmb ui))
  (macrolet ((theirs (what text) `(progn (host-write-string ,(format nil "== ~a" what)) (host-newline) (file "WORK/case.cfg" ,text)))
             (now () `(progn (write-file "the save here")
                             (host-write-udec (ui-folders ui)) (host-write-string " folders, ") (host-write-udec (ui-games ui))
                             (host-write-string " games") (host-newline))))
    (case-to ("games.0=WORK/g1" "jobs=4" "ui.theme=Forest" "opt.ps1.hle.--bios=/a/bios.bin" "vk=device"))
    (theirs "one changed, one added, one taken out" "games.0=WORK/g1
jobs=4
ui.theme=Sunset
opt.ps1.hle.--bios=/a/bios.bin
ui.bg=flat
")
    (keep-as ui "jobs" "5")
    (lists-make ui)
    (now)
    (theirs "the same one here and there: the last one that saves" "games.0=WORK/g1
jobs=9
ui.theme=Sunset
opt.ps1.hle.--bios=/a/bios.bin
ui.bg=flat
")
    (keep-as ui "jobs" "6")
    (now)
    (theirs "a folder of games, and one that was taken out here meanwhile" "games.0=WORK/g1
games.1=WORK/g2
jobs=6
ui.theme=Sunset
opt.ps1.hle.--bios=/a/bios.bin
ui.bg=flat
")
    (progn (label-at ui 3 "opt.ps1.hle.--bios") (setting-keep ui 0))
    (lists-make ui)
    (now)
    (theirs "nothing but what is here" "games.0=WORK/g1
games.1=WORK/g2
jobs=6
ui.theme=Sunset
ui.bg=flat
")
    (keep-as ui "jobs" "7")
    (now)
    ;; the list of the folders is changed as a whole, so what is there is read first: one more here, and one out here
    (theirs "another folder there, and one more here" "games.0=WORK/g1
games.1=WORK/g2
games.2=WORK/d
jobs=7
")
    (choose "WORK/tree")
    (now)
    (theirs "the first one out there, and the second one out here" "games.0=WORK/g2
games.1=WORK/d
games.2=WORK/tree
jobs=7
")
    (setf (ui-dialog ui) dialog-folder (ui-dialog-arg ui) 1)
    (dialog-press ui 2)
    (lists-make ui)
    (now)
    (theirs "one out here that is out there already" "games.0=WORK/tree
jobs=7
")
    (setf (ui-dialog ui) dialog-folder (ui-dialog-arg ui) 0)
    (dialog-press ui 2)
    (write-text (slot-address ui 30)) (host-newline)
    (now)
    ;; what they changed is what the file had, from then on
    (case-to ("games.0=WORK/g1" "ui.theme=Forest"))
    (theirs "a theme there, a folder here that is listed already, and another theme there" "games.0=WORK/g1
ui.theme=Sunset
")
    (choose "WORK/g1")
    (file "WORK/case.cfg" "games.0=WORK/g1
ui.theme=Ocean
")
    (keep-as ui "jobs" "5")
    (now)
    (case-to ("games.0=WORK/g1" "games.1=WORK/g2"))
    (theirs "a folder out there, and added again here" "games.0=WORK/g1
")
    (choose "WORK/g2")
    (now)
    (case-to ("games.0=WORK/g1" "games.1=WORK/g2"))
    (theirs "a third folder there, and the first one out here" "games.0=WORK/g1
games.1=WORK/g2
games.2=WORK/d
")
    (setf (ui-dialog ui) dialog-folder (ui-dialog-arg ui) 0)
    (dialog-press ui 2)
    (lists-make ui)
    (now)
    ;; a link to the settings stays one, and the file keeps its mode
    (sh "mv WORK/case.cfg WORK/tree/real.cfg" "chmod 600 WORK/tree/real.cfg" "ln -s tree/real.cfg WORK/case.cfg")
    (keep-as ui "jobs" "8")
    (sh "{ readlink WORK/case.cfg; ls -l WORK/tree/real.cfg | cut -c1-10; grep jobs WORK/tree/real.cfg; ls WORK/tree | grep -c real; } > WORK/tree/kept"
        "rm WORK/case.cfg WORK/tree/real.cfg")
    (host-write-string "== a link") (host-newline)
    (show-text (put-literal #x1000 "WORK/tree/kept")))
  nil)

(defun broken-files (ui)
  "the settings' file emptied, cut or damaged by another program while the menu is open: what is held here is kept, which is said,
   and what is left of the file is beside it. And one that has more than there is room for here: it is not written"
  (declare (type xmb ui))
  (macrolet ((broken (what &rest lines)
               `(progn (case-to ("games.0=WORK/g1" "ui.theme=Forest" "opt.ps1.hle.--bios=/a/bios.bin"))
                       (host-write-string ,(format nil "== ~a" what)) (host-newline)
                       (sh "rm -f WORK/case.cfg.was" ,@lines)
                       (change "5")))
             (change (jobs)
               `(progn (setf (ui-status ui) 0)
                       (host-write-string "kept: ") (host-write-udec (keep-as ui "jobs" ,jobs)) (host-newline)
                       (lists-make ui)
                       (when (= 30 (ui-status ui)) (write-text (slot-address ui 30)) (host-newline))
                       (when (> *log-n* 0) (write-text (log-row (- (log-kept) 1))) (host-newline))
                       (write-file "the save here")))
             (was () `(progn (sh "if [ -e WORK/case.cfg.was ]; then tr '\\000\\n' '0 ' < WORK/case.cfg.was; else printf none; fi > WORK/tree/kept"
                                 "echo >> WORK/tree/kept")
                             (host-write-string "was: ") (show-text (put-literal #x1000 "WORK/tree/kept")))))
    (broken "emptied" ": > WORK/case.cfg") (was)
    (broken "cut" "echo jobs=7 > WORK/case.cfg") (was)
    (broken "a zero in it" "printf 'jobs=7\\nui.theme=Sunset\\n\\000\\000\\nopt.ps1.hle.--bios=/another/one\\n' > WORK/case.cfg") (was)
    ;; once it is written, the next one is said again
    (sh ": > WORK/case.cfg") (change "6") (was)
    (broken "a value of 1,100 letters" "echo long=$(printf 'a%.0s' $(seq 1 1100)) >> WORK/case.cfg")
    (sh "echo games.1=WORK/g2 > WORK/tree/kept" "grep -v long WORK/case.cfg >> WORK/tree/kept" "cat WORK/tree/kept > WORK/case.cfg")
    (host-write-string "-- and without it") (host-newline) (change "6")
    (broken "301 settings" "for i in $(seq 1 298); do echo k.$i=$i; done >> WORK/case.cfg")
    (broken "a line with no name" "echo =7 >> WORK/case.cfg")
    ;; a folder is not added either, and as many settings as there is room for are taken over
    (choose "WORK/g2")
    (write-text (slot-address ui 30)) (host-newline)
    (host-write-udec (ui-folders ui)) (host-write-string " folders") (host-newline)
    (broken "255 settings" "for i in $(seq 1 252); do echo k.$i=$i; done >> WORK/case.cfg")
    (host-write-udec (ui-keys ui)) (host-write-string " settings") (host-newline)
    (case-to ("games.0=WORK/g1"))
    (sh "rm -f WORK/case.cfg.was"))
  nil)

(defun behind-home (at home)
  "the path at AT, with ~ for the HOME bytes of the test's home"
  (declare (type u32 at home))
  (if (dotimes (i home t) (when (/= (mem-read 8 (+ at i)) (mem-read 8 (+ #x2800 i))) (return nil)))
      (progn (host-write-string "~") (write-text (+ at home)))
      (write-text at))
  (host-newline)
  nil)

(defun starts (ui)
  "the menu started with no words: on the settings that the C menu left among the user's, with a browser that goes up to the root;
   and on xspe.conf where it stands, when there is one. (Files are made by names inside the test's folder, never by HOME)"
  (declare (type xmb ui))
  (let ((home (home-length)))
    (declare (type u32 home))
    (when (= home 0) (host-write-string "HOME is not this test's: the starts are not tried") (host-newline) (return-from starts nil))
    (macrolet ((begin (what)
                 `(progn (host-write-string ,(format nil "== ~a" what)) (host-newline)
                         (start ui)
                         (setf (ui-keys ui) 0 (ui-folders ui) 0) ; (a menu starts once, and these are of the start above)
                         (host-write-udec (xmb-start ui #x2000 -1 #x3000 -1)) (host-newline)
                         (host-write-string "settings ") (behind-home (slot-address ui 1) home)
                         (host-write-string "browser ") (behind-home (slot-address ui 2) home))))
      (folder "gui-home")
      (sh "rm -f gui-home/.config/xspe/xmb.cfg xspe.conf")
      (begin "no settings yet")
      (file "gui-home/.config/xspe/xmb.cfg" "games.0=WORK/g1
ui.theme=Forest
opt.ps1.hle.--bios=/a/bios.bin
jobs=3
")
      (begin "the C menu's")
      (host-write-udec (ui-keys ui)) (host-write-string " settings, ") (host-write-udec (ui-games ui))
      (host-write-string " games, theme ") (write-text (setting-of ui "ui.theme")) (host-newline)
      (dotimes (i 60) (parent-folder ui))
      (host-write-string "up to ") (write-text (slot-address ui 2)) (host-newline)
      ;; a change goes into that file, and the other lines stay
      (keep-as ui "jobs" "5")
      (show-text (put-literal #x1000 "gui-home/.config/xspe/xmb.cfg"))
      (file "xspe.conf" "ui.theme=Sunset
")
      (begin "one where the menu stands")
      (write-text (setting-of ui "ui.theme")) (host-newline)
      (sh "rm -f xspe.conf")))
  nil)

(define-entry main "main" ()
  (setq *system* (system-number "unix"))
  (test-files)
  (folder "WORK/tree/build-kit") (folder "WORK/tree/build-kit/xpsh266.lle")
  (file "WORK/tree/build-kit/xpsh266.lle/kit.xpsh266.pentium2.lle" "#!/bin/sh
echo \"kit: $*\"
")
  (host-file-chmod-exec #x1000 (put-literal #x1000 "WORK/tree/build-kit/xpsh266.lle/kit.xpsh266.pentium2.lle"))
  ;; (a mark names the image with its size and time: 2000-01-01 00:00 UTC, 946684800 seconds)
  (sh "TZ=UTC touch -t 200001010000 WORK/d/win.img WORK/d/data.img WORK/d/raw.img WORK/d/bad.img"
      "rm -f WORK/d/w.img WORK/d/w.img.xov WORK/d/other")
  (run-cases)
  (host-write-string "system beside") (host-newline)
  (saves *menu*)
  (game-beside *menu*)
  (two-menus *menu*)
  (broken-files *menu*)
  (starts *menu*)
  0)
