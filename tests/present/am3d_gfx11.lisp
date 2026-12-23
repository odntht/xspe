;;;; am3d_gfx11.lisp - GPU-free test (present_am3d_gfx11): Native RDNA 3 (GFX11 / gfx1103) hardware 3D
;;;; pipeline (NGG HW_GS passthrough VS with Attribute Ring MUBUF stores, WQM lds_param_load + VINTERP/DPP
;;;; PS lowering, GFX11 MIMG ssamp[30:26], GFX11 PM4 preamble/state/draw/CP-DMA with zero MISSING_IN_GFX11
;;;; registers or PKT3_CLEAR_STATE, core:gpustate dedup, and 3-slot async ring under am_ref).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :present-am3d-gfx11-test
  (:use :cl :core :isa.rsx :isa.rdna :present))

(in-package :present-am3d-gfx11-test)

(defconstant +w+ 64)
(defconstant +h+ 32)
(defconstant +io+ #x10000000)
(defconstant +control+ #x0FFFF000)
(defconstant +labels+ #x0FF00000)

(defparameter *g11-ib-submits* 0)
(defparameter *g11-pkt-ctx-ctrl* 0)
(defparameter *g11-pkt-clear-state* 0)
(defparameter *g11-pkt-draw-auto* 0)
(defparameter *g11-pkt-dma-copy* 0)
(defparameter *g11-saw-attr-base* 0)
(defparameter *g11-saw-attr-size* 0)
(defparameter *g11-saw-gs-out-prim* 0)
(defparameter *g11-saw-stages-ngg* 0)
(defparameter *g11-saw-gs-inst-cnt* 0)
(defparameter *g11-saw-db-iter256* 0)
(defparameter *g11-saw-cb-unorm8* 0)
(defparameter *g11-saw-cb-fp16* 0)
(defparameter *g11-saw-cb-fp32* 0)
(defparameter *g11-saw-pgm-es* 0)
(defparameter *g11-saw-attr-vdesc* 0)
(defparameter *g11-saw-forbidden-reg* 0)
(defparameter *g11-slots-seen* nil)

(defun present::am3d-on-submit (ib-dwords)
  "parse and verify GFX11 PM4 packets emitted into the active async ring slot IB"
  (declare (type u32 ib-dwords))
  (let* ((g (present::am-device))
         (ib-m (aref (amdgpu-bo-map g) present::*am3d-bo-ib*))
         (cur present::*am3d-ring-cur*)
         (ib-base (* cur present::*am3d-ring-ib-slot*))
         (pos 0))
    (incf *g11-ib-submits*)
    (push cur *g11-slots-seen*)
    (loop while (< pos ib-dwords)
          do (let ((hdr (host-amdgpu-map-read32 ib-m (+ ib-base (* pos 4)))))
               (if (= hdr #xFFFF1000)
                   (incf pos)
                   (let ((op (ldb (byte 8 8) hdr))
                         (cnt (+ 1 (ldb (byte 14 16) hdr))))
                     (case op
                       (#x28 (incf *g11-pkt-ctx-ctrl*))
                       (#x12 (incf *g11-pkt-clear-state*)) ; forbidden on GFX11
                       (#x2D (incf *g11-pkt-draw-auto*))
                       (#x50 (incf *g11-pkt-dma-copy*))
                       (#x79 ; PKT3_SET_UCONFIG_REG
                        (let ((reg (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 1) 4)))))
                          (dotimes (k (- cnt 1))
                            (let ((byte-reg (+ #x30000 (* (+ reg k) 4)))
                                  (v (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 2 k) 4)))))
                              (case byte-reg
                                (#x31118 (when (/= v 0) (incf *g11-saw-attr-base*))) ; SPI_ATTRIBUTE_RING_BASE
                                (#x3111C (when (= v (logior 11 (ash 1 17))) (incf *g11-saw-attr-size*)))
                                (#x30988 (incf *g11-saw-gs-out-prim*)) ; VGT_GS_OUT_PRIM_TYPE_GFX11
                                ((#x300FC #x30900 #x30904) (incf *g11-saw-forbidden-reg*)))))))
                       (#x76 ; PKT3_SET_SH_REG
                        (let ((reg (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 1) 4)))))
                          (dotimes (k (- cnt 1))
                            (let ((byte-reg (+ #x0B000 (* (+ reg k) 4)))
                                  (v (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 2 k) 4)))))
                              (case byte-reg
                                (#x0B320 (when (/= v 0) (incf *g11-saw-pgm-es*)))    ; SPI_SHADER_PGM_LO_ES
                                (#x0B24C (when (= v #x0043FFAC) (incf *g11-saw-attr-vdesc*)))))))) ; USER_DATA_GS_7
                       (#x69 ; PKT3_SET_CONTEXT_REG
                        (let ((reg (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 1) 4)))))
                          (dotimes (k (- cnt 1))
                            (let ((byte-reg (+ #x28000 (* (+ reg k) 4)))
                                  (v (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 2 k) 4)))))
                              (case byte-reg
                                (#x28B54 (when (= v #x06412010) (incf *g11-saw-stages-ngg*))) ; VGT_SHADER_STAGES_EN
                                (#x28B90 (when (= v 4) (incf *g11-saw-gs-inst-cnt*)))         ; VGT_GS_INSTANCE_CNT
                                (#x28040 (when (logbitp 20 v) (incf *g11-saw-db-iter256*)))   ; DB_Z_INFO ITERATE_256
                                (#x28C70
                                 (when (= v #x0002800A) (incf *g11-saw-cb-unorm8*))
                                 (when (= v #x0006070C) (incf *g11-saw-cb-fp16*))
                                 (when (= v #x0006070E) (incf *g11-saw-cb-fp32*)))
                                ((#x28064 #x28A94 #x28AA0 #x28AB8 #x28B94)
                                 (incf *g11-saw-forbidden-reg*))))))))
                     (incf pos (+ 1 cnt)))))))
  nil)

;;; ---- 1. GFX11 shader codegen verification --------------------------------------------------------

(defun code-has-exp (ndw target)
  (let ((i 0))
    (loop while (< (+ i 1) ndw)
          do (let ((w0 (aref isel::*rd-code* i)))
               (when (and (= (ldb (byte 6 26) w0) #x3E)
                          (= (ldb (byte 6 4) w0) target))
                 (return-from code-has-exp 1)))
             (incf i))
    0))

(defun code-has-dword (ndw word)
  (dotimes (i ndw 0)
    (when (= (aref isel::*rd-code* i) word) (return 1))))

(defun code-count-mask (ndw mask val)
  (let ((n 0))
    (dotimes (i ndw n)
      (when (= (logand (aref isel::*rd-code* i) mask) val) (incf n)))))

(let* ((cvs-ndw (isel::grvrdna-build-gfx-clear-vs))
       (cvs-prim (code-has-exp cvs-ndw 20)) ; PRIM = 20
       (cvs-pos  (code-has-exp cvs-ndw 12)) ; POS0 = 12
       (cvs-bad-vcmp (code-has-dword cvs-ndw #xD44C007E)) ; v_cmp_gt_u32 directly to exec_lo (invalid on GFX11)
       (cps-ndw (isel::grvrdna-build-gfx-clear-ps))
       (cps-mrt0 (code-has-exp cps-ndw 0))
       (cps32-ndw (isel::grvrdna-build-gfx-clear-ps32))
       (cps32-mrt0 (code-has-exp cps32-ndw 0))
       (vs0-ndw (isel::grvrdna-build-gfx-vs 0))
       (vs0-prim (code-has-exp vs0-ndw 20))
       (vs0-pos  (code-has-exp vs0-ndw 12))
       (vs0-bad-vcmp (code-has-dword vs0-ndw #xD44C007E))
       (vs4-ndw (isel::grvrdna-build-gfx-vs 4))
       (vs4-prim (code-has-exp vs4-ndw 20))
       (vs4-pos  (code-has-exp vs4-ndw 12))
       (vs4-stores (code-count-mask vs4-ndw #xFFFC0000 #xE0740000)) ; MUBUF buffer_store_b128 (op=29)
       (vs4-bad-vcmp (code-has-dword vs4-ndw #xD44C007E)))
  ;; Smooth + flat + kill + depth PS
  (isel::grv-reset)
  (let* ((s0 (isel::grv "state0" :imm 0))
         (v0 (isel::grv "input" :imm 0))
         (v1 (isel::grv "input" :imm 4))
         (k0 (isel::grv "flt" v0 (isel::grv "const" :imm (f32-bits 0.5))))
         (ks (isel::grv "kill" s0 k0))
         (zs (isel::grv "output" ks v1 :imm 4))
         (r0 (isel::grv "output" zs v0 :imm 0))
         (r1 (isel::grv "output" r0 v1 :imm 1))
         (r2 (isel::grv "output" r1 v0 :imm 2))
         (r3 (isel::grv "output" r2 (isel::grv "const" :imm (f32-bits 1.0)) :imm 3)))
    (isel::grv-root r3))
  (let* ((ps-ndw (isel::grvrdna-compile-ps 2 2 0))
         (ps-wqm (code-count-mask ps-ndw #xFFFFFFFF #xBEFE1C7E)) ; s_wqm_b32 exec_lo, exec_lo
         (ps-lds (code-count-mask ps-ndw #xFF000000 #xCE000000)) ; lds_param_load
         (ps-vinterp (code-count-mask ps-ndw #xFF800000 #xCD000000)) ; v_interp_p10 / p2
         (ps-dpp (code-has-dword ps-ndw #x7E0002FA)) ; v_mov_b32_dpp (quad0) or any vdst
         (ps-dpp-cnt (code-count-mask ps-ndw #xFE00FFFF #x7E0002FA))
         (ps-mrt0 (code-has-exp ps-ndw 0))
         (ps-mrtz (code-has-exp ps-ndw 8))
         (ps-null (code-has-exp ps-ndw 9)))
    (declare (ignore ps-dpp))
    ;; Hardware TMU image_sample_lz PS (GFX11 MIMG word0 #xF07C0F04, ssamp at bits [30:26])
    (isel::grv-reset)
    (let* ((st (isel::grv "state0" :imm 0))
           (su (isel::grv "input" :imm 0))
           (sv (isel::grv "input" :imm 1))
           (smp (isel::grv-node (isel::grv-kind "sample") isel::+grv-tuple+ 0 su sv 0 2)))
      (dotimes (c 4)
        (setq st (isel::grv "output" st (isel::grv-out smp c isel::+grv-u32+) :imm c)))
      (isel::grv-root st))
    (let* ((tmu-ndw (isel::grvrdna-compile-ps 1 0 0 1 0))
           (tmu-used isel::*grvrdna-ps-uses-tmu*)
           (tmu-mimg (code-has-dword tmu-ndw #xF07C0F04))) ; GFX11 image_sample_lz dmask:0xf dim:2D
      (format t "gfx11 codegen: cvs=~D(prim=~D,pos=~D,bad=~D) cps=~D/~D vs0=~D(prim=~D,pos=~D,bad=~D) vs4=~D(stores=~D,bad=~D) ps=~D(wqm=~D,lds=~D,vint=~D,dpp=~D,mrt=~D/~D/~D) tmu=~D(used=~D,mimg=~D)~%"
              cvs-ndw cvs-prim cvs-pos cvs-bad-vcmp cps-ndw cps32-ndw
              vs0-ndw vs0-prim vs0-pos vs0-bad-vcmp vs4-ndw vs4-stores vs4-bad-vcmp
              ps-ndw ps-wqm ps-lds ps-vinterp ps-dpp-cnt ps-mrt0 ps-mrtz ps-null
              tmu-ndw tmu-used tmu-mimg)
      (unless (and (> cvs-ndw 0) (= cvs-prim 1) (= cvs-pos 1) (= cvs-bad-vcmp 0)
                   (> cps-ndw 0) (= cps-mrt0 1) (> cps32-ndw 0) (= cps32-mrt0 1)
                   (> vs0-ndw 0) (= vs0-prim 1) (= vs0-pos 1) (= vs0-bad-vcmp 0)
                   (> vs4-ndw 0) (= vs4-prim 1) (= vs4-pos 1) (= vs4-stores 4) (= vs4-bad-vcmp 0)
                   (> ps-ndw 0) (>= ps-wqm 2) (>= ps-lds 2) (>= ps-vinterp 2) (>= ps-dpp-cnt 1)
                   (= ps-mrt0 1) (= ps-mrtz 1) (= ps-null 0)
                   (> tmu-ndw 0) (= tmu-used 1) (= tmu-mimg 1))
        (error "present_am3d_gfx11: GFX11 shader codegen check failed")))))

;;; ---- 2. End-to-end 4-frame GFX11 PM4 + Attribute Ring + CB/DB + 3-slot async ring ----------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vp-pos-col ()
    (loop for i in (list (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 0 :isrc 0
                                               :src0 (isa.rsx::vp-src-bits :input 0))
                         (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 1 :isrc 3
                                               :src0 (isa.rsx::vp-src-bits :input 0) :end t))
          append (loop for k below 4 collect (ldb (byte 32 (* 32 (- 3 k))) i))))

  (defun fp-col0 ()
    (isa.rsx::fp-memory-words (list (isa.rsx::fp-assemble 'isa.rsx::mov :dst 0 :attr 1
                                                          :src0 (isa.rsx::fp-src-bits :input 0) :end t))))

  (defun draw (first count)
    `((NV4097_SET_BEGIN_END 5) (NV4097_DRAW_ARRAYS ,(logior first (ash (- count 1) 24))) (NV4097_SET_BEGIN_END 0))))

(defparameter *scene-src*
  `((NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000)
    (NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16) #x148 ,(* 4 +w+) 0 #x10000)
    (NV4097_SET_SURFACE_PITCH_Z ,(* 4 +w+))
    (NV4097_SET_SURFACE_COLOR_TARGET 1)
    (NV4097_SET_VIEWPORT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
    (NV4097_SET_VIEWPORT_OFFSET 32.0 16.0 0.5 0.0 32.0 16.0 0.5 0.0)
    (NV4097_SET_SCISSOR_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
    (NV4097_SET_COLOR_CLEAR_VALUE #xFF182838)
    (NV4097_SET_ZSTENCIL_CLEAR_VALUE #xFFFFFF00)
    (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
    (NV4097_CLEAR_SURFACE #xF3)
    (NV4097_SET_TRANSFORM_PROGRAM_LOAD 0)
    (NV4097_SET_TRANSFORM_PROGRAM ,@(vp-pos-col))
    (NV4097_SET_TRANSFORM_PROGRAM_START 0)
    (NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK 3)
    (NV4097_SET_SHADER_CONTROL #x40)
    (NV4097_SET_SHADER_PROGRAM #x20001)
    (NV4097_SET_VERTEX_DATA_ARRAY_OFFSET #x80100000 0 0 #x80101000)
    (NV4097_SET_VERTEX_DATA_ARRAY_FORMAT #x1042 0 0 #x0444)
    (NV4097_SET_DEPTH_TEST_ENABLE 1) (NV4097_SET_DEPTH_MASK 1) (NV4097_SET_DEPTH_FUNC #x201)
    ,@(draw 0 3)
    ;; FP16 and FP32 RT format transitions on GFX11
    (NV4097_SET_SURFACE_FORMAT #x10B)
    (NV4097_SET_SURFACE_PITCH_A ,(* 8 +w+)) (NV4097_SET_SURFACE_COLOR_AOFFSET #x4000)
    (NV4097_CLEAR_SURFACE #xF0)
    ,@(draw 0 3)
    (NV4097_SET_SURFACE_FORMAT #x10C)
    (NV4097_SET_SURFACE_PITCH_A ,(* 16 +w+)) (NV4097_SET_SURFACE_COLOR_AOFFSET #xC000)
    (NV4097_CLEAR_SURFACE #xF0)
    ,@(draw 0 3)
    (NV4097_SET_SURFACE_FORMAT #x148)
    (NV4097_SET_SURFACE_PITCH_A ,(* 4 +w+)) (NV4097_SET_SURFACE_COLOR_AOFFSET 0)
    (GCM_FLIP_COMMAND 0)
    done
    (:jump done)))

(defun run-scene ()
  (let ((r (make-rsx))
        (cmds (rsx-assemble #x1000 *scene-src*))
        (end (cdr (assoc 'done (rsx-assemble-labels #x1000 *scene-src*))))
        (fp0 (fp-col0)))
    (setf (rsx-io-base r) +io+ (rsx-io-size r) #x1000000
          (rsx-control r) +control+ (rsx-label-base r) +labels+
          (aref (rsx-display-width r) 0) +w+ (aref (rsx-display-height r) 0) +h+
          (aref (rsx-display-pitch r) 0) (* 4 +w+) (rsx-display-count r) 1)
    (loop for (x y z w col) in '((-0.8 -0.8 0.5 1.0 #xFF0000FF)
                                 ( 0.8 -0.8 0.5 1.0 #x00FF00FF)
                                 ( 0.0  0.8 0.5 1.0 #x0000FFFF))
          for i from 0
          do (mem-write 32 (+ +io+ #x100000 (* 16 i) 0) (f32-bits x))
             (mem-write 32 (+ +io+ #x100000 (* 16 i) 4) (f32-bits y))
             (mem-write 32 (+ +io+ #x100000 (* 16 i) 8) (f32-bits z))
             (mem-write 32 (+ +io+ #x100000 (* 16 i) 12) (f32-bits w))
             (mem-write 32 (+ +io+ #x101000 (* 4 i)) col))
    (loop for w in fp0 for i from 0 do (mem-write 32 (+ #xC0020000 (* 4 i)) w))
    (loop for w in cmds for i from 0 do (mem-write 32 (+ +io+ #x1000 (* 4 i)) w))
    (mem-write 32 (+ +control+ 4) #x1000)
    (mem-write 32 +control+ end)
    (rsx-run r 1000)))

(setq isa.rdna::*amdgpu-ref-mode* :amdgpu
      isa.rdna::*amdgpu-ref-nodes* '((148 #x15BF))
      isa.rdna::*amdgpu-ref-trace* nil
      present::*am3d-ib-bytes*     #x30000
      present::*am3d-sh-bytes*     #x80000
      present::*am3d-ka-bytes*     #x18000
      present::*am3d-up-bytes*     #x30000
      present::*am3d-color-bytes*  #x40000
      present::*am3d-depth-bytes*  #x80000
      present::*am3d-tex-bytes*    #x10000
      present::*am3d-rb-bytes*     #x40000
      present::*am3d-dispatch-mode* 1
      present::*am3d-gfx-force-emit* 1)

(present-open +w+ +h+ 2)
(dotimes (f 4) (run-scene))
(let ((slots (nreverse *g11-slots-seen*)))
  (format t "gfx11 hw-gfx: on=~D draws=~D clears=~D submits=~D dispatches=~D cpu_frags=~D~%"
          present::*am3d-gfx-on* present::*am3d-gfx-draws* present::*am3d-gfx-clears*
          present::*am3d-gfx-submits* present::*am3d-dispatches* present::*sw-frag-total*)
  (format t "gfx11 pm4: submits=~D ctx_ctrl=~D clear_state=~D draw_auto=~D dma=~D attr=(base=~D,size=~D,vdesc=~D) ngg=(stages=~D,inst=~D,outprim=~D,es=~D) db256=~D cb=(u8=~D,f16=~D,f32=~D) forbidden=~D slots=~A~%"
          *g11-ib-submits* *g11-pkt-ctx-ctrl* *g11-pkt-clear-state* *g11-pkt-draw-auto* *g11-pkt-dma-copy*
          *g11-saw-attr-base* *g11-saw-attr-size* *g11-saw-attr-vdesc*
          *g11-saw-stages-ngg* *g11-saw-gs-inst-cnt* *g11-saw-gs-out-prim* *g11-saw-pgm-es*
          *g11-saw-db-iter256* *g11-saw-cb-unorm8* *g11-saw-cb-fp16* *g11-saw-cb-fp32*
          *g11-saw-forbidden-reg* slots)
  (unless (and (= present::*am3d-gfx-on* 1)
               (= present::*am3d-gfx-draws* 12)
               (= present::*am3d-vp-draws* 12)
               (= present::*am3d-gfx-clears* 12)
               (= present::*am3d-dispatches* present::*am3d-vp-draws*)
               (= present::*sw-frag-total* 0)
               (= *g11-pkt-ctx-ctrl* *g11-ib-submits*)
               (= *g11-pkt-clear-state* 0)
               (= *g11-pkt-draw-auto* 24)
               (= *g11-pkt-dma-copy* 4)
               (= *g11-saw-attr-base* 4)
               (= *g11-saw-attr-size* 4)
               (>= *g11-saw-attr-vdesc* 4)
               (= *g11-saw-stages-ngg* 4)
               (= *g11-saw-gs-inst-cnt* 4)
               (>= *g11-saw-gs-out-prim* 4)
               (>= *g11-saw-pgm-es* 4)
               (>= *g11-saw-db-iter256* 4)
               (>= *g11-saw-cb-unorm8* 4)
               (>= *g11-saw-cb-fp16* 4)
               (>= *g11-saw-cb-fp32* 4)
               (= *g11-saw-forbidden-reg* 0)
               (equal slots '(0 1 2 0)))
    (error "present_am3d_gfx11: GFX11 PM4 invariant check failed")))
(present-close)
