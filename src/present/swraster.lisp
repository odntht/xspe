;;;; swraster.lisp - the software rasterizer: the abstract graphics state drawn on the CPU, as Vulkan rasterizes.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The algorithm, written as what it computes; ctil maps it onto the host (docs/ctil.md,
;;;; "Independent loops"): the vertices of a draw and the tiles of its targets are independent loops
;;;; (the host's workers), the edge functions of a row of a tile an independent leaf loop (the host's
;;;; SIMD lanes). Nothing here names a thread or a vector.
;;;;
;;;; The rules are the Vulkan specification's [VKSPEC] (docs/refs.md: 1.4, Vulkan-Docs v1.4.367), by its
;;;; chapters and sections, so that a frame can be compared with the Vulkan host's:
;;;;   vertices   each draw position (its index, the vertex offset added) through the machine's vertex
;;;;              program (swshade.lisp's hooks) once
;;;;   assembly   "Drawing Commands", "Primitive Topologies": lists, strips (an odd triangle i+1 i i+2),
;;;;              fans (i+1 i+2 0), primitive restart; the RSX's quads (0 1 2, 0 2 3), quad strips and
;;;;              polygons as the state names them
;;;;   clipping   "Fixed-Function Vertex Post-Processing", "Primitive Clipping": -w <= x, y <= w and
;;;;              0 <= z <= w (-w <= z with DEPTH-NEGATIVE-ONE; no z planes without DEPTH-CLIP), the
;;;;              attributes interpolated in clip space; the polygon drawn as a fan
;;;;   viewport   "Coordinate Transformations", "Controlling the Viewport": xf = (px / 2) xd + ox,
;;;;              yf = (py / 2) yd + oy, zf = pz zd + oz
;;;;   coverage   "Rasterization", "Polygons", "Basic Polygon Rasterization": the signed area, front-facing
;;;;              by FRONT-FACE, culling; one sample at the pixel centre ("Multisampling": the standard
;;;;              location of 1 sample, 0.5 0.5); the vertices on a grid of 1/256 pixel (subPixelPrecisionBits
;;;;              8, what lavapipe and most devices report); the edge functions exact in integers, a centre
;;;;              on an edge inside for a top or a left edge only (the top-left rule the section requires)
;;;;   points     "Basic Point Rasterization": the pixels whose centre is in the square of side POINT-SIZE
;;;;              about the point (its low edges in, its high ones out), every value the vertex's
;;;;   lines      "Bresenham Line Segment Rasterization" (VK_EXT_line_rasterization's, the rule of the
;;;;              consoles' GL-era GPUs): along the major axis the pixels whose centre column (row) is
;;;;              in [start, end), in each the one whose row (column) holds the line there, a wide line
;;;;              that many pixels across ("Wide Lines" of the same mode); the values interpolated by
;;;;              the centre's projection on the segment; "Line Stipple": a counter along the major axis,
;;;;              kept over a strip, bit (counter / factor) mod 16 of the pattern; the segment clipped
;;;;              against the same planes as a polygon
;;;;   interpolation  the same section: barycentrics a b c of the centre, depth linear, the varyings
;;;;              perspective-correct (a fa/wa + ...) / (a/wa + ...), flat ones from the provoking vertex
;;;;              ("Provoking Vertex"), noperspective ones linear
;;;;   tests      "Fragment Operations": "Scissor Test", the alpha test the state asks for (the RSX's),
;;;;              "Depth Test" (the fragment's depth converted to the attachment's format first, then
;;;;              compared: "Depth Comparison"), "Stencil Test" with its operations
;;;;   output     "The Framebuffer": "Blending" in float on the destination converted to float,
;;;;              "Logical Operations" on unorm channels, "Color Write Mask"; a channel stored as its
;;;;              format's field ("Fundamentals", "Conversion from Floating-Point to Normalized Fixed-Point":
;;;;              round(c (2^b - 1)), where the spec lets a device take either neighbour)
;;;;
;;;; Targets are the host's own surfaces, as Vulkan's images are: one per guest address, size and
;;;; format, made on first use, in a surface memory of floats (each channel already the value its
;;;; field holds); a flip shows the surface at the display buffer's address. A colour surface drawn
;;;; since its last write-back is stored into guest memory when the machine asks
;;;; (PRESENT-SW-WRITE-BACK: at a flip, when the CPU is to see it), each pixel as its format's fields
;;;; (core's TEXFMT-STORE-FORM: the guest's words in its byte order), as the Vulkan host does.
;;;;
;;;; Named gaps here: smooth (antialiased) points, lines and polygons and the polygon stipple (the
;;;; abstract state has no such switch: drawn aliased, filled), point sprites' coordinates.
;;;;
;;;; The polygon modes ("Polygon Mode"): a triangle's facing picks its mode, after culling; line draws its
;;;; edges that are the polygon's own (a fan's inner edges are not), point their first vertices.

(in-package :present)

(defconstant +sw-tile+ 32 "a tile's side, pixels")
(defconstant +sw-max-vert+ 65536)
(defconstant +sw-max-tri+ 65536)
(defconstant +sw-vrec+ 68 "a vertex record: the clip position, 16 varyings")
(defconstant +sw-color-words+ 67108864 "the colour surfaces' memory: floats, 4 a pixel")
(defconstant +sw-depth-words+ 8388608 "the depth surfaces' memory: a word a pixel")
(defconstant +sw-surfaces+ 64)

;;; ---- the formats a target holds --------------------------------------------------------------------
;;; Channel c (r g b a) of a colour format: its field's bits and kind, or the constant the format says
;;; (TEXFMT channels); of a depth format the d field's. Made at build time over the registered formats.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun sw-chan-word (f c)
    "bits 0..7 the field's bits (0: the constant), 8..11 its kind (1 unorm, 2 snorm, 3 sfloat, 0 another),
     12 the constant 1"
    (let ((ch (nth c (tf-channels f))))
      (if (symbolp ch)
          (let ((fl (texfmt-field f ch)))
            (if fl
                (logior (second fl)
                        (ash (let ((k (symbol-name (third fl))))
                               (cond ((string= k "UNORM") 1) ((string= k "SNORM") 2) ((string= k "SFLOAT") 3) (t 0)))
                             8))
                0))
          (if (eql ch 1) #x1000 0)))))

(defmacro define-sw-formats ()
  (let ((color (loop for f in *texfmts*
                     when (and (member :color (tf-usage f)) (tf-words f))
                       collect (list (tf-code f) (loop for c below 4 collect (sw-chan-word f c)))))
        (depth (loop for f in *texfmts*
                     when (and (member :depth (tf-usage f)) (tf-words f) (texfmt-field f 'd))
                       collect (list (tf-code f) (sw-chan-word f 0)
                                     (if (texfmt-field f 's) 8 0)))))
    `(progn
       (defun sw-color-chan (code c)
         "channel C of colour format CODE (SW-CHAN-WORD), #xFFFF for a format not stored"
         (declare (type u32 code) (type u8 c))
         (case code
           ,@(loop for (code words) in color
                   when (every (lambda (w) (or (< w 256) (member (ldb (byte 4 8) w) '(1 2 3)) (= w #x1000))) words)
                     collect `(,code (case c ,@(loop for w in words for k from 0 collect `(,k ,w)) (otherwise 0))))
           (otherwise #xFFFF)))
       (defun sw-depth-chan (code)
         "the depth field of depth format CODE (SW-CHAN-WORD), bit 16: it has a stencil; #xFFFF none"
         (declare (type u32 code))
         (case code
           ,@(loop for (code w s) in depth
                   when (member (ldb (byte 4 8) w) '(1 3))
                     collect `(,code ,(logior w (if (= s 8) #x10000 0))))
           (otherwise #xFFFF))))))
(define-sw-formats)

(defun sw-quantize (c word)
  "the value C a channel of field WORD (SW-CHAN-WORD) holds when stored"
  (declare (type single-float c) (type u32 word))
  (let ((bits (ldb (byte 8 0) word)) (kind (ldb (byte 4 8) word)))
    (declare (type u8 bits kind))
    (cond ((= bits 0) (if (logbitp 12 word) 1.0 0.0))
          ((= kind 1)
           (let ((top (float (- (ash 1 (min bits 24)) 1) 1.0)) (x (if (> c 0.0) (min c 1.0) 0.0)))
             (declare (type single-float top x))
             (/ (float (floor (+ (* x top) 0.5)) 1.0) top)))
          ((= kind 2)
           (let ((top (float (- (ash 1 (- (min bits 24) 1)) 1) 1.0)) (x (max -1.0 (if (< c 1.0) c 1.0))))
             (declare (type single-float top x))
             (max -1.0 (/ (float (floor (+ (* x top) 0.5)) 1.0) top))))
          ((and (= kind 3) (= bits 16)) (bits-f32 (bits16-f32 (f16-bits (f32-bits c)))))
          (t c))))

;;; ---- surfaces ---------------------------------------------------------------------------------------

(defmacro define-sw-surface-slots (&rest specs)
  `(progn
     ,@(loop for (name type) in specs
             nconc `((declaim (type (simple-array ,type (,+sw-surfaces+)) ,name))
                     (defvar ,name (make-array ,+sw-surfaces+ :element-type ',type :initial-element 0))))))

(define-sw-surface-slots
  (*sw-sf-address* u64) (*sw-sf-width* u32) (*sw-sf-height* u32) (*sw-sf-format* u32) (*sw-sf-depth* u8)
  (*sw-sf-base* u32) (*sw-sf-cap* u32) (*sw-sf-used* u8)
  (*sw-sf-dirty* u8)                                    ; drawn since it was last written back
  (*sw-sf-pitch* u32)                                   ; the guest's bytes from row to row (0: packed)
  (*sw-sf-stamp* u32))                                  ; LRU use counter

(declaim (type (simple-array single-float (67108864)) *sw-color*)
         (type (simple-array u32 (8388608)) *sw-depth*)
         (type (simple-array u8 (8388608)) *sw-stencil*)
         (type u32 *sw-color-next* *sw-depth-next* *sw-sf-turn* *sw-sf-tick*))
(defvar *sw-color* (make-array 67108864 :element-type 'single-float :initial-element 0.0))
(defvar *sw-depth* (make-array 8388608 :element-type 'u32 :initial-element 0))
(defvar *sw-stencil* (make-array 8388608 :element-type 'u8 :initial-element 0))
(defparameter *sw-color-next* 0)
(defparameter *sw-depth-next* 0)
(defparameter *sw-sf-turn* 0)
(defparameter *sw-sf-tick* 0)

(declaim (notinline present-sw-gpu-forget-slot))
(defun present-sw-gpu-forget-slot (slot)
  "surface SLOT was dropped or reused: a GPU host clears any resident state for it"
  (declare (type u32 slot) (ignorable slot))
  nil)

(defun sw-surface-find (address width height format depth)
  "slot holding (ADDRESS, WIDTH, HEIGHT, FORMAT, DEPTH), or +SW-SURFACES+ when not resident"
  (declare (type u64 address) (type u32 width height format) (type u8 depth))
  (dotimes (i +sw-surfaces+)
    (when (and (= (aref *sw-sf-used* i) 1) (= (aref *sw-sf-address* i) address) (= (aref *sw-sf-depth* i) depth)
               (= (aref *sw-sf-width* i) width) (= (aref *sw-sf-height* i) height) (= (aref *sw-sf-format* i) format))
      (return-from sw-surface-find i)))
  +sw-surfaces+)

(defun sw-surfaces-forget ()
  "write back every dirty surface and drop all slots so the surface pool is reused from its start"
  (dotimes (i +sw-surfaces+)
    (when (and (= (aref *sw-sf-used* i) 1) (= (aref *sw-sf-dirty* i) 1))
      (sw-write-back-slot i)))
  (dotimes (i +sw-surfaces+)
    (when (= (aref *sw-sf-used* i) 1)
      (present-sw-gpu-forget-slot i)
      (setf (aref *sw-sf-used* i) 0 (aref *sw-sf-dirty* i) 0))
    (setf (aref *sw-sf-cap* i) 0))
  (setq *sw-color-next* 0 *sw-depth-next* 0)
  nil)

(defun sw-surface (address width height format depth)
  "the surface of guest ADDRESS, WIDTH x HEIGHT, FORMAT (DEPTH 1: a depth surface) -> its slot, made (its
   pixels 0, or reloaded from guest memory when aliasing an opposite-kind surface at ADDRESS) when there
   is none of these; +SW-SURFACES+ when the memory has no room even when emptied"
  (declare (type u64 address) (type u32 width height format) (type u8 depth))
  ;; If an opposite-kind surface (colour <-> depth) is resident at ADDRESS, write it back and drop it so
  ;; unified guest VRAM aliasing (e.g. resolving depth+stencil via a colour pass) sees the fresh bytes.
  (let ((aliased 0) (alias-stride 0))
    (declare (type u8 aliased) (type u32 alias-stride))
    (dotimes (i +sw-surfaces+)
      (when (and (= (aref *sw-sf-used* i) 1) (= (aref *sw-sf-address* i) address) (/= (aref *sw-sf-depth* i) depth))
        (setq alias-stride (aref *sw-sf-pitch* i) aliased 1)
        (when (= (aref *sw-sf-dirty* i) 1) (sw-write-back-slot i))
        (present-sw-gpu-forget-slot i)
        (setf (aref *sw-sf-used* i) 0 (aref *sw-sf-dirty* i) 0)))
    (let ((hit (sw-surface-find address width height format depth)))
      (declare (type u8 hit))
      (when (< hit +sw-surfaces+)
        (when (= aliased 1)
          (present-sw-gpu-forget-slot hit)
          (sw-load-surface-from-guest hit alias-stride))
        (setq *sw-sf-tick* (wrap 32 (+ *sw-sf-tick* 1)))
        (setf (aref *sw-sf-stamp* hit) *sw-sf-tick*)
        (return-from sw-surface hit)))
    (let ((words (* width height (if (= depth 1) 1 4))) (limit (if (= depth 1) +sw-depth-words+ +sw-color-words+)))
      (declare (type u64 words limit))
      (when (> words limit) (return-from sw-surface +sw-surfaces+))
      ;; the same address in another size or format: write back if dirty and drop
      (dotimes (i +sw-surfaces+)
        (when (and (= (aref *sw-sf-used* i) 1) (= (aref *sw-sf-address* i) address) (= (aref *sw-sf-depth* i) depth))
          (when (= (aref *sw-sf-dirty* i) 1) (sw-write-back-slot i))
          (present-sw-gpu-forget-slot i)
          (setf (aref *sw-sf-used* i) 0 (aref *sw-sf-dirty* i) 0)))
      ;; pick a free slot (preferring one whose existing pool slice fits WORDS) or evict the LRU slot
      (let ((slot +sw-surfaces+) (fit +sw-surfaces+))
        (declare (type u8 slot fit))
        (dotimes (i +sw-surfaces+)
          (when (= (aref *sw-sf-used* i) 0)
            (when (= slot +sw-surfaces+) (setq slot i))
            (when (and (= fit +sw-surfaces+) (= (aref *sw-sf-depth* i) depth) (>= (aref *sw-sf-cap* i) words))
              (setq fit i))))
        (when (< fit +sw-surfaces+) (setq slot fit))
        (when (= slot +sw-surfaces+)
          (let ((best 0) (best-stamp (aref *sw-sf-stamp* 0)))
            (declare (type u8 best) (type u32 best-stamp))
            (do ((i 1 (+ i 1))) ((>= i +sw-surfaces+))
              (declare (type u8 i))
              (when (< (aref *sw-sf-stamp* i) best-stamp)
                (setq best i best-stamp (aref *sw-sf-stamp* i))))
            (setq slot best)
            (when (= (aref *sw-sf-dirty* slot) 1) (sw-write-back-slot slot))
            (present-sw-gpu-forget-slot slot)
            (setf (aref *sw-sf-used* slot) 0 (aref *sw-sf-dirty* slot) 0)))
        (let ((reuse (if (and (= (aref *sw-sf-depth* slot) depth) (>= (aref *sw-sf-cap* slot) words)) 1 0)))
          (declare (type u8 reuse))
          (when (and (= reuse 0) (> (+ words (if (= depth 1) *sw-depth-next* *sw-color-next*)) limit))
            (sw-surfaces-forget)
            (setq slot 0))
          (setq *sw-sf-tick* (wrap 32 (+ *sw-sf-tick* 1)))
          (setf (aref *sw-sf-used* slot) 1 (aref *sw-sf-address* slot) address (aref *sw-sf-width* slot) width
                (aref *sw-sf-height* slot) height (aref *sw-sf-format* slot) format (aref *sw-sf-depth* slot) depth
                (aref *sw-sf-dirty* slot) 0 (aref *sw-sf-pitch* slot) alias-stride (aref *sw-sf-stamp* slot) *sw-sf-tick*)
          (when (= reuse 0)
            (if (= depth 1)
                (progn (setf (aref *sw-sf-base* slot) *sw-depth-next* (aref *sw-sf-cap* slot) words)
                       (setq *sw-depth-next* (+ *sw-depth-next* words)))
                (progn (setf (aref *sw-sf-base* slot) *sw-color-next* (aref *sw-sf-cap* slot) words)
                       (setq *sw-color-next* (+ *sw-color-next* words)))))
          (if (= aliased 1)
              (sw-load-surface-from-guest slot alias-stride)
              (let ((b (aref *sw-sf-base* slot)))
                (declare (type u32 b))
                (if (= depth 1)
                    (dotimes (k words)
                      (setf (aref *sw-depth* (+ b k)) 0 (aref *sw-stencil* (+ b k)) 0))
                    (dotimes (k words)
                      (setf (aref *sw-color* (+ b k)) 0.0)))))
          slot)))))

;;; ---- the draw's state, taken when it begins (the workers read only these) ----------------------------

(declaim (type u8 *sw-ncolor* *sw-dslot* *sw-dbits* *sw-dfloat* *sw-has-stencil* *sw-cull* *sw-front-ccw*
               *sw-depth-test* *sw-depth-write* *sw-depth-cmp* *sw-stencil-test* *sw-alpha-test* *sw-alpha-cmp*
               *sw-logic* *sw-logic-op* *sw-provoke-last* *sw-clip-z* *sw-z-neg*)
         (type single-float *sw-vx* *sw-vy* *sw-vw* *sw-vh* *sw-vn* *sw-vf* *sw-alpha-ref*)
         (type s32 *sw-rx0* *sw-ry0* *sw-rx1* *sw-ry1*)
         (type u32 *sw-dwidth*)
         (type (simple-array u8 (4)) *sw-cslot* *sw-blend-on* *sw-wmask* *sw-sfail* *sw-spass* *sw-szfail* *sw-scmp*)
         (type (simple-array u8 (24)) *sw-blend*)
         (type (simple-array u32 (16)) *sw-cchan*)
         (type (simple-array u32 (6)) *sw-sface*)
         (type (simple-array single-float (4)) *sw-bconst*))
(defparameter *sw-ncolor* 0)
(defvar *sw-cslot* (make-array 4 :element-type 'u8 :initial-element 0))
(defvar *sw-cchan* (make-array 16 :element-type 'u32 :initial-element 0))
(defvar *sw-blend-on* (make-array 4 :element-type 'u8 :initial-element 0))
(defvar *sw-blend* (make-array 24 :element-type 'u8 :initial-element 0)) ; target t: src-c dst-c op-c src-a dst-a op-a
(defvar *sw-wmask* (make-array 4 :element-type 'u8 :initial-element 15))
(defvar *sw-bconst* (make-array 4 :element-type 'single-float :initial-element 0.0))
(defparameter *sw-dslot* +sw-surfaces+)
(defparameter *sw-dbits* 0)
(defparameter *sw-dfloat* 0)
(defparameter *sw-has-stencil* 0)
(defparameter *sw-dwidth* 0)
(defparameter *sw-cull* 0)
(defparameter *sw-front-ccw* 1)
(defparameter *sw-depth-test* 0)
(defparameter *sw-depth-write* 0)
(defparameter *sw-depth-cmp* 0)
(defparameter *sw-stencil-test* 0)
(defvar *sw-sfail* (make-array 4 :element-type 'u8 :initial-element 0)) ; element 0 front, 1 back
(defvar *sw-spass* (make-array 4 :element-type 'u8 :initial-element 0))
(defvar *sw-szfail* (make-array 4 :element-type 'u8 :initial-element 0))
(defvar *sw-scmp* (make-array 4 :element-type 'u8 :initial-element 0))
(defvar *sw-sface* (make-array 6 :element-type 'u32 :initial-element 0)) ; per face: compare-mask write-mask reference
(defparameter *sw-alpha-test* 0)
(defparameter *sw-alpha-cmp* 7)
(defparameter *sw-alpha-ref* 0.0)
(defparameter *sw-logic* 0)
(defparameter *sw-logic-op* 3)
(defparameter *sw-provoke-last* 0)
(defparameter *sw-clip-z* 1)
(defparameter *sw-z-neg* 0)
(declaim (type single-float *sw-point-size* *sw-line-width*) (type u8 *sw-stipple*) (type u32 *sw-stipple-factor*)
         (type u16 *sw-stipple-pattern*))
(defparameter *sw-point-size* 1.0)
(defparameter *sw-line-width* 1.0)
(defparameter *sw-stipple* 0)
(defparameter *sw-stipple-factor* 1)
(defparameter *sw-stipple-pattern* #xFFFF)
(declaim (type u8 *sw-mode-front* *sw-mode-back*))
(defparameter *sw-mode-front* 0)
(defparameter *sw-mode-back* 0)
(defparameter *sw-vx* 0.0)
(defparameter *sw-vy* 0.0)
(defparameter *sw-vw* 0.0)
(defparameter *sw-vh* 0.0)
(defparameter *sw-vn* 0.0)
(defparameter *sw-vf* 1.0)
(defparameter *sw-rx0* 0)
(defparameter *sw-ry0* 0)
(defparameter *sw-rx1* 0)
(defparameter *sw-ry1* 0)

;;; ---- vertices and triangles -------------------------------------------------------------------------

(declaim (type (simple-array single-float (4456448)) *sw-vert*)    ; 65536 records of 68
         (type (simple-array u32 (65536)) *sw-index*)
         (type u32 *sw-nvert* *sw-ntri*))
(defvar *sw-vert* (make-array 4456448 :element-type 'single-float :initial-element 0.0))
(defvar *sw-index* (make-array 65536 :element-type 'u32 :initial-element 0))
(defparameter *sw-nvert* 0)
(defparameter *sw-ntri* 0)
(defmacro sw-v (r k) `(aref *sw-vert* (+ (* +sw-vrec+ ,r) ,k)))

;; a triangle: its vertex records (a b c, ordered so that the edge functions are positive inside) and the
;; provoking one, fixed-point window x y (1/256 pixel), the bounding box, z and 1/w at each vertex, facing
(defmacro define-sw-tri-arrays (&rest specs)
  `(progn
     ,@(loop for (name type) in specs
             nconc `((declaim (type (simple-array ,type (65536)) ,name))
                     (defvar ,name (make-array 65536 :element-type ',type
                                                     :initial-element ,(if (eq type 'single-float) 0.0 0)))))))

(define-sw-tri-arrays
  (*sw-ta* u32) (*sw-tb* u32) (*sw-tc* u32) (*sw-tp* u32)
  (*sw-xa* s32) (*sw-ya* s32) (*sw-xb* s32) (*sw-yb* s32) (*sw-xc* s32) (*sw-yc* s32)
  (*sw-bx0* s32) (*sw-by0* s32) (*sw-bx1* s32) (*sw-by1* s32)
  (*sw-za* single-float) (*sw-zb* single-float) (*sw-zc* single-float)
  (*sw-wa* single-float) (*sw-wb* single-float) (*sw-wc* single-float) (*sw-rarea* single-float)
  (*sw-tfront* u8)
  ;; the kind: 0 a triangle, 1 a point (its square the box), 2 a line (a b its ends, its width in pixels,
  ;; the stipple counter at its start)
  (*sw-tkind* u8) (*sw-lwidth* u8) (*sw-lbase* u32))

;; a point's or a line's weights reach SW-FRAGMENT as edge values of a triangle of area 2^20
(defconstant +sw-one+ 1048576)

(defun sw-vertex-new ()
  "a new vertex record -> its number, or +SW-MAX-VERT+ when there is no room"
  (if (>= *sw-nvert* +sw-max-vert+)
      +sw-max-vert+
      (let ((r *sw-nvert*)) (setq *sw-nvert* (+ r 1)) r)))

(defun sw-shade-vertex (gfx i)
  "draw position I's vertex through the machine's vertex program, into record I"
  (declare (type gfx gfx) (type u32 i))
  (let ((w (par-worker)))
    (present-sw-vertex gfx w (aref *sw-index* i))
    (dotimes (k +sw-vrec+)
      (setf (sw-v i k) (aref *sw-vs* (+ (* 68 w) k)))))
  nil)

(defun sw-shade-vertices (gfx i n)
  "draw positions I .. I + N - 1 (N at most 8) through the machine's vertex program on a worker's lanes, into
   records I .. I + N - 1"
  (declare (type gfx gfx) (type u32 i n))
  (let ((w (par-worker)))
    (present-sw-vertex-lanes gfx w i n)
    (dotimes (l n)
      (dotimes (k +sw-vrec+)
        (setf (sw-v (+ i l) k) (aref *sw-vls* (+ (* 544 w) (* 68 l) k))))))
  nil)

;;; ---- clipping ("Primitive Clipping") ----------------------------------------------------------------------------------

(declaim (type (simple-array u32 (32)) *sw-poly* *sw-poly2*) (type u32 *sw-npoly*))
(defvar *sw-poly* (make-array 32 :element-type 'u32 :initial-element 0))
(defvar *sw-poly2* (make-array 32 :element-type 'u32 :initial-element 0))
(defparameter *sw-npoly* 0)

(defun sw-plane (r p)
  "the distance of record R to clip plane P (0 x >= -w, 1 x <= w, 2 y >= -w, 3 y <= w, 4 z near, 5 z far)"
  (declare (type u32 r) (type u8 p))
  (let ((x (sw-v r 0)) (y (sw-v r 1)) (z (sw-v r 2)) (w (sw-v r 3)))
    (declare (type single-float x y z w))
    (case p (0 (+ w x)) (1 (- w x)) (2 (+ w y)) (3 (- w y)) (4 (if (= *sw-z-neg* 1) (+ w z) z)) (otherwise (- w z)))))

(defun sw-clip-plane (p)
  "the polygon *SW-POLY* clipped by plane P (Sutherland and Hodgman), new vertices interpolated in clip space"
  (declare (type u8 p))
  (let ((n *sw-npoly*) (m 0))
    (declare (type u32 n m))
    (dotimes (i n)
      (let* ((a (aref *sw-poly* i)) (b (aref *sw-poly* (if (= (+ i 1) n) 0 (+ i 1))))
             (da (sw-plane a p)) (db (sw-plane b p)))
        (declare (type u32 a b) (type single-float da db))
        (when (and (>= da 0.0) (< m 31))
          (setf (aref *sw-poly2* m) a) (setq m (+ m 1)))
        (when (and (or (and (>= da 0.0) (< db 0.0)) (and (< da 0.0) (>= db 0.0))) (< m 31))
          (let ((r (sw-vertex-new)) (tt (/ da (- da db))))
            (declare (type u32 r) (type single-float tt))
            (when (< r +sw-max-vert+)
              (dotimes (k +sw-vrec+)
                (setf (sw-v r k) (+ (sw-v a k) (* tt (- (sw-v b k) (sw-v a k))))))
              (setf (aref *sw-poly2* m) r) (setq m (+ m 1)))))))
    (dotimes (i m) (setf (aref *sw-poly* i) (aref *sw-poly2* i)))
    (setq *sw-npoly* m))
  nil)

;;; ---- set-up ("Coordinate Transformations", "Polygons") --------------------------------------------------------------------

(defun sw-window (r k)
  "record R's window coordinate K (0 x, 1 y: fixed point, 1/256 pixel)"
  (declare (type u32 r) (type u8 k))
  (let* ((w (sw-v r 3)) (d (/ (sw-v r k) w))
         (f (if (= k 0) (+ (* (* 0.5 *sw-vw*) d) (+ *sw-vx* (* 0.5 *sw-vw*)))
                (+ (* (* 0.5 *sw-vh*) d) (+ *sw-vy* (* 0.5 *sw-vh*))))))
    (declare (type single-float w d f))
    (max -8388608 (min 8388608 (floor (+ (* f 256.0) 0.5))))))

(defun sw-triangle (a b c provoking)
  "records A B C (window-ordered as drawn) set up as a triangle of the draw, unless culled or empty"
  (declare (type u32 a b c provoking))
  (when (>= *sw-ntri* +sw-max-tri+)
    (sw-refuse +sw-r-vertices+)
    (return-from sw-triangle nil))
  (let* ((xa (sw-window a 0)) (ya (sw-window a 1)) (xb (sw-window b 0)) (yb (sw-window b 1))
         (xc (sw-window c 0)) (yc (sw-window c 1))
         (area2 (- (* (- xb xa) (- yc ya)) (* (- yb ya) (- xc xa)))))
    (declare (type (signed-byte 25) xa ya xb yb xc yc) (type (signed-byte 52) area2))
    (when (= area2 0) (return-from sw-triangle nil))
    ;; Vulkan's a is -area2 / 2: a > 0 is counter-clockwise
    (let ((front (if (= *sw-front-ccw* 1) (if (< area2 0) 1 0) (if (> area2 0) 1 0))))
      (declare (type u8 front))
      (when (or (and (= front 1) (logbitp 0 *sw-cull*)) (and (= front 0) (logbitp 1 *sw-cull*)))
        (return-from sw-triangle nil))
      ;; positive inside: b and c swapped for a negative area
      (when (< area2 0)
        (rotatef b c) (rotatef xb xc) (rotatef yb yc) (setq area2 (- area2)))
      (let ((tri *sw-ntri*))
        (declare (type u32 tri))
        (setf (aref *sw-tkind* tri) 0 (aref *sw-ta* tri) a (aref *sw-tb* tri) b (aref *sw-tc* tri) c (aref *sw-tp* tri) provoking
              (aref *sw-xa* tri) xa (aref *sw-ya* tri) ya (aref *sw-xb* tri) xb (aref *sw-yb* tri) yb
              (aref *sw-xc* tri) xc (aref *sw-yc* tri) yc
              ;; the pixels whose centre may be inside
              (aref *sw-bx0* tri) (max *sw-rx0* (floor (- (min xa xb xc) 128) 256))
              (aref *sw-by0* tri) (max *sw-ry0* (floor (- (min ya yb yc) 128) 256))
              (aref *sw-bx1* tri) (min *sw-rx1* (+ (floor (- (max xa xb xc) 128) 256) 1))
              (aref *sw-by1* tri) (min *sw-ry1* (+ (floor (- (max ya yb yc) 128) 256) 1))
              (aref *sw-za* tri) (sw-depth-of a) (aref *sw-zb* tri) (sw-depth-of b) (aref *sw-zc* tri) (sw-depth-of c)
              (aref *sw-wa* tri) (/ 1.0 (sw-v a 3)) (aref *sw-wb* tri) (/ 1.0 (sw-v b 3))
              (aref *sw-wc* tri) (/ 1.0 (sw-v c 3))
              (aref *sw-rarea* tri) (/ 1.0 (float area2 1.0)) (aref *sw-tfront* tri) front)
        (when (and (< (aref *sw-bx0* tri) (aref *sw-bx1* tri)) (< (aref *sw-by0* tri) (aref *sw-by1* tri)))
          (setq *sw-ntri* (+ tri 1))))))
  nil)

(defun sw-depth-of (r)
  "record R's framebuffer depth: zf = pz zd + oz; with DEPTH-NEGATIVE-ONE (zd in [-1, 1]) zf = (pz / 2) zd + (min + max) / 2"
  (declare (type u32 r))
  (let ((zd (/ (sw-v r 2) (sw-v r 3))))
    (declare (type single-float zd))
    (if (= *sw-z-neg* 1)
        (+ (* (* 0.5 (- *sw-vf* *sw-vn*)) zd) (* 0.5 (+ *sw-vf* *sw-vn*)))
        (+ (* (- *sw-vf* *sw-vn*) zd) *sw-vn*))))

(defun sw-primitive (a b c provoking)
  "the triangle of records A B C clipped, then its pieces set up"
  (declare (type u32 a b c provoking))
  (let ((out 0))
    (declare (type u8 out))
    (dotimes (p 6)
      (when (or (< p 4) (= *sw-clip-z* 1))
        (when (or (< (sw-plane a p) 0.0) (< (sw-plane b p) 0.0) (< (sw-plane c p) 0.0))
          (setq out 1))))
    (if (= out 0)
        (sw-triangle a b c provoking)
        (progn
          (setf (aref *sw-poly* 0) a (aref *sw-poly* 1) b (aref *sw-poly* 2) c)
          (setq *sw-npoly* 3)
          (dotimes (p 6)
            (when (and (> *sw-npoly* 0) (or (< p 4) (= *sw-clip-z* 1)))
              (sw-clip-plane p)))
          ;; the polygon as a fan: its first vertex in each piece
          (when (>= *sw-npoly* 3)
            (dotimes (i (- *sw-npoly* 2))
              (sw-triangle (aref *sw-poly* 0) (aref *sw-poly* (+ i 1)) (aref *sw-poly* (+ i 2)) provoking))))))
  nil)

(defun sw-polygon (a b c provoking edges)
  "the triangle of records A B C by the polygon mode of its facing ([VKSPEC] \"Polygon Mode\"): filled, or
   its edges in EDGES (bit 0 a-b, 1 b-c, 2 c-a: a polygon's own, not those inside it) as lines, or their
   first vertices as points; culled first"
  (declare (type u32 a b c provoking) (type u8 edges))
  (when (and (= *sw-mode-front* (gfx-code polygon-mode fill)) (= *sw-mode-back* (gfx-code polygon-mode fill)))
    (return-from sw-polygon (sw-primitive a b c provoking)))
  (when (or (<= (sw-v a 3) 0.0) (<= (sw-v b 3) 0.0) (<= (sw-v c 3) 0.0))
    (return-from sw-polygon (sw-primitive a b c provoking)))
  (let* ((xa (sw-window a 0)) (ya (sw-window a 1)) (xb (sw-window b 0)) (yb (sw-window b 1))
         (xc (sw-window c 0)) (yc (sw-window c 1))
         (area2 (- (* (- xb xa) (- yc ya)) (* (- yb ya) (- xc xa))))
         (front (if (= *sw-front-ccw* 1) (if (< area2 0) 1 0) (if (> area2 0) 1 0)))
         (mode (if (= front 1) *sw-mode-front* *sw-mode-back*)))
    (declare (type (signed-byte 25) xa ya xb yb xc yc) (type (signed-byte 52) area2) (type u8 front mode))
    (when (or (and (= front 1) (logbitp 0 *sw-cull*)) (and (= front 0) (logbitp 1 *sw-cull*)))
      (return-from sw-polygon nil))
    (cond ((= mode (gfx-code polygon-mode line))
           (when (logbitp 0 edges) (sw-line a b provoking 0))
           (when (logbitp 1 edges) (sw-line b c provoking 0))
           (when (logbitp 2 edges) (sw-line c a provoking 0)))
          ((= mode (gfx-code polygon-mode point))
           (when (logbitp 0 edges) (sw-point a))
           (when (logbitp 1 edges) (sw-point b))
           (when (logbitp 2 edges) (sw-point c)))
          (t (sw-primitive a b c provoking))))
  nil)

(defun sw-other-new (kind a b provoking)
  "a slot for a point or a line of records A B -> its number, or +SW-MAX-TRI+"
  (declare (type u8 kind) (type u32 a b provoking))
  (when (>= *sw-ntri* +sw-max-tri+)
    (sw-refuse +sw-r-vertices+)
    (return-from sw-other-new +sw-max-tri+))
  (let ((tri *sw-ntri*))
    (declare (type u32 tri))
    (setf (aref *sw-tkind* tri) kind (aref *sw-ta* tri) a (aref *sw-tb* tri) b (aref *sw-tc* tri) b
          (aref *sw-tp* tri) provoking
          (aref *sw-xa* tri) (sw-window a 0) (aref *sw-ya* tri) (sw-window a 1)
          (aref *sw-xb* tri) (sw-window b 0) (aref *sw-yb* tri) (sw-window b 1)
          (aref *sw-xc* tri) 0 (aref *sw-yc* tri) 0
          (aref *sw-za* tri) (sw-depth-of a) (aref *sw-zb* tri) (sw-depth-of b) (aref *sw-zc* tri) (sw-depth-of b)
          (aref *sw-wa* tri) (/ 1.0 (sw-v a 3)) (aref *sw-wb* tri) (/ 1.0 (sw-v b 3)) (aref *sw-wc* tri) (/ 1.0 (sw-v b 3))
          (aref *sw-rarea* tri) (/ 1.0 (float +sw-one+ 1.0)) (aref *sw-tfront* tri) 1 (aref *sw-lbase* tri) 0
          (aref *sw-lwidth* tri) 1)
    tri))

(defun sw-other-keep (tri)
  "slot TRI kept when its box has pixels"
  (declare (type u32 tri))
  (setf (aref *sw-bx0* tri) (max *sw-rx0* (aref *sw-bx0* tri)) (aref *sw-by0* tri) (max *sw-ry0* (aref *sw-by0* tri))
        (aref *sw-bx1* tri) (min *sw-rx1* (aref *sw-bx1* tri)) (aref *sw-by1* tri) (min *sw-ry1* (aref *sw-by1* tri)))
  (when (and (< (aref *sw-bx0* tri) (aref *sw-bx1* tri)) (< (aref *sw-by0* tri) (aref *sw-by1* tri)))
    (setq *sw-ntri* (+ tri 1)))
  nil)

(defun sw-point (a)
  "record A drawn as a point, unless outside the clip volume"
  (declare (type u32 a))
  (dotimes (p 6)
    (when (and (or (< p 4) (= *sw-clip-z* 1)) (< (sw-plane a p) 0.0))
      (return-from sw-point nil)))
  (let ((tri (sw-other-new 1 a a a)))
    (declare (type u32 tri))
    (when (< tri +sw-max-tri+)
      ;; the centres c with x - h <= c < x + h, in 1/256 pixel: pixel i's centre is 256 i + 128
      (let ((h (floor (+ (* (max *sw-point-size* 0.0) 128.0) 0.5))) (x (aref *sw-xa* tri)) (y (aref *sw-ya* tri)))
        (declare (type s32 h x y))
        (setf (aref *sw-bx0* tri) (floor (+ (- x h) 127) 256) (aref *sw-bx1* tri) (floor (+ (+ x h) 127) 256)
              (aref *sw-by0* tri) (floor (+ (- y h) 127) 256) (aref *sw-by1* tri) (floor (+ (+ y h) 127) 256)))
      (sw-other-keep tri)))
  nil)

(defun sw-line-first (a d)
  "the first pixel along an axis whose centre is at or after A (D > 0) or at or before it (D <= 0), 1/256 pixel"
  (declare (type s32 a d))
  (if (> d 0) (floor (+ (- a 128) 255) 256) (floor (- a 128) 256)))

(defun sw-line-count (a b)
  "the pixels along an axis from end A to end B (1/256 pixel): centres in [A, B), or in (B, A]"
  (declare (type s32 a b))
  (if (> b a)
      (max 0 (- (sw-line-first b 1) (sw-line-first a 1)))
      (max 0 (- (sw-line-first a 0) (sw-line-first b 0)))))

(defun sw-line (a b provoking base)
  "records A B drawn as a line, clipped, its stipple counter at BASE -> the counter at its end"
  (declare (type u32 a b provoking base))
  (let ((t0 0.0) (t1 1.0) (ra a) (rb b))
    (declare (type single-float t0 t1) (type u32 ra rb))
    ;; the parametric clip against each plane
    (dotimes (p 6)
      (when (or (< p 4) (= *sw-clip-z* 1))
        (let ((da (sw-plane a p)) (db (sw-plane b p)))
          (declare (type single-float da db))
          (cond ((and (< da 0.0) (< db 0.0)) (setq t1 -1.0))
                ((< da 0.0) (setq t0 (max t0 (/ da (- da db)))))
                ((< db 0.0) (setq t1 (min t1 (/ da (- da db)))))))))
    (when (>= t0 t1) (return-from sw-line base))
    (when (> t0 0.0)
      (setq ra (sw-vertex-new))
      (when (= ra +sw-max-vert+) (return-from sw-line base))
      (dotimes (k +sw-vrec+) (setf (sw-v ra k) (+ (sw-v a k) (* t0 (- (sw-v b k) (sw-v a k)))))))
    (when (< t1 1.0)
      (setq rb (sw-vertex-new))
      (when (= rb +sw-max-vert+) (return-from sw-line base))
      (dotimes (k +sw-vrec+) (setf (sw-v rb k) (+ (sw-v a k) (* t1 (- (sw-v b k) (sw-v a k)))))))
    (let ((tri (sw-other-new 2 ra rb provoking)))
      (declare (type u32 tri))
      (when (= tri +sw-max-tri+) (return-from sw-line base))
      (let* ((xa (aref *sw-xa* tri)) (ya (aref *sw-ya* tri)) (xb (aref *sw-xb* tri)) (yb (aref *sw-yb* tri))
             (wd (max 1 (min 64 (floor (+ *sw-line-width* 0.5)))))
             (n (if (>= (abs (- xb xa)) (abs (- yb ya))) (sw-line-count xa xb) (sw-line-count ya yb))))
        (declare (type s32 xa ya xb yb wd) (type u32 n))
        (setf (aref *sw-lwidth* tri) wd (aref *sw-lbase* tri) base
              (aref *sw-bx0* tri) (- (floor (min xa xb) 256) wd 1) (aref *sw-bx1* tri) (+ (floor (max xa xb) 256) wd 2)
              (aref *sw-by0* tri) (- (floor (min ya yb) 256) wd 1) (aref *sw-by1* tri) (+ (floor (max ya yb) 256) wd 2))
        (sw-other-keep tri)
        (wrap 32 (+ base n))))))

;;; ---- the tests and the output ("Fragment Operations", "The Framebuffer") --------------------------------------------------------------

(defun sw-compare (op a b)
  "A OP B for a compare-op code"
  (declare (type u8 op) (type single-float a b))
  (case op (0 nil) (1 (< a b)) (2 (= a b)) (3 (<= a b)) (4 (> a b)) (5 (/= a b)) (6 (>= a b)) (otherwise t)))

(defun sw-compare-u (op a b)
  (declare (type u8 op) (type u32 a b))
  (case op (0 nil) (1 (< a b)) (2 (= a b)) (3 (<= a b)) (4 (> a b)) (5 (/= a b)) (6 (>= a b)) (otherwise t)))

(defun sw-stencil-op (op s ref)
  "stencil operation OP on the stored S (8 bits)"
  (declare (type u8 op s) (type u32 ref))
  (case op
    (0 s) (1 0) (2 (logand ref #xFF)) (3 (min 255 (+ s 1))) (4 (max 0 (- s 1))) (5 (logand (lognot s) #xFF))
    (6 (logand (+ s 1) #xFF)) (otherwise (logand (- s 1) #xFF))))

(defun sw-factor (f c src dst sa da k)
  "blend factor F for channel C (3 alpha) of source SRC, destination DST, their alphas SA DA, constant K"
  (declare (type u8 f c) (type single-float src dst sa da k))
  (case f
    (0 0.0) (1 1.0) (2 src) (3 (- 1.0 src)) (4 dst) (5 (- 1.0 dst)) (6 sa) (7 (- 1.0 sa)) (8 da) (9 (- 1.0 da))
    (10 k) (11 (- 1.0 k)) (12 (aref *sw-bconst* 3)) (13 (- 1.0 (aref *sw-bconst* 3)))
    (14 (if (= c 3) 1.0 (min sa (- 1.0 da))))
    (otherwise 1.0)))

(defun sw-unorm-int (c bits)
  "C, taken into 0 to 1, as an unorm of BITS bits (24 at most), to nearest"
  (declare (type single-float c) (type u8 bits))
  (f32-round-half-up (* (if (> c 0.0) (min c 1.0) 0.0) (float (- (ash 1 (min bits 24)) 1) 1.0))))

(defun sw-logic (op s d)
  (declare (type u8 op) (type u32 s d))
  (logand #xFFFFFF
          (case op
            (0 0) (1 (logand s d)) (2 (logand s (lognot d))) (3 s) (4 (logand (lognot s) d)) (5 d)
            (6 (logxor s d)) (7 (logior s d)) (8 (lognot (logior s d))) (9 (lognot (logxor s d))) (10 (lognot d))
            (11 (logior s (lognot d))) (12 (lognot s)) (13 (logior (lognot s) d)) (14 (lognot (logand s d)))
            (otherwise #xFFFFFF))))

(defun sw-output (w px)
  "worker W's fragment outputs to every colour target at pixel index PX: blend, logic op, mask, stored"
  (declare (type u32 w px))
  (dotimes (tg *sw-ncolor*)
    (let* ((slot (aref *sw-cslot* tg)) (at (+ (aref *sw-sf-base* slot) (* 4 px))) (mask (aref *sw-wmask* tg))
           (sa (sw-fs-out w tg 3)) (da (aref *sw-color* (+ at 3))))
      (declare (type u8 slot mask) (type u32 at) (type single-float sa da))
      (dotimes (c 4)
        (when (logbitp c mask)
          (let* ((word (aref *sw-cchan* (+ (* 4 tg) c))) (src (sw-fs-out w tg c)) (dst (aref *sw-color* (+ at c)))
                 (v src))
            (declare (type u32 word) (type single-float src dst v))
            (when (= (ldb (byte 4 8) word) 1)
              (setq src (if (> src 0.0) (min src 1.0) 0.0)))
            (when (= (aref *sw-blend-on* tg) 1)
              (let* ((b (+ (* 6 tg) (if (= c 3) 3 0)))
                     (fs (sw-factor (aref *sw-blend* b) c src dst sa da (aref *sw-bconst* c)))
                     (fd (sw-factor (aref *sw-blend* (+ b 1)) c src dst sa da (aref *sw-bconst* c)))
                     (op (aref *sw-blend* (+ b 2))))
                (declare (type single-float fs fd) (type u8 op))
                (setq v (case op
                          (1 (- (* src fs) (* dst fd)))
                          (2 (- (* dst fd) (* src fs)))
                          (3 (min src dst))
                          (4 (max src dst))
                          (otherwise (+ (* src fs) (* dst fd)))))))
            (when (and (= *sw-logic* 1) (= (ldb (byte 4 8) word) 1))
              (let ((bits (ldb (byte 8 0) word)))
                (declare (type u8 bits))
                (setq v (/ (float (logand (sw-logic *sw-logic-op* (sw-unorm-int src bits) (sw-unorm-int dst bits))
                                          (- (ash 1 (min bits 24)) 1)) 1.0)
                           (float (- (ash 1 (min bits 24)) 1) 1.0)))))
            (setf (aref *sw-color* (+ at c)) (sw-quantize v word)))))))
  nil)

(defun sw-depth-word (z)
  "depth Z as the attachment's format holds it: an unorm's integer, or a float's bits"
  (declare (type single-float z))
  (if (= *sw-dfloat* 1)
      (f32-bits z)
      (sw-unorm-int z *sw-dbits*)))

(defun sw-depth-pass (z front px)
  "the depth and stencil tests of a fragment of depth Z at pixel index PX, their writes -> 1 passed"
  (declare (type single-float z) (type u8 front) (type u32 px))
  (when (= *sw-dslot* +sw-surfaces+) (return-from sw-depth-pass 1))
  (let* ((at (+ (aref *sw-sf-base* *sw-dslot*) px)) (stored (aref *sw-depth* at)) (q (sw-depth-word z))
         (pass (if (= *sw-depth-test* 0) t
                   (if (= *sw-dfloat* 1)
                       (sw-compare *sw-depth-cmp* (bits-f32 q) (bits-f32 stored))
                       (sw-compare-u *sw-depth-cmp* q stored)))))
    (declare (type u32 at stored q))
    (when (and (= *sw-stencil-test* 1) (= *sw-has-stencil* 1))
      (let* ((f (if (= front 1) 0 1)) (s (aref *sw-stencil* at)) (cm (aref *sw-sface* (* 3 f)))
             (wm (aref *sw-sface* (+ (* 3 f) 1))) (ref (aref *sw-sface* (+ (* 3 f) 2)))
             (spass (sw-compare-u (aref *sw-scmp* f) (logand ref cm #xFF) (logand s cm)))
             (op (cond ((not spass) (aref *sw-sfail* f)) ((not pass) (aref *sw-szfail* f)) (t (aref *sw-spass* f))))
             (n (sw-stencil-op op s ref)))
        (declare (type u8 f s op n) (type u32 cm wm ref))
        (setf (aref *sw-stencil* at) (logior (logand n wm) (logand s (lognot wm) #xFF)))
        (unless spass (return-from sw-depth-pass 0))))
    (if pass
        (progn (when (and (= *sw-depth-test* 1) (= *sw-depth-write* 1)) (setf (aref *sw-depth* at) q)) 1)
        0)))

;;; ---- a tile ------------------------------------------------------------------------------------------

;; each worker's row of edge values: 64 a worker, the tile's width at most
(declaim (type (simple-array (signed-byte 64) (2048)) *sw-e0* *sw-e1* *sw-e2*)
         (type (simple-array u32 (32)) *sw-frags*))
(defvar *sw-e0* (make-array 2048 :element-type '(signed-byte 64) :initial-element 0))
(defvar *sw-e1* (make-array 2048 :element-type '(signed-byte 64) :initial-element 0))
(defvar *sw-e2* (make-array 2048 :element-type '(signed-byte 64) :initial-element 0))
(defvar *sw-frags* (make-array 32 :element-type 'u32 :initial-element 0))

(declaim (type u32 *sw-tiles-x*))
(defparameter *sw-tiles-x* 1)

(defun sw-edge-bias (dx dy)
  "0 for a top or a left edge (a centre on it is covered), 1 for another, the edge from (dx, dy) with
   the inside on its positive side, y down"
  (declare (type (signed-byte 26) dx dy))
  (if (or (< dy 0) (and (= dy 0) (> dx 0))) 0 1))

(defun sw-frag-z (tri e0 e1 e2)
  "the depth of triangle TRI's fragment of edge values E0 E1 E2, in the viewport's range"
  (declare (type u32 tri) (type (signed-byte 64) e0 e1 e2))
  (let* ((ra (aref *sw-rarea* tri)) (la (* (float e0 1.0) ra)) (lb (* (float e1 1.0) ra)) (lc (* (float e2 1.0) ra))
         (z (+ (* la (aref *sw-za* tri)) (* lb (aref *sw-zb* tri)) (* lc (aref *sw-zc* tri)))))
    (declare (type single-float ra la lb lc z))
    (max (min *sw-vn* *sw-vf*) (min (max *sw-vn* *sw-vf*) z))))

(defun sw-frag-inputs (w tri x y e0 e1 e2 z)
  "worker W's fragment inputs (SW-FS-IN, SW-FS-X ..) of triangle TRI at pixel X Y, edge values E0 E1 E2, depth Z"
  (declare (type u32 w tri) (type s32 x y) (type (signed-byte 64) e0 e1 e2) (type single-float z))
  (let* ((ra (aref *sw-rarea* tri)) (la (* (float e0 1.0) ra)) (lb (* (float e1 1.0) ra)) (lc (* (float e2 1.0) ra))
         (qa (* la (aref *sw-wa* tri))) (qb (* lb (aref *sw-wb* tri))) (qc (* lc (aref *sw-wc* tri)))
         (iw (+ qa qb qc)) (ra2 (aref *sw-ta* tri)) (rb (aref *sw-tb* tri)) (rc (aref *sw-tc* tri))
         (rp (aref *sw-tp* tri)) (pa (/ qa iw)) (pb (/ qb iw)) (pc (/ qc iw)))
    (declare (type single-float ra la lb lc qa qb qc iw pa pb pc) (type u32 ra2 rb rc rp))
    (dotimes (k 16)
      (when (logbitp k *sw-varying-mask*)
        (let ((mode (aref *sw-varying-interp* k)) (o (+ 4 (* 4 k))))
          (declare (type u8 mode) (type u32 o))
          (dotimes (c 4)
            (setf (sw-fs-in w k c)
                  (cond ((= mode (gfx-code shade-interp flat)) (sw-v rp (+ o c)))
                        ((= mode (gfx-code shade-interp noperspective))
                         (+ (* la (sw-v ra2 (+ o c))) (* lb (sw-v rb (+ o c))) (* lc (sw-v rc (+ o c)))))
                        (t (+ (* pa (sw-v ra2 (+ o c))) (* pb (sw-v rb (+ o c))) (* pc (sw-v rc (+ o c)))))))))))
    (setf (sw-fs-x w) (+ (float x 1.0) 0.5) (sw-fs-y w) (+ (float y 1.0) 0.5) (sw-fs-z w) z (sw-fs-w w) iw
          (sw-fs-facing w) (aref *sw-tfront* tri) (aref *sw-fsdw* w) 0))
  nil)

(defun sw-frag-late (w tri px z)
  "worker W's shaded fragment of TRI at pixel index PX, depth Z: the alpha test, the late depth test, the
   outputs"
  (declare (type u32 w tri px) (type single-float z))
  (let ((early (and (= *sw-fs-kills* 0) (= *sw-fs-writes-depth* 0))))
    (when (and (= *sw-alpha-test* 1) (not (sw-compare *sw-alpha-cmp* (sw-fs-out w 0 3) *sw-alpha-ref*)))
      (return-from sw-frag-late nil))
    (unless early
      (when (= (aref *sw-fsdw* w) 1) (setq z (aref *sw-fsd* w)))
      (when (= (sw-depth-pass z (aref *sw-tfront* tri) px) 0)
        (return-from sw-frag-late nil)))
    (sw-output w px))
  nil)

(defun sw-fragment (w tri x y e0 e1 e2)
  "the fragment of triangle TRI at pixel X Y, its edge values E0 (opposite a) E1 E2 -> worker W's work"
  (declare (type u32 w tri) (type s32 x y) (type (signed-byte 64) e0 e1 e2))
  (let ((z (sw-frag-z tri e0 e1 e2)) (px (+ (* (wrap 32 y) *sw-dwidth*) (wrap 32 x)))
        (early (and (= *sw-fs-kills* 0) (= *sw-fs-writes-depth* 0))))
    (declare (type single-float z) (type u32 px))
    (when (and early (= (sw-depth-pass z (aref *sw-tfront* tri) px) 0))
      (return-from sw-fragment nil))
    (sw-frag-inputs w tri x y e0 e1 e2 z)
    (setf (aref *sw-frags* w) (wrap 32 (+ (aref *sw-frags* w) 1)))
    (when (= (present-sw-fragment w) 0)
      (return-from sw-fragment nil))
    (sw-frag-late w tri px z))
  nil)

(defun sw-quads (w tri x0 x1 y0 y1)
  "triangle TRI's fragments in pixels X0..X1 x Y0..Y1 of a tile, shaded eight lanes at a time: two 2x2 quads
   side by side, the lanes outside the triangle or the tile helpers (they run, they write nothing)"
  (declare (type u32 w tri) (type s32 x0 x1 y0 y1))
  (let* ((xa (aref *sw-xa* tri)) (ya (aref *sw-ya* tri)) (xb (aref *sw-xb* tri)) (yb (aref *sw-yb* tri))
         (xc (aref *sw-xc* tri)) (yc (aref *sw-yc* tri))
         (dx0 (- xc xb)) (dy0 (- yc yb)) (dx1 (- xa xc)) (dy1 (- ya yc)) (dx2 (- xb xa)) (dy2 (- yb ya))
         (k0 (sw-edge-bias dx0 dy0)) (k1 (sw-edge-bias dx1 dy1)) (k2 (sw-edge-bias dx2 dy2))
         (early (and (= *sw-fs-kills* 0) (= *sw-fs-writes-depth* 0)))
         (qx0 (logand x0 (lognot 1))) (qy0 (logand y0 (lognot 1))))
    (declare (type (signed-byte 25) xa ya xb yb xc yc) (type (signed-byte 26) dx0 dy0 dx1 dy1 dx2 dy2)
             (type u1 k0 k1 k2) (type s32 qx0 qy0))
    (do ((y qy0 (+ y 2))) ((>= y y1))
      (declare (type s32 y))
      (do ((x qx0 (+ x 4))) ((>= x x1))
        (declare (type s32 x))
        (let ((covered 0))
          (declare (type u32 covered))
          (dotimes (l 8)
            (let* ((px (+ x (* 2 (ash l -2)) (logand l 1))) (py (+ y (logand (ash l -1) 1)))
                   (cx (+ (* 256 px) 128)) (cy (+ (* 256 py) 128))
                   (e0 (- (* dx0 (- cy yb)) (* dy0 (- cx xb)))) (e1 (- (* dx1 (- cy yc)) (* dy1 (- cx xc))))
                   (e2 (- (* dx2 (- cy ya)) (* dy2 (- cx xa))))
                   (in (and (>= px x0) (< px x1) (>= py y0) (< py y1) (>= (- e0 k0) 0) (>= (- e1 k1) 0) (>= (- e2 k2) 0)))
                   (z (sw-frag-z tri e0 e1 e2)))
              (declare (type s32 px py) (type (signed-byte 34) cx cy) (type (signed-byte 64) e0 e1 e2) (type single-float z))
              (when in
                (when (or (not early) (= (sw-depth-pass z (aref *sw-tfront* tri) (+ (* (wrap 32 py) *sw-dwidth*) (wrap 32 px))) 1))
                  (setq covered (logior covered (ash 1 l)))))))
          (unless (= covered 0)
            ;; the lanes' inputs, helpers' too, only where some lane is covered
            (dotimes (l 8)
              (let* ((px (+ x (* 2 (ash l -2)) (logand l 1))) (py (+ y (logand (ash l -1) 1)))
                     (cx (+ (* 256 px) 128)) (cy (+ (* 256 py) 128))
                     (e0 (- (* dx0 (- cy yb)) (* dy0 (- cx xb)))) (e1 (- (* dx1 (- cy yc)) (* dy1 (- cx xc))))
                     (e2 (- (* dx2 (- cy ya)) (* dy2 (- cx xa))))
                     (z (sw-frag-z tri e0 e1 e2)))
                (declare (type s32 px py) (type (signed-byte 34) cx cy) (type (signed-byte 64) e0 e1 e2) (type single-float z))
                (sw-frag-inputs w tri px py e0 e1 e2 z)
                (dotimes (k 16)
                  (when (logbitp k *sw-varying-mask*)
                    (dotimes (c 4) (setf (sw-q-in w l k c) (sw-fs-in w k c)))))
                (setf (sw-q-pos w l 0) (sw-fs-x w) (sw-q-pos w l 1) (sw-fs-y w) (sw-q-pos w l 2) z (sw-q-pos w l 3) (sw-fs-w w)
                      (sw-q-facing w l) (aref *sw-tfront* tri))))
            (setf (aref *sw-frags* w) (wrap 32 (+ (aref *sw-frags* w) (logcount covered))))
            (let* ((r (present-sw-quads w 255 covered)) (keep (logand covered (lognot r))))
              (declare (type u32 r keep))
              (dotimes (l 8)
                (when (logbitp l keep)
                  (let ((px (+ x (* 2 (ash l -2)) (logand l 1))) (py (+ y (logand (ash l -1) 1))))
                    (declare (type s32 px py))
                    (dotimes (tg 4) (dotimes (c 4) (setf (sw-fs-out w tg c) (sw-q-out w l tg c))))
                    (setf (aref *sw-fsdw* w) (if (logbitp 8 r) 1 0) (aref *sw-fsd* w) (sw-q-depth w l))
                    (sw-frag-late w tri (+ (* (wrap 32 py) *sw-dwidth*) (wrap 32 px)) (sw-q-pos w l 2)))))))))))
  nil)

(defun sw-line-at (tri x y)
  "line TRI's weight of its end b at pixel X Y, 0 .. +SW-ONE+, or -1 when the pixel is not the line's"
  (declare (type u32 tri) (type s32 x y))
  (let* ((xa (aref *sw-xa* tri)) (ya (aref *sw-ya* tri)) (xb (aref *sw-xb* tri)) (yb (aref *sw-yb* tri))
         (dx (- xb xa)) (dy (- yb ya)) (cx (+ (* 256 x) 128)) (cy (+ (* 256 y) 128))
         (xmajor (>= (abs dx) (abs dy)))
         ;; along the major axis: the centre, the ends; across: the centre, the end a, the slope's terms
         (c (if xmajor cx cy)) (a0 (if xmajor xa ya)) (a1 (if xmajor xb yb)) (d (- a1 a0))
         (m (if xmajor y x)) (e0 (if xmajor ya xa)) (e (if xmajor dy dx))
         (wd (aref *sw-lwidth* tri)))
    (declare (type s32 xa ya xb yb dx dy cx cy c a0 a1 d m e0 e) (type u8 wd))
    (when (or (= d 0) (if (> d 0) (or (< c a0) (>= c a1)) (or (> c a0) (<= c a1))))
      (return-from sw-line-at -1))
    ;; the line across the major axis at the centre, 1/256 pixel; its pixel, the first of the width's
    (let* ((at (+ e0 (floor (* (- c a0) e) d))) (lo (- (floor at 256) (floor (- wd 1) 2))))
      (declare (type s32 at lo))
      (when (or (< m lo) (>= m (+ lo wd)))
        (return-from sw-line-at -1)))
    (when (= *sw-stipple* 1)
      (let* ((first (sw-line-first a0 d)) (n (if (> d 0) (- (if xmajor x y) first) (- first (if xmajor x y))))
             (sc (wrap 32 (+ (aref *sw-lbase* tri) n))))
        (declare (type s32 first n) (type u32 sc))
        (unless (logbitp (mod (floor sc (max 1 *sw-stipple-factor*)) 16) *sw-stipple-pattern*)
          (return-from sw-line-at -1))))
    (let ((len2 (+ (* (float dx 1.0) (float dx 1.0)) (* (float dy 1.0) (float dy 1.0))))
          (dot (+ (* (float (- cx xa) 1.0) (float dx 1.0)) (* (float (- cy ya) 1.0) (float dy 1.0)))))
      (declare (type single-float len2 dot))
      (max 0 (min +sw-one+ (floor (+ (* (float +sw-one+ 1.0) (/ dot len2)) 0.5)))))))

(defun sw-tile-other (w tri x0 x1 y0 y1)
  "point or line TRI's fragments in pixels X0..X1 x Y0..Y1 of a tile"
  (declare (type u32 w tri) (type s32 x0 x1 y0 y1))
  (let ((kind (aref *sw-tkind* tri)))
    (declare (type u8 kind))
    (do ((y y0 (+ y 1))) ((>= y y1))
      (declare (type s32 y))
      (do ((x x0 (+ x 1))) ((>= x x1))
        (declare (type s32 x))
        (if (= kind 1)
            (sw-fragment w tri x y +sw-one+ 0 0)
            (let ((tb (sw-line-at tri x y)))
              (declare (type s32 tb))
              (when (>= tb 0)
                (sw-fragment w tri x y (- +sw-one+ tb) tb 0)))))))
  nil)

(declaim (notinline present-sw-collect))
(defun present-sw-collect (w tri px z)
  "A compute host can gather interpolated inputs before committing depth and colour."
  (declare (type u32 w tri px) (type single-float z) (ignore w tri px z))
  nil)

(defun sw-tile (tile collect)
  "every triangle of the draw over tile TILE, in order"
  (declare (type u32 tile collect))
  (let* ((w (par-worker)) (base (* 64 w))
         (tx0 (+ *sw-rx0* (* +sw-tile+ (mod tile *sw-tiles-x*)))) (ty0 (+ *sw-ry0* (* +sw-tile+ (floor tile *sw-tiles-x*))))
         (tx1 (min *sw-rx1* (+ tx0 +sw-tile+))) (ty1 (min *sw-ry1* (+ ty0 +sw-tile+)))
         (quads (if (= collect 1) 0 (present-sw-quads-p))))
    (declare (type (unsigned-byte 5) w) (type (unsigned-byte 11) base) (type s32 tx0 ty0 tx1 ty1) (type u32 quads))
    (dotimes (tri *sw-ntri*)
      (let ((x0 (max tx0 (aref *sw-bx0* tri))) (x1 (min tx1 (aref *sw-bx1* tri)))
            (y0 (max ty0 (aref *sw-by0* tri))) (y1 (min ty1 (aref *sw-by1* tri))))
        (declare (type s32 x0 x1 y0 y1))
        (when (and (< x0 x1) (< y0 y1) (/= (aref *sw-tkind* tri) 0))
          (sw-tile-other w tri x0 x1 y0 y1))
        (when (and (< x0 x1) (< y0 y1) (= (aref *sw-tkind* tri) 0) (= quads 1))
          (sw-quads w tri x0 x1 y0 y1))
        (when (and (< x0 x1) (< y0 y1) (= (aref *sw-tkind* tri) 0) (= quads 0))
          (let* ((xa (aref *sw-xa* tri)) (ya (aref *sw-ya* tri)) (xb (aref *sw-xb* tri)) (yb (aref *sw-yb* tri))
                 (xc (aref *sw-xc* tri)) (yc (aref *sw-yc* tri))
                 ;; edge 0 b->c (opposite a), 1 c->a, 2 a->b: E(p) = dx (py - y0) - dy (px - x0)
                 (dx0 (- xc xb)) (dy0 (- yc yb)) (dx1 (- xa xc)) (dy1 (- ya yc)) (dx2 (- xb xa)) (dy2 (- yb ya))
                 (k0 (sw-edge-bias dx0 dy0)) (k1 (sw-edge-bias dx1 dy1)) (k2 (sw-edge-bias dx2 dy2))
                 (n (- x1 x0)) (cx (+ (* 256 x0) 128)))
            (declare (type (signed-byte 25) xa ya xb yb xc yc) (type (signed-byte 26) dx0 dy0 dx1 dy1 dx2 dy2)
                     (type u1 k0 k1 k2) (type (integer 0 32) n) (type (signed-byte 34) cx))
            (do ((y y0 (+ y 1))) ((>= y y1))
              (declare (type s32 y))
              (let* ((cy (+ (* 256 y) 128))
                     ;; the edge values at the row's first centre, less the bias: covered where all are >= 0
                     (f0 (- (- (* dx0 (- cy yb)) (* dy0 (- cx xb))) k0))
                     (f1 (- (- (* dx1 (- cy yc)) (* dy1 (- cx xc))) k1))
                     (f2 (- (- (* dx2 (- cy ya)) (* dy2 (- cx xa))) k2))
                     (s0 (* 256 dy0)) (s1 (* 256 dy1)) (s2 (* 256 dy2)))
                (declare (type (signed-byte 34) cy) (type (signed-byte 62) f0 f1 f2) (type (signed-byte 34) s0 s1 s2))
                ;; the row's edge values: a leaf loop, the host's lanes
                (dotimes (i n)
                  (declare (independent))
                  (setf (aref *sw-e0* (+ base i)) (- f0 (* s0 i))
                        (aref *sw-e1* (+ base i)) (- f1 (* s1 i))
                        (aref *sw-e2* (+ base i)) (- f2 (* s2 i))))
                (dotimes (i n)
                  (let ((e0 (aref *sw-e0* (+ base i))) (e1 (aref *sw-e1* (+ base i))) (e2 (aref *sw-e2* (+ base i))))
                    (declare (type (signed-byte 64) e0 e1 e2))
                    (when (and (>= e0 0) (>= e1 0) (>= e2 0))
                      (if (= collect 0)
                          (sw-fragment w tri (+ x0 i) y (+ e0 k0) (+ e1 k1) (+ e2 k2))
                          (let ((z (sw-frag-z tri (+ e0 k0) (+ e1 k1) (+ e2 k2))))
                            (declare (type single-float z))
                            (sw-frag-inputs w tri (+ x0 i) y (+ e0 k0) (+ e1 k1) (+ e2 k2) z)
                            (present-sw-collect w tri (+ (* (wrap 32 y) *sw-dwidth*) (wrap 32 (+ x0 i))) z)))))))))))))
  nil)

;;; ---- the operations -----------------------------------------------------------------------------------

(declaim (type u32 *sw-draws* *sw-clears* *sw-skipped* *sw-flips* *sw-tris*) (type u64 *sw-frag-total*))
(defparameter *sw-draws* 0)
(defparameter *sw-clears* 0)
(defparameter *sw-skipped* 0)
(defparameter *sw-flips* 0)
(defparameter *sw-tris* 0)
(defparameter *sw-frag-total* 0)
(declaim (type u32 *sw-written-back*))
(defparameter *sw-written-back* 0 "surfaces written back to guest memory")

(defun sw-draw-uses-depth (gfx)
  "1 when the draw reads or writes its depth target: core's GFX-DEPTH-STATE-INFO, less a depth test that always
   passes, with no write and no stencil test beside it"
  (declare (type gfx gfx))
  (multiple-value-bind (used dirty) (gfx-depth-state-info gfx)
    (if (and used (or dirty (/= (gs depth compare) (gfx-code compare-op always)))) 1 0)))

(defun sw-targets (gfx depth-used)
  "the pass's surfaces: colour targets and depth into the draw's state -> 1, or 0 (a format not stored). The depth
   only where the operation tests, writes or clears it, or its stencil (DEPTH-USED 1): one address has one surface
   here, and a depth target left at a display buffer's address would drop that buffer's (SW-SURFACE)"
  (declare (type gfx gfx) (type u8 depth-used))
  (let* ((w (+ (max 0 (gs pass x)) (gs pass width))) (h (+ (max 0 (gs pass y)) (gs pass height))) (n 0)
         (need-c 0) (need-d 0) (nc (min 4 (gs color-target count)))
         (daddr (if (or (= depth-used 0) (= (gs depth-target format) 0)) 0 (gs depth-attachment address))))
    (declare (type u32 w h nc) (type u8 n) (type u64 need-c need-d daddr))
    (setq *sw-dwidth* w)
    ;; Touch already-resident targets and pre-check pool room so a multi-target pass never wraps mid-bind
    (dotimes (i nc)
      (let ((fmt (gs color-target i format)) (addr (gs attachment i address)))
        (declare (type u32 fmt) (type u64 addr))
        (when (and (/= fmt 0) (/= addr 0))
          (let ((hit (sw-surface-find addr w h fmt 0)))
            (declare (type u8 hit))
            (if (< hit +sw-surfaces+)
                (progn (setq *sw-sf-tick* (wrap 32 (+ *sw-sf-tick* 1)))
                       (setf (aref *sw-sf-stamp* hit) *sw-sf-tick*))
                (setq need-c (+ need-c (* (wrap 64 w) (wrap 64 h) 4))))))))
    (let ((fmt (gs depth-target format)))
      (declare (type u32 fmt))
      (when (/= daddr 0)
        (let ((hit (sw-surface-find daddr w h fmt 1)))
          (declare (type u8 hit))
          (if (< hit +sw-surfaces+)
              (progn (setq *sw-sf-tick* (wrap 32 (+ *sw-sf-tick* 1)))
                     (setf (aref *sw-sf-stamp* hit) *sw-sf-tick*))
              (setq need-d (+ need-d (* (wrap 64 w) (wrap 64 h))))))))
    (when (or (and (> need-c 0) (> (+ *sw-color-next* need-c) +sw-color-words+))
              (and (> need-d 0) (> (+ *sw-depth-next* need-d) +sw-depth-words+)))
      (sw-surfaces-forget))
    (dotimes (i nc)
      (let ((fmt (gs color-target i format)) (addr (gs attachment i address)))
        (declare (type u32 fmt) (type u64 addr))
        (when (and (/= fmt 0) (/= addr 0))
          (when (= (sw-color-chan fmt 0) #xFFFF)
            (sw-refuse +sw-r-target+)
            (return-from sw-targets 0))
          (let ((slot (sw-surface addr w h fmt 0)))
            (declare (type u8 slot))
            (when (= slot +sw-surfaces+) (sw-refuse +sw-r-size+) (return-from sw-targets 0))
            (setf (aref *sw-cslot* n) slot (aref *sw-sf-dirty* slot) 1 (aref *sw-sf-pitch* slot) (gs attachment i pitch))
            (dotimes (c 4) (setf (aref *sw-cchan* (+ (* 4 n) c)) (sw-color-chan fmt c)))
            (setf (aref *sw-blend-on* n) (gs blend i enable) (aref *sw-wmask* n) (gs blend i write-mask)
                  (aref *sw-blend* (* 6 n)) (gs blend i src-color) (aref *sw-blend* (+ (* 6 n) 1)) (gs blend i dst-color)
                  (aref *sw-blend* (+ (* 6 n) 2)) (gs blend i color-op) (aref *sw-blend* (+ (* 6 n) 3)) (gs blend i src-alpha)
                  (aref *sw-blend* (+ (* 6 n) 4)) (gs blend i dst-alpha) (aref *sw-blend* (+ (* 6 n) 5)) (gs blend i alpha-op))
            (when (= (gs blend i write-enable) 0) (setf (aref *sw-wmask* n) 0))
            (when (and (= (gs blend i enable) 1) (or (> (gs blend i color-op) 4) (> (gs blend i alpha-op) 4)))
              (sw-refuse +sw-r-blend-op+))
            (setq n (+ n 1))))))
    (setq *sw-ncolor* n *sw-dslot* +sw-surfaces+)
    (let ((fmt (gs depth-target format)))
      (declare (type u32 fmt))
      (when (/= daddr 0)
        (let ((d (sw-depth-chan fmt)))
          (declare (type u32 d))
          (when (= d #xFFFF) (sw-refuse +sw-r-target+) (return-from sw-targets 0))
          (let ((slot (sw-surface daddr w h fmt 1)))
            (declare (type u8 slot))
            (when (= slot +sw-surfaces+) (sw-refuse +sw-r-size+) (return-from sw-targets 0))
            (setf (aref *sw-sf-pitch* slot) (gs depth-attachment pitch))
            (when (or (= (gs depth write) 1) (= (gs stencil test) 1))
              (setf (aref *sw-sf-dirty* slot) 1))
            (setq *sw-dslot* slot *sw-dbits* (ldb (byte 8 0) d) *sw-dfloat* (if (= (ldb (byte 4 8) d) 3) 1 0)
                  *sw-has-stencil* (ldb (byte 1 16) d)))))))
  1)

;; a GPU host that mirrors the surfaces (the Adreno build's: a8raster.lisp; the AMD GPU build's: am3d.lisp):
;; their copies brought back before the CPU reads or writes them, its depth told of a clear
(declaim (notinline present-sw-gpu-sync present-sw-gpu-sync-slot present-sw-gpu-cleared present-sw-gpu-clear
                    present-sw-gpu-write-back present-sw-gpu-flip present-sw-gpu-show-guest
                    present-sw-gpu-summary))
(defun present-sw-gpu-summary () "the GPU host's counts, when the presenter closes" nil)
(defun present-sw-gpu-sync () "the surfaces a GPU host holds, brought back to the CPU's memory" nil)
(defun present-sw-gpu-sync-slot (slot depth)
  "surface SLOT (DEPTH 1: depth buffer) brought back to CPU memory if GPU-resident; defaults to full sync"
  (declare (type u32 slot depth) (ignorable slot depth))
  (present-sw-gpu-sync))
(defun present-sw-gpu-cleared () "the CPU cleared the draw's surfaces" nil)
(defun present-sw-gpu-clear (gfx)
  "clear on the GPU host directly -> 1 if handled, 0 to fall back to CPU clear"
  (declare (type gfx gfx) (ignorable gfx))
  0)
(defun present-sw-gpu-write-back (address)
  "a write-back taken by the GPU host (in-place surface already in guest memory) -> 1, or 0 for the CPU"
  (declare (type u64 address) (ignorable address))
  0)
(defun present-sw-gpu-flip (address width height)
  "a flip taken by the GPU host (direct 2D scanout from GPU/guest memory) -> 1, or 0 for the CPU"
  (declare (type u64 address) (type u32 width height) (ignorable address width height))
  0)
(defun present-sw-gpu-show-guest (ea width height pitch)
  "a picture the machine's CPU wrote in guest memory at EA (bytes A R G B, rows of PITCH bytes), shown by the GPU
   host from there -> 1, or 0: the machine makes it with PRESENT-PICTURE"
  (declare (type u32 ea width height pitch) (ignorable ea width height pitch))
  0)

(defun present-sw-clear (gfx)
  "the state's clear event: its rectangle of the colour attachment (its channels) and of the depth and stencil"
  (declare (type gfx gfx))
  (when (or (= (sw-targets gfx (if (logtest (gs clear aspects) 6) 1 0)) 0) (/= (gs clear layer) 0))
    (return-from present-sw-clear nil))
  (when (and (/= *sw-dslot* +sw-surfaces+) (logtest (gs clear aspects) 6))
    (setf (aref *sw-sf-dirty* *sw-dslot*) 1))
  (when (= (present-sw-gpu-clear gfx) 1)
    (setq *sw-clears* (wrap 32 (+ *sw-clears* 1)))
    (return-from present-sw-clear nil))
  (let ((aspects (gs clear aspects)) (x0 (max 0 (gs clear x))) (y0 (max 0 (gs clear y)))
        (smask (gs clear stencil-mask)))
    (declare (type u8 aspects smask) (type s32 x0 y0))
    ;; Sync only the active clear target slot(s), leaving unrelated GPU-resident surfaces untouched
    (when (and (logbitp 0 aspects) (< (gs clear attachment) *sw-ncolor*))
      (present-sw-gpu-sync-slot (aref *sw-cslot* (gs clear attachment)) 0))
    (when (and (/= *sw-dslot* +sw-surfaces+) (logtest aspects 6))
      (present-sw-gpu-sync-slot *sw-dslot* 1))
    (let ((x1 (min (wrap 32 *sw-dwidth*) (+ x0 (gs clear width))))
          (y1 (min (+ (max 0 (gs pass y)) (gs pass height)) (+ y0 (gs clear height)))))
      (declare (type s32 x1 y1))
      (when (and (logbitp 0 aspects) (< (gs clear attachment) *sw-ncolor*))
        (let* ((tg (gs clear attachment)) (slot (aref *sw-cslot* tg)) (mask (gs clear write-mask))
               (v0 (sw-quantize (gs clear r) (aref *sw-cchan* (* 4 tg))))
               (v1 (sw-quantize (gs clear g) (aref *sw-cchan* (+ (* 4 tg) 1))))
               (v2 (sw-quantize (gs clear b) (aref *sw-cchan* (+ (* 4 tg) 2))))
               (v3 (sw-quantize (gs clear a) (aref *sw-cchan* (+ (* 4 tg) 3)))))
          (declare (type u8 tg slot mask) (type single-float v0 v1 v2 v3))
          (let ((cw (max 0 (- x1 x0))) (ch (max 0 (- y1 y0))))
            (declare (type s32 cw ch))
            (if (> (* cw ch) 16384)
                (dotimes (dy ch)
                  (declare (independent))
                  (let ((row (+ (aref *sw-sf-base* slot) (* 4 (* (wrap 32 (+ y0 dy)) *sw-dwidth*)))))
                    (declare (type u32 row))
                    (dotimes (i cw)
                      (let ((at (+ row (* 4 (+ (wrap 32 x0) i)))))
                        (declare (type u32 at))
                        (when (logbitp 0 mask) (setf (aref *sw-color* at) v0))
                        (when (logbitp 1 mask) (setf (aref *sw-color* (+ at 1)) v1))
                        (when (logbitp 2 mask) (setf (aref *sw-color* (+ at 2)) v2))
                        (when (logbitp 3 mask) (setf (aref *sw-color* (+ at 3)) v3))))))
                (dotimes (dy ch)
                  (let ((row (+ (aref *sw-sf-base* slot) (* 4 (* (wrap 32 (+ y0 dy)) *sw-dwidth*)))))
                    (declare (type u32 row))
                    (dotimes (i cw)
                      (let ((at (+ row (* 4 (+ (wrap 32 x0) i)))))
                        (declare (type u32 at))
                        (when (logbitp 0 mask) (setf (aref *sw-color* at) v0))
                        (when (logbitp 1 mask) (setf (aref *sw-color* (+ at 1)) v1))
                        (when (logbitp 2 mask) (setf (aref *sw-color* (+ at 2)) v2))
                        (when (logbitp 3 mask) (setf (aref *sw-color* (+ at 3)) v3))))))))))
      (when (and (/= *sw-dslot* +sw-surfaces+) (logtest aspects 6))
        (let ((q (sw-depth-word (gs clear depth))) (s (logand (gs clear stencil) #xFF)) (b (aref *sw-sf-base* *sw-dslot*)))
          (declare (type u32 q b) (type u8 s))
          (do ((y y0 (+ y 1))) ((>= y y1))
            (declare (type s32 y))
            (dotimes (i (max 0 (- x1 x0)))
              (let ((at (+ b (* (wrap 32 y) *sw-dwidth*) (wrap 32 x0) i)))
                (declare (type u32 at))
                (when (logbitp 1 aspects) (setf (aref *sw-depth* at) q))
                (when (and (logbitp 2 aspects) (/= smask 0))
                  (setf (aref *sw-stencil* at)
                        (if (= smask #xFF)
                            s
                            (logior (logand s smask) (logand (aref *sw-stencil* at) (lognot smask))))))))))))
    (setq *sw-clears* (wrap 32 (+ *sw-clears* 1))))
  (present-sw-gpu-cleared)
  nil)

(defun sw-take-state (gfx)
  "the fixed state of the draw, for the workers"
  (declare (type gfx gfx))
  (setq *sw-vx* (gs viewport 0 x) *sw-vy* (gs viewport 0 y) *sw-vw* (gs viewport 0 width) *sw-vh* (gs viewport 0 height)
        *sw-vn* (gs viewport 0 min-depth) *sw-vf* (gs viewport 0 max-depth)
        *sw-cull* (gs raster cull-mode) *sw-front-ccw* (if (= (gs raster front-face) (gfx-code front-face counter-clockwise)) 1 0)
        *sw-depth-test* (gs depth test) *sw-depth-write* (gs depth write) *sw-depth-cmp* (gs depth compare)
        *sw-stencil-test* (gs stencil test) *sw-alpha-test* (gs alpha-test enable) *sw-alpha-cmp* (gs alpha-test compare)
        *sw-alpha-ref* (gs alpha-test reference) *sw-logic* (gs logic-op enable) *sw-logic-op* (gs logic-op op)
        *sw-provoke-last* (if (= (gs raster provoking-vertex) (gfx-code provoking-vertex last-vertex)) 1 0)
        *sw-clip-z* (if (= (gs raster depth-clamp) 1) 0 (gs raster depth-clip)) *sw-z-neg* (gs raster depth-negative-one)
        *sw-point-size* (gs raster point-size) *sw-line-width* (gs raster line-width) *sw-stipple* (gs raster line-stipple)
        *sw-stipple-factor* (gs raster line-stipple-factor) *sw-stipple-pattern* (gs raster line-stipple-pattern)
        *sw-mode-front* (gs raster polygon-mode-front) *sw-mode-back* (gs raster polygon-mode-back))
  (setf (aref *sw-bconst* 0) (gs blend-constant r) (aref *sw-bconst* 1) (gs blend-constant g)
        (aref *sw-bconst* 2) (gs blend-constant b) (aref *sw-bconst* 3) (gs blend-constant a))
  (dotimes (f 2)
    (setf (aref *sw-sfail* f) (gs stencil-face f fail-op) (aref *sw-spass* f) (gs stencil-face f pass-op)
          (aref *sw-szfail* f) (gs stencil-face f depth-fail-op) (aref *sw-scmp* f) (gs stencil-face f compare)
          (aref *sw-sface* (* 3 f)) (gs stencil-face f compare-mask) (aref *sw-sface* (+ (* 3 f) 1)) (gs stencil-face f write-mask)
          (aref *sw-sface* (+ (* 3 f) 2)) (gs stencil-face f reference)))
  (when (= (gs depth-bias enable) 1) (sw-refuse +sw-r-depth-bias+))
  ;; the area drawn: the pass, the scissor
  (let ((px0 (max 0 (gs pass x))) (py0 (max 0 (gs pass y))))
    (declare (type s32 px0 py0))
    (setq *sw-rx0* (max px0 (gs scissor 0 x)) *sw-ry0* (max py0 (gs scissor 0 y))
          *sw-rx1* (min (+ px0 (gs pass width)) (+ (gs scissor 0 x) (gs scissor 0 width)))
          *sw-ry1* (min (+ py0 (gs pass height)) (+ (gs scissor 0 y) (gs scissor 0 height)))))
  (when (= (gs scissor count) 0)
    (setq *sw-rx0* (max 0 (gs pass x)) *sw-ry0* (max 0 (gs pass y))
          *sw-rx1* (+ (max 0 (gs pass x)) (gs pass width)) *sw-ry1* (+ (max 0 (gs pass y)) (gs pass height))))
  (sw-textures-take gfx)
  nil)

(declaim (notinline present-sw-read8 present-sw-read16 present-sw-read32))
(defun present-sw-read8 (ea)
  "read 1 byte from guest address EA (override for 64-bit GPU VA spaces)"
  (declare (type u64 ea))
  (mem-read 8 (wrap 32 ea)))
(defun present-sw-read16 (ea)
  "read 2 bytes from guest address EA (override for 64-bit GPU VA spaces)"
  (declare (type u64 ea))
  (mem-read 16 (wrap 32 ea)))
(defun present-sw-read32 (ea)
  "read 4 bytes from guest address EA (override for 64-bit GPU VA spaces)"
  (declare (type u64 ea))
  (mem-read 32 (wrap 32 ea)))

(defun sw-index-of (gfx i)
  "draw position I's vertex number: its index (an indexed draw) or FIRST + I, the vertex offset added"
  (declare (type gfx gfx) (type u32 i))
  (let ((k (+ (gs draw first) i)))
    (declare (type u32 k))
    (wrap 32 (+ (gs draw vertex-offset)
                (if (= (gs draw kind) (gfx-code draw-kind indexed))
                    (let ((ty (gs index type)))
                      ;; the guest's memory order (PRESENT-SW-READ* defaults to core's MEM-READ)
                      (cond ((= ty (gfx-code index-type uint16)) (present-sw-read16 (+ (gs index address) (* 2 k))))
                            ((= ty (gfx-code index-type uint8)) (present-sw-read8 (+ (gs index address) k)))
                            (t (present-sw-read32 (+ (gs index address) (* 4 k))))))
                    k)))))

(defun sw-restart-p (gfx i)
  (declare (type gfx gfx) (type u32 i))
  (and (= (gs primitive restart) 1) (= (gs draw kind) (gfx-code draw-kind indexed))
       (= (wrap 32 (- (aref *sw-index* i) (gs draw vertex-offset))) (gs primitive restart-index))))

(defun sw-assemble (gfx count)
  "the triangles of the draw's COUNT positions, by its topology, each clipped and set up"
  (declare (type gfx gfx) (type u32 count))
  (let ((top (gs primitive topology)) (s 0) (k 0))
    (declare (type u8 top) (type u32 s k))
    (cond ((= top (gfx-code topology triangle-list))
           (dotimes (i (floor count 3))
             (let ((a (* 3 i)))
               (sw-polygon a (+ a 1) (+ a 2) (if (= *sw-provoke-last* 1) (+ a 2) a) 7))))
          ((= top (gfx-code topology quad-list))
           (dotimes (i (floor count 4))
             (let ((a (* 4 i)))
               (sw-polygon a (+ a 1) (+ a 2) a 3)
               (sw-polygon a (+ a 2) (+ a 3) a 6))))
          ((or (= top (gfx-code topology triangle-strip)) (= top (gfx-code topology quad-strip)))
           ;; a run between restarts: triangle j of it (j odd: its first two swapped)
           (dotimes (i (+ count 1))
             (if (or (= i count) (sw-restart-p gfx i))
                 (progn
                   (dotimes (j (if (>= (- i s) 3) (- i s 2) 0))
                     (let ((a (+ s j)))
                       (if (= (logand j 1) 0)
                           (sw-polygon a (+ a 1) (+ a 2) (if (= *sw-provoke-last* 1) (+ a 2) a) 7)
                           (sw-polygon (+ a 1) a (+ a 2) (if (= *sw-provoke-last* 1) (+ a 2) a) 7))))
                   (setq s (+ i 1)))
                 (setq k (+ k 1)))))
          ((or (= top (gfx-code topology triangle-fan)) (= top (gfx-code topology polygon)))
           (dotimes (i (+ count 1))
             (if (or (= i count) (sw-restart-p gfx i))
                 (progn
                   (dotimes (j (if (>= (- i s) 3) (- i s 2) 0))
                     ;; the polygon's own edges: b c always, c a after the last piece, a b before the first
                     (sw-polygon (+ s j 1) (+ s j 2) s (if (= *sw-provoke-last* 1) (+ s j 2) (+ s j 1))
                                 (logior 1 (if (= j (- i s 3)) 2 0) (if (= j 0) 4 0))))
                   (setq s (+ i 1)))
                 (setq k (+ k 1)))))
          ((= top (gfx-code topology point-list))
           (dotimes (i count) (sw-point i)))
          ((= top (gfx-code topology line-list))
           (dotimes (i (floor count 2))
             (let ((a (* 2 i)))
               (sw-line a (+ a 1) (if (= *sw-provoke-last* 1) (+ a 1) a) 0))))
          ((or (= top (gfx-code topology line-strip)) (= top (gfx-code topology line-loop)))
           ;; a run between restarts, the loop's closed back to its first; the stipple counter over the run
           (let ((st 0))
             (declare (type u32 st))
             (dotimes (i (+ count 1))
               (if (or (= i count) (sw-restart-p gfx i))
                   (progn
                     (dotimes (j (if (>= (- i s) 2) (- i s 1) 0))
                       (let ((a (+ s j)))
                         (setq st (sw-line a (+ a 1) (if (= *sw-provoke-last* 1) (+ a 1) a) st))))
                     (when (and (= top (gfx-code topology line-loop)) (>= (- i s) 3))
                       (setq st (sw-line (- i 1) s (if (= *sw-provoke-last* 1) s (- i 1)) st)))
                     (setq s (+ i 1) st 0))
                   (setq k (+ k 1))))))
          (t (sw-refuse +sw-r-topology+))))
  nil)

;; the GPU host's draw of the triangles SW-ASSEMBLE made (the Adreno build's: a8raster.lisp), else the CPU's tiles
(declaim (notinline present-sw-gpu-draw))
(defun present-sw-gpu-draw-vp (gfx count)
  "solver-placed full GPU draw (vertex program + primitive assembly + rasterization + fragment program)
   -> 1 executed on GPU (skipping CPU vertex shading and sw-assemble), or 0 fall back to CPU vertex stage"
  (declare (type gfx gfx) (type u32 count) (ignorable gfx count))
  0)

(defun present-sw-gpu-draw (gfx)
  "the draw's assembled triangles drawn by the GPU host -> 1, or 0: the CPU's tiles draw them"
  (declare (type gfx gfx) (ignorable gfx))
  0)

(defun present-sw-draw (gfx)
  "the state's draw event, drawn -> 1, or 0 (skipped, its reason said)"
  (declare (type gfx gfx))
  (when (or (= (gs pass width) 0) (= (gs pass height) 0)
            (= (sw-targets gfx (sw-draw-uses-depth gfx)) 0))
    (setq *sw-skipped* (wrap 32 (+ *sw-skipped* 1)))
    (return-from present-sw-draw 0))
  (sw-take-state gfx)
  (when (or (> (abs *sw-vx*) 16384.0) (> (abs *sw-vy*) 16384.0) (> (abs *sw-vw*) 16384.0) (> (abs *sw-vh*) 16384.0))
    (sw-refuse +sw-r-viewport+)
    (setq *sw-skipped* (wrap 32 (+ *sw-skipped* 1)))
    (return-from present-sw-draw 0))
  (when (= (present-sw-program-begin gfx) 0)
    (sw-refuse +sw-r-programs+)
    (setq *sw-skipped* (wrap 32 (+ *sw-skipped* 1)))
    (return-from present-sw-draw 0))
  (when (> (gs draw instances) 1) (sw-refuse +sw-r-instances+))
  (let ((count (gs draw count)))
    (declare (type u32 count))
    ;; Solver-placed GPU vertex+fragment draw: executes VP, assembly, raster, and FP directly on GPU
    (when (and (> count 0) (< *sw-rx0* *sw-rx1*) (< *sw-ry0* *sw-ry1*)
               (= (present-sw-gpu-draw-vp gfx count) 1))
      (sw-notes-gather)
      (setq *sw-draws* (wrap 32 (+ *sw-draws* 1)))
      (return-from present-sw-draw 1))
    (when (> count 32768)
      (sw-refuse +sw-r-vertices+)
      (setq count 32768))
    ;; the vertices: each position once (serial for tiny draws to avoid worker-pool barrier overhead)
    (dotimes (i count) (setf (aref *sw-index* i) (sw-index-of gfx i)))
    (if (= (present-sw-vertex-lanes-p) 1)
        (let ((nb (floor (+ count 7) 8)))
          (declare (type u32 nb))
          (if (<= nb 8)
              (dotimes (b nb) (sw-shade-vertices gfx (* 8 b) (min 8 (- count (* 8 b)))))
              (dotimes (b nb)
                (declare (independent))
                (sw-shade-vertices gfx (* 8 b) (min 8 (- count (* 8 b)))))))
        (if (<= count 64)
            (dotimes (i count) (sw-shade-vertex gfx i))
            (dotimes (i count)
              (declare (independent))
              (sw-shade-vertex gfx i))))
    (setq *sw-nvert* count *sw-ntri* 0)
    (sw-assemble gfx count))
  ;; the pixels: the GPU host's, or the tiles of the area (serial for tiny <= 4-tile CPU draws)
  (when (and (> *sw-ntri* 0) (< *sw-rx0* *sw-rx1*) (< *sw-ry0* *sw-ry1*) (= (present-sw-gpu-draw gfx) 0))
    (dotimes (u 20)
      (when (= (aref *sw-tx-on* u) 1)
        (present-sw-write-back (aref *sw-tx-address* u))))
    (setq *sw-tiles-x* (ceiling (- *sw-rx1* *sw-rx0*) +sw-tile+))
    ;; Prepare CPU fragment lanes lazily on the main thread before parallel tile workers run
    (present-sw-quads-p)
    (dotimes (w 32) (setf (aref *sw-frags* w) 0))
    (let ((ntiles (* *sw-tiles-x* (ceiling (- *sw-ry1* *sw-ry0*) +sw-tile+))))
      (declare (type u32 ntiles))
      (if (<= ntiles 4)
          (dotimes (tile ntiles) (sw-tile tile 0))
          (dotimes (tile ntiles)
            (declare (independent))
            (sw-tile tile 0))))
    (dotimes (w 32) (setq *sw-frag-total* (+ *sw-frag-total* (aref *sw-frags* w)))))
  (sw-notes-gather)
  (setq *sw-draws* (wrap 32 (+ *sw-draws* 1)) *sw-tris* (wrap 32 (+ *sw-tris* *sw-ntri*)))
  1)

(defun present-sw-surface-pixel (address x y)
  "pixel X Y of the colour surface at guest ADDRESS as #xAABBGGRR (8 bits a channel), 0 for none"
  (declare (type u64 address) (type u32 x y))
  (dotimes (i +sw-surfaces+)
    (when (and (= (aref *sw-sf-used* i) 1) (= (aref *sw-sf-depth* i) 0) (= (aref *sw-sf-address* i) address)
               (< x (aref *sw-sf-width* i)) (< y (aref *sw-sf-height* i)))
      (present-sw-gpu-sync-slot i 0)
      (let ((at (+ (aref *sw-sf-base* i) (* 4 (+ (* y (aref *sw-sf-width* i)) x)))) (r 0))
        (declare (type u32 at r))
        (dotimes (c 4) (setq r (logior r (ash (sw-unorm-int (aref *sw-color* (+ at c)) 8) (* 8 c)))))
        (return-from present-sw-surface-pixel r))))
  0)

;; a pixel of the colour surface memory stored as its format's fields, over the guest's colour formats
(defmacro define-sw-store ()
  (let ((seen nil) (arms nil))
    (dolist (f *texfmts*)
      (when (and (member :color (tf-usage f)) (not (tf-host f)) (not (member (tf-code f) seen)))
        (let ((st (texfmt-store-form f (lambda (k) `(f32-bits (aref *sw-color* (+ at ,k))))
                                     (lambda (bits off v) `(mem-write ,bits (wrap 32 (+ ea ,off)) ,v)))))
          (when st
            (push (tf-code f) seen)
            (push `(,(tf-code f) ,st 1) arms)))))
    `(defun sw-store-pixel (code ea at)
       "the pixel at AT of the colour surface memory (4 floats) stored at guest EA as colour format CODE -> 1, or 0
        for a format with no store"
       (declare (type u32 code ea at))
       (case code ,@(reverse arms) (otherwise 0)))))
(define-sw-store)

;; a pixel of the depth+stencil surface memory stored as its format's fields, over the guest's depth formats
(defmacro define-sw-store-depth ()
  (let ((seen nil) (arms nil))
    (dolist (f *texfmts*)
      (when (and (member :depth (tf-usage f)) (not (tf-host f)) (not (member (tf-code f) seen))
                 (tf-words f) (texfmt-field f 'd))
        (let ((off 0) (words nil))
          (dolist (w (tf-words f))
            (let ((wb (first w)) (hi (first w)) (parts nil))
              (dolist (fl (rest w))
                (setq hi (- hi (second fl)))
                (let* ((nm (symbol-name (first fl)))
                       (bits (second fl))
                       (kind (symbol-name (third fl)))
                       (mask (1- (ash 1 bits)))
                       (form (cond
                               ((string= nm "D")
                                (cond ((and (string= kind "SFLOAT") (= bits 16))
                                       `(f16-bits (aref *sw-depth* at)))
                                      ((and (string= kind "UFLOAT") (= bits 24))
                                       `(logand (ash (aref *sw-depth* at) -8) ,mask))
                                      (t `(logand (aref *sw-depth* at) ,mask))))
                               ((string= nm "S") `(logand (aref *sw-stencil* at) ,mask))
                               (t 0))))
                  (push (if (eql form 0) 0 `(ash ,form ,hi)) parts)))
              (push `(mem-write ,wb (wrap 32 (+ ea ,off)) (logior 0 ,@(remove 0 parts))) words)
              (setq off (+ off (/ wb 8)))))
          (push (tf-code f) seen)
          (push `(,(tf-code f) ,@(nreverse words) 1) arms))))
    `(defun sw-store-depth-pixel (code ea at)
       "the depth+stencil pixel at AT stored at guest EA as depth format CODE -> 1, or 0 for none"
       (declare (type u32 code ea at))
       (case code ,@(reverse arms) (otherwise 0)))))
(define-sw-store-depth)

;; a pixel of guest memory loaded into depth+stencil surface memory, over the guest's depth formats
(defmacro define-sw-load-depth ()
  (let ((seen nil) (arms nil))
    (dolist (f *texfmts*)
      (when (and (member :depth (tf-usage f)) (not (tf-host f)) (not (member (tf-code f) seen))
                 (tf-words f) (texfmt-field f 'd))
        (let ((off 0) (forms nil) (has-s nil))
          (dolist (w (tf-words f))
            (let ((wb (first w)) (hi (first w)) (sets nil))
              (dolist (fl (rest w))
                (setq hi (- hi (second fl)))
                (let* ((nm (symbol-name (first fl)))
                       (bits (second fl))
                       (kind (symbol-name (third fl)))
                       (field `(ldb (byte ,bits ,hi) raw)))
                  (cond
                    ((string= nm "D")
                     (push `(setf (aref *sw-depth* at)
                                  ,(cond ((and (string= kind "SFLOAT") (= bits 16)) `(bits16-f32 ,field))
                                         ((and (string= kind "UFLOAT") (= bits 24)) `(ash ,field 8))
                                         (t field)))
                           sets))
                    ((string= nm "S")
                     (setq has-s t)
                     (push `(setf (aref *sw-stencil* at) (logand ,field #xFF)) sets)))))
              (when sets
                (push `(let ((raw (mem-read ,wb (wrap 32 (+ ea ,off)))))
                         (declare (type u32 raw))
                         ,@(nreverse sets))
                      forms))
              (setq off (+ off (/ wb 8)))))
          (unless has-s
            (push `(setf (aref *sw-stencil* at) 0) forms))
          (push (tf-code f) seen)
          (push `(,(tf-code f) ,@(nreverse forms) 1) arms))))
    `(defun sw-load-depth-pixel (code ea at)
       "the depth+stencil pixel at guest EA loaded into surface AT as depth format CODE -> 1, or 0 for none"
       (declare (type u32 code ea at))
       (case code ,@(reverse arms) (otherwise 0)))))
(define-sw-load-depth)

(defun sw-load-surface-from-guest (slot stride)
  "reload surface SLOT (colour or depth+stencil) from guest memory at STRIDE bytes per row"
  (declare (type u32 slot stride))
  (let* ((depth (aref *sw-sf-depth* slot))
         (fmt (aref *sw-sf-format* slot))
         (w (aref *sw-sf-width* slot))
         (h (aref *sw-sf-height* slot))
         (bytes (max 1 (texfmt-texel-bytes fmt)))
         (row-bytes (if (> stride 0) stride (* w bytes)))
         (base (aref *sw-sf-base* slot))
         (at0 (wrap 32 (aref *sw-sf-address* slot))))
    (declare (type u8 depth) (type u32 fmt w h bytes row-bytes base at0))
    (if (= depth 0)
        (if (<= (* w h) 4096)
            (dotimes (y h)
              (dotimes (x w)
                (let ((v (texfmt-texel fmt (wrap 32 (+ at0 (* y row-bytes) (* x bytes)))))
                      (p (+ base (* 4 (+ (* y w) x)))))
                  (declare (type (unsigned-byte 128) v) (type u32 p))
                  (setf (aref *sw-color* p)       (bits-f32 (vec4-ref v 0))
                        (aref *sw-color* (+ p 1)) (bits-f32 (vec4-ref v 1))
                        (aref *sw-color* (+ p 2)) (bits-f32 (vec4-ref v 2))
                        (aref *sw-color* (+ p 3)) (bits-f32 (vec4-ref v 3))))))
            (dotimes (y h)
              (declare (independent))
              (dotimes (x w)
                (let ((v (texfmt-texel fmt (wrap 32 (+ at0 (* y row-bytes) (* x bytes)))))
                      (p (+ base (* 4 (+ (* y w) x)))))
                  (declare (type (unsigned-byte 128) v) (type u32 p))
                  (setf (aref *sw-color* p)       (bits-f32 (vec4-ref v 0))
                        (aref *sw-color* (+ p 1)) (bits-f32 (vec4-ref v 1))
                        (aref *sw-color* (+ p 2)) (bits-f32 (vec4-ref v 2))
                        (aref *sw-color* (+ p 3)) (bits-f32 (vec4-ref v 3)))))))
        (if (<= (* w h) 4096)
            (dotimes (y h)
              (dotimes (x w)
                (sw-load-depth-pixel fmt (wrap 32 (+ at0 (* y row-bytes) (* x bytes))) (+ base (* y w) x))))
            (dotimes (y h)
              (declare (independent))
              (dotimes (x w)
                (sw-load-depth-pixel fmt (wrap 32 (+ at0 (* y row-bytes) (* x bytes))) (+ base (* y w) x)))))))
  nil)

(defun sw-write-back-slot (i)
  "write back dirty surface slot I (colour or depth) to guest memory at its pitch -> 1 written, 0 clean"
  (declare (type u32 i))
  (when (and (< i +sw-surfaces+) (= (aref *sw-sf-used* i) 1) (= (aref *sw-sf-dirty* i) 1))
    (let ((depth (aref *sw-sf-depth* i)))
      (declare (type u8 depth))
      (when (= depth 0)
        (present-sw-gpu-write-back (aref *sw-sf-address* i))
        (when (= (aref *sw-sf-dirty* i) 0)
          (setq *sw-written-back* (wrap 32 (+ *sw-written-back* 1)))
          (return-from sw-write-back-slot 1)))
      (let* ((fmt (aref *sw-sf-format* i)) (w (aref *sw-sf-width* i)) (h (aref *sw-sf-height* i))
             (bytes (texfmt-texel-bytes fmt)) (stride (if (= (aref *sw-sf-pitch* i) 0) (* w bytes) (aref *sw-sf-pitch* i)))
             (base (aref *sw-sf-base* i)) (at0 (wrap 32 (aref *sw-sf-address* i))))
        (declare (type u32 fmt w h bytes stride base at0))
        (present-sw-gpu-sync-slot i depth)
        (setf (aref *sw-sf-dirty* i) 0)
        (if (= depth 0)
            (if (<= (* w h) 4096)
                (dotimes (y h)
                  (dotimes (x w)
                    (sw-store-pixel fmt (wrap 32 (+ at0 (* y stride) (* x bytes))) (+ base (* 4 (+ (* y w) x))))))
                (dotimes (y h)
                  (declare (independent))
                  (dotimes (x w)
                    (sw-store-pixel fmt (wrap 32 (+ at0 (* y stride) (* x bytes))) (+ base (* 4 (+ (* y w) x)))))))
            (if (<= (* w h) 4096)
                (dotimes (y h)
                  (dotimes (x w)
                    (sw-store-depth-pixel fmt (wrap 32 (+ at0 (* y stride) (* x bytes))) (+ base (* y w) x))))
                (dotimes (y h)
                  (declare (independent))
                  (dotimes (x w)
                    (sw-store-depth-pixel fmt (wrap 32 (+ at0 (* y stride) (* x bytes))) (+ base (* y w) x))))))
        (setq *sw-written-back* (wrap 32 (+ *sw-written-back* 1)))
        (return-from sw-write-back-slot 1))))
  0)

(defun present-sw-write-back (address)
  "the colour or depth surface that holds guest ADDRESS, when drawn since it was last written back,
   stored into guest memory at its pitch -> 1, or 0 (no such surface, or nothing new)"
  (declare (type u64 address))
  (when (= (present-sw-gpu-write-back address) 1)
    (setq *sw-written-back* (wrap 32 (+ *sw-written-back* 1)))
    (return-from present-sw-write-back 1))
  (dotimes (i +sw-surfaces+)
    (when (and (= (aref *sw-sf-used* i) 1) (= (aref *sw-sf-dirty* i) 1)
               (>= address (aref *sw-sf-address* i))
               (< address (+ (aref *sw-sf-address* i)
                             (* (aref *sw-sf-height* i)
                                (if (= (aref *sw-sf-pitch* i) 0)
                                    (* (aref *sw-sf-width* i) (texfmt-texel-bytes (aref *sw-sf-format* i)))
                                    (aref *sw-sf-pitch* i))))))
      (return-from present-sw-write-back (sw-write-back-slot i))))
  0)

(defmacro maybe-touch-visible-sw ()
  (let ((sym (and (find-package :lib) (find-symbol "KIT-TOUCH-VISIBLE-P" :lib))))
    (if sym `(,sym) 0)))

(defun present-sw-flip (address width height)
  "the colour surface at guest ADDRESS shown, WIDTH x HEIGHT of it -> 1, or 0 when there is none"
  (declare (type u64 address) (type u32 width height))
  (when (= (present-sw-gpu-flip address width height) 1)
    (setq *sw-flips* (wrap 32 (+ *sw-flips* 1)))
    (return-from present-sw-flip 1))
  (dotimes (i +sw-surfaces+)
    (when (and (= (aref *sw-sf-used* i) 1) (= (aref *sw-sf-depth* i) 0) (= (aref *sw-sf-address* i) address))
      (present-sw-gpu-sync-slot i 0)
      (let ((w (min width (aref *sw-sf-width* i))) (h (min height (aref *sw-sf-height* i)))
            (sw (aref *sw-sf-width* i)) (base (aref *sw-sf-base* i)))
        (declare (type u32 w h sw base))
        (when (= (present-picture w h) 1)
          (dotimes (y h)
            (let ((row (+ base (* 4 (* y sw)))) (di (* y w)))
              (declare (type u32 row di))
              (dotimes (x w)
                (let ((at (+ row (* 4 x))))
                  (declare (type u32 at))
                  (present-picture-put
                   (+ di x)
                   (logior #xFF000000
                           (sw-unorm-int (aref *sw-color* at) 8)
                           (ash (sw-unorm-int (aref *sw-color* (+ at 1)) 8) 8)
                           (ash (sw-unorm-int (aref *sw-color* (+ at 2)) 8) 16)))))))
          (present-show)
          (setq *sw-flips* (wrap 32 (+ *sw-flips* 1)))
          (return-from present-sw-flip 1)))))
  0)

(defun present-sw-status ()
  "the rasterizer's counts, a line, and the named gaps met"
  (host-write-string "present: sw: draws ") (host-write-udec *sw-draws*)
  (host-write-string ", skipped ") (host-write-udec *sw-skipped*)
  (host-write-string ", clears ") (host-write-udec *sw-clears*)
  (host-write-string ", triangles ") (host-write-udec *sw-tris*)
  (host-write-string ", fragments ") (host-write-udec *sw-frag-total*)
  (host-write-string ", flips ") (host-write-udec *sw-flips*)
  (host-write-string ", written back ") (host-write-udec *sw-written-back*)
  (host-newline)
  (dotimes (i +sw-reason-count+)
    (when (> (aref *sw-reason-n* i) 0)
      (host-write-string "present: sw: ") (host-write-udec (aref *sw-reason-n* i)) (host-write-string " x ")
      (sw-reason-say i) (host-newline)))
  nil)
