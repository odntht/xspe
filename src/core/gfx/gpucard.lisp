;;;; gpucard.lisp - what a system gives a raw GPU presenter: a card, its memory, a channel, and work that ends.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The names and what they promise. Each way to a card defines them once (hostisa/nvrm/card.lisp for Linux,
;;;; hostisa/d3dkmt/card.lisp for Windows), and a build loads one of them. What the words in the memory mean is the
;;;; card's own affair and is written above these calls, once for every system.
;;;;
;;;;   (card-open)                 1, or 0: CARD-SAY-REFUSAL prints why
;;;;   (card-close)                everything given back, whatever is open
;;;;   (card-work kind)            the number that says how the card takes work of KIND, +WORK-COMPUTE+ or +WORK-3D+;
;;;;                               0: not at all. Only the chip's own description knows its meaning
;;;;   (card-chip)                 the chip's generation, a number of the same kind
;;;;   (channel-open bytes)        1 or 0. It makes block 1, the workspace, with BYTES for the caller from (channel-room) on
;;;;   (channel-stop)              the card runs nothing of it any more, also after work that hung: blocks may be closed
;;;;   (block-open bytes effect reads)
;;;;                               a block, or 0. EFFECT +BLOCK-DIRECT+: the processor writes it in place.
;;;;                               READS 1: the processor reads it back, so it may not be memory that is slow to read
;;;;   (block-close b)
;;;;   (block-address b)           its address for the card. The processor's is never given out
;;;;   (block-bytes b)
;;;;   (block-read32 b offset)  (block-write32 b offset value)
;;;;   (block-write-words b offset words first count)
;;;;   (fence-next)                the value that ends the next work
;;;;   (fence-address)             where the work has to release that value; 0: the system does it
;;;;   (submit b offset bytes)     1 or 0. Everything written before it is there for the card
;;;;   (wait value ms)             +WAIT-PASSED+, +WAIT-LATE+ or +WAIT-DEAD+: nothing ends on this channel any more, and
;;;;                               (wait-reason) is the system's number for it

(defpackage :gpucard
  (:use :cl :core)
  (:export
    #:+work-compute+ #:+work-3d+ #:+block-direct+ #:+wait-late+ #:+wait-passed+ #:+wait-dead+
    #:card-open #:card-close #:card-say-refusal #:card-work #:card-chip
    #:channel-open #:channel-room #:channel-stop
    #:block-open #:block-close #:block-address #:block-bytes #:block-read32 #:block-write32 #:block-write-words
    #:fence-next #:fence-address #:submit #:wait #:wait-reason))

(in-package :gpucard)

(defconstant +work-compute+ 1)
(defconstant +work-3d+ 2)
(defconstant +block-direct+ 1)
(defconstant +wait-late+ 0)
(defconstant +wait-passed+ 1)
(defconstant +wait-dead+ 2)
