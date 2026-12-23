;;;; mmio.lisp - virtio over MMIO: version 1 (legacy, page-based queues) and version 2 (1.0+), the register map.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A virtio device as a block of memory-mapped registers ([VIRTIO13] 4.2;
;;;; the offsets agree with [LNXVIRTIO]'s virtio_mmio.h), little-endian,
;;;; with one interrupt line (DEV-IRQ bit 0, up while InterruptStatus is not
;;;; 0, 4.2.3.4):
;;;;
;;;;   000h MagicValue 74726976h ("virt"); 004h Version, 1 or 2; 008h
;;;;   DeviceID; 00Ch VendorID (the device's subsystem vendor, 1AF4h unless
;;;;   the machine gives another); 010h DeviceFeatures, 014h its select; 020h
;;;;   DriverFeatures, 024h its select; 030h QueueSel; 034h QueueSizeMax;
;;;;   038h QueueSize; 050h QueueNotify; 060h InterruptStatus (bit 0 a used
;;;;   buffer, bit 1 a configuration change); 064h InterruptACK; 070h Status;
;;;;   100h on the configuration space.
;;;;   Version 1 only (4.2.4): 028h GuestPageSize, 03Ch QueueAlign, 040h
;;;;   QueuePFN (the queue's page; the legacy layout of 2.7.2 aligned to
;;;;   QueueAlign; 0 stops the queue). The configuration space is in the
;;;;   guest's order (2.5.3) and the device has only the legacy interface.
;;;;   Version 2 only (4.2.2): 044h QueueReady, 080h-0A4h the three areas'
;;;;   addresses, 0ACh SHMSel with 0B0h-0BCh the region's length and base
;;;;   (1.2+; a region the device lacks reads length and base all ones),
;;;;   0C0h QueueReset (1.2+, RING_RESET; it reads 0, the reset being done at
;;;;   once), 0FCh ConfigGeneration. QueueReady 0 stops the queue (4.2.2.2).
;;;;
;;;; The control registers take 32-bit accesses only (4.2.2.2): a write of
;;;; another width is refused, said once, and ignored; a read gives the whole
;;;; word whatever its lanes. The configuration space takes any.
;;;; ADMIN_VQ is not on MMIO (4.2.5). A shared memory region's base is the
;;;; machine's (VIO-MMIO-SHM-BASE).

(in-package :dev.bus.virtio)

(defconstant +vio-mmio-magic+ #x74726976)

(defun vio-mmio-init (d version)
  "device D (its type's NAME-SETUP done) as a virtio-mmio block of VERSION 1 (legacy) or 2; reset"
  (declare (type vio d) (type u32 version))
  (let ((v (if (= version 1) 1 2)))
    (declare (type u32 v))
    (unless (= v version)
      (vio-refuse d +rf-setup+ "virtio-mmio version " (udec version) " does not exist (1 or 2): version 2"))
    (when (and (= v 2) (< (vo-rev d) 10))
      (vio-refuse d +rf-legacy+ "the 0.9.5 draft has only virtio-mmio version 1: version 1")
      (setq v 1))
    (setf (vo-transport d) +vio-mmio+ (vo-kind d) v
          (vo-legacy d) (if (= v 1) 1 0) (vo-modern d) (if (= v 2) 1 0)))
  (dotimes (k (vo-nshm d)) (setf (aref (vo-shm-off d) k) #xFFFFFFFFFFFFFFFF))
  (vio-offer-transport d)
  (vio-reset d)
  nil)

(defun vio-mmio-set-vendor (d vendor)
  "the VendorID register's value"
  (declare (type vio d) (type u32 vendor))
  (setf (vo-svid d) vendor)
  nil)

(defun vio-mmio-shm-base (d k base)
  "shared memory region K is at guest physical address BASE (the machine's map)"
  (declare (type vio d) (type u32 k) (type u64 base))
  (when (< k (vo-nshm d)) (setf (aref (vo-shm-off d) k) base))
  nil)

(defun mmio-irq-update (d)
  (declare (type vio d))
  (setf (vo-irq d) (if (= (logand (vo-isr d) 3) 0) 0 1))
  (vio-signal d)
  nil)

(defun mmio-shm (d)
  "the region SHMSel selects, or +VIO-SHMS+"
  (declare (type vio d))
  (let ((k +vio-shms+))
    (declare (type u32 k))
    (dotimes (i (vo-nshm d)) (when (= (aref (vo-shm-id d) i) (vo-shmsel d)) (setq k i)))
    k))

(defun vio-mmio-read (d off mask)
  "the word at byte OFF of the block, lanes MASK read"
  (declare (type vio d) (type u32 off mask))
  (let* ((o (logand off #xFFC)) (v1 (= (vo-kind d) 1)) (q (vo-qsel d)) (qv (< q (vo-nq d)))
         (shm (and (not v1) (>= (vo-rev d) 12))))
    (declare (type u32 o q))
    (if (>= o #x100)
        (cfg-lanes-read d #x100 o mask (if v1 1 0))
        (case o
          (#x000 +vio-mmio-magic+)
          (#x004 (vo-kind d))
          (#x008 (vo-id d))
          (#x00C (vo-svid d))
          (#x010 (vio-feature-word d (vo-dfsel d) (if v1 1 0)))
          (#x034 (if qv (aref (vo-q-max d) q) 0))
          (#x040 (if (and v1 qv) (aref (vo-q-pfn d) q) 0))
          (#x044 (if (and (not v1) qv) (aref (vo-q-on d) q) 0))
          (#x060 (logand (vo-isr d) 3))
          (#x070 (vo-status d))
          (#x0B0 (let ((k (mmio-shm d))) (if (and shm (< k (vo-nshm d))) (wrap 32 (aref (vo-shm-len d) k)) (if shm #xFFFFFFFF 0))))
          (#x0B4 (let ((k (mmio-shm d))) (if (and shm (< k (vo-nshm d))) (wrap 32 (ash (aref (vo-shm-len d) k) -32)) (if shm #xFFFFFFFF 0))))
          (#x0B8 (let ((k (mmio-shm d))) (if (and shm (< k (vo-nshm d))) (wrap 32 (aref (vo-shm-off d) k)) (if shm #xFFFFFFFF 0))))
          (#x0BC (let ((k (mmio-shm d))) (if (and shm (< k (vo-nshm d))) (wrap 32 (ash (aref (vo-shm-off d) k) -32)) (if shm #xFFFFFFFF 0))))
          (#x0FC (if v1 0 (vo-gen d)))
          (t 0)))))

(defun vio-mmio-write (d off v mask)
  "the word at byte OFF of the block written V in lanes MASK -> the event"
  (declare (type vio d) (type u32 off v mask))
  (let* ((o (logand off #xFFC)) (v1 (= (vo-kind d) 1)) (q (vo-qsel d)) (qv (< q (vo-nq d))) (ev +vio-ev-none+))
    (declare (type u32 o q ev))
    (cond ((>= o #x100) (setq ev (cfg-lanes-write d #x100 o v mask (if v1 1 0))))
          ((/= mask #xFFFFFFFF)
           (vio-refuse d +rf-width+ "the driver wrote register " (hex o 3) " of virtio-mmio with lanes " (hex mask 8)
                       " ([VIRTIO13] 4.2.2.2: 32-bit accesses only): ignored"))
          (t
           (case o
             (#x014 (setf (vo-dfsel d) v))
             (#x020 (vio-driver-features d (vo-gfsel d) v (if v1 1 0)))
             (#x024 (setf (vo-gfsel d) v))
             (#x028 (when v1 (setf (vo-page d) v)))
             (#x030 (setf (vo-qsel d) v))
             (#x038 (when (and qv (vio-queue-size-ok-p d q v)) (setf (aref (vo-q-size d) q) v)))
             (#x03C (when (and v1 qv) (setf (aref (vo-q-align d) q) v)))
             (#x040 (when (and v1 qv)
                      (let ((align (aref (vo-q-align d) q)))
                        (declare (type u32 align))
                        (vio-queue-legacy d q (wrap 64 (* v (vo-page d))) align)
                        (setf (aref (vo-q-pfn d) q) v))))
             (#x044 (when (and (not v1) qv)
                      (cond ((= v 0) (setf (aref (vo-q-on d) q) 0))
                            ((= (aref (vo-q-on d) q) 0) (vio-queue-enable d q))
                            (t nil))))
             (#x050 (setq ev (vio-notified d (if (vio-has d +vio-f-notification-data+) v (logand v #xFFFF)))))
             (#x064 (setf (vo-isr d) (logand (vo-isr d) (wrap 32 (lognot v)))) (mmio-irq-update d))
             (#x070 (vio-status-write d v) (setq ev (vio-take-event d)))
             (#x080 (when (and (not v1) qv) (setf (aref (vo-q-desc d) q) (set-half (aref (vo-q-desc d) q) v mask 0))))
             (#x084 (when (and (not v1) qv) (setf (aref (vo-q-desc d) q) (set-half (aref (vo-q-desc d) q) v mask 1))))
             (#x090 (when (and (not v1) qv) (setf (aref (vo-q-drv d) q) (set-half (aref (vo-q-drv d) q) v mask 0))))
             (#x094 (when (and (not v1) qv) (setf (aref (vo-q-drv d) q) (set-half (aref (vo-q-drv d) q) v mask 1))))
             (#x0A0 (when (and (not v1) qv) (setf (aref (vo-q-dev d) q) (set-half (aref (vo-q-dev d) q) v mask 0))))
             (#x0A4 (when (and (not v1) qv) (setf (aref (vo-q-dev d) q) (set-half (aref (vo-q-dev d) q) v mask 1))))
             (#x0AC (setf (vo-shmsel d) v))
             (#x0C0 (when (and (not v1) qv (= v 1) (>= (vo-rev d) 12)) (setq ev (vio-queue-reset d q))))
             (t nil))))
    ev))

(defun mmio-signal (d bit)
  "a notification: InterruptStatus bit BIT, the line up ([VIRTIO13] 4.2.3.4)"
  (declare (type vio d) (type u32 bit))
  (setf (vo-isr d) (logior (vo-isr d) bit))
  (mmio-irq-update d))

(defun mmio-transport-reset (d)
  "InterruptStatus cleared ([VIRTIO13] 4.2.2.1), every queue's PFN and ready bit cleared (virtio.lisp); GuestPageSize
   kept (a driver may write it before it resets the device)"
  (declare (type vio d))
  (setf (vo-isr d) 0)
  (mmio-irq-update d))
