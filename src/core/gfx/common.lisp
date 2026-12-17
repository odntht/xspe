;;;; common.lisp - backend-neutral presenter logic shared by Vulkan, Metal, and future backends.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Holds no GPU API symbols (no isa.vk, isa.mtl, or future isa.wgpu):
;;;;   - 64-bit FNV-1a key hashing (PRESENT-MIX, DEFINE-PRESENT-KEY-FN)
;;;;   - abstract graphics state copying (PRESENT-COPY-GFX)
;;;;   - guest surface format names and depth check
;;;;   - shared state resets, upload chunk tracking, target/pipeline cache
;;;;     lookup and round-robin eviction, aspect-preserving fit rectangles,
;;;;     alignment, skip counters, and one-time missing-format reporting.

(in-package :present)

(defun present-mix (h v)
  "FNV-1a over 64-bit values"
  (declare (type (unsigned-byte 64) h v))
  (gfx-mix h v))

(defmacro define-present-key-fn (name fields-fn)
  "Define (NAME gfx) hashing the fields returned by FIELDS-FN with FNV-1a"
  (flet ((value (f form) (if (eq (gfx-lisp-type (gff-type f)) 'single-float) `(f32-bits ,form) form)))
    `(defun ,name (gfx)
       "the hash of the fields of GFX a state object bakes"
       (declare (type gfx gfx))
       (let ((h #xCBF29CE484222325))
         (declare (type (unsigned-byte 64) h))
         ,@(mapcar (lambda (f)
                     (let ((acc (gfx-sym 'gfx (gff-slot f))))
                       (if (and (gff-index f) (not (gff-count f)))
                           `(dotimes (i ,(gff-index f))
                              (setq h (present-mix h ,(value f `(aref (,acc gfx) i)))))
                           `(setq h (present-mix h ,(value f `(,acc gfx)))))))
                   (funcall fields-fn))
         h))))

(define-gfx-copy-fn present-copy-gfx :doc "every field of FROM into TO")

(defmacro define-present-surface-names ()
  "PRESENT-SURFACE-NAME and PRESENT-SURFACE-DEPTH-P of the guests' surface formats, as case tables"
  (let ((fs (remove-if-not (lambda (f) (and (not (tf-host f)) (intersection '(:color :depth) (tf-usage f))))
                           *texfmts*)))
    `(progn
       (defun present-surface-name (code)
         "the name of surface format CODE"
         (declare (type u32 code))
         (case code ,@(mapcar (lambda (f) `(,(tf-code f) ,(string-downcase (symbol-name (tf-name f))))) fs)
           (otherwise "?")))
       (defun present-surface-depth-p (code)
         "1 when surface format CODE is a depth (and stencil) format"
         (declare (type u32 code))
         (case code (,(mapcar #'tf-code (remove-if-not (lambda (f) (member :depth (tf-usage f))) fs)) 1)
           (otherwise 0))))))
(define-present-surface-names)

(defun present-reset-common (p)
  "Reset backend-neutral fields of PRESENT P"
  (declare (type present p))
  (setf (pr-open p) 0 (pr-quit p) 0 (pr-cb p) 0 (pr-upload p) 0 (pr-pass-open p) 0 (pr-pass-count p) 0
        (pr-pass-depth p) 0 (pr-pass-width p) 0 (pr-pass-height p) 0 (pr-target-count p) 0
        (pr-target-next p) 0 (pr-target-stamp p) 0 (pr-pipe-count p) 0 (pr-pipe-next p) 0 (pr-pipeline p) 0 (pr-frames p) 0 (pr-uploads p) 0
        (pr-draws p) 0 (pr-clears p) 0 (pr-skipped p) 0 (pr-pic-image p) 0 (pr-pic-width p) 0
        (pr-pic-height p) 0 (pr-no-format p) 0 (pr-no-format-said p) 0 (pr-aspect-w p) 0 (pr-aspect-h p) 0
        (pr-place p) 0 (pr-in-flight p) 1 (pr-slot p) 0 (pr-upload-limit p) 0
        (pr-pipe-retired-count p) 0 (pr-pipe-retired-prev-count p) 0
        (pr-mod-retired-count p) 0 (pr-mod-retired-prev-count p) 0)
  (dotimes (i 8) (setf (aref (pr-skip-why p) i) 0 (aref (pr-no-format-codes p) i) 0))
  (dotimes (i 4) (setf (aref (pr-pass-color p) i) 0))
  (dotimes (i (present-targets))
    (setf (aref (pr-target-layers p) i) 1 (aref (pr-target-use p) i) 0))
  (dotimes (i (present-max-images)) (setf (aref (pr-sampled p) i) 0))
  nil)

(defun present-upload-chunk-at (p at)
  "fill the upload space from AT within the active slot's range"
  (declare (type present p) (type u32 at))
  (let* ((chunk (max 1 (pr-upload-chunk p)))
         (k (floor at chunk))
         (chunk-end (* (+ k 1) chunk)))
    (setf (pr-upload p) at
          (pr-upload-size p) (min (pr-upload-limit p) chunk-end)
          (pr-upload-buffer p) (aref (pr-upload-buffers p) (min k 7))))
  nil)

(defun present-upload-room (p bytes)
  "BYTES of room in the chunk being filled, or the next chunk in the active slot (if there is one)"
  (declare (type present p) (type u32 bytes))
  (when (and (> (+ (pr-upload p) bytes) (pr-upload-size p)) (< (pr-upload-size p) (pr-upload-limit p)))
    (present-upload-chunk-at p (pr-upload-size p)))
  nil)

(defun present-upload-buffer-of (p at)
  "the buffer of the chunk that offset AT of the upload space falls in"
  (declare (type present p) (type u32 at))
  (aref (pr-upload-buffers p) (min 7 (floor at (max 1 (pr-upload-chunk p))))))

(defun present-upload-local (p at)
  "offset AT of the upload space in its chunk's buffer"
  (declare (type present p) (type u32 at))
  (mod at (max 1 (pr-upload-chunk p))))

(defun present-fit-rect (sw sh aw ah)
  "the place of a picture of aspect AW:AH in a shown image SW x SH: the largest of that shape, centred, as x |
   y << 16 | w << 32 | h << 48; 0 (all of it) when AW or AH is 0"
  (declare (type u32 sw sh aw ah))
  (gfx-fit-rect sw sh aw ah))

(defun present-note-no-format (p width height format backend)
  "Count missing format and log once per surface format code -> 1 if newly reported, 0 if already said"
  (declare (type present p) (type u32 width height format) (type string backend))
  (setf (pr-no-format p) (+ (pr-no-format p) 1))
  (dotimes (i (pr-no-format-said p))
    (when (= (aref (pr-no-format-codes p) i) format)
      (return-from present-note-no-format 0)))
  (when (< (pr-no-format-said p) 8)
    (setf (aref (pr-no-format-codes p) (pr-no-format-said p)) format
          (pr-no-format-said p) (+ (pr-no-format-said p) 1))
    (host-write-string "present: render target ")
    (host-write-udec width) (host-write-string "x") (host-write-udec height)
    (host-write-string " of surface format ")
    (host-write-string (present-surface-name format))
    (host-write-string " (#x") (host-write-hex format 5)
    (host-write-string ") has no ")
    (host-write-string backend)
    (host-write-string " format under this build's limits; not made")
    (host-newline)
    (return-from present-note-no-format 1))
  0)

(defun present-target-find-slot (p address width height format)
  "Find cached render target slot matching ADDRESS, WIDTH, HEIGHT, FORMAT -> slot or -1"
  (declare (type present p) (type u64 address) (type u32 width height format))
  (dotimes (i (pr-target-count p))
    (when (and (= (aref (pr-target-address p) i) address) (= (aref (pr-target-format p) i) format)
               (= (aref (pr-target-width p) i) width) (= (aref (pr-target-height p) i) height))
      (return-from present-target-find-slot i)))
  -1)

(defun present-target-find (p address width height format)
  "Find cached render target image id matching ADDRESS, WIDTH, HEIGHT, FORMAT -> image id or 0"
  (declare (type present p) (type u64 address) (type u32 width height format))
  (let ((slot (present-target-find-slot p address width height format)))
    (declare (type s32 slot))
    (if (< slot 0) 0 (aref (pr-target-image p) slot))))

(defun present-target-at (p address)
  "1-based render target slot at guest ADDRESS, or 0 for none"
  (declare (type present p) (type u64 address))
  (unless (= address 0)
    (dotimes (i (pr-target-count p))
      (when (and (= (aref (pr-target-address p) i) address)
                 (/= (aref (pr-target-image p) i) 0))
        (return-from present-target-at (+ i 1)))))
  0)

(defun present-color-target-at (p address)
  "1-based colour render target slot at guest ADDRESS, or 0 for none"
  (declare (type present p) (type u64 address))
  (unless (= address 0)
    (dotimes (i (pr-target-count p))
      (when (and (= (aref (pr-target-address p) i) address)
                 (/= (aref (pr-target-image p) i) 0)
                 (= (present-surface-depth-p (aref (pr-target-format p) i)) 0))
        (return-from present-color-target-at (+ i 1)))))
  0)

(defun present-color-target-image (p address)
  "Image id of the colour render target at guest ADDRESS when P is open, or 0 for none"
  (declare (type present p) (type u64 address))
  (let ((slot (if (= (pr-open p) 0) 0 (present-color-target-at p address))))
    (declare (type u32 slot))
    (if (= slot 0) 0 (aref (pr-target-image p) (- slot 1)))))

(defun present-has-target-image-p (p image)
  "Non-nil when presenter P currently tracks IMAGE in PR-TARGET-IMAGE"
  (declare (type present p) (type u32 image))
  (dotimes (i (pr-target-count p) nil)
    (when (= (aref (pr-target-image p) i) image)
      (return t))))

(defun present-target-store (p address width height format image &optional (layers 1))
  "Store IMAGE in render target cache -> evicted image id or 0"
  (declare (type present p) (type u64 address) (type u32 width height format image layers))
  (let* ((slot (if (< (pr-target-count p) (present-targets))
                   (prog1 (pr-target-count p) (setf (pr-target-count p) (+ (pr-target-count p) 1)))
                   (prog1 (pr-target-next p)
                     (setf (pr-target-next p) (mod (+ (pr-target-next p) 1) (present-targets))))))
         (evicted (aref (pr-target-image p) slot)))
    (declare (type u32 slot evicted))
    (let ((stamp (wrap 32 (+ (pr-target-stamp p) 1))))
      (setf (pr-target-stamp p) stamp
            (aref (pr-target-address p) slot) address
            (aref (pr-target-format p) slot) format
            (aref (pr-target-width p) slot) width
            (aref (pr-target-height p) slot) height
            (aref (pr-target-image p) slot) image
            (aref (pr-target-layers p) slot) layers
            (aref (pr-target-use p) slot) stamp))
    evicted))

(defun present-align (p)
  (declare (type present p))
  (setf (pr-upload p) (logand (+ (pr-upload p) 15) (lognot 15)))
  (pr-upload p))

(defun present-pipeline-find (p key)
  "Find cached pipeline handle matching KEY -> handle or 0"
  (declare (type present p) (type u64 key))
  (dotimes (i (pr-pipe-count p))
    (when (and (/= (aref (pr-pipe-handle p) i) 0) (= (aref (pr-pipe-key p) i) key))
      (return-from present-pipeline-find (aref (pr-pipe-handle p) i))))
  0)

(defun present-pipeline-room-p (p)
  "T when the cache can take one more pipeline in this frame"
  (declare (type present p))
  (or (< (pr-pipe-count p) (present-pipelines)) (< (pr-pipe-retired-count p) (present-pipelines))))

(defun present-pipeline-store (p key handle &optional (vs 0) (fs 0))
  "keep HANDLE under KEY: in a free slot, else in the next by round robin, whose pipeline is retired (destroyed when
   the next frame begins, the GPU done with this one)"
  (declare (type present p) (type u64 key handle vs fs))
  (gfx-ring-alloc-slot slot (pr-pipe-count p) (pr-pipe-next p) (present-pipelines)
      (unless (= (aref (pr-pipe-handle p) slot) 0)
        (setf (aref (pr-pipe-retired p) (pr-pipe-retired-count p)) (aref (pr-pipe-handle p) slot)
              (pr-pipe-retired-count p) (+ (pr-pipe-retired-count p) 1)))
    (setf (aref (pr-pipe-key p) slot) key (aref (pr-pipe-handle p) slot) handle
          (aref (pr-pipe-vs p) slot) vs (aref (pr-pipe-fs p) slot) fs))
  nil)

(defmacro present-drain-retire-queues (p in-flight-p pipe-free-fn mod-free-fn)
  "Drain both retired pipeline and shader module queues on P via PIPE-FREE-FN and MOD-FREE-FN."
  (let ((pv (gensym "P")) (inf (gensym "INF")))
    `(let ((,pv ,p) (,inf ,in-flight-p))
       (gfx-drain-retire-queue ,inf (pr-pipe-retired ,pv) (pr-pipe-retired-prev ,pv)
                               (pr-pipe-retired-count ,pv) (pr-pipe-retired-prev-count ,pv) ,pipe-free-fn)
       (gfx-drain-retire-queue ,inf (pr-mod-retired ,pv) (pr-mod-retired-prev ,pv)
                               (pr-mod-retired-count ,pv) (pr-mod-retired-prev-count ,pv) ,mod-free-fn)
       nil)))

(defmacro present-drain-retired-with (p flush-p flush-fn wait-fn destroy-fn in-flight-p)
  "Optionally flush and wait on P, then drain retired queues across all in-flight generations."
  (let ((pv (gensym "P")))
    `(let ((,pv ,p))
       (when ,flush-p
         (,flush-fn ,pv)
         (,wait-fn))
       (,destroy-fn ,pv)
       (when ,in-flight-p
         (,destroy-fn ,pv))
       nil)))

(defmacro present-retire-shader-with (p mod drain-fn &optional on-hit)
  "Retire shader module MOD on P, invalidating cached pipelines referencing it and draining via DRAIN-FN when full."
  (let ((pv (gensym "P")) (mv (gensym "MOD")) (s (gensym "S")) (h (gensym "H")) (rc (gensym "RC")) (mc (gensym "MC")))
    `(let ((,pv ,p) (,mv ,mod))
       (declare (type present ,pv) (type u64 ,mv))
       (unless (= ,mv 0)
         ,@(when on-hit (list on-hit))
         (dotimes (,s (pr-pipe-count ,pv))
           (let ((,h (aref (pr-pipe-handle ,pv) ,s)))
             (declare (type u64 ,h))
             (when (and (/= ,h 0)
                        (or (= (aref (pr-pipe-vs ,pv) ,s) ,mv)
                            (= (aref (pr-pipe-fs ,pv) ,s) ,mv)))
               (when (>= (pr-pipe-retired-count ,pv) (present-pipelines))
                 (,drain-fn ,pv))
               (let ((,rc (pr-pipe-retired-count ,pv)))
                 (declare (type u32 ,rc))
                 (setf (aref (pr-pipe-retired ,pv) ,rc) ,h
                       (pr-pipe-retired-count ,pv) (+ ,rc 1)))
               (when (= (pr-pipeline ,pv) ,h)
                 (setf (pr-pipeline ,pv) 0))
               (setf (aref (pr-pipe-key ,pv) ,s) 0
                     (aref (pr-pipe-handle ,pv) ,s) 0
                     (aref (pr-pipe-vs ,pv) ,s) 0
                     (aref (pr-pipe-fs ,pv) ,s) 0))))
         (when (>= (pr-mod-retired-count ,pv) 512)
           (,drain-fn ,pv))
         (let ((,mc (pr-mod-retired-count ,pv)))
           (declare (type u32 ,mc))
           (setf (aref (pr-mod-retired ,pv) ,mc) ,mv
                 (pr-mod-retired-count ,pv) (+ ,mc 1))))
       nil)))

(defun present-skip (p why)
  "a draw not made; WHY counts in PR-SKIP-WHY: 0 programs, 1 no rendering or an empty
   viewport or scissor, 2 indices, 3 vertex input, 4 pipeline"
  (declare (type present p) (type u8 why))
  (setf (pr-skipped p) (+ (pr-skipped p) 1)
        (aref (pr-skip-why p) why) (+ (aref (pr-skip-why p) why) 1))
  nil)
