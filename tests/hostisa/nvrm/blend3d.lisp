;;;; blend3d.lisp - live test of the 3D class's blending on a Pascal card: what the alpha gets with
;;;; SET_BLEND_SEPARATE_FOR_ALPHA off, when an alpha equation was written that is not the colour's.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The answer: the colour's equation, on the alpha (SRC_COLOR is the source's alpha there), for all targets and for each.
;;;;
;;;; draw3d.lisp has the triangle. The source is (0.8 0.8 0.8 0.25), the target #xC0404040 before.

(in-package :hostisa.nvrm)

(defmacro b3-values (method &rest names)
  "the value of METHOD that the number in B3-CASE's place names"
  `(case which ,@(loop for n in names for i from 0 collect `(,i ,(nvrm-3d-value method 'v n))) (t 0)))
(defun b3-op (which)
  (declare (type u32 which))
  (b3-values set-blend-color-op :ogl-func-add :ogl-min :ogl-max))
(defun b3-factor (which)
  (declare (type u32 which))
  (b3-values set-blend-color-source-coeff :ogl-zero :ogl-one :ogl-src-color))

(defun b3-equation (own alpha op source dest)
  "for all targets, or target 0's OWN"
  (declare (type u32 own alpha op source dest))
  (let ((o (b3-op op)) (s (b3-factor source)) (d (b3-factor dest)))
    (declare (type u32 o s d))
    (cond ((= own 0)
           (if (= alpha 0)
               (b3 (set-blend-color-op o) (set-blend-color-source-coeff s) (set-blend-color-dest-coeff d))
               (b3 (set-blend-alpha-op o) (set-blend-alpha-source-coeff s) (set-blend-alpha-dest-coeff d))))
          ((= alpha 0)
           (b3 ((set-blend-per-target-color-op 0) o) ((set-blend-per-target-color-source-coeff 0) s)
               ((set-blend-per-target-color-dest-coeff 0) d)))
          (t (b3 ((set-blend-per-target-alpha-op 0) o) ((set-blend-per-target-alpha-source-coeff 0) s)
                 ((set-blend-per-target-alpha-dest-coeff 0) d)))))
  nil)

(defun b3-case (name k enable own separate want)
  "draw case K, whose equations are set -> 0 when the card gives no answer"
  (declare (type string name) (type u32 k enable own separate want))
  (b3 ((set-blend 0) enable) (set-blend-state-per-target own))
  (if (= own 0)
      (b3 (set-blend-separate-for-alpha separate))
      (b3 ((set-blend-per-target-separate-for-alpha 0) separate)))
  (let ((ok (b3-draw (+ (nvrmm-gpu-va *b3-mem*) (wrap 64 (* k 2048))))) (m (nvrmm-map *b3-mem*)) (got 0) (other 0))
    (declare (type u32 ok m got other))
    (setq got (host-nvrm-map-read32 m (wrap 64 (+ (* k 2048) (* 8 128) 32))))
    (dotimes (y 16)
      (dotimes (x 16)
        (unless (= (host-nvrm-map-read32 m (wrap 64 (+ (* k 2048) (* y 128) (* x 4)))) got) (incf other))))
    (host-write-string "  ") (host-write-string name) (host-write-string ": ") (host-write-hex got 8)
    (unless (and (= ok 1) (= other 0) (= got want))
      (setq *b3-bad* (+ *b3-bad* 1))
      (host-write-string ", wanted ") (host-write-hex want 8)
      (host-write-string ", pixels unlike it: ") (host-write-udec other)
      (when (= ok 0) (host-write-string ", no semaphore")))
    (host-newline)
    ok))

(defun b3-cases ()
  "ADD 0, MIN 1, MAX 2; ZERO 0, ONE 1, SRC_COLOR 2. The alpha is #x40 by the source, #xC0 by the target"
  (b3-equation 0 0 0 1 0)
  (when (= (b3-case "no blending" 0 0 0 0 #x40CCCCCC) 0) (return-from b3-cases nil))
  (b3-equation 0 1 0 0 1)
  (b3-case "separate on, colour ONE ZERO, alpha ZERO ONE" 1 1 0 1 #xC0CCCCCC)
  (b3-case "separate off, the same equations" 2 1 0 0 #x40CCCCCC)
  (b3-equation 0 1 0 0 1)
  (b3-case "separate off, the alpha's written again after" 3 1 0 0 #x40CCCCCC)
  (b3-equation 0 0 2 1 1) (b3-equation 0 1 1 1 1)
  (b3-case "separate off, colour MAX, alpha MIN" 4 1 0 0 #xC0CCCCCC)
  (b3-equation 0 0 0 2 0) (b3-equation 0 1 0 0 1)
  (b3-case "separate off, colour SRC_COLOR ZERO, alpha ZERO ONE" 5 1 0 0 #x10A3A3A3)
  (b3-equation 1 0 0 1 0) (b3-equation 1 1 0 0 1)
  (b3-case "per target: separate on, colour ONE ZERO, alpha ZERO ONE" 6 1 1 1 #xC0CCCCCC)
  (b3-case "per target: separate off, the same equations" 7 1 1 0 #x40CCCCCC)
  nil)

(define-b3-main "nvrm_blend3d_hw" (b3-cases))
