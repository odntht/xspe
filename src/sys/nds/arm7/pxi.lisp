;;;; pxi.lisp - the HLE ARM7: the ARM7's side of the IPC FIFO answered without an ARM7 (the firmware, the clock, the touch screen, the power chip, the microphone, the save memory).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2016-2022 melonDS team
;;;; Copyright 2026 the ScarletNX contributors
;;;;
;;;; A port of [SCARLETNX-NDS] src/nds/hle/pxi.c, which ports the high-level
;;;; ARM7 of melonDS (HLE_Retail/IPC.cpp of its melonHLE branch at b42e2f4,
;;;; GPL-3.0-or-later). The SDK's ARM7 program is the same in every game but
;;;; for its version: a server of requests the ARM9 sends as words (bits 0-4
;;;; the service, bit 5 a flag, bits 6-31 the data), each answered with a word
;;;; the same way (NDS-IPC-REPLY, io.lisp). Services: 4 the firmware's flash,
;;;; 5 the clock (RTC), 6 the touch screen, 7 the sound driver (sound.lisp),
;;;; 8 the power chip, 9 the microphone, 10 wireless (no answer, as with the
;;;; radio off), 11 the save memory, 12 the OS, 13 the card, 15.
;;;;
;;;; The handshake (IPCSYNC): each count the ARM9 shows (0-4) is answered with
;;;; the next; at 5 the ARM7 shows 0 and marks its services ready (0000FFF0h
;;;; at 027FFF8Ch). Each line the ARM7 keeps the keys the ARM9 has no register
;;;; for at 027FFFA8h (X, Y, the hinge), samples the touch screen at the lines
;;;; the game asked for, and counts the frames at 027FFC3Ch at line 192.
;;;;
;;;; The devices behind the services are the machine's: the firmware's flash
;;;; is made from the user's settings the boot left (boot.lisp), and a game's
;;;; writes to it stay for the run; the clock is the host's (HOST-TIME-USEC,
;;;; in UTC: the platform gives no time zone), or with --deterministic
;;;; 2026-01-01 00:00:00 and the guest's time since the boot; the touch
;;;; screen is the host's pointer (io.lisp); no microphone (each request done,
;;;; nothing sampled). The save memory and its file
;;;; are save.lisp's.

(in-package :sys.nds)

(defconstant +pxi-firmware+ 4)
(defconstant +pxi-rtc+ 5)
(defconstant +pxi-touch+ 6)
(defconstant +pxi-sound+ 7)
(defconstant +pxi-power+ 8)
(defconstant +pxi-mic+ 9)
(defconstant +pxi-save+ 11)
(defconstant +pxi-os+ 12)
(defconstant +pxi-card+ 13)

;; a request's words as they come, 16 at most, for each of the services that take several
(declaim (type (simple-array u16 (64)) *pxi-words*) (type (simple-array u8 (8)) *power-reg*)
         (type (simple-array u32 (4)) *touch-lines*)
         (type u8 *touch-state* *flash-we* *save-words*) (type u32 *touch-samples* *save-command*
         *save-buffer*) (type u64 *pxi-requests* *pxi-unknown*))
(defparameter *pxi-words* (make-array 64 :element-type 'u16 :initial-element 0))   ; 0 firmware, 16 touch, 32 power, 48 mic
(defparameter *power-reg* (make-array 8 :element-type 'u8 :initial-element 0))
(defparameter *touch-lines* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *touch-state* 0)
(defparameter *touch-samples* 0)
(defparameter *flash-we* 0)
(defparameter *save-command* 0)
(defparameter *save-words* 0)
(defparameter *save-buffer* 0)
(defparameter *pxi-requests* 0)
(defparameter *pxi-unknown* 0)

(defun pxi-reply (service data flag)
  (declare (type u32 service data flag))
  (nds-ipc-reply (logior (logand service #x1F) (wrap 32 (ash data 6)) (ash (logand flag 1) 5)))
  nil)

(defun in-main (a) (declare (type u32 a)) (and (>= a #x02000000) (< a #x02800000)))

(defmacro pw (base i) `(aref *pxi-words* (+ ,base ,i)))

(defun pxi-gather (base data)
  "a request's word DATA into the words at BASE -> T when it was the last (bit 24)"
  (declare (type u32 base data))
  (when (logbitp 25 data) (dotimes (i 16) (setf (pw base i) 0)))
  (setf (pw base (ldb (byte 4 16) data)) (ldb (byte 16 0) data))
  (logbitp 24 data))

(defmacro m8 (a) `(dma-read 8 ,a))
(defmacro m32 (a) `(dma-read 32 ,a))

;;; ---- the firmware's flash ---------------------------------------------------------------------------------

(defun flash-make ()
  "the flash as the firmware's own would be for the user's settings at 027FFC80h (GBATEK \"DS Firmware\")"
  (dotimes (i (ash +flash-size+ -3)) (mem-write 64 (+ +flash-store+ (* 8 i)) #xFFFFFFFFFFFFFFFF :le))
  (mem-write 8 (+ +flash-store+ #x1D) #xFF)
  (mem-write 16 (+ +flash-store+ #x20) (ash #x3FE00 -3) :le)
  ;; the Wi-Fi MAC address in the header at 36h, the one the boot left at 027FFCF4h (boot.lisp) *(unverified)*
  (guest-move (+ +flash-store+ #x36) (main-at #x027FFCF4) 6)
  (dotimes (copy 2)
    (let ((s (+ +flash-store+ #x3FE00 (* copy #x100))))
      (guest-zero s #x100)
      (guest-move s (main-at #x027FFC80) #x70)
      (mem-write 16 (+ s #x70) copy :le)
      (mem-write 16 (+ s #x72) (crc16 #xFFFF s #x70) :le)))
  nil)

(defun pxi-firmware (data)
  (declare (type u32 data))
  (when (pxi-gather 0 data)
    (let ((cmd (wrap 32 (- (ash (pw 0 0) -8) #x20))))
      (case cmd
        (0 (setq *flash-we* 1) (pxi-reply +pxi-firmware+ #x0300A000 0))
        (1 (setq *flash-we* 0) (pxi-reply +pxi-firmware+ #x0300A100 0))
        (2 (let ((to (logior (ash (logand (pw 0 0) #xFF) 24) (ash (pw 0 1) 8) (ldb (byte 8 8) (pw 0 2)))))
             (declare (type u32 to))
             (if (in-main to)
                 (progn (dma-write 8 to (ash *flash-we* 1)) (pxi-reply +pxi-firmware+ #x0300A200 0))
                 (pxi-reply +pxi-firmware+ #x0300A202 0))))
        (3 (let ((to (logior (ash (pw 0 4) 16) (pw 0 5))) (from (logior (ash (logand (pw 0 0) #xFF) 16) (pw 0 1)))
                 (len (logior (ash (pw 0 2) 16) (pw 0 3))))
             (declare (type u32 to from len))
             (if (or (not (in-main to)) (> len #x40000))
                 (pxi-reply +pxi-firmware+ #x0300A302 0)
                 (progn
                   (dotimes (i len)
                     (dma-write 8 (wrap 32 (+ to i))
                                (mem-read 8 (+ +flash-store+ (logand (+ from i) (- +flash-size+ 1))))))
                   (pxi-reply +pxi-firmware+ #x0300A300 0)))))
        (5 (let ((from (logior (ash (pw 0 3) 16) (pw 0 4))) (to (logior (ash (logand (pw 0 0) #xFF) 16) (pw 0 1)))
                 (len (pw 0 2)))
             (declare (type u32 to from len))
             (if (not (in-main from))
                 (pxi-reply +pxi-firmware+ #x0300A502 0)
                 (progn
                   (dotimes (i len)
                     (mem-write 8 (+ +flash-store+ (logand (+ to i) (- +flash-size+ 1))) (m8 (wrap 32 (+ from i)))))
                   (setq *flash-we* 0)
                   (pxi-reply +pxi-firmware+ #x0300A500 0)))))
        (t (when (once 8) (say 0 "arm7: firmware request " (hex (pw 0 0) 4) " is not described"))))))
  nil)

;;; ---- the clock --------------------------------------------------------------------------------------------

(defun clock-read (date hours)
  "the clock's date and time at 027FFDE8h as the RTC gives them (rtc.lisp): BCD, 24 hours, the afternoon's bit"
  (declare (type u8 date hours))
  (clock-date 1)
  (let ((o #x027FFDE8))
    (when (= date 1) (dotimes (i 4) (dma-write 8 (+ o i) (aref *clock-bytes* i))))
    (when (= hours 1) (dotimes (i 3) (dma-write 8 (+ o 4 i) (aref *clock-bytes* (+ 4 i))))))
  nil)

(defun pxi-rtc (data)
  (declare (type u32 data))
  (let ((cmd (ldb (byte 7 8) data)))
    (cond ((or (and (>= cmd 2) (<= cmd 15)) (and (>= cmd 26) (<= cmd 34)) (>= cmd 42))
           (pxi-reply +pxi-rtc+ (logior #x8001 (ash cmd 8)) 0))
          ((= cmd #x10) (clock-read 1 1) (pxi-reply +pxi-rtc+ #x9000 0))
          ((= cmd #x11) (clock-read 1 0) (pxi-reply +pxi-rtc+ #x9100 0))
          ((= cmd #x12) (clock-read 0 1) (pxi-reply +pxi-rtc+ #x9200 0))
          ;; the alarms, the status registers and their writes: done, nothing behind them
          (t (pxi-reply +pxi-rtc+ (logior #x8000 (ash cmd 8)) 0))))
  nil)

;;; ---- the touch screen -------------------------------------------------------------------------------------

(defun touch-sample ()
  "the sample where the SDK reads it, 027FFFAAh: 12 bits of x and of y (pixels times 16), touched, valid"
  (let ((s (logior (dma-read 16 #x027FFFAA) (ash (dma-read 16 #x027FFFAC) 16))))
    (declare (type u32 s))
    (if (= *touching* 0)
        (setq s (logior (logand s #xFE000000) #x06000000))
        (setq s (logior (logand s #xF9000000) (logand (ash *touch-x* 4) #xFFF) (ash (logand (ash *touch-y* 4) #xFFF) 12)
                        #x01000000)))
    (dma-write 16 #x027FFFAA (ldb (byte 16 0) s))
    (dma-write 16 #x027FFFAC (ldb (byte 16 16) s)))
  nil)

(defun pxi-touch (data)
  (declare (type u32 data))
  (when (pxi-gather 16 data)
    (case (ash (pw 16 0) -8)
      (0 (touch-sample) (pxi-reply +pxi-touch+ #x03008000 0))
      (1 (let ((count (logand (pw 16 0) #xFF)) (first (pw 16 1)))
           (declare (type u32 count first))
           (cond ((/= *touch-state* 0) (pxi-reply +pxi-touch+ #x03008103 0))
                 ((or (= count 0) (> count 4) (>= first +frame-lines+)) (pxi-reply +pxi-touch+ #x03008102 0))
                 (t (setq *touch-samples* count)
                    (dotimes (i count)
                      (setf (aref *touch-lines* i) (mod (+ first (floor (* i +frame-lines+) count)) +frame-lines+)))
                    (setq *touch-state* 2)
                    (pxi-reply +pxi-touch+ #x03008100 0)))))
      (2 (if (/= *touch-state* 2)
             (pxi-reply +pxi-touch+ #x03008103 0)
             (progn (setq *touch-samples* 0 *touch-state* 0) (pxi-reply +pxi-touch+ #x03008200 0))))
      (3 (touch-sample) (pxi-reply +pxi-touch+ #x03008300 0))
      (t (when (once 9) (say 0 "arm7: touch screen request " (hex (pw 16 0) 4) " is not described")))))
  nil)

;;; ---- the power chip, the microphone -----------------------------------------------------------------------

(defun power-utility (op)
  "the power chip's register 0 after the utility operation OP: the power light, the backlights, the amplifier"
  (declare (type u32 op))
  (let ((r0 (aref *power-reg* 0)))
    (declare (type u8 r0))
    (setf (aref *power-reg* 0)
          (case op
            (1 (logand r0 (lognot #x10))) (2 (logior r0 #x30)) (3 (logior (logand r0 (lognot #x20)) #x10))
            (4 (logior r0 4)) (5 (logand r0 (lognot 4))) (6 (logior r0 8)) (7 (logand r0 (lognot 8)))
            (8 (logior r0 #x0C)) (9 (logand r0 (lognot #x0C))) (10 (logior r0 1)) (11 (logand r0 (lognot 1)))
            (12 (logior r0 2)) (13 (logand r0 (lognot 2))) (t r0))))
  nil)

(defun pxi-power (data)
  "a word of service 8. 63h-66h are the utility, a register's write and read, and 66h; 61h is the utility of
   the later SDKs (melonDS's melonHLE has it in a branch it does not take, its reply E1h for E3h) *(unverified)*"
  (declare (type u32 data))
  (when (pxi-gather 32 data)
    (let ((cmd (wrap 32 (- (ash (pw 32 0) -8) #x60)))
          (tail (ash (logand (+ (pw 32 1) #x70) #xFF) 8)))
      (declare (type u32 cmd tail))
      (case cmd
        (1 (power-utility (logand (pw 32 1) #xFF))
           (pxi-reply +pxi-power+ #x0300E100 0))
        (3 (power-utility (logand (pw 32 1) #xFF))
           (pxi-reply +pxi-power+ #x0300E300 0))
        (4 (setf (aref *power-reg* (logand (pw 32 0) 7)) (logand (pw 32 1) #xFF))
           (pxi-reply +pxi-power+ (logior #x03008000 tail) 0))
        (5 (pxi-reply +pxi-power+ (logior #x03008000 (aref *power-reg* (logand (pw 32 0) 7)) tail) 0))
        (6 (pxi-reply +pxi-power+ (logior #x03008000 tail) 0))
        (t (when (once 10) (say 0 "arm7: power request " (hex (pw 32 0) 4) " " (hex (pw 32 1) 4) " is not described"))))))
  nil)

(defun pxi-mic (data)
  (declare (type u32 data))
  (when (pxi-gather 48 data)
    (when (once 11) (say 1 "arm7: no microphone: its requests are done, nothing sampled"))
    (pxi-reply +pxi-mic+ (logior #x0300C000 (ash (logand (wrap 32 (- (ash (pw 48 0) -8) #x40)) #x3F) 8)) 0))
  nil)

;;; ---- the save memory --------------------------------------------------------------------------------------

(defun save-room (end)
  (declare (type u32 end))
  ;; a chip that is named has its own size, and so has its file
  (cond ((> end (if (= *save-sure* 1) *save-chip* +save-max+)) nil)
        (t (setq *save-size* (max end *save-size* (if (= *save-sure* 1) *save-chip* 0))) t)))

(defun pxi-save (data)
  "a first word names the request; request 0 gives the block the others take their arguments from (source,
   destination and length at 0Ch, 10h, 14h, the result in its first word)"
  (declare (type u32 data))
  (when (= *save-words* 0) (setq *save-command* data))
  (if (= *save-command* 0)
      (if (= *save-words* 0)
          (setq *save-words* 1)
          (progn (setq *save-buffer* data *save-words* 0) (pxi-reply +pxi-save+ 1 1)))
      (let* ((block *save-buffer*) (ok (in-main block))
             (a (if ok (m32 (+ block #x0C)) 0)) (b (if ok (m32 (+ block #x10)) 0)) (len (if ok (m32 (+ block #x14)) 0))
             (result 0))
        (declare (type u32 block a b len result))
        (setq *save-words* 0 *save-block* block)
        (when (and (= *save-sure* 0) (or (/= *opt-save-size* 0) (/= (save-named) 0))) (save-chip-pick))
        (say 2 "arm7 save: request " (udec *save-command*) " " (hex a 8) " " (hex b 8) " " (hex len 8) " at frame "
             (udec *frames*))
        (case *save-command*
          (6 (when (and (<= len +save-max+) (<= a (- +save-max+ len)))
               (dotimes (i len) (dma-write 8 (wrap 32 (+ b i)) (mem-read 8 (+ +save-store+ a i))))))
          ((7 8) (if (and (<= len +save-max+) (<= b (- +save-max+ len)) (save-room (+ b len)))
                     (progn (dotimes (i len) (mem-write 8 (+ +save-store+ b i) (m8 (wrap 32 (+ a i)))))
                            (when (= *save-hold* 0) (setq *save-dirty* 1)))
                     (setq result 4)))
          (9 (when (and (<= len +save-max+) (<= b (- +save-max+ len)))
               (dotimes (i len)
                 (unless (= (mem-read 8 (+ +save-store+ b i)) (m8 (wrap 32 (+ a i)))) (setq result 1)))))
          ;; what kind of memory it is, its erases: done
          (t nil))
        (when ok (dma-write 32 block result))
        (pxi-reply +pxi-save+ 1 1)))
  nil)
