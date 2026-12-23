;;;; amring.lisp - GPU-free test (am_raster_ring): amraster.lisp over gputrack.lisp verifying
;;;; N=2 and N=3 in-flight ring slot rotation, disjoint BO slices, pipelined deferred FNV-1a RGB
;;;; hashing (strict FIFO, duplicate refusal, sync hash-rgb flush, poll-complete, settle), and
;;;; 4 KiB dirty-chunk hash-skip, contiguous coalescing, and GPU-write invalidation on rdnaexec.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(defun present-pair-summary () nil)

(defparameter *ring-ib-runs* 0)
(defparameter *ring-last-dispatches* 0)
(defparameter *ring-last-acquires* 0)
(defparameter *ring-fail* 0)
;; Simulated device-local VRAM backing for NO_CPU_ACCESS BOs (bo-map == 0): ((handle . va) . u32-array)
(defparameter *ring-vram* nil)

(defun ring-vram-buf (handle va sz)
  (let* ((key (cons handle va))
         (e (assoc key *ring-vram* :test #'equal)))
    (if e
        (cdr e)
        (let ((a (make-array (ash sz -2) :element-type 'u32 :initial-element 0)))
          (push (cons key a) *ring-vram*)
          a))))

(defun ring-check (label got want)
  (if (= got want)
      (format t "ok ~A (~D)~%" label got)
      (progn
        (incf *ring-fail*)
        (format t "FAIL ~A got=~D want=~D~%" label got want))))

;; Execute every submitted PM4 IB on rdnaexec.lisp (starting at byte-ring offset (rdna-ib-base *amr-ib*)!)
(defun amr-on-submit (ib-dwords)
  (declare (type u32 ib-dwords))
  (let* ((g (am-device))
         (ib-m (aref (amdgpu-bo-map g) (amr-slot-of *amr-bo-ib*)))
         (ib-base (rdna-ib-base *amr-ib*))
         (sh-m (aref (amdgpu-bo-map g) (amr-slot-of *amr-bo-sh*)))
         (sh-base (aref (amdgpu-bo-va g) (amr-slot-of *amr-bo-sh*)))
         (up-slot (amr-slot-of *amr-bo-userptr*))
         (up-arr (when (>= up-slot 0)
                   (cdr (assoc (aref (amdgpu-bo-userptr-addr g) up-slot)
                               isa.rdna::*amdgpu-ref-userptrs*))))
         (up-map-bytes (if up-arr 131072 0))
         (pgm-lo 0) (pgm-hi 0) (local-x 32) (ka-lo 0) (ka-hi 0) (pos 0)
         (n-disp 0) (n-acq 0))
    (isa.rdna:rdna-exec-reset-mem)
    (dolist (slot (mapcar #'amr-slot-of (list *amr-bo-ka* *amr-bo-mem* *amr-bo-up* *amr-bo-out* *amr-bo-rb*)))
      (let ((va (aref (amdgpu-bo-va g) slot))
            (sz (aref (amdgpu-bo-bytes g) slot))
            (h  (aref (amdgpu-bo-handle g) slot))
            (m  (aref (amdgpu-bo-map g) slot)))
        (when (< (isa.rdna:rdna-exec-map-va va sz) 0)
          (error "am_raster_ring: rdna-exec-map-va overflow (slot ~D, ~D bytes)" slot sz))
        (if (= m 0)
            (let ((v (ring-vram-buf h va sz)))
              (dotimes (i (ash sz -2))
                (isa.rdna:rdna-exec-mem-write32 (+ va (* i 4)) (aref v i))))
            (dotimes (i (ash sz -2))
              (isa.rdna:rdna-exec-mem-write32 (+ va (* i 4)) (host-amdgpu-map-read32 m (* i 4)))))))
    (when up-arr
      (let ((va (aref (amdgpu-bo-va g) up-slot)))
        (when (< (isa.rdna:rdna-exec-map-va va up-map-bytes) 0)
          (error "am_raster_ring: rdna-exec-map-va overflow (userptr, ~D bytes)" up-map-bytes))
        (dotimes (i (ash up-map-bytes -2))
          (isa.rdna:rdna-exec-mem-write32 (+ va (* i 4)) (aref up-arr i)))))
    (incf *ring-ib-runs*)
    (loop while (< pos ib-dwords)
          do (let ((hdr (host-amdgpu-map-read32 ib-m (+ ib-base (* pos 4)))))
               (if (= hdr #xFFFF1000)
                   (incf pos)
                   (let ((op (ldb (byte 8 8) hdr))
                         (cnt (+ 1 (ldb (byte 14 16) hdr))))
                     (cond
                       ((= op #x76) ; PKT3_SET_SH_REG
                        (let ((reg (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 1) 4)))))
                          (dotimes (k (- cnt 1))
                            (let ((r (+ reg k))
                                  (v (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 2 k) 4)))))
                              (case r
                                (#x20C (setq pgm-lo v))
                                (#x20D (setq pgm-hi v))
                                (#x207 (setq local-x v))
                                (#x240 (setq ka-lo v))
                                (#x241 (setq ka-hi v)))))))
                       ((= op #x15) ; PKT3_DISPATCH_DIRECT
                        (let* ((gx (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 1) 4))))
                               (gy (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 2) 4))))
                               (sh-va (logior (ash pgm-lo 8) (ash pgm-hi 40)))
                               (sh-off (- sh-va sh-base))
                               (ka-va (logior ka-lo (ash ka-hi 32)))
                               (wave (isa.rdna:make-rdna)))
                          (let ((ndw 0))
                            (loop while (< ndw 16384)
                                  do (let ((w (host-amdgpu-map-read32 sh-m (+ sh-off (* ndw 4)))))
                                       (isa.rdna:rdna-exec-prog-put ndw w)
                                       (incf ndw)
                                       (when (= w #xBF810000) (return))))
                            (isa.rdna:rdna-exec-set-nprog ndw))
                          (dotimes (y gy)
                            (dotimes (x gx)
                              (isa.rdna:rdna-exec-init wave #xFFFFFFFF 0)
                              (isa.rdna:rdna-sgpr-set64 wave 0 ka-va)
                              (isa.rdna:rdna-sgpr-set32 wave 2 x)
                              (isa.rdna:rdna-sgpr-set32 wave 3 y)
                              (dotimes (l local-x) (isa.rdna:rdna-vgpr-set32 wave 0 l l))
                              (let ((st (isa.rdna:rdna-exec-run wave 500000)))
                                (unless (= st isa.rdna:+rdna-exec-ended+)
                                  (error "am_raster_ring: dispatch stopped status ~D bad-op ~D"
                                         st isa.rdna:*rdna-exec-bad-op*)))))
                          (incf n-disp)))
                       ((= op #x58) ; PKT3_ACQUIRE_MEM
                        (incf n-acq)))
                     (incf pos (+ 1 cnt))))))
    (setq *ring-last-dispatches* n-disp *ring-last-acquires* n-acq)
    (dolist (slot (mapcar #'amr-slot-of (list *amr-bo-mem* *amr-bo-out* *amr-bo-rb*)))
      (let ((va (aref (amdgpu-bo-va g) slot))
            (sz (aref (amdgpu-bo-bytes g) slot))
            (h  (aref (amdgpu-bo-handle g) slot))
            (m  (aref (amdgpu-bo-map g) slot)))
        (if (= m 0)
            (let ((v (ring-vram-buf h va sz)))
              (dotimes (i (ash sz -2))
                (setf (aref v i) (isa.rdna:rdna-exec-mem-read32 (+ va (* i 4))))))
            (dotimes (i (ash sz -2))
              (host-amdgpu-map-write32 m (* i 4) (isa.rdna:rdna-exec-mem-read32 (+ va (* i 4))))))))
    (when up-arr
      (let ((va (aref (amdgpu-bo-va g) up-slot)))
        (dotimes (i (ash up-map-bytes -2))
          (setf (aref up-arr i) (isa.rdna:rdna-exec-mem-read32 (+ va (* i 4))))))))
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

;; Shader 2: XOR first 4 words of row 0 in VRAM with param(5)
(defun build-vram-xor-shader ()
  (sx-begin)
  (let* ((x (sx-gid 0)) (y (sx-gid 1))
         (inv (sx (and (< x (param :w)) (< y (param :h)))))
         (m (sx-when-begin inv)))
    (sx-mem-write x y (sx (logxor (mem x y) (param 5))))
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

;;; ---- Setup reference gfx1036 kernel --------------------------------------------------------------

(setq isa.rdna::*amdgpu-ref-mode* :amdgpu
      isa.rdna::*amdgpu-ref-nodes* '((149 #x13C0))
      isa.rdna::*amdgpu-ref-trace* nil
      *amr-ib-bytes*       65536
      *amr-shader-bytes*   65536
      *amr-kernarg-bytes*  16384
      *amr-upload-bytes*   65536
      *amr-out-bytes*      16384
      *amr-readback-bytes* 32768)

;;; ---- Test 1: N=2 ring + gshashlater-style deferred FIFO RGB hashing ------------------------------

(format t "--- Test 1: N=2 ring & deferred FIFO RGB hashing ---~%")
(setq *amr-ring-slots* 2)
(present-open 32 16 2)
(ring-check "n2 open" (present-raster-memory 64 64 32) 0)
(ring-check "n2 slot-count" (gputrack:gt-slot-count gputrack:*gputrack*) 2)
(ring-check "n2 single ib ring BO" (if (and (/= *amr-bo-ib* 0) (= (aref *amr-bo-ibs* 1) 0)) 1 0) 1)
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
  (ring-check "n2 outputs shown" *amr-outputs* 8))
(present-close)

;;; ---- Test 2: N=3 ring rotation + non-blocking amr-poll-complete ----------------------------------

(format t "--- Test 2: N=3 ring & amr-poll-complete ---~%")
(setq *amr-ring-slots* 3)
(present-open 32 16 2)
(ring-check "n3 open" (present-raster-memory 64 64 32) 0)
(ring-check "n3 slot-count" (gputrack:gt-slot-count gputrack:*gputrack*) 3)
(ring-check "n3 single ib ring BO"
            (if (and (/= *amr-bo-ib* 0) (= (aref *amr-bo-ibs* 1) 0) (= (aref *amr-bo-ibs* 2) 0))
                1 0)
            1)

(build-pic-shader)
(let* ((pipe (present-raster-module-pipeline))
       (w 16) (h 8)
       (want (make-array 6 :element-type 'u64 :initial-element 0))
       (taken 0) (hash-bad 0))
  ;; Frames 0, 1, 2 -> 3 in flight with ZERO WAIT_CS calls!
  (dotimes (k 3)
    (let* ((seed (wrap 32 (+ #x200000 (* k #x24681))))
           (img (render-pic-frame pipe seed w h)))
      (setf (aref want k) (cpu-pic-hash seed w h))
      (present-raster-hash-later img w h)
      (present-frame-end *present* img)))
  (ring-check "n3 f0..2 zero waits" (gputrack:gt-waits gputrack:*gputrack*) 0)
  (ring-check "n3 f0..2 in-flight==3" (gputrack:gt-slot-in-flight gputrack:*gputrack*) 3)
  (ring-check "n3 f0..2 ready==0" (present-raster-hashes) 0)

  ;; Non-blocking poll retires fences 1 & 2 with ZERO WAIT_CS!
  (amr-poll-complete 2)
  (ring-check "n3 poll-complete 2 zero waits" (gputrack:gt-waits gputrack:*gputrack*) 0)
  (ring-check "n3 poll-complete 2 in-flight==1" (gputrack:gt-slot-in-flight gputrack:*gputrack*) 1)
  (ring-check "n3 poll-complete 2 ready==2" (present-raster-hashes) 2)
  (loop while (> (present-raster-hashes) 0) do
    (unless (= (present-raster-hash-take) (aref want taken)) (incf hash-bad))
    (incf taken))

  ;; Frames 3, 4 fit in freed slots 0, 1 with ZERO extra waits!
  (dotimes (j 2)
    (let* ((k (+ 3 j))
           (seed (wrap 32 (+ #x200000 (* k #x24681))))
           (img (render-pic-frame pipe seed w h)))
      (setf (aref want k) (cpu-pic-hash seed w h))
      (present-raster-hash-later img w h)
      (present-frame-end *present* img)))
  (ring-check "n3 f3..4 still zero waits" (gputrack:gt-waits gputrack:*gputrack*) 0)
  (ring-check "n3 f3..4 in-flight==3" (gputrack:gt-slot-in-flight gputrack:*gputrack*) 3)

  ;; Frame 5 wraps ring -> waits ONLY for oldest fence 3 (1 wait total)!
  (let* ((seed (wrap 32 (+ #x200000 (* 5 #x24681))))
         (img (render-pic-frame pipe seed w h)))
    (setf (aref want 5) (cpu-pic-hash seed w h))
    (present-raster-hash-later img w h)
    (present-frame-end *present* img))
  (ring-check "n3 f5 waits==1" (gputrack:gt-waits gputrack:*gputrack*) 1)
  (ring-check "n3 f5 ready==1" (present-raster-hashes) 1)

  ;; Settle remaining -> strict FIFO order across all 6 frames!
  (present-raster-hashes-settle)
  (loop while (> (present-raster-hashes) 0) do
    (unless (= (present-raster-hash-take) (aref want taken)) (incf hash-bad))
    (incf taken))
  (ring-check "n3 all 6 deferred taken" taken 6)
  (ring-check "n3 all 6 hashes exact" hash-bad 0)
  (ring-check "n3 outputs shown" *amr-outputs* 6))
(present-close)

;;; ---- Test 3: 4 KiB dirty-chunk hash-skip, contiguous coalescing & GPU-write invalidation ---------

(format t "--- Test 3: 4 KiB dirty-chunk upload hash-skip & coalescing ---~%")
;; 1024 x 16 x 32-bit VRAM = 64 KiB = 16 x 4 KiB chunks (1 row == 1 chunk!)
;; Keep BOs compact so ka + mem + up + out + rb fits inside rdnaexec's 512 KiB flat store:
;;   mem=64K, ka=16K, up=64K (2x32K), out=16K, rb=32K -> total 192 KiB <= 512 KiB
(setq *amr-ring-slots* 2
      *amr-upload-bytes* 65536
      *amr-readback-bytes* 32768)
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
    ;; 1. Cold upload of 4 rows -> 1 coalesced GPU upload, 0 hash-skips
    (upload-4rows #x1000 #x2000 #x3000 #x4000)
    (ring-check "4k cold uploads==1" *amr-uploads* 1)
    (ring-check "4k cold hash-skips==0" (gputrack:gt-hash-skips gputrack:*gputrack*) 0)
    (ring-check "4k cold readback apart" (verify-4rows #x1000 #x2000 #x3000 #x4000) 0)

    ;; 2. Row-hash dropped by bufplan (:row-hash :drop): all 4 dirty rows coalesced into 1 upload, 0 hash-skips
    (upload-4rows #x1000 #x2222 #x3000 #x4444)
    (ring-check "4k update uploads==2" *amr-uploads* 2)
    (ring-check "4k update hash-skips==0" (gputrack:gt-hash-skips gputrack:*gputrack*) 0)
    (ring-check "4k update readback apart" (verify-4rows #x1000 #x2222 #x3000 #x4444) 0)

    ;; 3. Contiguous rows 1 & 2 changed -> still 1 coalesced upload, 0 hash-skips
    (upload-4rows #x1000 #x5555 #x6666 #x4444)
    (ring-check "4k coal uploads==3" *amr-uploads* 3)
    (ring-check "4k coal hash-skips==0" (gputrack:gt-hash-skips gputrack:*gputrack*) 0)
    (ring-check "4k coal readback apart" (verify-4rows #x1000 #x5555 #x6666 #x4444) 0)

    ;; 4. All 4 rows re-uploaded unchanged -> 1 coalesced upload, 0 hash-skips
    (upload-4rows #x1000 #x5555 #x6666 #x4444)
    (ring-check "4k reup uploads==4" *amr-uploads* 4)
    (ring-check "4k reup hash-skips==0" (gputrack:gt-hash-skips gputrack:*gputrack*) 0)

    ;; 5. GPU compute dispatch mutates row 0, then CPU re-uploads OLD row 0 data -> restored cleanly
    (let ((blk (present-raster-block)))
      (present-raster-put32 (+ blk (* 5 4)) #x5A5A5A5A)
      (present-raster-dispatch xor-pipe blk 4 1))
    (upload-4rows #x1000 #x5555 #x6666 #x4444)
    (ring-check "4k post-gpu-write re-uploaded (uploads==5)" *amr-uploads* 5)
    (ring-check "4k post-gpu-write readback restored" (verify-4rows #x1000 #x5555 #x6666 #x4444) 0)))

(present-close)

;;; ---- Test 4: Per-submit dispatch cap, wave32 work cap, no double-acquire & AT lifetime safety ----

(format t "--- Test 4: Per-submit dispatch & work caps ---~%")
;; Shader 3: write (param 5) + x into VRAM row (param 6)
(defun build-row-fill-shader ()
  (sx-begin)
  (let* ((x (sx-gid 0)) (y (sx-gid 1))
         (inv (sx (and (< x (param :w)) (< y (param :h)))))
         (m (sx-when-begin inv)))
    (sx-mem-write x (sx (+ (param 6) y)) (sx (+ (param 5) x)))
    (sx-when-end m))
  (sx-end))

(setq *amr-ring-slots* 2
      *amr-upload-bytes* 65536
      *amr-readback-bytes* 32768
      *amr-max-submit-dispatches* 3
      *amr-max-submit-work* 0)
(present-open 32 16 2)
(ring-check "cap open 64x64x32" (present-raster-memory 64 64 32) 0)

(build-row-fill-shader)
(let ((fill-pipe (present-raster-module-pipeline)))
  (build-pic-shader)
  (let ((pic-pipe (present-raster-module-pipeline)))
    (ring-check "cap compile pipes" *amr-npipes* 2)
    ;; 7 dispatches with cap=3 (PR 10: pre-pass hazard barriers elide trailing ACQUIRE_MEM per submit):
    ;;   0,1,2 -> slot 0 (0 submits); 3's block flushes slot 0 (1 early, 3 disp, 3 acq: 1 icache + 2 inter-disp);
    ;;   3,4,5 -> slot 1 (1 submit);  6's block flushes slot 1 (2 early, 3 disp, 2 acq: 2 inter-disp);
    ;;   6     -> slot 0; final flush submits slot 0 (3 submits total).
    (dotimes (k 7)
      (let ((blk (present-raster-block)))
        (ring-check (format nil "cap d~D at-in-slot" k) (amr-at-in-slot-p blk *amr-slot*) 1)
        (present-raster-put32 (+ blk (* 5 4)) (wrap 32 (+ #xA000 (* k #x100))))
        (present-raster-put32 (+ blk (* 6 4)) k)
        (present-raster-dispatch fill-pipe blk 8 1)
        (when (= k 2)
          (ring-check "cap after 3rd disp submits==0" *amr-submits* 0)
          (ring-check "cap after 3rd disp pending==3" *amr-pending* 3))
        (when (= k 3)
          (ring-check "cap 4th block flushed early==1" *amr-early* 1)
          (ring-check "cap 1st submit dispatches==3" *ring-last-dispatches* 3)
          (ring-check "cap 1st submit pr10 acquire (3)" *ring-last-acquires* 3))
        (when (= k 6)
          (ring-check "cap 7th block flushed early==2" *amr-early* 2)
          (ring-check "cap 2nd submit dispatches==3" *ring-last-dispatches* 3)
          (ring-check "cap 2nd submit pr10 acquire (2)" *ring-last-acquires* 2))))
    (present-raster-flush)
    (ring-check "cap post-flush submits==3" *amr-submits* 3)
    (present-raster-read 0 0 8 7)
    (let ((bad 0))
      (dotimes (r 7)
        (dotimes (x 8)
          (let ((got (present-raster-get (* (+ (* r 8) x) 4) 4))
                (want (wrap 32 (+ #xA000 (* r #x100) x))))
            (unless (= got want) (incf bad)))))
      (ring-check "cap 7 rows exact" bad 0))

    ;; Work-unit cap test: *amr-max-submit-dispatches* = 0, *amr-max-submit-work* = 64
    (setq *amr-max-submit-dispatches* 0
          *amr-max-submit-work* 64)
    (let ((e0 *amr-early*))
      ;; A: 32x2 (2 waves) with 8192B bulk (scale 3) -> work = 6 (< 64)
      (let ((b0 (present-raster-block-data 8192)))
        (present-raster-put32 (+ b0 (* 5 4)) #xB100)
        (present-raster-put32 (+ b0 (* 6 4)) 10)
        (present-raster-dispatch fill-pipe b0 32 2))
      (ring-check "work after A early==0" (- *amr-early* e0) 0)
      ;; B: 64x16 (32 waves) with 12288B bulk (scale 4) -> work = 128 -> slot-work = 134 (>= 64), stays in same slot!
      (let ((b1 (present-raster-block-data 12288)))
        (ring-check "work B at-in-slot" (amr-at-in-slot-p b1 *amr-slot*) 1)
        (present-raster-put32 (+ b1 (* 5 4)) #xB200)
        (present-raster-put32 (+ b1 (* 6 4)) 12)
        (present-raster-dispatch fill-pipe b1 64 16))
      (ring-check "work after B still unsplit (early==0)" (- *amr-early* e0) 0)
      ;; C: present-raster-output BEFORE cap-triggered picture block -> must rotate cleanly & hash-later must match!
      (let* ((w 16) (h 8)
             (seed #x778899)
             (img (present-raster-output w h))
             (b2 (present-raster-block)))
        (ring-check "work C triggered cap flush (early==1)" (- *amr-early* e0) 1)
        (ring-check "work C at-in-slot" (amr-at-in-slot-p b2 *amr-slot*) 1)
        (present-raster-put32 (+ b2 (* 5 4)) seed)
        (present-raster-dispatch pic-pipe b2 w h)
        (ring-check "work C hash-later ok" (present-raster-hash-later img w h) 0)
        (present-frame-end *present* img)
        (present-raster-hashes-settle)
        (ring-check "work C deferred hash exact"
                    (if (= (present-raster-hash-take) (cpu-pic-hash seed w h)) 1 0) 1))
      ;; Verify row 12 written by B survived across the work-cap flush
      (present-raster-read 0 12 64 1)
      (let ((bad 0))
        (dotimes (x 64)
          (unless (= (present-raster-get (* x 4) 4) (wrap 32 (+ #xB200 x))) (incf bad)))
        (ring-check "work B row 12 exact" bad 0)))))
(present-close)

;;; ---- Test 5: Edge-case theta loops on grvrdna + rdnaexec (0-trip, divergent, nested, partial wave) ---

(format t "--- Test 5: Edge-case theta loops (0-trip, divergent, nested, partial wave) ---~%")
(defun build-theta-edge-shader ()
  (sx-begin)
  (let* ((x (sx-gid 0)) (y (sx-gid 1))
         (inv (sx (and (< x (param :w)) (< y (param :h)))))
         (en (sx (/= (param 5) 0)))
         ;; Outer trip count: 0 when param(5)==0 (0-trip test!), else (x & 3) (divergent 0..3 in same wave32!)
         (ny (sx (if (and inv en) (logand x 3) 0)))
         ;; Inner trip count: (x & 1) + 1 (divergent 1..2 in same wave32!)
         (nk (sx (+ (logand x 1) 1)))
         (vi (sx-private 0)) (vj (sx-private 0)) (vacc (sx-private 0)))
    (sx-store vacc 0 (sx-const #x1000))
    (sx-store vi 0 (sx-const 0))
    (sx-loop-enter)
    (let ((i (sx-load 0 vi)))
      (sx-loop-cond (sx (< i ny)))
      (sx-store vj 0 (sx-const 0))
      (sx-loop-enter)
      (let ((j (sx-load 0 vj)))
        (sx-loop-cond (sx (< j nk)))
        (sx-store vacc 0 (sx (+ (sx-load 0 vacc) (+ (* (+ i 1) 10) (+ j 1)))))
        (sx-loop-cont)
        (sx-store vj 0 (sx (+ j 1))))
      (sx-loop-exit)
      (sx-loop-cont)
      (sx-store vi 0 (sx (+ i 1))))
    (sx-loop-exit)
    (let ((m (sx-when-begin inv)))
      (sx-mem-write x y (sx (+ (sx-load 0 vacc) (* y 256))))
      (sx-when-end m)))
  (sx-end))

(setq *amr-ring-slots* 2
      *amr-max-submit-dispatches* 256
      *amr-max-submit-work* 524288)
(present-open 32 16 2)
(ring-check "theta open 64x64x32" (present-raster-memory 64 64 32) 0)
(build-theta-edge-shader)
(let ((th-pipe (present-raster-module-pipeline)))
  (ring-check "theta compile ok" (if (> th-pipe 0) 1 0) 1)
  ;; Case A: 0-trip loop (param 5 = 0), partial wave w=19 (< 32), h=2
  (let ((b (present-raster-block)))
    (present-raster-put32 (+ b (* 5 4)) 0)
    (present-raster-dispatch th-pipe b 19 2))
  (present-raster-read 0 0 32 2)
  (let ((bad 0))
    (dotimes (y 2)
      (dotimes (x 32)
        (let ((got (present-raster-get (* (+ (* y 32) x) 4) 4))
              (want (if (< x 19) (+ #x1000 (* y 256)) 0)))
          (unless (= got want) (incf bad)))))
    (ring-check "theta 0-trip + partial wave apart" bad 0))
  ;; Case B: divergent nested loops (param 5 = 1), partial wave w=19 (< 32), h=2
  (let ((b (present-raster-block)))
    (present-raster-put32 (+ b (* 5 4)) 1)
    (present-raster-dispatch th-pipe b 19 2))
  (present-raster-read 0 0 32 2)
  (let ((bad 0))
    (dotimes (y 2)
      (dotimes (x 32)
        (let ((got (present-raster-get (* (+ (* y 32) x) 4) 4))
              (want 0))
          (when (< x 19)
            (let ((acc #x1000) (ny (logand x 3)) (nk (+ (logand x 1) 1)))
              (dotimes (i ny)
                (dotimes (j nk)
                  (incf acc (+ (* (+ i 1) 10) (+ j 1)))))
              (setq want (+ acc (* y 256)))))
          (unless (= got want) (incf bad)))))
    (ring-check "theta divergent nested + partial wave apart" bad 0)))
(present-close)

;;; ---- Test 6: a B G R X window: the picture in its order, the frame hash fused into the show ------------
;;; The zero-copy plan of gs-picture (src/core/gfx/bufplan.lisp, the facts in amraster.lisp): the picture shader writes
;;; the byte order the window takes (XR24), the screen takes the out slice with no swap, each deferred frame hash is
;;; made by the show's own read, and the picture array (*AM-PIC*) is not written. The hashes are the CPU's, bit for
;;; bit, as with R G B X. The reference screen takes R G B X (HOST-SCR-BGRX 0), so the test gives the order a
;;; B G R X window gives at open (PRESENT-RASTER-MEMORY) before the shader is built.

(format t "--- Test 6: B G R X window, hash fused into the show ---~%")
(dotimes (i 512) (setf (aref *am-pic* i) #x5A5A5A5A))
(setq *amr-ring-slots* 2
      *amr-max-submit-dispatches* 256
      *amr-max-submit-work* 524288)
(present-open 32 16 2)
(ring-check "bgrx open" (present-raster-memory 64 64 32) 0)
(ring-check "bgrx out slice order of the reference screen" *amr-out-bgrx* 0)
(setq *amr-out-bgrx* 1 *sx-out-bgrx* 1)
(ring-check "bgrx class at open (no hashes asked)" (aref core::*bufplan-classes* 0) 0)
(build-pic-shader)
(let* ((pipe (present-raster-module-pipeline))
       (w 16) (h 8)
       (want (make-array 6 :element-type 'u64 :initial-element 0))
       (taken 0) (hash-bad 0) (last-seed 0))
  (dotimes (k 6)
    (let* ((seed (wrap 32 (+ #x0A0B0C (* k #x2468AC))))
           (img (render-pic-frame pipe seed w h)))
      (setf (aref want k) (cpu-pic-hash seed w h) last-seed seed)
      (ring-check "bgrx hash-later" (present-raster-hash-later img w h) 0)
      (present-frame-end *present* img)
      (loop while (> (present-raster-hashes) 0) do
        (unless (= (present-raster-hash-take) (aref want taken)) (incf hash-bad))
        (incf taken))))
  (present-raster-hashes-settle)
  (loop while (> (present-raster-hashes) 0) do
    (unless (= (present-raster-hash-take) (aref want taken)) (incf hash-bad))
    (incf taken))
  (ring-check "bgrx all 6 deferred taken" taken 6)
  (ring-check "bgrx all 6 hashes exact" hash-bad 0)
  (ring-check "bgrx class frame-hashes" (aref core::*bufplan-classes* 0) 2)
  (ring-check "bgrx hashes fused into the show" *amr-fused* 6)
  ;; the last picture's pixel (1, 0) in the out slice (B G R X), and as the screen takes it (R low)
  (let* ((v (wrap 32 (+ last-seed 17)))
         (r (ldb (byte 8 0) v)) (g (ldb (byte 8 8) v)) (b (ldb (byte 8 16) v))
         (px (host-amdgpu-map-read32 (aref (amdgpu-bo-map (am-device)) (amr-slot-of *amr-bo-out*)) (+ *amr-last-out-off* 4))))
    (ring-check "bgrx slice pixel B G R X" (if (= px (logior b (ash g 8) (ash r 16) #xFF000000)) 1 0) 1)
    (ring-check "bgrx pixel as the presenters' (R low)"
                (if (= (amr-rgba px) (logior r (ash g 8) (ash b 16) #xFF000000)) 1 0) 1))
  ;; a synchronous hash in the same order, then the settled show of that picture
  (let* ((seed #x00C0FFEE)
         (img (render-pic-frame pipe seed w h)))
    (ring-check "bgrx sync hash exact" (if (= (present-raster-hash-rgb img w h) (cpu-pic-hash seed w h)) 1 0) 1)
    (present-frame-end *present* img))
  (ring-check "bgrx outputs shown" *amr-outputs* 7)
  (let ((kept 0))
    (dotimes (i 512) (when (= (aref *am-pic* i) #x5A5A5A5A) (incf kept)))
    (ring-check "bgrx picture array not written" kept 512)))
(present-close)

;;; ---- Test 7: PR 2 backend wiring (honest VRAM, elided fill buffers, span copies & counters) -------

(format t "--- Test 7: PR 2 backend (honest VRAM, elided fills, span copies, counters) ---~%")
(bufplan-counters-reset)
(setq *amr-ring-slots* 2
      *amr-upload-bytes* 65536
      *amr-readback-bytes* 32768)
(present-open 32 16 2)
(ring-check "pr2 fill-target elided at open" *am-fill-target* 0)
(ring-check "pr2 fill-out elided at open" *am-fill-out* 0)
(ring-check "pr2 open 64x64x32" (present-raster-memory 64 64 32) 0)
(ring-check "pr2 vram bo-map is 0 (NO_CPU_ACCESS)" (aref (amdgpu-bo-map (am-device)) (amr-slot-of *amr-bo-mem*)) 0)
(let ((src (make-array 1048576 :element-type 'u32 :initial-element 0))
      (dst (make-array 1048576 :element-type 'u32 :initial-element 0))
      (at (present-raster-upload-begin 64 4))
      (bad 0))
  (dotimes (i 256)
    (setf (aref src (+ 2048 i)) (wrap 32 (+ #xC0DE0000 (* i #x103)))))
  (present-raster-put-pages at src 2048 256)
  (present-raster-upload 0 0 64 4 at)
  (ring-check "pr2 read 64x4" (present-raster-read 0 0 64 4) 0)
  (present-raster-get-span 0 dst 4096 256)
  (dotimes (i 256)
    (unless (= (aref dst (+ 4096 i)) (aref src (+ 2048 i))) (incf bad)))
  (ring-check "pr2 put-pages + get-span roundtrip apart" bad 0)
  (let ((i-up (core::bufplan-counter-index :amdgpu 'gs-pages-up '(:span)))
        (i-rows (core::bufplan-counter-index :amdgpu 'gs-rows-up '(:rect)))
        (i-back (core::bufplan-counter-index :amdgpu 'gs-pages-back '(:span))))
    (ring-check "pr2 counter gs-pages-up :span bytes" (aref core::*bufplan-counts* (* 2 i-up)) 1024)
    (ring-check "pr2 counter gs-pages-up :span calls" (aref core::*bufplan-counts* (+ 1 (* 2 i-up))) 1)
    (ring-check "pr2 counter gs-rows-up :rect bytes" (aref core::*bufplan-counts* (* 2 i-rows)) 1024)
    (ring-check "pr2 counter gs-rows-up :rect calls" (aref core::*bufplan-counts* (+ 1 (* 2 i-rows))) 1)
    (ring-check "pr2 counter gs-pages-back :span bytes" (aref core::*bufplan-counts* (* 2 i-back)) 1024)
    (ring-check "pr2 counter gs-pages-back :span calls" (aref core::*bufplan-counts* (+ 1 (* 2 i-back))) 1)))
(present-close)

;;; ---- Test 8: PR 3 backend wiring (param-words shadow, row-hash drop, upload placement) -----------

(format t "--- Test 8: PR 3 backend (param-words shadow, row-hash drop, placement) ---~%")
(bufplan-set-class :amdgpu :vram-visible 0)
(ring-check "pr3 amdgpu upload memory (no rebar) is host-cached"
            (bufplan-memory-case (:amdgpu upload) (:host-cached 1) (:host-wc 0) (:device-mapped 0)) 1)
(ring-check "pr3 amdgpu param-words plan is in-place"
            (bufplan-read-case (:amdgpu upload :param-words) (:in-place 1) (:shadow 0) (:inline 0)) 1)
(ring-check "pr3 amdgpu row-hash plan is drop"
            (bufplan-read-case (:amdgpu upload :row-hash) (:in-place 0) (:drop 1)) 1)
(setq *amr-ring-slots* 2
      *amr-upload-bytes* 65536
      *amr-readback-bytes* 32768)
(present-open 32 16 2)
(ring-check "pr3 open 64x64x32" (present-raster-memory 64 64 32) 0)
(build-row-fill-shader)
(let* ((pipe (present-raster-module-pipeline))
       (blk (present-raster-block))
       (pw (make-array 256 :element-type 'u32 :initial-element 0))
       (up-m (aref (amdgpu-bo-map (am-device)) (amr-slot-of *amr-bo-up*)))
       (wc-bo (am-wc-bo 4096))
       (bad 0))
  (ring-check "pr3 am-wc-bo alloc ok" (if (>= wc-bo 0) 1 0) 1)
  (when (>= wc-bo 0) (amdgpu-bo-free (am-device) wc-bo))
  (present-raster-put32 (+ blk 0) #x11111111)
  (present-raster-put32 (+ blk 4) #x22222222)
  (present-raster-put32 (+ blk 8) #x33333333)
  (setf (aref pw 5) #xCAFE0000 (aref pw 6) 3)
  (present-raster-put-words (+ blk 20) pw 5 2)
  (present-raster-dispatch pipe blk 12 2)
  (dotimes (k 7)
    (unless (= (aref *amr-param-shadow* k) (host-amdgpu-map-read32 up-m (+ blk (* k 4))))
      (incf bad)))
  (ring-check "pr3 shadow matches upload 7 words" bad 0)
  (ring-check "pr3 shadow w==12" (aref *amr-param-shadow* 3) 12)
  (ring-check "pr3 shadow h==2" (aref *amr-param-shadow* 4) 2)
  (ring-check "pr3 shadow p5" (aref *amr-param-shadow* 5) #xCAFE0000)
  (ring-check "pr3 shadow p6" (aref *amr-param-shadow* 6) 3))
(present-close)

;;; ---- Test 9: PR 4 backend wiring (USERPTR in-place upload/readback & obligations) ---------------

(format t "--- Test 9: PR 4 backend (USERPTR in-place upload/readback, obligations) ---~%")
(bufplan-counters-reset)
(ring-check "pr4 gsm-mem imported" (if (bufplan-imported (:amdgpu gsm-mem)) 1 0) 1)
(ring-check "pr4 gs-pages-up wait-before-cpu-write obliged"
            (if (bufplan-copy-obliged (:amdgpu gs-pages-up) :wait-before-cpu-write) 1 0) 1)
(ring-check "pr4 gs-pages-up clean-before-gpu-read not obliged (snooped)"
            (if (bufplan-copy-obliged (:amdgpu gs-pages-up) :clean-before-gpu-read) 1 0) 0)
(ring-check "pr4 gs-pages-back older-pages-only obliged"
            (if (bufplan-copy-obliged (:amdgpu gs-pages-back) :older-pages-only) 1 0) 1)
(ring-check "pr4 gs-pages-back inv-before-cpu-read not obliged (snooped)"
            (if (bufplan-copy-obliged (:amdgpu gs-pages-back) :inv-before-cpu-read) 1 0) 0)
(ring-check "pr4 gs-pages-up 64 KiB selects :in-place"
            (bufplan-copy-case (:amdgpu gs-pages-up 65536) (:word 0) (:span 0) (:in-place 1)) 1)
(ring-check "pr4 gs-pages-back 64 KiB selects :in-place"
            (bufplan-copy-case (:amdgpu gs-pages-back 65536) (:word 0) (:span 0) (:in-place 1)) 1)
(setq *amr-ring-slots* 3
      *amr-ib-bytes* 32768
      *amr-kernarg-bytes* 16384
      *amr-upload-bytes* 131072
      *amr-readback-bytes* 65536
      *amr-max-submit-dispatches* 0
      *amr-max-submit-work* 0)
(present-open 32 16 3)
(ring-check "pr4 open 1024x16x32" (present-raster-memory 1024 16 32) 0)
(let ((gsm (make-array 1048576 :element-type 'u32 :initial-element 0))
      (want (make-array 512 :element-type 'u8 :initial-element 0))
      (older (make-array 512 :element-type 'u8 :initial-element 0)))
  (ring-check "pr4 import gsm-mem via userptr" (present-raster-import-pages gsm) 1)
  (ring-check "pr4 userptr bo allocated" (if (/= *amr-bo-userptr* 0) 1 0) 1)
  ;; Populate 7 GS pages (pages 0..6 = 56 KiB = 14336 words, above crossover -> :in-place!)
  (dotimes (i 14336)
    (setf (aref gsm i) (wrap 32 (+ #x40000000 (* i #x9E37)))))
  (let* ((h0 (gputrack:gt-up-head gputrack:*gputrack*))
         (at (present-raster-upload-begin 1024 14)))
    (present-raster-put-pages at gsm 0 14336)
    ;; Upload ring head was rewound: zero bytes consumed in upload staging BO!
    (ring-check "pr4 in-place rewound upload ring"
                (if (= (gputrack:gt-up-head gputrack:*gputrack*) h0) 1 0) 1)
    (present-raster-upload 0 0 1024 14 at))
  ;; Mutation rule (:wait-before-cpu-write): wait on pages 0..6 before CPU mutates gsm
  (ring-check "pr4 wait-pages 0..6 ok" (present-raster-wait-pages 0 7) 1)
  ;; Now CPU mutates pages 2 and 3 (marking them CPU-newer, older=0), while pages 0..1 and 4..6 stay older=1 (5 pages = 40 KiB)
  (dotimes (i 4096)
    (setf (aref gsm (+ 4096 i)) (wrap 32 (+ #xDEAD0000 i))))
  ;; Zero out pages 0..1 (0..4095) and 4..6 (8192..14335) in gsm so we prove GPU in-place readback restores them!
  (dotimes (i 4096)
    (setf (aref gsm i) 0))
  (dotimes (i 6144)
    (setf (aref gsm (+ 8192 i)) 0))
  (dotimes (p 7)
    (setf (aref want p) 1
          (aref older p) (if (or (= p 2) (= p 3)) 0 1)))
  ;; :older-pages-only in-place readback: restores pages 0..1 and 4..6, NEVER overwrites CPU-newer pages 2..3!
  (ring-check "pr4 read-older-pages ok" (present-raster-read-older-pages gsm want older) 0)
  (let ((bad-restored 0) (bad-kept 0) (older-left 0))
    (dotimes (i 4096)
      (unless (= (aref gsm i) (wrap 32 (+ #x40000000 (* i #x9E37)))) (incf bad-restored))
      (unless (= (aref gsm (+ 4096 i)) (wrap 32 (+ #xDEAD0000 i))) (incf bad-kept)))
    (dotimes (i 6144)
      (unless (= (aref gsm (+ 8192 i)) (wrap 32 (+ #x40000000 (* (+ 8192 i) #x9E37)))) (incf bad-restored)))
    (dotimes (p 7)
      (when (/= (aref older p) 0) (incf older-left)))
    (ring-check "pr4 older pages restored bit-exact" bad-restored 0)
    (ring-check "pr4 cpu-newer pages untouched" bad-kept 0)
    (ring-check "pr4 older flags cleared" older-left 0))
  ;; Verify bufplan counters recorded :in-place bytes (57344 up = 7 pages, 40960 back = 5 older pages)
  (let ((i-up (core::bufplan-counter-index :amdgpu 'gs-pages-up '(:in-place)))
        (i-back (core::bufplan-counter-index :amdgpu 'gs-pages-back '(:in-place))))
    (ring-check "pr4 counter gs-pages-up :in-place bytes" (aref core::*bufplan-counts* (* 2 i-up)) 57344)
    (ring-check "pr4 counter gs-pages-back :in-place bytes" (aref core::*bufplan-counts* (* 2 i-back)) 40960)))
(present-close)

;;; ---- Test 10: PR 5 backend wiring (byte rings, 24-entry submit table, 0 mid-frame waits) --------

(format t "--- Test 10: PR 5 backend (byte rings, 8 early flushes, 0 mid-frame waits) ---~%")
(ring-check "pr5 ib ring-case is :bytes"
            (bufplan-ring-case (:amdgpu ib) (:slots 0) (:bytes 1)) 1)
(ring-check "pr5 ib ring-fences == 24" (bufplan-ring-fences (:amdgpu ib)) 24)
(ring-check "pr5 ib ring-size == 786432" (bufplan-ring-size (:amdgpu ib)) 786432)
(ring-check "pr5 kernarg ring-size == 196608" (bufplan-ring-size (:amdgpu kernarg)) 196608)
(ring-check "pr5 upload ring-size == 6291456" (bufplan-ring-size (:amdgpu upload)) 6291456)
(setq *amr-ring-slots* 3
      *amr-ib-bytes* 32768
      *amr-kernarg-bytes* 16384
      *amr-upload-bytes* 65536
      *amr-readback-bytes* 32768
      *amr-max-submit-dispatches* 2
      *amr-max-submit-work* 0)
(present-open 32 16 3)
(ring-check "pr5 open 64x64x32" (present-raster-memory 64 64 32) 0)
(ring-check "pr5 sub-cap == 24" (gputrack:gt-sub-cap gputrack:*gputrack*) 24)
(build-row-fill-shader)
(let ((pipe (present-raster-module-pipeline)))
  ;; Issue 16 dispatches with cap=2 -> 7 mid-frame early flushes + 1 final frame submit = 8 submits, ZERO waits!
  (let ((w0 (gputrack:gt-waits gputrack:*gputrack*))
        (e0 *amr-early*)
        (s0 *amr-submits*))
    (dotimes (k 16)
      (let ((blk (present-raster-block)))
        (present-raster-put32 (+ blk (* 5 4)) (wrap 32 (+ #x5500 (* k #x10))))
        (present-raster-put32 (+ blk (* 6 4)) k)
        (present-raster-dispatch pipe blk 8 1)))
    (ring-check "pr5 7 mid-frame early flushes" (- *amr-early* e0) 7)
    (ring-check "pr5 0 mid-frame waits across 7 early flushes" (- (gputrack:gt-waits gputrack:*gputrack*) w0) 0)
    (ring-check "pr5 7 submits in table" (gputrack:gt-sub-in-flight gputrack:*gputrack*) 7)
    (present-raster-flush)
    (ring-check "pr5 8 total submits" (- *amr-submits* s0) 8))
  ;; Verify all 16 rows written across the 8 pipelined byte-ring submissions are bit-exact
  (ring-check "pr5 read 16 rows ok" (present-raster-read 0 0 8 16) 0)
  (let ((bad 0))
    (dotimes (r 16)
      (dotimes (x 8)
        (unless (= (present-raster-get (* (+ (* r 8) x) 4) 4) (wrap 32 (+ #x5500 (* r #x10) x)))
          (incf bad))))
    (ring-check "pr5 16 rows bit-exact" bad 0)))
(present-close)

;;; ---- Test 11: PR 6 backend (written in place, :vram-visible / :device-mapped, :tail-word shadow) -

(format t "--- Test 11: PR 6 backend (written in place, :vram-visible, :device-mapped) ---~%")
(bufplan-set-class :amdgpu :vram-visible 0)
(ring-check "pr6 recs without rebar is host-cached"
            (bufplan-memory-case (:amdgpu recs) (:host-cached 1) (:host-wc 0) (:device-mapped 0)) 1)
(bufplan-set-class :amdgpu :vram-visible 1)
(ring-check "pr6 upload with rebar is device-mapped"
            (bufplan-memory-case (:amdgpu upload) (:host-cached 0) (:host-wc 0) (:device-mapped 1)) 1)
(ring-check "pr6 recs with rebar is device-mapped"
            (bufplan-memory-case (:amdgpu recs) (:host-cached 0) (:host-wc 0) (:device-mapped 1)) 1)
(ring-check "pr6 param-words with rebar is shadow"
            (bufplan-read-case (:amdgpu upload :param-words) (:in-place 0) (:shadow 1) (:inline 0)) 1)
(ring-check "pr6 tail-word with rebar is shadow"
            (bufplan-read-case (:amdgpu upload :tail-word) (:in-place 0) (:shadow 1)) 1)
(ring-check "pr6 gs-queue-up selects :in-place"
            (bufplan-copy-case (:amdgpu gs-queue-up 65536) (:span 0) (:in-place 1)) 1)
(ring-check "pr6 gs-xrec-up selects :in-place"
            (bufplan-copy-case (:amdgpu gs-xrec-up 4096) (:span 0) (:in-place 1)) 1)
(ring-check "pr6 gs-xrow-up selects :in-place"
            (bufplan-copy-case (:amdgpu gs-xrow-up 4096) (:span 0) (:in-place 1)) 1)
(ring-check "pr6 gs-recs-up selects :in-place"
            (bufplan-copy-case (:amdgpu gs-recs-up 65536) (:span 0) (:in-place 1)) 1)
(ring-check "pr6 gs-states-up selects :in-place"
            (bufplan-copy-case (:amdgpu gs-states-up 4096) (:span 0) (:in-place 1)) 1)
(setq isa.rdna::*amdgpu-ref-force-rebar* t
      *amr-ring-slots* 2
      *amr-upload-bytes* 65536
      *amr-recs-bytes* 32768
      *amr-readback-bytes* 32768)
(present-open 32 16 2)
(ring-check "pr6 dgpu rebar open ok" (present-raster-memory 64 64 32) 0)
(ring-check "pr6 amdgpu-vram-visible-p on dgpu rebar" (amdgpu-vram-visible-p (am-device)) 1)
(ring-check "pr6 upload BO domain is VRAM (4)"
            (isa.rdna::amdgpu-ref-bo-domain (aref (amdgpu-bo-handle (am-device)) (amr-slot-of *amr-bo-up*))) 4)
(ring-check "pr6 recs BO domain is VRAM (4)"
            (isa.rdna::amdgpu-ref-bo-domain (aref (amdgpu-bo-handle (am-device)) (amr-slot-of *amr-bo-recs*))) 4)
(ring-check "pr6 recs-begin ok" (present-raster-recs-begin) 1)
(let ((rat (present-raster-recs-alloc 16))
      (sat (present-raster-recs-alloc-state 16)))
  (present-raster-recs-put32 rat #xAABBCCDD)
  (present-raster-recs-put32 sat #x11223344)
  (let ((rm (aref (amdgpu-bo-map (am-device)) (amr-slot-of *amr-bo-recs*))))
    (ring-check "pr6 recs write verified" (host-amdgpu-map-read32 rm rat) #xAABBCCDD)
    (ring-check "pr6 states write verified" (host-amdgpu-map-read32 rm sat) #x11223344)))
(present-close)
(setq isa.rdna::*amdgpu-ref-force-rebar* nil)

;;; ---- Test 12: PR 8 backend (PRIME dma-buf export/import, :scanout-linear, :dmabuf, native layouts)

(format t "--- Test 12: PR 8 backend (PRIME dma-buf, :scanout-linear, :dmabuf, native layouts) ---~%")
(bufplan-set-class :amdgpu :frame-hashes 0)
(bufplan-set-class :amdgpu :window-dmabuf 0)
(bufplan-set-class :amdgpu :scanout-buffers 1)
(ring-check "pr8 screen with scanout-buffers (no hashes) is :scanout-linear"
            (bufplan-case (:amdgpu gs-picture :screen)
              (:scanout-tiled 0) (:scanout-linear 1) (:dmabuf 0) (:shm 0) (:today 0)) 1)
(bufplan-set-class :amdgpu :scanout-buffers 0)
(bufplan-set-class :amdgpu :window-dmabuf 1)
(ring-check "pr8 screen with window-dmabuf (no scanout) is :dmabuf"
            (bufplan-case (:amdgpu gs-picture :screen)
              (:scanout-tiled 0) (:scanout-linear 0) (:dmabuf 1) (:shm 0) (:today 0)) 1)
(bufplan-set-class :amdgpu :frame-hashes 1)
(bufplan-set-class :amdgpu :scanout-buffers 1)
(ring-check "pr8 screen with frame-hashes keeps CPU-readable path (not scanout)"
            (bufplan-case (:amdgpu gs-picture :screen)
              (:scanout-tiled 0) (:scanout-linear 0) (:dmabuf 1) (:shm 1) (:today 0)) 1)
(bufplan-set-class :amdgpu :window-dmabuf 0)
(bufplan-set-class :amdgpu :scanout-buffers 0)
(bufplan-set-class :amdgpu :frame-hashes 0)
(setq *amr-ring-slots* 2
      *amr-upload-bytes* 65536
      *amr-recs-bytes* 32768
      *amr-readback-bytes* 32768)
(present-open 32 16 2)
(ring-check "pr8 open ok" (present-raster-memory 64 64 32) 0)
(let ((fd (amdgpu-bo-export-dmabuf (am-device) (amr-slot-of *amr-bo-out*))))
  (ring-check "pr8 prime handle-to-fd ok" (if (>= fd 0) 1 0) 1)
  (let ((imp (amdgpu-bo-import-dmabuf (am-device) fd 4096
                                      (logior (amdgpu-const "AMDGPU_VM_PAGE_READABLE")
                                              (amdgpu-const "AMDGPU_VM_PAGE_WRITEABLE")))))
    (ring-check "pr8 prime fd-to-handle + vm map ok" (if (>= imp 0) 1 0) 1)
    (when (>= imp 0) (amdgpu-bo-free (am-device) imp)))
  (when (>= fd 0) (host-amdgpu-close fd)))
(present-close)

;;; ---- Test 13: PR 10 backend (hazard-driven barriers, pass-scoped invalidation, VM_ALWAYS_VALID) --

(format t "--- Test 13: PR 10 backend (barriers, pass-scoped invalidation, VM_ALWAYS_VALID) ---~%")
(ring-check "pr10 barrier draws->picture is :visible"
            (if (eq (bufplan-barrier (:amdgpu draws picture)) :visible) 1 0) 1)
(ring-check "pr10 barrier picture->pull is :none"
            (if (eq (bufplan-barrier (:amdgpu picture pull)) :none) 1 0) 1)
(ring-check "pr10 barrier picture->draws is :wait"
            (if (eq (bufplan-barrier (:amdgpu picture draws)) :wait) 1 0) 1)
(ring-check "pr10 barrier draws->draws is :visible"
            (if (eq (bufplan-barrier (:amdgpu draws draws)) :visible) 1 0) 1)
(ring-check "pr10 barrier rect-copy->draws is :visible"
            (if (eq (bufplan-barrier (:amdgpu rect-copy draws)) :visible) 1 0) 1)
(ring-check "pr10 barrier draws->pull is :visible"
            (if (eq (bufplan-barrier (:amdgpu draws pull)) :visible) 1 0) 1)
(ring-check "pr10 barrier picture->hash is :host"
            (if (eq (bufplan-barrier (:amdgpu picture hash)) :host) 1 0) 1)
(ring-check "pr10 invalidates picture mem is :none"
            (if (eq (bufplan-invalidates (:amdgpu picture mem)) :none) 1 0) 1)
(ring-check "pr10 invalidates draws mem is :region"
            (if (eq (bufplan-invalidates (:amdgpu draws mem)) :region) 1 0) 1)
(ring-check "pr10 always-valid mem is T" (if (bufplan-always-valid (:amdgpu mem)) 1 0) 1)
(ring-check "pr10 always-valid ib is T" (if (bufplan-always-valid (:amdgpu ib)) 1 0) 1)
(ring-check "pr10 always-valid upload is T" (if (bufplan-always-valid (:amdgpu upload)) 1 0) 1)
(ring-check "pr10 always-valid out (exported) is NIL" (if (bufplan-always-valid (:amdgpu out)) 1 0) 0)
(ring-check "pr10 always-valid gsm-userptr (imported) is NIL" (if (bufplan-always-valid (:amdgpu gsm-userptr)) 1 0) 0)

(setq *amr-ring-slots* 2
      *amr-ib-bytes* 32768
      *amr-kernarg-bytes* 16384
      *amr-upload-bytes* 65536
      *amr-recs-bytes* 32768
      *amr-readback-bytes* 32768
      *amr-max-submit-dispatches* 0
      *amr-max-submit-work* 0)
(present-open 32 16 2)
(ring-check "pr10 open ok" (present-raster-memory 64 64 32) 0)
;; Private BOs use AMDGPU_GEM_CREATE_VM_ALWAYS_VALID; exported out BO stays per-submit
(ring-check "pr10 mem BO always-valid" (aref (amdgpu-bo-always-valid (am-device)) (amr-slot-of *amr-bo-mem*)) 1)
(ring-check "pr10 ib BO always-valid" (aref (amdgpu-bo-always-valid (am-device)) (amr-slot-of *amr-bo-ib*)) 1)
(ring-check "pr10 out BO not always-valid" (aref (amdgpu-bo-always-valid (am-device)) (amr-slot-of *amr-bo-out*)) 0)
(build-row-fill-shader)
(let ((fill-pipe (present-raster-module-pipeline)))
  (build-pic-shader)
  (let ((pic-pipe (present-raster-module-pipeline)))
    ;; 1. Picture-only dispatch does NOT invalidate mem digests (*amr-gpu-wrote-vram* stays 0)
    (setq *amr-gpu-wrote-vram* 0)
    (let ((b0 (present-raster-block)))
      (present-raster-put32 (+ b0 (* 5 4)) #x300000)
      (present-raster-dispatch pic-pipe b0 16 8))
    (ring-check "pr10 picture pass leaves gpu-wrote-vram==0" *amr-gpu-wrote-vram* 0)
    (present-raster-flush)
    ;; Per-submit BO list contains ONLY exported out BO (1 handle instead of 10!)
    (ring-check "pr10 submit bo-list count==1 (always-valid omits private BOs)"
                (amdgpu-last-cs-nbos (am-device)) 1)
    ;; 2. draws -> picture -> draws in one submit:
    ;;    draws->picture emits :visible (1 ACQUIRE_MEM), picture->draws emits :wait (CS_PARTIAL_FLUSH only, 0 ACQUIRE_MEM!)
    (let ((vis0 *amr-barriers-visible*)
          (wait0 *amr-barriers-wait*))
      (let ((b1 (present-raster-block)))
        (present-raster-put32 (+ b1 (* 5 4)) #xC100)
        (present-raster-put32 (+ b1 (* 6 4)) 0)
        (present-raster-dispatch fill-pipe b1 8 1))
      (ring-check "pr10 draws pass sets gpu-wrote-vram==1" *amr-gpu-wrote-vram* 1)
      (let ((b2 (present-raster-block)))
        (present-raster-put32 (+ b2 (* 5 4)) #x444444)
        (present-raster-dispatch pic-pipe b2 16 8))
      (let ((b3 (present-raster-block)))
        (present-raster-put32 (+ b3 (* 5 4)) #xC200)
        (present-raster-put32 (+ b3 (* 6 4)) 1)
        (present-raster-dispatch fill-pipe b3 8 1))
      (present-raster-flush)
      (ring-check "pr10 draws->picture->draws visible barriers==1" (- *amr-barriers-visible* vis0) 1)
      (ring-check "pr10 draws->picture->draws wait barriers==1" (- *amr-barriers-wait* wait0) 1)
      ;; 1 mid-IB :visible ACQUIRE_MEM + 1 host-flush ACQUIRE_MEM at IB end = 2 (down from 3: picture->draws elided!)
      (ring-check "pr10 draws->picture->draws total acquires==2 (down from 3)" *ring-last-acquires* 2)
      (ring-check "pr10 bit-exact hash after mixed passes"
                  (present-raster-hash-rgb (present-raster-output 16 8) 16 8)
                  (cpu-pic-hash #x444444 16 8))
      (present-raster-read 0 0 8 2)
      (let ((bad 0))
        (dotimes (x 8)
          (unless (= (present-raster-get (* x 4) 4) (wrap 32 (+ #xC100 x))) (incf bad))
          (unless (= (present-raster-get (* (+ 8 x) 4) 4) (wrap 32 (+ #xC200 x))) (incf bad)))
        (ring-check "pr10 mixed pass rows bit-exact" bad 0)))
    ;; 3. With userptr imported, non-userptr IB still sends 1 handle; userptr IB sends 2 (out + userptr)
    (let ((gsm (make-array 1048576 :element-type 'u32 :initial-element 0)))
      (ring-check "pr10 import userptr ok" (present-raster-import-pages gsm) 1)
      (let ((b4 (present-raster-block)))
        (present-raster-put32 (+ b4 (* 5 4)) #x555555)
        (present-raster-dispatch pic-pipe b4 16 8))
      (present-raster-flush)
      (ring-check "pr10 submit bo-list without userptr use==1" (amdgpu-last-cs-nbos (am-device)) 1)
      (let ((at (present-raster-upload-begin 64 16)))
        (present-raster-put-pages at gsm 0 14336)
        (present-raster-upload 0 0 64 16 at))
      (present-raster-flush)
      (ring-check "pr10 submit bo-list with userptr use==2" (amdgpu-last-cs-nbos (am-device)) 2))))
(present-close)

(ring-check "total failures" *ring-fail* 0)
(when (/= *ring-fail* 0) (error "am_raster_ring: ~D checks failed" *ring-fail*))
