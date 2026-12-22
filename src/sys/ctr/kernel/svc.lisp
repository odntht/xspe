;;;; svc.lisp - the SVCs: memory, threads, synchronization, handles, time, information, the IPC's door.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; (ctr-svc cpu n), the machine's hook (cpu.lisp): SVC N of the current
;;;; thread, its arguments and results in its registers as libctru's svc.s
;;;; passes them [SCARLETNX src/3ds/kernel/kernel.c] [3DBREW "SVC"]
;;;; (unverified against the console): R0 the result, R1 onwards the outputs.
;;;; The scheduler runs after each one (thread.lisp). An SVC the kit does not
;;;; have answers +R-NOT-IMPLEMENTED+, said once.

(in-package :sys.ctr.hle)

(declaim (type u32 *svc-unknown*))
(defparameter *svc-unknown* 0)

(defmacro r (n) `(aref (arm-r *cpu*) ,n))
(defun u64-of (lo hi) (declare (type u32 lo hi)) (logior lo (ash hi 32)))

;;; ---- memory -------------------------------------------------------------------------------------

(defconstant +mem-free+ 1)
(defconstant +mem-commit+ 3)
(defconstant +mem-map+ 4)
(defconstant +mem-unmap+ 5)
(defconstant +mem-protect+ 6)

(defun page-aligned-p (x) (declare (type u32 x)) (= (logand x #xFFF) 0))

(defun range-held-p (va size)
  "T when a page of [VA, VA + SIZE) is not plain memory that FREE may take: part of a MAP pair, or a memory
   block's mapping [SCARLETNX kernel.c, held]"
  (declare (type u32 va size))
  (let ((r nil))
    (dotimes (k (ash (+ size #xFFF) -12))
      (let ((st (ctr-page-state (+ va (* k +page+)))))
        (when (or (= st +ms-aliased+) (= st +ms-alias+) (= st +ms-shared+)) (setq r t))))
    r))

(defun mm-result (m)
  "the kernel's result of what CTR-ALIAS-MAP or CTR-ALIAS-UNMAP gave"
  (declare (type u32 m))
  (case m
    (0 +ok+)
    (1 +r-invalid-address+)
    (2 +r-invalid-state+)
    (3 +r-out-of-memory+)
    (t #xD8E007F5)))                          ; not a pair MAP made [SCARLETNX kernel.c, alias]

(defun svc-control-memory ()
  "ControlMemory(R0 operation, R1 address 0, R2 address 1, R3 size, R4 permissions) -> R1 the address"
  (let* ((op (r 0)) (kind (logand op #xFF)) (linear (logbitp 16 op)) (a0 (r 1)) (a1 (r 2)) (size (r 3))
         (perm (logand (r 4) 7)))
    (declare (type u32 op kind a0 a1 size perm))
    (cond ((not (page-aligned-p a0)) +r-misaligned-address+)
          ((not (page-aligned-p size)) +r-misaligned-size+)
          ((and (= kind +mem-commit+) linear)
           (let ((va (fc-alloc-linear (if (= a0 0) 0 a0) size)))
             (if (= va 0)
                 +r-out-of-memory+
                 (progn (ctr-map va size +ms-continuous+ perm) (guest-zero va size) (setf (r 1) va) +ok+))))
          ((= kind +mem-commit+)
           (cond ((or (< a0 +heap-base+) (> (+ a0 size) +heap-end+)) +r-invalid-address+)
                 ((not (ctr-range-free-p a0 size)) +r-invalid-state+)
                 ((= (fc-alloc a0 size 0) 0) +r-out-of-memory+)
                 (t (ctr-map a0 size +ms-private+ perm) (guest-zero a0 size) (setf (r 1) a0) +ok+)))
          ((= kind +mem-free+)
           (if (and (ctr-range-mapped-p a0 size) (not (range-held-p a0 size)))
               (progn (fc-free a0 size) (ctr-unmap a0 size) (setf (r 1) a0) +ok+)
               +r-invalid-state+))
          ((= kind +mem-protect+)
           (if (ctr-range-mapped-p a0 size) (progn (ctr-protect a0 size perm) +ok+) +r-invalid-state+))
          ;; MAP and UNMAP write no address out; the target shows the source's pages (mem.lisp, aliases)
          ((or (= kind +mem-map+) (= kind +mem-unmap+))
           (cond ((not (page-aligned-p a1)) +r-misaligned-address+)
                 ((= size 0) +ok+)
                 ((= kind +mem-map+) (mm-result (ctr-alias-map a0 a1 size (logand perm 3))))
                 (t (mm-result (ctr-alias-unmap a0 a1 size (logand perm 3))))))
          (t +r-invalid-combination+))))

(defun svc-query-memory ()
  "QueryMemory(R2 address) -> R1 base, R2 size, R3 permissions, R4 state, R5 page flags"
  (let* ((a (logand (r 2) #xFFFFF000)) (st (ctr-page-state a)) (pm (ctr-page-perm a)) (lo a) (hi a))
    (declare (type u32 a st pm lo hi))
    (loop while (and (> lo 0) (= (ctr-page-state (- lo +page+)) st) (= (ctr-page-perm (- lo +page+)) pm))
          do (setq lo (- lo +page+)))
    (loop while (and (< hi #x3FFFF000) (= (ctr-page-state (+ hi +page+)) st) (= (ctr-page-perm (+ hi +page+)) pm))
          do (setq hi (+ hi +page+)))
    (setf (r 1) lo (r 2) (+ (- hi lo) +page+) (r 3) pm (r 4) st (r 5) 0)
    +ok+))

;;; ---- memory blocks -------------------------------------------------------------------------------

(defun block-new (va size phys other)
  "a memory block object of SIZE bytes: at VA (the application's own memory), or of PHYS's pages -> its
   slot, 0 when the table is full"
  (declare (type u32 va size phys other))
  (let ((o (obj-new +o-block+)))
    (unless (= o 0) (setf (oa o) va (ob o) size (oc o) phys (od o) other))
    o))

(defun block-va (o)
  "where block O is in the application's space for a service writing it: the application's own memory it was
   made over, or the linear address of the system's pages it was made of"
  (declare (type u32 o))
  (if (/= (oa o) 0) (oa o) (fc-linear (ash (- (oc o) +fcram-phys+) -12))))

(defun block-sys (size)
  "a block of SIZE bytes of the system's FCRAM, for a service, mapped where the application first maps it
   -> its slot, 0 when none is left. Its pages are zero: a service writes them from now on, at the address it
   is mapped at, and each of its mappings shows them"
  (declare (type u32 size))
  (let ((p (fc-alloc-sys size)) (n (* +page+ (ceiling size +page+))))
    (declare (type u32 p n))
    (if (= p 0) 0 (progn (guest-zero (fc-linear (ash (- p +fcram-phys+) -12)) n) (block-new 0 n p 3)))))

(defun svc-create-memory-block ()
  "CreateMemoryBlock(R0 others' permissions, R1 address, R2 size, R3 own permissions) -> R1 the handle"
  (let ((a (r 1)) (size (r 2)))
    (cond ((or (not (page-aligned-p a)) (not (page-aligned-p size))) +r-misaligned-address+)
          ((and (/= a 0) (not (ctr-range-mapped-p a size))) +r-invalid-address+)
          (t (let ((o (if (= a 0) (block-sys size) (block-new a size 0 (r 0)))))
               (if (= o 0)
                   +r-out-of-memory+
                   (let ((h (obj-handle o)))
                     (if (= h 0) +r-out-of-handles+ (progn (setf (r 1) h) +ok+)))))))))

(defun block-show (o a)
  "the pages of block O at A: an alias of the system's pages it has, or of the pages behind the application's
   memory it was made over -> 1, or 0 when they have no FCRAM behind them"
  (declare (type u32 o a))
  (if (= (oc o) 0)
      (ctr-mirror a (oa o) (ob o))
      (progn (fc-show a (ash (- (oc o) +fcram-phys+) -12) (ash (ob o) -12)) 1)))

(defun svc-map-memory-block ()
  "MapMemoryBlock(R0 handle, R1 address, R2 own permissions, R3 others'). A block mapped at a second address
   shows the same pages (mem.lisp, aliases)"
  (let* ((o (handle-of-kind (r 0) +o-block+))
         ;; address 0: a block of the system's pages goes to their linear heap address, where a service
         ;; that gives one (APT's shared font) says it is [SCARLETNX src/3ds/services/font.c] (unverified)
         (a (if (and (= (r 1) 0) (/= o 0) (/= (oc o) 0)) (+ *linear-base* (- (oc o) +fcram-phys+)) (r 1))))
    (declare (type u32 o a))
    (cond ((= o 0) +r-invalid-handle+)
          ((not (page-aligned-p a)) +r-misaligned-address+)
          ((= (oa o) a) +ok+)
          ((= a 0) +r-invalid-address+)
          ((and (not (linear-p a)) (or (< a +heap-base+) (> (ob o) (- #x20000000 (min a #x20000000)))))
           +r-invalid-address+)
          ((not (ctr-range-free-p a (ob o))) +r-invalid-state+)
          ;; the system's block mapped first: its address. A second address: an entry of the table
          ((and (/= (oc o) 0) (= (oa o) 0))
           (setf (oa o) a)
           (block-show o a)
           (ctr-map a (ob o) +ms-shared+ (logand (r 2) 7))
           +ok+)
          ((not (view-free-p)) +r-out-of-memory+)
          ((= (block-show o a) 0) +r-invalid-state+)
          (t (view-add a (ob o) o)
             (ctr-map a (ob o) +ms-shared+ (logand (r 2) 7))
             +ok+))))

(defun svc-unmap-memory-block ()
  "UnmapMemoryBlock(R0 handle, R1 address). The system's block keeps its address while another mapping lives:
   that mapping's"
  (let* ((o (handle-of-kind (r 0) +o-block+)) (a (r 1)) (v (if (= o 0) +views+ (view-find a o))))
    (declare (type u32 o a v))
    (cond ((= o 0) +r-invalid-handle+)
          ((< v +views+)
           (ctr-unmirror a (ob o)) (ctr-unmap a (ob o)) (setf (aref *view-size* v) 0)
           +ok+)
          ((or (= (oc o) 0) (/= (oa o) a)) +r-invalid-address+)
          (t (ctr-unmirror a (ob o)) (ctr-unmap a (ob o))
             (let ((w (view-find 0 o)))
               (declare (type u32 w))
               (if (= w +views+)
                   (setf (oa o) 0)
                   (setf (oa o) (aref *view-va* w) (aref *view-size* w) 0)))
             +ok+))))

;;; ---- threads ---------------------------------------------------------------------------------------

(defun svc-create-thread ()
  "CreateThread(R0 priority, R1 entry, R2 argument, R3 stack top, R4 processor) -> R1 the handle"
  (let ((prio (r 0)))
    (cond ((> prio #x3F) +r-out-of-range+)
          ((< prio #x18) +r-not-authorized+)
          (t (let ((i (thread-new prio (r 1) (r 2) (r 3))))
               (if (= i 32)
                   +r-out-of-memory+
                   (let ((h (handle-new (aref *t-obj* i))))
                     (say 2 "ctr: thread " (udec (aref *t-id* i)) " at " (hex (r 1) 8) " priority " (hex prio 2)
                          " core " (hex (r 4) 1))
                     (if (= h 0) +r-out-of-handles+ (progn (setf (r 1) h) +ok+)))))))))

(defun svc-sleep-thread ()
  "SleepThread(R0, R1 nanoseconds): 0 yields"
  (let ((ns (u64-of (r 0) (r 1))))
    (if (= ns 0)
        (yield)
        (progn (setf (aref *t-wait-n* *cur*) 0) (block-current +w-sleep+ (deadline ns))))
    +ok+))

(defun thread-of-handle (h)
  "the thread handle H names -> its index, 32 for none"
  (declare (type u32 h))
  (let ((o (handle-of-kind h +o-thread+))) (if (= o 0) 32 (oa o))))

(defun svc-get-thread-priority ()
  (let ((i (thread-of-handle (r 1))))
    (if (= i 32) +r-invalid-handle+ (progn (setf (r 1) (aref *t-prio* i)) +ok+))))

(defun svc-set-thread-priority ()
  (let ((i (thread-of-handle (r 0))))
    (cond ((= i 32) +r-invalid-handle+)
          ((> (r 1) #x3F) +r-out-of-range+)
          (t (setf (aref *t-prio* i) (r 1)) +ok+))))

;;; ---- synchronization objects ---------------------------------------------------------------------

(defun made (o)
  "a new object O as a handle in R1 -> a result"
  (declare (type u32 o))
  (if (= o 0)
      +r-out-of-memory+
      (let ((h (obj-handle o))) (if (= h 0) +r-out-of-handles+ (progn (setf (r 1) h) +ok+)))))

(defun svc-create-mutex ()
  "CreateMutex(R1 locked) -> R1"
  (let ((o (obj-new +o-mutex+)))
    (when (and (/= o 0) (/= (r 1) 0)) (setf (oa o) (+ *cur* 1) (ob o) 1))
    (made o)))

(defun svc-release-mutex ()
  (let ((o (handle-of-kind (r 0) +o-mutex+)))
    (cond ((= o 0) +r-invalid-handle+)
          ((/= (oa o) (+ *cur* 1)) #xD8E0041F)                 ; not its owner
          (t (setf (ob o) (- (ob o) 1))
             (when (= (ob o) 0) (setf (oa o) 0) (wake-waiters o))
             +ok+))))

(defun svc-create-semaphore ()
  "CreateSemaphore(R1 initial, R2 maximum) -> R1"
  (if (> (r 1) (r 2))
      +r-out-of-range+
      (let ((o (obj-new +o-semaphore+)))
        (unless (= o 0) (setf (oa o) (r 1) (ob o) (r 2)))
        (made o))))

(defun svc-release-semaphore ()
  "ReleaseSemaphore(R1 handle, R2 count) -> R1 the count before"
  (let ((o (handle-of-kind (r 1) +o-semaphore+)) (n (r 2)))
    (cond ((= o 0) +r-invalid-handle+)
          ((> (+ (oa o) n) (ob o)) +r-out-of-range+)
          (t (setf (r 1) (oa o) (oa o) (+ (oa o) n)) (wake-waiters o) +ok+))))

(defun svc-create-event (kind)
  "CreateEvent / CreateTimer(R1 reset type) -> R1"
  (declare (type u32 kind))
  (if (> (r 1) 2)
      +r-out-of-range+
      (let ((o (obj-new kind)))
        (unless (= o 0) (setf (ob o) (r 1)))
        (made o))))

(defun svc-signal-event ()
  (let ((o (handle-of-kind (r 0) +o-event+)))
    (if (= o 0) +r-invalid-handle+ (progn (setf (oa o) 1) (wake-waiters o) +ok+))))

(defun svc-clear (kind)
  (declare (type u32 kind))
  (let ((o (handle-of-kind (r 0) kind)))
    (if (= o 0) +r-invalid-handle+ (progn (setf (oa o) 0) +ok+))))

(defun svc-set-timer ()
  "SetTimer(R0 handle, R2:R3 initial, R1:R4 interval: nanoseconds)"
  (let ((o (handle-of-kind (r 0) +o-timer+)) (initial (u64-of (r 2) (r 3))) (every (u64-of (r 1) (r 4))))
    (cond ((= o 0) +r-invalid-handle+)
          ((or (logbitp 63 initial) (logbitp 63 every)) +r-out-of-range+)
          (t (setf (aref *obj-at* o) (+ *ticks* (max 1 (ns-ticks initial)))
                   (aref *obj-every* o) (if (= every 0) 0 (max 1 (ns-ticks every))))
             +ok+))))

(defun svc-cancel-timer ()
  (let ((o (handle-of-kind (r 0) +o-timer+)))
    (if (= o 0) +r-invalid-handle+ (progn (setf (aref *obj-at* o) 0) +ok+))))

;;; ---- the address arbiter -------------------------------------------------------------------------

(defun arbiter-signal (o addr count)
  "up to COUNT (negative: all) of the threads waiting on ADDR of arbiter O woken, by priority"
  (declare (type u32 o addr count))
  (let ((left (if (logbitp 31 count) 64 count)) (go t))
    (declare (type u32 left))
    (loop while (and go (> left 0))
          do (let ((best 32))
               (declare (type u32 best))
               (dotimes (i 32)
                 (when (and (= (aref *t-state* i) +t-waiting+) (= (aref *t-wait-kind* i) +w-arbiter+)
                            (= (aref *t-arb-addr* i) addr) (= (aref *t-arb-obj* i) o)
                            (or (= best 32) (< (aref *t-prio* i) (aref *t-prio* best))
                                (and (= (aref *t-prio* i) (aref *t-prio* best))
                                     (< (aref *t-wait-seq* i) (aref *t-wait-seq* best)))))
                   (setq best i)))
               (if (= best 32)
                   (setq go nil)
                   (progn (wake best +ok+ 0) (setq left (- left 1)))))))
  nil)

(defun svc-arbitrate-address ()
  "ArbitrateAddress(R0 arbiter, R1 address, R2 type, R3 value, R4:R5 timeout): 0 signal, 1 wait if less
   than, 2 decrement and wait if less than, 3 and 4 the same with a timeout"
  (let ((o (handle-of-kind (r 0) +o-arbiter+)) (addr (r 1)) (type (r 2)) (value (r 3)))
    (cond ((= o 0) +r-invalid-handle+)
          ((= type 0) (arbiter-signal o addr value) +ok+)
          ((> type 4) +r-invalid-combination+)
          ((not (ctr-range-mapped-p addr 4)) +r-invalid-address+)
          (t (let ((m (rd32 addr)))
               (when (< (sext 32 m) (sext 32 value))
                 (when (or (= type 2) (= type 4)) (wr32 addr (wrap 32 (- m 1))))
                 (setf (aref *t-arb-addr* *cur*) addr (aref *t-arb-obj* *cur*) o (aref *t-wait-n* *cur*) 0)
                 (block-current +w-arbiter+ (if (>= type 3) (deadline (u64-of (r 4) (r 5))) 0)))
               +ok+)))))

;;; ---- waits ----------------------------------------------------------------------------------------

(defun wait-begin (n wait-all ns)
  "the current thread's wait on its N objects (*T-WOBJ*): through now when it can, a timeout of 0 or
   blocked -> the SVC's result, R1 written"
  (declare (type u32 n wait-all) (type u64 ns))
  (let ((i *cur*))
    (setf (aref *t-wait-n* i) n (aref *t-wait-all* i) wait-all)
    (let ((k (wait-ready-index i)))
      (cond ((/= k #xFFFFFFFF)
             (if (= wait-all 1)
                 (dotimes (j n) (acquire (wobj i j) i))
                 (acquire (wobj i k) i))
             (setf (r 1) k)
             +ok+)
            ((= ns 0) (setf (r 1) #xFFFFFFFF) +r-timed-out+)
            (t (block-current +w-sync+ (deadline ns)) +ok+)))))

(defun svc-wait1 ()
  "WaitSynchronization1(R0 handle, R2:R3 timeout)"
  (let ((o (handle-obj (r 0))))
    (if (= o 0)
        +r-invalid-handle+
        (progn (setf (aref *t-wobj* (* *cur* +max-wait+)) o)
               (wait-begin 1 0 (u64-of (r 2) (r 3)))))))

(defun svc-wait-n ()
  "WaitSynchronizationN(R1 handles, R2 count, R3 wait for all, R0:R4 timeout) -> R1 the index"
  (let ((n (r 2)) (bad 0))
    (declare (type u32 bad))
    (cond ((> n +max-wait+) +r-out-of-range+)
          (t (dotimes (k n)
               (let ((o (handle-obj (rd32 (+ (r 1) (* 4 k))))))
                 (if (= o 0) (setq bad 1) (setf (aref *t-wobj* (+ (* *cur* +max-wait+) k)) o))))
             (if (= bad 1)
                 +r-invalid-handle+
                 (wait-begin n (if (= (r 3) 0) 0 1) (u64-of (r 0) (r 4))))))))

;;; ---- handles and information ----------------------------------------------------------------------

(defun svc-duplicate-handle ()
  (let ((o (handle-obj (r 1))))
    (if (= o 0)
        +r-invalid-handle+
        (let ((h (handle-new o))) (if (= h 0) +r-out-of-handles+ (progn (setf (r 1) h) +ok+))))))

(defun put-u64 (lo-reg value)
  (declare (type u32 lo-reg) (type u64 value))
  (setf (aref (arm-r *cpu*) lo-reg) (wrap 32 value) (aref (arm-r *cpu*) (+ lo-reg 1)) (ash value -32))
  nil)

(defun svc-get-handle-info ()
  "GetHandleInfo(R1 handle, R2 type) -> R1:R2: 0 the tick a process was created at, 0 here since the
   process starts the clock (cpu.lisp's *ticks*), and 0 for another object; 1 the object's references
   but the one asked through; 2 and #x32107 0; another type is refused [AZAHAR]. 0 with a refusal"
  (let ((o (handle-obj (r 1))) (type (r 2)))
    (put-u64 1 0)
    (cond ((= o 0) +r-invalid-handle+)
          ((= type 1) (put-u64 1 (- (max 1 (aref *obj-refs* o)) 1)) +ok+)
          ((or (= type 0) (= type 2) (= type #x32107)) +ok+)
          (t +r-invalid-enum+))))

(defun svc-get-thread-info ()
  "GetThreadInfo(R1 thread, R2 type) -> R1:R2: #x10000 the thread's TLS address (its TPIDRURO); another
   type is refused [AZAHAR] [SCARLETNX]. 0 with a refusal"
  (let ((i (thread-of-handle (r 1))) (type (r 2)))
    (put-u64 1 0)
    (cond ((= i 32) +r-invalid-handle+)
          ((/= type #x10000) +r-invalid-enum+)
          (t (put-u64 1 (tls-of i)) +ok+))))

(defun svc-get-system-info ()
  "GetSystemInfo(R1 type, R2 parameter) -> R1:R2 [AZAHAR] [SCARLETNX]: type 0 the memory a region uses (0 all of
   them, 1 the application's; the system's and the base's hold none here), 26 the processes the system started
   (5); Luma3DS's 10000h, parameter 80h the application region's size and 201h 1 on a New 3DS (0: the kit is an
   Old 3DS); 10001h, a New 3DS's information, refused on an Old 3DS. Another type gives 0. 0 with a refusal"
  (let ((type (r 1)) (p (r 2)))
    (put-u64 1 0)
    (cond ((= type 0) (when (<= p 1) (put-u64 1 (fc-used))) +ok+)
          ((= type 26) (put-u64 1 5) +ok+)
          ((= type #x10000) (when (= p #x80) (put-u64 1 *app-size*)) +ok+)
          ((= type #x10001) +r-invalid-enum+)
          (t +ok+))))

(defun segment-bytes (i)
  "the process's segment I's size (0 text, 1 read-only, 2 data with its BSS), in whole pages"
  (declare (type u32 i))
  (+ (* (aref *seg-pages* i) +page+) (if (= i 2) (* +page+ (ceiling *bss-size* +page+)) 0)))

(defun svc-get-process-info ()
  "GetProcessInfo(R1 process, R2 type) -> R1:R2 [AZAHAR] [SCARLETNX]: 0 and 2 the memory used, 20 the physical
   address less the virtual one of the linear heap, 21 to 23 (QTM's) not implemented; Luma3DS's 10000h the code
   set's name (its 8 bytes), 10001h the title ID, 10002h to 10004h the text, read-only and data segments' sizes
   (the data's with its BSS), 10005h to 10007h their addresses; 1 and 3 to 8 give 0, another type is refused.
   0 with a refusal"
  (let ((type (r 2)) (process (handle-of-kind (r 1) +o-process+)))
    ;; both read before R1:R2 is cleared for the answer
    (put-u64 1 0)
    (cond ((= process 0) +r-invalid-handle+)
          ((or (= type 0) (= type 2)) (put-u64 1 (fc-used)) +ok+)
          ((= type 20) (put-u64 1 (wrap 32 (- +fcram-phys+ *linear-base*))) +ok+)
          ((and (>= type 21) (<= type 23)) +r-not-implemented+)
          ((= type #x10000) (put-u64 1 *code-name*) +ok+)
          ((= type #x10001) (put-u64 1 *title-id*) +ok+)
          ((and (>= type #x10002) (<= type #x10004)) (put-u64 1 (segment-bytes (- type #x10002))) +ok+)
          ((and (>= type #x10005) (<= type #x10007)) (put-u64 1 (aref *seg-addr* (- type #x10005))) +ok+)
          ((<= type 8) +ok+)
          (t +r-invalid-enum+))))

(defun limit-value (name current)
  "a resource's limit (CURRENT 0) or its use: 0 priority, 1 memory, 2 threads, 3 events, 4 mutexes,
   5 semaphores, 6 timers, 7 shared memory, 8 address arbiters, 9 CPU time"
  (declare (type u32 name current))
  (if (= current 0)
      (case name (0 #x18) (1 *app-size*) (2 +max-threads+) (9 80) (t 512))
      (case name (0 #x18) (1 (fc-used)) (2 (live-threads)) (t *objects-live*))))

(defun svc-limit-values (current)
  "GetResourceLimitLimitValues / CurrentValues(R0 values, R1 limit, R2 names, R3 count): a limit's names are
   0 to 9, another refused [SCARLETNX]; a handle of another kind is refused"
  (declare (type u32 current))
  (if (= (handle-of-kind (r 1) +o-limit+) 0)
      +r-invalid-handle+
      (let ((res +ok+))
        (declare (type u32 res))
        (dotimes (k (r 3))
          (let ((name (rd32 (+ (r 2) (* 4 k)))))
            (cond ((/= res +ok+) nil)
                  ((and (= current 0) (>= name 10)) (setq res +r-invalid-enum+))
                  (t (wr64 (+ (r 0) (* 8 k)) (limit-value name current))))))
        res)))

(defconstant +debug-text-max+ 4096)     ; the longest OutputDebugString the log takes

(defun svc-output-debug-string ()
  "OutputDebugString(R0 text, R1 length): the text to its first NUL in the log. A negative length writes
   nothing [AZAHAR]; text not all mapped is refused [SCARLETNX]; past +DEBUG-TEXT-MAX+ bytes it is cut, and
   the line says so"
  (let ((n (min (r 1) +debug-text-max+)) (used 0))
    (declare (type u32 n used))
    (cond ((logbitp 31 (r 1)) +ok+)
          ((and (> n 0) (not (ctr-range-mapped-p (r 0) n))) +r-invalid-address+)
          (t (loop while (and (< used n) (/= (rd8 (+ (r 0) used)) 0)) do (setq used (+ used 1)))
             (when (> used 0)
               (if (and (= used +debug-text-max+) (> (r 1) used))
                   (say 1 "ctr: debug: " (text (r 0) used) " (cut: " (udec used) " of its " (udec (r 1)) " bytes)")
                   (say 1 "ctr: debug: " (text (r 0) used))))
             +ok+))))

(defun svc-break ()
  "Break(R0 reason): 3 and 4 (USERBREAK_LOAD_RO, UNLOAD_RO) tell a debugger that ldr:ro loaded or unloaded a CRO,
   and with none attached they return [SCARLETNX] [AZAHAR]; another reason (0 panic, 1 assert, 2 user) ends the
   run"
  (if (or (= (r 0) 3) (= (r 0) 4))
      +ok+
      (svc-break-stop)))

(defun svc-break-stop ()
  (say 0 "ctr: the program called Break (" (hex (r 0) 1) ") at " (hex (arm-pc *cpu*) 8) ", lr " (hex (r 14) 8))
  (say-regs)
  (setq *cpu-faulted* 1)
  (cpu-stop 1)
  +ok+)

(defun svc-unknown (n)
  (declare (type u32 n))
  (setq *svc-unknown* (+ *svc-unknown* 1))
  (when (first-time-p (+ #x20000000 n))
    (say 0 "ctr: SVC " (hex n 2) " is not described yet: answered " (hex +r-not-implemented+ 8) " (once)"))
  +r-not-implemented+)

;;; ---- declarative :aapcs32 SVC hooks and dispatch (src/core/hook.lisp) -----------------------------

(defconstant +ctr-svc-entry+ #x00000008)

(define-swi-hook-macro defctr-svc
  :abi :aapcs32
  :at +ctr-svc-entry+
  :selector :imm
  :selector-mask #xFF
  :prefix "CTR/SVC-"
  :package :sys.ctr.hle
  :outcomes (:go :blocked :ended)
  :cpu-sym nil
  :arg-type u32
  :return-value t
  :reg-form (lambda (idx) `(r ,idx))
  :stack-form (lambda (off) `(mem-read 32 (wrap 32 (+ (r 13) ,off)) :le)))

(defctr-svc #x01 "svc::ControlMemory" :ret :u32 :args () :clobbers ("R0" "R1") (svc-control-memory))
(defctr-svc #x02 "svc::QueryMemory" :ret :u32 :args () :clobbers ("R0" "R1" "R2" "R3" "R4" "R5") (svc-query-memory))
(defctr-svc #x03 "svc::ExitProcess" :ret :u32 :args () :outcomes (:ended)
  (say 1 "ctr: the program exited") (cpu-stop 0) +ok+)
(defctr-svc #x08 "svc::CreateThread" :ret :u32 :args () :clobbers ("R0" "R1") (svc-create-thread))
(defctr-svc #x09 "svc::ExitThread" :ret :void :args () :outcomes (:ended)
  (thread-exit *cur*) #xFFFFFFFF)
(defctr-svc #x0A "svc::SleepThread" :ret :u32 :args () :outcomes (:blocked) (svc-sleep-thread))
(defctr-svc #x0B "svc::GetThreadPriority" :ret :u32 :args () :clobbers ("R0" "R1") (svc-get-thread-priority))
(defctr-svc #x0C "svc::SetThreadPriority" :ret :u32 :args () (svc-set-thread-priority))
(defctr-svc #x13 "svc::CreateMutex" :ret :u32 :args () :clobbers ("R0" "R1") (svc-create-mutex))
(defctr-svc #x14 "svc::ReleaseMutex" :ret :u32 :args () (svc-release-mutex))
(defctr-svc #x15 "svc::CreateSemaphore" :ret :u32 :args () :clobbers ("R0" "R1") (svc-create-semaphore))
(defctr-svc #x16 "svc::ReleaseSemaphore" :ret :u32 :args () :clobbers ("R0" "R1") (svc-release-semaphore))
(defctr-svc #x17 "svc::CreateEvent" :ret :u32 :args () :clobbers ("R0" "R1") (svc-create-event +o-event+))
(defctr-svc #x18 "svc::SignalEvent" :ret :u32 :args () (svc-signal-event))
(defctr-svc #x19 "svc::ClearEvent" :ret :u32 :args () (svc-clear +o-event+))
(defctr-svc #x1A "svc::CreateTimer" :ret :u32 :args () :clobbers ("R0" "R1") (svc-create-event +o-timer+))
(defctr-svc #x1B "svc::SetTimer" :ret :u32 :args () (svc-set-timer))
(defctr-svc #x1C "svc::CancelTimer" :ret :u32 :args () (svc-cancel-timer))
(defctr-svc #x1D "svc::ClearTimer" :ret :u32 :args () (svc-clear +o-timer+))
(defctr-svc #x1E "svc::CreateMemoryBlock" :ret :u32 :args () :clobbers ("R0" "R1") (svc-create-memory-block))
(defctr-svc #x1F "svc::MapMemoryBlock" :ret :u32 :args () (svc-map-memory-block))
(defctr-svc #x20 "svc::UnmapMemoryBlock" :ret :u32 :args () (svc-unmap-memory-block))
(defctr-svc #x21 "svc::CreateAddressArbiter" :ret :u32 :args () :clobbers ("R0" "R1") (made (obj-new +o-arbiter+)))
(defctr-svc #x22 "svc::ArbitrateAddress" :ret :u32 :args () :outcomes (:blocked) (svc-arbitrate-address))
(defctr-svc #x23 "svc::CloseHandle" :ret :u32 :args ((hdl :u32)) (handle-close hdl))
(defctr-svc #x24 "svc::WaitSynchronization1" :ret :u32 :args () :outcomes (:blocked) (svc-wait1))
(defctr-svc #x25 "svc::WaitSynchronizationN" :ret :u32 :args () :clobbers ("R0" "R1") :outcomes (:blocked) (svc-wait-n))
(defctr-svc #x27 "svc::DuplicateHandle" :ret :u32 :args () :clobbers ("R0" "R1") (svc-duplicate-handle))
(defctr-svc #x28 "svc::GetSystemTick" :ret :u64 :args () (put-u64 0 *ticks*) #xFFFFFFFF)
(defctr-svc #x29 "svc::GetHandleInfo" :ret :u32 :args () :clobbers ("R0" "R1" "R2") (svc-get-handle-info))
(defctr-svc #x2A "svc::GetSystemInfo" :ret :u32 :args () :clobbers ("R0" "R1" "R2") (svc-get-system-info))
(defctr-svc #x2B "svc::GetProcessInfo" :ret :u32 :args () :clobbers ("R0" "R1" "R2") (svc-get-process-info))
(defctr-svc #x2C "svc::GetThreadInfo" :ret :u32 :args () :clobbers ("R0" "R1" "R2") (svc-get-thread-info))
(defctr-svc #x2D "svc::ConnectToPort" :ret :u32 :args () :clobbers ("R0" "R1") (svc-connect-to-port))
(defctr-svc #x32 "svc::SendSyncRequest" :ret :u32 :args ((hdl :u32)) (ipc-request hdl))
;; GetProcessId of a process, GetProcessIdOfThread of a thread: the application's id, 0 with a refusal [AZAHAR]
(defctr-svc #x35 "svc::GetProcessId" :ret :u32 :args ((out :u32) (proc :u32)) :clobbers ("R0" "R1")
  (let ((ok (/= (handle-of-kind proc +o-process+) 0)))
    (setf (r 1) (if ok #x10 0)) (if ok +ok+ +r-invalid-handle+)))
(defctr-svc #x36 "svc::GetProcessIdOfThread" :ret :u32 :args ((out :u32) (thr :u32)) :clobbers ("R0" "R1")
  (let ((ok (/= (thread-of-handle thr) 32)))
    (setf (r 1) (if ok #x10 0)) (if ok +ok+ +r-invalid-handle+)))
(defctr-svc #x37 "svc::GetThreadId" :ret :u32 :args ((out :u32) (thr :u32)) :clobbers ("R0" "R1")
  (let ((i (thread-of-handle thr)))
    (if (= i 32) +r-invalid-handle+ (progn (setf (r 1) (aref *t-id* i)) +ok+))))
;; GetResourceLimit(R1 process) -> R1 a handle of its limit
(defctr-svc #x38 "svc::GetResourceLimit" :ret :u32 :args ((out :u32) (proc :u32)) :clobbers ("R0" "R1")
  (if (= (handle-of-kind proc +o-process+) 0)
      (progn (setf (r 1) 0) +r-invalid-handle+)
      (let ((h (handle-new *limit-obj*))) (setf (r 1) h) (if (= h 0) +r-out-of-handles+ +ok+))))
(defctr-svc #x39 "svc::GetResourceLimitLimitValues" :ret :u32 :args () (svc-limit-values 0))
(defctr-svc #x3A "svc::GetResourceLimitCurrentValues" :ret :u32 :args () (svc-limit-values 1))
(defctr-svc #x3C "svc::Break" :ret :u32 :args () :outcomes (:ended) (svc-break))
(defctr-svc #x3D "svc::OutputDebugString" :ret :u32 :args () (svc-output-debug-string))
;; a process's data caches (InvalidateProcessDataCache, StoreProcessDataCache, FlushProcessDataCache:
;; process R0, address R1, size R2): the host's memory is coherent, the process is checked [AZAHAR]
(defctr-svc (#x52 #x53 #x54) "svc::FlushProcessDataCache" :ret :u32
  :args ((proc :u32) (addr :addr) (size :u32))
  (if (= (handle-of-kind proc +o-process+) 0) +r-invalid-handle+ +ok+))
;; Luma3DS's InvalidateInstructionCacheRange and InvalidateEntireInstructionCache: code written since its
;; translation must run as written, so a build that keeps translated code drops it
(defctr-svc (#x93 #x94) "svc::InvalidateInstructionCache" :ret :u32 :args ()
  (cpu-code-changed) +ok+)

(define-swi-dispatch svc-call
  :abi :aapcs32
  :at +ctr-svc-entry+
  :mask #xFF
  :cpu-sym nil
  :num-sym n
  :return-value t
  :doc "SVC N -> the result for R0, or #xFFFFFFFF when R0 is the SVC's own (or the thread is gone)"
  :otherwise ((svc-unknown n)))

(defun ctr-svc (cpu n)
  (declare (type arm cpu) (type u32 n) (ignorable cpu))
  (let ((res (svc-call n)))
    (declare (type u32 res))
    (unless (= res #xFFFFFFFF) (set-r *cur* 0 res)))
  (unless (= *cpu-stopped* 1)
    (schedule)
    (next-event))
  nil)

;;; ---- the process ----------------------------------------------------------------------------------

(defun hle-boot ()
  "the application's process: its objects, its main thread (the CPU's state at the entry, which
   ctr-start set), the services"
  (handles-reset)
  (threads-reset)
  (services-reset)                              ; ipc.lisp
  (let ((i (thread-new *main-prio* (arm-pc *cpu*) 0 (aref (arm-r *cpu*) 13))))
    (setq *cur* i *cur-live* 0)
    (schedule))
  (next-event)
  nil)
