;;;; reads.lisp - Lisp files read by ctil's reader and nothing more (check-reads.py).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after the packages of the tree. It evaluates no form of a file: a form is read in the file's package, so
;;;; its parentheses, strings and package names are right or an error names the line. A read-time form (#.) is read
;;;; as the data it is, for its names are the machine's. The caller prints which file comes next, since an error
;;;; ends the run.

(in-package :cl-user)

(defun read-only-this (path start end package read-time)
  "the bytes [START, END) of PATH (END 0: all of it) read in PACKAGE as one list of forms; READ-TIME: some are #."
  (let* ((all (or (%cache-read path) (error "no file ~A" path)))
         (text (concatenate 'string "(" (if (= end 0) all (subseq all start end)) (string #\Newline) ")"))
         (*package* (or (find-package package) (error "there is no package named ~A" package))))
    (when read-time
      (loop with at = 0
            for k = (search "#." text :start2 at)
            while k
            do (setf (char text k) #\Space (char text (1+ k)) #\Space at (+ k 2))))
    (multiple-value-bind (forms stop) (read-from-string text)
      (declare (ignore forms))
      (when (< stop (length text))
        (error "?:~D: read error: one closing parenthesis too many" (1+ (count #\Newline text :end stop)))))))
