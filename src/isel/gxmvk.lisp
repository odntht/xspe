;;;; gxmvk.lisp - the pair GXM -> Vulkan: the PS Vita GPU's scenes and draws through the presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The GPU's state (src/isa/gxm) is derived into the abstract graphics
;;;; state at each scene and draw (derive.lisp); what only the Vita's GPU
;;;; needs on Vulkan is here, as the PS4's is in pm4vk*.lisp. Package GXMVK.
;;;;
;;;;   programs   each GXP translated (ISEL:USSESPV-PROGRAM: a SPIR-V module and
;;;;              its SHADE-IFACE) once per stage and key (a USSE-SHADE-KEY: the
;;;;              attributes' kinds, the texture units' formats, VITA-KEY), the
;;;;              Vulkan modules cached by the GXP's address, its bytes and the
;;;;              key's hash; a program that fails is remembered, said once with
;;;;              its reason (USM-WHY, USM-FAIL-OP, USM-FAIL-PC), and its draws
;;;;              skipped
;;;;   vertices   each attribute of the vertex program at its location (its rank
;;;;              among the GXP's attributes: GXP-ATTRIBUTE-LOCATION), binding =
;;;;              location, its elements 0..the largest index read (or the
;;;;              instances, a stream indexed by instance) converted by the
;;;;              format's plan into the upload buffer
;;;;   indices    the guest's, copied, 16 or 32-bit
;;;;   textures   the units the programs sample (gxmvktx.lisp)
;;;;
;;;; The binding contract with the translation (src/isel/ussespvt.lisp's
;;;; header has the same list; a change goes into both):
;;;;
;;;;   attributes  an attribute parameter's input location is its rank among
;;;;               the GXP's attribute parameters; the shader reads a vec4 of
;;;;               floats (U8..S16 scaled, the N forms normalised, F16 and F32
;;;;               floats)
;;;;   data block  per draw, in the upload buffer, set 1 binding 2 (a storage
;;;;               buffer at a dynamic offset, host-vkp-bind-gcn), 32-bit words:
;;;;               0..15 the vertex program's uniform buffers' word offsets in
;;;;               the block (containers 0..13, 14 the default one; 0 for none),
;;;;               16..31 the fragment program's, 32 and 33 the viewport's z
;;;;               offset and scale (f32), 34 1 when the viewport is on, 35 and
;;;;               36 the pass's width and height (f32); from word 64 each
;;;;               buffer's words, copied from guest memory: as many as its
;;;;               container's size in the GXP (what the program loads into SA)
;;;;               or as its uniforms reach (GXP-CONTAINER-WORDS), whichever is
;;;;               more
;;;;   textures    set 0: the fragment program's unit u at binding u (0..15),
;;;;               the vertex program's unit u at 16 + u (16..19)
;;;;   transform   the depth transform in one of two forms (VITA-DEPTH-FORM): the
;;;;               vertex program applies the viewport's z (z' = zscale z +
;;;;               zoffset w: GXM's [-w, w] into Vulkan's [0, w] for the default
;;;;               0.5 and 0.5), or the viewport's depth range does (zoffset -+
;;;;               zscale, clip z in [-w, w]); with the viewport off it turns the window
;;;;               coordinates into clip coordinates over the pass (x' = 2 x /
;;;;               width - 1, y' alike, z' = w: ScarletNX's); the Vulkan
;;;;               viewport is GXM's x y transform (the pass when off), its
;;;;               depth range [0, 1] in form 0
;;;;   targets    the colour surface and the depth/stencil surface as the
;;;;              presenter's images, one per address; a scene without force
;;;;              load starts with depth and stencil at its background values,
;;;;              as the GPU's on-chip depth does; a display buffer that is a
;;;;              target is shown from its image (PRESENT-VITA-TARGET-IMAGE); the
;;;;              colour surface is loaded from guest memory at a scene's start
;;;;              and written back at its end
;;;;   state      viewport, scissor, cull,
;;;;              depth, stencil (both faces), blend; polygon modes other than
;;;;              fill are drawn filled, counted (*VITA-FILLED*: the feature
;;;;              fillModeNonSolid is not in Vulkan's required set); multisampled
;;;;              targets are drawn at one sample, counted (*VITA-MSAA*)
;;;;
;;;; The machine calls PRESENT-VITA-SCENE-BEGIN, -DRAW and -SCENE-END from its
;;;; GXM-EVENT (src/sys/vita/gpu.lisp).

(defpackage :gxmvk
  (:use :cl :core :isa.gxm :isa.vk :present)
  ;; SX's own operators (src/present/sx.lisp), for the layout's compute shader (gxmvktx.lisp)
  (:import-from :present #:param #:shl #:lsr)
  (:export #:present-vita-draw #:present-vita-scene-begin #:present-vita-scene-end #:present-vita-target-image
           #:*vita-draws* #:*vita-skips* #:*vita-why* #:*vita-filled* #:*vita-msaa* #:vita-say-status))

(in-package :gxmvk)

(defmacro vita-modules () 512)

(declaim (type u32 *vita-draws* *vita-skips* *vita-why* *vita-filled* *vita-msaa* *vita-mod-count* *vita-mod-next*
               *vita-made* *vita-failed*)
         (type (simple-array u32 (9)) *vita-why-count*)
         (type (simple-array u64 (512)) *vita-mod-key* *vita-mod-handle*)
         (type (simple-array u32 (512)) *vita-mod-in* *vita-mod-samplers* *vita-mod-color*)
         (type (simple-array u32 (8192)) *vita-mod-words*)
         (type (simple-array u32 (16)) *vita-offsets*))
(defparameter *vita-draws* 0)
(defparameter *vita-skips* 0)
(defparameter *vita-why* 0)              ; the last skip's reason: 1 program, 2 data, 3 vertices, 4 pass, 5 pipeline,
                                         ; 6 viewport or scissor, 7 indices
(defparameter *vita-why-count* (make-array 9 :element-type 'u32 :initial-element 0))
(defparameter *vita-filled* 0)           ; draws with a line or point polygon mode, drawn filled
(defparameter *vita-msaa* 0)             ; draws to a multisampled target, at one sample
(defparameter *vita-made* 0)             ; modules translated
(defparameter *vita-failed* 0)           ; programs that did not translate
;; modules: key (GXP, stage, its bytes, the key), handle (0: the translation failed), the inputs it reads,
;; the texture units it samples, the words of each of its 15 uniform buffers
(defparameter *vita-mod-key* (make-array 512 :element-type 'u64 :initial-element 0))
(defparameter *vita-mod-handle* (make-array 512 :element-type 'u64 :initial-element 0))
(defparameter *vita-mod-in* (make-array 512 :element-type 'u32 :initial-element 0))
(defparameter *vita-mod-samplers* (make-array 512 :element-type 'u32 :initial-element 0))
(defparameter *vita-mod-color* (make-array 512 :element-type 'u32 :initial-element 0)) ; 1: reads its pixel's colour
(defparameter *vita-mod-words* (make-array 8192 :element-type 'u32 :initial-element 0))   ; 16 a module
(defparameter *vita-mod-count* 0)
(defparameter *vita-mod-next* 0)
(defparameter *vita-offsets* (make-array 16 :element-type 'u32 :initial-element 0))     ; this draw's bindings
(declaim (type isel:usse-shade-key *vita-key*))
(defparameter *vita-key* (isel:make-usse-shade-key))  ; the key of the program translated next (VITA-KEY)

(defun vita-skip (p why)
  (declare (type present p) (type u32 why))
  (setq *vita-skips* (+ *vita-skips* 1) *vita-why* why)
  (when (< why 9) (setf (aref *vita-why-count* why) (+ (aref *vita-why-count* why) 1)))
  (present-skip p 0)
  nil)

(defun present-gpu-open (p)
  (declare (type present p) (ignorable p))
  (setq *vita-mod-count* 0 *vita-mod-next* 0 *vita-write-backs-said* 0)
  (vita-textures-reset)
  nil)

(defun present-gpu-close (p)
  (declare (type present p))
  (dotimes (i *vita-mod-count*)
    (unless (= (aref *vita-mod-handle* i) 0) (host-vk-destroy-shader-module (pr-device p) (aref *vita-mod-handle* i) 0)))
  (setq *vita-mod-count* 0 *vita-mod-next* 0)
  (vita-textures-close p)
  nil)

;;; ---- programs ----------------------------------------------------------------------------------------------

(defun vita-module (p gxp stage key)
  "the module of the GXP at GXP for STAGE (0 vertex, 1 fragment) under *VITA-KEY*, whose hash is KEY (VITA-KEY)
   -> its cache slot + 1, 0 when it cannot be made"
  (declare (type present p) (type u32 gxp stage) (type u64 key))
  (when (= (gxp-p gxp) 0) (return-from vita-module 0))
  (let ((k (present-mix (present-mix (present-mix (logior gxp (ash stage 32)) key)
                                     (host-mem-hash gxp (min 65536 (max 16 (gxp-size gxp)))))
                        (gxp-size gxp))))
    (declare (type u64 k))
    (dotimes (i *vita-mod-count*)
      (when (= (aref *vita-mod-key* i) k)
        (return-from vita-module (if (= (aref *vita-mod-handle* i) 0) 0 (+ i 1)))))
    (let* ((mod (isel:ussespv-program gxp (if (= stage 0) (gfx-code shade-stage vertex) (gfx-code shade-stage fragment))
                                      *vita-key*))
           (n (isel:usm-count mod)) (h 0)
           (slot (if (< *vita-mod-count* (vita-modules))
                     (prog1 *vita-mod-count* (setq *vita-mod-count* (+ *vita-mod-count* 1)))
                     (prog1 *vita-mod-next*
                       (unless (= (aref *vita-mod-handle* *vita-mod-next*) 0)
                         (host-vk-destroy-shader-module (pr-device p) (aref *vita-mod-handle* *vita-mod-next*) 0))
                       (setq *vita-mod-next* (mod (+ *vita-mod-next* 1) (vita-modules)))))))
      (declare (type u32 n slot) (type u64 h))
      (unless (= n 0)
        (let* ((a *present-arena*) (code (vk-alloc a "uint32_t" n)) (words (isel:usm-words mod)))
          (if (= (vka-overflow a) 1)
              (vka-reset a)
              (progn
                (dotimes (i n) (vk-set a "uint32_t" (vk-elt "uint32_t" code i) (aref words i)))
                (setq h (vk-emit-shader-module a (pr-device p) code (* 4 n)))
                (vka-reset a)))))
      (if (= h 0)
          (progn (setq *vita-failed* (+ *vita-failed* 1))
                 (when (>= lib:*fmt-verbose* 1)
                   (host-write-string "gxmvk: the program (stage ")
                   (host-write-udec stage)
                   (host-write-string ") at ")
                   (host-write-hex gxp 8)
                   (host-write-string " is not translated (")
                   (host-write-udec (isel:usm-why mod))
                   (host-write-string ": ")
                   (isel:ussespv-say-why mod)
                   (host-write-string "); its draws are skipped")
                   (host-newline)))
          (setq *vita-made* (+ *vita-made* 1)))
      (let ((f (isel:usm-iface mod)))
        (setf (aref *vita-mod-key* slot) k (aref *vita-mod-handle* slot) h
              (aref *vita-mod-in* slot) (sif-in-used f) (aref *vita-mod-samplers* slot) (sif-sampler-used f)
              (aref *vita-mod-color* slot) (sif-reads-color f)))
      ;; each buffer's words: as many as the translation reads into SA (the container's size), or as its
      ;; uniforms reach, whichever is more
      (dotimes (c 15)
        (setf (aref *vita-mod-words* (+ (* 16 slot) c)) (min 4096 (gxm-gxp-container-words gxp c))))
      (if (= h 0) 0 (+ slot 1)))))

;;; ---- the depth transform's form ------------------------------------------------------------------------------
;;; GXM's viewport maps z / w in [-1, 1] to zoffset + zscale z / w. Two forms make it on Vulkan:
;;;   0  in the vertex program, z' = zscale z + zoffset w (two words of the data block, two multiplies, an
;;;      add), the viewport's depth range 0..1: every device;
;;;   1  in the viewport, its depth range zoffset - zscale .. zoffset + zscale with clip z in [-w, w]
;;;      (VK_EXT_depth_clip_control, VK_EXT_depth_range_unrestricted): nothing in the program; the
;;;      viewport is set at each draw in both forms.
;;; The forms are ranked when the kit is built, by what their cost models price them (VITA-DEPTH-FORM-COSTS:
;;; the GPU model's units for the program's operations, the Vulkan command costs for what each form adds
;;; to a draw); the run takes the cheapest the device takes (VK-ON of what the form needs: the extensions
;;; it was made with, less what the driver table or KIT_VK_OFF turns off).

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vita-depth-form-costs ()
    "-> (form-0 form-1): what each form adds to a vertex and a draw, in cost units"
    (flet ((u (op type) (or (isa.spirv::spv-op-cost-units op type) 0)))
      (list (+ (* 2 (u "OpAccessChain" 'isa.spirv::u32)) (* 2 (u "OpLoad" 'isa.spirv::u32))
               (* 2 (u "OpBitcast" 'isa.spirv::f32)) (* 2 (u "OpFMul" 'isa.spirv::f32)) (u "OpFAdd" 'isa.spirv::f32))
            ;; the viewport's depth range rides on the vkCmdSetViewport both forms make
            0))))

(defmacro vita-depth-form-cost (form)
  "what FORM adds, in cost units (a build-time constant)"
  (nth form (vita-depth-form-costs)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *vita-depth-form-needs*
    '((0) (1 "VK_EXT_depth_clip_control" "VK_EXT_depth_range_unrestricted"))
    "each form of the depth transform, and what the device must take for it"))

(defmacro vita-depth-form-preferred ()
  "the form of the depth transform the build's cost models price lower (0 on a tie)"
  (destructuring-bind (c0 c1) (vita-depth-form-costs) (if (< c1 c0) 1 0)))

(defmacro vita-depth-form-pick ()
  "the cheapest form of the depth transform the device takes (the forms ranked when the kit is built)"
  (let ((forms (stable-sort (copy-list *vita-depth-form-needs*) #'<
                            :key (lambda (f) (nth (car f) (vita-depth-form-costs))))))
    `(cond ,@(mapcar (lambda (f) `((and ,@(mapcar (lambda (e) `(= (vk-on ,e) 1)) (cdr f))) ,(car f))) forms)
           (t 0))))

(declaim (type u32 *vita-depth-form* *vita-depth-said*))
(defparameter *vita-depth-form* 0)
(defparameter *vita-depth-said* 0)

(defun vita-depth-form ()
  "the form of the depth transform this device takes: the build's, or 0"
  (let* ((want (vita-depth-form-preferred)) (form (vita-depth-form-pick)))
    (declare (type u32 want form))
    (when (= *vita-depth-said* 0)
      (setq *vita-depth-said* 1)
      (when (>= lib:*fmt-verbose* 1)
        (host-write-string (if (= form 1) "gxmvk: the depth transform in the viewport (form 1"
                               "gxmvk: the depth transform in the vertex program (form 0"))
        (host-write-string (if (= want 1) "; the build's 1: costs " "; the build's 0: costs "))
        (host-write-udec (vita-depth-form-cost 0))
        (host-write-string " and ")
        (host-write-udec (vita-depth-form-cost 1))
        (host-write-string ")")
        (host-newline)))
    form))

(defun vita-key (g stage)
  "the translation's key (*VITA-KEY*, a USSE-SHADE-KEY) for STAGE (0 vertex, 1 fragment) from G -> its hash,
   for the presenter's module cache: each attribute's kind (0, floats: every attribute is fed as its
   format's plan gives, VITA-VERTEX-INPUT) and the SceGxmTextureFormat of each texture unit the stage
   reads (a fragment program's units 0-15, a vertex program's 16-19 as its units 0-3)"
  (declare (type sgx g) (type u32 stage))
  (let ((k *vita-key*))
    (dotimes (i 16)
      (let* ((u (if (= stage 0) (if (< i 4) (+ 16 i) 0) i))
             (t0 (aref (sgx-tex g) (* 4 u))) (t1 (aref (sgx-tex g) (+ (* 4 u) 1))) (t3 (aref (sgx-tex g) (+ (* 4 u) 3))))
        (declare (type u32 u))
        (setf (aref (isel:usk-attr-kind k) i) 0
              (aref (isel:usk-tex-format k) i) (if (and (= stage 0) (>= i 4)) 0 (gxm-tex-format t0 t1 t3)))))
    (setq *vita-depth-form* (vita-depth-form))
    (setf (isel:usk-harness k) 0 (isel:usk-local-read k) (if (= (vk-on "VK_KHR_dynamic_rendering_local_read") 1) 1 0)
          (isel:usk-depth-form k) (if (= *vita-depth-form* 1) 1 0))
    (isel:ussespv-key-hash k)))

(defun vita-min-depth (g gfx)
  "the viewport's depth range: 0..1 (form 0, or the viewport off), or zoffset -+ zscale (form 1)"
  (declare (type sgx g) (type gfx gfx))
  (if (and (= *vita-depth-form* 1) (= (sgx-viewport-on g) 1))
      (- (aref (sgx-viewport g) 4) (aref (sgx-viewport g) 5))
      (min 1.0 (max 0.0 (gfx-ref gfx viewport 0 min-depth)))))

(defun vita-max-depth (g gfx)
  (declare (type sgx g) (type gfx gfx))
  (if (and (= *vita-depth-form* 1) (= (sgx-viewport-on g) 1))
      (+ (aref (sgx-viewport g) 4) (aref (sgx-viewport g) 5))
      (min 1.0 (max 0.0 (gfx-ref gfx viewport 0 max-depth)))))

;;; ---- the data block ----------------------------------------------------------------------------------------

(defun vita-data (p g vs fs)
  "both programs' uniform buffers into the upload buffer, bound -> 1, or 0 when there is no room"
  (declare (type present p) (type sgx g) (type u32 vs fs))
  ;; the binding's range (present.c's GCN_DATA_BYTES, 16 MB) lies in the chunk
  (present-upload-room p (+ 256 (* 16 1024 1024)))
  (let* ((at (logand (+ (pr-upload p) 255) (lognot 255))) (next 64) (v (sgx-viewport g)))
    (declare (type u32 at next))
    (when (> (+ at (* 16 1024 1024)) (pr-upload-size p)) (return-from vita-data 0))
    (dotimes (s 2)
      (let ((slot (- (if (= s 0) vs fs) 1)))
        (declare (type u32 slot))
        (dotimes (c 16)
          (let ((words (if (< c 15) (aref *vita-mod-words* (+ (* 16 slot) c)) 0))
                (address (aref (sgx-uniform g) (+ c (* 16 s)))))
            (declare (type u32 words address))
            (if (or (= words 0) (= address 0))
                (host-vkp-put32 (+ at (* 4 (+ c (* 16 s)))) 0)
                (progn
                  (when (> (+ at (* 4 (+ next words))) (pr-upload-size p)) (return-from vita-data 0))
                  (host-vkp-put-guest (+ at (* 4 next)) address (* 4 words) 0)
                  (host-vkp-put32 (+ at (* 4 (+ c (* 16 s)))) next)
                  (setq next (+ next words))))))))
    (host-vkp-put32 (+ at 128) (f32-bits (aref v 4)))
    (host-vkp-put32 (+ at 132) (f32-bits (aref v 5)))
    (host-vkp-put32 (+ at 136) (sgx-viewport-on g))
    (let ((gfx (sgx-gfx g)))
      (host-vkp-put32 (+ at 140) (f32-bits (float (gfx-ref gfx pass width) 1.0)))
      (host-vkp-put32 (+ at 144) (f32-bits (float (gfx-ref gfx pass height) 1.0))))
    (setf (pr-upload p) (+ at (* 4 next)))
    (host-vkp-bind-gcn at)
    1))

;;; ---- vertices and indices ---------------------------------------------------------------------------------

(defun vita-index (g k)
  (declare (type sgx g) (type u32 k))
  (if (= (sgx-index-format g) 0)
      (mem-read 16 (wrap 32 (+ (sgx-indices g) (* 2 k))) :le)
      (mem-read 32 (wrap 32 (+ (sgx-indices g) (* 4 k))) :le)))

(defun vita-max-index (g)
  "the largest index the draw reads"
  (declare (type sgx g))
  (let ((m 0))
    (declare (type u32 m))
    (dotimes (k (sgx-count g)) (setq m (max m (vita-index g k))))
    m))

;; one element converted by a repack plan: the guest's words little-endian
(defmacro vita-guest-word (bytes offset)
  (if (= bytes 3)
      `(logior (mem-read 16 (+ src ,offset) :le) (ash (mem-read 8 (+ src ,offset 2)) 16))
      `(mem-read ,(* 8 bytes) (+ src ,offset) :le)))
(defmacro vita-host-word (bytes offset value)
  `(,(ecase bytes (1 'host-vkp-put8) (2 'host-vkp-put16) (4 'host-vkp-put32)) (+ dst ,offset) ,value))

(defun vita-convert-vertex (code src dst)
  "one element of vertex format CODE from guest SRC to upload DST by its plan"
  (declare (type u32 code src dst))
  (if (= (vk-format-transform code :vertex) 1)
      (vk-repack code :vertex vita-guest-word vita-host-word)
      (host-vkp-put-guest dst src (gxm-format-bytes code) 0))
  nil)

(defun vita-vertex-input (p g pg last used)
  "every attribute of the vertex program into PG and the upload buffer -> 0, or 1 when the draw cannot
   be made (no room, a format with no host plan, an input the program reads that no attribute feeds)"
  (declare (type present p) (type sgx g) (type gfx pg) (type u32 last used))
  (let ((fed 0) (vgxp (sgx-vertex-gxp g)))
    (declare (type u32 fed vgxp))
    (dotimes (i 16)
      (setf (gfx-ref pg vertex-attribute i enable) 0 (gfx-ref pg vertex-binding i stride) 0
            (gfx-ref pg vertex-binding i input-rate) (gfx-code input-rate vertex) (gfx-ref pg vertex-binding i divisor) 1
            (aref *vita-offsets* i) 0))
    (dotimes (k (sgx-attr-count g))
      (let* ((loc (gxp-attribute-location vgxp (aref (sgx-attr-register g) k)))
             (code (gxm-attribute-format (aref (sgx-attr-format g) k) (aref (sgx-attr-components g) k)))
             (vk (vk-format-of code :vertex)) (s (aref (sgx-attr-stream g) k))
             (instanced (logbitp 1 (aref (sgx-stream-source g) s)))
             (count (if instanced (max 1 (sgx-instances g)) (+ last 1)))
             (stride (aref (sgx-stream-stride g) s))
             (hbytes (vk-format-host-bytes code :vertex)) (gbytes (gxm-format-bytes code))
             (base (wrap 32 (+ (aref (sgx-stream-address g) s) (aref (sgx-attr-offset g) k)))))
        (declare (type u32 loc code vk s count stride hbytes gbytes base))
        (when (< loc 16)
          (when (= vk 0) (return-from vita-vertex-input 1))
          (let ((at (present-align p)))
            (declare (type u32 at))
            (when (> (+ at (* count hbytes)) (pr-upload-size p)) (return-from vita-vertex-input 1))
            (if (and (= stride gbytes) (= (vk-format-transform code :vertex) 0))
                (host-vkp-put-guest at base (* count gbytes) 0)
                (dotimes (v count)
                  (vita-convert-vertex code (wrap 32 (+ base (* v stride))) (+ at (* v hbytes)))))
            (setf (pr-upload p) (+ at (* count hbytes)) (aref *vita-offsets* loc) at fed (logior fed (ash 1 loc))
                  (gfx-ref pg vertex-attribute loc enable) 1 (gfx-ref pg vertex-attribute loc binding) loc
                  (gfx-ref pg vertex-attribute loc format) vk (gfx-ref pg vertex-attribute loc offset) 0
                  (gfx-ref pg vertex-binding loc stride) (if (= stride 0) 0 hbytes)
                  (gfx-ref pg vertex-binding loc input-rate) (if instanced (gfx-code input-rate instance)
                                                                 (gfx-code input-rate vertex)))))))
    (setf (gfx-ref pg vertex-binding count) 16)
    (if (= (logand used (lognot fed)) 0) 0 1)))

;;; ---- scenes --------------------------------------------------------------------------------------------------
;;; A scene's colour surface is its memory at the scene's start and goes back to memory at its end, as the console's
;;; GPU loads and stores each tile [SCARLETNX src/vita/gpu/render.c: "a scene's color surface is an image loaded
;;; from its memory when the scene begins and stored back when it ends"]. Linear rows are STRIDE pixels apart; a
;;; 32-bit tiled surface is in 32 x 32 tiles, a 32-bit swizzled one with sides that are powers of two in Z order
;;; (layout.lisp, as ScarletNX lays them out); each pixel in the host bytes the plan gives the guest's format
;;; (VK-FORMAT-TRANSFORM: as they are, or every n swapped). Neither load nor store, counted and said once each: a
;;; format whose host bytes are not the guest's, a multisampled target (drawn at one sample), a surface past the
;;; write-back buffer (16 MiB) or the upload buffer.

(declaim (type u32 *vita-write-backs* *vita-write-backs-refused* *vita-write-backs-said* *vita-loads*))
(defparameter *vita-write-backs* 0)
(defparameter *vita-write-backs-refused* 0)
(defparameter *vita-write-backs-said* 0)   ; a bit for each reason said
(defparameter *vita-loads* 0)

(defun vita-write-back-refused (why address)
  (declare (type u32 why address))
  (setq *vita-write-backs-refused* (+ *vita-write-backs-refused* 1))
  (unless (logbitp why *vita-write-backs-said*)
    (setq *vita-write-backs-said* (logior *vita-write-backs-said* (ash 1 why)))
    (case why
      (0 (lib:say 0 "gxmvk: the colour surface at " (hex address 8) " is not loaded from or written back to guest"
                  " memory (its format's host bytes are not the guest's)"))
      (1 (lib:say 0 "gxmvk: the colour surface at " (hex address 8) " is not loaded from or written back to guest"
                  " memory (it is multisampled, drawn at one sample)"))
      (t (lib:say 0 "gxmvk: the colour surface at " (hex address 8) " is not loaded from or written back to guest"
                  " memory (it is larger than the write-back or the upload buffer, 16 MiB)"))))
  nil)

(defun vita-target-at (p address)
  "the colour target at guest ADDRESS -> its slot + 1, 0 for none"
  (declare (type present p) (type u64 address))
  (dotimes (i (pr-target-count p) 0)
    (when (and (= (aref (pr-target-address p) i) address)
               (not (vk-depth-format-p (present-surface-vk-format (aref (pr-target-format p) i)))))
      (return (+ i 1)))))

(defun vita-surface-refused-p (g code w h address)
  "when the colour surface at ADDRESS of format CODE, W x H, is neither loaded nor stored, report it and return t"
  (declare (type sgx g) (type u32 code w h address))
  (let ((why (cond ((or (= (vk-format-transform code :color) 1) (= (vk-format-of code :color) 0)) 0)
                   ((/= (sgx-target-msaa g) 0) 1)
                   ((> (* w h (gxm-format-bytes code)) (* 16 1024 1024)) 2))))
    (when why (vita-write-back-refused why address) t)))

(defun vita-transfer-color (g address code w h bytes at load-p)
  "copy the colour surface between guest memory and upload offset AT (LOAD-P: guest -> upload, else upload -> guest)"
  (declare (type sgx g) (type u32 address code w h bytes at) (type boolean load-p))
  (let ((swap (vk-format-transform code :color)) (stride (* (max (sgx-color-stride g) w) bytes))
        (layout (gxm-color-surface-layout (sgx-color-type g) w h bytes)))
    (declare (type u32 swap stride layout))
    (dotimes (y h)
      (if (= layout 0)
          (let ((ga (wrap 32 (+ address (* y stride)))) (ua (+ at (* y w bytes))) (n (* w bytes)))
            (if load-p (host-vkp-put-guest ua ga n swap) (host-vkp-get-guest ga ua n swap)))
          (dotimes (x w)
            (let ((ga (gxm-surface-pixel-address layout address stride x y w h bytes)) (ua (+ at (* 4 (+ x (* y w))))))
              (if load-p (host-vkp-put-guest ua ga 4 swap) (host-vkp-get-guest ga ua 4 swap))))))))

(defun vita-load-color (p g)
  "the scene's colour surface: its memory into the presenter's image of it"
  (declare (type present p) (type sgx g))
  (let* ((gfx (sgx-gfx g)) (address (sgx-color-data g)) (code (gfx-ref gfx color-target 0 format))
         (w (gfx-ref gfx pass width)) (h (gfx-ref gfx pass height)))
    (declare (type u32 address code w h))
    (when (or (= address 0) (= code 0) (= w 0) (= h 0) (vita-surface-refused-p g code w h address))
      (return-from vita-load-color nil))
    (let* ((image (present-target p address w h code)) (bytes (gxm-format-bytes code)) (size (* w h bytes)))
      (declare (type u32 image bytes size))
      (when (= image 0) (return-from vita-load-color nil))
      (present-end-pass p)
      (present-upload-room p (+ size 16))
      (let ((at (present-align p)))
        (declare (type u32 at))
        (when (> (+ at size) (pr-upload-size p)) (return-from vita-load-color (vita-write-back-refused 2 address)))
        (vita-transfer-color g address code w h bytes at t)
        (setf (pr-upload p) (+ at size))
        (host-vkp-texture-copy image 0 0 w h 1 at)
        (setq *vita-loads* (+ *vita-loads* 1)))))
  nil)

(defun present-vita-scene-begin (g)
  "a scene: its targets, the colour surface loaded from memory; depth and stencil at the background values unless
   the scene loads them"
  (declare (type sgx g))
  (let ((p *present*))
    (when (= (pr-open p) 0) (return-from present-vita-scene-begin nil))
    (present-frame p)
    (vita-load-color p g)
    (let ((gfx (sgx-gfx g)) (pg *present-gfx*))
      (when (and (= (present-pass p gfx) 1) (/= (pr-pass-depth p) 0) (= (sgx-depth-load g) 0))
        (let ((aspects (logior 2 (if (= (gfx-ref gfx depth-target stencil-format) 0) 0 4))))
          (declare (type u32 aspects))
          (gfx-clear pg aspects 0 0.0 0.0 0.0 0.0 (min 1.0 (max 0.0 (bits-f32 (sgx-depth-background g))))
                     (sgx-stencil-background g) 0 0 (pr-pass-width p) (pr-pass-height p))
          (let ((gfx pg)) (vk-emit-clear *present-arena* (pr-cb p) gfx))
          (vka-reset *present-arena*)))))
  nil)

(defun present-vita-scene-end (g)
  "the scene's colour surface: the presenter's image of it into its memory, waited for"
  (declare (type sgx g))
  (let* ((p *present*) (address (sgx-color-data g))
         (slot (if (or (= (pr-open p) 0) (= address 0)) 0 (vita-target-at p address))))
    (declare (type u32 slot))
    (when (/= slot 0)
      (let* ((i (- slot 1)) (code (aref (pr-target-format p) i)) (image (aref (pr-target-image p) i))
             (w (aref (pr-target-width p) i)) (h (aref (pr-target-height p) i)) (bytes (gxm-format-bytes code)))
        (declare (type u32 i code image w h bytes))
        (cond ((vita-surface-refused-p g code w h address))
              ((/= (progn (present-end-pass p) (present-frame p) (host-vkp-read-image image w h 0 bytes)) 0)
               (vita-write-back-refused 2 address))
              (t (present-flush p) (host-vkp-wait) (setq *vita-write-backs* (+ *vita-write-backs* 1))
                 (vita-transfer-color g address code w h bytes 0 nil))))))
  nil)

;;; ---- draws --------------------------------------------------------------------------------------------------

(defun present-vita-draw (g)
  "the draw of G's state and derived abstract state, through the presenter"
  (declare (type sgx g))
  (let ((p *present*))
    (when (= (pr-open p) 0) (return-from present-vita-draw nil))
    (present-frame p)
    (let* ((gfx (sgx-gfx g)) (pg *present-gfx*) (a *present-arena*)
           (vs (vita-module p (sgx-vertex-gxp g) 0 (vita-key g 0)))
           (fs (vita-module p (sgx-fragment-gxp g) 1 (vita-key g 1)))
           (textures 0) (last 0))
      (declare (type u32 vs fs textures last))
      (when (or (= vs 0) (= fs 0)) (return-from present-vita-draw (vita-skip p 1)))
      (let ((vw (gfx-ref gfx viewport 0 width)) (vh (gfx-ref gfx viewport 0 height)))
        (unless (and (> (abs vw) 0.5) (> (abs vh) 0.5) (< (abs vw) 32768.0) (< (abs vh) 32768.0)
                     (> (gfx-ref gfx scissor 0 width) 0) (> (gfx-ref gfx scissor 0 height) 0))
          (return-from present-vita-draw (vita-skip p 6))))
      (when (= (vita-data p g vs fs) 0) (return-from present-vita-draw (vita-skip p 2)))
      (setq last (vita-max-index g))
      ;; the textures first: uploads end the rendering
      (setq textures (vita-prepare-textures p g (logior (logand (aref *vita-mod-samplers* (- fs 1)) #xFFFF)
                                                        (logand (aref *vita-mod-samplers* (- vs 1)) #xF0000))))
      (let ((at (present-align p)) (bytes (* (sgx-count g) (if (= (sgx-index-format g) 0) 2 4))))
        (declare (type u32 at bytes))
        (when (> (+ at bytes) (pr-upload-size p)) (return-from present-vita-draw (vita-skip p 7)))
        (host-vkp-put-guest at (sgx-indices g) bytes 0)
        (setf (pr-upload p) (+ at bytes))
        (setf (pr-want-read p) (aref *vita-mod-color* (- fs 1)))
        (let ((open (present-pass p gfx)))
          (setf (pr-want-read p) 0)
          (when (= open 0) (return-from present-vita-draw (vita-skip p 4))))
        ;; the pipeline's state: the derived state, with the host's formats, modules, one sample
        (vita-copy-state pg gfx)
        ;; the vertex input over the copy (the derived state has none)
        (when (= (vita-vertex-input p g pg last (aref *vita-mod-in* (- vs 1))) 1)
          (return-from present-vita-draw (vita-skip p 3)))
        (setf (gfx-ref pg color-target 0 format) (present-surface-vk-format (gfx-ref gfx color-target 0 format)))
        (when (= (aref (pr-pass-color p) 0) 0) (setf (gfx-ref pg color-target 0 format) 0))
        (setf (gfx-ref pg program (gfx-code shade-stage vertex) identity) (aref *vita-mod-handle* (- vs 1))
              (gfx-ref pg program (gfx-code shade-stage fragment) identity) (aref *vita-mod-handle* (- fs 1))
              (gfx-ref pg viewport count) 1 (gfx-ref pg scissor count) 1 (gfx-ref pg multisample samples) 1
              (gfx-ref pg primitive restart) 0
              (gfx-ref pg depth-target format) (present-surface-vk-format (gfx-ref gfx depth-target format))
              (gfx-ref pg depth-target stencil-format) (present-surface-vk-format (gfx-ref gfx depth-target stencil-format)))
        (when (> (gfx-ref gfx multisample samples) 1) (setq *vita-msaa* (+ *vita-msaa* 1)))
        (unless (and (= (gfx-ref gfx raster polygon-mode-front) (gfx-code polygon-mode fill))
                     (= (gfx-ref gfx raster polygon-mode-back) (gfx-code polygon-mode fill)))
          (setq *vita-filled* (+ *vita-filled* 1)))
        (setf (gfx-ref pg raster polygon-mode-front) (gfx-code polygon-mode fill)
              (gfx-ref pg raster polygon-mode-back) (gfx-code polygon-mode fill))
        (when (= (pr-pass-depth p) 0)
          (setf (gfx-ref pg depth-target format) 0 (gfx-ref pg depth test) 0 (gfx-ref pg depth write) 0
                (gfx-ref pg depth-target stencil-format) 0))
        (when (= (gfx-ref pg depth-target stencil-format) 0) (setf (gfx-ref pg stencil test) 0))
        (setf (gfx-ref pg raster depth-negative-one) (if (= *vita-depth-form* 1) 1 0))
        (let ((pipeline (present-pipeline p pg)))
          (when (= pipeline 0) (return-from present-vita-draw (vita-skip p 5)))
          (unless (= pipeline (pr-pipeline p))
            (vk-emit-bind-pipeline a (pr-cb p) pipeline)
            (setf (pr-pipeline p) pipeline)))
        ;; a fragment program that reads its pixel's colour: colour target 0 as its input attachment (set 0
        ;; binding 20, with the textures), the earlier writes made visible to its reads
        (let ((reads (aref *vita-mod-color* (- fs 1))))
          (when (= (vita-bind-textures p textures
                                       (if (= reads 1) (host-vkp-image-view (aref (pr-pass-color p) 0)) 0))
                   0)
            (return-from present-vita-draw (vita-skip p 8)))
          (when (= reads 1) (host-vkp-read-barrier (pr-cb p))))
        (let ((cb (pr-cb p)))
          (vk-emit-viewport a cb 0 (gfx-ref gfx viewport 0 x) (gfx-ref gfx viewport 0 y) (gfx-ref gfx viewport 0 width)
                            (gfx-ref gfx viewport 0 height)
                            (vita-min-depth g gfx) (vita-max-depth g gfx))
          (let ((x (min (gfx-ref gfx scissor 0 x) (pr-pass-width p))) (y (min (gfx-ref gfx scissor 0 y) (pr-pass-height p))))
            (vk-emit-scissor a cb 0 x y (min (gfx-ref gfx scissor 0 width) (- (pr-pass-width p) x))
                             (min (gfx-ref gfx scissor 0 height) (- (pr-pass-height p) y))))
          (vk-emit-depth a cb (gfx-ref pg depth test) (gfx-ref pg depth write) (gfx-ref gfx depth compare))
          (vk-emit-raster a cb (gfx-ref gfx raster cull-mode) (gfx-ref gfx raster front-face))
          (vk-emit-stencil-reference a cb 1 (gfx-ref gfx stencil-face 0 reference))
          (vk-emit-stencil-reference a cb 2 (gfx-ref gfx stencil-face 1 reference))
          (vk-emit-blend-constants a cb 0.0 0.0 0.0 0.0)
          (dotimes (i 16) (vk-emit-vertex-buffer a cb i (present-upload-buffer-of p (aref *vita-offsets* i))
                                                (present-upload-local p (aref *vita-offsets* i))))
          (vk-emit-index-buffer a cb (present-upload-buffer-of p at) (present-upload-local p at)
                                (if (= (sgx-index-format g) 0) (gfx-code index-type uint16) (gfx-code index-type uint32)))
          (vk-emit-draw-indexed a cb (sgx-count g) (max 1 (sgx-instances g)) 0 0 0))
        (vka-reset a)
        (setq *vita-draws* (+ *vita-draws* 1))
        (setf (pr-draws p) (+ (pr-draws p) 1)))))
  nil)

(defun vita-copy-state (pg gfx)
  "the derived state GFX into the pipeline's state PG"
  (declare (type gfx pg gfx))
  (present-copy-gfx pg gfx)
  nil)

(defun present-vita-target-image (address)
  "the presenter's image of the colour surface at ADDRESS (one the GPU drew), 0 for none"
  (declare (type u64 address))
  (let* ((p *present*) (slot (if (= (pr-open p) 0) 0 (vita-target-at p address))))
    (declare (type u32 slot))
    (if (= slot 0) 0 (aref (pr-target-image p) (- slot 1)))))

(defun vita-say-status ()
  "at the run's end: the draws, the skips by reason, the programs, the textures"
  (lib:say 0 "gxmvk: draws " (udec *vita-draws*) ", skipped " (udec *vita-skips*) " (programs "
           (udec (aref *vita-why-count* 1)) ", data " (udec (aref *vita-why-count* 2)) ", vertices "
           (udec (aref *vita-why-count* 3)) ", pass " (udec (aref *vita-why-count* 4)) ", pipeline "
           (udec (aref *vita-why-count* 5)) ", viewport " (udec (aref *vita-why-count* 6)) ", indices "
           (udec (aref *vita-why-count* 7)) ", descriptors " (udec (aref *vita-why-count* 8)) "), modules " (udec *vita-made* ) " made " (udec *vita-failed*)
           " failed, filled " (udec *vita-filled*) ", one-sample " (udec *vita-msaa*) ", surfaces loaded "
           (udec *vita-loads*) ", written back " (udec *vita-write-backs*) " (not: " (udec *vita-write-backs-refused*)
           ")")
  (vita-textures-say)
  nil)
