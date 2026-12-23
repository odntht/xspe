;;;; show.lisp - the N64 through the presenter: the VI's picture shown.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded by the binary only (XSPE_MACHINE_MAIN), after the presenter. The
;;;; picture the VI scans out (present.lisp) becomes a picture of its size
;;;; (src/present/picture.lisp), blitted to the window or, offscreen, to the
;;;; image the device layer reads back and, with --dump-frames, writes as
;;;; a PPM. A VI that shows nothing (blank, or not set up) shows black.

(in-package :sys.n64)

;; src/lib/picture.lisp: the presenter's picture from the pixels, or black.
;; When the host-neutral core:grv RDP adapter (rdpgrv.lisp) is in the build, try direct GPU surface
;; scanout (PRESENT-SW-FLIP) first so frames whose VI_ORIGIN matches the active colour image avoid
;; RDRAM RGBA5551 readback and CPU->GPU re-upload.
(defmacro define-n64-show ()
  (let ((rg-pkg (find-package :sys.n64.rdpgrv)))
    (if (and rg-pkg (find-symbol "RG-PRESENT-VI" rg-pkg) (fboundp (find-symbol "RG-PRESENT-VI" rg-pkg)))
        (let ((rg-pres (find-symbol "RG-PRESENT-VI" rg-pkg))
              (rg-flush (find-symbol "RG-FLUSH-ALL" rg-pkg)))
          `(progn
             (define-picture-show n64-show-pixels (vi-picture-size) (x y) (vi-pixel x y))
             (defun n64-rdpgrv-flush ()
               (when (= (isa.rdp::rdp-pair *rdp*) 1)
                 (,rg-flush *rdp*))
               nil)
             (defun n64-show ()
               (when (= (isa.rdp::rdp-pair *rdp*) 1)
                 (let* ((s (vi-picture-size)) (w (logand s #xFFFF)) (h (ash s -16)))
                   (declare (type u32 w h))
                   (when (> w 0)
                     (let ((origin (logand (devreg vi origin) #xFFFFFF))
                           (stride (logand (devreg vi width) #xFFF))
                           (vtype (logand (devreg vi ctrl) 3)))
                       (declare (type u32 origin stride vtype))
                       (when (= (,rg-pres *rdp* origin stride w h vtype) 1)
                         (return-from n64-show nil))))))
               (n64-show-pixels)
               nil)))
        `(define-picture-show n64-show (vi-picture-size) (x y) (vi-pixel x y)))))
(define-n64-show)
