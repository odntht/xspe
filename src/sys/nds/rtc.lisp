;;;; rtc.lisp - the DS's clock: the date and time the RTC gives, and the RTC chip's serial port for an ARM7 that runs its program.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2016-2026 melonDS team
;;;; Copyright 2026 the ScarletNX contributors
;;;;
;;;; The clock (CLOCK-DATE) is the host's, in UTC (the platform gives no time
;;;; zone), or with --deterministic 2026-01-01 00:00:00 and the guest's time
;;;; since the boot. The HLE ARM7 answers the SDK's clock service with it
;;;; (arm7/pxi.lisp); an ARM7 that runs its program reads the RTC chip on
;;;; RTC 04000138h, a port of [MELONDS] src/RTC.cpp (GPL-3.0-or-later, the
;;;; DS's part): bit 0 data, 1 the clock, 2 the chip select, 4 bit 0 written
;;;; (else read). With the select high, each low clock writes or reads a bit
;;;; of the byte, from bit 0. The first byte is the command (written 0110
;;;; then the command's 3 bits and the read bit, or reversed), then its data:
;;;;
;;;;   0  status register 1: bit 1 24-hour mode (0 at the reset), its bits
;;;;      4-7 cleared by a read; bit 0 written resets the chip
;;;;   4  status register 2: the interrupts asked for, below
;;;;   2  the date and time, 7 BCD bytes: year (2000-2099), month, day, the
;;;;      day of the week (0 Sunday), hour (bit 6 the afternoon), minute,
;;;;      second; 6 the time alone, its last 3
;;;;   1, 5  the alarms, 3 bytes each: the day of the week, the hour, the
;;;;      minute, each compared where its bit 7 is set (alarm 1 without
;;;;      status 2's bit 2: a byte, INT1's frequencies); 3 the clock's
;;;;      adjustment (kept); 7 a free register
;;;;
;;;; The date and time are the clock's at the command. A date or time the
;;;; program writes counts from its last byte on: *CLOCK-OFFSET* is what it
;;;; adds to the host's clock, and *CLOCK-WEEKDAY* to the day of the week,
;;;; which the chip counts alone. Neither is kept after the run. A byte out of
;;;; its range is the lowest one, a day past its month's end the next month's
;;;; first. Status 1's reset puts the clock at 2000-01-01 00:00:00.
;;;;
;;;; The interrupts (status 2; [MELONDS]'s ProcessIRQ). INT1, bits 0-3: x001
;;;; 1, 2, 4, 8 and 16 Hz by alarm 1's bits 0-4 (several: each edge where one
;;;; of them falls after all were up); x010, x011 each minute; 0100 alarm 1,
;;;; at the minute that matches. INT2, bit 6: alarm 2. The one that comes sets
;;;; its bit of status 1 (4 INT1, 5 INT2, until read) and, when neither was up
;;;; and RCNT's bits 15, 14, 8 are 1, 0, 1, the ARM7's interrupt 7. The board
;;;; looks at them 32 times a guest second (RTC-EVENT), only while status 2 asks
;;;; for one: with the host's clock a minute is seen at the next look. INT1's
;;;; 32 kHz output (bit 3) is not described: it is said once and asks nothing.

(in-package :sys.nds)

;; the host's clock in microseconds (CLOCK 1: the time of day, since 1970-01-01 UTC)
(defhost host-time-usec ((clock u32)) u64 0)

(defun bcd (v) (declare (type u32 v)) (logior (ash (floor v 10) 4) (mod v 10)))
(defun unbcd (v) (declare (type u32 v)) (+ (* 10 (ash v -4)) (logand v 15)))

(declaim (type u64 *clock-offset*) (type u8 *clock-weekday*))
(defparameter *clock-offset* 0)          ; the seconds a date the program wrote adds, modulo 2^64
(defparameter *clock-weekday* 0)         ; the days its day of the week adds, 0-6

(defun clock-host-seconds ()
  "the seconds since 1970-01-01 00:00:00 UTC: the host's, or with --deterministic 2026-01-01 and the guest's time"
  (if (= *board-deterministic* 1)
      (+ 1767225600 (floor (+ *cycles* *board-slept*) +bus-hz+))
      (floor (host-time-usec 1) 1000000)))

(defun clock-seconds ()
  "the clock's seconds since 1970-01-01 00:00:00: the host's and what the program set"
  (wrap 64 (+ (clock-host-seconds) *clock-offset*)))

(declaim (type (simple-array u8 (7)) *clock-bytes*))
(defparameter *clock-bytes* (make-array 7 :element-type 'u8 :initial-element 0))

(defun clock-date (mode24)
  "the clock's date and time into *CLOCK-BYTES*, as the RTC gives them: BCD, the afternoon's bit in the hour, the
   hour 0-23 with MODE24 1, else 0-11"
  (declare (type u8 mode24))
  (let* ((secs (clock-seconds)) (days (floor secs 86400)) (tod (mod secs 86400))
         ;; the civil date of DAYS since 1970-01-01 (H. Hinnant's days_from_civil, inverted)
         (z (+ days 719468)) (era (floor z 146097)) (doe (- z (* era 146097)))
         (yoe (floor (- doe (floor doe 1460) (- (floor doe 36524)) (floor doe 146096)) 365))
         (doy (- doe (- (+ (* 365 yoe) (floor yoe 4)) (floor yoe 100))))
         (mp (floor (+ (* 5 doy) 2) 153)) (d (+ (- doy (floor (+ (* 153 mp) 2) 5)) 1))
         (m (if (< mp 10) (+ mp 3) (- mp 9))) (y (+ yoe (* era 400) (if (<= m 2) 1 0)))
         (hour (floor tod 3600)) (pm (if (>= hour 12) #x40 0)))
    (declare (type u64 secs days tod z era doe yoe doy mp d m y hour) (type u32 pm))
    (setf (aref *clock-bytes* 0) (bcd (mod y 100)) (aref *clock-bytes* 1) (bcd m) (aref *clock-bytes* 2) (bcd d)
          (aref *clock-bytes* 3) (mod (+ days 4 *clock-weekday*) 7)
          (aref *clock-bytes* 4) (logior (bcd (if (or (= mode24 1) (< hour 12)) hour (- hour 12))) pm)
          (aref *clock-bytes* 5) (bcd (floor (mod tod 3600) 60)) (aref *clock-bytes* 6) (bcd (mod tod 60))))
  nil)

;;; ---- the RTC chip's serial port --------------------------------------------------------------------------

(declaim (type u16 *rtc-io*) (type u8 *rtc-in* *rtc-in-bit* *rtc-out-bit* *rtc-out-pos* *rtc-cmd* *rtc-status1*
                                      *rtc-status2* *rtc-adjust* *rtc-free*)
         (type u32 *rtc-in-pos*) (type (simple-array u8 (8)) *rtc-out*) (type (simple-array u8 (6)) *rtc-alarms*)
         (type (simple-array u8 (7)) *rtc-date*) (type u8 *rtc-lines*) (type u64 *rtc-minute*) (type u16 *rcnt7*))
(defparameter *rtc-io* 0)
(defparameter *rtc-in* 0)
(defparameter *rtc-in-bit* 0)
(defparameter *rtc-in-pos* 0)
(defparameter *rtc-out* (make-array 8 :element-type 'u8 :initial-element 0))
(defparameter *rtc-out-bit* 0)
(defparameter *rtc-out-pos* 0)
(defparameter *rtc-cmd* 0)
(defparameter *rtc-status1* 0)
(defparameter *rtc-status2* 0)
(defparameter *rtc-alarms* (make-array 6 :element-type 'u8 :initial-element 0))
(defparameter *rtc-adjust* 0)
(defparameter *rtc-free* 0)
(defparameter *rtc-date* (make-array 7 :element-type 'u8 :initial-element 0))   ; a date being written
(defparameter *rtc-lines* 0)             ; the interrupts up: bit 4 INT1, 5 INT2
(defparameter *rtc-minute* 0)            ; the minute last looked at
(defparameter *rcnt7* #x8000)            ; the ARM7's RCNT (io7.lisp)

;;; ---- its interrupts --------------------------------------------------------------------------------------

(defun rtc-raise (bit)
  "the interrupt BIT (4 INT1, 5 INT2) comes"
  (declare (type u8 bit))
  (let ((up *rtc-lines*))
    (setq *rtc-lines* (logior up (ash 1 bit)) *rtc-status1* (logior *rtc-status1* (ash 1 bit)))
    (when (and (= up 0) (= (logand *rcnt7* #xC100) #x8100)) (board-irq-raise-cpu 1 +irq-rtc+)))
  nil)

(defun rtc-lower (bit)
  (declare (type u8 bit))
  (setq *rtc-lines* (logand *rtc-lines* (lognot (ash 1 bit))))
  nil)

(defun rtc-ticks ()
  "the 32nds of a second since the boot"
  (floor (* (+ *cycles* *board-slept*) 32) +bus-hz+))

(defun rtc-schedule ()
  "the next look, at the next 32nd of a second, while status 2 asks for an interrupt"
  (board-schedule +ev-rtc+ (if (= (logand *rtc-status2* #x4F) 0)
                               +ev-never+
                               (- (floor (+ (* (+ (rtc-ticks) 1) +bus-hz+) 31) 32) *board-slept*)))
  nil)

(defun rtc-frequency ()
  "INT1's steady frequency: down while every bit of the count that alarm 1's byte names is up, else up"
  (let ((mask 0) (f (aref *rtc-alarms* 2)) (n (logand (rtc-ticks) 31)))
    (declare (type u32 mask n))
    ;; bit 0 is 1 Hz, half a second the count's bit 4; bit 4 is 16 Hz, its bit 0
    (dotimes (i 5) (when (logbitp i f) (setq mask (logior mask (ash 1 (- 4 i))))))
    (if (and (/= mask 0) (/= (logand n mask) mask)) (rtc-raise 4) (rtc-lower 4)))
  nil)

(defun rtc-alarm-p (a)
  "alarm A (0, 3 its first byte) matches *CLOCK-BYTES*: the day of the week, the hour, the minute it names"
  (declare (type u8 a))
  (let ((day (aref *rtc-alarms* a)) (hour (aref *rtc-alarms* (+ a 1))) (minute (aref *rtc-alarms* (+ a 2))))
    (and (or (not (logbitp 7 day)) (= (logand day 7) (aref *clock-bytes* 3)))
         (or (not (logbitp 7 hour)) (= (logand hour #x7F) (aref *clock-bytes* 4)))
         (or (not (logbitp 7 minute)) (= (logand minute #x7F) (aref *clock-bytes* 5))))))

(defun rtc-minute-begins ()
  "a minute began: INT1's each minute, the alarms"
  (clock-date (ldb (byte 1 1) *rtc-status1*))
  (case (logand *rtc-status2* #x0F)
    ;; its line comes down before the next minute, which the program does not see
    ((2 3 6 7) (rtc-lower 4) (rtc-raise 4))
    (4 (if (rtc-alarm-p 0) (rtc-raise 4) (rtc-lower 4))))
  (when (logbitp 6 *rtc-status2*) (if (rtc-alarm-p 3) (rtc-raise 5) (rtc-lower 5)))
  nil)

(defun rtc-event ()
  "a 32nd of a second: a new minute, INT1's frequency"
  (let ((minute (floor (clock-seconds) 60)))
    (declare (type u64 minute))
    (when (/= minute *rtc-minute*) (setq *rtc-minute* minute) (rtc-minute-begins)))
  (when (= (logand *rtc-status2* #x0B) 1) (rtc-frequency))
  (rtc-schedule)
  nil)

(defun rtc-sleep (cycles)
  "CYCLES, less than a 32nd of a second, pass with the board asleep: the RTC alone goes on"
  (declare (type u64 cycles))
  (let ((before (rtc-ticks)))
    (declare (type u64 before))
    (setq *board-slept* (+ *board-slept* cycles))
    (when (and (/= (logand *rtc-status2* #x4F) 0) (/= (rtc-ticks) before)) (rtc-event)))
  nil)

(defun rtc-status2-write (v)
  (declare (type u8 v))
  (when (= (logand *rtc-status2* #x4F) 0) (setq *rtc-minute* (floor (clock-seconds) 60)))
  (setq *rtc-status2* v)
  (case (logand v #x0F)
    (0 (rtc-lower 4))
    ((1 5) (rtc-frequency))
    ((2 3 4 6 7) nil)
    (t (when (once 7) (say 0 "nds: the ARM7 asks for the RTC's 32 kHz output, which is not described: no interrupt"))))
  (unless (logbitp 6 v) (rtc-lower 5))
  (rtc-schedule)
  nil)

;;; ---- its date written --------------------------------------------------------------------------------------

(defun rtc-clock-set (seconds)
  "the clock is at SECONDS since 1970 now"
  (declare (type u64 seconds))
  (setq *clock-offset* (wrap 64 (- seconds (clock-host-seconds))) *rtc-minute* (floor seconds 60))
  nil)

(defun month-days (year month)
  "the days of MONTH (1-12) of 2000 + YEAR"
  (declare (type u32 year month))
  (case month (2 (if (= (logand year 3) 0) 29 28)) ((4 6 9 11) 30) (t 31)))

(defun rtc-date-commit ()
  "the clock from *RTC-DATE*, seven BCD bytes in their ranges"
  (let ((year (unbcd (aref *rtc-date* 0))) (month (unbcd (aref *rtc-date* 1))) (day (unbcd (aref *rtc-date* 2)))
        (hour (unbcd (logand (aref *rtc-date* 4) #x3F))) (days 0))
    (declare (type u32 year month day hour days))
    (when (> day (month-days year month))
      (setq day 1 month (+ month 1)))            ; December has 31: never past it
    (when (and (not (logbitp 1 *rtc-status1*)) (logbitp 6 (aref *rtc-date* 4))) (setq hour (+ hour 12)))
    ;; 2000-01-01 is day 10957, a Saturday
    (setq days (+ 10957 (* 365 year) (floor (+ year 3) 4) (- day 1)))
    (loop for m from 1 below month do (setq days (+ days (month-days year m))))
    (setq *clock-weekday* (mod (- (+ (aref *rtc-date* 3) 7) (mod (+ days 4) 7)) 7))
    (rtc-clock-set (+ (* 86400 (the u64 days)) (* 3600 hour) (* 60 (unbcd (aref *rtc-date* 5)))
                      (unbcd (aref *rtc-date* 6)))))
  nil)

(defun bcd-within (v least most)
  "the BCD byte V, or LEAST when it is not one from LEAST to MOST"
  (declare (type u8 v least most))
  (if (or (< v least) (> v most) (> (logand v #x0F) 9)) least v))

(defun rtc-date-write (i v)
  "byte I (0-6) of a date being written, the lowest of its range when V is out of it; the last one sets the clock"
  (declare (type u8 i v))
  (setf (aref *rtc-date* i)
        (case i
          (0 (bcd-within v 0 #x99))
          (1 (bcd-within (logand v #x1F) 1 #x12))
          (2 (bcd-within (logand v #x3F) 1 #x31))
          (3 (bcd-within (logand v 7) 0 6))
          (4 (logior (bcd-within (logand v #x3F) 0 (if (logbitp 1 *rtc-status1*) #x23 #x11)) (logand v #x40)))
          (t (bcd-within (logand v #x7F) 0 #x59))))
  (when (= i 6) (rtc-date-commit))
  nil)

;;; ---- its commands ------------------------------------------------------------------------------------------

(defun rtc-reset ()
  (setq *rtc-io* 0 *rtc-in* 0 *rtc-in-bit* 0 *rtc-in-pos* 0 *rtc-out-bit* 0 *rtc-out-pos* 0 *rtc-cmd* 0
        *rtc-status1* 0 *rtc-status2* 0 *rtc-adjust* 0 *rtc-free* 0 *rtc-lines* 0 *rtc-minute* 0
        *clock-offset* 0 *clock-weekday* 0)
  (dotimes (i 8) (setf (aref *rtc-out* i) 0))
  (dotimes (i 6) (setf (aref *rtc-alarms* i) 0))
  nil)

(defun rtc-command-read ()
  "a read command: its bytes into *RTC-OUT*"
  (let ((c (logand *rtc-cmd* #x70)))
    (case c
      (#x00 (setf (aref *rtc-out* 0) *rtc-status1*) (setq *rtc-status1* (logand *rtc-status1* #x0F)))
      (#x40 (setf (aref *rtc-out* 0) *rtc-status2*))
      ((#x20 #x60)
       (clock-date (ldb (byte 1 1) *rtc-status1*))
       (if (= c #x20)
           (dotimes (i 7) (setf (aref *rtc-out* i) (aref *clock-bytes* i)))
           (dotimes (i 3) (setf (aref *rtc-out* i) (aref *clock-bytes* (+ 4 i))))))
      (#x10 (if (logbitp 2 *rtc-status2*)
                (dotimes (i 3) (setf (aref *rtc-out* i) (aref *rtc-alarms* i)))
                (setf (aref *rtc-out* 0) (aref *rtc-alarms* 2))))
      (#x50 (dotimes (i 3) (setf (aref *rtc-out* i) (aref *rtc-alarms* (+ 3 i)))))
      (#x30 (setf (aref *rtc-out* 0) *rtc-adjust*))
      (t (setf (aref *rtc-out* 0) *rtc-free*))))
  nil)

(defun rtc-command-write (v)
  "byte *RTC-IN-POS* (from 1) of a write command"
  (declare (type u8 v))
  (let ((n *rtc-in-pos*))
    (case (logand *rtc-cmd* #x70)
      (#x00 (when (= n 1)
              (when (logbitp 0 v)
                (setq *rtc-status1* 0 *rtc-adjust* 0 *rtc-free* 0 *rtc-lines* 0 *clock-weekday* 0)
                (dotimes (i 6) (setf (aref *rtc-alarms* i) 0))
                (rtc-clock-set 946684800)              ; 2000-01-01
                (rtc-status2-write 0))
              (setq *rtc-status1* (logior (logand *rtc-status1* #xF0) (logand v #x0E)))))
      (#x40 (when (= n 1) (rtc-status2-write v)))
      (#x20 (when (<= n 7) (rtc-date-write (- n 1) v)))
      (#x60 (when (<= n 3) (rtc-date-write (+ n 3) v)))
      (#x10 (if (logbitp 2 *rtc-status2*)
                (when (<= n 3) (setf (aref *rtc-alarms* (- n 1)) v))
                (when (= n 1) (setf (aref *rtc-alarms* 2) v))))
      (#x50 (when (<= n 3) (setf (aref *rtc-alarms* (+ 2 n)) v)))
      (#x30 (when (= n 1) (setq *rtc-adjust* v)))
      (t (when (= n 1) (setq *rtc-free* v)))))
  nil)

(defun rtc-byte-in (v)
  (declare (type u8 v))
  (if (= *rtc-in-pos* 0)
      (progn
        ;; 0110 first: the command's bits reversed (bit 0 the read bit)
        (setq *rtc-cmd* (if (= (logand v #xF0) #x60)
                            (logior (ash (ldb (byte 1 0) v) 7) (ash (ldb (byte 1 1) v) 6) (ash (ldb (byte 1 2) v) 5)
                                    (ash (ldb (byte 1 3) v) 4) 6)
                            v))
        ;; a date being written starts from the clock's: its time alone keeps the day
        (clock-date (ldb (byte 1 1) *rtc-status1*))
        (dotimes (i 7) (setf (aref *rtc-date* i) (aref *clock-bytes* i)))
        (when (logbitp 7 *rtc-cmd*) (rtc-command-read)))
      (when (= (logand *rtc-cmd* #x0F) 6) (rtc-command-write v)))
  nil)

(defun rtc-read () *rtc-io*)

(defun rtc-write (val byte)
  "RTC written: VAL (BYTE 1: its low byte alone)"
  (declare (type u32 val) (type u8 byte))
  (let ((v (if (= byte 1) (logior (logand val #xFF) (logand *rtc-io* #xFF00)) (logand val #xFFFF))))
    (declare (type u32 v))
    (when (logbitp 2 v)
      (if (not (logbitp 2 *rtc-io*))
          ;; the select rises: a transfer begins
          (progn (setq *rtc-in* 0 *rtc-in-bit* 0 *rtc-in-pos* 0 *rtc-out-bit* 0 *rtc-out-pos* 0)
                 (dotimes (i 8) (setf (aref *rtc-out* i) 0)))
          (unless (logbitp 1 v)
            (if (logbitp 4 v)
                (progn
                  (when (logbitp 0 v) (setq *rtc-in* (logior *rtc-in* (ash 1 *rtc-in-bit*))))
                  (setq *rtc-in-bit* (+ *rtc-in-bit* 1))
                  (when (= *rtc-in-bit* 8)
                    (rtc-byte-in *rtc-in*)
                    (setq *rtc-in-bit* 0 *rtc-in* 0 *rtc-in-pos* (+ *rtc-in-pos* 1))))
                (progn
                  (setq *rtc-io* (logior (logand *rtc-io* #xFFFE)
                                         (ldb (byte 1 *rtc-out-bit*) (aref *rtc-out* *rtc-out-pos*))))
                  (setq *rtc-out-bit* (+ *rtc-out-bit* 1))
                  (when (= *rtc-out-bit* 8)
                    (setq *rtc-out-bit* 0)
                    (when (< *rtc-out-pos* 7) (setq *rtc-out-pos* (+ *rtc-out-pos* 1)))))))))
    (setq *rtc-io* (if (logbitp 4 v) v (logior (logand *rtc-io* 1) (logand v #xFFFE)))))
  nil)
