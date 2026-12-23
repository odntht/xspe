;;;; package.lisp - the DEV.BUS.VIRTIO package: virtio devices, their virtqueues and their PCI, MMIO and CCW transports.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :dev.bus.virtio
  (:use :cl :core :lib :dev :dev.bus.pci)
  (:export
    ;; types.lisp
    #:+vio-rev-095+ #:+vio-rev-10+ #:+vio-rev-11+ #:+vio-rev-12+ #:+vio-rev-13+
    #:+vio-f-notify-on-empty+ #:+vio-f-any-layout+ #:+vio-f-indirect-desc+ #:+vio-f-event-idx+ #:+vio-f-unused+
    #:+vio-f-version-1+ #:+vio-f-access-platform+ #:+vio-f-ring-packed+ #:+vio-f-in-order+ #:+vio-f-order-platform+
    #:+vio-f-sr-iov+ #:+vio-f-notification-data+ #:+vio-f-notif-config-data+ #:+vio-f-ring-reset+ #:+vio-f-admin-vq+
    #:vio-type-id #:vio-type-name #:vio-type-transitional
    #:+vio-id-net+ #:+vio-id-blk+ #:+vio-id-console+ #:+vio-id-rng+ #:+vio-id-balloon+ #:+vio-id-iomem+
    #:+vio-id-rpmsg+ #:+vio-id-scsi+ #:+vio-id-9p+ #:+vio-id-wlan+ #:+vio-id-rproc-serial+ #:+vio-id-caif+
    #:+vio-id-memory-balloon+ #:+vio-id-gpu+ #:+vio-id-clock+ #:+vio-id-input+ #:+vio-id-vsock+ #:+vio-id-crypto+
    #:+vio-id-sdm+ #:+vio-id-pstore+ #:+vio-id-iommu+ #:+vio-id-mem+ #:+vio-id-sound+ #:+vio-id-fs+ #:+vio-id-pmem+
    #:+vio-id-rpmb+ #:+vio-id-hwsim+ #:+vio-id-video-encoder+ #:+vio-id-video-decoder+ #:+vio-id-scmi+ #:+vio-id-nsm+
    #:+vio-id-i2c+ #:+vio-id-watchdog+ #:+vio-id-can+ #:+vio-id-dmabuf+ #:+vio-id-param-serv+ #:+vio-id-audio-policy+
    #:+vio-id-bt+ #:+vio-id-gpio+ #:+vio-id-rdma+ #:+vio-id-camera+ #:+vio-id-ism+ #:+vio-id-spi+
    ;; virtio.lisp: the device, its hooks, its features, its configuration space, DEFVIRTIO
    #:vio #:make-vio #:defvirtio
    #:+vio-queues+ #:+vio-qsize+ #:+vio-segs+ #:+vio-config+ #:+vio-no-vector+
    #:+vio-s-acknowledge+ #:+vio-s-driver+ #:+vio-s-driver-ok+ #:+vio-s-features-ok+ #:+vio-s-needs-reset+
    #:+vio-s-failed+
    #:+vio-ev-none+ #:+vio-ev-config+ #:+vio-ev-reset+ #:+vio-ev-live+ #:+vio-ev-qreset+ #:+vio-later+
    #:vio-dma-read8 #:vio-dma-write8 #:vio-legacy-be #:vio-signal
    #:vio-memory #:vio-mem-p #:vio-rd #:vio-wr #:vio-init #:vio-queue #:vio-shm #:vio-field #:vio-offer #:vio-offer-legacy #:vio-withdraw
    #:vio-need #:vio-offered-p #:vio-has #:vio-legacy-p #:vio-packed-p #:vio-cfg-get #:vio-cfg-put #:vio-reset
    #:vio-take-event #:vio-live-p
    #:vo-id #:vo-rev #:vo-status #:vo-gen #:vo-isr #:vo-nq #:vo-be #:vo-head #:vo-ndesc #:vo-irq #:vo-refused
    ;; ring.lisp: the request API
    #:vio-pop #:vio-push #:vio-flush #:vio-done #:vio-queue-ready-p #:vio-need-event
    #:vio-chain #:vio-more-p #:vio-in-len #:vio-out-len #:vio-seg-count #:vio-seg-in-count
    #:vio-seg-addr #:vio-seg-len
    #:vio-in8 #:vio-in16 #:vio-in32 #:vio-in64 #:vio-out8 #:vio-out16 #:vio-out32 #:vio-out64
    #:vio-vin16 #:vio-vin32 #:vio-vin64 #:vio-vout16 #:vio-vout32 #:vio-vout64
    ;; pci.lisp
    #:+vio-pci-legacy+ #:+vio-pci-transitional+ #:+vio-pci-modern+
    #:vio-pci-init #:vio-pci-set-vendor-cap #:vio-pci-cfg #:vio-pci-irq #:vio-pci-set-source #:vio-pci-shm-offset
    #:vio-pci-cfg-read #:vio-pci-cfg-write #:vio-pci-read #:vio-pci-write #:vio-pci-signal
    ;; mmio.lisp
    #:+vio-mmio-magic+ #:vio-mmio-init #:vio-mmio-set-vendor #:vio-mmio-shm-base #:vio-mmio-read #:vio-mmio-write
    ;; ccw.lisp (not wired: README.md)
    #:*vio-ccw-buf* #:vio-ccw-irq #:vio-ccw-adapter-irq #:vio-ccw-init #:vio-ccw-enable #:vio-ccw-revision
    #:vio-ccw-command #:vio-ccw-notify #:vio-ccw-sense
    ;; xport.lisp
    #:vio-used-signal #:vio-config-notify))
