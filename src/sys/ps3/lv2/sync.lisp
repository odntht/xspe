;;;; sync.lisp - LV2 synchronization objects: the ID table, lwmutex, lwcond, mutex, cond, semaphore, rwlock, event flag.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every LV2 object (these, event queues and ports, timers) is a slot of
;;;; one table: a kind, a protocol, an attribute word and six generic words
;;;; A..F that each kind names with its own accessor macros. Its id is
;;;; (tag << 24) | (slot + 1), the tag telling the kind as LV2's ids do
;;;; (0x85 mutex, 0x86 cond, ...). Waiters are not queued: a blocked thread
;;;; records (kind, object slot) in the thread table, and waking picks the
;;;; first waiter in the object's protocol order (thread.lisp).
;;;;
;;;; Ownership is handed over: unlocking a mutex (or lwmutex) with waiters
;;;; makes the first waiter the owner, with the lock count it asked for, and
;;;; wakes it with its result. A condition waiter, when signalled, goes on to
;;;; wait for its mutex (SCHED-REQUEUE) and gets its lock count back with it.
;;;; Priority inheritance is not modelled (treated as priority order).

(in-package :sys.ps3.lv2)

;;; ---- the object table ---------------------------------------------------------------------

;; LV2 has 8192 objects of each kind (RPCS3's lv2/sys_sync.h, id_count
;; [RPCS3], facts only). Here the kinds share one table of as many: a
;; process that fills it gets CELL_EAGAIN, as on the console for a kind
;; that is full, and the kit says so once (OBJ-NEW).
(defconstant obj-max 8192)

(defconstant obj-free 0)
(defconstant obj-mutex 1)
(defconstant obj-cond 2)
(defconstant obj-rwlock 3)
(defconstant obj-sema 4)
(defconstant obj-lwmutex 5)
(defconstant obj-lwcond 6)
(defconstant obj-eflag 7)
(defconstant obj-equeue 8)
(defconstant obj-eport 9)
(defconstant obj-timer 10)
(defconstant obj-mem 11)                ; an mmapper memory object (mmapper.lisp)
(defconstant obj-mcont 12)              ; a memory container (mmapper.lisp)
(defconstant obj-spu-image 13)          ; a kernel SPU image (sputhr.lisp)
(defconstant obj-kinds 14)

(declaim (type (simple-array (unsigned-byte 8) (8192)) *obj-kind*)
         (type (simple-array (unsigned-byte 32) (8192)) *obj-proto* *obj-attr*)
         (type (simple-array (unsigned-byte 64) (8192)) *obj-a* *obj-b* *obj-c* *obj-d* *obj-e* *obj-f*
               *obj-name* *obj-key*))
(defparameter *obj-kind* (make-array 8192 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *obj-proto* (make-array 8192 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *obj-attr* (make-array 8192 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *obj-a* (make-array 8192 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-b* (make-array 8192 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-c* (make-array 8192 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-d* (make-array 8192 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-e* (make-array 8192 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-f* (make-array 8192 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-name* (make-array 8192 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-key* (make-array 8192 :element-type '(unsigned-byte 64) :initial-element 0))

;; A slot serves one object after another, with the same id. Whoever keeps
;; an object for later (the audio server its notify queues) keeps its
;; serial too, the count of objects made when it was: the slot holds that
;; object for as long as it has that serial.
(declaim (type (simple-array (unsigned-byte 64) (8192)) *obj-serial*) (type (unsigned-byte 64) *obj-serials*))
(defparameter *obj-serial* (make-array 8192 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-serials* 0)
;; 1 once the kit said that the table is full
(declaim (type (unsigned-byte 1) *obj-full-said*))
(defparameter *obj-full-said* 0)

(defun obj-reset ()
  (setq *obj-serials* 0 *obj-full-said* 0)
  (dotimes (i obj-max)
    (setf (aref *obj-kind* i) obj-free (aref *obj-proto* i) 0 (aref *obj-attr* i) 0
          (aref *obj-a* i) 0 (aref *obj-b* i) 0 (aref *obj-c* i) 0 (aref *obj-d* i) 0
          (aref *obj-e* i) 0 (aref *obj-f* i) 0 (aref *obj-name* i) 0 (aref *obj-key* i) 0)))

(defun obj-tag (kind)
  "the top byte of the ids of objects of KIND"
  (declare (type (unsigned-byte 8) kind))
  (cond ((= kind obj-mutex) #x85) ((= kind obj-cond) #x86) ((= kind obj-rwlock) #x88)
        ((= kind obj-sema) #x96) ((= kind obj-lwmutex) #x95) ((= kind obj-lwcond) #x97)
        ((= kind obj-eflag) #x98) ((= kind obj-equeue) #x8D) ((= kind obj-eport) #x0E)
        ((= kind obj-timer) #x11) ((= kind obj-mem) #x08) ((= kind obj-mcont) #x3F) ((= kind obj-spu-image) #x22)
        (t 0)))

(defun obj-id (slot)
  (declare (type (unsigned-byte 32) slot))
  (logior (ash (obj-tag (aref *obj-kind* slot)) 24) (+ slot 1)))

(defun obj-find (id kind)
  "the slot of the live object of KIND whose id is ID, or OBJ-MAX"
  (declare (type (unsigned-byte 64) id) (type (unsigned-byte 8) kind))
  (let ((slot (- (ldb (byte 24 0) id) 1)))
    (if (and (= (ash id -24) (obj-tag kind)) (>= slot 0) (< slot obj-max)
             (= (aref *obj-kind* slot) kind))
        slot
        obj-max)))

(defun obj-new (kind protocol)
  "a fresh object of KIND with PROTOCOL, all words 0 -> its slot, or OBJ-MAX when full (said once)"
  (declare (type (unsigned-byte 8) kind) (type (unsigned-byte 32) protocol))
  (dotimes (i obj-max)
    (when (= (aref *obj-kind* i) obj-free)
      (setf (aref *obj-kind* i) kind (aref *obj-proto* i) protocol (aref *obj-attr* i) 0
            (aref *obj-a* i) 0 (aref *obj-b* i) 0 (aref *obj-c* i) 0 (aref *obj-d* i) 0
            (aref *obj-e* i) 0 (aref *obj-f* i) 0 (aref *obj-name* i) 0 (aref *obj-key* i) 0)
      (setq *obj-serials* (+ *obj-serials* 1))
      (setf (aref *obj-serial* i) *obj-serials*)
      (return-from obj-new i)))
  (when (= *obj-full-said* 0)
    (setq *obj-full-said* 1)
    (lib:say 0 "lv2: no room for an object of id tag " (hex (obj-tag kind) 2) ": the table holds " (udec obj-max)
             " objects of all kinds and all are in use; the call answers CELL_EAGAIN (said once)"))
  obj-max)

(defun obj-delete (slot)
  (declare (type (unsigned-byte 32) slot))
  (setf (aref *obj-kind* slot) obj-free))

(defmacro obj-create (kind protocol out &body init)
  "allocate an object of KIND, run INIT with SLOT bound, store its id at
   the guest address OUT -> CELL_OK, or CELL_EAGAIN when the table is full"
  `(let ((slot (obj-new ,kind ,protocol)))
     (cond ((= slot obj-max) cell_eagain)
           (t ,@init
              (mem-write 32 ,out (obj-id slot))
              cell_ok))))

(defun sync-protocol-p (protocol)
  "a protocol a queue can wake its waiters in"
  (declare (type (unsigned-byte 32) protocol))
  (or (= protocol sys_sync_fifo) (= protocol sys_sync_priority)))

;;; ---- lwmutex (the kernel side) ----------------------------------------------------------------
;;;; The sys_lwmutex_t lives in guest memory; sysPrxForUser (prx4user.lisp)
;;;; enters the kernel only when it is contended. A blocked locker waits
;;;; for WAIT-LWMUTEX on the kernel object named by the struct's
;;;; sleep_queue. The kernel words: A = signalled (an unlock without
;;;; waiters, for the raw syscalls), C = the control struct.
;;;;
;;;; owner and waiter are the struct's first doubleword, and every change of
;;;; either is a compare-and-swap of that doubleword (lwmutex-swap): the
;;;; uncontended lock and unlock of sysPrxForUser run without the machine
;;;; lock where the build weakens it (prx4user.lisp), beside the code here
;;;; that holds it. What the swaps keep:
;;;;   * a locker takes a free lwmutex whatever its waiter count; an unlocker
;;;;     frees it only with no waiter counted ({owner, 0} -> {free, 0});
;;;;   * a waiter is counted only under the machine lock, in the hold that
;;;;     also blocks it, so an unlocker that sees it counted finds it blocked
;;;;     once it holds the lock itself;
;;;;   * recursive_count is the owner's alone.

(define-guest-struct sys-lwmutex
  (owner u32) (waiter u32) (attribute u32) (recursive-count u32) (sleep-queue u32) (pad u32))

(define-guest-struct sys-lwmutex-attribute
  (protocol u32) (recursive u32) (name u64))

(defconstant lwmutex-free #xFFFFFFFF)
(defconstant lwmutex-dead #xFFFFFFFE)
(defconstant lwmutex-reserved #xFFFFFFFD)

(defmacro lwm-signaled (s) `(aref *obj-a* ,s))
(defmacro lwm-control (s) `(aref *obj-c* ,s))

(deflv2 95 "_sys_lwmutex_create"
    ;; has-name is a flag word (sysPrxForUser passes #x80000001), not a count
    ((lwmutex-id u32) (protocol u32) (control u32) (has-name u32) (name u64))
  (cond ((not (or (sync-protocol-p protocol) (= protocol sys_sync_retry))) cell_einval)
        ((= lwmutex-id 0) cell_efault)
        (t (obj-create obj-lwmutex (if (= protocol sys_sync_fifo) sys_sync_fifo sys_sync_priority) lwmutex-id
             (setf (lwm-control slot) control (aref *obj-name* slot) name)))))

(deflv2 96 "_sys_lwmutex_destroy" ((lwmutex-id u32))
  (let ((s (obj-find lwmutex-id obj-lwmutex)))
    (cond ((= s obj-max) cell_esrch)
          ((> (sched-waiters wait-lwmutex s) 0) cell_ebusy)
          (t (obj-delete s) cell_ok))))

(defmacro lwmutex-word (owner waiter)
  "the first doubleword of a sys_lwmutex_t with OWNER and WAITER"
  `(logior (ash ,owner 32) ,waiter))
(defmacro lwmutex-word-owner (word) `(ldb (byte 32 32) ,word))
(defmacro lwmutex-word-waiter (word) `(ldb (byte 32 0) ,word))

(defun lwmutex-swap (ctl old new)
  "the first doubleword of the lwmutex at CTL is OLD: it becomes NEW -> T"
  (declare (type (unsigned-byte 32) ctl) (type (unsigned-byte 64) old new))
  (= (mem-cas 64 ctl old new) 1))

(defun lwmutex-waiter-decrement (ctl)
  (declare (type (unsigned-byte 32) ctl))
  (loop
    (let* ((word (mem-read 64 ctl)) (n (lwmutex-word-waiter word)))
      (when (or (= n 0) (lwmutex-swap ctl word (lwmutex-word (lwmutex-word-owner word) (- n 1))))
        (return)))))

(defun lwmutex-granted-word (w word)
  "the first doubleword WORD of a lwmutex once the waiter W has it: a
   sysPrxForUser locker (WARG0 1) owns it when it wakes, one waiter fewer
   counted; a raw _sys_lwmutex_lock caller takes it itself"
  (declare (type (unsigned-byte 32) w) (type (unsigned-byte 64) word))
  (let ((n (lwmutex-word-waiter word)))
    (if (= (aref *thr-warg0* w) 1)
        (lwmutex-word (ppu-thread-id w) (if (> n 0) (- n 1) 0))
        (lwmutex-word lwmutex-reserved n))))

(defun lwmutex-granted (w ctl)
  "the waiter W, which has the lwmutex at CTL now, wakes"
  (declare (type (unsigned-byte 32) w ctl))
  (when (= (aref *thr-warg0* w) 1)
    (guest-set sys-lwmutex recursive-count ctl (ldb (byte 32 0) (aref *thr-warg1* w))))
  (sched-wake w (ldb (byte 32 0) (aref *thr-warg2* w))))

(defun lwmutex-grant (w ctl)
  "the waiter W gets the lwmutex at CTL from its owner and wakes"
  (declare (type (unsigned-byte 32) w ctl))
  (loop
    (let ((word (mem-read 64 ctl)))
      (when (lwmutex-swap ctl word (lwmutex-granted-word w word)) (return))))
  (lwmutex-granted w ctl))

(defun lwmutex-pass (ctl)
  "The owner of the lwmutex at CTL unlocks it for the last time, with the
   machine lock: the first waiter gets it, or it is free."
  (declare (type (unsigned-byte 32) ctl))
  (let* ((s (obj-find (guest-ref sys-lwmutex sleep-queue ctl) obj-lwmutex))
         (w (if (= s obj-max) ppu-thread-max (sched-waiter wait-lwmutex s (aref *obj-proto* s)))))
    (if (< w ppu-thread-max)
        (lwmutex-grant w ctl)
        (loop
          (let ((word (mem-read 64 ctl)))
            (when (lwmutex-swap ctl word (lwmutex-word lwmutex-free (lwmutex-word-waiter word)))
              (return)))))))

(defun lwmutex-sleep (slot ctl timeout count result)
  "thread SLOT (a sysPrxForUser locker) found the lwmutex at CTL held, and
   has the machine lock now: it waits, to own it COUNT times and return
   RESULT, or owns it at once when the owner let it go meanwhile -> what the
   call returns for now: RESULT when it owns it, CELL_ESRCH when the kernel
   object is gone, CELL_EINVAL when the lwmutex was destroyed"
  (declare (type (unsigned-byte 32) slot ctl count result) (type (unsigned-byte 64) timeout))
  (let ((s (obj-find (guest-ref sys-lwmutex sleep-queue ctl) obj-lwmutex)))
    (if (= s obj-max)
        cell_esrch
        (loop
          (let* ((word (mem-read 64 ctl)) (owner (lwmutex-word-owner word)) (n (lwmutex-word-waiter word)))
            (cond ((= owner lwmutex-dead) (return cell_einval))
                  ((= owner lwmutex-free)
                   (when (lwmutex-swap ctl word (lwmutex-word (ppu-thread-id slot) n))
                     (guest-set sys-lwmutex recursive-count ctl count)
                     (return result)))
                  ((lwmutex-swap ctl word (lwmutex-word owner (wrap 32 (+ n 1))))
                   (sched-block slot wait-lwmutex s timeout)
                   (setf (aref *thr-warg0* slot) 1 (aref *thr-warg1* slot) count (aref *thr-warg2* slot) result)
                   (return cell_ok))))))))

(defun lwmutex-timeout (w)
  (declare (type (unsigned-byte 32) w))
  (when (= (aref *thr-warg0* w) 1)
    (lwmutex-waiter-decrement (ldb (byte 32 0) (lwm-control (aref *thr-wobj* w)))))
  (sched-wake w cell_etimedout))

(deflv2 97 "_sys_lwmutex_lock" ((lwmutex-id u32) (timeout u64))
  (let ((s (obj-find lwmutex-id obj-lwmutex)))
    (cond ((= s obj-max) cell_esrch)
          ((= (lwm-signaled s) 1) (setf (lwm-signaled s) 0) cell_ok)
          (t (sched-block *thr-current* wait-lwmutex s timeout)
             (setf (aref *thr-warg2* *thr-current*) cell_ok)
             cell_ok))))

(defun lwmutex-unlock-kernel (s)
  "the kernel lwmutex S is let go: its first waiter gets it, or the next
   _sys_lwmutex_lock takes it at once"
  (declare (type (unsigned-byte 32) s))
  (let ((w (sched-waiter wait-lwmutex s (aref *obj-proto* s))))
    (if (< w ppu-thread-max)
        (lwmutex-grant w (ldb (byte 32 0) (lwm-control s)))
        (setf (lwm-signaled s) 1))))

(deflv2 98 "_sys_lwmutex_unlock" ((lwmutex-id u32))
  (let ((s (obj-find lwmutex-id obj-lwmutex)))
    (if (= s obj-max)
        cell_esrch
        (progn (lwmutex-unlock-kernel s) cell_ok))))

(deflv2 99 "_sys_lwmutex_trylock" ((lwmutex-id u32))
  (let ((s (obj-find lwmutex-id obj-lwmutex)))
    (cond ((= s obj-max) cell_esrch)
          ((= (lwm-signaled s) 1) (setf (lwm-signaled s) 0) cell_ok)
          (t cell_ebusy))))

(deflv2-todo (117 "_sys_lwmutex_unlock2"))

;;; ---- lwcond -------------------------------------------------------------------------------------
;;;; sys_lwcond_t {lwmutex, lwcond_queue} in guest memory; the kernel words:
;;;; A = the lwmutex's guest address, C = the control struct. A waiter
;;;; waits for WAIT-LWCOND: with WARG0 1 and WARG1 the recursive count to
;;;; restore when it came from sysPrxForUser's sys_lwcond_wait (prx4user.lisp),
;;;; with WARG0 0 when it called _sys_lwcond_queue_wait itself.
;;;;
;;;; The raw syscalls are the firmware liblv2's side of an lwcond (an mle
;;;; build runs it), whose user code keeps the lwmutex's owner and waiter
;;;; words ([RPCS3] lv2/sys_lwcond.cpp and Modules/sys_lwcond_.cpp, facts
;;;; only). A waiter sets the owner to lwmutex-reserved, then
;;;; _sys_lwcond_queue_wait lets the kernel lwmutex go and sleeps. A
;;;; signaller tells how it stands with the lwmutex by a mode: 1, it holds it
;;;; and counted the waiter in, so the waiter goes on to wait for the lwmutex
;;;; and its unlock hands it over (CELL_OK); 2, it does not hold it, so the
;;;; waiter wakes with CELL_EBUSY and locks it again itself; 3, it took the
;;;; lwmutex only to signal, so the waiter joins the lwmutex's waiters and the
;;;; first of them gets it at once. A waiter whose deadline passes on the
;;;; lwcond wakes with CELL_ETIMEDOUT and locks it itself; one already handed
;;;; to the lwmutex waits for it with no deadline, as a sysPrxForUser waiter
;;;; does (SCHED-REQUEUE). One lwmutex and its lwconds are driven by one of
;;;; the two sides, sysPrxForUser's or liblv2's, never both.

(define-guest-struct sys-lwcond (lwmutex u32) (lwcond-queue u32))

(defmacro lwc-lwmutex (s) `(aref *obj-a* ,s))
(defmacro lwc-control (s) `(aref *obj-c* ,s))

(deflv2 111 "_sys_lwcond_create" ((lwcond-id u32) (lwmutex-id u32) (control u32) (name u64))
  (let ((m (obj-find lwmutex-id obj-lwmutex)))
    (cond ((= lwcond-id 0) cell_efault)
          ((= m obj-max) cell_esrch)
          (t (obj-create obj-lwcond (aref *obj-proto* m) lwcond-id
               (setf (lwc-lwmutex slot) (lwm-control m) (lwc-control slot) control
                     (aref *obj-name* slot) name))))))

(deflv2 112 "_sys_lwcond_destroy" ((lwcond-id u32))
  (let ((s (obj-find lwcond-id obj-lwcond)))
    (cond ((= s obj-max) cell_esrch)
          ((> (sched-waiters wait-lwcond s) 0) cell_ebusy)
          (t (obj-delete s) cell_ok))))

(deflv2 113 "_sys_lwcond_queue_wait" ((lwcond-id u32) (lwmutex-id u32) (timeout u64))
  (let ((s (obj-find lwcond-id obj-lwcond)) (m (obj-find lwmutex-id obj-lwmutex)))
    (if (or (= s obj-max) (= m obj-max))
        cell_esrch
        (progn
          (sched-block *thr-current* wait-lwcond s timeout)
          (setf (aref *thr-warg2* *thr-current*) cell_ok)
          (lwmutex-unlock-kernel m)
          cell_ok))))

(defun lwcond-signal-raw (w m mode)
  "the lwcond waiter W is signalled in MODE (_sys_lwcond_signal's) with the
   kernel lwmutex M"
  (declare (type (unsigned-byte 32) w m mode))
  (if (= mode 2)
      (sched-wake w cell_ebusy)
      (progn
        (sched-requeue w wait-lwmutex m)
        (when (= mode 3) (lwmutex-unlock-kernel m)))))

(defun lwcond-waiter-p (w s)
  "thread slot W waits on the lwcond S"
  (declare (type (unsigned-byte 32) w s))
  (and (< w ppu-thread-max) (= (aref *thr-state* w) thread-waiting)
       (= (aref *thr-wait* w) wait-lwcond) (= (aref *thr-wobj* w) s)))

;; THREAD-ID's low word all ones: the first waiter in the lwcond's order
(deflv2 115 "_sys_lwcond_signal" ((lwcond-id u32) (lwmutex-id u32) (thread-id u64) (mode u32))
  (let* ((s (obj-find lwcond-id obj-lwcond))
         (any (= (ldb (byte 32 0) thread-id) #xFFFFFFFF))
         (target (if any ppu-thread-max (ppu-thread-slot (ldb (byte 32 0) thread-id))))
         (m (if (= mode 2) obj-max (obj-find lwmutex-id obj-lwmutex))))
    (declare (type (unsigned-byte 32) s target m))
    (cond ((not (<= 1 mode 3))
           ;; the console's answer is not known (RPCS3 stops there)
           (lib:say 0 "lv2: _sys_lwcond_signal of mode " (udec mode) ", none of 1, 2 and 3: CELL_EINVAL")
           cell_einval)
          ((or (= s obj-max) (and (not any) (= target ppu-thread-max)) (and (/= mode 2) (= m obj-max)))
           cell_esrch)
          (t (let ((w (cond (any (sched-waiter wait-lwcond s (aref *obj-proto* s)))
                            ((lwcond-waiter-p target s) target)
                            (t ppu-thread-max))))
               (declare (type (unsigned-byte 32) w))
               (cond ((< w ppu-thread-max) (lwcond-signal-raw w m mode) cell_ok)
                     ((not any) cell_eperm)
                     ((= mode 3) cell_enoent)
                     ((= mode 2) cell_ok)
                     (t cell_eperm)))))))

;; mode 1 answers how many waiters went on to wait for the lwmutex, which the
;; caller counts in as its waiters
(deflv2 116 "_sys_lwcond_signal_all" ((lwcond-id u32) (lwmutex-id u32) (mode u32))
  (let ((s (obj-find lwcond-id obj-lwcond)) (m (if (= mode 2) obj-max (obj-find lwmutex-id obj-lwmutex))))
    (declare (type (unsigned-byte 32) s m))
    (cond ((not (<= 1 mode 2))
           (lib:say 0 "lv2: _sys_lwcond_signal_all of mode " (udec mode) ", none of 1 and 2: CELL_EINVAL")
           cell_einval)
          ((or (= s obj-max) (and (= mode 1) (= m obj-max))) cell_esrch)
          (t (let ((n 0))
               (declare (type (unsigned-byte 32) n))
               (loop
                 (let ((w (sched-waiter wait-lwcond s (aref *obj-proto* s))))
                   (declare (type (unsigned-byte 32) w))
                   (when (>= w ppu-thread-max) (return))
                   (lwcond-signal-raw w m mode)
                   (setq n (+ n 1))))
               (if (= mode 1) n cell_ok))))))

(defun lwcond-requeue (w)
  "the lwcond waiter W was signalled (or timed out): it takes its lwmutex
   back, now or when the owner unlocks it"
  (declare (type (unsigned-byte 32) w))
  (let* ((ctl (ldb (byte 32 0) (lwc-lwmutex (aref *thr-wobj* w))))
         (m (obj-find (guest-ref sys-lwmutex sleep-queue ctl) obj-lwmutex)))
    (loop
      (let* ((word (mem-read 64 ctl)) (owner (lwmutex-word-owner word)) (n (lwmutex-word-waiter word)))
        (cond ((= owner lwmutex-free)
               ;; free, and a locker without the machine lock may take it first: the swap says
               (setf (aref *thr-warg0* w) 1)
               (when (lwmutex-swap ctl word (lwmutex-granted-word w word))
                 (lwmutex-granted w ctl)
                 (return)))
              ((= m obj-max) (sched-wake w cell_esrch) (return))
              ((lwmutex-swap ctl word (lwmutex-word owner (wrap 32 (+ n 1))))
               (sched-requeue w wait-lwmutex m)
               (return)))))))

(defun lwcond-timeout (w)
  (declare (type (unsigned-byte 32) w))
  (if (= (aref *thr-warg0* w) 1)
      (progn (setf (aref *thr-warg2* w) cell_etimedout) (lwcond-requeue w))
      (sched-wake w cell_etimedout)))

;;; ---- mutex ----------------------------------------------------------------------------------------
;;;; A = the owner's thread id (0 free), B = its lock count, C = the conds on it.

(define-guest-struct sys-mutex-attribute
  (protocol u32) (recursive u32) (pshared u32) (adaptive u32) (ipc-key u64) (flags u32) (pad u32)
  (name u64))

(defmacro mutex-owner (s) `(aref *obj-a* ,s))
(defmacro mutex-count (s) `(aref *obj-b* ,s))
(defmacro mutex-conds (s) `(aref *obj-c* ,s))

(deflv2 "sys_mutex_create" ; mutex-id attr
  (if (or (= mutex-id 0) (= attr 0))
      cell_efault
      (let ((protocol (guest-ref sys-mutex-attribute protocol attr))
            (recursive (guest-ref sys-mutex-attribute recursive attr)))
        (cond ((not (or (sync-protocol-p protocol) (= protocol sys_sync_priority_inherit))) cell_einval)
              ((not (or (= recursive sys_sync_recursive) (= recursive sys_sync_not_recursive))) cell_einval)
              (t (obj-create obj-mutex (if (= protocol sys_sync_fifo) sys_sync_fifo sys_sync_priority) mutex-id
                   (setf (aref *obj-attr* slot) recursive
                         (aref *obj-name* slot) (guest-ref sys-mutex-attribute name attr))))))))

(deflv2 "sys_mutex_destroy" ; mutex-id
  (let ((s (obj-find mutex-id obj-mutex)))
    (cond ((= s obj-max) cell_esrch)
          ((/= (mutex-owner s) 0) cell_ebusy)
          ((> (mutex-conds s) 0) cell_eperm)
          ((> (sched-waiters wait-mutex s) 0) cell_ebusy)
          (t (obj-delete s) cell_ok))))

(defun mutex-take (s tid)
  "the thread TID tries to lock mutex S -> CELL_OK, CELL_EBUSY (held by
   another), or an error"
  (declare (type (unsigned-byte 32) s tid))
  (cond ((= (mutex-owner s) 0) (setf (mutex-owner s) tid (mutex-count s) 1) cell_ok)
        ((/= (mutex-owner s) tid) cell_ebusy)
        ((/= (aref *obj-attr* s) sys_sync_recursive) cell_edeadlk)
        ((= (mutex-count s) #xFFFFFFFF) cell_ekresource)
        (t (setf (mutex-count s) (+ (mutex-count s) 1)) cell_ok)))

(defun mutex-release (s)
  "mutex S is unlocked for the last time: the first waiter gets it"
  (declare (type (unsigned-byte 32) s))
  (let ((w (sched-waiter wait-mutex s (aref *obj-proto* s))))
    (cond ((< w ppu-thread-max)
           (setf (mutex-owner s) (ppu-thread-id w) (mutex-count s) (aref *thr-warg1* w))
           (sched-wake w (ldb (byte 32 0) (aref *thr-warg2* w))))
          (t (setf (mutex-owner s) 0 (mutex-count s) 0)))))

(deflv2 "sys_mutex_lock" ; mutex-id timeout
  (let ((s (obj-find mutex-id obj-mutex)))
    (if (= s obj-max)
        cell_esrch
        (let ((r (mutex-take s (ppu-thread-current-id))))
          (cond ((/= r cell_ebusy) r)
                (t (sched-block *thr-current* wait-mutex s timeout)
                   (setf (aref *thr-warg1* *thr-current*) 1 (aref *thr-warg2* *thr-current*) cell_ok)
                   cell_ok))))))

(deflv2 103 "sys_mutex_trylock" ((mutex-id u32))
  (let ((s (obj-find mutex-id obj-mutex)))
    (if (= s obj-max) cell_esrch (mutex-take s (ppu-thread-current-id)))))

(deflv2 "sys_mutex_unlock" ; mutex-id
  (let ((s (obj-find mutex-id obj-mutex)))
    (cond ((= s obj-max) cell_esrch)
          ((/= (mutex-owner s) (ppu-thread-current-id)) cell_eperm)
          ((> (mutex-count s) 1) (setf (mutex-count s) (- (mutex-count s) 1)) cell_ok)
          (t (mutex-release s) cell_ok))))

;;; ---- cond -----------------------------------------------------------------------------------------
;;;; A = the mutex slot. A waiter waits for WAIT-COND with WARG1 = the lock
;;;; count to restore, WARG2 = its result once it has the mutex back.

(define-guest-struct sys-cond-attribute (pshared u32) (flags u32) (ipc-key u64) (name u64))

(defmacro cond-mutex (s) `(aref *obj-a* ,s))

(deflv2 "sys_cond_create" ; cond-id mutex-id attr
  (let ((m (obj-find mutex-id obj-mutex)))
    (cond ((or (= cond-id 0) (= attr 0)) cell_efault)
          ((= m obj-max) cell_esrch)
          (t (let ((r (obj-create obj-cond (aref *obj-proto* m) cond-id
                        (setf (cond-mutex slot) m
                              (aref *obj-name* slot) (guest-ref sys-cond-attribute name attr)))))
               (when (= r cell_ok) (setf (mutex-conds m) (+ (mutex-conds m) 1)))
               r)))))

(deflv2 "sys_cond_destroy" ; cond-id
  (let ((s (obj-find cond-id obj-cond)))
    (cond ((= s obj-max) cell_esrch)
          ((> (sched-waiters wait-cond s) 0) cell_ebusy)
          (t (let ((m (cond-mutex s)))
               (when (> (mutex-conds m) 0) (setf (mutex-conds m) (- (mutex-conds m) 1))))
             (obj-delete s)
             cell_ok))))

(deflv2 "sys_cond_wait" ; cond-id timeout
  (let ((s (obj-find cond-id obj-cond)))
    (if (= s obj-max)
        cell_esrch
        (let ((m (ldb (byte 32 0) (cond-mutex s))))
          (cond ((/= (mutex-owner m) (ppu-thread-current-id)) cell_eperm)
                (t (let ((count (mutex-count m)))
                     (mutex-release m)
                     (sched-block *thr-current* wait-cond s timeout)
                     (setf (aref *thr-warg1* *thr-current*) count (aref *thr-warg2* *thr-current*) cell_ok)
                     cell_ok)))))))

(defun cond-requeue (w)
  "the cond waiter W was signalled (or timed out): it takes the mutex back"
  (declare (type (unsigned-byte 32) w))
  (let ((m (ldb (byte 32 0) (cond-mutex (aref *thr-wobj* w)))))
    (cond ((= (mutex-owner m) 0)
           (setf (mutex-owner m) (ppu-thread-id w) (mutex-count m) (aref *thr-warg1* w))
           (sched-wake w (ldb (byte 32 0) (aref *thr-warg2* w))))
          (t (sched-requeue w wait-mutex m)))))

(defun cond-timeout (w)
  (declare (type (unsigned-byte 32) w))
  (setf (aref *thr-warg2* w) cell_etimedout)
  (cond-requeue w))

(deflv2 "sys_cond_signal" ; cond-id
  (let ((s (obj-find cond-id obj-cond)))
    (if (= s obj-max)
        cell_esrch
        (let ((w (sched-waiter wait-cond s (aref *obj-proto* s))))
          (when (< w ppu-thread-max) (cond-requeue w))
          cell_ok))))

(deflv2 109 "sys_cond_signal_all" ((cond-id u32))
  (let ((s (obj-find cond-id obj-cond)))
    (if (= s obj-max)
        cell_esrch
        (loop
          (let ((w (sched-waiter wait-cond s (aref *obj-proto* s))))
            (when (>= w ppu-thread-max) (return cell_ok))
            (cond-requeue w))))))

(deflv2 110 "sys_cond_signal_to" ((cond-id u32) (thread-id u32))
  (let ((s (obj-find cond-id obj-cond)) (w (ppu-thread-slot thread-id)))
    (cond ((or (= s obj-max) (= w ppu-thread-max)) cell_esrch)
          ((not (and (= (aref *thr-state* w) thread-waiting) (= (aref *thr-wait* w) wait-cond)
                     (= (aref *thr-wobj* w) s)))
           cell_eperm)
          (t (cond-requeue w) cell_ok))))

;;; ---- semaphore ---------------------------------------------------------------------------------------
;;;; A = the value, B = the maximum.

(define-guest-struct sys-semaphore-attribute
  (protocol u32) (pshared u32) (ipc-key u64) (flags u32) (pad u32) (name u64))

(defmacro sema-value (s) `(aref *obj-a* ,s))
(defmacro sema-max (s) `(aref *obj-b* ,s))

(deflv2 90 "sys_semaphore_create" ((sem-id u32) (attr u32) (initial s32) (max s32))
  (cond ((or (= sem-id 0) (= attr 0)) cell_efault)
        ((or (<= max 0) (< initial 0) (> initial max)) cell_einval)
        ((not (sync-protocol-p (guest-ref sys-semaphore-attribute protocol attr))) cell_einval)
        (t (obj-create obj-sema (guest-ref sys-semaphore-attribute protocol attr) sem-id
             (setf (sema-value slot) initial (sema-max slot) max
                   (aref *obj-name* slot) (guest-ref sys-semaphore-attribute name attr))))))

(deflv2 91 "sys_semaphore_destroy" ((sem-id u32))
  (let ((s (obj-find sem-id obj-sema)))
    (cond ((= s obj-max) cell_esrch)
          ((> (sched-waiters wait-sema s) 0) cell_ebusy)
          (t (obj-delete s) cell_ok))))

(deflv2 92 "sys_semaphore_wait" ((sem-id u32) (timeout u64))
  (let ((s (obj-find sem-id obj-sema)))
    (cond ((= s obj-max) cell_esrch)
          ((> (sema-value s) 0) (setf (sema-value s) (- (sema-value s) 1)) cell_ok)
          (t (sched-block *thr-current* wait-sema s timeout) cell_ok))))

(deflv2 93 "sys_semaphore_trywait" ((sem-id u32))
  (let ((s (obj-find sem-id obj-sema)))
    (cond ((= s obj-max) cell_esrch)
          ((> (sema-value s) 0) (setf (sema-value s) (- (sema-value s) 1)) cell_ok)
          (t cell_ebusy))))

(deflv2 94 "sys_semaphore_post" ((sem-id u32) (count s32))
  (let ((s (obj-find sem-id obj-sema)))
    (cond ((= s obj-max) cell_esrch)
          ((<= count 0) cell_einval)
          ;; waiters take their units at once, so they make room
          ((> (+ (sema-value s) count) (+ (sema-max s) (sched-waiters wait-sema s))) cell_ebusy)
          (t (let ((left count))
               (declare (type (signed-byte 32) left))
               (loop while (> left 0) do
                 (let ((w (sched-waiter wait-sema s (aref *obj-proto* s))))
                   (when (>= w ppu-thread-max) (return))
                   (sched-wake w cell_ok)
                   (setq left (- left 1))))
               (setf (sema-value s) (+ (sema-value s) left))
               cell_ok)))))

(deflv2 114 "sys_semaphore_get_value" ((sem-id u32) (count u32))
  (let ((s (obj-find sem-id obj-sema)))
    (cond ((= s obj-max) cell_esrch)
          ((= count 0) cell_efault)
          (t (mem-write 32 count (sema-value s)) cell_ok))))

;;; ---- rwlock ------------------------------------------------------------------------------------------
;;;; A = the writer's thread id (0 none), B = the readers. Waiting writers
;;;; keep new readers out; a write unlock prefers a writer, else every reader.

(define-guest-struct sys-rwlock-attribute
  (protocol u32) (pshared u32) (ipc-key u64) (flags u32) (pad u32) (name u64))

(defmacro rw-writer (s) `(aref *obj-a* ,s))
(defmacro rw-readers (s) `(aref *obj-b* ,s))

(deflv2 120 "sys_rwlock_create" ((rwlock-id u32) (attr u32))
  (cond ((or (= rwlock-id 0) (= attr 0)) cell_efault)
        ((not (sync-protocol-p (guest-ref sys-rwlock-attribute protocol attr))) cell_einval)
        (t (obj-create obj-rwlock (guest-ref sys-rwlock-attribute protocol attr) rwlock-id
             (setf (aref *obj-name* slot) (guest-ref sys-rwlock-attribute name attr))))))

(deflv2 121 "sys_rwlock_destroy" ((rwlock-id u32))
  (let ((s (obj-find rwlock-id obj-rwlock)))
    (cond ((= s obj-max) cell_esrch)
          ((or (/= (rw-writer s) 0) (> (rw-readers s) 0)
               (> (+ (sched-waiters wait-rlock s) (sched-waiters wait-wlock s)) 0))
           cell_ebusy)
          (t (obj-delete s) cell_ok))))

(defun rwlock-read-ok (s)
  (declare (type (unsigned-byte 32) s))
  (and (= (rw-writer s) 0) (= (sched-waiters wait-wlock s) 0)))

(deflv2 122 "sys_rwlock_rlock" ((rwlock-id u32) (timeout u64))
  (let ((s (obj-find rwlock-id obj-rwlock)))
    (cond ((= s obj-max) cell_esrch)
          ((= (rw-writer s) (ppu-thread-current-id)) cell_edeadlk)
          ((rwlock-read-ok s) (setf (rw-readers s) (+ (rw-readers s) 1)) cell_ok)
          (t (sched-block *thr-current* wait-rlock s timeout) cell_ok))))

(deflv2 123 "sys_rwlock_tryrlock" ((rwlock-id u32))
  (let ((s (obj-find rwlock-id obj-rwlock)))
    (cond ((= s obj-max) cell_esrch)
          ((rwlock-read-ok s) (setf (rw-readers s) (+ (rw-readers s) 1)) cell_ok)
          (t cell_ebusy))))

(defun rwlock-grant-writer (s)
  "the first waiting writer gets rwlock S -> T, or NIL when none waits"
  (declare (type (unsigned-byte 32) s))
  (let ((w (sched-waiter wait-wlock s (aref *obj-proto* s))))
    (when (< w ppu-thread-max)
      (setf (rw-writer s) (ppu-thread-id w))
      (sched-wake w cell_ok)
      t)))

(deflv2 124 "sys_rwlock_runlock" ((rwlock-id u32))
  (let ((s (obj-find rwlock-id obj-rwlock)))
    (cond ((= s obj-max) cell_esrch)
          ((= (rw-readers s) 0) cell_eperm)
          (t (setf (rw-readers s) (- (rw-readers s) 1))
             (when (= (rw-readers s) 0) (rwlock-grant-writer s))
             cell_ok))))

(deflv2 125 "sys_rwlock_wlock" ((rwlock-id u32) (timeout u64))
  (let ((s (obj-find rwlock-id obj-rwlock)) (tid (ppu-thread-current-id)))
    (cond ((= s obj-max) cell_esrch)
          ((= (rw-writer s) tid) cell_edeadlk)
          ((and (= (rw-writer s) 0) (= (rw-readers s) 0)) (setf (rw-writer s) tid) cell_ok)
          (t (sched-block *thr-current* wait-wlock s timeout) cell_ok))))

(deflv2 126 "sys_rwlock_trywlock" ((rwlock-id u32))
  (let ((s (obj-find rwlock-id obj-rwlock)) (tid (ppu-thread-current-id)))
    (cond ((= s obj-max) cell_esrch)
          ((= (rw-writer s) tid) cell_edeadlk)
          ((and (= (rw-writer s) 0) (= (rw-readers s) 0)) (setf (rw-writer s) tid) cell_ok)
          (t cell_ebusy))))

(deflv2 127 "sys_rwlock_wunlock" ((rwlock-id u32))
  (let ((s (obj-find rwlock-id obj-rwlock)))
    (cond ((= s obj-max) cell_esrch)
          ((/= (rw-writer s) (ppu-thread-current-id)) cell_eperm)
          (t (setf (rw-writer s) 0)
             (unless (rwlock-grant-writer s)
               (loop
                 (let ((w (sched-waiter wait-rlock s (aref *obj-proto* s))))
                   (when (>= w ppu-thread-max) (return))
                   (setf (rw-readers s) (+ (rw-readers s) 1))
                   (sched-wake w cell_ok))))
             cell_ok))))

(deflv2-todo (148 "_sys_rwlock_trywlock"))

;;; ---- event flag ----------------------------------------------------------------------------------------
;;;; A = the bit pattern; the attribute word is the waiter type. A waiter
;;;; waits for WAIT-EFLAG with WARG0 = its bits, WARG1 = its mode, WARG2 =
;;;; where to store the pattern it saw.

(define-guest-struct sys-event-flag-attribute
  (protocol u32) (pshared u32) (ipc-key u64) (flags u32) (type u32) (name u64))

(defconstant sys_sync_waiter_single #x10000)
(defconstant sys_sync_waiter_multiple #x20000)
(defconstant sys_event_flag_wait_and #x01)
(defconstant sys_event_flag_wait_or #x02)
(defconstant sys_event_flag_wait_clear #x10)
(defconstant sys_event_flag_wait_clear_all #x20)

(defmacro eflag-pattern (s) `(aref *obj-a* ,s))

(defun eflag-mode-p (mode)
  (declare (type (unsigned-byte 32) mode))
  (let ((test (logand mode #xF)) (clear (logand mode #xFFFFFFF0)))
    (and (or (= test sys_event_flag_wait_and) (= test sys_event_flag_wait_or))
         (or (= clear 0) (= clear sys_event_flag_wait_clear) (= clear sys_event_flag_wait_clear_all)))))

(defun eflag-match (pattern bits mode)
  (declare (type (unsigned-byte 64) pattern bits) (type (unsigned-byte 32) mode))
  (if (= (logand mode #xF) sys_event_flag_wait_and)
      (= (logand pattern bits) bits)
      (/= (logand pattern bits) 0)))

(defun eflag-after (pattern bits mode)
  "the pattern once a waiter with BITS and MODE has been satisfied"
  (declare (type (unsigned-byte 64) pattern bits) (type (unsigned-byte 32) mode))
  (let ((clear (logand mode #xFFFFFFF0)))
    (cond ((= clear sys_event_flag_wait_clear) (logxor pattern (logand pattern bits)))
          ((= clear sys_event_flag_wait_clear_all) 0)
          (t pattern))))

(deflv2 82 "sys_event_flag_create" ((id u32) (attr u32) (init u64))
  (if (or (= id 0) (= attr 0))
      cell_efault
      (let ((type (guest-ref sys-event-flag-attribute type attr)))
        (cond ((not (sync-protocol-p (guest-ref sys-event-flag-attribute protocol attr))) cell_einval)
              ((not (or (= type sys_sync_waiter_single) (= type sys_sync_waiter_multiple))) cell_einval)
              (t (obj-create obj-eflag (guest-ref sys-event-flag-attribute protocol attr) id
                   (setf (eflag-pattern slot) init (aref *obj-attr* slot) type
                         (aref *obj-name* slot) (guest-ref sys-event-flag-attribute name attr))))))))

(deflv2 83 "sys_event_flag_destroy" ((id u32))
  (let ((s (obj-find id obj-eflag)))
    (cond ((= s obj-max) cell_esrch)
          ((> (sched-waiters wait-eflag s) 0) cell_ebusy)
          (t (obj-delete s) cell_ok))))

(deflv2 85 "sys_event_flag_wait" ((id u32) (bitptn u64) (mode u32) (result u32) (timeout u64))
  (let ((s (obj-find id obj-eflag)))
    (cond ((not (eflag-mode-p mode)) cell_einval)
          ((= s obj-max) cell_esrch)
          ((eflag-match (eflag-pattern s) bitptn mode)
           (when (/= result 0) (mem-write 64 result (eflag-pattern s)))
           (setf (eflag-pattern s) (eflag-after (eflag-pattern s) bitptn mode))
           cell_ok)
          ((and (= (aref *obj-attr* s) sys_sync_waiter_single) (> (sched-waiters wait-eflag s) 0))
           cell_eperm)
          (t (sched-block *thr-current* wait-eflag s timeout)
             (setf (aref *thr-warg0* *thr-current*) bitptn (aref *thr-warg1* *thr-current*) mode
                   (aref *thr-warg2* *thr-current*) result)
             cell_ok))))

(deflv2 86 "sys_event_flag_trywait" ((id u32) (bitptn u64) (mode u32) (result u32))
  (let ((s (obj-find id obj-eflag)))
    (cond ((not (eflag-mode-p mode)) cell_einval)
          ((= s obj-max) cell_esrch)
          ((eflag-match (eflag-pattern s) bitptn mode)
           (when (/= result 0) (mem-write 64 result (eflag-pattern s)))
           (setf (eflag-pattern s) (eflag-after (eflag-pattern s) bitptn mode))
           cell_ok)
          (t cell_ebusy))))

(defun eflag-timeout (w)
  (declare (type (unsigned-byte 32) w))
  (let ((result (aref *thr-warg2* w)))
    (when (/= result 0) (mem-write 64 result (eflag-pattern (aref *thr-wobj* w))))
    (sched-wake w cell_etimedout)))

(deflv2 87 "sys_event_flag_set" ((id u32) (bitptn u64))
  (let ((s (obj-find id obj-eflag)))
    (if (= s obj-max)
        cell_esrch
        (progn
          (setf (eflag-pattern s) (logior (eflag-pattern s) bitptn))
          ;; every waiter in protocol order, each seeing what the earlier ones cleared
          (sched-clear-marks)
          (loop
            (let ((w (sched-waiter wait-eflag s (aref *obj-proto* s))))
              (when (>= w ppu-thread-max) (return))
              (setf (aref *thr-mark* w) 1)
              (let ((bits (aref *thr-warg0* w)) (mode (ldb (byte 32 0) (aref *thr-warg1* w))))
                (when (eflag-match (eflag-pattern s) bits mode)
                  (when (/= (aref *thr-warg2* w) 0) (mem-write 64 (aref *thr-warg2* w) (eflag-pattern s)))
                  (setf (eflag-pattern s) (eflag-after (eflag-pattern s) bits mode))
                  (sched-wake w cell_ok)))))
          (sched-clear-marks)
          cell_ok))))

(deflv2 118 "sys_event_flag_clear" ((id u32) (bitptn u64))
  (let ((s (obj-find id obj-eflag)))
    (cond ((= s obj-max) cell_esrch)
          (t (setf (eflag-pattern s) (logand (eflag-pattern s) bitptn)) cell_ok))))

(deflv2 132 "sys_event_flag_cancel" ((id u32) (num u32))
  (let ((s (obj-find id obj-eflag)) (n 0))
    (declare (type (unsigned-byte 32) n))
    (cond ((= s obj-max) cell_esrch)
          (t (loop
               (let ((w (sched-waiter wait-eflag s (aref *obj-proto* s))))
                 (when (>= w ppu-thread-max) (return))
                 (when (/= (aref *thr-warg2* w) 0) (mem-write 64 (aref *thr-warg2* w) (eflag-pattern s)))
                 (sched-wake w cell_ecanceled)
                 (setq n (+ n 1))))
             (when (/= num 0) (mem-write 32 num n))
             cell_ok))))

(deflv2 139 "sys_event_flag_get" ((id u32) (flags u32))
  (let ((s (obj-find id obj-eflag)))
    (cond ((= s obj-max) cell_esrch)
          ((= flags 0) cell_efault)
          (t (mem-write 64 flags (eflag-pattern s)) cell_ok))))
