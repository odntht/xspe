;;;; ios_net.lisp - Wii IOS offline network and config devices (/dev/net/ncd/manage, /dev/net/kd/request, /dev/net/ip/top, /dev/net/ssl, /dev/net/wd/command).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after ios_fs.lisp and before hollywood.lisp (package :sys.gc).
;;;; Provides deterministic offline stubs so Wii titles pass network/NWC24
;;;; initialization cleanly without crashing or logging unknown-device errors:
;;;;   - /dev/net/ncd/manage: lock/unlock wireless driver, read config,
;;;;     link status (0 = offline), synthetic Nintendo MAC (00:17:AB:00:00:02)
;;;;   - /dev/net/kd/request: NWC24 socket/scheduler ioctls returning 0
;;;;   - /dev/net/ip/top: SO_STARTUP, SO_CLEANUP, SO_GETHOSTID (0),
;;;;     SO_GETINTERFACEOPT (zeroed), 16-slot offline socket table
;;;;     (SOCKET/BIND/CLOSE/FCNTL/LISTEN/POLL/SHUTDOWN/GET-SET-SOCKOPT/
;;;;     GET-SET-RESOLVER; CONNECT returns SO_ENETDOWN (-51))
;;;;   - /dev/net/ssl: 8-slot context table, cert/CA setup returning 0,
;;;;     connect/handshake/read/write returning SSL_ERR_FAILED (-1) offline
;;;;   - /dev/net/wd/command: offline wireless driver queries (mode, link/radio
;;;;     level 0, empty scan, synthetic info with NCD MAC/US/channels)
;;;;
;;;; Live Wii game behavior: UNVERIFIED (covered by unit tests wii_net_crypto, wii_ssl, wii_wd, wii_so).

(in-package :sys.gc)

(defconstant +so-enetdown+ #xFFFFFFCD)  ; -51 (SO_ENETDOWN)
(defconstant +so-enotconn+ #xFFFFFFC8)  ; -56 (SO_ENOTCONN)
(defconstant +so-ebadf+ #xFFFFFFF8)     ; -8 (SO_EBADF)
(defconstant +so-emfile+ #xFFFFFFEB)    ; -21 (SO_EMFILE)
(defconstant +so-einval+ #xFFFFFFE4)    ; -28 (SO_EINVAL)
(defconstant +so-max-fd+ 16)
(defconstant +so-f-getfl+ 3)
(defconstant +so-f-setfl+ 4)
(defconstant +ssl-max-ctx+ 8)
(defconstant +ssl-err-failed+ #xFFFFFFFF)      ; -1 (SSL_ERR_FAILED)
(defconstant +ssl-err-id+ #xFFFFFFFB)          ; -5 (SSL_ERR_ID)
(defconstant +ssl-err-no-free-ctx+ #xFFFFFFFA) ; -6 (SSL_ERR_NO_FREE_CTX)

(declaim (type u32 *ios-net-said* *ios-ncd-lock-id* *wd-mode* *wd-channel*
               *so-dns1* *so-dns2*
               *kd-rtc-counter* *kd-utc-off-hi* *kd-utc-off-lo* *kd-time-enabled*))
(declaim (type (simple-array u8 (16)) *so-used*))
(declaim (type (simple-array u32 (16)) *so-domain* *so-type* *so-proto* *so-flags*))
(declaim (type (simple-array u16 (16)) *so-port*))
(declaim (type (simple-array u8 (256)) *ncd-cfg*))
(declaim (type (simple-array u8 (8)) *ssl-ctx-used*))
(declaim (type (simple-array u32 (8)) *ssl-ctx-opt*))

(defparameter *ios-net-said* 0)
(defparameter *ios-ncd-lock-id* 0)
(defparameter *wd-mode* 1)
(defparameter *wd-channel* 1)
(defparameter *so-dns1* 0)
(defparameter *so-dns2* 0)
(defparameter *so-used* (make-array 16 :element-type 'u8 :initial-element 0))
(defparameter *so-domain* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *so-type* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *so-proto* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *so-flags* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *so-port* (make-array 16 :element-type 'u16 :initial-element 0))
(defparameter *kd-rtc-counter* #x20000000)
(defparameter *kd-utc-off-hi* 0)
(defparameter *kd-utc-off-lo* 0)
(defparameter *kd-time-enabled* 1)
(defparameter *ncd-cfg* (make-array 256 :element-type 'u8 :initial-element 0))
(defparameter *ssl-ctx-used* (make-array 8 :element-type 'u8 :initial-element 0))
(defparameter *ssl-ctx-opt* (make-array 8 :element-type 'u32 :initial-element 0))

(defun ios-net-reset ()
  "reset Wii IOS network/config device state"
  (setq *ios-net-said* 0 *ios-ncd-lock-id* 0 *wd-mode* 1 *wd-channel* 1
        *so-dns1* 0 *so-dns2* 0
        *kd-rtc-counter* #x20000000 *kd-utc-off-hi* 0 *kd-utc-off-lo* 0
        *kd-time-enabled* 1)
  (dotimes (i +so-max-fd+)
    (setf (aref *so-used* i) 0
          (aref *so-domain* i) 0
          (aref *so-type* i) 0
          (aref *so-proto* i) 0
          (aref *so-flags* i) 0
          (aref *so-port* i) 0))
  (dotimes (i 256)
    (setf (aref *ncd-cfg* i) 0))
  (dotimes (i +ssl-max-ctx+)
    (setf (aref *ssl-ctx-used* i) 0
          (aref *ssl-ctx-opt* i) 0))
  nil)

;;; ---- /dev/net/ncd/manage ---------------------------------------------------------------------

(defun ncd-write-mac (pa)
  "write synthetic 6-byte Nintendo wireless MAC (00:17:AB:00:00:02) to guest PA"
  (declare (type u32 pa))
  (gc-write8 pa #x00)
  (gc-write8 (+ pa 1) #x17)
  (gc-write8 (+ pa 2) #xAB)
  (gc-write8 (+ pa 3) #x00)
  (gc-write8 (+ pa 4) #x00)
  (gc-write8 (+ pa 5) #x02)
  nil)

(defun ios-ncd-ioctlv (ioctl in-cnt out-cnt vec-pa)
  "IOS_IOCTLV handler for /dev/net/ncd/manage"
  (declare (type u32 ioctl in-cnt out-cnt vec-pa))
  (if (or (> in-cnt 32)
          (> out-cnt 32)
          (and (= vec-pa 0) (or (> in-cnt 0) (> out-cnt 0))))
      +ipc-einval+
      (let ((out0-pa (if (> out-cnt 0) (ipc-vec-ptr vec-pa in-cnt) 0))
            (out0-len (if (> out-cnt 0) (ipc-vec-len vec-pa in-cnt) 0)))
        (declare (type u32 out0-pa out0-len))
        (case ioctl
          (#x01                         ; NCD_LOCK_WIRELESS_DRIVER
           (if (and (> out-cnt 0) (or (= out0-pa 0) (< out0-len 4)))
               +ipc-einval+
               (progn
                 (setq *ios-ncd-lock-id* 1)
                 (when (> out-cnt 0) (gc-write32 out0-pa 1))
                 +ipc-ok+)))
          (#x02                         ; NCD_UNLOCK_WIRELESS_DRIVER
           (if (and (> out-cnt 0) (or (= out0-pa 0) (< out0-len 4)))
               +ipc-einval+
               (progn
                 (setq *ios-ncd-lock-id* 0)
                 (when (> out-cnt 0) (gc-write32 out0-pa 0))
                 +ipc-ok+)))
          (#x03                         ; NCD_READ_CONFIG
           (cond ((= out-cnt 0)
                  +ipc-einval+)
                 ((> out-cnt 1)
                  (let ((out1-pa (ipc-vec-ptr vec-pa (+ in-cnt 1)))
                        (out1-len (ipc-vec-len vec-pa (+ in-cnt 1))))
                    (declare (type u32 out1-pa out1-len))
                    (if (or (= out0-pa 0) (< out0-len 4) (= out1-pa 0) (= out1-len 0))
                        +ipc-einval+
                        (progn
                          (gc-write32 out0-pa 0)
                          ;; Our own 64 KiB zeroing guard (not hardware/IOS).
                          (let ((zlen (min out1-len #x10000)))
                            (declare (type u32 zlen))
                            (dotimes (i zlen)
                              (gc-write8 (+ out1-pa i) 0)))
                          (let ((n (if (< out1-len 256) out1-len 256)))
                            (declare (type u32 n))
                            (dotimes (i n)
                              (gc-write8 (+ out1-pa i) (aref *ncd-cfg* i))))
                          +ipc-ok+))))
                 ((or (= out0-pa 0) (= out0-len 0))
                  +ipc-einval+)
                 (t
                  ;; Our own 64 KiB zeroing guard (not hardware/IOS).
                  (let ((zlen (min out0-len #x10000)))
                    (declare (type u32 zlen))
                    (dotimes (i zlen)
                      (gc-write8 (+ out0-pa i) 0)))
                  (let ((n (if (< out0-len 256) out0-len 256)))
                    (declare (type u32 n))
                    (dotimes (i n)
                      (gc-write8 (+ out0-pa i) (aref *ncd-cfg* i))))
                  +ipc-ok+)))
          (#x04                         ; NCD_WRITE_CONFIG
           (if (or (= in-cnt 0)
                   (and (> out-cnt 0) (or (= out0-pa 0) (< out0-len 4))))
               +ipc-einval+
               (let ((in0-pa (ipc-vec-ptr vec-pa 0))
                     (in0-len (ipc-vec-len vec-pa 0)))
                 (declare (type u32 in0-pa in0-len))
                 (if (or (= in0-pa 0) (= in0-len 0))
                     +ipc-einval+
                     (let ((n (if (< in0-len 256) in0-len 256)))
                       (declare (type u32 n))
                       (dotimes (i n)
                         (setf (aref *ncd-cfg* i) (gc-read8 (+ in0-pa i))))
                       (when (> out-cnt 0) (gc-write32 out0-pa 0))
                       +ipc-ok+)))))
          (#x05                         ; NCD_GET_LINK_STATUS (0 = offline)
           (if (and (> out-cnt 0) (or (= out0-pa 0) (< out0-len 4)))
               +ipc-einval+
               (progn
                 (when (> out-cnt 0) (gc-write32 out0-pa 0))
                 +ipc-ok+)))
          (#x06                         ; NCD_GET_WIRELESS_MAC_ADDRESS
           (cond ((= out-cnt 0)
                  +ipc-einval+)
                 ((> out-cnt 1)
                  (let ((out1-pa (ipc-vec-ptr vec-pa (+ in-cnt 1)))
                        (out1-len (ipc-vec-len vec-pa (+ in-cnt 1))))
                    (declare (type u32 out1-pa out1-len))
                    (if (or (= out0-pa 0) (< out0-len 4) (= out1-pa 0) (< out1-len 6))
                        +ipc-einval+
                        (progn
                          (gc-write32 out0-pa 0)
                          (ncd-write-mac out1-pa)
                          +ipc-ok+))))
                 ((or (= out0-pa 0) (< out0-len 6))
                  +ipc-einval+)
                 (t
                  (ncd-write-mac out0-pa)
                  +ipc-ok+)))
          ((#x07 #x08)                  ; NCD_GET_WIRELESS_CONFIG / NCD_GET_LINK_STATUS_EX
           (if (or (= out-cnt 0) (= out0-pa 0) (= out0-len 0))
               +ipc-einval+
               ;; Our own 64 KiB zeroing guard (not hardware/IOS).
               (let ((zlen (min out0-len #x10000)))
                 (declare (type u32 zlen))
                 (dotimes (i zlen)
                   (gc-write8 (+ out0-pa i) 0))
                 +ipc-ok+)))
          (t
           (when (= (logand *ios-net-said* 1) 0)
             (setq *ios-net-said* (logior *ios-net-said* 1))
             (say 1 "wii: /dev/net/ncd/manage IOS_IOCTLV " (hex ioctl 4) " is not implemented"))
           +ipc-einval+)))))

;;; ---- /dev/net/kd/request ---------------------------------------------------------------------

(defun ios-kd-ioctl (ioctl in-pa in-len out-pa out-len)
  "IOS_IOCTL handler for /dev/net/kd/request (WiiConnect24)"
  (declare (type u32 ioctl in-pa in-len out-pa out-len))
  (cond ((and (> in-len 0) (= in-pa 0))
         +ios-einval+)
        ((and (> out-len 0) (or (= out-pa 0) (< out-len 4)))
         +ipc-einval+)
        (t
         (case ioctl
           ;; suspend (01h, 02h) and resume (03h) the mail scheduler, start (06h) and clean up (07h) the sockets, lock
           ;; (08h) and unlock (09h) them, script mode (22h), shutdown (28h): there is no mail and no scheduler here, each
           ;; is done at once ([DOLPHIN] IOS/Network/KD/NetKDRequest.cpp)
           ((#x01 #x02 #x03 #x06 #x07 #x08 #x09 #x0F #x10 #x14 #x17 #x1C #x22 #x28)
            (when (and (/= out-pa 0) (>= out-len 4))
              (gc-write32 out-pa 0)
              (when (and (= ioctl #x06) (>= out-len 8)) (gc-write32 (+ out-pa 4) 0))) ; the sockets' own error
            +ipc-ok+)
           (t
            (when (= (logand *ios-net-said* 2) 0)
              (setq *ios-net-said* (logior *ios-net-said* 2))
              (say 1 "wii: /dev/net/kd/request IOS_IOCTL " (hex ioctl 4) " is not implemented"))
            +ipc-einval+)))))

;;; ---- /dev/net/kd/time ------------------------------------------------------------------------

(defun ios-kd-time-ioctl (ioctl in-pa in-len out-pa out-len)
  "IOS_IOCTL handler for /dev/net/kd/time (NWC24 RTC/UTC time; live behavior UNVERIFIED)"
  (declare (type u32 ioctl in-pa in-len out-pa out-len))
  (case ioctl
    (#x14                               ; KD_GET_UTC_OFFSET
     (if (or (= out-pa 0) (< out-len 12))
         +ipc-einval+
         (progn
           (gc-write32 out-pa 0)
           (gc-write32 (+ out-pa 4) *kd-utc-off-hi*)
           (gc-write32 (+ out-pa 8) *kd-utc-off-lo*)
           +ipc-ok+)))
    (#x15                               ; KD_GET_UTC_TIME
     (if (or (= out-pa 0) (< out-len 12))
         +ipc-einval+
         (progn
           (gc-write32 out-pa 0)
           (gc-write32 (+ out-pa 4) 0)
           (gc-write32 (+ out-pa 8) *kd-rtc-counter*)
           +ipc-ok+)))
    (#x17                               ; KD_SET_RTC_COUNTER
     (if (or (= in-pa 0) (< in-len 4)
             (and (> out-len 0) (or (= out-pa 0) (< out-len 4))))
         +ipc-einval+
         (progn
           (setq *kd-rtc-counter* (gc-read32 in-pa))
           (when (and (/= out-pa 0) (>= out-len 4))
             (gc-write32 out-pa 0))
           +ipc-ok+)))
    (#x18                               ; KD_SET_UTC_OFFSET
     (if (or (= in-pa 0) (< in-len 8)
             (and (> out-len 0) (or (= out-pa 0) (< out-len 4))))
         +ipc-einval+
         (progn
           (setq *kd-utc-off-hi* (gc-read32 in-pa)
                 *kd-utc-off-lo* (gc-read32 (+ in-pa 4)))
           (when (and (/= out-pa 0) (>= out-len 4))
             (gc-write32 out-pa 0))
           +ipc-ok+)))
    (#x19                               ; KD_GET_TIME_ENABLED
     (if (or (= out-pa 0) (< out-len 8))
         +ipc-einval+
         (progn
           (gc-write32 out-pa 0)
           (gc-write32 (+ out-pa 4) *kd-time-enabled*)
           +ipc-ok+)))
    (t
     (if (and (> out-len 0) (or (= out-pa 0) (< out-len 4)))
         +ipc-einval+
         (progn
           (when (and (/= out-pa 0) (>= out-len 4))
             (gc-write32 out-pa 0))
           +ipc-ok+)))))

;;; ---- /dev/net/ip/top -------------------------------------------------------------------------

(defun so-alloc-fd ()
  "return first free /dev/net/ip/top socket slot 0..15, or SO_EMFILE (-21) if full"
  (let ((found +so-emfile+))
    (declare (type u32 found))
    (dotimes (i +so-max-fd+ found)
      (when (and (= found +so-emfile+) (= (aref *so-used* i) 0))
        (setq found i)))))

(defun so-valid-fd-p (fd)
  "true when FD refers to an open /dev/net/ip/top socket slot (0..15)"
  (declare (type u32 fd))
  (and (< fd +so-max-fd+)
       (/= (aref *so-used* fd) 0)))

(defun so-dispatch (ioctl in-pa in-len out-pa out-len)
  "shared offline handler for /dev/net/ip/top IOCTL/IOCTLV (live games UNVERIFIED)"
  (declare (type u32 ioctl in-pa in-len out-pa out-len))
  (case ioctl
    (#x0F +ipc-ok+)                     ; SO_STARTUP
    (#x10 +ipc-ok+)                     ; SO_CLEANUP
    (#x14                               ; SO_GETHOSTID (offline, no IP)
     (when (and (/= out-pa 0) (>= out-len 4))
       (gc-write32 out-pa 0))
     0)
    (#x15 0)                            ; SO_GETLASTERROR (offline, none latched)
    (#x1F                               ; SO_GETINTERFACEOPT
     (when (and (/= out-pa 0) (> out-len 0))
       (let ((n (min out-len #x10000)))
         (declare (type u32 n))
         (dotimes (i n)
           (gc-write8 (+ out-pa i) 0))))
     +ipc-ok+)
    (#x0E                               ; SO_SOCKET (offline table; UNVERIFIED live)
     (if (or (= in-pa 0) (< in-len 12))
         +so-einval+
         (let ((fd (so-alloc-fd))
               (domain (gc-read32 in-pa))
               (stype (gc-read32 (+ in-pa 4)))
               (proto (gc-read32 (+ in-pa 8))))
           (declare (type u32 fd domain stype proto))
           (if (= fd +so-emfile+)
               +so-emfile+
               (progn
                 (setf (aref *so-used* fd) 1
                       (aref *so-domain* fd) domain
                       (aref *so-type* fd) stype
                       (aref *so-proto* fd) proto
                       (aref *so-flags* fd) 0
                       (aref *so-port* fd) 0)
                 fd)))))
    (#x03                               ; SO_CLOSE
     (let ((fd (if (and (/= in-pa 0) (>= in-len 4)) (gc-read32 in-pa) +so-ebadf+)))
       (declare (type u32 fd))
       (cond ((so-valid-fd-p fd)
              (setf (aref *so-used* fd) 0
                    (aref *so-domain* fd) 0
                    (aref *so-type* fd) 0
                    (aref *so-proto* fd) 0
                    (aref *so-flags* fd) 0
                    (aref *so-port* fd) 0)
              0)
             (t +so-ebadf+))))
    (#x02                               ; SO_BIND
     (let ((fd (if (and (/= in-pa 0) (>= in-len 4)) (gc-read32 in-pa) +so-ebadf+)))
       (declare (type u32 fd))
       (cond ((so-valid-fd-p fd)
              (when (>= in-len 12)
                (setf (aref *so-port* fd)
                      (logior (ash (gc-read8 (+ in-pa 10)) 8)
                              (gc-read8 (+ in-pa 11)))))
              0)
             (t +so-ebadf+))))
    (#x04 +so-enetdown+)                ; SO_CONNECT (offline)
    (#x05                               ; SO_FCNTL
     (let ((fd (if (and (/= in-pa 0) (>= in-len 12)) (gc-read32 in-pa) +so-ebadf+))
           (cmd (if (and (/= in-pa 0) (>= in-len 12)) (gc-read32 (+ in-pa 4)) 0))
           (arg (if (and (/= in-pa 0) (>= in-len 12)) (gc-read32 (+ in-pa 8)) 0)))
       (declare (type u32 fd cmd arg))
       (cond ((so-valid-fd-p fd)
              (cond ((= cmd +so-f-getfl+)
                     (aref *so-flags* fd))
                    ((= cmd +so-f-setfl+)
                     (setf (aref *so-flags* fd) arg)
                     0)
                    (t 0)))
             (t +so-ebadf+))))
    (#x0A                               ; SO_LISTEN
     (let ((fd (if (and (/= in-pa 0) (>= in-len 4)) (gc-read32 in-pa) +so-ebadf+)))
       (declare (type u32 fd))
       (if (so-valid-fd-p fd) 0 +so-ebadf+)))
    (#x0B 0)                            ; SO_POLL (no descriptors ready offline)
    (#x0D                               ; SO_SHUTDOWN
     (let ((fd (if (and (/= in-pa 0) (>= in-len 4)) (gc-read32 in-pa) +so-ebadf+)))
       (declare (type u32 fd))
       (if (so-valid-fd-p fd) 0 +so-ebadf+)))
    (#x06                               ; SO_GETPEERNAME (offline, not connected)
     (let ((fd (if (and (/= in-pa 0) (>= in-len 4)) (gc-read32 in-pa) +so-ebadf+)))
       (declare (type u32 fd))
       (if (so-valid-fd-p fd) +so-enotconn+ +so-ebadf+)))
    (#x07                               ; SO_GETSOCKNAME
     (let ((fd (if (and (/= in-pa 0) (>= in-len 4)) (gc-read32 in-pa) +so-ebadf+)))
       (declare (type u32 fd))
       (cond ((so-valid-fd-p fd)
              (when (and (/= out-pa 0) (> out-len 0))
                (let ((n (min out-len #x10000)))
                  (declare (type u32 n))
                  (dotimes (i n)
                    (gc-write8 (+ out-pa i) 0)))
                (when (>= out-len 4)
                  (let ((port (aref *so-port* fd)))
                    (declare (type u16 port))
                    (gc-write8 (+ out-pa 2) (ash port -8))
                    (gc-write8 (+ out-pa 3) (logand port #xFF)))))
              0)
             (t +so-ebadf+))))
    ((#x08 #x09)                        ; SO_GETSOCKOPT, SO_SETSOCKOPT
     (let ((fd (if (and (/= in-pa 0) (>= in-len 4)) (gc-read32 in-pa) +so-ebadf+)))
       (declare (type u32 fd))
       (cond ((so-valid-fd-p fd)
              (when (and (/= out-pa 0) (> out-len 0))
                (let ((n (min out-len #x10000)))
                  (declare (type u32 n))
                  (dotimes (i n)
                    (gc-write8 (+ out-pa i) 0))))
              0)
             (t +so-ebadf+))))
    (#x11                               ; SO_GETRESOLVER
     (when (and (/= out-pa 0) (>= out-len 8))
       (gc-write32 out-pa *so-dns1*)
       (gc-write32 (+ out-pa 4) *so-dns2*))
     0)
    (#x12                               ; SO_SETRESOLVER
     (when (and (/= in-pa 0) (>= in-len 8))
       (setq *so-dns1* (gc-read32 in-pa)
             *so-dns2* (gc-read32 (+ in-pa 4))))
     0)
    (t +so-enetdown+)))

(defun ios-so-ioctl (ioctl in-pa in-len out-pa out-len)
  "IOS_IOCTL handler for /dev/net/ip/top (offline socket stack)"
  (declare (type u32 ioctl in-pa in-len out-pa out-len))
  (so-dispatch ioctl in-pa in-len out-pa out-len))

(defun ios-so-ioctlv (ioctl in-cnt out-cnt vec-pa)
  "IOS_IOCTLV handler for /dev/net/ip/top (offline socket stack)"
  (declare (type u32 ioctl in-cnt out-cnt vec-pa))
  (if (or (> in-cnt 32)
          (> out-cnt 32)
          (and (= vec-pa 0) (or (> in-cnt 0) (> out-cnt 0))))
      +ipc-einval+
      (let ((in0-pa (if (> in-cnt 0) (ipc-vec-ptr vec-pa 0) 0))
            (in0-len (if (> in-cnt 0) (ipc-vec-len vec-pa 0) 0))
            (out0-pa (if (> out-cnt 0) (ipc-vec-ptr vec-pa in-cnt) 0))
            (out0-len (if (> out-cnt 0) (ipc-vec-len vec-pa in-cnt) 0)))
        (declare (type u32 in0-pa in0-len out0-pa out0-len))
        (so-dispatch ioctl in0-pa in0-len out0-pa out0-len))))

;;; ---- /dev/net/ssl ----------------------------------------------------------------------------

(defun ssl-ctx-valid-p (ctx)
  "true when CTX is an allocated /dev/net/ssl context ID (1..8)"
  (declare (type u32 ctx))
  (and (>= ctx 1)
       (<= ctx +ssl-max-ctx+)
       (/= (aref *ssl-ctx-used* (- ctx 1)) 0)))

(defun ssl-write-ret (out0-pa out0-len val)
  "write 32-bit SSL return code VAL into out0 when present and >= 4 bytes"
  (declare (type u32 out0-pa out0-len val))
  (when (and (/= out0-pa 0) (>= out0-len 4))
    (gc-write32 out0-pa val))
  +ipc-ok+)

(defun ssl-read-in0-u32 (in0-pa in0-len)
  "read 32-bit word from in0 when present and >= 4 bytes, else 0"
  (declare (type u32 in0-pa in0-len))
  (if (and (/= in0-pa 0) (>= in0-len 4))
      (gc-read32 in0-pa)
      0))

(defun ios-ssl-ioctlv (ioctl in-cnt out-cnt vec-pa)
  "IOS_IOCTLV handler for /dev/net/ssl (minimal offline HLE; live games UNVERIFIED)"
  (declare (type u32 ioctl in-cnt out-cnt vec-pa))
  ;; Dolphin/IOS /dev/net/ssl convention: in_vectors[0] holds the 32-bit return code,
  ;; io_vectors[0] (at index in-cnt) holds the 32-bit option word or context ID.
  (if (or (> in-cnt 32)
          (> out-cnt 32)
          (and (= vec-pa 0) (or (> in-cnt 0) (> out-cnt 0))))
      +ipc-einval+
      (let ((res-pa (if (> in-cnt 0) (ipc-vec-ptr vec-pa 0) 0))
            (res-len (if (> in-cnt 0) (ipc-vec-len vec-pa 0) 0))
            (arg-pa (if (> out-cnt 0) (ipc-vec-ptr vec-pa in-cnt) 0))
            (arg-len (if (> out-cnt 0) (ipc-vec-len vec-pa in-cnt) 0)))
        (declare (type u32 res-pa res-len arg-pa arg-len))
        (if (and (> in-cnt 0) (or (= res-pa 0) (< res-len 4)))
            +ipc-einval+
            (case ioctl
              (#x01                         ; IOCTLV_SSL_NEW
               (let ((opt (ssl-read-in0-u32 arg-pa arg-len))
                     (found 0))
                 (declare (type u32 opt found))
                 (dotimes (i +ssl-max-ctx+)
                   (when (and (= found 0) (= (aref *ssl-ctx-used* i) 0))
                     (setf (aref *ssl-ctx-used* i) 1
                           (aref *ssl-ctx-opt* i) opt)
                     (setq found (+ i 1))))
                 (ssl-write-ret res-pa res-len
                                (if (/= found 0) found +ssl-err-no-free-ctx+))))
              ((#x02 #x03 #x04 #x05)        ; CONNECT, DOHANDSHAKE, READ, WRITE (offline)
               (let ((ctx (ssl-read-in0-u32 arg-pa arg-len)))
                 (declare (type u32 ctx))
                 (ssl-write-ret res-pa res-len
                                (if (ssl-ctx-valid-p ctx) +ssl-err-failed+ +ssl-err-id+))))
              (#x06                         ; IOCTLV_SSL_SHUTDOWN
               (let ((ctx (ssl-read-in0-u32 arg-pa arg-len)))
                 (declare (type u32 ctx))
                 (cond ((ssl-ctx-valid-p ctx)
                        (setf (aref *ssl-ctx-used* (- ctx 1)) 0
                              (aref *ssl-ctx-opt* (- ctx 1)) 0)
                        (ssl-write-ret res-pa res-len 0))
                       (t
                        (ssl-write-ret res-pa res-len +ssl-err-id+)))))
              ((#x07 #x08 #x09 #x0A #x0B #x0C #x0D #x0E)
               ;; SETCLIENTCERT, SETCLIENTCERTDEFAULT, REMOVECLIENTCERT, SETROOTCA,
               ;; SETROOTCADEFAULT, DOHANDSHAKEEX, SETBUILTINROOTCA, SETBUILTINCLIENTCERT
               (let ((ctx (ssl-read-in0-u32 arg-pa arg-len)))
                 (declare (type u32 ctx))
                 (ssl-write-ret res-pa res-len
                                (if (ssl-ctx-valid-p ctx) 0 +ssl-err-id+))))
              (t
               (when (= (logand *ios-net-said* 4) 0)
                 (setq *ios-net-said* (logior *ios-net-said* 4))
                 (say 1 "wii: /dev/net/ssl IOS_IOCTLV " (hex ioctl 4) " is not implemented"))
               +ipc-einval+))))))

;;; ---- /dev/net/wd/command ---------------------------------------------------------------------

(defun wd-zero-buf (pa len)
  "zero up to 64 KiB of LEN bytes at guest physical address PA when non-zero (our own guard, not hardware/IOS)"
  (declare (type u32 pa len))
  (when (and (/= pa 0) (> len 0))
    ;; Our own 64 KiB zeroing guard (not hardware/IOS).
    (let ((n (min len #x10000)))
      (declare (type u32 n))
      (dotimes (i n)
        (gc-write8 (+ pa i) 0))))
  nil)

(defun wd-dispatch (ioctl in-pa in-len out-pa out-len)
  "shared offline handler for /dev/net/wd/command IOCTL/IOCTLV (live games UNVERIFIED)"
  (declare (type u32 ioctl in-pa in-len out-pa out-len))
  (case ioctl
    (#x1001                             ; WD_GetMode
     (when (and (/= out-pa 0) (>= out-len 4))
       (gc-write32 out-pa *wd-mode*))
     +ipc-ok+)
    (#x1002                             ; WD_GetLinkLevel (0 = offline)
     (when (and (/= out-pa 0) (>= out-len 4))
       (gc-write32 out-pa 0))
     +ipc-ok+)
    (#x1003                             ; WD_Scan (no APs found offline)
     (wd-zero-buf out-pa out-len)
     +ipc-ok+)
    (#x1005                             ; WD_SetConfig
     (when (and (/= in-pa 0) (>= in-len 4))
       (let ((cfg (gc-read32 in-pa)))
         (declare (type u32 cfg))
         (setq *wd-mode* cfg)
         (let ((ch (logand cfg #xFFFF)))
           (declare (type u32 ch))
           (when (and (>= ch 1) (<= ch 14))
             (setq *wd-channel* ch)))))
     +ipc-ok+)
    (#x100B                             ; WD_GetRadioLevel (0 = offline)
     (when (and (/= out-pa 0) (>= out-len 4))
       (gc-write32 out-pa 0))
     +ipc-ok+)
    (#x1006                             ; WD_SetRadioLevel (offline no-op)
     +ipc-ok+)
    (#x100C                             ; WD_GetAssociationStatus (0 = offline)
     (when (and (/= out-pa 0) (>= out-len 4))
       (gc-write32 out-pa 0))
     +ipc-ok+)
    (#x100F                             ; WD_GetChannel
     (when (and (/= out-pa 0) (>= out-len 4))
       (gc-write32 out-pa *wd-channel*))
     +ipc-ok+)
    (#x100E                             ; WD_GetInfo
     (when (and (/= out-pa 0) (> out-len 0))
       (wd-zero-buf out-pa (min out-len #x90))
       (when (>= out-len 6)
         (ncd-write-mac out-pa))
       (when (>= out-len 8)
         (gc-write8 (+ out-pa 6) #x55)  ; 'U'
         (gc-write8 (+ out-pa 7) #x53)) ; 'S'
       (when (>= out-len 10)
         (gc-write8 (+ out-pa 8) #x07)  ; enabled channels #x07FF BE
         (gc-write8 (+ out-pa 9) #xFF)))
     +ipc-ok+)
    (t
     (when (= (logand *ios-net-said* 8) 0)
       (setq *ios-net-said* (logior *ios-net-said* 8))
       (say 1 "wii: /dev/net/wd/command command " (hex ioctl 4) " stubbed offline"))
     +ipc-ok+)))

(defun ios-wd-ioctl (ioctl in-pa in-len out-pa out-len)
  "IOS_IOCTL handler for /dev/net/wd/command"
  (declare (type u32 ioctl in-pa in-len out-pa out-len))
  (wd-dispatch ioctl in-pa in-len out-pa out-len))

(defun ios-wd-ioctlv (ioctl in-cnt out-cnt vec-pa)
  "IOS_IOCTLV handler for /dev/net/wd/command"
  (declare (type u32 ioctl in-cnt out-cnt vec-pa))
  (if (or (> in-cnt 32)
          (> out-cnt 32)
          (and (= vec-pa 0) (or (> in-cnt 0) (> out-cnt 0))))
      +ipc-einval+
      (let ((in0-pa (if (> in-cnt 0) (ipc-vec-ptr vec-pa 0) 0))
            (in0-len (if (> in-cnt 0) (ipc-vec-len vec-pa 0) 0))
            (out0-pa (if (> out-cnt 0) (ipc-vec-ptr vec-pa in-cnt) 0))
            (out0-len (if (> out-cnt 0) (ipc-vec-len vec-pa in-cnt) 0)))
        (declare (type u32 in0-pa in0-len out0-pa out0-len))
        (wd-dispatch ioctl in0-pa in0-len out0-pa out0-len))))
