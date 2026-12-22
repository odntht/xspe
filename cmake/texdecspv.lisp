;;;; texdecspv.lisp - compile compressed texture decoders (texdecg -> core:grv -> grvspv) at build time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Run once per build by cmake/texdec.cmake via cmake/isplans.cmake. Emits a Lisp file defining
;;;; *TEXDEC-SPV-DATA*, *TEXDEC-SPV-OFF*, and *TEXDEC-SPV-LEN* (40 slots: 1..19 integer/UNORM/SNORM/HDR,
;;;; 20+k float-output variants for BC4/BC5/EAC R32/R32G32 SFLOAT) so the Vulkan presenter loads prebuilt
;;;; SPIR-V compute modules at runtime without compiling grv or embedding hand-written SPIR-V emitters.

(in-package :present)

(let ((offs (make-array 40 :element-type 'u32 :initial-element 0))
      (lens (make-array 40 :element-type 'u32 :initial-element 0))
      (chunks nil)
      (total 0))
  (setq isel::*grv-group-log2* 6
        *sxg-cd-priv-binding* 3
        *sxg-cd-priv-shift* 2
        isel:*gs-sb-flat* 1
        isel:*gs-sb-set* 1
        isel:*gs-sb-base* 2
        isel:*gs-sb-readonly* 0
        isel:*gs-local-x* 64
        isel:*gs-local-y* 1
        isel:*gs-local-z* 1
        isel:*gs-nan-preserve* 0
        isel:*gs-denorm-preserve* 0
        isel:*gs-use-iface* 0
        isel:*gs-harness* 0
        isel:*gs-const-pool-words* +sxg-cd-pool-words+)
  (dotimes (i +sxg-cd-pool-words+)
    (setf (aref isel:*gs-const-pool-data* i) (aref *sxg-cd-pool-data* i)))
  (flet ((compile-slot (slot kind flt)
           (setq isel:*gs-priv-words* (texdecg-frame kind))
           (texdecg-body kind flt)
           (let ((n (isel:grvspv-compile-stage (gfx-code shade-stage compute))))
             (when (= n 0)
               (error "texdecspv: failed codec slot ~D (kind ~D float ~D): why=~D kind=~D"
                      slot kind flt isel:*grvspv-why* isel:*grvspv-why-kind*))
             (let ((copy (make-array n :element-type 'u32)))
               (dotimes (i n) (setf (aref copy i) (aref isel:*gs-words* i)))
               (setf (aref offs slot) total (aref lens slot) n)
               (incf total n)
               (push copy chunks)))))
    (loop for k from 1 below +texdec-count+ do (compile-slot k k 0))
    (loop for k from 1 below +texdec-count+ when (texdec-float-kind-p k) do
      (compile-slot (+ k 20) k 1)))
  (format t ";;;; texdecspv.lisp - precompiled texdecg -> grvspv compute SPIR-V modules (generated, do not edit).~%")
  (format t ";;;; SPDX-License-Identifier: GPL-3.0-or-later~%~%(in-package :present)~%~%")
  (format t "(declaim (type (simple-array u32 (~D)) *texdec-spv-data*)~%" total)
  (format t "         (type (simple-array u32 (40)) *texdec-spv-off* *texdec-spv-len*))~%")
  (format t "(defparameter *texdec-spv-off* (make-array 40 :element-type 'u32 :initial-contents '(~{~D~^ ~})))~%"
          (loop for i below 40 collect (aref offs i)))
  (format t "(defparameter *texdec-spv-len* (make-array 40 :element-type 'u32 :initial-contents '(~{~D~^ ~})))~%"
          (loop for i below 40 collect (aref lens i)))
  (format t "(defparameter *texdec-spv-data*~%  (make-array ~D :element-type 'u32 :initial-contents '(" total)
  (let ((col 0))
    (dolist (c (nreverse chunks))
      (dotimes (i (length c))
        (when (= (mod col 12) 0) (format t "~%    "))
        (format t "~D " (aref c i))
        (incf col))))
  (format t ")))~%"))
