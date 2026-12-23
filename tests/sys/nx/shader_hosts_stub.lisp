;;;; shader_hosts_stub.lisp - minimal package/macro stubs to test gpuvk-sm53 & gpuvk-sm86 host policy.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.vk
  (:use :cl)
  (:export #:vk-extension #:vk-feature #:vk-limit #:shader-fma-float32
           #:shader-signed-zero-inf-nan-preserve-float32
           #:shader-denorm-preserve-float32
           #:shader-denorm-flush-to-zero-float32))
(in-package :isa.vk)
(defvar *test-fma* nil)
(defvar shader-fma-float32 'shader-fma-float32)
(defvar shader-signed-zero-inf-nan-preserve-float32 nil)
(defvar shader-denorm-preserve-float32 nil)
(defvar shader-denorm-flush-to-zero-float32 nil)
(defun vk-extension (name) (and *test-fma* (string= name "VK_KHR_shader_fma")))
(defun vk-feature (name) (and *test-fma* (eq name 'shader-fma-float32)))
(defun vk-limit (name) (declare (ignore name)) nil)

(defpackage :dev.gpu.nvgpu
  (:use :cl)
  (:export #:mx-vk-const-word #:mx-sph4-read #:mx-load-code128))

(defpackage :isel
  (:use :cl :core)
  (:export #:define-handle-tracker #:define-spv-translator #:define-sm86-translator
           #:sm86spv-xl #:make-sm86spv-xl #:sm86spv-setup-sph4 #:sm86spv-setup-dual-vs #:sm86spv-code))
(in-package :isel)
(defmacro define-handle-tracker (&rest args) (declare (ignore args)) nil)
(defmacro define-spv-translator (&rest args) (declare (ignore args)) nil)
(defmacro define-sm86-translator (&rest args) (declare (ignore args)) nil)
(defstruct mxspv-xl)
(defstruct sm86spv-xl (code (make-array 1 :element-type '(unsigned-byte 32) :initial-element 0)))

(defpackage :isa.nvsass
  (:use :cl :core)
  (:export #:*sm53-xl-names*))
(in-package :isa.nvsass)
(defconstant +cb-words+ 16384)
(defvar *sm53-xl-names* nil)
