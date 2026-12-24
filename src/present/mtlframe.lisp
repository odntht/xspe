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

(defun present-clear-inexact-p (code values)
  "true when a channel that the 32-bit integer format CODE holds is past 2^24, where a float is not exact;
   narrower formats saturate, as the console's do"
  (declare (type u32 code) (type (simple-array single-float (4)) values))
  (let ((n (cond ((or (= code (mtl-value MTLPixelFormatR32Uint)) (= code (mtl-value MTLPixelFormatR32Sint))) 1)
                 ((or (= code (mtl-value MTLPixelFormatRG32Uint)) (= code (mtl-value MTLPixelFormatRG32Sint))) 2)
                 ((or (= code (mtl-value MTLPixelFormatRGBA32Uint)) (= code (mtl-value MTLPixelFormatRGBA32Sint))) 4)
                 (t 0))))
    (dotimes (i n)
      (when (> (abs (aref values i)) 16777216.0)
        (return-from present-clear-inexact-p t)))
    nil))

(defun present-integer-pass-p (g)
  "1 when a colour target of G holds integers"
  (declare (type gfx g))
  (dotimes (i (min 4 (gfx-ref g color-target count)))
    (unless (= (present-mtl-surface-kind (present-surface-mtl-format (gfx-ref g color-target i format))) 0)
      (return-from present-integer-pass-p 1)))
  0)

(defun present-clear-number (value kind)
  "the clear register VALUE of a target of integer KIND, as the number it holds"
  (declare (type single-float value) (type u32 kind))
  (let ((bits (f32-bits value)))
    (cond ((= kind 1) (float bits 1.0))
          ((= kind 2) (float (sext 32 bits) 1.0))
          (t value))))

(defun present-surface-mtl-format (code)
  "the MTLPixelFormat of surface format CODE (guest format or direct MTLPixelFormat), 0 for none"
  (declare (type u32 code))
  (let ((c (mtl-format-of code :color)))
    (if (/= c 0)
        c
        (let ((d (mtl-format-of code :depth)))
          (if (/= d 0)
              d
              (if (= (present-mtl-host-surface-p code) 1) code 0))))))

;;; ---- opening, closing, and polling ---------------------------------------------------------------

(defun present-reset (p)
  (declare (type present p))
  (present-reset-common p)
  (setf (pr-device p) 0 (pr-queue p) 0 (pr-residency-set p) 0 (pr-arg-table p) 0
        (pr-arg-table-vs p) 0
        (pr-enc p) 0 (pr-vs-lib p) 0 (pr-fs-lib p) 0 (pr-vs-fn p) 0 (pr-fs-fn p) 0
        (pr-vs-len p) 0 (pr-fs-len p) 0 (pr-ds-count p) 0 (pr-ds-next p) 0
        (pr-depth-stencil p) 0 (pr-depth-clip p) 0 (pr-pipe-retired-2-count p) 0
        (pr-retired-released p) 0 (pr-img-retired-count p) 0 (pr-images-released p) 0)
  (dotimes (i 5)
    (setf (aref (pr-cfs-lib p) i) 0 (aref (pr-cfs-fn p) i) 0))
  (setf (pr-tex-mask p) 0)
  (dotimes (i 20)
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
   in flight -> 1 when queued, 0 when the retirement ring is full"
  (declare (type present p) (type (unsigned-byte 64) handle))
  (when (or (= handle 0) (>= (pr-pipe-retired-count p) (present-pipelines)))
    (return-from present-retire-object 0))
  (setf (aref (pr-pipe-retired p) (pr-pipe-retired-count p)) handle
        (pr-pipe-retired-count p) (+ (pr-pipe-retired-count p) 1))
  1)

(defun present-retire-image (p image)
  "retire a Metal texture image IMAGE from a cache: PRESENT-DESTROY-RETIRED frees it once the
   frames in flight are done -> 1 when queued, 0 when the retirement list is full"
  (declare (type present p) (type u32 image))
  (when (or (= image 0) (>= (pr-img-retired-count p) (present-retired-images)))
    (return-from present-retire-image 0))
  (setf (aref (pr-img-retired p) (pr-img-retired-count p)) image
        (pr-img-retired-count p) (+ (pr-img-retired-count p) 1))
  1)

(defun present-destroy-retired (p)
  (declare (type present p))
  ;; HOST-MTLP-IMAGE-FREE waits for the last submitted frame, so the images need no generations
  (dotimes (i (pr-img-retired-count p))
    (host-mtlp-image-free (aref (pr-img-retired p) i))
    (setf (pr-images-released p) (+ (pr-images-released p) 1)))
  (setf (pr-img-retired-count p) 0)
  (cond ((>= (pr-in-flight p) 3)
         (dotimes (i (pr-pipe-retired-2-count p))
           (present-release-retired p (aref (pr-pipe-retired-2 p) i)))
         (dotimes (i (pr-pipe-retired-prev-count p))
           (setf (aref (pr-pipe-retired-2 p) i) (aref (pr-pipe-retired-prev p) i)))
         (setf (pr-pipe-retired-2-count p) (pr-pipe-retired-prev-count p))
         (dotimes (i (pr-pipe-retired-count p))
           (setf (aref (pr-pipe-retired-prev p) i) (aref (pr-pipe-retired p) i)))
         (setf (pr-pipe-retired-prev-count p) (pr-pipe-retired-count p)
               (pr-pipe-retired-count p) 0))
        ((= (pr-in-flight p) 2)
         (dotimes (i (pr-pipe-retired-prev-count p))
           (present-release-retired p (aref (pr-pipe-retired-prev p) i)))
         (dotimes (i (pr-pipe-retired-count p))
           (setf (aref (pr-pipe-retired-prev p) i) (aref (pr-pipe-retired p) i)))
         (setf (pr-pipe-retired-prev-count p) (pr-pipe-retired-count p)
               (pr-pipe-retired-count p) 0))
        (t
         (dotimes (i (pr-pipe-retired-count p))
           (present-release-retired p (aref (pr-pipe-retired p) i)))
         (setf (pr-pipe-retired-count p) 0)))
  nil)

;;; BY HAND (docs/plan.md, "Presenters"): the profiling macros. Wanted: one set in src/core/gfx/common.lisp.
(defmacro maybe-prof-wait (caller &optional (form nil form-p))
  (let ((en (and (find-package :lib) (find-symbol "*PROF-ENABLED*" :lib)))
        (fn (and (find-package :lib) (find-symbol "PROF-RECORD-WAIT" :lib))))
    (cond
      ((and en fn form-p)
       `(if (/= ,en 0)
            (let ((prof-t0 (host-dev-now-ns)))
              (declare (type u64 prof-t0))
              ,form
              (let ((prof-t1 (host-dev-now-ns)))
                (declare (type u64 prof-t1))
                (,fn (logand ,caller 15) (if (>= prof-t1 prof-t0) (- prof-t1 prof-t0) 0))))
            ,form))
      ((and en fn)
       `(when (/= ,en 0)
          (,fn (logand ,caller 15) 0)))
      (form-p form)
      (t nil))))

(defun present-close ()
  "End any active pass/frame, wait for the GPU, release Metal objects, and close the device"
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
      (maybe-prof-wait 2 (host-mtlp-wait))
      (dotimes (i (pr-pipe-count p))
        (host-mtlp-release (aref (pr-pipe-handle p) i)))
      (dotimes (k 3) (declare (ignore k)) (present-destroy-retired p))
      (dotimes (i (pr-ds-count p))
        (host-mtlp-release (aref (pr-ds-handle p) i)))
      (dotimes (i (pr-target-count p))
        (unless (= (aref (pr-target-image p) i) 0)
          (host-mtlp-image-free (aref (pr-target-image p) i))))
      (unless (= (pr-pic-image p) 0)
        (host-mtlp-image-free (pr-pic-image p))
        (setf (pr-pic-image p) 0))
      (present-gpu-close p)
      (unless (= (pr-vs-fn p) 0) (host-mtlp-release (pr-vs-fn p)))
      (unless (= (pr-fs-fn p) 0) (host-mtlp-release (pr-fs-fn p)))
      (unless (= (pr-vs-lib p) 0) (host-mtlp-release (pr-vs-lib p)))
      (unless (= (pr-fs-lib p) 0) (host-mtlp-release (pr-fs-lib p)))
      (dotimes (i 5)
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

;;; ---- frames, placement, render targets, and passes -----------------------------------------------

(defmacro maybe-prof-phase (phase-id &body body)
  (let ((wp (and (find-package :lib) (find-symbol "WITH-PROF-PHASE" :lib))))
    (if wp
        `(,wp ((logand ,phase-id 15)) ,@body)
        `(progn ,@body))))

(defmacro maybe-prof-phase-void (phase-id &body body)
  (let ((wp (and (find-package :lib) (find-symbol "WITH-PROF-PHASE-VOID" :lib))))
    (if wp
        `(,wp ((logand ,phase-id 15)) ,@body)
        `(progn ,@body nil))))

(defun present-frame (p)
  "Begin a Metal 4 command buffer if none is currently recording"
  (declare (type present p))
  (when (= (pr-cb p) 0)
    (let* ((inf (max 1 (pr-in-flight p)))
           (slice (ash (ash (floor (pr-upload-total p) inf) -8) 8))
           (base (* (pr-slot p) slice))
           (lim (if (= (pr-slot p) (- inf 1)) (pr-upload-total p) (+ base slice))))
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

(defun present-video-mode (width height aspect-w aspect-h)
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

(defmacro maybe-prof-present (now-ns)
  (let ((in (and (find-package :lib) (find-symbol "*PROF-INITED*" :lib)))
        (en (and (find-package :lib) (find-symbol "*PROF-ENABLED*" :lib)))
        (fn (and (find-package :lib) (find-symbol "PROF-PRESENT" :lib))))
    (if (and in en fn)
        `(when (or (= ,in 0) (/= ,en 0))
           (,fn ,now-ns))
        (if (and en fn)
            `(when (/= ,en 0)
               (,fn ,now-ns))
            nil))))

(defmacro maybe-prof-finish-void (site form)
  (let ((en (and (find-package :lib) (find-symbol "*PROF-ENABLED*" :lib)))
        (fn (and (find-package :lib) (find-symbol "PROF-RECORD-FINISH" :lib))))
    (if (and en fn)
        `(if (/= ,en 0)
             (let ((prof-t0 (host-dev-now-ns)))
               (declare (type u64 prof-t0))
               ,form
               (let ((prof-t1 (host-dev-now-ns)))
                 (declare (type u64 prof-t1))
                 (,fn ,site (if (>= prof-t1 prof-t0) (- prof-t1 prof-t0) 0))))
             ,form)
        form)))

(defmacro maybe-prof-upload (bytes)
  (let ((en (and (find-package :lib) (find-symbol "*PROF-ENABLED*" :lib)))
        (fn (and (find-package :lib) (find-symbol "PROF-RECORD-UPLOAD" :lib))))
    (if (and en fn)
        `(when (/= ,en 0)
           (,fn ,bytes))
        nil)))

(defmacro maybe-prof-dispatch ()
  (let ((en (and (find-package :lib) (find-symbol "*PROF-ENABLED*" :lib)))
        (fn (and (find-package :lib) (find-symbol "PROF-RECORD-DISPATCH" :lib))))
    (if (and en fn)
        `(when (/= ,en 0)
           (,fn 1 1 0))
        nil)))

(defmacro maybe-prof-dispatch-skip (reason)
  (let ((en (and (find-package :lib) (find-symbol "*PROF-ENABLED*" :lib)))
        (fn (and (find-package :lib) (find-symbol "PROF-RECORD-DISPATCH-SKIP" :lib))))
    (if (and en fn)
        `(when (/= ,en 0)
           (,fn (logand ,reason 7)))
        nil)))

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
  nil)

(defun present-end-pass (p)
  (declare (type present p))
  (when (= (pr-pass-open p) 1)
    (unless (= (pr-enc p) 0)
      (mtl-emit-end-rendering *present-arena* (pr-enc p)))
    (host-mtlp-pass-barrier)
    (setf (pr-pass-open p) 0 (pr-enc p) 0 (pr-pipeline p) 0 (pr-depth-stencil p) 0 (pr-depth-clip p) 0))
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
    (let ((image (host-mtlp-image width height mfmt)))
      (unless (= image 0)
        (let ((evicted (present-target-store p address width height format image)))
          (declare (type u32 evicted))
          (unless (= evicted 0)
            (host-mtlp-image-free evicted))))
      image)))

(defun present-pass-with (p g clear)
  "Ensure a Metal 4 render pass is open for G's targets (CLEAR=1 uses MTLLoadActionClear) -> 1 or 0"
  (declare (type present p) (type gfx g) (type u1 clear))
  (let* ((pg *present-gfx*) (want (pr-want-color p))
         (n (min 4 (gfx-ref g color-target count)))
         (w (gfx-ref g pass width)) (h (gfx-ref g pass height))
         (depth 0) (any 0) (same (if (= clear 1) 0 1)))
    (declare (type u32 depth) (type u1 any same))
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
      (return-from present-pass-with 0))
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
            (gfx-ref pg depth-target stencil-format) (if (= depth 0) 0 (present-surface-mtl-format
                                                                         (gfx-ref g depth-target stencil-format)))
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
              (pr-bias-set p) 0)))
    1))

(defun present-pass (p g)
  "Open or reuse the Metal 4 render pass for G -> 1 or 0"
  (declare (type present p) (type gfx g))
  (present-pass-with p g 0))

;;; ---- clears and pipelines ------------------------------------------------------------------------

(defun present-clear-vertex (at x y r g b a)
  (declare (type u32 at) (type single-float x y r g b a))
  (host-mtlp-put32 at (f32-bits x)) (host-mtlp-put32 (+ at 4) (f32-bits y))
  (host-mtlp-put32 (+ at 8) 0) (host-mtlp-put32 (+ at 12) (f32-bits 1.0))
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

(defun present-emit-dynamic-state (p a enc g)
  "Emit only the Metal dynamic states of G that differ from what is already set on ENC.
   Returns the 6-bit dirty-group bitmask (+PRESENT-DYN-*) and updates PR-DYN-* counters."
  (declare (type present p) (type mtl-arena a) (type u64 enc) (type gfx g))
  (let ((dirty 0) (emitted 0))
    (declare (type u32 dirty emitted))
    (when (and (> (gfx-ref g viewport count) 0)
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
      (setq dirty (logior dirty +present-dyn-vp+) emitted (+ emitted 1)))
    (when (and (> (gfx-ref g scissor count) 0)
               (= (present-set-scissor p a enc
                                       (gfx-ref g scissor 0 x) (gfx-ref g scissor 0 y)
                                       (gfx-ref g scissor 0 width) (gfx-ref g scissor 0 height))
                  1))
      (setq dirty (logior dirty +present-dyn-sc+) emitted (+ emitted 1)))
    (let ((r-em (present-set-raster p a enc (gfx-ref g raster cull-mode) (gfx-ref g raster front-face)))
          (f-em (present-set-fill-mode p a enc (gfx-ref g raster polygon-mode-front))))
      (declare (type u32 r-em f-em))
      (when (or (= r-em 1) (= f-em 1))
        (setq dirty (logior dirty +present-dyn-raster+) emitted (+ emitted 1))))
    (let ((d-em 0)
          (clamp (- 1 (gfx-ref g raster depth-clip))))
      (declare (type u32 d-em) (type u8 clamp))
      (unless (= clamp (pr-depth-clip p))
        (mtl-emit-depth-clip a enc clamp)
        (setf (pr-depth-clip p) clamp)
        (setq d-em 1))
      (when (and (= (gfx-ref g depth-bias enable) 1)
                 (= (present-set-depth-bias p a enc (gfx-ref g depth-bias constant)
                                            (gfx-ref g depth-bias slope) (gfx-ref g depth-bias clamp))
                    1))
        (setq d-em 1))
      (when (= d-em 1)
        (setq dirty (logior dirty +present-dyn-depth+) emitted (+ emitted 1))))
    (when (= (present-set-stencil-reference p a enc (gfx-ref g stencil-face 0 reference)
                                            (gfx-ref g stencil-face 1 reference))
             1)
      (setq dirty (logior dirty +present-dyn-stencil+) emitted (+ emitted 1)))
    (when (= (present-set-blend-constants p a enc (gfx-ref g blend-constant r) (gfx-ref g blend-constant g)
                                          (gfx-ref g blend-constant b) (gfx-ref g blend-constant a))
             1)
      (setq dirty (logior dirty +present-dyn-blend+) emitted (+ emitted 1)))
    (setf (pr-dyn-draws p) (+ (pr-dyn-draws p) 1)
          (pr-dyn-emitted p) (+ (pr-dyn-emitted p) emitted)
          (pr-dyn-skipped p) (+ (pr-dyn-skipped p) (- 6 emitted)))
    dirty))

(defun present-texture-upload-band (i level-gva level-bytes lrows bl lwb bh lpitch fmt-bh w h texel-bytes offset)
  "Upload only the dirty Y-row band of texcache entry I's 2D texture via TEXCACHE-DIRTY-ROW-BAND and
   HOST-MTLP-UPLOAD-TEXTURE -> (values y0 band-h). Returns (values 0 0) when the dirty range does not overlap."
  (declare (type u32 i lrows lwb bh lpitch fmt-bh w h texel-bytes offset)
           (type u64 level-gva level-bytes)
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
        (return-from present-texture-upload-band (values 0 0)))
      (let* ((y0 (* row0 fmt-bh))
             (band-h (min (- h y0) (* (- row1 row0) fmt-bh))))
        (declare (type u32 y0 band-h))
        (when (> band-h 0)
          (host-mtlp-upload-texture image 0 y0 w band-h offset texel-bytes)
          (maybe-prof-upload (wrap 64 (* (the u64 w) band-h texel-bytes))))
        (texcache-uploaded i)
        (texcache-clear-dirty i)
        (values y0 band-h)))))

(declaim (type (simple-array single-float (4)) *present-clear-values*))
(defvar *present-clear-values* (make-array 4 :element-type 'single-float :initial-element 0.0))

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

(defun present-clear-draw (p g att mask fs x y w h)
  "Draw a masked clear quad on colour attachment ATT using FS and write mask MASK"
  (declare (type present p) (type gfx g) (type u8 att) (type u4 mask) (type u64 fs) (type u32 x y w h))
  (let* ((cg *present-clear-gfx*) (a *present-arena*) (enc (pr-enc p))
         (pw (float (pr-pass-width p) 1.0)) (ph (float (pr-pass-height p) 1.0))
         (x0 (- (/ (* 2.0 (float x 1.0)) pw) 1.0)) (x1 (- (/ (* 2.0 (float (+ x w) 1.0)) pw) 1.0))
         (y0 (- 1.0 (/ (* 2.0 (float y 1.0)) ph))) (y1 (- 1.0 (/ (* 2.0 (float (+ y h) 1.0)) ph)))
         (kind (present-mtl-surface-kind (present-surface-mtl-format (gfx-ref g color-target att format))))
         (r (present-clear-number (gfx-ref g clear r) kind)) (gr (present-clear-number (gfx-ref g clear g) kind))
         (b (present-clear-number (gfx-ref g clear b) kind)) (al (present-clear-number (gfx-ref g clear a) kind))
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
          (gfx-ref cg depth-target stencil-format)
          (if (= (pr-pass-depth p) 0) 0 (present-surface-mtl-format (gfx-ref g depth-target stencil-format)))
          (gfx-ref cg program (gfx-code shade-stage vertex) identity) (pr-vs-fn p)
          (gfx-ref cg program (gfx-code shade-stage fragment) identity) fs
          (gfx-ref cg primitive topology) (gfx-code topology triangle-list) (gfx-ref cg primitive restart) 0
          (gfx-ref cg vertex-binding count) 1 (gfx-ref cg vertex-binding 0 stride) 32
          (gfx-ref cg vertex-binding 0 input-rate) (gfx-code input-rate vertex) (gfx-ref cg vertex-binding 0 divisor) 1
          (gfx-ref cg raster discard) 0 (gfx-ref cg raster cull-mode) (gfx-code cull-mode none)
          (gfx-ref cg raster polygon-mode-front) (gfx-code polygon-mode fill)
          (gfx-ref cg raster polygon-mode-back) (gfx-code polygon-mode fill)
          (gfx-ref cg depth test) 0 (gfx-ref cg depth write) 0 (gfx-ref cg depth bounds-test) 0
          (gfx-ref cg stencil test) 0 (gfx-ref cg alpha-test enable) 0 (gfx-ref cg logic-op enable) 0
          (gfx-ref cg multisample samples) 1 (gfx-ref cg multisample alpha-to-coverage) 0
          (gfx-ref cg viewport count) 1 (gfx-ref cg scissor count) 1)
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
      (setf (aref *present-clear-values* 0) r (aref *present-clear-values* 1) gr
            (aref *present-clear-values* 2) b (aref *present-clear-values* 3) al)
      (when (or (= pipeline 0) (= ds 0) (> (+ at (* 6 32)) (pr-upload-size p))
                (present-clear-inexact-p (present-surface-mtl-format (gfx-ref g color-target att format))
                                         *present-clear-values*))
        (setf (pr-skipped p) (+ (pr-skipped p) 1))
        (return-from present-clear-draw nil))
      (present-clear-vertex at x0 y0 r gr b al) (present-clear-vertex (+ at 32) x1 y0 r gr b al)
      (present-clear-vertex (+ at 64) x1 y1 r gr b al) (present-clear-vertex (+ at 96) x0 y0 r gr b al)
      (present-clear-vertex (+ at 128) x1 y1 r gr b al) (present-clear-vertex (+ at 160) x0 y1 r gr b al)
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
      (present-set-stencil-reference p a enc 0 0)
      (present-set-blend-constants p a enc 0.0 0.0 0.0 0.0)
      (mtl-emit-vertex-buffer a (pr-arg-table-vs p) 0 (+ (pr-upload-buffer p) at) 32)
      (isa.mtl::host-mtl-4-render-command-encoder-set-argument-table-at-stages
       enc (pr-arg-table-vs p) (mtl-value MTLRenderStageVertex))
      (isa.mtl::host-mtl-4-render-command-encoder-set-argument-table-at-stages
       enc (pr-arg-table p) (mtl-value MTLRenderStageFragment))
      (mtl-emit-draw a enc (gfx-code topology triangle-list) 0 6 1 0)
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
    (present-clear-draw p g att mask fs x y w h))
  nil)

(defun present-clear (p g)
  "Clear event of abstract state G using MTLLoadActionClear when opening a full pass, else a clear quad"
  (declare (type present p) (type gfx g))
  (present-frame p)
  (let ((aspects (gfx-ref g clear aspects))
        (att (gfx-ref g clear attachment))
        (pw (gfx-ref g pass width))
        (ph (gfx-ref g pass height)))
    (when (and (= (pr-pass-open p) 0)
               (> pw 0) (> ph 0)
               (= (gfx-ref g clear layer) 0)
               (= (gfx-ref g clear x) 0) (= (gfx-ref g clear y) 0)
               (>= (gfx-ref g clear width) pw) (>= (gfx-ref g clear height) ph)
               (logbitp 0 aspects)
               ;; a load action's colour is one float colour for all targets: integer ones are drawn
               (= (present-integer-pass-p g) 0)
               (= (gfx-ref g clear write-mask) #xF)
               (= (gfx-ref g clear stencil-mask) #xFF)
               (or (= (gfx-ref g depth-attachment address) 0) (logbitp 1 aspects)))
      (when (= (present-pass-with p g 1) 0)
        (setf (pr-skipped p) (+ (pr-skipped p) 1))
        (return-from present-clear nil))
      (setf (pr-clears p) (+ (pr-clears p) 1))
      (return-from present-clear nil))
    (when (= (present-pass p g) 0)
      (setf (pr-skipped p) (+ (pr-skipped p) 1))
      (return-from present-clear nil))
    (let* ((x (min (max (gfx-ref g clear x) 0) (pr-pass-width p)))
           (y (min (max (gfx-ref g clear y) 0) (pr-pass-height p)))
           (w (min (gfx-ref g clear width) (- (pr-pass-width p) x)))
           (h (min (gfx-ref g clear height) (- (pr-pass-height p) y))))
      (if (or (= aspects 0) (= w 0) (= h 0) (not (logbitp 0 aspects))
              (/= (gfx-ref g clear layer) 0)
              (>= att 4) (= (aref (pr-pass-color p) att) 0))
          (setf (pr-skipped p) (+ (pr-skipped p) 1))
          (present-clear-masked p g att (gfx-ref g clear write-mask) x y w h))))
  nil)

(defun present-pipeline (p gfx)
  "Find or create a cached MTLRenderPipelineState for GFX -> handle or 0"
  (declare (type present p) (type gfx gfx))
  (let* ((key (present-pipeline-key gfx))
         (cached (present-pipeline-find p key)))
    (declare (type u64 key cached))
    (unless (= cached 0)
      (return-from present-pipeline cached))
    (unless (present-pipeline-room-p p)
      (return-from present-pipeline 0))
    (let ((handle (mtl-emit-render-pipeline *present-arena* (pr-device p) gfx)))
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
    (when (and (>= (pr-ds-count p) (present-ds-states))
               (>= (pr-pipe-retired-count p) (present-pipelines)))
      (return-from present-depth-stencil 0))
    (let ((handle (mtl-emit-depth-stencil *present-arena* (pr-device p) gfx)))
      (mtla-reset *present-arena*)
      (unless (= handle 0)
        (let ((slot (if (< (pr-ds-count p) (present-ds-states))
                        (prog1 (pr-ds-count p) (setf (pr-ds-count p) (+ (pr-ds-count p) 1)))
                        (let* ((s (pr-ds-next p))
                               (old (aref (pr-ds-handle p) s)))
                          (declare (type u32 s) (type u64 old))
                          (setf (pr-ds-next p) (mod (+ s 1) (present-ds-states)))
                          (unless (= old 0)
                            (setf (aref (pr-pipe-retired p) (pr-pipe-retired-count p)) old
                                  (pr-pipe-retired-count p) (+ (pr-pipe-retired-count p) 1)))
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
          (gfx-ref cg depth-target stencil-format)
          (if (= (pr-pass-depth p) 0) 0 (present-surface-mtl-format (gfx-ref g depth-target stencil-format))))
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
    (when (= (gfx-ref cg program (gfx-code shade-stage vertex) identity) 0)
      (setf (gfx-ref cg program (gfx-code shade-stage vertex) identity) (pr-vs-fn p)))
    (when (= (gfx-ref cg program (gfx-code shade-stage fragment) identity) 0)
      (setf (gfx-ref cg program (gfx-code shade-stage fragment) identity) (pr-fs-fn p)))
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
      (let ((texmask (pr-tex-mask p)))
        (when (/= texmask 0)
          (mtl-emit-argument-table-entries a (pr-arg-table p) (logand texmask #xFFFF)
                                           (pr-tex-views p) (pr-tex-samplers p))))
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
  (let ((addr (+ (present-upload-buffer-of p at) (present-upload-local p at))))
    (declare (type u64 addr))
    (present-dispatch-address p pipeline table addr tex0 tex1 buffer-slot gx gy gz))
  nil)

(defun present-compute-dispatch (p pipeline table data-at gx gy gz tx ty tz)
  "Dispatch Metal 4 compute PIPELINE over (GX, GY, GZ) threadgroups of size (TX, TY, TZ) with DATA-AT at slot 0 -> 1/0."
  (declare (type present p) (type u64 pipeline table) (type u32 data-at gx gy gz tx ty tz))
  (when (or (= (pr-open p) 0) (= pipeline 0) (= gx 0) (= gy 0) (= gz 0) (= tx 0) (= ty 0) (= tz 0))
    (return-from present-compute-dispatch 0))
  (present-frame p)
  (present-end-pass p)
  (let ((addr (+ (present-upload-buffer-of p data-at) (present-upload-local p data-at))))
    (declare (type u64 addr))
    (host-mtlp-compute-begin pipeline table)
    (host-mtlp-compute-address table 0 addr)
    (host-mtlp-compute-dispatch-tg gx gy gz tx ty tz)
    (maybe-prof-dispatch)
    (host-mtlp-compute-end)
    (host-mtlp-pass-barrier)
    1))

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
