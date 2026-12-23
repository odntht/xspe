;;;; ring.lisp - the virtqueues: the split ring and the packed ring, a chain taken and used, notification suppression.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The device's side of a queue ([VIRTIO13] 2.6 to 2.8):
;;;;
;;;;   * The split ring (2.7): the descriptor table (16 bytes each: addr,
;;;;     len, flags NEXT 1 WRITE 2 INDIRECT 4, next), the available ring
;;;;     (flags, idx, ring[size], used_event) and the used ring (flags, idx,
;;;;     ring[size] of id and len, avail_event). VIO-POP takes the chain the
;;;;     next available entry heads when idx has moved past the device's
;;;;     own position (the indices run free, modulo 2^16; an idx more than
;;;;     the size ahead is a driver error, 2.7.13). With EVENT_IDX the device
;;;;     writes avail_event, its position, after each chain taken, so the
;;;;     driver notifies it of the next one *(the place to write it is this
;;;;     description's: 2.7.10 leaves it to the device; [QEMU]'s virtqueue_pop
;;;;     does the same, from memory, unverified)*. The legacy layout (2.7.2)
;;;;     is virtio.lisp's VIO-QUEUE-LEGACY.
;;;;   * Indirect descriptors (2.7.5.3, 2.8.7), with INDIRECT_DESC: a
;;;;     descriptor's buffer holds a table of len/16 descriptors; chained
;;;;     descriptors may end with one indirect one; one inside a table, one
;;;;     with NEXT too, a len that is 0 or not a multiple of 16, or one
;;;;     without the feature, are driver errors.
;;;;   * A chain's buffers: the readable ones first, then the writable ones
;;;;     (2.7.4.2, 2.8.17); a readable one after a writable one, a chain
;;;;     longer than the table (a loop), an index past the table, more than
;;;;     +VIO-SEGS+ buffers or 2^32 bytes (2.7.5.2), or a buffer or a table that
;;;;     is not all in the guest's memory (VIO-MEM-P) are driver errors: the
;;;;     device sets DEVICE_NEEDS_RESET (virtio.lisp) and takes no more.
;;;;   * The packed ring (2.8, RING_PACKED, 1.1+): one ring of descriptors
;;;;     (addr, len, id, flags with AVAIL bit 7 and USED bit 15), the driver's
;;;;     and the device's event suppression structures (off_wrap, flags). The
;;;;     device keeps its ring wrap counters (2.8.1, both 1 at the start): a
;;;;     descriptor is available when its AVAIL bit is the device's avail wrap
;;;;     counter and its USED bit is not; a list of NEXT descriptors takes
;;;;     the ring's slots in order, the buffer ID is the last one's (2.8.6);
;;;;     each counter flips when its position passes the ring's end. A used
;;;;     descriptor is written at the device's used position: the buffer ID,
;;;;     the length, WRITE when it wrote, AVAIL and USED both the used wrap
;;;;     counter; the position then skips the list's descriptors (2.8.6).
;;;;   * Used buffer notifications (2.7.7, 2.8.10). VIO-FLUSH, after one or
;;;;     more chains used: split without EVENT_IDX, unless the available
;;;;     ring's flags has NO_INTERRUPT; split with EVENT_IDX, when the used
;;;;     idx passed used_event since the last flush, vring_need_event of
;;;;     [LNXVIRTIO]'s virtio_ring.h: (u16)(new - event - 1) < (u16)(new -
;;;;     old); packed: flags ENABLE always, DISABLE never, DESC (with
;;;;     EVENT_IDX) when the slot off_wrap names was written: its offset
;;;;     counted from the start of the device's current lap, minus the ring's
;;;;     size when its wrap bit is not the used wrap counter (the event is in
;;;;     the lap before), and the same test with old = new - the slots
;;;;     written *(the reading of 2.8.10's "only trigger when Ring Wrap
;;;;     Counter matches this value"; Linux's driver tests its side so, from
;;;;     memory, unverified)*. NOTIFY_ON_EMPTY (legacy, 6.3): a notification
;;;;     also when the available ring is empty after the use.
;;;;
;;;; The chain's data: VIO-IN8 .. VIO-IN64 read its readable bytes at an
;;;; offset, VIO-OUT8 .. VIO-OUT64 write its writable ones (little-endian);
;;;; VIO-VIN16 .. and VIO-VOUT16 .. in the device's negotiated order
;;;; (little-endian, the guest's while legacy: Linux's __virtio16).

(in-package :dev.bus.virtio)

(defconstant +desc-next+ 1)
(defconstant +desc-write+ 2)
(defconstant +desc-indirect+ 4)

(defun wrap16 (x) (declare (type u64 x)) (logand x #xFFFF))

(defun vio-need-event (event new old)
  "a notification is due: the index EVENT was passed going from OLD to NEW, modulo 2^16 ([LNXVIRTIO]'s
   vring_need_event)"
  (declare (type u32 event new old))
  (< (wrap16 (- (+ new #x20000) event 1)) (wrap16 (- (+ new #x10000) old))))

(defun vio-broken (d)
  "a driver error the device cannot go on from: DEVICE_NEEDS_RESET, and the configuration change notification once
   DRIVER_OK is set ([VIRTIO13] 2.1.2)"
  (declare (type vio d))
  (unless (logbitp 6 (vo-status d))
    (setf (vo-status d) (logior (vo-status d) +vio-s-needs-reset+))
    (when (logbitp 2 (vo-status d)) (vio-config-notify d)))
  nil)

(defmacro chain-error (d &rest items)
  `(progn (vio-refuse ,d +rf-chain+ ,@items ": DEVICE_NEEDS_RESET") (vio-broken ,d) nil))

(defun chain-clear (d)
  (declare (type vio d))
  (setf (vo-nin d) 0 (vo-nout d) 0 (vo-in-len d) 0 (vo-out-len d) 0 (vo-head d) 0 (vo-ndesc d) 0
        (vo-icur d) 0 (vo-ibase d) 0 (vo-ocur d) 0 (vo-obase d) 0)
  nil)

(defun chain-add (d addr len writable)
  "the chain's next buffer -> T, or NIL after a driver error"
  (declare (type vio d) (type u64 addr) (type u32 len writable))
  (let ((k (+ (vo-nin d) (vo-nout d))))
    (declare (type u32 k))
    (cond ((>= k +vio-segs+)
           (chain-error d "a chain of more than " (udec +vio-segs+) " buffers"))
          ((and (= writable 0) (> (vo-nout d) 0))
           (chain-error d "a readable buffer after a writable one ([VIRTIO13] 2.7.4.2)"))
          ((and (> len 0) (not (vio-mem-p d addr len))) (vio-outside d addr len))
          ((> (+ (vo-in-len d) (vo-out-len d) len) #x100000000)
           (chain-error d "a chain of more than 2^32 bytes ([VIRTIO13] 2.7.5.2)"))
          (t (setf (aref (vo-seg-addr d) k) addr (aref (vo-seg-len d) k) len)
             (if (= writable 0)
                 (setf (vo-nin d) (+ (vo-nin d) 1) (vo-in-len d) (+ (vo-in-len d) len))
                 (setf (vo-nout d) (+ (vo-nout d) 1) (vo-out-len d) (+ (vo-out-len d) len)))
             t))))

;;; ---- the split ring ------------------------------------------------------------------------

(defun split-walk (d q head)
  "the chain at HEAD of queue Q's descriptor table -> T, or NIL after a driver error"
  (declare (type vio d) (type u32 q head))
  (let ((tab (aref (vo-q-desc d) q)) (n (aref (vo-q-size d) q)) (i head) (count 0) (ind 0) (be (vo-be d)))
    (declare (type u64 tab) (type u32 n i count ind be))
    (loop
      (when (>= i n)
        (return (chain-error d "descriptor " (udec i) " of queue " (udec q) " is past its table of " (udec n))))
      (setq count (+ count 1))
      (when (> count n)
        (return (chain-error d "a chain of queue " (udec q) " longer than its table (a loop)")))
      (let* ((a (wrap 64 (+ tab (* 16 i))))
             (addr (vio-rd d a 8 be)) (len (vio-rd d (wrap 64 (+ a 8)) 4 be))
             (flags (vio-rd d (wrap 64 (+ a 12)) 2 be)) (next (vio-rd d (wrap 64 (+ a 14)) 2 be)))
        (declare (type u64 a addr) (type u32 len flags next))
        (cond ((logbitp 2 flags)
               (cond ((= ind 1) (return (chain-error d "an indirect descriptor inside an indirect table")))
                     ((not (vio-has d +vio-f-indirect-desc+))
                      (return (chain-error d "an indirect descriptor without INDIRECT_DESC")))
                     ((logbitp 0 flags) (return (chain-error d "a descriptor both INDIRECT and NEXT")))
                     ((or (= len 0) (/= (logand len 15) 0))
                      (return (chain-error d "an indirect table of " (udec len) " bytes")))
                     ((not (vio-mem-p d addr len)) (return (vio-outside d addr len))))
               (setq tab addr n (ash len -4) i 0 count 0 ind 1))
              (t (unless (chain-add d addr len (if (logbitp 1 flags) 1 0)) (return nil))
                 (if (logbitp 0 flags)
                     (setq i next)
                     (return t))))))))

(defun split-pop (d q)
  (declare (type vio d) (type u32 q))
  (let* ((n (aref (vo-q-size d) q)) (drv (aref (vo-q-drv d) q)) (be (vo-be d))
         (idx (vio-rd d (wrap 64 (+ drv 2)) 2 be)) (last (aref (vo-q-avail d) q)))
    (declare (type u32 n be idx last) (type u64 drv))
    (cond ((= idx last) nil)
          ((> (wrap16 (- (+ idx #x10000) last)) n)
           (chain-error d "the available idx of queue " (udec q) " moved from " (udec last) " to " (udec idx)
                        ", more than its size " (udec n)))
          (t (let ((head (vio-rd d (wrap 64 (+ drv 4 (* 2 (mod last n)))) 2 be)))
               (declare (type u32 head))
               (setf (aref (vo-q-avail d) q) (wrap16 (+ last 1)))
               (when (vio-has d +vio-f-event-idx+)
                 (vio-wr d (wrap 64 (+ (aref (vo-q-dev d) q) 4 (* 8 n))) 2 (aref (vo-q-avail d) q) be))
               (chain-clear d)
               (setf (vo-head d) head (vo-ndesc d) 1)
               (split-walk d q head))))))

(defun split-push (d q head len)
  (declare (type vio d) (type u32 q head len))
  (let* ((n (aref (vo-q-size d) q)) (dev (aref (vo-q-dev d) q)) (be (vo-be d)) (u (aref (vo-q-used d) q))
         (e (wrap 64 (+ dev 4 (* 8 (mod u n))))))
    (declare (type u32 n be u) (type u64 dev e))
    (vio-wr d e 4 head be)
    (vio-wr d (wrap 64 (+ e 4)) 4 len be)
    (setf (aref (vo-q-used d) q) (wrap16 (+ u 1)))
    (vio-wr d (wrap 64 (+ dev 2)) 2 (aref (vo-q-used d) q) be))
  nil)

(defun split-flush (d q)
  (declare (type vio d) (type u32 q))
  (let* ((n (aref (vo-q-size d) q)) (drv (aref (vo-q-drv d) q)) (be (vo-be d))
         (new (aref (vo-q-used d) q)) (old (aref (vo-q-sig d) q)))
    (declare (type u32 n be new old) (type u64 drv))
    (unless (= new old)
      (setf (aref (vo-q-sig d) q) new)
      (when (or (if (vio-has d +vio-f-event-idx+)
                    (vio-need-event (vio-rd d (wrap 64 (+ drv 4 (* 2 n))) 2 be) new old)
                    (= (logand (vio-rd d drv 2 be) 1) 0))
                (and (vio-has d +vio-f-notify-on-empty+)
                     (= (vio-rd d (wrap 64 (+ drv 2)) 2 be) (aref (vo-q-avail d) q))))
        (vio-used-signal d q))))
  nil)

;;; ---- the packed ring ---------------------------------------------------------------------

(defun packed-avail-p (flags wrap)
  "a descriptor with FLAGS is available to a device whose avail wrap counter is WRAP ([VIRTIO13] 2.8.1)"
  (declare (type u32 flags wrap))
  (and (= (if (logbitp 7 flags) 1 0) wrap) (/= (if (logbitp 15 flags) 1 0) wrap)))

(defun packed-pop (d q)
  (declare (type vio d) (type u32 q))
  (let ((tab (aref (vo-q-desc d) q)) (n (aref (vo-q-size d) q))
        (pos (aref (vo-q-avail d) q)) (w (aref (vo-q-awrap d) q)) (nd 0) (id 0))
    (declare (type u64 tab) (type u32 n pos w nd id))
    (unless (packed-avail-p (vio-rd d (wrap 64 (+ tab (* 16 pos) 14)) 2 0) w)
      (return-from packed-pop nil))
    (chain-clear d)
    (loop
      (let* ((a (wrap 64 (+ tab (* 16 pos))))
             (addr (vio-rd d a 8 0)) (len (vio-rd d (wrap 64 (+ a 8)) 4 0))
             (bid (vio-rd d (wrap 64 (+ a 12)) 2 0)) (flags (vio-rd d (wrap 64 (+ a 14)) 2 0)))
        (declare (type u64 a addr) (type u32 len bid flags))
        (setq nd (+ nd 1) id bid pos (+ pos 1))
        (when (>= pos n) (setq pos 0 w (logxor w 1)))
        (cond ((logbitp 2 flags)
               (cond ((not (vio-has d +vio-f-indirect-desc+))
                      (return-from packed-pop (chain-error d "an indirect descriptor without INDIRECT_DESC")))
                     ((> (+ (vo-nin d) (vo-nout d)) 0)
                      (return-from packed-pop (chain-error d "an indirect descriptor in a NEXT list ([VIRTIO13] 2.8.19)")))
                     ((or (= len 0) (/= (logand len 15) 0))
                      (return-from packed-pop (chain-error d "an indirect table of " (udec len) " bytes")))
                     ((not (vio-mem-p d addr len)) (return-from packed-pop (vio-outside d addr len))))
               ;; the table's descriptors in order; WRITE is their only flag (2.8.7)
               (dotimes (k (ash len -4))
                 (let ((b (wrap 64 (+ addr (* 16 k)))))
                   (declare (type u64 b))
                   (unless (chain-add d (vio-rd d b 8 0) (vio-rd d (wrap 64 (+ b 8)) 4 0)
                                      (if (logbitp 1 (vio-rd d (wrap 64 (+ b 14)) 2 0)) 1 0))
                     (return-from packed-pop nil))))
               (return))
              (t (unless (chain-add d addr len (if (logbitp 1 flags) 1 0)) (return-from packed-pop nil))
                 (unless (logbitp 0 flags) (return))
                 (when (>= nd n)
                   (return-from packed-pop (chain-error d "a list of queue " (udec q) " longer than its ring (a loop)")))
                 (unless (packed-avail-p (vio-rd d (wrap 64 (+ tab (* 16 pos) 14)) 2 0) w)
                   (return-from packed-pop (chain-error d "a NEXT list of queue " (udec q)
                                                        " runs into a descriptor not available")))))))
    (setf (aref (vo-q-avail d) q) pos (aref (vo-q-awrap d) q) w (vo-head d) id (vo-ndesc d) nd)
    t))

(defun packed-push (d q id ndesc len)
  (declare (type vio d) (type u32 q id ndesc len))
  (let* ((tab (aref (vo-q-desc d) q)) (n (aref (vo-q-size d) q))
         (pos (aref (vo-q-used d) q)) (w (aref (vo-q-uwrap d) q))
         (a (wrap 64 (+ tab (* 16 pos)))))
    (declare (type u64 tab a) (type u32 n pos w))
    (vio-wr d (wrap 64 (+ a 8)) 4 len 0)
    (vio-wr d (wrap 64 (+ a 12)) 2 id 0)
    (vio-wr d (wrap 64 (+ a 14)) 2 (logior (if (= w 1) #x8080 0) (if (> len 0) +desc-write+ 0)) 0)
    (setq pos (+ pos (max ndesc 1)))
    (loop while (>= pos n) do (setq pos (- pos n) w (logxor w 1)))
    (setf (aref (vo-q-used d) q) pos (aref (vo-q-uwrap d) q) w
          (aref (vo-q-sig d) q) (+ (aref (vo-q-sig d) q) (max ndesc 1))))
  nil)

(defun packed-flush (d q)
  (declare (type vio d) (type u32 q))
  (let ((cnt (aref (vo-q-sig d) q)))
    (declare (type u32 cnt))
    (unless (= cnt 0)
      (setf (aref (vo-q-sig d) q) 0)
      (let* ((drv (aref (vo-q-drv d) q)) (flags (logand (vio-rd d (wrap 64 (+ drv 2)) 2 0) 3)))
        (declare (type u64 drv) (type u32 flags))
        (when (cond ((= flags 0) t)
                    ((= flags 1) nil)
                    ((and (= flags 2) (vio-has d +vio-f-event-idx+))
                     (let* ((ow (vio-rd d drv 2 0)) (off (logand ow #x7FFF))
                            (new (aref (vo-q-used d) q)) (old (wrap16 (- (+ new #x10000) (logand cnt #xFFFF)))))
                       (declare (type u32 ow off new old))
                       (unless (= (ash ow -15) (aref (vo-q-uwrap d) q))
                         (setq off (wrap16 (- (+ off #x10000) (aref (vo-q-size d) q)))))
                       (vio-need-event off new old)))
                    (t (vio-refuse d +rf-event+ "the driver's event suppression flags of queue " (udec q) " are "
                                   (udec flags) " (DESC without EVENT_IDX, or the reserved 3): notified")
                       t))
          (vio-used-signal d q)))))
  nil)

;;; ---- the device's interface ----------------------------------------------------------------

(defun vio-queue-ready-p (d q)
  "queue Q exists, is enabled and its device may take buffers"
  (declare (type vio d) (type u32 q))
  (and (< q (vo-nq d)) (= (aref (vo-q-on d) q) 1) (> (aref (vo-q-size d) q) 0) (vio-live-p d)))

(defun vio-ring-p (d q)
  "queue Q's three areas are memory, each as a whole ([VIRTIO13] 2.7, 2.8); else a driver error. Asked before each chain,
   since the driver can write their addresses at any time"
  (declare (type vio d) (type u32 q))
  (let* ((n (aref (vo-q-size d) q)) (packed (vio-packed-p d))
         (desc (aref (vo-q-desc d) q)) (drv (aref (vo-q-drv d) q)) (dev (aref (vo-q-dev d) q))
         (desc-n (* 16 n)) (drv-n (if packed 4 (+ 6 (* 2 n)))) (dev-n (if packed 4 (+ 6 (* 8 n)))))
    (declare (type u32 n desc-n drv-n dev-n) (type u64 desc drv dev))
    (cond ((not (vio-mem-p d desc desc-n)) (vio-outside d desc desc-n))
          ((not (vio-mem-p d drv drv-n)) (vio-outside d drv drv-n))
          ((not (vio-mem-p d dev dev-n)) (vio-outside d dev dev-n))
          (t t))))

(defun vio-pop (d q)
  "the next chain of queue Q taken -> T (its buffers in the chain, VIO-CHAIN its identity), NIL when none is available,
   the queue is not ready, or after a driver error"
  (declare (type vio d) (type u32 q))
  (and (vio-queue-ready-p d q)
       (vio-ring-p d q)
       (if (vio-packed-p d) (packed-pop d q) (split-pop d q))
       (not (logbitp 6 (vo-status d)))                      ; a position past a ring that was made smaller
       ;; only now: where nothing was taken, the chain in hand is still another queue's
       (progn (setf (vo-life d) (aref (vo-q-life d) q)) t)))

(defun vio-more-p (d q)
  "the driver has made more available in queue Q than the device has taken; nothing is taken"
  (declare (type vio d) (type u32 q))
  (and (vio-queue-ready-p d q)
       (if (vio-packed-p d)
           (packed-avail-p (vio-rd d (wrap 64 (+ (aref (vo-q-desc d) q) (* 16 (aref (vo-q-avail d) q)) 14)) 2 0)
                           (aref (vo-q-awrap d) q))
           (/= (vio-rd d (wrap 64 (+ (aref (vo-q-drv d) q) 2)) 2 (vo-be d)) (aref (vo-q-avail d) q)))))

(defun vio-chain (d)
  "the chain taken last, as VIO-PUSH takes it: its head (packed: its buffer ID) in bits 0-15, the ring's descriptors it
   took in bits 16-31, and in bits 32-63 the life of its queue that it belongs to"
  (declare (type vio d))
  (logior (logand (vo-head d) #xFFFF) (ash (logand (vo-ndesc d) #xFFFF) 16) (wrap 64 (ash (vo-life d) 32))))

(defun vio-push (d q chain len)
  "CHAIN (VIO-CHAIN) of queue Q used, LEN bytes written. One that was taken before the device or the queue was reset is
   left out: the ring there now is another one, and the driver never put it there ([VIRTIO13] 2.4.1, 2.6.1.1.1)"
  (declare (type vio d) (type u64 chain) (type u32 q len))
  (when (vio-queue-ready-p d q)
    (cond ((/= (ash chain -32) (aref (vo-q-life d) q))
           (vio-refuse d +rf-stale+ "the device used a chain that it took from queue " (udec q)
                       " before a reset ([VIRTIO13] 2.4.1): left out"))
          ((vio-packed-p d) (packed-push d q (logand chain #xFFFF) (logand (ash chain -16) #xFFFF) len))
          (t (split-push d q (logand chain #xFFFF) len))))
  nil)

(defun vio-flush (d q)
  "the used buffer notification of queue Q, when the driver asked for it, after the chains pushed since the last one"
  (declare (type vio d) (type u32 q))
  (when (vio-queue-ready-p d q)
    (if (vio-packed-p d) (packed-flush d q) (split-flush d q)))
  nil)

(defun vio-done (d q len)
  "the chain taken last used, LEN bytes written, and notified"
  (declare (type vio d) (type u32 q len))
  (vio-push d q (vio-chain d) len)
  (vio-flush d q))

(defun vio-in-len (d) "the chain's readable bytes" (declare (type vio d)) (vo-in-len d))
(defun vio-out-len (d) "its writable bytes" (declare (type vio d)) (vo-out-len d))
(defun vio-seg-count (d) "its buffers, readable first" (declare (type vio d)) (+ (vo-nin d) (vo-nout d)))
(defun vio-seg-in-count (d) "its readable buffers" (declare (type vio d)) (vo-nin d))
(defun vio-seg-addr (d k) (declare (type vio d) (type u32 k)) (aref (vo-seg-addr d) (min k (- +vio-segs+ 1))))
(defun vio-seg-len (d k) (declare (type vio d) (type u32 k)) (aref (vo-seg-len d) (min k (- +vio-segs+ 1))))

(defun in-addr (d off)
  "the guest address of the chain's readable byte OFF, or 0 past them"
  (declare (type vio d) (type u64 off))
  (when (< off (vo-ibase d)) (setf (vo-icur d) 0 (vo-ibase d) 0))
  (loop while (and (< (vo-icur d) (vo-nin d))
                   (>= off (+ (vo-ibase d) (aref (vo-seg-len d) (vo-icur d)))))
        do (setf (vo-ibase d) (+ (vo-ibase d) (aref (vo-seg-len d) (vo-icur d))) (vo-icur d) (+ (vo-icur d) 1)))
  (if (< (vo-icur d) (vo-nin d))
      (wrap 64 (+ (aref (vo-seg-addr d) (vo-icur d)) (- off (vo-ibase d))))
      0))

(defun out-addr (d off)
  "the guest address of the chain's writable byte OFF, or 0 past them"
  (declare (type vio d) (type u64 off))
  (when (< off (vo-obase d)) (setf (vo-ocur d) 0 (vo-obase d) 0))
  (loop while (and (< (vo-ocur d) (vo-nout d))
                   (>= off (+ (vo-obase d) (aref (vo-seg-len d) (+ (vo-nin d) (vo-ocur d))))))
        do (setf (vo-obase d) (+ (vo-obase d) (aref (vo-seg-len d) (+ (vo-nin d) (vo-ocur d))))
                 (vo-ocur d) (+ (vo-ocur d) 1)))
  (if (< (vo-ocur d) (vo-nout d))
      (wrap 64 (+ (aref (vo-seg-addr d) (+ (vo-nin d) (vo-ocur d))) (- off (vo-obase d))))
      0))

(defun vio-in8 (d off)
  "the chain's readable byte OFF; past them 0, said once"
  (declare (type vio d) (type u64 off))
  (if (< off (vo-in-len d))
      (vio-dma-read8 d (in-addr d off))
      (progn (vio-refuse d +rf-access+ "the device read byte " (udec off) " of a chain of " (udec (vo-in-len d))
                         " readable bytes: 0")
             0)))

(defun vio-out8 (d off v)
  "the chain's writable byte OFF set to V; past them ignored, said once"
  (declare (type vio d) (type u64 off) (type u32 v))
  (if (< off (vo-out-len d))
      (vio-dma-write8 d (out-addr d off) v)
      (vio-refuse d +rf-access+ "the device wrote byte " (udec off) " of a chain of " (udec (vo-out-len d))
                  " writable bytes: ignored"))
  nil)

(defun vio-in-n (d off n be)
  (declare (type vio d) (type u64 off) (type u32 n be))
  (let ((v 0))
    (declare (type u64 v))
    (dotimes (i n)
      (let ((b (vio-in8 d (+ off i))))
        (declare (type u32 b))
        (setq v (if (= be 1) (logior (wrap 64 (ash v 8)) b) (logior v (wrap 64 (ash b (* 8 i))))))))
    v))

(defun vio-out-n (d off n v be)
  (declare (type vio d) (type u64 off v) (type u32 n be))
  (dotimes (i n)
    (vio-out8 d (+ off i) (logand (ash v (- (* 8 (if (= be 1) (- n 1 i) i)))) #xFF)))
  nil)

(defun vio-in16 (d off) (declare (type vio d) (type u64 off)) (vio-in-n d off 2 0))
(defun vio-in32 (d off) (declare (type vio d) (type u64 off)) (vio-in-n d off 4 0))
(defun vio-in64 (d off) (declare (type vio d) (type u64 off)) (vio-in-n d off 8 0))
(defun vio-out16 (d off v) (declare (type vio d) (type u64 off v)) (vio-out-n d off 2 v 0))
(defun vio-out32 (d off v) (declare (type vio d) (type u64 off v)) (vio-out-n d off 4 v 0))
(defun vio-out64 (d off v) (declare (type vio d) (type u64 off v)) (vio-out-n d off 8 v 0))
(defun vio-vin16 (d off) (declare (type vio d) (type u64 off)) (vio-in-n d off 2 (vo-be d)))
(defun vio-vin32 (d off) (declare (type vio d) (type u64 off)) (vio-in-n d off 4 (vo-be d)))
(defun vio-vin64 (d off) (declare (type vio d) (type u64 off)) (vio-in-n d off 8 (vo-be d)))
(defun vio-vout16 (d off v) (declare (type vio d) (type u64 off v)) (vio-out-n d off 2 v (vo-be d)))
(defun vio-vout32 (d off v) (declare (type vio d) (type u64 off v)) (vio-out-n d off 4 v (vo-be d)))
(defun vio-vout64 (d off v) (declare (type vio d) (type u64 off v)) (vio-out-n d off 8 v (vo-be d)))
