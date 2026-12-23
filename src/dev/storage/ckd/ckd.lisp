;;;; ckd.lisp - a CKD DASD's units: their media, orientation on the track, sense bytes and the track's fields.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The disks of a count-key-data control unit, each over a Hercules CKD
;;;; image (src/lib/cckd.lisp) as a medium of src/dev/storage/blk, a block a
;;;; track: what is written goes to the medium's overlay (by default its
;;;; file, the image's name and ".xov"; --hdX-rw writes a raw image in place;
;;;; docs/run.md "Disks"), a whole track at the end of each command that
;;;; wrote it. A unit holds its current track in a buffer in the flat space.
;;;;
;;;; The behaviour is Hercules' ([HYPERION] ckddasd.c), written again: its
;;;; orientation (after the index, a count, a key, a data area, the end of
;;;; the track), the index marker, the multitrack advance, the sense bytes
;;;; (ckd_build_sense). The commands are in ccw.lisp. The S/370 channel
;;;; ([S370POP] chapter 12, "Input/Output Operations") is the machine's:
;;;; it calls CKD-START at each channel program and CKD-CCW at each command,
;;;; and moves the data between main storage and *CKD-BUF* (tab.lisp).

(in-package :dev.storage.ckd)

(defconstant +ckd-units+ 32)

;; the unit status byte ([S370POP] 13-6, "Unit Status")
(defconstant +st-sm+ #x40)              ; status modifier
(defconstant +st-ce+ #x08)              ; channel end
(defconstant +st-de+ #x04)              ; device end
(defconstant +st-uc+ #x02)              ; unit check
(defconstant +st-ux+ #x01)              ; unit exception
(defconstant +ok+ #x0C)                 ; channel end and device end
(defconstant +check+ #x0E)              ; and unit check

;; sense bytes 0 and 1 (Hercules esa390.h)
(defconstant +s0-cr+ #x80)              ; command reject
(defconstant +s0-ir+ #x40)              ; intervention required
(defconstant +s0-ec+ #x10)              ; equipment check
(defconstant +s1-itf+ #x40)             ; invalid track format
(defconstant +s1-eoc+ #x20)             ; end of cylinder
(defconstant +s1-nrf+ #x08)             ; no record found
(defconstant +s1-fp+ #x04)              ; file protected
(defconstant +s1-wri+ #x02)             ; write inhibited

;; the orientation (ckddasd.c CKDORIENT_)
(defconstant +or-index+ 1)              ; after the home address
(defconstant +or-count+ 2)              ; after a count
(defconstant +or-key+ 3)                ; after a key
(defconstant +or-data+ 4)               ; after a data area
(defconstant +or-eot+ 5)                ; at the end of the track

;; the file mask (ckddasd.c CKDMASK_)
(defconstant +fm-wrctl+ #xC0)           ; the write control: 00h no HA/R0 write, 40h no write, 80h update, C0h all
(defconstant +fm-inhwrt+ #x40)
(defconstant +fm-allwrt+ #xC0)
(defconstant +fm-resv+ #x20)
(defconstant +fm-skctl+ #x18)           ; the seek control: 00h all, 08h cylinder and head, 10h head, 18h none
(defconstant +fm-cylhd+ #x08)
(defconstant +fm-inhsmt+ #x18)
(defconstant +fm-aauth+ #x06)
(defconstant +fm-dsf+ #x02)
(defconstant +fm-diag+ #x04)

;; a channel program's flags, a bit each (ckddasd.c: ckdseek, ckdrecal, ckdrdipl, ckdsetfm, ckdxtdef, ckdxmark,
;; ckdhaeq, ckdideq, ckdkyeq, ckdwckd, ckdwrha)
(defconstant +f-seek+ 0)                ; a Seek ran
(defconstant +f-recal+ 1)               ; a Recalibrate ran
(defconstant +f-rdipl+ 2)               ; a Read IPL ran
(defconstant +f-setfm+ 3)               ; a Set File Mask ran
(defconstant +f-xtdef+ 4)               ; no Set File Mask any more (a Read IPL)
(defconstant +f-xmark+ 5)               ; the index was passed
(defconstant +f-haeq+ 6)                ; a Search HA Equal matched all 4 bytes
(defconstant +f-ideq+ 7)                ; a Search ID Equal matched all 5 bytes
(defconstant +f-kyeq+ 8)                ; a Search Key Equal matched the whole key
(defconstant +f-wckd+ 9)                ; a Write R0 or Write CKD ran
(defconstant +f-wrha+ 10)               ; a Write HA ran

(defconstant +no-track+ #xFFFFFFFF)

;; the refusals, said once (DEV-REFUSE)
(defconstant +rf-eckd+ 0)
(defconstant +rf-overflow+ 1)
(defconstant +rf-space+ 2)
(defconstant +rf-diag+ 3)
(defconstant +rf-subsys+ 4)
(defconstant +rf-big+ 5)

(defmacro define-ckd-control-unit ()
  "the control unit: per unit, its numbers in arrays of +CKD-UNITS+ and its medium in a slot of its own"
  (flet ((arr (name) `(,name (make-array 32 :element-type 'u32 :initial-element 0) :type (simple-array u32 (32)))))
    `(progn
       (defstruct (ckdcu (:include dev) (:conc-name cu-))
         ,@(mapcar #'arr '(img row cyls heads trksz devnum buf trk cyl head rec kl dl orient off flags fmask lcount
                           prev avail dirty))
         (sense (make-array 1024 :element-type 'u8 :initial-element 0) :type (simple-array u8 (1024)))
         ,@(loop for i below 32 collect `(,(intern (format nil "M~D" i) :dev.storage.ckd) (make-blk) :type blk))))))

(defmacro define-ckd-media ()
  "MED: unit U's medium, the slot of its own"
  `(defun med (u)
     "unit U's medium"
     (declare (type u32 u))
     (case u
       ,@(loop for i from 1 below 32
               collect `(,i (,(intern (format nil "CU-M~D" i) :dev.storage.ckd) *ckd*)))
       (t (cu-m0 *ckd*)))))

(define-ckd-control-unit)
(declaim (type ckdcu *ckd*) (type u32 *res* *kpos*) (type u8 *took*))
(defparameter *ckd*                     ; the control unit and its units
  (make-ckdcu :trk (make-array 32 :element-type 'u32 :initial-element #xFFFFFFFF)))
(defparameter *res* 0)                  ; the residual count of the command
(defparameter *took* 0)                 ; 1 when the command gave or took data (TAKE)
(defparameter *kpos* 0)                 ; the flat address of the key READ-KEY passed
(define-ckd-media)

(defmacro uf (field u)
  "unit U's FIELD (a place)"
  `(aref (,(intern (format nil "CU-~A" (symbol-name field)) :dev.storage.ckd) *ckd*) ,u))

(defun flag (u bit) (declare (type u32 u bit)) (logbitp bit (uf flags u)))
(defun flag-set (u bit) (declare (type u32 u bit)) (setf (uf flags u) (logior (uf flags u) (ash 1 bit))) nil)
(defun flag-clear (u bit)
  (declare (type u32 u bit))
  (setf (uf flags u) (logand (uf flags u) (logxor #xFFFFFFFF (ash 1 bit))))
  nil)

(defun devt (u) "unit U's type, 3350h" (declare (type u32 u)) (dv (uf row u) +dv-type+))
(defun cu-of (u) "unit U's control unit's row" (declare (type u32 u)) (dv (uf row u) +dv-cu+))
(defun trk-of (u cyl head) (declare (type u32 u cyl head)) (+ (* cyl (uf heads u)) head))
(defun tb (u off) "the flat address of byte OFF of unit U's track" (declare (type u32 u off)) (+ (uf buf u) off))

(defun take (count size)
  "a command that gives SIZE bytes, its CCW COUNT: the residual"
  (declare (type u32 count size))
  (setq *res* (- count (min count size)) *took* 1)
  nil)

;;; ---- the sense bytes (ckddasd.c ckd_build_sense) -----------------------------------------------

(defun sense-put (u i v) (declare (type u32 u i v)) (setf (aref (cu-sense *ckd*) (+ (* u 32) i)) (logand v #xFF)) nil)
(defun sense-get (u i) (declare (type u32 u i)) (aref (cu-sense *ckd*) (+ (* u 32) (logand i 31))))

(defun build-sense (u s0 s1 s2 fmt msg)
  "unit U's 32 sense bytes: S0 to S2 as given, the device's address and the cylinder and head as its type gives them,
   the format and message in byte 7, the 24-byte compatibility bit, the cylinder and head again in bytes 29-31"
  (declare (type u32 u s0 s1 s2 fmt msg))
  (let ((t0 (devt u)) (n (uf devnum u)) (cyl (uf cyl u)) (head (uf head u)))
    (declare (type u32 t0 n cyl head))
    (dotimes (i 32) (sense-put u i 0))
    (sense-put u 0 s0) (sense-put u 1 s1) (sense-put u 2 s2)
    (case t0
      (#x2314 (sense-put u 3 (logior (ash (logand s1 #x20) -3) #x40)))     ; online, end of cylinder
      (#x3330 (sense-put u 4 (logior (logand n 7) (ash (logxor (logand n 7) 7) 3))))   ; drive A 38h ... H 07h
      (#x3340 (sense-put u 2 (logior s2 #x80 (dv (uf row u) +dv-model+)))  ; RPS and the model
              (sense-put u 4 (floor #x80 (ash 1 (logand n 7)))))         ; drive A 80h ... H 01h
      (#x3350 (sense-put u 4 (floor #x80 (ash 1 (logand n 7)))))
      (#x3375 (sense-put u 4 (logand n 7)))
      (#x3380 (sense-put u 4 (logand n 15))))
    (cond ((> (uf cyls u) 4095) (sense-put u 5 #xFF) (sense-put u 6 #xFF))
          ((/= t0 #x2314)
           (sense-put u 5 (logand cyl #xFF))
           (sense-put u 6 (logior (ash (ash cyl -8)
                                       (case t0 (#x3330 (if (= (dv (uf row u) +dv-model+) 1) 6 5))
                                         ((#x3340 #x3350) 5) (#x3375 6) (t 4)))
                                  (logand head #x1F)))))
    (sense-put u 7 (logior (ash fmt 4) (logand msg 15)))
    (sense-put u 27 #x80)
    (sense-put u 29 (ash cyl -8)) (sense-put u 30 cyl) (sense-put u 31 head))
  nil)

(defun reject (u msg)
  "command reject, format 0 and message MSG (1 not available, 2 the sequence, 3 the count, 4 the parameter)"
  (declare (type u32 u msg))
  (build-sense u +s0-cr+ 0 0 0 msg)
  +check+)

(defun check1 (u s1)
  "unit check with sense byte 1 S1 (no record found, end of cylinder, file protected, invalid track format)"
  (declare (type u32 u s1))
  (build-sense u 0 s1 0 0 0)
  +check+)

(defun equipment (u)
  "unit check with equipment check, format 1"
  (declare (type u32 u))
  (build-sense u +s0-ec+ 0 0 1 0)
  +check+)

;;; ---- the track and its fields ------------------------------------------------------------------

(defun track-load (u trk)
  "unit U's buffer holds track TRK -> 0, or the status of an equipment check when the image does not give it"
  (declare (type u32 u trk))
  (if (= (uf trk u) trk)
      0
      (if (= (blk-read (med u) trk (uf buf u)) 1)
          (progn (setf (uf trk u) trk) 0)
          (progn (setf (uf trk u) +no-track+) (equipment u)))))

(defun seek (u cyl head)
  "unit U at CYL and HEAD, after its home address (ckd_seek) -> 0, or a unit check's status"
  (declare (type u32 u cyl head))
  (if (or (>= cyl (uf cyls u)) (>= head (uf heads u)))
      (reject u 4)
      (let ((s (track-load u (trk-of u cyl head))))
        (declare (type u32 s))
        (when (= s 0)
          (setf (uf cyl u) cyl (uf head u) head (uf rec u) 0 (uf kl u) 0 (uf dl u) 0
                (uf orient u) +or-index+ (uf off u) 5))
        s)))

(defun mt-advance (u)
  "a multitrack command at the end of unit U's track: the next track, or end of cylinder at its last head outside a
   Read IPL's domain, or file protected when the file mask forbids it or the disk ends (mt_advance) -> 0 or a status"
  (declare (type u32 u))
  (cond ((and (= (uf lcount u) 0) (= (logand (uf fmask u) +fm-skctl+) +fm-inhsmt+)) (check1 u +s1-fp+))
        ((and (= (uf lcount u) 0) (>= (+ (uf head u) 1) (uf heads u))) (check1 u +s1-eoc+))
        (t (let ((cyl (uf cyl u)) (head (+ (uf head u) 1)))
             (declare (type u32 cyl head))
             (when (>= head (uf heads u)) (setq head 0 cyl (+ cyl 1)))
             (if (>= cyl (uf cyls u)) (check1 u +s1-fp+) (seek u cyl head))))))

(defun skip-record (u)
  "unit U past the key and data of the record whose count or key it is at"
  (declare (type u32 u))
  (cond ((= (uf orient u) +or-count+) (setf (uf off u) (+ (uf off u) (uf kl u) (uf dl u))))
        ((= (uf orient u) +or-key+) (setf (uf off u) (+ (uf off u) (uf dl u)))))
  nil)

(defun eot-p (u at)
  "the count at byte AT of unit U's track is the end of the track (eight FFh)"
  (declare (type u32 u at))
  (let ((all 1))
    (declare (type u32 all))
    (dotimes (i 8) (unless (= (mem-read 8 (tb u (+ at i))) #xFF) (setq all 0)))
    (= all 1)))

(defun search-code-p (code)
  "CODE is a Search ID or a Search Key, multitrack or not"
  (declare (type u32 code))
  (let ((c (logand code #x7F)))
    (declare (type u32 c))
    (or (= c #x31) (= c #x51) (= c #x71) (= c #x29) (= c #x49) (= c #x69))))

(defun read-count (u code)
  "unit U at the next count field for command CODE (ckd_read_count): R0 passed except for Read R0 and the Search IDs;
   at the end of the track, a multitrack command goes on at the next track, another starts the track again and sets
   the index marker, and the second end of the track in the channel program is no record found; Read Multiple CKD
   stops at it (orientation +OR-EOT+). The count is the 8 bytes before the offset -> 0 or a status"
  (declare (type u32 u code))
  (let ((skip-r0 (not (or (= (logand code #x7F) #x16) (= (logand code #x7F) #x31) (= (logand code #x7F) #x51)
                          (= (logand code #x7F) #x71))))
        (mt (logbitp 7 code)) (s 0))
    (declare (type u32 s))
    ;; the track the unit is at, read again after a state or at a new channel program
    (unless (= (uf trk u) (trk-of u (uf cyl u) (uf head u)))
      (setq s (seek u (uf cyl u) (uf head u)))
      (unless (= s 0) (return-from read-count s)))
    (when (= (uf orient u) +or-eot+)
      (setq s (mt-advance u))
      (unless (= s 0) (return-from read-count s)))
    (loop
      (skip-record u)
      (when (>= (+ (uf off u) 8) (uf trksz u)) (return-from read-count (equipment u)))
      (let ((at (uf off u)))
        (declare (type u32 at))
        (setf (uf off u) (+ at 8) (uf rec u) (mem-read 8 (tb u (+ at 4))) (uf orient u) +or-count+
              (uf kl u) (mem-read 8 (tb u (+ at 5))) (uf dl u) (mem-read 16 (tb u (+ at 6)) :be))
        (let ((c0 (mem-read 8 (tb u at))))
          (declare (type u32 c0))
          ;; a track overflow record: bit 0 of the cylinder of a disk of fewer than 32768 cylinders
          (when (and (< (uf cyls u) 32768) (/= c0 #xFF) (logbitp 7 c0))
            (dev-refuse *ckd* +rf-overflow+ "ckd: a track overflow record (bit 0 of its count's cylinder set) is not"
                        " described: an equipment check")
            (return-from read-count (equipment u))))
        (unless (and skip-r0 (= (uf rec u) 0))
          (unless (eot-p u at) (return-from read-count 0))
          (setf (uf orient u) +or-eot+)
          (when (= code #x5E) (return-from read-count 0))
          (when (and (flag u +f-xmark+)
                     (not (and (= (uf lcount u) 0)
                               (or (and (= (logand code 3) 2) mt) (= code #xA9) (= code #xC9) (= code #xE9)))))
            (return-from read-count (check1 u +s1-nrf+)))
          (if mt
              (progn (setq s (mt-advance u))
                     (unless (= s 0) (return-from read-count s))
                     (unless (search-code-p code) (flag-set u +f-xmark+)))
              (progn (setq s (seek u (uf cyl u) (uf head u)))
                     (unless (= s 0) (return-from read-count s))
                     (flag-set u +f-xmark+))))))))

(defun read-key (u code)
  "unit U past the key of its record (ckd_read_key), the count read first when it is not at one; *KPOS* the key's
   flat address -> 0 or a status"
  (declare (type u32 u code))
  (unless (= (uf orient u) +or-count+)
    (let ((s (read-count u code))) (declare (type u32 s)) (unless (= s 0) (return-from read-key s))))
  (when (and (> (uf kl u) 0) (< (- (uf trksz u) (uf off u)) (uf kl u))) (return-from read-key (equipment u)))
  (setq *kpos* (tb u (uf off u)))
  (setf (uf off u) (+ (uf off u) (uf kl u)) (uf orient u) +or-key+)
  0)

(defun read-data (u code dst)
  "unit U's data area to *CKD-BUF* from DST (ckd_read_data), the count read first when it is not at a count or key
   -> 0 or a status"
  (declare (type u32 u code dst))
  (unless (or (= (uf orient u) +or-count+) (= (uf orient u) +or-key+))
    (let ((s (read-count u code))) (declare (type u32 s)) (unless (= s 0) (return-from read-data s))))
  (when (= (uf orient u) +or-count+) (setf (uf off u) (+ (uf off u) (uf kl u))))
  (when (and (> (uf dl u) 0) (>= (+ (uf off u) (uf dl u)) (uf trksz u))) (return-from read-data (equipment u)))
  (dotimes (i (uf dl u)) (put8 (+ dst i) (mem-read 8 (tb u (+ (uf off u) i)))))
  (setf (uf off u) (+ (uf off u) (uf dl u)) (uf orient u) +or-data+)
  0)

(defun count-out (u dst)
  "the count unit U is at to *CKD-BUF* from DST, its track overflow bit clear on a disk of fewer than 32768 cylinders"
  (declare (type u32 u dst))
  (let ((at (- (uf off u) 8)))
    (declare (type u32 at))
    (dotimes (i 8) (put8 (+ dst i) (mem-read 8 (tb u (+ at i)))))
    (when (< (uf cyls u) 32768) (put8 dst (logand (get8 dst) #x7F))))
  nil)

;;; ---- writes: the track in the buffer, to the medium at the command's end -------------------------

(defun track-put (u off src n)
  "N bytes of *CKD-BUF* from SRC (zeros from SRC 65536 on) at byte OFF of unit U's track (ckd_dasd_update_track):
   write inhibited when its medium takes no writes, invalid track format past the track -> 0 or a status"
  (declare (type u32 u off src n))
  (cond ((not (blk-writable-p (med u))) (build-sense u +s0-ec+ +s1-wri+ 0 1 0) +check+)
        ((> (+ off n) (uf trksz u)) (check1 u +s1-itf+))
        (t (dotimes (i n) (mem-write 8 (tb u (+ off i)) (get8 (+ src i))))
           (setf (uf dirty u) 1)
           0)))

(defun eot-put (u off)
  "the end of the track at byte OFF of unit U's track -> 0 or a status"
  (declare (type u32 u off))
  (cond ((not (blk-writable-p (med u))) (build-sense u +s0-ec+ +s1-wri+ 0 1 0) +check+)
        ((> (+ off 8) (uf trksz u)) (check1 u +s1-itf+))
        (t (dotimes (i 8) (mem-write 8 (tb u (+ off i)) #xFF)) (setf (uf dirty u) 1) 0)))

(defun flush (u)
  "unit U's track, written by the command, to its medium"
  (declare (type u32 u))
  (when (and (= (uf dirty u) 1) (/= (uf trk u) +no-track+))
    (blk-write (med u) (uf trk u) (uf buf u)))
  (setf (uf dirty u) 0)
  nil)

(defun pad (from to)
  "*CKD-BUF* zero from FROM to TO: what the channel did not give a write"
  (declare (type u32 from to))
  (when (< from to) (buf-fill from (- to from) 0))
  nil)

(defun write-ckd (u len)
  "a record of the count, key and data in the LEN bytes of *CKD-BUF* after the record unit U is at, then the end of
   the track (ckd_write_ckd) -> 0 or a status"
  (declare (type u32 u len))
  (skip-record u)
  (pad len 8)
  (let* ((rec (get8 4)) (kl (get8 5)) (dl (logior (ash (get8 6) 8) (get8 7))) (n (+ 8 kl dl)) (s 0))
    (declare (type u32 rec kl dl n s))
    (when (>= (+ (uf off u) n 8) (uf trksz u)) (return-from write-ckd (check1 u +s1-itf+)))
    (pad (max len 8) n)
    (setq s (track-put u (uf off u) 0 n))
    (unless (= s 0) (return-from write-ckd s))
    (setf (uf off u) (+ (uf off u) n))
    (setq s (eot-put u (uf off u)))
    (unless (= s 0) (return-from write-ckd s))
    (setf (uf rec u) rec (uf kl u) kl (uf dl u) dl (uf orient u) +or-data+)
    0))

(defun write-kd (u len)
  "the key and data of the record whose count unit U is at, from the LEN bytes of *CKD-BUF* (ckd_write_kd)"
  (declare (type u32 u len))
  (unless (= (uf orient u) +or-count+) (return-from write-kd (reject u 2)))
  (let ((n (+ (uf kl u) (uf dl u))) (s 0))
    (declare (type u32 n s))
    (pad len n)
    (setq s (track-put u (uf off u) 0 n))
    (unless (= s 0) (return-from write-kd s))
    (setf (uf off u) (+ (uf off u) n) (uf orient u) +or-data+)
    0))

(defun write-data (u len)
  "the data of the record whose count or key unit U is at, from the LEN bytes of *CKD-BUF* (ckd_write_data)"
  (declare (type u32 u len))
  (unless (or (= (uf orient u) +or-count+) (= (uf orient u) +or-key+)) (return-from write-data (reject u 2)))
  (when (= (uf orient u) +or-count+) (setf (uf off u) (+ (uf off u) (uf kl u))))
  (pad len (uf dl u))
  (let ((s (track-put u (uf off u) 0 (uf dl u))))
    (declare (type u32 s))
    (unless (= s 0) (return-from write-data s))
    (setf (uf off u) (+ (uf off u) (uf dl u)) (uf orient u) +or-data+)
    0))

(defun erase (u len)
  "the end of the track after the record unit U is at, if the record in *CKD-BUF*'s LEN bytes fits there (ckd_erase)
   -> 0 or a status; *RES* from that record's size"
  (declare (type u32 u len))
  (skip-record u)
  (pad len 8)
  (let ((n (+ 8 (get8 5) (logior (ash (get8 6) 8) (get8 7)))) (s 0))
    (declare (type u32 n s))
    (when (>= (+ (uf off u) n 8) (uf trksz u)) (return-from erase (check1 u +s1-itf+)))
    (setq s (eot-put u (uf off u)))
    (unless (= s 0) (return-from erase s))
    (setf (uf orient u) +or-data+)
    (take len n)
    0))

;;; ---- a unit's medium (as src/dev/storage/ata attaches a disk) ------------------------------------

(defun ckd-attach (u path len)
  "unit U over the Hercules CKD image named by the LEN bytes at flat PATH -> 1; 0 when it cannot be opened or is
   refused (said): no device at U then. Its writes are refused until CKD-SET-OVERLAY gives it an overlay"
  (declare (type u32 u path len))
  (if (>= u +ckd-units+)
      0
      (let ((m (med u)))
        (blk-set-overlay m 0)
        (setf (blk-written m) 0)
        (let ((k (blk-open-ckd m path len)))
          (declare (type u32 k))
          (if (= k 0)
              (progn (setf (uf img u) 0) 0)
              (let ((i (- k 1)))
                (declare (type u32 i))
                (when (= (uf buf u) 0) (setf (uf buf u) (stage-alloc #x10000)))
                (setf (uf img u) k (uf cyls u) (cckd-cyls i) (uf heads u) (cckd-heads i) (uf trksz u) (cckd-trksize i)
                      (uf row u) (dv-lookup (cckd-devtype i) (cckd-cyls i)) (uf trk u) +no-track+
                      (uf cyl u) 0 (uf head u) 0 (uf orient u) +or-index+ (uf off u) 5 (uf flags u) 0
                      (uf fmask u) 0 (uf lcount u) 0 (uf prev u) 0 (uf dirty u) 0)
                (dotimes (j 32) (sense-put u j 0))
                (if (= (uf buf u) 0) (progn (setf (uf img u) 0) 0) 1)))))))

(defun ckd-set-overlay (u base)
  "the write overlay of unit U at BASE in the wide space (sparse: nothing taken until written); 0: writes refused"
  (declare (type u32 u) (type u64 base))
  (when (< u +ckd-units+)
    (if (> (blk-bytes (med u)) +blk-overlay-max+)
        (dev-refuse *ckd* +rf-big+ "ckd: a disk over 128 GiB takes no write overlay: its writes are refused")
        (blk-set-overlay (med u) base)))
  nil)

(defun ckd-store (u k path len rw)
  "where the writes of unit U go, after CKD-SET-OVERLAY: disk K (--hda 0) over the image named by the LEN bytes at
   flat PATH; RW 1 (--hdX-rw) in place, refused for a compressed image, else its overlay's file (src/dev/storage/blk)
   -> BLK-STORE's answer"
  (declare (type u32 u k path len rw))
  (blk-disk-store (med u) k path len rw))

(defun ckd-present-p (u) (declare (type u32 u)) (and (< u +ckd-units+) (/= (uf img u) 0)))
(defun ckd-devtype (u)
  "unit U's device type (3350h), 0 for none"
  (declare (type u32 u))
  (if (ckd-present-p u) (devt u) 0))

(defun ckd-model (u)
  "unit U's model byte (Sense ID byte 6)"
  (declare (type u32 u))
  (if (ckd-present-p u) (dv (uf row u) +dv-model+) 0))

(defun ckd-cyls (u) (declare (type u32 u)) (if (ckd-present-p u) (uf cyls u) 0))
(defun ckd-heads (u) (declare (type u32 u)) (if (ckd-present-p u) (uf heads u) 0))
(defun ckd-sense-byte (u i)
  "byte I of unit U's sense"
  (declare (type u32 u i))
  (if (< u +ckd-units+) (sense-get u i) 0))

(defun ckd-avail (u) "the bytes the last read or sense command of unit U put in *CKD-BUF*" (declare (type u32 u))
  (if (< u +ckd-units+) (uf avail u) 0))
(defun ckd-written (u) "the tracks unit U has written to its overlay" (declare (type u32 u)) (blk-written (med u)))

(defun ckd-set-devnum (u devnum)
  "unit U's device address, which its sense byte 4 names for a 3330, 3340, 3350, 3375 and 3380"
  (declare (type u32 u devnum))
  (when (< u +ckd-units+) (setf (uf devnum u) devnum))
  nil)

(defun ckd-forget ()
  "after a save state is loaded: each unit reads its track again from its medium"
  (dotimes (u +ckd-units+) (setf (uf trk u) +no-track+ (uf dirty u) 0))
  nil)
