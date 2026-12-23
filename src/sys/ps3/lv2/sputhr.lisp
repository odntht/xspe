;;;; sputhr.lisp - SPU thread groups: LV2's SPU threads on the SPUs of the pool.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A game makes a group of one to six SPU threads (sys_spu_thread_group_
;;;; create), gives each an image, an SPU number and four 64-bit arguments
;;;; (sys_spu_thread_initialize), connects event queues to its SPU ports and
;;;; to the group's events, starts the group and joins it. Here each thread
;;;; of a started group runs on an SPU of the pool (spu.lisp), its owner
;;;; SPU-OWNER-THREAD, so it runs in the deterministic mode and on a host
;;;; thread of its own in the host mode, as a SPURS task does. A group starts
;;;; when the pool has an SPU for each of its threads, at once or as soon as
;;;; one comes free (SPUTHR-DISPATCH), as LV2 runs a group's threads together.
;;;;
;;;; Starting a thread: its local store cleared, its image's segments put in
;;;; (COPY from guest memory, FILL with a word; INFO skipped), r3..r6 its four
;;;; arguments in their preferred doublewords, then it runs from the image's
;;;; entry. What the SPU asks of LV2 (RPCS3's SPUThread.cpp and lv2/sys_spu.cpp,
;;;; facts only):
;;;;   SPU_WrOutIntrMbox   the word's top byte: 0..63 sys_spu_thread_send_event
;;;;                       on that SPU port (data1 the thread's id, data2 the
;;;;                       port and the word's low 24 bits, data3 SPU_WrOutMbox;
;;;;                       the result in SPU_RdInMbox), 64..127 throw_event (no
;;;;                       result), 128 sys_event_flag_set_bit (the flag's id in
;;;;                       SPU_WrOutMbox, the bit the low 24 bits; the result in
;;;;                       SPU_RdInMbox), 192 its impatient form (no result)
;;;;   stop 0x100          yield: it goes on
;;;;   stop 0x101          sys_spu_thread_group_exit: every thread of the group
;;;;                       stops, the join's cause GROUP_EXIT, its status the word
;;;;                       in SPU_WrOutMbox
;;;;   stop 0x102          sys_spu_thread_exit: the thread ends with the word in
;;;;                       SPU_WrOutMbox (sys_spu_thread_get_exit_status); the
;;;;                       last one to end ends the group, cause ALL_THREADS_EXIT
;;;; An exception stops the thread where it is (its group's terminate ends it) and sends the group's EXCEPTION
;;;; event, when a queue is connected to it: source 0xFFFFFFFF53505503, data1 the group's id and the thread's
;;;; (high and low words), data2 the SPU's next pc and the cause (high and low words), data3 the stop's code
;;;; for cause 0x800, else 0. The causes, as a console gave them (Amberlith's probes, HEN 4.92, 2026-12-06 and
;;;; 07): 0x4 a word that is no instruction (the PS3's SPU has none of SPU ISA 1.2's optional ones,
;;;; src/isa/spu/model/cbe.lisp), 0x200 stop 0x3FFF or stopd, 0x400 a halt whose condition held, 0x800 a stop
;;;; with a code LV2 gives no meaning (0x0, 0x1, 0x3, 0x50, 0xFF, 0x103, 0x10F, 0x1FF, 0x200, 0x1000, 0x2000 and
;;;; 0x3FFE were asked). An SPU halted on an MFC error, whose cause no console gave yet, is said and its thread
;;;; ends; stop 0x110 and 0x111 (the receive events, not modelled) are said and the thread stays.
;;;; What the PPU sends a thread (sys_spu_thread_write_spu_mb, sys_spu_thread_write_snr): a word for
;;;; its SPU_RdInMbox, four at most unread (a word that finds four takes the newest's place and
;;;; the call returns CELL_OK, as a console answered Amberlith's spu suite and as a write to
;;;; SPU_In_Mbox does), and
;;;; a value for signal notification register 1 or 2, overwriting it or, with the bit of
;;;; sys_spu_thread_set_spu_cfg's value for that register, or'd into it. They go into the thread's SPU
;;;; at once, except while its code runs on its host thread (the host mode) or before its group
;;;; starts: then they wait for the end of that turn, or for the start, kept as the SPU would keep
;;;; them. What a thread's SPU holds unread when its group ends is not kept to its next start.
;;;; The PPU reads and writes a running group's thread's local store (sys_spu_thread_read_ls, _write_ls)
;;;; while the thread is on its SPU, running or stopped there; one that holds no SPU has none here.
;;;; A group that ends is initialized again (it may start again) and its joiner
;;;; gets the cause and the status. The RUN event goes to its queue when the
;;;; group starts. Not modelled, each refused or logged with its value: the
;;;; receive events (stop 0x110, 0x111, bind_queue), suspend and resume, the
;;;; priorities between groups, sys_spu_image_open (a kernel image from a
;;;; file), the SPU memory a group takes from the memory container,
;;;; system software taking a cooperative SPU. The group keeps its victim mask
;;;; and SYSTEM_MODULE connection. No system module runs on the pool.

(in-package :sys.ps3.lv2)

(defconstant spug-max 16)                  ; groups at once
(defconstant spug-thr-max 6)               ; LV2's most threads in a group
(defconstant spt-max 96)                   ; SPUG-MAX * SPUG-THR-MAX
(defconstant spug-id-base #x04000100)      ; LV2's: base + 0x100 per group
(defconstant spu-port-max 64)
(defconstant spu-bind-max 8)               ; bound SPU event queues (spuq) per thread

;; a group's state
(defconstant spug-cooperate #x20)         ; SYS_SPU_THREAD_GROUP_TYPE_COOPERATE_WITH_SYSTEM [RPCS3]
(defconstant spug-free 0)
(defconstant spug-not-initialized 1)
(defconstant spug-initialized 2)
(defconstant spug-running 3)               ; its threads on SPUs, or waiting for them

;; a thread's state
(defconstant spt-none 0)
(defconstant spt-ready 1)                  ; initialized, not running
(defconstant spt-running 2)                ; on its SPU
(defconstant spt-ended 3)
(defconstant spt-stopping 4)               ; ended while its SPU ran a turn: given back after it

(defconstant sys_spu_thread_group_join_group_exit 1)
(defconstant sys_spu_thread_group_join_all_threads_exit 2)
(defconstant sys_spu_thread_group_join_terminated 4)
(defconstant sys_spu_thread_group_event_run 1)
(defconstant sys_spu_thread_group_event_exception 2)
(defconstant sys_spu_thread_group_event_system_module 4)
(defconstant sys_spu_thread_group_event_run_key #xFFFFFFFF53505500)
(defconstant sys_spu_thread_group_event_exception_key #xFFFFFFFF53505503)
;; an exception event's cause, data2's low word (the head of this file)
(defconstant spt-exception-invalid #x4)    ; a word that is no instruction
(defconstant spt-exception-stop #x200)     ; stop 0x3FFF, stopd
(defconstant spt-exception-halt #x400)     ; a halt whose condition held
(defconstant spt-exception-signal #x800)   ; a stop with a code LV2 gives no meaning (data3 the code)
(defconstant sys_spu_thread_event_user 1)
(defconstant sys_spu_segment_type_copy 1)
(defconstant sys_spu_segment_type_fill 2)
(defconstant sys_spu_segment_type_info 4)
(defconstant sys_spu_image_type_user 0)
(defconstant sys_spu_image_type_kernel 1)
(defconstant sys_spu_image_protect 0)
(defconstant sys_spu_image_direct 1)
(defconstant sys_spu_thread_option_mask 3)  ; ASYNC_INTR_ENABLE | DEC_SYNC_TB_ENABLE
(defconstant spu-ls-size #x40000)
(defconstant spu-segment-size #x18)

(declaim (type (simple-array (unsigned-byte 8) (96)) *spt-mb-count* *spt-snr-set* *spt-snr-cfg*)
         (type (simple-array (unsigned-byte 32) (480)) *spt-mb*)
         (type (simple-array (unsigned-byte 32) (192)) *spt-snr*))
;; what the PPU sent thread T for its SPU, not in it yet (the head of this file): the words for its
;; SPU_RdInMbox at (+ (* T 5) i), their count, the first four in order and at 4 the newest of those
;; past them, which is all a full mailbox keeps of them; the values for its signal registers at (+ (* T 2) k),
;; which are set (bit k); sys_spu_thread_set_spu_cfg's value (bit k: register k + 1 in OR mode)
(defparameter *spt-mb* (make-array 480 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spt-mb-count* (make-array 96 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *spt-snr* (make-array 192 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spt-snr-set* (make-array 96 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *spt-snr-cfg* (make-array 96 :element-type '(unsigned-byte 8) :initial-element 0))

(declaim (type (simple-array (unsigned-byte 8) (16)) *spug-state* *spug-num* *spug-init* *spug-running*)
         (type (simple-array (unsigned-byte 32) (16)) *spug-prio* *spug-type* *spug-join* *spug-status*
               *spug-eq-run* *spug-eq-exception* *spug-eq-system* *spug-victims*)
         (type (simple-array (unsigned-byte 8) (96)) *spt-state* *spt-slot* *spt-spunum* *spt-exited*)
         (type (simple-array (unsigned-byte 32) (96)) *spt-entry* *spt-segs* *spt-nsegs* *spt-exit*)
         (type (simple-array (unsigned-byte 64) (384)) *spt-args*)
         (type (simple-array (unsigned-byte 32) (6144)) *spt-port*)
         (type (simple-array (unsigned-byte 32) (768)) *spt-spuq-num* *spt-spuq-eq*)
         (type (simple-array (unsigned-byte 32) (96)) *spt-wait-eq*))
(defparameter *spug-state* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *spug-num* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *spug-init* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *spug-running* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *spug-prio* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spug-type* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spug-join* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spug-status* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spug-eq-system* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spug-victims* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spug-eq-run* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spug-eq-exception* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
;; thread I of group G at (+ (* G SPUG-THR-MAX) I), I in the order of initialization
(defparameter *spt-state* (make-array 96 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *spt-slot* (make-array 96 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *spt-spunum* (make-array 96 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *spt-entry* (make-array 96 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spt-segs* (make-array 96 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spt-nsegs* (make-array 96 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spt-exit* (make-array 96 :element-type '(unsigned-byte 32) :initial-element 0))
;; 1: the thread ended through sys_spu_thread_exit since its group last started (*SPT-EXIT* its status)
(defparameter *spt-exited* (make-array 96 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *spt-args* (make-array 384 :element-type '(unsigned-byte 64) :initial-element 0))
;; the event queue of SPU port P of thread T at (+ (* T SPU-PORT-MAX) P), 0 for none
(defparameter *spt-port* (make-array 6144 :element-type '(unsigned-byte 32) :initial-element 0))
;; bound SPU queues (sys_spu_thread_bind_queue): 8 per thread; *spt-spuq-eq* 0 = unbound
(defparameter *spt-spuq-num* (make-array 768 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *spt-spuq-eq* (make-array 768 :element-type '(unsigned-byte 32) :initial-element 0))
;; queue slot + 1 an SPU thread waits on in stop 0x110 (receive_event), 0 when not waiting
(defparameter *spt-wait-eq* (make-array 96 :element-type '(unsigned-byte 32) :initial-element 0))

(declaim (type (unsigned-byte 8) *spt-late-said*))
(defparameter *spt-late-said* 0)     ; a put or a signal from an SPU to a thread that ended was said

;; what each SPU thread's first turn is waited for ("The SPUs of a group start together", below)
(declaim (type (simple-array (unsigned-byte 8) (96)) *spt-begun*)
         (type (simple-array (unsigned-byte 64) (96)) *spt-from*)
         (type (simple-array (unsigned-byte 8) (16)) *spug-awaited*)
         (type (unsigned-byte 32) *spt-unbegun*))
(defparameter *spt-begun* (make-array 96 :element-type '(unsigned-byte 8) :initial-element 0)
  "1 once a thread's SPU has begun since its group's start")
(defparameter *spt-from* (make-array 96 :element-type '(unsigned-byte 64) :initial-element 0)
  "the count of its SPU's instructions as a thread started: an SPU's count goes on from one thread to the next")
(defparameter *spug-awaited* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
  "how many SPUs of a group wait for another of it to begin")
(defparameter *spt-unbegun* 0
  "how many started threads have not begun: while it is 0, an SPU's command asks nothing more (MFC-LATER-P)")

(defun sputhr-reset ()
  (dotimes (g spug-max)
    (setf (aref *spug-state* g) spug-free (aref *spug-num* g) 0 (aref *spug-init* g) 0
          (aref *spug-running* g) 0 (aref *spug-prio* g) 0 (aref *spug-type* g) 0 (aref *spug-join* g) 0
          (aref *spug-status* g) 0 (aref *spug-eq-run* g) 0 (aref *spug-eq-exception* g) 0
          (aref *spug-eq-system* g) 0 (aref *spug-victims* g) 0))
  (dotimes (t1 spt-max)
    (setf (aref *spt-state* t1) spt-none (aref *spt-slot* t1) spu-max (aref *spt-spunum* t1) 0
          (aref *spt-entry* t1) 0 (aref *spt-segs* t1) 0 (aref *spt-nsegs* t1) 0 (aref *spt-exit* t1) 0
          (aref *spt-exited* t1) 0 (aref *spt-wait-eq* t1) 0)
    (spt-sent-clear t1))
  (dotimes (i 384) (setf (aref *spt-args* i) 0))
  (dotimes (i 6144) (setf (aref *spt-port* i) 0))
  (dotimes (i 768) (setf (aref *spt-spuq-num* i) 0 (aref *spt-spuq-eq* i) 0))
  (dotimes (i spt-max) (setf (aref *spt-begun* i) 1))
  (dotimes (g spug-max) (setf (aref *spug-awaited* g) 0))
  (setq *spt-late-said* 0 *spt-unbegun* 0))

(defun spug-id (g)
  (declare (type (unsigned-byte 32) g))
  (+ spug-id-base (* #x100 g)))

(defun spug-find (id)
  "the slot of the live group ID, or SPUG-MAX"
  (declare (type (unsigned-byte 32) id))
  (if (or (< id spug-id-base) (/= (logand id #xFF) 0))
      spug-max
      (let ((g (ash (- id spug-id-base) -8)))
        (if (and (< g spug-max) (/= (aref *spug-state* g) spug-free)) g spug-max))))

(defun spt-id (t1)
  "the id of thread T1: its index in the group in the top byte, its group's id below"
  (declare (type (unsigned-byte 32) t1))
  (logior (ash (mod t1 spug-thr-max) 24) (logand (spug-id (floor t1 spug-thr-max)) #xFFFFFF)))

(defun spt-find (id)
  "the thread whose id is ID, or SPT-MAX"
  (declare (type (unsigned-byte 32) id))
  (let ((g (spug-find (logior #x04000000 (logand id #xFFFFFF)))) (i (ash id -24)))
    (if (and (< g spug-max) (< i spug-thr-max) (/= (aref *spt-state* (+ (* g spug-thr-max) i)) spt-none))
        (+ (* g spug-thr-max) i)
        spt-max)))

;;; ---- what the PPU sends a thread ---------------------------------------------------------------

(defun spt-sent-clear (t1)
  "nothing kept for thread T1's SPU, its signal registers in overwrite mode"
  (declare (type (unsigned-byte 32) t1))
  (setf (aref *spt-mb-count* t1) 0 (aref *spt-snr-set* t1) 0 (aref *spt-snr-cfg* t1) 0)
  nil)

(defun spt-mb-keep (t1 v)
  "word V kept for thread T1's SPU_RdInMbox, after those kept already: a fifth and each one after it
   in the fifth's place, since four words fill the mailbox and each word after them takes the newest's
   place (SPT-SENT-PUT)"
  (declare (type (unsigned-byte 32) t1 v))
  (let ((n (aref *spt-mb-count* t1)))
    (setf (aref *spt-mb* (+ (* t1 5) (min n 4))) v (aref *spt-mb-count* t1) (min 5 (+ n 1)))
    nil))

(defun spt-snr-keep (t1 k v)
  "value V kept for signal notification register K + 1 of thread T1: or'd into a value kept
   already when the register is in OR mode, else in its place"
  (declare (type (unsigned-byte 32) t1 k v))
  (let ((i (+ (* t1 2) k)))
    (setf (aref *spt-snr* i) (if (and (logbitp k (aref *spt-snr-cfg* t1)) (logbitp k (aref *spt-snr-set* t1)))
                                 (logior (aref *spt-snr* i) v)
                                 v)
          (aref *spt-snr-set* t1) (logior (aref *spt-snr-set* t1) (ash 1 k)))
    nil))

(defun spt-sent-put (t1)
  "what is kept for thread T1 into its SPU, when the thread runs on one and its code is not running
   now (a turn on its host thread); a SPU that waits on SPU_RdInMbox or a signal register looks again"
  (declare (type (unsigned-byte 32) t1))
  (let ((slot (aref *spt-slot* t1)))
    (when (and (= (aref *spt-state* t1) spt-running) (< slot spu-max) (= (aref *unit-running* slot) 0)
               (or (/= (aref *spt-mb-count* t1) 0) (/= (aref *spt-snr-set* t1) 0)))
      (let ((cpu (spu-cpu slot)))
        ;; in the order they were sent; a word that finds SPU_RdInMbox full takes its newest word's place
        (dotimes (i (aref *spt-mb-count* t1))
          (unless (isa.spu:spu-write-in-mbox cpu (aref *spt-mb* (+ (* t1 5) i)))
            (setf (aref (isa.spu:spu-in-mbox cpu) 3) (aref *spt-mb* (+ (* t1 5) i)))))
        (dotimes (k 2)
          (when (logbitp k (aref *spt-snr-set* t1))
            (if (logbitp k (aref *spt-snr-cfg* t1))
                (isa.spu:spu-or-signal cpu (+ k 1) (aref *spt-snr* (+ (* t1 2) k)))
                (isa.spu:spu-write-signal cpu (+ k 1) (aref *spt-snr* (+ (* t1 2) k))))))
        (setf (aref *spt-mb-count* t1) 0 (aref *spt-snr-set* t1) 0)
        (spu-wake slot))))
  nil)

;;; ---- one thread's SPU to another's ------------------------------------------------------------
;;;; A thread's MFC reaches the other threads of its group, and itself, at 0xF0000000 + 0x100000 x the number each
;;;; got at its initialize: the local store at 0, for a get or a put, and at 0x5400C and 0x5C00C the signal
;;;; notification registers 1 and 2, which a put of a word or an sndsig writes, overwriting or in OR mode as
;;;; sys_spu_thread_set_spu_cfg says ([PSL1GHT] sys/spu.h; [RPCS3] SPUThread.cpp, do_dma_transfer; facts only).
;;;; Refused, the SPU halting with the address and its pc said: a number no thread of the group has, a transfer
;;;; that leaves the local store, any other place there, a get from a thread that ended. A put or a signal to a
;;;; thread that ended goes nowhere, said once: its SPU is given back here, so nobody could read it.
;;;; The bytes go into the other local store at once, while its code may be running, as the hardware's do. A
;;;; signal goes as the PPU's does (spt-snr-keep): at once, or at the end of the turn its code is in. Code put
;;;; into another local store is told to its recompiler before its next turn (spu-far-told), which is before it
;;;; can see such a signal. The limit: code that polls its local store, sees a flag there and jumps, in the same
;;;; turn, to code that came with it runs what its recompiler had for that place.

(defconstant spt-space-stride #x100000)
(defconstant spt-space-snr1 #x5400C)
(defconstant spt-space-snr2 #x5C00C)

(defun spu-slot-of (cpu)
  "the pool's slot whose SPU is CPU, SPU-MAX for none"
  (declare (type isa.spu:spu cpu))
  (dotimes (i spu-max spu-max)
    (when (eq (spu-cpu i) cpu) (return i))))

(defun spt-peer (slot n)
  "thread number N of the group of SLOT's thread, SPT-MAX when the group has none"
  (declare (type (unsigned-byte 32) slot n))
  (if (or (>= slot spu-max) (/= (aref *spu-owner* slot) spu-owner-thread))
      spt-max
      (let ((g (floor (aref *spu-tag* slot) spug-thr-max)))
        (declare (type (unsigned-byte 32) g))
        (dotimes (i (aref *spug-num* g) spt-max)
          (let ((t1 (+ (* g spug-thr-max) i)))
            (when (and (/= (aref *spt-state* t1) spt-none) (= (aref *spt-spunum* t1) n)) (return t1)))))))

(defun spt-signal-from-spu (t1 k v from)
  "V to signal notification register K + 1 of thread T1, from the code of the SPU FROM: it takes the machine lock,
   which that SPU's host thread does not hold"
  (declare (type (unsigned-byte 32) t1 k v from))
  (let ((held (or (not (sched-host-mode-p)) (= (host-sched-held) 1))))
    (unless held (sched-lock-enter +sched-lc-unit-wake+))
    (ll-note-signal t1 k v from)
    (spt-snr-keep t1 k v)
    (spt-sent-put t1)
    (unless held (sched-lock-leave)))
  nil)

(defun spu-peer-copy (cpu peer get lsa at size)
  "SIZE bytes between CPU's local store at LSA and PEER's at AT"
  (declare (type isa.spu:spu cpu peer) (type (unsigned-byte 32) lsa at size))
  (dotimes (i size)
    (let ((a (logand (+ lsa i) (- spu-ls-size 1))) (b (+ at i)))
      (if get
          (setf (aref (isa.spu:spu-ls cpu) a) (aref (isa.spu:spu-ls peer) b))
          (setf (aref (isa.spu:spu-ls peer) b) (aref (isa.spu:spu-ls cpu) a)))))
  nil)

;;;; The SPUs of a group start together, and run in step: when one of them reaches another's local store or signals, that
;;;; one is at least as far as it is. A program may count on it. In PSL1GHT's sample spuchain each SPU clears a vector
;;;; and waits for a signal, and the first one, signalled at once, puts the vector into the next one's local store and
;;;; signals it. Here an SPU's first turn could come after all that, and its own store then cleared what it had been
;;;; given. So no SPU is reached by another of its group before it has begun (*SPT-BEGUN*):
;;;;
;;;;   host threads    it has begun when its first turn is over: it came to a wait, a stop or its end, or it ran a whole
;;;;                   turn, which is as far as one that is in its own first turn can be. An SPU's command that reaches
;;;;                   one that has not waits for that (MFC-LATER-P), so nobody else pays. When the run stops for a
;;;;                   moment, as it does each frame, or a thread waits for all others to stand still, both wait for
;;;;                   this SPU's turn to end, and the other cannot begin meanwhile: the command stalls then, nothing
;;;;                   of it done, and is made again in the SPU's next turn
;;;;   deterministic   the SPUs run one after the other, so those that have not begun take their first SPT-STEP-INSNS
;;;;                   instructions in turn, SPT-STEP at a time, before any runs its part of a tick (SPT-FIRST-STEPS). An
;;;;                   SPU of that sample clears the vector with its 152nd instruction (137 are the start-up code of any
;;;;                   SPU program in C) and waits with its 170th
;;;;
;;;; sys_spu_thread_group_start waits for nothing, as LV2's: a game may start a group for each job, several a frame. The
;;;; PPU's own writes to an SPU that has not begun wait for nothing either: a signal or a mailbox word is kept until the
;;;; SPU reads it, and nothing on the console orders sys_spu_thread_write_ls after the SPU's first instructions.

(defconstant spt-step-insns 256)
(defconstant spt-step 16)
(defconstant spt-begun-usec 1000000)       ; the longest wait for an SPU to begin

(defun spt-begin (t1)
  "thread T1's SPU, which had not, has begun: the SPUs that wait for that go on"
  (declare (type (unsigned-byte 32) t1))
  (let ((g (floor t1 spug-thr-max)))
    (setf (aref *spt-begun* t1) 1)
    (setq *spt-unbegun* (- *spt-unbegun* 1))
    (when (/= (aref *spug-awaited* g) 0)
      (dotimes (i (aref *spug-num* g))
        (let ((s (aref *spt-slot* (+ (* g spug-thr-max) i))))
          (when (< s spu-max) (sched-unit-wake s))))))
  nil)

(defun spt-turn-done (slot t1)
  "the SPU in SLOT of thread T1 ended a turn, and maybe the thread"
  (declare (type (unsigned-byte 32) slot t1))
  (when (= (aref *spt-begun* t1) 0)
    (let ((cpu (spu-cpu slot)))
      (when (or (sched-host-mode-p) (/= (aref *spt-state* t1) spt-running) (/= (aref *spu-state* slot) spu-running)
                (logtest (isa.spu:spu-status cpu) isa.spu:+spu-waiting+)
                (>= (wrap 64 (- (isa.spu:spu-insn-count cpu) (aref *spt-from* t1))) spt-step-insns))
        (spt-begin t1))))
  nil)

(defun spt-first-steps ()
  "the deterministic scheduler: the SPUs of started groups that have not begun do, in step -> the most any ran"
  (let ((most 0) (left 1))
    (declare (type (unsigned-byte 64) most) (type (unsigned-byte 8) left))
    (loop
      (setq left 0)
      (dotimes (s spu-max)
        (when (and (= (aref *spu-state* s) spu-running) (= (aref *spu-owner* s) spu-owner-thread)
                   (= (aref *spt-begun* (aref *spu-tag* s)) 0))
          (setq left 1)
          (spu-run-slot s spt-step)))
      (when (= left 0) (return most))
      (setq most (+ most spt-step)))))

(defun spt-await-begun (t1 from)
  "the SPU in slot FROM, whose host thread runs this with no lock, is about to reach thread T1 of its group: it sleeps
   until that one has begun -> T when it may, NIL when it is to end its turn and try again (MFC-LATER-P). It may too
   when that thread ended or was stopped, and after SPT-BEGUN-USEC, which it says"
  (declare (type (unsigned-byte 32) t1 from))
  (let ((g (floor t1 spug-thr-max)) (end 0) (may t))
    (declare (type (unsigned-byte 64) end))
    (sched-lock-enter +sched-lc-unit-wake+)
    ;; it came to a wait itself, so it has begun: two that reach each other in their first turns both go on
    (when (= (aref *spt-begun* (aref *spu-tag* from)) 0) (spt-begin (aref *spu-tag* from)))
    (setq end (+ (clock-now) spt-begun-usec))
    (setf (aref *spug-awaited* g) (+ (aref *spug-awaited* g) 1))
    (loop
      (when (or (/= (aref *spt-begun* t1) 0) (/= (aref *spt-state* t1) spt-running)) (return))
      (when (or (/= *sched-stop* sched-stop-running) (= *sched-world-stop* 1)) (setq may nil) (return))
      (when (> (clock-now) end)
        (lib:say 1 "spu: thread " (hex (spt-id t1) 8) " has not begun after " (udec spt-begun-usec)
                 " us, and another of its group reaches it now")
        (return))
      (sched-lock-wait (unit-who from) 1000 +sched-lc-unit-wake+))
    (setf (aref *spug-awaited* g) (- (aref *spug-awaited* g) 1))
    (sched-lock-leave)
    may))

(defun spt-later-p (slot ea)
  "is a transfer of SLOT's SPU at EA one to another SPU of its group that has not begun, to be tried again?"
  (declare (type (unsigned-byte 32) slot ea))
  (if (< ea isa.spu::+mfc-spu-space+)
      nil
      (let ((t1 (spt-peer slot (floor (- ea isa.spu::+mfc-spu-space+) spt-space-stride))))
        (declare (type (unsigned-byte 32) t1))
        (and (/= t1 spt-max) (= (aref *spt-begun* t1) 0) (= (aref *spt-state* t1) spt-running)
             (not (spt-await-begun t1 slot))))))

(defun isa.spu::mfc-later-p (cpu cmd)
  "on host threads, a command that reaches an SPU of the group that has not begun: itself, or an element of its list"
  (declare (type isa.spu:spu cpu) (type (unsigned-byte 32) cmd))
  (when (and (/= *spt-unbegun* 0) (sched-host-mode-p) (= (host-sched-held) 0))
    (let ((slot (spu-slot-of cpu)))
      (declare (type (unsigned-byte 32) slot))
      (when (and (< slot spu-max) (= (aref *spu-owner* slot) spu-owner-thread))
        (if (and (logtest cmd 4) (< (logand cmd #xFF) #x80))
            ;; a list command (putl, putrl, getl): 8 bytes an element, its EA's low word the second (mfc-list)
            (let ((at (isa.spu:spu-mfc-eal cpu)))
              (declare (type (unsigned-byte 32) at))
              (dotimes (i (ash (isa.spu:spu-mfc-size cpu) -3) nil)
                (when (spt-later-p slot (isa.spu::mfc-arr-u32 (isa.spu:spu-ls cpu) (logand (+ at (* 8 i) 4) #x3FFFC)))
                  (return t))))
            (spt-later-p slot (isa.spu:spu-mfc-eal cpu)))))))

(defun isa.spu::mfc-spu-space (cpu get lsa ea size)
  (declare (type isa.spu:spu cpu) (type (unsigned-byte 32) lsa ea size))
  (let* ((off (- ea isa.spu::+mfc-spu-space+)) (at (mod off spt-space-stride))
         (t1 (spt-peer (spu-slot-of cpu) (floor off spt-space-stride)))
         (ls (<= (+ at size) spu-ls-size))
         (snr (cond ((or get (/= size 4)) 0) ((= at spt-space-snr1) 1) ((= at spt-space-snr2) 2) (t 0)))
         (slot (if (= t1 spt-max) spu-max (aref *spt-slot* t1))))
    (declare (type (unsigned-byte 32) off at t1 snr slot))
    (cond ((or (= t1 spt-max) (not (or ls (/= snr 0)))) 6)
          ((or (/= (aref *spt-state* t1) spt-running) (>= slot spu-max))
           (when get (return-from isa.spu::mfc-spu-space 6))
           (when (= *spt-late-said* 0)
             (setq *spt-late-said* 1)
             (lib:say 0 "spu: a transfer to EA " (hex ea 8) " from pc " (hex (isa.spu:spu-pc cpu) 5)
                      ": that thread of the group is on no SPU, so it goes nowhere (said once)"))
           0)
          (ls
           (spu-peer-copy cpu (spu-cpu slot) get lsa at size)
           (unless get (spu-far-wrote slot at size))
           0)
          (t
           (let ((v 0))
             (declare (type (unsigned-byte 32) v))
             ;; an sndsig's LSA is not checked before this: the word wraps at the local store's end
             (dotimes (i 4)
               (setq v (logior (wrap 32 (ash v 8))
                               (aref (isa.spu:spu-ls cpu) (logand (+ lsa i) (- spu-ls-size 1))))))
             (spt-signal-from-spu t1 (- snr 1) v (spu-slot-of cpu)))
           0))))

;;; ---- images ----------------------------------------------------------------------------------
;;;; sys_spu_image (16 bytes): type, entry point, segments, segment count.
;;;; A user image (type 0) is the game's: its segments in its memory, the
;;;; COPY ones reading its ELF where it is. sys_spu_image_import with
;;;; PROTECT makes a kernel image (type 1): LV2 copies the ELF and makes the
;;;; segments of the copy, in an object of id tag 0x22 (_sys_spu_image_import),
;;;; and the image holds only that id, in its entry point's place, the rest 0
;;;; (RPCS3's lv2/sys_spu.cpp, facts only): the game may reuse its ELF's
;;;; memory at once. The object: A the entry point, B the segments (the copy
;;;; after them, in one block), C their count. The copy is in guest memory
;;;; the game could write; LV2's is not, which is not modelled.
;;;; sys_spu_segment (24 bytes): type, LS address, size, then at 16 (a union
;;;; with a u64, 8-aligned) the guest address of a COPY or the word of a FILL.

(defun spu-elf-phdr (elf i)
  (declare (type (unsigned-byte 32) elf i))
  (+ elf (mem-read 32 (+ elf 28)) (* 32 i)))

(defun spu-elf-check (elf)
  "CELL_OK when ELF is an SPU executable whose program headers are LOAD or NOTE, else CELL_ENOEXEC"
  (declare (type (unsigned-byte 32) elf))
  (cond ((= (mem-read 32 elf) #x53434500) cell_enoexec)          ; "SCE\0": a SELF
        ((or (/= (mem-read 32 elf) #x7F454C46) (/= (mem-read 16 (+ elf 18)) #x17)
             (= (mem-read 16 (+ elf 44)) 0))
         cell_enoexec)
        (t (dotimes (i (mem-read 16 (+ elf 44)) cell_ok)
             (let ((type (mem-read 32 (spu-elf-phdr elf i))))
               (unless (or (= type 1) (= type 4)) (return cell_enoexec)))))))

(defun spu-elf-nsegs (elf)
  "the segments ELF's program headers give: a COPY for a LOAD's file bytes, a FILL for the rest
   of its memory, an INFO for a NOTE"
  (declare (type (unsigned-byte 32) elf))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (dotimes (i (mem-read 16 (+ elf 44)) n)
      (let* ((ph (spu-elf-phdr elf i)) (filesz (mem-read 32 (+ ph 16))) (memsz (mem-read 32 (+ ph 20))))
        (setq n (+ n (if (and (= (mem-read 32 ph) 1) (/= filesz memsz) (/= filesz 0)) 2 1)))))))

(defun spu-seg-put (s type ls size addr)
  "the segment at S: TYPE, LS address, SIZE, the COPY address or FILL word ADDR"
  (declare (type (unsigned-byte 32) s type ls size addr))
  (mem-write 32 s type) (mem-write 32 (+ s 4) ls) (mem-write 32 (+ s 8) size)
  (mem-write 32 (+ s 12) 0) (mem-write 64 (+ s 16) 0) (mem-write 32 (+ s 16) addr))

(defun spu-elf-fill (elf segs)
  "write ELF's segments at SEGS, their COPY addresses in the ELF at ELF -> how many"
  (declare (type (unsigned-byte 32) elf segs))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (dotimes (i (mem-read 16 (+ elf 44)) n)
      (let* ((ph (spu-elf-phdr elf i)) (off (mem-read 32 (+ ph 4))) (vaddr (mem-read 32 (+ ph 8)))
             (filesz (mem-read 32 (+ ph 16))) (memsz (mem-read 32 (+ ph 20))))
        (if (= (mem-read 32 ph) 1)
            (progn
              (unless (= filesz 0)
                (spu-seg-put (+ segs (* n spu-segment-size)) sys_spu_segment_type_copy vaddr filesz (wrap 32 (+ elf off)))
                (setq n (+ n 1)))
              (when (> memsz filesz)
                (spu-seg-put (+ segs (* n spu-segment-size)) sys_spu_segment_type_fill (wrap 32 (+ vaddr filesz))
                             (- memsz filesz) 0)
                (setq n (+ n 1))))
            (progn (spu-seg-put (+ segs (* n spu-segment-size)) sys_spu_segment_type_info 0 #x20 (wrap 32 (+ elf off #x14)))
                   (setq n (+ n 1))))))))

(defun spu-elf-size (elf)
  "the bytes of ELF its program headers reach: the largest offset + file size"
  (declare (type (unsigned-byte 32) elf))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (dotimes (i (mem-read 16 (+ elf 44)) n)
      (let ((ph (spu-elf-phdr elf i)))
        (setq n (max n (wrap 32 (+ (mem-read 32 (+ ph 4)) (mem-read 32 (+ ph 16))))))))))

(defhle "sysPrxForUser" "sys_spu_image_import" ((img u32) (src u32) (type u32))
  (cond ((and (/= type sys_spu_image_protect) (/= type sys_spu_image_direct)) cell_einval)
        ((/= (spu-elf-check src) cell_ok) cell_enoexec)
        ((= type sys_spu_image_protect) (call-lv2 "_sys_spu_image_import" cpu img src (spu-elf-size src) 0))
        (t (let* ((n (spu-elf-nsegs src)) (segs (hle-alloc (* n spu-segment-size) 16)))
             (if (= segs 0)
                 cell_enomem
                 (progn (spu-elf-fill src segs)
                        (mem-write 32 img sys_spu_image_type_user) (mem-write 32 (+ img 4) (mem-read 32 (+ src 24)))
                        (mem-write 32 (+ img 8) segs) (mem-write 32 (+ img 12) n)
                        cell_ok))))))

(defhle "sysPrxForUser" "sys_spu_image_close" ((img u32))
  (cond ((= (mem-read 32 img) sys_spu_image_type_user) (arena-free *sys-arena* (mem-read 32 (+ img 8))) cell_ok)
        ((= (mem-read 32 img) sys_spu_image_type_kernel) (call-lv2 "_sys_spu_image_close" cpu img))
        (t cell_einval)))

;; the kernel image IMG names: its object's slot, or OBJ-MAX (a user image, or an id that is gone)
(defun spu-kimage (img)
  (declare (type (unsigned-byte 32) img))
  (if (= (mem-read 32 img) sys_spu_image_type_kernel) (obj-find (mem-read 32 (+ img 4)) obj-spu-image) obj-max))

;; arg4: unused here (RPCS3 names it so)
(deflv2 157 "_sys_spu_image_import" ((img u32) (src u32) (size u32) (arg4 u32))
  (cond ((/= (spu-elf-check src) cell_ok) cell_enoexec)
        (t (let* ((n (spu-elf-nsegs src)) (block (hle-alloc (+ (* n spu-segment-size) size) 16)))
             (if (= block 0)
                 cell_enomem
                 (let ((slot (obj-new obj-spu-image 0)) (copy (+ block (* n spu-segment-size))))
                   (if (= slot obj-max)
                       (progn (arena-free *sys-arena* block) cell_eagain)
                       (progn (guest-copy copy src size)
                              (spu-elf-fill copy block)
                              (setf (aref *obj-a* slot) (mem-read 32 (+ src 24)) (aref *obj-b* slot) block
                                    (aref *obj-c* slot) n)
                              (mem-write 32 img sys_spu_image_type_kernel) (mem-write 32 (+ img 4) (obj-id slot))
                              (mem-write 32 (+ img 8) 0) (mem-write 32 (+ img 12) 0)
                              cell_ok))))))))

(deflv2 158 "_sys_spu_image_close" ((img u32))
  (let ((k (spu-kimage img)))
    (cond ((/= (mem-read 32 img) sys_spu_image_type_kernel) cell_einval)
          ((= k obj-max) cell_esrch)
          (t (arena-free *sys-arena* (aref *obj-b* k)) (obj-delete k) cell_ok))))

(deflv2 155 "_sys_spu_image_get_information" ((img u32) (entry u32) (nsegs u32))
  (let ((k (spu-kimage img)))
    (cond ((/= (mem-read 32 img) sys_spu_image_type_kernel) cell_einval)
          ((= k obj-max) cell_esrch)
          (t (mem-write 32 entry (aref *obj-a* k)) (mem-write 32 nsegs (aref *obj-c* k)) cell_ok))))

(deflv2 159 "_sys_spu_image_get_segments" ((img u32) (segs u32) (nseg s32))
  (let ((k (spu-kimage img)))
    (cond ((or (<= nseg 0) (> nseg #x20) (/= (mem-read 32 img) sys_spu_image_type_kernel)) cell_einval)
          ((= k obj-max) cell_esrch)
          (t (guest-copy segs (aref *obj-b* k) (* (min nseg (aref *obj-c* k)) spu-segment-size)) cell_ok))))

(defhle "sysPrxForUser" "sys_spu_elf_get_information" ((elf u32) (entry u32) (nseg u32))
  (cond ((/= (spu-elf-check elf) cell_ok) cell_enoexec)
        (t (mem-write 32 entry (mem-read 32 (+ elf 24))) (mem-write 32 nseg (spu-elf-nsegs elf)) cell_ok)))

(defhle "sysPrxForUser" "sys_spu_elf_get_segments" ((elf u32) (segs u32) (nseg s32))
  (cond ((/= (spu-elf-check elf) cell_ok) cell_enoexec)
        ((< nseg (spu-elf-nsegs elf)) cell_einval)
        (t (spu-elf-fill elf segs) cell_ok)))

(defun spu-segs-error (segs n)
  "CELL_OK when the N segments at SEGS are a valid user image's, as sys_spu_thread_initialize checks them"
  (declare (type (unsigned-byte 32) segs n))
  (let ((copy 0) (info 0))
    (declare (type (unsigned-byte 1) copy info))
    (dotimes (i n)
      (let* ((s (+ segs (* i spu-segment-size)))
             (type (mem-read 32 s)) (ls (mem-read 32 (+ s 4))) (size (mem-read 32 (+ s 8))))
        (cond ((= type sys_spu_segment_type_info)
               (when (or (> size 256) (= info 1)) (return-from spu-segs-error cell_einval))
               (setq info 1))
              ((or (= type sys_spu_segment_type_copy) (= type sys_spu_segment_type_fill))
               (when (= type sys_spu_segment_type_copy)
                 (when (/= (logand (mem-read 32 (+ s 16)) 3) 0) (return-from spu-segs-error cell_einval))
                 (setq copy 1))
               (when (or (= size 0) (/= (logand (logior ls size) 15) 0) (>= ls spu-ls-size) (> size spu-ls-size))
                 (return-from spu-segs-error cell_einval))
               (dotimes (j i)
                 (let* ((o (+ segs (* j spu-segment-size))) (ols (mem-read 32 (+ o 4))) (osize (mem-read 32 (+ o 8))))
                   (when (and (/= (mem-read 32 o) sys_spu_segment_type_info)
                              (> (+ ls size) ols) (> (+ ols osize) ls))
                     (return-from spu-segs-error cell_einval)))))
              (t (return-from spu-segs-error cell_einval)))))
    (if (= copy 1) cell_ok cell_einval)))

;; LV2 lets the SPU fetch its image itself: a loader of its own in the local store reads each COPY segment by DMA. An
;; executable says for each of its segments whether an SPU may read it (SPU_READ in its header's flags). From one that says
;; no, a PS3 of 4.92 starts the thread, which then never begins its program: it counts as running, has no exit status, and
;; its group ends when it is terminated (cause 4) (tests/lv2/sputrip.c).
(defconstant spu-barred-max 16)
(defconstant elf-spu-read #x00400000)      ; a program header's flag
(declaim (type (simple-array (unsigned-byte 32) (16)) *spu-barred-from* *spu-barred-last*)
         (type (unsigned-byte 32) *spu-barred-count*))
(defparameter *spu-barred-from* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
  "the executable's segments that no SPU may read: the first byte of each")
(defparameter *spu-barred-last* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0) "and the last")
(defparameter *spu-barred-count* 0)

(defun spu-bar-segment (from last)
  "the executable's bytes FROM to LAST are in a segment that no SPU may read (the loader's word)"
  (declare (type (unsigned-byte 32) from last))
  (if (< *spu-barred-count* spu-barred-max)
      (setf (aref *spu-barred-from* *spu-barred-count*) from (aref *spu-barred-last* *spu-barred-count*) last
            *spu-barred-count* (+ *spu-barred-count* 1))
      (lib:say 1 "spu: the segment at " (hex from 8) " that no SPU may read is not looked at: "
               (udec spu-barred-max) " are"))
  nil)

(defun spt-barred (t1)
  "the address of a byte of thread T1's image that no SPU may read, or 0"
  (declare (type (unsigned-byte 32) t1))
  (dotimes (i (aref *spt-nsegs* t1) 0)
    (let* ((s (+ (aref *spt-segs* t1) (* i spu-segment-size))) (from (mem-read 32 (+ s 16))) (size (mem-read 32 (+ s 8))))
      (when (= (mem-read 32 s) sys_spu_segment_type_copy)
        (dotimes (k *spu-barred-count*)
          (when (and (<= from (aref *spu-barred-last* k)) (> (+ from size) (aref *spu-barred-from* k)))
            (return-from spt-barred (max from (aref *spu-barred-from* k)))))))))

(defun spt-deploy (t1 slot)
  "thread T1's image into the cleared LS of SLOT"
  (declare (type (unsigned-byte 32) t1 slot))
  (let ((segs (aref *spt-segs* t1)))
    (dotimes (i (aref *spt-nsegs* t1))
      (let* ((s (+ segs (* i spu-segment-size))) (type (mem-read 32 s))
             (ls (mem-read 32 (+ s 4))) (size (min (mem-read 32 (+ s 8)) (- spu-ls-size ls)))
             (addr (mem-read 32 (+ s 16))))
        (cond ((= type sys_spu_segment_type_copy) (spu-ls-from-mem slot ls addr size))
              ((= type sys_spu_segment_type_fill)
               (dotimes (k (floor size 4)) (spu-ls-put32 slot (+ ls (* 4 k)) addr))))))))

;;; ---- running the threads ---------------------------------------------------------------------

(defun spug-launch (g)
  "the threads of running group G onto SPUs of the pool, when there is one for each -> T when they run"
  (declare (type (unsigned-byte 32) g))
  (let ((free 0) (want 0))
    (declare (type (unsigned-byte 32) free want))
    (dotimes (s spu-max) (when (= (aref *spu-state* s) spu-free) (setq free (+ free 1))))
    (dotimes (i (aref *spug-num* g))
      (when (= (aref *spt-state* (+ (* g spug-thr-max) i)) spt-ready) (setq want (+ want 1))))
    (when (or (= want 0) (< free want)) (return-from spug-launch nil))
    (dotimes (i (aref *spug-num* g))
      (let ((t1 (+ (* g spug-thr-max) i)))
        (when (= (aref *spt-state* t1) spt-ready)
          (let ((slot (spu-alloc spu-owner-thread t1)) (barred (spt-barred t1)))
            (when (= barred 0) (spt-deploy t1 slot))
            (dotimes (r 4)
              (spu-set-reg slot (+ r 3) (ash (aref *spt-args* (+ (* t1 4) r)) 64)))
            (setf (aref *spt-state* t1) spt-running (aref *spt-slot* t1) slot (aref *spt-begun* t1) 0
                  (aref *spt-from* t1) (isa.spu:spu-insn-count (spu-cpu slot)))
            (setq *spt-unbegun* (+ *spt-unbegun* 1))
            (spt-sent-put t1)
            (lib:say 2 "spu: thread " (hex (spt-id t1) 8) " of group " (hex (spug-id g) 8) " starts on SPU "
                     (udec slot) " at " (hex (aref *spt-entry* t1) 5))
            (if (= barred 0)
                (spu-go slot (aref *spt-entry* t1))
                (progn
                  (lib:say 0 "spu: thread " (hex (spt-id t1) 8) " never begins its program: its image at "
                           (hex barred 8) " is in a segment of the executable that no SPU may read")
                  (spt-begin t1)))))))
    t))

(defun spt-spuq-find (t1 spuq-num)
  "the event queue id bound to SPUQ-NUM on thread T1, or 0"
  (declare (type (unsigned-byte 32) t1 spuq-num))
  (dotimes (k spu-bind-max 0)
    (let ((idx (+ (* t1 spu-bind-max) k)))
      (when (and (/= (aref *spt-spuq-eq* idx) 0) (= (aref *spt-spuq-num* idx) spuq-num))
        (return (aref *spt-spuq-eq* idx))))))

(defun spt-spuq-deliver (t1 slot q)
  "pop one event from queue slot Q into SPU thread T1's In_Mbox and resume SLOT"
  (declare (type (unsigned-byte 32) t1 slot q))
  (let* ((cpu (spu-cpu slot))
         (e (eq-entry q 0))
         (d1 (ldb (byte 32 0) (guest-ref sys-event data1 e)))
         (d2 (ldb (byte 32 0) (guest-ref sys-event data2 e)))
         (d3 (ldb (byte 32 0) (guest-ref sys-event data3 e))))
    (eq-pop q)
    (isa.spu:spu-write-in-mbox cpu cell_ok)
    (isa.spu:spu-write-in-mbox cpu d1)
    (isa.spu:spu-write-in-mbox cpu d2)
    (isa.spu:spu-write-in-mbox cpu d3)
    (setf (aref *spt-wait-eq* t1) 0)
    (spu-go slot (isa.spu:spu-pc cpu)))
  nil)

(defun sputhr-dispatch ()
  "end the threads whose SPU was in a turn when they ended, now that it is not, wake SPU threads
   whose bound event queue received an event, then start the groups waiting for SPUs"
  (dotimes (t1 spt-max)
    (when (and (= (aref *spt-state* t1) spt-stopping) (= (aref *unit-running* (aref *spt-slot* t1)) 0))
      (spt-release t1))
    (let ((wq (aref *spt-wait-eq* t1)) (slot (aref *spt-slot* t1)))
      (when (and (> wq 0) (= (aref *spt-state* t1) spt-running) (< slot spu-max) (= (aref *unit-running* slot) 0))
        (let ((q (- wq 1)))
          (cond ((/= (aref *obj-kind* q) obj-equeue)
                 (isa.spu:spu-write-in-mbox (spu-cpu slot) cell_ecanceled)
                 (setf (aref *spt-wait-eq* t1) 0)
                 (spu-go slot (isa.spu:spu-pc (spu-cpu slot))))
                ((> (eq-count q) 0)
                 (spt-spuq-deliver t1 slot q)))))))
  (dotimes (g spug-max)
    (when (= (aref *spug-state* g) spug-running) (spug-launch g))))

(defun spug-ended (g)
  "every thread of group G ended: it is initialized again, and its joiner learns why"
  (declare (type (unsigned-byte 32) g))
  (setf (aref *spug-state* g) spug-initialized)
  (when (= (aref *spug-join* g) 0) (setf (aref *spug-join* g) sys_spu_thread_group_join_all_threads_exit))
  (dotimes (i (aref *spug-num* g))
    (let ((t1 (+ (* g spug-thr-max) i)))
      (when (= (aref *spt-state* t1) spt-ended) (setf (aref *spt-state* t1) spt-ready))))
  (lib:say 2 "spu: group " (hex (spug-id g) 8) " ends, cause " (udec (aref *spug-join* g)) " status "
           (hex (aref *spug-status* g) 8))
  (let ((w (sched-waiter wait-spu-group g 1)))
    (when (< w ppu-thread-max)
      (let ((cause (aref *thr-warg0* w)) (status (aref *thr-warg1* w)))
        (unless (= cause 0) (mem-write 32 cause (aref *spug-join* g)))
        (unless (= status 0) (mem-write 32 status (aref *spug-status* g)))
        (setf (aref *spug-join* g) 0)
        (sched-wake w (if (or (= cause 0) (= status 0)) cell_efault cell_ok))))))

(defun spt-release (t1)
  "thread T1 has ended and its SPU runs no turn: the SPU given back, the group's count down"
  (declare (type (unsigned-byte 32) t1))
  (when (= (aref *spt-begun* t1) 0) (spt-begin t1))    ; stopped before its first turn
  (let ((g (floor t1 spug-thr-max)) (slot (aref *spt-slot* t1)))
    (when (< slot spu-max) (spu-release slot))
    (setf (aref *spt-state* t1) spt-ended (aref *spt-slot* t1) spu-max (aref *spt-wait-eq* t1) 0
          (aref *spug-running* g) (- (aref *spug-running* g) 1))
    (when (= (aref *spug-running* g) 0) (spug-ended g))))

(defun spt-end (t1)
  "thread T1 ends: at once, or, when its SPU runs a turn on its host thread now, parked until
   the turn is over (SPUTHR-DISPATCH)"
  (declare (type (unsigned-byte 32) t1))
  (let ((slot (aref *spt-slot* t1)))
    (when (or (= (aref *spt-state* t1) spt-running) (= (aref *spt-state* t1) spt-ready))
      (if (and (< slot spu-max) (= (aref *unit-running* slot) 1))
          (progn (spu-park slot) (setf (aref *spt-state* t1) spt-stopping))
          (spt-release t1)))))

(defun spug-stop (g join status)
  "end every thread of running group G (an exit or a termination): JOIN its joiner's cause, STATUS its status"
  (declare (type (unsigned-byte 32) g join status))
  (setf (aref *spug-join* g) join (aref *spug-status* g) status)
  (dotimes (i (aref *spug-num* g))
    (let ((t1 (+ (* g spug-thr-max) i)))
      (when (and (= (aref *spug-state* g) spug-running)
                 (or (= (aref *spt-state* t1) spt-running) (= (aref *spt-state* t1) spt-ready)))
        (spt-end t1)))))

(defun spt-out-word (cpu)
  "the word in SPU_WrOutMbox, taken, or 0 when it is empty"
  (declare (type isa.spu:spu cpu))
  (if (= (isa.spu:spu-out-mbox-count cpu) 1)
      (progn (setf (isa.spu:spu-out-mbox-count cpu) 0) (isa.spu:spu-out-mbox cpu))
      0))

(defun spt-exception (t1 g cpu cause data3)
  "thread T1 of group G stopped on an exception, CAUSE (the head of this file): it stays stopped, and the group's
   EXCEPTION event, DATA3 its third word, goes to its queue when one is connected"
  (declare (type (unsigned-byte 32) t1 g cause data3) (type isa.spu:spu cpu))
  (let ((q (obj-find (aref *spug-eq-exception* g) obj-equeue)) (pc (isa.spu:spu-pc cpu)))
    (if (= q obj-max)
        (lib:say 1 "spu: thread " (hex (spt-id t1) 8) " stopped on an exception, cause " (hex cause 4) ", next pc "
                 (hex pc 5) "; group " (hex (spug-id g) 8) " has no queue on its EXCEPTION event, the thread stays stopped")
        (let ((r (eq-send q sys_spu_thread_group_event_exception_key (logior (ash (spug-id g) 32) (spt-id t1))
                          (logior (ash pc 32) cause) data3)))
          (if (= r cell_ok)
              (lib:say 2 "spu: thread " (hex (spt-id t1) 8) " stopped on an exception, cause " (hex cause 4)
                       ", next pc " (hex pc 5) "; the EXCEPTION event sent")
              (lib:say 1 "spu: thread " (hex (spt-id t1) 8) " stopped on an exception, cause " (hex cause 4)
                       ", next pc " (hex pc 5) "; the EXCEPTION event was not sent (" (hex r 8) ")"))))))

(defun sputhr-spu-stop (slot halted)
  "the SPU of a thread stopped (HALTED 0) or halted (1)"
  (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 1) halted))
  (let* ((t1 (aref *spu-tag* slot)) (g (floor t1 spug-thr-max)) (cpu (spu-cpu slot))
         (code (isa.spu:spu-stop-code cpu)))
    (cond ((/= (aref *spt-state* t1) spt-running) nil)      ; its group ended it during the turn
          ((and (= halted 1) (logtest (isa.spu:spu-status cpu) isa.spu:+spu-invalid+))
           (spt-exception t1 g cpu spt-exception-invalid 0))
          ((and (= halted 1) (= (isa.spu:spu-mfc-error cpu) 0))
           (spt-exception t1 g cpu spt-exception-halt 0))
          ((= halted 1)
           (lib:say 1 "spu: thread " (hex (spt-id t1) 8) " of group " (hex (spug-id g) 8) " halted on MFC error "
                    (hex (isa.spu:spu-mfc-error cpu) 4) ", whose EXCEPTION event's cause no console gave yet; the thread ends")
           (spt-end t1))
          ((= code #x3FFF) (spt-exception t1 g cpu spt-exception-stop 0))
          ((= code #x100) (spu-go slot (isa.spu:spu-pc cpu)))
          ((= code #x101)
           (let ((status (spt-out-word cpu)))
             (lib:say 2 "spu: thread " (hex (spt-id t1) 8) " exits its group with " (hex status 8))
             (spug-stop g sys_spu_thread_group_join_group_exit status)))
          ((= code #x102)
           (setf (aref *spt-exit* t1) (spt-out-word cpu) (aref *spt-exited* t1) 1)
           (lib:say 2 "spu: thread " (hex (spt-id t1) 8) " exits with " (hex (aref *spt-exit* t1) 8))
           (spt-end t1))
          ((or (= code #x110) (= code #x111))
           (let* ((spuq-num (spt-out-word cpu))
                  (qid (spt-spuq-find t1 spuq-num))
                  (q (if (= qid 0) obj-max (obj-find qid obj-equeue))))
             (cond ((= q obj-max)
                    (isa.spu:spu-write-in-mbox cpu cell_einval)
                    (spu-go slot (isa.spu:spu-pc cpu)))
                   ((> (eq-count q) 0)
                    (spt-spuq-deliver t1 slot q))
                   ((= code #x111)
                    (isa.spu:spu-write-in-mbox cpu cell_ebusy)
                    (spu-go slot (isa.spu:spu-pc cpu)))
                   (t
                    (setf (aref *spt-wait-eq* t1) (+ q 1))))))
          (t (spt-exception t1 g cpu spt-exception-signal code)))))

(defun sputhr-spu-events (slot)
  "what the SPU of a thread asked through SPU_WrOutIntrMbox (the head of this file)"
  (declare (type (unsigned-byte 32) slot))
  (spt-sent-put (aref *spu-tag* slot))           ; what the PPU sent while the SPU's code ran
  (let ((cpu (spu-cpu slot)))
    (when (and (= (isa.spu:spu-out-intr-mbox-count cpu) 1) (= (aref *spt-state* (aref *spu-tag* slot)) spt-running))
      (let* ((t1 (aref *spu-tag* slot)) (v (isa.spu:spu-out-intr-mbox cpu)) (code (ash v -24))
             (data (spt-out-word cpu)) (port (logand code 63)))
        (setf (isa.spu:spu-out-intr-mbox-count cpu) 0)
        (cond ((< code 128)
               (let* ((queue (aref *spt-port* (+ (* t1 spu-port-max) port))) (q (obj-find queue obj-equeue))
                      (r (if (= q obj-max)
                             cell_enotconn
                             (eq-send q sys_spu_thread_event_user_key (spt-id t1)
                                      (logior (ash port 32) (logand v #xFFFFFF)) data))))
                 (when (< code 64) (isa.spu:spu-write-in-mbox cpu r))
                 ;; a full queue answers EBUSY, which the thread's code handles; anything else is said
                 (unless (= r cell_ok)
                   (if (= r cell_ebusy)
                       (lib:say 2 "spu: thread " (hex (spt-id t1) 8) ": SPU port " (udec port) "'s queue is full (EBUSY)")
                       (lib:say 1 "spu: thread " (hex (spt-id t1) 8) ": the event of SPU port " (udec port)
                                " was not sent (" (hex r 8) ")")))))
              ((or (= code 128) (= code 192))
               (let ((r (if (< (logand v #xFFFFFF) 64)
                            (call-lv2 "sys_event_flag_set" (thr-cpu 0) data (ash 1 (logand v #xFFFFFF)))
                            cell_einval)))
                 (when (= code 128) (isa.spu:spu-write-in-mbox cpu r))))
              (t (lib:say 1 "spu: thread " (hex (spt-id t1) 8) " wrote " (hex v 8)
                          " to SPU_WrOutIntrMbox, a request LV2 does not have")))
        (spu-wake slot)))))

;;; ---- the syscalls ----------------------------------------------------------------------------

(defun spug-cooperative-p (type)
  (declare (type u32 type))
  (or (= type spug-cooperate) (= type (logior spug-cooperate 4))
      (= type (logior spug-cooperate 2)) (= type (logior spug-cooperate 6))))

(defun spug-system-type-p (type)
  (declare (type u32 type))
  (case type
    ((#x02 #x06 #x0A #x102 #x106 #x10A #x202 #x206 #x20A #x902 #x906 #xA02 #xA06 #xC02 #xC06) t)
    (otherwise nil)))

;; [RPCS3] lv2/sys_spu.cpp. One cooperative group can share one of its SPUs
;; with the system. It needs at least one other thread and has fixed priority 15.
;; Root processes may also create system SPU thread group types (0x02..0xC06) and
;; use priorities 0..15.
;; attr: nsize, name, type and, when bit 2 is set, a memory container's id.
(deflv2 "sys_spu_thread_group_create" ; id num prio attr
  (let ((type (mem-read 32 (+ attr 8))) (g spug-max)
        (min-prio (if (process-root-p) 0 16)))
    (declare (type (unsigned-byte 32) g) (type (signed-byte 32) min-prio))
    (cond ((or (= id 0) (= attr 0)) (return-from hle cell_efault))
          ((or (> (mem-read 32 attr) #x80) (= num 0) (> num spug-thr-max)) (return-from hle cell_einval))
          ((spug-cooperative-p type)
           (when (and (or (= type #x22) (= type #x26)) (not (process-root-p)))
             (return-from hle cell_eperm))
           (when (< num 2) (return-from hle cell_einval))
           (dotimes (i spug-max)
             (when (and (/= (aref *spug-state* i) spug-free) (spug-cooperative-p (aref *spug-type* i)))
               (return-from hle cell_ebusy))))
          ((spug-system-type-p type)
           (when (not (process-root-p)) (return-from hle cell_eperm))
           (when (and (logtest type #x700) (> num 1)) (return-from hle cell_einval))
           (when (and (not (logtest type #x08)) (or (< prio min-prio) (> prio 255)))
             (return-from hle cell_einval)))
          ((not (or (= type 0) (= type 4) (= type #x18)))
           (lib:say 1 "spu: sys_spu_thread_group_create of type " (hex type 8)
                    ": only types 0, 4, 0x18, 0x20, 0x24 and root system types are modelled, refused")
           (return-from hle cell_einval))
          ((and (/= type #x18) (or (< prio min-prio) (> prio 255))) (return-from hle cell_einval)))
    (dotimes (i spug-max)
      (when (and (= g spug-max) (= (aref *spug-state* i) spug-free)) (setq g i)))
    (when (= g spug-max) (return-from hle cell_eagain))
    (setf (aref *spug-state* g) spug-not-initialized (aref *spug-num* g) num (aref *spug-init* g) 0
          (aref *spug-running* g) 0 (aref *spug-prio* g) (if (spug-cooperative-p type) 15 (wrap 32 prio))
          (aref *spug-type* g) type (aref *spug-eq-system* g) 0 (aref *spug-victims* g) 0
          (aref *spug-join* g) 0 (aref *spug-status* g) 0 (aref *spug-eq-run* g) 0 (aref *spug-eq-exception* g) 0)
    (dotimes (i spug-thr-max)
      (let ((t1 (+ (* g spug-thr-max) i)))
        (setf (aref *spt-state* t1) spt-none (aref *spt-slot* t1) spu-max (aref *spt-wait-eq* t1) 0)
        (spt-sent-clear t1)
        (dotimes (p spu-port-max) (setf (aref *spt-port* (+ (* t1 spu-port-max) p)) 0))
        (dotimes (k spu-bind-max) (setf (aref *spt-spuq-num* (+ (* t1 spu-bind-max) k)) 0
                                        (aref *spt-spuq-eq* (+ (* t1 spu-bind-max) k)) 0))))
    (mem-write 32 id (spug-id g))
    cell_ok))

(deflv2 250 "sys_spu_thread_group_set_cooperative_victims" ((id u32) (mask u32))
  (let ((g (spug-find id)))
    (cond ((= g spug-max) cell_esrch)
          ((not (spug-cooperative-p (aref *spug-type* g))) cell_einval)
          ((>= mask (ash 1 (aref *spug-num* g))) cell_einval)
          (t (setf (aref *spug-victims* g) mask) cell_ok))))

(deflv2 "sys_spu_thread_group_destroy" ; id
  (let ((g (spug-find id)))
    (cond ((= g spug-max) cell_esrch)
          ((= (aref *spug-state* g) spug-running) cell_ebusy)
          (t (dotimes (i spug-thr-max)
               (let ((t1 (+ (* g spug-thr-max) i)))
                 (unless (= (aref *spt-segs* t1) 0) (arena-free *sys-arena* (aref *spt-segs* t1)))
                 (setf (aref *spt-state* t1) spt-none (aref *spt-segs* t1) 0)))
             (setf (aref *spug-state* g) spug-free)
             cell_ok))))

;; attr: name, name_len, option; arg: four u64; img: a user image
(deflv2 "sys_spu_thread_initialize" ; thread group spu-num img attr arg
  (let ((g (spug-find group)))
    (cond ((>= spu-num spug-thr-max) cell_einval)
          ((= attr 0) cell_efault)
          ((> (mem-read 32 (+ attr 4)) #x80) cell_einval)
          ((= arg 0) cell_efault)
          ((/= (logand (mem-read 32 (+ attr 8)) (lognot sys_spu_thread_option_mask)) 0) cell_einval)
          ((= img 0) cell_efault)
          ((= (mem-read 32 img) sys_spu_image_type_kernel)
           (if (= (spu-kimage img) obj-max) cell_esrch (spt-initialize thread g spu-num img arg)))
          ((/= (mem-read 32 img) sys_spu_image_type_user) cell_einval)
          ((or (> (mem-read 32 (+ img 4)) #x3FFFC) (< (sext 32 (mem-read 32 (+ img 12))) 1)
               (> (mem-read 32 (+ img 12)) #x20))
           cell_einval)
          ((/= (spu-segs-error (mem-read 32 (+ img 8)) (mem-read 32 (+ img 12))) cell_ok) cell_einval)
          (t (spt-initialize thread g spu-num img arg)))))

(defun spt-initialize (thread g spu-num img arg)
  "sys_spu_thread_initialize past its checks of the attribute, the arguments and image IMG (its kernel
   image's segments taken as LV2 made them)"
  (declare (type (unsigned-byte 32) thread g spu-num img arg))
  (let* ((k (spu-kimage img))
         (entry (if (= k obj-max) (mem-read 32 (+ img 4)) (aref *obj-a* k)))
         (src (if (= k obj-max) (mem-read 32 (+ img 8)) (aref *obj-b* k)))
         (n (if (= k obj-max) (mem-read 32 (+ img 12)) (aref *obj-c* k))))
    (declare (type (unsigned-byte 32) entry src n))
    (cond ((= g spug-max) cell_esrch)
          ((/= (aref *spug-state* g) spug-not-initialized) cell_ebusy)
          ((dotimes (i (aref *spug-init* g) nil)
             (when (= (aref *spt-spunum* (+ (* g spug-thr-max) i)) spu-num) (return t)))
           cell_ebusy)
          (t (let* ((i (aref *spug-init* g)) (t1 (+ (* g spug-thr-max) i)) (segs (hle-alloc (* n spu-segment-size) 16)))
               (if (= segs 0)
                   cell_enomem
                   (progn
                     (guest-copy segs src (* n spu-segment-size))
                     (setf (aref *spt-state* t1) spt-ready (aref *spt-slot* t1) spu-max (aref *spt-spunum* t1) spu-num
                           (aref *spt-entry* t1) entry (aref *spt-segs* t1) segs
                           (aref *spt-nsegs* t1) n (aref *spt-exit* t1) 0)
                     (dotimes (r 4) (setf (aref *spt-args* (+ (* t1 4) r)) (mem-read 64 (+ arg (* 8 r)))))
                     (setf (aref *spug-init* g) (+ i 1))
                     (when (= (+ i 1) (aref *spug-num* g)) (setf (aref *spug-state* g) spug-initialized))
                     (mem-write 32 thread (spt-id t1))
                     cell_ok)))))))

(deflv2 "sys_spu_thread_group_start" ; id
  (let ((g (spug-find id)))
    (cond ((= g spug-max) cell_esrch)
          ((/= (aref *spug-state* g) spug-initialized) cell_estat)
          (t (setf (aref *spug-state* g) spug-running (aref *spug-join* g) 0 (aref *spug-status* g) 0
                   (aref *spug-running* g) (aref *spug-num* g))
             (dotimes (i (aref *spug-num* g)) (setf (aref *spt-exited* (+ (* g spug-thr-max) i)) 0))
             (let ((q (obj-find (aref *spug-eq-run* g) obj-equeue)))
               (unless (= q obj-max) (eq-send q sys_spu_thread_group_event_run_key id 0 0)))
             (unless (spug-launch g)
               (lib:say 1 "spu: group " (hex id 8) " of " (udec (aref *spug-num* g))
                        " threads waits for that many SPUs of the pool"))
             cell_ok))))

(deflv2 "sys_spu_thread_group_terminate" ; id value
  (let ((g (spug-find id)))
    (cond ((= g spug-max) cell_esrch)
          ((/= (aref *spug-state* g) spug-running) cell_estat)
          (t (spug-stop g sys_spu_thread_group_join_terminated (wrap 32 value)) cell_ok))))

(deflv2 "sys_spu_thread_group_join" ; id cause status
  (let ((g (spug-find id)))
    (cond ((= g spug-max) cell_esrch)
          ((= (aref *spug-state* g) spug-not-initialized) cell_estat)
          ((> (sched-waiters wait-spu-group g) 0) cell_ebusy)
          ((and (/= (aref *spug-join* g) 0) (= (aref *spug-state* g) spug-initialized))
           (unless (= cause 0) (mem-write 32 cause (aref *spug-join* g)))
           (unless (= status 0) (mem-write 32 status (aref *spug-status* g)))
           (setf (aref *spug-join* g) 0)
           (if (or (= cause 0) (= status 0)) cell_efault cell_ok))
          (t (sched-block *thr-current* wait-spu-group g 0)
             (setf (aref *thr-warg0* *thr-current*) cause (aref *thr-warg1* *thr-current*) status)
             cell_ok))))

(deflv2 "sys_spu_thread_get_exit_status" ; id status
  (let ((t1 (spt-find id)))
    (cond ((= t1 spt-max) cell_esrch)
          ((= (aref *spt-exited* t1) 0) cell_estat)
          ((= status 0) cell_efault)
          (t (mem-write 32 status (aref *spt-exit* t1)) cell_ok))))

(deflv2 185 "sys_spu_thread_group_connect_event" ((id u32) (eq u32) (et u32))
  (let ((g (spug-find id)) (q (obj-find eq obj-equeue)))
    (cond ((= g spug-max) cell_esrch)
          ((= q obj-max) cell_esrch)
          ((= et sys_spu_thread_group_event_run)
           (if (/= (aref *spug-eq-run* g) 0) cell_ebusy (progn (setf (aref *spug-eq-run* g) eq) cell_ok)))
          ((= et sys_spu_thread_group_event_exception)
           (if (/= (aref *spug-eq-exception* g) 0)
               cell_ebusy
               (progn (setf (aref *spug-eq-exception* g) eq) cell_ok)))
          ((= et sys_spu_thread_group_event_system_module)
           (cond ((not (spug-cooperative-p (aref *spug-type* g))) cell_einval)
                 ((/= (aref *spug-eq-system* g) 0) cell_ebusy)
                 (t (setf (aref *spug-eq-system* g) eq) cell_ok)))
          (t cell_einval))))

(deflv2 186 "sys_spu_thread_group_disconnect_event" ((id u32) (et u32))
  (let ((g (spug-find id)))
    (cond ((= g spug-max) cell_esrch)
          ((= et sys_spu_thread_group_event_run)
           (if (= (aref *spug-eq-run* g) 0) cell_enotconn (progn (setf (aref *spug-eq-run* g) 0) cell_ok)))
          ((= et sys_spu_thread_group_event_exception)
           (if (= (aref *spug-eq-exception* g) 0)
               cell_enotconn
               (progn (setf (aref *spug-eq-exception* g) 0) cell_ok)))
          ((= et sys_spu_thread_group_event_system_module)
           (if (= (aref *spug-eq-system* g) 0)
               cell_enotconn
               (progn (setf (aref *spug-eq-system* g) 0) cell_ok)))
          (t cell_einval))))

(deflv2 191 "sys_spu_thread_connect_event" ((id u32) (eq u32) (et u32) (spup u32))
  (let ((t1 (spt-find id)) (q (obj-find eq obj-equeue)))
    (cond ((or (= t1 spt-max) (= q obj-max)) cell_esrch)
          ((/= et sys_spu_thread_event_user)
           (lib:say 1 "spu: sys_spu_thread_connect_event of type " (udec et) ": only USER (1) is modelled, refused")
           cell_einval)
          ((>= spup spu-port-max) cell_einval)
          ((/= (aref *spt-port* (+ (* t1 spu-port-max) spup)) 0) cell_eisconn)
          (t (setf (aref *spt-port* (+ (* t1 spu-port-max) spup)) eq) cell_ok))))

(deflv2 192 "sys_spu_thread_disconnect_event" ((id u32) (et u32) (spup u32))
  (let ((t1 (spt-find id)))
    (cond ((= t1 spt-max) cell_esrch)
          ((or (/= et sys_spu_thread_event_user) (>= spup spu-port-max)) cell_einval)
          ((= (aref *spt-port* (+ (* t1 spu-port-max) spup)) 0) cell_enotconn)
          (t (setf (aref *spt-port* (+ (* t1 spu-port-max) spup)) 0) cell_ok))))

(deflv2 "sys_spu_thread_write_spu_mb" ; id value
  (let ((t1 (spt-find id)))
    (cond ((= t1 spt-max) cell_esrch)
          (t (spt-mb-keep t1 value) (spt-sent-put t1) cell_ok))))

(deflv2 "sys_spu_thread_write_snr" ; id number value
  (let ((t1 (spt-find id)))
    (cond ((> number 1) cell_einval)
          ((= t1 spt-max) cell_esrch)
          (t (ll-note-signal t1 number value spu-max) (spt-snr-keep t1 number value) (spt-sent-put t1) cell_ok))))

;; value: bit 0 signal notification register 1 in OR mode, bit 1 register 2
(deflv2 187 "sys_spu_thread_set_spu_cfg" ((id u32) (value u64))
  (let ((t1 (spt-find id)))
    (cond ((> value 3) cell_einval)
          ((= t1 spt-max) cell_esrch)
          (t (setf (aref *spt-snr-cfg* t1) value) cell_ok))))

(deflv2 188 "sys_spu_thread_get_spu_cfg" ((id u32) (value u32))
  (let ((t1 (spt-find id)))
    (cond ((= t1 spt-max) cell_esrch)
          ((= value 0) cell_efault)
          (t (mem-write 64 value (aref *spt-snr-cfg* t1)) cell_ok))))

;; A thread's local store from the PPU ([RPCS3] lv2/sys_spu.cpp, facts only): TYPE is the value's size, 1, 2, 4 or
;; 8 bytes, at an LS address that is a multiple of it; the group has to be running. A thread of a running group that
;; holds no SPU (it waits for one, or it ended) has no local store here: said, and CELL_ESTAT.
(defun spt-ls-check (write id lsa type)
  "what sys_spu_thread_write_ls (WRITE 1) and _read_ls (0) refuse -> the error, or CELL_OK with the thread on an SPU"
  (declare (type (unsigned-byte 32) write id lsa type))
  (let ((t1 (spt-find id)))
    (cond ((or (>= lsa spu-ls-size) (not (or (= type 1) (= type 2) (= type 4) (= type 8)))
               (/= (logand lsa (- type 1)) 0))
           cell_einval)
          ((= t1 spt-max) cell_esrch)
          ((/= (aref *spug-state* (floor t1 spug-thr-max)) spug-running) cell_estat)
          ((>= (aref *spt-slot* t1) spu-max)
           (let ((ended (= (aref *spt-state* t1) spt-ended)))
             (cond ((and (= write 1) ended)
                    (lib:say 0 "lv2: sys_spu_thread_write_ls: thread " (hex id 8) " of a running group holds no SPU"
                             " (it ended), and its local store is kept only on one: CELL_ESTAT"))
                   ((= write 1)
                    (lib:say 0 "lv2: sys_spu_thread_write_ls: thread " (hex id 8) " of a running group holds no SPU"
                             " (it waits for one), and its local store is kept only on one: CELL_ESTAT"))
                   (ended
                    (lib:say 0 "lv2: sys_spu_thread_read_ls: thread " (hex id 8) " of a running group holds no SPU"
                             " (it ended), and its local store is kept only on one: CELL_ESTAT"))
                   (t
                    (lib:say 0 "lv2: sys_spu_thread_read_ls: thread " (hex id 8) " of a running group holds no SPU"
                             " (it waits for one), and its local store is kept only on one: CELL_ESTAT"))))
           cell_estat)
          (t cell_ok))))

(deflv2 181 "sys_spu_thread_write_ls" ((id u32) (lsa u32) (value u64) (type u32))
  (let ((e (spt-ls-check 1 id lsa type)))
    (if (= e cell_ok)
        (let ((slot (aref *spt-slot* (spt-find id))))
          ;; the host mode: a store under a turn of the SPU's own host thread would change code that thread
          ;; runs; the call is made again once the turn is over, as what the PPU sends a thread waits for it
          (if (= (aref *unit-running* slot) 1)
              (hle-retry cpu id)
              (progn (isa.spu:spu-ls-store (spu-cpu slot) lsa type value)
                     (spu-ls-changed slot lsa type)
                     cell_ok)))
        e)))

(deflv2 182 "sys_spu_thread_read_ls" ((id u32) (lsa u32) (value u32) (type u32))
  (let ((e (spt-ls-check 0 id lsa type)))
    (cond ((/= e cell_ok) e)
          ((= value 0) cell_efault)
          (t (mem-write 64 value (ldb (byte 64 0) (isa.spu:spu-ls-load (spu-cpu (aref *spt-slot* (spt-find id))) lsa type)))
             cell_ok))))

(deflv2 166 "sys_spu_thread_set_argument" ((id u32) (arg u32))
  (let ((t1 (spt-find id)))
    (cond ((= t1 spt-max) cell_esrch)
          ((= arg 0) cell_efault)
          (t (dotimes (r 4) (setf (aref *spt-args* (+ (* t1 4) r)) (mem-read 64 (+ arg (* 8 r)))))
             cell_ok))))

(deflv2 174 "sys_spu_thread_group_suspend" ((id u32))
  (if (= (spug-find id) spug-max) cell_esrch cell_ok))

(deflv2 175 "sys_spu_thread_group_resume" ((id u32))
  (if (= (spug-find id) spug-max) cell_esrch cell_ok))

(deflv2 176 "sys_spu_thread_group_yield" ((id u32))
  (if (= (spug-find id) spug-max) cell_esrch cell_ok))

(deflv2 179 "sys_spu_thread_group_set_priority" ((id u32) (prio s32))
  (let ((g (spug-find id))
        (min-prio (if (process-root-p) 0 16)))
    (declare (type (unsigned-byte 32) g) (type (signed-byte 32) min-prio))
    (cond ((= g spug-max) cell_esrch)
          ((or (< prio min-prio) (> prio 255) (spug-cooperative-p (aref *spug-type* g))) cell_einval)
          (t (setf (aref *spug-prio* g) (wrap 32 prio)) cell_ok))))

(deflv2 180 "sys_spu_thread_group_get_priority" ((id u32) (prio u32))
  (let ((g (spug-find id)))
    (cond ((= g spug-max) cell_esrch)
          ((= prio 0) cell_efault)
          (t (mem-write 32 prio (aref *spug-prio* g)) cell_ok))))

(deflv2 193 "sys_spu_thread_bind_queue" ((id u32) (spuq u32) (spuq-num u32))
  (let ((t1 (spt-find id)) (q (obj-find spuq obj-equeue)))
    (cond ((or (= t1 spt-max) (= q obj-max)) cell_esrch)
          ((/= (aref *obj-attr* q) sys_spu_queue) cell_einval)
          (t (let ((free spu-bind-max))
               (declare (type (unsigned-byte 32) free))
               (dotimes (k spu-bind-max)
                 (let* ((idx (+ (* t1 spu-bind-max) k))
                        (eq-id (aref *spt-spuq-eq* idx)))
                   (cond ((= eq-id 0) (when (= free spu-bind-max) (setq free k)))
                         ((or (= (aref *spt-spuq-num* idx) spuq-num) (= eq-id spuq))
                          (return-from hle cell_ebusy)))))
               (if (= free spu-bind-max)
                   cell_eagain
                   (let ((idx (+ (* t1 spu-bind-max) free)))
                     (setf (aref *spt-spuq-num* idx) spuq-num
                           (aref *spt-spuq-eq* idx) spuq)
                     cell_ok)))))))

(deflv2 194 "sys_spu_thread_unbind_queue" ((id u32) (spuq-num u32))
  (let ((t1 (spt-find id)))
    (cond ((= t1 spt-max) cell_esrch)
          (t (dotimes (k spu-bind-max cell_esrch)
               (let ((idx (+ (* t1 spu-bind-max) k)))
                 (when (and (/= (aref *spt-spuq-eq* idx) 0) (= (aref *spt-spuq-num* idx) spuq-num))
                   (setf (aref *spt-spuq-eq* idx) 0 (aref *spt-spuq-num* idx) 0)
                   (return cell_ok))))))))

(deflv2 244 "sys_spu_thread_group_system_set_next_group" () cell_ok)
(deflv2 245 "sys_spu_thread_group_system_unset_next_group" () cell_ok)
(deflv2 246 "sys_spu_thread_group_system_set_switch_group" () cell_ok)
(deflv2 247 "sys_spu_thread_group_system_unset_switch_group" () cell_ok)
(deflv2 248 "sys_spu_thread_group_248" ((id u32) (a2 u64) (a3 u64)) cell_ok)
(deflv2 249 "sys_spu_thread_group_249" ((id u32) (a2 u64) (a3 u64)) cell_ok)

(deflv2 253 "sys_spu_thread_group_syscall_253" ((id u32) (info u32))
  (let ((g (spug-find id)))
    (cond ((= g spug-max) cell_esrch)
          ((not (spug-cooperative-p (aref *spug-type* g))) cell_einval)
          ((= info 0) cell_efault)
          (t (mem-write 64 info 0)
             (mem-write 64 (+ info 8) 0)
             (mem-write 64 (+ info 16) (ppu-timebase))
             cell_ok))))

(deflv2 254 "sys_spu_thread_group_log" ((command s32) (stat u32))
  (cond ((= command 0) (if (= stat 0) cell_efault (progn (mem-write 32 stat 1) cell_ok)))
        ((or (= command 1) (= command 2)) cell_ok)
        (t cell_einval)))

(deflv2-todo
  (156 "sys_spu_image_open"))

;; One SPU port of every thread of a group at once ([RPCS3] lv2/sys_spu.cpp, facts only): 251 connects
;; event queue EQ to the first port of the mask REQ that no thread of the group has connected, and
;; stores its number at SPUP (a byte); 252 takes port SPUP off every thread.
(defun spug-port-free-p (g p)
  "T when no thread of group G has its SPU port P connected"
  (declare (type (unsigned-byte 32) g p))
  (dotimes (i spug-thr-max t)
    (let ((t1 (+ (* g spug-thr-max) i)))
      (when (and (/= (aref *spt-state* t1) spt-none) (/= (aref *spt-port* (+ (* t1 spu-port-max) p)) 0))
        (return nil)))))

(deflv2 251 "sys_spu_thread_group_connect_event_all_threads" ((id u32) (eq u32) (req u64) (spup u32))
  (let ((g (spug-find id)) (q (obj-find eq obj-equeue)) (port spu-port-max))
    (declare (type (unsigned-byte 32) g port))
    (cond ((= req 0) cell_einval)
          ((or (= g spug-max) (= q obj-max)) cell_esrch)
          ((= (aref *spug-state* g) spug-not-initialized) cell_estat)
          ((= spup 0) cell_efault)
          (t (dotimes (p spu-port-max)
               (when (and (= port spu-port-max) (logbitp p req) (spug-port-free-p g p)) (setq port p)))
             (if (= port spu-port-max)
                 cell_eisconn
                 (progn
                   (dotimes (i spug-thr-max)
                     (let ((t1 (+ (* g spug-thr-max) i)))
                       (when (/= (aref *spt-state* t1) spt-none)
                         (setf (aref *spt-port* (+ (* t1 spu-port-max) port)) eq))))
                   (mem-write 8 spup port)
                   cell_ok))))))

(deflv2 252 "sys_spu_thread_group_disconnect_event_all_threads" ((id u32) (spup u32))
  (let ((g (spug-find id)))
    (cond ((>= spup spu-port-max) cell_einval)
          ((= g spug-max) cell_esrch)
          (t (dotimes (i spug-thr-max)
               (let ((t1 (+ (* g spug-thr-max) i)))
                 (when (/= (aref *spt-state* t1) spt-none)
                   (setf (aref *spt-port* (+ (* t1 spu-port-max) spup)) 0))))
             cell_ok))))
