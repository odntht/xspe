;;;; sxspr.lisp - the PS1's VRAM on the card: its memory opened, and the display area shown out of it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Runs identically on every GPU host that provides SX (sxgrv.lisp) and the PRESENT-RASTER-* compute
;;;; primitives (raster.lisp on Vulkan, amraster.lisp on amdgpu, swgrvraster.lisp on sw/adreno,
;;;; i9raster.lisp on i915):
;;;;
;;;;   (present-raster-open 1024 512)      ; 16-bit local memory, a1b5g5r5
;;;;   (present-raster-show x y w h 24bit) ; the display area as the frame shown -> 0, or 1 if closed
;;;;
;;;; What is drawn into it comes from the GPU's own rules (pixeldraws.lisp).

(in-package :present)

(define-sx-params (5 :flags))
(defconstant +rf-24bit+ 1 "FLAGS: the display area has 24 bits a pixel")

(defun raster-show-shader ()
  "the display area at OX OY, W x H pixels, into the output picture: 15-bit pixels (5 bits a
   channel, shifted up 3), or 24-bit ones packed 3 bytes a pixel (FLAGS bit 0)"
  (sx-begin)
  (let* ((x (sx-gid 0)) (y (sx-gid 1))
         (sy (sx (+ (param :oy) y)))
         (h (sx (mem (+ (param :ox) x) sy)))
         (byte (sx (* 3 x)))
         (w0 (sx (mem (+ (param :ox) (ash byte -1)) sy)))
         (w1 (sx (mem (+ (param :ox) (ash byte -1) 1) sy)))
         (odd (sx (/= (logand byte 1) 0)))
         (wide (sx (/= (logand (param :flags) 1) 0)))
         (r (sx (if wide (if odd (ash w0 -8) (logand w0 255)) (ash (logand h 31) 3))))
         (g (sx (if wide (if odd (logand w1 255) (ash w0 -8)) (ash (logand (ash h -5) 31) 3))))
         (b (sx (if wide (if odd (ash w1 -8) (logand w1 255)) (ash (logand (ash h -10) 31) 3))))
         (merge (sx-when-begin (sx (and (< x (param :w)) (< y (param :h)))))))
    (sx-out-write x y r g b)
    (sx-when-end merge))
  (sx-end))

(defstruct (raster (:conc-name rs-))
  (open 0 :type u8) (memory 0 :type u8) (bits 16 :type u8) (show 0 :type u64) (dispatches 0 :type u64))

(declaim (type raster *raster*))
(defvar *raster* (make-raster))

(defun present-raster-open (width height)
  "the memory, WIDTH x HEIGHT halfwords -> 0, or negative"
  (declare (type u32 width height))
  (let ((r *raster*))
    (cond ((= (pr-open *present*) 0) -1)
          ((= (rs-open r) 1) 0)
          ((/= (present-raster-memory width height 16) 0) -2)
          (t
           (setf (rs-memory r) 1 (rs-bits r) 16)
           (raster-show-shader)
           (setf (rs-show r) (present-raster-module-pipeline))
           (if (= (rs-show r) 0) -3 (progn (setf (rs-open r) 1) 0))))))

(defmacro rp (base name value)
  "parameter NAME of the block at BASE"
  `(present-raster-put32 (+ ,base ,(* 4 (or (cdr (assoc name *sx-param-names*)) (error "no parameter ~S" name))))
                         (wrap 32 ,value)))

(defun present-raster-show (x y w h wide)
  "show the memory's display area (X, Y, W x H pixels; WIDE 1: 24-bit) as the frame -> 0, or 1
   when there is no memory to show it from (the caller shows its picture)"
  (declare (type u32 x y w h wide))
  (let ((r *raster*) (p *present*))
    (if (= (rs-open r) 1)
        (let ((image (present-raster-output w h)))
          (if (= image 0)
              (present-frame-end p 0)
              (let ((at (present-raster-block)))
                (if (= at #xFFFFFFFF)
                    (present-frame-end p 0)
                    (progn
                      (rp at :ox x) (rp at :oy y) (rp at :flags (if (= wide 1) +rf-24bit+ 0))
                      (present-raster-dispatch (rs-show r) at w h)
                      (setf (rs-dispatches r) (+ (rs-dispatches r) 1))
                      (present-frame-end p image)))))
          0)
        1)))

(defun present-raster-want-x () 0)
(defun present-raster-want-y () 0)
(defun present-raster-want-w () 0)
(defun present-raster-want-h () 0)
