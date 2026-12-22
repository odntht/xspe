;;;; host.lisp - Vulkan commands as host interfaces (resolute vulkan).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The description never calls Vulkan itself: (define-vk-host vkCmdDraw)
;;;; declares the DEFHOST HOST-VK-CMD-DRAW, which ctil resolves to
;;;; ctil_host_vk_cmd_draw of tools/ctil/resolute/vulkan. Its parameters are
;;;; the command's, typed as its DEFINSN types them (handles u64, pointers host
;;;; addresses u64); a VkResult comes back as an s32.
;;;;
;;;; The reference body records the call: with *VK-TRACE* (the arena the
;;;; pointers point into) it prints the call and the structs its pointers
;;;; reach (tests/isa/vk/tracec.lisp writes C that prints the same from the real
;;;; vulkan.h structs); with *VK-REFERENCE-MODEL* it
;;;; applies the semantics of the command's DEFINSN to that model, so that the
;;;; reference "Vulkan" is the description of Vulkan.

(in-package :isa.vk)

(defvar *vk-trace* nil "nil, or the arena whose structs the trace of each reference call prints")
(defvar *vk-reference-model* nil "nil, or the vk-model the reference calls change")
(defvar *vk-reference-off* nil "the key hashes (VK-KEY-HASH) the reference's host-vk-on turns off")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vk-host-name (name)
    (intern (concatenate 'string "HOST-VK-" (vk-lisp-name name)) :isa.vk))

  (defun vk-host-result (cmd)
    (let ((r (vkc-result cmd)))
      (cond ((string= r "void") nil)
            ((string= r "VkResult") '(signed-byte 32))
            (t (vk-param-type (make-vk-member :type r)))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *vk-hosts* nil "((host-function . \"vkCommand\") ...): the commands the resolute provides"))

(defmacro define-vk-host (&rest names)
  `(progn
     (eval-when (:compile-toplevel :load-toplevel :execute)
       ,@(mapcar (lambda (name)
                   (let ((c (vkc-name (vk-find-command name))))
                     `(setq *vk-hosts* (append (remove ',(vk-host-name c) *vk-hosts* :key #'car)
                                               (list (cons ',(vk-host-name c) ,c))))))
                 names))
     ,@(mapcar (lambda (name)
                 (let* ((cmd (vk-find-command name))
                        (params (mapcar (lambda (m) (intern (vk-lisp-name (vkm-name m)) :isa.vk))
                                        (vkc-params cmd))))
                   `(defhost ,(vk-host-name (vkc-name cmd))
                        ,(mapcar (lambda (p m) (list p (vk-param-type m))) params (vkc-params cmd))
                        ,(vk-host-result cmd)
                      (vk-reference-call ,(vkc-name cmd) (list ,@params)))))
               names)))

;;; ---- the reference: trace and semantics ------------------------------------------------------------

(defun vk-trace-value (m class addr-of)
  "the trace text of a scalar of CLASS read at ADDR-OF (arena offset) in arena M"
  (cond ((eq class :float) (format nil "~8,'0X" (vka-get32 m addr-of)))
        ((eq class :ptr) (let ((p (vka-get64 m addr-of))) (format nil "@~D" (if (= p 0) 0 (vka-off m p)))))
        (t (let* ((bytes (second class))
                  (u (ecase bytes (1 (vka-get8 m addr-of)) (2 (vka-get16 m addr-of)) (4 (vka-get32 m addr-of))
                       (8 (vka-get64 m addr-of)))))
             (format nil "~D" (if (and (third class) (logbitp (1- (* 8 bytes)) u)) (- u (ash 1 (* 8 bytes))) u))))))

(defun vk-trace-follow-p (m)
  "does the trace follow pointer member M (a struct array whose length is a
   sibling member, or a single struct)?"
  (and (= (vkm-ptr m) 1)
       (not (string= (vkm-type m) "void"))
       (let ((ty (vk-find-type (vkm-type m) nil)))
         (and ty (member (vkt-kind ty) '(:struct :union))))
       (or (null (vkm-len m)) (not (find #\: (vkm-len m))))))

(defun vk-trace-struct (m type off depth stream)
  "print the struct TYPE at arena offset OFF: {member ...}"
  (let* ((ty (vk-find-type type)) (l (vk-layout ty)) (members (vkt-members ty)))
    (when (eq (vkt-kind ty) :union) (setq members (list (car members))))
    (format stream "{")
    (let ((first t))
      (dolist (mm members)
        (let* ((e (assoc (vkm-name mm) (third l) :test #'string=))
               (moff (+ off (second e)))
               (n (reduce #'* (mapcar #'vk-dim (vkm-array mm)) :initial-value 1))
               (esize (floor (third e) n)))
          (unless first (format stream " "))
          (setq first nil)
          (dotimes (i n)
            (when (> i 0) (format stream ","))
            (vk-trace-member m mm (+ moff (* i esize)) depth stream))
          (when (and (vk-trace-follow-p mm) (< depth 2))
            (let ((p (vka-get64 m moff))
                  (count (if (vkm-len mm)
                             (vka-get32 m (+ off (second (assoc (vkm-len mm) (third l) :test #'string=))))
                             1)))
              (unless (= p 0)
                (format stream "[")
                (dotimes (i count)
                  (vk-trace-struct m (vkm-type mm) (+ (vka-off m p) (* i (vk-sizeof* (vkm-type mm))))
                                   (1+ depth) stream))
                (format stream "]")))))))
    (format stream "}")))

(defun vk-sizeof* (type) (nth-value 0 (vk-type-layout (vkt-name (vk-find-type type)))))

(defun vk-trace-member (m mm off depth stream)
  (let ((class (vk-scalar-class (vkm-type mm) (vkm-ptr mm))))
    (if (eq class :struct)
        (vk-trace-struct m (vkm-type mm) off depth stream)
        (format stream "~A" (vk-trace-value m class off)))))

(defun vk-trace-call (m cmd args stream)
  (format stream "~A" (vkc-name cmd))
  (loop for p in (vkc-params cmd) for v in args
        do (format stream " ")
           (cond ((vkm-array p)                              ; float blendConstants[4]
                  (let ((class (vk-scalar-class (vkm-type p) 0)))
                    (dotimes (i (vk-dim (car (vkm-array p))))
                      (format stream "~:[~;,~]~A" (> i 0)
                              (vk-trace-value m class (+ (vka-off m v) (* 4 i)))))))
                 ((> (vkm-ptr p) 0)
                  (if (= v 0)
                      (format stream "null")
                      (let* ((len (vkm-len p))
                             (lenp (and len (position len (vkc-params cmd) :key #'vkm-name :test #'string=)))
                             (count (if lenp (nth lenp args) 1))
                             (ty (vk-find-type (vkm-type p) nil)))
                        (format stream "@~D=" (vka-off m v))
                        (dotimes (i count)
                          (if (and ty (member (vkt-kind ty) '(:struct :union)))
                              (vk-trace-struct m (vkm-type p) (+ (vka-off m v) (* i (vk-sizeof* (vkm-type p)))) 0
                                               stream)
                              (let ((class (vk-scalar-class (vkm-type p) 0)))
                                (format stream "~:[~;,~]~A" (> i 0)
                                        (vk-trace-value m class (+ (vka-off m v)
                                                                   (* i (vk-type-layout (vkt-name* (vkm-type p)))))))))))))
                 ((typep v 'float) (format stream "~8,'0X" (f32-bits v)))
                 (t (format stream "~D" v))))
  (terpri stream))

(defun vk-reference-call (name args)
  "what the reference Vulkan does with a call: trace it, apply its semantics"
  (let ((cmd (vk-find-command name)) (m *vk-reference-model*))
    (when *vk-trace*
      (vk-trace-call *vk-trace* cmd args *standard-output*))
    (if (and m (vkc-insn cmd))
        (let ((buffered (string= (vkm-type (car (vkc-params cmd))) "VkCommandBuffer")))
          (when (and buffered (= (ash (car args) -32) #xCB) (< (vk-handle-index (car args)) (vk-cb-capacity)))
            (setf (vkm-cb m) (vk-handle-index (car args))))
          (or (apply (insn-fn (vkc-insn cmd)) m (if buffered (cdr args) args)) 0))
        0)))

;;; ---- the commands the emitter calls ----------------------------------------------------------------

(define-vk-host
  vkCmdSetViewport vkCmdSetScissor vkCmdSetDepthTestEnable vkCmdSetDepthWriteEnable vkCmdSetDepthCompareOp
  vkCmdSetCullMode vkCmdSetFrontFace vkCmdSetStencilReference vkCmdSetBlendConstants
  vkCmdSetColorBlendEquationEXT vkCmdBindPipeline vkCmdBindVertexBuffers vkCmdBindIndexBuffer
  vkCmdBeginRendering vkCmdEndRendering vkCmdDraw vkCmdDrawIndexed vkCreateGraphicsPipelines
  vkCmdClearAttachments vkCreateShaderModule vkDestroyShaderModule vkDestroyPipeline)

;;; ---- what the device takes -------------------------------------------------------------------------

;; a dynamic build's questions (XSPE_VK_LIMITS=dynamic; VK-FEATURE-RT and VK-LIMIT-RT, limits.lisp): the run's
;; device, as the presenter filled vklimits.h's struct at device creation (cmake/vkdynamic.cmake). INDEX is the
;; place among the features, or the limits, of gen/limits.lisp. The reference answers with the spec's floor.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vk-entry-at (index feature-p)
    (let ((found nil))
      (maphash (lambda (k e)
                 (declare (ignore k))
                 (when (and (eq (eq (vkl-kind e) :feature) feature-p) (= (vkl-index e) index))
                   (setq found e)))
               *vk-limits*)
      (or found (error "no Vulkan ~:[limit~;feature~] at ~D (gen/limits.lisp)" feature-p index))))
  (defun vk-floor-at (index element)
    (let ((v (values (vk-spec-requirement (vk-entry-at index nil)))))
      (cond ((consp v) (nth element v)) ((eq v t) 1) ((null v) 0) (t v)))))

(defhost host-vk-feature ((index (unsigned-byte 32))) (unsigned-byte 32)
  "1 when the run's device has feature INDEX (enabled at device creation where the presenter uses it)"
  (if (values (vk-spec-requirement (vk-entry-at index t))) 1 0))

(defhost host-vk-limit-u64 ((index (unsigned-byte 32)) (element (unsigned-byte 32))) (unsigned-byte 64)
  "element ELEMENT of the run's device's integer limit INDEX"
  (vk-floor-at index element))

(defhost host-vk-limit-f32 ((index (unsigned-byte 32)) (element (unsigned-byte 32))) (unsigned-byte 32)
  "element ELEMENT of the run's device's float limit INDEX, its IEEE single bits (VK-LIMIT-RT takes BITS-F32)"
  (f32-bits (float (vk-floor-at index element) 1.0)))

(defhost host-vk-on ((key (unsigned-byte 32))) (unsigned-byte 32)
  "1 when the device takes the key whose hash is KEY (VK-ON): an extension it was made with, or a command,
   a feature or a form that no line of the driver table and no --vk-off turns off. The reference takes
   all but the keys of *VK-REFERENCE-OFF*"
  (if (member key *vk-reference-off*) 0 1))
