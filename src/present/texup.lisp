;;;; texup.lisp - generic Vulkan texture upload, detile/decode/repack staging, RT alias/crop lookup, and band/mip orchestration.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Shared Vulkan texture-upload helpers and orchestration macros used by guest GPU presenters:
;;;;   - Pure Vulkan helpers (no guest dependencies): upload-buffer reservation, pitch staging,
;;;;     compressed-block compute decode dispatch, image creation + copy/copy-box commit,
;;;;     depth/stencil aspect checks, render-target alias/crop lookup, texcache lookup + eviction
;;;;     cleanup, view-type/aspect/format resolution, and corner-sampling uniform staging.
;;;;   - Parameterized region-upload and cache-revalidation/mip/slice/band orchestration macros
;;;;     taking guest layout/memory callbacks (static ctil Lisp has no runtime closures).

(in-package :present)

;;; ---- build-time compressed texture decode compute shaders (texdecg -> core:grv -> grvspv) ----

(declaim (type (simple-array (unsigned-byte 64) (40)) *texdec-pipes*))
(defparameter *texdec-pipes* (make-array 40 :element-type '(unsigned-byte 64) :initial-element 0))

(defmacro texdec-format-kind (code)
  "the +TEXDEC-*+ decoder kind for guest texture format CODE (derived from *TEXFMTS*), or 0"
  `(case ,code
     ,@(loop for f in *texfmts*
             for codec = (and (not (tf-host f)) (member :texture (tf-usage f)) (tf-codec f))
             for kind = (and codec (texdec-kind-of-codec codec))
             when (and kind (/= kind 0)) collect `(,(tf-code f) ,kind))
     (otherwise 0)))

(defmacro texdec-format-block-w (code)
  "block width in texels for codec guest format CODE (derived from *TEXFMTS*), or 1"
  `(case ,code
     ,@(loop for f in *texfmts*
             when (and (not (tf-host f)) (member :texture (tf-usage f)) (tf-codec f))
             collect `(,(tf-code f) ,(first (tf-block f))))
     (otherwise 1)))

(defmacro texdec-format-block-h (code)
  "block height in texels for codec guest format CODE (derived from *TEXFMTS*), or 1"
  `(case ,code
     ,@(loop for f in *texfmts*
             when (and (not (tf-host f)) (member :texture (tf-usage f)) (tf-codec f))
             collect `(,(tf-code f) ,(second (tf-block f))))
     (otherwise 1)))

(defun texdec-slot (kind flags)
  "precompiled *TEXDEC-SPV-* slot for decoder KIND and FLAGS (bit 1 selects R32/R32G32 SFLOAT output)"
  (declare (type u32 kind flags))
  (if (and (/= (logand flags 2) 0)
           (texdec-float-kind-p kind))
      (+ kind 20)
      kind))

(defun texdec-build-module (kind)
  "copy build-time grvspv SPIR-V module for codec slot KIND into *PRESENT-SPV-WORDS* -> word count"
  (declare (type u32 kind))
  (when (or (< kind 1) (>= kind 40)) (return-from texdec-build-module 0))
  (let ((off (aref *texdec-spv-off* kind)) (len (aref *texdec-spv-len* kind)))
    (declare (type u32 off len))
    (setf (isa.spirv::spvm-overflow *present-spv*) 0)
    (dotimes (i len len)
      (setf (aref *present-spv-words* i) (aref *texdec-spv-data* (+ off i))))))

(defun texdec-dispatch-block (p kind at width height bw bh flags)
  "run GPU compute decoder KIND over block AT for WIDTH x HEIGHT texels with BW x BH block and FLAGS -> dst offset or #xFFFFFFFF"
  (declare (type present p) (type u32 kind at width height bw bh flags))
  (when (or (< kind 1) (>= kind +texdec-count+)) (return-from texdec-dispatch-block #xFFFFFFFF))
  (let ((slot (texdec-slot kind flags)))
    (declare (type u32 slot))
    (when (= (aref *texdec-pipes* slot) 0)
      (let ((n (texdec-build-module slot)))
        (declare (type u32 n))
        (when (> n 0)
          (let ((mod (present-vk-module (pr-device p) *present-spv-words* n)))
            (declare (type u64 mod))
            (unless (= mod 0)
              (setf (aref *texdec-pipes* slot) (host-vkp-compute-pipeline mod))
              (host-vk-destroy-shader-module (pr-device p) mod 0))))))
    (let ((pipe (aref *texdec-pipes* slot)))
      (declare (type u64 pipe))
      (if (= pipe 0)
          #xFFFFFFFF
          (let* ((texels (* width height))
                 (blocks-x (floor (+ width (- bw 1)) bw))
                 (invocs (if (and (texdec-r16-kind-p kind) (= (logand flags 2) 0))
                             (floor (+ texels 1) 2)
                             texels))
                 (groups (floor (+ (max 1 invocs) 63) 64))
                 (gx (min groups 32768))
                 (gy (floor (+ groups gx -1) gx)))
            (declare (type u32 texels blocks-x invocs groups gx gy))
            (host-vkp-put32 at texels)
            (host-vkp-put32 (+ at 12) width)
            (host-vkp-put32 (+ at 16) blocks-x)
            (host-vkp-put32 (+ at 24) (* 64 gx))
            (host-vkp-put32 (+ at 28) flags)
            (host-vkp-put32 (+ at 32) bw)
            (host-vkp-put32 (+ at 36) bh)
            (present-end-pass p)
            (host-vkp-compute-dispatch pipe at 0 0 gx gy 1)
            (+ at (* 4 *detile-dst*)))))))

(defun texdec-dispatch (p kind at width height)
  "run GPU compute decoder KIND over the block at AT (DETILE-RESERVE) for WIDTH x HEIGHT texels -> dst offset or #xFFFFFFFF"
  (declare (type present p) (type u32 kind at width height))
  (let ((dim (if (= kind +texdec-e5b9g9r9+) 1 4)))
    (declare (type u32 dim))
    (texdec-dispatch-block p kind at width height dim dim 0)))

(defun texdec-close (p)
  "destroy all cached block-decode compute pipelines"
  (declare (type present p))
  (dotimes (k 40)
    (unless (= (aref *texdec-pipes* k) 0)
      (host-vk-destroy-pipeline (pr-device p) (aref *texdec-pipes* k) 0)
      (setf (aref *texdec-pipes* k) 0)))
  nil)

(defmacro present-tex-uput (bytes base off val)
  "Write BYTES (1, 2, 4, or 8) of VAL to the upload buffer at BASE + OFF."
  (case bytes
    (1 `(host-vkp-put8 (+ ,base ,off) ,val))
    (2 `(host-vkp-put16 (+ ,base ,off) ,val))
    (4 `(host-vkp-put32 (+ ,base ,off) ,val))
    (8 `(let ((v64 ,val))
          (host-vkp-put32 (+ ,base ,off) (ldb (byte 32 0) v64))
          (host-vkp-put32 (+ ,base ,off 4) (ldb (byte 32 32) v64))))))

(defmacro present-vk-convert-le (use code src dst n gbytes hbytes)
  "Convert N little-endian guest elements/blocks of format CODE (USE :texture or :vertex) from SRC (GBYTES
   apart) to upload DST (HBYTES apart), repacking via VK-REPACK when needed or copying via HOST-VKP-PUT-GUEST."
  (let ((cv (gensym "CODE")) (sv (gensym "SRC")) (dv (gensym "DST")) (nv (gensym "N"))
        (gv (gensym "GB")) (hv (gensym "HB")) (kv (gensym "K")) (s (gensym "S")) (d (gensym "D")))
    `(let ((,cv ,code) (,sv ,src) (,dv ,dst) (,nv ,n) (,gv ,gbytes) (,hv ,hbytes))
       (declare (type u32 ,cv ,sv ,dv ,nv ,gv ,hv))
       (if (= (vk-format-transform ,cv ,use) 1)
           (dotimes (,kv ,nv)
             (let ((,s (wrap 32 (+ ,sv (* ,kv ,gv)))) (,d (+ ,dv (* ,kv ,hv))))
               (declare (type u32 ,s ,d) (ignorable ,s ,d))
               (macrolet ((rd (bytes off)
                            (if (= bytes 3)
                                `(logior (mem-read 16 (+ ,',s ,off) :le) (ash (mem-read 8 (+ ,',s ,off 2)) 16))
                                `(mem-read ,(* 8 bytes) (+ ,',s ,off) :le)))
                          (wr (bytes off val) `(present-tex-uput ,bytes ,',d ,off ,val)))
                 (vk-repack ,cv ,use rd wr))))
           (host-vkp-put-guest ,dv ,sv (* ,nv ,gv) 0)))))

(defmacro present-vk-convert-be (use code src dst n gbytes hbytes)
  "Convert N big-endian guest elements/blocks of format CODE (USE :texture, :shadow, :color, or :vertex)
   from SRC (GBYTES apart) to upload DST (HBYTES apart): repack via VK-REPACK or byte-swap via HOST-VKP-PUT-GUEST."
  (let ((cv (gensym "CODE")) (sv (gensym "SRC")) (dv (gensym "DST")) (nv (gensym "N"))
        (gv (gensym "GB")) (hv (gensym "HB")) (tr (gensym "TR")) (kv (gensym "K")) (s (gensym "S")) (d (gensym "D")))
    `(let* ((,cv ,code) (,sv ,src) (,dv ,dst) (,nv ,n) (,gv ,gbytes) (,hv ,hbytes) (,tr (vk-format-transform ,cv ,use)))
       (declare (type u32 ,cv ,sv ,dv ,nv ,gv ,hv ,tr))
       (if (= ,tr 1)
           (dotimes (,kv ,nv)
             (let ((,s (wrap 32 (+ ,sv (* ,kv ,gv)))) (,d (+ ,dv (* ,kv ,hv))))
               (declare (type u32 ,s ,d) (ignorable ,s ,d))
               (macrolet ((rd (bytes off) `(mem-read ,(* 8 bytes) (+ ,',s ,off)))
                          (wr (bytes off val) `(present-tex-uput ,bytes ,',d ,off ,val)))
                 (vk-repack ,cv ,use rd wr))))
           (if (= ,gv ,hv)
               (host-vkp-put-guest ,dv ,sv (* ,nv ,gv) ,tr)
               (dotimes (,kv ,nv)
                 (host-vkp-put-guest (+ ,dv (* ,kv ,hv)) (wrap 32 (+ ,sv (* ,kv ,gv))) ,hv ,tr)))))))

(defun present-vk-texture-shape-key (g u)
  "FNV-1a key of abstract gfx texture unit U's shape (format, dimensions, pitch, tile mode, layout)."
  (declare (type gfx g) (type u8 u))
  (present-mix (present-mix (present-mix #xCBF29CE484222325 (gfx-ref g texture u format))
                            (logior (gfx-ref g texture u width) (ash (gfx-ref g texture u height) 16)
                                    (ash (gfx-ref g texture u depth) 32)))
               (logior (gfx-ref g texture u pitch) (ash (gfx-ref g texture u tile-mode) 16)
                       (ash (gfx-ref g texture u layout) 24))))

(defun present-vk-depth-swizzle (w)
  "Collapse any R/G/B/A component swizzle in mapping word W to R (a depth view's single channel)."
  (declare (type u32 w))
  (let ((r 0))
    (declare (type u32 r))
    (dotimes (o 4 r)
      (let ((v (ldb (byte 8 (* 8 o)) w)))
        (setq r (logior r (ash (if (>= v (gfx-code component-swizzle r)) (gfx-code component-swizzle r) v) (* 8 o))))))))

(defmacro pair-upload-blocks-le
    ((p image code w h d wb hb gbytes hbytes tiled-p x-var y-var z-var &optional cache) linear-addr-form tiled-addr-form)
  "Stage level-0 little-endian blocks (WB x HB x D) of format CODE into IMAGE via PRESENT-VK-CONVERT-LE,
   ending any open pass, copying into IMAGE, and transitioning to sampled -> 1 on fit, 0 when upload is full."
  (let ((pv (gensym "P")) (iv (gensym "IMG")) (cv (gensym "CODE")) (wv (gensym "W")) (hv (gensym "H"))
        (dv (gensym "D")) (wbv (gensym "WB")) (hbv (gensym "HB")) (gv (gensym "GB")) (hb2 (gensym "HB2"))
        (tv (gensym "TILED")) (at (gensym "AT")) (row (gensym "ROW")) (cvfn (gensym "CV")))
    `(let* ((,pv ,p) (,iv ,image) (,cv ,code) (,wv ,w) (,hv ,h) (,dv ,d)
            (,wbv ,wb) (,hbv ,hb) (,gv ,gbytes) (,hb2 ,hbytes) (,tv (if ,tiled-p 1 0)))
       (declare (type present ,pv) (type u32 ,iv ,cv ,wv ,hv ,dv ,wbv ,hbv ,gv ,hb2 ,tv))
       (present-end-pass ,pv)
       (let ((,at (present-upload-block ,pv (* ,wbv ,hbv ,dv ,hb2))))
         (declare (type u32 ,at))
         (if (= ,at #xFFFFFFFF)
             0
             (flet ((,cvfn (src dst cnt)
                      (declare (type u32 src dst cnt))
                      (present-vk-convert-le :texture ,cv src dst cnt ,gv ,hb2)))
               (dotimes (,z-var ,dv)
                 (dotimes (,y-var ,hbv)
                   (let ((,row (+ ,at (* ,hb2 ,wbv (+ ,y-var (* ,hbv ,z-var))))))
                     (declare (type u32 ,row))
                     (if (/= ,tv 0)
                         (dotimes (,x-var ,wbv)
                           (,cvfn ,tiled-addr-form (+ ,row (* ,x-var ,hb2)) 1))
                         (,cvfn ,linear-addr-form ,row ,wbv)))))
               (maybe-prof-phase-void 1 (host-vkp-texture-copy ,iv 0 0 ,wv ,hv ,dv ,at))
               (host-vkp-image-use ,iv 1)
               (maybe-prof-upload (wrap 64 (* (the u64 ,wbv) ,hbv ,dv ,hb2)))
               ,@(when cache `((setf (pc-tex-uploads ,cache) (+ (pc-tex-uploads ,cache) 1))))
               1))))))

(defun present-tex-view-type (kind)
  "Vulkan VkImageViewType corresponding to abstract gfx texture-kind KIND."
  (declare (type u8 kind))
  (cond ((gfx-texture-cube-p kind) (vk-value VK_IMAGE_VIEW_TYPE_CUBE))
        ((gfx-texture-cube-array-p kind) (vk-value VK_IMAGE_VIEW_TYPE_CUBE_ARRAY))
        ((gfx-texture-d2-array-p kind) (vk-value VK_IMAGE_VIEW_TYPE_2D_ARRAY))
        ((gfx-texture-3d-p kind) (vk-value VK_IMAGE_VIEW_TYPE_3D))
        (t (vk-value VK_IMAGE_VIEW_TYPE_2D))))

(defun present-tex-aspect (depth reads-stencil)
  "Vulkan VkImageAspectFlags for a sampled texture view (DEPTH and READS-STENCIL are 0/1)."
  (declare (type u8 depth reads-stencil))
  (cond ((/= reads-stencil 0) (vk-value VK_IMAGE_ASPECT_STENCIL_BIT))
        ((/= depth 0) (vk-value VK_IMAGE_ASPECT_DEPTH_BIT))
        (t (vk-value VK_IMAGE_ASPECT_COLOR_BIT))))

(defun present-vk-tex-ds-stencil-p (vkf st-off)
  "1 when host format VKF is a combined depth+stencil format and guest stencil offset ST-OFF /= -1."
  (declare (type u32 vkf) (type (signed-byte 32) st-off))
  (if (and (/= st-off -1)
           (or (= vkf (vk-value VK_FORMAT_D24_UNORM_S8_UINT))
               (= vkf (vk-value VK_FORMAT_D32_SFLOAT_S8_UINT))))
      1 0))

(defun present-resolve-tex-format (p code taddr image srgb-flag d24s8-alias-p)
  "Resolve Vulkan format for guest texture format CODE at TADDR / IMAGE with SRGB-FLAG and optional
   D24S8-ALIAS-P (1 allows aliasing a D24_UNORM_S8_UINT render target) -> (values vkf depth has-stencil)."
  (declare (type present p) (type u32 code image) (type u64 taddr) (type u8 srgb-flag d24s8-alias-p))
  (let* ((vkf0 (vk-format-of code :texture))
         (vkf1 (if (/= vkf0 0) vkf0 (vk-decode-format-of code)))
         (target (present-target-at p taddr))
         (rt-img (if (= target 0) 0 (aref (pr-target-image p) (- target 1))))
         (tvkf (if (= target 0) 0 (present-surface-vk-format (aref (pr-target-format p) (- target 1)))))
         (srgb-cand (if (/= srgb-flag 0) (vk-srgb-format vkf1) 0))
         (srgb (if (and (/= srgb-cand 0) (or (= target 0) (/= image rt-img) (= tvkf srgb-cand))) srgb-cand 0))
         (vkf2 (if (/= srgb 0) srgb vkf1))
         (vkf (if (and (= d24s8-alias-p 1) (= tvkf (vk-value VK_FORMAT_D24_UNORM_S8_UINT))) tvkf vkf2))
         (depth (vk-depth-format-p vkf))
         (has-stencil (or (= vkf (vk-value VK_FORMAT_D24_UNORM_S8_UINT))
                          (= vkf (vk-value VK_FORMAT_D32_SFLOAT_S8_UINT)))))
    (declare (type u32 vkf0 vkf1 target rt-img tvkf srgb-cand srgb vkf2 vkf))
    (values vkf depth has-stencil)))

(defun present-corner-put (data-at u w h rw rh)
  "Write the 6 corner-sampling scale/clamp uniform words for unit U into upload buffer DATA-AT."
  (declare (type u32 data-at u w h rw rh))
  (let ((base (+ data-at (* 4 (+ 180 (* 8 u))))))
    (declare (type u32 base))
    (host-vkp-put32 base (gfx-corner-share w rw))
    (host-vkp-put32 (+ base 4) (gfx-corner-share h rh))
    (host-vkp-put32 (+ base 8) (gfx-corner-edge w rw))
    (host-vkp-put32 (+ base 12) (gfx-corner-edge h rh))
    (host-vkp-put32 (+ base 16) w)
    (host-vkp-put32 (+ base 20) h))
  nil)

(defun present-vk-tex-reserve (p image bl dec-kind tx-mode reg-size lin-bytes dec-bytes repack-bytes d-slice can-flush)
  "Reserve upload buffer space for a texture sub-region -> (values at hdr-bytes lin-words); AT = #xFFFFFFFF on failure."
  (declare (type present p)
           (type u32 image dec-kind tx-mode d-slice)
           (type u64 reg-size lin-bytes dec-bytes repack-bytes)
           (type u8 bl can-flush))
  (let* ((lin-words (logand (+ (floor (+ (wrap 32 lin-bytes) 3) 4) 3) (lognot 3)))
         (hdr-bytes (if (/= dec-kind 0)
                        (if (= bl 1) (* 256 (+ 1 d-slice)) (if (> d-slice 1) (* 256 d-slice) 64))
                        64))
         (at (cond ((/= tx-mode 0)
                    (present-reserve-upload p image 0 (wrap 32 repack-bytes) 0 can-flush))
                   ((/= dec-kind 0)
                    (if (= bl 1)
                        (present-reserve-upload p image 1 (+ (wrap 32 reg-size) (- hdr-bytes 64))
                                                (wrap 32 (+ (* 4 lin-words) dec-bytes)) can-flush)
                        (present-reserve-upload p image 1 (+ (wrap 32 lin-bytes) (- hdr-bytes 64))
                                                (wrap 32 dec-bytes) can-flush)))
                   ((= bl 1)
                    (present-reserve-upload p image 1 (wrap 32 reg-size) (wrap 32 lin-bytes) can-flush))
                   (t
                    (present-reserve-upload p image 0 (wrap 32 lin-bytes) 0 can-flush)))))
    (declare (type u32 lin-words hdr-bytes at))
    (values at hdr-bytes lin-words)))

(defun present-vk-tex-pitch-stage (gva at hdr-bytes wb pitch rows d-slice z-base lin-bytes)
  "Stage pitch-linear guest texels at GVA (starting at Z-BASE) into upload buffer AT + HDR-BYTES."
  (declare (type u64 gva lin-bytes) (type u32 at hdr-bytes wb pitch rows d-slice z-base))
  (let* ((pitch64 pitch) (rows64 rows) (zb64 z-base)
         (src-gva (wrap 64 (+ gva (* zb64 pitch64 rows64)))))
    (declare (type u64 pitch64 rows64 zb64 src-gva))
    (if (= pitch wb)
        (present-guest-put (+ at hdr-bytes) src-gva (wrap 32 lin-bytes))
        (dotimes (r (* rows d-slice))
          (present-guest-put (+ at hdr-bytes (* r wb)) (+ src-gva (* r pitch)) wb))))
  nil)

(defun present-vk-tex-decode-slices (p dec-kind code srgb-astc at bl w h d-slice wb rows out-bpp lin-base-w dec-dst-w)
  "Dispatch compressed-block compute decoding across D-SLICE slices -> output byte offset in upload buffer."
  (declare (type present p)
           (type u32 dec-kind code srgb-astc at w h d-slice wb rows out-bpp lin-base-w dec-dst-w)
           (type u8 bl))
  (let ((slice-lin-w (floor (* wb rows) 4))
        (slice-dec-w (floor (* w h out-bpp) 4))
        (dec-flags (logior srgb-astc (if (= (vk-decode-float-p code) 1) 2 0)))
        (bw (texdec-format-block-w code))
        (fbh (texdec-format-block-h code)))
    (declare (type u32 slice-lin-w slice-dec-w dec-flags bw fbh))
    (dotimes (lz d-slice)
      (let* ((slot-idx (if (= bl 1) (+ 1 lz) (if (> d-slice 1) lz 0)))
             (atz (+ at (* 256 slot-idx)))
             (off-w (* 64 slot-idx))
             (sw (- (+ lin-base-w (* lz slice-lin-w)) off-w))
             (dw (- (+ dec-dst-w (* lz slice-dec-w)) off-w)))
        (declare (type u32 slot-idx atz off-w sw dw))
        (host-vkp-put32 (+ atz 4) sw)
        (host-vkp-put32 (+ atz 20) (- (+ sw slice-lin-w) 1))
        (host-vkp-put32 (+ atz 8) dw)
        (setf *detile-dst* dw)
        (texdec-dispatch-block p dec-kind atz w h bw fbh dec-flags))))
  (+ at (* 4 dec-dst-w)))

(defun present-vk-tex-commit (p image base-w base-h base-d layers-total levels-total host-vkf tex-flags
                              level layer y-base z-base w h d-slice dst gather-slice gather-band has-ds-stencil)
  "Ensure IMAGE exists, transition it to transfer-dst, and copy the staged sub-region from DST -> IMAGE or #xFFFFFFFE."
  (declare (type present p)
           (type u32 image base-w base-h base-d layers-total levels-total host-vkf tex-flags
                 level layer y-base z-base w h d-slice dst)
           (type u8 gather-slice gather-band has-ds-stencil))
  (when (= image 0)
    (setq image (host-vkp-texture base-w base-h base-d layers-total levels-total host-vkf tex-flags))
    (when (= image 0) (return-from present-vk-tex-commit #xFFFFFFFE)))
  (host-vkp-image-use image 3)
  (if (and (= y-base 0) (= z-base 0) (= gather-slice 0) (= gather-band 0) (= has-ds-stencil 0))
      (host-vkp-texture-copy image level layer w h d-slice dst)
      (host-vkp-texture-copy-box image level layer 0 y-base z-base w h d-slice dst 0))
  image)

(defun present-tex-rt-lookup (p gfx taddr kind w h d layers eff-levels host-vkf bpp corner d24s8-alias-p)
  "Check if TADDR matches an active Vulkan render target (2D-array, 2D full/corner, or crop) -> (values hit image)."
  (declare (type present p) (type gfx gfx) (type u64 taddr)
           (type u8 kind d24s8-alias-p)
           (type u32 w h d layers eff-levels host-vkf bpp corner))
  (let ((target (present-target-at p taddr)))
    (declare (type u32 target))
    (unless (= target 0)
      (let* ((rt-image (aref (pr-target-image p) (- target 1)))
             (rw (aref (pr-target-width p) (- target 1)))
             (rh (aref (pr-target-height p) (- target 1)))
             (rlayers (aref (pr-target-layers p) (- target 1)))
             (tvkf (present-surface-vk-format (aref (pr-target-format p) (- target 1))))
             (alias-vkf (if (and (= d24s8-alias-p 1) (= tvkf (vk-value VK_FORMAT_D24_UNORM_S8_UINT)))
                            tvkf host-vkf)))
        (declare (type u32 rt-image rw rh rlayers tvkf alias-vkf))
        (when (and (gfx-texture-d2-array-p kind) (= d 1) (= eff-levels 1) (/= tvkf 0) (= tvkf alias-vkf)
                   (= w rw) (= h rh) (<= layers rlayers)
                   (not (rtcache-attached-p gfx rt-image nil)))
          (return-from present-tex-rt-lookup (values 1 rt-image)))
        (when (and (= kind (gfx-code texture-kind d2)) (= d 1) (= eff-levels 1)
                   (/= tvkf 0) (= tvkf alias-vkf) (<= w rw) (<= h rh))
          (when (and (or (and (= w rw) (= h rh)) (= corner 1))
                     (not (rtcache-attached-p gfx rt-image nil)))
            (return-from present-tex-rt-lookup (values 1 rt-image)))
          (return-from present-tex-rt-lookup
            (values 1 (present-target-crop p rt-image w h alias-vkf bpp)))))))
  (values 0 0))

(defun present-vk-tex-find (p gva code w h depth-or-layers levels layout tile-key pitch total-bytes)
  "Look up or allocate a texcache slot, dropping views and freeing any evicted image -> slot index."
  (declare (type present p) (type u64 gva total-bytes)
           (type u32 code w h depth-or-layers levels tile-key pitch) (type u8 layout))
  (let ((i (texcache-find gva code w h depth-or-layers levels layout tile-key pitch total-bytes)))
    (declare (type u32 i))
    (unless (= *texcache-evicted* 0)
      (present-tex-views-drop p *texcache-evicted*)
      (host-vkp-image-free *texcache-evicted*))
    i))

(defun present-vk-tex-finish (slot image tex-hash gen)
  "Mark texcache SLOT uploaded, transition IMAGE to shader-read, and record HASH and check-serial GEN."
  (declare (type u32 slot image) (type u64 tex-hash gen))
  (host-vkp-image-use image 1)
  (texcache-uploaded slot)
  (texcache-set-hash slot tex-hash)
  (texcache-set-check-serial slot gen)
  (texcache-clear-dirty slot)
  nil)

;;; ---- parameterized region upload & mip/slice/band orchestration macros --------------------------------------

(defmacro present-upload-region-body
    ((p image gva code host-vkf dec-kind out-bpp tx-mode host-bpp bpp w h
      base-w base-h base-d layers-total levels-total tex-flags level layer
      d-slice y-base z-base reg-size lin-bytes dec-bytes repack-bytes
      wb rows full-rows bl bh bd pitch srgb-astc st-off has-ds-stencil
      can-flush gather-slice gather-band band-gy0 band-ngobs)
     &key offset-fn detile-fn stage-band-fn stage-slice-fn
          read8-fn read16-fn read32-fn read64-fn bswap-fn stencil-read8-fn)
  "Generic Vulkan texture sub-region upload body parameterized by guest tiling and memory-read callbacks."
  `(block present-upload-region
     (multiple-value-bind (at hdr-bytes lin-words)
         (present-vk-tex-reserve ,p ,image ,bl ,dec-kind ,tx-mode ,reg-size ,lin-bytes ,dec-bytes ,repack-bytes ,d-slice ,can-flush)
       (declare (type u32 at hdr-bytes lin-words))
       (when (= at #xFFFFFFFF) (return-from present-upload-region 0))
       (let* ((dst 0)
              (detile-bh (if (= ,gather-band 1) 0 ,bh))
              (detile-bd (if (or (= ,gather-slice 1) (= ,gather-band 1)) 0 ,bd))
              (pitch64 ,pitch) (rows64 ,rows)
              (pitch-slice (* pitch64 rows64)))
         (declare (type u32 dst detile-bh detile-bd) (type u64 pitch64 rows64 pitch-slice))
         (cond
           ((/= ,tx-mode 0)
            (setq dst at)
            (dotimes (lz ,d-slice)
              (let* ((gz (+ ,z-base lz)) (gz64 gz))
                (declare (type u32 gz) (type u64 gz64))
                (dotimes (y ,h)
                  (let ((gy (if (= ,gather-band 1) (+ ,y-base y) y)))
                    (declare (type u32 gy))
                    (dotimes (x ,w)
                      (let ((src (wrap 64 (+ ,gva
                                             (if (= ,bl 1)
                                                 (,offset-fn (* x ,bpp) gy gz ,wb ,full-rows ,bh ,bd)
                                                 (+ (* gz64 pitch-slice) (* y ,pitch) (* x ,bpp))))))
                            (uoff (+ dst (* ,host-bpp (+ x (* y ,w) (* lz ,w ,h))))))
                        (declare (type u64 src) (type u32 uoff))
                        (if (= ,tx-mode 1)
                            (macrolet ((rd (bytes off)
                                         (case bytes
                                           (1 `(,',read8-fn (wrap 64 (+ src ,off))))
                                           (2 `(,',read16-fn (wrap 64 (+ src ,off))))
                                           (4 `(,',read32-fn (wrap 64 (+ src ,off))))
                                           (8 `(,',read64-fn (wrap 64 (+ src ,off))))))
                                       (wr (bytes off val) `(present-tex-uput ,bytes uoff ,off ,val)))
                              (vk-repack ,code :texture rd wr))
                            (,bswap-fn ,host-bpp ,tx-mode host-vkp-put8 ,read8-fn uoff src)))))))))
           ((/= ,dec-kind 0)
            (let ((lin-base-w (floor hdr-bytes 4)) (dec-dst-w 0))
              (declare (type u32 lin-base-w dec-dst-w))
              (if (= ,bl 1)
                  (let ((src-w (floor hdr-bytes 4))
                        (size-w (floor (+ (wrap 32 ,reg-size) 3) 4)))
                    (declare (type u32 src-w size-w))
                    (setq lin-base-w *detile-dst*)
                    (setf *detile-out* (floor (+ (wrap 32 ,lin-bytes) 3) 4))
                    (host-vkp-put32 at *detile-out*)
                    (host-vkp-put32 (+ at 4) src-w)
                    (host-vkp-put32 (+ at 20) (- (+ src-w size-w) 1))
                    (cond ((= ,gather-band 1)
                           (,stage-band-fn present-guest-put (+ at hdr-bytes) ,gva ,wb ,bh ,band-gy0 ,band-ngobs))
                          ((= ,gather-slice 1)
                           (,stage-slice-fn present-guest-put (+ at hdr-bytes) ,gva ,reg-size ,wb ,rows ,bh ,bd ,z-base))
                          (t (present-guest-put (+ at hdr-bytes) ,gva (wrap 32 ,reg-size))))
                    (when (= (,detile-fn ,p at ,wb ,rows (if (= (logand ,wb 3) 0) 1 0) ,wb ,rows detile-bh detile-bd) #xFFFFFFFF)
                      (return-from present-upload-region 0))
                    (setq dec-dst-w (+ lin-base-w lin-words)))
                  (progn
                    (setq dec-dst-w *detile-dst*)
                    (present-vk-tex-pitch-stage ,gva at hdr-bytes ,wb ,pitch ,rows ,d-slice ,z-base ,lin-bytes)))
              (setq dst (present-vk-tex-decode-slices ,p ,dec-kind ,code ,srgb-astc at ,bl ,w ,h ,d-slice
                                                      ,wb ,rows ,out-bpp lin-base-w dec-dst-w))))
           ((= ,bl 1)
            (cond ((= ,gather-band 1)
                   (,stage-band-fn present-guest-put (+ at 64) ,gva ,wb ,bh ,band-gy0 ,band-ngobs))
                  ((= ,gather-slice 1)
                   (,stage-slice-fn present-guest-put (+ at 64) ,gva ,reg-size ,wb ,rows ,bh ,bd ,z-base))
                  (t (present-guest-put (+ at 64) ,gva (wrap 32 ,reg-size))))
            (setq dst (,detile-fn ,p at ,wb ,rows (if (= (logand ,wb 3) 0) 1 0) ,wb ,rows detile-bh detile-bd))
            (when (= dst #xFFFFFFFF) (return-from present-upload-region 0)))
           (t
            (setq dst at)
            (present-vk-tex-pitch-stage ,gva at 0 ,wb ,pitch ,rows ,d-slice ,z-base ,lin-bytes)))
         (let ((img (present-vk-tex-commit ,p ,image ,base-w ,base-h ,base-d ,layers-total ,levels-total
                                           ,host-vkf ,tex-flags ,level ,layer ,y-base ,z-base ,w ,h ,d-slice
                                           dst ,gather-slice ,gather-band ,has-ds-stencil)))
           (declare (type u32 img))
           (when (= img #xFFFFFFFE) (return-from present-upload-region #xFFFFFFFE))
           (when (= ,has-ds-stencil 1)
             (let ((sat (present-reserve-upload ,p img 0 (wrap 32 (* ,w ,h ,d-slice)) 0 ,can-flush)))
               (declare (type u32 sat))
               (unless (= sat #xFFFFFFFF)
                 (dotimes (lz ,d-slice)
                   (let* ((gz (+ ,z-base lz)) (gz64 gz))
                     (declare (type u32 gz) (type u64 gz64))
                     (dotimes (y ,h)
                       (let ((gy (if (= ,gather-band 1) (+ ,y-base y) y)))
                         (declare (type u32 gy))
                         (dotimes (x ,w)
                           (let ((src (wrap 64 (+ ,gva
                                                  (if (= ,bl 1)
                                                      (,offset-fn (* x ,bpp) gy gz ,wb ,full-rows ,bh ,bd)
                                                      (+ (* gz64 pitch-slice) (* y ,pitch) (* x ,bpp)))
                                                  ,st-off))))
                             (declare (type u64 src))
                             (host-vkp-put8 (+ sat (+ x (* y ,w) (* lz ,w ,h))) (,stencil-read8-fn src))))))))
                 (host-vkp-texture-copy-box img ,level ,layer 0 ,y-base ,z-base ,w ,h ,d-slice sat
                                            (vk-value VK_IMAGE_ASPECT_STENCIL_BIT)))))
           img)))))

(defmacro present-tex-cache-sync
    ((p gva code vkf host-vkf dec-kind out-bpp tx-mode host-bpp bpp comps fmt-bh
      is-3d layers w h d wb rows bl bl-flag eff-levels bh bd pitch
      layout tile-key tex-flags srgb-astc st-off
      full-fits0 band-plan0 band-fits0 layer-stride total-bytes gen)
     &key upload-fn hash-fn pitch-band-hash-fn row-bytes-fn block-rows-fn
          mip-bh-fn mip-bd-fn bl-size-fn band-step-fn bl-gobs-x-fn
          on-refuse on-made)
  "Generic texcache lookup, small-hash and pitch-band revalidation, and layer/mip/3D-slice/2D-Y-band upload."
  `(block present-tex-sync
     (let* ((i (present-vk-tex-find ,p ,gva ,code ,w ,h (if ,is-3d ,d ,layers) ,eff-levels
                                    ,layout ,tile-key ,pitch ,total-bytes))
            (check-hash-p (<= ,total-bytes (* 4 1024 1024)))
            (pitch-banded-p (and (not ,bl) (not check-hash-p) (= ,eff-levels 1) (= ,layers 1) (= ,d 1) ,band-fits0
                                 (<= (floor (+ ,rows (logand ,band-plan0 #x7FFFFFFF) -1)
                                            (logand ,band-plan0 #x7FFFFFFF))
                                     64)))
            (has-ds-stencil (present-vk-tex-ds-stencil-p ,host-vkf ,st-off))
            (w64 ,w) (wb64 ,wb) (pitch64 ,pitch) (out-bpp64 ,out-bpp) (host-bpp64 ,host-bpp)
            (tex-hash 0))
       (declare (type u32 i) (type u8 has-ds-stencil)
                (type u64 w64 wb64 pitch64 out-bpp64 host-bpp64 tex-hash))
       ;; Small textures (<= 4 MiB): revalidate CPU writes via full-content hash once per sync-gen
       (when (and (= *texcache-fresh* 0) check-hash-p (/= (texcache-check-serial i) ,gen))
         (setq tex-hash (,hash-fn ,gva (wrap 32 ,total-bytes)))
         (when (/= (texcache-hash i) tex-hash)
           (texcache-mark-dirty i 0 #xFFFFFFFFFFFFFFFF)
           (texcache-invalidate i))
         (texcache-set-check-serial i ,gen))
       ;; Large pitch-linear textures (> 4 MiB): revalidate band-by-band so only modified bands upload
       (when (and pitch-banded-p (/= (texcache-image i) 0)
                  (or (= *texcache-fresh* 1) (/= (texcache-check-serial i) ,gen)))
         (let* ((image (texcache-image i))
                (step (logand ,band-plan0 #x7FFFFFFF))
                (nbands (floor (+ ,rows step -1) step))
                (pslot (texcache-pitch-find i))
                (dlo (texcache-dirty-lo i))
                (dhi (texcache-dirty-hi i))
                (uploaded-any 0))
           (declare (type u32 image step nbands pslot) (type u8 uploaded-any) (type u64 dlo dhi))
           (when (or (= pslot 4) (/= (texcache-pitch-nbands pslot) nbands))
             (setq pslot (texcache-pitch-alloc i nbands)))
           (dotimes (b nbands)
             (let* ((row0 (* b step))
                    (brows (min step (- ,rows row0)))
                    (y0 (* row0 ,fmt-bh))
                    (bh-tex (min (- ,h y0) (* brows ,fmt-bh)))
                    (r064 row0) (br64 brows) (bh64 bh-tex)
                    (bgva (wrap 64 (+ ,gva (* r064 pitch64))))
                    (bsz (* pitch64 br64))
                    (bend (wrap 64 (+ bgva bsz)))
                    (hnew (,pitch-band-hash-fn bgva ,wb ,pitch brows))
                    (hold (texcache-pitch-hash pslot b))
                    (overlaps (and (< dlo dhi) (< dlo bend) (< bgva dhi))))
               (declare (type u32 row0 brows y0 bh-tex)
                        (type u64 r064 br64 bh64 bgva bsz bend hnew hold))
               (when (or (/= hnew hold) overlaps)
                 (when (= uploaded-any 0)
                   (present-end-pass ,p)
                   (setq uploaded-any 1))
                 (let* ((blin (* wb64 br64))
                        (bdec (* w64 bh64 out-bpp64))
                        (brep (* w64 bh64 host-bpp64))
                        (res (,upload-fn ,p image bgva ,code ,host-vkf ,dec-kind ,out-bpp
                                         ,tx-mode ,host-bpp ,bpp ,w bh-tex ,w ,h ,d ,layers ,eff-levels ,tex-flags
                                         0 0 1 y0 0 bsz blin bdec brep
                                         ,wb brows ,rows 0 0 0 ,pitch ,srgb-astc ,st-off
                                         has-ds-stencil 1 0 0 0 0)))
                   (declare (type u64 blin bdec brep) (type u32 res))
                   (when (= res 0) (return-from present-tex-sync (,on-refuse 3)))
                   (when (= res #xFFFFFFFE) (return-from present-tex-sync (,on-refuse 2))))
                 (texcache-set-pitch-hash pslot b hnew))))
           (when (= uploaded-any 1)
             (host-vkp-image-use image 1)
             ,on-made)
           (when (= *texcache-fresh* 1)
             (texcache-uploaded i)
             (setq *texcache-fresh* 0))
           (texcache-clear-dirty i)
           (texcache-set-check-serial i ,gen)))
       (when (= *texcache-fresh* 1)
         (let* ((image (texcache-image i))
                (dlo (texcache-dirty-lo i))
                (dhi (texcache-dirty-hi i))
                (partial-p (/= image 0))
                (skip-upload-p 0))
           (declare (type u32 image) (type u64 dlo dhi) (type u8 skip-upload-p))
           (when (and (/= image 0) (>= dlo dhi))
             (if check-hash-p
                 (progn
                   (setq tex-hash (,hash-fn ,gva (wrap 32 ,total-bytes)))
                   (if (/= (texcache-hash i) tex-hash)
                       (setq dlo 0 dhi #xFFFFFFFFFFFFFFFF)
                       (setq skip-upload-p 1)))
                 (setq skip-upload-p 1)))
           (when (= image 0)
             (setq dlo 0 dhi #xFFFFFFFFFFFFFFFF partial-p nil))
           (if (= skip-upload-p 1)
               (progn
                 (texcache-uploaded i)
                 (texcache-set-check-serial i ,gen))
               (progn
                 (present-end-pass ,p)
                 (when (and check-hash-p (= tex-hash 0))
                   (setq tex-hash (,hash-fn ,gva (wrap 32 ,total-bytes))))
                 (let* ((res 0)
                        (multi-flush (if (or (> ,layers 1) (> ,eff-levels 1) (not ,full-fits0)) 1 0))
                        (pslot (if (and pitch-banded-p (= image 0))
                                   (let ((step (logand ,band-plan0 #x7FFFFFFF)))
                                     (texcache-pitch-alloc i (floor (+ ,rows step -1) step)))
                                   4)))
                   (declare (type u32 res pslot) (type u8 multi-flush))
                   (dotimes (layer ,layers)
                     (let* ((l64 layer)
                            (face-gva (wrap 64 (+ ,gva (* l64 ,layer-stride))))
                            (face-end (wrap 64 (+ face-gva ,layer-stride)))
                            (level-off 0))
                       (declare (type u64 l64 face-gva face-end level-off))
                       (when (or (not partial-p) (and (< dlo face-end) (< face-gva dhi)))
                         (dotimes (level ,eff-levels)
                           (let* ((lw (max 1 (ash ,w (- level))))
                                  (lh (max 1 (ash ,h (- level))))
                                  (ld (if ,is-3d (max 1 (ash ,d (- level))) 1))
                                  (lwb (,row-bytes-fn ,comps lw))
                                  (lrows (,block-rows-fn ,comps lh))
                                  (lbh (if ,bl (,mip-bh-fn ,bh lrows level) 0))
                                  (lbd (if (and ,bl ,is-3d) (,mip-bd-fn ,bd ld level) 0))
                                  (lpitch (if ,bl lwb ,pitch))
                                  (lw64 lw) (lh64 lh) (ld64 ld) (lwb64 lwb) (lrows64 lrows) (lpitch64 lpitch)
                                  (lsize (if ,bl (,bl-size-fn lwb lrows ld lbh lbd) (* lpitch64 lrows64 ld64)))
                                  (llin (* lwb64 lrows64 ld64))
                                  (ldec (* lw64 lh64 ld64 out-bpp64))
                                  (lrepack (* lw64 lh64 ld64 host-bpp64))
                                  (lfull (gfx-detile-region-full-fits-p +detile-window+ ,bl (/= ,vkf 0) ,dec-kind ,tx-mode ld lsize llin ldec lrepack))
                                  (l-gva (wrap 64 (+ face-gva level-off)))
                                  (l-end (wrap 64 (+ l-gva lsize))))
                             (declare (type u32 lw lh ld lwb lrows lbh lbd lpitch)
                                      (type u64 lw64 lh64 ld64 lwb64 lrows64 lpitch64
                                            lsize llin ldec lrepack l-gva l-end))
                             (when (or (not partial-p) (and (< dlo l-end) (< l-gva dhi)))
                               (let ((band-row0 0) (band-row1 lrows) (band-partial nil))
                                 (declare (type u32 band-row0 band-row1))
                                 (when (and partial-p (= ld 1) (= has-ds-stencil 0) (< dlo dhi))
                                   (multiple-value-bind (r0 r1)
                                       (texcache-dirty-row-band dlo dhi l-gva lsize lrows ,bl-flag lwb lbh lpitch)
                                     (declare (type u32 r0 r1))
                                     (setq band-row0 r0 band-row1 r1)
                                     (when (or (> r0 0) (< r1 lrows))
                                       (setq band-partial t))))
                                 (cond
                                   ((and band-partial (>= band-row0 band-row1))
                                    nil)
                                   ((and band-partial
                                         (let* ((brows (- band-row1 band-row0))
                                                (y0 (* band-row0 ,fmt-bh))
                                                (bh-tex (min (- lh y0) (* brows ,fmt-bh)))
                                                (br64 brows) (bh64 bh-tex) (r064 band-row0)
                                                (gobs-x (if ,bl (,bl-gobs-x-fn lwb) 0))
                                                (blk-bytes (if ,bl (ash 512 lbh) 0))
                                                (gx64 gobs-x) (bb64 blk-bytes)
                                                (row-blk-bytes (* gx64 bb64))
                                                (by0 (if ,bl (ash band-row0 (- (+ 3 lbh))) 0))
                                                (by064 by0)
                                                (bgva (if ,bl
                                                          (wrap 64 (+ l-gva (* by064 row-blk-bytes)))
                                                          (wrap 64 (+ l-gva (* r064 lpitch64)))))
                                                (bsz (if ,bl (,bl-size-fn lwb brows 1 lbh 0) (* lpitch64 br64)))
                                                (blin (* lwb64 br64))
                                                (bdec (* lw64 bh64 out-bpp64))
                                                (brep (* lw64 bh64 host-bpp64)))
                                           (declare (type u32 brows y0 bh-tex gobs-x blk-bytes by0)
                                                    (type u64 br64 bh64 r064 gx64 bb64 row-blk-bytes by064
                                                          bgva bsz blin bdec brep))
                                           (when (and (> bh-tex 0)
                                                      (gfx-detile-region-full-fits-p +detile-window+ ,bl (/= ,vkf 0)
                                                                                     ,dec-kind ,tx-mode 1 bsz blin bdec brep))
                                             (setq res (,upload-fn ,p image bgva ,code ,host-vkf ,dec-kind ,out-bpp
                                                                   ,tx-mode ,host-bpp ,bpp lw bh-tex ,w ,h ,d ,layers ,eff-levels ,tex-flags
                                                                   level layer 1 y0 0 bsz blin bdec brep
                                                                   lwb brows lrows ,bl-flag lbh 0 lpitch ,srgb-astc ,st-off
                                                                   has-ds-stencil 1 0 0 0 0))
                                             (when (= res 0) (return-from present-tex-sync (,on-refuse 3)))
                                             (when (= res #xFFFFFFFE) (return-from present-tex-sync (,on-refuse 2)))
                                             (when (/= res image) (setq image res) (texcache-set-image i image))
                                             t)))
                                    nil)
                                   (lfull
                                    (setq res (,upload-fn ,p image l-gva ,code ,host-vkf ,dec-kind ,out-bpp
                                                          ,tx-mode ,host-bpp ,bpp lw lh ,w ,h ,d ,layers ,eff-levels ,tex-flags
                                                          level layer ld 0 0 lsize llin ldec lrepack
                                                          lwb lrows lrows ,bl-flag lbh lbd lpitch ,srgb-astc ,st-off
                                                          has-ds-stencil multi-flush 0 0 0 0))
                                    (when (= res 0) (return-from present-tex-sync (,on-refuse 3)))
                                    (when (= res #xFFFFFFFE) (return-from present-tex-sync (,on-refuse 2)))
                                    (when (/= res image) (setq image res) (texcache-set-image i image)))
                                   ((> ld 1)
                                    (let ((ls-size (if ,bl (,bl-size-fn lwb lrows 1 lbh 0) (* lpitch64 lrows64)))
                                          (ls-lin (* lwb64 lrows64))
                                          (ls-dec (* lw64 lh64 out-bpp64))
                                          (ls-repack (* lw64 lh64 host-bpp64)))
                                      (declare (type u64 ls-size ls-lin ls-dec ls-repack))
                                      (dotimes (z ld)
                                        (setq res (,upload-fn ,p image l-gva ,code ,host-vkf ,dec-kind ,out-bpp
                                                              ,tx-mode ,host-bpp ,bpp lw lh ,w ,h ,d ,layers ,eff-levels ,tex-flags
                                                              level layer 1 0 z ls-size ls-lin ls-dec ls-repack
                                                              lwb lrows lrows ,bl-flag lbh lbd lpitch ,srgb-astc ,st-off
                                                              has-ds-stencil 1 1 0 0 0))
                                        (when (= res 0) (return-from present-tex-sync (,on-refuse 3)))
                                        (when (= res #xFFFFFFFE) (return-from present-tex-sync (,on-refuse 2)))
                                        (when (/= res image) (setq image res) (texcache-set-image i image)))))
                                   (t
                                    (let* ((plan (,band-step-fn +detile-window+ ,bl (/= ,vkf 0) ,dec-kind ,tx-mode lw lh lwb lrows lbh ,fmt-bh ,out-bpp ,host-bpp))
                                           (step (logand plan #x7FFFFFFF))
                                           (gband (if (logbitp 31 plan) 1 0))
                                           (gobs-x (if ,bl (,bl-gobs-x-fn lwb) 0))
                                           (blk-bytes (if ,bl (ash 512 lbh) 0))
                                           (gx64 gobs-x) (bb64 blk-bytes)
                                           (row-blk-bytes (* gx64 bb64))
                                           (row0 0) (bidx 0))
                                      (declare (type u32 plan step gobs-x blk-bytes row0 bidx)
                                               (type u8 gband)
                                               (type u64 gx64 bb64 row-blk-bytes))
                                      (when (= step 0) (return-from present-tex-sync (,on-refuse 2)))
                                      (loop while (< row0 lrows)
                                            do (let* ((brows (min step (- lrows row0)))
                                                      (y0 (* row0 ,fmt-bh))
                                                      (bh-tex (min (- lh y0) (* brows ,fmt-bh)))
                                                      (br64 brows) (bh64 bh-tex) (r064 row0)
                                                      (gy0 (ash row0 -3))
                                                      (ngobs (floor (+ brows 7) 8))
                                                      (by0 (if ,bl (ash row0 (- (+ 3 lbh))) 0))
                                                      (by1 (if ,bl (ash (+ row0 brows -1) (- (+ 3 lbh))) 0))
                                                      (by064 by0) (by164 (+ by1 1))
                                                      (ov-lo (if ,bl
                                                                 (wrap 64 (+ l-gva (* by064 row-blk-bytes)))
                                                                 (wrap 64 (+ l-gva (* r064 lpitch64)))))
                                                      (ov-hi (if ,bl
                                                                 (wrap 64 (+ l-gva (* by164 row-blk-bytes)))
                                                                 (wrap 64 (+ ov-lo (* br64 lpitch64)))))
                                                      (bgva (if (= gband 1) l-gva ov-lo))
                                                      (bsz (cond ((not ,bl) (* lpitch64 br64))
                                                                 ((= gband 1) (,bl-size-fn lwb brows 1 0 0))
                                                                 (t (,bl-size-fn lwb brows 1 lbh 0))))
                                                      (blin (* lwb64 br64))
                                                      (bdec (* lw64 bh64 out-bpp64))
                                                      (brep (* lw64 bh64 host-bpp64)))
                                                 (declare (type u32 brows y0 bh-tex gy0 ngobs by0 by1)
                                                          (type u64 br64 bh64 r064 by064 by164
                                                                ov-lo ov-hi bgva bsz blin bdec brep))
                                                 (when (or (not partial-p) (and (< dlo ov-hi) (< ov-lo dhi)))
                                                   (setq res (,upload-fn ,p image bgva ,code ,host-vkf ,dec-kind ,out-bpp
                                                                         ,tx-mode ,host-bpp ,bpp lw bh-tex ,w ,h ,d ,layers ,eff-levels ,tex-flags
                                                                         level layer 1 y0 0 bsz blin bdec brep
                                                                         lwb brows lrows ,bl-flag lbh 0 lpitch ,srgb-astc ,st-off
                                                                         has-ds-stencil 1 0 gband gy0 ngobs))
                                                   (when (= res 0) (return-from present-tex-sync (,on-refuse 3)))
                                                   (when (= res #xFFFFFFFE) (return-from present-tex-sync (,on-refuse 2)))
                                                   (when (/= res image) (setq image res) (texcache-set-image i image))
                                                   (when (and (< pslot 4) (< bidx 64))
                                                     (texcache-set-pitch-hash pslot bidx
                                                                              (,pitch-band-hash-fn bgva lwb lpitch brows))))
                                                 (setq row0 (+ row0 brows) bidx (+ bidx 1)))))))))
                             (setq level-off (+ level-off lsize)))))))
                   (present-vk-tex-finish i image tex-hash ,gen)
                   ,on-made)))))
       (texcache-image i))))

;;; ---- a front end's render targets and their write-back, as neutral entries (src/sys/nx/gpudraw.lisp) ---------
;;; The formats they give are the presenter's own (a VkFormat here): a front end compares them and passes them
;;; back, never reads into them. The read-back buffer is PRESENT-READ-RECT's.

(defun present-tex-format (code)
  "the presenter's format of the abstract state's texture format CODE, 0 for none"
  (declare (type u32 code))
  (vk-format-of code :texture))

(defun present-target-surface-format (p target)
  "the presenter's format of render target TARGET (its slot + 1), 0 for none"
  (declare (type present p) (type u32 target))
  (present-surface-vk-format (aref (pr-target-format p) (- target 1))))

(defun present-format-float-p (f)
  "true when the presenter's format F is sampled as floats"
  (declare (type u32 f))
  (= (vk-format-numeric-kind f) 0))

(defun present-format-d24s8-p (f)
  "true when the presenter's format F is 24-bit depth with 8-bit stencil"
  (declare (type u32 f))
  (= f (vk-value VK_FORMAT_D24_UNORM_S8_UINT)))

(defun present-format-d32fs8-p (f)
  "true when the presenter's format F is 32-bit float depth with 8-bit stencil"
  (declare (type u32 f))
  (= f (vk-value VK_FORMAT_D32_SFLOAT_S8_UINT)))

(defun present-tex-host-bytes (code)
  "the bytes of a texel of colour format CODE as the presenter's image holds it, 0 for none"
  (declare (type u32 code))
  (vk-format-host-bytes code :color))

(defun present-tex-host-transform (code)
  "how colour format CODE's texels become the presenter's (VK-FORMAT-TRANSFORM's code; 1: a copy)"
  (declare (type u32 code))
  (vk-format-transform code :color))

(defmacro present-readback-get (off bytes)
  "BYTES (1, 2 or 4) little-endian at offset OFF of the presenter's read-back buffer"
  `(host-vkp-get ,off ,bytes))

(defmacro present-unpack-color (code reader writer put get)
  "one texel of the presenter's image converted back to colour format CODE (VK-UNPACK's, for :color)"
  `(vk-unpack ,code :color ,reader ,writer ,put ,get))

(defun present-format-numeric-kind (f)
  "how the presenter's format F is sampled or written: 0 floats (and normalized, and depth), 1 unsigned integers,
   2 signed integers"
  (declare (type u32 f))
  (vk-format-numeric-kind f))

(defun present-format-srgb-p (f)
  "true when the presenter's format F is an sRGB one"
  (declare (type u32 f))
  (/= (vk-srgb-format f) 0))

(defun present-vertex-format (code)
  "the presenter's format of the abstract state's vertex attribute format CODE, 0 for none"
  (declare (type u32 code))
  (vk-format-of code :vertex))

(defun present-surface-format (code)
  "the presenter's format of the image a surface format CODE (colour or depth) becomes, 0 for none"
  (declare (type u32 code))
  (present-surface-vk-format code))

(defun present-tex-image-bytes (code)
  "the bytes of a texel of texture format CODE in the presenter's image, 0 for none (an upload's)"
  (declare (type u32 code))
  (vk-format-host-bytes code :texture))

(defun present-tex-image-transform (code)
  "how texture format CODE's texels become the presenter's on upload (VK-FORMAT-TRANSFORM's code)"
  (declare (type u32 code))
  (vk-format-transform code :texture))

(defun present-tex-decode-format (code)
  "the presenter's format a texture of format CODE is decoded to when it has none of its own, 0 for none"
  (declare (type u32 code))
  (vk-decode-format-of code))

(defun present-tex-decode-bytes (code)
  "the bytes of a texel of format CODE once decoded (PRESENT-TEX-DECODE-FORMAT's)"
  (declare (type u32 code))
  (vk-decode-bytes-of code))
