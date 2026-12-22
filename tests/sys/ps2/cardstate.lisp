;;;; cardstate.lisp - save states and the memory cards: what a card holds is the run's (DEFINE-SLOT-CARDS, mcard.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; All games share a card's file. Game A is in the middle of a write, and of a directory's listing through FILEIO,
;;;; when a state is made. Loaded with the card as it was, both go on. Then game B saves, and the state is loaded
;;;; again: the slot is empty for 60 vertical blanks, in which A's write, its listing and a write of sectors fail,
;;;; then the card is a new one to the game (its terminator, GetInfo's -1), A's old handles stay closed, and A saves
;;;; again. The next run finds all three files whole. Last a run without cards loads the state: it has none, and the
;;;; file stays as it is. The states are the platform's (tests/run/cardstate.c).

(in-package :core)
(define-state :packages (:sys.ps2))
(defhost host-test-cardstate ((machine (unsigned-byte 32)) (what (unsigned-byte 32))) nil nil)

(in-package :sys.ps2)

(defmacro path (s)
  `(progn ,@(loop for c across s for k from 0 collect `(ram-write8 (+ #x200000 ,k) ,(char-code c)))
          (ram-write8 (+ #x200000 ,(length s)) 0)
          #x200000))
(defmacro platform (what) `(core::host-test-cardstate 2 ,what))
(defun t-say (what n)
  (declare (type string what) (type (signed-byte 64) n))
  (host-write-string what) (host-write-string ": ") (host-write-dec n) (host-newline))

(defun t-put (h byte n)
  "N bytes BYTE written through handle H -> MCMAN's result"
  (declare (type (unsigned-byte 32) h byte n))
  (dotimes (i n) (ram-write8 (+ #x210000 i) byte))
  (mcfs-write h #x210000 n))

(defmacro t-save (dir byte)
  "a game saves 5000 bytes in a directory of its own"
  `(progn (mcfs-open 0 (path ,dir) #x40)
          (let ((h (wrap 32 (mcfs-open 0 (path ,(concatenate 'string dir "/data")) #x203))))
            (declare (type (unsigned-byte 32) h))
            (t-say ,(format nil "~A written" dir) (t-put h ,byte 5000))
            (mcfs-close h))))

(defun t-count (h byte)
  "how many bytes BYTE the file open as H has, or MCMAN's error"
  (declare (type (signed-byte 64) h) (type (unsigned-byte 32) byte))
  (if (< h 0)
      h
      (let ((n 0))
        (declare (type (signed-byte 64) n))
        (dotimes (i 8192) (ram-write8 (+ #x210000 i) 0))
        (mcfs-read (wrap 32 h) #x210000 8192)
        (dotimes (i 8192) (when (= (ram-read8 (+ #x210000 i)) byte) (setq n (+ n 1))))
        (mcfs-close (wrap 32 h))
        n)))

(defun t-load ()
  "the state loaded, and what the machine does then (main.lisp's MACHINE-LOADED)"
  (platform 2)
  (dotimes (slot 2)
    (when (= (mc-loaded slot) 1) (mcfs-changed slot)))
  (t-say "cards in slot 1" (aref *mc-on* 0))
  nil)

(defun t-erase ()
  "a game's own card code erases a block of sectors (82h) -> 1 when the card answers"
  (setf (aref *mc-sec* 0) 16 (aref *sio2-cmd* 0) #x81 (aref *sio2-cmd* 1) #x82)
  (mc-answer 0 4))

(define-entry main "main" ()
  (platform 0)
  (stage-reset)
  (mc-reset)
  (mc-open 0)
  (mcfs-open 0 (path "/HALF") #x40)
  (let ((half (wrap 32 (mcfs-open 0 (path "/HALF/data") #x203))) (list (wrap 32 (fio-mc-open 0 (path "mc0:/HALF") 1))))
    (declare (type (unsigned-byte 32) half list))
    (t-say "A, the first half written" (t-put half 65 2500))
    (setf (aref *mc-term* 0) #x5A)        ; as MCMAN leaves it on a card it knows
    (setq *mc-known* 1)
    (mc-note)
    (platform 1)
    (host-write-string "-- the same card") (host-newline)
    (t-load)
    (t-say "A, the second half written" (t-put half 65 2500))
    (t-say "the directory's next entry" (fio-mc-dread list 0))
    (mcfs-close half)
    (host-write-string "-- game B has saved since") (host-newline)
    (t-save "/BSAVE" 66)
    (platform 3)
    (t-load)
    (t-say "A, the second half written" (t-put half 65 2500))
    (t-say "the directory's next entry" (fio-mc-dread list 0))
    (t-say "sectors erased" (t-erase))
    (dotimes (k 59) (mc-step))
    (t-say "59 vertical blanks later, cards in slot 1" (aref *mc-on* 0))
    (mc-step)
    (t-say "one more, cards in slot 1" (aref *mc-on* 0))
    (t-say "its terminator" (aref *mc-term* 0))
    (t-say "known to the game" (logand *mc-known* 1))
    (t-say "A, the second half written" (t-put half 65 2500))
    (platform 4)
    (t-save "/ASAVE" 67)
    (host-write-string "-- the next run") (host-newline)
    (mc-reset)
    (mc-open 0)
    (t-say "/HALF's bytes" (t-count (mcfs-open 0 (path "/HALF/data") 1) 65))
    (t-say "/BSAVE's bytes" (t-count (mcfs-open 0 (path "/BSAVE/data") 1) 66))
    (t-say "/ASAVE's bytes" (t-count (mcfs-open 0 (path "/ASAVE/data") 1) 67))
    (host-write-string "-- a run without cards") (host-newline)
    (mc-reset)
    (platform 3)
    (t-load)
    (dotimes (k 60) (mc-step))
    (t-say "60 vertical blanks later, cards in slot 1" (aref *mc-on* 0))
    (t-say "A, the second half written" (t-put half 65 2500))
    (platform 4)))
