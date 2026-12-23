;;;; ps1am.lisp - GPU-free test (present_ps1am): host-neutral PS1 SX compute rasterizer
;;;; (src/present/sxspr.lisp) over sxgrv.lisp + grvrdna.lisp + amraster.lisp, executing every
;;;; submitted PM4 IB on rdnaexec.lisp against the PS1 reference rasterizer (src/isa/psxgpu):
;;;; 0 halfwords apart across triangles, rectangles, lines, textures, CLUTs, blending, dithering,
;;;; and display show (15-bit & 24-bit).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :present-ps1am-test
  (:use :cl :core :isa.psxgpu :isa.rdna :present))

(in-package :present-ps1am-test)

;; Sparse slices of *AM* 1024x512x4-byte VRAM BO mapped into rdnaexec's 512 KiB flat store:
;;   draw rows 0..31 (128 KiB), tex/CLUT rows 256..271 (64 KiB)
;;   ka (16 KiB), up (64 KiB), out (16 KiB), rb (64 KiB) -> total 352 KiB <= 512 KiB
(defconstant +draw-bytes+    (* 32 1024 4))
(defconstant +tex-byte-off+  (* 256 1024 4))
(defconstant +tex-bytes+     (* 16 1024 4))

(defparameter *ib-runs* 0)
(defparameter *ib-dispatches* 0)
(defparameter *sim-vram-key* nil)
(defparameter *sim-vram-draw* (make-array (ash +draw-bytes+ -2) :element-type 'u32 :initial-element 0))
(defparameter *sim-vram-tex* (make-array (ash +tex-bytes+ -2) :element-type 'u32 :initial-element 0))

(defun copy-arr-to-rdna (arr base-va byte-off nbytes)
  (let ((n (ash nbytes -2)))
    (dotimes (i n)
      (rdna-exec-mem-write32 (+ base-va byte-off (* i 4)) (aref arr i)))))

(defun copy-rdna-to-arr (arr base-va byte-off nbytes)
  (let ((n (ash nbytes -2)))
    (dotimes (i n)
      (setf (aref arr i) (rdna-exec-mem-read32 (+ base-va byte-off (* i 4)))))))

(defun copy-map-to-rdna (map-id base-va byte-off nbytes)
  (let ((n (ash nbytes -2)))
    (dotimes (i n)
      (rdna-exec-mem-write32 (+ base-va byte-off (* i 4))
                             (host-amdgpu-map-read32 map-id (+ byte-off (* i 4)))))))

(defun copy-rdna-to-map (map-id base-va byte-off nbytes)
  (let ((n (ash nbytes -2)))
    (dotimes (i n)
      (host-amdgpu-map-write32 map-id (+ byte-off (* i 4))
                               (rdna-exec-mem-read32 (+ base-va byte-off (* i 4)))))))

(defun present::amr-on-submit (ib-dwords)
  "execute every PKT3_DISPATCH_DIRECT in the submitted PM4 IB on rdnaexec.lisp against *AM*'s BOs"
  (declare (type u32 ib-dwords))
  (let* ((g (present::am-device))
         (ib-m (aref (amdgpu-bo-map g) (present::amr-slot-of present::*amr-bo-ib*)))
         (ib-base (rdna-ib-base present::*amr-ib*))
         (sh-m (aref (amdgpu-bo-map g) (present::amr-slot-of present::*amr-bo-sh*)))
         (sh-base (aref (amdgpu-bo-va g) (present::amr-slot-of present::*amr-bo-sh*)))
         (mem-m (aref (amdgpu-bo-map g) (present::amr-slot-of present::*amr-bo-mem*)))
         (mem-h (aref (amdgpu-bo-handle g) (present::amr-slot-of present::*amr-bo-mem*)))
         (mem-va (aref (amdgpu-bo-va g) (present::amr-slot-of present::*amr-bo-mem*)))
         (ka-m (aref (amdgpu-bo-map g) (present::amr-slot-of present::*amr-bo-ka*)))
         (ka-va (aref (amdgpu-bo-va g) (present::amr-slot-of present::*amr-bo-ka*)))
         (ka-sz (aref (amdgpu-bo-bytes g) (present::amr-slot-of present::*amr-bo-ka*)))
         (up-m (aref (amdgpu-bo-map g) (present::amr-slot-of present::*amr-bo-up*)))
         (up-va (aref (amdgpu-bo-va g) (present::amr-slot-of present::*amr-bo-up*)))
         (up-sz (aref (amdgpu-bo-bytes g) (present::amr-slot-of present::*amr-bo-up*)))
         (out-m (aref (amdgpu-bo-map g) (present::amr-slot-of present::*amr-bo-out*)))
         (out-va (aref (amdgpu-bo-va g) (present::amr-slot-of present::*amr-bo-out*)))
         (out-sz (aref (amdgpu-bo-bytes g) (present::amr-slot-of present::*amr-bo-out*)))
         (rb-m (aref (amdgpu-bo-map g) (present::amr-slot-of present::*amr-bo-rb*)))
         (rb-va (aref (amdgpu-bo-va g) (present::amr-slot-of present::*amr-bo-rb*)))
         (rb-sz (aref (amdgpu-bo-bytes g) (present::amr-slot-of present::*amr-bo-rb*)))
         (pgm-lo 0) (pgm-hi 0) (local-x 32) (ka-lo 0) (ka-hi 0) (pos 0))
    (rdna-exec-reset-mem)
    (rdna-exec-map-va mem-va +draw-bytes+)
    (rdna-exec-map-va (+ mem-va +tex-byte-off+) +tex-bytes+)
    (rdna-exec-map-va ka-va ka-sz)
    (rdna-exec-map-va up-va up-sz)
    (rdna-exec-map-va out-va out-sz)
    (rdna-exec-map-va rb-va rb-sz)
    (if (= mem-m 0)
        (progn
          (unless (equal *sim-vram-key* (cons mem-h mem-va))
            (fill *sim-vram-draw* 0) (fill *sim-vram-tex* 0)
            (setq *sim-vram-key* (cons mem-h mem-va)))
          (copy-arr-to-rdna *sim-vram-draw* mem-va 0 +draw-bytes+)
          (copy-arr-to-rdna *sim-vram-tex* mem-va +tex-byte-off+ +tex-bytes+))
        (progn
          (copy-map-to-rdna mem-m mem-va 0 +draw-bytes+)
          (copy-map-to-rdna mem-m mem-va +tex-byte-off+ +tex-bytes+)))
    (copy-map-to-rdna ka-m ka-va 0 ka-sz)
    (copy-map-to-rdna up-m up-va 0 up-sz)
    (copy-map-to-rdna out-m out-va 0 out-sz)
    (copy-map-to-rdna rb-m rb-va 0 rb-sz)
    (incf *ib-runs*)
    (loop while (< pos ib-dwords)
          do (let ((hdr (host-amdgpu-map-read32 ib-m (+ ib-base (* pos 4)))))
               (if (= hdr #xFFFF1000)
                   (incf pos)
                   (let ((op (ldb (byte 8 8) hdr))
                         (cnt (+ 1 (ldb (byte 14 16) hdr))))
                     (cond
                       ((= op #x76) ; PKT3_SET_SH_REG
                        (let ((reg (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 1) 4)))))
                          (dotimes (k (- cnt 1))
                            (let ((r (+ reg k))
                                  (v (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 2 k) 4)))))
                              (case r
                                (#x20C (setq pgm-lo v))
                                (#x20D (setq pgm-hi v))
                                (#x207 (setq local-x v))
                                (#x240 (setq ka-lo v))
                                (#x241 (setq ka-hi v)))))))
                       ((= op #x15) ; PKT3_DISPATCH_DIRECT
                        (let* ((gx (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 1) 4))))
                               (gy (host-amdgpu-map-read32 ib-m (+ ib-base (* (+ pos 2) 4))))
                               (sh-va (logior (ash pgm-lo 8) (ash pgm-hi 40)))
                               (sh-off (- sh-va sh-base))
                               (d-ka-va (logior ka-lo (ash ka-hi 32)))
                               (wave (make-rdna)))
                          (let ((ndw 0))
                            (loop while (< ndw 32768)
                                  do (let ((w (host-amdgpu-map-read32 sh-m (+ sh-off (* ndw 4)))))
                                       (rdna-exec-prog-put ndw w)
                                       (incf ndw)
                                       (when (= w #xBF810000) (return))))
                            (rdna-exec-set-nprog ndw))
                          (dotimes (y gy)
                            (dotimes (x gx)
                              (rdna-exec-init wave #xFFFFFFFF 0)
                              (rdna-sgpr-set64 wave 0 d-ka-va)
                              (rdna-sgpr-set32 wave 2 x)
                              (rdna-sgpr-set32 wave 3 y)
                              (dotimes (l local-x) (rdna-vgpr-set32 wave 0 l l))
                              (let ((st (rdna-exec-run wave 2000000)))
                                (unless (= st +rdna-exec-ended+)
                                  (error "present_ps1am: dispatch stopped status ~D bad-op ~D"
                                         st *rdna-exec-bad-op*)))))
                          (incf *ib-dispatches*))))
                     (incf pos (+ 1 cnt))))))
    (if (= mem-m 0)
        (progn
          (copy-rdna-to-arr *sim-vram-draw* mem-va 0 +draw-bytes+)
          (copy-rdna-to-arr *sim-vram-tex* mem-va +tex-byte-off+ +tex-bytes+))
        (progn
          (copy-rdna-to-map mem-m mem-va 0 +draw-bytes+)
          (copy-rdna-to-map mem-m mem-va +tex-byte-off+ +tex-bytes+)))
    (copy-rdna-to-map out-m out-va 0 out-sz)
    (copy-rdna-to-map rb-m rb-va 0 rb-sz))
  nil)

;;; ---- PS1 GPU hooks (reference rasterizer + sxspr on amdgpu) --------------------------------------

(defvar *g* (make-gpu))
(defparameter *seed* #x13572468)

(defun rnd (n)
  (setq *seed* (wrap 32 (+ (* *seed* 1664525) 1013904223)))
  (if (= n 0) 0 (mod (ash *seed* -8) n)))

(defun upload-rect (x y w h)
  (let ((at (present-raster-upload-begin w h)) (o 0))
    (dotimes (j h)
      (dotimes (i w)
        (present-raster-put16 (+ at o) (vram-ref *g* (+ x i) (+ y j)))
        (incf o 2)))
    (present-raster-upload x y w h at)))

(defun isa.psxgpu::gpu-drawn (gpu)
  (present-raster-draw (gpu-gfx gpu))
  nil)

(defun isa.psxgpu::gpu-written (gpu x y w h)
  (declare (ignorable gpu))
  (when (and (> w 0) (> h 0))
    (let* ((x0 (logand x 1023)) (y0 (logand y 511))
           (w0 (min w (- 1024 x0))) (h0 (min h (- 512 y0)))
           (w1 (- (min w 1024) w0)) (h1 (- (min h 512) h0)))
      (upload-rect x0 y0 w0 h0)
      (when (> w1 0) (upload-rect 0 y0 w1 h0))
      (when (> h1 0) (upload-rect x0 0 w0 h1))
      (when (and (> w1 0) (> h1 0)) (upload-rect 0 0 w1 h1))))
  nil)

(defun put (w) (gp0-write *g* w))
(defun xy (x y) (logior (wrap 11 x) (ash (wrap 11 y) 16)))

(defun compare-rect (x0 y0 w h)
  (unless (= (present-raster-read x0 y0 w h) 0)
    (error "present_ps1am: present-raster-read failed"))
  (let ((apart 0))
    (dotimes (j h)
      (dotimes (i w)
        (let ((got (present-raster-get (* 2 (+ (* j w) i)) 2))
              (ref (vram-ref *g* (+ x0 i) (+ y0 j))))
          (unless (= got ref) (incf apart)))))
    apart))

(defun check-show (ox oy w h wide)
  (let ((rc (present-raster-show ox oy w h wide))
        (out-m (aref (amdgpu-bo-map (present::am-device)) (present::amr-slot-of present::*amr-bo-out*)))
        (apart 0))
    (unless (= rc 0)
      (error "present_ps1am: present-raster-show failed (~D)" rc))
    (dotimes (y h)
      (dotimes (x w)
        (let* ((got (host-amdgpu-map-read32 out-m (+ present::*amr-last-out-off* (* 4 (+ (* y w) x)))))
               (ref
                 (if (= wide 1)
                     (let* ((byte (* 3 x))
                            (w0 (vram-ref *g* (+ ox (ash byte -1)) (+ oy y)))
                            (w1 (vram-ref *g* (+ ox (ash byte -1) 1) (+ oy y)))
                            (odd (/= (logand byte 1) 0))
                            (r (if odd (ash w0 -8) (logand w0 255)))
                            (g (if odd (logand w1 255) (ash w0 -8)))
                            (b (if odd (ash w1 -8) (logand w1 255))))
                       (logior r (ash g 8) (ash b 16) #xFF000000))
                     (let* ((hv (vram-ref *g* (+ ox x) (+ oy y)))
                            (r (ash (logand hv 31) 3))
                            (g (ash (logand (ash hv -5) 31) 3))
                            (b (ash (logand (ash hv -10) 31) 3)))
                       (logior r (ash g 8) (ash b 16) #xFF000000)))))
          (unless (= got ref) (incf apart)))))
    apart))

;;; ---- run end-to-end PS1 sxspr tests on amdgpu ----------------------------------------------------

(setq isa.rdna::*amdgpu-ref-mode* :amdgpu
      isa.rdna::*amdgpu-ref-nodes* '((152 #x7590) (149 #x13C0))
      isa.rdna::*amdgpu-ref-trace* nil
      present::*amr-ib-bytes*       65536
      present::*amr-shader-bytes*   524288
      present::*amr-kernarg-bytes*  16384
      present::*amr-upload-bytes*   65536
      present::*amr-out-bytes*      16384
      present::*amr-readback-bytes* 65536)

(present-open 64 32 2)
(format t "raster-open: ~D, pipelines ~D~%" (present-raster-open 1024 512) present::*amr-npipes*)
(gpu-reset *g*)

;; 1. Upload initial draw area (0..63 x 0..31) and texture/CLUT rows (0..127 x 256..271)
(put #x02201008) (put (logior 0 (ash 0 16))) (put (logior 64 (ash 32 16)))
(put #xA0000000) (put (logior 0 (ash 256 16))) (put (logior 128 (ash 16 16)))
(dotimes (k 1024) (put (logior (rnd #x10000) (ash (rnd #x10000) 16))))
(format t "upload+fill: ~D halfwords apart~%" (compare-rect 0 0 64 32))

;; 2. Configure drawing area (0,0)-(63,31), offset (0,0), texwindow (0..15 x 0..15)
(put #xE3000000)
(put (logior #xE4000000 63 (ash 31 10)))
(put #xE5000000)
;; texwindow: mask_x=30 (255 & ~(30*8) = 15), mask_y=30 -> u,v wrap inside 0..15
(put (logior #xE2000000 30 (ash 30 5)))

;; 3. Flat triangle, Gouraud+dithered triangle, semi-transparent textured 4-bit/8-bit/15-bit triangles
(put (logior #xE1000000 0 (ash 1 4) (ash 0 5) (ash 0 7) (ash 1 9))) ; page (0,256), 4-bit, dither on
;; Flat opaque triangle
(put #x204080C0) (put (xy 2 2)) (put (xy 30 4)) (put (xy 14 26))
;; Gouraud dithered semi-transparent triangle
(put #x32E03020) (put (xy 10 3)) (put #x20E030) (put (xy 58 6)) (put #x3020E0) (put (xy 34 29))
;; Textured 4-bit CLUT modulated triangle (CLUT at x=0, y=260; page (0,256) depth 0)
(let ((clut (logior 0 (ash 260 6)))
      (tpage (logior 0 (ash 1 4) (ash 1 5) (ash 0 7))))
  (put #x2E90A0B0)
  (put (xy 4 10)) (put (logior 0 (ash 0 8) (ash clut 16)))
  (put (xy 40 8)) (put (logior 15 (ash 0 8) (ash tpage 16)))
  (put (xy 20 30)) (put (logior 7 (ash 15 8))))
;; Textured 8-bit CLUT raw quad (triangle strip of 4 vertices, page (0,256) depth 1)
(let ((clut (logior 0 (ash 262 6)))
      (tpage (logior 0 (ash 1 4) (ash 2 5) (ash 1 7))))
  (put #x2D808080)
  (put (xy 28 4)) (put (logior 0 (ash 0 8) (ash clut 16)))
  (put (xy 60 6)) (put (logior 15 (ash 0 8) (ash tpage 16)))
  (put (xy 30 22)) (put (logior 0 (ash 15 8)))
  (put (xy 62 26)) (put (logior 15 (ash 15 8))))
;; Textured 15-bit direct modulated Gouraud triangle with mask-bit force + test
(put #xE6000003) ; force mask bit + check mask bit
(let ((clut (logior 0 (ash 260 6)))
      (tpage (logior 0 (ash 1 4) (ash 0 5) (ash 2 7))))
  (put #x34C06040)
  (put (xy 6 2)) (put (logior 0 (ash 0 8) (ash clut 16)))
  (put #x40C080) (put (xy 48 12)) (put (logior 15 (ash 4 8) (ash tpage 16)))
  (put #x8040C0) (put (xy 18 28)) (put (logior 6 (ash 15 8))))
(put #xE6000000)

;; 4. Flat semi-transparent rectangle & textured 8x8 rectangle
(put (logior #xE1000000 0 (ash 1 4) (ash 0 5) (ash 0 7)))
(put #x62FF4080) (put (xy 4 18)) (put (logior 20 (ash 10 16)))
(put #x74A0B0C0) (put (xy 44 16)) (put (logior 2 (ash 3 8) (ash (logior 0 (ash 260 6)) 16)))

;; 5. Gouraud polyline + flat line
(put #x5810F020) (put (xy 1 1)) (put #xF02010) (put (xy 60 15)) (put #x2010F0) (put (xy 5 30)) (put #x55555555)
(put #x42FFFF00) (put (xy 2 28)) (put (xy 61 3))

(format t "draws (tri+quad+rect+line): ~D halfwords apart (drawn ~D, skipped ~D)~%"
        (compare-rect 0 0 64 32) (rs-draws *raster*) (rs-skipped *raster*))

;; 6. Display show: 15-bit and 24-bit output pictures
(format t "show 15-bit 32x16: ~D pixels apart~%" (check-show 0 0 32 16 0))
(format t "show 24-bit 20x16: ~D pixels apart~%" (check-show 0 0 20 16 1))
(present-raster-hashes-settle)
(format t "amdgpu submits ~D, rdnaexec dispatches ~D~%" *ib-runs* *ib-dispatches*)
(present-close)
