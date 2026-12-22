;;;; raster.lisp - GX's reference rasterizer: a triangle's pixels, the TEV's stages, the alpha and depth tests, blending, the EFB.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What GX draws, pixel by pixel, from its registers (state.lisp) and a
;;;; triangle's three vertex slots (vtx.lisp fills them):
;;;;
;;;;   - coverage: the vertices in 12.4 fixed point, a pixel taken when its
;;;;     centre is inside the triangle, an edge through the centre taking it
;;;;     on a top or left edge (the rule is the usual one; no document gives
;;;;     GX's); inside the scissor (BP 20h top 0-10, left 12-22; 21h bottom,
;;;;     right, inclusive; each 342 more than the pixel, [LIBOGC]
;;;;     GX_SetScissor) moved by its offset (BP 59h: x 0-9, y 10-19, in 2
;;;;     pixels, 342 more); culling by BP 00h bits 14-15 (1 the back, 2 the
;;;;     front, 3 both: [LIBOGC] GX_SetCullMode's cm2hw), front faces taken
;;;;     as clockwise on the screen (+gap-cull+);
;;;;   - attributes: depth linear in screen space, 24 bits; colours and
;;;;     texture coordinates perspective-correct by the vertices' w, a
;;;;     colour rounded to the nearest of 0-255;
;;;;   - the TEV ([LIBOGC] GX_SetTevColorOp: d + ((1 - c) a + c b) + bias,
;;;;     times the scale), in [DOLPHIN]'s integers, measured on consoles
;;;;     (VideoBackends/Software/Tev.cpp): a, b and c of 8 bits, c + (c >> 7)
;;;;     as 256ths, a (256 - c) + b c shifted by the scale, rounded by 128 (127
;;;;     subtracting, 0 halving), >> 8; d of 11 bits signed plus the bias (0,
;;;;     128, -128); clamped to 0-255, or to 11 bits signed. The compare
;;;;     operations (bias 3) add c where a's red, green-red, blue-green-red or
;;;;     each channel exceeds or equals b's. The registers (BP E0h-E7h, RA
;;;;     and BG: red or blue bits 0-10, alpha or green 12-22) start each pixel
;;;;     as written, the constants (bit 23 set) are kept apart; the stages'
;;;;     order (BP 28h-2Fh), colour and alpha operations (C0h-DFh), constant
;;;;     selections and swap tables (F6h-FDh) as [LIBOGC] writes them. A stage
;;;;     with no texture enabled reads white, as [DOLPHIN] does. The result is
;;;;     the last stage's destination register;
;;;;   - the alpha test (BP F3h: two compares joined by and, or, xor, xnor),
;;;;     the depth test (BP 40h), before the TEV when BP 43h bit 6 says so
;;;;     (and then written even if the alpha test drops the pixel), after it
;;;;     otherwise;
;;;;   - blending (BP 41h): subtract, or the factors ([DOLPHIN] f + (f >> 7)
;;;;     as 256ths, the sum >> 8), or a logic operation, or the source; the
;;;;     colour and alpha updates; the constant alpha (BP 42h);
;;;;   - the EFB's formats (BP 43h bits 0-2): RGB8_Z24 (no alpha: it reads
;;;;     255), RGBA6_Z24 (each channel's 6 high bits); the others are a gap;
;;;;   - lines, line strips and points: expanded to screen-space quads of two
;;;;     triangles without backface culling, sized by BP 22h (bits 0-7 line
;;;;     width and 8-15 point size in sixths of a pixel, bit 22 half vertical
;;;;     aspect ratio for lines, bits 16-18 and 19-21 texture coordinate
;;;;     offsets applied where BP 30h + 2n bit 18 or 19 enables them: [LIBOGC]
;;;;     GX_SetLineWidth, GX_SetPointSize, GX_EnableTexOffsets,
;;;;     GX_SetFieldMode).

(in-package :isa.gx)

(defun clamp8 (v)
  (declare (type (signed-byte 32) v))
  (cond ((< v 0) 0) ((> v 255) 255) (t v)))

(defun round8 (f)
  "a colour channel as a single float, rounded to the nearest of 0-255 (NaN gives 0)"
  (declare (type single-float f))
  (let ((bits (f32-bits f)))
    (declare (type u32 bits))
    (cond ((and (= (ldb (byte 8 23) bits) #xFF) (/= (ldb (byte 23 0) bits) 0)) 0)
          ((<= f 0.0) 0)
          ((>= f 255.0) 255)
          (t (the (unsigned-byte 8) (floor (+ f 0.5)))))))

(defun round24 (f)
  "a 24-bit depth value as a single float, rounded to 0-#xFFFFFF (NaN gives 0)"
  (declare (type single-float f))
  (let ((bits (f32-bits f)))
    (declare (type u32 bits))
    (cond ((and (= (ldb (byte 8 23) bits) #xFF) (/= (ldb (byte 23 0) bits) 0)) 0)
          ((<= f 0.0) 0)
          ((>= f 16777215.0) #xFFFFFF)
          (t (f32-round-half-up f)))))

(defun w-behind-p (w)
  "T when clip W is non-positive or NaN (behind the eye or invalid)"
  (declare (type single-float w))
  (let ((bits (f32-bits w)))
    (declare (type u32 bits))
    (or (and (= (ldb (byte 8 23) bits) #xFF) (/= (ldb (byte 23 0) bits) 0))
        (<= w 0.0))))

;;; ---- the TEV ---------------------------------------------------------------------------------

(defun tev-load (g)
  "the TEV's registers PREV, C0-C2 as BP E0h-E7h hold them"
  (declare (type flipper g))
  (dotimes (r 4)
    (let ((ra (gx-reg g TEV_REG_AR (* 2 r))) (bg (gx-reg g TEV_REG_GB (* 2 r))))
      (declare (type u32 ra bg))
      (setf (aref (fl-tr g) (* 4 r)) (sext 11 (gx-field TEV_REG_AR red ra))
            (aref (fl-tr g) (+ (* 4 r) 1)) (sext 11 (gx-field TEV_REG_GB green bg))
            (aref (fl-tr g) (+ (* 4 r) 2)) (sext 11 (gx-field TEV_REG_GB blue bg))
            (aref (fl-tr g) (+ (* 4 r) 3)) (sext 11 (gx-field TEV_REG_AR alpha ra)))))
  nil)

(defun konst (g sel channel)
  "constant selection SEL (BP F6h-FDh's kcsel or kasel) in channel CHANNEL (0 r, 1 g, 2 b, 3 a)"
  (declare (type flipper g) (type (unsigned-byte 5) sel) (type (unsigned-byte 2) channel))
  (if (< sel 8)
      ;; 1, 7/8, ... 1/8 of 256, less 1 ([DOLPHIN] PixelShaderGen's konst fractions)
      (- (* 32 (- 8 sel)) 1)
      (let* ((k (logand sel 3))
             (ra (aref (fl-kreg g) (* 2 k))) (bg (aref (fl-kreg g) (+ (* 2 k) 1)))
             (which (cond ((< sel 16) channel) (t (ldb (byte 2 2) sel)))))
        (declare (type u32 ra bg) (type (unsigned-byte 2) which))
        ;; 12-15 K0-K3 as they are; 16+ one channel of K0-K3 (r, g, b, a) in every channel
        (if (< sel 12)
            0
            (case which
              (0 (gx-field TEV_KONST_AR red ra))
              (1 (gx-field TEV_KONST_GB green bg))
              (2 (gx-field TEV_KONST_GB blue bg))
              (t (gx-field TEV_KONST_AR alpha ra)))))))

(defun swapped (c table g)
  "colour C (#xRRGGBBAA) through swap table TABLE (BP F6h + 2 TABLE: red, green; F7h: blue, alpha)"
  (declare (type u32 c) (type (unsigned-byte 2) table) (type flipper g))
  (let ((rg (gx-reg g TEV_K_RG (* 2 table))) (ba (gx-reg g TEV_K_BA (* 2 table))))
    (declare (type u32 rg ba))
    (rgba (ch c (gx-field TEV_K_RG red rg)) (ch c (gx-field TEV_K_RG green rg)) (ch c (gx-field TEV_K_BA blue ba))
          (ch c (gx-field TEV_K_BA alpha ba)))))

(defun tev-color-arg (g arg channel ras tex k)
  "colour operand ARG (0-15) in channel CHANNEL (0-2)"
  (declare (type flipper g) (type (unsigned-byte 4) arg) (type (unsigned-byte 2) channel) (type u32 ras tex)
           (type (unsigned-byte 8) k))
  (case arg
    ((0 2 4 6) (aref (fl-tr g) (+ (* 2 arg) channel)))
    ((1 3 5 7) (aref (fl-tr g) (+ (* 2 (- arg 1)) 3)))
    (8 (ch tex channel)) (9 (ch tex 3)) (10 (ch ras channel)) (11 (ch ras 3))
    (12 255) (13 128) (14 k) (t 0)))

(defun tev-alpha-arg (g arg ras tex k)
  (declare (type flipper g) (type (unsigned-byte 3) arg) (type u32 ras tex) (type (unsigned-byte 8) k))
  (case arg
    (0 (aref (fl-tr g) 3)) (1 (aref (fl-tr g) 7)) (2 (aref (fl-tr g) 11)) (3 (aref (fl-tr g) 15))
    (4 (ch tex 3)) (5 (ch ras 3)) (6 k) (t 0)))

(defun tev-combine (a b c d env)
  "one channel of a stage: A B C D through the operation ENV (a colour or alpha environment word)"
  (declare (type (signed-byte 16) a b c d) (type u32 env))
  (let* ((a8 (logand a 255)) (b8 (logand b 255)) (c8 (logand c 255))
         ;; TEV_ALPHA has these where TEV_COLOR does
         (bias (gx-field TEV_COLOR bias env)) (sub (gx-field TEV_COLOR subtract env))
         (scale (gx-field TEV_COLOR scale env))
         (cc (+ c8 (ash c8 -7)))
         (lerp (+ (* a8 (- 256 cc)) (* b8 cc)))
         (shl (case scale (1 1) (2 2) (t 0)))
         (tmp (ash (+ (ash lerp shl) (cond ((= scale 3) 0) ((= sub 1) 127) (t 128))) -8))
         (dd (+ d (case bias (1 128) (2 -128) (t 0))))
         (result (ash (+ (ash dd shl) (if (= sub 1) (- tmp) tmp)) (if (= scale 3) -1 0))))
    (declare (type (unsigned-byte 8) a8 b8 c8) (type (unsigned-byte 2) bias scale shl) (type (unsigned-byte 1) sub)
             (type (unsigned-byte 9) cc) (type (signed-byte 32) lerp tmp dd result))
    result))

(defun tev-clamp (v env)
  (declare (type (signed-byte 32) v) (type u32 env))
  (if (gx-flag TEV_COLOR clamp env)
      (clamp8 v)
      (cond ((< v -1024) -1024) ((> v 1023) 1023) (t v))))

(defun tev-compare-color (ar ag ab br bg bb mode)
  "whether a compare operation MODE ((scale << 1) | sub) holds for colour operands A and B, per
   channel for 6-7: bit 0 red, 1 green, 2 blue"
  (declare (type (unsigned-byte 8) ar ag ab br bg bb) (type (unsigned-byte 3) mode))
  (let ((a16 (logior (ash ag 8) ar)) (b16 (logior (ash bg 8) br))
        (a24 (logior (ash ab 16) (ash ag 8) ar)) (b24 (logior (ash bb 16) (ash bg 8) br)))
    (declare (type u32 a16 b16 a24 b24))
    (case mode
      (0 (if (> ar br) 7 0)) (1 (if (= ar br) 7 0))
      (2 (if (> a16 b16) 7 0)) (3 (if (= a16 b16) 7 0))
      (4 (if (> a24 b24) 7 0)) (5 (if (= a24 b24) 7 0))
      (6 (logior (if (> ar br) 1 0) (if (> ag bg) 2 0) (if (> ab bb) 4 0)))
      (t (logior (if (= ar br) 1 0) (if (= ag bg) 2 0) (if (= ab bb) 4 0))))))

(defun tev-compare (g cenv kc ras tex mode)
  "TEV-COMPARE-COLOR of MODE on the colour operands A and B of a stage: its colour word CENV and constant
   selection KC, RAS and TEX swapped. An alpha compare of red, green-red or blue-green-red reads them too"
  (declare (type flipper g) (type u32 cenv ras tex) (type (unsigned-byte 5) kc) (type (unsigned-byte 3) mode))
  (macrolet ((operand (field i) `(logand (tev-color-arg g (gx-field TEV_COLOR ,field cenv) ,i ras tex (konst g kc ,i)) 255)))
    (tev-compare-color (operand a 0) (operand a 1) (operand a 2) (operand b 0) (operand b 1) (operand b 2) mode)))

(defun tev-stage (g s ras0 ras1 tex)
  "TEV stage S on a pixel whose channels are RAS0 RAS1 and whose stage texel is TEX (#xRRGGBBAA)"
  (declare (type flipper g) (type (unsigned-byte 4) s) (type u32 ras0 ras1 tex))
  (let* ((order (gx-reg g TEV_ORDER (ash s -1))) (odd (logand s 1))
         (chan (gx-field2 TEV_ORDER ras0 ras1 odd order))
         (cenv (gx-reg g TEV_COLOR (* 2 s))) (aenv (gx-reg g TEV_ALPHA (* 2 s)))
         (ksel (gx-reg g TEV_K_RG (ash s -1)))
         (kc (gx-field2 TEV_K_RG color0 color1 odd ksel)) (ka (gx-field2 TEV_K_RG alpha0 alpha1 odd ksel))
         (ras (swapped (case chan (0 ras0) (1 ras1) (t 0)) (gx-field TEV_ALPHA ras-swap aenv) g))
         (tx (swapped tex (gx-field TEV_ALPHA tex-swap aenv) g))
         (cdest (gx-field TEV_COLOR dest cenv)) (adest (gx-field TEV_ALPHA dest aenv))
         (ccmp (= (gx-field TEV_COLOR bias cenv) 3)) (acmp (= (gx-field TEV_ALPHA bias aenv) 3))
         (mode (logior (ash (gx-field TEV_COLOR scale cenv) 1) (gx-field TEV_COLOR subtract cenv)))
         (amode (logior (ash (gx-field TEV_ALPHA scale aenv) 1) (gx-field TEV_ALPHA subtract aenv)))
         (out0 0) (out1 0) (out2 0) (out3 0))
    (declare (type u32 order cenv aenv ksel ras tx) (type (unsigned-byte 1) odd) (type (unsigned-byte 3) chan mode amode)
             (type (unsigned-byte 5) kc ka) (type (unsigned-byte 2) cdest adest)
             (type (signed-byte 32) out0 out1 out2 out3))
    (when (>= chan 5) (unless (= chan 7) (gx-gap g +gap-indirect+)))
    ;; colour: each channel's operands, then all three written at once (a stage reads the registers
    ;; as they were before it)
    (let ((cmp (if ccmp (tev-compare g cenv kc ras tx mode) 0)))
      (declare (type (unsigned-byte 3) cmp))
      (dotimes (i 3)
        (let* ((a (tev-color-arg g (gx-field TEV_COLOR a cenv) i ras tx (konst g kc i)))
               (b (tev-color-arg g (gx-field TEV_COLOR b cenv) i ras tx (konst g kc i)))
               (c (tev-color-arg g (gx-field TEV_COLOR c cenv) i ras tx (konst g kc i)))
               (d (tev-color-arg g (gx-field TEV_COLOR d cenv) i ras tx (konst g kc i)))
               (v (tev-clamp (if ccmp (+ d (if (logbitp i cmp) (logand c 255) 0)) (tev-combine a b c d cenv)) cenv)))
          (declare (type (signed-byte 16) a b c d) (type (signed-byte 32) v))
          (case i (0 (setq out0 v)) (1 (setq out1 v)) (t (setq out2 v))))))
    ;; alpha
    (let* ((a (tev-alpha-arg g (gx-field TEV_ALPHA a aenv) ras tx (konst g ka 3)))
           (b (tev-alpha-arg g (gx-field TEV_ALPHA b aenv) ras tx (konst g ka 3)))
           (c (tev-alpha-arg g (gx-field TEV_ALPHA c aenv) ras tx (konst g ka 3)))
           (d (tev-alpha-arg g (gx-field TEV_ALPHA d aenv) ras tx (konst g ka 3)))
           (hold (if acmp
                     (if (>= amode 6)
                         (if (if (= amode 6) (> (logand a 255) (logand b 255)) (= (logand a 255) (logand b 255))) 1 0)
                         ;; R8, GR16, BGR24: the colour operands' comparison, as [DOLPHIN] makes it
                         (logand 1 (tev-compare g cenv kc ras tx amode)))
                     0)))
      (declare (type (signed-byte 16) a b c d) (type (unsigned-byte 1) hold))
      (setq out3 (tev-clamp (if acmp (+ d (if (= hold 1) (logand c 255) 0)) (tev-combine a b c d aenv)) aenv)))
    (setf (aref (fl-tr g) (* 4 cdest)) out0
          (aref (fl-tr g) (+ (* 4 cdest) 1)) out1
          (aref (fl-tr g) (+ (* 4 cdest) 2)) out2
          (aref (fl-tr g) (+ (* 4 adest) 3)) out3)
    nil))

;;; ---- the pixel engine --------------------------------------------------------------------------

(defun compare-holds (func a b)
  "a compare function (0 never, 1 <, 2 =, 3 <=, 4 >, 5 /=, 6 >=, 7 always) of A against B"
  (declare (type (unsigned-byte 3) func) (type u32 a b))
  (case func
    (0 nil) (1 (< a b)) (2 (= a b)) (3 (<= a b)) (4 (> a b)) (5 (/= a b)) (6 (>= a b)) (t t)))

(defun alpha-test-passes (g a)
  (declare (type flipper g) (type u8 a))
  (let* ((w (gx-reg g ALPHA_TEST))
         (p0 (compare-holds (gx-field ALPHA_TEST func0 w) a (gx-field ALPHA_TEST ref0 w)))
         (p1 (compare-holds (gx-field ALPHA_TEST func1 w) a (gx-field ALPHA_TEST ref1 w))))
    (case (gx-field ALPHA_TEST logic w)
      (0 (and p0 p1)) (1 (or p0 p1)) (2 (not (eq p0 p1))) (t (eq p0 p1)))))

(defun depth-test (g i z)
  "the depth test of pixel I at Z: true when it passes (or is off); Z written when it passes and
   the update is on"
  (declare (type flipper g) (type u32 i z))
  (let ((w (gx-reg g Z_MODE)))
    (declare (type u32 w))
    (if (= (gx-field Z_MODE test w) 0)
        t
        (if (compare-holds (gx-field Z_MODE func w) z (aref (fl-depth g) i))
            (progn (when (gx-flag Z_MODE update w) (setf (aref (fl-depth g) i) z)) t)
            nil))))

(defun blend-factor (code src dst c alpha-src-dst)
  "a blend factor CODE for channel C of SRC and DST (#xRRGGBBAA) as 256ths; ALPHA-SRC-DST 0 for a
   source factor (code 2, 3 the destination colour), 1 for a destination one (the source colour)"
  (declare (type (unsigned-byte 3) code) (type u32 src dst) (type (unsigned-byte 2) c) (type (unsigned-byte 1) alpha-src-dst))
  (let ((f (case code
             (0 0) (1 255)
             (2 (ch (if (= alpha-src-dst 0) dst src) c)) (3 (- 255 (ch (if (= alpha-src-dst 0) dst src) c)))
             (4 (ch src 3)) (5 (- 255 (ch src 3)))
             (6 (ch dst 3)) (t (- 255 (ch dst 3))))))
    (declare (type u8 f))
    (+ f (ash f -7))))

(defun logic-op (op s d)
  (declare (type (unsigned-byte 4) op) (type u8 s d))
  (logand 255 (case op
                (0 0) (1 (logand s d)) (2 (logand s (lognot d))) (3 s) (4 (logand (lognot s) d)) (5 d) (6 (logxor s d))
                (7 (logior s d)) (8 (lognot (logior s d))) (9 (lognot (logxor s d))) (10 (lognot d))
                (11 (logior s (lognot d))) (12 (lognot s)) (13 (logior (lognot s) d)) (14 (lognot (logand s d))) (t 255))))

(defun efb-store (g i src)
  "the pixel I of the EFB after blending SRC (#xRRGGBBAA) into it, as BP 41h-43h say"
  (declare (type flipper g) (type u32 i src))
  (let* ((cm (gx-reg g BLEND_MODE)) (fmt (gx-get g PE_CONTROL format))
         (old (aref (fl-color g) i))
         (dst (if (= fmt 1) old (logior (logand old #xFFFFFF00) #xFF)))
         (out 0))
    (declare (type u32 cm old dst out) (type (unsigned-byte 3) fmt))
    (unless (<= fmt 1) (gx-gap g +gap-format+))
    (dotimes (c 4)
      (let ((s (ch src c)) (d (ch dst c)))
        (declare (type u8 s d))
        (setq out (logior (ash out 8)
                          (cond ((gx-flag BLEND_MODE subtract cm) (clamp8 (- d s)))
                                ((gx-flag BLEND_MODE blend cm)
                                 (min 255 (ash (+ (* s (blend-factor (gx-field BLEND_MODE src cm) src dst c 0))
                                                  (* d (blend-factor (gx-field BLEND_MODE dst cm) src dst c 1)))
                                               -8)))
                                ((gx-flag BLEND_MODE logic cm) (logic-op (gx-field BLEND_MODE op cm) s d))
                                (t s))))))
    ;; the constant alpha, then each channel's 6 high bits in RGBA6
    (when (gx-flag DST_ALPHA on (gx-reg g DST_ALPHA))
      (setq out (logior (logand out #xFFFFFF00) (gx-get g DST_ALPHA alpha))))
    (when (= fmt 1)
      (setq out (rgba (x6 (ldb (byte 6 26) out)) (x6 (ldb (byte 6 18) out)) (x6 (ldb (byte 6 10) out))
                      (x6 (ldb (byte 6 2) out)))))
    (setf (aref (fl-color g) i)
          (logior (if (gx-flag BLEND_MODE color cm) (logand out #xFFFFFF00) (logand old #xFFFFFF00))
                  (if (and (gx-flag BLEND_MODE alpha cm) (= fmt 1)) (logand out #xFF) (logand old #xFF))))
    nil))

;;; ---- a triangle ------------------------------------------------------------------------------

(defun edge (ax ay bx by px py)
  (declare (type (signed-byte 32) ax ay bx by px py))
  (- (* (- bx ax) (- py ay)) (* (- by ay) (- px ax))))

(defun top-left-p (ax ay bx by)
  "an edge from A to B of a triangle clockwise on the screen takes the pixels it passes through
   when it is a top edge (flat, going right) or a left one (going up)"
  (declare (type (signed-byte 32) ax ay bx by))
  (or (< by ay) (and (= by ay) (> bx ax))))

(defun fix4 (f) (declare (type single-float f)) (floor-s32 (+ (* f 16.0) 0.5)))

(defun interp (la lb lc wa wb wc fa fb fc)
  "an attribute's value at weights LA LB LC, perspective-correct by the reciprocals WA WB WC"
  (declare (type single-float la lb lc wa wb wc fa fb fc))
  (/ (+ (* la wa fa) (* lb wb fb) (* lc wc fc)) (+ (* la wa) (* lb wb) (* lc wc))))

(defun chan-interp (la lb lc wa wb wc ca cb cc)
  "a colour (#xRRGGBBAA) at weights LA LB LC from the vertices' colours CA CB CC"
  (declare (type single-float la lb lc wa wb wc) (type u32 ca cb cc))
  (let ((out 0))
    (declare (type u32 out))
    (dotimes (i 4)
      (setq out (wrap 32 (logior (ash out 8)
                                 (round8 (interp la lb lc wa wb wc (float (ch ca i) 1.0) (float (ch cb i) 1.0)
                                                 (float (ch cc i) 1.0)))))))
    out))

(defun pixel-texel (g s la lb lc wa wb wc ia ib ic)
  "the texel stage S reads at weights LA LB LC of the vertices in slots IA IB IC"
  (declare (type flipper g) (type (unsigned-byte 4) s) (type single-float la lb lc wa wb wc) (type (unsigned-byte 2) ia ib ic))
  (let* ((order (gx-reg g TEV_ORDER (ash s -1))) (odd (logand s 1))
         (enabled (gx-field2 TEV_ORDER on0 on1 odd order))
         (map (gx-field2 TEV_ORDER map0 map1 odd order)) (coord (gx-field2 TEV_ORDER coord0 coord1 odd order)))
    (declare (type u32 order) (type (unsigned-byte 1) odd enabled) (type (unsigned-byte 3) map coord))
    (if (= enabled 0)
        #xFFFFFFFF
        (let* ((vt (fl-vt g)) (o (* 3 coord))
               (q (interp la lb lc wa wb wc (aref vt (+ (* 24 ia) o 2)) (aref vt (+ (* 24 ib) o 2)) (aref vt (+ (* 24 ic) o 2))))
               (s0 (interp la lb lc wa wb wc (aref vt (+ (* 24 ia) o)) (aref vt (+ (* 24 ib) o)) (aref vt (+ (* 24 ic) o))))
               (t0 (interp la lb lc wa wb wc (aref vt (+ (* 24 ia) o 1)) (aref vt (+ (* 24 ib) o 1)) (aref vt (+ (* 24 ic) o 1)))))
          (declare (type single-float q s0 t0) (type u32 o))
          (if (= q 0.0)
              (tex-sample g map coord s0 t0)
              (tex-sample g map coord (/ s0 q) (/ t0 q)))))))

(defun gx-pixel (g x y la lb lc ia ib ic)
  "pixel (X, Y) of the triangle in slots IA IB IC, at the weights LA LB LC"
  (declare (type flipper g) (type u32 x y) (type single-float la lb lc) (type (unsigned-byte 2) ia ib ic))
  (let* ((i (+ (* y +efb-width+) x))
         (zf (+ (* la (aref (fl-vz g) ia)) (* lb (aref (fl-vz g) ib)) (* lc (aref (fl-vz g) ic))))
         (z (round24 zf))
         (early (= (gx-get g PE_CONTROL early) 1)))
    (declare (type u32 i z) (type single-float zf))
    (when (or (not early) (depth-test g i z))
      (let* ((wa (/ 1.0 (aref (fl-vw g) ia))) (wb (/ 1.0 (aref (fl-vw g) ib))) (wc (/ 1.0 (aref (fl-vw g) ic)))
             (c0 (chan-interp la lb lc wa wb wc (aref (fl-vc0 g) ia) (aref (fl-vc0 g) ib) (aref (fl-vc0 g) ic)))
             (c1 (chan-interp la lb lc wa wb wc (aref (fl-vc1 g) ia) (aref (fl-vc1 g) ib) (aref (fl-vc1 g) ic)))
             (stages (+ (gx-get g GEN_MODE stages) 1)))
        (declare (type single-float wa wb wc) (type u32 c0 c1) (type (unsigned-byte 5) stages))
        (tev-load g)
        (dotimes (s stages)
          (tev-stage g s c0 c1 (pixel-texel g s la lb lc wa wb wc ia ib ic)))
        ;; the last stage's destinations hold the result
        (let* ((cd (gx-get g TEV_COLOR dest (* 2 (- stages 1)))) (ad (gx-get g TEV_ALPHA dest (* 2 (- stages 1))))
               (tr (fl-tr g))
               (out (rgba (logand (aref tr (* 4 cd)) 255) (logand (aref tr (+ (* 4 cd) 1)) 255)
                          (logand (aref tr (+ (* 4 cd) 2)) 255) (logand (aref tr (+ (* 4 ad) 3)) 255))))
          (declare (type (unsigned-byte 2) cd ad) (type u32 out))
          (when (/= (gx-get g FOG_C type) 0) (gx-gap g +gap-fog+))
          (when (and (alpha-test-passes g (ch out 3)) (or early (depth-test g i z)))
            (efb-store g i out)
            (setf (fl-pixels g) (wrap 64 (+ (fl-pixels g) 1))))))))
  nil)

(defun gx-cover (g ax ay bx by cx cy ia ib ic area)
  "the pixels a triangle clockwise on the screen (12.4 vertices A B C of slots IA IB IC, twice its
   area AREA in 256ths of a pixel) covers inside the scissor and the EFB"
  (declare (type flipper g) (type (signed-byte 32) ax ay bx by cx cy) (type (unsigned-byte 2) ia ib ic)
           (type (signed-byte 64) area))
  (let* ((s20 (gx-reg g SCISSOR_TL)) (s21 (gx-reg g SCISSOR_BR)) (off (gx-reg g SCISSOR_OFFSET))
         ;; the scissor in screen pixels; a screen pixel lands in the EFB moved back by the offset
         (ox (- (* 2 (gx-field SCISSOR_OFFSET x off)) 342)) (oy (- (* 2 (gx-field SCISSOR_OFFSET y off)) 342))
         (left (max (- (gx-field SCISSOR_TL x s20) 342) ox)) (top (max (- (gx-field SCISSOR_TL y s20) 342) oy))
         (right (min (- (gx-field SCISSOR_BR x s21) 342) (+ ox (- +efb-width+ 1))))
         (bottom (min (- (gx-field SCISSOR_BR y s21) 342) (+ oy (- +efb-height+ 1))))
         (x0 (max left (ash (min ax bx cx) -4))) (x1 (min right (ash (+ (max ax bx cx) 15) -4)))
         (y0 (max top (ash (min ay by cy) -4))) (y1 (min bottom (ash (+ (max ay by cy) 15) -4)))
         (fa (/ 1.0 (float area 1.0)))
         (tab (top-left-p ax ay bx by)) (tbc (top-left-p bx by cx cy)) (tca (top-left-p cx cy ax ay))
         (y y0))
    (declare (type u32 s20 s21 off) (type (signed-byte 32) ox oy left top right bottom x0 x1 y0 y1 y)
             (type single-float fa))
    (loop
      (when (> y y1) (return))
      (let ((x x0))
        (declare (type (signed-byte 32) x))
        (loop
          (when (> x x1) (return))
          (let* ((px (+ (* 16 x) 8)) (py (+ (* 16 y) 8))
                 (eab (edge ax ay bx by px py)) (ebc (edge bx by cx cy px py)) (eca (edge cx cy ax ay px py)))
            (declare (type (signed-byte 32) px py) (type (signed-byte 64) eab ebc eca))
            (when (and (or (> eab 0) (and (= eab 0) tab)) (or (> ebc 0) (and (= ebc 0) tbc))
                       (or (> eca 0) (and (= eca 0) tca)))
              (gx-pixel g (the u32 (- x ox)) (the u32 (- y oy)) (* (float ebc 1.0) fa) (* (float eca 1.0) fa)
                        (* (float eab 1.0) fa) ia ib ic)))
          (setq x (+ x 1))))
      (setq y (+ y 1))))
  nil)

(defun gx-triangle (g ia ib ic)
  "the triangle of vertex slots IA IB IC into the EFB"
  (declare (type flipper g) (type (unsigned-byte 2) ia ib ic))
  (when (or (w-behind-p (aref (fl-vw g) ia)) (w-behind-p (aref (fl-vw g) ib)) (w-behind-p (aref (fl-vw g) ic)))
    (gx-gap g +gap-clip+)
    (return-from gx-triangle nil))
  (let* ((ax (fix4 (aref (fl-vx g) ia))) (ay (fix4 (aref (fl-vy g) ia)))
         (bx (fix4 (aref (fl-vx g) ib))) (by (fix4 (aref (fl-vy g) ib)))
         (cx (fix4 (aref (fl-vx g) ic))) (cy (fix4 (aref (fl-vy g) ic)))
         (area (edge ax ay bx by cx cy))
         (cull (gx-get g GEN_MODE cull)))
    (declare (type (signed-byte 32) ax ay bx by cx cy) (type (signed-byte 64) area) (type (unsigned-byte 2) cull))
    (when (/= cull 0) (gx-gap g +gap-cull+))
    (when (or (= area 0) (= cull 3) (and (= cull 1) (< area 0)) (and (= cull 2) (> area 0)))
      (return-from gx-triangle nil))
    (setf (fl-triangles g) (wrap 64 (+ (fl-triangles g) 1)))
    ;; clockwise on the screen, the order the edge tests take: B and C swapped for a counter-clockwise one
    (if (< area 0)
        (gx-cover g ax ay cx cy bx by ia ic ib (- area))
        (gx-cover g ax ay bx by cx cy ia ib ic area))
    nil))

;;; ---- lines and points ------------------------------------------------------------------------

(defun tex-offset (code)
  "line or point texture coordinate offset for BP 22h code CODE ([LIBOGC] GX_TO_*)"
  (declare (type (unsigned-byte 3) code))
  (case code (1 0.0625) (2 0.125) (3 0.25) (4 0.5) (5 1.0) (t 0.0)))

(defun set-slot (g slot x y z w c0 c1)
  (declare (type flipper g) (type (unsigned-byte 2) slot) (type single-float x y z w) (type u32 c0 c1))
  (setf (aref (fl-vx g) slot) x (aref (fl-vy g) slot) y (aref (fl-vz g) slot) z (aref (fl-vw g) slot) w
        (aref (fl-vc0 g) slot) c0 (aref (fl-vc1 g) slot) c1)
  nil)

(defun set-slot-vt (g slot coord s tt q)
  (declare (type flipper g) (type (unsigned-byte 2) slot) (type (unsigned-byte 3) coord) (type single-float s tt q))
  (let ((o (+ (* 24 slot) (* 3 coord))))
    (declare (type u32 o))
    (setf (aref (fl-vt g) o) s (aref (fl-vt g) (+ o 1)) tt (aref (fl-vt g) (+ o 2)) q))
  nil)

(defun emit-unculled-quad (g)
  "the quad in vertex slots 0-3 drawn without backface culling (lines and points are never culled)"
  (declare (type flipper g))
  (let* ((gm (gx-reg g GEN_MODE)) (cull (gx-field GEN_MODE cull gm)))
    (declare (type u32 gm) (type (unsigned-byte 2) cull))
    (when (/= cull 0)
      (gx-host-flush g)
      (setf (aref (fl-bp g) #x00) (logand gm #xFF3FFF)))
    (gx-host-triangle g 0 1 2)
    (gx-host-triangle g 0 2 3)
    (when (/= cull 0)
      (gx-host-flush g)
      (setf (aref (fl-bp g) #x00) gm)))
  nil)

(defun gx-line (g ia ib)
  "the line segment from slot IA to slot IB, expanded by BP 22h into a screen-space quad; slot IB is preserved for line strips"
  (declare (type flipper g) (type (unsigned-byte 2) ia ib))
  (let* ((ax (aref (fl-vx g) ia)) (ay (aref (fl-vy g) ia)) (az (aref (fl-vz g) ia)) (aw (aref (fl-vw g) ia))
         (ac0 (aref (fl-vc0 g) ia)) (ac1 (aref (fl-vc1 g) ia))
         (bx (aref (fl-vx g) ib)) (by (aref (fl-vy g) ib)) (bz (aref (fl-vz g) ib)) (bw (aref (fl-vw g) ib))
         (bc0 (aref (fl-vc0 g) ib)) (bc1 (aref (fl-vc1 g) ib))
         (lsize (gx-get g LINE_POINT line)))
    (declare (type single-float ax ay az aw bx by bz bw) (type u32 ac0 ac1 bc0 bc1) (type u8 lsize))
    (when (or (w-behind-p aw) (w-behind-p bw))
      (gx-gap g +gap-clip+)
      (return-from gx-line nil))
    (when (= lsize 0) (return-from gx-line nil))
    (let* ((dx (- bx ax)) (dy (- by ay))
           (adx (if (< dx 0.0) (- dx) dx)) (ady (if (< dy 0.0) (- dy) dy)))
      (declare (type single-float dx dy adx ady))
      (when (and (= adx 0.0) (= ady 0.0)) (return-from gx-line nil))
      (let* ((hw (/ (float lsize 1.0) 12.0))
             (half (= (gx-get g LINE_POINT half) 1))
             (xmaj (>= adx (if half (* ady 2.0) ady)))
             (ox (if xmaj 0.0 hw))
             (oy (if xmaj (if half (* hw 0.5) hw) 0.0))
             (loff (tex-offset (gx-get g LINE_POINT line-offset)))
             (vt (fl-vt g)) (va (fl-vt-a g)) (vb (fl-vt-b g))
             (oa (* 24 ia)) (ob (* 24 ib)))
        (declare (type single-float hw ox oy loff) (type u32 oa ob))
        (dotimes (i 24)
          (setf (aref va i) (aref vt (+ oa i))
                (aref vb i) (aref vt (+ ob i))))
        (set-slot g 0 (- ax ox) (- ay oy) az aw ac0 ac1)
        (set-slot g 1 (- bx ox) (- by oy) bz bw bc0 bc1)
        (set-slot g 2 (+ bx ox) (+ by oy) bz bw bc0 bc1)
        (set-slot g 3 (+ ax ox) (+ ay oy) az aw ac0 ac1)
        (dotimes (n 8)
          (let* ((k (* 3 n))
                 (as (aref va k)) (at (aref va (+ k 1))) (aq (aref va (+ k 2)))
                 (bs (aref vb k)) (bt (aref vb (+ k 1))) (bq (aref vb (+ k 2)))
                 (en (gx-flag COORD_S line (gx-reg g COORD_S (* 2 n))))
                 (da (if en (if (= aq 0.0) loff (* loff aq)) 0.0))
                 (db (if en (if (= bq 0.0) loff (* loff bq)) 0.0)))
            (declare (type u32 k) (type single-float as at aq bs bt bq da db))
            (set-slot-vt g 0 n as at aq)
            (set-slot-vt g 1 n bs bt bq)
            (set-slot-vt g 2 n (+ bs db) bt bq)
            (set-slot-vt g 3 n (+ as da) at aq)))
        (emit-unculled-quad g)
        ;; restore slot IB so LINE_STRIP keeps the previous endpoint intact
        (set-slot g ib bx by bz bw bc0 bc1)
        (dotimes (i 24) (setf (aref vt (+ ob i)) (aref vb i))))))
  nil)

(defun gx-point (g ia)
  "the point in slot IA, expanded by BP 22h into a square screen-space quad"
  (declare (type flipper g) (type (unsigned-byte 2) ia))
  (let* ((px (aref (fl-vx g) ia)) (py (aref (fl-vy g) ia)) (pz (aref (fl-vz g) ia)) (pw (aref (fl-vw g) ia))
         (c0 (aref (fl-vc0 g) ia)) (c1 (aref (fl-vc1 g) ia))
         (psize (gx-get g LINE_POINT point)))
    (declare (type single-float px py pz pw) (type u32 c0 c1) (type u8 psize))
    (when (w-behind-p pw)
      (gx-gap g +gap-clip+)
      (return-from gx-point nil))
    (when (= psize 0) (return-from gx-point nil))
    (let* ((r (/ (float psize 1.0) 12.0))
           (poff (tex-offset (gx-get g LINE_POINT point-offset)))
           (vt (fl-vt g)) (va (fl-vt-a g)) (oa (* 24 ia)))
      (declare (type single-float r poff) (type u32 oa))
      (dotimes (i 24) (setf (aref va i) (aref vt (+ oa i))))
      (set-slot g 0 (- px r) (- py r) pz pw c0 c1)
      (set-slot g 1 (+ px r) (- py r) pz pw c0 c1)
      (set-slot g 2 (+ px r) (+ py r) pz pw c0 c1)
      (set-slot g 3 (- px r) (+ py r) pz pw c0 c1)
      (dotimes (n 8)
        (let* ((k (* 3 n))
               (s (aref va k)) (tt (aref va (+ k 1))) (q (aref va (+ k 2)))
               (en (gx-flag COORD_S point (gx-reg g COORD_S (* 2 n))))
               (d (if en (if (= q 0.0) poff (* poff q)) 0.0)))
          (declare (type u32 k) (type single-float s tt q d))
          (set-slot-vt g 0 n s tt q)
          (set-slot-vt g 1 n (+ s d) tt q)
          (set-slot-vt g 2 n (+ s d) (+ tt d) q)
          (set-slot-vt g 3 n s (+ tt d) q)))
      (emit-unculled-quad g)))
  nil)

;;; ---- the GPU host's hooks ------------------------------------------------------------------------
;;; A machine that draws GX on a GPU host defines these again (src/sys/gc/gpuvk.lisp): the
;;; triangles go to it instead, it may take the copies (keeping them, state.lisp's
;;; GX-HOST-WRITE-BACK), and the CPU's side of the EFB is brought up to date before anything
;;; reads it there (a copy the host does not take, the CPU's read), cleared where such a copy
;;; clears, and handed back where the CPU writes it.

(declaim (notinline gx-host-triangle gx-host-sync gx-host-clear gx-host-flush gx-host-clock gx-host-copy
                    gx-host-sync-depth gx-host-poked))

(defun gx-host-clock ()
  "the host's real time in microseconds, to time the vertices' transform (0: not timed)"
  0)

(defun gx-host-triangle (g ia ib ic)
  "a triangle of slots IA IB IC to draw"
  (declare (type flipper g) (type (unsigned-byte 2) ia ib ic))
  (gx-triangle g ia ib ic))

(defun gx-host-sync (g)
  "before the EFB's colour (FL-COLOR) is read: what the host drew written there"
  (declare (type flipper g) (ignorable g))
  nil)

(defun gx-host-sync-depth (g)
  "before the EFB's depth (FL-DEPTH) is read: what the host drew written there"
  (declare (type flipper g) (ignorable g))
  nil)

(defun gx-host-poked (g depth)
  "the CPU wrote the CPU's side of the EFB's colour (DEPTH 0) or depth (1): the host takes it from there"
  (declare (type flipper g) (type (unsigned-byte 1) depth) (ignorable g depth))
  nil)

(defun gx-host-clear (g x0 y0 w h)
  "the rectangle the CPU's side just cleared (EFB-CLEAR), to clear on the host"
  (declare (type flipper g) (type u32 x0 y0 w h) (ignorable g x0 y0 w h))
  nil)

(defun gx-host-copy (g)
  "the copy BP 52h asks for, and its clear, taken by the host -> 1, or 0 for the CPU's side to make"
  (declare (type flipper g) (ignorable g))
  0)

(defun gx-host-flush (g)
  "before a register changes: the triangles the host holds drawn with the state they were given in"
  (declare (type flipper g) (ignorable g))
  nil)
