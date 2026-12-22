;;;; cardstate.lisp - save states and the memory cards: what a card holds is the run's (DEFINE-SLOT-CARDS, card.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; All games share a card's file. Game A has a file half written, and a frame of its own card code half sent, when a
;;;; state is made. Loaded with the card as it was, both go on. Then game B saves, and the state is loaded again: the
;;;; slot is empty for 60 vertical blanks, the frame gets no answer, A's open file takes nothing, and then the card is a
;;;; new one to the game (its FLAG byte, 08h). A saves again. The next run finds every file whole. Last a run without
;;;; cards loads the state: it has none, and the file stays as it is. The states are the platform's
;;;; (tests/run/cardstate.c).

(in-package :core)
(define-state :packages (:sys.ps1 :sys.ps1.bios))
(defhost host-test-cardstate ((machine (unsigned-byte 32)) (what (unsigned-byte 32))) nil nil)

(in-package :sys.ps1.bios)

(defconstant +name+ #x10000)
(defconstant +data+ #x12000)
(defmacro name (s)
  `(progn ,@(loop for c across s for k from 0 collect `(wr8 (+ +name+ ,k) ,(char-code c)))
          (wr8 (+ +name+ ,(length s)) 0)
          +name+))
(defmacro platform (what) `(core::host-test-cardstate 1 ,what))
(defun t-say (what n)
  (declare (type string what) (type u32 n))
  (host-write-string what) (host-write-string ": ") (host-write-dec (sext 32 n)) (host-newline))

(defun t-put (fd byte n)
  (declare (type u32 fd byte n))
  (dotimes (i n) (wr8 (+ +data+ i) byte))
  (f-write fd +data+ n))

(defmacro t-save (name byte)
  "a game saves 1024 bytes in a file of its own"
  `(let ((fd (f-open (name ,name) #x10200)))
     (declare (type u32 fd))
     (t-say ,(format nil "~A written" name) (t-put fd ,byte 1024))
     (f-close fd)
     (sys.ps1::card-flush)))

(defun t-count (fd byte)
  "how many bytes BYTE the file open as FD has, or -1"
  (declare (type u32 fd byte))
  (if (= fd #xFFFFFFFF)
      fd
      (let ((n 0))
        (declare (type u32 n))
        (f-read fd +data+ 8192)
        (dotimes (i 8192) (when (= (rd8 (+ +data+ i)) byte) (setq n (+ n 1))))
        (f-close fd)
        n)))

(defun t-send (from to)
  "bytes FROM to TO - 1 of the transfer that writes frame 900 full of 52h -> the last answer, + 256 when it is
   acknowledged"
  (declare (type u32 from to))
  (let ((r 0))
    (declare (type u32 r))
    (loop for i from from below to
          do (let ((b (cond ((= i 0) #x81) ((= i 1) #x57) ((= i 4) 3) ((= i 5) #x84) ((and (>= i 6) (< i 134)) #x52)
                            ((= i 134) (logxor 3 #x84)) (t 0))))
               (setq r (sys.ps1::sio-answer b))
               (when (= sys.ps1::*sio-ack* 1) (setq r (+ r 256)))))
    r))

(defun t-load ()
  "the state loaded, and what the machine does then (main.lisp's MACHINE-LOADED)"
  (platform 2)
  (dotimes (p 2)
    (when (= (sys.ps1::card-loaded p) 1)
      (sys.ps1::card-changed p)
      (bu-changed p)))
  (t-say "cards in slot 1" (aref *card-on* 0))
  nil)

(define-entry main "main" ()
  (platform 0)
  (stage-reset)
  (card-open 0)
  (let ((half (f-open (name "bu00:HALF") #x10200)))
    (declare (type u32 half))
    (t-say "A, the first half written" (t-put half 65 256))
    (setq sys.ps1::*sio-step* 0)
    (t-say "a frame, its first 50 bytes sent" (t-send 0 50))
    (sys.ps1::card-flush)
    (sys.ps1::cards-note)
    (platform 1)
    (host-write-string "-- the same card") (host-newline)
    (t-load)
    (t-say "the frame's other bytes sent" (t-send 50 138))
    (t-say "A, the second half written" (t-put half 65 256))
    (f-close half)
    (sys.ps1::card-flush)
    (host-write-string "-- game B has saved since") (host-newline)
    (t-save "bu00:BSAVE" 66)
    (platform 3)
    (t-load)
    (t-say "the frame's other bytes sent" (t-send 50 138))
    (setq sys.ps1::*sio-step* 0)
    (t-say "a new transfer" (t-send 0 1))
    (t-say "A, the second half written" (t-put half 65 256))
    (dotimes (k 59) (sys.ps1::cards-step))
    (t-say "59 vertical blanks later, cards in slot 1" (aref *card-on* 0))
    (sys.ps1::cards-step)
    (t-say "one more, cards in slot 1" (aref *card-on* 0))
    (t-say "its FLAG byte" (aref sys.ps1::*card-flag* 0))
    (t-say "A, the second half written" (t-put half 65 256))
    (sys.ps1::card-flush)
    (platform 4)
    (t-save "bu00:ASAVE" 67)
    (host-write-string "-- the next run") (host-newline)
    (card-open 0)
    (t-say "HALF's bytes" (t-count (f-open (name "bu00:HALF") 1) 65))
    (t-say "BSAVE's bytes" (t-count (f-open (name "bu00:BSAVE") 1) 66))
    (t-say "ASAVE's bytes" (t-count (f-open (name "bu00:ASAVE") 1) 67))
    (t-say "the frame's byte" (aref *card-data* (* 900 128)))
    (host-write-string "-- a run without cards") (host-newline)
    (setf (aref sys.ps1::*card-has* 0) 0 (aref *card-on* 0) 0)
    (platform 3)
    (t-load)
    (dotimes (k 60) (sys.ps1::cards-step))
    (t-say "60 vertical blanks later, cards in slot 1" (aref *card-on* 0))
    (t-say "A, the second half written" (t-put half 65 256))
    (sys.ps1::card-flush)
    (platform 4)))
