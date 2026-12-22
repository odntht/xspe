;;;; present.lisp - the PS3's RSX events and presenter bridge over the backend-neutral :present replay API.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The RSX (src/isa/rsx/state.lisp) calls (rsx-event rsx kind) after each
;;;; clear, draw, flip, and sync; this thin backend-neutral bridge routes RSX state,
;;;; core:grv shaders (rsxgrv.lisp), and textures through src/present/'s replay API
;;;; (present-replay-*), and provides draw tracing (--trace) and program dumping
;;;; (--dump-programs).

(defpackage :sys.ps3.present
  (:use :cl :core :isa.rsx :present)
  (:export #:ps3-present-status #:ps3-present-summary #:ps3-present-forget-uploads #:ps3-trace-until))

(in-package :sys.ps3.present)

;;; ---- RSX shader key, constant banks & program compilation (over present-replay stage-cache) ----

(defmacro rsx-fp-constants () 252)

(defstruct (rsx-shaders (:conc-name rsh-))
  (key (isel:make-rsx-shade-key) :type isel:rsx-shade-key)
  (const-slot (make-array 256 :element-type 'u32 :initial-element 0) :type (simple-array u32 (256)))
  (fs-slots (make-array 129024 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (129024)))
  (vs 0 :type u64) (fs 0 :type u64) (vs-entry 0 :type u32) (fs-entry 0 :type u32) (mask 0 :type u32)
  (vp-const-gen 0 :type u32) (vp-ptsize 0 :type u32) (vp-branch 0 :type u32)
  (vp-pw 0 :type u32) (vp-ph 0 :type u32) (vp-vx 0 :type u32) (vp-vy 0 :type u32) (vp-vw 0 :type u32) (vp-vh 0 :type u32)
  (fp-entry 0 :type u32) (fp-addr 0 :type u32) (fp-aref 0 :type u32) (fp-win 0 :type u32)
  (fp-run 0 :type u32) (fp-writes 0 :type u32) (fp-has-const 0 :type u32)
  (noted 0 :type u64)                   ; the targets, run and transfers of the last RSX-NOTE-TARGETS
  (picture 0 :type u64))                ; the hash of the display buffer being shown, all of it

(declaim (type rsx-shaders *rsx-shaders*) (type u8 *present-write-back*) (type gfx *present-display-gfx*))
(defvar *rsx-shaders* (make-rsx-shaders))
(defvar *present-write-back* 1 "1: display buffers are written back to guest memory at each flip")
(defvar *present-display-gfx* (make-gfx) "scratch: a display buffer as texture unit 0")

(defun rsx-texture-kind (rsx u)
  (declare (type rsx rsx) (type u8 u))
  (let ((g (rsx-gfx rsx)))
    (if (= (gfx-ref g texture u enable) 0) (gfx-code texture-kind none) (gfx-ref g texture u kind))))

(defun rsx-texture-control (rsx u)
  (declare (type rsx rsx) (type u8 u))
  (let* ((g (rsx-gfx rsx)) (code (gfx-ref g texture u format)) (srgb (gfx-ref g texture u srgb))
         (by-view (present-replay-srgb-by-view code srgb))
         (dc (let ((bits (rsx-rtt-depth-color-bits code)))
               (if (and (= (gfx-ref g texture u enable) 1) (/= bits 0)
                        (present-replay-depth-target-at-p *present* (gfx-ref g texture u address)
                                                          (gfx-ref g texture u width) (gfx-ref g texture u height)))
                   bits 0))))
    (declare (type u32 code) (type u16 dc))
    (logior (gfx-ref g texture u control) (ash (logand srgb (lognot by-view)) 8) dc)))

(defun rsx-texture-remap (rsx u)
  (declare (type rsx rsx) (type u8 u))
  (let ((g (rsx-gfx rsx)))
    (logior (ldb (byte 3 0) (gfx-ref g texture u swizzle-r))
            (ash (ldb (byte 3 0) (gfx-ref g texture u swizzle-g)) 3)
            (ash (ldb (byte 3 0) (gfx-ref g texture u swizzle-b)) 6)
            (ash (ldb (byte 3 0) (gfx-ref g texture u swizzle-a)) 9))))

(defun rsx-present-key (key rsx)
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
          (isel:rsk-window-origin key) (min 1 (ldb (byte 4 12) (mreg NV4097_SET_SHADER_WINDOW)))
          (isel:rsk-srgb-output key) (rsx-srgb-output-p rsx)
          (isel:rsk-debug key) (present-replay-shade-debug))
    (dotimes (i 10) (setf (aref (isel:rsk-texcoord-control key) i) (mreg NV4097_SET_TEX_COORD_CONTROL i)))
    (dotimes (i 16)
      (setf (aref (isel:rsk-tex-kind key) i) (rsx-texture-kind rsx i)
            (aref (isel:rsk-tex-control key) i) (rsx-texture-control rsx i)
            (aref (isel:rsk-tex-remap key) i) (rsx-texture-remap rsx i)))
    (dotimes (i 4) (setf (aref (isel:rsk-vtex-kind key) i) (rsx-texture-kind rsx (+ 16 i)))))
  nil)

(defun rsx-fp-fill-const-slots (address ps slot n)
  "Populate PS's inline fragment constant slot table for cache SLOT (up to N entries) from guest ADDRESS."
  (declare (type u32 address slot n) (type rsx-shaders ps))
  (let ((s 0) (k 0) (len (isa.rsx:fp-length address 4096)))
    (declare (type u32 s k len))
    (loop
      (when (or (>= s len) (>= k n)) (return))
      (let ((c (isa.rsx:fp-has-constant (isa.rsx:fp-fetch address s))))
        (declare (type u32 c))
        (when (and (= c 1) (< (+ s 1) 1024))
          (setf (aref (rsh-fs-slots ps) (+ (* slot (rsx-fp-constants)) k)) (+ s 1))
          (setq k (+ k 1)))
        (setq s (+ s 1 c)))))
  nil)

(defun rsx-vertex-module (p ps rsx)
  (declare (type present p) (type rsx-shaders ps) (type rsx rsx))
  (let* ((key (rsh-key ps)) (sc (present-replay-stage-cache 0)) (start (mreg NV4097_SET_TRANSFORM_PROGRAM_START))
         (code-hash (isel:rsxgrv-vp-hash (rsx-program rsx) start 65536))
         (state-hash (isel:rsx-shade-key-hash key 0 (isel:rsx-vp-units (rsx-program rsx) start)))
         (h (isel:rsx-mix code-hash state-hash))
         (hit (stage-cache-find sc h)))
    (declare (type u64 code-hash state-hash h) (type u32 hit))
    (unless (= hit 0)
      (setf (rsh-vs ps) (aref (sc-handle sc) (- hit 1)) (rsh-vs-entry ps) (- hit 1))
      (return-from rsx-vertex-module 1))
    (let ((dhit (present-replay-stage-cache-load p sc 0 h state-hash code-hash 8704 1)))
      (declare (type u32 dhit))
      (unless (= dhit 0)
        (setf (rsh-vs ps) (aref (sc-handle sc) (- dhit 1)) (rsh-vs-entry ps) (- dhit 1))
        (return-from rsx-vertex-module 1)))
    (let ((ok (isel:rsxgrv-vp-stage-graph (rsx-program rsx) start 65536 key isel:*gs-iface* 0)))
      (declare (type u32 ok))
      (present-replay-add-untranslated isel:*rsxgrv-untranslated*)
      (when (= ok 0) (present-replay-inc-failed) (return-from rsx-vertex-module 0))
      (let ((slot1 (present-replay-compile-stage-cache p sc 0 h 0 1 state-hash code-hash 8704)))
        (when (= slot1 0) (return-from rsx-vertex-module 0))
        (setf (rsh-vs ps) (aref (sc-handle sc) (- slot1 1)) (rsh-vs-entry ps) (- slot1 1))
        1))))

(defun rsx-fragment-module (p ps rsx)
  (declare (type present p) (type rsx-shaders ps) (type rsx rsx))
  (let* ((key (rsh-key ps)) (sc (present-replay-stage-cache 1))
         (address (wrap 32 (gfx-ref (rsx-gfx rsx) program (gfx-code shade-stage fragment) identity))))
    (when (= address 0) (return-from rsx-fragment-module 0))
    (let* ((code-hash (isel:rsxgrv-fp-hash address (isel:rsk-shader-control key)))
           (state-hash (isel:rsx-shade-key-hash key 1 (isel:rsx-fp-units address)))
           (h (isel:rsx-mix code-hash state-hash))
           (hit (stage-cache-find sc h)))
      (declare (type u64 code-hash state-hash h) (type u32 hit))
      (unless (= hit 0)
        (setf (rsh-fs ps) (aref (sc-handle sc) (- hit 1)) (rsh-fs-entry ps) (- hit 1))
        (return-from rsx-fragment-module 1))
      (let* ((fp-bytes (* 16 (isa.rsx:fp-length address 4096)))
             (dhit (present-replay-stage-cache-load p sc 1 h state-hash code-hash fp-bytes 1)))
        (declare (type u32 fp-bytes dhit))
        (unless (= dhit 0)
          (let* ((slot (- dhit 1))
                 (n (aref (sc-aux sc) slot)))
            (declare (type u32 slot n))
            (setf (rsh-fs ps) (aref (sc-handle sc) slot) (rsh-fs-entry ps) slot)
            (when (> n 0)
              (rsx-fp-fill-const-slots address ps slot n))
            (return-from rsx-fragment-module 1)))
        (let ((nc (isel:rsxgrv-fp-stage-graph address key isel:*gs-iface* (rsh-const-slot ps))))
          (declare (type u32 nc))
          (present-replay-add-untranslated isel:*rsxgrv-untranslated*)
          (when (= nc #xFFFFFFFF) (present-replay-inc-failed) (return-from rsx-fragment-module 0))
          (let* ((n (min nc (rsx-fp-constants)))
                 (slot1 (present-replay-compile-stage-cache p sc 1 h n 1 state-hash code-hash fp-bytes)))
            (when (= slot1 0) (return-from rsx-fragment-module 0))
            (let ((slot (- slot1 1)))
              (setf (rsh-fs ps) (aref (sc-handle sc) slot) (rsh-fs-entry ps) slot)
              (dotimes (i n)
                (setf (aref (rsh-fs-slots ps) (+ (* slot (rsx-fp-constants)) i)) (aref (rsh-const-slot ps) i)))
              1)))))))

(defun rsx-program-data (p ps rsx)
  (declare (type present p) (type rsx-shaders ps) (type rsx rsx))
  (let* ((g (rsx-gfx rsx)) (up (pr-uploads p)) (cur-buf (pr-upload-buffer p)) (cgen (rsx-const-gen rsx))
         (ptsize (f32-bits (gfx-ref g raster point-size))) (branch (mreg NV4097_SET_TRANSFORM_BRANCH_BITS))
         (pw (gfx-ref g pass width)) (ph (gfx-ref g pass height))
         (vpx (f32-bits (gfx-ref g viewport 0 x))) (vpy (f32-bits (gfx-ref g viewport 0 y)))
         (vpw (f32-bits (gfx-ref g viewport 0 width))) (vph (f32-bits (gfx-ref g viewport 0 height)))
         (vp-hit (and (/= up 0) (= (present-replay-vp-up) up) (= (present-upload-buffer-of p (present-replay-vp-off)) cur-buf)
                      (= (rsh-vp-const-gen ps) cgen) (= (rsh-vp-ptsize ps) ptsize) (= (rsh-vp-branch ps) branch)
                      (= (rsh-vp-pw ps) pw) (= (rsh-vp-ph ps) ph) (= (rsh-vp-vx ps) vpx) (= (rsh-vp-vy ps) vpy)
                      (= (rsh-vp-vw ps) vpw) (= (rsh-vp-vh ps) vph)))
         (e (rsh-fs-entry ps)) (nconst (present-replay-stage-aux 1 e))
         (address (wrap 32 (gfx-ref g program (gfx-code shade-stage fragment) identity)))
         (aref-bits (f32-bits (gfx-ref g alpha-test reference))) (win (ldb (byte 12 0) (mreg NV4097_SET_SHADER_WINDOW)))
         (run (rsx-runs rsx)) (writes (wrap 32 (+ (rsx-transfers rsx) (rsx-blits rsx))))
         (fp-hit (and (/= up 0) (= (present-replay-fp-up) up) (= (present-upload-buffer-of p (present-replay-fp-off)) cur-buf)
                      (= (rsh-fp-aref ps) aref-bits) (= (rsh-fp-win ps) win)
                      (if (= nconst 0) (= (rsh-fp-has-const ps) 0)
                          (and (= (rsh-fp-has-const ps) 1) (= (rsh-fp-entry ps) e) (= (rsh-fp-addr ps) address)
                               (= (rsh-fp-run ps) run) (= (rsh-fp-writes ps) writes)))))
         (vp (if vp-hit (present-replay-vp-off) (present-ubo-alloc p (* 16 (+ isel:+rsx-vp-params+ 4)))))
         (fp (if fp-hit (present-replay-fp-off) (present-ubo-alloc p (* 16 (+ isel:+rsx-fp-params+ (rsx-fp-constants)))))))
    (declare (type u32 up cgen ptsize branch pw ph vpx vpy vpw vph e nconst address aref-bits win run writes vp fp))
    (when (or (= vp #xFFFFFFFF) (= fp #xFFFFFFFF)) (return-from rsx-program-data 0))
    (unless vp-hit
      (present-replay-put-constants vp (rsx-constants rsx) (* 16 isel:+rsx-vp-params+))
      (let ((at (+ vp (* 16 isel:+rsx-vp-params+))))
        (present-replay-put32 at ptsize) (present-replay-put32 (+ at 4) branch)
        (present-replay-put32 (+ at 8) 0) (present-replay-put32 (+ at 12) 0) (present-replay-viewport-params g (+ at 16)))
      (present-replay-set-vp-cache up vp)
      (setf (rsh-vp-const-gen ps) cgen (rsh-vp-ptsize ps) ptsize
            (rsh-vp-branch ps) branch (rsh-vp-pw ps) pw (rsh-vp-ph ps) ph
            (rsh-vp-vx ps) vpx (rsh-vp-vy ps) vpy (rsh-vp-vw ps) vpw (rsh-vp-vh ps) vph))
    (unless fp-hit
      (present-replay-put32 fp aref-bits) (present-replay-put32 (+ fp 4) (f32-bits (float win 1.0)))
      (loop for i from 2 below (* 4 isel:+rsx-fp-params+) do (present-replay-put32 (+ fp (* 4 i)) 0))
      (dotimes (i nconst)
        (let ((slot (aref (rsh-fs-slots ps) (+ (* e (rsx-fp-constants)) i)))
              (at (+ fp (* 16 (+ isel:+rsx-fp-params+ i)))))
          (dotimes (k 4) (present-replay-put32 (+ at (* 4 k)) (fp-fetch-word (wrap 32 (+ address (* 16 slot) (* 4 k))))))))
      (present-replay-set-fp-cache up fp)
      (setf (rsh-fp-entry ps) e (rsh-fp-addr ps) address
            (rsh-fp-aref ps) aref-bits (rsh-fp-win ps) win (rsh-fp-run ps) run (rsh-fp-writes ps) writes
            (rsh-fp-has-const ps) (if (= nconst 0) 0 1)))
    (present-replay-bind-programs up vp fp)
    1))

(defun rsx-programs (p rsx)
  (declare (type present p) (type rsx rsx))
  (let ((ps *rsx-shaders*))
    (rsx-present-key (rsh-key ps) rsx)
    (if (and (= (rsx-vertex-module p ps rsx) 1) (= (rsx-fragment-module p ps rsx) 1) (= (rsx-program-data p ps rsx) 1))
        (progn (setf (rsh-mask ps) (logior (present-replay-stage-samplers 0 (rsh-vs-entry ps))
                                           (present-replay-stage-samplers 1 (rsh-fs-entry ps))))
               1)
        0)))

;;; ---- textures & vertex input (over present-replay) ----------------------------------------------

(defun rsx-texture-upload (p g u use image)
  (declare (type present p) (type gfx g) (type u8 u use) (type u32 image))
  (present-replay-upload-gfx-texture
    (p g u use image
     :face-bytes-form (rsx-texture-face-bytes (gfx-ref g texture u format) (gfx-ref g texture u layout)
                                              (gfx-ref g texture u width) (gfx-ref g texture u height)
                                              (gfx-ref g texture u depth) (gfx-ref g texture u pitch)
                                              (gfx-ref g texture u border) (gfx-ref g texture u levels))
     :level-blocks-fn rsx-level-blocks :level-extent-fn rsx-level-extent
     :level-offset-fn rsx-texture-level-offset :texel-offset-fn rsx-texel-offset :format-bytes-fn rsx-format-bytes)))

(defun present-texture-image (p g u use)
  (declare (type present p) (type gfx g) (type u8 u use))
  (present-replay-ensure-gfx-texture
    (p g u use
     (* (present-replay-texture-faces g u)
        (rsx-texture-face-bytes (gfx-ref g texture u format) (gfx-ref g texture u layout) (gfx-ref g texture u width)
                                (gfx-ref g texture u height) (gfx-ref g texture u depth) (gfx-ref g texture u pitch)
                                (gfx-ref g texture u border) (gfx-ref g texture u levels)))
     rsx-texture-upload :picture-hash-form (rsh-picture *rsx-shaders*))))

(defun rsx-prepare-textures (p rsx mask)
  (declare (type present p) (type rsx rsx) (type u32 mask))
  (let ((g (rsx-gfx rsx)))
    (dotimes (u 20)
      (when (logbitp u mask)
        (present-replay-prepare-gfx-unit
          (p g u ch
           :depth-fmt-form (rsx-depth-texture-format-p (gfx-ref g texture u format))
           :rtt-channel-form (rsx-rtt-channel (gfx-ref g texture u format) ch)
           :ensure-tex-form (present-texture-image p g u (if (present-replay-texture-shadow-p g u) 1 0)))))))
  nil)

(defun rsx-vertex-element (g i v)
  (declare (type gfx g) (type u8 i) (type u32 v))
  (let ((f (gfx-ref g vertex-buffer i frequency)))
    (cond ((<= f 1) v) ((= (gfx-ref g vertex-buffer i modulo) 1) (mod v f)) (t (floor v f)))))

(defun rsx-upload-vertices (p rsx g i first-base last)
  (declare (type present p) (type rsx rsx) (type gfx g) (type u8 i) (type u32 first-base last))
  (let* ((code (gfx-ref g vertex-attribute i format)) (stride (gfx-ref g vertex-binding i stride))
         (raw-address (wrap 32 (gfx-ref g vertex-buffer i address)))
         (address (if (or (= stride 0) (= first-base 0)) raw-address (wrap 32 (+ raw-address (* stride first-base)))))
         (gbytes (rsx-format-bytes code)) (hbytes (present-replay-host-block-bytes code 3))
         (count (if (= stride 0) 1 (- (+ last 1) first-base)))
         (freq (gfx-ref g vertex-buffer i frequency))
         (fmt (logior code (ash freq 8) (ash (gfx-ref g vertex-buffer i modulo) 31))))
    (declare (type u32 code stride raw-address address gbytes hbytes count freq fmt))
    (pair-upload-vertex-stream
      ((present-replay-pc) p code address count stride gbytes hbytes :freq freq :key-fmt fmt
       :run (rsx-runs rsx) :writes (wrap 32 (+ (rsx-transfers rsx) (rsx-blits rsx))) :cache-p t :v-var v :at-var at)
      :packed-form (present-replay-convert-be 3 code address at count gbytes hbytes)
      :element-form (present-replay-convert-be 3 code (wrap 32 (+ raw-address (* stride (rsx-vertex-element g i (+ first-base v)))))
                                               (+ at (* v hbytes)) 1 gbytes hbytes))))

(defun rsx-vertex-constant (p rsx i)
  (declare (type present p) (type rsx rsx) (type u8 i))
  (let* ((base (+ (ash #x1C00 -2) (* 4 i))) (regs (rsx-regs rsx))
         (w0 (aref regs base)) (w1 (aref regs (+ base 1))) (w2 (aref regs (+ base 2))) (w3 (aref regs (+ base 3))))
    (if (and (= i 3) (= w0 0) (= w1 0) (= w2 0) (= w3 0))
        (present-replay-upload-const4 p #x3F800000 #x3F800000 #x3F800000 #x3F800000)
        (present-replay-upload-const4 p w0 w1 w2 w3))))

(defun rsx-vertex-input (p rsx pg first-base last)
  (declare (type present p) (type rsx rsx) (type gfx pg) (type u32 first-base last))
  (let* ((g (rsx-gfx rsx)) (immediate (rsx-immediate-count rsx))
         (used (present-replay-stage-inputs 0 (rsh-vs-entry *rsx-shaders*))) (nbind 0))
    (declare (type u32 immediate used nbind))
    (present-reset-vertex-input pg)
    (dotimes (i 16)
      (when (logbitp i used)
        (let* ((code (gfx-ref g vertex-attribute i format))
               (on (and (= immediate 0) (= (gfx-ref g vertex-attribute i enable) 1) (/= code 0))))
          (when (and on (not (present-replay-vertex-format-ok-p code))) (return-from rsx-vertex-input 1))
          (let ((at (cond ((/= immediate 0) (present-replay-upload-imm4 (p (rsx-immediate rsx) immediate i)))
                          (on (rsx-upload-vertices p rsx g i first-base last))
                          (t (rsx-vertex-constant p rsx i)))))
            (when (= at #xFFFFFFFF) (return-from rsx-vertex-input 1))
            (present-replay-bind-vertex-attr pg i nbind code on (/= immediate 0) (gfx-ref g vertex-binding i stride) at)
            (setq nbind (+ nbind 1))))))
    (setf (gfx-ref pg vertex-binding count) nbind)
    (present-replay-set-vb-count nbind)
    0))

;;; ---- draws, write-back, sync & flips ------------------------------------------------------------

(defun rsx-present-draw (p rsx)
  (declare (type present p) (type rsx rsx))
  (present-frame p)
  (let* ((ps *rsx-shaders*) (g (rsx-gfx rsx)) (pg *present-gfx*)
         (guest (gfx-ref g primitive topology)) (topology (present-replay-topology guest))
         (listed (gfx-rewrite-indexed guest)) (indexed (= (gfx-ref g draw kind) (gfx-code draw-kind indexed)))
         (count (gfx-ref g draw count)) (first (gfx-ref g draw first))
         (vertex-offset (max 0 (gfx-ref g draw vertex-offset)))
         (first-base 0) (last 0) (indices 0) (index-count count))
    (declare (type u32 first-base last indices index-count))
    (unless (or (= topology #xFF) (= count 0))
      (when (= (rsx-programs p rsx) 0) (return-from rsx-present-draw (present-skip p 0)))
      (setf (pr-want-read p) 0)
      (rsx-prepare-textures p rsx (rsh-mask ps)))
    (let ((pass-ok (if (or (= topology #xFF) (= count 0)
                           (<= (gfx-ref g viewport 0 width) 0.0) (= (gfx-ref g viewport 0 height) 0.0)
                           (= (gfx-ref g scissor 0 width) 0) (= (gfx-ref g scissor 0 height) 0))
                       0 (present-pass p g))))
      (setf (pr-want-read p) 0)
      (when (= pass-ok 0) (return-from rsx-present-draw (present-skip p 1))))
    (when (and (not indexed) (= (rsx-immediate-count rsx) 0) (> first 0))
      (let ((ok 1) (used (present-replay-stage-inputs 0 (rsh-vs-entry ps))))
        (declare (type u1 ok) (type u32 used))
        (dotimes (i 16)
          (when (and (logbitp i used) (= (gfx-ref g vertex-attribute i enable) 1)
                     (> (gfx-ref g vertex-buffer i frequency) 1))
            (setq ok 0)))
        (when (= ok 1) (setq first-base first))))
    (if (or indexed (= listed 1))
        (progn
          (setq indices (present-align p))
          (let ((largest (present-replay-upload-indices (p g guest (if indexed 1 0) count (- first first-base) k)
                           (rsx-guest-index rsx k))))
            (when (= largest #xFFFFFFFF) (return-from rsx-present-draw (present-skip p 2)))
            (setq last (+ first-base largest (if indexed vertex-offset 0))
                  index-count (gfx-rewrite-count guest count))))
        (setq last (+ first count -1)))
    (present-prepare-pipeline-gfx p pg g (rsh-vs ps) (rsh-fs ps))
    (unless (= (rsx-vertex-input p rsx pg first-base last) 0) (return-from rsx-present-draw (present-skip p 3)))
    (when (= (present-replay-commit-draw p g pg topology indexed listed indices index-count count
                                         (- first first-base) vertex-offset (rsh-mask ps))
             0)
      (return-from rsx-present-draw (present-skip p 4)))
    (present-replay-note-main-targets (p g (rsx-local-base rsx) c) (rsx-format-bytes c)))
  nil)

(defun rsx-note-targets (p rsx clear)
  "the RSX wrote the state's surfaces (a CLEAR's own, else those the draw's masks let it write): from now on
   they are newer than the memory under them. Nothing to add when the last to be noted were the same, in the
   same run of the FIFO, with no transfer between"
  (declare (type present p) (type rsx rsx) (type u1 clear))
  (let* ((g (rsx-gfx rsx)) (ps *rsx-shaders*) (format (mreg NV4097_SET_SURFACE_FORMAT))
         (swizzled (= (ldb (byte 4 8) format) 2)) (aspects (gfx-ref g clear aspects))
         (w (gfx-ref g pass width)) (h (gfx-ref g pass height)) (z (gfx-ref g depth-attachment address))
         (writes 0) (key #xCBF29CE484222325))     ; WRITES: bit i colour surface i, bit 4 depth and stencil
    (declare (type u32 format aspects w h writes) (type u64 z key))
    (if (= clear 1)
        (setq writes (logior (if (logbitp 0 aspects) (ash 1 (logand (gfx-ref g clear attachment) 3)) 0)
                             (if (= (logand aspects 6) 0) 0 16)))
        (progn
          (dotimes (i (min 4 (gfx-ref g color-target count)))
            (unless (= (gfx-ref g blend i write-mask) 0) (setq writes (logior writes (ash 1 i)))))
          (when (or (= (gfx-ref g stencil test) 1) (and (= (gfx-ref g depth test) 1) (= (gfx-ref g depth write) 1)))
            (setq writes (logior writes 16)))))
    ;; a depth surface on a colour surface's memory is none in the pass (PRESENT-DEPTH-ALIASED-P)
    (dotimes (i (min 4 (gfx-ref g color-target count)))
      (when (= (gfx-ref g attachment i address) z) (setq writes (logand writes 15))))
    (setq key (isel:rsx-mix key (logior (rsx-runs rsx) (ash w 32) (ash h 48)))
          key (isel:rsx-mix key (logior (wrap 32 (+ (rsx-transfers rsx) (rsx-blits rsx) (present-replay-overwritten)))
                                        (ash z 32)))
          key (isel:rsx-mix key (logior format (ash writes 32))))
    (dotimes (i 4)
      (setq key (isel:rsx-mix key (logior (gfx-ref g attachment i address) (ash (gfx-ref g attachment i pitch) 32)))))
    (when (= key (rsh-noted ps)) (return-from rsx-note-targets nil))
    (setf (rsh-noted ps) key)
    (dotimes (i 4)
      (when (logbitp i writes)
        (let ((address (gfx-ref g attachment i address)) (code (gfx-ref g color-target i format))
              (pitch (if swizzled 0 (gfx-ref g attachment i pitch))))
          (declare (type u64 address) (type u32 code pitch))
          (present-target-drawn p address w h code pitch)
          (present-replay-mark-target p address pitch (* w (rsx-format-bytes code)) h))))
    (when (logbitp 4 writes)
      (let ((code (gfx-ref g depth-target format)) (pitch (if swizzled 0 (gfx-ref g depth-attachment pitch))))
        (declare (type u32 code pitch))
        (present-target-drawn p z w h code pitch)
        (present-replay-mark-target p z pitch (* w (rsx-format-bytes code)) h))))
  nil)

(defun rsx-display-target (p rsx)
  "slot + 1 of the target at the display buffer, 0 when there is none or its memory was written since"
  (declare (type present p) (type rsx rsx))
  (let* ((b (ldb (byte 3 0) (rsx-flip-buffer rsx)))
         (address (wrap 32 (+ (rsx-local-base rsx) (aref (rsx-display-offset rsx) b)))))
    (declare (type u32 b address))
    (if (= (present-replay-target-current-p address) 0) 0 (present-color-target-at p address))))

(defun rsx-cpu-display-image (p rsx)
  (declare (type present p) (type rsx rsx))
  (let* ((b (ldb (byte 3 0) (rsx-flip-buffer rsx))) (g *present-display-gfx*)
         (w (aref (rsx-display-width rsx) b)) (h (aref (rsx-display-height rsx) b)))
    (when (or (= w 0) (= h 0) (>= b (max 1 (rsx-display-count rsx)))) (return-from rsx-cpu-display-image 0))
    (setf (gfx-ref g texture 0 enable) 1 (gfx-ref g texture 0 kind) (gfx-code texture-kind d2)
          (gfx-ref g texture 0 format) (rsx-color-format-code 8)
          (gfx-ref g texture 0 address) (wrap 32 (+ (rsx-local-base rsx) (aref (rsx-display-offset rsx) b)))
          (gfx-ref g texture 0 layout) (gfx-code texture-layout linear) (gfx-ref g texture 0 pitch) (aref (rsx-display-pitch rsx) b)
          (gfx-ref g texture 0 width) w (gfx-ref g texture 0 height) h (gfx-ref g texture 0 depth) 1
          (gfx-ref g texture 0 levels) 1 (gfx-ref g texture 0 border) 0)
    ;; the flip hashed the buffer (RSX-DISPLAY-CHECK), but for one the RSX or a copy wrote
    (setf (rsh-picture *rsx-shaders*)
          (if (logbitp b (rsx-display-hashed rsx))
              (aref (rsx-display-hash rsx) b)
              (rsx-picture-hash (wrap 32 (gfx-ref g texture 0 address))
                                (wrap 32 (* h (max (aref (rsx-display-pitch rsx) b) (* w 4)))))))
    (let ((entry (present-texture-image p g 0 2)))
      (if (= entry 0) 0 (present-replay-tex-image (- entry 1))))))

(defun rsx-write-back-slot (p rsx slot)
  "the target SLOT - 1 into guest memory, its rows as far apart as the surface's that drew it -> 1; 0 when it is
   there already, cannot be, or the memory was written since it was drawn"
  (declare (type present p) (type rsx rsx) (type u32 slot))
  (when (or (= (aref (pr-target-new p) (- slot 1)) 0)
            (= (present-replay-target-current-p (aref (pr-target-address p) (- slot 1))) 0))
    (return-from rsx-write-back-slot 0))
  (let* ((i (- slot 1)) (code (aref (pr-target-format p) i))
         (wrote (present-writeback-slot p slot (rsx-format-bytes code) (aref (pr-target-pitch p) i))))
    (declare (type u32 i code wrote))
    (when (= wrote 0) (return-from rsx-write-back-slot 0))
    (rsx-display-wrote rsx (wrap 32 (aref (pr-target-address p) i)) wrote)
    (present-replay-mark-target p (aref (pr-target-address p) i) 0 0 0)
    (setf (aref (pr-target-new p) i) 0
          (rsh-noted *rsx-shaders*) 0)       ; the next draw into it says so again, in the same run too
    1))

(defun rsx-present-sync (p rsx)
  (declare (type present p) (type rsx rsx))
  (let* ((pc (present-replay-pc)) (req (rsx-sync-addr rsx)) (g (rsx-gfx rsx)) (c0 (gfx-ref g attachment 0 address))
         (main-c0 (if (and (= req 0) (/= c0 0) (< c0 (rsx-local-base rsx))) 1 0)))
    (declare (type u32 req) (type u64 c0) (type u1 main-c0))
    (when (or (= *present-write-back* 0)
              (and (= req 0) (= main-c0 0) (= (present-writeback-sync-p *present-write-back*) 0)))
      (return-from rsx-present-sync nil))
    (let ((address (if (/= req 0) req c0)))
      (when (= address 0) (return-from rsx-present-sync nil))
      (let ((slot (if (/= req 0) (present-replay-target-containing (p address c) (rsx-format-bytes c))
                      (present-replay-target-at-for p address 0))))
        (when (and (/= slot 0) (= (rsx-write-back-slot p rsx slot) 1))
          (let ((base (aref (pr-target-address p) (- slot 1))))
            (dotimes (k (pc-main-count pc))
              (when (= (aref (pc-main-addrs pc) k) base) (setf (aref (pc-main-addrs pc) k) 0))))))))
  nil)

(defun rsx-present-flip (p rsx)
  (declare (type present p) (type rsx rsx))
  (present-frame p)
  (let* ((pc (present-replay-pc)) (n (pc-main-count pc)))
    (declare (type u32 n))
    (setf (pc-main-count pc) 0)
    (unless (or (= *present-write-back* 0) (= n 0))
      (dotimes (k n)
        (let ((slot (present-replay-target-at-for p (aref (pc-main-addrs pc) k) 0)))
          (unless (= slot 0) (rsx-write-back-slot p rsx slot))))))
  (let* ((slot (rsx-display-target p rsx)) (sync (present-writeback-sync-p *present-write-back*)))
    (declare (type u32 slot) (type u1 sync))
    (when (or (= slot 0) (= sync 1)) (present-end-pass p))
    (let* ((image (if (= slot 0) (rsx-cpu-display-image p rsx) (aref (pr-target-image p) (- slot 1))))
           (written (if (and (= sync 1) (/= slot 0))
                        (present-replay-record-readback p slot (rsx-format-bytes (aref (pr-target-format p) (- slot 1)))
                                                        *present-write-back*)
                        0))
           (wb-slot (if (/= written 0) written slot)))
      (present-frame-end p image)
      (unless (= wb-slot 0)
        (let* ((i (- wb-slot 1)) (code (aref (pr-target-format p) i))
               (b (ldb (byte 3 0) (rsx-flip-buffer rsx)))
               (wrote (present-writeback-display p wb-slot (rsx-format-bytes code) (aref (rsx-display-pitch rsx) b)
                                                 *present-write-back* (/= written 0))))
          (rsx-display-wrote rsx (wrap 32 (aref (pr-target-address p) i)) wrote)
          (present-replay-mark-target p (aref (pr-target-address p) i) 0 0 0)))))
  ;; a deferred write of the picture reaches memory later (HOST-VKP-DEFER-WRITEBACK): the next draw over it, in
  ;; the same run too, notes the target again
  (setf (rsh-noted *rsx-shaders*) 0)
  nil)

(defun rsx-event (rsx kind)
  "the RSX's events while the presenter is open: clears and draws are
   recorded into the frame, a flip shows it"
  (declare (type rsx rsx) (type u8 kind))
  (when (= kind +rsx-event-draw+)
    (dump-programs rsx))
  (let ((p *present*) (skipped (pr-skipped *present*)))
    (declare (type u32 skipped))
    (when (= (pr-open p) 1)
      (cond ((= kind +rsx-event-clear+) (present-clear p (rsx-gfx rsx)) (rsx-note-targets p rsx 1))
            ((= kind +rsx-event-draw+) (rsx-present-draw p rsx)
             (when (= skipped (pr-skipped p)) (rsx-note-targets p rsx 0)))
            ((= kind +rsx-event-flip+) (rsx-present-flip p rsx))
            ((= kind +rsx-event-sync+) (rsx-present-sync p rsx))))
    (when (and (= kind +rsx-event-draw+) (< (rsx-flips rsx) *trace-until*))
      (trace-draw rsx (if (= skipped (pr-skipped p)) 0 1))))
  nil)

;;; ---- tracing draws (the control mode's trace N) -------------------------------------------------
;;; One line per draw of the frames before *TRACE-UNTIL*: the frame, the
;;; draw's serial, its programs, primitive and counts, and the state that
;;; decides whether and where it lands:
;;;   draw F S vp ID fp ADDR prim T n COUNT idx KIND first N voff N
;;;     cull C ff F z TEST WRITE CMP st TEST blend EN mask M at EN CMP
;;;     sc X Y W H view X Y W H color ADDR zeta ADDR t0 ADDR FMT a0 FMT STRIDE ADDR
;;;     attrs MASK vpn LENGTH HASH pos X Y Z W col R G B A [skipped]

(declaim (type u32 *trace-until*))
(defparameter *trace-until* 0)

(defun trace-dec (x)
  (declare (type s64 x))
  (host-write-string " ") (host-write-dec x))
(defun trace-hex (x)
  (declare (type u64 x))
  (host-write-string " ") (host-write-hex x 1))
(defun trace-f (x)
  "X rounded down to an integer"
  (declare (type single-float x))
  (trace-dec (if (and (< x 1.0e9) (> x -1.0e9)) (floor x) -999999999)))

;; The draw's first vertex through the vertex program's interpreter
;; (src/isa/rsx/vp.lisp): " pos X Y Z W", the clip position, X Y Z divided
;; by W, and " col R G B A", o[1], all in thousandths. Attributes of the
;; types F, UB, UB256, S1, S32K and SF are read; the others are 0.

(declaim (type shade *trace-shade*))
(defvar *trace-shade* (make-shade))

(defun trace-attribute (rsx sh i v)
  "attribute I of vertex V into input I of SH (missing components 0, 0, 0, 1)"
  (declare (type rsx rsx) (type shade sh) (type u8 i) (type u32 v))
  (let* ((gfx (rsx-gfx rsx)) (code (gs vertex-attribute i format))
         (type (ldb (byte 4 4) code)) (size (ldb (byte 4 0) code))
         (stride (gs vertex-binding i stride))
         (at (wrap 32 (+ (gs vertex-buffer i address) (if (= stride 0) 0 (* stride v))))))
    (dotimes (k 4)
      (setf (aref (sh-in sh) (+ (* 4 i) k))
            (if (>= k size)
                (if (= k 3) #x3F800000 0)
                (case type
                  (2 (mem-read 32 (+ at (* 4 k))))
                  (3 (bits16-f32 (mem-read 16 (+ at (* 2 k)))))
                  (4 (f32-bits (/ (float (mem-read 8 (+ at k)) 1.0) 255.0)))
                  (7 (f32-bits (float (mem-read 8 (+ at k)) 1.0)))
                  (1 (let ((x (mem-read 16 (+ at (* 2 k)))))
                       (f32-bits (/ (float (if (>= x #x8000) (- x #x10000) x) 1.0) 32767.0))))
                  (5 (let ((x (mem-read 16 (+ at (* 2 k)))))
                       (f32-bits (float (if (>= x #x8000) (- x #x10000) x) 1.0))))
                  (otherwise 0)))))
    nil))

(defun trace-position (rsx)
  (declare (type rsx rsx))
  (let* ((gfx (rsx-gfx rsx)) (sh *trace-shade*)
         (index (if (= (gs draw kind) (gfx-code draw-kind indexed))
                    (let ((a (wrap 32 (+ (gs index address)
                                         (* (gs draw first) (if (= (gs index type) (gfx-code index-type uint16)) 2 4))))))
                      (if (= (gs index type) (gfx-code index-type uint16)) (mem-read 16 a) (mem-read 32 a)))
                    (gs draw first)))
         (v (wrap 32 (+ index (gs draw vertex-offset)))))
    (shade-reset sh)
    (dotimes (i 16)
      (if (= (gs vertex-attribute i enable) 1)
          (trace-attribute rsx sh i v)
          (dotimes (k 4) (setf (aref (sh-in sh) (+ (* 4 i) k)) (aref (rsx-regs rsx) (+ (ash #x1C00 -2) (* 4 i) k))))))
    (dotimes (k 1872) (setf (aref (sh-const sh) k) (aref (rsx-constants rsx) k)))
    (setf (sh-branch-bits sh) (mreg NV4097_SET_TRANSFORM_BRANCH_BITS))
    (vp-run sh (rsx-program rsx) (ldb (byte 16 0) (gs program (gfx-code shade-stage vertex) identity)) 1000)
    (let ((w (bits-f32 (aref (sh-out sh) 3))))
      (host-write-string " pos")
      (dotimes (k 3)
        (trace-f (if (= w 0.0) 0.0 (* 1000.0 (/ (bits-f32 (aref (sh-out sh) k)) w)))))
      (trace-f (* 1000.0 w))
      (host-write-string " col")
      (dotimes (k 4) (trace-f (* 1000.0 (bits-f32 (aref (sh-out sh) (+ 4 k)))))))))

(defun trace-draw (rsx skipped)
  (declare (type rsx rsx) (type u8 skipped))
  (let ((gfx (rsx-gfx rsx)))
    (host-write-string "draw") (trace-dec (rsx-flips rsx)) (trace-dec (gs draw serial))
    (host-write-string " vp") (trace-hex (gs program (gfx-code shade-stage vertex) identity)) (host-write-string " fp") (trace-hex (gs program (gfx-code shade-stage fragment) identity))
    (host-write-string " prim") (trace-dec (gs primitive topology)) (host-write-string " n") (trace-dec (gs draw count))
    (host-write-string " idx") (trace-dec (gs draw kind)) (host-write-string " first") (trace-dec (gs draw first))
    (host-write-string " voff") (trace-dec (gs draw vertex-offset))
    (host-write-string " cull") (trace-dec (gs raster cull-mode)) (host-write-string " ff") (trace-dec (gs raster front-face))
    (host-write-string " z") (trace-dec (gs depth test)) (trace-dec (gs depth write)) (trace-dec (gs depth compare))
    (host-write-string " st") (trace-dec (gs stencil test))
    (host-write-string " blend") (trace-dec (gs blend 0 enable)) (host-write-string " mask") (trace-dec (gs blend 0 write-mask))
    (host-write-string " at") (trace-dec (gs alpha-test enable)) (trace-dec (gs alpha-test compare))
    (host-write-string " sc") (trace-dec (gs scissor 0 x)) (trace-dec (gs scissor 0 y))
    (trace-dec (gs scissor 0 width)) (trace-dec (gs scissor 0 height))
    (host-write-string " view") (trace-f (gs viewport 0 x)) (trace-f (gs viewport 0 y))
    (trace-f (gs viewport 0 width)) (trace-f (gs viewport 0 height))
    (host-write-string " color") (trace-hex (gs attachment 0 address))
    (host-write-string " zeta") (trace-hex (gs depth-attachment address))
    (host-write-string " t0") (trace-hex (gs texture 0 address)) (trace-hex (gs texture 0 format))
    (host-write-string " a0") (trace-hex (gs vertex-attribute 0 format)) (trace-dec (gs vertex-binding 0 stride))
    (trace-hex (gs vertex-buffer 0 address))
    (let ((m 0))
      (declare (type u32 m))
      (dotimes (i 16)
        (when (= (gs vertex-attribute i enable) 1) (setq m (logior m (ash 1 i)))))
      (host-write-string " attrs") (trace-hex m))
    (let* ((p (rsx-program rsx)) (start (ldb (byte 16 0) (gs program (gfx-code shade-stage vertex) identity)))
           (end (vertex-program-end rsx start)) (h #xCBF29CE484222325))
      (declare (type u64 h))
      (loop for i from (* 4 start) below (* 4 end) do
        (setq h (wrap 64 (* (logxor h (aref p i)) #x100000001B3))))
      (host-write-string " vpn") (trace-dec (- end start)) (trace-hex (ldb (byte 32 0) h)))
    (trace-position rsx)
    (when (= skipped 1) (host-write-string " skipped"))
    (host-newline)))

;;; ---- dumping the RSX programs a game uses -------------------------------------------------------
;;; With the platform setting RSX_DUMP (kit --dump-programs DIR), each
;;; vertex and fragment program is written once, when a draw first uses
;;; it, through host-rsx-dump-* (unix: DIR/vp-NNNN.txt, DIR/fp-NNNN.txt):
;;; a header line, then the words in hex, four (one instruction) a line.
;;;   vertex    "vp id <identity> start <slot> uploads <n>": the transform
;;;             program memory from the start slot to the first
;;;             instruction with the end bit (word 3, bit 0), at most 544
;;;   fragment  "fp address <guest address>": the words as they are in
;;;             memory (big-endian, 16-bit halves swapped), to the slot
;;;             with the end bit (bit 0 of the first word once its halves
;;;             are swapped back) and the constant slot after an
;;;             instruction that reads one (a source of type 2), at most 512
;;;   texture   "tx unit <u> address <guest address>" (DIR/tx-NNNN.txt): the
;;;             unit's OFFSET FORMAT ADDRESS CONTROL0 CONTROL1 FILTER
;;;             IMAGE_RECT BORDER_COLOR CONTROL3 registers, once per
;;;             address, format and size, for each enabled fragment unit
;;;             of a draw

;; KIND 0: begin vertex program ID, 1: fragment program ID (its address),
;; 2: only say whether dumping is on, 3: texture (ID: unit << 32 | address)
;; -> 0, or -1 when it is off
(defhost host-rsx-dump-open ((kind u32) (id u64)) s32
  -1)
(defhost host-rsx-dump-word ((w u32)) nil nil)
(defhost host-rsx-dump-close () nil nil)

(declaim (type (simple-array (unsigned-byte 64) (512)) *dump-seen*) (type u32 *dump-count*))
(defparameter *dump-seen* (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *dump-count* 0)

(defun dump-seen-p (key)
  "T when KEY was dumped already; else remember it"
  (declare (type u64 key))
  (dotimes (i *dump-count* nil)
    (when (= (aref *dump-seen* i) key) (return-from dump-seen-p t)))
  (when (< *dump-count* 512)
    (setf (aref *dump-seen* *dump-count*) key)
    (setq *dump-count* (+ *dump-count* 1)))
  nil)

(defun vertex-program-end (rsx start)
  "the slot after the last instruction of the vertex program from START"
  (declare (type rsx rsx) (type u32 start))
  (let ((p (rsx-program rsx)) (slot start))
    (declare (type u32 slot))
    (loop
      (when (>= slot 544) (return 544))
      (setq slot (+ slot 1))
      (when (logtest (aref p (- (* 4 slot) 1)) 1) (return slot)))))

(defun dump-vertex-program (rsx id)
  "dump the vertex program ID once per contents (a game uploads the same
   program again and again: the identity changes, the words do not)"
  (declare (type rsx rsx) (type u64 id))
  (let* ((p (rsx-program rsx)) (start (ldb (byte 16 0) id)) (end (vertex-program-end rsx start))
         (h #xCBF29CE484222325))
    (declare (type u64 h))
    (loop for i from (* 4 start) below (* 4 end) do
      (setq h (wrap 64 (* (logxor h (aref p i)) #x100000001B3))))
    (unless (or (dump-seen-p (logior h 1)) (< (host-rsx-dump-open 0 id) 0))
      (loop for i from (* 4 start) below (* 4 end) do (host-rsx-dump-word (aref p i)))
      (host-rsx-dump-close))))

(defun dump-fragment-program (address)
  (declare (type u64 address))
  (unless (or (= address 0) (dump-seen-p (logand address #xFFFFFFFE)) (< (host-rsx-dump-open 1 address) 0))
    (let ((slot 0) (a (wrap 32 address)))
      (declare (type u32 slot a))
      (loop
        (when (>= slot 512) (return))
        (let* ((at (wrap 32 (+ a (* 16 slot))))
               (w0 (mem-read 32 at)) (w1 (mem-read 32 (+ at 4)))
               (w2 (mem-read 32 (+ at 8))) (w3 (mem-read 32 (+ at 12)))
               (end (logbitp 16 w0))
               (op (logior (ldb (byte 6 8) w0) (ash (ldb (byte 1 15) w2) 6)))   ; halves swapped back
               (flow (or (= op #x3D) (= op #x3E) (and (>= op #x40) (<= op #x45))))
               (constant (and (not flow)
                              (or (= (ldb (byte 2 16) w1) 2) (= (ldb (byte 2 16) w2) 2)
                                  (= (ldb (byte 2 16) w3) 2)))))
          (host-rsx-dump-word w0) (host-rsx-dump-word w1) (host-rsx-dump-word w2) (host-rsx-dump-word w3)
          (setq slot (+ slot 1))
          (when constant
            (dotimes (k 4) (host-rsx-dump-word (mem-read 32 (+ a (* 16 slot) (* 4 k)))))
            (setq slot (+ slot 1)))
          (when end (return))))
      (host-rsx-dump-close))))

(defun dump-textures (rsx)
  "each enabled fragment unit's registers, once per address, format and size"
  (declare (type rsx rsx))
  (dotimes (u 16)
    (let ((format (mreg NV4097_SET_TEXTURE_FORMAT u)) (rect (mreg NV4097_SET_TEXTURE_IMAGE_RECT u))
          (offset (mreg NV4097_SET_TEXTURE_OFFSET u)))
      (when (and (logbitp 31 (mreg NV4097_SET_TEXTURE_CONTROL0 u))
                 (not (dump-seen-p (wrap 64 (logxor (ash (logxor offset (ash rect 7)) 2) (ash format 32) 2))))
                 (>= (host-rsx-dump-open 3 (logior (ash u 32) (gfx-ref (rsx-gfx rsx) texture u address))) 0))
        (host-rsx-dump-word offset) (host-rsx-dump-word format)
        (host-rsx-dump-word (mreg NV4097_SET_TEXTURE_ADDRESS u))
        (host-rsx-dump-word (mreg NV4097_SET_TEXTURE_CONTROL0 u))
        (host-rsx-dump-word (mreg NV4097_SET_TEXTURE_CONTROL1 u))
        (host-rsx-dump-word (mreg NV4097_SET_TEXTURE_FILTER u)) (host-rsx-dump-word rect)
        (host-rsx-dump-word (mreg NV4097_SET_TEXTURE_BORDER_COLOR u))
        (host-rsx-dump-word (mreg NV4097_SET_TEXTURE_CONTROL3 u))
        (host-rsx-dump-close)))))

(declaim (type u8 *dump-on*))
(defparameter *dump-on* 0)            ; 0 not asked yet, 1 on, 2 off

(defun dump-programs (rsx)
  (declare (type rsx rsx))
  (when (= *dump-on* 0)
    (setq *dump-on* (if (= (host-rsx-dump-open 2 0) 0) 1 2)))
  (when (= *dump-on* 1)
   (let ((gfx (rsx-gfx rsx)))
    (dump-vertex-program rsx (gs program (gfx-code shade-stage vertex) identity))
    (dump-fragment-program (gs program (gfx-code shade-stage fragment) identity))
    (dump-textures rsx))))

;;; ---- the entry's view of the presenter (main.lisp) ------------------------------------------------

(defun ps3-present-summary ()
  "the presenter's line of the run's summary: every way a render target's image is freed while the run goes on"
  (let ((p present:*present*))
    (unless (= (present::pr-target-made p) 0)
      (lib:say 0 "run: render targets made " (udec (present::pr-target-made p)) ", put out by another "
           (udec (present::pr-target-evicted p)) ", forgotten " (udec (present::pr-target-forgotten p))
           ", made again with more layers " (udec (present::pr-target-relayered p)))))
  nil)

(defun ps3-present-status ()
  "the presenter's part of the control mode's status line: draws, those skipped and why, the shaders, the textures"
  (let ((p *present*) (pc (present-replay-pc)))
    (lib:say-on 0 " draws " (udec (pr-draws p))
                " skipped " (udec (pr-skipped p))
                " (programs " (udec (aref (pr-skip-why p) 0))
                " target " (udec (aref (pr-skip-why p) 1))
                " indices " (udec (aref (pr-skip-why p) 2))
                " vertices " (udec (aref (pr-skip-why p) 3))
                " pipeline " (udec (aref (pr-skip-why p) 4)) ")"
                " modules " (udec (present-replay-made))
                " failed " (udec (present-replay-failed))
                " untranslated " (udec (present-replay-untranslated))
                " textures " (udec (pc-tex-uploads pc))
                " without a format " (udec (present-replay-no-format))
                " decoded " (udec (present-replay-tex-decoded))
                " full " (udec (pc-tex-full pc))
                " overwritten targets " (udec (present-replay-overwritten)))))

(defun ps3-present-forget-uploads ()
  "a state was loaded: the arrays the presenter keeps in the upload space for a draw to take again are forgotten"
  (setf (pr-uploads *present*) (wrap 32 (+ (pr-uploads *present*) 1)))
  nil)

(defun ps3-trace-until (frames)
  "trace the draws of the frames before FRAMES (the control mode's trace N)"
  (declare (type u64 frames))
  (setq *trace-until* (wrap 32 frames))
  nil)
