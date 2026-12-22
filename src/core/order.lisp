;;;; order.lisp - the order a guest asks for between its memory accesses, and what a host needs to give it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One thread sees its own accesses in its program's order. Another thread that runs at the same time sees them in
;;;; the order the processor keeps, which is four questions, one for each pair of an earlier and a later access to
;;;; plain memory:
;;;;
;;;;   :ll  load, then load      :ls  load, then store
;;;;   :ss  store, then store    :sl  store, then load
;;;;
;;;; A barrier of a guest says which of them it orders, in its description: (order-accesses :ll :ls :ss) is the
;;;; PowerPC's lwsync. A host says which it keeps by itself (x86 all but :sl) and which each of its own barriers orders,
;;;; at what cost. What the guest asks for and the host does not keep is then given by the cheapest barriers that cover
;;;; it (ORDER-COVER): derived for each pair of guest and host, written for none. The recompiler does so for its blocks
;;;; (src/rec/emit.lisp, DEFINE-REC-ORDER); the compiled description calls HOST-BARRIER, which the resolute gives and
;;;; which no compiler moves an access over, in a host that needs no instruction for it too.
;;;;
;;;; A barrier asks for something only where two threads of the guest run at once: in a build with the threads-host
;;;; switch (cmake/switch.cmake). In every other one ORDER-ACCESSES is nothing, and costs nothing. A run of such a build
;;;; may still have its guest threads take turns on one host thread (--deterministic): it says so before it starts
;;;; (*GUESTS-AT-ONCE*), and the C asks no barrier of the host, and a block, made in the run, has none.
;;;;
;;;; An access that carries an order of its own (A64's LDAR and STLR) asks for the same pairs, between itself and the ones
;;;; before or after it: DEFINSN's (:order PAIRS-BEFORE PAIRS-AFTER), a barrier before the access and one after it. What
;;;; reads the instruction's body (isel, the costs) sees the access alone, INSN-ORDERING says the rest.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *order-pairs* '((:ll . 1) (:ls . 2) (:ss . 4) (:sl . 8)) "each pair's bit in an order's mask")

  (defun order-mask (pairs)
    "the mask of PAIRS, a list of :ll :ls :ss :sl"
    (let ((m 0))
      (dolist (p pairs m)
        (setq m (logior m (or (cdr (assoc p *order-pairs*))
                              (error "~S is no pair of accesses: an order is of ~{~S~^ ~}" p
                                     (mapcar #'car *order-pairs*))))))))

  (defun order-cover (need keeps barriers)
    "the cheapest of BARRIERS ((pairs cost . what) ...) that together order each pair of the mask NEED which the host
     does not keep (KEEPS, a list of pairs), as a list of their WHAT; nil when it keeps them all"
    (let ((want (logandc2 need (order-mask keeps))) (best nil) (price nil))
      (when (= want 0) (return-from order-cover nil))
      (dotimes (set (ash 1 (length barriers)))
        (let ((got 0) (cost 0) (whats nil))
          (loop for (pairs c . what) in barriers for i from 0
                when (logbitp i set)
                  do (setq got (logior got (order-mask pairs)) cost (+ cost c)) (push what whats))
          (when (and (= (logandc2 want got) 0) (or (null price) (< cost price)))
            (setq best (nreverse whats) price cost))))
      (or best
          (error "no barrier of the host orders ~{~S~^ ~}: it has ~{~S~^, ~}"
                 (loop for (p . b) in *order-pairs* when (logtest b want) collect p) (mapcar #'car barriers))))))

;; the accesses before this one and after it stay in order for the pairs of the mask ORDER, for every other thread; no
;; compiler moves one over it. The reference runs one thread
(defhost host-barrier ((order (unsigned-byte 8))) nil
  nil)

(declaim (type (unsigned-byte 8) *guests-at-once*))
(defparameter *guests-at-once* 1
  "0: this run's guest threads take turns on one host thread, so that a barrier has nobody to order for. Set before the
   run's first guest instruction (the scheduler's SCHED-HOST-SET, the PS3's lle) and not changed in it")

(defmacro order-accesses (&rest pairs)
  "a barrier of the guest: each PAIR (:ll :ls :ss :sl) of an access before it and one after it stays in order"
  (let ((m (order-mask pairs)))
    (and (/= m 0) (build-has :threads-host) `(when (/= *guests-at-once* 0) (host-barrier ,m)))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun insn-ordering (insn)
    "the masks of the barriers INSN's own order asks for before and after its access; 0 and 0 when it has none, and in a
     build whose guest threads never run at once"
    (destructuring-bind (&optional before after) (and (build-has :threads-host) (getf (insn-props insn) :order))
      (values (order-mask before) (order-mask after)))))
