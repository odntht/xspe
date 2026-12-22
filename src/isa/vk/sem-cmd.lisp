;;;; sem-cmd.lisp - Vulkan command-buffer command semantics: compute, transfers,
;;;;   synchronisation, queries, descriptor buffers, render passes and debug labels.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Supplements sem.lisp so every vkCmd* command in gen/cmds.lisp has genuine
;;;; declarative semantics on the abstract graphics state and VK-MODEL.

(in-package :isa.vk)

;;; ---- helper routines for command-buffer operations ------------------------------------------------

(defun vk-record-draw-indirect-count (vk kind buffer offset count-buffer count-offset max-count stride)
  "record an indirect-count draw on the model and advance the draw event"
  (declare (type vk-model vk) (type u8 kind)
           (type (unsigned-byte 64) buffer offset count-buffer count-offset)
           (type (unsigned-byte 32) max-count stride))
  (setf (vkm-draw-count-buf vk) count-buffer
        (vkm-draw-count-off vk) count-offset)
  (vk-at-execution
    (vk-draws vk (if (= kind (gfx-code draw-kind indexed-indirect)) 1 0) buffer count-buffer)
    (gfx-draw-indirect (vkm-gfx vk) kind buffer offset max-count stride))
  nil)

(defmacro vk-template-object (m p type)
  "what the descriptor of the VkDescriptorType TYPE at P is of: a buffer, or an image view"
  `(let ((type (vk->gfx descriptor-type ,type)))
     (if (vk-buffer-type-p type) (vk-read ,m VkDescriptorBufferInfo ,p :buffer)
         (vk-read ,m VkDescriptorImageInfo ,p :image-view))))

(defun vk-apply-descriptor-template-to-set (vk set-idx template data)
  "apply descriptor update TEMPLATE from DATA into descriptor set SET-IDX"
  (declare (type vk-model vk) (type (unsigned-byte 32) set-idx)
           (type (unsigned-byte 64) template data))
  (when (and (= (ash template -32) #xD7) (/= data 0) (< set-idx (vk-set-capacity)))
    (let ((tidx (vk-handle-index template))
          (m (vkm-arena vk)))
      (when (< tidx 16)
        (let ((n (aref (vkm-dut-entry-count vk) tidx)))
          (dotimes (i n)
            (let* ((slot (+ (* tidx 8) i))
                   (base-b (aref (vkm-dut-dst-binding vk) slot))
                   (cnt (aref (vkm-dut-desc-count vk) slot))
                   (dtype (aref (vkm-dut-desc-type vk) slot))
                   (off (aref (vkm-dut-offset vk) slot))
                   (stride (aref (vkm-dut-stride vk) slot)))
              (dotimes (k cnt)
                (let ((b (+ base-b k)))
                  (when (< b 21)
                    (let ((p (+ data off (* k stride)))
                          (e (+ (* set-idx 21) b)))
                      (setf (aref (vkm-set-type vk) e) (+ 1 (vk->gfx descriptor-type dtype))
                            (aref (vkm-set-sampler vk) e) (vk-read m VkDescriptorImageInfo p :sampler)
                            (aref (vkm-set-view vk) e) (vk-template-object m p dtype)
                            (aref (vkm-set-layout vk) e) (vk-read m VkDescriptorImageInfo p :image-layout))))))))))))
  nil)

(defun vk-apply-descriptor-template-push (vk template data)
  "apply descriptor update TEMPLATE from DATA directly into graphics set 0"
  (declare (type vk-model vk) (type (unsigned-byte 64) template data))
  (when (and (= (ash template -32) #xD7) (/= data 0))
    (let ((tidx (vk-handle-index template))
          (m (vkm-arena vk))
          (gfx (vkm-gfx vk)))
      (when (< tidx 16)
        (let ((n (aref (vkm-dut-entry-count vk) tidx)))
          (dotimes (i n)
            (let* ((slot (+ (* tidx 8) i))
                   (base-b (aref (vkm-dut-dst-binding vk) slot))
                   (cnt (aref (vkm-dut-desc-count vk) slot))
                   (dtype (aref (vkm-dut-desc-type vk) slot))
                   (off (aref (vkm-dut-offset vk) slot))
                   (stride (aref (vkm-dut-stride vk) slot)))
              (dotimes (k cnt)
                (let ((b (+ base-b k)))
                  (when (< b 21)
                    (let ((p (+ data off (* k stride))))
                      (gfx-descriptor gfx b (vk->gfx descriptor-type dtype)
                                      (vk-template-object m p dtype)
                                      (vk-read m VkDescriptorImageInfo p :sampler)
                                      (vk-read m VkDescriptorImageInfo p :image-layout))))))))))))
  nil)

;;; ---- device mask, push constants and descriptor buffers -------------------------------------------

(defvk vkCmdSetDeviceMask (device-mask)
  "restrict subsequent commands in this command buffer to physical devices in DEVICE-MASK"
  (setf (vkm-cmd-device-mask vk) device-mask))

(defvk vkCmdPushConstants (layout stage-flags offset size values)
  "copy SIZE bytes from VALUES into the command buffer's push-constant bank at OFFSET"
  (setf (vkm-push-stages vk) (logior (vkm-push-stages vk) stage-flags))
  (when (/= values 0)
    (let ((base (ldb (byte 32 0) (vka-off vk-mem values))))
      (dotimes (i size)
        (let ((dst (+ offset i)))
          (when (< dst 256)
            (setf (aref (vkm-push-constants vk) dst)
                  (vka-get8 vk-mem (+ base i)))))))))

(defvk vkCmdPushDescriptorSetWithTemplate (template layout set data)
  "push descriptors described by descriptor update TEMPLATE from DATA into SET"
  (:inputs "vkCreateDescriptorUpdateTemplate")
  (vk-set-pushed vk 0 layout set)          ; a template of the graphics' (the bind point is the template's)
  (when (= set 0)
    (vk-apply-descriptor-template-push vk template data)))

(defvk vkCmdBindDescriptorBuffersEXT (count binding-infos)
  "bind COUNT descriptor buffer base addresses and usages"
  (:cost :bind)
  (let ((n (min count 8)))
    (setf (vkm-desc-buf-count vk) n)
    (when (/= binding-infos 0)
      (dotimes (i n)
        (setf (aref (vkm-desc-buf-addr vk) i) (vk-in binding-infos i :address)
              (aref (vkm-desc-buf-usage vk) i) (vk-in binding-infos i :usage))))))

(defvk vkCmdSetDescriptorBufferOffsetsEXT (bind-point layout first-set set-count buffer-indices offsets)
  "select descriptor buffer indices and byte offsets for sets [FIRST-SET, FIRST-SET+SET-COUNT)"
  (:cost :bind)
  (dotimes (i set-count) (vk-set-bound vk bind-point (+ first-set i) (vk-bound-unknown) 0))
  (when (and (/= buffer-indices 0) (/= offsets 0))
    (dotimes (i set-count)
      (let ((s (+ first-set i)))
        (when (< s 8)
          (setf (aref (vkm-desc-set-buf-idx vk) s) (vk-in buffer-indices i)
                (aref (vkm-desc-set-buf-off vk) s) (vk-in offsets i)))))))

(defvk vkCmdBindDescriptorBufferEmbeddedSamplersEXT (bind-point layout set)
  "mark descriptor SET as bound to the pipeline layout's embedded immutable samplers"
  (:cost :bind)
  (when (< set 32)
    (setf (vkm-desc-embedded-mask vk) (logior (vkm-desc-embedded-mask vk) (ash 1 set)))))

;;; ---- compute dispatches, indirect-count draws and secondary command buffers -----------------------

(defvk vkCmdDispatch (group-count-x group-count-y group-count-z)
  "dispatch a compute workgroup grid (GROUP-COUNT-X, GROUP-COUNT-Y, GROUP-COUNT-Z)"
  (:cost :draw)
  (vk-at-execution (vk-dispatches vk 0))
  (setf (vkm-dispatch-serial vk) (+ (vkm-dispatch-serial vk) 1)
        (vkm-dispatch-base-x vk) 0
        (vkm-dispatch-base-y vk) 0
        (vkm-dispatch-base-z vk) 0
        (vkm-dispatch-x vk) group-count-x
        (vkm-dispatch-y vk) group-count-y
        (vkm-dispatch-z vk) group-count-z))

(defvk vkCmdDispatchBase (base-x base-y base-z group-count-x group-count-y group-count-z)
  "dispatch a compute workgroup grid with non-zero base group coordinates"
  (:cost :draw)
  (vk-at-execution (vk-dispatches vk 0))
  (setf (vkm-dispatch-serial vk) (+ (vkm-dispatch-serial vk) 1)
        (vkm-dispatch-base-x vk) base-x
        (vkm-dispatch-base-y vk) base-y
        (vkm-dispatch-base-z vk) base-z
        (vkm-dispatch-x vk) group-count-x
        (vkm-dispatch-y vk) group-count-y
        (vkm-dispatch-z vk) group-count-z))

(defvk vkCmdDispatchIndirect (buffer offset)
  "dispatch compute workgroups whose dimensions reside in BUFFER at OFFSET"
  (:cost :draw)
  (vk-at-execution (vk-dispatches vk buffer))
  (setf (vkm-dispatch-serial vk) (+ (vkm-dispatch-serial vk) 1)
        (vkm-dispatch-indirect-buf vk) buffer
        (vkm-dispatch-indirect-off vk) offset))

(defvk vkCmdDrawIndirectCount (buffer offset count-buffer count-offset max-draw-count stride)
  "indirect non-indexed draw whose draw count is sourced from COUNT-BUFFER, bounded by MAX-DRAW-COUNT"
  (:cost :draw)
  (vk-record-draw-indirect-count vk (gfx-code draw-kind indirect)
                                 buffer offset count-buffer count-offset max-draw-count stride))

(defvk vkCmdDrawIndexedIndirectCount (buffer offset count-buffer count-offset max-draw-count stride)
  "indirect indexed draw whose draw count is sourced from COUNT-BUFFER, bounded by MAX-DRAW-COUNT"
  (:cost :draw)
  (vk-record-draw-indirect-count vk (gfx-code draw-kind indexed-indirect)
                                 buffer offset count-buffer count-offset max-draw-count stride))

;;; ---- render pass 2 and subpasses ------------------------------------------------------------------

(defvk vkCmdBeginRenderPass2 (begin-info subpass-begin-info)
  "begin a legacy render pass instance (Vulkan 1.2) and reset the subpass index"
  (:cost :pass)
  (vk-at-execution (vk-pass-object vk))
  (setf (vkm-cmd-renderpass vk) (vk-in begin-info :render-pass)
        (vkm-cmd-framebuffer vk) (vk-in begin-info :framebuffer)
        (vkm-cmd-subpass vk) 0
        (gs pass active) 1
        (gs pass x) (vk-in begin-info :render-area.offset.x)
        (gs pass y) (vk-in begin-info :render-area.offset.y)
        (gs pass width) (vk-in begin-info :render-area.extent.width)
        (gs pass height) (vk-in begin-info :render-area.extent.height)))

(defvk vkCmdEndRenderPass2 (subpass-end-info)
  "end the active legacy render pass instance (Vulkan 1.2)"
  (:cost :pass)
  (vk-at-execution (vk-pass-object vk))
  (setf (gs pass active) 0
        (vkm-cmd-subpass vk) 0))

(defvk vkCmdNextSubpass (contents)
  "advance to the next subpass of the active render pass"
  (:cost :pass)
  (vk-at-execution (vk-pass-object vk))
  (setf (vkm-cmd-subpass vk) (+ (vkm-cmd-subpass vk) 1)))

(defvk vkCmdNextSubpass2 (subpass-begin-info subpass-end-info)
  "advance to the next subpass of the active render pass (Vulkan 1.2)"
  (:cost :pass)
  (vk-at-execution (vk-pass-object vk))
  (setf (vkm-cmd-subpass vk) (+ (vkm-cmd-subpass vk) 1)))

;;; ---- query pool commands --------------------------------------------------------------------------

(defun vk-query-reset-range (vk query-pool first-query query-count)
  (declare (type vk-model vk) (type (unsigned-byte 64) query-pool)
           (type (unsigned-byte 32) first-query query-count))
  (when (= (ash query-pool -32) #x09)
    (let ((pidx (vk-handle-index query-pool)))
      (when (< pidx 16)
        (dotimes (i query-count)
          (let ((q (+ first-query i)))
            (when (< q 32)
              (let ((slot (+ (* pidx 32) q)))
                (setf (aref (vkm-qp-values vk) slot) 0
                      (aref (vkm-qp-avail vk) slot) 0))))))))
  nil)

(defun vk-query-store (vk query-pool query value)
  (declare (type vk-model vk) (type (unsigned-byte 64) query-pool value)
           (type (unsigned-byte 32) query))
  (when (= (ash query-pool -32) #x09)
    (let ((pidx (vk-handle-index query-pool)))
      (when (and (< pidx 16) (< query 32))
        (let ((slot (+ (* pidx 32) query)))
          (setf (aref (vkm-qp-values vk) slot) value
                (aref (vkm-qp-avail vk) slot) 1)))))
  nil)

(defvk vkCmdResetQueryPool (query-pool first-query query-count)
  "reset queries [FIRST-QUERY, FIRST-QUERY+QUERY-COUNT) in QUERY-POOL to unavailable"
  (:cost :other)
  (vk-query-reset-range vk query-pool first-query query-count))

(defvk vkCmdBeginQuery (query-pool query flags)
  "begin recording query QUERY in QUERY-POOL"
  (:cost :other)
  (setf (vkm-qp-active-pool vk) query-pool
        (vkm-qp-active-idx vk) query))

(defvk vkCmdEndQuery (query-pool query)
  "end recording query QUERY in QUERY-POOL and mark its result available"
  (:cost :other)
  (vk-query-store vk query-pool query (gs draw serial))
  (setf (vkm-qp-active-pool vk) 0
        (vkm-qp-active-idx vk) 0))

(defvk vkCmdWriteTimestamp (stage query-pool query)
  "write a monotonically increasing timestamp into QUERY of QUERY-POOL"
  (:cost :other)
  (let ((ts (+ (vkm-qp-timestamp vk) 1)))
    (setf (vkm-qp-timestamp vk) ts)
    (vk-query-store vk query-pool query ts)))

(defvk vkCmdWriteTimestamp2 (stage query-pool query)
  "write a monotonically increasing timestamp into QUERY of QUERY-POOL (synchronization2)"
  (:cost :other)
  (let ((ts (+ (vkm-qp-timestamp vk) 1)))
    (setf (vkm-qp-timestamp vk) ts)
    (vk-query-store vk query-pool query ts)))

;;; ---- debug utils command-buffer labels ------------------------------------------------------------

(defvk vkCmdBeginDebugUtilsLabelEXT (label-info)
  "open a nested debug label region in the command buffer"
  (:cost :other)
  (setf (vkm-debug-label-depth vk) (+ (vkm-debug-label-depth vk) 1)))

(defvk vkCmdEndDebugUtilsLabelEXT ()
  "close the innermost debug label region in the command buffer"
  (:cost :other)
  (when (> (vkm-debug-label-depth vk) 0)
    (setf (vkm-debug-label-depth vk) (- (vkm-debug-label-depth vk) 1))))

(defvk vkCmdInsertDebugUtilsLabelEXT (label-info)
  "insert a point debug label marker into the command buffer"
  (:cost :other)
  (setf (vkm-debug-msg-count vk) (+ (vkm-debug-msg-count vk) 1)))
