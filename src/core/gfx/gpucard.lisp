;;;; gpucard.lisp - what a system gives a raw GPU presenter: a card, its memory, a channel, and work that ends.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The names and what they promise. What the words in the memory mean is the card's own affair and is written above
;;;; these calls, once for every system. A WAY to a card is the package that defines them for one system and one kind
;;;; of card: hostisa/nvrm/card.lisp (NVIDIA on Linux), hostisa/d3dkmt/card.lisp (NVIDIA on Windows). It keeps nothing
;;;; in a variable: its functions take a CARD structure of its own. DEFINE-CARDS says which cards a build has, one for
;;;; each GPU slot (docs/multigpu.md), and makes the calls below: CARD is the slot's number, and which way a call goes
;;;; is known when the build is made. With one card there is no test.
;;;;
;;;;   (card-open card place)      1, or 0. PLACE is PCI-PLACE's number for where the card is on the bus; +ANY-PLACE+: the first
;;;;                               one that this way finds
;;;;   (card-say-refusal card)     prints why the last of the three OPEN calls gave nothing, or not every kind of work
;;;;   (card-say card)             prints what the card is
;;;;   (card-close card)           everything given back, whatever is open
;;;;   (card-chip card)            the chip's generation, a number that only its own description knows the meaning of
;;;;   (card-work card kind)       and one that says how it takes work of KIND; 0: not at all. The kinds are bits, so that a
;;;;                               device of another sort (an NPU) adds its own: +WORK-COMPUTE+, +WORK-3D+
;;;;   (channel-open card kinds bytes)
;;;;                               the kinds of work, of the sum KINDS, that this channel takes; 0: there is no channel.
;;;;                               It makes block 1, the workspace, with BYTES for the caller from (channel-room card) on
;;;;   (channel-stop card)         the card runs nothing of it any more, also after work that hung: blocks may be closed
;;;;   (block-open card bytes effect reads)
;;;;                               a block, or 0. EFFECT +BLOCK-DIRECT+: the processor writes it in place.
;;;;                               READS 1: the processor reads it back, so it may not be memory that is slow to read
;;;;   (block-close card b)
;;;;   (block-address card b)      its address for the card. The processor's is never given out
;;;;   (block-bytes card b)
;;;;   (block-read32 card b offset)  (block-write32 card b offset value)
;;;;   (block-write-words card b offset first count)
;;;;                               COUNT words from the word FIRST of the word buffer on, which is this program's own memory:
;;;;                               (words-set32 at value) and (words-get32 at), AT in bytes, and WORDS-SET64 are what the descriptions of
;;;;                               packets, descriptors and programs write with; (words-clear bytes)
;;;;   (fence-next card)           the value that ends the next work
;;;;   (fence-address card)        where the work has to release that value; 0: the system does it
;;;;   (submit card b offset bytes)  1 or 0. Everything written before it is there for the card
;;;;   (wait card value ms)        +WAIT-PASSED+, +WAIT-LATE+ or +WAIT-DEAD+: nothing ends on this channel any more, and
;;;;                               (wait-reason card) is the system's number for it
;;;;
;;;; Four more have their place, and no way has them yet: each is refused by name (LACKS) and answers 0.
;;;;   (block-share card b)        a number by which another card of this program takes the block
;;;;   (block-take card shared bytes)  that block here; 0: these two cannot share, and the caller copies it
;;;;   (fence-share card)          the same for the fence, so that the other card waits and not the processor
;;;;   (card-screen card)          1: a screen hangs on this card

(defpackage :gpucard
  (:use :cl :core)
  (:export
    #:+work-compute+ #:+work-3d+ #:+block-direct+ #:+wait-late+ #:+wait-passed+ #:+wait-dead+ #:+any-place+
    #:pci-place #:define-cards #:lacks #:words-set32 #:words-set64 #:words-get32 #:words-clear #:+words+ #:*words*
    #:card-open #:card-close #:card-say-refusal #:card-say #:card-work #:card-chip #:card-screen
    #:channel-open #:channel-room #:channel-stop
    #:block-open #:block-close #:block-address #:block-bytes #:block-read32 #:block-write32 #:block-write-words
    #:block-share #:block-take
    #:fence-next #:fence-address #:fence-share #:submit #:wait #:wait-reason))

(in-package :gpucard)

(defconstant +work-compute+ 1)
(defconstant +work-3d+ 2)
(defconstant +block-direct+ 1)
(defconstant +wait-late+ 0)
(defconstant +wait-passed+ 1)
(defconstant +wait-dead+ 2)
(defconstant +any-place+ #xFFFFFFFF)

(defconstant +words+ 4096 "of the word buffer: the largest program the presenters have takes 6 KiB")
(declaim (type (simple-array u32 (4096)) *words*))
(defvar *words* (make-array 4096 :element-type 'u32 :initial-element 0))
(defun words-set32 (at value)
  (declare (type u32 at value))
  (setf (aref *words* (ash at -2)) value)
  nil)
(defun words-get32 (at)
  (declare (type u32 at))
  (aref *words* (ash at -2)))
(defun words-set64 (at value)
  (declare (type u32 at) (type u64 value))
  (words-set32 at (wrap 32 value))
  (words-set32 (+ at 4) (wrap 32 (ash value -32)))
  nil)
(defun words-clear (bytes)
  (declare (type u32 bytes))
  (dotimes (i (ash bytes -2)) (setf (aref *words* i) 0))
  nil)

(defmacro pci-place (domain bus device function)
  "a place on the bus as one number, DDDD:BB:DD.F"
  `(logior (ash ,domain 16) (ash ,bus 8) (ash ,device 3) ,function))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *card-calls*
    '((card-open 0 (place u32)) (card-close nil) (card-say-refusal nil) (card-say nil) (card-chip 0) (card-work 0 (kind u32)) (card-screen 0)
      (channel-open 0 (kinds u32) (bytes u32)) (channel-room 0) (channel-stop nil)
      (block-open 0 (bytes u32) (effect u32) (reads u32)) (block-close nil (b u32)) (block-address 0 (b u32))
      (block-bytes 0 (b u32)) (block-read32 0 (b u32) (offset u32)) (block-write32 nil (b u32) (offset u32) (value u32))
      (block-write-words nil (b u32) (offset u32) (first u32) (count u32))
      (block-share 0 (b u32)) (block-take 0 (shared u32) (bytes u32))
      (fence-next 0) (fence-address 0) (fence-share 0)
      (submit 0 (b u32) (offset u32) (bytes u32)) (wait 0 (value u64) (ms u32)) (wait-reason 0))
    "(name what-no-card-answers (argument type) ...)")
  (defun way-symbol (name way)
    (or (find-symbol (symbol-name name) (find-package way))
        (error "gpucard: ~A has no ~A" way name)))
  (defun card-variable (n) (intern (format nil "*CARD-~D*" n) :gpucard)))

(defmacro define-cards (&rest cards)
  "CARDS are (NUMBER WAY): the build's cards, and the calls that reach them"
  `(progn
     ,@(loop for (n way) in cards
             collect `(declaim (type ,(way-symbol 'card way) ,(card-variable n)))
             collect `(defvar ,(card-variable n) (,(way-symbol 'make-card way))))
     ,@(loop for (name no . args) in *card-calls*
             for names = (mapcar #'first args)
             collect (flet ((call (c) `(,(way-symbol name (second c)) ,(card-variable (first c)) ,@names)))
                       `(defun ,name (card ,@names)
                          (declare (type u32 card) ,@(loop for (a type) in args collect `(type ,type ,a))
                                   ,@(unless (rest cards) '((ignore card))))
                          ,(if (rest cards)
                               `(case card ,@(loop for c in cards collect `(,(first c) ,(call c))) (t ,no))
                               (call (first cards))))))))

(defmacro lacks (way &rest names)
  "WAY, whose package this is, has none of the calls NAMES yet: each says so and answers 0"
  `(progn
     ,@(loop for name in names
             for args = (cddr (find name *card-calls* :key #'first :test #'string=))
             collect `(defun ,name (c ,@(mapcar #'first args))
                        (declare (type ,(intern "CARD" *package*) c) (ignore c ,@(mapcar #'first args)))
                        (host-write-string ,(format nil "gpucard: ~A has no ~(~A~) yet" way name))
                        (host-newline)
                        0))))
