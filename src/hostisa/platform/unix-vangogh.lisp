;;;; unix-vangogh.lisp - AMD Custom APU 0932 (Steam Deck, Zen 2) rows for unix's threads and waits.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; docs/hostisa.md. XSPE_HOSTISA_DEVICE=vangogh loads this after platform/unix.lisp, and so does a build made on
;;;; such a processor for itself:
;;;; for: system=Linux march=znver2 "name=AMD Custom APU 0932"
;;;; tests/hostisa/platprobe.c on AMD Custom APU 0932 (Linux 7.3.9-valve1-1-neptune-73), 2026-12-20, ns.
;;;; 5 run(s); each row is the median across runs, :p99 the median of the runs' p99s:
;;;;   helper-handoff  runs=11890 10750 10541 11240 11560  median=11240  p99=42112 (max 44172)
;;;;   mux-wait        runs=94316 94036 94317 94216 94146  median=94216  p99=114507 (max 135928)
;;;;   kernel-wait     runs=5224 4272 4357 4104 4254       median=4272

(in-package :isel)

(defhostcmd unix helper-handoff
  :kind :issue :cost (:cpu 11240 :p99 42112)) ; pthread_cond_signal to the other thread's wake

(defhostcmd unix mux-wait
  :kind :wait :on :kernel
  :late 94216 :p99 114507)                    ; ppoll on the fds with a deadline: its lateness

(defhostcmd unix kernel-wait
  :kind :wait :on :kernel
  :cost (:cpu 4272))                          ; a sleep's and its wake's CPU on the waiting thread
