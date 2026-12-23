;;;; gfx.lisp - RDNA (GFX10 / GFX11) hardware graphics shader encoders & fixed-function VS/PS builders.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Encodes GFX10 (Legacy VS / VINTRP / EXP / MIMG) and GFX11 (NGG passthrough HW_GS with
;;;; Attribute Ring MUBUF stores, LDSDIR lds_param_load + VINTERP v_interp_p10/p2_f32, EXP, MIMG)
;;;; instructions directly from AMD's Machine-Readable GPU ISA Specification [AMDMRISA] and
;;;; Mesa 26.3.1 [MESADEV] (src/amd/common/nir/ac_nir_prerast_utils.c, ac_nir_lower_ngg.c,
;;;; src/amd/compiler/instruction_selection/aco_isel_helpers.cpp, src/amd/vulkan/radv_shader_args.c).

(in-package :isa.rdna)

(defconstant +gfx-exp-mrt0+ 0 "EXP target MRT0")
(defconstant +gfx-exp-mrtz+ 8 "EXP target MRTZ (depth)")
(defconstant +gfx-exp-null+ 9 "EXP target NULL (GFX10 dead wave)")
(defconstant +gfx-exp-pos0+ 12 "EXP target POS0")
(defconstant +gfx-exp-prim+ 20 "EXP target PRIM (NGG primitive export)")
(defconstant +gfx-exp-param0+ 32 "EXP target PARAM0..PARAM31 (GFX10 Legacy VS)")

(defmacro rdna-gfx-enc (sym)
  `(values ,(rdna-encode (rdna-gfx-sym sym))))

(defmacro rdna-gfx-enc-vop3 (sym)
  (let ((w (rdna-encode-vop3 (rdna-gfx-sym sym))))
    (logand w (lognot (ash #x7FFFFFF 32)))))

(defmacro rdna-gfx-exp-w0 (target en compr done vm)
  "word 0 of 64-bit EXP instruction (GFX10: vm[12], done[11], compr[10]; GFX11: done[11], no vm/compr)"
  (if (>= (rdna-gfx) 11)
      `(logior #xF8000000
               (ash (logand ,done 1) 11)
               (ash (logand ,target #x3F) 4)
               (logand ,en #xF))
      `(logior #xF8000000
               (ash (logand ,vm 1) 12)
               (ash (logand ,done 1) 11)
               (ash (logand ,compr 1) 10)
               (ash (logand ,target #x3F) 4)
               (logand ,en #xF))))

(defun rdna-gfx-exp-w1 (v0 v1 v2 v3)
  "word 1 of 64-bit EXP instruction (vsrc0..vsrc3)"
  (declare (type u32 v0 v1 v2 v3))
  (logior (ash (logand v3 #xFF) 24)
          (ash (logand v2 #xFF) 16)
          (ash (logand v1 #xFF) 8)
          (logand v0 #xFF)))

(defun rdna-gfx10-vintrp (op vdst attr chan vsrc)
  "GFX10 32-bit VINTRP instruction: op=0 p1_f32, op=1 p2_f32, op=2 mov_f32"
  (declare (type u32 op vdst attr chan vsrc))
  (logior #xC8000000
          (ash (logand vdst #xFF) 18)
          (ash (logand op 3) 16)
          (ash (logand attr #x3F) 10)
          (ash (logand chan 3) 8)
          (logand vsrc #xFF)))

(defun rdna-gfx11-lds-param (vdst attr chan)
  "GFX11 32-bit LDSDIR lds_param_load v[VDST], attr<ATTR>.<CHAN> wait_vdst:0 (m0 implicit)"
  (declare (type u32 vdst attr chan))
  (logior #xCE000000
          (ash (logand attr #x3F) 10)
          (ash (logand chan 3) 8)
          (logand vdst #xFF)))

(defun rdna-gfx11-vinterp-w0 (op wait-exp vdst)
  "GFX11 64-bit VINTERP word 0: op=0 v_interp_p10_f32, op=1 v_interp_p2_f32"
  (declare (type u32 op wait-exp vdst))
  (logior #xCD000000
          (ash (logand op #x7F) 16)
          (ash (logand wait-exp 7) 8)
          (logand vdst #xFF)))

(defun rdna-gfx11-vinterp-w1 (s0 s1 s2)
  "GFX11 64-bit VINTERP word 1: 9-bit VGPR operands (256 + vgpr)"
  (declare (type u32 s0 s1 s2))
  (logior (logand s0 #x1FF)
          (ash (logand s1 #x1FF) 9)
          (ash (logand s2 #x1FF) 18)))

(defun rdna-gfx11-vmov-dpp-quad0-w0 (vdst)
  "GFX11 VOP1 v_mov_b32 v[VDST], dpp16 word 0 (src0=0xFA)"
  (declare (type u32 vdst))
  (logior #x7E0002FA (ash (logand vdst #xFF) 17)))

(defun rdna-gfx11-vmov-dpp-quad0-w1 (vsrc)
  "GFX11 DPP16 word 1: quad_perm:[0,0,0,0] row_mask:0xf bank_mask:0xf"
  (declare (type u32 vsrc))
  (logior #xFF000000 (logand vsrc #xFF)))

(defun rdna-gfx11-mubuf-store-b128-w0 (offset)
  "GFX11 MUBUF buffer_store_b128 word 0: op=29, glc=1, slc=1, offset[11:0]"
  (declare (type u32 offset))
  (logior #xE0745000 (logand offset #xFFF)))

(defun rdna-gfx11-mubuf-store-b128-w1 (vdata vaddr srsrc soffset)
  "GFX11 MUBUF buffer_store_b128 word 1: idxen=1, vaddr, vdata, srsrc(4-SGPR), soffset"
  (declare (type u32 vdata vaddr srsrc soffset))
  (logior (logand vaddr #xFF)
          (ash (logand vdata #xFF) 8)
          (ash (logand srsrc #x1F) 16)
          (ash 1 23)
          (ash (logand soffset #xFF) 24)))

(defmacro rdna-gfx-mimg-sample-2d-w0 ()
  "word 0 of 64-bit MIMG image_sample_lz dmask:0xf dim:SQ_RSRC_IMG_2D (verified against llvm-mc)"
  (if (>= (rdna-gfx) 11) #xF07C0F04 #xF09C0F08))

(defmacro rdna-gfx-mimg-sample-2d-w1 (vdst vaddr srsrc ssamp)
  "word 1 of 64-bit MIMG image_sample_lz: ssamp sits at bits [25:21] on GFX10, [30:26] on GFX11+"
  (let ((ssamp-shift (if (>= (rdna-gfx) 11) 26 21)))
    `(logior (logand ,vaddr #xFF)
             (ash (logand ,vdst #xFF) 8)
             (ash (logand ,srsrc #x1F) 16)
             (ash (logand ,ssamp #x1F) ,ssamp-shift))))

;;; ---- Built-in fixed-function GFX10 (Legacy VS) & GFX11 (NGG HW_GS) clear/passthrough shaders ----

(declaim (type u32 *rdna-gfx-last-vgprs* *rdna-gfx-last-sgprs*))
(defparameter *rdna-gfx-last-vgprs* 4)
(defparameter *rdna-gfx-last-sgprs* 8)

(defun rdna-gfx-put32 (code pc w)
  (declare (type (simple-array (unsigned-byte 32) (32768)) code) (type u32 pc w))
  (setf (aref code pc) w)
  (+ pc 1))

(defun rdna-gfx-put64 (code pc w)
  (declare (type (simple-array (unsigned-byte 32) (32768)) code) (type u32 pc) (type u64 w))
  (setf (aref code pc) (wrap 32 w)
        (aref code (+ pc 1)) (wrap 32 (ash w -32)))
  (+ pc 2))

(defun rdna-gfx-emit-vop1 (code pc base vdst src0)
  (declare (type (simple-array (unsigned-byte 32) (32768)) code) (type u32 pc base vdst src0))
  (rdna-gfx-put32 code pc (logior base (ash (logand vdst #xFF) 17) (logand src0 #x1FF))))

(defun rdna-gfx-emit-vop2 (code pc base vdst src0 vsrc1)
  (declare (type (simple-array (unsigned-byte 32) (32768)) code) (type u32 pc base vdst src0 vsrc1))
  (rdna-gfx-put32 code pc (logior base (ash (logand vdst #xFF) 17) (ash (logand vsrc1 #xFF) 9) (logand src0 #x1FF))))

(defun rdna-gfx-emit-vop3 (code pc base vdst s0 s1 s2)
  (declare (type (simple-array (unsigned-byte 32) (32768)) code) (type u32 pc vdst s0 s1 s2) (type u64 base))
  (rdna-gfx-put64 code pc
                  (logior base (logand vdst #xFF)
                          (ash (logand s0 #x1FF) 32)
                          (ash (logand s1 #x1FF) 41)
                          (ash (logand s2 #x1FF) 50))))

(defun rdna-gfx-emit-sop1 (code pc base sdst ssrc0)
  (declare (type (simple-array (unsigned-byte 32) (32768)) code) (type u32 pc base sdst ssrc0))
  (rdna-gfx-put32 code pc (logior base (ash (logand sdst #x7F) 16) (logand ssrc0 #xFF))))

(defun rdna-gfx-emit-sop2 (code pc base sdst ssrc0 ssrc1)
  (declare (type (simple-array (unsigned-byte 32) (32768)) code) (type u32 pc base sdst ssrc0 ssrc1))
  (rdna-gfx-put32 code pc (logior base (ash (logand sdst #x7F) 16) (ash (logand ssrc1 #xFF) 8) (logand ssrc0 #xFF))))

(defun rdna-gfx-emit-sopp (code pc base simm16)
  (declare (type (simple-array (unsigned-byte 32) (32768)) code) (type u32 pc base simm16))
  (rdna-gfx-put32 code pc (logior base (logand simm16 #xFFFF))))

(defun rdna-gfx-mov-v-imm (code pc vdst imm)
  (declare (type (simple-array (unsigned-byte 32) (32768)) code) (type u32 pc vdst imm))
  (if (<= imm 64)
      (rdna-gfx-emit-vop1 code pc (rdna-gfx-enc v_mov_b32) vdst (+ 128 imm))
      (let ((p (rdna-gfx-emit-vop1 code pc (rdna-gfx-enc v_mov_b32) vdst 255)))
        (declare (type u32 p))
        (rdna-gfx-put32 code p imm))))

(defmacro rdna-define-gfx-shader-builders ()
  (let* ((gfx (rdna-gfx))
         (g11 (= gfx 11))
         (g10 (= gfx 10))
         (vm-imm (if g11 #x03F7 #x3F70))
         (off-mask (if g11 #x1FFF #xFFF)))
    `(progn
       (defun rdna-build-gfx-clear-ps (code)
         "build wave32 FP16_ABGR clear Pixel Shader exporting s[0:3] RGBA to MRT0 -> dword count"
         (declare (type (simple-array (unsigned-byte 32) (32768)) code))
         ,(if (or g10 g11)
              `(let ((pc 0))
                 (declare (type u32 pc))
                 (setq pc (rdna-gfx-emit-vop1 code pc (rdna-gfx-enc v_mov_b32) 1 1))
                 (setq pc (rdna-gfx-emit-vop1 code pc (rdna-gfx-enc v_mov_b32) 3 3))
                 (setq pc (rdna-gfx-emit-vop2 code pc (rdna-gfx-enc v_cvt_pkrtz_f16_f32) 0 0 1))
                 (setq pc (rdna-gfx-emit-vop2 code pc (rdna-gfx-enc v_cvt_pkrtz_f16_f32) 1 2 3))
                 (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w0 +gfx-exp-mrt0+ ,(if g11 3 15) 1 1 1)))
                 (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w1 0 1 0 0)))
                 (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_endpgm) 0))
                 (setq *rdna-gfx-last-vgprs* 4 *rdna-gfx-last-sgprs* 8)
                 pc)
              `(progn code 0)))

       (defun rdna-build-gfx-clear-ps32 (code)
         "build wave32 32_ABGR clear Pixel Shader exporting uncompressed f32 s[0:3] RGBA to MRT0 -> dword count"
         (declare (type (simple-array (unsigned-byte 32) (32768)) code))
         ,(if (or g10 g11)
              `(let ((pc 0))
                 (declare (type u32 pc))
                 (setq pc (rdna-gfx-emit-vop1 code pc (rdna-gfx-enc v_mov_b32) 0 0))
                 (setq pc (rdna-gfx-emit-vop1 code pc (rdna-gfx-enc v_mov_b32) 1 1))
                 (setq pc (rdna-gfx-emit-vop1 code pc (rdna-gfx-enc v_mov_b32) 2 2))
                 (setq pc (rdna-gfx-emit-vop1 code pc (rdna-gfx-enc v_mov_b32) 3 3))
                 (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w0 +gfx-exp-mrt0+ 15 0 1 1)))
                 (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w1 0 1 2 3)))
                 (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_endpgm) 0))
                 (setq *rdna-gfx-last-vgprs* 4 *rdna-gfx-last-sgprs* 8)
                 pc)
              `(progn code 0)))

       (defun rdna-build-gfx-resolve-ps (code)
         "build wave32 32_R TMU resolve PS sampling (v2,v3)=pos_xy via T#/S# at s[0:1] -> dword count"
         (declare (type (simple-array (unsigned-byte 32) (32768)) code))
         ,(if (or g10 g11)
              (let ((km-imm (if g11 #xFC07 #xC07F)))
                `(let ((pc 0))
                   (declare (type u32 pc))
                   ;; s_load_dwordx8 s[8:15], s[0:1], 0  (T#) & s_load_dwordx4 s[16:19], s[0:1], 32 (S#)
                   (setq pc (rdna-gfx-put64 code pc
                                            (logior (rdna-gfx-enc s_load_dwordx8) (ash 8 6) (ash +src-null+ 57))))
                   (setq pc (rdna-gfx-put64 code pc
                                            (logior (rdna-gfx-enc s_load_dwordx4) (ash 16 6) (ash 32 32) (ash +src-null+ 57))))
                   (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_waitcnt) ,km-imm))
                   (setq pc (rdna-gfx-put32 code pc (rdna-gfx-mimg-sample-2d-w0)))
                   (setq pc (rdna-gfx-put32 code pc (rdna-gfx-mimg-sample-2d-w1 4 2 2 4)))
                   (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_waitcnt) ,vm-imm))
                   (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w0 +gfx-exp-mrt0+ 1 0 1 1)))
                   (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w1 4 5 6 7)))
                   (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_endpgm) 0))
                   (setq *rdna-gfx-last-vgprs* 8 *rdna-gfx-last-sgprs* 24)
                   pc))
              `(progn code 0)))

       (defun rdna-build-gfx-clear-vs (code)
         "build wave32 1-triangle fullscreen clear VS (GFX10 Legacy VS; GFX11 NGG HW_GS passthrough) -> dword count"
         (declare (type (simple-array (unsigned-byte 32) (32768)) code))
         ,(cond
            (g10
             `(let ((pc 0))
                (declare (type u32 pc))
                (setq pc (rdna-gfx-mov-v-imm code pc 3 #x40400000))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_cmp_eq_u32) 4 (+ 256 0) (+ 128 1) 128))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_cndmask_b32) 1 243 (+ 256 3) 4))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_cmp_eq_u32) 4 (+ 256 0) (+ 128 2) 128))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_cndmask_b32) 2 243 (+ 256 3) 4))
                (setq pc (rdna-gfx-emit-vop1 code pc (rdna-gfx-enc v_mov_b32) 3 0))
                (setq pc (rdna-gfx-emit-vop1 code pc (rdna-gfx-enc v_mov_b32) 4 242))
                (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w0 +gfx-exp-pos0+ 15 0 1 0)))
                (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w1 1 2 3 4)))
                (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_endpgm) 0))
                (setq *rdna-gfx-last-vgprs* 5 *rdna-gfx-last-sgprs* 8)
                pc))
            (g11
             `(let ((pc 0) (br-vtx 0))
                (declare (type u32 pc br-vtx))
                ;; Merged ES+GS ABI: s3=merged_wave_info, s8=z_clear, v0=passthrough prim, v5=vertex_id.
                ;; GFX11 merged shaders enter with partial EXEC_LO; set EXEC_LO = -1 before computing lane IDs.
                (setq pc (rdna-gfx-emit-sop1 code pc (rdna-gfx-enc s_mov_b32) +src-exec-lo+ 193))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_mbcnt_lo_u32_b32) 6 193 128 128))
                ;; Early primitive export: lanes < num_gs_threads ((s3 >> 8) & 0xFF)
                (setq pc (rdna-gfx-emit-sop2 code pc (rdna-gfx-enc s_bfe_u32) 10 3 255))
                (setq pc (rdna-gfx-put32 code pc #x00080008))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_cmp_gt_u32) 16 10 (+ 256 6) 128))
                (setq pc (rdna-gfx-emit-sop1 code pc (rdna-gfx-enc s_mov_b32) +src-exec-lo+ 16))
                (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_cbranch_execz) 2))
                (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w0 +gfx-exp-prim+ 1 0 1 0)))
                (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w1 0 0 0 0)))
                ;; Vertex export: lanes < num_es_threads (s3 & 0xFF)
                (setq pc (rdna-gfx-emit-sop1 code pc (rdna-gfx-enc s_mov_b32) +src-exec-lo+ 193))
                (setq pc (rdna-gfx-emit-sop2 code pc (rdna-gfx-enc s_and_b32) 10 3 255))
                (setq pc (rdna-gfx-put32 code pc #x000000FF))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_cmp_gt_u32) 16 10 (+ 256 6) 128))
                (setq pc (rdna-gfx-emit-sop1 code pc (rdna-gfx-enc s_mov_b32) +src-exec-lo+ 16))
                (setq br-vtx pc)
                (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_cbranch_execz) 0))
                (setq pc (rdna-gfx-mov-v-imm code pc 3 #x40400000))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_cmp_eq_u32) 12 (+ 256 5) (+ 128 1) 128))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_cndmask_b32) 1 243 (+ 256 3) 12))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_cmp_eq_u32) 12 (+ 256 5) (+ 128 2) 128))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_cndmask_b32) 2 243 (+ 256 3) 12))
                (setq pc (rdna-gfx-emit-vop1 code pc (rdna-gfx-enc v_mov_b32) 3 8))
                (setq pc (rdna-gfx-emit-vop1 code pc (rdna-gfx-enc v_mov_b32) 4 242))
                (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w0 +gfx-exp-pos0+ 15 0 1 0)))
                (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w1 1 2 3 4)))
                (setf (aref code br-vtx) (logior (logand (aref code br-vtx) #xFFFF0000) (logand (- pc (+ br-vtx 1)) #xFFFF)))
                (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_endpgm) 0))
                (setq *rdna-gfx-last-vgprs* 8 *rdna-gfx-last-sgprs* 20)
                pc))
            (t `(progn code 0))))

       (defun rdna-build-gfx-vs (code nvary)
         "build wave32 passthrough VS fetching POS0 + NVARY (0..15) vec4s (GFX10 Legacy VS; GFX11 NGG HW_GS
          with Attribute Ring MUBUF stores & has_attr_ring_wait_bug waitcnt) -> dword count"
         (declare (type (simple-array (unsigned-byte 32) (32768)) code) (type u32 nvary))
         (when (> nvary 15) (return-from rdna-build-gfx-vs 0))
         ,(cond
            (g10
             `(let ((pc 0) (stride (* (+ 1 nvary) 16)) (maxv (+ 4 (* 4 (+ 1 nvary)))))
                (declare (type u32 pc stride maxv))
                (setq pc (rdna-gfx-mov-v-imm code pc 2 stride))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_mul_lo_u32) 1 (+ 256 0) (+ 256 2) 128))
                (dotimes (k (+ 1 nvary))
                  (setq pc (rdna-gfx-put64 code pc
                                           (logior (rdna-gfx-enc global_load_dwordx4)
                                                   (logand (* 16 k) ,off-mask)
                                                   (ash 1 32)
                                                   (ash (+ 4 (* 4 k)) 56)))))
                (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_waitcnt) ,vm-imm))
                (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w0 +gfx-exp-pos0+ 15 0 1 0)))
                (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w1 4 5 6 7)))
                (dotimes (k nvary)
                  (let ((vb (+ 8 (* 4 k))))
                    (declare (type u32 vb))
                    (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w0 (+ +gfx-exp-param0+ k) 15 0 0 0)))
                    (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w1 vb (+ vb 1) (+ vb 2) (+ vb 3))))))
                (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_endpgm) 0))
                (setq *rdna-gfx-last-vgprs* maxv *rdna-gfx-last-sgprs* 8)
                pc))
            (g11
             `(let ((pc 0) (br-vtx 0) (stride (* (+ 1 nvary) 16)) (maxv (+ 8 (* 4 (+ 1 nvary)))))
                (declare (type u32 pc br-vtx stride maxv))
                ;; Merged ES+GS ABI: s3=merged_wave_info, s5=gs_attr_offset, s[8:9]=vtx_va,
                ;; s[12:15]=attr_ring V# (srsrc=3 when nvary>0), v0=passthrough prim, v5=vertex_id.
                ;; GFX11 merged shaders enter with partial EXEC_LO; set EXEC_LO = -1 before computing lane IDs.
                (setq pc (rdna-gfx-emit-sop1 code pc (rdna-gfx-enc s_mov_b32) +src-exec-lo+ 193))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_mbcnt_lo_u32_b32) 6 193 128 128))
                ;; Early primitive export: lanes < num_gs_threads ((s3 >> 8) & 0xFF)
                (setq pc (rdna-gfx-emit-sop2 code pc (rdna-gfx-enc s_bfe_u32) 10 3 255))
                (setq pc (rdna-gfx-put32 code pc #x00080008))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_cmp_gt_u32) 16 10 (+ 256 6) 128))
                (setq pc (rdna-gfx-emit-sop1 code pc (rdna-gfx-enc s_mov_b32) +src-exec-lo+ 16))
                (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_cbranch_execz) 2))
                (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w0 +gfx-exp-prim+ 1 0 1 0)))
                (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w1 0 0 0 0)))
                ;; Vertex fetch: lanes < num_es_threads (s3 & 0xFF)
                (setq pc (rdna-gfx-emit-sop1 code pc (rdna-gfx-enc s_mov_b32) +src-exec-lo+ 193))
                (setq pc (rdna-gfx-emit-sop2 code pc (rdna-gfx-enc s_and_b32) 10 3 255))
                (setq pc (rdna-gfx-put32 code pc #x000000FF))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_cmp_gt_u32) 16 10 (+ 256 6) 128))
                (setq pc (rdna-gfx-emit-sop1 code pc (rdna-gfx-enc s_mov_b32) +src-exec-lo+ 16))
                (setq br-vtx pc)
                (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_cbranch_execz) 0))
                (setq pc (rdna-gfx-mov-v-imm code pc 7 stride))
                (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_mul_lo_u32) 7 (+ 256 5) (+ 256 7) 128))
                (dotimes (k (+ 1 nvary))
                  (setq pc (rdna-gfx-put64 code pc
                                           (logior (rdna-gfx-enc global_load_dwordx4)
                                                   (logand (* 16 k) ,off-mask)
                                                   (ash 7 32)
                                                   (ash 8 48)
                                                   (ash (+ 8 (* 4 k)) 56)))))
                (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_waitcnt) ,vm-imm))
                ;; Attribute ring stores (8-lane aligned EXEC, local_invocation_index in v7, wait vscnt before pos0)
                (when (> nvary 0)
                  (setq pc (rdna-gfx-emit-sop2 code pc (rdna-gfx-enc s_bfe_u32) 18 3 255))
                  (setq pc (rdna-gfx-put32 code pc #x00040018))
                  (setq pc (rdna-gfx-emit-sop2 code pc (rdna-gfx-enc s_lshl_b32) 18 18 (+ 128 5)))
                  (setq pc (rdna-gfx-emit-sop2 code pc (rdna-gfx-enc s_add_u32) 11 10 (+ 128 7)))
                  (setq pc (rdna-gfx-emit-sop2 code pc (rdna-gfx-enc s_and_b32) 11 11 (+ 192 8)))
                  (setq pc (rdna-gfx-emit-sop2 code pc (rdna-gfx-enc s_and_b32) 17 5 255))
                  (setq pc (rdna-gfx-put32 code pc #x00007FFF))
                  (setq pc (rdna-gfx-emit-sop2 code pc (rdna-gfx-enc s_lshl_b32) 17 17 (+ 128 9)))
                  (setq pc (rdna-gfx-emit-sop1 code pc (rdna-gfx-enc s_mov_b32) +src-exec-lo+ 193))
                  (setq pc (rdna-gfx-emit-vop2 code pc (rdna-gfx-enc v_add_nc_u32) 7 18 6))
                  (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_cmp_gt_u32) 16 11 (+ 256 6) 128))
                  (setq pc (rdna-gfx-emit-sop1 code pc (rdna-gfx-enc s_mov_b32) +src-exec-lo+ 16))
                  (dotimes (k nvary)
                    (setq pc (rdna-gfx-put32 code pc (rdna-gfx11-mubuf-store-b128-w0 (* 16 k))))
                    (setq pc (rdna-gfx-put32 code pc (rdna-gfx11-mubuf-store-b128-w1 (+ 12 (* 4 k)) 7 3 17))))
                  (setq pc (rdna-gfx-put32 code pc ,(wrap 32 (rdna-encode 's_waitcnt_vscnt :sdst +src-null+ :simm16 0))))
                  (setq pc (rdna-gfx-emit-sop1 code pc (rdna-gfx-enc s_mov_b32) +src-exec-lo+ 193))
                  (setq pc (rdna-gfx-emit-vop3 code pc (rdna-gfx-enc-vop3 v_cmp_gt_u32) 16 10 (+ 256 6) 128))
                  (setq pc (rdna-gfx-emit-sop1 code pc (rdna-gfx-enc s_mov_b32) +src-exec-lo+ 16)))
                ;; Position export (last export after attr ring waitcnt, avoiding GFX11 has_attr_ring_wait_bug)
                (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w0 +gfx-exp-pos0+ 15 0 1 0)))
                (setq pc (rdna-gfx-put32 code pc (rdna-gfx-exp-w1 8 9 10 11)))
                (setf (aref code br-vtx) (logior (logand (aref code br-vtx) #xFFFF0000) (logand (- pc (+ br-vtx 1)) #xFFFF)))
                (setq pc (rdna-gfx-emit-sopp code pc (rdna-gfx-enc s_endpgm) 0))
                (setq *rdna-gfx-last-vgprs* maxv *rdna-gfx-last-sgprs* 24)
                pc))
            (t `(progn code nvary 0)))))))

(rdna-define-gfx-shader-builders)
