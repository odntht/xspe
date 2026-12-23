;;;; unix-znver1.lisp - AMD Ryzen 5 3550H with Radeon Vega Mobile Gfx rows for unix's threads and waits.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; docs/hostisa.md. XSPE_HOSTISA_DEVICE=znver1 loads this after platform/unix.lisp, and so does a build made on
;;;; such a processor for itself:
;;;; for: system=Linux march=znver1
;;;; tests/hostisa/platprobe.c on AMD Ryzen 5 3550H with Radeon Vega Mobile Gfx (Linux 7.3.9-1-cachyos), 2026-12-20, ns.
;;;; 5 run(s); each row is the median across runs, :p99 the median of the runs' p99s:
;;;;   helper-handoff  runs=17740 11874 12293 10127 30521  median=12293  p99=56713 (max 218607)
;;;;   mux-wait        runs=80119 105331 101908 102536 105818  median=102536  p99=746483 (max 779172)
;;;;   kernel-wait     runs=11485 11852 11566 11860 11473  median=11566

(in-package :isel)

(defhostcmd unix helper-handoff
  :kind :issue :cost (:cpu 12293 :p99 56713))  ; pthread_cond_signal to the other thread's wake

(defhostcmd unix mux-wait
  :kind :wait :on :kernel
  :late 102536 :p99 746483)                   ; ppoll on the fds with a deadline: its lateness

(defhostcmd unix kernel-wait
  :kind :wait :on :kernel
  :cost (:cpu 11566))                         ; a sleep's and its wake's CPU on the waiting thread
