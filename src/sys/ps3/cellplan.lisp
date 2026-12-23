;;;; cellplan.lisp - declarative Cell Broadband Engine (PPU + 6x SPU + RSX) multi-domain DAG planner,
;;;; real ISA lowerer, and zero-allocation C99-lowerable runtime dispatcher.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Bridges core's generalised heterogeneous DAG solver (src/core/passplan.lisp) with xspe's three
;;;; bidirectional Cell ISAs (src/isa/ppc, src/isa/spu, src/isa/rsx) and their declarative cost models
;;;; (cell-ppu, cell-spu, rsx-nv47):
;;;;
;;;;   1. First-class :cell heterogeneous pass-host (registered via CELL-REGISTER-PASS-HOST from
;;;;      CELL-PPU, CELL-SPU, and RSX-NV47 facts): :ppu (:xdr), :spu (:ls, strict 256 KiB Local Store),
;;;;      :rsx (:gddr3, 256 MiB VRAM, IMR pass-capable), MFC DMA + asymmetric FlexIO transfers
;;;;      (including the ~8 MB/s silicon-measured PPU/SPU GDDR3 readback penalty), and surgical barriers.
;;;;   2. Data-Oriented static-subset C99-lowerable runtime dispatcher (CELL-INIT-RT-TABLE,
;;;;      CELL-RT-PICK-DOMAIN, CELL-RT-SOLVE-DAG, CELL-RT-TILE-COUNT, CELL-RT-MFC-CHUNKS): zero
;;;;      allocation, compile-time baked from :cell with no hardcoded magic constants.
;;;;   3. Declarative Local Store capacity tiler (CELL-TILE-SPECS) + planner (CELL-PLAN-DAG, always
;;;;      checked by PASSPLAN-VERIFY) + real machine-code lowerer (CELL-LOWER-PLAN / CELL-EMIT-SCHEDULE)
;;;;      emitting executable PPU instructions (isa.ppc:ppu-assemble), SPU 128-bit SIMD + 16 KiB-chunked
;;;;      MFC DMA programs (isa.spu:spu-assemble), and RSX FIFO pushbuffers (isa.rsx:rsx-assemble /
;;;;      rsx-emit-*).
;;;;   4. Exact instruction-level cost analysis (CELL-BUNDLE-COST-NS) and live multi-engine execution
;;;;      (CELL-EXECUTE-BUNDLE) across xspe's PPU, SPU, and RSX interpreters for bit-exact verification.

(defpackage :sys.ps3.cellplan
  (:use :cl :core :isa.ppc :isa.spu :isa.rsx)
  (:export
    ;; Compile-time baked :cell domain/memory/op/hardware constants
    #:+cell-dom-ppu+ #:+cell-dom-spu+ #:+cell-dom-rsx+
    #:+cell-mem-xdr+ #:+cell-mem-ls+ #:+cell-mem-gddr3+
    #:+cell-op-scalar+ #:+cell-op-dispatch+ #:+cell-op-draw+
    #:+cell-op-clear+ #:+cell-op-copy+ #:+cell-op-fill+ #:+cell-op-flip+
    #:+cell-spu-ls-bytes+ #:+cell-spu-usable-ls-bytes+
    #:+cell-mfc-max-dma-bytes+ #:+cell-spu-cores+
    ;; Zero-allocation C99-lowerable runtime Cell dispatcher
    #:cell-init-rt-table #:cell-rt-tile-count #:cell-rt-mfc-chunks
    #:cell-rt-pick-domain #:cell-rt-solve-dag
    ;; Declarative Cell workload specs, tiling, planning, lowering, cost & execution
    #:cell-op #:make-cell-op #:cell-op-p
    #:cop-id #:cop-kind #:cop-kernel #:cop-items #:cop-bytes
    #:cop-src-ea #:cop-dst-ea #:cop-aux-ea #:cop-src-space #:cop-dst-space
    #:cop-read-res #:cop-write-res #:cop-full-overwrite #:cop-tileable-p
    #:cop-target-group #:cop-domain-hint #:cop-params #:cop-label
    #:cell-op->pass-op #:cell-tile-specs #:cell-plan-dag
    #:cell-emit-ppu-scalar-ctrl #:cell-emit-ppu-vmx-saxpy #:cell-emit-ppu-rsx-kick
    #:cell-emit-spu-mfc-dma #:cell-emit-spu-simd-saxpy #:cell-emit-spu-simd-stream
    #:cell-emit-rsx-barrier #:cell-emit-rsx-words
    #:cell-lower-plan #:cell-emit-schedule
    #:cell-bundle-cost-ns #:cell-execute-bundle))

(in-package :sys.ps3.cellplan)

;; Ensure :cell pass-host is refreshed with the loaded CELL-PPU, CELL-SPU, and RSX-NV47 models.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (cell-register-pass-host :cell))

;;; ---- compile-time hardware & passplan index constants (zero runtime overhead in C99) ----------

(defmacro cell-spu-prop (key)
  (let* ((m (find-cost-model 'cell-spu))
         (v (getf (costm-props m) key)))
    (unless (integerp v)
      (error "cell-spu-prop: expected integer property ~S in CELL-SPU, got ~S" key v))
    v))

(defconstant +cell-dom-ppu+   (passplan-domain-index :cell :ppu))
(defconstant +cell-dom-spu+   (passplan-domain-index :cell :spu))
(defconstant +cell-dom-rsx+   (passplan-domain-index :cell :rsx))

(defconstant +cell-mem-xdr+   (passplan-mem-index :cell :xdr))
(defconstant +cell-mem-ls+    (passplan-mem-index :cell :ls))
(defconstant +cell-mem-gddr3+ (passplan-mem-index :cell :gddr3))

(defconstant +cell-op-scalar+   (passplan-op-code :cell :scalar))
(defconstant +cell-op-dispatch+ (passplan-op-code :cell :dispatch))
(defconstant +cell-op-draw+     (passplan-op-code :cell :draw))
(defconstant +cell-op-clear+    (passplan-op-code :cell :clear))
(defconstant +cell-op-copy+     (passplan-op-code :cell :copy))
(defconstant +cell-op-fill+     (passplan-op-code :cell :fill))
(defconstant +cell-op-flip+     (passplan-op-code :cell :flip))

(defconstant +cell-spu-ls-bytes+        (cell-spu-prop :local-store-bytes))
(defconstant +cell-spu-usable-ls-bytes+ (- (cell-spu-prop :local-store-bytes)
                                           (cell-spu-prop :default-code-bytes)))
(defconstant +cell-mfc-max-dma-bytes+   (cell-spu-prop :mfc-max-dma-bytes))
(defconstant +cell-spu-cores+           (cell-spu-prop :cores))

;;; ---- Data-Oriented static-subset C99-lowerable runtime Cell dispatcher ------------------------

(define-passplan-rt-table cell-init-rt-table :cell)

(defun cell-rt-mfc-chunks (bytes)
  "Number of <= 16 KiB MFC DMA transfers required to move BYTES (zero allocation, C99-lowerable)."
  (declare (type u64 bytes))
  (if (= bytes 0)
      0
      (let ((c (floor (+ bytes (- +cell-mfc-max-dma-bytes+ 1)) +cell-mfc-max-dma-bytes+)))
        (declare (type u64 c))
        (logand c #xFFFFFFFF))))

(defun cell-rt-tile-count (bytes double-buffer-p)
  "Number of Local Store-resident tiles required for streaming BYTES on one SPU (1 when it fits in
   usable 256 KiB Local Store, else ceiling(bytes / tile-cap) with double-buffering halved)."
  (declare (type u64 bytes) (type u32 double-buffer-p))
  (if (<= bytes +cell-spu-usable-ls-bytes+)
      1
      (let* ((cap (if (/= double-buffer-p 0)
                      (ash +cell-spu-usable-ls-bytes+ -1)
                      +cell-spu-usable-ls-bytes+))
             (tcnt (floor (+ bytes (- cap 1)) cap)))
        (declare (type u64 cap tcnt))
        (if (< tcnt 2) 2 (logand tcnt #xFFFFFFFF)))))

(defun cell-rt-pick-domain (tbl op-kind items bytes src-mem dst-mem)
  "Zero-allocation O(ndomains) runtime Cell placement query over baked :cell PP-RT-TABLE."
  (declare (type pp-rt-table tbl) (type u32 op-kind src-mem dst-mem) (type u64 items bytes))
  (pp-rt-pick-domain tbl op-kind items bytes src-mem dst-mem))

(defun cell-rt-solve-dag (dag tbl)
  "Zero-allocation Data-Oriented runtime Cell heterogeneous DAG solver -> total placement cost."
  (declare (type pp-rt-dag dag) (type pp-rt-table tbl))
  (pp-rt-solve-dag dag tbl))

;;; ---- Compile-time / eval-time declarative Cell planner, LS tiler & real ISA lowerer -----------

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defstruct (cell-op (:conc-name cop-))
    (id 0)
    (kind :dispatch)       ; core:passplan op kind (:scalar :dispatch :clear :draw :copy :fill :flip)
    (kernel nil)           ; semantic kernel (:scalar-ctrl :vec-saxpy :rsx-clear :rsx-draw :rsx-copy :rsx-flip)
    (items 0)              ; workload items (or :dynamic for hybrid mode)
    (bytes 0)              ; working-set / transfer footprint in bytes
    (src-ea 0)             ; source effective address (or RSX IO/VRAM offset)
    (dst-ea 0)             ; destination effective address (or RSX IO/VRAM offset)
    (aux-ea 0)             ; optional scratch/constant EA
    (src-space :xdr)       ; :xdr :ls :gddr3
    (dst-space :xdr)       ; :xdr :ls :gddr3
    (read-res nil)         ; list of read resources / access specs
    (write-res nil)        ; list of written resources / access specs
    (full-overwrite t)
    (tileable-p nil)       ; t when workload can be streamed across SPU Local Store tiles
    (target-group nil)
    (domain-hint nil)
    (params nil)           ; kernel-specific plist (:a-bits :b-bits :width :height :clear-color :vtx-count ...)
    (label nil))

  (defun spu-i (mn &rest args)
    "Construct an SPU assembler form with mnemonic interned in :ISA.SPU."
    (cons (intern (string-upcase (symbol-name mn)) :isa.spu) args))

  (defun cell-op->pass-op (spec)
    "Convert a declarative CELL-OP specification into a CORE:PASS-OP with exact residency and accesses."
    (let* ((k (cop-kind spec))
           (rres (cop-read-res spec))
           (wres (cop-write-res spec))
           (residency nil))
      (dolist (r rres)
        (let ((rid (if (consp r) (car r) r)))
          (pushnew (cons rid (cop-src-space spec)) residency :key #'car :test #'equal)))
      (case k
        (:clear
         (gfx->pass-op :clear :id (cop-id spec) :targets wres
                       :full-overwrite (cop-full-overwrite spec)
                       :target-group (cop-target-group spec)
                       :items (cop-items spec) :bytes (cop-bytes spec)
                       :residency (nreverse residency)
                       :domain-hint (cop-domain-hint spec) :label (cop-label spec)))
        (:draw
         (gfx->pass-op :draw :id (cop-id spec) :targets wres :vertex-buffers rres
                       :full-overwrite (cop-full-overwrite spec)
                       :target-group (cop-target-group spec)
                       :items (cop-items spec) :bytes (cop-bytes spec)
                       :residency (nreverse residency)
                       :domain-hint (cop-domain-hint spec) :label (cop-label spec)))
        (:copy
         (gfx->pass-op :copy :id (cop-id spec) :src rres :dst wres
                       :full-overwrite (cop-full-overwrite spec)
                       :items (cop-items spec) :bytes (cop-bytes spec)
                       :residency (nreverse residency)
                       :domain-hint (cop-domain-hint spec) :label (cop-label spec)))
        (:fill
         (gfx->pass-op :fill :id (cop-id spec) :dst wres
                       :full-overwrite (cop-full-overwrite spec)
                       :items (cop-items spec) :bytes (cop-bytes spec)
                       :residency (nreverse residency)
                       :domain-hint (cop-domain-hint spec) :label (cop-label spec)))
        (:flip
         (gfx->pass-op :flip :id (cop-id spec) :src rres
                       :items (cop-items spec) :bytes (cop-bytes spec)
                       :residency (nreverse residency)
                       :domain-hint (cop-domain-hint spec) :label (cop-label spec)))
        (otherwise
         (gfx->pass-op k :id (cop-id spec) :src rres :dst wres
                       :full-overwrite (cop-full-overwrite spec)
                       :items (cop-items spec) :bytes (cop-bytes spec)
                       :residency (nreverse residency)
                       :domain-hint (cop-domain-hint spec) :label (cop-label spec))))))

  (defun cell-tile-specs (specs &key (spu-count +cell-spu-cores+) (double-buffer-p t) (max-tile-bytes nil))
    "Declaratively split tileable :dispatch CELL-OP specs exceeding SPU usable Local Store capacity
     (queried from CELL-SPU, never hardcoded) into LS-resident, 16-byte-aligned tiles across up to
     SPU-COUNT SPEs. Preserves exact byte-range resource metadata so PASSPLAN-DAG proves tiles disjoint."
    (let* ((m (find-cost-model 'cell-spu))
           (props (costm-props m))
           (usable-ls (spu-usable-ls-bytes :model m))
           (mfc-chunk (getf props :mfc-max-dma-bytes))
           (raw-cap (if double-buffer-p (floor usable-ls 2) usable-ls))
           ;; Round tile cap down to a multiple of the 16 KiB MFC DMA chunk size
           (default-cap (max mfc-chunk (* mfc-chunk (floor raw-cap mfc-chunk))))
           (tile-cap (if max-tile-bytes (min max-tile-bytes default-cap) default-cap))
           (nspus (max 1 (min (getf props :cores) spu-count)))
           (next-id (+ 1 (reduce #'max specs :key #'cop-id :initial-value 0)))
           (out nil))
      (dolist (sp specs (nreverse out))
        (let ((b (cop-bytes sp)))
          (if (and (cop-tileable-p sp)
                   (eq (cop-kind sp) :dispatch)
                   (integerp (cop-items sp))
                   (> b tile-cap))
              ;; Split into per-SPU LS-resident streaming tiles (or bounded slice count for DAG clarity)
              (let* ((ntiles (ceiling b tile-cap))
                     ;; Group tiles across nspus parallel SPU workers: each worker streams its share in LS-sized chunks
                     (workers (min nspus ntiles))
                     (bytes-per-worker (* 16 (ceiling (ceiling b workers) 16)))
                     (offset 0))
                (dotimes (w workers)
                  (let* ((rem (- b offset))
                         (wb (if (= w (- workers 1)) rem (min rem bytes-per-worker)))
                         (w-tiles (max 1 (ceiling wb tile-cap)))
                         ;; Each op's resident LS footprint is one tile (<= tile-cap <= 256 KiB),
                         ;; while :params records :stream-total-bytes and :stream-tiles for double-buffered codegen!
                         (res-tile-b (min wb tile-cap))
                         (w-items (ceiling (* (cop-items sp) wb) (max 1 b)))
                         (r-res (mapcar (lambda (r)
                                          (let ((rid (if (consp r) (car r) r)))
                                            (list rid :offset offset :size wb)))
                                        (cop-read-res sp)))
                         (w-res (mapcar (lambda (r)
                                          (let ((rid (if (consp r) (car r) r)))
                                            (list rid :offset offset :size wb)))
                                        (cop-write-res sp))))
                    (when (> wb 0)
                      (push (make-cell-op
                             :id next-id
                             :kind (cop-kind sp)
                             :kernel (cop-kernel sp)
                             :items w-items
                             :bytes res-tile-b
                             :src-ea (+ (cop-src-ea sp) offset)
                             :dst-ea (+ (cop-dst-ea sp) offset)
                             :aux-ea (cop-aux-ea sp)
                             :src-space (cop-src-space sp)
                             :dst-space (cop-dst-space sp)
                             :read-res r-res
                             :write-res w-res
                             :full-overwrite (cop-full-overwrite sp)
                             :tileable-p nil
                             :domain-hint (cop-domain-hint sp)
                             :params (append (list :spu-slot w
                                                   :stream-total-bytes wb
                                                   :stream-tile-bytes res-tile-b
                                                   :stream-tiles w-tiles
                                                   :double-buffer-p double-buffer-p)
                                             (cop-params sp))
                             :label (intern (format nil "~A-SPU~D" (or (cop-label sp) 'TILE) w) :keyword))
                            out)
                      (incf next-id)
                      (incf offset wb)))))
              (push sp out))))))

  (defun cell-plan-dag (specs &key (mode :static) (tile-for-ls nil) (spu-count +cell-spu-cores+)
                                   (double-buffer-p t) (max-tile-bytes nil)
                                   initial-residency final-residency
                                   (live-outs nil live-outs-p) transient available-domains)
    "Plan a heterogeneous Cell DAG from declarative CELL-OP specs using core:PASSPLAN-SOLVE :cell
     and verify it with core:PASSPLAN-VERIFY (never returning an unverified schedule).
     -> (values plan effective-specs verify-result)."
    (let* ((eff-specs (if tile-for-ls
                          (cell-tile-specs specs :spu-count spu-count
                                                 :double-buffer-p double-buffer-p
                                                 :max-tile-bytes max-tile-bytes)
                          specs))
           ;; Ensure positive unique IDs
           (id-counter 0)
           (norm-specs
             (mapcar (lambda (sp)
                       (incf id-counter)
                       (if (> (cop-id sp) 0)
                           sp
                           (let ((cp (copy-cell-op sp)))
                             (setf (cop-id cp) id-counter)
                             cp)))
                     eff-specs))
           (pass-ops (mapcar #'cell-op->pass-op norm-specs))
           (plan (if live-outs-p
                     (passplan-solve :cell pass-ops :mode mode
                                     :initial-residency initial-residency
                                     :final-residency final-residency
                                     :live-outs live-outs :transient transient
                                     :available-domains available-domains)
                     (passplan-solve :cell pass-ops :mode mode
                                     :initial-residency initial-residency
                                     :final-residency final-residency
                                     :transient transient
                                     :available-domains available-domains)))
           (ver (if live-outs-p
                    (passplan-verify pass-ops plan :host :cell :live-outs live-outs
                                     :transient transient :available-domains available-domains)
                    (passplan-verify pass-ops plan :host :cell
                                     :transient transient :available-domains available-domains))))
      (unless (eq (car ver) :ok)
        (error "cell-plan-dag: PASSPLAN-VERIFY failed: ~S" ver))
      (values plan norm-specs ver)))

  ;; ---- Real PPU machine-code emitters (isa.ppc:ppu-assemble) ---------------------------------------

  (defun ppu-load-u32 (reg val)
    "PPU instruction forms loading unsigned 32-bit immediate VAL into GPR REG."
    (let ((hi (ldb (byte 16 16) val))
          (lo (ldb (byte 16 0) val)))
      (cond
        ((<= val #x7FFF) (list `(li ,reg ,val)))
        ((= hi 0)        (list `(li ,reg 0) `(ori ,reg ,reg ,lo)))
        ((= lo 0)        (append (list `(lis ,reg ,hi))
                                 (when (>= hi #x8000) (list `(clrldi ,reg ,reg 32)))))
        (t               (append (list `(lis ,reg ,hi) `(ori ,reg ,reg ,lo))
                                 (when (>= hi #x8000) (list `(clrldi ,reg ,reg 32))))))))

  (defun cell-emit-ppu-scalar-ctrl (src-ea dst-ea count &key (mul 3) (add 7) (mask #x5A5A) (thresh 16))
    "Emit real PPU 64-bit scalar control kernel:
       for i in 0..count-1:
         v = mem32[src + 4*i]
         r = ((v * mul + add) ^ mask) + (v >= thresh ? 1 : 0)
         mem32[dst + 4*i] = r"
    (let ((lbl-loop (gensym "PPU_SC_LOOP"))
          (lbl-skip (gensym "PPU_SC_SKIP")))
      (append
       (ppu-load-u32 3 src-ea)
       (ppu-load-u32 4 dst-ea)
       (ppu-load-u32 5 count)
       (ppu-load-u32 6 mul)
       (ppu-load-u32 7 mask)
       `((mtctr 5)
         ,lbl-loop
         (lwz 8 0 3)
         (mullw 9 8 6)
         (addi 9 9 ,add)
         (xor 9 9 7)
         (cmpwi 8 ,thresh)
         (blt ,lbl-skip)
         (addi 9 9 1)
         ,lbl-skip
         (stw 9 0 4)
         (addi 3 3 4)
         (addi 4 4 4)
         (bdnz ,lbl-loop)))))

  (defun cell-emit-ppu-vmx-saxpy (src-ea dst-ea quad-count const-ea)
    "Emit real PPU VMX 128-bit SIMD SAXPY loop: dst[q] = a * src[q] + b (4x f32 per quadword).
     CONST-EA holds 16-byte splat(a) at +0 and 16-byte splat(b) at +16."
    (let ((lbl-loop (gensym "PPU_VMX_LOOP")))
      (append
       (ppu-load-u32 3 src-ea)
       (ppu-load-u32 4 dst-ea)
       (ppu-load-u32 5 quad-count)
       (ppu-load-u32 6 const-ea)
       (ppu-load-u32 7 16)
       `((lvx 20 0 6)         ; v20 = splat(a)
         (lvx 21 7 6)         ; v21 = splat(b)
         (mtctr 5)
         ,lbl-loop
         (lvx 10 0 3)         ; v10 = x
         (vmaddfp 10 10 20 21) ; v10 = x * a + b
         (stvx 10 0 4)
         (addi 3 3 16)
         (addi 4 4 16)
         (bdnz ,lbl-loop)))))

  (defun cell-emit-ppu-rsx-kick (control-ea put-offset &key (with-sync t))
    "Emit real PPU MMIO FIFO PUT doorbell write with optional eieio/sync fence."
    (append
     (when with-sync '((eieio)))
     (ppu-load-u32 11 control-ea)
     (ppu-load-u32 12 put-offset)
     '((stw 12 0 11)
       (sync))))

  ;; ---- Real SPU 128-bit SIMD + 16 KiB-chunked MFC DMA emitters (isa.spu:spu-assemble) --------------

  (defun spu-load-u32 (reg val)
    "SPU instruction forms loading unsigned 32-bit VAL into all 4 word lanes of GPR REG."
    (let ((hi (ldb (byte 16 16) val))
          (lo (ldb (byte 16 0) val)))
      (cond
        ((<= val #x3FFFF) (list (spu-i 'ila reg val)))
        ((= lo 0)         (list (spu-i 'ilhu reg hi)))
        (t                (list (spu-i 'ilhu reg hi) (spu-i 'iohl reg lo))))))

  (defun cell-emit-spu-mfc-dma (ls-addr ea bytes direction &key (tag 0) (wait-p t))
    "Emit real SPU MFC DMA channel sequence respecting the hardware 16 KiB (+CELL-MFC-MAX-DMA-BYTES+)
     maximum transfer size per command. DIRECTION is :get (#x40, EA->LS) or :put (#x20, LS->EA).
     Uses scratch GPRs r1..r8."
    (let* ((cmd (ecase direction (:get #x40) (:put #x20)))
           (max-chunk +cell-mfc-max-dma-bytes+)
           (forms nil)
           (off 0)
           (chunk-count 0))
      ;; Zero MFC_EAH once (32-bit PS3 effective address)
      (push (spu-i 'il 2 0) forms)
      (push (spu-i 'wrch 17 2) forms)
      (push (spu-i 'il 5 tag) forms)
      (push (spu-i 'wrch 20 5) forms)
      (push (spu-i 'il 6 cmd) forms)
      (loop while (< off bytes) do
        (let ((sz (min max-chunk (- bytes off))))
          (dolist (f (spu-load-u32 1 (+ ls-addr off))) (push f forms))
          (push (spu-i 'wrch 16 1) forms)
          (dolist (f (spu-load-u32 3 (+ ea off))) (push f forms))
          (push (spu-i 'wrch 18 3) forms)
          (dolist (f (spu-load-u32 4 sz)) (push f forms))
          (push (spu-i 'wrch 19 4) forms)
          (push (spu-i 'wrch 21 6) forms)
          (incf off sz)
          (incf chunk-count)))
      (when wait-p
        (push (spu-i 'il 7 (ash 1 tag)) forms)
        (push (spu-i 'wrch 22 7) forms)
        (push (spu-i 'il 8 2) forms)
        (push (spu-i 'wrch 23 8) forms)
        (push (spu-i 'rdch 9 24) forms))
      (values (nreverse forms) chunk-count)))

  (defun cell-emit-spu-mfc-wait (tag)
    "Emit SPU MFC tag barrier wait on TAG (uses r7..r9)."
    (list (spu-i 'il 7 (ash 1 tag))
          (spu-i 'wrch 22 7)
          (spu-i 'il 8 2)
          (spu-i 'wrch 23 8)
          (spu-i 'rdch 9 24)))

  (defun cell-emit-spu-saxpy-body (ls-src ls-dst quad-count a-reg b-reg)
    "Emit 4x-unrolled dual-pipe (even FMA / odd LQD+STQD) 128-bit SPU SIMD SAXPY loop over
     QUAD-COUNT quadwords in Local Store. Assumes QUAD-COUNT >= 1."
    (let* ((unroll4 (floor quad-count 4))
           (rem (mod quad-count 4))
           (forms nil)
           (lbl4 (gensym "SPU_SAXPY4"))
           (lbl1 (gensym "SPU_SAXPY1")))
      (dolist (f (spu-load-u32 30 ls-src)) (push f forms))
      (dolist (f (spu-load-u32 31 ls-dst)) (push f forms))
      (when (> unroll4 0)
        (dolist (f (spu-load-u32 32 unroll4)) (push f forms))
        (push lbl4 forms)
        ;; 4x unrolled even/odd dual-pipe interleaved loads, FMAs, stores, and loop updates
        (push (spu-i 'lqd 10 0 30) forms)
        (push (spu-i 'lqd 11 16 30) forms)
        (push (spu-i 'lqd 12 32 30) forms)
        (push (spu-i 'lqd 13 48 30) forms)
        (push (spu-i 'fma 10 10 a-reg b-reg) forms)
        (push (spu-i 'ai 30 30 64) forms)
        (push (spu-i 'fma 11 11 a-reg b-reg) forms)
        (push (spu-i 'stqd 10 0 31) forms)
        (push (spu-i 'fma 12 12 a-reg b-reg) forms)
        (push (spu-i 'stqd 11 16 31) forms)
        (push (spu-i 'fma 13 13 a-reg b-reg) forms)
        (push (spu-i 'stqd 12 32 31) forms)
        (push (spu-i 'ai 32 32 -1) forms)
        (push (spu-i 'stqd 13 48 31) forms)
        (push (spu-i 'ai 31 31 64) forms)
        (push (spu-i 'brnz 32 lbl4) forms))
      (when (> rem 0)
        (dolist (f (spu-load-u32 32 rem)) (push f forms))
        (push lbl1 forms)
        (push (spu-i 'lqd 10 0 30) forms)
        (push (spu-i 'ai 30 30 16) forms)
        (push (spu-i 'fma 10 10 a-reg b-reg) forms)
        (push (spu-i 'stqd 10 0 31) forms)
        (push (spu-i 'ai 32 32 -1) forms)
        (push (spu-i 'ai 31 31 16) forms)
        (push (spu-i 'brnz 32 lbl1) forms))
      (nreverse forms)))

  (defun cell-emit-spu-simd-saxpy (src-ea dst-ea bytes &key (a-bits #x40000000) (b-bits #x3FC00000)
                                                            (ls-buf #x4000) (stop-code #x10))
    "Emit a complete, LS-resident SPU 128-bit SIMD SAXPY program with 16 KiB-chunked MFC DMA get/put.
     Returns (values asm-forms dma-chunks-total)."
    (let* ((quads (floor bytes 16)))
      (multiple-value-bind (dma-get get-chunks)
          (cell-emit-spu-mfc-dma ls-buf src-ea bytes :get :tag 0 :wait-p t)
        (multiple-value-bind (dma-put put-chunks)
            (cell-emit-spu-mfc-dma ls-buf dst-ea bytes :put :tag 0 :wait-p t)
          (values
           (append
            (spu-load-u32 20 a-bits)
            (spu-load-u32 21 b-bits)
            dma-get
            (cell-emit-spu-saxpy-body ls-buf ls-buf quads 20 21)
            dma-put
            (list (spu-i 'stop stop-code)))
           (+ get-chunks put-chunks))))))

  (defun cell-emit-spu-simd-stream (src-ea dst-ea total-bytes tile-bytes
                                    &key (a-bits #x40000000) (b-bits #x3FC00000)
                                         (ls-buf-a #x4000) (ls-buf-b nil) (stop-code #x10))
    "Emit a real double-buffered ping-pong SPU streaming kernel for workloads exceeding 256 KiB LS.
     Alternates LS buffer A (tag 0) and LS buffer B (tag 1), issuing the next tile's MFC DMA GET
     before computing the current tile, and issuing PUT asynchronously while the next tile computes.
     Returns (values asm-forms dma-chunks-total tile-count)."
    (let* ((buf-b (or ls-buf-b (+ ls-buf-a tile-bytes)))
           (ntiles (ceiling total-bytes tile-bytes))
           (forms (append (spu-load-u32 20 a-bits)
                          (spu-load-u32 21 b-bits)))
           (chunks 0))
      (when (> (+ buf-b tile-bytes) +cell-spu-ls-bytes+)
        (error "cell-emit-spu-simd-stream: double-buffered LS footprint #x~X exceeds 256 KiB Local Store"
               (+ buf-b tile-bytes)))
      ;; Kick tile 0 GET into buffer A (tag 0) without waiting yet
      (let ((sz0 (min tile-bytes total-bytes)))
        (multiple-value-bind (g0 c0)
            (cell-emit-spu-mfc-dma ls-buf-a src-ea sz0 :get :tag 0 :wait-p nil)
          (setq forms (append forms g0))
          (incf chunks c0)))
      ;; Pipeline tiles 0 .. ntiles-1
      (dotimes (ti ntiles)
        (let* ((cur-buf (if (evenp ti) ls-buf-a buf-b))
               (cur-tag (if (evenp ti) 0 1))
               (nxt-buf (if (evenp ti) buf-b ls-buf-a))
               (nxt-tag (if (evenp ti) 1 0))
               (cur-off (* ti tile-bytes))
               (cur-sz (min tile-bytes (- total-bytes cur-off)))
               (cur-quads (floor cur-sz 16)))
          ;; Wait for current tile GET (tag cur-tag)
          (setq forms (append forms (cell-emit-spu-mfc-wait cur-tag)))
          ;; Overlap: kick next tile GET into nxt-buf (nxt-tag) before computing current tile!
          (when (< (+ ti 1) ntiles)
            (let* ((nxt-off (* (+ ti 1) tile-bytes))
                   (nxt-sz (min tile-bytes (- total-bytes nxt-off))))
              ;; Ensure previous PUT on nxt-tag completed before reusing nxt-buf
              (when (>= ti 1)
                (setq forms (append forms (cell-emit-spu-mfc-wait nxt-tag))))
              (multiple-value-bind (gn cn)
                  (cell-emit-spu-mfc-dma nxt-buf (+ src-ea nxt-off) nxt-sz :get :tag nxt-tag :wait-p nil)
                (setq forms (append forms gn))
                (incf chunks cn))))
          ;; Compute current tile in cur-buf
          (setq forms (append forms (cell-emit-spu-saxpy-body cur-buf cur-buf cur-quads 20 21)))
          ;; Issue PUT from cur-buf to dst-ea + cur-off on cur-tag
          (multiple-value-bind (pc cp)
              (cell-emit-spu-mfc-dma cur-buf (+ dst-ea cur-off) cur-sz :put :tag cur-tag :wait-p nil)
            (setq forms (append forms pc))
            (incf chunks cp))))
      ;; Final drain of last active tag(s)
      (setq forms (append forms (cell-emit-spu-mfc-wait 0)))
      (when (> ntiles 1)
        (setq forms (append forms (cell-emit-spu-mfc-wait 1))))
      (setq forms (append forms (list (spu-i 'stop stop-code))))
      (values forms chunks ntiles)))

  ;; ---- Real RSX FIFO pushbuffer emitters (isa.rsx:rsx-assemble & rsx-emit-*) -----------------------

  (defun cell-emit-rsx-barrier (prim &key (sem-offset #x40) (sem-value #x00010001))
    "Map a declarative :cell passplan barrier primitive to real RSX FIFO method item(s)."
    (case prim
      (:rsx-inv-vertex '((NV4097_INVALIDATE_VERTEX_CACHE_FILE 0)))
      (:rsx-inv-tex-l2 '((NV4097_INVALIDATE_L2 0)))
      (:rsx-inv-zcull  '((NV4097_ZCULL_SYNC 0)))
      (:rsx-be-sem     `((NV4097_SET_CONTEXT_DMA_SEMAPHORE #x66606660)
                         (NV4097_SET_SEMAPHORE_OFFSET ,sem-offset)
                         (NV4097_BACK_END_WRITE_SEMAPHORE_RELEASE ,sem-value)))
      (:cell-full-sync '((NV4097_WAIT_FOR_IDLE 0)))
      (otherwise nil)))

  (defun cell-emit-rsx-words (rsx io words)
    "Write assembled RSX pushbuffer WORDS into RSX IO memory via static-subset RSX-EMIT-WORD."
    (dolist (w words io)
      (setq io (rsx-emit-word rsx io w))))

  ;; ---- Full declarative Cell schedule lowerer ------------------------------------------------------

  (defun cell-lower-plan (plan specs &key (ppu-org #x10000) (spu-org 0) (rsx-io-org #x1000)
                                          (rsx-control-ea #x0FFFF000) (rsx-label-offset #x40)
                                          (sem-value #x00010001))
    "Lower a verified :cell PASSPLAN schedule and its CELL-OP specs into real executable PPU, SPU,
     and RSX machine words using isa.ppc:ppu-assemble, isa.spu:spu-assemble, and isa.rsx:rsx-assemble.
     Returns a complete Cell Dispatch Bundle plist."
    (let ((spec-by-id (make-hash-table :test 'eql))
          (ppu-programs nil)
          (spu-programs nil)
          (rsx-items nil)
          (cur-ppu-org ppu-org)
          (rsx-surface-bound nil)
          (sem-emitted nil)
          (spu-dma-chunks 0)
          (spu-dma-bytes 0)
          (rsx-barriers-emitted nil))
      (dolist (sp specs) (setf (gethash (cop-id sp) spec-by-id) sp))
      (flet ((emit-ppu-prog (label forms op-id bytes)
               (let ((words (ppu-assemble forms cur-ppu-org)))
                 (push (list :label label :op-id op-id :org cur-ppu-org
                             :end (+ cur-ppu-org (* 4 (length words)))
                             :forms forms :words words :insn-count (length words) :bytes bytes)
                       ppu-programs)
                 (incf cur-ppu-org (* 4 (+ (length words) 4)))))
             (emit-spu-prog (label forms op-id slot dma-chunks dma-bytes tile-count total-bytes)
               (let ((words (spu-assemble forms :origin spu-org)))
                 (push (list :label label :op-id op-id :spu-slot slot :org spu-org
                             :forms forms :words words :insn-count (length words)
                             :dma-chunks dma-chunks :dma-bytes dma-bytes
                             :tile-count tile-count :total-bytes total-bytes)
                       spu-programs)
                 (incf spu-dma-chunks dma-chunks)
                 (incf spu-dma-bytes dma-bytes)))
             (ensure-rsx-surface (sp)
               (unless rsx-surface-bound
                 (let* ((p (cop-params sp))
                        (w (or (getf p :width) 256))
                        (h (or (getf p :height) 256))
                        (off (cop-dst-ea sp)))
                   (push '(NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000) rsx-items)
                   (push `(NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash w 16) ,(ash h 16) #x148 ,(* w 4) 0 ,off)
                         rsx-items)
                   (push '(NV4097_SET_SURFACE_COLOR_TARGET 1) rsx-items)
                   (setq rsx-surface-bound t)))))
        ;; Walk the solver's verified timeline in causal order
        (dolist (item (getf plan :timeline))
          (cond
            ((eq (car item) :transfer)
             ;; Cross-memory transfer metadata is realized in SPU MFC DMA / RSX NV0039 / PPU kick
             nil)
            ((eq (car item) :barrier)
             (let ((b (cdr item)))
               (dolist (prim (getf b :primitives))
                 (let ((ritems (cell-emit-rsx-barrier prim :sem-offset rsx-label-offset :sem-value sem-value)))
                   (when ritems
                     (push prim rsx-barriers-emitted)
                     (when (eq prim :rsx-be-sem) (setq sem-emitted t))
                     (dolist (ri ritems) (push ri rsx-items)))))))
            ((eq (getf item :kind) :render-pass)
             ;; Fused RSX render pass: honour folded :load-clear and emit all draws in one pass!
             (let* ((s-ops (getf item :ops))
                    (folded (getf item :folded-clear-ids)))
               ;; Emit folded clear via NV4097_CLEAR_SURFACE first (pass begin load-clear)
               (dolist (po s-ops)
                 (let ((sp (gethash (po-id po) spec-by-id)))
                   (when (and sp (member (po-id po) folded))
                     (ensure-rsx-surface sp)
                     (let ((clr (or (getf (cop-params sp) :clear-color) #xFF112233)))
                       (push `(NV4097_SET_COLOR_CLEAR_VALUE ,clr) rsx-items)
                       (push '(NV4097_CLEAR_SURFACE #xF0) rsx-items)))))
               ;; Emit non-folded draws/clears inside the pass
               (dolist (po s-ops)
                 (let ((sp (gethash (po-id po) spec-by-id)))
                   (when (and sp (not (member (po-id po) folded)))
                     (ensure-rsx-surface sp)
                     (case (cop-kind sp)
                       (:clear
                        (let ((clr (or (getf (cop-params sp) :clear-color) #xFF112233)))
                          (push `(NV4097_SET_COLOR_CLEAR_VALUE ,clr) rsx-items)
                          (push '(NV4097_CLEAR_SURFACE #xF0) rsx-items)))
                       (:draw
                        (let* ((p (cop-params sp))
                               (vfirst (or (getf p :first-vertex) 0))
                               (vcount (max 3 (or (getf p :vertex-count) 3))))
                          (push '(NV4097_SET_BEGIN_END 5) rsx-items)
                          (push `(NV4097_DRAW_ARRAYS ,(logior vfirst (ash (- vcount 1) 24))) rsx-items)
                          (push '(NV4097_SET_BEGIN_END 0) rsx-items)))))))))
            (t
             ;; Standalone :op step on :ppu, :spu, or :rsx
             (let* ((eng (getf item :engine))
                    (po (getf item :op))
                    (sp (gethash (po-id po) spec-by-id))
                    (p (and sp (cop-params sp))))
               (when sp
                 (ecase eng
                   (:ppu
                    (case (cop-kernel sp)
                      (:scalar-ctrl
                       (let ((cnt (max 1 (if (integerp (cop-items sp)) (cop-items sp) (floor (cop-bytes sp) 4)))))
                         (emit-ppu-prog (or (cop-label sp) :ppu-scalar)
                                        (cell-emit-ppu-scalar-ctrl
                                         (cop-src-ea sp) (cop-dst-ea sp) cnt
                                         :mul (or (getf p :mul) 3)
                                         :add (or (getf p :add) 7)
                                         :mask (or (getf p :mask) #x5A5A)
                                         :thresh (or (getf p :thresh) 16))
                                        (cop-id sp) (cop-bytes sp))))
                      (:vec-saxpy
                       (let ((quads (max 1 (floor (cop-bytes sp) 16))))
                         (emit-ppu-prog (or (cop-label sp) :ppu-vmx)
                                        (cell-emit-ppu-vmx-saxpy
                                         (cop-src-ea sp) (cop-dst-ea sp) quads (cop-aux-ea sp))
                                        (cop-id sp) (cop-bytes sp))))
                      (otherwise nil)))
                   (:spu
                    (let* ((slot (or (getf p :spu-slot) (length spu-programs)))
                           (a-bits (or (getf p :a-bits) #x40000000))
                           (b-bits (or (getf p :b-bits) #x3FC00000))
                           (stream-total (getf p :stream-total-bytes))
                           (stream-tile (getf p :stream-tile-bytes))
                           (exec-bytes (or (getf p :exec-bytes) stream-total (cop-bytes sp))))
                      (if (and stream-total stream-tile (> stream-total stream-tile))
                          ;; Double-buffered ping-pong streaming kernel (executes exec-bytes slice if requested)
                          (multiple-value-bind (forms chunks ntiles)
                              (cell-emit-spu-simd-stream
                               (cop-src-ea sp) (cop-dst-ea sp) exec-bytes stream-tile
                               :a-bits a-bits :b-bits b-bits)
                            (emit-spu-prog (or (cop-label sp) :spu-stream) forms (cop-id sp) slot
                                           chunks (* 2 exec-bytes) ntiles stream-total))
                          ;; Single-tile LS-resident SIMD kernel (16 KiB MFC chunks)
                          (multiple-value-bind (forms chunks)
                              (cell-emit-spu-simd-saxpy
                               (cop-src-ea sp) (cop-dst-ea sp) (cop-bytes sp)
                               :a-bits a-bits :b-bits b-bits)
                            (emit-spu-prog (or (cop-label sp) :spu-simd) forms (cop-id sp) slot
                                           chunks (* 2 (cop-bytes sp)) 1 (cop-bytes sp))))))
                   (:rsx
                    (case (cop-kind sp)
                      (:copy
                       (let* ((src-dma (rsx-dma-for-space (cop-src-space sp)))
                              (dst-dma (rsx-dma-for-space (cop-dst-space sp)))
                              (len (max 4 (cop-bytes sp)))
                              (line-b (min 4096 len))
                              (lines (max 1 (floor len line-b))))
                         (push `(NV0039_SET_CONTEXT_DMA_BUFFER_IN ,src-dma ,dst-dma) rsx-items)
                         (push `(NV0039_OFFSET_IN ,(cop-src-ea sp) ,(cop-dst-ea sp)
                                                  ,line-b ,line-b ,line-b ,lines #x101 0)
                               rsx-items)))
                      (:clear
                       (ensure-rsx-surface sp)
                       (let ((clr (or (getf p :clear-color) #xFF112233)))
                         (push `(NV4097_SET_COLOR_CLEAR_VALUE ,clr) rsx-items)
                         (push '(NV4097_CLEAR_SURFACE #xF0) rsx-items)))
                      (:flip
                       ;; Emit clean back-end semaphore release on frame end if not already emitted
                       (unless sem-emitted
                         (dolist (ri (cell-emit-rsx-barrier :rsx-be-sem
                                                            :sem-offset rsx-label-offset
                                                            :sem-value sem-value))
                           (push ri rsx-items))
                         (setq sem-emitted t)))
                      (otherwise nil)))))))))
        ;; Finalize RSX pushbuffer and emit PPU FIFO PUT kick if RSX has commands
        (setq rsx-items (nreverse rsx-items))
        (let* ((rsx-words (if rsx-items (rsx-assemble rsx-io-org rsx-items) nil))
               (rsx-put-end (+ rsx-io-org (* 4 (length rsx-words)))))
          (when rsx-words
            (emit-ppu-prog :ppu-rsx-kick
                           (cell-emit-ppu-rsx-kick rsx-control-ea rsx-put-end :with-sync t)
                           0 0))
          (setq ppu-programs (nreverse ppu-programs)
                spu-programs (nreverse spu-programs))
          (list :host :cell
                :mode (getf plan :mode)
                :plan plan
                :ppu-programs ppu-programs
                :spu-programs spu-programs
                :rsx-io-org rsx-io-org
                :rsx-put-end rsx-put-end
                :rsx-items rsx-items
                :rsx-words rsx-words
                :rsx-barriers (nreverse rsx-barriers-emitted)
                :stats (list :ppu-program-count (length ppu-programs)
                             :ppu-static-insns (reduce #'+ ppu-programs :key (lambda (x) (getf x :insn-count)) :initial-value 0)
                             :spu-program-count (length spu-programs)
                             :spu-static-insns (reduce #'+ spu-programs :key (lambda (x) (getf x :insn-count)) :initial-value 0)
                             :spu-dma-chunks spu-dma-chunks
                             :spu-dma-bytes spu-dma-bytes
                             :rsx-method-items (length rsx-items)
                             :rsx-fifo-words (length rsx-words)
                             :render-passes (getf plan :render-pass-count)
                             :async-groups (length (getf plan :async-groups))))))))

  (defun cell-emit-schedule (specs &rest keys)
    "One-shot declarative pipeline: plan with CELL-PLAN-DAG, verify with PASSPLAN-VERIFY, and lower
     to executable PPU/SPU/RSX machine words with CELL-LOWER-PLAN."
    (multiple-value-bind (plan eff-specs ver)
        (apply #'cell-plan-dag specs keys)
      (declare (ignore ver))
      (cell-lower-plan plan eff-specs)))

  ;; ---- Instruction-level Cell cost evaluator & live multi-engine executor --------------------------

  (defun cell-spu-pipe-balance (forms)
    "Count even-pipe vs odd-pipe SPU instructions in assembled FORMS using ISA.SPU:SPU-INSN-PIPE."
    (let ((even 0) (odd 0))
      (dolist (f forms (values even odd))
        (when (and (consp f) (not (keywordp (car f))))
          (if (eq (spu-insn-pipe (car f)) :odd)
              (incf odd)
              (incf even))))))

  (defun cell-bundle-cost-ns (bundle &key (ppu-dyn-insns nil) (spu-dyn-insns nil))
    "Estimate hardware Cell execution nanoseconds for BUNDLE from emitted instruction counts,
     SPU even/odd dual-pipe balance, MFC DMA transfers, and RSX FIFO methods using CELL-PPU,
     CELL-SPU, and RSX-NV47 models."
    (let* ((ppu-m (find-cost-model 'cell-ppu))
           (spu-m (find-cost-model 'cell-spu))
           (rsx-m (find-cost-model 'rsx-nv47))
           (pp (costm-props ppu-m))
           (sp (costm-props spu-m))
           (rp (costm-props rsx-m))
           (ppu-mhz (getf pp :clock-mhz))
           (spu-mhz (getf sp :clock-mhz))
           (rsx-mhz (getf rp :clock-mhz))
           (ppu-progs (getf bundle :ppu-programs))
           (spu-progs (getf bundle :spu-programs))
           (rsx-items (getf bundle :rsx-items))
           ;; PPU compute ns (in-order PPE IPC + CELL-PPU L1/L2/XDR cache miss & streaming floor)
           (ppu-ipc (/ (float (or (getf pp :in-order-ipc-milli) 330) 1d0) 1000.0d0))
           (ppu-insns (or ppu-dyn-insns (getf (getf bundle :stats) :ppu-static-insns) 0))
           (ppu-bytes (reduce #'+ ppu-progs :key (lambda (x) (or (getf x :bytes) 0)) :initial-value 0))
           (ppu-ws (* 2 ppu-bytes))
           (ppu-lines (ceiling ppu-ws (getf pp :cache-line)))
           (ppu-mem-lat (ppc-working-set-latency-cycles ppu-ws ppu-m))
           (ppu-miss-cyc (if (> ppu-ws (getf pp :l1d-size))
                             (* ppu-lines (max 0 (- ppu-mem-lat (getf pp :l1-hit-cycles))))
                             0))
           (ppu-cycles (+ (ceiling ppu-insns ppu-ipc) ppu-miss-cyc))
           (ppu-comp-ns (if (> ppu-insns 0)
                            (+ (getf pp :dispatch-overhead-ns)
                               (max (if (> ppu-ws (getf pp :l2-size))
                                        (ceiling (* ppu-ws 1000) (getf pp :xdr-stream-mbps))
                                        0)
                                    (ceiling (* ppu-cycles 1000) ppu-mhz)))
                            0))
           ;; SPU parallel wall-clock ns across active SPUs (max per-SPU compute + MFC DMA, bounded by shared XDR)
           (spu-ipc (/ (float (or (getf sp :in-order-ipc-milli) 550) 1d0) 1000.0d0))
           (spu-ns 0)
           (spu-total-dma-b 0))
      (when spu-progs
        (let ((max-worker-ns 0)
              (nworkers (length spu-progs)))
          (dolist (prog spu-progs)
            (let* ((w-insns (if spu-dyn-insns
                                (ceiling spu-dyn-insns nworkers)
                                (getf prog :insn-count)))
                   ;; Effective in-order SPU loop IPC from CELL-SPU (:in-order-ipc-milli)
                   (w-cycles (ceiling w-insns spu-ipc))
                   (w-comp-ns (ceiling (* w-cycles 1000) spu-mhz))
                   (tot-b (or (getf prog :total-bytes) (floor (getf prog :dma-bytes) 2)))
                   (dma-in (spu-dma-time-ns tot-b :space :xdr :direction :get :wait-p t :model spu-m))
                   (dma-out (spu-dma-time-ns tot-b :space :xdr :direction :put :wait-p t :model spu-m))
                   (w-ns (+ (getf sp :dispatch-overhead-ns)
                            (if (> (or (getf prog :tile-count) 1) 1)
                                ;; Double-buffered streaming overlaps compute with DMA!
                                (max w-comp-ns (+ dma-in dma-out))
                                (+ dma-in w-comp-ns dma-out)))))
              (incf spu-total-dma-b (* 2 tot-b))
              (when (> w-ns max-worker-ns) (setq max-worker-ns w-ns))))
          (let ((xdr-floor (ceiling (* spu-total-dma-b 1000) (getf sp :xdr-effective-mbps))))
            (setq spu-ns (max max-worker-ns (+ (getf sp :dispatch-overhead-ns) xdr-floor))))))
      ;; RSX FIFO ns from actual emitted RSX method classes
      (let ((rsx-ns 0))
        (when rsx-items
          (let ((method-cost (reduce #'+ rsx-items
                                     :key (lambda (it)
                                            (if (and (consp it) (symbolp (car it)) (not (keywordp (car it))))
                                                (rsx-method-cost (car it))
                                                1))
                                     :initial-value 0)))
            (setq rsx-ns (+ (getf rp :fifo-submit-ns)
                            (ceiling (* method-cost 20 1000) rsx-mhz)))))
        (let ((total-ns (+ ppu-comp-ns spu-ns rsx-ns)))
          (values total-ns
                  (list :total-ns total-ns :ppu-ns ppu-comp-ns :spu-ns spu-ns :rsx-ns rsx-ns))))))

  (defun cell-execute-bundle (bundle &key (rsx nil) (ppu nil) (ppu-limit 500000) (spu-limit 500000) (rsx-limit 1000))
    "Execute every emitted PPU program (isa.ppc:ppu-run), SPU program with real MFC DMA
     (isa.spu:spu-run), and RSX FIFO pushbuffer (isa.rsx:rsx-run) in BUNDLE against shared guest
     memory. Returns exact dynamic execution telemetry."
    (let ((pcpu (or ppu (make-ppu)))
          (ppu-steps 0)
          (spu-steps 0)
          (spu-runs 0)
          (rsx-cmds 0)
          (rsx-words (getf bundle :rsx-words)))
      ;; 1. Load RSX pushbuffer into IO memory (before PPU kick updates PUT)
      (when (and rsx rsx-words)
        (let ((io-org (getf bundle :rsx-io-org)))
          (cell-emit-rsx-words rsx io-org rsx-words)
          (mem-write 32 (+ (rsx-control rsx) 4) io-org)
          (mem-write 32 (rsx-control rsx) io-org)))
      ;; 2. Execute PPU scalar / VMX / control programs (except final RSX kick, run after SPU prep!)
      (dolist (prog (getf bundle :ppu-programs))
        (unless (eq (getf prog :label) :ppu-rsx-kick)
          (let* ((org (getf prog :org))
                 (end (ppu-load-program (getf prog :forms) org)))
            (setf (ppu-pc pcpu) org)
            (let ((n (ppu-run pcpu end ppu-limit)))
              (unless (= (ppu-pc pcpu) end)
                (error "cell-execute-bundle: PPU ~S stopped at #x~X (expected #x~X) after ~D steps"
                       (getf prog :label) (ppu-pc pcpu) end n))
              (incf ppu-steps n)))))
      ;; 3. Execute SPU programs (each with its own 256 KiB Local Store + live MFC DMA to shared XDR!)
      (dolist (prog (getf bundle :spu-programs))
        (let ((scpu (make-spu)))
          (spu-load-words scpu (getf prog :words) (getf prog :org))
          (spu-start scpu (getf prog :org))
          (let ((n (spu-run scpu spu-limit)))
            (unless (and (/= (logand (spu-status scpu) +spu-stopped+) 0)
                         (= (spu-mfc-error scpu) 0))
              (error "cell-execute-bundle: SPU ~S failed (status #x~X, mfc-err #x~X, steps ~D)"
                     (getf prog :label) (spu-status scpu) (spu-mfc-error scpu) n))
            (incf spu-steps n)
            (incf spu-runs))))
      ;; 4. Execute PPU RSX FIFO PUT kick + run RSX FIFO command processor
      (dolist (prog (getf bundle :ppu-programs))
        (when (eq (getf prog :label) :ppu-rsx-kick)
          (let* ((org (getf prog :org))
                 (end (ppu-load-program (getf prog :forms) org)))
            (setf (ppu-pc pcpu) org)
            (let ((n (ppu-run pcpu end ppu-limit)))
              (unless (= (ppu-pc pcpu) end)
                (error "cell-execute-bundle: PPU RSX kick stopped at #x~X" (ppu-pc pcpu)))
              (incf ppu-steps n)))))
      (when (and rsx rsx-words)
        (setq rsx-cmds (rsx-run rsx rsx-limit))
        (unless (= (rsx-status rsx) +rsx-idle+)
          (error "cell-execute-bundle: RSX stopped with status ~D (expected idle)" (rsx-status rsx))))
      (list :ppu-insns-executed ppu-steps
            :spu-insns-executed spu-steps
            :spu-engines-run spu-runs
            :rsx-cmds-executed rsx-cmds
            :rsx-draws (if rsx (rsx-draws rsx) 0)
            :rsx-clears (if rsx (rsx-clears rsx) 0)
            :rsx-transfers (if rsx (rsx-transfers rsx) 0)))))
