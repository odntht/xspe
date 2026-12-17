;;;; vtx.lisp - GX's vertices: their size and attributes, the transform to the screen, the colour channels, texture coordinates.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A draw's vertices come in the stream one after another, each attribute
;;;; where the vertex descriptor (CP 50h, 60h) says: absent (0), in the
;;;; vertex (1), or an 8-bit (2) or 16-bit (3) index into its array (CP A0h +
;;;; n the base, B0h + n the stride; arrays 0 position, 1 normal, 2 and 3 the
;;;; colours, 4-11 the texture coordinates). In order: the position matrix
;;;; index (CP 50h bit 0), the eight texture matrix indices (bits 1-8), the
;;;; position (9-10), the normal (11-12), colour 0 (13-14) and 1 (15-16),
;;;; texture coordinates 0-7 (CP 60h, two bits each). The draw's vertex format
;;;; n (CP 70h, 80h, 90h + n) gives each one's count, type and fractional bits
;;;; ([LIBOGC] gx.c __SETVCDFMT: position count bit 0, type 1-3, shift 4-8;
;;;; normal 9, 10-12, NBT3 31; colours 13, 14-16 and 17, 18-20; texture 0
;;;; 21, 22-24, 25-29; texture 1-4 in 80h, 4-7 in 90h). Types: u8 s8 u16 s16
;;;; f32, a value v / 2^shift; colours RGB565, RGB888, RGB888x, RGBA4444,
;;;; RGBA6666, RGBA8888; normals s8 / 64, s16 / 16384, f32.
;;;;
;;;; The transform ([LIBOGC] GX_LoadPosMtxImm, GX_LoadProjectionMtx,
;;;; GX_SetViewportJitter): the position by the 3 x 4 matrix whose rows start
;;;; at XF word 4 * index (the vertex's index, or XF 1018h bits 0-5); then the
;;;; projection (XF 1020h-1025h, 1026h 0 perspective: x p0 + z p1, y p2 + z
;;;; p3, z p4 + p5, w -z; 1 orthographic: x p0 + p1, y p2 + p3, z p4 + p5, w
;;;; 1); then the viewport (101Ah-101Fh: x, y, z scale, x, y, z offset): the
;;;; screen's x = x / w * scale + offset - 342, y likewise, depth z / w * scale
;;;; + offset in 24-bit units.
;;;;
;;;; The colour channels (XF 1009h their count, 100Eh-100Fh colour 0 and 1,
;;;; 1010h-1011h alpha 0 and 1: bit 0 the material from the vertex, else from
;;;; the material register 100Ch-100Dh; bit 1 lighting): unlit, the material
;;;; colour; lit, a gap (+gap-lighting+). A vertex with no colour gives white.
;;;;
;;;; Texture coordinates (XF 103Fh their count, 1040h + n: bit 1 a 3 x 4
;;;; matrix (STQ), bit 2 the input ABC1 (else AB11), bits 4-6 the kind, 7-11
;;;; the source row: 0 the position, 1 the normal, 2 the colours, 5-12
;;;; texture coordinate 0-7): the regular kind by the matrix at 4 * index (the
;;;; vertex's, or XF 1018h bits 6-29 for 0-3 and 1019h for 4-7); kinds 2 and 3
;;;; the channel's red and green; then, with dual texturing (XF 1012h bit 0),
;;;; normalized when 1050h + n bit 8 says so and by the post matrix at 500h +
;;;; 4 (bits 0-5).

(in-package :isa.gx)

(defun comp-bytes (type) (declare (type (unsigned-byte 3) type)) (case type ((0 1) 1) ((2 3) 2) (t 4)))
(defun color-bytes (type) (declare (type (unsigned-byte 3) type)) (case type ((0 3) 2) ((1 4) 3) (t 4)))

(defun vat-a (g vat) (declare (type flipper g) (type (unsigned-byte 3) vat)) (cpr g (+ #x70 vat)))
(defun vat-b (g vat) (declare (type flipper g) (type (unsigned-byte 3) vat)) (cpr g (+ #x80 vat)))
(defun vat-c (g vat) (declare (type flipper g) (type (unsigned-byte 3) vat)) (cpr g (+ #x90 vat)))

(defun tex-format (g vat n)
  "texture coordinate N's count (bit 0), type (bits 1-3) and shift (bits 4-8) in vertex format VAT"
  (declare (type flipper g) (type (unsigned-byte 3) vat n))
  (let ((a (vat-a g vat)) (b (vat-b g vat)) (c (vat-c g vat)))
    (declare (type u32 a b c))
    (case n
      (0 (ldb (byte 9 21) a))
      (1 (ldb (byte 9 0) b))
      (2 (ldb (byte 9 9) b))
      (3 (ldb (byte 9 18) b))
      (4 (logior (ldb (byte 4 27) b) (ash (ldb (byte 5 0) c) 4)))
      (5 (ldb (byte 9 5) c))
      (6 (ldb (byte 9 14) c))
      (t (ldb (byte 9 23) c)))))

(defun attr-type (g attr)
  "the descriptor's type of attribute ATTR: 0 position, 1 normal, 2 3 the colours, 4-11 texture"
  (declare (type flipper g) (type (unsigned-byte 4) attr))
  (if (< attr 4)
      (ldb (byte 2 (+ 9 (* 2 attr))) (cpr g #x50))
      (ldb (byte 2 (* 2 (- attr 4))) (cpr g #x60))))

(defun direct-bytes (g vat attr)
  "the bytes attribute ATTR takes in the vertex when it is there whole"
  (declare (type flipper g) (type (unsigned-byte 3) vat) (type (unsigned-byte 4) attr))
  (let ((a (vat-a g vat)))
    (declare (type u32 a))
    (case attr
      (0 (* (+ 2 (ldb (byte 1 0) a)) (comp-bytes (ldb (byte 3 1) a))))
      (1 (* (if (logbitp 9 a) 9 3) (comp-bytes (ldb (byte 3 10) a))))
      (2 (color-bytes (ldb (byte 3 14) a)))
      (3 (color-bytes (ldb (byte 3 18) a)))
      (t (let ((f (tex-format g vat (- attr 4))))
           (declare (type (unsigned-byte 9) f))
           (* (+ 1 (ldb (byte 1 0) f)) (comp-bytes (ldb (byte 3 1) f))))))))

(defun attr-bytes (g vat attr)
  (declare (type flipper g) (type (unsigned-byte 3) vat) (type (unsigned-byte 4) attr))
  (let ((nbt3 (and (= attr 1) (logbitp 9 (vat-a g vat)) (logbitp 31 (vat-a g vat)))))
    (case (attr-type g attr)
      (0 0)
      (1 (direct-bytes g vat attr))
      (2 (if nbt3 3 1))
      (t (if nbt3 6 2)))))

(defun vertex-bytes (g vat)
  "a vertex's bytes in the stream for vertex format VAT"
  (declare (type flipper g) (type (unsigned-byte 3) vat))
  (let ((n (logcount (ldb (byte 9 0) (cpr g #x50)))))
    (declare (type u32 n))
    (dotimes (attr 12)
      (setq n (+ n (attr-bytes g vat attr))))
    n))

;;; Reading an attribute: from the vertex's bytes (BUF) at offset A, or from memory at A (MEM 1)

(defun vbyte (g mem a)
  (declare (type flipper g) (type (unsigned-byte 1) mem) (type u32 a))
  (if (= mem 1) (gx-read8 g a) (aref (fl-buf g) (logand a 255))))

(defun vword (g mem a n)
  "N big-endian bytes at A"
  (declare (type flipper g) (type (unsigned-byte 1) mem) (type u32 a) (type (unsigned-byte 3) n))
  (let ((v 0))
    (declare (type u32 v))
    (dotimes (i n) (setq v (wrap 32 (logior (ash v 8) (vbyte g mem (+ a i))))))
    v))

(defun vcomp (g mem a type shift)
  "a component of TYPE (u8 s8 u16 s16 f32) at A, divided by 2^SHIFT"
  (declare (type flipper g) (type (unsigned-byte 1) mem) (type u32 a) (type (unsigned-byte 3) type)
           (type (unsigned-byte 5) shift))
  (let ((scale (/ 1.0 (float (ash 1 shift) 1.0))))
    (declare (type single-float scale))
    (case type
      (0 (* (float (vbyte g mem a) 1.0) scale))
      (1 (* (float (sext 8 (vbyte g mem a)) 1.0) scale))
      (2 (* (float (vword g mem a 2) 1.0) scale))
      (3 (* (float (sext 16 (vword g mem a 2)) 1.0) scale))
      (t (bits-f32 (vword g mem a 4))))))

(defun vcolor (g mem a type)
  "a colour of TYPE at A as #xRRGGBBAA"
  (declare (type flipper g) (type (unsigned-byte 1) mem) (type u32 a) (type (unsigned-byte 3) type))
  (case type
    (0 (rgb565 (vword g mem a 2)))
    (1 (logior (ash (vword g mem a 3) 8) #xFF))
    (2 (logior (logand (vword g mem a 4) #xFFFFFF00) #xFF))
    (3 (let ((v (vword g mem a 2)))
         (declare (type u32 v))
         (rgba (* 17 (ldb (byte 4 12) v)) (* 17 (ldb (byte 4 8) v)) (* 17 (ldb (byte 4 4) v)) (* 17 (ldb (byte 4 0) v)))))
    (4 (let ((v (vword g mem a 3)))
         (declare (type u32 v))
         (rgba (x6 (ldb (byte 6 18) v)) (x6 (ldb (byte 6 12) v)) (x6 (ldb (byte 6 6) v)) (x6 (ldb (byte 6 0) v)))))
    (t (vword g mem a 4))))

(defun attr-place (g attr at)
  "where attribute ATTR's data is: (values memory-flag address) packed as address + 2^32 * flag,
   the vertex's bytes at AT for a direct one, its array's element for an indexed one"
  (declare (type flipper g) (type (unsigned-byte 4) attr) (type u32 at))
  (case (attr-type g attr)
    (1 at)
    (2 (+ #x100000000 (+ (cpr g (+ #xA0 attr)) (* (aref (fl-buf g) (logand at 255)) (cpr g (+ #xB0 attr))))))
    (t (+ #x100000000 (+ (cpr g (+ #xA0 attr)) (* (vword g 0 at 2) (cpr g (+ #xB0 attr))))))))

(defun mtx-dot (g row x y z w)
  "XF row ROW (four words) times (X Y Z W)"
  (declare (type flipper g) (type u32 row) (type single-float x y z w))
  (+ (* (xf-float g row) x) (* (xf-float g (+ row 1)) y) (* (xf-float g (+ row 2)) z) (* (xf-float g (+ row 3)) w)))

(defun channel-color (g c vtx)
  "colour channel C (0 or 1) of a vertex whose colour is VTX"
  (declare (type flipper g) (type (unsigned-byte 1) c) (type u32 vtx))
  (let* ((cc (xr g (+ #x100E c))) (ac (xr g (+ #x1010 c))) (mat (xr g (+ #x100C c)))
         (rgb (if (logbitp 0 cc) vtx mat)) (a (if (logbitp 0 ac) vtx mat)))
    (declare (type u32 cc ac mat rgb a))
    (when (or (logbitp 1 cc) (logbitp 1 ac)) (gx-gap g +gap-lighting+))
    (logior (logand rgb #xFFFFFF00) (logand a #xFF))))

(defun gx-vertex (g vat slot)
  "the vertex in BUF, of vertex format VAT, transformed into SLOT"
  (declare (type flipper g) (type (unsigned-byte 3) vat) (type (unsigned-byte 2) slot))
  (let* ((vcd (cpr g #x50)) (a (vat-a g vat)) (at 0)
         (pmi (ldb (byte 6 0) (xr g #x1018)))
         (tmi (fl-tmi g)) (ts (fl-ts g))
         (px 0.0) (py 0.0) (pz 0.0) (col0 #xFFFFFFFF) (col1 #xFFFFFFFF))
    (declare (type u32 vcd a at) (type (unsigned-byte 6) pmi) (type single-float px py pz) (type u32 col0 col1))
    (dotimes (i 16) (setf (aref ts i) 0.0))
    ;; the texture matrices' indices from XF 1018h-1019h, then the vertex's own
    (dotimes (n 8)
      (setf (aref tmi n) (if (< n 4) (ldb (byte 6 (+ 6 (* 6 n))) (xr g #x1018)) (ldb (byte 6 (* 6 (- n 4))) (xr g #x1019)))))
    (when (logbitp 0 vcd) (setq pmi (ldb (byte 6 0) (aref (fl-buf g) 0)) at 1))
    (dotimes (n 8)
      (when (logbitp (+ 1 n) vcd)
        (setf (aref tmi n) (ldb (byte 6 0) (aref (fl-buf g) (logand at 255))))
        (setq at (+ at 1))))
    ;; the position
    (when (/= (attr-type g 0) 0)
      (let* ((p (attr-place g 0 at)) (mem (ldb (byte 1 32) p)) (pa (ldb (byte 32 0) p))
             (type (ldb (byte 3 1) a)) (shift (ldb (byte 5 4) a)) (step (comp-bytes type)))
        (declare (type u64 p) (type (unsigned-byte 1) mem) (type u32 pa step) (type (unsigned-byte 3) type)
                 (type (unsigned-byte 5) shift))
        (setq px (vcomp g mem pa type shift) py (vcomp g mem (+ pa step) type shift))
        (when (logbitp 0 a) (setq pz (vcomp g mem (+ pa (* 2 step)) type shift)))))
    (setq at (+ at (attr-bytes g vat 0) (attr-bytes g vat 1)))
    ;; the colours
    (dotimes (c 2)
      (when (/= (attr-type g (+ 2 c)) 0)
        (let* ((p (attr-place g (+ 2 c) at))
               (v (vcolor g (ldb (byte 1 32) p) (ldb (byte 32 0) p) (ldb (byte 3 (if (= c 0) 14 18)) a))))
          (declare (type u64 p) (type u32 v))
          (if (= c 0) (setq col0 v) (setq col1 v))))
      (setq at (+ at (attr-bytes g vat (+ 2 c)))))
    ;; the texture coordinates as the vertex has them
    (dotimes (n 8)
      (when (/= (attr-type g (+ 4 n)) 0)
        (let* ((p (attr-place g (+ 4 n) at)) (f (tex-format g vat n))
               (mem (ldb (byte 1 32) p)) (pa (ldb (byte 32 0) p))
               (type (ldb (byte 3 1) f)) (shift (ldb (byte 5 4) f)))
          (declare (type u64 p) (type (unsigned-byte 9) f) (type (unsigned-byte 1) mem) (type u32 pa)
                   (type (unsigned-byte 3) type) (type (unsigned-byte 5) shift))
          (setf (aref ts (* 2 n)) (vcomp g mem pa type shift))
          (when (logbitp 0 f) (setf (aref ts (+ (* 2 n) 1)) (vcomp g mem (+ pa (comp-bytes type)) type shift)))))
      (setq at (+ at (attr-bytes g vat (+ 4 n)))))
    ;; the transform
    (let* ((row (* 4 pmi))
           (ex (mtx-dot g row px py pz 1.0)) (ey (mtx-dot g (+ row 4) px py pz 1.0)) (ez (mtx-dot g (+ row 8) px py pz 1.0))
           (ortho (= (logand (xr g #x1026) 1) 1))
           (xc (if ortho (+ (* (xr-float g #x1020) ex) (xr-float g #x1021)) (+ (* (xr-float g #x1020) ex) (* (xr-float g #x1021) ez))))
           (yc (if ortho (+ (* (xr-float g #x1022) ey) (xr-float g #x1023)) (+ (* (xr-float g #x1022) ey) (* (xr-float g #x1023) ez))))
           (zc (+ (* (xr-float g #x1024) ez) (xr-float g #x1025)))
           (w (if ortho 1.0 (- ez)))
           (iw (if (= w 0.0) 0.0 (/ 1.0 w))))
      (declare (type u32 row) (type single-float ex ey ez xc yc zc w iw))
      (setf (aref (fl-vx g) slot) (- (+ (* xc iw (xr-float g #x101A)) (xr-float g #x101D)) 342.0)
            (aref (fl-vy g) slot) (- (+ (* yc iw (xr-float g #x101B)) (xr-float g #x101E)) 342.0)
            (aref (fl-vz g) slot) (+ (* zc iw (xr-float g #x101C)) (xr-float g #x101F))
            (aref (fl-vw g) slot) w
            (aref (fl-vc0 g) slot) (channel-color g 0 col0)
            (aref (fl-vc1 g) slot) (channel-color g 1 col1))
      ;; the texture coordinate generators
      (dotimes (n (min 8 (ldb (byte 4 0) (xr g #x103F))))
        (let* ((info (xr g (+ #x1040 n))) (kind (ldb (byte 3 4) info)) (src (ldb (byte 5 7) info))
               (abc1 (logbitp 2 info))
               (sa 0.0) (sb 0.0) (sc 1.0)
               (o (+ (* 24 slot) (* 3 n))))
          (declare (type u32 info o) (type (unsigned-byte 3) kind) (type (unsigned-byte 5) src) (type single-float sa sb sc))
          (cond ((= src 0) (setq sa px sb py sc pz))
                ((>= src 5) (setq sa (aref ts (* 2 (- src 5))) sb (aref ts (+ (* 2 (- src 5)) 1))))
                (t nil))
          (unless abc1 (setq sc 1.0))
          (if (or (= kind 2) (= kind 3))
              (let ((c (aref (fl-vc0 g) slot)))
                (declare (type u32 c))
                (when (= kind 3) (setq c (aref (fl-vc1 g) slot)))
                (setf (aref (fl-vt g) o) (/ (float (ch c 0) 1.0) 255.0)
                      (aref (fl-vt g) (+ o 1)) (/ (float (ch c 1) 1.0) 255.0)
                      (aref (fl-vt g) (+ o 2)) 1.0))
              (let* ((mrow (* 4 (aref tmi n)))
                     (s (mtx-dot g mrow sa sb sc 1.0)) (tt (mtx-dot g (+ mrow 4) sa sb sc 1.0))
                     (q (if (logbitp 1 info) (mtx-dot g (+ mrow 8) sa sb sc 1.0) 1.0)))
                (declare (type u32 mrow) (type single-float s tt q))
                (when (= (logand (xr g #x1012) 1) 1)
                  (let* ((post (xr g (+ #x1050 n))) (prow (+ #x500 (* 4 (ldb (byte 6 0) post)))))
                    (declare (type u32 post prow))
                    (when (logbitp 8 post)
                      (let ((len (sqrt (+ (* s s) (* tt tt) (* q q)))))
                        (declare (type single-float len))
                        (unless (= len 0.0) (setq s (/ s len) tt (/ tt len) q (/ q len)))))
                    (let ((s2 (mtx-dot g prow s tt q 1.0)) (t2 (mtx-dot g (+ prow 4) s tt q 1.0))
                          (q2 (mtx-dot g (+ prow 8) s tt q 1.0)))
                      (declare (type single-float s2 t2 q2))
                      (setq s s2 tt t2 q q2))))
                (setf (aref (fl-vt g) o) s (aref (fl-vt g) (+ o 1)) tt (aref (fl-vt g) (+ o 2)) q)))))))
  nil)

(defconstant +gx-vertex-floats+ 44)

(defun gx-pack-vertex (g slot buf at)
  "vertex SLOT of G's primitive packed as +GX-VERTEX-FLOATS+ (44) floats into BUF at AT: clip xyzw,
   colours 0 and 1, texture coordinates 0-7 (s t q 0)"
  (declare (type flipper g) (type (unsigned-byte 2) slot)
           (type (simple-array single-float (*)) buf) (type u32 at))
  (let ((w (aref (fl-vw g) slot))
        (c0 (aref (fl-vc0 g) slot)) (c1 (aref (fl-vc1 g) slot)) (vt (fl-vt g)))
    (declare (type u32 c0 c1) (type single-float w))
    (setf (aref buf at) (* w (- (/ (* 2.0 (aref (fl-vx g) slot)) (float +efb-width+ 1.0)) 1.0))
          (aref buf (+ at 1)) (* w (- (/ (* 2.0 (aref (fl-vy g) slot)) (float +efb-height+ 1.0)) 1.0))
          (aref buf (+ at 2)) (* w (/ (aref (fl-vz g) slot) 16777215.0))
          (aref buf (+ at 3)) w)
    (dotimes (i 4)
      (setf (aref buf (+ at 4 i)) (/ (float (ldb (byte 8 (- 24 (* 8 i))) c0) 1.0) 255.0)
            (aref buf (+ at 8 i)) (/ (float (ldb (byte 8 (- 24 (* 8 i))) c1) 1.0) 255.0)))
    (dotimes (n 8)
      (setf (aref buf (+ at 12 (* 4 n))) (aref vt (+ (* 24 slot) (* 3 n)))
            (aref buf (+ at 13 (* 4 n))) (aref vt (+ (* 24 slot) (* 3 n) 1))
            (aref buf (+ at 14 (* 4 n))) (aref vt (+ (* 24 slot) (* 3 n) 2))
            (aref buf (+ at 15 (* 4 n))) 0.0)))
  nil)
