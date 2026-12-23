;;;; fmtgfx.lisp - the colour, depth and vertex formats as the core's texel formats, read from the header's names.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The abstract graphics state holds a format as a texel format's code
;;;; (src/core/texfmt.lisp, docs/texfmt.md). This file registers a DEFTEXFMT
;;;; for each format the GPU names, and the lookups from the GPU's own codes to
;;;; them, which the derivation of the state calls (draw.lisp) at run time:
;;;;
;;;;   (mx-color-texfmt v)   SET_COLOR_TARGET_FORMAT's V (and the 2D engine's
;;;;                         SET_SRC_FORMAT and SET_DST_FORMAT, the same codes)
;;;;   (mx-zeta-texfmt v)    SET_ZT_FORMAT's V
;;;;   (mx-vertex-texfmt k)  SET_VERTEX_ATTRIBUTE_A's COMPONENT_BIT_WIDTHS in
;;;;                         bits 5:0, NUMERICAL_TYPE in 8:6, SWAP_R_AND_B in 9
;;;;   (mx-texture-texfmt k) a texture header's COMPONENTS in bits 6:0 and
;;;;                         R_DATA_TYPE in 9:7 (tic.lisp)
;;;;   (mx-texfmt-gpu c)     the inverse: the GPU's code (or key) of texel format C
;;;;
;;;; Each gives 0 for a code with no description: the caller refuses it, with a
;;;; message. The texel formats' codes are #x18000 and up, in the order of the
;;;; lists below; nothing else reads them.
;;;;
;;;; The words come (fmtname.lisp) from the names of the class header's values ([OPENGPUDOC]
;;;; clb197.h; gen/formats.lisp and gen/methods.lisp), so that no list is
;;;; written by hand:
;;;;
;;;;   * an underscore of the name (a dash here) parts words: each part is one
;;;;     word in memory order (R32_G32 is R's word, then G's); a part of more
;;;;     components is one packed word, its components from the most
;;;;     significant bit (A8B8G8R8 has R in bits 7:0). The words are
;;;;     little-endian, as the GPU's memory is
;;;;   * a component is a letter, a type letter or none, and its bits. Colour:
;;;;     R G B A are the channels; X, Z (written 0), O (written 1) and V are
;;;;     padding. A format with padding and no A takes its first padding field
;;;;     as A (the fourth channel a target writes lands there, as the RSX's
;;;;     X8R8G8B8 surfaces say it). Type: none UNORM, N SNORM, S SINT, U UINT,
;;;;     L sRGB, F a float (signed at 16 and 32 bits, unsigned below:
;;;;     BF10GF11RF11). The padding has the kind of the first channel.
;;;;     Depth: Z the depth (F a float, else UNORM), S the stencil (UINT), X
;;;;     and V padding (UINT)
;;;;   * a vertex format's name has no type letters: every component has the
;;;;     NUMERICAL_TYPE's kind (FLOAT: SFLOAT at 16 and 32 bits, UFLOAT for
;;;;     B10G11R11), and SWAP_R_AND_B exchanges R and B. A type that the
;;;;     widths cannot have (a float of 8 or 10 bits, B10G11R11 not a float)
;;;;     has no description. X8B8G8R8's X is padding, its A 1
;;;;   * a name with a double underscore (the depth formats with coverage
;;;;     samples) has no description
;;;;   * a texture format's name (clb197tex.h's COMPONENTS) is read as a
;;;;     vertex format's: every component has the header's R_DATA_TYPE
;;;;     (NUM_SNORM_FORCE_FP16 and NUM_UNORM_FORCE_FP16 as SNORM and UNORM:
;;;;     the force only says how the texture unit holds the value). A depth
;;;;     name (Z, S) is read as a depth target's, whatever the data types.
;;;;     A block-compressed name is the codec of the same blocks (DXT1 BC1,
;;;;     DXT23 BC2, DXT45 BC3, DXN1 BC4, DXN2 BC5, BC6H_SF16 and _UF16 BC6H,
;;;;     BC7U BC7: [VKXML]'s classes); ETC2, EAC and ASTC have no codec in the
;;;;     host formats yet, so they have no description; nor has R1, a texel
;;;;     of one bit, which is no whole byte. G, B and A's data
;;;;     types are not read: a header whose types differ from R's (but a
;;;;     depth format's) is refused by tic.lisp, counted and said once
;;;;
;;;; This agrees with ScarletNX's rt_format and vk_zt_format for every code
;;;; they both have but three depth formats, whose bits ScarletNX's Vulkan
;;;; format holds in another order (tests/isa/sm53/rtvk.lisp). Which Vulkan
;;;; format each one becomes is src/isa/vk/format.lisp's plan for the use
;;;; :color, :depth or :vertex: the build's limits decide it, not a table here.

(in-package :dev.gpu.nvgpu)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *mx-texture-kinds*
    '((num-snorm snorm) (num-unorm unorm) (num-sint sint) (num-uint uint) (num-float sfloat))
    "R_DATA_TYPE's values (by name) that a texture format is described for, and the kind of a component")

  (defparameter *mx-texture-codecs*
    '((dxt1 "BC1_RGBA" (r g b a)) (dxt23 "BC2" (r g b a)) (dxt45 "BC3" (r g b a))
      (dxn1 "BC4" (r 0 0 1) :snorm "BC4_SNORM") (dxn2 "BC5" (r g 0 1) :snorm "BC5_SNORM")
      (bc6h-sf16 "BC6H_SF16" (r g b 1)) (bc6h-uf16 "BC6H_UF16" (r g b 1)) (bc7u "BC7" (r g b a))
      (e5b9g9r9-sharedexp "E5B9G9R9" (r g b 1) :late t)
      (astc-2d-4x4 "ASTC_4x4" (r g b a)) (astc-2d-5x4 "ASTC_5x4" (r g b a)) (astc-2d-5x5 "ASTC_5x5" (r g b a))
      (astc-2d-6x5 "ASTC_6x5" (r g b a)) (astc-2d-6x6 "ASTC_6x6" (r g b a)) (astc-2d-8x5 "ASTC_8x5" (r g b a))
      (astc-2d-8x6 "ASTC_8x6" (r g b a)) (astc-2d-8x8 "ASTC_8x8" (r g b a)) (astc-2d-10x5 "ASTC_10x5" (r g b a))
      (astc-2d-10x6 "ASTC_10x6" (r g b a)) (astc-2d-10x8 "ASTC_10x8" (r g b a)) (astc-2d-10x10 "ASTC_10x10" (r g b a))
      (astc-2d-12x10 "ASTC_12x10" (r g b a)) (astc-2d-12x12 "ASTC_12x12" (r g b a))
      (etc2-rgb "ETC2_RGB" (r g b 1)) (etc2-rgb-pta "ETC2_RGBA" (r g b a)) (etc2-rgba "ETC2_EAC_RGBA" (r g b a))
      (eac "EAC_R" (r 0 0 1) :snorm "EAC_R_SNORM") (eacx2 "EAC_RG" (r g 0 1) :snorm "EAC_RG_SNORM"))
    "the block-compressed and shared-exponent texture formats: (name codec channels &key snorm late)")

  (defparameter *mx-texture-aliases*
    '((y8-video r8 :late t))
    "texture format aliases whose bit layout comes from another color format: (name target &key late)")

  (defun mx-texture-type-codes (kind)
    "the R_DATA_TYPE codes a texture format of component kind KIND is read for (FORCE_FP16 as its plain type)"
    (let ((vs (mx-tex-header-values 'r-data-type)))
      (flet ((code (n) (second (find n vs :key (lambda (v) (symbol-name (first v))) :test #'string=))))
        (remove nil (ecase kind
                      (snorm (list (code "NUM-SNORM") (code "NUM-SNORM-FORCE-FP16")))
                      (unorm (list (code "NUM-UNORM") (code "NUM-UNORM-FORCE-FP16")))
                      (sint (list (code "NUM-SINT")))
                      (uint (list (code "NUM-UINT")))
                      (sfloat (list (code "NUM-FLOAT"))))))))

  (defun mx-texture-formats ()
    "the texture formats: ((name :texture keys :texture channels words codec block) ...), KEYS the COMPONENTS | type
     << 7 values that name it"
    (let* ((all-types (loop for i below 8 collect i))
           (snorm-types (mx-texture-type-codes 'snorm))
           (nonsnorm-types (remove-if (lambda (ty) (member ty snorm-types)) all-types))
           (extra nil))
      (flet ((type-keys (code tys) (mapcar (lambda (ty) (logior code (ash ty 7))) tys)))
        (append
         (loop for (name code bw bh bits) in (mx-formats-of :texture)
               for codec = (assoc (symbol-name name) *mx-texture-codecs* :key #'symbol-name :test #'string=)
               for alias = (assoc (symbol-name name) *mx-texture-aliases* :key #'symbol-name :test #'string=)
               for zeta = (and (not codec) (not alias) (mx-name-words :zeta name))
               append (cond (codec
                             (let* ((sn-codec (getf (cdddr codec) :snorm))
                                    (late (getf (cdddr codec) :late))
                                    (blk (list bw bh (floor bits 8)))
                                    (row (list (format nil "MX-TX-~A" name) :texture
                                               (type-keys code (if sn-codec nonsnorm-types all-types))
                                               :texture (third codec) nil (second codec) blk)))
                               (when sn-codec
                                 (push (list (format nil "MX-TX-~A-SNORM" name) :texture
                                             (type-keys code snorm-types)
                                             :texture (third codec) nil sn-codec blk)
                                       extra))
                               (cond (late (push row extra) nil)
                                     (t (list row)))))
                            ((and zeta (some (lambda (w) (some (lambda (c) (member (first c) '(d s))) (cdr w))) zeta))
                             (list (list (format nil "MX-TX-~A" name) :texture
                                         (type-keys code all-types) :texture
                                         (if (some (lambda (w) (assoc 'd (cdr w))) zeta) '(d 0 0 1) '(s 0 0 1)) zeta)))
                            (t
                             (let* ((layout (if alias (second alias) name))
                                    (late (and alias (getf (cddr alias) :late)))
                                    (rows (loop for (vname kind) in *mx-texture-kinds*
                                                for words = (and (= bw 1) (= bh 1)
                                                                 (mx-name-words :color layout :vertex-kind kind))
                                                for keys = (type-keys code (mx-texture-type-codes kind))
                                                when (and words keys (= 0 (mod (reduce #'+ (mapcar #'first words)) 8)))
                                                  collect (list (format nil "MX-TX-~A-~A" name kind) :texture keys :texture
                                                                (mx-color-channels words) words))))
                               (cond (late (dolist (r rows) (push r extra)) nil)
                                     (t rows))))))
         (nreverse extra)))))

  (defun mx-texture-channel-masks ()
    "((code . mask) ...) for each color texture format: bit 0=R, 1=G, 2=B, 3=A from the header's component names."
    (loop for (name code bw bh bits) in (mx-formats-of :texture)
          for alias = (assoc (symbol-name name) *mx-texture-aliases* :key #'symbol-name :test #'string=)
          for layout = (if alias (second alias) name)
          for words = (and (= bw 1) (= bh 1) (mx-name-words :color layout))
          when words
            collect (let ((fields (apply #'append (mapcar #'cdr words)))
                          (mask 0))
                      (when (assoc 'r fields) (setq mask (logior mask 1)))
                      (when (assoc 'g fields) (setq mask (logior mask 2)))
                      (when (assoc 'b fields) (setq mask (logior mask 4)))
                      (when (assoc 'a fields) (setq mask (logior mask 8)))
                      (cons code mask))))

  (defun mx-gfx-formats ()
    "every format this file describes: ((name gpu-kind gpu-code usage channels words) ...), in code order"
    (append
     (loop for f in (mx-formats-of :color)
           for words = (mx-name-words :color (first f))
           when words collect (list (format nil "MX-CT-~A" (first f)) :color (second f) :color
                                    (mx-color-channels words) words))
     (loop for f in (mx-formats-of :zeta)
           for words = (mx-name-words :zeta (first f))
           when words collect (list (format nil "MX-ZT-~A" (first f)) :zeta (second f) :depth
                                    (if (some (lambda (w) (assoc 'd (cdr w))) words) '(d 0 0 1) '(s 0 0 1)) words))
     (loop for (size kind swap key words) in (mx-vertex-formats :3d)
           collect (list (format nil "MX-VX-~A-~A~:[~;-SWAP~]" size kind swap) :vertex key :vertex nil words))
     (mx-texture-formats))))

(defconstant +mx-texfmt-first+ #x18000)

(defmacro define-mx-gfx-formats ()
  "a DEFTEXFMT for each format of MX-GFX-FORMATS, and the lookups between the GPU's codes and them"
  (let ((fs (loop for f in (mx-gfx-formats) for code from +mx-texfmt-first+ collect (cons code f))))
    (flet ((lookup (fn kind doc)
             `(defun ,fn (v)
                ,doc
                (declare (type (unsigned-byte 32) v))
                (case v ,@(loop for f in fs when (eq (third f) kind) collect `(,(fourth f) ,(first f)))
                  (otherwise 0)))))
      `(progn
         (eval-when (:compile-toplevel :load-toplevel :execute)
           (defparameter *mx-gfx-texfmts* ',(mapcar (lambda (f) (list (first f) (third f) (fourth f))) fs)
             "(texel-format-code kind gpu-code) of each format described here"))
         ,@(mapcar (lambda (f)
                     (destructuring-bind (code name kind gcode usage channels words &optional codec block) f
                       (declare (ignore kind gcode))
                       `(deftexfmt ,(intern name :dev.gpu.nvgpu)
                            (:code ,code :usage (,usage) ,@(when channels `(:channels ,channels))
                             ,@(when codec `(:codec ,codec :block ,block))
                             :props (:endian :little))
                          ,@words)))
                   fs)
         ,(lookup 'mx-color-texfmt :color "the texel format of colour format V (SET_COLOR_TARGET_FORMAT), 0 for none")
         ,(lookup 'mx-zeta-texfmt :zeta "the texel format of depth format V (SET_ZT_FORMAT), 0 for none")
         ,(lookup 'mx-vertex-texfmt :vertex
                  "the texel format of a vertex attribute's key V (widths, type << 6, swap << 9), 0 for none")
         ,(lookup 'mx-texture-texfmt :texture
                  "the texel format of a texture header's key V (COMPONENTS, R_DATA_TYPE << 7), 0 for none")
         (defun mx-tex-channel-mask (comps)
           "4-bit mask (R=1, G=2, B=4, A=8) of channels present in texture format COMPS."
           (declare (type (unsigned-byte 32) comps))
           (case comps
             ,@(loop for (c . m) in (mx-texture-channel-masks) collect `(,c ,m))
             (otherwise #xF)))
         (defun mx-texfmt-gpu (c)
           "the GPU's code (a vertex attribute's key; a texture format's first key) of texel format C, 0 for another"
           (declare (type (unsigned-byte 32) c))
           (case c ,@(mapcar (lambda (f) `(,(first f) ,(let ((k (fourth f))) (if (consp k) (first k) k)))) fs)
             (otherwise 0)))))))

(define-mx-gfx-formats)
