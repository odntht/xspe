;;;; xport.lisp - a device's notifications and reset sent to its transport: PCI, MMIO or CCW.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The rings (ring.lisp) and the reset (virtio.lisp) do not know the
;;;; transport; these send each to the one VIO-PCI-INIT, VIO-MMIO-INIT or
;;;; VIO-CCW-INIT gave the device. The branch is on the device instance, not
;;;; on the machine: one machine may have virtio devices on more than one
;;;; transport (a PCI bus and MMIO blocks), so it is the device's state, as a
;;;; register is.

(in-package :dev.bus.virtio)

(defun vio-used-signal (d q)
  "the used buffer notification of queue Q ([VIRTIO13] 2.3)"
  (declare (type vio d) (type u32 q))
  (let ((tr (vo-transport d)))
    (declare (type u32 tr))
    (cond ((= tr +vio-pci+) (vio-pci-signal d (aref (vo-q-vec d) q) 1))
          ((= tr +vio-mmio+) (mmio-signal d 1))
          ((= tr +vio-ccw+) (ccw-queue-signal d q))
          (t (vio-refuse d +rf-transport+ "a notification before the device has a transport: none"))))
  nil)

(defun vio-config-notify (d)
  "the configuration change notification ([VIRTIO13] 2.5.2): after the device changed its space with VIO-CFG-PUT, or
   set DEVICE_NEEDS_RESET"
  (declare (type vio d))
  (let ((tr (vo-transport d)))
    (declare (type u32 tr))
    (cond ((= tr +vio-pci+) (vio-pci-signal d (vo-cfg-vec d) 2))
          ((= tr +vio-mmio+) (mmio-signal d 2))
          ((= tr +vio-ccw+) (ccw-config-signal d))
          (t (vio-refuse d +rf-transport+ "a notification before the device has a transport: none"))))
  nil)

(defun vio-transport-reset (d)
  "the transport's part of the device reset"
  (declare (type vio d))
  (let ((tr (vo-transport d)))
    (declare (type u32 tr))
    (cond ((= tr +vio-pci+) (pci-transport-reset d))
          ((= tr +vio-mmio+) (mmio-transport-reset d))
          ((= tr +vio-ccw+) (ccw-transport-reset d))
          (t nil)))
  nil)
