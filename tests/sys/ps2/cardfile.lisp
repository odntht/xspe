;;;; cardfile.lisp - a memory card and its file (mcard.lisp): a disk that is full, a file that is no card's.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; On a full disk no card can be made: that is said, no part of a file stays, and a second later, with room again,
;;;; the card is written. A game's save on a full disk is said too, and written with room again. A save that finds no
;;;; room to the run's end is lost, with a word; the saves before it stay. A file that is shorter than a card, and one
;;;; that cannot be read (a folder of its name), stop the run and stay as they are. The disk is the platform's own, a
;;;; limit on its files (tests/run/cardstate.c).

(in-package :core)
(defhost host-test-cardstate ((machine (unsigned-byte 32)) (what (unsigned-byte 32))) nil nil)

(in-package :sys.ps2)

(defmacro path (s)
  `(progn ,@(loop for c across s for k from 0 collect `(ram-write8 (+ #x200000 ,k) ,(char-code c)))
          (ram-write8 (+ #x200000 ,(length s)) 0)
          #x200000))
(defmacro platform (what) `(core::host-test-cardstate 3 ,what))
(defmacro heading (s) `(progn (host-write-string ,(concatenate 'string "-- " s)) (host-newline)))
(defun t-say (what n)
  (declare (type string what) (type (signed-byte 64) n))
  (host-write-string what) (host-write-string ": ") (host-write-dec n) (host-newline))

(defmacro t-save (dir byte)
  "a game saves 5000 bytes in a directory of its own"
  `(progn (mcfs-open 0 (path ,dir) #x40)
          (let ((h (wrap 32 (mcfs-open 0 (path ,(concatenate 'string dir "/data")) #x203))))
            (declare (type (unsigned-byte 32) h))
            (dotimes (i 5000) (ram-write8 (+ #x210000 i) ,byte))
            (t-say ,(format nil "~A written" dir) (mcfs-write h #x210000 5000))
            (mcfs-close h))))

(defmacro t-count (file byte)
  "how many bytes BYTE the card's FILE has, or MCMAN's error"
  `(let ((h (mcfs-open 0 (path ,file) 1)) (n 0))
     (declare (type (signed-byte 64) h n))
     (if (< h 0)
         (setq n h)
         (progn (dotimes (i 8192) (ram-write8 (+ #x210000 i) 0))
                (mcfs-read (wrap 32 h) #x210000 8192)
                (dotimes (i 8192) (when (= (ram-read8 (+ #x210000 i)) ,byte) (setq n (+ n 1))))
                (mcfs-close (wrap 32 h))))
     (t-say ,file n)))

(defun t-blanks (n) (declare (type (unsigned-byte 32) n)) (dotimes (k n) (mc-step) (mc-flush-late)) nil)
(defun t-run ()
  "a run begins with --cards"
  (stage-reset) (mc-reset) (setq *mc-buf* 0)
  (t-say "the card opened" (mc-open 0)) nil)

(define-entry main "main" ()
  (platform 0)
  (heading "no card yet, and the disk is full")
  (platform 5)
  (t-run)
  (platform 9)
  (t-blanks 60)
  (platform 6)
  (heading "room again")
  (t-blanks 1)
  (platform 9)
  (t-save "/ONE" 65)
  (heading "full again")
  (platform 5)
  (t-save "/TWO" 66)
  (t-blanks 130)
  (platform 6)
  (heading "room again")
  (t-blanks 60)
  (heading "full to the end of the run")
  (platform 5)
  (t-save "/THREE" 67)
  (save-files-last (mc-flush-late))
  (platform 6)
  (heading "the next run")
  (t-run)
  (t-count "/ONE/data" 65)
  (t-count "/TWO/data" 66)
  (t-count "/THREE/data" 67)
  (heading "a file of ten bytes")
  (platform 7)
  (t-run)
  (platform 9)
  (heading "a folder of its name")
  (platform 8)
  (t-run)
  (platform 0))
