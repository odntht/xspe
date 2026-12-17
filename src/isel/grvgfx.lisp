;;;; grvgfx.lisp - Shared graphics-stage grv graph helpers (viewport window, texture unpack/encode, alpha test, debug).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(grvgfx-vp-window grvgfx-z24-unpack grvgfx-signed-unorm grvgfx-srgb-decode
            grvgfx-srgb-encode grvgfx-bx2 grvgfx-alpha-test grvgfx-debug-color))
  (defmacro gg-f32 (x) (f32-bits x)))

(defun grvgfx-c (bits) "Constant u32 grv node for BITS." (declare (type u32 bits)) (grv "const" :imm bits))
(defun grvgfx-b (b) "Constant bool grv node for B." (declare (type u32 b)) (grv-make (grv-kind "const") +grv-bool+ b 0 0 0 0))

(defun grvgfx-vp-window (comp pos w bank row-a row-b)
  "Apply viewport transform pos * A[COMP] + w * B[COMP] using uniform cbank rows ROW-A and ROW-B."
  (declare (type u32 comp pos w bank row-a row-b))
  (grv "fadd" (grv "fmul" pos (grv "cbank" (grvgfx-c (+ (* 4 row-a) comp)) :imm bank))
       (grv "fmul" w (grv "cbank" (grvgfx-c (+ (* 4 row-b) comp)) :imm bank))))

(defun grvgfx-z24-unpack (d0 mask-hi remap out)
  "Unpack 24-bit normalized depth scalar D0 into big-endian RGBA channels via 12-bit REMAP into OUT[0..3]."
  (declare (type u32 d0 mask-hi remap) (type (simple-array u32 (4)) out))
  (let* ((c0 (grvgfx-c 0)) (c1 (grvgfx-c (gg-f32 1.0)))
         (d2 (grv "fmin" (grv "fmax" d0 c0) c1))
         (z24 (grv "f2u" (grv "fadd" (grv "fmul" d2 (grvgfx-c (gg-f32 16777215.0))) (grvgfx-c (gg-f32 0.5)))))
         (inv255 (grvgfx-c (gg-f32 (/ 1.0d0 255.0d0)))) (ff (grvgfx-c 255))
         (rf (grv "fmul" (grv "u2f" (grv "and" (grv "shr" z24 (grvgfx-c 8)) ff)) inv255))
         (gf (grv "fmul" (grv "u2f" (grv "and" z24 ff)) inv255))
         (af (if (/= mask-hi 0) c1 (grv "fmul" (grv "u2f" (grv "and" (grv "shr" z24 (grvgfx-c 16)) ff)) inv255))))
    (declare (type u32 c0 c1 d2 z24 inv255 ff rf gf af))
    (dotimes (k 4)
      (let ((sel (case k (0 (logand remap 7)) (1 (logand (ash remap -3) 7)) (2 (logand (ash remap -6) 7)) (otherwise (logand (ash remap -9) 7)))))
        (declare (type u32 sel))
        (setf (aref out k) (cond ((= sel 2) c1) ((= sel 3) rf) ((= sel 4) gf) (t (if (= sel 6) af c0)))))))
  nil)

(defun grvgfx-signed-unorm (v)
  "Reinterpret unsigned normalized [0, 1] float channel V as signed normalized [-1, 1]."
  (declare (type u32 v))
  (let* ((b (grv "fmul" v (grvgfx-c (gg-f32 255.0))))
         (s (grv "select" (grv "fle" (grvgfx-c (gg-f32 127.5)) b) (grv "fsub" b (grvgfx-c (gg-f32 256.0))) b)))
    (declare (type u32 b s))
    (grv "fmax" (grv "fdiv" s (grvgfx-c (gg-f32 127.0))) (grvgfx-c (gg-f32 -1.0)))))

(defun grvgfx-srgb-decode (v)
  "Decode one sRGB float channel V to linear space."
  (declare (type u32 v))
  (let ((lo (grv "fdiv" v (grvgfx-c (gg-f32 12.92))))
        (hi (grv "fpow" (grv "fdiv" (grv "fadd" v (grvgfx-c (gg-f32 0.055))) (grvgfx-c (gg-f32 1.055))) (grvgfx-c (gg-f32 2.4)))))
    (declare (type u32 lo hi))
    (grv "select" (grv "fle" v (grvgfx-c (gg-f32 0.04045))) lo hi)))

(defun grvgfx-srgb-encode (v)
  "Encode one linear float channel V (clamped to [0, 1]) to sRGB space."
  (declare (type u32 v))
  (let* ((c (grv "fmin" (grv "fmax" v (grvgfx-c 0)) (grvgfx-c (gg-f32 1.0))))
         (lo (grv "fmul" c (grvgfx-c (gg-f32 12.92))))
         (hi (grv "fsub" (grv "fmul" (grvgfx-c (gg-f32 1.055)) (grv "fpow" c (grvgfx-c (gg-f32 0.41666666)))) (grvgfx-c (gg-f32 0.055)))))
    (declare (type u32 c lo hi))
    (grv "select" (grv "fle" c (grvgfx-c (gg-f32 0.0031308))) lo hi)))

(defun grvgfx-bx2 (v)
  "Expand [0, 1] channel V to [-1, 1] via 2*v - 1."
  (declare (type u32 v))
  (grv "fsub" (grv "fmul" v (grvgfx-c (gg-f32 2.0))) (grvgfx-c (gg-f32 1.0))))

(defun grvgfx-alpha-test (alpha ref func)
  "Return bool kill predicate for canonical alpha-test FUNC comparing ALPHA against REF."
  (declare (type u32 alpha ref func))
  (cond ((= func 0) (grvgfx-b 1)) ((= func 1) (grv "bnot" (grv "flt" alpha ref)))
        ((= func 2) (grv "bnot" (grv "feq" alpha ref))) ((= func 3) (grv "bnot" (grv "fle" alpha ref)))
        ((= func 4) (grv "bnot" (grv "flt" ref alpha))) ((= func 5) (grv "bnot" (grv "fne" alpha ref)))
        ((= func 6) (grv "bnot" (grv "fle" ref alpha))) (t (grvgfx-b 0))))

(defun grvgfx-debug-color (mode comp val alpha z)
  "Return debug overlay channel COMP for MODE (1 solid magenta, 2 depth grey + alpha blue), else VAL."
  (declare (type u32 mode comp val alpha z))
  (cond ((= mode 1) (grvgfx-c (if (or (= comp 0) (= comp 2) (= comp 3)) (gg-f32 1.0) 0)))
        ((= mode 2) (cond ((= comp 3) (grvgfx-c (gg-f32 1.0))) ((= comp 2) alpha) (t z)))
        (t val)))
