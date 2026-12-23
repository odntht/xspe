;;;; amraster.lisp - compute rasterizer on the raw AMD GPU host (XSPE_GPU=amdgpu): VRAM local memory, gputrack N-in-flight submission ring, 4 KiB dirty-chunk upload tracking, grvrdna pipelines, PM4 2D dispatches with ACQUIRE_MEM, readback, picture output and pipelined FNV-1a RGB hashes.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Sibling of raster.lisp (Vulkan) for XSPE_GPU=amdgpu. It opens its blocks, submits and waits through
;;;; src/core/gfx/gpucard.lisp on the card that amframe.lisp opened, and calls the driver itself only for guest memory used
;;;; in place, buffers shared with the screen, card memory that the processor writes, and copies of many words. It uses
;;;; pm4.lisp's GFX10/GFX12 compute IB builder, grvrdna.lisp's SAT-proved RDNA wave32 compute compiler,
;;;; and gputrack.lisp's shared 4 KiB page/range tracker and N-in-flight submission & fence ring.
;;;;
;;;; Bindings (matching sxgrv.lisp and grvrdna.lisp):
;;;;   0  local memory (VRAM BO, WIDTH x HEIGHT x 4 bytes, linear row stride *SX-MEM-W*)
;;;;   1  parameter block (GTT upload ring BO, offset passed in kernarg param 0; words 0..6 in params 1..7)
;;;;   2  picture output (GTT BO, slot slice at GT-SLOT-PIC-OFF, linear 32-bit pixels in the screen's byte order
;;;;      (*AMR-OUT-BGRX*: B G R X for a window that takes XR24, else R G B X), row stride :W)
;;;;   3  bulk upload data (GTT upload ring BO at block-offset + 1024)
;;;;
;;;; Buffer layout (allocated on PRESENT-RASTER-MEMORY alongside amframe's BOs 0..4, within +AMDGPU-MAX-BOS+ = 16):
;;;;   ib         GTT coherent mapped  single IB byte-ring BO (bufplan-ring-size, 256 B aligned submissions; BOs 14 -> 12)
;;;;   shaders    GTT exec mapped      (*AMR-SHADER-BYTES*, 2 MiB)       built-in rect-copy kernels + grvrdna pipelines
;;;;   kernargs   GTT coherent mapped  byte-ring BO (bufplan-ring-size)  128-byte kernargs per dispatch
;;;;   mem        VRAM                 WIDTH * HEIGHT * 4                rasterizer local memory (binding 0)
;;;;   upload     GTT coherent mapped  byte-ring BO (bufplan-ring-size)  params, bulk data, small uploads
;;;;   out        GTT coherent mapped  N disjoint frame slices (1..3)    linear picture, the screen's order
;;;;   readback   GTT coherent mapped  min(*AMR-READBACK-BYTES*, packed) GTT staging target for PRESENT-RASTER-READ
;;;;   userptr    GTT imported host    4 MiB (+4 KiB unaligned) gsm-mem  in-place zero-copy page upload/readback (when imported)
;;;;
;;;; Synchronization & N-in-flight pipelining (gputrack.lisp, N = 1..3):
;;;;   - Between dispatches in a slot: CS_PARTIAL_FLUSH + PKT3_ACQUIRE_MEM (+GCR-GL0-GL1-INV+).
;;;;   - After uploading new shader code: next dispatch includes GLI_INV (+GCR-ALL-INV+).
;;;;   - End of frame (PRESENT-FRAME-END) and mid-frame early flushes (when IB/kernarg/upload room or the
;;;;     per-submit dispatch/work cap is reached) submit asynchronously without calling WAIT_CS,
;;;;     rotating across N disjoint IB/kernarg/upload/output ring slices. GPUTRACK-SLOT-ACQUIRE waits ONLY on the
;;;;     oldest in-flight fence when all N slots are busy, retiring deferred RGB picture hashes and screen shows in
;;;;     strict FIFO frame order.
;;;;   - Explicit CPU readbacks (PRESENT-RASTER-READ, PRESENT-RASTER-HASH-RGB, PRESENT-RASTER-FLUSH,
;;;;     PRESENT-RASTER-HASHES-SETTLE) append +GCR-GL2-WB-INV+ and sync via GPUTRACK-SYNC-RANGE / GPUTRACK-WAIT-ALL.
;;;;
;;;; The picture's way to the screen is not written by hand: the out slice's facts (where it is, who writes it, the
;;;; layouts the shader and the screen take, the run's classes) are declared below, and core's zero-copy solver
;;;; (src/core/bufplan.lisp) derives it. Its plan, in every class: the shader writes the screen's own byte order,
;;;; the screen takes the slice by one copy into the window's picture memory with no swap (:shm), the frame hash
;;;; is made by that copy's read (:fused) when the run asks for hashes, and the picture array (*AM-PIC*) is not
;;;; used. BUFPLAN-CASE keeps only that branch of the code below.

(in-package :present)

(defconstant +put-span-words+ 262144 "maximum u32 span words copied in one call (matching hosts.lisp)")
(defconstant +amr-param-bytes+ 512 "parameter block alignment & size (matching raster.lisp)")
(defconstant +amr-kernarg-stride+ 128 "per-dispatch kernarg block stride (64-byte bindings + 32-byte params + pad)")
(defconstant +amr-max-pipes+ 64 "maximum compiled grvrdna compute pipelines")
(defconstant +amr-float-mode+ #xF0 "COMPUTE_PGM_RSRC1 FLOAT_MODE: RNE, f32 & f64 denormals preserved")
(defconstant +amr-ib-reserve+ 256 "IB dwords reserved for final flush, acquire, and padding")

;;; ---- the picture's flow, copies, imports and byte rings, as facts (src/core/bufplan.lisp) ----------
;;; The out slice is in cached host memory (GTT), written by the GPU, a ring of up to 3 frame slices. The picture
;;; shader writes either byte order at the same price (*SX-OUT-BGRX*). The screen takes the slice by import of a
;;; dma-buf (not written yet: refused) or by a copy into the window's SHM picture memory, which takes XR24 (B G R X)
;;; as it is and XB24 through a swap. With frame hashes the CPU hashes the picture, in place or folded into the
;;; copy's read. gsm-mem (4 MiB) is imported via AMDGPU_GEM_USERPTR (snooped GTT on x86, no cache ops); above the
;;; derived crossover size gs-pages-up reads and gs-pages-back writes gsm-mem in place with obligations
;;; :wait-before-cpu-write and :older-pages-only. ib, kernarg and upload are per-submission byte rings (PR 5) sized
;;; by bufplan-ring-size with a bufplan-ring-fences submit table separate from the 3 frame slices of out.

(define-buffer-host :amdgpu
  :memories ((:host-cached :where :host :cpu :cached :gpu :remote)
             (:host-wc :where :host :cpu :wc :gpu :remote)
             (:device :where :device :cpu :none :gpu :local)
             (:device-mapped :where :device :cpu :wc :gpu :local :limit 268435456 :when :vram-visible)
             (:scanout :where :device :cpu :none :gpu :local)
             (:system :where :host :cpu :cached :gpu :none)
             ;; x86 GTT is PCIe-snooped: no cache clean/inv ops needed
             (:userptr :where :host :cpu :cached :gpu :remote :from :system
                       :align 4096 :limit 4194304 :available t))
  ;; Measured on RX 6700 XT (gfx1031, PCIe 4.0 x16, 12 GiB ReBAR, DDR5):
  ;;   CPU seq write: system 8000, host-cached 17300 (58.0 GB/s), host-wc 37600 (26.6 GB/s),
  ;;     device-mapped 44000 fs/B (22.7 GB/s); CPU memcpy read: system 8000, host-cached 8100 fs/B;
  ;;   GPU read: host-cached 35500 (28.2 GB/s), host-wc 35200 (28.4 GB/s), device-mapped 1800 fs/B (564 GB/s);
  ;;   GPU write to host-cached/userptr: 43300 fs/B (23.1 GB/s); FFI 5 ns; USERPTR dispatch delta 500 ns.
  :rates (((:cpu :read :cached) 8100) ((:cpu :write :cached) 8000) ((:cpu :swap) 8000) ((:cpu :hash) 400000)
          ((:cpu :read :system) 8000) ((:cpu :read :host-cached) 8100) ((:cpu :write :system) 8000)
          ((:cpu :write :host-cached) 17300) ((:cpu :write :host-wc) 37600) ((:cpu :write :device-mapped) 44000)
          ((:call :ffi) 5000000) ((:inline :write) nil)
          ((:gpu :read :host-cached) 35500) ((:gpu :read :host-wc) 35200) ((:gpu :read :device-mapped) 1800)
          ((:gpu :write :host-cached) 43300)
          ((:gpu :read :userptr) 35500) ((:gpu :write :userptr) 43300)
          ((:gpu :dispatch) 500000000) ((:window :import) 1000000000)
          ((:display :fetch :linear) 2) ((:display :fetch :tiled) 1)
          ((:gpu :readback) 43300) ((:gpu :detile) 4000)
          ((:submit :handle) 150000000))
  ;; the compute ring cannot use the CP's DMA (it stalls there): the copy engine is the host's, not usable
  :engines ((:cpu-copy) (:gpu-compute) (:gpu-copy :available nil) (:inline-write :max-bytes 1024))
  :classes (:window-dmabuf :frame-hashes :scanout-buffers :vram-visible)
  :barrier-today :visible
  :always-valid t
  :submits 8
  :in-flight 3)
(define-buffer :amdgpu out :memory :host-cached :writer :gpu :ring 3 :exported t
  :layouts (((:xr24 :linear)) ((:xb24 :linear)) ((:xr24 :amd-tiled) :available nil)))
(define-buffer :amdgpu shaders :memory :host-cached :writer :cpu :ring 1)
(define-buffer :amdgpu am-pic :memory :system :writer :cpu :ring 1 :layouts (((:xb24 :linear))))
(define-buffer :amdgpu gsm-mem :memory :system :writer :cpu :ring 1
  :size 4194304 :align 4096 :truth (:two-owners gs-newer))
(define-buffer :amdgpu gsm-userptr :memory :userptr :writer :cpu :ring 1
  :size 4194304 :align 4096)
(define-buffer :amdgpu gv-buf :memory :system :writer :cpu :ring 1 :writes :seq)
(define-buffer :amdgpu gv-xrec :memory :system :writer :cpu :ring 1 :writes :seq)
(define-buffer :amdgpu gv-xrow :memory :system :writer :cpu :ring 1 :writes :seq)
(define-buffer :amdgpu gv-recs :memory :system :writer :cpu :ring 1 :writes :seq)
(define-buffer :amdgpu gv-states :memory :system :writer :cpu :ring 1 :writes :seq)
;; Per-submission byte rings (peaks from gputrack-predict-budget for 4 MiB GS, 8 flushes/frame max)
(define-buffer :amdgpu ib :memory :host-cached :writer :cpu :ring 3
  :lifetime :submit :peak 262144 :flushes 8 :granule 256 :bytes-available t)
(define-buffer :amdgpu kernarg :memory :host-cached :writer :cpu :ring 3
  :lifetime :submit :peak 65536 :flushes 8 :granule 256 :bytes-available t)
(define-buffer :amdgpu upload :memory (:any-of :host-cached :host-wc :device-mapped) :writer :cpu :ring 3
  :writes :seq :bytes 2097152 :size 6291456
  :lifetime :submit :peak 2097152 :flushes 8 :granule 4096 :bytes-available t
  :access (((:cpu :write :mem) :bytes 1) ((:gpu :read :mem) :bytes 1))
  :cpu-reads ((:param-words :kind :value :bytes 28 :count 1000
                            :terms (((:cpu :read :mem) :bytes 1) ((:call :ffi) :words 1))
                            :shadow (((:cpu :write :system) :bytes 1))
                            :inline (((:inline :write) :bytes 1)))
              (:tail-word :kind :value :bytes 8
                          :terms (((:cpu :read :mem) :bytes 1) ((:call :ffi) :n 1))
                          :shadow (((:cpu :write :system) :bytes 1)))
              (:row-hash :kind :check :bytes 524288 :hit 0
                         :terms (((:cpu :read :mem) :bytes 1) ((:call :ffi) :words 1) ((:cpu :hash) :bytes 1))
                         :saves (((:gpu :read :mem) :bytes 1) ((:gpu :dispatch) :n 1)))))
(define-buffer :amdgpu recs :memory (:any-of :host-cached :host-wc :device-mapped) :writer :cpu :ring 3
  :writes :seq :bytes 2228224 :size 4194304
  :access (((:cpu :write :mem) :bytes 1) ((:gpu :read :mem) :bytes 64)))
(define-buffer :amdgpu readback :memory :host-cached :writer :gpu :ring 1)
(define-buffer :amdgpu mem :memory :device :writer :gpu :ring 1)
;; amframe's fill path: declared so bufplan-unread-buffers elides their allocation when unread
(define-buffer :amdgpu fill-target :memory :device :writer :gpu :ring 1)
(define-buffer :amdgpu fill-out :memory :host-cached :writer :gpu :ring 1)
(define-buffer-flow :amdgpu gs-picture :from out :bytes 1146880
  :consumers ((:screen
               :options ((:scanout-tiled :via :target :memory :scanout :when :scanout-buffers :hold 1
                                         :layouts ((:xr24 :amd-tiled)) :terms (((:display :fetch :tiled) :bytes 1)))
                         (:scanout-linear :via :target :memory :scanout :when :scanout-buffers :hold 1
                                          :layouts ((:xr24 :linear)) :terms (((:display :fetch :linear) :bytes 1)))
                         (:dmabuf :via :import :layouts ((:xr24 :linear) (:xb24 :linear))
                                  :terms (((:window :import) :n 1) ((:display :fetch :linear) :bytes 1))
                                  :hold 1 :when :window-dmabuf :available t)
                         (:shm :via :copy :layouts ((:xr24 :linear))
                               :convert (((:xb24 :linear) ((:cpu :swap) :bytes 1)))
                               :terms (((:cpu :read :cached) :bytes 1) ((:cpu :write :cached) :bytes 1)
                                       ((:call :ffi) :n 1) ((:display :fetch :linear) :bytes 1))
                               :reads-source t)))
              (:hash :when :frame-hashes
               :options ((:in-place :via :in-place :layouts ((:xr24 :linear) (:xb24 :linear))
                                    :terms (((:cpu :read :cached) :bytes 1) ((:cpu :hash) :bytes 1) ((:call :ffi) :n 1))
                                    :reads-source t)
                         (:readback :via :copy
                                    :convert (((:xr24 :amd-tiled) ((:gpu :detile) :bytes 1)))
                                    :terms (((:gpu :readback) :bytes 1) ((:cpu :read :cached) :bytes 1)
                                            ((:cpu :hash) :bytes 1))))))
  :today ((:out-to-am-pic ((:cpu :read :cached) :bytes 1) ((:call :ffi) :words 1) ((:cpu :write :cached) :bytes 1))
          (:am-pic-to-screen ((:cpu :read :cached) :bytes 1) ((:call :ffi) :words 1) ((:cpu :write :cached) :bytes 1)
                             ((:cpu :swap) :bytes 1) ((:display :fetch :linear) :bytes 1))
          (:hash :when :frame-hashes ((:cpu :read :cached) :bytes 1) ((:call :ffi) :words 1) ((:cpu :hash) :bytes 1)))
  :intermediates (am-pic))
(define-buffer-copy :amdgpu gs-pages-up :from gsm-mem :to upload :bytes (8192 4194304)
  :options ((:word :engine :cpu-copy
                   :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1)
                           ((:gpu :read :dst) :bytes 1) ((:call :ffi) :words 1)))
            (:span :engine :cpu-copy :available t
                   :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1)
                           ((:gpu :read :dst) :bytes 1) ((:call :ffi) :n 1)))
            (:in-place :engine :gpu-compute :import :src
                       :terms (((:gpu :read :src) :bytes 1) ((:gpu :dispatch) :n 1))))
  :today :span)
(define-buffer-copy :amdgpu gs-rows-up :from upload :to mem :bytes (4096 4194304)
  :options ((:rect :engine :gpu-compute :terms (((:gpu :read :src) :bytes 1) ((:gpu :dispatch) :n 1)))
            (:dma :engine :gpu-copy :terms (((:gpu :copy :src) :bytes 1)))
            (:inline :engine :inline-write :terms (((:inline :write) :bytes 1))))
  :today :rect)
(define-buffer-copy :amdgpu gs-pages-back :from readback :to gsm-mem :bytes (8192 4194304)
  :options ((:word :engine :cpu-copy
                   :terms (((:gpu :write :src) :bytes 1) ((:cpu :read :src) :bytes 1)
                           ((:cpu :write :dst) :bytes 1) ((:call :ffi) :words 1)))
            (:span :engine :cpu-copy :available t
                   :terms (((:gpu :write :src) :bytes 1) ((:cpu :read :src) :bytes 1)
                           ((:cpu :write :dst) :bytes 1) ((:call :ffi) :n 1)))
            (:in-place :engine :gpu-compute :import :dst
                       :terms (((:gpu :write :dst) :bytes 1) ((:gpu :dispatch) :n 1))))
  :today :span)
;; PR 6: written-in-place transfer queue and batch records/states
(define-buffer-copy :amdgpu gs-queue-up :from gv-buf :to upload :bytes (8 2097152)
  :options ((:span :engine :cpu-copy
                   :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1) ((:call :ffi) :n 1)))
            (:in-place :engine :cpu-copy :write-in-place t :terms (((:cpu :write :dst) :bytes 1))))
  :today :span)
(define-buffer-copy :amdgpu gs-xrec-up :from gv-xrec :to upload :bytes (64 262144)
  :options ((:span :engine :cpu-copy
                   :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1) ((:call :ffi) :n 1)))
            (:in-place :engine :cpu-copy :write-in-place t :terms (((:cpu :write :dst) :bytes 1))))
  :today :span)
(define-buffer-copy :amdgpu gs-xrow-up :from gv-xrow :to upload :bytes (4 262144)
  :options ((:span :engine :cpu-copy
                   :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1) ((:call :ffi) :n 1)))
            (:in-place :engine :cpu-copy :write-in-place t :terms (((:cpu :write :dst) :bytes 1))))
  :today :span)
(define-buffer-copy :amdgpu gs-recs-up :from gv-recs :to recs :bytes (208 2228224)
  :options ((:span :engine :cpu-copy
                   :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1) ((:call :ffi) :n 1)))
            (:in-place :engine :cpu-copy :write-in-place t :terms (((:cpu :write :dst) :bytes 1))))
  :today :span)
(define-buffer-copy :amdgpu gs-states-up :from gv-states :to recs :bytes (256 262144)
  :options ((:span :engine :cpu-copy
                   :terms (((:cpu :read :src) :bytes 1) ((:cpu :write :dst) :bytes 1) ((:call :ffi) :n 1)))
            (:in-place :engine :cpu-copy :write-in-place t :terms (((:cpu :write :dst) :bytes 1))))
  :today :span)
;; PR 10: compute passes for hazard-driven barriers (bufplan-barrier) & pass-scoped invalidation (bufplan-invalidates)
(define-buffer-pass :amdgpu rect-copy :reads (upload) :writes ((mem :region)))
(define-buffer-pass :amdgpu draws :reads (mem upload recs) :writes ((mem :region)))
(define-buffer-pass :amdgpu picture :reads (mem upload) :writes ((out :region)))
(define-buffer-pass :amdgpu pull :reads (mem) :writes (readback))
(define-buffer-pass :amdgpu hash :agent :cpu :reads (out))

;; Configurable buffer sizes, ring depth, wait timeout, and per-submit caps (tests can adjust before use)
(declaim (type u32 *amr-ib-bytes* *amr-shader-bytes* *amr-kernarg-bytes* *amr-upload-bytes*
               *amr-recs-bytes* *amr-out-bytes* *amr-readback-bytes* *amr-wait-ms* *amr-ring-slots*
               *amr-max-submit-dispatches*)
         (type u64 *amr-max-submit-work*))
(defparameter *amr-ib-bytes*       (bufplan-ring-size (:amdgpu ib))
  "compute PM4 indirect buffer ring size (derived by bufplan-ring-size)")
(defparameter *amr-shader-bytes*   #x200000  "2 MiB executable shader BO")
(defparameter *amr-kernarg-bytes*  (bufplan-ring-size (:amdgpu kernarg))
  "kernarg ring BO size (derived by bufplan-ring-size)")
(defparameter *amr-upload-bytes*   (bufplan-ring-size (:amdgpu upload))
  "upload ring BO size (derived by bufplan-ring-size)")
(defparameter *amr-recs-bytes*     #x400000  "4 MiB dedicated batch records/states BO (PR 6)")
(defparameter *amr-out-bytes*      #x1800000 "24 MiB total linear RGBA8 picture output BO (up to 3 x 1920x1080)")
(defparameter *amr-readback-bytes* #x1000000 "16 MiB GTT readback BO cap")
(defparameter *amr-wait-ms*        10000    "WAIT_CS timeout in ms (10s for 2-CU iGPUs on heavy scenes)")
(defparameter *amr-ring-slots*     0        "in-flight frame output depth (0 = gputrack budget default 2..3; 1..3 explicit)")
(defparameter *amr-max-submit-dispatches* 256
  "per-submit dispatch cap (0 = unlimited; keeps 2-CU iGPU CS well below Linux drm_sched's 10s lockup watchdog)")
(defparameter *amr-max-submit-work*       524288
  "per-submit wave32 work-unit budget (0 = unlimited; waves * (1 + bulk_bytes >> 12))")

(defmacro amr-fill-elided-p ()
  "1 when bufplan-unread-buffers names both fill-target and fill-out as unread on :amdgpu"
  (let ((unread (bufplan-unread-buffers :amdgpu)))
    (if (and (member 'fill-target unread) (member 'fill-out unread)) 1 0)))

(defun am-fill-needed-p ()
  "override amframe.lisp: elide fill-target and fill-out at open when bufplan-unread-buffers says nothing reads them"
  (if (= (amr-fill-elided-p) 1) 0 1))

(defmacro amr-not-written (what)
  "a way the plan may choose whose mechanism is not written: the build that expands it stops, with WHAT named"
  (error "amraster: ~A is not written (declare it :available nil until it is)" what))

;;; ---- build-time built-in 2D wave32 rectangle copy kernels (upload & readback) --------------------
;;; Kernarg ABI (48 bytes):
;;;   [0..7]   src_va (u64)        [8..15]  dst_va (u64)
;;;   [16]     dst_x  (u32)        [20]     dst_y  (u32)
;;;   [24]     src_x  (u32)        [28]     src_y  (u32)
;;;   [32]     w      (u32)        [36]     src_stride (u32)
;;;   [40]     dst_stride (u32)    [44]     0
;;; Dispatched as 2D wave32: local_x = 32, gx = ceil(w / 32), gy = h. VGPRs: v0..v4 (5).

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun amr-enc3 (name &rest fields)
    (multiple-value-bind (w n) (apply #'rdna-encode-vop3 name fields)
      (loop for i below n collect (ldb (byte 32 (* 32 i)) w))))

  (defun amr-rect-copy-kernel (src-bits dst-bits)
    (let* ((src-shift (if (= src-bits 16) 1 2))
           (dst-shift (if (= dst-bits 16) 1 2))
           (gfx (rdna-gfx))
           (gfx12 (>= gfx 12))
           (gfx11 (= gfx 11))
           (gfx9 (< gfx 10))
           (load-op (if (>= gfx 11)
                        (if (= src-bits 16) 'isa.rdna::global_load_u16 'isa.rdna::global_load_b32)
                        (if (= src-bits 16) 'isa.rdna::global_load_ushort 'isa.rdna::global_load_dword)))
           (store-op (if (>= gfx 11)
                         (if (= dst-bits 16) 'isa.rdna::global_store_b16 'isa.rdna::global_store_b32)
                         (if (= dst-bits 16) 'isa.rdna::global_store_short 'isa.rdna::global_store_dword)))
           (sadd-op (if gfx12 'isa.rdna::s_add_co_u32 'isa.rdna::s_add_u32))
           (vadd-op (if gfx9 'isa.rdna::v_add_u32 'isa.rdna::v_add_nc_u32))
           (r-sy (if gfx9 22 19))
           (r-dy (if gfx9 23 20))
           (head (append
                  (cond
                    (gfx12
                     (append (am-enc 'isa.rdna::s_load_b128 :sdata 4 :sbase 0 :ioffset 0 :soffset +src-null+)
                             (am-enc 'isa.rdna::s_load_b256 :sdata 8 :sbase 0 :ioffset 16 :soffset +src-null+)
                             (am-enc 'isa.rdna::s_wait_kmcnt :simm16 0)))
                    (gfx11
                     (append (am-enc 'isa.rdna::s_load_b128 :sdata 4 :sbase 0 :offset 0 :soffset +src-null+)
                             (am-enc 'isa.rdna::s_load_b256 :sdata 8 :sbase 0 :offset 16 :soffset +src-null+)
                             (am-enc 'isa.rdna::s_waitcnt :simm16 #xFC07)))
                    (gfx9
                     (append (am-enc 'isa.rdna::s_load_dwordx4 :sdata 4 :sbase 0 :offset 0 :imm 1)
                             (am-enc 'isa.rdna::s_load_dwordx8 :sdata 8 :sbase 0 :offset 16 :imm 1)
                             (am-enc 'isa.rdna::s_waitcnt :simm16 #xC07F)))
                    (t
                     (append (am-enc 'isa.rdna::s_load_dwordx4 :sdata 4 :sbase 0 :offset 0 :soffset +src-null+)
                             (am-enc 'isa.rdna::s_load_dwordx8 :sdata 8 :sbase 0 :offset 16 :soffset +src-null+)
                             (am-enc 'isa.rdna::s_waitcnt :simm16 #xC07F))))
                  (am-enc 'isa.rdna::s_lshl_b32 :sdst 16 :ssrc0 2 :ssrc1 (rdna-inline-operand 5))
                  (am-enc vadd-op :vdst 1 :src0 16 :vsrc1 0)
                  (if gfx9
                      (append (amr-enc3 'isa.rdna::v_cmp_lt_u32 :vdst 18 :src0 (rdna-vgpr-operand 1) :src1 12)
                              (am-enc 'isa.rdna::s_and_saveexec_b64 :sdst 20 :ssrc0 18))
                      (append (amr-enc3 'isa.rdna::v_cmp_lt_u32 :vdst 17 :src0 (rdna-vgpr-operand 1) :src1 12)
                              (am-enc 'isa.rdna::s_and_saveexec_b32 :sdst 18 :ssrc0 17)))))
           (body (append
                  (am-enc sadd-op :sdst r-sy :ssrc0 11 :ssrc1 3)
                  (am-enc 'isa.rdna::s_mul_i32 :sdst r-sy :ssrc0 r-sy :ssrc1 13)
                  (am-enc sadd-op :sdst r-sy :ssrc0 r-sy :ssrc1 10)
                  (am-enc vadd-op :vdst 2 :src0 r-sy :vsrc1 1)
                  (am-enc 'isa.rdna::v_lshlrev_b32 :vdst 2 :src0 (rdna-inline-operand src-shift) :vsrc1 2)
                  (am-enc sadd-op :sdst r-dy :ssrc0 9 :ssrc1 3)
                  (am-enc 'isa.rdna::s_mul_i32 :sdst r-dy :ssrc0 r-dy :ssrc1 14)
                  (am-enc sadd-op :sdst r-dy :ssrc0 r-dy :ssrc1 8)
                  (am-enc vadd-op :vdst 3 :src0 r-dy :vsrc1 1)
                  (am-enc 'isa.rdna::v_lshlrev_b32 :vdst 3 :src0 (rdna-inline-operand dst-shift) :vsrc1 3)
                  (cond
                    (gfx12
                     (append (am-enc load-op :vdst 4 :vaddr 2 :saddr 4 :ioffset 0)
                             (am-enc 'isa.rdna::s_wait_loadcnt :simm16 0)
                             (am-enc store-op :vaddr 3 :vsrc 4 :saddr 6 :ioffset 0)
                             (am-enc 'isa.rdna::s_wait_storecnt :simm16 0)))
                    (gfx9
                     (append (am-enc load-op :vdst 4 :addr 2 :saddr 4 :offset 0)
                             (am-enc 'isa.rdna::s_waitcnt :simm16 #x0F70)
                             (am-enc store-op :addr 3 :data 4 :saddr 6 :offset 0)
                             (am-enc 'isa.rdna::s_waitcnt :simm16 #x0F70)))
                    (t
                     (append (am-enc load-op :vdst 4 :addr 2 :saddr 4 :offset 0)
                             (am-enc 'isa.rdna::s_waitcnt :simm16 (if gfx11 #x03F7 #x3F70))
                             (am-enc store-op :addr 3 :data 4 :saddr 6 :offset 0)
                             (am-enc 'isa.rdna::s_waitcnt_vscnt :sdst +src-null+ :simm16 0))))))
           (br (am-enc 'isa.rdna::s_cbranch_execz :simm16 (length body)))
           (tail (am-enc 'isa.rdna::s_endpgm)))
      (append head br body tail)))
  (defun amr-copy32-kernel () (amr-rect-copy-kernel 32 32))
  (defun amr-copy16-kernel () (amr-rect-copy-kernel 16 32))
  (defun amr-copy16r-kernel () (amr-rect-copy-kernel 32 16)))

(am-kernel-def *amr-copy32* amr-copy32-len amr-copy32-kernel)
(am-kernel-def *amr-copy16* amr-copy16-len amr-copy16-kernel)
(am-kernel-def *amr-copy16r* amr-copy16r-len amr-copy16r-kernel)
(defconstant +amr-copy32-off+  0   "32-bit -> 32-bit rect-copy kernel byte offset in shaders BO")
(defconstant +amr-copy16-off+  256 "16-bit -> 32-bit upload rect-copy kernel byte offset in shaders BO")
(defconstant +amr-copy16r-off+ 512 "32-bit -> 16-bit readback rect-copy kernel byte offset in shaders BO")
(defconstant +amr-copy-vgprs+ 5   "VGPR count of rect-copy kernels (v0..v4)")

;;; ---- run-time state (Data-Oriented, zero dynamic allocation) -------------------------------------

(declaim (type u8 *amr-open* *amr-icache-dirty* *amr-gpu-wrote-vram* *amr-ib-open* *amr-up-in-place*
               *amr-ib-uses-userptr* *amr-last-pass*)
         (type s32 *amr-out-dmabuf-fd*)
         (type u32 *amr-bo-ib* *amr-bo-sh* *amr-bo-ka* *amr-bo-mem* *amr-bo-up* *amr-bo-recs* *amr-bo-out* *amr-bo-rb*
               *amr-bo-userptr*)
         (type (simple-array u32 (3)) *amr-bo-ibs* *amr-scanout-bo*)
         (type (simple-array s32 (3)) *amr-scanout-fd*)
         (type u64 *amr-seq*)
         (type (simple-array u64 (3)) *amr-slot-seq* *amr-slot-show-fence* *amr-recs-slot-fence*)
         (type (simple-array u64 (64)) *amr-sub-seq*)
         (type (simple-array u64 (512)) *amr-page-up-fence*)
         (type (simple-array u8 (3)) *amr-slot-hash-set* *amr-slot-show-pending* *amr-slot-scanout*)
         (type (simple-array u32 (3)) *amr-slot-show-w* *amr-slot-show-h* *amr-dmabuf-w* *amr-dmabuf-h*
               *amr-scanout-off* *amr-scanout-w* *amr-scanout-h*)
         (type (simple-array u32 (7)) *amr-param-shadow*)
         (type (simple-array u8 (64)) *amr-pipe-pass*)
         (type u32 *amr-mem-w* *amr-mem-h* *amr-mem-bits* *amr-mem-bytes* *amr-rb-bytes*
               *amr-ib-slot-bytes* *amr-ka-slot-bytes* *amr-up-slot-bytes* *amr-pic-slot-bytes*
               *amr-ib-total* *amr-ka-total* *amr-up-total* *amr-recs-total* *amr-out-total*
               *amr-recs-slot-bytes* *amr-recs-a-size* *amr-recs-a-pos* *amr-recs-b-pos*
               *amr-recs-a-end* *amr-recs-b-end* *amr-recs-cur-slot*
               *amr-ib-cur-off* *amr-slot* *amr-last-out-off* *amr-track-hi*
               *amr-sh-next* *amr-ka-pos* *amr-up-pos* *amr-pending* *amr-npipes*
               *amr-out-w* *amr-out-h* *amr-last-block-at* *amr-last-block-bytes* *amr-out-bgrx*
               *amr-up-in-place-at* *amr-last-up-begin-at*
               *amr-barriers-visible* *amr-barriers-wait* *amr-barriers-elided* *amr-barriers-host*)
         (type u64 *amr-dispatches* *amr-submits* *amr-early* *amr-uploads* *amr-reads* *amr-outputs*
               *amr-gpu-write-fence* *amr-slot-work* *amr-fused* *amr-rb-fence* *amr-cur-out-va*
               *amr-userptr-host* *amr-userptr-va* *amr-up-in-place-va* *amr-up-in-place-bytes*
               *amr-last-up-begin-head*)
         (type (simple-array u64 (64)) *amr-pipe-va*)
         (type (simple-array u32 (64)) *amr-pipe-ndw* *amr-pipe-vgprs* *amr-pipe-sgprs*)
         (type rdna-ib *amr-ib*)
         (type gputrack:gputrack-budget *amr-budget*))

(defparameter *amr-open* 0)
(defparameter *amr-icache-dirty* 0)
(defparameter *amr-gpu-wrote-vram* 0)
(defparameter *amr-ib-open* 0)
(defparameter *amr-up-in-place* 0)
(defparameter *amr-ib-uses-userptr* 0 "1 when the open IB references *amr-bo-userptr* (omit from BO_HANDLES otherwise)")
(defparameter *amr-last-pass* 0 "PR 10 last pass in open IB: 0 :none, 1 rect-copy, 2 draws, 3 picture, 4 pull")
(defparameter *amr-barriers-visible* 0 "PR 10 CS_PARTIAL_FLUSH + ACQUIRE_MEM (:visible) barriers emitted")
(defparameter *amr-barriers-wait* 0 "PR 10 CS_PARTIAL_FLUSH-only (:wait) barriers emitted (no ACQUIRE_MEM)")
(defparameter *amr-barriers-elided* 0 "PR 10 redundant barriers elided by bufplan-barrier")
(defparameter *amr-barriers-host* 0 "PR 10 GL2 writeback (:host) barriers emitted")
(defvar *amr-pipe-pass* (make-array 64 :element-type 'u8 :initial-element 2)
  "PR 10 pass kind per pipeline: 2 draws (writes mem), 3 picture (writes out only)")
(defparameter *amr-bo-ib*  0)
(defparameter *amr-bo-sh*  0)
(defparameter *amr-bo-ka*  0)
(defparameter *amr-bo-mem* 0)
(defparameter *amr-bo-up*  0)
(defparameter *amr-bo-recs* 0)
(defparameter *amr-bo-out* 0)
(defparameter *amr-bo-rb*  0)
(defparameter *amr-bo-userptr* 0)
(defparameter *amr-out-dmabuf-fd* -1)
(defparameter *amr-seq* 0 "the value that ends the last submission, or 0")
(defvar *amr-bo-ibs*           (make-array 3 :element-type 'u32 :initial-element 0))
(defvar *amr-scanout-bo*       (make-array 3 :element-type 'u32 :initial-element 0))
(defvar *amr-scanout-fd*       (make-array 3 :element-type 's32 :initial-element -1))
(defvar *amr-slot-seq*         (make-array 3 :element-type 'u64 :initial-element 0))
(defvar *amr-recs-slot-fence*  (make-array 3 :element-type 'u64 :initial-element 0))
(defvar *amr-sub-seq*          (make-array 64 :element-type 'u64 :initial-element 0)
  "amdgpu kernel CS sequence number per byte-ring submit-table entry")
(defvar *amr-page-up-fence*    (make-array 512 :element-type 'u64 :initial-element 0)
  "last submission fence that read each 8 KiB GS page of imported gsm-mem via USERPTR")
(defvar *amr-slot-show-fence*  (make-array 3 :element-type 'u64 :initial-element 0))
(defvar *amr-slot-hash-set*    (make-array 3 :element-type 'u8  :initial-element 0))
(defvar *amr-slot-show-pending* (make-array 3 :element-type 'u8 :initial-element 0))
(defvar *amr-slot-scanout*     (make-array 3 :element-type 'u8  :initial-element 0))
(defvar *amr-slot-show-w*      (make-array 3 :element-type 'u32 :initial-element 0))
(defvar *amr-slot-show-h*      (make-array 3 :element-type 'u32 :initial-element 0))
(defvar *amr-dmabuf-w*         (make-array 3 :element-type 'u32 :initial-element 0))
(defvar *amr-dmabuf-h*         (make-array 3 :element-type 'u32 :initial-element 0))
(defvar *amr-scanout-off*      (make-array 3 :element-type 'u32 :initial-element 0))
(defvar *amr-scanout-w*        (make-array 3 :element-type 'u32 :initial-element 0))
(defvar *amr-scanout-h*        (make-array 3 :element-type 'u32 :initial-element 0))
(defvar *amr-param-shadow*     (make-array 7 :element-type 'u32 :initial-element 0)
  "CPU-side shadow of the current parameter block's first 7 u32 words (writer-writes-shadow)")
(bufplan-read-case (:amdgpu upload :row-hash)
  (:in-place
   (declaim (type (simple-array u64 (4096)) *amr-chunk-hashes*))
   (defvar *amr-chunk-hashes* (make-array 4096 :element-type 'u64 :initial-element 0)))
  (:drop nil))
(defparameter *amr-mem-w* 0)
(defparameter *amr-mem-h* 0)
(defparameter *amr-mem-bits* 32)
(defparameter *amr-mem-bytes* 0)
(defparameter *amr-rb-bytes* 0)
(defparameter *amr-ib-slot-bytes* 0)
(defparameter *amr-ka-slot-bytes* 0)
(defparameter *amr-up-slot-bytes* 0)
(defparameter *amr-pic-slot-bytes* 0)
(defparameter *amr-ib-total* 0)
(defparameter *amr-ka-total* 0)
(defparameter *amr-up-total* 0)
(defparameter *amr-recs-total* 0)
(defparameter *amr-recs-slot-bytes* 0)
(defparameter *amr-recs-a-size* 0)
(defparameter *amr-recs-a-pos* 0)
(defparameter *amr-recs-b-pos* 0)
(defparameter *amr-recs-a-end* 0)
(defparameter *amr-recs-b-end* 0)
(defparameter *amr-recs-cur-slot* 0)
(defparameter *amr-out-total* 0)
(defparameter *amr-cur-out-va* 0)
(defparameter *amr-ib-cur-off* 0)
(defparameter *amr-slot* 0)
(defparameter *amr-last-out-off* 0)
(defparameter *amr-track-hi* 0)
(defparameter *amr-sh-next* 0)
(defparameter *amr-ka-pos* 0)
(defparameter *amr-up-pos* 0)
(defparameter *amr-pending* 0)
(defparameter *amr-npipes* 0)
(defparameter *amr-out-w* 0)
(defparameter *amr-out-h* 0)
(defparameter *amr-last-block-at* #xFFFFFFFF)
(defparameter *amr-last-block-bytes* 0)
(defparameter *amr-out-bgrx* 0 "the out slice's byte order, the screen's at open: 1 B G R X (XR24), 0 R G B X (XB24)")
(defparameter *amr-up-in-place-at* #xFFFFFFFF)
(defparameter *amr-last-up-begin-at* #xFFFFFFFF)
(defparameter *amr-dispatches* 0)
(defparameter *amr-submits* 0)
(defparameter *amr-early* 0)
(defparameter *amr-uploads* 0)
(defparameter *amr-reads* 0)
(defparameter *amr-outputs* 0)
(defparameter *amr-fused* 0 "frame hashes made by the show's copy, with no read of their own")
(defparameter *amr-gpu-write-fence* 0)
(defparameter *amr-rb-fence* 0 "last readback submission's writer fence")
(defparameter *amr-userptr-host* 0 "host VA of imported 4 MiB gsm-mem array")
(defparameter *amr-userptr-va* 0 "GPU VA of imported gsm-mem[0] (bo-va + page offset)")
(defparameter *amr-up-in-place-va* 0 "GPU VA of pending in-place page upload source")
(defparameter *amr-up-in-place-bytes* 0)
(defparameter *amr-last-up-begin-head* 0)
(defparameter *amr-slot-work* 0)
(declaim (type u64 *amr-slot-up-bytes*) (type u8 *amr-slot-up-only*))
(defparameter *amr-slot-up-bytes* 0 "gs-rows-up bytes recorded in the active slot not yet counted or sampled")
(defparameter *amr-slot-up-only* 1 "1 while the active slot holds only gs-rows-up rect copies (eligible for sync sample)")
(defvar *amr-pipe-va*    (make-array 64 :element-type 'u64 :initial-element 0))
(defvar *amr-pipe-ndw*   (make-array 64 :element-type 'u32 :initial-element 0))
(defvar *amr-pipe-vgprs* (make-array 64 :element-type 'u32 :initial-element 0))
(defvar *amr-pipe-sgprs* (make-array 64 :element-type 'u32 :initial-element 0))
(defvar *amr-ib* (make-rdna-ib))
(defvar *amr-budget* (gputrack:make-gputrack-budget))

;;; ---- gputrack backend hooks (amdgpu WAIT_CS & deferred FNV-1a RGB hashing) -----------------------

(defun amr-hash-rgb-at (pic-off w h)
  "64-bit FNV-1a RGB hash of W x H pixels in *AMR-BO-OUT* at PIC-OFF (matching ps2-picture: each pixel's R G B as the
   word R << 16 | G << 8 | B, whatever byte order the shader wrote, *AMR-OUT-BGRX*), read in place in one call"
  (declare (type u32 pic-off w h))
  (when (or (= *amr-open* 0) (= *amr-bo-out* 0) (= w 0) (= h 0)
            (> (+ pic-off (* w h 4)) *amr-out-total*))
    (return-from amr-hash-rgb-at 0))
  (let* ((bytes (wrap 64 (* (wrap 64 w) (wrap 64 h) 4)))
         (t0 (host-amdgpu-now-ns))
         (h (host-amdgpu-map-to-host (amr-map *amr-bo-out*) pic-off 0 (* w h)
                                     *amr-out-bgrx* *amr-out-bgrx* 1))
         (t1 (host-amdgpu-now-ns)))
    (declare (type u64 bytes t0 h t1))
    (bufplan-sample (:amdgpu gs-picture :hash :in-place) bytes (if (>= t1 t0) (- t1 t0) 0))
    h))

(defun amr-rgba (px)
  "pixel PX of the out slice as the presenters' pixel: R in the low byte (the slice's B G R X swapped back)"
  (declare (type u32 px))
  (if (= *amr-out-bgrx* 0)
      px
      (logior (logand px #xFF00FF00) (ash (logand px #xFF) 16) (logand (ash px -16) #xFF))))

(defun gputrack:gputrack-wait-fence (fence)
  "gputrack backend hook: block via amdgpu WAIT_CS for the exact submission owning FENCE -> 1 ok, 0 fail/timeout"
  (declare (type u64 fence))
  (when (or (= *amr-open* 0) (= *am-gpu* 0))
    (return-from gputrack:gputrack-wait-fence 0))
  (let ((tr gputrack:*gputrack*)
        (kseq 0))
    (declare (type u64 kseq))
    (when (/= (gputrack:gt-ring-mode tr) 0)
      (let ((cap (gputrack:gt-sub-cap tr)))
        (declare (type u32 cap))
        (dotimes (i cap)
          (when (= (aref (gputrack:gt-sub-fence tr) i) fence)
            (setq kseq (aref *amr-sub-seq* i))
            (return)))))
    (when (= kseq 0)
      (dotimes (s gputrack:+gputrack-max-slots+)
        (when (= (aref (gputrack:gt-slot-fence tr) s) fence)
          (setq kseq (aref *amr-slot-seq* s))
          (return))))
    (when (= kseq 0)
      (setq kseq *amr-seq*))
    (when (= kseq 0)
      (return-from gputrack:gputrack-wait-fence 1))
    (let ((end (wait +am-card+ +work-compute+ kseq *amr-wait-ms*)))
      (declare (type u32 end))
      (when (= end +wait-passed+)
        (return-from gputrack:gputrack-wait-fence 1))
      (host-write-string "present: amdgpu: the rasterizer's work ")
      (if (= end +wait-late+)
          (host-write-string "has not ended in time")
          (progn (host-write-string "cannot be waited for, error ") (host-write-dec (wait-reason +am-card+))))
      (host-newline)
      0)))

(defun gputrack:gputrack-slot-hash-rgb (slot pic-off width height)
  "gputrack backend hook: the deferred FNV-1a RGB hash of retired SLOT's picture at PIC-OFF. Where the plan fuses
   the hash into the screen's copy and the slot shows this picture, the copy makes it (the older slots' pictures
   shown first, in FIFO order); else it is read in place"
  (declare (type u32 slot pic-off width height))
  (bufplan-case (:amdgpu gs-picture :hash)
    (:fused
     (if (and (= (aref *amr-slot-show-pending* slot) 1)
              (= (aref *amr-slot-show-w* slot) width) (= (aref *amr-slot-show-h* slot) height))
         (progn
           (amr-drain-shows (- (aref *amr-slot-show-fence* slot) 1))
           (amr-show-slot-picture slot 1))
         (amr-hash-rgb-at pic-off width height)))
    (:in-place (amr-hash-rgb-at pic-off width height))
    (:readback (amr-hash-rgb-at pic-off width height))
    (:inactive (amr-hash-rgb-at pic-off width height))
    (:today (amr-hash-rgb-at pic-off width height))))

;;; ---- the blocks (src/core/gfx/gpucard.lisp), and what its calls do not have yet -------------------

(defun amr-map (b)
  "block B's mapping, for the calls that move many words of an array of this program at once: the shared calls have
   none for these yet"
  (declare (type u32 b))
  (hostisa.amdgpu::block-map gpucard::*card-0* b))

(defun amr-taken (slot)
  "a buffer that was made or taken over by the driver's own calls, as a block's number, or 0"
  (declare (type s32 slot))
  (if (< slot 0) 0 (wrap 32 (+ slot 1))))

(defun amr-slot-of (b)
  "and back, for those calls"
  (declare (type u32 b))
  (sext 32 (- b 1)))

(defun amr-write64 (b offset v)
  (declare (type u32 b offset) (type u64 v))
  (block-write32 +am-card+ b offset (wrap 32 v))
  (block-write32 +am-card+ b (+ offset 4) (wrap 32 (ash v -32)))
  nil)

(defmacro amr-block (name bytes kind)
  "a block of BYTES for the plan's buffer NAME, or 0. KIND :READS, :WRITES (the processor only writes it) or :CARD. A
   buffer that leaves the program, or lies in the card's memory and is written by the processor (:MAPPED), is made by the
   driver's own call: no shared call makes such a one"
  (if (and (eq (first (core::bufplan-residency :amdgpu name)) :always-valid) (not (eq kind :mapped)))
      (ecase kind
        (:reads  `(block-open +am-card+ ,bytes +block-direct+ 1))
        (:writes `(block-open +am-card+ ,bytes +block-direct+ 0))
        (:card   `(block-open +am-card+ ,bytes +block-card+ 0)))
      `(amr-taken ,(ecase kind
                     (:reads  `(am-bo ,bytes))
                     (:writes `(am-wc-bo ,bytes))
                     (:card   `(am-vram-bo ,bytes))
                     (:mapped `(if (bufplan-always-valid (:amdgpu ,name))
                                   (am-vram-mapped-bo-av ,bytes)
                                   (am-vram-mapped-bo ,bytes)))))))

;;; ---- the picture to the screen, retired shows & slot acquisition ----------------------------------

(defun amr-out-fourcc ()
  "DRM FourCC matching *AMR-OUT-BGRX*: XR24 (B G R X) when 1, XB24 (R G B X) when 0"
  (if (= *amr-out-bgrx* 0) #x34324258 #x34325258))

(defun amr-show-shm (pic-off w h fuse)
  "copy W x H out slice at PIC-OFF into the window's SHM picture memory -> fused hash (or 0)"
  (declare (type u32 pic-off w h fuse))
  (let ((m *amr-bo-out*)
        (n (* w h))
        (hash 0)
        (t0 (host-amdgpu-now-ns)))
    (declare (type u32 m n) (type u64 hash t0))
    (let ((bytes (wrap 64 (* (wrap 64 n) 4))))
      (declare (type u64 bytes))
      (host-scr-begin w h)
      (let ((dst (host-scr-pix n)))
        (declare (type u64 dst))
        (when (= dst 0)
          (dotimes (i n)
            (host-scr-put i (amr-rgba (block-read32 +am-card+ m (+ pic-off (* i 4)))))))
        (when (or (/= dst 0) (/= fuse 0))
          (setq hash (host-amdgpu-map-to-host (amr-map m) pic-off dst n *amr-out-bgrx* (host-scr-bgrx) fuse))))
      (am-screen-show w h)
      (let ((t1 (host-amdgpu-now-ns)))
        (declare (type u64 t1))
        (bufplan-sample (:amdgpu gs-picture :screen :shm) bytes (if (>= t1 t0) (- t1 t0) 0))))
    hash))

(defun amr-show-dmabuf (s pic-off w h)
  "export *AMR-BO-OUT* as PRIME dma-buf and show slot S slice via win_dmabuf_import/show -> 1 ok, 0 fallback"
  (declare (type u32 s pic-off w h))
  (when (and (< *amr-out-dmabuf-fd* 0) (/= *amr-bo-out* 0))
    (setq *amr-out-dmabuf-fd* (amdgpu-bo-export-dmabuf (am-device) (amr-slot-of *amr-bo-out*))))
  (when (< *amr-out-dmabuf-fd* 0)
    (return-from amr-show-dmabuf 0))
  (unless (and (= (aref *amr-dmabuf-w* s) w) (= (aref *amr-dmabuf-h* s) h))
    (unless (= (host-scr-dmabuf-import s *amr-out-dmabuf-fd* w h (* w 4) pic-off (amr-out-fourcc) 0) 0)
      (return-from amr-show-dmabuf 0))
    (setf (aref *amr-dmabuf-w* s) w (aref *amr-dmabuf-h* s) h))
  (if (= (host-scr-dmabuf-show s -1) 0) 1 0))

(defun amr-show-picture (s pic-off w h want)
  "the W x H picture of slot S (out slice at PIC-OFF, or direct scanout target BO) to the screen -> with WANT 1
   its FNV-1a RGB hash, made by the copy's own read where the plan fuses :hash (else read in place), and 0 else"
  (declare (type u32 s pic-off w h want))
  (let ((hash 0) (shown 0))
    (declare (type u64 hash) (type u32 shown))
    (when (and (= *amr-open* 1) (/= *amr-bo-out* 0) (> w 0) (> h 0) (<= (+ pic-off (* w h 4)) *amr-out-total*)
               (= (present-picture w h) 1))
      (let ((m *amr-bo-out*)
            (n (* w h))
            (fuse (bufplan-case (:amdgpu gs-picture :hash)
                    (:fused want)       ; the copy's read makes the hash
                    (:in-place 0)       ; a read of its own (below)
                    (:readback 0)       ; a readback of its own (below)
                    (:inactive 0)       ; the run asks for no hashes
                    (:today 0))))
        (declare (type u32 m n fuse))
        (bufplan-case (:amdgpu gs-picture :screen)
          (:scanout-tiled (amr-not-written "AMD tiled scanout shader"))
          (:scanout-linear
           (if (= (aref *amr-slot-scanout* s) 1)
               (let ((rel (host-scr-scanout-show s -1)))
                 (declare (type s32 rel))
                 (when (>= rel 0) (host-amdgpu-close rel))
                 (bufplan-count (:amdgpu gs-picture :screen :scanout-linear) (wrap 64 (* (wrap 64 n) 4))))
               (setq hash (amr-show-shm pic-off w h fuse))))
          (:dmabuf
           (if (= (amr-show-dmabuf s pic-off w h) 1)
               (bufplan-count (:amdgpu gs-picture :screen :dmabuf) (wrap 64 (* (wrap 64 n) 4)))
               (setq hash (amr-show-shm pic-off w h fuse))))
          (:shm
           (setq hash (amr-show-shm pic-off w h fuse)))
          (:today
           ;; the slice into the picture array a word at a time, that into the screen a pixel at a time
           (let ((bytes (wrap 64 (* (wrap 64 n) 4))))
             (declare (type u64 bytes))
             (dotimes (i n)
               (present-picture-put i (amr-rgba (block-read32 +am-card+ m (+ pic-off (* i 4))))))
             (bufplan-count (:amdgpu gs-picture :today :out-to-am-pic) bytes)
             (present-show)
             (bufplan-count (:amdgpu gs-picture :today :am-pic-to-screen) bytes))))
        (setq *amr-outputs* (+ *amr-outputs* 1) shown 1)
        (when (/= fuse 0)
          (setq *amr-fused* (+ *amr-fused* 1)))
        (when (and (/= want 0) (= fuse 0))
          (setq hash (amr-hash-rgb-at pic-off w h)))))
    (when (= shown 0)
      (present-show-black)
      (when (/= want 0)
        (setq hash (amr-hash-rgb-at pic-off w h))))
    hash))

(defun amr-show-slot-picture (s want)
  "present retired slot S's finished picture (or black) to the screen and clear its pending flag -> with WANT 1
   the picture's FNV-1a RGB hash (AMR-SHOW-PICTURE), else 0"
  (declare (type u32 s want))
  (let ((kind (aref *amr-slot-show-pending* s))
        (w (aref *amr-slot-show-w* s))
        (h (aref *amr-slot-show-h* s))
        (hash 0))
    (declare (type u8 kind) (type u32 w h) (type u64 hash))
    (setf (aref *amr-slot-show-pending* s) 0
          (aref *amr-slot-show-fence* s) 0)
    (cond
      ((= kind 1)
       (setq hash (amr-show-picture s (gputrack:gputrack-slot-pic-off gputrack:*gputrack* s) w h want)))
      ((= kind 2)
       (present-show-black)))
    hash))

(defun amr-drain-shows (limit)
  "present the pending slot pictures whose show-fence is LIMIT or older and completed, in strict FIFO fence order"
  (declare (type u64 limit))
  (let ((done (min limit (gputrack:gt-completed-fence gputrack:*gputrack*))))
    (declare (type u64 done))
    (dotimes (iter gputrack:+gputrack-max-slots+)
      (declare (ignore iter))
      (let ((best #xFFFFFFFF) (best-f #xFFFFFFFFFFFFFFFF))
        (declare (type u32 best) (type u64 best-f))
        (dotimes (s gputrack:+gputrack-max-slots+)
          (when (and (/= (aref *amr-slot-show-pending* s) 0)
                     (<= (aref *amr-slot-show-fence* s) done)
                     (< (aref *amr-slot-show-fence* s) best-f))
            (setq best s best-f (aref *amr-slot-show-fence* s))))
        (if (= best #xFFFFFFFF)
            (return)
            (amr-show-slot-picture best 0)))))
  nil)

(defun amr-drain-retired-shows ()
  "present all completed slot pictures (show-fence <= completed-fence) in strict FIFO fence order"
  (amr-drain-shows (gputrack:gt-completed-fence gputrack:*gputrack*)))

(defun amr-ensure-ib ()
  "open a fresh 256-byte-aligned IB slice in the IB byte ring (waiting ONLY on wrap or full submit table) -> 1 or 0"
  (when (or (= *amr-open* 0) (= *am-gpu* 0))
    (return-from amr-ensure-ib 0))
  (when (/= *amr-ib-open* 0)
    (return-from amr-ensure-ib 1))
  (let ((off (gputrack:gputrack-ring-begin-ib gputrack:*gputrack* (* (+ 64 +amr-ib-reserve+) 4) 256)))
    (declare (type u32 off))
    (when (= off #xFFFFFFFF)
      (return-from amr-ensure-ib (am-gpu-failed)))
    (amr-drain-retired-shows)
    (rdna-ib-reset-at *amr-ib* (amr-map *amr-bo-ib*) off)
    (setq *amr-ib-cur-off* off
          *amr-ib-open* 1
          *amr-ib-uses-userptr* 0
          *amr-last-pass* 0
          *amr-pending* 0
          *amr-slot-work* 0
          *amr-slot-up-bytes* 0
          *amr-slot-up-only* 1)
    1))

(defun amr-ensure-out-slot ()
  "acquire the next frame output slice of out (1..3, waiting ONLY on oldest out slice when full) -> 1 or 0"
  (when (or (= *amr-open* 0) (= *am-gpu* 0))
    (return-from amr-ensure-out-slot 0))
  (bufplan-ring-case (:amdgpu ib)
    (:slots (amr-ensure-slot))
    (:bytes
     (let ((tr gputrack:*gputrack*))
       (when (= (gputrack:gt-slot-acquired tr) 0)
         (let ((s (gputrack:gputrack-slot-acquire tr)))
           (declare (type u32 s))
           (when (= s #xFFFFFFFF)
             (return-from amr-ensure-out-slot (am-gpu-failed)))
           (amr-drain-retired-shows)
           (setf (aref *amr-slot-hash-set* s) 0
                 (aref *amr-slot-show-pending* s) 0
                 (aref *amr-slot-show-fence* s) 0)
           (setq *amr-slot* s)))
       (amr-ensure-ib)))))

(defun amr-ensure-slot ()
  "ensure an active submission context: under :bytes opens an IB byte-ring slice (no out-slot switch);
   under :slots acquires the next gputrack ring slot -> 1 or 0"
  (when (or (= *amr-open* 0) (= *am-gpu* 0))
    (return-from amr-ensure-slot 0))
  (bufplan-ring-case (:amdgpu ib)
    (:slots
     (let ((tr gputrack:*gputrack*))
       (when (/= (gputrack:gt-slot-acquired tr) 0)
         (return-from amr-ensure-slot 1))
       (let ((s (gputrack:gputrack-slot-acquire tr)))
         (declare (type u32 s))
         (when (= s #xFFFFFFFF)
           (return-from amr-ensure-slot (am-gpu-failed)))
         (amr-drain-retired-shows)
         (setf (aref *amr-slot-hash-set* s) 0
               (aref *amr-slot-show-pending* s) 0
               (aref *amr-slot-show-fence* s) 0)
         (setq *amr-slot* s
               *amr-bo-ib* (aref *amr-bo-ibs* s))
         (rdna-ib-reset *amr-ib* (amr-map *amr-bo-ib*))
         (setq *amr-ka-pos* 0 *amr-up-pos* 0 *amr-pending* 0 *amr-last-pass* 0 *amr-slot-work* 0
               *amr-slot-up-bytes* 0 *amr-slot-up-only* 1)
         1)))
    (:bytes
     (amr-ensure-ib))))

(defun amr-wait-all ()
  "wait for every in-flight ring slot to finish in FIFO order and drain retired shows -> 1 or 0"
  (when (or (= *amr-open* 0) (= *am-gpu* 0))
    (return-from amr-wait-all 0))
  (let ((ok (gputrack:gputrack-wait-all gputrack:*gputrack*)))
    (declare (type u32 ok))
    (when (= ok 0)
      (return-from amr-wait-all (am-gpu-failed)))
    (amr-drain-retired-shows)
    1))

(defun amr-poll-complete (completed-fence)
  "non-blocking completion update through GPUTRACK-POLL-COMPLETE, draining any newly-retired shows"
  (declare (type u64 completed-fence))
  (when (= *amr-open* 1)
    (gputrack:gputrack-poll-complete gputrack:*gputrack* completed-fence)
    (amr-drain-retired-shows))
  nil)

;;; ---- BO lifecycle & budget-driven ring allocation ------------------------------------------------

(defun amr-align-up (v align)
  (declare (type u32 v align))
  (logand (+ v (- align 1)) (lognot (- align 1))))

(defun amr-slot-slice (total n-slots)
  "4 KiB-aligned per-slot slice partitioning TOTAL evenly across N-SLOTS (0 if < 4 KiB per slot)"
  (declare (type u32 total n-slots))
  (if (= n-slots 0)
      0
      (logand (floor total n-slots) #xFFFFF000)))

(defun amr-param-shadow-clear ()
  (dotimes (i 7) (setf (aref *amr-param-shadow* i) 0))
  nil)

(defun am-userptr-bo (addr size)
  "import page-aligned host memory [ADDR, ADDR+SIZE) via DRM_IOCTL_AMDGPU_GEM_USERPTR -> BO slot, or -1"
  (declare (type u64 addr size))
  (amdgpu-bo-userptr (am-device) addr size
                     (logior (amdgpu-const "AMDGPU_GEM_USERPTR_ANONONLY")
                             (amdgpu-const "AMDGPU_GEM_USERPTR_VALIDATE")
                             (amdgpu-const "AMDGPU_GEM_USERPTR_REGISTER"))
                     (logior (amdgpu-const "AMDGPU_VM_PAGE_READABLE")
                             (amdgpu-const "AMDGPU_VM_PAGE_WRITEABLE"))))

(defun amr-ensure-userptr (words)
  "import 4 MiB host page array WORDS (base + offset, page-aligned) via USERPTR when bufplan imports gsm-mem -> 1 or 0"
  (declare (type (simple-array u32 (1048576)) words))
  (if (and (= *amr-open* 1) (= *am-gpu* 1) (bufplan-imported (:amdgpu gsm-mem)))
      (let ((raw (host-amdgpu-pages-addr words)))
        (declare (type u64 raw))
        (when (= raw 0)
          (return-from amr-ensure-userptr 0))
        (when (and (/= *amr-bo-userptr* 0) (= *amr-userptr-host* raw))
          (return-from amr-ensure-userptr 1))
        (when (/= *amr-bo-userptr* 0)
          (amr-wait-all)
          (block-close +am-card+ *amr-bo-userptr*)
          (setq *amr-bo-userptr* 0 *amr-userptr-host* 0 *amr-userptr-va* 0))
        (let* ((page-off (logand raw 4095))
               (page-base (- raw page-off))
               (map-size (if (= page-off 0) 4194304 (+ 4194304 4096)))
               (bo (amr-taken (am-userptr-bo page-base map-size))))
          (declare (type u64 page-off page-base map-size) (type u32 bo))
          (when (= bo 0)
            (return-from amr-ensure-userptr 0))
          (setq *amr-bo-userptr* bo
                *amr-userptr-host* raw
                *amr-userptr-va* (+ (block-address +am-card+ bo) page-off))
          1))
      0))

(defun present-raster-import-pages (words)
  "import 4 MiB host page array WORDS (gsm-mem) via AMDGPU_GEM_USERPTR at open when bufplan selects in-place -> 1 or 0"
  (declare (type (simple-array u32 (1048576)) words))
  (amr-ensure-userptr words))

(defun present-raster-wait-pages (first n)
  "mutation rule (:wait-before-cpu-write): before CPU writes GS pages FIRST..FIRST+N-1 of imported gsm-mem,
   wait ONLY on the fence of the last in-place USERPTR upload that read those host pages (never unrelated
   later compute dispatches touching only device VRAM) -> 1 or 0"
  (declare (type u32 first n))
  (when (and (= *amr-open* 1) (= *am-gpu* 1) (> n 0)
             (bufplan-copy-obliged (:amdgpu gs-pages-up) :wait-before-cpu-write))
    (let ((tr gputrack:*gputrack*)
          (end (min 512 (+ first n)))
          (need 0))
      (declare (type u32 end) (type u64 need))
      (loop for p of-type u32 from first below end do
        (let ((pf (aref *amr-page-up-fence* p)))
          (declare (type u64 pf))
          (when (> pf need) (setq need pf))))
      (when (> need (gputrack:gt-completed-fence tr))
        ;; If the touching copy is still open in the current unsubmitted IB, submit it first so its fence is live.
        (when (and (> *amr-pending* 0) (>= need (gputrack:gt-next-fence tr)))
          (when (= (amr-submit-async 0) 0)
            (return-from present-raster-wait-pages 0)))
        (when (= (gputrack:gputrack-wait-for-fence tr need) 0)
          (am-gpu-failed)
          (return-from present-raster-wait-pages 0))
        (amr-drain-retired-shows))))
  1)

(defun amr-bo-free-all ()
  (dotimes (s gputrack:+gputrack-max-slots+)
    (let ((b (aref *amr-bo-ibs* s))
          (sb (aref *amr-scanout-bo* s)))
      (declare (type u32 b sb))
      (when (/= b 0)
        (block-close +am-card+ b)
        (setf (aref *amr-bo-ibs* s) 0))
      (when (/= sb 0)
        (block-close +am-card+ sb)
        (setf (aref *amr-scanout-bo* s) 0)))
    (setf (aref *amr-scanout-fd* s) -1
          (aref *amr-scanout-off* s) 0
          (aref *amr-scanout-w* s) 0
          (aref *amr-scanout-h* s) 0
          (aref *amr-slot-scanout* s) 0
          (aref *amr-dmabuf-w* s) 0
          (aref *amr-dmabuf-h* s) 0
          (aref *amr-recs-slot-fence* s) 0
          (aref *amr-slot-seq* s) 0
          (aref *amr-slot-hash-set* s) 0
          (aref *amr-slot-show-pending* s) 0
          (aref *amr-slot-show-fence* s) 0
          (aref *amr-slot-show-w* s) 0
          (aref *amr-slot-show-h* s) 0))
  (when (>= *amr-out-dmabuf-fd* 0)
    (host-amdgpu-close *amr-out-dmabuf-fd*)
    (setq *amr-out-dmabuf-fd* -1))
  (dotimes (i gputrack:+gputrack-max-submits+)
    (setf (aref *amr-sub-seq* i) 0))
  (dotimes (i 512)
    (setf (aref *amr-page-up-fence* i) 0))
  (when (/= *amr-bo-ib* 0)
    (block-close +am-card+ *amr-bo-ib*)
    (setq *amr-bo-ib* 0))
  (when (/= *amr-bo-sh*   0) (block-close +am-card+ *amr-bo-sh*)   (setq *amr-bo-sh*   0))
  (when (/= *amr-bo-ka*   0) (block-close +am-card+ *amr-bo-ka*)   (setq *amr-bo-ka*   0))
  (when (/= *amr-bo-mem*  0) (block-close +am-card+ *amr-bo-mem*)  (setq *amr-bo-mem*  0))
  (when (/= *amr-bo-up*   0) (block-close +am-card+ *amr-bo-up*)   (setq *amr-bo-up*   0))
  (when (/= *amr-bo-recs* 0) (block-close +am-card+ *amr-bo-recs*) (setq *amr-bo-recs* 0))
  (when (/= *amr-bo-out*  0) (block-close +am-card+ *amr-bo-out*)  (setq *amr-bo-out*  0))
  (when (/= *amr-bo-rb*   0) (block-close +am-card+ *amr-bo-rb*)   (setq *amr-bo-rb*   0))
  (when (/= *amr-bo-userptr* 0) (block-close +am-card+ *amr-bo-userptr*) (setq *amr-bo-userptr* 0))
  (gputrack:gputrack-reset gputrack:*gputrack*)
  (setq *amr-seq* 0 *amr-open* 0 *amr-ib-open* 0 *amr-ib-uses-userptr* 0 *amr-up-in-place* 0
        *amr-npipes* 0 *amr-sh-next* 0
        *amr-pending* 0 *amr-last-pass* 0 *amr-slot-work* 0
        *amr-barriers-visible* 0 *amr-barriers-wait* 0 *amr-barriers-elided* 0 *amr-barriers-host* 0
        *amr-slot-up-bytes* 0 *amr-slot-up-only* 1
        *amr-last-block-at* #xFFFFFFFF *amr-last-block-bytes* 0
        *amr-up-in-place-at* #xFFFFFFFF *amr-up-in-place-va* 0 *amr-up-in-place-bytes* 0
        *amr-last-up-begin-at* #xFFFFFFFF *amr-last-up-begin-head* 0
        *amr-userptr-host* 0 *amr-userptr-va* 0 *amr-cur-out-va* 0
        *amr-gpu-wrote-vram* 0 *amr-gpu-write-fence* 0 *amr-rb-fence* 0 *amr-track-hi* 0
        *amr-slot* 0 *amr-ib-cur-off* 0 *amr-last-out-off* 0
        *amr-ib-total* 0 *amr-ka-total* 0 *amr-up-total* 0 *amr-recs-total* 0 *amr-out-total* 0
        *amr-recs-slot-bytes* 0 *amr-recs-a-size* 0 *amr-recs-a-pos* 0 *amr-recs-b-pos* 0
        *amr-recs-a-end* 0 *amr-recs-b-end* 0 *amr-recs-cur-slot* 0)
  (amr-param-shadow-clear)
  nil)

(defun present-raster-memory (width height bits)
  "allocate the rasterizer's VRAM local memory (WIDTH x HEIGHT x BITS, 16 or 32, powers of two) and
   gputrack-budgeted compute ring BOs (single IB/kernarg/upload byte rings under :bytes; per-slot slices
   under :slots; N disjoint frame output slices) on the amdgpu device -> 0, -1 without GPU, -2 on failure"
  (declare (type u32 width height bits))
  (when (or (= *am-open* 0) (= *am-gpu* 0))
    (return-from present-raster-memory -1))
  (when (or (= width 0) (= height 0)
            (/= (logand width (- width 1)) 0)
            (/= (logand height (- height 1)) 0)
            (and (/= bits 16) (/= bits 32)))
    (return-from present-raster-memory -2))
  (when (= *amr-open* 1)
    (present-raster-hashes-settle)
    (amr-bo-free-all))
  ;; Always allocate 4 bytes per texel in VRAM so 16-bit texels occupy individual u32 slots with
  ;; zero parallel write races (matching sxgrv's u32 binding 0 addressing); readback BO stays packed.
  (let* ((mem-bytes (* width height 4))
         (rb-bytes (min *amr-readback-bytes* (* width height (if (= bits 32) 4 2)))))
    (declare (type u32 mem-bytes rb-bytes))
    ;; Predict N-in-flight frame output depth via gputrack
    (gputrack:gputrack-predict-budget *amr-budget* (wrap 64 mem-bytes) *amr-ring-slots* 0 0 0)
    (let* ((n-slots (gputrack:gtb-slots *amr-budget*))
           (pic-slot (amr-slot-slice *amr-out-bytes* n-slots))
           (out-total (* n-slots pic-slot))
           (ib-slot 0) (ka-slot 0) (up-slot 0)
           (ib-total 0) (ka-total 0) (up-total 0)
           (ib-ok 1))
      (declare (type u32 n-slots pic-slot out-total ib-slot ka-slot up-slot ib-total ka-total up-total ib-ok))
      (bufplan-ring-case (:amdgpu ib)
        (:slots
         (setq ib-slot (amr-slot-slice *amr-ib-bytes* n-slots)
               ka-slot (amr-slot-slice *amr-kernarg-bytes* n-slots)
               up-slot (amr-slot-slice *amr-upload-bytes* n-slots)
               ib-total (* n-slots ib-slot)
               ka-total (* n-slots ka-slot)
               up-total (* n-slots up-slot)))
        (:bytes
         (setq ib-total (amr-align-up *amr-ib-bytes* 4096)
               ka-total (amr-align-up *amr-kernarg-bytes* 4096)
               up-total (amr-align-up *amr-upload-bytes* 4096)
               ib-slot ib-total
               ka-slot ka-total
               up-slot up-total)))
      (when (or (= ib-slot 0) (= ka-slot 0) (= up-slot 0) (= pic-slot 0))
        (return-from present-raster-memory -2))
      (setf (gputrack:gtb-ib-slot-bytes *amr-budget*) ib-slot
            (gputrack:gtb-kernarg-slot-bytes *amr-budget*) ka-slot
            (gputrack:gtb-upload-slot-bytes *amr-budget*) up-slot
            (gputrack:gtb-pic-slot-bytes *amr-budget*) pic-slot
            (gputrack:gtb-upload-ring-bytes *amr-budget*) (wrap 64 up-total))
      (gputrack:gputrack-apply-budget gputrack:*gputrack* 0 *amr-budget*)
      (bufplan-ring-case (:amdgpu ib)
        (:slots
         (dotimes (s n-slots)
           (let ((b (amr-block ib ib-slot :reads)))
             (declare (type u32 b))
             (setf (aref *amr-bo-ibs* s) b)
             (when (= b 0) (setq ib-ok 0))))
         (setq *amr-bo-ib* (aref *amr-bo-ibs* 0)))
        (:bytes
         (gputrack:gputrack-ring-init gputrack:*gputrack* (bufplan-ring-fences (:amdgpu ib))
                                      ib-total ka-total up-total)
         ;; Single IB ring BO replaces ib[0..N-1] (BO list shrinks by N-1: 14 -> 12 for 3 slots)
         (setq *amr-bo-ib* (amr-block ib ib-total :reads))
         (setf (aref *amr-bo-ibs* 0) *amr-bo-ib*
               (aref *amr-bo-ibs* 1) 0
               (aref *amr-bo-ibs* 2) 0)
         (when (= *amr-bo-ib* 0) (setq ib-ok 0))))
      ;; PR 6: query VRAM visibility (Mesa radv_amdgpu_cs_domain rule) BEFORE placing upload & recs BOs
      (amdgpu-query-memory (am-device))
      (bufplan-set-class :amdgpu :vram-visible (amdgpu-vram-visible-p (am-device)))
      (let* ((recs-slot (amr-slot-slice *amr-recs-bytes* n-slots))
             (recs-total (* n-slots recs-slot))
             (recs-a (logand (floor (* recs-slot 3) 4) #xFFFFFFFC)))
        (declare (type u32 recs-slot recs-total recs-a))
        (setq *amr-bo-sh*   (amr-block shaders *amr-shader-bytes* :reads)
              *amr-bo-ka*   (amr-block kernarg ka-total :reads)
              *amr-bo-mem*  (amr-block mem mem-bytes :card)
              *amr-bo-up*   (bufplan-memory-case (:amdgpu upload)
                              (:host-cached   (amr-block upload up-total :reads))
                              (:host-wc       (amr-block upload up-total :writes))
                              (:device-mapped (amr-block upload up-total :mapped)))
              *amr-bo-recs* (if (> recs-total 0)
                                (bufplan-memory-case (:amdgpu recs)
                                  (:host-cached   (amr-block recs recs-total :reads))
                                  (:host-wc       (amr-block recs recs-total :writes))
                                  (:device-mapped (amr-block recs recs-total :mapped)))
                                -1)
              *amr-bo-out*  (amr-block out out-total :reads)
              *amr-bo-rb*   (amr-block readback rb-bytes :reads))
        (when (or (= ib-ok 0) (= *amr-bo-ib* 0) (= *amr-bo-sh* 0) (= *amr-bo-ka* 0)
                  (= *amr-bo-mem* 0) (= *amr-bo-up* 0) (= *amr-bo-out* 0) (= *amr-bo-rb* 0))
          (amr-bo-free-all)
          (return-from present-raster-memory -2))
        (setq *amr-recs-total* (if (/= *amr-bo-recs* 0) recs-total 0)
              *amr-recs-slot-bytes* (if (/= *amr-bo-recs* 0) recs-slot 0)
              *amr-recs-a-size* (if (/= *amr-bo-recs* 0) recs-a 0)
              *amr-recs-cur-slot* 0
              *amr-recs-a-pos* 0
              *amr-recs-a-end* (if (/= *amr-bo-recs* 0) recs-a 0)
              *amr-recs-b-pos* (if (/= *amr-bo-recs* 0) recs-a 0)
              *amr-recs-b-end* (if (/= *amr-bo-recs* 0) recs-slot 0)))
      ;; Upload built-in 32-bit and 16-bit upload/readback rect-copy wave32 kernels into shaders BO
      (let ((sm *amr-bo-sh*))
        (declare (type u32 sm))
        (dotimes (i (amr-copy32-len))
          (block-write32 +am-card+ sm (+ +amr-copy32-off+ (* i 4)) (aref *amr-copy32* i)))
        (dotimes (i (amr-copy16-len))
          (block-write32 +am-card+ sm (+ +amr-copy16-off+ (* i 4)) (aref *amr-copy16* i)))
        (dotimes (i (amr-copy16r-len))
          (block-write32 +am-card+ sm (+ +amr-copy16r-off+ (* i 4)) (aref *amr-copy16r* i))))
      (setq isel::*grv-group-log2* 5
            *sx-mem-w* width *sx-mem-h* height *sx-mem-bits* bits
            *amr-mem-w* width *amr-mem-h* height *amr-mem-bits* bits
            *amr-mem-bytes* mem-bytes *amr-rb-bytes* rb-bytes
            *amr-ib-slot-bytes* ib-slot *amr-ka-slot-bytes* ka-slot
            *amr-up-slot-bytes* up-slot *amr-pic-slot-bytes* pic-slot
            *amr-ib-total* ib-total *amr-ka-total* ka-total
            *amr-up-total* up-total *amr-out-total* out-total
            *amr-slot* 0 *amr-ib-cur-off* 0 *amr-ib-open* 0 *amr-last-out-off* 0 *amr-track-hi* 0
            *amr-sh-next* 768 *amr-npipes* 0 *amr-icache-dirty* 1
            *amr-gpu-wrote-vram* 0 *amr-gpu-write-fence* 0 *amr-rb-fence* 0
            *amr-up-in-place* 0 *amr-up-in-place-at* #xFFFFFFFF
            *amr-up-in-place-va* 0 *amr-up-in-place-bytes* 0
            *amr-last-up-begin-at* #xFFFFFFFF *amr-last-up-begin-head* 0
            *amr-slot-work* 0 *amr-last-block-at* #xFFFFFFFF *amr-last-block-bytes* 0
            *amr-last-pass* 0 *amr-barriers-visible* 0 *amr-barriers-wait* 0
            *amr-barriers-elided* 0 *amr-barriers-host* 0
            *amr-dispatches* 0 *amr-submits* 0 *amr-early* 0
            *amr-uploads* 0 *amr-reads* 0 *amr-outputs* 0 *amr-fused* 0
            *amr-open* 1)
      (amr-param-shadow-clear)
      ;; the shaders built from here write the byte order the screen takes (XR24 for a B G R X window, XB24
      ;; else): the screen takes the out slice with no swap (the plan of gs-picture, above)
      (setq *amr-out-bgrx* (if (= (host-scr-bgrx) 0) 0 1)
            *sx-out-bgrx* *amr-out-bgrx*)
      ;; the run's classes: probe scanout buffers and dma-buf import when a live window is open
      (let ((has-scanout 0) (has-dmabuf 0))
        (declare (type u32 has-scanout has-dmabuf))
        (when (= (host-scr-has-window) 1)
          (let ((sfd (host-scr-scanout-get 0 64 64 (amr-out-fourcc) 0)))
            (declare (type s32 sfd))
            (if (and (>= sfd 0) (= (host-scr-scanout-info 0 2) 0))
                (setq has-scanout 1)
                (let ((efd (amdgpu-bo-export-dmabuf (am-device) (amr-slot-of *amr-bo-out*))))
                  (declare (type s32 efd))
                  (when (>= efd 0)
                    (setq *amr-out-dmabuf-fd* efd)
                    (when (= (host-scr-dmabuf-import 0 efd 64 64 256 0 (amr-out-fourcc) 0) 0)
                      (setq has-dmabuf 1)))))))
        (bufplan-set-class :amdgpu :window-dmabuf has-dmabuf)
        (bufplan-set-class :amdgpu :scanout-buffers has-scanout)
        (bufplan-set-class :amdgpu :frame-hashes 0))
      (when (= (amr-ensure-slot) 0)
        (amr-bo-free-all)
        (return-from present-raster-memory -2))
      0)))

;;; ---- pipeline compilation (grv -> grvrdna -> shaders BO) -----------------------------------------

(defun present-raster-int64-p ()
  "1: RDNA supports 64-bit integer shaders natively"
  1)

(defun present-raster-module-failed (name)
  "say why shader NAME failed to compile on grv/grvrdna"
  (declare (type string name))
  (host-write-string "gsvk: the ") (host-write-string name)
  (host-write-string " shader was not built: grv has ")
  (host-write-udec isel::*grv-n*) (host-write-string " nodes, why ")
  (host-write-udec isel::*grvrdna-why*) (host-write-string ", rdna dwords ")
  (host-write-udec isel::*rd-pc*) (host-newline)
  nil)

(defun amr-grv-writes-binding-p (binding)
  "1 when the current grv graph writes BINDING (0 mem, 2 out), else 0"
  (declare (type u32 binding))
  (let ((ks (isel::grv-kind "store"))
        (ka (isel::grv-kind "atomic-add"))
        (kn (isel::grv-kind "atomic-and"))
        (ko (isel::grv-kind "atomic-or"))
        (n isel::*grv-n*))
    (declare (type u32 ks ka kn ko n))
    (dotimes (x n 0)
      (let ((k (aref isel::*grv-kind* x)))
        (declare (type u32 k))
        (when (and (or (= k ks) (= k ka) (= k kn) (= k ko))
                   (= (aref isel::*grv-imm* x) binding))
          (return 1))))))

(defun present-raster-module-pipeline ()
  "compile the current grv graph with grvrdna-compile (wave32) and upload its RDNA 2/4 code into the
   shaders BO -> 1-based pipeline handle (1..64), or 0 on refusal"
  (when (or (= *amr-open* 0) (= *am-gpu* 0) (>= *amr-npipes* +amr-max-pipes+))
    (return-from present-raster-module-pipeline 0))
  (setq isel::*grv-group-log2* 5)
  (let ((writes-mem (amr-grv-writes-binding-p 0))
        (writes-out (amr-grv-writes-binding-p 2))
        (ndw (isel::grvrdna-compile)))
    (declare (type u32 writes-mem writes-out ndw))
    (when (= ndw 0)
      (host-write-string "present: amdgpu raster shader refused by grvrdna (why ")
      (host-write-udec isel::*grvrdna-why*)
      (host-write-string ")") (host-newline)
      (return-from present-raster-module-pipeline 0))
    (let* ((off (amr-align-up *amr-sh-next* 256))
           (bytes (* ndw 4)))
      (declare (type u32 off bytes))
      (when (> (+ off bytes) *amr-shader-bytes*)
        (host-write-string "present: amdgpu shaders BO full") (host-newline)
        (return-from present-raster-module-pipeline 0))
      (let ((sm *amr-bo-sh*)
            (idx *amr-npipes*))
        (declare (type u32 sm idx))
        (dotimes (i ndw)
          (block-write32 +am-card+ sm (+ off (* i 4)) (aref isel::*rd-code* i)))
        (setf (aref *amr-pipe-va* idx) (+ (block-address +am-card+ *amr-bo-sh*) off)
              (aref *amr-pipe-ndw* idx) ndw
              (aref *amr-pipe-vgprs* idx) isel::*grvrdna-vgprs*
              (aref *amr-pipe-sgprs* idx) isel::*grvrdna-sgprs*
              (aref *amr-pipe-pass* idx) (if (and (= writes-out 1) (= writes-mem 0)) 3 2))
        (setq *amr-sh-next* (+ off bytes)
              *amr-npipes* (+ idx 1)
              *amr-icache-dirty* 1)
        *amr-npipes*))))

;;; ---- asynchronous submission & auto-flush across the N-in-flight ring ----------------------------

(declaim (notinline amr-on-submit))
(defun amr-on-submit (ib-dwords)
  "test hook invoked right before amdgpu-submit (no-op in production builds)"
  (declare (type u32 ib-dwords) (ignore ib-dwords))
  nil)

(defun amr-submit-async-range (final-gcr range-va range-bytes)
  "submit active pending dispatches asynchronously (NO WAIT_CS) -> gputrack fence (>= 1), or 0 on failure.
   When RANGE-BYTES > 0 and no deferred frame hash requires a separate picture flush, emits range-scoped
   PKT3_ACQUIRE_MEM (GL2_RANGE=2) over [RANGE-VA, RANGE-VA + RANGE-BYTES) so untouched hot GL2$ lines
   stay resident; otherwise publishes with +gcr-gl2-wb+ when a deferred hash is pending (etaniv71 doc 14)."
  (declare (type u32 final-gcr) (type u64 range-va range-bytes))
  (when (or (= *amr-open* 0) (= *am-gpu* 0))
    (return-from amr-submit-async-range 0))
  (when (= *amr-pending* 0)
    (return-from amr-submit-async-range 0))
  (let* ((g (am-device))
         (tr gputrack:*gputrack*)
         (ib *amr-ib*)
         (s *amr-slot*)
         (hash-set (aref *amr-slot-hash-set* s))
         (gcr (if (/= hash-set 0) +gcr-gl2-wb+ final-gcr)))
    (declare (type u32 s gcr) (type u8 hash-set))
    ;; PR 10: dispatches emit pre-pass hazard barriers (-nosync); flush active waves once at IB end
    (rdna-ib-cs-flush ib)
    (when (/= gcr 0)
      (if (and (> range-bytes 0) (= hash-set 0))
          (rdna-ib-acquire-mem-range ib range-va range-bytes gcr)
          (rdna-ib-acquire-mem ib gcr))
      (setq *amr-barriers-host* (+ *amr-barriers-host* 1)))
    (rdna-ib-pad ib (work-align +am-card+))
    (let ((ndw (rdna-ib-pos ib)))
      (declare (type u32 ndw))
      (amr-on-submit ndw)
      (when (> *amr-slot-up-bytes* 0)
        (bufplan-count (:amdgpu gs-rows-up :rect) *amr-slot-up-bytes*)
        (setq *amr-slot-up-bytes* 0))
      (setq *amr-submits* (+ *amr-submits* 1)
            *amr-pending* 0
            *amr-last-pass* 0
            *amr-slot-work* 0
            *amr-slot-up-only* 1)
      (bufplan-ring-case (:amdgpu ib)
        (:slots
         (setf (amdgpu-cs-userptr g) *amr-ib-uses-userptr*
               *amr-ib-uses-userptr* 0)
         (setq *amr-seq* (submit +am-card+ +work-compute+ *amr-bo-ib* 0 (* ndw 4)))
         (when (= *amr-seq* 0)
           (setf (amdgpu-cs-userptr g) 1)
           (setf (aref *amr-slot-hash-set* s) 0
                 (aref *amr-slot-show-pending* s) 0
                 (aref *amr-slot-show-fence* s) 0)
           (am-gpu-failed)
           (return-from amr-submit-async-range 0))
         (setf (amdgpu-cs-userptr g) 1)
         (setf (aref *amr-slot-seq* s) *amr-seq*)
         (gputrack:gputrack-slot-submit tr))
        (:bytes
         (setq *amr-ib-open* 0)
         (setf (amdgpu-cs-userptr g) *amr-ib-uses-userptr*
               *amr-ib-uses-userptr* 0)
         (setq *amr-seq* (submit +am-card+ +work-compute+ *amr-bo-ib* *amr-ib-cur-off* (* ndw 4)))
         (when (= *amr-seq* 0)
           (setf (amdgpu-cs-userptr g) 1)
           (setf (aref *amr-slot-hash-set* s) 0
                 (aref *amr-slot-show-pending* s) 0
                 (aref *amr-slot-show-fence* s) 0)
           (am-gpu-failed)
           (return-from amr-submit-async-range 0))
         (setf (amdgpu-cs-userptr g) 1)
         (let ((f (gputrack:gputrack-ring-submit tr (* ndw 4) 256)))
           (declare (type u64 f))
           (when (= f 0)
             (am-gpu-failed)
             (return-from amr-submit-async-range 0))
           (setf (aref *amr-sub-seq* (gputrack:gt-last-sub tr)) *amr-seq*)
           f))))))

(defun amr-submit-async (final-gcr)
  "submit active pending dispatches asynchronously with full-cache FINAL-GCR (NO WAIT_CS) -> fence or 0"
  (declare (type u32 final-gcr))
  (amr-submit-async-range final-gcr 0 0))

(defun present-raster-flush ()
  "submit all pending raster dispatches and wait for L2 writeback across all in-flight submissions -> 1 or 0"
  (when (or (= *amr-open* 0) (= *am-gpu* 0))
    (return-from present-raster-flush 0))
  (let ((sample-up (if (and (> *amr-pending* 0) (= *amr-slot-up-only* 1) (> *amr-slot-up-bytes* 0)) 1 0))
        (up-bytes *amr-slot-up-bytes*)
        (t0 0))
    (declare (type u8 sample-up) (type u64 up-bytes t0))
    (when (= sample-up 1)
      (setq *amr-slot-up-bytes* 0
            t0 (host-amdgpu-now-ns)))
    (when (> *amr-pending* 0)
      (let ((f (amr-submit-async +gcr-gl2-wb+)))
        (declare (type u64 f))
        (when (= f 0)
          (return-from present-raster-flush 0))))
    (let ((ok (amr-wait-all)))
      (declare (type u32 ok))
      (when (and (= ok 1) (= sample-up 1))
        (let ((t1 (host-amdgpu-now-ns)))
          (declare (type u64 t1))
          (bufplan-sample (:amdgpu gs-rows-up :rect) up-bytes (if (>= t1 t0) (- t1 t0) 0))))
      ok)))

(defun amr-at-in-slot-p (at s)
  "1 when upload byte offset AT lies within ring slot S's slice (always valid under :bytes while < total)"
  (declare (type u32 at s))
  (bufplan-ring-case (:amdgpu ib)
    (:slots
     (let ((lo (gputrack:gputrack-slot-up-off gputrack:*gputrack* s)))
       (declare (type u32 lo))
       (if (and (>= at lo) (< (- at lo) *amr-up-slot-bytes*)) 1 0)))
    (:bytes
     (if (< at *amr-up-total*) 1 0))))

(defun amr-ensure-room (ib-dwords ka-bytes up-bytes check-cap)
  "ensure IB/kernarg/upload room and check per-submit caps: under :bytes submits and continues in the same
   ring with no slot switch (waiting ONLY on wrap); under :slots rotates to the next ring slot -> 1 or 0"
  (declare (type u32 ib-dwords ka-bytes up-bytes check-cap))
  (when (= (amr-ensure-slot) 0)
    (return-from amr-ensure-room 0))
  (let ((cap-hit (if (and (/= check-cap 0)
                          (> *amr-pending* 0)
                          (or (and (> *amr-max-submit-dispatches* 0)
                                   (>= *amr-pending* *amr-max-submit-dispatches*))
                              (and (> *amr-max-submit-work* 0)
                                   (>= *amr-slot-work* *amr-max-submit-work*))))
                     1 0)))
    (declare (type u32 cap-hit))
    (bufplan-ring-case (:amdgpu ib)
      (:slots
       (let ((ib-max (ash *amr-ib-slot-bytes* -2)))
         (declare (type u32 ib-max))
         (when (or (> (+ ib-dwords +amr-ib-reserve+) ib-max)
                   (> ka-bytes *amr-ka-slot-bytes*)
                   (> up-bytes *amr-up-slot-bytes*))
           (return-from amr-ensure-room 0))
         (when (or (/= cap-hit 0)
                   (> (+ (rdna-ib-pos *amr-ib*) ib-dwords +amr-ib-reserve+) ib-max)
                   (> (+ *amr-ka-pos* ka-bytes) *amr-ka-slot-bytes*)
                   (> (+ *amr-up-pos* up-bytes) *amr-up-slot-bytes*))
           (if (> *amr-pending* 0)
               (progn
                 (setq *amr-early* (+ *amr-early* 1))
                 (when (= (amr-submit-async 0) 0)
                   (return-from amr-ensure-room 0))
                 (when (= (amr-ensure-slot) 0)
                   (return-from amr-ensure-room 0)))
               (setq *amr-ka-pos* 0 *amr-up-pos* 0)))
         1))
      (:bytes
       (when (or (> (* (+ ib-dwords +amr-ib-reserve+) 4) *amr-ib-total*)
                 (> ka-bytes *amr-ka-total*)
                 (> up-bytes *amr-up-total*))
         (return-from amr-ensure-room 0))
       (when (/= cap-hit 0)
         (setq *amr-early* (+ *amr-early* 1))
         (when (= (amr-submit-async 0) 0)
           (return-from amr-ensure-room 0))
         (when (= (amr-ensure-ib) 0)
           (return-from amr-ensure-room 0)))
       (let* ((tr gputrack:*gputrack*)
              (need-ib (* (+ (rdna-ib-pos *amr-ib*) ib-dwords +amr-ib-reserve+) 4))
              (chk (gputrack:gputrack-ring-check-ib tr need-ib)))
         (declare (type u32 need-ib chk))
         (cond
           ((= chk 0) (return-from amr-ensure-room (am-gpu-failed)))
           ((= chk 2)
            (if (> *amr-pending* 0)
                (progn
                  (setq *amr-early* (+ *amr-early* 1))
                  (when (= (amr-submit-async 0) 0)
                    (return-from amr-ensure-room 0)))
                (setq *amr-ib-open* 0))
            (when (= (amr-ensure-ib) 0)
              (return-from amr-ensure-room 0))))
         (amr-drain-retired-shows))
       1))))

(defun amr-alloc-ka (bytes)
  "allocate BYTES of kernarg space -> physical byte offset in *AMR-BO-KA*, or #xFFFFFFFF on failure"
  (declare (type u32 bytes))
  (bufplan-ring-case (:amdgpu ib)
    (:slots
     (let ((off (+ (gputrack:gputrack-slot-ka-off gputrack:*gputrack* *amr-slot*) *amr-ka-pos*)))
       (declare (type u32 off))
       (setq *amr-ka-pos* (+ *amr-ka-pos* bytes))
       off))
    (:bytes
     (let* ((tr gputrack:*gputrack*)
            (off (gputrack:gputrack-ring-alloc-ka tr bytes +amr-kernarg-stride+)))
       (declare (type u32 off))
       (when (= off #xFFFFFFFE)
         (when (= *amr-pending* 0)
           (return-from amr-alloc-ka #xFFFFFFFF))
         (setq *amr-early* (+ *amr-early* 1))
         (when (or (= (amr-submit-async 0) 0) (= (amr-ensure-ib) 0))
           (return-from amr-alloc-ka #xFFFFFFFF))
         (setq off (gputrack:gputrack-ring-alloc-ka tr bytes +amr-kernarg-stride+)))
       (when (>= off #xFFFFFFFE)
         (am-gpu-failed)
         (return-from amr-alloc-ka #xFFFFFFFF))
       (amr-drain-retired-shows)
       off))))

(defun amr-alloc-up (bytes align)
  "allocate BYTES (ALIGN-byte aligned) in the upload ring -> physical byte offset in *AMR-BO-UP*, or #xFFFFFFFF"
  (declare (type u32 bytes align))
  (bufplan-ring-case (:amdgpu ib)
    (:slots
     (let* ((rel (amr-align-up *amr-up-pos* align))
            (at (+ (gputrack:gputrack-slot-up-off gputrack:*gputrack* *amr-slot*) rel)))
       (declare (type u32 rel at))
       (setq *amr-up-pos* (+ rel bytes))
       at))
    (:bytes
     (let* ((tr gputrack:*gputrack*)
            (off (gputrack:gputrack-ring-alloc-up tr bytes align)))
       (declare (type u32 off))
       (when (= off #xFFFFFFFE)
         (when (= *amr-pending* 0)
           (return-from amr-alloc-up #xFFFFFFFF))
         (setq *amr-early* (+ *amr-early* 1))
         (when (or (= (amr-submit-async 0) 0) (= (amr-ensure-ib) 0))
           (return-from amr-alloc-up #xFFFFFFFF))
         (setq off (gputrack:gputrack-ring-alloc-up tr bytes align)))
       (when (>= off #xFFFFFFFE)
         (am-gpu-failed)
         (return-from amr-alloc-up #xFFFFFFFF))
       (amr-drain-retired-shows)
       off))))

;;; ---- upload ring (parameter blocks, bulk data, and direct / in-place puts) -----------------------

(defun present-raster-block ()
  "allocate one 512-byte parameter block in the upload ring -> byte offset, or #xFFFFFFFF"
  (when (= (amr-ensure-room 64 +amr-kernarg-stride+ (* 2 +amr-param-bytes+) 1) 0)
    (return-from present-raster-block #xFFFFFFFF))
  (let ((at (amr-alloc-up +amr-param-bytes+ +amr-param-bytes+)))
    (declare (type u32 at))
    (when (= at #xFFFFFFFF)
      (return-from present-raster-block #xFFFFFFFF))
    (setq *amr-last-block-at* at
          *amr-last-block-bytes* 0)
    (amr-param-shadow-clear)
    at))

(defun present-raster-block-data (bytes)
  "allocate a 1024-byte parameter block followed by BYTES of bulk data in the upload ring ->
   block byte offset (bulk data starts at AT + 1024), or #xFFFFFFFF when BYTES do not fit"
  (declare (type u32 bytes))
  (let ((need (if (= bytes 0) +amr-param-bytes+ (+ 1024 bytes)))
        (lim (bufplan-ring-case (:amdgpu ib)
               (:slots *amr-up-slot-bytes*)
               (:bytes *amr-up-total*))))
    (declare (type u32 need lim))
    (when (or (= *amr-open* 0) (> (+ need +amr-param-bytes+) lim))
      (host-write-string "present: amdgpu raster data of ") (host-write-udec bytes)
      (host-write-string " bytes exceeds upload ring") (host-newline)
      (return-from present-raster-block-data #xFFFFFFFF))
    (when (= (amr-ensure-room 64 +amr-kernarg-stride+ (+ need +amr-param-bytes+) 1) 0)
      (return-from present-raster-block-data #xFFFFFFFF))
    (let ((at (amr-alloc-up need +amr-param-bytes+)))
      (declare (type u32 at))
      (when (= at #xFFFFFFFF)
        (return-from present-raster-block-data #xFFFFFFFF))
      (setq *amr-last-block-at* at
            *amr-last-block-bytes* bytes)
      (amr-param-shadow-clear)
      at)))

(defun present-raster-data-word (at)
  "the u32 word index into binding 3 (the upload ring) of the first bulk data word of block AT (at AT + 1024)"
  (declare (type u32 at))
  (ash (+ at 1024) -2))

(defun present-raster-put32 (at v)
  (declare (type u32 at v))
  (when (and (= *amr-open* 1) (<= (+ at 4) *amr-up-total*))
    (block-write32 +am-card+ *amr-bo-up* at v)
    (let ((blk *amr-last-block-at*))
      (declare (type u32 blk))
      (when (and (/= blk #xFFFFFFFF) (>= at blk) (< (- at blk) 28))
        (setf (aref *amr-param-shadow* (ash (- at blk) -2)) v))))
  nil)

(defun present-raster-put64 (at v)
  "write 64-bit little-endian word V into *AMR-BO-UP* at byte offset AT (PR 6 written-in-place transfer words)"
  (declare (type u32 at) (type u64 v))
  (when (and (= *amr-open* 1) (<= (+ at 8) *amr-up-total*))
    (amr-write64 *amr-bo-up* at v))
  nil)

(defun present-raster-up-get64 (at)
  "read 64-bit little-endian word from *AMR-BO-UP* at byte offset AT (only under :in-place :tail-word)"
  (declare (type u32 at))
  (if (and (= *amr-open* 1) (<= (+ at 8) *amr-up-total*))
      (let* ((m *amr-bo-up*)
             (lo (block-read32 +am-card+ m at))
             (hi (block-read32 +am-card+ m (+ at 4))))
        (declare (type u32 m lo hi))
        (logior (wrap 64 lo) (ash (wrap 64 hi) 32)))
      0))

;;; ---- PR 6: written-in-place upload slices & dedicated recs BO ------------------------------------

(defmacro present-raster-xfer-in-place-p ()
  `(bufplan-copy-case (:amdgpu gs-queue-up 65536) (:span 0) (:in-place 1)))

(defmacro present-raster-recs-in-place-p ()
  `(if (and (/= *amr-bo-recs* 0) (> *amr-recs-total* 0)
            (= (bufplan-copy-case (:amdgpu gs-recs-up 65536) (:span 0) (:in-place 1)) 1))
       1 0))

(defmacro present-raster-tail-shadow-p ()
  `(bufplan-read-case (:amdgpu upload :tail-word) (:in-place 0) (:shadow 1)))

(defun present-raster-up-alloc (bytes align)
  "reserve BYTES (ALIGN-byte aligned) in the upload ring -> physical byte offset or #xFFFFFFFF"
  (declare (type u32 bytes align))
  (let ((a (max 4 align)))
    (declare (type u32 a))
    (when (or (= *amr-open* 0) (= (amr-ensure-room 64 +amr-kernarg-stride+ (+ bytes a) 0) 0))
      (return-from present-raster-up-alloc #xFFFFFFFF))
    (amr-alloc-up bytes a)))

(defun present-raster-up-grow (at cur-bytes extra-bytes)
  "extend upload slice AT..AT+CUR-BYTES in place by EXTRA-BYTES if it is still at the ring tip -> 1 or 0"
  (declare (type u32 at cur-bytes extra-bytes))
  (when (= *amr-open* 0)
    (return-from present-raster-up-grow 0))
  (bufplan-ring-case (:amdgpu ib)
    (:slots
     (let* ((base (gputrack:gputrack-slot-up-off gputrack:*gputrack* *amr-slot*))
            (end (+ at cur-bytes)))
       (declare (type u32 base end))
       (if (and (= end (+ base *amr-up-pos*))
                (<= (+ *amr-up-pos* extra-bytes) *amr-up-slot-bytes*))
           (progn (setq *amr-up-pos* (+ *amr-up-pos* extra-bytes)) 1)
           0)))
    (:bytes
     (let* ((tr gputrack:*gputrack*)
            (head (gputrack:gt-up-head tr))
            (tail (gputrack:gt-up-tail tr))
            (cap *amr-up-total*)
            (end (+ at cur-bytes))
            (used (- head tail)))
       (declare (type u64 head tail used) (type u32 cap end))
       (if (and (> cap 0)
                (= (wrap 32 (mod head cap)) (if (= end cap) 0 end))
                (<= (+ end extra-bytes) cap)
                (<= (+ used extra-bytes) cap))
           (progn (setf (gputrack:gt-up-head tr) (+ head extra-bytes)) 1)
           0)))))

(defun present-raster-up-shrink (at cur-bytes used-bytes)
  "rewind unused tail of upload slice AT..AT+CUR-BYTES back to USED-BYTES if it is still at the ring tip"
  (declare (type u32 at cur-bytes used-bytes))
  (when (and (= *amr-open* 1) (<= used-bytes cur-bytes))
    (let ((drop (- cur-bytes used-bytes)))
      (declare (type u32 drop))
      (when (> drop 0)
        (bufplan-ring-case (:amdgpu ib)
          (:slots
           (let ((base (gputrack:gputrack-slot-up-off gputrack:*gputrack* *amr-slot*)))
             (declare (type u32 base))
             (when (= (+ at cur-bytes) (+ base *amr-up-pos*))
               (setq *amr-up-pos* (- *amr-up-pos* drop)))))
          (:bytes
           (let* ((tr gputrack:*gputrack*)
                  (head (gputrack:gt-up-head tr))
                  (cap *amr-up-total*)
                  (end (+ at cur-bytes)))
             (declare (type u64 head) (type u32 cap end))
             (when (and (> cap 0)
                        (= (wrap 32 (mod head cap)) (if (= end cap) 0 end))
                        (>= head (+ (gputrack:gt-up-tail tr) drop)))
               (setf (gputrack:gt-up-head tr) (- head drop)))))))))
  nil)

(defun present-raster-up-word (at)
  "u32 word index into binding 3 of upload byte offset AT"
  (declare (type u32 at))
  (ash at -2))

(defun present-raster-up-same-chunk-p (a b)
  "1: amdgpu's upload ring is one contiguous GPU VA mapping"
  (declare (type u32 a b) (ignore a b))
  1)

(defun present-raster-xfer-slice-cap ()
  "maximum 64-bit transfer words for one written-in-place slice on amdgpu"
  (min 524288 (ash (max 4096 (floor *amr-up-slot-bytes* 2)) -3)))

(defun amr-recs-switch-slot (next-s)
  "switch recs cursor to slot NEXT-S, waiting ONLY on its last reading fence if still in flight"
  (declare (type u32 next-s))
  (let* ((tr gputrack:*gputrack*)
         (f (aref *amr-recs-slot-fence* next-s)))
    (declare (type u64 f))
    (when (> f (gputrack:gt-completed-fence tr))
      (when (and (> *amr-pending* 0) (>= f (gputrack:gt-next-fence tr)))
        (amr-submit-async 0))
      (gputrack:gputrack-wait-for-fence tr f)
      (amr-drain-retired-shows))
    (let ((base (* next-s *amr-recs-slot-bytes*)))
      (declare (type u32 base))
      (setq *amr-recs-cur-slot* next-s
            *amr-recs-a-pos* base
            *amr-recs-a-end* (+ base *amr-recs-a-size*)
            *amr-recs-b-pos* (+ base *amr-recs-a-size*)
            *amr-recs-b-end* (+ base *amr-recs-slot-bytes*))))
  nil)

(defun present-raster-recs-begin ()
  "1 when dedicated *AMR-BO-RECS* is open for written-in-place batch records"
  (if (and (= *amr-open* 1) (/= *amr-bo-recs* 0) (> *amr-recs-slot-bytes* 0)) 1 0))

(defun present-raster-recs-room-p (rec-words state-words)
  "1 when the active recs slot has room for REC-WORDS u32s and STATE-WORDS u32s"
  (declare (type u32 rec-words state-words))
  (if (and (= *amr-open* 1) (/= *amr-bo-recs* 0)
           (<= (+ *amr-recs-a-pos* (* 4 rec-words)) *amr-recs-a-end*)
           (<= (+ *amr-recs-b-pos* (* 4 state-words)) *amr-recs-b-end*))
      1 0))

(defun present-raster-recs-flush ()
  "submit pending work if any and rotate *AMR-BO-RECS* to the next disjoint slot"
  (when (and (= *amr-open* 1) (/= *amr-bo-recs* 0))
    (when (> *amr-pending* 0)
      (setq *amr-early* (+ *amr-early* 1))
      (amr-submit-async 0))
    (let* ((n (max 1 (gputrack:gt-slot-count gputrack:*gputrack*)))
           (next (mod (+ *amr-recs-cur-slot* 1) n)))
      (declare (type u32 n next))
      (amr-recs-switch-slot next)))
  nil)

(defun present-raster-recs-alloc (words)
  "reserve WORDS u32s in *AMR-BO-RECS* records sub-ring -> byte offset or #xFFFFFFFF"
  (declare (type u32 words))
  (let ((bytes (* 4 words)) (at *amr-recs-a-pos*))
    (declare (type u32 bytes at))
    (if (> (+ at bytes) *amr-recs-a-end*)
        #xFFFFFFFF
        (progn (setq *amr-recs-a-pos* (+ at bytes)) at))))

(defun present-raster-recs-alloc-state (words)
  "reserve WORDS u32s in *AMR-BO-RECS* states sub-ring -> byte offset or #xFFFFFFFF"
  (declare (type u32 words))
  (let ((bytes (* 4 words)) (at *amr-recs-b-pos*))
    (declare (type u32 bytes at))
    (if (> (+ at bytes) *amr-recs-b-end*)
        #xFFFFFFFF
        (progn (setq *amr-recs-b-pos* (+ at bytes)) at))))

(defun present-raster-recs-put32 (at v)
  "write u32 V into *AMR-BO-RECS* at byte offset AT"
  (declare (type u32 at v))
  (when (and (= *amr-open* 1) (/= *amr-bo-recs* 0) (<= (+ at 4) *amr-recs-total*))
    (block-write32 +am-card+ *amr-bo-recs* at v))
  nil)

(defun present-raster-recs-word (at)
  "u32 word index into binding 3 of recs byte offset AT"
  (declare (type u32 at))
  (ash at -2))

(defun present-raster-put16 (at v)
  (declare (type u32 at v))
  (when (and (= *amr-open* 1) (<= (+ at 2) *amr-up-total*))
    (let* ((m *amr-bo-up*)
           (aligned (logand at #xFFFFFFFC))
           (old (block-read32 +am-card+ m aligned))
           (val (if (= (logand at 2) 0)
                    (logior (logand old #xFFFF0000) (logand v #xFFFF))
                    (logior (logand old #x0000FFFF) (ash (logand v #xFFFF) 16)))))
      (declare (type u32 m aligned old val))
      (block-write32 +am-card+ m aligned val)))
  nil)

(defun present-raster-put-words (at words from count)
  (declare (type u32 at from count) (type (simple-array u32 (256)) words))
  (when (= *amr-open* 1)
    (let ((m *amr-bo-up*)
          (blk *amr-last-block-at*))
      (declare (type u32 m blk))
      (dotimes (i count)
        (let ((off (+ at (* i 4))))
          (declare (type u32 off))
          (when (and (< (+ from i) 256) (<= (+ off 4) *amr-up-total*))
            (let ((v (aref words (+ from i))))
              (declare (type u32 v))
              (block-write32 +am-card+ m off v)
              (when (and (/= blk #xFFFFFFFF) (>= off blk) (< (- off blk) 28))
                (setf (aref *amr-param-shadow* (ash (- off blk) -2)) v))))))))
  nil)

(defun present-raster-put-span (at words from count)
  "copy COUNT 32-bit words from WORDS[FROM..] into the upload ring at AT, via the plan of gs-pages-up"
  (declare (type u32 at from count) (type (simple-array u32 (262144)) words))
  (when (and (= *amr-open* 1) (> count 0))
    (let* ((m *amr-bo-up*)
           (bytes (wrap 64 (* (wrap 64 count) 4))))
      (declare (type u32 m) (type u64 bytes))
      (when (<= (+ (wrap 64 at) bytes) *amr-up-total*)
        (let ((t0 (host-amdgpu-now-ns)))
          (declare (type u64 t0))
          (bufplan-copy-case (:amdgpu gs-pages-up bytes)
            (:word
             (dotimes (i count)
               (block-write32 +am-card+ m (+ at (* i 4)) (aref words (+ from i))))
             (let ((t1 (host-amdgpu-now-ns)))
               (declare (type u64 t1))
               (bufplan-sample (:amdgpu gs-pages-up :word) bytes (if (>= t1 t0) (- t1 t0) 0))))
            (:span
             (host-amdgpu-map-put-span (amr-map m) at words from count)
             (let ((t1 (host-amdgpu-now-ns)))
               (declare (type u64 t1))
               (bufplan-sample (:amdgpu gs-pages-up :span) bytes (if (>= t1 t0) (- t1 t0) 0))))
            (:in-place
             ;; present-raster-put-span carries non-gsm-mem records/states; span-copy into upload ring
             (host-amdgpu-map-put-span (amr-map m) at words from count)
             (let ((t1 (host-amdgpu-now-ns)))
               (declare (type u64 t1))
               (bufplan-sample (:amdgpu gs-pages-up :span) bytes (if (>= t1 t0) (- t1 t0) 0)))))))))
  nil)

(defun present-raster-put-pages (at words from count)
  "copy COUNT 32-bit words of GS local memory (1048576 words) from WORDS[FROM..] into the upload ring at AT,
   or point the rect copy at imported gsm-mem in place via AMDGPU_GEM_USERPTR when bufplan selects :in-place"
  (declare (type u32 at from count) (type (simple-array u32 (1048576)) words))
  (setq *amr-up-in-place* 0)
  (when (and (= *amr-open* 1) (> count 0))
    (let* ((m *amr-bo-up*)
           (bytes (wrap 64 (* (wrap 64 count) 4))))
      (declare (type u32 m) (type u64 bytes))
      (let ((t0 (host-amdgpu-now-ns)))
        (declare (type u64 t0))
        (bufplan-copy-case (:amdgpu gs-pages-up bytes)
          (:word
           (when (<= (+ (wrap 64 at) bytes) *amr-up-total*)
             (dotimes (i count)
               (block-write32 +am-card+ m (+ at (* i 4)) (aref words (+ from i))))
             (let ((t1 (host-amdgpu-now-ns)))
               (declare (type u64 t1))
               (bufplan-sample (:amdgpu gs-pages-up :word) bytes (if (>= t1 t0) (- t1 t0) 0)))))
          (:span
           (when (<= (+ (wrap 64 at) bytes) *amr-up-total*)
             (host-amdgpu-map-put-pages (amr-map m) at words from count)
             (let ((t1 (host-amdgpu-now-ns)))
               (declare (type u64 t1))
               (bufplan-sample (:amdgpu gs-pages-up :span) bytes (if (>= t1 t0) (- t1 t0) 0)))))
          (:in-place
           (if (= (amr-ensure-userptr words) 1)
               (progn
                 ;; Rewind upload byte-ring reservation if this put-pages directly follows upload-begin
                 (bufplan-ring-case (:amdgpu ib)
                   (:slots nil)
                   (:bytes
                    (when (= at *amr-last-up-begin-at*)
                      (gputrack:gputrack-ring-rewind-up gputrack:*gputrack* *amr-last-up-begin-head*)
                      (setq *amr-last-up-begin-at* #xFFFFFFFF))))
                 ;; Non-coherent host obligation (:clean-before-gpu-read); compiles to nil on snooped x86 GTT
                 (when (bufplan-copy-obliged (:amdgpu gs-pages-up) :clean-before-gpu-read)
                   nil)
                 (setq *amr-up-in-place* 1
                       *amr-up-in-place-at* at
                       *amr-up-in-place-va* (+ *amr-userptr-va* (wrap 64 (* (wrap 64 from) 4)))
                       *amr-up-in-place-bytes* bytes)
                 (bufplan-count (:amdgpu gs-pages-up :in-place) bytes))
               ;; Clean fallback if userptr import was refused by kernel
               (when (<= (+ (wrap 64 at) bytes) *amr-up-total*)
                 (host-amdgpu-map-put-pages (amr-map m) at words from count)
                 (let ((t1 (host-amdgpu-now-ns)))
                   (declare (type u64 t1))
                   (bufplan-sample (:amdgpu gs-pages-up :span) bytes (if (>= t1 t0) (- t1 t0) 0))))))))))
  nil)

(defun present-raster-put-span64 (at words from count)
  "copy COUNT 64-bit words from WORDS[FROM..] into the upload ring at AT, via the plan of gs-pages-up"
  (declare (type u32 at from count) (type (simple-array u64 (524288)) words))
  (when (and (= *amr-open* 1) (> count 0))
    (let* ((m *amr-bo-up*)
           (bytes (wrap 64 (* (wrap 64 count) 8))))
      (declare (type u32 m) (type u64 bytes))
      (when (<= (+ (wrap 64 at) bytes) *amr-up-total*)
        (let ((t0 (host-amdgpu-now-ns)))
          (declare (type u64 t0))
          (bufplan-copy-case (:amdgpu gs-pages-up bytes)
            (:word
             (dotimes (i count)
               (amr-write64 m (+ at (* i 8)) (aref words (+ from i))))
             (let ((t1 (host-amdgpu-now-ns)))
               (declare (type u64 t1))
               (bufplan-sample (:amdgpu gs-pages-up :word) bytes (if (>= t1 t0) (- t1 t0) 0))))
            (:span
             (host-amdgpu-map-put-span64 (amr-map m) at words from count)
             (let ((t1 (host-amdgpu-now-ns)))
               (declare (type u64 t1))
               (bufplan-sample (:amdgpu gs-pages-up :span) bytes (if (>= t1 t0) (- t1 t0) 0))))
            (:in-place
             ;; present-raster-put-span64 carries transfer words (gv-buf), not gsm-mem; span-copy into upload ring
             (host-amdgpu-map-put-span64 (amr-map m) at words from count)
             (let ((t1 (host-amdgpu-now-ns)))
               (declare (type u64 t1))
               (bufplan-sample (:amdgpu gs-pages-up :span) bytes (if (>= t1 t0) (- t1 t0) 0)))))))))
  nil)

;;; ---- compute dispatch (grvrdna wave32 ABI) -------------------------------------------------------

(defun amr-maybe-inv-icache ()
  "invalidate I$/GL0/GL1 after appending a 256B-aligned shader in GTT without evicting hot GL2$ VRAM"
  (when (/= *amr-icache-dirty* 0)
    (rdna-ib-acquire-mem *amr-ib* +gcr-icache-inv+)
    (setq *amr-icache-dirty* 0))
  nil)

(defun amr-barrier-code (prev next)
  "PR 10: map (bufplan-barrier (:amdgpu PREV NEXT)) to 0 :none, 1 :wait, 2 :visible, 3 :host"
  (declare (type u8 prev next))
  (macrolet ((bk (a b)
               (ecase (macroexpand (list 'bufplan-barrier (list :amdgpu a b)))
                 (:none 0) (:wait 1) (:visible 2) (:host 3))))
    (cond ((= prev 0) 0)
          ((= prev 1) (cond ((= next 1) (bk rect-copy rect-copy))
                            ((= next 2) (bk rect-copy draws))
                            ((= next 3) (bk rect-copy picture))
                            ((= next 4) (bk rect-copy pull))
                            (t (bk rect-copy hash))))
          ((= prev 2) (cond ((= next 1) (bk draws rect-copy))
                            ((= next 2) (bk draws draws))
                            ((= next 3) (bk draws picture))
                            ((= next 4) (bk draws pull))
                            (t (bk draws hash))))
          ((= prev 3) (cond ((= next 1) (bk picture rect-copy))
                            ((= next 2) (bk picture draws))
                            ((= next 3) (bk picture picture))
                            ((= next 4) (bk picture pull))
                            (t (bk picture hash))))
          ((= prev 4) (cond ((= next 1) (bk pull rect-copy))
                            ((= next 2) (bk pull draws))
                            ((= next 3) (bk pull picture))
                            ((= next 4) (bk pull pull))
                            (t (bk pull hash))))
          (t 0))))

(defun amr-pass-invalidates-mem-p (pass)
  "PR 10: 1 when PASS makes mem digests stale per (bufplan-invalidates (:amdgpu PASS mem)), else 0"
  (declare (type u8 pass))
  (macrolet ((inv (p)
               (if (eq (macroexpand (list 'bufplan-invalidates (list :amdgpu p 'mem))) :none) 0 1)))
    (cond ((= pass 1) (inv rect-copy))
          ((= pass 2) (inv draws))
          ((= pass 3) (inv picture))
          ((= pass 4) (inv pull))
          (t 0))))

(defun amr-emit-pre-barrier (next-pass disjoint)
  "PR 10: emit the exact hazard barrier before NEXT-PASS (DISJOINT 1 skips same-pass barrier between disjoint runs)"
  (declare (type u8 next-pass disjoint))
  (if (and (= disjoint 1) (= *amr-last-pass* next-pass))
      (setq *amr-barriers-elided* (+ *amr-barriers-elided* 1))
      (let ((bk (amr-barrier-code *amr-last-pass* next-pass)))
        (declare (type u8 bk))
        (cond ((= bk 0)
               (when (/= *amr-last-pass* 0)
                 (setq *amr-barriers-elided* (+ *amr-barriers-elided* 1))))
              ((= bk 1)
               (rdna-ib-cs-flush *amr-ib*)
               (setq *amr-barriers-wait* (+ *amr-barriers-wait* 1)))
              ((= bk 2)
               (rdna-ib-cs-flush *amr-ib*)
               (rdna-ib-acquire-mem *amr-ib* +gcr-gl0-gl1-inv+)
               (setq *amr-barriers-visible* (+ *amr-barriers-visible* 1)))
              (t
               (rdna-ib-cs-flush *amr-ib*)
               (rdna-ib-acquire-mem *amr-ib* +gcr-gl2-wb+)
               (setq *amr-barriers-host* (+ *amr-barriers-host* 1))))))
  nil)

(defmacro amr-dispatch-2d-nosync (ib shader-va kernarg-va vgprs sgprs gx gy local-x float-mode)
  (if (< (rdna-gfx) 10)
      `(rdna-ib-dispatch-w64-2d-nosync ,ib ,shader-va ,kernarg-va ,vgprs ,sgprs ,gx ,gy ,local-x ,float-mode)
      `(rdna-ib-dispatch-w32-2d-nosync ,ib ,shader-va ,kernarg-va ,vgprs ,gx ,gy ,local-x ,float-mode)))

(defun amr-dispatch-with-b3 (pipeline at w h b3-va)
  "record a 2D wave32 compute dispatch of PIPELINE over W x H invocations with parameter block AT and
   binding 3 VA = B3-VA, preceded by its exact bufplan-barrier hazard barrier -> 1 or 0"
  (declare (type u64 pipeline b3-va) (type u32 at w h))
  (when (or (= *amr-open* 0) (= *am-gpu* 0) (= pipeline 0) (> pipeline *amr-npipes*) (= w 0) (= h 0))
    (return-from amr-dispatch-with-b3 0))
  (when (= (amr-ensure-room 64 +amr-kernarg-stride+ 0 0) 0)
    (return-from amr-dispatch-with-b3 0))
  (let* ((idx (wrap 32 (- pipeline 1)))
         (pass (aref *amr-pipe-pass* idx))
         (tr gputrack:*gputrack*)
         (s *amr-slot*)
         (up-m *amr-bo-up*)
         (ka-m *amr-bo-ka*)
         (ka-off (amr-alloc-ka +amr-kernarg-stride+))
         (ka-va (+ (block-address +am-card+ *amr-bo-ka*) ka-off))
         (up-va (block-address +am-card+ *amr-bo-up*))
         (out-va (if (/= *amr-cur-out-va* 0)
                     *amr-cur-out-va*
                     (+ (block-address +am-card+ *amr-bo-out*) (gputrack:gputrack-slot-pic-off tr s))))
         (gx (floor (+ w 31) 32)))
    (declare (type u32 idx s up-m ka-m ka-off gx) (type u8 pass) (type u64 ka-va up-va out-va))
    (when (= ka-off #xFFFFFFFF)
      (return-from amr-dispatch-with-b3 0))
    ;; Write :w (word 3) and :h (word 4) into the parameter block and its shadow (writer-writes-shadow)
    (block-write32 +am-card+ up-m (+ at 12) w)
    (block-write32 +am-card+ up-m (+ at 16) h)
    (when (= at *amr-last-block-at*)
      (setf (aref *amr-param-shadow* 3) w
            (aref *amr-param-shadow* 4) h))
    ;; Populate 128-byte kernarg block:
    ;;   bytes  0..31: binding 0 (mem), binding 1 (upload base), binding 2 (out or scanout VA), binding 3 (b3-va)
    ;;   bytes 64..95: param 0 = at (byte offset in binding 1), params 1..7 = upload[at + 0..24] (or shadow)
    (amr-write64 ka-m (+ ka-off 0)  (block-address +am-card+ *amr-bo-mem*))
    (amr-write64 ka-m (+ ka-off 8)  up-va)
    (amr-write64 ka-m (+ ka-off 16) out-va)
    (amr-write64 ka-m (+ ka-off 24) b3-va)
    (block-write32 +am-card+ ka-m (+ ka-off 64) at)
    (bufplan-read-case (:amdgpu upload :param-words)
      (:in-place
       (dotimes (k 7)
         (block-write32 +am-card+ ka-m (+ ka-off 68 (* k 4))
                                  (block-read32 +am-card+ up-m (+ at (* k 4))))))
      (:shadow
       (dotimes (k 7)
         (block-write32 +am-card+ ka-m (+ ka-off 68 (* k 4))
                                  (aref *amr-param-shadow* k))))
      (:inline
       (amr-not-written "inline parameter words in the command stream")))
    (amr-maybe-inv-icache)
    (amr-emit-pre-barrier pass 0)
    (amr-dispatch-2d-nosync *amr-ib*
                            (aref *amr-pipe-va* idx) ka-va
                            (aref *amr-pipe-vgprs* idx)
                            (aref *amr-pipe-sgprs* idx)
                            gx h 32 +amr-float-mode+)
    (let* ((waves (* (wrap 64 gx) (wrap 64 h)))
           (w1 (if (= waves 0) 1 waves))
           (bulk (if (= at *amr-last-block-at*) *amr-last-block-bytes* 0))
           (work (* w1 (+ 1 (wrap 64 (ash bulk -12))))))
      (declare (type u64 waves w1 work) (type u32 bulk))
      (setq *amr-pending* (+ *amr-pending* 1)
            *amr-last-pass* pass
            *amr-dispatches* (+ *amr-dispatches* 1)
            *amr-slot-work* (+ *amr-slot-work* work)
            *amr-slot-up-only* 0
            *amr-last-out-off* (gputrack:gputrack-slot-pic-off tr s))
      (when (= (amr-pass-invalidates-mem-p pass) 1)
        (setq *amr-gpu-wrote-vram* 1
              *amr-gpu-write-fence* (gputrack:gt-next-fence tr))))
    (bufplan-ring-case (:amdgpu ib)
      (:slots
       (when (= (amr-at-in-slot-p at s) 0)
         (when (= (present-raster-flush) 0)
           (return-from amr-dispatch-with-b3 0))))
      (:bytes nil))
    1))

(defun present-raster-dispatch (pipeline at w h)
  "record a 2D wave32 compute dispatch of compiled PIPELINE (1..*AMR-NPIPES*) over W x H invocations
   using parameter block AT (bulk data at AT + 1024 in upload BO), followed by CS_PARTIAL_FLUSH + ACQUIRE_MEM"
  (declare (type u64 pipeline) (type u32 at w h))
  (if (or (= *amr-open* 0) (= *amr-bo-up* 0))
      0
      (amr-dispatch-with-b3 pipeline at w h (block-address +am-card+ *amr-bo-up*))))

(defun present-raster-dispatch-recs (pipeline at w h)
  "record a 2D wave32 compute dispatch with binding 3 = dedicated *AMR-BO-RECS* VA (PR 6)"
  (declare (type u64 pipeline) (type u32 at w h))
  (if (or (= *amr-open* 0) (= *amr-bo-recs* 0))
      (present-raster-dispatch pipeline at w h)
      (let ((ok (amr-dispatch-with-b3 pipeline at w h (block-address +am-card+ *amr-bo-recs*))))
        (declare (type u32 ok))
        (when (= ok 1)
          (setf (aref *amr-recs-slot-fence* *amr-recs-cur-slot*) (gputrack:gt-next-fence gputrack:*gputrack*)))
        ok)))

;;; ---- VRAM rectangle upload (4 KiB dirty tracking & coalescing) & readback ------------------------

(defun amr-record-rect-copy-k (sh-off src-va dst-va src-x src-y dst-x dst-y w h src-stride dst-stride pass disjoint)
  (declare (type u64 src-va dst-va)
           (type u32 sh-off src-x src-y dst-x dst-y w h src-stride dst-stride)
           (type u8 pass disjoint))
  (when (= (amr-ensure-room 64 +amr-kernarg-stride+ 0 0) 0)
    (return-from amr-record-rect-copy-k 0))
  (let* ((ka-m *amr-bo-ka*)
         (ka-off (amr-alloc-ka +amr-kernarg-stride+))
         (ka-va (+ (block-address +am-card+ *amr-bo-ka*) ka-off))
         (sh-va (+ (block-address +am-card+ *amr-bo-sh*) sh-off))
         (gx (floor (+ w 31) 32)))
    (declare (type u32 ka-m ka-off gx) (type u64 ka-va sh-va))
    (when (= ka-off #xFFFFFFFF)
      (return-from amr-record-rect-copy-k 0))
    (amr-write64 ka-m (+ ka-off 0)  src-va)
    (amr-write64 ka-m (+ ka-off 8)  dst-va)
    (block-write32 +am-card+ ka-m (+ ka-off 16) dst-x)
    (block-write32 +am-card+ ka-m (+ ka-off 20) dst-y)
    (block-write32 +am-card+ ka-m (+ ka-off 24) src-x)
    (block-write32 +am-card+ ka-m (+ ka-off 28) src-y)
    (block-write32 +am-card+ ka-m (+ ka-off 32) w)
    (block-write32 +am-card+ ka-m (+ ka-off 36) src-stride)
    (block-write32 +am-card+ ka-m (+ ka-off 40) dst-stride)
    (block-write32 +am-card+ ka-m (+ ka-off 44) 0)
    (amr-maybe-inv-icache)
    (amr-emit-pre-barrier pass disjoint)
    (amr-dispatch-2d-nosync *amr-ib* sh-va ka-va +amr-copy-vgprs+ 24 gx h 32 +amr-float-mode+)
    (let ((waves (* (wrap 64 gx) (wrap 64 h))))
      (declare (type u64 waves))
      (setq *amr-pending* (+ *amr-pending* 1)
            *amr-last-pass* pass
            *amr-slot-work* (+ *amr-slot-work* (if (= waves 0) 1 waves))))
    1))

(defun amr-record-rect-copy (src-va dst-va src-x src-y dst-x dst-y w h src-stride dst-stride disjoint)
  (declare (type u64 src-va dst-va)
           (type u32 src-x src-y dst-x dst-y w h src-stride dst-stride)
           (type u8 disjoint))
  (amr-record-rect-copy-k (if (= *amr-mem-bits* 16) +amr-copy16-off+ +amr-copy32-off+)
                          src-va dst-va src-x src-y dst-x dst-y w h src-stride dst-stride 1 disjoint))

(bufplan-read-case (:amdgpu upload :row-hash)
  (:in-place
   (defun amr-hash-upload-row (up-m byte-off nwords)
     "64-bit FNV-1a digest of NWORDS u32 words in *AMR-BO-UP* starting at BYTE-OFF"
     (declare (type u32 up-m byte-off nwords))
     (let ((h #xCBF29CE484222325))
       (declare (type u64 h))
       (dotimes (i nwords h)
         (setq h (gputrack:gputrack-hash-mix h (block-read32 +am-card+ up-m (+ byte-off (* i 4)))))))))
  (:drop nil))

(defun amr-flush-gpu-vram-writes ()
  "propagate pending GPU compute VRAM writes into *GPUTRACK* so CPU upload hash-skips remain sound"
  (when (/= *amr-gpu-wrote-vram* 0)
    (when (> *amr-track-hi* 0)
      (gputrack:gputrack-mark-gpu-write gputrack:*gputrack* 0
                                        (ash (wrap 64 *amr-track-hi*) gputrack:+gputrack-chunk-shift+)
                                        *amr-gpu-write-fence*))
    (setq *amr-gpu-wrote-vram* 0))
  nil)

(defun present-raster-upload-begin (w h)
  "reserve room for W x H elements in the upload ring -> byte offset, or #xFFFFFFFF"
  (declare (type u32 w h))
  (let ((bytes (* (if (= *amr-mem-bits* 32) 4 2) w h))
        (tr gputrack:*gputrack*))
    (declare (type u32 bytes))
    (setq *amr-up-in-place* 0)
    (when (= (amr-ensure-room 64 +amr-kernarg-stride+ (+ bytes 16) 1) 0)
      (return-from present-raster-upload-begin #xFFFFFFFF))
    (let* ((saved-head (gputrack:gt-up-head tr))
           (at (amr-alloc-up bytes 16)))
      (declare (type u64 saved-head) (type u32 at))
      (when (= at #xFFFFFFFF)
        (return-from present-raster-upload-begin #xFFFFFFFF))
      (setq *amr-last-up-begin-at* at
            *amr-last-up-begin-head* saved-head)
      at)))

(defun present-raster-upload (x y w h at)
  "record GPU rect copies from upload ring offset AT (or imported gsm-mem USERPTR VA when :in-place was
   selected by present-raster-put-pages) into VRAM local memory (X, Y, W, H), tracking 4 KiB dirty chunks"
  (declare (type u32 x y w h at))
  (when (or (= *amr-open* 0) (= *am-gpu* 0) (= w 0) (= h 0))
    (return-from present-raster-upload nil))
  (when (= (amr-ensure-slot) 0)
    (return-from present-raster-upload nil))
  (amr-flush-gpu-vram-writes)
  (let* ((tr gputrack:*gputrack*)
         (in-place (if (and (= *amr-up-in-place* 1) (= at *amr-up-in-place-at*)) 1 0))
         (src-base-va (if (= in-place 1)
                          *amr-up-in-place-va*
                          (+ (block-address +am-card+ *amr-bo-up*) at))))
    (declare (type u8 in-place) (type u64 src-base-va))
    (when (= in-place 1)
      (setq *amr-up-in-place* 0))
    (if (and (= x 0) (= w *amr-mem-w*) (= *amr-mem-w* 1024) (<= (+ y h) *amr-mem-h*) (<= h 4096))
        ;; Full-row 4 KiB chunk path (PS1 & PS2 VRAM: 1024 texels x 4 bytes = 4096 bytes/row == 1 chunk/row)
        (let* ((mem-va (block-address +am-card+ *amr-bo-mem*))
               (row-up-bytes (if (= *amr-mem-bits* 32) 4096 2048))
               (vram-addr (ash (wrap 64 y) gputrack:+gputrack-chunk-shift+))
               (vram-bytes (ash (wrap 64 h) gputrack:+gputrack-chunk-shift+))
               (end-c (+ y h)))
          (declare (type u32 row-up-bytes end-c)
                   (type u64 mem-va vram-addr vram-bytes))
          (gputrack:gputrack-mark-cpu-write tr vram-addr vram-bytes)
          (when (> end-c *amr-track-hi*)
            (setq *amr-track-hi* end-c))
          (bufplan-read-case (:amdgpu upload :row-hash)
            (:in-place
             (when (= in-place 0)
               (let ((up-m *amr-bo-up*)
                     (row-up-words (ash row-up-bytes -2)))
                 (declare (type u32 up-m row-up-words))
                 (dotimes (r h)
                   (let* ((c (+ y r))
                          (digest (amr-hash-upload-row up-m (+ at (* r row-up-bytes)) row-up-words)))
                     (declare (type u32 c) (type u64 digest))
                     (when (= (gputrack:gputrack-check-chunk-hash tr c digest) 0)
                       (setf (aref *amr-chunk-hashes* r) digest)))))))
            (:drop nil))
          (let ((cursor y) (split 0) (run-idx 0))
            (declare (type u32 cursor split run-idx))
            (loop while (< cursor end-c)
                  do (let ((cnt (gputrack:gputrack-next-upload-range tr cursor 0 gputrack:+gt-coalesce-any+)))
                       (declare (type u32 cnt))
                       (when (= cnt 0) (return))
                       (let ((first (gputrack:gt-range-first tr)))
                         (declare (type u32 first))
                         (when (>= first end-c) (return))
                         (let* ((run (min cnt (- end-c first)))
                                (rel-y (- first y))
                                (src-va (+ src-base-va (* rel-y row-up-bytes)))
                                (copy-bytes (wrap 64 (* (wrap 64 run) row-up-bytes)))
                                (disjoint (if (> run-idx 0) 1 0))
                                (ok 0))
                           (declare (type u32 run rel-y ok) (type u8 disjoint) (type u64 src-va copy-bytes))
                           (bufplan-copy-case (:amdgpu gs-rows-up copy-bytes)
                             (:rect
                              (setq ok (amr-record-rect-copy src-va mem-va
                                                             0 0 0 first w run w *amr-mem-w* disjoint)))
                             (:dma (amr-not-written "CP DMA copy on compute ring"))
                             (:inline (amr-not-written "inline command-stream write of rows")))
                           (setq run-idx (+ run-idx 1))
                           (when (= ok 1)
                             (when (= in-place 1)
                               (setq *amr-ib-uses-userptr* 1))
                             (when (= in-place 0)
                               (setq *amr-slot-up-bytes* (+ *amr-slot-up-bytes* copy-bytes)))
                             (when (and (= in-place 0) (= (amr-at-in-slot-p at *amr-slot*) 0))
                               (setq split 1))
                             (let ((fence (gputrack:gt-next-fence tr)))
                               (declare (type u64 fence))
                               (when (= in-place 1)
                                 (let ((p0 (ash first -1))
                                       (p1 (min 512 (ash (+ first run 1) -1))))
                                   (declare (type u32 p0 p1))
                                   (loop for p of-type u32 from p0 below p1 do
                                     (setf (aref *amr-page-up-fence* p) fence))))
                               (bufplan-read-case (:amdgpu upload :row-hash)
                                 (:in-place
                                  (if (= in-place 0)
                                      (dotimes (k run)
                                        (gputrack:gputrack-chunk-uploaded-hash tr (+ first k) fence
                                                                               (aref *amr-chunk-hashes* (+ rel-y k))))
                                      (gputrack:gputrack-mark-uploaded tr
                                                                       (ash (wrap 64 first) gputrack:+gputrack-chunk-shift+)
                                                                       (ash (wrap 64 run) gputrack:+gputrack-chunk-shift+)
                                                                       fence 0)))
                                 (:drop
                                  (gputrack:gputrack-mark-uploaded tr
                                                                   (ash (wrap 64 first) gputrack:+gputrack-chunk-shift+)
                                                                   (ash (wrap 64 run) gputrack:+gputrack-chunk-shift+)
                                                                   fence 0))))
                             (setq *amr-uploads* (+ *amr-uploads* 1)))
                           (setq cursor (+ first run))))))
            (bufplan-ring-case (:amdgpu ib)
              (:slots
               (when (/= split 0)
                 (present-raster-flush)))
              (:bytes nil))))
        ;; General sub-rectangle upload: track bounding VRAM chunks without hashing partial chunks
        (let* ((vram-addr (wrap 64 (* (+ (* y *amr-mem-w*) x) 4)))
               (vram-end (wrap 64 (* (+ (* (+ y (- h 1)) *amr-mem-w*) x w) 4)))
               (vram-bytes (if (> vram-end vram-addr) (- vram-end vram-addr) 0)))
          (declare (type u64 vram-addr vram-end vram-bytes))
          (when (> vram-bytes 0)
            (gputrack:gputrack-mark-cpu-write tr vram-addr vram-bytes)
            (let ((end-c (wrap 32 (ash (+ vram-end 4095) (- gputrack:+gputrack-chunk-shift+)))))
              (declare (type u32 end-c))
              (when (> end-c *amr-track-hi*)
                (setq *amr-track-hi* (min end-c (gputrack:gt-chunk-count tr))))))
          (let ((copy-bytes (wrap 64 (* (wrap 64 w) (wrap 64 h) (if (= *amr-mem-bits* 32) 4 2))))
                (ok 0))
            (declare (type u64 copy-bytes) (type u32 ok))
            (bufplan-copy-case (:amdgpu gs-rows-up copy-bytes)
              (:rect
               (setq ok (amr-record-rect-copy src-base-va
                                              (block-address +am-card+ *amr-bo-mem*)
                                              0 0 x y w h w *amr-mem-w* 0)))
              (:dma (amr-not-written "CP DMA copy on compute ring"))
              (:inline (amr-not-written "inline command-stream write of rows")))
            (when (= ok 1)
              (when (= in-place 1)
                (setq *amr-ib-uses-userptr* 1))
              (when (= in-place 0)
                (setq *amr-slot-up-bytes* (+ *amr-slot-up-bytes* copy-bytes)))
              (when (> vram-bytes 0)
                (gputrack:gputrack-mark-uploaded tr vram-addr vram-bytes (gputrack:gt-next-fence tr) 0))
              (setq *amr-uploads* (+ *amr-uploads* 1))
              (bufplan-ring-case (:amdgpu ib)
                (:slots
                 (when (and (= in-place 0) (= (amr-at-in-slot-p at *amr-slot*) 0))
                   (present-raster-flush)))
                (:bytes nil)))))))
  nil)

(defun present-raster-read (x y w h)
  "copy rectangle (X, Y, W, H) from VRAM local memory into GTT readback BO, submit, and wait ONLY on
   the range's last writer fence (not the newest unrelated submission) -> 0 or -1"
  (declare (type u32 x y w h))
  (when (or (= *amr-open* 0) (= *am-gpu* 0) (= w 0) (= h 0))
    (return-from present-raster-read -1))
  (let ((bytes (* (if (= *amr-mem-bits* 32) 4 2) w h)))
    (declare (type u32 bytes))
    (when (> bytes *amr-rb-bytes*)
      (return-from present-raster-read -1))
    (when (= (amr-ensure-slot) 0)
      (return-from present-raster-read -1))
    (amr-flush-gpu-vram-writes)
    (let* ((tr gputrack:*gputrack*)
           (vram-addr (wrap 64 (* (+ (* y *amr-mem-w*) x) 4)))
           (vram-end (wrap 64 (* (+ (* (+ y (- h 1)) *amr-mem-w*) x w) 4)))
           (vram-bytes (if (> vram-end vram-addr) (- vram-end vram-addr) 0)))
      (declare (type u64 vram-addr vram-end vram-bytes))
      (when (= (amr-record-rect-copy-k (if (= *amr-mem-bits* 16) +amr-copy16r-off+ +amr-copy32-off+)
                                       (block-address +am-card+ *amr-bo-mem*)
                                       (block-address +am-card+ *amr-bo-rb*)
                                       x y 0 0 w h *amr-mem-w* w 4 0)
               0)
        (return-from present-raster-read -1))
      (setq *amr-reads* (+ *amr-reads* 1) *amr-slot-up-only* 0)
      (let ((f (amr-submit-async-range +gcr-gl2-wb-inv+ (block-address +am-card+ *amr-bo-rb*) (wrap 64 (* w h 4)))))
        (declare (type u64 f))
        (when (= f 0)
          (return-from present-raster-read -1))
        (setq *amr-rb-fence* f)
        (when (> vram-bytes 0)
          (gputrack:gputrack-mark-gpu-read tr vram-addr vram-bytes f))
        ;; Wait ONLY on the range's writer fence F (resolved via *amr-sub-seq*, never newer unrelated fences)
        (let ((ok (if (> vram-bytes 0)
                      (gputrack:gputrack-sync-range tr vram-addr vram-bytes)
                      (gputrack:gputrack-wait-for-fence tr f))))
          (declare (type u32 ok))
          (when (= ok 0)
            (am-gpu-failed)
            (return-from present-raster-read -1))
          (amr-drain-retired-shows)
          (when (> vram-bytes 0)
            (gputrack:gputrack-mark-downloaded tr vram-addr vram-bytes 0))
          0)))))

(defun present-raster-read-pages (words first n)
  "read back N GS pages (FIRST..FIRST+N-1) from VRAM directly into WORDS via USERPTR when bufplan selects
   :in-place, else via GTT readback BO + span copy; waits ONLY on the range's writer fence -> 0 or -1"
  (declare (type (simple-array u32 (1048576)) words) (type u32 first n))
  (when (or (= *amr-open* 0) (= *am-gpu* 0) (= n 0) (> (+ first n) 512))
    (return-from present-raster-read-pages -1))
  (let ((bytes (wrap 64 (* (wrap 64 n) 8192))))
    (declare (type u64 bytes))
    (bufplan-copy-case (:amdgpu gs-pages-back bytes)
      (:word
       (if (/= (present-raster-read 0 (* 2 first) 1024 (* 2 n)) 0)
           -1
           (progn (present-raster-get-span 0 words (* first 2048) (* n 2048)) 0)))
      (:span
       (if (/= (present-raster-read 0 (* 2 first) 1024 (* 2 n)) 0)
           -1
           (progn (present-raster-get-span 0 words (* first 2048) (* n 2048)) 0)))
      (:in-place
       (if (= (amr-ensure-userptr words) 0)
           ;; Fallback when userptr import is unavailable
           (if (/= (present-raster-read 0 (* 2 first) 1024 (* 2 n)) 0)
               -1
               (progn (present-raster-get-span 0 words (* first 2048) (* n 2048)) 0))
           (let ((t0 (host-amdgpu-now-ns)))
             (declare (type u64 t0))
             (when (= (amr-ensure-slot) 0)
               (return-from present-raster-read-pages -1))
             (amr-flush-gpu-vram-writes)
             (let* ((tr gputrack:*gputrack*)
                    (vram-addr (ash (wrap 64 first) 13))
                    (dst-va (+ *amr-userptr-va* vram-addr)))
               (declare (type u64 vram-addr dst-va))
               (when (= (amr-record-rect-copy-k +amr-copy32-off+
                                                (block-address +am-card+ *amr-bo-mem*)
                                                dst-va
                                                0 (* 2 first) 0 0 1024 (* 2 n) *amr-mem-w* 1024 4 0)
                        0)
                 (return-from present-raster-read-pages -1))
               (setq *amr-ib-uses-userptr* 1
                     *amr-reads* (+ *amr-reads* 1)
                     *amr-slot-up-only* 0)
               (let ((f (amr-submit-async-range +gcr-gl2-wb-inv+ dst-va bytes)))
                 (declare (type u64 f))
                 (when (= f 0)
                   (return-from present-raster-read-pages -1))
                 (setq *amr-rb-fence* f)
                 (gputrack:gputrack-mark-gpu-read tr vram-addr bytes f)
                 (when (= (gputrack:gputrack-sync-range tr vram-addr bytes) 0)
                   (am-gpu-failed)
                   (return-from present-raster-read-pages -1))
                 (amr-drain-retired-shows)
                 (gputrack:gputrack-mark-downloaded tr vram-addr bytes 0)
                 ;; Non-coherent host obligation (:inv-before-cpu-read); compiles to nil on snooped x86 GTT
                 (when (bufplan-copy-obliged (:amdgpu gs-pages-back) :inv-before-cpu-read)
                   nil)
                 (let ((t1 (host-amdgpu-now-ns)))
                   (declare (type u64 t1))
                   (bufplan-sample (:amdgpu gs-pages-back :in-place) bytes (if (>= t1 t0) (- t1 t0) 0)))
                 0))))))))

(defun present-raster-read-older-pages (words want older)
  "read back ONLY contiguous runs of GS pages where WANT[p]=1 and OLDER[p]=1 (:older-pages-only obligation),
   never overwriting pages newer on the CPU and ending lo..hi over-fetch; under :in-place writes all runs
   directly into imported WORDS in a single submission and waits on its writer fence -> 0 or -1"
  (declare (type (simple-array u32 (1048576)) words)
           (type (simple-array u8 (512)) want older))
  (when (or (= *amr-open* 0) (= *am-gpu* 0))
    (return-from present-raster-read-older-pages -1))
  (let ((total-pages 0))
    (declare (type u32 total-pages))
    (dotimes (p 512)
      (when (and (= (aref want p) 1) (= (aref older p) 1))
        (setq total-pages (+ total-pages 1))))
    (when (= total-pages 0)
      (return-from present-raster-read-older-pages 0))
    (let ((total-bytes (wrap 64 (* (wrap 64 total-pages) 8192))))
      (declare (type u64 total-bytes))
      (if (and (bufplan-copy-obliged (:amdgpu gs-pages-back) :older-pages-only)
               (bufplan-copy-case (:amdgpu gs-pages-back total-bytes)
                 (:word nil) (:span nil) (:in-place t))
               (= (amr-ensure-userptr words) 1))
          ;; Batched in-place readback of ONLY wanted & CPU-older runs in one GPU submission
          (let ((t0 (host-amdgpu-now-ns))
                (tr gputrack:*gputrack*)
                (p 0)
                (min-va 0)
                (max-end 0))
            (declare (type u64 t0 min-va max-end) (type u32 p))
            (when (= (amr-ensure-slot) 0)
              (return-from present-raster-read-older-pages -1))
            (amr-flush-gpu-vram-writes)
            (let ((run-idx 0))
              (declare (type u32 run-idx))
              (loop while (< p 512) do
                (if (and (= (aref want p) 1) (= (aref older p) 1))
                    (let ((q p))
                      (declare (type u32 q))
                      (loop while (and (< q 512) (= (aref want q) 1) (= (aref older q) 1)) do
                        (setq q (+ q 1)))
                      (let* ((run (- q p))
                             (vram-addr (ash (wrap 64 p) 13))
                             (run-bytes (ash (wrap 64 run) 13))
                             (dst-va (+ *amr-userptr-va* vram-addr))
                             (dst-end (+ dst-va run-bytes))
                             (disjoint (if (> run-idx 0) 1 0)))
                        (declare (type u32 run) (type u8 disjoint) (type u64 vram-addr run-bytes dst-va dst-end))
                        (when (= (amr-record-rect-copy-k +amr-copy32-off+
                                                         (block-address +am-card+ *amr-bo-mem*)
                                                         dst-va
                                                         0 (* 2 p) 0 0 1024 (* 2 run) *amr-mem-w* 1024 4 disjoint)
                                 0)
                          (return-from present-raster-read-older-pages -1))
                        (when (= run-idx 0) (setq min-va dst-va))
                        (when (> dst-end max-end) (setq max-end dst-end))
                        (setq *amr-ib-uses-userptr* 1
                              run-idx (+ run-idx 1)))
                      (setq p q))
                    (setq p (+ p 1)))))
            (setq *amr-reads* (+ *amr-reads* 1) *amr-slot-up-only* 0)
            (let ((f (if (> max-end min-va)
                         (amr-submit-async-range +gcr-gl2-wb-inv+ min-va (- max-end min-va))
                         (amr-submit-async +gcr-gl2-wb+))))
              (declare (type u64 f))
              (when (= f 0)
                (return-from present-raster-read-older-pages -1))
              (setq *amr-rb-fence* f)
              (setq p 0)
              (loop while (< p 512) do
                (if (and (= (aref want p) 1) (= (aref older p) 1))
                    (let ((q p))
                      (declare (type u32 q))
                      (loop while (and (< q 512) (= (aref want q) 1) (= (aref older q) 1)) do
                        (setq q (+ q 1)))
                      (gputrack:gputrack-mark-gpu-read tr (ash (wrap 64 p) 13) (ash (wrap 64 (- q p)) 13) f)
                      (setq p q))
                    (setq p (+ p 1))))
              (when (= (gputrack:gputrack-wait-for-fence tr f) 0)
                (am-gpu-failed)
                (return-from present-raster-read-older-pages -1))
              (amr-drain-retired-shows)
              (setq p 0)
              (loop while (< p 512) do
                (if (and (= (aref want p) 1) (= (aref older p) 1))
                    (let ((q p))
                      (declare (type u32 q))
                      (loop while (and (< q 512) (= (aref want q) 1) (= (aref older q) 1)) do
                        (setf (aref older q) 0)
                        (setq q (+ q 1)))
                      (gputrack:gputrack-mark-downloaded tr (ash (wrap 64 p) 13) (ash (wrap 64 (- q p)) 13) 0)
                      (setq p q))
                    (setq p (+ p 1))))
              (when (bufplan-copy-obliged (:amdgpu gs-pages-back) :inv-before-cpu-read)
                nil)
              (let ((t1 (host-amdgpu-now-ns)))
                (declare (type u64 t1))
                (bufplan-sample (:amdgpu gs-pages-back :in-place) total-bytes (if (>= t1 t0) (- t1 t0) 0)))
              0))
          ;; Per-run fallback (still respects :older-pages-only without lo..hi over-fetch)
          (let ((p 0))
            (declare (type u32 p))
            (loop while (< p 512) do
              (if (and (= (aref want p) 1) (= (aref older p) 1))
                  (let ((q p))
                    (declare (type u32 q))
                    (loop while (and (< q 512) (= (aref want q) 1) (= (aref older q) 1)) do
                      (setf (aref older q) 0)
                      (setq q (+ q 1)))
                    (when (/= (present-raster-read-pages words p (- q p)) 0)
                      (return-from present-raster-read-older-pages -1))
                    (setq p q))
                  (setq p (+ p 1))))
            0)))))

(defun present-raster-get (at bytes)
  "read 2-byte or 4-byte little-endian value from GTT readback BO at byte offset AT"
  (declare (type u32 at bytes))
  (when (or (= *amr-open* 0) (> (+ at bytes) *amr-rb-bytes*))
    (return-from present-raster-get 0))
  (let ((m *amr-bo-rb*))
    (declare (type u32 m))
    (if (= bytes 2)
        (let ((w (block-read32 +am-card+ m (logand at #xFFFFFFFC))))
          (declare (type u32 w))
          (if (= (logand at 2) 0) (logand w #xFFFF) (ldb (byte 16 16) w)))
        (block-read32 +am-card+ m at))))

(defun present-raster-get-span (at words from count)
  "copy COUNT 32-bit words from GTT readback BO at byte offset AT into WORDS[FROM..], via the plan of gs-pages-back"
  (declare (type u32 at from count) (type (simple-array u32 (1048576)) words))
  (when (and (= *amr-open* 1) (> count 0))
    (let* ((m *amr-bo-rb*)
           (bytes (wrap 64 (* (wrap 64 count) 4))))
      (declare (type u32 m) (type u64 bytes))
      (when (<= (+ (wrap 64 at) bytes) *amr-rb-bytes*)
        (let ((t0 (host-amdgpu-now-ns)))
          (declare (type u64 t0))
          (bufplan-copy-case (:amdgpu gs-pages-back bytes)
            (:word
             (dotimes (i count)
               (setf (aref words (+ from i)) (block-read32 +am-card+ m (+ at (* i 4)))))
             (let ((t1 (host-amdgpu-now-ns)))
               (declare (type u64 t1))
               (bufplan-sample (:amdgpu gs-pages-back :word) bytes (if (>= t1 t0) (- t1 t0) 0))))
            (:span
             (host-amdgpu-map-get-span (amr-map m) at words from count)
             (let ((t1 (host-amdgpu-now-ns)))
               (declare (type u64 t1))
               (bufplan-sample (:amdgpu gs-pages-back :span) bytes (if (>= t1 t0) (- t1 t0) 0))))
            (:in-place
             ;; Legacy 2-step caller (present-raster-read + present-raster-get-span): copy out of readback BO
             (host-amdgpu-map-get-span (amr-map m) at words from count)
             (let ((t1 (host-amdgpu-now-ns)))
               (declare (type u64 t1))
               (bufplan-sample (:amdgpu gs-pages-back :span) bytes (if (>= t1 t0) (- t1 t0) 0)))))))))
  nil)

;;; ---- picture output, pipelined frame presentation & deferred FNV-1a RGB hashing ------------------

(defun amr-prepare-scanout (s w h)
  "PR 8 (:scanout-linear): acquire window scanout buffer S for W x H and import its dma-buf as a VM-mapped
   amdgpu BO so the picture shader writes it directly (zero copy) -> target GPU VA, or 0 on fallback"
  (declare (type u32 s w h))
  (let ((fd (host-scr-scanout-get s w h (amr-out-fourcc) 0)))
    (declare (type s32 fd))
    (when (< fd 0)
      (return-from amr-prepare-scanout 0))
    (let ((stride (wrap 32 (host-scr-scanout-info s 0)))
          (off    (wrap 32 (host-scr-scanout-info s 1)))
          (mod    (host-scr-scanout-info s 2))
          (sz     (host-scr-scanout-info s 3)))
      (declare (type u32 stride off) (type u64 mod sz))
      (when (or (/= mod 0) (/= stride (* w 4)) (= sz 0))
        (return-from amr-prepare-scanout 0))
      (unless (and (/= (aref *amr-scanout-bo* s) 0)
                   (= (aref *amr-scanout-fd* s) fd)
                   (= (aref *amr-scanout-w* s) w)
                   (= (aref *amr-scanout-h* s) h))
        (when (/= (aref *amr-scanout-bo* s) 0)
          (amr-wait-all)
          (block-close +am-card+ (aref *amr-scanout-bo* s))
          (setf (aref *amr-scanout-bo* s) 0 (aref *amr-scanout-fd* s) -1))
        (let ((bo (amr-taken (amdgpu-bo-import-dmabuf (am-device) fd sz
                                           (logior (amdgpu-const "AMDGPU_VM_PAGE_READABLE")
                                                   (amdgpu-const "AMDGPU_VM_PAGE_WRITEABLE"))))))
          (declare (type u32 bo))
          (when (= bo 0)
            (return-from amr-prepare-scanout 0))
          (setf (aref *amr-scanout-bo* s) bo
                (aref *amr-scanout-fd* s) fd
                (aref *amr-scanout-off* s) off
                (aref *amr-scanout-w* s) w
                (aref *amr-scanout-h* s) h)))
      (+ (block-address +am-card+ (aref *amr-scanout-bo* s)) (aref *amr-scanout-off* s)))))

(defun present-raster-output (w h)
  "prepare the active frame output slice's W x H linear RGBA8 BO (or imported scanout target VA under PR 8
   :scanout-linear) for binding 2 before dispatch -> 1, or 0"
  (declare (type u32 w h))
  (when (or (= *amr-open* 0) (= *am-gpu* 0) (= w 0) (= h 0) (> (* w h 4) *amr-pic-slot-bytes*))
    (return-from present-raster-output 0))
  (when (= (amr-ensure-out-slot) 0)
    (return-from present-raster-output 0))
  (let* ((s *amr-slot*)
         (pic-off (gputrack:gputrack-slot-pic-off gputrack:*gputrack* s))
         (fallback-va (+ (block-address +am-card+ *amr-bo-out*) pic-off))
         (target-va 0))
    (declare (type u32 s pic-off) (type u64 fallback-va target-va))
    (setf (aref *amr-slot-scanout* s) 0)
    (bufplan-case (:amdgpu gs-picture :screen)
      (:scanout-tiled (amr-not-written "AMD tiled scanout shader"))
      (:scanout-linear
       (setq target-va (amr-prepare-scanout s w h))
       (when (/= target-va 0)
         (setf (aref *amr-slot-scanout* s) 1)))
      (:dmabuf nil)
      (:shm nil)
      (:today nil))
    (setq *amr-out-w* w
          *amr-out-h* h
          *amr-last-out-off* pic-off
          *amr-cur-out-va* (if (/= target-va 0) target-va fallback-va)))
  1)

(defun present-raster-hash-rgb (image w h)
  "flush pending dispatches with L2 writeback, wait for all in-flight slots (retiring older deferred
   hashes in FIFO order), and return the 64-bit FNV-1a RGB hash of W x H RGBA8 pixels"
  (declare (type u32 image w h))
  (when (or (= *amr-open* 0) (= image 0) (= w 0) (= h 0) (> (* w h 4) *amr-pic-slot-bytes*))
    (return-from present-raster-hash-rgb 0))
  (let ((pic-off *amr-last-out-off*))
    (declare (type u32 pic-off))
    (when (> *amr-pending* 0)
      (setq pic-off (gputrack:gputrack-slot-pic-off gputrack:*gputrack* *amr-slot*))
      (let ((f (amr-submit-async-range +gcr-gl2-wb-inv+
                                       (+ (block-address +am-card+ *amr-bo-out*) pic-off)
                                       (wrap 64 (* w h 4)))))
        (declare (type u64 f))
        (when (= f 0)
          (return-from present-raster-hash-rgb 0))
        (bufplan-ring-case (:amdgpu ib)
          (:slots nil)
          (:bytes
           (when (/= (gputrack:gt-slot-acquired gputrack:*gputrack*) 0)
             (setf (aref *amr-slot-seq* *amr-slot*) *amr-seq*)
             (gputrack:gputrack-frame-bind-fence gputrack:*gputrack* *amr-slot* f))))))
    (when (= (amr-wait-all) 0)
      (return-from present-raster-hash-rgb 0))
    (setq *amr-last-out-off* pic-off)
    (amr-hash-rgb-at pic-off w h)))

(defun present-raster-hash-later (image w h)
  "defer the FNV-1a RGB hash of picture IMAGE (W x H) until the active slot retires -> 0, or -1"
  (declare (type u32 image w h))
  (when (or (= *amr-open* 0) (= *am-gpu* 0) (= image 0) (= w 0) (= h 0)
            (= *amr-pending* 0) (> (* w h 4) *amr-pic-slot-bytes*))
    (return-from present-raster-hash-later -1))
  (let ((s *amr-slot*))
    (declare (type u32 s))
    (when (/= (aref *amr-slot-hash-set* s) 0)
      (return-from present-raster-hash-later -1))
    (setf (aref *amr-slot-hash-set* s) 1)
    ;; the run asks for frame hashes: the class where the plan fuses them into the screen's copy
    (bufplan-set-class :amdgpu :frame-hashes 1)
    (gputrack:gputrack-slot-defer-hash gputrack:*gputrack* s w h)
    0))

(defun present-raster-hashes ()
  "number of completed deferred RGB picture hashes available in strict FIFO order"
  (if (= *amr-open* 0) 0 (gputrack:gputrack-hashes-ready gputrack:*gputrack*)))

(defun present-raster-hash-take ()
  "pop the oldest completed deferred RGB picture hash (0 when empty)"
  (if (= *amr-open* 0) 0 (gputrack:gputrack-hash-take gputrack:*gputrack*)))

(defun present-raster-hashes-settle ()
  "submit any pending work and wait for every in-flight slot so all deferred hashes and shows finish"
  (when (= *amr-open* 1)
    (when (> *amr-pending* 0)
      (let ((f (amr-submit-async +gcr-gl2-wb+)))
        (declare (type u64 f))
        (bufplan-ring-case (:amdgpu ib)
          (:slots nil)
          (:bytes
           (when (and (/= f 0) (/= (gputrack:gt-slot-acquired gputrack:*gputrack*) 0))
             (setf (aref *amr-slot-seq* *amr-slot*) *amr-seq*)
             (gputrack:gputrack-frame-bind-fence gputrack:*gputrack* *amr-slot* f))))))
    (gputrack:gputrack-hashes-settle gputrack:*gputrack*)
    (amr-drain-retired-shows))
  nil)

(defun present-frame-end (p image)
  "end the frame, submitting pending dispatches asynchronously onto the ring (no WAIT_CS
   stall), and scheduling IMAGE (0: black) for FIFO presentation when its frame output slice retires"
  (declare (type present p) (type u32 image) (ignore p))
  (when (= *amr-open* 0)
    (present-show-black)
    (return-from present-frame-end nil))
  (gputrack:gputrack-next-epoch gputrack:*gputrack*)
  (if (> *amr-pending* 0)
      (let* ((s *amr-slot*)
             (has-img (if (and (/= image 0) (> *amr-out-w* 0) (> *amr-out-h* 0)) 1 0))
             (f (if (and (= has-img 1) (/= *amr-cur-out-va* 0))
                    (amr-submit-async-range +gcr-gl2-wb-inv+ *amr-cur-out-va*
                                            (wrap 64 (* *amr-out-w* *amr-out-h* 4)))
                    (amr-submit-async +gcr-gl2-wb+))))
        (declare (type u32 s has-img) (type u64 f))
        (if (= f 0)
            (present-show-black)
            (progn
              (bufplan-ring-case (:amdgpu ib)
                (:slots nil)
                (:bytes
                 (when (= (gputrack:gt-slot-acquired gputrack:*gputrack*) 0)
                   (when (= (amr-ensure-out-slot) 0)
                     (present-show-black)
                     (return-from present-frame-end nil))
                   (setq s *amr-slot*))
                 (setf (aref *amr-slot-seq* s) *amr-seq*)
                 (gputrack:gputrack-frame-bind-fence gputrack:*gputrack* s f)))
              (setq *amr-last-out-off* (gputrack:gputrack-slot-pic-off gputrack:*gputrack* s))
              (setf (aref *amr-slot-show-pending* s) (if (= has-img 1) 1 2)
                    (aref *amr-slot-show-fence* s) f
                    (aref *amr-slot-show-w* s) *amr-out-w*
                    (aref *amr-slot-show-h* s) *amr-out-h*))))
      ;; Nothing pending in the active slot (e.g. synchronous present-raster-hash-rgb already settled it)
      (if (and (/= image 0) (> *amr-out-w* 0) (> *amr-out-h* 0))
          (progn (amr-show-picture *amr-slot* *amr-last-out-off* *amr-out-w* *amr-out-h* 0) nil)
          (present-show-black)))
  (when (and (/= *amr-bo-recs* 0) (> *amr-recs-slot-bytes* 0))
    (let* ((n (max 1 (gputrack:gt-slot-count gputrack:*gputrack*)))
           (next (mod (+ *amr-recs-cur-slot* 1) n)))
      (declare (type u32 n next))
      (amr-recs-switch-slot next)))
  nil)

(defun present-am-raster-close ()
  "settle in-flight ring slots, print amdgpu rasterizer counts, and release raster BOs on close when opened"
  (when (= *amr-open* 1)
    (present-raster-hashes-settle)
    (present-raster-status)
    (amr-bo-free-all))
  nil)

(defun present-raster-status ()
  "print amdgpu rasterizer counts"
  (let ((tr gputrack:*gputrack*))
    (host-write-string "present: amdgpu raster: pipelines ") (host-write-udec *amr-npipes*)
    (host-write-string ", dispatches ") (host-write-udec *amr-dispatches*)
    (host-write-string ", submissions ") (host-write-udec *amr-submits*)
    (host-write-string " (early ") (host-write-udec *amr-early*) (host-write-string ")")
    (host-write-string ", uploads ") (host-write-udec *amr-uploads*)
    (host-write-string ", reads ") (host-write-udec *amr-reads*)
    (host-write-string ", outputs ") (host-write-udec *amr-outputs*)
    (host-write-string ", ring ") (host-write-udec (gputrack:gt-slot-count tr))
    (host-write-string " slots, waits ") (host-write-udec (gputrack:gt-waits tr))
    (host-write-string ", hash-skips ") (host-write-udec (gputrack:gt-hash-skips tr))
    (host-newline))
  nil)
