;;;; dx12rdna.lisp - Direct3D 12 (isa.dx12:stream) -> RDNA 2 (present:amframe + grvrdna) against the reference kmd.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The reference (src/isa/rdna/kmd.lisp, *AMDGPU-REF-MODE* :amdgpu) records the ioctls and runs no kernel:
;;;; the test reads what the stream asked of the GPU. 1. the DXGI formats whose clear colour is packed, and
;;;; the D3D float -> UNORM rule at its edges ([D3D11FS] 3.2.3.6). 2. a clear of a target in guest memory:
;;;; the fill's arguments. 3. a clear of a format not described, and a draw: refused, said once, counted.
;;;; 4. a dispatch of a DXIL kernel (grvop.lisp -> grvrdna.lisp): its dwords in buffer 1, its io words, and the IB's
;;;; COMPUTE_PGM_RSRC1 with the float mode it was proved under (F0h, not the fill kernel's C0h).

(defpackage :dx12rdna-test (:use :cl :core :isa.dx12 :present))
(in-package :dx12rdna-test)

(setq *print-pretty* nil)
(defun present::present-pair-summary () (format t "the pair's summary~%"))
(defun fmt (name) (isa.dx12::dx12-find-value name))
(defconstant +dx12-float-mode+ #xF0)

(defun flush-dx12-am ()
  (present-am-gfx-flush (dxs-gfx *dx12-stream*) (dxs-clear-serial *dx12-stream*) (dxs-draw-serial *dx12-stream*)
    (dxs-t-ea *dx12-stream*) (dxs-t-pitch *dx12-stream*) (dxs-t-w *dx12-stream*)
    (dxs-t-h *dx12-stream*) (dxs-t-fmt *dx12-stream*) dx12-clear-format-p dx12-pack-clear
    "dx12rdna: a clear of a render target with no guest memory named (dx12rdna-set-target): refused, counted"
    "dx12rdna: a clear of a format that is not 4 bytes of UNORM channels (sRGB, float, integer, depth): its conversion is not described yet; refused, counted"
    "dx12rdna: a draw: the amdgpu host has no graphics ring yet (compute only); refused, counted"))

;; 1. the packed formats, and the rule
(format t "packed:~{ ~A~}~%"
        (mapcar (lambda (p) (core::tf-name (core::texfmt-find (car p)))) (dx12-pack-plans)))
(dolist (c (list 0.0 1.0 0.5 (/ 1.0 255.0) (/ 0.5 255.0) 2.0 -1.0 (core:bits-f32 #x7F800000) (core:bits-f32 #xFF800000) (core:bits-f32 #x7FC00000)))
  (format t "unorm8 ~S -> ~D, unorm10 -> ~D, unorm2 -> ~D~%" c (dx12-unorm c 8)
          (dx12-unorm c 10) (dx12-unorm c 2)))
(dolist (n '("DXGI_FORMAT_R8G8B8A8_UNORM" "DXGI_FORMAT_B8G8R8A8_UNORM" "DXGI_FORMAT_B8G8R8X8_UNORM"
             "DXGI_FORMAT_R10G10B10A2_UNORM" "DXGI_FORMAT_R16G16_UNORM" "DXGI_FORMAT_R8G8B8A8_UNORM_SRGB"
             "DXGI_FORMAT_R32_FLOAT" "DXGI_FORMAT_B5G6R5_UNORM"))
  (format t "~A: ~D, (0.25 0.5 0.75 1.0) -> ~8,'0X~%" n (dx12-clear-format-p (fmt n))
          (dx12-pack-clear (fmt n) 0.25 0.5 0.75 1.0)))

;; 2. a clear of an 8 x 4 target of R8G8B8A8_UNORM at guest 4000h, rows 64 bytes apart: the rectangle 2 1 3 2
(setq isa.rdna::*amdgpu-ref-mode* :amdgpu isa.rdna::*amdgpu-ref-nodes* '((152 #x7590) (149 #x13C0)))
(dx12-stream-reset) (present-am-gfx-reset)
(format t "open ~D, gpu ~D~%" (present-open 64 64 2) (present-am-gpu))
(dx12-stream-set-guest-target 0 #x4000 64 8 4 (fmt "DXGI_FORMAT_R8G8B8A8_UNORM"))
(dx12-stream-clear-rtv 0 0.25 0.5 0.75 1.0 2 1 3 2) (flush-dx12-am)
(format t "the clear's arguments: ~X ~8,'0X; clears ~D, refused ~D~%"
        (present::host-amdgpu-map-read64 (aref (present::amdgpu-bo-map (present::am-device)) 2) 0)
        (present::host-amdgpu-map-read32 (aref (present::amdgpu-bo-map (present::am-device)) 2) 8)
        *am-gfx-clears* *am-gfx-clears-refused*)
;; the whole target (W and H 0), cut to it; a rectangle outside it: nothing
(dx12-stream-clear-rtv 0 1.0 0.0 0.0 1.0 0 0 0 0) (flush-dx12-am)
(dx12-stream-clear-rtv 0 1.0 0.0 0.0 1.0 9 0 4 4) (flush-dx12-am)
(format t "the whole target, then outside it: clears ~D, the batch's pixels ~D~%" *am-gfx-clears*
        present::*am-batch-px*)

;; 3. the refusals, each said once
(dx12-stream-set-guest-target 1 #x5000 64 8 4 (fmt "DXGI_FORMAT_R32_FLOAT"))
(dx12-stream-om-set-render-targets 0 0 0)
(setf (aref (dxs-rtvs *dx12-stream*) 1) 77 (dxs-rtv-count *dx12-stream*) 2)
(dx12-stream-clear-rtv 77 1.0 0.0 0.0 1.0 0 0 0 0) (flush-dx12-am)
(dx12-stream-clear-rtv 77 1.0 0.0 0.0 1.0 0 0 0 0) (flush-dx12-am)
(dx12-stream-draw-instanced 3 1 0 0) (flush-dx12-am)
(dx12-stream-draw-instanced 3 1 0 0) (flush-dx12-am)
(format t "refused: clears ~D, draws ~D; clears done ~D~%" *am-gfx-clears-refused* *am-gfx-draws-refused*
        *am-gfx-clears*)
(flush-dx12-am)
(format t "the frame's end: ~D~%" (present-am-submit))

;; 4. a dispatch: (a + b) xor 1000, its result to guest 6000h
(present-am-define-compute-kernel *k* +k-n+ +k-vgprs+ +k-in+ isel:dxil-op-lambda
  ((t0 "add" :u32 (:u32 :u32) (a b)) (t1 "xor" :u32 (:u32 :u32) (t0 1000))))
(setq isa.rdna::*amdgpu-ref-trace* nil)
(format t "dispatch: ~D, dispatches ~D~%" (present-am-gfx-dispatch *k* +k-n+ +k-vgprs+ +dx12-float-mode+ +k-in+ 5 7 #x6000)
        *am-gfx-dispatches*)
(format t "the kernel in buffer 1 at 1024 (~D dwords):~{ ~8,'0X~}~%" +k-n+
        (loop for i below +k-n+
              collect (present::host-amdgpu-map-read32 (aref (present::amdgpu-bo-map (present::am-device)) 1) (+ 1024 (* 4 i)))))
(format t "its io words at 3584:~{ ~8,'0X~}~%"
        (loop for i below 3
              collect (present::host-amdgpu-map-read32 (aref (present::amdgpu-bo-map (present::am-device)) 2) (+ 3584 (* 4 i)))))
(let ((ib (loop for k below (ash present::*am-job-bytes* -2)
                collect (present::host-amdgpu-map-read32 (aref (present::amdgpu-bo-map (present::am-device)) 0) (* 4 k)))))
  (format t "the IB (~D dwords):~{ ~8,'0X~}~%" (length ib) ib))
(present-am-submit) (present-close)
(format t "close 0~%")
