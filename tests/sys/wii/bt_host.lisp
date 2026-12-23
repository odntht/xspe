;;;; bt_host.lisp - the remote as the SDK's own Bluetooth stack meets it: what it must hear to take it and to write to it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; The order and the answers: [DOLPHIN] USB/Bluetooth/BTEmu.cpp and WiimoteDevice.cpp.

(in-package :sys.gc)

(defconstant +cmd+ #x10010000)          ; a command or a packet the host sends
(defconstant +in+ #x10011000)           ; what it is given

(defun put-bytes (pa bytes) (loop for b in bytes for i from 0 do (gc-write8 (+ pa i) b)) (length bytes))
(defun get-bytes (n) (loop for i from 0 below n collect (gc-read8 (+ +in+ i))))
(defun hci (&rest bytes) (bt-handle-hci-cmd +cmd+ (put-bytes +cmd+ bytes)))
(defun say-list (what bytes) (format t "~A~{ ~2,'0X~}~%" what bytes))
(defun events (what)
  "every event that waits, taken and printed"
  (loop while (> *bt-evt-count* 0) do (say-list what (get-bytes (bt-evt-pop-to-guest +in+ 260)))))

(gc-reset)
(dol-boot)

;; The keys the adapter keeps: all of them asked for, then one address's
(hci #x0D #x0C 7 0 0 0 0 0 0 1)
(events "keys, all:")
(hci #x0D #x0C 7 1 0 0 #xAB #x17 0 0)
(events "keys, one:")
