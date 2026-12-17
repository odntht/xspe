;;;; format.lisp - the PS Vita GPU's texture, colour surface, depth surface and vertex formats as the core's texel formats.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The formats are SceGxm's enumerations [VITAHEADERS psp2/gxm.h]:
;;;;
;;;;   SceGxmTextureFormat  a base format in bits 24..28 and 31, a swizzle in
;;;;                        bits 12..14 (what each of R G B A reads)
;;;;   SceGxmColorFormat    a base format in bits 23, 24 and 28..31, a swizzle
;;;;                        in bits 20..21 (where the program's R G B A are stored)
;;;;   SceGxmDepthStencilFormat, SceGxmAttributeFormat and a component count
;;;;
;;;; The memory is little-endian (:props (:endian :little)). A format's name
;;;; lists its components from the most significant: U8U8U8U8 with the
;;;; swizzle ABGR is a word whose low byte is R, the bytes R G B A in memory
;;;; [SCARLETNX src/vita/gpu/render.c, texture_format]. A texture's fields
;;;; are named for the ABGR (BGR, GR, R) reading; another swizzle is the
;;;; view's mapping over them (GXM-TEXTURE-SWIZZLE: the texture unit's
;;;; swizzle fields, docs/texfmt.md "The remap"). A colour surface's swizzle
;;;; is where the program's components land in memory: each swizzle is its
;;;; own format, its fields named for the components they hold.
;;;;
;;;; Codes: textures #x15000 + the base format's index (bits 24..28, + #x20
;;;; with bit 31); depth surfaces #x15200 +; vertex attributes #x15300 + 4
;;;; format + components - 1; colour surfaces #x15400 + 4 index + swizzle,
;;;; the index bits 28..31, 23 (16) and 24 (32).
;;;;
;;;; Described: every plain base format but SE5M9M9M9 and X8U24; UBC1..3 (the
;;;; BC1..3 codecs). Palettes (P4, P8: 4- or 8-bit indices into 16 or 256
;;;; U8U8U8U8 ABGR entries) and YUV420 (two or three planes) are expanded to
;;;; U8U8U8U8 on the GPU by the presenter (GXM-TEXTURE-CLASS). Refused,
;;;; with their base format named once: PVRTC, PVRTC2, ETC1 (no host codec
;;;; is described), BC4 and BC5 (their unsigned and signed forms share one
;;;; host codec class), YUV422, X8U24, SE5M9M9M9, U2F10F10F10. Formats whose
;;;; bit layout is from the names alone are marked *(unverified)*.

(in-package :isa.gxm)

(defconstant +gxm-class-none+ 0)
(defconstant +gxm-class-plain+ 1)
(defconstant +gxm-class-palette4+ 2)
(defconstant +gxm-class-palette8+ 3)
(defconstant +gxm-class-yuv420p2+ 4)
(defconstant +gxm-class-yuv420p3+ 5)

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; the texture swizzles: for each mode (bits 12..14), what R G B A read: a field, 0 or 1
  ;; [VITAHEADERS psp2/gxm.h, SceGxmTextureSwizzle4Mode ... 1Mode; the letters A B G R from the left]
  (defparameter *gxm-swizzles*
    '((:s4 "rgba" "bgra" "abgr" "gbar" "rgb1" "bgr1" "abg1" "gba1")
      (:s3 "rgb1" "bgr1" "rgb1" "rgb1" "rgb1" "rgb1" "rgb1" "rgb1")
      ;; GR 00GR GRRR RGGG GRGR 00RG; GR alone as R G 0 1 (unverified)
      (:s2 "rg01" "rg00" "rrrg" "gggr" "rgrg" "gr00" "rg01" "rg01")
      (:s1 "r001" "r000" "r111" "rrrr" "rrr0" "rrr1" "000r" "111r")))

  (defun gxm-sw-code (ch)
    (ecase ch
      (#\r (gfx-enum-code 'component-swizzle 'r)) (#\g (gfx-enum-code 'component-swizzle 'g))
      (#\b (gfx-enum-code 'component-swizzle 'b)) (#\a (gfx-enum-code 'component-swizzle 'a))
      (#\0 (gfx-enum-code 'component-swizzle 'zero)) (#\1 (gfx-enum-code 'component-swizzle 'one))))

  (defun gxm-words-bytes (words) (/ (reduce #'+ (mapcar #'first words)) 8)))

;;; ---- textures --------------------------------------------------------------------------------------

(defmacro define-gxm-texture-formats (&rest rows)
  "(name index swizzle-class word... | :codec c :block (w h bytes) | :class k): the formats, and
   GXM-TEXTURE-FORMAT, GXM-TEXTURE-CLASS and GXM-TEXTURE-SWIZZLE"
  (let ((plain (remove-if (lambda (r) (eq (fourth r) :class)) rows)))
    `(progn
       ,@(mapcar (lambda (r)
                   (destructuring-bind (name index swz &rest spec) r
                     (declare (ignore swz))
                     (cond ((eq (car spec) :codec)
                            `(deftexfmt ,name (:code ,(+ #x15000 index) :usage (:texture) :codec ,(second spec)
                                               :block ,(fourth spec) :channels (r g b a) :props (:endian :little))))
                           (t `(deftexfmt ,name (:code ,(+ #x15000 index) :usage (:texture) :props (:endian :little))
                                 ,@spec)))))
                 plain)
       (defun gxm-texture-index (fmt)
         "the base format's index: bits 24..28, + #x20 with bit 31"
         (declare (type u32 fmt))
         (logior (ldb (byte 5 24) fmt) (if (logbitp 31 fmt) #x20 0)))
       (defun gxm-texture-format (fmt)
         "the core format code of the SceGxmTextureFormat FMT (the texels as they are read: a palette's
          or YUV's after the GPU expands them, U8U8U8U8), 0 when it is not described"
         (declare (type u32 fmt))
         (case (gxm-texture-index fmt)
           ,@(mapcar (lambda (r) `(,(second r) ,(+ #x15000 (second r)))) plain)
           ((#x34 #x35 #x30 #x31) #x1500C)
           (otherwise 0)))
       (defun gxm-texture-class (fmt)
         "how the GPU reads FMT: +gxm-class-plain+, a palette, YUV, or +gxm-class-none+ (not described)"
         (declare (type u32 fmt))
         (case (gxm-texture-index fmt)
           ,@(mapcar (lambda (r) `(,(second r) +gxm-class-plain+)) plain)
           (#x34 +gxm-class-palette4+) (#x35 +gxm-class-palette8+)
           (#x30 +gxm-class-yuv420p2+) (#x31 +gxm-class-yuv420p3+)
           (otherwise +gxm-class-none+)))
       (defun gxm-texture-swizzle (fmt k)
         "the canonical component swizzle output K (0..3: R G B A) of a texture of FMT reads"
         (declare (type u32 fmt k))
         (let ((mode (ldb (byte 3 12) fmt)))
           (declare (type u32 mode) (ignorable mode))
           (case (gxm-texture-index fmt)
             ,@(loop for r in rows
                     for cls = (third r)
                     for table = (cdr (assoc cls *gxm-swizzles*))
                     when table
                       collect `(,(second r)
                                 (case mode
                                   ,@(loop for s in table for m from 0
                                           collect `(,m (case k ,@(loop for c across s for i from 0
                                                                       collect `(,i ,(gxm-sw-code c)))
                                                          (otherwise 0))))
                                   (otherwise 0))))
             ;; a palette's entries and YUV's results are R G B A
             (otherwise (+ k ,(gfx-enum-code 'component-swizzle 'r)))))))))

(define-gxm-texture-formats
  (gxm-tex-u8 #x00 :s1 (8 (r 8 unorm)))
  (gxm-tex-s8 #x01 :s1 (8 (r 8 snorm)))
  (gxm-tex-u4u4u4u4 #x02 :s4 (16 (a 4 unorm) (b 4 unorm) (g 4 unorm) (r 4 unorm)))
  (gxm-tex-u8u3u3u2 #x03 :s4 (16 (a 8 unorm) (b 3 unorm) (g 3 unorm) (r 2 unorm)))            ; unverified
  (gxm-tex-u1u5u5u5 #x04 :s4 (16 (a 1 unorm) (b 5 unorm) (g 5 unorm) (r 5 unorm)))
  (gxm-tex-u5u6u5 #x05 :s3 (16 (b 5 unorm) (g 6 unorm) (r 5 unorm)))
  (gxm-tex-s5s5u6 #x06 :s3 (16 (b 6 unorm) (g 5 snorm) (r 5 snorm)))                         ; unverified
  (gxm-tex-u8u8 #x07 :s2 (16 (g 8 unorm) (r 8 unorm)))
  (gxm-tex-s8s8 #x08 :s2 (16 (g 8 snorm) (r 8 snorm)))
  (gxm-tex-u16 #x09 :s1 (16 (r 16 unorm)))
  (gxm-tex-s16 #x0A :s1 (16 (r 16 snorm)))
  (gxm-tex-f16 #x0B :s1 (16 (r 16 sfloat)))
  (gxm-tex-u8u8u8u8 #x0C :s4 (32 (a 8 unorm) (b 8 unorm) (g 8 unorm) (r 8 unorm)))
  (gxm-tex-s8s8s8s8 #x0D :s4 (32 (a 8 snorm) (b 8 snorm) (g 8 snorm) (r 8 snorm)))
  (gxm-tex-u2u10u10u10 #x0E :s4 (32 (a 2 unorm) (b 10 unorm) (g 10 unorm) (r 10 unorm)))
  (gxm-tex-u16u16 #x0F :s2 (32 (g 16 unorm) (r 16 unorm)))
  (gxm-tex-s16s16 #x10 :s2 (32 (g 16 snorm) (r 16 snorm)))
  (gxm-tex-f16f16 #x11 :s2 (32 (g 16 sfloat) (r 16 sfloat)))
  (gxm-tex-f32 #x12 :s1 (32 (r 32 sfloat)))
  (gxm-tex-f32m #x13 :s1 (32 (r 32 sfloat)))                                                  ; unverified: its mask bit
  (gxm-tex-x8s8s8u8 #x14 :s3 (32 (x 8 unorm) (b 8 snorm) (g 8 snorm) (r 8 unorm)))           ; unverified
  (gxm-tex-u32 #x17 :s1 (32 (r 32 uint)))
  (gxm-tex-s32 #x18 :s1 (32 (r 32 sint)))
  (gxm-tex-f11f11f10 #x1A :s3 (32 (b 10 ufloat) (g 11 ufloat) (r 11 ufloat)))
  (gxm-tex-f16f16f16f16 #x1B :s4 (16 (r 16 sfloat)) (16 (g 16 sfloat)) (16 (b 16 sfloat)) (16 (a 16 sfloat)))
  (gxm-tex-u16u16u16u16 #x1C :s4 (16 (r 16 unorm)) (16 (g 16 unorm)) (16 (b 16 unorm)) (16 (a 16 unorm)))
  (gxm-tex-s16s16s16s16 #x1D :s4 (16 (r 16 snorm)) (16 (g 16 snorm)) (16 (b 16 snorm)) (16 (a 16 snorm)))
  (gxm-tex-f32f32 #x1E :s2 (32 (r 32 sfloat)) (32 (g 32 sfloat)))
  (gxm-tex-u32u32 #x1F :s2 (32 (r 32 uint)) (32 (g 32 uint)))
  (gxm-tex-ubc1 #x25 :s4 :codec "BC1_RGBA" :block (4 4 8))
  (gxm-tex-ubc2 #x26 :s4 :codec "BC2" :block (4 4 16))
  (gxm-tex-ubc3 #x27 :s4 :codec "BC3" :block (4 4 16))
  (gxm-tex-u8u8u8 #x38 :s3 (24 (b 8 unorm) (g 8 unorm) (r 8 unorm)))
  (gxm-tex-s8s8s8 #x39 :s3 (24 (b 8 snorm) (g 8 snorm) (r 8 snorm))))

(defun gxm-texture-name-say (fmt)
  "say the base format of FMT, as SceGxm names it (for a refusal)"
  (declare (type u32 fmt))
  (host-write-string
   (case (gxm-texture-index fmt)
     (#x15 "X8U24") (#x19 "SE5M9M9M9") (#x20 "PVRT2BPP") (#x21 "PVRT4BPP") (#x22 "PVRTII2BPP")
     (#x23 "PVRTII4BPP") (#x24 "ETC1") (#x28 "UBC4") (#x29 "SBC4") (#x2A "UBC5") (#x2B "SBC5")
     (#x32 "YUV422") (#x3A "U2F10F10F10") (otherwise "unknown")))
  nil)

;;; ---- colour surfaces -------------------------------------------------------------------------------

(defmacro define-gxm-color-formats (&rest rows)
  "(name index swizzle word...): the formats, GXM-COLOR-FORMAT"
  `(progn
     ,@(mapcar (lambda (r)
                 (destructuring-bind (name index sw &rest words) r
                   `(deftexfmt ,name (:code ,(+ #x15400 (* 4 index) sw) :usage (:color :texture)
                                      :props (:endian :little))
                      ,@words)))
               rows)
     (defun gxm-color-format (fmt)
       "the core format code of the SceGxmColorFormat FMT, 0 when it is not described"
       (declare (type u32 fmt))
       (let ((code (+ #x15400 (* 4 (logior (ldb (byte 4 28) fmt) (ash (ldb (byte 2 23) fmt) 4)))
                      (ldb (byte 2 20) fmt))))
         (declare (type u32 code))
         (case code
           ,@(mapcar (lambda (r) `(,(+ #x15400 (* 4 (second r)) (third r)) code)) rows)
           (otherwise 0))))
     (defun gxm-color-bytes (fmt)
       "the bytes of a pixel of the SceGxmColorFormat FMT (0 when it is not described)"
       (declare (type u32 fmt))
       (case (gxm-color-format fmt)
         ,@(mapcar (lambda (r) `(,(+ #x15400 (* 4 (second r)) (third r)) ,(gxm-words-bytes (nthcdr 3 r)))) rows)
         (otherwise 0)))))

(define-gxm-color-formats
  (gxm-c-u8u8u8u8-abgr 0 0 (32 (a 8 unorm) (b 8 unorm) (g 8 unorm) (r 8 unorm)))
  (gxm-c-u8u8u8u8-argb 0 1 (32 (a 8 unorm) (r 8 unorm) (g 8 unorm) (b 8 unorm)))
  (gxm-c-u8u8u8u8-rgba 0 2 (32 (r 8 unorm) (g 8 unorm) (b 8 unorm) (a 8 unorm)))
  (gxm-c-u8u8u8u8-bgra 0 3 (32 (b 8 unorm) (g 8 unorm) (r 8 unorm) (a 8 unorm)))
  (gxm-c-u8u8u8-bgr 1 0 (24 (b 8 unorm) (g 8 unorm) (r 8 unorm)))
  (gxm-c-u8u8u8-rgb 1 1 (24 (r 8 unorm) (g 8 unorm) (b 8 unorm)))
  (gxm-c-u5u6u5-bgr 3 0 (16 (b 5 unorm) (g 6 unorm) (r 5 unorm)))
  (gxm-c-u5u6u5-rgb 3 1 (16 (r 5 unorm) (g 6 unorm) (b 5 unorm)))
  (gxm-c-u1u5u5u5-abgr 4 0 (16 (a 1 unorm) (b 5 unorm) (g 5 unorm) (r 5 unorm)))
  (gxm-c-u1u5u5u5-argb 4 1 (16 (a 1 unorm) (r 5 unorm) (g 5 unorm) (b 5 unorm)))
  (gxm-c-u5u5u5u1-rgba 4 2 (16 (r 5 unorm) (g 5 unorm) (b 5 unorm) (a 1 unorm)))
  (gxm-c-u5u5u5u1-bgra 4 3 (16 (b 5 unorm) (g 5 unorm) (r 5 unorm) (a 1 unorm)))
  (gxm-c-u4u4u4u4-abgr 5 0 (16 (a 4 unorm) (b 4 unorm) (g 4 unorm) (r 4 unorm)))
  (gxm-c-u4u4u4u4-argb 5 1 (16 (a 4 unorm) (r 4 unorm) (g 4 unorm) (b 4 unorm)))
  (gxm-c-u4u4u4u4-rgba 5 2 (16 (r 4 unorm) (g 4 unorm) (b 4 unorm) (a 4 unorm)))
  (gxm-c-u4u4u4u4-bgra 5 3 (16 (b 4 unorm) (g 4 unorm) (r 4 unorm) (a 4 unorm)))
  (gxm-c-f16-r 15 0 (16 (r 16 sfloat)))
  (gxm-c-f16f16-gr 16 0 (32 (g 16 sfloat) (r 16 sfloat)))
  (gxm-c-f16f16-rg 16 1 (32 (r 16 sfloat) (g 16 sfloat)))
  (gxm-c-f32-r 17 0 (32 (r 32 sfloat)))
  (gxm-c-s16-r 18 0 (16 (r 16 snorm)))
  (gxm-c-s16s16-gr 19 0 (32 (g 16 snorm) (r 16 snorm)))
  (gxm-c-u16-r 20 0 (16 (r 16 unorm)))
  (gxm-c-u16u16-gr 21 0 (32 (g 16 unorm) (r 16 unorm)))
  (gxm-c-u2u10u10u10-abgr 22 0 (32 (a 2 unorm) (b 10 unorm) (g 10 unorm) (r 10 unorm)))
  (gxm-c-u2u10u10u10-argb 22 1 (32 (a 2 unorm) (r 10 unorm) (g 10 unorm) (b 10 unorm)))
  (gxm-c-u8-r 24 0 (8 (r 8 unorm)))
  (gxm-c-s8-r 25 0 (8 (r 8 snorm)))
  (gxm-c-u8u8-gr 27 0 (16 (g 8 unorm) (r 8 unorm)))
  (gxm-c-s8s8-gr 28 0 (16 (g 8 snorm) (r 8 snorm)))
  (gxm-c-s8s8s8s8-abgr 30 0 (32 (a 8 snorm) (b 8 snorm) (g 8 snorm) (r 8 snorm)))
  (gxm-c-f16x4-abgr 32 0 (16 (r 16 sfloat)) (16 (g 16 sfloat)) (16 (b 16 sfloat)) (16 (a 16 sfloat)))
  (gxm-c-f16x4-argb 32 1 (16 (b 16 sfloat)) (16 (g 16 sfloat)) (16 (r 16 sfloat)) (16 (a 16 sfloat)))
  (gxm-c-f32f32-gr 33 0 (32 (r 32 sfloat)) (32 (g 32 sfloat)))
  (gxm-c-f11f11f10-bgr 34 0 (32 (b 10 ufloat) (g 11 ufloat) (r 11 ufloat))))

;;; ---- depth and stencil surfaces ----------------------------------------------------------------------

(deftexfmt gxm-d16 (:code #x15200 :usage (:depth) :channels (d 0 0 1) :props (:endian :little)) (16 (d 16 unorm)))
(deftexfmt gxm-s8d24 (:code #x15201 :usage (:depth) :channels (d 0 0 1) :props (:endian :little))
  (32 (s 8 uint) (d 24 unorm)))
(deftexfmt gxm-df32 (:code #x15202 :usage (:depth) :channels (d 0 0 1) :props (:endian :little)) (32 (d 32 sfloat)))
;; the depth and the stencil in planes of their own: the depth plane's words, the stencil's bytes after
(deftexfmt gxm-df32-s8 (:code #x15203 :usage (:depth) :channels (d 0 0 1) :props (:endian :little))
  (32 (d 32 sfloat)) (8 (s 8 uint)))

(defun gxm-depth-format (fmt)
  "the core format code of the SceGxmDepthStencilFormat FMT, 0 when it is not described (S8 alone);
   DF32M's mask bit is not drawn (unverified: the bit's place)"
  (declare (type u32 fmt))
  (case fmt
    (#x02444000 #x15200) (#x01266000 #x15201) ((#x00044000 #x000CC000) #x15202) ((#x00066000 #x000EE000) #x15203)
    (otherwise 0)))

;;; ---- vertex attributes --------------------------------------------------------------------------------

(defmacro define-gxm-attribute-formats (&rest rows)
  "(format bits kind): the formats of 1 to 4 components, GXM-ATTRIBUTE-FORMAT"
  `(progn
     ,@(loop for (fmt bits kind) in rows
             append (loop for n from 1 to 4
                          collect `(deftexfmt ,(intern (format nil "GXM-ATTR-~D-~D" fmt n) :isa.gxm)
                                       (:code ,(+ #x15300 (* 4 fmt) (- n 1)) :usage (:vertex)
                                        :channels ,(append (subseq '(x y z w) 0 n) (subseq '(0 0 1) (min 3 (- n 1))))
                                        :props (:endian :little))
                                     ,@(loop for c in (subseq '(x y z w) 0 n) collect `(,bits (,c ,bits ,kind))))))
     (defun gxm-attribute-format (fmt n)
       "the core format code of SceGxmAttributeFormat FMT with N components, 0 when there is none"
       (declare (type u32 fmt n))
       (if (and (<= fmt 10) (>= n 1) (<= n 4)) (+ #x15300 (* 4 fmt) (- n 1)) 0))
     (defun gxm-attribute-bytes (fmt)
       (declare (type u32 fmt))
       (case fmt ,@(loop for (fmt bits) in rows collect `(,fmt ,(/ bits 8))) (otherwise 4)))))

;; U8 S8 U16 S16 as their integer values (scaled), U8N .. S16N normalised, F16, F32; UNTYPED 32-bit
;; words passed as they are (as floats' bits: a program reads them as it declared them)
(define-gxm-attribute-formats
  (0 8 uscaled) (1 8 sscaled) (2 16 uscaled) (3 16 sscaled) (4 8 unorm) (5 8 snorm) (6 16 unorm)
  (7 16 snorm) (8 16 sfloat) (9 32 sfloat) (10 32 sfloat))

;;; ---- sizes ----------------------------------------------------------------------------------------------

(defmacro define-gxm-format-sizes ()
  "GXM-FORMAT-BYTES and GXM-FORMAT-BLOCK-SIDE of every format registered here"
  (let ((fs (remove-if-not (lambda (f) (and (not (tf-host f)) (<= #x15000 (tf-code f) #x154FF))) *texfmts*)))
    `(progn
       (defun gxm-format-bytes (code)
         "the bytes of a block (a texel, or a 4 x 4 block) of format CODE"
         (declare (type u32 code))
         (case code ,@(mapcar (lambda (f) `(,(tf-code f) ,(texfmt-block-bytes f))) fs) (otherwise 4)))
       (defun gxm-format-block-side (code)
         "4 for a block-compressed format, else 1"
         (declare (type u32 code))
         (case code ,@(loop for f in fs when (tf-codec f) collect `(,(tf-code f) ,(first (tf-block f))))
           (otherwise 1))))))
(define-gxm-format-sizes)

(defun gxm-palette-entries (cls)
  "the palette entries of texture class CLS (16 for P4, 256 for P8, 0 otherwise)"
  (declare (type u32 cls))
  (cond ((= cls +gxm-class-palette4+) 16)
        ((= cls +gxm-class-palette8+) 256)
        (t 0)))

(defun gxm-texture-upload-unit (code cls)
  "the upload element bytes and block side of texture format CODE and class CLS -> (values bytes block)"
  (declare (type u32 code cls))
  (if (/= (gxm-palette-entries cls) 0)
      (values 1 1)
      (values (gxm-format-bytes code) (gxm-format-block-side code))))
