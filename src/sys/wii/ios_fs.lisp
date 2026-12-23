;;;; ios_fs.lisp - Wii IOS /dev/fs virtual NAND, SYSCONF and shared IPC constants.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded before ios_es.lisp, ios_bt.lisp and hollywood.lisp (package :sys.gc).
;;;; Provides:
;;;;   - Shared IOS IPC & ISFS status codes and vector-table readers
;;;;   - 32-entry virtual NAND table backed by a static 64 KiB byte pool
;;;;   - Pre-populated Wii directory tree and 16 KiB big-endian /shared2/sys/SYSCONF
;;;;     ("SCv0" .. "SCed") with standard IPL.*, BT.* and BT.DINF items
;;;;   - /dev/fs control ioctls (#x01..#x0D) and ioctlvs (#x04 READDIR, #x0C GETUSAGE)
;;;;   - Virtual NAND file open/read/write/seek/ISFS_GETFILESTATS (#x0B)

(in-package :sys.gc)

;; Shared IOS IPC status codes (signed 32-bit values in u32)
(defconstant +ipc-ok+ 0)
(defconstant +ipc-enoent+ #xFFFFFFFA)   ; -6
(defconstant +ipc-einval+ #xFFFFFC07)   ; -1017 (ES_EINVAL, for /dev/es)
(defconstant +ios-einval+ #xFFFFFFFC)   ; -4 (general IPC_EINVAL)
(defconstant +ipc-pending+ #x80000001)  ; internal sentinel: deferred reply (no Y1 yet)

;; ISFS (/dev/fs) status codes (signed 32-bit values in u32)
(defconstant +fs-einval+ #xFFFFFF9B)    ; -101
(defconstant +fs-eaccess+ #xFFFFFF9A)   ; -102
(defconstant +fs-eexist+ #xFFFFFF97)    ; -105
(defconstant +fs-enoent+ #xFFFFFF96)    ; -106
(defconstant +fs-maxfd+ #xFFFFFF93)     ; -109
(defconstant +fs-enotempty+ #xFFFFFF8D) ; -115

;; Virtual NAND geometry
(defconstant +nand-max-entries+ 32)
(defconstant +nand-path-max+ 64)
(defconstant +nand-pool-size+ #x10000)  ; 64 KiB static data pool
(defconstant +nand-sysconf-size+ #x4000) ; 16 KiB SYSCONF file
(defconstant +nand-kind-free+ 0)
(defconstant +nand-kind-dir+ 1)
(defconstant +nand-kind-file+ 2)

(declaim (type (simple-array u8 (32)) *nand-kind* *nand-attr*
               *nand-owner-perm* *nand-group-perm* *nand-other-perm*)
         (type (simple-array u8 (2048)) *nand-paths*)
         (type (simple-array u32 (32)) *nand-off* *nand-size* *nand-cap* *nand-uid*)
         (type (simple-array u16 (32)) *nand-gid*)
         (type (simple-array u8 (65536)) *nand-pool*)
         (type (simple-array u8 (64)) *nand-path-a* *nand-path-b*)
         (type u32 *nand-pool-used* *sysconf-cur*))

(defparameter *nand-kind* (make-array 32 :element-type 'u8 :initial-element 0))
(defparameter *nand-attr* (make-array 32 :element-type 'u8 :initial-element 0))
(defparameter *nand-owner-perm* (make-array 32 :element-type 'u8 :initial-element 3))
(defparameter *nand-group-perm* (make-array 32 :element-type 'u8 :initial-element 3))
(defparameter *nand-other-perm* (make-array 32 :element-type 'u8 :initial-element 3))
(defparameter *nand-paths* (make-array 2048 :element-type 'u8 :initial-element 0))
(defparameter *nand-off* (make-array 32 :element-type 'u32 :initial-element 0))
(defparameter *nand-size* (make-array 32 :element-type 'u32 :initial-element 0))
(defparameter *nand-cap* (make-array 32 :element-type 'u32 :initial-element 0))
(defparameter *nand-uid* (make-array 32 :element-type 'u32 :initial-element 0))
(defparameter *nand-gid* (make-array 32 :element-type 'u16 :initial-element 0))
(defparameter *nand-pool* (make-array 65536 :element-type 'u8 :initial-element 0))
(defparameter *nand-path-a* (make-array 64 :element-type 'u8 :initial-element 0))
(defparameter *nand-path-b* (make-array 64 :element-type 'u8 :initial-element 0))
(defparameter *nand-pool-used* 0)
(defparameter *sysconf-cur* 0)

;;; ---- shared IOS_Ioctlv vector helpers --------------------------------------------------------

(defun ipc-vec-ptr (vec-pa idx)
  "physical pointer of IOS_Ioctlv vector IDX at VEC-PA"
  (declare (type u32 vec-pa idx))
  (gc-read32 (+ vec-pa (* idx 8))))

(defun ipc-vec-len (vec-pa idx)
  "byte length of IOS_Ioctlv vector IDX at VEC-PA"
  (declare (type u32 vec-pa idx))
  (gc-read32 (+ vec-pa (* idx 8) 4)))

(defun ipc-write-reply (req-pa cmd res)
  "write the 3-word IOS IPC reply header at REQ-PA (cmd=8 IPC_REPLY, result=RES, prev-cmd=CMD)"
  (declare (type u32 req-pa cmd res))
  (gc-write32 req-pa 8)
  (gc-write32 (+ req-pa 4) res)
  (gc-write32 (+ req-pa 8) cmd)
  nil)

;;; ---- path helpers (zero runtime heap allocation) ---------------------------------------------

(defun nand-load-path-a (pa)
  "copy NUL-terminated path from guest RAM PA into *NAND-PATH-A*, stripping trailing '/'"
  (declare (type u32 pa))
  (let ((n 0) (done 0))
    (declare (type u32 n) (type u8 done))
    (dotimes (i 63)
      (if (= done 0)
          (let ((b (gc-read8 (+ pa i))))
            (declare (type u8 b))
            (if (= b 0)
                (progn (setf (aref *nand-path-a* i) 0) (setq done 1))
                (progn (setf (aref *nand-path-a* i) b) (setq n (+ i 1)))))
          (setf (aref *nand-path-a* i) 0)))
    (setf (aref *nand-path-a* 63) 0)
    (when (and (> n 1) (= (aref *nand-path-a* (- n 1)) 47))
      (setq n (- n 1))
      (setf (aref *nand-path-a* n) 0))
    n))

(defun nand-load-path-b (pa)
  "copy NUL-terminated path from guest RAM PA into *NAND-PATH-B*, stripping trailing '/'"
  (declare (type u32 pa))
  (let ((n 0) (done 0))
    (declare (type u32 n) (type u8 done))
    (dotimes (i 63)
      (if (= done 0)
          (let ((b (gc-read8 (+ pa i))))
            (declare (type u8 b))
            (if (= b 0)
                (progn (setf (aref *nand-path-b* i) 0) (setq done 1))
                (progn (setf (aref *nand-path-b* i) b) (setq n (+ i 1)))))
          (setf (aref *nand-path-b* i) 0)))
    (setf (aref *nand-path-b* 63) 0)
    (when (and (> n 1) (= (aref *nand-path-b* (- n 1)) 47))
      (setq n (- n 1))
      (setf (aref *nand-path-b* n) 0))
    n))

(defun nand-slot-eq-a (slot)
  "1 if virtual NAND SLOT's path equals *NAND-PATH-A*, else 0"
  (declare (type u32 slot))
  (let ((base (* slot +nand-path-max+)) (eq 1) (done 0))
    (declare (type u32 base) (type u8 eq done))
    (dotimes (i +nand-path-max+)
      (when (and (= eq 1) (= done 0))
        (let ((a (aref *nand-paths* (+ base i)))
              (b (aref *nand-path-a* i)))
          (declare (type u8 a b))
          (if (/= a b)
              (setq eq 0)
              (when (= a 0) (setq done 1))))))
    eq))

(defun nand-slot-eq-b (slot)
  "1 if virtual NAND SLOT's path equals *NAND-PATH-B*, else 0"
  (declare (type u32 slot))
  (let ((base (* slot +nand-path-max+)) (eq 1) (done 0))
    (declare (type u32 base) (type u8 eq done))
    (dotimes (i +nand-path-max+)
      (when (and (= eq 1) (= done 0))
        (let ((a (aref *nand-paths* (+ base i)))
              (b (aref *nand-path-b* i)))
          (declare (type u8 a b))
          (if (/= a b)
              (setq eq 0)
              (when (= a 0) (setq done 1))))))
    eq))

(defun nand-find-a ()
  "slot index matching *NAND-PATH-A*, or FFFFFFFFh if absent"
  (let ((found #xFFFFFFFF))
    (declare (type u32 found))
    (dotimes (i +nand-max-entries+)
      (when (and (= found #xFFFFFFFF)
                 (/= (aref *nand-kind* i) +nand-kind-free+)
                 (= (nand-slot-eq-a i) 1))
        (setq found i)))
    found))

(defun nand-find-b ()
  "slot index matching *NAND-PATH-B*, or FFFFFFFFh if absent"
  (let ((found #xFFFFFFFF))
    (declare (type u32 found))
    (dotimes (i +nand-max-entries+)
      (when (and (= found #xFFFFFFFF)
                 (/= (aref *nand-kind* i) +nand-kind-free+)
                 (= (nand-slot-eq-b i) 1))
        (setq found i)))
    found))

(defun nand-alloc-slot ()
  "first free NAND entry index, or FFFFFFFFh if table is full"
  (let ((found #xFFFFFFFF))
    (declare (type u32 found))
    (dotimes (i +nand-max-entries+)
      (when (and (= found #xFFFFFFFF) (= (aref *nand-kind* i) +nand-kind-free+))
        (setq found i)))
    found))

(defun nand-copy-a-to-slot (slot)
  (declare (type u32 slot))
  (let ((base (* slot +nand-path-max+)))
    (declare (type u32 base))
    (dotimes (i +nand-path-max+)
      (setf (aref *nand-paths* (+ base i)) (aref *nand-path-a* i))))
  nil)

(defun nand-copy-b-to-slot (slot)
  (declare (type u32 slot))
  (let ((base (* slot +nand-path-max+)))
    (declare (type u32 base))
    (dotimes (i +nand-path-max+)
      (setf (aref *nand-paths* (+ base i)) (aref *nand-path-b* i))))
  nil)

;; Check whether SLOT is under directory *NAND-PATH-A* (length DIR-LEN).
;; Returns 0 (not under), 1 (direct child), or 2 (nested descendant).
(defun nand-under-dir-a (slot dir-len)
  (declare (type u32 slot dir-len))
  (let ((base (* slot +nand-path-max+)) (res 0))
    (declare (type u32 base) (type u8 res))
    (if (and (= dir-len 1) (= (aref *nand-path-a* 0) 47))
        ;; Root "/": any path starting with "/" and length > 1
        (when (and (= (aref *nand-paths* base) 47)
                   (/= (aref *nand-paths* (+ base 1)) 0))
          (setq res 1)
          (dotimes (i 62)
            (let ((c (aref *nand-paths* (+ base 1 i))))
              (declare (type u8 c))
              (when (= c 47) (setq res 2)))))
        ;; Non-root "/a/b": must match prefix and have '/' at dir-len and non-NUL after
        (when (< (+ dir-len 1) +nand-path-max+)
          (let ((match 1))
            (declare (type u8 match))
            (dotimes (i dir-len)
              (when (/= (aref *nand-paths* (+ base i)) (aref *nand-path-a* i))
                (setq match 0)))
            (when (and (= match 1)
                       (= (aref *nand-paths* (+ base dir-len)) 47)
                       (/= (aref *nand-paths* (+ base dir-len 1)) 0))
              (setq res 1)
              (let ((rem (- +nand-path-max+ (+ dir-len 1))))
                (declare (type u32 rem))
                (dotimes (i rem)
                  (let ((c (aref *nand-paths* (+ base dir-len 1 i))))
                    (declare (type u8 c))
                    (when (= c 47) (setq res 2)))))))))
    res))

;;; ---- compile-time helpers for pre-populating NAND & SYSCONF ----------------------------------

(defmacro nand-seed-dir (slot path)
  (let ((s (gensym "SLOT")) (b (gensym "BASE")))
    `(let* ((,s ,slot) (,b (* ,s +nand-path-max+)))
       (declare (type u32 ,s ,b))
       (setf (aref *nand-kind* ,s) +nand-kind-dir+
             (aref *nand-off* ,s) 0
             (aref *nand-size* ,s) 0
             (aref *nand-cap* ,s) 0
             (aref *nand-uid* ,s) 0
             (aref *nand-gid* ,s) 0
             (aref *nand-attr* ,s) 0
             (aref *nand-owner-perm* ,s) 3
             (aref *nand-group-perm* ,s) 3
             (aref *nand-other-perm* ,s) 3)
       ,@(loop for i from 0 below (length path)
               collect `(setf (aref *nand-paths* (+ ,b ,i)) ,(char-code (char path i))))
       (setf (aref *nand-paths* (+ ,b ,(length path))) 0))))

(defmacro nand-seed-file (slot path off size)
  (let ((s (gensym "SLOT")) (b (gensym "BASE")))
    `(let* ((,s ,slot) (,b (* ,s +nand-path-max+)))
       (declare (type u32 ,s ,b))
       (setf (aref *nand-kind* ,s) +nand-kind-file+
             (aref *nand-off* ,s) ,off
             (aref *nand-size* ,s) ,size
             (aref *nand-cap* ,s) ,size
             (aref *nand-uid* ,s) 0
             (aref *nand-gid* ,s) 0
             (aref *nand-attr* ,s) 0
             (aref *nand-owner-perm* ,s) 3
             (aref *nand-group-perm* ,s) 3
             (aref *nand-other-perm* ,s) 3)
       ,@(loop for i from 0 below (length path)
               collect `(setf (aref *nand-paths* (+ ,b ,i)) ,(char-code (char path i))))
       (setf (aref *nand-paths* (+ ,b ,(length path))) 0))))

(defun sc-put8 (off v)
  (declare (type u32 off) (type u8 v))
  (setf (aref *nand-pool* off) v)
  nil)

(defun sc-put16 (off v)
  (declare (type u32 off) (type u16 v))
  (setf (aref *nand-pool* off) (logand (ash v -8) #xFF)
        (aref *nand-pool* (+ off 1)) (logand v #xFF))
  nil)

(defun sc-put32 (off v)
  (declare (type u32 off v))
  (setf (aref *nand-pool* off) (logand (ash v -24) #xFF)
        (aref *nand-pool* (+ off 1)) (logand (ash v -16) #xFF)
        (aref *nand-pool* (+ off 2)) (logand (ash v -8) #xFF)
        (aref *nand-pool* (+ off 3)) (logand v #xFF))
  nil)

(defmacro sc-add-byte (idx name val)
  `(let ((pos *sysconf-cur*))
     (declare (type u32 pos))
     (sc-put16 (+ 6 (* ,idx 2)) (logand pos #xFFFF))
     (sc-put8 pos ,(logior (ash 3 5) (- (length name) 1)))
     ,@(loop for i from 0 below (length name)
             collect `(sc-put8 (+ pos ,(+ 1 i)) ,(char-code (char name i))))
     (sc-put8 (+ pos ,(+ 1 (length name))) ,val)
     (setq *sysconf-cur* (+ pos ,(+ 2 (length name))))))

(defmacro sc-add-long (idx name val)
  `(let ((pos *sysconf-cur*))
     (declare (type u32 pos))
     (sc-put16 (+ 6 (* ,idx 2)) (logand pos #xFFFF))
     (sc-put8 pos ,(logior (ash 5 5) (- (length name) 1)))
     ,@(loop for i from 0 below (length name)
             collect `(sc-put8 (+ pos ,(+ 1 i)) ,(char-code (char name i))))
     (sc-put32 (+ pos ,(+ 1 (length name))) ,val)
     (setq *sysconf-cur* (+ pos ,(+ 5 (length name))))))

(defmacro sc-put-ascii (base s)
  `(progn
     ,@(loop for i from 0 below (length s)
             collect `(sc-put8 (+ ,base ,i) ,(char-code (char s i))))))

(defun ios-fs-build-sysconf ()
  "populate 16 KiB big-endian /shared2/sys/SYSCONF at offset 0 of *NAND-POOL*"
  ;; Clear 16 KiB region
  (dotimes (i +nand-sysconf-size+)
    (setf (aref *nand-pool* i) 0))
  ;; Header "SCv0" + 12 items (13 offset slots at 6..31; items begin at 32)
  (sc-put-ascii 0 "SCv0")
  (sc-put16 4 12)
  (setq *sysconf-cur* 32)
  (sc-add-byte 0 "IPL.LNG" 1)           ; English
  (sc-add-byte 1 "IPL.AR" 1)            ; 16:9 widescreen
  (sc-add-byte 2 "IPL.PGS" 1)           ; progressive scan
  (sc-add-byte 3 "IPL.E60" 1)           ; 60 Hz
  (sc-add-byte 4 "IPL.SSV" 0)           ; screensaver off
  (sc-add-byte 5 "IPL.SND" 1)           ; stereo
  (sc-add-long 6 "IPL.CB" 0)            ; counter bias 0
  (sc-add-long 7 "BT.SENS" 3)           ; sensor bar sensitivity 3
  (sc-add-byte 8 "BT.BAR" 1)            ; sensor bar top
  (sc-add-byte 9 "BT.SPKV" 64)          ; Wiimote speaker volume 64
  (sc-add-byte 10 "BT.MOT" 1)           ; rumble on
  ;; Item 11: BT.DINF (BIGARRAY type 1, 1 + 16*70 = 1121 = 0x0461 bytes; len-1 = 0x0460)
  (let ((pos *sysconf-cur*))
    (declare (type u32 pos))
    (sc-put16 (+ 6 (* 11 2)) (logand pos #xFFFF))
    (sc-put8 pos (logior (ash 1 5) 6))  ; type=1 (BIGARRAY), name_len-1=6 ("BT.DINF")
    (sc-put-ascii (+ pos 1) "BT.DINF")
    (sc-put16 (+ pos 8) #x0460)         ; size - 1 = 1120
    (let ((d (+ pos 10)))
      (declare (type u32 d))
      (sc-put8 d 1)                     ; 1 registered Wiimote
      ;; Entry 0: BD_ADDR 00:17:AB:00:00:01 + "Nintendo RVL-CNT-01"
      (sc-put8 (+ d 1) #x00)
      (sc-put8 (+ d 2) #x17)
      (sc-put8 (+ d 3) #xAB)
      (sc-put8 (+ d 4) #x00)
      (sc-put8 (+ d 5) #x00)
      (sc-put8 (+ d 6) #x01)
      (sc-put-ascii (+ d 7) "Nintendo RVL-CNT-01"))
    (setq *sysconf-cur* (+ pos 10 #x0461)))
  ;; End-of-items offset sentinel and "SCed" footer at #x3FFC
  (sc-put16 (+ 6 (* 12 2)) (logand *sysconf-cur* #xFFFF))
  (sc-put-ascii #x3FFC "SCed")
  nil)

(defun ios-fs-reset ()
  "initialize virtual NAND with Wii directories and /shared2/sys/SYSCONF"
  (dotimes (i +nand-max-entries+)
    (setf (aref *nand-kind* i) +nand-kind-free+
          (aref *nand-off* i) 0
          (aref *nand-size* i) 0
          (aref *nand-cap* i) 0
          (aref *nand-uid* i) 0
          (aref *nand-gid* i) 0
          (aref *nand-attr* i) 0
          (aref *nand-owner-perm* i) 3
          (aref *nand-group-perm* i) 3
          (aref *nand-other-perm* i) 3))
  (dotimes (i 2048) (setf (aref *nand-paths* i) 0))
  (setq *nand-pool-used* +nand-sysconf-size+)
  (ios-fs-build-sysconf)
  (nand-seed-dir 0 "/")
  (nand-seed-dir 1 "/shared2")
  (nand-seed-dir 2 "/shared2/sys")
  (nand-seed-dir 3 "/title")
  (nand-seed-dir 4 "/title/00000001")
  (nand-seed-dir 5 "/title/00000001/00000002")
  (nand-seed-dir 6 "/title/00000001/00000002/data")
  (nand-seed-dir 7 "/title/00010000")
  (nand-seed-dir 8 "/title/00010000/00000000")
  (nand-seed-dir 9 "/title/00010000/00000000/data")
  (nand-seed-dir 10 "/tmp")
  (nand-seed-file 11 "/shared2/sys/SYSCONF" 0 +nand-sysconf-size+)
  nil)

(defun nand-hex-digit (nib)
  (declare (type u8 nib))
  (if (< nib 10) (+ 48 nib) (+ 87 nib)))

(defun nand-path-a-put-hex8 (off v)
  "write 8 lowercase hex ASCII digits of V into *NAND-PATH-A* at OFF"
  (declare (type u32 off v))
  (dotimes (i 8)
    (let ((sh (* (- 7 i) 4)))
      (declare (type u32 sh))
      (setf (aref *nand-path-a* (+ off i))
            (nand-hex-digit (logand (ash v (- 0 sh)) #xF)))))
  nil)

(defun nand-ensure-dir-a ()
  "create virtual NAND directory at *NAND-PATH-A* if not already present"
  (when (= (nand-find-a) #xFFFFFFFF)
    (let ((slot (nand-alloc-slot)))
      (declare (type u32 slot))
      (when (/= slot #xFFFFFFFF)
        (nand-copy-a-to-slot slot)
        (setf (aref *nand-kind* slot) +nand-kind-dir+
              (aref *nand-off* slot) 0
              (aref *nand-size* slot) 0
              (aref *nand-cap* slot) 0
              (aref *nand-uid* slot) 0
              (aref *nand-gid* slot) 0
              (aref *nand-attr* slot) 0
              (aref *nand-owner-perm* slot) 3
              (aref *nand-group-perm* slot) 3
              (aref *nand-other-perm* slot) 3))))
  nil)

(defun ios-fs-ensure-title-dirs (tid-hi tid-lo)
  "auto-seed /title/<tid-hi>, /title/<tid-hi>/<tid-lo>, and /title/<tid-hi>/<tid-lo>/data if absent"
  (declare (type u32 tid-hi tid-lo))
  (dotimes (i +nand-path-max+) (setf (aref *nand-path-a* i) 0))
  ;; "/title/"
  (setf (aref *nand-path-a* 0) 47
        (aref *nand-path-a* 1) 116
        (aref *nand-path-a* 2) 105
        (aref *nand-path-a* 3) 116
        (aref *nand-path-a* 4) 108
        (aref *nand-path-a* 5) 101
        (aref *nand-path-a* 6) 47)
  (nand-path-a-put-hex8 7 tid-hi)
  (setf (aref *nand-path-a* 15) 0)
  (nand-ensure-dir-a)
  (setf (aref *nand-path-a* 15) 47)
  (nand-path-a-put-hex8 16 tid-lo)
  (setf (aref *nand-path-a* 24) 0)
  (nand-ensure-dir-a)
  ;; "/data"
  (setf (aref *nand-path-a* 24) 47
        (aref *nand-path-a* 25) 100
        (aref *nand-path-a* 26) 97
        (aref *nand-path-a* 27) 116
        (aref *nand-path-a* 28) 97
        (aref *nand-path-a* 29) 0)
  (nand-ensure-dir-a)
  nil)

;;; ---- NAND file operations (open / read / write / seek / ISFS_GETFILESTATS) -------------------

(defun ios-fs-open-file (path-pa)
  "find virtual NAND file slot for PATH-PA, or FFFFFFFFh if absent/not a file"
  (declare (type u32 path-pa))
  (nand-load-path-a path-pa)
  (let ((slot (nand-find-a)))
    (declare (type u32 slot))
    (if (and (/= slot #xFFFFFFFF) (= (aref *nand-kind* slot) +nand-kind-file+))
        slot
        #xFFFFFFFF)))

(defun ios-fs-read (slot pos buf-pa len)
  "read up to LEN bytes from virtual NAND file SLOT at POS into guest RAM BUF-PA"
  (declare (type u32 slot pos buf-pa len))
  (if (or (>= slot +nand-max-entries+)
          (/= (aref *nand-kind* slot) +nand-kind-file+)
          (and (> len 0) (= buf-pa 0)))
      +fs-einval+
      (let* ((sz (aref *nand-size* slot))
             (avail (if (< pos sz) (- sz pos) 0))
             (n (if (< len avail) len avail))
             (base (+ (aref *nand-off* slot) pos)))
        (declare (type u32 sz avail n base))
        (dotimes (i n)
          (gc-write8 (+ buf-pa i) (aref *nand-pool* (+ base i))))
        n)))

(defun ios-fs-ensure-cap (slot need)
  "ensure virtual NAND file SLOT has capacity >= NEED in *NAND-POOL*; returns 1 on success, 0 on OOM"
  (declare (type u32 slot need))
  (let ((cap (aref *nand-cap* slot)))
    (declare (type u32 cap))
    (if (<= need cap)
        1
        (let ((alloc-sz (if (< need 1024) 1024 need)))
          (declare (type u32 alloc-sz))
          (if (or (> alloc-sz +nand-pool-size+)
                  (> alloc-sz (- +nand-pool-size+ *nand-pool-used*)))
              0
              (let ((new-off *nand-pool-used*)
                    (old-off (aref *nand-off* slot))
                    (old-sz (aref *nand-size* slot)))
                (declare (type u32 new-off old-off old-sz))
                (dotimes (i alloc-sz)
                  (setf (aref *nand-pool* (+ new-off i)) 0))
                (dotimes (i old-sz)
                  (setf (aref *nand-pool* (+ new-off i)) (aref *nand-pool* (+ old-off i))))
                (setf (aref *nand-off* slot) new-off
                      (aref *nand-cap* slot) alloc-sz)
                (setq *nand-pool-used* (+ *nand-pool-used* alloc-sz))
                1))))))

(defun ios-fs-write (slot pos buf-pa len)
  "write LEN bytes from guest RAM BUF-PA into virtual NAND file SLOT at POS"
  (declare (type u32 slot pos buf-pa len))
  (if (or (>= slot +nand-max-entries+)
          (/= (aref *nand-kind* slot) +nand-kind-file+)
          (and (> len 0) (= buf-pa 0))
          (> len (- #xFFFFFFFF pos)))
      +fs-einval+
      (let ((end (+ pos len)))
        (declare (type u32 end))
        (if (= (ios-fs-ensure-cap slot end) 0)
            +fs-einval+
            (let ((base (+ (aref *nand-off* slot) pos)))
              (declare (type u32 base))
              (dotimes (i len)
                (setf (aref *nand-pool* (+ base i)) (gc-read8 (+ buf-pa i))))
              (when (> end (aref *nand-size* slot))
                (setf (aref *nand-size* slot) end))
              len)))))

(defun ios-fs-seek (slot pos where whence)
  "compute new seek position for virtual NAND file SLOT, or +FS-EINVAL+ if out of range"
  (declare (type u32 slot pos where whence))
  (if (or (>= slot +nand-max-entries+) (/= (aref *nand-kind* slot) +nand-kind-file+))
      +fs-einval+
      (let ((sz (aref *nand-size* slot))
            (base 0)
            (valid 1))
        (declare (type u32 sz base) (type u8 valid))
        (cond ((= whence 0) (setq base 0))
              ((= whence 1) (setq base pos))
              ((= whence 2) (setq base sz))
              (t (setq valid 0)))
        (if (= valid 0)
            +fs-einval+
            (let ((new-pos (logand (+ base where) #xFFFFFFFF)))
              (declare (type u32 new-pos))
              (cond ((and (>= where #x80000000) (> new-pos base)) +fs-einval+)
                    ((and (< where #x80000000) (< new-pos base)) +fs-einval+)
                    ((> new-pos sz) +fs-einval+)
                    (t new-pos)))))))

(defun ios-fs-file-ioctl (slot pos ioctl out-pa out-len)
  "ioctl on an open virtual NAND file FD (ISFS_GETFILESTATS #x0B)"
  (declare (type u32 slot pos ioctl out-pa out-len))
  (if (and (= ioctl #x0B)
           (< slot +nand-max-entries+)
           (= (aref *nand-kind* slot) +nand-kind-file+)
           (/= out-pa 0)
           (>= out-len 8))
      (progn
        (gc-write32 out-pa (aref *nand-size* slot))
        (gc-write32 (+ out-pa 4) pos)
        0)
      +fs-einval+))

;;; ---- /dev/fs control ioctls & ioctlvs --------------------------------------------------------

(defun ios-fs-used-inodes ()
  (let ((cnt 0))
    (declare (type u32 cnt))
    (dotimes (i +nand-max-entries+)
      (when (/= (aref *nand-kind* i) +nand-kind-free+)
        (setq cnt (+ cnt 1))))
    cnt))

(defun ios-fs-create-entry (kind in-pa in-len)
  "create a directory or file from 76-byte FSAttr struct at IN-PA"
  (declare (type u8 kind) (type u32 in-pa in-len))
  (if (or (= in-pa 0) (< in-len 74))
      +fs-einval+
      (progn
        (nand-load-path-a (+ in-pa 6))
        (if (/= (nand-find-a) #xFFFFFFFF)
            +fs-eexist+
            (let ((slot (nand-alloc-slot)))
              (declare (type u32 slot))
              (if (= slot #xFFFFFFFF)
                  +fs-maxfd+
                  (progn
                    (nand-copy-a-to-slot slot)
                    (setf (aref *nand-kind* slot) kind
                          (aref *nand-off* slot) 0
                          (aref *nand-size* slot) 0
                          (aref *nand-cap* slot) 0
                          (aref *nand-uid* slot) (gc-read32 in-pa)
                          (aref *nand-gid* slot) (gc-read16 (+ in-pa 4))
                          (aref *nand-owner-perm* slot) (gc-read8 (+ in-pa 70))
                          (aref *nand-group-perm* slot) (gc-read8 (+ in-pa 71))
                          (aref *nand-other-perm* slot) (gc-read8 (+ in-pa 72))
                          (aref *nand-attr* slot) (gc-read8 (+ in-pa 73)))
                    0)))))))

(defun ios-fs-ioctl (ioctl in-pa in-len out-pa out-len)
  "handle IOS_Ioctl on /dev/fs"
  (declare (type u32 ioctl in-pa in-len out-pa out-len))
  (cond
    ((= ioctl #x01)                     ; ISFS_FORMAT
     0)
    ((= ioctl #x02)                     ; ISFS_GETSTATS
     (if (and (/= out-pa 0) (>= out-len 28))
         (let ((used (ios-fs-used-inodes)))
           (declare (type u32 used))
           (gc-write32 out-pa #x4000)   ; block size (16 KiB)
           (gc-write32 (+ out-pa 4) 4096) ; free blocks
           (gc-write32 (+ out-pa 8) 64) ; used blocks
           (gc-write32 (+ out-pa 12) 0) ; bad blocks
           (gc-write32 (+ out-pa 16) 0) ; reserved blocks
           (gc-write32 (+ out-pa 20) (- +nand-max-entries+ used))
           (gc-write32 (+ out-pa 24) used)
           0)
         +fs-einval+))
    ((= ioctl #x03)                     ; ISFS_CREATEDIR
     (ios-fs-create-entry +nand-kind-dir+ in-pa in-len))
    ((= ioctl #x05)                     ; ISFS_SETATTR
     (if (or (= in-pa 0) (< in-len 74))
         +fs-einval+
         (progn
           (nand-load-path-a (+ in-pa 6))
           (let ((slot (nand-find-a)))
             (declare (type u32 slot))
             (if (= slot #xFFFFFFFF)
                 +fs-enoent+
                 (progn
                   (setf (aref *nand-uid* slot) (gc-read32 in-pa)
                         (aref *nand-gid* slot) (gc-read16 (+ in-pa 4))
                         (aref *nand-owner-perm* slot) (gc-read8 (+ in-pa 70))
                         (aref *nand-group-perm* slot) (gc-read8 (+ in-pa 71))
                         (aref *nand-other-perm* slot) (gc-read8 (+ in-pa 72))
                         (aref *nand-attr* slot) (gc-read8 (+ in-pa 73)))
                   0))))))
    ((= ioctl #x06)                     ; ISFS_GETATTR
     (if (or (= in-pa 0) (= out-pa 0) (< out-len 74))
         +fs-einval+
         (progn
           (nand-load-path-a in-pa)
           (let ((slot (nand-find-a)))
             (declare (type u32 slot))
             (if (= slot #xFFFFFFFF)
                 +fs-enoent+
                 (let ((base (* slot +nand-path-max+)))
                   (declare (type u32 base))
                   (gc-write32 out-pa (aref *nand-uid* slot))
                   (gc-write16 (+ out-pa 4) (aref *nand-gid* slot))
                   (dotimes (i +nand-path-max+)
                     (gc-write8 (+ out-pa 6 i) (aref *nand-paths* (+ base i))))
                   (gc-write8 (+ out-pa 70) (aref *nand-owner-perm* slot))
                   (gc-write8 (+ out-pa 71) (aref *nand-group-perm* slot))
                   (gc-write8 (+ out-pa 72) (aref *nand-other-perm* slot))
                   (gc-write8 (+ out-pa 73) (aref *nand-attr* slot))
                   0))))))
    ((= ioctl #x07)                     ; ISFS_DELETE
     (if (= in-pa 0)
         +fs-einval+
         (let* ((dir-len (nand-load-path-a in-pa))
                (slot (nand-find-a)))
           (declare (type u32 dir-len slot))
           (if (= slot #xFFFFFFFF)
               +fs-enoent+
               (progn
                 (when (= (aref *nand-kind* slot) +nand-kind-dir+)
                   (dotimes (i +nand-max-entries+)
                     (when (and (/= (aref *nand-kind* i) +nand-kind-free+)
                                (/= (nand-under-dir-a i dir-len) 0))
                       (setf (aref *nand-kind* i) +nand-kind-free+))))
                 (setf (aref *nand-kind* slot) +nand-kind-free+)
                 0)))))
    ((= ioctl #x08)                     ; ISFS_RENAME
     (if (or (= in-pa 0) (< in-len 128))
         +fs-einval+
         (progn
           (nand-load-path-a in-pa)
           (nand-load-path-b (+ in-pa 64))
           (let ((src (nand-find-a)))
             (declare (type u32 src))
             (if (= src #xFFFFFFFF)
                 +fs-enoent+
                 (let ((dst (nand-find-b)))
                   (declare (type u32 dst))
                   (when (and (/= dst #xFFFFFFFF) (/= dst src))
                     (setf (aref *nand-kind* dst) +nand-kind-free+))
                   (nand-copy-b-to-slot src)
                   0))))))
    ((= ioctl #x09)                     ; ISFS_CREATEFILE
     (ios-fs-create-entry +nand-kind-file+ in-pa in-len))
    ((= ioctl #x0D)                     ; ISFS_SHUTDOWN
     0)
    (t +fs-einval+)))

(defun ios-fs-ioctlv (ioctl in-cnt out-cnt vec-pa)
  "handle IOS_Ioctlv on /dev/fs (#x04 READDIR, #x0C GETUSAGE)"
  (declare (type u32 ioctl in-cnt out-cnt vec-pa))
  (cond
    ;; > 32 vector cap is an internal emulator guard (largest seen in libogc is 7).
    ((or (> in-cnt 32)
         (> out-cnt 32)
         (and (= vec-pa 0) (or (> in-cnt 0) (> out-cnt 0))))
     +fs-einval+)
    ((= ioctl #x04)                     ; ISFS_READDIR
     (if (not (or (and (= in-cnt 1) (= out-cnt 1))
                  (and (= in-cnt 2) (= out-cnt 2))))
         +fs-einval+
         (let ((dir-pa (ipc-vec-ptr vec-pa 0)))
           (declare (type u32 dir-pa))
           (if (= dir-pa 0)
               +fs-einval+
               (let* ((dir-len (nand-load-path-a dir-pa))
                      (slot (nand-find-a)))
                 (declare (type u32 dir-len slot))
                 (if (or (= slot #xFFFFFFFF) (/= (aref *nand-kind* slot) +nand-kind-dir+))
                     ;; a file is there and is no directory: -101, by which the SDK's NAND library tells the two apart
                     ;; ([DOLPHIN] IOS/FS/HostBackend/FS.cpp ReadDirectory); -106 only where nothing is
                     (if (= slot #xFFFFFFFF) +fs-enoent+ +fs-einval+)
                     (if (and (= in-cnt 1) (= out-cnt 1))
                         ;; Count-only form
                         (let ((cnt 0)
                               (cnt-pa (ipc-vec-ptr vec-pa in-cnt))
                               (cnt-len (ipc-vec-len vec-pa in-cnt)))
                           (declare (type u32 cnt cnt-pa cnt-len))
                           (if (or (= cnt-pa 0) (< cnt-len 4))
                               +fs-einval+
                               (progn
                                 (dotimes (i +nand-max-entries+)
                                   (when (and (/= (aref *nand-kind* i) +nand-kind-free+)
                                              (= (nand-under-dir-a i dir-len) 1))
                                     (setq cnt (+ cnt 1))))
                                 (gc-write32 cnt-pa cnt)
                                 0)))
                         ;; Full list form: in0=path, in1=max_cnt, out0=names_buf, out1=cnt
                         (if (and (= in-cnt 2) (= out-cnt 2))
                             (let ((max-pa (ipc-vec-ptr vec-pa 1))
                                   (max-len (ipc-vec-len vec-pa 1)))
                               (declare (type u32 max-pa max-len))
                               (if (or (= max-pa 0) (< max-len 4))
                                   +fs-einval+
                                   (let ((max-cnt (gc-read32 max-pa))
                                         (buf-pa (ipc-vec-ptr vec-pa in-cnt))
                                         (buf-len (ipc-vec-len vec-pa in-cnt))
                                         (cnt-pa (ipc-vec-ptr vec-pa (+ in-cnt 1)))
                                         (cnt-len (ipc-vec-len vec-pa (+ in-cnt 1)))
                                         (name-off (if (= dir-len 1) 1 (+ dir-len 1)))
                                         (wpos 0)
                                         (cnt 0))
                                     (declare (type u32 max-cnt buf-pa buf-len cnt-pa cnt-len name-off wpos cnt))
                                     (if (or (= cnt-pa 0) (< cnt-len 4) (and (> buf-len 0) (= buf-pa 0)))
                                         +fs-einval+
                                         (progn
                                           (dotimes (i +nand-max-entries+)
                                             (when (and (< cnt max-cnt)
                                                        (/= (aref *nand-kind* i) +nand-kind-free+)
                                                        (= (nand-under-dir-a i dir-len) 1))
                                               (let ((base (+ (* i +nand-path-max+) name-off))
                                                     (done 0))
                                                 (declare (type u32 base) (type u8 done))
                                                 (dotimes (j (- +nand-path-max+ name-off))
                                                   (when (and (= done 0) (< wpos buf-len))
                                                     (let ((c (aref *nand-paths* (+ base j))))
                                                       (declare (type u8 c))
                                                       (gc-write8 (+ buf-pa wpos) c)
                                                       (setq wpos (+ wpos 1))
                                                       (when (= c 0) (setq done 1))))))
                                               (setq cnt (+ cnt 1))))
                                           (gc-write32 cnt-pa cnt)
                                           0)))))
                             +fs-einval+))))))))
    ((= ioctl #x0C)                     ; ISFS_GETUSAGE
     (if (or (/= in-cnt 1) (/= out-cnt 2))
         +fs-einval+
         (let ((dir-pa (ipc-vec-ptr vec-pa 0)))
           (declare (type u32 dir-pa))
           (if (= dir-pa 0)
               +fs-einval+
               (let* ((dir-len (nand-load-path-a dir-pa))
                      (slot (nand-find-a)))
                 (declare (type u32 dir-len slot))
                 (if (= slot #xFFFFFFFF)
                     +fs-enoent+
                     (let ((blocks 0) (inodes 0)
                           (blk-pa (ipc-vec-ptr vec-pa in-cnt))
                           (blk-len (ipc-vec-len vec-pa in-cnt))
                           (ino-pa (ipc-vec-ptr vec-pa (+ in-cnt 1)))
                           (ino-len (ipc-vec-len vec-pa (+ in-cnt 1))))
                       (declare (type u32 blocks inodes blk-pa blk-len ino-pa ino-len))
                       (if (or (= blk-pa 0) (< blk-len 4) (= ino-pa 0) (< ino-len 4))
                           +fs-einval+
                           (progn
                             (dotimes (i +nand-max-entries+)
                               (when (and (/= (aref *nand-kind* i) +nand-kind-free+)
                                          (or (= i slot) (/= (nand-under-dir-a i dir-len) 0)))
                                 (setq inodes (+ inodes 1))
                                 (when (= (aref *nand-kind* i) +nand-kind-file+)
                                   (let ((sz (aref *nand-size* i)))
                                     (declare (type u32 sz))
                                     (when (> sz 0)
                                       (setq blocks (+ blocks (ash (+ sz #x3FFF) -14))))))))
                             (gc-write32 blk-pa blocks)
                             (gc-write32 ino-pa inodes)
                             0)))))))))
    (t +fs-einval+)))
