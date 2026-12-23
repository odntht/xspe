;;;; i9ring.lisp - GPU-free test (i9_raster_ring): i9raster.lisp over gputrack.lisp verifying
;;;; N=2 and N=3 in-flight ring slot rotation, disjoint batch BOs & output slices, pipelined
;;;; deferred FNV-1a RGB hashing (strict FIFO, duplicate refusal, sync hash-rgb flush,
;;;; poll-complete, settle), 4 KiB dirty-chunk upload hash-skip / coalescing / post-GPU-write
;;;; invalidation, and per-submit dispatch cap (*I9R-MAX-SUBMIT-DISPATCHES*) on euexec.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(defun present-pair-summary () nil)

(defparameter *ring-fail* 0)
(defparameter *ring-submits* 0)

(defun ring-check (label got want)
  (if (= got want)
      (format t "ok ~A (~D)~%" label got)
      (progn
        (incf *ring-fail*)
        (format t "FAIL ~A got=~D want=~D~%" label got want))))

(defun i9r-on-submit (batch-dwords)
  (declare (type u32 batch-dwords) (ignore batch-dwords))
  (incf *ring-submits*)
  nil)

;; Shader 1: write unique RGB picture out(x, y) from param(5) = frame seed
(defun build-pic-shader ()
  (sx-begin)
  (let* ((x (sx-gid 0)) (y (sx-gid 1))
         (inv (sx (and (< x (param :w)) (< y (param :h)))))
         (m (sx-when-begin inv)))
    (let* ((v (sx (+ (param 5) (+ (* y 257) (* x 17)))))
           (r (sx (logand v 255)))
           (g (sx (logand (lsr v 8) 255)))
           (b (sx (logand (lsr v 16) 255))))
      (sx-out-write x y r g b))
    (sx-when-end m))
  (sx-end))

;; Shader 2: XOR local memory at (x, y) with param(5)
(defun build-vram-xor-shader ()
  (sx-begin)
  (let* ((x (sx-gid 0)) (y (sx-gid 1))
         (inv (sx (and (< x (param :w)) (< y (param :h)))))
         (m (sx-when-begin inv)))
    (sx-mem-write x y (sx (logxor (mem x y) (param 5))))
    (sx-when-end m))
  (sx-end))

;; Shader 3: ADD param(5) to local memory at (x, y)
(defun build-vram-add-shader ()
  (sx-begin)
  (let* ((x (sx-gid 0)) (y (sx-gid 1))
         (inv (sx (and (< x (param :w)) (< y (param :h)))))
         (m (sx-when-begin inv)))
    (sx-mem-write x y (sx (+ (mem x y) (param 5))))
    (sx-when-end m))
  (sx-end))

(defun cpu-pic-hash (seed w h)
  (let ((hash #xCBF29CE484222325))
    (dotimes (y h)
      (dotimes (x w)
        (let* ((v (wrap 32 (+ seed (* y 257) (* x 17))))
               (rgb (logior (ash (ldb (byte 8 0) v) 16)
                            (ash (ldb (byte 8 8) v) 8)
                            (ldb (byte 8 16) v))))
          (setq hash (wrap 64 (* (logxor hash rgb) #x100000001B3))))))
    hash))

(defun render-pic-frame (pipe seed w h)
  (let ((img (present-raster-output w h))
        (blk (present-raster-block)))
    (present-raster-put32 (+ blk (* 5 4)) seed)
    (present-raster-dispatch pipe blk w h)
    img))

;;; ---- Setup compact BO sizes for reference kernel + euexec ----------------------------------------

;; a batch is still running at every look at its sync file, until a test says otherwise (Test 7)
(setq isa.i915::*drm-ref-late* (lambda (file) (declare (ignore file)) t))
(setq isa.i915::*drm-trace* nil
      *i9r-batch-bytes* 65536
      *i9r-code-bytes*  16384
      *i9r-curbe-bytes* 24576
      *i9r-up-bytes*    65536
      *i9r-out-bytes*   24576
      *i9r-max-submit-dispatches* 256)

;;; ---- Test 1: N=2 ring + gshashlater-style deferred FIFO RGB hashing ------------------------------

(format t "--- Test 1: N=2 ring & deferred FIFO RGB hashing ---~%")
(setq *i9r-ring-slots* 2)
(present-open 32 16 2)
(ring-check "n2 open" (present-raster-memory 64 64 32) 0)
(ring-check "n2 slot-count" (gputrack:gt-slot-count gputrack:*gputrack*) 2)
(ring-check "n2 disjoint batch BOs" (if (/= (aref *i9r-bo-batches* 0) (aref *i9r-bo-batches* 1)) 1 0) 1)
(ring-check "n2 disjoint pic-off" (if (/= (gputrack:gputrack-slot-pic-off gputrack:*gputrack* 0)
                                          (gputrack:gputrack-slot-pic-off gputrack:*gputrack* 1)) 1 0) 1)

(build-pic-shader)
(let* ((pipe (present-raster-module-pipeline))
       (w 16) (h 8)
       (want (make-array 8 :element-type 'u64 :initial-element 0))
       (asked (make-array 8 :element-type 'u32 :initial-element 0))
       (asked-n 0) (taken 0) (hash-bad 0))
  (dotimes (k 8)
    (let* ((seed (wrap 32 (+ #x010203 (* k #x13579B))))
           (img (render-pic-frame pipe seed w h)))
      (setf (aref want k) (cpu-pic-hash seed w h))
      (cond
        ((= k 5)
         ;; Synchronous hash-rgb: retires Frames 3 & 4 in FIFO before returning Frame 5's hash
         (let ((h5 (present-raster-hash-rgb img w h)))
           (unless (= h5 (aref want 5)) (incf hash-bad))
           (ring-check "n2 f5 sync ready-before-take" (present-raster-hashes) 2)
           (loop while (> (present-raster-hashes) 0) do
             (let ((got (present-raster-hash-take))
                   (fk (aref asked taken)))
               (unless (= got (aref want fk)) (incf hash-bad))
               (incf taken)))))
        (t
         (let ((r (present-raster-hash-later img w h)))
           (unless (= r 0) (incf *ring-fail*))
           (setf (aref asked asked-n) k)
           (incf asked-n)
           (when (= k 6)
             ;; Duplicate hash-later in same frame must be refused (-1)
             (ring-check "n2 f6 dup hash-later refused" (if (= (present-raster-hash-later img w h) -1) 1 0) 1)))))
      (present-frame-end *present* img)
      (when (= k 0) (ring-check "n2 f0 zero waits" (gputrack:gt-waits gputrack:*gputrack*) 0))
      (when (= k 0) (ring-check "n2 f0 ready==0" (present-raster-hashes) 0))
      (when (= k 1) (ring-check "n2 f1 zero waits" (gputrack:gt-waits gputrack:*gputrack*) 0))
      (when (= k 1) (ring-check "n2 f1 ready==0" (present-raster-hashes) 0))
      (when (= k 2) (ring-check "n2 f2 waited oldest (1)" (gputrack:gt-waits gputrack:*gputrack*) 1))
      (when (= k 2) (ring-check "n2 f2 ready==1" (present-raster-hashes) 1))
      (loop while (> (present-raster-hashes) 0) do
        (let ((got (present-raster-hash-take))
              (fk (aref asked taken)))
          (unless (= got (aref want fk)) (incf hash-bad))
          (incf taken)))))
  (ring-check "n2 pre-settle in-flight" (gputrack:gt-slot-in-flight gputrack:*gputrack*) 2)
  (present-raster-hashes-settle)
  (ring-check "n2 post-settle ready==2" (present-raster-hashes) 2)
  (loop while (> (present-raster-hashes) 0) do
    (let ((got (present-raster-hash-take))
          (fk (aref asked taken)))
      (unless (= got (aref want fk)) (incf hash-bad))
      (incf taken)))
  (ring-check "n2 all 7 deferred taken" taken 7)
  (ring-check "n2 all 8 hashes exact" hash-bad 0)
  (ring-check "n2 outputs shown" *i9r-outputs* 8))
(present-close)

;;; ---- Test 2: N=3 ring rotation + non-blocking i9r-poll-complete ----------------------------------

(format t "--- Test 2: N=3 ring & i9r-poll-complete ---~%")
(setq *i9r-ring-slots* 3)
(present-open 32 16 2)
(ring-check "n3 open" (present-raster-memory 64 64 32) 0)
(ring-check "n3 slot-count" (gputrack:gt-slot-count gputrack:*gputrack*) 3)
(ring-check "n3 3 distinct batch BOs"
            (if (and (/= (aref *i9r-bo-batches* 0) (aref *i9r-bo-batches* 1))
                     (/= (aref *i9r-bo-batches* 1) (aref *i9r-bo-batches* 2))
                     (/= (aref *i9r-bo-batches* 0) (aref *i9r-bo-batches* 2)))
                1 0)
            1)

(build-pic-shader)
(let* ((pipe (present-raster-module-pipeline))
       (w 16) (h 8)
       (want (make-array 6 :element-type 'u64 :initial-element 0))
       (taken 0) (hash-bad 0))
  ;; Frames 0, 1, 2 -> 3 in flight with ZERO GEM_WAIT calls
  (dotimes (k 3)
    (let* ((seed (wrap 32 (+ #x200000 (* k #x24681))))
           (img (render-pic-frame pipe seed w h)))
      (setf (aref want k) (cpu-pic-hash seed w h))
      (present-raster-hash-later img w h)
      (present-frame-end *present* img)))
  (ring-check "n3 f0..2 zero waits" (gputrack:gt-waits gputrack:*gputrack*) 0)
  (ring-check "n3 f0..2 in-flight==3" (gputrack:gt-slot-in-flight gputrack:*gputrack*) 3)
  (ring-check "n3 f0..2 ready==0" (present-raster-hashes) 0)

  ;; Non-blocking poll retires fences 1 & 2 with ZERO waits
  (i9r-poll-complete 2)
  (ring-check "n3 poll-complete 2 zero waits" (gputrack:gt-waits gputrack:*gputrack*) 0)
  (ring-check "n3 poll-complete 2 in-flight==1" (gputrack:gt-slot-in-flight gputrack:*gputrack*) 1)
  (ring-check "n3 poll-complete 2 ready==2" (present-raster-hashes) 2)
  (loop while (> (present-raster-hashes) 0) do
    (unless (= (present-raster-hash-take) (aref want taken)) (incf hash-bad))
    (incf taken))

  ;; Frames 3, 4 fit in freed slots 0, 1 with ZERO extra waits
  (dotimes (j 2)
    (let* ((k (+ 3 j))
           (seed (wrap 32 (+ #x200000 (* k #x24681))))
           (img (render-pic-frame pipe seed w h)))
      (setf (aref want k) (cpu-pic-hash seed w h))
      (present-raster-hash-later img w h)
      (present-frame-end *present* img)))
  (ring-check "n3 f3..4 still zero waits" (gputrack:gt-waits gputrack:*gputrack*) 0)
  (ring-check "n3 f3..4 in-flight==3" (gputrack:gt-slot-in-flight gputrack:*gputrack*) 3)

  ;; Frame 5 wraps ring -> waits ONLY for oldest fence 3 (1 wait total)
  (let* ((seed (wrap 32 (+ #x200000 (* 5 #x24681))))
         (img (render-pic-frame pipe seed w h)))
    (setf (aref want 5) (cpu-pic-hash seed w h))
    (present-raster-hash-later img w h)
    (present-frame-end *present* img))
  (ring-check "n3 f5 waits==1" (gputrack:gt-waits gputrack:*gputrack*) 1)
  (ring-check "n3 f5 ready==1" (present-raster-hashes) 1)

  ;; Settle remaining -> strict FIFO order across all 6 frames
  (present-raster-hashes-settle)
  (loop while (> (present-raster-hashes) 0) do
    (unless (= (present-raster-hash-take) (aref want taken)) (incf hash-bad))
    (incf taken))
  (ring-check "n3 all 6 deferred taken" taken 6)
  (ring-check "n3 all 6 hashes exact" hash-bad 0)
  (ring-check "n3 outputs shown" *i9r-outputs* 6))
(present-close)

;;; ---- Test 3: 4 KiB dirty-chunk hash-skip, contiguous coalescing & GPU-write invalidation ---------

(format t "--- Test 3: 4 KiB dirty-chunk upload hash-skip & coalescing ---~%")
;; 1024 x 16 x 32-bit local memory = 64 KiB = 16 x 4 KiB chunks (1 row == 1 chunk)
(setq *i9r-ring-slots* 2
      *i9r-up-bytes* 65536
      *i9r-out-bytes* 16384)
(present-open 32 16 2)
(ring-check "4k open 1024x16x32" (present-raster-memory 1024 16 32) 0)

(build-vram-xor-shader)
(let ((xor-pipe (present-raster-module-pipeline)))
  (flet ((upload-4rows (p0 p1 p2 p3)
           (let ((at (present-raster-upload-begin 1024 4))
                 (pats (vector p0 p1 p2 p3)))
             (dotimes (r 4)
               (let ((base (+ at (* r 4096)))
                     (pat (aref pats r)))
                 (dotimes (x 1024)
                   (present-raster-put32 (+ base (* x 4)) (wrap 32 (+ pat x))))))
             (present-raster-upload 0 0 1024 4 at)))
         (verify-4rows (p0 p1 p2 p3)
           (present-raster-read 0 0 1024 4)
           (let ((pats (vector p0 p1 p2 p3)) (bad 0))
             (dotimes (r 4)
               (let ((pat (aref pats r)))
                 (dotimes (x 1024)
                   (unless (= (present-raster-get (* (+ (* r 1024) x) 4) 4) (wrap 32 (+ pat x)))
                     (incf bad)))))
             bad)))
    ;; 1. Cold upload of 4 rows -> 1 coalesced upload, 0 hash-skips
    (upload-4rows #x1000 #x2000 #x3000 #x4000)
    (ring-check "4k cold uploads==1" *i9r-uploads* 1)
    (ring-check "4k cold hash-skips==0" (gputrack:gt-hash-skips gputrack:*gputrack*) 0)
    (ring-check "4k cold readback apart" (verify-4rows #x1000 #x2000 #x3000 #x4000) 0)

    ;; 2. Row-hash dropped by bufplan (:row-hash :drop, forced by :host-wc): 1 coalesced upload, 0 hash-skips
    (upload-4rows #x1000 #x2222 #x3000 #x4444)
    (ring-check "4k update uploads==2" *i9r-uploads* 2)
    (ring-check "4k update hash-skips==0" (gputrack:gt-hash-skips gputrack:*gputrack*) 0)
    (ring-check "4k update readback apart" (verify-4rows #x1000 #x2222 #x3000 #x4444) 0)

    ;; 3. Contiguous rows 1 & 2 changed -> still 1 coalesced upload, 0 hash-skips
    (upload-4rows #x1000 #x5555 #x6666 #x4444)
    (ring-check "4k coal uploads==3" *i9r-uploads* 3)
    (ring-check "4k coal hash-skips==0" (gputrack:gt-hash-skips gputrack:*gputrack*) 0)
    (ring-check "4k coal readback apart" (verify-4rows #x1000 #x5555 #x6666 #x4444) 0)

    ;; 4. All 4 rows re-uploaded unchanged -> 1 coalesced upload, 0 hash-skips
    (upload-4rows #x1000 #x5555 #x6666 #x4444)
    (ring-check "4k reup uploads==4" *i9r-uploads* 4)
    (ring-check "4k reup hash-skips==0" (gputrack:gt-hash-skips gputrack:*gputrack*) 0)

    ;; 5. GPU compute dispatch mutates row 0, then CPU re-uploads OLD row 0 data -> restored cleanly
    (let ((blk (present-raster-block)))
      (present-raster-put32 (+ blk (* 5 4)) #x5A5A5A5A)
      (present-raster-dispatch xor-pipe blk 4 1))
    (upload-4rows #x1000 #x5555 #x6666 #x4444)
    (ring-check "4k post-gpu-write re-uploaded (uploads==5)" *i9r-uploads* 5)
    (ring-check "4k post-gpu-write readback restored" (verify-4rows #x1000 #x5555 #x6666 #x4444) 0)))
(present-close)

;;; ---- Test 4: Per-submit dispatch cap (*I9R-MAX-SUBMIT-DISPATCHES*) -------------------------------

(format t "--- Test 4: per-submit dispatch cap ---~%")
(setq *i9r-ring-slots* 2
      *i9r-max-submit-dispatches* 3)
(present-open 32 16 2)
(ring-check "cap open" (present-raster-memory 64 16 32) 0)

(build-vram-add-shader)
(let ((add-pipe (present-raster-module-pipeline)))
  ;; 7 dispatches with cap=3: 2 early submits (3+3) + 1 flush submit (1) = 3 total submits
  (dotimes (k 7)
    (let ((blk (present-raster-block)))
      (present-raster-put32 (+ blk (* 5 4)) (+ k 1))
      (present-raster-dispatch add-pipe blk 16 1)))
  (ring-check "cap early submits==2" *i9r-early* 2)
  (ring-check "cap pending==1" *i9r-pending* 1)
  (present-raster-read 0 0 16 1)
  (ring-check "cap total submits==3" *i9r-submits* 3)
  (let ((bad 0))
    ;; Sum of 1..7 = 28 in every word of row 0 (0..15)
    (dotimes (x 16)
      (unless (= (present-raster-get (* x 4) 4) 28) (incf bad)))
    (ring-check "cap all 7 dispatches exact" bad 0)))
(present-close)

;;; ---- Test 5: PR 3 backend wiring (i915 :host-wc forces :shadow param-words & :drop row-hash) ----

(format t "--- Test 5: PR 3 backend (param-words shadow & row-hash drop on :host-wc) ---~%")
(ring-check "pr3 i915 param-words plan is shadow"
            (bufplan-read-case (:i915 data :param-words) (:in-place 0) (:shadow 1)) 1)
(ring-check "pr3 i915 row-hash plan is drop"
            (bufplan-read-case (:i915 data :row-hash) (:in-place 0) (:drop 1)) 1)
(setq *i9r-ring-slots* 2
      *i9r-max-submit-dispatches* 256)
(present-open 32 16 2)
(ring-check "pr3 open" (present-raster-memory 64 16 32) 0)
(build-vram-add-shader)
(let* ((add-pipe (present-raster-module-pipeline))
       (blk (present-raster-block))
       (pw (make-array 256 :element-type 'u32 :initial-element 0))
       (dm (aref (drm-map *i9*) *i9r-bo-data*))
       (bad 0))
  (present-raster-put32 (+ blk 0) #x11111111)
  (present-raster-put32 (+ blk 4) #x22222222)
  (present-raster-put32 (+ blk 8) #x33333333)
  (setf (aref pw 5) 42 (aref pw 6) 99)
  (present-raster-put-words (+ blk 20) pw 5 2)
  ;; Overwrite word 5 in the WC data BO directly: :shadow fills CURBE from *i9r-param-shadow*, not dm
  (host-dev-map-write32 dm (+ *i9r-up-off* blk 20) #xDEADBEEF)
  (present-raster-dispatch add-pipe blk 16 1)
  (ring-check "pr3 shadow w==16" (aref *i9r-param-shadow* 3) 16)
  (ring-check "pr3 shadow h==1" (aref *i9r-param-shadow* 4) 1)
  (ring-check "pr3 shadow p5==42" (aref *i9r-param-shadow* 5) 42)
  (ring-check "pr3 shadow p6==99" (aref *i9r-param-shadow* 6) 99)
  (present-raster-read 0 0 16 1)
  (dotimes (x 16)
    (unless (= (present-raster-get (* x 4) 4) 42) (incf bad)))
  (ring-check "pr3 curbe came from shadow (apart==0)" bad 0))
(present-close)

;;; ---- Test 6: PR 9 (non-coherent :host-wb vs LLC-coherent :host-cached) & PR 10 (barriers) -------

(format t "--- Test 6: PR 9 cache ops & PR 10 hazard barriers + pass-scoped invalidation ---~%")
(ring-check "pr10 barrier draws->picture is :visible"
            (if (eq (bufplan-barrier (:i915 draws picture)) :visible) 1 0) 1)
(ring-check "pr10 barrier picture->draws is :wait"
            (if (eq (bufplan-barrier (:i915 picture draws)) :wait) 1 0) 1)
(ring-check "pr10 barrier picture->hash is :host"
            (if (eq (bufplan-barrier (:i915 picture hash)) :host) 1 0) 1)
(ring-check "pr10 invalidates picture mem is :none"
            (if (eq (bufplan-invalidates (:i915 picture mem)) :none) 1 0) 1)
(ring-check "pr10 invalidates draws mem is :region"
            (if (eq (bufplan-invalidates (:i915 draws mem)) :region) 1 0) 1)

(setq *i9r-ring-slots* 2
      *i9r-max-submit-dispatches* 256)
(present-open 32 16 2)
(ring-check "pr9/10 open" (present-raster-memory 64 16 32) 0)
(build-vram-add-shader)
(let ((add-pipe (present-raster-module-pipeline)))
  (build-pic-shader)
  (let ((pic-pipe (present-raster-module-pipeline)))
    ;; 1. PR 9 coherent LLC (:llc-coherent 1): out is :host-cached -> zero GEM_SET_DOMAIN cache ops
    (bufplan-set-class :i915 :llc-coherent 1)
    (ring-check "pr9 llc=1 out is :host-cached"
                (bufplan-memory-case (:i915 out) (:host-cached 1) (:host-wb 0)) 1)
    (ring-check "pr9 llc=1 out inv not obliged"
                (if (bufplan-buffer-obliged (:i915 out) :inv-before-cpu-read) 1 0) 0)
    (ring-check "pr9 data (:host-wc) clean not obliged"
                (if (bufplan-buffer-obliged (:i915 data) :clean-before-gpu-read) 1 0) 0)
    (setq isa.i915::*drm-ref-sync-inv* 0 isa.i915::*drm-ref-sync-clean* 0
          *i9r-cache-invs* 0 *i9r-cache-cleans* 0)
    (let ((img (render-pic-frame pic-pipe #x123456 16 8)))
      (ring-check "pr9 llc=1 hash exact" (present-raster-hash-rgb img 16 8) (cpu-pic-hash #x123456 16 8))
      (present-frame-end *present* img))
    (ring-check "pr9 llc=1 zero cache invs" *i9r-cache-invs* 0)
    (ring-check "pr9 llc=1 zero ref sync invs" isa.i915::*drm-ref-sync-inv* 0)

    ;; 2. PR 9 non-coherent (:llc-coherent 0): out is :host-wb -> emits GEM_SET_DOMAIN CPU inv
    (bufplan-set-class :i915 :llc-coherent 0)
    (ring-check "pr9 llc=0 out is :host-wb"
                (bufplan-memory-case (:i915 out) (:host-cached 0) (:host-wb 1)) 1)
    (ring-check "pr9 llc=0 out inv obliged"
                (if (bufplan-buffer-obliged (:i915 out) :inv-before-cpu-read) 1 0) 1)
    (let ((img (render-pic-frame pic-pipe #x654321 16 8)))
      (ring-check "pr9 llc=0 hash exact" (present-raster-hash-rgb img 16 8) (cpu-pic-hash #x654321 16 8))
      (present-frame-end *present* img))
    (ring-check "pr9 llc=0 emitted cache invs (>=1)" (if (>= *i9r-cache-invs* 1) 1 0) 1)
    (ring-check "pr9 llc=0 ref sync invs (>=1)" (if (>= isa.i915::*drm-ref-sync-inv* 1) 1 0) 1)
    (ring-check "pr9 llc=0 zero data cleans (:host-wc)" *i9r-cache-cleans* 0)
    (bufplan-set-class :i915 :llc-coherent 1)

    ;; 3. PR 10 pass-scoped invalidation + hazard-driven PIPE_CONTROL (draws -> picture -> draws)
    (present-raster-flush)
    (setq *i9r-gpu-wrote-vram* 0)
    (let ((b0 (present-raster-block)))
      (present-raster-put32 (+ b0 (* 5 4)) #x777777)
      (present-raster-dispatch pic-pipe b0 16 8))
    (ring-check "pr10 picture pass leaves gpu-wrote-vram==0" *i9r-gpu-wrote-vram* 0)
    (present-raster-flush)
    (let ((vis0 *i9r-barriers-visible*)
          (wait0 *i9r-barriers-wait*)
          (img 0))
      (let ((b1 (present-raster-block)))
        (present-raster-put32 (+ b1 (* 5 4)) 10)
        (present-raster-dispatch add-pipe b1 16 1))
      (ring-check "pr10 draws pass sets gpu-wrote-vram==1" *i9r-gpu-wrote-vram* 1)
      (setq img (render-pic-frame pic-pipe #x888888 16 8))
      (let ((b3 (present-raster-block)))
        (present-raster-put32 (+ b3 (* 5 4)) 20)
        (present-raster-dispatch add-pipe b3 16 1))
      (present-raster-flush)
      ;; draws->picture: 1 :visible (DC flush); picture->draws: 1 :wait (CS stall only, no DC flush!); batch-end: 1 :visible
      (ring-check "pr10 draws->picture->draws wait barriers==1" (- *i9r-barriers-wait* wait0) 1)
      (ring-check "pr10 draws->picture->draws visible barriers==2 (1 mid + 1 end)" (- *i9r-barriers-visible* vis0) 2)
      (ring-check "pr10 mixed pass hash exact"
                  (present-raster-hash-rgb img 16 8)
                  (cpu-pic-hash #x888888 16 8))
      (present-raster-read 0 0 16 1)
      (let ((bad 0))
        (dotimes (x 16)
          (unless (= (present-raster-get (* x 4) 4) 30) (incf bad)))
        (ring-check "pr10 mixed pass add exact (30)" bad 0)))))
(present-close)

;;; ---- Test 7: a look at the sync files retires and shows what is done, with no wait -----------------------------

(format t "--- Test 7: each slot's own sync file, and the look that does not wait ---~%")
(defun look-frames (pipe seeds)
  "a frame for each of SEEDS, its hash asked for later -> how many hashes were ready and right"
  (let ((right 0))
    (dolist (seed seeds right)
      (let ((img (render-pic-frame pipe seed 16 8)))
        (present-raster-hash-later img 16 8)
        (present-frame-end *present* img))
      (loop while (> (present-raster-hashes) 0)
            do (when (= (present-raster-hash-take) (cpu-pic-hash (pop *look-want*) 16 8)) (incf right))))))
(defvar *look-want* nil "the seeds of the frames whose hashes are still to come, the oldest first")
(dolist (no-file '(nil t))
  (setq isa.i915::*drm-ref-no-file* no-file
        isa.i915::*drm-ref-late* (lambda (file) (declare (ignore file)) t)
        *look-want* (list 11 22 33 44 55 66)
        *i9r-ring-slots* 3)
  (format t "a kernel that gives ~:[a sync file with each batch~;none~]~%" no-file)
  (present-open 32 16 2)
  (ring-check "look open" (present-raster-memory 64 64 32) 0)
  (build-pic-shader)
  (let ((pipe (present-raster-module-pipeline)) (tr gputrack:*gputrack*))
    (ring-check "look three frames, all still running: none shown" (+ (look-frames pipe '(11 22 33)) *i9r-outputs*) 0)
    (ring-check "look three files, each its own"
                (length (remove-duplicates (remove-if #'minusp (coerce *i9r-slot-file* 'list)))) (if no-file 0 3))
    ;; the two oldest are done, the newest is not
    (let ((newest (aref *i9r-slot-file* 2)))
      (setq isa.i915::*drm-ref-late* (lambda (file) (= file newest))))
    (ring-check "look fourth frame: hashes that came" (look-frames pipe '(44)) (if no-file 1 2))
    (ring-check "look fourth frame: waits" (gputrack:gt-waits tr) (if no-file 1 0))
    (ring-check "look fourth frame: shown" *i9r-outputs* (if no-file 1 2))
    (setq isa.i915::*drm-ref-late* nil)
    (ring-check "look fifth frame: waits" (progn (look-frames pipe '(55)) (gputrack:gt-waits tr)) (if no-file 2 0))
    ;; the processor's touch waits for what is left, by its own reason
    (setq isa.i915::*drm-ref-late* (lambda (file) (declare (ignore file)) t))
    (look-frames pipe '(66))
    (present-raster-read 0 0 16 1)
    (ring-check "look the processor's touch waited" (aref *i9r-wait-n* 1) 1)
    (ring-check "look no slot free waited" (aref *i9r-wait-n* 0) (if no-file 3 0))
    (ring-check "look nothing in flight, no file open"
                (+ (gputrack:gt-slot-in-flight tr) (count-if-not #'minusp (coerce *i9r-slot-file* 'list))) 0)
    (ring-check "look all six shown" *i9r-outputs* 6))
  (present-close))
(setq isa.i915::*drm-ref-no-file* nil)

;;; ---- Test 8: one cached map for what the processor writes and reads, where the last-level cache is shared --------

(format t "--- Test 8: upload, draw, read, upload over it, read: by one map or by two ---~%")
(defun map-upload (x y w h seed)
  "W x H 16-bit pixels from SEED on at (X, Y), by the element as a machine's upload does it"
  (let ((at (present-raster-upload-begin w h)))
    (dotimes (i (* w h)) (present-raster-put16 (+ at (* 2 i)) (logand (+ seed i) #xFFFF)))
    (present-raster-upload x y w h at)))
(defun map-apart (x y w h seed)
  "how many pixels at (X, Y, W, H) are not SEED's"
  (present-raster-read x y w h)
  (count-if-not (lambda (i) (= (present-raster-get (* 2 i) 2) (logand (+ seed i) #xFFFF)))
                (loop for i below (* w h) collect i)))
(dolist (llc '(1 0))
  (setq *i9r-ring-slots* 2 isa.i915::*drm-ref-llc* llc)
  (present-open 32 16 2)
  (setq isa.i915::*drm-ref-alloc-wb* 0 isa.i915::*drm-ref-alloc-wc* 0)   ; the raster's own from here
  (ring-check "map open" (present-raster-memory 64 16 16) 0)
  (build-vram-add-shader)
  (let ((pipe (present-raster-module-pipeline)))
    (map-upload 5 3 17 6 #x1230)
    (ring-check "map upload read back, apart" (map-apart 5 3 17 6 #x1230) 0)
    (let ((blk (present-raster-block)))
      (present-raster-put32 (+ blk 20) #x4000)
      (present-raster-dispatch pipe blk 64 16))
    (ring-check "map drawn over it, apart" (map-apart 5 3 17 6 #x5230) 0)
    (map-upload 5 3 17 6 #x0777)
    (ring-check "map uploaded over that, apart" (map-apart 5 3 17 6 #x0777) 0)
    (ring-check "map read through the map that is written"
                (if (= (i9r-read-map) (aref (drm-map *i9*) *i9r-bo-data*)) 1 0) llc)
    (ring-check "map cached maps" isa.i915::*drm-ref-alloc-wb* 1)
    ;; the two batches and the state, and the picture memory where the cache is not shared
    (ring-check "map write-combined maps" isa.i915::*drm-ref-alloc-wc* (- 4 llc)))
  (present-close))
(setq isa.i915::*drm-ref-llc* nil)

(ring-check "total failures" *ring-fail* 0)
(when (/= *ring-fail* 0) (error "i9_raster_ring: ~D checks failed" *ring-fail*))
