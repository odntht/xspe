;;;; program.lisp - the RSX's vertex and fragment programs as shader modules: translated, cached, their constants uploaded.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Before each draw, PRESENT-PROGRAMS makes sure the current vertex
;;;; program (the RSX's transform program from its start slot) and fragment
;;;; program (guest memory at the shader address) are shader modules:
;;;;
;;;;   key     what of the RSX state changes the code (an RSX-SHADE-KEY of
;;;;           src/isel/guest-rsx.lisp: output mask, clip planes, shader
;;;;           control, texture kinds, two-sided colour, flat shading, colour
;;;;           targets, alpha test, window origin)
;;;;   cache   512 modules per stage by the hash of the program's code
;;;;           (fragment constants left out) and of the key; a miss
;;;;           translates the program (RSX-VP-TRANSLATE, RSX-FP-TRANSLATE)
;;;;   data    the vertex constants (468 vec4s from the RSX) and parameters
;;;;           (point size, transform branch bits), the fragment parameters
;;;;           (alpha reference, window height) and the program's constants
;;;;           read from guest memory, written to the upload buffer and bound
;;;;           as set 1's dynamic offsets (host-vkp-bind-programs)
;;;;
;;;; Textures: the key holds each unit's kind and format work from the
;;;; texture layer (texture.lisp: PRESENT-TEXTURE-KIND, -CONTROL);
;;;; PRESENT-PROGRAM-TEXTURE-MASK says which bindings the bound programs
;;;; sample, so that only those are prepared and pushed.

(in-package :rsxvk)

(defmacro present-modules () 512)
(defmacro present-ubo-align () (or (vk-limit isa.vk::min-uniform-buffer-offset-alignment) 256))
(defmacro present-fp-constants () 252)

(defstruct (present-shaders (:conc-name psh-))
  (rs (isel:make-rsx-shade) :type isel:rsx-shade)
  (vs-key (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (512)))
  (vs-handle (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (512)))
  (vs-inputs (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (vs-samplers (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (vs-count 0 :type u32) (vs-next 0 :type u32)
  (fs-key (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (512)))
  (fs-handle (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (512)))
  (fs-samplers (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (fs-consts (make-array 512 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (512)))
  (fs-slots (make-array 129024 :element-type '(unsigned-byte 16) :initial-element 0) ; 512 x 252
   :type (simple-array (unsigned-byte 16) (129024)))
  (fs-count 0 :type u32) (fs-next 0 :type u32)
  ;; the pair bound by the last PRESENT-PROGRAMS
  (vs 0 :type u64) (fs 0 :type u64) (vs-entry 0 :type u32) (fs-entry 0 :type u32)
  (mask 0 :type u32)
  ;; per-frame constant-bank upload and descriptor-bind caches (invalidated when PR-UPLOADS changes)
  (vp-up 0 :type u32) (vp-off 0 :type u32) (vp-const-gen 0 :type u32)
  (vp-ptsize 0 :type u32) (vp-branch 0 :type u32) (vp-pw 0 :type u32) (vp-ph 0 :type u32)
  (vp-vx 0 :type u32) (vp-vy 0 :type u32) (vp-vw 0 :type u32) (vp-vh 0 :type u32)
  (fp-up 0 :type u32) (fp-off 0 :type u32) (fp-entry 0 :type u32) (fp-addr 0 :type u32)
  (fp-aref 0 :type u32) (fp-win 0 :type u32) (fp-run 0 :type u32) (fp-writes 0 :type u32) (fp-has-const 0 :type u32)
  (bound-up 0 :type u32) (bound-vp 0 :type u32) (bound-fp 0 :type u32)
  ;; counters: modules made, translations that failed, instructions not translated
  (made 0 :type u32) (failed 0 :type u32) (untranslated 0 :type u32))

(declaim (type present-shaders *present-shaders*))
(defvar *present-shaders* (make-present-shaders))

(defun present-program-texture-mask (p)
  "the texture bindings the bound programs sample: bit u fragment unit u, bit 16 + u vertex unit u"
  (declare (type present p) (ignorable p))
  (psh-mask *present-shaders*))

(defun present-shaders-reset (ps device)
  "forget every module (destroying them when DEVICE is not 0)"
  (declare (type present-shaders ps) (type u64 device))
  (unless (= device 0)
    (dotimes (i (psh-vs-count ps)) (host-vk-destroy-shader-module device (aref (psh-vs-handle ps) i) 0))
    (dotimes (i (psh-fs-count ps)) (host-vk-destroy-shader-module device (aref (psh-fs-handle ps) i) 0)))
  (setf (psh-vs-count ps) 0 (psh-vs-next ps) 0 (psh-fs-count ps) 0 (psh-fs-next ps) 0 (psh-vs ps) 0 (psh-fs ps) 0
        (psh-mask ps) 0 (psh-vp-up ps) 0 (psh-fp-up ps) 0 (psh-bound-up ps) 0
        (psh-made ps) 0 (psh-failed ps) 0 (psh-untranslated ps) 0)
  nil)

(defun present-key (key rsx)
  "the parts of the RSX state that change the translated code"
  (declare (type isel:rsx-shade-key key) (type rsx rsx))
  (let ((g (rsx-gfx rsx)))
    (setf (isel:rsk-output-mask key) (mreg NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK)
          (isel:rsk-clip-control key) (mreg NV4097_SET_USER_CLIP_PLANE_CONTROL)
          (isel:rsk-shader-control key) (mreg NV4097_SET_SHADER_CONTROL)
          (isel:rsk-two-side key) (if (= (mreg NV4097_SET_TWO_SIDE_LIGHT_EN) 0) 0 1)
          (isel:rsk-flat key) (if (= (gfx-ref g raster shade-model) (gfx-code shade-model flat)) 1 0)
          (isel:rsk-targets key) (max 1 (min 4 (gfx-ref g color-target count)))
          (isel:rsk-alpha-test key) (gfx-ref g alpha-test enable)
          (isel:rsk-alpha-func key) (gfx-ref g alpha-test compare)
          (isel:rsk-window-origin key) (ldb (byte 4 12) (mreg NV4097_SET_SHADER_WINDOW))
          (isel:rsk-srgb-output key) (rsx-srgb-output-p rsx)
          (isel:rsk-debug key) (ldb (byte 8 0) (host-vkp-shade-debug)))
    (when (> (isel:rsk-window-origin key) 1) (setf (isel:rsk-window-origin key) 1))
    (dotimes (i 10) (setf (aref (isel:rsk-texcoord-control key) i) (mreg NV4097_SET_TEX_COORD_CONTROL i)))
    ;; textures: each unit's kind and the shader's share of its format (texture.lisp)
    (dotimes (i 16)
      (setf (aref (isel:rsk-tex-kind key) i) (present-texture-kind rsx i)
            (aref (isel:rsk-tex-control key) i) (present-texture-control rsx i)
            (aref (isel:rsk-tex-remap key) i) (present-texture-remap rsx i)))
    (dotimes (i 4) (setf (aref (isel:rsk-vtex-kind key) i) (present-texture-kind rsx (+ 16 i))))
    nil))

(defun present-module (device rs)
  "the module of the translation in RS's words -> its handle, 0 on failure"
  (declare (type u64 device) (type isel:rsx-shade rs))
  (let* ((a *present-arena*) (n (isel:rss-count rs)) (words (isel:rss-words rs)))
    (if (= n 0)
        0
        (let ((code (vk-alloc a "uint32_t" n)))
          (if (= (vka-overflow a) 1)
              (progn (vka-reset a) 0)
              (progn
                (dotimes (i n) (vk-set a "uint32_t" (vk-elt "uint32_t" code i) (aref words i)))
                (let ((h (vk-emit-shader-module a device code (* 4 n))))
                  (vka-reset a)
                  h)))))))

(defun present-slot (count next)
  "the cache slot a new module takes: the next free one, else round robin"
  (declare (type u32 count next))
  (if (< count (present-modules)) count next))

(defun present-vertex-module (p ps rsx)
  "the bound vertex program's module, translated when new -> 1, or 0 on failure"
  (declare (type present p) (type present-shaders ps) (type rsx rsx))
  (let* ((rs (psh-rs ps)) (start (mreg NV4097_SET_TRANSFORM_PROGRAM_START))
         (h (isel::rsx-mix (isel:rsx-vp-hash (rsx-program rsx) start) (isel:rsx-shade-key-hash (isel:rss-key rs) 0 (isel:rsx-vp-units (rsx-program rsx) start)))))
    (dotimes (i (psh-vs-count ps))
      (when (= (aref (psh-vs-key ps) i) h)
        (setf (psh-vs ps) (aref (psh-vs-handle ps) i) (psh-vs-entry ps) i)
        (return-from present-vertex-module 1)))
    (isel:rsx-vp-translate rs (rsx-program rsx) start)
    (setf (psh-untranslated ps) (+ (psh-untranslated ps) (isel:rss-failures rs)))
    (let ((handle (present-module (pr-device p) rs)))
      (when (= handle 0)
        (setf (psh-failed ps) (+ (psh-failed ps) 1))
        (return-from present-vertex-module 0))
      (let ((slot (present-slot (psh-vs-count ps) (psh-vs-next ps))))
        (if (< (psh-vs-count ps) (present-modules))
            (setf (psh-vs-count ps) (+ (psh-vs-count ps) 1))
            (progn (host-vk-destroy-shader-module (pr-device p) (aref (psh-vs-handle ps) slot) 0)
                   (setf (psh-vs-next ps) (mod (+ slot 1) (present-modules)))))
        (setf (aref (psh-vs-key ps) slot) h (aref (psh-vs-handle ps) slot) handle
              (aref (psh-vs-inputs ps) slot) (isel:rss-in-used rs)
              (aref (psh-vs-samplers ps) slot) (isel:rss-sampler-mask rs)
              (psh-vs ps) handle (psh-vs-entry ps) slot (psh-made ps) (+ (psh-made ps) 1))
        1))))

(defun present-fragment-module (p ps rsx)
  "the bound fragment program's module, translated when new -> 1, or 0 on failure (or no program)"
  (declare (type present p) (type present-shaders ps) (type rsx rsx))
  (let* ((rs (psh-rs ps)) (address (wrap 32 (gfx-ref (rsx-gfx rsx) program (gfx-code shade-stage fragment) identity))))
    (when (= address 0)
      (return-from present-fragment-module 0))
    (let ((h (isel::rsx-mix (isel:rsx-fp-hash address) (isel:rsx-shade-key-hash (isel:rss-key rs) 1 (isel:rsx-fp-units address)))))
      (dotimes (i (psh-fs-count ps))
        (when (= (aref (psh-fs-key ps) i) h)
          (setf (psh-fs ps) (aref (psh-fs-handle ps) i) (psh-fs-entry ps) i)
          (return-from present-fragment-module 1)))
      (isel:rsx-fp-translate rs address)
      (setf (psh-untranslated ps) (+ (psh-untranslated ps) (isel:rss-failures rs)))
      (let ((handle (present-module (pr-device p) rs)))
        (when (= handle 0)
          (setf (psh-failed ps) (+ (psh-failed ps) 1))
          (return-from present-fragment-module 0))
        (let ((slot (present-slot (psh-fs-count ps) (psh-fs-next ps))) (n (min (isel:rss-const-count rs) (present-fp-constants))))
          (if (< (psh-fs-count ps) (present-modules))
              (setf (psh-fs-count ps) (+ (psh-fs-count ps) 1))
              (progn (host-vk-destroy-shader-module (pr-device p) (aref (psh-fs-handle ps) slot) 0)
                     (setf (psh-fs-next ps) (mod (+ slot 1) (present-modules)))))
          (setf (aref (psh-fs-key ps) slot) h (aref (psh-fs-handle ps) slot) handle
                (aref (psh-fs-samplers ps) slot) (isel:rss-sampler-mask rs)
                (aref (psh-fs-consts ps) slot) n
                (psh-fs ps) handle (psh-fs-entry ps) slot (psh-made ps) (+ (psh-made ps) 1))
          (dotimes (i n)
            (setf (aref (psh-fs-slots ps) (+ (* slot (present-fp-constants)) i)) (aref (isel:rss-const-slot rs) i)))
          1)))))

(defun present-ubo (p bytes)
  "BYTES of the upload buffer at a uniform buffer offset -> the offset, or #xFFFFFFFF when there is no room"
  (declare (type present p) (type u32 bytes))
  (let ((at (logand (+ (pr-upload p) (- (present-ubo-align) 1)) (lognot (- (present-ubo-align) 1)))))
    (if (> (+ at bytes) (pr-upload-size p))
        #xFFFFFFFF
        (progn (setf (pr-upload p) (+ at bytes)) at))))

(defun present-viewport-params (p g at)
  "c[513] and c[514] at AT: the RSX viewport's A and B for a Vulkan viewport over
   the whole pass (isel:grvgfx-vp-window): A = (w/W, h/H, 1, 1), B = ((2x + w - W)/W,
   (2y + h - H)/H, 0, 0) for the viewport x y w h and the pass W x H"
  (declare (type present p) (type gfx g) (type u32 at) (ignorable p))
  (let ((pw (float (max 1 (gfx-ref g pass width)) 1.0)) (ph (float (max 1 (gfx-ref g pass height)) 1.0))
        (x (gfx-ref g viewport 0 x)) (w (gfx-ref g viewport 0 width))
        (y (gfx-ref g viewport 0 y)) (h (gfx-ref g viewport 0 height)))
    (host-vkp-put32 at (f32-bits (/ w pw)))
    (host-vkp-put32 (+ at 4) (f32-bits (/ h ph)))
    (host-vkp-put32 (+ at 8) (f32-bits 1.0))
    (host-vkp-put32 (+ at 12) (f32-bits 1.0))
    (host-vkp-put32 (+ at 16) (f32-bits (/ (- (+ (* 2.0 x) w) pw) pw)))
    (host-vkp-put32 (+ at 20) (f32-bits (/ (- (+ (* 2.0 y) h) ph) ph)))
    (host-vkp-put32 (+ at 24) 0)
    (host-vkp-put32 (+ at 28) 0)))

(defun present-program-data (p ps rsx)
  "the constant banks of the bound pair into the upload buffer, bound -> 1, or 0 when there is no room.
   Reuses the current frame's uploaded VP/FP bank when constants and parameters did not change, and elides
   redundant set-1 descriptor binds when both offsets are unchanged."
  (declare (type present p) (type present-shaders ps) (type rsx rsx))
  (let* ((g (rsx-gfx rsx))
         (up (pr-uploads p))
         (cur-buf (pr-upload-buffer p))
         (cgen (rsx-const-gen rsx))
         (ptsize (f32-bits (gfx-ref g raster point-size)))
         (branch (mreg NV4097_SET_TRANSFORM_BRANCH_BITS))
         (pw (gfx-ref g pass width))
         (ph (gfx-ref g pass height))
         (vx (f32-bits (gfx-ref g viewport 0 x)))
         (vy (f32-bits (gfx-ref g viewport 0 y)))
         (vw (f32-bits (gfx-ref g viewport 0 width)))
         (vh (f32-bits (gfx-ref g viewport 0 height)))
         (vp-hit (and (/= up 0) (= (psh-vp-up ps) up)
                      (= (present-upload-buffer-of p (psh-vp-off ps)) cur-buf)
                      (= (psh-vp-const-gen ps) cgen) (= (psh-vp-ptsize ps) ptsize)
                      (= (psh-vp-branch ps) branch) (= (psh-vp-pw ps) pw) (= (psh-vp-ph ps) ph)
                      (= (psh-vp-vx ps) vx) (= (psh-vp-vy ps) vy) (= (psh-vp-vw ps) vw) (= (psh-vp-vh ps) vh)))
         (e (psh-fs-entry ps))
         (nconst (aref (psh-fs-consts ps) e))
         (address (wrap 32 (gfx-ref g program (gfx-code shade-stage fragment) identity)))
         (aref-bits (f32-bits (gfx-ref g alpha-test reference)))
         (win (ldb (byte 12 0) (mreg NV4097_SET_SHADER_WINDOW)))
         (run (rsx-runs rsx))
         (writes (wrap 32 (+ (rsx-transfers rsx) (rsx-blits rsx))))
         (fp-hit (and (/= up 0) (= (psh-fp-up ps) up)
                      (= (present-upload-buffer-of p (psh-fp-off ps)) cur-buf)
                      (= (psh-fp-aref ps) aref-bits) (= (psh-fp-win ps) win)
                      (if (= nconst 0)
                          (= (psh-fp-has-const ps) 0)
                          (and (= (psh-fp-has-const ps) 1) (= (psh-fp-entry ps) e)
                               (= (psh-fp-addr ps) address) (= (psh-fp-run ps) run)
                               (= (psh-fp-writes ps) writes)))))
         (vp (if vp-hit (psh-vp-off ps) (present-ubo p (* 16 (+ isel:+rsx-vp-params+ 4)))))
         (fp (if fp-hit (psh-fp-off ps) (present-ubo p (* 16 (+ isel:+rsx-fp-params+ (present-fp-constants)))))))
    (declare (type u32 up cgen ptsize branch pw ph vx vy vw vh e nconst address aref-bits win run writes vp fp))
    (when (or (= vp #xFFFFFFFF) (= fp #xFFFFFFFF))
      (return-from present-program-data 0))
    (unless vp-hit
      ;; vertex: c[0..467] from the RSX, zeros to 511, parameters at 512
      (host-vkp-put-constants vp (rsx-constants rsx) (* 16 isel:+rsx-vp-params+))
      (let ((at (+ vp (* 16 isel:+rsx-vp-params+))))
        (host-vkp-put32 at ptsize)
        (host-vkp-put32 (+ at 4) branch)
        (host-vkp-put32 (+ at 8) 0)
        (host-vkp-put32 (+ at 12) 0)
        (present-viewport-params p g (+ at 16)))
      (setf (psh-vp-up ps) up (psh-vp-off ps) vp (psh-vp-const-gen ps) cgen
            (psh-vp-ptsize ps) ptsize (psh-vp-branch ps) branch (psh-vp-pw ps) pw (psh-vp-ph ps) ph
            (psh-vp-vx ps) vx (psh-vp-vy ps) vy (psh-vp-vw ps) vw (psh-vp-vh ps) vh))
    (unless fp-hit
      ;; fragment: parameters, then the program's constants from guest memory
      (host-vkp-put32 fp aref-bits)
      (host-vkp-put32 (+ fp 4) (f32-bits (float win 1.0)))
      (loop for i from 2 below (* 4 isel:+rsx-fp-params+) do (host-vkp-put32 (+ fp (* 4 i)) 0))
      (dotimes (i nconst)
        (let ((slot (aref (psh-fs-slots ps) (+ (* e (present-fp-constants)) i)))
              (at (+ fp (* 16 (+ isel:+rsx-fp-params+ i)))))
          (dotimes (k 4)
            (host-vkp-put32 (+ at (* 4 k)) (fp-fetch-word (wrap 32 (+ address (* 16 slot) (* 4 k))))))))
      (setf (psh-fp-up ps) up (psh-fp-off ps) fp (psh-fp-entry ps) e (psh-fp-addr ps) address
            (psh-fp-aref ps) aref-bits (psh-fp-win ps) win (psh-fp-run ps) run (psh-fp-writes ps) writes
            (psh-fp-has-const ps) (if (= nconst 0) 0 1)))
    (unless (and (/= up 0) (= (psh-bound-up ps) up) (= (psh-bound-vp ps) vp) (= (psh-bound-fp ps) fp))
      (host-vkp-bind-programs vp fp)
      (setf (psh-bound-up ps) up (psh-bound-vp ps) vp (psh-bound-fp ps) fp))
    1))

(defun present-programs (p rsx)
  "the modules of the bound programs and their constants, ready for a draw -> 1, or 0 when they cannot be"
  (declare (type present p) (type rsx rsx))
  (let ((ps *present-shaders*))
    (present-key (isel:rss-key (psh-rs ps)) rsx)
    (if (and (= (present-vertex-module p ps rsx) 1) (= (present-fragment-module p ps rsx) 1)
             (= (present-program-data p ps rsx) 1))
        (progn (setf (psh-mask ps) (logior (aref (psh-vs-samplers ps) (psh-vs-entry ps))
                                           (aref (psh-fs-samplers ps) (psh-fs-entry ps))))
               1)
        0)))

