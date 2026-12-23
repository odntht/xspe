;;;; vdreplay.lisp - a recorded PS1 GPU stream replayed onto the reference Voodoo, frames as PPM.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Input: a recording of the binary's GPU port words (--gpu-record FILE, src/sys/ps1/
;;;; bus.lisp), loaded after this file. The PS1 GPU (its reference, src/isa/psxgpu) runs every
;;;; word; its primitives in the frames just before each frame of *VR-DUMPS* go to the Voodoo
;;;; too, through the presenter (src/present/vdraster.lisp); other frames' primitives are skipped
;;;; (the evaluator's time), VRAM's other writes always mirrored. At a frame of *VR-DUMPS*:
;;;; <dir>/vd-NNNNN.ppm (the Voodoo's buffer under the PS1's display area) and ps1-NNNNN.ppm
;;;; (the PS1 reference's display), and the presenter's counts. By hand, not a ctest (a disc):
;;;;   ctil --eval <core> <voodoo> <psxgpu> isel/{package,satcore,fexact,prove,vd}.lisp \
;;;;        <XSPE_PRESENT_VD> tests/sys/ps1/vdreplay.lisp gpu.rec

(in-package :isa.voodoo)

(defparameter *vr-dumps* '(500 1000 1500 2000 2500 3000))
(defparameter *vr-dir* "/tmp/vdwork/replay")
(defvar *vr-gpu* (isa.psxgpu::make-prim))
(defvar *vr-on* nil)
(defvar *vr-frame* 0)

(unless (= (present:present-open 640 480 2) 0)
  (error "vdreplay: present-open failed"))
(unless (= (present:present-raster-open 1024 512) 0)
  (error "vdreplay: present-raster-open failed"))
(isa.psxgpu::gpu-reset *vr-gpu*)

(defun vr-upload (gpu x y w h)
  (let ((at (present:present-raster-upload-begin w h)) (o 0))
    (dotimes (j h)
      (dotimes (i w)
        (present:present-raster-put16 (+ at o) (isa.psxgpu::vram-ref gpu (+ x i) (+ y j)))
        (incf o 2)))
    (present:present-raster-upload x y w h at)))

(defun isa.psxgpu::gpu-written (gpu x y w h)
  (when (and (> w 0) (> h 0))
    (let* ((x0 (logand x 1023)) (y0 (logand y 511))
           (w0 (min w (- 1024 x0))) (h0 (min h (- 512 y0)))
           (w1 (- (min w 1024) w0)) (h1 (- (min h 512) h0)))
      (vr-upload gpu x0 y0 w0 h0)
      (when (> w1 0) (vr-upload gpu 0 y0 w1 h0))
      (when (> h1 0) (vr-upload gpu x0 0 w0 h1))
      (when (and (> w1 0) (> h1 0)) (vr-upload gpu 0 0 w1 h1))))
  nil)

(defun isa.psxgpu::gpu-drawn (gpu command)
  (declare (ignore command))
  (when *vr-on*
    (when (= (present:present-raster-draw (isa.psxgpu::gpu-gfx gpu)) 2)
      (isa.psxgpu::gpu-written gpu (present:present-raster-want-x) (present:present-raster-want-y)
                               (present:present-raster-want-w) (present:present-raster-want-h))))
  nil)

(let ((execute (symbol-function 'isa.psxgpu::gp0-execute)))
  (setf (symbol-function 'isa.psxgpu::gp0-execute)
        (lambda (gpu cmd)
          (let ((op (ldb (byte 8 24) cmd)))
            ;; outside the windows: no primitive (polylines kept: their words follow)
            (unless (and (not *vr-on*) (>= op #x20) (< op #x80) (not (and (>= op #x48) (< op #x50)))
                         (not (and (>= op #x58) (< op #x60))))
              (funcall execute gpu cmd))))))

(defun vr-ppm (path w h pixel)
  (with-open-file (o path :direction :output :if-exists :supersede)
    (format o "P3~%~D ~D~%255~%" w h)
    (dotimes (y h)
      (dotimes (x w)
        (let ((c (funcall pixel x y)))
          (format o "~D ~D ~D " (ldb (byte 8 16) c) (ldb (byte 8 8) c) (ldb (byte 8 0) c))))
      (terpri o))))

(defun vr-dump (n)
  (let* ((g *vr-gpu*) (w (isa.psxgpu::gpu-display-width g)) (h (isa.psxgpu::gpu-display-height g))
         (sx (isa.psxgpu::gpu-disp-x g)) (sy (isa.psxgpu::gpu-disp-y g)))
    (vr-ppm (format nil "~A/ps1-~5,'0D.ppm" *vr-dir* n) w h (lambda (x y) (isa.psxgpu::display-rgb g x y)))
    (when (= (present:present-raster-read 0 0 1024 512) 0)
      (vr-ppm (format nil "~A/vd-~5,'0D.ppm" *vr-dir* n) w h
              (lambda (x y)
                (isa.psxgpu::vram-rgb
                 (present:present-raster-get (* 2 (+ (logand (+ sx x) 1023) (* 1024 (logand (+ sy y) 511)))) 2)))))
    (format t "frame ~D: ~Dx~D at ~D,~D; Voodoo writes ~D, triangles ~D, pixels out ~D~%"
            n w h sx sy present::*vp-words* (vd-triangles *vd-ref*) (vd-pixels-out *vd-ref*))
    (present::vp-raster-summary)))

(defun cl-user::w (port v)
  (case port
    (0 (isa.psxgpu::gp0-write *vr-gpu* v))
    (1 (isa.psxgpu::gp1-write *vr-gpu* v))
    (t (setq *vr-frame* v)
       (when (member v *vr-dumps*) (vr-dump v))
       (setq *vr-on* (and (some (lambda (d) (and (>= (+ v 3) d) (< v d))) *vr-dumps*) t))))
  nil)
(defun w (port v) (cl-user::w port v))
