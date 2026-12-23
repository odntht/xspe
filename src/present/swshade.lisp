;;;; swshade.lisp - the software rasterizer's programs: the hooks a machine's pair defines, each worker's shading machine, texture units sampled.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The SW host runs a machine's own programs on the CPU, on core's shading machine (SHADE,
;;;; src/core/shade.lisp): the same abstract programmable pipeline that the GPU hosts' translators
;;;; match (the RSX's VP-RUN and FP-RUN are its reference interpreters). Each worker of the
;;;; rasterizer's independent loops (docs/ctil.md) has its own SHADE and its own rows of inputs and
;;;; outputs, indexed by (PAR-WORKER) W. The machine's pair defines again:
;;;;
;;;;   (present-sw-program-begin gfx) -> 1, or 0 (the draw skipped): the draw's programs, their
;;;;       constants in every worker's SHADE; it sets *SW-VARYING-MASK* (bit k: varying k is read),
;;;;       *SW-VARYING-INTERP* (a shade-interp code each), *SW-FS-KILLS*, *SW-FS-WRITES-DEPTH*
;;;;   (present-sw-vertex gfx w v) vertex V (the vertex number, the vertex offset added) through the
;;;;       vertex program on (SW-SHADE W): position to (SW-VS-OUT W 0 c), varying k to (SW-VS-OUT W
;;;;       (+ k 1) c). SW-FETCH-ATTRS gives the enabled attributes of the abstract state
;;;;   (present-sw-fragment w) -> 1, or 0 (killed): the fragment program on (SW-SHADE W) from the
;;;;       interpolated (SW-FS-IN W k c), (SW-FS-X W) ... (SW-FS-FACING W); colour target t to
;;;;       (SW-FS-OUT W t c), a depth it writes by SW-FS-SET-DEPTH
;;;;
;;;; Textures: core's SHADE-SAMPLE (the hook every interpreter calls) is defined here over the draw's
;;;; texture units, a snapshot of the state's TEXTURE and SAMPLER groups taken when the draw begins
;;;; (SW-TEXTURES-TAKE), so a worker reads no state that changes. A texel is read through its
;;;; format (core's TEXFMT-TEXEL: its canonical value; a BC1, BC2 or BC3 block through core's
;;;; decoders, lib/texfmt/bc.lisp), at its place in the guest's layout:
;;;;
;;;;   (present-sw-texel-offset format layout width height pitch border level x y) -> the bytes from
;;;;       the texture's address to texel (or block) X Y of LEVEL, for a texture of the base level's
;;;;       WIDTH x HEIGHT; +SW-NO-OFFSET+ when the layout does not say (a level other than the base
;;;;       here: where levels lie is the guest's, so the machine's pair defines it again)
;;;;
;;;; The level of detail, the filters, the address modes and the component swizzle as [VKSPEC]
;;;; (docs/refs.md) says them: "Image Operations", "Level-of-Detail Operation", "Wrapping Operation"
;;;; and "Texel Filtering". The level of detail is the program's (an explicit level, gradients) or,
;;;; for the implicit one, 0 plus the biases: the quad's derivatives come with the compiled programs.
;;;;
;;;; Named gaps (counted by SW-REFUSE, said once): cube and 3D textures, the implicit level of
;;;; detail, formats with no canonical texel and no decoder here (BC4 to BC7, ASTC), the convolution
;;;; filter.

(in-package :present)

(defconstant +sw-varyings+ 16 "varyings between the stages, vec4s")
(defconstant +sw-targets+ 4 "colour targets a fragment writes")

;; the formats' canonical texels, over every format the build registered (the Vulkan host's format file
;; does this in a Vulkan build)
(define-texfmt-texel)

;;; ---- the named gaps: counted, said once ------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *sw-reasons*
    '((+sw-r-mips+ "a texture's levels other than the base: the base level sampled (a level's place is the guest's)")
      (+sw-r-dim+ "a cube or 3D texture: not sampled, (0 0 0 1)")
      (+sw-r-codec+ "a texture format with no canonical texel or decoder here (BC4 to BC7, ASTC): not sampled, (0 0 0 1)")
      (+sw-r-lod+ "an implicit level of detail: 0 plus the biases (no quad derivatives in the interpreters)")
      (+sw-r-topology+ "a topology with adjacency or patches: not drawn")
      (+sw-r-instances+ "instances after the first: not drawn yet")
      (+sw-r-target+ "a colour or depth target format the rasterizer does not store: the draw skipped")
      (+sw-r-programs+ "no programs from the machine's pair: the draw skipped")
      (+sw-r-vertices+ "more vertices or triangles than a draw holds (65536): the rest not drawn")
      (+sw-r-blend-op+ "a blend operation of the RSX's signed forms: drawn as add")
      (+sw-r-depth-bias+ "depth bias: not applied yet")
      (+sw-r-size+ "a target larger than the surface memory: the draw skipped")
      (+sw-r-viewport+ "a viewport beyond the 16384-pixel guard: the draw skipped")
      (+sw-r-layout+ "a texture layout other than linear and morton: not sampled, (0 0 0 1)")
      (+sw-r-texture-rect+ "a texture drawn over a rectangle with no vertices (DRAW_TEXTURE): not drawn"))))

(defmacro define-sw-reasons ()
  `(progn ,@(loop for (name) in *sw-reasons* for i from 0 collect `(defconstant ,name ,i))
          (defconstant +sw-reason-count+ ,(length *sw-reasons*))))
(define-sw-reasons)

(declaim (type (simple-array u32 (16)) *sw-reason-n*) (type (simple-array u8 (16)) *sw-reason-said*))
(defvar *sw-reason-n* (make-array 16 :element-type 'u32 :initial-element 0))
(defvar *sw-reason-said* (make-array 16 :element-type 'u8 :initial-element 0))

(defmacro sw-reason-say (i)
  `(case ,i ,@(loop for (nil text) in *sw-reasons* for k from 0 collect `(,k (host-write-string ,text)))
     (otherwise nil)))

(defun sw-refuse (i)
  "count reason I (serial code only: a worker counts in its own row, SW-NOTE)"
  (declare (type u8 i))
  (setf (aref *sw-reason-n* i) (wrap 32 (+ (aref *sw-reason-n* i) 1)))
  (when (= (aref *sw-reason-said* i) 0)
    (setf (aref *sw-reason-said* i) 1)
    (host-write-string "present: sw: ") (sw-reason-say i) (host-newline))
  nil)

;; a worker's notes: reason i of worker w, gathered by SW-NOTES-GATHER after the loop
(declaim (type (simple-array u8 (512)) *sw-notes*))
(defvar *sw-notes* (make-array 512 :element-type 'u8 :initial-element 0))
(defmacro sw-note (w i) `(setf (aref *sw-notes* (+ (* 16 ,w) ,i)) 1))

(defun sw-notes-gather ()
  (dotimes (w 32)
    (dotimes (i 16)
      (when (= (aref *sw-notes* (+ (* 16 w) i)) 1)
        (setf (aref *sw-notes* (+ (* 16 w) i)) 0)
        (sw-refuse i))))
  nil)

;;; ---- each worker's machine and rows ------------------------------------------------------------------

(declaim (type (simple-array shade (32)) *sw-shades*))
(defparameter *sw-shades* (let ((v (make-array 32))) (dotimes (i 32 v) (setf (aref v i) (make-shade)))))
(defmacro sw-shade (w) `(aref *sw-shades* ,w))

;; the vertex stage's outputs: slot 0 the clip position, slot k + 1 varying k
(declaim (type (simple-array single-float (2176)) *sw-vs*))
(defvar *sw-vs* (make-array 2176 :element-type 'single-float :initial-element 0.0))
(defmacro sw-vs-out (w slot c) `(aref *sw-vs* (+ (* 68 ,w) (* 4 ,slot) ,c)))

;; the fragment stage's inputs and outputs
(declaim (type (simple-array single-float (2048)) *sw-fsi*) (type (simple-array single-float (128)) *sw-fsp*)
         (type (simple-array single-float (512)) *sw-fso*) (type (simple-array single-float (32)) *sw-fsd*)
         (type (simple-array u8 (32)) *sw-fsf* *sw-fsdw*))
(defvar *sw-fsi* (make-array 2048 :element-type 'single-float :initial-element 0.0))
(defvar *sw-fsp* (make-array 128 :element-type 'single-float :initial-element 0.0))
(defvar *sw-fso* (make-array 512 :element-type 'single-float :initial-element 0.0))
(defvar *sw-fsd* (make-array 32 :element-type 'single-float :initial-element 0.0))
(defvar *sw-fsf* (make-array 32 :element-type 'u8 :initial-element 1))
(defvar *sw-fsdw* (make-array 32 :element-type 'u8 :initial-element 0))
(defmacro sw-fs-in (w k c) `(aref *sw-fsi* (+ (* 64 ,w) (* 4 ,k) ,c)))
(defmacro sw-fs-x (w) `(aref *sw-fsp* (* 4 ,w)))
(defmacro sw-fs-y (w) `(aref *sw-fsp* (+ (* 4 ,w) 1)))
(defmacro sw-fs-z (w) `(aref *sw-fsp* (+ (* 4 ,w) 2)))
(defmacro sw-fs-w (w) `(aref *sw-fsp* (+ (* 4 ,w) 3)))      ; 1/w at the fragment
(defmacro sw-fs-facing (w) `(aref *sw-fsf* ,w))
(defmacro sw-fs-out (w tg c) `(aref *sw-fso* (+ (* 16 ,w) (* 4 ,tg) ,c)))
(defmacro sw-fs-set-depth (w z) `(setf (aref *sw-fsd* ,w) ,z (aref *sw-fsdw* ,w) 1))

(declaim (type u32 *sw-varying-mask*) (type u1 *sw-fs-kills* *sw-fs-writes-depth* *sw-vp-pass-clip*)
         (type (simple-array u8 (16)) *sw-varying-interp*))
(defparameter *sw-varying-mask* 0)
(defparameter *sw-fs-kills* 1)
(defparameter *sw-fs-writes-depth* 1)
(defparameter *sw-vp-pass-clip* 0) ; 1 when x/y clip against the pass rather than viewport (RSX)
(defvar *sw-varying-interp* (make-array 16 :element-type 'u8 :initial-element 0))

;;; ---- the hooks: a machine's pair defines them again --------------------------------------------------

(declaim (notinline present-sw-program-begin present-sw-vertex present-sw-fragment))

(defun present-sw-program-begin (gfx)
  "the draw's programs -> 1, or 0 (the draw skipped). Here: none"
  (declare (type gfx gfx) (ignorable gfx))
  0)

(defun present-sw-vertex (gfx w v)
  "vertex V through the vertex program on worker W's machine. Here: nothing"
  (declare (type gfx gfx) (type u32 w v) (ignorable gfx w v))
  nil)

(defun present-sw-fragment (w)
  "the fragment program on worker W's machine -> 1 kept, 0 killed. Here: kept"
  (declare (type u32 w) (ignorable w))
  1)
;; shaded eight vertices at a time: a pair that runs its vertex program on eight lanes at once (a frame of
;; lanes: grvrun.lisp) defines these again; the rasterizer then gives a worker up to eight draw positions in
;; one call, each one's outputs (as SW-VS-OUT's: slot 0 the clip position, slot k + 1 varying k) to SW-VL-OUT
(declaim (type (simple-array single-float (17408)) *sw-vls*))
(defvar *sw-vls* (make-array 17408 :element-type 'single-float :initial-element 0.0))
(defmacro sw-vl-out (w l slot c) `(aref *sw-vls* (+ (* 544 ,w) (* 68 ,l) (* 4 ,slot) ,c)))

(declaim (notinline present-sw-vertex-lanes-p present-sw-vertex-lanes-mask present-sw-vertex-lanes))

(defun present-sw-vertex-lanes-p ()
  "1 when the draw's vertices are shaded eight at a time (PRESENT-SW-VERTEX-LANES). Here: no"
  0)

(defun present-sw-vertex-lanes-mask ()
  "16-bit active vertex input attribute mask of the current lane VP (default #xFFFF = all 16 attributes)"
  #xFFFF)

(defun present-sw-vertex-lanes (gfx w i n)
  "draw positions I .. I + N - 1 (N at most 8: lane l position I + l, its vertex *SW-INDEX*'s) through the
   vertex program on worker W's lanes, each lane's outputs to SW-VL-OUT. Here: nothing"
  (declare (type gfx gfx) (type u32 w i n) (ignorable gfx w i n))
  nil)

;; shaded in quads: a pair that runs its fragment program on eight lanes at once (two 2x2 quads, lanes 0..3 the
;; first: (x, y) (x+1, y) (x, y+1) (x+1, y+1)) defines these again; the rasterizer then gives each worker's
;; lanes their inputs here, helper lanes (not covered) too, so derivatives and implicit levels of detail are
;; the quad's ([VKSPEC] "Derivative Operations", "Helper Invocations")
(declaim (type (simple-array single-float (16384)) *sw-qi*) (type (simple-array single-float (1024)) *sw-qp*)
         (type (simple-array single-float (4096)) *sw-qo*) (type (simple-array single-float (256)) *sw-qd*)
         (type (simple-array u8 (256)) *sw-qf*))
(defvar *sw-qi* (make-array 16384 :element-type 'single-float :initial-element 0.0))
(defvar *sw-qp* (make-array 1024 :element-type 'single-float :initial-element 0.0))
(defvar *sw-qo* (make-array 4096 :element-type 'single-float :initial-element 0.0))
(defvar *sw-qd* (make-array 256 :element-type 'single-float :initial-element 0.0))
(defvar *sw-qf* (make-array 256 :element-type 'u8 :initial-element 1))
(defmacro sw-q-in (w l k c) `(aref *sw-qi* (+ (* 512 ,w) (* 64 ,l) (* 4 ,k) ,c)))
(defmacro sw-q-pos (w l c) `(aref *sw-qp* (+ (* 32 ,w) (* 4 ,l) ,c)))  ; x y z 1/w
(defmacro sw-q-facing (w l) `(aref *sw-qf* (+ (* 8 ,w) ,l)))
(defmacro sw-q-out (w l tg c) `(aref *sw-qo* (+ (* 128 ,w) (* 16 ,l) (* 4 ,tg) ,c)))
(defmacro sw-q-depth (w l) `(aref *sw-qd* (+ (* 8 ,w) ,l)))

(declaim (notinline present-sw-quads-p present-sw-quads))

(defun present-sw-quads-p ()
  "1 when the draw's fragments are shaded in quads (PRESENT-SW-QUADS). Here: no"
  0)

(defun present-sw-quads (w run covered)
  "worker W's eight lanes through the fragment program: the lanes of RUN run, those of COVERED write ->
   the killed lanes, and 256 when the program wrote depth (each lane's SW-Q-DEPTH). Here: none run"
  (declare (type u32 w run covered) (ignorable w run covered))
  0)

;;; ---- the pair's programs as grv graphs: a machine's pair defines these again ------------------------------
;; the host's code for them: the CPU's lanes (swlanes.lisp), the AMD GPU's kernels (am3d.lisp), the Adreno's
;; (a8raster.lisp); none by default, every draw on the pair's interpreter

(defconstant +grv-in-position+ 254 "a fragment input that is the window position (x y z 1/w), not a varying")
(defconstant +grv-in-facing+ 253 "a fragment input that is the facing: 1.0 on a front face, -1.0 on a back one")
(declaim (type u32 *grv-fp-position-w*))
(defparameter *grv-fp-position-w* 0
  "0, or the input a host gives the window position's w at while PRESENT-GRV-FP-GRAPH builds the graph: the
   reciprocal of that input, a varying the host interpolates with perspective (the Adreno's clip w, a8raster.lisp),
   where the host has no window position to give whole")

(declaim (notinline present-grv-vp-hash present-grv-vp-graph present-grv-vp-constants present-grv-vp-inputs
                    present-grv-vp-prepare-inputs present-grv-vp-inputs-fast
                    present-grv-vp-param present-grv-fp-hash present-grv-fp-graph present-grv-fp-constants
                    present-grv-fp-input present-grv-fp-writes-depth present-grv-fp-refusal
                    present-sw-programs-ready present-sw-gpu-draw-vp))

(defun present-grv-vp-hash ()
  "the draw's vertex program's identity, or 0 when there is none to compile. Here: none"
  0)

(defun present-grv-vp-graph ()
  "the draw's vertex program as a grv graph (GRV-RESET first) -> 1, or 0 refused. Here: refused"
  0)

(defun present-grv-vp-constants (banks)
  "the draw's vertex program's constants into BANKS' bank 0. Here: nothing"
  (declare (type (simple-array u32 (4096)) banks) (ignorable banks))
  nil)

(defun present-grv-vp-inputs (gfx sh v)
  "vertex V's inputs into SH, as the pair's interpreter takes them. Here: nothing"
  (declare (type gfx gfx) (type shade sh) (type u32 v) (ignorable gfx sh v))
  nil)

(defun present-grv-vp-prepare-inputs (gfx mask)
  "hoist draw-level vertex attribute fetch descriptors for active VP input MASK once per draw"
  (declare (type gfx gfx) (type u32 mask))
  (sw-prepare-attr-table gfx mask)
  nil)

(defun present-grv-vp-inputs-fast (gfx sh v)
  "vertex V's active inputs into SH using descriptors prepared by PRESENT-GRV-VP-PREPARE-INPUTS"
  (declare (type gfx gfx) (type shade sh) (type u32 v))
  (present-grv-vp-inputs gfx sh v))

(defun present-grv-vp-param ()
  "the vertex program's parameter word 0. Here: 0"
  0)

(defun present-grv-fp-hash ()
  "the draw's fragment program's identity, or 0 when there is none to compile. Here: none"
  0)

(defun present-grv-fp-graph ()
  "the draw's fragment program as a grv graph (GRV-RESET first) -> 1, or 0 refused. Here: refused"
  0)

(defun present-grv-fp-constants (banks)
  "the draw's fragment program's constants into BANKS' bank 1. Here: nothing"
  (declare (type (simple-array u32 (4096)) banks) (ignorable banks))
  nil)

(defun present-grv-fp-input (input back)
  "what the fragment program's input INPUT (0..15) reads on a front face (BACK 0) or a back one (BACK 1): the
   rasterizer's varying (0..15), +GRV-IN-POSITION+, +GRV-IN-FACING+, or 255 (none: 0). Here: none"
  (declare (type u32 input back) (ignorable input back))
  255)

(defun present-grv-fp-writes-depth ()
  "1 when the draw's fragment program writes depth (its output 16). Here: 0"
  0)

(defun present-grv-fp-refusal ()
  "the pair's words on why its fragment program had no graph (PRESENT-GRV-FP-GRAPH's 0), after the host's line
   and before its end. Here: none"
  nil)

(defun present-sw-programs-ready ()
  "the draw's programs are known (the pair calls it from PRESENT-SW-PROGRAM-BEGIN): the host's code for them where
   it has some (swlanes.lisp). Here: nothing"
  nil)

(declaim (type u32 *sw-va-n* *sw-va-mask* *sw-va-enabled*)
         (type (simple-array u8 (16)) *sw-va-attr* *sw-va-mod*)
         (type (simple-array u32 (16)) *sw-va-fmt* *sw-va-stride* *sw-va-freq*)
         (type (simple-array u64 (16)) *sw-va-addr*))
(defparameter *sw-va-n* 0 "number of enabled active vertex attributes hoisted for the current draw")
(defparameter *sw-va-mask* #xFFFF "active VP attribute bitmask hoisted for the current draw")
(defparameter *sw-va-enabled* 0 "bitmask of attributes in *SW-VA-MASK* that are enabled in GFX state")
(defvar *sw-va-attr* (make-array 16 :element-type 'u8 :initial-element 0))
(defvar *sw-va-mod* (make-array 16 :element-type 'u8 :initial-element 0))
(defvar *sw-va-fmt* (make-array 16 :element-type 'u32 :initial-element 0))
(defvar *sw-va-stride* (make-array 16 :element-type 'u32 :initial-element 0))
(defvar *sw-va-freq* (make-array 16 :element-type 'u32 :initial-element 0))
(defvar *sw-va-addr* (make-array 16 :element-type 'u64 :initial-element 0))

(defun sw-prepare-attr-table (gfx mask)
  "hoist draw-level vertex attribute descriptors for enabled attributes in MASK into *SW-VA-* arrays"
  (declare (type gfx gfx) (type u32 mask))
  (let ((n 0) (en 0))
    (declare (type u32 n en))
    (dotimes (i 16)
      (when (and (logbitp i mask) (= (gs vertex-attribute i enable) 1))
        (let ((b (gs vertex-attribute i binding)))
          (declare (type u8 b))
          (setf (aref *sw-va-attr* n) i
                (aref *sw-va-fmt* n) (gs vertex-attribute i format)
                (aref *sw-va-addr* n) (+ (gs vertex-buffer b address) (gs vertex-attribute i offset))
                (aref *sw-va-stride* n) (gs vertex-binding b stride)
                (aref *sw-va-freq* n) (gs vertex-buffer b frequency)
                (aref *sw-va-mod* n) (gs vertex-buffer b modulo))
          (setq n (+ n 1) en (logior en (ash 1 i))))))
    (setq *sw-va-n* n *sw-va-mask* mask *sw-va-enabled* en))
  nil)

(defun sw-fetch-attrs-table (sh v)
  "fetch only hoisted enabled active attributes of vertex V into SH (zero per-vertex GFX state lookups)"
  (declare (type shade sh) (type u32 v))
  (dotimes (k *sw-va-n*)
    (let* ((a (aref *sw-va-attr* k))
           (f (aref *sw-va-freq* k))
           (e (if (> f 1) (if (= (aref *sw-va-mod* k) 1) (mod v f) (floor v f)) v))
           (ea (wrap 32 (+ (aref *sw-va-addr* k) (* (aref *sw-va-stride* k) e))))
           (x (texfmt-texel (aref *sw-va-fmt* k) ea))
           (ab (* 4 a)))
      (declare (type u8 a) (type u32 f e ea ab) (type (unsigned-byte 128) x))
      (setf (aref (sh-in sh) (+ ab 0)) (ldb (byte 32 96) x)
            (aref (sh-in sh) (+ ab 1)) (ldb (byte 32 64) x)
            (aref (sh-in sh) (+ ab 2)) (ldb (byte 32 32) x)
            (aref (sh-in sh) (+ ab 3)) (ldb (byte 32 0) x))))
  nil)

(defun sw-fetch-attrs (gfx sh v)
  "the enabled vertex attributes of vertex V into SH's inputs: attribute i (its location) to input i, its
   format's canonical value (core's TEXFMT-TEXEL; components the format lacks 0 0 0 1); FREQUENCY and MODULO
   as the state says. A disabled attribute's input is left as it was"
  (declare (type gfx gfx) (type shade sh) (type u32 v))
  (dotimes (i 16)
    (when (= (gs vertex-attribute i enable) 1)
      (let* ((b (gs vertex-attribute i binding)) (stride (gs vertex-binding b stride))
             (f (gs vertex-buffer b frequency)) (e v))
        (declare (type u8 b) (type u32 stride f e))
        (when (> f 1)
          (setq e (if (= (gs vertex-buffer b modulo) 1) (mod v f) (floor v f))))
        (let ((x (texfmt-texel (gs vertex-attribute i format)
                               (wrap 32 (+ (gs vertex-buffer b address) (gs vertex-attribute i offset) (* stride e))))))
          (declare (type (unsigned-byte 128) x))
          (dotimes (k 4)
            (setf (aref (sh-in sh) (+ (* 4 i) k)) (ldb (byte 32 (* 32 (- 3 k))) x)))))))
  nil)

;;; ---- the texture units, taken when a draw begins ------------------------------------------------------

(defmacro define-sw-units (&rest specs)
  "an array of 20 for each (name type)"
  `(progn
     ,@(loop for (name type) in specs
             nconc `((declaim (type (simple-array ,type (20)) ,name))
                     (defvar ,name (make-array 20 :element-type ',type :initial-element ,(if (eq type 'single-float) 0.0 0)))))))

(define-sw-units
  (*sw-tx-on* u8) (*sw-tx-kind* u8) (*sw-tx-format* u32) (*sw-tx-address* u32) (*sw-tx-layout* u8)
  (*sw-tx-pitch* u32) (*sw-tx-width* u16) (*sw-tx-height* u16) (*sw-tx-depth* u16) (*sw-tx-levels* u8) (*sw-tx-swizzle* u16)
  (*sw-tx-control* u16) (*sw-tx-unnorm* u8) (*sw-tx-bytes* u8)
  (*sw-tx-addr-u* u8) (*sw-tx-addr-v* u8) (*sw-tx-addr-w* u8) (*sw-tx-min* u8) (*sw-tx-mag* u8)
  (*sw-tx-border* u32) (*sw-tx-codec* u8) (*sw-tx-edge* u8) (*sw-tx-mipmode* u8)
  (*sw-tx-hash* u64)
  (*sw-tx-lod-bias* single-float) (*sw-tx-min-lod* single-float) (*sw-tx-max-lod* single-float))

;; the block codecs sampled here (lib/texfmt/bc.lisp): 1 BC1, 2 BC2, 3 BC3
(defmacro sw-codec-of (code)
  "the codec of guest texture format CODE (from *TEXFMTS*): 1 BC1, 2 BC2, 3 BC3, else 0"
  `(case ,code
     ,@(let ((seen nil))
         (loop for f in *texfmts*
               for c = (and (not (tf-host f)) (member :texture (tf-usage f)) (tf-codec f))
               for k = (cond ((null c) nil) ((string= c "BC1_RGBA") 1) ((string= c "BC2") 2) ((string= c "BC3") 3))
               when (and k (not (member (tf-code f) seen)))
                 collect (progn (push (tf-code f) seen) `(,(tf-code f) ,k))))
     (otherwise 0)))

(defun sw-swizzle-code (s k)
  "component-swizzle S of output K as the channel it reads: 0..3, 4 zero, 5 one"
  (declare (type u8 s k))
  (cond ((= s (gfx-code component-swizzle zero)) 4)
        ((= s (gfx-code component-swizzle one)) 5)
        ((= s (gfx-code component-swizzle r)) 0)
        ((= s (gfx-code component-swizzle g)) 1)
        ((= s (gfx-code component-swizzle b)) 2)
        ((= s (gfx-code component-swizzle a)) 3)
        (t k)))

(defun sw-textures-take (gfx)
  "a snapshot of the state's texture units, for the workers"
  (declare (type gfx gfx))
  (dotimes (u 20)
    (let ((on (gs texture u enable)) (fmt (gs texture u format)))
      (declare (type u8 on) (type u32 fmt))
      (setf (aref *sw-tx-on* u) on (aref *sw-tx-kind* u) (gs texture u kind) (aref *sw-tx-format* u) fmt
            (aref *sw-tx-address* u) (wrap 32 (gs texture u address)) (aref *sw-tx-layout* u) (gs texture u layout)
            (aref *sw-tx-pitch* u) (gs texture u pitch) (aref *sw-tx-width* u) (gs texture u width)
            (aref *sw-tx-height* u) (gs texture u height) (aref *sw-tx-depth* u) (max 1 (gs texture u depth))
            (aref *sw-tx-levels* u) (gs texture u levels)
            (aref *sw-tx-control* u) (gs texture u control) (aref *sw-tx-unnorm* u) (gs texture u unnormalized)
            (aref *sw-tx-codec* u) (sw-codec-of fmt)
            (aref *sw-tx-bytes* u) (if (= on 1) (if (= (sw-codec-of fmt) 1) 8 (if (> (sw-codec-of fmt) 1) 16 (texfmt-texel-bytes fmt))) 0)
            (aref *sw-tx-edge* u) (gs texture u border) (aref *sw-tx-mipmode* u) (gs sampler u mipmap-mode)
            (aref *sw-tx-lod-bias* u) (gs sampler u lod-bias) (aref *sw-tx-min-lod* u) (gs sampler u min-lod)
            (aref *sw-tx-max-lod* u) (gs sampler u max-lod)
            (aref *sw-tx-addr-u* u) (gs sampler u address-u) (aref *sw-tx-addr-v* u) (gs sampler u address-v)
            (aref *sw-tx-addr-w* u) (gs sampler u address-w)
            (aref *sw-tx-min* u) (gs sampler u min-filter) (aref *sw-tx-mag* u) (gs sampler u mag-filter)
            (aref *sw-tx-swizzle* u)
            (logior (sw-swizzle-code (gs texture u swizzle-r) 0) (ash (sw-swizzle-code (gs texture u swizzle-g) 1) 3)
                    (ash (sw-swizzle-code (gs texture u swizzle-b) 2) 6) (ash (sw-swizzle-code (gs texture u swizzle-a) 3) 9))
            (aref *sw-tx-border* u)
            (logior (sw-unorm8 (gs sampler u border-r)) (ash (sw-unorm8 (gs sampler u border-g)) 8)
                    (ash (sw-unorm8 (gs sampler u border-b)) 16) (ash (sw-unorm8 (gs sampler u border-a)) 24)))))
  nil)

(defun sw-unorm8 (f)
  "F in [0, 1] as 8 bits, rounded to nearest"
  (declare (type single-float f))
  (if (not (> f 0.0)) 0 (if (>= f 1.0) 255 (floor (+ (* f 255.0) 0.5)))))

;;; ---- sampling ([VKSPEC] "Wrapping Operation", "Texel Filtering") -------------------------------------------------------------------

(defun sw-wrap (i n mode)
  "texel coordinate I of a level N texels wide, through address MODE -> 0..N-1, or N for the border"
  (declare (type s32 i) (type u32 n) (type u8 mode))
  (let ((m (max n 1)))
    (declare (type u32 m))
    (cond ((= mode (gfx-code address-mode repeat)) (mod i m))
          ((= mode (gfx-code address-mode mirrored-repeat))
           (let ((t2 (mod i (* 2 m))))
             (if (>= t2 m) (- (* 2 m) 1 t2) t2)))
          ((= mode (gfx-code address-mode clamp-to-border)) (if (or (< i 0) (>= i m)) m i))
          ((= mode (gfx-code address-mode mirror-once-clamp-to-border)) (min m (if (< i 0) (- -1 i) i)))
          ((or (= mode (gfx-code address-mode mirror-clamp-to-edge)) (= mode (gfx-code address-mode mirror-once-clamp)))
           (min (- m 1) (if (< i 0) (- -1 i) i)))
          (t (min (- m 1) (max 0 i))))))

;; the guest's layout: the base level here; a machine's pair defines it again with its levels' places
(defconstant +sw-no-offset+ #xFFFFFFFFFFFFFFFF)

(declaim (notinline present-sw-texel-offset present-sw-texel-offset-3d))
(defun present-sw-texel-offset (format layout width height pitch border level x y)
  "the bytes from the texture's address to texel X Y (a block's, for a block codec) of LEVEL of a texture whose
   base level is WIDTH x HEIGHT: the base level's linear rows (PITCH bytes apart, packed when 0) or Morton
   order; +SW-NO-OFFSET+ for another level"
  (declare (type u32 format width height pitch x y) (type u8 layout border level) (ignorable border))
  (if (/= level 0)
      +sw-no-offset+
      (let* ((codec (sw-codec-of format))
             (bytes (if (= codec 1) 8 (if (> codec 1) 16 (texfmt-texel-bytes format))))
             (side (if (= codec 0) 1 4))
             (bw (floor (+ width side -1) side)) (bh (floor (+ height side -1) side)))
        (declare (type u8 codec) (type u32 bytes side bw bh))
        (if (= layout (gfx-code texture-layout morton))
            (* bytes (texfmt-morton-2d (ldb (byte 16 0) x) (ldb (byte 16 0) y)
                                       (min 16 (integer-length (max 1 (- bw 1))))
                                       (min 16 (integer-length (max 1 (- bh 1))))))
            (+ (* y (if (= pitch 0) (* bw bytes) pitch)) (* x bytes))))))

(defun present-sw-texel-offset-3d (format layout width height depth pitch border level levels cube x y z face)
  "the bytes from the texture's address to block (X, Y, Z) of FACE at LEVEL for 2D, 3D (DEPTH > 1), or
   cubemap (CUBE = 1) textures; delegates to PRESENT-SW-TEXEL-OFFSET for plain 2D base/levels"
  (declare (type u32 format width height depth pitch x y z) (type u8 layout border level levels cube)
           (ignorable levels))
  (when (and (= cube 0) (<= depth 1) (= z 0) (= face 0))
    (return-from present-sw-texel-offset-3d
      (present-sw-texel-offset format layout width height pitch border level x y)))
  (if (/= level 0)
      +sw-no-offset+
      (let* ((codec (sw-codec-of format))
             (bytes (if (= codec 1) 8 (if (> codec 1) 16 (texfmt-texel-bytes format))))
             (side (if (= codec 0) 1 4))
             (bw (floor (+ width side -1) side)) (bh (floor (+ height side -1) side))
             (bd (max 1 depth))
             (row (if (and (= layout (gfx-code texture-layout linear)) (/= pitch 0)) pitch (* bw bytes)))
             (face-bytes (* row bh bd)))
        (declare (type u8 codec) (type u32 bytes side bw bh bd row face-bytes))
        (+ (* face face-bytes)
           (if (= layout (gfx-code texture-layout morton))
               (* bytes (texfmt-morton-3d (ldb (byte 16 0) x) (ldb (byte 16 0) y) (ldb (byte 16 0) z)
                                          (min 16 (integer-length (max 1 (- bw 1))))
                                          (min 16 (integer-length (max 1 (- bh 1))))
                                          (min 16 (integer-length (max 1 (- bd 1))))))
               (+ (* (+ (* z bh) y) row) (* x bytes)))))))

(defun sw-le32 (ea)
  "the little-endian word at guest address EA: a block of the BC codecs is little-endian ([KHDF13])"
  (declare (type u32 ea))
  (logior (mem-read 8 ea) (ash (mem-read 8 (wrap 32 (+ ea 1))) 8)
          (ash (mem-read 8 (wrap 32 (+ ea 2))) 16) (ash (mem-read 8 (wrap 32 (+ ea 3))) 24)))

(defun sw-rgba8 (c)
  "R | G << 8 | B << 16 | A << 24, unorm, as a vec4 (bits)"
  (declare (type u32 c))
  (vec4-bits (f32-bits (/ (float (ldb (byte 8 0) c) 1.0) 255.0)) (f32-bits (/ (float (ldb (byte 8 8) c) 1.0) 255.0))
             (f32-bits (/ (float (ldb (byte 8 16) c) 1.0) 255.0)) (f32-bits (/ (float (ldb (byte 8 24) c) 1.0) 255.0))))

(defun sw-texel-3d (u level lw lh ld x y z face)
  "unit U's texel (X, Y, Z) on FACE of LEVEL, LW x LH x LD texels (wrapped already; >= limit for border):
   its canonical value, swizzled"
  (declare (type u8 u level face) (type u32 lw lh ld x y z))
  (let ((v 0))
    (declare (type (unsigned-byte 128) v))
    (if (or (>= x lw) (>= y lh) (>= z ld))
        (setq v (sw-rgba8 (aref *sw-tx-border* u)))
        (let* ((codec (aref *sw-tx-codec* u)) (fmt (aref *sw-tx-format* u))
               (kind (aref *sw-tx-kind* u))
               (cube (if (or (= kind (gfx-code texture-kind cube)) (= kind (gfx-code texture-kind cube-shadow))) 1 0))
               (off (present-sw-texel-offset-3d fmt (aref *sw-tx-layout* u)
                                                (aref *sw-tx-width* u) (aref *sw-tx-height* u) (aref *sw-tx-depth* u)
                                                (aref *sw-tx-pitch* u) (aref *sw-tx-edge* u)
                                                level (max 1 (aref *sw-tx-levels* u)) cube
                                                (if (= codec 0) x (ash x -2)) (if (= codec 0) y (ash y -2)) z face))
               (ea (wrap 32 (+ (aref *sw-tx-address* u) (if (= off +sw-no-offset+) 0 off)))))
          (declare (type u8 codec kind cube) (type u32 fmt ea) (type u64 off))
          (setq v (cond ((= codec 0) (texfmt-texel fmt ea))
                        ((= codec 1) (sw-rgba8 (bc1-texel (sw-le32 ea) (sw-le32 (wrap 32 (+ ea 4))) (logand x 3) (logand y 3))))
                        ((= codec 2) (sw-rgba8 (bc2-texel-words (sw-le32 ea) (sw-le32 (wrap 32 (+ ea 4))) (sw-le32 (wrap 32 (+ ea 8)))
                                                                (sw-le32 (wrap 32 (+ ea 12))) (logand x 3) (logand y 3))))
                        (t (sw-rgba8 (bc3-texel-words (sw-le32 ea) (sw-le32 (wrap 32 (+ ea 4))) (sw-le32 (wrap 32 (+ ea 8)))
                                                      (sw-le32 (wrap 32 (+ ea 12))) (logand x 3) (logand y 3))))))))
    (let ((s (aref *sw-tx-swizzle* u)) (r 0))
      (declare (type u16 s) (type (unsigned-byte 128) r))
      (dotimes (k 4)
        (let ((c (ldb (byte 3 (* 3 k)) s)))
          (setq r (logior (ash r 32) (cond ((= c 4) 0) ((= c 5) #x3F800000) (t (ldb (byte 32 (* 32 (- 3 c))) v)))))))
      r)))

(defun sw-texel (u level lw lh x y)
  "unit U's 2D texel X Y of LEVEL, LW x LH texels: its canonical value, swizzled"
  (declare (type u8 u level) (type u32 lw lh x y))
  (sw-texel-3d u level lw lh 1 x y 0 0))


(defun sw-lerp4 (a b f)
  "a + (b - a) f on each component (bits)"
  (declare (type (unsigned-byte 128) a b) (type single-float f))
  (let ((r 0))
    (declare (type (unsigned-byte 128) r))
    (dotimes (k 4)
      (let ((x (bits-f32 (ldb (byte 32 (* 32 (- 3 k))) a))) (y (bits-f32 (ldb (byte 32 (* 32 (- 3 k))) b))))
        (declare (type single-float x y))
        (setq r (logior (ash r 32) (f32-bits (+ (* x (- 1.0 f)) (* y f)))))))
    r))

(defun sw-filtered-slice (u level x y z face ld mu mv filt)
  "unit U's LEVEL slice Z on FACE at X Y, in the level's texels, through filter FILT ([VKSPEC] \"Texel Filtering\")"
  (declare (type u8 u level face mu mv filt) (type single-float x y) (type u32 z ld))
  (let ((lw (max 1 (ash (aref *sw-tx-width* u) (- level)))) (lh (max 1 (ash (aref *sw-tx-height* u) (- level)))))
    (declare (type u32 lw lh))
    (if (= filt (gfx-code filter linear))
        (let* ((xs (- x 0.5)) (ys (- y 0.5)) (i0 (floor xs)) (j0 (floor ys))
               (fx (- xs (float i0 1.0))) (fy (- ys (float j0 1.0)))
               (xa (sw-wrap i0 lw mu)) (xb (sw-wrap (+ i0 1) lw mu))
               (ya (sw-wrap j0 lh mv)) (yb (sw-wrap (+ j0 1) lh mv)))
          (declare (type single-float xs ys fx fy) (type s32 i0 j0) (type u32 xa xb ya yb))
          (sw-lerp4 (sw-lerp4 (sw-texel-3d u level lw lh ld xa ya z face) (sw-texel-3d u level lw lh ld xb ya z face) fx)
                    (sw-lerp4 (sw-texel-3d u level lw lh ld xa yb z face) (sw-texel-3d u level lw lh ld xb yb z face) fx) fy))
        (sw-texel-3d u level lw lh ld (sw-wrap (floor x) lw mu) (sw-wrap (floor y) lh mv) z face))))

(defun sw-filtered (u level x y filt)
  "unit U's 2D LEVEL at X Y, in the level's texels, through filter FILT"
  (declare (type u8 u level filt) (type single-float x y))
  (sw-filtered-slice u level x y 0 0 1 (aref *sw-tx-addr-u* u) (aref *sw-tx-addr-v* u) filt))

(defun sw-at-level-3d (u level s tt r un filt kind)
  "unit U's LEVEL at (S, T, R), supporting 2D, cubemap ([VKSPEC] Table 15.1 face selection), and 3D volumes"
  (declare (type u8 u level filt un kind) (type single-float s tt r))
  (let ((lw (float (max 1 (ash (max 1 (aref *sw-tx-width* u)) (- level))) 1.0))
        (lh (float (max 1 (ash (max 1 (aref *sw-tx-height* u)) (- level))) 1.0)))
    (declare (type single-float lw lh))
    (cond
      ((or (= kind (gfx-code texture-kind cube)) (= kind (gfx-code texture-kind cube-shadow)))
       (let ((ax (if (< s 0.0) (- s) s))
             (ay (if (< tt 0.0) (- tt) tt))
             (az (if (< r 0.0) (- r) r))
             (face 0) (sc 0.0) (tc 0.0) (ma 0.0))
         (declare (type single-float ax ay az sc tc ma) (type u8 face))
         (cond ((and (>= ax ay) (>= ax az))
                (setq ma ax tc (- tt))
                (if (>= s 0.0) (setq face 0 sc (- r)) (setq face 1 sc r)))
               ((>= ay az)
                (setq ma ay sc s)
                (if (>= tt 0.0) (setq face 2 tc r) (setq face 3 tc (- r))))
               (t
                (setq ma az tc (- tt))
                (if (>= r 0.0) (setq face 4 sc s) (setq face 5 sc (- s)))))
         (let ((cu (if (> ma 0.0) (* 0.5 (+ (/ sc ma) 1.0)) 0.5))
               (cv (if (> ma 0.0) (* 0.5 (+ (/ tc ma) 1.0)) 0.5))
               (cl (gfx-code address-mode clamp-to-edge)))
           (declare (type single-float cu cv) (type u8 cl))
           (sw-filtered-slice u level (* cu lw) (* cv lh) 0 face 1 cl cl filt))))
      ((= kind (gfx-code texture-kind d3))
       (let* ((ld (max 1 (ash (max 1 (aref *sw-tx-depth* u)) (- level))))
              (x (if (= un 1) s (* s lw)))
              (y (if (= un 1) tt (* tt lh)))
              (z (if (= un 1) r (* r (float ld 1.0))))
              (mu (aref *sw-tx-addr-u* u)) (mv (aref *sw-tx-addr-v* u)) (mw (aref *sw-tx-addr-w* u)))
         (declare (type u32 ld) (type single-float x y z) (type u8 mu mv mw))
         (if (= filt (gfx-code filter linear))
             (let* ((zs (- z 0.5)) (k0 (floor zs)) (fz (- zs (float k0 1.0)))
                    (za (sw-wrap k0 ld mw)) (zb (sw-wrap (+ k0 1) ld mw)))
               (declare (type single-float zs fz) (type s32 k0) (type u32 za zb))
               (sw-lerp4 (sw-filtered-slice u level x y za 0 ld mu mv filt)
                         (sw-filtered-slice u level x y zb 0 ld mu mv filt) fz))
             (sw-filtered-slice u level x y (sw-wrap (floor z) ld mw) 0 ld mu mv filt))))
      (t
       (sw-filtered u level (if (= un 1) s (* s lw)) (if (= un 1) tt (* tt lh)) filt)))))

(defun sw-at-level (u level s tt un filt)
  "unit U's 2D LEVEL at S T, normalised (UN 0) or in the base level's texels, through filter FILT"
  (declare (type u8 u level filt un) (type single-float s tt))
  (sw-at-level-3d u level s tt 0.0 un filt (gfx-code texture-kind d2)))

(defun sw-gradient-lod (u dx dy)
  "log2 of the scale factor of unit U's base level from the gradients DX DY (vec4s, normalised coordinates)
   ([VKSPEC] \"Scale Factor Operation\": rho the larger of the two lengths)"
  (declare (type u8 u) (type vec4 dx dy))
  (let* ((w (float (max 1 (aref *sw-tx-width* u)) 1.0)) (h (float (max 1 (aref *sw-tx-height* u)) 1.0))
         (ax (* (bits-f32 (vec4-ref dx 0)) w)) (ay (* (bits-f32 (vec4-ref dx 1)) h))
         (bx (* (bits-f32 (vec4-ref dy 0)) w)) (by (* (bits-f32 (vec4-ref dy 1)) h))
         (rho2 (max (+ (* ax ax) (* ay ay)) (+ (* bx bx) (* by by)))))
    (declare (type single-float w h ax ay bx by rho2))
    ;; log2 rho = log2 (rho^2) / 2
    (if (> rho2 1.0e-30) (* 0.5 (log rho2 2)) -1000.0)))

(defun present-sw-sample-3d (u s tt r lod-kind lod dx dy)
  "unit U sampled at (S, T, R) (2D, cube, or 3D), the level of detail of LOD-KIND (a shade-lod code)
   and LOD (a float's bits) or the gradients DX DY -> a vec4 (bits)"
  (declare (type u8 u lod-kind) (type single-float s tt r) (type u32 lod) (type vec4 dx dy))
  (when (or (>= u 20) (= (aref *sw-tx-on* u) 0) (= (aref *sw-tx-bytes* u) 0))
    (sw-note (par-worker) +sw-r-codec+)
    (return-from present-sw-sample-3d (vec4-bits 0 0 0 #x3F800000)))
  (let ((layout (aref *sw-tx-layout* u))
        (kind (aref *sw-tx-kind* u)))
    (declare (type u8 layout kind))
    (unless (or (= layout (gfx-code texture-layout linear)) (= layout (gfx-code texture-layout morton)))
      (sw-note (par-worker) +sw-r-layout+)
      (return-from present-sw-sample-3d (vec4-bits 0 0 0 #x3F800000)))
    (unless (or (= kind (gfx-code texture-kind d2)) (= kind (gfx-code texture-kind d2-shadow))
                (= kind (gfx-code texture-kind cube)) (= kind (gfx-code texture-kind cube-shadow))
                (= kind (gfx-code texture-kind d3)))
      (sw-note (par-worker) +sw-r-dim+)
      (return-from present-sw-sample-3d (vec4-bits 0 0 0 #x3F800000)))
    (let* ((w (max 1 (aref *sw-tx-width* u))) (h (max 1 (aref *sw-tx-height* u)))
           (d (max 1 (aref *sw-tx-depth* u)))
           (cube (if (or (= kind (gfx-code texture-kind cube)) (= kind (gfx-code texture-kind cube-shadow))) 1 0))
           (un (if (and (= cube 0) (or (= (aref *sw-tx-unnorm* u) 1) (logbitp 12 (aref *sw-tx-control* u)))) 1 0))
           (q (if (or (= un 1) (= (aref *sw-tx-mipmode* u) (gfx-code mipmap-mode none))) 0 (- (max 1 (aref *sw-tx-levels* u)) 1)))
           (lam 0.0) (v 0))
      (declare (type u32 w h d q) (type u8 cube un) (type single-float lam) (type (unsigned-byte 128) v))
      (unless (and (< s 1.0e9) (> s -1.0e9) (< tt 1.0e9) (> tt -1.0e9) (< r 1.0e9) (> r -1.0e9))
        (setq s 0.0 tt 0.0 r 0.0))
      ;; the levels whose place the machine says
      (when (and (> q 0) (= (present-sw-texel-offset-3d (aref *sw-tx-format* u) layout w h d (aref *sw-tx-pitch* u)
                                                        (aref *sw-tx-edge* u) 1 (max 1 (aref *sw-tx-levels* u)) cube 0 0 0 0)
                            +sw-no-offset+))
        (sw-note (par-worker) +sw-r-mips+)
        (setq q 0))
      ;; [VKSPEC] "Level-of-Detail Operation": the base, the biases, the sampler's clamp
      (setq lam (cond ((= lod-kind (gfx-code shade-lod explicit)) (bits-f32 lod))
                      ((= lod-kind (gfx-code shade-lod gradient)) (sw-gradient-lod u dx dy))
                      (t (when (or (> q 0) (/= (aref *sw-tx-min* u) (aref *sw-tx-mag* u)))
                           (sw-note (par-worker) +sw-r-lod+))
                         (if (= lod-kind (gfx-code shade-lod bias)) (bits-f32 lod) 0.0))))
      (setq lam (min (aref *sw-tx-max-lod* u) (max (aref *sw-tx-min-lod* u) (+ lam (aref *sw-tx-lod-bias* u)))))
      (let* ((filt (if (> lam 0.0) (aref *sw-tx-min* u) (aref *sw-tx-mag* u)))
             (l (min (float q 1.0) (max 0.0 lam))))
        (declare (type u8 filt) (type single-float l))
        (setq v (cond ((= q 0) (sw-at-level-3d u 0 s tt r un filt kind))
                      ((= (aref *sw-tx-mipmode* u) (gfx-code mipmap-mode linear))
                       (let ((lv (floor l)))
                         (declare (type u32 lv))
                         (if (>= lv q)
                             (sw-at-level-3d u q s tt r un filt kind)
                             (sw-lerp4 (sw-at-level-3d u lv s tt r un filt kind)
                                       (sw-at-level-3d u (+ lv 1) s tt r un filt kind) (- l (float lv 1.0))))))
                      ;; nearest: d = ceil(lambda + 1/2) - 1, the base level for lambda <= 1/2
                      (t (sw-at-level-3d u (if (<= l 0.5) 0 (min q (- (ceiling (+ l 0.5)) 1))) s tt r un filt kind)))))
      (let ((ctl (aref *sw-tx-control* u)))
        (declare (type u16 ctl))
        (if (= (logand ctl #xF0F) 0)
            v
            ;; the unit's control ([gfx.lisp] TEXTURE CONTROL): sRGB to linear (bits 8..11), x * 2 - 1 (bits 0..3)
            (let ((out 0))
              (declare (type (unsigned-byte 128) out))
              (dotimes (k 4)
                (let ((c (ldb (byte 32 (* 32 (- 3 k))) v)))
                  (declare (type u32 c))
                  (when (logbitp (+ 8 k) ctl) (setq c (shade-srgb-decode c)))
                  (when (logbitp k ctl) (setq c (f32-bits (- (* 2.0 (bits-f32 c)) 1.0))))
                  (setq out (logior (ash out 32) c))))
              out))))))

(defun present-sw-sample (u s tt lod-kind lod dx dy)
  "unit U sampled at S T (2D convenience wrapper over PRESENT-SW-SAMPLE-3D)"
  (declare (type u8 u lod-kind) (type single-float s tt) (type u32 lod) (type vec4 dx dy))
  (present-sw-sample-3d u s tt 0.0 lod-kind lod dx dy))

(defun shade-sample (sh unit dim coords lod-kind lod dx dy flags)
  "core's hook over the draw's texture units: UNIT at COORDS' x, y, z (2D, cube, or 3D)"
  (declare (type shade sh) (type u8 unit dim lod-kind flags) (type vec4 coords dx dy) (type u32 lod)
           (ignorable sh dim))
  (let ((s (bits-f32 (vec4-ref coords 0))) (tt (bits-f32 (vec4-ref coords 1))) (r (bits-f32 (vec4-ref coords 2))))
    (declare (type single-float s tt r))
    (when (logtest flags +shade-sample-project+)
      (let ((q (bits-f32 (vec4-ref coords 3))))
        (declare (type single-float q))
        (unless (= q 0.0) (setq s (/ s q) tt (/ tt q) r (/ r q)))))
    (present-sw-sample-3d unit s tt r lod-kind lod dx dy)))

;;; ---- shared block-level BC1/BC2/BC3 & RGBA8 texture staging (all raw backends) -------------------

(declaim (type (simple-array u32 (262144)) *sw-tex-stage*))
(defvar *sw-tex-stage* (make-array 262144 :element-type 'u32 :initial-element 0)
  "shared 1 MiB (256Ki u32) staging buffer for chunked parallel BC1/BC2/BC3 and RGBA8 texture decode")

(defun sw-swiz-ch (v c)
  (declare (type u32 v c))
  (case c
    (0 (logand v #xFF))
    (1 (logand (ash v -8) #xFF))
    (2 (logand (ash v -16) #xFF))
    (3 (ash v -24))
    (4 0)
    (otherwise #xFF)))

(defun sw-swizzle-rgba8 (v swiz)
  "apply 12-bit texture swizzle SWIZ (0..3 channel, 4 zero, 5 one) to packed RGBA8 u32 V"
  (declare (type u32 v swiz))
  (logior (sw-swiz-ch v (ldb (byte 3 0) swiz))
          (ash (sw-swiz-ch v (ldb (byte 3 3) swiz)) 8)
          (ash (sw-swiz-ch v (ldb (byte 3 6) swiz)) 16)
          (ash (sw-swiz-ch v (ldb (byte 3 9) swiz)) 24)))

(defun sw-decode-bc-row (codec fmt layout w h ld pitch levels cube z fc addr swiz want-pitch bw by base-by)
  "decode one 4-row strip (block row BY, relative to chunk BASE-BY) of a BC1/BC2/BC3 slice into *SW-TEX-STAGE*"
  (declare (type u8 codec layout levels cube fc)
           (type u32 fmt w h ld pitch z swiz want-pitch bw by base-by)
           (type u64 addr))
  (let ((y0 (* by 4))
        (ly0 (* (- by base-by) 4)))
    (declare (type u32 y0 ly0))
    (dotimes (bx bw)
      (let* ((off (present-sw-texel-offset-3d fmt layout w h ld pitch 0 0 levels cube bx by z fc))
             (ea (wrap 32 (+ addr (if (= off +sw-no-offset+) 0 off))))
             (dst (+ (* ly0 want-pitch) (* bx 4))))
        (declare (type u64 off) (type u32 ea dst))
        (cond
          ((= codec 1)
           (bc1-decode-block (sw-le32 ea) (sw-le32 (wrap 32 (+ ea 4))) *sw-tex-stage* dst want-pitch))
          ((= codec 2)
           (bc2-decode-block (sw-le32 ea) (sw-le32 (wrap 32 (+ ea 4)))
                             (sw-le32 (wrap 32 (+ ea 8))) (sw-le32 (wrap 32 (+ ea 12)))
                             *sw-tex-stage* dst want-pitch))
          (t
           (bc3-decode-block (sw-le32 ea) (sw-le32 (wrap 32 (+ ea 4)))
                             (sw-le32 (wrap 32 (+ ea 8))) (sw-le32 (wrap 32 (+ ea 12)))
                             *sw-tex-stage* dst want-pitch)))))
    (unless (= swiz #x688)
      (let ((rows (min 4 (- h y0))))
        (declare (type u32 rows))
        (dotimes (ry rows)
          (let ((row (* (+ ly0 ry) want-pitch)))
            (declare (type u32 row))
            (dotimes (x w)
              (setf (aref *sw-tex-stage* (+ row x))
                    (sw-swizzle-rgba8 (aref *sw-tex-stage* (+ row x)) swiz))))))))
  nil)
