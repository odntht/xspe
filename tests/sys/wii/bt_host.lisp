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

;; The remote opens its two channels, and the host answers as its stack does: the connection's response, its own
;; configuration request, a response to ours. One configuration request of ours a channel
(defun packet (cid &rest bytes)
  (let ((n (length bytes)))
    (bt-handle-acl-out +cmd+ (put-bytes +cmd+ (list* #x0B #x20 (+ n 4) 0 n 0 (logand cid #xFF) (ash cid -8) bytes)))))
(defvar *signals* nil "the signals (code, first word of its data) the remote sent, oldest first")
(defun signals ()
  (loop while (> *bt-acl-count* 0)
        do (let ((b (get-bytes (bt-acl-pop-to-guest +in+ 384))))
             (when (= (nth 6 b) 1) (setq *signals* (append *signals* (list (list (nth 8 b) (nth 12 b)))))))))
(hci #x09 #x04 7 1 0 0 #xAB #x17 0 0)
(signals)
(packet 1 3 2 8 0 #x60 0 #x40 0 0 0 0 0)          ; the control channel is 60h on the host's side
(packet 1 4 1 4 0 #x40 0 0 0)
(signals)
(packet 1 3 4 8 0 #x61 0 #x41 0 0 0 0 0)          ; the interrupt channel 61h
(packet 1 4 2 4 0 #x41 0 0 0)
(signals)
(format t "signals: ~{~{~2,'0X/~2,'0X~}~^ ~}~%" *signals*)
(dolist (c '(#x60 #x61))
  (format t "configuration requests to ~2,'0X: ~D~%" c (count (list 4 c) *signals* :test #'equal)))
;; opened again, the channel is configured again
(packet 1 6 9 4 0 #x40 0 #x60 0)
(packet 1 2 10 4 0 #x11 0 #x62 0)
(packet 1 4 11 4 0 #x40 0 0 0)
(setq *signals* nil)
(signals)
(format t "after a second opening, to 62: ~D~%" (count (list 4 #x62) *signals* :test #'equal))

;; The buttons: while the program has not asked for reports without a pause, a report goes out when a button changes and
;; at no other time; asked for (12h, bit 2), one a field
(packet 1 3 12 8 0 #x61 0 #x41 0 0 0 0 0)
(signals)
(defun fields (n)
  "N fields end -> the buttons of each report they sent"
  (dotimes (i n) (vi-bt-poll-field))
  (loop while (> *bt-acl-count* 0)
        collect (let ((b (get-bytes (bt-acl-pop-to-guest +in+ 384)))) (format nil "~2,'0X:~2,'0X~2,'0X" (nth 9 b) (nth 10 b) (nth 11 b)))))
(defun hold (cross) (ref-hid-set 0 (if cross (ash 1 14) 0))) ; the host pad's south button, the GameCube pad's and the remote's A
(format t "at rest, 3 fields:~{ ~A~}~%" (fields 3))
(hold t)
(format t "A down, 3 fields:~{ ~A~}~%" (fields 3))
(hold nil)
(format t "A up, 3 fields:~{ ~A~}~%" (fields 3))
;; a change while the ring of packets is full (a long read of the remote's memory) waits and is not lost
(hold t)
(dotimes (i +bt-acl-slots+) (bt-acl-push 16))
(vi-bt-poll-field)
(format t "ring full: ~D packets, ~D with the button; then:~{ ~A~}~%" *bt-acl-count*
        (count "30:0008" (fields 0) :test #'string=) (fields 3))
(hold nil)
(fields 1)
(packet #x41 #xA2 #x12 #x04 #x30)
(signals)
(hold t)
(format t "without a pause, A down, 3 fields:~{ ~A~}~%" (fields 3))
(hold nil)
