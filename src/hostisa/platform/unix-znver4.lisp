;;;; unix-znver4.lisp - AMD Ryzen 5 7500F 6-Core Processor rows for unix's threads and waits.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; docs/hostisa.md. XSPE_HOSTISA_DEVICE=znver4 loads this after platform/unix.lisp, and so does a build made on
;;;; such a processor for itself:
;;;; for: system=Linux march=znver4
;;;; tests/hostisa/platprobe.c on AMD Ryzen 5 7500F 6-Core Processor (Linux 6.18.60-gentoo-dist-bin), 2026-12-20, ns.
;;;; 5 run(s); each row is the median across runs, :p99 the median of the runs' p99s:
;;;;   helper-handoff  runs=2725 3056 4018 4509 4068  median=4018  p99=7925 (max 8807)
;;;;   mux-wait        runs=53058 53228 56715 54590 54581  median=54581  p99=62477 (max 65962)
;;;;   kernel-wait     runs=1402 1811 2323 1932 1357  median=1811

(in-package :isel)

(defhostcmd unix helper-handoff
  :kind :issue :cost (:cpu 4018 :p99 7925))  ; pthread_cond_signal to the other thread's wake

(defhostcmd unix mux-wait
  :kind :wait :on :kernel
  :late 54581 :p99 62477)                    ; ppoll on the fds with a deadline: its lateness

(defhostcmd unix kernel-wait
  :kind :wait :on :kernel
  :cost (:cpu 1811))                         ; a sleep's and its wake's CPU on the waiting thread
