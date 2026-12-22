;;;; paircache.lisp - what a GPU's pair onto Vulkan keeps between draws: its shader modules, samplers, image views, decoded textures, a dummy image.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The pairs src/isel/picavk.lisp (the 3DS's PICA200) and src/isel/gxvk.lisp
;;;; (the GameCube's GX) each keep one PAIR-CACHE: shader modules by the key
;;;; of the state they were written from (64; the vertex shader, made first,
;;;; keeps slot 0 when the cache is full), VkSamplers by the key of a
;;;; sampler's fields (32), image views by image (64), decoded textures by
;;;; address and key (32, each checked against a hash of its bytes once a
;;;; frame by the pair: a full cache replaces one not used this frame), the
;;;; descriptor writes of a draw's textures, and a 1 x 1 image for a unit
;;;; nothing samples. What a pair hashes and decodes is its own; what each reads
;;;; back or loads of a depth image, its texels as integers, is shared.

(in-package :present)

(defmacro pair-modules () 64)
(defmacro pair-textures () 1024)
(defmacro pair-tex-ht-cap () 2048)
(defmacro pair-tex-ht-mask () 2047)
(defmacro pair-samplers () 128)
(defmacro pair-views () 2048)
(defmacro pair-view-ht-cap () 4096)
(defmacro pair-view-ht-mask () 4095)
(defmacro pair-cs-pipes () 64)

(defstruct (pair-cache (:conc-name pc-))
  (mod-key (make-array 64 :element-type 'u64 :initial-element 0) :type (simple-array u64 (64)))
  (mod-handle (make-array 64 :element-type 'u64 :initial-element 0) :type (simple-array u64 (64)))
  (mod-count 0 :type u32) (mod-next 0 :type u32)
  (cs-key (make-array 64 :element-type 'u64 :initial-element 0) :type (simple-array u64 (64)))
  (cs-pipe (make-array 64 :element-type 'u64 :initial-element 0) :type (simple-array u64 (64)))
  (cs-count 0 :type u32) (cs-next 0 :type u32)
  (tex-key (make-array 1024 :element-type 'u64 :initial-element 0) :type (simple-array u64 (1024)))
  (tex-hash (make-array 1024 :element-type 'u64 :initial-element 0) :type (simple-array u64 (1024)))
  (tex-address (make-array 1024 :element-type 'u64 :initial-element 0) :type (simple-array u64 (1024)))
  (tex-image (make-array 1024 :element-type 'u32 :initial-element 0) :type (simple-array u32 (1024)))
  (tex-vkformat (make-array 1024 :element-type 'u32 :initial-element 0) :type (simple-array u32 (1024)))
  (tex-checked (make-array 1024 :element-type 'u32 :initial-element 0) :type (simple-array u32 (1024)))
  (tex-ht (make-array 2048 :element-type 'u32 :initial-element 1024) :type (simple-array u32 (2048)))
  (tex-last 1024 :type u32)
  (tex-count 0 :type u32) (tex-next 0 :type u32)
  (tex-uploads 0 :type u32) (tex-hits 0 :type u32) (tex-rtt 0 :type u32) (tex-full 0 :type u32) (tex-failed 0 :type u32)
  (smp-key (make-array 128 :element-type 'u64 :initial-element 0) :type (simple-array u64 (128)))
  (smp-handle (make-array 128 :element-type 'u64 :initial-element 0) :type (simple-array u64 (128)))
  (smp-count 0 :type u32) (smp-next 0 :type u32)
  (view-key (make-array 2048 :element-type 'u64 :initial-element 0) :type (simple-array u64 (2048)))
  (view-handle (make-array 2048 :element-type 'u64 :initial-element 0) :type (simple-array u64 (2048)))
  (view-image (make-array 2048 :element-type 'u32 :initial-element 0) :type (simple-array u32 (2048)))
  (view-ht (make-array 4096 :element-type 'u32 :initial-element 2048) :type (simple-array u32 (4096)))
  (view-last 2048 :type u32)
  (view-count 0 :type u32) (view-next 0 :type u32)
  (dummy 0 :type u32)
  ;; a draw's textures: per binding its view, sampler and layout
  (views (make-array 20 :element-type 'u64 :initial-element 0) :type (simple-array u64 (20)))
  (samplers (make-array 20 :element-type 'u64 :initial-element 0) :type (simple-array u64 (20)))
  (layouts (make-array 20 :element-type 'u32 :initial-element 0) :type (simple-array u32 (20)))
  ;; a compute dispatch's storage images and buffer upload offsets
  (sto-image (make-array 4 :element-type 'u32 :initial-element 0) :type (simple-array u32 (4)))
  (sto-target (make-array 4 :element-type 'u32 :initial-element 0) :type (simple-array u32 (4)))
  (sto-view (make-array 4 :element-type 'u64 :initial-element 0) :type (simple-array u64 (4)))
  (cs-buf-off (make-array 32 :element-type 'u32 :initial-element 0) :type (simple-array u32 (32)))
  ;; a draw's vertex buffer offsets and 64-slot per-run vertex array upload reuse cache
  (vb-offsets (make-array 16 :element-type 'u32 :initial-element 0) :type (simple-array u32 (16)))
  (vb-count 0 :type u32)
  (va-address (make-array 64 :element-type 'u32 :initial-element 0) :type (simple-array u32 (64)))
  (va-count (make-array 64 :element-type 'u32 :initial-element 0) :type (simple-array u32 (64)))
  (va-stride (make-array 64 :element-type 'u32 :initial-element 0) :type (simple-array u32 (64)))
  (va-format (make-array 64 :element-type 'u32 :initial-element 0) :type (simple-array u32 (64)))
  (va-offset (make-array 64 :element-type 'u32 :initial-element #xFFFFFFFF) :type (simple-array u32 (64)))
  (va-run (make-array 64 :element-type 'u32 :initial-element 0) :type (simple-array u32 (64)))
  (va-writes (make-array 64 :element-type 'u32 :initial-element 0) :type (simple-array u32 (64)))
  (va-uploads (make-array 64 :element-type 'u32 :initial-element 0) :type (simple-array u32 (64)))
  ;; small CPU-visible (main-memory) render targets pending flip/sync write-back
  (main-addrs (make-array 8 :element-type 'u64 :initial-element 0) :type (simple-array u64 (8)))
  (main-count 0 :type u32))

(defun pair-tex-ht-reset (c)
  "Clear PC-TEX-HT and MRU hint on C."
  (declare (type pair-cache c))
  (setf (pc-tex-last c) (pair-textures))
  (let ((ht (pc-tex-ht c)))
    (dotimes (b (pair-tex-ht-cap)) (setf (aref ht b) (pair-textures))))
  nil)

(defun pair-view-ht-reset (c)
  "Clear PC-VIEW-HT and MRU hint on C."
  (declare (type pair-cache c))
  (setf (pc-view-last c) (pair-views))
  (let ((ht (pc-view-ht c)))
    (dotimes (b (pair-view-ht-cap)) (setf (aref ht b) (pair-views))))
  nil)

(defun pair-cache-open (c)
  "the presenter opened: everything the cache held is gone with the old device"
  (declare (type pair-cache c))
  (setf (pc-mod-count c) 0 (pc-mod-next c) 0 (pc-cs-count c) 0 (pc-cs-next c) 0
        (pc-tex-count c) 0 (pc-tex-next c) 0 (pc-tex-uploads c) 0 (pc-tex-hits c) 0
        (pc-tex-rtt c) 0 (pc-tex-full c) 0 (pc-tex-failed c) 0
        (pc-smp-count c) 0 (pc-smp-next c) 0 (pc-view-count c) 0 (pc-view-next c) 0 (pc-dummy c) 0
        (pc-vb-count c) 0 (pc-main-count c) 0)
  (pair-tex-ht-reset c)
  (pair-view-ht-reset c)
  (dotimes (i 64) (setf (aref (pc-va-offset c) i) #xFFFFFFFF))
  nil)

(defun pair-cache-close (c p)
  "the presenter is closing: the modules, views, samplers and textures destroyed"
  (declare (type pair-cache c) (type present p))
  (dotimes (i (pc-mod-count c))
    (unless (= (aref (pc-mod-handle c) i) 0) (host-vk-destroy-shader-module (pr-device p) (aref (pc-mod-handle c) i) 0))
    (setf (aref (pc-mod-handle c) i) 0 (aref (pc-mod-key c) i) 0))
  (dotimes (i (pc-cs-count c))
    (unless (= (aref (pc-cs-pipe c) i) 0) (host-vk-destroy-pipeline (pr-device p) (aref (pc-cs-pipe c) i) 0))
    (setf (aref (pc-cs-pipe c) i) 0 (aref (pc-cs-key c) i) 0))
  (dotimes (i (pc-view-count c))
    (unless (= (aref (pc-view-handle c) i) 0) (vk-destroy-image-view (pr-device p) (aref (pc-view-handle c) i)))
    (setf (aref (pc-view-handle c) i) 0 (aref (pc-view-image c) i) 0))
  (dotimes (i (pc-smp-count c))
    (unless (= (aref (pc-smp-handle c) i) 0) (vk-destroy-sampler (pr-device p) (aref (pc-smp-handle c) i)))
    (setf (aref (pc-smp-handle c) i) 0 (aref (pc-smp-key c) i) 0))
  (dotimes (i (pc-tex-count c))
    (unless (= (aref (pc-tex-image c) i) 0) (host-vkp-image-free (aref (pc-tex-image c) i)))
    (setf (aref (pc-tex-image c) i) 0 (aref (pc-tex-address c) i) 0 (aref (pc-tex-key c) i) 0
          (aref (pc-tex-vkformat c) i) 0))
  (setf (pc-mod-count c) 0 (pc-cs-count c) 0 (pc-cs-next c) 0
        (pc-view-count c) 0 (pc-view-next c) 0 (pc-tex-count c) 0 (pc-tex-next c) 0
        (pc-tex-uploads c) 0 (pc-tex-hits c) 0
        (pc-tex-rtt c) 0 (pc-tex-full c) 0 (pc-tex-failed c) 0
        (pc-smp-count c) 0 (pc-dummy c) 0)
  (pair-tex-ht-reset c)
  (pair-view-ht-reset c)
  nil)

;;; ---- modules --------------------------------------------------------------------------------------

(defun pair-module-find (c key)
  "the module of KEY -> its slot + 1, 0 when the cache has none"
  (declare (type pair-cache c) (type u64 key))
  (dotimes (i (pc-mod-count c) 0)
    (when (= (aref (pc-mod-key c) i) key) (return (+ i 1)))))

(defun pair-module-store (c p key handle &optional (keep-first 1))
  "the module HANDLE of KEY kept -> its slot + 1; when KEEP-FIRST = 1 a full cache replaces from slot 1
   (the vertex shader, made first, keeps slot 0), else from slot 0, destroying what it replaces"
  (declare (type pair-cache c) (type present p) (type u64 key handle) (type u1 keep-first))
  (let* ((base keep-first)
         (span (- (pair-modules) base))
         (slot (if (< (pc-mod-count c) (pair-modules))
                   (prog1 (pc-mod-count c) (setf (pc-mod-count c) (+ (pc-mod-count c) 1)))
                   (prog1 (+ base (pc-mod-next c)) (setf (pc-mod-next c) (mod (+ (pc-mod-next c) 1) span))))))
    (declare (type u32 base span slot))
    (let ((old (aref (pc-mod-handle c) slot)))
      (declare (type u64 old))
      (unless (= old 0) (host-vk-destroy-shader-module (pr-device p) old 0)))
    (setf (aref (pc-mod-key c) slot) key (aref (pc-mod-handle c) slot) handle)
    (+ slot 1)))

(defun pair-cs-pipeline (c key module)
  "compute pipeline of MODULE cached in C by KEY -> its handle, 0 on failure"
  (declare (type pair-cache c) (type u64 key module))
  (dotimes (i (pc-cs-count c))
    (when (= (aref (pc-cs-key c) i) key) (return-from pair-cs-pipeline (aref (pc-cs-pipe c) i))))
  (let ((h (host-vkp-compute-pipeline module)))
    (unless (= h 0)
      (let ((slot (if (< (pc-cs-count c) (pair-cs-pipes))
                      (prog1 (pc-cs-count c) (setf (pc-cs-count c) (+ (pc-cs-count c) 1)))
                      (prog1 (pc-cs-next c) (setf (pc-cs-next c) (mod (+ (pc-cs-next c) 1) (pair-cs-pipes)))))))
        (setf (aref (pc-cs-key c) slot) key (aref (pc-cs-pipe c) slot) h)))
    h))

(defmacro define-pair-module (name cache maker g fragment-key pair)
  "(NAME p G kind): the vertex shader (KIND 0) or the fragment shader of state G -> its slot + 1 in CACHE, 0 on
   failure (said, as PAIR's); made by (MAKER arena device G kind), the fragment shader kept by FRAGMENT-KEY, a
   form of the caller's symbol G"
  `(defun ,name (p ,g kind)
     (declare (type present p) (type gfx ,g) (type u8 kind))
     (let* ((key (if (= kind 0) 1 ,fragment-key)) (found (pair-module-find ,cache key)))
       (declare (type u64 key) (type u32 found))
       (unless (= found 0) (return-from ,name found))
       (let ((h (,maker *present-arena* (pr-device p) ,g kind)))
         (declare (type u64 h))
         (vka-reset *present-arena*)
         (when (= h 0)
           (host-write-string (if (= kind 0)
                                  ,(concatenate 'string pair ": the vertex shader could not be made")
                                  ,(concatenate 'string pair ": a fragment shader could not be made")))
           (host-newline)
           (return-from ,name 0))
         (pair-module-store ,cache p key h)))))

(defun pair-module-at (c i)
  (declare (type pair-cache c) (type u32 i))
  (aref (pc-mod-handle c) i))

;;; ---- samplers -------------------------------------------------------------------------------------

(defun pair-sampler-key (c p g u key)
  "the VkSampler of state G's sampler U keyed by KEY, from cache C or made (0 on failure)"
  (declare (type pair-cache c) (type present p) (type gfx g) (type u8 u) (type u64 key))
  (dotimes (i (pc-smp-count c))
    (when (= (aref (pc-smp-key c) i) key) (return-from pair-sampler-key (aref (pc-smp-handle c) i))))
  (let ((s (vk-emit-sampler *present-arena* (pr-device p) g u)))
    (vka-reset *present-arena*)
    (unless (= s 0)
      (let ((slot (if (< (pc-smp-count c) (pair-samplers))
                      (prog1 (pc-smp-count c) (setf (pc-smp-count c) (+ (pc-smp-count c) 1)))
                      (prog1 (pc-smp-next c) (setf (pc-smp-next c) (mod (+ (pc-smp-next c) 1) (pair-samplers)))))))
        (setf (aref (pc-smp-key c) slot) key (aref (pc-smp-handle c) slot) s)))
    s))

(defun pair-sampler (c p g u)
  "the VkSampler of state G's sampler U, from the cache or made (0 on failure)"
  (declare (type pair-cache c) (type present p) (type gfx g) (type u8 u))
  (let* ((k0 (present-mix (present-mix #xCBF29CE484222325
                                       (logior (gfx-ref g sampler u address-u)
                                               (ash (gfx-ref g sampler u address-v) 8)
                                               (ash (gfx-ref g sampler u address-w) 16)
                                               (ash (gfx-ref g sampler u min-filter) 24)
                                               (ash (gfx-ref g sampler u mag-filter) 32)
                                               (ash (gfx-ref g sampler u mipmap-mode) 40)
                                               (ash (gfx-ref g sampler u compare-enable) 48)
                                               (ash (gfx-ref g sampler u compare) 49)
                                               (ash (gfx-ref g sampler u reduction) 53)
                                               (ash (gfx-ref g texture u unnormalized) 56)))
                          (logior (f32-bits (gfx-ref g sampler u border-r)) (ash (f32-bits (gfx-ref g sampler u border-a)) 32))))
         (k1 (present-mix k0 (logior (f32-bits (gfx-ref g sampler u border-g))
                                     (ash (f32-bits (gfx-ref g sampler u border-b)) 32))))
         (k2 (present-mix k1 (logior (f32-bits (gfx-ref g sampler u min-lod))
                                     (ash (f32-bits (gfx-ref g sampler u max-lod)) 32))))
         (key (present-mix k2 (logior (f32-bits (gfx-ref g sampler u lod-bias))
                                      (ash (f32-bits (gfx-ref g sampler u anisotropy)) 32)))))
    (declare (type u64 k0 k1 k2 key))
    (pair-sampler-key c p g u key)))

;;; ---- views and the dummy image --------------------------------------------------------------------

(defun pair-view-hash-bucket (image key)
  "0..4095 open-addressed hash bucket for view (IMAGE, KEY)"
  (declare (type u32 image) (type u64 key))
  (let ((h (logxor key (wrap 64 (* (the u64 image) #x9E3779B97F4A7C15)))))
    (declare (type u64 h))
    (setq h (logxor h (ash h -33)))
    (setq h (wrap 64 (* h #xFF51AFD7ED558CCD)))
    (logand (ash h -32) (pair-view-ht-mask))))

(defun pair-view-ht-insert (c slot image key)
  "Insert SLOT for (IMAGE, KEY) into PC-VIEW-HT."
  (declare (type pair-cache c) (type u32 slot image) (type u64 key))
  (let ((ht (pc-view-ht c))
        (b (pair-view-hash-bucket image key)))
    (declare (type u32 b))
    (dotimes (step (pair-view-ht-cap))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type u32 cur))
        (when (or (= cur (pair-views)) (= cur slot))
          (setf (aref ht b) slot)
          (return-from pair-view-ht-insert nil)))
      (setq b (logand (+ b 1) (pair-view-ht-mask)))))
  nil)

(defun pair-view-ht-remove (c slot image key)
  "Remove SLOT from PC-VIEW-HT using backward-shift deletion so no tombstones accumulate."
  (declare (type pair-cache c) (type u32 slot image) (type u64 key))
  (when (= (pc-view-last c) slot)
    (setf (pc-view-last c) (pair-views)))
  (let ((ht (pc-view-ht c))
        (b (pair-view-hash-bucket image key))
        (hole (pair-view-ht-cap)))
    (declare (type u32 b hole))
    (dotimes (step (pair-view-ht-cap))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type u32 cur))
        (when (= cur (pair-views)) (return-from pair-view-ht-remove nil))
        (when (= cur slot) (setq hole b) (return)))
      (setq b (logand (+ b 1) (pair-view-ht-mask))))
    (when (< hole (pair-view-ht-cap))
      (setf (aref ht hole) (pair-views))
      (let ((cur-b (logand (+ hole 1) (pair-view-ht-mask))))
        (declare (type u32 cur-b))
        (dotimes (step (pair-view-ht-cap))
          (declare (ignore step))
          (let ((e (aref ht cur-b)))
            (declare (type u32 e))
            (when (= e (pair-views)) (return))
            (let* ((home (pair-view-hash-bucket (aref (pc-view-image c) e) (aref (pc-view-key c) e)))
                   (dist-cur (logand (- cur-b home) (pair-view-ht-mask)))
                   (dist-hole (logand (- hole home) (pair-view-ht-mask))))
              (declare (type u32 home dist-cur dist-hole))
              (when (< dist-hole dist-cur)
                (setf (aref ht hole) e
                      (aref ht cur-b) (pair-views)
                      hole cur-b))))
          (setq cur-b (logand (+ cur-b 1) (pair-view-ht-mask)))))))
  nil)

(defun pair-forget-views (c p image)
  "IMAGE's views destroyed (before the image is freed)"
  (declare (type pair-cache c) (type present p) (type u32 image))
  (dotimes (i (pc-view-count c))
    (when (= (aref (pc-view-image c) i) image)
      (pair-view-ht-remove c i image (aref (pc-view-key c) i))
      (vk-destroy-image-view (pr-device p) (aref (pc-view-handle c) i))
      (setf (aref (pc-view-image c) i) 0 (aref (pc-view-key c) i) 0 (aref (pc-view-handle c) i) 0)))
  nil)

(defun pair-view-of (c p image format view-type swizzle aspect levels layers)
  "a view of IMAGE with FORMAT, VIEW-TYPE, SWIZZLE, ASPECT, LEVELS, LAYERS, from cache C or made -> its
   handle, 0 on failure. The key holds the generation of IMAGE's number: a view of an image that was freed is not
   found for the image that has its number now"
  (declare (type pair-cache c) (type present p) (type u32 image format view-type swizzle aspect levels layers))
  (let ((key (present-mix (present-mix (logior format (ash view-type 32) (ash aspect 40) (ash levels 48))
                                       swizzle)
                          (logior layers (ash (host-vkp-image-gen image) 32)))))
    (declare (type u64 key))
    (let ((hint (pc-view-last c)))
      (declare (type u32 hint))
      (when (and (< hint (pc-view-count c))
                 (/= (aref (pc-view-handle c) hint) 0)
                 (= (aref (pc-view-image c) hint) image)
                 (= (aref (pc-view-key c) hint) key))
        (return-from pair-view-of (aref (pc-view-handle c) hint))))
    (let ((ht (pc-view-ht c))
          (b (pair-view-hash-bucket image key)))
      (declare (type u32 b))
      (dotimes (step (pair-view-ht-cap))
        (declare (ignore step))
        (let ((i (aref ht b)))
          (declare (type u32 i))
          (when (= i (pair-views)) (return))
          (when (and (/= (aref (pc-view-handle c) i) 0)
                     (= (aref (pc-view-image c) i) image)
                     (= (aref (pc-view-key c) i) key))
            (setf (pc-view-last c) i)
            (return-from pair-view-of (aref (pc-view-handle c) i))))
        (setq b (logand (+ b 1) (pair-view-ht-mask)))))
    (let ((v (vk-emit-image-view *present-arena* (pr-device p) (host-vkp-image-handle image)
                                 format view-type swizzle aspect levels layers)))
      (vka-reset *present-arena*)
      (unless (= v 0)
        (let ((slot (if (< (pc-view-count c) (pair-views))
                        (prog1 (pc-view-count c) (setf (pc-view-count c) (+ (pc-view-count c) 1)))
                        (prog1 (pc-view-next c)
                          (setf (pc-view-next c) (mod (+ (pc-view-next c) 1) (pair-views)))))))
          (unless (= (aref (pc-view-handle c) slot) 0)
            (pair-view-ht-remove c slot (aref (pc-view-image c) slot) (aref (pc-view-key c) slot))
            (vk-destroy-image-view (pr-device p) (aref (pc-view-handle c) slot)))
          (setf (aref (pc-view-image c) slot) image (aref (pc-view-key c) slot) key
                (aref (pc-view-handle c) slot) v)
          (pair-view-ht-insert c slot image key)
          (setf (pc-view-last c) slot)))
      v)))

(defun pair-view (c p image levels cube)
  "an RGBA8 view of IMAGE's LEVELS levels (CUBE 1: its six layers as a cube), from the cache or made -> its
   handle, 0 on failure"
  (declare (type pair-cache c) (type present p) (type u32 image levels cube))
  (pair-view-of c p image 37 (if (= cube 1) (vk-value VK_IMAGE_VIEW_TYPE_CUBE) (vk-value VK_IMAGE_VIEW_TYPE_2D))
                #x06050403 (vk-value VK_IMAGE_ASPECT_COLOR_BIT) levels (if (= cube 1) 6 1)))

(defun pair-dummy (c p texel)
  "a 1 x 1 RGBA8 image of TEXEL (its bytes R G B A from the low one) for a unit nothing samples -> its view"
  (declare (type pair-cache c) (type present p) (type u32 texel))
  (when (= (pc-dummy c) 0)
    (let ((image (host-vkp-texture 1 1 1 1 1 37 0)))
      (when (= image 0) (return-from pair-dummy 0))
      (present-end-pass p)
      (let ((at (present-align p)))
        (host-vkp-put32 at texel)
        (setf (pr-upload p) (+ at 4))
        (host-vkp-texture-copy image 0 0 1 1 1 at))
      (host-vkp-image-use image 1)
      (setf (pc-dummy c) image)))
  (pair-view c p (pc-dummy c) 1 0))

;;; ---- decoded textures -----------------------------------------------------------------------------

(defun pair-tex-hash-bucket (address key)
  "0..2047 open-addressed hash bucket for texture (ADDRESS, KEY)"
  (declare (type u64 address key))
  (let ((h (logxor (ash address -4) key)))
    (declare (type u64 h))
    (setq h (logxor h (ash h -33)))
    (setq h (wrap 64 (* h #xFF51AFD7ED558CCD)))
    (logand (ash h -32) (pair-tex-ht-mask))))

(defun pair-tex-ht-insert (c slot address key)
  "Insert SLOT for (ADDRESS, KEY) into PC-TEX-HT."
  (declare (type pair-cache c) (type u32 slot) (type u64 address key))
  (let ((ht (pc-tex-ht c))
        (b (pair-tex-hash-bucket address key)))
    (declare (type u32 b))
    (dotimes (step (pair-tex-ht-cap))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type u32 cur))
        (when (or (= cur (pair-textures)) (= cur slot))
          (setf (aref ht b) slot)
          (return-from pair-tex-ht-insert nil)))
      (setq b (logand (+ b 1) (pair-tex-ht-mask)))))
  nil)

(defun pair-tex-ht-remove (c slot address key)
  "Remove SLOT from PC-TEX-HT using backward-shift deletion so no tombstones accumulate."
  (declare (type pair-cache c) (type u32 slot) (type u64 address key))
  (when (= (pc-tex-last c) slot)
    (setf (pc-tex-last c) (pair-textures)))
  (let ((ht (pc-tex-ht c))
        (b (pair-tex-hash-bucket address key))
        (hole (pair-tex-ht-cap)))
    (declare (type u32 b hole))
    (dotimes (step (pair-tex-ht-cap))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type u32 cur))
        (when (= cur (pair-textures)) (return-from pair-tex-ht-remove nil))
        (when (= cur slot) (setq hole b) (return)))
      (setq b (logand (+ b 1) (pair-tex-ht-mask))))
    (when (< hole (pair-tex-ht-cap))
      (setf (aref ht hole) (pair-textures))
      (let ((cur-b (logand (+ hole 1) (pair-tex-ht-mask))))
        (declare (type u32 cur-b))
        (dotimes (step (pair-tex-ht-cap))
          (declare (ignore step))
          (let ((e (aref ht cur-b)))
            (declare (type u32 e))
            (when (= e (pair-textures)) (return))
            (let* ((home (pair-tex-hash-bucket (aref (pc-tex-address c) e) (aref (pc-tex-key c) e)))
                   (dist-cur (logand (- cur-b home) (pair-tex-ht-mask)))
                   (dist-hole (logand (- hole home) (pair-tex-ht-mask))))
              (declare (type u32 home dist-cur dist-hole))
              (when (< dist-hole dist-cur)
                (setf (aref ht hole) e
                      (aref ht cur-b) (pair-textures)
                      hole cur-b))))
          (setq cur-b (logand (+ cur-b 1) (pair-tex-ht-mask)))))))
  nil)

(defun pair-texture-find (c address key)
  "the slot of the texture at ADDRESS of KEY, or #xFFFFFFFF"
  (declare (type pair-cache c) (type u64 address key))
  (let ((hint (pc-tex-last c)))
    (declare (type u32 hint))
    (when (and (< hint (pc-tex-count c))
               (/= (aref (pc-tex-image c) hint) 0)
               (= (aref (pc-tex-address c) hint) address)
               (= (aref (pc-tex-key c) hint) key))
      (return-from pair-texture-find hint)))
  (let ((ht (pc-tex-ht c))
        (b (pair-tex-hash-bucket address key)))
    (declare (type u32 b))
    (dotimes (step (pair-tex-ht-cap) #xFFFFFFFF)
      (declare (ignore step))
      (let ((i (aref ht b)))
        (declare (type u32 i))
        (when (= i (pair-textures)) (return-from pair-texture-find #xFFFFFFFF))
        (when (and (/= (aref (pc-tex-image c) i) 0)
                   (= (aref (pc-tex-address c) i) address)
                   (= (aref (pc-tex-key c) i) key))
          (setf (pc-tex-last c) i)
          (return-from pair-texture-find i)))
      (setq b (logand (+ b 1) (pair-tex-ht-mask))))))

(defun pair-texture-check (c slot frame)
  "1 when SLOT's texture is to be checked against its bytes (not yet this FRAME: now it is), else 0"
  (declare (type pair-cache c) (type u32 slot frame))
  (if (= (aref (pc-tex-checked c) slot) frame)
      0
      (progn (setf (aref (pc-tex-checked c) slot) frame) 1)))

(defun pair-texture-new (c p frame)
  "a slot for a new texture: a free one, or one not used this FRAME, its image and views freed -> the slot,
   or #xFFFFFFFF when every one was used this frame"
  (declare (type pair-cache c) (type present p) (type u32 frame))
  (let ((slot #xFFFFFFFF))
    (declare (type u32 slot))
    (if (< (pc-tex-count c) (pair-textures))
        (setf slot (pc-tex-count c) (pc-tex-count c) (+ (pc-tex-count c) 1))
        (dotimes (k (pair-textures))
          (let ((i (mod (+ (pc-tex-next c) k) (pair-textures))))
            (when (and (= slot #xFFFFFFFF) (/= (aref (pc-tex-checked c) i) frame)) (setq slot i)))))
    (unless (= slot #xFFFFFFFF)
      (setf (pc-tex-next c) (mod (+ slot 1) (pair-textures)))
      (unless (= (aref (pc-tex-image c) slot) 0)
        (pair-tex-ht-remove c slot (aref (pc-tex-address c) slot) (aref (pc-tex-key c) slot))
        (pair-forget-views c p (aref (pc-tex-image c) slot))
        (host-vkp-image-free (aref (pc-tex-image c) slot))
        (setf (aref (pc-tex-image c) slot) 0
              (aref (pc-tex-address c) slot) 0
              (aref (pc-tex-key c) slot) 0)))
    slot))

;; a texture whose bytes may have changed under it this frame: checked against them at its next use
(defun pair-texture-recheck (c start end)
  "every texture at an address from START up to END to be checked against its bytes at its next use"
  (declare (type pair-cache c) (type u64 start end))
  (dotimes (i (pc-tex-count c))
    (when (and (>= (aref (pc-tex-address c) i) start) (< (aref (pc-tex-address c) i) end))
      (setf (aref (pc-tex-checked c) i) 0)))
  nil)

(defmacro pair-texture-ensure
    ((cache p address key frame img-var slot-var
      &key (check-once t) (return-slot nil) (vkfmt 37) (w 1) (h 1) (d 1) (layers 1) (levels 1) (flags 0)
           hash-form on-hit on-upload-hit on-upload-new)
     &body miss-setup)
  "Look up or allocate a texture in pair-cache CACHE for (ADDRESS, KEY) in FRAME.
   On hit: checks HASH-FORM (once per frame when CHECK-ONCE), runs ON-UPLOAD-HIT on change, runs ON-HIT, and
   returns IMG-VAR (or SLOT-VAR + 1 when RETURN-SLOT). On miss: executes MISS-SETUP (may return early from
   PAIR-TEX-ENSURE), allocates a slot, creates the VkImage, records metadata, runs ON-UPLOAD-NEW, and returns."
  (let ((cv (gensym "C")) (pv (gensym "P")) (av (gensym "ADDR")) (kv (gensym "KEY"))
        (fv (gensym "FR")) (hv (gensym "H")) (vfv (gensym "VK")))
    `(block pair-tex-ensure
       (let* ((,cv ,cache) (,pv ,p) (,av ,address) (,kv ,key) (,fv ,frame)
              (,slot-var (pair-texture-find ,cv ,av ,kv)))
         (declare (type pair-cache ,cv) (type present ,pv) (type u64 ,av ,kv) (type u32 ,fv ,slot-var))
         (if (/= ,slot-var #xFFFFFFFF)
             (let ((,img-var (aref (pc-tex-image ,cv) ,slot-var)))
               (declare (type u32 ,img-var) (ignorable ,img-var))
               ,(if check-once
                    `(when (= (pair-texture-check ,cv ,slot-var ,fv) 1)
                       (let ((,hv ,hash-form))
                         (declare (type u64 ,hv))
                         (unless (= ,hv (aref (pc-tex-hash ,cv) ,slot-var))
                           (setf (aref (pc-tex-hash ,cv) ,slot-var) ,hv)
                           ,on-upload-hit)))
                    `(let ((,hv ,hash-form))
                       (declare (type u64 ,hv))
                       (setf (aref (pc-tex-checked ,cv) ,slot-var) ,fv)
                       (unless (= ,hv (aref (pc-tex-hash ,cv) ,slot-var))
                         (setf (aref (pc-tex-hash ,cv) ,slot-var) ,hv)
                         ,on-upload-hit)))
               ,@(when on-hit `(,on-hit))
               ,(if return-slot `(+ ,slot-var 1) img-var))
             (progn
               ,@miss-setup
               (setq ,slot-var (pair-texture-new ,cv ,pv ,fv))
               (when (= ,slot-var #xFFFFFFFF) (return-from pair-tex-ensure 0))
               (let* ((,vfv ,vkfmt)
                      (,img-var (host-vkp-texture ,w ,h ,d ,layers ,levels ,vfv ,flags)))
                 (declare (type u32 ,vfv ,img-var))
                 (setf (aref (pc-tex-address ,cv) ,slot-var) ,av (aref (pc-tex-key ,cv) ,slot-var) ,kv
                       (aref (pc-tex-image ,cv) ,slot-var) ,img-var (aref (pc-tex-vkformat ,cv) ,slot-var) ,vfv
                       (aref (pc-tex-checked ,cv) ,slot-var) ,fv (aref (pc-tex-hash ,cv) ,slot-var) ,hash-form)
                 (when (= ,img-var 0)
                   (setf (aref (pc-tex-address ,cv) ,slot-var) 0 (aref (pc-tex-key ,cv) ,slot-var) 0)
                   (return-from pair-tex-ensure 0))
                 ,on-upload-new
                 (pair-tex-ht-insert ,cv ,slot-var ,av ,kv)
                 (setf (pc-tex-last ,cv) ,slot-var)
                 ,(if return-slot `(+ ,slot-var 1) img-var))))))))

;;; ---- depth texels ---------------------------------------------------------------------------------
;;; A depth image's texel as a copy to or from a buffer holds it: 2 bytes for D16, 4 for the
;;; 24-bit formats (the depth in the low 24 bits) and D32_SFLOAT (its float's bits)

(defun pair-depth-texel (vkf)
  "the bytes of a texel of the depth aspect of Vulkan format VKF in a copy to or from a buffer"
  (declare (type u32 vkf))
  (if (or (= vkf (vk-value VK_FORMAT_D16_UNORM)) (= vkf (vk-value VK_FORMAT_D16_UNORM_S8_UINT))) 2 4))

(defun pair-depth-float-p (vkf)
  (declare (type u32 vkf))
  (or (= vkf (vk-value VK_FORMAT_D32_SFLOAT)) (= vkf (vk-value VK_FORMAT_D32_SFLOAT_S8_UINT))))

(defun pair-depth-to-bits (vkf texel bits)
  "a depth TEXEL of Vulkan format VKF as an integer depth of BITS (16 or 24) bits"
  (declare (type u32 vkf texel) (type u8 bits))
  (let ((top (- (ash 1 bits) 1)))
    (declare (type u32 top))
    (cond ((pair-depth-float-p vkf)
           (let ((d (min 1.0 (max 0.0 (bits-f32 texel)))))
             (declare (type single-float d))
             (min top (truncate (+ (* d (float top 1.0)) 0.5)))))
          ((= (pair-depth-texel vkf) 2)
           (if (= bits 16) (ldb (byte 16 0) texel) (logior (ash (ldb (byte 16 0) texel) 8) (ldb (byte 8 8) texel))))
          (t (let ((v (ldb (byte 24 0) texel)))
               (if (= bits 24) v (ash v -8)))))))

(defun pair-depth-from-bits (vkf v bits)
  "an integer depth V of BITS (16 or 24) bits as a texel of Vulkan format VKF's depth aspect"
  (declare (type u32 vkf v) (type u8 bits))
  (let* ((top (- (ash 1 bits) 1)) (v (min v top)))
    (declare (type u32 top v))
    (cond ((pair-depth-float-p vkf) (f32-bits (/ (float v 1.0) (float top 1.0))))
          ((= (pair-depth-texel vkf) 2) (if (= bits 16) v (ash v -8)))
          (t (if (= bits 24) v (logior (ash v 8) (ash v -8)))))))

(defun pair-put-depth-texel (at idx tb vkf v bits)
  "encode integer depth V (BITS wide) for Vulkan format VKF and write texel IDX (TB bytes) into upload AT"
  (declare (type u32 at idx tb vkf v) (type u8 bits))
  (let ((d (pair-depth-from-bits vkf v bits)) (o (+ at (* tb idx))))
    (declare (type u32 d o))
    (if (= tb 2) (host-vkp-put16 o d) (host-vkp-put32 o d)))
  nil)

(defun pair-get-depth-texel (idx tb vkf bits)
  "read depth texel IDX (TB bytes) of Vulkan format VKF from the readback buffer as a BITS-wide integer"
  (declare (type u32 idx tb vkf) (type u8 bits))
  (pair-depth-to-bits vkf (host-vkp-get (* tb idx) tb) bits))

(defun pair-ready-mask (c n)
  "bitmask of texture units 0..N-1 in pair-cache C having both a non-zero view and a non-zero sampler"
  (declare (type pair-cache c) (type u32 n))
  (let ((m 0))
    (declare (type u32 m))
    (dotimes (u n m)
      (unless (or (= (aref (pc-views c) u) 0) (= (aref (pc-samplers c) u) 0))
        (setq m (logior m (ash 1 u)))))))

;;; ---- a draw's textures ----------------------------------------------------------------------------

(defun pair-bind-textures (c p mask &optional (color-view 0))
  "set 0's descriptors for the draw (after the pipeline) from the bindings in MASK, and with COLOR-VIEW not 0
   that colour attachment read in place (binding 20) -> 1, or 0 when none could be made"
  (declare (type pair-cache c) (type present p) (type u32 mask) (type u64 color-view))
  (let ((m mask) (ok 1))
    (declare (type u32 m ok))
    (dotimes (u 20)
      (when (or (= (aref (pc-views c) u) 0) (= (aref (pc-samplers c) u) 0))
        (setq m (logand m (lognot (ash 1 u))))))
    (unless (and (= m 0) (= color-view 0))
      (let ((writes (vk-texture-writes *present-arena* m (pc-views c) (pc-samplers c) (pc-layouts c) color-view)))
        (declare (type u64 writes))
        (setq ok (if (= writes 0)
                     0
                     (prog1
                         (vk-emit-descriptors *present-arena* (pr-cb p) (pr-layout p) (pr-device p) (host-vkp-texture-pool)
                                              (host-vkp-texture-set-layout)
                                              (+ (logcount m) (if (= color-view 0) 0 1)) writes)
                       (present-vkcache-invalidate-binds)))))
      (vka-reset *present-arena*))
    ok))

(defun pair-dispatch-compute (c p pipe data mask nunits nsto sto-image sto-target sto-view gx gy gz)
  "transition NSTO storage images to GENERAL, emit set-0 descriptor writes for sampled units of MASK
   (0..NUNITS-1) plus storage images, dispatch compute PIPE at DATA over GX x GY x GZ, and restore storage
   image layouts -> 1 on dispatch, 0 if descriptor arena overflowed"
  (declare (type pair-cache c) (type present p) (type u64 pipe) (type u32 data mask nunits nsto gx gy gz)
           (type (simple-array u32 (4)) sto-image sto-target) (type (simple-array u64 (4)) sto-view))
  (let ((m mask))
    (declare (type u32 m))
    (dotimes (u nunits)
      (when (or (= (aref (pc-views c) u) 0) (= (aref (pc-samplers c) u) 0))
        (setq m (logand m (lognot (ash 1 u))))))
    (let* ((nw (+ (logcount m) nsto))
           (writes (if (= nw 0) 0
                       (present-vk-compute-writes m nunits (pc-samplers c) (pc-views c) (pc-layouts c)
                                                  nsto sto-view))))
      (declare (type u32 nw) (type u64 writes))
      (when (and (/= nw 0) (= writes 0))
        (vka-reset *present-arena*)
        (return-from pair-dispatch-compute 0))
      (dotimes (k nsto)
        (host-vkp-image-use (aref sto-image k) 4)
        (when (= (aref sto-target k) 1) (setf (aref (pr-sampled p) (aref sto-image k)) 0)))
      (host-vkp-compute-dispatch pipe data nw writes gx gy gz)
      (present-vkcache-invalidate-binds)
      (vka-reset *present-arena*)
      (dotimes (k nsto)
        (host-vkp-image-use (aref sto-image k) (if (= (aref sto-target k) 1) 0 1)))
      1)))

(defun pair-storage-image-view (c p image vk)
  "validate IMAGE/VK as a Vulkan storage image and return its 2D identity color VkImageView, or 0"
  (declare (type pair-cache c) (type present p) (type u32 image vk))
  (if (or (= image 0) (= (present-vk-storage-format vk) 0) (not (logbitp 5 (host-vkp-format-features vk))))
      0
      (pair-view-of c p image vk (vk-value VK_IMAGE_VIEW_TYPE_2D) #x06050403
                    (vk-value VK_IMAGE_ASPECT_COLOR_BIT) 1 1)))

(defmacro pair-stage-compute-data (p nbuf buf-addr buf-bytes buf-slot table tn buf-off base-words)
  "Stage a compute stage's uniform/descriptor TABLE (TN words) and NBUF guest buffers into P's upload buffer
   at a 256-byte boundary starting after BASE-WORDS dwords, recording each buffer's byte offset in BUF-OFF
   and TABLE[BUF-SLOT] -> upload offset + 1, or 0 when there is no room."
  (let ((pv (gensym "P")) (at (gensym "AT")) (next (gensym "NEXT")) (b (gensym "B"))
        (bytes (gensym "BYTES")) (i (gensym "I")))
    `(block pair-stage-cs
       (let* ((,pv ,p) (,at (logand (+ (pr-upload ,pv) 255) (lognot 255))) (,next (* 4 ,base-words)))
         (declare (type present ,pv) (type u32 ,at ,next))
         (dotimes (,b ,nbuf)
           (let ((,bytes (logand (+ (aref ,buf-bytes ,b) 3) (lognot 3))))
             (declare (type u32 ,bytes))
             (when (or (> (+ ,next ,bytes) (* 16 1024 1024)) (> (+ ,at ,next ,bytes) (pr-upload-size ,pv)))
               (return-from pair-stage-cs 0))
             (host-vkp-put-guest (+ ,at ,next) (wrap 32 (aref ,buf-addr ,b)) ,bytes 0)
             (setf (aref ,table (aref ,buf-slot ,b)) ,next (aref ,buf-off ,b) ,next)
             (setq ,next (logand (+ ,next ,bytes 15) (lognot 15)))))
         (when (> (+ ,at ,next) (pr-upload-size ,pv)) (return-from pair-stage-cs 0))
         (dotimes (,i ,tn)
           (host-vkp-put32 (+ ,at (* 4 ,i)) (aref ,table ,i)))
         (setf (pr-upload ,pv) (+ ,at ,next))
         (+ ,at 1)))))

(defmacro pair-stage-draw-data
    ((p base-words table-dwords w0 w1 nbuf-fn addr-fn bytes-fn slot-fn table-fn tn-fn at-var next-var)
     &body extra-body)
  "Stage two draw stages' tables and guest buffers into P's upload buffer (256-byte aligned, starting after
   BASE-WORDS dwords), running EXTRA-BODY before writing both tables, then bind via HOST-VKP-BIND-GCN -> 1 or 0."
  (let ((pv (gensym "P")) (s (gensym "S")) (w (gensym "W")) (b (gensym "B")) (bytes (gensym "BYTES")) (i (gensym "I")))
    `(block pair-stage-draw
       (let* ((,pv ,p) (,at-var (logand (+ (pr-upload ,pv) 255) (lognot 255))) (,next-var (* 4 ,base-words)))
         (declare (type present ,pv) (type u32 ,at-var ,next-var))
         (dotimes (,s 2)
           (let ((,w (if (= ,s 0) ,w0 ,w1)))
             (dotimes (,b (,nbuf-fn ,w))
               (let ((,bytes (logand (+ (aref (,bytes-fn ,w) ,b) 3) (lognot 3))))
                 (declare (type u32 ,bytes))
                 (when (or (> (+ ,next-var ,bytes) (* 16 1024 1024)) (> (+ ,at-var ,next-var ,bytes) (pr-upload-size ,pv)))
                   (return-from pair-stage-draw 0))
                 (host-vkp-put-guest (+ ,at-var ,next-var) (wrap 32 (aref (,addr-fn ,w) ,b)) ,bytes 0)
                 (setf (aref (,table-fn ,w) (aref (,slot-fn ,w) ,b)) ,next-var)
                 (setq ,next-var (logand (+ ,next-var ,bytes 15) (lognot 15)))))))
         ,@extra-body
         (when (> (+ ,at-var ,next-var) (pr-upload-size ,pv)) (return-from pair-stage-draw 0))
         (dotimes (,s 2)
           (let ((,w (if (= ,s 0) ,w0 ,w1)))
             (dotimes (,i (,tn-fn ,w))
               (host-vkp-put32 (+ ,at-var (* 4 (+ ,i (* ,s ,table-dwords)))) (aref (,table-fn ,w) ,i)))))
         (setf (pr-upload ,pv) (+ ,at-var ,next-var))
         (host-vkp-bind-gcn ,at-var)
         1))))

(defmacro pair-prepare-sampled-unit
    ((c p g u sampler-key enabled-p &key (depth-rtt nil) (color-only-rtt nil) (allow-3d nil) (allow-cube nil))
     texture-image-form)
  "Populate pair-cache C's layout, view, and sampler for unit U from abstract gfx G: RTT colour/depth target,
   cached texture image (from TEXTURE-IMAGE-FORM -> slot+1 or 0), or 1x1 dummy fallback."
  (let ((cv (gensym "PC")) (pv (gensym "P")) (gv (gensym "G")) (uv (gensym "U")) (skv (gensym "KEY"))
        (en (gensym "EN")) (tgt (gensym "TGT")) (img (gensym "IMG")) (vk (gensym "VK"))
        (dp (gensym "DEPTH")) (ent (gensym "ENT")) (code (gensym "CODE")) (srgb (gensym "SRGB")) (cb (gensym "CUBE")))
    `(let* ((,cv ,c) (,pv ,p) (,gv ,g) (,uv ,u) ,@(when sampler-key `((,skv ,sampler-key))) (,en (if ,enabled-p 1 0))
            (,tgt (if (/= ,en 0)
                      (,(if color-only-rtt 'present-color-target-at 'present-target-at)
                       ,pv (gfx-ref ,gv texture ,uv address))
                      0)))
       (declare (type pair-cache ,cv) (type present ,pv) (type gfx ,gv) (type u8 ,uv)
                ,@(when sampler-key `((type u64 ,skv))) (type u32 ,en ,tgt))
       (setf (aref (pc-layouts ,cv) ,uv) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL))
       (cond ((= ,en 0)
              (setf (pc-tex-failed ,cv) (+ (pc-tex-failed ,cv) 1) (aref (pc-views ,cv) ,uv) (pair-dummy ,cv ,pv 0)))
             ((/= ,tgt 0)
              (let* ((,img (aref (pr-target-image ,pv) (- ,tgt 1)))
                     (,vk (present-surface-vk-format (aref (pr-target-format ,pv) (- ,tgt 1))))
                     ,@(when depth-rtt `((,dp (if (vk-depth-format-p ,vk) 1 0)))))
                (declare (type u32 ,img ,vk ,@(when depth-rtt `(,dp))))
                (present-sample-image ,pv ,img)
                (setf (pc-tex-rtt ,cv) (+ (pc-tex-rtt ,cv) 1)
                      (aref (pc-views ,cv) ,uv)
                      (pair-view-of ,cv ,pv ,img ,vk (vk-value VK_IMAGE_VIEW_TYPE_2D)
                                    ,(if depth-rtt
                                         `(if (/= ,dp 0) (present-vk-depth-swizzle (present-tex-swizzle 0 ,gv ,uv 1))
                                              (present-tex-swizzle 0 ,gv ,uv 1))
                                         `(present-tex-swizzle 0 ,gv ,uv 1))
                                    ,(if depth-rtt
                                         `(if (/= ,dp 0) (vk-value VK_IMAGE_ASPECT_DEPTH_BIT) (vk-value VK_IMAGE_ASPECT_COLOR_BIT))
                                         `(vk-value VK_IMAGE_ASPECT_COLOR_BIT))
                                    1 1))
                ,@(when depth-rtt
                    `((when (/= ,dp 0)
                        (setf (aref (pc-layouts ,cv) ,uv) (vk-value VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL)))))))
             (t
              (let ((,ent ,texture-image-form))
                (declare (type u32 ,ent))
                (if (= ,ent 0)
                    (setf (pc-tex-failed ,cv) (+ (pc-tex-failed ,cv) 1) (aref (pc-views ,cv) ,uv) (pair-dummy ,cv ,pv 0))
                    (let* ((,code (gfx-ref ,gv texture ,uv format)) (,vk (aref (pc-tex-vkformat ,cv) (- ,ent 1)))
                           (,srgb (if (and (= (gfx-ref ,gv texture ,uv srgb) 7) (/= (vk-srgb-format ,vk) 0)) 1 0))
                           ,@(when allow-cube `((,cb (if (= (gfx-ref ,gv texture ,uv kind) (gfx-code texture-kind cube)) 1 0)))))
                      (declare (type u32 ,code ,vk ,srgb ,@(when allow-cube `(,cb))))
                      (setf (aref (pc-views ,cv) ,uv)
                            (pair-view-of ,cv ,pv (aref (pc-tex-image ,cv) (- ,ent 1)) (if (/= ,srgb 0) (vk-srgb-format ,vk) ,vk)
                                          ,(cond (allow-3d
                                                  `(if (= (gfx-ref ,gv texture ,uv kind) (gfx-code texture-kind d3))
                                                       (vk-value VK_IMAGE_VIEW_TYPE_3D) (vk-value VK_IMAGE_VIEW_TYPE_2D)))
                                                 (allow-cube
                                                  `(if (/= ,cb 0) (vk-value VK_IMAGE_VIEW_TYPE_CUBE) (vk-value VK_IMAGE_VIEW_TYPE_2D)))
                                                 (t `(vk-value VK_IMAGE_VIEW_TYPE_2D)))
                                          (present-tex-swizzle ,code ,gv ,uv 0)
                                          (vk-value VK_IMAGE_ASPECT_COLOR_BIT)
                                          ,(if allow-cube `(gfx-ref ,gv texture ,uv levels) 1)
                                          ,(if allow-cube `(if (/= ,cb 0) 6 1) 1))))))))
       (setf (aref (pc-samplers ,cv) ,uv)
             ,(if sampler-key `(pair-sampler-key ,cv ,pv ,gv ,uv ,skv) `(pair-sampler ,cv ,pv ,gv ,uv)))
       nil)))

(defmacro pair-prepare-storage-images
    ((c p g nsto sto-fmt unit-base k-var u-var &key pre-reject-form post-reject-vk) derive-form tex-image-form)
  "Resolve NSTO compute storage images into C's PC-STO-* arrays and STO-FMT[k] -> 1 on success, 0 on failure."
  (let ((cv (gensym "PC")) (pv (gensym "P")) (gv (gensym "G")) (img (gensym "IMG")) (vk (gensym "VK"))
        (tgt (gensym "TGT")) (ent (gensym "ENT")) (vw (gensym "VIEW")))
    `(block pair-sto-imgs
       (let ((,cv ,c) (,pv ,p) (,gv ,g))
         (declare (type pair-cache ,cv) (type present ,pv) (type gfx ,gv))
         (dotimes (,k-var ,nsto 1)
           (let ((,u-var (+ ,unit-base ,k-var)) (,img 0) (,vk 0) (,tgt 0))
             (declare (type u8 ,u-var) (type u32 ,img ,vk ,tgt))
             (when (= ,derive-form 0) (return-from pair-sto-imgs 0))
             (setq ,tgt (present-target-at ,pv (gfx-ref ,gv texture ,u-var address)))
             (if (/= ,tgt 0)
                 (setq ,img (aref (pr-target-image ,pv) (- ,tgt 1))
                       ,vk (present-surface-vk-format (aref (pr-target-format ,pv) (- ,tgt 1))))
                 (progn
                   ,@(when pre-reject-form `((when ,pre-reject-form (return-from pair-sto-imgs 0))))
                   (let ((,ent ,tex-image-form))
                     (declare (type u32 ,ent))
                     (when (= ,ent 0) (return-from pair-sto-imgs 0))
                     (setq ,img (aref (pc-tex-image ,cv) (- ,ent 1)) ,vk (aref (pc-tex-vkformat ,cv) (- ,ent 1)))
                     ,@(when post-reject-vk `((when (/= (vk-srgb-format ,vk) 0) (return-from pair-sto-imgs 0)))))))
             (let ((,vw (pair-storage-image-view ,cv ,pv ,img ,vk)))
               (declare (type u64 ,vw))
               (when (= ,vw 0) (return-from pair-sto-imgs 0))
               (setf (aref (pc-sto-image ,cv) ,k-var) ,img (aref (pc-sto-target ,cv) ,k-var) (if (= ,tgt 0) 0 1)
                     (aref (pc-sto-view ,cv) ,k-var) ,vw (aref ,sto-fmt ,k-var) (present-vk-storage-format ,vk)))))))))

(defmacro pair-run-compute-dispatch
    ((c p nunits nsto sto-fmt base-hash rsrc2 tx ty tz lds gx gy gz extra-var)
     &key prepare-storage prepare-textures compile-module stage-data on-skip)
  "Validate LDS, prepare storage/sampled images, compile/cache compute pipeline, stage data, and dispatch
   GX x GY x GZ through PAIR-DISPATCH-COMPUTE -> data offset + 1 (> 0) on success, or 0 after running ON-SKIP."
  (let ((cv (gensym "PC")) (pv (gensym "P")) (tex (gensym "TEX")) (mod (gensym "MOD"))
        (key (gensym "KEY")) (pipe (gensym "PIPE")) (data (gensym "DATA")) (k (gensym "K")))
    `(block pair-cs-run
       (let ((,cv ,c) (,pv ,p) (,extra-var #xCBF29CE484222325) (,tex 0))
         (declare (type pair-cache ,cv) (type present ,pv) (type u64 ,extra-var) (type u32 ,tex))
         (when (> (* 4 ,lds) (or (vk-limit isa.vk::max-compute-shared-memory-size) 16384))
           (,on-skip 6) (return-from pair-cs-run 0))
         (present-end-pass ,pv)
         (dotimes (,k 4) (setf (aref ,sto-fmt ,k) 0))
         (when (= ,prepare-storage 0) (,on-skip 7) (return-from pair-cs-run 0))
         (setq ,tex ,prepare-textures
               ,extra-var (present-mix (present-mix (present-mix ,extra-var ,rsrc2)
                                                    (logior ,tx (ash ,ty 16) (ash ,tz 32)))
                                       (logior (aref ,sto-fmt 0) (ash (aref ,sto-fmt 1) 8)
                                               (ash (aref ,sto-fmt 2) 16) (ash (aref ,sto-fmt 3) 24))))
         (let* ((,mod ,compile-module) (,key (wrap 64 (logxor ,base-hash ,extra-var))))
           (declare (type u64 ,mod ,key))
           (when (= ,mod 0) (,on-skip 2) (return-from pair-cs-run 0))
           (let ((,pipe (pair-cs-pipeline ,cv ,key ,mod)) (,data ,stage-data))
             (declare (type u64 ,pipe) (type u32 ,data))
             (when (= ,pipe 0) (,on-skip 5) (return-from pair-cs-run 0))
             (when (= ,data 0) (,on-skip 3) (return-from pair-cs-run 0))
             (when (= (pair-dispatch-compute ,cv ,pv ,pipe (- ,data 1) ,tex ,nunits ,nsto
                                             (pc-sto-image ,cv) (pc-sto-target ,cv) (pc-sto-view ,cv) ,gx ,gy ,gz)
                      0)
               (,on-skip 3) (return-from pair-cs-run 0))
             ,data))))))

;;; ---- vertex input & upload reuse ------------------------------------------------------------------

(defun pair-vertex-binding-set (pg loc bind vk stride &optional (offset 0) (rate (gfx-code input-rate vertex)))
  "configure vertex attribute LOC and binding BIND in pipeline state PG"
  (declare (type gfx pg) (type u8 loc bind rate) (type u32 vk stride offset))
  (setf (gfx-ref pg vertex-attribute loc enable) 1 (gfx-ref pg vertex-attribute loc binding) bind
        (gfx-ref pg vertex-attribute loc format) vk (gfx-ref pg vertex-attribute loc offset) offset
        (gfx-ref pg vertex-binding bind stride) stride (gfx-ref pg vertex-binding bind input-rate) rate
        (gfx-ref pg vertex-binding bind divisor) 1)
  nil)

(defun pair-bind-upload-vbs (c p)
  "bind this draw's active upload-buffer vertex bindings from pair-cache C"
  (declare (type pair-cache c) (type present p))
  (dotimes (b (pc-vb-count c))
    (present-emit-upload-vb p b (aref (pc-vb-offsets c) b)))
  nil)

(defmacro pair-upload-vertex-stream
    ((c p code address count stride gbytes hbytes
      &key (freq 1) (key-fmt code) (run 0) (writes 0) (cache-p nil) (v-var (gensym "V")) (at-var (gensym "AT")))
     &key packed-form element-form)
  "Stage COUNT vertex elements of format CODE at ADDRESS (STRIDE/GBYTES -> HBYTES) into P's upload buffer using
   packed, strided (HOST-VKP-PUT-GUEST-STRIDED), or per-element conversion, with optional 64-slot reuse cache C
   -> upload offset, or #xFFFFFFFF when full."
  (let ((cv (gensym "C")) (pv (gensym "P")) (cdv (gensym "CODE")) (av (gensym "ADDR")) (nv (gensym "CNT"))
        (sv (gensym "STR")) (gv (gensym "GB")) (hv (gensym "HB")) (fv (gensym "FREQ"))
        (kfv (gensym "KF")) (rv (gensym "RUN")) (wv (gensym "WR")) (slv (gensym "SLOT")))
    `(block pair-up-vtx
       (let* ((,cv ,c) (,pv ,p) (,cdv ,code) (,av ,address) (,nv ,count) (,sv ,stride) (,gv ,gbytes) (,hv ,hbytes)
              (,fv ,freq)
              ,@(when cache-p
                  `((,kfv ,key-fmt) (,rv ,run) (,wv ,writes)
                    (,slv (logand (logxor (ash ,av -4) (ash ,av -12) ,nv) 63))))
              (,at-var (present-align ,pv)))
         (declare (type pair-cache ,cv) (type present ,pv)
                  (type u32 ,cdv ,av ,nv ,sv ,gv ,hv ,fv ,at-var ,@(when cache-p `(,kfv ,rv ,wv ,slv)))
                  (ignorable ,cv))
         ,@(when cache-p
             `((when (and (= (aref (pc-va-address ,cv) ,slv) ,av) (= (aref (pc-va-count ,cv) ,slv) ,nv)
                          (= (aref (pc-va-stride ,cv) ,slv) ,sv) (= (aref (pc-va-format ,cv) ,slv) ,kfv)
                          (= (aref (pc-va-run ,cv) ,slv) ,rv) (= (aref (pc-va-writes ,cv) ,slv) ,wv)
                          (= (aref (pc-va-uploads ,cv) ,slv) (pr-uploads ,pv))
                          (/= (aref (pc-va-offset ,cv) ,slv) #xFFFFFFFF))
                 (return-from pair-up-vtx (aref (pc-va-offset ,cv) ,slv)))))
         (when (> (+ ,at-var (* ,nv ,hv)) (pr-upload-size ,pv))
           (return-from pair-up-vtx #xFFFFFFFF))
         (cond ((and (= ,sv ,gv) (<= ,fv 1) (/= (vk-format-transform ,cdv :vertex) 1))
                ,packed-form)
               ((and (> ,sv ,gv) (> ,nv 0) (<= ,fv 1) (/= (vk-format-transform ,cdv :vertex) 1)
                     (<= (the (unsigned-byte 64) (+ ,av (* ,sv (- ,nv 1)) ,gv)) #x100000000))
                (host-vkp-put-guest-strided ,at-var ,av ,nv ,sv ,gv ,hv (vk-format-transform ,cdv :vertex)))
               (t
                (dotimes (,v-var ,nv)
                  ,element-form)))
         (setf (pr-upload ,pv) (+ ,at-var (* ,nv ,hv)))
         ,@(when cache-p
             `((setf (aref (pc-va-address ,cv) ,slv) ,av (aref (pc-va-count ,cv) ,slv) ,nv
                     (aref (pc-va-stride ,cv) ,slv) ,sv (aref (pc-va-format ,cv) ,slv) ,kfv
                     (aref (pc-va-offset ,cv) ,slv) ,at-var (aref (pc-va-run ,cv) ,slv) ,rv
                     (aref (pc-va-writes ,cv) ,slv) ,wv (aref (pc-va-uploads ,cv) ,slv) (pr-uploads ,pv))))
         ,at-var))))

;;; ---- 512-entry staged shader module cache ---------------------------------------------------------

(defstruct (stage-cache (:conc-name sc-))
  (key (make-array 512 :element-type 'u64 :initial-element 0) :type (simple-array u64 (512)))
  (handle (make-array 512 :element-type 'u64 :initial-element 0) :type (simple-array u64 (512)))
  (inputs (make-array 512 :element-type 'u32 :initial-element 0) :type (simple-array u32 (512)))
  (samplers (make-array 512 :element-type 'u32 :initial-element 0) :type (simple-array u32 (512)))
  (aux (make-array 512 :element-type 'u16 :initial-element 0) :type (simple-array u16 (512)))
  (count 0 :type u32) (next 0 :type u32))

(defun stage-cache-reset (sc device)
  "forget every cached shader module in SC (destroying handles when DEVICE /= 0)"
  (declare (type stage-cache sc) (type u64 device))
  (unless (= device 0)
    (dotimes (i (sc-count sc)) (host-vk-destroy-shader-module device (aref (sc-handle sc) i) 0)))
  (setf (sc-count sc) 0 (sc-next sc) 0)
  nil)

(defun stage-cache-find (sc key)
  "find KEY in stage-cache SC -> slot + 1, or 0 on miss"
  (declare (type stage-cache sc) (type u64 key))
  (dotimes (i (sc-count sc) 0)
    (when (= (aref (sc-key sc) i) key) (return (+ i 1)))))

(defun stage-cache-store (sc p key handle inputs samplers aux)
  "insert (KEY, HANDLE, INPUTS, SAMPLERS, AUX) into stage-cache SC with round-robin eviction -> slot"
  (declare (type stage-cache sc) (type present p) (type u64 key handle) (type u32 inputs samplers) (type u16 aux))
  (let ((slot (if (< (sc-count sc) 512) (sc-count sc) (sc-next sc))))
    (declare (type u32 slot))
    (if (< (sc-count sc) 512)
        (setf (sc-count sc) (+ (sc-count sc) 1))
        (progn (host-vk-destroy-shader-module (pr-device p) (aref (sc-handle sc) slot) 0)
               (setf (sc-next sc) (mod (+ slot 1) 512))))
    (setf (aref (sc-key sc) slot) key (aref (sc-handle sc) slot) handle
          (aref (sc-inputs sc) slot) inputs (aref (sc-samplers sc) slot) samplers (aref (sc-aux sc) slot) aux)
    slot))
