;;;; rtcache.lisp - generic guest render-target cache, dirty-box sync, write-epoch tracking, and attachment query.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Host-agnostic render-target cache indexed by guest VA, extent, and host
;;;; format, with write-generation tracking, 2D dirty/loaded box tracking,
;;;; line write-epoch tracking, overlap invalidation, and active core:gfx
;;;; attachment detection.

(in-package :core)

(defmacro +rtcache-entries+ ()
  (getf (find-model 'build nil) :rt-targets 128))
(defmacro +rtcache-ht-cap+ ()
  (* 2 (getf (find-model 'build nil) :rt-targets 128)))
(defmacro +rtcache-ht-mask+ ()
  (- (* 2 (getf (find-model 'build nil) :rt-targets 128)) 1))
(defmacro +rtepoch-lines+ () 32768)
(defmacro +rtepoch-rows+ () 2048)

(defmacro define-rtcache-struct ()
  (let* ((n (getf (find-model 'build nil) :rt-targets 128))
         (ht (* 2 n))
         (boxes (* 4 n)))
    `(defstruct (rtcache (:conc-name rtc-))
       (address (make-array ,n :element-type '(unsigned-byte 64) :initial-element 0)
        :type (simple-array (unsigned-byte 64) (,n)))
       (width (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)
        :type (simple-array (unsigned-byte 32) (,n)))
       (height (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)
        :type (simple-array (unsigned-byte 32) (,n)))
       (host-fmt (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)
        :type (simple-array (unsigned-byte 32) (,n)))
       (guest-fmt (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)
        :type (simple-array (unsigned-byte 32) (,n)))
       (image (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)
        :type (simple-array (unsigned-byte 32) (,n)))
       (layout (make-array ,n :element-type '(unsigned-byte 8) :initial-element 0)
        :type (simple-array (unsigned-byte 8) (,n)))
       (pitch (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)
        :type (simple-array (unsigned-byte 32) (,n)))
       (tile-mode (make-array ,n :element-type '(unsigned-byte 8) :initial-element 0)
        :type (simple-array (unsigned-byte 8) (,n)))
       (span-bytes (make-array ,n :element-type '(unsigned-byte 64) :initial-element 0)
        :type (simple-array (unsigned-byte 64) (,n)))
       (depth-p (make-array ,n :element-type '(unsigned-byte 8) :initial-element 0)
        :type (simple-array (unsigned-byte 8) (,n)))
       (dirty (make-array ,n :element-type '(unsigned-byte 8) :initial-element 0)
        :type (simple-array (unsigned-byte 8) (,n)))
       (dirty-list (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)
        :type (simple-array (unsigned-byte 32) (,n)))
       (dirty-pos (make-array ,n :element-type '(unsigned-byte 32) :initial-element ,n)
        :type (simple-array (unsigned-byte 32) (,n)))
       (dirty-count 0 :type (unsigned-byte 32))
       (probe-steps 0 :type (unsigned-byte 64))
       (write-gen (make-array ,n :element-type '(unsigned-byte 64) :initial-element 0)
        :type (simple-array (unsigned-byte 64) (,n)))
       (load-box (make-array ,boxes :element-type '(signed-byte 32) :initial-element 0)
        :type (simple-array (signed-byte 32) (,boxes)))
       (dirty-box (make-array ,boxes :element-type '(signed-byte 32) :initial-element 0)
        :type (simple-array (signed-byte 32) (,boxes)))
       (addr-ht (make-array ,ht :element-type '(unsigned-byte 32) :initial-element ,n)
        :type (simple-array (unsigned-byte 32) (,ht)))
       (img-ht (make-array ,ht :element-type '(unsigned-byte 32) :initial-element ,n)
        :type (simple-array (unsigned-byte 32) (,ht)))
       (next 0 :type (unsigned-byte 32))
       (occupied 0 :type (unsigned-byte 32)))))
(define-rtcache-struct)

(declaim (type rtcache *rtcache*))
(defparameter *rtcache* (make-rtcache))

;;; ---- generic 2D half-open integer box ops -------------------------------------------------------

(defmacro rtbox-x0 (boxes b) `(aref ,boxes ,b))
(defmacro rtbox-y0 (boxes b) `(aref ,boxes (+ ,b 1)))
(defmacro rtbox-x1 (boxes b) `(aref ,boxes (+ ,b 2)))
(defmacro rtbox-y1 (boxes b) `(aref ,boxes (+ ,b 3)))

(defmacro rtbox-empty-p (boxes b)
  "1 when half-open box at offset B in BOXES is empty (x0 >= x1 or y0 >= y1), else 0."
  (let ((bx (gensym "BOXES")) (bb (gensym "B")))
    `(let ((,bx ,boxes) (,bb ,b))
       (if (or (>= (rtbox-x0 ,bx ,bb) (rtbox-x1 ,bx ,bb))
               (>= (rtbox-y0 ,bx ,bb) (rtbox-y1 ,bx ,bb)))
           1 0))))

(defmacro rtbox-set (boxes b x0 y0 x1 y1)
  "Set half-open box at offset B in BOXES to [X0, X1) x [Y0, Y1)."
  (let ((bx (gensym "BOXES")) (bb (gensym "B"))
        (vx0 (gensym "X0")) (vy0 (gensym "Y0")) (vx1 (gensym "X1")) (vy1 (gensym "Y1")))
    `(let ((,bx ,boxes) (,bb ,b) (,vx0 ,x0) (,vy0 ,y0) (,vx1 ,x1) (,vy1 ,y1))
       (setf (rtbox-x0 ,bx ,bb) ,vx0 (rtbox-y0 ,bx ,bb) ,vy0
             (rtbox-x1 ,bx ,bb) ,vx1 (rtbox-y1 ,bx ,bb) ,vy1)
       nil)))

(defmacro rtbox-clear (boxes b)
  "Clear half-open box at offset B in BOXES."
  `(rtbox-set ,boxes ,b 0 0 0 0))

(defmacro rtbox-copy (boxes to from)
  "Copy box FROM to TO inside BOXES."
  (let ((bx (gensym "BOXES")) (bt (gensym "TO")) (bf (gensym "FROM")))
    `(let ((,bx ,boxes) (,bt ,to) (,bf ,from))
       (rtbox-set ,bx ,bt (rtbox-x0 ,bx ,bf) (rtbox-y0 ,bx ,bf)
                  (rtbox-x1 ,bx ,bf) (rtbox-y1 ,bx ,bf)))))

(defmacro rtbox-union (boxes to b)
  "Grow box TO in BOXES to hold box B."
  (let ((bx (gensym "BOXES")) (bt (gensym "TO")) (bb (gensym "B")))
    `(let ((,bx ,boxes) (,bt ,to) (,bb ,b))
       (cond ((/= (rtbox-empty-p ,bx ,bb) 0) nil)
             ((/= (rtbox-empty-p ,bx ,bt) 0) (rtbox-copy ,bx ,bt ,bb))
             (t (rtbox-set ,bx ,bt
                           (min (rtbox-x0 ,bx ,bt) (rtbox-x0 ,bx ,bb))
                           (min (rtbox-y0 ,bx ,bt) (rtbox-y0 ,bx ,bb))
                           (max (rtbox-x1 ,bx ,bt) (rtbox-x1 ,bx ,bb))
                           (max (rtbox-y1 ,bx ,bt) (rtbox-y1 ,bx ,bb))))))))

(defmacro rtbox-and (boxes to b)
  "Intersect box TO in BOXES with box B."
  (let ((bx (gensym "BOXES")) (bt (gensym "TO")) (bb (gensym "B")))
    `(let ((,bx ,boxes) (,bt ,to) (,bb ,b))
       (rtbox-set ,bx ,bt
                  (max (rtbox-x0 ,bx ,bt) (rtbox-x0 ,bx ,bb))
                  (max (rtbox-y0 ,bx ,bt) (rtbox-y0 ,bx ,bb))
                  (min (rtbox-x1 ,bx ,bt) (rtbox-x1 ,bx ,bb))
                  (min (rtbox-y1 ,bx ,bt) (rtbox-y1 ,bx ,bb))))))

(defmacro rtbox-inside-p (boxes a b)
  "1 when box A is empty or completely inside box B in BOXES, else 0."
  (let ((bx (gensym "BOXES")) (ba (gensym "A")) (bb (gensym "B")))
    `(let ((,bx ,boxes) (,ba ,a) (,bb ,b))
       (if (or (/= (rtbox-empty-p ,bx ,ba) 0)
               (and (= (rtbox-empty-p ,bx ,bb) 0)
                    (>= (rtbox-x0 ,bx ,ba) (rtbox-x0 ,bx ,bb))
                    (>= (rtbox-y0 ,bx ,ba) (rtbox-y0 ,bx ,bb))
                    (<= (rtbox-x1 ,bx ,ba) (rtbox-x1 ,bx ,bb))
                    (<= (rtbox-y1 ,bx ,ba) (rtbox-y1 ,bx ,bb))))
           1 0))))

(defmacro rtbox-align-x (boxes to from align)
  "Copy box FROM to TO in BOXES with X0 rounded down and X1 rounded up to power-of-two ALIGN."
  (let ((bx (gensym "BOXES")) (bt (gensym "TO")) (bf (gensym "FROM")) (ma (gensym "MASK")))
    `(let* ((,bx ,boxes) (,bt ,to) (,bf ,from) (,ma (- ,align 1)))
       (declare (type (signed-byte 32) ,ma))
       (rtbox-set ,bx ,bt
                  (logand (rtbox-x0 ,bx ,bf) (lognot ,ma))
                  (rtbox-y0 ,bx ,bf)
                  (logand (+ (rtbox-x1 ,bx ,bf) ,ma) (lognot ,ma))
                  (rtbox-y1 ,bx ,bf)))))

;;; ---- generic write-epoch & line/row stamp tracking -----------------------------------------------

(defstruct (rtepoch (:conc-name rte-))
  (line-stamp (make-array 32768 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32768)))
  (row-stamp (make-array 2048 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (2048)))
  (epoch 1 :type (unsigned-byte 32)))

(defun rtepoch-reset (re)
  "Clear all line/row write stamps in RE and reset the epoch to 1."
  (declare (type rtepoch re))
  (dotimes (i (+rtepoch-lines+)) (setf (aref (rte-line-stamp re) i) 0))
  (dotimes (i (+rtepoch-rows+)) (setf (aref (rte-row-stamp re) i) 0))
  (setf (rte-epoch re) 1)
  nil)

(defmacro rtepoch-mark-addr (re addr &optional (line-shift 8))
  "Mark the guest memory line containing physical ADDR as written in the current epoch."
  `(let ((ln (ash ,addr ,(- line-shift))))
     (when (< ln (+rtepoch-lines+))
       (setf (aref (rte-line-stamp ,re) ln) (rte-epoch ,re)))))

(defun rtepoch-mark-all (re)
  "Mark every guest memory line in RE as written in the current epoch."
  (declare (type rtepoch re))
  (let ((ep (rte-epoch re)))
    (declare (type (unsigned-byte 32) ep))
    (dotimes (ln (+rtepoch-lines+))
      (setf (aref (rte-line-stamp re) ln) ep)))
  nil)

(defun rtepoch-stamp-row (re row-idx)
  "Record the current epoch as the load stamp for ROW-IDX."
  (declare (type rtepoch re) (type (unsigned-byte 32) row-idx))
  (when (< row-idx (+rtepoch-rows+))
    (setf (aref (rte-row-stamp re) row-idx) (rte-epoch re)))
  nil)

(defun rtepoch-row-stale-p (re row-idx a0 a1 line-shift)
  "1 when any memory line covering [A0, A1] was written after ROW-IDX was stamped, else 0."
  (declare (type rtepoch re) (type (unsigned-byte 32) row-idx)
           (type (unsigned-byte 64) a0 a1) (type (unsigned-byte 8) line-shift))
  (let* ((stamp (if (< row-idx (+rtepoch-rows+)) (aref (rte-row-stamp re) row-idx) 0))
         (l0 (ash a0 (- line-shift)))
         (l1 (min (ash a1 (- line-shift)) (- (+rtepoch-lines+) 1)))
         (stale 0))
    (declare (type (unsigned-byte 32) stamp) (type (unsigned-byte 64) l0 l1)
             (type (unsigned-byte 8) stale))
    (loop for ln from l0 to l1 do
      (when (> (aref (rte-line-stamp re) ln) stamp)
        (setq stale 1)))
    stale))

(defun rtepoch-advance (re)
  "Advance the current write epoch so future guest writes outdate prior loads."
  (declare (type rtepoch re))
  (setf (rte-epoch re) (wrap 32 (+ (rte-epoch re) 1)))
  nil)

(defun rtcache-hash-bucket (key)
  (declare (type (unsigned-byte 64) key))
  (let ((h key))
    (declare (type (unsigned-byte 64) h))
    (setq h (logxor h (ash h -30)))
    (setq h (wrap 64 (* h #xBF58476D1CE4E5B9)))
    (setq h (logxor h (ash h -27)))
    (setq h (wrap 64 (* h #x94D049BB133111EB)))
    (setq h (logxor h (ash h -31)))
    (logand (wrap 32 h) (+rtcache-ht-mask+))))

(defmacro rtcache-ht-insert (ht slot key)
  "Insert SLOT for KEY into open-addressed hash table HT."
  (let ((hv (gensym "HT")) (sv (gensym "SLOT")) (bv (gensym "B")) (cur (gensym "CUR")) (step (gensym "STEP")))
    `(let ((,hv ,ht) (,sv ,slot) (,bv (rtcache-hash-bucket ,key)))
       (declare (type (unsigned-byte 32) ,sv ,bv))
       (dotimes (,step (+rtcache-ht-cap+))
         (declare (ignore ,step))
         (let ((,cur (aref ,hv ,bv)))
           (declare (type (unsigned-byte 32) ,cur))
           (when (or (= ,cur (+rtcache-entries+)) (= ,cur ,sv))
             (setf (aref ,hv ,bv) ,sv)
             (return)))
         (setq ,bv (logand (+ ,bv 1) (+rtcache-ht-mask+))))
       nil)))

(defun rtcache-ht-remove-addr (rc slot address)
  "Remove SLOT for guest ADDRESS from RTC-ADDR-HT using backward-shift deletion."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot) (type (unsigned-byte 64) address))
  (let ((ht (rtc-addr-ht rc))
        (b (rtcache-hash-bucket address))
        (hole (+rtcache-ht-cap+)))
    (declare (type (unsigned-byte 32) b hole))
    (dotimes (step (+rtcache-ht-cap+))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type (unsigned-byte 32) cur))
        (when (= cur (+rtcache-entries+)) (return-from rtcache-ht-remove-addr nil))
        (when (= cur slot) (setq hole b) (return)))
      (setq b (logand (+ b 1) (+rtcache-ht-mask+))))
    (when (< hole (+rtcache-ht-cap+))
      (setf (aref ht hole) (+rtcache-entries+))
      (let ((cur-b (logand (+ hole 1) (+rtcache-ht-mask+))))
        (declare (type (unsigned-byte 32) cur-b))
        (dotimes (step (+rtcache-ht-cap+))
          (declare (ignore step))
          (let ((e (aref ht cur-b)))
            (declare (type (unsigned-byte 32) e))
            (when (= e (+rtcache-entries+)) (return))
            (let* ((home (rtcache-hash-bucket (aref (rtc-address rc) e)))
                   (dist-cur (logand (- cur-b home) (+rtcache-ht-mask+)))
                   (dist-hole (logand (- hole home) (+rtcache-ht-mask+))))
              (declare (type (unsigned-byte 32) home dist-cur dist-hole))
              (when (< dist-hole dist-cur)
                (setf (aref ht hole) e
                      (aref ht cur-b) (+rtcache-entries+)
                      hole cur-b))))
          (setq cur-b (logand (+ cur-b 1) (+rtcache-ht-mask+)))))))
  nil)

(defun rtcache-ht-remove-img (rc slot image)
  "Remove SLOT for host IMAGE from RTC-IMG-HT using backward-shift deletion."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot image))
  (let ((ht (rtc-img-ht rc))
        (b (rtcache-hash-bucket image))
        (hole (+rtcache-ht-cap+)))
    (declare (type (unsigned-byte 32) b hole))
    (dotimes (step (+rtcache-ht-cap+))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type (unsigned-byte 32) cur))
        (when (= cur (+rtcache-entries+)) (return-from rtcache-ht-remove-img nil))
        (when (= cur slot) (setq hole b) (return)))
      (setq b (logand (+ b 1) (+rtcache-ht-mask+))))
    (when (< hole (+rtcache-ht-cap+))
      (setf (aref ht hole) (+rtcache-entries+))
      (let ((cur-b (logand (+ hole 1) (+rtcache-ht-mask+))))
        (declare (type (unsigned-byte 32) cur-b))
        (dotimes (step (+rtcache-ht-cap+))
          (declare (ignore step))
          (let ((e (aref ht cur-b)))
            (declare (type (unsigned-byte 32) e))
            (when (= e (+rtcache-entries+)) (return))
            (let* ((home (rtcache-hash-bucket (aref (rtc-image rc) e)))
                   (dist-cur (logand (- cur-b home) (+rtcache-ht-mask+)))
                   (dist-hole (logand (- hole home) (+rtcache-ht-mask+))))
              (declare (type (unsigned-byte 32) home dist-cur dist-hole))
              (when (< dist-hole dist-cur)
                (setf (aref ht hole) e
                      (aref ht cur-b) (+rtcache-entries+)
                      hole cur-b))))
          (setq cur-b (logand (+ cur-b 1) (+rtcache-ht-mask+)))))))
  nil)

(defun rtcache-dirty-add (rc slot)
  "Insert SLOT into RC's compact dirty list if not already present."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot))
  (let ((dp (rtc-dirty-pos rc)))
    (when (= (aref dp slot) (+rtcache-entries+))
      (let ((pos (rtc-dirty-count rc)))
        (declare (type (unsigned-byte 32) pos))
        (setf (aref (rtc-dirty-list rc) pos) slot
              (aref dp slot) pos
              (rtc-dirty-count rc) (+ pos 1)))))
  nil)

(defun rtcache-dirty-remove (rc slot)
  "Remove SLOT from RC's compact dirty list via O(1) swap-with-last."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot))
  (let* ((dp (rtc-dirty-pos rc))
         (pos (aref dp slot)))
    (declare (type (unsigned-byte 32) pos))
    (when (and (< pos (+rtcache-entries+)) (> (rtc-dirty-count rc) 0))
      (let ((last (- (rtc-dirty-count rc) 1))
            (dl (rtc-dirty-list rc)))
        (declare (type (unsigned-byte 32) last))
        (when (< pos last)
          (let ((moved (aref dl last)))
            (declare (type (unsigned-byte 32) moved))
            (setf (aref dl pos) moved
                  (aref dp moved) pos)))
        (setf (aref dp slot) (+rtcache-entries+)
              (rtc-dirty-count rc) last))))
  nil)

(defun rtcache-clear-slot (rc slot)
  "Clear all metadata in render-target cache SLOT."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot))
  (let ((was (aref (rtc-image rc) slot))
        (old-addr (aref (rtc-address rc) slot)))
    (declare (type (unsigned-byte 32) was) (type (unsigned-byte 64) old-addr))
    (unless (= old-addr 0) (rtcache-ht-remove-addr rc slot old-addr))
    (unless (= was 0) (rtcache-ht-remove-img rc slot was))
    (rtcache-dirty-remove rc slot)
    (setf (aref (rtc-address rc) slot) 0 (aref (rtc-width rc) slot) 0 (aref (rtc-height rc) slot) 0
          (aref (rtc-host-fmt rc) slot) 0 (aref (rtc-guest-fmt rc) slot) 0 (aref (rtc-image rc) slot) 0
          (aref (rtc-layout rc) slot) 0 (aref (rtc-pitch rc) slot) 0 (aref (rtc-tile-mode rc) slot) 0
          (aref (rtc-span-bytes rc) slot) 0 (aref (rtc-depth-p rc) slot) 0 (aref (rtc-dirty rc) slot) 0
          (aref (rtc-write-gen rc) slot) 0)
    (when (and (/= was 0) (> (rtc-occupied rc) 0))
      (setf (rtc-occupied rc) (- (rtc-occupied rc) 1))))
  (let ((off (* 4 slot)))
    (declare (type (unsigned-byte 16) off))
    (rtbox-clear (rtc-load-box rc) off)
    (rtbox-clear (rtc-dirty-box rc) off))
  nil)

(defun rtcache-reset-of (rc)
  "Clear all cached render-target metadata in RC."
  (declare (type rtcache rc))
  (dotimes (i (+rtcache-entries+))
    (rtcache-clear-slot rc i))
  (let ((aht (rtc-addr-ht rc))
        (iht (rtc-img-ht rc))
        (dp (rtc-dirty-pos rc)))
    (dotimes (b (+rtcache-ht-cap+))
      (setf (aref aht b) (+rtcache-entries+)
            (aref iht b) (+rtcache-entries+)))
    (dotimes (i (+rtcache-entries+))
      (setf (aref dp i) (+rtcache-entries+))))
  (setf (rtc-dirty-count rc) 0
        (rtc-probe-steps rc) 0
        (rtc-next rc) 0
        (rtc-occupied rc) 0)
  nil)

(defun rtcache-reset ()
  "Clear all cached render-target metadata."
  (rtcache-reset-of *rtcache*))

(defun rtcache-occupied-p ()
  "1 when any render-target cache slot holds an image, else 0."
  (if (/= (rtc-occupied *rtcache*) 0) 1 0))

(defun rtcache-slot-of (image)
  "Return render-target cache slot holding IMAGE, or +RTCACHE-ENTRIES+ if none."
  (declare (type (unsigned-byte 32) image))
  (unless (= image 0)
    (let* ((rc *rtcache*)
           (ht (rtc-img-ht rc))
           (b (rtcache-hash-bucket image)))
      (declare (type (unsigned-byte 32) b))
      (dotimes (step (+rtcache-ht-cap+))
        (declare (ignore step))
        (setf (rtc-probe-steps rc) (+ (rtc-probe-steps rc) 1))
        (let ((i (aref ht b)))
          (declare (type (unsigned-byte 32) i))
          (when (= i (+rtcache-entries+)) (return-from rtcache-slot-of (+rtcache-entries+)))
          (when (= (aref (rtc-image rc) i) image)
            (return-from rtcache-slot-of i)))
        (setq b (logand (+ b 1) (+rtcache-ht-mask+))))))
  (+rtcache-entries+))

(defun rtcache-at (address)
  "Return cached render-target image id matching guest ADDRESS, or 0."
  (declare (type (unsigned-byte 64) address))
  (unless (= address 0)
    (let* ((rc *rtcache*)
           (ht (rtc-addr-ht rc))
           (b (rtcache-hash-bucket address)))
      (declare (type (unsigned-byte 32) b))
      (dotimes (step (+rtcache-ht-cap+))
        (declare (ignore step))
        (setf (rtc-probe-steps rc) (+ (rtc-probe-steps rc) 1))
        (let ((i (aref ht b)))
          (declare (type (unsigned-byte 32) i))
          (when (= i (+rtcache-entries+)) (return-from rtcache-at 0))
          (when (and (= (aref (rtc-address rc) i) address)
                     (/= (aref (rtc-image rc) i) 0))
            (return-from rtcache-at (aref (rtc-image rc) i))))
        (setq b (logand (+ b 1) (+rtcache-ht-mask+))))))
  0)

(defun rtcache-dims (image)
  "Return (values width height host-fmt) of cached render target IMAGE."
  (declare (type (unsigned-byte 32) image))
  (let ((slot (rtcache-slot-of image))
        (rc *rtcache*))
    (declare (type (unsigned-byte 32) slot))
    (if (< slot (+rtcache-entries+))
        (values (aref (rtc-width rc) slot) (aref (rtc-height rc) slot) (aref (rtc-host-fmt rc) slot))
        (values 0 0 0))))

(defun rtcache-host-fmt (image)
  "Return cached host format code of render target IMAGE, or 0."
  (declare (type (unsigned-byte 32) image))
  (let ((slot (rtcache-slot-of image)))
    (declare (type (unsigned-byte 32) slot))
    (if (< slot (+rtcache-entries+)) (aref (rtc-host-fmt *rtcache*) slot) 0)))

(defun rtcache-mark-dirty (image)
  "Mark cached render target IMAGE as GPU-written and increment its write generation."
  (declare (type (unsigned-byte 32) image))
  (let ((slot (rtcache-slot-of image))
        (rc *rtcache*))
    (declare (type (unsigned-byte 32) slot))
    (when (< slot (+rtcache-entries+))
      (setf (aref (rtc-dirty rc) slot) 1
            (aref (rtc-write-gen rc) slot) (+ (aref (rtc-write-gen rc) slot) 1))
      (rtcache-dirty-add rc slot)))
  nil)


(defun rtcache-overlaps-p (slot gva bytes)
  "1 when cached render target SLOT occupies guest memory overlapping [GVA, GVA + BYTES) (all if BYTES = 0)."
  (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 64) gva bytes))
  (let* ((rc *rtcache*)
         (img (aref (rtc-image rc) slot))
         (tg (aref (rtc-address rc) slot))
         (ts (aref (rtc-span-bytes rc) slot)))
    (declare (type (unsigned-byte 32) img) (type (unsigned-byte 64) tg ts))
    (if (and (/= img 0) (/= tg 0)
             (or (= bytes 0) (and (< gva (+ tg ts)) (< tg (+ gva bytes)))))
        1 0)))

(defun rtcache-find-match (address width height host-fmt)
  "Return slot matching (ADDRESS WIDTH HEIGHT HOST-FMT), or +RTCACHE-ENTRIES+ if none."
  (declare (type (unsigned-byte 64) address) (type (unsigned-byte 32) width height host-fmt))
  (unless (= address 0)
    (let* ((rc *rtcache*)
           (ht (rtc-addr-ht rc))
           (b (rtcache-hash-bucket address)))
      (declare (type (unsigned-byte 32) b))
      (dotimes (step (+rtcache-ht-cap+))
        (declare (ignore step))
        (setf (rtc-probe-steps rc) (+ (rtc-probe-steps rc) 1))
        (let ((i (aref ht b)))
          (declare (type (unsigned-byte 32) i))
          (when (= i (+rtcache-entries+)) (return-from rtcache-find-match (+rtcache-entries+)))
          (when (and (/= (aref (rtc-image rc) i) 0)
                     (= (aref (rtc-address rc) i) address)
                     (= (aref (rtc-width rc) i) width)
                     (= (aref (rtc-height rc) i) height)
                     (= (aref (rtc-host-fmt rc) i) host-fmt))
            (return-from rtcache-find-match i)))
        (setq b (logand (+ b 1) (+rtcache-ht-mask+))))))
  (+rtcache-entries+))

(defun rtcache-pick-slot (address)
  "Select slot for ADDRESS: matching address first, else first empty slot, else round-robin eviction."
  (declare (type (unsigned-byte 64) address))
  (let* ((rc *rtcache*)
         (slot (rtc-next rc)))
    (declare (type (unsigned-byte 32) slot))
    (unless (= address 0)
      (let ((ht (rtc-addr-ht rc))
            (b (rtcache-hash-bucket address)))
        (declare (type (unsigned-byte 32) b))
        (dotimes (step (+rtcache-ht-cap+))
          (declare (ignore step))
          (let ((i (aref ht b)))
            (declare (type (unsigned-byte 32) i))
            (when (= i (+rtcache-entries+)) (return))
            (when (= (aref (rtc-address rc) i) address)
              (return-from rtcache-pick-slot i)))
          (setq b (logand (+ b 1) (+rtcache-ht-mask+))))))
    (when (< (rtc-occupied rc) (+rtcache-entries+))
      (dotimes (i (+rtcache-entries+))
        (when (= (aref (rtc-image rc) i) 0)
          (return-from rtcache-pick-slot i))))
    (unless (= (aref (rtc-image rc) slot) 0)
      (setf (rtc-next rc) (mod (+ slot 1) (+rtcache-entries+))))
    slot))

(defun rtcache-record-of (rc slot image reset-p address width height host-fmt guest-fmt layout pitch tile-mode span-bytes depth-p)
  "Update metadata for render-target cache SLOT of RC and return IMAGE."
  (declare (type rtcache rc)
           (type (unsigned-byte 32) slot image width height host-fmt guest-fmt pitch)
           (type (unsigned-byte 8) reset-p layout tile-mode depth-p)
           (type (unsigned-byte 64) address span-bytes))
  (setf (aref (rtc-guest-fmt rc) slot) guest-fmt
        (aref (rtc-layout rc) slot) layout
        (aref (rtc-pitch rc) slot) pitch
        (aref (rtc-tile-mode rc) slot) tile-mode
        (aref (rtc-span-bytes rc) slot) span-bytes
        (aref (rtc-depth-p rc) slot) depth-p)
  (when (/= reset-p 0)
    (let ((was (aref (rtc-image rc) slot))
          (old-addr (aref (rtc-address rc) slot)))
      (declare (type (unsigned-byte 32) was) (type (unsigned-byte 64) old-addr))
      (unless (= old-addr 0) (rtcache-ht-remove-addr rc slot old-addr))
      (unless (= was 0) (rtcache-ht-remove-img rc slot was))
      (rtcache-dirty-remove rc slot)
      (setf (aref (rtc-address rc) slot) address
            (aref (rtc-width rc) slot) width
            (aref (rtc-height rc) slot) height
            (aref (rtc-host-fmt rc) slot) host-fmt
            (aref (rtc-image rc) slot) image
            (aref (rtc-dirty rc) slot) 0
            (aref (rtc-write-gen rc) slot) 0)
      (unless (= address 0) (rtcache-ht-insert (rtc-addr-ht rc) slot address))
      (unless (= image 0) (rtcache-ht-insert (rtc-img-ht rc) slot image))
      (cond ((and (= was 0) (/= image 0))
             (setf (rtc-occupied rc) (+ (rtc-occupied rc) 1)))
            ((and (/= was 0) (= image 0) (> (rtc-occupied rc) 0))
             (setf (rtc-occupied rc) (- (rtc-occupied rc) 1)))))
    (let ((off (* 4 slot)))
      (declare (type (unsigned-byte 16) off))
      (rtbox-clear (rtc-load-box rc) off)
      (rtbox-clear (rtc-dirty-box rc) off)))
  image)

(defun rtcache-record (slot image reset-p address width height host-fmt guest-fmt layout pitch tile-mode span-bytes depth-p)
  "Update metadata for render-target cache SLOT and return IMAGE."
  (declare (type (unsigned-byte 32) slot image width height host-fmt guest-fmt pitch)
           (type (unsigned-byte 8) reset-p layout tile-mode depth-p)
           (type (unsigned-byte 64) address span-bytes))
  (rtcache-record-of *rtcache* slot image reset-p address width height host-fmt guest-fmt layout pitch tile-mode span-bytes depth-p))

;;; ---- per-slot dirty/load box tracking -----------------------------------------------------------

(defmacro rtcache-load-x0 (rc slot) `(rtbox-x0 (rtc-load-box ,rc) (* 4 ,slot)))
(defmacro rtcache-load-y0 (rc slot) `(rtbox-y0 (rtc-load-box ,rc) (* 4 ,slot)))
(defmacro rtcache-load-x1 (rc slot) `(rtbox-x1 (rtc-load-box ,rc) (* 4 ,slot)))
(defmacro rtcache-load-y1 (rc slot) `(rtbox-y1 (rtc-load-box ,rc) (* 4 ,slot)))
(defmacro rtcache-dirty-x0 (rc slot) `(rtbox-x0 (rtc-dirty-box ,rc) (* 4 ,slot)))
(defmacro rtcache-dirty-y0 (rc slot) `(rtbox-y0 (rtc-dirty-box ,rc) (* 4 ,slot)))
(defmacro rtcache-dirty-x1 (rc slot) `(rtbox-x1 (rtc-dirty-box ,rc) (* 4 ,slot)))
(defmacro rtcache-dirty-y1 (rc slot) `(rtbox-y1 (rtc-dirty-box ,rc) (* 4 ,slot)))

(defun rtcache-load-box-empty-p (rc slot)
  "1 when SLOT's loaded box in RC is empty, else 0."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot))
  (rtbox-empty-p (rtc-load-box rc) (* 4 slot)))

(defun rtcache-dirty-box-empty-p (rc slot)
  "1 when SLOT's dirty box in RC is empty, else 0."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot))
  (rtbox-empty-p (rtc-dirty-box rc) (* 4 slot)))

(defun rtcache-clear-load-box (rc slot)
  "Clear SLOT's loaded box in RC."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot))
  (rtbox-clear (rtc-load-box rc) (* 4 slot)))

(defun rtcache-clear-dirty-box (rc slot)
  "Clear SLOT's dirty box and dirty flag in RC."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot))
  (setf (aref (rtc-dirty rc) slot) 0)
  (rtcache-dirty-remove rc slot)
  (rtbox-clear (rtc-dirty-box rc) (* 4 slot)))

(defun rtcache-set-load-box (rc slot x0 y0 x1 y1)
  "Set SLOT's loaded box in RC to [X0, X1) x [Y0, Y1)."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot) (type (signed-byte 32) x0 y0 x1 y1))
  (rtbox-set (rtc-load-box rc) (* 4 slot) x0 y0 x1 y1))

(defun rtcache-mark-dirty-box (rc slot x0 y0 x1 y1)
  "Expand SLOT's dirty box in RC to hold [X0, X1) x [Y0, Y1), mark dirty, and bump write-gen."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot) (type (signed-byte 32) x0 y0 x1 y1))
  (when (and (< x0 x1) (< y0 y1))
    (let ((off (* 4 slot))
          (db (rtc-dirty-box rc)))
      (declare (type (unsigned-byte 16) off))
      (if (/= (rtbox-empty-p db off) 0)
          (rtbox-set db off x0 y0 x1 y1)
          (rtbox-set db off
                     (min (rtbox-x0 db off) x0) (min (rtbox-y0 db off) y0)
                     (max (rtbox-x1 db off) x1) (max (rtbox-y1 db off) y1)))
      (setf (aref (rtc-dirty rc) slot) 1
            (aref (rtc-write-gen rc) slot) (+ (aref (rtc-write-gen rc) slot) 1))
      (rtcache-dirty-add rc slot)))
  nil)

(defun rtcache-box-inside-load-p (rc slot x0 y0 x1 y1)
  "1 when [X0, X1) x [Y0, Y1) is empty or inside SLOT's loaded box in RC, else 0."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot) (type (signed-byte 32) x0 y0 x1 y1))
  (let ((off (* 4 slot))
        (lb (rtc-load-box rc)))
    (declare (type (unsigned-byte 16) off))
    (if (or (>= x0 x1) (>= y0 y1)
            (and (= (rtbox-empty-p lb off) 0)
                 (>= x0 (rtbox-x0 lb off)) (>= y0 (rtbox-y0 lb off))
                 (<= x1 (rtbox-x1 lb off)) (<= y1 (rtbox-y1 lb off))))
        1 0)))

(defmacro rtcache-union-load-box (rc slot x0 y0 x1 y1 dst-boxes dst-b)
  "Write union of SLOT's loaded box in RC and [X0, X1) x [Y0, Y1) into DST-BOXES at DST-B."
  (let ((r (gensym "RC")) (vx0 (gensym "X0")) (vy0 (gensym "Y0"))
        (vx1 (gensym "X1")) (vy1 (gensym "Y1"))
        (dbx (gensym "DST-BOXES")) (dbb (gensym "DST-B"))
        (off (gensym "OFF")) (lb (gensym "LB")))
    `(let* ((,r ,rc) (,vx0 ,x0) (,vy0 ,y0) (,vx1 ,x1) (,vy1 ,y1)
            (,dbx ,dst-boxes) (,dbb ,dst-b)
            (,off (* 4 ,slot))
            (,lb (rtc-load-box ,r)))
       (declare (type (unsigned-byte 16) ,off))
       (if (/= (rtbox-empty-p ,lb ,off) 0)
           (rtbox-set ,dbx ,dbb ,vx0 ,vy0 ,vx1 ,vy1)
           (rtbox-set ,dbx ,dbb
                      (min (rtbox-x0 ,lb ,off) ,vx0) (min (rtbox-y0 ,lb ,off) ,vy0)
                      (max (rtbox-x1 ,lb ,off) ,vx1) (max (rtbox-y1 ,lb ,off) ,vy1))))))

(defun rtcache-dirty-rows-overlap-p (rc slot a0 a1 bpp wrap-bytes)
  "1 when SLOT's dirty box is non-empty and its row byte span overlaps [A0, A1) modulo WRAP-BYTES, else 0."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot bpp)
           (type (unsigned-byte 64) a0 a1 wrap-bytes))
  (if (and (/= (aref (rtc-image rc) slot) 0)
           (= (rtcache-dirty-box-empty-p rc slot) 0))
      (let* ((addr (aref (rtc-address rc) slot))
             (stride (* (aref (rtc-width rc) slot) bpp))
             (mask (- wrap-bytes 1))
             (i0 (logand (+ addr (* (rtcache-dirty-y0 rc slot) stride)) mask))
             (i1 (logand (+ addr (* (rtcache-dirty-y1 rc slot) stride)) mask)))
        (declare (type (unsigned-byte 64) addr stride mask i0 i1))
        (if (or (> a1 wrap-bytes) (> i0 i1) (and (< a0 i1) (< i0 a1))) 1 0))
      0))

(defmacro do-rtcache-uncovered-rows ((y x0 x1 u0 u1 u2 u3 rc slot) &body body)
  "Run BODY over each horizontal span [X0, X1) of row Y inside [U0, U2) x [U1, U3) not covered by RC SLOT's load-box."
  (let ((l0 (gensym "L0")) (l1 (gensym "L1")) (l2 (gensym "L2")) (l3 (gensym "L3")) (empty (gensym "EMP")))
    `(let ((,empty (/= (rtcache-load-box-empty-p ,rc ,slot) 0))
           (,l0 (rtcache-load-x0 ,rc ,slot))
           (,l1 (rtcache-load-y0 ,rc ,slot))
           (,l2 (rtcache-load-x1 ,rc ,slot))
           (,l3 (rtcache-load-y1 ,rc ,slot)))
       (declare (type (signed-byte 32) ,l0 ,l1 ,l2 ,l3))
       (loop for ,y from ,u1 below ,u3 do
         (if (or ,empty (< ,y ,l1) (>= ,y ,l3))
             (let ((,x0 ,u0) (,x1 ,u2))
               (declare (type (signed-byte 32) ,x0 ,x1))
               ,@body)
             (progn
               (when (< ,u0 ,l0)
                 (let ((,x0 ,u0) (,x1 ,l0))
                   (declare (type (signed-byte 32) ,x0 ,x1))
                   ,@body))
               (when (> ,u2 ,l2)
                 (let ((,x0 ,l2) (,x1 ,u2))
                   (declare (type (signed-byte 32) ,x0 ,x1))
                   ,@body))))))))

(defun rtcache-slot-matches-p (rc slot addr width)
  "1 when RC SLOT is valid (image /= 0) and matches ADDRESS and WIDTH, else 0."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot width) (type (unsigned-byte 64) addr))
  (if (and (/= (aref (rtc-image rc) slot) 0)
           (= (aref (rtc-address rc) slot) addr)
           (= (aref (rtc-width rc) slot) width))
      1 0))

(defun rtcache-count-stale-rows (rc slot re base-row bpp wrap-bytes line-shift)
  "Count rows in RC SLOT's load-box whose guest memory lines were written after RE's row stamp."
  (declare (type rtcache rc) (type rtepoch re)
           (type (unsigned-byte 32) slot base-row bpp) (type (unsigned-byte 64) wrap-bytes)
           (type (unsigned-byte 8) line-shift))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (when (= (rtcache-load-box-empty-p rc slot) 0)
      (let* ((addr (aref (rtc-address rc) slot))
             (w (aref (rtc-width rc) slot))
             (mask (- wrap-bytes 1))
             (x0 (rtcache-load-x0 rc slot)) (y0 (rtcache-load-y0 rc slot))
             (x1 (rtcache-load-x1 rc slot)) (y1 (rtcache-load-y1 rc slot)))
        (declare (type (unsigned-byte 64) addr w mask) (type (signed-byte 32) x0 y0 x1 y1))
        (loop for y from y0 below y1 do
          (let ((a0 (logand (+ addr (* (+ (* y w) x0) bpp)) mask))
                (a1 (logand (+ addr (* (+ (* y w) (- x1 1)) bpp)) mask)))
            (when (/= (rtepoch-row-stale-p re (+ base-row y) a0 a1 line-shift) 0)
              (setq n (+ n 1)))))))
    n))

(defmacro do-rtcache-stale-rows ((y x0 x1 rc slot re base-row bpp wrap-bytes line-shift) &body body)
  "Run BODY for each stale row Y (span [X0, X1)) of RC SLOT's load-box."
  (let ((addr (gensym "ADDR")) (w (gensym "W")) (mask (gensym "MSK"))
        (y0 (gensym "Y0")) (y1 (gensym "Y1")) (a0 (gensym "A0")) (a1 (gensym "A1")))
    `(let* ((,addr (aref (rtc-address ,rc) ,slot))
            (,w (aref (rtc-width ,rc) ,slot))
            (,mask (- ,wrap-bytes 1))
            (,x0 (rtcache-load-x0 ,rc ,slot)) (,y0 (rtcache-load-y0 ,rc ,slot))
            (,x1 (rtcache-load-x1 ,rc ,slot)) (,y1 (rtcache-load-y1 ,rc ,slot)))
       (declare (type (unsigned-byte 64) ,addr ,w ,mask) (type (signed-byte 32) ,x0 ,y0 ,x1 ,y1))
       (loop for ,y from ,y0 below ,y1 do
         (let ((,a0 (logand (+ ,addr (* (+ (* ,y ,w) ,x0) ,bpp)) ,mask))
               (,a1 (logand (+ ,addr (* (+ (* ,y ,w) (- ,x1 1)) ,bpp)) ,mask)))
           (when (/= (rtepoch-row-stale-p ,re (+ ,base-row ,y) ,a0 ,a1 ,line-shift) 0)
             ,@body))))))

(defmacro rtcache-bind-box (rc slot re scratch-boxes b0 tmp-b scratch-b align addr width depth-p
                            on-evict on-load-mode on-load-row)
  "Align B0 by ALIGN, ensure RC SLOT holds (ADDR WIDTH DEPTH-P), load uncovered rows, and mark dirty."
  (let ((x0 (gensym "X0")) (y0 (gensym "Y0")) (x1 (gensym "X1")) (y1 (gensym "Y1"))
        (u0 (gensym "U0")) (u1 (gensym "U1")) (u2 (gensym "U2")) (u3 (gensym "U3"))
        (a (gensym "A")) (w (gensym "W")) (yy (gensym "Y")) (lx0 (gensym "LX0")) (lx1 (gensym "LX1")))
    `(progn
       (rtbox-align-x ,scratch-boxes ,scratch-b ,b0 ,align)
       (let ((,a ,addr) (,w ,width)
             (,x0 (rtbox-x0 ,scratch-boxes ,scratch-b)) (,y0 (rtbox-y0 ,scratch-boxes ,scratch-b))
             (,x1 (rtbox-x1 ,scratch-boxes ,scratch-b)) (,y1 (rtbox-y1 ,scratch-boxes ,scratch-b)))
         (when (= (rtcache-slot-matches-p ,rc ,slot ,a ,w) 0)
           ,on-evict
           (rtcache-record-of ,rc ,slot 1 1 ,a ,w 0 0 0 0 ,w 0 0 ,depth-p))
         (when (= (rtcache-box-inside-load-p ,rc ,slot ,x0 ,y0 ,x1 ,y1) 0)
           (rtcache-union-load-box ,rc ,slot ,x0 ,y0 ,x1 ,y1 ,scratch-boxes ,tmp-b)
           (let ((,u0 (rtbox-x0 ,scratch-boxes ,tmp-b)) (,u1 (rtbox-y0 ,scratch-boxes ,tmp-b))
                 (,u2 (rtbox-x1 ,scratch-boxes ,tmp-b)) (,u3 (rtbox-y1 ,scratch-boxes ,tmp-b)))
             ,on-load-mode
             (do-rtcache-uncovered-rows (,yy ,lx0 ,lx1 ,u0 ,u1 ,u2 ,u3 ,rc ,slot)
               (,on-load-row ,yy ,lx0 ,lx1))
             (rtepoch-advance ,re)
             (rtcache-set-load-box ,rc ,slot ,u0 ,u1 ,u2 ,u3)))
         (rtcache-mark-dirty-box ,rc ,slot ,x0 ,y0 ,x1 ,y1)))))

(defun rtcache-dirty-p ()
  "1 when any cached render target is currently dirty, else 0."
  (if (/= (rtc-dirty-count *rtcache*) 0) 1 0))

(defun rtcache-attached-p (gfx image &optional (active-depth-only t))
  "Non-nil when render target IMAGE is currently attached as an active color or depth target in GFX."
  (declare (type core:gfx gfx) (type (unsigned-byte 32) image))
  (let ((nrt (min 8 (core:gfx-ref gfx color-target count))))
    (declare (type (unsigned-byte 32) nrt))
    (dotimes (c nrt)
      (let ((addr (core:gfx-ref gfx attachment c address))
            (fmt (core:gfx-ref gfx color-target c format)))
        (declare (type (unsigned-byte 64) addr) (type (unsigned-byte 32) fmt))
        (when (and (/= addr 0) (/= fmt 0) (= (rtcache-at addr) image))
          (return-from rtcache-attached-p t))))
    (let ((da (core:gfx-ref gfx depth-attachment address))
          (df (core:gfx-ref gfx depth-target format)))
      (declare (type (unsigned-byte 64) da) (type (unsigned-byte 32) df))
      (when (and (/= da 0) (/= df 0)
                 (or (not active-depth-only)
                     (/= (core:gfx-ref gfx depth test) 0)
                     (/= (core:gfx-ref gfx depth write) 0)
                     (/= (core:gfx-ref gfx stencil test) 0))
                 (= (rtcache-at da) image))
        (return-from rtcache-attached-p t))))
  nil)

(defun rtcache-write-gen (image)
  "Return write generation of cached render target IMAGE, or 0."
  (declare (type (unsigned-byte 32) image))
  (let ((slot (rtcache-slot-of image)))
    (declare (type (unsigned-byte 32) slot))
    (if (< slot (+rtcache-entries+)) (aref (rtc-write-gen *rtcache*) slot) 0)))

(defmacro do-rtcache-overlapping ((slot gva bytes &key dirty-only) &body body)
  "Execute BODY with SLOT bound to each cached render-target slot overlapping [GVA, GVA + BYTES) (all when BYTES = 0)."
  (if dirty-only
      (let ((rc (gensym "RC")) (di (gensym "DI")) (dl (gensym "DL")))
        `(let ((,rc *rtcache*))
           (when (/= (rtc-dirty-count ,rc) 0)
             (let ((,di (rtc-dirty-count ,rc))
                   (,dl (rtc-dirty-list ,rc)))
               (declare (type (unsigned-byte 32) ,di))
               (loop while (> ,di 0) do
                 (setq ,di (- ,di 1))
                 (when (< ,di (rtc-dirty-count ,rc))
                   (let ((,slot (aref ,dl ,di)))
                     (declare (type (unsigned-byte 32) ,slot))
                     (when (/= (rtcache-overlaps-p ,slot ,gva ,bytes) 0)
                       ,@body))))))))
      `(when (/= (rtcache-occupied-p) 0)
         (dotimes (,slot (+rtcache-entries+))
           (when (/= (rtcache-overlaps-p ,slot ,gva ,bytes) 0)
             ,@body)))))

(defmacro rtcache-find-for-cpu (cpu-addr width height valid-va-fn translate-fn)
  "Find non-depth cached render target whose guest VA maps to CPU-ADDR, preferring WIDTH x HEIGHT and latest write-gen."
  `(let ((rc *rtcache*)
         (exact-img 0) (any-img 0) (exact-gen 0) (any-gen 0)
         (pa-cpu (ldb (byte 39 0) ,cpu-addr)))
     (declare (type (unsigned-byte 32) exact-img any-img)
              (type (unsigned-byte 64) pa-cpu exact-gen any-gen))
     (unless (= pa-cpu 0)
       (dotimes (i (+rtcache-entries+))
         (let ((img (aref (rtc-image rc) i)))
           (declare (type (unsigned-byte 32) img))
           (when (and (/= img 0) (= (aref (rtc-depth-p rc) i) 0))
             (let* ((gva (aref (rtc-address rc) i))
                    (pa (if (,valid-va-fn gva) (,translate-fn gva) 0))
                    (gen (aref (rtc-write-gen rc) i)))
               (declare (type (unsigned-byte 64) gva pa gen))
               (when (and (/= pa 0) (= (ldb (byte 39 0) pa) pa-cpu))
                 (when (and (= (aref (rtc-width rc) i) ,width)
                            (= (aref (rtc-height rc) i) ,height)
                            (or (= exact-img 0) (> gen exact-gen)))
                   (setq exact-img img exact-gen gen))
                 (when (or (= any-img 0) (> gen any-gen))
                   (setq any-img img any-gen gen))))))))
     (if (/= exact-img 0) exact-img any-img)))

(defmacro with-rtcache-slot ((rc slot img gva w h gfmt hfmt layout pitch tile bh bd linear-p) &body body)
  "Unpack render-target cache SLOT fields from RC and execute BODY when IMAGE /= 0 and W, H > 0."
  `(let* ((,img (aref (rtc-image ,rc) ,slot))
          (,gva (aref (rtc-address ,rc) ,slot))
          (,w (aref (rtc-width ,rc) ,slot))
          (,h (aref (rtc-height ,rc) ,slot))
          (,gfmt (aref (rtc-guest-fmt ,rc) ,slot))
          (,hfmt (aref (rtc-host-fmt ,rc) ,slot))
          (,layout (aref (rtc-layout ,rc) ,slot))
          (,pitch (aref (rtc-pitch ,rc) ,slot))
          (,tile (aref (rtc-tile-mode ,rc) ,slot))
          (,bh (logand ,tile 15))
          (,bd (ash ,tile -4))
          (,linear-p (if (/= ,layout (gfx-code texture-layout block-linear)) 1 0)))
     (declare (ignorable ,hfmt)
              (type (unsigned-byte 32) ,img ,w ,h ,gfmt ,hfmt ,pitch ,bh ,bd ,linear-p)
              (type (unsigned-byte 8) ,layout ,tile)
              (type (unsigned-byte 64) ,gva))
     (when (and (/= ,img 0) (> ,w 0) (> ,h 0))
       ,@body)))
