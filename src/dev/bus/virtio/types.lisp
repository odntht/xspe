;;;; types.lisp - the virtio device types (IDs, names, PCI IDs) and the device-independent feature bits, by revision.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The device types are [VIRTIO13] 5's table ("Device Types"): an ID, a
;;;; name, the first revision whose table lists the ID and the first whose
;;;; chapter 5 specifies the device (NIL: no revision specifies it). The
;;;; revisions are 9 (the 0.9.5 draft, [VIRTIO095]), 10 ([VIRTIO10]), 11
;;;; ([VIRTIO11]), 12 ([VIRTIO12]) and 13 ([VIRTIO13]). Two IDs are in no
;;;; table of the specification: 37 (dmabuf) is [LNXVIRTIO]'s virtio_ids.h
;;;; only, and the clock's ID 17 is the one Linux's RTC driver uses
;;;; *(unverified: drivers/virtio/virtio_rtc_driver.c, from memory; the uapi
;;;; header virtio_rtc.h does not name it)*. The transitional PCI device IDs
;;;; are [VIRTIO13] 4.1.2.1's table, which [LNXVIRTIO]'s virtio_ids.h agrees
;;;; with; the 0.9.5 draft's 2.1 table gives the subsystem IDs 1 to 10.
;;;;
;;;; A device package (src/dev/<category>/virtio-<type> later: net, blk,
;;;; scsi, console, rng, balloon, 9p, gpu, input, crypto, iommu, mem, pmem,
;;;; vsock, fs, sound, rtc, i2c, gpio, spi, scmi, nsm) names its type by its
;;;; keyword here in DEFVIRTIO (virtio.lisp); +VIO-ID-<NAME>+ is its ID.
;;;;
;;;; The device-independent feature bits ([VIRTIO13] 6, 6.3; [VIRTIO095]
;;;; appendix B) with the revision that added each: [VIRTIO10] 6 has 24, 27,
;;;; 28, 29 and 32; [VIRTIO11] 6 adds 33 to 38; [VIRTIO12] 6 adds 39 and 40;
;;;; [VIRTIO13] 6 adds 41. Bits 24 and 27 are legacy (6.3): a transitional
;;;; device offers them on its legacy interface only. Bit 30 is never
;;;; offered (6.3, "UNUSED").

(in-package :dev.bus.virtio)

;; the revisions a device can follow
(defconstant +vio-rev-095+ 9)
(defconstant +vio-rev-10+ 10)
(defconstant +vio-rev-11+ 11)
(defconstant +vio-rev-12+ 12)
(defconstant +vio-rev-13+ 13)

;; the device-independent feature bits
(defconstant +vio-f-notify-on-empty+ 24)
(defconstant +vio-f-any-layout+ 27)
(defconstant +vio-f-indirect-desc+ 28)
(defconstant +vio-f-event-idx+ 29)
(defconstant +vio-f-unused+ 30)
(defconstant +vio-f-version-1+ 32)
(defconstant +vio-f-access-platform+ 33)
(defconstant +vio-f-ring-packed+ 34)
(defconstant +vio-f-in-order+ 35)
(defconstant +vio-f-order-platform+ 36)
(defconstant +vio-f-sr-iov+ 37)
(defconstant +vio-f-notification-data+ 38)
(defconstant +vio-f-notif-config-data+ 39)
(defconstant +vio-f-ring-reset+ 40)
(defconstant +vio-f-admin-vq+ 41)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *vio-types*
    ;; (keyword id name listed-since specified-since transitional-pci-id)
    '((:net 1 "network device" 9 9 #x1000)
      (:blk 2 "block device" 9 9 #x1001)
      (:console 3 "console" 9 9 #x1003)
      (:rng 4 "entropy source" 9 9 #x1005)
      (:balloon 5 "memory ballooning (traditional)" 9 9 #x1002)
      (:iomem 6 "ioMemory" 9 nil nil)
      (:rpmsg 7 "rpmsg" 9 9 nil)
      (:scsi 8 "SCSI host" 9 9 #x1004)
      (:9p 9 "9P transport" 9 nil #x1009)
      (:wlan 10 "mac80211 wlan" 9 nil nil)
      (:rproc-serial 11 "rproc serial" 10 nil nil)
      (:caif 12 "virtio CAIF" 10 nil nil)
      (:memory-balloon 13 "memory balloon" 10 nil nil)
      (:gpu 16 "GPU device" 10 11 nil)
      (:clock 17 "Timer/Clock device" 10 nil nil)
      (:input 18 "Input device" 10 11 nil)
      (:vsock 19 "Socket device" 11 11 nil)
      (:crypto 20 "Crypto device" 11 11 nil)
      (:sdm 21 "Signal Distribution Module" 11 nil nil)
      (:pstore 22 "pstore device" 11 nil nil)
      (:iommu 23 "IOMMU device" 11 12 nil)
      (:mem 24 "Memory device" 11 12 nil)
      (:sound 25 "Sound device" 12 12 nil)
      (:fs 26 "file system device" 12 12 nil)
      (:pmem 27 "PMEM device" 12 12 nil)
      (:rpmb 28 "RPMB device" 12 12 nil)
      (:hwsim 29 "mac80211 hwsim wireless simulation device" 12 nil nil)
      (:video-encoder 30 "Video encoder device" 12 nil nil)
      (:video-decoder 31 "Video decoder device" 12 nil nil)
      (:scmi 32 "SCMI device" 12 12 nil)
      (:nsm 33 "NitroSecureModule" 12 nil nil)
      (:i2c 34 "I2C adapter" 12 12 nil)
      (:watchdog 35 "Watchdog" 12 nil nil)
      (:can 36 "CAN device" 12 nil nil)
      (:dmabuf 37 "dmabuf" nil nil nil)
      (:param-serv 38 "Parameter Server" 12 nil nil)
      (:audio-policy 39 "Audio policy device" 12 nil nil)
      (:bt 40 "Bluetooth device" 12 nil nil)
      (:gpio 41 "GPIO device" 12 12 nil)
      (:rdma 42 "RDMA device" 12 nil nil)
      (:camera 43 "Camera device" 13 nil nil)
      (:ism 44 "ISM device" 13 nil nil)
      (:spi 45 "SPI master" 13 nil nil))
    "[VIRTIO13] 5's device types; the RTC is :clock, the SPI controller :spi (its body is [LNXVIRTIO]'s virtio_spi.h)")

  (defun vio-type (key)
    "the entry of device type KEY (a keyword of *VIO-TYPES*)"
    (or (find (symbol-name key) *vio-types* :key (lambda (e) (symbol-name (first e))) :test #'string=)
        (error "no virtio device type ~S ([VIRTIO13] 5)" key))))

(defmacro define-vio-type-ids ()
  "+VIO-ID-<NAME>+ for each device type"
  `(progn
     ,@(mapcar (lambda (e) `(defconstant ,(intern (format nil "+VIO-ID-~A+" (symbol-name (first e))) :dev.bus.virtio)
                              ,(second e)))
               *vio-types*)))

(define-vio-type-ids)

(defmacro vio-type-id (key) "device type KEY's ID, a constant" (second (vio-type key)))
(defmacro vio-type-name (key) "its name, a string literal (for SAY)" (third (vio-type key)))
(defmacro vio-type-transitional (key) "its transitional PCI device ID, 0: none" (or (sixth (vio-type key)) 0))
