;;;; rtcache.lisp - generic guest render-target cache, dirty tracking, and attachment query.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Host-agnostic render-target cache indexed by guest VA, extent, and host
;;;; format, with write-generation tracking, dirty writeback state, overlap
;;;; invalidation, and active core:gfx attachment detection.

(in-package :present)

(defmacro +rtcache-entries+ () 128)

(defstruct (rtcache (:conc-name rtc-))
  (address (make-array 128 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (128)))
  (width (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (height (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (host-fmt (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (guest-fmt (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (image (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (layout (make-array 128 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (128)))
  (pitch (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (tile-mode (make-array 128 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (128)))
  (span-bytes (make-array 128 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (128)))
  (depth-p (make-array 128 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (128)))
  (dirty (make-array 128 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (128)))
  (write-gen (make-array 128 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (128)))
  (aux-image (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (tag (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (flags (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (age (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (next 0 :type (unsigned-byte 32)))

(declaim (type rtcache *rtcache*))
(defparameter *rtcache* (make-rtcache))

(defun rtcache-clear-slot (rc slot)
  "Clear all metadata in render-target cache SLOT."
  (declare (type rtcache rc) (type (unsigned-byte 32) slot))
  (setf (aref (rtc-address rc) slot) 0 (aref (rtc-width rc) slot) 0 (aref (rtc-height rc) slot) 0
        (aref (rtc-host-fmt rc) slot) 0 (aref (rtc-guest-fmt rc) slot) 0 (aref (rtc-image rc) slot) 0
        (aref (rtc-layout rc) slot) 0 (aref (rtc-pitch rc) slot) 0 (aref (rtc-tile-mode rc) slot) 0
        (aref (rtc-span-bytes rc) slot) 0 (aref (rtc-depth-p rc) slot) 0 (aref (rtc-dirty rc) slot) 0
        (aref (rtc-write-gen rc) slot) 0 (aref (rtc-aux-image rc) slot) 0 (aref (rtc-tag rc) slot) 0
        (aref (rtc-flags rc) slot) 0 (aref (rtc-age rc) slot) 0)
  nil)

(defun rtcache-reset ()
  "Clear all cached render-target metadata."
  (let ((rc *rtcache*))
    (dotimes (i (+rtcache-entries+))
      (rtcache-clear-slot rc i))
    (setf (rtc-next rc) 0))
  nil)

(defun rtcache-slot-of (image)
  "Return render-target cache slot holding IMAGE, or +RTCACHE-ENTRIES+ if none."
  (declare (type (unsigned-byte 32) image))
  (unless (= image 0)
    (let ((rc *rtcache*))
      (dotimes (i (+rtcache-entries+))
        (when (= (aref (rtc-image rc) i) image)
          (return-from rtcache-slot-of i)))))
  (+rtcache-entries+))

(defun rtcache-at (address)
  "Return cached render-target image id matching guest ADDRESS, or 0."
  (declare (type (unsigned-byte 64) address))
  (unless (= address 0)
    (let ((rc *rtcache*))
      (dotimes (i (+rtcache-entries+))
        (when (and (= (aref (rtc-address rc) i) address)
                   (/= (aref (rtc-image rc) i) 0))
          (return-from rtcache-at (aref (rtc-image rc) i))))))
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
            (aref (rtc-write-gen rc) slot) (+ (aref (rtc-write-gen rc) slot) 1))))
  nil)

(defun rtcache-finish-writeback (slot gva)
  "Notify texcache of GPU writeback at GVA and clear dirty flag for target SLOT."
  (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 64) gva))
  (let ((rc *rtcache*))
    (texcache-wrote gva (aref (rtc-span-bytes rc) slot))
    (setf (aref (rtc-dirty rc) slot) 0))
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
  (let ((rc *rtcache*))
    (dotimes (i (+rtcache-entries+) (+rtcache-entries+))
      (when (and (/= (aref (rtc-image rc) i) 0)
                 (= (aref (rtc-address rc) i) address)
                 (= (aref (rtc-width rc) i) width)
                 (= (aref (rtc-height rc) i) height)
                 (= (aref (rtc-host-fmt rc) i) host-fmt))
        (return-from rtcache-find-match i)))))

(defun rtcache-find-guest (address width height pitch guest-fmt &optional (limit (+rtcache-entries+)))
  "Return active slot in [0, LIMIT) matching (ADDRESS WIDTH HEIGHT PITCH GUEST-FMT), or +RTCACHE-ENTRIES+."
  (declare (type (unsigned-byte 64) address) (type (unsigned-byte 32) width height pitch guest-fmt limit))
  (let ((rc *rtcache*)
        (n (min limit (+rtcache-entries+))))
    (declare (type (unsigned-byte 32) n))
    (dotimes (i n (+rtcache-entries+))
      (when (and (/= (aref (rtc-image rc) i) 0)
                 (= (aref (rtc-address rc) i) address)
                 (= (aref (rtc-width rc) i) width)
                 (= (aref (rtc-height rc) i) height)
                 (= (aref (rtc-pitch rc) i) pitch)
                 (= (aref (rtc-guest-fmt rc) i) guest-fmt))
        (return-from rtcache-find-guest i)))))

(defun rtcache-pick-slot (address)
  "Select slot for ADDRESS: matching address first, else first empty slot, else round-robin eviction."
  (declare (type (unsigned-byte 64) address))
  (let* ((rc *rtcache*)
         (slot (rtc-next rc)))
    (declare (type (unsigned-byte 32) slot))
    (dotimes (i (+rtcache-entries+))
      (when (= (aref (rtc-address rc) i) address)
        (return-from rtcache-pick-slot i)))
    (dotimes (i (+rtcache-entries+))
      (when (= (aref (rtc-image rc) i) 0)
        (return-from rtcache-pick-slot i)))
    (unless (= (aref (rtc-image rc) slot) 0)
      (setf (rtc-next rc) (mod (+ slot 1) (+rtcache-entries+))))
    slot))

(defun rtcache-pick-lru-slot (rc &optional (limit (+rtcache-entries+)))
  "Select slot in [0, LIMIT): first empty slot, else least-recently-used slot (minimum age)."
  (declare (type rtcache rc) (type (unsigned-byte 32) limit))
  (let ((n (min limit (+rtcache-entries+)))
        (oldest 0))
    (declare (type (unsigned-byte 32) n oldest))
    (dotimes (i n)
      (when (= (aref (rtc-image rc) i) 0)
        (return-from rtcache-pick-lru-slot i))
      (when (< (aref (rtc-age rc) i) (aref (rtc-age rc) oldest))
        (setq oldest i)))
    oldest))

(defun rtcache-record (slot image reset-p address width height host-fmt guest-fmt layout pitch tile-mode span-bytes depth-p
                       &optional (aux-image 0) (tag 0) (flags 0) (age 0))
  "Update metadata for render-target cache SLOT and return IMAGE."
  (declare (type (unsigned-byte 32) slot image width height host-fmt guest-fmt pitch aux-image tag flags age)
           (type (unsigned-byte 8) reset-p layout tile-mode depth-p)
           (type (unsigned-byte 64) address span-bytes))
  (let ((rc *rtcache*))
    (setf (aref (rtc-guest-fmt rc) slot) guest-fmt
          (aref (rtc-layout rc) slot) layout
          (aref (rtc-pitch rc) slot) pitch
          (aref (rtc-tile-mode rc) slot) tile-mode
          (aref (rtc-span-bytes rc) slot) span-bytes
          (aref (rtc-depth-p rc) slot) depth-p
          (aref (rtc-aux-image rc) slot) aux-image
          (aref (rtc-tag rc) slot) tag
          (aref (rtc-flags rc) slot) flags
          (aref (rtc-age rc) slot) age)
    (when (/= reset-p 0)
      (setf (aref (rtc-address rc) slot) address
            (aref (rtc-width rc) slot) width
            (aref (rtc-height rc) slot) height
            (aref (rtc-host-fmt rc) slot) host-fmt
            (aref (rtc-image rc) slot) image
            (aref (rtc-dirty rc) slot) 0
            (aref (rtc-write-gen rc) slot) 0)))
  image)

(defun rtcache-dirty-p ()
  "1 when any cached render target is currently dirty, else 0."
  (let ((rc *rtcache*))
    (dotimes (i (+rtcache-entries+) 0)
      (when (and (/= (aref (rtc-image rc) i) 0)
                 (/= (aref (rtc-dirty rc) i) 0))
        (return 1)))))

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

(defmacro do-rtcache-active ((slot &optional (rc '*rtcache*) (limit '(+rtcache-entries+))) &body body)
  "Execute BODY with SLOT bound to each active render-target cache slot in [0, LIMIT)."
  (let ((lim (gensym "LIM")))
    `(let ((,lim (min ,limit (+rtcache-entries+))))
       (declare (type (unsigned-byte 32) ,lim))
       (dotimes (,slot ,lim)
         (when (/= (aref (rtc-image ,rc) ,slot) 0)
           ,@body)))))

(defmacro do-rtcache-overlapping ((slot gva bytes &key dirty-only) &body body)
  "Execute BODY with SLOT bound to each cached render-target slot overlapping [GVA, GVA + BYTES) (all when BYTES = 0)."
  `(dotimes (,slot (+rtcache-entries+))
     (when (and (/= (rtcache-overlaps-p ,slot ,gva ,bytes) 0)
                ,@(when dirty-only `((/= (aref (rtc-dirty *rtcache*) ,slot) 0))))
       ,@body)))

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
