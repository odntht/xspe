;;;; virtio.lisp - tests of virtio: an echo device on every transport, the split and packed rings, their tricky rules.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; An echo device of the test's own (DEFVIRTIO, the entropy source's ID 4
;;;; and transitional PCI ID 1005h, one queue of 16, a configuration space
;;;; of a writable 32-bit field at 0 and a 16-bit one at 4) copies a chain's
;;;; readable bytes to its writable ones. Guest memory is the test's array
;;;; of 128 KiB behind the hooks, which count an address outside it: the
;;;; package has to test each one before a hook sees it. Each value from the section of the source
;;;; the label names ([VIRTIO13] unless said):
;;;;  - modern PCI (4.1): the IDs, the capability list, the features of
;;;;    revision 1.3 on PCI, FEATURES_OK refused (2.2.2, 6.2); the split ring
;;;;    (2.7) with INTx and the ISR (4.1.4.5), NO_INTERRUPT (2.7.7), EVENT_IDX
;;;;    (2.7.10, avail_event, used_event) with the indices across 2^16,
;;;;    indirect descriptors (2.7.5.3), the driver errors that set
;;;;    DEVICE_NEEDS_RESET (2.1.2);
;;;;  - the packed ring (2.8) with MSI-X (4.1.5): the used descriptor's flags,
;;;;    the wrap counters over a lap, event suppression DESC with an event in
;;;;    the lap before (2.8.10), DISABLE, the configuration vector;
;;;;  - legacy PCI of the 0.9.5 draft (4.1.4.10, [VIRTIO095] 2) with a
;;;;    big-endian guest: the legacy layout (2.7.2), the ring and the
;;;;    configuration space in the guest's order (2.5.3);
;;;;  - MMIO version 1 and version 2 (4.2): the registers, ConfigGeneration,
;;;;    QueueReset, a 16-bit access refused;
;;;;  - CCW (4.3): SENSE ID, SET_VIRTIO_REV, the features, the status,
;;;;    rejects and BASIC SENSE, adapter indicators with the summary; revision
;;;;    0 with classic indicators and a big-endian guest;
;;;;  - a driver that lies: chains, indices, addresses and selectors; buffers,
;;;;    tables, rings and indicators outside the memory; requests
;;;;    that each make the next one available, on both rings, of which a
;;;;    notification takes a ring's worth;
;;;;  - a device that keeps its chains (SLOW), and uses one after a reset of the
;;;;    device or of the queue (2.4.1, 2.6.1.1.1);
;;;;  - a device of two queues (DUO), whose chain in hand outlives a look at the
;;;;    other queue.

(in-package :dev.bus.virtio)

(declaim (type u32 *fails* *test-be* *signals* *ccw-irqs* *ccw-airs* *ccw-isc* *be* *echoes* *outside*) (type u64 *kept*)
         (type u64 *rd* *ra* *ru*) (type u32 *rn*))
(defparameter *fails* 0)
(defparameter *test-be* 0)
(defparameter *signals* 0)
(defparameter *ccw-irqs* 0)
(defparameter *ccw-airs* 0)
(defparameter *ccw-isc* 0)
(defparameter *rd* 0)                       ; the split ring under test: descriptors, available, used, size, order
(defparameter *ra* 0)
(defparameter *ru* 0)
(defparameter *rn* 16)
(defparameter *be* 0)
(defparameter *echoes* 0)                   ; the chains that ECHO-REQ had
(defparameter *outside* 0)                  ; the hooks' calls with an address outside the memory
(defparameter *kept* 0)                     ; the chain that SLOW-REQ keeps

(declaim (type (simple-array u8 (131072)) *mem*))
(defparameter *mem* (make-array 131072 :element-type 'u8 :initial-element 0))

(declaim (type vio *d*))
(defparameter *d* (make-vio))

;;; ---- the machine's hooks -----------------------------------------------------------------

(defconstant +mem+ 131072)

(defun vio-dma-read8 (d a)
  (declare (type vio d) (type u64 a) (ignore d))
  (if (< a +mem+)
      (aref *mem* (logand a #x1FFFF))
      (progn (setq *outside* (+ *outside* 1)) 0)))

(defun vio-dma-write8 (d a v)
  (declare (type vio d) (type u64 a) (type u32 v) (ignore d))
  (if (< a +mem+)
      (setf (aref *mem* (logand a #x1FFFF)) (logand v #xFF))
      (setq *outside* (+ *outside* 1)))
  nil)

(defun vio-legacy-be (d) (declare (type vio d) (ignore d)) *test-be*)
(defun vio-signal (d) (declare (type vio d) (ignore d)) (setq *signals* (+ *signals* 1)) nil)
(defun vio-ccw-irq (d) (declare (type vio d) (ignore d)) (setq *ccw-irqs* (+ *ccw-irqs* 1)) nil)
(defun vio-ccw-adapter-irq (d isc)
  (declare (type vio d) (type u32 isc) (ignore d))
  (setq *ccw-airs* (+ *ccw-airs* 1) *ccw-isc* isc)
  nil)

;;; ---- the echo device -----------------------------------------------------------------------

(defun echo-req (d q)
  "the chain's readable bytes copied to its writable ones -> the bytes written"
  (declare (type vio d) (type u32 q) (ignore q))
  (let ((n (wrap 32 (min (vio-in-len d) (vio-out-len d)))))
    (declare (type u32 n))
    (setq *echoes* (+ *echoes* 1))
    (dotimes (i n) (vio-out8 d i (vio-in8 d i)))
    n))

(defvirtio echo :type :rng :queues 1 :queue-size 16
  :config ((word 0 4 :rw t :init #x11223344) (half 4 2 :init #x5566))
  :request echo-req)

(defun echo-new (rev)
  "an echo device of revision REV that may reach all the test's memory"
  (declare (type u32 rev))
  (echo-setup *d* rev)
  (vio-memory *d* 0 +mem+))

;; a device that answers later
(defun slow-req (d q)
  (declare (type vio d) (type u32 q) (ignore q))
  (setq *kept* (vio-chain d))
  +vio-later+)
(defvirtio slow :type :rng :queues 1 :queue-size 16 :request slow-req)

;; a device of two queues that the test works by hand
(defun duo-kick (d q) (declare (type vio d) (type u32 q) (ignore d q)) nil)
(defvirtio duo :type :rng :queues 2 :queue-size 16 :kick duo-kick)

;;; ---- helpers -------------------------------------------------------------------------------

(defun chk (what got want)
  (declare (type u64 got want))
  (host-write-string (if (= got want) "ok " "FAIL ")) (host-write-string what) (host-write-string ": ")
  (host-write-hex got 2)
  (unless (= got want)
    (host-write-string " want ") (host-write-hex want 2)
    (setq *fails* (+ *fails* 1)))
  (host-newline))

(defun mput (a n v be)
  (declare (type u64 a v) (type u32 n be))
  (dotimes (i n)
    (setf (aref *mem* (logand (+ a i) #x1FFFF)) (logand (ash v (- (* 8 (if (= be 1) (- n 1 i) i)))) #xFF)))
  nil)

(defun mget (a n be)
  (declare (type u64 a) (type u32 n be))
  (let ((v 0))
    (declare (type u64 v))
    (dotimes (i n)
      (let ((b (aref *mem* (logand (+ a i) #x1FFFF))))
        (setq v (if (= be 1) (logior (wrap 64 (ash v 8)) b) (logior v (wrap 64 (ash b (* 8 i))))))))
    v))

(defun mzero (a n) (declare (type u64 a) (type u32 n)) (dotimes (i n) (setf (aref *mem* (logand (+ a i) #x1FFFF)) 0)))

(defun ring (desc avail used n be)
  (declare (type u64 desc avail used) (type u32 n be))
  (setq *rd* desc *ra* avail *ru* used *rn* n *be* be)
  (mzero desc (* 16 n)) (mzero avail (+ 6 (* 2 n))) (mzero used (+ 6 (* 8 n)))
  nil)

(defun sdx (base i addr len flags next)
  "split descriptor I of the table at BASE"
  (declare (type u64 base addr) (type u32 i len flags next))
  (let ((a (+ base (* 16 i))))
    (declare (type u64 a))
    (mput a 8 addr *be*) (mput (+ a 8) 4 len *be*) (mput (+ a 12) 2 flags *be*) (mput (+ a 14) 2 next *be*)))

(defun sa (head)
  "HEAD made available"
  (declare (type u32 head))
  (let ((idx (mget (+ *ra* 2) 2 *be*)))
    (declare (type u64 idx))
    (mput (+ *ra* 4 (* 2 (mod idx *rn*))) 2 head *be*)
    (mput (+ *ra* 2) 2 (logand (+ idx 1) #xFFFF) *be*)))

(defun echo-chain (i)
  "descriptors I (4 readable bytes \"abcd\" at 1000h) and I + 1 (8 writable at 1100h, cleared), made available"
  (declare (type u32 i))
  (mput #x1000 4 #x64636261 0)
  (mzero #x1100 8)
  (sdx *rd* i #x1000 4 1 (+ i 1))
  (sdx *rd* (+ i 1) #x1100 8 2 0)
  (sa i))

(defun used-idx () (mget (+ *ru* 2) 2 *be*))
(defun used-id (k) (declare (type u32 k)) (mget (+ *ru* 4 (* 8 k)) 4 *be*))
(defun used-len (k) (declare (type u32 k)) (mget (+ *ru* 8 (* 8 k)) 4 *be*))
(defun echoed () (mget #x1100 4 0))

(defun ev (e) (declare (type u32 e)) (unless (= e +vio-ev-none+) (echo-event *d* e)) nil)
(defun cr (off) (declare (type u32 off)) (vio-pci-cfg-read *d* off))
(defun cw (off v) (declare (type u32 off v)) (ev (vio-pci-cfg-write *d* off v #xFFFFFFFF)))
(defun br (bar off mask) (declare (type u32 bar off mask)) (vio-pci-read *d* bar off mask))
(defun bw (bar off v mask) (declare (type u32 bar off v mask)) (ev (vio-pci-write *d* bar off v mask)))
(defun status-w (v) (declare (type u32 v)) (bw 4 #x14 v #xFF))
(defun status-r () (logand (br 4 #x14 #xFFFFFFFF) #xFF))
(defun isr () (br 4 #x1000 #xFF))
(defun mr (off) (declare (type u32 off)) (vio-mmio-read *d* off #xFFFFFFFF))
(defun mw (off v) (declare (type u32 off v)) (ev (vio-mmio-write *d* off v #xFFFFFFFF)))

(defun start-pci (f0 f1 size)
  "a modern driver's start: reset, ACKNOWLEDGE, DRIVER, features F0 and F1, FEATURES_OK, queue 0 of SIZE at 4000h,
   4100h, 4200h, DRIVER_OK"
  (declare (type u32 f0 f1 size))
  (status-w 0) (status-w 1) (status-w 3)
  (bw 4 8 0 #xFFFFFFFF) (bw 4 #xC f0 #xFFFFFFFF) (bw 4 8 1 #xFFFFFFFF) (bw 4 #xC f1 #xFFFFFFFF)
  (status-w #xB)
  (bw 4 #x14 0 #xFFFF0000)
  (bw 4 #x18 size #xFFFF)
  (bw 4 #x20 #x4000 #xFFFFFFFF) (bw 4 #x24 0 #xFFFFFFFF)
  (bw 4 #x28 #x4100 #xFFFFFFFF) (bw 4 #x2C 0 #xFFFFFFFF)
  (bw 4 #x30 #x4200 #xFFFFFFFF) (bw 4 #x34 0 #xFFFFFFFF)
  (bw 4 #x1C 1 #xFFFF)
  (status-w #xF))

(defun notify-pci () (bw 4 #x3000 0 #xFFFF))

;;; ---- modern PCI, the split ring ----------------------------------------------------------------

(defun test-pci-ids ()
  (setq *test-be* 0)
  (echo-new 13)
  (vio-pci-init *d* +vio-pci-modern+)
  (chk "4.1.2.1 vendor 1AF4h, device 1040h + 4" (cr 0) #x10441AF4)
  (chk "4.1.2.1 revision 1, the class code" (cr 8) #xFF000001)
  (chk "4.1.2.1 subsystem 40h + 4 (this description's)" (cr #x2C) #x00441AF4)
  (chk "the capability list at 40h, MSI-X then 4Ch" (logior (ash (logand (cr #x34) #xFF) 16) (logand (cr #x40) #xFFFF))
       #x404C11)
  (chk "4.1.4.3 COMMON_CFG, next 5Ch, 16 bytes" (cr #x4C) #x01105C09)
  (chk "4.1.4.3 in BAR 4 at 0, 40h bytes in 1.3" (logior (ash (cr #x50) 16) (cr #x58)) #x40040)
  (chk "4.1.4.4 NOTIFY_CFG, next 70h, 20 bytes" (cr #x5C) #x02147009)
  (chk "4.1.4.4 notify_off_multiplier" (cr #x6C) 4)
  (chk "4.1.4.5 ISR_CFG, next 80h" (cr #x70) #x03108009)
  (chk "4.1.4.6 DEVICE_CFG, next 90h, the space's 6 bytes" (logior (ash (cr #x80) 8) (cr #x8C)) #x0410900906)
  (chk "4.1.4.9 PCI_CFG, the last" (cr #x90) #x05140009)
  (bw 4 0 0 #xFFFFFFFF)
  (chk "6 features 0-31: INDIRECT_DESC, EVENT_IDX (no legacy bit)" (br 4 4 #xFFFFFFFF) #x30000000)
  (bw 4 0 1 #xFFFFFFFF)
  (chk "6 features 32-63: VERSION_1, RING_PACKED, NOTIFICATION_DATA, NOTIF_CONFIG_DATA, RING_RESET" (br 4 4 #xFFFFFFFF)
       #x1C5)
  (chk "4.1.4.3 num_queues" (ash (br 4 #x10 #xFFFFFFFF) -16) 1)
  ;; FEATURES_OK refused: no VERSION_1 on a device with no legacy interface, then a bit not offered
  (status-w 0) (status-w 1) (status-w 3)
  (bw 4 8 0 #xFFFFFFFF) (bw 4 #xC #x30000000 #xFFFFFFFF)
  (status-w #xB)
  (chk "2.2.2, 6.2 no VERSION_1: FEATURES_OK not set" (status-r) 3)
  (status-w 0) (status-w 1) (status-w 3)
  (bw 4 8 1 #xFFFFFFFF) (bw 4 #xC #x201 #xFFFFFFFF)
  (status-w #xB)
  (chk "2.2.2 a bit not offered (41): FEATURES_OK not set" (status-r) 3)
  ;; the PCI_CFG window: 4 bytes at BAR 4 offset 14h, the status
  (status-w 0) (status-w 1)
  (cw #x94 4) (cw #x98 #x14) (cw #x9C 1)
  (chk "4.1.4.9 PCI_CFG data: device_status through the window" (cr #xA0) 1))

(defun test-pci-split ()
  (setq *test-be* 0)
  (echo-new 13)
  (vio-pci-init *d* +vio-pci-modern+)
  (ring #x4000 #x4100 #x4200 16 0)
  (start-pci 0 1 16)
  (chk "3.1.1 DRIVER_OK" (status-r) #xF)
  (echo-chain 0)
  (notify-pci)
  (chk "2.7.8 used idx" (used-idx) 1)
  (chk "2.7.8 used id and len" (logior (ash (used-id 0) 8) (used-len 0)) 4)
  (chk "the echo" (echoed) #x64636261)
  (chk "4.1.5.3 STS.IS with INTx" (logand (ash (cr 4) -19) 1) 1)
  (chk "4.1.4.5 ISR bit 0" (isr) 1)
  (chk "4.1.4.5 the read cleared it, INTx down" (logior (ash (isr) 4) (logand (ash (cr 4) -19) 1)) 0)
  (mput *ra* 2 1 0)
  (echo-chain 2)
  (notify-pci)
  (chk "2.7.7 NO_INTERRUPT: used, no interrupt" (logior (ash (used-idx) 4) (isr)) #x20)
  ;; EVENT_IDX
  (ring #x4000 #x4100 #x4200 16 0)
  (start-pci #x20000000 1 16)
  (echo-chain 0)
  (notify-pci)
  (chk "2.7.10 used_event 0 passed: notified" (isr) 1)
  (chk "2.7.10 avail_event: the device's position" (mget (+ *ru* 4 128) 2 0) 1)
  (mput (+ *ra* 4 32) 2 5 0)
  (echo-chain 2)
  (notify-pci)
  (chk "2.7.10 used_event 5 not passed: not notified" (logior (ash (used-idx) 4) (isr)) #x20)
  ;; the indices across 2^16
  (ring #x4000 #x4100 #x4200 16 0)
  (start-pci #x20000000 1 16)
  (setf (aref (vo-q-avail *d*) 0) #xFFFF (aref (vo-q-used *d*) 0) #xFFFF (aref (vo-q-sig *d*) 0) #xFFFF)
  (mput (+ *ra* 2) 2 #xFFFF 0) (mput (+ *ru* 2) 2 #xFFFF 0) (mput (+ *ra* 4 32) 2 #xFFFF 0)
  (echo-chain 0)
  (notify-pci)
  (chk "2.7.13 avail idx FFFFh to 0: the chain taken, used idx 0" (used-idx) 0)
  (chk "2.7.8 used slot FFFFh mod 16" (logior (ash (used-id 15) 8) (used-len 15)) 4)
  (chk "2.7.10 used_event FFFFh passed going to 0 (u16): notified" (isr) 1)
  ;; indirect
  (ring #x4000 #x4100 #x4200 16 0)
  (start-pci #x10000000 1 16)
  (mput #x1000 4 #x64636261 0) (mzero #x1100 8)
  (sdx #x2000 0 #x1000 4 1 1)
  (sdx #x2000 1 #x1100 8 2 0)
  (sdx *rd* 0 #x2000 32 4 0)
  (sa 0)
  (notify-pci)
  (chk "2.7.5.3 an indirect table of 2: used" (logior (ash (used-idx) 8) (used-len 0)) #x104)
  (chk "2.7.5.3 the echo" (echoed) #x64636261)
  ;; driver errors
  (ring #x4000 #x4100 #x4200 16 0)
  (start-pci 0 1 16)
  (sdx *rd* 0 #x2000 32 4 0)
  (sa 0)
  (notify-pci)
  (chk "2.7.5.3.2 INDIRECT without INDIRECT_DESC: DEVICE_NEEDS_RESET" (status-r) #x4F)
  (chk "2.1.2 the configuration change: ISR bit 1" (isr) 2)
  (ring #x4000 #x4100 #x4200 16 0)
  (start-pci 0 1 16)
  (sdx *rd* 0 #x1100 8 3 1)
  (sdx *rd* 1 #x1000 4 0 0)
  (sa 0)
  (notify-pci)
  (chk "2.7.4.2 a readable buffer after a writable one: DEVICE_NEEDS_RESET, nothing used"
       (logior (ash (status-r) 4) (used-idx)) #x4F0))

;;; ---- the packed ring, MSI-X ----------------------------------------------------------------

(defun pdx (a addr len id flags)
  "a packed descriptor at A"
  (declare (type u32 len id flags) (type u64 a addr))
  (mput a 8 addr 0) (mput (+ a 8) 4 len 0) (mput (+ a 12) 2 id 0) (mput (+ a 14) 2 flags 0))

(defun pd (i addr len id flags)
  (declare (type u32 i len id flags) (type u64 addr))
  (pdx (+ #x4000 (* 16 i)) addr len id flags))

(defun pd-used (i) "descriptor I's flags, id and len" (declare (type u32 i))
  (logior (ash (mget (+ #x400E (* 16 i)) 2 0) 32) (ash (mget (+ #x400C (* 16 i)) 2 0) 16) (mget (+ #x4008 (* 16 i)) 4 0)))

(defun test-packed ()
  (setq *test-be* 0)
  (echo-new 13)
  (vio-pci-init *d* +vio-pci-modern+)
  (mzero #x4000 #x300)
  (start-pci #x20000000 5 4)
  (cw 4 6)
  (cw #x40 #x80000000)
  (bw 1 0 #xFEE00000 #xFFFFFFFF) (bw 1 8 #x40 #xFFFFFFFF) (bw 1 12 0 #xFFFFFFFF)
  (bw 1 16 #xFEE00000 #xFFFFFFFF) (bw 1 24 #x41 #xFFFFFFFF) (bw 1 28 0 #xFFFFFFFF)
  (bw 4 #x10 0 #xFFFF)
  (bw 4 #x18 (ash 1 16) #xFFFF0000)
  (chk "4.1.5.1.2 queue_msix_vector 1, config_msix_vector 0" (logior (ash (br 4 #x18 #xFFFFFFFF) -16)
                                                                     (ash (logand (br 4 #x10 #xFFFFFFFF) #xFFFF) 4))
       1)
  (pci-msg-reset)
  ;; lap 1, wrap counters 1
  (mput #x1000 4 #x64636261 0) (mzero #x1100 8)
  (pd 0 #x1000 4 0 #x81)
  (pd 1 #x1100 8 7 #x82)
  (notify-pci)
  (chk "2.8.6 used: AVAIL, USED, WRITE; buffer ID 7 of the last descriptor; 4 bytes" (pd-used 0) #x808200070004)
  (chk "the echo" (echoed) #x64636261)
  (chk "4.1.5.3 MSI-X: the queue's vector's message" (logior (ash (pci-msg-count) 8) (pci-msg-data 0)) #x141)
  ;; the second chain ends the lap; DESC, its event at slot 3 of the lap before the device's
  (mput #x4100 2 (logior 3 #x8000) 0) (mput #x4102 2 2 0)
  (mzero #x1100 8)
  (pd 2 #x1000 4 0 #x81)
  (pd 3 #x1100 8 8 #x82)
  (notify-pci)
  (chk "2.8.6 used at slot 2" (pd-used 2) #x808200080004)
  (chk "2.8.10 DESC, the event in the lap before: notified" (pci-msg-count) 2)
  ;; lap 2: the driver's wrap counter 0, AVAIL 0 and USED 1 mean available
  (mput #x4100 2 0 0)
  (mzero #x1100 8)
  (pd 0 #x1000 4 0 #x8001)
  (pd 1 #x1100 8 9 #x8002)
  (notify-pci)
  (chk "2.8.1 the avail wrap counter flipped: taken; the used one: AVAIL, USED 0" (pd-used 0) #x000200090004)
  (chk "2.8.10 DESC at slot 0 of this lap: notified" (pci-msg-count) 3)
  (mput #x4102 2 1 0)
  (pd 2 #x1000 4 0 #x8001)
  (pd 3 #x1100 8 10 #x8002)
  (notify-pci)
  (chk "2.8.10 DISABLE: used, not notified" (logior (ash (pd-used 2) 8) (pci-msg-count)) #x0002000A000403)
  (echo-cfg-set-word *d* #x55667788)
  (vio-config-notify *d*)
  (chk "4.1.5.4 the configuration change: vector 0's message, ISR bit 1"
       (logior (ash (pci-msg-count) 12) (ash (pci-msg-data 3) 4) (isr)) #x4402)
  (chk "2.5.1 the new value, the generation moved" (logior (ash (br 4 #x2000 #xFFFFFFFF) 8)
                                                           (logand (ash (br 4 #x14 #xFFFFFFFF) -8) #xFF))
       #x5566778801))

;;; ---- legacy PCI, a big-endian guest ------------------------------------------------------------

(defun test-pci-legacy ()
  (setq *test-be* 1)
  (echo-new 9)
  (vio-pci-init *d* +vio-pci-legacy+)
  (chk "[VIRTIO095] 2.1 vendor 1AF4h, device 1005h" (cr 0) #x10051AF4)
  (chk "[VIRTIO095] 2.1 revision 0" (cr 8) #xFF000000)
  (chk "[VIRTIO095] 2.1 subsystem 4" (cr #x2C) #x00041AF4)
  (chk "BAR 0 in I/O space" (logand (cr #x10) 1) 1)
  (chk "4.1.4.10 device features: NOTIFY_ON_EMPTY, ANY_LAYOUT, INDIRECT_DESC, EVENT_IDX" (br 0 0 #xFFFFFFFF)
       #x39000000)
  (chk "2.5.3 the 32-bit field at 20, the guest's order" (br 0 20 #xFFFFFFFF) #x44332211)
  (chk "2.5.3 the 16-bit field at 24" (br 0 24 #xFFFFFFFF) #x6655)
  (bw 0 16 (ash 1 16) #xFF0000) (bw 0 16 (ash 3 16) #xFF0000)
  (bw 0 4 0 #xFFFFFFFF)
  (bw 0 12 0 #xFFFF0000)
  (chk "4.1.4.10 queue 0's size" (logand (br 0 12 #xFFFFFFFF) #xFFFF) 16)
  (bw 0 8 #x10 #xFFFFFFFF)
  (ring #x10000 #x10100 #x11000 16 1)
  (echo-chain 0)
  (bw 0 16 0 #xFFFF)
  (chk "3.1.2 used before DRIVER_OK; 2.7.2 the used ring at 11000h, big-endian"
       (logior (ash (used-idx) 8) (used-len 0)) #x104)
  (chk "the echo" (echoed) #x64636261)
  (chk "4.1.4.10 the ISR at 19, read clears it" (logior (ash (ash (br 0 16 #xFF000000) -24) 4)
                                                        (ash (br 0 16 #xFF000000) -24))
       #x10))

;;; ---- MMIO ----------------------------------------------------------------------------------

(defun test-mmio ()
  (setq *test-be* 0)
  (echo-new 10)
  (vio-mmio-init *d* 1)
  (chk "4.2.4 MagicValue" (mr 0) #x74726976)
  (chk "4.2.4 Version 1, DeviceID, VendorID" (logior (ash (mr 4) 48) (ash (mr 8) 32) (mr #xC)) #x0001000400001AF4)
  (mw #x14 0)
  (chk "4.2.4 legacy features" (mr #x10) #x39000000)
  (chk "4.2.4 the configuration space at 100h" (mr #x100) #x11223344)
  (mw #x70 1) (mw #x70 3)
  (mw #x24 0) (mw #x20 0)
  (mw #x28 4096) (mw #x30 0)
  (chk "4.2.4 QueueNumMax" (mr #x34) 16)
  (mw #x38 16) (mw #x3C 4096) (mw #x40 #x10)
  (ring #x10000 #x10100 #x11000 16 0)
  (echo-chain 0)
  (mw #x50 0)
  (chk "4.2.4 QueuePFN 10h: used at 11000h" (logior (ash (used-idx) 8) (used-len 0)) #x104)
  (chk "4.2.3.4 InterruptStatus bit 0, the line up" (logior (ash (mr #x60) 4) (vo-irq *d*)) #x11)
  (mw #x64 1)
  (chk "4.2.2 InterruptACK: clear, the line down" (logior (ash (mr #x60) 4) (vo-irq *d*)) 0)
  ;; version 2
  (echo-new 12)
  (vio-mmio-init *d* 2)
  (mw #x14 1)
  (chk "4.2.2 Version 2; features 32-63: VERSION_1, RING_PACKED, NOTIFICATION_DATA, RING_RESET"
       (logior (ash (mr 4) 16) (mr #x10)) #x20145)
  (chk "4.2.2 ConfigGeneration" (mr #xFC) 0)
  (echo-cfg-set-word *d* #x55667788)
  (chk "the new value" (mr #x100) #x55667788)
  (chk "2.5.1 the generation moved" (mr #xFC) 1)
  (vio-mmio-write *d* #x70 1 #xFFFF)
  (chk "4.2.2.2 a 16-bit write of Status: ignored" (mr #x70) 0)
  (mw #x70 1) (mw #x70 3)
  (mw #x24 1) (mw #x20 #x101) (mw #x24 0) (mw #x20 0)
  (mw #x70 #xB)
  (chk "3.1.1 FEATURES_OK" (mr #x70) #xB)
  (mw #x30 0) (mw #x38 16)
  (mw #x80 #x4000) (mw #x90 #x4100) (mw #xA0 #x4200)
  (mw #x44 1)
  (mw #x70 #xF)
  (ring #x4000 #x4100 #x4200 16 0)
  (echo-chain 0)
  (mw #x50 0)
  (chk "4.2.2 used, InterruptStatus" (logior (ash (used-idx) 4) (mr #x60)) #x11)
  (mw #xC0 1)
  (chk "2.6.1 QueueReset: QueueReady 0, the positions 0" (logior (mr #x44) (aref (vo-q-used *d*) 0)) 0)
  (mw #xAC 0)
  (chk "4.2.2 no shared memory region: SHMLen all ones" (mr #xB0) #xFFFFFFFF))

;;; ---- a driver that lies ----------------------------------------------------------------------

(defun start-mmio (desc avail used)
  "a modern driver's start on virtio-mmio version 2, INDIRECT_DESC and EVENT_IDX accepted, queue 0 of 16 at DESC,
   AVAIL and USED"
  (declare (type u64 desc avail used))
  (echo-new 12)
  (vio-mmio-init *d* 2)
  (mw #x70 1) (mw #x70 3)
  (mw #x24 1) (mw #x20 1) (mw #x24 0) (mw #x20 #x30000000)
  (mw #x70 #xB)
  (mw #x30 0) (mw #x38 16)
  (mw #x80 (wrap 32 desc)) (mw #x84 (wrap 32 (ash desc -32)))
  (mw #x90 (wrap 32 avail)) (mw #x94 (wrap 32 (ash avail -32)))
  (mw #xA0 (wrap 32 used)) (mw #xA4 (wrap 32 (ash used -32)))
  (mw #x44 1)
  (mw #x70 #xF)
  (ring desc avail used 16 0))

(defun broken ()
  "the queue notified -> the status and the used idx"
  (mw #x50 0)
  (logior (ash (mr #x70) 8) (used-idx)))

(defun test-hostile ()
  (setq *test-be* 0)
  ;; the chains
  (start-mmio #x4000 #x4100 #x4200)
  (sdx *rd* 0 #x1000 4 1 0)
  (sa 0)
  (chk "2.7.5 a descriptor whose NEXT is itself: DEVICE_NEEDS_RESET, nothing used" (broken) #x4F00)
  (start-mmio #x4000 #x4100 #x4200)
  (sdx *rd* 0 #x1000 4 1 #xFFFF)
  (sa 0)
  (chk "2.7.5 NEXT past the table" (broken) #x4F00)
  (start-mmio #x4000 #x4100 #x4200)
  (sa #xFFFF)
  (chk "2.7.6 a head past the table" (broken) #x4F00)
  (start-mmio #x4000 #x4100 #x4200)
  (mput (+ *ra* 2) 2 17 0)
  (chk "2.7.13 the available idx 17 ahead of 0, a queue of 16" (broken) #x4F00)
  (start-mmio #x4000 #x4100 #x4200)
  (sdx *rd* 0 #x5000 #xFFFFFFF0 4 0)
  (mzero #x5000 64)
  (sdx #x5000 0 #x1000 4 1 0)
  (sa 0)
  (chk "2.7.5.3 an indirect table of 4 GiB, which no memory holds" (broken) #x4F00)
  (start-mmio #x4000 #x4100 #x4200)
  (sdx *rd* 0 #x5000 #x8000 4 0)
  (sdx #x5000 0 #x1000 4 1 0)
  (sa 0)
  (chk "2.7.5.3 one of 2048 whose NEXT is itself: a chain of 1024 buffers at most" (broken) #x4F00)
  (start-mmio #x4000 #x4100 #x4200)
  (sdx *rd* 0 #x5000 #x20 4 0)
  (sdx #x5000 0 #x5000 #x20 4 0)
  (sa 0)
  (chk "2.7.5.3.1 an indirect table in an indirect table" (broken) #x4F00)
  (start-mmio #x4000 #x4100 #x4200)
  (mput #x1000 4 #x64636261 0)
  (sdx *rd* 0 #x1000 4 1 1)
  (sdx *rd* 1 #xFFFFFFFFFFFFFFFE #xFFFFFFFF 2 0)
  (sa 0)
  (chk "a writable buffer of 4 GiB - 1 across the end of the 64 bits: DEVICE_NEEDS_RESET, nothing used" (broken) #x4F00)
  ;; the rings themselves at the end of the 64 bits
  (start-mmio #xFFFFFFFFFFFFFFF0 #xFFFFFFFFFFFFFFFE #xFFFFFFFFFFFFFFFC)
  (chk "rings across the end of the 64 bits: DEVICE_NEEDS_RESET" (logand (broken) #xFF00) #x4F00)
  ;; the selectors
  (start-mmio #x4000 #x4100 #x4200)
  (mw #x30 #xFFFFFFFF) (mw #x14 #xFFFFFFFF) (mw #x24 #xFFFFFFFF) (mw #xAC #xFFFFFFFF)
  (mw #x38 16) (mw #x80 1) (mw #x90 1) (mw #xA0 1) (mw #x44 1) (mw #xC0 1)
  (chk "a queue, a feature word and a region of all ones: nothing there" (logior (mr #x34) (mr #x44) (mr #x10)) 0)
  (mw #x50 #xFFFF)
  (chk "a notification of queue FFFFh: nothing" (mr #x60) 0)
  (chk "queue 0 is as it was" (logior (ash (aref (vo-q-on *d*) 0) 16) (wrap 16 (aref (vo-q-desc *d*) 0))) #x14000)
  ;; the features are settled with FEATURES_OK
  (mw #x24 1) (mw #x20 5)
  (chk "3.1.1 RING_PACKED accepted after FEATURES_OK: ignored" (aref (vo-drv *d*) 1) 1)
  (mw #x30 0)
  (echo-chain 0)
  (chk "the split ring still works" (broken) #x0F01)
  ;; a driver that enables a queue and never says who it is
  (echo-new 12)
  (vio-mmio-init *d* 2)
  (mw #x30 0) (mw #x38 16) (mw #x80 #x4000) (mw #x90 #x4100) (mw #xA0 #x4200) (mw #x44 1)
  (ring #x4000 #x4100 #x4200 16 0)
  (echo-chain 0)
  (chk "2.1.2 no DRIVER_OK, no legacy interface: nothing used" (broken) 0))

;;; ---- the guest's memory ----------------------------------------------------------------------

(defun reach (raddr rlen waddr wlen)
  "one chain of RLEN readable bytes at RADDR and WLEN writable ones at WADDR, on a device whose memory is the first
   10000h bytes and those from 18000h to the end -> the status and the used idx"
  (declare (type u64 raddr waddr) (type u32 rlen wlen))
  (start-mmio #x4000 #x4100 #x4200)
  (setf (vo-nmem *d*) 0)
  (vio-memory *d* 0 #x10000)
  (vio-memory *d* #x18000 #x8000)
  (sdx *rd* 0 raddr rlen 1 1) (sdx *rd* 1 waddr wlen 2 0)
  (sa 0)
  (broken))

(defun reach-far (rlen wlen)
  "a chain of RLEN readable bytes at 0 and WLEN writable ones at 1100h, on a device that was given 8 GiB -> as REACH"
  (declare (type u32 rlen wlen))
  (start-mmio #x4000 #x4100 #x4200)
  (setf (vo-nmem *d*) 0)
  (vio-memory *d* 0 #x200000000)
  (sdx *rd* 0 0 rlen 1 1) (sdx *rd* 1 #x1100 wlen 2 0)
  (sa 0)
  (broken))

(defun ring-at (desc avail used)
  "a queue with its rings there and one chain in the memory where they should be -> the status"
  (declare (type u64 desc avail used))
  (start-mmio #x4000 #x4100 #x4200)
  (echo-chain 0)
  (mw #x44 0)
  (mw #x80 (wrap 32 desc)) (mw #x84 (wrap 32 (ash desc -32)))
  (mw #x90 (wrap 32 avail)) (mw #x94 (wrap 32 (ash avail -32)))
  (mw #xA0 (wrap 32 used)) (mw #xA4 (wrap 32 (ash used -32)))
  (mw #x44 1)
  (mw #x50 0)
  (mr #x70))

(defun test-memory ()
  (setq *test-be* 0 *outside* 0)
  (chk "a buffer that ends where the memory ends: used" (reach #x1000 4 #x1FFFC 4) #x0F01)
  (chk "one that ends a byte past it" (reach #x1000 4 #x1FFFD 4) #x4F00)
  (chk "one that ends where its region ends: used" (reach #xFFFC 4 #x1100 8) #x0F01)
  (chk "one that passes from its region into what is no memory" (reach #xFFFD 4 #x1100 8) #x4F00)
  (chk "one over two regions and what lies between them" (reach #xF000 #xA000 #x1100 8) #x4F00)
  (chk "one between the regions" (reach #x12000 4 #x1100 8) #x4F00)
  (chk "a readable one at 2000EE000h, past 4 GiB" (reach #x2000EE000 4 #x1100 4) #x4F00)
  (chk "a writable one there" (reach #x1000 4 #x2000EE000 4) #x4F00)
  (chk "a readable one at 200000000000h" (reach #x200000000000 4 #x1100 4) #x4F00)
  (chk "one of 4 GiB - 1 from the memory's start" (reach 0 #xFFFFFFFF #x1100 4) #x4F00)
  (chk "one whose end wraps to the memory's start" (reach #xFFFFFFFFFFFFFFFC 8 #x1100 4) #x4F00)
  (chk "one of no bytes anywhere: used" (reach #x200000000000 0 #x1100 4) #x0F01)
  (chk "2.7.5.2 a chain of 2^32 bytes: used" (reach-far #xFFFFFFFF 1) #x0F01)
  (chk "2.7.5.2 one of a byte more" (reach-far #xFFFFFFFF 2) #x4F00)
  (start-mmio #x4000 #x4100 #x4200)
  (sdx *rd* 0 #x1FFF0 32 4 0)
  (sa 0)
  (chk "2.7.5.3 an indirect table that ends past the memory" (broken) #x4F00)
  (chk "the descriptors at 200000000000h" (ring-at #x200000000000 #x4100 #x4200) #x4F)
  (chk "the available ring there" (ring-at #x4000 #x200000000000 #x4200) #x4F)
  (chk "the used ring there" (ring-at #x4000 #x4100 #x200000000000) #x4F)
  (chk "the used ring's first bytes in the memory and its entries past it" (ring-at #x4000 #x4100 #x1FFFC) #x4F)
  (echo-new 13)
  (vio-pci-init *d* +vio-pci-modern+)
  (mzero #x4000 #x300)
  (start-pci #x10000000 5 4)
  (pd 0 #x1FFF0 32 0 #x84)
  (notify-pci)
  (chk "2.8.7 an indirect table past the memory, a packed ring" (status-r) #x4F)
  (start-pci 0 5 4)
  (pd 0 #x200000000000 4 0 #x80)
  (notify-pci)
  (chk "2.8.5 a buffer at 200000000000h, a packed ring" (status-r) #x4F)
  (echo-setup *d* 12)
  (vio-mmio-init *d* 2)
  (chk "a device that was given no memory has none" (if (vio-mem-p *d* 0 1) 1 0) 0)
  (vio-memory *d* #xFFFFFFFFFFFFFFFF 1)
  (vio-memory *d* #xFFFFFFFFFFFFFFFF 2)
  (chk "a region may end with the 64 bits, and not pass them" (logior (vo-nmem *d*) (if (vio-mem-p *d* #xFFFFFFFFFFFFFFFF 1) 16 0)) #x11)
  (chk "the hooks saw no address outside the memory" *outside* 0))

;;; ---- requests without an end -----------------------------------------------------------------

(defun turns (ev)
  "EV given to the device, and what it gives back given to it again at the next turn, 8 turns at most -> the chains of
   each turn, 5 bits each, the first turn's lowest, and in bits 40 on whether it still asks for one"
  (declare (type u32 ev))
  (let ((e ev) (r 0))
    (declare (type u32 e) (type u64 r))
    (dotimes (k 8)
      (unless (= e +vio-ev-none+)
        (setq *echoes* 0 e (echo-event *d* e))
        (setq r (logior r (wrap 64 (ash (logand *echoes* 31) (* 5 k)))))))
    (logior r (if (= e +vio-ev-none+) 0 (ash 1 40)))))

(defun self-made-split (n)
  "a split ring of 16 in which N requests each make the next one: node K at 8000h + 10 K holds the available idx after
   it and the address of node K + 1, and its request copies them to the idx and to the chain's own source"
  (declare (type u32 n))
  (start-mmio #x4000 #x4100 #x4200)
  (dotimes (k n)
    (let ((a (+ #x8000 (* 10 k))))
      (mput a 2 (if (< k (- n 1)) (+ k 2) n) 0) (mput (+ a 2) 8 (+ a 10) 0)))
  (sdx *rd* 0 #x8000 10 1 1) (sdx *rd* 1 #x4102 2 3 2) (sdx *rd* 2 #x4000 8 2 0)
  (mput (+ *ra* 2) 2 1 0))

(defun slot-flags (k)
  "the flags of an indirect descriptor in slot K, counted over the laps of a ring of 4, made available by its driver"
  (declare (type u32 k))
  (if (logbitp 2 k) #x8004 #x84))

(defun self-made-packed (n)
  "a packed ring of 4, each slot an indirect table at 2000h, in which N requests each make the next one: node K at
   8000h + 32 K holds slot K + 1's descriptor, the address of node K + 1 and that of slot K + 2, and its request copies
   them to the slot and into the table"
  (declare (type u32 n))
  (echo-new 13)
  (vio-pci-init *d* +vio-pci-modern+)
  (mzero #x4000 #x300)
  (start-pci #x10000000 5 4)
  (dotimes (k n)
    (let ((a (+ #x8000 (* 32 k))))
      (pdx a #x2000 64 (+ k 1) (if (< k (- n 1)) (slot-flags (+ k 1)) 0))
      (mput (+ a 16) 8 (+ a 32) 0) (mput (+ a 24) 8 (+ #x4000 (* 16 (logand (+ k 2) 3))) 0)))
  (pdx #x2000 #x8000 32 0 0) (pdx #x2010 #x4010 16 0 2) (pdx #x2020 #x2000 8 0 2) (pdx #x2030 #x2010 8 0 2)
  (pd 0 #x2000 64 0 (slot-flags 0)))

(defun test-turns ()
  (setq *test-be* 0)
  (start-mmio #x4000 #x4100 #x4200)
  (dotimes (k 8) (echo-chain (* 2 k)))
  (dotimes (k 8) (sa (* 2 k)))
  (chk "16 chains available in a ring of 16: one turn, no other asked for" (turns (vio-mmio-write *d* #x50 0 #xFFFFFFFF)) 16)
  (self-made-split 40)
  (chk "40 requests that each make the next one available, a ring of 16: turns of 16, 16 and 8"
       (turns (vio-mmio-write *d* #x50 0 #xFFFFFFFF)) (logior 16 (ash 16 5) (ash 8 10)))
  (chk "all of them used" (used-idx) 40)
  (self-made-split 400)
  (chk "400 of them: 16 a turn, and it still asks for one after 8" (ash (turns (vio-mmio-write *d* #x50 0 #xFFFFFFFF)) -35) 48)
  (self-made-packed 10)
  (chk "10 in a packed ring of 4: turns of 4, 4 and 2" (turns (vio-pci-write *d* 4 #x3000 0 #xFFFF)) (logior 4 (ash 4 5) (ash 2 10)))
  (chk "the packed ring lives" (status-r) #xF))

;;; ---- a chain kept over a reset ------------------------------------------------------------------

(defun smw (off v)
  (declare (type u32 off v))
  (let ((e (vio-mmio-write *d* off v #xFFFFFFFF)))
    (declare (type u32 e))
    (unless (= e +vio-ev-none+) (slow-event *d* e)))
  nil)

(defun slow-queue ()
  "queue 0 of 16 at 4000h, 4100h and 4200h, its rings empty, enabled"
  (smw #x30 0) (smw #x38 16) (smw #x80 #x4000) (smw #x90 #x4100) (smw #xA0 #x4200)
  (ring #x4000 #x4100 #x4200 16 0)
  (smw #x44 1))

(defun slow-start ()
  "a modern driver's reset and start, RING_RESET accepted"
  (smw #x70 0) (smw #x70 1) (smw #x70 3) (smw #x24 1) (smw #x20 #x101) (smw #x24 0) (smw #x20 0) (smw #x70 #xB)
  (slow-queue)
  (smw #x70 #xF))

(defun slow-chain (i)
  "chain I made available and taken -> what the device kept of it"
  (declare (type u32 i))
  (echo-chain i) (smw #x50 0)
  *kept*)

(defun slow-answer (chain)
  "CHAIN used with 4 bytes -> the used idx in bits 4 on, InterruptStatus"
  (declare (type u64 chain))
  (vio-push *d* 0 chain 4) (vio-flush *d* 0)
  (logior (ash (used-idx) 4) (mr #x60)))

(defun test-later ()
  (setq *test-be* 0)
  (slow-setup *d* 12)
  (vio-memory *d* 0 +mem+)
  (vio-mmio-init *d* 2)
  (slow-start)
  (let ((chain (slow-chain 5)))
    (declare (type u64 chain))
    (chk "kept: nothing used yet" (used-idx) 0)
    (chk "used later: the used idx, notified" (slow-answer chain) #x11)
    (chk "its id" (used-id 0) 5))
  (let ((chain (slow-chain 7)))
    (declare (type u64 chain))
    (slow-start)
    (chk "2.4.1 used after a reset and a new start: nothing used, not notified" (slow-answer chain) 0)
    (chk "2.4.1 the new ring's own chain is used" (slow-answer (slow-chain 9)) #x11)
    (chk "its id" (used-id 0) 9))
  (let ((chain (slow-chain 3)))
    (declare (type u64 chain))
    (smw #x64 1)
    (smw #xC0 1)
    (slow-queue)
    (chk "2.6.1.1.1 used after a reset of its queue: nothing used, not notified" (slow-answer chain) 0)
    (chk "2.6.1.2 the queue enabled again works" (slow-answer (slow-chain 1)) #x11)))

;;; ---- a chain in hand, and another queue ---------------------------------------------------------

(defun duo-queue (q at)
  "queue Q of 16 at AT, AT + 100h and AT + 200h, its rings empty, enabled"
  (declare (type u32 q at))
  (vio-mmio-write *d* #x30 q #xFFFFFFFF) (vio-mmio-write *d* #x38 16 #xFFFFFFFF)
  (vio-mmio-write *d* #x80 at #xFFFFFFFF) (vio-mmio-write *d* #x90 (+ at #x100) #xFFFFFFFF)
  (vio-mmio-write *d* #xA0 (+ at #x200) #xFFFFFFFF)
  (ring at (+ at #x100) (+ at #x200) 16 0)
  (vio-mmio-write *d* #x44 1 #xFFFFFFFF)
  nil)

(defun test-duo ()
  (setq *test-be* 0)
  (duo-setup *d* 12)
  (vio-memory *d* 0 +mem+)
  (vio-mmio-init *d* 2)
  (vio-mmio-write *d* #x70 1 #xFFFFFFFF) (vio-mmio-write *d* #x70 3 #xFFFFFFFF)
  (vio-mmio-write *d* #x24 1 #xFFFFFFFF) (vio-mmio-write *d* #x20 #x101 #xFFFFFFFF)
  (vio-mmio-write *d* #x70 #xB #xFFFFFFFF)
  (duo-queue 1 #x5000)
  (duo-queue 0 #x4000)
  (vio-mmio-write *d* #x70 #xF #xFFFFFFFF)
  (vio-mmio-write *d* #xC0 1 #xFFFFFFFF)                      ; queue 0 alone reset: enabled once more than queue 1
  (duo-queue 0 #x4000)
  (echo-chain 5)
  (chk "queue 0 has a chain" (if (vio-pop *d* 0) 1 0) 1)
  (chk "queue 1 has none" (if (vio-pop *d* 1) 1 0) 0)
  (vio-done *d* 0 4)
  (chk "queue 0's chain, still in hand, is used" (logior (ash (used-idx) 8) (used-id 0)) #x105)
  (chk "and notified" (mr #x60) 1))

;;; ---- CCW -----------------------------------------------------------------------------------

(defun bput (off n v)
  (declare (type u32 off n) (type u64 v))
  (dotimes (i n) (setf (aref *vio-ccw-buf* (+ off i)) (logand (ash v (- (* 8 (- n 1 i)))) #xFF))))

(defun bget (off n)
  (declare (type u32 off n))
  (let ((v 0)) (declare (type u64 v)) (dotimes (i n) (setq v (logior (ash v 8) (aref *vio-ccw-buf* (+ off i))))) v))

(defun cc (cmd count)
  "a channel command -> its unit status and residual; its event done"
  (declare (type u32 cmd count))
  (let ((r (vio-ccw-command *d* cmd count)))
    (declare (type u32 r))
    (ev (vio-take-event *d*))
    r))

(defun ccw-le32 () (logior (aref *vio-ccw-buf* 0) (ash (aref *vio-ccw-buf* 1) 8) (ash (aref *vio-ccw-buf* 2) 16)
                       (ash (aref *vio-ccw-buf* 3) 24)))

(defun feat (cmd idx v)
  (declare (type u32 cmd idx v))
  (dotimes (i 4) (setf (aref *vio-ccw-buf* i) (logand (ash v (- (* 8 i))) #xFF)))
  (setf (aref *vio-ccw-buf* 4) idx)
  (cc cmd 5))

(defun stat (v) (declare (type u32 v)) (setf (aref *vio-ccw-buf* 0) v) (cc #x31 1))

(defun test-ccw ()
  (setq *test-be* 0 *ccw-irqs* 0 *ccw-airs* 0)
  (echo-new 13)
  (vio-ccw-init *d* 0)
  (chk "4.3.1 SENSE ID: channel end, device end" (cc #xE4 256) #x0C)
  (chk "4.3.1 FFh, control unit 3832h, model 4" (bget 0 4) #xFF383204)
  (chk "4.3.2.1.3 a virtio command before SET_VIRTIO_REV, not transitional: rejected" (cc #x12 5) #x50E)
  (bput 0 2 2) (bput 2 2 0)
  (chk "4.3.2.1 SET_VIRTIO_REV 2" (cc #x83 4) #x0C)
  (chk "4.3.2.1 a second one: rejected" (cc #x83 4) #x40E)
  (feat #x12 1 0)
  (chk "4.3.2.4 READ_FEAT 1: VERSION_1, RING_PACKED, NOTIFICATION_DATA (no RING_RESET on CCW)" (ccw-le32) #x45)
  (stat 1) (stat 3)
  (feat #x11 1 1)
  (feat #x11 0 0)
  (chk "4.3.1.3 WRITE_FEAT of 4 bytes: unit check" (cc #x11 4) #x40E)
  (chk "BASIC SENSE: command reject" (logior (ash (cc #x04 32) 8) (aref *vio-ccw-buf* 0)) #xC80)
  (chk "4.3.2.3 WRITE_STATUS FEATURES_OK" (stat #xB) #x0C)
  (cc #x72 1)
  (chk "4.3.2.3 READ_STATUS (revision 2)" (aref *vio-ccw-buf* 0) #xB)
  (bput 0 2 0)
  (cc #x32 4)
  (chk "4.3.2.2 READ_VQ_CONF: queue 0's maximum" (bget 2 2) 16)
  (bput 0 8 #x5000) (bput 8 8 #x5100) (bput 16 8 3) (setf (aref *vio-ccw-buf* 24) 2)
  (chk "4.3.2.6.3 SET_IND_ADAPTER" (cc #x73 25) #x0C)
  (bput 0 8 #x5300)
  (chk "4.3.2.6.1 SET_IND after adapter indicators: rejected" (cc #x43 8) #x80E)
  (bput 0 8 #x4000) (bput 8 4 0) (bput 12 2 0) (bput 14 2 16) (bput 16 8 #x4100) (bput 24 8 #x4200)
  (chk "4.3.2.2 SET_VQ of 40 bytes: a residual of 8" (cc #x13 40) #x80C)
  (stat #xF)
  (mzero #x5000 8) (mzero #x5100 8)
  (ring #x4000 #x4100 #x4200 16 0)
  (echo-chain 0)
  (ev (vio-ccw-notify *d* 0))
  (chk "4.3.3.2 notified: used" (logior (ash (used-idx) 8) (used-len 0)) #x104)
  (chk "4.3.2.6.3 indicator bit_nr 3 + queue 0 (MSB-0), the summary 01h"
       (logior (ash (mget #x5100 1 0) 8) (mget #x5000 1 0)) #x1001)
  (chk "4.3.3.1.2.1 one adapter interruption, ISC 2" (logior (ash *ccw-airs* 4) *ccw-isc*) #x12)
  (echo-chain 2)
  (ev (vio-ccw-notify *d* 0))
  (chk "4.3.3.1.2.1 the summary still set: no second interruption" (logior (ash (used-idx) 4) *ccw-airs*) #x21)
  (bput 0 8 #x5200)
  (cc #x53 8)
  (mzero #x5200 8)
  (vio-config-notify *d*)
  (chk "4.3.3.1.1 configuration indicator bit 0, an interruption" (logior (ash (mget #x5207 1 0) 4) *ccw-irqs*) #x11)
  (bput 0 8 #x200000000000)
  (cc #x53 8)
  (setq *outside* 0)
  (vio-config-notify *d*)
  (chk "4.3.2.6.2 configuration indicators at 200000000000h: DEVICE_NEEDS_RESET, no hook called"
       (logior (ash (logand (vo-status *d*) #x40) 4) *outside*) #x400))

(defun test-ccw-legacy ()
  (setq *test-be* 1 *ccw-irqs* 0)
  (echo-new 10)
  (vio-ccw-init *d* 1)
  (feat #x12 0 0)
  (chk "4.3.2.1.3 no SET_VIRTIO_REV, transitional: revision 0" (vio-ccw-revision *d*) 0)
  (chk "READ_FEAT 0 of revision 0: the legacy bits" (ccw-le32) #x39000000)
  (bput 0 8 #x10000) (bput 8 4 4096) (bput 12 2 0) (bput 14 2 16)
  (chk "4.3.2.2 SET_VQ, the legacy block" (cc #x13 16) #x0C)
  (bput 0 8 #x5300)
  (cc #x43 8)
  (stat 1) (stat 3) (stat 7)
  (mzero #x5300 8)
  (ring #x10000 #x10100 #x11000 16 1)
  (echo-chain 0)
  (ev (vio-ccw-notify *d* 0))
  (chk "2.7.2 used at 11000h, big-endian" (logior (ash (used-idx) 8) (used-len 0)) #x104)
  (chk "4.3.3.1.1 classic indicator bit 0, an interruption" (logior (ash (mget #x5307 1 0) 4) *ccw-irqs*) #x11)
  (cc #x22 6)
  (chk "4.3.2.5 READ_CONF of revision 0: the guest's order" (bget 0 6) #x112233445566))

(defun main ()
  (test-pci-ids)
  (test-pci-split)
  (test-packed)
  (test-pci-legacy)
  (test-mmio)
  (test-hostile)
  (test-memory)
  (test-turns)
  (test-later)
  (test-duo)
  (test-ccw)
  (test-ccw-legacy)
  (host-write-string (if (= *fails* 0) "PASS" "FAILED")) (host-newline))

(define-entry virtio-main "main" () (main))
#-ctil (main)
