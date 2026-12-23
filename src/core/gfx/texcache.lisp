;;;; texcache.lisp - the generic texture cache: guest textures by their key, made invalid by the writes over them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One cache for every GPU and every host: it names no GPU, no format and
;;;; no host API, so the Vulkan presenter and the Voodoo's (vdpkg.lisp) load
;;;; the same file. A machine's own code derives a texture unit of the
;;;; abstract state (src/core/gfx.lisp, TEXTURE) and asks the cache for it;
;;;; the cache says if the host's copy is still good, and the presenter's
;;;; upload (with its layout shader, sx.lisp) makes a copy that is not.
;;;;
;;;;   key       the guest address, the texel format (its texfmt code), the
;;;;             width, height and depth, the levels, the layout, the
;;;;             layout's tile mode, the row pitch: two textures with one key
;;;;             are the same texture
;;;;   bound     +TEXCACHE-ENTRIES+ entries, fixed by the build. When all are
;;;;             used, the next in turn is taken (round robin): its host image
;;;;             is given back to the caller to free (*TEXCACHE-EVICTED*)
;;;;   valid     an entry holds the write serial of its upload. A write over
;;;;             guest memory (TEXCACHE-WROTE address bytes) gives a new write
;;;;             serial to each page bucket it covers that a reader asked for
;;;;             (the asked flag, below): +TEXCACHE-BUCKETS+
;;;;             buckets of 4 KiB pages, hashed by the page's number (pages
;;;;             that share a bucket make each other invalid: never a stale
;;;;             copy, at worst an upload too many). An entry is invalid when
;;;;             a bucket of its bytes is newer than its upload. Each bucket keeps an
;;;;             asked flag ([SCARLETNX] PR #3183, src/nx/gpu/vk/addr_gens.c and
;;;;             addr_gens.h): TEXCACHE-WROTE bumps and increments TEXCACHE-NOW
;;;;             only for buckets marked asked by TEXCACHE-UPLOADED,
;;;;             TEXCACHE-RANGE-VALID or TEXCACHE-RANGE-NOW, skipping unread
;;;;             buckets and counting both in TCX-BUMPED / TCX-SKIPPED
;;;;
;;;; The writes that reach the cache are those that a machine sends: on the
;;;; Switch, the GPU engines' own (src/dev/gpu/nvgpu/puller.lisp MX-WROTE, which
;;;; src/sys/nx/gpudraw.lisp defines again over TEXCACHE-WROTE). A CPU store
;;;; over a texture is not sent yet: the cache then keeps the old copy.
;;;;
;;;;   (texcache-find address format w h d levels layout tile pitch bytes)
;;;;              -> the entry's index. *TEXCACHE-FRESH* is 1 when the caller
;;;;              must upload (a new entry, or one written since its upload)
;;;;   (texcache-uploaded i)    the upload of entry I is done
;;;;   (texcache-image i)       the host's handle of entry I (the caller's,
;;;;                            SETF it after the upload)
;;;;   (texcache-wrote address bytes)
;;;;   (texcache-range-now address bytes)     mark the range's buckets asked
;;;;                            and return TEXCACHE-NOW (for progs.lisp)
;;;;   (texcache-range-valid address bytes serial)   1 when no write over
;;;;                            the bytes came after SERIAL (TEXCACHE-NOW
;;;;                            or TEXCACHE-RANGE-NOW when their copy was
;;;;                            made): the buckets, for another cache of
;;;;                            guest bytes (progs.lisp)
;;;;   (texcache-reset)         every entry gone (the caller freed the images)
;;;;   (texcache-say)           the counts, said once at the end

(in-package :present)

(defmacro +texcache-entries+ () 2048)
(defmacro +texcache-ht-cap+ () 4096)
(defmacro +texcache-ht-mask+ () 4095)
(defmacro +texcache-buckets+ () 16384)

(defmacro define-texcache-struct ()
  "Define texcache SoA struct with DRAM channel-decorrelating array padding (core:dram-decorrelated-length)."
  (let* ((pad-fn (and (fboundp 'dram-decorrelated-length) #'dram-decorrelated-length))
         (e64 (if pad-fn (funcall pad-fn 2048 8) 2048))
         (e32 (if pad-fn (funcall pad-fn 2048 4) 2048))
         (e8  (if pad-fn (funcall pad-fn 2048 1) 2048))
         (b64 (if pad-fn (funcall pad-fn 16384 8) 16384))
         (b8  (if pad-fn (funcall pad-fn 16384 1) 16384)))
    `(defstruct (texcache (:conc-name tcx-))
       (address (make-array ,e64 :element-type '(unsigned-byte 64) :initial-element 0)
        :type (simple-array (unsigned-byte 64) (,e64)))
       (format (make-array ,e32 :element-type '(unsigned-byte 32) :initial-element 0)
        :type (simple-array (unsigned-byte 32) (,e32)))
       (size (make-array ,e64 :element-type '(unsigned-byte 64) :initial-element 0) ; w | h << 16 | d << 32 | levels << 48
        :type (simple-array (unsigned-byte 64) (,e64)))
       (layout (make-array ,e32 :element-type '(unsigned-byte 32) :initial-element 0) ; layout | tile << 8
        :type (simple-array (unsigned-byte 32) (,e32)))
       (pitch (make-array ,e32 :element-type '(unsigned-byte 32) :initial-element 0)
        :type (simple-array (unsigned-byte 32) (,e32)))
       (bytes (make-array ,e64 :element-type '(unsigned-byte 64) :initial-element 0)
        :type (simple-array (unsigned-byte 64) (,e64)))
       (serial (make-array ,e64 :element-type '(unsigned-byte 64) :initial-element 0)
        :type (simple-array (unsigned-byte 64) (,e64)))
       (hash (make-array ,e64 :element-type '(unsigned-byte 64) :initial-element 0)
        :type (simple-array (unsigned-byte 64) (,e64)))
       (check-serial (make-array ,e64 :element-type '(unsigned-byte 64) :initial-element 0)
        :type (simple-array (unsigned-byte 64) (,e64)))
       (image (make-array ,e32 :element-type '(unsigned-byte 32) :initial-element 0)
        :type (simple-array (unsigned-byte 32) (,e32)))
       (dirty-lo (make-array ,e64 :element-type '(unsigned-byte 64) :initial-element #xFFFFFFFFFFFFFFFF)
        :type (simple-array (unsigned-byte 64) (,e64)))
       (dirty-hi (make-array ,e64 :element-type '(unsigned-byte 64) :initial-element 0)
        :type (simple-array (unsigned-byte 64) (,e64)))
       (used (make-array ,e8 :element-type '(unsigned-byte 8) :initial-element 0)
        :type (simple-array (unsigned-byte 8) (,e8)))
       (pitch-slot (make-array 4 :element-type '(unsigned-byte 32) :initial-element #xFFFFFFFF)
        :type (simple-array (unsigned-byte 32) (4)))
       (pitch-nbands (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
        :type (simple-array (unsigned-byte 32) (4)))
       (pitch-hashes (make-array ,e64 :element-type '(unsigned-byte 64) :initial-element 0)
        :type (simple-array (unsigned-byte 64) (,e64)))
       (pitch-next 0 :type (unsigned-byte 32))
       (bucket (make-array ,b64 :element-type '(unsigned-byte 64) :initial-element 0)
        :type (simple-array (unsigned-byte 64) (,b64)))
       (asked (make-array ,b8 :element-type '(unsigned-byte 8) :initial-element 0)
        :type (simple-array (unsigned-byte 8) (,b8)))
       (ht (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 2048)
        :type (simple-array (unsigned-byte 32) (4096)))
       (count 0 :type (unsigned-byte 32)) (next 0 :type (unsigned-byte 32))
       (now 1 :type (unsigned-byte 64))      ; the write serial: the next write's is one more
       (hits 0 :type (unsigned-byte 32)) (uploads 0 :type (unsigned-byte 32)) (written 0 :type (unsigned-byte 32))
       (evicted 0 :type (unsigned-byte 32))
       (bumped 0 :type (unsigned-byte 64)) (skipped 0 :type (unsigned-byte 64)))))

(define-texcache-struct)

(declaim (type texcache *texcache*) (type (unsigned-byte 32) *texcache-fresh* *texcache-evicted*))
(defparameter *texcache* (make-texcache))
(defparameter *texcache-fresh* 0)       ; 1: the entry TEXCACHE-FIND gave must be uploaded
(defparameter *texcache-evicted* 0)     ; the host image of the entry TEXCACHE-FIND took over, 0 for none

(defun texcache-reset ()
  (let ((c *texcache*))
    (dotimes (b (+texcache-buckets+))
      (setf (aref (tcx-bucket c) b) 0
            (aref (tcx-asked c) b) 0))
    (dotimes (b (+texcache-ht-cap+))
      (setf (aref (tcx-ht c) b) (+texcache-entries+)))
    (dotimes (i (+texcache-entries+))
      (setf (aref (tcx-image c) i) 0 (aref (tcx-hash c) i) 0 (aref (tcx-check-serial c) i) 0
            (aref (tcx-dirty-lo c) i) #xFFFFFFFFFFFFFFFF (aref (tcx-dirty-hi c) i) 0
            (aref (tcx-used c) i) 0
            (aref (tcx-pitch-hashes c) i) 0))
    (dotimes (k 4)
      (setf (aref (tcx-pitch-slot c) k) #xFFFFFFFF (aref (tcx-pitch-nbands c) k) 0))
    (setf (tcx-pitch-next c) 0
          (tcx-count c) 0 (tcx-next c) 0 (tcx-now c) 1 (tcx-hits c) 0 (tcx-uploads c) 0 (tcx-written c) 0
          (tcx-evicted c) 0 (tcx-bumped c) 0 (tcx-skipped c) 0))
  nil)

(defun texcache-pages (address bytes)
  "the number of 4 KiB pages from ADDRESS for BYTES bytes (at least one), at most the buckets'"
  (declare (type (unsigned-byte 64) address bytes))
  (let ((first (ash address -12)) (last (ash (+ address (max bytes 1) -1) -12)))
    (declare (type (unsigned-byte 64) first last))
    (min (+ 1 (- last first)) (+texcache-buckets+))))

(defun texcache-mark (address bytes)
  "mark each page bucket of BYTES bytes from ADDRESS as asked so a write after this read bumps it"
  (declare (type (unsigned-byte 64) address bytes))
  (let* ((c *texcache*) (page (ash address -12)) (n (texcache-pages address bytes)))
    (declare (type (unsigned-byte 64) page n))
    (dotimes (k n)
      (let ((b (logand (+ page k) (- (+texcache-buckets+) 1))))
        (when (= (aref (tcx-asked c) b) 0)
          (setf (aref (tcx-asked c) b) 1)))))
  nil)

(defun texcache-wrote (address bytes)
  "BYTES bytes of guest memory from ADDRESS were written: bump asked buckets and skip unread buckets"
  (declare (type (unsigned-byte 64) address bytes))
  (let* ((c *texcache*) (page (ash address -12)) (n (texcache-pages address bytes)) (now 0) (bumped 0))
    (declare (type (unsigned-byte 64) page n now bumped))
    (dotimes (k n)
      (let ((b (logand (+ page k) (- (+texcache-buckets+) 1))))
        (when (/= (aref (tcx-asked c) b) 0)
          (when (= now 0)
            (setq now (+ (tcx-now c) 1))
            (setf (tcx-now c) now))
          (setf (aref (tcx-asked c) b) 0
                (aref (tcx-bucket c) b) now
                bumped (+ bumped 1)))))
    (setf (tcx-bumped c) (+ (tcx-bumped c) bumped)
          (tcx-skipped c) (+ (tcx-skipped c) (- n bumped))))
  nil)

(defun texcache-range-valid (address bytes serial)
  "1 when no bucket of the BYTES bytes from ADDRESS was written after the write serial SERIAL (TEXCACHE-NOW
   when a copy of them was made): the page buckets of any cache of guest bytes (the program cache's too,
   progs.lisp)"
  (declare (type (unsigned-byte 64) address bytes serial))
  (let* ((c *texcache*) (page (ash address -12)) (n (texcache-pages address bytes)) (ok 1))
    (declare (type (unsigned-byte 64) page n) (type (unsigned-byte 32) ok))
    (dotimes (k n)
      (let ((b (logand (+ page k) (- (+texcache-buckets+) 1))))
        (when (= (aref (tcx-asked c) b) 0) (setf (aref (tcx-asked c) b) 1))
        (when (> (aref (tcx-bucket c) b) serial) (setq ok 0))))
    ok))

(defun texcache-now ()
  "the write serial now: a copy made now is good while no write over its bytes has a later one"
  (tcx-now *texcache*))

(defun texcache-range-now (address bytes)
  "mark each bucket of BYTES bytes from ADDRESS asked and return the write serial now"
  (declare (type (unsigned-byte 64) address bytes))
  (texcache-mark address bytes)
  (tcx-now *texcache*))

(defun texcache-dirty-lo (i)
  (declare (type (unsigned-byte 32) i))
  (aref (tcx-dirty-lo *texcache*) i))

(defun texcache-dirty-hi (i)
  (declare (type (unsigned-byte 32) i))
  (aref (tcx-dirty-hi *texcache*) i))

(defun texcache-clear-dirty (i)
  "Reset the tracked dirty guest byte range for texcache slot I."
  (declare (type (unsigned-byte 32) i))
  (let ((c *texcache*))
    (setf (aref (tcx-dirty-lo c) i) #xFFFFFFFFFFFFFFFF
          (aref (tcx-dirty-hi c) i) 0))
  nil)

(defun texcache-mark-dirty (i lo hi)
  "Expand the dirty guest byte range of texcache slot I to cover [LO, HI)."
  (declare (type (unsigned-byte 32) i) (type (unsigned-byte 64) lo hi))
  (let ((c *texcache*))
    (when (< lo (aref (tcx-dirty-lo c) i))
      (setf (aref (tcx-dirty-lo c) i) lo))
    (when (> hi (aref (tcx-dirty-hi c) i))
      (setf (aref (tcx-dirty-hi c) i) hi)))
  nil)

(defun texcache-dirty-row-band (dlo dhi level-gva level-bytes lrows bl lwb bh lpitch)
  "Convert dirty guest byte range [DLO, DHI) into a dirty block-row band [ROW0, ROW1) for a 2D texture level at
   [LEVEL-GVA, LEVEL-GVA + LEVEL-BYTES) with LROWS block-rows. BL /= 0 selects tiled 64B x (8 << BH) block-linear
   strips (row width LWB bytes); BL = 0 selects pitch-linear rows (stride LPITCH bytes).
   Returns (values 0 0) when the level does not overlap [DLO, DHI)."
  (declare (type (unsigned-byte 64) dlo dhi level-gva level-bytes)
           (type (unsigned-byte 32) lrows lwb bh lpitch)
           (type (unsigned-byte 8) bl))
  (when (or (= lrows 0) (= level-bytes 0) (>= dlo dhi))
    (return-from texcache-dirty-row-band (values 0 0)))
  (when (and (= dlo 0) (= dhi #xFFFFFFFFFFFFFFFF))
    (return-from texcache-dirty-row-band (values 0 lrows)))
  (let ((level-end (wrap 64 (+ level-gva level-bytes))))
    (declare (type (unsigned-byte 64) level-end))
    (when (or (<= dhi level-gva) (>= dlo level-end))
      (return-from texcache-dirty-row-band (values 0 0)))
    (let ((rel-lo (if (> dlo level-gva) (- dlo level-gva) 0))
          (rel-hi (if (< dhi level-end) (- dhi level-gva) level-bytes)))
      (declare (type (unsigned-byte 64) rel-lo rel-hi))
      (when (>= rel-lo rel-hi)
        (return-from texcache-dirty-row-band (values 0 0)))
      (if (/= bl 0)
          (let* ((gobs-x (ash (+ lwb 63) -6))
                 (blk-rows (ash 8 bh))
                 (row-blk-bytes (* (the (unsigned-byte 64) gobs-x) (ash 512 bh))))
            (declare (type (unsigned-byte 32) gobs-x blk-rows)
                     (type (unsigned-byte 64) row-blk-bytes))
            (when (= row-blk-bytes 0)
              (return-from texcache-dirty-row-band (values 0 lrows)))
            (let* ((by0 (floor rel-lo row-blk-bytes))
                   (by1 (floor (+ rel-hi row-blk-bytes -1) row-blk-bytes))
                   (row0 (min lrows (* (wrap 32 by0) blk-rows)))
                   (row1 (min lrows (* (wrap 32 by1) blk-rows))))
              (declare (type (unsigned-byte 64) by0 by1)
                       (type (unsigned-byte 32) row0 row1))
              (if (>= row0 row1) (values 0 0) (values row0 row1))))
          (let ((p64 lpitch))
            (declare (type (unsigned-byte 64) p64))
            (when (= p64 0)
              (return-from texcache-dirty-row-band (values 0 lrows)))
            (let ((row0 (min lrows (wrap 32 (floor rel-lo p64))))
                  (row1 (min lrows (wrap 32 (floor (+ rel-hi p64 -1) p64)))))
              (declare (type (unsigned-byte 32) row0 row1))
              (if (>= row0 row1) (values 0 0) (values row0 row1))))))))

(defun texcache-pitch-find (slot)
  "Pitch-band hash slot for texcache entry SLOT, or 4 if none."
  (declare (type (unsigned-byte 32) slot))
  (let ((c *texcache*))
    (dotimes (k 4 4)
      (when (= (aref (tcx-pitch-slot c) k) slot)
        (return-from texcache-pitch-find k)))))

(defun texcache-pitch-alloc (slot nbands)
  "Allocate or reset a pitch-band hash slot for texcache entry SLOT with NBANDS bands -> 0..3."
  (declare (type (unsigned-byte 32) slot nbands))
  (let ((c *texcache*)
        (k (texcache-pitch-find slot)))
    (declare (type (unsigned-byte 32) k))
    (when (= k 4)
      (setq k (tcx-pitch-next c))
      (setf (tcx-pitch-next c) (mod (+ k 1) 4)))
    (setf (aref (tcx-pitch-slot c) k) slot
          (aref (tcx-pitch-nbands c) k) nbands)
    (dotimes (b 64)
      (setf (aref (tcx-pitch-hashes c) (+ (* k 64) b)) 0))
    k))

(defun texcache-pitch-drop (slot)
  "Clear any pitch-band hash slot belonging to texcache entry SLOT."
  (declare (type (unsigned-byte 32) slot))
  (let ((c *texcache*))
    (dotimes (k 4)
      (when (= (aref (tcx-pitch-slot c) k) slot)
        (setf (aref (tcx-pitch-slot c) k) #xFFFFFFFF
              (aref (tcx-pitch-nbands c) k) 0))))
  nil)

(defun texcache-pitch-nbands (pslot)
  (declare (type (unsigned-byte 32) pslot))
  (aref (tcx-pitch-nbands *texcache*) pslot))

(defun texcache-pitch-hash (pslot b)
  (declare (type (unsigned-byte 32) pslot b))
  (aref (tcx-pitch-hashes *texcache*) (+ (* pslot 64) b)))

(defun texcache-set-pitch-hash (pslot b hash)
  (declare (type (unsigned-byte 32) pslot b) (type (unsigned-byte 64) hash))
  (setf (aref (tcx-pitch-hashes *texcache*) (+ (* pslot 64) b)) hash)
  nil)

(defmacro texcache-mark-dirty-range (gva bytes &optional translate-fn)
  "Mark cached textures overlapping [GVA, GVA + BYTES) dirty (including physical aliases via TRANSLATE-FN) and invalidate buckets."
  (let ((tc (gensym "TC")) (g (gensym "G")) (n (gensym "N")) (end (gensym "END"))
        (w-tr (gensym "WTR")) (w-cpu (gensym "WCPU")) (w-cend (gensym "WCEND"))
        (i (gensym "I")) (tb (gensym "TB")) (ts (gensym "TS")) (te (gensym "TE"))
        (lo (gensym "LO")) (hi (gensym "HI"))
        (t-tr (gensym "TTR")) (t-cpu (gensym "TCPU")) (t-cend (gensym "TCEND"))
        (olo (gensym "OLO")) (ohi (gensym "OHI")))
    `(let* ((,tc *texcache*) (,g ,gva) (,n ,bytes) (,end (wrap 64 (+ ,g ,n)))
            (,w-tr ,(if translate-fn `(if (> ,n 0) (,translate-fn ,g) 0) 0))
            (,w-cpu (if (/= ,w-tr 0) (ldb (byte 39 0) ,w-tr) 0))
            (,w-cend (if (/= ,w-tr 0) (wrap 64 (+ ,w-cpu ,n)) 0)))
       (declare (type (unsigned-byte 64) ,g ,n ,end ,w-tr ,w-cpu ,w-cend))
       (when (> ,n 0)
         (dotimes (,i (tcx-count ,tc))
           (when (/= (aref (tcx-image ,tc) ,i) 0)
             (let* ((,tb (aref (tcx-address ,tc) ,i))
                    (,ts (aref (tcx-bytes ,tc) ,i))
                    (,te (wrap 64 (+ ,tb ,ts))))
               (declare (type (unsigned-byte 64) ,tb ,ts ,te))
               (cond
                 ((and (> ,ts 0) (< ,g ,te) (< ,tb ,end))
                  (let ((,lo (if (> ,g ,tb) ,g ,tb))
                        (,hi (if (< ,end ,te) ,end ,te)))
                    (declare (type (unsigned-byte 64) ,lo ,hi))
                    (texcache-mark-dirty ,i ,lo ,hi)))
                 ,@(when translate-fn
                     `(((and (> ,ts 0) (/= ,w-tr 0))
                        (let ((,t-tr (,translate-fn ,tb)))
                          (declare (type (unsigned-byte 64) ,t-tr))
                          (when (/= ,t-tr 0)
                            (let* ((,t-cpu (ldb (byte 39 0) ,t-tr))
                                   (,t-cend (wrap 64 (+ ,t-cpu ,ts))))
                              (declare (type (unsigned-byte 64) ,t-cpu ,t-cend))
                              (when (and (< ,w-cpu ,t-cend) (< ,t-cpu ,w-cend))
                                (let* ((,olo (if (> ,w-cpu ,t-cpu) (- ,w-cpu ,t-cpu) 0))
                                       (,ohi (if (< ,w-cend ,t-cend) (- ,w-cend ,t-cpu) ,ts))
                                       (,lo (wrap 64 (+ ,tb ,olo)))
                                       (,hi (wrap 64 (+ ,tb ,ohi))))
                                  (declare (type (unsigned-byte 64) ,olo ,ohi ,lo ,hi))
                                  (texcache-mark-dirty ,i ,lo ,hi)
                                  (texcache-wrote ,lo (- ,hi ,lo)))))))))))))))
       (texcache-wrote ,g ,n)
       nil)))

(defun texcache-valid (i)
  "1 when no bucket of entry I's bytes was written after its upload"
  (declare (type (unsigned-byte 32) i))
  (let ((c *texcache*))
    (texcache-range-valid (aref (tcx-address c) i) (aref (tcx-bytes c) i) (aref (tcx-serial c) i))))

(defun texcache-hash-bucket (address format size lt pitch bytes)
  "0..511 open-addressed hash bucket for texcache key"
  (declare (type (unsigned-byte 64) address size bytes) (type (unsigned-byte 32) format lt pitch))
  (let ((h (logxor (ash address -4) (logxor size (logxor bytes (logior format (ash lt 32)) (ash pitch 16))))))
    (declare (type (unsigned-byte 64) h))
    (setq h (logxor h (ash h -33)))
    (setq h (wrap 64 (* h #xFF51AFD7ED558CCD)))
    (logand (ash h -32) (+texcache-ht-mask+))))

(defun texcache-ht-insert (c idx address format size lt pitch bytes)
  (declare (type texcache c) (type (unsigned-byte 32) idx format lt pitch) (type (unsigned-byte 64) address size bytes))
  (let ((ht (tcx-ht c))
        (b (texcache-hash-bucket address format size lt pitch bytes)))
    (declare (type (unsigned-byte 32) b))
    (dotimes (step (+texcache-ht-cap+))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type (unsigned-byte 32) cur))
        (when (or (= cur (+texcache-entries+)) (= cur idx))
          (setf (aref ht b) idx)
          (return-from texcache-ht-insert nil)))
      (setq b (logand (+ b 1) (+texcache-ht-mask+)))))
  nil)

(defun texcache-ht-remove (c idx address format size lt pitch bytes)
  "Remove IDX from tcx-ht using backward-shift deletion so no tombstones accumulate."
  (declare (type texcache c) (type (unsigned-byte 32) idx format lt pitch) (type (unsigned-byte 64) address size bytes))
  (let ((ht (tcx-ht c))
        (b (texcache-hash-bucket address format size lt pitch bytes))
        (hole (+texcache-ht-cap+)))
    (declare (type (unsigned-byte 32) b hole))
    (dotimes (step (+texcache-ht-cap+))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type (unsigned-byte 32) cur))
        (when (= cur (+texcache-entries+)) (return-from texcache-ht-remove nil))
        (when (= cur idx) (setq hole b) (return)))
      (setq b (logand (+ b 1) (+texcache-ht-mask+))))
    (when (< hole (+texcache-ht-cap+))
      (setf (aref ht hole) (+texcache-entries+))
      (let ((cur-b (logand (+ hole 1) (+texcache-ht-mask+))))
        (declare (type (unsigned-byte 32) cur-b))
        (dotimes (step (+texcache-ht-cap+))
          (declare (ignore step))
          (let ((e (aref ht cur-b)))
            (declare (type (unsigned-byte 32) e))
            (when (= e (+texcache-entries+)) (return))
            (let* ((home (texcache-hash-bucket (aref (tcx-address c) e) (aref (tcx-format c) e)
                                               (aref (tcx-size c) e) (aref (tcx-layout c) e)
                                               (aref (tcx-pitch c) e) (aref (tcx-bytes c) e)))
                   (dist-cur (logand (- cur-b home) (+texcache-ht-mask+)))
                   (dist-hole (logand (- hole home) (+texcache-ht-mask+))))
              (declare (type (unsigned-byte 32) home dist-cur dist-hole))
              (when (< dist-hole dist-cur)
                (setf (aref ht hole) e
                      (aref ht cur-b) (+texcache-entries+)
                      hole cur-b))))
          (setq cur-b (logand (+ cur-b 1) (+texcache-ht-mask+)))))))
  nil)

(defun texcache-find (address format width height depth levels layout tile pitch bytes)
  "the entry of the texture of this key (made when there is none) -> its index; *TEXCACHE-FRESH* 1 when it must be
   uploaded, *TEXCACHE-EVICTED* the host image of the entry it took over"
  (declare (type (unsigned-byte 64) address bytes)
           (type (unsigned-byte 32) format width height depth levels layout tile pitch))
  (let* ((c *texcache*)
         (size (logior (logand width #xFFFF) (ash (logand height #xFFFF) 16) (ash (logand depth #xFFFF) 32)
                       (ash (logand levels #xFFFF) 48)))
         (lt (logior (logand layout #xFF) (ash (logand tile #xFFFFFF) 8)))
         (found (+texcache-entries+)))
    (declare (type (unsigned-byte 64) size) (type (unsigned-byte 32) lt found))
    (setq *texcache-evicted* 0)
    (let ((ht (tcx-ht c))
          (b (texcache-hash-bucket address format size lt pitch bytes)))
      (declare (type (unsigned-byte 32) b))
      (dotimes (step (+texcache-ht-cap+))
        (declare (ignore step))
        (let ((i (aref ht b)))
          (declare (type (unsigned-byte 32) i))
          (when (= i (+texcache-entries+)) (return))
          (when (and (= (aref (tcx-address c) i) address) (= (aref (tcx-format c) i) format)
                     (= (aref (tcx-size c) i) size) (= (aref (tcx-layout c) i) lt)
                     (= (aref (tcx-pitch c) i) pitch) (= (aref (tcx-bytes c) i) bytes))
            (setq found i)
            (return)))
        (setq b (logand (+ b 1) (+texcache-ht-mask+)))))
    (cond
      ((< found (+texcache-entries+))
       (setf (aref (tcx-used c) found) 1)
       (if (= (texcache-valid found) 1)
           (setf *texcache-fresh* 0 (tcx-hits c) (+ (tcx-hits c) 1))
           (setf *texcache-fresh* 1 (tcx-written c) (+ (tcx-written c) 1)))
       found)
      (t
       (let* ((evicting (>= (tcx-count c) (+texcache-entries+)))
              (i (if (not evicting)
                     (prog1 (tcx-count c) (setf (tcx-count c) (+ (tcx-count c) 1)))
                     (let ((cur (tcx-next c)))
                       (declare (type (unsigned-byte 32) cur))
                       (dotimes (step (+texcache-entries+))
                         (declare (ignore step))
                         (if (/= (aref (tcx-used c) cur) 0)
                             (setf (aref (tcx-used c) cur) 0
                                   cur (mod (+ cur 1) (+texcache-entries+)))
                             (return)))
                       (setf (tcx-next c) (mod (+ cur 1) (+texcache-entries+))
                             (tcx-evicted c) (+ (tcx-evicted c) 1))
                       cur))))
         (declare (type (unsigned-byte 32) i))
         (when evicting
           (texcache-ht-remove c i (aref (tcx-address c) i) (aref (tcx-format c) i) (aref (tcx-size c) i)
                               (aref (tcx-layout c) i) (aref (tcx-pitch c) i) (aref (tcx-bytes c) i)))
         (setf *texcache-evicted* (aref (tcx-image c) i)
               (aref (tcx-image c) i) 0
               (aref (tcx-address c) i) address (aref (tcx-format c) i) format (aref (tcx-size c) i) size
               (aref (tcx-layout c) i) lt (aref (tcx-pitch c) i) pitch (aref (tcx-bytes c) i) bytes
               (aref (tcx-serial c) i) 0
               (aref (tcx-hash c) i) 0
               (aref (tcx-check-serial c) i) 0
               (aref (tcx-dirty-lo c) i) #xFFFFFFFFFFFFFFFF
               (aref (tcx-dirty-hi c) i) 0
               (aref (tcx-used c) i) 1
               *texcache-fresh* 1)
         (texcache-ht-insert c i address format size lt pitch bytes)
         (texcache-pitch-drop i)
         i)))))

(defun texcache-uploaded (i)
  "entry I's upload is done: mark its buckets asked and record the write serial until a write over its bytes"
  (declare (type (unsigned-byte 32) i))
  (let ((c *texcache*))
    (texcache-mark (aref (tcx-address c) i) (aref (tcx-bytes c) i))
    (setf (aref (tcx-serial c) i) (tcx-now c) (tcx-uploads c) (+ (tcx-uploads c) 1)))
  nil)

(defun texcache-image (i)
  "the host's handle of entry I's copy, 0 for none"
  (declare (type (unsigned-byte 32) i))
  (aref (tcx-image *texcache*) i))

(defun texcache-set-image (i image)
  (declare (type (unsigned-byte 32) i image))
  (setf (aref (tcx-image *texcache*) i) image)
  nil)

(defun texcache-hash (i)
  (declare (type (unsigned-byte 32) i))
  (aref (tcx-hash *texcache*) i))

(defun texcache-set-hash (i hash)
  (declare (type (unsigned-byte 32) i) (type (unsigned-byte 64) hash))
  (setf (aref (tcx-hash *texcache*) i) hash)
  nil)

(defun texcache-check-serial (i)
  (declare (type (unsigned-byte 32) i))
  (aref (tcx-check-serial *texcache*) i))

(defun texcache-set-check-serial (i serial)
  (declare (type (unsigned-byte 32) i) (type (unsigned-byte 64) serial))
  (setf (aref (tcx-check-serial *texcache*) i) serial)
  nil)

(defun texcache-invalidate (i)
  "mark cached texture entry I stale so the caller re-uploads it"
  (declare (type (unsigned-byte 32) i) (ignore i))
  (let ((c *texcache*))
    (setf *texcache-fresh* 1 (tcx-written c) (+ (tcx-written c) 1)))
  nil)

(defmacro texcache-recheck-hash (slot size sync-gen hash-expr &optional (max-bytes (* 4 1024 1024)))
  "When cached texture SLOT is up to MAX-BYTES and hasn't been verified at SYNC-GEN, compare HASH-EXPR and invalidate on mismatch."
  `(when (and (= *texcache-fresh* 0) (<= ,size ,max-bytes)
              (/= (texcache-check-serial ,slot) ,sync-gen))
     (let ((cur-hash ,hash-expr))
       (declare (type (unsigned-byte 64) cur-hash))
       (when (/= cur-hash (texcache-hash ,slot))
         (texcache-mark-dirty ,slot 0 #xFFFFFFFFFFFFFFFF)
         (texcache-invalidate ,slot))
       (texcache-set-check-serial ,slot ,sync-gen))))

(defun texcache-sync-gen (uploads jobs now)
  "Non-zero generation key used to revalidate CPU-writable texture cache entries."
  (declare (type (unsigned-byte 32) uploads) (type (unsigned-byte 64) jobs now))
  (let ((g (wrap 64 (+ 1 (logxor uploads (ash jobs 20) (ash now 36))))))
    (declare (type (unsigned-byte 64) g))
    (if (= g 0) 1 g)))

(defun texcache-say ()
  (let ((c *texcache*))
    (host-write-string "present: textures ") (host-write-udec (tcx-count c))
    (host-write-string " of ") (host-write-udec (+texcache-entries+))
    (host-write-string ", uploads ") (host-write-udec (tcx-uploads c))
    (host-write-string ", hits ") (host-write-udec (tcx-hits c))
    (host-write-string ", written over ") (host-write-udec (tcx-written c))
    (host-write-string ", taken over ") (host-write-udec (tcx-evicted c))
    (host-newline))
  nil)

(defun rtcache-finish-writeback (slot gva &optional (mark-dirty t))
  "Notify texcache of GPU writeback at GVA (unless MARK-DIRTY is nil because caller already invalidated with translation) and clear dirty flag for target SLOT."
  (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 64) gva))
  (let ((rc *rtcache*))
    (when mark-dirty
      (texcache-mark-dirty-range gva (aref (rtc-span-bytes rc) slot)))
    (setf (aref (rtc-dirty rc) slot) 0)
    (core:rtcache-dirty-remove rc slot))
  nil)
