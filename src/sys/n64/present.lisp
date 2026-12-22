;;;; present.lisp - the N64's picture: the frame buffer the VI scans out, hashed and handed to whoever shows it, once a field.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [AETHER64] src/interfaces/vi.c (vi_capture, native_pixel). The
;;;; picture is the frame buffer at VI_ORIGIN, VI_WIDTH pixels a row, of the
;;;; type in VI_CTRL (2: 16-bit RGBA 5551, 3: 32-bit RGBA 8888; 0 and 1
;;;; show nothing). Its size is the active span (H_VIDEO, V_VIDEO in
;;;; half-lines) scaled by X_SCALE and Y_SCALE (2.10 fixed point, source
;;;; pixels an output pixel). A scale that gives no pixels shows nothing,
;;;; and a picture larger than 640 x 576 is refused (said once), where
;;;; [AETHER64]'s capture made up a size (the row, 240 lines); a width past
;;;; the row reads on into the next row, as the frame buffer lies in RDRAM.
;;;; A pixel past RDRAM is black. Not described (a gap): the VI's filters
;;;; (anti-aliasing, dither, divot, gamma), its resampling of a scaled
;;;; picture, and the second field of an interlaced picture (one field is
;;;; shown, as in [AETHER64]).
;;;;
;;;; At each field's end (N64-VBLANK): the pads read from the platform, the
;;;; saves that changed written back, the picture hashed every *HASH-EVERY*
;;;; frames (what the tests compare: a 64-bit FNV-1a of its #xRRGGBBAA
;;;; pixels; it needs no GPU) and shown one frame in *PRESENT-EVERY* by
;;;; N64-SHOW, which the binary defines again over the presenter
;;;; (show.lisp); the machine alone shows nothing.
;;;;
;;;; LLE only: nothing.

(in-package :sys.n64)

(defconstant +picture-max+ (* 640 576))

(declaim (type u64 *hash-every* *present-every*))
(defparameter *hash-every* 0)
(defparameter *present-every* 1)

(declaim (type u8 *picture-refused*))
(defparameter *picture-refused* 0)

(defun vi-picture-size ()
  "the picture's width + 65536 * height, or 0 when the VI shows nothing: blank, no line width, a
   scale that gives no pixels, or a picture larger than the presenter's (said once, not cut)"
  (let* ((type (logand (aref *vi* vi-ctrl) 3)) (stride (logand (aref *vi* vi-width) #xFFF)))
    (if (or (< type 2) (= stride 0))
        0
        (let* ((hv (aref *vi* vi-h-video)) (vv (aref *vi* vi-v-video))
               (h-span (logand (- (logand hv #x3FF) (logand (ash hv -16) #x3FF)) #xFFFFFFFF))
               (v-span (ash (logand (- (logand vv #x3FF) (logand (ash vv -16) #x3FF)) #xFFFFFFFF) -1))
               (w (ash (* h-span (logand (aref *vi* vi-x-scale) #xFFF)) -10))
               (h (ash (* v-span (logand (aref *vi* vi-y-scale) #xFFF)) -10)))
          (declare (type u64 h-span v-span w h))
          (cond ((or (= w 0) (= h 0)) 0)
                ((> (* w h) +picture-max+)
                 (when (= *picture-refused* 0)
                   (setq *picture-refused* 1)
                   (say 0 "vi: a picture of " (udec w) "x" (udec h) " is larger than "
                        (udec +picture-max+) " pixels: not shown"))
                 0)
                (t (+ w (* 65536 h))))))))

(defun vi-pixel (x y)
  "the frame buffer's pixel X, Y as #xRRGGBBAA (opaque black past RDRAM)"
  (declare (type u32 x y))
  (let* ((bpp (if (= (logand (aref *vi* vi-ctrl) 3) 3) 4 2))
         (a (+ (logand (aref *vi* vi-origin) #xFFFFFF) (* (+ (* y (logand (aref *vi* vi-width) #xFFF)) x) bpp))))
    (declare (type u32 bpp) (type u64 a))
    (cond ((> (+ a bpp) *rdram-size*) #xFF)
          ((= bpp 4) (logior (mem-read 32 a) #xFF))
          (t (let* ((v (mem-read 16 a))
                    (r (logand (ash v -11) 31)) (g (logand (ash v -6) 31)) (b (logand (ash v -1) 31)))
               (logior (ash (logior (ash r 3) (ash r -2)) 24) (ash (logior (ash g 3) (ash g -2)) 16)
                       (ash (logior (ash b 3) (ash b -2)) 8) #xFF))))))

;; a 64-bit FNV-1a hash of the picture's pixels (src/lib/picture.lisp)
(define-picture-hash n64-frame-hash (vi-picture-size) (x y) (vi-pixel x y))

;; the binary defines it again (show.lisp): no direct calls
(declaim (notinline n64-show n64-show-close n64-rdpgrv-flush))
(defun n64-show ()
  "show the picture: nothing without a presenter"
  nil)
(defun n64-show-close ()
  "the run ended: what showed the pictures given back (present-close handles Voodoo2 pass-through in src/present/vddisp.lisp)"
  nil)
(defun n64-rdpgrv-flush ()
  "sync any lazy GPU colour surfaces back to RDRAM before CPU pixel reads (--vi-shot, --hash-every)"
  nil)

(defun n64-vblank ()
  "a field ended: the pads, the saves, the picture shown and hashed"
  ;; the RSP's thread and the RDP on it at rest while the picture is read (rspthr.lisp)
  (rsp-sync)
  (pad-update)
  (n64-saves-flush)
  (rdp-flush *rdp*)                     ; what the RDP still holds, drawn before the VI reads it
  (when (/= *hash-every* 0) (n64-rdpgrv-flush))
  (picture-frame-end *frames* *present-every* n64-show *hash-every* n64-frame-hash (vi-picture-size))
  nil)

(defun put-dec4 (ea v)
  "V (below 10000) as four decimal digits at guest EA"
  (declare (type u32 ea v))
  (let ((r v))
    (declare (type u32 r))
    (dotimes (i 4)
      (mem-write 8 (+ ea (- 3 i)) (+ 48 (mod r 10)))
      (setq r (floor r 10))))
  nil)

(defun n64-vi-shot ()
  "--vi-shot: the VI's picture as FS-ROOT/n64/vi-shot.ppm (a binary PPM), with no presenter"
  (n64-rdpgrv-flush)
  (let* ((top *stage-top*) (s (vi-picture-size)) (w (logand s #xFFFF)) (h (ash s -16))
         (path (stage-alloc 32)) (buf (stage-alloc (+ 32 (* w h 3)))))
    (declare (type u32 top w h path buf))
    (if (or (= w 0) (= buf 0))
        (say 0 "vi-shot: no picture")
        (progn
          (put-literal path "/n64")
          (save-file-mkdir path 4)
          (put-literal path "/n64/vi-shot.ppm")
          (put-literal buf "P6
0000 0000
255
")          ; newlines in the literal
          (put-dec4 (+ buf 3) w)
          (put-dec4 (+ buf 8) h)
          (let ((i (+ buf 17)))
            (declare (type u32 i))
            (dotimes (y h)
              (dotimes (x w)
                (let ((p (vi-pixel x y)))
                  (mem-write 8 i (ldb (byte 8 24) p))
                  (mem-write 8 (+ i 1) (ldb (byte 8 16) p))
                  (mem-write 8 (+ i 2) (ldb (byte 8 8) p))
                  (setq i (+ i 3))))))
          (if (= (file-write-whole path 16 buf (+ 17 (* w h 3))) 1)
              (say 1 "vi-shot: n64/vi-shot.ppm, " (udec w) "x" (udec h))
              (say 0 "vi-shot: cannot write n64/vi-shot.ppm"))))
    (setq *stage-top* top))
  nil)
