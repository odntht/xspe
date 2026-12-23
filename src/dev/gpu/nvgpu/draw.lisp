;;;; draw.lisp - the 3D engine's registers as the abstract graphics state, and its draws and clears as events.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;; Ported from ScarletNX's src/nx/gpu/maxwell/draw_state.c (cmp_op,
;;;; stencil_op, blend_factor, blend_op, mx_draw_dynamic, mx_draw_viewports,
;;;; mx_draw_programs, mx_draw_vertex_format, mx_draw_blend,
;;;; mx_draw_raster_key, mx_draw_targets, mx_draw_vertex_buffers,
;;;; mx_draw_index, mx_draw_fixed, mx_draw_clear), engines.c (draw_begin,
;;;; draw_end, the one-method draws, render_enable_update) and maxwell3d.c
;;;; (topology_of, r3d_draw, r3d_clear) ([SCARLETNX]), which are ported from
;;;; Eden (src/video_core/engines/maxwell_3d.cpp, draw_manager.cpp):
;;;; SPDX-FileCopyrightText: Copyright 2026 Eden Emulator Project
;;;; SPDX-FileCopyrightText: Copyright 2023 yuzu Emulator Project
;;;; SPDX-FileCopyrightText: Copyright 2018 yuzu Emulator Project
;;;; (Eden's code is GPL-2.0-or-later.)
;;;;
;;;; The 3D engine's registers are its state. At each draw and each clear,
;;;; the parts of the abstract graphics state (src/core/gfx.lisp,
;;;; docs/gfx.md) that they make are derived from the registers of the
;;;; channel that draws, into the one state *MX-GFX*. Then the draw or the
;;;; clear is an operation of that state (GFX-DRAW, GFX-CLEAR-MASKED), and
;;;; (MX-EVENT CH KIND) is called while the state is that of the event.
;;;; MX-EVENT does nothing here: a consumer (the Switch machine's
;;;; src/sys/nx/gpudraw.lisp, over the presenter) or a test defines it again.
;;;;
;;;; The registers, by the class header's names ([OPENGPUDOC] clb197.h):
;;;;
;;;;   targets     SET_CT_SELECT: the count and, for each slot, the target
;;;;               registers (SET_COLOR_TARGET_*(j)) it takes; the address,
;;;;               width (a pitch linear target's row bytes), height, format,
;;;;               memory (block height and depth, the layout) and third
;;;;               dimension. SET_ZT_*: the depth target, on with SET_ZT_SELECT
;;;;   viewports   SET_VIEWPORT_SCALE_*, _OFFSET_*, _COORDINATE_SWIZZLE (16),
;;;;               SET_VIEWPORT_SCALE_OFFSET (the transform), SET_VIEWPORT_Z_CLIP
;;;;               (z from -w or from 0), SET_SCISSOR_* (16), the surface clip
;;;;   raster      SET_RASTER_ENABLE, OGL_SET_CULL, OGL_SET_CULL_FACE,
;;;;               OGL_SET_FRONT_FACE, SET_WINDOW_ORIGIN, SET_FRONT_POLYGON_MODE
;;;;               and _BACK_, the line widths, SET_PROVOKING_VERTEX,
;;;;               SET_POINT_SIZE, SET_VIEWPORT_CLIP_CONTROL (the depth clip and
;;;;               clamp), SET_POLY_OFFSET_*, SET_DEPTH_BIAS and its slope and
;;;;               clamp
;;;;   tests       the depth test, write, function and bounds; the stencil test
;;;;               of both faces (two-sided, or the back the front's); the alpha
;;;;               test
;;;;   colour      SET_BLEND(i), SET_BLEND_STATE_PER_TARGET with the targets'
;;;;               own equations or the common ones, SET_CT_WRITE (one for all
;;;;               with SET_SINGLE_CT_WRITE_CONTROL), the blend constant, the
;;;;               logic operation; SET_ANTI_ALIAS (the samples), the sample
;;;;               masks, SET_ANTI_ALIAS_ALPHA_CONTROL
;;;;   input       SET_VERTEX_ATTRIBUTE_A(i), SET_VERTEX_STREAM_*(s), the index
;;;;               buffer (SET_INDEX_BUFFER_A to _F, DRAW_INDEX_BUFFER), the
;;;;               primitive restart, SET_PATCH
;;;;   programs    SET_PROGRAM_REGION_A/B plus SET_PIPELINE_PROGRAM(j) of the
;;;;               slots that SET_PIPELINE_SHADER(j) enables
;;;;
;;;; Encodings. A compare function, a stencil operation, a blend factor and
;;;; a blend operation each come in the header's two numberings, OGL_* and
;;;; D3D_*, both taken (MX-NAMES-FUNCTION, by the names of the header's
;;;; values).
;;;; A value the header does not name is counted in *MX-ODD-VALUES* and
;;;; said once with both the value given and the fallback in effect
;;;; (always, zero, one, add, triangle-list, or BEGIN's topology).
;;;;
;;;; The formats. The abstract state holds texel format codes: fmtgfx.lisp
;;;; describes each colour, depth and vertex format of the header as a
;;;; DEFTEXFMT, and MX-COLOR-TEXFMT, MX-ZETA-TEXFMT and MX-VERTEX-TEXFMT turn
;;;; the registers' codes into them (a vertex attribute's: its type in bits
;;;; 8:6, its size code in bits 5:0, R and B swapped in bit 9). A target whose
;;;; format has no description is refused (format 0), and an active vertex
;;;; attribute with one is off; each is counted and said once.
;;;;
;;;; The layouts. A pitch linear target lies in rows PITCH bytes apart
;;;; (LINEAR). A block linear one (BLOCK-LINEAR, gob.lisp) has TILE-MODE: log2
;;;; of its block's GOBs high in bits 3:0, deep in bits 7:4; PITCH is its row
;;;; bytes (the width in pixels times the format's bytes). The depth target
;;;; is always block linear.
;;;;
;;;; The viewports. With the transform on, viewport j is x = offset - scale
;;;; and width = 2 scale (each of x, y), the signs kept (a negative scale is
;;;; a flip). Depth: from 0, MIN-DEPTH = offset z and MAX-DEPTH = offset z +
;;;; scale z; from -w (RASTER DEPTH-NEGATIVE-ONE), offset z - scale z and
;;;; offset z + scale z. A swizzle that is the identity but for -y flips y
;;;; (y moves to y + height, the height negated); another swizzle is not
;;;; described yet (counted, said once; the identity is used). With the
;;;; transform off, positions are pixels: every viewport is the surface clip,
;;;; depth 0 to 1, as Eden takes it. A lower-left window origin is
;;;; COORDINATES ORIGIN-BOTTOM with the surface clip's height; FLIP-Y reverses
;;;; the front face. Scissor j is its rectangle when enabled, else 0 0 65536
;;;; 65536 (the 16-bit coordinates' range).
;;;;
;;;; The pass is the surface clip (SET_SURFACE_CLIP_HORIZONTAL and
;;;; _VERTICAL), with colour target 0's layers (or the depth target's).
;;;;
;;;; The programs. The abstract state has a vertex and a fragment program:
;;;; slot 1 (VERTEX) and slot 5 (PIXEL), each the code region plus its
;;;; offset, 0 when the slot is off. Slot 0 (NVN's VertexA, with slot 1 its
;;;; VertexB) is the vertex stage's PREFIX: it runs first, in the same
;;;; stage (step 9f). Slots 2, 3 and 4 have no place there yet: a draw with
;;;; one on is counted and said once.
;;;; The textures and samplers (the header pools, which a program's handles
;;;; index) and the constant buffers are not derived yet.
;;;;
;;;; Vertex input: the 16 streams are the bindings and the buffers (the
;;;; limit is the last byte: size = limit - start + 1). Attributes 0 to 15
;;;; are the abstract state's 16; one of 16 to 31 that is active is counted
;;;; and said once.
;;;;
;;;; The draws (Eden's DrawManager, as ScarletNX has it):
;;;;
;;;;   * BEGIN: its INSTANCE_ID FIRST starts the channel's instance count at
;;;;     0, SUBSEQUENT adds 1, UNCHANGED keeps it
;;;;   * END: a draw of BEGIN's topology: of DRAW_INDEX_BUFFER's count of
;;;;     indices from SET_INDEX_BUFFER_F (indexed, vertex offset
;;;;     SET_GLOBAL_BASE_VERTEX_INDEX), which END then sets to 0, when it is
;;;;     not 0; else of DRAW_VERTEX_ARRAY's count from SET_VERTEX_ARRAY_START
;;;;   * DRAW_VERTEX_ARRAY_BEGIN_END_INSTANCE_FIRST and _SUBSEQUENT, and
;;;;     DRAW_INDEX_BUFFER32/16/8_BEGIN_END_INSTANCE_FIRST and _SUBSEQUENT: a
;;;;     whole draw in one word (its first, count and topology), the instance
;;;;     count started or moved on. The index type is the index buffer's
;;;;     (SET_INDEX_BUFFER_E), as Eden and ScarletNX take it
;;;;   * each draw is one instance, SET_GLOBAL_BASE_INSTANCE_INDEX plus the
;;;;     instance count: ScarletNX joins the instances of equal draws into one
;;;;     draw (Eden's deferred draw). The maintainer chose (PR #228, question
;;;;     3) that equal draws are never merged by hand: ctil merges them later
;;;;   * SET_PRIMITIVE_TOPOLOGY replaces the draw's topology when
;;;;     SET_PRIMITIVE_TOPOLOGY_CONTROL says so: each value by its name
;;;;
;;;; A draw with inline indices (the DRAW_INLINE_INDEX methods) is not
;;;; described yet: the methods are counted (*MX-UNRUN*) and named once, and
;;;; their END draws the vertex range, as with no inline index.
;;;;
;;;; CLEAR_SURFACE: a clear of colour slot MRT_SELECT's channels (R G B A
;;;; enables), the depth, the stencil (with front SET_STENCIL_MASK when
;;;; RESPECT_STENCIL_MASK), to SET_COLOR_CLEAR_VALUE,
;;;; SET_Z_CLEAR_VALUE, SET_STENCIL_CLEAR_VALUE, on array layer
;;;; RT_ARRAY_INDEX, in the surface clip cut by the clear rectangle,
;;;; scissor 0 (when enabled) and viewport 0's clip, as
;;;; SET_CLEAR_SURFACE_CONTROL selects them. ScarletNX cuts by scissor 0
;;;; only.
;;;;
;;;; The render enable: SET_RENDER_ENABLE_OVERRIDE (always, never) or
;;;; SET_RENDER_ENABLE_C: true, false, CONDITIONAL (both words of the 8 bytes
;;;; at SET_RENDER_ENABLE_A/B not 0), RENDER_IF_EQUAL and _NOT_EQUAL (the 8
;;;; bytes there against the 8 bytes 16 further on). A draw or a clear with
;;;; rendering off is counted (*MX-RENDER-OFF*), and no event comes.

(in-package :dev.gpu.nvgpu)

;;; ---- the header's values by name, at build time ----------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun mx-value-of (engine method field name)
    "the value NAME of FIELD of METHOD (an integer), from the class tables"
    (let ((v (find (symbol-name name) (cdddr (mx-field-find engine method field))
                   :key (lambda (x) (symbol-name (first x))) :test #'string=)))
      (unless v (error "~S ~A ~A has no value ~A" engine method field name))
      (second v)))

  (defun mx-values-of (engine method field)
    "the ((name value) ...) of FIELD of METHOD"
    (cdddr (mx-field-find engine method field))))

(defmacro mx-value-case (engine method field value &body clauses)
  "CASE on VALUE, a value of FIELD of METHOD, with keys by the header's names: each clause ((NAME...) FORM...), the
   last (OTHERWISE FORM...)"
  `(case ,value
     ,@(mapcar (lambda (c)
                 (if (and (symbolp (car c)) (string= (symbol-name (car c)) "OTHERWISE"))
                     c
                     `(,(mapcar (lambda (n) (mx-value-of engine method field n)) (car c)) ,@(cdr c))))
               clauses)))

;; the methods that share a value table: the first one's table is named in the descriptions below
(eval-when (:compile-toplevel :load-toplevel :execute)
  (dolist (g '((set-depth-func set-alpha-func set-stencil-func set-back-stencil-func)
               (set-stencil-op-fail set-stencil-op-zfail set-stencil-op-zpass set-back-stencil-op-fail
                set-back-stencil-op-zfail set-back-stencil-op-zpass)
               (set-blend-color-source-coeff set-blend-color-dest-coeff set-blend-alpha-source-coeff
                set-blend-alpha-dest-coeff set-blend-per-target-color-source-coeff
                set-blend-per-target-color-dest-coeff set-blend-per-target-alpha-source-coeff
                set-blend-per-target-alpha-dest-coeff)
               (set-blend-color-op set-blend-alpha-op set-blend-per-target-color-op set-blend-per-target-alpha-op)
               (set-front-polygon-mode set-back-polygon-mode)))
    (dolist (m (rest g))
      ;; each value of M is the one of that name in the first (the destination factors lack D3D's BOTH* two)
      (dolist (x (mx-values-of :3d m 'v))
        (unless (member x (mx-values-of :3d (first g) 'v) :test #'equal)
          (error "the value ~A of ~A is not that of ~A" x m (first g))))))
  ;; the begin methods' topologies are BEGIN's
  (dolist (m '(draw-vertex-array-begin-end-instance-first draw-index-buffer32-begin-end-instance-first))
    (unless (equal (mx-values-of :3d 'begin 'op) (mx-values-of :3d m 'topology))
      (error "the topologies of ~A differ from BEGIN's" m))))

;;; ---- the state, the event, the counts ---------------------------------------------------------------------------

(defconstant +mx-event-draw+ 1)
(defconstant +mx-event-clear+ 2)
(defconstant +mx-event-launch+ 3)       ; compute.lisp
(defconstant +mx-event-draw-texture+ 4) ; DRAW_TEXTURE (0x420..0x42B)
(defconstant +mx-scissor-full+ #x10000) ; a scissor that is off: the 16-bit coordinates' range

(declaim (type gfx *mx-gfx*)
         (type (simple-array (unsigned-byte 32) (128)) *mx-instance*)
         (type (unsigned-byte 64) *mx-draws* *mx-clears* *mx-render-off* *mx-odd-values* *mx-undrawn*))
(defparameter *mx-gfx* (make-gfx))      ; the state of the event that comes: one, derived again at each
(defparameter *mx-instance* (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mx-draws* 0)             ; draws made
(defparameter *mx-clears* 0)            ; clears made
(defparameter *mx-render-off* 0)        ; draws and clears with rendering off
(defparameter *mx-odd-values* 0)        ; register values the header does not name, counted and said once with the value given and the fallback in effect
(defparameter *mx-undrawn* 0)           ; draws and clears with a part the abstract state has no place for

(declaim (notinline mx-event))
(defun mx-event (ch kind)
  "a draw (+MX-EVENT-DRAW+), a clear (+MX-EVENT-CLEAR+), a compute launch (+MX-EVENT-LAUNCH+), or a
   texture draw (+MX-EVENT-DRAW-TEXTURE+) of channel CH, with *MX-GFX* its state: a consumer defines this again"
  (declare (type (unsigned-byte 32) ch) (type (unsigned-byte 8) kind) (ignorable ch kind))
  nil)

(declaim (notinline mx-show))
(defun mx-show (gva width height)
  "the display shows the colour target the GPU drew at GVA, WIDTH x HEIGHT (GVA 0: black) -> 1 when it was shown,
   0 when black: a consumer defines this again (src/sys/nx/gpudraw.lisp); with none, nothing is shown"
  (declare (type (unsigned-byte 64) gva) (type (unsigned-byte 32) width height) (ignorable gva width height))
  0)

(declaim (notinline mx-show-buffer))
(defun mx-show-buffer (cpu-addr width height pitch layout block-height-log2 format
                       crop-l crop-t crop-r crop-b transform cpu-bytes)
  "the display shows the frame buffer at CPU-ADDR (WIDTH x HEIGHT, row stride PITCH, LAYOUT, BLOCK-HEIGHT-LOG2,
   NvColorFormat FORMAT, crop CROP-L..CROP-B, NvTransform TRANSFORM, CPU-BYTES readable bytes; CPU-ADDR 0: none)
   -> 1 when a colour target of this GPU or a guest frame buffer was shown, else 0: a consumer defines this
   again (src/sys/nx/gpudraw.lisp)"
  (declare (type (unsigned-byte 64) cpu-addr)
           (type (unsigned-byte 32) width height pitch layout block-height-log2 format
                 crop-l crop-t crop-r crop-b transform cpu-bytes)
           (ignorable cpu-addr width height pitch layout block-height-log2 format
                      crop-l crop-t crop-r crop-b transform cpu-bytes))
  0)

(defun mx-say-topology (code)
  "print the canonical TOPOLOGY name of CODE"
  (declare (type (unsigned-byte 8) code))
  (cond ((= code (gfx-code topology point-list)) (host-write-string "point-list"))
        ((= code (gfx-code topology line-list)) (host-write-string "line-list"))
        ((= code (gfx-code topology line-loop)) (host-write-string "line-loop"))
        ((= code (gfx-code topology line-strip)) (host-write-string "line-strip"))
        ((= code (gfx-code topology triangle-list)) (host-write-string "triangle-list"))
        ((= code (gfx-code topology triangle-strip)) (host-write-string "triangle-strip"))
        ((= code (gfx-code topology triangle-fan)) (host-write-string "triangle-fan"))
        ((= code (gfx-code topology quad-list)) (host-write-string "quad-list"))
        ((= code (gfx-code topology quad-strip)) (host-write-string "quad-strip"))
        ((= code (gfx-code topology polygon)) (host-write-string "polygon"))
        ((= code (gfx-code topology line-list-with-adjacency)) (host-write-string "line-list-with-adjacency"))
        ((= code (gfx-code topology line-strip-with-adjacency)) (host-write-string "line-strip-with-adjacency"))
        ((= code (gfx-code topology triangle-list-with-adjacency)) (host-write-string "triangle-list-with-adjacency"))
        ((= code (gfx-code topology triangle-strip-with-adjacency)) (host-write-string "triangle-strip-with-adjacency"))
        ((= code (gfx-code topology patch-list)) (host-write-string "patch-list"))
        (t (host-write-string "triangle-list")))
  nil)

(defun mx-odd-value (what v fb)
  "a register value no header names: counted, the first of each kind said with the value given and the fallback in effect"
  (declare (type (unsigned-byte 8) what fb) (type (unsigned-byte 32) v))
  (setq *mx-odd-values* (+ *mx-odd-values* 1))
  (when (mx-say-once (if (< what 5) (+ 32 what) 61))
    (case what
      (0 (say 0 "maxwell: a compare function 0x" (hex v 4)
              " is no value the class header names: using always"))
      (1 (say 0 "maxwell: a stencil operation 0x" (hex v 4)
              " is no value the class header names: using zero"))
      (2 (say 0 "maxwell: a blend factor 0x" (hex v 4)
              " is no value the class header names: using one"))
      (3 (say 0 "maxwell: a blend operation 0x" (hex v 4)
              " is no value the class header names: using add"))
      (4 (say 0 "maxwell: a topology 0x" (hex v 4)
              " is no value the class header names: using triangle-list"))
      (otherwise
       (say-on 0 "maxwell: a primitive topology 0x" (hex v 4)
               " is no value the class header names: using BEGIN's topology ")
       (when (>= *fmt-verbose* 0)
         (mx-say-topology fb)
         (host-newline)))))
  nil)

(defun mx-undrawn (what)
  "a part of a draw or a clear that the abstract state has no place for yet: counted, each said once"
  (declare (type (unsigned-byte 8) what))
  (setq *mx-undrawn* (+ *mx-undrawn* 1))
  (when (mx-say-once (if (< what 5) (+ 37 what) 47))
    (case what
      (0 (say 0 "maxwell: a draw with program slot 2, 3 or 4 on: the abstract state has the vertex and pixel"
              " stages only"))
      (1 (say 0 "maxwell: a draw with vertex attributes 16 to 31 active: the abstract state has 16"))
      (2 (say 0 "maxwell: a viewport swizzle other than +x +y +z +w or +x -y +z +w: it is taken as +x +y +z +w"))
      (3 (say 0 "maxwell: a clear of a layer other than 0, or with the stencil mask kept: the clear has no place"
              " for it"))
      (4 (say 0 "maxwell: a colour or depth target of a format with no description (fmtgfx.lisp): it is refused"))
      (otherwise (say 0 "maxwell: a vertex attribute of a format with no description (fmtgfx.lisp): it is off"))))
  nil)

;;; ---- the encodings ----------------------------------------------------------------------------------------------

(mx-names-function compare-op "a compare function, either numbering, as the canonical COMPARE-OP")
(mx-names-function stencil-op "a stencil operation, either numbering, as the canonical STENCIL-OP")
(mx-names-function blend-factor "a blend factor, either numbering, as the canonical BLEND-FACTOR")
(mx-names-function blend-op "a blend operation, either numbering, as the canonical BLEND-OP")

(defun mx-topology (op)
  "a draw's topology (BEGIN's OP, a one-method draw's TOPOLOGY) as the canonical TOPOLOGY"
  (declare (type (unsigned-byte 32) op))
  (mx-value-case :3d begin op op
    ((points) (gfx-code topology point-list))
    ((lines) (gfx-code topology line-list))
    ((line-loop) (gfx-code topology line-loop))
    ((line-strip) (gfx-code topology line-strip))
    ((triangles) (gfx-code topology triangle-list))
    ((triangle-strip) (gfx-code topology triangle-strip))
    ((triangle-fan) (gfx-code topology triangle-fan))
    ((quads) (gfx-code topology quad-list))
    ((quad-strip) (gfx-code topology quad-strip))
    ((polygon) (gfx-code topology polygon))
    ((linelist-adjcy) (gfx-code topology line-list-with-adjacency))
    ((linestrip-adjcy) (gfx-code topology line-strip-with-adjacency))
    ((trianglelist-adjcy) (gfx-code topology triangle-list-with-adjacency))
    ((trianglestrip-adjcy) (gfx-code topology triangle-strip-with-adjacency))
    ((patch) (gfx-code topology patch-list))
    (otherwise (mx-odd-value 4 op 0) (gfx-code topology triangle-list))))

(defun mx-draw-topology (ch op)
  "the topology of a draw with OP: SET_PRIMITIVE_TOPOLOGY's in its place when SET_PRIMITIVE_TOPOLOGY_CONTROL says
   so, each value by its name (ScarletNX's topology_of takes the low 4 bits of the legacy values it does not list)"
  (declare (type (unsigned-byte 32) ch op))
  (let ((o (mxf :3d set-primitive-topology v (reg-3d ch set-primitive-topology))))
    (declare (type (unsigned-byte 32) o))
    (if (or (mx-is :3d set-primitive-topology-control override use-topology-in-begin-methods
                   (reg-3d ch set-primitive-topology-control))
            (= o 0))
        (mx-topology op)
        (mx-value-case :3d set-primitive-topology v o
          ((pointlist legacy-points) (gfx-code topology point-list))
          ((linelist legacy-indexedlinelist legacy-linelist legacy-linelist-imm legacy-indexedlinelist2)
           (gfx-code topology line-list))
          ((linestrip legacy-linestrip legacy-indexedlinestrip) (gfx-code topology line-strip))
          ((trianglelist legacy-indexedtrianglelist legacy-trianglelist legacy-indexedtrianglelist2)
           (gfx-code topology triangle-list))
          ((trianglestrip legacy-trianglestrip legacy-indexedtrianglestrip) (gfx-code topology triangle-strip))
          ((legacy-trianglefan legacy-indexedtrianglefan legacy-trianglefan-imm) (gfx-code topology triangle-fan))
          ((linelist-adjcy) (gfx-code topology line-list-with-adjacency))
          ((linestrip-adjcy) (gfx-code topology line-strip-with-adjacency))
          ((trianglelist-adjcy) (gfx-code topology triangle-list-with-adjacency))
          ((trianglestrip-adjcy) (gfx-code topology triangle-strip-with-adjacency))
          ((patchlist) (gfx-code topology patch-list))
          (otherwise (let ((fb (mx-topology op)))
                       (declare (type (unsigned-byte 8) fb))
                       (mx-odd-value 5 o fb)
                       fb))))))

(defun mx-samples (mode)
  "the samples of a pixel in sample layout MODE (SET_ANTI_ALIAS's names: AxB, A x B samples; the D3D and VC
   variants place them elsewhere)"
  (declare (type (unsigned-byte 32) mode))
  (mx-value-case :3d set-anti-alias samples mode
    ((mode-1x1) 1)
    ((mode-2x1 mode-2x1-d3d) 2)
    ((mode-2x2 mode-2x2-vc-4 mode-2x2-vc-12) 4)
    ((mode-4x2 mode-4x2-d3d mode-4x2-vc-8 mode-4x2-vc-24) 8)
    ((mode-4x4) 16)
    (otherwise 1)))

(defmacro mx-f32 (form) `(bits-f32 ,form))
(defmacro mx-addr (hi lo) `(logior (ash (logand ,hi #xFF) 32) ,lo))

;;; ---- the derivation ---------------------------------------------------------------------------------------------

(defun mx-derive-targets (ch gfx)
  "the colour and depth targets and the pass"
  (declare (type (unsigned-byte 32) ch) (type gfx gfx))
  (let* ((ctl (reg-3d ch set-ct-select)) (n (min 8 (mxf :3d set-ct-select target-count ctl))))
    (declare (type (unsigned-byte 32) ctl n))
    (dotimes (i 8)
      (let* ((s (logand (ash ctl (- (+ 4 (* 3 i)))) 7))
             (fmt (mxf :3d set-color-target-format v (reg-3d ch set-color-target-format s)))
             (mem (reg-3d ch set-color-target-memory s))
             (bytes (mx-color-bytes fmt)) (code (mx-color-texfmt fmt))
             (linear (mx-is :3d set-color-target-memory layout pitch mem))
             (w (mxf :3d set-color-target-width v (reg-3d ch set-color-target-width s))))
        (declare (type (unsigned-byte 32) s fmt mem bytes code w))
        (when (and (< i n) (/= fmt 0) (= code 0))
          (mx-undrawn 4))
        (if (and (< i n) (/= code 0))
            (setf (gs color-target i format) code
                  (gs attachment i address) (mx-addr (reg-3d ch set-color-target-a s) (reg-3d ch set-color-target-b s))
                  (gs attachment i layout) (if linear (gfx-code texture-layout linear)
                                               (gfx-code texture-layout block-linear))
                  (gs attachment i pitch) (if linear w (* w bytes))
                  (gs attachment i tile-mode) (logior (mxf :3d set-color-target-memory block-height mem)
                                                      (ash (mxf :3d set-color-target-memory block-depth mem) 4)))
            (setf (gs color-target i format) 0 (gs attachment i address) 0 (gs attachment i pitch) 0
                  (gs attachment i layout) (gfx-code texture-layout linear) (gs attachment i tile-mode) 0))))
    (setf (gs color-target count) n (gs blend count) n)
    ;; the depth target: block linear, its block in SET_ZT_BLOCK_SIZE
    (let* ((on (mxf :3d set-zt-select target-count (reg-3d ch set-zt-select)))
           (fmt (mxf :3d set-zt-format v (reg-3d ch set-zt-format)))
           (bytes (mx-zeta-bytes fmt)) (code (mx-zeta-texfmt fmt)) (blk (reg-3d ch set-zt-block-size))
           (st (mx-value-case :3d set-zt-format v fmt
                 ((z24s8 s8z24 s8 zf32-x24s8 x8z24-x16v8s8 zf32-x16v8s8) 1)
                 (otherwise 0))))
      (declare (type (unsigned-byte 32) on fmt bytes code blk st))
      (when (and (= on 1) (= code 0))
        (mx-undrawn 4))
      (if (and (= on 1) (/= code 0))
          (setf (gs depth-target format) code
                (gs depth-target stencil-format) (if (= st 1) code 0)
                (gs depth-attachment address) (mx-addr (reg-3d ch set-zt-a) (reg-3d ch set-zt-b))
                (gs depth-attachment pitch) (* (mxf :3d set-zt-size-a width (reg-3d ch set-zt-size-a)) bytes)
                (gs depth-attachment layout) (gfx-code texture-layout block-linear)
                (gs depth-attachment tile-mode) (logior (mxf :3d set-zt-block-size height blk)
                                                        (ash (mxf :3d set-zt-block-size depth blk) 4)))
          (setf (gs depth-target format) 0 (gs depth-target stencil-format) 0 (gs depth-attachment address) 0
                (gs depth-attachment pitch) 0 (gs depth-attachment layout) (gfx-code texture-layout block-linear)
                (gs depth-attachment tile-mode) 0)))
    ;; the pass: the surface clip, with target 0's layers (or the depth target's)
    (let ((hz (reg-3d ch set-surface-clip-horizontal)) (vt (reg-3d ch set-surface-clip-vertical))
          (zc (reg-3d ch set-zt-size-c)))
      (declare (type (unsigned-byte 32) hz vt zc))
      (setf (gs pass active) 1
            (gs pass x) (mxf :3d set-surface-clip-horizontal x hz) (gs pass y) (mxf :3d set-surface-clip-vertical y vt)
            (gs pass width) (mxf :3d set-surface-clip-horizontal width hz)
            (gs pass height) (mxf :3d set-surface-clip-vertical height vt)
            (gs pass layers)
            (max 1 (if (> n 0)
                       (mxf :3d set-color-target-third-dimension v
                            (reg-3d ch set-color-target-third-dimension (mxf :3d set-ct-select target0 ctl)))
                       (if (mx-is :3d set-zt-size-c control array-size-is-one zc)
                           1
                           (mxf :3d set-zt-size-c third-dimension zc)))))))
  nil)

(defun mx-derive-viewports (ch gfx)
  "the viewports, the scissors and the window's origin"
  (declare (type (unsigned-byte 32) ch) (type gfx gfx))
  (let* ((on (mxf :3d set-viewport-scale-offset enable (reg-3d ch set-viewport-scale-offset)))
         (from0 (mx-is :3d set-viewport-z-clip range zero-to-positive-w (reg-3d ch set-viewport-z-clip)))
         (hz (reg-3d ch set-surface-clip-horizontal)) (vt (reg-3d ch set-surface-clip-vertical))
         (origin (reg-3d ch set-window-origin))
         (identity (mxw :3d set-viewport-coordinate-swizzle (x pos-x) (y pos-y) (z pos-z) (w pos-w)))
         (negy (mxw :3d set-viewport-coordinate-swizzle (x pos-x) (y neg-y) (z pos-z) (w pos-w))))
    (declare (type (unsigned-byte 32) on hz vt origin identity negy))
    (setf (gs viewport count) 16 (gs scissor count) 16
          (gs raster depth-negative-one) (if from0 0 1)
          (gs coordinates origin-bottom) (mxf :3d set-window-origin mode origin)
          (gs coordinates origin-height) (mxf :3d set-surface-clip-vertical height vt))
    (dotimes (j 16)
      (if (= on 1)
          (let ((sx (mx-f32 (reg-3d ch set-viewport-scale-x j))) (sy (mx-f32 (reg-3d ch set-viewport-scale-y j)))
                (sz (mx-f32 (reg-3d ch set-viewport-scale-z j))) (tx (mx-f32 (reg-3d ch set-viewport-offset-x j)))
                (ty (mx-f32 (reg-3d ch set-viewport-offset-y j))) (tz (mx-f32 (reg-3d ch set-viewport-offset-z j)))
                (sw (logand (reg-3d ch set-viewport-coordinate-swizzle j) #x7777)))
            (declare (type single-float sx sy sz tx ty tz) (type (unsigned-byte 32) sw))
            (setf (gs viewport j x) (- tx sx) (gs viewport j width) (* 2.0 sx)
                  (gs viewport j y) (- ty sy) (gs viewport j height) (* 2.0 sy)
                  (gs viewport j min-depth) (if from0 tz (- tz sz)) (gs viewport j max-depth) (+ tz sz))
            (cond ((= sw negy)
                   (setf (gs viewport j y) (+ (gs viewport j y) (gs viewport j height))
                         (gs viewport j height) (- 0.0 (gs viewport j height))))
                  ((/= sw identity) (mx-undrawn 2))))
          (setf (gs viewport j x) (float (mxf :3d set-surface-clip-horizontal x hz) 1.0)
                (gs viewport j y) (float (mxf :3d set-surface-clip-vertical y vt) 1.0)
                (gs viewport j width) (float (mxf :3d set-surface-clip-horizontal width hz) 1.0)
                (gs viewport j height) (float (mxf :3d set-surface-clip-vertical height vt) 1.0)
                (gs viewport j min-depth) 0.0 (gs viewport j max-depth) 1.0))
      (let ((sh (reg-3d ch set-scissor-horizontal j)) (sv (reg-3d ch set-scissor-vertical j)))
        (declare (type (unsigned-byte 32) sh sv))
        (if (= (mxf :3d set-scissor-enable v (reg-3d ch set-scissor-enable j)) 1)
            (let ((x0 (mxf :3d set-scissor-horizontal xmin sh)) (x1 (mxf :3d set-scissor-horizontal xmax sh))
                  (y0 (mxf :3d set-scissor-vertical ymin sv)) (y1 (mxf :3d set-scissor-vertical ymax sv)))
              (declare (type (unsigned-byte 32) x0 x1 y0 y1))
              (setf (gs scissor j x) x0 (gs scissor j y) y0
                    (gs scissor j width) (if (> x1 x0) (- x1 x0) 0) (gs scissor j height) (if (> y1 y0) (- y1 y0) 0)))
            (setf (gs scissor j x) 0 (gs scissor j y) 0
                  (gs scissor j width) +mx-scissor-full+ (gs scissor j height) +mx-scissor-full+)))))
  nil)

(defun mx-polygon-mode (v)
  (declare (type (unsigned-byte 32) v))
  (mx-value-case :3d set-front-polygon-mode v v
    ((point) (gfx-code polygon-mode point))
    ((line) (gfx-code polygon-mode line))
    (otherwise (gfx-code polygon-mode fill))))

(defun mx-derive-raster (ch gfx)
  "the rasterizer, the depth bias, the multisampling"
  (declare (type (unsigned-byte 32) ch) (type gfx gfx))
  (let* ((cc (reg-3d ch set-viewport-clip-control)) (clip (mxf :3d set-viewport-clip-control geometry-clip cc))
         (frustum-z (or (= clip (mxv :3d set-viewport-clip-control geometry-clip passthru))
                        (= clip (mxv :3d set-viewport-clip-control geometry-clip frustum-xyz-clip))
                        (= clip (mxv :3d set-viewport-clip-control geometry-clip frustum-z-clip))))
         (clamp-min (mx-is :3d set-viewport-clip-control pixel-min-z clamp cc))
         (clamp-max (mx-is :3d set-viewport-clip-control pixel-max-z clamp cc))
         (front (mx-polygon-mode (reg-3d ch set-front-polygon-mode)))
         (cw (mx-is :3d ogl-set-front-face v cw (reg-3d ch ogl-set-front-face)))
         (flip (= (mxf :3d set-window-origin flip-y (reg-3d ch set-window-origin)) 1))
         (face (reg-3d ch ogl-set-cull-face))
         (aa (reg-3d ch set-anti-alias-alpha-control))
         (mask (logior (logand (reg-3d ch set-sample-mask-x0-y0) #xFFFF)
                       (logand (reg-3d ch set-sample-mask-x1-y0) #xFFFF)
                       (logand (reg-3d ch set-sample-mask-x0-y1) #xFFFF)
                       (logand (reg-3d ch set-sample-mask-x1-y1) #xFFFF)))
         (tir-on (logbitp 0 (reg-3d ch set-tir))))
    (declare (type (unsigned-byte 32) cc clip front face aa mask))
    (setf (gs raster discard) (if (mx-is :3d set-raster-enable v true (reg-3d ch set-raster-enable)) 0 1)
          ;; ScarletNX's: PASSTHRU, FRUSTUM_XYZ_CLIP and FRUSTUM_Z_CLIP clip the geometry's depth, the others clamp it;
          ;; a depth past both ends of the clip range that the pixels clamp is no clip
          (gs raster depth-clamp) (if frustum-z 0 1)
          (gs raster depth-clip) (if (and (/= clip (mxv :3d set-viewport-clip-control geometry-clip frustum-xyz-clip))
                                          (/= clip (mxv :3d set-viewport-clip-control geometry-clip frustum-z-clip))
                                          clamp-min clamp-max)
                                     0 1)
          (gs raster cull-mode) (if (= (mxf :3d ogl-set-cull enable (reg-3d ch ogl-set-cull)) 0)
                                    (gfx-code cull-mode none)
                                    (mx-value-case :3d ogl-set-cull-face v face
                                      ((front) (gfx-code cull-mode front))
                                      ((front-and-back) (gfx-code cull-mode front-and-back))
                                      (otherwise (gfx-code cull-mode back))))
          ;; FLIP-Y mirrors the window's rows, and so the winding
          (gs raster front-face) (if (if flip (not cw) cw) (gfx-code front-face clockwise)
                                     (gfx-code front-face counter-clockwise))
          (gs raster polygon-mode-front) front
          (gs raster polygon-mode-back) (mx-polygon-mode (reg-3d ch set-back-polygon-mode))
          (gs raster line-width) (mx-f32 (if (= (mxf :3d set-anti-aliased-line enable
                                                     (reg-3d ch set-anti-aliased-line))
                                                1)
                                             (reg-3d ch set-line-width-float)
                                             (reg-3d ch set-aliased-line-width-float)))
          (gs raster provoking-vertex) (if (mx-is :3d set-provoking-vertex v last (reg-3d ch set-provoking-vertex))
                                           (gfx-code provoking-vertex last-vertex)
                                           (gfx-code provoking-vertex first-vertex))
          (gs raster point-size) (mx-f32 (reg-3d ch set-point-size))
          (gs raster rules) (gfx-code raster-rules vulkan)
          ;; the depth bias of the front faces' polygon mode
          (gs depth-bias enable) (cond ((= front (gfx-code polygon-mode point))
                                        (mxf :3d set-poly-offset-point enable (reg-3d ch set-poly-offset-point)))
                                       ((= front (gfx-code polygon-mode line))
                                        (mxf :3d set-poly-offset-line enable (reg-3d ch set-poly-offset-line)))
                                       (t (mxf :3d set-poly-offset-fill enable (reg-3d ch set-poly-offset-fill))))
          (gs depth-bias constant) (mx-f32 (reg-3d ch set-depth-bias))
          (gs depth-bias slope) (mx-f32 (reg-3d ch set-slope-scale-depth-bias))
          (gs depth-bias clamp) (mx-f32 (reg-3d ch set-depth-bias-clamp))
          (gs multisample samples) (mx-samples (mxf :3d set-anti-alias samples (reg-3d ch set-anti-alias)))
          ;; Under SET_TIR / SET_MULTISAMPLE_RASTER_ENABLE (0x3ED), the sample mask covers raster samples
          ;; apart from the target's; forcing all-ones here is an approximation that overrides the guest's
          ;; own sample mask so coverage draws keep their pixels.
          (gs multisample sample-mask) (if (or (= mask #xFFFF) tir-on) #xFFFFFFFF mask)
          (gs multisample alpha-to-coverage) (mxf :3d set-anti-alias-alpha-control alpha-to-coverage aa)
          (gs multisample alpha-to-one) (mxf :3d set-anti-alias-alpha-control alpha-to-one aa)))
  nil)

(defun mx-derive-tests (ch gfx)
  "the depth, stencil and alpha tests (state3d.lisp)"
  (declare (type (unsigned-byte 32) ch) (type gfx gfx))
  (mx-state-derive tests ch gfx)
  (setf (gs alpha-test fail) (gfx-code alpha-fail keep))
  nil)

(defun mx-derive-blend (ch gfx)
  "each target's blend and write mask, the blend constant, the logic operation (state3d.lisp)"
  (declare (type (unsigned-byte 32) ch) (type gfx gfx))
  (mx-state-derive colour ch gfx)
  nil)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (unless (and (= (mx-value-of :3d 'set-logic-op-func 'v 'clear) #x1500)
               (= (mx-value-of :3d 'set-logic-op-func 'v 'set) #x150F))
    (error "the logic operations are not #x1500 to #x150F")))

;;; The program, a vertex stream's and the index buffer's sizes: what the GPU models set with methods of their own
;;; (model/<name>.lisp). The GM20B's MAXWELL_B: a program at its offset (SET_PIPELINE_PROGRAM) from the program
;;; region (SET_PROGRAM_REGION_A/B); a buffer's last byte (SET_VERTEX_STREAM_LIMIT_A_A/B, SET_INDEX_BUFFER_C/D), no
;;; bytes when it is below the start. The GA10F's AMPERE_B has neither: a program's own address
;;; (SET_PIPELINE_PROGRAM_ADDRESS_A/B) and a buffer's size in bytes (SET_VERTEX_STREAM_SIZE_A/B,
;;; SET_INDEX_BUFFER_SIZE_A/B) ([OPENGPUDOC] clc797.h).

(defun mx-program-address (ch i)
  "the address of the program of pipeline slot I of channel CH"
  (declare (type (unsigned-byte 32) ch i))
  (mx-model-case
   (:ga10f (mx-addr (reg-3d ch set-pipeline-program-address-a i) (reg-3d ch set-pipeline-program-address-b i)))
   (t (wrap 64 (+ (mx-addr (reg-3d ch set-program-region-a) (reg-3d ch set-program-region-b))
                  (reg-3d ch set-pipeline-program i))))))

(defun mx-vertex-stream-size (ch s start)
  "the bytes of vertex stream S of channel CH, which starts at START"
  (declare (type (unsigned-byte 32) ch s) (type (unsigned-byte 64) start) (ignorable start))
  (mx-model-case
   (:ga10f (mx-addr (reg-3d ch set-vertex-stream-size-a s) (reg-3d ch set-vertex-stream-size-b s)))
   (t (let ((end (mx-addr (reg-3d ch set-vertex-stream-limit-a-a s) (reg-3d ch set-vertex-stream-limit-a-b s))))
        (declare (type (unsigned-byte 64) end))
        (if (>= end start) (+ (- end start) 1) 0)))))

(defun mx-index-buffer-size (ch start)
  "the bytes of channel CH's index buffer, which starts at START"
  (declare (type (unsigned-byte 32) ch) (type (unsigned-byte 64) start) (ignorable start))
  (mx-model-case
   (:ga10f (mx-addr (reg-3d ch set-index-buffer-size-a) (reg-3d ch set-index-buffer-size-b)))
   (t (let ((end (mx-addr (reg-3d ch set-index-buffer-c) (reg-3d ch set-index-buffer-d))))
        (declare (type (unsigned-byte 64) end))
        (if (>= end start) (+ (- end start) 1) 0)))))

(defun mx-derive-input (ch gfx topology)
  "the primitive, the programs, the vertex input and the index buffer"
  (declare (type (unsigned-byte 32) ch topology) (type gfx gfx))
  (let ((top 0) (other 0))
    (declare (type (unsigned-byte 32) top other))
    (setf (gs primitive topology) topology
          (gs primitive restart) (mxf :3d set-da-primitive-restart enable (reg-3d ch set-da-primitive-restart))
          (gs primitive restart-index) (reg-3d ch set-da-primitive-restart-index)
          (gs primitive patch-points) (mxf :3d set-patch size (reg-3d ch set-patch))
          ;; VertexB (slot 1) is always enabled on Maxwell/Ampere hardware even if SET_PIPELINE_SHADER(1) is 0
          (gs program (gfx-code shade-stage vertex) identity) (mx-program-address ch 1)
          (gs program (gfx-code shade-stage fragment) identity) (if (= (mxf :3d set-pipeline-shader enable (reg-3d ch set-pipeline-shader 5)) 1)
                                    (mx-program-address ch 5)
                                    0)
          ;; slot 0 (NVN's VertexA) runs before slot 1 in the vertex stage: its prefix
          (gs program (gfx-code shade-stage vertex) prefix)
          (if (and (= (mxf :3d set-pipeline-shader enable (reg-3d ch set-pipeline-shader 0)) 1)
                   (/= (mx-program-address ch 1) 0))
              (mx-program-address ch 0)
              0))
    (setq other (logior (mxf :3d set-pipeline-shader enable (reg-3d ch set-pipeline-shader 2))
                        (mxf :3d set-pipeline-shader enable (reg-3d ch set-pipeline-shader 3))
                        (mxf :3d set-pipeline-shader enable (reg-3d ch set-pipeline-shader 4))))
    (when (= other 1) (mx-undrawn 0))
    ;; the streams
    (dotimes (s 16)
      (let* ((f (reg-3d ch set-vertex-stream-a-format s))
             (on (mxf :3d set-vertex-stream-a-format enable f))
             (start (mx-addr (reg-3d ch set-vertex-stream-a-location-a s) (reg-3d ch set-vertex-stream-a-location-b s)))
             (size (mx-vertex-stream-size ch s start)))
        (declare (type (unsigned-byte 32) f on) (type (unsigned-byte 64) start size))
        (when (= on 1) (setq top (+ s 1)))
        (setf (gs vertex-binding s stride) (if (= on 1) (mxf :3d set-vertex-stream-a-format stride f) 0)
              (gs vertex-binding s input-rate) (if (= (mxf :3d set-vertex-stream-instance-a is-instanced
                                                            (reg-3d ch set-vertex-stream-instance-a s))
                                                      1)
                                                   (gfx-code input-rate instance) (gfx-code input-rate vertex))
              (gs vertex-binding s divisor) (reg-3d ch set-vertex-stream-a-frequency s)
              (gs vertex-buffer s address) (if (= on 1) start 0)
              (gs vertex-buffer s size) (if (= on 1) size 0))))
    (setf (gs vertex-binding count) top)
    ;; the attributes
    (dotimes (i 32)
      (let* ((a (reg-3d ch set-vertex-attribute-a i))
             (active (mx-is :3d set-vertex-attribute-a source active a)))
        (declare (type (unsigned-byte 32) a))
        (if (< i 16)
            (let ((code (mx-vertex-texfmt (logior (mxf :3d set-vertex-attribute-a component-bit-widths a)
                                                  (ash (mxf :3d set-vertex-attribute-a numerical-type a) 6)
                                                  (ash (mxf :3d set-vertex-attribute-a swap-r-and-b a) 9)))))
              (declare (type (unsigned-byte 32) code))
              (when (and active (= code 0)) (mx-undrawn 5))
              (setf (gs vertex-attribute i enable) (if (and active (/= code 0)) 1 0)
                    (gs vertex-attribute i binding) (mxf :3d set-vertex-attribute-a stream a)
                    (gs vertex-attribute i offset) (mxf :3d set-vertex-attribute-a offset a)
                    (gs vertex-attribute i format) code))
            (when active (mx-undrawn 1)))))
    ;; the index buffer
    (let ((start (mx-addr (reg-3d ch set-index-buffer-a) (reg-3d ch set-index-buffer-b))))
      (declare (type (unsigned-byte 64) start))
      (setf (gs index address) start (gs index size) (mx-index-buffer-size ch start)
            (gs index type) (mx-value-case :3d set-index-buffer-e index-size
                                (mxf :3d set-index-buffer-e index-size (reg-3d ch set-index-buffer-e))
                              ((one-byte) (gfx-code index-type uint8))
                              ((two-bytes) (gfx-code index-type uint16))
                              (otherwise (gfx-code index-type uint32))))))
  nil)

(defun mx-3d-derive (ch topology)
  "the abstract state *MX-GFX* from channel CH's 3D registers, for a draw of TOPOLOGY (a canonical code)"
  (declare (type (unsigned-byte 32) ch topology))
  (let ((gfx *mx-gfx*))
    (mx-derive-targets ch gfx)
    (mx-derive-viewports ch gfx)
    (mx-derive-raster ch gfx)
    (mx-derive-tests ch gfx)
    (mx-derive-blend ch gfx)
    (mx-derive-input ch gfx topology)
    (mx-derive-constants ch gfx))
  nil)

;;; ---- the render enable ------------------------------------------------------------------------------------------

(defun mx-render-on-p (ch)
  "does channel CH render now (SET_RENDER_ENABLE_OVERRIDE, SET_RENDER_ENABLE_C and the reports it reads)?"
  (declare (type (unsigned-byte 32) ch))
  (let ((o (mxf :3d set-render-enable-override mode (reg-3d ch set-render-enable-override)))
        (a (mx-addr (reg-3d ch set-render-enable-a) (reg-3d ch set-render-enable-b))))
    (declare (type (unsigned-byte 32) o) (type (unsigned-byte 64) a))
    (cond ((= o (mxv :3d set-render-enable-override mode always-render)) t)
          ((= o (mxv :3d set-render-enable-override mode never-render)) nil)
          (t (mx-value-case :3d set-render-enable-c mode
                 (mxf :3d set-render-enable-c mode (reg-3d ch set-render-enable-c))
               ((false) nil)
               ((conditional) (and (/= (mx-read32 a) 0) (/= (mx-read32 (+ a 4)) 0)))
               ((render-if-equal render-if-not-equal)
                (let ((same (and (= (mx-read32 a) (mx-read32 (+ a 16))) (= (mx-read32 (+ a 4)) (mx-read32 (+ a 20))))))
                  (if (= (mxf :3d set-render-enable-c mode (reg-3d ch set-render-enable-c))
                         (mxv :3d set-render-enable-c mode render-if-equal))
                      same
                      (not same))))
               (otherwise t))))))

;;; ---- the draws ----------------------------------------------------------------------------------------------------

(defun mx-gfx-rt-write-mask (gfx)
  (declare (type gfx gfx))
  (let ((m 0))
    (declare (type u64 m))
    (dotimes (i 8)
      (let ((a (gfx-ref gfx attachment i address)))
        (declare (type u64 a))
        (when (/= a 0) (setq m (logior m (mx-stream-res-bit a))))))
    (let ((za (gfx-ref gfx depth-attachment address)))
      (declare (type u64 za))
      (when (/= za 0) (setq m (logior m (mx-stream-res-bit za)))))
    m))

(defun mx-gfx-draw-read-mask (gfx)
  (declare (type gfx gfx))
  (let ((m 0))
    (declare (type u64 m))
    (dotimes (u 16)
      (when (= (gfx-ref gfx texture u enable) 1)
        (setq m (logior m (mx-stream-res-bit (gfx-ref gfx texture u address))))))
    (dotimes (a 16)
      (when (= (gfx-ref gfx vertex-attribute a enable) 1)
        (setq m (logior m (mx-stream-res-bit (gfx-ref gfx vertex-buffer a address))))))
    (let ((ia (gfx-ref gfx index address)))
      (declare (type u64 ia))
      (when (/= ia 0) (setq m (logior m (mx-stream-res-bit ia)))))
    m))

(defun mx-3d-draw (ch indexed op first count vertex-offset)
  "a draw of COUNT vertices (or indices, INDEXED 1) from FIRST, topology OP (BEGIN's numbering), of the channel's
   current instance"
  (declare (type (unsigned-byte 32) ch indexed op first count vertex-offset))
  (if (not (mx-render-on-p ch))
      (setq *mx-render-off* (+ *mx-render-off* 1))
      (let ((gfx *mx-gfx*))
        (mx-3d-derive ch (mx-draw-topology ch op))
        (gfx-draw gfx (if (= indexed 1) (gfx-code draw-kind indexed) (gfx-code draw-kind direct)) count 1 first
                  (sext 32 vertex-offset)
                  (wrap 32 (+ (reg-3d ch set-global-base-instance-index) (aref *mx-instance* ch))))
        (setq *mx-draws* (+ *mx-draws* 1))
        (mx-stream-note-draw count (mx-gfx-draw-read-mask gfx) (mx-gfx-rt-write-mask gfx))
        (mx-i2m-flush-all)
        (mx-event ch +mx-event-draw+)))
  nil)

(defun mx-instance-next (ch id)
  "the channel's instance count after a draw's INSTANCE_ID (BEGIN's numbering: FIRST, SUBSEQUENT, UNCHANGED)"
  (declare (type (unsigned-byte 32) ch id))
  (cond ((= id (mxv :3d begin instance-id first)) (setf (aref *mx-instance* ch) 0))
        ((= id (mxv :3d begin instance-id subsequent))
         (setf (aref *mx-instance* ch) (wrap 32 (+ (aref *mx-instance* ch) 1)))))
  nil)

(defmethod-mx :3d begin (ch v i last)
  (mx-instance-next ch (mxf :3d begin instance-id v)))

(defmethod-mx :3d end (ch v i last)
  (let ((n (reg-3d ch draw-index-buffer)) (op (mxf :3d begin op (reg-3d ch begin))))
    (declare (type (unsigned-byte 32) n op))
    (if (/= n 0)
        (progn (mx-3d-draw ch 1 op (reg-3d ch set-index-buffer-f) n (reg-3d ch set-global-base-vertex-index))
               (setf (reg-3d ch draw-index-buffer) 0))
        (mx-3d-draw ch 0 op (reg-3d ch set-vertex-array-start)
                    (mxf :3d draw-vertex-array count (reg-3d ch draw-vertex-array)) 0))))

(defmethod-mx :3d (draw-vertex-array-begin-end-instance-first 2) (ch v i last)
  (mx-instance-next ch (if (= i 0) (mxv :3d begin instance-id first) (mxv :3d begin instance-id subsequent)))
  (mx-3d-draw ch 0 (mxf :3d draw-vertex-array-begin-end-instance-first topology v)
              (mxf :3d draw-vertex-array-begin-end-instance-first start-index v)
              (mxf :3d draw-vertex-array-begin-end-instance-first count v) 0))

;; 32, 16, 8 (FIRST), then the same (SUBSEQUENT): the first and the count in one word
(defmethod-mx :3d (draw-index-buffer32-begin-end-instance-first 6) (ch v i last)
  (mx-instance-next ch (if (< i 3) (mxv :3d begin instance-id first) (mxv :3d begin instance-id subsequent)))
  (mx-3d-draw ch 1 (mxf :3d draw-index-buffer32-begin-end-instance-first topology v)
              (mxf :3d draw-index-buffer32-begin-end-instance-first first v)
              (mxf :3d draw-index-buffer32-begin-end-instance-first count v)
              (reg-3d ch set-global-base-vertex-index)))

;; the one-method draws lie where the class header puts them, in that order
(eval-when (:compile-toplevel :load-toplevel :execute)
  (unless (and (= (mx-method-index :3d 'draw-vertex-array-begin-end-instance-subsequent)
                  (+ 1 (mx-method-index :3d 'draw-vertex-array-begin-end-instance-first)))
               (= (mx-method-index :3d 'draw-index-buffer8-begin-end-instance-subsequent)
                  (+ 5 (mx-method-index :3d 'draw-index-buffer32-begin-end-instance-first))))
    (error "the one-method draws are not where draw.lisp takes them")))

;;; ---- the clear ----------------------------------------------------------------------------------------------------

(defmethod-mx :3d clear-surface (ch v i last)
  (if (not (mx-render-on-p ch))
      (setq *mx-render-off* (+ *mx-render-off* 1))
      (let* ((gfx *mx-gfx*) (ctl (reg-3d ch set-clear-surface-control))
             (hz (reg-3d ch set-surface-clip-horizontal)) (vt (reg-3d ch set-surface-clip-vertical))
             (x0 (mxf :3d set-surface-clip-horizontal x hz)) (y0 (mxf :3d set-surface-clip-vertical y vt))
             (x1 (+ x0 (mxf :3d set-surface-clip-horizontal width hz)))
             (y1 (+ y0 (mxf :3d set-surface-clip-vertical height vt)))
             (mask (logior (mxf :3d clear-surface r-enable v) (ash (mxf :3d clear-surface g-enable v) 1)
                           (ash (mxf :3d clear-surface b-enable v) 2) (ash (mxf :3d clear-surface a-enable v) 3)))
             (aspects (logior (if (/= mask 0) 1 0) (ash (mxf :3d clear-surface z-enable v) 1)
                              (ash (mxf :3d clear-surface stencil-enable v) 2)))
             (layer (mxf :3d clear-surface rt-array-index v))
             (smask (if (mx-is :3d set-clear-surface-control respect-stencil-mask true ctl)
                        (logand (mxf :3d set-stencil-mask v (reg-3d ch set-stencil-mask)) #xFF)
                        #xFF)))
        (declare (type (unsigned-byte 32) ctl hz vt x0 y0 x1 y1 mask aspects layer smask))
        (macrolet ((cut (hform vform)
                     `(let ((h ,hform) (w ,vform))
                        (declare (type (unsigned-byte 32) h w))
                        (setq x0 (max x0 (ldb (byte 16 0) h)) x1 (min x1 (ldb (byte 16 16) h))
                              y0 (max y0 (ldb (byte 16 0) w)) y1 (min y1 (ldb (byte 16 16) w))))))
          (when (mx-is :3d set-clear-surface-control use-clear-rect true ctl)
            (cut (reg-3d ch set-clear-rect-horizontal) (reg-3d ch set-clear-rect-vertical)))
          (when (and (mx-is :3d set-clear-surface-control use-scissor0 true ctl)
                     (= (mxf :3d set-scissor-enable v (reg-3d ch set-scissor-enable 0)) 1))
            (cut (reg-3d ch set-scissor-horizontal 0) (reg-3d ch set-scissor-vertical 0)))
          (when (mx-is :3d set-clear-surface-control use-viewport-clip0 true ctl)
            ;; viewport 0's clip: x0 and the width (not the end), as the header lays them out
            (let ((h (reg-3d ch set-viewport-clip-horizontal 0)) (w (reg-3d ch set-viewport-clip-vertical 0)))
              (declare (type (unsigned-byte 32) h w))
              (cut (logior (ldb (byte 16 0) h)
                           (ash (ldb (byte 16 0) (+ (ldb (byte 16 0) h) (ldb (byte 16 16) h))) 16))
                   (logior (ldb (byte 16 0) w)
                           (ash (ldb (byte 16 0) (+ (ldb (byte 16 0) w) (ldb (byte 16 16) w))) 16))))))
        (when (= smask 0)
          (setq aspects (logand aspects (lognot 4))))
        (mx-3d-derive ch (gs primitive topology))
        (gfx-clear-masked gfx aspects (mxf :3d clear-surface mrt-select v) mask
                          (mx-f32 (reg-3d ch set-color-clear-value 0)) (mx-f32 (reg-3d ch set-color-clear-value 1))
                          (mx-f32 (reg-3d ch set-color-clear-value 2)) (mx-f32 (reg-3d ch set-color-clear-value 3))
                          (mx-f32 (reg-3d ch set-z-clear-value)) (reg-3d ch set-stencil-clear-value)
                          x0 y0 (if (> x1 x0) (- x1 x0) 0) (if (> y1 y0) (- y1 y0) 0))
        (setf (gs clear stencil-mask) smask
              (gs clear layer) layer)
        (setq *mx-clears* (+ *mx-clears* 1))
        (mx-stream-note-clear (if (> x1 x0) (- x1 x0) 0) (if (> y1 y0) (- y1 y0) 0) (mx-gfx-rt-write-mask gfx))
        (mx-i2m-flush-all)
        (mx-event ch +mx-event-clear+))))

(defmethod-mx :3d draw-texture-src-y0 (ch v i last)
  (declare (ignore v i last))
  (if (not (mx-render-on-p ch))
      (setq *mx-render-off* (+ *mx-render-off* 1))
      (progn
        (setq *mx-draws* (+ *mx-draws* 1))
        (mx-stream-note-draw 4 0 (mx-gfx-rt-write-mask *mx-gfx*))
        (mx-i2m-flush-all)
        (mx-event ch +mx-event-draw-texture+))))

(defun mx-draw-reset ()
  "the draws' state as at power on (maxwell-reset)"
  (dotimes (c 128) (setf (aref *mx-instance* c) 0))
  (setq *mx-draws* 0 *mx-clears* 0 *mx-render-off* 0 *mx-odd-values* 0 *mx-undrawn* 0)
  nil)

(defun mx-fixed-point-size-p (ch gfx)
  "0 for non-point draws, 1 for point draws with SET_ATTRIBUTE_POINT_SIZE on, 2 when off."
  (declare (type (unsigned-byte 32) ch) (type gfx gfx))
  (if (or (= (gs primitive topology) (gfx-code topology point-list))
          (= (gs raster polygon-mode-front) (gfx-code polygon-mode point))
          (= (gs raster polygon-mode-back) (gfx-code polygon-mode point)))
      (if (= (mxf :3d set-attribute-point-size enable (reg-3d ch set-attribute-point-size)) 0) 2 1)
      0))

(defun mx-vs-swizzle-key (ch)
  "Encode non-identity, non-negY viewport coordinate swizzle bits (bits 44..60) for channel CH."
  (declare (type (unsigned-byte 32) ch))
  (if (= (mxf :3d set-viewport-scale-offset enable (reg-3d ch set-viewport-scale-offset)) 1)
      (let ((sw (logand (reg-3d ch set-viewport-coordinate-swizzle 0) #x7777))
            (id (mxw :3d set-viewport-coordinate-swizzle
                     (x pos-x) (y pos-y) (z pos-z) (w pos-w)))
            (ny (mxw :3d set-viewport-coordinate-swizzle
                     (x pos-x) (y neg-y) (z pos-z) (w pos-w))))
        (declare (type (unsigned-byte 32) sw id ny))
        (if (and (/= sw id) (/= sw ny))
            (logior (ash sw 44) (ash 1 60))
            0))
      0))

(defun mx-depth-samples (ch gfx)
  "Depth target sample count (1, 2, 4, 8, or 16) from SET_ZT_SIZE_A/B vs pass dimensions."
  (declare (type (unsigned-byte 32) ch) (type gfx gfx))
  (when (or (= (gs depth-attachment address) 0) (= (gs depth-target format) 0))
    (return-from mx-depth-samples 1))
  (let* ((pw (gs pass width)) (ph (gs pass height))
         (zw (mxf :3d set-zt-size-a width (reg-3d ch set-zt-size-a)))
         (zh (mxf :3d set-zt-size-b height (reg-3d ch set-zt-size-b))))
    (declare (type (unsigned-byte 32) pw ph zw zh))
    (if (and (> pw 0) (> ph 0)
             (or (= zw (* 2 pw)) (= zw (* 4 pw)))
             (or (= zh ph) (= zh (* 2 ph)) (= zh (* 4 ph))))
        (let ((s (* (floor zw pw) (floor zh ph))))
          (declare (type (unsigned-byte 32) s))
          (if (or (= s 2) (= s 4) (= s 8) (= s 16)) s 1))
        1)))

(defun mx-raster-samples (ch)
  "Active raster sample count (1, 2, 4, 8, or 16) for Maxwell channel CH."
  (declare (type (unsigned-byte 32) ch))
  (let ((tir (= (mxf :3d set-tir mode (reg-3d ch set-tir)) 1))
        (aa-en (= (mxf :3d set-anti-alias-enable v (reg-3d ch set-anti-alias-enable)) 1)))
    (cond
      (tir
       (case (mxf :3d set-anti-alias-raster samples (reg-3d ch set-anti-alias-raster))
         ((#x5) 2)
         ((#x2) 4)
         ((#x4) 8)
         ((#x6) 16)
         (otherwise 1)))
      (aa-en
       (mx-samples (mxf :3d set-anti-alias samples (reg-3d ch set-anti-alias))))
      (t 1))))

(defun mx-sample-pos-byte (ch n-samples q s)
  "Sample S position byte (x:4 | y:4<<4) at 2x2 pixel parity Q = (px&1)|((py&1)<<1)."
  (declare (type (unsigned-byte 32) ch n-samples q s))
  (let* ((w0 (reg-3d ch set-anti-alias-sample-positions 0))
         (w1 (reg-3d ch set-anti-alias-sample-positions 1))
         (w2 (reg-3d ch set-anti-alias-sample-positions 2))
         (w3 (reg-3d ch set-anti-alias-sample-positions 3))
         (all-zero (= (logior w0 w1 w2 w3) 0))
         (slot (if (= n-samples 4) q 0))
         (idx (mod (+ (* slot n-samples) s) 16))
         (word (if all-zero
                   (case n-samples
                     (2 #x44CC44CC)
                     (4 #xEAA26E26)
                     (8 (if (= (logand (ash idx -2) 1) 0) #x359DB759 #x1FFB71D3))
                     (otherwise #x88888888))
                   (case (ash idx -2)
                     (0 w0) (1 w1) (2 w2) (otherwise w3)))))
    (declare (type (unsigned-byte 32) w0 w1 w2 w3 slot idx word))
    (logand (ash word (- (* 8 (logand idx 3)))) #xFF)))

(defun mx-ms-special-p (ch gfx)
  "Non-nil when channel CH uses multisample TIR, coverage-to-color, modulation, a2c/a2o, sample-mask, or MS depth."
  (declare (type (unsigned-byte 32) ch) (type gfx gfx))
  (let* ((ns (mx-raster-samples ch))
         (zt-ms (mx-depth-samples ch gfx))
         (tir (= (mxf :3d set-tir mode (reg-3d ch set-tir)) 1))
         (c2c (= (mxf :3d set-coverage-to-color enable (reg-3d ch set-coverage-to-color)) 1))
         (mod-mode (if tir
                       (mxf :3d set-tir-modulation component-select (reg-3d ch set-tir-modulation))
                       0))
         (aac (reg-3d ch set-anti-alias-alpha-control))
         (a2c (= (mxf :3d set-anti-alias-alpha-control alpha-to-coverage aac) 1))
         (a2o (= (mxf :3d set-anti-alias-alpha-control alpha-to-one aac) 1))
         (all-mask (- (ash 1 ns) 1))
         (sm00 (logand (reg-3d ch set-sample-mask-x0-y0) all-mask))
         (sm10 (logand (reg-3d ch set-sample-mask-x1-y0) all-mask))
         (sm01 (logand (reg-3d ch set-sample-mask-x0-y1) all-mask))
         (sm11 (logand (reg-3d ch set-sample-mask-x1-y1) all-mask)))
    (declare (type (unsigned-byte 32) ns zt-ms mod-mode aac all-mask sm00 sm10 sm01 sm11))
    (or (> ns 1) (> zt-ms 1) c2c (/= mod-mode 0) a2c a2o
        (/= sm00 all-mask) (/= sm10 all-mask) (/= sm01 all-mask) (/= sm11 all-mask))))
