;;;; virtio.lisp - a virtio device: status, feature negotiation, configuration space, its queues' state, DEFVIRTIO.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What every virtio device has, whatever its type and transport
;;;; ([VIRTIO13] 2, 3; the legacy interface of [VIRTIO095] and of the
;;;; "Legacy Interface" sections):
;;;;
;;;;   * The device status ([VIRTIO13] 2.1): ACKNOWLEDGE 1, DRIVER 2,
;;;;     DRIVER_OK 4, FEATURES_OK 8, DEVICE_NEEDS_RESET 40h, FAILED 80h.
;;;;     Writing 0 resets the device (2.4). When FEATURES_OK is written the
;;;;     device checks the features the driver accepted (2.2.2): a subset of
;;;;     those offered, each feature's needs accepted too, and VERSION_1
;;;;     accepted by a device with no legacy interface (6.2: it "MAY fail to
;;;;     operate further"); else FEATURES_OK stays clear (VIO-STATUS-WRITE
;;;;     says so, and the CCW transport also keeps the rest, 4.3.2.3.2).
;;;;   * The features: 128 bits (+VIO-FWORDS+ words of 32), the device
;;;;     type's (0 to 23, 50 to 127) and the transport's (24 to 41, types.lisp),
;;;;     offered by revision (VIO-OFFER). A bit offered on the legacy
;;;;     interface only (VIO-OFFER-LEGACY: 24, 27, a type's legacy bits) is
;;;;     not seen through the modern one. The driver is legacy when it has
;;;;     not accepted VERSION_1 (2.2.3); it then sees bits 0 to 31 only
;;;;     (4.1.4.10), and the rings and the configuration space are in the
;;;;     guest's own byte order (2.5.3, 2.7.3: the machine's VIO-LEGACY-BE).
;;;;   * The configuration space: +VIO-CONFIG+ bytes, little-endian, its
;;;;     fields declared (offset, width, writable by the driver: VIO-FIELD).
;;;;     Through a legacy interface a field of 2, 4 or 8 bytes reads in the
;;;;     guest's order, byte by byte as a whole field would (4.1.4.10). The
;;;;     generation (2.5, 4.1.4.3.1's note): a change the device makes
;;;;     (VIO-CFG-PUT) sets a flag, and the driver's next read of the space
;;;;     increments the generation first, so a driver that reads the
;;;;     generation around its reads sees it change. VIO-CONFIG-NOTIFY sends
;;;;     the configuration change notification (3.2.1), once DRIVER_OK is
;;;;     set *(the gate is this description's: [VIRTIO13] 2.1.2 forbids used
;;;;     buffer notifications before it; [QEMU]'s virtio_notify_config does
;;;;     the same, from memory, unverified)*.
;;;;   * The queues: +VIO-QUEUES+ at most, each with its maximum size
;;;;     (+VIO-QSIZE+ at most), the size the driver chose, its three areas'
;;;;     addresses, its enable, its MSI-X vector, and the device's positions
;;;;     (ring.lisp). A queue is reset alone with RING_RESET (2.6.1): its
;;;;     state back to the default, the vector unmapped (4.1.5.1.2.1).
;;;;   * DEVICE_NEEDS_RESET: a driver error the device cannot go on from (a
;;;;     chain that loops, a readable buffer after a writable one, an index
;;;;     past the table) sets it, said once, and sends the configuration
;;;;     change notification when DRIVER_OK is set (2.1.2); the device takes
;;;;     no more buffers until it is reset.
;;;;
;;;; The machine's hooks (notinline, defined again by the machine, as
;;;; src/dev/bus/css does): VIO-DMA-READ8 and VIO-DMA-WRITE8, which move a
;;;; byte of the guest's memory (by default the core's wide space,
;;;; little-endian, as DEV-DMA-*); VIO-LEGACY-BE, 1 when the legacy interface
;;;; is big-endian (the guest's order: an s390 or a PowerPC); VIO-SIGNAL,
;;;; called when the device's interrupt state changed (an MMIO line, a PCI
;;;; INTx level or a queued MSI-X message); VIO-CCW-IRQ and
;;;; VIO-CCW-ADAPTER-IRQ (ccw.lisp).
;;;;
;;;; The guest's memory: every address that a device uses is the guest's word.
;;;; The machine says once where its memory is (VIO-MEMORY), and nothing is
;;;; read or written outside it: VIO-MEM-P tests a range before the hooks see
;;;; an address of it, so a hook need not. A descriptor's buffer or table, a
;;;; ring or an indicator outside it is a driver error. A device that was given
;;;; no memory reaches none.
;;;;
;;;; Events: a transport's register write returns an event (VIO-EV-*): a
;;;; queue's index (an available buffer notification), the configuration
;;;; written by the driver, the device reset, DRIVER_OK set, a queue reset.
;;;; The device package's NAME-EVENT (from DEFVIRTIO) acts on it; the machine
;;;; passes it on: (blk-event d (vio-pci-write d bar off v mask)). A
;;;; notification has at most as many chains taken as the ring has entries: a
;;;; device's own output may make the next chain available, and so without an
;;;; end. NAME-EVENT then gives the event back, and the machine passes it on
;;;; again at its next turn.

(in-package :dev.bus.virtio)

(defconstant +vio-queues+ 64)
(defconstant +vio-qsize+ 1024)
(defconstant +vio-segs+ 1024)
(defconstant +vio-config+ 256)
(defconstant +vio-fields+ 64)
(defconstant +vio-fwords+ 4)
(defconstant +vio-deps+ 32)
(defconstant +vio-shms+ 3)
(defconstant +vio-mems+ 4)
(defconstant +vio-no-vector+ #xFFFF)

;; the device status ([VIRTIO13] 2.1)
(defconstant +vio-s-acknowledge+ 1)
(defconstant +vio-s-driver+ 2)
(defconstant +vio-s-driver-ok+ 4)
(defconstant +vio-s-features-ok+ 8)
(defconstant +vio-s-needs-reset+ #x40)
(defconstant +vio-s-failed+ #x80)

;; the transports
(defconstant +vio-none+ 0)
(defconstant +vio-pci+ 1)
(defconstant +vio-mmio+ 2)
(defconstant +vio-ccw+ 3)

;; events
(defconstant +vio-ev-none+ #xFFFFFFFF)
(defconstant +vio-ev-config+ #x10000)      ; the driver wrote the configuration space
(defconstant +vio-ev-reset+ #x10001)       ; the device was reset
(defconstant +vio-ev-live+ #x10002)        ; DRIVER_OK was set
(defconstant +vio-ev-qreset+ #x20000)      ; + the queue: the queue was reset (RING_RESET)
(defconstant +vio-later+ #xFFFFFFFF)       ; a request handler's answer: the chain is used later

;; the reasons refused, a bit each of DEV-REFUSED
(defconstant +rf-setup+ 0)
(defconstant +rf-chain+ 1)
(defconstant +rf-config+ 2)
(defconstant +rf-features+ 3)
(defconstant +rf-qsize+ 4)
(defconstant +rf-vector+ 5)
(defconstant +rf-access+ 6)
(defconstant +rf-notify+ 7)
(defconstant +rf-legacy+ 8)
(defconstant +rf-transport+ 9)
(defconstant +rf-width+ 10)
(defconstant +rf-ccw+ 11)
(defconstant +rf-ind+ 12)
(defconstant +rf-qreset+ 13)
(defconstant +rf-pcicfg+ 14)
(defconstant +rf-event+ 15)
(defconstant +rf-shm+ 16)
(defconstant +rf-status+ 17)
(defconstant +rf-qenable+ 18)
(defconstant +rf-stale+ 19)
(defconstant +rf-memory+ 20)

(defstruct (vio (:include dev) (:conc-name vo-))
  ;; what the device is
  (id 0 :type u32)                          ; its virtio device ID (types.lisp)
  (rev 13 :type u32)                        ; the revision it follows: 9 (0.9.5), 10, 11, 12, 13
  (tid 0 :type u32)                         ; its transitional PCI device ID, 0: none
  (pclass #xFF0000 :type u32)               ; its PCI class code
  (svid #x1AF4 :type u32)                   ; its PCI subsystem vendor ID, MMIO's VendorID
  (sid 0 :type u32)                         ; its PCI subsystem ID for the modern interface, 0: 40h + ID
  (transport 0 :type u32)                   ; +VIO-PCI+, +VIO-MMIO+, +VIO-CCW+
  (kind 0 :type u32)                        ; PCI: +VIO-PCI-LEGACY+ ...; MMIO: its version
  (legacy 0 :type u32)                      ; 1: it has the legacy interface
  (modern 1 :type u32)                      ; 1: it has the modern interface
  ;; the features (128 bits): offered, offered on the legacy interface only, accepted by the driver
  (feat (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (lonly (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (drv (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (dep-bit (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (32)))
  (dep-need (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (32)))
  (ndep 0 :type u32)
  (be 0 :type u32)                          ; 1: the rings and the legacy configuration are big-endian now
  ;; the status, the configuration space, its generation
  (status 0 :type u32)
  (gen 0 :type u32)
  (dirty 0 :type u32)                       ; 1: the device changed the space since the driver last read it
  (isr 0 :type u32)                         ; bit 0 a used buffer, bit 1 a configuration change (PCI, MMIO)
  (cfg (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (256)))
  (cfg-rw (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (256)))
  (cfg-size 0 :type u32)
  (fld-off (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))
  (fld-w (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))
  (nfld 0 :type u32)
  ;; the queues
  (nq 0 :type u32)
  (q-max (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))
  (q-size (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))
  (q-on (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))
  (q-desc (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (64)))
  (q-drv (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (64)))
  (q-dev (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (64)))
  (q-vec (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))
  (q-avail (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))
  (q-awrap (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))
  (q-used (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))
  (q-uwrap (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))
  (q-sig (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))
  (q-pfn (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))
  (q-align (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))
  (q-nd (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))
  (q-life (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (64)))  ; times enabled
  (cfg-vec #xFFFF :type u32)
  ;; the transports' selectors
  (dfsel 0 :type u32)
  (gfsel 0 :type u32)
  (qsel 0 :type u32)
  (ev #xFFFFFFFF :type u32)                 ; the last event (VIO-TAKE-EVENT)
  ;; the chain taken last (ring.lisp): its buffers, readable first
  (seg-addr (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (1024)))
  (seg-len (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (1024)))
  (nin 0 :type u32) (nout 0 :type u32)
  (in-len 0 :type u64) (out-len 0 :type u64)
  (head 0 :type u32)                        ; split: the chain's head; packed: its buffer ID
  (ndesc 0 :type u32)                       ; packed: the ring's descriptors it took
  (life 0 :type u32)                        ; its queue's Q-LIFE when it was taken
  (icur 0 :type u32) (ibase 0 :type u64) (ocur 0 :type u32) (obase 0 :type u64)
  ;; PCI (pci.lisp)
  (pcfg (make-pci-cfg) :type pci-cfg)
  (pirq (make-pci-irq) :type pci-irq)
  (nvec 0 :type u32)
  (cap-pcicfg 0 :type u32)                  ; the PCI_CFG capability's offset, 0: none
  (cap-first 0 :type u32)                   ; the first virtio capability's offset
  (vendor-cap 0 :type u32)                  ; a VENDOR_CFG capability's vendor ID, 0: none
  (iosize 0 :type u32)                      ; the legacy I/O BAR's size
  ;; the guest's memory (VIO-MEMORY)
  (nmem 0 :type u32)
  (mem-base (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (4)))
  (mem-len (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (4)))
  ;; shared memory regions (PCI BAR 2, MMIO's SHM registers)
  (nshm 0 :type u32)
  (shm-id (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (3)))
  (shm-off (make-array 3 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (3)))
  (shm-len (make-array 3 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (3)))
  (shmsel 0 :type u32)
  ;; MMIO (mmio.lisp)
  (page 4096 :type u32)                     ; version 1's GuestPageSize
  ;; CCW (ccw.lisp)
  (crev #xFF :type u32)                     ; the revision the driver set, FFh: none yet
  (ind-mode 0 :type u32)                    ; 0 none, 1 classic, 2 adapter
  (ind 0 :type u64) (cind 0 :type u64)
  (asum 0 :type u64) (aind 0 :type u64) (abit 0 :type u64) (isc 0 :type u32)
  (sense 0 :type u32))                      ; sense byte 0 of the last unit check

;;; ---- the machine's hooks -----------------------------------------------------------------

(declaim (notinline vio-dma-read8 vio-dma-write8 vio-legacy-be vio-signal))

(defun vio-dma-read8 (d a)
  "the byte of device D's memory at guest physical address A, which VIO-MEM-P has tested (by default the wide space, as
   DEV-DMA-READ8)"
  (declare (type vio d) (type u64 a) (ignore d))
  (dev-dma-read8 a))

(defun vio-dma-write8 (d a v)
  "byte V written to device D's memory at guest physical address A, which VIO-MEM-P has tested"
  (declare (type vio d) (type u64 a) (type u32 v) (ignore d))
  (dev-dma-write8 a (logand v #xFF))
  nil)

(defun vio-legacy-be (d)
  "1 when the guest's own byte order, that of the legacy interface, is big-endian"
  (declare (type vio d) (ignore d))
  0)

(defun vio-signal (d)
  "device D's interrupt state changed: its MMIO line (DEV-IRQ bit 0), its PCI INTx level, an MSI-X message queued"
  (declare (type vio d) (ignore d))
  nil)

;;; ---- refusals ----------------------------------------------------------------------------

(defmacro vio-refuse (d bit &rest items)
  "say ITEMS the first time device D refuses reason BIT (DEV-REFUSE with the device's ID)"
  `(dev-refuse ,d ,bit "virtio " (udec (vo-id ,d)) ": " ,@items))

;;; ---- guest memory ------------------------------------------------------------------------

(defun vio-memory (d base len)
  "the LEN bytes at guest physical address BASE are memory that device D may reach (+VIO-MEMS+ such regions at most); the
   machine calls it after NAME-SETUP. A buffer or a ring lies in one region"
  (declare (type vio d) (type u64 base len))
  (let ((k (vo-nmem d)))
    (declare (type u32 k))
    (cond ((or (= len 0) (> (- len 1) (- #xFFFFFFFFFFFFFFFF base)))
           (vio-refuse d +rf-setup+ "a memory region of " (hex len 16) " bytes at " (hex base 16)
                       " is empty or passes the end of the 64 bits: left out"))
          ((>= k +vio-mems+)
           (vio-refuse d +rf-setup+ "more than " (udec +vio-mems+) " memory regions: the one at " (hex base 16) " is left out"))
          (t (setf (aref (vo-mem-base d) k) base (aref (vo-mem-len d) k) len (vo-nmem d) (+ k 1)))))
  nil)

(defun vio-mem-p (d a n)
  "the N bytes at guest address A are memory, all of them in one region; no sum here can wrap"
  (declare (type vio d) (type u64 a n))
  (let ((ok nil))
    (dotimes (k (vo-nmem d))
      (let ((base (aref (vo-mem-base d) k)) (len (aref (vo-mem-len d) k)))
        (declare (type u64 base len))
        (when (and (>= a base) (<= (- a base) len) (<= n (- len (- a base)))) (setq ok t))))
    ok))

(defun vio-outside (d a n)
  "the driver has the device reach the N bytes at guest address A, which are no memory: DEVICE_NEEDS_RESET"
  (declare (type vio d) (type u64 a n))
  (vio-refuse d +rf-memory+ (udec n) " bytes at guest address " (hex a 16)
              " are outside the memory that the machine gave the device: DEVICE_NEEDS_RESET")
  (vio-broken d)
  nil)

(defun vio-rd (d a n be)
  "the N-byte value at guest address A, big-endian when BE is 1; 0 and a driver error where that is no memory"
  (declare (type vio d) (type u64 a) (type u32 n be))
  (let ((v 0))
    (declare (type u64 v))
    (if (vio-mem-p d a n)
        (dotimes (i n)
          (let ((b (vio-dma-read8 d (wrap 64 (+ a i)))))
            (declare (type u32 b))
            (setq v (if (= be 1) (logior (wrap 64 (ash v 8)) b) (logior v (wrap 64 (ash b (* 8 i))))))))
        (vio-outside d a n))
    v))

(defun vio-wr (d a n v be)
  "the N-byte value V written at guest address A, big-endian when BE is 1; nothing and a driver error where that is no
   memory"
  (declare (type vio d) (type u64 a v) (type u32 n be))
  (if (vio-mem-p d a n)
      (dotimes (i n)
        (vio-dma-write8 d (wrap 64 (+ a i))
                        (logand (ash v (- (* 8 (if (= be 1) (- n 1 i) i)))) #xFF)))
      (vio-outside d a n))
  nil)

;;; ---- features ----------------------------------------------------------------------------

(defun vio-feat-bit-p (arr bit)
  (declare (type (simple-array (unsigned-byte 32) (4)) arr) (type u32 bit))
  (and (< bit 128) (logbitp (logand bit 31) (aref arr (ash bit -5)))))

(defun vio-offer (d bit)
  "device D offers feature BIT"
  (declare (type vio d) (type u32 bit))
  (when (< bit 128)
    (setf (aref (vo-feat d) (ash bit -5)) (logior (aref (vo-feat d) (ash bit -5)) (ash 1 (logand bit 31)))))
  nil)

(defun vio-offer-legacy (d bit)
  "device D offers feature BIT on its legacy interface only"
  (declare (type vio d) (type u32 bit))
  (when (< bit 32)
    (vio-offer d bit)
    (setf (aref (vo-lonly d) 0) (logior (aref (vo-lonly d) 0) (ash 1 bit))))
  nil)

(defun vio-withdraw (d bit)
  "device D no longer offers feature BIT (the machine's choice, before the driver starts)"
  (declare (type vio d) (type u32 bit))
  (when (< bit 128)
    (let ((m (wrap 32 (lognot (ash 1 (logand bit 31))))))
      (declare (type u32 m))
      (setf (aref (vo-feat d) (ash bit -5)) (logand (aref (vo-feat d) (ash bit -5)) m)
            (aref (vo-lonly d) (ash bit -5)) (logand (aref (vo-lonly d) (ash bit -5)) m))))
  nil)

(defun vio-need (d bit need)
  "feature BIT needs feature NEED: a driver that accepts BIT without NEED does not get FEATURES_OK"
  (declare (type vio d) (type u32 bit need))
  (if (>= (vo-ndep d) +vio-deps+)
      (vio-refuse d +rf-setup+ "more than " (udec +vio-deps+) " feature dependencies: " (udec bit)
                  " needs " (udec need) " is not checked")
      (progn (setf (aref (vo-dep-bit d) (vo-ndep d)) bit (aref (vo-dep-need d) (vo-ndep d)) need)
             (setf (vo-ndep d) (+ (vo-ndep d) 1))))
  nil)

(defun vio-offered-p (d bit)
  (declare (type vio d) (type u32 bit))
  (vio-feat-bit-p (vo-feat d) bit))

(defun vio-has (d bit)
  "feature BIT is negotiated: offered and accepted"
  (declare (type vio d) (type u32 bit))
  (and (vio-feat-bit-p (vo-feat d) bit) (vio-feat-bit-p (vo-drv d) bit)))

(defun vio-legacy-p (d)
  "the driver uses the legacy interface: it has not accepted VERSION_1 ([VIRTIO13] 2.2.3)"
  (declare (type vio d))
  (not (vio-has d +vio-f-version-1+)))

(defun vio-packed-p (d)
  (declare (type vio d))
  (vio-has d +vio-f-ring-packed+))

(defun vio-feature-word (d sel legacy)
  "the offered features' word SEL (bits 32 SEL ..): through the legacy interface (LEGACY 1) bits 0 to 31 only, with the
   legacy-only bits; through the modern one without them"
  (declare (type vio d) (type u32 sel legacy))
  (cond ((>= sel +vio-fwords+) 0)
        ((= legacy 1) (if (= sel 0) (aref (vo-feat d) 0) 0))
        (t (logand (aref (vo-feat d) sel) (wrap 32 (lognot (aref (vo-lonly d) sel)))))))

(defun vio-update-order (d)
  "the byte order of the rings and of the legacy configuration: the guest's while legacy"
  (declare (type vio d))
  (setf (vo-be d) (if (and (vio-legacy-p d) (= (vo-legacy d) 1)) (logand (vio-legacy-be d) 1) 0))
  nil)

(defun vio-driver-features (d sel v legacy)
  "the driver accepts the features V of word SEL; through the legacy interface the words past 0 are 0 (4.1.4.10).
   After FEATURES_OK they are settled (3.1.1, step 5): a queue that is in use would change its ring's format"
  (declare (type vio d) (type u32 sel v legacy))
  (when (logbitp 3 (vo-status d))
    (vio-refuse d +rf-features+ "the driver wrote features after FEATURES_OK ([VIRTIO13] 3.1.1): ignored")
    (return-from vio-driver-features nil))
  (when (< sel +vio-fwords+)
    (setf (aref (vo-drv d) sel) v))
  (when (= legacy 1)
    (dotimes (k (- +vio-fwords+ 1)) (setf (aref (vo-drv d) (+ k 1)) 0)))
  (vio-update-order d)
  nil)

(defun vio-features-ok-p (d)
  "the features accepted are a valid subset ([VIRTIO13] 2.2.2): offered through the modern interface, each one's needs
   accepted, VERSION_1 accepted by a device with no legacy interface (6.2)"
  (declare (type vio d))
  (let ((ok t))
    (dotimes (w +vio-fwords+)
      (unless (= (logand (aref (vo-drv d) w) (wrap 32 (lognot (vio-feature-word d w 0)))) 0)
        (vio-refuse d +rf-features+ "the driver accepted features not offered (word " (udec w) ": "
                    (hex (aref (vo-drv d) w) 8) " of " (hex (vio-feature-word d w 0) 8) "): FEATURES_OK not set")
        (setq ok nil)))
    (dotimes (k (vo-ndep d))
      (when (and (vio-feat-bit-p (vo-drv d) (aref (vo-dep-bit d) k))
                 (not (vio-feat-bit-p (vo-drv d) (aref (vo-dep-need d) k))))
        (vio-refuse d +rf-features+ "the driver accepted feature " (udec (aref (vo-dep-bit d) k)) " without "
                    (udec (aref (vo-dep-need d) k)) ", which it needs: FEATURES_OK not set")
        (setq ok nil)))
    (when (and (= (vo-legacy d) 0) (not (vio-feat-bit-p (vo-drv d) +vio-f-version-1+)))
      (vio-refuse d +rf-features+ "the driver did not accept VERSION_1 and the device has no legacy interface:"
                  " FEATURES_OK not set")
      (setq ok nil))
    ok))

;;; ---- the configuration space ---------------------------------------------------------------

(defun vio-field (d off width rw)
  "a field of WIDTH bytes (1, 2, 4, 8) at OFF of the configuration space; RW 1: the driver writes it"
  (declare (type vio d) (type u32 off width rw))
  (if (or (> (+ off width) +vio-config+) (>= (vo-nfld d) +vio-fields+))
      (vio-refuse d +rf-setup+ "a configuration field at " (udec off) " of " (udec width) " bytes is past the "
                  (udec +vio-config+) " bytes or " (udec +vio-fields+) " fields described")
      (progn
        (setf (aref (vo-fld-off d) (vo-nfld d)) off (aref (vo-fld-w d) (vo-nfld d)) width
              (vo-nfld d) (+ (vo-nfld d) 1)
              (vo-cfg-size d) (max (vo-cfg-size d) (+ off width)))
        (dotimes (i width) (setf (aref (vo-cfg-rw d) (+ off i)) (logand rw 1)))))
  nil)

(defun vio-cfg-get (d off width)
  "the device's view of its configuration field at OFF of WIDTH bytes (little-endian)"
  (declare (type vio d) (type u32 off width))
  (let ((v 0))
    (declare (type u64 v))
    (dotimes (i width)
      (when (< (+ off i) +vio-config+)
        (setq v (logior v (wrap 64 (ash (aref (vo-cfg d) (+ off i)) (* 8 i)))))))
    v))

(defun vio-cfg-put (d off width v)
  "the device sets its configuration field at OFF of WIDTH bytes to V; a change makes the next read move the generation"
  (declare (type vio d) (type u32 off width) (type u64 v))
  (dotimes (i width)
    (when (< (+ off i) +vio-config+)
      (let ((b (logand (ash v (- (* 8 i))) #xFF)))
        (declare (type u32 b))
        (unless (= b (aref (vo-cfg d) (+ off i)))
          (setf (aref (vo-cfg d) (+ off i)) b (vo-dirty d) 1)))))
  nil)

(defun vio-cfg-byte (d off legacy)
  "the byte of the space the driver sees at OFF: through a big-endian legacy interface a field's bytes reversed"
  (declare (type vio d) (type u32 off legacy))
  (let ((p off))
    (declare (type u32 p))
    (when (and (= legacy 1) (= (vo-be d) 1))
      (dotimes (k (vo-nfld d))
        (let ((s (aref (vo-fld-off d) k)) (w (aref (vo-fld-w d) k)))
          (declare (type u32 s w))
          (when (and (> w 1) (>= off s) (< off (+ s w)))
            (setq p (+ s (- w 1 (- off s))))))))
    p))

(defun vio-cfg-touch (d)
  "the driver reads the space: a change since its last read moves the generation first"
  (declare (type vio d))
  (when (= (vo-dirty d) 1)
    (setf (vo-gen d) (wrap 32 (+ (vo-gen d) 1)) (vo-dirty d) 0))
  nil)

(defun vio-cfg-read8 (d off legacy)
  "the driver's read of the space's byte OFF (LEGACY 1: through the legacy interface); past the space 0"
  (declare (type vio d) (type u32 off legacy))
  (if (>= off (vo-cfg-size d))
      0
      (aref (vo-cfg d) (vio-cfg-byte d off legacy))))

(defun vio-cfg-write8 (d off v legacy)
  "the driver's write of byte V at OFF: kept when the field is writable -> 1, else refused once -> 0"
  (declare (type vio d) (type u32 off v legacy))
  (let ((p (if (< off (vo-cfg-size d)) (vio-cfg-byte d off legacy) +vio-config+)))
    (declare (type u32 p))
    (if (and (< p +vio-config+) (= (aref (vo-cfg-rw d) p) 1))
        (progn (setf (aref (vo-cfg d) p) (logand v #xFF)) 1)
        (progn (vio-refuse d +rf-config+ "the driver wrote byte " (udec off)
                           " of the configuration space, which the device does not let it write: ignored")
               0))))

;;; ---- the device's state ------------------------------------------------------------------

(defun vio-queue-clear (d q)
  "queue Q's state at reset ([VIRTIO13] 2.6.1.1.1): the maximum size, no areas, disabled, no vector, positions 0"
  (declare (type vio d) (type u32 q))
  (setf (aref (vo-q-size d) q) (aref (vo-q-max d) q)
        (aref (vo-q-on d) q) 0
        (aref (vo-q-desc d) q) 0 (aref (vo-q-drv d) q) 0 (aref (vo-q-dev d) q) 0
        (aref (vo-q-vec d) q) +vio-no-vector+
        (aref (vo-q-avail d) q) 0 (aref (vo-q-awrap d) q) 1
        (aref (vo-q-used d) q) 0 (aref (vo-q-uwrap d) q) 1
        (aref (vo-q-sig d) q) 0 (aref (vo-q-pfn d) q) 0 (aref (vo-q-align d) q) 4096 (aref (vo-q-nd d) q) 0)
  nil)

(defun vio-init (d id rev)
  "device D, of type ID, following revision REV (9 for 0.9.5, 10 to 13 for 1.0 to 1.3): no feature, no field, no queue,
   no memory"
  (declare (type vio d) (type u32 id rev))
  (dev-reset d)
  (setf (vo-id d) id (vo-rev d) (max 9 (min 13 rev)) (vo-tid d) 0 (vo-pclass d) #xFF0000 (vo-svid d) #x1AF4
        (vo-sid d) 0 (vo-transport d) +vio-none+ (vo-kind d) 0 (vo-legacy d) 0 (vo-modern d) 1
        (vo-ndep d) 0 (vo-cfg-size d) 0 (vo-nfld d) 0 (vo-nq d) 0 (vo-nshm d) 0 (vo-nmem d) 0 (vo-vendor-cap d) 0
        (vo-gen d) 0 (vo-dirty d) 0 (vo-refused d) 0)
  (unless (= rev (vo-rev d))
    (vio-refuse d +rf-setup+ "revision " (udec rev) " is not one of 9 (0.9.5), 10 to 13 (1.0 to 1.3): "
                (udec (vo-rev d)) " is used"))
  (dotimes (w +vio-fwords+) (setf (aref (vo-feat d) w) 0 (aref (vo-lonly d) w) 0 (aref (vo-drv d) w) 0))
  (dotimes (i +vio-config+) (setf (aref (vo-cfg d) i) 0 (aref (vo-cfg-rw d) i) 0))
  (dotimes (q +vio-queues+) (setf (aref (vo-q-max d) q) 0) (vio-queue-clear d q))
  nil)

(defun vio-queue (d q max)
  "device D has queue Q of MAX entries at most (+VIO-QSIZE+ at most)"
  (declare (type vio d) (type u32 q max))
  (cond ((>= q +vio-queues+)
         (vio-refuse d +rf-setup+ "queue " (udec q) " is past the " (udec +vio-queues+) " queues described"))
        (t (when (> max +vio-qsize+)
             (vio-refuse d +rf-setup+ "a queue of " (udec max) " entries: " (udec +vio-qsize+) " are described"))
           (setf (aref (vo-q-max d) q) (min max +vio-qsize+) (vo-nq d) (max (vo-nq d) (+ q 1)))
           (vio-queue-clear d q)))
  nil)

(defun vio-shm (d id len)
  "a shared memory region ([VIRTIO12] 2.10) of ID and LEN bytes; its place is the transport's (PCI BAR 2, MMIO's
   SHMBase given by the machine)"
  (declare (type vio d) (type u32 id) (type u64 len))
  (if (>= (vo-nshm d) +vio-shms+)
      (vio-refuse d +rf-shm+ "more than " (udec +vio-shms+) " shared memory regions: region " (udec id) " is left out")
      (let ((k (vo-nshm d)))
        (declare (type u32 k))
        (setf (aref (vo-shm-id d) k) id (aref (vo-shm-len d) k) len (aref (vo-shm-off d) k) 0 (vo-nshm d) (+ k 1))))
  nil)

(defun vio-offer-transport (d)
  "the device-independent features the device offers on its transport and interfaces, by revision ([VIRTIO13] 6)"
  (declare (type vio d))
  (let ((rev (vo-rev d)) (tr (vo-transport d)))
    (declare (type u32 rev tr))
    (when (= (vo-legacy d) 1)
      (vio-offer-legacy d +vio-f-notify-on-empty+)
      (vio-offer-legacy d +vio-f-any-layout+))
    (vio-offer d +vio-f-indirect-desc+)
    (vio-offer d +vio-f-event-idx+)
    (when (and (= (vo-modern d) 1) (>= rev 10))
      (vio-offer d +vio-f-version-1+)
      (when (>= rev 11)
        (vio-offer d +vio-f-ring-packed+)
        (vio-offer d +vio-f-notification-data+))
      (when (>= rev 12)
        (unless (= tr +vio-ccw+) (vio-offer d +vio-f-ring-reset+))      ; 4.3.4
        (when (= tr +vio-pci+) (vio-offer d +vio-f-notif-config-data+))))
    ;; a type's bits the transport does not carry
    (when (or (< rev 11) (= (vo-modern d) 0))
      (dotimes (b 9) (vio-withdraw d (+ 33 b))))
    (when (vio-offered-p d +vio-f-sr-iov+)
      (vio-refuse d +rf-transport+ "SR_IOV is not described (no SR-IOV capability): not offered")
      (vio-withdraw d +vio-f-sr-iov+))
    (when (vio-offered-p d +vio-f-admin-vq+)
      (vio-refuse d +rf-transport+ "ADMIN_VQ (administration virtqueues, [VIRTIO13] 2.13) is not described:"
                  " not offered")
      (vio-withdraw d +vio-f-admin-vq+)))
  nil)

(defun vio-reset (d)
  "the device reset ([VIRTIO13] 2.4): status 0, no feature accepted, every queue at its default, no interrupt"
  (declare (type vio d))
  (setf (vo-status d) 0 (vo-isr d) 0 (vo-cfg-vec d) +vio-no-vector+ (vo-dfsel d) 0 (vo-gfsel d) 0 (vo-qsel d) 0
        (vo-nin d) 0 (vo-nout d) 0 (vo-in-len d) 0 (vo-out-len d) 0 (vo-shmsel d) 0)
  (dotimes (w +vio-fwords+) (setf (aref (vo-drv d) w) 0))
  (dotimes (q +vio-queues+) (vio-queue-clear d q))
  (vio-update-order d)
  (vio-transport-reset d)
  nil)

(defun vio-status-write (d v)
  "the driver writes the status V -> 1 when it set FEATURES_OK and the device refused it (the status is then kept
   without FEATURES_OK), else 0; the event (VIO-TAKE-EVENT) is the reset, DRIVER_OK set, or none"
  (declare (type vio d) (type u32 v))
  (setf (vo-ev d) +vio-ev-none+)
  (if (= (logand v #xFF) 0)
      (progn (vio-reset d) (setf (vo-ev d) +vio-ev-reset+) 0)
      (let* ((old (vo-status d)) (new (logand v #xFF)) (up (logand new (wrap 32 (lognot old)))) (bad 0))
        (declare (type u32 old new up bad))
        (unless (= (logand old (wrap 32 (lognot new)) (wrap 32 (lognot +vio-s-needs-reset+))) 0)
          (vio-refuse d +rf-status+ "the driver cleared status bits " (hex (logand old (wrap 32 (lognot new))) 2)
                      " ([VIRTIO13] 2.1.1 forbids it): kept as written"))
        (when (and (logbitp 3 up) (not (vio-features-ok-p d)))
          (setq new (logand new (wrap 32 (lognot +vio-s-features-ok+))) bad 1))
        ;; DEVICE_NEEDS_RESET is the device's: the driver's write keeps it
        (setf (vo-status d) (logior (logand new (wrap 32 (lognot +vio-s-needs-reset+)))
                                    (logand old +vio-s-needs-reset+)))
        (when (logbitp 2 (logand (vo-status d) (wrap 32 (lognot old))))
          (setf (vo-ev d) +vio-ev-live+))
        bad)))

(defun vio-take-event (d)
  "the event of the last status write or CCW command, then none"
  (declare (type vio d))
  (let ((e (vo-ev d)))
    (declare (type u32 e))
    (setf (vo-ev d) +vio-ev-none+)
    e))

(defun vio-live-p (d)
  "the device may take buffers: DRIVER_OK set ([VIRTIO13] 2.1.2), or the legacy interface in use, which a driver may
   use before it (3.1.2) on a device that has one: a driver that has accepted nothing yet looks legacy to a modern
   device too. Not with DEVICE_NEEDS_RESET"
  (declare (type vio d))
  (and (not (logbitp 6 (vo-status d)))
       (or (logbitp 2 (vo-status d)) (and (= (vo-legacy d) 1) (vio-legacy-p d)))))

(defun vio-queue-enable (d q)
  "queue Q enabled from its areas: the device's positions from the start ([VIRTIO13] 2.6.1.2). A chain taken before is not
   one of this ring's (VIO-PUSH)"
  (declare (type vio d) (type u32 q))
  (setf (aref (vo-q-on d) q) 1
        (aref (vo-q-life d) q) (wrap 32 (+ (aref (vo-q-life d) q) 1))
        (aref (vo-q-avail d) q) 0 (aref (vo-q-awrap d) q) 1
        (aref (vo-q-used d) q) 0 (aref (vo-q-uwrap d) q) 1 (aref (vo-q-sig d) q) 0)
  nil)

(defun vio-queue-legacy (d q addr align)
  "queue Q placed by a legacy interface at ADDR ([VIRTIO13] 2.7.2): the descriptors, the available ring after them, the
   used ring at the next multiple of ALIGN; ADDR 0: the queue is no longer used"
  (declare (type vio d) (type u32 q align) (type u64 addr))
  (if (= addr 0)
      (vio-queue-clear d q)
      (let* ((n (aref (vo-q-size d) q)) (a (max align 1))
             (avail (wrap 64 (+ addr (* 16 n))))
             (used (wrap 64 (logand (+ avail (* 2 (+ 3 n)) (- a 1)) (lognot (- a 1))))))
        (declare (type u32 n a) (type u64 avail used))
        (setf (aref (vo-q-desc d) q) addr (aref (vo-q-drv d) q) avail (aref (vo-q-dev d) q) used
              (aref (vo-q-align d) q) a)
        (vio-queue-enable d q)))
  nil)

(defun vio-queue-size-ok-p (d q n)
  "N is a size the driver may give queue Q: 1 to its maximum, a power of 2 unless the ring is packed
   ([VIRTIO13] 4.1.4.3.2, 2.7)"
  (declare (type vio d) (type u32 q n))
  (if (and (> n 0) (<= n (aref (vo-q-max d) q))
           (or (vio-packed-p d) (= (logand n (- n 1)) 0)))
      t
      (progn (vio-refuse d +rf-qsize+ "the driver gave queue " (udec q) " the size " (udec n) " (its maximum "
                         (udec (aref (vo-q-max d) q)) ", a power of 2 for a split ring): ignored")
             nil)))

(defun vio-queue-reset (d q)
  "queue Q reset alone (RING_RESET, [VIRTIO13] 2.6.1) -> its event"
  (declare (type vio d) (type u32 q))
  (if (vio-has d +vio-f-ring-reset+)
      (progn (vio-queue-clear d q) (+ +vio-ev-qreset+ q))
      (progn (vio-refuse d +rf-qreset+ "the driver reset queue " (udec q) " without RING_RESET: ignored")
             +vio-ev-none+)))

(defun vio-notified (d v)
  "an available buffer notification of value V ([VIRTIO13] 2.9: the queue's index, with NOTIFICATION_DATA its next
   offset and wrap in bits 16-31, kept; with NOTIF_CONFIG_DATA the queue's config data, its index here) -> its event"
  (declare (type vio d) (type u32 v))
  (let ((q (logand v #xFFFF)))
    (declare (type u32 q))
    (if (or (>= q (vo-nq d)) (= (aref (vo-q-max d) q) 0))
        (progn (vio-refuse d +rf-notify+ "the driver notified queue " (udec q) ", which the device does not have")
               +vio-ev-none+)
        (progn (setf (aref (vo-q-nd d) q) v) q))))

;;; ---- DEFVIRTIO -----------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vio-sym (fmt &rest args)
    (intern (apply #'format nil fmt (mapcar (lambda (a) (if (symbolp a) (symbol-name a) a)) args)) *package*)))

(defmacro defvirtio (name &key type id (class #xFF0000) subsystem in-order features offer needs config queues
                                (queue-size 256) request kick config-write reset live queue-reset)
  "a virtio device type as a device package gives it:
     :type        its keyword in types.lisp (or :id, a number)
     :class       its PCI class code
     :features    ((FEATURE BIT :since REV [:legacy t]) ...): the type's feature bits, the revision that added each
                  (9 to 13), :legacy t a bit of the legacy interface only; +NAME-F-FEATURE+ is its bit
     :offer       the FEATURE names this description implements (offered when the device's revision has them)
     :needs       ((FEATURE NEEDED) ...): a feature that needs another
     :in-order    t: the device uses buffers in the order they were made available (IN_ORDER, 1.1+)
     :config      ((FIELD OFFSET WIDTH [:rw t] [:init V]) ...): its configuration space; +NAME-CFG-FIELD+ is its
                  offset, NAME-CFG-FIELD and NAME-CFG-SET-FIELD read and set it (the device's view)
     :queues      N, or (FIELD MUL ADD): MUL x the field's value (set by :init) + ADD queues
     :queue-size  each queue's maximum size
     :request     (FN d q): a chain of queue Q taken (VIO-POP); -> the bytes written, or +VIO-LATER+ when it kept VIO-CHAIN
     :kick        (FN d q): called for an available buffer notification instead of taking chains (a receive queue)
     :config-write, :reset, :live: (FN d) on the driver's configuration write, the device reset, DRIVER_OK
     :queue-reset (FN d q) on a queue reset
   It defines NAME-SETUP (d rev), and NAME-EVENT (d ev) -> the event to pass on again at the machine's next turn, or
   +VIO-EV-NONE+."
  (let* ((e (and type (vio-type type)))
         (vid (or id (second e) (error "defvirtio ~A: no :type or :id" name)))
         (tid (or (sixth e) 0))
         (d (vio-sym "D")) (ev (vio-sym "EV")) (q (vio-sym "Q")) (len (vio-sym "LEN")) (rev (vio-sym "REV"))
         (left (vio-sym "LEFT")) (chain (vio-sym "CHAIN")) (again (vio-sym "AGAIN"))
         (fbit (lambda (f) (or (second (find (symbol-name f) features :key (lambda (x) (symbol-name (first x)))
                                             :test #'string=))
                               (error "defvirtio ~A: no feature ~A" name f))))
         (cfield (lambda (f) (or (find (symbol-name f) config :key (lambda (x) (symbol-name (first x)))
                                       :test #'string=)
                                 (error "defvirtio ~A: no configuration field ~A" name f)))))
    `(progn
       (defconstant ,(vio-sym "+~A-ID+" name) ,vid)
       ,@(mapcar (lambda (f) `(defconstant ,(vio-sym "+~A-F-~A+" name (first f)) ,(second f))) features)
       ,@(mapcar (lambda (c) `(defconstant ,(vio-sym "+~A-CFG-~A+" name (first c)) ,(second c))) config)
       (defconstant ,(vio-sym "+~A-CFG-SIZE+" name)
         ,(reduce #'max (mapcar (lambda (c) (+ (second c) (third c))) config) :initial-value 0))
       ,@(mapcan (lambda (c)
                   (destructuring-bind (field off width &key rw init) c
                     (declare (ignore rw init))
                     (list `(defun ,(vio-sym "~A-CFG-~A" name field) (,d)
                              (declare (type vio ,d))
                              (vio-cfg-get ,d ,off ,width))
                           `(defun ,(vio-sym "~A-CFG-SET-~A" name field) (,d v)
                              (declare (type vio ,d) (type u64 v))
                              (vio-cfg-put ,d ,off ,width v)))))
                 config)
       (defun ,(vio-sym "~A-SETUP" name) (,d ,rev)
         ,(format nil "a ~A of revision REV (9 to 13): its features, configuration fields and queues" name)
         (declare (type vio ,d) (type u32 ,rev))
         (vio-init ,d ,vid ,rev)
         (setf (vo-tid ,d) ,tid (vo-pclass ,d) ,class ,@(and subsystem `((vo-sid ,d) ,subsystem)))
         ,@(mapcar (lambda (f)
                     (let ((spec (find (symbol-name f) features :key (lambda (x) (symbol-name (first x)))
                                       :test #'string=)))
                       (unless spec (error "defvirtio ~A: :offer names no feature ~A" name f))
                       (destructuring-bind (fname bit &key (since 10) legacy) spec
                         (declare (ignore fname))
                         `(when (>= (vo-rev ,d) ,since)
                            ,(if legacy `(vio-offer-legacy ,d ,bit) `(vio-offer ,d ,bit))))))
                   offer)
         ,@(and in-order `((when (>= (vo-rev ,d) 11) (vio-offer ,d +vio-f-in-order+))))
         ,@(mapcar (lambda (n) `(vio-need ,d ,(funcall fbit (first n)) ,(funcall fbit (second n)))) needs)
         ,@(mapcan (lambda (c)
                     (destructuring-bind (field off width &key rw init) c
                       (declare (ignore field))
                       (cons `(vio-field ,d ,off ,width ,(if rw 1 0))
                             (and init `((vio-cfg-put ,d ,off ,width ,init))))))
                   config)
         ,(if (consp queues)
              (let ((c (funcall cfield (first queues))))
                `(dotimes (,q (min +vio-queues+ (+ (* ,(or (second queues) 1) (vio-cfg-get ,d ,(second c) ,(third c)))
                                                  ,(or (third queues) 0))))
                   (vio-queue ,d ,q ,queue-size)))
              `(dotimes (,q ,(or queues 0)) (vio-queue ,d ,q ,queue-size)))
         (setf (vo-dirty ,d) 0)
         nil)
       (defun ,(vio-sym "~A-EVENT" name) (,d ,ev)
         ,(format nil "the ~A acts on a transport's event EV -> EV, to be passed on again later, or none" name)
         (declare (type vio ,d) (type u32 ,ev))
         (let ((,again +vio-ev-none+))
           (declare (type u32 ,again))
           (cond ((< ,ev #x10000)
                  ,(if kick
                       `(,kick ,d ,ev)
                       ;; a ring's worth of chains and no more: what a request writes may make the next one available
                       `(let ((,left (if (vio-queue-ready-p ,d ,ev) (aref (vo-q-size ,d) ,ev) 0)))
                          (declare (type u32 ,left))
                          (loop while (and (> ,left 0) (vio-pop ,d ,ev))
                                do (let* ((,chain (vio-chain ,d)) (,len ,(if request `(,request ,d ,ev) 0)))
                                     (declare (type u64 ,chain) (type u32 ,len))
                                     (setq ,left (- ,left 1))
                                     (unless (= ,len +vio-later+) (vio-push ,d ,ev ,chain ,len))))
                          (vio-flush ,d ,ev)
                          (when (and (= ,left 0) (vio-more-p ,d ,ev)) (setq ,again ,ev)))))
                 ((= ,ev +vio-ev-config+) ,(if config-write `(,config-write ,d) nil))
                 ((= ,ev +vio-ev-reset+) ,(if reset `(,reset ,d) nil))
                 ((= ,ev +vio-ev-live+) ,(if live `(,live ,d) nil))
                 ((and (>= ,ev +vio-ev-qreset+) (< ,ev (+ +vio-ev-qreset+ #x10000)))
                  ,(if queue-reset `(,queue-reset ,d (- ,ev +vio-ev-qreset+)) nil))
                 (t nil))
           ,again)))))
