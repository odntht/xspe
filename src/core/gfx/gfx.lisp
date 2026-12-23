;;;; gfx.lisp - the abstract graphics state: one model of rasterization for every GPU, guest or host.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A GPU command stream, a guest's (the RSX's NV4097 methods, the PS1
;;;; GPU's GP0 commands, the GS's register writes) or a host's (Vulkan's
;;;; vkCmd*), is described by its effect on one abstract graphics state:
;;;; the fixed-function configuration a draw sees, plus the bindings and the
;;;; events (draws, clears). Every side spells an effect the same way, so
;;;; ctil can match a guest's state change against the Vulkan commands that
;;;; make it and pick the cheapest (cost.lisp): a dynamic-state command, a
;;;; pipeline switch, or a variant of the presenter's own shaders (a field
;;;; Vulkan has no fixed function for). One presenter (src/present) draws
;;;; whatever GPU wrote the state. It is in the core because guests and
;;;; hosts share it; docs/gfx.md is the model in prose, each concept with
;;;; the GPUs that have it.
;;;;
;;;;   (setf (gs depth test) 1)                 ; a field of a group
;;;;   (setf (gs viewport 0 min-depth) 0.0)     ; a field of element i of an indexed group
;;;;   (setf (gs viewport count) 1)             ; the element count of a counted group
;;;;   (gfx-ref state depth compare)            ; the same, on an explicit state
;;;;   (gfx-code compare-op less-or-equal)      ; a canonical enumerant: 3
;;;;
;;;; GS reads the variable GFX, which the bodies of DEFVK (and of the RSX
;;;; methods) bind to the state they change.
;;;;
;;;; The graphics machine is declared as an ISA is (docs/gfx.md, "The
;;;; machine"): DEFGPU names it and its state type, every field of the state
;;;; is a register of DEFREGS (FIND-REGS 'GFX: file GROUP-FIELD, a count for
;;;; an indexed group, the width of its type; an f32 register holds a
;;;; single-float), and its operations are DEFGFXOPs: draw, clear and flip,
;;;; each a function GFX-<OP> of the state whose body is its meaning. A guest
;;;; front calls them; a host command's DEFVK that calls one is matched to
;;;; it (src/isa/vk/cost.lisp, VK-OP-PLAN).
;;;;
;;;; Enumerations are canonical, not any API's: DEFGFXENUM numbers its names
;;;; from 0. Where Vulkan has the concept the names are Vulkan's (suffix of
;;;; the enumerant, hyphenated) in Vulkan's order, so Vulkan values map by
;;;; identity; concepts Vulkan lacks (the RSX's quads and polygons, the PS1's
;;;; and the GS's rectangles) come after.
;;;; Formats (texture, vertex attribute, render target) are canonical format
;;;; codes (texfmt.lisp): a host format's is its VkFormat value, a guest
;;;; format's #x10000 and above; a host lowers a guest's to its own
;;;; (src/isa/vk/format.lisp). Floats are single-floats, booleans u1, objects
;;;; (buffers, views, pipelines, programs) u64 identities.
;;;;
;;;; Group options:
;;;;   :index n   n elements, (gs group i field)
;;;;   :count t   also (gs group count): how many elements are in use
;;;;   :binding t bound by commands (buffers, views, sets), never by a pipeline
;;;;   :event t   the last event of its kind and a serial number, not state
;;;;   :part p    the pipeline part that holds it: :vertex-input,
;;;;              :pre-rasterization, :fragment-shader, :fragment-output or
;;;;              :shaders (Vulkan's graphics pipeline library split)

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defstruct (gfx-field (:conc-name gff-))
    group name     ; symbols: (gs group name)
    slot           ; the GFX struct slot: GROUP-NAME
    type           ; u1 u4 u8 u16 u32 u64 s32 f32 or (enum kind)
    index          ; the group's element count, or nil
    count          ; t for a group's count field
    binding event part default)

  ;; DEFGFXSTATE's expansion holds field descriptors as constants: a file
  ;; compiler (ECL's compile-file) needs to know how to save them. ctil never
  ;; compiles to files and has no CLOS.
  #-ctil
  (defmethod make-load-form ((f gfx-field) &optional env)
    (make-load-form-saving-slots f :environment env))

  (defvar *gfx-enums* nil "((kind name ...) ...): canonical enumerations, codes by position")
  (defvar *gfx-fields* nil "every gfx-field, in definition order")

  ;; kinds, groups and fields are matched by name: the RSX and Vulkan areas
  ;; spell them in their own packages
  (defun gfx-enum-names (kind)
    (or (cdr (assoc (symbol-name kind) *gfx-enums* :key #'symbol-name :test #'string=))
        (error "unknown graphics enumeration ~S" kind)))

  (defun gfx-enum-code (kind name)
    (or (position name (gfx-enum-names kind) :test #'string= :key #'symbol-name)
        (error "~S is not a ~S" name kind)))

  (defun gfx-field-default (type default)
    "DEFAULT, or for an enumerant's name in a field of TYPE (enum kind) its code"
    (if (and default (symbolp default) (consp type))
        (gfx-enum-code (second type) default)
        default))

  (defun gfx-sym (&rest parts)
    (intern (format nil "~{~A~^-~}" (mapcar (lambda (p) (if (symbolp p) (symbol-name p) p)) parts))
            :core))

  (defun gfx-find-field (group name)
    (or (find-if (lambda (f) (and (string= (symbol-name (gff-group f)) (symbol-name group))
                                  (string= (symbol-name (gff-name f)) (symbol-name name))))
                 *gfx-fields*)
        (error "the graphics state has no field ~A ~A" group name)))

  (defun gfx-lisp-type (type)
    (cond ((consp type) 'u8)
          ((eq type 'f32) 'single-float)
          (t type)))

  (defun gfx-type-width (type)
    "the bits of a field of TYPE"
    (let ((n (and (symbolp type) (symbol-name type))))
      (cond ((consp type) 8)                            ; an enumeration's code
            ((and n (> (length n) 1) (find (char n 0) "USF") (every #'digit-char-p (subseq n 1)))
             (parse-integer n :start 1))
            (t (error "no width for the graphics field type ~S" type)))))

  (defun gfx-reg-spec (f)
    "F as a DEFREGS register file: GROUP-FIELD, the group's elements as its count"
    `(,(gff-slot f) :count ,(and (gff-index f) (not (gff-count f)) (gff-index f))
                    :width ,(gfx-type-width (gff-type f)) :slot ,(gfx-sym 'gfx (gff-slot f))
                    :doc ,(format nil "~(~A ~A~)" (gff-group f) (gff-name f))))

  (defun gfx-slot-spec (f)
    (let* ((elt (gfx-lisp-type (gff-type f)))
           (init (or (gff-default f) (if (eq elt 'single-float) 0.0 0))))
      (if (and (gff-index f) (not (gff-count f)))
          `(,(gff-slot f) (make-array ,(gff-index f) :element-type ',elt :initial-element ,init)
            :type (simple-array ,elt (,(gff-index f))))
          `(,(gff-slot f) ,init :type ,elt)))))

(defmacro defgfxenum (kind &rest names)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *gfx-enums* (append (remove ',kind *gfx-enums* :key #'car) (list '(,kind ,@names))))
     ',kind))

(defmacro gfx-code (kind name)
  "the canonical code of enumerant NAME of KIND"
  (gfx-enum-code kind name))

;; (defgfxstate (group (options...) (field type [default]) ...) ...); an (enum kind)'s default: a code or a name
(defmacro defgfxstate (&rest groups)
  (let ((fields nil))
    (dolist (g groups)
      (destructuring-bind (group options &rest specs) g
        (let ((index (getf options :index)))
          (dolist (s specs)
            (push (make-gfx-field :group group :name (first s) :slot (gfx-sym group (first s))
                                  :type (second s) :index index
                                  :default (gfx-field-default (second s) (third s))
                                  :binding (getf options :binding) :event (getf options :event)
                                  :part (getf options :part))
                  fields))
          (when (getf options :count)
            (push (make-gfx-field :group group :name 'count :slot (gfx-sym group 'count) :type 'u8
                                  :index index :count t :binding (getf options :binding)
                                  :part (getf options :part))
                  fields)))))
    (setq fields (nreverse fields))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (setq *gfx-fields* ',fields))
       (defstruct (gfx (:conc-name gfx-))
         ,@(mapcar #'gfx-slot-spec fields))
       (defregs gfx ,@(mapcar #'gfx-reg-spec fields)))))

;; (gfx-ref state group field), (gfx-ref state group i field), (gfx-ref state group count)
(defmacro gfx-ref (state group &rest index-and-field)
  (let* ((field (car (last index-and-field)))
         (index (butlast index-and-field))
         (f (gfx-find-field group field)))
    (cond ((or (gff-count f) (null (gff-index f)))
           (when index (error "~A ~A is not indexed" group field))
           `(,(gfx-sym 'gfx (gff-slot f)) ,state))
          (t
           (unless index (error "~A ~A wants an element index" group field))
           `(aref (,(gfx-sym 'gfx (gff-slot f)) ,state) ,(car index))))))

(defmacro gs (group &rest index-and-field)
  "a field of the graphics state GFX: (gs depth test), (gs viewport i x), (gs viewport count)"
  `(gfx-ref gfx ,group ,@index-and-field))

;;; ---- the vocabulary --------------------------------------------------------------------------------

(defgfxenum topology
  point-list line-list line-strip triangle-list triangle-strip triangle-fan
  line-list-with-adjacency line-strip-with-adjacency triangle-list-with-adjacency
  triangle-strip-with-adjacency patch-list
  quad-list quad-strip polygon line-loop                ; the RSX's, not Vulkan's
  rectangle-list)                                       ; 2 opposite corners, axis-aligned: the GS's sprite, the PS1's rectangles
(defgfxenum cull-mode none front back front-and-back)  ; bit 0 front, bit 1 back
(defgfxenum front-face counter-clockwise clockwise)
(defgfxenum polygon-mode fill line point)
(defgfxenum provoking-vertex first-vertex last-vertex)
(defgfxenum compare-op never less equal less-or-equal greater not-equal greater-or-equal always)
(defgfxenum stencil-op keep zero replace increment-and-clamp decrement-and-clamp invert
  increment-and-wrap decrement-and-wrap)
(defgfxenum blend-factor zero one src-color one-minus-src-color dst-color one-minus-dst-color
  src-alpha one-minus-src-alpha dst-alpha one-minus-dst-alpha constant-color
  one-minus-constant-color constant-alpha one-minus-constant-alpha src-alpha-saturate
  src1-color one-minus-src1-color src1-alpha one-minus-src1-alpha
  color-before-fog)                                     ; the source colour before the fog unit (the Voodoo's A_COLORBEFOREFOG)
(defgfxenum blend-op add subtract reverse-subtract min max
  add-signed reverse-add-signed reverse-subtract-signed) ; the RSX's: (x - 0.5) terms, see src/isa/rsx
(defgfxenum shade-model smooth flat)                    ; RSX; Vulkan: flat interpolation in the shader
(defgfxenum logic-op clear and and-reverse copy and-inverted no-op xor or nor equivalent invert
  or-reverse copy-inverted or-inverted nand set)
(defgfxenum index-type uint16 uint32 uint8)
(defgfxenum input-rate vertex instance constant)
;; what a descriptor holds (Vulkan's order)
(defgfxenum descriptor-type sampler combined-image-sampler sampled-image storage-image uniform-texel-buffer
  storage-texel-buffer uniform-buffer storage-buffer uniform-buffer-dynamic storage-buffer-dynamic input-attachment)
(defgfxenum draw-kind direct indexed indirect indexed-indirect)
(defgfxenum dispatch-kind direct indirect)
;; viewport coordinate swizzle (Vulkan's VkViewportCoordinateSwizzleNV order)
(defgfxenum viewport-swizzle positive-x negative-x positive-y negative-y positive-z negative-z positive-w negative-w)
;; conservative rasterization mode (Vulkan's VkConservativeRasterizationModeEXT order)
(defgfxenum conservative-raster disabled overestimate underestimate)
;; conditional rendering predicate: unconditional, never, non-zero value, or two 64-bit values equal/not-equal
(defgfxenum condition-mode always never non-zero equal not-equal)
;; textures and samplers: 1D is d2 with height 1; 1D array is d2-array with height 1
(defgfxenum texture-kind none d2 d3 cube d2-shadow cube-shadow d2-array cube-array d2-array-shadow cube-array-shadow buffer)
;; texfmt.lisp: rows, Z order, the GS's local memory (by the format's size; -s PSMCT16S's block
;; order, -z the Z formats' blocks, -zs PSMZ16S's); amd-tiled: Liverpool's tile mode TILE-MODE
;; (src/isa/pm4/tile.lisp); morton-yx: Z order with y in bit 0 (the PS Vita's swizzled textures and
;; surfaces); tile32: 32 x 32 tiles of rows, the tiles in rows (the PS Vita's tiled ones): src/isa/gxm/layout.lisp;
;; tile8: 8 x 8 tiles in Z order inside, the tiles in rows, the rows from the image's bottom up (the 3DS's
;; textures and render targets): src/isa/pica/format.lisp; block-linear: NVIDIA's GOBs of 64 bytes by 8 rows
;; in blocks of 2^h GOBs high and 2^d deep, TILE-MODE h in bits 3:0 and d in bits 7:4 (src/isa/sm53/gob.lisp)
(defgfxenum texture-layout linear morton gs-swizzle gs-swizzle-s gs-swizzle-z gs-swizzle-zs amd-tiled
  morton-yx tile32 tile8 block-linear)
(defgfxenum component-swizzle identity zero one r g b a)
(defgfxenum address-mode repeat mirrored-repeat clamp-to-edge clamp-to-border mirror-clamp-to-edge
  clamp mirror-once-clamp-to-border mirror-once-clamp    ; the RSX's (GL's CLAMP, mirror once)
  region-clamp region-repeat)                           ; the GS's CLAMP, the PS1's texture window: see sampler
(defgfxenum filter nearest linear convolution)          ; convolution: the RSX's quincunx/gaussian
(defgfxenum mipmap-mode nearest linear none)            ; none: level 0 only (RSX, GL's non-mip filters)
(defgfxenum reduction-mode average min max)             ; weighted average, minimum, maximum (Vulkan 1.2)
;; how primitives cover pixels and attributes interpolate: Vulkan's (pixel centres, the top-left
;; rule, perspective-correct); the PS1's (spans stepped by a 16.16 DDA from the top vertex, pixels
;; whose top-left corner is inside, attributes in 20.12 from the first vertex:
;; src/isa/psxgpu/prim.lisp); the GS's (pixel corners in 12.4, the top-left rule: src/isa/gs/draw.lisp)
;; the Voodoo's: pixel centres in 12.4, the top-left rule, every attribute stepped by whole pixels from
;; the pixel of vertex A by its d/dx and d/dy (src/isa/voodoo/raster.lisp)
(defgfxenum raster-rules vulkan psx-spans gs-corners voodoo
  ;; the DS's 3D engine: convex polygons of up to 10 vertices drawn as spans between their left and
  ;; right edges, a line at a time, colours and texel coordinates interpolated along the edges then
  ;; across the span with the vertices' W (perspective-correct), depth Z linear or W
  ;; (src/isa/ndsgx/raster.lisp)
  nds-spans)
;; how dithering narrows an 8-bit channel: ADD the matrix value to it, then truncate (the PS1's);
;; ORDERED, the channel scaled to the narrow levels against a threshold of 16 steps (the Voodoo's)
(defgfxenum dither-rule add ordered)
;; the operands of a combine stage (STAGE): what a fixed-function colour combiner reads. SHADE the
;; iterated (Gouraud) colour, TEXEL0/1 a texture unit's texel, CONSTANT0/1 two constant colours, PREVIOUS
;; the stage before, DEPTH the iterated depth's high bits, LOD and LOD-FRACTION the level of detail;
;; -ALPHA the alpha of the same source, in every channel (the Voodoo's combine units and its TMUs'
;; texture combine units, the N64's colour combiner)
(defgfxenum combine-source
  zero one shade shade-alpha texel0 texel0-alpha texel1 texel1-alpha constant0 constant0-alpha
  constant1 constant1-alpha previous previous-alpha depth lod lod-fraction w)
;; what the fog factor comes from: a vertex's FOG (the GS's), a table indexed by 1/w (the Voodoo's),
;; the iterated alpha, the iterated depth's high bits, the iterated w's integer bits, the FOG-LUT
;; indexed by the depth (the 3DS's)
(defgfxenum fog-source vertex table iterated-alpha iterated-depth iterated-w
  depth-table                                           ; a table of densities by the pixel's stored depth (the DS's)
  depth-lut)
;; a texture-environment combiner (ENV-STAGE, below; OpenGL's texture environment combine): what a
;; source reads (the iterated colour, fragment lighting's primary and secondary colours, texture units
;; 0-3, the combiner buffer, the stage's constant, the previous stage), which channels of it an operand
;; takes, and the operation of the three operands A B C
(defgfxenum env-source shade lit-primary lit-secondary texture0 texture1 texture2 texture3 buffer constant
  previous zero)
(defgfxenum env-operand color one-minus-color alpha one-minus-alpha red one-minus-red green one-minus-green
  blue one-minus-blue zero)
(defgfxenum env-op replace modulate add add-signed interpolate subtract dot3-rgb dot3-rgba multiply-add
  add-multiply)
;; what the depth buffer holds: the iterated z, or 1/w as a 4.12 float (the Voodoo's W-buffer)
(defgfxenum depth-kind z w-float)
;; a pixel mask: none, a 32-bit pattern rotated a pixel at a time, a 8 x 4 pattern by position
(defgfxenum stipple-mode none rotate pattern)
;; what a texel does to the fragment's colour Cf (the GS's TFX, the PS1's raw and modulated textures):
;; modulate Ct * Cf / 128 (saturated), decal Ct, highlight Ct * Cf / 128 + Af, highlight2 the same
;; with the texel's alpha; channels as integers (128 is 1.0). TOON: the fragment's colour is a table's
;; entry by its red channel, then modulated; TOON-HIGHLIGHT: the red channel as grey, modulated, plus
;; the table's entry (the DS's polygon modes 2, by DISP3DCNT bit 1; src/isa/ndsgx/raster.lisp)
(defgfxenum texture-function modulate decal highlight highlight2 toon toon-highlight)
;; the combine equation's operands: colours A B D, the factor C (below)
(defgfxenum combine-color source destination zero)
(defgfxenum combine-alpha source destination fixed)
;; which pixels the combine applies to: all, or those whose source alpha's top bit is set (the
;; GS's PABE; the PS1's textured pixels, whose texel's bit 15 is that bit)
(defgfxenum combine-select all source-alpha-msb)
;; the combine equations a guest GPU can state, declared by its description (the PS1's four
;; semi-transparency modes: src/isa/psxgpu/gp0.lisp): ((a b c d fixed) ...) as codes. A GPU host
;; that plans each equation when the presenter is built (the PICA's blend: src/present/pcraster.lisp)
;; reads them; one that plans at run time (the Voodoo's) does not need them
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *gfx-combines* nil)
  (defun gfx-declare-combine (a b c d fixed)
    (unless (member (list a b c d fixed) *gfx-combines* :test #'equal)
      (setq *gfx-combines* (append *gfx-combines* (list (list a b c d fixed))))))
  (defun gfx-combine-channel-form (a b d fixed s8 d5)
    "the stored 5-bit channel under the combine equation ((A - B) * FIXED >> 7) + D (codes), clamped to
     0..31 (docs/gfx.md, 'Combining'): an expression of S8, the source's 8-bit channel (the guest keeps its
     top 5 bits), and D5, the stored channel (symbols). What a GPU host's fixed-function unit must equal
     (CONFIG-MATCH: the PICA's blend, the SGX's)"
    (flet ((term (x) (cond ((= x (gfx-code combine-color source)) `(ash ,s8 -3))
                           ((= x (gfx-code combine-color destination)) d5)
                           (t 0))))
      `(min (max (+ (ash (* (- ,(term a) ,(term b)) ,fixed) -7) ,(term d)) 0) 31))))
(defmacro gfx-declare-combines (&rest equations)
  "EQUATIONS ((a b c d fixed) ...), A B D combine-color names, C a combine-alpha name, FIXED 0-255:
   the combine equations the description can state, for the GPU hosts that plan them at build time"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     ,@(mapcar (lambda (e)
                 `(gfx-declare-combine (gfx-code combine-color ,(first e)) (gfx-code combine-color ,(second e))
                                       (gfx-code combine-alpha ,(third e)) (gfx-code combine-color ,(fourth e))
                                       ,(fifth e)))
               equations)))
;; what a pixel that fails the alpha test still writes (the GS's AFAIL): nothing, the colour
;; only, the depth only, the colour but not its alpha
(defgfxenum alpha-fail keep color-only depth-only rgb-only)

(defgfxstate
  ;; what is drawn
  (primitive (:part :vertex-input)
    (topology (enum topology)) (restart u1) (restart-index u32 #xFFFFFFFF) (patch-points u8))
  ;; the programs, element s for the stage s (a shade-stage code, shade.lisp: vertex,
  ;; fragment, tessellation control and evaluation, geometry, compute). IDENTITY is
  ;; the program's (a guest's address or hash, a host's module); PREFIX the identity
  ;; of a program that runs before it in the same stage, as one program (0: none;
  ;; Maxwell's VertexA before VertexB, the dual vertex program)
  (program (:index 6 :part :shaders)
    (identity u64) (prefix u64))
  (vertex-binding (:index 16 :count t :part :vertex-input)
    (stride u32) (input-rate (enum input-rate)) (divisor u32 1))
  (vertex-attribute (:index 32 :part :vertex-input)     ; element i = shader location i
    (enable u1) (binding u8) (format u32) (offset u32))
  ;; where it lands
  (viewport (:index 16 :count t :part :pre-rasterization)
    (x f32) (y f32) (width f32) (height f32) (min-depth f32) (max-depth f32 1.0)
    (swizzle-x (enum viewport-swizzle) 0) (swizzle-y (enum viewport-swizzle) 2)
    (swizzle-z (enum viewport-swizzle) 4) (swizzle-w (enum viewport-swizzle) 6))
  (scissor (:index 16 :count t :part :pre-rasterization)
    (x s32) (y s32) (width u32) (height u32))
  (raster (:part :pre-rasterization)
    (discard u1) (depth-clamp u1) (depth-clip u1 1)
    (depth-negative-one u1)                             ; clip z in [-w, w] (VK_EXT_depth_clip_control)
    (cull-mode (enum cull-mode)) (front-face (enum front-face))
    (polygon-mode-front (enum polygon-mode)) (polygon-mode-back (enum polygon-mode))
    (line-width f32 1.0) (provoking-vertex (enum provoking-vertex))
    (line-stipple u1) (line-stipple-factor u32 1) (line-stipple-pattern u16 #xFFFF)
    (shade-model (enum shade-model)) (point-size f32 1.0)  ; Vulkan: both in the shaders
    (rules (enum raster-rules))                         ; coverage and interpolation
    (dither u1)                                         ; the dither matrix added before a narrow target
    (dither-rule (enum dither-rule)) (dither-size u8 4) ; how, and a 4 x 4 or a 2 x 2 matrix
    (line-skip u8)                                      ; 0 every line, 2 even lines skipped, 3 odd (GS SCANMSK)
    (conservative (enum conservative-raster)))          ; conservative rasterization mode (VK_EXT_conservative_rasterization)
  ;; transform feedback / stream-out: captures post-geometry vertices into up to 4 output buffers
  (stream-out (:part :pre-rasterization)
    (enable u1))
  ;; the coordinates of immediate vertices (below): OFFSET is what the GPU
  ;; adds to a vertex as it receives it (the PS1's drawing offset; the GS's
  ;; XYOFFSET, negated), already added to IMMEDIATE's x and y; positions
  ;; have XY-FRACTION fractional bits (PS1 0, GS 4), texel coordinates
  ;; UV-FRACTION; PERSPECTIVE: textures are addressed by S T Q instead
  (coordinates (:part :pre-rasterization)
    (offset-x s32) (offset-y s32) (xy-fraction u8) (uv-fraction u8) (perspective u1)
    ;; y grows up from row ORIGIN-HEIGHT - 1 (the Voodoo's fbzMode bit 17, fbiInit3's Y origin)
    (origin-bottom u1) (origin-height u16))
  (depth-bias (:part :pre-rasterization)
    (enable u1) (constant f32) (clamp f32) (slope f32))
  ;; per-fragment tests
  (depth (:part :fragment-shader)
    (test u1) (write u1) (compare (enum compare-op)) (bounds-test u1) (bounds-min f32) (bounds-max f32 1.0)
    (kind (enum depth-kind)) (source-constant u1) (constant u16)) ; SOURCE-CONSTANT: CONSTANT is tested, not the pixel's
  (stencil (:part :fragment-shader)
    (test u1))
  (alpha-test (:part :fragment-shader)                  ; RSX; Vulkan: a discard in the fragment shader
    (enable u1) (compare (enum compare-op) 7) (reference f32) (fail (enum alpha-fail)))
  (stencil-face (:index 2 :part :fragment-shader)      ; element 0 front, 1 back
    (fail-op (enum stencil-op)) (pass-op (enum stencil-op)) (depth-fail-op (enum stencil-op))
    (compare (enum compare-op)) (compare-mask u32 #xFF) (write-mask u32 #xFF) (reference u32))
  (multisample (:part :fragment-output)
    (samples u8 1) (sample-mask u32 #xFFFFFFFF) (alpha-to-coverage u1) (alpha-to-one u1))
  ;; colour output
  (blend (:index 8 :count t :part :fragment-output)    ; element i = colour attachment i
    (enable u1)
    (src-color (enum blend-factor) 1) (dst-color (enum blend-factor)) (color-op (enum blend-op))
    (src-alpha (enum blend-factor) 1) (dst-alpha (enum blend-factor)) (alpha-op (enum blend-op))
    (write-mask u4 #xF) (write-enable u1 1)              ; mask bits: 0 R, 1 G, 2 B, 3 A
    (write-bits u32 #xFFFFFFFF))                         ; the stored pixel's bits a draw may change (GS FBMSK)
  (blend-constant (:part :fragment-output)
    (r f32) (g f32) (b f32) (a f32))
  (logic-op (:part :fragment-output)
    (enable u1) (op (enum logic-op) 3))
  ;; the PS1's and the GS's blending, on colour target 0's channels as
  ;; stored (5 bits in the PS1's VRAM, 8 in the GS's 32-bit buffers):
  ;; ((A - B) * C >> 7) + D, C an alpha where 128 is 1.0 (FIXED for the
  ;; constant), then clamped to the channel's range (CLAMP 1) or wrapped to
  ;; it (0, the GS's COLCLAMP off). The PS1's four semi-transparency modes
  ;; are its cases: B/2+F/2 (source destination fixed 64 destination), B+F
  ;; (source zero fixed 128 destination), B-F (zero source fixed 128
  ;; destination), B+F/4 (source zero fixed 32 destination). SELECT: every
  ;; pixel, or only those whose source alpha's top bit is set.
  (combine (:part :fragment-output)
    (enable u1) (a (enum combine-color)) (b (enum combine-color) 1) (c (enum combine-alpha))
    (d (enum combine-color) 1) (fixed u8 128) (select (enum combine-select)) (clamp u1 1))
  ;; the mask bit: the top bit of a stored pixel's alpha (the PS1's bit 15,
  ;; the GS's alpha MSB). FORCE sets it in every pixel written (the PS1's
  ;; GP0(E6h) bit 0, the GS's FBA); with TEST a pixel is written only where
  ;; the destination's bit is PASS (the PS1's check: 0; the GS's DATE, DATM)
  (mask-bit (:part :fragment-output)
    (force u1) (test u1) (pass u1))
  ;; added to the 8-bit channels before they are narrowed to the target's,
  ;; when RASTER DITHER is on: element x + 4y for pixel (x mod 4, y mod 4)
  (dither-matrix (:index 16 :part :fragment-output)
    (value s8))
  ;; fog: the colour mixed with by a factor f from SOURCE (a vertex's FOG, 255 none: the GS's):
  ;; Cout = f * Cfog + (1 - f) * Cin, the first term 0 with ADD-ZERO, the second with MULT-ZERO;
  ;; CONSTANT: Cout = Cin + Cfog (the Voodoo's fogMode bits 1, 2, 5)
  (fog (:part :fragment-shader)
    (enable u1) (r u8) (g u8) (b u8) (source (enum fog-source)) (add-zero u1) (mult-zero u1) (constant u1))
  ;; the fog factor of a table SOURCE: entry i (8.0) and the step to entry i+1 (6.2), indexed by the
  ;; exponent and the high mantissa bits of 1/w, the step scaled by the low ones (the Voodoo's fogTable)
  (fog-table (:index 64 :part :fragment-shader)
    (value u8) (delta u8))
  ;; combine stages, in order: out = clamp((A - B) * C + D) on each channel, of the operands of
  ;; COMBINE-SOURCE (as 0..1), C as 1 - C with C-COMPLEMENT, out as 1 - out with INVERT; stage i reads
  ;; stage i - 1's result as PREVIOUS. COUNT 0: no stages, the texture function of TEXTURE 0 instead
  ;; (the PS1's, the GS's). The Voodoo: its TMUs' texture combine units, the last TMU first, then the
  ;; colour and alpha combine units of fbzColorPath (src/isa/voodoo/sem.lisp)
  (stage (:index 4 :count t :part :fragment-shader)
    (color-a (enum combine-source)) (color-b (enum combine-source)) (color-c (enum combine-source))
    (color-c-complement u1) (color-d (enum combine-source)) (color-invert u1)
    (alpha-a (enum combine-source)) (alpha-b (enum combine-source)) (alpha-c (enum combine-source))
    (alpha-c-complement u1) (alpha-d (enum combine-source)) (alpha-invert u1))
  ;; texture-environment combiner stages, in order, on 8-bit channels (0..255 as 0..1): each stage reads
  ;; three operands for colour and three for alpha (ENV-SOURCE, through ENV-OPERAND), combines them by
  ;; ENV-OP (replace A; modulate A*B; add A+B; add-signed A+B-0.5; interpolate A*C+B*(1-C); subtract A-B;
  ;; dot3 4((A-0.5).(B-0.5)), in RGB or RGBA; multiply-add A*B+C; add-multiply (A+B)*C), clamps, then
  ;; multiplies by SCALE (1, 2, 4) and clamps; CONSTANT is the stage's #xAABBGGRR. The buffer (ENV-BUFFER's
  ;; colour at first) a stage reads is the one the stage before it left: with BUFFER-COLOR (-ALPHA) a
  ;; stage puts its result's colour (alpha) in the buffer the next stage reads. The 3DS's six TEV stages
  ;; (src/isa/pica/frag.lisp has the arithmetic). COUNT 0: none
  (env-stage (:index 6 :count t :part :fragment-shader)
    (color-source0 (enum env-source)) (color-source1 (enum env-source)) (color-source2 (enum env-source))
    (color-operand0 (enum env-operand)) (color-operand1 (enum env-operand)) (color-operand2 (enum env-operand))
    (alpha-source0 (enum env-source)) (alpha-source1 (enum env-source)) (alpha-source2 (enum env-source))
    (alpha-operand0 (enum env-operand) 2) (alpha-operand1 (enum env-operand) 2) (alpha-operand2 (enum env-operand) 2)
    (color-op (enum env-op)) (alpha-op (enum env-op)) (color-scale u8 1) (alpha-scale u8 1) (constant u32)
    (buffer-color u1) (buffer-alpha u1))
  (env-buffer (:part :fragment-shader)
    (color u32))
  ;; GX's texture environment (the GameCube's TEV, src/isa/gx/raster.lisp has the arithmetic), in
  ;; integers: COUNT stages, each D + ((1 - C) A + C B) + BIAS times SCALE (BIAS 3: a compare, its kind
  ;; (SCALE << 1) | SUB) on colour and on alpha, into register DEST (0 PREV, 1-3 C0-C2). A B C D are
  ;; GX's operand codes (colour 0-15: CPREV APREV C0 A0 C1 A1 C2 A2 TEXC TEXA RASC RASA ONE HALF
  ;; KONST ZERO; alpha 0-7: APREV A0 A1 A2 TEXA RASA KONST ZERO); KONST-COLOR and KONST-ALPHA select
  ;; the constant; RAS the rasterized channel (0 colour 0, 1 colour 1, 7 zero) read through swap
  ;; table RAS-SWAP; TEXTURE and COORDINATE the texel read through TEX-SWAP, white when
  ;; TEXTURE-ENABLE is 0. The registers' first values, the constants and the alpha test's references
  ;; are per draw: the draw's data block (src/present/envshade.lisp)
  (tev-stage (:index 16 :count t :part :fragment-shader)
    (color-a u8) (color-b u8) (color-c u8) (color-d u8) (color-bias u8) (color-sub u1) (color-scale u8)
    (color-clamp u1) (color-dest u8)
    (alpha-a u8) (alpha-b u8) (alpha-c u8) (alpha-d u8) (alpha-bias u8) (alpha-sub u1) (alpha-scale u8)
    (alpha-clamp u1) (alpha-dest u8)
    (konst-color u8) (konst-alpha u8) (ras u8) (ras-swap u8) (tex-swap u8) (texture u8) (coordinate u8)
    (texture-enable u1))
  ;; GX's swap tables: the channel (0 r, 1 g, 2 b, 3 a) each output channel takes
  (tev-swap (:index 4 :part :fragment-shader)
    (r u8) (g u8 1) (b u8 2) (a u8 3))
  ;; GX's alpha test: two compares (0 never, 1 <, 2 =, 3 <=, 4 >, 5 /=, 6 >=, 7 always) of the alpha
  ;; against the draw's references, joined by LOGIC (0 and, 1 or, 2 xor, 3 xnor); ENABLE 0: none
  (tev-alpha (:part :fragment-shader)
    (enable u1) (compare0 u8 7) (compare1 u8 7) (logic u8))
  ;; the NV2A's register combiners (src/isa/nv2a/combine.lisp has the arithmetic), as the Kelvin
  ;; class's words ([XEMU] psh_regs.h): COUNT general stages, each with its colour and alpha input
  ;; words (four operands A B C D, a byte each: register 0-15, alpha channel bit 4, mapping bits 5-7),
  ;; output words (destinations of AB, CD and their sum or mux; dot products, scale and bias, blue to
  ;; alpha) and two constants (ARGB8888). FINAL: the final combiner's two input words (A B C D, E F G)
  ;; and its constants; FLAGS is COMBINER_CONTROL above its count (the mux bit, unique constants).
  ;; The texture stages: STAGE-PROGRAM (5 bits a stage, PS_TEXTUREMODES), OTHER-INPUT (the dot
  ;; product mappings and which earlier stage a stage reads), DOT-MAPPING
  (rc-stage (:index 8 :count t :part :fragment-shader)
    (color-in u32) (color-out u32) (alpha-in u32) (alpha-out u32) (factor0 u32) (factor1 u32))
  (rc-final (:part :fragment-shader)
    (enable u1) (in0 u32) (in1 u32) (factor0 u32) (factor1 u32) (flags u32) (stage-program u32)
    (other-input u32) (dot-mapping u32))
  ;; fog of source DEPTH-LUT: for the depth d (1 - d with FOG-DEPTH FLIP) times 128, entry i = its whole
  ;; part, k = VALUE (0..2047 as 0..1) plus DELTA (signed, the same scale) times its fraction, clamped to
  ;; [0, 1]: the factor of the incoming colour, Cout = k * Cin + (1 - k) * Cfog (FOG's f is 1 - k). The
  ;; 3DS's fog LUT
  (fog-lut (:index 128 :part :fragment-shader)
    (value u16) (delta s16))
  (fog-depth (:part :fragment-shader)
    (flip u1))
  ;; per-fragment lighting (the 3DS's): COUNT lights, light i of the sum being LIGHT (ldb (byte 3 (* 3 i))
  ;; ORDER); the normal (and tangent) the interpolated quaternion's rotation of +z (+x), the view vector the
  ;; interpolated one. Each light adds (diffuse (N.L) + ambient) to the primary colour and (specular0 d0 +
  ;; specular1 d1 (rr rg rb)) to the secondary, both times its spot and distance factors; AMBIENT is added
  ;; to the primary at the end. A factor is a table of 256 entries (src/isa/pica/derive.lisp: the 3DS's
  ;; lighting LUTs, read from the GPU's own copy) indexed by an input: input k of LUT-INPUT (4 bits each:
  ;; 0 N.H, 1 V.H, 2 N.V, 3 L.N, 4 -L.spot, 5 the half vector's projection on the tangent), absolute (|x|
  ;; or max(x, 0), 0..1) with bit k of LUT-ABSOLUTE or signed (-1..1), times 2^(scale) (LUT-SCALE, 4
  ;; bits each: 0..3 as 1, 2, 4, 8, 6 0.25, 7 0.5); the factors k: 0 d0, 1 d1, 2 spot, 3 fresnel, 4 rb,
  ;; 5 rg, 6 rr, each on with bit k of LUT-ENABLE. CONFIG is the LUT configuration (which factors it has).
  ;; FRESNEL bit 0 (1): the fresnel factor is the primary's (secondary's) alpha. CLAMP-HIGHLIGHTS: no
  ;; specular where N.L is 0. SHADOW: texture SHADOW-SELECT's colour (0-3, 3 the procedural texture) is the
  ;; shadow, inverted (1 - x) with SHADOW-MODE bit 2; a light whose SHADOW is on has its diffuse term
  ;; (without the ambient) times it with SHADOW-MODE bit 0, its specular with bit 1; bit 3: the alphas the
  ;; fresnel bits choose times its alpha. BUMP: texture BUMP-SELECT's colour (2 x - 1) is the surface's
  ;; normal (1; its z made sqrt(1 - x^2 - y^2) with BUMP-RENORM) or tangent (2), before the quaternion's
  ;; rotation; 3: both zero
  (lighting (:part :fragment-shader)
    (enable u1) (count u8) (order u32) (config u8) (ambient u32) (fresnel u8) (clamp-highlights u1)
    (lut-enable u8) (lut-input u32) (lut-absolute u8) (lut-scale u32) (shadow u1) (bump u8)
    (shadow-select u8) (shadow-mode u8) (bump-select u8) (bump-renorm u1))
  ;; a light of LIGHTING: its colours (#x00BBGGRR), position (a direction with DIRECTIONAL), spot
  ;; direction, the distance factor's table on with DISTANCE (index scale * |L| + bias); TWO-SIDED: |N.L|
  ;; instead of max(N.L, 0); GEOMETRIC0 (1): specular0 (1) times the geometric factor N.L / |H|^2; SPOT:
  ;; the spot factor on
  (light (:index 8 :part :fragment-shader)
    (specular0 u32) (specular1 u32) (diffuse u32) (ambient u32) (x f32) (y f32)
    (z f32) (spot-x f32) (spot-y f32) (spot-z f32) (directional u1)
    (two-sided u1) (geometric0 u1) (geometric1 u1) (spot u1) (distance u1) (shadow u1) (distance-bias f32)
    (distance-scale f32))
  ;; a procedural texture (the 3DS's unit 3): from texture coordinate COORDINATE's |u| and |v|, each
  ;; shifted (U-SHIFT, V-SHIFT: 0 none, 1 odd, 2 even rows), with NOISE moved by a noise of AMPLITUDE,
  ;; PHASE and FREQUENCY per axis, clamped (U-CLAMP, V-CLAMP: 0 to zero, 1 to the edge, 2 repeat, 3
  ;; mirrored repeat, 4 pulse), combined into one value (COLOR-COMBINER, ALPHA-COMBINER: 0 u, 1 u^2, 2 v,
  ;; 3 v^2, 4 (u + v) / 2, 5 (u^2 + v^2) / 2, 6 min(sqrt(u^2 + v^2), 1), 7 min, 8 max, 9 the
  ;; rounded max), mapped through a table and looked up in a colour table of WIDTH entries from OFFSET
  ;; (FILTER: 0 nearest, 1 linear); SEPARATE-ALPHA: alpha by its own combiner and map. The tables are
  ;; the GPU's own copy (src/isa/pica/proctex.lisp has the computation)
  (proctex (:part :fragment-shader)
    (enable u1) (coordinate u8) (u-clamp u8) (v-clamp u8) (color-combiner u8) (alpha-combiner u8)
    (separate-alpha u1) (noise u1) (u-shift u8) (v-shift u8) (u-amplitude f32) (v-amplitude f32)
    (u-phase f32) (v-phase f32) (u-frequency f32) (v-frequency f32) (filter u8) (width u32) (offset u32))
  ;; the faces of texture 0 when it is a cube (the 3DS's: each face's own ADDRESS, face i the Vulkan layer i:
  ;; +x -x +y -y +z -z); a shadow texture's BIAS (in the 24-bit depth's units) subtracted from the
  ;; fragment's depth before the comparison
  (cube-face (:index 6 :part :fragment-shader)
    (address u32))
  (shadow-texture (:part :fragment-shader)
    (bias u32))
  ;; a colour key: a pixel whose colour after texturing (before the combine) is R G B is not drawn
  (chroma-key (:part :fragment-shader)
    (enable u1) (r u8) (g u8) (b u8))
  ;; a pixel mask (the Voodoo's stipple register): MODE, the 32 bits of PATTERN
  (stipple (:part :fragment-shader)
    (mode (enum stipple-mode)) (pattern u32))
  ;; render targets: formats belong to the pipeline, views and area to the pass.
  ;; ADDRESS fields are guest memory (an RSX surface or buffer lives at an
  ;; effective address; 0 for none); views and buffers are host identities.
  ;; A run-time cache relates the two.
  (color-target (:index 8 :count t :part :fragment-output)
    (format u32))
  (depth-target (:part :fragment-output)
    (format u32) (stencil-format u32))
  ;; LAYOUT is how a target lies in guest memory (texfmt.lisp): PITCH is
  ;; the bytes between rows (linear, and a row's bytes in block-linear), or
  ;; the width in pixels (gs-swizzle). TILE-MODE: the tiled layout's mode,
  ;; as TEXTURE's (block-linear: the block).
  ;; READ: the draws of the pass may read the attachment where they write
  ;; it (an input attachment: the pixel's colour), which its image's
  ;; layout in the pass allows (Vulkan: GENERAL)
  (attachment (:index 8 :binding t)
    (view u64) (address u64) (pitch u32) (layout (enum texture-layout)) (read u1) (tile-mode u8))
  (depth-attachment (:binding t)
    (view u64) (stencil-view u64) (address u64) (pitch u32) (layout (enum texture-layout)) (tile-mode u8))
  (pass (:binding t)
    (active u1) (x s32) (y s32) (width u32) (height u32) (layers u32 1))
  ;; bindings
  (pipeline (:binding t)
    (handle u64))
  (vertex-buffer (:index 16 :binding t)                ; FREQUENCY and MODULO: the RSX's, vertex v
    (buffer u64) (offset u64) (size u64) (address u64)  ; reads element v / f (or v mod f with modulo)
    (frequency u32) (modulo u1))
  (index (:binding t)
    (buffer u64) (offset u64) (size u64) (type (enum index-type)) (address u64))
  ;; transform feedback / stream-out target buffers (up to 4 streams)
  (stream-out-buffer (:index 4 :binding t)
    (buffer u64) (offset u64) (size u64) (address u64) (stride u32))
  ;; conditional rendering / predication: skips draws and clears based on memory/query state
  (condition (:binding t)
    (mode (enum condition-mode)) (invert u1) (address u64) (buffer u64) (offset u64))
  ;; the constant buffers the programs read (Vulkan's uniform buffers):
  ;; element i in the guest's numbering (the Switch: bind group s's slot k
  ;; at 18 s + k, the groups vertex, tessellation control and evaluation,
  ;; geometry, fragment from s 0). ADDRESS and SIZE in the guest's memory
  ;; (SIZE 0: none); BUFFER and OFFSET where the presenter staged their
  ;; bytes (src/core/gfx/input.lisp)
  (constant-buffer (:index 90 :binding t)
    (address u64) (size u32) (buffer u64) (offset u64))
  (descriptor-set (:index 8 :binding t)
    (handle u64))
  ;; the descriptors the draws read: element b is binding b of set 0 (the
  ;; presenter's: textures 0..19, 20 colour attachment 0 read in place). BOUND
  ;; 0: none. A sampled image's VIEW, SAMPLER and the image's LAYOUT (a
  ;; VkImageLayout). However the commands put it there (GFX-DESCRIPTOR)
  (descriptor (:index 21 :binding t)
    (bound u1) (type (enum descriptor-type)) (view u64) (sampler u64) (layout u32))
  ;; textures: element i is texture unit i (a guest's numbering; the RSX:
  ;; 0..15 fragment, 16..19 vertex). FORMAT is a format code, ADDRESS guest
  ;; memory; the swizzle selects, for each output R G B A, a channel of the
  ;; format (r g b a: the format's own channels) or a constant. CONTROL is
  ;; what the shader must do that no view can (src/present/README.md).
  ;; An indexed format (texfmt.lisp: index4, index8...) looks its texels up
  ;; in a CLUT of CLUT-FORMAT at CLUT-ADDRESS (CLUT-LAYOUT, CLUT-PITCH),
  ;; from entry CLUT-OFFSET (the GS's CLUT buffer: where it was loaded
  ;; from). FUNCTION and USE-ALPHA say what the texel does to the colour
  ;; (USE-ALPHA 0: the alpha stays the fragment's, the GS's TCC);
  ;; ZERO-DISCARD: a texel stored as 0 is not drawn (the PS1's); a texel
  ;; without alpha gets ALPHA1, or ALPHA0 for a clear 1-bit alpha, and with
  ;; BLACK-CLEAR 0 when its colour is black (the GS's TEXA); TILE-MODE the amd-tiled layout's mode, or the
  ;; block-linear layout's block (TEXTURE-LAYOUT)
  (texture (:index 20 :binding t)
    (enable u1) (kind (enum texture-kind)) (format u32) (address u64) (layout (enum texture-layout))
    (pitch u32) (width u16) (height u16) (depth u16 1) (levels u8 1) (border u1)
    (layers u16 1) (base-layer u16) (base-level u8) (samples u8 1)
    (swizzle-r (enum component-swizzle) r) (swizzle-g (enum component-swizzle) g)
    (swizzle-b (enum component-swizzle) b) (swizzle-a (enum component-swizzle) a)
    (srgb u4) (unnormalized u1) (control u16)
    (clut-format u32) (clut-address u64) (clut-layout (enum texture-layout)) (clut-pitch u32)
    (clut-offset u16) (function (enum texture-function) 1) (use-alpha u1 1) (zero-discard u1)
    (alpha0 u8) (alpha1 u8 #x80) (black-clear u1) (tile-mode u8))
  (sampler (:index 20 :binding t)                       ; element i samples texture i
    (address-u (enum address-mode)) (address-v (enum address-mode)) (address-w (enum address-mode))
    (min-filter (enum filter)) (mag-filter (enum filter)) (mipmap-mode (enum mipmap-mode))
    (lod-bias f32) (min-lod f32) (max-lod f32 1000.0) (anisotropy f32 1.0)
    (compare-enable u1) (compare (enum compare-op))
    (reduction (enum reduction-mode))
    (border-r f32) (border-g f32) (border-b f32) (border-a f32)
    ;; region-clamp: coordinates clamp to [U0, U1] (texels); region-repeat:
    ;; u becomes (u AND U0) OR U1 (the GS's CLAMP; the PS1's texture window:
    ;; U0 = NOT mask, U1 = offset AND mask)
    (region-u0 u16) (region-u1 u16) (region-v0 u16) (region-v1 u16))
  ;; immediate vertices: those of a primitive a GPU receives one by one (the
  ;; PS1's, the GS's), not in vertex buffers. Positions as COORDINATES says,
  ;; offset added; COLOR #xAABBGGRR; U V texel coordinates (UV-FRACTION),
  ;; S T Q when COORDINATES PERSPECTIVE; FOG 255 no fog. COUNT of them make
  ;; the next draw (PRIMITIVE TOPOLOGY). W: the vertex's W as the GPU keeps it for perspective-correct
  ;; interpolation, an integer (the DS's, normalised to 16 bits a polygon). 10 of them: the DS's
  ;; polygons after clipping.
  (immediate (:index 10 :count t :binding t)
    (x s32) (y s32) (z u32) (color u32) (u s32) (v s32) (s f32) (tt f32) (q f32 1.0) (fog u8 255) (w u32))
  ;; a CLUT buffer: the colours indexed texels look up as the GPU holds them (the GS's 256 entries, loaded
  ;; from local memory by TEX0's CLD; a 16-bit CLUT's in their low halves), TEXTURE 0 CLUT-FORMAT their format
  (clut (:index 256 :binding t)
    (value u32))
  ;; events
  (draw (:event t)
    (serial u32) (kind (enum draw-kind)) (count u32) (instances u32) (first u32) (vertex-offset s32)
    (first-instance u32) (buffer u64) (offset u64) (draw-count u32) (stride u32))
  (clear (:event t)
    (serial u32) (aspects u4)                           ; bit 0 colour, 1 depth, 2 stencil
    (write-mask u4 #xF)                                 ; colour channels written (RSX), bits R G B A
    (stencil-mask u8 #xFF)                              ; stencil bits written (Maxwell RESPECT_STENCIL_MASK)
    (layer u16 0)                                       ; array layer cleared (Maxwell RT_ARRAY_INDEX)
    (attachment u8) (r f32) (g f32) (b f32) (a f32) (depth f32) (stencil u32)
    (x s32) (y s32) (width u32) (height u32))
  (flip (:event t)                                      ; an image shown: display buffer BUFFER
    (serial u32) (buffer u8) (address u64) (width u32) (height u32) (pitch u32) (format u32))
  (dispatch (:event t)                                  ; a compute workgroup dispatch
    (serial u32) (kind (enum dispatch-kind))
    (x u32) (y u32) (z u32)
    (base-x u32) (base-y u32) (base-z u32)
    (block-x u32) (block-y u32) (block-z u32)
    (shared-memory u32)
    (buffer u64) (offset u64)))

;;; ---- for matchers ----------------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defstruct (gfx-op (:conc-name gop-))
    name           ; the operation: draw, clear, flip...
    fn             ; its function GFX-<NAME>, of the state and PARAMS
    params         ; ((name type) ...), after the state (implicit)
    body           ; its meaning, unexpanded (GS forms on the state GFX)
    writes         ; the (group field) pairs it assigns
    doc)

  (defvar *gfx-ops* nil "the graphics machine's operations (DEFGFXOP), in definition order")

  (defun gfx-op (name &optional (errorp t))
    "the operation NAME (any package) of the graphics machine"
    (or (find (symbol-name name) *gfx-ops* :key (lambda (o) (symbol-name (gop-name o))) :test #'string=)
        (and errorp (error "the graphics machine has no operation ~S (DEFGFXOP)" name))))

  (defun gfx-op-of-fn (fn)
    "the operation whose function is FN, or nil"
    (and (symbolp fn) (find fn *gfx-ops* :key #'gop-fn)))

  (defun gfx-collect-writes (body)
    "the (group field) pairs that BODY assigns with (setf (gs ...) ...), (incf (gs ...)) or
     (decf (gs ...)), or through a call of an operation (GFX-DRAW ...), in order of first appearance"
    (let ((out nil))
      (labels ((note (place)
                 (when (and (consp place) (eq (car place) 'gs))
                   (pushnew (list (second place) (car (last place))) out :test #'equal)))
               (walk (x)
                 (when (consp x)
                   (case (car x)
                     (setf (do ((places (cdr x) (cddr places))) ((null places)) (note (car places))))
                     ((incf decf) (note (second x))))
                   (let ((op (gfx-op-of-fn (car x))))
                     (when op
                       (dolist (w (gop-writes op)) (pushnew w out :test #'equal))))
                   (mapc #'walk x))))
        (walk body))
      (nreverse out))))

;; the accessors DEFGFXSTATE made (gfx-<group>-<field>) are part of the vocabulary
(eval-when (:compile-toplevel :load-toplevel :execute)
  (export (mapcar (lambda (f) (gfx-sym 'gfx (gff-slot f))) *gfx-fields*) :core))

;;; ---- the machine and its operations ---------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defstruct (gpu-info (:conc-name gpu-))
    name state doc)

  (defvar *gpus* nil "the graphics machines (DEFGPU)")

  (defun find-gpu (name)
    (or (find (symbol-name name) *gpus* :key (lambda (g) (symbol-name (gpu-name g))) :test #'string=)
        (error "unknown graphics machine ~S (DEFGPU)" name))))

(defmacro defgpu (name &key state doc)
  "declare the graphics machine NAME: its state type STATE (registers: DEFREGS)"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *gpus* (append (remove ',name *gpus* :key #'gpu-name)
                          (list (make-gpu-info :name ',name :state ',state :doc ,doc))))
     ',name))

;; (defgfxop name ((param type) ...) "doc" body...): an operation of the
;; graphics machine, the function (GFX-<NAME> gfx param...) -> nil; BODY
;; changes the state GFX with GS forms (or calls another operation)
(defmacro defgfxop (name params &body body)
  (let ((doc (and (stringp (car body)) (cdr body) (car body)))
        (fn (gfx-sym 'gfx name)))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (setq *gfx-ops* (append (remove ',name *gfx-ops* :key #'gop-name)
                                 (list (make-gfx-op :name ',name :fn ',fn :params ',params :body ',body
                                                    :writes (gfx-collect-writes ',body) :doc ,doc)))))
       (defun ,fn (gfx ,@(mapcar #'first params))
         ,@(and doc (list doc))
         (declare (type gfx gfx) ,@(mapcar (lambda (p) `(type ,(gfx-lisp-type (second p)) ,(first p))) params))
         ,@(if doc (cdr body) body)
         nil))))

;; (defgfxread name ((param type) ...) "doc" body...): a primitive of the graphics
;; machine that reads (guest memory, through the state's formats) rather than
;; changes the state: the function (GFX-<NAME> gfx param...) -> BODY's value, its
;; meaning. Its host side is matched per format (vk-op-plan's format operations).
(defmacro defgfxread (name params &body body)
  (let ((doc (and (stringp (car body)) (cdr body) (car body)))
        (fn (gfx-sym 'gfx name)))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (setq *gfx-ops* (append (remove ',name *gfx-ops* :key #'gop-name)
                                 (list (make-gfx-op :name ',name :fn ',fn :params ',params :body ',body
                                                    :writes nil :doc ,doc)))))
       (defun ,fn (gfx ,@(mapcar #'first params))
         ,@(and doc (list doc))
         (declare (type gfx gfx) (ignorable gfx)
                  ,@(mapcar (lambda (p) `(type ,(gfx-lisp-type (second p)) ,(first p))) params))
         ,@(if doc (cdr body) body)))))

(defgpu gfx :state gfx :doc "the abstract graphics machine every GPU, guest or host, is described by")

(defgfxop draw ((kind (enum draw-kind)) (count u32) (instances u32) (first u32) (vertex-offset s32)
                (first-instance u32))
  "A draw of COUNT vertices (or indices) and INSTANCES instances with the current state"
  (setf (gs draw kind) kind (gs draw count) count (gs draw instances) instances (gs draw first) first
        (gs draw vertex-offset) vertex-offset (gs draw first-instance) first-instance)
  (setf (gs draw serial) (wrap 32 (+ (gs draw serial) 1))))

(defgfxop draw-indirect ((kind (enum draw-kind)) (buffer u64) (offset u64) (draw-count u32) (stride u32))
  "DRAW-COUNT draws whose parameters are read from BUFFER at OFFSET, STRIDE apart"
  (setf (gs draw kind) kind (gs draw buffer) buffer (gs draw offset) offset
        (gs draw draw-count) draw-count (gs draw stride) stride)
  (setf (gs draw serial) (wrap 32 (+ (gs draw serial) 1))))

(defgfxop clear ((aspects u4) (attachment u8) (r f32) (g f32) (b f32) (a f32) (depth f32) (stencil u32)
                 (x s32) (y s32) (width u32) (height u32))
  "A clear of ASPECTS of the rectangle: colour attachment ATTACHMENT to (r g b a), depth, stencil"
  (setf (gs clear aspects) aspects (gs clear attachment) attachment
        (gs clear r) r (gs clear g) g (gs clear b) b (gs clear a) a
        (gs clear depth) depth (gs clear stencil) stencil
        (gs clear x) x (gs clear y) y (gs clear width) width (gs clear height) height)
  (setf (gs clear write-mask) #xF
        (gs clear stencil-mask) #xFF
        (gs clear layer) 0)
  (setf (gs clear serial) (wrap 32 (+ (gs clear serial) 1))))

(defgfxop clear-masked ((aspects u4) (attachment u8) (mask u4) (r f32) (g f32) (b f32) (a f32) (depth f32)
                        (stencil u32) (x s32) (y s32) (width u32) (height u32))
  "GFX-CLEAR that writes only the colour channels in MASK (bits R G B A)"
  (gfx-clear gfx aspects attachment r g b a depth stencil x y width height)
  (setf (gs clear write-mask) mask))

(defgfxop descriptor ((binding u8) (type (enum descriptor-type)) (view u64) (sampler u64) (layout u32))
  "binding BINDING of set 0 as the next draws read it: a TYPE descriptor of VIEW, SAMPLER, image LAYOUT"
  (setf (gs descriptor binding bound) 1 (gs descriptor binding type) type (gs descriptor binding view) view
        (gs descriptor binding sampler) sampler (gs descriptor binding layout) layout))

(defgfxop flip ((buffer u8) (address u64) (width u32) (height u32) (pitch u32) (format u32))
  "show the image at guest ADDRESS, WIDTH x HEIGHT, PITCH bytes a row, of surface format
   FORMAT (a canonical format code): the guest's display buffer BUFFER"
  (setf (gs flip buffer) buffer (gs flip address) address (gs flip width) width (gs flip height) height
        (gs flip pitch) pitch (gs flip format) format)
  (setf (gs flip serial) (wrap 32 (+ (gs flip serial) 1))))

(defgfxop dispatch ((x u32) (y u32) (z u32))
  "A compute dispatch of an (X, Y, Z) workgroup grid with the current compute program and bindings"
  (setf (gs dispatch kind) (gfx-code dispatch-kind direct)
        (gs dispatch x) x (gs dispatch y) y (gs dispatch z) z
        (gs dispatch base-x) 0 (gs dispatch base-y) 0 (gs dispatch base-z) 0)
  (setf (gs dispatch serial) (wrap 32 (+ (gs dispatch serial) 1))))

(defgfxop dispatch-indirect ((buffer u64) (offset u64))
  "A compute dispatch whose (X, Y, Z) workgroup grid is read from BUFFER at OFFSET"
  (setf (gs dispatch kind) (gfx-code dispatch-kind indirect)
        (gs dispatch buffer) buffer (gs dispatch offset) offset)
  (setf (gs dispatch serial) (wrap 32 (+ (gs dispatch serial) 1))))

;;; ---- topologies a host does not have -----------------------------------------------------------
;;;
;;; (defgfxrewrite from to &key group indices close): a draw of topology FROM
;;; is a draw of topology TO over a list of the guest's vertices: GROUP of
;;; them at a time each give INDICES (positions in the group; a last group
;;; that is not whole is dropped), or, with CLOSE, every vertex then the
;;; first again; with neither, the same vertices. A presenter draws FROM
;;; through these when its host has no such topology (the RSX's quads,
;;; quad strips, polygons and line loops on Vulkan).

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *gfx-rewrites* nil "((from to group indices close) ...), topology codes"))

(defmacro defgfxrewrite (from to &key (group 0) indices close)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *gfx-rewrites*
           (append (remove ,(gfx-enum-code 'topology from) *gfx-rewrites* :key #'first)
                   (list (list ,(gfx-enum-code 'topology from) ,(gfx-enum-code 'topology to) ,group ',indices
                               ,(if close t nil)))))
     ',from))

(defgfxrewrite quad-list triangle-list :group 4 :indices (0 1 2 0 2 3))  ; quad a b c d: a b c, a c d
(defgfxrewrite quad-strip triangle-strip)                              ; the same vertices, the same triangles
(defgfxrewrite polygon triangle-fan)                                   ; convex: a fan from the first vertex
(defgfxrewrite line-loop line-strip :close t)                          ; the closing line back to the first

(defmacro define-gfx-rewrites ()
  "GFX-REWRITE-TOPOLOGY, GFX-REWRITE-INDEXED, GFX-REWRITE-COUNT and GFX-REWRITE-SOURCE from
   *GFX-REWRITES*, for code that is lowered (no lists at run time)"
  `(progn
     (defun gfx-rewrite-topology (topology)
       "the topology a draw of TOPOLOGY is drawn as"
       (declare (type u8 topology))
       (case topology ,@(mapcar (lambda (r) `(,(first r) ,(second r))) *gfx-rewrites*) (otherwise topology)))
     (defun gfx-rewrite-indexed (topology)
       "1 when a draw of TOPOLOGY is drawn over a list of its vertices (indices)"
       (declare (type u8 topology))
       (case topology
         (,(loop for r in *gfx-rewrites* when (or (> (third r) 0) (fifth r)) collect (first r)) 1)
         (otherwise 0)))
     (defun gfx-rewrite-count (topology count)
       "how many vertices of the list a draw of COUNT vertices of TOPOLOGY is drawn over"
       (declare (type u8 topology) (type u32 count))
       (case topology
         ,@(loop for r in *gfx-rewrites*
                 when (> (third r) 0) collect `(,(first r) (* ,(length (fourth r)) (floor count ,(third r))))
                 when (fifth r) collect `(,(first r) (if (< count 2) count (+ count 1))))
         (otherwise count)))
     (defun gfx-rewrite-source (topology h count)
       "the position, among the draw's COUNT vertices, of element H of the list it is drawn over"
       (declare (type u8 topology) (type u32 h count))
       (case topology
         ,@(loop for r in *gfx-rewrites*
                 when (> (third r) 0)
                   collect `(,(first r)
                             (+ (* ,(third r) (floor h ,(length (fourth r))))
                                (case (mod h ,(length (fourth r)))
                                  ,@(loop for o in (fourth r) for k from 0 collect `(,k ,o))
                                  (otherwise 0))))
                 when (fifth r) collect `(,(first r) (if (>= h count) 0 h)))
         (otherwise h)))))

(define-gfx-rewrites)

;;; ---- shared core:gfx state copy, format translation, and geometry helpers --------------------

(defmacro define-gfx-copy-fn (name &key fmt-fn src-first doc)
  "Define (NAME ...) copying every core:gfx field from source to destination, optionally converting format fields via FMT-FN."
  (let* ((params (if src-first '(src dst) '(dst src)))
         (fmt-fields '(("COLOR-TARGET" "FORMAT")
                       ("DEPTH-TARGET" "FORMAT")
                       ("DEPTH-TARGET" "STENCIL-FORMAT")
                       ("VERTEX-ATTRIBUTE" "FORMAT"))))
    `(defun ,name ,params
       ,@(when doc (list doc))
       (declare (type gfx dst src))
       ,@(mapcar (lambda (f)
                   (let* ((acc (gfx-sym 'gfx (gff-slot f)))
                          (conv (and fmt-fn
                                     (member (list (symbol-name (gff-group f)) (symbol-name (gff-name f)))
                                             fmt-fields :test #'equal))))
                     (if (and (gff-index f) (not (gff-count f)))
                         `(dotimes (i ,(gff-index f))
                            (setf (aref (,acc dst) i)
                                  ,(if conv `(,fmt-fn (aref (,acc src) i)) `(aref (,acc src) i))))
                         `(setf (,acc dst)
                                ,(if conv `(,fmt-fn (,acc src)) `(,acc src))))))
                 *gfx-fields*)
       ,(if src-first 0 nil))))

(define-gfx-copy-fn gfx-copy-state :doc "Copy every field of core:gfx state SRC into DST.")

(defun gfx-finite-f32 (v fallback)
  "Return single-float V when finite, else FALLBACK."
  (declare (type f32 v fallback))
  (if (/= (logand (f32-bits v) #x7F800000) #x7F800000) v fallback))

(defun gfx-clamp01 (v)
  "Clamp single-float V to [0.0, 1.0], mapping NaN to 0.0."
  (declare (type f32 v))
  (if (>= v 0.0) (if (<= v 1.0) v 1.0) 0.0))

(defun gfx-clamp-rect (gx gy gw gh pw ph)
  "Clamp signed rectangle (GX, GY, GW, GH) against pass bounds PW x PH -> (values x0 y0 cw ch)."
  (declare (type s32 gx gy) (type u32 gw gh pw ph))
  (let* ((x0 (min (the s32 pw) (max 0 gx)))
         (y0 (min (the s32 ph) (max 0 gy)))
         (x1 (the s32 (min (the s64 pw) (+ (the s64 gx) gw))))
         (y1 (the s32 (min (the s64 ph) (+ (the s64 gy) gh)))))
    (declare (type s32 x0 y0 x1 y1))
    (values x0 y0 (if (> x1 x0) (- x1 x0) 0) (if (> y1 y0) (- y1 y0) 0))))

(defun gfx-normalize-viewports (pg)
  "Convert lower-left origins, flip negative viewport widths/heights, and clamp depth range onto [0, 1] in PG."
  (declare (type gfx pg))
  (let ((lower-left (and (/= (gfx-ref pg coordinates origin-bottom) 0)
                         (> (gfx-ref pg coordinates origin-height) 0)))
        (oh (float (gfx-ref pg coordinates origin-height) 1.0)))
    (declare (type f32 oh))
    (dotimes (i (max 1 (min (gfx-ref pg viewport count) 16)))
      (let ((vw (gfx-finite-f32 (gfx-ref pg viewport i width) 0.0))
            (vh (gfx-finite-f32 (gfx-ref pg viewport i height) 0.0)))
        (declare (type f32 vw vh))
        (when lower-left
          (setf (gfx-ref pg viewport i y) (- oh (gfx-finite-f32 (gfx-ref pg viewport i y) 0.0))
                vh (- 0.0 vh)))
        (setf (gfx-ref pg viewport i width) vw
              (gfx-ref pg viewport i height) vh
              (gfx-ref pg viewport i min-depth) (gfx-clamp01 (gfx-ref pg viewport i min-depth))
              (gfx-ref pg viewport i max-depth) (gfx-clamp01 (gfx-ref pg viewport i max-depth)))
        (when (< vw 0.0)
          (setf (gfx-ref pg viewport i x) (+ (gfx-finite-f32 (gfx-ref pg viewport i x) 0.0) vw)
                (gfx-ref pg viewport i width) (- 0.0 vw)))
        (when (< vh 0.0)
          (setf (gfx-ref pg viewport i y) (+ (gfx-finite-f32 (gfx-ref pg viewport i y) 0.0) vh)
                (gfx-ref pg viewport i height) (- 0.0 vh))))))
  nil)

(defun gfx-viewport-y-up-flip-p (g)
  "Return 1 when viewport 0 of G (Vulkan Y-down NDC convention) requires clip-space Y negation on a Y-up NDC host (D3D12/Metal), else 0."
  (declare (type gfx g))
  (let* ((vh (gfx-finite-f32 (gfx-ref g viewport 0 height) 0.0))
         (eff-vh (if (/= (gfx-ref g coordinates origin-bottom) 0) (- 0.0 vh) vh)))
    (declare (type f32 vh eff-vh))
    (if (< eff-vh 0.0) 0 1)))

(defun gfx-tex-dims-valid-p (w h d layers levels is-3d is-cube max-2d max-3d max-layers max-levels)
  "Return T when texture dimensions W x H x D, LAYERS, and LEVELS fit host limits MAX-2D / MAX-3D / MAX-LAYERS / MAX-LEVELS."
  (declare (type u32 w h d layers levels max-2d max-3d max-layers max-levels) (type u8 is-3d is-cube))
  (let* ((ed (if (/= is-3d 0) (if (= d 0) 1 d) 1))
         (el (if (/= is-3d 0) 1 (if (= layers 0) 1 layers)))
         (em (if (= levels 0) 1 levels))
         (cur (max w h ed))
         (lim 1))
    (declare (type u32 ed el em cur lim))
    (when (or (= w 0) (= h 0)) (return-from gfx-tex-dims-valid-p nil))
    (when (if (/= is-3d 0)
              (or (> w max-3d) (> h max-3d) (> ed max-3d))
              (or (> w max-2d) (> h max-2d) (> el max-layers)
                  (and (/= is-cube 0) (or (/= w h) (/= el 6)))))
      (return-from gfx-tex-dims-valid-p nil))
    (dotimes (i 32)
      (when (<= cur 1) (return))
      (setq cur (ash cur -1) lim (+ lim 1)))
    (<= em (min lim max-levels))))

(defun gfx-clamp-scissor (dst src idx pw ph)
  "Clamp scissor IDX from SRC into DST within pass bounds PW x PH."
  (declare (type gfx dst src) (type u32 idx pw ph))
  (let* ((rx (gfx-ref src scissor idx x))
         (rw (gfx-ref src scissor idx width))
         (rh (gfx-ref src scissor idx height))
         (ry (if (and (/= (gfx-ref src coordinates origin-bottom) 0) (< rh #x10000))
                 (let ((oh (if (> (gfx-ref src coordinates origin-height) 0)
                               (gfx-ref src coordinates origin-height)
                               ph)))
                   (declare (type u32 oh))
                   (the s32 (- (the s64 oh) (+ (the s64 (gfx-ref src scissor idx y)) (the s64 rh)))))
                 (gfx-ref src scissor idx y)))
         (scx (min (max rx 0) (the s32 pw)))
         (scy (min (max ry 0) (the s32 ph)))
         (aw (if (< rx 0) (+ (the s32 rw) rx) (the s32 rw)))
         (ah (if (< ry 0) (+ (the s32 rh) ry) (the s32 rh))))
    (declare (type s32 rx ry scx scy aw ah) (type u32 rw rh))
    (setf (gfx-ref dst scissor idx x) scx
          (gfx-ref dst scissor idx y) scy
          (gfx-ref dst scissor idx width) (max 0 (min aw (- (the s32 pw) scx)))
          (gfx-ref dst scissor idx height) (max 0 (min ah (- (the s32 ph) scy)))))
  nil)

(defmacro gfx-reset-single-target-pass (dst width height color-fmt color-view vs ps topology)
  "Configure DST as a single-target fullscreen/quad pass of WIDTH x HEIGHT with TOPOLOGY."
  `(progn
     (dotimes (i 16) (setf (gfx-ref ,dst vertex-attribute i enable) 0))
     (setf (gfx-ref ,dst color-target count) 1 (gfx-ref ,dst color-target 0 format) ,color-fmt
           (gfx-ref ,dst attachment 0 view) ,color-view (gfx-ref ,dst blend count) 1
           (gfx-ref ,dst depth-target format) 0 (gfx-ref ,dst depth-target stencil-format) 0
           (gfx-ref ,dst depth-attachment view) 0 (gfx-ref ,dst program 0 identity) ,vs
           (gfx-ref ,dst program 1 identity) ,ps (gfx-ref ,dst primitive topology) ,topology
           (gfx-ref ,dst raster polygon-mode-front) (gfx-code polygon-mode fill)
           (gfx-ref ,dst raster cull-mode) (gfx-code cull-mode none)
           (gfx-ref ,dst raster front-face) (gfx-code front-face counter-clockwise)
           (gfx-ref ,dst raster depth-clip) 1 (gfx-ref ,dst depth-bias enable) 0
           (gfx-ref ,dst depth test) 0 (gfx-ref ,dst depth write) 0 (gfx-ref ,dst stencil test) 0
           (gfx-ref ,dst multisample samples) 1 (gfx-ref ,dst multisample alpha-to-coverage) 0
           (gfx-ref ,dst multisample sample-mask) #xFFFFFFFF (gfx-ref ,dst vertex-binding count) 0
           (gfx-ref ,dst viewport count) 1 (gfx-ref ,dst viewport 0 x) 0.0 (gfx-ref ,dst viewport 0 y) 0.0
           (gfx-ref ,dst viewport 0 width) (float ,width 1.0) (gfx-ref ,dst viewport 0 height) (float ,height 1.0)
           (gfx-ref ,dst viewport 0 min-depth) 0.0 (gfx-ref ,dst viewport 0 max-depth) 1.0
           (gfx-ref ,dst scissor count) 1)))

(defun gfx-init-overlay-gfx (dst src width height color-fmt color-view vs ps)
  "Configure DST from SRC as a single-target fullscreen/quad overlay pass of WIDTH x HEIGHT."
  (declare (type gfx dst src) (type u32 width height color-fmt) (type u64 color-view vs ps))
  (gfx-copy-state dst src)
  (dotimes (i 8)
    (setf (gfx-ref dst color-target i format) 0 (gfx-ref dst attachment i view) 0)
    (when (> i 0)
      (setf (gfx-ref dst blend i enable) 0 (gfx-ref dst blend i write-enable) 1 (gfx-ref dst blend i write-mask) 0)))
  (gfx-reset-single-target-pass dst width height color-fmt color-view vs ps (gfx-code topology triangle-strip))
  nil)

(defun gfx-init-clear-gfx (dst width height color-fmt color-view vs ps write-mask x y w h)
  "Configure DST as a single-target fullscreen clear pass of WIDTH x HEIGHT with WRITE-MASK."
  (declare (type gfx dst) (type u32 width height color-fmt w h) (type s32 x y) (type u8 write-mask)
           (type u64 color-view vs ps))
  (dotimes (i 8)
    (setf (gfx-ref dst color-target i format) 0 (gfx-ref dst attachment i view) 0
          (gfx-ref dst blend i enable) 0 (gfx-ref dst blend i write-enable) 1 (gfx-ref dst blend i write-mask) 0))
  (gfx-reset-single-target-pass dst width height color-fmt color-view vs ps (gfx-code topology triangle-list))
  (setf (gfx-ref dst logic-op enable) 0
        (gfx-ref dst blend 0 write-mask) (logand write-mask #xF)
        (gfx-ref dst scissor 0 x) (if (> w 0) x 0)
        (gfx-ref dst scissor 0 y) (if (> w 0) y 0)
        (gfx-ref dst scissor 0 width) (if (> w 0) w width)
        (gfx-ref dst scissor 0 height) (if (> w 0) h height))
  nil)

(defun gfx-clamp-scissors (dst src pw ph)
  "Clamp all active scissor rectangles from SRC into DST within pass bounds PW x PH."
  (declare (type gfx dst src) (type u32 pw ph))
  (dotimes (i (max 1 (min (gfx-ref dst scissor count) 16)))
    (gfx-clamp-scissor dst src i pw ph))
  nil)

(defun gfx-align-up-span (row-bytes rows &optional (align 256))
  "Byte span of ROWS rows with each row aligned up to ALIGN (power of two, default 256)."
  (declare (type u64 row-bytes rows) (type u32 align))
  (let ((mask (wrap 64 (- align 1))))
    (declare (type u64 mask))
    (* (wrap 64 (logand (+ row-bytes mask) (lognot mask))) rows)))

(defun gfx-vertex-buffer-bytes (gfx b max-v &optional (cap #x100000))
  "Guest byte span to stage for vertex binding B of GFX, clamped by buffer size and CAP."
  (declare (type gfx gfx) (type u32 b max-v cap))
  (let* ((sz (gfx-ref gfx vertex-buffer b size))
         (stride (gfx-ref gfx vertex-binding b stride))
         (inst-p (= (gfx-ref gfx vertex-binding b input-rate) (gfx-code input-rate instance)))
         (elem-cnt (if inst-p
                       (+ (gfx-ref gfx draw first-instance)
                          (max 1 (ceiling (max 1 (gfx-ref gfx draw instances))
                                          (max 1 (gfx-ref gfx vertex-binding b divisor)))))
                       max-v))
         (need (max 16 (* (the u64 (max 16 stride)) elem-cnt))))
    (declare (type u64 sz need) (type u32 stride elem-cnt))
    (the u32 (min cap (if (and (> sz 0) (<= sz cap)) sz need)))))

(defun gfx-overlay-ndc-rect (x0 y0 w h pw ph lower-left)
  "Compute NDC quad bounds for rectangle (X0, Y0, W, H) in PW x PH -> (values nx0 ny0 nx1 ny1)."
  (declare (type double-float x0 y0 w h) (type u32 pw ph))
  (let* ((fpw (float (max 1 pw) 1d0))
         (fph (float (max 1 ph) 1d0))
         (nx0 (float (- (/ (* 2.0d0 x0) fpw) 1.0d0) 1.0))
         (nx1 (float (- (/ (* 2.0d0 (+ x0 w)) fpw) 1.0d0) 1.0))
         (ny0 (float (if lower-left (- (/ (* 2.0d0 y0) fph) 1.0d0) (- 1.0d0 (/ (* 2.0d0 y0) fph))) 1.0))
         (ny1 (float (if lower-left (- (/ (* 2.0d0 (+ y0 h)) fph) 1.0d0) (- 1.0d0 (/ (* 2.0d0 (+ y0 h)) fph))) 1.0)))
    (declare (type double-float fpw fph) (type f32 nx0 ny0 nx1 ny1))
    (values nx0 ny0 nx1 ny1)))

(defun gfx-overlay-uv-rect (sx0 sy0 w h du dv tex-w tex-h)
  "Compute normalized UV quad bounds -> (values u0 v0 u1 v1)."
  (declare (type double-float sx0 sy0 w h du dv) (type u32 tex-w tex-h))
  (let ((su (/ 1.0d0 (float (max 1 tex-w) 1d0)))
        (sv (/ 1.0d0 (float (max 1 tex-h) 1d0))))
    (declare (type double-float su sv))
    (values (float (* sx0 su) 1.0) (float (* sy0 sv) 1.0)
            (float (* (+ sx0 (* du w)) su) 1.0) (float (* (+ sy0 (* dv h)) sv) 1.0))))

(defun gfx-index-bytes (itype)
  "Byte stride (1, 2, or 4) of canonical core:gfx INDEX-TYPE code ITYPE."
  (declare (type u8 itype))
  (cond ((= itype (gfx-code index-type uint8)) 1)
        ((= itype (gfx-code index-type uint16)) 2)
        (t 4)))

(defun gfx-topology-direct-p (topology)
  "1 when canonical TOPOLOGY can draw without tessellation or geometry stages, 0 for patch/adjacency."
  (declare (type u8 topology))
  (if (or (= topology (gfx-code topology patch-list))
          (= topology (gfx-code topology line-list-with-adjacency))
          (= topology (gfx-code topology line-strip-with-adjacency))
          (= topology (gfx-code topology triangle-list-with-adjacency))
          (= topology (gfx-code topology triangle-strip-with-adjacency)))
      0
      1))

(defun gfx-tex-levels (w h d is-cube levels)
  "Clamp mip count LEVELS to the valid mip chain length for W x H x D."
  (declare (type u32 w h d levels))
  (let ((mx (max w h (if is-cube 1 d)))
        (lim 1))
    (declare (type u32 mx lim))
    (loop while (> mx 1) do (setq mx (ash mx -1) lim (+ lim 1)))
    (min (max 1 levels) lim)))

(defun gfx-bl-level-bh (rows bh)
  "Block height (log2 GOBs) for a block-linear mip level ROWS block-rows high from base BH."
  (declare (type u32 rows bh))
  (let ((gy (ash (+ rows 7) -3))
        (lbh bh))
    (declare (type u32 gy lbh))
    (loop while (and (> lbh 0) (<= gy (ash 1 (- lbh 1)))) do (setq lbh (- lbh 1)))
    lbh))

(defconstant +gfx-fnv-offset+ #xCBF29CE484222325 "64-bit FNV-1a offset basis.")
(defconstant +gfx-fnv-prime+ #x100000001B3 "64-bit FNV-1a prime.")

(defun gfx-mix (h v)
  "64-bit FNV-1a step mixing V into accumulator H."
  (declare (type u64 h v))
  (wrap 64 (* (logxor h v) +gfx-fnv-prime+)))

(defun gfx-clamp-va-span (addr size limit)
  "Clamp byte span [ADDR, ADDR + SIZE) inside [1, LIMIT), returning 0 if invalid or empty."
  (declare (type u64 addr size limit))
  (when (or (= addr 0) (>= addr limit) (= size 0))
    (return-from gfx-clamp-va-span 0))
  (let ((rem (- limit addr)))
    (declare (type u64 rem))
    (if (< size rem) size rem)))

(defun gfx-depth-swizzle-component (s sc stencil-p &optional (stencil-chan (gfx-code component-swizzle g)))
  "Map canonical swizzle channel S of a depth/stencil texture given stencil channel SC and STENCIL-P."
  (declare (type u32 s sc stencil-chan))
  (cond (stencil-p
         (cond ((= s sc) stencil-chan)
               ((= s (gfx-code component-swizzle one)) (gfx-code component-swizzle one))
               (t (gfx-code component-swizzle zero))))
        ((= s (gfx-code component-swizzle zero)) (gfx-code component-swizzle zero))
        ((= s (gfx-code component-swizzle one)) (gfx-code component-swizzle one))
        (t (gfx-code component-swizzle r))))

(defmacro gfx-map-swizzle (gfx u s-var pack-fn &body map-expr)
  "Evaluate MAP-EXPR across the 4 swizzle channels of GFX texture U and combine via PACK-FN."
  `(let ((c0 0) (c1 0) (c2 0) (c3 0))
     (declare (type u32 c0 c1 c2 c3))
     (dotimes (o 4)
       (let* ((,s-var (case o
                        (0 (gfx-ref ,gfx texture ,u swizzle-r))
                        (1 (gfx-ref ,gfx texture ,u swizzle-g))
                        (2 (gfx-ref ,gfx texture ,u swizzle-b))
                        (otherwise (gfx-ref ,gfx texture ,u swizzle-a))))
              (v (progn ,@map-expr)))
         (declare (type u32 ,s-var v))
         (case o (0 (setq c0 v)) (1 (setq c1 v)) (2 (setq c2 v)) (otherwise (setq c3 v)))))
     (,pack-fn c0 c1 c2 c3)))

(defmacro gfx-zero-table (var n &rest specs)
  "Zero array/place SPECS across 0..N-1 binding index VAR."
  `(dotimes (,var ,n)
     ,@(loop for s in specs
             collect (if (consp s) `(setf ,@(loop for acc in s append `(,acc 0))) `(setf ,s 0)))))

(defmacro gfx-clear-table (var n id-expr free-fn &rest specs)
  "Free non-zero handles ID-EXPR across 0..N-1 via FREE-FN and zero SPECS, binding index VAR."
  (let ((h (gensym "H")))
    `(dotimes (,var ,n)
       (let ((,h ,id-expr))
         (declare (type u64 ,h))
         (when (/= ,h 0) (,free-fn ,h)))
       ,@(loop for s in specs
               collect (if (consp s) `(setf ,@(loop for acc in s append `(,acc 0))) `(setf ,s 0))))))

(defmacro gfx-drop-matching (var n match-arr key id-arr free-fn &rest specs)
  "Free and zero entries across 0..N-1 whose MATCH-ARR[VAR] = KEY and ID-ARR[VAR] /= 0."
  (let ((h (gensym "H")))
    `(dotimes (,var ,n)
       (let ((,h (aref ,id-arr ,var)))
         (declare (type u64 ,h))
         (when (and (= (aref ,match-arr ,var) ,key) (/= ,h 0))
           (,free-fn ,h)
           (setf (aref ,id-arr ,var) 0
                 ,@(loop for s in specs append `((aref ,s ,var) 0))))))))

(defmacro gfx-ring-store (slot-var cap next-place id-arr free-fn id-form &rest sets)
  "Store non-zero ID-FORM into ring cache ID-ARR at NEXT-PLACE, freeing evicted handle and assigning SETS (binding SLOT-VAR)."
  (let ((id (gensym "ID")))
    `(let ((,id ,id-form)
           (,slot-var ,next-place))
       (declare (type u32 ,id ,slot-var))
       (unless (= ,id 0)
         (unless (= (aref ,id-arr ,slot-var) 0)
           (,free-fn (aref ,id-arr ,slot-var)))
         (setf (aref ,id-arr ,slot-var) ,id
               ,@sets
               ,next-place (mod (+ ,slot-var 1) ,cap)))
       ,id)))

(defun gfx-clear-vb-slot (pg b)
  "Clear vertex buffer binding B in core:gfx PG."
  (declare (type gfx pg) (type u32 b))
  (setf (gfx-ref pg vertex-buffer b address) 0
        (gfx-ref pg vertex-buffer b buffer) 0
        (gfx-ref pg vertex-buffer b offset) 0
        (gfx-ref pg vertex-buffer b size) 0)
  nil)

(defun gfx-clear-targets (pg nrt)
  "Reset color-target/blend counts to NRT and clear all color/depth attachment formats and views in PG."
  (declare (type gfx pg) (type u32 nrt))
  (setf (gfx-ref pg color-target count) nrt
        (gfx-ref pg blend count) nrt)
  (dotimes (c 8)
    (setf (gfx-ref pg color-target c format) 0
          (gfx-ref pg attachment c view) 0))
  (setf (gfx-ref pg depth-target format) 0
        (gfx-ref pg depth-target stencil-format) 0
        (gfx-ref pg depth-attachment view) 0)
  nil)

(defun gfx-depth-state-info (gfx)
  "Return (values active-p dirty-p) for depth/stencil attachment usage in GFX."
  (declare (type gfx gfx))
  (let* ((da (gfx-ref gfx depth-attachment address))
         (df (gfx-ref gfx depth-target format))
         (active (and (/= da 0) (/= df 0)
                      (or (/= (gfx-ref gfx depth test) 0)
                          (/= (gfx-ref gfx depth write) 0)
                          (/= (gfx-ref gfx stencil test) 0))))
         (dirty (and active (or (/= (gfx-ref gfx depth write) 0)
                                (/= (gfx-ref gfx stencil test) 0)))))
    (declare (type u64 da) (type u32 df))
    (values active dirty)))

(defmacro gfx-write-overlay-quad-cbv (put32-fn cb-off x0 y0 w h pw ph lower-left sx0 sy0 du dv tex-w tex-h alpha-ref)
  "Write NDC rect, UV rect, alpha-ref, and 3 zero pad dwords (48 bytes total) via PUT32-FN at CB-OFF."
  `(progn
     (macrolet ((put-f (off v) `(,',put32-fn (wrap 32 (+ ,',cb-off ,off)) (f32-bits ,v))))
       (multiple-value-bind (nx0 ny0 nx1 ny1) (gfx-overlay-ndc-rect ,x0 ,y0 ,w ,h ,pw ,ph ,lower-left)
         (put-f 0 nx0) (put-f 4 ny0) (put-f 8 nx1) (put-f 12 ny1))
       (multiple-value-bind (u0 v0 u1 v1) (gfx-overlay-uv-rect ,sx0 ,sy0 ,w ,h ,du ,dv ,tex-w ,tex-h)
         (put-f 16 u0) (put-f 20 v0) (put-f 24 u1) (put-f 28 v1))
       (put-f 32 ,alpha-ref))
     (dotimes (k 3) (,put32-fn (wrap 32 (+ ,cb-off 36 (* 4 k))) 0))))

(defun gfx-trim-rtv-count (g)
  "Return active color-target count for G, trimming trailing UNKNOWN (0) RTV formats."
  (declare (type gfx g))
  (let ((raw (min (gfx-color-target-count g) 8))
        (active 0))
    (declare (type u32 raw active))
    (dotimes (c raw active)
      (when (/= (gfx-ref g color-target c format) 0)
        (setq active (+ c 1))))))

(defun gfx-hash-graphics-pipeline (g topo-val sample-count)
  "Compute a 64-bit FNV-1a key covering every baked graphics pipeline field of G."
  (declare (type gfx g) (type u32 topo-val sample-count))
  (let ((h +gfx-fnv-offset+)
        (nrtv (gfx-trim-rtv-count g))
        (db-en (if (/= (gfx-depth-bias-enable g) 0) 1 0)))
    (declare (type u64 h) (type u32 nrtv db-en))
    (setq h (gfx-mix h (gfx-ref g program 0 identity)))
    (setq h (gfx-mix h (gfx-ref g program 1 identity)))
    (setq h (gfx-mix h topo-val))
    (setq h (gfx-mix h (gfx-raster-polygon-mode-front g)))
    (setq h (gfx-mix h (gfx-raster-cull-mode g)))
    (setq h (gfx-mix h (gfx-raster-front-face g)))
    (setq h (gfx-mix h (if (zerop (gfx-raster-depth-clip g)) 1 0)))
    (setq h (gfx-mix h (if (zerop (gfx-ref g raster depth-negative-one)) 0 1)))
    (setq h (gfx-mix h db-en))
    (when (/= db-en 0)
      (setq h (gfx-mix h (f32-bits (gfx-depth-bias-constant g))))
      (setq h (gfx-mix h (f32-bits (gfx-depth-bias-clamp g))))
      (setq h (gfx-mix h (f32-bits (gfx-depth-bias-slope g)))))
    (setq h (gfx-mix h (gfx-depth-test g)))
    (setq h (gfx-mix h (gfx-depth-write g)))
    (setq h (gfx-mix h (gfx-depth-compare g)))
    (setq h (gfx-mix h (gfx-stencil-test g)))
    (when (/= (gfx-stencil-test g) 0)
      (setq h (gfx-mix h (logand (gfx-ref g stencil-face 0 compare-mask) #xFF)))
      (setq h (gfx-mix h (logand (gfx-ref g stencil-face 0 write-mask) #xFF)))
      (dotimes (f 2)
        (setq h (gfx-mix h (gfx-ref g stencil-face f fail-op)))
        (setq h (gfx-mix h (gfx-ref g stencil-face f depth-fail-op)))
        (setq h (gfx-mix h (gfx-ref g stencil-face f pass-op)))
        (setq h (gfx-mix h (gfx-ref g stencil-face f compare)))))
    (setq h (gfx-mix h (gfx-logic-op-enable g)))
    (when (/= (gfx-logic-op-enable g) 0)
      (setq h (gfx-mix h (gfx-logic-op-op g))))
    (setq h (gfx-mix h nrtv))
    (setq h (gfx-mix h (gfx-depth-target-format g)))
    (setq h (gfx-mix h (gfx-multisample-alpha-to-coverage g)))
    (setq h (gfx-mix h (gfx-multisample-sample-mask g)))
    (setq h (gfx-mix h sample-count))
    (dotimes (c 8)
      (setq h (gfx-mix h (gfx-ref g color-target c format)))
      (let ((wmask (if (zerop (gfx-ref g blend c write-enable)) 0 (logand (gfx-ref g blend c write-mask) #xF))))
        (setq h (gfx-mix h wmask))
        (setq h (gfx-mix h (gfx-ref g blend c enable)))
        (when (/= (gfx-ref g blend c enable) 0)
          (setq h (gfx-mix h (gfx-ref g blend c src-color)))
          (setq h (gfx-mix h (gfx-ref g blend c dst-color)))
          (setq h (gfx-mix h (gfx-ref g blend c color-op)))
          (setq h (gfx-mix h (gfx-ref g blend c src-alpha)))
          (setq h (gfx-mix h (gfx-ref g blend c dst-alpha)))
          (setq h (gfx-mix h (gfx-ref g blend c alpha-op))))))
    (dotimes (i 16)
      (when (/= (gfx-ref g vertex-attribute i enable) 0)
        (let ((slot (gfx-ref g vertex-attribute i binding)))
          (setq h (gfx-mix h (+ i 1)))
          (setq h (gfx-mix h (gfx-ref g vertex-attribute i format)))
          (setq h (gfx-mix h slot))
          (setq h (gfx-mix h (gfx-ref g vertex-attribute i offset)))
          (setq h (gfx-mix h (gfx-ref g vertex-binding slot input-rate)))
          (when (= (gfx-ref g vertex-binding slot input-rate) (gfx-code input-rate instance))
            (setq h (gfx-mix h (gfx-ref g vertex-binding slot divisor)))))))
    h))

(defun gfx-bl-level-bd (d bd level)
  "Block depth (log2 slices) for block-linear mip LEVEL from base depth D and base BD."
  (declare (type u32 d bd level))
  (let ((lbd bd))
    (declare (type u32 lbd))
    (loop for l from 1 to level do
      (let ((ld (max 1 (ash d (- l)))))
        (declare (type u32 ld))
        (when (and (> lbd 0) (<= ld (ash 1 (- lbd 1)))) (setq lbd (- lbd 1)))))
    lbd))

(defun gfx-align-up-u32 (val align)
  "Align 32-bit unsigned VAL up to power-of-two ALIGN."
  (declare (type u32 val align))
  (let ((mask (wrap 32 (- align 1))))
    (declare (type u32 mask))
    (logand (wrap 32 (+ val mask)) (lognot mask))))

(defun gfx-align-up-u64 (val align)
  "Align 64-bit unsigned VAL up to power-of-two ALIGN."
  (declare (type u64 val) (type u32 align))
  (let ((mask (wrap 64 (- align 1))))
    (declare (type u64 mask))
    (logand (wrap 64 (+ val mask)) (lognot mask))))

(defun gfx-pack4 (c0 c1 c2 c3)
  "Pack four 8-bit components C0..C3 into a 32-bit word."
  (declare (type u32 c0 c1 c2 c3))
  (logior c0 (ash c1 8) (ash c2 16) (ash c3 24)))

(defun gfx-surface-row-bytes (width pitch linear-p bpp)
  "Byte stride of one surface row given WIDTH, PITCH, LINEAR-P, and BPP."
  (declare (type u32 width pitch bpp))
  (if linear-p
      (max pitch (* width bpp))
      (if (> pitch 0) pitch (* width bpp))))

(defun gfx-texture-3d-p (kind)
  "Non-nil when canonical texture-kind KIND is 3D."
  (declare (type u8 kind))
  (= kind (gfx-code texture-kind d3)))

(defun gfx-texture-cube-p (kind)
  "Non-nil when canonical texture-kind KIND is a cubemap (plain or shadow)."
  (declare (type u8 kind))
  (or (= kind (gfx-code texture-kind cube)) (= kind (gfx-code texture-kind cube-shadow))))

(defun gfx-texture-d2-array-p (kind)
  "Non-nil when canonical texture-kind KIND is a 2D array (plain or shadow)."
  (declare (type u8 kind))
  (or (= kind (gfx-code texture-kind d2-array)) (= kind (gfx-code texture-kind d2-array-shadow))))

(defun gfx-texture-cube-array-p (kind)
  "Non-nil when canonical texture-kind KIND is a cubemap array (plain or shadow)."
  (declare (type u8 kind))
  (or (= kind (gfx-code texture-kind cube-array)) (= kind (gfx-code texture-kind cube-array-shadow))))

(defun gfx-cbuf-span-ok-p (addr size word limit)
  "Non-nil when 32-bit word index WORD lies inside [ADDR, ADDR + SIZE) and [1, LIMIT)."
  (declare (type u64 addr limit) (type u32 size word))
  (let* ((w64 word)
         (off (* 4 w64)))
    (declare (type u64 w64 off))
    (and (/= addr 0) (< addr limit) (<= (+ off 4) size) (<= (+ addr off 4) limit))))

(defun gfx-clamp-edge-p (mode)
  "Non-nil when canonical sampler ADDRESS-MODE clamps to edge or clamp."
  (declare (type u8 mode))
  (or (= mode (gfx-code address-mode clamp-to-edge)) (= mode (gfx-code address-mode clamp))))

(defun gfx-fit-rect (sw sh aw ah)
  "Fit aspect AW:AH centered inside SW x SH -> x | (y << 16) | (w << 32) | (h << 48), or 0 when degenerate."
  (declare (type u32 sw sh aw ah))
  (if (or (= aw 0) (= ah 0) (= sw 0) (= sh 0))
      0
      (let* ((wide (if (> (* sw ah) (* sh aw)) 1 0))
             (w (if (= wide 1) (min sw (floor (+ (* sh aw) (floor ah 2)) ah)) sw))
             (h (if (= wide 1) sh (min sh (floor (+ (* sw ah) (floor aw 2)) aw))))
             (x (floor (- sw w) 2)) (y (floor (- sh h) 2)))
        (declare (type u64 w h x y))
        (logior (ldb (byte 16 0) x) (ash (ldb (byte 16 0) y) 16) (ash (ldb (byte 16 0) w) 32)
                (ash (ldb (byte 16 0) h) 48)))))

(defmacro gfx-put-4x32 (put32-fn off w0 w1 w2 w3)
  "Write four 32-bit words W0..W3 at consecutive 4-byte offsets from OFF via PUT32-FN."
  `(progn
     (,put32-fn (wrap 32 ,off) ,w0)
     (,put32-fn (wrap 32 (+ ,off 4)) ,w1)
     (,put32-fn (wrap 32 (+ ,off 8)) ,w2)
     (,put32-fn (wrap 32 (+ ,off 12)) ,w3)))

(defmacro gfx-drain-retire-queue (in-flight-p cur prev cnt prev-cnt free-fn)
  "Free retired handles in CUR/PREV queues, deferring by one frame when IN-FLIGHT-P is true."
  `(if ,in-flight-p
       (progn
         (dotimes (i ,prev-cnt)
           (unless (= (aref ,prev i) 0) (,free-fn (aref ,prev i))))
         (dotimes (i ,cnt)
           (setf (aref ,prev i) (aref ,cur i)))
         (setf ,prev-cnt ,cnt ,cnt 0))
       (progn
         (dotimes (i ,cnt)
           (unless (= (aref ,cur i) 0) (,free-fn (aref ,cur i))))
         (setf ,cnt 0))))

(defmacro gfx-ring-alloc-slot (slot-var count-place next-place cap evict-form &body body)
  "Bind SLOT-VAR to the next free or ring-evicted slot in 0..CAP-1, running EVICT-FORM on wrap, then BODY."
  `(let ((,slot-var 0))
     (declare (type u32 ,slot-var))
     (if (< ,count-place ,cap)
         (progn
           (setq ,slot-var ,count-place)
           (setf ,count-place (+ ,count-place 1)))
         (progn
           (setq ,slot-var ,next-place)
           (setf ,next-place (mod (+ ,slot-var 1) ,cap))
           ,@(when evict-form (list evict-form))))
     ,@body))

(defmacro define-gfx-pipeline-copy-fn (name &key doc)
  "Define (NAME src dst) copying baked graphics pipeline fields from SRC into DST."
  (let ((pipe-groups '("PROGRAM" "PRIMITIVE" "RASTER" "DEPTH-BIAS" "DEPTH" "STENCIL"
                       "STENCIL-FACE" "MULTISAMPLE" "COLOR-TARGET" "DEPTH-TARGET"
                       "BLEND" "LOGIC-OP" "VERTEX-ATTRIBUTE")))
    `(defun ,name (src dst)
       ,@(when doc (list doc))
       (declare (type gfx src dst))
       ,@(loop for f in *gfx-fields*
               for gname = (symbol-name (gff-group f))
               for fname = (symbol-name (gff-name f))
               when (or (member gname pipe-groups :test #'string=)
                        (and (string= gname "VERTEX-BINDING")
                             (member fname '("INPUT-RATE" "DIVISOR") :test #'string=)))
                 collect (let ((acc (gfx-sym 'gfx (gff-slot f))))
                           (if (and (gff-index f) (not (gff-count f)))
                               `(dotimes (i ,(gff-index f))
                                  (setf (aref (,acc dst) i) (aref (,acc src) i)))
                               `(setf (,acc dst) (,acc src)))))
       0)))

(defun gfx-alpha-test-code (gfx)
  "0 when alpha test is off or ALWAYS, else 1..7 for compare-op 0..6 (NEVER..GREATER-OR-EQUAL)."
  (declare (type gfx gfx))
  (if (= (gfx-ref gfx alpha-test enable) 1)
      (let ((c (logand (gfx-ref gfx alpha-test compare) 7)))
        (declare (type u8 c))
        (if (< c 7) (+ c 1) 0))
      0))

(defun gfx-corner-share (n size)
  "IEEE-754 single-float bits of N / SIZE."
  (declare (type u32 n size))
  (f32-bits (float (/ (float n 1d0) (float (max 1 size) 1d0)) 1.0)))

(defun gfx-corner-edge (n size)
  "Bits of smallest single-float >= (N - 0.5) / SIZE."
  (declare (type u32 n size))
  (when (or (= n 0) (= size 0)) (return-from gfx-corner-edge 0))
  (let* ((centre (- (float n 1d0) 0.5d0))
         (dsize (float size 1d0))
         (edge (float (/ centre dsize) 1.0))
         (bits (f32-bits edge)))
    (declare (type double-float centre dsize) (type single-float edge) (type u32 bits))
    (if (< (* (float (bits-f32 bits) 1d0) dsize) centre) (+ bits 1) bits)))

(defun gfx-pass-targets-key (gfx target-count target-next)
  "64-bit FNV-1a key of GFX render target addresses, formats, dimensions, and target ring cursors."
  (declare (type gfx gfx) (type u32 target-count target-next))
  (let* ((n (min 4 (gs color-target count)))
         (h (gfx-mix +gfx-fnv-offset+ (logior (ash n 48) (ash (gs pass width) 24) (gs pass height)))))
    (declare (type u32 n) (type u64 h))
    (setq h (gfx-mix h (logior target-count (ash target-next 32))))
    (dotimes (i n)
      (setq h (gfx-mix h (gs attachment i address)))
      (setq h (gfx-mix h (gs color-target i format))))
    (setq h (gfx-mix h (gs depth-attachment address)))
    (gfx-mix h (gs depth-target format))))

(defmacro gfx-sync-draw-inputs (gfx va-limit dirty-p before-read-fn)
  "Clamp out-of-range vertex/index addresses in GFX against VA-LIMIT and flush dirty targets overlapping read buffers."
  (let ((gv (gensym "GFX")) (lim (gensym "LIM")) (i (gensym "I")) (addr (gensym "ADDR")) (sz (gensym "SZ"))
        (kind (gensym "KIND")) (isz (gensym "ISZ")) (span (gensym "SPAN")) (e (gensym "E")))
    `(let ((,gv ,gfx) (,lim ,va-limit))
       (declare (type u64 ,lim))
       (dotimes (,i 16)
         (when (>= (gfx-ref ,gv vertex-buffer ,i address) ,lim)
           (setf (gfx-ref ,gv vertex-buffer ,i address) 0 (gfx-ref ,gv vertex-buffer ,i size) 0)))
       (when (>= (gfx-ref ,gv index address) ,lim)
         (setf (gfx-ref ,gv index address) 0 (gfx-ref ,gv index size) 0))
       (when ,dirty-p
         (dotimes (,i 16)
           (let* ((,addr (gfx-ref ,gv vertex-buffer ,i address))
                  (,sz (gfx-clamp-va-span ,addr (gfx-ref ,gv vertex-buffer ,i size) ,lim)))
             (declare (type u64 ,addr ,sz))
             (when (> ,sz 0)
               (,before-read-fn ,addr ,sz))))
         (let ((,kind (gfx-ref ,gv draw kind)))
           (declare (type u8 ,kind))
           (when (and (or (= ,kind (gfx-code draw-kind indexed))
                          (= ,kind (gfx-code draw-kind indexed-indirect)))
                      (/= (gfx-ref ,gv index address) 0))
             (let* ((,isz (gfx-ref ,gv index size))
                    (,span (gfx-clamp-va-span (gfx-ref ,gv index address)
                                              (if (> ,isz 0) ,isz (* (max 1 (gfx-ref ,gv draw count)) 4))
                                              ,lim)))
               (declare (type u64 ,isz ,span))
               (when (> ,span 0)
                 (,before-read-fn (gfx-ref ,gv index address) ,span)))))
         (dotimes (,e 90)
           (let* ((,addr (gfx-ref ,gv constant-buffer ,e address))
                  (,sz (gfx-clamp-va-span ,addr (min (gfx-ref ,gv constant-buffer ,e size) #x10000) ,lim)))
             (declare (type u64 ,addr ,sz))
             (when (> ,sz 0)
               (,before-read-fn ,addr ,sz)))))
       nil)))

(defun gfx-detile-region-full-fits-p (window tiled-p has-fmt dec-kind tx-mode d size lin-bytes dec-bytes repack-bytes)
  "Non-nil when a texture level region fits in one upload/detile WINDOW without per-slice or per-band splitting."
  (declare (type u32 dec-kind tx-mode d)
           (type u64 window size lin-bytes dec-bytes repack-bytes))
  (and (<= size (- window 64))
       (<= lin-bytes window)
       (or (not has-fmt) (= tx-mode 0) (<= repack-bytes (- window 64)))
       (or (not tiled-p) (/= dec-kind 0)
           (<= (+ 80 size lin-bytes) window))
       (or (= dec-kind 0)
           (<= (+ (if tiled-p size lin-bytes) (* 256 (+ d 1))
                  (* 4 (logand (+ (floor (+ lin-bytes 3) 4) 3) (lognot 3))) dec-bytes)
               window))))

(defun gfx-detile-region-band-fits-p (window tiled-p has-fmt dec-kind tx-mode band-size band-lin band-dec band-repack)
  "Non-nil when a 2D horizontal band fits in one upload/detile WINDOW."
  (declare (type u32 dec-kind tx-mode)
           (type u64 window band-size band-lin band-dec band-repack))
  (let ((limit (- window 1024)))
    (declare (type u64 limit))
    (and (<= band-size limit)
         (<= band-lin limit)
         (or (not has-fmt) (= tx-mode 0) (<= band-repack limit))
         (or (not tiled-p) (/= dec-kind 0)
             (<= (+ 80 band-size band-lin) limit))
         (or (= dec-kind 0)
             (<= (+ (if tiled-p band-size band-lin)
                    (if tiled-p 512 256)
                    (* 4 (logand (+ (floor (+ band-lin 3) 4) 3) (lognot 3)))
                    band-dec)
                 limit)))))

(defun gfx-detile-region-slice-fits-p (window tiled-p has-fmt dec-kind tx-mode d slice-size slice-lin-bytes slice-dec-bytes slice-repack-bytes)
  "Non-nil when a 3D level region can be uploaded one Z slice at a time within WINDOW."
  (declare (type u32 dec-kind tx-mode d)
           (type u64 window slice-size slice-lin-bytes slice-dec-bytes slice-repack-bytes))
  (and (> d 1)
       (<= slice-size (- window 64))
       (<= slice-lin-bytes window)
       (or (not has-fmt) (= tx-mode 0) (<= slice-repack-bytes (- window 64)))
       (or (not tiled-p) (/= dec-kind 0)
           (<= (+ 80 slice-size slice-lin-bytes) window))
       (or (= dec-kind 0)
           (<= (+ (if tiled-p slice-size slice-lin-bytes)
                  (if tiled-p 512 256)
                  (* 4 (logand (+ (floor (+ slice-lin-bytes 3) 4) 3) (lognot 3)))
                  slice-dec-bytes)
               window))))

;;; ---- the state planner: register values from wanted fields, by inverting a description -------
;;;
;;; A GPU host whose registers are described as their meaning on this state (a DEFVD body, the
;;; PICA's derivation) is planned by running that meaning backwards: a register's value that gives
;;; the wanted fields is searched by probing the description, never written as a mapping
;;; (docs/gfx.md, "A GPU with a CPU assist"). PROBE is a function of a register value -> the state
;;; that value gives (the rest of the GPU as it is); a FIELD a bit range (lo . width) of the value.
;;; Evaluator only: a planner runs where a presenter or a pair is built.

(defun gfx-same (a b)
  "are two values of a place the same: integers equal, floats of the same bits (a NaN is itself)"
  (or (eql a b) (and (floatp a) (floatp b) (= (f32-bits a) (f32-bits b)))))

(defun gfx-place-get (gfx place)
  "the value of PLACE (group [i] field) in GFX"
  (let* ((group (first place)) (field (car (last place))) (i (and (= (length place) 3) (second place)))
         (x (funcall (gfx-sym 'gfx group field) gfx)))
    (if i (aref x i) x)))

(defun gfx-changes-at (probe v f place)
  "does flipping field F's low bit, or all its bits, in V change PLACE?"
  (let ((m (ash (- (ash 1 (cdr f)) 1) (car f)))
        (base (gfx-place-get (funcall probe v) place)))
    (or (not (gfx-same base (gfx-place-get (funcall probe (logxor v (ash 1 (car f)))) place)))
        (not (gfx-same base (gfx-place-get (funcall probe (logxor v m)) place))))))

(defun gfx-deps (probe v fields place)
  "the FIELDS PLACE depends on: those whose change changes it at V, and at V with one of those
   flipped (a field that matters only when another is set)"
  (let ((deps (remove-if-not (lambda (f) (gfx-changes-at probe v f place)) fields)))
    (dolist (d (copy-list deps) deps)
      (let ((v2 (logxor v (ash (- (ash 1 (cdr d)) 1) (car d)))))
        (dolist (f fields)
          (when (and (not (member f deps :test #'equal)) (gfx-changes-at probe v2 f place))
            (setq deps (append deps (list f)))))))))

(defun gfx-bit-fields (probe v width places)
  "the fields of a WIDTH-bit value that PLACES read, found by flipping each bit of V and of V's
   complement: runs of adjacent bits that change the same places -> ((lo . width) ...)"
  (let ((sig nil))
    (dotimes (b width)
      (push (loop for p in places
                  collect (or (not (gfx-same (gfx-place-get (funcall probe v) p)
                                        (gfx-place-get (funcall probe (logxor v (ash 1 b))) p)))
                              (let ((u (logxor v (- (ash 1 width) 1))))
                                (not (gfx-same (gfx-place-get (funcall probe u) p)
                                          (gfx-place-get (funcall probe (logxor u (ash 1 b))) p))))))
            sig))
    (setq sig (nreverse sig))
    (let ((out nil) (lo nil))
      (dotimes (b (+ width 1) (nreverse out))
        (let ((s (and (< b width) (nth b sig))))
          (when (and lo (or (= b width) (not (equal s (nth lo sig)))))
            (push (cons lo (- b lo)) out)
            (setq lo nil))
          (when (and (< b width) (some #'identity s) (null lo))
            (setq lo b)))))))

(defun gfx-solve-monotone (probe v f place target)
  "a value of the wide field F in V giving TARGET at PLACE, by bisection where the place grows or
   falls with the field (a float's magnitude, an integer), in each half of the field's sign; a value
   that is no number (a NaN, an infinity's code) counts as past the end -> the value, or nil"
  (let* ((bs (byte (cdr f) (car f))) (half (ash 1 (- (cdr f) 1))))
    (flet ((at (x) (gfx-place-get (funcall probe (dpb x bs v)) place))
           (num (x) (and (numberp x) (or (not (floatp x)) (= x x)))))
      (when (num target)
        (dolist (range (list (cons 0 (- half 1)) (cons half (- (ash 1 (cdr f)) 1))))
          (let* ((lo (car range)) (hi (cdr range)) (a (at lo)) (m (at (floor (+ lo hi) 2))))
            (when (and (num a) (num m) (/= a m))
              (let ((up (< a m)))
                (loop while (< lo hi)
                      do (let* ((mid (floor (+ lo hi) 2)) (x (at mid)))
                           (if (and (num x) (if up (< x target) (> x target))) (setq lo (+ mid 1)) (setq hi mid))))
                (when (gfx-same (at lo) target) (return-from gfx-solve-monotone (dpb lo bs v)))))))))
    nil))

(defun gfx-solve-word (probe v fields wants &key (name "the word"))
  "a value giving WANTS ((place value) ...), from V: the fields each want depends on that are not
   fixed yet, enumerated when they are 12 bits or fewer, else one field solved as affine (probed
   at its middle and one above) or by bisection -> (values v refused), REFUSED ((place value why)
   ...), each why naming NAME"
  (let ((fixed nil) (refused nil))
    (dolist (w wants)
      (let* ((place (first w)) (target (second w))
             (base (gfx-place-get (funcall probe v) place))
             (deps (gfx-deps probe v fields place))
             (free (remove-if (lambda (f) (member f fixed :test #'equal)) deps))
             (bits (reduce #'+ (mapcar #'cdr free)))
             (found nil))
        (cond
          ((gfx-same base target) (setq found t))
          ((and free (<= bits 12))
           (dotimes (k (ash 1 bits))
             (unless found
               (let ((x v) (rest k))
                 (dolist (f free)
                   (setq x (dpb (ldb (byte (cdr f) 0) rest) (byte (cdr f) (car f)) x)
                         rest (ash rest (- (cdr f)))))
                 (when (gfx-same (gfx-place-get (funcall probe x) place) target)
                   (setq v x found t))))))
          ((= (length free) 1)
           (let* ((f (first free)) (bs (byte (cdr f) (car f))) (p (ash 1 (- (cdr f) 1)))
                  (g0 (gfx-place-get (funcall probe (dpb p bs v)) place))
                  (g1 (gfx-place-get (funcall probe (dpb (+ p 1) bs v)) place))
                  (a (and (integerp g0) (integerp g1) (- g1 g0))))
             (when (and (integerp target) a (/= a 0) (= (mod (- target g0) a) 0))
               (let ((x (+ p (/ (- target g0) a))))
                 (when (and (>= x 0) (< x (ash 1 (cdr f)))
                            (gfx-same (gfx-place-get (funcall probe (dpb x bs v)) place) target))
                   (setq v (dpb x bs v) found t))))
             (unless found
               (let ((x (gfx-solve-monotone probe v f place target)))
                 (when x (setq v x found t)))))))
        (if found
            (setq fixed (append free fixed))
            (push (list place target (format nil "no value of ~A gives it (fields ~S)" name deps)) refused))))
    (values v (nreverse refused))))

;;; ---- the coverage of raster-rules psx-spans, as functions of the vertices ----------------------
;;; Spans stepped by a 16.16 DDA from the top vertex (the PS1's edges, src/isa/psxgpu/prim.lisp's
;;; ROW-POLYGON, are these), for a host that must say where its own rule gives the same pixels
;;; (src/present/pcraster.lisp) and for the reference's test (tests/isa/psxgpu/spans.lisp).

(defun raster-spans-edge-x16 (xa ya xb yb y)
  "the x at row Y of the edge (XA, YA) - (XB, YB), YA < YB, in 16.16: the span DDA's slope, truncated
   toward zero, stepped from the top vertex"
  (declare (type s32 xa ya xb yb y))
  (+ (* xa 65536) (* (- y ya) (truncate (* (- xb xa) 65536) (- yb ya)))))

(defun raster-spans-edge-exact-p (xa ya xb yb)
  "1 when at every row of the edge (XA, YA) - (XB, YB), YA < YB, the DDA's first pixel (the ceiling of
   RASTER-SPANS-EDGE-X16) is the exact line's: the truncated slope's error never crosses a pixel's corner"
  (declare (type s32 xa ya xb yb))
  (let ((dy (- yb ya)) (dx (- xb xa)) (ok 1))
    (declare (type s64 dy dx) (type u8 ok))
    (dotimes (k dy)
      (unless (= (ash (+ (raster-spans-edge-x16 xa ya xb yb (+ ya k)) #xFFFF) -16)
                 (- xa (floor (- (* k dx)) dy)))
        (setq ok 0)))
    ok))

(defun raster-spans-covers (x0 y0 x1 y1 x2 y2 x y)
  "1 when the triangle (X0, Y0) (X1, Y1) (X2, Y2) covers the pixel (X, Y) under psx-spans: rows from the top
   vertex's to the bottom's (that one out), spans from the ceiling of the left edge's RASTER-SPANS-EDGE-X16 to
   the ceiling of the right one's (that one out); no drawing area"
  (declare (type s32 x0 y0 x1 y1 x2 y2 x y))
  (let ((ax x0) (ay y0) (bx x1) (by y1) (cx x2) (cy y2) (tx 0) (ty 0))
    (declare (type s32 ax ay bx by cx cy tx ty))
    (when (= (- (* (- x1 x0) (- y2 y0)) (* (- x2 x0) (- y1 y0))) 0)
      (return-from raster-spans-covers 0))
    ;; sorted by y: A the top, B the middle, C the bottom
    (when (< by ay) (setq tx ax ty ay ax bx ay by bx tx by ty))
    (when (< cy ay) (setq tx ax ty ay ax cx ay cy cx tx cy ty))
    (when (< cy by) (setq tx bx ty by bx cx by cy cx tx cy ty))
    (when (or (= cy ay) (< y ay) (>= y cy))
      (return-from raster-spans-covers 0))
    (let* ((long (raster-spans-edge-x16 ax ay cx cy y))
           (short (if (< y by) (raster-spans-edge-x16 ax ay bx by y) (raster-spans-edge-x16 bx by cx cy y)))
           (long-left (> (- (* (- bx ax) (- cy ay)) (* (- cx ax) (- by ay))) 0))
           (xl (ash (+ (if long-left long short) #xFFFF) -16))
           (xr (ash (+ (if long-left short long) #xFFFF) -16)))
      (declare (type s64 long short xl xr))
      (if (and (>= x xl) (< x xr)) 1 0))))

(defconstant +gfx-writeback-limit+ (* 16 1024 1024))
(defconstant +gfx-writeback-chunk+ (* 8 1024 1024))
(defconstant +gfx-writeback-align+ 16)

(defun gfx-readback-tile-w (w h px-bytes)
  "Tile width for reading back a W x H x PX-BYTES image within +GFX-WRITEBACK-LIMIT+."
  (declare (type (unsigned-byte 32) w h px-bytes))
  (let ((w64 w) (h64 h) (px64 (max 1 px-bytes)))
    (declare (type (unsigned-byte 64) w64 h64 px64))
    (if (<= (* w64 h64 px64) +gfx-writeback-limit+)
        w
        (max 1 (min w (floor +gfx-writeback-chunk+ px64))))))

(defun gfx-readback-tile-h (w h px-bytes)
  "Tile height paired with GFX-READBACK-TILE-W."
  (declare (type (unsigned-byte 32) w h px-bytes))
  (let ((w64 w) (h64 h) (px64 (max 1 px-bytes)))
    (declare (type (unsigned-byte 64) w64 h64 px64))
    (if (<= (* w64 h64 px64) +gfx-writeback-limit+)
        h
        (let ((tw64 (gfx-readback-tile-w w h px-bytes)))
          (declare (type (unsigned-byte 64) tw64))
          (max 1 (min h (floor +gfx-writeback-chunk+ (* tw64 px64))))))))

(defun gfx-direct-upload-eligible-p (has-direct-upload is-depth is-rt is-3d is-cube format-ok)
  "Non-nil when a texture may use a backend's direct CPU-to-GPU upload path
   (UMA WriteToSubresource, Vulkan VK_EXT_host_image_copy, Metal shared storage,
   or unified memory) without an intermediate staging copy."
  (declare (type u8 has-direct-upload is-depth is-rt is-3d is-cube format-ok))
  (and (/= has-direct-upload 0)
       (= is-depth 0)
       (= is-rt 0)
       (= is-3d 0)
       (= is-cube 0)
       (/= format-ok 0)))

(defconstant +gfx-cap-astc-ldr+ 1)

(defun gfx-astc-passthrough-eligible-p (caps is-astc-fmt)
  "Non-nil when backend capability bitmask CAPS includes +GFX-CAP-ASTC-LDR+
   and IS-ASTC-FMT is non-zero, enabling raw ASTC block upload without CPU decode."
  (declare (type u32 caps) (type u8 is-astc-fmt))
  (and (/= (logand caps +gfx-cap-astc-ldr+) 0)
       (/= is-astc-fmt 0)))

(defun gfx-writeback-batch-fit (cur size &optional (align +gfx-writeback-align+) (limit +gfx-writeback-limit+))
  "Aligned byte offset in [0, LIMIT) for a SIZE-byte readback after CUR, or #xFFFFFFFF when it does not fit."
  (declare (type (unsigned-byte 32) cur size align limit))
  (if (or (= size 0) (= align 0) (> size limit))
      #xFFFFFFFF
      (let* ((mask (1- align))
             (aligned (logand (+ (the (unsigned-byte 64) cur) mask) (lognot (the (unsigned-byte 64) mask)))))
        (declare (type (unsigned-byte 64) mask aligned))
        (if (<= (+ aligned size) limit)
            (logand aligned #xFFFFFFFF)
            #xFFFFFFFF))))

(defun gfx-writeback-batch-pack (sizes count offsets &optional (align +gfx-writeback-align+) (limit +gfx-writeback-limit+))
  "Pack leading readback byte sizes from SIZES[0..COUNT-1] into non-overlapping ALIGN-aligned OFFSETS within LIMIT.
Returns the number of packed items."
  (declare (type (simple-array (unsigned-byte 32) (32)) sizes offsets)
           (type (unsigned-byte 32) count align limit))
  (let ((cur 0)
        (n (min count (min (length sizes) (length offsets))))
        (packed 0))
    (declare (type (unsigned-byte 32) cur n packed))
    (dotimes (i n packed)
      (let* ((sz (aref sizes i))
             (off (gfx-writeback-batch-fit cur sz align limit)))
        (declare (type (unsigned-byte 32) sz off))
        (when (= off #xFFFFFFFF)
          (return-from gfx-writeback-batch-pack packed))
        (setf (aref offsets i) off
              cur (+ off sz)
              packed (1+ packed))))))

;; Pass-level resource/image barrier batching contract (shared across backends).
(defconstant +gfx-barrier-batch-max+ 32
  "Maximum pending resource/image barriers coalesced into a single API flush.")

(defun gfx-barrier-needed-p (before after)
  "T when transitioning a resource or image from state/layout BEFORE to AFTER requires a barrier."
  (declare (type (unsigned-byte 32) before after))
  (not (= before after)))

(defun gfx-barrier-batch-flush-p (pending-count max-count &optional same-resource-p stage-change-p)
  "T when a pending barrier batch must flush before appending another transition:
   batch reached MAX-COUNT, the same resource already has a pending barrier (ordering),
   or pipeline stage masks changed."
  (declare (type (unsigned-byte 32) pending-count max-count))
  (if (or (>= pending-count max-count) same-resource-p stage-change-p) t nil))

(defun gfx-barrier-merge-state (before after)
  "Return the resulting state/layout after transitioning a resource from BEFORE to AFTER."
  (declare (type (unsigned-byte 32) before after) (ignore before))
  after)

(defconstant +gfx-cap-host-mem-import+ 2
  "Capability bit: backend supports zero-copy import of aligned host memory.")

(defun gfx-host-mem-import-eligible-p (addr size align)
  "Non-NIL when host range [ADDR, ADDR+SIZE) meets ALIGN for zero-copy import.
   Requires ALIGN > 0 and power of two, ADDR non-zero and ALIGN-aligned,
   SIZE > 0 and ALIGN-aligned."
  (declare (type (unsigned-byte 64) addr size align))
  (and (> align 0)
       (= (logand align (1- align)) 0)
       (> addr 0)
       (> size 0)
       (= (logand addr (1- align)) 0)
       (= (logand size (1- align)) 0)))
