;;;; paircache.lisp - what a GPU's pair onto Vulkan keeps between draws: its shader modules, samplers, image views, decoded textures, a dummy image.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The pairs src/isel/picavk.lisp (the 3DS's PICA200) and src/present/gxvk.lisp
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
(defmacro pair-textures () 32)
(defmacro pair-samplers () 32)
(defmacro pair-views () 64)

(defstruct (pair-cache (:conc-name pc-))
  (mod-key (make-array 64 :element-type 'u64 :initial-element 0) :type (simple-array u64 (64)))
  (mod-handle (make-array 64 :element-type 'u64 :initial-element 0) :type (simple-array u64 (64)))
  (mod-count 0 :type u32) (mod-next 0 :type u32)
  (tex-key (make-array 32 :element-type 'u64 :initial-element 0) :type (simple-array u64 (32)))
  (tex-hash (make-array 32 :element-type 'u64 :initial-element 0) :type (simple-array u64 (32)))
  (tex-address (make-array 32 :element-type 'u32 :initial-element 0) :type (simple-array u32 (32)))
  (tex-image (make-array 32 :element-type 'u32 :initial-element 0) :type (simple-array u32 (32)))
  (tex-checked (make-array 32 :element-type 'u32 :initial-element 0) :type (simple-array u32 (32)))
  (tex-count 0 :type u32) (tex-next 0 :type u32)
  (smp-key (make-array 32 :element-type 'u64 :initial-element 0) :type (simple-array u64 (32)))
  (smp-handle (make-array 32 :element-type 'u64 :initial-element 0) :type (simple-array u64 (32)))
  (smp-count 0 :type u32) (smp-next 0 :type u32)
  (view-key (make-array 64 :element-type 'u64 :initial-element 0) :type (simple-array u64 (64)))
  (view-handle (make-array 64 :element-type 'u64 :initial-element 0) :type (simple-array u64 (64)))
  (view-image (make-array 64 :element-type 'u32 :initial-element 0) :type (simple-array u32 (64)))
  (view-count 0 :type u32) (view-next 0 :type u32)
  (dummy 0 :type u32)
  ;; a draw's textures: per binding its view, sampler and layout
  (views (make-array 20 :element-type 'u64 :initial-element 0) :type (simple-array u64 (20)))
  (samplers (make-array 20 :element-type 'u64 :initial-element 0) :type (simple-array u64 (20)))
  (layouts (make-array 20 :element-type 'u32 :initial-element 0) :type (simple-array u32 (20))))

(defun pair-cache-open (c)
  "the presenter opened: everything the cache held is gone with the old device"
  (declare (type pair-cache c))
  (setf (pc-mod-count c) 0 (pc-mod-next c) 0 (pc-tex-count c) 0 (pc-tex-next c) 0 (pc-smp-count c) 0
        (pc-smp-next c) 0 (pc-view-count c) 0 (pc-view-next c) 0 (pc-dummy c) 0)
  nil)

(defun pair-cache-close (c p)
  "the presenter is closing: the modules, views, samplers and textures destroyed"
  (declare (type pair-cache c) (type present p))
  (dotimes (i (pc-mod-count c))
    (unless (= (aref (pc-mod-handle c) i) 0) (host-vk-destroy-shader-module (pr-device p) (aref (pc-mod-handle c) i) 0))
    (setf (aref (pc-mod-handle c) i) 0 (aref (pc-mod-key c) i) 0))
  (dotimes (i (pc-view-count c))
    (unless (= (aref (pc-view-handle c) i) 0) (vk-destroy-image-view (pr-device p) (aref (pc-view-handle c) i)))
    (setf (aref (pc-view-handle c) i) 0 (aref (pc-view-image c) i) 0))
  (dotimes (i (pc-smp-count c))
    (unless (= (aref (pc-smp-handle c) i) 0) (vk-destroy-sampler (pr-device p) (aref (pc-smp-handle c) i)))
    (setf (aref (pc-smp-handle c) i) 0 (aref (pc-smp-key c) i) 0))
  (dotimes (i (pc-tex-count c))
    (unless (= (aref (pc-tex-image c) i) 0) (host-vkp-image-free (aref (pc-tex-image c) i)))
    (setf (aref (pc-tex-image c) i) 0 (aref (pc-tex-address c) i) 0 (aref (pc-tex-key c) i) 0))
  (setf (pc-mod-count c) 0 (pc-view-count c) 0 (pc-tex-count c) 0 (pc-smp-count c) 0 (pc-dummy c) 0)
  nil)

;;; ---- modules --------------------------------------------------------------------------------------

(defun pair-module-find (c key)
  "the module of KEY -> its slot + 1, 0 when the cache has none"
  (declare (type pair-cache c) (type u64 key))
  (dotimes (i (pc-mod-count c) 0)
    (when (= (aref (pc-mod-key c) i) key) (return (+ i 1)))))

(defun pair-module-store (c p key handle)
  "the module HANDLE of KEY kept -> its slot + 1; a full cache replaces from slot 1 (the vertex shader,
   made first, keeps slot 0), destroying what it replaces"
  (declare (type pair-cache c) (type present p) (type u64 key handle))
  (let ((slot (if (< (pc-mod-count c) (pair-modules))
                  (prog1 (pc-mod-count c) (setf (pc-mod-count c) (+ (pc-mod-count c) 1)))
                  (prog1 (+ 1 (pc-mod-next c)) (setf (pc-mod-next c) (mod (+ (pc-mod-next c) 1) (- (pair-modules) 1)))))))
    (declare (type u32 slot))
    (let ((old (aref (pc-mod-handle c) slot)))
      (declare (type u64 old))
      (unless (= old 0) (host-vk-destroy-shader-module (pr-device p) old 0)))
    (setf (aref (pc-mod-key c) slot) key (aref (pc-mod-handle c) slot) handle)
    (+ slot 1)))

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

(defun pair-sampler (c p g u)
  "the VkSampler of state G's sampler U, from the cache or made (0 on failure)"
  (declare (type pair-cache c) (type present p) (type gfx g) (type u8 u))
  (let* ((k0 (present-mix (present-mix #xCBF29CE484222325
                                       (logior (gfx-ref g sampler u address-u) (ash (gfx-ref g sampler u address-v) 8)
                                               (ash (gfx-ref g sampler u min-filter) 16)
                                               (ash (gfx-ref g sampler u mag-filter) 24)
                                               (ash (gfx-ref g sampler u mipmap-mode) 32)))
                          (logior (f32-bits (gfx-ref g sampler u border-r)) (ash (f32-bits (gfx-ref g sampler u border-a)) 32))))
         (k1 (present-mix k0 (logior (f32-bits (gfx-ref g sampler u border-g))
                                     (ash (f32-bits (gfx-ref g sampler u border-b)) 32))))
         (k2 (present-mix k1 (logior (f32-bits (gfx-ref g sampler u min-lod))
                                     (ash (f32-bits (gfx-ref g sampler u max-lod)) 32))))
         (key (present-mix k2 (f32-bits (gfx-ref g sampler u lod-bias)))))
    (declare (type u64 k0 k1 k2 key))
    (dotimes (i (pc-smp-count c))
      (when (= (aref (pc-smp-key c) i) key) (return-from pair-sampler (aref (pc-smp-handle c) i))))
    (let ((s (vk-emit-sampler *present-arena* (pr-device p) g u)))
      (vka-reset *present-arena*)
      (unless (= s 0)
        (let ((slot (if (< (pc-smp-count c) (pair-samplers))
                        (prog1 (pc-smp-count c) (setf (pc-smp-count c) (+ (pc-smp-count c) 1)))
                        (prog1 (pc-smp-next c) (setf (pc-smp-next c) (mod (+ (pc-smp-next c) 1) (pair-samplers)))))))
          (setf (aref (pc-smp-key c) slot) key (aref (pc-smp-handle c) slot) s)))
      s)))

;;; ---- views and the dummy image --------------------------------------------------------------------

(defun pair-forget-views (c p image)
  "IMAGE's views destroyed (before the image is freed)"
  (declare (type pair-cache c) (type present p) (type u32 image))
  (dotimes (i (pc-view-count c))
    (when (= (aref (pc-view-image c) i) image)
      (vk-destroy-image-view (pr-device p) (aref (pc-view-handle c) i))
      (setf (aref (pc-view-image c) i) 0 (aref (pc-view-key c) i) 0 (aref (pc-view-handle c) i) 0)))
  nil)

(defun pair-view (c p image levels cube)
  "an RGBA8 view of IMAGE's LEVELS levels (CUBE 1: its six layers as a cube), from the cache or made -> its
   handle, 0 on failure"
  (declare (type pair-cache c) (type present p) (type u32 image levels cube))
  (dotimes (i (pc-view-count c))
    (when (= (aref (pc-view-image c) i) image) (return-from pair-view (aref (pc-view-handle c) i))))
  (let ((v (vk-emit-image-view *present-arena* (pr-device p) (host-vkp-image-handle image) 37
                               (if (= cube 1) (vk-value VK_IMAGE_VIEW_TYPE_CUBE) (vk-value VK_IMAGE_VIEW_TYPE_2D))
                               #x06050403 (vk-value VK_IMAGE_ASPECT_COLOR_BIT) levels (if (= cube 1) 6 1))))
    (vka-reset *present-arena*)
    (unless (= v 0)
      (let ((slot (if (< (pc-view-count c) (pair-views))
                      (prog1 (pc-view-count c) (setf (pc-view-count c) (+ (pc-view-count c) 1)))
                      (prog1 (pc-view-next c) (setf (pc-view-next c) (mod (+ (pc-view-next c) 1) (pair-views)))))))
        (unless (= (aref (pc-view-handle c) slot) 0)
          (vk-destroy-image-view (pr-device p) (aref (pc-view-handle c) slot)))
        (setf (aref (pc-view-image c) slot) image (aref (pc-view-key c) slot) image (aref (pc-view-handle c) slot) v)))
    v))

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

(defun pair-texture-find (c address key)
  "the slot of the texture at ADDRESS of KEY, or #xFFFFFFFF"
  (declare (type pair-cache c) (type u32 address) (type u64 key))
  (dotimes (i (pc-tex-count c) #xFFFFFFFF)
    (when (and (= (aref (pc-tex-address c) i) address) (= (aref (pc-tex-key c) i) key)) (return i))))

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
        (pair-forget-views c p (aref (pc-tex-image c) slot))
        (host-vkp-image-free (aref (pc-tex-image c) slot))
        (setf (aref (pc-tex-image c) slot) 0)))
    slot))

;; a texture whose bytes may have changed under it this frame: checked against them at its next use
(defun pair-texture-recheck (c start end)
  "every texture at an address from START up to END to be checked against its bytes at its next use"
  (declare (type pair-cache c) (type u32 start end))
  (dotimes (i (pc-tex-count c))
    (when (and (>= (aref (pc-tex-address c) i) start) (< (aref (pc-tex-address c) i) end))
      (setf (aref (pc-tex-checked c) i) 0)))
  nil)

(defmacro pair-texture-get (c p address key w h layers levels fmt cube hash-form decode-fn)
  "Find or allocate a cached decoded texture in C at ADDRESS/KEY, refreshing via DECODE-FN when HASH-FORM changes once per frame."
  (let ((cv (gensym "C")) (pv (gensym "P")) (addr (gensym "ADDR")) (kv (gensym "KEY"))
        (wv (gensym "W")) (hv (gensym "H")) (lv (gensym "LAY")) (ml (gensym "LVL"))
        (fv (gensym "FMT")) (cb (gensym "CUBE")) (fr (gensym "FRAME")) (sl (gensym "SLOT"))
        (img (gensym "IMG")) (nh (gensym "HASH")))
    `(let* ((,cv ,c) (,pv ,p) (,addr ,address) (,kv ,key) (,wv ,w) (,hv ,h)
            (,lv ,layers) (,ml ,levels) (,fv ,fmt) (,cb ,cube)
            (,fr (+ (pr-frames ,pv) 1)) (,sl (pair-texture-find ,cv ,addr ,kv)))
       (declare (type pair-cache ,cv) (type present ,pv) (type u32 ,addr ,wv ,hv ,lv ,ml ,fv ,cb ,fr ,sl)
                (type u64 ,kv))
       (if (/= ,sl #xFFFFFFFF)
           (progn
             (when (= (pair-texture-check ,cv ,sl ,fr) 1)
               (let ((,nh ,hash-form))
                 (declare (type u64 ,nh))
                 (unless (= ,nh (aref (pc-tex-hash ,cv) ,sl))
                   (setf (aref (pc-tex-hash ,cv) ,sl) ,nh)
                   (when (= (,decode-fn (aref (pc-tex-image ,cv) ,sl)) 0)
                     (setf (aref (pc-tex-hash ,cv) ,sl) 0)))))
             (aref (pc-tex-image ,cv) ,sl))
           (let ((,sl (pair-texture-new ,cv ,pv ,fr)))
             (declare (type u32 ,sl))
             (if (= ,sl #xFFFFFFFF)
                 0
                 (let ((,img (host-vkp-texture ,wv ,hv 1 ,lv ,ml ,fv ,cb)))
                   (declare (type u32 ,img))
                   (setf (aref (pc-tex-address ,cv) ,sl) ,addr (aref (pc-tex-key ,cv) ,sl) ,kv
                         (aref (pc-tex-image ,cv) ,sl) ,img (aref (pc-tex-checked ,cv) ,sl) ,fr
                         (aref (pc-tex-hash ,cv) ,sl) ,hash-form)
                   (if (or (= ,img 0) (= (,decode-fn ,img) 0))
                       (progn (setf (aref (pc-tex-address ,cv) ,sl) 0 (aref (pc-tex-key ,cv) ,sl) 0) 0)
                       ,img))))))))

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

;;; ---- a draw's textures ----------------------------------------------------------------------------

(defun pair-bind-unit (c u view sampler)
  "record VIEW and SAMPLER at texture binding U of cache C for the next descriptor write"
  (declare (type pair-cache c) (type u32 u) (type u64 view sampler))
  (setf (aref (pc-layouts c) u) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
        (aref (pc-views c) u) view
        (aref (pc-samplers c) u) sampler)
  nil)

(defun pair-bind-textures (c p mask)
  "set 0's descriptors for the draw (after the pipeline) from the bindings in MASK -> 1, or 0 when none
   could be made"
  (declare (type pair-cache c) (type present p) (type u32 mask))
  (let ((ok 1))
    (declare (type u32 ok))
    (unless (= mask 0)
      (let ((writes (vk-texture-writes *present-arena* mask (pc-views c) (pc-samplers c) (pc-layouts c) 0)))
        (declare (type u64 writes))
        (setq ok (if (= writes 0)
                     0
                     (vk-emit-descriptors *present-arena* (pr-cb p) (pr-layout p) (pr-device p) (host-vkp-texture-pool)
                                          (host-vkp-texture-set-layout) (logcount mask) writes))))
      (vka-reset *present-arena*))
    ok))
