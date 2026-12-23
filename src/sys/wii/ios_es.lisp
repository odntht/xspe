;;;; ios_es.lisp - Wii IOS /dev/es ETicket Services HLE.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after ios_fs.lisp and before hollywood.lisp (package :sys.gc).
;;;; Provides:
;;;;   - Active Title ID, Device ID (#x04000001) and synthetic 520-byte TMD
;;;;   - 16-slot content handle table (ES_OPENCONTENT / READ / SEEK / CLOSE)
;;;;   - ES_GETVIEWCNT, ES_GETVIEWS (216-byte tikview), ES_GETTITLEDIR,
;;;;     ES_GETTITLEID, ES_GETSTOREDTMDSIZE, ES_GETSTOREDTMD,
;;;;     ES_GETSHAREDCONTENTCNT, ES_GETSHAREDCONTENTS
;;;;   - Extended IOCTLV stubs (UNVERIFIED against live commercial titles):
;;;;     ES_LAUNCHTITLE, ES_GETTITLESCNT/ES_GETTITLES,
;;;;     ES_GETTITLECONTENTSCNT/ES_GETTITLECONTENTS,
;;;;     ES_GETOWNEDTITLESCNT/ES_GETOWNEDTITLES, ES_GETCONSUMPTION,
;;;;     ES_GETDEVICE_CERT

(in-package :sys.gc)

(defconstant +es-max-contents+ 16)
(defconstant +es-tmd-size+ 520)
(defconstant +es-tmd-view-size+ 108)
(defconstant +es-tikview-size+ 216)
(defconstant +es-content-size+ 256)
(defconstant +es-cert-size+ 384)

(declaim (type u32 *es-device-id* *es-title-id-hi* *es-title-id-lo*)
         (type (simple-array u8 (520)) *es-tmd*)
         (type (simple-array u8 (256)) *es-content-data*)
         (type (simple-array u8 (16)) *es-cfd-open*)
         (type (simple-array u32 (16)) *es-cfd-pos* *es-cfd-size* *es-cfd-idx* *es-cfd-hi* *es-cfd-lo*))

(defparameter *es-device-id* #x04000001)
(defparameter *es-title-id-hi* #x00010000)
(defparameter *es-title-id-lo* #x00000000)
(defparameter *es-tmd* (make-array 520 :element-type 'u8 :initial-element 0))
(defparameter *es-content-data* (make-array 256 :element-type 'u8 :initial-element 0))
(defparameter *es-cfd-open* (make-array 16 :element-type 'u8 :initial-element 0))
(defparameter *es-cfd-pos* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *es-cfd-size* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *es-cfd-idx* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *es-cfd-hi* (make-array 16 :element-type 'u32 :initial-element 0)) ; its title where the user's folder has it, else 0
(defparameter *es-cfd-lo* (make-array 16 :element-type 'u32 :initial-element 0))

(defun es-tmd-put16 (off v)
  (declare (type u32 off) (type u16 v))
  (setf (aref *es-tmd* off) (logand (ash v -8) #xFF)
        (aref *es-tmd* (+ off 1)) (logand v #xFF))
  nil)

(defun es-tmd-put32 (off v)
  (declare (type u32 off v))
  (setf (aref *es-tmd* off) (logand (ash v -24) #xFF)
        (aref *es-tmd* (+ off 1)) (logand (ash v -16) #xFF)
        (aref *es-tmd* (+ off 2)) (logand (ash v -8) #xFF)
        (aref *es-tmd* (+ off 3)) (logand v #xFF))
  nil)

(defun ios-es-build-tmd ()
  "populate synthetic 520-byte big-endian Wii TMD for the active Title ID"
  (dotimes (i +es-tmd-size+) (setf (aref *es-tmd* i) 0))
  (es-tmd-put32 #x000 #x00010001)       ; RSA-2048 signature type
  (es-tmd-put32 #x184 #x00000001)       ; IOS title ID hi
  (es-tmd-put32 #x188 #x0000003A)       ; IOS58
  (es-tmd-put32 #x18C *es-title-id-hi*) ; Title ID hi
  (es-tmd-put32 #x190 *es-title-id-lo*) ; Title ID lo
  (es-tmd-put32 #x194 #x00000001)       ; Title type
  (es-tmd-put16 #x198 #x3031)           ; Group ID "01"
  (es-tmd-put16 #x1DE 1)                ; num_contents = 1
  (es-tmd-put16 #x1E0 0)                ; boot_index = 0
  ;; Content record 0 at #x1E4 (36 bytes -> ends at 520)
  (es-tmd-put32 #x1E4 0)                ; content ID = 0
  (es-tmd-put16 #x1E8 0)                ; index = 0
  (es-tmd-put16 #x1EA 1)                ; type = normal
  (es-tmd-put32 #x1EC 0)                ; size hi = 0
  (es-tmd-put32 #x1F0 +es-content-size+) ; size lo = 256
  nil)

(defun ios-es-sync-disc-title ()
  "sync active /dev/es Title ID and synthetic TMD from the active Wii disc Title ID when non-zero"
  (when (and (or (/= *wii-title-id-hi* 0) (/= *wii-title-id-lo* 0))
             (or (/= *es-title-id-hi* *wii-title-id-hi*)
                 (/= *es-title-id-lo* *wii-title-id-lo*)))
    (setq *es-title-id-hi* *wii-title-id-hi*
          *es-title-id-lo* *wii-title-id-lo*)
    (ios-es-build-tmd)
    (ios-fs-ensure-title-dirs *es-title-id-hi* *es-title-id-lo*))
  nil)

(defun ios-es-reset ()
  "reset /dev/es state, active Title ID, TMD and content handle table"
  (setq *es-device-id* #x04000001
        *es-title-id-hi* #x00010000
        *es-title-id-lo* #x00000000)
  (ios-es-build-tmd)
  (dotimes (i +es-content-size+)
    (setf (aref *es-content-data* i) (logand (+ #x40 i) #xFF)))
  (dotimes (i +es-max-contents+)
    (setf (aref *es-cfd-open* i) 0
          (aref *es-cfd-pos* i) 0
          (aref *es-cfd-size* i) 0
          (aref *es-cfd-idx* i) 0))
  nil)

(defun es-hex-digit (nib)
  (declare (type u8 nib))
  (if (< nib 10) (+ 48 nib) (+ 87 nib)))

(defun es-write-hex8 (pa v)
  "write 8 lowercase hex ASCII characters for V into guest RAM at PA"
  (declare (type u32 pa v))
  (dotimes (i 8)
    (let ((sh (* (- 7 i) 4)))
      (declare (type u32 sh))
      (gc-write8 (+ pa i) (es-hex-digit (logand (ash v (- 0 sh)) #xF)))))
  nil)

(defmacro es-write-ascii (pa s)
  (let ((a (gensym "PA")))
    `(let ((,a ,pa))
       (declare (type u32 ,a))
       ,@(loop for i from 0 below (length s)
               collect `(gc-write8 (+ ,a ,i) ,(char-code (char s i)))))))

(defun es-seek-content (cfd where whence)
  (declare (type u32 cfd where whence))
  (if (or (>= cfd +es-max-contents+) (= (aref *es-cfd-open* cfd) 0))
      +ipc-einval+
      (let ((pos (aref *es-cfd-pos* cfd))
            (sz (aref *es-cfd-size* cfd))
            (base 0)
            (valid 1))
        (declare (type u32 pos sz base) (type u8 valid))
        (cond ((= whence 0) (setq base 0))
              ((= whence 1) (setq base pos))
              ((= whence 2) (setq base sz))
              (t (setq valid 0)))
        (if (= valid 0)
            +ipc-einval+
            (let ((new-pos (logand (+ base where) #xFFFFFFFF)))
              (declare (type u32 new-pos))
              (cond ((and (>= where #x80000000) (> new-pos base)) +ipc-einval+)
                    ((and (< where #x80000000) (< new-pos base)) +ipc-einval+)
                    ((> new-pos sz) +ipc-einval+)
                    (t (setf (aref *es-cfd-pos* cfd) new-pos) new-pos)))))))

(defun es-open-content (idx)
  (declare (type u32 idx))
  (let ((found #xFFFFFFFF))
    (declare (type u32 found))
    (dotimes (i +es-max-contents+)
      (when (and (= found #xFFFFFFFF) (= (aref *es-cfd-open* i) 0))
        (setf (aref *es-cfd-open* i) 1
              (aref *es-cfd-pos* i) 0
              (aref *es-cfd-size* i) +es-content-size+
              (aref *es-cfd-idx* i) idx
              (aref *es-cfd-hi* i) 0)
        (setq found i)))
    (if (= found #xFFFFFFFF) +ipc-einval+ found)))

(defun ios-es-ioctlv (ioctl in-cnt out-cnt vec-pa)
  "handle IOS_Ioctlv on /dev/es"
  (declare (type u32 ioctl in-cnt out-cnt vec-pa))
  (if (or (> in-cnt 32)
          (> out-cnt 32)
          (and (= vec-pa 0) (or (> in-cnt 0) (> out-cnt 0))))
      +ipc-einval+
      (let* ((out0-pa (if (> out-cnt 0) (ipc-vec-ptr vec-pa in-cnt) 0))
             (out0-len (if (> out-cnt 0) (ipc-vec-len vec-pa in-cnt) 0)))
        (declare (type u32 out0-pa out0-len))
        (cond
          ((= ioctl #x07)               ; ES_GETDEVICEID
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 4))
               (progn (gc-write32 out0-pa *es-device-id*) 0)
               +ipc-einval+))
          ((= ioctl #x08)               ; ES_LAUNCHTITLE (UNVERIFIED)
           (if (and (> in-cnt 0)
                    (/= (ipc-vec-ptr vec-pa 0) 0)
                    (>= (ipc-vec-len vec-pa 0) 8))
               (let ((in0-pa (ipc-vec-ptr vec-pa 0)))
                 (declare (type u32 in0-pa))
                 (dotimes (i +es-max-contents+)
                   (setf (aref *es-cfd-open* i) 0
                         (aref *es-cfd-pos* i) 0
                         (aref *es-cfd-size* i) 0
                         (aref *es-cfd-idx* i) 0))
                 (setq *es-title-id-hi* (gc-read32 in0-pa)
                       *es-title-id-lo* (gc-read32 (+ in0-pa 4)))
                 (ios-es-build-tmd)
                 (ios-fs-ensure-title-dirs *es-title-id-hi* *es-title-id-lo*)
                 0)
               +ipc-einval+))
          ((= ioctl #x09)               ; ES_OPENTITLECONTENT
           (if (< in-cnt 1)
               +ipc-einval+
               (let* ((vidx (if (>= in-cnt 3) 2 0))
                      (cpa (ipc-vec-ptr vec-pa vidx))
                      (clen (ipc-vec-len vec-pa vidx)))
                 (declare (type u32 vidx cpa clen))
                 (if (or (= cpa 0) (< clen 4))
                     +ipc-einval+
                     (es-open-content (gc-read32 cpa))))))
          ((= ioctl #x0A)               ; ES_READCONTENT
           (if (or (< in-cnt 1) (< out-cnt 1) (= out0-pa 0))
               +ipc-einval+
               (let ((in0-pa (ipc-vec-ptr vec-pa 0))
                     (in0-len (ipc-vec-len vec-pa 0)))
                 (declare (type u32 in0-pa in0-len))
                 (if (or (= in0-pa 0) (< in0-len 4))
                     +ipc-einval+
                     (let ((cfd (gc-read32 in0-pa)))
                       (declare (type u32 cfd))
                       (if (or (>= cfd +es-max-contents+) (= (aref *es-cfd-open* cfd) 0))
                           +ipc-einval+
                           (let* ((pos (aref *es-cfd-pos* cfd))
                                  (sz (aref *es-cfd-size* cfd))
                                  (avail (if (< pos sz) (- sz pos) 0))
                                  (n (if (< out0-len avail) out0-len avail)))
                             (declare (type u32 pos sz avail n))
                             (dotimes (i n)
                               (gc-write8 (+ out0-pa i) (aref *es-content-data* (+ pos i))))
                             (setf (aref *es-cfd-pos* cfd) (+ pos n))
                             n)))))))
          ((= ioctl #x0B)               ; ES_CLOSECONTENT
           (if (< in-cnt 1)
               +ipc-einval+
               (let ((in0-pa (ipc-vec-ptr vec-pa 0))
                     (in0-len (ipc-vec-len vec-pa 0)))
                 (declare (type u32 in0-pa in0-len))
                 (if (or (= in0-pa 0) (< in0-len 4))
                     +ipc-einval+
                     (let ((cfd (gc-read32 in0-pa)))
                       (declare (type u32 cfd))
                       (if (and (< cfd +es-max-contents+) (/= (aref *es-cfd-open* cfd) 0))
                           (progn (setf (aref *es-cfd-open* cfd) 0) 0)
                           +ipc-einval+))))))
          ((= ioctl #x0C)               ; ES_GETOWNEDTITLESCNT (UNVERIFIED)
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 4))
               (progn (gc-write32 out0-pa 1) 0)
               +ipc-einval+))
          ((= ioctl #x0D)               ; ES_GETOWNEDTITLES (UNVERIFIED)
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 8))
               (progn
                 (ios-es-sync-disc-title)
                 (gc-write32 out0-pa *es-title-id-hi*)
                 (gc-write32 (+ out0-pa 4) *es-title-id-lo*)
                 0)
               +ipc-einval+))
          ((= ioctl #x0E)               ; ES_GETTITLESCNT (UNVERIFIED)
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 4))
               (progn (gc-write32 out0-pa 1) 0)
               +ipc-einval+))
          ((= ioctl #x0F)               ; ES_GETTITLES (UNVERIFIED)
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 8))
               (progn
                 (ios-es-sync-disc-title)
                 (gc-write32 out0-pa *es-title-id-hi*)
                 (gc-write32 (+ out0-pa 4) *es-title-id-lo*)
                 0)
               +ipc-einval+))
          ((= ioctl #x10)               ; ES_GETTITLECONTENTSCNT (UNVERIFIED)
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 4))
               (progn (gc-write32 out0-pa 1) 0)
               +ipc-einval+))
          ((= ioctl #x11)               ; ES_GETTITLECONTENTS (UNVERIFIED)
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 4))
               (progn (gc-write32 out0-pa 0) 0)
               +ipc-einval+))
          ((= ioctl #x12)               ; ES_GETVIEWCNT
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 4))
               (progn (gc-write32 out0-pa 1) 0)
               +ipc-einval+))
          ((= ioctl #x13)               ; ES_GETVIEWS (216-byte tikview)
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len +es-tikview-size+))
               (if (and (> in-cnt 0)
                        (or (= (ipc-vec-ptr vec-pa 0) 0)
                            (< (ipc-vec-len vec-pa 0) 8)))
                   +ipc-einval+
                   (progn
                     (ios-es-sync-disc-title)
                     (let ((tid-hi (if (> in-cnt 0) (gc-read32 (ipc-vec-ptr vec-pa 0)) *es-title-id-hi*))
                           (tid-lo (if (> in-cnt 0) (gc-read32 (+ (ipc-vec-ptr vec-pa 0) 4)) *es-title-id-lo*)))
                       (declare (type u32 tid-hi tid-lo))
                       (dotimes (i +es-tikview-size+) (gc-write8 (+ out0-pa i) 0))
                       (gc-write32 (+ out0-pa #x10) tid-hi)
                       (gc-write32 (+ out0-pa #x14) tid-lo)
                       (gc-write32 (+ out0-pa #xD4) #x0000FFFF)
                       0)))
               +ipc-einval+))
          ((or (= ioctl #x14) (= ioctl #x19)) ; ES_GETTMDVIEWSIZE (#x14) / ES_DIGETTMDVIEWSIZE (#x19) (UNVERIFIED)
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 4))
               (progn
                 (ios-es-sync-disc-title)
                 (gc-write32 out0-pa +es-tmd-view-size+)
                 0)
               +ipc-einval+))
          ((or (= ioctl #x15) (= ioctl #x1A)) ; ES_GETTMDVIEWS (#x15) / ES_DIGETTMDVIEW (#x1A, in0 is TMD and may be empty) (UNVERIFIED)
           (if (and (> out-cnt 0) (/= out0-pa 0))
               (if (and (= ioctl #x15) (> in-cnt 0)
                        (or (= (ipc-vec-ptr vec-pa 0) 0)
                            (< (ipc-vec-len vec-pa 0) 8)))
                   +ipc-einval+
                   (progn
                     (ios-es-sync-disc-title)
                     (let ((tid-hi (if (and (= ioctl #x15) (> in-cnt 0)) (gc-read32 (ipc-vec-ptr vec-pa 0)) *es-title-id-hi*))
                           (tid-lo (if (and (= ioctl #x15) (> in-cnt 0)) (gc-read32 (+ (ipc-vec-ptr vec-pa 0) 4)) *es-title-id-lo*))
                           (n (if (< out0-len +es-tmd-view-size+) out0-len +es-tmd-view-size+)))
                       (declare (type u32 tid-hi tid-lo n))
                       (dotimes (i n) (gc-write8 (+ out0-pa i) 0))
                       (when (>= out0-len #x5C)
                         (gc-write32 (+ out0-pa #x04) #x00000001)
                         (gc-write32 (+ out0-pa #x08) #x0000003A)
                         (gc-write32 (+ out0-pa #x0C) tid-hi)
                         (gc-write32 (+ out0-pa #x10) tid-lo)
                         (gc-write32 (+ out0-pa #x14) #x00000001)
                         (gc-write16 (+ out0-pa #x18) #x3031)
                         (gc-write16 (+ out0-pa #x58) 1))
                       (when (>= out0-len +es-tmd-view-size+)
                         (gc-write32 (+ out0-pa #x5C) 0)
                         (gc-write32 (+ out0-pa #x60) #x00000001)
                         (gc-write32 (+ out0-pa #x64) 0)
                         (gc-write32 (+ out0-pa #x68) +es-content-size+))
                       0)))
               +ipc-einval+))
          ((= ioctl #x16)               ; ES_GETCONSUMPTION ("q:di": in0=u64 ticketID, out0=limits [may be NULL], out1=count) (UNVERIFIED)
           (if (and (> in-cnt 0)
                    (or (= (ipc-vec-ptr vec-pa 0) 0)
                        (< (ipc-vec-len vec-pa 0) 8)))
               +ipc-einval+
               (if (>= out-cnt 2)
                   (let ((out1-pa (ipc-vec-ptr vec-pa (+ in-cnt 1)))
                         (out1-len (ipc-vec-len vec-pa (+ in-cnt 1))))
                     (declare (type u32 out1-pa out1-len))
                     (if (and (/= out1-pa 0) (>= out1-len 4))
                         (progn (gc-write32 out1-pa 0) 0)
                         +ipc-einval+))
                   (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 4))
                       (progn (gc-write32 out0-pa 0) 0)
                       +ipc-einval+))))
          ((= ioctl #x18)               ; ES_DELETETICKET (UNVERIFIED)
           0)
          ((= ioctl #x1C)               ; ES_DIVERIFY (UNVERIFIED)
           0)
          ((= ioctl #x1D)               ; ES_GETTITLEDIR -> "/title/HHHHHHHH/LLLLLLLL/data"
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 30))
               (if (and (> in-cnt 0)
                        (or (= (ipc-vec-ptr vec-pa 0) 0)
                            (< (ipc-vec-len vec-pa 0) 8)))
                   +ipc-einval+
                   (progn
                     (ios-es-sync-disc-title)
                     (let ((tid-hi (if (> in-cnt 0) (gc-read32 (ipc-vec-ptr vec-pa 0)) *es-title-id-hi*))
                           (tid-lo (if (> in-cnt 0) (gc-read32 (+ (ipc-vec-ptr vec-pa 0) 4)) *es-title-id-lo*)))
                       (declare (type u32 tid-hi tid-lo))
                       (es-write-ascii out0-pa "/title/")
                       (es-write-hex8 (+ out0-pa 7) tid-hi)
                       (gc-write8 (+ out0-pa 15) 47) ; '/'
                       (es-write-hex8 (+ out0-pa 16) tid-lo)
                       (es-write-ascii (+ out0-pa 24) "/data")
                       (gc-write8 (+ out0-pa 29) 0)
                       0)))
               +ipc-einval+))
          ((= ioctl #x1E)               ; ES_GETDEVICE_CERT (UNVERIFIED)
           (if (and (> out-cnt 0) (/= out0-pa 0))
               (if (>= out0-len +es-cert-size+)
                   (progn
                     (dotimes (i +es-cert-size+) (gc-write8 (+ out0-pa i) 0))
                     (gc-write32 out0-pa #x00010001)
                     (es-write-ascii (+ out0-pa #x104) "Root-CA00000001-MS00000002")
                     0)
                   (progn
                     (dotimes (i out0-len) (gc-write8 (+ out0-pa i) 0))
                     0))
               +ipc-einval+))
          ((= ioctl #x1F)               ; ES_IMPORTBOOT (UNVERIFIED)
           0)
          ((= ioctl #x20)               ; ES_GETTITLEID
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 8))
               (progn
                 (ios-es-sync-disc-title)
                 (gc-write32 out0-pa (if (= *wii-part-open* 1) *wii-title-id-hi* *es-title-id-hi*))
                 (gc-write32 (+ out0-pa 4) (if (= *wii-part-open* 1) *wii-title-id-lo* *es-title-id-lo*))
                 0)
               +ipc-einval+))
          ((= ioctl #x21)               ; ES_SETUID (UNVERIFIED)
           0)
          ((= ioctl #x23)               ; ES_SEEKCONTENT
           (if (< in-cnt 3)
               +ipc-einval+
               (let ((p0 (ipc-vec-ptr vec-pa 0))
                     (l0 (ipc-vec-len vec-pa 0))
                     (p1 (ipc-vec-ptr vec-pa 1))
                     (l1 (ipc-vec-len vec-pa 1))
                     (p2 (ipc-vec-ptr vec-pa 2))
                     (l2 (ipc-vec-len vec-pa 2)))
                 (declare (type u32 p0 l0 p1 l1 p2 l2))
                 (if (or (= p0 0) (< l0 4) (= p1 0) (< l1 4) (= p2 0) (< l2 4))
                     +ipc-einval+
                     (es-seek-content (gc-read32 p0) (gc-read32 p1) (gc-read32 p2))))))
          ((= ioctl #x2C)               ; ES_ENCRYPT (unimplemented)
           +ipc-einval+)
          ((= ioctl #x2D)               ; ES_DECRYPT (unimplemented)
           +ipc-einval+)
          ((= ioctl #x2E)               ; ES_GETBOOT2VERSION
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 4))
               (progn (gc-write32 out0-pa 4) 0)
               +ipc-einval+))
          ((= ioctl #x2F)               ; ES_ADDTITLECANCEL (UNVERIFIED)
           0)
          ((= ioctl #x34)               ; ES_GETSTOREDTMDSIZE
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 4))
               (progn
                 (ios-es-sync-disc-title)
                 (gc-write32 out0-pa +es-tmd-size+)
                 0)
               +ipc-einval+))
          ((= ioctl #x35)               ; ES_GETSTOREDTMD
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len +es-tmd-size+))
               (progn
                 (ios-es-sync-disc-title)
                 (dotimes (i +es-tmd-size+)
                   (gc-write8 (+ out0-pa i) (aref *es-tmd* i)))
                 0)
               +ipc-einval+))
          ((= ioctl #x36)               ; ES_GETSHAREDCONTENTCNT
           (if (and (> out-cnt 0) (/= out0-pa 0) (>= out0-len 4))
               (progn (gc-write32 out0-pa 0) 0)
               +ipc-einval+))
          ((= ioctl #x37)               ; ES_GETSHAREDCONTENTS
           (if (and (> out-cnt 0) (= out0-pa 0))
               +ipc-einval+
               0))
          (t +ipc-einval+)))))
