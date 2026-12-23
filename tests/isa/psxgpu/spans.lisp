;;;; spans.lisp - RASTER-SPANS-COVERS, the span rule as a function, against the reference's own triangles.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; 400 flat triangles of our own (vertices in 0..63, some long and thin) drawn by RASTER-TRIANGLE (GP0
;;;; 20h) into a cleared corner of VRAM; each pixel of the corner covered or not, against RASTER-SPANS-COVERS. Also
;;;; how many of them have an edge whose DDA steps leave the exact line (RASTER-SPANS-EDGE-EXACT-P 0).

(in-package :isa.psxgpu)

(defvar *g* (make-prim))
(defvar *seed* 20261207)
(defun rnd (n)
  (setq *seed* (mod (+ (* *seed* 1103515245) 12345) 2147483648))
  (mod (ash *seed* -8) n))
(defun cmds (&rest words) (dolist (w words) (gp0-write *g* w)))
(defun xy (x y) (logior (logand x #xFFFF) (ash (logand y #xFFFF) 16)))

(gpu-reset *g*)
(cmds #xE1000000 #xE3000000 (logior #xE4000000 1023 (ash 511 10)) #xE5000000 #xE6000000)
(let ((bad 0) (pixels 0) (inexact 0))
  (dotimes (k 400)
    (let ((v (loop repeat 6 collect (rnd 64))))
      (destructuring-bind (x0 y0 x1 y1 x2 y2) v
        (cmds #x02000000 (xy 0 0) (xy 80 70))
        (cmds #x20FFFFFF (xy x0 y0) (xy x1 y1) (xy x2 y2))
        (when (some (lambda (e) (destructuring-bind (ax ay bx by) e
                                  (and (/= ay by)
                                       (= 0 (if (< ay by) (raster-spans-edge-exact-p ax ay bx by) (raster-spans-edge-exact-p bx by ax ay))))))
                    (list (list x0 y0 x1 y1) (list x1 y1 x2 y2) (list x2 y2 x0 y0)))
          (incf inexact))
        (dotimes (y 66)
          (dotimes (x 66)
            (let ((ref (if (= (vram-ref *g* x y) 0) 0 1)))
              (incf pixels ref)
              (unless (= ref (raster-spans-covers x0 y0 x1 y1 x2 y2 x y))
                (when (< bad 5) (format t "differs: ~S at ~D,~D: reference ~D~%" v x y ref))
                (incf bad))))))))
  (format t "psxgpu_spans: 400 triangles, ~D pixels drawn, ~D differ from RASTER-SPANS-COVERS; ~D with an inexact edge~%"
          pixels bad inexact))
