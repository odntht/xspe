;;;; texdecg.lisp - the compressed texture decoders as grv: texdec.lisp's shaders where SX's sink is grv (sxgrv.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The same decoders as texdec.lisp's SPIR-V (lib/texfmt/bc.lisp and lib/texfmt/astc.lisp through sxgcd.lisp's builders),
;;;; the same parameter block (texdec.lisp's header: words 0 to 9) at binding 1 (sxgrv.lisp), two words
;;;; more for the codecs' tables (sxgcd.lisp):
;;;;   10  the constant pool's byte offset (*SXG-CD-POOL-DATA*)
;;;;   11  the scratch's byte offset (TEXDECG-FRAME x 64 bytes a thread of 16 invocations)
;;;; Invocation i is texel i (BC4 in R16: texels 2i and 2i + 1); a thread group is 16 invocations.
;;;;
;;;;   (texdecg-body kind float)   the graph of decoder KIND (SXG-BEGIN to SXG-END) -> 1
;;;;   (texdecg-frame kind)        the words of its frame
;;;; The float outputs (BC4 and BC5 with flag bit 1: R32 / R32G32 SFLOAT) are texdec.lisp's
;;;; SX-UNORM-TO-F32 and SX-SNORM-TO-F32 as grv's float kinds: u2f(v) / 65535, and max(i2f(v) / 32767, -1)
;;;; (v the 16-bit channel, sign-extended for SNORM), each rounded to nearest even (fdiv exact: an
;;;; expansion on gen 9, docs/float.md).

(in-package :present)

(define-sxg-codecs)

(defparameter *texdecg-why* 0 "0, or why a body was not built (no reason is left: always 0)")

(defun texdecg-f32 (snorm v)
  "the 16-bit channel V (a node) as an R32 SFLOAT: UNORM u2f(v) / 65535, SNORM max(i2f(v) / 32767, -1)"
  (declare (type u32 snorm v))
  (if (= snorm 1)
      (sxg-node "fmax"
                (sxg-node "fdiv" (sxg-node "i2f" (sxg-node "asr" (sxg-node "shl" v (sxg-const 16)) (sxg-const 16)))
                          (sxg-const #x46FFFE00))
                (sxg-const #xBF800000))
      (sxg-node "fdiv" (sxg-node "u2f" (sxg-node "and" v (sxg-const #xFFFF))) (sxg-const #x477FFF00))))

(defun texdecg-src (off)
  "source word OFF (a node) of the block, clamped to the last (word 5)"
  (declare (type u32 off))
  (let ((idx (sxg-node "add" (sxg-param (sxg-const 1)) off)) (lim (sxg-param (sxg-const 5))))
    (declare (type u32 idx lim))
    (sxg-param (sxg-node "select" (sxg-node "ult" idx lim) idx lim))))

(defun texdecg-store (off v)
  "output word OFF (a node) := V"
  (declare (type u32 off v))
  (sxg-store 1 (sxg-node "add" (sxg-node "param" :imm 0)
                         (sxg-node "shl" (sxg-node "add" (sxg-param (sxg-const 2)) off) (sxg-const 2)))
             v))

(defmacro texdecg-texel (kind outs)
  "codec KIND's texel (a node), of the rows whose texel is one of OUTS, on the nodes W0 .. W3, X, Y, BW, BH around it"
  `(case ,kind
     ,@(loop for row in *texdecs* for k from 1
             when (member (texdec-out row) outs)
               collect `(,k (sxg-codec-call ,(texdec-fn row)
                                            ,@(mapcar (lambda (a)
                                                        (cond ((integerp a) `(sxg-const ,a))
                                                              ((eq a 'srgb) '(sxg-node "and" (sxg-param (sxg-const 7)) (sxg-const 1)))
                                                              (t a)))
                                                      (texdec-args row)))))
     (t 0)))

(defun texdecg-r16 (kind t4)
  "texel T4 (a node) of an R16 texture KIND (BC4 or EAC_R UNORM/SNORM)"
  (declare (type u32 kind t4))
  (let* ((w (sxg-param (sxg-const 3))) (c4 (sxg-const 4))
         (py (sxg-node "udiv" t4 w)) (px (sxg-node "urem" t4 w))
         (bidx (sxg-node "add" (sxg-node "udiv" px c4) (sxg-node "mul" (sxg-node "udiv" py c4) (sxg-param (sxg-const 4)))))
         (wb (sxg-node "shl" bidx (sxg-const 1)))
         (w0 (texdecg-src wb)) (w1 (texdecg-src (sxg-node "add" wb (sxg-const 1))))
         (x (sxg-node "urem" px c4)) (y (sxg-node "urem" py c4)))
    (declare (type u32 w c4 py px bidx wb w0 w1 x y))
    (texdecg-texel kind (:r16))))

(defun texdecg-px-store (out)
  "the four 16-bit channels *BC6-PX* holds, packed, to output words OUT and OUT + 1"
  (declare (type u32 out))
  (let* ((r (sxg-codec-aref core::*bc6-px* (sxg-const 0)))
         (g (sxg-codec-aref core::*bc6-px* (sxg-const 1)))
         (b (sxg-codec-aref core::*bc6-px* (sxg-const 2)))
         (a (sxg-codec-aref core::*bc6-px* (sxg-const 3))))
    (declare (type u32 r g b a))
    (texdecg-store out (sxg-node "or" r (sxg-node "shl" g (sxg-const 16))))
    (texdecg-store (sxg-node "add" out (sxg-const 1)) (sxg-node "or" b (sxg-node "shl" a (sxg-const 16)))))
  nil)

(defun texdecg-frame (kind)
  "the words of decoder KIND's frame: its scratch is 64 bytes a word for each thread of 16 invocations"
  (declare (type u32 kind))
  (macrolet ((frames ()
               `(case kind
                  ,@(loop for row in *texdecs* for k from 1 collect `(,k (sxg-codec-frame ,(texdec-fn row))))
                  (t 0))))
    (frames)))

(defun texdecg-body (kind float)
  "the graph of decoder KIND, its float output when FLOAT 1 -> 1, or 0 (*TEXDECG-WHY*)"
  (declare (type u32 kind float))
  (setq *texdecg-why* 0)
  (sxg-begin)
  (let* ((tidx (sx (+ (sxg-gid 0) (* (sxg-gid 1) (param 6))))) (texels (sxg-param (sxg-const 0))))
    (declare (type u32 tidx texels))
    (if (= *sxg-cd-priv-shift* 2)
        (sxg-codec-begin 0 0 tidx 0)
        (sxg-codec-begin (sxg-param (sxg-const 10)) (sxg-param (sxg-const 11)) tidx (texdecg-frame kind)))
    (macrolet ((zeros ()
                 `(case kind
                    ,@(loop for row in *texdecs* for k from 1 collect `(,k (sxg-codec-zero ,(texdec-fn row)))))))
      (zeros))
    (if (and (= float 0) (texdec-r16-kind-p kind))
        ;; R16, two texels an invocation: 2i, and 2i + 1 when there is one
        (let* ((t0 (sxg-node "shl" tidx (sxg-const 1))) (m (sxg-when-begin (sxg-node "ult" t0 texels))))
          (declare (type u32 t0 m))
          (let* ((v0 (texdecg-r16 kind t0))
                 (t1 (sxg-node "add" t0 (sxg-const 1))) (tok (sxg-if-begin (sxg-node "ult" t1 texels))))
            (declare (type u32 v0 t1 tok))
            (setf (aref *sxg-vals* 0) (texdecg-r16 kind t1) (aref *sxg-vtys* 0) isel::+grv-u32+)
            (sxg-if-else tok 1)
            (setf (aref *sxg-vals* 0) (sxg-const 0) (aref *sxg-vtys* 0) isel::+grv-u32+)
            (sxg-if-end tok 1)
            (texdecg-store tidx (sxg-node "or" v0 (sxg-node "shl" (aref *sxg-vals* 0) (sxg-const 16)))))
          (sxg-when-end m))
        (let ((m (sxg-when-begin (sxg-node "ult" tidx texels))))
          (declare (type u32 m))
          (cond
            ((texdec-one-texel-p kind)
             (let ((w0 (texdecg-src tidx)))
               (declare (type u32 w0))
               (macrolet ((texel ()
                            `(case kind
                               ,@(loop for row in *texdecs* for k from 1
                                       when (eql (texdec-opt row :block) 1)
                                         collect `(,k (sxg-codec-call ,(texdec-fn row) w0))))))
                 (texel))
               (texdecg-px-store (sxg-node "shl" tidx (sxg-const 1)))))
            ((and (= float 1) (texdec-r16-kind-p kind))
             ;; R16 to R32 SFLOAT: a texel an invocation
             (let ((sn (if (texdec-snorm-kind-p kind) 1 0)))
               (declare (type u32 sn))
               (texdecg-store tidx (texdecg-f32 sn (texdecg-r16 kind tidx)))))
            (t
             (let* ((sized (if (texdec-sized-kind-p kind) 1 0)) (two (if (texdec-8byte-block-p kind) 1 0))
                    (w (sxg-param (sxg-const 3)))
                    (bw (if (= sized 1) (sxg-param (sxg-const 8)) (sxg-const 4)))
                    (bh (if (= sized 1) (sxg-param (sxg-const 9)) (sxg-const 4)))
                    (py (sxg-node "udiv" tidx w)) (px (sxg-node "urem" tidx w))
                    (x (sxg-node "urem" px bw)) (y (sxg-node "urem" py bh))
                    (bidx (sxg-node "add" (sxg-node "udiv" px bw)
                                    (sxg-node "mul" (sxg-node "udiv" py bh) (sxg-param (sxg-const 4)))))
                    (wb (sxg-node "shl" bidx (sxg-const (if (= two 1) 1 2))))
                    (w0 (texdecg-src wb)) (w1 (texdecg-src (sxg-node "add" wb (sxg-const 1))))
                    (w2 (if (= two 1) 0 (texdecg-src (sxg-node "add" wb (sxg-const 2)))))
                    (w3 (if (= two 1) 0 (texdecg-src (sxg-node "add" wb (sxg-const 3))))))
               (declare (type u32 sized two w bw bh py px x y bidx wb w0 w1 w2 w3))
               (cond
                 ((texdec-px-kind-p kind)
                  (texdecg-texel kind (:rgba16))
                  (texdecg-px-store (sxg-node "shl" tidx (sxg-const 1))))
                 ((and (= float 1) (texdec-float-kind-p kind))
                  ;; R32G32 SFLOAT: two words a texel
                  (let ((rg (texdecg-texel kind (:rg16))) (sn (if (texdec-snorm-kind-p kind) 1 0))
                        (o (sxg-node "shl" tidx (sxg-const 1))))
                    (declare (type u32 rg sn o))
                    (texdecg-store o (texdecg-f32 sn rg))
                    (texdecg-store (sxg-node "add" o (sxg-const 1))
                                   (texdecg-f32 sn (sxg-node "shr" rg (sxg-const 16))))))
                 (t (texdecg-store tidx (texdecg-texel kind (:rgba8 :rg16))))))))
          (sxg-when-end m))))
  (sxg-end)
  1)
