;;;; mtlframe.lisp - Metal 4 presenter frames, passes, clears, pipelines, draws, and pictures.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Implements the shared :present surface (src/present/README.md) over
;;;; ISA.MTL, ISA.AIR, and tools/ctil/resolute/metal using common.lisp for
;;;; backend-neutral target/pipeline caching, upload slicing, fit rects, and
;;;; skip/format reporting.

(in-package :present)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun present-mtl-pipe-fields ()
    (isa.mtl::mtl-fields-from-writes isa.mtl:*mtl-pipeline-writes*))
  (defun present-mtl-ds-fields ()
    (isa.mtl::mtl-fields-from-writes isa.mtl:*mtl-depth-stencil-writes*)))

(define-present-key-fn present-pipeline-key present-mtl-pipe-fields)
(define-present-key-fn present-depth-stencil-key present-mtl-ds-fields)

(defmacro define-mtl-host-surface-check ()
  (let ((codes (loop for f in *texfmts*
                     when (and (tf-host f) (intersection '(:color :depth) (getf (tf-props f) :features)))
                       collect (tf-code f))))
    `(defun present-mtl-host-surface-p (code)
       "1 when CODE is a known Metal renderable or depth MTLPixelFormat"
       (declare (type u32 code))
       (case code (,codes 1) (otherwise 0)))))
(define-mtl-host-surface-check)

(defmacro define-mtl-surface-kind ()
  (flet ((codes (kind)
           (loop for f in isa.mtl::*mtl-formats*
                 for code = (and (eq (getf (cdr f) :kind) kind) (isa.mtl::mtl-find-value (car f) nil))
                 when code collect code)))
    `(defun present-mtl-surface-kind (code)
       "the class of the values of MTLPixelFormat CODE: 1 unsigned integers, 2 signed, 0 else"
       (declare (type u32 code))
       (case code (,(codes :uint) 1) (,(codes :sint) 2) (otherwise 0)))))
(define-mtl-surface-kind)

(defmacro define-mtl-integer-channel-bits ()
  (flet ((widths (name)
           ;; "RGB10A2Uint": R, G and B of 10 bits, A of 2
           (let ((packed 0) (i (length "MTLPixelFormat")))
             (loop while (find (char name i) "RGBA")
                   do (let ((end i) (bits 0))
                        (loop while (find (char name end) "RGBA") do (incf end))
                        (let ((digits end))
                          (loop while (digit-char-p (char name digits))
                                do (setq bits (+ (* 10 bits) (digit-char-p (char name digits)))) (incf digits))
                          (loop for k from i below end
                                do (setq packed (logior packed (ash bits (* 8 (position (char name k) "RGBA"))))))
                          (setq i digits))))
             packed)))
    `(defun present-mtl-integer-channel-bits (code channel)
       "the bits of CHANNEL (0 R, 1 G, 2 B, 3 A) of the integer MTLPixelFormat CODE, 0 for a channel or format that is not"
       (declare (type u32 code) (type (integer 0 3) channel))
       (ldb (byte 8 (* 8 channel))
            (the u32 (case code
                       ,@(loop for f in isa.mtl::*mtl-formats*
                               for value = (and (member (getf (cdr f) :kind) '(:uint :sint))
                                                (isa.mtl::mtl-find-value (car f) nil))
                               when value collect (list value (widths (car f))))
                       (otherwise 0)))))))
(define-mtl-integer-channel-bits)

(defun present-clear-register (g channel)
  "CHANNEL of G's clear colour, as the guest's register holds it"
  (declare (type gfx g) (type (integer 0 3) channel))
  (case channel (0 (gfx-ref g clear r)) (1 (gfx-ref g clear g)) (2 (gfx-ref g clear b)) (t (gfx-ref g clear a))))

(defun present-integer-pass-p (g)
  "1 when a colour target of G holds integers"
  (declare (type gfx g))
  (dotimes (i (min 4 (gfx-ref g color-target count)))
    (unless (= (present-mtl-surface-kind (present-surface-mtl-format (gfx-ref g color-target i format))) 0)
      (return-from present-integer-pass-p 1)))
  0)

(defun present-clear-integer (value kind bits)
  "the integer that the clear register VALUE gives a channel of BITS of a target of integer KIND: the register's bits,
   or the end of the channel's range they are past (the shader's cast from a float has no value there)"
  (declare (type single-float value) (type u32 kind) (type (integer 0 32) bits))
  (let ((raw (f32-bits value)))
    (declare (type u32 raw))
    (cond ((= bits 0) 0)
          ((= kind 1) (min raw (ash #xFFFFFFFF (- bits 32))))
          (t (let ((top (ash #x7FFFFFFF (- bits 32))))
               (max (- -1 top) (min top (sext 32 raw))))))))

(defun present-clear-number (g code kind channel)
  "CHANNEL of G's clear colour as the float that the clear quad's vertices carry to a target of MTLPixelFormat CODE and KIND"
  (declare (type gfx g) (type u32 code kind) (type (integer 0 3) channel))
  (let ((value (present-clear-register g channel)))
    (declare (type single-float value))
    (if (= kind 0)
        value
        (float (present-clear-integer value kind (present-mtl-integer-channel-bits code channel)) 1.0))))

(defun present-clear-inexact-p (g code kind mask)
  "true when a channel that MASK writes is past 2^24 in its integer target: a float, as which it crosses, may not hold it"
  (declare (type gfx g) (type u32 code kind) (type u4 mask))
  (unless (= kind 0)
    (dotimes (i 4)
      (when (and (logbitp i mask)
                 (> (abs (present-clear-integer (present-clear-register g i) kind
                                                (present-mtl-integer-channel-bits code i)))
                    #x1000000))
        (return-from present-clear-inexact-p t))))
  nil)

(defun present-surface-mtl-format (code)
  "the MTLPixelFormat of surface format CODE (guest format or direct MTLPixelFormat), 0 for none"
  (declare (type u32 code))
  (let ((c (mtl-format-of code :color)))
    (if (/= c 0)
        c
        (let ((d (mtl-format-of code :depth)))
          (cond
            ((/= d 0) d)
            ((= (present-mtl-host-surface-p code) 1) code)
            (t 0))))))

;;; ---- opening, closing, and polling ---------------------------------------------------------------

;; input.lisp marks a storage staging with it for PRESENT-GUEST-PUT
(declaim (type u8 *present-ssbo-staging*))
(defparameter *present-ssbo-staging* 0)

;; PRESENT-SAMPLER's cache, taken over in turn: MTLSamplerState handles by PRESENT-SAMPLER-KEY
(defmacro +present-mtl-samplers+ () 64)
(declaim (type u32 *present-mtl-smp-next*))
(defparameter *present-mtl-smp-next* 0)
(defvar *present-mtl-smp-key* (make-array 64 :element-type 'u64 :initial-element 0))
(defvar *present-mtl-smp-handle* (make-array 64 :element-type 'u64 :initial-element 0))
(declaim (type (simple-array u64 (64)) *present-mtl-smp-key* *present-mtl-smp-handle*))

(defun present-reset (p)
  (declare (type present p))
  (present-reset-common p)
  (setf (pr-device p) 0 (pr-queue p) 0 (pr-residency-set p) 0 (pr-arg-table p) 0
        (pr-arg-table-vs p) 0
        (pr-enc p) 0 (pr-vs-lib p) 0 (pr-fs-lib p) 0 (pr-vs-fn p) 0 (pr-fs-fn p) 0
        (pr-vs-len p) 0 (pr-fs-len p) 0 (pr-ds-count p) 0 (pr-ds-next p) 0
        (pr-depth-stencil p) 0 (pr-depth-clip p) 0 (pr-pipe-retired-2-count p) 0
        (pr-retired-released p) 0 (pr-img-retired-count p) 0 (pr-images-released p) 0)
  (dotimes (i (present-clear-fs-slots))
    (setf (aref (pr-cfs-lib p) i) 0 (aref (pr-cfs-fn p) i) 0))
  (setf (pr-tex-mask p) 0)
  (dotimes (i 32)
    (setf (aref (pr-tex-views p) i) 0 (aref (pr-tex-samplers p) i) 0))
  (present-stage-invalidate)
  nil)

(defun present-open (width height mode)
  "Open the Metal 4 presenter device and window/offscreen surface -> 0, or negative error"
  (declare (type u32 width height mode))
  (let ((p *present*) (a *present-arena*))
    (when (= (pr-open p) 1)
      (return-from present-open 0))
    (present-reset p)
    (let ((r (host-mtlp-open width height mode)))
      (declare (type s32 r))
      (unless (= r 0)
        (host-write-string "present: the Metal device open refused with ")
        (host-write-udec (if (< r 0) (- 0 r) r))
        (host-newline)
        (return-from present-open r)))
    (mtla-init a)
    (let* ((total (host-mtlp-upload-size))
           (chunk (max 1 (min (host-mtlp-upload-chunk) total)))
           (inf (max 1 (min 3 (host-mtlp-in-flight))))
           (in-flight (if (and (>= inf 2) (>= total (* inf 1024 1024))) inf 1))
           (slice (ash (ash (floor total in-flight) -8) 8)))
      (setf (pr-device p) (host-mtlp-device)
            (pr-queue p) (host-mtlp-queue)
            (pr-residency-set p) (host-mtlp-residency-set)
            (pr-upload-total p) total
            (pr-upload-chunk p) chunk
            (pr-in-flight p) in-flight
            (pr-slot p) 0
            (pr-upload-limit p) slice))
    (dotimes (k 8)
      (setf (aref (pr-upload-buffers p) k)
            (if (< k (max 1 (floor (pr-upload-total p) (pr-upload-chunk p))))
                (host-mtlp-upload-buffer k)
                0)))
    (present-upload-chunk-at p 0)
    (setf (pr-arg-table p)
          (isa.mtl::host-mtl-device-new-argument-table-with-descriptor-error (pr-device p) 0 0)
          (pr-arg-table-vs p)
          (isa.mtl::host-mtl-device-new-argument-table-with-descriptor-error (pr-device p) 0 0))
    (let ((vlib (present-mtl-build-vs a (pr-device p)))
          (vlen (air-mtlb-length (isa.air::ash-mtlb *mtl-air-shader*))))
      (mtla-reset a)
      (let ((flib (present-mtl-build-fs a (pr-device p) 1))
            (flen (air-mtlb-length (isa.air::ash-mtlb *mtl-air-shader*))))
        (mtla-reset a)
        (setf (pr-vs-lib p) vlib
              (pr-vs-len p) vlen
              (pr-fs-lib p) flib
              (pr-fs-len p) flen
              (pr-vs-fn p) (if (/= vlib 0) (host-mtlp-library-function vlib "vs_main") 0)
              (pr-fs-fn p) (if (/= flib 0) (host-mtlp-library-function flib "fs_main") 0))))
    (when (or (= (pr-arg-table p) 0) (= (pr-arg-table-vs p) 0)
              (= (pr-vs-fn p) 0) (= (pr-fs-fn p) 0))
      (host-write-string "present: mtl open: arg-table ") (host-write-udec (pr-arg-table p))
      (host-write-string " vs-fn ") (host-write-udec (pr-vs-fn p))
      (host-write-string " fs-fn ") (host-write-udec (pr-fs-fn p)) (host-newline)
      (unless (= (pr-vs-fn p) 0) (host-mtlp-release (pr-vs-fn p)))
      (unless (= (pr-fs-fn p) 0) (host-mtlp-release (pr-fs-fn p)))
      (unless (= (pr-vs-lib p) 0) (host-mtlp-release (pr-vs-lib p)))
      (unless (= (pr-fs-lib p) 0) (host-mtlp-release (pr-fs-lib p)))
      (unless (= (pr-arg-table p) 0) (host-mtlp-release (pr-arg-table p)))
      (unless (= (pr-arg-table-vs p) 0) (host-mtlp-release (pr-arg-table-vs p)))
      (present-mtl-null-reset)
      (host-mtlp-close)
      (return-from present-open -3))
    (setf (pr-open p) 1)
    (present-gpu-open p)
    (present-guest-pinned)
    0))

(defun present-release-retired (p handle)
  "release one retired Metal object and count it in PR-RETIRED-RELEASED"
  (declare (type present p) (type (unsigned-byte 64) handle))
  (when (/= handle 0)
    (host-mtlp-release handle)
    (setf (pr-retired-released p) (+ (pr-retired-released p) 1)))
  nil)

(defun present-retire-object (p handle)
  "retire a Metal object HANDLE from a cache: PRESENT-DESTROY-RETIRED releases it after the frames
   in flight -> 1 when queued, 0 on zero handle or allocation failure"
  (declare (type present p) (type (unsigned-byte 64) handle))
  (present-pipe-retire-push p handle))

(defun present-retire-image (p image)
  "retire a Metal texture image IMAGE from a cache: PRESENT-DESTROY-RETIRED frees it once the
   frames in flight are done -> 1 when queued, 0 when the retirement list is full"
  (declare (type present p) (type u32 image))
  (when (or (= image 0) (>= (pr-img-retired-count p) (present-retired-images)))
    (return-from present-retire-image 0))
  (setf (aref (pr-img-retired p) (pr-img-retired-count p)) image
        (pr-img-retired-count p) (+ (pr-img-retired-count p) 1))
  1)

(defun present-upload-addr (p at)
  "the GPU address of offset AT of the upload space"
  (declare (type present p) (type u32 at))
  (+ (present-upload-buffer-of p at) (present-upload-local p at)))

(defun present-sampler (p g u)
  "the MTLSamplerState of sampler unit U of G, cached -> its handle, 0 when it cannot be made"
  (declare (type present p) (type gfx g) (type u8 u))
  (let ((key (present-sampler-key g u)))
    (declare (type u64 key))
    (dotimes (i (+present-mtl-samplers+))
      (when (and (= (aref *present-mtl-smp-key* i) key) (/= (aref *present-mtl-smp-handle* i) 0))
        (return-from present-sampler (aref *present-mtl-smp-handle* i))))
    (let ((handle (mtl-emit-sampler *present-arena* (pr-device p) g u))
          (slot *present-mtl-smp-next*))
      (declare (type u64 handle) (type u32 slot))
      (mtla-reset *present-arena*)
      (unless (= handle 0)
        (unless (= (aref *present-mtl-smp-handle* slot) 0)
          (present-retire-object p (aref *present-mtl-smp-handle* slot)))
        (setf (aref *present-mtl-smp-key* slot) key
              (aref *present-mtl-smp-handle* slot) handle)
        (setq *present-mtl-smp-next* (mod (1+ slot) (+present-mtl-samplers+))))
      handle)))

(defun present-mtl-samplers-reset ()
  "release the cached samplers"
  (dotimes (i (+present-mtl-samplers+))
    (unless (= (aref *present-mtl-smp-handle* i) 0)
      (host-mtlp-release (aref *present-mtl-smp-handle* i)))
    (setf (aref *present-mtl-smp-key* i) 0 (aref *present-mtl-smp-handle* i) 0))
  (setq *present-mtl-smp-next* 0))

(defun present-destroy-retired (p)
  (declare (type present p))
  ;; HOST-MTLP-IMAGE-FREE waits for the last submitted frame, so the images need no generations
  (dotimes (i (pr-img-retired-count p))
    (host-mtlp-image-free (aref (pr-img-retired p) i))
    (setf (pr-images-released p) (+ (pr-images-released p) 1)))
  (setf (pr-img-retired-count p) 0)
  (present-drain-retire-queues-3 p (pr-in-flight p) present-release-retired)
  nil)

(defun present-close ()
  "End any active pass/frame, wait for the GPU, release Metal objects, and close the device"
  (setq *present-win-written* 0 *present-frag-sto-mask* 0)
  (let ((p *present*))
    (when (> (texrefusal-count (pr-refusal p)) (texrefusal-said (pr-refusal p)))
      (host-write-string "present: ")
      (host-write-udec (texrefusal-count (pr-refusal p)))
      (host-write-string " times a render target was not made for want of a Metal format")
      (host-newline))
    (when (= (pr-open p) 1)
      (present-end-pass p)
      (unless (= (pr-cb p) 0)
        (host-mtlp-frame-end 0))
      ;; UNVERIFIED on Apple Silicon HW: aligned teardown wait-site ID 4 with Vulkan/DX12.
      (maybe-prof-wait +pconc-wait-site-teardown+ (host-mtlp-wait))
      (dotimes (i (pr-pipe-count p))
        (let ((h (present-pipe-handle-at p i)))
          (declare (type u64 h))
          (unless (= h 0) (host-mtlp-release h))))
      (present-pipe-ht-reset p)
      (dotimes (k 3) (declare (ignore k)) (present-destroy-retired p))
      (present-close-tables p)
      (dotimes (i (pr-ds-count p))
        (host-mtlp-release (aref (pr-ds-handle p) i)))
      (dotimes (i (pr-target-count p))
        (unless (= (aref (pr-target-image p) i) 0)
          (host-mtlp-image-free (aref (pr-target-image p) i))))
      (unless (= (pr-pic-image p) 0)
        (host-mtlp-image-free (pr-pic-image p))
        (setf (pr-pic-image p) 0))
      (present-gpu-close p)
      (present-wpg-set-hw 0)
      (unless (= (pr-vs-fn p) 0) (host-mtlp-release (pr-vs-fn p)))
      (unless (= (pr-fs-fn p) 0) (host-mtlp-release (pr-fs-fn p)))
      (unless (= (pr-vs-lib p) 0) (host-mtlp-release (pr-vs-lib p)))
      (unless (= (pr-fs-lib p) 0) (host-mtlp-release (pr-fs-lib p)))
      (dotimes (i (present-clear-fs-slots))
        (unless (= (aref (pr-cfs-fn p) i) 0)
          (host-mtlp-release (aref (pr-cfs-fn p) i))
          (setf (aref (pr-cfs-fn p) i) 0))
        (unless (= (aref (pr-cfs-lib p) i) 0)
          (host-mtlp-release (aref (pr-cfs-lib p) i))
          (setf (aref (pr-cfs-lib p) i) 0)))
      (unless (= (pr-arg-table p) 0)
        (host-mtlp-release (pr-arg-table p))
        (setf (pr-arg-table p) 0))
      (unless (= (pr-arg-table-vs p) 0)
        (host-mtlp-release (pr-arg-table-vs p))
        (setf (pr-arg-table-vs p) 0))
      (present-mtl-null-reset)
      (present-mtl-samplers-reset)
      (host-mtlp-close)
      (present-targets-reset p)
      (rtcache-reset)
      (setf (pr-open p) 0 (pr-cb p) 0 (pr-enc p) 0))
    nil))

(defun present-poll ()
  (let ((p *present*))
    (when (and (= (pr-open p) 1) (= (pr-quit p) 0) (= (host-mtlp-poll) 1))
      (setf (pr-quit p) 1))
    (pr-quit p)))

(declaim (notinline present-gpu-open present-gpu-close))

(defun present-gpu-open (p)
  (declare (type present p) (ignorable p))
  nil)

(defun present-gpu-close (p)
  (declare (type present p) (ignorable p))
  nil)

(defun present-vic-multi-reset ()
  "Metal presenter stub: multi-slot VIC fallback to CPU."
  nil)

(defun present-vic-multi-has-bl-src-p ()
  "Metal presenter stub: no staged BL sources."
  0)

(defun present-vic-multi-add-slot (dx0 dy0 dw dh sx0 sy0 sw sh y-ea y-lim uv-ea uv-lim
                                   y-pitch uv-pitch src-bh vu mat-en msh blend alpha10 clo chi
                                   m00 m01 m02 m03 m10 m11 m12 m13 m20 m21 m22 m23)
  "Metal presenter stub: multi-slot VIC fallback to CPU."
  (declare (type u64 y-ea uv-ea)
           (type u32 dx0 dy0 dw dh sx0 sy0 sw sh y-lim uv-lim y-pitch uv-pitch src-bh vu
                 mat-en msh blend alpha10 clo chi
                 m00 m01 m02 m03 m10 m11 m12 m13 m20 m21 m22 m23)
           (ignorable dx0 dy0 dw dh sx0 sy0 sw sh y-ea y-lim uv-ea uv-lim y-pitch uv-pitch src-bh vu
                      mat-en msh blend alpha10 clo chi
                      m00 m01 m02 m03 m10 m11 m12 m13 m20 m21 m22 m23))
  0)

(defun present-gpu-vic-multi (p tx0 ty0 tx1 ty1 dst-y-ea dst-y-lim dst-uv-ea dst-uv-lim
                              dst-y-pitch dst-uv-pitch dst-bh flags bg0 bg1 bg2 bg3 preserve-dst)
  "Metal presenter stub: multi-slot VIC fallback to CPU."
  (declare (type present p) (type u64 dst-y-ea dst-uv-ea)
           (type u32 tx0 ty0 tx1 ty1 dst-y-lim dst-uv-lim dst-y-pitch dst-uv-pitch dst-bh flags
                 bg0 bg1 bg2 bg3 preserve-dst)
           (ignorable p tx0 ty0 tx1 ty1 dst-y-ea dst-y-lim dst-uv-ea dst-uv-lim
                      dst-y-pitch dst-uv-pitch dst-bh flags bg0 bg1 bg2 bg3 preserve-dst))
  0)

(defun present-nvdec-publish (p luma-ea luma-lim chroma-ea chroma-lim y-pitch uv-pitch bh ch)
  "Metal presenter stub: no GPU-staged NVDEC cache."
  (declare (type present p) (type u64 luma-ea chroma-ea)
           (type u32 luma-lim chroma-lim y-pitch uv-pitch bh ch)
           (ignorable p luma-ea luma-lim chroma-ea chroma-lim y-pitch uv-pitch bh ch))
  0)

(defun present-nvdec-invalidate-va (va bytes)
  "Metal presenter stub: no GPU-staged NVDEC cache."
  (declare (type u64 va bytes) (ignorable va bytes))
  0)

(defun present-nvdec-invalidate-ch (ch)
  "Metal presenter stub: no GPU-staged NVDEC cache."
  (declare (type u32 ch) (ignorable ch))
  nil)

;;; ---- frames, placement, render targets, and passes -----------------------------------------------

(defun present-frame (p)
  "Begin a Metal 4 command buffer if none is currently recording"
  (declare (type present p))
  (when (= (pr-cb p) 0)
    (let* ((inf (max 1 (pr-in-flight p)))
           (slice (ash (ash (floor (pr-upload-total p) inf) -8) 8))
           (base (* (pr-slot p) slice))
           (lim (if (= (pr-slot p) (1- inf)) (pr-upload-total p) (+ base slice))))
      (setf (pr-cb p) (maybe-prof-phase 0 (host-mtlp-frame-begin))
            (pr-enc p) 0
            (pr-pipeline p) 0
            (pr-depth-stencil p) 0
            (pr-depth-clip p) 0
            (pr-pass-open p) 0
            (pr-uploads p) (wrap 32 (+ (pr-uploads p) 1))
            (pr-upload-limit p) lim)
      (present-upload-chunk-at p base)
      (present-destroy-retired p)))
  (present-upload-room p (min (* 32 1024 1024) (floor (pr-upload-chunk p) 4)))
  nil)

(defun present-mode-apply (width height aspect-w aspect-h)
  (declare (type u32 width height aspect-w aspect-h))
  (let ((p *present*))
    (setf (pr-aspect-w p) aspect-w (pr-aspect-h p) aspect-h)
    (when (= (pr-open p) 1)
      (host-mtlp-video-mode width height)))
  nil)

(defun present-place (p)
  (declare (type present p))
  (let ((place (if (= (pr-aspect-w p) 0)
                   0
                   (let ((size (host-mtlp-surface-size)))
                     (present-fit-rect (ldb (byte 16 0) size) (ldb (byte 16 16) size)
                                       (pr-aspect-w p) (pr-aspect-h p))))))
    (declare (type u64 place))
    (unless (= place (pr-place p))
      (setf (pr-place p) place)
      (host-mtlp-show-rect (ldb (byte 16 0) place) (ldb (byte 16 16) place)
                           (ldb (byte 16 32) place) (ldb (byte 16 48) place))))
  nil)

(defun present-frame-end (p image)
  "End the open pass/command buffer and present IMAGE (0 for black)"
  (declare (type present p) (type u32 image))
  (present-frame p)
  (present-end-pass p)
  (present-place p)
  (maybe-prof-phase-void 2 (maybe-prof-finish-void 2 (host-mtlp-frame-end image)))
  (let ((inf (max 1 (pr-in-flight p))))
    (setf (pr-slot p) (mod (+ (pr-slot p) 1) inf)))
  (setf (pr-cb p) 0 (pr-enc p) 0 (pr-pipeline p) 0 (pr-depth-stencil p) 0 (pr-depth-clip p) 0
        (pr-frames p) (+ (pr-frames p) 1))
  (present-gsm-reset p)
  (frame-shown)
  (present-pipe-frame-roll p)
  (maybe-prof-cache-report p)
  (maybe-prof-present 0)
  (when (= (host-mtlp-poll) 1)
    (setf (pr-quit p) 1))
  nil)

(defun present-flush (p)
  (declare (type present p))
  (present-end-pass p)
  (unless (= (pr-cb p) 0)
    (maybe-prof-phase-void 2 (maybe-prof-finish-void 2 (host-mtlp-flush)))
    (let ((inf (max 1 (pr-in-flight p))))
      (setf (pr-slot p) (mod (+ (pr-slot p) 1) inf))))
  (setf (pr-cb p) 0 (pr-enc p) 0 (pr-pipeline p) 0 (pr-depth-stencil p) 0 (pr-depth-clip p) 0)
  (present-gsm-reset p)
  nil)

(defun present-end-pass (p)
  (declare (type present p))
  (when (= (pr-pass-open p) 1)
    (unless (= (pr-enc p) 0)
      (mtl-emit-end-rendering *present-arena* (pr-enc p)))
    (host-mtlp-pass-barrier)
    (setf (pr-pass-open p) 0 (pr-enc p) 0 (pr-pipeline p) 0 (pr-depth-stencil p) 0 (pr-depth-clip p) 0)
    (gsm-reset-pass (pr-draw-memo p) 0 0 1))
  nil)

(defun present-image-attach (image read)
  (declare (type u32 image) (type u1 read) (ignore read))
  (let ((p *present*))
    (when (and (/= image 0) (< image (present-max-images)))
      (setf (aref (pr-sampled p) image) 0)))
  nil)

(defun present-target (p address width height format)
  "Find or allocate a Metal render target for guest surface (ADDRESS, WIDTH, HEIGHT, FORMAT)"
  (declare (type present p) (type u64 address) (type u32 width height format))
  (let ((found (present-target-find p address width height format)))
    (declare (type u32 found))
    (unless (= found 0)
      (present-target-used p (pr-target-last p))
      (return-from present-target found)))
  (let ((mfmt (present-surface-mtl-format format)))
    (declare (type u32 mfmt))
    (when (= mfmt 0)
      (present-note-no-format p width height format "Metal")
      (return-from present-target 0))
    (present-end-pass p)
    ;; an evicted target can be in the frame that is being recorded, so it is freed after the frames in flight. With no
    ;; place in that list the new target is refused, and what draws to it is counted as skipped
    (when (and (>= (pr-target-count p) (present-targets)) (>= (pr-img-retired-count p) (present-retired-images)))
      (return-from present-target 0))
    (let ((image (host-mtlp-image width height mfmt)))
      (unless (= image 0)
        (present-retire-image p (present-target-store p address width height format image)))
      image)))

(defun present-ensure-color-target (p address width height guest-fmt layout pitch tile-mode span)
  "Ensure a colour render target exists in P and *RTCACHE* for (ADDRESS, WIDTH, HEIGHT, GUEST-FMT) -> image or 0."
  (declare (type present p) (type u64 address span) (type u32 width height guest-fmt layout pitch tile-mode))
  (when (or (= (pr-open p) 0) (= address 0) (= width 0) (= height 0)
            (> width 16384) (> height 16384) (= guest-fmt 0) (= span 0)
            (/= (present-surface-depth-p guest-fmt) 0))
    (return-from present-ensure-color-target 0))
  (let ((mfmt (present-surface-mtl-format guest-fmt)))
    (declare (type u32 mfmt))
    (when (= mfmt 0)
      (return-from present-ensure-color-target 0))
    (let ((img (present-target p address width height guest-fmt)))
      (declare (type u32 img))
      (when (= img 0)
        (return-from present-ensure-color-target 0))
      (let* ((rc *rtcache*)
             (slot (rtcache-slot-of img))
             (lay (wrap 8 layout))
             (tile (wrap 8 tile-mode)))
        (declare (type u32 slot) (type u8 lay tile))
        (if (and (< slot (+rtcache-entries+))
                 (= (aref (rtc-address rc) slot) address)
                 (= (aref (rtc-width rc) slot) width)
                 (= (aref (rtc-height rc) slot) height)
                 (= (aref (rtc-host-fmt rc) slot) mfmt))
            (rtcache-record slot img 0 address width height mfmt guest-fmt lay pitch tile span 0)
            (progn
              (when (< slot (+rtcache-entries+))
                (rtcache-clear-slot rc slot))
              (let ((pick (rtcache-pick-slot address)))
                (declare (type u32 pick))
                (rtcache-record pick img 1 address width height mfmt guest-fmt lay pitch tile span 0)))))
      img)))

(defun present-ensure-depth-target (p address width height guest-fmt layout pitch tile-mode span)
  "Ensure a depth render target exists in P and *RTCACHE* for (ADDRESS, WIDTH, HEIGHT, GUEST-FMT) -> image or 0."
  (declare (type present p) (type u64 address span) (type u32 width height guest-fmt layout pitch tile-mode))
  (when (or (= (pr-open p) 0) (= address 0) (= width 0) (= height 0)
            (> width 16384) (> height 16384) (= guest-fmt 0) (= span 0)
            (= (present-surface-depth-p guest-fmt) 0))
    (return-from present-ensure-depth-target 0))
  (let ((mfmt (present-surface-mtl-format guest-fmt)))
    (declare (type u32 mfmt))
    (when (= mfmt 0)
      (return-from present-ensure-depth-target 0))
    (let ((img (present-target p address width height guest-fmt)))
      (declare (type u32 img))
      (when (= img 0)
        (return-from present-ensure-depth-target 0))
      (let* ((rc *rtcache*)
             (slot (rtcache-slot-of img))
             (lay (wrap 8 layout))
             (tile (wrap 8 tile-mode)))
        (declare (type u32 slot) (type u8 lay tile))
        (if (and (< slot (+rtcache-entries+))
                 (= (aref (rtc-address rc) slot) address)
                 (= (aref (rtc-width rc) slot) width)
                 (= (aref (rtc-height rc) slot) height)
                 (= (aref (rtc-host-fmt rc) slot) mfmt))
            (rtcache-record slot img 0 address width height mfmt guest-fmt lay pitch tile span 1)
            (progn
              (when (< slot (+rtcache-entries+))
                (rtcache-clear-slot rc slot))
              (let ((pick (rtcache-pick-slot address)))
                (declare (type u32 pick))
                (rtcache-record pick img 1 address width height mfmt guest-fmt lay pitch tile span 1)))))
      img)))

(defmacro define-mtl-stencil-format ()
  `(defun present-mtl-stencil-format (format)
     "the stencil format of a pass and its pipelines whose depth format is the MTLPixelFormat FORMAT, 0 when it has none"
     (declare (type u32 format))
     (case format
       ,@(loop for f in isa.mtl::*mtl-pixel-format-defs*
               for value = (and (fourth f) (isa.mtl::mtl-find-value (first f) nil))
               when value collect (list value value))
       (otherwise 0))))
(define-mtl-stencil-format)

(declaim (type u8 *present-win-written*) (type u32 *present-frag-sto-mask*))
(defparameter *present-win-written* 0)
(defparameter *present-frag-sto-mask* 0)

(defun present-pass-with (p g clear)
  "Ensure a Metal 4 render pass is open for G's targets -> 1 or 0; CLEAR is MTL-EMIT-BEGIN-RENDERING's: 1 clears every
   attachment as the pass opens, 2 the depth attachment alone"
  (declare (type present p) (type gfx g) (type (unsigned-byte 2) clear))
  (let* ((pg *present-gfx*) (want (pr-want-color p))
         (n (min 4 (gfx-ref g color-target count)))
         (max-dim (max 1 (wrap 32 (isa.mtl:mtl-limit isa.mtl::max-texture-dimension2d))))
         (w (min (gfx-pass-right g) max-dim)) (h (min (gfx-pass-bottom g) max-dim))
         (depth 0) (any 0) (same (if (= clear 0) 1 0)))
    (declare (type u32 max-dim w h depth) (type u1 any same))
    (when (or (= w 0) (= h 0))
      (return-from present-pass-with 0))
    (dotimes (i 4)
      (setf (aref want i) 0)
      (when (< i n)
        (let ((address (gfx-ref g attachment i address)) (format (gfx-ref g color-target i format)))
          (unless (or (= address 0) (= format 0))
            (setf (aref want i) (present-target p address w h format))
            (unless (= (aref want i) 0) (setq any 1))))))
    (unless (or (= (gfx-ref g depth-attachment address) 0) (= (gfx-ref g depth-target format) 0))
      (setq depth (present-target p (gfx-ref g depth-attachment address) w h (gfx-ref g depth-target format)))
      (unless (= depth 0) (setq any 1)))
    (when (= any 0)
      (unless (and (= clear 0)
                   (or (/= (gfx-ref g stream-out enable) 0)
                       (/= *present-frag-sto-mask* 0)
                       (/= *present-win-written* 0)))
        (return-from present-pass-with 0))
      (setq n 0))
    (unless (and (= (pr-pass-open p) 1) (= (pr-pass-count p) n) (= (pr-pass-depth p) depth)
                 (= (pr-pass-width p) w) (= (pr-pass-height p) h))
      (setq same 0))
    (dotimes (i 4)
      (unless (= (aref want i) (aref (pr-pass-color p) i)) (setq same 0)))
    (when (and (= (pr-want-read p) 1) (= (pr-pass-read p) 0))
      (setq same 0))
    (when (= same 0)
      (present-end-pass p)
      (present-image-attach depth 0)
      (dotimes (i 4) (present-image-attach (aref want i) (if (= i 0) (pr-want-read p) 0)))
      (setf (pr-pass-read p) (pr-want-read p))
      (dotimes (i 8) (setf (gfx-ref pg attachment i read) 0))
      (setf (gfx-ref pg attachment 0 read) (pr-want-read p))
      (setf (gfx-ref pg color-target count) n
            (gfx-ref pg depth-attachment view) (host-mtlp-image-handle depth)
            (gfx-ref pg depth-target format) (if (= depth 0) 0 (present-surface-mtl-format (gfx-ref g depth-target format)))
            (gfx-ref pg depth-target stencil-format) (present-mtl-stencil-format (gfx-ref pg depth-target format))
            (gfx-ref pg depth-attachment stencil-view)
            (if (= (gfx-ref pg depth-target stencil-format) 0) 0 (gfx-ref pg depth-attachment view))
            (gfx-ref pg pass x) 0 (gfx-ref pg pass y) 0 (gfx-ref pg pass width) w (gfx-ref pg pass height) h
            (gfx-ref pg pass layers) 1
            (gfx-ref pg multisample samples) (max 1 (gfx-ref g multisample samples))
            (gfx-ref pg clear r) (gfx-ref g clear r) (gfx-ref pg clear g) (gfx-ref g clear g)
            (gfx-ref pg clear b) (gfx-ref g clear b) (gfx-ref pg clear a) (gfx-ref g clear a)
            (gfx-ref pg clear depth) (gfx-ref g clear depth) (gfx-ref pg clear stencil) (gfx-ref g clear stencil))
      (dotimes (i 4)
        (setf (gfx-ref pg attachment i view) (host-mtlp-image-handle (aref want i))
              (aref (pr-pass-color p) i) (aref want i)))
      (let ((enc (mtl-emit-begin-rendering *present-arena* (pr-cb p) pg clear)))
        (mtla-reset *present-arena*)
        (when (= enc 0)
          (return-from present-pass-with 0))
        (setf (pr-enc p) enc
              (pr-pass-open p) 1
              (pr-pass-count p) n
              (pr-pass-depth p) depth
              (pr-pass-width p) w
              (pr-pass-height p) h
              (pr-pipeline p) 0
              (pr-depth-stencil p) 0
              (pr-depth-clip p) 0
              (pr-scissor-set p) 0
              (pr-viewport-set p) 0
              (pr-raster-set p) 0
              (pr-fill-set p) 0
              (pr-stencil-ref-set p) 0
              (pr-blend-const-set p) 0
              (pr-bias-set p) 0)
        (present-dyn-hint-reset)))
    1))

(defun present-pass (p g)
  "Open or reuse the Metal 4 render pass for G -> 1 or 0"
  (declare (type present p) (type gfx g))
  (present-pass-with p g 0))

;;; ---- clears and pipelines ------------------------------------------------------------------------

(defun present-clear-vertex (at x y z r g b a)
  (declare (type u32 at) (type single-float x y z r g b a))
  (host-mtlp-put32 at (f32-bits x)) (host-mtlp-put32 (+ at 4) (f32-bits y))
  (host-mtlp-put32 (+ at 8) (f32-bits z)) (host-mtlp-put32 (+ at 12) (f32-bits 1.0))
  (host-mtlp-put32 (+ at 16) (f32-bits r)) (host-mtlp-put32 (+ at 20) (f32-bits g))
  (host-mtlp-put32 (+ at 24) (f32-bits b)) (host-mtlp-put32 (+ at 28) (f32-bits a))
  nil)

(defun present-clear-fs (p n)
  "Return the fragment MTLFunction for NCOLORS (1..4) colour outputs, building its AIR library on first use"
  (declare (type present p) (type u32 n))
  (when (<= n 1)
    (return-from present-clear-fs (pr-fs-fn p)))
  (let ((fn (aref (pr-cfs-fn p) n)))
    (declare (type u64 fn))
    (unless (= fn 0)
      (return-from present-clear-fs fn))
    (let ((lib (present-mtl-build-fs *present-arena* (pr-device p) n)))
      (mtla-reset *present-arena*)
      (when (= lib 0)
        (return-from present-clear-fs 0))
      (let ((f (host-mtlp-library-function lib "fs_main")))
        (when (= f 0)
          (host-mtlp-release lib)
          (return-from present-clear-fs 0))
        (setf (aref (pr-cfs-lib p) n) lib
              (aref (pr-cfs-fn p) n) f)
        f))))

(defun present-set-viewport (p a enc x y w h near far)
  "Set the encoder's viewport when it differs from the last one this pass -> 1 if emitted, 0 if skipped."
  (declare (type present p) (type mtl-arena a) (type u64 enc)
           (type single-float x y w h near far))
  (if (and (= (pr-viewport-set p) 1) (= x (pr-viewport-x p)) (= y (pr-viewport-y p))
           (= w (pr-viewport-w p)) (= h (pr-viewport-h p))
           (= near (pr-viewport-near p)) (= far (pr-viewport-far p)))
      0
      (progn
        (mtl-emit-viewport a enc x y w h near far)
        (setf (pr-viewport-x p) x (pr-viewport-y p) y (pr-viewport-w p) w (pr-viewport-h p) h
              (pr-viewport-near p) near (pr-viewport-far p) far (pr-viewport-set p) 1)
        1)))

(defun present-set-scissor (p a enc x y w h)
  "Set the encoder's scissor when it differs from the last one this pass -> 1 if emitted, 0 if skipped."
  (declare (type present p) (type mtl-arena a) (type u64 enc) (type u32 x y w h))
  (if (and (= (pr-scissor-set p) 1) (= x (pr-scissor-x p)) (= y (pr-scissor-y p))
           (= w (pr-scissor-w p)) (= h (pr-scissor-h p)))
      0
      (progn
        (mtl-emit-scissor a enc x y w h)
        (setf (pr-scissor-x p) x (pr-scissor-y p) y (pr-scissor-w p) w (pr-scissor-h p) h
              (pr-scissor-set p) 1)
        1)))

(defun present-set-raster (p a enc cull front)
  "Set the cull mode and front face when they differ from the last set this pass -> 1 if emitted, 0 if skipped."
  (declare (type present p) (type mtl-arena a) (type u64 enc) (type u8 cull front))
  (if (and (= (pr-raster-set p) 1) (= cull (pr-raster-cull p)) (= front (pr-raster-front p)))
      0
      (progn
        (mtl-emit-raster a enc cull front)
        (setf (pr-raster-cull p) cull (pr-raster-front p) front (pr-raster-set p) 1)
        1)))

(defun present-set-fill-mode (p a enc mode)
  "Set the fill mode when it differs from the last set this pass -> 1 if emitted, 0 if skipped."
  (declare (type present p) (type mtl-arena a) (type u64 enc) (type u8 mode))
  (if (and (= (pr-fill-set p) 1) (= mode (pr-fill-mode p)))
      0
      (progn
        (mtl-emit-fill-mode a enc mode)
        (setf (pr-fill-mode p) mode (pr-fill-set p) 1)
        1)))

(defun present-set-stencil-reference (p a enc r0 r1)
  "Set the stencil reference values when they differ from the last set this pass -> 1 if emitted, 0 if skipped."
  (declare (type present p) (type mtl-arena a) (type u64 enc) (type u32 r0 r1))
  (if (and (= (pr-stencil-ref-set p) 1) (= r0 (pr-stencil-ref-0 p)) (= r1 (pr-stencil-ref-1 p)))
      0
      (progn
        (mtl-emit-stencil-reference a enc r0 r1)
        (setf (pr-stencil-ref-0 p) r0 (pr-stencil-ref-1 p) r1 (pr-stencil-ref-set p) 1)
        1)))

(defun present-set-blend-constants (p a enc r g b al)
  "Set the blend constants when they differ from the last set this pass -> 1 if emitted, 0 if skipped."
  (declare (type present p) (type mtl-arena a) (type u64 enc) (type single-float r g b al))
  (let ((bc (pr-blend-const p)))
    (if (and (= (pr-blend-const-set p) 1) (= r (aref bc 0)) (= g (aref bc 1))
             (= b (aref bc 2)) (= al (aref bc 3)))
        0
        (progn
          (mtl-emit-blend-constants a enc r g b al)
          (setf (aref bc 0) r (aref bc 1) g (aref bc 2) b (aref bc 3) al (pr-blend-const-set p) 1)
          1))))

(defun present-set-depth-bias (p a enc constant slope clamp)
  "Set the depth bias when it differs from the last set this pass -> 1 if emitted, 0 if skipped."
  (declare (type present p) (type mtl-arena a) (type u64 enc)
           (type single-float constant slope clamp))
  (if (and (= (pr-bias-set p) 1) (= constant (pr-bias-constant p))
           (= slope (pr-bias-slope p)) (= clamp (pr-bias-clamp p)))
      0
      (progn
        (mtl-emit-depth-bias a enc constant slope clamp)
        (setf (pr-bias-constant p) constant (pr-bias-slope p) slope
              (pr-bias-clamp p) clamp (pr-bias-set p) 1)
        1)))

(defun present-clear-depth-bias (p a enc)
  "Set the depth bias to none when this pass has one -> 1 if emitted, 0 if skipped."
  (declare (type present p) (type mtl-arena a) (type u64 enc))
  (if (= (pr-bias-set p) 0) 0 (present-set-depth-bias p a enc 0.0 0.0 0.0)))

(defun present-emit-dynamic-state (p a enc g)
  "Emit only the Metal dynamic states of G that differ from what is already set on ENC.
   Returns the 6-bit dirty-group bitmask (+PRESENT-DYN-*) and updates PR-DYN-* counters."
  (declare (type present p) (type mtl-arena a) (type u64 enc) (type gfx g))
  (let ((mask *present-dyn-hint*)
        (first-raster (if (= (pr-raster-set p) 0) 1 0))
        (dirty 0)
        (emitted 0))
    (declare (type u32 mask dirty emitted) (type u8 first-raster))
    (setq *present-dyn-hint* +present-dyn-all+)
    (when (and (> (gfx-ref g viewport count) 0)
               (or (= first-raster 1) (= (pr-viewport-set p) 0) (/= (logand mask +present-dyn-vp+) 0))
               (= (present-set-viewport p a enc
                                        (gfx-ref g viewport 0 x) (gfx-ref g viewport 0 y)
                                        (gfx-ref g viewport 0 width) (gfx-ref g viewport 0 height)
                                        ;; Metal has no z in [-w, w] (DEPTH-NEGATIVE-ONE): z in [0, w] to the upper half of
                                        ;; the range, as that convention puts it; z below 0 is clipped
                                        (if (= (gfx-ref g raster depth-negative-one) 1)
                                            (* 0.5 (+ (gfx-ref g viewport 0 min-depth) (gfx-ref g viewport 0 max-depth)))
                                            (gfx-ref g viewport 0 min-depth))
                                        (gfx-ref g viewport 0 max-depth))
                  1))
      (setq dirty (logior dirty +present-dyn-vp+) emitted (1+ emitted)))
    (when (and (> (gfx-ref g scissor count) 0)
               (or (= (pr-scissor-set p) 0) (/= (logand mask +present-dyn-sc+) 0))
               (= (present-set-scissor p a enc
                                       (gfx-ref g scissor 0 x) (gfx-ref g scissor 0 y)
                                       (gfx-ref g scissor 0 width) (gfx-ref g scissor 0 height))
                  1))
      (setq dirty (logior dirty +present-dyn-sc+) emitted (1+ emitted)))
    (when (or (= (pr-raster-set p) 0) (= (pr-fill-set p) 0) (/= (logand mask +present-dyn-raster+) 0))
      (let ((r-em (present-set-raster p a enc (gfx-ref g raster cull-mode) (gfx-ref g raster front-face)))
            (f-em (present-set-fill-mode p a enc (gfx-ref g raster polygon-mode-front))))
        (declare (type u32 r-em f-em))
        (when (or (= r-em 1) (= f-em 1))
          (setq dirty (logior dirty +present-dyn-raster+) emitted (1+ emitted)))))
    (when (or (= first-raster 1) (/= (logand mask (logior +present-dyn-depth+ +present-dyn-raster+)) 0))
      (let ((d-em 0)
            (clamp (- 1 (gfx-ref g raster depth-clip))))
        (declare (type u32 d-em) (type u8 clamp))
        (unless (= clamp (pr-depth-clip p))
          (mtl-emit-depth-clip a enc clamp)
          (setf (pr-depth-clip p) clamp)
          (setq d-em 1))
        ;; an encoder's bias stays set for the draws after: one without it sets it to none
        (when (= (if (= (gfx-ref g depth-bias enable) 1)
                     (present-set-depth-bias p a enc (gfx-ref g depth-bias constant)
                                             (gfx-ref g depth-bias slope) (gfx-ref g depth-bias clamp))
                     (present-clear-depth-bias p a enc))
                 1)
          (setq d-em 1))
        (when (= d-em 1)
          (setq dirty (logior dirty +present-dyn-depth+) emitted (1+ emitted)))))
    (when (and (or (= (pr-stencil-ref-set p) 0) (/= (logand mask +present-dyn-stencil+) 0))
               (= (present-set-stencil-reference p a enc (gfx-ref g stencil-face 0 reference)
                                                 (gfx-ref g stencil-face 1 reference))
                  1))
      (setq dirty (logior dirty +present-dyn-stencil+) emitted (1+ emitted)))
    (when (and (or (= (pr-blend-const-set p) 0) (/= (logand mask +present-dyn-blend+) 0))
               (= (present-set-blend-constants p a enc (gfx-ref g blend-constant r) (gfx-ref g blend-constant g)
                                               (gfx-ref g blend-constant b) (gfx-ref g blend-constant a))
                  1))
      (setq dirty (logior dirty +present-dyn-blend+) emitted (1+ emitted)))
    (setf (pr-dyn-draws p) (+ (pr-dyn-draws p) 1)
          (pr-dyn-emitted p) (+ (pr-dyn-emitted p) emitted)
          (pr-dyn-skipped p) (+ (pr-dyn-skipped p) (- 6 emitted)))
    dirty))

(defun present-texture-upload-band (i level-gva level-bytes lrows bl lwb bh lpitch fmt-bh w h texel-bytes offset watch-seen)
  "Upload only the dirty Y-row band of texcache entry I's 2D texture via TEXCACHE-DIRTY-ROW-BAND and
   HOST-MTLP-UPLOAD-TEXTURE -> (values y0 band-h). Returns (values 0 0) when the dirty range does not overlap.
   Callers must invoke TEXCACHE-WMEM-PREPARE-UPLOAD BEFORE reading/staging guest RAM into OFFSET and pass the
   returned pre-read WATCH-SEEN token here so wmem-watch remains linearizable and OFFSET matches [dlo, dhi)."
  (declare (type u32 i lrows lwb bh lpitch fmt-bh w h texel-bytes offset)
           (type u64 level-gva level-bytes watch-seen)
           (type u8 bl))
  (let* ((image (texcache-image i))
         (dlo (texcache-dirty-lo i))
         (dhi (texcache-dirty-hi i)))
    (declare (type u32 image) (type u64 dlo dhi))
    (when (= image 0)
      (return-from present-texture-upload-band (values 0 0)))
    (multiple-value-bind (row0 row1)
        (if (< dlo dhi)
            (texcache-dirty-row-band dlo dhi level-gva level-bytes lrows bl lwb bh lpitch)
            (values 0 lrows))
      (declare (type u32 row0 row1))
      (when (>= row0 row1)
        (texcache-uploaded i)
        (texcache-clear-dirty i)
        (texcache-set-watch-seen i watch-seen)
        (return-from present-texture-upload-band (values 0 0)))
      (let* ((y0 (* row0 fmt-bh))
             (band-h (min (- h y0) (* (- row1 row0) fmt-bh))))
        (declare (type u32 y0 band-h))
        (when (> band-h 0)
          (host-mtlp-upload-texture image 0 y0 w band-h offset texel-bytes)
          (maybe-prof-upload (wrap 64 (* (the u64 w) band-h texel-bytes))))
        (texcache-uploaded i)
        (texcache-clear-dirty i)
        (texcache-set-watch-seen i watch-seen)
        (values y0 band-h)))))

(defun present-clear-typed-fs (p att kind)
  "The one-output clear MTLFunction of colour attachment ATT and value KIND, built on first use; 0 for none"
  (declare (type present p) (type u32 att kind))
  (let* ((k (+ 5 (* 3 att) kind))
         (fn (aref (pr-cfs-fn p) k)))
    (declare (type u32 k) (type u64 fn))
    (unless (= fn 0)
      (return-from present-clear-typed-fs fn))
    (let ((lib (present-mtl-build-clear-fs *present-arena* (pr-device p) att kind)))
      (mtla-reset *present-arena*)
      (when (= lib 0)
        (return-from present-clear-typed-fs 0))
      (let ((f (host-mtlp-library-function lib "fs_main")))
        (when (= f 0)
          (host-mtlp-release lib)
          (return-from present-clear-typed-fs 0))
        (setf (aref (pr-cfs-lib p) k) lib
              (aref (pr-cfs-fn p) k) f)
        f))))

(defun present-clear-draw (p g att mask depth smask fs x y w h)
  "Draw a clear quad using FS: colour attachment ATT's channels of write mask MASK, the depth when DEPTH is 1, the
   stencil bits of SMASK"
  (declare (type present p) (type gfx g) (type u8 att smask) (type u4 mask) (type u1 depth) (type u64 fs)
           (type u32 x y w h))
  (let* ((cg *present-clear-gfx*) (a *present-arena*) (enc (pr-enc p))
         (pw (float (pr-pass-width p) 1.0)) (ph (float (pr-pass-height p) 1.0))
         (x0 (- (/ (* 2.0 (float x 1.0)) pw) 1.0)) (x1 (- (/ (* 2.0 (float (+ x w) 1.0)) pw) 1.0))
         (y0 (- 1.0 (/ (* 2.0 (float y 1.0)) ph))) (y1 (- 1.0 (/ (* 2.0 (float (+ y h) 1.0)) ph)))
         (code (present-surface-mtl-format (gfx-ref g color-target att format)))
         (kind (present-mtl-surface-kind code))
         (r (present-clear-number g code kind 0)) (gr (present-clear-number g code kind 1))
         (b (present-clear-number g code kind 2)) (al (present-clear-number g code kind 3))
         (z (if (= depth 1) (max 0.0 (min 1.0 (gfx-ref g clear depth))) 0.0)) (sref (gfx-ref g clear stencil))
         (vfmt (mtl-value MTLVertexFormatFloat4)))
    (present-copy-gfx cg g)
    (dotimes (i 8)
      (setf (gfx-ref cg color-target i format)
            (if (and (< i 4) (/= (aref (pr-pass-color p) i) 0))
                (present-surface-mtl-format (gfx-ref g color-target i format))
                0)
            (gfx-ref cg blend i enable) 0
            (gfx-ref cg blend i write-enable) 1
            (gfx-ref cg blend i write-mask) (if (= i att) mask 0)))
    (setf (gfx-ref cg color-target count) (gfx-ref *present-gfx* color-target count)
          (gfx-ref cg depth-target format)
          (if (= (pr-pass-depth p) 0) 0 (present-surface-mtl-format (gfx-ref g depth-target format)))
          (gfx-ref cg depth-target stencil-format) (present-mtl-stencil-format (gfx-ref cg depth-target format))
          (gfx-ref cg depth-attachment stencil-view) (gfx-ref cg depth-target stencil-format)
          (gfx-ref cg program (gfx-code shade-stage vertex) identity) (pr-vs-fn p)
          (gfx-ref cg program (gfx-code shade-stage fragment) identity) fs
          (gfx-ref cg primitive topology) (gfx-code topology triangle-list) (gfx-ref cg primitive restart) 0
          (gfx-ref cg vertex-binding count) 1 (gfx-ref cg vertex-binding 0 stride) 32
          (gfx-ref cg vertex-binding 0 input-rate) (gfx-code input-rate vertex) (gfx-ref cg vertex-binding 0 divisor) 1
          (gfx-ref cg raster discard) 0 (gfx-ref cg raster cull-mode) (gfx-code cull-mode none)
          (gfx-ref cg raster polygon-mode-front) (gfx-code polygon-mode fill)
          (gfx-ref cg raster polygon-mode-back) (gfx-code polygon-mode fill)
          (gfx-ref cg depth test) depth (gfx-ref cg depth write) depth (gfx-ref cg depth bounds-test) 0
          (gfx-ref cg depth compare) (gfx-code compare-op always)
          (gfx-ref cg stencil test) (if (= smask 0) 0 1) (gfx-ref cg alpha-test enable) 0 (gfx-ref cg logic-op enable) 0
          (gfx-ref cg multisample samples) 1 (gfx-ref cg multisample alpha-to-coverage) 0
          (gfx-ref cg viewport count) 1 (gfx-ref cg scissor count) 1)
    (dotimes (i 2)
      (setf (gfx-ref cg stencil-face i compare) (gfx-code compare-op always)
            (gfx-ref cg stencil-face i fail-op) (gfx-code stencil-op replace)
            (gfx-ref cg stencil-face i depth-fail-op) (gfx-code stencil-op replace)
            (gfx-ref cg stencil-face i pass-op) (gfx-code stencil-op replace)
            (gfx-ref cg stencil-face i compare-mask) #xFF (gfx-ref cg stencil-face i write-mask) smask))
    (dotimes (i 16)
      (setf (gfx-ref cg vertex-attribute i enable) 0))
    (setf (gfx-ref cg vertex-attribute 0 enable) 1 (gfx-ref cg vertex-attribute 0 binding) 0
          (gfx-ref cg vertex-attribute 0 format) vfmt (gfx-ref cg vertex-attribute 0 offset) 0
          (gfx-ref cg vertex-attribute 1 enable) 1 (gfx-ref cg vertex-attribute 1 binding) 0
          (gfx-ref cg vertex-attribute 1 format) vfmt (gfx-ref cg vertex-attribute 1 offset) 16)
    (let ((pipeline (present-pipeline p cg))
          (ds (present-depth-stencil p cg))
          (at (present-align p)))
      ;; shortcut: the value crosses as a float; a 32-bit channel past 2^24 is skipped until a game needs it
      (when (or (= pipeline 0) (= ds 0) (> (+ at (* 6 32)) (pr-upload-size p)) (present-clear-inexact-p g code kind mask))
        (setf (pr-skipped p) (+ (pr-skipped p) 1))
        (return-from present-clear-draw nil))
      (present-clear-vertex at x0 y0 z r gr b al) (present-clear-vertex (+ at 32) x1 y0 z r gr b al)
      (present-clear-vertex (+ at 64) x1 y1 z r gr b al) (present-clear-vertex (+ at 96) x0 y0 z r gr b al)
      (present-clear-vertex (+ at 128) x1 y1 z r gr b al) (present-clear-vertex (+ at 160) x0 y1 z r gr b al)
      (setf (pr-upload p) (+ at (* 6 32)))
      (unless (= pipeline (pr-pipeline p))
        (mtl-emit-bind-pipeline a enc pipeline)
        (setf (pr-pipeline p) pipeline))
      (unless (= ds (pr-depth-stencil p))
        (mtl-emit-bind-depth-stencil a enc ds)
        (setf (pr-depth-stencil p) ds))
      (present-set-viewport p a enc 0.0 0.0 pw ph 0.0 1.0)
      (present-set-scissor p a enc x y w h)
      (present-set-raster p a enc (gfx-code cull-mode none) (gfx-code front-face counter-clockwise))
      (present-set-fill-mode p a enc (gfx-code polygon-mode fill))
      (present-clear-depth-bias p a enc)
      (present-set-stencil-reference p a enc sref sref)
      (present-set-blend-constants p a enc 0.0 0.0 0.0 0.0)
      (mtl-emit-vertex-buffer a (pr-arg-table-vs p) 0 (+ (pr-upload-buffer p) at) 32)
      (isa.mtl::host-mtl-4-render-command-encoder-set-argument-table-at-stages
       enc (pr-arg-table-vs p) (mtl-value MTLRenderStageVertex))
      (isa.mtl::host-mtl-4-render-command-encoder-set-argument-table-at-stages
       enc (pr-arg-table p) (mtl-value MTLRenderStageFragment))
      (mtl-emit-draw a enc (gfx-code topology triangle-list) 0 6 1 0)
      ;; Keep the pass viewport across clears. First-raster rechecks the guest viewport even without a hint.
      (setf (pr-scissor-set p) 0 (pr-raster-set p) 0
            (pr-fill-set p) 0 (pr-stencil-ref-set p) 0 (pr-blend-const-set p) 0
            (pr-bias-set p) 0)
      (present-dyn-hint-reset)
      (mtla-reset a)
      (setf (pr-clears p) (+ (pr-clears p) 1))))
  nil)

(defun present-clear-masked (p g att mask x y w h)
  "Clear colour attachment ATT in rectangle X Y W H with write mask MASK (bits R G B A)"
  (declare (type present p) (type gfx g) (type u8 att) (type u4 mask) (type u32 x y w h))
  (when (= mask 0)
    (setf (pr-skipped p) (+ (pr-skipped p) 1))
    (return-from present-clear-masked nil))
  (let* ((n (max 1 (min 4 (gfx-ref *present-gfx* color-target count))))
         (fs (if (= (present-integer-pass-p g) 0)
                 (present-clear-fs p n)
                 (present-clear-typed-fs p att (present-mtl-surface-kind
                                                (present-surface-mtl-format (gfx-ref g color-target att format)))))))
    (when (= fs 0)
      (setf (pr-skipped p) (+ (pr-skipped p) 1))
      (return-from present-clear-masked nil))
    (present-clear-draw p g att mask 0 0 fs x y w h))
  nil)

(defun present-mtl-clears-all-p (p g)
  "is G's clear of every target its pass has, whole: what a pass's load action does"
  (declare (type present p) (type gfx g) (ignorable p))
  (let ((aspects (gfx-ref g clear aspects)) (pw (gfx-pass-right g)) (ph (gfx-pass-bottom g)) (colours 0)
        (depth (if (or (= (gfx-ref g depth-attachment address) 0) (= (gfx-ref g depth-target format) 0)) 0 1)))
    (declare (type u32 colours) (type u1 depth))
    (dotimes (i (min 4 (gfx-ref g color-target count)))
      (unless (or (= (gfx-ref g attachment i address) 0) (= (gfx-ref g color-target i format) 0))
        (setq colours (1+ colours))))
    (and (> pw 0) (> ph 0) (= (gfx-ref g clear layer) 0) (= (gfx-ref g clear x) 0) (= (gfx-ref g clear y) 0)
         (>= (gfx-ref g clear width) pw) (>= (gfx-ref g clear height) ph)
         (if (= colours 0)
             (not (logbitp 0 aspects))
             (and (= colours 1) (logbitp 0 aspects) (= (gfx-ref g clear write-mask) #xF)))
         (or (= depth 0)
             (and (logbitp 1 aspects)
                  (or (= (present-mtl-stencil-format (present-surface-mtl-format (gfx-ref g depth-target format))) 0)
                      (and (logbitp 2 aspects) (= (gfx-ref g clear stencil-mask) #xFF))))))))

(defun present-mtl-target-drop-unattached (p image)
  "Drop unattached cached render target IMAGE from P's target table and retire it."
  (declare (type present p) (type u32 image))
  (when (= image 0) (return-from present-mtl-target-drop-unattached nil))
  (dotimes (k 4)
    (when (= (aref (pr-pass-color p) k) image)
      (return-from present-mtl-target-drop-unattached nil)))
  (when (= (pr-pass-depth p) image)
    (return-from present-mtl-target-drop-unattached nil))
  (let ((i 0))
    (declare (type u32 i))
    (loop
      (when (>= i (pr-target-count p)) (return))
      (if (/= (aref (pr-target-image p) i) image)
          (setq i (1+ i))
          (progn
            (when (= (present-retire-image p image) 1)
              (when (< image (present-max-images)) (setf (aref (pr-sampled p) image) 0))
              (present-target-table-drop-slot p i))
            (return)))))
  nil)

(defun present-mtl-rt-snap-gen (rt attached-p)
  "Canonical feedback/crop snapshot generation for Metal RT reads via core:rtcache-snap-gen (UNVERIFIED on Apple Silicon HW)."
  (declare (type u32 rt))
  (rtcache-snap-gen rt attached-p))

(defun present-mtl-evict-covered (p g img)
  "Evict unattached cached RTs provably overwritten by cleared single-slice RT IMG and retire them."
  (declare (type present p) (type gfx g) (type u32 img))
  (let* ((slot (rtcache-slot-of img))
         (bpp (if (< slot (+rtcache-entries+))
                  (let ((gfmt (aref (rtc-guest-fmt *rtcache*) slot))
                        (dp (aref (rtc-depth-p *rtcache*) slot)))
                    (declare (type u32 gfmt) (type u8 dp))
                    (if (= dp 1) (mtl-format-host-bytes gfmt :depth) (mtl-format-host-bytes gfmt :color)))
                  0))
         (n (rtcache-evict-covered g img 0 bpp)))
    (declare (type u32 slot bpp n))
    (when (> n 0)
      (present-tmemo-invalidate)
      (dotimes (k (min n 512))
        (present-mtl-target-drop-unattached p (aref *rtcache-evict-imgs* k)))))
  nil)

(defun present-clear (p g)
  "Clear event of abstract state G using MTLLoadActionClear when opening a full pass, else a clear quad. A load action's
   colour is one float colour for all targets: integer ones are drawn, in a pass whose depth the load action clears"
  (declare (type present p) (type gfx g))
  (present-frame p)
  (let ((aspects (gfx-ref g clear aspects))
        (att (gfx-ref g clear attachment)))
    (declare (type u32 aspects))
    (when (and (= (pr-pass-open p) 0) (present-mtl-clears-all-p p g))
      (let ((integers (present-integer-pass-p g)))
        (when (= (present-pass-with p g (if (= integers 0) 1 2)) 0)
          (setf (pr-skipped p) (+ (pr-skipped p) 1))
          (return-from present-clear nil))
        (when (= (max 1 (gfx-ref g pass layers)) 1)
          (let ((pw (pr-pass-width p)) (ph (pr-pass-height p)))
            (declare (type u32 pw ph))
            (when (and (= integers 0) (logbitp 0 aspects) (< att 4) (/= (aref (pr-pass-color p) (logand att 3)) 0))
              (let ((cimg (aref (pr-pass-color p) (logand att 3))))
                (declare (type u32 cimg))
                (multiple-value-bind (rw rh) (rtcache-dims cimg)
                  (declare (type u32 rw rh))
                  (when (= (rtcache-full-color-clear-p g 0 0 pw ph rw rh) 1)
                    (present-mtl-evict-covered p g cimg)))))
            (when (/= (pr-pass-depth p) 0)
              (let ((dimg (pr-pass-depth p)))
                (declare (type u32 dimg))
                (multiple-value-bind (rw rh) (rtcache-dims dimg)
                  (declare (type u32 rw rh))
                  (when (= (rtcache-full-depth-clear-p g aspects
                                                       (if (/= (gfx-ref *present-gfx* depth-target stencil-format) 0) 1 0)
                                                       0 0 pw ph rw rh) 1)
                    (present-mtl-evict-covered p g dimg)))))))
        (when (= integers 0)
          (setf (pr-clears p) (+ (pr-clears p) 1))
          (return-from present-clear nil))
        (setq aspects (logand aspects 1))))
    (when (= (present-pass p g) 0)
      (setf (pr-skipped p) (+ (pr-skipped p) 1))
      (return-from present-clear nil))
    ;; what the pass has: the colour attachment, depth, stencil
    (when (and (logbitp 0 aspects) (or (>= att 4) (= (aref (pr-pass-color p) (logand att 3)) 0)))
      (setq aspects (logand aspects 6)))
    (when (= (pr-pass-depth p) 0) (setq aspects (logand aspects 1)))
    (when (or (= (gfx-ref *present-gfx* depth-target stencil-format) 0) (= (gfx-ref g clear stencil-mask) 0))
      (setq aspects (logand aspects 3)))
    (let* ((x (min (max (gfx-ref g clear x) 0) (pr-pass-width p)))
           (y (min (max (gfx-ref g clear y) 0) (pr-pass-height p)))
           (w (min (gfx-ref g clear width) (- (pr-pass-width p) x)))
           (h (min (gfx-ref g clear height) (- (pr-pass-height p) y))))
      (cond ((or (= aspects 0) (= w 0) (= h 0) (/= (gfx-ref g clear layer) 0))
             (setf (pr-skipped p) (+ (pr-skipped p) 1)))
            ((= aspects 1)
             (present-clear-masked p g att (gfx-ref g clear write-mask) x y w h)
             (when (and (= (max 1 (gfx-ref g pass layers)) 1) (< att 4) (/= (aref (pr-pass-color p) (logand att 3)) 0))
               (let ((cimg (aref (pr-pass-color p) (logand att 3))))
                 (declare (type u32 cimg))
                 (multiple-value-bind (rw rh) (rtcache-dims cimg)
                   (declare (type u32 rw rh))
                   (when (= (rtcache-full-color-clear-p g x y w h rw rh) 1)
                     (present-mtl-evict-covered p g cimg))))))
            (t
             (let* ((a (logand att 3))
                    (fs (if (= (present-integer-pass-p g) 0)
                            (present-clear-fs p (max 1 (min 4 (gfx-ref *present-gfx* color-target count))))
                            (present-clear-typed-fs p a (present-mtl-surface-kind
                                                         (present-surface-mtl-format (gfx-ref g color-target a format)))))))
               (if (= fs 0)
                   (setf (pr-skipped p) (+ (pr-skipped p) 1))
                   (progn
                     (present-clear-draw p g a (if (logbitp 0 aspects) (gfx-ref g clear write-mask) 0)
                                         (if (logbitp 1 aspects) 1 0)
                                         (if (logbitp 2 aspects) (gfx-ref g clear stencil-mask) 0) fs x y w h)
                     (when (= (max 1 (gfx-ref g pass layers)) 1)
                       (when (and (logbitp 0 aspects) (/= (aref (pr-pass-color p) a) 0))
                         (let ((cimg (aref (pr-pass-color p) a)))
                           (declare (type u32 cimg))
                           (multiple-value-bind (rw rh) (rtcache-dims cimg)
                             (declare (type u32 rw rh))
                             (when (= (rtcache-full-color-clear-p g x y w h rw rh) 1)
                               (present-mtl-evict-covered p g cimg)))))
                       (when (/= (pr-pass-depth p) 0)
                         (let ((dimg (pr-pass-depth p)))
                           (declare (type u32 dimg))
                           (multiple-value-bind (rw rh) (rtcache-dims dimg)
                             (declare (type u32 rw rh))
                             (when (= (rtcache-full-depth-clear-p g aspects
                                                                  (if (/= (gfx-ref *present-gfx* depth-target stencil-format) 0) 1 0)
                                                                  x y w h rw rh) 1)
                               (present-mtl-evict-covered p g dimg)))))))))))))
  nil)

(defun present-pipeline (p gfx)
  "Find or create a cached MTLRenderPipelineState for GFX -> handle or 0"
  (declare (type present p) (type gfx gfx))
  ;; Metal lacks Geometry Shaders and post-tessellation factor pipelines (including fixed tess-level-outer/inner
  ;; passthrough via core:grv-tess-passthrough-key) are not wired yet; refuse cleanly (UNVERIFIED on Apple Silicon HW).
  (when (or (= (gfx-ref gfx primitive topology) (gfx-code topology patch-list))
            (/= (gfx-ref gfx program (gfx-code shade-stage tess-control) identity) 0)
            (/= (gfx-ref gfx program (gfx-code shade-stage tess-eval) identity) 0)
            (/= (gfx-ref gfx program (gfx-code shade-stage geometry) identity) 0))
    (return-from present-pipeline 0))
  (let* ((key (present-pipeline-key gfx))
         (cached (present-pipeline-find p key)))
    (declare (type u64 key cached))
    (unless (= cached 0)
      (return-from present-pipeline cached))
    (unless (present-pipeline-room-p p)
      (return-from present-pipeline 0))
    (present-with-pipe-create (p handle)
        (mtl-emit-render-pipeline *present-arena* (pr-device p) gfx)
      (mtla-reset *present-arena*)
      (unless (= handle 0)
        (present-pipeline-store p key handle))
      handle)))

(defun present-depth-stencil (p gfx)
  "Find or create a cached MTLDepthStencilState for GFX -> handle or 0"
  (declare (type present p) (type gfx gfx))
  (let ((key (present-depth-stencil-key gfx)))
    (declare (type u64 key))
    (dotimes (i (pr-ds-count p))
      (when (= (aref (pr-ds-key p) i) key)
        (return-from present-depth-stencil (aref (pr-ds-handle p) i))))
    (let ((handle (mtl-emit-depth-stencil *present-arena* (pr-device p) gfx)))
      (mtla-reset *present-arena*)
      (unless (= handle 0)
        (let ((slot (if (< (pr-ds-count p) (present-ds-states))
                        (prog1 (pr-ds-count p) (setf (pr-ds-count p) (+ (pr-ds-count p) 1)))
                        (let* ((s (pr-ds-next p))
                               (old (aref (pr-ds-handle p) s)))
                          (declare (type u32 s) (type u64 old))
                          (setf (pr-ds-next p) (mod (1+ s) (present-ds-states)))
                          (unless (= old 0)
                            (present-pipe-retire-push p old))
                          s))))
          (setf (aref (pr-ds-key p) slot) key
                (aref (pr-ds-handle p) slot) handle)))
      handle)))

(defun present-draw (p g vcount icount firstv base-inst indexed idx-count ibuf ilen itype base-v)
  "Bind Metal pipeline, depth-stencil, dynamic state, vertex buffers, and issue a draw -> 1 or 0"
  (declare (type present p) (type gfx g)
           (type u32 vcount icount firstv base-inst idx-count)
           (type u64 ibuf ilen) (type u8 indexed itype) (type s32 base-v))
  (present-frame p)
  (when (= (present-pass p g) 0)
    (present-skip p 1)
    (maybe-prof-dispatch-skip 1)
    (return-from present-draw 0))
  (let ((cg *present-clear-gfx*)
        (a *present-arena*)
        (enc (pr-enc p)))
    (present-copy-gfx cg g)
    (dotimes (i 8)
      (setf (gfx-ref cg color-target i format)
            (if (and (< i 4) (/= (aref (pr-pass-color p) i) 0))
                (present-surface-mtl-format (gfx-ref g color-target i format))
                0)))
    (setf (gfx-ref cg color-target count) (gfx-ref *present-gfx* color-target count)
          (gfx-ref cg depth-target format)
          (if (= (pr-pass-depth p) 0) 0 (present-surface-mtl-format (gfx-ref g depth-target format)))
          (gfx-ref cg depth-target stencil-format) (present-mtl-stencil-format (gfx-ref cg depth-target format))
          (gfx-ref cg depth-attachment stencil-view) (gfx-ref cg depth-target stencil-format))
    ;; a guest's vertex formats as Metal reads them; one with no Metal vertex format, or whose bytes would need a
    ;; transform, refuses the draw (reason 3), as the Vulkan presenter's present-draw-state does
    (dotimes (i 16)
      (when (= (gfx-ref g vertex-attribute i enable) 1)
        (let* ((code (gfx-ref g vertex-attribute i format))
               (v (mtl-vertex-format-of (mtl-format-of code :vertex))))
          (declare (type u32 code v))
          (when (or (= v 0)
                    (/= (mtl-format-transform code :vertex) 0))
            (present-skip p 3)
            (maybe-prof-dispatch-skip 3)
            (return-from present-draw 0))
          (setf (gfx-ref cg vertex-attribute i format) v))))
    (let ((vs-in (gfx-ref cg program (gfx-code shade-stage vertex) identity)))
      (declare (type u64 vs-in))
      (when (= vs-in 0)
        (setf (gfx-ref cg program (gfx-code shade-stage vertex) identity) (pr-vs-fn p)))
      (when (and (= (gfx-ref cg program (gfx-code shade-stage fragment) identity) 0)
                 (or (= vs-in 0) (= vs-in (pr-vs-fn p))))
        (setf (gfx-ref cg program (gfx-code shade-stage fragment) identity) (pr-fs-fn p))))
    (let ((pipeline (present-pipeline p cg))
          (ds (present-depth-stencil p cg)))
      (when (or (= pipeline 0) (= ds 0))
        (present-skip p 4)
        (maybe-prof-dispatch-skip 4)
        (return-from present-draw 0))
      (unless (= pipeline (pr-pipeline p))
        (mtl-emit-bind-pipeline a enc pipeline)
        (setf (pr-pipeline p) pipeline))
      (unless (= ds (pr-depth-stencil p))
        (mtl-emit-bind-depth-stencil a enc ds)
        (setf (pr-depth-stencil p) ds))
      (present-emit-dynamic-state p a enc g)
      (dotimes (b (min 16 (gfx-ref g vertex-binding count)))
        (let ((addr (gfx-ref g vertex-buffer b buffer)))
          (unless (= addr 0)
            (mtl-emit-vertex-buffer a (pr-arg-table p) b addr (gfx-ref g vertex-binding b stride))
            (mtl-emit-vertex-buffer a (pr-arg-table-vs p) b addr (gfx-ref g vertex-binding b stride)))))
      (let ((databuf (pr-data-buffer p)))
        (when (/= databuf 0)
          (mtl-emit-argument-buffer a (pr-arg-table p) isa.air::+air-data-buffer-slot+ databuf)
          (mtl-emit-argument-buffer a (pr-arg-table-vs p) isa.air::+air-data-buffer-slot+ databuf)))
      (let ((texmask (pr-tex-mask p))
            (views (pr-tex-views p))
            (smps (pr-tex-samplers p)))
        (when (/= (logand texmask #xFFFF) 0)
          (mtl-emit-argument-table-entries a (pr-arg-table p) (logand texmask #xFFFF) views smps))
        ;; Remap VS texture units (Maxwell 28..31, RSX 16..19) to slots 0..3 within Metal's 16-sampler limit.
        (dotimes (u 4)
          (let ((src (cond ((logbitp (+ 28 u) texmask) (+ 28 u))
                           ((logbitp (+ 16 u) texmask) (+ 16 u))
                           (t 32))))
            (declare (type u32 src))
            (when (< src 32)
              (isa.mtl::host-mtl-4-argument-table-set-texture-at-index
               (pr-arg-table-vs p) (isa.mtl::host-mtl-resource-gpu-id (aref views src)) u)
              (isa.mtl::host-mtl-4-argument-table-set-sampler-state-at-index
               (pr-arg-table-vs p) (isa.mtl::host-mtl-resource-gpu-id (aref smps src)) u)))))
      (isa.mtl::host-mtl-4-render-command-encoder-set-argument-table-at-stages
       enc (pr-arg-table-vs p) (mtl-value MTLRenderStageVertex))
      (isa.mtl::host-mtl-4-render-command-encoder-set-argument-table-at-stages
       enc (pr-arg-table p) (mtl-value MTLRenderStageFragment))
      (if (= indexed 0)
          (mtl-emit-draw a enc (gfx-ref g primitive topology) firstv vcount icount base-inst)
          (mtl-emit-draw-indexed a enc (gfx-ref g primitive topology) idx-count itype
                                 ibuf ilen icount base-v base-inst))
      (mtla-reset a)
      (setf (pr-draws p) (+ (pr-draws p) 1)
            (pr-tex-mask p) 0)
      (maybe-prof-dispatch)
      1)))

;;; ---- compute ------------------------------------------------------------------------------------

(define-storage-input :upload)

(defun present-dispatch-address (p pipeline table addr tex0 tex1 buffer-slot gx gy gz)
  "PIPELINE over the grid GX x GY x GZ threadgroups, whose buffer at device address ADDR is bound at
   BUFFER-SLOT and the texture handles TEX0 and TEX1 when they are not 0 -> nil"
  (declare (type present p) (type u64 pipeline table addr tex0 tex1)
           (type u32 buffer-slot gx gy gz))
  (host-mtlp-compute-begin pipeline table)
  (host-mtlp-compute-address table buffer-slot addr)
  (when (/= tex0 0) (host-mtlp-compute-texture table isa.air::+air-dispatch-tex0-slot+ tex0))
  (when (/= tex1 0) (host-mtlp-compute-texture table isa.air::+air-dispatch-tex1-slot+ tex1))
  (host-mtlp-compute-dispatch gx gy gz)
  (maybe-prof-dispatch)
  (host-mtlp-compute-end)
  (host-mtlp-pass-barrier)
  nil)

(defun present-dispatch (p pipeline table at tex0 tex1 buffer-slot gx gy gz)
  "PIPELINE over the grid GX x GY x GZ threadgroups, whose upload-buffer block at AT is bound at
   BUFFER-SLOT by its device address and the texture handles TEX0 and TEX1 when they are not 0. The
   rasteriser's and a guest kernel's compute run, as the resolute's compute encoder takes it -> nil"
  (declare (type present p) (type u64 pipeline table tex0 tex1)
           (type u32 at buffer-slot gx gy gz))
  (let ((addr (+ (present-storage-input-buffer p at) (present-storage-input-local p at))))
    (declare (type u64 addr))
    (present-dispatch-address p pipeline table addr tex0 tex1 buffer-slot gx gy gz))
  nil)

(defun present-compute-dispatch (p pipeline table data-at gx gy gz tx ty tz &optional (win-written 0))
  "Dispatch Metal 4 compute PIPELINE over (GX, GY, GZ) threadgroups of size (TX, TY, TZ) with DATA-AT at slot 0 -> 1/0."
  (declare (type present p) (type u64 pipeline table) (type u32 data-at gx gy gz tx ty tz win-written))
  (when (or (= (pr-open p) 0) (= pipeline 0) (= gx 0) (= gy 0) (= gz 0) (= tx 0) (= ty 0) (= tz 0))
    (return-from present-compute-dispatch 0))
  (present-frame p)
  (present-end-pass p)
  (let ((addr (+ (present-storage-input-buffer p data-at) (present-storage-input-local p data-at))))
    (declare (type u64 addr))
    (host-mtlp-compute-begin pipeline table)
    (host-mtlp-compute-address table 0 addr)
    (host-mtlp-compute-dispatch-tg gx gy gz tx ty tz)
    (maybe-prof-dispatch)
    (host-mtlp-compute-end)
    (host-mtlp-pass-barrier)
    (gfx-win-wb-note-dispatch (if (/= win-written 0) 1 0))
    1))

(defun present-compute-dispatch-indirect (p cs-handle arg-src arg-off cb-mask cb-addrs cb-sizes va-limit
                                          has-ssbo has-tex &optional (win-written 0) (sto-mask 0) (sto-written 0))
  "Stub for GPU-native compute indirect dispatch on Metal (falls back cleanly to 0)."
  (declare (type present p) (type u64 cs-handle arg-off va-limit)
           (type u32 arg-src cb-mask has-ssbo has-tex win-written sto-mask sto-written)
           (type (simple-array (unsigned-byte 64) (8)) cb-addrs)
           (type (simple-array (unsigned-byte 32) (8)) cb-sizes)
           (ignore p cs-handle arg-src arg-off cb-mask cb-addrs cb-sizes va-limit
                   has-ssbo has-tex win-written sto-mask sto-written))
  0)

(defun present-dispatch-indirect (p gfx cs-handle cb-mask cb-addrs cb-sizes va-limit has-ssbo has-tex
                                  &optional (win-written 0) (sto-mask 0) (sto-written 0))
  "Stub for core:gfx DISPATCH-INDIRECT on Metal (falls back cleanly to 0)."
  (declare (type present p) (type core:gfx gfx) (type u64 cs-handle va-limit)
           (type u32 cb-mask has-ssbo has-tex win-written sto-mask sto-written)
           (type (simple-array (unsigned-byte 64) (8)) cb-addrs)
           (type (simple-array (unsigned-byte 32) (8)) cb-sizes)
           (ignore p gfx cs-handle cb-mask cb-addrs cb-sizes va-limit
                   has-ssbo has-tex win-written sto-mask sto-written))
  0)

(defun present-write-gpu-semaphore (p addr lo hi four-words fallback-ts)
  "Stub for async GPU semaphore/timestamp write on Metal (falls back cleanly to 0)."
  (declare (type present p) (type u64 addr fallback-ts) (type u32 lo hi four-words)
           (ignore p addr lo hi four-words fallback-ts))
  0)

(defun present-copy-image-rect (p g)
  "Execute the active core:gfx COPY-IMAGE op on Metal via host-mtlp-blit-image-rect -> 1 if recorded, 0 to fall back."
  (declare (type present p) (type core:gfx g))
  (when (= (pr-open p) 0) (return-from present-copy-image-rect 0))
  (present-frame p)
  (present-end-pass p)
  (let ((flags (logior (if (= (gfx-ref g copy-image filter) (gfx-code filter linear)) 1 0)
                       (ash (logand (gfx-ref g copy-image flip-h) 1) 1)
                       (ash (logand (gfx-ref g copy-image flip-v) 1) 2))))
    (declare (type u8 flags))
    (host-mtlp-blit-image-rect (gfx-ref g copy-image dst-image) (gfx-ref g copy-image src-image)
                               (gfx-ref g copy-image dst-x) (gfx-ref g copy-image dst-y)
                               (gfx-ref g copy-image dst-w) (gfx-ref g copy-image dst-h)
                               (gfx-ref g copy-image src-x) (gfx-ref g copy-image src-y)
                               (gfx-ref g copy-image src-w) (gfx-ref g copy-image src-h)
                               (gfx-ref g copy-image dst-layer) (gfx-ref g copy-image src-layer)
                               flags)))

(defun present-mtl-detile-copy (p image level layer x y z w h d offset row-pitch slice-bytes)
  "Copy detiled linear rows from Metal upload/compute buffer into IMAGE (UNVERIFIED on Apple hardware) -> 1/0."
  (declare (type present p) (type u32 image level layer x y z w h d offset row-pitch slice-bytes))
  (when (= (pr-open p) 0) (return-from present-mtl-detile-copy 0))
  (present-frame p)
  (present-end-pass p)
  (host-mtlp-detile-copy image level layer x y z w h d offset row-pitch slice-bytes))

(defun present-mtl-texdec-dispatch (p pipeline table data-at gx gy image level layer x y z w h d dst-off row-pitch slice-bytes)
  "Dispatch Metal grvair texdec compute shader and copy decoded texels into IMAGE (UNVERIFIED on Apple hardware) -> 1/0."
  (declare (type present p) (type u64 pipeline table)
           (type u32 data-at gx gy image level layer x y z w h d dst-off row-pitch slice-bytes))
  (when (or (= (pr-open p) 0) (= pipeline 0) (= gx 0) (= gy 0))
    (return-from present-mtl-texdec-dispatch 0))
  (when (= (present-compute-dispatch p pipeline table data-at gx gy 1 64 1 1 0) 0)
    (return-from present-mtl-texdec-dispatch 0))
  (present-mtl-detile-copy p image level layer x y z w h d dst-off row-pitch slice-bytes))

(defun present-draw-indirect (p enc primitive-type indexed itype ibuf ilen indirect-addr draw-count stride)
  "Symmetric Metal 4 indirect draw hook (UNVERIFIED on Apple hardware) -> 1/0."
  (declare (type present p) (type u64 enc primitive-type itype ibuf ilen indirect-addr)
           (type u8 indexed) (type u32 draw-count stride))
  (when (or (= (pr-open p) 0) (= enc 0) (= indirect-addr 0) (/= (logand indirect-addr 3) 0))
    (return-from present-draw-indirect 0))
  (when (= draw-count 0)
    (return-from present-draw-indirect 1))
  (let ((step (cond
                ((> stride 0) stride)
                ((= indexed 0) 16)
                (t 20))))
    (declare (type u32 step))
    (when (or (< step (if (= indexed 0) 16 20)) (/= (logand step 3) 0))
      (return-from present-draw-indirect 0))
    (dotimes (d draw-count)
      (let ((addr (+ indirect-addr (* (wrap 64 d) step))))
        (declare (type u64 addr))
        (if (= indexed 0)
            (host-mtl-4-render-command-encoder-draw-primitives-indirect enc primitive-type addr)
            (host-mtl-4-render-command-encoder-draw-indexed-primitives-indirect enc primitive-type itype ibuf ilen addr))))
    (setf (pr-draws p) (+ (pr-draws p) draw-count))
    1))

(defun present-mtl-set-predication (p buffer offset invert)
  "Symmetric Metal conditional rendering / predication hook (UNVERIFIED on Apple hardware) -> 1/0."
  (declare (type present p) (type u64 buffer offset) (type u32 invert)
           (ignore p buffer offset invert))
  0)

(defun present-mtl-copy-buffer (p dst-off src-off bytes)
  "Symmetric Metal GPU-to-GPU linear buffer copy hook (UNVERIFIED on Apple hardware) -> 1/0."
  (declare (type present p) (type u32 dst-off src-off bytes)
           (ignore p dst-off src-off bytes))
  0)

(defun present-wb-to-wmem (wb-off ea bytes)
  (declare (type u32 wb-off bytes) (type u64 ea) (ignore wb-off ea bytes))
  nil)

;;; ---- CPU-drawn pictures --------------------------------------------------------------------------

(defun present-picture (width height)
  "Begin a frame showing a WIDTH x HEIGHT RGBA picture -> 1, or 0 if closed/empty/too large"
  (declare (type u32 width height))
  (let ((p *present*))
    (when (= (pr-open p) 0)
      (return-from present-picture 0))
    (present-frame p)
    (when (or (= width 0) (= height 0) (> (+ (pr-upload p) (* 4 width height)) (pr-upload-size p)))
      (return-from present-picture 0))
    (present-end-pass p)
    (when (or (= (pr-pic-image p) 0) (/= (pr-pic-width p) width) (/= (pr-pic-height p) height))
      (unless (= (pr-pic-image p) 0)
        (host-mtlp-image-free (pr-pic-image p)))
      (setf (pr-pic-image p) (host-mtlp-texture width height 1 1 1 (mtl-value MTLPixelFormatRGBA8Unorm) 0)
            (pr-pic-width p) width (pr-pic-height p) height))
    (when (= (pr-pic-image p) 0)
      (return-from present-picture 0))
    1))

(defmacro present-picture-put (i rgba)
  "Write pixel I of the current picture (R in low byte, A in top byte)"
  `(host-mtlp-put32 (+ (pr-upload *present*) (* 4 ,i)) ,rgba))

(defun present-picture-guest (ea)
  "Copy the current picture's packed RGBA bytes from guest memory at EA"
  (declare (type u32 ea))
  (let ((p *present*))
    (host-mtlp-put-guest (pr-upload p) ea (* 4 (pr-pic-width p) (pr-pic-height p)) 0))
  nil)

(defun present-show ()
  "Upload the current picture into its Metal texture and end the frame showing it"
  (let* ((p *present*)
         (off (pr-upload p))
         (bytes (* 4 (pr-pic-width p) (pr-pic-height p))))
    (setf (pr-upload p) (+ off bytes))
    (host-mtlp-texture-copy (pr-pic-image p) 0 0 (pr-pic-width p) (pr-pic-height p) 1
                            (* 4 (pr-pic-width p)) off)
    (present-frame-end p (pr-pic-image p)))
  nil)

(defun present-show-target (p address width height &optional (flip-v 0))
  "Show a cached colour image of the requested extent. A miss presents black and returns 0."
  (declare (type present p) (type u64 address) (type u32 width height flip-v))
  (when (= (pr-open p) 0) (return-from present-show-target 0))
  (let ((image 0))
    (declare (type u32 image))
    (unless (= address 0)
      (do-present-ht-probe (i (pr-target-ht p) (present-target-hash-bucket address)
                            (present-target-ht-cap) (present-target-ht-mask) (present-targets)
                            :on-step (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1)))
        (when (and (= address (aref (pr-target-address p) i))
                   (= width (aref (pr-target-width p) i)) (= height (aref (pr-target-height p) i))
                   (/= (aref (pr-target-image p) i) 0)
                   (= (present-surface-depth-p (aref (pr-target-format p) i)) 0))
          (setq image (aref (pr-target-image p) i))
          (return))))
    (host-mtlp-set-flip-v flip-v)
    (present-frame-end p image)
    (if (/= image 0) 1 0)))

(defun present-patch-cb-from-indirect (p cb-addr cb-off arg-is-wb arg-off indexed)
  "Stub on Metal: GPU CB0 indirect base-vertex/base-instance patch not implemented -> 0."
  (declare (type present p) (type u64 cb-addr) (type u32 cb-off arg-is-wb arg-off indexed)
           (ignore p cb-addr cb-off arg-is-wb arg-off indexed))
  0)

(defun present-show-black ()
  (let ((p *present*))
    (when (= (pr-open p) 1)
      (present-end-pass p)
      (present-frame p)
      (present-frame-end p 0)))
  nil)

(defun present-shot (path)
  "0 on success, -1 if presenter is not open, -2 if dump failed"
  (declare (type string path))
  (if (= (pr-open *present*) 1)
      (if (= (host-mtlp-dump path) 0) 0 -2)
      -1))

(defun present-mesh-supported ()
  "Metal mesh shader presenter hook (stub: returns 0 until Metal 3 MTLMeshRenderPipelineDescriptor is wired)."
  (declare (values u32))
  0)

(defun present-mesh-pipeline (as-ptr as-len ms-ptr ms-len ps-ptr ps-len rt-fmt ds-fmt flags)
  "Metal mesh pipeline stub -> 0."
  (declare (type u64 as-ptr ms-ptr ps-ptr) (type u32 as-len ms-len ps-len rt-fmt ds-fmt flags) (values u64))
  (declare (ignore as-ptr as-len ms-ptr ms-len ps-ptr ps-len rt-fmt ds-fmt flags))
  0)

(defun present-mesh-pipeline-free (pso)
  "Metal mesh pipeline free stub."
  (declare (type u64 pso))
  (declare (ignore pso))
  nil)

(defun present-draw-mesh-tasks (p pso gx gy gz)
  "Metal mesh dispatch stub -> 0."
  (declare (type present p) (type u64 pso) (type u32 gx gy gz) (values u32))
  (declare (ignore p pso gx gy gz))
  0)

(defun present-mtl-null-reset ()
  "No-op until Metal present.m supports typed texture views for null texture fallbacks (UNVERIFIED on Apple Silicon HW)."
  nil)

(defun present-mtl-null-unit (p u dim arrayed shadow num-kind)
  "Refuse null texture fallback on Metal (returns 7) until present.m supports typed texture views and zero-initialized null samplers (UNVERIFIED on Apple Silicon HW)."
  (declare (type present p) (type u32 u) (type u8 dim arrayed shadow num-kind)
           (ignore p u dim arrayed shadow num-kind))
  7)

(defparameter *present-mtl-rt-3d-comp-refused* 0)
(declaim (type u8 *present-mtl-rt-3d-comp-refused*))

(defun present-mtl-rt-3d-comp-plan (iv gfx base host-fmt w h d levels bw bh bpb bl-bh bl-bd total-bytes look-gen compat0 compat1)
  "Refuse compressed 3D texture slice composition on Metal until a Metal block-texel slice copy path exists (UNVERIFIED on Apple Silicon HW)."
  (declare (type (unsigned-byte 32) iv host-fmt w h d levels bw bh bpb bl-bh bl-bd compat0 compat1)
           (type gfx gfx)
           (type (unsigned-byte 64) base total-bytes look-gen)
           (ignore iv gfx base host-fmt w h d levels bw bh bpb bl-bh bl-bd total-bytes look-gen compat0 compat1))
  (when (= *present-mtl-rt-3d-comp-refused* 0)
    (setq *present-mtl-rt-3d-comp-refused* 1)
    (host-mtlp-say "present/mtl: compressed 3D RT slice composition refused (no Metal block-texel slice copy path, UNVERIFIED)"))
  (values 0 0 0))
