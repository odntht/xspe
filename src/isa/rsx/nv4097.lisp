;;;; nv4097.lisp - NV4097 (NV40 Curie, the RSX's 3D class): methods as effects on the abstract state.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each method stores its value (its register) and then, if it has a body,
;;;; changes the abstract graphics state. Several registers that make up one
;;;; abstract field (a surface's offset, pitch and DMA object; the cull
;;;; enable and the cull face) share a DEFRSX-DERIVE helper that recomputes
;;;; the field from all of them. Values are GL-style enumerants (gcm_enums).
;;;; Addresses are from the NV40/RSX method map (the GCM headers, nouveau's
;;;; rules-ng), behaviour as documented by RPCS3 (facts only).

(in-package :isa.rsx)

;;; ---- registers without effects of their own ------------------------------------------------------

(define-rsx-registers
  (NV4097_SET_OBJECT #x0000) (NV4097_NO_OPERATION #x0100) (NV4097_NOTIFY #x0104)
  (NV4097_WAIT_FOR_IDLE #x0110) (NV4097_PM_TRIGGER #x0140)
  (NV4097_SET_CONTEXT_DMA_NOTIFIES #x0180) (NV4097_SET_CONTEXT_DMA_A #x0184)
  (NV4097_SET_CONTEXT_DMA_B #x0188) (NV4097_SET_CONTEXT_DMA_STATE #x0190)
  (NV4097_SET_CONTEXT_DMA_VERTEX_A #x019C) (NV4097_SET_CONTEXT_DMA_VERTEX_B #x01A0)
  (NV4097_SET_CONTEXT_DMA_SEMAPHORE #x01A4) (NV4097_SET_CONTEXT_DMA_REPORT #x01A8)
  (NV4097_SET_CONTEXT_DMA_CLIP_ID #x01AC) (NV4097_SET_CONTEXT_DMA_CULL_DATA #x01B0)
  (NV4097_INVALIDATE_ZCULL #x0234) (NV4097_SET_CYLINDRICAL_WRAP #x0238)
  (NV4097_SET_CYLINDRICAL_WRAP1 #x023C)
  (NV4097_SET_WINDOW_OFFSET #x02B8 "TODO: offsets window coordinates")
  (NV4097_SET_WINDOW_CLIP_TYPE #x02BC) (NV4097_SET_WINDOW_CLIP_HORIZONTAL (#x02C0 8 8))
  (NV4097_SET_WINDOW_CLIP_VERTICAL (#x02C4 8 8))
  (NV4097_SET_DITHER_ENABLE #x0300)
  (NV4097_SET_BLEND_COLOR2 #x037C "TODO: B16A16 of the blend constant for FP16 surfaces")
  (NV4097_SET_CLIP_MIN #x0394 "TODO: the depth range clip, a float")
  (NV4097_SET_CLIP_MAX #x0398 "TODO: the depth range clip, a float")
  (NV4097_SET_LINE_SMOOTH_ENABLE #x03BC) (NV4097_SET_ANISO_SPREAD (#x03C0 16 4))
  (NV4097_SET_FOG_MODE #x08CC) (NV4097_SET_FOG_PARAMS (#x08D0 2 4))
  (NV4097_SET_POINT_CENTER_MODE #x0A0C) (NV4097_ZCULL_SYNC #x0A1C)
  (NV4097_SET_POLY_OFFSET_POINT_ENABLE #x0A60 "TODO: Vulkan has one depth bias enable")
  (NV4097_SET_POLY_OFFSET_LINE_ENABLE #x0A64 "TODO: Vulkan has one depth bias enable")
  (NV4097_SET_TEX_COORD_CONTROL (#x0B40 10 4))
  (NV4097_SET_SPECULAR_ENABLE #x1428) (NV4097_SET_TWO_SIDE_LIGHT_EN #x142C)
  (NV4097_CLEAR_ZCULL_SURFACE #x1438) (NV4097_SET_PERFORMANCE_PARAMS #x1450)
  (NV4097_SET_FLAT_SHADE_OP #x1454) (NV4097_SET_EDGE_FLAG #x145C)
  (NV4097_SET_USER_CLIP_PLANE_CONTROL #x1478)
  (NV4097_SET_POLYGON_STIPPLE #x147C) (NV4097_SET_POLYGON_STIPPLE_PATTERN (#x1480 32 4))
  (NV4097_INVALIDATE_VERTEX_CACHE_FILE #x1710) (NV4097_INVALIDATE_VERTEX_FILE #x1714)
  (NV4097_PIPE_NOP #x1718)
  (NV4097_SET_VERTEX_DATA_BASE_INDEX #x173C "added to every index of an indexed draw")
  (NV4097_CLEAR_REPORT_VALUE #x17C8) (NV4097_SET_ZPASS_PIXEL_COUNT_ENABLE #x17CC)
  (NV4097_SET_ZCULL_STATS_ENABLE #x1804)
  (NV4097_SET_POLY_SMOOTH_ENABLE #x1838)
  (NV4097_SET_COLOR_KEY_COLOR (#x1D00 16 4))
  (NV4097_SET_SHADER_CONTROL #x1D60 "fragment program control: register count, depth export")
  (NV4097_SET_INDEXED_CONSTANT_READ_LIMITS #x1D64)
  (NV4097_SET_SEMAPHORE_OFFSET #x1D6C)
  (NV4097_SET_SURFACE_COMPRESSION #x1D80) (NV4097_SET_ZCULL_EN #x1D84)
  (NV4097_SET_SHADER_WINDOW #x1D88 "TODO: the window origin (y flip) and pixel centre")
  (NV4097_SET_ZSTENCIL_CLEAR_VALUE #x1D8C) (NV4097_SET_COLOR_CLEAR_VALUE #x1D90)
  (NV4097_SET_CLEAR_RECT_HORIZONTAL #x1D98) (NV4097_SET_CLEAR_RECT_VERTICAL #x1D9C)
  (NV4097_SET_CLIP_ID_TEST_ENABLE #x1DA4)
  (NV4097_SET_TRANSFORM_EXECUTION_MODE #x1E94) (NV4097_SET_RENDER_ENABLE #x1E98)
  (NV4097_SET_TRANSFORM_PROGRAM_LOAD #x1E9C "the slot the next uploaded instruction goes to")
  (NV4097_SET_ZCULL_CONTROL0 #x1EA4) (NV4097_SET_ZCULL_CONTROL1 #x1EA8) (NV4097_SET_SCULL_CONTROL #x1EAC)
  (NV4097_SET_POINT_PARAMS_ENABLE #x1EE4) (NV4097_SET_POINT_SPRITE_CONTROL #x1EE8)
  (NV4097_SET_TRANSFORM_TIMEOUT #x1EF8)
  (NV4097_SET_TRANSFORM_CONSTANT_LOAD #x1EFC "the constant the next uploaded word goes to")

  (NV4097_SET_ATTRIB_COLOR #x1FC4) (NV4097_SET_ATTRIB_TEX_COORD #x1FC8)
  (NV4097_SET_ATTRIB_TEX_COORD_EX #x1FCC) (NV4097_SET_ATTRIB_UCLIP0 #x1FD0)
  (NV4097_SET_ATTRIB_UCLIP1 #x1FD4) (NV4097_INVALIDATE_L2 #x1FD8)
  (NV4097_SET_REDUCE_DST_COLOR #x1FE0) (NV4097_SET_NO_PARANOID_TEXTURE_FETCHES #x1FE8)
  (NV4097_SET_SHADER_PACKER #x1FEC)
  (NV4097_SET_VERTEX_ATTRIB_INPUT_MASK #x1FF0) (NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK #x1FF4)
  (NV4097_SET_TRANSFORM_BRANCH_BITS #x1FF8))

;; textures: texture.lisp

;; the depth from R1.z; 0 the outputs are half registers, 1 whole ones; the program has a KIL ([PSL1GHT]'s compiler says
;; so); how many temporaries it has. Bit 10 is set by [PSL1GHT]'s library; what it says is not known
(define-rsx-fields ((NV4097_SET_SHADER_CONTROL) (depth 1 3) (whole 6 1) (kills 7 1) (bit-10 10 1) (registers 24 8)))

;;; ---- surfaces (render targets) ---------------------------------------------------------------------

;; colour surface i (A B C D) is colour attachment i: fragment output i writes it
(define-rsx-registers
  (NV4097_SET_SURFACE_PITCH_A #x020C) (NV4097_SET_SURFACE_PITCH_B #x021C)
  (NV4097_SET_SURFACE_PITCH_C #x0280) (NV4097_SET_SURFACE_PITCH_D #x0284)
  (NV4097_SET_SURFACE_COLOR_AOFFSET #x0210) (NV4097_SET_SURFACE_COLOR_BOFFSET #x0218)
  (NV4097_SET_SURFACE_COLOR_COFFSET #x0288) (NV4097_SET_SURFACE_COLOR_DOFFSET #x028C)
  (NV4097_SET_CONTEXT_DMA_COLOR_A #x0194) (NV4097_SET_CONTEXT_DMA_COLOR_B #x018C)
  (NV4097_SET_CONTEXT_DMA_COLOR_C #x01B4) (NV4097_SET_CONTEXT_DMA_COLOR_D #x01B8))

(defun rsx-surface-reg (rsx what i)
  "register WHAT (0 pitch, 1 offset, 2 DMA object) of colour surface I"
  (declare (type rsx rsx) (type u8 what i))
  (case what
    (0 (case i (0 (mreg NV4097_SET_SURFACE_PITCH_A)) (1 (mreg NV4097_SET_SURFACE_PITCH_B))
         (2 (mreg NV4097_SET_SURFACE_PITCH_C)) (otherwise (mreg NV4097_SET_SURFACE_PITCH_D))))
    (1 (case i (0 (mreg NV4097_SET_SURFACE_COLOR_AOFFSET)) (1 (mreg NV4097_SET_SURFACE_COLOR_BOFFSET))
         (2 (mreg NV4097_SET_SURFACE_COLOR_COFFSET)) (otherwise (mreg NV4097_SET_SURFACE_COLOR_DOFFSET))))
    (otherwise
     (case i (0 (mreg NV4097_SET_CONTEXT_DMA_COLOR_A)) (1 (mreg NV4097_SET_CONTEXT_DMA_COLOR_B))
       (2 (mreg NV4097_SET_CONTEXT_DMA_COLOR_C)) (otherwise (mreg NV4097_SET_CONTEXT_DMA_COLOR_D))))))

(defun rsx-surface-targets (target)
  "the colour surfaces a CELL_GCM_SURFACE_TARGET_ value enables, as a mask (bit i surface i)"
  (declare (type u32 target))
  (case target (1 1) (2 2) (#x13 3) (#x17 7) (#x1F #xF) (otherwise 0)))

(define-rsx-registers
  (NV4097_SET_SURFACE_FORMAT #x0208) (NV4097_SET_SURFACE_COLOR_TARGET #x0220)
  (NV4097_SET_SURFACE_ZETA_OFFSET #x0214) (NV4097_SET_SURFACE_PITCH_Z #x022C)
  (NV4097_SET_CONTEXT_DMA_ZETA #x0198)
  (NV4097_SET_SURFACE_CLIP_HORIZONTAL #x0200) (NV4097_SET_SURFACE_CLIP_VERTICAL #x0204)
  (NV4097_SET_CONTROL0 #x03B0 "bit 12: the depth buffer holds floats"))

(defrsx-derive rsx-derive-surface ()
  "attachments, their formats, the render area and the sample count, from the surface registers"
  (let* ((format (mreg NV4097_SET_SURFACE_FORMAT))
         (color (rsx-color-format-code (ldb (byte 5 0) format)))
         (depth (ldb (byte 3 5) format))
         (aa (ldb (byte 4 12) format))
         (targets (rsx-surface-targets (mreg NV4097_SET_SURFACE_COLOR_TARGET)))
         (n (integer-length targets)))
    (dotimes (i 4)
      (if (logbitp i targets)
          (setf (gs color-target i format) color
                (gs attachment i address) (rsx-address rsx (rsx-surface-reg rsx 2 i) (rsx-surface-reg rsx 1 i))
                (gs attachment i pitch) (rsx-surface-reg rsx 0 i))
          (setf (gs color-target i format) 0
                (gs attachment i address) 0
                (gs attachment i pitch) 0)))
    (setf (gs color-target count) n
          (gs blend count) n)
    (let ((vk (rsx-depth-format-code depth (ldb (byte 1 12) (mreg NV4097_SET_CONTROL0)))))
      (setf (gs depth-target format) vk
            (gs depth-target stencil-format) (if (= depth 2) vk 0)
            (gs depth-attachment address) (if (= depth 0) 0
                                              (rsx-address rsx (mreg NV4097_SET_CONTEXT_DMA_ZETA)
                                                           (mreg NV4097_SET_SURFACE_ZETA_OFFSET)))
            (gs depth-attachment pitch) (mreg NV4097_SET_SURFACE_PITCH_Z)))
    (setf (gs multisample samples) (case aa (3 2) ((4 5) 4) (otherwise 1)))
    (let ((h (mreg NV4097_SET_SURFACE_CLIP_HORIZONTAL)) (v (mreg NV4097_SET_SURFACE_CLIP_VERTICAL)))
      (setf (gs pass x) (ldb (byte 16 0) h) (gs pass width) (ldb (byte 16 16) h)
            (gs pass y) (ldb (byte 16 0) v) (gs pass height) (ldb (byte 16 16) v)))))

(defmethods-rsx ((NV4097_SET_SURFACE_FORMAT #x0208) (NV4097_SET_SURFACE_COLOR_TARGET #x0220)
                 (NV4097_SET_SURFACE_PITCH_A #x020C) (NV4097_SET_SURFACE_PITCH_B #x021C)
                 (NV4097_SET_SURFACE_PITCH_C #x0280) (NV4097_SET_SURFACE_PITCH_D #x0284)
                 (NV4097_SET_SURFACE_PITCH_Z #x022C)
                 (NV4097_SET_SURFACE_COLOR_AOFFSET #x0210) (NV4097_SET_SURFACE_COLOR_BOFFSET #x0218)
                 (NV4097_SET_SURFACE_COLOR_COFFSET #x0288) (NV4097_SET_SURFACE_COLOR_DOFFSET #x028C)
                 (NV4097_SET_SURFACE_ZETA_OFFSET #x0214)
                 (NV4097_SET_CONTEXT_DMA_COLOR_A #x0194) (NV4097_SET_CONTEXT_DMA_COLOR_B #x018C)
                 (NV4097_SET_CONTEXT_DMA_COLOR_C #x01B4) (NV4097_SET_CONTEXT_DMA_COLOR_D #x01B8)
                 (NV4097_SET_CONTEXT_DMA_ZETA #x0198)
                 (NV4097_SET_SURFACE_CLIP_HORIZONTAL #x0200) (NV4097_SET_SURFACE_CLIP_VERTICAL #x0204)
                 (NV4097_SET_CONTROL0 #x03B0))
    (value)
  (rsx-derive-surface rsx))

;;; ---- viewport and scissor --------------------------------------------------------------------------

(define-rsx-registers
  (NV4097_SET_VIEWPORT_OFFSET (#x0A20 4 4) "x y z w, floats")
  (NV4097_SET_VIEWPORT_SCALE (#x0A30 4 4) "x y z w, floats")
  (NV4097_SET_VIEWPORT_HORIZONTAL #x0A00 "the viewport clip: x, width")
  (NV4097_SET_VIEWPORT_VERTICAL #x0A04 "the viewport clip: y, height")
  (NV4097_SET_SCISSOR_HORIZONTAL #x08C0) (NV4097_SET_SCISSOR_VERTICAL #x08C4))

;; window = ndc * scale + offset, exactly Vulkan's x_w = (w/2) x + (x + w/2); z as OpenGL's, the clip
;; volume -w <= z <= w (the RSX is OpenGL's hardware: the console's programs put z = -w at the near
;; plane, and ps3autotests' rsx tests draw their quads at z = -1, drawn on the console), so the state's
;; DEPTH-NEGATIVE-ONE (Vulkan's VK_EXT_depth_clip_control), z_w = ((max - min) / 2) z + (max + min) / 2
;; with min = offset - scale, max = offset + scale: scale z + offset, as the console. RSX-RESET sets it
;; (RSX-RESET-CLIP), once, so that a viewport's write changes no pipeline state; a machine made without a
;; reset (the presenter's hand-built frames) keeps z in [0, w], min = offset (TODO: the window origin flips y)
(defrsx-derive rsx-derive-viewport ()
  "viewport 0 from the scale, offset, and window offset"
  (let* ((wo (mreg NV4097_SET_WINDOW_OFFSET))
         (wx (float (ldb (byte 16 0) wo) 1.0)) (wy (float (ldb (byte 16 16) wo) 1.0))
         (sx (bits-f32 (mreg NV4097_SET_VIEWPORT_SCALE 0))) (ox (bits-f32 (mreg NV4097_SET_VIEWPORT_OFFSET 0)))
         (sy (bits-f32 (mreg NV4097_SET_VIEWPORT_SCALE 1))) (oy (bits-f32 (mreg NV4097_SET_VIEWPORT_OFFSET 1)))
         (sz (bits-f32 (mreg NV4097_SET_VIEWPORT_SCALE 2))) (oz (bits-f32 (mreg NV4097_SET_VIEWPORT_OFFSET 2))))
    (setf (gs viewport count) 1
          (gs viewport 0 x) (+ wx (- ox sx)) (gs viewport 0 width) (* 2.0 sx)
          (gs viewport 0 y) (+ wy (- oy sy)) (gs viewport 0 height) (* 2.0 sy)
          (gs viewport 0 min-depth) (if (= (gs raster depth-negative-one) 1) (- oz sz) oz)
          (gs viewport 0 max-depth) (+ oz sz))))

(defmethods-rsx ((NV4097_SET_VIEWPORT_OFFSET (#x0A20 4 4)) (NV4097_SET_VIEWPORT_SCALE (#x0A30 4 4))
                 (NV4097_SET_WINDOW_OFFSET #x02B8))
    (value i)
  (rsx-derive-viewport rsx))

(defun rsx-span-start (a b)
  "the start of the intersection of two spans packed as start:16 length:16"
  (declare (type u32 a b))
  (max (ldb (byte 16 0) a) (ldb (byte 16 0) b)))

(defun rsx-span-length (a b)
  "the length of the intersection of two spans packed as start:16 length:16"
  (declare (type u32 a b))
  (let ((end (min (+ (ldb (byte 16 0) a) (ldb (byte 16 16) a)) (+ (ldb (byte 16 0) b) (ldb (byte 16 16) b))))
        (start (rsx-span-start a b)))
    (if (> end start) (- end start) 0)))

(defrsx-derive rsx-derive-scissor ()
  "scissor 0: the scissor rectangle within the viewport clip"
  (let ((sh (mreg NV4097_SET_SCISSOR_HORIZONTAL)) (sv (mreg NV4097_SET_SCISSOR_VERTICAL))
        (vh (mreg NV4097_SET_VIEWPORT_HORIZONTAL)) (vv (mreg NV4097_SET_VIEWPORT_VERTICAL)))
    (setf (gs scissor count) 1
          (gs scissor 0 x) (rsx-span-start sh vh) (gs scissor 0 width) (rsx-span-length sh vh)
          (gs scissor 0 y) (rsx-span-start sv vv) (gs scissor 0 height) (rsx-span-length sv vv))))

(defmethods-rsx ((NV4097_SET_SCISSOR_HORIZONTAL #x08C0) (NV4097_SET_SCISSOR_VERTICAL #x08C4)
                 (NV4097_SET_VIEWPORT_HORIZONTAL #x0A00) (NV4097_SET_VIEWPORT_VERTICAL #x0A04))
    (value)
  (rsx-derive-scissor rsx))

;; at reset the scissor and the viewport clip are x 0, width 4096 on both axes (RPCS3's
;; rsx_state::reset [RPCS3]): a game that sets only one of them draws within that one. The depth and
;; stencil clear value is #xFFFFFF00 (depth 1, stencil 0; RPCS3's rsx_state::init [RPCS3]): a program that clears
;; the depth buffer without setting it tests LESS against 1 (ps3autotests' rsx/primitives, whose console
;; frame draws every primitive at z = -1)
(defun rsx-reset-clip (rsx)
  (declare (type rsx rsx))
  ;; z clipped to [-w, w], as OpenGL's (RSX-DERIVE-VIEWPORT)
  (let ((gfx (rsx-gfx rsx)))
    (setf (gs raster depth-negative-one) 1
          ;; the hardware's flat shading takes the LAST submitted vertex of a primitive
          ;; ([HWTEST-RPCS3-19251]: a real PS3, triangles ABC/CAB/BCA)
          (gs raster provoking-vertex) (gfx-code provoking-vertex last-vertex)
          ;; the depth mask on, as OpenGL's (RPCS3's rsx_state::init): a program that enables the
          ;; test alone writes depth (rsx/primitives: its first primitive at a pixel stays on top)
          (gs depth write) 1))
  (setf (mreg NV4097_SET_SCISSOR_HORIZONTAL) #x10000000 (mreg NV4097_SET_SCISSOR_VERTICAL) #x10000000
        (mreg NV4097_SET_VIEWPORT_HORIZONTAL) #x10000000 (mreg NV4097_SET_VIEWPORT_VERTICAL) #x10000000
        (mreg NV4097_SET_ZSTENCIL_CLEAR_VALUE) #xFFFFFF00)
  (rsx-derive-scissor rsx))

;;; ---- depth and stencil -----------------------------------------------------------------------------

(defmethod-rsx NV4097_SET_DEPTH_TEST_ENABLE #x0A74 (value)
  (setf (gs depth test) (b2i (/= value 0))))

(defmethod-rsx NV4097_SET_DEPTH_MASK #x0A70 (value)
  (setf (gs depth write) (b2i (/= value 0))))

(defmethod-rsx NV4097_SET_DEPTH_FUNC #x0A6C (value)
  (setf (gs depth compare) (rsx->gfx compare-op value)))

(defmethod-rsx NV4097_SET_DEPTH_BOUNDS_TEST_ENABLE #x0380 (value)
  (setf (gs depth bounds-test) (b2i (/= value 0))))

(defmethod-rsx NV4097_SET_DEPTH_BOUNDS_MIN #x0384 (value)
  (setf (gs depth bounds-min) (bits-f32 value)))

(defmethod-rsx NV4097_SET_DEPTH_BOUNDS_MAX #x0388 (value)
  (setf (gs depth bounds-max) (bits-f32 value)))

(defrsx-derive rsx-derive-depth-bias ()
  "depth-bias enable from fill, line and point polygon offset enables"
  (setf (gs depth-bias enable)
        (b2i (or (/= (mreg NV4097_SET_POLY_OFFSET_FILL_ENABLE) 0)
                 (/= (mreg NV4097_SET_POLY_OFFSET_LINE_ENABLE) 0)
                 (/= (mreg NV4097_SET_POLY_OFFSET_POINT_ENABLE) 0)))))

(defmethods-rsx ((NV4097_SET_POLY_OFFSET_POINT_ENABLE #x0A60)
                 (NV4097_SET_POLY_OFFSET_LINE_ENABLE #x0A64)
                 (NV4097_SET_POLY_OFFSET_FILL_ENABLE #x0A68))
    (value)
  (rsx-derive-depth-bias rsx))

(defmethod-rsx NV4097_SET_POLYGON_OFFSET_SCALE_FACTOR #x0A78 (value)
  (setf (gs depth-bias slope) (bits-f32 value)))

(defmethod-rsx NV4097_SET_POLYGON_OFFSET_BIAS #x0A7C (value)
  "TODO: GL's bias unit; Vulkan's depends on the depth format"
  (setf (gs depth-bias constant) (bits-f32 value)))

(defmethod-rsx NV4097_SET_STENCIL_TEST_ENABLE #x0328 (value)
  (setf (gs stencil test) (b2i (/= value 0))))

;; Face 0 is the front face. Without two-sided stencil the back face uses
;; the front face's registers, so a front method sets both faces then.
(define-rsx-registers
  (NV4097_SET_STENCIL_MASK #x032C) (NV4097_SET_STENCIL_FUNC #x0330) (NV4097_SET_STENCIL_FUNC_REF #x0334)
  (NV4097_SET_STENCIL_FUNC_MASK #x0338) (NV4097_SET_STENCIL_OP_FAIL #x033C)
  (NV4097_SET_STENCIL_OP_ZFAIL #x0340) (NV4097_SET_STENCIL_OP_ZPASS #x0344)
  (NV4097_SET_TWO_SIDED_STENCIL_TEST_ENABLE #x0348)
  (NV4097_SET_BACK_STENCIL_MASK #x034C) (NV4097_SET_BACK_STENCIL_FUNC #x0350)
  (NV4097_SET_BACK_STENCIL_FUNC_REF #x0354) (NV4097_SET_BACK_STENCIL_FUNC_MASK #x0358)
  (NV4097_SET_BACK_STENCIL_OP_FAIL #x035C) (NV4097_SET_BACK_STENCIL_OP_ZFAIL #x0360)
  (NV4097_SET_BACK_STENCIL_OP_ZPASS #x0364))

(defun rsx-two-sided (rsx)
  (declare (type rsx rsx))
  (/= (mreg NV4097_SET_TWO_SIDED_STENCIL_TEST_ENABLE) 0))

;; (define-stencil-methods front back field expression-of-value): FRONT sets
;; face 0 (and face 1 unless two-sided), BACK sets face 1 when two-sided
(defmacro define-stencil-methods ((front front-address) (back back-address) field form)
  `(progn
     (defmethod-rsx ,front ,front-address (value)
       (setf (gs stencil-face 0 ,field) ,form)
       (unless (rsx-two-sided rsx)
         (setf (gs stencil-face 1 ,field) ,form)))
     (defmethod-rsx ,back ,back-address (value)
       (when (rsx-two-sided rsx)
         (setf (gs stencil-face 1 ,field) ,form)))))

(define-stencil-methods (NV4097_SET_STENCIL_MASK #x032C) (NV4097_SET_BACK_STENCIL_MASK #x034C)
  write-mask (ldb (byte 8 0) value))
(define-stencil-methods (NV4097_SET_STENCIL_FUNC #x0330) (NV4097_SET_BACK_STENCIL_FUNC #x0350)
  compare (rsx->gfx compare-op value))
(define-stencil-methods (NV4097_SET_STENCIL_FUNC_REF #x0334) (NV4097_SET_BACK_STENCIL_FUNC_REF #x0354)
  reference (ldb (byte 8 0) value))
(define-stencil-methods (NV4097_SET_STENCIL_FUNC_MASK #x0338) (NV4097_SET_BACK_STENCIL_FUNC_MASK #x0358)
  compare-mask (ldb (byte 8 0) value))
(define-stencil-methods (NV4097_SET_STENCIL_OP_FAIL #x033C) (NV4097_SET_BACK_STENCIL_OP_FAIL #x035C)
  fail-op (rsx->gfx stencil-op value))
(define-stencil-methods (NV4097_SET_STENCIL_OP_ZFAIL #x0340) (NV4097_SET_BACK_STENCIL_OP_ZFAIL #x0360)
  depth-fail-op (rsx->gfx stencil-op value))
(define-stencil-methods (NV4097_SET_STENCIL_OP_ZPASS #x0344) (NV4097_SET_BACK_STENCIL_OP_ZPASS #x0364)
  pass-op (rsx->gfx stencil-op value))

(defmethod-rsx NV4097_SET_TWO_SIDED_STENCIL_TEST_ENABLE #x0348 (value)
  "the back face from its own registers, or from the front face's"
  (let ((two (/= value 0)))
    (setf (gs stencil-face 1 write-mask)
          (ldb (byte 8 0) (if two (mreg NV4097_SET_BACK_STENCIL_MASK) (mreg NV4097_SET_STENCIL_MASK)))
          (gs stencil-face 1 compare)
          (rsx->gfx compare-op (if two (mreg NV4097_SET_BACK_STENCIL_FUNC) (mreg NV4097_SET_STENCIL_FUNC)))
          (gs stencil-face 1 reference)
          (ldb (byte 8 0) (if two (mreg NV4097_SET_BACK_STENCIL_FUNC_REF) (mreg NV4097_SET_STENCIL_FUNC_REF)))
          (gs stencil-face 1 compare-mask)
          (ldb (byte 8 0) (if two (mreg NV4097_SET_BACK_STENCIL_FUNC_MASK) (mreg NV4097_SET_STENCIL_FUNC_MASK)))
          (gs stencil-face 1 fail-op)
          (rsx->gfx stencil-op (if two (mreg NV4097_SET_BACK_STENCIL_OP_FAIL) (mreg NV4097_SET_STENCIL_OP_FAIL)))
          (gs stencil-face 1 depth-fail-op)
          (rsx->gfx stencil-op (if two (mreg NV4097_SET_BACK_STENCIL_OP_ZFAIL) (mreg NV4097_SET_STENCIL_OP_ZFAIL)))
          (gs stencil-face 1 pass-op)
          (rsx->gfx stencil-op (if two (mreg NV4097_SET_BACK_STENCIL_OP_ZPASS) (mreg NV4097_SET_STENCIL_OP_ZPASS))))))

;;; ---- alpha test, blending, colour masks, logic op --------------------------------------------------

(defmethod-rsx NV4097_SET_ALPHA_TEST_ENABLE #x0304 (value)
  (setf (gs alpha-test enable) (b2i (/= value 0))))

(defmethod-rsx NV4097_SET_ALPHA_FUNC #x0308 (value)
  (setf (gs alpha-test compare) (rsx->gfx compare-op value)))

(defmethod-rsx NV4097_SET_ALPHA_REF #x030C (value)
  "TODO: FP16 surfaces take a half float, FP32 ones a float"
  (setf (gs alpha-test reference) (rsx-unorm8 value 0)))

(defmethod-rsx NV4097_SET_BLEND_ENABLE #x0310 (value)
  (setf (gs blend 0 enable) (b2i (/= value 0))))

(defmethod-rsx NV4097_SET_BLEND_ENABLE_MRT #x036C (value)
  "bits 1..3: surfaces B C D"
  (dotimes (i 3)
    (setf (gs blend (+ i 1) enable) (rsx-bit value (+ i 1)))))

;; one equation and one set of factors for every surface: RGB in bits 0..15, alpha in 16..31
(defmethod-rsx NV4097_SET_BLEND_FUNC_SFACTOR #x0314 (value)
  (dotimes (i 4)
    (setf (gs blend i src-color) (rsx->gfx blend-factor (ldb (byte 16 0) value))
          (gs blend i src-alpha) (rsx->gfx blend-factor (ldb (byte 16 16) value)))))

(defmethod-rsx NV4097_SET_BLEND_FUNC_DFACTOR #x0318 (value)
  (dotimes (i 4)
    (setf (gs blend i dst-color) (rsx->gfx blend-factor (ldb (byte 16 0) value))
          (gs blend i dst-alpha) (rsx->gfx blend-factor (ldb (byte 16 16) value)))))

(defmethod-rsx NV4097_SET_BLEND_EQUATION #x0320 (value)
  (dotimes (i 4)
    (setf (gs blend i color-op) (rsx->gfx blend-op (ldb (byte 16 0) value))
          (gs blend i alpha-op) (rsx->gfx blend-op (ldb (byte 16 16) value)))))

(defrsx-derive rsx-derive-blend-color ()
  "A8R8G8B8 for 8-bit surfaces; R16G16 (BLEND_COLOR) + B16A16 (BLEND_COLOR2) halves for FP16 surfaces"
  (let* ((fmt (ldb (byte 5 0) (mreg NV4097_SET_SURFACE_FORMAT)))
         (c1 (mreg NV4097_SET_BLEND_COLOR))
         (c2 (mreg NV4097_SET_BLEND_COLOR2)))
    (if (or (= fmt 11) (= fmt 12))
        (setf (gs blend-constant r) (bits-f32 (bits16-f32 (ldb (byte 16 0) c1)))
              (gs blend-constant g) (bits-f32 (bits16-f32 (ldb (byte 16 16) c1)))
              (gs blend-constant b) (bits-f32 (bits16-f32 (ldb (byte 16 0) c2)))
              (gs blend-constant a) (bits-f32 (bits16-f32 (ldb (byte 16 16) c2))))
        (setf (gs blend-constant r) (rsx-unorm8 c1 16) (gs blend-constant g) (rsx-unorm8 c1 8)
              (gs blend-constant b) (rsx-unorm8 c1 0) (gs blend-constant a) (rsx-unorm8 c1 24)))))

(defmethods-rsx ((NV4097_SET_BLEND_COLOR #x031C) (NV4097_SET_BLEND_COLOR2 #x037C)) (value)
  (rsx-derive-blend-color rsx))

(defmethod-rsx NV4097_SET_COLOR_MASK #x0324 (value)
  "surface A: one byte per channel, B G R A from bit 0; the mask's bits are R G B A"
  (setf (gs blend 0 write-mask)
        (logior (b2i (/= (ldb (byte 8 16) value) 0)) (ash (b2i (/= (ldb (byte 8 8) value) 0)) 1)
                (ash (b2i (/= (ldb (byte 8 0) value) 0)) 2) (ash (b2i (/= (ldb (byte 8 24) value) 0)) 3))))

(defmethod-rsx NV4097_SET_COLOR_MASK_MRT #x0370 (value)
  "surfaces B C D: a nibble each from bit 4, A R G B from its bit 0"
  (dotimes (i 3)
    (let ((n (ldb (byte 4 (* 4 (+ i 1))) value)))
      (setf (gs blend (+ i 1) write-mask)
            (logior (rsx-bit n 1) (ash (rsx-bit n 2) 1) (ash (rsx-bit n 3) 2) (ash (rsx-bit n 0) 3))))))

(defmethod-rsx NV4097_SET_LOGIC_OP_ENABLE #x0374 (value)
  (setf (gs logic-op enable) (b2i (/= value 0))))

(defmethod-rsx NV4097_SET_LOGIC_OP #x0378 (value)
  (setf (gs logic-op op) (rsx->gfx logic-op value)))

(defmethod-rsx NV4097_SET_ANTI_ALIASING_CONTROL #x1D7C (value)
  "bit 0 multisampling (the surface format gives the count), 4 alpha to coverage, 8 alpha to one,
   16..31 the sample mask"
  (setf (gs multisample alpha-to-coverage) (rsx-bit value 4)
        (gs multisample alpha-to-one) (rsx-bit value 8)
        (gs multisample sample-mask) (ldb (byte 16 16) value)))

;;; ---- rasterisation ---------------------------------------------------------------------------------

(define-rsx-registers (NV4097_SET_CULL_FACE_ENABLE #x183C) (NV4097_SET_CULL_FACE #x1830))

(defrsx-derive rsx-derive-cull ()
  (setf (gs raster cull-mode)
        (if (= (mreg NV4097_SET_CULL_FACE_ENABLE) 0)
            (gfx-code cull-mode none)
            (rsx->gfx cull-mode (mreg NV4097_SET_CULL_FACE)))))

(defmethods-rsx ((NV4097_SET_CULL_FACE_ENABLE #x183C) (NV4097_SET_CULL_FACE #x1830)) (value)
  (rsx-derive-cull rsx))

(defmethod-rsx NV4097_SET_FRONT_FACE #x1834 (value)
  "TODO: winding as the guest's window origin sees it; a y-flipping viewport inverts it"
  (setf (gs raster front-face) (rsx->gfx front-face value)))

(defmethod-rsx NV4097_SET_FRONT_POLYGON_MODE #x1828 (value)
  (setf (gs raster polygon-mode-front) (rsx->gfx polygon-mode value)))

(defmethod-rsx NV4097_SET_BACK_POLYGON_MODE #x182C (value)
  (setf (gs raster polygon-mode-back) (rsx->gfx polygon-mode value)))

(defmethod-rsx NV4097_SET_LINE_WIDTH #x03B8 (value)
  "unsigned fixed point, 3 fraction bits"
  (setf (gs raster line-width) (/ (float (ldb (byte 29 0) value) 1.0) 8.0)))

(defmethod-rsx NV4097_SET_LINE_STIPPLE #x1DB4 (value)
  (setf (gs raster line-stipple) (rsx-bit value 0)))

(defmethod-rsx NV4097_SET_LINE_STIPPLE_PATTERN #x1DB8 (value)
  "factor in bits 0..15, pattern in 16..31"
  (setf (gs raster line-stipple-factor) (ldb (byte 16 0) value)
        (gs raster line-stipple-pattern) (ldb (byte 16 16) value)))

(defmethod-rsx NV4097_SET_SHADE_MODE #x0368 (value)
  (setf (gs raster shade-model) (rsx->gfx shade-model value)))

(defmethod-rsx NV4097_SET_POINT_SIZE #x1EE0 (value)
  (setf (gs raster point-size) (bits-f32 value)))

(defmethod-rsx NV4097_SET_ZMIN_MAX_CONTROL #x1D78 (value)
  "bits 0..3 depth clip, 4..7 depth clamp (TODO: 8..11 clip ignoring w)"
  (setf (gs raster depth-clip) (b2i (/= (ldb (byte 4 0) value) 0))
        (gs raster depth-clamp) (b2i (/= (ldb (byte 4 4) value) 0))))

(defmethod-rsx NV4097_SET_RESTART_INDEX_ENABLE #x1DAC (value)
  (setf (gs primitive restart) (b2i (/= value 0))))

(defmethod-rsx NV4097_SET_RESTART_INDEX #x1DB0 (value)
  (setf (gs primitive restart-index) value))

;;; ---- vertex arrays and the index array -------------------------------------------------------------

;; Attribute i reads array i: each array is its own vertex binding (binding
;; i), with its own stride. Array data is big-endian in guest memory.
(define-rsx-registers
  (NV4097_SET_VERTEX_DATA_ARRAY_FORMAT (#x1740 16 4) "type 0..3, size 4..7, stride 8..15, frequency 16..31")
  (NV4097_SET_VERTEX_DATA_ARRAY_OFFSET (#x1680 16 4) "offset 0..30, location 31")
  (NV4097_SET_VERTEX_DATA_BASE_OFFSET #x1738 "added to every array's offset"))

(defmethod-rsx NV4097_SET_VERTEX_DATA_ARRAY_FORMAT (#x1740 16 4) (value i)
  (let ((type (ldb (byte 4 0) value)) (size (ldb (byte 4 4) value)))
    (setf (gs vertex-attribute i enable) (b2i (/= size 0))
          (gs vertex-attribute i binding) i
          (gs vertex-attribute i format) (rsx-vertex-format-code type size)
          (gs vertex-attribute i offset) 0
          (gs vertex-binding i stride) (ldb (byte 8 8) value)
          (gs vertex-buffer i frequency) (ldb (byte 16 16) value)
          (gs vertex-binding i input-rate) (gfx-code input-rate vertex))
    (let ((n 0))
      (dotimes (a 16)
        (unless (= (ldb (byte 4 4) (mreg NV4097_SET_VERTEX_DATA_ARRAY_FORMAT a)) 0)
          (setq n (+ a 1))))
      (setf (gs vertex-binding count) n))))

(defmethod-rsx NV4097_SET_FREQUENCY_DIVIDER_OPERATION #x1FC0 (value)
  "bit i: array i reads element (vertex mod frequency), else (vertex / frequency)"
  (dotimes (i 16)
    (setf (gs vertex-buffer i modulo) (ldb (byte 1 i) value))))

(defun rsx-vertex-component-bytes (rsx i)
  "the size of one component of array I (big-endian in memory), 0 when the array is off;
   a CMP array (one packed 32-bit word) counts as one component of 4 bytes"
  (declare (type rsx rsx) (type u8 i))
  (let ((format (mreg NV4097_SET_VERTEX_DATA_ARRAY_FORMAT i)))
    (if (= (ldb (byte 4 4) format) 0)
        0
        (case (ldb (byte 4 0) format) ((1 3 5) 2) ((2 6) 4) ((4 7) 1) (otherwise 0)))))

(defun rsx-vertex-element-bytes (rsx i)
  "the size of one element (vertex) of array I"
  (declare (type rsx rsx) (type u8 i))
  (let ((format (mreg NV4097_SET_VERTEX_DATA_ARRAY_FORMAT i)))
    (if (= (ldb (byte 4 0) format) 6)
        4
        (* (rsx-vertex-component-bytes rsx i) (ldb (byte 4 4) format)))))

(defrsx-derive rsx-derive-array-address ((i u8))
  "the guest address of array I"
  (let ((offset (mreg NV4097_SET_VERTEX_DATA_ARRAY_OFFSET i)))
    (setf (gs vertex-buffer i address)
          (rsx-address rsx (ldb (byte 1 31) offset)
                       (wrap 32 (+ (ldb (byte 31 0) offset) (mreg NV4097_SET_VERTEX_DATA_BASE_OFFSET)))))))

(defmethod-rsx NV4097_SET_VERTEX_DATA_ARRAY_OFFSET (#x1680 16 4) (value i)
  (rsx-derive-array-address rsx i))

(defmethod-rsx NV4097_SET_VERTEX_DATA_BASE_OFFSET #x1738 (value)
  (dotimes (i 16)
    (rsx-derive-array-address rsx i)))

(define-rsx-registers (NV4097_SET_INDEX_ARRAY_ADDRESS #x181C)
  (NV4097_SET_INDEX_ARRAY_DMA #x1820 "location 0..3, type 4..11: 0 u32, 1 u16"))

(defrsx-derive rsx-derive-index ()
  (let ((dma (mreg NV4097_SET_INDEX_ARRAY_DMA)))
    (setf (gs index address) (rsx-address rsx (ldb (byte 4 0) dma) (mreg NV4097_SET_INDEX_ARRAY_ADDRESS))
          (gs index type) (if (= (ldb (byte 8 4) dma) 0) (gfx-code index-type uint32) (gfx-code index-type uint16)))))

(defmethods-rsx ((NV4097_SET_INDEX_ARRAY_ADDRESS #x181C) (NV4097_SET_INDEX_ARRAY_DMA #x1820)) (value)
  (rsx-derive-index rsx))

;;; ---- draws -----------------------------------------------------------------------------------------

;; SET_BEGIN_END(primitive) opens a batch, SET_BEGIN_END(0) closes it. In
;; between, each DRAW_ARRAYS / DRAW_INDEX_ARRAY value is a range of up to
;; 256 vertices (or indices): first in bits 0..23, count - 1 in 24..31.
;; Contiguous ranges are one primitive stream (a long strip is sent as
;; several ranges), so they make one draw; a gap starts another.

(defun rsx-note-zpass (rsx)
  "record a draw toward the ZPASS pixel count when occlusion counting is enabled"
  (declare (type rsx rsx))
  (when (/= (mreg NV4097_SET_ZPASS_PIXEL_COUNT_ENABLE) 0)
    (let ((area (wrap 32 (* (ldb (byte 16 16) (mreg NV4097_SET_SURFACE_CLIP_HORIZONTAL))
                            (ldb (byte 16 16) (mreg NV4097_SET_SURFACE_CLIP_VERTICAL))))))
      (setf (rsx-report-zpass rsx) (wrap 32 (+ (rsx-report-zpass rsx) (if (= area 0) 1 area))))))
  nil)

(defun rsx-flush-draw (rsx)
  "the collected range, if any, as a draw (gated by conditional rendering)"
  (declare (type rsx rsx))
  (when (= (rsx-draw-open rsx) 1)
    (let ((gfx (rsx-gfx rsx)))
      (when (= (rsx-render-enabled rsx) 1)
        (gfx-draw gfx (rsx-draw-kind rsx) (rsx-draw-count rsx) 1 (rsx-draw-first rsx)
                  (if (= (rsx-draw-kind rsx) (gfx-code draw-kind indexed))
                      (ldb (byte 20 0) (mreg NV4097_SET_VERTEX_DATA_BASE_INDEX))
                      0)
                  0)
        (rsx-note-zpass rsx)
        (setf (rsx-draws rsx) (wrap 32 (+ (rsx-draws rsx) 1)))
        (when (= (rsx-first-draw rsx) 0) (setf (rsx-first-draw rsx) (wrap 32 (+ (rsx-flips rsx) 1))))
        (rsx-stream-note-draw rsx (rsx-draw-count rsx))
        (rsx-event rsx +rsx-event-draw+)))
    (setf (rsx-draw-open rsx) 0))
  nil)

(defun rsx-flush-immediate (rsx)
  "the collected run of immediate vertices, if any, as a direct draw from 0; RSX-IMMEDIATE-COUNT
   is its vertex count while its event runs"
  (declare (type rsx rsx))
  (unless (= (rsx-immediate-count rsx) 0)
    (when (= (rsx-render-enabled rsx) 1)
      (unless (= (rsx-immediate-lost rsx) 0)
        (host-write-string "rsx: a run of ")
        (host-write-udec (+ (rsx-immediate-count rsx) (rsx-immediate-lost rsx)))
        (host-write-string " immediate vertices: the first ") (host-write-udec (rsx-immediate-count rsx))
        (host-write-string " are drawn, the store holds no more")
        (host-newline))
      (gfx-draw (rsx-gfx rsx) (gfx-code draw-kind direct) (rsx-immediate-count rsx) 1 0 0 0)
      (rsx-note-zpass rsx)
      (setf (rsx-draws rsx) (wrap 32 (+ (rsx-draws rsx) 1)))
      (when (= (rsx-first-draw rsx) 0) (setf (rsx-first-draw rsx) (wrap 32 (+ (rsx-flips rsx) 1))))
      (rsx-stream-note-draw rsx (rsx-immediate-count rsx))
      (rsx-event rsx +rsx-event-draw+))
    (setf (rsx-immediate-count rsx) 0 (rsx-immediate-lost rsx) 0))
  nil)

;; ARRAY_ELEMENT16 / ARRAY_ELEMENT32: indices into the arrays in the command's words, two a word (the low
;; half first) or one. A run of them is one indexed draw, in order with the batch's ranges: the RSX keeps
;; them in memory the machine gives it (RSX-ELEMENT-BASE), so a presenter reads them as it reads an index
;; array, of 32-bit indices, and the batch's own array is as it was after the draw. The base index
;; (SET_VERTEX_DATA_BASE_INDEX) is added to them as to an array's. The order of the halves and that a
;; word outside a batch does nothing follow RPCS3 (NV47/HW/nv4097.cpp set_array_element16, [RPCS3] in
;; docs/refs.md) and PSL1GHT's rsxDrawInlineIndexArray16, which sends an odd count's first index alone.
;; The restart index is compared with all 32 bits here, as with an array of 32-bit indices: with a restart
;; index of #xFFFFFFFF an #xFFFF of ARRAY_ELEMENT16 is a vertex, where a 16-bit array's would restart. What
;; the RSX does with it is not known *(unverified)*.

(defmacro rsx-elements-max () 65536)

(defun rsx-flush-elements (rsx)
  "the collected run of immediate indices, if any, as an indexed draw"
  (declare (type rsx rsx))
  (unless (= (rsx-element-count rsx) 0)
    (unless (= (rsx-element-lost rsx) 0)
      (host-write-string "rsx: a run of ")
      (host-write-udec (+ (rsx-element-count rsx) (rsx-element-lost rsx)))
      (host-write-string " immediate indices: the first ") (host-write-udec (rsx-element-count rsx))
      (host-write-string " are drawn, the store holds no more")
      (host-newline))
    (let* ((gfx (rsx-gfx rsx)) (address (gs index address)) (type (gs index type)))
      (setf (gs index address) (rsx-element-base rsx) (gs index type) (gfx-code index-type uint32)
            (rsx-draw-open rsx) 1 (rsx-draw-kind rsx) (gfx-code draw-kind indexed)
            (rsx-draw-first rsx) 0 (rsx-draw-count rsx) (rsx-element-count rsx))
      (rsx-flush-draw rsx)
      (setf (gs index address) address (gs index type) type
            (rsx-element-count rsx) 0 (rsx-element-lost rsx) 0)))
  nil)

(defun rsx-element (rsx index)
  "INDEX, at the end of the run"
  (declare (type rsx rsx) (type u32 index))
  (let ((n (rsx-element-count rsx)))
    (when (= n 0)                              ; a range or immediate vertices before it are drawn first
      (rsx-flush-draw rsx)
      (rsx-flush-immediate rsx))
    (if (< n (rsx-elements-max))
        (progn (mem-write 32 (+ (rsx-element-base rsx) (* 4 n)) index)
               (setf (rsx-element-count rsx) (+ n 1)))
        (setf (rsx-element-lost rsx) (wrap 32 (+ (rsx-element-lost rsx) 1)))))
  nil)

(defun rsx-elements-p (rsx value)
  "T when a batch is open and the machine gave memory for immediate indices; none given is said, once, with VALUE"
  (declare (type rsx rsx) (type u32 value))
  (cond ((= (mreg NV4097_SET_BEGIN_END) 0) nil)
        ((/= (rsx-element-base rsx) 0) t)
        (t (unless (logbitp 1 (rsx-immediate-gaps rsx))
             (setf (rsx-immediate-gaps rsx) (logior (rsx-immediate-gaps rsx) 2))
             (host-write-string "rsx: NV4097_ARRAY_ELEMENT ") (host-write-hex value 8)
             (host-write-string " at flip ") (host-write-udec (rsx-flips rsx))
             (host-write-string ": this machine gives the RSX no memory for immediate indices, none is drawn (said once)")
             (host-newline))
           nil)))

(defun rsx-add-range (rsx kind value)
  (declare (type rsx rsx) (type u8 kind) (type u32 value))
  (rsx-flush-elements rsx)
  (rsx-flush-immediate rsx)                    ; immediate vertices before it are drawn first
  (let ((first (ldb (byte 24 0) value)) (count (+ (ldb (byte 8 24) value) 1)))
    (if (and (= (rsx-draw-open rsx) 1) (= (rsx-draw-kind rsx) kind)
             (= (+ (rsx-draw-first rsx) (rsx-draw-count rsx)) first))
        (setf (rsx-draw-count rsx) (wrap 32 (+ (rsx-draw-count rsx) count)))
        (progn
          (rsx-flush-draw rsx)
          (setf (rsx-draw-open rsx) 1 (rsx-draw-kind rsx) kind
                (rsx-draw-first rsx) first (rsx-draw-count rsx) count))))
  nil)

(defmethod-rsx NV4097_SET_BEGIN_END #x1808 (value)
  "a primitive (CELL_GCM_PRIMITIVE_) begins a batch; 0 ends it and draws its ranges, its immediate
   vertices or its immediate indices"
  (if (= value 0)
      (progn (rsx-inline-end rsx) (rsx-flush-draw rsx) (rsx-flush-immediate rsx) (rsx-flush-elements rsx))
      (progn (setf (rsx-inline-fill rsx) 0)
             (setf (gs primitive topology) (rsx->gfx topology value)))))

(defmethod-rsx NV4097_DRAW_ARRAYS #x1814 (value)
  (rsx-add-range rsx (gfx-code draw-kind direct) value))

(defmethod-rsx NV4097_DRAW_INDEX_ARRAY #x1824 (value)
  (rsx-add-range rsx (gfx-code draw-kind indexed) value))

;;; ---- immediate vertex data -------------------------------------------------------------------------

;; Each attribute has a current value, four floats in the SET_VERTEX_DATA4F_M registers: what an
;; attribute with no array reads (src/isel/rsxvkvx.lisp). The other SET_VERTEX_DATA*_M methods are
;; other encodings of it: their components as floats, the ones they lack (0, 0, 0, 1). Between
;; SET_BEGIN_END(primitive) and SET_BEGIN_END(0), the write that completes attribute 0 also makes a
;; vertex of the 16 current values; a run of them is a draw of its own, in order with the batch's
;; ranges. As RPCS3 decodes them (rpcs3/Emu/RSX/NV47/HW/nv4097.h set_vertex_data_impl,
;; NV47/HW/common.cpp push_vertex_data; [RPCS3] in docs/refs.md): a word of two 16-bit
;; components has component 0 in its low half, a word of four bytes component 0 in its low byte,
;; and DATA3F_M takes four words for each attribute, the fourth unused.

(defmacro rsx-immediate-vertices () 1024)    ; RSX-IMMEDIATE holds 1024 vertices of 64 words

(defun rsx-immediate-slot (rsx)
  "a vertex at the end of the run, the 16 attributes' current values -> its first word in
   RSX-IMMEDIATE, #xFFFFFFFF when the store is full (the vertex is counted as lost)"
  (declare (type rsx rsx))
  (rsx-flush-draw rsx)                         ; a range or indices before it are drawn first
  (rsx-flush-elements rsx)
  (let ((n (rsx-immediate-count rsx)))
    (if (< n (rsx-immediate-vertices))
        (progn
          (dotimes (w 64)
            (setf (aref (rsx-immediate rsx) (+ (* 64 n) w)) (mreg NV4097_SET_VERTEX_DATA4F_M w)))
          (setf (rsx-immediate-count rsx) (+ n 1))
          (* 64 n))
        (progn (setf (rsx-immediate-lost rsx) (wrap 32 (+ (rsx-immediate-lost rsx) 1)))
               #xFFFFFFFF))))

(defun rsx-immediate-vertex (rsx)
  "a vertex of the 16 attributes' current values, at the end of the run"
  (declare (type rsx rsx))
  (rsx-immediate-slot rsx)
  nil)

(defun rsx-attribute-put (rsx i k bits)
  "component K of attribute I's current value: the float BITS"
  (declare (type rsx rsx) (type u32 i k bits))
  (setf (mreg NV4097_SET_VERTEX_DATA4F_M (+ (* 4 i) k)) bits)
  nil)

(defun rsx-attribute-written (rsx i n last)
  "after a write of attribute I by a method of N components: the components past N (0, 0, 0, 1);
   in a batch, a vertex when LAST is 1 (the write completes the attribute) and I is 0"
  (declare (type rsx rsx) (type u32 i n last))
  (loop for k of-type u32 from n below 4
        do (rsx-attribute-put rsx i k (if (= k 3) #x3F800000 0)))
  (when (and (= i 0) (= last 1) (/= (mreg NV4097_SET_BEGIN_END) 0))
    (rsx-immediate-vertex rsx))
  nil)

(defun rsx-short-float (h scaled)
  "the signed 16-bit H as float bits; SCALED 1: over 32767, and at least -1 (SNORM)"
  (declare (type u32 h scaled))
  (let ((x (float (sext 16 h) 1.0)))
    (f32-bits (if (= scaled 1) (max -1.0 (/ x 32767.0)) x))))

(defmethod-rsx NV4097_SET_VERTEX_DATA1F_M (#x1E40 16 4) (value i)
  "attribute I: (x, 0, 0, 1)"
  (rsx-attribute-put rsx i 0 value)
  (rsx-attribute-written rsx i 1 1))

(defmethod-rsx NV4097_SET_VERTEX_DATA2F_M (#x1880 32 4) (value i)
  "two words for each attribute: (x, y, 0, 1)"
  (rsx-attribute-put rsx (ash i -1) (logand i 1) value)
  (rsx-attribute-written rsx (ash i -1) 2 (logand i 1)))

(defmethod-rsx NV4097_SET_VERTEX_DATA3F_M (#x1500 64 4) (value i)
  "four words for each attribute, the fourth unused: (x, y, z, 1)"
  (when (< (logand i 3) 3)
    (rsx-attribute-put rsx (ash i -2) (logand i 3) value)
    (rsx-attribute-written rsx (ash i -2) 3 (b2i (= (logand i 3) 2)))))

(defmethod-rsx NV4097_SET_VERTEX_DATA4F_M (#x1C00 64 4) (value i)
  "four words for each attribute: the current value itself, stored by the write"
  (rsx-attribute-written rsx (ash i -2) 4 (b2i (= (logand i 3) 3))))

(defmethod-rsx NV4097_SET_VERTEX_DATA2S_M (#x1900 16 4) (value i)
  "one word for each attribute, two signed shorts: (x, y, 0, 1)"
  (rsx-attribute-put rsx i 0 (rsx-short-float (ldb (byte 16 0) value) 0))
  (rsx-attribute-put rsx i 1 (rsx-short-float (ldb (byte 16 16) value) 0))
  (rsx-attribute-written rsx i 2 1))

(defmethod-rsx NV4097_SET_VERTEX_DATA4S_M (#x1980 32 4) (value i)
  "two words for each attribute, two signed shorts in each: (x, y) then (z, w)"
  (rsx-attribute-put rsx (ash i -1) (* 2 (logand i 1)) (rsx-short-float (ldb (byte 16 0) value) 0))
  (rsx-attribute-put rsx (ash i -1) (+ 1 (* 2 (logand i 1))) (rsx-short-float (ldb (byte 16 16) value) 0))
  (rsx-attribute-written rsx (ash i -1) 4 (logand i 1)))

(defmethod-rsx NV4097_SET_VERTEX_DATA_SCALED4S_M (#x0A80 32 4) (value i)
  "as DATA4S_M, each short over 32767 (SNORM)"
  (rsx-attribute-put rsx (ash i -1) (* 2 (logand i 1)) (rsx-short-float (ldb (byte 16 0) value) 1))
  (rsx-attribute-put rsx (ash i -1) (+ 1 (* 2 (logand i 1))) (rsx-short-float (ldb (byte 16 16) value) 1))
  (rsx-attribute-written rsx (ash i -1) 4 (logand i 1)))

(defmethod-rsx NV4097_SET_VERTEX_DATA4UB_M (#x1940 16 4) (value i)
  "one word for each attribute, four unsigned bytes over 255"
  (dotimes (k 4)
    (rsx-attribute-put rsx i k (f32-bits (rsx-unorm8 value (* 8 k)))))
  (rsx-attribute-written rsx i 4 1))

;; INLINE_ARRAY: vertices in the arrays' formats, one after another in the command's words,
;; big-endian as in memory. Each array that is on takes, in index order, its components' bytes:
;; three 16-bit components take 8, three bytes 4, a CMP word 4 (RPCS3's
;; get_vertex_type_size_on_host, rpcs3/Emu/RSX/Utils/rsx_utils.cpp; Core/RSXDrawCommands.cpp
;; counts every array that is on); an attribute with no array takes its current value. Each
;; complete vertex joins the run of immediate vertices.

(defun rsx-inline-size (rsx i)
  "the bytes array I takes in an inline vertex, 0 when it is off or its type has no format"
  (declare (type rsx rsx) (type u32 i))
  (let* ((format (mreg NV4097_SET_VERTEX_DATA_ARRAY_FORMAT i))
         (type (ldb (byte 4 0) format)) (n (ldb (byte 4 4) format)))
    (cond ((= n 0) 0)
          ((= type 6) 4)
          ((or (= type 4) (= type 7)) (if (= n 3) 4 n))
          ((= type 2) (* 4 n))
          ((or (= type 1) (= type 3) (= type 5)) (if (= n 3) 8 (* 2 n)))
          (t (unless (logbitp 2 (rsx-immediate-gaps rsx))
               (setf (rsx-immediate-gaps rsx) (logior (rsx-immediate-gaps rsx) 4))
               (host-write-string "rsx: vertex array ") (host-write-udec i)
               (host-write-string " has type ") (host-write-udec type)
               (host-write-string ", which no format has: inline vertices take its attribute's current value")
               (host-newline))
             0))))

(defun rsx-inline-stride (rsx)
  "the bytes of one inline vertex"
  (declare (type rsx rsx))
  (let ((s 0))
    (dotimes (i 16 s)
      (setq s (+ s (rsx-inline-size rsx i))))))

(defun rsx-inline-u16 (rsx o)
  (declare (type rsx rsx) (type u32 o))
  (logior (ash (aref (rsx-inline-bytes rsx) o) 8) (aref (rsx-inline-bytes rsx) (+ o 1))))

(defun rsx-inline-u32 (rsx o)
  (declare (type rsx rsx) (type u32 o))
  (logior (ash (rsx-inline-u16 rsx o) 16) (rsx-inline-u16 rsx (+ o 2))))

(defun rsx-snorm-float (v bits)
  "the BITS-bit signed field V as float bits: over 2^(BITS-1) - 1, and at least -1"
  (declare (type u32 v bits))
  (let ((x (if (logbitp (- bits 1) v) (- (float v 1.0) (float (ash 1 bits) 1.0)) (float v 1.0))))
    (f32-bits (max -1.0 (/ x (float (- (ash 1 (- bits 1)) 1) 1.0))))))

(defun rsx-inline-component (rsx type o k)
  "component K, as float bits, of an attribute of TYPE whose bytes begin at O; a CMP word has
   x in its low 11 bits, then y (11), z (10), as format.lisp reads a CMP array"
  (declare (type rsx rsx) (type u32 type o k))
  (case type
    (1 (rsx-short-float (rsx-inline-u16 rsx (+ o (* 2 k))) 1))
    (2 (rsx-inline-u32 rsx (+ o (* 4 k))))
    (3 (bits16-f32 (rsx-inline-u16 rsx (+ o (* 2 k)))))
    (4 (f32-bits (/ (float (aref (rsx-inline-bytes rsx) (+ o k)) 1.0) 255.0)))
    (5 (rsx-short-float (rsx-inline-u16 rsx (+ o (* 2 k))) 0))
    (6 (let ((w (rsx-inline-u32 rsx o)))
         (case k (0 (rsx-snorm-float (ldb (byte 11 0) w) 11)) (1 (rsx-snorm-float (ldb (byte 11 11) w) 11))
           (otherwise (rsx-snorm-float (ldb (byte 10 22) w) 10)))))
    (otherwise (f32-bits (float (aref (rsx-inline-bytes rsx) (+ o k)) 1.0)))))   ; UB256

(defun rsx-inline-vertex (rsx)
  "the vertex the inline bytes begin with, at the end of the run"
  (declare (type rsx rsx))
  (let ((base (rsx-immediate-slot rsx)) (o 0))
    (declare (type u32 o))
    (unless (= base #xFFFFFFFF)
      (dotimes (i 16)
        (let ((size (rsx-inline-size rsx i)))
          (unless (= size 0)
            (let* ((format (mreg NV4097_SET_VERTEX_DATA_ARRAY_FORMAT i))
                   (type (ldb (byte 4 0) format)) (n (if (= type 6) 3 (ldb (byte 4 4) format))))
              (dotimes (k 4)
                (setf (aref (rsx-immediate rsx) (+ base (* 4 i) k))
                      (cond ((< k n) (rsx-inline-component rsx type o k))
                            ((= k 3) #x3F800000)
                            (t 0))))
              (setq o (+ o size)))))))
    nil))

(defmethod-rsx NV4097_INLINE_ARRAY #x1818 (value)
  "four more bytes of inline vertices; each vertex they complete joins the run"
  (let ((stride (rsx-inline-stride rsx)) (f (rsx-inline-fill rsx)))
    (declare (type u32 f))
    (if (= stride 0)
        (unless (logbitp 0 (rsx-immediate-gaps rsx))
          (setf (rsx-immediate-gaps rsx) (logior (rsx-immediate-gaps rsx) 1))
          (host-write-string "rsx: NV4097_INLINE_ARRAY ") (host-write-hex value 8)
          (host-write-string " at flip ") (host-write-udec (rsx-flips rsx))
          (host-write-string " with no vertex array on: its words make no vertex (said once)")
          (host-newline))
        (progn
          (dotimes (b 4)
            (setf (aref (rsx-inline-bytes rsx) (+ f b)) (ldb (byte 8 (- 24 (* 8 b))) value)))
          (setq f (+ f 4))
          (loop while (>= f stride)
                do (rsx-inline-vertex rsx)
                   (dotimes (b (- f stride))
                     (setf (aref (rsx-inline-bytes rsx) b) (aref (rsx-inline-bytes rsx) (+ b stride))))
                   (setq f (- f stride)))
          (setf (rsx-inline-fill rsx) f)))))

(defun rsx-inline-end (rsx)
  "at the end of a batch: inline bytes short of a vertex are said, and dropped"
  (declare (type rsx rsx))
  (unless (= (rsx-inline-fill rsx) 0)
    (host-write-string "rsx: a batch's INLINE_ARRAY words end ") (host-write-udec (rsx-inline-fill rsx))
    (host-write-string " bytes into a vertex of ") (host-write-udec (rsx-inline-stride rsx))
    (host-write-string ": those bytes make no vertex")
    (host-newline)
    (setf (rsx-inline-fill rsx) 0))
  nil)

(defmethod-rsx NV4097_ARRAY_ELEMENT16 #x180C (value)
  "two indices into the arrays, the low half first"
  (when (rsx-elements-p rsx value)
    (rsx-element rsx (ldb (byte 16 0) value))
    (rsx-element rsx (ldb (byte 16 16) value))))

(defmethod-rsx NV4097_ARRAY_ELEMENT32 #x1810 (value)
  "an index into the arrays"
  (when (rsx-elements-p rsx value)
    (rsx-element rsx value)))

;;; ---- clears ----------------------------------------------------------------------------------------

(defmethod-rsx NV4097_CLEAR_SURFACE #x1D94 (value)
  "bit 0 depth, 1 stencil, 4..7 R G B A of every active colour surface; within the scissor (and
   the clear rectangle when one is set), to the clear values (colour A8R8G8B8, depth Z24 or Z16
   below stencil S8)"
  ;; the area: the scissor rectangle, as RPCS3's VKGSRender::clear does
  ;; (rpcs3/Emu/RSX/VK/VKGSRender.cpp, [RPCS3] in docs/refs.md); within the clear rectangle
  ;; when one is set (unverified: RPCS3 ignores the clear rectangle)
  (let* ((h (mreg NV4097_SET_CLEAR_RECT_HORIZONTAL)) (v (mreg NV4097_SET_CLEAR_RECT_VERTICAL))
         (sx (max 0 (gs scissor 0 x))) (sy (max 0 (gs scissor 0 y)))
         (x (if (= (ldb (byte 16 16) h) 0) sx (max sx (ldb (byte 16 0) h))))
         (y (if (= (ldb (byte 16 16) v) 0) sy (max sy (ldb (byte 16 0) v))))
         (x2 (if (= (ldb (byte 16 16) h) 0) (+ sx (gs scissor 0 width))
                 (min (+ sx (gs scissor 0 width)) (+ (ldb (byte 16 0) h) (ldb (byte 16 16) h)))))
         (y2 (if (= (ldb (byte 16 16) v) 0) (+ sy (gs scissor 0 height))
                 (min (+ sy (gs scissor 0 height)) (+ (ldb (byte 16 0) v) (ldb (byte 16 16) v)))))
         (w (max 0 (- x2 x))) (ht (max 0 (- y2 y)))
         (c (mreg NV4097_SET_COLOR_CLEAR_VALUE)) (zs (mreg NV4097_SET_ZSTENCIL_CLEAR_VALUE))
         (mask (ldb (byte 4 4) value))
         (targets (rsx-surface-targets (mreg NV4097_SET_SURFACE_COLOR_TARGET)))
         (z24 (= (ldb (byte 3 5) (mreg NV4097_SET_SURFACE_FORMAT)) 2))
         (depth (if z24
                    (/ (float (ldb (byte 24 8) zs) 1.0) 16777215.0)
                    (/ (float (ldb (byte 16 0) zs) 1.0) 65535.0)))
         (stencil (if z24 (ldb (byte 8 0) zs) 0)))
    (unless (= mask 0)
      (dotimes (i 4)
        (when (logbitp i targets)
          (gfx-clear-masked gfx 1 i mask (rsx-unorm8 c 16) (rsx-unorm8 c 8) (rsx-unorm8 c 0) (rsx-unorm8 c 24)
                            0.0 0 x y w ht)
          (setf (rsx-clears rsx) (wrap 32 (+ (rsx-clears rsx) 1)))
          (rsx-stream-note-clear rsx w ht 4)
          (rsx-event rsx +rsx-event-clear+))))
    (let ((aspects (logior (ash (rsx-bit value 0) 1) (ash (rsx-bit value 1) 2))))
      (unless (= aspects 0)
        (gfx-clear gfx aspects 0 0.0 0.0 0.0 0.0 depth stencil x y w ht)
        (setf (rsx-clears rsx) (wrap 32 (+ (rsx-clears rsx) 1)))
        (rsx-stream-note-clear rsx w ht 4)
        (rsx-event rsx +rsx-event-clear+)))))

;;; ---- programs --------------------------------------------------------------------------------------

;; Programs are recorded as identities (decoding them to SPIR-V is later):
;; the fragment program by its guest address, the vertex program by the
;; upload count and its start slot.

(defmethod-rsx NV4097_SET_SHADER_PROGRAM #x08E4 (value)
  "location + 1 in bits 0..1, the offset of the fragment program above"
  (setf (gs program (gfx-code shade-stage fragment) identity)
        (if (= (ldb (byte 2 0) value) 0) 0
            (rsx-address rsx (- (ldb (byte 2 0) value) 1) (logand value #xFFFFFFFC)))))

(define-rsx-registers (NV4097_SET_TRANSFORM_PROGRAM_START #x1EA0))

(defrsx-derive rsx-derive-vertex-program ()
  (setf (gs program (gfx-code shade-stage vertex) identity)
        (logior (ash (rsx-program-uploads rsx) 16) (ldb (byte 16 0) (mreg NV4097_SET_TRANSFORM_PROGRAM_START)))))

(defmethod-rsx NV4097_SET_TRANSFORM_PROGRAM_START #x1EA0 (value)
  (rsx-derive-vertex-program rsx))

(defmethod-rsx NV4097_SET_TRANSFORM_PROGRAM (#x0B80 32 4) (value i)
  "word I mod 4 of the instruction at the load slot; the slot advances after word 3"
  (let ((load (mreg NV4097_SET_TRANSFORM_PROGRAM_LOAD)))
    (when (< load (floor (rsx-program-words) 4))
      (setf (aref (rsx-program rsx) (+ (* load 4) (logand i 3))) value)
      (when (= (logand i 3) 3)
        (setf (mreg NV4097_SET_TRANSFORM_PROGRAM_LOAD) (+ load 1)))
      (setf (rsx-program-uploads rsx) (wrap 32 (+ (rsx-program-uploads rsx) 1))
            (rsx-prog-serial rsx) (rsx-next-prog-serial))
      (rsx-derive-vertex-program rsx))))

(defmethod-rsx NV4097_SET_TRANSFORM_CONSTANT (#x1F00 32 4) (value i)
  "word I from the constant at the load index (the index does not advance)"
  (let ((word (+ (* (mreg NV4097_SET_TRANSFORM_CONSTANT_LOAD) 4) i)))
    (when (< word (rsx-constant-words))
      (setf (aref (rsx-constants rsx) word) value
            (rsx-const-gen rsx) (wrap 32 (+ (rsx-const-gen rsx) 1))
            (rsx-const-serial rsx) (rsx-next-const-serial)))))

;;; ---- semaphores ------------------------------------------------------------------------------------

(defun rsx-semaphore-4097 (rsx)
  (declare (type rsx rsx))
  (rsx-address rsx (mreg NV4097_SET_CONTEXT_DMA_SEMAPHORE) (mreg NV4097_SET_SEMAPHORE_OFFSET)))

(defmethod-rsx NV4097_TEXTURE_READ_SEMAPHORE_RELEASE #x1D74 (value)
  "once the textures read so far are fetched: the value at the semaphore"
  (let ((addr (rsx-semaphore-4097 rsx)))
    (rsx-with-label (rsx (mreg NV4097_SET_CONTEXT_DMA_SEMAPHORE) (mreg NV4097_SET_SEMAPHORE_OFFSET) addr)
      (rsx-tell addr value)
      (rsx-stream-note-signal rsx +rsx-q-3d+ addr value))))

(defmethod-rsx NV4097_BACK_END_WRITE_SEMAPHORE_RELEASE #x1D70 (value)
  "once everything before is written: the value, bytes 0 and 2 swapped, at the semaphore"
  (let ((addr (rsx-semaphore-4097 rsx))
        (swapped (logior (logand value #xFF00FF00) (ash (ldb (byte 8 0) value) 16) (ldb (byte 8 16) value))))
    (setf (rsx-sync-addr rsx) 0)
    (rsx-event rsx +rsx-event-sync+)
    (rsx-with-label (rsx (mreg NV4097_SET_CONTEXT_DMA_SEMAPHORE) (mreg NV4097_SET_SEMAPHORE_OFFSET) addr)
      (rsx-tell addr swapped)
      (rsx-stream-note-signal rsx +rsx-q-3d+ addr swapped))))

;;; ---- reports ------------------------------------------------------------------------------------
;;;; GET_REPORT writes a 16-byte report: the time (u64), the value (u32), 0
;;;; (u32), at the offset in its low 24 bits of the report location
;;;; (SET_CONTEXT_DMA_REPORT); its type is the top byte (RPCS3's rsx
;;;; methods, facts only). The RSX here draws nothing itself, so an occlusion
;;;; query (type 1, the samples that passed the depth test since
;;;; CLEAR_REPORT_VALUE) answers that every sample of the surface passed:
;;;; a game then draws what it would have culled, never culls what it should
;;;; draw. The other types (ZCULL statistics) answer 0. The time is the
;;;; commands processed so far: it only grows.

(defconstant rsx-report-zpass 1)

(defmethod-rsx NV4097_CLEAR_REPORT_VALUE #x17C8 (value)
  "reset the report counter of type VALUE (1 zpass pixel count, 2/3 zcull statistics)"
  (if (= value rsx-report-zpass)
      (setf (rsx-report-zpass rsx) 0)
      (setf (rsx-report-zcull rsx) 0)))

(defmethod-rsx NV4097_GET_REPORT #x1800 (value)
  "the report of type (VALUE >> 24) at offset (VALUE & 0xFFFFFF) of the report location"
  (let ((a (rsx-address rsx (mreg NV4097_SET_CONTEXT_DMA_REPORT) (ldb (byte 24 0) value)))
        (kind (ldb (byte 8 24) value)))
    (unless (= a 0)
      (mem-write 64 a (rsx-commands rsx))
      (mem-write 32 (+ a 8)
                 (cond ((= kind rsx-report-zpass)
                        (if (/= (rsx-report-zpass rsx) 0)
                            (rsx-report-zpass rsx)
                            (if (/= (mreg NV4097_SET_ZPASS_PIXEL_COUNT_ENABLE) 0)
                                (* (ldb (byte 16 16) (mreg NV4097_SET_SURFACE_CLIP_HORIZONTAL))
                                   (ldb (byte 16 16) (mreg NV4097_SET_SURFACE_CLIP_VERTICAL)))
                                0)))
                       ((/= (mreg NV4097_SET_ZCULL_STATS_ENABLE) 0) (rsx-report-zcull rsx))
                       (t 0)))
      (mem-write 32 (+ a 12) 0))))

(defmethod-rsx NV4097_SET_RENDER_ENABLE #x1E98 (value)
  "conditional rendering: mode (bits 24..31) 1 unconditional (CELL_GCM_TRUE), 2 conditional (CELL_GCM_CONDITIONAL) iff report at offset (0..23) is non-zero"
  (let ((mode (ldb (byte 8 24) value))
        (off (ldb (byte 24 0) value)))
    (cond ((= mode 1) (setf (rsx-render-enabled rsx) 1))
          ((= mode 2)
           (let ((a (rsx-address rsx (mreg NV4097_SET_CONTEXT_DMA_REPORT) off)))
             (setf (rsx-render-enabled rsx)
                   (if (= a 0) 1 (b2i (/= (mem-read 32 (wrap 32 (+ a 8))) 0)))))))))

;;; ---- sync, cache invalidation, notify, object & auxiliary state decoders ---------------------------

(defmethod-rsx NV4097_NOTIFY #x0104 (value)
  "write a 16-byte completion notification to NV4097_SET_CONTEXT_DMA_NOTIFIES"
  (rsx-dma-notify rsx (mreg NV4097_SET_CONTEXT_DMA_NOTIFIES)))

(defmethod-rsx NV4097_WAIT_FOR_IDLE #x0110 (value)
  "flush any open draws and ensure preceding writes complete"
  (rsx-flush-draw rsx)
  (rsx-flush-immediate rsx)
  (rsx-stream-note-idle rsx))

(defmethods-rsx ((NV4097_SET_OBJECT #x0000) (NV4097_NO_OPERATION #x0100) (NV4097_PM_TRIGGER #x0140)
                 (NV4097_INVALIDATE_ZCULL #x0234) (NV4097_ZCULL_SYNC #x0A1C)
                 (NV4097_CLEAR_ZCULL_SURFACE #x1438) (NV4097_SET_PERFORMANCE_PARAMS #x1450)
                 (NV4097_INVALIDATE_VERTEX_CACHE_FILE #x1710) (NV4097_INVALIDATE_VERTEX_FILE #x1714)
                 (NV4097_PIPE_NOP #x1718) (NV4097_INVALIDATE_L2 #x1FD8))
    (value)
  "pipeline synchronization, cache/ZCULL invalidation, object bind, and NOP/perf hints")

(defun rsx-clip-min (rsx)
  "near depth clip plane (NV4097_SET_CLIP_MIN, float)"
  (declare (type rsx rsx))
  (bits-f32 (mreg NV4097_SET_CLIP_MIN)))

(defun rsx-clip-max (rsx)
  "far depth clip plane (NV4097_SET_CLIP_MAX, float)"
  (declare (type rsx rsx))
  (bits-f32 (mreg NV4097_SET_CLIP_MAX)))

(defun rsx-shader-window-height (rsx)
  "fragment shader window height (bits 0..11 of NV4097_SET_SHADER_WINDOW)"
  (declare (type rsx rsx))
  (ldb (byte 12 0) (mreg NV4097_SET_SHADER_WINDOW)))

(defun rsx-shader-window-origin (rsx)
  "fragment shader window origin: 0 bottom-left, 1 top-left (bits 12..15 of NV4097_SET_SHADER_WINDOW)"
  (declare (type rsx rsx))
  (ldb (byte 4 12) (mreg NV4097_SET_SHADER_WINDOW)))

(defun rsx-shader-window-pixel-center (rsx)
  "fragment shader pixel centre mode: 0 half-integer, 1 integer (bits 16..19 of NV4097_SET_SHADER_WINDOW)"
  (declare (type rsx rsx))
  (ldb (byte 4 16) (mreg NV4097_SET_SHADER_WINDOW)))

(defun rsx-window-clip-contains (rsx x y)
  "1 when pixel (X, Y) passes the 8 window clip rectangles (NV4097_SET_WINDOW_CLIP_*)"
  (declare (type rsx rsx) (type u16 x y))
  (let ((exclusive (/= (mreg NV4097_SET_WINDOW_CLIP_TYPE) 0))
        (any-rect 0) (hit 0))
    (declare (type u1 any-rect hit))
    (dotimes (i 8)
      (let* ((h (mreg NV4097_SET_WINDOW_CLIP_HORIZONTAL i))
             (v (mreg NV4097_SET_WINDOW_CLIP_VERTICAL i))
             (x0 (ldb (byte 16 0) h)) (x1 (ldb (byte 16 16) h))
             (y0 (ldb (byte 16 0) v)) (y1 (ldb (byte 16 16) v)))
        (when (and (> x1 x0) (> y1 y0))
          (setq any-rect 1)
          (when (and (<= x0 x) (< x x1) (<= y0 y) (< y y1))
            (setq hit 1)))))
    (if (= any-rect 0) 1 (if exclusive (logxor 1 hit) hit))))

(defun rsx-configure-vp-shade (rsx sh)
  "copy vertex program static control registers (branch bits, execution mode, timeout, const limits) onto SH"
  (declare (type rsx rsx) (type shade sh))
  (let ((mode (mreg NV4097_SET_TRANSFORM_EXECUTION_MODE))
        (timeout (mreg NV4097_SET_TRANSFORM_TIMEOUT))
        (limits (mreg NV4097_SET_INDEXED_CONSTANT_READ_LIMITS)))
    (declare (ignorable mode timeout limits))
    (setf (sh-branch-bits sh) (mreg NV4097_SET_TRANSFORM_BRANCH_BITS)))
  nil)

(defun rsx-shader-control-regs (rsx)
  "packed fragment shader control and packer words (NV4097_SET_SHADER_CONTROL, NV4097_SET_SHADER_PACKER)"
  (declare (type rsx rsx))
  (logior (mreg NV4097_SET_SHADER_CONTROL) (ash (mreg NV4097_SET_SHADER_PACKER) 32)))

(defun rsx-srgb-output-p (rsx)
  "1 when NV4097_SET_SHADER_PACKER encodes linear RGB fragment outputs to sRGB: packer non-zero,
   16-bit fragment exports (not #x40), and an integer colour surface (not W16Z16Y16X16, W32Z32Y32X32 or X32)"
  (declare (type rsx rsx))
  (let ((fmt (ldb (byte 5 0) (mreg NV4097_SET_SURFACE_FORMAT))))
    (if (and (/= (mreg NV4097_SET_SHADER_PACKER) 0)
             (not (logtest (mreg NV4097_SET_SHADER_CONTROL) #x40))
             (/= fmt 11) (/= fmt 12) (/= fmt 13))
        1
        0)))

(defun rsx-attrib-routing-mask (rsx)
  "combined vertex/fragment attribute routing summary (input/output masks, color, texcoord, uclip)"
  (declare (type rsx rsx))
  (logior (mreg NV4097_SET_VERTEX_ATTRIB_INPUT_MASK)
          (ash (mreg NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK) 16)
          (logand (logior (mreg NV4097_SET_ATTRIB_COLOR)
                          (mreg NV4097_SET_ATTRIB_TEX_COORD)
                          (mreg NV4097_SET_ATTRIB_TEX_COORD_EX)
                          (mreg NV4097_SET_ATTRIB_UCLIP0)
                          (mreg NV4097_SET_ATTRIB_UCLIP1))
                  0)))

(defun rsx-fog-mode (rsx)
  "fixed-function fog equation (NV4097_SET_FOG_MODE)"
  (declare (type rsx rsx))
  (mreg NV4097_SET_FOG_MODE))

(defun rsx-fog-param (rsx i)
  "fixed-function fog parameter I (0..1, float, NV4097_SET_FOG_PARAMS)"
  (declare (type rsx rsx) (type u8 i))
  (bits-f32 (mreg NV4097_SET_FOG_PARAMS (logand i 1))))

(defun rsx-point-sprite-control (rsx)
  "point sprite/center/params control word (NV4097_SET_POINT_SPRITE_CONTROL, _CENTER_MODE, _PARAMS_ENABLE)"
  (declare (type rsx rsx))
  (logior (mreg NV4097_SET_POINT_SPRITE_CONTROL)
          (ash (b2i (/= (mreg NV4097_SET_POINT_PARAMS_ENABLE) 0)) 24)
          (ash (ldb (byte 4 0) (mreg NV4097_SET_POINT_CENTER_MODE)) 25)))

(defun rsx-polygon-stipple-bit (rsx x y)
  "1 when pixel (X, Y) passes the 32x32 polygon stipple pattern (NV4097_SET_POLYGON_STIPPLE*)"
  (declare (type rsx rsx) (type u32 x y))
  (if (= (mreg NV4097_SET_POLYGON_STIPPLE) 0)
      1
      (ldb (byte 1 (logand x 31)) (mreg NV4097_SET_POLYGON_STIPPLE_PATTERN (logand y 31)))))

(defun rsx-user-clip-plane-mode (rsx plane)
  "clip mode (0 disabled, 1 less, 2 greater) for user clip plane PLANE (0..5), with clip-id test bit"
  (declare (type rsx rsx) (type u8 plane))
  (let ((mode (ldb (byte 4 (* 4 (min plane 5))) (mreg NV4097_SET_USER_CLIP_PLANE_CONTROL))))
    (logior mode (ash (b2i (/= (mreg NV4097_SET_CLIP_ID_TEST_ENABLE) 0)) 4))))

(defun rsx-zcull-config (rsx)
  "packed ZCULL/SCULL and surface compression configuration word"
  (declare (type rsx rsx))
  (logior (ldb (byte 8 0) (mreg NV4097_SET_ZCULL_EN))
          (ash (ldb (byte 8 0) (mreg NV4097_SET_ZCULL_CONTROL0)) 8)
          (ash (ldb (byte 8 0) (mreg NV4097_SET_ZCULL_CONTROL1)) 16)
          (ash (ldb (byte 4 0) (mreg NV4097_SET_SCULL_CONTROL)) 24)
          (ash (ldb (byte 4 0) (mreg NV4097_SET_SURFACE_COMPRESSION)) 28)))

(defun rsx-tex-coord-extra (rsx i)
  "per-unit texture coordinate, cylindrical wrap, aniso spread and color-key registers for unit I"
  (declare (type rsx rsx) (type u8 i))
  (let ((wrap0 (mreg NV4097_SET_CYLINDRICAL_WRAP))
        (wrap1 (mreg NV4097_SET_CYLINDRICAL_WRAP1))
        (tc (if (< i 10) (mreg NV4097_SET_TEX_COORD_CONTROL i) 0))
        (aniso (mreg NV4097_SET_ANISO_SPREAD (logand i 15)))
        (ck (mreg NV4097_SET_COLOR_KEY_COLOR (logand i 15))))
    (declare (ignorable wrap0 wrap1 aniso ck))
    tc))

(defun rsx-raster-misc-flags (rsx)
  "packed fixed-function raster/lighting enable flags (dither, line/poly smooth, specular, two-side, flat, edge, reduce-dst, no-paranoid)"
  (declare (type rsx rsx))
  (logior (b2i (/= (mreg NV4097_SET_DITHER_ENABLE) 0))
          (ash (b2i (/= (mreg NV4097_SET_LINE_SMOOTH_ENABLE) 0)) 1)
          (ash (b2i (/= (mreg NV4097_SET_POLY_SMOOTH_ENABLE) 0)) 2)
          (ash (b2i (/= (mreg NV4097_SET_SPECULAR_ENABLE) 0)) 3)
          (ash (b2i (/= (mreg NV4097_SET_TWO_SIDE_LIGHT_EN) 0)) 4)
          (ash (b2i (/= (mreg NV4097_SET_FLAT_SHADE_OP) 0)) 5)
          (ash (b2i (/= (mreg NV4097_SET_EDGE_FLAG) 0)) 6)
          (ash (b2i (/= (mreg NV4097_SET_REDUCE_DST_COLOR) 0)) 7)
          (ash (b2i (/= (mreg NV4097_SET_NO_PARANOID_TEXTURE_FETCHES) 0)) 8)))

(defun rsx-3d-context-dma (rsx which)
  "read NV4097 auxiliary context DMA handle WHICH (0 A, 1 B, 2 state, 3 vertex-A, 4 vertex-B, 5 clip-id, 6 cull-data)"
  (declare (type rsx rsx) (type u8 which))
  (case which
    (0 (mreg NV4097_SET_CONTEXT_DMA_A))
    (1 (mreg NV4097_SET_CONTEXT_DMA_B))
    (2 (mreg NV4097_SET_CONTEXT_DMA_STATE))
    (3 (mreg NV4097_SET_CONTEXT_DMA_VERTEX_A))
    (4 (mreg NV4097_SET_CONTEXT_DMA_VERTEX_B))
    (5 (mreg NV4097_SET_CONTEXT_DMA_CLIP_ID))
    (otherwise (mreg NV4097_SET_CONTEXT_DMA_CULL_DATA))))
