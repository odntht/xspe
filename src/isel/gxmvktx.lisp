;;;; gxmvktx.lisp - the PS Vita GPU's textures as Vulkan images: converted by plan, laid out by a compute shader.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The units a draw's programs sample are derived (isa.gxm:gxm-derive-texture:
;;;; fragment units 0..15, vertex units 16..19) and each becomes a view and a
;;;; sampler pushed as set 0 binding u, as the PS4's do (pm4vktx.lisp):
;;;;
;;;;   images    per guest texture: address, format, size, levels, type, palette;
;;;;             its guest bytes hashed once a frame when used, uploaded again when
;;;;             they change. A unit whose address is a colour target's samples
;;;;             the target's image (render to texture). Cube textures are cube
;;;;             images (6 layers), every level uploaded
;;;;   upload    per level (and face): the guest's elements, in the guest's order,
;;;;             converted by the format's plan (src/isa/vk/format.lisp: copied,
;;;;             or repacked by code generated per format: a conversion of each
;;;;             element, wherever it lies) into the upload buffer; then, for a
;;;;             swizzled or tiled level, or a palette's indices, the GPU lays the
;;;;             elements out in rows (the compute shader below); then the rows
;;;;             are copied into the image. No layout is done on the CPU
;;;;   layout    the compute shader is built from the layouts' own forms
;;;;             (isa.gxm:*gxm-layout-forms*: morton-yx, tile32, as SX expressions,
;;;;             src/present/sx.lisp): word w of the level's rows reads the
;;;;             element the layout puts there; P8 and P4 indices look their
;;;;             U8U8U8U8 entry up in the palette
;;;;
;;;; The compute block at a dynamic offset of set 1 binding 2 (words): 0 the
;;;; output words, 1 the source's first word, 2 the output's, 3 the level's
;;;; width and 4 height in elements, 5 the last word an index may read, 6
;;;; invocations a row of the dispatch, 7 the layout (0 swizzled, 1 tiled, 2
;;;; linear), 8 log2 of an element's bytes, 9 the palette's first word, 10 the
;;;; kind (0 elements, 1 P8, 2 P4), 11 a linear source's pitch in elements, 12
;;;; k (log2 of the smaller padded side), 13 tiles across.
;;;;
;;;; Not uploaded (the unit samples a 1 x 1 black texture, counted): YUV420
;;;; (TODO: its conversion on the GPU), a format whose host element is not a
;;;; power of two bytes in a swizzled or tiled layout.

(in-package :gxmvk)

(declaim (type pair-cache *vita-tc*)
         (type u64 *vita-detile-pipe*)
         (type u32 *vita-tex-uploads* *vita-tex-dispatches* *vita-tex-hits*
               *vita-tex-rtt* *vita-tex-full* *vita-tex-failed* *vita-tex-yuv*))
(defparameter *vita-tc* (make-pair-cache))
(defparameter *vita-detile-pipe* 0)      ; the layout's compute pipeline, made at first use
(defparameter *vita-tex-uploads* 0)
(defparameter *vita-tex-dispatches* 0)
(defparameter *vita-tex-hits* 0)
(defparameter *vita-tex-rtt* 0)
(defparameter *vita-tex-full* 0)
(defparameter *vita-tex-failed* 0)
(defparameter *vita-tex-yuv* 0)

(defun vita-textures-reset ()
  (pair-cache-open *vita-tc*)
  (setq *vita-detile-pipe* 0 *vita-tex-uploads* 0 *vita-tex-dispatches* 0 *vita-tex-hits* 0
        *vita-tex-rtt* 0 *vita-tex-full* 0 *vita-tex-failed* 0 *vita-tex-yuv* 0)
  nil)

(defun vita-textures-close (p)
  (declare (type present p))
  (pair-cache-close *vita-tc* p)
  (unless (= *vita-detile-pipe* 0) (host-vk-destroy-pipeline (pr-device p) *vita-detile-pipe* 0))
  (vita-textures-reset))

(defun vita-textures-say ()
  (lib:say 0 "gxmvk: textures " (udec (pc-tex-count *vita-tc*)) ", uploads " (udec *vita-tex-uploads*)
           " (dispatches " (udec *vita-tex-dispatches*) "), hits " (udec *vita-tex-hits*)
           ", render to texture " (udec *vita-tex-rtt*) ", full " (udec *vita-tex-full*)
           ", not made " (udec *vita-tex-failed*) " (YUV " (udec *vita-tex-yuv*) ")")
  nil)

;;; ---- the layout's compute shader ---------------------------------------------------------------------------

(defmacro define-vita-layout-sx ()
  "the layouts' forms (isa.gxm:*gxm-layout-forms*) as SX expressions; shifts by a variable as SX's own"
  `(progn
     ,@(mapcar (lambda (f)
                 (destructuring-bind (name params form) f
                   `(present::define-sx ,name ,params
                      ,(sublis (list (cons 'isa.gxm::shl 'present::shl) (cons 'isa.gxm::lsr 'present::lsr)) form))))
               *gxm-layout-forms*)))
(define-vita-layout-sx)

(defun vita-source-element (x y)
  "the element index the level's layout (word 7) puts element (X, Y) at"
  (declare (type u32 x y))
  (present::sx (let ((mode (param 7)))
                 (if (= mode 0) (gxm-morton-yx x y (param 12))
                     (if (= mode 1) (gxm-tile32 x y (param 13))
                         (+ (* y (param 11)) x))))))

(defun vita-byte (s)
  "byte S of the source (S an i32 id), its index clamped to the block"
  (declare (type u32 s))
  (present::sx (logand (lsr (param (min (+ (param 1) (lsr s 2)) (param 5))) (shl (logand s 3) 3)) 255)))

(defun vita-detile-body ()
  (let* ((w (present::sx (+ (present::sx-gid 0) (* (present::sx-gid 1) (param 6)))))
         (merge (present::sx-when-begin (present::sx (< w (param 0))))))
    ;; elements of 4 bytes or more: a word from one load
    (let ((m2 (present::sx-when-begin (present::sx (and (= (param 10) 0) (>= (param 8) 2))))))
      (let* ((es2 (present::sx (- (param 8) 2))) (e (present::sx (lsr w es2)))
             (x (detile-rem e (present::sx (param 3)))) (y (detile-div e (present::sx (param 3))))
             (se (vita-source-element x y))
             (idx (present::sx (min (+ (param 1) (+ (shl se es2) (logand w (- (shl 1 es2) 1)))) (param 5)))))
        (detile-store (present::sx (+ (param 2) w)) (present::sx (param idx))))
      (present::sx-when-end m2))
    ;; elements of 1 or 2 bytes: a byte at a time
    (let ((m2 (present::sx-when-begin (present::sx (and (= (param 10) 0) (< (param 8) 2))))))
      (let ((v (present::sx 0)))
        (dotimes (b 4)
          (let* ((at (present::sx (+ (ash w 2) (present::sx-const b)))) (es (present::sx (param 8)))
                 (e (present::sx (lsr at es)))
                 (x (detile-rem e (present::sx (param 3)))) (y (detile-div e (present::sx (param 3))))
                 (se (vita-source-element x y))
                 (s (present::sx (+ (shl se es) (logand at (- (shl 1 es) 1))))))
            (let ((bits (present::sx-const (* 8 b))))
              (setq v (present::sx (logior v (shl (vita-byte s) bits)))))))
        (detile-store (present::sx (+ (param 2) w)) v))
      (present::sx-when-end m2))
    ;; P8: the texel's index, its palette entry
    (let ((m2 (present::sx-when-begin (present::sx (= (param 10) 1)))))
      (let* ((x (detile-rem w (present::sx (param 3)))) (y (detile-div w (present::sx (param 3))))
             (se (vita-source-element x y)))
        (detile-store (present::sx (+ (param 2) w)) (present::sx (param (min (+ (param 9) (vita-byte se)) (param 5))))))
      (present::sx-when-end m2))
    ;; P4: two texels a byte, the first in the low nibble (unverified)
    (let ((m2 (present::sx-when-begin (present::sx (= (param 10) 2)))))
      (let* ((x (detile-rem w (present::sx (param 3)))) (y (detile-div w (present::sx (param 3))))
             (se (vita-source-element x y))
             (i (present::sx (logand (lsr (vita-byte (present::sx (lsr se 1))) (shl (logand se 1) 2)) 15))))
        (detile-store (present::sx (+ (param 2) w)) (present::sx (param (min (+ (param 9) i) (param 5))))))
      (present::sx-when-end m2))
    (present::sx-when-end merge))
  nil)

(defun vita-detile-pipeline (p)
  "the layout's compute pipeline, made at first use -> its handle, 0 on failure"
  (declare (type present p))
  (when (= *vita-detile-pipe* 0)
    (detile-begin)
    (vita-detile-body)
    (setq *vita-detile-pipe* (detile-pipeline-of p)))
  *vita-detile-pipe*)

;;; ---- uploads ------------------------------------------------------------------------------------------------

(defun vita-convert (code src dst n)
  "N elements of texture format CODE from guest SRC (packed) to upload DST by its plan"
  (declare (type u32 code src dst n))
  (if (= (vk-format-transform code :texture) 1)
      (let ((gbytes (gxm-format-bytes code)) (hbytes (vk-format-host-bytes code :texture)))
        (declare (type u32 gbytes hbytes))
        (dotimes (k n)
          (let ((src (wrap 32 (+ src (* k gbytes)))) (dst (+ dst (* k hbytes))))
            (declare (type u32 src dst) (ignorable src dst))
            (vk-repack code :texture vita-guest-word vita-host-word))))
      (host-vkp-put-guest dst src (* n (gxm-format-bytes code)) 0))
  nil)

(defun vita-block-room-p (p block-at end)
  (declare (type present p) (type u32 block-at end))
  (and (<= (+ block-at (* 4 end)) (pr-upload-size p)) (<= (* 4 end) (* 16 1024 1024))
       (<= block-at (- (pr-upload-size p) (* 16 1024 1024)))))

(defun vita-dispatch-block (p at count src dst dw dh pcols prows mode eshift pal kind pitch end image level layer w h)
  "write the detile compute header at AT, advance upload by END words, dispatch COUNT items, and copy into IMAGE -> 0 or 2"
  (declare (type present p) (type u32 at count src dst dw dh pcols prows mode eshift pal kind pitch end image level layer w h))
  (let ((pipe (vita-detile-pipeline p)))
    (declare (type u64 pipe))
    (when (= pipe 0) (return-from vita-dispatch-block 2))
    (host-vkp-put32 at count)
    (host-vkp-put32 (+ at 4) src)
    (host-vkp-put32 (+ at 8) dst)
    (host-vkp-put32 (+ at 20) (- end 1))
    (host-vkp-put32 (+ at 32) eshift)
    (host-vkp-put32 (+ at 36) pal)
    (host-vkp-put32 (+ at 40) kind)
    (host-vkp-put32 (+ at 44) pitch)
    (host-vkp-put32 (+ at 48) (min (gxm-log2 pcols) (gxm-log2 prows)))
    (host-vkp-put32 (+ at 52) (floor (+ dw 31) 32))
    (setf (pr-upload p) (+ at (* 4 end)) *detile-out* count *detile-dst* dst)
    (let ((packed (detile-run p pipe at dw dh mode)))
      (declare (type u32 packed))
      (setq *vita-tex-dispatches* (+ *vita-tex-dispatches* 1))
      (host-vkp-texture-copy image level layer w h 1 packed)))
  0)

(defun vita-upload-level (p g u image level layer base)
  "level LEVEL (face LAYER) of unit U's texture, its guest data at BASE, into IMAGE -> 0, 1 when the
   upload buffer is full, 2 when it cannot be made"
  (declare (type present p) (type gfx g) (type u8 u) (type u32 image level layer base))
  (let* ((code (gfx-ref g texture u format)) (cls (gfx-ref g texture u tile-mode))
         (entries (gxm-palette-entries cls)) (block (gxm-format-block-side code))
         (hbytes (vk-format-host-bytes code :texture))
         (w (max 1 (ash (gfx-ref g texture u width) (- level)))) (h (max 1 (ash (gfx-ref g texture u height) (- level))))
         (cols (floor (+ w block -1) block)) (rows (floor (+ h block -1) block))
         (mode (gxm-layout-mode (gfx-ref g texture u layout)))
         (pcols (gxm-padded-extent mode cols)) (prows (gxm-padded-extent mode rows))
         (pitch (gfx-ref g texture u pitch))
         (block-at (logand (+ (pr-upload p) 255) (lognot 255)))
         (out-bytes (* cols rows hbytes)))
    (declare (type u32 code cls entries block hbytes w h cols rows mode pcols prows pitch block-at out-bytes))
    (cond
      ;; palettes: the indices as they lie, the entries; the GPU looks them up in the level's layout
      ((/= entries 0)
       (let* ((p4 (= entries 16))
              (src-bytes (if (= mode 2) (* pitch h) (if p4 (floor (+ (* pcols prows) 1) 2) (* pcols prows))))
              (src 16) (pal (+ src (* 4 (floor (+ src-bytes 15) 16)))) (dst (+ pal entries)) (end (+ dst (* w h))))
         (declare (type u32 src-bytes src pal dst end))
         (unless (vita-block-room-p p block-at end) (return-from vita-upload-level 1))
         (host-vkp-put-guest (+ block-at (* 4 src)) base src-bytes 0)
         (host-vkp-put-guest (+ block-at (* 4 pal)) (gfx-ref g texture u clut-address) (* 4 entries) 0)
         (return-from vita-upload-level
           (vita-dispatch-block p block-at (* w h) src dst w h pcols prows mode 0 pal
                                (if p4 2 1) (if (= mode 2) (if p4 (* 2 pitch) pitch) w) end image level layer w h))))
      ((/= cls +gxm-class-plain+)
       (setq *vita-tex-yuv* (+ *vita-tex-yuv* 1))
       (return-from vita-upload-level 2))
      ;; linear rows: converted row by row, packed
      ((= mode 2)
       (when (> (+ block-at out-bytes) (pr-upload-size p)) (return-from vita-upload-level 1))
       (if (and (= pitch (* cols (gxm-format-bytes code))) (= (vk-format-transform code :texture) 0))
           (host-vkp-put-guest block-at base (* pitch rows) 0)
           (dotimes (y rows)
             (vita-convert code (wrap 32 (+ base (* y pitch))) (+ block-at (* y cols hbytes)) cols)))
       (setf (pr-upload p) (+ block-at out-bytes))
       (host-vkp-texture-copy image level layer w h 1 block-at))
      ;; swizzled or tiled: the elements converted in their order, then laid out by the GPU
      (t
       (when (/= (ash 1 (gxm-log2 hbytes)) hbytes) (return-from vita-upload-level 2))
       (let* ((src 16) (src-words (floor (+ (* pcols prows hbytes) 15) 16)) (dst (+ src (* 4 src-words)))
              (out-words (floor (+ out-bytes 3) 4)) (end (+ dst (* 4 (floor (+ out-words 3) 4)))))
         (declare (type u32 src src-words dst out-words end))
         (unless (vita-block-room-p p block-at end) (return-from vita-upload-level 1))
         (vita-convert code base (+ block-at (* 4 src)) (* pcols prows))
         (return-from vita-upload-level
           (vita-dispatch-block p block-at out-words src dst cols rows pcols prows mode (gxm-log2 hbytes) 0 0 cols end
                                image level layer w h)))))
    0))

(defun vita-upload (p g u image)
  "every level (and face) of unit U's texture into IMAGE -> 0, 1 when the upload buffer is full, 2 when it
   cannot be made"
  (declare (type present p) (type gfx g) (type u8 u) (type u32 image))
  (multiple-value-bind (bytes block) (gxm-texture-upload-unit (gfx-ref g texture u format) (gfx-ref g texture u tile-mode))
    (declare (type u32 bytes block))
    (let* ((cube (= (gfx-ref g texture u kind) (gfx-code texture-kind cube)))
           (w (gfx-ref g texture u width)) (h (gfx-ref g texture u height)) (levels (gfx-ref g texture u levels))
           (type (gxm-texture-layout-type (gfx-ref g texture u layout) levels cube))
           (face (if cube (gxm-cube-face-bytes (if (= levels 1) 15 0) w h bytes block) 0))
           (r 0))
      (declare (type u32 w h levels type face r))
      (dotimes (f (if cube 6 1))
        (dotimes (l levels)
          (when (= r 0)
            (setq r (vita-upload-level p g u image l f
                                       (wrap 32 (+ (gfx-ref g texture u address) (* f face)
                                                   (gxm-level-offset type (if (= levels 1) 1 0) w h bytes block l))))))))
      (when (= r 0)
        (host-vkp-image-use image 1)
        (setq *vita-tex-uploads* (+ *vita-tex-uploads* 1)))
      r)))

;;; ---- the cache --------------------------------------------------------------------------------------------

(defun vita-texture-key (g u)
  (declare (type gfx g) (type u8 u))
  (present-mix (present-mix (present-mix (present-mix #xCBF29CE484222325 (gfx-ref g texture u format))
                                         (logior (gfx-ref g texture u width) (ash (gfx-ref g texture u height) 16)
                                                 (ash (gfx-ref g texture u levels) 32)))
                            (logior (gfx-ref g texture u pitch) (ash (gfx-ref g texture u layout) 24)
                                    (ash (gfx-ref g texture u kind) 32) (ash (gfx-ref g texture u tile-mode) 40)))
               (gfx-ref g texture u clut-address)))

(defun vita-texture-hash (g u)
  "the content hash of the texture's bytes (all of them up to 64 KiB, else 256 bytes per 4 KiB) and its palette"
  (declare (type gfx g) (type u8 u))
  (let* ((address (wrap 32 (gfx-ref g texture u address)))
         (bytes (min #x1000000 (* (max 1 (gfx-ref g texture u pitch)) (gfx-ref g texture u height) 2)))
         (h (if (<= bytes #x10000)
                (host-mem-hash address bytes)
                (let ((x #xCBF29CE484222325))
                  (declare (type u64 x))
                  (loop for o of-type u32 from 0 below bytes by #x1000
                        do (setq x (present-mix x (host-mem-hash (wrap 32 (+ address o)) (min 256 (- bytes o))))))
                  x))))
    (declare (type u32 address bytes) (type u64 h))
    (if (= (gfx-ref g texture u clut-address) 0)
        h
        (present-mix h (host-mem-hash (wrap 32 (gfx-ref g texture u clut-address)) 1024)))))

(defun vita-texture-image (p g u)
  "unit U's image, uploaded when new or changed -> its cache entry + 1, 0 when it cannot be made"
  (declare (type present p) (type gfx g) (type u8 u))
  (let* ((c *vita-tc*) (address (wrap 32 (gfx-ref g texture u address))) (key (vita-texture-key g u))
         (frame (+ (pr-frames p) 1)) (slot (pair-texture-find c address key)))
    (declare (type u32 address frame slot))
    (if (/= slot #xFFFFFFFF)
        (progn
          (when (= (pair-texture-check c slot frame) 1)
            (let ((hash (vita-texture-hash g u)))
              (unless (= hash (aref (pc-tex-hash c) slot))
                (setf (aref (pc-tex-hash c) slot) hash)
                (present-end-pass p)
                (unless (= (vita-upload p g u (aref (pc-tex-image c) slot)) 0)
                  (setf (aref (pc-tex-hash c) slot) 0)
                  (setq *vita-tex-full* (+ *vita-tex-full* 1))))))
          (setq *vita-tex-hits* (+ *vita-tex-hits* 1))
          (+ slot 1))
        (let* ((code (gfx-ref g texture u format)) (vk (vk-format-of code :texture))
               (cube (= (gfx-ref g texture u kind) (gfx-code texture-kind cube)))
               (flags (logior (if cube 1 0) (if (= (vk-srgb-format vk) 0) 0 4))))
          (when (= vk 0) (return-from vita-texture-image 0))
          (setq slot (pair-texture-new c p frame))
          (when (= slot #xFFFFFFFF) (return-from vita-texture-image 0))
          (let ((image (host-vkp-texture (gfx-ref g texture u width) (gfx-ref g texture u height) 1 (if cube 6 1)
                                         (gfx-ref g texture u levels) vk flags)))
            (setf (aref (pc-tex-address c) slot) address (aref (pc-tex-key c) slot) key
                  (aref (pc-tex-image c) slot) image (aref (pc-tex-vkformat c) slot) vk
                  (aref (pc-tex-checked c) slot) frame (aref (pc-tex-hash c) slot) (vita-texture-hash g u))
            (when (= image 0)
              (setf (aref (pc-tex-address c) slot) 0 (aref (pc-tex-key c) slot) 0)
              (return-from vita-texture-image 0))
            (present-end-pass p)
            (let ((r (vita-upload p g u image)))
              (declare (type u32 r))
              (cond ((= r 1) (setf (aref (pc-tex-hash c) slot) 0) (setq *vita-tex-full* (+ *vita-tex-full* 1)))
                    ((= r 2) (setf (aref (pc-tex-address c) slot) 0 (aref (pc-tex-key c) slot) 0)
                     (return-from vita-texture-image 0))))
            (+ slot 1))))))

(defun vita-swizzle-word (code g u rtt)
  "the view's component mapping of unit U: its swizzle over the format's channels, through the plan's
   mapping (a render target's channels as they are)"
  (declare (type u32 code) (type gfx g) (type u8 u) (type u1 rtt))
  (let ((w 0))
    (declare (type u32 w))
    (dotimes (o 4)
      (let* ((s (case o (0 (gfx-ref g texture u swizzle-r)) (1 (gfx-ref g texture u swizzle-g))
                  (2 (gfx-ref g texture u swizzle-b)) (otherwise (gfx-ref g texture u swizzle-a))))
             (v (if (or (< s (gfx-code component-swizzle r)) (= rtt 1))
                    s
                    (vk-texture-channel code (- s (gfx-code component-swizzle r))))))
        (setq w (logior w (ash v (* 8 o))))))
    w))

(defun vita-prepare-unit (p g u)
  "unit U's view, sampler and layout for this draw (uploads end the rendering)"
  (declare (type present p) (type gfx g) (type u8 u))
  (let* ((c *vita-tc*)
         (target (if (= (gfx-ref g texture u enable) 1) (present-color-target-at p (gfx-ref g texture u address)) 0)))
    (setf (aref (pc-layouts c) u) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL))
    (cond ((= (gfx-ref g texture u enable) 0)
           (setq *vita-tex-failed* (+ *vita-tex-failed* 1))
           (setf (aref (pc-views c) u) (pair-dummy c p 0)))
          ((/= target 0)
           ;; render to texture: the target's image, whatever guest memory holds
           (let ((image (aref (pr-target-image p) (- target 1)))
                 (vk (present-surface-vk-format (aref (pr-target-format p) (- target 1)))))
             (when (= (aref (pr-sampled p) image) 0)
               (present-end-pass p)
               (host-vkp-image-use image 1)
               (setf (aref (pr-sampled p) image) 1))
             (setq *vita-tex-rtt* (+ *vita-tex-rtt* 1))
             (setf (aref (pc-views c) u) (pair-view-of c p image vk (vk-value VK_IMAGE_VIEW_TYPE_2D)
                                                       (vita-swizzle-word 0 g u 1)
                                                       (vk-value VK_IMAGE_ASPECT_COLOR_BIT) 1 1))))
          (t
           (let ((entry (vita-texture-image p g u)))
             (if (= entry 0)
                 (progn (setq *vita-tex-failed* (+ *vita-tex-failed* 1))
                        (setf (aref (pc-views c) u) (pair-dummy c p 0)))
                 (let* ((code (gfx-ref g texture u format)) (vk (aref (pc-tex-vkformat c) (- entry 1)))
                        (cube (= (gfx-ref g texture u kind) (gfx-code texture-kind cube)))
                        (srgb (and (= (gfx-ref g texture u srgb) 7) (/= (vk-srgb-format vk) 0))))
                   (setf (aref (pc-views c) u)
                         (pair-view-of c p (aref (pc-tex-image c) (- entry 1)) (if srgb (vk-srgb-format vk) vk)
                                       (if cube (vk-value VK_IMAGE_VIEW_TYPE_CUBE) (vk-value VK_IMAGE_VIEW_TYPE_2D))
                                       (vita-swizzle-word code g u 0) (vk-value VK_IMAGE_ASPECT_COLOR_BIT)
                                       (gfx-ref g texture u levels) (if cube 6 1))))))))
    (setf (aref (pc-samplers c) u) (pair-sampler c p g u))
    nil))

(defun vita-prepare-textures (p g mask)
  "the units of MASK (bit u: unit u) derived from the GPU's state and prepared (before the rendering) -> the
   mask of units to bind"
  (declare (type present p) (type sgx g) (type u32 mask))
  (let ((gfx (sgx-gfx g)))
    (dotimes (u 20)
      (when (logbitp u mask)
        (gxm-derive-texture g gfx u)
        (lib:say 2 "gxmvk: texture " (udec u) " at " (hex (gfx-ref gfx texture u address) 8) " "
                 (udec (gfx-ref gfx texture u width)) "x" (udec (gfx-ref gfx texture u height)) " format "
                 (hex (gfx-ref gfx texture u format) 1) " layout " (udec (gfx-ref gfx texture u layout)) " levels "
                 (udec (gfx-ref gfx texture u levels)) " host " (hex (vk-format-of (gfx-ref gfx texture u format) :texture) 1)
                 " enable " (udec (gfx-ref gfx texture u enable)))
        (vita-prepare-unit p gfx u))))
  mask)
