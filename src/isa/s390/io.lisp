;;;; io.lisp - the S/370 channel I/O instructions, over the machine's channels.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; START I/O, START I/O FAST RELEASE, TEST I/O, CLEAR I/O, HALT I/O, HALT DEVICE,
;;;; TEST CHANNEL, CLEAR CHANNEL and STORE CHANNEL ID ([S370POP] 13-15 to 13-35).
;;;; Each is privileged; bits 16-31 of its second-operand address name the device
;;;; (bits 16-23 the channel, 24-31 the device on it; 13-3, "I/O Addressing").
;;;; What the channel and the device then do (the CAW at 72, the channel program,
;;;; the CSW stored at 64, the condition code) is the machine's channels': the
;;;; instructions call the functions below, which a machine defines again (they
;;;; are notinline). Here they describe a CPU with no channels: every channel is
;;;; not operational (condition code 3, 13-6), and no I/O interruption is pending.
;;;;
;;;; CONNECT CHANNEL SET and DISCONNECT CHANNEL SET (10-4, 10-6) switch the CPU's
;;;; channel set (4-42 to 4-44, "Channel-Set Switching"). The model has one CPU and
;;;; one channel set, address 0, whose home CPU it is: every other address names a
;;;; channel set that is not operational (condition code 3). While no channel set
;;;; is connected, every I/O instruction sets condition code 3 and no I/O
;;;; interruption is taken (4-44).
;;;;
;;;; S390-IO-TAKE, called by the interruption (psw.lisp) when the machine set
;;;; IOPEND, gives the device whose interruption is taken among the channels of
;;;; MASK (channel N at bit 31-N) and stores its CSW, or #xFFFFFFFF.

(in-package :isa.s390)

(declaim (notinline s390-io-start s390-io-test s390-io-clear s390-io-halt s390-io-tch s390-io-clrch
                    s390-io-stidc s390-io-take))

(defun s390-io-start (cpu dev fast)
  "START I/O (FAST 0) or START I/O FAST RELEASE (1) to device DEV -> the condition code"
  (declare (type s390 cpu) (type (unsigned-byte 16) dev) (type (unsigned-byte 8) fast) (ignore cpu dev fast))
  3)
(defun s390-io-test (cpu dev)
  "TEST I/O -> the condition code"
  (declare (type s390 cpu) (type (unsigned-byte 16) dev) (ignore cpu dev))
  3)
(defun s390-io-clear (cpu dev)
  "CLEAR I/O -> the condition code"
  (declare (type s390 cpu) (type (unsigned-byte 16) dev) (ignore cpu dev))
  3)
(defun s390-io-halt (cpu dev device-only)
  "HALT I/O (DEVICE-ONLY 0) or HALT DEVICE (1) -> the condition code"
  (declare (type s390 cpu) (type (unsigned-byte 16) dev) (type (unsigned-byte 8) device-only)
           (ignore cpu dev device-only))
  3)
(defun s390-io-tch (cpu chan)
  "TEST CHANNEL of channel CHAN -> the condition code"
  (declare (type s390 cpu) (type (unsigned-byte 8) chan) (ignore cpu chan))
  3)
(defun s390-io-clrch (cpu chan)
  "CLEAR CHANNEL -> the condition code"
  (declare (type s390 cpu) (type (unsigned-byte 8) chan) (ignore cpu chan))
  3)
(defun s390-io-stidc (cpu chan)
  "STORE CHANNEL ID (the channel ID word at real 168 is the channel's to store) -> the condition code"
  (declare (type s390 cpu) (type (unsigned-byte 8) chan) (ignore cpu chan))
  3)
(defun s390-io-take (cpu mask)
  "the device whose I/O interruption is taken (its CSW stored), or #xFFFFFFFF"
  (declare (type s390 cpu) (type (unsigned-byte 32) mask) (ignore mask))
  (setf (s390-iopend cpu) 0)
  #xFFFFFFFF)

(defmacro io-address () `(wrap 16 (ea-bd b1 d1)))
(defmacro io-channel () `(wrap 8 (ash (ea-bd b1 d1) -8)))
(defmacro io-cc (form)
  "the condition code of an I/O instruction: FORM's when the channel set is connected, else 3 (4-44)"
  `(set-cc (if (= (s390-chanset cpu) 0) ,form 3)))

(defs390 sio (:since :s360) (:doc "Start I/O")
  (privileged) (io-cc (s390-io-start cpu (io-address) 0)))
(defs390 siof (:since :s370) (:doc "Start I/O Fast Release")
  (privileged) (io-cc (s390-io-start cpu (io-address) 1)))
(defs390 tio (:since :s360) (:doc "Test I/O")
  (privileged) (io-cc (s390-io-test cpu (io-address))))
(defs390 clrio (:since :s370) (:doc "Clear I/O")
  (privileged) (io-cc (s390-io-clear cpu (io-address))))
(defs390 hio (:since :s360) (:doc "Halt I/O")
  (privileged) (io-cc (s390-io-halt cpu (io-address) 0)))
(defs390 hdv (:since :s370) (:doc "Halt Device")
  (privileged) (io-cc (s390-io-halt cpu (io-address) 1)))
(defs390 tch (:since :s360) (:doc "Test Channel")
  (privileged) (io-cc (s390-io-tch cpu (io-channel))))
(defs390 clrch (:since :s370) (:doc "Clear Channel")
  (privileged) (io-cc (s390-io-clrch cpu (io-channel))))
(defs390 stidc (:since :s370) (:doc "Store Channel ID")
  (privileged) (io-cc (s390-io-stidc cpu (io-channel))))

(defs390 concs (:since :s370) (:until :s370) (:doc "Connect Channel Set ([S370POP] 10-4)")
  (privileged)
  (let ((a (wrap 16 (ea-bd b1 d1))))
    (cond ((= (s390-chanset cpu) a) (set-cc 0))          ; already connected: nothing changes
          (t (setf (s390-chanset cpu) #xFFFF)             ; the connected set is disconnected first
             (if (= a 0)
                 (progn (setf (s390-chanset cpu) 0) (set-cc 0))
                 (set-cc 3))))))                          ; not operational

(defs390 discs (:since :s370) (:until :s370) (:doc "Disconnect Channel Set ([S370POP] 10-6)")
  (privileged)
  (let ((a (wrap 16 (ea-bd b1 d1))))
    (cond ((/= a 0) (set-cc 3))                           ; not operational
          (t (setf (s390-chanset cpu) #xFFFF) (set-cc 0)))))   ; connected here, or to no CPU: cc 0
