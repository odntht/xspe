;;;; Emulators made from the Lisp menu (tools/gui/src/making.lisp), lowered: the builder is a shell script that says what the
;;;; real one says, on a tree of the sources that has only what the menu looks for. One build works and its emulator is
;;;; found, one fails, one is stopped, and one has no builder.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :gui.xmb)
(defparameter *menu* (make-xmb))

(defmacro file (path text)
  `(let ((h (host-file-create #x1000 (put-literal #x1000 ,path))))
     (declare (type s32 h))
     (host-file-write (wrap 32 h) 0 #x1000 (put-literal #x1000 ,text))
     (host-file-close (wrap 32 h))))
(defmacro folder (path) `(host-file-mkdir #x1000 (put-literal #x1000 ,path)))
(defmacro machine-of (name) `(machine-by-name #x1000 (put-literal #x1000 ,name)))

(defun start (ui)
  (declare (type xmb ui))
  (put-literal #x2000 "MAKE") (put-literal #x3000 "MAKE/case.cfg")
  (xmb-init ui #x2000 4 #x3000 13)
  (setf (ui-all ui) 1)
  nil)

(defmacro say-line (&rest parts) `(progn ,@(loop for p in parts collect (if (stringp p) `(host-write-string ,p) p)) (host-newline)))

(defun say-owner (ui)
  "whose settings a start of the machine ps1 has now"
  (declare (type xmb ui))
  (line-parts (add-owner ui (machine-of "ps1")))
  (mem-write 8 (+ *line* *line-n*) 0)
  (write-text *line*)
  nil)

(defun take-words (ui phase)
  "takes the builder's words until the build stands at PHASE or is over"
  (declare (type xmb ui) (type u32 phase))
  (dotimes (i 2000)
    (make-poll ui)
    (when (or (= 0 *child-open*) (= phase *making*)) (return))
    (run:host-sleep-usec 5000))
  nil)

(defun show-file (path n)
  (declare (type u32 path n))
  (let ((h (host-file-open path n)))
    (declare (type s32 h))
    (if (< h 0)
        (say-line "no file")
        (let ((k (host-file-read (wrap 32 h) 0 #x4000 4096)))
          (declare (type s64 k))
          (host-file-close (wrap 32 h))
          (dotimes (i (wrap 32 (max 0 k))) (host-write-char (mem-read 8 (+ #x4000 i)))))))
  nil)

(defmacro make-of (mode-keys)
  "the page of the machine ps1 in the mode that MODE-KEYS presses go to, and Make it"
  `(progn (machine-open ui (machine-of "ps1") 0)
          (dotimes (i (- 3 ,mode-keys)) (xmb-event ui key-up))
          (xmb-event ui key-enter)
          (row-to ui act-make 0)
          (xmb-event ui key-enter)))

(defun shown (ui)
  "the message, and where the build stands in Making"
  (declare (type xmb ui))
  (if (= 0 (ui-status ui)) (say-line "nothing said") (say-line (write-text (slot-address ui (ui-status ui)))))
  (make-items ui cat-making)
  (write-rows *items* 1 0 0)
  (lists-make ui)
  nil)

(define-entry main "main" ()
  (let ((ui *menu*))
    (declare (type xmb ui))
    (setq *system* (system-number "unix"))
    (folder "MAKE") (folder "MAKE/tree") (folder "MAKE/tree/src") (folder "MAKE/tree/src/sys") (folder "MAKE/tree/src/sys/ps1")
    (file "MAKE/tree/CMakeLists.txt" "#")
    (file "MAKE/builder" "#!/bin/sh
echo 'xspe builds an emulator'
echo '[1/3] one' >&2
echo 'a line in [2/9] of its own'
case $3 in
hle) while [ ! -e MAKE/go ]; do sleep 0.01; done; echo '[3/3] the kit'; : > \"$7/kit.ps1.r3000.hle\"; chmod +x \"$7/kit.ps1.r3000.hle\"; printf '== made';;
mle) echo 'error: a file is missing'; exit 3;;
lle) sleep 59;;
esac
")
    (host-file-chmod-exec #x1000 (put-literal #x1000 "MAKE/builder"))
    (file "MAKE/case.cfg" "src=MAKE/tree
builder=MAKE/builder
jobs=4
cc=xcc
gpu.ps1=sw
")
    ;; what an earlier run of this test made
    (host-file-remove #x1000 (put-literal #x1000 "MAKE/tree/build-kit/ps1.hle/kit.ps1.r3000.hle"))
    (start ui)
    (say-line "== works")
    ;; (this build goes on when the file MAKE/go is there)
    (host-file-remove #x1000 (put-literal #x1000 "MAKE/go"))
    (make-of 0)
    (take-words ui making-steps)
    (shown ui)
    (write-text *list-status*) (host-newline)
    (write-rows *rows* (ui-row ui) 1 0)
    (make-items ui (+ 1 (aref *machine-group* (machine-of "ps1"))))
    (write-rows *items* 2 0 0)
    (file "MAKE/go" "")
    (take-words ui making-none)
    (shown ui)
    (write-rows *rows* (ui-row ui) 1 0)
    (say-line "== the log's file")
    (show-file #x1000 (put-literal #x1000 "MAKE/tree/build-kit/ps1.hle/gui/log.txt"))
    (say-line "== the next menu finds it")
    (start ui)
    (say-line (host-write-udec (aref *kits* (machine-of "ps1"))))
    (say-line "== the page asks again: gone, and there once more")
    (host-file-remove #x1000 (put-literal #x1000 "MAKE/tree/build-kit/ps1.hle/kit.ps1.r3000.hle"))
    (machine-open ui (machine-of "ps1") 0)
    (say-line (write-text *list-status*))
    (file "MAKE/tree/build-kit/ps1.hle/kit.ps1.r3000.hle" "")
    (host-file-chmod-exec #x1000 (put-literal #x1000 "MAKE/tree/build-kit/ps1.hle/kit.ps1.r3000.hle"))
    (say-line (write-text *list-status*))
    (machine-open ui (machine-of "ps1") 0)
    (say-line (write-text *list-status*))
    (say-line "== fails")
    (make-of 1)
    (take-words ui making-none)
    (shown ui)
    (say-line "== is stopped")
    (make-of 2)
    (take-words ui making-steps)
    ;; from an own machine's page to Making: the next start has the settings of xspe's machine again
    (machine-open ui (machine-of "ps1") 1)
    (setf (ui-mode ui) 2)
    (lists-make ui)
    (row-to ui act-progress 0)
    (say-line (say-owner ui) " is open: " (write-text *list-status*))
    (xmb-event ui key-enter)
    (say-line (say-owner ui) " after See build progress")
    (machine-open ui (machine-of "gba") 0)
    (write-rows *rows* (ui-row ui) 1 0)
    (make-stop)
    (take-words ui making-none)
    (shown ui)
    (say-line "== the messages")
    (open-list ui panel-log)
    (setf (ui-row ui) max-rows)
    (make-rows ui)
    (write-rows *rows* (ui-row ui) 1 0)
    (say-line "== has no builder")
    (file "MAKE/case.cfg" "src=MAKE/tree
builder=MAKE/none
")
    (start ui)
    (machine-open ui (machine-of "ps1") 0)
    (write-rows *rows* (ui-row ui) 1 0))
  0)
