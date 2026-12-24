;;;; gpuvk-sm86.lisp - GA10F / SM86 SPIR-V translator instantiation and shader loader glue for Vulkan.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded by src/sys/ounce/files.cmake (when XSPE_NVSASS_MODEL is sm86 and XSPE_GPU_HAS_VK is ON)
;;;; after src/present and src/isel/guest-sm86.lisp, before src/sys/nx/gpudraw.lisp. Instantiates
;;;; ISEL:SM86SPV via DEFINE-SM86-TRANSLATOR (mirroring src/sys/nx/gpuvk-sm53.lisp) and provides
;;;; SM86 SPH v4 header setup and 128-bit instruction read over GMMU-TRANSLATE; gpuvk.lisp
;;;; parameterizes its single translation, emission, caching, and diagnostic path over package
;;;; SM86VK when loaded, skipping SM53's translator instantiation.

(in-package :isel)
(defmacro sm86-define-spv ()
  `(define-sm86-translator sm86spv
     :hosts ,(if (not (eq (build-value :mode :hle) :hle))
                 '(:spv-float-flush :spv-float)
                 '(:spv-float-flush-any :spv-float-any))
     ;; only the float controls that the build's device has, as the SM53 translator does
     :device-modes ,(append (and (isa.vk:vk-limit isa.vk::shader-signed-zero-inf-nan-preserve-float32) '(:nan-preserve))
                            (and (isa.vk:vk-limit isa.vk::shader-denorm-preserve-float32) '(:denorm-preserve))
                            (and (isa.vk:vk-limit isa.vk::shader-denorm-flush-to-zero-float32) '(:denorm-flush)))))
(sm86-define-spv)

(defpackage :sm86vk
  (:use :cl :core)
  (:export #:*sm86vk-xl* #:sm86vk-setup #:sm86vk-load-code
           #:*sm86vk-unmapped* #:sm86vk-reset-faults))

(in-package :sm86vk)

(declaim (type isel:sm86spv-xl *sm86vk-xl*)
         (type (simple-array (unsigned-byte 32) (32)) *sm86vk-sph-a* *sm86vk-sph-b*))
(defvar *sm86vk-xl* (isel:make-sm86spv-xl))
(defvar *sm86vk-sph-a* (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0))
(defvar *sm86vk-sph-b* (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0))

(declaim (type (unsigned-byte 32) *sm86vk-unmapped*))
(defvar *sm86vk-unmapped* 0)

(defun sm86vk-reset-faults ()
  "Reset the unmapped GPU virtual address fault counter."
  (setq *sm86vk-unmapped* 0)
  nil)

(defun sm86vk-fault (n)
  "N unmapped words counted in *SM86VK-UNMAPPED* -> N"
  (declare (type (unsigned-byte 32) n))
  (setq *sm86vk-unmapped* (min #xFFFFFFFF (+ *sm86vk-unmapped* n)))
  n)

(defun sm86vk-setup (stage a b half)
  "Read SPH v4 header(s) at B (and VertexA A when /= 0, MX-SPH4-READ) and configure *SM86VK-XL* -> 1 on success,
   0 on refusal"
  (declare (type (unsigned-byte 8) stage) (type (unsigned-byte 64) a b) (type (unsigned-byte 32) half))
  (cond ((= b 0) 0)
        ((/= (sm86vk-fault (dev.gpu.nvgpu:mx-sph4-read b *sm86vk-sph-b*)) 0) 0)
        ((= a 0) (isel:sm86spv-setup-sph4 *sm86vk-xl* *sm86vk-sph-b* stage 1))
        ((= half 0) 0)
        ((/= (sm86vk-fault (dev.gpu.nvgpu:mx-sph4-read a *sm86vk-sph-a*)) 0) 0)
        (t (isel:sm86spv-setup-dual-vs *sm86vk-xl* *sm86vk-sph-a* 0 half *sm86vk-sph-b* half (* 2 half)))))

(defun sm86vk-load-code (base start count)
  "Read COUNT 128-bit SM86 instruction words following the 128-byte SPH v4 header at BASE into *SM86VK-XL*
   (MX-LOAD-CODE128) -> 1, or 0 when they do not fit or a word is unmapped"
  (declare (type (unsigned-byte 64) base) (type (unsigned-byte 32) start count))
  (let* ((code (isel:sm86spv-code *sm86vk-xl*)) (cap (length code)))
    (declare (type (unsigned-byte 32) cap))
    (if (or (> start cap) (> count (- cap start)))
        0
        (if (= (sm86vk-fault (dev.gpu.nvgpu:mx-load-code128 base code start count)) 0) 1 0))))
