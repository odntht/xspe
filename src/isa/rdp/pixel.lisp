;;;; pixel.lisp - the pixel pipeline: combiner, blender, Z, dither, coverage, the colour and Z images.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [AETHER64] src/rdp/rdp_raster.c ("Memory access", "Z-buffer",
;;;; "Colour combiner", "Blender and dither", "Per-pixel pipeline"),
;;;; translated. A pixel: texture coordinates -> the texture unit
;;;; (tmem.lisp, one texel a cycle) -> the colour combiner (one or two
;;;; cycles of (A - B) * C + D on nine-bit inputs) -> chroma key -> coverage
;;;; and alpha (coverage x alpha, alpha to coverage, the dithered alpha) ->
;;;; the depth test (the 14-bit Z float and its 4-bit depth range, two of
;;;; whose bits are hidden in RDRAM's ninth bits, the four Z modes) -> the
;;;; alpha compare -> the blender ((P * A + M * B) / (A + B) with 5-bit
;;;; weights and the chip's divider; the first of two cycles undivided) ->
;;;; RGB dither (magic square, Bayer, noise) -> the write, with the
;;;; coverage stored next to the colour (a 32-bit pixel's alpha bits; a
;;;; 16-bit pixel's low bit and its two hidden bits). Fill mode writes the
;;;; fill register as it is, copy mode the texels as they are.
;;;;
;;;; The noise (the combiner's NOISE input, dither 2, the dithered alpha
;;;; compare) is a stand-in: no source describes the chip's generator
;;;; ([N64BREW] "Reality Display Processor/Pipeline" names the random
;;;; threshold only; snapper64 and RDP-Timing-Tests do not measure it), so
;;;; PIXEL-NOISE is a formula of ours (NOISE-OF), of the primitive's command
;;;; number and the pixel. A primitive that reads it meets the gap +GAP-NOISE+
;;;; (state.lisp), said one time. The perspective divide is the chip's
;;;; ([PARALLELRDP] perspective.h): times a reciprocal from a table (OVER-W).
;;;;
;;;; LLE: nothing here. The tail (a Set Env Color that follows a fill
;;;; rectangle in 1- or 2-cycle mode with no Sync Pipe between colours the
;;;; rectangle's last pixels) is in exec.lisp; this pipeline draws its
;;;; pieces as any rectangle.

(in-package :isa.rdp)

;;; ---- the colour and Z images ----------------------------------------------------------------

(defun fb-read (rdp x y)
  "the pixel at (X, Y) of the colour image into the blender's memory colour, its alpha the
   coverage stored with it; -> that coverage (7 for an 8-bit image or without image read)"
  (declare (type rdp rdp) (type s32 x y))
  (let* ((px (rdp-px rdp)) (bl (px-bl px))
         (index (+ (* y (px-fb-width px)) x)) (size (px-fb-size px)) (fb (px-fb-addr px))
         (cvg 7))
    (declare (type u8 cvg))
    (set-colour bl (* 4 +bl-mem+) 0 0 0 #xE0)
    (cond ((= size +siz-32+)
           (let* ((a (wrap 32 (+ fb (* index 4))))
                  (v (if (in-rdram rdp a 4) (mem-read 32 (logand a #xFFFFFF)) (beyond rdp))))
             (set-colour-u32 bl (* 4 +bl-mem+) v)
             (setq cvg (ldb (byte 3 5) v))))
          ((= size +siz-8+)
           (let* ((a (wrap 32 (+ fb index))) (v (if (in-rdram rdp a 1) (mem-read 8 (logand a #xFFFFFF)) (beyond rdp))))
             (set-colour bl (* 4 +bl-mem+) v v v #xE0)))
          (t
           (let* ((a (logand (wrap 32 (+ fb (* index 2))) #xFFFFFE))
                  (ok (in-rdram rdp a 2))
                  (v (if ok (mem-read 16 a) (beyond rdp))) (hid (if ok (logand (hid (ash a -1)) 3) 0)))
             (if (= (px-fb-format px) +fmt-rgba+)
                 (set-colour bl (* 4 +bl-mem+) (logand (ash v -8) #xF8) (logand (ash v -3) #xF8)
                             (logand (ash v 2) #xF8) 0)
                 (set-colour bl (* 4 +bl-mem+) (ash v -8) (ash v -8) (ash v -8) 0))
             (setq cvg (logior (ash (logand v 1) 2) hid)))))
    (when (or (not (on (px-image-read px))) (= size +siz-8+))
      (setq cvg 7))
    (setf (aref bl (+ (* 4 +bl-mem+) 3)) (ash cvg 5))
    cvg))

(defun fb-write (rdp x y r g b cvg)
  "colour (R G B) and coverage CVG to (X, Y) of the colour image"
  (declare (type rdp rdp) (type s32 x y) (type s32 r g b) (type u8 cvg))
  (let* ((px (rdp-px rdp)) (index (+ (* y (px-fb-width px)) x)) (size (px-fb-size px)) (fb (px-fb-addr px)))
    (cond ((= size +siz-32+)
           (let ((a (wrap 32 (+ fb (* index 4)))))
             (store16 rdp a (logior (ash r 8) g) (if (logbitp 0 g) 3 0))
             (store16 rdp (wrap 32 (+ a 2)) (logior (ash b 8) (ash cvg 5)) 0)))
          ((= size +siz-8+)
           (store8 rdp (wrap 32 (+ fb index)) r))
          ((= (px-fb-format px) +fmt-rgba+)
           (store16 rdp (wrap 32 (+ fb (* index 2)))
                    (logior (ash (logand r #xF8) 8) (ash (logand g #xF8) 3) (ash (logand b #xF8) -2) (ash cvg -2))
                    (logand cvg 3)))
          (t
           (store16 rdp (wrap 32 (+ fb (* index 2))) (logior (ash r 8) (ash cvg 5)) 0)))
    nil))

(defun fb-fill (rdp x y)
  "fill mode: the fill register as it is, 32 bits for two 16-bit pixels or four 8-bit ones"
  (declare (type rdp rdp) (type s32 x y))
  (let* ((px (rdp-px rdp)) (fill (rdp-fill-color rdp))
         (index (+ (* y (px-fb-width px)) x)) (size (px-fb-size px)) (fb (px-fb-addr px)))
    (cond ((= size +siz-32+)
           (let ((a (wrap 32 (+ fb (* index 4)))))
             (store16 rdp a (ldb (byte 16 16) fill) (if (logbitp 16 fill) 3 0))
             (store16 rdp (wrap 32 (+ a 2)) (ldb (byte 16 0) fill) (if (logbitp 0 fill) 3 0))))
          ((= size +siz-8+)
           (store8 rdp (wrap 32 (+ fb index)) (ldb (byte 8 (* 8 (- 3 (logand index 3)))) fill)))
          (t
           (let ((v (ldb (byte 16 (if (logbitp 0 index) 0 16)) fill)))
             (store16 rdp (wrap 32 (+ fb (* index 2))) v (if (logbitp 0 v) 3 0)))))
    nil))

;;; ---- Z -------------------------------------------------------------------------------------
;;; An entry: a 14-bit float (3-bit exponent, 11-bit mantissa) of the 18-bit depth, then four
;;; bits of depth range: two in the word, two hidden.

(defun z-decompress (v)
  (declare (type u16 v))
  (let ((e (ash v -13)))
    (logand (+ (aref *z-base* e) (ash (ldb (byte 11 2) v) (aref *z-shift* e))) #x3FFFF)))

(defun z-compress (z)
  (declare (type u32 z))
  (let ((e 7))
    (declare (type u8 e))
    (loop for k from 1 below 8 do
      (when (< z (aref *z-base* k))
        (setq e (- k 1))
        (return)))
    (logior (ash e 13) (ash (logand (ash (- z (aref *z-base* e)) (- (aref *z-shift* e))) #x7FF) 2))))

(defun z14-to-z16 (v)
  "Convert an N64 16-bit Z entry V (14-bit float + 2 range bits) to 16-bit unsigned depth."
  (declare (type u16 v))
  (ash (z-decompress v) -2))

(defun z16-to-z14 (v)
  "Convert 16-bit unsigned depth V to an N64 16-bit Z entry (depth range 0)."
  (declare (type u16 v))
  (z-compress (ash v 2)))

(defun rdp-rgba5551-to-rgb565 (v)
  "Convert an N64 16-bit RGBA5551 pixel V to RGB565 (green low bit replicated from bit 4)."
  (declare (type u16 v))
  (texfmt-pack-555-to-565 (ldb (byte 5 11) v) (ldb (byte 5 6) v) (ldb (byte 5 1) v)))

(defun rdp-rgb565-to-rgba5551 (v cvg-bit)
  "Convert a 16-bit RGB565 word V back to N64 RGBA5551 with coverage bit CVG-BIT (0 or 1)."
  (declare (type u16 v) (type u8 cvg-bit))
  (texfmt-rgb565-to-rgba5551 v cvg-bit))

(defun rdp-rgba5551-to-rgb24 (v)
  "Convert an N64 16-bit RGBA5551 pixel V to 24-bit #x00RRGGBB."
  (declare (type u16 v))
  (texfmt-555-to-rgb24 (ldb (byte 5 11) v) (ldb (byte 5 6) v) (ldb (byte 5 1) v)))

(defun log2-16 (v)
  (declare (type u32 v))
  (logior (if (/= (logand v #xFF00) 0) 8 0) (if (/= (logand v #xF0F0) 0) 4 0)
          (if (/= (logand v #xCCCC) 0) 2 0) (if (/= (logand v #xAAAA) 0) 1 0)))

(defun normalize-dz (sum)
  "the power of two at or above a depth range, as the chip rounds it"
  (declare (type u32 sum))
  (cond ((/= (logand sum #xC000) 0) #x8000)
        ((= (logand sum #xFFFF) 0) 1)
        ((= sum 1) 3)
        (t (let ((r 0))
             (declare (type u32 r))
             (loop for k from 13 downto 0 do
               (when (logbitp k sum) (setq r (ash 1 (+ k 1))) (return)))
             r))))

(defun top-bit16 (v)
  (declare (type u32 v))
  (let ((r 0))
    (declare (type u32 r))
    (loop for k from 15 downto 0 do
      (when (logbitp k v) (setq r (ash 1 k)) (return)))
    r))

(defun z-test (rdp x y sz memcvg)
  "the depth test of depth SZ at (X, Y): PX-ZPASS (draw), PX-ZBLEND (the blender mixes with
   memory: blending forced, or an antialiased pixel that does not complete its coverage and is
   not in front), PX-ZWRAPPED (the coverage overflowed), the blender's weight shifts PX-ZSA and
   PX-ZSB from the depth ranges; Z mode interpenetrating may scale PX-CVG"
  (declare (type rdp rdp) (type s32 x y) (type u32 sz) (type u8 memcvg))
  (let* ((px (rdp-px rdp)) (cvg (px-cvg px))
         (overflow (logbitp 3 (+ memcvg cvg)))
         (plain (bool (or (on (px-force-blend px)) (and (not overflow) (on (px-antialias px)))))))
    (setf (px-zpass px) 1 (px-zwrapped px) (bool overflow) (px-zsa px) 0 (px-zsb px) 0)
    (unless (on (px-z-cmp px))
      (setf (px-zblend px) plain)
      (return-from z-test nil))
    (let ((a (logand (wrap 32 (+ (px-z-addr px) (* (+ (* y (px-fb-width px)) x) 2))) #xFFFFFE)))
      (unless (in-rdram rdp a 2)
        (rdp-gap rdp +gap-beyond+)
        (setf (px-zblend px) plain)
        (return-from z-test nil))
      (let* ((zval (mem-read 16 a)) (hid (logand (hid (ash a -1)) 3))
             (oz (z-decompress zval))
             (rawdz (logior (ash (logand zval 3) 2) hid))
             (dzmem (ash 1 rawdz))
             (dzenc (px-dzenc px))
             (coplanar nil)
             (precision (ldb (byte 3 13) zval)))
        (declare (type u32 dzmem))
        (setf (px-zsa px) (max 0 (min 4 (- dzenc rawdz))) (px-zsb px) (max 0 (min 4 (- rawdz dzenc))))
        (when (< precision 3)
          (if (/= dzmem #x8000)
              (let ((least (ash 16 (- precision))))
                (setq dzmem (max least (ash dzmem 1))))
              (setq coplanar t dzmem #xFFFF)))
        (let* ((dzraw (top-bit16 (logand (logior (px-dzpix px) dzmem) #xFFFF)))
               (dznew (ash dzraw 3))
               (farther (or coplanar (>= (+ sz dznew) oz)))
               (infront (< sz oz))
               (nearer (or coplanar (<= (- sz dznew) oz)))
               (zmax (= oz #x3FFFF)))
          (setf (px-zblend px)
                (bool (or (on (px-force-blend px)) (and (not overflow) (on (px-antialias px)) farther))))
          (case (px-z-mode px)
            (0 (setf (px-zpass px) (bool (or zmax (if overflow infront nearer)))))
            (1 (if (or (not infront) (not farther) (not overflow))
                   (setf (px-zpass px) (bool (or zmax (if overflow infront nearer))))
                   (let* ((enc (log2-16 (logand dzraw #xFFFF)))
                          (coeff (logand (- (ash oz (- enc)) (ash sz (- enc))) 15)))
                     (setf (px-cvg px) (logand (ash (* coeff cvg) -3) 15)))))
            (2 (setf (px-zpass px) (bool (or infront zmax))))
            (t (setf (px-zpass px) (bool (and farther nearer (not zmax))))))
          nil)))))

(defun z-write (rdp x y sz)
  (declare (type rdp rdp) (type s32 x y) (type u32 sz))
  (let* ((px (rdp-px rdp)) (enc (px-dzenc px)))
    (store16 rdp (wrap 32 (+ (px-z-addr px) (* (+ (* y (px-fb-width px)) x) 2)))
             (logior (z-compress (logand sz #x3FFFF)) (ash enc -2)) (logand enc 3))))

;;; ---- the colour combiner ---------------------------------------------------------------------
;;; (A - B) * C + D on nine-bit inputs: A, B and D are 0..255 with headroom to 17Fh and wrap to
;;; negative from 180h; C is plainly signed; one is 100h.

(defmacro ext9 (v)
  `(let ((x (logand ,v #x1FF))) (if (= (logand x #x180) #x180) (- x #x200) x)))

(defun combine (rdp cyc)
  "one combiner cycle into the bank's +CC-OUT+: colour as the 17-bit sum (eight fraction bits,
   which only the chroma key sees), alpha as nine bits"
  (declare (type rdp rdp) (type u8 cyc))
  (let* ((px (rdp-px rdp)) (cc (px-cc px)) (mux (px-mux px)) (m (* 8 cyc))
         (a (* 4 (aref mux m))) (b (* 4 (aref mux (+ m 1)))) (c (* 4 (aref mux (+ m 2)))) (d (* 4 (aref mux (+ m 3))))
         (o (* 4 +cc-out+)))
    (dotimes (ch 3)
      (setf (aref cc (+ o ch))
            (logand (+ (* (- (ext9 (aref cc (+ a ch))) (ext9 (aref cc (+ b ch)))) (sign9 (aref cc (+ c ch))))
                       (ash (ext9 (aref cc (+ d ch))) 8) #x80)
                    #x1FFFF)))
    (let ((aa (+ (* 4 (aref mux (+ m 4))) 3)) (ab (+ (* 4 (aref mux (+ m 5))) 3))
          (ac (+ (* 4 (aref mux (+ m 6))) 3)) (ad (+ (* 4 (aref mux (+ m 7))) 3)))
      (setf (aref cc (+ o 3))
            (logand (ash (+ (* (- (ext9 (aref cc aa)) (ext9 (aref cc ab))) (sign9 (aref cc ac)))
                            (ash (ext9 (aref cc ad)) 8) #x80)
                         -8)
                    #x1FF)))
    nil))

;;; ---- the blender and dither ------------------------------------------------------------------

(defmacro blend-source (bm k sel last)
  "the blender bank's place of the colour P (SEL 0) or M (SEL 2) of cycle LAST selects"
  `(let ((x (aref ,bm (+ ,k ,sel))))
     (* 4 (if (= x 0) (if (on ,last) +bl-blended+ +bl-pixel+) (+ x 1)))))

(defun blend-cycle (rdp cyc divide out)
  "(P * a + M * b) / (a + b) with five-bit weights into the blender's bank at OUT; with
   blending forced the sum is taken as 32, otherwise the chip divides (DIVIDE)"
  (declare (type rdp rdp) (type u8 cyc divide out))
  (let* ((px (rdp-px rdp)) (bl (px-bl px)) (bm (px-blm px)) (k (* 4 cyc))
         (sela (aref bm (+ k 1))) (selb (aref bm (+ k 3)))
         (p (blend-source bm k 0 cyc))
         (mm (blend-source bm k 2 cyc))
         (fa (case sela
               (0 (aref bl (+ (* 4 +bl-pixel+) 3)))
               (1 (aref bl (+ (* 4 +bl-fog+) 3)))
               (2 (px-shade-a px))
               (t 0)))
         (fb (case selb
               (0 (logand (lognot fa) #xFF))
               (1 (aref bl (+ (* 4 +bl-mem+) 3)))
               (2 #xFF)
               (t 0)))
         (wa (ash fa -3)) (wb (ash fb -3)))
    (declare (type s32 wa wb))
    (when (= selb 1)
      (setq wa (logand (ash wa (- (px-zsa px))) #x3C)
            wb (logior (ash wb (- (px-zsb px))) 3)))
    (let ((mulb (+ wb 1)))
      (dotimes (ch 3)
        (let ((v (+ (* (aref bl (+ p ch)) wa) (* (aref bl (+ mm ch)) mulb))))
          (setf (aref bl (+ out ch))
                (if (on divide)
                    (let ((sum (ash (+ (logand wa (lognot 3)) (logand wb (lognot 3)) 4) 9)))
                      (aref *blend-div* (logand (logior sum (logand (ash v -2) #x7FF)) #x7FFF)))
                    (logand (ash v -5) #xFF)))))
      nil)))

(defmacro dither-channel (v d)
  "colour stored in five bits a channel: round up to the next step when the dither value
   exceeds the bits dropped"
  `(let ((x ,v))
     (if (> (logand x 7) ,d) (if (> x 247) 255 (+ (logand x #xF8) 8)) x)))

(defmacro noise-of (seq x y)
  "STAND-IN (+GAP-NOISE+): twelve bits of noise for the pixel (X, Y) of the primitive SEQ. A formula of our own, since no
   source describes the chip's generator: two halves of twelve bits that are mixed into each other four times, so that
   no two pixels of an image of 4096 by 4096 give the same two halves. No number in it reaches 2^24: a GPU that counts in
   floats has it exactly"
  `(let* ((a (logand (+ ,x (* 256 (logand ,seq 15))) 4095)) (b (logand (+ ,y (* 16 (logand (ash ,seq -4) 255))) 4095))
          (c (logand (+ a (ash (* b 2917) -5)) 4095)) (d (logand (+ b (ash (* c 3461) -5) (ash (* c c) -7)) 4095))
          (e (logand (+ c (ash (* d 3793) -5)) 4095)))
     (logand (+ d (ash (* e 2621) -5) (ash (* e e) -7)) 4095)))
;; what each reader of the noise takes of them
(defmacro noise-combiner (n) `(logior (* 64 (logand ,n 7)) #x20))
(defmacro noise-colour (n) "three bits each for R, G and B" `(logand ,n #x1FF))
(defmacro noise-alpha (n) `(ash ,n -9))
(defmacro noise-threshold (n) `(logand ,n 255))

(defun pixel-noise (seq x y)
  (declare (type u32 seq) (type s32 x y))
  (let ((u (logand x 4095)) (v (logand y 4095)))
    (declare (type u32 u v))
    (noise-of seq u v)))

;;; ---- one pixel -------------------------------------------------------------------------------

(defun correct-attributes (rdp mask cvg)
  "shade and depth as the pipeline sees them: at the pixel's corner when it is fully covered,
   otherwise moved to its first covered sample; the shade into the bank, -> the depth"
  (declare (type rdp rdp) (type u8 mask cvg))
  (let* ((px (rdp-px rdp)) (fr (px-fr px)) (cc (px-cc px)) (o (* 4 +cc-shade+))
         (sz (aref fr 7)))
    (declare (type s32 sz))
    (if (= cvg 8)
        (progn
          (dotimes (k 4) (setf (aref cc (+ o k)) (aref *clamp9* (logand (ash (aref fr k) -2) #x1FF))))
          (setq sz (ash sz -3)))
        (let ((ox (aref *cvg-offx* mask)) (oy (aref *cvg-offy* mask)) (cdx (px-c-dx px)) (cdy (px-c-dy px)))
          (dotimes (k 4)
            (setf (aref cc (+ o k))
                  (aref *clamp9* (logand (ash (+ (ash (aref fr k) 2) (* ox (aref cdx k)) (* oy (aref cdy k))) -4)
                                         #x1FF))))
          (setq sz (ash (+ (ash sz 2) (* ox (aref cdx 4)) (* oy (aref cdy 4))) -5))))
    (case (ldb (byte 2 17) sz)
      (2 #x3FFFF)
      (3 0)
      (t (logand sz #x3FFFF)))))

(defun over-w (c w)
  "S or T over W, 16 bits with a sign each, as the chip divides ([PARALLELRDP] perspective.h): W shifted up to its highest
   bit, the reciprocal of its next six bits and on a straight line to the next by the eight below them, the product
   shifted back and held to 16 bits. Where W is not above 0 it is the most there is"
  (declare (type s32 c w))
  (if (<= w 0)
      #x7FFF
      (let* ((up (- 15 (integer-length w))) (n (logand (ash w up) #x3FFF)) (i (ash n -8)) (p (aref *reciprocal* i))
             (by (+ p (ash (* (- (aref *reciprocal* (+ i 1)) p) (logand n 255)) -8))))
        (declare (type s32 up n i p by))
        (max -32768 (min 32767 (ash (* c by) (- up 13)))))))

(defmacro cc-ref (cc colour ch) `(aref ,cc (+ (* 4 ,colour) ,ch)))

(defun swap-texels (cc)
  "the two texels trade places (two-cycle mode's second cycle)"
  (declare (type (simple-array (signed-byte 32) (88)) cc))
  (dotimes (ch 4)
    (let ((a (cc-ref cc +cc-tex0+ ch)) (sa (cc-ref cc +cc-tex0-a+ ch)))
      (setf (cc-ref cc +cc-tex0+ ch) (cc-ref cc +cc-tex1+ ch) (cc-ref cc +cc-tex1+ ch) a
            (cc-ref cc +cc-tex0-a+ ch) (cc-ref cc +cc-tex1-a+ ch) (cc-ref cc +cc-tex1-a+ ch) sa)))
  nil)

(defun shade-pixel (rdp x y mask)
  "pixel (X, Y) of a 1- or 2-cycle primitive, its attributes in PX-FR, its coverage MASK"
  (declare (type rdp rdp) (type s32 x y) (type u8 mask))
  (let* ((px (rdp-px rdp)) (cc (px-cc px)) (bl (px-bl px)) (fr (px-fr px)) (seq (px-seq px))
         (two (= (px-cycle px) +cycle-2+)) (noise (if (on (px-noisy px)) (pixel-noise seq x y) 0))
         (cvg (aref *cvg-count* mask)) (cvbit (logbitp 7 mask))
         (sz (correct-attributes rdp mask cvg)))
    (declare (type u32 sz) (type u8 cvg))
    ;; the combiner's per-pixel inputs start at 0 ([AETHER64]'s cc_in): COMBINED in 1-cycle
    ;; mode, the texels without texture, the "previous texel" the convert unit reads
    (dotimes (k 4)
      (setf (cc-ref cc +cc-combined+ k) 0 (cc-ref cc +cc-tex0+ k) 0 (cc-ref cc +cc-tex1+ k) 0))
    (splat cc (* 4 +cc-combined-a+) 0)
    (splat cc (* 4 +cc-tex0-a+) 0)
    (splat cc (* 4 +cc-tex1-a+) 0)
    (splat cc (* 4 +cc-noise+) (noise-combiner noise))
    (splat cc (* 4 +cc-shade-a+) (cc-ref cc +cc-shade+ 3))
    (when (on (px-z-prim px))
      (setq sz (ash (logand (rdp-prim-z rdp) #x7FFF) 3)))
    ;; the texels: the texture unit works for every pixel, whether the primitive brought
    ;; coordinates or not (without them S, T and W are 0: Ocarina of Time's tunic lapels take
    ;; one texel, [AETHER64])
    (progn
      (let* ((s (aref fr 4)) (tt (aref fr 5)) (w (aref fr 6)) (persp (on (px-persp px))))
        (declare (type s32 s tt w))
        (setq s (if persp (over-w s w) (sext 16 s)) tt (if persp (over-w tt w) (sext 16 tt)))
        (tex-pipeline rdp (px-tile px) s tt 0 +cc-tex0+ +cc-tex0+)
        (if two
            (tex-pipeline rdp (+ (px-tile px) 1) s tt 1 +cc-tex0+ +cc-tex1+)
            (dotimes (ch 4) (setf (cc-ref cc +cc-tex1+ ch) (cc-ref cc +cc-tex0+ ch))))
        (splat cc (* 4 +cc-tex0-a+) (cc-ref cc +cc-tex0+ 3))
        (splat cc (* 4 +cc-tex1-a+) (cc-ref cc +cc-tex1+ 3))))
    ;; dither values: one for the colour, one added to alpha
    (let* ((index (logior (ash (logand y 3) 2) (logand x 3)))
           (rgbd (px-rgb-dither px))
           (pattern (if (or (= rgbd 0) (= rgbd 2)) (aref *magic* index) (aref *bayer* index)))
           (cdith (case rgbd (0 pattern) (1 pattern) (2 (noise-colour noise)) (t 7)))
           (adith (case (px-alpha-dither px)
                    (0 pattern) (1 (logand (lognot pattern) 7)) (2 (noise-alpha noise)) (t 0)))
           (first-alpha 0) (keyalpha 0) (compare-alpha 0) (scaled 0))
      (declare (type s32 first-alpha keyalpha compare-alpha scaled))
      ;; the combiner: in two-cycle mode the second cycle sees the first's result as
      ;; COMBINED, and the two texels trade places; one-cycle mode uses the second's mux
      (when two
        (splat cc 0 0)
        (splat cc (* 4 +cc-combined-a+) 0)
        (combine rdp 0)
        (setq first-alpha (cc-ref cc +cc-out+ 3))
        (set-colour cc 0 (ash (cc-ref cc +cc-out+ 0) -8) (ash (cc-ref cc +cc-out+ 1) -8)
                    (ash (cc-ref cc +cc-out+ 2) -8) first-alpha)
        (splat cc (* 4 +cc-combined-a+) first-alpha)
        (swap-texels cc))
      (combine rdp 1)
      ;; chroma key: alpha becomes how far the combiner's output is inside the key (per channel
      ;; width * 16 less the 17-bit magnitude, the smallest wins), and the colour that goes on
      ;; is the combiner's A input, not its output
      (if (on (px-key px))
          (let ((ka (* 4 (aref (px-mux px) 8))))
            (setq keyalpha #x7FFFFFFF)
            (dotimes (k 3)
              (let ((v (sext 17 (cc-ref cc +cc-out+ k))))
                (declare (type s32 v))
                (when (> v 0)
                  (setq v (if (= (logand v 15) 8) (- #x10 v) (- v))))
                (setq v (+ v (ash (logand (aref (rdp-key-width rdp) k) #xFFF) 4)))
                (when (< v keyalpha) (setq keyalpha v))))
            (setq keyalpha (max 0 (min #xFF keyalpha)))
            (set-colour bl 0 (aref *clamp9* (logand (aref cc ka) #x1FF))
                        (aref *clamp9* (logand (aref cc (+ ka 1)) #x1FF))
                        (aref *clamp9* (logand (aref cc (+ ka 2)) #x1FF)) 0))
          (set-colour bl 0 (aref *clamp9* (ash (cc-ref cc +cc-out+ 0) -8)) (aref *clamp9* (ash (cc-ref cc +cc-out+ 1) -8))
                      (aref *clamp9* (ash (cc-ref cc +cc-out+ 2) -8)) 0))
      (let ((pa (aref *clamp9* (cc-ref cc +cc-out+ 3))))
        (setf (aref bl 3) (if (= pa #xFF) #x100 pa)))
      ;; coverage and alpha: coverage x alpha scales the coverage by the combiner's alpha
      ;; (cut-out textures drop their transparent texels so); alpha from coverage replaces the
      ;; alpha the compare and the blender see. In two-cycle mode the compare is fed from the
      ;; first cycle, the same way but never replaced by the key.
      (when (and two (on (px-alpha-cmp px)))
        (let ((a (aref *clamp9* first-alpha)))
          (declare (type s32 a))
          (when (= a #xFF) (setq a #x100))
          (if (not (on (px-alpha-cvg px)))
              (progn (setq a (+ a adith)) (when (logbitp 8 a) (setq a #xFF)))
              (setq a (min #xFF (if (on (px-cvg-x-alpha px)) (ash (+ (* a cvg) 4) -3) (ash cvg 5)))))
          (setq compare-alpha a)))
      (when (on (px-cvg-x-alpha px))
        (setq scaled (ash (+ (* (aref bl 3) cvg) 4) -3)
              cvg (logand (ash scaled -5) 15)))
      (if (not (on (px-alpha-cvg px)))
          (if (on (px-key px))
              (setf (aref bl 3) keyalpha)
              (let ((a (+ (aref bl 3) adith))) (setf (aref bl 3) (if (logbitp 8 a) #xFF a))))
          (setf (aref bl 3) (min #xFF (if (on (px-cvg-x-alpha px)) scaled (ash cvg 5)))))
      (let ((sa (+ (cc-ref cc +cc-shade+ 3) adith)))
        ;; the dithered shade alpha, for the blender's A input
        (setf (px-shade-a px) (if (logbitp 8 sa) #xFF sa)))
      (let ((memcvg (fb-read rdp x y)))
        (setf (px-cvg px) cvg)
        (z-test rdp x y sz memcvg)
        (setq cvg (px-cvg px))
        (unless (on (px-zpass px)) (return-from shade-pixel nil))
        (when (on (px-alpha-cmp px))
          (let ((threshold (if (on (px-dither-alpha px))
                               (noise-threshold noise)
                               (ldb (byte 8 0) (rdp-blend rdp)))))
            (when (< (if two compare-alpha (aref bl 3)) threshold)
              (return-from shade-pixel nil))))
        (unless (if (on (px-antialias px)) (/= cvg 0) cvbit)
          (return-from shade-pixel nil))
        ;; the blender: the first of two cycles always blends, undivided; the last (the only
        ;; one in one-cycle mode) blends when asked to, or passes a colour straight through
        (let* ((last (if two 1 0)) (bm (px-blm px)) (r 0) (g 0) (b 0))
          (declare (type s32 r g b))
          (when two
            (blend-cycle rdp 0 0 (* 4 +bl-blended+))
            (setf (aref bl (+ (* 4 +bl-blended+) 3)) (aref bl 3)))
          (let ((k (* 4 last)))
            (if (or (not (on (px-color-on-cvg px))) (on (px-zwrapped px)))
                (let ((opaque (and (on (px-partial-reject px)) (>= (aref bl 3) #xFF))))
                  (if (or (not (on (px-zblend px))) opaque)
                      (let ((p (blend-source bm k 0 last)))
                        (setq r (aref bl p) g (aref bl (+ p 1)) b (aref bl (+ p 2))))
                      (progn
                        (blend-cycle rdp last (bool (not (on (px-force-blend px)))) (* 4 +bl-out+))
                        (setq r (cc-ref bl +bl-out+ 0) g (cc-ref bl +bl-out+ 1) b (cc-ref bl +bl-out+ 2)))))
                (let ((m (blend-source bm k 2 last)))
                  (setq r (aref bl m) g (aref bl (+ m 1)) b (aref bl (+ m 2))))))
          (setq r (logand r #xFF) g (logand g #xFF) b (logand b #xFF))
          (let ((rgbd (px-rgb-dither px)))
            (cond ((= rgbd 2)
                   (setq r (dither-channel r (logand cdith 7)) g (dither-channel g (logand (ash cdith -3) 7))
                         b (dither-channel b (logand (ash cdith -6) 7))))
                  ((/= rgbd 3)
                   (setq r (dither-channel r cdith) g (dither-channel g cdith) b (dither-channel b cdith)))))
          ;; the coverage stored with the pixel
          (let ((final (case (px-cvg-dest px)
                         (0 (let ((f (if (on (px-zblend px)) (+ cvg memcvg) (- cvg 1))))
                              (if (logbitp 3 f) 7 (logand f 7))))
                         (1 (logand (+ cvg memcvg) 7))
                         (2 7)
                         (t memcvg))))
            (fb-write rdp x y r g b final)
            (when (on (px-z-upd px))
              (z-write rdp x y sz))
            (setf (rdp-pixels rdp) (wrap 64 (+ (rdp-pixels rdp) 1)))))))
    nil))
