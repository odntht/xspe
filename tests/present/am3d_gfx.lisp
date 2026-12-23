;;;; am3d_gfx.lisp - GPU-free test (present_am3d_gfx): Shared native RDNA GFX10.3 hardware 3D pipeline
;;;; (grvrdna VS/PS FP16_ABGR RB+ shader lowering, GFX10.3 PM4 preamble/state/draw/CP-DMA packet stream,
;;;; core:gpustate 10-group context-roll elimination, gpumeta fast-clear elision, deferred stencil clear
;;;; materialization, and 3-slot asynchronous GFX ring rotation under am_ref).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :present-am3d-gfx-test
  (:use :cl :core :isa.rsx :isa.rdna :present))

(in-package :present-am3d-gfx-test)

(defconstant +w+ 64)
(defconstant +h+ 32)
(defconstant +io+ #x10000000)
(defconstant +control+ #x0FFFF000)
(defconstant +labels+ #x0FF00000)

(defparameter *gfx-ib-submits* 0)
(defparameter *gfx-pkt-ctx-ctrl* 0)
(defparameter *gfx-pkt-clear-state* 0)
(defparameter *gfx-pkt-ucfg-idx* 0)
(defparameter *gfx-pkt-set-ctx* 0)
(defparameter *gfx-pkt-set-sh* 0)
(defparameter *gfx-pkt-draw-auto* 0)
(defparameter *gfx-pkt-dma-copy* 0)
(defparameter *gfx-saw-rb-plus* 0)
(defparameter *gfx-saw-blend-on* 0)
(defparameter *gfx-saw-blend-off* 0)
(defparameter *gfx-saw-blend-rop3-bug* 0)
(defparameter *gfx-saw-stencil-on* 0)
(defparameter *gfx-saw-stencil-opval* 0)
(defparameter *gfx-saw-stencil-s8* 0)
(defparameter *gfx-saw-face-cw* 0)
(defparameter *gfx-saw-rop3-xor* 0)
(defparameter *gfx-saw-pt-prim* 0)
(defparameter *gfx-saw-ln-prim* 0)
(defparameter *gfx-saw-pt-size* 0)
(defparameter *gfx-saw-ln-width* 0)
(defparameter *gfx-saw-ln-stip* 0)
(defparameter *gfx-saw-mrt4-mask* 0)
(defparameter *gfx-saw-mrt4-colfmt* 0)
(defparameter *gfx-saw-fp16-info* 0)
(defparameter *gfx-saw-fp32-info* 0)
(defparameter *gfx-saw-fp32-colfmt* 0)
(defparameter *gfx-slots-seen* nil)

(defun present::am3d-on-submit (ib-dwords)
  "parse and verify every GFX10.3 PM4 packet emitted into the active async ring slot IB"
  (declare (type u32 ib-dwords))
  (let* ((g (present::am-device))
         (ib-m (aref (amdgpu-bo-map g) present::*am3d-bo-ib*))
         (cur present::*am3d-ring-cur*)
         (ib-base (* cur present::*am3d-ring-ib-slot*))
         (pos 0)
         (saw-colfmt4 0)
         (saw-downconv5 0))
    (incf *gfx-ib-submits*)
    (push cur *gfx-slots-seen*)
    (loop while (< pos ib-dwords)
          do (let ((hdr (host-amdgpu-map-read32 ib-m (+ ib-base (* pos 4)))))
               (if (= hdr #xFFFF1000)
                   (incf pos)
                   (let ((op (ldb (byte 8 8) hdr))
                         (cnt (+ 1 (ldb (byte 14 16) hdr))))
                     (case op
                       (#x28 (incf *gfx-pkt-ctx-ctrl*))     ; PKT3_CONTEXT_CONTROL
                       (#x12 (incf *gfx-pkt-clear-state*))  ; PKT3_CLEAR_STATE
                       (#x7A                                ; PKT3_SET_UCONFIG_REG_INDEX
                        (incf *gfx-pkt-ucfg-idx*)
                        (let* ((reg (logand (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 1) 4))) #xFFFF))
                               (v (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 2) 4)))))
                          (when (= (+ #x30000 (* reg 4)) #x30908) ; VGT_PRIMITIVE_TYPE
                            (when (= v 1) (incf *gfx-saw-pt-prim*))
                            (when (= v 2) (incf *gfx-saw-ln-prim*)))))
                       (#x76 (incf *gfx-pkt-set-sh*))       ; PKT3_SET_SH_REG
                       (#x2D (incf *gfx-pkt-draw-auto*))    ; PKT3_DRAW_INDEX_AUTO
                       (#x50 (incf *gfx-pkt-dma-copy*))     ; PKT3_DMA_DATA
                       (#x69                                ; PKT3_SET_CONTEXT_REG
                        (incf *gfx-pkt-set-ctx*)
                        (let ((reg (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 1) 4)))))
                          (dotimes (k (- cnt 1))
                            (let ((byte-reg (+ #x28000 (* (+ reg k) 4)))
                                  (v (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 2 k) 4)))))
                              (case byte-reg
                                (#x28044 (when (= v #x181) (incf *gfx-saw-stencil-s8*))) ; DB_STENCIL_INFO = S8 | SW_64KB_Z_X
                                (#x28430 (when (and (= (ldb (byte 8 24) v) 1) (/= (ldb (byte 8 0) v) 0))
                                           (incf *gfx-saw-stencil-opval*))) ; DB_STENCILREFMASK STENCILOPVAL=1
                                (#x28714
                                 (when (= v 4) (setq saw-colfmt4 1))        ; SPI_SHADER_COL_FORMAT = FP16_ABGR
                                 (when (= v #x4444) (incf *gfx-saw-mrt4-colfmt*))
                                 (when (= v 9) (incf *gfx-saw-fp32-colfmt*)))
                                (#x28754 (when (= v 5) (setq saw-downconv5 1))) ; SX_PS_DOWNCONVERT = 8_8_8_8
                                (#x28760
                                 (when (= v 0) (incf *gfx-saw-blend-on*))
                                 (when (= v #x06000600) (incf *gfx-saw-blend-off*)))
                                (#x28780
                                 (when (logbitp 31 v) (incf *gfx-saw-blend-rop3-bug*)))
                                (#x28800 (when (and (logbitp 0 v) (logbitp 7 v)) (incf *gfx-saw-stencil-on*)))
                                (#x28808 (when (= v #x00660011) (incf *gfx-saw-rop3-xor*))) ; DISABLE_DUAL_QUAD=1 | ROP3_XOR
                                (#x28814 (when (= v 4) (incf *gfx-saw-face-cw*))) ; PA_SU_SC_MODE_CNTL FACE=1 (CW front)
                                (#x28A00 (when (= v #x00380038) (incf *gfx-saw-pt-size*))) ; 7.0px point size
                                (#x28A08 (when (= v #x0018) (incf *gfx-saw-ln-width*))) ; 3.0px line width
                                (#x28A48 (when (= v 6) (incf *gfx-saw-ln-stip*))) ; LINE_STIPPLE_ENABLE | VPORT_SCISSOR
                                (#x2823C (when (= v #xFFFF) (incf *gfx-saw-mrt4-mask*))) ; CB_TARGET_MASK MRT0..3
                                (#x28C70
                                 (when (= v #x00060730) (incf *gfx-saw-fp16-info*))
                                 (when (= v #x00060738) (incf *gfx-saw-fp32-info*)))))))))
                     (incf pos (+ 1 cnt))))))
    (when (and (= saw-colfmt4 1) (= saw-downconv5 1))
      (incf *gfx-saw-rb-plus*)))
  nil)

;;; ---- 1. Direct grvrdna GFX10.3 VS & PS codegen checks --------------------------------------------

(defun code-has-exp-target (ndw target compr)
  "return 1 if *RD-CODE*[0..NDW-1] contains a 64-bit EXP instruction for TARGET with COMPR bit"
  (let ((i 0) (found 0))
    (loop while (< (+ i 1) ndw)
          do (let ((w0 (aref isel::*rd-code* i)))
               (when (and (= (ldb (byte 6 26) w0) #x3E) ; EXP encoding
                          (= (ldb (byte 6 4) w0) target)
                          (= (ldb (byte 1 10) w0) compr))
                 (setq found 1)
                 (return)))
             (incf i))
    found))

(let* ((cvs-ndw (isel::grvrdna-build-gfx-clear-vs))
       (cvs-pos (code-has-exp-target cvs-ndw 12 0)) ; POS0 = 12
       (cps-ndw (isel::grvrdna-build-gfx-clear-ps))
       (cps-mrt0-compr (code-has-exp-target cps-ndw 0 1)) ; MRT0 = 0, COMPR = 1 (FP16_ABGR)
       (vs0-ndw (isel::grvrdna-build-gfx-vs 0))
       (vs0-pos (code-has-exp-target vs0-ndw 12 0))
       (vs4-ndw (isel::grvrdna-build-gfx-vs 4))
       (vs4-pos (code-has-exp-target vs4-ndw 12 0))
       (vs4-p3  (code-has-exp-target vs4-ndw 35 0))) ; PARAM3 = 32 + 3
  ;; Compile a smooth+flat+kill+depth PS through grvrdna-compile-ps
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
         (ps-mrt0 (code-has-exp-target ps-ndw 0 1))
         (ps-mrtz (code-has-exp-target ps-ndw 8 0))
         (ps-null (code-has-exp-target ps-ndw 9 0)))
    (format t "grvrdna gfx: cvs=~D(pos=~D) cps=~D(fp16_mrt0=~D) vs0=~D(pos=~D) vs4=~D(pos=~D,p3=~D) ps=~D(mrt0=~D,mrtz=~D,null=~D)~%"
            cvs-ndw cvs-pos cps-ndw cps-mrt0-compr vs0-ndw vs0-pos vs4-ndw vs4-pos vs4-p3
            ps-ndw ps-mrt0 ps-mrtz ps-null)
    (unless (and (> cvs-ndw 0) (= cvs-pos 1)
                 (> cps-ndw 0) (= cps-mrt0-compr 1)
                 (> vs0-ndw 0) (= vs0-pos 1)
                 (> vs4-ndw 0) (= vs4-pos 1) (= vs4-p3 1)
                 (> ps-ndw 0) (= ps-mrt0 1) (= ps-mrtz 1) (= ps-null 1))
      (error "present_am3d_gfx: grvrdna GFX VS/PS codegen check failed"))))

;;; ---- 1b. Phase 2 grvrdna codegen checks (clear PS32, MRT0..3 mixed FP16/FP32, TMU image_sample_lz)

(defun code-has-dword (ndw word)
  (dotimes (i ndw 0)
    (when (= (aref isel::*rd-code* i) word) (return 1))))

(let* ((cps32-ndw (isel::grvrdna-build-gfx-clear-ps32))
       (cps32-exp (code-has-exp-target cps32-ndw 0 0))) ; MRT0, COMPR = 0 (32_ABGR)
  ;; MRT4 PS with MRT0..2 FP16_ABGR (compr=1) and MRT3 32_ABGR (compr=0)
  (isel::grv-reset)
  (let ((st (isel::grv "state0" :imm 0))
        (c1 (isel::grv "const" :imm (f32-bits 1.0))))
    (dotimes (m 4)
      (dotimes (c 4)
        (setq st (isel::grv "output" st c1 :imm (+ (* 4 m) c)))))
    (isel::grv-root st))
  (let* ((mrt-ndw (isel::grvrdna-compile-ps 0 0 0 4 8)) ; nmrt=4, exp32-mask=#b1000
         (m0 (code-has-exp-target mrt-ndw 0 1))
         (m1 (code-has-exp-target mrt-ndw 1 1))
         (m2 (code-has-exp-target mrt-ndw 2 1))
         (m3 (code-has-exp-target mrt-ndw 3 0)))
    ;; Hardware TMU image_sample_lz PS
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
           (tmu-mimg (code-has-dword tmu-ndw #xF09C0F08))) ; image_sample_lz dmask:0xf dim:2D
      (format t "grvrdna gfx p2: cps32=~D(exp32=~D) mrt4=~D(m0=~D,m1=~D,m2=~D,m3_32=~D) tmu=~D(used=~D,mimg=~D)~%"
              cps32-ndw cps32-exp mrt-ndw m0 m1 m2 m3 tmu-ndw tmu-used tmu-mimg)
      (unless (and (> cps32-ndw 0) (= cps32-exp 1)
                   (> mrt-ndw 0) (= m0 1) (= m1 1) (= m2 1) (= m3 1)
                   (> tmu-ndw 0) (= tmu-used 1) (= tmu-mimg 1))
        (error "present_am3d_gfx: Phase 2 grvrdna codegen check failed")))))

;;; ---- 2. End-to-end 3-frame native GFX10.3 PM4 + gpustate + async ring + deferred stencil ---------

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

(defparameter *verts*
  (let ((out nil))
    (dotimes (row 2)
      (dotimes (col 4)
        (let* ((x0 (+ -0.95 (* col 0.48)))
               (x1 (+ x0 0.36))
               (y0 (+ -0.90 (* row 0.95)))
               (y1 (+ y0 0.72))
               (r (+ 60 (* col 55)))
               (g (+ 80 (* row 120)))
               (b (- 240 (* col 45)))
               (c (logior (ash r 24) (ash g 16) (ash b 8) #xFF)))
          (push (list x0 y0 0.4 1.0 c) out)
          (push (list x1 y0 0.4 1.0 c) out)
          (push (list (* 0.5 (+ x0 x1)) y1 0.4 1.0 c) out))))
    (push (list -0.45 -0.45 0.3 1.0 #xFF402080) out)
    (push (list  0.45 -0.45 0.3 1.0 #xFF402080) out)
    (push (list  0.00  0.55 0.3 1.0 #xFF402080) out)
    (push (list -0.30 -0.25 0.2 1.0 #x20C0FF80) out)
    (push (list  0.55 -0.25 0.2 1.0 #x20C0FF80) out)
    (push (list  0.10  0.65 0.2 1.0 #x20C0FF80) out)
    (nreverse out)))

(defparameter *scene-src*
  `((NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000)
    (NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16) #x148 ,(* 4 +w+) 0 #x10000)
    (NV4097_SET_SURFACE_PITCH_Z ,(* 4 +w+))
    (NV4097_SET_SURFACE_COLOR_TARGET 1)
    (NV4097_SET_VIEWPORT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
    (NV4097_SET_VIEWPORT_OFFSET 32.0 16.0 0.5 0.0 32.0 16.0 0.5 0.0)
    (NV4097_SET_SCISSOR_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
    (NV4097_SET_COLOR_CLEAR_VALUE #xFF182838)
    ;; Stencil clear value 0x5A (low byte) tests deferred stencil clear & materialization
    (NV4097_SET_ZSTENCIL_CLEAR_VALUE #xFFFFFF5A)
    (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
    ;; Two consecutive identical full colour+depth+stencil clears: second must be elided by gpumeta
    (NV4097_CLEAR_SURFACE #xF3)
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
    ,@(loop for k below 8 append (draw (* k 3) 3))
    (NV4097_SET_DEPTH_TEST_ENABLE 0) (NV4097_SET_DEPTH_MASK 0)
    (NV4097_SET_BLEND_ENABLE 1)
    (NV4097_SET_BLEND_FUNC_SFACTOR #x03020302)
    (NV4097_SET_BLEND_FUNC_DFACTOR #x03030303)
    (NV4097_SET_BLEND_EQUATION #x80068006)
    ,@(draw 24 3)
    ,@(draw 27 3)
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
    (loop for (x y z w col) in *verts* for i from 0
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
      isa.rdna::*amdgpu-ref-nodes* '((152 #x7590) (149 #x13C0))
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

(defun scene-depth-slot ()
  "the slot of the scene's depth surface: a draw that does not use its depth, as the scene's last, has none bound"
  (dotimes (i present::+sw-surfaces+ i)
    (when (and (= (aref present::*sw-sf-used* i) 1) (= (aref present::*sw-sf-depth* i) 1))
      (return i))))

(present-open +w+ +h+ 2)
;; Run 4 frames so 3-slot async ring rotates cleanly through slots 0 -> 1 -> 2 -> 0
(dotimes (f 4) (run-scene))

;; Check deferred stencil clear was kept lazy during HW GFX frames, then materializes on sync
(let* ((zslot (scene-depth-slot))
       (deferred-before (aref present::*am3d-zf-sclear* zslot))
       (sval-before (aref present::*am3d-zf-sval* zslot)))
  (present::am3d-flush-stencil-clear zslot)
  (let* ((deferred-after (aref present::*am3d-zf-sclear* zslot))
         (st-off (aref present::*sw-sf-base* zslot))
         (st-px0 (aref present::*sw-stencil* st-off))
         (st-last (aref present::*sw-stencil* (+ st-off (* +w+ +h+) -1)))
         (sh present::*am3d-gs-sh*)
         (gm present::*am3d-gm-tbl*)
         (ws (gss-writes-saved sh))
         (we (gss-writes-emitted sh))
         (rs (gss-rolls-saved sh))
         (re (gss-rolls-emitted sh))
         (pm4-saved present::*am3d-gs-pm4-dw-saved*)
         (clr-elided present::*am3d-gm-clears-elided*)
         (fc (gmt-fast-clears gm))
         (er (gmt-elided-resolves gm))
         (slots (nreverse *gfx-slots-seen*)))
    (format t "hw-gfx: draws=~D clears=~D submits=~D dispatches=~D cpu_frags=~D~%"
            present::*am3d-gfx-draws* present::*am3d-gfx-clears* present::*am3d-gfx-submits*
            present::*am3d-dispatches* present::*sw-frag-total*)
    (format t "pm4: submits=~D ctx_ctrl=~D clear_state=~D ucfg_idx=~D set_ctx=~D set_sh=~D draw_auto=~D dma=~D~%"
            *gfx-ib-submits* *gfx-pkt-ctx-ctrl* *gfx-pkt-clear-state* *gfx-pkt-ucfg-idx*
            *gfx-pkt-set-ctx* *gfx-pkt-set-sh* *gfx-pkt-draw-auto* *gfx-pkt-dma-copy*)
    (format t "rb+: seen=~D blend_on=~D blend_off=~D rop3_bug=~D~%"
            *gfx-saw-rb-plus* *gfx-saw-blend-on* *gfx-saw-blend-off* *gfx-saw-blend-rop3-bug*)
    (format t "ring slots: ~A~%" slots)
    (format t "gpustate: writes_saved=~D writes_emitted=~D rolls_saved=~D rolls_emitted=~D pm4_dw_saved=~D~%"
            ws we rs re pm4-saved)
    (format t "gpumeta: clears_elided=~D fast_clears=~D elided_resolves=~D~%" clr-elided fc er)
    (format t "stencil: deferred_before=~D sval=#x~2,'0X deferred_after=~D px0=#x~2,'0X last=#x~2,'0X~%"
            deferred-before sval-before deferred-after st-px0 st-last)
    (unless (and (= present::*am3d-gfx-on* 1)
                 (= present::*am3d-gfx-draws* 40)
                 (= present::*am3d-vp-draws* 40)
                 (= present::*am3d-gfx-clears* 4)
                 (= present::*am3d-dispatches* present::*am3d-vp-draws*)
                 (= present::*sw-frag-total* 0)
                 (= *gfx-pkt-ctx-ctrl* *gfx-ib-submits*)
                 (= *gfx-pkt-clear-state* *gfx-ib-submits*)
                 (= *gfx-pkt-ucfg-idx* *gfx-ib-submits*)
                 (= *gfx-pkt-draw-auto* 44) ; 4 clears + 40 draws
                 (= *gfx-pkt-dma-copy* 4)   ; 4 frame readbacks
                 (= *gfx-saw-rb-plus* 4)
                 (= *gfx-saw-blend-on* 4)
                 (>= *gfx-saw-blend-off* 4)
                 (= *gfx-saw-blend-rop3-bug* 0)
                 (equal slots '(0 1 2 0))
                 (> ws 0) (> rs 0) (> pm4-saved 0)
                 (>= clr-elided 8) (>= fc 8) (> er 0)
                 (= deferred-before 1) (= sval-before #x5A)
                 (= deferred-after 0) (= st-px0 #x5A) (= st-last #x5A))
      (error "present_am3d_gfx: invariant check failed"))))

;;; ---- 3. Phase 2 end-to-end GFX10.3 PM4 checks (stencil, logic op, points/lines, MRT0..3, FP16/FP32, TMU)

(let ((r (make-rsx))
      (fp-tex (isa.rsx::fp-memory-words
               (list (isa.rsx::fp-assemble 'isa.rsx::tex :dst 0 :tex 0 :attr 4
                                           :src0 (isa.rsx::fp-src-bits :input 0) :end t))))
      (fp-mrt (isa.rsx::fp-memory-words
               (list (isa.rsx::fp-assemble 'isa.rsx::mov :dst 0 :attr 1 :src0 (isa.rsx::fp-src-bits :input 0))
                     (isa.rsx::fp-assemble 'isa.rsx::mov :dst 2 :attr 1 :src0 (isa.rsx::fp-src-bits :input 0))
                     (isa.rsx::fp-assemble 'isa.rsx::mov :dst 3 :attr 1 :src0 (isa.rsx::fp-src-bits :input 0))
                     (isa.rsx::fp-assemble 'isa.rsx::mov :dst 4 :attr 1 :src0 (isa.rsx::fp-src-bits :input 0) :end t))))
      (vp-p2 (loop for i in (list (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 0 :isrc 0
                                                        :src0 (isa.rsx::vp-src-bits :input 0))
                                  (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 1 :isrc 3
                                                        :src0 (isa.rsx::vp-src-bits :input 0))
                                  (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 7 :isrc 8
                                                        :src0 (isa.rsx::vp-src-bits :input 0) :end t))
                   append (loop for k below 4 collect (ldb (byte 32 (* 32 (- 3 k))) i)))))
  (setf (rsx-io-base r) +io+ (rsx-io-size r) #x1000000
        (rsx-control r) +control+ (rsx-label-base r) +labels+
        (aref (rsx-display-width r) 0) +w+ (aref (rsx-display-height r) 0) +h+
        (aref (rsx-display-pitch r) 0) (* 4 +w+) (rsx-display-count r) 1)
  (loop for w in fp-tex for i from 0 do (mem-write 32 (+ #xC0020100 (* 4 i)) w))
  (loop for w in fp-mrt for i from 0 do (mem-write 32 (+ #xC0020200 (* 4 i)) w))
  ;; 4x4 RGBA8 texture at local #x30000
  (dotimes (i 16) (mem-write 32 (+ #xC0030000 (* 4 i)) #xFF8040C0))
  ;; TEX0 UVs at +io+#x102000
  (dotimes (i 3)
    (mem-write 32 (+ +io+ #x102000 (* 16 i) 0) (f32-bits 0.5))
    (mem-write 32 (+ +io+ #x102000 (* 16 i) 4) (f32-bits 0.5))
    (mem-write 32 (+ +io+ #x102000 (* 16 i) 8) (f32-bits 0.0))
    (mem-write 32 (+ +io+ #x102000 (* 16 i) 12) (f32-bits 1.0)))
  (let* ((p2-src
           `((NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000)
             (NV4097_SET_CONTEXT_DMA_COLOR_B #xFEED0000)
             (NV4097_SET_CONTEXT_DMA_COLOR_C #xFEED0000)
             (NV4097_SET_CONTEXT_DMA_COLOR_D #xFEED0000)
             (NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16) #x148 ,(* 4 +w+) 0 #x10000)
             (NV4097_SET_SURFACE_PITCH_Z ,(* 4 +w+))
             (NV4097_SET_SURFACE_COLOR_TARGET 1)
             (NV4097_SET_VIEWPORT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
             (NV4097_SET_VIEWPORT_OFFSET 32.0 16.0 0.5 0.0 32.0 16.0 0.5 0.0)
             (NV4097_SET_SCISSOR_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
             (NV4097_SET_COLOR_CLEAR_VALUE #xFF102030)
             (NV4097_SET_ZSTENCIL_CLEAR_VALUE #xFFFFFF00)
             (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash +w+ 16) ,(ash +h+ 16))
             (NV4097_CLEAR_SURFACE #xF3)
             (NV4097_SET_TRANSFORM_PROGRAM_LOAD 0)
             (NV4097_SET_TRANSFORM_PROGRAM ,@vp-p2)
             (NV4097_SET_TRANSFORM_PROGRAM_START 0)
             (NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK ,(logior 1 2 (ash 1 14)))
             (NV4097_SET_SHADER_CONTROL #x40)
             (NV4097_SET_SHADER_PROGRAM #x20001)
             (NV4097_SET_VERTEX_DATA_ARRAY_OFFSET #x80100000 0 0 #x80101000 0 0 0 0 #x80102000)
             (NV4097_SET_VERTEX_DATA_ARRAY_FORMAT #x1042 0 0 #x0444 0 0 0 0 #x1042)
             ;; 1. Hardware two-sided stencil draw
             (NV4097_SET_STENCIL_TEST_ENABLE 1)
             (NV4097_SET_TWO_SIDED_STENCIL_TEST_ENABLE 1)
             (NV4097_SET_STENCIL_MASK #xFF) (NV4097_SET_STENCIL_FUNC #x0207)
             (NV4097_SET_STENCIL_FUNC_REF #x05) (NV4097_SET_STENCIL_FUNC_MASK #xFF)
             (NV4097_SET_STENCIL_OP_FAIL #x1E00) (NV4097_SET_STENCIL_OP_ZFAIL #x1E00) (NV4097_SET_STENCIL_OP_ZPASS #x1E01)
             (NV4097_SET_BACK_STENCIL_MASK #xFF) (NV4097_SET_BACK_STENCIL_FUNC #x0207)
             (NV4097_SET_BACK_STENCIL_FUNC_REF #x01) (NV4097_SET_BACK_STENCIL_FUNC_MASK #xFF)
             (NV4097_SET_BACK_STENCIL_OP_FAIL #x1E00) (NV4097_SET_BACK_STENCIL_OP_ZFAIL #x1E00) (NV4097_SET_BACK_STENCIL_OP_ZPASS #x1E02)
             ,@(draw 0 3)
             (NV4097_SET_STENCIL_TEST_ENABLE 0)
             ;; 2. Hardware logic op (ROP3 XOR) draw
             (NV4097_SET_LOGIC_OP_ENABLE 1) (NV4097_SET_LOGIC_OP #x1506)
             ,@(draw 0 3)
             (NV4097_SET_LOGIC_OP_ENABLE 0)
             ;; 3. Hardware points (7.0px) & stippled wide lines (3.0px)
             (NV4097_SET_POINT_SIZE ,(f32-bits 7.0))
             (NV4097_SET_BEGIN_END 1) (NV4097_DRAW_ARRAYS ,(ash 2 24)) (NV4097_SET_BEGIN_END 0)
             (NV4097_SET_LINE_WIDTH 24)
             (NV4097_SET_LINE_STIPPLE 1)
             (NV4097_SET_LINE_STIPPLE_PATTERN ,(logior 2 (ash #xAAAA 16)))
             (NV4097_SET_BEGIN_END 2) (NV4097_DRAW_ARRAYS ,(ash 1 24)) (NV4097_SET_BEGIN_END 0)
             (NV4097_SET_LINE_STIPPLE 0)
             ;; 4. Hardware TMU textured draw
             (NV4097_SET_SHADER_PROGRAM #x20101)
             (NV4097_SET_TEXTURE_OFFSET #x30000)
             (NV4097_SET_TEXTURE_FORMAT ,(logior 1 8 (ash 2 4) (ash #xA5 8) (ash 1 16)))
             (NV4097_SET_TEXTURE_ADDRESS #x00030101)
             (NV4097_SET_TEXTURE_CONTROL0 #x80000000)
             (NV4097_SET_TEXTURE_CONTROL1 #xAAE4)
             (NV4097_SET_TEXTURE_FILTER ,(logior (ash 2 16) (ash 2 24)))
             (NV4097_SET_TEXTURE_IMAGE_RECT ,(logior (ash 4 16) 4))
             (NV4097_SET_TEXTURE_CONTROL3 16)
             ,@(draw 0 3)
             ;; 5. Hardware MRT0..3 simultaneous 4-target draw
             (NV4097_SET_SURFACE_PITCH_B ,(* 4 +w+)) (NV4097_SET_SURFACE_COLOR_BOFFSET #x2000)
             (NV4097_SET_SURFACE_PITCH_C ,(* 4 +w+)) (NV4097_SET_SURFACE_COLOR_COFFSET #x4000)
             (NV4097_SET_SURFACE_PITCH_D ,(* 4 +w+)) (NV4097_SET_SURFACE_COLOR_DOFFSET #x6000)
             (NV4097_SET_SURFACE_COLOR_TARGET #x1F)
             (NV4097_SET_COLOR_MASK #x01010101)
             (NV4097_SET_COLOR_MASK_MRT #xFFF0)
             (NV4097_SET_SHADER_PROGRAM #x20201)
             ,@(draw 0 3)
             ;; 6. Hardware RGBA16F (#x10B) and RGBA32F (#x10C) extended RT formats
             (NV4097_SET_SURFACE_COLOR_TARGET 1)
             (NV4097_SET_SHADER_PROGRAM #x20001)
             (NV4097_SET_SURFACE_FORMAT #x10B)
             (NV4097_SET_SURFACE_PITCH_A ,(* 8 +w+)) (NV4097_SET_SURFACE_COLOR_AOFFSET #x8000)
             (NV4097_CLEAR_SURFACE #xF0)
             ,@(draw 0 3)
             (NV4097_SET_SURFACE_FORMAT #x10C)
             (NV4097_SET_SURFACE_PITCH_A ,(* 16 +w+)) (NV4097_SET_SURFACE_COLOR_AOFFSET #x10000)
             (NV4097_CLEAR_SURFACE #xF0)
             ,@(draw 0 3)
             (NV4097_SET_SURFACE_FORMAT #x148)
             (NV4097_SET_SURFACE_PITCH_A ,(* 4 +w+)) (NV4097_SET_SURFACE_COLOR_AOFFSET 0)
             (GCM_FLIP_COMMAND 0)
             p2done
             (:jump p2done)))
         (cmds (rsx-assemble #x2000 p2-src))
         (end (cdr (assoc 'p2done (rsx-assemble-labels #x2000 p2-src)))))
    (loop for w in cmds for i from 0 do (mem-write 32 (+ +io+ #x2000 (* 4 i)) w))
    (mem-write 32 (+ +control+ 4) #x2000)
    (mem-write 32 +control+ end)
    (rsx-run r 1000))
  (format t "hw-gfx p2: draws=~D cpu_frags=~D stencil=(on=~D,opval=~D,s8=~D,cw=~D) rop3_xor=~D pts=(prim=~D,sz=~D) lines=(prim=~D,w=~D,stip=~D) mrt4=(mask=~D,cf=~D) hdr=(fp16=~D,fp32=~D,cf32=~D)~%"
          present::*am3d-gfx-draws* present::*sw-frag-total*
          *gfx-saw-stencil-on* *gfx-saw-stencil-opval* *gfx-saw-stencil-s8* *gfx-saw-face-cw*
          *gfx-saw-rop3-xor*
          *gfx-saw-pt-prim* *gfx-saw-pt-size*
          *gfx-saw-ln-prim* *gfx-saw-ln-width* *gfx-saw-ln-stip*
          *gfx-saw-mrt4-mask* *gfx-saw-mrt4-colfmt*
          *gfx-saw-fp16-info* *gfx-saw-fp32-info* *gfx-saw-fp32-colfmt*)
  (unless (and (= present::*am3d-gfx-draws* 48) ; 40 Phase 1 + 8 Phase 2 draws, 0 fallbacks!
               (= present::*sw-frag-total* 0)
               (> *gfx-saw-stencil-on* 0) (> *gfx-saw-stencil-opval* 0) (> *gfx-saw-stencil-s8* 0)
               (> *gfx-saw-face-cw* 0)
               (> *gfx-saw-rop3-xor* 0)
               (> *gfx-saw-pt-prim* 0) (> *gfx-saw-pt-size* 0)
               (> *gfx-saw-ln-prim* 0) (> *gfx-saw-ln-width* 0) (> *gfx-saw-ln-stip* 0)
               (> *gfx-saw-mrt4-mask* 0) (> *gfx-saw-mrt4-colfmt* 0)
               (> *gfx-saw-fp16-info* 0) (> *gfx-saw-fp32-info* 0) (> *gfx-saw-fp32-colfmt* 0))
    (error "present_am3d_gfx: Phase 2 PM4 invariant check failed")))
(present-close)
