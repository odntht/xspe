;;;; rspthr.lisp - the RSP on a host thread of its own: windows of time, one behind the CPU, and what it leaves the CPU.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; In a run on host threads (a build with the threads-host switch, run
;;;; without --deterministic: src/core/sched's *SCHED-HOST*) the RSP runs on a
;;;; host thread of its own, a unit of src/core/sched (as the PS3's SPUs and
;;;; Horizon's GPU thread), while the CPU and the devices run on the
;;;; binary's thread. Time is cut into windows at edges +RSP-WINDOW+
;;;; PClocks apart. When the CPU's time reaches an edge (N64-BUDGET stops
;;;; it there), it waits for the RSP to finish the window it has, takes
;;;; what the RSP left it (below), and gives it the PClocks the CPU has run
;;;; since the last edge: the RSP runs them as in step (RSP-RUN-CYCLES,
;;;; sp.lisp) while the CPU runs the next window. Before the CPU's thread
;;;; touches what the RSP shares (the SP and DP registers, DMEM and IMEM,
;;;; the MI's registers: bus.lisp; an HLE task's end: loop.lisp) it waits
;;;; for the RSP's window to end (RSP-SYNC): it sees the RSP as at that
;;;; edge, and the RSP sees the change from the next window on.
;;;;
;;;; What the RSP's thread leaves the CPU's, the state only the CPU's
;;;; thread changes: an MI line raised or cleared (the SP's, the DP's: the
;;;; window's last change of each line), the RDRAM lines its DMA wrote, for
;;;; the recompiler's code lines and the Voodoo pair's copies (CODE-WRITE),
;;;; and the graphics HLE's take of a task (its event, EV-SP-TASK). The CPU
;;;; takes them at the edge after the window, so the CPU sees an RSP
;;;; interrupt up to two windows after the RSP raised it. The RDP runs
;;;; where DPC_END is written (dp.lisp): on the RSP's thread for a list the
;;;; RSP's microcode sends. A read of DPC_CLOCK there gives the RSP's
;;;; window's start; in turns (below) it gives the window's end, which the
;;;; CPU has reached.
;;;;
;;;; A run is the same each time unless the game has the CPU and the RSP
;;;; race on RDRAM inside a window (the CPU writes what the RSP's DMA or the
;;;; RDP reads while they run, or reads what they write).
;;;;
;;;; A build without host threads, or a host that starts none for it, has
;;;; the RSP take turns with the CPU on the CPU's thread (RSP-TURN,
;;;; loop.lisp): the same windows, each run at once at the edge that ends
;;;; it, or where the CPU touches what they share, so what the RSP leaves
;;;; is the CPU's own at once and nothing is handed over. The run is the
;;;; same every time. In step the CPU goes one instruction at a time while
;;;; the RSP runs and no recompiled block of the RSP's fits into what one
;;;; gives it; in turns both run as long as the window lets them.
;;;;
;;;; --deterministic keeps the RSP in step on the CPU's thread
;;;; (RSP-ADVANCE, loop.lisp), the references' and the tests' way.
;;;; Save states need the RSP on the CPU's thread (the run refuses them otherwise:
;;;; MACHINE-DETERMINISTIC-P).

(in-package :sys.n64)

(defconstant +rsp-unit+ 0)                 ; src/core/sched's unit the RSP runs as
(defconstant +rsp-window+ 16384)           ; PClocks from one edge to the next (175 us of the console's time)
(defconstant +rsp-max-lag+ 8)              ; windows the RSP thread may lag behind the CPU before blocking
(defconstant +rsp-lag-mask+ 7)             ; +rsp-max-lag+ - 1 (power of two ring mask)
(defconstant +rsp-lines+ 512)              ; RDRAM lines a window's DMA writes that the CPU checks one by one

(declaim (type u8 *rsp-thread* *rsp-turns* *rsp-in-flight* *rsp-cpu-wait* *rsp-q-head* *rsp-q-tail* *rsp-q-count* *rsp-pending*
               *rsp-hle-take* *rsp-lines-full* *rsp-w-hle-take* *rsp-w-lines-full*
               *rsp-c-hle-take* *rsp-c-lines-full*)
         (type u64 *rsp-edge* *rsp-given* *rsp-from* *rsp-quota* *rsp-windows*)
         (type u32 *rsp-nlines* *rsp-w-nlines* *rsp-c-nlines*)
         (type (simple-array u64 (8)) *rsp-q-from* *rsp-q-quota*)
         (type (simple-array u8 (6)) *rsp-mi* *rsp-w-mi* *rsp-c-mi*)
         (type (simple-array u32 (512)) *rsp-line* *rsp-w-line* *rsp-c-line*))
(defparameter *rsp-thread* 0 "0: the RSP in step on the CPU's thread; 1: on its own; 2: in turns with the CPU")
(defparameter *rsp-turns* 0 "1: a run without a host thread for the RSP has it take turns with the CPU, not in step")
(defparameter *rsp-in-flight* 0 "CPU-thread-only: 1 while any RSP window was enqueued since the last empty drain")
(defparameter *rsp-cpu-wait* 0 "1 while the CPU thread is blocked in host-sched-wait (guarded by host-sched-lock)")
(defparameter *rsp-q-head* 0 "next ring slot for the RSP thread to run (guarded by host-sched-lock)")
(defparameter *rsp-q-tail* 0 "next ring slot for the CPU thread to enqueue (guarded by host-sched-lock)")
(defparameter *rsp-q-count* 0 "windows queued for or running on the RSP thread (0..+rsp-max-lag+, guarded by host-sched-lock)")
(defparameter *rsp-q-from* (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
  "start *NOW* of each queued RSP window")
(defparameter *rsp-q-quota* (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
  "PClock quota of each queued RSP window")
(defparameter *rsp-pending* 0 "1: finished RSP window outputs are waiting in *RSP-MI*/*RSP-LINE*/*RSP-HLE-TAKE*")
(defparameter *rsp-edge* +rsp-window+ "the CPU's time at the next edge")
(defparameter *rsp-given* 0 "the CPU's time up to which the RSP has its PClocks")
(defparameter *rsp-from* 0 "the start of the RSP's active window: its DPC_CLOCK (RSP thread private while running)")
(defparameter *rsp-quota* 0 "the PClocks of the RSP's active window (RSP thread private while running)")
(defparameter *rsp-windows* 0 "windows the RSP's thread ran")
;; Shared pending outputs (written by RSP in os-unit-end under host-sched-lock, drained by CPU under host-sched-lock)
(defparameter *rsp-mi* (make-array 6 :element-type '(unsigned-byte 8) :initial-element 0)
  "per MI line, finished RSP windows' last change of it: 0 none, 1 raised, 2 cleared")
(defparameter *rsp-line* (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
  "the RDRAM lines (their first address) the RSP's DMA wrote in finished windows")
(defparameter *rsp-nlines* 0)
(defparameter *rsp-lines-full* 0 "1: more lines than *RSP-LINE* holds: the CPU checks every line")
(defparameter *rsp-hle-take* 0 "1: the graphics HLE took a task in a finished RSP window: its event at the edge")
;; RSP thread private staging buffers during unlocked os-unit-run (merged into shared buffers at os-unit-end)
(defparameter *rsp-w-mi* (make-array 6 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *rsp-w-line* (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *rsp-w-nlines* 0)
(defparameter *rsp-w-lines-full* 0)
(defparameter *rsp-w-hle-take* 0)
;; CPU thread local drain buffers (copied under host-sched-lock, applied unlocked on CPU thread)
(defparameter *rsp-c-mi* (make-array 6 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *rsp-c-line* (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *rsp-c-nlines* 0)
(defparameter *rsp-c-lines-full* 0)
(defparameter *rsp-c-hle-take* 0)

(defun rsp-thr-reset ()
  "clear queued windows and pending RSP->CPU handoff buffers (called on CPU thread after RSP-SYNC)"
  (setq *rsp-in-flight* 0 *rsp-cpu-wait* 0 *rsp-q-head* 0 *rsp-q-tail* 0 *rsp-q-count* 0 *rsp-pending* 0
        *rsp-given* 0 *rsp-edge* +rsp-window+
        *rsp-nlines* 0 *rsp-lines-full* 0 *rsp-hle-take* 0
        *rsp-w-nlines* 0 *rsp-w-lines-full* 0 *rsp-w-hle-take* 0
        *rsp-c-nlines* 0 *rsp-c-lines-full* 0 *rsp-c-hle-take* 0)
  (dotimes (l 6)
    (setf (aref *rsp-mi* l) 0 (aref *rsp-w-mi* l) 0 (aref *rsp-c-mi* l) 0))
  nil)

(defmacro rsp-threaded-p ()
  "T in a run whose RSP is on its own thread"
  (if (build-has :threads-host) '(= *rsp-thread* 1) nil))

(defmacro rsp-windowed-p ()
  "T in a run whose RSP runs in windows: on its own thread, or in turns with the CPU"
  '(/= *rsp-thread* 0))

(defmacro rsp-side-p ()
  "T on the RSP's thread: what it changes of the CPU's state waits for the edge"
  (if (build-has :threads-host)
      '(and (= *rsp-thread* 1) (= (sched:host-sched-self) (sched::unit-who +rsp-unit+)))
      nil))

;;; ---- the RSP's side ------------------------------------------------------------------------------

(defun rsp-mi-change (line op)
  "on the RSP's thread: MI line LINE raised (OP 1) or cleared (2), staged for os-unit-end"
  (declare (type u8 line op))
  (setf (aref *rsp-w-mi* line) op)
  nil)

(defun rsp-line-written (p)
  "on the RSP's thread: RDRAM at physical P written, staged for os-unit-end"
  (declare (type u32 p))
  (let ((line (logand p #xFFFFFF00)))
    (declare (type u32 line))
    (unless (and (> *rsp-w-nlines* 0) (= (aref *rsp-w-line* (- *rsp-w-nlines* 1)) line))
      (if (< *rsp-w-nlines* +rsp-lines+)
          (progn (setf (aref *rsp-w-line* *rsp-w-nlines*) line)
                 (setq *rsp-w-nlines* (+ *rsp-w-nlines* 1)))
          (setq *rsp-w-lines-full* 1))))
  nil)

(defmacro rsp-code-write (p)
  "a DMA's write to RDRAM at P (sp.lisp): CODE-WRITE now, or staged from the RSP's thread"
  `(if (rsp-side-p) (rsp-line-written ,p) (code-write ,p)))

(defun rsp-hle-event ()
  "the graphics HLE took the RSP's task (gfx/task.lisp): its event one PClock on, staged from the RSP's thread"
  (if (rsp-side-p)
      (setq *rsp-w-hle-take* 1)
      (sched-in ev-sp-task 1))
  nil)

(defmacro rsp-thread-rest ()
  "before the host drops or changes what the RSP's thread runs: RSP-WAIT. Nothing for an RSP on the CPU's thread: when the
   host does that is no time of the guest's, so it is no turn of the RSP's either"
  (if (build-has :threads-host) '(when (rsp-threaded-p) (rsp-wait)) nil))

(defmacro rsp-sync ()
  "before the CPU's thread touches what the RSP shares (header): RSP-WAIT or RSP-TURN, loop.lisp"
  (if (build-has :threads-host)
      '(when (rsp-windowed-p) (if (rsp-threaded-p) (rsp-wait) (rsp-turn)))
      '(when (rsp-windowed-p) (rsp-turn))))
