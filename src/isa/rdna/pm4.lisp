;;;; pm4.lisp - GFX10/GFX12 (RDNA 2 / RDNA 4) compute PM4 packet builder for direct amdgpu DRM submissions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Builds little-endian PM4 Type-3 command streams into a mapped amdgpu BO
;;;; (kmd.lisp) to dispatch xspe-assembled RDNA wave32 compute kernels
;;;; directly on the compute ring (AMDGPU_HW_IP_COMPUTE), matching the
;;;; ABI of src/isel/rdnaxl.lisp and src/isel/grvrdna.lisp (s[0:1] = kernarg
;;;; ptr, s2 = workgroup_id_x, s3 = workgroup_id_y, v0 = thread_id_x, wave32).
;;;;
;;;; Register offsets (SH register base 0x2C00 in dwords, byte 0x00B000) and
;;;; GFX10/GFX12 packet fields from Mesa's src/amd/common/sid.h,
;;;; src/amd/common/ac_barrier.c, src/amd/registers/{gfx103,gfx12,pkt3}.json
;;;; [MESADEV] (MIT), and LLVM's AMDGPU User Guide [LLVMAMDGPU]:
;;;;   COMPUTE_START_X..Z        dword 0x2E04..06  (SH offset 0x204)
;;;;   COMPUTE_NUM_THREAD_X..Z   dword 0x2E07..09  (SH offset 0x207)
;;;;   COMPUTE_PGM_LO/HI         dword 0x2E0C..0D  (SH offset 0x20C)
;;;;   COMPUTE_PGM_RSRC1/2       dword 0x2E12..13  (SH offset 0x212)
;;;;   COMPUTE_RESOURCE_LIMITS   dword 0x2E15      (SH offset 0x215)
;;;;   COMPUTE_TMPRING_SIZE      dword 0x2E18      (SH offset 0x218)
;;;;   COMPUTE_PGM_RSRC3         dword 0x2E28      (SH offset 0x228)
;;;;   COMPUTE_USER_DATA_0..15   dword 0x2E40..4F  (SH offset 0x240)
;;;;   COMPUTE_DISPATCH_INITIATOR:
;;;;     bit 0  COMPUTE_SHADER_EN
;;;;     bit 2  FORCE_START_AT_000
;;;;     bit 15 CS_W32_EN (wave32 on GFX10+)
;;;;   GFX12 differences (gated on (RDNA-GFX) >= 12):
;;;;     COMPUTE_PGM_RSRC1: bit 21 is WG_RR_EN (not DX10_CLAMP) and bit 23 is
;;;;       DISABLE_PERF (not IEEE_MODE); both stay 0 (verified against Mesa
;;;;       gfx12.json and llvm-mc -mcpu=gfx1201).
;;;;     GCR_CNTL: GFX12 has no GL1 cache, so GL1_INV (bit 9) is cleared
;;;;       (Mesa src/amd/common/ac_barrier.c).

(in-package :isa.rdna)

;; PM4 Type-3 opcodes (compute ring: bit 1 of header = shader_type = 1)
(defconstant +pm4-nop+ #x10)
(defconstant +pm4-dispatch-direct+ #x15)
(defconstant +pm4-write-data+ #x37)
(defconstant +pm4-event-write+ #x46)
(defconstant +pm4-release-mem+ #x49)
(defconstant +pm4-acquire-mem+ #x58)
(defconstant +pm4-set-sh-reg+ #x76)

;; GCR_CNTL cache coherency bits (Mesa src/amd/registers/pkt3.json GCR_CNTL, ac_barrier.c):
;;   GLI_INV [1:0]=1 (I$), GL1_RANGE [3:2], GLM_WB [4], GLM_INV [5], GLK_WB [6], GLK_INV [7] (sL0 K$),
;;   GLV_INV [8] (vL0 V$), GL1_INV [9] (GL1$, GFX10/11 only; cleared on GFX12), GL2_US [10],
;;   GL2_RANGE [12:11] (0=ALL, 1=VOL, 2=RANGE [#x1000], 3=ALL_NON_VOL),
;;   GL2_DISCARD [13] (#x2000), GL2_INV [14] (#x4000), GL2_WB [15] (#x8000), SEQ [17:16].
;; Empirical RDNA/AMDGPU cache invalidation rules (etaniv71 docs/14-invalidation-hazards-benefits-and-planning.md):
;;   1. GPU->GPU barriers within 1 IB: emit +gcr-gl0-gl1-inv+ (never touch GL2; avoids 5.94x slowdown).
;;   2. GPU->CPU/VCN publish when GPU still reuses the buffer: emit +gcr-gl2-wb+ without GL2_INV
;;      (keeps lines clean & hot in GL2$: 5.6x faster subsequent GPU reads).
;;   3. GPU->CPU/VCN publish of a small range next to hot GL2 buffers: emit range-scoped PKT3_ACQUIRE_MEM
;;      (GL2_RANGE=2, COHER_BASE = va >> 8, COHER_SIZE = align_up(bytes, 256) >> 8; preserves 100% of
;;      untouched hot GL2$ lines: 5.8x faster reads, 2.27x faster cross-ring parallel plans).
;;   4. Dead dirty scratch in GL2$ before streaming reads: emit +gcr-gl2-discard-inv+ (#x6000) to drop
;;      dirty lines with zero DRAM writebacks (10-28% net speedup).
;;   5. NEVER emit bare GL2_INV (#x4000) without GL2_WB or GL2_DISCARD on dirty lines (2x slower
;;      writeback collision hazard).
;;   6. Semaphore WAIT_REG_MEM: prefer GE (#x15) over EQ (#x13) so monotonic run-ahead never deadlocks.
;; COMPUTE_PGM_RSRC1 fixed bits:
;;   GFX9:     IEEE_MODE [23] | DX10_CLAMP [21] (no WGP_MODE/MEM_ORDERED/FWD_PROGRESS)
;;   GFX10/11: FWD_PROGRESS [31] | MEM_ORDERED [30] | WGP_MODE [29] | IEEE_MODE [23] | DX10_CLAMP [21]
;;   GFX12:    FWD_PROGRESS [31] | MEM_ORDERED [30] | WGP_MODE [29] (bits 21/23 are WG_RR_EN/DISABLE_PERF = 0)
;; GFX9 CP_COHER_CNTL bits (Mesa 26.3.1 [MESADEV], src/amd/registers/gfx9.json, ac_barrier.c, ac_cmdbuf_cp.c):
;;   TC_NC [3], TC_WB [18], TCL1 [22], TC [23], SH_KCACHE [27], SH_ICACHE [29], ME-only no-PFP-sync [31].
;;   (GFX9 L2 WB-only requires TC_WB | TC_NC without TCL1; GFX9 has no GL2_DISCARD bit and scopes
;;    directly via CP_COHER_BASE/SIZE without a separate GL2_RANGE bit.)
(defconstant +gfx9-rsrc1-base+  #x00A00000)
(defconstant +gfx10-rsrc1-base+ #xE0A00000)
(defconstant +gfx12-rsrc1-base+ #xE0000000)

;; COMPUTE_DISPATCH_INITIATOR:
;;   GFX9:  COMPUTE_SHADER_EN (0) | FORCE_START_AT_000 (2) (wave64 only; no CS_W32_EN bit 15)
;;   GFX10+: plus CS_W32_EN (15)
(defconstant +gfx9-dispatch-w64+  #x00000005)
(defconstant +gfx10-dispatch-w32+ #x00008005)

(defmacro rdna-def-pm4-gen-consts ()
  (cond ((>= (rdna-gfx) 12)
         `(progn
            (defconstant +rdna-rsrc1-base+     +gfx12-rsrc1-base+)
            (defconstant +rdna-dispatch-init+  +gfx10-dispatch-w32+)
            (defconstant +gcr-gl0-gl1-inv+     #x00000180)
            (defconstant +gcr-icache-inv+      #x00000181)
            (defconstant +gcr-gl2-wb+          #x00008000)
            (defconstant +gcr-gl2-discard-inv+ #x00006000)
            (defconstant +gcr-gl2-range+       #x00001000)
            (defconstant +gcr-gl2-wb-inv+      #x0000C180)
            (defconstant +gcr-all-inv+         #x0000C181)))
        ((< (rdna-gfx) 10)
         `(progn
            (defconstant +rdna-rsrc1-base+     +gfx9-rsrc1-base+)
            (defconstant +rdna-dispatch-init+  +gfx9-dispatch-w64+)
            (defconstant +gcr-gl0-gl1-inv+     #x88400000)
            (defconstant +gcr-icache-inv+      #xA8400000)
            (defconstant +gcr-gl2-wb+          #x80040008)
            (defconstant +gcr-gl2-discard-inv+ #x80840000)
            (defconstant +gcr-gl2-range+       #x00000000)
            (defconstant +gcr-gl2-wb-inv+      #x88C40000)
            (defconstant +gcr-all-inv+         #xA8C40000)))
        (t
         `(progn
            (defconstant +rdna-rsrc1-base+     +gfx10-rsrc1-base+)
            (defconstant +rdna-dispatch-init+  +gfx10-dispatch-w32+)
            (defconstant +gcr-gl0-gl1-inv+     #x00000380)
            (defconstant +gcr-icache-inv+      #x00000381)
            (defconstant +gcr-gl2-wb+          #x00008000)
            (defconstant +gcr-gl2-discard-inv+ #x00006000)
            (defconstant +gcr-gl2-range+       #x00001000)
            (defconstant +gcr-gl2-wb-inv+      #x0000C380)
            (defconstant +gcr-all-inv+         #x0000C381)))))
(rdna-def-pm4-gen-consts)

;; GFX10 SH register offsets (relative to SH_REG_BASE = 0x2C00 dwords)
(defconstant +sh-compute-start-x+ #x204)
(defconstant +sh-compute-num-thread-x+ #x207)
(defconstant +sh-compute-pgm-lo+ #x20C)
(defconstant +sh-compute-pgm-rsrc1+ #x212)
(defconstant +sh-compute-resource-limits+ #x215)
(defconstant +sh-compute-tmpring-size+ #x218)
(defconstant +sh-compute-pgm-rsrc3+ #x228)
(defconstant +sh-compute-user-data-0+ #x240)

;; V_028A90_CS_PARTIAL_FLUSH (7) | EVENT_INDEX(4) << 8
(defconstant +gfx10-event-cs-partial-flush+ #x00000407)
;; PKT3_NOP one-dword filler (count = 0x3FFF)
(defconstant +pm4-nop-1dw+ #xFFFF1000)

(defstruct (rdna-ib (:conc-name rdna-ib-))
  (map 0 :type u32)
  (base 0 :type u32)
  (pos 0 :type u32))

(defun rdna-ib-reset (ib map)
  (declare (type rdna-ib ib) (type u32 map))
  (setf (rdna-ib-map ib) map (rdna-ib-base ib) 0 (rdna-ib-pos ib) 0)
  nil)

(defun rdna-ib-reset-at (ib map base-bytes)
  "reset IB to write into MAP starting at byte offset BASE-BYTES (256-byte aligned for IB byte rings)"
  (declare (type rdna-ib ib) (type u32 map base-bytes))
  (setf (rdna-ib-map ib) map (rdna-ib-base ib) base-bytes (rdna-ib-pos ib) 0)
  nil)

(defun rdna-ib-emit (ib word)
  (declare (type rdna-ib ib) (type u32 word))
  (let ((p (rdna-ib-pos ib)))
    (declare (type u32 p))
    (host-amdgpu-map-write32 (rdna-ib-map ib) (+ (rdna-ib-base ib) (* p 4)) word)
    (setf (rdna-ib-pos ib) (+ p 1)))
  nil)

;;; ---- the packets as a table ---------------------------------------------------------------------
;;;
;;; A packet is its opcode, the dwords of its body and the places of its fields. RDNA-CP-BODY writes packets with any
;;; setter: a word buffer's (src/core/gfx/gpucard.lisp's DEFINE-WORDS), or an RDNA-IB's (RDNA-IB-CP). A field not given
;;; is 0, one that the packet has not stops the build.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *rdna-cp-packets*
    '((write-data #x37 4 (dst-sel 0 8 4) (one-address 0 16 1) (confirm 0 20 1) (address 1 :address) (data 3 0 32))
      ;; SRC-SEL 0 an address, 2 DATA, 3 an address through the L2; DST-SEL 0 an address, 3 one through the L2
      (dma-data #x50 6 (dst-sel 0 20 2) (src-sel 0 29 2) (sync 0 31 1) (data 1 0 32) (source 1 :address) (address 3 :address)
       (bytes 5 0 26))
      (event-write #x46 1 (event 0 0 6) (index 0 8 4))
      (dispatch-direct #x15 4 (x 0 0 32) (y 1 0 32) (z 2 0 32) (initiator 3 0 32)))
    "(name opcode body-dwords (field dword low-bit width) or (field dword :address) ...)")
  (defun rdna-cp-header (opcode body-dwords ring)
    (logior #xC0000000 (ash (- body-dwords 1) 16) (ash opcode 8) (ecase ring (:compute 2) (:gfx 0))))
  (defun rdna-cp-packet (ring form)
    "the words of FORM as forms: (NAME :field value ...), or (SET-SH-REG register value ...)"
    (when (string= (first form) 'set-sh-reg)
      (return-from rdna-cp-packet (cons (rdna-cp-header #x76 (length (rest form)) ring) (rest form))))
    (let ((packet (or (find (first form) *rdna-cp-packets* :key #'first :test #'string=)
                      (error "pm4: no packet ~A" (first form)))))
      (destructuring-bind (name opcode dwords &rest fields) packet
        (let ((words (make-list dwords :initial-element nil)))
          (loop for (key value) on (rest form) by #'cddr
                for (nil at low width) = (or (find key fields :key #'first :test #'string=) (error "pm4: ~A has no field ~A" name key))
                do (if (eq low :address)
                       (progn (push `(ldb (byte 32 0) ,value) (nth at words))
                              (push `(ldb (byte 32 32) ,value) (nth (+ at 1) words)))
                       (push (cond ((integerp value)
                                    (unless (< -1 value (ash 1 width)) (error "pm4: ~A of ~A is ~D bits, not ~D" key name width value))
                                    (ash value low))
                                   ((= width 32) value)
                                   (t `(ash (ldb (byte ,width 0) ,value) ,low)))
                             (nth at words))))
          (cons (rdna-cp-header opcode dwords ring)
                (loop for parts in words
                      for number = (reduce #'logior (remove-if-not #'integerp parts))
                      for forms = (reverse (remove-if #'integerp parts))
                      collect (cond ((null forms) number)
                                    ((and (= number 0) (null (rest forms))) (first forms))
                                    (t `(logior ,number ,@forms))))))))))

(defmacro rdna-cp-body (set32 at ring &rest packets)
  "PACKETS for RING (:compute or :gfx) from byte AT on, word after word by (SET32 at value) -> their bytes. Their values
   may be evaluated twice: variables and constants"
  (let ((words (loop for p in packets append (rdna-cp-packet ring p))) (from (gensym "AT")))
    `(let ((,from ,at))
       (declare (type u32 ,from) (ignorable ,from))
       ,@(loop for w in words for i from 0 collect `(,set32 (+ ,from ,(* 4 i)) ,w))
       ,(* 4 (length words)))))

(defmacro rdna-ib-cp (ib ring &rest packets)
  "PACKETS at the end of the RDNA-IB IB"
  `(progn ,@(loop for p in packets append (loop for w in (rdna-cp-packet ring p) collect `(rdna-ib-emit ,ib ,w)))))

(defun rdna-pm4-hdr (opcode body-dwords)
  "Type-3 compute PM4 header (bit 1 = compute shader_type)"
  (declare (type u32 opcode body-dwords))
  (logior #xC0000002 (ash (- body-dwords 1) 16) (ash opcode 8)))

(defun rdna-ib-set-sh1 (ib reg v0)
  (declare (type rdna-ib ib) (type u32 reg v0))
  (rdna-ib-emit ib (rdna-pm4-hdr +pm4-set-sh-reg+ 2))
  (rdna-ib-emit ib reg)
  (rdna-ib-emit ib v0)
  nil)

(defun rdna-ib-set-sh2 (ib reg v0 v1)
  (declare (type rdna-ib ib) (type u32 reg v0 v1))
  (rdna-ib-emit ib (rdna-pm4-hdr +pm4-set-sh-reg+ 3))
  (rdna-ib-emit ib reg)
  (rdna-ib-emit ib v0)
  (rdna-ib-emit ib v1)
  nil)

(defun rdna-ib-set-sh3 (ib reg v0 v1 v2)
  (declare (type rdna-ib ib) (type u32 reg v0 v1 v2))
  (rdna-ib-emit ib (rdna-pm4-hdr +pm4-set-sh-reg+ 4))
  (rdna-ib-emit ib reg)
  (rdna-ib-emit ib v0)
  (rdna-ib-emit ib v1)
  (rdna-ib-emit ib v2)
  nil)

(defun rdna-ib-write-data32 (ib dst-va v)
  "PKT3_WRITE_DATA (DST_SEL=5 memory, WR_CONFIRM=1) of one 32-bit word V to DST-VA"
  (declare (type rdna-ib ib) (type u64 dst-va) (type u32 v))
  (rdna-ib-cp ib :compute (write-data :dst-sel 5 :confirm 1 :address dst-va :data v))
  nil)

(defun rdna-ib-cs-flush (ib)
  "PKT3_EVENT_WRITE CS_PARTIAL_FLUSH: wait for in-flight compute waves to finish"
  (declare (type rdna-ib ib))
  (rdna-ib-cp ib :compute (event-write :event 7 :index 4))
  nil)

(defmacro rdna-emit-acquire-mem-range-body (ib hdr-fn base-va size-bytes gcr-cntl)
  "Emit full-cache (SIZE-BYTES=0) or 256B-aligned range-scoped (SIZE-BYTES>0) PKT3_ACQUIRE_MEM
   using HDR-FN (rdna-pm4-hdr for compute MEC or rdna-pm4-gfx-hdr for graphics ME).
   Splits 48-bit VA >> 8 across COHER_BASE[31:0] / COHER_BASE_HI[23:0] and aligned size >> 8
   across COHER_SIZE[31:0] / COHER_SIZE_HI[7:0]; sets GL2_RANGE=2 (#x1000) on GFX10+ when SIZE-BYTES>0
   and clears GL2_RANGE to 0 (ALL) when SIZE-BYTES=0."
  `(let ((sz-lo #xFFFFFFFF)
         (sz-hi ,(if (and (>= (rdna-gfx) 11) (eq hdr-fn 'rdna-pm4-gfx-hdr)) #x00FFFFFF #x000000FF))
         (ba-lo 0)
         (ba-hi 0)
         (gcr ,gcr-cntl))
     (declare (type u32 sz-lo sz-hi ba-lo ba-hi gcr))
     (if (= ,size-bytes 0)
         ,(if (< (rdna-gfx) 10)
              'nil
              '(setq gcr (logand gcr #xFFFFE7FF)))
         (let* ((start256 (ash ,base-va -8))
                (end256 (ash (+ ,base-va ,size-bytes 255) -8))
                (sz256 (- end256 start256)))
           (declare (type u64 start256 end256 sz256))
           (setq sz-lo (ldb (byte 32 0) sz256)
                 sz-hi (ldb (byte 8 32) sz256)
                 ba-lo (ldb (byte 32 0) start256)
                 ba-hi (ldb (byte 24 32) start256))
           ,(if (< (rdna-gfx) 10)
                'nil
                '(setq gcr (logior (logand gcr #xFFFFE7FF) +gcr-gl2-range+)))))
     ,(if (< (rdna-gfx) 10)
          ;; GFX9 PKT3_ACQUIRE_MEM (6 body dwords, CP_COHER_CNTL in dword 1)
          `(progn
             (rdna-ib-emit ,ib (,hdr-fn +pm4-acquire-mem+ 6))
             (rdna-ib-emit ,ib gcr)
             (rdna-ib-emit ,ib sz-lo)
             (rdna-ib-emit ,ib sz-hi)
             (rdna-ib-emit ,ib ba-lo)
             (rdna-ib-emit ,ib ba-hi)
             (rdna-ib-emit ,ib #x0000000A))
          ;; GFX10/11/12 PKT3_ACQUIRE_MEM (7 body dwords, GCR_CNTL in dword 7)
          `(progn
             (rdna-ib-emit ,ib (,hdr-fn +pm4-acquire-mem+ 7))
             (rdna-ib-emit ,ib 0)
             (rdna-ib-emit ,ib sz-lo)
             (rdna-ib-emit ,ib sz-hi)
             (rdna-ib-emit ,ib ba-lo)
             (rdna-ib-emit ,ib ba-hi)
             (rdna-ib-emit ,ib #x0000000A)
             (rdna-ib-emit ,ib gcr)))))

(defun rdna-ib-acquire-mem (ib gcr-cntl)
  "compute-ring PKT3_ACQUIRE_MEM: flush/invalidate caches per GCR-CNTL (GFX10+ 7 body dwords) or
   CP_COHER_CNTL (GFX9 6 body dwords) (Mesa src/amd/common/ac_cmdbuf_cp.c ac_emit_cp_acquire_mem [MESADEV])"
  (declare (type rdna-ib ib) (type u32 gcr-cntl))
  (rdna-emit-acquire-mem-range-body ib rdna-pm4-hdr 0 0 gcr-cntl)
  nil)

(defun rdna-ib-acquire-mem-range (ib base-va size-bytes gcr-cntl)
  "compute-ring range-scoped PKT3_ACQUIRE_MEM over [BASE-VA, BASE-VA + SIZE-BYTES) in 256-byte units
   (GL2_RANGE=2 on GFX10/11/12, CP_COHER_BASE/SIZE on GFX9; falls back to full cache when SIZE-BYTES=0).
   Preserves untouched hot GL2$ lines (etaniv71 doc 14: 479 GB/s vs 82 GB/s, 5.8x faster reads)."
  (declare (type rdna-ib ib) (type u64 base-va size-bytes) (type u32 gcr-cntl))
  (rdna-emit-acquire-mem-range-body ib rdna-pm4-hdr base-va size-bytes gcr-cntl)
  nil)

(defun rdna-ib-acquire-mem-discard (ib base-va size-bytes)
  "compute-ring GL2_DISCARD|GL2_INV (+gcr-gl2-discard-inv+) to drop dead dirty scratch in GL2$
   with zero DRAM writebacks (range-scoped when SIZE-BYTES > 0, full-cache when SIZE-BYTES = 0;
   falls back to L2 WB+INV on GFX9). Delivers 10-28% net speedup before streaming DRAM reads (etaniv71 doc 14)."
  (declare (type rdna-ib ib) (type u64 base-va size-bytes))
  (rdna-emit-acquire-mem-range-body ib rdna-pm4-hdr base-va size-bytes +gcr-gl2-discard-inv+)
  nil)

(defun rdna-ib-release-ts (ib dst-va)
  "PKT3_RELEASE_MEM on GFX10: EOP timestamp (64-bit GPU clock counter) written to DST-VA.
   EVENT_TYPE = BOTTOM_OF_PIPE_TS (40), EVENT_INDEX = 5 (EOP), DATA_SEL = 3 (GPU clock)."
  (declare (type rdna-ib ib) (type u64 dst-va))
  (rdna-ib-emit ib (rdna-pm4-hdr +pm4-release-mem+ 7))
  ;; dword 1: event_type [5:0]=40 (0x28), event_index [11:8]=5 -> 0x528
  (rdna-ib-emit ib #x00000528)
  ;; dword 2: data_sel [31:29]=3 (GPU clock counter), int_sel [25:24]=0, dst_sel [17:16]=0 (mem)
  (rdna-ib-emit ib #x60000000)
  (rdna-ib-emit ib (ldb (byte 32 0) dst-va))
  (rdna-ib-emit ib (ldb (byte 32 32) dst-va))
  (rdna-ib-emit ib 0)
  (rdna-ib-emit ib 0)
  (rdna-ib-emit ib 0)
  nil)

(defun rdna-ib-pad (ib align-bytes)
  "pad IB with single-dword PKT3_NOPs to ALIGN-BYTES (minimum 4 bytes)"
  (declare (type rdna-ib ib) (type u32 align-bytes))
  (let ((align-dw (if (>= align-bytes 4) (floor align-bytes 4) 1)))
    (declare (type u32 align-dw))
    (loop while (/= (mod (rdna-ib-pos ib) align-dw) 0)
          do (rdna-ib-emit ib +pm4-nop-1dw+)))
  nil)

(defmacro rdna-compute-rsrc1 (vgprs sgprs float-mode)
  "COMPUTE_PGM_RSRC1 of a program: how many registers it starts with, in the steps of the build's model"
  (if (< (rdna-gfx) 10)
      ;; GFX9: VGPRS [5:0] granule 4, SGPRS [9:6] granule 8, FLOAT_MODE [19:12], DX10_CLAMP [21], IEEE_MODE [23]
      `(let ((vgran (if (> ,vgprs 0) (floor (- ,vgprs 1) 4) 0)) (sgran (if (> ,sgprs 0) (floor (- ,sgprs 1) 8) 0)))
         (declare (type u32 vgran sgran))
         (logior +rdna-rsrc1-base+ (ash (ldb (byte 8 0) ,float-mode) 12) (ash (ldb (byte 4 0) sgran) 6) (ldb (byte 6 0) vgran)))
      `(let ((vgran (if (> ,vgprs 0) (floor (- ,vgprs 1) 8) 0)))
         (declare (type u32 vgran))
         (logior +rdna-rsrc1-base+ (ash (ldb (byte 8 0) ,float-mode) 12) (ldb (byte 6 0) vgran)))))

(defmacro rdna-dispatch-packets (writer shader-va kernarg-va vgprs sgprs gx gy local-x float-mode rsrc2)
  "a compute program's registers and its dispatch, given to WRITER, the head of a form that takes packets"
  (let ((gfx9 (< (rdna-gfx) 10)))
    `(let ((rsrc1 (rdna-compute-rsrc1 ,vgprs ,sgprs ,float-mode)))
       (declare (type u32 rsrc1))
       (,@writer
        (set-sh-reg +sh-compute-pgm-lo+ (ldb (byte 32 8) ,shader-va) (ldb (byte 24 40) ,shader-va))
        (set-sh-reg +sh-compute-pgm-rsrc1+ rsrc1 ,rsrc2)
        ,@(unless gfx9 '((set-sh-reg +sh-compute-pgm-rsrc3+ 0)))
        (set-sh-reg +sh-compute-resource-limits+ 0)
        (set-sh-reg +sh-compute-tmpring-size+ 0)
        (set-sh-reg +sh-compute-start-x+ 0 0 0)
        (set-sh-reg +sh-compute-num-thread-x+ ,local-x 1 1)
        (set-sh-reg +sh-compute-user-data-0+ (ldb (byte 32 0) ,kernarg-va) (ldb (byte 32 32) ,kernarg-va))
        (dispatch-direct :x ,gx :y ,gy :z 1 :initiator +rdna-dispatch-init+)))))
(defmacro rdna-emit-dispatch-body (ib &rest dispatch)
  `(rdna-dispatch-packets (rdna-ib-cp ,ib :compute) ,@dispatch))
(defmacro rdna-cp-dispatch-body (set32 at shader-va kernarg-va vgprs sgprs groups local-x &optional (float-mode #xC0))
  "GROUPS groups of LOCAL-X threads, s[0:1] the arguments' address, s2 the group, v0 the thread, FLOAT-MODE the program's
   (C0h: f32 denormals flushed), and the wait for their end -> bytes, as RDNA-CP-BODY's"
  `(rdna-dispatch-packets (rdna-cp-with ,set32 ,at (event-write :event 7 :index 4)) ,shader-va ,kernarg-va ,vgprs ,sgprs
                          ,groups 1 ,local-x ,float-mode #x00000084))
(defmacro rdna-cp-with (set32 at last &rest packets)
  `(rdna-cp-body ,set32 ,at :compute ,@packets ,last))

(defun rdna-ib-dispatch-w64-mode (ib shader-va kernarg-va vgprs sgprs workgroups local-x float-mode)
  "emit wave64 compute dispatch (GFX9: 4-VGPR / 8-SGPR RSRC1 granules, no RSRC3, DISPATCH_INITIATOR=5)"
  (declare (type rdna-ib ib) (type u64 shader-va kernarg-va) (type u32 vgprs sgprs workgroups local-x float-mode))
  (rdna-emit-dispatch-body ib shader-va kernarg-va vgprs sgprs workgroups 1 local-x float-mode #x00000084)
  (rdna-ib-cs-flush ib)
  nil)

(defun rdna-ib-dispatch-w64 (ib shader-va kernarg-va vgprs sgprs workgroups local-x)
  "emit wave64 compute dispatch with FLOAT_MODE C0h (f32 denormals flushed)"
  (declare (type rdna-ib ib) (type u64 shader-va kernarg-va) (type u32 vgprs sgprs workgroups local-x))
  (rdna-ib-dispatch-w64-mode ib shader-va kernarg-va vgprs sgprs workgroups local-x #xC0))

(defun rdna-ib-dispatch-w64-2d-nosync (ib shader-va kernarg-va vgprs sgprs gx gy local-x float-mode)
  "emit 2D wave64 compute dispatch without trailing CS_PARTIAL_FLUSH or ACQUIRE_MEM"
  (declare (type rdna-ib ib) (type u64 shader-va kernarg-va) (type u32 vgprs sgprs gx gy local-x float-mode))
  (rdna-emit-dispatch-body ib shader-va kernarg-va vgprs sgprs gx gy local-x float-mode #x00000184)
  nil)

(defun rdna-ib-dispatch-w64-2d (ib shader-va kernarg-va vgprs sgprs gx gy local-x float-mode gcr-cntl)
  "emit 2D wave64 compute dispatch followed by CS_PARTIAL_FLUSH and PKT3_ACQUIRE_MEM when GCR-CNTL /= 0"
  (declare (type rdna-ib ib) (type u64 shader-va kernarg-va) (type u32 vgprs sgprs gx gy local-x float-mode gcr-cntl))
  (rdna-ib-dispatch-w64-2d-nosync ib shader-va kernarg-va vgprs sgprs gx gy local-x float-mode)
  (rdna-ib-cs-flush ib)
  (when (/= gcr-cntl 0)
    (rdna-ib-acquire-mem ib gcr-cntl))
  nil)

(defun rdna-ib-dispatch-w32 (ib shader-va kernarg-va vgprs workgroups local-x)
  "emit GFX10 wave32 compute shader state + PKT3_DISPATCH_DIRECT matching rdnaxl.lisp's ABI
   (s[0:1] = KERNARG-VA, s2 = workgroup_id_x, v0 = thread_id_x, LOCAL-X threads per workgroup), FLOAT_MODE
   C0h (f32 denormals flushed: elf.lisp's)"
  (declare (type rdna-ib ib) (type u64 shader-va kernarg-va) (type u32 vgprs workgroups local-x))
  (rdna-ib-dispatch-w32-mode ib shader-va kernarg-va vgprs workgroups local-x #xC0))

(defun rdna-ib-dispatch-w32-mode (ib shader-va kernarg-va vgprs workgroups local-x float-mode)
  "RDNA-IB-DISPATCH-W32 with the kernel's FLOAT_MODE (COMPUTE_PGM_RSRC1 [19:12]: the round modes [3:0], the
   denormal modes [7:4], f32's [5:4] [LLVMAMDGPU]): the mode its code was proved under"
  (declare (type rdna-ib ib) (type u64 shader-va kernarg-va) (type u32 vgprs workgroups local-x float-mode))
  (rdna-emit-dispatch-body ib shader-va kernarg-va vgprs 104 workgroups 1 local-x float-mode #x00000084)
  (rdna-ib-cs-flush ib)
  nil)

(defun rdna-ib-dispatch-w32-2d-nosync (ib shader-va kernarg-va vgprs gx gy local-x float-mode)
  "emit GFX10/GFX12 2D wave32 compute dispatch without trailing CS_PARTIAL_FLUSH or ACQUIRE_MEM
   (for DAG-independent disjoint tile dispatches proved hazard-free by core:passplan)"
  (declare (type rdna-ib ib) (type u64 shader-va kernarg-va) (type u32 vgprs gx gy local-x float-mode))
  (rdna-emit-dispatch-body ib shader-va kernarg-va vgprs 104 gx gy local-x float-mode #x00000184)
  nil)

(defun rdna-ib-dispatch-w32-2d (ib shader-va kernarg-va vgprs gx gy local-x float-mode gcr-cntl)
  "emit GFX10/GFX12 2D wave32 compute dispatch (grvrdna.lisp ABI: s[0:1] = KERNARG-VA, s2 = wg_x, s3 = wg_y,
   v0 = thread_id_x, LOCAL-X threads per workgroup, GX x GY x 1 groups), followed by CS_PARTIAL_FLUSH
   and PKT3_ACQUIRE_MEM when GCR-CNTL /= 0"
  (declare (type rdna-ib ib) (type u64 shader-va kernarg-va) (type u32 vgprs gx gy local-x float-mode gcr-cntl))
  (rdna-ib-dispatch-w32-2d-nosync ib shader-va kernarg-va vgprs gx gy local-x float-mode)
  (rdna-ib-cs-flush ib)
  (when (/= gcr-cntl 0)
    (rdna-ib-acquire-mem ib gcr-cntl))
  nil)

;;; ---- GFX10.3 (RDNA 2) graphics ring (AMDGPU_HW_IP_GFX) PM4 packet builders -----------------------
;;;
;;; Register byte addresses and packet encodings verified against Mesa 26.3.1 [MESADEV]
;;; (src/amd/registers/gfx103.json, src/amd/registers/pkt3.json, src/amd/common/sid.h,
;;;  src/amd/common/ac_cmdbuf.c, src/amd/common/ac_barrier.c).

;; Graphics PM4 Type-3 opcodes (bit 1 of header = shader_type = 0 for graphics)
(defconstant +pm4-clear-state+      #x12)
(defconstant +pm4-cond-exec+        #x22)
(defconstant +pm4-context-control+  #x28)
(defconstant +pm4-draw-index-2+     #x27)
(defconstant +pm4-index-type+       #x2A)
(defconstant +pm4-draw-index-auto+  #x2D)
(defconstant +pm4-num-instances+    #x2F)
(defconstant +pm4-wait-reg-mem+     #x3C)
(defconstant +pm4-indirect-buffer+  #x3F)
(defconstant +pm4-copy-data+        #x40)
(defconstant +pm4-dma-data+         #x50)
(defconstant +pm4-set-context-reg+      #x69)
(defconstant +pm4-set-uconfig-reg+      #x79)
(defconstant +pm4-set-uconfig-reg-idx+  #x7A)

;; GFX10.3 graphics VGT_EVENT_TYPE values (EVENT_TYPE [5:0] | EVENT_INDEX [11:8])
(defconstant +gfx10-event-vs-partial-flush+       #x0000040F) ; VS_PARTIAL_FLUSH (15), index 4
(defconstant +gfx10-event-ps-partial-flush+       #x00000410) ; PS_PARTIAL_FLUSH (16), index 4
(defconstant +gfx10-event-vgt-flush+              #x00000024) ; VGT_FLUSH (36), index 0
(defconstant +gfx10-event-flush-inv-cb-meta+      #x0000002E) ; FLUSH_AND_INV_CB_META (46), index 0
(defconstant +gfx10-event-flush-inv-db-meta+      #x0000002C) ; FLUSH_AND_INV_DB_META (44), index 0

;; GFX10.3 SH register byte addresses (base #x00B000; dword offset = (addr - #x00B000) >> 2)
(defconstant +reg-spi-pgm-rsrc4-ps+    #x0B004)
(defconstant +reg-spi-pgm-rsrc3-ps+    #x0B01C)
(defconstant +reg-spi-pgm-lo-ps+       #x0B020)
(defconstant +reg-spi-pgm-hi-ps+       #x0B024)
(defconstant +reg-spi-pgm-rsrc1-ps+    #x0B028)
(defconstant +reg-spi-pgm-rsrc2-ps+    #x0B02C)
(defconstant +reg-spi-user-data-ps-0+  #x0B030)
(defconstant +reg-spi-req-ctrl-ps+     #x0B0C0)
(defconstant +reg-spi-user-accum-ps-0+ #x0B0C8)
(defconstant +reg-spi-pgm-rsrc4-vs+    #x0B104)
(defconstant +reg-spi-pgm-rsrc3-vs+    #x0B118)
(defconstant +reg-spi-late-alloc-vs+   #x0B11C)
(defconstant +reg-spi-pgm-lo-vs+       #x0B120)
(defconstant +reg-spi-pgm-hi-vs+       #x0B124)
(defconstant +reg-spi-pgm-rsrc1-vs+    #x0B128)
(defconstant +reg-spi-pgm-rsrc2-vs+    #x0B12C)
(defconstant +reg-spi-user-data-vs-0+  #x0B130)
(defconstant +reg-spi-req-ctrl-vs+     #x0B1C0)
(defconstant +reg-spi-user-accum-vs-0+ #x0B1C8)
;; GFX11 NGG (HW_GS / ES) SH register byte addresses (Mesa 26.3.1 gfx11.json [MESADEV])
(defconstant +reg-spi-pgm-rsrc4-gs+    #x0B204)
(defconstant +reg-spi-pgm-rsrc3-gs+    #x0B21C)
(defconstant +reg-spi-pgm-rsrc1-gs+    #x0B228)
(defconstant +reg-spi-pgm-rsrc2-gs+    #x0B22C)
(defconstant +reg-spi-user-data-gs-0+  #x0B230)
(defconstant +reg-spi-user-data-gs-4+  #x0B240)
(defconstant +reg-spi-pgm-lo-es+       #x0B320)
(defconstant +reg-spi-pgm-hi-es+       #x0B324)

;; GFX10.3/GFX11 UCONFIG register byte addresses (base #x30000; dword offset = (addr - #x30000) >> 2)
(defconstant +reg-vgt-primitive-type+    #x30908)
(defconstant +reg-ge-min-vtx-indx+       #x30924)
(defconstant +reg-ge-indx-offset+        #x30928)
(defconstant +reg-ge-max-vtx-indx+       #x30964)
(defconstant +reg-vgt-instance-base+     #x30968)
(defconstant +reg-ge-cntl+               #x3096C)
(defconstant +reg-ge-stereo-cntl+        #x3097C)
(defconstant +reg-ge-pc-alloc+           #x30980)
(defconstant +reg-ge-user-vgpr-en+       #x30988)
(defconstant +reg-vgt-gs-out-prim-gfx11+ #x30998)
(defconstant +reg-pa-su-line-stipple+    #x30A00)
(defconstant +reg-spi-gs-throttle-1+     #x31110)
(defconstant +reg-spi-attr-ring-base+    #x31118)
(defconstant +reg-spi-attr-ring-size+    #x3111C)

;; GFX10.3 CONTEXT register byte addresses (base #x28000; dword offset = (addr - #x28000) >> 2)
(defconstant +reg-db-render-control+     #x28000)
(defconstant +reg-db-count-control+      #x28004)
(defconstant +reg-db-depth-view+         #x28008)
(defconstant +reg-db-render-override+    #x2800C)
(defconstant +reg-db-render-override2+   #x28010)
(defconstant +reg-db-htile-data-base+    #x28014)
(defconstant +reg-db-depth-size-xy+      #x2801C)
(defconstant +reg-db-stencil-clear+      #x28028)
(defconstant +reg-db-depth-clear+        #x2802C)
(defconstant +reg-pa-sc-screen-scis-tl+  #x28030)
(defconstant +reg-pa-sc-screen-scis-br+  #x28034)
(defconstant +reg-db-dfsm-control+       #x28038)
(defconstant +reg-db-depth-info+         #x2803C)
(defconstant +reg-db-z-info+             #x28040)
(defconstant +reg-db-stencil-info+       #x28044)
(defconstant +reg-db-z-read-base+        #x28048)
(defconstant +reg-db-stencil-read-base+  #x2804C)
(defconstant +reg-db-z-write-base+       #x28050)
(defconstant +reg-db-stencil-write-base+ #x28054)
(defconstant +reg-db-z-read-base-hi+     #x28068)
(defconstant +reg-db-rmi-l2-cache-ctl+   #x2807C)
(defconstant +reg-pa-sc-window-offset+   #x28200)
(defconstant +reg-pa-sc-window-scis-tl+  #x28204)
(defconstant +reg-pa-sc-window-scis-br+  #x28208)
(defconstant +reg-pa-sc-cliprect-rule+   #x2820C)
(defconstant +reg-pa-sc-edgerule+        #x28230)
(defconstant +reg-pa-su-hw-screen-off+   #x28234)
(defconstant +reg-cb-target-mask+        #x28238)
(defconstant +reg-cb-shader-mask+        #x2823C)
(defconstant +reg-pa-sc-gen-scis-tl+     #x28240)
(defconstant +reg-pa-sc-gen-scis-br+     #x28244)
(defconstant +reg-pa-sc-vport-scis-0-tl+ #x28250)
(defconstant +reg-pa-sc-vport-scis-0-br+ #x28254)
(defconstant +reg-pa-sc-vport-zmin-0+    #x282D0)
(defconstant +reg-pa-sc-vport-zmax-0+    #x282D4)
(defconstant +reg-cb-rmi-gl2-cache-ctl+  #x28410)
(defconstant +reg-cb-blend-red+          #x28414)
(defconstant +reg-db-stencil-control+    #x2842C)
(defconstant +reg-db-stencilrefmask+     #x28430)
(defconstant +reg-db-stencilrefmask-bf+  #x28434)
(defconstant +reg-pa-cl-vport-xscale+    #x2843C)
(defconstant +reg-spi-ps-input-cntl-0+   #x28644)
(defconstant +reg-spi-vs-out-config+     #x286C4)
(defconstant +reg-spi-ps-input-ena+      #x286CC)
(defconstant +reg-spi-ps-input-addr+     #x286D0)
(defconstant +reg-spi-interp-control-0+  #x286D4)
(defconstant +reg-spi-ps-in-control+     #x286D8)
(defconstant +reg-spi-baryc-cntl+        #x286E0)
(defconstant +reg-spi-tmpring-size+      #x286E8)
(defconstant +reg-spi-shader-pos-fmt+    #x2870C)
(defconstant +reg-spi-shader-z-fmt+      #x28710)
(defconstant +reg-spi-shader-col-fmt+    #x28714)
(defconstant +reg-sx-ps-downconv-ctl+    #x28750)
(defconstant +reg-sx-ps-downconvert+     #x28754)
(defconstant +reg-sx-blend-opt-epsilon+  #x28758)
(defconstant +reg-sx-blend-opt-control+  #x2875C)
(defconstant +reg-sx-mrt0-blend-opt+     #x28760)
(defconstant +reg-cb-blend0-control+     #x28780)
(defconstant +reg-db-depth-control+      #x28800)
(defconstant +reg-db-eqaa+               #x28804)
(defconstant +reg-cb-color-control+      #x28808)
(defconstant +reg-db-shader-control+     #x2880C)
(defconstant +reg-pa-cl-clip-cntl+       #x28810)
(defconstant +reg-pa-su-sc-mode-cntl+    #x28814)
(defconstant +reg-pa-cl-vte-cntl+        #x28818)
(defconstant +reg-pa-cl-vs-out-cntl+     #x2881C)
(defconstant +reg-pa-su-prim-filter-ctl+ #x2882C)
(defconstant +reg-pa-su-small-prim-ctl+  #x28830)
(defconstant +reg-pa-cl-ngg-cntl+        #x28838)
(defconstant +reg-pa-su-point-size+      #x28A00)
(defconstant +reg-pa-su-point-minmax+    #x28A04)
(defconstant +reg-pa-su-line-cntl+       #x28A08)
(defconstant +reg-pa-sc-line-stipple+    #x28A0C)
(defconstant +reg-pa-sc-mode-cntl-0+     #x28A48)
(defconstant +reg-pa-sc-mode-cntl-1+     #x28A4C)
(defconstant +reg-vgt-gs-out-prim-type+  #x28A6C)
(defconstant +reg-vgt-multi-prim-reset+  #x28A94)
(defconstant +reg-db-htile-surface+      #x28ABC)
(defconstant +reg-vgt-shader-stages-en+  #x28B54)
(defconstant +reg-db-alpha-to-mask+      #x28B70)
(defconstant +reg-pa-sc-centroid-prio-0+ #x28BD4)
(defconstant +reg-pa-sc-line-cntl+       #x28BDC)
(defconstant +reg-pa-sc-aa-config+       #x28BE0)
(defconstant +reg-pa-su-vtx-cntl+        #x28BE4)
(defconstant +reg-pa-cl-gb-vert-clip+    #x28BE8)
(defconstant +reg-pa-sc-aa-locs-x0y0+    #x28BF8)
(defconstant +reg-pa-sc-aa-locs-x1y0+    #x28C08)
(defconstant +reg-pa-sc-aa-locs-x0y1+    #x28C18)
(defconstant +reg-pa-sc-aa-locs-x1y1+    #x28C28)
(defconstant +reg-pa-sc-aa-mask-0+       #x28C38)
(defconstant +reg-pa-sc-shader-control+  #x28C40)
(defconstant +reg-pa-sc-binner-cntl-0+   #x28C44)
(defconstant +reg-pa-sc-binner-cntl-1+   #x28C48)
(defconstant +reg-pa-sc-ngg-mode-cntl+   #x28C50)
(defconstant +reg-pa-sc-binner-cntl-2+   #x28C54)
(defconstant +reg-vgt-vtx-reuse-cntl+    #x28C58)
(defconstant +reg-pa-sc-vrs-rate-cache+  #x283E4)
(defconstant +reg-pa-cl-point-x-rad+     #x287D4)
(defconstant +reg-vgt-hos-min-tess+      #x28A1C)
(defconstant +reg-cb-color0-base+        #x28C60)
(defconstant +reg-cb-color0-view+        #x28C6C)
(defconstant +reg-cb-color0-info+        #x28C70)
(defconstant +reg-cb-color0-attrib+      #x28C74)
(defconstant +reg-cb-color0-dcc-ctl+     #x28C78)
(defconstant +reg-cb-color0-dcc-base+    #x28C94)
(defconstant +reg-cb-color-stride+       #x0003C)
(defconstant +reg-cb-color0-base-ext+    #x28E40)
(defconstant +reg-cb-color0-cmask-ext+   #x28E60)
(defconstant +reg-cb-color0-fmask-ext+   #x28E80)
(defconstant +reg-cb-color0-dcc-ext+     #x28EA0)
(defconstant +reg-cb-color0-attrib2+     #x28EC0)
(defconstant +reg-cb-color0-attrib3+     #x28EE0)

(defun rdna-pm4-gfx-hdr (opcode body-dwords)
  "Type-3 graphics PM4 header (bit 1 = graphics shader_type = 0)"
  (declare (type u32 opcode body-dwords))
  (logior #xC0000000 (ash (- body-dwords 1) 16) (ash opcode 8)))

(defun rdna-ib-set-ctx (ib reg-byte v0)
  (declare (type rdna-ib ib) (type u32 reg-byte v0))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-set-context-reg+ 2))
  (rdna-ib-emit ib (ash (- reg-byte #x28000) -2))
  (rdna-ib-emit ib v0)
  nil)

(defun rdna-ib-set-ctx2 (ib reg-byte v0 v1)
  (declare (type rdna-ib ib) (type u32 reg-byte v0 v1))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-set-context-reg+ 3))
  (rdna-ib-emit ib (ash (- reg-byte #x28000) -2))
  (rdna-ib-emit ib v0)
  (rdna-ib-emit ib v1)
  nil)

(defun rdna-ib-set-ctx4 (ib reg-byte v0 v1 v2 v3)
  (declare (type rdna-ib ib) (type u32 reg-byte v0 v1 v2 v3))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-set-context-reg+ 5))
  (rdna-ib-emit ib (ash (- reg-byte #x28000) -2))
  (rdna-ib-emit ib v0)
  (rdna-ib-emit ib v1)
  (rdna-ib-emit ib v2)
  (rdna-ib-emit ib v3)
  nil)

(defun rdna-ib-set-ctx-seq-hdr (ib reg-byte count)
  (declare (type rdna-ib ib) (type u32 reg-byte count))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-set-context-reg+ (+ 1 count)))
  (rdna-ib-emit ib (ash (- reg-byte #x28000) -2))
  nil)

(defun rdna-ib-set-gfx-sh (ib reg-byte v0)
  (declare (type rdna-ib ib) (type u32 reg-byte v0))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-set-sh-reg+ 2))
  (rdna-ib-emit ib (ash (- reg-byte #x0B000) -2))
  (rdna-ib-emit ib v0)
  nil)

(defun rdna-ib-set-gfx-sh2 (ib reg-byte v0 v1)
  (declare (type rdna-ib ib) (type u32 reg-byte v0 v1))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-set-sh-reg+ 3))
  (rdna-ib-emit ib (ash (- reg-byte #x0B000) -2))
  (rdna-ib-emit ib v0)
  (rdna-ib-emit ib v1)
  nil)

(defun rdna-ib-set-gfx-sh4 (ib reg-byte v0 v1 v2 v3)
  (declare (type rdna-ib ib) (type u32 reg-byte v0 v1 v2 v3))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-set-sh-reg+ 5))
  (rdna-ib-emit ib (ash (- reg-byte #x0B000) -2))
  (rdna-ib-emit ib v0)
  (rdna-ib-emit ib v1)
  (rdna-ib-emit ib v2)
  (rdna-ib-emit ib v3)
  nil)

(defun rdna-ib-set-ucfg (ib reg-byte v0)
  (declare (type rdna-ib ib) (type u32 reg-byte v0))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-set-uconfig-reg+ 2))
  (rdna-ib-emit ib (ash (- reg-byte #x30000) -2))
  (rdna-ib-emit ib v0)
  nil)

(defun rdna-ib-set-ucfg4 (ib reg-byte v0 v1 v2 v3)
  (declare (type rdna-ib ib) (type u32 reg-byte v0 v1 v2 v3))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-set-uconfig-reg+ 5))
  (rdna-ib-emit ib (ash (- reg-byte #x30000) -2))
  (rdna-ib-emit ib v0)
  (rdna-ib-emit ib v1)
  (rdna-ib-emit ib v2)
  (rdna-ib-emit ib v3)
  nil)

(defun rdna-ib-gfx11-pixel-pipe-stat (ib rb-mask)
  "GFX11 PKT3_EVENT_WRITE PIXEL_PIPE_STAT_CONTROL (Mesa ac_cmdbuf.c gfx10_init_graphics_preamble_state [MESADEV])"
  (declare (type rdna-ib ib) (type u32 rb-mask))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-event-write+ 3))
  (rdna-ib-emit ib #x00000138) ; PIXEL_PIPE_STAT_CONTROL (56) | EVENT_INDEX(1)
  (rdna-ib-emit ib (logior (ash 2 8) (ash (logand rb-mask #xFFFF) 16)))
  (rdna-ib-emit ib (ash rb-mask -16))
  nil)

(defun rdna-ib-set-ucfg-idx (ib reg-byte idx v0)
  "PKT3_SET_UCONFIG_REG_INDEX (GFX9+ indexed uconfig write, e.g. VGT_PRIMITIVE_TYPE with idx=1)"
  (declare (type rdna-ib ib) (type u32 reg-byte idx v0))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-set-uconfig-reg-idx+ 2))
  (rdna-ib-emit ib (logior (ash (- reg-byte #x30000) -2) (ash idx 28)))
  (rdna-ib-emit ib v0)
  nil)

(defun rdna-ib-context-control (ib)
  "PKT3_CONTEXT_CONTROL: disable shadowing/loading so explicit context writes apply cleanly"
  (declare (type rdna-ib ib))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-context-control+ 2))
  (rdna-ib-emit ib #x80000000)
  (rdna-ib-emit ib #x80000000)
  nil)

(defun rdna-ib-clear-state (ib)
  "PKT3_CLEAR_STATE: reset GFX10 context state to hardware baseline"
  (declare (type rdna-ib ib))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-clear-state+ 1))
  (rdna-ib-emit ib 0)
  nil)

(defun rdna-ib-gfx-event (ib event-word)
  "PKT3_EVENT_WRITE on graphics ring"
  (declare (type rdna-ib ib) (type u32 event-word))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-event-write+ 1))
  (rdna-ib-emit ib event-word)
  nil)

(defun rdna-ib-gfx-acquire-mem (ib gcr-cntl)
  "graphics-ring PKT3_ACQUIRE_MEM (ME engine) flushing/invalidating caches per GCR-CNTL"
  (declare (type rdna-ib ib) (type u32 gcr-cntl))
  (rdna-emit-acquire-mem-range-body ib rdna-pm4-gfx-hdr 0 0 gcr-cntl)
  nil)

(defun rdna-ib-gfx-acquire-mem-range (ib base-va size-bytes gcr-cntl)
  "graphics-ring range-scoped PKT3_ACQUIRE_MEM (ME engine) over [BASE-VA, BASE-VA + SIZE-BYTES)
   in 256-byte units (GL2_RANGE=2 on GFX10/11/12, CP_COHER_BASE/SIZE on GFX9; full cache when SIZE-BYTES=0)"
  (declare (type rdna-ib ib) (type u64 base-va size-bytes) (type u32 gcr-cntl))
  (rdna-emit-acquire-mem-range-body ib rdna-pm4-gfx-hdr base-va size-bytes gcr-cntl)
  nil)

(defun rdna-ib-gfx-flush-cb-db-wait (ib fence-va fence-val)
  "GFX10.3 bottom-of-pipe CB+DB+L2 cache flush & invalidate via PKT3_RELEASE_MEM + PKT3_WAIT_REG_MEM(GE)
   (Mesa ac_barrier.c ac_gfx10_emit_barrier; GE=#x15 prevents run-ahead deadlock on monotonic fences, etaniv71 doc 14)"
  (declare (type rdna-ib ib) (type u64 fence-va) (type u32 fence-val))
  ;; PKT3_RELEASE_MEM: CACHE_FLUSH_AND_INV_TS_EVENT (20) | EVENT_INDEX(5) |
  ;;   GLM_WB(12) | GLM_INV(13) | GLV_INV(14) | GL1_INV(15) | GL2_INV(20) | GL2_WB(21) | SEQ_FORWARD(1<<22)
  ;;   = #x0070F514
  ;; sel: EOP_DST_SEL_MEM(0<<16) | EOP_INT_SEL_SEND_DATA_AFTER_WR_CONFIRM(3<<24) | EOP_DATA_SEL_VALUE_32BIT(1<<29)
  ;;   = #x23000000
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-release-mem+ 7))
  (rdna-ib-emit ib #x0070F514)
  (rdna-ib-emit ib #x23000000)
  (rdna-ib-emit ib (ldb (byte 32 0) fence-va))
  (rdna-ib-emit ib (ldb (byte 32 32) fence-va))
  (rdna-ib-emit ib fence-val)
  (rdna-ib-emit ib 0)
  (rdna-ib-emit ib 0)
  ;; PKT3_WAIT_REG_MEM: MEM_SPACE(1<<4) | GE(5) = #x15
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-wait-reg-mem+ 6))
  (rdna-ib-emit ib #x00000015)
  (rdna-ib-emit ib (ldb (byte 32 0) fence-va))
  (rdna-ib-emit ib (ldb (byte 32 32) fence-va))
  (rdna-ib-emit ib fence-val)
  (rdna-ib-emit ib #xFFFFFFFF)
  (rdna-ib-emit ib 4)
  nil)

(defun rdna-ib-wait-reg-mem-eq (ib va ref-val &optional (poll-interval 1))
  "Compute-ring PKT3_WAIT_REG_MEM (mem_space=1, func=EQUAL=3) zero-ioctl userspace doorbell wait.
   On GFX1103 (Phoenix), pairing WAIT_REG_MEM -> DISPATCH_DIRECT -> CS_PARTIAL_FLUSH ->
   PKT3_WRITE_DATA (WR_CONFIRM=1) achieves 1.10 us shader RTT (avoid mid-ring PKT3_RELEASE_MEM
   EOP packets inside tight doorbell loops, which incur an ~85 us MEC flush delay).
   For monotonic multi-frame/cross-ring semaphores prefer RDNA-IB-WAIT-REG-MEM-GE."
  (declare (type rdna-ib ib) (type u64 va) (type u32 ref-val poll-interval))
  (rdna-ib-emit ib (rdna-pm4-hdr +pm4-wait-reg-mem+ 6))
  (rdna-ib-emit ib #x00000013)
  (rdna-ib-emit ib (ldb (byte 32 0) va))
  (rdna-ib-emit ib (ldb (byte 32 32) va))
  (rdna-ib-emit ib ref-val)
  (rdna-ib-emit ib #xFFFFFFFF)
  (rdna-ib-emit ib poll-interval)
  nil)

(defun rdna-ib-wait-reg-mem-ge (ib va ref-val &optional (poll-interval 1) (gfx-p 0))
  "Race-free PKT3_WAIT_REG_MEM (mem_space=1, func=GE=5 -> #x15) semaphore wait for monotonic fences
   on compute (GFX-P=0) or graphics (GFX-P/=0) rings. Always prefer GE over EQ so multi-frame or
   cross-ring run-ahead never deadlocks (etaniv71 doc 14)."
  (declare (type rdna-ib ib) (type u64 va) (type u32 ref-val poll-interval gfx-p))
  (rdna-ib-emit ib (if (/= gfx-p 0)
                       (rdna-pm4-gfx-hdr +pm4-wait-reg-mem+ 6)
                       (rdna-pm4-hdr +pm4-wait-reg-mem+ 6)))
  (rdna-ib-emit ib #x00000015)
  (rdna-ib-emit ib (ldb (byte 32 0) va))
  (rdna-ib-emit ib (ldb (byte 32 32) va))
  (rdna-ib-emit ib ref-val)
  (rdna-ib-emit ib #xFFFFFFFF)
  (rdna-ib-emit ib poll-interval)
  nil)

(defun rdna-ib-indirect-buffer (ib ib-va ib-dwords &optional (chain-p 1) (cache-policy 0) (gfx-p 0))
  "Emit PKT3_INDIRECT_BUFFER (0x3F): dynamic IB chaining (CHAIN=1 on Compute MEC or GFX PFP,
   or nested IB2 CHAIN=0 on GFX PFP ONLY — GFX1103 MEC hangs on CHAIN=0!).
   CACHE-POLICY: 0=LRU, 1=STREAM, 2=NOA, 3=BYPASS."
  (declare (type rdna-ib ib) (type u64 ib-va) (type u32 ib-dwords chain-p cache-policy gfx-p))
  (let ((dw3 (logior (logand ib-dwords #xFFFFF)
                     (ash (if (/= chain-p 0) 1 0) 20)
                     (ash 1 23)
                     (ash (logand cache-policy 3) 28))))
    (declare (type u32 dw3))
    (rdna-ib-emit ib (if (/= gfx-p 0)
                         (rdna-pm4-gfx-hdr +pm4-indirect-buffer+ 3)
                         (rdna-pm4-hdr +pm4-indirect-buffer+ 3)))
    (rdna-ib-emit ib (logand (ldb (byte 32 0) ib-va) #xFFFFFFFC))
    (rdna-ib-emit ib (ldb (byte 32 32) ib-va))
    (rdna-ib-emit ib dw3))
  nil)

(defun rdna-ib-cond-exec (ib cond-va skip-dwords &optional (gfx-p 0))
  "Emit PKT3_COND_EXEC (0x22) for graceful zero-hang userspace ring-trap exit/re-arm."
  (declare (type rdna-ib ib) (type u64 cond-va) (type u32 skip-dwords gfx-p))
  (rdna-ib-emit ib (if (/= gfx-p 0)
                       (rdna-pm4-gfx-hdr +pm4-cond-exec+ 4)
                       (rdna-pm4-hdr +pm4-cond-exec+ 4)))
  (rdna-ib-emit ib (logand (ldb (byte 32 0) cond-va) #xFFFFFFFC))
  (rdna-ib-emit ib (ldb (byte 32 32) cond-va))
  (rdna-ib-emit ib 0)
  (rdna-ib-emit ib skip-dwords)
  nil)

(defun rdna-ib-dma-copy (ib src-va dst-va nbytes)
  "GFX10.3 PKT3_DMA_DATA (CP DMA copy via L2 with CP_SYNC=1); NBYTES <= 64 MiB - 32"
  (declare (type rdna-ib ib) (type u64 src-va dst-va) (type u32 nbytes))
  (when (= nbytes 0) (return-from rdna-ib-dma-copy nil))
  (rdna-ib-cp ib :gfx (dma-data :sync 1 :src-sel 3 :dst-sel 3 :source src-va :address dst-va :bytes nbytes))
  nil)

(defun rdna-ib-dma-fill (ib dst-va val32 nbytes)
  "GFX10.3 PKT3_DMA_DATA (CP DMA 32-bit constant fill via L2 with CP_SYNC=1); NBYTES <= 64 MiB - 32"
  (declare (type rdna-ib ib) (type u64 dst-va) (type u32 val32 nbytes))
  (when (= nbytes 0) (return-from rdna-ib-dma-fill nil))
  (rdna-ib-cp ib :gfx (dma-data :sync 1 :src-sel 2 :dst-sel 3 :data val32 :address dst-va :bytes nbytes))
  nil)

(defun rdna-ib-num-instances (ib count)
  (declare (type rdna-ib ib) (type u32 count))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-num-instances+ 1))
  (rdna-ib-emit ib count)
  nil)

(defun rdna-ib-draw-index-auto (ib vertex-count)
  "PKT3_DRAW_INDEX_AUTO with DI_SRC_SEL_AUTO_INDEX (2)"
  (declare (type rdna-ib ib) (type u32 vertex-count))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-draw-index-auto+ 2))
  (rdna-ib-emit ib vertex-count)
  (rdna-ib-emit ib 2)
  nil)

(defun rdna-ib-index-type (ib index-type)
  "PKT3_INDEX_TYPE (0 = VGT_INDEX_16, 1 = VGT_INDEX_32)"
  (declare (type rdna-ib ib) (type u32 index-type))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-index-type+ 1))
  (rdna-ib-emit ib index-type)
  nil)

(defun rdna-ib-draw-index-2 (ib max-size idx-va idx-count)
  "PKT3_DRAW_INDEX_2 with DI_SRC_SEL_DMA (0)"
  (declare (type rdna-ib ib) (type u32 max-size idx-count) (type u64 idx-va))
  (rdna-ib-emit ib (rdna-pm4-gfx-hdr +pm4-draw-index-2+ 5))
  (rdna-ib-emit ib max-size)
  (rdna-ib-emit ib (ldb (byte 32 0) idx-va))
  (rdna-ib-emit ib (ldb (byte 32 32) idx-va))
  (rdna-ib-emit ib idx-count)
  (rdna-ib-emit ib 0)
  nil)
