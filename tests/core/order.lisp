;;;; order.lisp - what a guest's barriers order, and the host barriers that give it (src/core/order.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; First the cover: for hosts that keep and have what x86-64, A64, the PowerPC and RISC-V do, the barriers chosen for
;;;; each mask, by hand from their manuals. Then the PowerPC's own, each stepped by the interpreter with the host
;;;; function's calls kept. tests/rec/order.lisp runs two threads against them.

(in-package :isa.ppc)

(defun pairs-of (m) (loop for (p . b) in core::*order-pairs* when (logtest b m) collect p))

(defparameter *hosts*
  '((x86 (:ll :ls :ss) (((:ll :ls :ss :sl) 1 mfence)))
    (a64 () (((:ll :ls) 2 ishld) ((:ss) 2 ishst) ((:ll :ls :ss :sl) 3 ish)))
    (ppc () (((:ss) 2 eieio) ((:ll :ls :ss) 3 lwsync) ((:ll :ls :ss :sl) 9 sync)))
    (rv64 () (((:ll) 2 r-r) ((:ll :ls) 2 r-rw) ((:ss) 2 w-w) ((:ls :ss) 2 rw-w)
              ((:ll :ls :ss) 2 tso) ((:ll :ls :ss :sl) 3 rw-rw)))))

(dolist (h *hosts*)
  (format t "~(~A~):~%" (first h))
  (loop for m from 1 to 15
        do (format t "  ~(~{~A~^ ~}~): ~(~{~A~^, ~}~)~%" (pairs-of m)
                   (or (mapcar #'car (order-cover m (second h) (third h))) '("kept")))))

(defparameter *asked* nil)
(setf (symbol-function 'host-barrier) (lambda (m) (push m *asked*) nil))
(let ((c (make-ppu)))
  (dolist (x '(("sync" #x7C0004AC) ("lwsync" #x7C2004AC) ("ptesync" #x7C4004AC) ("eieio" #x7C0006AC)
               ("isync" #x4C00012C) ("nop" #x60000000)))
    (setq *asked* nil)
    (mem-write 32 #x1000 (second x))
    (setf (ppu-pc c) #x1000)
    (ppu-step c)
    (format t "~A orders:~(~{ ~A~}~)~%" (first x) (loop for m in *asked* append (pairs-of m))))
  ;; a run whose guest threads take turns asks the host for none
  (setq *guests-at-once* 0 *asked* nil)
  (mem-write 32 #x1000 #x7C0004AC)
  (setf (ppu-pc c) #x1000)
  (ppu-step c)
  (format t "sync, the guest threads in turn, orders:~(~{ ~A~}~)~%" (loop for m in *asked* append (pairs-of m))))
