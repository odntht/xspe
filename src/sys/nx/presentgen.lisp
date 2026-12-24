;;;; presentgen.lisp - backend-neutral NVGPU events to the presenter (D3DKMT, SW, i915, amdgpu, adreno, nvrm, Metal).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :dev.gpu.nvgpu)

;; an event not drawn, counted: by the presenter, or as a named gap of the software rasterizer where it takes the
;; draws
(defmacro nx-present-skip (p reason)
  (let ((sym (find-symbol "PRESENT-SKIP" :present))
        (sw (find-symbol "SW-REFUSE" :present))
        (gap (find-symbol "+SW-R-TEXTURE-RECT+" :present)))
    (cond (sym `(,sym ,p ,reason))
          ((and sw gap) `(,sw ,gap))
          (t (error "presentgen: the presenter counts no event it does not draw (PRESENT-SKIP or SW-REFUSE)")))))

(defmacro nx-present-clear (p gfx)
  (let ((sym (find-symbol "PRESENT-CLEAR" :present))
        (sw (find-symbol "PRESENT-SW-CLEAR" :present)))
    (cond (sym `(,sym ,p ,gfx))
          (sw `(,sw ,gfx))
          (t 'nil))))

(defmacro nx-present-draw (p gfx)
  (let ((sw (find-symbol "PRESENT-SW-DRAW" :present)))
    (if sw `(,sw ,gfx) `(nx-present-skip ,p 0))))

;; a presenter that keeps colour targets shows the one at GVA; the others show nothing here, as MX-SHOW's default
(defmacro nx-present-show (gva width height)
  (let ((sym (find-symbol "PRESENT-SHOW-TARGET" :present)))
    (if sym `(,sym present:*present* ,gva ,width ,height) 0)))

(defun mx-event (ch kind)
  "Forward 3D and compute engine events over the backend-neutral presenter interface."
  (declare (type (unsigned-byte 32) ch) (type (unsigned-byte 8) kind))
  (let ((p present:*present*))
    (cond ((= kind +mx-event-launch+) (mx-comp-on-cpu p ch))
          ((= (present:pr-open p) 1)
           (cond ((= kind +mx-event-clear+) (nx-present-clear p *mx-gfx*))
                 ((= kind +mx-event-draw+) (nx-present-draw p *mx-gfx*))
                 ((= kind +mx-event-draw-texture+) (nx-present-skip p 0))))))
  nil)

(defun mx-show (gva width height)
  "the display shows the presenter's image of the colour target at GVA, WIDTH x HEIGHT -> 1; 0 when there is none"
  (declare (type (unsigned-byte 64) gva) (type (unsigned-byte 32) width height) (ignorable gva width height))
  (nx-present-show gva width height))
