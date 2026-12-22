;;;; spu.lisp - the SPUs: a pool of SPU contexts the HLE runs beside the PPU threads.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The Cell's SPUs run guest SPU programs (src/isa/spu, interpreted) for
;;;; the HLE libraries that use them (cellSpurs, spurs.lisp) and for the
;;;; threads of SPU thread groups (sputhr.lisp). A pool slot
;;;; is one SPU context, its local store and MFC; the library that takes
;;;; one (SPU-ALLOC) loads it and starts it, and the scheduler runs every
;;;; running slot after each PPU slice, for as many instructions as the
;;;; slice ran (sched.lisp): the SPUs keep pace with the PPU. When no PPU
;;;; thread is ready the SPUs run alone, a quantum at a time, and the
;;;; virtual clock moves with them.
;;;;
;;;; A stop (or stopd) ends the SPU's run; the slot's owner decides what it
;;;; means (SPURS-SPU-STOP for a SPURS task). A slot the owner PARKs waits
;;;; for it (a task waiting for a signal) and does not run. An SPU that
;;;; halts (an invalid instruction, a halt instruction, an MFC error) is
;;;; said with its pc and status, and its owner is told.
;;;;
;;;; A reservation store ends a reservation from GETLLAR [CBEPH],
;;;; even before the SPU sleeps and even if the bytes stay the same.
;;;; The pool also compares the line between runs for ordinary stores.
;;;; SPU_RdEventStat reports the loss as SPU_EVENT_LR.
;;;;
;;;; The host mode (XSPE_THREADS=host): each slot is a unit of the thread
;;;; machinery (src/core/sched), its SPU on a host thread of its own. A turn is
;;;; spu-slot-before, then the SPU's code without the machine lock, then
;;;; spu-slot-after: what the SPU asked of its owner, the counts and the
;;;; state change run with the lock, as every PPU thread's call does. The
;;;; deterministic mode runs the same three in a row (spu-run-slot). Only
;;;; the SPU's own thread runs or reads its context while it is running; the
;;;; HLE writes a slot's local store and registers only while it is parked,
;;;; and starts it with spu-go, which wakes its thread (spu-wake).

(in-package :sys.ps3.lv2)

(defconstant spu-max 16)
(defconstant spu-quantum 10000)          ; instructions an SPU runs alone per scheduler turn

(defconstant spu-free 0)
(defconstant spu-running 1)              ; runs on the next turns
(defconstant spu-parked 2)               ; waits for its owner
(defconstant spu-dead 3)                 ; halted; kept for the report until freed

(defconstant spu-owner-none 0)
(defconstant spu-owner-spurs 1)          ; a SPURS task (spurs.lisp)
(defconstant spu-owner-job 2)            ; a job of a SPURS job chain (spursjob.lisp)
(defconstant spu-owner-thread 3)         ; a thread of an SPU thread group (sputhr.lisp)
(defconstant spu-owner-wkl 4)            ; a SPURS instance's SPU, in a game's policy module (spurswkl.lisp)

(declaim (type (simple-array isa.spu:spu (16)) *spu*)
         (type (simple-array (unsigned-byte 8) (16)) *spu-state* *spu-owner*)
         (type (simple-array (unsigned-byte 32) (16)) *spu-tag*)
         (type (unsigned-byte 64) *spu-ran*))
(defparameter *spu* (let ((v (make-array 16))) (dotimes (i 16 v) (setf (aref v i) (isa.spu:make-spu)))))
(defparameter *spu-state* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *spu-owner* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
;; the owner's name for the slot's work (a SPURS task's index in spurs.lisp, a job chain's in spursjob.lisp)
(defparameter *spu-tag* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spu-ran* 0)                ; SPU instructions run since the reset

(defmacro spu-cpu (slot) `(aref *spu* ,slot))

;; the SPU's decrementer counts by the PPU's time base (ppu-timebase,
;; sched.lisp: the Cell's 79.8 MHz, the virtual clock's on the
;; deterministic scheduler, the host's on host threads)
(defun isa.spu:spu-timebase (cpu)
  (declare (type isa.spu:spu cpu) (ignore cpu))
  (ppu-timebase))

(defun spu-clear (cpu)
  "an SPU context as after a reset: registers, LS, MFC and channels zero, not running"
  (declare (type isa.spu:spu cpu))
  (dotimes (i 128) (setf (aref (isa.spu:spu-gpr cpu) i) 0))
  (dotimes (i 262144) (setf (aref (isa.spu:spu-ls cpu) i) 0))
  (setf (isa.spu:spu-pc cpu) 0 (isa.spu:spu-npc cpu) 0 (isa.spu:spu-fpscr cpu) 0 (isa.spu:spu-srr0 cpu) 0
        (isa.spu:spu-ie cpu) 0 (isa.spu:spu-dec-tb cpu) 0 (isa.spu:spu-dec-frozen cpu) 0
        (isa.spu:spu-status cpu) 0 (isa.spu:spu-stop-code cpu) 0 (isa.spu:spu-wait-ch cpu) 0
        (isa.spu:spu-event-stat cpu) 0 (isa.spu:spu-event-mask cpu) 0
        (isa.spu:spu-sig1 cpu) 0 (isa.spu:spu-sig1-count cpu) 0 (isa.spu:spu-sig2 cpu) 0
        (isa.spu:spu-sig2-count cpu) 0 (isa.spu:spu-dec cpu) 0
        (isa.spu:spu-in-mbox-count cpu) 0 (isa.spu:spu-out-mbox-count cpu) 0
        (isa.spu:spu-out-intr-mbox-count cpu) 0
        (isa.spu:spu-mfc-tag-mask cpu) 0 (isa.spu:spu-mfc-tag-update cpu) 0 (isa.spu:spu-mfc-tag-req cpu) 0
        (isa.spu:spu-mfc-tag-busy cpu) 0 (isa.spu:spu-mfc-stall-stat cpu) 0
        (isa.spu:spu-mfc-atomic-stat cpu) 0 (isa.spu:spu-mfc-atomic-count cpu) 0
        (isa.spu:spu-mfc-error cpu) 0 (isa.spu:spu-mfc-qcount cpu) 0 (isa.spu:spu-llr-valid cpu) 0)
  nil)

;; the SPU printf server's callbacks (_sys_spu_printf_initialize): attach
;; group, detach group, attach thread, detach thread
(declaim (type (simple-array (unsigned-byte 32) (4)) *spu-printf-cb*))
(defparameter *spu-printf-cb* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))

;; sys_spu_initialize's raw SPU count (no raw SPU is ever made here)
(declaim (type (unsigned-byte 32) *spu-max-raw*))
(defparameter *spu-max-raw* 0)

;; the wait for a lost reservation on host threads (below, "the wait for a lost reservation")
(defconstant spu-no-line #xFFFFFFFFFFFFFFFF)
(declaim (type (simple-array (unsigned-byte 64) (16)) *spu-line-watch*)
         (type (unsigned-byte 32) *spu-line-watching*)
         (type (unsigned-byte 64) *spu-line-wakes*))
(defparameter *spu-line-watch* (make-array 16 :element-type '(unsigned-byte 64) :initial-element spu-no-line)
  "by SPU slot: the line it sleeps on until a store changes it, or SPU-NO-LINE")
(defparameter *spu-line-watching* 0 "how many slots watch a line")
(defparameter *spu-line-wakes* 0 "the sleeps for a lost reservation that a store ended")

(defun spu-reset ()
  (setq *spu-ran* 0 *spu-max-raw* 0)
  (dotimes (i 4) (setf (aref *spu-printf-cb* i) 0))
  (dotimes (i spu-max)
    (setf (aref *spu-state* i) spu-free (aref *spu-owner* i) spu-owner-none (aref *spu-tag* i) 0
          (aref *spu-line-watch* i) spu-no-line))
  (setq *spu-line-watching* 0 *spu-line-wakes* 0))

(defun spu-alloc (owner tag)
  "a free slot, cleared, for OWNER's work TAG -> the slot, or SPU-MAX when every SPU is taken"
  (declare (type (unsigned-byte 8) owner) (type (unsigned-byte 32) tag))
  (dotimes (i spu-max spu-max)
    (when (= (aref *spu-state* i) spu-free)
      (spu-clear (spu-cpu i))
      (spu-ls-changed i 0 #x40000)
      (setf (aref *spu-state* i) spu-parked (aref *spu-owner* i) owner (aref *spu-tag* i) tag)
      (return i))))

(defun spu-release (slot)
  (declare (type (unsigned-byte 32) slot))
  (setf (aref *spu-state* slot) spu-free (aref *spu-owner* slot) spu-owner-none (aref *spu-tag* slot) 0))

(defmacro spu-shared-stripe (ea &body body)
  "BODY with the stripe of EA's line, in a build that has stripes (spu-cas)"
  (if (build-has :spu-cas) `(line-locked ,ea ,@body) `(progn ,@body)))

;; (spu-shared-line ea body...): BODY with the stripe of the 128-byte line
;; holding EA taken, in a build whose SPUs run beside the HLE (spu-cas): for
;; the HLE's read-modify-writes of guest memory that SPU code updates with
;; getllar and putllc (a queue's or a flag's control words, a taskset's
;; bits), which a putllc of a running SPU would otherwise lose or undo
(defmacro spu-shared-line (ea &body body)
  (if (build-has :spu-cas)
      (let ((a (gensym "EA")))
        ;; The body can decline to write, for example when a queue is full.
        `(let ((,a ,ea)) (prog1 (line-locked ,a ,@body) (line-stored ,a))))
      `(progn ,@body)))

(defun spu-wake (slot)
  "SLOT may have work again (a start, a write to a channel it waits on): its
   host thread looks again (the host mode)"
  (declare (type (unsigned-byte 32) slot))
  (sched-unit-wake slot))

(defun spu-go (slot pc)
  "start or resume SLOT at LS address PC"
  (declare (type (unsigned-byte 32) slot pc))
  (isa.spu:spu-start (spu-cpu slot) pc)
  (setf (aref *spu-state* slot) spu-running)
  (spu-wake slot))

(defun spu-park (slot)
  (declare (type (unsigned-byte 32) slot))
  (setf (aref *spu-state* slot) spu-parked))

;; Every write of the HLE into the local store of a slot (a job's code and
;; its parameters, the codec's output, a cleared slot) goes through the
;; functions below, which end with this, once per write, with its range.
;; Nothing here: a recompiler that keeps blocks of LS code redefines it to
;; see the writes that change them (src/rec, lcode.lisp). The SPU's own
;; writes reach it through the local store's write hook (defmem spu).
(declaim (notinline spu-ls-changed))
(defun spu-ls-changed (slot addr nbytes)
  (declare (type (unsigned-byte 32) slot addr nbytes) (ignore slot addr nbytes))
  nil)

(defun spu-ls-u32 (slot addr)
  (declare (type (unsigned-byte 32) slot addr))
  (isa.spu:spu-ls-load (spu-cpu slot) addr 4))

(defun spu-ls-put16 (slot addr v)
  (declare (type (unsigned-byte 32) slot addr v))
  (isa.spu:spu-ls-store (spu-cpu slot) addr 2 (ldb (byte 16 0) v))
  (spu-ls-changed slot addr 2))

(defun spu-ls-put32 (slot addr v)
  (declare (type (unsigned-byte 32) slot addr v))
  (isa.spu:spu-ls-store (spu-cpu slot) addr 4 v)
  (spu-ls-changed slot addr 4))

(defun spu-ls-put64 (slot addr v)
  (declare (type (unsigned-byte 32) slot addr) (type (unsigned-byte 64) v))
  (isa.spu:spu-ls-store (spu-cpu slot) addr 8 v)
  (spu-ls-changed slot addr 8))

(defun spu-ls-from-mem (slot lsa ea n)
  "copy N bytes of guest memory at EA to the LS of SLOT at LSA"
  (declare (type (unsigned-byte 32) slot lsa ea n))
  (let ((ls (isa.spu:spu-ls (spu-cpu slot))))
    (dotimes (i n) (setf (aref ls (logand (+ lsa i) #x3FFFF)) (mem-read 8 (+ ea i)))))
  (spu-ls-changed slot lsa n))

(defun spu-reg-word (slot r)
  "the preferred word of register R of SLOT"
  (declare (type (unsigned-byte 32) slot r))
  (ldb (byte 32 96) (aref (isa.spu:spu-gpr (spu-cpu slot)) r)))

(defun spu-set-reg-word (slot r v)
  "register R of SLOT holds V in its preferred word, zero elsewhere"
  (declare (type (unsigned-byte 32) slot r v))
  (setf (aref (isa.spu:spu-gpr (spu-cpu slot)) r) (ash v 96)))

(defun spu-set-reg (slot r v)
  (declare (type (unsigned-byte 32) slot r) (type (unsigned-byte 128) v))
  (setf (aref (isa.spu:spu-gpr (spu-cpu slot)) r) v))

;; [CBEPH] GETLLAR starts the reservation, before RdEventStat can
;; sleep. Only the owner changes the SPU's event and validity fields.
;; The monitor is shared. The CAS lock protects its publication, test
;; and invalidation across different stripes. Never take a stripe or
;; the scheduler lock with this lock held.
(defhost host-cas-lock () nil nil)
(defhost host-cas-unlock () nil nil)

(defun isa.spu::mfc-reserve (cpu line)
  (declare (type isa.spu:spu cpu) (type (unsigned-byte 32) line))
  (host-cas-lock)
  (setf (isa.spu::spu-llr-monitor cpu) (+ line 1))
  (host-cas-unlock)
  nil)

(defun isa.spu::mfc-reserved-p (cpu)
  (declare (type isa.spu:spu cpu))
  (host-cas-lock)
  (let ((tag (isa.spu::spu-llr-monitor cpu)))
    (host-cas-unlock)
    (/= tag 0)))

(defun isa.ppc::ppc-reserve (cpu line)
  (declare (type ppu cpu) (type (unsigned-byte 64) line))
  (host-cas-lock)
  (setf (isa.ppc::ppu-reserve-monitor cpu) (+ (logand line (lognot 127)) 1))
  (host-cas-unlock)
  nil)

(defun isa.ppc::ppc-reserved-p (cpu)
  (declare (type ppu cpu))
  (host-cas-lock)
  (let ((tag (isa.ppc::ppu-reserve-monitor cpu)))
    (host-cas-unlock)
    (/= tag 0)))

(defun core::line-committed (ea)
  (declare (type (unsigned-byte 64) ea))
  (let ((tag (+ (logand ea (lognot 127)) 1)))
    (declare (type (unsigned-byte 64) tag))
    (host-cas-lock)
    (dotimes (slot spu-max)
      (when (= (isa.spu::spu-llr-monitor (spu-cpu slot)) tag)
        (setf (isa.spu::spu-llr-monitor (spu-cpu slot)) 0)))
    (dotimes (slot ppu-thread-max)
      (when (= (isa.ppc::ppu-reserve-monitor (thr-cpu slot)) tag)
        (setf (isa.ppc::ppu-reserve-monitor (thr-cpu slot)) 0)))
    (host-cas-unlock))
  nil)

(defun spu-lose-reservation (cpu)
  (declare (type isa.spu:spu cpu))
  (setf (isa.spu:spu-llr-valid cpu) 0
        (isa.spu:spu-event-stat cpu) (logior (isa.spu:spu-event-stat cpu) isa.spu:+spu-event-lr+))
  nil)

(defun spu-line-lost (cpu)
  "A store cleared the monitor or the bytes changed (SPU_EVENT_LR)."
  (declare (type isa.spu:spu cpu))
  (when (= (isa.spu:spu-llr-valid cpu) 1)
    (let ((ea (isa.spu:spu-llr-ea cpu)) (same 1))
      (declare (type (unsigned-byte 1) same))
      (dotimes (i 128)
        (when (/= (aref (isa.spu:spu-llr-data cpu) i) (mem-read 8 (+ ea i))) (setq same 0)))
      (when (or (= same 0) (not (isa.spu::mfc-reserved-p cpu))) (spu-lose-reservation cpu)))))

;;; ---- the wait for a lost reservation, on host threads ---------------------------------------
;;;; An SPU that reads SPU_RdEventStat with nothing pending sleeps until an
;;;; event comes, and one of them is the loss of its reservation
;;;; (SPU_EVENT_LR): another processor stored into the line. In the
;;;; deterministic mode it sees that at its next turn (spu-slot-before). On
;;;; host threads its thread sleeps, and nobody would tell it: so before it
;;;; sleeps it names the line it waits on (spu-line-watch), and every
;;;; reservation store, which takes the line's stripe (the PPU's stwcx. and
;;;; stdcx., another SPU's putllc and putlluc, the HLE's spu-shared-line and
;;;; cellSync), looks for a watcher of its line once the stripe is let go and
;;;; wakes it (line-stored, core's hook). The watch is set, and the line
;;;; checked under the stripe. An earlier store has cleared the monitor.
;;;; A later store finds the watch after it releases the stripe. A plain
;;;; store takes no stripe and wakes nobody; the look of spu-recheck-usec
;;;; stays for it.

(defun spu-line-unwatch (slot)
  "SLOT's SPU sleeps on no line (the machine lock held)"
  (declare (type (unsigned-byte 32) slot))
  (unless (= (aref *spu-line-watch* slot) spu-no-line)
    (setf (aref *spu-line-watch* slot) spu-no-line)
    (setq *spu-line-watching* (- *spu-line-watching* 1)))
  nil)

(defun spu-line-watch (slot)
  "SLOT's SPU, not ready, is about to sleep (the machine lock held): when it
   waits on SPU_RdEventStat with a reservation, the stores of its line wake
   it from now on -> T when the line has changed already (the event is set:
   it is ready)"
  (declare (type (unsigned-byte 32) slot))
  (let ((cpu (spu-cpu slot)))
    (cond ((and (= (aref *spu-state* slot) spu-running)
                (logtest (isa.spu:spu-status cpu) isa.spu:+spu-waiting+)
                (= (isa.spu:spu-wait-ch cpu) 0)
                (= (isa.spu:spu-llr-valid cpu) 1))
           (let ((line (isa.spu:spu-llr-ea cpu)))
             (spu-shared-stripe line
               (when (= (aref *spu-line-watch* slot) spu-no-line)
                 (setq *spu-line-watching* (+ *spu-line-watching* 1)))
               (setf (aref *spu-line-watch* slot) line)
               (spu-line-lost cpu)
               0))
           (cond ((= (isa.spu:spu-llr-valid cpu) 0) (spu-line-unwatch slot) t)
                 (t nil)))
          (t (spu-line-unwatch slot) nil))))

(defun spu-line-woken (slot line)
  "Check the watch again with the machine lock held. SLOT could have
   started another wait while the store waited for the lock."
  (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 64) line))
  (when (= (aref *spu-line-watch* slot) line)
    (let ((cpu (spu-cpu slot)))
      ;; An old notification may reach a new reservation of this line.
      (spu-line-lost cpu)
      (when (= (isa.spu:spu-llr-valid cpu) 0)
        (spu-line-unwatch slot)
        (setq *spu-line-wakes* (wrap 64 (+ *spu-line-wakes* 1)))
        (sched-unit-wake slot))))
  nil)

(defun line-stored (ea)
  "A reservation store or possible HLE write touched EA."
  (declare (type (unsigned-byte 64) ea))
  (ll-note-store ea)
  (unless (= *spu-line-watching* 0)
    (let ((line (logand ea (lognot 127))))
      (declare (type (unsigned-byte 64) line))
      (dotimes (slot spu-max)
        (when (= (aref *spu-line-watch* slot) line)
          (if (= (host-sched-held) 1)
              (spu-line-woken slot line)
              (progn (sched-lock-enter +sched-lc-unit-wake+)
                     (spu-line-woken slot line)
                     (sched-lock-leave)))))))
  nil)

(defun spu-report-halt (slot)
  (declare (type (unsigned-byte 32) slot))
  (let ((cpu (spu-cpu slot)))
    (lib:say 1 "spu " (udec slot) ": halted at pc " (hex (isa.spu:spu-pc cpu) 5) ", status "
             (hex (isa.spu:spu-status cpu) 4) ", MFC error " (hex (isa.spu:spu-mfc-error cpu) 4))
    (when (and (>= lib:*fmt-verbose* 1) (/= (isa.spu:spu-mfc-error cpu) 0))
      (host-write-string "spu ") (host-write-udec slot) (host-write-string ": MFC ")
      (isa.spu:mfc-error-say cpu)
      (host-newline))))

;; SLOT's SPU for at most BUDGET instructions -> how many ran: the
;; interpreter here; a recompiler of SPU code redefines it (src/rec)
(declaim (notinline spu-exec-slice))
(defun spu-exec-slice (slot cpu budget)
  (declare (type (unsigned-byte 32) slot) (type isa.spu:spu cpu) (type (unsigned-byte 64) budget)
           (ignore slot))
  (isa.spu:spu-run cpu budget))

;; what other SPUs wrote into SLOT's local store since its last turn (sputhr.lisp, MFC-SPU-SPACE): one range over
;; all of it, empty when HI is 0. Written by their host threads and read by SLOT's, with the stripe of the slot.
(declaim (type (simple-array (unsigned-byte 32) (16)) *spu-far-lo* *spu-far-hi*))
(defparameter *spu-far-lo* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spu-far-hi* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))

(defun spu-far-wrote (slot at size)
  "SIZE bytes at AT of SLOT's local store came from another SPU"
  (declare (type (unsigned-byte 32) slot at size))
  (spu-shared-stripe (* slot 128)
    (setf (aref *spu-far-lo* slot) (if (= (aref *spu-far-hi* slot) 0) at (min at (aref *spu-far-lo* slot)))
          (aref *spu-far-hi* slot) (max (+ at size) (aref *spu-far-hi* slot)))
    0)
  nil)

(defun spu-far-told (slot)
  "SLOT's recompiler hears of what came into its local store from other SPUs"
  (declare (type (unsigned-byte 32) slot))
  (unless (= (aref *spu-far-hi* slot) 0)
    (let ((lo 0) (hi 0))
      (declare (type (unsigned-byte 32) lo hi))
      (spu-shared-stripe (* slot 128)
        (setq lo (aref *spu-far-lo* slot) hi (aref *spu-far-hi* slot))
        (setf (aref *spu-far-hi* slot) 0)
        0)
      (when (> hi lo) (isa.spu::spu-mem-wrote (spu-cpu slot) lo (- hi lo)))))
  nil)

(defun spu-slot-before (slot)
  "before a turn of SLOT's SPU: what other SPUs wrote into it, the reservation it may have lost, what it
   wrote for its owner"
  (declare (type (unsigned-byte 32) slot))
  (spu-far-told slot)
  (spu-line-lost (spu-cpu slot))
  (spu-owner-events slot)
  nil)

(defun spu-slot-run (slot budget)
  "SLOT's SPU for at most BUDGET instructions -> how many ran"
  (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 64) budget))
  (if (= *watch-len* 0)
      (spu-exec-slice slot (spu-cpu slot) budget)
      (spu-run-watched slot budget)))

;; the host mode: the time of each slot's last run, written by its own thread
(declaim (type (simple-array (unsigned-byte 64) (16)) *spu-run-us*))
(defparameter *spu-run-us* (make-array 16 :element-type '(unsigned-byte 64) :initial-element 0))

(defun spu-slot-timed-run (slot budget)
  "spu-slot-run, its time kept in *spu-run-us* for spu-slot-after's thread"
  (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 64) budget))
  (let* ((t0 (time-mark)) (n (spu-slot-run slot budget)))
    (setf (aref *spu-run-us* slot) (- (time-mark) t0))
    n))

;; the threads of SPU thread groups (sputhr.lisp defines both again): the SPU of thread T1 (its tag) ended a turn; and,
;; before a tick of the deterministic scheduler, the first instructions of the SPUs that ran none yet -> the most any ran
(declaim (notinline spt-turn-done spt-first-steps))
(defun spt-turn-done (slot t1)
  (declare (type (unsigned-byte 32) slot t1) (ignore slot t1))
  nil)
(defun spt-first-steps () 0)

(defun spu-slot-after (slot n)
  "after a turn of N instructions of SLOT's SPU: what it wrote for its owner,
   the count, and a halt, the codec's entry or a stop for its owner -> N"
  (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 64) n))
  (let* ((cpu (spu-cpu slot)) (status (isa.spu:spu-status cpu)) (owner (aref *spu-owner* slot)) (tag (aref *spu-tag* slot)))
    (spu-owner-events slot)
    (setq *spu-ran* (wrap 64 (+ *spu-ran* n)))
    (cond ((logtest status isa.spu:+spu-halted+)
           (setf (aref *spu-state* slot) spu-dead)
           (spu-report-halt slot)
           (spu-owner-stop slot 1))
          ((and (logtest status isa.spu:+spu-stopped+) (= (isa.spu:spu-stop-code cpu) codec-trap-mp3))
           ;; the entry of our flash codec (codec.lisp): decode, then on to its bi r0
           (codec-call slot (isa.spu:spu-stop-code cpu))
           (spu-go slot (isa.spu:spu-pc cpu)))
          ((logtest status isa.spu:+spu-stopped+)
           (setf (aref *spu-state* slot) spu-parked)
           (spu-owner-stop slot 0)))
    (when (= owner spu-owner-thread) (spt-turn-done slot tag))
    n))

(defun spu-run-slot (slot budget)
  "run SLOT for at most BUDGET instructions -> how many ran"
  (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 64) budget))
  (spu-slot-before slot)
  (spu-slot-after slot (spu-slot-run slot budget)))

(defun spu-runnable-p (slot)
  "T when SLOT's SPU has code to run: it is running, and not blocked on a
   channel whose count is still 0, or blocked with an interrupt to take. A
   slot whose host thread runs it now is taken as runnable without a look
   at its context, which is that thread's (the host mode). An SPU blocked
   on SPU_RdEventStat has no turn in which to see that its reservation was
   lost, so the look happens here: the event is what ends its wait"
  (declare (type (unsigned-byte 32) slot))
  (and (= (aref *spu-state* slot) spu-running)
       (or (= (aref *unit-running* slot) 1)
           (let ((cpu (spu-cpu slot)))
             (or (not (logtest (isa.spu:spu-status cpu) isa.spu:+spu-waiting+))
                 (progn
                   ;; a lost reservation is an event too, and may be the interrupt
                   (when (or (= (isa.spu:spu-wait-ch cpu) 0) (= (isa.spu:spu-ie cpu) 1)) (spu-line-lost cpu))
                   (or (/= (isa.spu::spu-chcnt cpu (isa.spu:spu-wait-ch cpu)) 0)
                       (isa.spu:spu-interrupt-pending cpu))))))))

(defun spu-recheck-usec (slot)
  "SLOT's SPU waits on a channel: when it is SPU_RdEventStat, or the SPU
   has its interrupts enabled, a lost reservation or the decrementer can
   end the wait with nobody to wake it: look again after a millisecond;
   otherwise only a wake ends the wait (0)"
  (declare (type (unsigned-byte 32) slot))
  (let ((cpu (spu-cpu slot)))
    (if (and (= (aref *spu-state* slot) spu-running)
             (logtest (isa.spu:spu-status cpu) isa.spu:+spu-waiting+)
             (or (= (isa.spu:spu-wait-ch cpu) 0) (= (isa.spu:spu-ie cpu) 1)))
        1000
        0)))

(defun spu-run-watched (slot budget)
  "run SLOT an instruction at a time for at most BUDGET, checking the watch
   (watch.lisp) after each -> how many ran"
  (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 64) budget))
  (let ((cpu (spu-cpu slot)) (n 0) (more 1))
    (declare (type (unsigned-byte 64) n) (type (unsigned-byte 1) more))
    (loop while (and (= more 1) (< n budget)) do
      ;; in the host mode the instruction and its check hold the machine
      ;; lock: no other check (a PPU thread's call, the platform's turn) sees
      ;; the SPU's write first and names another writer
      (let* ((pc (isa.spu:spu-pc cpu))
             (k (sched-unit-locked
                  (let ((k (isa.spu:spu-run cpu 1)))
                    (watch-check watch-spu slot pc)
                    k))))
        (setq n (+ n k))
        (when (or (= k 0) (not (logtest (isa.spu:spu-status cpu) isa.spu:+spu-running+))) (setq more 0))))
    n))

(defun spu-owner-stop (slot halted)
  "tell SLOT's owner that its SPU stopped (HALTED 0) or halted (1)"
  (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 1) halted))
  (cond ((= (aref *spu-owner* slot) spu-owner-spurs) (spurs-spu-stop slot halted))
        ((= (aref *spu-owner* slot) spu-owner-job) (jc-spu-stop slot halted))
        ((= (aref *spu-owner* slot) spu-owner-thread) (sputhr-spu-stop slot halted))
        ((= (aref *spu-owner* slot) spu-owner-wkl) (wkl-spu-stop slot halted))
        (t nil)))

(defun spu-owner-events (slot)
  "what SLOT's SPU wrote for its owner to see (the SPU events of a SPURS task or job)"
  (declare (type (unsigned-byte 32) slot))
  (when (/= (aref *spu-state* slot) spu-free)
    (cond ((or (= (aref *spu-owner* slot) spu-owner-spurs) (= (aref *spu-owner* slot) spu-owner-job)
               (= (aref *spu-owner* slot) spu-owner-wkl))
           (spurs-spu-events slot))
          ((= (aref *spu-owner* slot) spu-owner-thread) (sputhr-spu-events slot)))))

(defun spu-busy-p ()
  "T when an SPU has code to run: another SPU's signal ends a wait too, so the channel is looked at, not the status"
  (dotimes (i spu-max nil)
    (when (spu-runnable-p i) (return t))))

(defun spu-tick (budget)
  "run every running SPU for at most BUDGET instructions -> the most any ran"
  (declare (type (unsigned-byte 64) budget))
  (spurs-dispatch)
  (sputhr-dispatch)
  (let ((most (spt-first-steps)))
    (declare (type (unsigned-byte 64) most))
    (dotimes (i spu-max)
      (when (= (aref *spu-state* i) spu-running)
        (setq most (max most (spu-run-slot i budget)))
        ;; what the SPU's owner (the HLE's SPU kernel) wrote for it
        (unless (= *watch-len* 0) (watch-check watch-platform 0 0))))
    most))

(defun spu-report ()
  "a line per SPU in use: its state, owner tag, pc and status, the channel it waits on, its
   reserved line, its pending events with their mask, its decrementer"
  (dotimes (i spu-max)
    (unless (= (aref *spu-state* i) spu-free)
      (let ((cpu (spu-cpu i)))
        (lib:say 0 "  spu " (udec i) " state " (udec (aref *spu-state* i)) " tag " (udec (aref *spu-tag* i))
                 " pc " (hex (isa.spu:spu-pc cpu) 5) " status " (hex (isa.spu:spu-status cpu) 4)
                 " channel " (udec (isa.spu:spu-wait-ch cpu)) " instructions " (udec (isa.spu:spu-insn-count cpu))
                 " reserved line " (hex (isa.spu:spu-llr-ea cpu) 8) " (" (udec (isa.spu:spu-llr-valid cpu)) ")"
                 " events " (hex (isa.spu:spu-event-stat cpu) 4) " mask " (hex (isa.spu:spu-event-mask cpu) 4)
                 " decrementer " (hex (isa.spu:spu-dec cpu) 8))))))

;;; ---- LV2 ------------------------------------------------------------------------------------------

;; The SPUs a process may use, and how many of them raw (RPCS3's sys_spu.cpp
;; [RPCS3], facts only): at most 5 raw. The HLE makes no raw SPU and does not
;; count the SPUs its thread groups use (sputhr.lisp), so the call takes the new one.
(deflv2 169 "sys_spu_initialize" ((max-usable u32) (max-raw u32))
  (cond ((> max-raw 5) cell_einval)
        (t (setq *spu-max-raw* max-raw) cell_ok)))

;; sysPrxForUser keeps the SPU printf server's four callbacks (RPCS3's
;; sys_spu_.cpp [RPCS3], facts only); they are called when an SPU thread
;; group or thread is attached (sys_spu_printf_attach_group and the others),
;; which the HLE does not do yet.
(defhle "sysPrxForUser" "_sys_spu_printf_initialize" ((agcb u32) (dgcb u32) (atcb u32) (dtcb u32))
  (setf (aref *spu-printf-cb* 0) agcb (aref *spu-printf-cb* 1) dgcb
        (aref *spu-printf-cb* 2) atcb (aref *spu-printf-cb* 3) dtcb)
  cell_ok)

(defhle "sysPrxForUser" "_sys_spu_printf_finalize" ()
  (dotimes (i 4) (setf (aref *spu-printf-cb* i) 0))
  cell_ok)
