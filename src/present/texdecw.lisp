;;;; texdecw.lisp - the work of each texture codec's decoder an item (a texel), counted on sample blocks: what the planner prices.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; (texdec-work kind bw bh blocks wave) runs codec KIND's decoder graph (texdecg.lisp) on BLOCKS sample blocks, a texel an
;;;; item, and gives its work in the three forms of core's GRV-TALLY-RUNS, a texel each: ((:lane work) (:wave work)
;;;; (:shared work)), a list of (kind . count) that GPU-SLOT-PRICE prices on any unit. Nothing here names a codec: what a
;;;; row of *TEXDECS* says is enough.
;;;;
;;;; The samples: the low 11 bits of a block, where a codec keeps its mode, step through all their values (by 1021, a
;;;; prime), and the other bits are pseudo-random; a block that gives the row's :error texel anywhere is left out, and the
;;;; row's own :samples, forms too rare to come up, are the first. A real
;;;; texture has other shares of the modes, so a price is a first estimate that a measured run corrects.
;;;;
;;;; Every texel is also held against core's codec: a graph that decodes otherwise has no price (nil, and why).
;;;; Evaluator only (build time), after src/isel/grvrun.lisp and src/core/grvwork.lisp.

(in-package :present)

(defvar *tdw-mem* (make-array 65536 :element-type 'u32 :initial-element 0) "binding 1: the parameters, the blocks, the texels")
(defvar *tdw-priv* (make-array 1024 :element-type 'u32 :initial-element 0) "binding 3: this texel's scratch")
(defvar *tdw-frame* (make-array 8192 :element-type 'u32 :initial-element 0))
(defvar *tdw-banks* (make-array 4096 :element-type 'u32 :initial-element 0))
(defvar *tdw-seed* 0)
(defvar *tdw-tried* 0 "the blocks the last sample looked at")

(defun isel::grvrun-load (binding addr)
  (declare (type u32 binding addr))
  (let ((i (ash addr -2)))
    (declare (type u32 i))
    (case binding (1 (aref *tdw-mem* i)) (2 (aref *sxg-cd-pool-data* i)) (t (aref *tdw-priv* i)))))
(defun isel::grvrun-store (binding addr val)
  (declare (type u32 binding addr val))
  (let ((i (ash addr -2)))
    (declare (type u32 i))
    (if (= binding 1) (setf (aref *tdw-mem* i) val) (setf (aref *tdw-priv* i) val)))
  nil)

(defun tdw-random ()
  (setq *tdw-seed* (wrap 32 (+ (* *tdw-seed* 1664525) 1013904223)))
  (logxor *tdw-seed* (ash *tdw-seed* -13)))

(defun tdw-texel (row block bw bh x y)
  "core's texel (X, Y) of BLOCK (a vector of four words) by ROW's function: a word, or *BC6-PX*'s four channels in two"
  (let ((v (apply (texdec-fn row)
                  (mapcar (lambda (a)
                            (case a
                              (w0 (aref block 0)) (w1 (aref block 1)) (w2 (aref block 2)) (w3 (aref block 3))
                              (x x) (y y) (bw bw) (bh bh) (srgb 0) (t a)))
                          (texdec-args row)))))
    (if (eq (texdec-out row) :rgba16)
        (logior (aref core::*bc6-px* 0) (ash (aref core::*bc6-px* 1) 16)
                (ash (aref core::*bc6-px* 2) 32) (ash (aref core::*bc6-px* 3) 48))
        v)))

(defun tdw-blocks (row n bw bh)
  "N sample blocks of ROW's codec"
  (let* ((out (mapcar (lambda (b) (coerce b 'vector)) (texdec-opt row :samples))) (k (length out)) (err (texdec-opt row :error)))
    (setq *tdw-seed* 24680 *tdw-tried* 0)
    (loop while (< k n) do
      (let ((b (vector (logior (mod (* *tdw-tried* 1021) 2048) (logand (tdw-random) #xFFFFF800))
                       (tdw-random) (tdw-random) (tdw-random))))
        (setq *tdw-tried* (+ *tdw-tried* 1))
        (when (or (null err)
                  (dotimes (i (* bw bh) t)
                    (when (= (tdw-texel row b bw bh (mod i bw) (floor i bw)) (symbol-value err)) (return nil))))
          (push b out)
          (setq k (+ k 1)))))
    (coerce (nreverse out) 'vector)))

(defun texdec-work (kind bw bh blocks wave)
  "(values ((form work) ...) nil), the work a texel of codec KIND in blocks of BW x BH on BLOCKS samples in a row, in waves
   of WAVE texels; (values nil why) when a texel differs from core's or a node has no known work"
  (let* ((row (texdec-row kind)) (bs (tdw-blocks row blocks bw bh)) (words (texdec-words row))
         (w (* blocks bw)) (texels (* w bh)) (r16 (texdec-r16-kind-p kind)) (items (if r16 (ceiling texels 2) texels))
         (src 16) (out (+ src (* blocks words))) (tally nil) (old (symbol-function 'isel::gr-node))
         (binding *sxg-cd-priv-binding*) (shift *sxg-cd-priv-shift*) (why nil))
    (setq *sxg-cd-priv-binding* 3 *sxg-cd-priv-shift* 2)
    (texdecg-body kind 0)
    (setq *sxg-cd-priv-binding* binding *sxg-cd-priv-shift* shift)
    (dotimes (b blocks) (dotimes (j words) (setf (aref *tdw-mem* (+ src (* b words) j)) (aref (aref bs b) j))))
    ;; texdecg.lisp's parameter block
    (loop for v in (list texels src out w blocks (- out 1) (* 16 (ceiling items 16)) 0 bw bh)
          for i from 0 do (setf (aref *tdw-mem* i) v))
    (setf (aref *tdw-frame* isel::+gf-ctl+) 1 (aref *tdw-frame* isel::+gf-param+) 0)
    (dotimes (k 7) (setf (aref *tdw-frame* (+ isel::+gf-param+ 1 k)) (aref *tdw-mem* k)))
    (isel::grvrun-prepare)
    (setq tally (grv-tally-begin wave))
    (setf (symbol-function 'isel::gr-node)
          (lambda (x mask frame banks)
            (grv-tally-node tally x (lambda (a) (aref isel::*gr-val* (* 8 a))))
            (funcall old x mask frame banks)))
    (dotimes (i items)
      (fill *tdw-priv* 0)
      (unless (= (isel::grvrun-wave *tdw-frame* *tdw-banks* (floor i 16) 0 0 (mod i 16)) 0) (setq why "the graph did not run"))
      (grv-tally-item tally (floor (mod (if r16 (* 2 i) i) w) bw)))
    (setf (symbol-function 'isel::gr-node) old)
    (dotimes (i texels)
      (let* ((x (mod i w)) (want (tdw-texel row (aref bs (floor x bw)) bw bh (mod x bw) (floor i w)))
             (got (case (texdec-out row)
                    (:r16 (ldb (byte 16 (* 16 (mod i 2))) (aref *tdw-mem* (+ out (floor i 2)))))
                    (:rgba16 (logior (aref *tdw-mem* (+ out (* 2 i))) (ash (aref *tdw-mem* (+ out (* 2 i) 1)) 32)))
                    (t (aref *tdw-mem* (+ out i))))))
        (unless (= got want) (setq why (format nil "texel ~D is ~X, core's ~X" i got want)))))
    (let ((forms (mapcar (lambda (form)
                           (multiple-value-bind (work no) (grv-work (grv-tally-runs tally form) texels)
                             (when no (setq why no))
                             (list form work)))
                         '(:lane :wave :shared))))
      (if why (values nil why) (values forms nil)))))
