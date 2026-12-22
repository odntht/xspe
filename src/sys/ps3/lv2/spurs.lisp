;;;; spurs.lisp - cellSpurs: SPURS instances, tasksets and their tasks on the SPU pool.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; SPURS runs workloads on a group of SPUs under a kernel that lives in
;;;; the SPUs' local stores. There is no firmware here, so the kernel is the
;;;; HLE: an instance is a record of this file and the game's CellSpurs (its
;;;; workload table: spurswkl.lisp), a taskset is a workload of it and the
;;;; game's CellSpursTaskset kept up to date, and
;;;; each task runs on an SPU of the pool (spu.lisp) of its own from its
;;;; creation to its exit: no two tasks share an SPU, so a task's context is
;;;; never saved, and a SPURS instance's SPU count bounds nothing but its
;;;; name. The task sees the local store its library expects: the kernel's
;;;; context at 0x100, the taskset policy module's at 0x2700, its ELF's
;;;; segments from 0x3000, and the entry points it calls through them (the
;;;; syscall entry at 0xA70, the exit to the kernel at 0x808, the workload
;;;; selection at 0x290) hold stop instructions the HLE answers.
;;;;
;;;; Task syscalls (r3 the number, r4 an argument; the result in r3, back
;;;; to the caller's r0): EXIT ends the task, YIELD and POLL find nothing
;;;; else to run, WAIT_SIGNAL parks the SPU until _cellSpursSendSignal (or
;;;; a queue that signals the task) wakes it.
;;;;
;;;; SPU events: the tasks' SPUs are the threads of the instance's SPU
;;;; thread group; an SPU port is connected to an LV2 event queue by
;;;; cellSpursAttachLv2EventQueue and the event flags' attach, and a task's
;;;; sys_spu_thread_send_event / throw_event (SPU_WrOutMbox then
;;;; SPU_WrOutIntrMbox) goes to that queue (spurs-spu-events).
;;;;
;;;; Layouts, checks, codes, the local store of a task, its registers at
;;;; start and the syscalls' meaning follow RPCS3's cellSpurs.h,
;;;; cellSpurs.cpp, cellSpursSpu.cpp and SPUThread.cpp [RPCS3] (facts only);
;;;; what a task reads of the local store was checked against a game's task
;;;; ELF (the library loads 0x2FB0 for the taskset context's address and
;;;; calls the word at its +0xC4).

(in-package :sys.ps3.lv2)

;;; ---- codes and constants ------------------------------------------------------------------

(defconstant cell_spurs_core_error_inval #x80410702)
(defconstant cell_spurs_core_error_stat #x8041070F)
(defconstant cell_spurs_core_error_busy #x8041070A)
(defconstant cell_spurs_core_error_perm #x80410709)
(defconstant cell_spurs_core_error_align #x80410710)
(defconstant cell_spurs_core_error_null_pointer #x80410711)
(defconstant cell_spurs_core_error_again #x80410701)
(defconstant cell_spurs_core_error_srch #x80410705)
(defconstant cell_spurs_task_error_again #x80410901)
(defconstant cell_spurs_task_error_inval #x80410902)
(defconstant cell_spurs_task_error_nosys #x80410903)
(defconstant cell_spurs_task_error_srch #x80410905)
(defconstant cell_spurs_task_error_noexec #x80410907)
(defconstant cell_spurs_task_error_perm #x80410909)
(defconstant cell_spurs_task_error_busy #x8041090A)
(defconstant cell_spurs_task_error_stat #x8041090F)
(defconstant cell_spurs_task_error_align #x80410910)
(defconstant cell_spurs_task_error_null_pointer #x80410911)

(defconstant spurs-flag-exit-if-no-work #x00000001)      ; SAF_EXIT_IF_NO_WORK
(defconstant spurs-attr-printf #x10000000)       ; SAF_SPU_PRINTF_ENABLED
(defconstant spurs-attr-exclusive #x20000000)    ; SAF_SPU_TGT_EXCLUSIVE_NON_CONTEXT
(defconstant spurs-attr-container #x40000000)    ; SAF_SPU_MEMORY_CONTAINER_SET
(defconstant sys_spu_thread_group_type_exclusive_non_context #x18)

;; an instance's workloads (spurswkl.lisp) and whose policy module each one's is
(defconstant spurs-max-workload 16)
(defconstant cell_spurs_max_workload2 32)       ; a workload id the second set of 16 still has
(defconstant wkl-kind-none 0)
(defconstant wkl-kind-game 1)              ; guest code, which the HLE's kernel runs (spurswkl.lisp)
(defconstant wkl-kind-taskset 2)           ; the firmware's, which this file stands for
(defconstant wkl-kind-job-chain 3)         ; the firmware's job manager (spursjob.lisp)
(defconstant spurs-image-taskset #x200)    ; the taskset policy module's image address and size
(defconstant spurs-taskset-pm-size #x1E40)

(defconstant spurs-max-task 128)
(defconstant spurs-task-top #x3000)
(defconstant spurs-ls-syscall #xA70)
(defconstant spurs-ls-exit #x808)
(defconstant spurs-ls-select #x290)

(define-guest-struct cell-spurs-attribute (:pack 4)
  (revision u32) (sdk-version u32) (nspus u32) (spu-priority s32) (ppu-priority s32)
  (exit-if-no-work u8) (prefix u8 15) (prefix-size u32) (flags u32) (container u32)
  (unk0 u32) (unk1 u32) (swl-priority u8 8) (swl-max-spu u32) (swl-is-preem u32))

(define-guest-struct cell-spurs-taskset-attribute (:pack 4)
  (revision u32) (sdk-version u32) (args u64) (priority u8 8) (max-contention u32)
  (name u32) (taskset-size u32) (enable-clear-ls s32))

;; CellSpursTasksetAttribute2 (512 bytes) and CellSpursTaskset2, a taskset of 0x2900 bytes: the same
;; layout as CellSpursTaskset to 0x1900, then the tasks' exit codes (RPCS3 Modules/cellSpurs.h)
(define-guest-struct cell-spurs-taskset-attribute2 (:pack 8)
  (revision u32) (name u32) (args u64) (priority u8 8) (max-contention u32) (enable-clear-ls s32)
  (task-name-buffer u32))
(defconstant cell-spurs-taskset2-size #x2900)

;; CellSpursTaskset: six bit sets of 128 tasks (bit 31 of word 0 is task 0),
;; then the instance, the argument, the workload; 48 bytes per task from 0x80
(defconstant ts-running #x00)
(defconstant ts-ready #x10)
(defconstant ts-pending-ready #x20)
(defconstant ts-enabled #x30)
(defconstant ts-signalled #x40)
(defconstant ts-waiting #x50)
(defconstant ts-spurs #x60)
(defconstant ts-args #x68)
(defconstant ts-enable-clear-ls #x70)
(defconstant ts-wkl-flag-wait-task #x72)
(defconstant ts-wid #x74)
(defconstant ts-task-info #x80)
(defconstant ts-task-info-size 48)
(defconstant ts-size-field #x1890)
(defconstant cell-spurs-taskset-size #x1900)

;; CellSpursEventFlag
(defconstant ef-events #x00)
(defconstant ef-spu-task-pending-recv #x02)
(defconstant ef-ppu-wait-mask #x04)
(defconstant ef-ppu-wait-slot-mode #x06)
(defconstant ef-ppu-pending-recv #x07)
(defconstant ef-spu-task-used-wait-slots #x08)
(defconstant ef-spu-task-wait-mode #x0A)
(defconstant ef-spu-port #x0C)
(defconstant ef-is-iwl #x0D)
(defconstant ef-direction #x0E)
(defconstant ef-clear-mode #x0F)
(defconstant ef-spu-task-wait-mask #x10)
(defconstant ef-pending-recv-task-events #x30)
(defconstant ef-spu-task-id #x50)
(defconstant ef-addr #x70)
(defconstant ef-event-port-id #x78)
(defconstant ef-event-queue-id #x7C)
(defconstant ef-invalid-port #xFF)
(defconstant ef-spu2spu 0)
(defconstant ef-spu2ppu 1)
(defconstant ef-ppu2spu 2)
(defconstant ef-any2any 3)

;; (spurs-log item...): with --log 3 (*SCHED-LOG*), a line of the HLE's SPURS events
(defmacro spurs-log (&rest items)
  `(when (/= *sched-log* 0) (lib:say 0 ,@items)))

;;; ---- the HLE's tables ---------------------------------------------------------------------

(defconstant spurs-max 4)
(defconstant spurs-ts-max 16)
(defconstant spurs-tk-max 32)

(defconstant tk-free 0)
(defconstant tk-pending 1)         ; created, waits for an SPU of the pool
(defconstant tk-running 2)
(defconstant tk-waiting 3)         ; parked in WAIT_SIGNAL
(defconstant tk-exited 4)          ; Taskset2 task exited, waiting to be joined

(declaim (type (simple-array (unsigned-byte 32) (4)) *sp-ea* *sp-flags*)
         (type (simple-array (unsigned-byte 8) (4)) *sp-nspu* *sp-spu-busy*)
         (type (simple-array (unsigned-byte 32) (256)) *sp-port*)
         (type (simple-array (unsigned-byte 32) (16)) *ts-ea*)
         (type (simple-array (unsigned-byte 8) (16)) *ts-sp*)
         (type (simple-array (unsigned-byte 8) (32)) *tk-ts* *tk-id* *tk-state* *tk-spu* *tk-spu-id* *tk-signal*)
         (type (simple-array (unsigned-byte 32) (32)) *tk-exit-code*)
         (type (unsigned-byte 32) *spurs-scratch*))
(defparameter *sp-ea* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *sp-flags* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *sp-nspu* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
;; bit k set while instance-local SPU k of instance i runs a task, job or game workload
(defparameter *sp-spu-busy* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
;; the LV2 event queue (its id; 0 none) of SPU port p of instance i, at 64 i + p
(defparameter *sp-port* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *ts-ea* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *ts-sp* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *tk-ts* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *tk-id* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *tk-state* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *tk-spu* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *tk-spu-id* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *tk-signal* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *tk-exit-code* (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spurs-scratch* 0)        ; 64 bytes of HLE memory for syscall arguments

(defun spurs-reset ()
  (setq *spurs-scratch* 0)
  (wkl-reset)
  (dotimes (i spurs-max)
    (setf (aref *sp-ea* i) 0 (aref *sp-flags* i) 0 (aref *sp-nspu* i) 0 (aref *sp-spu-busy* i) 0))
  (dotimes (i 256) (setf (aref *sp-port* i) 0))
  (dotimes (i spurs-ts-max) (setf (aref *ts-ea* i) 0 (aref *ts-sp* i) 0))
  (dotimes (i spurs-tk-max)
    (setf (aref *tk-ts* i) 0 (aref *tk-id* i) 0 (aref *tk-state* i) tk-free (aref *tk-spu* i) 0
          (aref *tk-spu-id* i) 0 (aref *tk-signal* i) 0 (aref *tk-exit-code* i) 0)))

(defun spurs-scratch ()
  (when (= *spurs-scratch* 0) (setq *spurs-scratch* (hle-alloc 64 16)))
  *spurs-scratch*)

(defun spurs-find (ea)
  "the instance slot of the CellSpurs at EA, or SPURS-MAX"
  (declare (type (unsigned-byte 32) ea))
  (dotimes (i spurs-max spurs-max)
    (when (and (/= ea 0) (= (aref *sp-ea* i) ea)) (return i))))

(defun spurs-ts-find (ea)
  (declare (type (unsigned-byte 32) ea))
  (dotimes (i spurs-ts-max spurs-ts-max)
    (when (and (/= ea 0) (= (aref *ts-ea* i) ea)) (return i))))

(defun spurs-tk-find (ts id)
  "the task slot of task ID of taskset slot TS (not freed), or SPURS-TK-MAX"
  (declare (type (unsigned-byte 32) ts id))
  (dotimes (i spurs-tk-max spurs-tk-max)
    (when (and (/= (aref *tk-state* i) tk-free) (= (aref *tk-ts* i) ts) (= (aref *tk-id* i) id))
      (return i))))

;;; ---- bit sets of a taskset ------------------------------------------------------------------

(defun ts-bit-word (ts-ea field id)
  (declare (type (unsigned-byte 32) ts-ea field id))
  (+ ts-ea field (* 4 (floor id 32))))

(defun ts-bit (ts-ea field id)
  (declare (type (unsigned-byte 32) ts-ea field id))
  (logtest (mem-read 32 (ts-bit-word ts-ea field id)) (ash #x80000000 (- (mod id 32)))))

(defun ts-set-bit (ts-ea field id on)
  (declare (type (unsigned-byte 32) ts-ea field id) (type (unsigned-byte 1) on))
  (let ((w (ts-bit-word ts-ea field id)) (m (ash #x80000000 (- (mod id 32)))))
    (spu-shared-line w
      (let ((v (mem-read 32 w)))
        (mem-write 32 w (if (= on 1) (logior v m) (logand v (lognot m)))))
      0)
    nil))

;;; ---- the instance -----------------------------------------------------------------------------

(defhle "cellSpurs" "_cellSpursAttributeInitialize"
    ((attr u32) (revision u32) (sdk-version u32) (nspus u32) (spu-priority s32) (ppu-priority s32)
     (exit-if-no-work u8))
  (cond ((= attr 0) cell_spurs_core_error_null_pointer)
        ((/= (logand attr 7) 0) cell_spurs_core_error_align)
        (t (guest-fill attr 512 0)
           (guest-set cell-spurs-attribute revision attr revision)
           (guest-set cell-spurs-attribute sdk-version attr sdk-version)
           (guest-set cell-spurs-attribute nspus attr nspus)
           (guest-set cell-spurs-attribute spu-priority attr spu-priority)
           (guest-set cell-spurs-attribute ppu-priority attr ppu-priority)
           (guest-set cell-spurs-attribute exit-if-no-work attr exit-if-no-work)
           cell_ok)))

(defhle "cellSpurs" "cellSpursAttributeSetNamePrefix" ((attr u32) (prefix u32) (size u32))
  (cond ((or (= attr 0) (= prefix 0)) cell_spurs_core_error_null_pointer)
        ((/= (logand attr 7) 0) cell_spurs_core_error_align)
        ((> size 15) cell_spurs_core_error_inval)
        (t (guest-copy (+ attr (guest-offset cell-spurs-attribute prefix)) prefix size)
           (guest-set cell-spurs-attribute prefix-size attr size)
           cell_ok)))

(defhle "cellSpurs" "cellSpursAttributeEnableSpuPrintfIfAvailable" ((attr u32))
  (cond ((= attr 0) cell_spurs_core_error_null_pointer)
        ((/= (logand attr 7) 0) cell_spurs_core_error_align)
        (t (guest-set cell-spurs-attribute flags attr
                      (logior (guest-ref cell-spurs-attribute flags attr) spurs-attr-printf))
           cell_ok)))

(defhle "cellSpurs" "cellSpursAttributeSetSpuThreadGroupType" ((attr u32) (type s32))
  (cond ((= attr 0) cell_spurs_core_error_null_pointer)
        ((/= (logand attr 7) 0) cell_spurs_core_error_align)
        ((= type sys_spu_thread_group_type_exclusive_non_context)
         (if (logtest (guest-ref cell-spurs-attribute flags attr) spurs-attr-container)
             cell_spurs_core_error_stat
             (progn (guest-set cell-spurs-attribute flags attr
                               (logior (guest-ref cell-spurs-attribute flags attr) spurs-attr-exclusive))
                    cell_ok)))
        ((/= type 0) cell_spurs_core_error_inval)
        (t (guest-set cell-spurs-attribute flags attr
                      (logand (guest-ref cell-spurs-attribute flags attr) (lognot spurs-attr-exclusive)))
           cell_ok)))

(defun spurs-init (spurs revision sdk-version nspus spu-priority ppu-priority flags prefix prefix-size)
  "a new instance at SPURS -> CELL_OK or an error"
  (declare (type (unsigned-byte 32) spurs revision sdk-version nspus flags prefix prefix-size)
           (type (signed-byte 32) spu-priority ppu-priority))
  (cond ((= spurs 0) cell_spurs_core_error_null_pointer)
        ((/= (logand spurs 127) 0) cell_spurs_core_error_align)
        ((> prefix-size 15) cell_spurs_core_error_inval)
        ((or (= nspus 0) (> nspus 6)) cell_spurs_core_error_inval)
        ((< (spurs-find spurs) spurs-max) cell_spurs_core_error_stat)
        (t (let ((slot (spurs-find 0)))
             (dotimes (i spurs-max)
               (when (and (= slot spurs-max) (= (aref *sp-ea* i) 0)) (setq slot i)))
             (if (= slot spurs-max)
                 cell_spurs_core_error_again
                 (progn
                   (spurs-cs-init spurs revision sdk-version nspus spu-priority ppu-priority flags prefix prefix-size)
                   (setf (aref *sp-ea* slot) spurs (aref *sp-nspu* slot) nspus
                         (aref *sp-flags* slot) flags (aref *sp-spu-busy* slot) 0)
                   (dotimes (p 64) (setf (aref *sp-port* (+ (* 64 slot) p)) 0))
                   (spurs-log "spurs: instance " (hex spurs 8) " of " (udec nspus) " SPUs")
                   cell_ok))))))

(defhle "cellSpurs" "cellSpursInitializeWithAttribute" ((spurs u32) (attr u32))
  (cond ((or (= spurs 0) (= attr 0)) cell_spurs_core_error_null_pointer)
        ((/= (logand attr 7) 0) cell_spurs_core_error_align)
        ((> (guest-ref cell-spurs-attribute revision attr) 2) cell_spurs_core_error_inval)
        (t (spurs-init spurs (guest-ref cell-spurs-attribute revision attr)
                       (guest-ref cell-spurs-attribute sdk-version attr)
                       (guest-ref cell-spurs-attribute nspus attr)
                       (guest-ref cell-spurs-attribute spu-priority attr)
                       (guest-ref cell-spurs-attribute ppu-priority attr)
                       (logior (guest-ref cell-spurs-attribute flags attr)
                               (if (= (guest-ref cell-spurs-attribute exit-if-no-work attr) 0)
                                   0
                                   spurs-flag-exit-if-no-work))
                       (+ attr (guest-offset cell-spurs-attribute prefix))
                       (guest-ref cell-spurs-attribute prefix-size attr)))))

(defhle "cellSpurs" "cellSpursInitialize"
    ((spurs u32) (nspus s32) (spu-priority s32) (ppu-priority s32) (exit-if-no-work u8))
  (spurs-init spurs 0 0 (wrap 32 nspus) spu-priority ppu-priority
              (if (= exit-if-no-work 0) 0 spurs-flag-exit-if-no-work) 0 0))

(defun spurs-orphans (s spurs)
  "name the tasks that instance S, being finalized, leaves behind: with no SPU to claim they never run again"
  (declare (type (unsigned-byte 32) s spurs))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (dotimes (i spurs-tk-max)
      (when (and (/= (aref *tk-state* i) tk-free) (/= (aref *tk-state* i) tk-exited)
                 (= (aref *ts-sp* (aref *tk-ts* i)) s))
        (setq n (+ n 1))))
    (when (> n 0)
      (lib:say 1 "spurs: instance " (hex spurs 8) " is finalized with tasks that have not exited (" (udec n)
               "); they never run again")))
  nil)

(defhle "cellSpurs" "cellSpursFinalize" ((spurs u32))
  (let ((s (spurs-find spurs)))
    (cond ((= spurs 0) cell_spurs_core_error_null_pointer)
          ((/= (logand spurs 127) 0) cell_spurs_core_error_align)
          ((= s spurs-max) cell_spurs_core_error_stat)
          (t (spurs-orphans s spurs)
             (wkl-instance-end s)
             (setf (aref *sp-ea* s) 0 (aref *sp-nspu* s) 0)
             cell_ok))))

(defun spurs-port-alloc (s queue dynamic port)
  "connect queue id QUEUE to an SPU port of instance S: the lowest free one
   from 16 when DYNAMIC, else PORT -> the port, or -1 when none is free"
  (declare (type (unsigned-byte 32) s queue dynamic port))
  (let ((p (if (= dynamic 1) 16 port)) (found -1))
    (declare (type (signed-byte 32) found))
    (loop while (and (< found 0) (< p 64) (or (= dynamic 1) (= p port))) do
      (when (= (aref *sp-port* (+ (* 64 s) p)) 0)
        (setf (aref *sp-port* (+ (* 64 s) p)) queue)
        (setq found p))
      (setq p (+ p 1)))
    found))

(defhle "cellSpurs" "cellSpursAttachLv2EventQueue" ((spurs u32) (queue u32) (port u32) (dynamic s32))
  (let ((s (spurs-find spurs)))
    (cond ((or (= spurs 0) (= port 0)) cell_spurs_core_error_null_pointer)
          ((/= (logand spurs 127) 0) cell_spurs_core_error_align)
          ((= s spurs-max) cell_spurs_core_error_stat)
          ((and (= dynamic 0) (> (mem-read 8 port) 15)) cell_spurs_core_error_perm)
          ((= (obj-find queue obj-equeue) obj-max) cell_esrch)
          (t (let ((p (spurs-port-alloc s queue (if (= dynamic 0) 0 1) (mem-read 8 port))))
               (cond ((< p 0) cell_spurs_core_error_busy)
                     (t (mem-write 8 port p) cell_ok)))))))

(defhle "cellSpurs" "cellSpursDetachLv2EventQueue" ((spurs u32) (port u8))
  (let ((s (spurs-find spurs)))
    (cond ((= spurs 0) cell_spurs_core_error_null_pointer)
          ((= s spurs-max) cell_spurs_core_error_stat)
          ((> port 63) cell_spurs_core_error_inval)
          ((= (aref *sp-port* (+ (* 64 s) port)) 0) cell_spurs_core_error_srch)
          (t (setf (aref *sp-port* (+ (* 64 s) port)) 0) cell_ok))))

;;; ---- tasksets ---------------------------------------------------------------------------------

(defhle "cellSpurs" "_cellSpursTasksetAttributeInitialize"
    ((attr u32) (revision u32) (sdk-version u32) (args u64) (priority u32) (max-contention u32))
  (cond ((= attr 0) cell_spurs_task_error_null_pointer)
        ((/= (logand attr 7) 0) cell_spurs_task_error_align)
        (t (guest-fill attr 512 0)
           (guest-set cell-spurs-taskset-attribute revision attr revision)
           (guest-set cell-spurs-taskset-attribute sdk-version attr sdk-version)
           (guest-set cell-spurs-taskset-attribute args attr args)
           (unless (= priority 0)
             (guest-copy (+ attr (guest-offset cell-spurs-taskset-attribute priority)) priority 8))
           (guest-set cell-spurs-taskset-attribute max-contention attr max-contention)
           (guest-set cell-spurs-taskset-attribute taskset-size attr cell-spurs-taskset-size)
           cell_ok)))

(defhle "cellSpurs" "cellSpursTasksetAttributeSetName" ((attr u32) (name u32))
  (cond ((or (= attr 0) (= name 0)) cell_spurs_task_error_null_pointer)
        ((/= (logand attr 7) 0) cell_spurs_task_error_align)
        (t (guest-set cell-spurs-taskset-attribute name attr name) cell_ok)))

(defun spurs-taskset-create (spurs taskset args priority max-contention name size clear-ls)
  "a new taskset: a workload of the instance whose policy module is the
   firmware's (its image address and size, 8 SPUs at least, as the console adds it)"
  (declare (type (unsigned-byte 32) spurs taskset priority max-contention name size)
           (type (unsigned-byte 64) args) (type (signed-byte 32) clear-ls))
  (let ((s (spurs-find spurs)))
    (cond ((or (= spurs 0) (= taskset 0)) cell_spurs_task_error_null_pointer)
          ((or (/= (logand spurs 127) 0) (/= (logand taskset 127) 0)) cell_spurs_task_error_align)
          ((= s spurs-max) cell_spurs_task_error_stat)
          (t (let ((slot (spurs-ts-find 0)))
               (dotimes (i spurs-ts-max)
                 (when (and (= slot spurs-ts-max) (= (aref *ts-ea* i) 0)) (setq slot i)))
               (if (= slot spurs-ts-max)
                   cell_spurs_task_error_again
                   (let ((wid (spurs-wkl-add s wkl-kind-taskset spurs-image-taskset spurs-taskset-pm-size taskset
                                             priority 8 max-contention 0 name 0 0)))
                     (if (= wid spurs-max-workload)
                         cell_spurs_task_error_again
                         (progn
                           (guest-fill taskset (max size cell-spurs-taskset-size) 0)
                           (mem-write 64 (+ taskset ts-spurs) spurs)
                           (mem-write 64 (+ taskset ts-args) args)
                           (mem-write 8 (+ taskset ts-enable-clear-ls) (if (> clear-ls 0) 1 0))
                           (mem-write 8 (+ taskset ts-wkl-flag-wait-task) #x80)
                           (mem-write 32 (+ taskset ts-wid) wid)
                           (mem-write 32 (+ taskset ts-size-field) size)
                           (setf (aref *ts-ea* slot) taskset (aref *ts-sp* slot) s)
                           cell_ok)))))))))

(defhle "cellSpurs" "cellSpursCreateTasksetWithAttribute" ((spurs u32) (taskset u32) (attr u32))
  (cond ((= attr 0) cell_spurs_task_error_null_pointer)
        ((/= (logand attr 7) 0) cell_spurs_task_error_align)
        ((/= (guest-ref cell-spurs-taskset-attribute revision attr) 1) cell_spurs_task_error_inval)
        (t (spurs-taskset-create spurs taskset (guest-ref cell-spurs-taskset-attribute args attr)
                                 (+ attr (guest-offset cell-spurs-taskset-attribute priority))
                                 (guest-ref cell-spurs-taskset-attribute max-contention attr)
                                 (guest-ref cell-spurs-taskset-attribute name attr)
                                 (guest-ref cell-spurs-taskset-attribute taskset-size attr)
                                 (guest-ref cell-spurs-taskset-attribute enable-clear-ls attr)))))

(defhle "cellSpurs" "cellSpursCreateTaskset"
    ((spurs u32) (taskset u32) (args u64) (priority u32) (max-contention u32))
  (spurs-taskset-create spurs taskset args priority max-contention 0 cell-spurs-taskset-size 0))

;; the attribute's defaults: no name or argument, priority 1 on every SPU, 8 SPUs at most
(defhle "cellSpurs" "_cellSpursTasksetAttribute2Initialize" ((attr u32) (revision u32))
  (cond ((= attr 0) cell_spurs_task_error_null_pointer)
        ((/= (logand attr 7) 0) cell_spurs_task_error_align)
        (t (guest-fill attr 512 0)
           (guest-set cell-spurs-taskset-attribute2 revision attr revision)
           (dotimes (i 8) (mem-write 8 (+ attr (guest-offset cell-spurs-taskset-attribute2 priority) i) 1))
           (guest-set cell-spurs-taskset-attribute2 max-contention attr 8)
           cell_ok)))

;; a taskset of the second kind (0x2900 bytes) from ATTR, or from the defaults when ATTR is 0;
;; the attribute's task name buffer needs 16-byte alignment
(defhle "cellSpurs" "cellSpursCreateTaskset2" ((spurs u32) (taskset u32) (attr u32))
  (if (= attr 0)
      (let ((priority (spurs-scratch)))
        (dotimes (i 8) (mem-write 8 (+ priority i) 1))
        (spurs-taskset-create spurs taskset 0 priority 8 0 cell-spurs-taskset2-size 0))
      (cond ((/= (logand attr 7) 0) cell_spurs_task_error_align)
            ((/= (logand (guest-ref cell-spurs-taskset-attribute2 task-name-buffer attr) 15) 0)
             cell_spurs_task_error_align)
            (t (spurs-taskset-create spurs taskset (guest-ref cell-spurs-taskset-attribute2 args attr)
                                     (+ attr (guest-offset cell-spurs-taskset-attribute2 priority))
                                     (guest-ref cell-spurs-taskset-attribute2 max-contention attr)
                                     (guest-ref cell-spurs-taskset-attribute2 name attr)
                                     cell-spurs-taskset2-size
                                     (guest-ref cell-spurs-taskset-attribute2 enable-clear-ls attr))))))

;; CellSpursTaskAttribute (256 bytes, opaque): initialized by _cellSpursTaskAttributeInitialize
;; and consumed by cellSpursCreateTaskWithAttribute.
(defhle "cellSpurs" "_cellSpursTaskAttributeInitialize"
    ((attr u32) (elf u32) (context u32) (size u32) (ls-pattern u32) (argument u32)
     (revision u32) (attr-size u32))
  (cond ((or (= attr 0) (= elf 0)) cell_spurs_task_error_null_pointer)
        ((or (/= (logand attr 15) 0) (/= (logand elf 15) 0) (/= (logand context 15) 0))
         cell_spurs_task_error_align)
        ((or (and (/= context 0) (< size 1024)) (< attr-size 64)) cell_spurs_task_error_inval)
        (t (guest-fill attr 256 0)
           (mem-write 32 attr revision)
           (mem-write 32 (+ attr 4) size)
           (mem-write 64 (+ attr 8) elf)
           (mem-write 64 (+ attr 16) context)
           (unless (= ls-pattern 0) (guest-copy (+ attr 32) ls-pattern 16))
           (unless (= argument 0) (guest-copy (+ attr 48) argument 16))
           cell_ok)))

(defhle "cellSpurs" "cellSpursCreateTaskWithAttribute"
    ((taskset u32) (task-id u32) (attr u32))
  (cond ((= attr 0) cell_spurs_task_error_null_pointer)
        ((/= (logand attr 15) 0) cell_spurs_task_error_align)
        (t (let ((elf (wrap 32 (mem-read 64 (+ attr 8))))
                 (ctx (wrap 32 (mem-read 64 (+ attr 16))))
                 (sz (mem-read 32 (+ attr 4))))
             (spurs-task-create taskset task-id elf ctx sz (+ attr 32) (+ attr 48))))))

;; CellSpursTaskAttribute2 (256 bytes): the revision, the context's size and address, the LS
;; pattern (16 bytes) and the name; RPCS3 sets those fields and leaves the rest as it was.
(defhle "cellSpurs" "_cellSpursTaskAttribute2Initialize" ((attr u32) (revision u32))
  (cond ((= attr 0) cell_spurs_task_error_null_pointer)
        ((/= (logand attr 15) 0) cell_spurs_task_error_align)
        (t (mem-write 32 attr revision)
           (mem-write 32 (+ attr 4) 0)
           (mem-write 64 (+ attr 8) 0)
           (guest-fill (+ attr 16) 16 0)
           (mem-write 32 (+ attr 32) 0)
           cell_ok)))

;; context save area size for LS-PATTERN (128-bit mask of 2 KiB LS blocks; 0x400 header + 0x800/block,
;; max 122 user blocks -> 0x3D400, matching cellSpursCreateTask's context-size encoding)
(defhle "cellSpurs" "cellSpursTaskGetContextSaveAreaSize" ((size u32) (ls-pattern u32))
  (cond ((or (= size 0) (= ls-pattern 0)) cell_spurs_task_error_null_pointer)
        (t (let* ((hi (logand (mem-read 64 ls-pattern) #x03FFFFFFFFFFFFFF))
                  (lo (mem-read 64 (+ ls-pattern 8)))
                  (blocks (+ (logcount hi) (logcount lo))))
             (declare (type u64 hi lo) (type u32 blocks))
             (mem-write 32 size (+ #x400 (* 2048 blocks)))
             cell_ok))))

(defun spurs-ls-word-mask (first end base)
  "32-bit big-endian LS block mask for blocks [FIRST, END) overlapping [BASE, BASE+32):
   bit 31 is block BASE, bit 0 is block BASE+31."
  (declare (type u32 first end base))
  (let ((lo (if (> first base) first base))
        (hi (if (< end (+ base 32)) end (+ base 32)))
        (m 0))
    (declare (type u32 lo hi m))
    (loop while (< lo hi) do
      (let ((k (- lo base)))
        (declare (type u32 k))
        (setq m (logior m (ash #x80000000 (- k)))))
      (setq lo (+ lo 1)))
    m))

;; LS pattern covering [START, START + SIZE) in the 256 KiB local store (128 x 2 KiB blocks,
;; big-endian: bit 31 of word 0 is block 0 [0x0000, 0x0800), bit 0 of word 3 is block 127).
;; START rounds down and START + SIZE rounds up to 2 KiB boundaries.
(defhle "cellSpurs" "cellSpursTaskGenerateLsPattern" ((ls-pattern u32) (start u32) (size u32))
  (cond ((= ls-pattern 0) cell_spurs_task_error_null_pointer)
        ((or (> start #x40000) (> size (- #x40000 start))) cell_spurs_task_error_inval)
        (t (let ((first (if (= size 0) 0 (ash start -11)))
                 (end (if (= size 0) 0 (+ (ash (- (+ start size) 1) -11) 1))))
             (declare (type u32 first end))
             (mem-write 32 ls-pattern (spurs-ls-word-mask first end 0))
             (mem-write 32 (+ ls-pattern 4) (spurs-ls-word-mask first end 32))
             (mem-write 32 (+ ls-pattern 8) (spurs-ls-word-mask first end 64))
             (mem-write 32 (+ ls-pattern 12) (spurs-ls-word-mask first end 96))
             cell_ok))))

;; LS pattern of 2 KiB blocks wholly contained in read-only (PF_W = 0) PT_LOAD segments of the
;; SPU ELF at ELF (rounded inward: start up to 2 KiB, end down to 2 KiB, excluding blocks 0..5
;; below CELL_SPURS_TASK_TOP and any block touched by a writable PT_LOAD segment).
(defhle "cellSpurs" "cellSpursTaskGetReadOnlyAreaPattern" ((ls-pattern u32) (elf u32))
  (cond ((or (= ls-pattern 0) (= elf 0)) cell_spurs_task_error_null_pointer)
        ((/= (logand elf 15) 0) cell_spurs_task_error_align)
        ((or (/= (mem-read 32 elf) #x7F454C46)
             (/= (mem-read 8 (+ elf 4)) 1)           ; ELFCLASS32
             (/= (mem-read 8 (+ elf 5)) 2)           ; ELFDATA2MSB
             (/= (mem-read 16 (+ elf 16)) 2)         ; ET_EXEC
             (/= (mem-read 16 (+ elf 18)) #x17))     ; EM_SPU
         cell_spurs_task_error_noexec)
        (t
         (let ((phoff (mem-read 32 (+ elf 28)))
               (phentsize (mem-read 16 (+ elf 42)))
               (phnum (mem-read 16 (+ elf 44)))
               (ro0 0) (ro1 0) (ro2 0) (ro3 0)
               (rw0 0) (rw1 0) (rw2 0) (rw3 0))
           (declare (type u32 phoff phentsize phnum ro0 ro1 ro2 ro3 rw0 rw1 rw2 rw3))
           (when (and (> phnum 0) (/= phentsize 32))
             (return-from hle cell_spurs_task_error_noexec))
           (dotimes (i phnum)
             (let ((p (+ elf phoff (* 32 i))))
               (when (= (mem-read 32 p) 1)           ; PT_LOAD
                 (let ((vaddr (mem-read 32 (+ p 8)))
                       (memsz (mem-read 32 (+ p 20)))
                       (flags (mem-read 32 (+ p 24))))
                   (declare (type u32 vaddr memsz flags))
                   (when (or (> vaddr #x40000) (> memsz (- #x40000 vaddr)))
                     (return-from hle cell_spurs_task_error_noexec))
                   (when (> memsz 0)
                     (if (logtest flags 2)           ; PF_W: writable segment
                         (let ((first (ash vaddr -11))
                               (end (+ (ash (- (+ vaddr memsz) 1) -11) 1)))
                           (declare (type u32 first end))
                           (setq rw0 (logior rw0 (spurs-ls-word-mask first end 0))
                                 rw1 (logior rw1 (spurs-ls-word-mask first end 32))
                                 rw2 (logior rw2 (spurs-ls-word-mask first end 64))
                                 rw3 (logior rw3 (spurs-ls-word-mask first end 96))))
                         (let* ((raw-first (ash (+ vaddr #x7FF) -11))
                                (first (if (< raw-first 6) 6 raw-first))
                                (end (ash (+ vaddr memsz) -11)))
                           (declare (type u32 raw-first first end))
                           (when (< first end)
                             (setq ro0 (logior ro0 (spurs-ls-word-mask first end 0))
                                   ro1 (logior ro1 (spurs-ls-word-mask first end 32))
                                   ro2 (logior ro2 (spurs-ls-word-mask first end 64))
                                   ro3 (logior ro3 (spurs-ls-word-mask first end 96)))))))))))
           (mem-write 32 ls-pattern (logand ro0 (lognot rw0)))
           (mem-write 32 (+ ls-pattern 4) (logand ro1 (lognot rw1)))
           (mem-write 32 (+ ls-pattern 8) (logand ro2 (lognot rw2)))
           (mem-write 32 (+ ls-pattern 12) (logand ro3 (lognot rw3)))
           cell_ok))))

;; a barrier for TOTAL tasks (1 to 128) of TASKSET. CellSpursBarrier (128 bytes): 0 at 0x00,
;; the tasks still to notify at 0x04, its taskset at 0x34
(defhle "cellSpurs" "cellSpursBarrierInitialize" ((taskset u32) (barrier u32) (total u32))
  (cond ((or (= taskset 0) (= barrier 0)) cell_spurs_task_error_null_pointer)
        ((or (/= (logand taskset 127) 0) (/= (logand barrier 127) 0)) cell_spurs_task_error_align)
        ((or (= total 0) (> total 128)) cell_spurs_task_error_inval)
        ((>= (mem-read 32 (+ taskset ts-wid)) cell_spurs_max_workload2) cell_spurs_task_error_inval)
        (t (guest-fill barrier 128 0)
           (mem-write 32 (+ barrier 4) total)
           (mem-write 32 (+ barrier #x34) taskset)
           cell_ok)))

(defun spurs-taskset-live-p (ts)
  "T while a task of taskset slot TS has not exited"
  (declare (type (unsigned-byte 32) ts))
  (dotimes (i spurs-tk-max nil)
    (when (and (= (aref *tk-ts* i) ts) (/= (aref *tk-state* i) tk-free))
      (return t))))

(defhle "cellSpurs" "cellSpursShutdownTaskset" ((taskset u32))
  (let ((ts (spurs-ts-find taskset)))
    (cond ((= taskset 0) cell_spurs_task_error_null_pointer)
          ((/= (logand taskset 127) 0) cell_spurs_task_error_align)
          ((= ts spurs-ts-max) cell_spurs_task_error_srch)
          ;; TODO: ask the running tasks to end; the HLE has no workload to shut down
          (t cell_ok))))

(defhle "cellSpurs" "cellSpursJoinTaskset" ((taskset u32))
  (let ((ts (spurs-ts-find taskset)))
    (cond ((= taskset 0) cell_spurs_task_error_null_pointer)
          ((/= (logand taskset 127) 0) cell_spurs_task_error_align)
          ((= ts spurs-ts-max) cell_spurs_task_error_srch)
          ((spurs-taskset-live-p ts) (hle-retry cpu taskset))
          ;; its workload is removed with it: the id can be given again
          (t (spurs-wkl-remove (aref *ts-sp* ts) (mem-read 32 (+ taskset ts-wid)))
             (setf (aref *ts-ea* ts) 0)
             cell_ok))))

;;; ---- tasks -------------------------------------------------------------------------------------

(defun spurs-task-create (taskset task-id elf context size ls-pattern argument)
  (declare (type u32 taskset task-id elf context size ls-pattern argument))
  (let ((ts (spurs-ts-find taskset)))
    (cond ((or (= taskset 0) (= elf 0)) cell_spurs_task_error_null_pointer)
          ((or (/= (logand taskset 127) 0) (/= (logand elf 15) 0)) cell_spurs_task_error_align)
          ((/= (logand context 15) 0) cell_spurs_task_error_align)
          ((and (/= context 0) (< size 1024)) cell_spurs_task_error_inval)
          ((= ts spurs-ts-max) cell_spurs_task_error_srch)
          (t
           (let ((id spurs-max-task) (tk spurs-tk-max))
             (dotimes (i spurs-max-task)
               (when (and (= id spurs-max-task) (not (ts-bit taskset ts-enabled i))) (setq id i)))
             (dotimes (i spurs-tk-max)
               (when (and (= tk spurs-tk-max) (= (aref *tk-state* i) tk-free)) (setq tk i)))
             (cond
               ((= id spurs-max-task) cell_spurs_task_error_again)
               ((= tk spurs-tk-max)
                (lib:say 1 "spurs: " (udec spurs-tk-max) " tasks run already; task " (udec id) " of taskset "
                         (hex taskset 8) " is refused (CELL_SPURS_TASK_ERROR_AGAIN)")
                cell_spurs_task_error_again)
               (t
                (let ((info (+ taskset ts-task-info (* ts-task-info-size id))))
                  (guest-fill info ts-task-info-size 0)
                  (unless (= argument 0) (guest-copy info argument 16))
                  (mem-write 64 (+ info #x10) elf)
                  (mem-write 64 (+ info #x18)
                             (logior context (if (= context 0) 0 (if (> size #x3D400) #x7A (ash (- size #x400) -11)))))
                  (unless (= ls-pattern 0) (guest-copy (+ info #x20) ls-pattern 16))
                  (ts-set-bit taskset ts-enabled id 1)
                  (ts-set-bit taskset ts-ready id 1)
                  (setf (aref *tk-ts* tk) ts (aref *tk-id* tk) id (aref *tk-state* tk) tk-pending
                        (aref *tk-signal* tk) 0)
                  (unless (= task-id 0) (mem-write 32 task-id id))
                  (spurs-task-launch tk)
                  cell_ok))))))))

(defhle "cellSpurs" "cellSpursCreateTask"
    ((taskset u32) (task-id u32) (elf u32) (context u32) (size u32) (ls-pattern u32) (argument u32))
  (spurs-task-create taskset task-id elf context size ls-pattern argument))

(defhle "cellSpurs" "cellSpursCreateTask2"
    ((taskset u32) (task-id u32) (elf u32) (argument u32) (attr u32))
  (if (= attr 0)
      (spurs-task-create taskset task-id elf 0 0 0 argument)
      (if (/= (logand attr 15) 0)
          cell_spurs_task_error_align
          (let* ((sz (mem-read 32 (+ attr 4)))
                 (ctx (wrap 32 (mem-read 64 (+ attr 8))))
                 (eff-sz (if (and (/= ctx 0) (= sz 0)) #x400 sz)))
            (spurs-task-create taskset task-id elf ctx eff-sz (+ attr 16) argument)))))

(defhle "cellSpurs" "cellSpursJoinTask2" ((taskset u32) (id u32) (exit-code u32))
  (let ((ts (spurs-ts-find taskset)))
    (cond ((= taskset 0) cell_spurs_task_error_null_pointer)
          ((or (/= (logand taskset 127) 0) (and (/= exit-code 0) (/= (logand exit-code 3) 0)))
           cell_spurs_task_error_align)
          ((>= id spurs-max-task) cell_spurs_task_error_inval)
          ((= ts spurs-ts-max) cell_spurs_task_error_srch)
          (t (let ((tk (spurs-tk-find ts id)))
               (cond ((= tk spurs-tk-max) cell_spurs_task_error_srch)
                     ((= (aref *tk-state* tk) tk-exited)
                      (unless (= exit-code 0) (mem-write 32 exit-code (aref *tk-exit-code* tk)))
                      (setf (aref *tk-state* tk) tk-free)
                      (ts-set-bit taskset ts-enabled id 0)
                      cell_ok)
                     (t (hle-retry cpu taskset))))))))

(defhle "cellSpurs" "cellSpursTryJoinTask2" ((taskset u32) (id u32) (exit-code u32))
  (let ((ts (spurs-ts-find taskset)))
    (cond ((= taskset 0) cell_spurs_task_error_null_pointer)
          ((or (/= (logand taskset 127) 0) (and (/= exit-code 0) (/= (logand exit-code 3) 0)))
           cell_spurs_task_error_align)
          ((>= id spurs-max-task) cell_spurs_task_error_inval)
          ((= ts spurs-ts-max) cell_spurs_task_error_srch)
          (t (let ((tk (spurs-tk-find ts id)))
               (cond ((= tk spurs-tk-max) cell_spurs_task_error_srch)
                     ((= (aref *tk-state* tk) tk-exited)
                      (unless (= exit-code 0) (mem-write 32 exit-code (aref *tk-exit-code* tk)))
                      (setf (aref *tk-state* tk) tk-free)
                      (ts-set-bit taskset ts-enabled id 0)
                      cell_ok)
                     (t cell_spurs_task_error_busy)))))))

(declaim (type (unsigned-byte 32) *spurs-elf-low*))
(defparameter *spurs-elf-low* 0)

(defun spurs-elf-load (slot elf)
  "load the SPU ELF at guest EA ELF into the LS of SLOT -> its entry point,
   or 0 when it is not an SPU executable; the lowest load address in *SPURS-ELF-LOW*"
  (declare (type (unsigned-byte 32) slot elf))
  (if (or (/= (mem-read 32 elf) #x7F454C46) (/= (mem-read 16 (+ elf 18)) #x17))
      0
      (let ((ph (+ elf (mem-read 32 (+ elf 28)))) (n (mem-read 16 (+ elf 44))) (low #x40000))
        (declare (type (unsigned-byte 32) ph n low))
        (dotimes (i n)
          (let ((p (+ ph (* 32 i))))
            (when (= (mem-read 32 p) 1)                        ; PT_LOAD
              (let ((vaddr (mem-read 32 (+ p 8))) (filesz (mem-read 32 (+ p 16))))
                (setq low (min low vaddr))
                (spu-ls-from-mem slot vaddr (+ elf (mem-read 32 (+ p 4))) (min filesz (- #x40000 vaddr)))))))
        (setq *spurs-elf-low* low)
        (mem-read 32 (+ elf 24)))))

(defun spurs-task-launch (tk)
  "start pending task TK on an SPU of the pool, if one is free"
  (declare (type (unsigned-byte 32) tk))
  (let* ((ts (aref *tk-ts* tk)) (taskset (aref *ts-ea* ts)) (id (aref *tk-id* tk))
         (s (aref *ts-sp* ts)) (spurs (aref *sp-ea* s))
         (wid (mem-read 32 (+ taskset ts-wid)))
         (info (+ taskset ts-task-info (* ts-task-info-size id)))
         (elf-word (wrap 32 (mem-read 64 (+ info #x10))))
         (spu-id (spurs-spu-claim s wid 8)))
    (when (< spu-id 8)
      (let ((slot (spu-alloc spu-owner-spurs tk)))
        (if (= slot spu-max)
            (spurs-spu-free s spu-id)
            (let ((entry (spurs-elf-load slot (logand elf-word (lognot 7)))))
              (when (= entry 0)
                (lib:say 1 "spurs: task " (udec id) " of taskset " (hex taskset 8) ": " (hex elf-word 8)
                         " is no SPU ELF; the task exits with CELL_SPURS_TASK_ERROR_NOEXEC")
                (spurs-spu-free s spu-id)
                (spu-release slot)
                (spurs-task-exit tk cell_spurs_task_error_noexec)
                (return-from spurs-task-launch nil))
              ;; the kernel's context (0x100)
              (spu-ls-put64 slot #x1C0 spurs)
              (spu-ls-put32 slot #x1C8 spu-id)
              (spu-ls-put32 slot #x1CC 31)
              (spu-ls-put64 slot #x1D0 taskset)
              (spu-ls-put32 slot #x1DC wid)
              (spu-ls-put32 slot #x1E0 spurs-ls-exit)
              (spu-ls-put32 slot #x1E4 spurs-ls-select)
              (spu-ls-put16 slot #x1E8 #x544B)                          ; "TK"
              ;; the taskset policy module's context (0x2700)
              (spu-ls-from-mem slot #x2700 taskset #x80)
              (spu-ls-from-mem slot #x2780 info ts-task-info-size)
              (spu-ls-put64 slot #x27B8 taskset)
              (spu-ls-put32 slot #x27C4 spurs-ls-syscall)
              (spu-ls-put32 slot #x27CC spu-id)
              (spu-ls-put32 slot #x27D0 31)
              (spu-ls-put32 slot #x27D4 id)
              (spu-ls-put32 slot #x2FB8 #x2700)
              (spu-ls-put32 slot #x2FBC *spurs-elf-low*)
              (spu-ls-put32 slot #x2FD4 (logand elf-word 5))
              ;; the entry points the task calls: stops the HLE answers
              (spu-ls-put32 slot spurs-ls-syscall spurs-ls-syscall)
              (spu-ls-put32 slot spurs-ls-exit spurs-ls-exit)
              (spu-ls-put32 slot spurs-ls-select spurs-ls-select)
              ;; r3 the task's argument, r4 the taskset's argument and the instance
              (spu-set-reg slot 3 (logior (ash (mem-read 64 info) 64) (mem-read 64 (+ info 8))))
              (spu-set-reg slot 4 (logior (ash (mem-read 64 (+ taskset ts-args)) 64) spurs))
              (spu-set-reg-word slot 0 spurs-ls-exit)
              (setf (aref *tk-spu* tk) slot (aref *tk-spu-id* tk) spu-id (aref *tk-state* tk) tk-running)
              (ts-set-bit taskset ts-ready id 0)
              (ts-set-bit taskset ts-running id 1)
              (spurs-log "spurs: task " (udec id) " of taskset " (hex taskset 8) " starts on SPU " (udec slot)
                         " (id " (udec spu-id) ") at " (hex entry 5) " (ELF " (hex elf-word 8) ")")
              (spu-go slot entry)))))))

(defun spurs-dispatch ()
  "start the tasks that wait for an SPU, wake tasks signalled in memory by a
   guest SPU, the job chains' next jobs (spursjob.lisp) and the workloads of
   a game that are ready (spurswkl.lisp)"
  (dotimes (i spurs-tk-max)
    (let ((st (aref *tk-state* i)))
      (cond ((= st tk-pending) (spurs-task-launch i))
            ((= st tk-waiting)
             (let ((ea (aref *ts-ea* (aref *tk-ts* i))) (id (aref *tk-id* i)))
               (when (or (= (aref *tk-signal* i) 1)
                         (ts-bit ea ts-signalled id) (ts-bit ea ts-ready id) (ts-bit ea ts-pending-ready id))
                 (spurs-signal i)))))))
  (jc-dispatch)
  (wkl-dispatch))

(defun spurs-task-exit (tk code)
  "task TK ends with CODE (its exit code, or an error of the HLE)"
  (declare (type (unsigned-byte 32) tk code))
  (let* ((ts (aref *tk-ts* tk)) (taskset (aref *ts-ea* ts)) (id (aref *tk-id* tk)))
    (when (= (aref *tk-state* tk) tk-running)
      (spurs-spu-free (aref *ts-sp* ts) (aref *tk-spu-id* tk)))
    (when (or (= (aref *tk-state* tk) tk-running) (= (aref *tk-state* tk) tk-waiting))
      (spu-release (aref *tk-spu* tk)))
    (ts-set-bit taskset ts-running id 0)
    (ts-set-bit taskset ts-waiting id 0)
    (ts-set-bit taskset ts-ready id 0)
    (if (= (mem-read 32 (+ taskset ts-size-field)) cell-spurs-taskset2-size)
        (setf (aref *tk-state* tk) tk-exited (aref *tk-exit-code* tk) code)
        (progn (setf (aref *tk-state* tk) tk-free)
               (ts-set-bit taskset ts-enabled id 0)))
    (spurs-log "spurs: task " (udec id) " of taskset " (hex taskset 8) " exits with " (hex code 8))
    (hle-retry-wake taskset)))

(defun spurs-return (slot value)
  "end the task's call to the kernel: VALUE in r3, back to r0"
  (declare (type (unsigned-byte 32) slot value))
  (spu-set-reg-word slot 3 value)
  (spu-go slot (logand (spu-reg-word slot 0) #x3FFFC)))

(defun spurs-syscall (tk slot)
  (declare (type (unsigned-byte 32) tk slot))
  (let ((num (logand (spu-reg-word slot 3) 15)))
    (case num
      (0 (spurs-task-exit tk (spu-ls-u32 slot #x2FD0)))                          ; EXIT
      ((1 3) (spurs-return slot 0))                                              ; YIELD, POLL: nothing else
      (2 (let ((ea (aref *ts-ea* (aref *tk-ts* tk))) (id (aref *tk-id* tk)))    ; WAIT_SIGNAL
           (if (or (= (aref *tk-signal* tk) 1) (ts-bit ea ts-signalled id))
               (progn (setf (aref *tk-signal* tk) 0)
                      (ts-set-bit ea ts-signalled id 0)
                      (spurs-return slot 0))
               (progn (spurs-log "spurs: task " (udec id) " waits for a signal")
                      (spurs-spu-free (aref *ts-sp* (aref *tk-ts* tk)) (aref *tk-spu-id* tk))
                      (setf (aref *tk-state* tk) tk-waiting)
                      (ts-set-bit ea ts-running id 0)
                      (ts-set-bit ea ts-waiting id 1)))))
      (t (lib:say 1 "spurs: task " (udec (aref *tk-id* tk)) " made syscall " (udec num)
                  ", which the HLE has not: CELL_SPURS_TASK_ERROR_NOSYS")
         (spurs-return slot cell_spurs_task_error_nosys)))))

(defun spurs-spu-stop (slot halted)
  "the SPU of a task stopped (HALTED 0) or halted (1)"
  (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 1) halted))
  (let* ((tk (aref *spu-tag* slot)) (cpu (spu-cpu slot)) (pc (isa.spu:spu-pc cpu)))
    (cond
      ((= halted 1)
       (lib:say 1 "spurs: task " (udec (aref *tk-id* tk)) " of taskset " (hex (aref *ts-ea* (aref *tk-ts* tk)) 8)
                " halted; it exits with CELL_SPURS_TASK_ERROR_FAULT")
       (spurs-task-exit tk #x8041090D))
      ((= pc (+ spurs-ls-syscall 4)) (spurs-syscall tk slot))
      ((= pc (+ spurs-ls-exit 4)) (spurs-task-exit tk (spu-ls-u32 slot #x2FD0)))
      ((= pc (+ spurs-ls-select 4))
       ;; no other workload: the current one, nothing pending
       (spu-set-reg slot 3 (ash (logior (ash (spu-ls-u32 slot #x1DC) 32) 0) 64))
       (spu-go slot (logand (spu-reg-word slot 0) #x3FFFC)))
      (t
       (lib:say 1 "spurs: task " (udec (aref *tk-id* tk)) " of taskset " (hex (aref *ts-ea* (aref *tk-ts* tk)) 8)
                " stopped with code " (hex (isa.spu:spu-stop-code cpu) 4) " at " (hex pc 5)
                "; it exits with CELL_SPURS_TASK_ERROR_FAULT")
       (spurs-task-exit tk #x8041090D)))))

(defun spurs-signal (tk)
  "signal task TK: a task parked in WAIT_SIGNAL goes on when an SPU of its
   instance is free, another keeps the signal"
  (declare (type (unsigned-byte 32) tk))
  (let* ((ts (aref *tk-ts* tk)) (ea (aref *ts-ea* ts)) (id (aref *tk-id* tk)))
    (cond ((= (aref *tk-state* tk) tk-waiting)
           (let ((spu-id (spurs-spu-claim (aref *ts-sp* ts) (mem-read 32 (+ ea ts-wid)) (aref *tk-spu-id* tk))))
             (cond ((< spu-id 8)
                    (let ((slot (aref *tk-spu* tk)))
                      (setf (aref *tk-spu-id* tk) spu-id (aref *tk-state* tk) tk-running (aref *tk-signal* tk) 0)
                      (spu-ls-put32 slot #x1C8 spu-id)
                      (spu-ls-put32 slot #x27CC spu-id)
                      (ts-set-bit ea ts-waiting id 0)
                      (ts-set-bit ea ts-signalled id 0)
                      (ts-set-bit ea ts-ready id 0)
                      (ts-set-bit ea ts-pending-ready id 0)
                      (ts-set-bit ea ts-running id 1)
                      (spurs-return slot 0)))
                   (t (setf (aref *tk-signal* tk) 1)
                      (ts-set-bit ea ts-signalled id 1)))))
          (t (setf (aref *tk-signal* tk) 1)
             (ts-set-bit ea ts-signalled id 1)))))

(defhle "cellSpurs" "_cellSpursSendSignal" ((taskset u32) (task-id u32))
  (let ((ts (spurs-ts-find taskset)))
    (cond ((= taskset 0) cell_spurs_task_error_null_pointer)
          ((/= (logand taskset 127) 0) cell_spurs_task_error_align)
          ((or (>= task-id spurs-max-task) (= ts spurs-ts-max)) cell_spurs_task_error_inval)
          (t (let ((tk (spurs-tk-find ts task-id)))
               (cond ((or (= tk spurs-tk-max) (= (aref *tk-state* tk) tk-exited))
                      cell_spurs_task_error_srch)
                     (t (spurs-signal tk) cell_ok)))))))

;;; ---- SPU events -------------------------------------------------------------------------------

(defconstant sys_spu_thread_event_user_key #xFFFFFFFF53505501)

(defun spurs-spu-events (slot)
  "a send_event or throw_event the SPU of a task, a job or a kernel wrote
   (SPU_WrOutIntrMbox): the event goes to the queue its port of the
   instance is connected to; send_event gets the result in SPU_RdInMbox"
  (declare (type (unsigned-byte 32) slot))
  (let ((cpu (spu-cpu slot)))
    (when (= (isa.spu:spu-out-intr-mbox-count cpu) 1)
      (let* ((v (isa.spu:spu-out-intr-mbox cpu)) (code (ash v -24))
             (s (cond ((= (aref *spu-owner* slot) spu-owner-job) (aref *jc-sp* (aref *spu-tag* slot)))
                      ((= (aref *spu-owner* slot) spu-owner-wkl) (ash (aref *spu-tag* slot) -3))
                      (t (aref *ts-sp* (aref *tk-ts* (aref *spu-tag* slot))))))
             (port (logand code 63))
             (data (isa.spu:spu-out-mbox cpu)) (queue (aref *sp-port* (+ (* 64 s) port)))
             (q (obj-find queue obj-equeue))
             (r (if (= q obj-max)
                    cell_enotconn
                    ;; data1 the SPU thread's id (the HLE's: 0x02000000 + its pool slot), data2 the
                    ;; port and the value, data3 the mailbox word (RPCS3's SPUThread.cpp, facts only)
                    (eq-send q sys_spu_thread_event_user_key (logior #x02000000 slot)
                             (logior (ash port 32) (logand v #xFFFFFF)) data))))
        (setf (isa.spu:spu-out-intr-mbox-count cpu) 0 (isa.spu:spu-out-mbox-count cpu) 0)
        (spurs-log "spurs: SPU " (udec slot) " event " (hex v 8) " data " (hex data 8) " on port " (udec port)
                   " (queue " (hex queue 8) "): " (hex r 8))
        (cond ((< code 64)
               (isa.spu:spu-write-in-mbox cpu r))
              ((>= code 128)
               (lib:say 1 "spurs: SPU " (udec slot) " wrote " (hex v 8)
                        " to SPU_WrOutIntrMbox, a request the HLE has not")))
        (when (and (/= r cell_ok) (< code 128))
          (lib:say 1 "spurs: SPU " (udec slot) ": the event of SPU port " (udec port) " was not sent ("
                   (hex r 8) ")"))
        (unless (= q obj-max) (spurs-ef-poke queue))))))

;;; ---- lock-free queues --------------------------------------------------------------------------
;;;; A SPURS LF queue is the libsync CellSyncLFQueue (128 bytes) whose
;;;; signal target is the taskset or the instance (its address, the low
;;;; bit set by the caller). Its initial state follows RPCS3's cellSync.cpp
;;;; (syncLFQueueInitialize) [RPCS3] (facts only).
;;;;
;;;; The ANY2ANY protocol, as the SPU side of libsync linked into a game's
;;;; task runs it (measured by running that code on queue states, see
;;;; docs/refs.md): the u16 at 0x0E is the next push pointer and the one at
;;;; 0x08 the pushes completed, the one at 0x06 the next pop pointer and the
;;;; one at 0x00 the pops completed; a pointer runs over 0..2*depth-1 and
;;;; names entry pointer mod depth. A queue is full when push pointer minus
;;;; pops completed (mod 2*depth) reaches depth. A popper that finds it empty
;;;; registers in the u16 at 0x04 (bits 0-4 registered, 5-9 acknowledged,
;;;; 10-14 signalled, each mod 30), writes its id (workload << 8 | task) at
;;;; 0x32 + 2 * (registered mod 15), and waits for a SPURS signal; a
;;;; completed push signals the next registered waiter not yet signalled.
;;;; The PPU push of the HLE copies and completes in one step (no SPU runs
;;;; meanwhile); a push that finds the queue full, or another push still
;;;; open, waits by retrying the call.
;;;;
;;;; The other directions are libsync's version 1: the PPU pushes to a
;;;; PPU2SPU queue as RPCS3's cellSync.cpp (_cellSyncLFQueueGetPushPointer,
;;;; CompletePushPointer) does it [RPCS3] (facts only), the signal to the
;;;; next waiting popper a SPURS signal to its task; a push to another
;;;; direction is CELL_SYNC_ERROR_PERM.

(defconstant cell_sync_error_again #x80410101)
(defconstant cell_sync_error_inval #x80410102)
(defconstant cell_sync_error_stat #x8041010F)
(defconstant cell_sync_error_perm #x80410109)
(defconstant cell_sync_error_align #x80410110)
(defconstant cell_sync_error_null_pointer #x80410111)
(defconstant lfq-spu2ppu 1)
(defconstant lfq-ppu2spu 2)
(defconstant lfq-any2any 3)

(defun lfq-init (q buffer size depth direction signal)
  "cellSyncLFQueueInitialize's checks and state for queue Q -> CELL_OK or a CELL_SYNC_ERROR"
  (declare (type (unsigned-byte 32) q buffer size depth direction signal))
  (let ((used 0) (sdk (if (= *process-sdk-version* #xFFFFFFFF) #x460000 *process-sdk-version*)))
    (declare (type (unsigned-byte 32) used sdk))
    (unless (or (= q 0) (/= (logand q 127) 0) (<= sdk #x17FFFF))
      (dotimes (i 16) (unless (= (mem-read 64 (+ q (* 8 i))) 0) (setq used 1))))
    (cond ((= q 0) cell_sync_error_null_pointer)
          ((and (/= size 0) (= buffer 0)) cell_sync_error_null_pointer)
          ((and (/= size 0) (or (> size #x4000) (/= (mod size 16) 0))) cell_sync_error_inval)
          ((or (= depth 0) (> depth #x7FFF) (> direction 3)) cell_sync_error_inval)
          ((or (/= (logand q 127) 0) (/= (logand buffer 15) 0)) cell_sync_error_align)
          ;; a game built with an SDK past 1.7: the queue's memory must be zero
          ((= used 1) cell_sync_error_stat)
          (t
           (mem-write 32 (+ q #x10) size)
           (mem-write 32 (+ q #x14) depth)
           (mem-write 64 (+ q #x18) (if (= direction lfq-any2any) (logior buffer 1) buffer))
           (mem-write 32 (+ q #x24) direction)
           (mem-write 64 (+ q #x70) signal)
           (if (= direction lfq-any2any)
               (progn (mem-write 16 (+ q #x20) #xFFFF)           ; m_bs[0], m_bs[1]
                      (mem-write 32 (+ q #x28) #xFFFFFFFF)       ; m_v1
                      (mem-write 16 (+ q #x30) #xFFFF)           ; push2
                      (mem-write 16 (+ q #x50) #xFFFF))          ; pop2
               (mem-write 32 (+ q #x20) #xFFFFFFFF))             ; m_bs
           cell_ok))))

(defun spurs-sync-error (r)
  "a CELL_SYNC_ERROR as the SPURS task error of the same number"
  (declare (type (unsigned-byte 32) r))
  (if (= r cell_ok) r (logior #x80410900 (logand r #xFF))))

(defhle "cellSpurs" "_cellSpursLFQueueInitialize"
    ((target u32) (q u32) (buffer u32) (size u32) (depth u32) (direction u32))
  (spurs-sync-error (lfq-init q buffer size depth direction target)))

(defun lfq-taskset (q id)
  "the taskset slot of waiter ID of queue Q: when the queue's target (its low
   7 bits apart) is an instance, its taskset of workload ID >> 8, else the
   taskset there; SPURS-TS-MAX if none"
  (declare (type (unsigned-byte 32) q id))
  (let* ((target (logand (mem-read 64 (+ q #x70)) #xFFFFFF80)) (s (spurs-find target)))
    (if (= s spurs-max)
        (spurs-ts-find target)
        (let ((r spurs-ts-max))
          (declare (type (unsigned-byte 32) r))
          (dotimes (i spurs-ts-max)
            (when (and (= r spurs-ts-max) (/= (aref *ts-ea* i) 0) (= (aref *ts-sp* i) s)
                       (= (mem-read 32 (+ (aref *ts-ea* i) ts-wid)) (ash id -8)))
              (setq r i)))
          r))))

(defun lfq-signal (q id)
  "signal the SPURS task with waiter ID (workload << 8 | task) of queue Q"
  (declare (type (unsigned-byte 32) q id))
  (let* ((ts (lfq-taskset q id))
         (tk (if (= ts spurs-ts-max) spurs-tk-max (spurs-tk-find ts (logand id #xFF)))))
    (if (= tk spurs-tk-max)
        (lib:say 1 "spurs: queue " (hex q 8) ": its waiter " (hex id 4) " of target "
                 (hex (logand (mem-read 64 (+ q #x70)) #xFFFFFFFF) 8) " is no task of the HLE, so no signal is sent")
        (progn (spurs-log "spurs: queue " (hex q 8) " signals task " (udec (logand id #xFF)))
               (spurs-signal tk)))))

(defun lfq-wake-popper (q)
  "after a push to ANY2ANY queue Q: signal the next popper registered and not yet signalled"
  (declare (type (unsigned-byte 32) q))
  (let* ((w (mem-read 16 (+ q 4)))
         (cnt (logand w 31)) (ack (logand (ash w -5) 31)) (sig (logand (ash w -10) 31)))
    (when (> (mod (- (+ cnt 60) ack) 30) (mod (- (+ sig 60) ack) 30))
      (mem-write 16 (+ q 4) (logior (logand w #x83FF) (ash (mod (+ sig 1) 30) 10)))
      (lfq-signal q (mem-read 16 (+ q #x32 (* 2 (mod sig 15))))))))

(defun lfq-entry (q p)
  "the address of the entry pointer P names in queue Q"
  (declare (type (unsigned-byte 32) q p))
  (let ((depth (mem-read 32 (+ q #x14))))
    (+ (wrap 32 (logand (mem-read 64 (+ q #x18)) #xFFFFFFFE))
       (* (if (< p depth) p (- p depth)) (mem-read 32 (+ q #x10))))))

(defun lfq-next (q p)
  "pointer P of queue Q moved on by one (pointers run over 0..2*depth-1)"
  (declare (type (unsigned-byte 32) q p))
  (if (>= (+ p 1) (* 2 (mem-read 32 (+ q #x14)))) 0 (+ p 1)))

(defun lfq-dist (q a b)
  "A - B over the pointers of queue Q (0..2*depth-1)"
  (declare (type (unsigned-byte 32) q a b))
  (let ((d2 (* 2 (mem-read 32 (+ q #x14)))))
    (mod (- (+ a d2) b) d2)))

(defun lfq-clz16 (x)
  "the leading zeros of the 16-bit X"
  (declare (type (unsigned-byte 32) x))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (loop while (and (< n 16) (not (logbitp (- 15 n) x))) do (setq n (+ n 1)))
    n))

(defun lfq1-complete (q pointer cnt-off bits-off busy-a busy-b pack-off hs-off)
  "complete POINTER of a version 1 queue Q, as RPCS3's
   _cellSyncLFQueueCompletePushPointer (CNT-OFF 8, BITS-OFF 0xA, BUSY 6 and 0,
   PACK-OFF 0x30, HS-OFF 0x32) or CompletePopPointer (0, 2, 0xE and 8, 0x50,
   0x52) do it: the count of completed pointers and the bit set of those
   completed out of order, and the next waiter of the other side signalled"
  (declare (type (unsigned-byte 32) q pointer cnt-off bits-off busy-a busy-b pack-off hs-off))
  (let* ((cnt (mem-read 16 (+ q cnt-off))) (bits (mem-read 16 (+ q bits-off)))
         (var1 (lfq-dist q pointer cnt))
         (var2 (lfq-dist q (mem-read 16 (+ q busy-a)) (mem-read 16 (+ q busy-b))))
         (sh (logand (- (+ 15 64) var1) 63))                  ; (u16)(1 slw (15 - var1))
         (var9- (if (logtest sh #x30) 0 (ash 1 (logand sh 15))))
         (var9 (lfq-clz16 (logand (lognot (logior var9- bits)) #xFFFF)))
         (var5 (if (logtest var9 #x30) 0 (logand (ash (logior bits var9-) var9) #xFFFF)))
         (var3 (let ((v (+ cnt var9)) (d2 (* 2 (mem-read 32 (+ q #x14))))) (if (>= v d2) (- v d2) v)))
         (pack (mem-read 16 (+ q pack-off)))
         (p10 (logand (ash pack -10) 31)) (p5 (logand (ash pack -5) 31)) (p0 (logand pack 31))
         (var4 (mod (- (+ p10 30) p5) 30)))
    (mem-write 16 (+ q cnt-off) var3)
    (mem-write 16 (+ q bits-off) var5)
    (when (and (<= (+ var2 var4) 15) (/= p10 p0))
      (mem-write 16 (+ q pack-off) (logior (logand pack #x83FF) (if (= p10 29) 0 (ash (+ p10 1) 10))))
      (lfq-signal q (mem-read 16 (+ q hs-off (* 2 (if (>= p10 15) (- p10 15) p10)))))))
  cell_ok)

(defun lfq-push (cpu q buffer blocking)
  "the PPU's push of BUFFER to queue Q -> CELL_OK or a CELL_SYNC_ERROR; a
   blocking push to a full queue retries the call"
  (declare (type ppu cpu) (type (unsigned-byte 32) q buffer blocking))
  (let ((dir (if (= q 0) 0 (mem-read 32 (+ q #x24)))))
    (cond ((or (= q 0) (= buffer 0)) cell_sync_error_null_pointer)
          ((or (/= (logand q 127) 0) (/= (logand buffer 15) 0)) cell_sync_error_align)
          (t (spu-shared-line q (lfq-push-locked cpu q buffer blocking dir))))))

(defun lfq-push-locked (cpu q buffer blocking dir)
  "lfq-push's checked part, the queue's line held"
  (declare (type ppu cpu) (type (unsigned-byte 32) q buffer blocking dir))
  (cond   ((= dir lfq-any2any)
           ;; one step: copy and complete, no other push may be open
           (let ((p (mem-read 16 (+ q #xE))))
             (cond ((or (>= (lfq-dist q p (mem-read 16 q)) (mem-read 32 (+ q #x14))) (/= p (mem-read 16 (+ q 8))))
                    (if (= blocking 0) cell_sync_error_again (hle-retry cpu q)))
                   (t (guest-copy (lfq-entry q p) buffer (mem-read 32 (+ q #x10)))
                      (mem-write 16 (+ q #xE) (lfq-next q p))
                      (mem-write 16 (+ q 8) (lfq-next q p))
                      (lfq-wake-popper q)
                      cell_ok))))
          ((/= dir lfq-ppu2spu) cell_sync_error_perm)
          (t
           ;; version 1, as RPCS3's _cellSyncLFQueueGetPushPointer and CompletePushPointer
           (let ((p (mem-read 16 (+ q #xE))))
             (cond ((>= (lfq-dist q p (mem-read 16 q)) (mem-read 32 (+ q #x14)))
                    (if (= blocking 0) cell_sync_error_again (hle-retry cpu q)))
                   (t (mem-write 16 (+ q #xE) (lfq-next q p))
                      (guest-copy (lfq-entry q p) buffer (mem-read 32 (+ q #x10)))
                      (lfq1-complete q p 8 #xA 6 0 #x30 #x32)))))))

(defhle "cellSpurs" "_cellSpursLFQueuePushBody" ((q u32) (buffer u32) (blocking u32))
  (lfq-push cpu q buffer blocking))

;; The PPU side of the HLE never sleeps on a queue's LV2 event queue (a
;; blocked push or pop retries), so attaching one has nothing to connect.
(defhle "cellSpurs" "cellSpursLFQueueAttachLv2EventQueue" ((q u32))
  (cond ((= q 0) cell_sync_error_null_pointer)
        ((/= (logand q 127) 0) cell_sync_error_align)
        (t cell_ok)))

(defhle "cellSpurs" "cellSpursLFQueueDetachLv2EventQueue" ((q u32))
  (cond ((= q 0) cell_sync_error_null_pointer)
        ((/= (logand q 127) 0) cell_sync_error_align)
        (t cell_ok)))

;;; ---- queues -------------------------------------------------------------------------------------
;;;; A SPURS queue (128 bytes) is not an LF queue. Its layout and protocol,
;;;; as a game's task's own push code reads and writes them (run on queue
;;;; states, see docs/refs.md): the s32 at 0 counts pops and the one at 4
;;;; pushes, over 0..2*depth-1, each the bitwise NOT of its pointer while a
;;;; pop or push of it is open (the slot is not yet free, or not yet full);
;;;; size at 8, depth at 0xC, the buffer (u64) at 0x10, the direction at 0x1C.
;;;; A task that must wait (pushing to a full queue, popping an empty one)
;;;; appends itself to the waiters: their count in bytes 0x30 and 0x50, task
;;;; ids from 0x31, workload ids from 0x51; it waits for a SPURS signal and,
;;;; woken, takes the first entry off. The PPU's push or pop signals the first
;;;; waiter. The other bytes stay zero here: the LV2 event queue's link (a PPU
;;;; that sleeps on the queue) is not needed by the HLE, whose blocking calls
;;;; retry.

(defconstant sq-max 64)
(declaim (type (simple-array (unsigned-byte 32) (64)) *sq-ea*)
         (type (simple-array (unsigned-byte 8) (64)) *sq-sp*))
(defparameter *sq-ea* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *sq-sp* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0))   ; its instance slot

(defun sq-reset () (dotimes (i sq-max) (setf (aref *sq-ea* i) 0)))

(defun sq-find (q)
  (declare (type (unsigned-byte 32) q))
  (dotimes (i sq-max sq-max) (when (and (/= q 0) (= (aref *sq-ea* i) q)) (return i))))

(defun sq-wake (q)
  "signal the first task waiting on SPURS queue Q"
  (declare (type (unsigned-byte 32) q))
  (when (> (mem-read 8 (+ q #x30)) 0)
    (let* ((task (mem-read 8 (+ q #x31))) (wid (mem-read 8 (+ q #x51)))
           (i (sq-find q)) (ts spurs-ts-max))
      (declare (type (unsigned-byte 32) ts))
      (unless (= i sq-max)
        (dotimes (k spurs-ts-max)
          (when (and (= ts spurs-ts-max) (/= (aref *ts-ea* k) 0) (= (aref *ts-sp* k) (aref *sq-sp* i))
                     (= (mem-read 32 (+ (aref *ts-ea* k) ts-wid)) wid))
            (setq ts k))))
      (let ((tk (if (= ts spurs-ts-max) spurs-tk-max (spurs-tk-find ts task))))
        (if (= tk spurs-tk-max)
            (lib:say 1 "spurs: queue " (hex q 8) ": its waiter, task " (udec task) " of workload " (udec wid)
                     ", is no task of the HLE, so no signal is sent")
            (progn (spurs-log "spurs: queue " (hex q 8) " signals task " (udec task))
                   (spurs-signal tk)))))))

(defun sq-ptr (v)
  "a counter of a SPURS queue as the pointer it holds, open or not"
  (declare (type (unsigned-byte 32) v))
  (if (logbitp 31 v) (logand (lognot v) #xFFFFFFFF) v))

(defhle "cellSpurs" "_cellSpursQueueInitialize"
    ((spurs u32) (taskset u32) (q u32) (buffer u32) (size u32) (depth u32) (direction u32))
  (let ((s (if (= taskset 0) (spurs-find spurs) (let ((ts (spurs-ts-find taskset))) (if (= ts spurs-ts-max) spurs-max (aref *ts-sp* ts)))))
        (slot (sq-find q)))
    (when (= slot sq-max)
      (dotimes (i sq-max) (when (and (= slot sq-max) (= (aref *sq-ea* i) 0)) (setq slot i))))
    (cond ((or (= q 0) (and (= spurs 0) (= taskset 0)) (and (/= size 0) (= buffer 0))) cell_spurs_task_error_null_pointer)
          ((or (/= (logand q 127) 0) (/= (logand buffer 15) 0) (/= (logand taskset 127) 0)) cell_spurs_task_error_align)
          ((or (/= (mod size 16) 0) (> size #x4000) (= depth 0) (> depth #x7FFF) (> direction 3)) cell_spurs_task_error_inval)
          ((= s spurs-max) cell_spurs_task_error_srch)
          ((= slot sq-max)
           (lib:say 1 "spurs: " (udec sq-max) " queues exist already; queue " (hex q 8) " is refused (CELL_SPURS_TASK_ERROR_AGAIN)")
           cell_spurs_task_error_again)
          (t (guest-fill q 128 0)
             (mem-write 32 (+ q 8) size)
             (mem-write 32 (+ q #xC) depth)
             (mem-write 64 (+ q #x10) buffer)
             (mem-write 32 (+ q #x1C) direction)
             (setf (aref *sq-ea* slot) q (aref *sq-sp* slot) s)
             cell_ok))))

(defun sq-transfer (cpu q buffer push peek blocking)
  "the PPU's push (PUSH 1) of BUFFER to SPURS queue Q, or its pop (or PEEK) into BUFFER"
  (declare (type ppu cpu) (type (unsigned-byte 32) q buffer push peek blocking))
  (let ((dir (if (= q 0) 0 (mem-read 32 (+ q #x1C)))))
    (cond ((or (= q 0) (= buffer 0)) cell_spurs_task_error_null_pointer)
          ((or (/= (logand q 127) 0) (/= (logand buffer 15) 0)) cell_spurs_task_error_align)
          ((/= dir (if (= push 1) lfq-ppu2spu lfq-spu2ppu)) cell_spurs_task_error_perm)
          (t
           (spu-shared-line q
           (let* ((pop (mem-read 32 q)) (pushed (mem-read 32 (+ q 4)))
                  (size (mem-read 32 (+ q 8))) (depth (mem-read 32 (+ q #xC))) (d2 (* 2 depth))
                  (used (mod (- (+ (sq-ptr pushed) d2) (sq-ptr pop)) d2))
                  (mine (if (= push 1) pushed pop))
                  (entry (+ (wrap 32 (mem-read 64 (+ q #x10))) (* (mod mine depth) size))))
             (cond ((logbitp 31 mine) cell_spurs_task_error_busy)          ; the PPU's own side is open
                   ((if (= push 1) (>= used depth) (= used 0))
                    (if (= blocking 0) cell_spurs_task_error_again (hle-retry cpu q)))
                   ((= peek 1) (guest-copy buffer entry size) cell_ok)
                   (t (if (= push 1) (guest-copy entry buffer size) (guest-copy buffer entry size))
                      (mem-write 32 (+ q (if (= push 1) 4 0)) (if (>= (+ mine 1) d2) 0 (+ mine 1)))
                      (sq-wake q)
                      cell_ok))))))))

(defhle "cellSpurs" "cellSpursQueuePushBody" ((q u32) (buffer u32) (blocking u32))
  (sq-transfer cpu q buffer 1 0 blocking))

(defhle "cellSpurs" "cellSpursQueuePopBody" ((q u32) (buffer u32) (peek u32) (blocking u32))
  (sq-transfer cpu q buffer 0 peek blocking))

;; The PPU side of the HLE never sleeps on a queue's LV2 event queue (a
;; blocked push or pop retries), so attaching one has nothing to connect.
(defhle "cellSpurs" "cellSpursQueueAttachLv2EventQueue" ((q u32))
  (cond ((= q 0) cell_spurs_task_error_null_pointer)
        ((/= (logand q 127) 0) cell_spurs_task_error_align)
        (t cell_ok)))

(defhle "cellSpurs" "cellSpursQueueDetachLv2EventQueue" ((q u32))
  (cond ((= q 0) cell_spurs_task_error_null_pointer)
        ((/= (logand q 127) 0) cell_spurs_task_error_align)
        (t cell_ok)))

;;; ---- event flags --------------------------------------------------------------------------------
;;;; A PPU thread waiting on a flag waits for an event on the flag's LV2
;;;; queue, which the SPU side sends when the thread's condition is met. The
;;;; HLE call retries (HLE-RETRY) until that event is there; the flag's
;;;; waiter is kept in a small table.

(defconstant ef-wait-max 8)
(declaim (type (simple-array (unsigned-byte 32) (8)) *ef-wait-ea* *ef-wait-thr*))
(defparameter *ef-wait-ea* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *ef-wait-thr* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))

(defun spurs-ef-reset ()
  (dotimes (i ef-wait-max) (setf (aref *ef-wait-ea* i) 0 (aref *ef-wait-thr* i) 0)))

(defun spurs-ef-poke (queue)
  "an event reached QUEUE: the threads waiting on a flag of that queue look again"
  (declare (type (unsigned-byte 32) queue))
  (dotimes (i ef-wait-max)
    (let ((ea (aref *ef-wait-ea* i)))
      (when (and (/= ea 0) (= (mem-read 32 (+ ea ef-event-queue-id)) queue))
        (hle-retry-wake ea)))))

(defun spurs-ef-spurs (ef)
  "the instance slot of event flag EF"
  (declare (type (unsigned-byte 32) ef))
  (let ((addr (wrap 32 (mem-read 64 (+ ef ef-addr)))))
    (spurs-find (if (= (mem-read 8 (+ ef ef-is-iwl)) 1) addr (wrap 32 (mem-read 64 (+ addr ts-spurs)))))))

(defhle "cellSpurs" "_cellSpursEventFlagInitialize"
    ((spurs u32) (taskset u32) (ef u32) (clear-mode u32) (direction u32))
  (cond ((or (and (= taskset 0) (= spurs 0)) (= ef 0)) cell_spurs_task_error_null_pointer)
        ((or (/= (logand spurs 127) 0) (/= (logand taskset 127) 0) (/= (logand ef 127) 0))
         cell_spurs_task_error_align)
        ((and (/= taskset 0) (>= (mem-read 32 (+ taskset ts-wid)) 32)) cell_spurs_task_error_inval)
        ((or (> direction 3) (> clear-mode 1)) cell_spurs_task_error_inval)
        (t (guest-fill ef 128 0)
           (mem-write 8 (+ ef ef-direction) direction)
           (mem-write 8 (+ ef ef-clear-mode) clear-mode)
           (mem-write 8 (+ ef ef-spu-port) ef-invalid-port)
           (if (/= taskset 0)
               (mem-write 64 (+ ef ef-addr) taskset)
               (progn (mem-write 8 (+ ef ef-is-iwl) 1) (mem-write 64 (+ ef ef-addr) spurs)))
           cell_ok)))

(defhle "cellSpurs" "cellSpursEventFlagAttachLv2EventQueue" ((ef u32))
  (let ((dir (mem-read 8 (+ ef ef-direction))) (s (if (= ef 0) spurs-max (spurs-ef-spurs ef))))
    (cond ((= ef 0) cell_spurs_task_error_null_pointer)
          ((/= (logand ef 127) 0) cell_spurs_task_error_again)
          ((not (or (= dir ef-spu2ppu) (= dir ef-any2any))) cell_spurs_task_error_perm)
          ((/= (mem-read 8 (+ ef ef-spu-port)) ef-invalid-port) cell_spurs_task_error_stat)
          ((= s spurs-max) cell_spurs_task_error_stat)
          (t
           (let* ((m (spurs-scratch)) (attr (+ m 16)))
             (guest-set sys-event-queue-attribute protocol attr sys_sync_priority)
             (guest-set sys-event-queue-attribute type attr sys_ppu_queue)
             (guest-set sys-event-queue-attribute name attr #x5F73707545764600)   ; "_spuEvF"
             (let ((r (call-lv2 "sys_event_queue_create" cpu m attr 0 1)))
               (if (/= r cell_ok)
                   (logior #x80410900 (logand r #xFF))
                   (let* ((queue (mem-read 32 m)) (p (spurs-port-alloc s queue 1 0)))
                     (cond ((< p 0) cell_spurs_core_error_busy)
                           (t
                            (when (= dir ef-any2any)
                              (call-lv2 "sys_event_port_create" cpu (+ m 4) sys_event_port_local 0)
                              (call-lv2 "sys_event_port_connect_local" cpu (mem-read 32 (+ m 4)) queue)
                              (mem-write 32 (+ ef ef-event-port-id) (mem-read 32 (+ m 4))))
                            (mem-write 32 (+ ef ef-event-queue-id) queue)
                            (mem-write 8 (+ ef ef-spu-port) p)
                            cell_ok))))))))))

(defhle "cellSpurs" "cellSpursEventFlagDetachLv2EventQueue" ((ef u32))
  (let ((dir (mem-read 8 (+ ef ef-direction))))
    (cond ((= ef 0) cell_spurs_task_error_null_pointer)
          ((/= (logand ef 127) 0) cell_spurs_task_error_again)
          ((not (or (= dir ef-spu2ppu) (= dir ef-any2any))) cell_spurs_task_error_perm)
          ((= (mem-read 8 (+ ef ef-spu-port)) ef-invalid-port) cell_spurs_task_error_stat)
          ((or (/= (mem-read 16 (+ ef ef-ppu-wait-mask)) 0) (/= (mem-read 8 (+ ef ef-ppu-pending-recv)) 0))
           cell_spurs_task_error_busy)
          (t (let ((s (spurs-ef-spurs ef)) (p (mem-read 8 (+ ef ef-spu-port))))
               (mem-write 8 (+ ef ef-spu-port) ef-invalid-port)
               (unless (= s spurs-max) (setf (aref *sp-port* (+ (* 64 s) p)) 0))
               (call-lv2 "sys_event_queue_destroy" cpu (mem-read 32 (+ ef ef-event-queue-id)) 1)
               cell_ok)))))

(defun spurs-ef-waiter (ef thr)
  "the wait table entry of thread THR on flag EF, or EF-WAIT-MAX"
  (declare (type (unsigned-byte 32) ef thr))
  (dotimes (i ef-wait-max ef-wait-max)
    (when (and (= (aref *ef-wait-ea* i) ef) (= (aref *ef-wait-thr* i) thr)) (return i))))

(defhle "cellSpurs" "cellSpursEventFlagWait" ((ef u32) (mask u32) (mode u32))
  (spu-shared-line ef (spurs-ef-wait cpu ef mask mode)))

(defun spurs-ef-try-wait (ef mask mode)
  "cellSpursEventFlagTryWait, the flag's line held ([RPCS3] cellSpurs.cpp, facts only)"
  (declare (type (unsigned-byte 32) ef mask mode))
  (let ((dir (mem-read 8 (+ ef ef-direction))))
    (cond
      ((or (= ef 0) (= mask 0)) cell_spurs_task_error_null_pointer)
      ((/= (logand ef 127) 0) cell_spurs_task_error_align)
      ((> mode 1) cell_spurs_task_error_inval)
      ((not (or (= dir ef-spu2ppu) (= dir ef-any2any))) cell_spurs_task_error_perm)
      ((or (/= (mem-read 16 (+ ef ef-ppu-wait-mask)) 0) (/= (mem-read 8 (+ ef ef-ppu-pending-recv)) 0))
       cell_spurs_task_error_busy)
      (t
       (let* ((want (mem-read 16 mask)) (events (mem-read 16 (+ ef ef-events))) (got (logand events want)))
         (cond
           ((or (= (logand want (lognot got)) 0) (and (= mode 0) (/= got 0)))
            (when (= (mem-read 8 (+ ef ef-clear-mode)) 0)
              (mem-write 16 (+ ef ef-events) (logand events (lognot got))))
            (mem-write 16 mask got)
            cell_ok)
           (t cell_spurs_task_error_busy)))))))

(defhle "cellSpurs" "cellSpursEventFlagTryWait" ((ef u32) (mask u32) (mode u32))
  (spu-shared-line ef (spurs-ef-try-wait ef mask mode)))

(defun spurs-ef-wait (cpu ef mask mode)
  "cellSpursEventFlagWait, the flag's line held"
  (declare (type ppu cpu) (type (unsigned-byte 32) ef mask mode))
  (let ((dir (mem-read 8 (+ ef ef-direction))) (w (spurs-ef-waiter ef *thr-current*)))
    (cond
      ((< w ef-wait-max)
       ;; waiting already: the event the SPU side sends ends the wait
       (let ((q (obj-find (mem-read 32 (+ ef ef-event-queue-id)) obj-equeue)))
         (cond ((and (< q obj-max) (> (eq-count q) 0))
                (eq-pop q)
                (setf (aref *ef-wait-ea* w) 0)
                (let ((i (if (= dir ef-any2any) (ash (mem-read 8 (+ ef ef-ppu-wait-slot-mode)) -4) 0)))
                  (mem-write 16 mask (mem-read 16 (+ ef ef-pending-recv-task-events (* 2 i)))))
                (mem-write 8 (+ ef ef-ppu-pending-recv) 0)
                cell_ok)
               ((= q obj-max) (setf (aref *ef-wait-ea* w) 0) cell_spurs_task_error_stat)
               (t (hle-retry cpu ef)))))
      ((or (= ef 0) (= mask 0)) cell_spurs_task_error_null_pointer)
      ((/= (logand ef 127) 0) cell_spurs_task_error_align)
      ((> mode 1) cell_spurs_task_error_inval)
      ((not (or (= dir ef-spu2ppu) (= dir ef-any2any))) cell_spurs_task_error_perm)
      ((= (mem-read 8 (+ ef ef-spu-port)) ef-invalid-port) cell_spurs_task_error_stat)
      ((or (/= (mem-read 16 (+ ef ef-ppu-wait-mask)) 0) (/= (mem-read 8 (+ ef ef-ppu-pending-recv)) 0))
       cell_spurs_task_error_busy)
      (t
       (let* ((want (mem-read 16 mask)) (events (mem-read 16 (+ ef ef-events))) (got (logand events want)))
         (cond
           ((or (= (logand want (lognot got)) 0) (and (= mode 0) (/= got 0)))
            ;; met now (TODO: the AND/OR conflicts with waiting tasks of an ANY2ANY flag)
            (when (= (mem-read 8 (+ ef ef-clear-mode)) 0)
              (mem-write 16 (+ ef ef-events) (logand events (lognot got))))
            (mem-write 16 mask got)
            cell_ok)
           (t
            (let ((slot 0) (e ef-wait-max))
              (declare (type (unsigned-byte 32) slot))
              (when (= dir ef-any2any)
                (let ((used (mem-read 16 (+ ef ef-spu-task-used-wait-slots))))
                  (loop while (and (< slot 16) (logtest used 1)) do
                    (setq used (ash used -1) slot (+ slot 1)))))
              (dotimes (i ef-wait-max)
                (when (and (= e ef-wait-max) (= (aref *ef-wait-ea* i) 0)) (setq e i)))
              (cond ((or (= slot 16) (= e ef-wait-max)) cell_spurs_task_error_busy)
                    (t (mem-write 8 (+ ef ef-ppu-wait-slot-mode)
                                  (logior (if (= dir ef-any2any) (ash (- 15 slot) 4) 0) mode))
                       (mem-write 16 (+ ef ef-ppu-wait-mask) want)
                       (setf (aref *ef-wait-ea* e) ef (aref *ef-wait-thr* e) *thr-current*)
                       (hle-retry cpu ef)))))))))))

(defhle "cellSpurs" "cellSpursEventFlagClear" ((ef u32) (bits u16))
  (cond ((= ef 0) cell_spurs_task_error_null_pointer)
        ((/= (logand ef 127) 0) cell_spurs_task_error_align)
        (t (spu-shared-line ef
             (mem-write 16 (+ ef ef-events) (logand (mem-read 16 (+ ef ef-events)) (lognot bits)))
             0)
           cell_ok)))

(defhle "cellSpurs" "cellSpursEventFlagSet" ((ef u32) (bits u16))
  (cond ((= ef 0) cell_spurs_task_error_null_pointer)
        ((/= (logand ef 127) 0) cell_spurs_task_error_align)
        (t (let ((dir (mem-read 8 (+ ef ef-direction))))
             (if (not (or (= dir ef-ppu2spu) (= dir ef-any2any)))
                 cell_spurs_task_error_perm
                 (progn
                   (spu-shared-line ef
                     (let* ((events (logior (mem-read 16 (+ ef ef-events)) bits))
                            (used (mem-read 16 (+ ef ef-spu-task-used-wait-slots)))
                            (pending (mem-read 16 (+ ef ef-spu-task-pending-recv)))
                            (wmode (mem-read 16 (+ ef ef-spu-task-wait-mode)))
                            (auto (= (mem-read 8 (+ ef ef-clear-mode)) 0))
                            (is-iwl (= (mem-read 8 (+ ef ef-is-iwl)) 1))
                            (ts-ea (if is-iwl 0 (wrap 32 (mem-read 64 (+ ef ef-addr)))))
                            (ts (if (= ts-ea 0) spurs-ts-max (spurs-ts-find ts-ea))))
                       (declare (type (unsigned-byte 16) events used pending wmode))
                       (dotimes (i 16)
                         (let ((bit (ash 1 (- 15 i))))
                           (when (and (logtest used bit) (not (logtest pending bit)))
                             (let* ((want (mem-read 16 (+ ef ef-spu-task-wait-mask (* 2 i))))
                                    (got (logand events want))
                                    (is-and (logtest wmode bit)))
                               (when (if is-and (= got want) (/= got 0))
                                 (setq pending (logior pending bit))
                                 (mem-write 16 (+ ef ef-pending-recv-task-events (* 2 i)) got)
                                 (when auto (setq events (logand events (lognot got))))
                                 (when (< ts spurs-ts-max)
                                   (let ((tk (spurs-tk-find ts (mem-read 8 (+ ef ef-spu-task-id i)))))
                                     (when (< tk spurs-tk-max) (spurs-signal tk)))))))))
                       (mem-write 16 (+ ef ef-spu-task-pending-recv) pending)
                       (when (and (= dir ef-any2any) (= (mem-read 8 (+ ef ef-ppu-pending-recv)) 0))
                         (let ((pwant (mem-read 16 (+ ef ef-ppu-wait-mask))))
                           (when (/= pwant 0)
                             (let* ((slot-mode (mem-read 8 (+ ef ef-ppu-wait-slot-mode)))
                                    (pmode (logand slot-mode 1))
                                    (pslot (ash slot-mode -4))
                                    (got (logand events pwant)))
                               (when (or (= (logand pwant (lognot got)) 0) (and (= pmode 0) (/= got 0)))
                                 (mem-write 16 (+ ef ef-ppu-wait-mask) 0)
                                 (mem-write 8 (+ ef ef-ppu-pending-recv) 1)
                                 (mem-write 16 (+ ef ef-pending-recv-task-events (* 2 pslot)) got)
                                 (when auto (setq events (logand events (lognot got))))
                                 (let ((q (obj-find (mem-read 32 (+ ef ef-event-queue-id)) obj-equeue)))
                                   (when (< q obj-max) (eq-send q 0 0 0 0))))))))
                       (mem-write 16 (+ ef ef-events) events)
                       0))
                   cell_ok))))))
