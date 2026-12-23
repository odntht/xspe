;;;; unix-znver2.lisp - AMD Ryzen 5 3600 6-Core Processor rows for unix's threads and waits.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; docs/hostisa.md. XSPE_HOSTISA_DEVICE=znver2 loads this after platform/unix.lisp, and so does a build made on
;;;; such a processor for itself:
;;;; for: system=Linux march=znver2
;;;; tests/hostisa/platprobe.c on AMD Ryzen 5 3600 6-Core Processor (Linux 7.3.9-1-cachyos), 2026-12-20, ns.
;;;; 5 run(s); each row is the median across runs, :p99 the median of the runs' p99s:
;;;;   helper-handoff  runs=4030 4080 4090 4020 4030  median=4030  p99=8030 (max 11540)
;;;;   mux-wait        runs=54769 54669 54749 54639 54769  median=54749  p99=61059 (max 63329)
;;;;   kernel-wait     runs=954 986 881 1009 887  median=954

(in-package :isel)

(defhostcmd unix helper-handoff
  :kind :issue :cost (:cpu 4030 :p99 8030))  ; pthread_cond_signal to the other thread's wake

(defhostcmd unix mux-wait
  :kind :wait :on :kernel
  :late 54749 :p99 61059)                   ; ppoll on the fds with a deadline: its lateness

(defhostcmd unix kernel-wait
  :kind :wait :on :kernel
  :cost (:cpu 954))                         ; a sleep's and its wake's CPU on the waiting thread
