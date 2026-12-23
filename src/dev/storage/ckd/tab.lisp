;;;; tab.lisp - the DASDs and control units of the CKD device: geometry, Sense ID and Read Device Characteristics.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The facts are Hercules' tables alone ([HYPERION] dasdtab.c: ckdtab,
;;;; ckdcutab, dasd_lookup, dasd_build_ckd_devid, dasd_build_ckd_devchar);
;;;; the IBM references they come from were not at hand. Only the device
;;;; types an image names (src/lib/cckd.lisp) are here, each with the
;;;; control unit Hercules gives it by default: the 2314 its own, the 3330,
;;;; 3340 and 3350 a 3830, the 3375 and 3380 a 3880, the 3390 a 2107.
;;;;
;;;; A device is the first row of its type whose cylinders and alternate
;;;; cylinders hold the image's cylinders (dasd_lookup); the rows that
;;;; Hercules repeats under other names with the same numbers are left out,
;;;; for the first of them is the one found.

(in-package :dev.storage.ckd)

;;; ---- the data buffer the channel shares (CKD-CCW) -----------------------------------------------

;; For a write command the channel puts its COUNT bytes here before CKD-CCW; for a read or sense command the device
;; puts the whole field here (CKD-AVAIL bytes) and the channel stores COUNT minus the residual of them.
(declaim (type (simple-array u8 (65536)) *ckd-buf*))
(defparameter *ckd-buf* (make-array 65536 :element-type 'u8 :initial-element 0))

(defun buf-fill (at n v)
  (declare (type u32 at n v))
  (dotimes (i n) (when (< (+ at i) 65536) (setf (aref *ckd-buf* (+ at i)) v)))
  nil)
(defun put8 (at v) (declare (type u32 at v)) (when (< at 65536) (setf (aref *ckd-buf* at) (logand v #xFF))) nil)
(defun put16 (at v) (declare (type u32 at v)) (put8 at (ash v -8)) (put8 (+ at 1) v))
(defun put32 (at v) (declare (type u32 at v)) (put16 at (ash v -16)) (put16 (+ at 2) (logand v #xFFFF)))
(defun get8 (at) (declare (type u32 at)) (if (< at 65536) (aref *ckd-buf* at) 0))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defmacro define-rows (name count width &rest rows)
    "the table NAME of ROWS, each WIDTH u32s, flat; COUNT its rows"
    (dolist (r rows)
      (unless (= (length r) width) (error "~S: a row of ~D numbers, not ~D: ~S" name (length r) width r)))
    `(progn (defconstant ,count ,(length rows))
            (declaim (type (simple-array u32 (,(* width (length rows)))) ,name))
            (defparameter ,name (make-array ,(* width (length rows)) :element-type 'u32
                                            :initial-contents ',(apply #'append rows))))))

;;; The devices (ckdtab). A row: the type, model, type code (RDC byte 11), cylinders, alternate cylinders, heads, R0's
;;; largest size, the home address's and R0's overhead, the track length (RDC), sectors (0: no rotational position
;;; sensing), the RPS factor, the track capacity formula (1 or 2; 0 for the older ones' formulas -1 and -2, which RDC
;;; does not give), its factors F1 to F6, and the control unit's row in *CU-ROWS*.
(defconstant +dv-width+ 19)
(define-rows *dv-rows* +dv-count+ 19
  ;; type   mod  code cyls  alt hd  r0    har0 len   sect rps     fm f1  f2  f3   f4   f5  f6 cu
  (#x2314 #x00 #x00   200 3 20     0    0  7294   0 #x0000 0 45 101 2137 2048   0 0 0)
  (#x2314 #x00 #x00 65535 0 20     0    0  7294   0 #x0000 0 45 101 2137 2048   0 0 0)
  (#x3330 #x01 #x00   404 7 19 13165  135 13165 128 #x0000 0 56 135    0    0   0 0 1)
  (#x3330 #x11 #x00   808 7 19 13165  135 13165 128 #x0000 0 56 135    0    0   0 0 1)
  (#x3330 #x11 #x00 65535 0 19 13165  135 13165 128 #x0000 0 56 135    0    0   0 0 1)
  (#x3340 #x01 #x00   348 1 12  8535  167  8535  64 #x0000 0 75 167    0    0   0 0 1)
  (#x3340 #x02 #x00   696 2 12  8535  167  8535  64 #x0000 0 75 167    0    0   0 0 1)
  (#x3340 #x02 #x00 65535 0 12  8535  167  8535  64 #x0000 0 75 167    0    0   0 0 1)
  (#x3350 #x00 #x00   555 5 30 19254  185 19254 128 #x0000 0 82 185    0    0   0 0 1)
  (#x3350 #x00 #x00 65535 0 30 19254  185 19254 128 #x0000 0 82 185    0    0   0 0 1)
  (#x3375 #x02 #x0E   959 3 12 36000  832 36000 196 #x5007 1 32 384  160    0   0 0 2)
  (#x3375 #x02 #x0E 65535 0 12 36000  832 36000 196 #x5007 1 32 384  160    0   0 0 2)
  (#x3380 #x02 #x0E   885 1 15 47988 1088 47968 222 #x5007 1 32 492  236    0   0 0 2)
  (#x3380 #x0A #x0E  1770 2 15 47988 1088 47968 222 #x5007 1 32 492  236    0   0 0 2)
  (#x3380 #x1E #x0E  2655 3 15 47988 1088 47968 222 #x5007 1 32 492  236    0   0 0 2)
  (#x3380 #x1E #x0E  3339 3 15 47988 1088 47968 222 #x5007 1 32 492  236    0   0 0 2)
  (#x3380 #x1E #x0E  3993 3 15 47988 1088 47968 222 #x5007 1 32 492  236    0   0 0 2)
  (#x3380 #x1E #x0E 65535 0 15 47988 1088 47968 222 #x5007 1 32 492  236    0   0 0 2)
  (#x3390 #x02 #x26  1113 1 15 57326 1428 58786 224 #x7708 2 34  19    9    6 116 6 3)
  (#x3390 #x06 #x27  2226 1 15 57326 1428 58786 224 #x7708 2 34  19    9    6 116 6 3)
  (#x3390 #x0A #x24  3339 1 15 57326 1428 58786 224 #x7708 2 34  19    9    6 116 6 3)
  (#x3390 #x0C #x32 10017 3 15 57326 1428 58786 224 #x7708 2 34  19    9    6 116 6 3)
  (#x3390 #x0C #x32 32760 3 15 57326 1428 58786 224 #x7708 2 34  19    9    6 116 6 3)
  (#x3390 #x0C #x32 65520 3 15 57326 1428 58786 224 #x7708 2 34  19    9    6 116 6 3)
  (#x3390 #x0C #x32 65535 0 15 57326 1428 58786 224 #x7708 2 34  19    9    6 116 6 3))

(defconstant +dv-type+ 0) (defconstant +dv-model+ 1) (defconstant +dv-code+ 2) (defconstant +dv-cyls+ 3)
(defconstant +dv-alt+ 4) (defconstant +dv-r0+ 6) (defconstant +dv-har0+ 7) (defconstant +dv-len+ 8)
(defconstant +dv-sectors+ 9) (defconstant +dv-rps+ 10) (defconstant +dv-formula+ 11) (defconstant +dv-f1+ 12)
(defconstant +dv-cu+ 18)

;;; The control units (ckdcutab). A row: the type, model, code, functions and features, type code, the features word
;;; (RDC bytes 6-9), the command information words 1 to 4 (Sense ID; the four later ones are 0 in every row used), and
;;; the sense bytes it gives (Sense).
(define-rows *cu-rows* +cu-count+ 10
  ;; type  model code feat tc  features     ciw1        ciw2        ciw3        ciw4      sense
  (#x2314 #x00 #x00 #x00 #x00 #x00000000 #x00000000 #x00000000 #x00000000 #x00000000) ; 6 sense bytes
  (#x3830 #x02 #x00 #x00 #x00 #x00000000 #x00000000 #x00000000 #x00000000 #x00000000) ; 24
  (#x3880 #x05 #x09 #x00 #x00 #x80000000 #x00000000 #x00000000 #x00000000 #x00000000) ; 24
  (#x2107 #xE8 #x1F #x48 #x00 #x528010B7 #x40FA0100 #x41270004 #x423E01A0 #x433E0008)) ; 32
(declaim (type (simple-array u32 (4)) *cu-sense*))
(defparameter *cu-sense* (make-array 4 :element-type 'u32 :initial-contents '(6 24 24 32)))

(defconstant +cu-2314+ 0) (defconstant +cu-3830+ 1) (defconstant +cu-3880+ 2) (defconstant +cu-2107+ 3)

(defun dv (row col) (declare (type u32 row col)) (aref *dv-rows* (+ (* row +dv-width+) col)))
(defun cu (row col) (declare (type u32 row col)) (aref *cu-rows* (+ (* row 10) col)))

(defun dv-lookup (type cyls)
  "the row of the device of TYPE (3350h) with CYLS cylinders: the first whose cylinders and alternate cylinders hold
   them (dasd_lookup); every type has a last row of 65535"
  (declare (type u32 type cyls))
  (let ((r 0))
    (declare (type u32 r))
    (loop while (and (< r +dv-count+)
                     (not (and (= (dv r +dv-type+) type) (<= cyls (+ (dv r +dv-cyls+) (dv r +dv-alt+))))))
          do (setq r (+ r 1)))
    (min r (- +dv-count+ 1))))

(defun devid-bytes (row)
  "the bytes of Sense ID of the device in ROW (dasd_build_ckd_devid): FFh, the control unit's type and model, the
   device's type and model, 0, then the command information words up to the last one not 0; 7 with none. 0 for the
   2314, which then rejects Sense ID: Hercules gives its 2311 and 2314 none unless told otherwise (LEGACYSENSEID)"
  (declare (type u32 row))
  (let ((c (dv row +dv-cu+)))
    (declare (type u32 c))
    (cond ((= (dv row +dv-type+) #x2314) 0)
          ((/= (cu c 9) 0) 24) ((/= (cu c 8) 0) 20) ((/= (cu c 7) 0) 16) ((/= (cu c 6) 0) 12)
          (t 7))))

(defun devid-byte (row i)
  "byte I of Sense ID of the device in ROW"
  (declare (type u32 row i))
  (let ((c (dv row +dv-cu+)))
    (declare (type u32 c))
    (case i
      (0 #xFF) (1 (ldb (byte 8 8) (cu c 0))) (2 (ldb (byte 8 0) (cu c 0))) (3 (cu c 1))
      (4 (ldb (byte 8 8) (dv row +dv-type+))) (5 (ldb (byte 8 0) (dv row +dv-type+))) (6 (dv row +dv-model+))
      (7 0)
      (t (if (< i 24) (ldb (byte 8 (* 8 (- 3 (logand i 3)))) (cu c (+ 6 (ash (- i 8) -2)))) 0)))))

(defun rdc-fill (row cyls dst)
  "the 64 bytes of Read Device Characteristics of the device in ROW with CYLS cylinders to *CKD-BUF* from DST
   (dasd_build_ckd_devchar); only a 3380 or a 3390 gives them"
  (declare (type u32 row cyls dst))
  (let* ((c (dv row +dv-cu+)) (alt (if (> cyls (dv row +dv-cyls+)) (- cyls (dv row +dv-cyls+)) 0))
         (prim (- cyls alt)) (fm (dv row +dv-formula+)))
    (declare (type u32 c alt prim fm))
    (buf-fill dst 64 0)
    (put16 dst (cu c 0)) (put8 (+ dst 2) (cu c 1)) (put16 (+ dst 3) (dv row +dv-type+))
    (put8 (+ dst 5) (dv row +dv-model+))
    ;; the features, and 24-byte sense for a 3380 on a 3990 (no row here pairs them)
    (put32 (+ dst 6) (logior (cu c 5) (if (and (= (cu c 0) #x3990) (= (dv row +dv-type+) #x3380)) 1 0)))
    (put8 (+ dst 10) #x20) (put8 (+ dst 11) (dv row +dv-code+))
    (put16 (+ dst 12) prim) (put16 (+ dst 14) (dv row 5)) (put8 (+ dst 16) (dv row +dv-sectors+))
    (put16 (+ dst 18) (dv row +dv-len+)) (put16 (+ dst 20) (dv row +dv-har0+))
    (cond ((= fm 1)
           (put8 (+ dst 22) 1) (put8 (+ dst 23) (dv row +dv-f1+)) (put16 (+ dst 24) (dv row (+ +dv-f1+ 1)))
           (put16 (+ dst 26) (dv row (+ +dv-f1+ 2))))
          ((= fm 2)
           (put8 (+ dst 22) 2)
           (dotimes (i 5) (put8 (+ dst 23 i) (dv row (+ +dv-f1+ i))))))
    (when (> alt 0)
      (put16 (+ dst 28) prim) (put16 (+ dst 30) (* alt (dv row 5))))
    (put8 (+ dst 40) (dv row +dv-code+)) (put8 (+ dst 41) (dv row +dv-code+)) (put8 (+ dst 42) (cu c 2))
    (put8 (+ dst 43) 2) (put16 (+ dst 44) (dv row +dv-r0+)) (put8 (+ dst 47) 1)
    (put8 (+ dst 48) (dv row (+ +dv-f1+ 5))) (put16 (+ dst 49) (dv row +dv-rps+))
    ;; bytes 51-53 are given only under a 3990-3 or -6, which no row has
    (put8 (+ dst 54) (cu c 3)) (put8 (+ dst 56) (cu c 4))
    (put8 (+ dst 57) #xFF)                     ; "no alternate tracks", as Hercules gives it for ICKDSF
    (put32 (+ dst 60) prim))
  64)
