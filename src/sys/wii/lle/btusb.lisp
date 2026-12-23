;;;; btusb.lisp - the console's Bluetooth module on its USB port: the module of ios_bt.lisp, by its endpoints.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The console's own firmware finds it as /dev/usb/oh1/57e/305: on the second controller, vendor 057Eh, product 0305h. Its
;;;; endpoints are the Bluetooth specification's for a module on USB ([BTCORE54] Vol 4 Part B 2.1): commands go to the control
;;;; endpoint as a class's request, events come from 81h, data goes to 02h and comes from 82h. What the module answers is
;;;; IOS_BT.LISP's, the same as for a program that runs over the high-level services.
;;;;
;;;; *Not from a console: the release number, the power it asks for, and that the interface for sound (two endpoints more) is
;;;; not described.*

(in-package :sys.gc)

(defmacro bt-bytes (d &rest bytes) `(progn ,@(loop for b in bytes collect `(dev.usb.core:usb-dev-put ,d ,b))))

(defun dev.usb.core:usb-dev-describe (d type index)
  (declare (type dev.usb.core:usb-dev d) (type u32 type index) (ignore index))
  (case type
    (1 (bt-bytes d 18 1 #x10 #x01 #xE0 1 1 64 #x7E #x05 #x05 #x03 0 0 0 0 0 1))
    (2 (bt-bytes d 9 2 39 0 1 1 0 #xE0 0)
       (bt-bytes d 9 4 0 0 3 #xE0 1 1 0)
       (bt-bytes d 7 5 #x81 3 16 0 1)
       (bt-bytes d 7 5 #x82 2 64 0 1)
       (bt-bytes d 7 5 #x02 2 64 0 1)))
  nil)

(defun dev.usb.core:usb-dev-told (d lo hi a n)
  "a command, at the physical address A"
  (declare (type dev.usb.core:usb-dev d) (type u32 lo hi a n) (ignore d hi))
  (when (and (= (logand lo #xFFFF) #x0020) (/= n 0)) (bt-handle-hci-cmd a n))
  nil)

(defun dev.usb.core:usb-dev-in (d ep a max)
  (declare (type dev.usb.core:usb-dev d) (type u32 ep a max) (ignore d))
  (cond ((and (= ep 1) (/= *bt-evt-count* 0)) (bt-evt-pop-to-guest a max))
        ((and (= ep 2) (/= *bt-acl-count* 0)) (bt-acl-pop-to-guest a max))
        (t dev.usb.core:+usb-nak+)))

(defun dev.usb.core:usb-dev-out (d ep a n)
  (declare (type dev.usb.core:usb-dev d) (type u32 ep a n) (ignore d))
  (when (= ep 2) (bt-handle-acl-out a n))
  1)
