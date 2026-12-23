;;;; chip.lisp - the build's model as the host reads it: its own properties and its generation's (devinfo.lisp), and the chip check against the reference kernel.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded with the model kbl (the test i915_chip): what kbl.lisp gives and what gen 9's entry adds, then
;;;; I915-DRM-CHECK-CHIP on the reference node reporting the model's own device (taken: 1) and Coffee Lake's
;;;; 3E98, the other gen 9.5 GT2 (refused: 0, both ids named). Loaded with cfl (i915_chip_cfl), a model of two ids: both
;;;; taken, Kaby Lake's 5921 refused with all three named. The counts of subslices and EUs are the model's until
;;;; the chip says its own: 23 EUs (an HD 620 with one fused off), then a kernel that refuses the question.

(in-package :isa.i915)

(let ((m (i915-model)))
  (format t "model ~(~A~): ~A, gen ~D, the ~A encoding, device 8086:~4,'0X~%" m (model-prop m :doc) (i915-gen)
          (i915-encoding) (model-prop m :device-id))
  (format t "its own: GT ~D, ~D slice of ~D subslices of ~D EUs, ~D L3 banks~%" (model-prop m :gt)
          (model-prop m :num-slices) (model-prop m :num-subslices) (model-prop m :max-eus-per-subslice)
          (model-prop m :l3-banks))
  (format t "its generation's:~{ ~(~A~) ~A~}~%"
          (loop for (k v) on (i915-gen-facts (i915-gen)) by #'cddr append (list k (model-prop m k)))))

(let ((d (make-i915-drm)))
  (format t "open: ~D~%" (i915-drm-open d))
  (format t "before the check: ~D subslices, ~D EUs~%" (drm-subslices d) (drm-eus d))
  (setq *drm-ref-eus* 23)
  (format t "the model's own device: ~D~%" (i915-drm-check-chip d))
  (format t "the chip's: ~D subslices, ~D EUs~%" (drm-subslices d) (drm-eus d))
  (unless (= (drm-eus d) 23) (error "the chip has 23 EUs, the host took ~D" (drm-eus d)))
  (setq *drm-ref-eus* -19)
  (format t "no EU count from the kernel: ~D, ~D EUs~%" (i915-drm-check-chip d) (drm-eus d))
  (setq *drm-ref-eus* nil)
  ;; every id of the model, then the other gen 9.5 GT2's
  (dolist (id (rest (drm-model-ids)))
    (setq *drm-ref-chip* id *drm-ref-eus* 23)
    (unless (and (= (i915-drm-check-chip d) 1) (= (drm-eus d) 23)) (error "device ~4,'0X is the model's" id))
    (format t "device ~4,'0X, the model's too, 23 EUs of its own: taken~%" id))
  (setq *drm-ref-eus* nil *drm-ref-chip* (if (= (model-prop (i915-model) :device-id) #x3E98) #x5921 #x3E98))
  (format t "device ~4,'0X: ~D~%" *drm-ref-chip* (i915-drm-check-chip d))
  (setq *drm-ref-chip* 0)
  (i915-drm-close d))
