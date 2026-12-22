;;;; pgfault.lisp - LV2's page faults: a PPU thread at an address where nothing is mapped waits for whoever maps it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A process asks for them an address area at a time
;;;; (sys_mmapper_enable_page_fault_notification). From then on an access of
;;;; a PPU thread where the area has no memory stops the thread in the middle
;;;; of it, and the queue the process named gets an event: the source
;;;; SYS_MEMORY_PAGE_FAULT_EVENT_KEY, the address, the thread's id under the
;;;; kind of thread, the cause. Who receives it maps memory there and lets
;;;; the thread go on (sys_ppu_thread_recover_page_fault): it makes its
;;;; access again, and faults again when still nothing is there.
;;;; sys_ppu_thread_get_page_fault_context gives the waiting thread's
;;;; registers. The numbers, the checks, their codes and the event follow
;;;; RPCS3's sys_mmapper.cpp, sys_ppu_thread.cpp and Thread.cpp [RPCS3]
;;;; (facts only), which gives no registers.
;;;;
;;;; No access of a process that never asks pays for this, nor one to mapped
;;;; memory of one that does: the pages of a watched area that have nothing
;;;; mapped lose their rights on the host (core's HOST-MEM-GUARD, which
;;;; mmapper.lisp's calls keep in step), and an access there is a host fault
;;;; whose handler runs PAGE-FAULT-ENTRY on the thread's own host thread.
;;;; The thread waits there, inside a host instruction, its guest registers
;;;; in the host's. On the deterministic scheduler that is the one host
;;;; thread there is: the other threads take their turns inside the access
;;;; (core/sched's SCHED-WAIT-INSIDE) until the thread may go on. One thread
;;;; at a time waits so; a second one ends the run, named, as the first
;;;; could not go on before it.
;;;;
;;;; What a PS3 of 4.92 answered (tests/lv2/fault.c, 2026-12-22): the checks
;;;; of 327 and their order, and that the context's pc is the access itself.
;;;; Here the registers of the context are the thread's at the start of the
;;;; recompiled block that made the access (at the instruction itself where
;;;; the PPU is interpreted).
;;;;
;;;; Not modelled: the faults of SPU threads and raw SPUs
;;;; (SYS_MEMORY_PAGE_FAULT_NOTIFICATION_SPU_ALLOW), and an access that a
;;;; call makes for the thread, which would stop with the machine lock held.
;;;; Both end the run, named.

(in-package :sys.ps3.lv2)

(defconstant sys_memory_page_fault_event_key #xFFFE000000000000)
(defconstant sys_memory_page_fault_cause_non_mapped 2)
(defconstant sys_memory_page_fault_type_ppu_thread 0)

(define-guest-struct sys-ppu-thread-icontext
  (gpr u64 32) (cr u32) (rsv1 u32) (xer u64) (lr u64) (ctr u64) (pc u64))

(defun page-fault-queue (ea)
  "the slot of the event queue that hears of an access to EA, or OBJ-MAX: something is mapped there, its area is
   not watched, or the queue is gone"
  (declare (type (unsigned-byte 32) ea))
  (let ((a (mm-area-of ea)))
    (if (and (< a mm-area-max) (/= (aref *mm-area-watch* a) 0) (mm-range-free-p ea 1))
        (obj-find (aref *mm-area-watch* a) obj-equeue)
        obj-max)))

(defun page-fault-refused (ea who)
  "the access to EA ends the run: say it, and leave the fault to the host -> 0"
  (declare (type (unsigned-byte 32) ea) (type (unsigned-byte 8) who))
  (host-write-string "lv2: nothing is mapped at ")
  (host-write-hex ea 8)
  (host-write-string (cond ((= who 0) ", which a call was given")
                           ((= who 1) ", which an SPU or the platform accessed")
                           ((= who 3) ", and another thread waits in the middle of an access already (--deterministic)")
                           (t ", and the event queue of its page faults is gone")))
  (host-write-string ": only an access of a PPU thread's own code waits for its page fault event")
  (host-newline)
  0)

(defun page-fault-send (slot ea q)
  "queue Q hears of thread SLOT's access to EA -> CELL_OK, or CELL_EBUSY when it is full"
  (declare (type (unsigned-byte 32) slot ea q))
  (eq-send q sys_memory_page_fault_event_key ea
           (logior (ash sys_memory_page_fault_type_ppu_thread 32) (ppu-thread-id slot))
           sys_memory_page_fault_cause_non_mapped))

(defun page-fault-inside (ea)
  "the access to EA on the deterministic scheduler: the others run until the memory is there, or the run stops -> 1:
   the access is made again; 0: it ends the run"
  (declare (type (unsigned-byte 32) ea))
  (cond
    ((= *sched-in* sched-in-call) (page-fault-refused ea 0))
    ((= *sched-inside* 1) (page-fault-refused ea 3))
    ((/= *sched-in* sched-in-code) (page-fault-refused ea 1))
    (t
     (let ((slot *thr-current*) (q (page-fault-queue ea)))
       (declare (type (unsigned-byte 32) slot q))
       (if (= q obj-max)
           (page-fault-refused ea 2)
           (progn
             ;; a full queue: the access again in a millisecond, its registers untouched
             (if (= (page-fault-send slot ea q) cell_ok)
                 (sched-block slot wait-page-fault ea 0)
                 (sched-block slot wait-retry 0 1000))
             ;; the run stops: the instruction has to end first, on memory that nobody sees any more
             (unless (sched-wait-inside slot) (host-mem-guard (logandc2 ea #xFFFF) #x10000 0))
             1))))))

;; the resolute's fault handler runs it (HOST-MEM-GUARD, src/core/mem.lisp), on the host thread of the access
(define-entry page-fault-entry "mem_fault" (ea)
  (declare (type (unsigned-byte 32) ea))
  (let ((slot (host-sched-self)) (sent 0))
    (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 1) sent))
    (cond
      ((not (sched-host-mode-p)) (page-fault-inside ea))
      ((= (host-sched-held) 1) (page-fault-refused ea 0))
      ((>= slot ppu-thread-max) (page-fault-refused ea 1))
      (t
       (sched-host-relock-step slot)
       (loop
         ;; ready to go on, unless the process ended: this host thread then has nothing to return to
         (unless (sched-host-yield-wait slot)
           (loop (host-sched-wait slot 0)))
         (let ((q (page-fault-queue ea)))
           (declare (type (unsigned-byte 32) q))
           (cond ((< q obj-max)
                  (setq sent 1)
                  (if (= (page-fault-send slot ea q) cell_ok)
                      (sched-block slot wait-page-fault ea 0)
                      ;; the queue is full: again in a millisecond
                      (host-sched-wait slot 1000)))
                 (t (return)))))
       (let ((gone (and (< (mm-area-of ea) mm-area-max) (/= (aref *mm-area-watch* (mm-area-of ea)) 0)
                        (mm-range-free-p ea 1))))
         (sched-host-unlock-step)
         (if gone (page-fault-refused ea 2) 1))))))

(defun page-fault-watch (a)
  "take the guest's rights to what area A has no memory for -> 0, or -1: this host cannot"
  (declare (type (unsigned-byte 32) a))
  (let ((r (host-mem-guard (aref *mm-area-base* a) (aref *mm-area-size* a) 1)))
    (declare (type (signed-byte 32) r))
    (when (= r 0)
      (dotimes (i obj-max)
        (when (and (= (aref *obj-kind* i) obj-mem) (/= (mem-mapped i) 0) (= (mm-area-of (mem-mapped i)) a))
          (host-mem-guard (mem-mapped i) (mem-size i) 0))))
    r))

;; A save state reads every page that may hold data, and a loaded one maps guest memory anew, with all its rights: the
;; watched areas are open while one is saved, and closed again at the next turn of the run loop (OS-TICK)
(declaim (type (unsigned-byte 8) *page-fault-open*))
(defparameter *page-fault-open* 0)
(defun page-fault-open-all ()
  "a state is about to be saved, or was loaded"
  (dotimes (a mm-area-max)
    (when (and (/= (aref *mm-area-base* a) 0) (/= (aref *mm-area-watch* a) 0))
      (host-mem-guard (aref *mm-area-base* a) (aref *mm-area-size* a) 0)
      (setq *page-fault-open* 1)))
  nil)
(defun page-fault-close-all ()
  "the watched areas closed again after PAGE-FAULT-OPEN-ALL"
  (setq *page-fault-open* 0)
  (dotimes (a mm-area-max)
    (when (and (/= (aref *mm-area-base* a) 0) (/= (aref *mm-area-watch* a) 0))
      (page-fault-watch a)))
  nil)

(deflv2 "sys_mmapper_enable_page_fault_notification" ; start-addr event-queue-id
  (let* ((a (mm-area-of start-addr)) (flags (if (= a mm-area-max) 0 (aref *mm-area-flags* a))))
    (cond ((or (= a mm-area-max) (/= (aref *mm-area-base* a) start-addr)) cell_einval)
          ((= (obj-find event-queue-id obj-equeue) obj-max) cell_esrch)
          ;; SPUs may enter the area (no right said is every right), and it does not say that they may cause faults
          ((and (or (/= (logand flags 3) 0) (= (logand flags #xFF) 0))
                (= (logand flags sys_memory_page_fault_notification_spu_allow) 0))
           cell_einval)
          ((/= (aref *mm-area-watch* a) 0) cell_ebusy)
          ((/= (page-fault-watch a) 0)
           (lib:say 1 "mmapper: the page faults of the area at " (hex start-addr 8)
                    " are not watched (CELL_ENOSYS): this host cannot take the rights from guest memory")
           cell_enosys)
          (t (setf (aref *mm-area-watch* a) event-queue-id)
             cell_ok))))

(defun page-faulted-p (slot)
  "T when thread SLOT waits in the middle of an access"
  (declare (type (unsigned-byte 32) slot))
  (and (= (aref *thr-state* slot) thread-waiting) (= (aref *thr-wait* slot) wait-page-fault)))

(deflv2 "sys_ppu_thread_recover_page_fault" ; thread-id
  (let ((slot (ppu-thread-slot thread-id)))
    (cond ((= slot ppu-thread-max) cell_esrch)
          ((not (page-faulted-p slot)) cell_einval)
          (t (sched-resume slot) cell_ok))))

(deflv2 "sys_ppu_thread_get_page_fault_context" ; thread-id ctxt
  (let ((slot (ppu-thread-slot thread-id)))
    (cond ((= slot ppu-thread-max) cell_esrch)
          ((not (page-faulted-p slot)) cell_einval)
          ((= ctxt 0) cell_efault)
          (t (dotimes (i 32)
               (mem-write 64 (+ ctxt (* 8 i)) (aref (ppu-gpr (thr-cpu slot)) i)))
             (guest-set sys-ppu-thread-icontext cr ctxt (ppu-cr (thr-cpu slot)))
             (guest-set sys-ppu-thread-icontext rsv1 ctxt 0)
             (guest-set sys-ppu-thread-icontext xer ctxt (ppu-xer (thr-cpu slot)))
             (guest-set sys-ppu-thread-icontext lr ctxt (ppu-lr (thr-cpu slot)))
             (guest-set sys-ppu-thread-icontext ctr ctxt (ppu-ctr (thr-cpu slot)))
             (guest-set sys-ppu-thread-icontext pc ctxt (ppu-pc (thr-cpu slot)))
             cell_ok))))
