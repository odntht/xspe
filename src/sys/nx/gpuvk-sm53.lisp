;;;; gpuvk-sm53.lisp - SM53 SPIR-V translator (MXSPV) and bindless handle tracker for Switch.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded before gpuvk.lisp when isa.nvsass sm53 is present.

(in-package :isa.nvsass)

;;; ---- the programs (step 9f) ----------------------------------------------------------------------------------
;;; The translator of the build (src/isel/spvxl.lisp) on SM53: the attribute spaces as the stage's interface
;;; (MX-SPH-IFACE fills it from the header), the constant banks through the draw's data block (set 1 binding 2:
;;; entry 18 g + b of its table the bank b of bind group g, at words 2 e and 2 e + 1 its first word and its
;;; size in words; a word past the size reads 0, a bank past 17 reads 0). LDC from a register reads a bank at an
;;; index read at run time (the array's tile, gpuxl.lisp): its module reads all 18 banks. The instructions are
;;; those step 9's tests cover (straight-line integer and float code, the attribute words); a program with
;;; another is refused with the translator's reason (a branch: flow, step 9d). The float policy is the build's mode's (step 9's Q4): mle and lle are exact, hle is
;;; any NaN. Float control execution modes are gated on the build device's float32 properties so a shader
;;; never declares DenormFlushToZero or DenormPreserve where the device lacks it. Where the build's device has VK_KHR_shader_fma and shaderFmaFloat32, the hosts are the fused ones: FFMA
;;; is OpFmaKHR, one rounding as the guest's ([SPVFMA]). Without it, mle has no plan for FFMA, and hle takes it as the
;;; rounded product, then the rounded sum (spv.lisp, FLOAT-RELAX).

(defmacro mx-sm53-define-handle-tracker ()
  "the translator's bindless handle tracker (:track-handle below), made from the SM53 description by
   src/isel/handles.lisp: where a texture instruction's handle register got its value (an immediate, a
   constant bank word, or two combined), walked back through the program. Ounce's build has its own
   (src/isa/nvsass)"
  (unless (find-package :sm86vk)
    `(isel:define-handle-tracker mx-sm53-track-handle :isa sm53 :decode sm53-decode :guard sm53-guard
                                 :skip sm53-sched-p :code-words 8192 :arrays ((*sm53-cb* ,+cb-words+)))))

(mx-sm53-define-handle-tracker)

(defmacro mx-define-spv ()
  (when (find-package :sm86vk)
    (return-from mx-define-spv nil))
  `(isel:define-spv-translator mxspv :isa isa.nvsass::sm53 :combine isa.nvsass::*sm53-modifier-sets*
     :hosts ,(let ((fma (and (isa.vk:vk-extension "VK_KHR_shader_fma") (isa.vk:vk-feature isa.vk::shader-fma-float32)))
                   (exact (not (eq (build-value :mode :hle) :hle))))
               (cond ((and fma exact) '(:spv-float-flush-fma :spv-float-fma))
                     (fma '(:spv-float-flush-any-fma :spv-float-any-fma))
                     (exact '(:spv-float-flush :spv-float))
                     (t '(:spv-float-flush-any :spv-float-any))))
     :device-modes ,(append (and (isa.vk:vk-limit isa.vk::shader-signed-zero-inf-nan-preserve-float32) '(:nan-preserve))
                            (and (isa.vk:vk-limit isa.vk::shader-denorm-preserve-float32) '(:denorm-preserve))
                            (and (isa.vk:vk-limit isa.vk::shader-denorm-flush-to-zero-float32) '(:denorm-flush))
                            (and (isa.vk:vk-extension "VK_KHR_shader_fma") (isa.vk:vk-feature isa.vk::shader-fma-float32)
                                 '(:fma)))
     :decode isa.nvsass::sm53-decode :guard isa.nvsass::sm53-guard :skip isa.nvsass::sm53-sched-p
     :io (:in isa.nvsass::ain :out isa.nvsass::aout :handles isa.nvsass::th)
     :track-handle isa.nvsass::mx-sm53-track-handle
     :const-read dev.gpu.nvgpu:mx-vk-const-word
     :code-words 8192
     :arrays ((isa.nvsass::*sm53-cb* :bank-words 16384 :set 1 :storage 2 :banks 18))
     :names ,isa.nvsass:*sm53-xl-names*))
;; in ISEL's package, as the translator's own functions are: DEFSTRUCT interns its constructor and accessors in
;; the package of its expansion
(in-package :isel)
(isa.nvsass::mx-define-spv)
(in-package :isa.nvsass)

(defmacro mx-define-sm53-xl ()
  (unless (find-package :sm86vk)
    `(progn
       (declaim (type isel::mxspv-xl *mx-xl*))
       (defvar *mx-xl* (isel::make-mxspv-xl)))))
(mx-define-sm53-xl)
