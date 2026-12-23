;;;; kd_time.lisp - Wii Slice 19 IOS test: /dev/net/kd/time and stateful NCD_WRITE_CONFIG / NCD_READ_CONFIG.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Live Wii game behavior: UNVERIFIED.

(in-package :sys.gc)

(defun w32 (pa v) (gc-write32 pa v))
(defun r32 (pa) (gc-read32 pa))
(defun w8 (pa v) (gc-write8 pa v))

(defun write-cstr (pa s)
  (dotimes (i (length s))
    (w8 (+ pa i) (char-code (char s i))))
  (w8 (+ pa (length s)) 0))

(defun ipc-ack ()
  (w32 #x0D000004 #x16)
  (w32 #x0D000030 +hw-irq-ipc+))

(defun ipc-send (req-pa)
  (w32 #x0D000000 req-pa)
  (w32 #x0D000004 #x11))

(defun ipc-sync (req-pa)
  (ipc-send req-pa)
  (let ((res (r32 (+ req-pa 4))))
    (ipc-ack)
    res))

(defun ipc-open (req-pa path-pa path mode)
  (write-cstr path-pa path)
  (w32 req-pa 1)
  (w32 (+ req-pa 4) #xFFFFFFFF)
  (w32 (+ req-pa 8) 0)
  (w32 (+ req-pa 12) path-pa)
  (w32 (+ req-pa 16) mode)
  (ipc-sync req-pa))

(defun ipc-close (req-pa fd)
  (w32 req-pa 2)
  (w32 (+ req-pa 4) #xFFFFFFFF)
  (w32 (+ req-pa 8) fd)
  (ipc-sync req-pa))

(defun ipc-ioctl (req-pa fd ioctl in-pa in-len out-pa out-len)
  (w32 req-pa 6)
  (w32 (+ req-pa 4) #xFFFFFFFF)
  (w32 (+ req-pa 8) fd)
  (w32 (+ req-pa 12) ioctl)
  (w32 (+ req-pa 16) in-pa)
  (w32 (+ req-pa 20) in-len)
  (w32 (+ req-pa 24) out-pa)
  (w32 (+ req-pa 28) out-len)
  (ipc-sync req-pa))

(defun ipc-ioctlv (req-pa fd ioctl in-cnt out-cnt vec-pa)
  (w32 req-pa 7)
  (w32 (+ req-pa 4) #xFFFFFFFF)
  (w32 (+ req-pa 8) fd)
  (w32 (+ req-pa 12) ioctl)
  (w32 (+ req-pa 16) in-cnt)
  (w32 (+ req-pa 20) out-cnt)
  (w32 (+ req-pa 24) vec-pa)
  (ipc-sync req-pa))

(defun set-vec (vec-pa idx ptr len)
  (w32 (+ vec-pa (* idx 8)) ptr)
  (w32 (+ vec-pa (* idx 8) 4) len))

(gc-reset)
(dol-boot)
(w32 #x0D000034 +hw-irq-ipc+)
(w32 #x0D000004 #x10)

;; 1. /dev/net/kd/time
(let ((req #x10001000) (path #x10001100) (in0 #x10002000) (out0 #x10002100))
  (let ((fd (ipc-open req path "/dev/net/kd/time" 0)))
    ;; KD_GET_TIME_ENABLED (#x19)
    (w32 out0 #xDEADBEEF)
    (w32 (+ out0 4) #xDEADBEEF)
    (let ((r (ipc-ioctl req fd #x19 0 0 out0 8)))
      (format t "enabled: ~D err ~D val ~D~%" r (r32 out0) (r32 (+ out0 4))))
    ;; KD_GET_UTC_TIME (#x15) default
    (w32 out0 #xDEADBEEF)
    (w32 (+ out0 4) #xDEADBEEF)
    (w32 (+ out0 8) #xDEADBEEF)
    (let ((r (ipc-ioctl req fd #x15 0 0 out0 12)))
      (format t "time0: ~D err ~D hi ~8,'0X lo ~8,'0X~%"
              r (r32 out0) (r32 (+ out0 4)) (r32 (+ out0 8))))
    ;; KD_SET_RTC_COUNTER (#x17) -> KD_GET_UTC_TIME (#x15)
    (w32 in0 #x2A3B4C5D)
    (w32 out0 #xDEADBEEF)
    (let* ((rs (ipc-ioctl req fd #x17 in0 4 out0 4))
           (s-err (r32 out0))
           (rg (ipc-ioctl req fd #x15 0 0 out0 12)))
      (format t "time1: set ~D/~D get ~D err ~D hi ~8,'0X lo ~8,'0X~%"
              rs s-err rg (r32 out0) (r32 (+ out0 4)) (r32 (+ out0 8))))
    ;; KD_SET_UTC_OFFSET (#x18) -> KD_GET_UTC_OFFSET (#x14)
    (w32 in0 #x00000001)
    (w32 (+ in0 4) #x12345678)
    (w32 out0 #xDEADBEEF)
    (let* ((rs (ipc-ioctl req fd #x18 in0 8 out0 4))
           (s-err (r32 out0))
           (rg (ipc-ioctl req fd #x14 0 0 out0 12)))
      (format t "off: set ~D/~D get ~D err ~D hi ~8,'0X lo ~8,'0X~%"
              rs s-err rg (r32 out0) (r32 (+ out0 4)) (r32 (+ out0 8))))
    ;; Unknown command -> zeroes 4 bytes and returns 0
    (w32 out0 #xDEADBEEF)
    (let ((r (ipc-ioctl req fd #x7F 0 0 out0 4)))
      (format t "unk: ~D ~8,'0X~%" r (r32 out0)))
    (ipc-close req fd)))

;; 2. /dev/net/ncd/manage stateful NCD_WRITE_CONFIG (#x04) -> NCD_READ_CONFIG (#x03)
(let ((req #x10001000) (path #x10001100) (vec #x10001200)
      (in0 #x10003000) (out0 #x10003100))
  (let ((fd (ipc-open req path "/dev/net/ncd/manage" 0)))
    (w32 in0 #xA5010203)
    (w32 (+ in0 4) #x44556677)
    (w32 (+ in0 8) #x8899AABB)
    (w32 (+ in0 12) #xCCDDEEFF)
    (w32 out0 #xDEADBEEF)
    (set-vec vec 0 in0 16)
    (set-vec vec 1 out0 4)
    (let* ((r-wr (ipc-ioctlv req fd #x04 1 1 vec))
           (wr-st (r32 out0)))
      (dotimes (i 20) (w8 (+ out0 i) #xAA))
      (set-vec vec 0 out0 20)
      (let ((r-rd (ipc-ioctlv req fd #x03 0 1 vec)))
        (format t "ncd: wr ~D/~D rd ~D ~8,'0X ~8,'0X ~8,'0X ~8,'0X ~8,'0X~%"
                r-wr wr-st r-rd
                (r32 out0) (r32 (+ out0 4)) (r32 (+ out0 8))
                (r32 (+ out0 12)) (r32 (+ out0 16)))))
    (ipc-close req fd)))

;; 3. /dev/net/kd/request IOCTL_NWC24_SUSPEND_SCHEDULAR (#x01) and REQUEST_SHUTDOWN (#x28)
(let ((req #x10001000) (path #x10001100) (out0 #x10002100))
  (let ((fd (ipc-open req path "/dev/net/kd/request" 0)))
    (w32 out0 #xDEADBEEF)
    (let* ((r-susp (ipc-ioctl req fd #x01 0 0 out0 4))
           (susp-st (r32 out0)))
      (w32 out0 #xDEADBEEF)
      (let* ((r-shut (ipc-ioctl req fd #x28 0 0 out0 4))
             (shut-st (r32 out0)))
        (format t "kd-req: susp ~D/~D shut ~D/~D~%" r-susp susp-st r-shut shut-st)))
    ;; the scheduler's and the sockets' calls a program makes when it starts and when it ends: each done, its state 0;
    ;; the mail server's (0Ah) is not here
    (dolist (c '(#x02 #x03 #x06 #x07 #x08 #x09 #x22 #x0A))
      (w32 #x10001900 #xAAAAAAAA) (w32 #x10001904 #xAAAAAAAA)
      (let ((r (ipc-ioctl req fd c #x10001800 32 #x10001900 32)))
        (format t "kd-req ~2,'0X: ~8,'0X state ~8,'0X ~8,'0X~%" c r (r32 #x10001900) (r32 #x10001904))))
    (ipc-close req fd)))

;; 4. Error counters
(format t "err: unknown ~D unmapped ~D~%" *io-unknown-count* *gc-unmapped*)
