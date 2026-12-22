;;;; child.lisp - children that run beside the program (src/lib/hosts.lisp, HOST-CHILD-START and on), lowered.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The children are lines of a shell: the program's first argument, /bin/sh without one. Slot 0 prints on both of its
;;;; outputs, waits, prints again and ends with 7, while slot 1 has printed and ended long before; each has its own
;;;; words. Slot 2 starts a child of its own and waits for a minute: stopped, both end at once, and the pipe with them.
;;;; A slot in use, one that has none and a program that is not there are answered as hosts.lisp says.
(in-package :lib)

(declaim (type u32 *ch-n* *ch-shell-n*))
(defparameter *ch-n* 0)
(defparameter *ch-shell-n* 0)
(defconstant ch-at #x20000)
(defconstant ch-shell #x28000)

(defmacro ch-start (what slot &rest words)
  "the command of WORDS (a T: the shell) started in SLOT, and its answer said after WHAT"
  `(progn (setq *ch-n* 0)
          ,@(loop for w in words
                  collect `(progn ,(if (eq w t)
                                       `(progn (guest-move (+ ch-at *ch-n*) ch-shell *ch-shell-n*)
                                               (setq *ch-n* (+ *ch-n* *ch-shell-n*)))
                                       `(setq *ch-n* (+ *ch-n* (put-literal (+ ch-at *ch-n*) ,w))))
                                  (mem-write 8 (+ ch-at *ch-n*) 0)
                                  (setq *ch-n* (+ *ch-n* 1))))
          (say 0 ,what (dec (host-child-start ,slot ch-at *ch-n*)))))

(defun ch-drain (slot)
  "all that SLOT prints until it prints no more, then its end"
  (declare (type u32 slot))
  (let ((n 0) (turns 0))
    (declare (type s32 n) (type u32 turns))
    (loop
      (setq n (host-child-read slot #x30000 4096))
      (when (< n 0) (return))
      (if (= n 0)
          (progn (setq turns (+ turns 1))
                 (when (> turns 1500) (host-write-string "NO END") (return))
                 (run:host-sleep-usec 10000))
          (host-write-bytes #x30000 (wrap 32 n))))
    (say 0 "slot " (udec slot) " ended: " (dec (host-child-end slot)))))

(define-entry main "main" ()
  (let ((n (host-arg 0 ch-shell 4096)))
    (declare (type s32 n))
    (setq *ch-shell-n* (if (> n 0) (wrap 32 n) (put-literal ch-shell "/bin/sh"))))
  (ch-start "start: " 0 t "-c" "echo one; echo two >&2; sleep 0.3; echo three; exit 7")
  (ch-start "start: " 1 t "-c" "echo \"$1\"; read x || echo nothing to read" "sh" "a word with spaces")
  (ch-start "in use: " 1 t "-c" "echo never")
  (ch-drain 1)
  (ch-drain 0)
  (ch-start "start: " 2 t "-c" "sleep 59 & echo waits; wait")
  (loop while (= 0 (host-child-read 2 #x30000 4096)) do (run:host-sleep-usec 10000))
  (host-child-stop 2)
  (ch-drain 2)
  (say 0 "none there: " (dec (host-child-read 2 #x30000 4096)) " " (dec (host-child-end 2)))
  (ch-start "no program: " 3 "/nowhere/no-program")
  (ch-start "no slot: " 4 t)
  (host-child-stop 3))
