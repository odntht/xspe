;;;; present.lisp - evaluated tests for XSPE_GPU=d3dkmt_nv presenter (clear, masked clear, compute).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(hostisa.d3dkmt.nv:d3dkmt-nv-ref-enable)

(let ((ok 1)
      (g (make-gfx)))
  (flet ((chk (name got exp)
           (unless (eql got exp)
             (setq ok 0)
             (format t "FAIL ~A: got ~S expected ~S~%" name got exp))))
    (chk "open" (present-open 64 64 2) 0)
    (chk "nv-gpu" (present-nv-gpu) 1)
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
      (chk "stg-64k" (present-nv-buf-cap) #x10000))
    ;; Direct GPU buffer 2D fill + masked RMW via SM89 fill-kernel on :nv ref
    (let ((bgpu (present-nv-buf-gpu))
          (bcpu (+ (hostisa.d3dkmt.nv::block-place gpucard::*card-0* (present-nv-buf)) (wrap 64 (present-nv-buf-off)))))
      (chk "fill-full" (present-nv-fill-gpu bgpu 4 2 4 #xAABBCCDD #xFFFFFFFF) 1)
      (chk "fill-masked" (present-nv-fill-gpu bgpu 2 1 4 #x00110022 #x00FF00FF) 1)
      (chk "gpu-00" (host-d3dkmt-read-u32 bcpu) #xAA11CC22)
      (chk "gpu-02" (host-d3dkmt-read-u32 (+ bcpu 8)) #xAABBCCDD)
      (chk "gpu-10" (host-d3dkmt-read-u32 (+ bcpu 16)) #xAABBCCDD))
    ;; Guest RAM colour clear + partial channel mask clear via core:gfx -> GPU fill -> mem-write
    (dotimes (i 32)
      (mem-write 32 (+ #x20000 (* i 4)) #x11223344 :le))
    (setf (gfx-ref g pass width) 8
          (gfx-ref g pass height) 4
          (gfx-ref g attachment 0 address) #x20000
          (gfx-ref g attachment 0 pitch) 32
          (gfx-ref g attachment 0 layout) 0
          (gfx-ref g color-target 0 format) #x13000)
    ;; Full clear on 4x2 rect at (0,0) with (1.0, 0.5, 0.25, 1.0) -> LE 0xFF8040FF
    (gfx-clear g 1 0 1.0 0.5 0.25 1.0 1.0 0 0 0 4 2)
    (present-clear *present* g)
    ;; Masked clear (write-mask #x5 = R|B) on 2x1 rect at (0,0) with (0.0, 1.0, 0.0, 1.0) -> R=00, B=00 -> LE 0xFF800000
    (gfx-clear-masked g 1 0 #x5 0.0 1.0 0.0 1.0 1.0 0 0 0 2 1)
    (present-clear *present* g)
    (chk "guest-00-masked" (mem-read 32 #x20000 :le) #x008000FF)
    (chk "guest-00-masked-be" (mem-read 32 #x20000 :be) #xFF008000)
    (chk "guest-02-full" (mem-read 32 #x20008 :le) #xFF8040FF)
    (chk "guest-05-oob" (mem-read 32 #x20014 :le) #x11223344)
    (chk "guest-13-full" (mem-read 32 (+ #x20000 (* (+ 8 3) 4)) :le) #xFF8040FF)
    ;; Unsupported depth clear falls back and increments fallback counter
    (gfx-clear g 2 0 0.0 0.0 0.0 0.0 1.0 0 0 0 4 2)
    (present-clear *present* g)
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
    (present-clear *present* g)
    (chk "depth-00-le" (mem-read 32 #x24000 :le) #xFFFFFF33)
    (chk "depth-00-be" (mem-read 32 #x24000 :be) #x33FFFFFF)
    (chk "depth-05-oob" (mem-read 32 #x24014 :le) #xA5112233)
    (chk "clears-gpu-ds" *nv-gpu-clears* 3)
    (chk "clears-fb-ds" *nv-fallback-clears* 1)
    ;; Wave 2: 2D scaled PRMT blit in guest RAM (#x13001 opaque x8b8g8r8 -> #x13000 a8b8g8r8)
    (mem-write 32 #x30000 #xFF000010 :le) ; BE x=10, B=00, G=00, R=FF
    (mem-write 32 #x30004 #x00FF0020 :le) ; BE x=20, B=00, G=FF, R=00
    (mem-write 32 #x30008 #x0000FF30 :le) ; BE x=30, B=FF, G=00, R=00
    (mem-write 32 #x3000C #x80808040 :le) ; BE x=40, B=80, G=80, R=80
    (chk "blit-guest"
         (present-nv-blit-guest #x31000 4 4 16 #x30000 2 2 8 #x13001 #x13000
                                0 #x8000 0 #x8000 #xFFFFFFFF)
         1)
    (chk "blit-00" (mem-read 32 #x31000 :le) #xFF0000FF)
    (chk "blit-33" (mem-read 32 (+ #x31000 (* 15 4)) :le) #x808080FF)
    ;; Wave 2: Direct GPU Gouraud triangle rasterizer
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
    (present-draw *present* g)
    ;; Inside (0,0) pixel center (0.5, 0.5): R=223 (#xDF), G=15 (#x0F), B=15 (#x0F), A=255 (#xFF) -> #xDF0F0FFF
    (chk "draw-tri-00" (mem-read 32 #x32000 :le) #xDF0F0FFF)
    (chk "draw-tri-77-out" (mem-read 32 (+ #x32000 (* (+ 56 7) 4)) :le) #x11223344)
    ;; Wave 2: Textured rectangle-list via present-draw -> BLIT kernel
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
    (present-draw *present* g)
    (chk "draw-tex-rect-44" (mem-read 32 (+ #x32000 (* (+ (* 4 8) 4) 4)) :le) #xFF0000FF)
    (chk "draw-tex-rect-77" (mem-read 32 (+ #x32000 (* (+ (* 7 8) 7) 4)) :le) #x808080FF)
    (present-flush *present*)
    (chk "draws-gpu" *nv-gpu-draws* 2)
    (chk "draws-pr" (pr-draws *present*) 2)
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
    (present-clear *present* g)
    (gfx-clear-masked g 1 0 #x5 0.0 1.0 1.0 0.0 1.0 0 0 0 2 1)
    (present-clear *present* g)
    (chk "clear16-masked" (mem-read 32 #x40000 :le) #x00FC00FC)
    (chk "clear16-full" (mem-read 32 #x40004 :le) #x1F801F80)
    (chk "clear16-oob" (mem-read 32 #x40028 :le) #xFFFFFFFF)
    ;; Tiled blit exceeding half staging (48 KiB dst from 2x2 src, then 48 KiB -> 48 KiB src > half)
    (mem-write 32 #x100000 #x11223344 :le)
    (mem-write 32 (+ #x100000 (* (+ (* 95 128) 127) 4)) #x11223344 :le)
    (chk "blit-tiled-dst"
         (present-nv-blit-guest #x100000 128 96 512 #x30000 2 2 8 #x13001 #x13000
                                0 #x0400 0 #x0555 #xFFFFFFFF)
         1)
    (chk "blit-tiled-dst-00" (mem-read 32 #x100000 :le) #xFF0000FF)
    (chk "blit-tiled-dst-bot" (mem-read 32 (+ #x100000 (* (+ (* 95 128) 127) 4)) :le) #x808080FF)
    (mem-write 32 #x140000 #x11223344 :le)
    (mem-write 32 (+ #x140000 (* (+ (* 95 128) 127) 4)) #x11223344 :le)
    (chk "blit-tiled-src"
         (present-nv-blit-guest #x140000 128 96 512 #x100000 128 96 512 #x13000 #x13000
                                0 #x10000 0 #x10000 #xFFFFFFFF)
         1)
    (chk "blit-tiled-src-00" (mem-read 32 #x140000 :le) #xFF0000FF)
    (chk "blit-tiled-src-bot" (mem-read 32 (+ #x140000 (* (+ (* 95 128) 127) 4)) :le) #x808080FF)
    ;; Tiled immediate draw exceeding 64 KiB staging (128x160 = 80 KiB)
    (mem-write 32 #x200000 #x11223344 :le)
    (mem-write 32 (+ #x200000 (* (+ (* 159 128) 127) 4)) #x11223344 :le)
    (setf (gfx-ref g pass width) 128
          (gfx-ref g pass height) 160
          (gfx-ref g attachment 0 address) #x200000
          (gfx-ref g attachment 0 pitch) 512
          (gfx-ref g attachment 0 layout) 0
          (gfx-ref g color-target 0 format) #x13000
          (gfx-ref g blend 0 enable) 0
          (gfx-ref g blend 0 write-enable) 1
          (gfx-ref g blend 0 write-mask) #xF
          (gfx-ref g depth test) 0
          (gfx-ref g scissor 0 width) 128
          (gfx-ref g scissor 0 height) 160
          (gfx-ref g scissor 0 x) 0
          (gfx-ref g scissor 0 y) 0
          (gfx-ref g texture 0 enable) 0
          (gfx-ref g primitive topology) (gfx-code topology rectangle-list)
          (gfx-ref g immediate count) 2
          (gfx-ref g immediate 0 x) 0 (gfx-ref g immediate 0 y) 0 (gfx-ref g immediate 0 color) #x664422FF
          (gfx-ref g immediate 1 x) 128 (gfx-ref g immediate 1 y) 160 (gfx-ref g immediate 1 color) #x664422FF)
    (present-draw *present* g)
    (chk "draw-tiled-00" (mem-read 32 #x200000 :le) #xFF224466)
    (chk "draw-tiled-bot" (mem-read 32 (+ #x200000 (* (+ (* 159 128) 127) 4)) :le) #xFF224466)
    (chk "show-guest-ref" (present-show-guest #x20000 4 2 16 0 0) 0)
    ;; Direct SM89 user kernel dispatch via present-nv-compute
    (host-d3dkmt-arg-clear)
    (let ((kb (d3dkmt-nv-sm89-build-add-tid-kernel 0))
          (out-cpu (+ (+ (hostisa.d3dkmt.nv::block-place gpucard::*card-0* (present-nv-buf)) (wrap 64 (present-nv-buf-off))) #x1000))
          (out-gpu (+ (present-nv-buf-gpu) #x1000)))
      (host-d3dkmt-write-mem (+ (hostisa.d3dkmt.nv::block-place gpucard::*card-0* 1) (wrap 64 (present-nv-kern-off))) 0 kb)
      (host-d3dkmt-arg-clear)
      (host-d3dkmt-arg-set64 0 out-gpu)
      (host-d3dkmt-arg-set32 8 #x3000)
      (host-d3dkmt-arg-set32 12 #x0040)
      (host-d3dkmt-write-mem (+ (hostisa.d3dkmt.nv::block-place gpucard::*card-0* 1) (wrap 64 (present-nv-cb0-off))) 0 256)
      (chk "compute" (present-nv-compute 1 1 1 8 1 1 256 16 0) 1)
      (chk "compute-0" (host-d3dkmt-read-u32 out-cpu) #x3040)
      (chk "compute-7" (host-d3dkmt-read-u32 (+ out-cpu (* 7 4))) #x3047))
    ;; Picture / video mode / frame sync / show path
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
    ;; A lost device: its fence is all ones. Said once, and the card is not used after it; it opens again
    (chk "lost-open" (present-open 64 64 2) 0)
    (chk "lost-fill" (present-nv-fill-gpu (present-nv-buf-gpu) 4 2 4 1 #xFFFFFFFF) 1)
    (setf (third (hostisa.d3dkmt::d3dkmt-ref-fence-entry
                  (hostisa.d3dkmt.nv::d3dnvx-hw-fence-cpu-va (hostisa.d3dkmt.nv::cd-chan gpucard::*card-0*)) :by-va t))
          #xFFFFFFFFFFFFFFFF)
    (setq *nv-pending* 1)
    (chk "lost-sync" (present-nv-sync) 0)
    (chk "lost-gpu" (present-nv-gpu) 0)
    (chk "lost-fill-refused" (present-nv-fill-gpu #x1000 4 2 4 1 #xFFFFFFFF) 0)
    ;; the program goes on: a picture is still taken and shown
    (chk "lost-picture" (present-picture 4 4) 1)
    (present-picture-put 0 #x12345678)
    (present-show)
    (present-frame *present*)
    (chk "lost-still" (present-nv-gpu) 0)
    (present-close)
    (chk "lost-allocations" (length hostisa.d3dkmt:*d3dkmt-ref-sysmems*) 0)
    (chk "open-again" (present-open 64 64 2) 0)
    (chk "open-again-gpu" (present-nv-gpu) 1)
    (present-close)
    (format t "d3dkmt_nv_present: ~A~%" (if (= ok 1) "PASS" "FAIL"))))
