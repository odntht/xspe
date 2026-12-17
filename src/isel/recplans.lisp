;;;; recplans.lisp - the recompiler's plans, searched right after isel, before the machine's own areas.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A build with pairs onto its CPU host loads this file after them (src/isel/files.cmake). Each pair
;;;; whose plans the recompiler takes gets them here and keeps them in its variable, and the
;;;; recompiler's call (DEFINE-REC-GUEST's :plans, src/rec/<guest><host>.lisp) takes them from there.
;;;; PAIR-SEARCH keys a search on what ctil read before it (docs/isel.md, "The search cache"): here
;;;; that ends with isel, before the machine's system, so an edit to a file of the system (src/sys,
;;;; src/core/sched) finds the plans in the search cache. A pair whose plans the build made ahead
;;;; (cmake/kit.cmake loads them just before this file) has them already.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *rec-plans*
    '((*ppu-x86-tilings* ppu-x86-tilings)
      (*ppu-i386-tilings* ppu-i386-tilings)
      (*spu-i386-tilings* spu-i386-tilings)
      (*a64-x86-tilings* a64-x86-tilings)
      (*m68k-x86-tilings* m68k-x86-tilings)
      (*vu-x86-tilings* vu-x86-tilings))
    "the pairs whose plans the recompiler takes, (VARIABLE FUNCTION) each: FUNCTION's plans are
     kept in VARIABLE. An auto pair (DEFINE-AUTO-PAIR, autopair.lisp) needs no row: it keeps its own
     (REC-AUTO-PAIRS)")

  ;; the pairs of the build: those whose files it loaded
  (loop for (var fn) in *rec-plans*
        when (fboundp fn)
          do (setf (symbol-value var) (funcall fn)))
  (defun rec-auto-pairs ()
    "the auto pairs (*AUTO-PAIRS*'s entries) whose plans this file keeps: those the machine's recompiler
     takes, the build model's :rec (XSPE_MACHINE_REC_PAIRS: cmake/switch.cmake); with no build model (a test
     that loads the pairs it needs), each the load declares"
    (remove-if-not (lambda (p) (build-rec-pair-p (first p) (second p) (fourth p)))
                   *auto-pairs*))

  ;; and its auto pairs, each in its own variable (AUTO-PAIR-PLANS-FOR)
  (dolist (p (rec-auto-pairs))
    (funcall (third p))))
