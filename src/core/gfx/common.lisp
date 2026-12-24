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

;; A texture is read whole: a program goes on writing one after its first use (a font's atlas gets a glyph at a
;; time), and each word must be seen. The pair cache asks once a frame (PAIR-TEXTURE-CHECK), so a frame pays for the
;; textures it uses, however many draws use them. Where the build has a kernel for it (src/core/crypto/
;; crc-modes.lisp: carry-less multiplies or the CPU's own CRC) this is the CRC-32C: a change within 32 bits in a row
;; always gives another value, any other change but one in 2^32, and where a word lies counts. Elsewhere it is four
;; lanes of HOST-MEM-HASH's step, as RSX-PICTURE-HASH's: each step and the fold are one-to-one in each lane, and the
;; fold goes lane by lane in order, so no change of one lane is lost, and the same change in two lanes, or two words
;; that change places, do not cancel. A texture read one way and then the other is uploaded once more, no worse.
(defun present-texture-lanes (address bytes)
  "a hash of all BYTES of guest memory at ADDRESS, in four lanes"
  (declare (type u32 address bytes))
  (let ((a #xCBF29CE484222325) (b #x9E3779B97F4A7C15) (c #xC2B2AE3D27D4EB4F) (d #x165667B19E3779F9)
        (rows (ash bytes -5)) (rest (logand bytes 31)))
    (declare (type u64 a b c d) (type u32 rows rest))
    (macrolet ((lane (h offset)
                 `(let ((x (wrap 64 (* (logxor ,h (mem-read 64 (wrap 32 (+ at ,offset)) :le)) #x9E3779B97F4A7C15))))
                    (declare (type u64 x))
                    (setq ,h (logxor x (ash x -32))))))
      (dotimes (i rows)
        (let ((at (wrap 32 (+ address (* 32 i)))))
          (declare (type u32 at))
          (lane a 0) (lane b 8) (lane c 16) (lane d 24))))
    (let ((h (present-mix (present-mix (present-mix (present-mix bytes a) b) c) d)))
      (declare (type u64 h))
      (if (= rest 0) h (present-mix h (host-mem-hash (wrap 32 (+ address (* 32 rows))) rest))))))

(defmacro texture-crc (address bytes)
  "LIB:CRC32C-KERNEL of these bytes; 0 and 0, as where it did not run, in a program without lib"
  (let ((kernel (and (find-package :lib) (find-symbol "CRC32C-KERNEL" :lib))))
    (if kernel `(,kernel ,address ,bytes) '(values 0 0))))

(defun present-texture-hash (address bytes)
  "a checksum of all BYTES of guest memory at ADDRESS, to see that a texture changed"
  (declare (type u32 address bytes))
  (multiple-value-bind (crc ran) (texture-crc address bytes)
    (declare (type u32 crc ran))
    (if (= ran 1) (logior (ash (wrap 64 bytes) 32) crc) (present-texture-lanes address bytes))))

(defmacro define-present-sampler-key (name)
  "Define (NAME gfx u) hashing the fields of sampler element U"
  (let ((fields (remove-if-not (lambda (f) (string= (symbol-name (gff-group f)) "SAMPLER"))
                               *gfx-fields*)))
    `(defun ,name (gfx u)
       "the hash of sampler U's fields"
       (declare (type gfx gfx) (type u8 u))
       (let ((h #xCBF29CE484222325))
         (declare (type (unsigned-byte 64) h))
         ,@(mapcar (lambda (f)
                     (let ((form `(aref (,(gfx-sym 'gfx (gff-slot f)) gfx) u)))
                       `(setq h (present-mix h ,(if (eq (gfx-lisp-type (gff-type f)) 'single-float)
                                                    `(f32-bits ,form) form)))))
                   fields)
         h))))

(define-present-sampler-key present-sampler-key)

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

(defmacro define-present-format-names ()
  "PRESENT-FORMAT-NAME, PRESENT-SURFACE-NAME, PRESENT-TEXTURE-NAME and PRESENT-SURFACE-DEPTH-P"
  (let ((fs (remove-if-not (lambda (f) (not (tf-host f))) *texfmts*)))
    `(progn
       (defun present-format-name (code)
         "the name of guest format CODE"
         (declare (type u32 code))
         (case code ,@(mapcar (lambda (f) `(,(tf-code f) ,(string-downcase (symbol-name (tf-name f))))) fs)
           (otherwise "?")))
       (defun present-surface-name (code)
         "the name of surface format CODE"
         (declare (type u32 code))
         (present-format-name code))
       (defun present-texture-name (code)
         "the name of texture format CODE"
         (declare (type u32 code))
         (present-format-name code))
       (defun present-surface-depth-p (code)
         "1 when surface format CODE is a depth (and stencil) format"
         (declare (type u32 code))
         (case code (,(mapcar #'tf-code (remove-if-not (lambda (f) (member :depth (tf-usage f))) fs)) 1)
           (otherwise 0))))))
(define-present-format-names)

(defun present-target-ht-reset (p)
  "Clear PR-TARGET-HT and PR-TARGET-IMG-HT on P."
  (declare (type present p))
  (let ((ht (pr-target-ht p))
        (iht (pr-target-img-ht p)))
    (dotimes (b (present-target-ht-cap))
      (setf (aref ht b) (present-targets)
            (aref iht b) (present-targets))))
  nil)

(defun present-pipe-ht-reset (p)
  "Clear PR-PIPE-HT and MRU hint on P."
  (declare (type present p))
  (setf (pr-pipe-last p) (present-pipelines))
  (let ((ht (pr-pipe-ht p)))
    (dotimes (b (present-pipe-ht-cap))
      (setf (aref ht b) (present-pipelines))))
  nil)

(defun present-targets-reset (p)
  "Reset render-target cache slots, hash tables, MRU hint, and probe counter on PRESENT P."
  (declare (type present p))
  (setf (pr-target-count p) 0 (pr-target-next p) 0 (pr-target-last p) (present-targets)
        (pr-target-stamp p) 0 (pr-target-probe-steps p) 0)
  (present-target-ht-reset p)
  (dotimes (i (present-targets))
    (setf (aref (pr-target-address p) i) 0 (aref (pr-target-image p) i) 0
          (aref (pr-target-layers p) i) 1 (aref (pr-target-use p) i) 0))
  nil)

(defun present-reset-common (p)
  "Reset backend-neutral fields of PRESENT P"
  (declare (type present p))
  (setf (pr-open p) 0 (pr-quit p) 0 (pr-cb p) 0 (pr-upload p) 0 (pr-pass-open p) 0 (pr-pass-count p) 0
        (pr-pass-depth p) 0 (pr-pass-width p) 0 (pr-pass-height p) 0
        (pr-target-made p) 0 (pr-target-evicted p) 0 (pr-target-lost p) 0 (pr-target-forgotten p) 0 (pr-target-relayered p) 0
        (pr-pipe-count p) 0 (pr-pipe-next p) 0 (pr-pipeline p) 0 (pr-frames p) 0 (pr-uploads p) 0
        (pr-draws p) 0 (pr-clears p) 0 (pr-skipped p) 0 (pr-dyn-draws p) 0 (pr-dyn-emitted p) 0 (pr-dyn-skipped p) 0
        (pr-pic-image p) 0 (pr-pic-width p) 0
        (pr-pic-height p) 0 (pr-aspect-w p) 0 (pr-aspect-h p) 0
        (pr-place p) 0 (pr-in-flight p) 1 (pr-slot p) 0 (pr-upload-limit p) 0
        (pr-pipe-retired-count p) 0 (pr-pipe-retired-prev-count p) 0
        (pr-mod-retired-count p) 0 (pr-mod-retired-prev-count p) 0)
  (present-targets-reset p)
  (present-pipe-ht-reset p)
  (texrefusal-reset (pr-refusal p))
  (dotimes (i 8) (setf (aref (pr-skip-why p) i) 0))
  (dotimes (i 4) (setf (aref (pr-pass-color p) i) 0))
  (dotimes (i (present-max-images)) (setf (aref (pr-sampled p) i) 0))
  (present-tmemo-invalidate)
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
  "Count a render target not made for want of a host format and say each surface format once -> 1 if newly reported, 0 if already said"
  (declare (type present p) (type u32 width height format) (type string backend))
  (let ((r (pr-refusal p)))
    (setf (texrefusal-count r) (+ (texrefusal-count r) 1))
    (when (= (texrefusal-record r format) 1)
      (host-write-string "present: render target ")
      (host-write-udec width) (host-write-string "x") (host-write-udec height)
      (host-write-string " of surface format ")
      (host-write-string (present-surface-name format))
      (host-write-string " (#x") (host-write-hex format 5)
      (host-write-string ") has no ")
      (host-write-string backend)
      (host-write-string " format under this build's limits; not made")
      (host-newline)
      (return-from present-note-no-format 1)))
  0)

;;; ---- refusal sentences shared by GPU hosts ----------------------------------------------------
;;;
;;; A format with no host format is refused, counted and said once. The count and the eight
;;; guest formats already said live in TEXREFUSAL (state.lisp); each host supplies the rest of
;;; the sentence in PRESENT-FORMAT-WHY. No message here builds a host prefix.

(declaim (notinline present-format-why))

(defun present-format-why (code use)
  "why the host has no format for guest format CODE for USE, after its name and code: a host
   defines this again"
  (declare (type u32 code) (type u8 use))
  (declare (ignore code use))
  (host-write-string " has no host format for this use"))

(defun present-texture-no-format (r code use)
  "count a texture of guest format CODE that has no host format for USE (0 sampled, 1 with a depth
   compare, else as a colour target), drawn without it. Say each format once (8 of them)."
  (declare (type texrefusal r) (type u32 code) (type u8 use))
  (setf (texrefusal-count r) (+ (texrefusal-count r) 1))
  (when (= (texrefusal-record r code) 1)
    (host-write-string "present: texture format ")
    (host-write-string (present-texture-name code))
    (host-write-string " (#x") (host-write-hex code 5)
    (host-write-string (case use (0 ") sampled") (1 ") sampled with a depth compare") (otherwise ") as a colour target")))
    (present-format-why code use)
    (host-write-string "; drawn without it, and counted in the status line")
    (host-newline))
  nil)

(defun present-texture-decoded (r code)
  "count a compressed texture of guest format CODE decoded on the GPU. Say each format once."
  (declare (type texrefusal r) (type u32 code))
  (when (= (texrefusal-record r code) 1)
    (host-write-string "present: texture format ")
    (host-write-string (present-texture-name code))
    (host-write-string " (#x") (host-write-hex code 5)
    (host-write-string ") sampled")
    (present-format-why code 0)
    (host-write-string "; its blocks are decoded on the GPU")
    (host-newline))
  nil)

(defun present-target-hash-bucket (key)
  (declare (type u64 key))
  (let ((h key))
    (declare (type u64 h))
    (setq h (logxor h (ash h -30)))
    (setq h (wrap 64 (* h #xBF58476D1CE4E5B9)))
    (setq h (logxor h (ash h -27)))
    (setq h (wrap 64 (* h #x94D049BB133111EB)))
    (setq h (logxor h (ash h -31)))
    (logand (wrap 32 h) (present-target-ht-mask))))

(defun present-target-ht-insert (p slot address)
  "Insert SLOT for guest ADDRESS into PR-TARGET-HT."
  (declare (type present p) (type u32 slot) (type u64 address))
  (let ((ht (pr-target-ht p))
        (b (present-target-hash-bucket address)))
    (declare (type u32 b))
    (dotimes (step (present-target-ht-cap))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type u32 cur))
        (when (or (= cur (present-targets)) (= cur slot))
          (setf (aref ht b) slot)
          (return-from present-target-ht-insert nil)))
      (setq b (logand (+ b 1) (present-target-ht-mask)))))
  nil)

(defun present-target-ht-remove (p slot address)
  "Remove SLOT for guest ADDRESS from PR-TARGET-HT using backward-shift deletion."
  (declare (type present p) (type u32 slot) (type u64 address))
  (let ((ht (pr-target-ht p))
        (b (present-target-hash-bucket address))
        (hole (present-target-ht-cap)))
    (declare (type u32 b hole))
    (dotimes (step (present-target-ht-cap))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type u32 cur))
        (when (= cur (present-targets)) (return-from present-target-ht-remove nil))
        (when (= cur slot) (setq hole b) (return)))
      (setq b (logand (+ b 1) (present-target-ht-mask))))
    (when (< hole (present-target-ht-cap))
      (setf (aref ht hole) (present-targets))
      (let ((cur-b (logand (+ hole 1) (present-target-ht-mask))))
        (declare (type u32 cur-b))
        (dotimes (step (present-target-ht-cap))
          (declare (ignore step))
          (let ((e (aref ht cur-b)))
            (declare (type u32 e))
            (when (= e (present-targets)) (return))
            (let* ((home (present-target-hash-bucket (aref (pr-target-address p) e)))
                   (dist-cur (logand (- cur-b home) (present-target-ht-mask)))
                   (dist-hole (logand (- hole home) (present-target-ht-mask))))
              (declare (type u32 home dist-cur dist-hole))
              (when (< dist-hole dist-cur)
                (setf (aref ht hole) e
                      (aref ht cur-b) (present-targets)
                      hole cur-b))))
          (setq cur-b (logand (+ cur-b 1) (present-target-ht-mask)))))))
  nil)

(defun present-target-img-ht-insert (p slot image)
  "Insert SLOT for host IMAGE into PR-TARGET-IMG-HT."
  (declare (type present p) (type u32 slot image))
  (let ((ht (pr-target-img-ht p))
        (b (present-target-hash-bucket image)))
    (declare (type u32 b))
    (dotimes (step (present-target-ht-cap))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type u32 cur))
        (when (or (= cur (present-targets)) (= cur slot))
          (setf (aref ht b) slot)
          (return-from present-target-img-ht-insert nil)))
      (setq b (logand (+ b 1) (present-target-ht-mask)))))
  nil)

(defun present-target-img-ht-remove (p slot image)
  "Remove SLOT for host IMAGE from PR-TARGET-IMG-HT using backward-shift deletion."
  (declare (type present p) (type u32 slot image))
  (let ((ht (pr-target-img-ht p))
        (b (present-target-hash-bucket image))
        (hole (present-target-ht-cap)))
    (declare (type u32 b hole))
    (dotimes (step (present-target-ht-cap))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type u32 cur))
        (when (= cur (present-targets)) (return-from present-target-img-ht-remove nil))
        (when (= cur slot) (setq hole b) (return)))
      (setq b (logand (+ b 1) (present-target-ht-mask))))
    (when (< hole (present-target-ht-cap))
      (setf (aref ht hole) (present-targets))
      (let ((cur-b (logand (+ hole 1) (present-target-ht-mask))))
        (declare (type u32 cur-b))
        (dotimes (step (present-target-ht-cap))
          (declare (ignore step))
          (let ((e (aref ht cur-b)))
            (declare (type u32 e))
            (when (= e (present-targets)) (return))
            (let* ((home (present-target-hash-bucket (aref (pr-target-image p) e)))
                   (dist-cur (logand (- cur-b home) (present-target-ht-mask)))
                   (dist-hole (logand (- hole home) (present-target-ht-mask))))
              (declare (type u32 home dist-cur dist-hole))
              (when (< dist-hole dist-cur)
                (setf (aref ht hole) e
                      (aref ht cur-b) (present-targets)
                      hole cur-b))))
          (setq cur-b (logand (+ cur-b 1) (present-target-ht-mask)))))))
  nil)

(defun present-target-find-slot (p address width height format)
  "Find cached render target slot matching ADDRESS, WIDTH, HEIGHT, FORMAT -> slot or -1"
  (declare (type present p) (type u64 address) (type u32 width height format))
  (let ((hint (pr-target-last p)))
    (declare (type u32 hint))
    (when (and (< hint (pr-target-count p))
               (= (aref (pr-target-address p) hint) address) (= (aref (pr-target-format p) hint) format)
               (= (aref (pr-target-width p) hint) width) (= (aref (pr-target-height p) hint) height))
      (return-from present-target-find-slot hint)))
  (let ((ht (pr-target-ht p))
        (b (present-target-hash-bucket address)))
    (declare (type u32 b))
    (dotimes (step (present-target-ht-cap))
      (declare (ignore step))
      (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1))
      (let ((i (aref ht b)))
        (declare (type u32 i))
        (when (= i (present-targets)) (return-from present-target-find-slot -1))
        (when (and (= (aref (pr-target-address p) i) address) (= (aref (pr-target-format p) i) format)
                   (= (aref (pr-target-width p) i) width) (= (aref (pr-target-height p) i) height))
          (setf (pr-target-last p) i)
          (return-from present-target-find-slot i)))
      (setq b (logand (+ b 1) (present-target-ht-mask)))))
  -1)

(defun present-target-find (p address width height format)
  "Find cached render target image id matching ADDRESS, WIDTH, HEIGHT, FORMAT -> image id or 0"
  (declare (type present p) (type u64 address) (type u32 width height format))
  (let ((slot (present-target-find-slot p address width height format)))
    (declare (type s32 slot))
    (if (< slot 0) 0 (aref (pr-target-image p) slot))))

(defun present-target-at (p address)
  "1-based most-recently-used render target slot at guest ADDRESS, or 0 for none"
  (declare (type present p) (type u64 address))
  (unless (= address 0)
    (let ((ht (pr-target-ht p))
          (b (present-target-hash-bucket address))
          (best 0)
          (best-use 0))
      (declare (type u32 b best best-use))
      (dotimes (step (present-target-ht-cap))
        (declare (ignore step))
        (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1))
        (let ((i (aref ht b)))
          (declare (type u32 i))
          (when (= i (present-targets)) (return))
          (when (and (= (aref (pr-target-address p) i) address)
                     (/= (aref (pr-target-image p) i) 0))
            (let ((u (aref (pr-target-use p) i)))
              (declare (type u32 u))
              (when (or (= best 0) (>= u best-use))
                (setq best (+ i 1) best-use u)))))
        (setq b (logand (+ b 1) (present-target-ht-mask))))
      (return-from present-target-at best)))
  0)

(defun present-show-target (p gva width height)
  "End the frame showing the cached target at (GVA, WIDTH, HEIGHT) -> 1 when found, else 0."
  (declare (type present p) (type u64 gva) (type u32 width height))
  (let ((image 0))
    (declare (type u32 image))
    (when (= (pr-open p) 0) (return-from present-show-target 0))
    (unless (= gva 0)
      (dotimes (i (pr-target-count p))
        (when (and (= image 0) (= (aref (pr-target-address p) i) gva)
                   (= (aref (pr-target-width p) i) width) (= (aref (pr-target-height p) i) height))
          (setq image (aref (pr-target-image p) i)))))
    (present-frame-end p image)
    (if (= image 0) 0 1)))

(defun present-color-target-at (p address)
  "1-based most-recently-used colour render target slot at guest ADDRESS, or 0 for none"
  (declare (type present p) (type u64 address))
  (unless (= address 0)
    (let ((ht (pr-target-ht p))
          (b (present-target-hash-bucket address))
          (best 0)
          (best-use 0))
      (declare (type u32 b best best-use))
      (dotimes (step (present-target-ht-cap))
        (declare (ignore step))
        (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1))
        (let ((i (aref ht b)))
          (declare (type u32 i))
          (when (= i (present-targets)) (return))
          (when (and (= (aref (pr-target-address p) i) address)
                     (/= (aref (pr-target-image p) i) 0)
                     (= (present-surface-depth-p (aref (pr-target-format p) i)) 0))
            (let ((u (aref (pr-target-use p) i)))
              (declare (type u32 u))
              (when (or (= best 0) (>= u best-use))
                (setq best (+ i 1) best-use u)))))
        (setq b (logand (+ b 1) (present-target-ht-mask))))
      (return-from present-color-target-at best)))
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
  (unless (= image 0)
    (let ((ht (pr-target-img-ht p))
          (b (present-target-hash-bucket image)))
      (declare (type u32 b))
      (dotimes (step (present-target-ht-cap))
        (declare (ignore step))
        (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1))
        (let ((i (aref ht b)))
          (declare (type u32 i))
          (when (= i (present-targets)) (return-from present-has-target-image-p nil))
          (when (= (aref (pr-target-image p) i) image)
            (return-from present-has-target-image-p t)))
        (setq b (logand (+ b 1) (present-target-ht-mask))))))
  nil)

(defun present-target-oldest (p)
  "the slot whose target was made or drawn to longest ago"
  (declare (type present p))
  (let ((slot 0) (age 0) (stamp (pr-target-stamp p)))
    (declare (type u32 slot age stamp))
    (dotimes (i (present-targets) slot)
      (let ((a (wrap 32 (- stamp (aref (pr-target-use p) i)))))
        (declare (type u32 a))
        (when (> a age) (setq slot i age a))))))

(defun present-target-lose (p slot)
  "SLOT's target gives way: one that was drawn and never written back is counted, and said the first time"
  (declare (type present p) (type u32 slot))
  (when (= (aref (pr-target-new p) slot) 1)
    (setf (pr-target-lost p) (wrap 32 (+ (pr-target-lost p) 1)))
    (when (= (pr-target-lost p) 1)
      (host-write-string "present: the table of render targets is full (")
      (host-write-udec (present-targets))
      (host-write-string "), and one that was drawn and never written back gave way, ")
      (host-write-udec (aref (pr-target-width p) slot))
      (host-write-string "x")
      (host-write-udec (aref (pr-target-height p) slot))
      (host-write-string " at #x")
      (host-write-hex (aref (pr-target-address p) slot) 8)
      (host-write-string ": what reads it from memory now gets what was there before. More are counted at the end")
      (host-newline)))
  nil)

(defun present-target-store (p address width height format image &optional (layers 1))
  "Store IMAGE in render target cache -> evicted image id or 0"
  (declare (type present p) (type u64 address) (type u32 width height format image layers))
  (let* ((slot (if (< (pr-target-count p) (present-targets))
                   (prog1 (pr-target-count p) (setf (pr-target-count p) (+ (pr-target-count p) 1)))
                   (progn (setf (pr-target-next p) (mod (+ (pr-target-next p) 1) (present-targets)))
                          (present-target-oldest p))))
         (old-addr (aref (pr-target-address p) slot))
         (evicted (aref (pr-target-image p) slot)))
    (declare (type u32 slot evicted) (type u64 old-addr))
    (unless (= old-addr 0) (present-target-ht-remove p slot old-addr))
    (unless (= evicted 0) (present-target-img-ht-remove p slot evicted))
    (setf (pr-target-made p) (wrap 32 (+ (pr-target-made p) 1)))
    ;; what was a texture at ADDRESS is this target from now on
    (present-tmemo-invalidate)
    (unless (= evicted 0)
      (setf (pr-target-evicted p) (wrap 32 (+ (pr-target-evicted p) 1)))
      (present-target-lose p slot))
    (let ((stamp (wrap 32 (+ (pr-target-stamp p) 1))))
      (setf (pr-target-stamp p) stamp
            (aref (pr-target-address p) slot) address
            (aref (pr-target-format p) slot) format
            (aref (pr-target-width p) slot) width
            (aref (pr-target-height p) slot) height
            (aref (pr-target-image p) slot) image
            (aref (pr-target-layers p) slot) layers
            (aref (pr-target-pitch p) slot) 0 (aref (pr-target-new p) slot) 0
            (aref (pr-target-use p) slot) stamp
            (pr-target-last p) slot))
    (unless (= address 0) (present-target-ht-insert p slot address))
    (unless (= image 0) (present-target-img-ht-insert p slot image))
    evicted))

(defun present-target-drawn (p address width height format pitch)
  "the GPU wrote the target of this shape at guest ADDRESS: a write-back has something new to store, its rows PITCH
   bytes apart (0: packed). Targets of another shape there are older than it, and nothing of theirs is stored"
  (declare (type present p) (type u64 address) (type u32 width height format pitch))
  (unless (= address 0)
    (let ((ht (pr-target-ht p))
          (b (present-target-hash-bucket address)))
      (declare (type u32 b))
      (dotimes (step (present-target-ht-cap))
        (declare (ignore step))
        (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1))
        (let ((i (aref ht b)))
          (declare (type u32 i))
          (when (= i (present-targets)) (return))
          (when (= (aref (pr-target-address p) i) address)
            (if (and (= (aref (pr-target-width p) i) width) (= (aref (pr-target-height p) i) height)
                     (= (aref (pr-target-format p) i) format))
                (setf (aref (pr-target-pitch p) i) pitch (aref (pr-target-new p) i) 1)
                (setf (aref (pr-target-new p) i) 0))))
        (setq b (logand (+ b 1) (present-target-ht-mask))))))
  nil)

(defun present-align (p)
  (declare (type present p))
  (setf (pr-upload p) (logand (+ (pr-upload p) 15) (lognot 15)))
  (pr-upload p))

(defun present-pipe-hash-bucket (key)
  "0..2047 open-addressed hash bucket for pipeline KEY"
  (declare (type u64 key))
  (let ((h key))
    (declare (type u64 h))
    (setq h (logxor h (ash h -33)))
    (setq h (wrap 64 (* h #xFF51AFD7ED558CCD)))
    (logand (ash h -32) (present-pipe-ht-mask))))

(defun present-pipe-ht-insert (p slot key)
  "Insert SLOT for KEY into PR-PIPE-HT."
  (declare (type present p) (type u32 slot) (type u64 key))
  (let ((ht (pr-pipe-ht p))
        (b (present-pipe-hash-bucket key)))
    (declare (type u32 b))
    (dotimes (step (present-pipe-ht-cap))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type u32 cur))
        (when (or (= cur (present-pipelines)) (= cur slot))
          (setf (aref ht b) slot)
          (return-from present-pipe-ht-insert nil)))
      (setq b (logand (+ b 1) (present-pipe-ht-mask)))))
  nil)

(defun present-pipe-ht-remove (p slot key)
  "Remove SLOT from PR-PIPE-HT using backward-shift deletion so no tombstones accumulate."
  (declare (type present p) (type u32 slot) (type u64 key))
  (when (= (pr-pipe-last p) slot)
    (setf (pr-pipe-last p) (present-pipelines)))
  (let ((ht (pr-pipe-ht p))
        (b (present-pipe-hash-bucket key))
        (hole (present-pipe-ht-cap)))
    (declare (type u32 b hole))
    (dotimes (step (present-pipe-ht-cap))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type u32 cur))
        (when (= cur (present-pipelines)) (return-from present-pipe-ht-remove nil))
        (when (= cur slot) (setq hole b) (return)))
      (setq b (logand (+ b 1) (present-pipe-ht-mask))))
    (when (< hole (present-pipe-ht-cap))
      (setf (aref ht hole) (present-pipelines))
      (let ((cur-b (logand (+ hole 1) (present-pipe-ht-mask))))
        (declare (type u32 cur-b))
        (dotimes (step (present-pipe-ht-cap))
          (declare (ignore step))
          (let ((e (aref ht cur-b)))
            (declare (type u32 e))
            (when (= e (present-pipelines)) (return))
            (let* ((home (present-pipe-hash-bucket (aref (pr-pipe-key p) e)))
                   (dist-cur (logand (- cur-b home) (present-pipe-ht-mask)))
                   (dist-hole (logand (- hole home) (present-pipe-ht-mask))))
              (declare (type u32 home dist-cur dist-hole))
              (when (< dist-hole dist-cur)
                (setf (aref ht hole) e
                      (aref ht cur-b) (present-pipelines)
                      hole cur-b))))
          (setq cur-b (logand (+ cur-b 1) (present-pipe-ht-mask)))))))
  nil)

(defun present-pipeline-find (p key)
  "Find cached pipeline handle matching KEY -> handle or 0"
  (declare (type present p) (type u64 key))
  (let ((hint (pr-pipe-last p)))
    (declare (type u32 hint))
    (when (and (< hint (pr-pipe-count p))
               (/= (aref (pr-pipe-handle p) hint) 0)
               (= (aref (pr-pipe-key p) hint) key))
      (return-from present-pipeline-find (aref (pr-pipe-handle p) hint))))
  (let ((ht (pr-pipe-ht p))
        (b (present-pipe-hash-bucket key)))
    (declare (type u32 b))
    (dotimes (step (present-pipe-ht-cap) 0)
      (declare (ignore step))
      (let ((i (aref ht b)))
        (declare (type u32 i))
        (when (= i (present-pipelines)) (return-from present-pipeline-find 0))
        (when (and (/= (aref (pr-pipe-handle p) i) 0) (= (aref (pr-pipe-key p) i) key))
          (setf (pr-pipe-last p) i)
          (return-from present-pipeline-find (aref (pr-pipe-handle p) i))))
      (setq b (logand (+ b 1) (present-pipe-ht-mask))))))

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
        (present-pipe-ht-remove p slot (aref (pr-pipe-key p) slot))
        (setf (aref (pr-pipe-retired p) (pr-pipe-retired-count p)) (aref (pr-pipe-handle p) slot)
              (pr-pipe-retired-count p) (+ (pr-pipe-retired-count p) 1)))
    (setf (aref (pr-pipe-key p) slot) key (aref (pr-pipe-handle p) slot) handle
          (aref (pr-pipe-vs p) slot) vs (aref (pr-pipe-fs p) slot) fs)
    (unless (= handle 0)
      (present-pipe-ht-insert p slot key)
      (setf (pr-pipe-last p) slot)))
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
               (present-pipe-ht-remove ,pv ,s (aref (pr-pipe-key ,pv) ,s))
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

;;; ---- shared dynamic-state dirty-group bitmask & staged-buffer cache -----------------------------------------

(defconstant +present-dyn-vp+ 1)
(defconstant +present-dyn-sc+ 2)
(defconstant +present-dyn-depth+ 4)
(defconstant +present-dyn-raster+ 8)
(defconstant +present-dyn-stencil+ 16)
(defconstant +present-dyn-blend+ 32)
(defconstant +present-dyn-all+ 63)

(defmacro +present-bufcache-cap+ () 1024)
(defmacro +present-bufcache-mask+ () 1023)

(declaim (type u32 *present-input-hits*))
(defparameter *present-input-hits* 0)   ; staged buffer cache hits (reused within upload epoch)

(defstruct (present-bufcache (:conc-name pbc-))
  (uploads 0 :type u32)
  (last-upload 0 :type u32)
  (active 0 :type u32)
  (bloom 0 :type u64)
  (valid (make-array 1024 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (1024)))
  (address (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (1024)))
  (bytes (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (1024)))
  (offset (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (1024)))
  (hits 0 :type u64)
  (misses 0 :type u64)
  (invalidated 0 :type u64)
  (evicts 0 :type u64))

(declaim (type present-bufcache *present-bufcache*))
(defparameter *present-bufcache* (make-present-bufcache))

(defun present-range-bloom-mask (address bytes)
  "64-bit page-index bloom mask for guest range [ADDRESS, ADDRESS + BYTES) (4 KiB pages, #xFFFFFFFFFFFFFFFF if >16 pages)."
  (declare (type u64 address bytes))
  (when (= bytes 0) (return-from present-range-bloom-mask 0))
  (let* ((p0 (ash address -12))
         (end (if (> bytes (- #xFFFFFFFFFFFFFFFF address)) #xFFFFFFFFFFFFFFFF (+ address bytes -1)))
         (p1 (ash end -12))
         (np (+ (- p1 p0) 1)))
    (declare (type u64 p0 end p1 np))
    (when (> np 16) (return-from present-range-bloom-mask #xFFFFFFFFFFFFFFFF))
    (let ((m 0))
      (declare (type u64 m))
      (dotimes (k (wrap 32 np) m)
        (setq m (logior m (ash 1 (logand (+ p0 k) 63))))))))

(defun present-bufcache-reset-ring ()
  "Clear host-upload-ring entries in *PRESENT-BUFCACHE* and *PRESENT-VREPACK*. *PRESENT-IBMAX* sees to its own frame."
  (let ((bc *present-bufcache*))
    (when (> (pbc-active bc) 0)
      (dotimes (i (+present-bufcache-cap+))
        (setf (aref (pbc-valid bc) i) 0))
      (setf (pbc-active bc) 0))
    (setf (pbc-bloom bc) 0))
  (present-vrepack-reset-ring)
  nil)

(defun present-stage-invalidate ()
  "invalidate all cached staged-buffer entries in *PRESENT-BUFCACHE*, *PRESENT-VREPACK*, and *PRESENT-IBMAX*"
  (present-bufcache-reset-ring)
  (present-ibmax-invalidate)
  nil)

(defun present-stage-invalidate-range (address bytes)
  "invalidate cached staged-buffer entries overlapping [ADDRESS, ADDRESS + BYTES)"
  (declare (type u64 address bytes))
  (when (= bytes 0) (return-from present-stage-invalidate-range nil))
  (let ((bc *present-bufcache*)
        (bmask (present-range-bloom-mask address bytes)))
    (declare (type u64 bmask))
    (when (and (> (pbc-active bc) 0) (/= (logand (pbc-bloom bc) bmask) 0))
      (let ((end (if (> bytes (- #xFFFFFFFFFFFFFFFF address))
                     #xFFFFFFFFFFFFFFFF
                     (+ address bytes))))
        (declare (type u64 end))
        (dotimes (i (+present-bufcache-cap+))
          (when (= (aref (pbc-valid bc) i) 1)
            (let* ((ea (aref (pbc-address bc) i))
                   (eb (aref (pbc-bytes bc) i))
                   (ee (if (> (the u64 eb) (- #xFFFFFFFFFFFFFFFF ea))
                           #xFFFFFFFFFFFFFFFF
                           (+ ea (the u64 eb)))))
              (declare (type u64 ea ee) (type u32 eb))
              (when (and (< ea end) (< address ee))
                (setf (aref (pbc-valid bc) i) 0
                      (pbc-active bc) (- (pbc-active bc) 1)
                      (pbc-invalidated bc) (+ (pbc-invalidated bc) 1))))))
        (when (= (pbc-active bc) 0)
          (setf (pbc-bloom bc) 0))))
    (present-vrepack-invalidate-range address bytes bmask)
    (present-ibmax-invalidate-range address bytes bmask))
  nil)

(defun present-stage-slot (address bytes)
  "hash slot in [0, 1024) for guest buffer ADDRESS (BYTES ignored so larger staged spans serve smaller sub-ranges)"
  (declare (type u64 address) (type u32 bytes) (ignore bytes))
  (logand (logxor (wrap 32 (ash address -6))
                  (wrap 32 (ash address -16)))
          (+present-bufcache-mask+)))

(defun present-bufcache-lookup (p address bytes)
  "Look up (ADDRESS, BYTES) in *PRESENT-BUFCACHE* for P's current upload epoch -> (values offset free-slot).
   Matches any cached entry at ADDRESS with cached bytes >= BYTES.
   OFFSET is #xFFFFFFFF on miss (and FREE-SLOT is a preferred insertion slot)."
  (declare (type present p) (type u64 address) (type u32 bytes))
  (let* ((bc *present-bufcache*)
         (up-gen (pr-uploads p))
         (cur-up (pr-upload p)))
    (declare (type u32 up-gen cur-up))
    (when (or (/= (pbc-uploads bc) up-gen) (< cur-up (pbc-last-upload bc)))
      (present-bufcache-reset-ring)
      (setf (pbc-uploads bc) up-gen
            (pbc-last-upload bc) cur-up))
    (let ((base (present-stage-slot address bytes))
          (free #xFFFFFFFF)
          (grow #xFFFFFFFF))
      (declare (type u32 base free grow))
      (when (> (pbc-active bc) 0)
        (dotimes (k 4)
          (let ((s (logand (+ base k) (+present-bufcache-mask+))))
            (declare (type u32 s))
            (if (= (aref (pbc-valid bc) s) 1)
                (when (and (= (aref (pbc-address bc) s) address)
                           (< (aref (pbc-offset bc) s) cur-up))
                  (if (>= (aref (pbc-bytes bc) s) bytes)
                      (progn
                        (setf (pbc-hits bc) (+ (pbc-hits bc) 1)
                              *present-input-hits* (+ *present-input-hits* 1))
                        (return-from present-bufcache-lookup (values (aref (pbc-offset bc) s) s)))
                      (when (= grow #xFFFFFFFF)
                        (setq grow s))))
                (when (= free #xFFFFFFFF)
                  (setq free s))))))
      (setf (pbc-misses bc) (+ (pbc-misses bc) 1))
      (values #xFFFFFFFF (cond ((/= grow #xFFFFFFFF) grow)
                               ((/= free #xFFFFFFFF) free)
                               (t base))))))

(defun present-bufcache-store (p address bytes at slot)
  "Store staged guest buffer (ADDRESS, BYTES) -> upload offset AT in *PRESENT-BUFCACHE* at SLOT."
  (declare (type present p) (type u64 address) (type u32 bytes at slot))
  (let* ((bc *present-bufcache*)
         (up-gen (pr-uploads p))
         (cur-up (pr-upload p)))
    (declare (type u32 up-gen cur-up))
    (when (or (/= (pbc-uploads bc) up-gen) (< cur-up (pbc-last-upload bc)))
      (present-bufcache-reset-ring)
      (setf (pbc-uploads bc) up-gen))
    (if (= (aref (pbc-valid bc) slot) 0)
        (setf (pbc-active bc) (+ (pbc-active bc) 1))
        (setf (pbc-evicts bc) (+ (pbc-evicts bc) 1)))
    (setf (aref (pbc-valid bc) slot) 1
          (aref (pbc-address bc) slot) address
          (aref (pbc-bytes bc) slot) bytes
          (aref (pbc-offset bc) slot) at
          (pbc-last-upload bc) cur-up
          (pbc-bloom bc) (logior (pbc-bloom bc) (present-range-bloom-mask address bytes)))
    at))

;;; ---- shared repacked vertex buffer cache (all backends, prefix-matched by element count) ------------------
(defmacro +present-vrepack-cap+ () 256)
(defmacro +present-vrepack-mask+ () 255)

(defstruct (present-vrepack (:conc-name pvr-))
  (valid (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (256)))
  (addr (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (256)))
  (gbytes (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (stride (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (code (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (elems (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (offset (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (uploads 0 :type (unsigned-byte 32))
  (last-upload 0 :type (unsigned-byte 32))
  (active 0 :type (unsigned-byte 32))
  (bloom 0 :type (unsigned-byte 64)))

(declaim (type present-vrepack *present-vrepack*))
(defparameter *present-vrepack* (make-present-vrepack))

(defun present-vrepack-reset-ring ()
  "Clear all cached repacked vertex buffer entries on host upload-ring reset."
  (let ((vr *present-vrepack*))
    (when (> (pvr-active vr) 0)
      (dotimes (i (+present-vrepack-cap+))
        (setf (aref (pvr-valid vr) i) 0))
      (setf (pvr-active vr) 0))
    (setf (pvr-bloom vr) 0))
  nil)

(defun present-vrepack-invalidate-range (address bytes bmask)
  "Invalidate cached repacked vertex buffers whose guest span overlaps [ADDRESS, ADDRESS + BYTES)."
  (declare (type u64 address bytes bmask))
  (let ((vr *present-vrepack*))
    (when (and (> (pvr-active vr) 0) (/= (logand (pvr-bloom vr) bmask) 0))
      (let ((end (if (> bytes (- #xFFFFFFFFFFFFFFFF address))
                     #xFFFFFFFFFFFFFFFF
                     (+ address bytes))))
        (declare (type u64 end))
        (dotimes (i (+present-vrepack-cap+))
          (when (= (aref (pvr-valid vr) i) 1)
            (let* ((ea (aref (pvr-addr vr) i))
                   (eb (aref (pvr-gbytes vr) i))
                   (ee (if (> (the u64 eb) (- #xFFFFFFFFFFFFFFFF ea))
                           #xFFFFFFFFFFFFFFFF
                           (+ ea (the u64 eb)))))
              (declare (type u64 ea ee) (type u32 eb))
              (when (and (< ea end) (< address ee))
                (setf (aref (pvr-valid vr) i) 0
                      (pvr-active vr) (- (pvr-active vr) 1))))))
        (when (= (pvr-active vr) 0)
          (setf (pvr-bloom vr) 0)))))
  nil)

(defun present-vrepack-slot (gbase stride code)
  (declare (type u64 gbase) (type u32 stride code))
  (logand (logxor (wrap 32 (ash gbase -4))
                  (wrap 32 (ash gbase -14))
                  (wrap 32 (* stride #x9E3779B1))
                  (wrap 32 (* code #x85EBCA6B)))
          (+present-vrepack-mask+)))

(defun present-vrepack-lookup (p gbase stride code elems)
  "Look up cached repacked vertex stream (GBASE, STRIDE, CODE) with >= ELEMS elements -> (values offset slot)."
  (declare (type present p) (type u64 gbase) (type u32 stride code elems))
  (let* ((vr *present-vrepack*)
         (up-gen (pr-uploads p))
         (cur-up (pr-upload p)))
    (declare (type u32 up-gen cur-up))
    (when (or (/= (pvr-uploads vr) up-gen) (< cur-up (pvr-last-upload vr)))
      (present-vrepack-reset-ring)
      (setf (pvr-uploads vr) up-gen
            (pvr-last-upload vr) cur-up))
    (let ((base (present-vrepack-slot gbase stride code))
          (free #xFFFFFFFF)
          (same #xFFFFFFFF))
      (declare (type u32 base free same))
      (when (> (pvr-active vr) 0)
        (dotimes (k 4)
          (let ((s (logand (+ base k) (+present-vrepack-mask+))))
            (declare (type u32 s))
            (if (= (aref (pvr-valid vr) s) 1)
                (when (and (= (aref (pvr-addr vr) s) gbase)
                           (= (aref (pvr-stride vr) s) stride)
                           (= (aref (pvr-code vr) s) code)
                           (< (aref (pvr-offset vr) s) cur-up))
                  (if (>= (aref (pvr-elems vr) s) elems)
                      (return-from present-vrepack-lookup (values (aref (pvr-offset vr) s) s))
                      (when (= same #xFFFFFFFF)
                        (setq same s))))
                (when (= free #xFFFFFFFF)
                  (setq free s))))))
      (values #xFFFFFFFF (cond ((/= same #xFFFFFFFF) same)
                               ((/= free #xFFFFFFFF) free)
                               (t base))))))

(defun present-vrepack-store (p gbase gbytes stride code elems at slot)
  "Store repacked vertex stream (GBASE, GBYTES, STRIDE, CODE, ELEMS) -> upload offset AT at SLOT."
  (declare (type present p) (type u64 gbase) (type u32 gbytes stride code elems at slot))
  (let* ((vr *present-vrepack*)
         (up-gen (pr-uploads p))
         (cur-up (pr-upload p)))
    (declare (type u32 up-gen cur-up))
    (when (or (/= (pvr-uploads vr) up-gen) (< cur-up (pvr-last-upload vr)))
      (present-vrepack-reset-ring)
      (setf (pvr-uploads vr) up-gen))
    (when (= (aref (pvr-valid vr) slot) 0)
      (setf (pvr-active vr) (+ (pvr-active vr) 1)))
    (setf (aref (pvr-valid vr) slot) 1
          (aref (pvr-addr vr) slot) gbase
          (aref (pvr-gbytes vr) slot) gbytes
          (aref (pvr-stride vr) slot) stride
          (aref (pvr-code vr) slot) code
          (aref (pvr-elems vr) slot) elems
          (aref (pvr-offset vr) slot) at
          (pvr-last-upload vr) cur-up
          (pvr-bloom vr) (logior (pvr-bloom vr) (present-range-bloom-mask gbase gbytes)))
    at))

;;; ---- indexed-draw max-vertex cache (shared across all backends) -------------------------------------------
;;; An index buffer's largest index holds for one upload epoch, as the staged copy of the buffer does: a program's
;;; processor writes the next frame's indices to the same place, and nobody hears of it.
(defmacro +present-ibmax-cap+ () 256)
(defmacro +present-ibmax-mask+ () 255)

(defstruct (present-ibmax (:conc-name ibmx-))
  (addr (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (256)))
  (icnt (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (elem (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (256)))
  (maxv (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (gen (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (epoch 1 :type (unsigned-byte 32))
  (uploads 0 :type (unsigned-byte 32))
  (bloom 0 :type (unsigned-byte 64)))

(declaim (type present-ibmax *present-ibmax*))
(defparameter *present-ibmax* (make-present-ibmax))

(defun present-ibmax-invalidate ()
  "Invalidate all cached index-buffer max-vertex entries in O(1)."
  (let* ((c *present-ibmax*)
         (e (wrap 32 (+ (ibmx-epoch c) 1))))
    (declare (type u32 e))
    (when (= e 0)
      (dotimes (i (+present-ibmax-cap+)) (setf (aref (ibmx-gen c) i) 0))
      (setq e 1))
    (setf (ibmx-epoch c) e
          (ibmx-bloom c) 0))
  nil)

(defun present-ibmax-invalidate-range (address bytes bmask)
  "Invalidate cached index-buffer max-vertex entries overlapping [ADDRESS, ADDRESS + BYTES)."
  (declare (type u64 address bytes bmask))
  (let ((c *present-ibmax*))
    (when (/= (logand (ibmx-bloom c) bmask) 0)
      (let ((ep (ibmx-epoch c))
            (end (if (> bytes (- #xFFFFFFFFFFFFFFFF address)) #xFFFFFFFFFFFFFFFF (+ address bytes))))
        (declare (type u32 ep) (type u64 end))
        (dotimes (i (+present-ibmax-cap+))
          (when (= (aref (ibmx-gen c) i) ep)
            (let* ((ea (aref (ibmx-addr c) i))
                   (eb (* (the u64 (aref (ibmx-icnt c) i)) (aref (ibmx-elem c) i)))
                   (ee (if (> eb (- #xFFFFFFFFFFFFFFFF ea)) #xFFFFFFFFFFFFFFFF (+ ea eb))))
              (declare (type u64 ea eb ee))
              (when (and (< ea end) (< address ee))
                (setf (aref (ibmx-gen c) i) 0))))))))
  nil)

(defun present-ibmax-slot (addr icnt elem)
  (declare (type u64 addr) (type u32 icnt elem))
  (logand (logxor (wrap 32 (ash addr -4)) (wrap 32 (ash addr -14)) icnt (ash elem 24))
          (+present-ibmax-mask+)))

(defun present-ibmax-lookup (p addr icnt elem)
  "Look up cached max index for (ADDR, ICNT, ELEM) in P's current upload epoch -> max index or #xFFFFFFFF on miss."
  (declare (type present p) (type u64 addr) (type u32 icnt elem))
  (unless (= (ibmx-uploads *present-ibmax*) (pr-uploads p))
    (present-ibmax-invalidate)
    (setf (ibmx-uploads *present-ibmax*) (pr-uploads p)))
  (let* ((c *present-ibmax*)
         (s (present-ibmax-slot addr icnt elem))
         (ep (ibmx-epoch c)))
    (declare (type u32 s ep))
    (if (and (= (aref (ibmx-gen c) s) ep)
             (= (aref (ibmx-addr c) s) addr)
             (= (aref (ibmx-icnt c) s) icnt)
             (= (aref (ibmx-elem c) s) elem))
        (aref (ibmx-maxv c) s)
        #xFFFFFFFF)))

(defun present-ibmax-store (addr icnt elem maxv)
  "Store cached max index MAXV for (ADDR, ICNT, ELEM) -> MAXV."
  (declare (type u64 addr) (type u32 icnt elem maxv))
  (let* ((c *present-ibmax*)
         (s (present-ibmax-slot addr icnt elem)))
    (declare (type u32 s))
    (setf (aref (ibmx-addr c) s) addr
          (aref (ibmx-icnt c) s) icnt
          (aref (ibmx-elem c) s) elem
          (aref (ibmx-maxv c) s) maxv
          (aref (ibmx-gen c) s) (ibmx-epoch c)
          (ibmx-bloom c) (logior (ibmx-bloom c) (present-range-bloom-mask addr (* (the u64 icnt) elem))))
    maxv))

;;; ---- shared per-unit texture-handle memoization cache (non-RT sampled textures) ----------------------------
(defmacro +present-tmemo-cap+ () 512)
(defmacro +present-tmemo-mask+ () 511)

(defstruct (present-tmemo (:conc-name ptm-))
  (handle (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (tag (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (frame (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (view (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (512)))
  (smp (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (512)))
  (gen (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (tk-tic (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (tk-frame (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (tk-gen (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (tk-kind (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (512)))
  (epoch 1 :type (unsigned-byte 32)))

(declaim (type present-tmemo *present-tmemo*))
(defparameter *present-tmemo* (make-present-tmemo))

(defun present-tmemo-invalidate ()
  "Invalidate all cached texture-unit handle resolutions and TIC numeric kinds in O(1)."
  (let* ((c *present-tmemo*)
         (e (wrap 32 (+ (ptm-epoch c) 1))))
    (declare (type u32 e))
    (when (= e 0)
      (dotimes (i (+present-tmemo-cap+))
        (setf (aref (ptm-gen c) i) 0
              (aref (ptm-tk-gen c) i) 0))
      (setq e 1))
    (setf (ptm-epoch c) e))
  nil)

(defun present-tkind-lookup (tic frame)
  "Look up cached TIC numeric kind (0..2) for (TIC, FRAME) -> kind or 255 on miss."
  (declare (type u32 tic frame))
  (let* ((c *present-tmemo*)
         (s (logand (logxor tic (ash tic -9)) (+present-tmemo-mask+)))
         (ep (ptm-epoch c)))
    (declare (type u32 s ep))
    (if (and (/= ep 0)
             (= (aref (ptm-tk-gen c) s) ep)
             (= (aref (ptm-tk-frame c) s) frame)
             (= (aref (ptm-tk-tic c) s) tic))
        (aref (ptm-tk-kind c) s)
        255)))

(defun present-tkind-store (tic frame kind)
  "Store cached TIC numeric kind KIND (0..2) for (TIC, FRAME) -> KIND."
  (declare (type u32 tic frame kind))
  (let* ((c *present-tmemo*)
         (s (logand (logxor tic (ash tic -9)) (+present-tmemo-mask+)))
         (ep (ptm-epoch c)))
    (declare (type u32 s ep))
    (when (= ep 0)
      (setq ep 1)
      (setf (ptm-epoch c) 1))
    (setf (aref (ptm-tk-tic c) s) tic
          (aref (ptm-tk-frame c) s) frame
          (aref (ptm-tk-kind c) s) (ldb (byte 8 0) kind)
          (aref (ptm-tk-gen c) s) ep))
  kind)

(defun present-tmemo-slot (handle tag)
  (declare (type u32 handle tag))
  (logand (logxor handle (ash handle -9) (wrap 32 (* tag #x9E3779B1)))
          (+present-tmemo-mask+)))

(defun present-tmemo-lookup (handle tag frame)
  "Look up cached (VIEW, SMP) for (HANDLE, TAG, FRAME) -> (values hit view smp)."
  (declare (type u32 handle tag frame))
  (let* ((c *present-tmemo*)
         (s (present-tmemo-slot handle tag))
         (ep (ptm-epoch c)))
    (declare (type u32 s ep))
    (if (and (/= ep 0)
             (= (aref (ptm-gen c) s) ep)
             (= (aref (ptm-frame c) s) frame)
             (= (aref (ptm-handle c) s) handle)
             (= (aref (ptm-tag c) s) tag))
        (values 1 (aref (ptm-view c) s) (aref (ptm-smp c) s))
        (values 0 0 0))))

(defun present-tmemo-store (handle tag frame view smp)
  "Store resolved (VIEW, SMP) for non-RT sampled texture (HANDLE, TAG, FRAME)."
  (declare (type u32 handle tag frame) (type u64 view smp))
  (let* ((c *present-tmemo*)
         (s (present-tmemo-slot handle tag))
         (ep (ptm-epoch c)))
    (declare (type u32 s ep))
    (when (= ep 0)
      (setq ep 1)
      (setf (ptm-epoch c) 1))
    (setf (aref (ptm-handle c) s) handle
          (aref (ptm-tag c) s) tag
          (aref (ptm-frame c) s) frame
          (aref (ptm-view c) s) view
          (aref (ptm-smp c) s) smp
          (aref (ptm-gen c) s) ep))
  nil)
