;;;; present.lisp - evaluated tests for XSPE_GPU=nvrm presenter (Pascal SM61 & Ampere SM86 clears, blits, tri, compute).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(let ((ok 1)
      (g (make-gfx)))
  (flet ((chk (name got exp)
           (unless (equal got exp)
             (setq ok 0)
             (format t "FAIL ~A: got ~S expected ~S~%" name got exp))))
    ;; 1. Pascal GP107 (arch #x0130, sm61) opens its RM channel and runs 64-bit SASS fill, blit & compute via QMD v2.01
    (hostisa.nvrm:nvrm-ref-enable :device #x1C8D :arch #x0130 :impl #x07 :fb-size #x100000000)
    (chk "pascal-open" (present-open 64 64 2) 0)
    (chk "pascal-gpu-on" (present-nv-gpu) 1)
    (let ((bgpu (present-nv-buf-gpu))
          (bmap (hostisa.nvrm::block-map gpucard::*card-0* 1))
          (boff (present-nv-buf-off)))
      (chk "pascal-fill-full" (present-nv-fill-gpu bgpu 4 2 4 #xAABBCCDD #xFFFFFFFF) 1)
      (chk "pascal-fill-masked" (present-nv-fill-gpu bgpu 2 1 4 #x00110022 #x00FF00FF) 1)
      (chk "pascal-gpu-00" (host-nvrm-map-read32 bmap boff) #xAA11CC22)
      (chk "pascal-gpu-02" (host-nvrm-map-read32 bmap (+ boff 8)) #xAABBCCDD)
      (let ((out-off (+ boff #x1000))
            (out-gpu (+ bgpu #x1000)))
        (host-nvrm-arg-clear)
        (let ((kb (nvrm-arg-sm61-build-add-tid-kernel 0)))
          (host-nvrm-map-write-arg bmap (wrap 64 (present-nv-kern-off)) 0 kb))
        (host-nvrm-arg-clear)
        (host-nvrm-arg-set64 0 out-gpu)
        (host-nvrm-arg-set32 8 #x3000)
        (host-nvrm-arg-set32 12 #x0040)
        (host-nvrm-map-write-arg bmap (wrap 64 (present-nv-cb0-off)) 0 256)
        (chk "pascal-compute" (present-nv-compute 1 1 1 8 1 1 256 16 0) 1)
        (chk "pascal-compute-0" (host-nvrm-map-read32 bmap out-off) #x3040)
        (chk "pascal-compute-7" (host-nvrm-map-read32 bmap (+ out-off (* 7 4))) #x3047)))
    (mem-write 32 #x30000 #xFF000010 :le)
    (mem-write 32 #x30004 #x00FF0020 :le)
    (mem-write 32 #x30008 #x0000FF30 :le)
    (mem-write 32 #x3000C #x80808040 :le)
    (chk "pascal-blit"
         (present-nv-blit-guest #x31000 4 4 16 #x30000 2 2 8 #x13001 #x13000
                                0 #x8000 0 #x8000 #xFFFFFFFF)
         1)
    (chk "pascal-blit-00" (mem-read 32 #x31000 :le) #xFF0000FF)
    (chk "pascal-blit-33" (mem-read 32 (+ #x31000 (* 15 4)) :le) #x808080FF)
    (let ((h (nvrmm-hmem (hostisa.nvrm::cd-b2 gpucard::*card-0*))))
      (present-close)
      ;; the TSG, the heap, then the virtual range
      (chk "pascal-close-order" (remove-if-not (lambda (x) (member x (list #xD0000014 h #xD0000011)))
                                               (reverse hostisa.nvrm::*nvrm-ref-freed*))
           (list #xD0000014 h #xD0000011)))
    (chk "pascal-heap-freed" (nvrmm-hmem (hostisa.nvrm::cd-b2 gpucard::*card-0*)) 0)
    (chk "pascal-objs-clean" (length hostisa.nvrm:*nvrm-ref-objects*) 0)
    ;; 2. Enable SM86 GA104 reference GPU (RTX 3060 Ti)
    (hostisa.nvrm:nvrm-ref-enable :device #x2489 :arch #x0170 :impl #x04 :fb-size #x200000000)
    (chk "open" (present-open 64 64 2) 0)
    (chk "nv-gpu" (present-nv-gpu) 1)
    ;; the kernels are in the heap, outside the workspace
    (dolist (va (list *nv-fill-gpu* *nv-blit-gpu* *nv-tri-gpu*))
      (chk "kernel-in-heap" (<= 0 (- va (nvrmm-gpu-va (hostisa.nvrm::cd-b2 gpucard::*card-0*))) (wrap 32 (nvrmm-bytes (hostisa.nvrm::cd-b2 gpucard::*card-0*)))) t))
    (chk "heap-own-buffer" (< (- (nvrmm-gpu-va (hostisa.nvrm::cd-b2 gpucard::*card-0*)) (nvrmx-buf-gpu-va (hostisa.nvrm::cd-chan gpucard::*card-0*)))
                              (nvrmx-buf-bytes (hostisa.nvrm::cd-chan gpucard::*card-0*))) nil)
    ;; Pack colour and mask derived from core:*texfmts* (#x13000 = a8b8g8r8, #x13001 = x8b8g8r8, #x13002 = a1b5g5r5)
    (let ((pcol (present-nv-pack-color #x13000 (f32-bits 1.0) (f32-bits 0.5) (f32-bits 0.25) (f32-bits 1.0)))
          (pmask (present-nv-pack-mask #x13000 #x5))
          (p16 (present-nv-pack-color16 #x13002 (f32-bits 1.0) (f32-bits 0.0) (f32-bits 0.0) (f32-bits 1.0)))
          (sel (present-nv-prmt-compose (logand (present-nv-prmt-sel #x13001 1) #xFFFF)
                                        (logand (present-nv-prmt-sel #x13000 0) #xFFFF))))
      (chk "pack-a8b8g8r8" pcol #xFF8040FF)
      (chk "mask-rb" pmask #xFF00FF00)
      (chk "pack16-a1b5g5r5" p16 #x1F80)
      (chk "prmt-comp" sel #x3210)
      (chk "aor-x8b8g8r8" (present-nv-prmt-alpha-or #x13001 1) #xFF000000)
      (chk "stg-208k" (present-nv-buf-cap) #x34000))
    ;; Direct GPU buffer 2D fill + masked RMW via SM86/SM89 fill kernel on ref
    (let ((bgpu (present-nv-buf-gpu))
          (bmap (hostisa.nvrm::block-map gpucard::*card-0* 1))
          (boff (present-nv-buf-off)))
      (chk "fill-full" (present-nv-fill-gpu bgpu 4 2 4 #xAABBCCDD #xFFFFFFFF) 1)
      (chk "fill-masked" (present-nv-fill-gpu bgpu 2 1 4 #x00110022 #x00FF00FF) 1)
      (chk "gpu-00" (host-nvrm-map-read32 bmap boff) #xAA11CC22)
      (chk "gpu-02" (host-nvrm-map-read32 bmap (+ boff 8)) #xAABBCCDD)
      (chk "gpu-10" (host-nvrm-map-read32 bmap (+ boff 16)) #xAABBCCDD))
    ;; Guest RAM colour clear + partial channel mask clear via core:gfx -> GPU fill -> mem-write
    (dotimes (i 32)
      (mem-write 32 (+ #x20000 (* i 4)) #x11223344 :le))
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
    (chk "guest-00-masked" (mem-read 32 #x20000 :le) #x008000FF)
    (chk "guest-00-masked-be" (mem-read 32 #x20000 :be) #xFF008000)
    (chk "guest-02-full" (mem-read 32 #x20008 :le) #xFF8040FF)
    (chk "guest-05-oob" (mem-read 32 #x20014 :le) #x11223344)
    (chk "guest-13-full" (mem-read 32 (+ #x20000 (* (+ 8 3) 4)) :le) #xFF8040FF)
    ;; Unsupported depth clear falls back and increments fallback counter
    (gfx-clear g 2 0 0.0 0.0 0.0 0.0 1.0 0 0 0 4 2)
    (present-nv-clear *present* g)
    (chk "clears-gpu" *nv-gpu-clears* 2)
    (chk "clears-fb" *nv-fallback-clears* 1)
    ;; Depth/stencil clear packing and masked guest RAM depth clear (#x13008 = d32, #x13009 = x8d24, BE)
    (chk "pack-d32" (present-nv-pack-depth #x13008 (f32-bits 0.5) 0) #x00000080)
    (chk "pack-x8d24" (present-nv-pack-depth #x13009 (f32-bits 1.0) 0) #xFFFFFF00)
    (chk "dmask-d32" (present-nv-pack-depth-mask #x13008 2 #xFF) #xFFFFFFFF)
    (chk "dmask-x8d24" (present-nv-pack-depth-mask #x13009 2 #xFF) #xFFFFFF00)
    (chk "smask-x8d24-none" (present-nv-pack-depth-mask #x13009 4 #xFF) 0)
    (dotimes (i 32)
      (mem-write 32 (+ #x24000 (* i 4)) #xA5112233 :le))
    (setf (gfx-ref g depth-attachment address) #x24000
          (gfx-ref g depth-attachment pitch) 32
          (gfx-ref g depth-attachment layout) 0
          (gfx-ref g depth-target format) #x13009)
    (gfx-clear g 2 0 0.0 0.0 0.0 0.0 1.0 0 0 0 4 2)
    (present-nv-clear *present* g)
    (chk "depth-00-le" (mem-read 32 #x24000 :le) #xFFFFFF33)
    (chk "depth-00-be" (mem-read 32 #x24000 :be) #x33FFFFFF)
    (chk "depth-05-oob" (mem-read 32 #x24014 :le) #xA5112233)
    (chk "clears-gpu-ds" *nv-gpu-clears* 3)
    (chk "clears-fb-ds" *nv-fallback-clears* 1)
    ;; 2D scaled PRMT blit in guest RAM (#x13001 opaque x8b8g8r8 -> #x13000 a8b8g8r8)
    (mem-write 32 #x30000 #xFF000010 :le)
    (mem-write 32 #x30004 #x00FF0020 :le)
    (mem-write 32 #x30008 #x0000FF30 :le)
    (mem-write 32 #x3000C #x80808040 :le)
    (chk "blit-guest"
         (present-nv-blit-guest #x31000 4 4 16 #x30000 2 2 8 #x13001 #x13000
                                0 #x8000 0 #x8000 #xFFFFFFFF)
         1)
    (chk "blit-00" (mem-read 32 #x31000 :le) #xFF0000FF)
    (chk "blit-33" (mem-read 32 (+ #x31000 (* 15 4)) :le) #x808080FF)
    ;; Direct GPU Gouraud triangle rasterizer
    (dotimes (i 64)
      (mem-write 32 (+ #x32000 (* i 4)) #x11223344 :le))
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
    (chk "draw-tri-00" (mem-read 32 #x32000 :le) #xDF0F0FFF)
    (chk "draw-tri-77-out" (mem-read 32 (+ #x32000 (* (+ 56 7) 4)) :le) #x11223344)
    ;; Textured rectangle-list via present-nv-draw -> BLIT kernel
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
    (chk "draw-tex-rect-44" (mem-read 32 (+ #x32000 (* (+ (* 4 8) 4) 4)) :le) #xFF0000FF)
    (chk "draw-tex-rect-77" (mem-read 32 (+ #x32000 (* (+ (* 7 8) 7) 4)) :le) #x808080FF)
    (present-flush *present*)
    (chk "draws-gpu" *nv-gpu-draws* 2)
    (chk "draws-pr" (pr-draws *present*) 2)
    ;; A textured triangle list, and a rectangle list with a tiled texture: refused and counted, nothing drawn
    (let ((before (loop for i below 64 collect (mem-read 32 (+ #x32000 (* i 4)) :le))))
      (setf (gfx-ref g primitive topology) (gfx-code topology triangle-list)
            (gfx-ref g immediate count) 3)
      (present-nv-draw *present* g)
      (setf (gfx-ref g primitive topology) (gfx-code topology rectangle-list)
            (gfx-ref g immediate count) 2
            (gfx-ref g texture 0 layout) 1)
      (present-nv-draw *present* g)
      (setf (gfx-ref g texture 0 layout) 0)
      (chk "tex-refused-pixels" (loop for i below 64 collect (mem-read 32 (+ #x32000 (* i 4)) :le)) before)
      (chk "tex-refused-skipped" *nv-skipped* 2)
      (chk "tex-refused-gpu" *nv-gpu-draws* 2))
    ;; 16-bit colour clear and masked clear (#x13002 = a1b5g5r5, BE)
    (chk "pack-mask16" (present-nv-pack-mask16 #x13002 #x5) #x1F7C)
    (dotimes (i 32)
      (mem-write 32 (+ #x40000 (* i 4)) #xFFFFFFFF :le))
    (setf (gfx-ref g pass width) 16
          (gfx-ref g pass height) 4
          (gfx-ref g attachment 0 address) #x40000
          (gfx-ref g attachment 0 pitch) 32
          (gfx-ref g attachment 0 layout) 0
          (gfx-ref g color-target 0 format) #x13002)
    (gfx-clear g 1 0 1.0 0.0 0.0 1.0 1.0 0 0 0 4 2)
    (present-nv-clear *present* g)
    (gfx-clear-masked g 1 0 #x5 0.0 1.0 1.0 0.0 1.0 0 0 0 2 1)
    (present-nv-clear *present* g)
    (chk "clear16-masked" (mem-read 32 #x40000 :le) #x00FC00FC)
    (chk "clear16-full" (mem-read 32 #x40004 :le) #x1F801F80)
    (chk "clear16-oob" (mem-read 32 #x40028 :le) #xFFFFFFFF)
    ;; Tiled blit exceeding 104 KiB half staging (256x112 = 112 KiB dst, then 112 KiB -> 112 KiB src)
    (mem-write 32 #x100000 #x11223344 :le)
    (mem-write 32 (+ #x100000 (* (+ (* 111 256) 255) 4)) #x11223344 :le)
    (chk "blit-tiled-dst"
         (present-nv-blit-guest #x100000 256 112 1024 #x30000 2 2 8 #x13001 #x13000
                                0 #x0200 0 #x0492 #xFFFFFFFF)
         1)
    (chk "blit-tiled-dst-00" (mem-read 32 #x100000 :le) #xFF0000FF)
    (chk "blit-tiled-dst-bot" (mem-read 32 (+ #x100000 (* (+ (* 111 256) 255) 4)) :le) #x808080FF)
    (mem-write 32 #x180000 #x11223344 :le)
    (mem-write 32 (+ #x180000 (* (+ (* 111 256) 255) 4)) #x11223344 :le)
    (chk "blit-tiled-src"
         (present-nv-blit-guest #x180000 256 112 1024 #x100000 256 112 1024 #x13000 #x13000
                                0 #x10000 0 #x10000 #xFFFFFFFF)
         1)
    (chk "blit-tiled-src-00" (mem-read 32 #x180000 :le) #xFF0000FF)
    (chk "blit-tiled-src-bot" (mem-read 32 (+ #x180000 (* (+ (* 111 256) 255) 4)) :le) #x808080FF)
    ;; Tiled immediate draw exceeding 208 KiB staging (256x210 = 210 KiB)
    (mem-write 32 #x200000 #x11223344 :le)
    (mem-write 32 (+ #x200000 (* (+ (* 209 256) 255) 4)) #x11223344 :le)
    (setf (gfx-ref g pass width) 256
          (gfx-ref g pass height) 210
          (gfx-ref g attachment 0 address) #x200000
          (gfx-ref g attachment 0 pitch) 1024
          (gfx-ref g attachment 0 layout) 0
          (gfx-ref g color-target 0 format) #x13000
          (gfx-ref g blend 0 enable) 0
          (gfx-ref g blend 0 write-enable) 1
          (gfx-ref g blend 0 write-mask) #xF
          (gfx-ref g depth test) 0
          (gfx-ref g scissor 0 width) 256
          (gfx-ref g scissor 0 height) 210
          (gfx-ref g scissor 0 x) 0
          (gfx-ref g scissor 0 y) 0
          (gfx-ref g texture 0 enable) 0
          (gfx-ref g primitive topology) (gfx-code topology rectangle-list)
          (gfx-ref g immediate count) 2
          (gfx-ref g immediate 0 x) 0 (gfx-ref g immediate 0 y) 0 (gfx-ref g immediate 0 color) #x664422FF
          (gfx-ref g immediate 1 x) 256 (gfx-ref g immediate 1 y) 210 (gfx-ref g immediate 1 color) #x664422FF)
    (present-nv-draw *present* g)
    (chk "draw-tiled-00" (mem-read 32 #x200000 :le) #xFF224466)
    (chk "draw-tiled-bot" (mem-read 32 (+ #x200000 (* (+ (* 209 256) 255) 4)) :le) #xFF224466)
    (chk "show-guest-ref" (present-show-guest #x20000 4 2 16 0 0) 0)
    ;; Sync and async SM86/SM89 user kernel dispatch via present-nv-compute{,-at}
    (let* ((bmap (hostisa.nvrm::block-map gpucard::*card-0* 1))
           (out-off (+ (present-nv-buf-off) #x1000))
           (out-gpu (+ (present-nv-buf-gpu) #x1000))
           (kbuf-off (+ (present-nv-buf-off) #x2000))
           (kbuf-gpu (+ (present-nv-buf-gpu) #x2000)))
      (host-nvrm-arg-clear)
      (let ((kb (nvrm-arg-sm89-build-add-tid-kernel 0)))
        (host-nvrm-map-write-arg bmap (wrap 64 (present-nv-kern-off)) 0 kb)
        (host-nvrm-map-write-arg bmap (wrap 64 kbuf-off) 0 kb))
      (host-nvrm-arg-clear)
      (host-nvrm-arg-set64 0 out-gpu)
      (host-nvrm-arg-set32 8 #x3000)
      (host-nvrm-arg-set32 12 #x0040)
      (host-nvrm-map-write-arg bmap (wrap 64 (present-nv-cb0-off)) 0 256)
      (chk "compute" (present-nv-compute 1 1 1 8 1 1 256 16 0) 1)
      (chk "compute-0" (host-nvrm-map-read32 bmap out-off) #x3040)
      (chk "compute-7" (host-nvrm-map-read32 bmap (+ out-off (* 7 4))) #x3047)
      (host-nvrm-arg-clear)
      (host-nvrm-arg-set64 0 out-gpu)
      (host-nvrm-arg-set32 8 #x4000)
      (host-nvrm-arg-set32 12 #x0080)
      (host-nvrm-map-write-arg bmap (wrap 64 (present-nv-cb0-off)) 0 256)
      (chk "compute-async" (present-nv-compute-at kbuf-gpu 1 1 1 8 1 1 256 16 0 0) 1)
      (chk "compute-sync" (present-nv-sync) 1)
      (chk "compute-async-0" (host-nvrm-map-read32 bmap out-off) #x4080)
      (chk "compute-async-7" (host-nvrm-map-read32 bmap (+ out-off (* 7 4))) #x4087))
    ;; Picture / video mode / frame sync / show / close
    (present-video-mode 1280 720 16 9)
    (chk "video-w" *nv-video-w* 1280)
    (chk "video-h" *nv-video-h* 720)
    (chk "aspect-w" *nv-aspect-w* 16)
    (chk "aspect-h" *nv-aspect-h* 9)
    (chk "shown-w" *nv-shown-w* 1280)
    (chk "shown-h" *nv-shown-h* 720)
    (present-frame *present*)
    (chk "frame-synced" *nv-pending* 0)
    (chk "pic" (present-picture 4 4) 1)
    (present-picture-put 0 #x12345678)
    (present-show)
    (present-close)
    (chk "closed" (present-nv-gpu) 0)
    (chk "free-err" (nvrmx-free-err (hostisa.nvrm::cd-chan gpucard::*card-0*)) 0)
    (chk "ref-maps-empty" (length hostisa.nvrm::*nvrm-ref-maps*) 0)
    (chk "ref-objs-empty" (length hostisa.nvrm:*nvrm-ref-objects*) 0)
    ;; A heap that is refused leaves no channel and nothing allocated
    (hostisa.nvrm:nvrm-ref-enable :device #x2489 :arch #x0170 :impl #x04 :fb-size #x200000000)
    (setq hostisa.nvrm::*nvrm-ref-refuse-dma* (hostisa.nvrm::nvrmx-next-hmem (hostisa.nvrm::cd-chan gpucard::*card-0*)))
    (chk "no-heap-open" (present-open 64 64 2) 0)
    (setq hostisa.nvrm::*nvrm-ref-refuse-dma* 0)
    (chk "no-heap-gpu" (present-nv-gpu) 0)
    (chk "no-heap-maps" (length hostisa.nvrm::*nvrm-ref-maps*) 0)
    (chk "no-heap-objs" (length hostisa.nvrm:*nvrm-ref-objects*) 0)
    (present-close)
    ;; A card whose 3D class RM refuses, then one whose channel stops at its bind: said once, and the presenter clears
    (dolist (step '(1 2))
      (hostisa.nvrm:nvrm-ref-enable :device #x2489 :arch #x0170 :impl #x04 :fb-size #x200000000)
      (if (= step 1)
          (setq hostisa.nvrm::*nvrm-ref-refuse-class* #xC797)
          (setq hostisa.nvrm::*nvrm-ref-refuse-bind* #xC797))
      (chk "no-3d-open" (present-open 64 64 2) 0)
      (chk "no-3d-gpu" (present-nv-gpu) 1)
      (chk "no-3d-fill" (present-nv-fill-gpu (present-nv-buf-gpu) 4 2 4 #xAABBCCDD #xFFFFFFFF) 1)
      (chk "no-3d-filled" (host-nvrm-map-read32 (hostisa.nvrm::block-map gpucard::*card-0* 1) (+ (present-nv-buf-off) 16)) #xAABBCCDD)
      (present-close)
      (chk "no-3d-maps" (length hostisa.nvrm::*nvrm-ref-maps*) 0)
      (chk "no-3d-objs" (length hostisa.nvrm:*nvrm-ref-objects*) 0))
    ;; Work that never ends: said once with its number, and the card is not used after it; closing still gives all back
    (hostisa.nvrm:nvrm-ref-enable :device #x2489 :arch #x0170 :impl #x04 :fb-size #x200000000)
    (chk "late-open" (present-open 64 64 2) 0)
    (chk "late-fill" (present-nv-fill-gpu (present-nv-buf-gpu) 4 2 4 1 #xFFFFFFFF) 1)
    (setq *nv-last* (+ *nv-last* 1) *nv-pending* 1)
    (chk "late-sync" (present-nv-sync) 0)
    (chk "late-gpu" (present-nv-gpu) 0)
    (chk "late-fill-refused" (present-nv-fill-gpu #x1000 4 2 4 1 #xFFFFFFFF) 0)
    (chk "late-sync-again" (present-nv-sync) 0)
    (present-close)
    (chk "late-maps" (length hostisa.nvrm::*nvrm-ref-maps*) 0)
    (chk "late-objs" (length hostisa.nvrm:*nvrm-ref-objects*) 0)
    (format t "nvrm_present: ~A~%" (if (= ok 1) "PASS" "FAIL"))))
