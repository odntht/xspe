;;;; texdeck.lisp - the compressed texture codecs, one row each: what every unit's decoder is made from.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A codec's meaning is one function of core (src/lib/texfmt): a texel from its block's words. Its row says how to call
;;;; it and what it gives; the decoder graph of a GPU (texdecg.lisp), the codec's number, its names in *TEXFMTS* and the
;;;; tests' cases are made from the rows, so a codec more is a row more and no code.
;;;;
;;;;   (name (codec...) out texel-function (argument...) option...)
;;;;
;;;;   name       +TEXDEC-<NAME>+ is its number, the row's place from 1
;;;;   codec      its names in *TEXFMTS* (TF-CODEC); one that ends in * is a prefix (a codec of many block sizes)
;;;;   out        a texel as the function gives it: :rgba8 a word, :r16 a 16-bit channel, :rg16 two in a word, :rgba16
;;;;              four 16-bit channels left in *BC6-PX*
;;;;   argument   W0 .. W3 the block's words (how many it takes is the block's size), X Y the texel in the block, BW BH the
;;;;              block's size in texels, SRGB 1 for an sRGB view, or a number
;;;;   :snorm t   its channels are signed
;;;;   :block 1   its block is one texel (else 4 x 4, or the format's when it takes BW and BH)
;;;;   :error V   the texel a block that breaks the codec's rules gives: no sample of its work (texdecw.lisp)
;;;;   :samples   blocks (four words each) of a rare form that the samples of its work start with (ASTC's void extent)

(in-package :present)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *texdecs*
    '((bc1 ("BC1_RGBA") :rgba8 core::bc1-texel (w0 w1 x y))
      (bc2 ("BC2") :rgba8 core::bc2-texel-words (w0 w1 w2 w3 x y))
      (bc3 ("BC3") :rgba8 core::bc3-texel-words (w0 w1 w2 w3 x y))
      (bc4-unorm ("BC4") :r16 core::bc4-unorm-texel (w0 w1 x y))
      (bc4-snorm ("BC4_SNORM") :r16 core::bc4-snorm-texel (w0 w1 x y) :snorm t)
      (bc5-unorm ("BC5") :rg16 core::bc5-unorm-texel (w0 w1 w2 w3 x y))
      (bc5-snorm ("BC5_SNORM") :rg16 core::bc5-snorm-texel (w0 w1 w2 w3 x y) :snorm t)
      (bc6h-uf16 ("BC6H_UF16") :rgba16 core::bc6h-texel-words (w0 w1 w2 w3 x y 0))
      (bc6h-sf16 ("BC6H_SF16") :rgba16 core::bc6h-texel-words (w0 w1 w2 w3 x y 1))
      (bc7 ("BC7") :rgba8 core::bc7-texel (w0 w1 w2 w3 x y))
      (e5b9g9r9 ("E5B9G9R9") :rgba16 core::e5b9g9r9-texel-words (w0) :block 1)
      (astc ("ASTC_*") :rgba8 core::astc-texel (w0 w1 w2 w3 bw bh x y srgb)
            :error core::+astc-error-rgba+ :samples ((#xFFFFFDFC #xFFFFFFFF #x80004000 #xFFFFC000)))
      (etc2-rgb ("ETC1" "ETC2_RGB") :rgba8 core::etc2-rgb-texel (w0 w1 x y))
      (etc2-rgb-a1 ("ETC2_RGBA") :rgba8 core::etc2-rgb-a1-texel (w0 w1 x y))
      (etc2-rgba ("ETC2_EAC_RGBA") :rgba8 core::etc2-rgba-texel (w0 w1 w2 w3 x y))
      (eac-unorm ("EAC_R") :r16 core::eac-r11-unorm-texel (w0 w1 x y))
      (eac-snorm ("EAC_R_SNORM") :r16 core::eac-r11-snorm-texel (w0 w1 x y) :snorm t)
      (eacx2-unorm ("EAC_RG") :rg16 core::eac-rg11-unorm-texel (w0 w1 w2 w3 x y))
      (eacx2-snorm ("EAC_RG_SNORM") :rg16 core::eac-rg11-snorm-texel (w0 w1 w2 w3 x y) :snorm t))
    "the codecs, by number from 1")

  (defun texdec-row (kind) (nth (- kind 1) *texdecs*))
  (defun texdec-out (row) (third row))
  (defun texdec-fn (row) (fourth row))
  (defun texdec-args (row) (fifth row))
  (defun texdec-opt (row key) (getf (nthcdr 5 row) key))
  (defun texdec-words (row)
    "the words of a block of ROW's"
    (count-if (lambda (a) (member a '(w0 w1 w2 w3))) (texdec-args row)))
  (defun texdec-kinds (what &rest values)
    "the numbers of the rows whose WHAT is one of VALUES: :out, :words, :takes (an argument), or an option"
    (loop for row in *texdecs* for k from 1
          when (case what
                 (:out (member (texdec-out row) values))
                 (:words (member (texdec-words row) values))
                 (:takes (intersection (texdec-args row) values))
                 (t (member (texdec-opt row what) values)))
            collect k))

  (defun texdec-kind-of-codec (codec)
    "the +TEXDEC-*+ constant for canonical codec string CODEC, or 0 if unknown"
    (or (loop for row in *texdecs* for k from 1
              when (some (lambda (name)
                           (let ((n (- (length name) 1)))
                             (if (char= (char name n) #\*)
                                 (and (>= (length codec) n) (string= codec name :end1 n :end2 n))
                                 (string= codec name))))
                         (second row))
                return k)
        0)))

(defmacro define-texdec-kinds ()
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     ,@(loop for row in *texdecs* for k from 1
             collect `(defconstant ,(intern (format nil "+TEXDEC-~A+" (first row)) :present) ,k))
     (defconstant +texdec-count+ ,(+ (length *texdecs*) 1))))
(define-texdec-kinds)

;; Questions of a number that a kit asks as it runs: comparisons with the numbers of the rows that answer yes.
(defmacro define-texdec-kind-p (name (what &rest values) doc)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (defun ,name (kind) ,doc (or ,@(loop for k in (apply #'texdec-kinds what values) collect `(= kind ,k))))))
(define-texdec-kind-p texdec-r16-kind-p (:out :r16) "non-nil when codec KIND gives one 16-bit channel")
(define-texdec-kind-p texdec-float-kind-p (:out :r16 :rg16)
  "non-nil when codec KIND's 16-bit channels may be given as R32 or R32G32 SFLOAT")
(define-texdec-kind-p texdec-px-kind-p (:out :rgba16) "non-nil when codec KIND leaves four 16-bit channels in *BC6-PX*")
(define-texdec-kind-p texdec-snorm-kind-p (:snorm t) "non-nil when codec KIND's channels are signed")
(define-texdec-kind-p texdec-8byte-block-p (:words 2) "non-nil when codec KIND's block is two words")
(define-texdec-kind-p texdec-sized-kind-p (:takes bw) "non-nil when codec KIND's block size is the format's")
(define-texdec-kind-p texdec-one-texel-p (:block 1) "non-nil when codec KIND's block is one texel")
