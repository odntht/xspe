;;;; present_hw.lisp - live Linux SM60/SM61/SM75/SM86/SM89 C99 test of XSPE_GPU=nvrm presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(declaim (type gfx *test-gfx*))
(defvar *test-gfx* (make-gfx))

(define-entry main "main" ()
  (let ((ok 1)
        (g *test-gfx*)
        (open-r (present-open 64 64 2)))
    (declare (type u32 ok) (type s32 open-r))
    (unless (= open-r 0)
      (host-write-string "SKIP: screen open failed")
      (host-newline)
      (return-from main nil))
    (when (= (present-nv-gpu) 0)
      (present-close)
      (host-write-string "SKIP: no usable Linux NVIDIA RM GPU")
      (host-newline)
      (return-from main nil))
    (let ((bmap (hostisa.nvrm::block-map gpucard::*card-0* 1))
          (boff (present-nv-buf-off))
          (bgpu (present-nv-buf-gpu))
          (g0 0) (g1 0) (g2 0) (m0 0) (m1 0) (m2 0) (z0 0) (z2 0) (c0 0) (c7 0)
          (b0 0) (b3 0) (t0 0) (t7 0) (d0 0) (d7 0) (free-st 0))
      (declare (type u32 bmap boff g0 g1 g2 m0 m1 m2 z0 z2 c0 c7 b0 b3 t0 t7 d0 d7)
               (type s32 free-st) (type u64 bgpu))
      (when (< (present-nv-buf-cap) #x34000) (setq ok 0))
      ;; 1. Direct GPU buffer fill + masked RMW
      (unless (= (present-nv-fill-gpu bgpu 4 2 4 #xAABBCCDD #xFFFFFFFF) 1) (setq ok 0))
      (unless (= (present-nv-fill-gpu bgpu 2 1 4 #x00110022 #x00FF00FF) 1) (setq ok 0))
      (setq g0 (host-nvrm-map-read32 bmap (wrap 64 boff))
            g1 (host-nvrm-map-read32 bmap (wrap 64 (+ boff 8)))
            g2 (host-nvrm-map-read32 bmap (wrap 64 (+ boff 16))))
      (unless (and (= g0 #xAA11CC22) (= g1 #xAABBCCDD) (= g2 #xAABBCCDD)) (setq ok 0))
      ;; 2. Guest RAM RGBA8 + masked clears
      (let ((wi 0))
        (declare (type u32 wi))
        (loop while (< wi 32) do
          (mem-write 32 (+ #x20000 (* wi 4)) #x11223344 :le)
          (incf wi)))
      (setf (gfx-ref g pass width) 8
            (gfx-ref g pass height) 4
            (gfx-ref g attachment 0 address) #x20000
            (gfx-ref g attachment 0 pitch) 32
            (gfx-ref g attachment 0 layout) 0
            (gfx-ref g color-target 0 format) #x13000)
      (gfx-clear g 1 0 1.0 0.5 0.25 1.0 1.0 0 0 0 4 2)
      (present-nv-clear *present* g)
      (gfx-clear-masked g 1 0 #x5 0.0 1.0 0.0 1.0 1.0 0 0 0 2 1)
      (present-nv-clear *present* g)
      (setq m0 (mem-read 32 #x20000 :le)
            m1 (mem-read 32 #x20008 :le)
            m2 (mem-read 32 #x20014 :le))
      (unless (and (= m0 #x008000FF) (= (mem-read 32 #x20000 :be) #xFF008000)
                   (= m1 #xFF8040FF) (= m2 #x11223344)
                   (= (mem-read 32 (+ #x20000 (* (+ 8 3) 4)) :le) #xFF8040FF)
                   (= *nv-gpu-clears* 2))
        (setq ok 0))
      ;; 2b. Guest RAM depth clear (x8d24 = #x13009, BE)
      (let ((zi 0))
        (declare (type u32 zi))
        (loop while (< zi 32) do
          (mem-write 32 (+ #x24000 (* zi 4)) #xA5112233 :le)
          (incf zi)))
      (setf (gfx-ref g depth-attachment address) #x24000
            (gfx-ref g depth-attachment pitch) 32
            (gfx-ref g depth-attachment layout) 0
            (gfx-ref g depth-target format) #x13009)
      (gfx-clear g 2 0 0.0 0.0 0.0 0.0 1.0 0 0 0 4 2)
      (present-nv-clear *present* g)
      (setq z0 (mem-read 32 #x24000 :le)
            z2 (mem-read 32 #x24014 :le))
      (unless (and (= z0 #xFFFFFF33) (= (mem-read 32 #x24000 :be) #x33FFFFFF)
                   (= z2 #xA5112233) (= *nv-gpu-clears* 3))
        (setq ok 0))
      ;; 3. Sync + async SM75/SM86/SM89 add-tid compute
      (let ((out-off (+ boff #x1000))
            (out-gpu (+ bgpu #x1000))
            (kbuf-off (+ boff #x2000))
            (kbuf-gpu (+ bgpu #x2000))
            (kb 0))
        (declare (type u32 out-off kbuf-off kb) (type u64 out-gpu kbuf-gpu))
        (host-nvrm-arg-clear)
        (setq kb (if (< *nvrm-sass-sm* 75)
                     (nvrm-arg-sm61-build-add-tid-kernel 0)
                     (nvrm-arg-sm89-build-add-tid-kernel 0)))
        (host-nvrm-map-write-arg bmap (wrap 64 (present-nv-kern-off)) 0 kb)
        (host-nvrm-map-write-arg bmap (wrap 64 kbuf-off) 0 kb)
        (host-nvrm-arg-clear)
        (host-nvrm-arg-set64 0 out-gpu)
        (host-nvrm-arg-set32 8 #x3000)
        (host-nvrm-arg-set32 12 #x0040)
        (host-nvrm-map-write-arg bmap (wrap 64 (present-nv-cb0-off)) 0 256)
        (unless (= (present-nv-compute 1 1 1 8 1 1 256 16 0) 1) (setq ok 0))
        (setq c0 (host-nvrm-map-read32 bmap (wrap 64 out-off))
              c7 (host-nvrm-map-read32 bmap (wrap 64 (+ out-off (* 7 4)))))
        (unless (and (= c0 #x3040) (= c7 #x3047)) (setq ok 0))
        (host-nvrm-arg-clear)
        (host-nvrm-arg-set64 0 out-gpu)
        (host-nvrm-arg-set32 8 #x4000)
        (host-nvrm-arg-set32 12 #x0080)
        (host-nvrm-map-write-arg bmap (wrap 64 (present-nv-cb0-off)) 0 256)
        (unless (and (= (present-nv-compute-at kbuf-gpu 1 1 1 8 1 1 256 16 0 0) 1)
                     (= (present-nv-sync) 1)
                     (= (host-nvrm-map-read32 bmap (wrap 64 out-off)) #x4080)
                     (= (host-nvrm-map-read32 bmap (wrap 64 (+ out-off (* 7 4)))) #x4087))
          (setq ok 0)))
      ;; 4. PRMT blit + Gouraud triangle + textured rect
      (mem-write 32 #x30000 #xFF000010 :le)
      (mem-write 32 #x30004 #x00FF0020 :le)
      (mem-write 32 #x30008 #x0000FF30 :le)
      (mem-write 32 #x3000C #x80808040 :le)
      (unless (= (present-nv-blit-guest #x31000 4 4 16 #x30000 2 2 8 #x13001 #x13000
                                        0 #x8000 0 #x8000 #xFFFFFFFF)
                 1)
        (setq ok 0))
      (setq b0 (mem-read 32 #x31000 :le)
            b3 (mem-read 32 (+ #x31000 (* 15 4)) :le))
      (unless (and (= b0 #xFF0000FF) (= b3 #x808080FF)) (setq ok 0))
      (let ((gi 0))
        (declare (type u32 gi))
        (loop while (< gi 64) do
          (mem-write 32 (+ #x32000 (* gi 4)) #x11223344 :le)
          (incf gi)))
      (setf (gfx-ref g pass width) 8
            (gfx-ref g pass height) 8
            (gfx-ref g attachment 0 address) #x32000
            (gfx-ref g attachment 0 pitch) 32
            (gfx-ref g attachment 0 layout) 0
            (gfx-ref g color-target 0 format) #x13000
            (gfx-ref g blend 0 enable) 0
            (gfx-ref g blend 0 write-enable) 1
            (gfx-ref g blend 0 write-mask) #xF
            (gfx-ref g depth test) 0
            (gfx-ref g scissor 0 width) 8
            (gfx-ref g scissor 0 height) 8
            (gfx-ref g scissor 0 x) 0
            (gfx-ref g scissor 0 y) 0
            (gfx-ref g coordinates xy-fraction) 0
            (gfx-ref g coordinates uv-fraction) 0
            (gfx-ref g texture 0 enable) 0)
      (setf (gfx-ref g primitive topology) (gfx-code topology triangle-list)
            (gfx-ref g immediate count) 3
            (gfx-ref g immediate 0 x) 0 (gfx-ref g immediate 0 y) 0 (gfx-ref g immediate 0 color) #xFF0000FF
            (gfx-ref g immediate 1 x) 8 (gfx-ref g immediate 1 y) 0 (gfx-ref g immediate 1 color) #xFF00FF00
            (gfx-ref g immediate 2 x) 0 (gfx-ref g immediate 2 y) 8 (gfx-ref g immediate 2 color) #xFFFF0000)
      (present-nv-draw *present* g)
      (setq t0 (mem-read 32 #x32000 :le)
            t7 (mem-read 32 (+ #x32000 (* (+ 56 7) 4)) :le))
      (unless (and (= t0 #xDF0F0FFF) (= t7 #x11223344)) (setq ok 0))
      (setf (gfx-ref g primitive topology) (gfx-code topology rectangle-list)
            (gfx-ref g texture 0 enable) 1
            (gfx-ref g texture 0 layout) 0
            (gfx-ref g texture 0 address) #x30000
            (gfx-ref g texture 0 width) 2
            (gfx-ref g texture 0 height) 2
            (gfx-ref g texture 0 pitch) 8
            (gfx-ref g texture 0 format) #x13001
            (gfx-ref g immediate count) 2
            (gfx-ref g immediate 0 x) 4 (gfx-ref g immediate 0 y) 4
            (gfx-ref g immediate 0 u) 0 (gfx-ref g immediate 0 v) 0
            (gfx-ref g immediate 1 x) 8 (gfx-ref g immediate 1 y) 8
            (gfx-ref g immediate 1 u) 2 (gfx-ref g immediate 1 v) 2)
      (present-nv-draw *present* g)
      (present-flush *present*)
      (setq d0 (mem-read 32 (+ #x32000 (* (+ (* 4 8) 4) 4)) :le)
            d7 (mem-read 32 (+ #x32000 (* (+ (* 7 8) 7) 4)) :le))
      (unless (and (= d0 #xFF0000FF) (= d7 #x808080FF) (= *nv-gpu-draws* 2)) (setq ok 0))
      ;; 5. Video mode / frame sync / picture / show / close
      (present-video-mode 1280 720 16 9)
      (unless (and (= *nv-video-w* 1280) (= *nv-video-h* 720)
                   (= *nv-aspect-w* 16) (= *nv-aspect-h* 9))
        (setq ok 0))
      (present-frame *present*)
      (unless (= *nv-pending* 0) (setq ok 0))
      (unless (= (present-picture 4 4) 1) (setq ok 0))
      (present-picture-put 0 #x12345678)
      (present-show)
      (present-close)
      (setq free-st (nvrmx-free-err (hostisa.nvrm::cd-chan gpucard::*card-0*)))
      (unless (= free-st 0) (setq ok 0))
      (host-write-string "nvrm_present_hw: fill=") (host-write-hex g0 8)
      (host-write-string " clear=") (host-write-hex m0 8)
      (host-write-string "/") (host-write-hex m1 8)
      (host-write-string " depth=") (host-write-hex z0 8)
      (host-write-string "/") (host-write-hex z2 8)
      (host-write-string " compute=") (host-write-hex c0 8)
      (host-write-string ":") (host-write-hex c7 8)
      (host-write-string " blit=") (host-write-hex b0 8)
      (host-write-string "/") (host-write-hex b3 8)
      (host-write-string " tri=") (host-write-hex t0 8)
      (host-write-string ":") (host-write-hex t7 8)
      (host-write-string " draw=") (host-write-hex d0 8)
      (host-write-string "/") (host-write-hex d7 8)
      (host-write-string " free_st=") (host-write-udec (wrap 32 free-st))
      (host-newline)
      (if (= ok 1)
          (progn (host-write-string "nvrm_present_hw: PASS") (host-newline))
          (progn (host-write-string "nvrm_present_hw: FAIL") (host-newline)))))
  nil)
