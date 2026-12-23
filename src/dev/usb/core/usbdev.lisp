;;;; usbdev.lisp - a USB device that a machine describes: its control endpoint here, what it is and does by five hooks.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A host controller serves it on one of its ports ([USB20] chapter 9). This part has what every device does the same: its
;;;; address and configuration, and the standard requests of the control endpoint. The machine defines again
;;;;   USB-DEV-DESCRIBE  a descriptor, put byte by byte with USB-DEV-PUT; none put is a stall
;;;;   USB-DEV-ASKED     a class's or vendor's request that wants bytes back, put the same way
;;;;   USB-DEV-TOLD      a class's or vendor's request with its bytes, at a bus address
;;;;   USB-DEV-IN        an IN endpoint: up to so many bytes to a bus address -> how many, or +USB-NAK+ for none now
;;;;   USB-DEV-OUT       an OUT endpoint: bytes at a bus address -> 1 taken, 0 not now

(in-package :dev.usb.core)

(defconstant +usb-nak+ #xFFFFFFFF)

(defstruct (usb-dev (:conc-name usb-dev-))
  (addr 0 :type (unsigned-byte 32))
  (new-addr 0 :type (unsigned-byte 32))   ; SET_ADDRESS's, taken when its status stage ends
  (cfg 0 :type (unsigned-byte 32))
  (lo 0 :type (unsigned-byte 32))         ; the SETUP's eight bytes
  (hi 0 :type (unsigned-byte 32))
  (n 0 :type (unsigned-byte 32))          ; the answer's bytes, and how many are sent
  (at 0 :type (unsigned-byte 32))
  (stall 0 :type (unsigned-byte 32))      ; 1: the request is none that it knows
  (buf (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (256))))

(declaim (notinline usb-dev-describe usb-dev-asked usb-dev-told usb-dev-in usb-dev-out))
(defun usb-dev-describe (d type index) (declare (type usb-dev d) (type u32 type index) (ignore d type index)) nil)
(defun usb-dev-asked (d lo hi) (declare (type usb-dev d) (type u32 lo hi) (ignore d lo hi)) nil)
(defun usb-dev-told (d lo hi a n) (declare (type usb-dev d) (type u32 lo hi a n) (ignore d lo hi a n)) nil)
(defun usb-dev-in (d ep a max) (declare (type usb-dev d) (type u32 ep a max) (ignore d ep a max)) +usb-nak+)
(defun usb-dev-out (d ep a n) (declare (type usb-dev d) (type u32 ep a n) (ignore d ep a n)) 1)

(defun usb-dev-put (d v)
  "the byte V behind the answer so far"
  (declare (type usb-dev d) (type u32 v))
  (when (< (usb-dev-n d) 256)
    (setf (aref (usb-dev-buf d) (usb-dev-n d)) (logand v #xFF) (usb-dev-n d) (+ (usb-dev-n d) 1)))
  nil)

(defun usb-dev-reset (d)
  "a reset on its port: address 0, not configured"
  (declare (type usb-dev d))
  (setf (usb-dev-addr d) 0 (usb-dev-new-addr d) 0 (usb-dev-cfg d) 0 (usb-dev-lo d) 0 (usb-dev-hi d) 0
        (usb-dev-n d) 0 (usb-dev-at d) 0 (usb-dev-stall d) 0)
  nil)

(defun usb-dev-setup (d lo hi)
  "a SETUP of the control endpoint: the answer made ready, or what is asked done, but for a request that brings bytes"
  (declare (type usb-dev d) (type u32 lo hi))
  (let ((in (logbitp 7 lo)) (kind (ldb (byte 2 5) lo)) (req (usb-setup-brequest lo)) (v (usb-setup-wvalue lo)) (len (usb-setup-wlength hi)))
    (declare (type u32 kind req v len))
    (setf (usb-dev-lo d) lo (usb-dev-hi d) hi (usb-dev-n d) 0 (usb-dev-at d) 0 (usb-dev-stall d) 0 (usb-dev-new-addr d) (usb-dev-addr d))
    (cond ((/= kind 0) (cond (in (usb-dev-asked d lo hi)) ((= len 0) (usb-dev-told d lo hi 0 0))))
          ((= req +usb-req-set-address+) (setf (usb-dev-new-addr d) (logand v 127)))
          ((= req +usb-req-get-descriptor+) (usb-dev-describe d (ash v -8) (logand v 255)))
          ((= req +usb-req-set-config+) (setf (usb-dev-cfg d) v))
          ((= req +usb-req-get-config+) (usb-dev-put d (usb-dev-cfg d)))
          ((= req +usb-req-get-status+) (usb-dev-put d 0) (usb-dev-put d 0))
          ((= req +usb-req-get-interface+) (usb-dev-put d 0)))
    (when (and in (/= len 0) (= (usb-dev-n d) 0)) (setf (usb-dev-stall d) 1))
    (setf (usb-dev-n d) (min (usb-dev-n d) len)))
  nil)

(defun usb-dev-ep0-left (d) (declare (type usb-dev d)) (- (usb-dev-n d) (usb-dev-at d)))
(defun usb-dev-ep0-take (d)
  (declare (type usb-dev d))
  (let ((v (aref (usb-dev-buf d) (logand (usb-dev-at d) 255))))
    (setf (usb-dev-at d) (+ (usb-dev-at d) 1))
    v))
(defun usb-dev-ep0-done (d)
  "the status stage: a new address counts from here"
  (declare (type usb-dev d))
  (setf (usb-dev-addr d) (usb-dev-new-addr d))
  nil)
