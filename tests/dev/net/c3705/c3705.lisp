;;;; c3705.lisp - tests of the 3705 running an NCP (src/dev/net/c3705): VTAM's exchange through channel programs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A controller at 660 on the channels of src/dev/bus/css, its NCPs named N07
;;;; and N08, no port. The host writes the PIUs VTAM sends when it activates an
;;;; NCP and a switched PU and LU ([SNARS] chapter 4, the answers of
;;;; [HYPERION] comm3705.c): ACTPU of the NCP (ERP), CONTACT, ACTPU of the PU
;;;; (cold), ACTLU, data that ask an exception response, BIND. Each answer
;;;; waits for a poll that presents attention, and a Read gives it at X'1C'
;;;; with channel end, device end and unit exception. The PIUs the NCP sends
;;;; unasked (REQCONT, the client's input unbound and bound and chained, SIG,
;;;; INOP) are made as the client would make them. The channel adapter's
;;;; commands ([C3705POO] chapter 10): command reject for Sense ID, the sense
;;;; byte and when it is reset, No-Op immediate, Write Start, Write IPL. The
;;;; attention pace with ACKSPEED 1000.

(in-package :dev.net.c3705)

(declaim (type u32 *fails*) (type u64 *now*))
(defparameter *fails* 0)
(defparameter *now* 0)

(defconstant +mask+ #x02000000 "channel 6")

(defun chk (what got want)
  (declare (type u64 got want))
  (host-write-string (if (= got want) "ok " "FAIL ")) (host-write-string what) (host-write-string ": ")
  (host-write-hex got 16)
  (unless (= got want)
    (host-write-string " want ") (host-write-hex want 16)
    (setq *fails* (+ *fails* 1)))
  (host-newline))

(defun dev.bus.css:css-now () *now*)

(defun dev.bus.css:css-caw () (mem-read 32 72 :be))

(defun dev.bus.css:css-store-csw (csw)
  (declare (type u64 csw))
  (mem-write 64 64 csw :be))

(defun dev.bus.css:css-store-status (status)
  (declare (type u16 status))
  (mem-write 16 68 status :be))

(defun dev.bus.css:css-device-ccw (kind unit cmd count chained)
  (declare (type u8 kind cmd chained) (type u16 unit) (type u32 count) (ignore kind chained))
  (c3705-ccw unit cmd count))

(defmacro put (a &rest bs)
  "the bytes BS at A"
  `(progn ,@(loop for b in bs for i from 0 collect `(mem-write 8 (+ ,a ,i) ,b))))

(defmacro input (&rest bs)
  "the client's record BS"
  `(progn ,@(loop for b in bs for i from 0 collect `(setf (aref *ca-in* ,i) ,b))
          (piu-input 0 ,(length bs))))

(defun csw () (mem-read 64 64 :be))

(defun start (cmd data flags count)
  "START I/O to 660 of the one CCW -> the condition code"
  (declare (type u8 cmd flags) (type u32 data count))
  (mem-write 64 #x1000 (logior (ash cmd 56) (ash data 32) (ash flags 24) count) :be)
  (mem-write 32 72 #x1000 :be)
  (css-sio #x660 0))

(defun ending ()
  "the program's ending interruption taken -> its CSW"
  (setq *now* (+ *now* *css-latency*))
  (css-take +mask+)
  (csw))

(defun write-piu (n)
  "Write of the N bytes at 2000 -> the CSW"
  (declare (type u32 n))
  (start #x01 #x2000 #x20 n)
  (ending))

(defmacro piu (&rest bs)
  `(progn (put #x2000 ,@bs) (write-piu ,(length bs))))

(defun read-piu ()
  "Read of 256 bytes to 3000 -> the CSW"
  (dotimes (i 64) (mem-write 32 (+ #x3000 (* i 4)) 0))
  (start #x02 #x3000 #x20 256)
  (ending))

(defun attention (us)
  "a poll at US microseconds -> the device whose attention is taken"
  (declare (type u64 us))
  (c3705-poll us)
  (setq *now* (+ *now* *css-latency*))
  (css-take +mask+))

(defun at64 (a) (declare (type u32 a)) (mem-read 64 a :be))
(defun at32 (a) (declare (type u32 a)) (mem-read 32 a :be))
(defun at16 (a) (declare (type u32 a)) (mem-read 16 a :be))

(defun main ()
  (css-reset)
  (c3705-reset)
  (chk "attach 0660" (c3705-attach #x660 1) 0)
  (put #x5000 #x4E #x30 #x37 0 0 0 0 0 #x4E #x30 #x38)        ; "N07", "N08"
  (c3705-set-name 0 0 #x5000 3)
  (c3705-set-name 0 1 #x5008 3)
  (c3705-set-ackspeed 0 1000)
  ;; ACTPU of the local NCP, ERP: answered with the contents ID N07
  (chk "write ACTPU (NCP)"
       (piu #x1C 0 #x38 0 #x08 #x01 0 1 0 #x0C #x6B #x80 0 #x11 #x02 #x05 0 0 0 0 0 1)
       #x000010080C000000)
  (chk "attention" (attention 0) #x660)
  (chk "attention CSW" (csw) #x0000000080000000)
  (chk "read +RSP(ACTPU)" (read-piu) #x000010080D0000CD)
  (chk "the buffer prefix" (at64 #x3000) #x1C00000000000000)
  (chk "+RSP(ACTPU) TH" (at64 #x301C) #x1C00080138000001)
  (chk "+RSP(ACTPU) DCF RH RU" (at64 #x3024) #x000DEB80001102D5)
  (chk "the contents ID N07" (at32 #x302C) #xF0F74040)
  (chk "its end" (at32 #x3030) #x40404000)
  (chk "read, nothing" (read-piu) #x000010080D000100)
  ;; CONTACT: the response, then CONTACTED with the NCP's sequence number
  (chk "write CONTACT" (piu #x1C 0 #x38 0 #x08 #x01 0 2 0 #x08 #x0B #x80 0 #x01 #x02 #x01 #x40 #x01)
       #x000010080C000000)
  (chk "attention" (attention 2000) #x660)
  (chk "read +RSP(CONTACT)" (read-piu) #x000010080D0000D4)
  (chk "+RSP(CONTACT) TH" (at64 #x301C) #x1C00080138000002)
  (chk "+RSP(CONTACT) RU" (at64 #x3024) #x00068B8000010201)
  (chk "read CONTACTED" (read-piu) #x000010080D0000D1)
  (chk "CONTACTED TH" (at64 #x301C) #x1C00080138000001)
  (chk "CONTACTED RH RU" (at64 #x3024) #x00090B0000010280)
  (chk "CONTACTED station, loaded" (at32 #x302C) #x40010100)
  ;; ACTPU of the switched PU, cold
  (chk "write ACTPU (PU)" (piu #x1C 0 #x40 #x01 #x08 #x01 0 3 0 #x0C #x6B #x80 0 #x11 #x01 #x05 0 0 0 0 0 1)
       #x000010080C000000)
  (chk "attention" (attention 4000) #x660)
  (chk "read +RSP(ACTPU)" (read-piu) #x000010080D0000D5)
  (chk "+RSP(ACTPU) TH" (at64 #x301C) #x1C00080140010003)
  (chk "+RSP(ACTPU) RU" (at64 #x3024) #x0005EB8000110100)
  ;; ACTLU
  (chk "write ACTLU" (piu #x1C 0 #x40 #x02 #x08 #x01 0 4 0 #x06 #x6B #x80 0 #x0D #x01 #x01) #x000010080C000000)
  (chk "attention" (attention 6000) #x660)
  (chk "read +RSP(ACTLU)" (read-piu) #x000010080D0000D6)
  (chk "+RSP(ACTLU) TH" (at64 #x301C) #x1C00080140020004)
  (chk "+RSP(ACTLU) DCF RH" (at32 #x3024) #x0004EB80)
  (chk "+RSP(ACTLU) RU" (at16 #x3028) #x000D)
  ;; data that ask an exception response: none
  (chk "write data, ER" (piu #x1C 0 #x40 #x02 #x08 #x01 0 5 0 #x05 #x03 #x90 0 #xC1 #xC2) #x000010080C000000)
  (chk "poll, nothing waits" (c3705-poll 8000) 9000)
  (chk "TIO, no attention" (css-tio #x660) 0)
  (chk "read, nothing" (read-piu) #x000010080D000100)
  ;; REQCONT, as a 3270 client's connection makes it
  (piu-reqcont 0 2)
  (chk "read REQCONT" (read-piu) #x000010080D0000CC)
  (chk "REQCONT TH" (at64 #x301C) #x1C00080138000002)
  (chk "REQCONT RH RU" (at64 #x3024) #x000E0B0000010284)
  (chk "REQCONT link, XID" (at64 #x302C) #x4001020001700017)
  ;; the line-mode client's logon, unbound: to the SSCP, CR and NL left out
  (input #xD3 #xD6 #xC7 #xD6 #xD5 #x0D #x25)
  (chk "read the logon" (read-piu) #x000010080D0000D2)
  (chk "logon TH" (at64 #x301C) #x1C00080140020001)
  (chk "logon RH RU" (at64 #x3024) #x0008038000D3D6C7)
  (chk "logon RU end" (at32 #x302C) #xD6D50000)
  ;; BIND from 0802; then the 3270's input, bound: exception response, change direction
  (chk "write BIND" (piu #x1C 0 #x40 #x02 #x08 #x02 0 1 0 #x05 #x6B #x80 0 #x31 #x01) #x000010080C000000)
  (chk "read +RSP(BIND)" (read-piu) #x000010080D0000D6)
  (chk "+RSP(BIND) TH" (at64 #x301C) #x1C00080240020001)
  (chk "+RSP(BIND) RU" (at16 #x3028) #x0031)
  (setf (aref *ca-3270* 0) 1)
  (input #x7D #x5B #x6B)
  (chk "read the 3270's record" (read-piu) #x000010080D0000D4)
  (chk "record TH" (at64 #x301C) #x1C00080240020001)
  (chk "record RH RU" (at64 #x3024) #x00060390207D5B6B)
  ;; a record longer than an RU (UNITSZ 50: 9 bytes) is chained
  (chk "unitsz 41" (c3705-set-unitsz 0 41) 0)
  (chk "unitsz 50" (c3705-set-unitsz 0 50) 1)
  (input 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20)
  (chk "read the first" (read-piu) #x000010080D0000CE)
  (chk "first in chain" (at32 #x3024) #x000C0290)
  (chk "read the middle" (read-piu) #x000010080D0000CE)
  (chk "middle" (at32 #x3024) #x000C0090)
  (chk "read the last" (read-piu) #x000010080D0000D5)
  (chk "last in chain" (at32 #x3024) #x00050190)
  (chk "last: change direction, its bytes" (at32 #x3028) #x20131400)
  (c3705-set-unitsz 0 256)
  ;; Telnet's Interrupt Process: SIG, expedited
  (setf (aref *ca-sig* 0) 1)
  (chk "read SIG" (read-piu) #x000010080D0000D4)
  (chk "SIG TH" (at64 #x301C) #x1D00080240021111)
  (chk "SIG RH RU" (at64 #x3024) #x00064B8000C90001)
  ;; the channel adapter: Sense ID rejected; the sense byte; No-Op; Write Start; Write IPL
  (chk "SIO Sense ID" (start #xE4 #x3000 #x20 7) 0)
  (chk "Sense ID: unit check" (ending) #x000010080E000007)
  (mem-write 8 #x3000 0)
  (start #x04 #x3000 #x20 1)
  (chk "Sense" (ending) #x000010080C000000)
  (chk "command reject" (mem-read 8 #x3000) #x80)
  (mem-write 64 64 0 :be)
  (chk "SIO No-Op: immediate" (start #x03 0 0 1) 1)
  (chk "its status" (at16 68) #x0C00)
  (chk "nothing left pending" (css-tio #x660) 0)
  (start #x04 #x3000 #x20 1)
  (ending)
  (chk "the sense byte after No-Op" (mem-read 8 #x3000) #x80)
  (start #x31 #x2000 #x20 4)
  (chk "Write Start 0" (ending) #x000010080C000004)
  (start #x04 #x3000 #x20 1)
  (ending)
  (chk "the sense byte after Write Start 0" (mem-read 8 #x3000) 0)
  (start #x05 #x2000 #x20 16)
  (chk "Write IPL" (ending) #x000010080C000000)
  (chk "load writes" *c3705-load-writes* 1)
  (put #x2000 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0)
  (chk "write, not FID1" (write-piu 16) #x000010080C000000)
  (chk "read, nothing" (read-piu) #x000010080D000100)
  ;; the attention pace: the polls ACKSPEED x (n x n + 1) apart, one attention for one Read
  (piu-inop 0)
  (chk "poll at 9000: attention, next" (c3705-poll 9000) 11000)
  (setq *now* (+ *now* *css-latency*))
  (chk "attention taken" (css-take +mask+) #x660)
  (chk "poll at 11000: one not answered, next" (c3705-poll 11000) 13000)
  (setq *now* (+ *now* *css-latency*))
  (chk "no second attention" (css-take +mask+) #xFFFFFFFF)
  (chk "poll at 158000" (c3705-poll 158000) 160000)
  (setq *now* (+ *now* *css-latency*))
  (chk "none yet" (css-take +mask+) #xFFFFFFFF)
  (chk "poll at 160000: again, after 150 ms" (c3705-poll 160000) 165000)
  (setq *now* (+ *now* *css-latency*))
  (chk "the second attention" (css-take +mask+) #x660)
  (chk "two not answered" (aref *ca-unack* 0) 2)
  (start #x31 #x2000 #x20 4)
  (ending)
  (chk "Write Start leaves them" (aref *ca-unack* 0) 2)
  (write-piu 16)
  (chk "a Write leaves one" (aref *ca-unack* 0) 1)
  (chk "read INOP" (read-piu) #x000010080D0000D1)
  (chk "a Read answers all" (aref *ca-unack* 0) 0)
  (chk "INOP TH" (at64 #x301C) #x1C00080138000003)
  (chk "INOP RH RU" (at64 #x3024) #x00090B0000010281)
  (chk "INOP PU, reason" (at32 #x302C) #x40010100)
  (chk "rejects" *c3705-rejects* 1)
  (chk "lost" *c3705-lost* 0)
  (host-write-string (if (= *fails* 0) "PASS" "FAILED")) (host-newline))

(define-entry c3705-main "main" () (main))
(main)
