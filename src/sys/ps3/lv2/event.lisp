;;;; event.lisp - LV2 event queues and event ports.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; An event is four u64: source, data1, data2, data3. A queue keeps up to
;;;; its size of them in a ring of HLE memory (32 bytes each); a receiver
;;;; that finds it empty waits for WAIT-EQUEUE, and a sender hands the event
;;;; straight to the first waiter, in r4..r7 as sys_event_queue_receive
;;;; returns it. A port is connected to one queue and sends to it.

(in-package :sys.ps3.lv2)

(define-guest-struct sys-event-queue-attribute (protocol u32) (type u32) (name u64))
(define-guest-struct sys-event (source u64) (data1 u64) (data2 u64) (data3 u64))

(defconstant sys_ppu_queue 1)
(defconstant sys_spu_queue 2)
(defconstant sys_event_queue_destroy_force 1)
(defconstant sys_event_port_local 1)
(defconstant sys_event_port_ipc 3)
(defconstant event-queue-max-size 127)

;; queue words: A = events held, B = size, C = the ring, D = index of the oldest
(defmacro eq-count (s) `(aref *obj-a* ,s))
(defmacro eq-size (s) `(aref *obj-b* ,s))
(defmacro eq-ring (s) `(aref *obj-c* ,s))
(defmacro eq-head (s) `(aref *obj-d* ,s))
;; port words: A = the connected queue's slot + 1 (0: none)
(defmacro ep-queue (s) `(aref *obj-a* ,s))

(defun eq-entry (s i)
  "the guest address of entry I (0 = oldest) of queue S"
  (declare (type (unsigned-byte 32) s i))
  (+ (eq-ring s) (* (guest-sizeof sys-event) (mod (+ (eq-head s) i) (eq-size s)))))

(defun eq-deliver (cpu source d1 d2 d3)
  "the event in r4..r7, as a receive returns it"
  (declare (type ppu cpu) (type (unsigned-byte 64) source d1 d2 d3))
  (setf (aref (ppu-gpr cpu) 4) source (aref (ppu-gpr cpu) 5) d1
        (aref (ppu-gpr cpu) 6) d2 (aref (ppu-gpr cpu) 7) d3))

(defun eq-send (s source d1 d2 d3)
  "send an event to queue S -> CELL_OK, or CELL_EBUSY when it is full"
  (declare (type (unsigned-byte 32) s) (type (unsigned-byte 64) source d1 d2 d3))
  (let ((w (sched-waiter wait-equeue s (aref *obj-proto* s))))
    (cond ((< w ppu-thread-max)
           (eq-deliver (thr-cpu w) source d1 d2 d3)
           (sched-wake w cell_ok)
           cell_ok)
          ((>= (eq-count s) (eq-size s)) cell_ebusy)
          (t (let ((e (eq-entry s (eq-count s))))
               (guest-set sys-event source e source)
               (guest-set sys-event data1 e d1)
               (guest-set sys-event data2 e d2)
               (guest-set sys-event data3 e d3)
               (setf (eq-count s) (+ (eq-count s) 1))
               cell_ok)))))

(defun eq-pop (s)
  (declare (type (unsigned-byte 32) s))
  (setf (eq-head s) (mod (+ (eq-head s) 1) (eq-size s))
        (eq-count s) (- (eq-count s) 1)))

(defun eq-find-key (key)
  "the queue created with the IPC key KEY, or OBJ-MAX"
  (declare (type (unsigned-byte 64) key))
  (dotimes (i obj-max obj-max)
    (when (and (= (aref *obj-kind* i) obj-equeue) (/= key 0) (= (aref *obj-key* i) key))
      (return i))))

(deflv2 "sys_event_queue_create" ; equeue-id attr key size
  (cond ((or (= equeue-id 0) (= attr 0)) cell_efault)
        ((or (<= size 0) (> size event-queue-max-size)) cell_einval)
        ((not (sync-protocol-p (guest-ref sys-event-queue-attribute protocol attr))) cell_einval)
        ((not (or (= (guest-ref sys-event-queue-attribute type attr) sys_ppu_queue)
                  (= (guest-ref sys-event-queue-attribute type attr) sys_spu_queue)))
         cell_einval)
        ((< (eq-find-key key) obj-max) cell_eexist)
        (t (let ((ring (hle-alloc (* size (guest-sizeof sys-event)) 16)))
             (if (= ring 0)
                 cell_enomem
                 (obj-create obj-equeue (guest-ref sys-event-queue-attribute protocol attr) equeue-id
                   (setf (aref *obj-attr* slot) (guest-ref sys-event-queue-attribute type attr)
                         (eq-size slot) size (eq-ring slot) ring
                         (aref *obj-key* slot) key
                         (aref *obj-name* slot) (guest-ref sys-event-queue-attribute name attr))))))))

(deflv2 "sys_event_queue_destroy" ; equeue-id mode
  (let ((s (obj-find equeue-id obj-equeue)))
    (cond ((= s obj-max) cell_esrch)
          ((and (/= mode sys_event_queue_destroy_force) (> (sched-waiters wait-equeue s) 0)) cell_ebusy)
          (t (loop
               (let ((w (sched-waiter wait-equeue s sys_sync_fifo)))
                 (when (>= w ppu-thread-max) (return))
                 (sched-wake w cell_ecanceled)))
             ;; ports connected to it are disconnected
             (dotimes (i obj-max)
               (when (and (= (aref *obj-kind* i) obj-eport) (= (ep-queue i) (+ s 1)))
                 (setf (ep-queue i) 0)))
             (arena-free *sys-arena* (ldb (byte 32 0) (eq-ring s)))
             (obj-delete s)
             cell_ok))))

(deflv2 "sys_event_queue_receive" ; equeue-id event timeout
  (let ((s (obj-find equeue-id obj-equeue)))
    (cond ((= s obj-max) cell_esrch)
          ((/= (aref *obj-attr* s) sys_ppu_queue) cell_einval)
          ((> (eq-count s) 0)
           (let ((e (eq-entry s 0)))
             (eq-deliver cpu (guest-ref sys-event source e) (guest-ref sys-event data1 e)
                         (guest-ref sys-event data2 e) (guest-ref sys-event data3 e))
             (eq-pop s)
             cell_ok))
          (t (sched-block *thr-current* wait-equeue s timeout) cell_ok))))

(deflv2 131 "sys_event_queue_tryreceive" ((equeue-id u32) (event-array u32) (size s32) (number u32))
  (let ((s (obj-find equeue-id obj-equeue)) (n 0))
    (declare (type (unsigned-byte 32) n))
    (cond ((= s obj-max) cell_esrch)
          ((/= (aref *obj-attr* s) sys_ppu_queue) cell_einval)
          ((= number 0) cell_efault)
          (t (loop while (and (< n size) (> (eq-count s) 0)) do
               (guest-copy (+ event-array (* n (guest-sizeof sys-event))) (eq-entry s 0) (guest-sizeof sys-event))
               (eq-pop s)
               (setq n (+ n 1)))
             (mem-write 32 number n)
             cell_ok))))

(deflv2 133 "sys_event_queue_drain" ((equeue-id u32))
  (let ((s (obj-find equeue-id obj-equeue)))
    (cond ((= s obj-max) cell_esrch)
          (t (setf (eq-count s) 0 (eq-head s) 0) cell_ok))))

(deflv2 134 "sys_event_port_create" ((eport-id u32) (port-type s32) (name u64))
  (cond ((= eport-id 0) cell_efault)
        ((not (or (= port-type sys_event_port_local) (= port-type sys_event_port_ipc))) cell_einval)
        (t (obj-create obj-eport 0 eport-id
             (setf (aref *obj-attr* slot) port-type (aref *obj-name* slot) name)))))

(deflv2 135 "sys_event_port_destroy" ((eport-id u32))
  (let ((s (obj-find eport-id obj-eport)))
    (cond ((= s obj-max) cell_esrch)
          ((/= (ep-queue s) 0) cell_eisconn)
          (t (obj-delete s) cell_ok))))

(deflv2 136 "sys_event_port_connect_local" ((eport-id u32) (equeue-id u32))
  (let ((s (obj-find eport-id obj-eport)) (q (obj-find equeue-id obj-equeue)))
    (cond ((or (= s obj-max) (= q obj-max)) cell_esrch)
          ((/= (aref *obj-attr* s) sys_event_port_local) cell_einval)
          ((/= (ep-queue s) 0) cell_eisconn)
          (t (setf (ep-queue s) (+ q 1)) cell_ok))))

(deflv2 140 "sys_event_port_connect_ipc" ((eport-id u32) (key u64))
  (let ((s (obj-find eport-id obj-eport)) (q (eq-find-key key)))
    (cond ((or (= s obj-max) (= q obj-max)) cell_esrch)
          ((/= (aref *obj-attr* s) sys_event_port_ipc) cell_einval)
          ((/= (ep-queue s) 0) cell_eisconn)
          (t (setf (ep-queue s) (+ q 1)) cell_ok))))

(deflv2 137 "sys_event_port_disconnect" ((eport-id u32))
  (let ((s (obj-find eport-id obj-eport)))
    (cond ((= s obj-max) cell_esrch)
          ((= (ep-queue s) 0) cell_enotconn)
          (t (setf (ep-queue s) 0) cell_ok))))

(deflv2 138 "sys_event_port_send" ((eport-id u32) (data1 u64) (data2 u64) (data3 u64))
  (let ((s (obj-find eport-id obj-eport)))
    (cond ((= s obj-max) cell_esrch)
          ((or (= (ep-queue s) 0) (/= (aref *obj-kind* (- (ep-queue s) 1)) obj-equeue)) cell_enotconn)
          (t (eq-send (- (ep-queue s) 1)
                      ;; an unnamed port sends (process id << 32) | port id
                      (if (= (aref *obj-name* s) 0) (logior (ash 1 32) eport-id) (aref *obj-name* s))
                      data1 data2 data3)))))
