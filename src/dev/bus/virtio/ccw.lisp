;;;; ccw.lisp - virtio over channel I/O (s390): the virtio-ccw commands of revisions 0, 1 and 2, the indicators.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A virtio device as a channel-attached control unit of type 3832h
;;;; ([VIRTIO13] 4.3), its commands answered as a channel device answers
;;;; them: VIO-CCW-COMMAND takes the command, its count and its data in
;;;; *VIO-CCW-BUF* and gives the unit status in bits 0-7, the residual count
;;;; in bits 8-23 and in bit 24 a one when the device had more data than the
;;;; count, the shape of src/dev/bus/css's CSS-DEVICE-CCW. The buffer holds
;;;; the CCW's data area on entry for every command: READ_FEAT and
;;;; READ_VQ_CONF read the index the driver put there before they write
;;;; *([QEMU]'s data stream reads then writes, from memory, unverified)*.
;;;;
;;;; NOT WIRED. virtio-ccw lives on the subchannels of an ESA/390 or
;;;; z/Architecture channel subsystem (START SUBCHANNEL, the ORB, the SCHIB,
;;;; the IRB, STORE SUBCHANNEL for discovery, adapter interruptions, the
;;;; DIAGNOSE 500h subcode 3 notification) that xspe does not describe:
;;;; src/dev/bus/css is the System/370's channels only. A machine wires these
;;;; commands when that layer exists; until then no machine may (README.md).
;;;;
;;;;   * The basic commands (4.3.1): NO-OPERATION 03h; BASIC SENSE 04h (32
;;;;     bytes, byte 0 80h command reject after a rejected command *(the
;;;;     sense layout of a channel device, from memory, unverified)*); SENSE
;;;;     ID E4h: FFh, control unit type 3832h, model the device's ID, device
;;;;     type and model 0, then zeroes to byte 255. TRANSFER IN CHANNEL is the
;;;;     channel's, never the device's.
;;;;   * SET_VIRTIO_REV 83h (4.3.2.1): be16 revision, be16 length, data.
;;;;     Revision 0 (legacy, a transitional device only), 1 (virtio 1.0+), 2
;;;;     (READ_STATUS; [VIRTIO11] on), each with length 0; another, a
;;;;     revision already set, or a non-transitional device's 0 are
;;;;     rejected. A virtio command before a revision is set means a legacy
;;;;     driver: revision 0 for a transitional device, a reject else
;;;;     (4.3.2.1.3). VIO-CCW-ENABLE (the subchannel enabled) unsets it.
;;;;   * READ_VQ_CONF 32h (be16 index, be16 max_queue_size); SET_VQ 13h
;;;;     (revision 0: be64 queue, be32 align, be16 index, be16 size, the
;;;;     legacy layout; 1+: be64 desc, be32 res0, be16 index, be16 size, be64
;;;;     driver, be64 device). An address 0 stops the queue *(this
;;;;     description's reading; the specification says nothing)*.
;;;;   * READ_FEAT 12h, WRITE_FEAT 11h: le32 features, u8 index (4.3.2.4,
;;;;     exactly 5 bytes); revision 0 sees bits 0 to 31 only, as PCI's legacy
;;;;     header.
;;;;   * WRITE_STATUS 31h (u8); a status the device does not take (FEATURES_OK
;;;;     refused) is rejected and the status left as it was (4.3.2.3.2);
;;;;     READ_STATUS 72h (revision 2).
;;;;   * READ_CONF 22h, WRITE_CONF 21h: the space from its start, as much as
;;;;     the count asks *(a shorter read is taken whole, as Linux's driver
;;;;     reads a field's end; [QEMU]'s, from memory, unverified)*; in the
;;;;     guest's (big-endian) order with revision 0.
;;;;   * SET_IND 43h (be64: the classic queue indicators' address), SET_CONF_IND
;;;;     53h (be64: the configuration indicators'), SET_IND_ADAPTER 73h (be64
;;;;     summary indicator, be64 indicators, be64 bit_nr, u8 isc: 25 bytes);
;;;;     the classic and the adapter queue indicators exclude each other
;;;;     (4.3.2.6.1, 4.3.2.6.3.1).
;;;;   * VDEV_RESET 33h: the reset, done when the command ends (4.3.3.3); the
;;;;     indicators forgotten *(this description's choice: the driver sets
;;;;     them again as it starts the device)*.
;;;;   * A command the device lacks, or one with fewer bytes than it needs, is
;;;;     a unit check with command reject (4.3.1.3); more bytes than it needs
;;;;     leave a residual count.
;;;;
;;;; Notifications (4.3.3): the driver's, DIAGNOSE 500h subcode 3 with the
;;;; queue in GPR 3 (VIO-CCW-NOTIFY, the machine's DIAGNOSE calls it; with
;;;; NOTIFICATION_DATA the queue in bits 0-15 of the value, as on PCI *(Linux's
;;;; driver builds it so, from memory, unverified)*). The device's: with
;;;; classic indicators, the queue's bit of the 64-bit big-endian indicators
;;;; (bit Q counted from the least significant *(Linux's driver and [QEMU],
;;;; from memory, unverified)*) and an unsolicited I/O interruption
;;;; (VIO-CCW-IRQ); with adapter indicators, bit bit_nr + Q of the indicators
;;;; (bit 0 the first byte's most significant, 4.3.2.6.3), the summary
;;;; indicator set to 01h and an adapter interruption for isc (VIO-CCW-ADAPTER-IRQ)
;;;; when the summary was clear (4.3.3.1.2.1); a configuration change, bit 0
;;;; of the configuration indicators and VIO-CCW-IRQ. ADMIN_VQ, RING_RESET and
;;;; shared memory regions are not on CCW (4.3.4).

(in-package :dev.bus.virtio)

(defconstant +ccw-write-feat+ #x11)
(defconstant +ccw-read-feat+ #x12)
(defconstant +ccw-set-vq+ #x13)
(defconstant +ccw-write-conf+ #x21)
(defconstant +ccw-read-conf+ #x22)
(defconstant +ccw-write-status+ #x31)
(defconstant +ccw-read-vq-conf+ #x32)
(defconstant +ccw-vdev-reset+ #x33)
(defconstant +ccw-set-ind+ #x43)
(defconstant +ccw-set-conf-ind+ #x53)
(defconstant +ccw-read-status+ #x72)
(defconstant +ccw-set-ind-adapter+ #x73)
(defconstant +ccw-set-virtio-rev+ #x83)
(defconstant +ccw-cu-type+ #x3832)

(defconstant +ccw-ce-de+ #x0C)
(defconstant +ccw-uc+ #x02)
(defconstant +ccw-cmd-reject+ #x80)

(declaim (type (simple-array u8 (65536)) *vio-ccw-buf*))
(defvar *vio-ccw-buf* (make-array 65536 :element-type 'u8 :initial-element 0) "one command's data")

(declaim (notinline vio-ccw-irq vio-ccw-adapter-irq))

(defun vio-ccw-irq (d)
  "an unsolicited I/O interruption of device D's subchannel (the subchannel layer's, when it exists)"
  (declare (type vio d) (ignore d))
  nil)

(defun vio-ccw-adapter-irq (d isc)
  "an adapter I/O interruption of subclass ISC for device D"
  (declare (type vio d) (type u32 isc) (ignore d isc))
  nil)

(defun vio-ccw-init (d legacy)
  "device D (its type's NAME-SETUP done) as a virtio-ccw proxy; LEGACY 1: transitional (revision 0 too); reset"
  (declare (type vio d) (type u32 legacy))
  (setf (vo-transport d) +vio-ccw+ (vo-kind d) 0 (vo-legacy d) (logand legacy 1) (vo-modern d) 1)
  (when (< (vo-rev d) 10)
    (vio-refuse d +rf-legacy+ "the 0.9.5 draft has no virtio-ccw revision 1: revision 0 only")
    (setf (vo-legacy d) 1 (vo-modern d) 0))
  (when (> (vo-nshm d) 0)
    (vio-refuse d +rf-shm+ "shared memory regions are not on virtio-ccw ([VIRTIO13] 4.3.4): none")
    (setf (vo-nshm d) 0))
  (setf (vo-crev d) #xFF)
  (vio-offer-transport d)
  (vio-reset d)
  nil)

(defun vio-ccw-enable (d)
  "the device's subchannel was enabled: no revision set ([VIRTIO13] 4.3.2.1.1)"
  (declare (type vio d))
  (setf (vo-crev d) #xFF)
  nil)

(defun vio-ccw-revision (d) "the revision the driver set, FFh: none" (declare (type vio d)) (vo-crev d))

(defun buf-be (off n)
  (declare (type u32 off n))
  (let ((v 0))
    (declare (type u64 v))
    (dotimes (i n) (setq v (logior (wrap 64 (ash v 8)) (aref *vio-ccw-buf* (logand (+ off i) #xFFFF)))))
    v))

(defun buf-put-be (off n v)
  (declare (type u32 off n) (type u64 v))
  (dotimes (i n) (setf (aref *vio-ccw-buf* (logand (+ off i) #xFFFF)) (logand (ash v (- (* 8 (- n 1 i)))) #xFF)))
  nil)

(defun ccw-ok (n count)
  "channel end and device end, N bytes the command's: the residual, or more data than COUNT"
  (declare (type u32 n count))
  (if (>= count n)
      (logior +ccw-ce-de+ (ash (- count n) 8))
      (logior +ccw-ce-de+ (ash 1 24))))

(defun ccw-reject (d cmd count)
  "a unit check, command reject in the sense, no data moved"
  (declare (type vio d) (type u32 cmd count))
  (vio-refuse d +rf-ccw+ "the virtio-ccw command " (hex cmd 2) " is rejected (unit check, command reject)")
  (setf (vo-sense d) +ccw-cmd-reject+)
  (logior +ccw-ce-de+ +ccw-uc+ (ash (logand count #xFFFF) 8)))

(defun ccw-set-vq (d cmd count)
  (declare (type vio d) (type u32 cmd count))
  (let* ((leg (= (vo-crev d) 0)) (need (if leg 16 32))
         (q (buf-be (if leg 12 12) 2)) (size (buf-be 14 2)))
    (declare (type u32 need q size))
    (cond ((< count need) (ccw-reject d cmd count))
          ((or (>= q (vo-nq d)) (= (aref (vo-q-max d) q) 0)) (ccw-reject d cmd count))
          (leg (let ((addr (buf-be 0 8)) (align (buf-be 8 4)))
                 (declare (type u64 addr) (type u32 align))
                 (if (and (/= addr 0) (not (vio-queue-size-ok-p d q size)))
                     (ccw-reject d cmd count)
                     (progn (unless (= addr 0) (setf (aref (vo-q-size d) q) size))
                            (vio-queue-legacy d q addr align)
                            (ccw-ok need count)))))
          (t (let ((desc (buf-be 0 8)))
               (declare (type u64 desc))
               (cond ((= desc 0) (vio-queue-clear d q) (ccw-ok need count))
                     ((not (vio-queue-size-ok-p d q size)) (ccw-reject d cmd count))
                     (t (setf (aref (vo-q-size d) q) size (aref (vo-q-desc d) q) desc
                              (aref (vo-q-drv d) q) (buf-be 16 8) (aref (vo-q-dev d) q) (buf-be 24 8))
                        (vio-queue-enable d q)
                        (ccw-ok need count))))))))

(defun ccw-virtio (d cmd count)
  "a virtio command once the revision is known"
  (declare (type vio d) (type u32 cmd count))
  (let ((leg (if (= (vo-crev d) 0) 1 0)))
    (declare (type u32 leg))
    (cond
      ((= cmd +ccw-read-vq-conf+)
       (if (< count 2)
           (ccw-reject d cmd count)
           (let ((q (buf-be 0 2)))
             (declare (type u32 q))
             (buf-put-be 2 2 (if (< q (vo-nq d)) (aref (vo-q-max d) q) 0))
             (ccw-ok 4 count))))
      ((= cmd +ccw-set-vq+) (ccw-set-vq d cmd count))
      ((= cmd +ccw-read-feat+)
       (if (< count 5)
           (ccw-reject d cmd count)
           (let ((w (vio-feature-word d (aref *vio-ccw-buf* 4) leg)))
             (declare (type u32 w))
             (dotimes (i 4) (setf (aref *vio-ccw-buf* i) (logand (ash w (- (* 8 i))) #xFF)))
             (ccw-ok 5 count))))
      ((= cmd +ccw-write-feat+)
       (if (< count 5)
           (ccw-reject d cmd count)
           (let ((w (logior (aref *vio-ccw-buf* 0) (ash (aref *vio-ccw-buf* 1) 8) (ash (aref *vio-ccw-buf* 2) 16)
                            (ash (aref *vio-ccw-buf* 3) 24))))
             (declare (type u32 w))
             (vio-driver-features d (aref *vio-ccw-buf* 4) w leg)
             (ccw-ok 5 count))))
      ((= cmd +ccw-read-conf+)
       (let ((n (min count (vo-cfg-size d))))
         (declare (type u32 n))
         (vio-cfg-touch d)
         (dotimes (i n) (setf (aref *vio-ccw-buf* i) (vio-cfg-read8 d i leg)))
         (ccw-ok n count)))
      ((= cmd +ccw-write-conf+)
       (let ((n (min count (vo-cfg-size d))) (kept 0))
         (declare (type u32 n kept))
         ;; the whole space comes back: a read-only byte written with its own value is no write
         (dotimes (i n)
           (let ((p (vio-cfg-byte d i leg)))
             (declare (type u32 p))
             (when (or (= (aref (vo-cfg-rw d) p) 1) (/= (aref (vo-cfg d) p) (aref *vio-ccw-buf* i)))
               (setq kept (+ kept (vio-cfg-write8 d i (aref *vio-ccw-buf* i) leg))))))
         (unless (= kept 0) (setf (vo-ev d) +vio-ev-config+))
         (ccw-ok n count)))
      ((= cmd +ccw-write-status+)
       (if (< count 1)
           (ccw-reject d cmd count)
           (let ((old (vo-status d)))
             (declare (type u32 old))
             (if (= (vio-status-write d (aref *vio-ccw-buf* 0)) 1)
                 (progn (setf (vo-status d) old (vo-ev d) +vio-ev-none+) (ccw-reject d cmd count))
                 (ccw-ok 1 count)))))
      ((= cmd +ccw-read-status+)
       (if (< (vo-crev d) 2)
           (ccw-reject d cmd count)
           (progn (setf (aref *vio-ccw-buf* 0) (logand (vo-status d) #xFF)) (ccw-ok 1 count))))
      ((= cmd +ccw-vdev-reset+)
       (vio-reset d)
       (setf (vo-ev d) +vio-ev-reset+)
       (ccw-ok 0 count))
      ((= cmd +ccw-set-ind+)
       (if (or (< count 8) (= (vo-ind-mode d) 2))
           (ccw-reject d cmd count)
           (progn (setf (vo-ind d) (buf-be 0 8) (vo-ind-mode d) 1) (ccw-ok 8 count))))
      ((= cmd +ccw-set-conf-ind+)
       (if (< count 8)
           (ccw-reject d cmd count)
           (progn (setf (vo-cind d) (buf-be 0 8)) (ccw-ok 8 count))))
      ((= cmd +ccw-set-ind-adapter+)
       (if (or (< count 25) (= (vo-ind-mode d) 1))
           (ccw-reject d cmd count)
           (progn (setf (vo-asum d) (buf-be 0 8) (vo-aind d) (buf-be 8 8) (vo-abit d) (buf-be 16 8)
                        (vo-isc d) (aref *vio-ccw-buf* 24) (vo-ind-mode d) 2)
                  (ccw-ok 25 count))))
      (t (ccw-reject d cmd count)))))

(defun sense-id (d)
  "SENSE ID's first 7 bytes in the buffer ([VIRTIO13] 4.3.1)"
  (declare (type vio d))
  (setf (aref *vio-ccw-buf* 0) #xFF
        (aref *vio-ccw-buf* 1) (ash +ccw-cu-type+ -8)
        (aref *vio-ccw-buf* 2) (logand +ccw-cu-type+ #xFF)
        (aref *vio-ccw-buf* 3) (logand (vo-id d) #xFF))
  nil)

(defun vio-ccw-command (d cmd count)
  "channel command CMD on COUNT bytes of *VIO-CCW-BUF* -> unit status | residual << 8 | more-data << 24; the event, if
   any, is VIO-TAKE-EVENT's"
  (declare (type vio d) (type u32 cmd count))
  (setf (vo-ev d) +vio-ev-none+)
  (let ((c (logand cmd #xFF)) (n (min count #xFFFF)))
    (declare (type u32 c n))
    (cond
      ((= c #x03) (ccw-ok 0 n))
      ((= c #x04)
       (dotimes (i (min n 32)) (setf (aref *vio-ccw-buf* i) 0))
       (when (> n 0) (setf (aref *vio-ccw-buf* 0) (vo-sense d)))
       (setf (vo-sense d) 0)
       (ccw-ok 32 n))
      ((= c #xE4)
       (dotimes (i (min n 256)) (setf (aref *vio-ccw-buf* i) 0))
       (sense-id d)
       (ccw-ok 256 n))
      ((= c +ccw-set-virtio-rev+)
       (if (or (/= (vo-crev d) #xFF) (< n 4))
           (ccw-reject d c n)
           (let ((r (buf-be 0 2)) (len (buf-be 2 2)))
             (declare (type u32 r len))
             (if (and (= len 0)
                      (or (and (= r 0) (= (vo-legacy d) 1))
                          (and (= r 1) (= (vo-modern d) 1))
                          (and (= r 2) (= (vo-modern d) 1) (>= (vo-rev d) 11))))
                 (progn (setf (vo-crev d) r) (ccw-ok 4 n))
                 (ccw-reject d c n)))))
      ((and (= (vo-crev d) #xFF) (= (vo-legacy d) 0)) (ccw-reject d c n))
      (t (when (= (vo-crev d) #xFF) (setf (vo-crev d) 0))
         (ccw-virtio d c n)))))

(defun vio-ccw-notify (d data)
  "DIAGNOSE 500h subcode 3 with DATA in GPR 3: an available buffer notification -> its event"
  (declare (type vio d) (type u64 data))
  (vio-notified d (wrap 32 data)))

(defun vio-ccw-sense (d) "the sense byte of the last unit check" (declare (type vio d)) (vo-sense d))

(defun ccw-queue-signal (d q)
  "queue Q's used buffer notification through the indicators ([VIRTIO13] 4.3.3.1)"
  (declare (type vio d) (type u32 q))
  (cond ((= (vo-ind-mode d) 1)
         (if (>= q 64)
             (vio-refuse d +rf-ind+ "queue " (udec q) " has no bit in the 64 classic indicators: not notified")
             (progn (vio-wr d (vo-ind d) 8 (logior (vio-rd d (vo-ind d) 8 1) (ash 1 q)) 1)
                    (vio-ccw-irq d))))
        ((= (vo-ind-mode d) 2)
         (let* ((bit (wrap 64 (+ (vo-abit d) q))) (a (wrap 64 (+ (vo-aind d) (ash bit -3))))
                (s (vio-dma-read8 d (vo-asum d))))
           (declare (type u64 bit a) (type u32 s))
           (vio-dma-write8 d a (logior (vio-dma-read8 d a) (ash #x80 (- (logand bit 7)))))
           (vio-dma-write8 d (vo-asum d) 1)
           (when (= s 0) (vio-ccw-adapter-irq d (vo-isc d)))))
        (t nil))
  nil)

(defun ccw-config-signal (d)
  "the configuration change notification: bit 0 of the configuration indicators"
  (declare (type vio d))
  (unless (= (vo-cind d) 0)
    (vio-wr d (vo-cind d) 8 (logior (vio-rd d (vo-cind d) 8 1) 1) 1)
    (vio-ccw-irq d))
  nil)

(defun ccw-transport-reset (d)
  (declare (type vio d))
  (setf (vo-ind-mode d) 0 (vo-ind d) 0 (vo-cind d) 0 (vo-asum d) 0 (vo-aind d) 0 (vo-abit d) 0 (vo-isc d) 0)
  nil)
