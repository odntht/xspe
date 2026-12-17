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
;;;; width and 4 height in elements, 5 k (log2 of the smaller padded side), 6
;;;; tiles across, 7 the layout (0 swizzled, 1 tiled, 2 linear), 8 log2 of an
;;;; element's bytes, 9 the palette's first word, 10 the kind (0 elements, 1 P8,
;;;; 2 P4), 11 a linear source's pitch in elements, 12 the last word an index
;;;; may read, 13 invocations a row of the dispatch.
;;;;
;;;; Not uploaded (the unit samples a 1 x 1 black texture, counted): YUV420
;;;; (TODO: its conversion on the GPU), a format whose host element is not a
;;;; power of two bytes in a swizzled or tiled layout.

(in-package :gxmvk)

(defmacro vita-textures () 512)
(defmacro vita-views () 1024)
(defmacro vita-samplers () 128)

(defstruct (vita-texcache (:conc-name vtc-))
  (address (make-array 512 :element-type 'u64 :initial-element 0) :type (simple-array u64 (512)))
  (key (make-array 512 :element-type 'u64 :initial-element 0) :type (simple-array u64 (512)))
  (hash (make-array 512 :element-type 'u64 :initial-element 0) :type (simple-array u64 (512)))
  (image (make-array 512 :element-type 'u32 :initial-element 0) :type (simple-array u32 (512)))
  (vkformat (make-array 512 :element-type 'u32 :initial-element 0) :type (simple-array u32 (512)))
  (checked (make-array 512 :element-type 'u32 :initial-element 0) :type (simple-array u32 (512)))
  (count 0 :type u32) (next 0 :type u32)
  (view-image (make-array 1024 :element-type 'u32 :initial-element 0) :type (simple-array u32 (1024)))
  (view-key (make-array 1024 :element-type 'u64 :initial-element 0) :type (simple-array u64 (1024)))
  (view-handle (make-array 1024 :element-type 'u64 :initial-element 0) :type (simple-array u64 (1024)))
  (view-count 0 :type u32) (view-next 0 :type u32)
  (sampler-key (make-array 128 :element-type 'u64 :initial-element 0) :type (simple-array u64 (128)))
  (sampler-handle (make-array 128 :element-type 'u64 :initial-element 0) :type (simple-array u64 (128)))
  (sampler-count 0 :type u32) (sampler-next 0 :type u32)
  (dummy 0 :type u32)
  (detile 0 :type u64)                    ; the layout's compute pipeline, made at first use
  (views (make-array 20 :element-type 'u64 :initial-element 0) :type (simple-array u64 (20)))
  (samplers (make-array 20 :element-type 'u64 :initial-element 0) :type (simple-array u64 (20)))
  (layouts (make-array 20 :element-type 'u32 :initial-element 0) :type (simple-array u32 (20)))
  (uploads 0 :type u32) (dispatches 0 :type u32) (hits 0 :type u32) (rtt 0 :type u32) (full 0 :type u32)
  (failed 0 :type u32) (yuv 0 :type u32))

(declaim (type vita-texcache *vita-tc*))
(defparameter *vita-tc* (make-vita-texcache))

(defun vita-textures-reset ()
  (let ((c *vita-tc*))
    (setf (vtc-count c) 0 (vtc-next c) 0 (vtc-view-count c) 0 (vtc-view-next c) 0 (vtc-sampler-count c) 0
          (vtc-sampler-next c) 0 (vtc-dummy c) 0 (vtc-detile c) 0 (vtc-uploads c) 0 (vtc-dispatches c) 0
          (vtc-hits c) 0 (vtc-rtt c) 0 (vtc-full c) 0 (vtc-failed c) 0 (vtc-yuv c) 0))
  nil)

(defun vita-textures-close (p)
  (declare (type present p))
  (let ((c *vita-tc*))
    (dotimes (i (vtc-view-count c))
      (unless (= (aref (vtc-view-handle c) i) 0) (vk-destroy-image-view (pr-device p) (aref (vtc-view-handle c) i))))
    (dotimes (i (vtc-sampler-count c)) (vk-destroy-sampler (pr-device p) (aref (vtc-sampler-handle c) i)))
    (unless (= (vtc-detile c) 0) (host-vk-destroy-pipeline (pr-device p) (vtc-detile c) 0)))
  (vita-textures-reset))

(defun vita-textures-say ()
  (let ((c *vita-tc*))
    (lib:say 0 "gxmvk: textures " (udec (vtc-count c)) ", uploads " (udec (vtc-uploads c)) " (dispatches "
             (udec (vtc-dispatches c)) "), hits " (udec (vtc-hits c)) ", render to texture " (udec (vtc-rtt c))
             ", full " (udec (vtc-full c)) ", not made " (udec (vtc-failed c)) " (YUV " (udec (vtc-yuv c)) ")"))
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

(defun vita-store (index value)
  "word INDEX (an i32 id) of the block := VALUE"
  (declare (type u32 index value))
  (isa.spirv:spv-op present::*present-spv* OpStore
                    (isa.spirv:spv-op present::*present-spv* OpAccessChain present::*sx-p-param* :new
                                      present::*sx-params* (present::sx-const 0) index)
                    value)
  nil)

(defun vita-div (a b) (declare (type u32 a b)) (isa.spirv:spv-op present::*present-spv* OpSDiv present::*sx-i32* :new a b))
(defun vita-rem (a b)
  (declare (type u32 a b))
  (if (present:sx-op-banned-p "OpSRem")
      (let* ((q (isa.spirv:spv-op present::*present-spv* OpSDiv present::*sx-i32* :new a b))
             (p (isa.spirv:spv-op present::*present-spv* OpIMul present::*sx-i32* :new q b)))
        (isa.spirv:spv-op present::*present-spv* OpISub present::*sx-i32* :new a p))
      (isa.spirv:spv-op present::*present-spv* OpSRem present::*sx-i32* :new a b)))

(defun vita-detile-begin ()
  "the compute module's head: the block at set 1 binding 2, the invocation's id, 64 a workgroup"
  (let ((m present::*present-spv*))
    (present::present-spv-clear m)
    (isa.spirv:spv-op m OpCapability 'Shader)
    (isa.spirv:spv-op m OpMemoryModel 'Logical 'GLSL450)
    (let ((main (isa.spirv::spv-id m)))
      (setq present::*sx-void* (isa.spirv:spv-op m OpTypeVoid :new)
            present::*sx-i32* (isa.spirv:spv-op m OpTypeInt :new 32 1)
            present::*sx-u32* (isa.spirv:spv-op m OpTypeInt :new 32 0)
            present::*sx-bool* (isa.spirv:spv-op m OpTypeBool :new))
      (setq present::*sx-v3u* (isa.spirv:spv-op m OpTypeVector :new present::*sx-u32* 3))
      (let* ((fn (isa.spirv:spv-op m OpTypeFunction :new present::*sx-void*))
             (rt (isa.spirv:spv-op m OpTypeRuntimeArray :new present::*sx-i32*))
             (st (isa.spirv:spv-op m OpTypeStruct :new rt))
             (pst (isa.spirv:spv-op m OpTypePointer :new 'Uniform st))
             (pgid (isa.spirv:spv-op m OpTypePointer :new 'Input present::*sx-v3u*)))
        (setq present::*sx-p-param* (isa.spirv:spv-op m OpTypePointer :new 'Uniform present::*sx-i32*)
              present::*sx-params* (isa.spirv:spv-op-in m :types OpVariable pst :new 'Uniform)
              present::*sx-gid* (isa.spirv:spv-op-in m :types OpVariable pgid :new 'Input))
        (isa.spirv:spv-op m OpDecorate rt 'ArrayStride 4)
        (isa.spirv:spv-op m OpMemberDecorate st 0 'Offset 0)
        (isa.spirv:spv-op m OpDecorate st 'BufferBlock)
        (isa.spirv:spv-op m OpDecorate present::*sx-params* 'DescriptorSet 1)
        (isa.spirv:spv-op m OpDecorate present::*sx-params* 'Binding 2)
        (isa.spirv:spv-op m OpDecorate present::*sx-gid* 'BuiltIn 'GlobalInvocationId)
        (isa.spirv:spv-op m OpEntryPoint 'GLCompute main "main" present::*sx-gid*)
        (isa.spirv:spv-op m OpExecutionMode main 'LocalSize 64 1 1)
        (isa.spirv:spv-op m OpFunction present::*sx-void* main 'None fn)
        (isa.spirv:spv-op m OpLabel :new))
      main)))

(defun vita-source-element (x y)
  "the element index the level's layout (word 7) puts element (X, Y) at"
  (declare (type u32 x y))
  (present::sx (let ((mode (param 7)))
                 (if (= mode 0) (gxm-morton-yx x y (param 5))
                     (if (= mode 1) (gxm-tile32 x y (param 6))
                         (+ (* y (param 11)) x))))))

(defun vita-byte (s)
  "byte S of the source (S an i32 id), its index clamped to the block"
  (declare (type u32 s))
  (present::sx (logand (lsr (param (min (+ (param 1) (lsr s 2)) (param 12))) (shl (logand s 3) 3)) 255)))

(defun vita-detile-body ()
  (let* ((w (present::sx (+ (present::sx-gid 0) (* (present::sx-gid 1) (param 13)))))
         (merge (present::sx-when-begin (present::sx (< w (param 0))))))
    ;; elements of 4 bytes or more: a word from one load
    (let ((m2 (present::sx-when-begin (present::sx (and (= (param 10) 0) (>= (param 8) 2))))))
      (let* ((es2 (present::sx (- (param 8) 2))) (e (present::sx (lsr w es2)))
             (x (vita-rem e (present::sx (param 3)))) (y (vita-div e (present::sx (param 3))))
             (se (vita-source-element x y))
             (idx (present::sx (min (+ (param 1) (+ (shl se es2) (logand w (- (shl 1 es2) 1)))) (param 12)))))
        (vita-store (present::sx (+ (param 2) w)) (present::sx (param idx))))
      (present::sx-when-end m2))
    ;; elements of 1 or 2 bytes: a byte at a time
    (let ((m2 (present::sx-when-begin (present::sx (and (= (param 10) 0) (< (param 8) 2))))))
      (let ((v (present::sx 0)))
        (dotimes (b 4)
          (let* ((at (present::sx (+ (ash w 2) (present::sx-const b)))) (es (present::sx (param 8)))
                 (e (present::sx (lsr at es)))
                 (x (vita-rem e (present::sx (param 3)))) (y (vita-div e (present::sx (param 3))))
                 (se (vita-source-element x y))
                 (s (present::sx (+ (shl se es) (logand at (- (shl 1 es) 1))))))
            (let ((bits (present::sx-const (* 8 b))))
              (setq v (present::sx (logior v (shl (vita-byte s) bits)))))))
        (vita-store (present::sx (+ (param 2) w)) v))
      (present::sx-when-end m2))
    ;; P8: the texel's index, its palette entry
    (let ((m2 (present::sx-when-begin (present::sx (= (param 10) 1)))))
      (let* ((x (vita-rem w (present::sx (param 3)))) (y (vita-div w (present::sx (param 3))))
             (se (vita-source-element x y)))
        (vita-store (present::sx (+ (param 2) w)) (present::sx (param (min (+ (param 9) (vita-byte se)) (param 12))))))
      (present::sx-when-end m2))
    ;; P4: two texels a byte, the first in the low nibble (unverified)
    (let ((m2 (present::sx-when-begin (present::sx (= (param 10) 2)))))
      (let* ((x (vita-rem w (present::sx (param 3)))) (y (vita-div w (present::sx (param 3))))
             (se (vita-source-element x y))
             (i (present::sx (logand (lsr (vita-byte (present::sx (lsr se 1))) (shl (logand se 1) 2)) 15))))
        (vita-store (present::sx (+ (param 2) w)) (present::sx (param (min (+ (param 9) i) (param 12))))))
      (present::sx-when-end m2))
    (present::sx-when-end merge))
  nil)

(defun vita-detile-pipeline (p)
  "the layout's compute pipeline, made at first use -> its handle, 0 on failure"
  (declare (type present p))
  (let ((c *vita-tc*))
    (when (= (vtc-detile c) 0)
      (vita-detile-begin)
      (vita-detile-body)
      (present::sx-end)
      (let* ((m present::*present-spv*) (words present::*present-spv-words*)
             (n (isa.spirv:spv-finish m words #x00010000)))
        (declare (type u32 n))
        (unless (= n 0)
          (let* ((a *present-arena*) (code (vk-alloc a "uint32_t" n)))
            (unless (= (vka-overflow a) 1)
              (dotimes (i n) (vk-set a "uint32_t" (vk-elt "uint32_t" code i) (aref words i)))
              (let ((module (vk-emit-shader-module a (pr-device p) code (* 4 n))))
                (unless (= module 0)
                  (setf (vtc-detile c) (host-vkp-compute-pipeline module))
                  ;; the pipeline keeps what it needs of the module
                  (host-vk-destroy-shader-module (pr-device p) module 0))))
            (vka-reset a)))))
    (vtc-detile c)))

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

(defun vita-dispatch (p at words)
  "the layout's shader over the block at AT, for WORDS output words -> 1, or 0 when it cannot run"
  (declare (type present p) (type u32 at words))
  (let ((pipe (vita-detile-pipeline p)) (groups (floor (+ words 63) 64)))
    (declare (type u64 pipe) (type u32 groups))
    (when (= pipe 0) (return-from vita-dispatch 0))
    (let* ((gx (min groups 32768)) (gy (floor (+ groups gx -1) gx)))
      (declare (type u32 gx gy))
      (host-vkp-put32 (+ at 52) (* 64 gx))
      (present-end-pass p)
      (host-vkp-compute-dispatch pipe at 0 0 gx gy 1)
      (setf (vtc-dispatches *vita-tc*) (+ (vtc-dispatches *vita-tc*) 1))
      1)))

(defun vita-block-room-p (p block-at end)
  (declare (type present p) (type u32 block-at end))
  (and (<= (+ block-at (* 4 end)) (pr-upload-size p)) (<= (* 4 end) (* 16 1024 1024))
       (<= block-at (- (pr-upload-size p) (* 16 1024 1024)))))

(defun vita-dispatch-block (p at count src dst dw dh pcols prows mode eshift pal kind pitch end image level layer w h)
  "write the detile compute header at AT, advance upload by END words, dispatch COUNT items, and copy into IMAGE -> 0 or 2"
  (declare (type present p) (type u32 at count src dst dw dh pcols prows mode eshift pal kind pitch end image level layer w h))
  (dotimes (i 14)
    (host-vkp-put32 (+ at (* 4 i))
                    (case i (0 count) (1 src) (2 dst) (3 dw) (4 dh)
                          (5 (min (gxm-log2 pcols) (gxm-log2 prows))) (6 (floor (+ dw 31) 32)) (7 mode)
                          (8 eshift) (9 pal) (10 kind) (11 pitch) (12 (- end 1)) (otherwise 0))))
  (setf (pr-upload p) (+ at (* 4 end)))
  (when (= (vita-dispatch p at count) 0) (return-from vita-dispatch-block 2))
  (host-vkp-texture-copy image level layer w h 1 (+ at (* 4 dst)))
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
       (setf (vtc-yuv *vita-tc*) (+ (vtc-yuv *vita-tc*) 1))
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
        (setf (vtc-uploads *vita-tc*) (+ (vtc-uploads *vita-tc*) 1)))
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
  (let* ((c *vita-tc*) (address (gfx-ref g texture u address)) (key (vita-texture-key g u))
         (frame (+ (pr-frames p) 1)) (slot #xFFFFFFFF))
    (declare (type u32 slot))
    (dotimes (i (vtc-count c))
      (when (and (= slot #xFFFFFFFF) (= (aref (vtc-address c) i) address) (= (aref (vtc-key c) i) key))
        (setq slot i)))
    (if (/= slot #xFFFFFFFF)
        (progn
          (unless (= (aref (vtc-checked c) slot) frame)
            (setf (aref (vtc-checked c) slot) frame)
            (let ((hash (vita-texture-hash g u)))
              (unless (= hash (aref (vtc-hash c) slot))
                (setf (aref (vtc-hash c) slot) hash)
                (present-end-pass p)
                (unless (= (vita-upload p g u (aref (vtc-image c) slot)) 0)
                  (setf (aref (vtc-hash c) slot) 0 (vtc-full c) (+ (vtc-full c) 1))))))
          (setf (vtc-hits c) (+ (vtc-hits c) 1))
          (+ slot 1))
        (let* ((code (gfx-ref g texture u format)) (vk (vk-format-of code :texture))
               (cube (= (gfx-ref g texture u kind) (gfx-code texture-kind cube)))
               (flags (logior (if cube 1 0) (if (= (vk-srgb-format vk) 0) 0 4))))
          (when (= vk 0) (return-from vita-texture-image 0))
          (if (< (vtc-count c) (vita-textures))
              (setq slot (vtc-count c))
              (dotimes (k (vita-textures))
                (let ((i (mod (+ (vtc-next c) k) (vita-textures))))
                  (when (and (= slot #xFFFFFFFF) (/= (aref (vtc-checked c) i) frame)) (setq slot i)))))
          (when (= slot #xFFFFFFFF) (return-from vita-texture-image 0))
          (when (= slot (vtc-count c)) (setf (vtc-count c) (+ (vtc-count c) 1)))
          (setf (vtc-next c) (mod (+ slot 1) (vita-textures)))
          (unless (= (aref (vtc-image c) slot) 0)
            (vita-forget-views p (aref (vtc-image c) slot))
            (host-vkp-image-free (aref (vtc-image c) slot)))
          (let ((image (host-vkp-texture (gfx-ref g texture u width) (gfx-ref g texture u height) 1 (if cube 6 1)
                                         (gfx-ref g texture u levels) vk flags)))
            (setf (aref (vtc-address c) slot) address (aref (vtc-key c) slot) key (aref (vtc-image c) slot) image
                  (aref (vtc-vkformat c) slot) vk (aref (vtc-checked c) slot) frame
                  (aref (vtc-hash c) slot) (vita-texture-hash g u))
            (when (= image 0)
              (setf (aref (vtc-address c) slot) 0 (aref (vtc-key c) slot) 0)
              (return-from vita-texture-image 0))
            (present-end-pass p)
            (let ((r (vita-upload p g u image)))
              (declare (type u32 r))
              (cond ((= r 1) (setf (aref (vtc-hash c) slot) 0 (vtc-full c) (+ (vtc-full c) 1)))
                    ((= r 2) (setf (aref (vtc-address c) slot) 0 (aref (vtc-key c) slot) 0)
                     (return-from vita-texture-image 0))))
            (+ slot 1))))))

(defun vita-forget-views (p image)
  (declare (type present p) (type u32 image))
  (let ((c *vita-tc*))
    (dotimes (i (vtc-view-count c))
      (when (= (aref (vtc-view-image c) i) image)
        (vk-destroy-image-view (pr-device p) (aref (vtc-view-handle c) i))
        (setf (aref (vtc-view-image c) i) 0 (aref (vtc-view-key c) i) 0 (aref (vtc-view-handle c) i) 0))))
  nil)

(defun vita-view (p image format view-type swizzle aspect levels layers)
  "a view of IMAGE, from the cache or made -> its handle, 0 on failure"
  (declare (type present p) (type u32 image format view-type swizzle aspect levels layers))
  (let ((c *vita-tc*) (key (present-mix (logior format (ash view-type 32) (ash aspect 40) (ash levels 48)) swizzle)))
    (declare (type u64 key))
    (dotimes (i (vtc-view-count c))
      (when (and (= (aref (vtc-view-image c) i) image) (= (aref (vtc-view-key c) i) key))
        (return-from vita-view (aref (vtc-view-handle c) i))))
    (let ((v (vk-emit-image-view *present-arena* (pr-device p) (host-vkp-image-handle image) format view-type
                                 swizzle aspect levels layers)))
      (vka-reset *present-arena*)
      (unless (= v 0)
        (let ((slot (if (< (vtc-view-count c) (vita-views))
                        (prog1 (vtc-view-count c) (setf (vtc-view-count c) (+ (vtc-view-count c) 1)))
                        (prog1 (vtc-view-next c) (setf (vtc-view-next c) (mod (+ (vtc-view-next c) 1) (vita-views)))))))
          (unless (= (aref (vtc-view-handle c) slot) 0)
            (vk-destroy-image-view (pr-device p) (aref (vtc-view-handle c) slot)))
          (setf (aref (vtc-view-image c) slot) image (aref (vtc-view-key c) slot) key (aref (vtc-view-handle c) slot) v)))
      v)))

(defun vita-sampler (p g u)
  "the VkSampler of sampler U, from the cache or made"
  (declare (type present p) (type gfx g) (type u8 u))
  (let ((c *vita-tc*)
        (key (present-mix (present-mix (present-mix #xCBF29CE484222325
                                                    (logior (gfx-ref g sampler u address-u) (ash (gfx-ref g sampler u address-v) 8)
                                                            (ash (gfx-ref g sampler u min-filter) 16)
                                                            (ash (gfx-ref g sampler u mag-filter) 24)
                                                            (ash (gfx-ref g sampler u mipmap-mode) 32)))
                                       (f32-bits (gfx-ref g sampler u lod-bias)))
                          (f32-bits (gfx-ref g sampler u max-lod)))))
    (declare (type u64 key))
    (dotimes (i (vtc-sampler-count c))
      (when (= (aref (vtc-sampler-key c) i) key) (return-from vita-sampler (aref (vtc-sampler-handle c) i))))
    (let ((s (vk-emit-sampler *present-arena* (pr-device p) g u)))
      (vka-reset *present-arena*)
      (unless (= s 0)
        (let ((slot (if (< (vtc-sampler-count c) (vita-samplers))
                        (prog1 (vtc-sampler-count c) (setf (vtc-sampler-count c) (+ (vtc-sampler-count c) 1)))
                        (prog1 (vtc-sampler-next c)
                          (setf (vtc-sampler-next c) (mod (+ (vtc-sampler-next c) 1) (vita-samplers)))))))
          (setf (aref (vtc-sampler-key c) slot) key (aref (vtc-sampler-handle c) slot) s)))
      s)))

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

(defun vita-dummy (p)
  "a 1 x 1 image of (0, 0, 0, 0) for a unit that cannot be made -> its view"
  (declare (type present p))
  (let ((c *vita-tc*) (format (vk-value VK_FORMAT_R8G8B8A8_UNORM)))
    (when (= (vtc-dummy c) 0)
      (let ((image (host-vkp-texture 1 1 1 1 1 format 0)) (at (present-align p)))
        (when (= image 0) (return-from vita-dummy 0))
        (host-vkp-put32 at 0)
        (setf (pr-upload p) (+ at 4))
        (present-end-pass p)
        (host-vkp-texture-copy image 0 0 1 1 1 at)
        (host-vkp-image-use image 1)
        (setf (vtc-dummy c) image)))
    (vita-view p (vtc-dummy c) format (vk-value VK_IMAGE_VIEW_TYPE_2D) #x06050403 (vk-value VK_IMAGE_ASPECT_COLOR_BIT) 1 1)))

(defun vita-prepare-unit (p g u)
  "unit U's view, sampler and layout for this draw (uploads end the rendering)"
  (declare (type present p) (type gfx g) (type u8 u))
  (let* ((c *vita-tc*)
         (target (if (= (gfx-ref g texture u enable) 1) (vita-target-at p (gfx-ref g texture u address)) 0)))
    (setf (aref (vtc-layouts c) u) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL))
    (cond ((= (gfx-ref g texture u enable) 0)
           (setf (vtc-failed c) (+ (vtc-failed c) 1) (aref (vtc-views c) u) (vita-dummy p)))
          ((/= target 0)
           ;; render to texture: the target's image, whatever guest memory holds
           (let ((image (aref (pr-target-image p) (- target 1)))
                 (vk (present-surface-vk-format (aref (pr-target-format p) (- target 1)))))
             (when (= (aref (pr-sampled p) image) 0)
               (present-end-pass p)
               (host-vkp-image-use image 1)
               (setf (aref (pr-sampled p) image) 1))
             (setf (vtc-rtt c) (+ (vtc-rtt c) 1)
                   (aref (vtc-views c) u) (vita-view p image vk (vk-value VK_IMAGE_VIEW_TYPE_2D) (vita-swizzle-word 0 g u 1)
                                                     (vk-value VK_IMAGE_ASPECT_COLOR_BIT) 1 1))))
          (t
           (let ((entry (vita-texture-image p g u)))
             (if (= entry 0)
                 (setf (vtc-failed c) (+ (vtc-failed c) 1) (aref (vtc-views c) u) (vita-dummy p))
                 (let* ((code (gfx-ref g texture u format)) (vk (aref (vtc-vkformat c) (- entry 1)))
                        (cube (= (gfx-ref g texture u kind) (gfx-code texture-kind cube)))
                        (srgb (and (= (gfx-ref g texture u srgb) 7) (/= (vk-srgb-format vk) 0))))
                   (setf (aref (vtc-views c) u)
                         (vita-view p (aref (vtc-image c) (- entry 1)) (if srgb (vk-srgb-format vk) vk)
                                    (if cube (vk-value VK_IMAGE_VIEW_TYPE_CUBE) (vk-value VK_IMAGE_VIEW_TYPE_2D))
                                    (vita-swizzle-word code g u 0) (vk-value VK_IMAGE_ASPECT_COLOR_BIT)
                                    (gfx-ref g texture u levels) (if cube 6 1))))))))
    (setf (aref (vtc-samplers c) u) (vita-sampler p g u))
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

(defun vita-bind-textures (p mask color-view)
  "set 0's descriptors for the draw (after the pipeline): the prepared units of MASK, and with COLOR-VIEW
   not 0 that colour attachment read in place (binding 20), by the plan the device takes
   (VK-EMIT-DESCRIPTORS). 1, or 0 when none could be made (the pool of the frame is full)"
  (declare (type present p) (type u32 mask) (type u64 color-view))
  (let ((c *vita-tc*) (m mask) (ok 1))
    (declare (type u32 m ok))
    (dotimes (u 20)
      (when (or (= (aref (vtc-views c) u) 0) (= (aref (vtc-samplers c) u) 0))
        (setq m (logand m (lognot (ash 1 u))))))
    (unless (and (= m 0) (= color-view 0))
      (let ((writes (vk-texture-writes *present-arena* m (vtc-views c) (vtc-samplers c) (vtc-layouts c) color-view)))
        (declare (type u64 writes))
        (setq ok (if (= writes 0)
                     0
                     (vk-emit-descriptors *present-arena* (pr-cb p) (pr-layout p) (pr-device p) (host-vkp-texture-pool)
                                          (host-vkp-texture-set-layout)
                                          (+ (logcount m) (if (= color-view 0) 0 1)) writes))))
      (vka-reset *present-arena*))
    ok))
