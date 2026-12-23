;;;; childwords.lisp - a child's path and words with letters outside ASCII (src/lib/hosts.lisp, HOST-CHILD-START and HOST-EXEC-RUN), lowered.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The child is this program again, copied into a folder whose name has a Latin letter with an accent and two Chinese
;;;; ones, under a name of the same kind. It takes its words as every kit does (HOST-ARG) and says their bytes, of a path
;;;; those after the last stroke, and how long the file of that name is: so a word that came in other letters shows twice.
(in-package :lib)

(defconstant cw-program #x20000)
(defconstant cw-copy #x22000)
(defconstant cw-file #x24000)
(defconstant cw-words #x26000)
(defconstant cw-block #x30000)

(defmacro cw-put (at &rest parts)
  "PARTS, strings of ASCII and lists of bytes, at AT -> how many bytes"
  (let ((bytes (loop for p in parts append (if (stringp p) (map 'list #'char-code p) p))))
    `(progn ,@(loop for b in bytes for k from 0 collect `(mem-write 8 (+ ,at ,k) ,b)) ,(length bytes))))
;; UTF-8: a capital A with an acute accent and "rvore ", then the two of "Japan"; a c with a cedilla, an a with a tilde
(defmacro cw-folder-name (at) `(cw-put ,at (#xC3 #x81) "rvore " (#xE6 #x97 #xA5 #xE6 #x9C #xAC)))
(defmacro cw-copy-name (at) `(cw-put ,at (#xC3 #xA7) "opy.exe"))
(defmacro cw-file-name (at) `(cw-put ,at "A" (#xC3 #xA7 #xC3 #xA3) "o " (#xE6 #x97 #xA5 #xE6 #x9C #xAC) ".bin"))

(defun cw-last-name (at n stroke)
  "where the last name of the N-byte path at AT begins: behind its last / or STROKE"
  (declare (type u32 at n stroke))
  (let ((from 0))
    (declare (type u32 from))
    (dotimes (i n from) (let ((c (mem-read 8 (+ at i)))) (when (or (= c 47) (= c stroke)) (setq from (+ i 1)))))))

(defun cw-say ()
  "the child: each of its words after the first"
  (loop for i of-type u32 from 1 do
    (let ((n (host-arg i cw-file 4096)))
      (declare (type s32 n))
      (when (< n 0) (return))
      (let* ((from (cw-last-name cw-file (wrap 32 n) 47)) (h (host-file-open cw-file (wrap 32 n))))
        (declare (type u32 from) (type s32 h))
        (host-write-string "word:")
        (loop for k of-type u32 from from below (wrap 32 n) do (host-write-string " ") (host-write-hex (mem-read 8 (+ cw-file k)) 2))
        (if (>= h 0)
            (progn (host-write-string ", a file of ") (host-write-dec (wrap 64 (host-file-size (wrap 32 h)))) (host-write-string " bytes") (host-file-close (wrap 32 h)))
            (host-write-string ", no file"))
        (host-newline)))))

(defun cw-copy-program (n m)
  "this program, whose name has N bytes, to CW-COPY, a name of M -> 1, or 0"
  (declare (type u32 n m))
  (let ((from (host-file-open cw-program n)) (to (host-file-create cw-copy m)) (at 0) (got 1))
    (declare (type s32 from to) (type u64 at) (type s64 got))
    (when (or (< from 0) (< to 0)) (return-from cw-copy-program 0))
    (loop (setq got (host-file-read (wrap 32 from) at cw-block #x10000))
          (when (<= got 0) (return))
          (when (/= got (host-file-write (wrap 32 to) at cw-block (wrap 32 got))) (return-from cw-copy-program 0))
          (setq at (+ at (wrap 64 got))))
    (host-file-close (wrap 32 from))
    (host-file-close (wrap 32 to))
    (if (and (= got 0) (= 0 (host-file-chmod-exec cw-copy m))) 1 0)))

(define-entry main "main" ()
  (when (and (= 3 (host-arg 0 cw-file 4096)) (= 115 (mem-read 8 cw-file))) (cw-say) (return-from main)) ; say
  (let* ((n (host-program cw-program 4000)) (dir 0) (copy 0) (file 0) (words 0))
    (declare (type s32 n) (type u32 dir copy file words))
    (when (<= n 0) (host-write-string "no name of its own") (host-newline) (return-from main))
    (setq dir (cw-last-name cw-program (wrap 32 n) 92))
    (guest-move cw-copy cw-program dir)
    (setq copy (+ dir (cw-folder-name (+ cw-copy dir))))
    (host-file-mkdir cw-copy copy)
    (mem-write 8 (+ cw-copy copy) 47)
    (setq copy (+ copy 1))
    (guest-move cw-file cw-copy copy)
    (setq file (+ copy (cw-file-name (+ cw-file copy))) copy (+ copy (cw-copy-name (+ cw-copy copy))))
    (say 0 "copied: " (udec (cw-copy-program (wrap 32 n) copy)))
    (let ((h (host-file-create cw-file file)))
      (declare (type s32 h))
      (when (>= h 0) (host-file-write (wrap 32 h) 0 cw-file 7) (host-file-close (wrap 32 h))))
    ;; the program, "say", the file, a word with a space, quotes and a stroke at its end, and an empty one
    (guest-move cw-words cw-copy copy)
    (mem-write 8 (+ cw-words copy) 0)
    (setq words (+ copy 1))
    (setq words (+ words (cw-put (+ cw-words words) "say" (0))))
    (guest-move (+ cw-words words) cw-file file)
    (setq words (+ words file))
    (setq words (+ words (cw-put (+ cw-words words) (0) "a \"word\" " (#xC3 #xA9) "\\" (0 0))))
    (say 0 "beside: " (dec (host-child-start 0 cw-words words)))
    (let ((r 0) (turns 0))
      (declare (type s32 r) (type u32 turns))
      (loop (setq r (host-child-read 0 cw-block 4096))
            (when (or (< r 0) (> turns 1500)) (return))
            (if (= r 0) (progn (setq turns (+ turns 1)) (run:host-sleep-usec 10000)) (host-write-bytes cw-block (wrap 32 r)))))
    (say 0 "ended: " (dec (host-child-end 0)))
    (say 0 "in its place: " (dec (host-exec-run cw-words words)))
    (host-file-remove cw-copy copy)
    (host-file-remove cw-file file)))
