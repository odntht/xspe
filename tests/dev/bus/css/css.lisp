;;;; css.lisp - tests of the S/370 channels (src/dev/bus/css): channel programs on a test device.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The device of kind 1 answers: write (01) takes the data, read (02) gives
;;;; the bytes 1, 2, 3 ..., sense (04) gives #x40 then zeros, NOP (03) ends,
;;;; command #x0B waits until the test makes it ready and resumes it, command #x13 ends with the status
;;;; modifier. The cases ([S370POP] chapters 12 and 13): START I/O to no
;;;; device, a write chained to a read with data chaining over two CCWs, the
;;;; CSW at 64 when the interruption is taken after the latency, incorrect
;;;; length and SLI, a first CCW that is a TIC, TIC, a TIC after a
;;;; TIC, a count of zero, the status
;;;; modifier skipping a CCW, IDA, protection, a waiting command and HALT
;;;; I/O, TEST I/O and START I/O with status pending, attention, IPL.

(in-package :dev.bus.css)

(declaim (type u32 *fails* *wlen* *ready*) (type u64 *now*))
(defparameter *fails* 0)
(defparameter *ready* 0)
(defparameter *wlen* 0)
(defparameter *now* 0)

(defun chk (what got want)
  (declare (type u64 got want))
  (host-write-string (if (= got want) "ok " "FAIL ")) (host-write-string what) (host-write-string ": ")
  (host-write-hex got 16)
  (unless (= got want)
    (host-write-string " want ") (host-write-hex want 16)
    (setq *fails* (+ *fails* 1)))
  (host-newline))

(defun css-now () *now*)

(defun css-store-csw (csw)
  (declare (type u64 csw))
  (mem-write 64 64 csw :be))

(defun css-check-block (a key write)
  "storage of 64K; the block at #x8000 has key 3, the others key 0"
  (declare (type u32 a) (type u8 key write) (ignore write))
  (cond ((>= a #x10000) 2)
        ((and (= (logand a #xF800) #x8000) (/= key 0) (/= key 3)) 1)
        (t 0)))

(defun css-device-ccw (kind unit cmd count chained)
  (declare (type u8 kind cmd chained) (type u16 unit) (type u32 count) (ignore kind unit chained))
  (cond ((= cmd #x01) (setq *wlen* count) (logior #x0C 0))
        ((= cmd #x02) (dotimes (i 8) (setf (aref *css-buf* i) (+ i 1)))
         (logior #x0C (ash (if (> count 8) (- count 8) 0) 8) (if (< count 8) #x1000000 0)))
        ((= cmd #x04) (setf (aref *css-buf* 0) #x40)
         (logior #x0C (ash (if (> count 1) (- count 1) 0) 8)))
        ((= cmd #x0B) (if (= *ready* 0) +css-wait+ (logior #x0C (ash (- count 1) 8))))
        ((= cmd #x13) #x4C)
        (t #x0C)))

(defun ccw (a cmd data flags count)
  (declare (type u32 a data count) (type u8 cmd flags))
  (mem-write 64 a (logior (ash cmd 56) (ash data 32) (ash flags 24) count) :be))

(defun caw (key a)
  (declare (type u32 a) (type u8 key))
  (mem-write 32 72 (logior (ash key 28) a) :be))

(defun csw () (mem-read 64 64 :be))

(defun settle ()
  "the latency passes"
  (setq *now* (+ *now* *css-latency*)))

(defun main ()
  (css-reset)
  (chk "attach 0191" (css-attach #x191 1 0) 0)
  (chk "attach 0191 again" (css-attach #x191 1 1) +css-none+)
  (chk "SIO to no device" (css-sio #x192) 3)
  (chk "TIO idle" (css-tio #x191) 0)
  ;; a write with data chaining over two CCWs (3 + 5 bytes), command-chained to a read of 8
  (dotimes (i 8) (mem-write 8 (+ #x2000 i) (+ #x10 i)))
  (ccw #x1000 #x01 #x2000 #xC0 3)
  (ccw #x1008 #x01 #x2003 #x40 5)
  (ccw #x1010 #x02 #x3000 #x00 8)
  (caw 0 #x1000)
  (chk "SIO chain" (css-sio #x191) 0)
  (chk "write of 8 bytes" *wlen* 8)
  (chk "read data" (mem-read 64 #x3000 :be) #x0102030405060708)
  (chk "SIO while pending" (css-sio #x191) 1)
  (chk "CSW stored by SIO" (csw) #x000010180C000000)
  (chk "TIO cleared" (css-tio #x191) 0)
  ;; the interruption after the latency
  (ccw #x1000 #x03 0 0 1)
  (caw 0 #x1000)
  (css-sio #x191)
  (chk "not yet due" (css-take #x40000000) #xFFFFFFFF)
  (settle)
  (chk "masked channel" (css-take #x80000000) #xFFFFFFFF)
  (chk "taken" (css-take #x40000000) #x191)
  (chk "CSW of NOP" (csw) #x000010080C000000)
  ;; incorrect length: a read of 16 gets 8; with SLI none
  (ccw #x1000 #x02 #x3000 #x00 16)
  (caw 0 #x1000) (css-sio #x191) (settle) (css-take #x40000000)
  (chk "IL" (csw) #x000010080C400008)
  (ccw #x1000 #x02 #x3000 #x20 16)
  (caw 0 #x1000) (css-sio #x191) (settle) (css-take #x40000000)
  (chk "SLI" (csw) #x000010080C000008)
  ;; a read of 4 of the 8 bytes: incorrect length (the device had more); with SLI none
  (ccw #x1000 #x02 #x3000 #x00 4)
  (caw 0 #x1000) (css-sio #x191) (settle) (css-take #x40000000)
  (chk "IL, more data" (csw) #x000010080C400000)
  (ccw #x1000 #x02 #x3000 #x20 4)
  (caw 0 #x1000) (css-sio #x191) (settle) (css-take #x40000000)
  (chk "SLI, more data" (csw) #x000010080C000000)
  ;; a first CCW that is a TIC: the CSW stored by START I/O; TIC; a TIC after a TIC; a count of zero
  (ccw #x1000 #x08 #x1100 0 0)
  (caw 0 #x1000)
  (chk "SIO first TIC" (css-sio #x191) 1)
  (chk "first TIC CSW" (csw) #x0000100800200000)
  (ccw #x1000 #x03 0 #x40 1)
  (ccw #x1008 #x08 #x1100 0 0)
  (ccw #x1100 #x03 0 0 1)
  (caw 0 #x1000) (css-sio #x191) (settle) (css-take #x40000000)
  (chk "TIC" (csw) #x000011080C000000)
  (ccw #x1100 #x08 #x1200 0 0)
  (caw 0 #x1000) (css-sio #x191) (settle) (css-take #x40000000)
  (chk "TIC to TIC" (csw) #x0000110800200000)
  (ccw #x1000 #x03 0 0 0)
  (caw 0 #x1000)
  (chk "SIO count 0" (css-sio #x191) 1)
  (chk "count 0" (csw) #x0000100800200000)
  ;; the status modifier skips the next CCW
  (ccw #x1000 #x13 0 #x40 1)
  (ccw #x1008 #x04 #x3000 0 1)
  (ccw #x1010 #x03 0 0 1)
  (caw 0 #x1000) (css-sio #x191) (settle) (css-take #x40000000)
  (chk "SM skip" (csw) #x000010180C000000)
  ;; IDA: a read of 8 over two IDAWs (#x37FC, #x4000)
  (mem-write 32 #x1800 #x37FC :be)
  (mem-write 32 #x1804 #x4000 :be)
  (ccw #x1000 #x02 #x1800 #x04 8)
  (caw 0 #x1000) (css-sio #x191) (settle) (css-take #x40000000)
  (chk "IDA first" (mem-read 32 #x37FC :be) #x01020304)
  (chk "IDA second" (mem-read 32 #x4000 :be) #x05060708)
  ;; protection: key 5 reading into the key-3 block; key 3 may
  (ccw #x1000 #x02 #x8000 0 8)
  (caw 5 #x1000) (css-sio #x191) (settle) (css-take #x40000000)
  (chk "protection" (csw) #x500010080C100000)
  (caw 3 #x1000) (css-sio #x191) (settle) (css-take #x40000000)
  (chk "key 3" (csw) #x300010080C000000)
  ;; a waiting command: busy, HALT I/O ends it
  (ccw #x1000 #x0B #x3000 0 1)
  (caw 0 #x1000)
  (chk "SIO wait" (css-sio #x191) 0)
  (chk "TIO busy" (css-tio #x191) 2)
  (chk "SIO busy" (css-sio #x191) 2)
  (chk "HIO" (css-hio #x191) 1)
  (chk "HIO CSW" (csw) #x0000100800000000)
  ;; resumed instead: the program goes on
  (ccw #x1008 #x03 0 0 1)
  (ccw #x1000 #x0B #x3000 #x40 1)
  (caw 0 #x1000) (css-sio #x191)
  (chk "TIO waiting" (css-tio #x191) 2)
  (setq *ready* 1)
  (css-resume #x191)
  (chk "TIO after resume (not due yet: pending)" (css-tio #x191) 1)
  ;; attention
  (chk "attention" (css-attention #x191) 1)
  (chk "attention again (pending)" (css-attention #x191) 0)
  (settle)
  (chk "attention taken" (css-take #x40000000) #x191)
  (chk "attention CSW" (csw) #x0000000080000000)
  (chk "TCH 1" (css-tch 1) 0)
  (chk "TCH 2" (css-tch 2) 3)
  ;; IPL: the implied read of 24 bytes at 0 (the device gives 8: SLI), chained to the NOP at 8
  (dotimes (i 24) (mem-write 8 i 0))
  (ccw 8 #x03 0 0 1)
  (chk "IPL" (css-ipl #x191) #x000000100C000000)
  (chk "IPL data" (mem-read 64 0 :be) #x0102030405060708)
  (chk "IPL leaves nothing pending" (css-tio #x191) 0)
  (chk "IPL to no device" (css-ipl #x192) #xFFFFFFFFFFFFFFFF)
  (chk "programs" *css-programs* 17)
  (host-write-string (if (= *fails* 0) "PASS" "FAILED")) (host-newline))

(define-entry css-main "main" () (main))
(main)
