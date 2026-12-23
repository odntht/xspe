;;;; gpucard.lisp - what a system gives a raw GPU presenter: a card, its memory, a channel, and work that ends.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The names and what they promise. What the words in the memory mean is the card's own affair and is written above
;;;; these calls, once for every system. A WAY to a card is the package that defines them for one system and one kind
;;;; of card: hostisa/nvrm/card.lisp (NVIDIA on Linux), hostisa/d3dkmt/card.lisp (NVIDIA on Windows),
;;;; hostisa/amdgpu/card.lisp (AMD on Linux). It keeps nothing in a variable: its functions take a CARD structure of its
;;;; own. DEFINE-CARDS says which cards a build has, one for each GPU slot (docs/multigpu.md). In the calls below CARD is
;;;; the slot's number. A constant one goes straight to its way, and one that the build has not stops the build; any other
;;;; is looked up at every call, also in a build with one card, and a card that is not there does nothing and answers 0
;;;; (WAIT: +WAIT-DEAD+, WORK-ALIGN: 4).
;;;;
;;;;   (card-open card place)      1, or 0. PLACE is PCI-PLACE's number for where the card is on the bus; +ANY-PLACE+: the
;;;;                               first one that this way finds, and all that a card without such a bus can be asked for
;;;;   (card-say-refusal card)     prints why the last CARD-OPEN, CHANNEL-OPEN, BLOCK-OPEN or SUBMIT that refused did so, or
;;;;                               why the channel does not take every kind of work
;;;;   (card-say card)             prints what the card is
;;;;   (card-close card)           everything given back, whatever is open
;;;;   (card-chip card)            the chip's generation, a number that only its own description knows the meaning of
;;;;   (card-work card kind)       and one that says how it takes work of KIND; 0: not at all. The kinds are bits, so that a
;;;;                               device of another sort (an NPU) adds its own: +WORK-COMPUTE+, +WORK-3D+
;;;;   (channel-open card kinds bytes)
;;;;                               the kinds of work, of the sum KINDS, that can be submitted now; 0: none. One queue may take
;;;;                               them all, or each has its own.
;;;;                               It makes block 1, the workspace, with BYTES for the caller from (channel-room card) on
;;;;   (channel-stop card)         1: the card runs nothing of it any more, also after work that hung, and blocks may be
;;;;                               closed; 0: this way can only close the card as a whole
;;;;                               The blocks stay open. Before CHANNEL-OPEN is called again, all of them have to be closed,
;;;;                               block 1 too
;;;;   (block-open card bytes effect reads)
;;;;                               a block, or 0. EFFECT +BLOCK-DIRECT+: the processor writes it in place; +BLOCK-UPLOAD+: what
;;;;                               it writes is brought there by the next SUBMIT (no way has it yet, and refuses it);
;;;;                               +BLOCK-CARD+: the card's own memory, which the processor does not reach: only the card's work
;;;;                               fills and reads it, BLOCK-READ32 answers 0 and a write does nothing. A way without such
;;;;                               memory refuses it, and the caller takes +BLOCK-DIRECT+.
;;;;                               READS 1: the processor reads it back, so it may not be memory that is slow to read. 0: it may,
;;;;                               where the card then reads faster what the processor wrote
;;;;   (block-close card b)        not before all work that was submitted has passed, or the channel is stopped
;;;;   (block-address card b)      its address for the card. The processor's is never given out
;;;;   (block-bytes card b)
;;;;   (block-read32 card b offset)  (block-write32 card b offset value)
;;;;   (block-write-words card b offset words first count)
;;;;                               COUNT words of the array WORDS from its word FIRST on: a word buffer of the caller's
;;;;                               (DEFINE-WORDS), whose own call for this looks at its end
;;;;
;;;;   (work-align card)           where work begins in its block and how long it is are multiples of this many bytes, a power of
;;;;                               two: what is left of the last one is filled by the caller, with what this card passes over
;;;;
;;;; Work. KIND is one of the kinds that CHANNEL-OPEN answered. Work of one kind ends in the order it was submitted in, so
;;;; that a value that passed says it of all before it; values of two kinds are not to be compared. A system that waits for
;;;; a buffer or an event and not for a number (Intel's, Mali's) keeps in its way which one belongs to a value.
;;;;   (fence-next card kind)      the value that ends the next work of KIND, for a card whose work writes it itself; 0: the
;;;;                               system counts, and the value is known from SUBMIT only
;;;;   (fence-address card kind)   where the work has to release that value; 0: the system does it
;;;;   (submit card kind b offset bytes)
;;;;                               the value to WAIT for, or 0: refused. A value is never 0: a way whose system could count to
;;;;                               0 has to give another number for it. Every way takes work that lies in block 1, the
;;;;                               workspace; whether another block will do is the way's (NVIDIA's refuse it).
;;;;                               Everything that the processor wrote before is there for the card, and the work may use every
;;;;                               open block: a system that wants a list of them is given all
;;;;   (wait card kind value ms)   +WAIT-PASSED+: the work is through, and what it wrote is there for BLOCK-READ32, for which the
;;;;                               way throws away what the processor still holds of it. +WAIT-LATE+: not yet. +WAIT-DEAD+: nothing
;;;;                               ends here any more, and (wait-reason card) is the system's number for it. A way that is not
;;;;                               told so (NVIDIA on Linux) says +WAIT-LATE+ of a hung card
;;;;
;;;; These have their place, and most ways have them not yet: each is refused by name (LACKS) and answers 0. AMD's has
;;;; BLOCK-FROM-GUEST and BLOCK-TO-GUEST.
;;;;   (block-share card b)        a number by which another card of this program takes the block
;;;;   (block-take card shared bytes)  that block here; 0: these two cannot share, and the caller copies it
;;;;   (fence-share card kind)     the same for the fence, so that the other card waits and not the processor
;;;;   (card-screen card)          1: a screen hangs on this card
;;;;   (block-from-guest card b offset ea bytes)  (block-to-guest card b offset ea bytes)
;;;;                               many bytes at once from the guest's memory into the block, and back -> 1; 0 where they do
;;;;                               not lie in the block
;;;;   (block-of-guest card ea bytes)
;;;;                               the guest's own memory as a block, without a copy: for a chip that shares its memory

(defpackage :gpucard
  (:use :cl :core)
  (:export
    #:+work-compute+ #:+work-3d+ #:+block-direct+ #:+block-upload+ #:+block-card+ #:+wait-late+ #:+wait-passed+ #:+wait-dead+ #:+any-place+
    #:pci-place #:define-cards #:lacks #:define-words #:+words+
    #:card-open #:card-close #:card-say-refusal #:card-say #:card-work #:card-chip #:card-screen
    #:channel-open #:channel-room #:channel-stop #:work-align
    #:block-open #:block-close #:block-address #:block-bytes #:block-read32 #:block-write32 #:block-write-words
    #:block-share #:block-take #:block-from-guest #:block-to-guest #:block-of-guest
    ;; for the ways
    #:say-refused #:effect-refusal #:+refused-blocks+ #:+refused-kind+ #:+refused-place+
    #:fence-next #:fence-address #:fence-share #:submit #:wait #:wait-reason))

(in-package :gpucard)

(defconstant +work-compute+ 1)
(defconstant +work-3d+ 2)
(defconstant +block-direct+ 1)
(defconstant +block-upload+ 2)
(defconstant +block-card+ 3)
(defconstant +wait-late+ 0)
(defconstant +wait-passed+ 1)
(defconstant +wait-dead+ 2)
(defconstant +any-place+ #xFFFFFFFF)

(defconstant +words+ 4096 "of a word buffer: the largest program the presenters have takes 6 KiB")
(defmacro define-words (name)
  "a word buffer of this program's own memory, which the descriptions of packets, descriptors and programs write with:
   *NAME-WORDS*, and NAME-WORDS-SET32 (at value), -SET64 and -GET32 (at), AT in bytes, -CLEAR (bytes), and
   NAME-WORDS-PUT (card b offset first count), the words from FIRST on into a block. One for each user: two cards on two
   threads would write over each other in one. Past its end nothing is written, and that is said once"
  (flet ((name (f) (intern (format nil f name) *package*)))
    (let ((words (name "*~A-WORDS*")) (over (name "*~A-WORDS-OVER*")) (end (name "~A-WORDS-END")))
      `(progn
         (declaim (type (simple-array u32 (,+words+)) ,words) (type u32 ,over))
         (defvar ,words (make-array ,+words+ :element-type 'u32 :initial-element 0))
         (defparameter ,over 0)
         (defun ,end ()
           (when (= ,over 0)
             (setq ,over 1)
             (host-write-string ,(format nil "gpucard: the word buffer ~(~A~) ends at ~D bytes, and more was asked of it" name (* 4 +words+)))
             (host-newline))
           nil)
         (defun ,(name "~A-WORDS-SET32") (at value)
           (declare (type u32 at value))
           (if (< (ash at -2) ,+words+) (setf (aref ,words (ash at -2)) value) (,end))
           nil)
         (defun ,(name "~A-WORDS-GET32") (at)
           (declare (type u32 at))
           (when (>= (ash at -2) ,+words+) (,end) (return-from ,(name "~A-WORDS-GET32") 0))
           (aref ,words (ash at -2)))
         (defun ,(name "~A-WORDS-SET64") (at value)
           (declare (type u32 at) (type u64 value))
           (,(name "~A-WORDS-SET32") at (wrap 32 value))
           (,(name "~A-WORDS-SET32") (+ at 4) (wrap 32 (ash value -32)))
           nil)
         (defun ,(name "~A-WORDS-CLEAR") (bytes)
           (declare (type u32 bytes))
           (when (> bytes ,(* 4 +words+)) (,end))
           (dotimes (i (min ,+words+ (ash bytes -2))) (setf (aref ,words i) 0))
           nil)
         (defun ,(name "~A-WORDS-PUT") (card b offset first count)
           (declare (type u32 card b offset first count))
           (if (> (+ (wrap 64 first) (wrap 64 count)) ,+words+)
               (,end)
               (block-write-words card b offset ,words first count))
           nil)))))

;;; why a call refused, for the reasons that every way has: a way keeps the number and says its own below 100

(defconstant +refused-blocks+ 100)
(defconstant +refused-effect+ 101)
(defconstant +refused-upload+ 102)
(defconstant +refused-kind+ 103)
(defconstant +refused-place+ 104)
(defconstant +refused-card+ 105)
(defun say-refused (why detail)
  "1 when WHY is one of these, and it is printed; 0 for a way's own"
  (declare (type u32 why detail))
  (case why
    (0 (host-write-string "no reason"))
    (100 (host-write-string "no room for one more block than ") (host-write-udec detail))
    (101 (host-write-string "no such effect of a block: ") (host-write-udec detail))
    (102 (host-write-string "no block with an upload yet"))
    (105 (host-write-string "no block in the card's own memory yet"))
    (103 (host-write-string "no channel takes work of the kind ") (host-write-udec detail))
    (104 (host-write-string "work has to lie in block 1, and not in ") (host-write-udec detail))
    (t (return-from say-refused 0)))
  1)
(defun effect-refusal (effect)
  "the reason to refuse a block of EFFECT, or 0, for a way that has +BLOCK-DIRECT+ alone"
  (declare (type u32 effect))
  (cond ((= effect +block-direct+) 0) ((= effect +block-upload+) +refused-upload+) ((= effect +block-card+) +refused-card+)
        (t +refused-effect+)))

(defmacro pci-place (domain bus device function)
  "a place on the bus as one number, DDDD:BB:DD.F"
  `(logior (ash ,domain 16) (ash ,bus 8) (ash ,device 3) ,function))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *card-calls*
    '((card-open 0 (place u32)) (card-close nil) (card-say-refusal nil) (card-say nil) (card-chip 0) (card-work 0 (kind u32))
      (card-screen 0)
      (channel-open 0 (kinds u32) (bytes u32)) (channel-room 0) (channel-stop 0) (work-align 4)
      (block-open 0 (bytes u32) (effect u32) (reads u32)) (block-close nil (b u32)) (block-address 0 (b u32))
      (block-bytes 0 (b u32)) (block-read32 0 (b u32) (offset u32)) (block-write32 nil (b u32) (offset u32) (value u32))
      (block-write-words nil (b u32) (offset u32) (words (simple-array u32 (4096))) (first u32) (count u32))
      (block-share 0 (b u32)) (block-take 0 (shared u32) (bytes u32))
      (block-from-guest 0 (b u32) (offset u32) (ea u32) (bytes u32)) (block-to-guest 0 (b u32) (offset u32) (ea u32) (bytes u32))
      (block-of-guest 0 (ea u32) (bytes u32))
      (fence-next 0 (kind u32)) (fence-address 0 (kind u32)) (fence-share 0 (kind u32))
      (submit 0 (kind u32) (b u32) (offset u32) (bytes u32)) (wait 2 (kind u32) (value u64) (ms u32)) (wait-reason 0))
    "(name what-no-card-answers (argument type) ...)")
  (defvar *build-cards* nil "the ((number way) ...) of DEFINE-CARDS")
  (defun way-symbol (name way)
    (or (find-symbol (symbol-name name) (find-package way))
        (error "gpucard: ~A has no ~A" way name)))
  (defun card-variable (n) (intern (format nil "*CARD-~D*" n) :gpucard))
  (defun by-number (name) (intern (format nil "~A-BY-NUMBER" name) :gpucard))
  (defun constant-number (form)
    "the number that FORM is when the build is made, or nil"
    (cond ((integerp form) form)
          ((and (symbolp form) (constantp form) (boundp form) (integerp (symbol-value form))) (symbol-value form)))))

(defmacro define-card-calls ()
  "the calls: a constant card's goes to its way, any other's to the function that looks the number up"
  `(progn
     ,@(loop for (name nil . args) in *card-calls*
             for names = (mapcar #'first args)
             collect `(defmacro ,name (card ,@names)
                        (let ((n (constant-number card)))
                          (cond ((or (null n) (null *build-cards*)) (list ',(by-number name) card ,@names))
                                ((assoc n *build-cards*)
                                 (list (way-symbol ',name (second (assoc n *build-cards*))) (card-variable n) ,@names))
                                (t (error "gpucard: ~A of card ~D, which this build has not" ',name n))))))))
(define-card-calls)

(defmacro define-cards (&rest cards)
  "CARDS are (NUMBER WAY): the build's cards, and the functions that find them by a number that only the run knows"
  `(progn
     (eval-when (:compile-toplevel :load-toplevel :execute) (setq *build-cards* ',cards))
     ,@(loop for (n way) in cards
             collect `(declaim (type ,(way-symbol 'card way) ,(card-variable n)))
             collect `(defvar ,(card-variable n) (,(way-symbol 'make-card way))))
     ,@(loop for (name no . args) in *card-calls*
             for names = (mapcar #'first args)
             collect `(defun ,(by-number name) (card ,@names)
                        (declare (type u32 card) ,@(loop for (a type) in args collect `(type ,type ,a)))
                        (case card
                          ,@(loop for (n way) in cards collect `(,n (,(way-symbol name way) ,(card-variable n) ,@names)))
                          (t ,no))))))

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
