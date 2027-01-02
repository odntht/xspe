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

;; Shared presenter fence-wait caller site IDs (0..15) reported by maybe-prof-wait across VK, DX12, and Metal
(defconstant +pconc-wait-site-generic+     1 "present-gpu-wait (ZPASS, UMA, fallback)")
(defconstant +pconc-wait-site-rt-read+     2 "single RT / image / depth-stencil readback")
(defconstant +pconc-wait-site-rt-batch+    3 "coalesced RT (+ compute WB) readback flush")
(defconstant +pconc-wait-site-teardown+    4 "presenter close / shader & pipeline retirement")
(defconstant +pconc-wait-site-raster+      5 "raster / direct replay / helper compute wait")
(defconstant +pconc-wait-site-comp-wb+    10 "full compute SSBO writeback flush")
(defconstant +pconc-wait-site-comp-wb-sel+ 11 "selective/marked compute SSBO writeback flush")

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

(defun present-texture-sum (address bytes)
  "a checksum of all BYTES of guest memory at ADDRESS, each of them read"
  (declare (type u32 address bytes))
  (multiple-value-bind (crc ran) (texture-crc address bytes)
    (declare (type u32 crc ran))
    (if (= ran 1) (logior (ash (wrap 64 bytes) 32) crc) (present-texture-lanes address bytes))))

(defconstant +texture-sums+ 1024)              ; checksums kept, as many as a pair cache has textures (PAIR-TEXTURES); a power of two

(defstruct (texture-sums (:conc-name tsm-))
  "The checksums made last, each with the generation of its memory (HOST-MEM-WRITTEN) from before it was read"
  (address (make-array #.+texture-sums+ :element-type 'u32 :initial-element 0) :type (simple-array u32 (#.+texture-sums+)))
  (bytes (make-array #.+texture-sums+ :element-type 'u32 :initial-element 0) :type (simple-array u32 (#.+texture-sums+)))
  (written (make-array #.+texture-sums+ :element-type 'u64 :initial-element 0) :type (simple-array u64 (#.+texture-sums+)))
  (sum (make-array #.+texture-sums+ :element-type 'u64 :initial-element 0) :type (simple-array u64 (#.+texture-sums+)))
  (kept 0 :type u64)                     ; bytes that a kept checksum answered for
  (made 0 :type u64))                    ; bytes read
(declaim (type texture-sums *texture-sums*))
(defparameter *texture-sums* (make-texture-sums))

(defun present-texture-sums-kib (kept)
  "KiB of textures whose checksum was made (0), or taken as it was since nothing wrote them (1)"
  (declare (type u32 kept))
  (wrap 32 (ash (if (= kept 0) (tsm-made *texture-sums*) (tsm-kept *texture-sums*)) -10)))

(defun present-texture-hash (address bytes)
  "a checksum of all BYTES of guest memory at ADDRESS, to see that a texture changed. The bytes are read when the host tells
   that one of their pages was written since they were last read, or cannot tell"
  (declare (type u32 address bytes))
  (let* ((c *texture-sums*) (written (host-mem-written address bytes 0))
         (i (logand (logxor (ash address -7) (ash address -17) (ash bytes -7)) (- +texture-sums+ 1))))
    (declare (type u64 written) (type u32 i))
    (when (and (= (aref (tsm-written c) i) written) (/= written #xFFFFFFFFFFFFFFFF)
               (= (aref (tsm-address c) i) address) (= (aref (tsm-bytes c) i) bytes))
      (setf (tsm-kept c) (wrap 64 (+ (tsm-kept c) bytes)))
      (return-from present-texture-hash (aref (tsm-sum c) i)))
    (let ((sum (present-texture-sum address bytes)))
      (declare (type u64 sum))
      (setf (aref (tsm-address c) i) address (aref (tsm-bytes c) i) bytes (aref (tsm-written c) i) written
            (aref (tsm-sum c) i) sum (tsm-made c) (wrap 64 (+ (tsm-made c) bytes)))
      sum)))

(defmacro define-present-sampler-key (name)
  "Define (NAME gfx u) hashing the fields of sampler element U"
  (let ((fields (remove-if-not (lambda (f) (string= (symbol-name (gff-group f)) "SAMPLER"))
                               *gfx-fields*)))
    `(defun ,name (gfx u)
       "the hash of sampler U's fields"
       (declare (type gfx gfx) (type u8 u))
       (let ((h #xCBF29CE484222325))
         (declare (type (unsigned-byte 64) h))
         ,@(mapcar (lambda (f) `(setq h (present-mix h ,(gfx-field-bits f 'gfx 'u)))) fields)
         h))))

(define-present-sampler-key present-sampler-key)

(defun present-set-sampler (g u addr-u addr-v mag min &optional (max-lod 0.0))
  "populate sampler unit U of G with 2D address modes, filters, clamp-to-edge W, mipmap none, and MAX-LOD"
  (declare (type gfx g) (type u8 u addr-u addr-v mag min) (type single-float max-lod))
  (setf (gfx-ref g sampler u address-u) addr-u (gfx-ref g sampler u address-v) addr-v
        (gfx-ref g sampler u address-w) (gfx-code address-mode clamp-to-edge)
        (gfx-ref g sampler u mag-filter) mag (gfx-ref g sampler u min-filter) min
        (gfx-ref g sampler u mipmap-mode) (gfx-code mipmap-mode none) (gfx-ref g sampler u max-lod) max-lod)
  nil)

(defmacro define-present-key-fn (name fields-fn)
  "Define (NAME gfx): the key of the fields that FIELDS-FN returns, GFX-KEY-FORM's"
  `(defun ,name (gfx)
     "the hash of the fields of GFX a state object bakes"
     (declare (type gfx gfx))
     ,(gfx-key-form (funcall fields-fn) (lambda (f i) (gfx-field-bits f 'gfx i)))))

(define-gfx-state-copy present-copy-gfx "every field of SRC into DST")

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
  "Reset pipeline cache DOA table and MRU/kept slot hints on P."
  (declare (type present p))
  (setf (pr-pipe-last p) +gfxc-none+
        (pr-pipe-kept-slot p) +gfxc-none+
        (pr-pipe-count p) 0
        (pr-pipe-next p) 0)
  (unless (= (pr-pipe-tab p) 0)
    (host-gfxcache-reset (pr-pipe-tab p)))
  nil)

(defun present-retire-tabs-reset (p)
  "Reset all deferred retirement DOA queues on P."
  (declare (type present p))
  (unless (= (pr-pipe-retire-tab p) 0) (host-gfxcache-reset (pr-pipe-retire-tab p)))
  (unless (= (pr-pipe-retire-prev-tab p) 0) (host-gfxcache-reset (pr-pipe-retire-prev-tab p)))
  (unless (= (pr-pipe-retire-2-tab p) 0) (host-gfxcache-reset (pr-pipe-retire-2-tab p)))
  (unless (= (pr-mod-retire-tab p) 0) (host-gfxcache-reset (pr-mod-retire-tab p)))
  (unless (= (pr-mod-retire-prev-tab p) 0) (host-gfxcache-reset (pr-mod-retire-prev-tab p)))
  (setf (pr-pipe-retired-count p) 0 (pr-pipe-retired-prev-count p) 0 (pr-pipe-retired-2-count p) 0
        (pr-mod-retired-count p) 0 (pr-mod-retired-prev-count p) 0)
  nil)

(defun present-close-tables (p)
  "Close and release heap storage for all growable pipeline and retire-queue DOA tables on P."
  (declare (type present p))
  (unless (= (pr-pipe-tab p) 0) (host-gfxcache-close (pr-pipe-tab p)))
  (unless (= (pr-pipe-retire-tab p) 0) (host-gfxcache-close (pr-pipe-retire-tab p)))
  (unless (= (pr-pipe-retire-prev-tab p) 0) (host-gfxcache-close (pr-pipe-retire-prev-tab p)))
  (unless (= (pr-pipe-retire-2-tab p) 0) (host-gfxcache-close (pr-pipe-retire-2-tab p)))
  (unless (= (pr-mod-retire-tab p) 0) (host-gfxcache-close (pr-mod-retire-tab p)))
  (unless (= (pr-mod-retire-prev-tab p) 0) (host-gfxcache-close (pr-mod-retire-prev-tab p)))
  (setf (pr-pipe-tab p) 0 (pr-pipe-retire-tab p) 0 (pr-pipe-retire-prev-tab p) 0
        (pr-pipe-retire-2-tab p) 0 (pr-mod-retire-tab p) 0 (pr-mod-retire-prev-tab p) 0
        (pr-pipe-last p) +gfxc-none+ (pr-pipe-kept-slot p) +gfxc-none+
        (pr-pipe-count p) 0 (pr-pipe-next p) 0
        (pr-pipe-retired-count p) 0 (pr-pipe-retired-prev-count p) 0 (pr-pipe-retired-2-count p) 0
        (pr-mod-retired-count p) 0 (pr-mod-retired-prev-count p) 0)
  nil)

(defun present-targets-reset (p)
  "Reset render-target cache slots, hash tables, MRU hint, and probe counter on PRESENT P."
  (declare (type present p))
  (setf (pr-target-count p) 0 (pr-target-next p) 0 (pr-target-last p) (present-targets)
        (pr-target-stamp p) 0 (pr-target-probe-steps p) 0
        (pr-target-lost-n p) 0 (pr-target-lost-reads p) 0)
  (present-target-ht-reset p)
  (dotimes (i +present-target-lost-cap+)
    (setf (aref (pr-target-lost-addrs p) i) 0 (aref (pr-target-lost-said p) i) 0))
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
        (pr-pipe-hits p) 0 (pr-pipe-misses p) 0 (pr-pipe-created p) 0 (pr-pipe-evicted p) 0 (pr-pipe-create-ns p) 0
        (pr-pipe-frame-hits p) 0 (pr-pipe-frame-misses p) 0 (pr-pipe-frame-created p) 0
        (pr-pipe-frame-evicted p) 0 (pr-pipe-frame-create-ns p) 0
        (pr-pipe-last-hits p) 0 (pr-pipe-last-misses p) 0 (pr-pipe-last-created p) 0
        (pr-pipe-last-evicted p) 0 (pr-pipe-last-create-ns p) 0
        (pr-draws p) 0 (pr-clears p) 0 (pr-skipped p) 0 (pr-dyn-draws p) 0 (pr-dyn-emitted p) 0 (pr-dyn-skipped p) 0
        (pr-pic-image p) 0 (pr-pic-width p) 0
        (pr-pic-height p) 0 (pr-aspect-w p) 0 (pr-aspect-h p) 0
        (pr-place p) 0 (pr-in-flight p) 1 (pr-slot p) 0 (pr-upload-limit p) 0)
  (present-targets-reset p)
  (present-pipe-ht-reset p)
  (present-retire-tabs-reset p)
  (texrefusal-reset (pr-refusal p))
  (dotimes (i 8) (setf (aref (pr-skip-why p) i) 0))
  (dotimes (i 8) (setf (aref (pr-pass-color p) i) 0 (aref (pr-want-color p) i) 0))
  (dotimes (i (present-max-images)) (setf (aref (pr-sampled p) i) 0))
  (present-tmemo-invalidate)
  (present-dyn-hint-reset)
  (gfx-win-reset)
  (gfx-win-wb-reset)
  (gfx-so-reset)
  (present-wpg-set-hw 0)
  nil)

(defun present-upload-chunk-at (p at)
  "fill the upload space from AT within the active slot's range"
  (declare (type present p) (type u32 at))
  (let* ((chunk (max 1 (pr-upload-chunk p)))
         (k (floor at chunk))
         (chunk-end (* (1+ k) chunk)))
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
  "Put SLOT of guest ADDRESS into PR-TARGET-HT. The slots of one address stand in the chain in the order of their
   PR-TARGET-USE, the newest first, so that a lookup stops at its first match. For a SLOT that is in the table and
   was just used, the same: it moves to the front of its address. They share their home bucket, so they may change
   places, and the removal's backward shift keeps their order."
  (declare (type present p) (type u32 slot) (type u64 address))
  (let ((ht (pr-target-ht p))
        (b (present-target-hash-bucket address))
        (stamp (pr-target-stamp p))
        (carry slot))
    (declare (type u32 b stamp carry))
    (dotimes (step (present-target-ht-cap))
      (declare (ignore step))
      (let ((cur (aref ht b)))
        (declare (type u32 cur))
        (when (or (= cur (present-targets)) (= cur slot))
          (setf (aref ht b) carry)
          (return-from present-target-ht-insert nil))
        (when (and (= (aref (pr-target-address p) cur) address)
                   (<= (wrap 32 (- stamp (aref (pr-target-use p) carry)))
                       (wrap 32 (- stamp (aref (pr-target-use p) cur)))))
          (setf (aref ht b) carry carry cur)))
      (setq b (logand (1+ b) (present-target-ht-mask)))))
  nil)

(defun present-target-used (p slot)
  "SLOT's target was taken to be drawn to: from now on the newest of its address"
  (declare (type present p) (type u32 slot))
  (let ((stamp (wrap 32 (+ (pr-target-stamp p) 1)))
        (address (aref (pr-target-address p) slot)))
    (declare (type u32 stamp) (type u64 address))
    (setf (pr-target-stamp p) stamp (aref (pr-target-use p) slot) stamp)
    (unless (= address 0) (present-target-ht-insert p slot address)))
  nil)

(defun present-target-touch (p slot)
  "Refresh SLOT's LRU use stamp on read/sampling without changing per-address draw order"
  (declare (type present p) (type u32 slot))
  (when (< slot (pr-target-count p))
    (let ((stamp (wrap 32 (+ (pr-target-stamp p) 1))))
      (declare (type u32 stamp))
      (setf (pr-target-stamp p) stamp (aref (pr-target-use p) slot) stamp)))
  nil)

(defmacro present-ht-insert-slot (ht-expr bucket-expr slot-var cap-expr mask-expr empty-expr)
  "Linear-probe insert SLOT-VAR into open-addressed hash table HT-EXPR starting at BUCKET-EXPR."
  (let ((ht (gensym "HT")) (b (gensym "B")) (step (gensym "STEP")) (cur (gensym "CUR")) (done (gensym "DONE")))
    `(block ,done
       (let ((,ht ,ht-expr)
             (,b ,bucket-expr))
         (declare (type u32 ,b))
         (dotimes (,step ,cap-expr)
           (declare (ignore ,step))
           (let ((,cur (aref ,ht ,b)))
             (declare (type u32 ,cur))
             (when (or (= ,cur ,empty-expr) (= ,cur ,slot-var))
               (setf (aref ,ht ,b) ,slot-var)
               (return-from ,done nil)))
           (setq ,b (logand (+ ,b 1) ,mask-expr)))))))

(defmacro present-ht-remove-slot (ht-expr bucket-expr slot-var cap-expr mask-expr empty-expr (e-var home-expr))
  "Backward-shift delete SLOT-VAR from open-addressed hash table HT-EXPR starting at BUCKET-EXPR."
  (let ((ht (gensym "HT")) (b (gensym "B")) (hole (gensym "HOLE")) (step (gensym "STEP"))
        (cur (gensym "CUR")) (cur-b (gensym "CURB")) (home (gensym "HOME"))
        (dcur (gensym "DCUR")) (dhole (gensym "DHOLE")) (done (gensym "DONE")))
    `(block ,done
       (let ((,ht ,ht-expr)
             (,b ,bucket-expr)
             (,hole ,cap-expr))
         (declare (type u32 ,b ,hole))
         (dotimes (,step ,cap-expr)
           (declare (ignore ,step))
           (let ((,cur (aref ,ht ,b)))
             (declare (type u32 ,cur))
             (when (= ,cur ,empty-expr) (return-from ,done nil))
             (when (= ,cur ,slot-var) (setq ,hole ,b) (return)))
           (setq ,b (logand (+ ,b 1) ,mask-expr)))
         (when (< ,hole ,cap-expr)
           (setf (aref ,ht ,hole) ,empty-expr)
           (let ((,cur-b (logand (+ ,hole 1) ,mask-expr)))
             (declare (type u32 ,cur-b))
             (dotimes (,step ,cap-expr)
               (declare (ignore ,step))
               (let ((,e-var (aref ,ht ,cur-b)))
                 (declare (type u32 ,e-var))
                 (when (= ,e-var ,empty-expr) (return))
                 (let* ((,home ,home-expr)
                        (,dcur (logand (- ,cur-b ,home) ,mask-expr))
                        (,dhole (logand (- ,hole ,home) ,mask-expr)))
                   (declare (type u32 ,home ,dcur ,dhole))
                   (when (< ,dhole ,dcur)
                     (setf (aref ,ht ,hole) ,e-var
                           (aref ,ht ,cur-b) ,empty-expr
                           ,hole ,cur-b))))
               (setq ,cur-b (logand (+ ,cur-b 1) ,mask-expr)))))))))

(defmacro do-present-ht-probe ((slot-var ht-expr bucket-expr cap-expr mask-expr empty-expr &key on-step) &body body)
  "Linear-probe open-addressed hash table HT-EXPR from BUCKET-EXPR, binding SLOT-VAR until EMPTY-EXPR."
  (let ((ht (gensym "HT")) (b (gensym "B")) (step (gensym "STEP")))
    `(let ((,ht ,ht-expr)
           (,b ,bucket-expr))
       (declare (type u32 ,b))
       (dotimes (,step ,cap-expr)
         (declare (ignore ,step))
         ,@(when on-step (list on-step))
         (let ((,slot-var (aref ,ht ,b)))
           (declare (type u32 ,slot-var))
           (when (= ,slot-var ,empty-expr) (return))
           ,@body)
         (setq ,b (logand (+ ,b 1) ,mask-expr))))))

(defun present-target-ht-remove (p slot address)
  "Remove SLOT for guest ADDRESS from PR-TARGET-HT using backward-shift deletion."
  (declare (type present p) (type u32 slot) (type u64 address))
  (present-ht-remove-slot (pr-target-ht p) (present-target-hash-bucket address)
                          slot (present-target-ht-cap) (present-target-ht-mask) (present-targets)
                          (e (present-target-hash-bucket (aref (pr-target-address p) e))))
  nil)

(defun present-target-img-ht-insert (p slot image)
  "Insert SLOT for host IMAGE into PR-TARGET-IMG-HT."
  (declare (type present p) (type u32 slot image))
  (present-ht-insert-slot (pr-target-img-ht p) (present-target-hash-bucket image)
                          slot (present-target-ht-cap) (present-target-ht-mask) (present-targets))
  nil)

(defun present-target-img-ht-remove (p slot image)
  "Remove SLOT for host IMAGE from PR-TARGET-IMG-HT using backward-shift deletion."
  (declare (type present p) (type u32 slot image))
  (present-ht-remove-slot (pr-target-img-ht p) (present-target-hash-bucket image)
                          slot (present-target-ht-cap) (present-target-ht-mask) (present-targets)
                          (e (present-target-hash-bucket (aref (pr-target-image p) e))))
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
  (do-present-ht-probe (i (pr-target-ht p) (present-target-hash-bucket address)
                        (present-target-ht-cap) (present-target-ht-mask) (present-targets)
                        :on-step (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1)))
    (when (and (= (aref (pr-target-address p) i) address) (= (aref (pr-target-format p) i) format)
               (= (aref (pr-target-width p) i) width) (= (aref (pr-target-height p) i) height))
      (setf (pr-target-last p) i)
      (return-from present-target-find-slot i)))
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
    (do-present-ht-probe (i (pr-target-ht p) (present-target-hash-bucket address)
                          (present-target-ht-cap) (present-target-ht-mask) (present-targets)
                          :on-step (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1)))
      (when (and (= (aref (pr-target-address p) i) address)
                 (/= (aref (pr-target-image p) i) 0))
        (return-from present-target-at (1+ i)))))
  0)

(defun present-color-target-at (p address)
  "1-based most-recently-used colour render target slot at guest ADDRESS, or 0 for none"
  (declare (type present p) (type u64 address))
  (unless (= address 0)
    (do-present-ht-probe (i (pr-target-ht p) (present-target-hash-bucket address)
                          (present-target-ht-cap) (present-target-ht-mask) (present-targets)
                          :on-step (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1)))
      (when (and (= (aref (pr-target-address p) i) address)
                 (/= (aref (pr-target-image p) i) 0)
                 (= (present-surface-depth-p (aref (pr-target-format p) i)) 0))
        (return-from present-color-target-at (1+ i)))))
  0)

(defun present-depth-target-at (p address)
  "1-based most-recently-used depth render target slot at guest ADDRESS, or 0 for none"
  (declare (type present p) (type u64 address))
  (unless (= address 0)
    (do-present-ht-probe (i (pr-target-ht p) (present-target-hash-bucket address)
                          (present-target-ht-cap) (present-target-ht-mask) (present-targets)
                          :on-step (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1)))
      (when (and (= (aref (pr-target-address p) i) address)
                 (/= (aref (pr-target-image p) i) 0)
                 (/= (present-surface-depth-p (aref (pr-target-format p) i)) 0))
        (return-from present-depth-target-at (1+ i)))))
  0)

(defun present-target-at-sized (p address w h aspect)
  "1-based MRU render target slot at ADDRESS matching ASPECT (0 any, 1 colour, 2 depth),
   preferring exact (W, H) dimensions over an aliased target of another size.
   PR-TARGET-HT keeps each address newest-first, so the first exact match stops in O(1)."
  (declare (type present p) (type u64 address) (type u32 w h aspect))
  (let ((fallback 0))
    (declare (type u32 fallback))
    (unless (= address 0)
      (do-present-ht-probe (i (pr-target-ht p) (present-target-hash-bucket address)
                            (present-target-ht-cap) (present-target-ht-mask) (present-targets)
                            :on-step (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1)))
        (when (and (= (aref (pr-target-address p) i) address)
                   (/= (aref (pr-target-image p) i) 0)
                   (or (= aspect 0)
                       (and (= aspect 1) (= (present-surface-depth-p (aref (pr-target-format p) i)) 0))
                       (and (= aspect 2) (/= (present-surface-depth-p (aref (pr-target-format p) i)) 0))))
          (when (or (= w 0) (= h 0)
                    (and (= (aref (pr-target-width p) i) w)
                         (= (aref (pr-target-height p) i) h)))
            (return-from present-target-at-sized (1+ i)))
          (when (= fallback 0)
            (setq fallback (1+ i))))))
    fallback))

(defun present-color-target-image (p address)
  "Image id of the colour render target at guest ADDRESS when P is open, or 0 for none"
  (declare (type present p) (type u64 address))
  (let ((slot (if (= (pr-open p) 0) 0 (present-color-target-at p address))))
    (declare (type u32 slot))
    (if (= slot 0) 0 (aref (pr-target-image p) (1- slot)))))

(defun present-has-target-image-p (p image)
  "Non-nil when presenter P currently tracks IMAGE in PR-TARGET-IMAGE"
  (declare (type present p) (type u32 image))
  (unless (= image 0)
    (do-present-ht-probe (i (pr-target-img-ht p) (present-target-hash-bucket image)
                          (present-target-ht-cap) (present-target-ht-mask) (present-targets)
                          :on-step (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1)))
      (when (= (aref (pr-target-image p) i) image)
        (return-from present-has-target-image-p t))))
  nil)

(defun present-target-touch-image (p image)
  "Refresh LRU use stamp for host IMAGE if tracked as a render target -> 1 if found, else 0"
  (declare (type present p) (type u32 image))
  (unless (= image 0)
    (do-present-ht-probe (i (pr-target-img-ht p) (present-target-hash-bucket image)
                          (present-target-ht-cap) (present-target-ht-mask) (present-targets)
                          :on-step (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1)))
      (when (= (aref (pr-target-image p) i) image)
        (present-target-touch p i)
        (return-from present-target-touch-image 1))))
  0)

(defun present-target-active-p (p image)
  "1 when host IMAGE is currently bound or staged as an active pass attachment on P, else 0"
  (declare (type present p) (type u32 image))
  (when (= image 0) (return-from present-target-active-p 0))
  (when (= (pr-pass-depth p) image) (return-from present-target-active-p 1))
  (dotimes (k (min 8 (pr-pass-count p)))
    (when (= (aref (pr-pass-color p) k) image)
      (return-from present-target-active-p 1)))
  (dotimes (k 8)
    (when (= (aref (pr-want-color p) k) image)
      (return-from present-target-active-p 1)))
  0)

(defun present-target-oldest (p)
  "the slot whose target was used longest ago: among those in the table (the caller may make room before it is full): one without an
   image first, then the least recently used one that no pass holds"
  (declare (type present p))
  (let ((slot 0) (age 0) (found 0) (fb-slot 0) (fb-age 0) (stamp (pr-target-stamp p)))
    (declare (type u32 slot age fb-slot fb-age stamp) (type u1 found))
    (dotimes (i (pr-target-count p))
      (let ((img (aref (pr-target-image p) i)))
        (declare (type u32 img))
        (when (= img 0) (return-from present-target-oldest i))
        (let ((a (wrap 32 (- stamp (aref (pr-target-use p) i)))))
          (declare (type u32 a))
          (when (or (= i 0) (> a fb-age)) (setq fb-slot i fb-age a))
          (when (and (= (present-target-active-p p img) 0)
                     (or (= found 0) (> a age)))
            (setq slot i age a found 1)))))
    (if (= found 1) slot fb-slot)))

(defun present-target-record-lost-addr (p address)
  "Record ADDRESS in P's dropped-unsaved address set (up to +PRESENT-TARGET-LOST-CAP+ entries)"
  (declare (type present p) (type u64 address))
  (unless (= address 0)
    (let ((n (pr-target-lost-n p)))
      (declare (type u8 n))
      (dotimes (i n)
        (when (= (aref (pr-target-lost-addrs p) i) address)
          (return-from present-target-record-lost-addr nil)))
      (when (< n +present-target-lost-cap+)
        (setf (aref (pr-target-lost-addrs p) n) address
              (aref (pr-target-lost-said p) n) 0
              (pr-target-lost-n p) (1+ n)))))
  nil)

(defun present-target-clear-lost-addr (p address)
  "Remove ADDRESS from P's dropped-unsaved address set when a new target is stored there"
  (declare (type present p) (type u64 address))
  (let ((n (pr-target-lost-n p)))
    (declare (type u8 n))
    (when (and (> n 0) (/= address 0))
      (dotimes (i n)
        (when (= (aref (pr-target-lost-addrs p) i) address)
          (let ((last (1- n)))
            (declare (type u8 last))
            (when (< i last)
              (setf (aref (pr-target-lost-addrs p) i) (aref (pr-target-lost-addrs p) last)
                    (aref (pr-target-lost-said p) i) (aref (pr-target-lost-said p) last)))
            (setf (aref (pr-target-lost-addrs p) last) 0
                  (aref (pr-target-lost-said p) last) 0
                  (pr-target-lost-n p) last))
          (return-from present-target-clear-lost-addr nil)))))
  nil)

(defun present-target-check-lost (p address)
  "Note a texture or CPU read of ADDRESS whose render target gave way unsaved, saying each address once -> 1 if lost, else 0"
  (declare (type present p) (type u64 address))
  (let ((n (pr-target-lost-n p)))
    (declare (type u8 n))
    (when (and (> n 0) (/= address 0))
      (dotimes (i n)
        (when (= (aref (pr-target-lost-addrs p) i) address)
          (setf (pr-target-lost-reads p) (wrap 32 (+ (pr-target-lost-reads p) 1)))
          (when (= (aref (pr-target-lost-said p) i) 0)
            (setf (aref (pr-target-lost-said p) i) 1)
            (host-write-string "present: address #x")
            (host-write-hex address 8)
            (host-write-string " was read after its render target gave way unsaved")
            (host-newline))
          (return-from present-target-check-lost 1)))))
  0)

(defun present-target-lose (p slot)
  "SLOT's target gives way: one that was drawn and never written back is counted, and said the first time"
  (declare (type present p) (type u32 slot))
  (when (= (aref (pr-target-new p) slot) 1)
    (present-target-record-lost-addr p (aref (pr-target-address p) slot))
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
    (present-target-clear-lost-addr p address)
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
            (aref (pr-target-pitch p) slot) 0 (aref (pr-target-new p) slot) 0 (aref (pr-target-offset p) slot) 0
            (aref (pr-target-use p) slot) stamp
            (pr-target-last p) slot))
    (unless (= address 0) (present-target-ht-insert p slot address))
    (unless (= image 0) (present-target-img-ht-insert p slot image))
    evicted))

(defun present-target-table-drop-slot (p i)
  "Remove slot I from presenter P's render-target table by swapping with the last entry and updating both hash tables."
  (declare (type present p) (type u32 i))
  (let ((address (aref (pr-target-address p) i))
        (image (aref (pr-target-image p) i))
        (last (- (pr-target-count p) 1)))
    (declare (type u64 address) (type u32 image last))
    (unless (= address 0) (present-target-ht-remove p i address))
    (unless (= image 0) (present-target-img-ht-remove p i image))
    (when (< i last)
      (let ((laddr (aref (pr-target-address p) last))
            (limg (aref (pr-target-image p) last)))
        (declare (type u64 laddr) (type u32 limg))
        (unless (= laddr 0) (present-target-ht-remove p last laddr))
        (unless (= limg 0) (present-target-img-ht-remove p last limg))))
    (when (or (= (pr-target-last p) i) (= (pr-target-last p) last))
      (setf (pr-target-last p) (present-targets)))
    (setf (aref (pr-target-address p) i) (aref (pr-target-address p) last)
          (aref (pr-target-format p) i) (aref (pr-target-format p) last)
          (aref (pr-target-width p) i) (aref (pr-target-width p) last)
          (aref (pr-target-height p) i) (aref (pr-target-height p) last)
          (aref (pr-target-image p) i) (aref (pr-target-image p) last)
          (aref (pr-target-layers p) i) (aref (pr-target-layers p) last)
          (aref (pr-target-pitch p) i) (aref (pr-target-pitch p) last)
          (aref (pr-target-new p) i) (aref (pr-target-new p) last)
          (aref (pr-target-offset p) i) (aref (pr-target-offset p) last)
          (aref (pr-target-use p) i) (aref (pr-target-use p) last)
          (aref (pr-target-image p) last) 0 (aref (pr-target-address p) last) 0
          (aref (pr-target-layers p) last) 1 (aref (pr-target-use p) last) 0
          (pr-target-count p) last)
    (when (< i last)
      (let ((naddr (aref (pr-target-address p) i))
            (nimg (aref (pr-target-image p) i)))
        (declare (type u64 naddr) (type u32 nimg))
        (unless (= naddr 0) (present-target-ht-insert p i naddr))
        (unless (= nimg 0) (present-target-img-ht-insert p i nimg))))
    (when (>= (pr-target-next p) (max 1 last)) (setf (pr-target-next p) 0)))
  nil)

(defun present-target-drawn (p address width height format pitch)
  "the GPU wrote the target of this shape at guest ADDRESS: a write-back has something new to store, its rows PITCH
   bytes apart (0: packed). Targets of another shape there are older than it, and nothing of theirs is stored -> its
   slot + 1, 0 for none"
  (declare (type present p) (type u64 address) (type u32 width height format pitch))
  (let ((slot 0))
    (declare (type u32 slot))
    (unless (= address 0)
      (do-present-ht-probe (i (pr-target-ht p) (present-target-hash-bucket address)
                            (present-target-ht-cap) (present-target-ht-mask) (present-targets)
                            :on-step (setf (pr-target-probe-steps p) (+ (pr-target-probe-steps p) 1)))
        (when (= (aref (pr-target-address p) i) address)
          (if (and (= (aref (pr-target-width p) i) width) (= (aref (pr-target-height p) i) height)
                   (= (aref (pr-target-format p) i) format))
              (setf (aref (pr-target-pitch p) i) pitch (aref (pr-target-new p) i) 1 slot (1+ i))
              (setf (aref (pr-target-new p) i) 0)))))
    slot))

(defun present-align (p)
  (declare (type present p))
  (setf (pr-upload p) (logand (+ (pr-upload p) 15) (lognot 15)))
  (pr-upload p))

(defun present-reset-vertex-input (pg)
  "reset all 16 vertex attributes and bindings of pipeline state PG to disabled/default"
  (declare (type gfx pg))
  (dotimes (i 16)
    (setf (gfx-ref pg vertex-attribute i enable) 0 (gfx-ref pg vertex-attribute i binding) 0
          (gfx-ref pg vertex-attribute i format) 0 (gfx-ref pg vertex-attribute i offset) 0
          (gfx-ref pg vertex-binding i stride) 0
          (gfx-ref pg vertex-binding i input-rate) (gfx-code input-rate vertex)
          (gfx-ref pg vertex-binding i divisor) 1))
  nil)

(defun present-depth-aliased-p (g n daddr)
  "1 when depth address DADDR aliases an active colour attachment (dummy depth surface)"
  (declare (type gfx g) (type u32 n) (type u64 daddr))
  (when (= daddr 0)
    (return-from present-depth-aliased-p 0))
  (dotimes (i n 0)
    (when (= (gfx-ref g attachment i address) daddr)
      (return 1))))

;; Unified growable DOA pipeline cache column layout (u64_stride = 7, u32_stride = 0, n_ht = 1).
;; Estimated host driver PSO footprint per entry = 16 KiB; upper ceiling derived from host RAM / 32.
(defconstant +pipe-col-key+ 0)
(defconstant +pipe-col-handle+ 1)
(defconstant +pipe-col-vs+ 2)
(defconstant +pipe-col-fs+ 3)
(defconstant +pipe-col-tcs+ 4)
(defconstant +pipe-col-tes+ 5)
(defconstant +pipe-col-gs+ 6)
(defconstant +pipe-u64-stride+ 7)
(defconstant +pipe-est-obj-bytes+ 16384)
(defconstant +pipe-ram-div+ 32)
(defconstant +pipe-init-cap+ 256)
(defconstant +retire-init-cap+ 64)

(defun present-pipe-ensure (p)
  "Lazily open the growable DOA pipeline cache table on P -> table ID."
  (declare (type present p))
  (let ((tab (pr-pipe-tab p)))
    (declare (type u32 tab))
    (when (= tab 0)
      (setq tab (host-gfxcache-open +pipe-u64-stride+ 0 1 +pipe-init-cap+ +pipe-est-obj-bytes+ +pipe-ram-div+))
      (setf (pr-pipe-tab p) tab))
    tab))

(defun present-retire-q-ensure (tab-val)
  "Ensure a growable DOA handle-retirement queue table is open -> table ID."
  (declare (type u32 tab-val))
  (if (= tab-val 0)
      (host-gfxcache-open 1 0 0 +retire-init-cap+ 0 128)
      tab-val))

(defun present-pipe-retire-ensure (p)
  (declare (type present p))
  (let ((tab (present-retire-q-ensure (pr-pipe-retire-tab p))))
    (declare (type u32 tab))
    (setf (pr-pipe-retire-tab p) tab)
    tab))

(defun present-pipe-retire-prev-ensure (p)
  (declare (type present p))
  (let ((tab (present-retire-q-ensure (pr-pipe-retire-prev-tab p))))
    (declare (type u32 tab))
    (setf (pr-pipe-retire-prev-tab p) tab)
    tab))

(defun present-pipe-retire-2-ensure (p)
  (declare (type present p))
  (let ((tab (present-retire-q-ensure (pr-pipe-retire-2-tab p))))
    (declare (type u32 tab))
    (setf (pr-pipe-retire-2-tab p) tab)
    tab))

(defun present-mod-retire-ensure (p)
  (declare (type present p))
  (let ((tab (present-retire-q-ensure (pr-mod-retire-tab p))))
    (declare (type u32 tab))
    (setf (pr-mod-retire-tab p) tab)
    tab))

(defun present-mod-retire-prev-ensure (p)
  (declare (type present p))
  (let ((tab (present-retire-q-ensure (pr-mod-retire-prev-tab p))))
    (declare (type u32 tab))
    (setf (pr-mod-retire-prev-tab p) tab)
    tab))

(defun present-pipe-cap (p)
  "Current allocated capacity of P's pipeline cache table."
  (declare (type present p))
  (let ((tab (pr-pipe-tab p)))
    (declare (type u32 tab))
    (if (= tab 0) 0 (host-gfxcache-cap tab))))

(defun present-pipe-live (p)
  "Current count of live cached pipelines on P."
  (declare (type present p))
  (let ((tab (pr-pipe-tab p)))
    (declare (type u32 tab))
    (if (= tab 0) 0 (host-gfxcache-live tab))))

(defun present-pipe-budget (p)
  "Active memory ceiling in bytes for P's pipeline cache (derived from probed host RAM)."
  (declare (type present p))
  (host-gfxcache-budget (present-pipe-ensure p)))

(defun present-pipe-set-budget (p max-bytes)
  "Set memory ceiling MAX-BYTES on P's pipeline cache (0 restores host-RAM-derived default)."
  (declare (type present p) (type u64 max-bytes))
  (host-gfxcache-set-budget (present-pipe-ensure p) max-bytes)
  nil)

(defun present-pipe-entry-bytes (p)
  "Accounted memory bytes per entry in P's pipeline cache."
  (declare (type present p))
  (host-gfxcache-entry-bytes (present-pipe-ensure p)))

(defun present-pipe-key-at (p slot)
  "Pipeline key stored at SLOT on P (0 if invalid)."
  (declare (type present p) (type u32 slot))
  (let ((tab (pr-pipe-tab p)))
    (declare (type u32 tab))
    (if (= tab 0) 0 (host-gfxcache-get64 tab slot +pipe-col-key+))))

(defun present-pipe-handle-at (p slot)
  "Pipeline handle stored at SLOT on P (0 if invalid/freed)."
  (declare (type present p) (type u32 slot))
  (let ((tab (pr-pipe-tab p)))
    (declare (type u32 tab))
    (if (= tab 0) 0 (host-gfxcache-get64 tab slot +pipe-col-handle+))))

(defun present-pipe-alive-p (p slot)
  "1 when pipeline SLOT on P is occupied, else 0."
  (declare (type present p) (type u32 slot))
  (let ((tab (pr-pipe-tab p)))
    (declare (type u32 tab))
    (if (= tab 0) 0 (host-gfxcache-alive tab slot))))

(defun present-pipe-last-frame-at (p slot)
  "Frame counter when pipeline SLOT on P was last used."
  (declare (type present p) (type u32 slot))
  (let ((tab (pr-pipe-tab p)))
    (declare (type u32 tab))
    (if (= tab 0) 0 (host-gfxcache-last-frame tab slot))))

(defun present-pipe-retired-at (p i)
  "Retired pipeline handle at index I of current frame's retire queue on P."
  (declare (type present p) (type u32 i))
  (let ((tab (pr-pipe-retire-tab p)))
    (declare (type u32 tab))
    (if (= tab 0) 0 (host-gfxcache-get64 tab i 0))))

(defun present-pipe-retired-prev-at (p i)
  "Retired pipeline handle at index I of previous frame's retire queue on P."
  (declare (type present p) (type u32 i))
  (let ((tab (pr-pipe-retire-prev-tab p)))
    (declare (type u32 tab))
    (if (= tab 0) 0 (host-gfxcache-get64 tab i 0))))

(defun present-pipe-retired-2-at (p i)
  "Retired pipeline handle at index I of two-frames-ago retire queue on P."
  (declare (type present p) (type u32 i))
  (let ((tab (pr-pipe-retire-2-tab p)))
    (declare (type u32 tab))
    (if (= tab 0) 0 (host-gfxcache-get64 tab i 0))))

(defun present-mod-retired-at (p i)
  "Retired shader module handle at index I of current frame's retire queue on P."
  (declare (type present p) (type u32 i))
  (let ((tab (pr-mod-retire-tab p)))
    (declare (type u32 tab))
    (if (= tab 0) 0 (host-gfxcache-get64 tab i 0))))

(defun present-mod-retired-prev-at (p i)
  "Retired shader module handle at index I of previous frame's retire queue on P."
  (declare (type present p) (type u32 i))
  (let ((tab (pr-mod-retire-prev-tab p)))
    (declare (type u32 tab))
    (if (= tab 0) 0 (host-gfxcache-get64 tab i 0))))

(defun present-pipe-retire-push (p handle)
  "Append pipeline HANDLE to P's growable retire queue -> 1 on success, 0 on zero handle or OOM."
  (declare (type present p) (type u64 handle))
  (when (= handle 0) (return-from present-pipe-retire-push 0))
  (let* ((tab (present-pipe-retire-ensure p))
         (cnt (host-gfxcache-qpush tab handle)))
    (declare (type u32 tab cnt))
    (when (= cnt 0) (return-from present-pipe-retire-push 0))
    (setf (pr-pipe-retired-count p) cnt)
    1))

(defun present-mod-retire-push (p handle)
  "Append shader module HANDLE to P's growable retire queue -> 1 on success, 0 on zero handle or OOM."
  (declare (type present p) (type u64 handle))
  (when (= handle 0) (return-from present-mod-retire-push 0))
  (let* ((tab (present-mod-retire-ensure p))
         (cnt (host-gfxcache-qpush tab handle)))
    (declare (type u32 tab cnt))
    (when (= cnt 0) (return-from present-mod-retire-push 0))
    (setf (pr-mod-retired-count p) cnt)
    1))

(defun present-pipe-note-hit (p)
  "Count a pipeline cache hit in cumulative and current-frame counters on P."
  (declare (type present p))
  (setf (pr-pipe-hits p) (wrap 64 (+ (pr-pipe-hits p) 1))
        (pr-pipe-frame-hits p) (wrap 64 (+ (pr-pipe-frame-hits p) 1)))
  nil)

(defun present-pipe-note-miss (p)
  "Count a pipeline cache miss in cumulative and current-frame counters on P."
  (declare (type present p))
  (setf (pr-pipe-misses p) (wrap 64 (+ (pr-pipe-misses p) 1))
        (pr-pipe-frame-misses p) (wrap 64 (+ (pr-pipe-frame-misses p) 1)))
  nil)

(defun present-pipe-note-created (p ns)
  "Count a newly created host pipeline taking NS nanoseconds on P."
  (declare (type present p) (type u64 ns))
  (setf (pr-pipe-created p) (wrap 64 (+ (pr-pipe-created p) 1))
        (pr-pipe-frame-created p) (wrap 64 (+ (pr-pipe-frame-created p) 1))
        (pr-pipe-create-ns p) (wrap 64 (+ (pr-pipe-create-ns p) ns))
        (pr-pipe-frame-create-ns p) (wrap 64 (+ (pr-pipe-frame-create-ns p) ns)))
  nil)

(defun present-pipe-note-evicted (p)
  "Count an evicted cached pipeline in cumulative and current-frame counters on P."
  (declare (type present p))
  (setf (pr-pipe-evicted p) (wrap 64 (+ (pr-pipe-evicted p) 1))
        (pr-pipe-frame-evicted p) (wrap 64 (+ (pr-pipe-frame-evicted p) 1)))
  nil)

(defun present-pipe-frame-roll (p)
  "Snapshot current-frame pipeline counters into last-frame, reset per-frame accumulators, and advance LRU frame clock."
  (declare (type present p))
  (setf (pr-pipe-last-hits p) (pr-pipe-frame-hits p)
        (pr-pipe-last-misses p) (pr-pipe-frame-misses p)
        (pr-pipe-last-created p) (pr-pipe-frame-created p)
        (pr-pipe-last-evicted p) (pr-pipe-frame-evicted p)
        (pr-pipe-last-create-ns p) (pr-pipe-frame-create-ns p)
        (pr-pipe-frame-hits p) 0
        (pr-pipe-frame-misses p) 0
        (pr-pipe-frame-created p) 0
        (pr-pipe-frame-evicted p) 0
        (pr-pipe-frame-create-ns p) 0)
  (unless (= (pr-pipe-tab p) 0)
    (host-gfxcache-advance-frame (pr-pipe-tab p)))
  nil)

(defun present-pipe-say (p)
  "Write cumulative and last-frame pipeline cache counters on P."
  (declare (type present p))
  (host-write-string "present: pipelines ") (host-write-udec (present-pipe-live p))
  (host-write-string " of ") (host-write-udec (present-pipe-cap p))
  (host-write-string ", hits ") (host-write-udec (pr-pipe-hits p))
  (host-write-string ", misses ") (host-write-udec (pr-pipe-misses p))
  (host-write-string ", created ") (host-write-udec (pr-pipe-created p))
  (host-write-string ", evicted ") (host-write-udec (pr-pipe-evicted p))
  (host-write-string ", create_ns ") (host-write-udec (pr-pipe-create-ns p))
  (host-write-string " (frame: hits ") (host-write-udec (pr-pipe-last-hits p))
  (host-write-string ", misses ") (host-write-udec (pr-pipe-last-misses p))
  (host-write-string ", created ") (host-write-udec (pr-pipe-last-created p))
  (host-write-string ", evicted ") (host-write-udec (pr-pipe-last-evicted p))
  (host-write-string ", create_ns ") (host-write-udec (pr-pipe-last-create-ns p))
  (host-write-string ")") (host-newline)
  nil)

(defmacro present-with-pipe-create ((p handle-var) create-form &body body)
  "Time CREATE-FORM with HOST-DEV-NOW-NS, bind HANDLE-VAR, record pipeline creation when non-zero, and run BODY."
  (let ((pv (gensym "P")) (t0 (gensym "T0")) (t1 (gensym "T1")))
    `(let* ((,pv ,p)
            (,t0 (host-dev-now-ns))
            (,handle-var ,create-form)
            (,t1 (host-dev-now-ns)))
       (declare (type u64 ,t0 ,t1 ,handle-var))
       (unless (= ,handle-var 0)
         (present-pipe-note-created ,pv (if (>= ,t1 ,t0) (wrap 64 (- ,t1 ,t0)) 0)))
       ,@body)))

(defun present-pipeline-find-raw (p key)
  "Find cached pipeline handle matching KEY without updating hit/miss counters -> handle or 0"
  (declare (type present p) (type u64 key))
  (let ((tab (pr-pipe-tab p)))
    (declare (type u32 tab))
    (when (= tab 0)
      (return-from present-pipeline-find-raw 0))
    (let ((hint (pr-pipe-last p)))
      (declare (type u32 hint))
      (when (and (< hint (pr-pipe-count p))
                 (= (host-gfxcache-alive tab hint) 1)
                 (= (host-gfxcache-get64 tab hint +pipe-col-key+) key))
        (let ((h (host-gfxcache-get64 tab hint +pipe-col-handle+)))
          (declare (type u64 h))
          (unless (= h 0)
            (host-gfxcache-touch tab hint)
            (return-from present-pipeline-find-raw h)))))
    (let ((slot (host-gfxcache-find1 tab 0 key +pipe-col-key+ key)))
      (declare (type u32 slot))
      (unless (= slot +gfxc-none+)
        (let ((h (host-gfxcache-get64 tab slot +pipe-col-handle+)))
          (declare (type u64 h))
          (unless (= h 0)
            (setf (pr-pipe-last p) slot)
            (return-from present-pipeline-find-raw h))))))
  0)

(defun present-pipeline-find (p key)
  "Find cached pipeline handle matching KEY and record hit/miss -> handle or 0"
  (declare (type present p) (type u64 key))
  (let ((h (present-pipeline-find-raw p key)))
    (declare (type u64 h))
    (if (= h 0)
        (present-pipe-note-miss p)
        (present-pipe-note-hit p))
    h))

(defun present-pipe-kept-record (p)
  "Remember the MRU pipeline slot as the continuation fast-path slot on P."
  (declare (type present p))
  (setf (pr-pipe-kept-slot p) (pr-pipe-last p))
  nil)

(defun present-pipe-kept-touch (p handle)
  "Confirm the kept continuation pipeline HANDLE is still live and touch its last-frame -> 1 if live, 0 if evicted."
  (declare (type present p) (type u64 handle))
  (let ((tab (pr-pipe-tab p)) (slot (pr-pipe-kept-slot p)))
    (declare (type u32 tab slot))
    (when (and (/= tab 0)
               (/= slot +gfxc-none+)
               (< slot (pr-pipe-count p))
               (= (host-gfxcache-alive tab slot) 1)
               (= (host-gfxcache-get64 tab slot +pipe-col-handle+) handle))
      (host-gfxcache-touch tab slot)
      (setf (pr-pipe-last p) slot)
      (return-from present-pipe-kept-touch 1)))
  0)

(defun present-pipeline-room-p (p)
  "T when the cache can take one more pipeline in this frame (growable DOA table has no fixed cap)."
  (declare (type present p) (ignore p))
  t)

(defun present-pipeline-store (p key handle &optional (vs 0) (fs 0) (tcs 0) (tes 0) (gs 0))
  "Keep HANDLE under KEY in P's growable DOA pipeline cache, growing up to the host-RAM ceiling
   and evicting oldest-frame entries via frame-age LRU (never current-frame entries) into the retire queue."
  (declare (type present p) (type u64 key handle vs fs tcs tes gs))
  (let* ((tab (present-pipe-ensure p))
         (alloc (host-gfxcache-alloc tab +gfxc-none+))
         (slot (ldb (byte 32 0) alloc))
         (evicting (ldb (byte 1 32) alloc)))
    (declare (type u32 tab slot evicting) (type u64 alloc))
    (when (= slot +gfxc-none+)
      (return-from present-pipeline-store nil))
    (when (= evicting 1)
      (when (= (pr-pipe-last p) slot)
        (setf (pr-pipe-last p) +gfxc-none+))
      (when (= (pr-pipe-kept-slot p) slot)
        (setf (pr-pipe-kept-slot p) +gfxc-none+))
      (let ((old-h (host-gfxcache-get64 tab slot +pipe-col-handle+)))
        (declare (type u64 old-h))
        (unless (= old-h 0)
          (when (= (pr-pipeline p) old-h)
            (setf (pr-pipeline p) 0))
          (present-pipe-note-evicted p)
          (present-pipe-retire-push p old-h))))
    (host-gfxcache-set64 tab slot +pipe-col-key+ key)
    (host-gfxcache-set64 tab slot +pipe-col-handle+ handle)
    (host-gfxcache-set64 tab slot +pipe-col-vs+ vs)
    (host-gfxcache-set64 tab slot +pipe-col-fs+ fs)
    (host-gfxcache-set64 tab slot +pipe-col-tcs+ tcs)
    (host-gfxcache-set64 tab slot +pipe-col-tes+ tes)
    (host-gfxcache-set64 tab slot +pipe-col-gs+ gs)
    (setf (pr-pipe-count p) (host-gfxcache-count tab))
    (unless (= handle 0)
      (host-gfxcache-ht-insert tab 0 slot key)
      (setf (pr-pipe-last p) slot)))
  nil)

(defmacro present-drain-one-retire-queue (in-flight-p cur-tab-place prev-tab-place cur-cnt-place prev-cnt-place free-fn)
  "Drain a growable DOA retirement queue, using O(1) buffer swap across in-flight frames when IN-FLIGHT-P is true."
  (let ((i (gensym "I")) (h (gensym "H")) (ct (gensym "CT")) (pt (gensym "PT")) (cc (gensym "CC")) (pc (gensym "PC")))
    `(if ,in-flight-p
         (let ((,pt ,prev-tab-place) (,pc ,prev-cnt-place))
           (declare (type u32 ,pt ,pc))
           (when (and (/= ,pt 0) (> ,pc 0))
             (dotimes (,i ,pc)
               (let ((,h (host-gfxcache-get64 ,pt ,i 0)))
                 (declare (type u64 ,h))
                 (unless (= ,h 0) (,free-fn ,h))))
             (host-gfxcache-reset ,pt))
           (let ((,ct ,cur-tab-place) (,cc ,cur-cnt-place))
             (declare (type u32 ,ct ,cc))
             (if (and (/= ,ct 0) (> ,cc 0))
                 (progn
                   (when (= ,pt 0)
                     (setq ,pt (present-retire-q-ensure 0))
                     (setf ,prev-tab-place ,pt))
                   (if (/= ,pt 0)
                       (progn
                         (host-gfxcache-qswap ,pt ,ct)
                         (setf ,prev-cnt-place ,cc ,cur-cnt-place 0))
                       ;; OOM allocating secondary retire table: keep handles safely deferred in cur-tab
                       ;; instead of freeing them while still in flight on the GPU.
                       (setf ,prev-cnt-place 0)))
                 (setf ,prev-cnt-place 0 ,cur-cnt-place 0))))
         (let ((,ct ,cur-tab-place) (,cc ,cur-cnt-place))
           (declare (type u32 ,ct ,cc))
           (when (and (/= ,ct 0) (> ,cc 0))
             (dotimes (,i ,cc)
               (let ((,h (host-gfxcache-get64 ,ct ,i 0)))
                 (declare (type u64 ,h))
                 (unless (= ,h 0) (,free-fn ,h))))
             (host-gfxcache-reset ,ct))
           (setf ,cur-cnt-place 0)))))

(defmacro present-drain-retire-queues (p in-flight-p pipe-free-fn mod-free-fn)
  "Drain both retired pipeline and shader module queues on P via PIPE-FREE-FN and MOD-FREE-FN."
  (let ((pv (gensym "P")) (inf (gensym "INF")))
    `(let ((,pv ,p) (,inf ,in-flight-p))
       (present-drain-one-retire-queue ,inf (pr-pipe-retire-tab ,pv) (pr-pipe-retire-prev-tab ,pv)
                                       (pr-pipe-retired-count ,pv) (pr-pipe-retired-prev-count ,pv) ,pipe-free-fn)
       (present-drain-one-retire-queue ,inf (pr-mod-retire-tab ,pv) (pr-mod-retire-prev-tab ,pv)
                                       (pr-mod-retired-count ,pv) (pr-mod-retired-prev-count ,pv) ,mod-free-fn)
       nil)))

(defmacro present-drain-retire-queues-3 (p in-flight pipe-free-fn)
  "Drain retired pipeline queues across 1, 2, or 3 frames in flight via O(1) queue swaps."
  (let ((pv (gensym "P")) (inf (gensym "INF")) (i (gensym "I")) (h (gensym "H"))
        (t0 (gensym "T0")) (t1 (gensym "T1")) (t2 (gensym "T2"))
        (c0 (gensym "C0")) (c1 (gensym "C1")) (c2 (gensym "C2")))
    `(let ((,pv ,p) (,inf ,in-flight))
       (declare (type present ,pv) (type u32 ,inf))
       (cond
         ((>= ,inf 3)
          (let ((,t2 (pr-pipe-retire-2-tab ,pv)) (,c2 (pr-pipe-retired-2-count ,pv)))
            (declare (type u32 ,t2 ,c2))
            (when (and (/= ,t2 0) (> ,c2 0))
              (dotimes (,i ,c2)
                (let ((,h (host-gfxcache-get64 ,t2 ,i 0)))
                  (declare (type u64 ,h))
                  (unless (= ,h 0) (,pipe-free-fn ,pv ,h))))
              (host-gfxcache-reset ,t2)))
          (let ((,t1 (pr-pipe-retire-prev-tab ,pv)) (,t2 (pr-pipe-retire-2-tab ,pv))
                (,c1 (pr-pipe-retired-prev-count ,pv)))
            (declare (type u32 ,t1 ,t2 ,c1))
            (if (and (/= ,t1 0) (> ,c1 0))
                (progn
                  (when (= ,t2 0) (setq ,t2 (present-pipe-retire-2-ensure ,pv)))
                  (if (/= ,t2 0)
                      (progn
                        (host-gfxcache-qswap ,t2 ,t1)
                        (setf (pr-pipe-retired-2-count ,pv) ,c1
                              (pr-pipe-retired-prev-count ,pv) 0))
                      ;; OOM: keep handles safely deferred in t1 rather than freeing while still in flight.
                      (setf (pr-pipe-retired-2-count ,pv) 0)))
                (setf (pr-pipe-retired-2-count ,pv) 0)))
          (let ((,t0 (pr-pipe-retire-tab ,pv)) (,t1 (pr-pipe-retire-prev-tab ,pv))
                (,c0 (pr-pipe-retired-count ,pv)))
            (declare (type u32 ,t0 ,t1 ,c0))
            (if (and (/= ,t0 0) (> ,c0 0))
                (progn
                  (when (= ,t1 0) (setq ,t1 (present-pipe-retire-prev-ensure ,pv)))
                  (when (and (/= ,t1 0) (= (pr-pipe-retired-prev-count ,pv) 0))
                    (host-gfxcache-qswap ,t1 ,t0)
                    (setf (pr-pipe-retired-prev-count ,pv) ,c0
                          (pr-pipe-retired-count ,pv) 0)))
                (setf (pr-pipe-retired-count ,pv) 0))))
         ((= ,inf 2)
          (macrolet ((free-p (hx) `(,',pipe-free-fn ,',pv ,hx)))
            (present-drain-one-retire-queue t (pr-pipe-retire-tab ,pv) (pr-pipe-retire-prev-tab ,pv)
                                            (pr-pipe-retired-count ,pv) (pr-pipe-retired-prev-count ,pv) free-p)))
         (t
          (macrolet ((free-p (hx) `(,',pipe-free-fn ,',pv ,hx)))
            (present-drain-one-retire-queue nil (pr-pipe-retire-tab ,pv) (pr-pipe-retire-prev-tab ,pv)
                                            (pr-pipe-retired-count ,pv) (pr-pipe-retired-prev-count ,pv) free-p))))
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
  "Retire shader module MOD on P, invalidating cached pipelines referencing it into growable retire queues."
  (let ((pv (gensym "P")) (mv (gensym "MOD")) (tab (gensym "TAB")) (s (gensym "S")) (h (gensym "H")))
    `(let ((,pv ,p) (,mv ,mod))
       (declare (type present ,pv) (type u64 ,mv))
       (unless (= ,mv 0)
         ,@(when on-hit (list on-hit))
         (let ((,tab (pr-pipe-tab ,pv)))
           (declare (type u32 ,tab))
           (unless (= ,tab 0)
             (dotimes (,s (pr-pipe-count ,pv))
               (when (= (host-gfxcache-alive ,tab ,s) 1)
                 (let ((,h (host-gfxcache-get64 ,tab ,s +pipe-col-handle+)))
                   (declare (type u64 ,h))
                   (when (and (/= ,h 0)
                              (or (= (host-gfxcache-get64 ,tab ,s +pipe-col-vs+) ,mv)
                                  (= (host-gfxcache-get64 ,tab ,s +pipe-col-fs+) ,mv)
                                  (= (host-gfxcache-get64 ,tab ,s +pipe-col-tcs+) ,mv)
                                  (= (host-gfxcache-get64 ,tab ,s +pipe-col-tes+) ,mv)
                                  (= (host-gfxcache-get64 ,tab ,s +pipe-col-gs+) ,mv)))
                     (when (= (present-pipe-retire-push ,pv ,h) 0)
                       (,drain-fn ,pv)
                       (present-pipe-retire-push ,pv ,h))
                     (when (= (pr-pipeline ,pv) ,h)
                       (setf (pr-pipeline ,pv) 0))
                     (when (= (pr-pipe-last ,pv) ,s)
                       (setf (pr-pipe-last ,pv) +gfxc-none+))
                     (when (= (pr-pipe-kept-slot ,pv) ,s)
                       (setf (pr-pipe-kept-slot ,pv) +gfxc-none+))
                     (host-gfxcache-free ,tab ,s)))))))
         (when (= (present-mod-retire-push ,pv ,mv) 0)
           (,drain-fn ,pv)
           (present-mod-retire-push ,pv ,mv)))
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

(declaim (type u32 *present-dyn-hint*))
(defparameter *present-dyn-hint* +present-dyn-all+)

(defun present-dyn-hint-set (mask)
  "Hint which dynamic-state groups (+PRESENT-DYN-*) changed since the last draw on the active command buffer."
  (declare (type u32 mask))
  (setq *present-dyn-hint* (logand mask +present-dyn-all+))
  nil)

(defun present-dyn-hint-reset ()
  "Reset dynamic-state dirty hint to all groups (+PRESENT-DYN-ALL+)."
  (setq *present-dyn-hint* +present-dyn-all+)
  nil)

(defun present-dyn-hint-get () *present-dyn-hint*)

(defmacro +present-bufcache-cap+ () 1024)
(defmacro +present-bufcache-mask+ () 1023)

;;; ---- 4 KiB written-page generation tracking (ScarletNX-style written-page tracking) ----------------------
;;; Tracks a monotonic (u32 epoch, u32 clock) write token and a per-4-KiB-page u32 generation table (65536
;;; hashed page slots). When TRACKED is 1 (CPU writes call PRESENT-WPG-MARK-RANGE), staged buffer/index/constant
;;; copies outlive signals and job ends unless a 4 KiB page in their range has a generation newer than WSEEN.
;;; When TRACKED is 0 (default without OS write-watch), signals/job ends drop staged copies.
(defconstant +present-wpg-slots+ 65536)
(defconstant +present-wpg-mask+ 65535)
(defconstant +present-wpg-max-pages+ 4096)
(defconstant +present-wpg-dirty-runs-cap+ 64)

(defstruct (present-wpg (:conc-name pwpg-))
  (tracked 0 :type (unsigned-byte 8))
  (hw 0 :type (unsigned-byte 8))
  (epoch 1 :type (unsigned-byte 32))
  (clock 1 :type (unsigned-byte 32))
  (all-gen 0 :type (unsigned-byte 32))
  (pages (make-array 65536 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (65536))))

(declaim (type present-wpg *present-wpg*))
(defparameter *present-wpg* (make-present-wpg))

(declaim (notinline present-wpg-arm-guest present-wpg-guest-written-since-p
                    present-wpg-guest-dirty-span
                    present-wpg-guest-dirty-runs
                    present-wpg-hw-clock present-wpg-hw-reset present-wpg-hw-note-write
                    present-wpg-cbuf-invalidate
                    present-pbufcache-invalidate-all present-pbufcache-invalidate-range))

(defun present-wpg-arm-guest (address bytes)
  "Machine hook: arm the write-watch on guest [ADDRESS, ADDRESS + BYTES) -> 0 on failure, else the newest write in it
   that the arming itself found, as a clock (1: a watch that tells of none, as one by faults)."
  (declare (type u64 address bytes) (ignorable address bytes))
  0)

(defun present-wpg-guest-written-since-p (address bytes wseen)
  "Machine hook: 1 when guest [ADDRESS, ADDRESS + BYTES) was written since hardware token WSEEN, else 0."
  (declare (type u64 address bytes wseen) (ignorable address bytes wseen))
  1)

(defun present-wpg-guest-dirty-span (address bytes wseen)
  "Machine hook: scan physical pages of [ADDRESS, ADDRESS + BYTES) written since WSEEN
   -> (values dlo dhi dirty-pages total-pages), or (values 0 #xFFFFFFFFFFFFFFFF 0 0) when unsupported."
  (declare (type u64 address bytes wseen) (ignorable address bytes wseen))
  (values 0 #xFFFFFFFFFFFFFFFF 0 0))

(defun present-wpg-guest-dirty-runs (address bytes wseen out-offs out-lens max-runs)
  "Machine hook: coalesce 4 KiB pages written since WSEEN into (OUT-OFFS, OUT-LENS) -> (values nruns dirty-bytes)."
  (declare (type u64 address bytes wseen)
           (type (simple-array (unsigned-byte 32) (64)) out-offs out-lens)
           (type u32 max-runs)
           (ignorable address bytes wseen out-offs out-lens max-runs))
  (values #xFFFFFFFF 0))

(defun present-pbufcache-invalidate-all ()
  "Persistent buffer cache hook: drop all persistent buffers (overridden by pbufcache.lisp)."
  nil)

(defun present-pbufcache-invalidate-range (address bytes)
  "Persistent buffer cache hook: drop persistent buffers overlapping [ADDRESS, ADDRESS + BYTES)."
  (declare (type u64 address bytes) (ignorable address bytes))
  nil)

(defun present-wpg-hw-clock ()
  "Machine hook: current monotonic hardware write-watch clock."
  1)

(defun present-wpg-hw-reset ()
  "Machine hook: invalidate all prior hardware write-watch tokens."
  nil)

(defun present-wpg-hw-note-write (address bytes)
  "Machine hook: mark translated physical pages of [ADDRESS, ADDRESS + BYTES) written in hardware watch."
  (declare (type u64 address bytes) (ignorable address bytes))
  nil)

(defun present-wpg-cbuf-invalidate ()
  "Backend hook: invalidate backend constant-buffer / TCB caches on WPG reset."
  nil)

(defun present-wpg-tracked-p ()
  "1 when 4 KiB CPU written-page tracking is active, 0 otherwise."
  (pwpg-tracked *present-wpg*))

(defun present-wpg-reset ()
  "Reset the 4 KiB written-page generation table and write clock, bumping epoch so pre-reset tokens are stale."
  (let* ((w *present-wpg*)
         (e (wrap 32 (+ (pwpg-epoch w) 1))))
    (declare (type u32 e))
    (setf (pwpg-epoch w) (if (= e 0) 1 e)
          (pwpg-clock w) 1
          (pwpg-all-gen w) 0)
    (dotimes (i +present-wpg-slots+)
      (setf (aref (pwpg-pages w) i) 0))
    (when (/= (pwpg-hw w) 0)
      (present-wpg-hw-reset)))
  (present-stage-invalidate)
  (present-wpg-cbuf-invalidate)
  nil)

(defun present-wpg-set-tracked (on)
  "Enable (ON /= 0) or disable (ON = 0) 4 KiB CPU written-page tracking."
  (declare (type u32 on))
  (let ((v (if (/= on 0) 1 0)))
    (declare (type (unsigned-byte 8) v))
    (unless (and (= (pwpg-tracked *present-wpg*) v) (= (pwpg-hw *present-wpg*) 0))
      (if (= v 0)
          (progn
            (present-wpg-reset)
            (setf (pwpg-tracked *present-wpg*) 0
                  (pwpg-hw *present-wpg*) 0))
          (progn
            (present-wpg-reset)
            (setf (pwpg-hw *present-wpg*) 0
                  (pwpg-tracked *present-wpg*) 1)
            (present-wpg-reset)))))
  nil)

(defun present-wpg-set-hw (on)
  "Enable (ON /= 0) or disable (ON = 0) hardware-backed 4 KiB CPU written-page tracking."
  (declare (type u32 on))
  (let ((v (if (/= on 0) 1 0)))
    (declare (type (unsigned-byte 8) v))
    (unless (and (= (pwpg-hw *present-wpg*) v) (= (pwpg-tracked *present-wpg*) v))
      (if (= v 0)
          (progn
            (present-wpg-reset)
            (setf (pwpg-hw *present-wpg*) 0
                  (pwpg-tracked *present-wpg*) 0))
          (progn
            (setf (pwpg-hw *present-wpg*) 1
                  (pwpg-tracked *present-wpg*) 1)
            (present-wpg-reset)))))
  nil)

(defmacro +present-wseen-intrajob+ () #x8000000000000000)
(defmacro +present-wseen-clock-mask+ () #x7FFFFFFFFFFFFFFF)
(defmacro present-wseen-intrajob-p (tok)
  `(/= (logand ,tok (+present-wseen-intrajob+)) 0))
(defmacro present-wseen-clock (tok)
  `(logand ,tok (+present-wseen-clock-mask+)))

(defun present-wpg-now ()
  "Current monotonic written-page token: hardware clock when PWPG-HW /= 0, else (epoch << 32) | clock."
  (let ((w *present-wpg*))
    (if (/= (pwpg-hw w) 0)
        (present-wseen-clock (present-wpg-hw-clock))
        (logior (ash (the u64 (logand (pwpg-epoch w) #x7FFFFFFF)) 32)
                (the u64 (pwpg-clock w))))))

(defun present-wpg-arm-and-now (address bytes)
  "Capture clock BEFORE arming hardware write-watch on [ADDRESS, ADDRESS + BYTES) -> token, or 0 on failure. A write that
   the arming finds is in memory already, so the copy made next has it: the token is the later of the two."
  (declare (type u64 address bytes))
  (let ((w *present-wpg*)
        (tok (present-wpg-now)))
    (declare (type u64 tok))
    (when (/= (pwpg-hw w) 0)
      (when (= tok 0)
        (return-from present-wpg-arm-and-now 0))
      (let ((found (present-wpg-arm-guest address bytes)))
        (declare (type u64 found))
        (when (= found 0)
          (return-from present-wpg-arm-and-now 0))
        (setq tok (max tok (present-wseen-clock found)))))
    (present-wseen-clock tok)))

(defun present-wpg-arm-or-intrajob (address bytes)
  "Capture clock BEFORE arming hardware write-watch on [ADDRESS, ADDRESS + BYTES) for buffer/cbuf caches.
Returns 0 when a CPU write fault is in flight (callers must NOT cache),
clock | +PRESENT-WSEEN-INTRAJOB+ when arm failed (intra-job only, still WPG-checked and dropped on signal),
or clock (bit 63 = 0) when HW-watched across signals."
  (declare (type u64 address bytes))
  (let ((w *present-wpg*)
        (tok (present-wpg-now)))
    (declare (type u64 tok))
    (when (/= (pwpg-hw w) 0)
      (when (= tok 0)
        (return-from present-wpg-arm-or-intrajob 0))
      (let ((found (present-wpg-arm-guest address bytes)))
        (declare (type u64 found))
        (when (= found 0)
          (return-from present-wpg-arm-or-intrajob (logior (+present-wseen-intrajob+) (present-wseen-clock tok))))
        (setq tok (max tok (present-wseen-clock found)))))
    (present-wseen-clock tok)))

(defun present-wpg-bump-clock (w)
  "Advance W's monotonic write clock -> new clock (resets table and bumps epoch on u32 wrap)."
  (declare (type present-wpg w))
  (let ((c (wrap 32 (+ (pwpg-clock w) 1))))
    (declare (type u32 c))
    (when (or (= c 0) (= c #xFFFFFFFF))
      (let ((e (wrap 32 (+ (pwpg-epoch w) 1))))
        (declare (type u32 e))
        (dotimes (i +present-wpg-slots+)
          (setf (aref (pwpg-pages w) i) 0))
        (setf (pwpg-epoch w) (if (= e 0) 1 e)
              (pwpg-all-gen w) 2
              (pwpg-clock w) 2))
      (present-stage-invalidate)
      (return-from present-wpg-bump-clock 2))
    (setf (pwpg-clock w) c)
    c))

(defun present-wpg-mark-all ()
  "Mark every 4 KiB guest page as written at the new clock."
  (let* ((w *present-wpg*)
         (c (present-wpg-bump-clock w)))
    (declare (type u32 c))
    (setf (pwpg-all-gen w) c)
    (when (/= (pwpg-hw w) 0)
      (present-wpg-hw-reset)))
  nil)

(defmacro define-present-soa-struct (name conc &rest specs)
  "Define a PRESENT SoA struct: (:arr SLOT N ELEM-TYPE [INIT]) expands to a typed fixed-size array slot."
  `(defstruct (,name (:conc-name ,conc))
     ,@(mapcar (lambda (spec)
                 (if (and (consp spec) (eq (car spec) :arr))
                     (destructuring-bind (slot n ty &optional (init 0)) (cdr spec)
                       `(,slot (make-array ,n :element-type ',ty :initial-element ,init)
                         :type (simple-array ,ty (,n))))
                     spec))
               specs)))

(defmacro present-u64-end (addr bytes)
  "Saturating 64-bit exclusive end of [ADDR, ADDR + BYTES)."
  (let ((a (gensym "A")) (n (gensym "N")))
    `(let ((,a ,addr) (,n ,bytes))
       (declare (type u64 ,a ,n))
       (if (> ,n (- #xFFFFFFFFFFFFFFFF ,a)) #xFFFFFFFFFFFFFFFF (+ ,a ,n)))))

(defmacro do-present-4k-pages ((pg-var address bytes max-pages overflow-form &optional default) &body body)
  "Iterate PG-VAR over 4 KiB pages covering [ADDRESS, ADDRESS + BYTES); run OVERFLOW-FORM when count exceeds MAX-PAGES."
  (let ((addr (gensym "ADDR")) (len (gensym "LEN")) (p0 (gensym "P0")) (end (gensym "END"))
        (p1 (gensym "P1")) (np (gensym "NP")) (k (gensym "K")))
    `(let* ((,addr ,address)
            (,len ,bytes)
            (,p0 (ash ,addr -12))
            (,end (if (> ,len (- #xFFFFFFFFFFFFFFFF ,addr)) #xFFFFFFFFFFFFFFFF (+ ,addr ,len -1)))
            (,p1 (ash ,end -12))
            (,np (+ (- ,p1 ,p0) 1)))
       (declare (type u64 ,addr ,len ,p0 ,end ,p1 ,np))
       (if (> ,np ,max-pages)
           ,overflow-form
           (dotimes (,k (wrap 32 ,np) ,default)
             (let ((,pg-var (+ ,p0 ,k)))
               (declare (type u64 ,pg-var))
               ,@body))))))

(defmacro present-bump-epoch ((idx-var epoch-place cap) &body on-wrap)
  "Advance u32 EPOCH-PLACE in O(1), running ON-WRAP over IDX-VAR in [0, CAP) and resetting to 1 on wrap."
  (let ((e (gensym "E")))
    `(let ((,e (wrap 32 (+ ,epoch-place 1))))
       (declare (type u32 ,e))
       (when (= ,e 0)
         (dotimes (,idx-var ,cap) ,@on-wrap)
         (setq ,e 1))
       (setf ,epoch-place ,e))))

(defmacro present-sync-upload-epoch (cache uploads-acc last-acc reset-fn up-gen cur-up &optional update-last)
  `(when (or (/= (,uploads-acc ,cache) ,up-gen) (< ,cur-up (,last-acc ,cache)))
     (,reset-fn)
     (setf (,uploads-acc ,cache) ,up-gen
           ,@(when update-last `((,last-acc ,cache) ,cur-up)))))

(defmacro present-clear-ring-cache (cache cap valid-acc active-acc pbm-acc pbm-all-acc)
  (let ((i (gensym "I")))
    `(progn
       (when (> (,active-acc ,cache) 0)
         (dotimes (,i ,cap) (setf (aref (,valid-acc ,cache) ,i) 0))
         (setf (,active-acc ,cache) 0))
       (present-pbm-clear (,pbm-acc ,cache))
       (setf (,pbm-all-acc ,cache) 0))))

(defun present-wpg-mark-range (address bytes)
  "Mark all 4 KiB guest pages overlapping [ADDRESS, ADDRESS + BYTES) as written at the new clock."
  (declare (type u64 address bytes))
  (when (= bytes 0) (return-from present-wpg-mark-range nil))
  (let ((w *present-wpg*))
    (when (/= (pwpg-hw w) 0)
      (present-wpg-hw-note-write address bytes)
      (return-from present-wpg-mark-range nil))
    (let ((c (present-wpg-bump-clock w))
          (pages (pwpg-pages w)))
      (declare (type u32 c))
      (do-present-4k-pages (pg address bytes +present-wpg-max-pages+ (progn (setf (pwpg-all-gen w) c) nil))
        (let ((slot (logand (logxor (wrap 32 pg) (wrap 32 (ash pg -16))) +present-wpg-mask+)))
          (declare (type u32 slot))
          (setf (aref pages slot) c)))))
  nil)

(defun present-wpg-written-since-p (address bytes wseen)
  "1 when any 4 KiB guest page overlapping [ADDRESS, ADDRESS + BYTES) was written since WSEEN, else 0."
  (declare (type u64 address bytes wseen))
  (let ((w *present-wpg*)
        (seen (present-wseen-clock wseen)))
    (declare (type u64 seen))
    (when (/= (pwpg-hw w) 0)
      (return-from present-wpg-written-since-p (present-wpg-guest-written-since-p address bytes seen)))
    (let ((seen-epoch (wrap 32 (ash seen -32)))
          (seen-clock (wrap 32 (logand seen #xFFFFFFFF))))
      (declare (type u32 seen-epoch seen-clock))
      (when (/= seen-epoch (logand (pwpg-epoch w) #x7FFFFFFF))
        (return-from present-wpg-written-since-p 1))
      (when (= (pwpg-clock w) seen-clock)
        (return-from present-wpg-written-since-p 0))
      (when (or (> seen-clock (pwpg-clock w)) (> (pwpg-all-gen w) seen-clock))
        (return-from present-wpg-written-since-p 1))
      (when (= bytes 0)
        (return-from present-wpg-written-since-p 0))
      (let ((pages (pwpg-pages w)))
        (do-present-4k-pages (pg address bytes +present-wpg-max-pages+ 1 0)
          (let ((slot (logand (logxor (wrap 32 pg) (wrap 32 (ash pg -16))) +present-wpg-mask+)))
            (declare (type u32 slot))
            (when (> (aref pages slot) seen-clock)
              (return-from present-wpg-written-since-p 1))))))))

(defun present-wpg-dirty-runs (address bytes wseen out-offs out-lens max-runs)
  "Coalesce 4 KiB guest pages overlapping [ADDRESS, ADDRESS + BYTES) written since WSEEN into
   buffer-relative (OUT-OFFS, OUT-LENS) runs -> (values nruns dirty-bytes).
   Collapses to a single full-range run (0, BYTES) on epoch mismatch, overflow, or > MAX-RUNS."
  (declare (type u64 address bytes wseen)
           (type (simple-array (unsigned-byte 32) (64)) out-offs out-lens)
           (type u32 max-runs))
  (let ((w *present-wpg*)
        (cap (min max-runs +present-wpg-dirty-runs-cap+)))
    (declare (type u32 cap))
    (when (/= (pwpg-hw w) 0)
      (return-from present-wpg-dirty-runs
        (present-wpg-guest-dirty-runs address bytes wseen out-offs out-lens cap)))
    (when (or (= bytes 0) (= cap 0))
      (return-from present-wpg-dirty-runs (values 0 0)))
    (let ((seen-epoch (wrap 32 (ash wseen -32)))
          (seen-clock (wrap 32 (logand wseen #xFFFFFFFF)))
          (bytes32 (the u32 (min bytes #xFFFFFFFF))))
      (declare (type u32 seen-epoch seen-clock bytes32))
      (when (or (/= seen-epoch (pwpg-epoch w))
                (> seen-clock (pwpg-clock w))
                (> (pwpg-all-gen w) seen-clock))
        (setf (aref out-offs 0) 0 (aref out-lens 0) bytes32)
        (return-from present-wpg-dirty-runs (values 1 bytes32)))
      (when (= (pwpg-clock w) seen-clock)
        (return-from present-wpg-dirty-runs (values 0 0)))
      (let* ((p0 (ash address -12))
             (end (if (> bytes (- #xFFFFFFFFFFFFFFFF address)) #xFFFFFFFFFFFFFFFF (+ address bytes -1)))
             (p1 (ash end -12))
             (np (+ (- p1 p0) 1))
             (pages (pwpg-pages w)))
        (declare (type u64 p0 end p1 np))
        (when (> np +present-wpg-max-pages+)
          (setf (aref out-offs 0) 0 (aref out-lens 0) bytes32)
          (return-from present-wpg-dirty-runs (values 1 bytes32)))
        (let ((nruns 0) (dbytes 0) (in-run 0) (rstart 0) (rend 0)
              (page-off (the u32 (logand address #xFFF))))
          (declare (type u32 nruns dbytes in-run rstart rend page-off))
          (dotimes (k (wrap 32 np))
            (let* ((pg (+ p0 (the u64 k)))
                   (slot (logand (logxor (wrap 32 pg) (wrap 32 (ash pg -16))) +present-wpg-mask+)))
              (declare (type u64 pg) (type u32 slot))
              (when (> (aref pages slot) seen-clock)
                (let* ((raw-a (* (the u64 k) #x1000))
                       (raw-b (+ raw-a #x1000))
                       (a (if (<= raw-a (the u64 page-off)) 0 (the u32 (- raw-a (the u64 page-off)))))
                       (rel-b (if (<= raw-b (the u64 page-off)) 0 (- raw-b (the u64 page-off))))
                       (b (if (>= rel-b (the u64 bytes32)) bytes32 (the u32 rel-b))))
                  (declare (type u64 raw-a raw-b rel-b) (type u32 a b))
                  (when (< a b)
                    (if (and (= in-run 1) (= a rend))
                        (setq rend b)
                        (progn
                          (when (= in-run 1)
                            (when (>= nruns cap)
                              (setf (aref out-offs 0) 0 (aref out-lens 0) bytes32)
                              (return-from present-wpg-dirty-runs (values 1 bytes32)))
                            (let ((rlen (- rend rstart)))
                              (declare (type u32 rlen))
                              (setf (aref out-offs nruns) rstart
                                    (aref out-lens nruns) rlen)
                              (setq dbytes (+ dbytes rlen) nruns (1+ nruns))))
                          (setq rstart a rend b in-run 1))))))))
          (when (= in-run 1)
            (when (>= nruns cap)
              (setf (aref out-offs 0) 0 (aref out-lens 0) bytes32)
              (return-from present-wpg-dirty-runs (values 1 bytes32)))
            (let ((rlen (- rend rstart)))
              (declare (type u32 rlen))
              (setf (aref out-offs nruns) rstart
                    (aref out-lens nruns) rlen)
              (setq dbytes (+ dbytes rlen) nruns (1+ nruns))))
          (values nruns dbytes))))))

(declaim (type u32 *present-input-hits*))
(defparameter *present-input-hits* 0)   ; staged buffer cache hits (reused within upload epoch)

(define-present-soa-struct present-bufcache pbc-
  (uploads 0 :type u32) (last-upload 0 :type u32) (active 0 :type u32) (pbm-all 0 :type u8)
  (:arr pbm 64 (unsigned-byte 64))
  (:arr valid 1024 (unsigned-byte 8))
  (:arr address 1024 (unsigned-byte 64))
  (:arr bytes 1024 (unsigned-byte 32))
  (:arr offset 1024 (unsigned-byte 32))
  (:arr wseen 1024 (unsigned-byte 64))
  (hits 0 :type u64) (misses 0 :type u64) (invalidated 0 :type u64) (evicts 0 :type u64))

(declaim (type present-bufcache *present-bufcache*))
(defparameter *present-bufcache* (make-present-bufcache))

(defun present-pbm-clear (bm)
  "Clear a 4096-bit (64 x u64) page-hash bitmap BM."
  (declare (type (simple-array (unsigned-byte 64) (64)) bm))
  (dotimes (i 64) (setf (aref bm i) 0))
  nil)

(defun present-pbm-add (bm address bytes)
  "Mark 4 KiB pages of [ADDRESS, ADDRESS + BYTES) in 4096-bit page-hash bitmap BM -> 1 if overflow (>64 pages), else 0."
  (declare (type (simple-array (unsigned-byte 64) (64)) bm) (type u64 address bytes))
  (when (= bytes 0) (return-from present-pbm-add 0))
  (do-present-4k-pages (pg address bytes 64 1 0)
    (let ((w (logand (ash pg -6) 63))
          (b (logand pg 63)))
      (declare (type u32 w b))
      (setf (aref bm w) (logior (aref bm w) (ash 1 b))))))

(defun present-pbm-hit-p (bm all-flag address bytes)
  "1 when [ADDRESS, ADDRESS + BYTES) hits 4096-bit page-hash bitmap BM (or ALL-FLAG /= 0), else 0."
  (declare (type (simple-array (unsigned-byte 64) (64)) bm) (type u8 all-flag) (type u64 address bytes))
  (when (= bytes 0) (return-from present-pbm-hit-p 0))
  (when (/= all-flag 0) (return-from present-pbm-hit-p 1))
  (do-present-4k-pages (pg address bytes 64 1 0)
    (let ((w (logand (ash pg -6) 63))
          (b (logand pg 63)))
      (declare (type u32 w b))
      (when (logbitp b (aref bm w))
        (return-from present-pbm-hit-p 1)))))

(defun present-bufcache-reset-ring ()
  "Clear host-upload-ring entries in *PRESENT-BUFCACHE*, *PRESENT-RO-SSBO*, and *PRESENT-VREPACK*. *PRESENT-IBMAX* sees to its own frame."
  (let ((bc *present-bufcache*))
    (present-clear-ring-cache bc (+present-bufcache-cap+) pbc-valid pbc-active pbc-pbm pbc-pbm-all))
  (present-ro-ssbo-reset)
  (present-vrepack-reset-ring)
  nil)

(defun present-stage-invalidate ()
  "invalidate all cached staged-buffer entries in *PRESENT-BUFCACHE*, *PRESENT-PBUFCACHE*, *PRESENT-VREPACK*, and *PRESENT-IBMAX*"
  (present-bufcache-reset-ring)
  (present-pbufcache-invalidate-all)
  (present-ibmax-invalidate)
  nil)

(defun present-stage-signal ()
  "Signal/job-end invalidation for staged vertex/index/SSBO/repack/ibmax caches:
   when written-page tracking is inactive, drop everything; when active, drop only
   intra-job entries (+PRESENT-WSEEN-INTRAJOB+ or 0) while preserving HW-watched entries."
  (if (= (present-wpg-tracked-p) 0)
      (present-stage-invalidate)
      (progn
        (let ((bc *present-bufcache*))
          (when (> (pbc-active bc) 0)
            (dotimes (i (+present-bufcache-cap+))
              (when (and (= (aref (pbc-valid bc) i) 1)
                         (let ((ew (aref (pbc-wseen bc) i)))
                           (declare (type u64 ew))
                           (or (= ew 0) (present-wseen-intrajob-p ew))))
                (setf (aref (pbc-valid bc) i) 0
                      (pbc-active bc) (- (pbc-active bc) 1)
                      (pbc-invalidated bc) (+ (pbc-invalidated bc) 1))))
            (when (= (pbc-active bc) 0)
              (present-pbm-clear (pbc-pbm bc))
              (setf (pbc-pbm-all bc) 0))))
        (present-ro-ssbo-signal)
        (present-vrepack-signal)
        (present-ibmax-signal)))
  nil)

(defun present-stage-invalidate-range (address bytes)
  "invalidate cached staged-buffer entries overlapping [ADDRESS, ADDRESS + BYTES)"
  (declare (type u64 address bytes))
  (when (= bytes 0) (return-from present-stage-invalidate-range nil))
  (let ((bc *present-bufcache*))
    (when (and (> (pbc-active bc) 0)
               (/= (present-pbm-hit-p (pbc-pbm bc) (pbc-pbm-all bc) address bytes) 0))
      (let ((end (present-u64-end address bytes)))
        (declare (type u64 end))
        (dotimes (i (+present-bufcache-cap+))
          (when (= (aref (pbc-valid bc) i) 1)
            (let* ((ea (aref (pbc-address bc) i))
                   (eb (aref (pbc-bytes bc) i))
                   (ee (present-u64-end ea (the u64 eb))))
              (declare (type u64 ea ee) (type u32 eb))
              (when (and (< ea end) (< address ee))
                (setf (aref (pbc-valid bc) i) 0
                      (pbc-active bc) (- (pbc-active bc) 1)
                      (pbc-invalidated bc) (+ (pbc-invalidated bc) 1))))))
        (when (= (pbc-active bc) 0)
          (present-pbm-clear (pbc-pbm bc))
          (setf (pbc-pbm-all bc) 0))))
    (present-pbufcache-invalidate-range address bytes)
    (present-ro-ssbo-invalidate-range address bytes)
    (present-vrepack-invalidate-range address bytes)
    (present-ibmax-invalidate-range address bytes))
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
    (present-sync-upload-epoch bc pbc-uploads pbc-last-upload present-bufcache-reset-ring up-gen cur-up t)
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
                  (let ((ew (aref (pbc-wseen bc) s)))
                    (declare (type u64 ew))
                    (if (or (/= (present-wpg-written-since-p address (the u64 (aref (pbc-bytes bc) s)) ew) 0)
                            (/= (gfx-win-wb-overlaps-p address (aref (pbc-bytes bc) s)) 0))
                        (progn
                          (setf (aref (pbc-valid bc) s) 0
                                (pbc-active bc) (- (pbc-active bc) 1)
                                (pbc-invalidated bc) (+ (pbc-invalidated bc) 1))
                          (when (= free #xFFFFFFFF) (setq free s)))
                        (if (>= (aref (pbc-bytes bc) s) bytes)
                            (progn
                              (setf (pbc-hits bc) (+ (pbc-hits bc) 1)
                                    *present-input-hits* (+ *present-input-hits* 1))
                              (return-from present-bufcache-lookup (values (aref (pbc-offset bc) s) s)))
                            (when (= grow #xFFFFFFFF)
                              (setq grow s))))))
                (when (= free #xFFFFFFFF)
                  (setq free s))))))
      (setf (pbc-misses bc) (+ (pbc-misses bc) 1))
      (values #xFFFFFFFF (cond ((/= grow #xFFFFFFFF) grow)
                               ((/= free #xFFFFFFFF) free)
                               (t base))))))

(defun present-bufcache-store (p address bytes at slot &optional (wseen #xFFFFFFFFFFFFFFFF))
  "Store staged guest buffer (ADDRESS, BYTES) -> upload offset AT in *PRESENT-BUFCACHE* at SLOT."
  (declare (type present p) (type u64 address wseen) (type u32 bytes at slot))
  (let* ((bc *present-bufcache*)
         (up-gen (pr-uploads p))
         (cur-up (pr-upload p))
         (tok (if (= wseen #xFFFFFFFFFFFFFFFF) (present-wpg-arm-or-intrajob address (the u64 bytes)) wseen)))
    (declare (type u32 up-gen cur-up) (type u64 tok))
    (present-sync-upload-epoch bc pbc-uploads pbc-last-upload present-bufcache-reset-ring up-gen cur-up)
    (when (= tok 0)
      (return-from present-bufcache-store at))
    (if (= (aref (pbc-valid bc) slot) 0)
        (setf (pbc-active bc) (+ (pbc-active bc) 1))
        (setf (pbc-evicts bc) (+ (pbc-evicts bc) 1)))
    (setf (aref (pbc-valid bc) slot) 1
          (aref (pbc-address bc) slot) address
          (aref (pbc-bytes bc) slot) bytes
          (aref (pbc-offset bc) slot) at
          (aref (pbc-wseen bc) slot) tok
          (pbc-last-upload bc) cur-up)
    (when (/= (present-pbm-add (pbc-pbm bc) address bytes) 0)
      (setf (pbc-pbm-all bc) 1))
    at))

;;; ---- shared read-only compute SSBO staging cache (all backends, invalidated with stage/writeback) ---------
(defmacro +present-ro-ssbo-cap+ () 64)
(defmacro +present-ro-ssbo-mask+ () 63)

(define-present-soa-struct present-ro-ssbo pros-
  (uploads 0 :type u32) (last-upload 0 :type u32) (active 0 :type u32) (pbm-all 0 :type u8)
  (:arr pbm 64 (unsigned-byte 64))
  (:arr valid 64 (unsigned-byte 8))
  (:arr address 64 (unsigned-byte 64))
  (:arr bytes 64 (unsigned-byte 32))
  (:arr offset 64 (unsigned-byte 32))
  (:arr wseen 64 (unsigned-byte 64))
  (hits 0 :type u64) (misses 0 :type u64) (invalidated 0 :type u64))

(declaim (type present-ro-ssbo *present-ro-ssbo*))
(defparameter *present-ro-ssbo* (make-present-ro-ssbo))

(defun present-ro-ssbo-reset ()
  "Clear all cached read-only compute SSBO entries in *PRESENT-RO-SSBO*."
  (let ((c *present-ro-ssbo*))
    (present-clear-ring-cache c (+present-ro-ssbo-cap+) pros-valid pros-active pros-pbm pros-pbm-all))
  nil)

(defun present-ro-ssbo-signal ()
  "Drop intra-job read-only SSBO entries on signal/wait while preserving HW-watched entries."
  (let ((c *present-ro-ssbo*))
    (when (> (pros-active c) 0)
      (dotimes (i (+present-ro-ssbo-cap+))
        (when (and (= (aref (pros-valid c) i) 1)
                   (let ((ew (aref (pros-wseen c) i)))
                     (declare (type u64 ew))
                     (or (= ew 0) (present-wseen-intrajob-p ew))))
          (setf (aref (pros-valid c) i) 0
                (pros-active c) (- (pros-active c) 1)
                (pros-invalidated c) (+ (pros-invalidated c) 1))))
      (when (= (pros-active c) 0)
        (present-pbm-clear (pros-pbm c))
        (setf (pros-pbm-all c) 0))))
  nil)

(defun present-ro-ssbo-invalidate-range (address bytes)
  "Invalidate cached read-only compute SSBO entries overlapping [ADDRESS, ADDRESS + BYTES)."
  (declare (type u64 address bytes))
  (when (= bytes 0) (return-from present-ro-ssbo-invalidate-range nil))
  (let ((c *present-ro-ssbo*))
    (when (and (> (pros-active c) 0)
               (/= (present-pbm-hit-p (pros-pbm c) (pros-pbm-all c) address bytes) 0))
      (let ((end (present-u64-end address bytes)))
        (declare (type u64 end))
        (dotimes (i (+present-ro-ssbo-cap+))
          (when (= (aref (pros-valid c) i) 1)
            (let* ((ea (aref (pros-address c) i))
                   (eb (aref (pros-bytes c) i))
                   (ee (present-u64-end ea (the u64 eb))))
              (declare (type u64 ea ee) (type u32 eb))
              (when (and (< ea end) (< address ee))
                (setf (aref (pros-valid c) i) 0
                      (pros-active c) (- (pros-active c) 1)
                      (pros-invalidated c) (+ (pros-invalidated c) 1))))))
        (when (= (pros-active c) 0)
          (present-pbm-clear (pros-pbm c))
          (setf (pros-pbm-all c) 0)))))
  nil)

(defun present-ro-ssbo-lookup (p address bytes check-cur-up)
  "Look up read-only compute SSBO (ADDRESS, BYTES) in *PRESENT-RO-SSBO* -> (values offset slot).
   When CHECK-CUR-UP /= 0, requires cached offset + bytes <= PR-UPLOAD (ring-backed backends like Vulkan).
   Returns OFFSET = #xFFFFFFFF on miss (SLOT is preferred insertion slot)."
  (declare (type present p) (type u64 address) (type u32 bytes check-cur-up))
  (let* ((c *present-ro-ssbo*)
         (up-gen (pr-uploads p))
         (cur-up (pr-upload p)))
    (declare (type u32 up-gen cur-up))
    (when (/= check-cur-up 0)
      (present-sync-upload-epoch c pros-uploads pros-last-upload present-ro-ssbo-reset up-gen cur-up t))
    (let ((base (logand (logxor (wrap 32 (ash address -6)) (wrap 32 (ash address -16))) (+present-ro-ssbo-mask+)))
          (free #xFFFFFFFF)
          (grow #xFFFFFFFF))
      (declare (type u32 base free grow))
      (when (> (pros-active c) 0)
        (dotimes (k 4)
          (let ((s (logand (+ base k) (+present-ro-ssbo-mask+))))
            (declare (type u32 s))
            (if (= (aref (pros-valid c) s) 1)
                (when (and (= (aref (pros-address c) s) address)
                           (or (= check-cur-up 0)
                               (<= (+ (the u64 (aref (pros-offset c) s))
                                      (the u64 (aref (pros-bytes c) s)))
                                   (the u64 cur-up))))
                  (let ((ew (aref (pros-wseen c) s)))
                    (declare (type u64 ew))
                    (if (or (/= (present-wpg-written-since-p address (the u64 (aref (pros-bytes c) s)) ew) 0)
                            (/= (gfx-win-wb-overlaps-p address (aref (pros-bytes c) s)) 0))
                        (progn
                          (setf (aref (pros-valid c) s) 0
                                (pros-active c) (- (pros-active c) 1)
                                (pros-invalidated c) (+ (pros-invalidated c) 1))
                          (when (= free #xFFFFFFFF) (setq free s)))
                        (if (>= (aref (pros-bytes c) s) bytes)
                            (progn
                              (setf (pros-hits c) (+ (pros-hits c) 1))
                              (return-from present-ro-ssbo-lookup (values (aref (pros-offset c) s) s)))
                            (when (= grow #xFFFFFFFF)
                              (setq grow s))))))
                (when (= free #xFFFFFFFF)
                  (setq free s))))))
      (setf (pros-misses c) (+ (pros-misses c) 1))
      (values #xFFFFFFFF (cond ((/= grow #xFFFFFFFF) grow)
                               ((/= free #xFFFFFFFF) free)
                               (t base))))))

(defun present-ro-ssbo-store (p address bytes offset slot check-cur-up &optional (wseen #xFFFFFFFFFFFFFFFF))
  "Store staged read-only compute SSBO (ADDRESS, BYTES) -> OFFSET in *PRESENT-RO-SSBO* at SLOT."
  (declare (type present p) (type u64 address wseen) (type u32 bytes offset slot check-cur-up))
  (let ((tok (if (= wseen #xFFFFFFFFFFFFFFFF) (present-wpg-arm-or-intrajob address (the u64 bytes)) wseen)))
    (declare (type u64 tok))
    (when (= tok 0)
      (return-from present-ro-ssbo-store nil))
    (let* ((c *present-ro-ssbo*)
           (up-gen (pr-uploads p))
           (cur-up (pr-upload p)))
      (declare (type u32 up-gen cur-up))
      (when (/= check-cur-up 0)
        (present-sync-upload-epoch c pros-uploads pros-last-upload present-ro-ssbo-reset up-gen cur-up))
      (when (= (aref (pros-valid c) slot) 0)
        (setf (pros-active c) (+ (pros-active c) 1)))
      (setf (aref (pros-valid c) slot) 1
            (aref (pros-address c) slot) address
            (aref (pros-bytes c) slot) bytes
            (aref (pros-offset c) slot) offset
            (aref (pros-wseen c) slot) tok
            (pros-uploads c) up-gen
            (pros-last-upload c) cur-up)
      (when (/= (present-pbm-add (pros-pbm c) address bytes) 0)
        (setf (pros-pbm-all c) 1))
      nil)))

;;; ---- shared repacked vertex buffer cache (all backends, prefix-matched by element count) ------------------
(defmacro +present-vrepack-cap+ () 1024)
(defmacro +present-vrepack-mask+ () 1023)

(define-present-soa-struct present-vrepack pvr-
  (:arr valid 1024 (unsigned-byte 8))
  (:arr addr 1024 (unsigned-byte 64))
  (:arr gbytes 1024 (unsigned-byte 32))
  (:arr stride 1024 (unsigned-byte 32))
  (:arr code 1024 (unsigned-byte 32))
  (:arr elems 1024 (unsigned-byte 32))
  (:arr offset 1024 (unsigned-byte 32))
  (:arr wseen 1024 (unsigned-byte 64))
  (uploads 0 :type (unsigned-byte 32))
  (last-upload 0 :type (unsigned-byte 32))
  (active 0 :type (unsigned-byte 32))
  (pbm-all 0 :type (unsigned-byte 8))
  (:arr pbm 64 (unsigned-byte 64))
  (hits 0 :type (unsigned-byte 64))
  (misses 0 :type (unsigned-byte 64)))

(declaim (type present-vrepack *present-vrepack*)
         (type (unsigned-byte 64) *present-idxrepack-gpu-dispatches* *present-idxrepack-gpu-bytes*))
(defparameter *present-vrepack* (make-present-vrepack))
(defparameter *present-idxrepack-gpu-dispatches* 0)
(defparameter *present-idxrepack-gpu-bytes* 0)

(defconstant +idxrepack-widen8+ 0)
(defconstant +idxrepack-restart16+ 1)
(defconstant +idxrepack-restart32+ 2)
(defconstant +idxrepack-quads+ 3)
(defconstant +idxrepack-restride+ 4)
(defconstant +idxrepack-fan+ 5)
(defconstant +idxrepack-vrepack+ 6)

(defun present-idxrepack-cache-key (mode topo idx-type restart provoking &optional (line-poly 0))
  "Lossless *PRESENT-VREPACK* code key for index rewrite/expansion (disjoint from vertex formats < #x80000000
   and DX12 stride-pad #x8xxxxxxx). Full 32-bit restart-index is carried in the STRIDE field so modes never alias."
  (declare (type u32 mode topo idx-type restart provoking line-poly))
  (logior #x90000000
          (ash (logand mode 15) 24)
          (ash (logand topo #xFF) 16)
          (ash (logand idx-type 15) 12)
          (ash (logand restart 1) 11)
          (ash (logand provoking 1) 10)
          (ash (logand line-poly 1) 9)))

(defun present-vrepack-reset-ring ()
  "Clear all cached repacked vertex buffer entries on host upload-ring reset."
  (let ((vr *present-vrepack*))
    (present-clear-ring-cache vr (+present-vrepack-cap+) pvr-valid pvr-active pvr-pbm pvr-pbm-all))
  nil)

(defun present-vrepack-signal ()
  "Drop intra-job repacked vertex entries on signal/wait while preserving HW-watched entries."
  (let ((vr *present-vrepack*))
    (when (> (pvr-active vr) 0)
      (dotimes (i (+present-vrepack-cap+))
        (when (and (= (aref (pvr-valid vr) i) 1)
                   (let ((ew (aref (pvr-wseen vr) i)))
                     (declare (type u64 ew))
                     (or (= ew 0) (present-wseen-intrajob-p ew))))
          (setf (aref (pvr-valid vr) i) 0
                (pvr-active vr) (- (pvr-active vr) 1))))
      (when (= (pvr-active vr) 0)
        (present-pbm-clear (pvr-pbm vr))
        (setf (pvr-pbm-all vr) 0))))
  nil)

(defun present-vrepack-invalidate-range (address bytes)
  "Invalidate cached repacked vertex buffers whose guest span overlaps [ADDRESS, ADDRESS + BYTES)."
  (declare (type u64 address bytes))
  (let ((vr *present-vrepack*))
    (when (and (> (pvr-active vr) 0)
               (/= (present-pbm-hit-p (pvr-pbm vr) (pvr-pbm-all vr) address bytes) 0))
      (let ((end (present-u64-end address bytes)))
        (declare (type u64 end))
        (dotimes (i (+present-vrepack-cap+))
          (when (= (aref (pvr-valid vr) i) 1)
            (let* ((ea (aref (pvr-addr vr) i))
                   (eb (aref (pvr-gbytes vr) i))
                   (ee (present-u64-end ea (the u64 eb))))
              (declare (type u64 ea ee) (type u32 eb))
              (when (and (< ea end) (< address ee))
                (setf (aref (pvr-valid vr) i) 0
                      (pvr-active vr) (- (pvr-active vr) 1))))))
        (when (= (pvr-active vr) 0)
          (present-pbm-clear (pvr-pbm vr))
          (setf (pvr-pbm-all vr) 0)))))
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
    (present-sync-upload-epoch vr pvr-uploads pvr-last-upload present-vrepack-reset-ring up-gen cur-up t)
    (let ((base (present-vrepack-slot gbase stride code))
          (free #xFFFFFFFF)
          (same #xFFFFFFFF))
      (declare (type u32 base free same))
      (when (> (pvr-active vr) 0)
        (dotimes (k 8)
          (let ((s (logand (+ base k) (+present-vrepack-mask+))))
            (declare (type u32 s))
            (if (= (aref (pvr-valid vr) s) 1)
                (when (and (= (aref (pvr-addr vr) s) gbase)
                           (= (aref (pvr-stride vr) s) stride)
                           (= (aref (pvr-code vr) s) code)
                           (or (/= (logand (aref (pvr-offset vr) s) #x80000000) 0)
                               (< (aref (pvr-offset vr) s) cur-up)))
                  (let ((ew (aref (pvr-wseen vr) s)))
                    (declare (type u64 ew))
                    (if (or (/= (present-wpg-written-since-p gbase (the u64 (aref (pvr-gbytes vr) s)) ew) 0)
                            (/= (gfx-win-wb-overlaps-p gbase (aref (pvr-gbytes vr) s)) 0))
                        (progn
                          (setf (aref (pvr-valid vr) s) 0
                                (pvr-active vr) (- (pvr-active vr) 1))
                          (when (= free #xFFFFFFFF) (setq free s)))
                        (if (>= (aref (pvr-elems vr) s) elems)
                            (progn
                              (setf (pvr-hits vr) (+ (pvr-hits vr) 1))
                              (return-from present-vrepack-lookup (values (aref (pvr-offset vr) s) s)))
                            (when (= same #xFFFFFFFF)
                              (setq same s))))))
                (when (= free #xFFFFFFFF)
                  (setq free s))))))
      (setf (pvr-misses vr) (+ (pvr-misses vr) 1))
      (values #xFFFFFFFF (cond ((/= same #xFFFFFFFF) same)
                               ((/= free #xFFFFFFFF) free)
                               (t base))))))

(defun present-vrepack-store (p gbase gbytes stride code elems at slot &optional (wseen #xFFFFFFFFFFFFFFFF))
  "Store repacked vertex stream (GBASE, GBYTES, STRIDE, CODE, ELEMS) -> upload offset AT at SLOT."
  (declare (type present p) (type u64 gbase wseen) (type u32 gbytes stride code elems at slot))
  (let ((tok (if (= wseen #xFFFFFFFFFFFFFFFF) (present-wpg-arm-or-intrajob gbase (the u64 gbytes)) wseen)))
    (declare (type u64 tok))
    (when (= tok 0)
      (return-from present-vrepack-store at))
    (let* ((vr *present-vrepack*)
           (up-gen (pr-uploads p))
           (cur-up (pr-upload p)))
      (declare (type u32 up-gen cur-up))
      (present-sync-upload-epoch vr pvr-uploads pvr-last-upload present-vrepack-reset-ring up-gen cur-up)
      (when (= (aref (pvr-valid vr) slot) 0)
        (setf (pvr-active vr) (+ (pvr-active vr) 1)))
      (setf (aref (pvr-valid vr) slot) 1
            (aref (pvr-addr vr) slot) gbase
            (aref (pvr-gbytes vr) slot) gbytes
            (aref (pvr-stride vr) slot) stride
            (aref (pvr-code vr) slot) code
            (aref (pvr-elems vr) slot) elems
            (aref (pvr-offset vr) slot) at
            (aref (pvr-wseen vr) slot) tok
            (pvr-last-upload vr) cur-up)
      (when (/= (present-pbm-add (pvr-pbm vr) gbase gbytes) 0)
        (setf (pvr-pbm-all vr) 1))
      at)))

;;; ---- indexed-draw max-vertex cache (shared across all backends) -------------------------------------------
;;; An index buffer's largest index holds for one upload epoch, as the staged copy of the buffer does: a program's
;;; processor writes the next frame's indices to the same place, and nobody hears of it.
(defmacro +present-ibmax-cap+ () 256)
(defmacro +present-ibmax-mask+ () 255)

(define-present-soa-struct present-ibmax ibmx-
  (:arr addr 256 (unsigned-byte 64))
  (:arr icnt 256 (unsigned-byte 32))
  (:arr elem 256 (unsigned-byte 8))
  (:arr maxv 256 (unsigned-byte 32))
  (:arr gen 256 (unsigned-byte 32))
  (:arr wseen 256 (unsigned-byte 64))
  (epoch 1 :type (unsigned-byte 32))
  (uploads 0 :type (unsigned-byte 32))
  (pbm-all 0 :type (unsigned-byte 8))
  (:arr pbm 64 (unsigned-byte 64)))

(declaim (type present-ibmax *present-ibmax*))
(defparameter *present-ibmax* (make-present-ibmax))

(defun present-ibmax-invalidate ()
  "Invalidate all cached index-buffer max-vertex entries in O(1)."
  (let ((c *present-ibmax*))
    (present-bump-epoch (i (ibmx-epoch c) (+present-ibmax-cap+))
      (setf (aref (ibmx-gen c) i) 0))
    (setf (ibmx-pbm-all c) 0)
    (present-pbm-clear (ibmx-pbm c)))
  nil)

(defun present-ibmax-signal ()
  "Drop intra-job index-buffer max-vertex entries on signal/wait while preserving HW-watched entries."
  (let* ((ib *present-ibmax*)
         (ep (ibmx-epoch ib)))
    (declare (type u32 ep))
    (dotimes (i (+present-ibmax-cap+))
      (when (and (= (aref (ibmx-gen ib) i) ep)
                 (let ((ew (aref (ibmx-wseen ib) i)))
                   (declare (type u64 ew))
                   (or (= ew 0) (present-wseen-intrajob-p ew))))
        (setf (aref (ibmx-gen ib) i) 0))))
  nil)

(defun present-ibmax-invalidate-range (address bytes)
  "Invalidate cached index-buffer max-vertex entries overlapping [ADDRESS, ADDRESS + BYTES)."
  (declare (type u64 address bytes))
  (let ((c *present-ibmax*))
    (when (/= (present-pbm-hit-p (ibmx-pbm c) (ibmx-pbm-all c) address bytes) 0)
      (let ((ep (ibmx-epoch c))
            (end (present-u64-end address bytes)))
        (declare (type u32 ep) (type u64 end))
        (dotimes (i (+present-ibmax-cap+))
          (when (= (aref (ibmx-gen c) i) ep)
            (let* ((ea (aref (ibmx-addr c) i))
                   (eb (* (the u64 (aref (ibmx-icnt c) i)) (aref (ibmx-elem c) i)))
                   (ee (present-u64-end ea eb)))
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
        (let ((span (* (the u64 icnt) elem))
              (ew (aref (ibmx-wseen c) s)))
          (declare (type u64 span ew))
          (if (or (/= (gfx-win-wb-overlaps-p addr span) 0)
                  (/= (present-wpg-written-since-p addr span ew) 0))
              (progn (setf (aref (ibmx-gen c) s) 0) #xFFFFFFFF)
              (aref (ibmx-maxv c) s)))
        #xFFFFFFFF)))

(defun present-ibmax-store (addr icnt elem maxv &optional (wseen #xFFFFFFFFFFFFFFFF))
  "Store cached max index MAXV for (ADDR, ICNT, ELEM) -> MAXV."
  (declare (type u64 addr wseen) (type u32 icnt elem maxv))
  (let ((tok (if (= wseen #xFFFFFFFFFFFFFFFF) (present-wpg-arm-or-intrajob addr (* (the u64 icnt) elem)) wseen)))
    (declare (type u64 tok))
    (when (= tok 0)
      (return-from present-ibmax-store maxv))
    (let* ((c *present-ibmax*)
           (s (present-ibmax-slot addr icnt elem)))
      (declare (type u32 s))
      (setf (aref (ibmx-addr c) s) addr
            (aref (ibmx-icnt c) s) icnt
            (aref (ibmx-elem c) s) elem
            (aref (ibmx-maxv c) s) maxv
            (aref (ibmx-gen c) s) (ibmx-epoch c)
            (aref (ibmx-wseen c) s) tok)
      (when (/= (present-pbm-add (ibmx-pbm c) addr (* (the u64 icnt) elem)) 0)
        (setf (ibmx-pbm-all c) 1))
      maxv)))

;;; ---- shared per-unit texture-handle memoization cache (non-RT sampled textures) ----------------------------
(defmacro +present-tmemo-cap+ () 2048)
(defmacro +present-tmemo-mask+ () 2047)

(define-present-soa-struct present-tmemo ptm-
  (:arr handle 2048 (unsigned-byte 32))
  (:arr tag 2048 (unsigned-byte 32))
  (:arr frame 2048 (unsigned-byte 32))
  (:arr view 2048 (unsigned-byte 64))
  (:arr smp 2048 (unsigned-byte 64))
  (:arr img 2048 (unsigned-byte 32))
  (:arr gen 2048 (unsigned-byte 32))
  (:arr tk-tic 2048 (unsigned-byte 32))
  (:arr tk-frame 2048 (unsigned-byte 32))
  (:arr tk-gen 2048 (unsigned-byte 32))
  (:arr tk-kind 2048 (unsigned-byte 8))
  (epoch 1 :type (unsigned-byte 32))
  ;; per-pass RT texture-unit memoization (512 entries, invalidated in O(1) when render pass or epoch changes)
  (:arr rt-handle 512 (unsigned-byte 32))
  (:arr rt-tag 512 (unsigned-byte 32))
  (:arr rt-frame 512 (unsigned-byte 32))
  (:arr rt-view 512 (unsigned-byte 64))
  (:arr rt-smp 512 (unsigned-byte 64))
  (:arr rt-img 512 (unsigned-byte 32))
  (:arr rt-gen 512 (unsigned-byte 32))
  (rt-epoch 1 :type (unsigned-byte 32))
  (img-bloom 0 :type (unsigned-byte 64)))

(declaim (type present-tmemo *present-tmemo*))
(defparameter *present-tmemo* (make-present-tmemo))

(defmacro define-present-tmemo-pair (lookup-name store-name slot-expr epoch-acc gen-acc handle-acc tag-acc frame-acc view-acc smp-acc img-acc lookup-doc store-doc)
  "Define direct-mapped texture-unit memoization LOOKUP-NAME and STORE-NAME over *PRESENT-TMEMO*."
  `(progn
     (defun ,lookup-name (handle tag frame)
       ,lookup-doc
       (declare (type u32 handle tag frame))
       (let* ((c *present-tmemo*)
              (s ,slot-expr)
              (ep (,epoch-acc c)))
         (declare (type u32 s ep))
         (if (and (/= ep 0)
                  (= (aref (,gen-acc c) s) ep)
                  (= (aref (,frame-acc c) s) frame)
                  (= (aref (,handle-acc c) s) handle)
                  (= (aref (,tag-acc c) s) tag))
             (values 1 (aref (,view-acc c) s) (aref (,smp-acc c) s) (aref (,img-acc c) s))
             (values 0 0 0 0))))
     (defun ,store-name (handle tag frame view smp &optional (img 0))
       ,store-doc
       (declare (type u32 handle tag frame img) (type u64 view smp))
       (let* ((c *present-tmemo*)
              (s ,slot-expr)
              (ep (,epoch-acc c)))
         (declare (type u32 s ep))
         (when (= ep 0)
           (setq ep 1)
           (setf (,epoch-acc c) 1))
         (setf (aref (,handle-acc c) s) handle
               (aref (,tag-acc c) s) tag
               (aref (,frame-acc c) s) frame
               (aref (,view-acc c) s) view
               (aref (,smp-acc c) s) smp
               (aref (,img-acc c) s) img
               (aref (,gen-acc c) s) ep)
         (when (/= img 0)
           (setf (ptm-img-bloom c) (logior (ptm-img-bloom c) (ash (the u64 1) (logand img 63))))))
       nil)))

(defun present-rt-tmemo-invalidate ()
  "Invalidate per-pass RT texture-unit memoization in O(1)."
  (let ((c *present-tmemo*))
    (present-bump-epoch (i (ptm-rt-epoch c) 512)
      (setf (aref (ptm-rt-gen c) i) 0)))
  nil)

(define-present-tmemo-pair present-rt-tmemo-lookup present-rt-tmemo-store
  (logand (logxor handle (ash handle -9) (wrap 32 (* tag #x9E3779B1))) 511)
  ptm-rt-epoch ptm-rt-gen ptm-rt-handle ptm-rt-tag ptm-rt-frame ptm-rt-view ptm-rt-smp ptm-rt-img
  "Look up cached per-pass RT (VIEW, SMP, IMG) for (HANDLE, TAG, FRAME) -> (values hit view smp img)."
  "Store resolved (VIEW, SMP, IMG) for a non-attached RT sampled texture within the current pass and FRAME.")

(defun present-tmemo-invalidate ()
  "Invalidate all cached texture-unit handle resolutions and TIC numeric kinds in O(1)."
  (let ((c *present-tmemo*))
    (present-bump-epoch (i (ptm-epoch c) (+present-tmemo-cap+))
      (setf (aref (ptm-gen c) i) 0
            (aref (ptm-tk-gen c) i) 0))
    (setf (ptm-img-bloom c) 0))
  (present-rt-tmemo-invalidate)
  nil)

(defun present-tmemo-bloom-mark (img)
  "Mark host image IMG (e.g. an underlying render target aliased by a crop/snapshot) in *PRESENT-TMEMO* bloom filter."
  (declare (type u32 img))
  (when (/= img 0)
    (let ((c *present-tmemo*))
      (setf (ptm-img-bloom c) (logior (ptm-img-bloom c) (ash (the u64 1) (logand img 63))))))
  nil)

(defun present-tmemo-img-aliased-p (img)
  "1 when host image IMG may be present in *PRESENT-TMEMO* (64-bit bloom filter, zero false negatives), else 0."
  (declare (type u32 img))
  (if (and (/= img 0) (logbitp (logand img 63) (ptm-img-bloom *present-tmemo*))) 1 0))

(defun present-tmemo-invalidate-if-aliased (img)
  "Invalidate *PRESENT-TMEMO* only when written storage image IMG aliases a memoized sampled texture -> 1 if invalidated, 0 if skipped."
  (declare (type u32 img))
  (if (/= (present-tmemo-img-aliased-p img) 0)
      (progn (present-tmemo-invalidate) 1)
      0))

(defun present-tkind-lookup (tic frame)
  "Look up cached TIC numeric kind (0..2) for (TIC, FRAME) -> kind or 255 on miss."
  (declare (type u32 tic frame))
  (let* ((c *present-tmemo*)
         (s (logand (logxor tic (ash tic -11)) (+present-tmemo-mask+)))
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
         (s (logand (logxor tic (ash tic -11)) (+present-tmemo-mask+)))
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
  (logand (logxor handle (ash handle -11) (wrap 32 (* tag #x9E3779B1)))
          (+present-tmemo-mask+)))

(define-present-tmemo-pair present-tmemo-lookup present-tmemo-store
  (present-tmemo-slot handle tag)
  ptm-epoch ptm-gen ptm-handle ptm-tag ptm-frame ptm-view ptm-smp ptm-img
  "Look up cached (VIEW, SMP, IMG) for (HANDLE, TAG, FRAME) -> (values hit view smp img)."
  "Store resolved (VIEW, SMP, IMG) for non-RT sampled texture (HANDLE, TAG, FRAME).")

;;; ---- shared compute/shader storage-window & writeback coherence table ---------------------------

(defconstant +gfx-win-cap+ 32)
(defmacro +gfx-win-wb-cap+ () (build-value :gfx-wins 32))

(defmacro define-gfx-win-tables ()
  (let ((wcap (build-value :gfx-wins 32)))
    `(progn
       (declaim (type (simple-array u64 (32)) *gfx-win-addr* *gfx-win-size*)
                (type (simple-array u64 (,wcap)) *gfx-win-wb-addr* *gfx-win-sel-addr*
                                                 *gfx-win-wb-entry-gen* *gfx-win-wb-flushed-gen*)
                (type (simple-array u32 (,wcap)) *gfx-win-wb-size* *gfx-win-wb-off*
                                                 *gfx-win-wb-pack*
                                                 *gfx-win-sel-size* *gfx-win-sel-off*)
                (type (simple-array u8 (,wcap)) *gfx-win-sel-mark*)
                (type u32 *gfx-win-count* *gfx-win-wb-count*)
                (type u64 *gfx-win-dispatches* *gfx-win-wb-dispatches* *gfx-win-wb-windows* *gfx-win-wb-bytes*))
       (defvar *gfx-win-addr* (make-array 32 :element-type 'u64 :initial-element 0))
       (defvar *gfx-win-size* (make-array 32 :element-type 'u64 :initial-element 0))
       (defparameter *gfx-win-count* 0)
       (defvar *gfx-win-wb-addr* (make-array ,wcap :element-type 'u64 :initial-element 0))
       (defvar *gfx-win-wb-size* (make-array ,wcap :element-type 'u32 :initial-element 0))
       (defvar *gfx-win-wb-off*  (make-array ,wcap :element-type 'u32 :initial-element 0))
       (defvar *gfx-win-wb-pack* (make-array ,wcap :element-type 'u32 :initial-element 0))
       (defvar *gfx-win-wb-entry-gen*   (make-array ,wcap :element-type 'u64 :initial-element 0))
       (defvar *gfx-win-wb-flushed-gen* (make-array ,wcap :element-type 'u64 :initial-element 0))
       (defvar *gfx-win-sel-addr* (make-array ,wcap :element-type 'u64 :initial-element 0))
       (defvar *gfx-win-sel-size* (make-array ,wcap :element-type 'u32 :initial-element 0))
       (defvar *gfx-win-sel-off*  (make-array ,wcap :element-type 'u32 :initial-element 0))
       (defvar *gfx-win-sel-mark* (make-array ,wcap :element-type 'u8 :initial-element 0))
       (defparameter *gfx-win-wb-count* 0)
       (defparameter *gfx-win-wb-next-word* 448)
       (declaim (type u32 *gfx-win-wb-next-word*)))))
(define-gfx-win-tables)

(defparameter *gfx-win-dispatches* 0)
(defparameter *gfx-win-wb-dispatches* 0)
(defparameter *gfx-win-wb-windows* 0)
(defparameter *gfx-win-wb-bytes* 0)
(defparameter *gfx-win-direct-binds* 0)
(defparameter *gfx-win-direct-bytes* 0)
(defparameter *gfx-win-wb-gen* 1)
(defparameter *gfx-win-wb-write-gen* 1)
(declaim (type u64 *gfx-win-direct-binds* *gfx-win-direct-bytes* *gfx-win-wb-gen* *gfx-win-wb-write-gen*))

(defun gfx-win-wb-gen () *gfx-win-wb-gen*)
(defun gfx-win-wb-write-gen () *gfx-win-wb-write-gen*)

(defun gfx-win-wb-gen-bump ()
  (let ((g (wrap 64 (+ *gfx-win-wb-gen* 1))))
    (declare (type u64 g))
    (setq *gfx-win-wb-gen* (if (= g 0) 1 g)))
  nil)

(defun gfx-win-wb-write-gen-bump ()
  (let ((g (wrap 64 (+ *gfx-win-wb-write-gen* 1))))
    (declare (type u64 g))
    (setq *gfx-win-wb-write-gen* (if (= g 0) 1 g)))
  nil)

(defun gfx-win-reset ()
  "Clear pending storage-window ranges for the next dispatch/draw."
  (setq *gfx-win-count* 0)
  nil)

(defun gfx-win-add (addr size)
  "Register deduplicated storage window [ADDR, ADDR + SIZE) (up to 32)."
  (declare (type u64 addr size))
  (when (and (/= addr 0) (> size 0))
    (dotimes (i *gfx-win-count*)
      (when (= (aref *gfx-win-addr* i) addr)
        (when (> size (aref *gfx-win-size* i))
          (setf (aref *gfx-win-size* i) size))
        (return-from gfx-win-add nil)))
    (when (< *gfx-win-count* +gfx-win-cap+)
      (let ((k *gfx-win-count*))
        (declare (type u32 k))
        (setf (aref *gfx-win-addr* k) addr
              (aref *gfx-win-size* k) size
              *gfx-win-count* (1+ k)))))
  nil)

(defun gfx-win-count () *gfx-win-count*)
(defun gfx-win-addr (i) (declare (type u32 i)) (aref *gfx-win-addr* i))
(defun gfx-win-size (i) (declare (type u32 i)) (aref *gfx-win-size* i))

(defun gfx-win-wb-reset ()
  "Clear recorded storage-window writeback descriptors and reset next word offset (256-byte aligned)."
  (dotimes (i *gfx-win-wb-count*)
    (setf (aref *gfx-win-wb-entry-gen* i) 0
          (aref *gfx-win-wb-flushed-gen* i) 0))
  (setq *gfx-win-wb-count* 0
        *gfx-win-wb-next-word* 448)
  (gfx-win-wb-gen-bump)
  (present-ro-ssbo-reset)
  nil)

(defun gfx-win-wb-find (addr size)
  "Return byte offset in backend buffer if [ADDR, ADDR + SIZE) is already GPU-resident in GFX-WIN-WB, else #xFFFFFFFF."
  (declare (type u64 addr) (type u32 size))
  (dotimes (i *gfx-win-wb-count* #xFFFFFFFF)
    (when (and (= (aref *gfx-win-wb-addr* i) addr)
               (<= size (aref *gfx-win-wb-size* i)))
      (return-from gfx-win-wb-find (aref *gfx-win-wb-off* i)))))

(defun gfx-win-wb-locate (addr size)
  "Return exact byte offset in backend buffer when sub-range [ADDR, ADDR + SIZE) lies completely inside a pending
   GPU-resident compute storage window (for zero-copy direct VB/IB/CB binding), else #xFFFFFFFF."
  (declare (type u64 addr) (type u32 size))
  (let ((n *gfx-win-wb-count*))
    (declare (type u32 n))
    (when (or (= n 0) (= addr 0) (= size 0))
      (return-from gfx-win-wb-locate #xFFFFFFFF))
    (let ((end (present-u64-end addr (the u64 size))))
      (declare (type u64 end))
      (dotimes (step n #xFFFFFFFF)
        (let* ((i (- (1- n) step))
               (wa (aref *gfx-win-wb-addr* i))
               (ws (the u64 (aref *gfx-win-wb-size* i)))
               (we (present-u64-end wa ws)))
          (declare (type u32 i) (type u64 wa ws we))
          (cond
            ((and (>= addr wa) (<= end we))
             (return-from gfx-win-wb-locate
               (wrap 32 (+ (aref *gfx-win-wb-off* i) (wrap 32 (- addr wa))))))
            ((and (< addr we) (< wa end))
             (return-from gfx-win-wb-locate #xFFFFFFFF))))))))

(defun gfx-win-wb-span-from (addr)
  "Return the maximal contiguous byte span starting at ADDR that lies inside a pending GPU-resident compute
   storage window without crossing a newer overlapping window (so gfx-win-wb-locate succeeds), or 0."
  (declare (type u64 addr))
  (let ((n *gfx-win-wb-count*)
        (cap #xFFFFFFFFFFFFFFFF))
    (declare (type u32 n) (type u64 cap))
    (when (or (= n 0) (= addr 0))
      (return-from gfx-win-wb-span-from 0))
    (dotimes (step n 0)
      (let* ((i (- (1- n) step))
             (wa (aref *gfx-win-wb-addr* i))
             (ws (the u64 (aref *gfx-win-wb-size* i)))
             (we (present-u64-end wa ws)))
        (declare (type u32 i) (type u64 wa ws we))
        (cond
          ((and (>= addr wa) (< addr we))
           (let ((hi (if (< cap we) cap we)))
             (declare (type u64 hi))
             (return-from gfx-win-wb-span-from
               (if (> hi addr) (wrap 32 (min (- hi addr) #xFFFFFFFF)) 0))))
          ((and (> wa addr) (< wa cap))
           (setq cap wa)))))))

(defun gfx-win-wb-gap-from (addr max-bytes)
  "Return the maximal contiguous byte span (up to MAX-BYTES) starting at ADDR that does NOT overlap
   any pending gfx-win-wb window, or 0 if ADDR itself lies inside a pending window."
  (declare (type u64 addr) (type u32 max-bytes))
  (let ((n *gfx-win-wb-count*)
        (cap (present-u64-end addr (the u64 max-bytes))))
    (declare (type u32 n) (type u64 cap))
    (when (or (= n 0) (= max-bytes 0))
      (return-from gfx-win-wb-gap-from max-bytes))
    (dotimes (i n)
      (let* ((wa (aref *gfx-win-wb-addr* i))
             (ws (the u64 (aref *gfx-win-wb-size* i)))
             (we (present-u64-end wa ws)))
        (declare (type u64 wa ws we))
        (when (> ws 0)
          (cond
            ((and (>= addr wa) (< addr we))
             (return-from gfx-win-wb-gap-from 0))
            ((and (> wa addr) (< wa cap))
             (setq cap wa))))))
    (if (> cap addr) (wrap 32 (min (- cap addr) (the u64 max-bytes))) 0)))

(defun gfx-win-wb-next-piece (addr remaining)
  "Classify the next contiguous piece of [ADDR, ADDR + REMAINING) relative to pending gfx-win-wb windows.
   Returns (values kind goff len):
     kind = 1: contiguous CWB slice at backend offset GOFF of LEN bytes (newest-window-wins via gfx-win-wb-span-from).
     kind = 0: contiguous clean-WMEM gap (zero CWB overlap) of LEN bytes (GOFF = 0) via gfx-win-wb-gap-from.
   Returns (values 0 0 0) when REMAINING = 0 or ADDR = 0 or a piece cannot be located."
  (declare (type u64 addr) (type u32 remaining)
           (values u8 u32 u32))
  (when (or (= remaining 0) (= addr 0))
    (return-from gfx-win-wb-next-piece (values 0 0 0)))
  (let ((wb-sp (gfx-win-wb-span-from addr)))
    (declare (type u32 wb-sp))
    (if (> wb-sp 0)
        (let* ((chunk (if (< remaining wb-sp) remaining wb-sp))
               (goff (gfx-win-wb-locate addr chunk)))
          (declare (type u32 chunk goff))
          (if (= goff #xFFFFFFFF)
              (values 0 0 0)
              (values 1 goff chunk)))
        (let ((gap (gfx-win-wb-gap-from addr remaining)))
          (declare (type u32 gap))
          (values 0 0 gap)))))

(defmacro present-dma-copy-chunks-body (src bytes
                                        &key cpu-total-sym reserve-up-form
                                             pos-sym src-goff-sym up-off-sym chunk-sym
                                             copy-ssbo-form copy-up-form)
  "Atomically copy [SRC, SRC + BYTES) (arbitrary mix of 1/multiple gfx-win-wb windows and guest CPU RAM gaps)
   in 3 phases: (0) count CPU gap bytes & verify chunking, (1) reserve upload once & stage all CPU gaps via
   PRESENT-GUEST-PUT, (2) issue GPU copies in order. Returns 1 on success, 0 on failure (zero GPU writes
   issued if phase 0 or 1 fails)."
  (let ((s (gensym "SRC")) (b (gensym "BYTES"))
        (pos (or pos-sym (gensym "POS")))
        (cur (gensym "CUR")) (rem (gensym "REM"))
        (wb-sp (gensym "WBSP")) (gap (gensym "GAP"))
        (chunk (or chunk-sym (gensym "CHUNK")))
        (sgoff (or src-goff-sym (gensym "SGOFF")))
        (ctot (or cpu-total-sym (gensym "CTOT")))
        (chunks (gensym "CHUNKS"))
        (up-base (gensym "UPBASE")) (up-pos (gensym "UPPOS"))
        (uoff (or up-off-sym (gensym "UOFF")))
        (ok (gensym "OK")))
    `(let ((,s ,src) (,b ,bytes) (,pos 0) (,ctot 0) (,chunks 0) (,up-base 0) (,ok 1))
       (declare (type u64 ,s) (type u32 ,b ,pos ,ctot ,chunks ,up-base) (type u8 ,ok))
       ;; Phase 0: count total CPU gap bytes and validate every chunk before touching upload ring or GPU.
       (loop while (and (= ,ok 1) (< ,pos ,b)) do
         (let* ((,cur (wrap 64 (+ ,s (the u64 ,pos))))
                (,rem (- ,b ,pos))
                (,wb-sp (gfx-win-wb-span-from ,cur)))
           (declare (type u64 ,cur) (type u32 ,rem ,wb-sp))
           (setq ,chunks (+ ,chunks 1))
           (cond
             ((> ,chunks 256)
              (setq ,ok 0))
             ((> ,wb-sp 0)
              (let* ((,chunk (if (< ,rem ,wb-sp) ,rem ,wb-sp))
                     (,sgoff (gfx-win-wb-locate ,cur ,chunk)))
                (declare (type u32 ,chunk ,sgoff))
                (if (= ,sgoff #xFFFFFFFF)
                    (setq ,ok 0)
                    (setq ,pos (wrap 32 (+ ,pos ,chunk))))))
             (t
              (let ((,gap (gfx-win-wb-gap-from ,cur ,rem)))
                (declare (type u32 ,gap))
                (if (or (= ,gap 0) (> ,gap (- #xFFFFFFFF ,ctot)))
                    (setq ,ok 0)
                    (setq ,ctot (wrap 32 (+ ,ctot ,gap))
                          ,pos (wrap 32 (+ ,pos ,gap)))))))))
       ;; Phase 1: reserve upload ring once and stage all CPU gap chunks.
       (when (and (= ,ok 1) (> ,ctot 0))
         (setq ,up-base ,reserve-up-form)
         (if (= ,up-base #xFFFFFFFF)
             (setq ,ok 0)
             (let ((,up-pos 0))
               (declare (type u32 ,up-pos))
               (setq ,pos 0)
               (loop while (and (= ,ok 1) (< ,pos ,b)) do
                 (let* ((,cur (wrap 64 (+ ,s (the u64 ,pos))))
                        (,rem (- ,b ,pos))
                        (,wb-sp (gfx-win-wb-span-from ,cur)))
                   (declare (type u64 ,cur) (type u32 ,rem ,wb-sp))
                   (if (> ,wb-sp 0)
                       (setq ,pos (wrap 32 (+ ,pos (if (< ,rem ,wb-sp) ,rem ,wb-sp))))
                       (let ((,gap (gfx-win-wb-gap-from ,cur ,rem)))
                         (declare (type u32 ,gap))
                         (if (or (= ,gap 0)
                                 (= (present-guest-put (wrap 32 (+ ,up-base ,up-pos)) ,cur ,gap) 0))
                             (setq ,ok 0)
                             (setq ,up-pos (wrap 32 (+ ,up-pos ,gap))
                                   ,pos (wrap 32 (+ ,pos ,gap)))))))))))
       ;; Phase 2: issue GPU copies for all CWB and staged CPU gap chunks in order.
       (when (= ,ok 1)
         (let ((,up-pos 0))
           (declare (type u32 ,up-pos))
           (setq ,pos 0)
           (loop while (and (= ,ok 1) (< ,pos ,b)) do
             (let* ((,cur (wrap 64 (+ ,s (the u64 ,pos))))
                    (,rem (- ,b ,pos))
                    (,wb-sp (gfx-win-wb-span-from ,cur)))
               (declare (type u64 ,cur) (type u32 ,rem ,wb-sp))
               (if (> ,wb-sp 0)
                   (let* ((,chunk (if (< ,rem ,wb-sp) ,rem ,wb-sp))
                          (,sgoff (gfx-win-wb-locate ,cur ,chunk)))
                     (declare (type u32 ,chunk ,sgoff))
                     (if (or (= ,sgoff #xFFFFFFFF) (= ,copy-ssbo-form 0))
                         (setq ,ok 0)
                         (setq ,pos (wrap 32 (+ ,pos ,chunk)))))
                   (let* ((,chunk (gfx-win-wb-gap-from ,cur ,rem))
                          (,uoff (wrap 32 (+ ,up-base ,up-pos))))
                     (declare (type u32 ,chunk ,uoff))
                     (if (or (= ,chunk 0) (= ,copy-up-form 0))
                         (setq ,ok 0)
                         (setq ,up-pos (wrap 32 (+ ,up-pos ,chunk))
                               ,pos (wrap 32 (+ ,pos ,chunk))))))))))
       ,ok)))

(defun gfx-win-wb-prune-covered (addr size)
  "Remove any pending writeback windows completely contained inside [ADDR, ADDR + SIZE), preserving order."
  (declare (type u64 addr) (type u32 size))
  (let ((n *gfx-win-wb-count*)
        (keep 0))
    (declare (type u32 n keep))
    (when (or (= n 0) (= size 0)) (return-from gfx-win-wb-prune-covered 0))
    (let ((end (present-u64-end addr (the u64 size))))
      (declare (type u64 end))
      (dotimes (i n)
        (let* ((wa (aref *gfx-win-wb-addr* i))
               (ws32 (aref *gfx-win-wb-size* i))
               (wo (aref *gfx-win-wb-off* i))
               (ws (the u64 ws32))
               (we (present-u64-end wa ws)))
          (declare (type u64 wa ws we) (type u32 ws32 wo))
          (unless (and (>= wa addr) (<= we end))
            (when (/= keep i)
              (setf (aref *gfx-win-wb-addr* keep) wa
                    (aref *gfx-win-wb-size* keep) ws32
                    (aref *gfx-win-wb-off* keep) wo
                    (aref *gfx-win-wb-entry-gen* keep) (aref *gfx-win-wb-entry-gen* i)
                    (aref *gfx-win-wb-flushed-gen* keep) (aref *gfx-win-wb-flushed-gen* i)))
            (setq keep (1+ keep))))))
    (let ((removed (- n keep)))
      (declare (type u32 removed))
      (setq *gfx-win-wb-count* keep)
      (when (> removed 0) (gfx-win-wb-gen-bump))
      removed)))

(defun gfx-win-wb-prune-clean-range (addr bytes)
  "Remove any already-flushed/clean writeback windows overlapping [ADDR, ADDR + BYTES), preserving order -> removed count."
  (declare (type u64 addr bytes))
  (let ((n *gfx-win-wb-count*)
        (keep 0))
    (declare (type u32 n keep))
    (when (or (= n 0) (= bytes 0)) (return-from gfx-win-wb-prune-clean-range 0))
    (let ((end (present-u64-end addr bytes)))
      (declare (type u64 end))
      (dotimes (i n)
        (let* ((wa (aref *gfx-win-wb-addr* i))
               (ws32 (aref *gfx-win-wb-size* i))
               (wo (aref *gfx-win-wb-off* i))
               (ws (the u64 ws32))
               (we (present-u64-end wa ws))
               (eg (aref *gfx-win-wb-entry-gen* i))
               (fg (aref *gfx-win-wb-flushed-gen* i)))
          (declare (type u64 wa ws we eg fg) (type u32 ws32 wo))
          (unless (and (< addr we) (< wa end)
                       (/= fg 0) (>= fg eg))
            (when (/= keep i)
              (setf (aref *gfx-win-wb-addr* keep) wa
                    (aref *gfx-win-wb-size* keep) ws32
                    (aref *gfx-win-wb-off* keep) wo
                    (aref *gfx-win-wb-entry-gen* keep) eg
                    (aref *gfx-win-wb-flushed-gen* keep) fg))
            (setq keep (1+ keep))))))
    (let ((removed (- n keep)))
      (declare (type u32 removed))
      (setq *gfx-win-wb-count* keep)
      (when (= keep 0) (setq *gfx-win-wb-next-word* 448))
      (when (> removed 0) (gfx-win-wb-gen-bump))
      removed)))

(defun gfx-win-wb-next-word () *gfx-win-wb-next-word*)
(defun gfx-win-wb-set-next-word (w) (declare (type u32 w)) (setq *gfx-win-wb-next-word* w))

(defun gfx-win-wb-record (addr size buf-off)
  "Record staged storage window [ADDR, ADDR + SIZE) located at byte offset BUF-OFF in the backend buffer (deduplicated
   only when no newer entry overlaps the existing entry or new span)."
  (declare (type u64 addr) (type u32 size buf-off))
  (when (and (/= addr 0) (> size 0))
    (present-tmemo-invalidate)
    (let ((n *gfx-win-wb-count*))
      (declare (type u32 n))
      (dotimes (i n)
        (when (and (= (aref *gfx-win-wb-addr* i) addr)
                   (= (aref *gfx-win-wb-off* i) buf-off))
          (let* ((ws (aref *gfx-win-wb-size* i))
                 (span (if (> size ws) size ws))
                 (end (present-u64-end addr (the u64 span)))
                 (blocked 0))
            (declare (type u32 ws span) (type u64 end) (type u1 blocked))
            (dotimes (step (- (1- n) i))
              (let* ((j (+ i 1 step))
                     (ja (aref *gfx-win-wb-addr* j))
                     (js (the u64 (aref *gfx-win-wb-size* j)))
                     (je (present-u64-end ja js)))
                (declare (type u32 j) (type u64 ja js je))
                (when (and (> js 0) (< addr je) (< ja end))
                  (setq blocked 1)
                  (return))))
            (when (= blocked 0)
              (when (> size ws)
                (setf (aref *gfx-win-wb-size* i) size)
                (gfx-win-wb-gen-bump))
              (gfx-win-wb-write-gen-bump)
              (setf (aref *gfx-win-wb-entry-gen* i) *gfx-win-wb-write-gen*
                    (aref *gfx-win-wb-flushed-gen* i) 0)
              (return-from gfx-win-wb-record nil))))))
    (when (< *gfx-win-wb-count* (+gfx-win-wb-cap+))
      (let ((k *gfx-win-wb-count*))
        (declare (type u32 k))
        (gfx-win-wb-gen-bump)
        (gfx-win-wb-write-gen-bump)
        (setf (aref *gfx-win-wb-addr* k) addr
              (aref *gfx-win-wb-size* k) size
              (aref *gfx-win-wb-off* k) buf-off
              (aref *gfx-win-wb-entry-gen* k) *gfx-win-wb-write-gen*
              (aref *gfx-win-wb-flushed-gen* k) 0
              *gfx-win-wb-count* (1+ k)))))
  nil)

(defun gfx-win-wb-count () *gfx-win-wb-count*)
(defun gfx-win-wb-addr (i) (declare (type u32 i)) (aref *gfx-win-wb-addr* i))
(defun gfx-win-wb-size (i) (declare (type u32 i)) (aref *gfx-win-wb-size* i))
(defun gfx-win-wb-off  (i) (declare (type u32 i)) (aref *gfx-win-wb-off* i))
(defun gfx-win-wb-set-off (i off) (declare (type u32 i off)) (setf (aref *gfx-win-wb-off* i) off) nil)
(defun gfx-win-wb-pack-off (i) (declare (type u32 i)) (aref *gfx-win-wb-pack* i))
(defun gfx-win-wb-set-pack-off (i off) (declare (type u32 i off)) (setf (aref *gfx-win-wb-pack* i) off) nil)
(defun gfx-win-wb-entry-gen (i) (declare (type u32 i)) (aref *gfx-win-wb-entry-gen* i))
(defun gfx-win-wb-flushed-gen (i) (declare (type u32 i)) (aref *gfx-win-wb-flushed-gen* i))
(defun gfx-win-wb-set-flushed-gen (i gen) (declare (type u32 i) (type u64 gen)) (setf (aref *gfx-win-wb-flushed-gen* i) gen) nil)
(defun gfx-win-wb-touch-range (addr bytes)
  "Mark any pending writeback window overlapping [ADDR, ADDR + BYTES) dirty (entry-gen = write-gen, flushed-gen = 0)."
  (declare (type u64 addr bytes))
  (let ((n *gfx-win-wb-count*))
    (declare (type u32 n))
    (when (and (> n 0) (> bytes 0))
      (let ((end (present-u64-end addr bytes))
            (gen *gfx-win-wb-write-gen*))
        (declare (type u64 end gen))
        (dotimes (i n)
          (let* ((wa (aref *gfx-win-wb-addr* i))
                 (ws (the u64 (aref *gfx-win-wb-size* i)))
                 (we (present-u64-end wa ws)))
            (declare (type u64 wa ws we))
            (when (and (> ws 0) (< addr we) (< wa end))
              (setf (aref *gfx-win-wb-entry-gen* i) gen
                    (aref *gfx-win-wb-flushed-gen* i) 0)))))))
  nil)
(defun gfx-win-wb-mark-p (i) (declare (type u32 i)) (aref *gfx-win-sel-mark* i))

(defun gfx-win-wb-marked-overlaps-p (addr bytes)
  "Return 1 if any window currently marked in *GFX-WIN-SEL-MARK* overlaps [ADDR, ADDR + BYTES), else 0."
  (declare (type u64 addr bytes))
  (let ((n *gfx-win-wb-count*))
    (declare (type u32 n))
    (when (or (= n 0) (= bytes 0))
      (return-from gfx-win-wb-marked-overlaps-p 0))
    (dotimes (i n 0)
      (when (/= (aref *gfx-win-sel-mark* i) 0)
        (let ((wa (aref *gfx-win-wb-addr* i))
              (ws (the u64 (aref *gfx-win-wb-size* i))))
          (declare (type u64 wa ws))
          (when (and (> ws 0)
                     (if (>= addr wa)
                         (< (- addr wa) ws)
                         (< (- wa addr) bytes)))
            (return 1)))))))

(defun gfx-win-wb-live-bytes ()
  "Return total live bytes across all recorded writeback windows (saturating at #xFFFFFFFF)."
  (let ((n *gfx-win-wb-count*) (tot 0))
    (declare (type u32 n) (type u64 tot))
    (dotimes (i n)
      (setq tot (+ tot (the u64 (aref *gfx-win-wb-size* i)))))
    (if (> tot #xFFFFFFFF) #xFFFFFFFF (wrap 32 tot))))

(defun gfx-win-wb-live-bytes-range ()
  "Return total live bytes across windows marked by the most recent GFX-WIN-WB-MARK-RANGE / SPAN-RANGE."
  (let ((n *gfx-win-wb-count*) (tot 0))
    (declare (type u32 n) (type u64 tot))
    (dotimes (i n)
      (when (/= (aref *gfx-win-sel-mark* i) 0)
        (setq tot (+ tot (the u64 (aref *gfx-win-wb-size* i))))))
    (if (> tot #xFFFFFFFF) #xFFFFFFFF (wrap 32 tot))))

(defun gfx-win-wb-span ()
  "Return (values min-off end-off) covering all recorded writeback windows in one coalesced buffer span."
  (let ((n *gfx-win-wb-count*)
        (lo #xFFFFFFFF)
        (hi 0))
    (declare (type u32 n lo hi))
    (when (= n 0) (return-from gfx-win-wb-span (values 0 0)))
    (dotimes (i n)
      (let* ((off (aref *gfx-win-wb-off* i))
             (end (wrap 32 (+ off (aref *gfx-win-wb-size* i)))))
        (declare (type u32 off end))
        (when (< off lo) (setq lo off))
        (when (> end hi) (setq hi end))))
    (values lo hi)))

(defun gfx-win-sel-addr (i) (declare (type u32 i)) (aref *gfx-win-sel-addr* i))
(defun gfx-win-sel-size (i) (declare (type u32 i)) (aref *gfx-win-sel-size* i))
(defun gfx-win-sel-off  (i) (declare (type u32 i)) (aref *gfx-win-sel-off* i))

(defun gfx-win-wb-mark-clear ()
  "Clear all selection marks in *GFX-WIN-SEL-MARK* for the active writeback windows."
  (dotimes (i *gfx-win-wb-count*)
    (setf (aref *gfx-win-sel-mark* i) 0))
  nil)

(defun gfx-win-wb-mark-set (i)
  "Mark active writeback window index I for selective extraction."
  (declare (type u32 i))
  (when (< i *gfx-win-wb-count*)
    (setf (aref *gfx-win-sel-mark* i) 1))
  nil)

(defun gfx-win-wb-close-marks ()
  "Compute the downward-in-age transitive overlap closure of currently marked windows in *GFX-WIN-SEL-MARK*
   so older windows overlapping a marked newer window are always extracted together in chronological write order.
   Returns (values min-off end-off hit-count)."
  (let ((n *gfx-win-wb-count*)
        (hits 0)
        (lo #xFFFFFFFF)
        (hi 0))
    (declare (type u32 n hits lo hi))
    (when (= n 0) (return-from gfx-win-wb-close-marks (values 0 0 0)))
    (dotimes (step n)
      (let ((j (- (1- n) step)))
        (declare (type u32 j))
        (when (/= (aref *gfx-win-sel-mark* j) 0)
          (let* ((ja (aref *gfx-win-wb-addr* j))
                 (js (the u64 (aref *gfx-win-wb-size* j)))
                 (je (if (> js (- #xFFFFFFFFFFFFFFFF ja)) #xFFFFFFFFFFFFFFFF (+ ja js)))
                 (off (aref *gfx-win-wb-off* j))
                 (oend (wrap 32 (+ off (aref *gfx-win-wb-size* j)))))
            (declare (type u64 ja js je) (type u32 off oend))
            (setq hits (1+ hits))
            (when (< off lo) (setq lo off))
            (when (> oend hi) (setq hi oend))
            (dotimes (i j)
              (when (= (aref *gfx-win-sel-mark* i) 0)
                (let* ((ia (aref *gfx-win-wb-addr* i))
                       (is (the u64 (aref *gfx-win-wb-size* i)))
                       (ie (if (> is (- #xFFFFFFFFFFFFFFFF ia)) #xFFFFFFFFFFFFFFFF (+ ia is))))
                  (declare (type u64 ia is ie))
                  (when (and (< ia je) (< ja ie))
                    (setf (aref *gfx-win-sel-mark* i) 1)))))))))
    (if (= hits 0)
        (values 0 0 0)
        (values lo hi hits))))

(defun gfx-win-wb-extract-marked ()
  "Extract all windows marked in *GFX-WIN-SEL-MARK* into *GFX-WIN-SEL-* in chronological index order and
   compact remaining GPU-resident windows in-place (rewinding *GFX-WIN-WB-NEXT-WORD* when 0 remain) -> extracted count."
  (let ((n *gfx-win-wb-count*)
        (keep 0)
        (sel 0))
    (declare (type u32 n keep sel))
    (dotimes (i n)
      (let ((wa (aref *gfx-win-wb-addr* i))
            (ws32 (aref *gfx-win-wb-size* i))
            (wo (aref *gfx-win-wb-off* i)))
        (declare (type u64 wa) (type u32 ws32 wo))
        (if (/= (aref *gfx-win-sel-mark* i) 0)
            (progn
              (setf (aref *gfx-win-sel-addr* sel) wa
                    (aref *gfx-win-sel-size* sel) ws32
                    (aref *gfx-win-sel-off* sel) wo)
              (setq sel (1+ sel)))
            (progn
              (when (/= keep i)
                (setf (aref *gfx-win-wb-addr* keep) wa
                      (aref *gfx-win-wb-size* keep) ws32
                      (aref *gfx-win-wb-off* keep) wo
                      (aref *gfx-win-wb-entry-gen* keep) (aref *gfx-win-wb-entry-gen* i)
                      (aref *gfx-win-wb-flushed-gen* keep) (aref *gfx-win-wb-flushed-gen* i)))
              (setq keep (1+ keep))))))
    (setq *gfx-win-wb-count* keep)
    (when (= keep 0) (setq *gfx-win-wb-next-word* 448))
    (when (> sel 0) (gfx-win-wb-gen-bump))
    sel))

(defun gfx-win-wb-mark-range (addr bytes)
  "Mark in *GFX-WIN-SEL-MARK* the downward-in-age transitive overlap closure of [ADDR, ADDR + BYTES)
   so older windows overlapping a selected newer window are always extracted together in write order -> hit count."
  (declare (type u64 addr bytes))
  (let ((n *gfx-win-wb-count*))
    (declare (type u32 n))
    (when (or (= n 0) (= bytes 0)) (return-from gfx-win-wb-mark-range 0))
    (gfx-win-wb-mark-clear)
    (let ((end (if (> bytes (- #xFFFFFFFFFFFFFFFF addr)) #xFFFFFFFFFFFFFFFF (+ addr bytes))))
      (declare (type u64 end))
      (dotimes (i n)
        (let* ((wa (aref *gfx-win-wb-addr* i))
               (ws (the u64 (aref *gfx-win-wb-size* i)))
               (we (if (> ws (- #xFFFFFFFFFFFFFFFF wa)) #xFFFFFFFFFFFFFFFF (+ wa ws))))
          (declare (type u64 wa ws we))
          (when (and (< addr we) (< wa end))
            (setf (aref *gfx-win-sel-mark* i) 1)))))
    (multiple-value-bind (lo hi hits) (gfx-win-wb-close-marks)
      (declare (ignore lo hi))
      hits)))

(defun gfx-win-wb-mark-dirty-range (addr bytes)
  "Mark in *GFX-WIN-SEL-MARK* the downward-in-age transitive overlap closure of dirty/un-flushed
   windows overlapping [ADDR, ADDR + BYTES) -> hit count (0 when all overlapping windows are clean)."
  (declare (type u64 addr bytes))
  (let ((n *gfx-win-wb-count*))
    (declare (type u32 n))
    (when (or (= n 0) (= bytes 0)) (return-from gfx-win-wb-mark-dirty-range 0))
    (gfx-win-wb-mark-clear)
    (let ((end (present-u64-end addr bytes))
          (marked 0))
      (declare (type u64 end) (type u32 marked))
      (dotimes (i n)
        (let* ((wa (aref *gfx-win-wb-addr* i))
               (ws (the u64 (aref *gfx-win-wb-size* i)))
               (we (present-u64-end wa ws))
               (fg (aref *gfx-win-wb-flushed-gen* i))
               (eg (aref *gfx-win-wb-entry-gen* i)))
          (declare (type u64 wa ws we fg eg))
          (when (and (< addr we) (< wa end)
                     (or (= fg 0) (< fg eg)))
            (setf (aref *gfx-win-sel-mark* i) 1)
            (setq marked (1+ marked)))))
      (when (= marked 0) (return-from gfx-win-wb-mark-dirty-range 0)))
    (multiple-value-bind (lo hi hits) (gfx-win-wb-close-marks)
      (declare (ignore lo hi))
      hits)))

(defun gfx-win-wb-span-range (addr bytes)
  "Return (values min-off end-off hit-count) covering recorded writeback windows in the transitive overlap closure of [ADDR, ADDR + BYTES)."
  (declare (type u64 addr bytes))
  (when (= (gfx-win-wb-mark-range addr bytes) 0)
    (return-from gfx-win-wb-span-range (values 0 0 0)))
  (gfx-win-wb-close-marks))

(defun gfx-win-wb-extract-range (addr bytes)
  "Extract writeback windows in the downward-in-age transitive overlap closure of [ADDR, ADDR + BYTES)
   into *GFX-WIN-SEL-* in chronological index order and compact remaining GPU-resident windows in-place
   (rewinding *GFX-WIN-WB-NEXT-WORD* when 0 remain) -> extracted count."
  (declare (type u64 addr bytes))
  (when (= (gfx-win-wb-mark-range addr bytes) 0)
    (return-from gfx-win-wb-extract-range 0))
  (gfx-win-wb-extract-marked))

(defun gfx-win-wb-overlaps-p (addr bytes)
  "Return 1 when any pending writeback window overlaps [ADDR, ADDR + BYTES), else 0."
  (declare (type u64 addr bytes))
  (let ((n *gfx-win-wb-count*))
    (declare (type u32 n))
    (when (or (= n 0) (= bytes 0)) (return-from gfx-win-wb-overlaps-p 0))
    (let ((end (present-u64-end addr bytes)))
      (declare (type u64 end))
      (dotimes (i n 0)
        (let* ((wa (aref *gfx-win-wb-addr* i))
               (ws (the u64 (aref *gfx-win-wb-size* i)))
               (we (present-u64-end wa ws)))
          (declare (type u64 wa ws we))
          (when (and (< addr we) (< wa end))
            (return-from gfx-win-wb-overlaps-p 1)))))))

(defun gfx-win-wb-dirty-overlaps-p (addr bytes)
  "Return 1 when any un-flushed/dirty pending writeback window overlaps [ADDR, ADDR + BYTES), else 0."
  (declare (type u64 addr bytes))
  (let ((n *gfx-win-wb-count*))
    (declare (type u32 n))
    (when (or (= n 0) (= bytes 0)) (return-from gfx-win-wb-dirty-overlaps-p 0))
    (let ((end (present-u64-end addr bytes)))
      (declare (type u64 end))
      (dotimes (i n 0)
        (let* ((wa (aref *gfx-win-wb-addr* i))
               (ws (the u64 (aref *gfx-win-wb-size* i)))
               (we (present-u64-end wa ws))
               (fg (aref *gfx-win-wb-flushed-gen* i))
               (eg (aref *gfx-win-wb-entry-gen* i)))
          (declare (type u64 wa ws we fg eg))
          (when (and (< addr we) (< wa end)
                     (or (= fg 0) (< fg eg)))
            (return-from gfx-win-wb-dirty-overlaps-p 1)))))))

(defun gfx-win-wb-stats-reset ()
  "Reset deterministic compute storage-window coherence counters."
  (setq *gfx-win-dispatches* 0
        *gfx-win-wb-dispatches* 0
        *gfx-win-wb-windows* 0
        *gfx-win-wb-bytes* 0
        *gfx-win-direct-binds* 0
        *gfx-win-direct-bytes* 0)
  nil)

(defun gfx-win-wb-note-direct-bind (bytes)
  "Record a zero-copy GPU-resident compute-to-3D direct buffer bind of BYTES."
  (declare (type u32 bytes))
  (setq *gfx-win-direct-binds* (+ *gfx-win-direct-binds* 1)
        *gfx-win-direct-bytes* (+ *gfx-win-direct-bytes* (the u64 bytes)))
  nil)

(defun gfx-win-wb-direct-stats ()
  "Return (values direct-binds direct-bytes)."
  (values *gfx-win-direct-binds* *gfx-win-direct-bytes*))

;;; ---- shared multi-mip RT assembly scratch table (used by DX12, Vulkan, Metal) ------------------

(declaim (type (simple-array u64 (16)) *gfx-rt-mip-offs*)
         (type u32 *gfx-rt-mip-count*))
(defvar *gfx-rt-mip-offs* (make-array 16 :element-type 'u64 :initial-element 0))
(defparameter *gfx-rt-mip-count* 0)

(defun gfx-rt-mip-offs-reset ()
  (setq *gfx-rt-mip-count* 0)
  nil)

(defun gfx-rt-mip-offs-set (level off)
  (declare (type u32 level) (type u64 off))
  (when (< level 16)
    (setf (aref *gfx-rt-mip-offs* level) off)
    (when (>= level *gfx-rt-mip-count*)
      (setq *gfx-rt-mip-count* (1+ level))))
  nil)

(defun gfx-rt-mip-offs-get (level)
  (declare (type u32 level))
  (if (< level 16) (aref *gfx-rt-mip-offs* level) 0))

(defun gfx-rt-mip-offs-count () *gfx-rt-mip-count*)

(defun gfx-win-wb-note-dispatch (written-p)
  "Update deterministic compute storage-window coherence counters for one GPU dispatch."
  (declare (type u8 written-p))
  (setq *gfx-win-dispatches* (+ *gfx-win-dispatches* 1))
  (when (/= written-p 0)
    (gfx-win-wb-write-gen-bump)
    (let ((n *gfx-win-wb-count*) (tot 0))
      (declare (type u32 n) (type u64 tot))
      (dotimes (i n) (setq tot (+ tot (the u64 (aref *gfx-win-wb-size* i)))))
      (setq *gfx-win-wb-dispatches* (+ *gfx-win-wb-dispatches* 1)
            *gfx-win-wb-windows* (+ *gfx-win-wb-windows* (the u64 n))
            *gfx-win-wb-bytes* (+ *gfx-win-wb-bytes* tot))))
  nil)

(defun gfx-win-wb-stats ()
  "Return (values dispatches wb-dispatches wb-windows wb-bytes)."
  (values *gfx-win-dispatches* *gfx-win-wb-dispatches* *gfx-win-wb-windows* *gfx-win-wb-bytes*))

(defmacro gfx-paged-wb-wmem (gva base-off bytes translate-fn unmapped-fn pa-bits wb-to-wmem-fn)
  "Copy BYTES from backend writeback/staging buffer at BASE-OFF back into guest WMEM starting at GVA
   via coalesced bulk WB-TO-WMEM-FN runs across contiguous physical pages."
  (let ((gv (gensym "GVA")) (bo (gensym "BOFF")) (nb (gensym "BYTES"))
        (pos (gensym "POS")) (cur (gensym "CUR")) (chunk (gensym "CHUNK"))
        (tr (gensym "TR")) (pa (gensym "PA"))
        (run-off (gensym "ROFF")) (run-pa (gensym "RPA")) (run-n (gensym "RN")))
    `(let ((,gv ,gva) (,bo ,base-off) (,nb ,bytes) (,pos 0)
           (,run-off 0) (,run-pa 0) (,run-n 0))
       (declare (type u64 ,gv ,run-pa) (type u32 ,bo ,nb ,pos ,run-off ,run-n))
       (loop while (< ,pos ,nb) do
         (let* ((,cur (wrap 64 (+ ,gv ,pos)))
                (,chunk (min (- ,nb ,pos) (- 4096 (logand ,cur #xFFF))))
                (,tr (,translate-fn ,cur)))
           (declare (type u64 ,cur ,tr) (type u32 ,chunk))
           (if (= ,tr 0)
               (progn
                 (when (> ,run-n 0)
                   (,wb-to-wmem-fn ,run-off ,run-pa ,run-n)
                   (setq ,run-n 0))
                 (,unmapped-fn ,cur))
               (let ((,pa (ldb (byte ,pa-bits 0) ,tr)))
                 (declare (type u64 ,pa))
                 (if (and (> ,run-n 0) (= ,pa (wrap 64 (+ ,run-pa ,run-n))))
                     (setq ,run-n (+ ,run-n ,chunk))
                     (progn
                       (when (> ,run-n 0)
                         (,wb-to-wmem-fn ,run-off ,run-pa ,run-n))
                       (setq ,run-off (wrap 32 (+ ,bo ,pos))
                             ,run-pa ,pa
                             ,run-n ,chunk)))))
           (setq ,pos (+ ,pos ,chunk))))
       (when (> ,run-n 0)
         (,wb-to-wmem-fn ,run-off ,run-pa ,run-n))
       nil)))
