;;;; raster.lisp - the PS3's RSX events on the shared software rasterizer, present.lisp's place in a build that has it (the CPU's, the Adreno's and the AMD GPU's): the rasterizer draws them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The pair of the RSX with the software rasterizer (src/present/swraster.lisp): clears and draws
;;;; are the abstract state's (the RSX's methods set it, src/isa/rsx/nv4097.lisp), drawn by the
;;;; rasterizer; this pair gives it the programs, through swshade.lisp's hooks, run by the RSX's own
;;;; interpreters on each worker's shading machine:
;;;;   vertex     VP-RUN (src/isa/rsx/vp.lisp) from the program's start slot, the constants and the
;;;;              branch bits of the draw; an attribute that is not enabled reads its register
;;;;              (NV4097_SET_VERTEX_DATA4F_M, #x1C00); output o[0] the position, o[n] varying n - 1
;;;;   fragment   FP-RUN (src/isa/rsx/fp.lisp) at the program's address: inputs WPOS, COL0 (o1, or o3
;;;;              on a back face with two-sided colour), COL1 (o2, o4), FOGC (o5), TEX0..7 (o7..o14),
;;;;              TEX8 (o15), TEX9 (o6), SSA; colour targets from R0 R2 R3 R4 (H0 H4 H6 H8 without
;;;;              SET_SHADER_CONTROL #x40), depth from R1.z with #x0E: as src/isel/rsxspvt.lisp reads them
;;;; Flat shading (SET_SHADE_MODE) makes the colours flat; the other varyings are perspective-correct.
;;;; A flip shows the surface the rasterizer drew at the display buffer's address, or the buffer as the
;;;; guest memory holds it when nothing was drawn there (as presentgen.lisp shows it).

(defpackage :sys.ps3.present
  (:use :cl :core :lib :isa.rsx)
  (:export #:ps3-present-status #:ps3-present-summary #:ps3-present-forget-uploads #:ps3-trace-until))

(in-package :sys.ps3.present)

(declaim (type (simple-array u32 (2176)) *ps3sw-program*) (type (simple-array u32 (1872)) *ps3sw-constants*)
         (type (simple-array u32 (64)) *ps3sw-defaults*) (type u32 *ps3sw-branch-bits*)
         (type u32 *ps3sw-flips* *ps3sw-shown-guest* *ps3sw-gen* *ps3sw-fp* *ps3sw-control* *ps3sw-vp-start*
               *ps3sw-prog-serial* *ps3sw-const-serial* *ps3sw-vp-hash-serial* *ps3sw-vp-hash-start*)
         (type u64 *ps3sw-vp-hash-val*)
         (type u1 *ps3sw-two-side* *ps3sw-srgb-output*)
         (type (simple-array u32 (32)) *ps3sw-worker-gen*))
;; what the hooks read of the RSX, copied when a draw begins (the workers read these)
(defvar *ps3sw-program* (make-array 2176 :element-type 'u32 :initial-element 0))
(defvar *ps3sw-constants* (make-array 1872 :element-type 'u32 :initial-element 0))
(defvar *ps3sw-defaults* (make-array 64 :element-type 'u32 :initial-element 0))
(defparameter *ps3sw-branch-bits* 0)
;; a run of immediate vertices (SET_VERTEX_DATA*_M between SET_BEGIN_END): 64 words a vertex, every attribute
(declaim (type (simple-array u32 (65536)) *ps3sw-immediate*) (type u32 *ps3sw-imm-count*))
(defvar *ps3sw-immediate* (make-array 65536 :element-type 'u32 :initial-element 0))
(defparameter *ps3sw-imm-count* 0)
(defvar *ps3sw-flips* 0 "flips seen while the presenter is open")
(defvar *ps3sw-shown-guest* 0 "flips shown from guest memory: nothing drawn at the display buffer")
(defvar *ps3sw-gen* 1 "the draw's number: a worker whose machine has another copies the constants")
(defvar *ps3sw-worker-gen* (make-array 32 :element-type 'u32 :initial-element 0))
(defvar *ps3sw-fp* 0)
(defvar *ps3sw-control* 0)
(defvar *ps3sw-vp-start* 0)
(defvar *ps3sw-prog-serial* 0)
(defvar *ps3sw-const-serial* 0)
(defvar *ps3sw-vp-hash-serial* 0)
(defvar *ps3sw-vp-hash-start* 0)
(defvar *ps3sw-vp-hash-val* 0)
(defvar *ps3sw-two-side* 0)
(defvar *ps3sw-srgb-output* 0)

(defun ps3sw-fp-control ()
  "NV4097_SET_SHADER_CONTROL with bit 20 (#x100000) set when NV4097_SET_SHADER_PACKER encodes sRGB"
  (logior *ps3sw-control* (if (= *ps3sw-srgb-output* 1) #x100000 0)))

(defun ps3sw-take-rsx (rsx)
  "the RSX's programs, constants and attribute registers for the draw's hooks (skipping unchanged program/constant copies)"
  (declare (type rsx rsx))
  (let ((ps (rsx-prog-serial rsx))
        (cs (rsx-const-serial rsx)))
    (declare (type u32 ps cs))
    (unless (and (/= ps 0) (= ps *ps3sw-prog-serial*))
      (dotimes (k 2176) (setf (aref *ps3sw-program* k) (aref (rsx-program rsx) k)))
      (setq *ps3sw-prog-serial* ps))
    (unless (and (/= cs 0) (= cs *ps3sw-const-serial*))
      (dotimes (k 1872) (setf (aref *ps3sw-constants* k) (aref (rsx-constants rsx) k)))
      (setq *ps3sw-const-serial* cs)))
  (dotimes (k 64) (setf (aref *ps3sw-defaults* k) (aref (rsx-regs rsx) (+ (ash #x1C00 -2) k))))
  ;; attribute 3 (the colour) all 0 reads as (1 1 1 1), as the Vulkan pair's constant (src/isel/rsxvkvx.lisp)
  (when (= (logior (aref *ps3sw-defaults* 12) (aref *ps3sw-defaults* 13) (aref *ps3sw-defaults* 14)
                   (aref *ps3sw-defaults* 15)) 0)
    (dotimes (k 4) (setf (aref *ps3sw-defaults* (+ 12 k)) #x3F800000)))
  (setq *ps3sw-imm-count* (min 1024 (rsx-immediate-count rsx)))
  (dotimes (k (* 64 *ps3sw-imm-count*)) (setf (aref *ps3sw-immediate* k) (aref (rsx-immediate rsx) k)))
  (setq *ps3sw-branch-bits* (mreg NV4097_SET_TRANSFORM_BRANCH_BITS)
        *ps3sw-control* (mreg NV4097_SET_SHADER_CONTROL)
        *ps3sw-two-side* (if (= (mreg NV4097_SET_TWO_SIDE_LIGHT_EN) 0) 0 1)
        *ps3sw-srgb-output* (rsx-srgb-output-p rsx))
  nil)

(defun present:present-sw-program-begin (gfx)
  "the draw's programs: the VP's start, the FP's address and control; which varyings and how"
  (declare (type gfx gfx))
  (progn
    (setq *ps3sw-gen* (wrap 32 (+ *ps3sw-gen* 1))
          *ps3sw-vp-start* (ldb (byte 16 0) (gs program (gfx-code shade-stage vertex) identity))
          *ps3sw-fp* (wrap 32 (gs program (gfx-code shade-stage fragment) identity)))
    (when (= *ps3sw-fp* 0) (return-from present:present-sw-program-begin 0))
    ;; o1..o15 as varyings 0..14; the colours (o1..o4) flat with flat shading
    (setq present:*sw-varying-mask* #x7FFF
          present:*sw-fs-kills* 1
          present:*sw-fs-writes-depth* (if (logtest *ps3sw-control* #x0E) 1 0))
    (let ((flat (= (gs raster shade-model) (gfx-code shade-model flat))))
      (dotimes (k 16)
        (setf (aref present:*sw-varying-interp* k)
              (if (and flat (< k 4)) (gfx-code shade-interp flat) (gfx-code shade-interp smooth)))))
    ;; the host's code for the programs, where it makes some (src/present/swlanes.lisp, the hooks rastergrv.lisp)
    (present::present-sw-programs-ready))
  1)

(defconstant +ps3sw-vp-limit+ 4096 "VP-RUN's limit of instructions a vertex (the compiled path's too)")

(declaim (type u32 *ps3sw-va-def-n*)
         (type (simple-array u8 (16)) *ps3sw-va-def-attr*))
(defparameter *ps3sw-va-def-n* 0)
(defvar *ps3sw-va-def-attr* (make-array 16 :element-type 'u8 :initial-element 0))

(defun ps3sw-prepare-vp-inputs (gfx mask)
  "hoist enabled and default active VP attributes once per draw for MASK"
  (declare (type gfx gfx) (type u32 mask))
  (present::sw-prepare-attr-table gfx mask)
  (let ((nd 0) (en present::*sw-va-enabled*))
    (declare (type u32 nd en))
    (when (= *ps3sw-imm-count* 0)
      (dotimes (i 16)
        (when (and (logbitp i mask) (not (logbitp i en)))
          (setf (aref *ps3sw-va-def-attr* nd) i)
          (setq nd (+ nd 1)))))
    (setq *ps3sw-va-def-n* nd))
  nil)

(defun ps3sw-vertex-inputs-fast (gfx sh v)
  "fetch only active VP inputs of vertex V into SH using descriptors hoisted by PS3SW-PREPARE-VP-INPUTS"
  (declare (type gfx gfx) (type shade sh) (type u32 v) (ignorable gfx))
  (if (> *ps3sw-imm-count* 0)
      (let ((base (* 64 (min v 1023)))
            (mask present::*sw-va-mask*))
        (declare (type u32 base mask))
        (dotimes (i 16)
          (when (logbitp i mask)
            (let ((ab (* 4 i)))
              (declare (type u32 ab))
              (setf (aref (sh-in sh) (+ ab 0)) (aref *ps3sw-immediate* (+ base ab 0))
                    (aref (sh-in sh) (+ ab 1)) (aref *ps3sw-immediate* (+ base ab 1))
                    (aref (sh-in sh) (+ ab 2)) (aref *ps3sw-immediate* (+ base ab 2))
                    (aref (sh-in sh) (+ ab 3)) (aref *ps3sw-immediate* (+ base ab 3)))))))
      (progn
        (dotimes (d *ps3sw-va-def-n*)
          (let ((ab (* 4 (aref *ps3sw-va-def-attr* d))))
            (declare (type u32 ab))
            (setf (aref (sh-in sh) (+ ab 0)) (aref *ps3sw-defaults* (+ ab 0))
                  (aref (sh-in sh) (+ ab 1)) (aref *ps3sw-defaults* (+ ab 1))
                  (aref (sh-in sh) (+ ab 2)) (aref *ps3sw-defaults* (+ ab 2))
                  (aref (sh-in sh) (+ ab 3)) (aref *ps3sw-defaults* (+ ab 3)))))
        (present::sw-fetch-attrs-table sh v)))
  nil)

(defun ps3sw-vertex-inputs (gfx sh v)
  "vertex V's inputs 0..15 into SH: an immediate draw's run, else each enabled attribute fetched and each
   other one its register"
  (declare (type gfx gfx) (type shade sh) (type u32 v))
  (if (> *ps3sw-imm-count* 0)
      ;; an immediate draw: vertex V of the run, every attribute
      (dotimes (k 64) (setf (aref (sh-in sh) k) (aref *ps3sw-immediate* (+ (* 64 (min v 1023)) k))))
      (progn
        (dotimes (i 16)
          (unless (= (gs vertex-attribute i enable) 1)
            (dotimes (k 4) (setf (aref (sh-in sh) (+ (* 4 i) k)) (aref *ps3sw-defaults* (+ (* 4 i) k))))))
        (present::sw-fetch-attrs gfx sh v)))
  nil)

(defun present:present-sw-vertex (gfx w v)
  "vertex V through the vertex program on worker W's machine"
  (declare (type gfx gfx) (type u32 w v))
  (let ((sh (present:sw-shade w)))
    ;; the draw's constants; c[468..511] 0 (FP-RUN keeps a fragment program's constants in the machine's
    ;; slots: an indexed read past c[467] would see a fragment's)
    (unless (= (aref *ps3sw-worker-gen* w) *ps3sw-gen*)
      (setf (aref *ps3sw-worker-gen* w) *ps3sw-gen*)
      (dotimes (k 1872) (setf (aref (sh-const sh) k) (aref *ps3sw-constants* k)))
      (dotimes (k 176) (setf (aref (sh-const sh) (+ 1872 k)) 0)))
    (shade-reset sh)
    (ps3sw-vertex-inputs-fast gfx sh v)
    (setf (sh-branch-bits sh) *ps3sw-branch-bits*)
    (vp-run sh *ps3sw-program* *ps3sw-vp-start* +ps3sw-vp-limit+)
    (dotimes (slot 16)
      (dotimes (c 4)
        (setf (present:sw-vs-out w slot c) (bits-f32 (aref (sh-out sh) (+ (* 4 slot) c)))))))
  nil)

;; the fragment program's input attributes from the rasterizer's varyings, one table for every path that runs the
;; program (FP-RUN here, the CPU's lanes, the AMD GPU and the Adreno through rastergrv.lisp): attribute ATTR's varying,
;; BACK 1 on a back face of a two-sided draw (COL0 and COL1 then varyings 2 and 3); 255 for an attribute the
;; rasterizer does not interpolate (0 the window position, 14 the facing: each path gives those itself)
(defun ps3sw-attr-varying (attr back)
  (declare (type u32 attr back))
  (case attr
    (1 (if (= back 1) 2 0)) (2 (if (= back 1) 3 1)) (3 4) (4 6) (5 7) (6 8) (7 9) (8 10) (9 11) (10 12) (11 13) (12 14)
    (13 5) (otherwise 255)))

(defmacro ps3sw-in-from (w sh attr varying)
  `(dotimes (c 4)
     (setf (aref (sh-in ,sh) (+ (* 4 ,attr) c)) (f32-bits (present:sw-fs-in ,w ,varying c)))))

(defun ps3sw-half (sh word half)
  "half HALF (0 low) of temporary word WORD as a float"
  (declare (type shade sh) (type u32 word) (type u1 half))
  (bits-f32 (bits16-f32 (ldb (byte 16 (* 16 half)) (aref (sh-temp sh) word)))))

(defun present:present-sw-fragment (w)
  "the fragment program on worker W's machine -> 1, or 0 when it killed the fragment"
  (declare (type u32 w))
  (let ((sh (present:sw-shade w)) (back (if (= (present:sw-fs-facing w) 1) 0 1)))
    (declare (type u1 back))
    (shade-reset sh)
    (setf (aref (sh-in sh) 0) (f32-bits (present:sw-fs-x w)) (aref (sh-in sh) 1) (f32-bits (present:sw-fs-y w))
          (aref (sh-in sh) 2) (f32-bits (present:sw-fs-z w)) (aref (sh-in sh) 3) (f32-bits (present:sw-fs-w w)))
    (let ((b (if (and (= *ps3sw-two-side* 1) (= back 1)) 1 0)))
      (declare (type u32 b))
      (loop for a from 1 to 13 do (ps3sw-in-from w sh a (ps3sw-attr-varying a b))))
    (let ((f (if (= back 1) #xBF800000 #x3F800000)))
      (dotimes (c 4) (setf (aref (sh-in sh) (+ 56 c)) f)))
    ;; 65536 steps: the interpreter's own guard against a program that does not end. The compiled path
    ;; (rastergrv.lisp) has none: its loops run their counts (docs/shade.md, "Translation to grv")
    (fp-run sh *ps3sw-fp* 65536)
    (when (= (sh-killed sh) 1)
      (return-from present:present-sw-fragment 0))
    (dotimes (tg 4)
      (let ((r (if (= tg 0) 0 (+ tg 1))))
        (declare (type u8 r))
        (if (logtest *ps3sw-control* #x40)
            (dotimes (c 4)
              (setf (present:sw-fs-out w tg c) (bits-f32 (aref (sh-temp sh) (+ (* 4 r) c)))))
            ;; H(2r): R r's x and y words, x the low half of R.x
            (dotimes (c 4)
              (let ((v (ps3sw-half sh (+ (* 4 r) (ash c -1)) (logand c 1))))
                (setf (present:sw-fs-out w tg c)
                      (if (and (= *ps3sw-srgb-output* 1) (< c 3))
                          (bits-f32 (shade-srgb-encode (f32-bits v)))
                          v)))))))
    (when (logtest *ps3sw-control* #x0E)
      (present:sw-fs-set-depth w (bits-f32 (aref (sh-temp sh) 6)))))
  1)

;; where a texel lies: the RSX's levels and cube faces one after another, each in its layout (src/isa/rsx/texture.lisp)
(defun present:present-sw-texel-offset (format layout width height pitch border level x y)
  (declare (type u32 format width height pitch x y) (type u8 layout border level))
  (+ (rsx-texture-level-offset format layout width height 1 pitch border level)
     (rsx-texel-offset format layout width height 1 pitch border level x y 0)))

(defun present:present-sw-texel-offset-3d (format layout width height depth pitch border level levels cube x y z face)
  (declare (type u32 format width height depth pitch x y z) (type u8 layout border level levels cube))
  (let ((d (max 1 depth)))
    (declare (type u32 d))
    (+ (if (and (= cube 1) (> face 0))
           (* face (rsx-texture-face-bytes format layout width height d pitch border (max 1 levels)))
           0)
       (rsx-texture-level-offset format layout width height d pitch border level)
       (rsx-texel-offset format layout width height d pitch border level x y z))))

(defun ps3sw-show-guest (rsx)
  "the display buffer of the last flip as the guest memory holds it (bytes A R G B)"
  (declare (type rsx rsx))
  (let* ((b (ldb (byte 3 0) (rsx-flip-buffer rsx)))
         (w (aref (rsx-display-width rsx) b)) (h (aref (rsx-display-height rsx) b))
         (pitch (aref (rsx-display-pitch rsx) b))
         (base (wrap 32 (+ (rsx-local-base rsx) (aref (rsx-display-offset rsx) b)))))
    (declare (type u32 b w h pitch base))
    (when (or (= w 0) (= h 0) (>= b (max 1 (rsx-display-count rsx))))
      (return-from ps3sw-show-guest nil))
    (when (= pitch 0) (setq pitch (* 4 w)))
    (when (= (present:present-sw-gpu-show-guest base w h pitch) 1)
      (setq *ps3sw-shown-guest* (wrap 32 (+ *ps3sw-shown-guest* 1)))
      (return-from ps3sw-show-guest nil))
    (when (= (present:present-picture w h) 1)
      (dotimes (y h)
        (let ((row (wrap 32 (+ base (* y pitch)))) (i (* y w)))
          (declare (type u32 row i))
          (dotimes (x w)
            (let ((v (mem-read 32 (wrap 32 (+ row (* x 4))))))
              (declare (type u32 v))
              (present:present-picture-put (+ i x)
                                           (logior #xFF000000 (ash (ldb (byte 8 0) v) 16)
                                                   (ash (ldb (byte 8 8) v) 8) (ldb (byte 8 16) v)))))))
      (present:present-show)
      (setq *ps3sw-shown-guest* (wrap 32 (+ *ps3sw-shown-guest* 1)))))
  nil)

(defun rsx-event (rsx kind)
  "the RSX's events while the presenter is open: clears and draws to the rasterizer, a flip shown"
  (declare (type rsx rsx) (type u8 kind))
  (when (= (present:pr-open present:*present*) 1)
    (let ((gfx (rsx-gfx rsx)))
      (cond ((= kind +rsx-event-clear+) (present:present-sw-clear gfx))
            ((= kind +rsx-event-draw+)
             (ps3sw-take-rsx rsx)
             (let* ((before present::*sw-frag-total*) (drawn (present:present-sw-draw gfx)))
               (declare (type u8 drawn) (type u64 before))
               (when (< (rsx-flips rsx) *ps3sw-trace-until*)
                 (ps3sw-trace rsx drawn (- present::*sw-frag-total* before)))))
            ((= kind +rsx-event-flip+)
             (setq *ps3sw-flips* (wrap 32 (+ *ps3sw-flips* 1)))
             (if (= (present:present-sw-flip (gs flip address) (gs flip width) (gs flip height)) 0)
                 (ps3sw-show-guest rsx)
                 (ps3sw-write-back-display rsx)))
            ;; the CPU or a transfer is to read the colour target (or the surface at the sync address)
            ((= kind +rsx-event-sync+)
             (let ((req (rsx-sync-addr rsx)))
               (declare (type u32 req))
               (present:present-sw-write-back (if (/= req 0) req (gs attachment 0 address))))))))
  nil)

(defun ps3sw-write-back-display (rsx)
  "the display buffer just shown written back to guest memory, at its pitch, so the CPU sees what the RSX drew"
  (declare (type rsx rsx))
  (let* ((b (ldb (byte 3 0) (rsx-flip-buffer rsx)))
         (base (wrap 32 (+ (rsx-local-base rsx) (aref (rsx-display-offset rsx) b)))))
    (declare (type u32 b base))
    (when (= (present:present-sw-write-back base) 1)
      (rsx-display-wrote rsx base (* (aref (rsx-display-pitch rsx) b) (aref (rsx-display-height rsx) b)))))
  nil)

(defun ps3-present-summary ()
  "the presenter's line of the run's summary: none, no render target has an image of its own here"
  nil)

(defun ps3-present-status ()
  "the presenter's part of the control mode's status line"
  (say-on 0 " sw flips " (udec *ps3sw-flips*) " from guest memory " (udec *ps3sw-shown-guest*)))

(defun present:present-pair-summary ()
  "the pair's counts, when the presenter closes"
  (host-write-string "present: RSX on the CPU: flips ") (host-write-udec *ps3sw-flips*)
  (host-write-string ", shown from guest memory ") (host-write-udec *ps3sw-shown-guest*)
  (host-newline)
  (present::present-sw-gpu-summary))

(defun ps3-present-forget-uploads ()
  "a state was loaded: the rasterizer keeps no copy of guest memory"
  (setq *ps3sw-prog-serial* 0 *ps3sw-const-serial* 0 *ps3sw-vp-hash-serial* 0)
  nil)

(declaim (type u32 *ps3sw-trace-until*))
(defparameter *ps3sw-trace-until* 0)

(defun ps3sw-f (x)
  "X in thousandths, rounded down"
  (declare (type single-float x))
  (host-write-string " ")
  (host-write-dec (if (and (< x 1.0e6) (> x -1.0e6)) (floor (* 1000.0 x)) -999999999)))

(defun ps3sw-trace (rsx drawn frags)
  "a line for a draw: frame, serial, topology, count, kind, drawn, triangles set up, fragments so far, the
   viewport and the pass, the first vertex's clip position in thousandths"
  (declare (type rsx rsx) (type u8 drawn) (type u64 frags))
  (let ((gfx (rsx-gfx rsx)))
    (host-write-string "draw ") (host-write-udec (rsx-flips rsx)) (host-write-string " ") (host-write-udec (gs draw serial))
    (host-write-string " prim ") (host-write-udec (gs primitive topology)) (host-write-string " n ") (host-write-udec (gs draw count))
    (host-write-string " idx ") (host-write-udec (gs draw kind)) (host-write-string " imm ") (host-write-udec *ps3sw-imm-count*)
    (host-write-string " drawn ") (host-write-udec drawn) (host-write-string " tris ") (host-write-udec present::*sw-ntri*)
    (host-write-string " view") (ps3sw-f (gs viewport 0 x)) (ps3sw-f (gs viewport 0 y)) (ps3sw-f (gs viewport 0 width))
    (ps3sw-f (gs viewport 0 height))
    (host-write-string " pass ") (host-write-udec (gs pass width)) (host-write-string " ") (host-write-udec (gs pass height))
    (host-write-string " color ") (host-write-hex (gs attachment 0 address) 1) (host-write-string " fmt ")
    (host-write-hex (gs color-target 0 format) 1)
    (host-write-string " pos")
    (dotimes (k 4) (ps3sw-f (present::sw-v 0 k)))
    (host-write-string " blend ") (host-write-udec (gs blend 0 enable)) (host-write-string " mask ")
    (host-write-udec (gs blend 0 write-mask)) (host-write-udec (gs blend 0 write-enable))
    (host-write-string " at ") (host-write-udec (gs alpha-test enable)) (host-write-udec (gs alpha-test compare))
    (host-write-string " z ") (host-write-udec (gs depth test)) (host-write-udec (gs depth write)) (host-write-udec (gs depth compare))
    (host-write-string " st ") (host-write-udec (gs stencil test)) (host-write-string " lo ") (host-write-udec (gs logic-op enable))
    (host-write-string " ctl ") (host-write-hex *ps3sw-control* 1)
    (host-write-string " depth") (ps3sw-f (gs viewport 0 min-depth)) (ps3sw-f (gs viewport 0 max-depth))
    (ps3sw-f (aref present::*sw-za* 0)) (host-write-string " dfmt ") (host-write-hex (gs depth-target format) 1)
    (host-write-string " zaddr ") (host-write-hex (gs depth-attachment address) 1)
    (host-write-string " kills ") (host-write-udec present:*sw-fs-kills*)
    ;; the fragments it made, and the first triangle's pixel at the middle of its box, as drawn
    (host-write-string " frags ") (host-write-udec frags)
    (when (> present::*sw-ntri* 0)
      (let ((x (floor (+ (aref present::*sw-bx0* 0) (aref present::*sw-bx1* 0)) 2))
            (y (floor (+ (aref present::*sw-by0* 0) (aref present::*sw-by1* 0)) 2)))
        (host-write-string " at ") (host-write-dec x) (host-write-string ",") (host-write-dec y)
        (host-write-string " ")
        (host-write-hex (present:present-sw-surface-pixel (gs attachment 0 address) (wrap 32 (max 0 x)) (wrap 32 (max 0 y))) 8)
        (unless (= present::*sw-dslot* present::+sw-surfaces+)
          (host-write-string " stored ")
          (host-write-hex (aref present::*sw-depth* (+ (aref present::*sw-sf-base* present::*sw-dslot*)
                                                       (* (wrap 32 (max 0 y)) present::*sw-dwidth*) (wrap 32 (max 0 x)))) 1)
          (host-write-string " clear") (ps3sw-f (gs clear depth)) (host-write-string " asp ") (host-write-udec (gs clear aspects)))
        (host-write-string " out")
        (dotimes (c 4) (ps3sw-f (present::sw-fs-out 0 0 c)))))
    (host-newline))
  nil)

(defun ps3-trace-until (frames)
  "the control mode's trace N: a line for each draw of the frames before N (PS3SW-TRACE)"
  (declare (type u64 frames))
  (setq *ps3sw-trace-until* (wrap 32 (min frames #xFFFFFFFF)))
  nil)
