;;;; cost.lisp - declarative RSX (NV47/G71) cost model, pass-host, and Cell topology cost composition.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Models the RSX (NV47/G71-derived GPU at 500 MHz core, 256 MiB GDDR3 at 22.4 GB/s,
;;;; 8 vertex units, 24 fragment units, 8 ROPs, FlexIO bridge to XDR main RAM):
;;;;   - Core cost model RSX-NV47 (:isa :rsx :role :gpu :unit :clock), registered without
;;;;     clobbering the build's *COST-GPU* (stored in *RSX-COST*).
;;;;   - Pass-planner host model (DEFINE-PASS-HOST :rsx) for core's DAG pass/barrier planner
;;;;     (src/core/passplan.lisp): IMR architecture with 3D (NV4097), 2D (NV3062/3089/308A),
;;;;     and DMA copy (NV0039) engines plus surgical cache-invalidation and semaphore barriers.
;;;;   - Bidirectional RSX method, state-change, op, and shader cost queries (RSX-STATE-CHANGE-PLAN,
;;;;     RSX-OP-PLAN, RSX-VP-INSN-COST, RSX-FP-INSN-COST).
;;;;   - Shared Cell interconnect contention model (DEFCONTEND CELL-BUS: XDR, EIB, FlexIO, GDDR3)
;;;;     and Cell heterogeneous topology cost composition (CELL-TOPOLOGY-COST, CELL-TRANSFER-COST-NS,
;;;;     CELL-SYNC-COST-NS, CELL-DOMAIN-WORK-COST-NS, CELL-BEST-DOMAIN), derived strictly from the
;;;;     registered CELL-PPU, CELL-SPU, and RSX-NV47 declarative cost models.

(in-package :isa.rsx)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *rsx-cost* nil "the RSX cost model symbol (RSX-NV47)")

  (defun register-rsx-cost (name unit doc props rows)
    "Register an RSX cost model in core without clobbering the build's *COST-GPU*."
    (let ((gpu *cost-gpu*))
      (core::register-cost-model name :rsx :gpu unit doc props rows)
      (setq *cost-gpu* gpu *rsx-cost* name)
      name))

  (register-rsx-cost
   'rsx-nv47 :clock
   "RSX (NV47/G71 at 500 MHz, 8 VP / 24 FP / 8 ROP, 256 MiB GDDR3 at 22.4 GB/s, FlexIO to XDR)"
   '(:clock-mhz 500
     :mem-clock-mhz 650
     :gddr3-bytes 268435456
     :gddr3-bw-mbps 22400
     ;; Asymmetric FlexIO / host-to-VRAM bandwidths (MB/s; GDDR3 readback calibrated from
     ;; real 79.8 MHz mftb silicon measurement: 64 KiB uncached readback = 8,592.4 us / 7.63 MB/s)
     :xdr-read-mbps 20000
     :xdr-write-mbps 15000
     :ppu-gddr3-read-mbps 8
     :ppu-gddr3-write-mbps 4000
     ;; Pipeline widths
     :vertex-units 8
     :fragment-units 24
     :rops 8
     :pixels-per-clock 8
     :clear-pixels-per-clock 16
     ;; Submission and synchronization latencies (ns, calibrated from 79.8 MHz mftb W4 silicon
     ;; mixed-frame clear + NV0039 copy + backend label round-trip: 54.6-57.5 us wall-clock)
     :fifo-submit-ns 25000
     :fence-sync-ns 12000
     :wait-idle-ns 35000
     :dma-setup-ns 4000
     ;; Domain descriptor for heterogeneous DAG solvers
     :domain :rsx
     :capabilities (:raster :fragment :vertex :blit :clear :dma-copy :texture :rop :fp16-vec)
     :local-memory :gddr3
     :local-capacity-bytes 268435456
     :backing-memory :xdr)
   '(;; FIFO method write (1 clock = 2 ns)
     (:method      (:x 1    1.0    1 "FIFO"  :est))
     ;; Vertex program units (8 VP units, dual-issue vec + sca)
     (:vp-vec      (:x 4    0.125  1 "VP-V"  :nv47))
     (:vp-sca      (:x 4    0.125  1 "VP-S"  :nv47))
     (:vp-txl      (:x 24   0.5    1 "VP-T"  :est))
     ;; Fragment program units (24 FP units; FP16 half runs at 2x throughput on NV47)
     (:fp-alu      (:x 4    0.042  1 "FP"    :nv47))
     (:fp-half     (:x 4    0.021  1 "FP16"  :nv47))
     (:fp-tex      (:x 32   0.125  1 "TEX"   :est))
     (:fp-trans    (:x 8    0.084  1 "FP-SF" :est))
     (:fp-flow     (:x 6    0.084  1 "FP-BR" :est))
     ;; Rasterizer, ROP, 2D blitter, NV0039 DMA engine
     (:setup       (:x 4    2.0    1 "SETUP" :est))
     (:pixel       (:x 4    0.125  1 "ROP"   :nv47))
     (:clear       (:x 2    0.0625 1 "ZCULL" :nv47))
     (:blit        (:x 4    0.25   1 "2D"    :est))
     (:dma-copy    (:x 20   0.1    1 "DMA"   :est))
     ;; Surgical cache invalidation & pipeline synchronization (in 500 MHz clocks)
     (:vtx-inv     (:x 40   40.0   1 "VTX"   :est))
     (:tex-inv     (:x 60   60.0   1 "TEXL2" :est))
     (:zcull-inv   (:x 80   80.0   1 "ZCULL" :est))
     (:sem-release (:x 200  200.0  1 "PIPE"  :est))
     (:wait-idle   (:x 6000 6000.0 1 "ALL"   :est))))

  ;; Core kind -> RSX shader unit mapping (fragment pipeline baseline per invocation)
  (defcostkinds :rsx
    :rows ((:alu :fp-alu nil) (:setcc :fp-alu nil) (:shift :fp-alu nil)
           (:mul :fp-alu nil) (:mulh :fp-alu nil)
           (:div32 :fp-trans nil) (:div64 :fp-trans nil) (:bitcnt :fp-alu nil)
           (:load :fp-tex nil) (:store :pixel nil) (:branch :fp-flow nil)
           (:fadd :fp-alu nil) (:fmul :fp-alu nil) (:fma :fp-alu nil)
           (:fdiv32 :fp-trans nil) (:fdiv64 :fp-trans nil)
           (:fsqrt32 :fp-trans nil) (:fsqrt64 :fp-trans nil)
           (:fminmax :fp-alu nil) (:fcmp :fp-alu nil)
           (:fcvt :fp-alu nil) (:cvt-f2i :fp-alu nil) (:cvt-i2f :fp-alu nil)
           (:fround :fp-alu nil) (:libm :fp-trans nil)))

  ;; ---- render-pass and barrier planner host model (src/core/passplan.lisp) --------------------------
  ;;
  ;; Immediate-mode renderer (IMR) backed by 256 MiB GDDR3:
  ;;   - :graphics (NV4097 3D): draws, clears, resolves, flips
  ;;   - :2d       (NV3062/NV3089/NV308A): scaled/unscaled 2D blits, swizzle uploads
  ;;   - :copy     (NV0039): linear/strided memory-to-memory DMA copies (GDDR3 <-> XDR)
  ;;   - Surgical invalidations (vertex cache file, texture L2, ZCULL, texture-read and
  ;;     back-end-write semaphore releases) avoid full NV4097_WAIT_FOR_IDLE pipeline drains.
  (define-pass-host :rsx
    :architecture :imr
    :engines ((:graphics :ops (:draw :draw-indirect :clear :clear-masked :resolve :flip)
                         :base-cost 4 :switch-cost 18 :async-with nil)
              (:2d       :ops (:copy :fill :clear :resolve :write-back)
                         :base-cost 3 :switch-cost 12 :async-with nil)
              (:copy     :ops (:copy :fill :write-back)
                         :base-cost 2 :switch-cost 8 :async-with nil))
    :pass-cost (:begin 16 :end 16 :load-ram 22 :store-ram 22 :load-clear 4
                :tile-read nil :pixel-interlock nil)
    :barriers ((:rsx-inv-vertex    :cost 10  :domains (:vertex))
               (:rsx-inv-tex-l2    :cost 14  :domains (:texture))
               (:rsx-inv-zcull     :cost 16  :domains (:depth))
               (:rsx-nv0039-notify :cost 18  :domains (:copy))
               (:rsx-tex-read-sem  :cost 20  :domains (:texture :shader))
               (:rsx-be-write-sem  :cost 26  :domains (:color :depth :copy :host))
               (:rsx-wait-for-idle :cost 160 :domains (:all))))

  ;; ---- Cell shared bus contention model (src/core/contend.lisp) -------------------------------------
  (defparameter *cell-bus-resources*
    '((:xdr    :mbps 25600  :efficiency-permille 800)
      (:eib    :mbps 204800 :efficiency-permille 900)
      (:flexio :mbps 20000  :efficiency-permille 850)
      (:gddr3  :mbps 22400  :efficiency-permille 850))
    "Cell Broadband Engine + RSX shared bus contention resources (for DEFCONTEND / core:contend).")

  (defun cell-register-contention ()
    "Register CELL-BUS in core's contention table when src/core/contend.lisp is loaded."
    (when (fboundp 'core::register-contend)
      (funcall 'core::register-contend 'cell-bus :share *cell-bus-resources*)))

  (cell-register-contention)

  ;; ---- RSX method & shader cost queries (bidirectional host planning) -------------------------------

  (defparameter *rsx-method-cost-classes*
    '((:state . 1) (:bind . 2) (:clear . 4) (:draw . 4) (:blit . 3) (:dma . 3)
      (:program . 8) (:surface . 12) (:barrier . 16) (:sync . 26) (:idle . 160))
    "Relative FIFO cost classes for RSX methods (unit: one state register write).")

  (defun rsx-method-cost-class (name)
    "Classify RSX method NAME into a relative FIFO cost class."
    (let* ((m (rsx-find-method name))
           (s (symbol-name (rmi-name m))))
      (cond
        ((string= s "NV4097_WAIT_FOR_IDLE") :idle)
        ((or (search "SEMAPHORE" s) (string= s "NV406E_SET_REFERENCE")) :sync)
        ((or (search "INVALIDATE" s) (string= s "NV4097_ZCULL_SYNC")) :barrier)
        ((or (search "DRAW_" s) (string= s "NV4097_SET_BEGIN_END") (string= s "NV4097_INLINE_ARRAY")) :draw)
        ((search "CLEAR_SURFACE" s) :clear)
        ((string= s "NV0039_BUFFER_NOTIFY") :dma)
        ((or (string= s "NV3089_IMAGE_IN") (string= s "NV308A_COLOR")) :blit)
        ((or (search "SHADER_PROGRAM" s) (search "TRANSFORM_PROGRAM" s)) :program)
        ((search "SET_SURFACE_" s) :surface)
        ((or (search "SET_CONTEXT_DMA" s) (search "OFFSET" s) (search "ADDRESS" s)) :bind)
        (t :state))))

  (defun rsx-method-cost (name)
    "Relative FIFO cost of issuing one write to RSX method NAME."
    (or (cdr (assoc (rsx-method-cost-class name) *rsx-method-cost-classes*)) 1))

  (defun rsx-state-change-plan (fields)
    "Cheapest RSX methods to realize abstract core:gfx state changes FIELDS ((group field) ...).
     Mirrors VK-STATE-CHANGE-PLAN in the reverse (host-RSX) direction.
     -> (:cost N :methods (name ...) :unmapped ((group field) ...))"
    (let ((methods nil) (unmapped nil))
      (dolist (gf fields)
        (let* ((writers (rsx-field-writers (first gf) (second gf)))
               (best (car (stable-sort (copy-list writers) #'< :key #'rsx-method-cost))))
          (cond
            ((null best) (push gf unmapped))
            ((some (lambda (w) (member w methods)) writers) nil)
            (t (push best methods)))))
      (setq methods (nreverse methods))
      (list :cost (reduce #'+ (mapcar #'rsx-method-cost methods) :initial-value 0)
            :methods methods
            :unmapped (nreverse unmapped))))

  (defun rsx-op-plan (op &rest values)
    "Cheapest RSX method implementing core:gfx operation OP with fixed VALUES (:param val ...).
     -> (:op op :method M :cost N :fixes (...)) or (:op op :method nil :refused why)."
    (let ((best nil) (best-cost nil))
      (dolist (entry (rsx-op-commands op))
        (destructuring-bind (mname fixes) entry
          (when (loop for (k v) on values by #'cddr
                      always (let ((fv (getf fixes k :free))) (or (eq fv :free) (eql fv v))))
            (let ((c (rsx-method-cost mname)))
              (when (or (null best-cost) (< c best-cost))
                (setq best entry best-cost c))))))
      (if best
          (list :op op :method (first best) :cost best-cost :fixes (second best))
          (list :op op :method nil :refused
                (format nil "no RSX method directly invokes core:gfx op ~(~A~) with ~S" op values)))))

  (defun rsx-vp-insn-cost (insn &optional (model 'rsx-nv47))
    "-> (values cost-entry class) for a 128-bit RSX vertex program word INSN (dual-issue vec+sca)."
    (let* ((vec (vp-insn-named 'rsx-vpv insn))
           (sca (vp-insn-named 'rsx-vps insn))
           (cls (cond ((eq vec 'vtxl) :vp-txl)
                      ((and vec (not (eq vec 'vnop))) :vp-vec)
                      ((and sca (not (eq sca 'snop))) :vp-sca)
                      (t :vp-vec))))
      (values (cost-class-entry model cls) cls)))

  (defun rsx-fp-insn-cost (insn &optional (model 'rsx-nv47))
    "-> (values cost-entry class) for a 128-bit RSX fragment program word INSN."
    (let* ((op (fp-opcode insn))
           (prec (ldb (byte 2 118) insn))
           (i (find-if (lambda (x) (= (logand insn (insn-mask x)) (insn-match x))) (isa-insn-list 'rsx-fp)))
           (name (and i (symbol-name (insn-name i))))
           (cls (cond
                  ((fp-flow-p op) :fp-flow)
                  ((and name (member name '("TEX" "TXP" "TXD" "TXB" "TXL" "TEXBEM" "TXPBEM" "BEMLUM" "TIMESWTEX")
                                     :test #'string=))
                   :fp-tex)
                  ((and name (member name '("RCP" "RSQ" "EX2" "LG2" "FSIN" "FCOS" "POW" "DIV" "DIVSQ")
                                     :test #'string=))
                   :fp-trans)
                  ((= prec 1) :fp-half)
                  (t :fp-alu))))
      (values (cost-class-entry model cls) cls)))

  (defun rsx-transfer-time-ns (src-space dst-space bytes &key (initiator :rsx) (sync-p nil) (model 'rsx-nv47))
    "Nanoseconds to transfer BYTES from SRC-SPACE to DST-SPACE (:gddr3, :xdr, :ls) driven by INITIATOR
     (:rsx, :ppu, :spu, :mfc-dma). Captures the asymmetric FlexIO rates:
       RSX read XDR ~20 GB/s, RSX write XDR ~15 GB/s, RSX local GDDR3 ~22.4 GB/s,
       PPU/SPU direct read GDDR3 ~8 MB/s (7.63 MB/s silicon-measured uncached cliff!),
       PPU/SPU write GDDR3 ~4 GB/s."
    (if (<= bytes 0)
        0
        (let* ((props (costm-props (find-cost-model model)))
               (setup 0)
               (mbps 0))
          (cond
            ((and (eq src-space :gddr3) (eq dst-space :gddr3))
             (setq setup (getf props :dma-setup-ns) mbps (getf props :gddr3-bw-mbps)))
            ((and (eq src-space :xdr) (eq dst-space :gddr3))
             (if (eq initiator :rsx)
                 (setq setup (getf props :dma-setup-ns) mbps (getf props :xdr-read-mbps))
                 (setq setup 80 mbps (getf props :ppu-gddr3-write-mbps))))
            ((and (eq src-space :gddr3) (eq dst-space :xdr))
             (if (eq initiator :rsx)
                 (setq setup (getf props :dma-setup-ns) mbps (getf props :xdr-write-mbps))
                 (setq setup 350 mbps (getf props :ppu-gddr3-read-mbps))))
            ((and (eq src-space :gddr3) (eq dst-space :ls))
             (setq setup 350 mbps (getf props :ppu-gddr3-read-mbps)))
            ((and (eq src-space :ls) (eq dst-space :gddr3))
             (setq setup 80 mbps (getf props :ppu-gddr3-write-mbps)))
            (t
             ;; XDR <-> XDR via RSX NV0039 DMA
             (setq setup (getf props :dma-setup-ns) mbps (getf props :xdr-write-mbps))))
          (+ setup
             (ceiling (* bytes 1000) mbps)
             (if (and sync-p (eq initiator :rsx)) (getf props :fence-sync-ns) 0)))))

  (defun rsx-work-cost-ns (&key (pixels 0) (vertices 0) (vp-insns 0) (fp-insns 0) (fp-half-p nil)
                                (methods 4) (clear-pixels 0) (blit-pixels 0) (copy-bytes 0)
                                (src-space :gddr3) (dst-space :gddr3) (sync-p nil)
                                (model 'rsx-nv47))
    "Total estimated RSX execution time in nanoseconds from declarative RSX-NV47 facts:
     FIFO submit + method decode + vertex/fragment/ROP/clear/blit execution + transfer + fence."
    (let* ((m (find-cost-model model))
           (props (costm-props m))
           (mhz (getf props :clock-mhz))
           (method-clks (* methods (cost-rtp (cost-class-entry m :method))))
           (vp-clks (* vertices vp-insns (cost-rtp (cost-class-entry m :vp-vec))))
           (fp-cls (if fp-half-p :fp-half :fp-alu))
           (fp-clks (* pixels fp-insns (cost-rtp (cost-class-entry m fp-cls))))
           (rop-clks (* pixels (cost-rtp (cost-class-entry m :pixel))))
           (clr-clks (* clear-pixels (cost-rtp (cost-class-entry m :clear))))
           (blt-clks (* blit-pixels (cost-rtp (cost-class-entry m :blit))))
           (gpu-clks (ceiling (+ method-clks (max vp-clks fp-clks rop-clks) clr-clks blt-clks)))
           (gpu-ns (ceiling (* gpu-clks 1000) mhz))
           (copy-ns (if (> copy-bytes 0)
                        (rsx-transfer-time-ns src-space dst-space copy-bytes :initiator :rsx :sync-p nil :model m)
                        0))
           ;; Also include GDDR3/XDR bandwidth floor for raster pixel output
           (pixel-bytes (* (+ pixels clear-pixels blit-pixels) 4))
           (dst-bw (if (eq dst-space :gddr3) (getf props :gddr3-bw-mbps) (getf props :xdr-write-mbps)))
           (bw-ns (if (> pixel-bytes 0) (ceiling (* pixel-bytes 1000) dst-bw) 0))
           (exec-ns (max gpu-ns bw-ns))
           (submit-ns (getf props :fifo-submit-ns))
           (fence-ns (if sync-p (getf props :fence-sync-ns) 0)))
      (+ submit-ns exec-ns copy-ns fence-ns)))

  ;; ---- Declarative Cell Architecture Topology & Cross-Domain Cost Composition -----------------------
  ;;
  ;; Composes the registered CELL-PPU, CELL-SPU, and RSX-NV47 declarative cost models via core's
  ;; FIND-COST-MODEL (zero compile-time cross-package dependency on ISA.PPC or ISA.SPU). Any
  ;; heterogeneous DAG placement solver can query CELL-TOPOLOGY-COST without hardcoding Cell facts.

  (defun cell-topology-cost ()
    "Return the complete declarative Cell Broadband Engine + RSX topology cost table composed from
     the registered CELL-PPU, CELL-SPU, and RSX-NV47 core cost models."
    (let* ((ppu-m (find-cost-model 'cell-ppu nil))
           (spu-m (find-cost-model 'cell-spu nil))
           (rsx-m (find-cost-model 'rsx-nv47))
           (pp (and ppu-m (costm-props ppu-m)))
           (sp (and spu-m (costm-props spu-m)))
           (rp (costm-props rsx-m)))
      (list
       :architecture :cell-be
       :contention 'cell-bus
       :memories
       (list
        (list :xdr   :capacity-bytes (or (getf pp :xdr-bytes) 268435456)
                     :bw-mbps (or (getf pp :xdr-peak-mbps) 25600) :shared-p t)
        (list :l2    :capacity-bytes (or (getf pp :l2-bytes) 524288)
                     :bw-mbps 51200 :owner :ppu)
        (list :ls    :capacity-bytes (or (getf sp :local-store-bytes) 262144)
                     :bw-mbps (or (getf sp :eib-port-mbps) 25600) :owner :spu :strict-residency t)
        (list :gddr3 :capacity-bytes (getf rp :gddr3-bytes)
                     :bw-mbps (getf rp :gddr3-bw-mbps) :owner :rsx))
       :domains
       (remove nil
               (list
                (when pp
                  (list :ppu :model 'cell-ppu :clock-mhz (getf pp :clock-mhz) :cores (getf pp :cores)
                        :local-memory (getf pp :local-memory)
                        :local-capacity-bytes (getf pp :local-capacity-bytes)
                        :backing-memory (getf pp :backing-memory)
                        :dispatch-ns (getf pp :dispatch-overhead-ns)
                        :capabilities (getf pp :capabilities)))
                (when sp
                  (list :spu :model 'cell-spu :clock-mhz (getf sp :clock-mhz) :cores (getf sp :cores)
                        :local-memory (getf sp :local-memory)
                        :local-capacity-bytes (getf sp :local-capacity-bytes)
                        :backing-memory (getf sp :backing-memory)
                        :strict-local-residency t
                        :max-dma-chunk-bytes (getf sp :mfc-max-dma-bytes)
                        :dispatch-ns (getf sp :dispatch-overhead-ns)
                        :capabilities (getf sp :capabilities)))
                (when sp
                  (list :mfc-dma :model 'cell-spu :clock-mhz (getf sp :clock-mhz) :cores (getf sp :cores)
                        :local-memory :ls :backing-memory :xdr
                        :max-dma-chunk-bytes (getf sp :mfc-max-dma-bytes)
                        :dispatch-ns (getf sp :mfc-setup-ns)
                        :capabilities '(:dma-get :dma-put :dma-list :mfc-atomic :spu-signal)))
                (list :rsx :model 'rsx-nv47 :clock-mhz (getf rp :clock-mhz) :cores 1
                      :local-memory (getf rp :local-memory)
                      :local-capacity-bytes (getf rp :local-capacity-bytes)
                      :backing-memory (getf rp :backing-memory)
                      :dispatch-ns (getf rp :fifo-submit-ns)
                      :capabilities (getf rp :capabilities))))
       :transfers
       (list
        ;; Symmetric / high-speed XDR <-> SPU LS via MFC DMA on EIB (16 KiB max chunk)
        (list :from :xdr   :to :ls    :initiator :mfc-dma :setup-ns (or (getf sp :mfc-setup-ns) 75)
              :mbps (or (getf sp :xdr-effective-mbps) 11600) :max-chunk-bytes (or (getf sp :mfc-max-dma-bytes) 16384)
              :bus '(:xdr :eib))
        (list :from :ls    :to :xdr   :initiator :mfc-dma :setup-ns (or (getf sp :mfc-setup-ns) 75)
              :mbps (or (getf sp :xdr-effective-mbps) 11600) :max-chunk-bytes (or (getf sp :mfc-max-dma-bytes) 16384)
              :bus '(:eib :xdr))
        (list :from :ls    :to :ls    :initiator :mfc-dma :setup-ns (or (getf sp :mfc-setup-ns) 75)
              :mbps (or (getf sp :spu-ls-mbps) 25600) :max-chunk-bytes (or (getf sp :mfc-max-dma-bytes) 16384)
              :bus '(:eib))
        ;; PPU coherent XDR access (L2-backed)
        (list :from :xdr   :to :l2    :initiator :ppu :setup-ns 88
              :mbps (or (getf pp :xdr-stream-mbps) 1200) :max-chunk-bytes nil :bus '(:xdr))
        (list :from :l2    :to :xdr   :initiator :ppu :setup-ns 88
              :mbps (or (getf pp :xdr-stream-mbps) 1200) :max-chunk-bytes nil :bus '(:xdr))
        ;; RSX asymmetric FlexIO transfers (RSX-driven NV0039 / texture fetch / render write)
        (list :from :xdr   :to :gddr3 :initiator :rsx :setup-ns (getf rp :dma-setup-ns)
              :mbps (getf rp :xdr-read-mbps) :max-chunk-bytes nil :bus '(:xdr :flexio :gddr3))
        (list :from :gddr3 :to :xdr   :initiator :rsx :setup-ns (getf rp :dma-setup-ns)
              :mbps (getf rp :xdr-write-mbps) :max-chunk-bytes nil :bus '(:gddr3 :flexio :xdr))
        (list :from :gddr3 :to :gddr3 :initiator :rsx :setup-ns (getf rp :dma-setup-ns)
              :mbps (getf rp :gddr3-bw-mbps) :max-chunk-bytes nil :bus '(:gddr3))
        ;; PPU/SPU direct access to RSX GDDR3: fast write-combining (~4 GB/s) vs ~8 MB/s (7.63 MB/s measured) readback cliff!
        (list :from :xdr   :to :gddr3 :initiator :ppu :setup-ns 80
              :mbps (or (getf pp :gddr3-write-mbps) 4000) :max-chunk-bytes nil :bus '(:flexio :gddr3))
        (list :from :gddr3 :to :xdr   :initiator :ppu :setup-ns (or (getf pp :gddr3-read-setup-ns) 350)
              :mbps (or (getf pp :gddr3-read-mbps) 8) :max-chunk-bytes nil :bus '(:gddr3 :flexio))
        (list :from :ls    :to :gddr3 :initiator :mfc-dma :setup-ns 80
              :mbps (or (getf sp :gddr3-write-mbps) 4000) :max-chunk-bytes (or (getf sp :mfc-max-dma-bytes) 16384)
              :bus '(:eib :flexio :gddr3))
        (list :from :gddr3 :to :ls    :initiator :mfc-dma :setup-ns 350
              :mbps (or (getf sp :gddr3-read-mbps) 8) :max-chunk-bytes (or (getf sp :mfc-max-dma-bytes) 16384)
              :bus '(:gddr3 :flexio :eib)))
       :syncs
       (list
        (list :ppu->spu-mbox  :ns (or (getf pp :spu-mbox-kick-ns) 785) :mechanism :mmio-mbox)
        (list :spu->ppu-mbox  :ns (or (getf pp :spu-mbox-kick-ns) 785) :mechanism :intr-mbox)
        (list :spu->spu-sig   :ns (or (getf sp :spu-signal-ns) 80)     :mechanism :mfc-sndsig)
        (list :mfc-atomic     :ns (or (getf sp :mfc-atomic-ns) 95)     :mechanism :getllar-putllc)
        (list :ppu->rsx-fifo  :ns (or (getf pp :rsx-fifo-write-ns) 80) :mechanism :fifo-put)
        (list :rsx->ppu-label :ns (getf rp :fence-sync-ns)            :mechanism :semaphore-release)
        (list :rsx-wait-idle  :ns (getf rp :wait-idle-ns)              :mechanism :wait-for-idle)))))

  (defun cell-transfer-entry (from-space to-space &key (initiator nil))
    "Find the matching declarative transfer link in CELL-TOPOLOGY-COST."
    (let ((links (getf (cell-topology-cost) :transfers)))
      (or (and initiator
               (find-if (lambda (e)
                          (and (eq (getf e :from) from-space)
                               (eq (getf e :to) to-space)
                               (eq (getf e :initiator) initiator)))
                        links))
          (find-if (lambda (e)
                     (and (eq (getf e :from) from-space)
                          (eq (getf e :to) to-space)))
                   links))))

  (defun cell-transfer-cost-ns (from-space to-space bytes &key (initiator nil))
    "Nanoseconds to move BYTES from FROM-SPACE to TO-SPACE on Cell using INITIATOR (:ppu, :mfc-dma, :rsx).
     Returns 0 when BYTES <= 0 or FROM-SPACE equals TO-SPACE (unless INITIATOR explicitly copies)."
    (cond
      ((<= bytes 0) 0)
      ((and (eq from-space to-space) (null initiator)) 0)
      (t
       (let ((e (cell-transfer-entry from-space to-space :initiator initiator)))
         (unless e
           (error "cell-transfer-cost-ns: no link from ~S to ~S (initiator ~S)" from-space to-space initiator))
         (let* ((setup (getf e :setup-ns))
                (mbps (getf e :mbps))
                (chunk (getf e :max-chunk-bytes))
                (list-extra (if (and chunk (> bytes chunk))
                                (* (ceiling bytes chunk) 12)
                                0)))
           (+ setup list-extra (ceiling (* bytes 1000) mbps)))))))

  (defun cell-sync-cost-ns (kind)
    "Latency in nanoseconds of Cell cross-domain synchronization primitive KIND."
    (let ((e (assoc kind (getf (cell-topology-cost) :syncs))))
      (unless e
        (error "cell-sync-cost-ns: unknown sync kind ~S" kind))
      (getf (cdr e) :ns)))

  (defun cell-domain-work-cost-ns (domain workload)
    "Evaluate declarative WORKLOAD plist on Cell DOMAIN (:ppu, :spu, :rsx).
     WORKLOAD keys:
       :kind (:scalar :simd :raster :blit :copy)
       :ops ((kind . count) ...)  :items N
       :pixels N  :vertices N  :vp-insns N  :fp-insns N  :fp-half-p BOOL
       :clear-pixels N  :blit-pixels N  :methods N
       :working-set-bytes B  :input-bytes B  :output-bytes B
       :src-space (:xdr :gddr3 :ls)  :dst-space (:xdr :gddr3 :ls)
       :readback-domain (:ppu :spu :rsx nil)  :readback-initiator (:ppu :rsx :mfc-dma nil)
       :branch-mispredicts N  :syscalls N  :spu-count N  :double-buffer-p BOOL
       :requires (capability ...)
     -> (values total-ns breakdown-plist) or (values nil refused-reason)."
    (let* ((topo (cell-topology-cost))
           (dom-entry (assoc domain (getf topo :domains)))
           (kind (or (getf workload :kind) :scalar))
           (req (getf workload :requires))
           (ops (or (getf workload :ops) '((:alu . 1))))
           (items (or (getf workload :items) 1))
           (in-b (or (getf workload :input-bytes) 0))
           (out-b (or (getf workload :output-bytes) 0))
           (ws-b (or (getf workload :working-set-bytes) (+ in-b out-b)))
           (src-sp (or (getf workload :src-space) :xdr))
           (dst-sp (or (getf workload :dst-space) src-sp))
           (rb-dom (getf workload :readback-domain))
           (rb-init (getf workload :readback-initiator))
           (syscalls (or (getf workload :syscalls) 0))
           (br-miss (or (getf workload :branch-mispredicts) 0)))
      (unless dom-entry
        (return-from cell-domain-work-cost-ns
          (values nil (format nil "domain ~S cost model is not loaded" domain))))
      (let ((caps (getf (cdr dom-entry) :capabilities)))
        (dolist (c req)
          (unless (member c caps)
            (return-from cell-domain-work-cost-ns
              (values nil (format nil "domain ~S lacks required capability ~S" domain c)))))
        (when (and (> syscalls 0) (not (member :syscall caps)))
          (return-from cell-domain-work-cost-ns
            (values nil (format nil "domain ~S cannot execute LV2 syscalls" domain))))
        (when (and (eq kind :raster) (not (member :raster caps)))
          (return-from cell-domain-work-cost-ns
            (values nil (format nil "domain ~S lacks hardware raster pipeline" domain))))
        (when (and (eq kind :scalar) (eq domain :rsx))
          (return-from cell-domain-work-cost-ns
            (values nil "RSX cannot run general-purpose scalar CPU work")))
        (when (and (eq kind :simd) (eq domain :rsx) (= (or (getf workload :pixels) 0) 0))
          (return-from cell-domain-work-cost-ns
            (values nil "RSX has no general-purpose compute shader stage (graphics/raster only)"))))
      (ecase domain
        (:ppu
         (let* ((m (find-cost-model 'cell-ppu))
                (props (costm-props m))
                (mhz (getf props :clock-mhz))
                (vec-p (eq kind :simd))
                (cyc-per-item 0.0d0))
           (dolist (op ops)
             (let* ((k (car op)) (cnt (cdr op))
                    (u (if vec-p
                           (multiple-value-bind (v why) (cost-kind-units m k)
                             (declare (ignore why))
                             (or v 1.0d0))
                           (let ((e (cost-class-entry m k)))
                             (if e (float (cost-rtp e) 1d0) 1.0d0)))))
               (incf cyc-per-item (* cnt (if vec-p u (/ u 1.35d0))))))
           (let* ((comp-cyc (ceiling (* items cyc-per-item)))
                  (mem-b (+ in-b out-b))
                  (lines (ceiling mem-b (getf props :cache-line-bytes)))
                  (lat (cond ((<= ws-b (getf props :l1d-bytes)) (getf props :l1-hit-cycles))
                             ((<= ws-b (getf props :l2-bytes)) (getf props :l2-hit-cycles))
                             (t (getf props :xdr-miss-cycles))))
                  (miss-cyc (if (> ws-b (getf props :l1d-bytes))
                                (* lines (max 0 (- lat (getf props :l1-hit-cycles))))
                                0))
                  (xdr-floor (if (and (> ws-b (getf props :l2-bytes)) (> mem-b 0))
                                 (ceiling (* mem-b 1000) (getf props :xdr-stream-mbps))
                                 0))
                  (tot-cyc (+ comp-cyc miss-cyc
                              (* br-miss (getf props :branch-mispredict-cycles))
                              (* syscalls (getf props :syscall-cycles))))
                  (cpu-ns (max xdr-floor (ceiling (* tot-cyc 1000) mhz)))
                  (in-xfer (if (eq src-sp :gddr3) (cell-transfer-cost-ns :gddr3 :xdr in-b :initiator :ppu) 0))
                  (out-xfer (if (eq dst-sp :gddr3) (cell-transfer-cost-ns :xdr :gddr3 out-b :initiator :ppu) 0))
                  (disp (getf props :dispatch-overhead-ns))
                  (tot (+ disp cpu-ns in-xfer out-xfer)))
             (values tot (list :domain :ppu :total-ns tot :dispatch-ns disp :compute-ns cpu-ns
                               :transfer-ns (+ in-xfer out-xfer) :working-set-bytes ws-b)))))
        (:spu
         (let* ((m (find-cost-model 'cell-spu))
                (props (costm-props m))
                (mhz (getf props :clock-mhz))
                (nspus (max 1 (min (getf props :cores) (or (getf workload :spu-count) 6))))
                (dbl (if (member :double-buffer-p workload) (getf workload :double-buffer-p) t))
                (usable-ls (- (getf props :local-store-bytes) (getf props :default-code-bytes)))
                (ws-per-spu (ceiling ws-b nspus))
                (fits-p (<= ws-per-spu usable-ls))
                (even-c 0.0d0) (odd-c 0.0d0))
           (dolist (op ops)
             (let* ((k (car op)) (cnt (cdr op)))
               (multiple-value-bind (v why) (cost-kind-units m k)
                 (declare (ignore why))
                 (let ((c (* cnt (or v 0.25d0))))
                   (if (member k '(:load :store :branch))
                       (incf odd-c c)
                       (incf even-c c))))))
           (let* ((cpi (max even-c odd-c))
                  (items-per-spu (ceiling items nspus))
                  (comp-ns (ceiling (* (ceiling (* items-per-spu cpi)) 1000) mhz))
                  (in-per (ceiling in-b nspus))
                  (out-per (ceiling out-b nspus))
                  (tile-cap (if dbl (max 16384 (floor usable-ls 2)) (max 16384 usable-ls)))
                  (tiles (if fits-p 1 (max 2 (ceiling ws-per-spu tile-cap))))
                  (in-tile (ceiling in-per tiles))
                  (out-tile (ceiling out-per tiles))
                  (dma-in (if (> in-tile 0)
                              (+ (cell-transfer-cost-ns src-sp :ls in-tile :initiator :mfc-dma)
                                 (getf props :mfc-tag-wait-ns))
                              0))
                  (dma-out (if (> out-tile 0)
                               (+ (cell-transfer-cost-ns :ls dst-sp out-tile :initiator :mfc-dma)
                                  (getf props :mfc-tag-wait-ns))
                               0))
                  (comp-tile (ceiling comp-ns tiles))
                  (xdr-tot (+ (if (eq src-sp :xdr) in-b 0) (if (eq dst-sp :xdr) out-b 0)))
                  (xdr-floor (if (> xdr-tot 0) (ceiling (* xdr-tot 1000) (getf props :xdr-effective-mbps)) 0))
                  (exec-ns (cond
                             (fits-p (max xdr-floor (+ dma-in comp-ns dma-out)))
                             (dbl (max xdr-floor
                                       (+ dma-in (* tiles (max comp-tile (+ dma-in dma-out)))
                                          dma-out (* tiles (getf props :mfc-tag-wait-ns)))))
                             (t (max xdr-floor
                                     (* tiles (+ dma-in comp-tile dma-out (getf props :mfc-tag-wait-ns)))))))
                  (disp (getf props :dispatch-overhead-ns))
                  (sync (if (eq rb-dom :ppu) (cell-sync-cost-ns :spu->ppu-mbox) 0))
                  (tot (+ disp exec-ns sync)))
             (values tot (list :domain :spu :total-ns tot :dispatch-ns disp :compute-ns comp-ns
                               :transfer-ns (* tiles (+ dma-in dma-out)) :sync-ns sync
                               :spu-count nspus :ls-fits-p fits-p :tiles tiles)))))
        (:rsx
         (let* ((pixels (or (getf workload :pixels) 0))
                (vertices (or (getf workload :vertices) 0))
                (vp-insns (or (getf workload :vp-insns) 0))
                (fp-insns (or (getf workload :fp-insns) 0))
                (fp-half-p (getf workload :fp-half-p))
                (clr-pix (or (getf workload :clear-pixels) 0))
                (blt-pix (or (getf workload :blit-pixels) 0))
                (methods (or (getf workload :methods) 4))
                (copy-b (if (eq kind :copy) (max in-b out-b) 0))
                ;; Upload to GDDR3 if input is in XDR and rasterizing/blitting
                (in-xfer (if (and (eq src-sp :xdr) (not (eq kind :copy)) (> in-b 0))
                             (cell-transfer-cost-ns :xdr :gddr3 in-b :initiator :rsx)
                             0))
                (gpu-ns (rsx-work-cost-ns :pixels pixels :vertices vertices :vp-insns vp-insns
                                          :fp-insns fp-insns :fp-half-p fp-half-p
                                          :methods methods :clear-pixels clr-pix :blit-pixels blt-pix
                                          :copy-bytes copy-b :src-space src-sp :dst-space dst-sp
                                          :sync-p (and rb-dom (not (eq rb-dom :rsx)))))
                ;; Explicit readback penalty if PPU/SPU reads output directly from GDDR3 vs RSX NV0039 push
                (rb-ns (cond
                         ((or (null rb-dom) (eq rb-dom :rsx) (<= out-b 0)) 0)
                         ((eq dst-sp :gddr3)
                          (cell-transfer-cost-ns :gddr3 (if (eq rb-dom :spu) :ls :xdr) out-b
                                                 :initiator (or rb-init rb-dom)))
                         (t 0)))
                (tot (+ gpu-ns in-xfer rb-ns)))
           (values tot (list :domain :rsx :total-ns tot :gpu-ns gpu-ns
                             :transfer-ns (+ in-xfer rb-ns) :readback-ns rb-ns)))))))

  (defun cell-best-domain (workload &key (domains '(:ppu :spu :rsx)))
    "Pick the cheapest eligible Cell execution domain for WORKLOAD purely from declarative cost models.
     -> (values best-domain ranked-results refused-alist)."
    (let ((ranked nil) (refused nil))
      (dolist (d domains)
        (multiple-value-bind (ns info) (cell-domain-work-cost-ns d workload)
          (if ns
              (push (cons d info) ranked)
              (push (cons d info) refused))))
      (setq ranked (stable-sort (nreverse ranked) #'< :key (lambda (x) (getf (cdr x) :total-ns))))
      (values (and ranked (caar ranked)) ranked (nreverse refused))))

  ;; ---- First-class heterogeneous :cell pass-host (src/core/passplan.lisp) ---------------------------
  ;;
  ;; Derives every execution-domain parameter, memory capacity (strict 256 KiB SPU Local Store),
  ;; asymmetric MFC DMA / FlexIO transfer cost (including the ~8 MB/s silicon-measured PPU/SPU
  ;; GDDR3 readback cliff), and surgical barrier cost directly from CELL-PPU, CELL-SPU, and RSX-NV47.

  (defun cell-register-pass-host (&optional (host :cell))
    "Register (or refresh) the declarative heterogeneous :cell passplan host from CELL-PPU, CELL-SPU,
     and RSX-NV47 cost models. All costs are expressed in nanoseconds."
    (let* ((ppu-m (find-cost-model 'cell-ppu nil))
           (spu-m (find-cost-model 'cell-spu nil))
           (rsx-m (find-cost-model 'rsx-nv47))
           (pp (and ppu-m (costm-props ppu-m)))
           (sp (and spu-m (costm-props spu-m)))
           (rp (costm-props rsx-m))
           (rsx-mhz (getf rp :clock-mhz))
           (ppu-launch (or (getf pp :dispatch-overhead-ns) 40))
           (spu-launch (or (getf sp :dispatch-overhead-ns) 1570))
           (rsx-launch (getf rp :fifo-submit-ns))
           (spu-ls-cap (or (getf sp :local-store-bytes) 262144))
           (rsx-vram-cap (getf rp :gddr3-bytes))
           (mfc-setup (or (getf sp :mfc-setup-ns) 75))
           (mfc-wait (or (getf sp :mfc-tag-wait-ns) 70))
           (mbox-ns (or (getf pp :spu-mbox-kick-ns) 785))
           (xdr-eff-mbps (or (getf sp :xdr-effective-mbps) 11600))
           (rsx-xdr-read-mbps (getf rp :xdr-read-mbps))
           (rsx-dma-setup (getf rp :dma-setup-ns))
           (rsx-fence-ns (getf rp :fence-sync-ns))
           (rsx-wait-idle-ns (getf rp :wait-idle-ns))
           (ppu-gddr3-read-mbps (or (getf pp :gddr3-read-mbps) (getf rp :ppu-gddr3-read-mbps)))
           (ppu-gddr3-read-setup (or (getf pp :gddr3-read-setup-ns) 350))
           (spu-gddr3-read-mbps (or (getf sp :gddr3-read-mbps) (getf rp :ppu-gddr3-read-mbps)))
           (spu-gddr3-write-mbps (or (getf sp :gddr3-write-mbps) (getf rp :ppu-gddr3-write-mbps)))
           (vtx-inv-ns (ceiling (* (cost-lat (cost-class-entry rsx-m :vtx-inv)) 1000) rsx-mhz))
           (tex-inv-ns (ceiling (* (cost-lat (cost-class-entry rsx-m :tex-inv)) 1000) rsx-mhz))
           (zcull-inv-ns (ceiling (* (cost-lat (cost-class-entry rsx-m :zcull-inv)) 1000) rsx-mhz))
           (sem-rel-ns (ceiling (* (cost-lat (cost-class-entry rsx-m :sem-release)) 1000) rsx-mhz)))
      (flet ((mbps->ns/kib (mbps) (ceiling 1024000 (max 1 mbps))))
        (core::register-pass-host
         host
         (list :architecture :heterogeneous
               :engines
               (list
                (list :ppu
                      :ops '(:scalar :dispatch :copy :fill :clear :write-back :flip)
                      :memory :xdr
                      :local-capacity nil
                      :pass-capable nil
                      :launch-cost ppu-launch
                      :base-cost 10
                      :per-item-cost 16
                      :op-item-cost '((:scalar . 4) (:dispatch . 16) (:copy . 4)
                                      (:fill . 4) (:clear . 4) (:write-back . 2) (:flip . 0))
                      :switch-cost 0
                      :async-with '(:spu :rsx))
                (list :spu
                      :ops '(:dispatch :copy :fill)
                      :memory :ls
                      :local-capacity spu-ls-cap
                      :pass-capable nil
                      :launch-cost spu-launch
                      :base-cost 4
                      :per-item-cost 1
                      :op-item-cost '((:dispatch . 1) (:copy . 1) (:fill . 1))
                      :switch-cost 0
                      :async-with '(:ppu :rsx))
                (list :rsx
                      :ops '(:draw :draw-indirect :clear :clear-masked :copy :fill
                             :resolve :write-back :flip)
                      :memory :gddr3
                      :local-capacity rsx-vram-cap
                      :pass-capable t
                      :launch-cost rsx-launch
                      :base-cost 4
                      :per-item-cost 1
                      :op-cost '((:clear . 4) (:copy . 3) (:fill . 3) (:draw . 4) (:flip . 2))
                      :op-item-cost '((:draw . 1) (:draw-indirect . 1) (:clear . 1) (:clear-masked . 1)
                                      (:copy . 1) (:fill . 1) (:resolve . 1) (:write-back . 1) (:flip . 0))
                      :switch-cost 12
                      :async-with '(:ppu :spu)))
               :transfers
               (list
                ;; MFC DMA over EIB between XDR main RAM and SPU 256 KiB Local Store
                (list :xdr :ls :launch (+ mfc-setup mfc-wait)
                      :per-kib (mbps->ns/kib xdr-eff-mbps) :domains '(:host :copy))
                (list :ls :xdr :launch (+ mfc-setup mfc-wait)
                      :per-kib (mbps->ns/kib xdr-eff-mbps) :domains '(:host :copy))
                ;; RSX FlexIO upload from XDR to GDDR3 (~20 GB/s)
                (list :xdr :gddr3 :launch rsx-dma-setup
                      :per-kib (mbps->ns/kib rsx-xdr-read-mbps) :domains '(:host :copy))
                ;; SPU MFC DMA write-combining put to GDDR3 (~4 GB/s)
                (list :ls :gddr3 :launch (+ 80 mfc-wait)
                      :per-kib (mbps->ns/kib spu-gddr3-write-mbps) :domains '(:copy :vertex))
                ;; Severe asymmetric PPU/SPU uncached GDDR3 readback penalty (7.63 MB/s silicon-measured!)
                (list :gddr3 :xdr :launch (+ ppu-gddr3-read-setup rsx-fence-ns)
                      :per-kib (mbps->ns/kib ppu-gddr3-read-mbps) :domains '(:color :host))
                (list :gddr3 :ls :launch (+ ppu-gddr3-read-setup rsx-fence-ns)
                      :per-kib (mbps->ns/kib spu-gddr3-read-mbps) :domains '(:color :copy)))
               :pass-cost '(:begin 32 :end 32 :load-ram 44 :store-ram 44 :load-clear 8
                            :tile-read nil :pixel-interlock nil)
               :barriers
               (list
                (list :cell-mfc-fence :cost mfc-wait        :domains '(:copy :shader))
                (list :cell-ppu-sync  :cost 30              :domains '(:host))
                (list :cell-spu-mbox  :cost mbox-ns         :domains '(:host :shader :copy))
                (list :rsx-inv-vertex :cost vtx-inv-ns      :domains '(:vertex))
                (list :rsx-inv-tex-l2 :cost tex-inv-ns      :domains '(:texture))
                (list :rsx-inv-zcull  :cost zcull-inv-ns    :domains '(:depth))
                (list :rsx-be-sem     :cost sem-rel-ns      :domains '(:color :depth :copy :host))
                (list :cell-full-sync :cost rsx-wait-idle-ns :domains '(:all))))))))

  (cell-register-pass-host))
