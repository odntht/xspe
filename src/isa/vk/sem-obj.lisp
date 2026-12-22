;;;; sem-obj.lisp - Vulkan object lifecycle, memory, synchronisation, queues,
;;;;   WSI/swapchain and physical-device/device query command semantics.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Supplements sem.lisp, pipe.lisp and sem-cmd.lisp to complete 100% coverage
;;;; of all Vulkan commands declared in gen/cmds.lisp.

(in-package :isa.vk)

;;; ---- helper routines for objects, sync, memory and queries ----------------------------------------

(defun vk-bind-buf-mem (vk buffer memory offset)
  (declare (type vk-model vk) (type (unsigned-byte 64) buffer memory offset))
  (when (= (ash buffer -32) #xB0)
    (let ((idx (vk-handle-index buffer)))
      (when (< idx 32)
        (setf (aref (vkm-buf-mem vk) idx) memory
              (aref (vkm-buf-mem-off vk) idx) offset
              (aref (vkm-buf-bda vk) idx) (+ #x10000000 (* idx #x100000) offset)))))
  nil)

(defun vk-bind-img-mem (vk image memory offset)
  (declare (type vk-model vk) (type (unsigned-byte 64) image memory offset))
  (when (= (ash image -32) #x1A)
    (let ((idx (vk-handle-index image)))
      (when (< idx 32)
        (setf (aref (vkm-img-mem vk) idx) memory
              (aref (vkm-img-mem-off vk) idx) offset))))
  nil)

(defun vk-align-up-u64 (size align)
  (declare (type (unsigned-byte 64) size align))
  (let ((rem (mod size align)))
    (if (= rem 0) size (+ size (- align rem)))))

(defun vk-fill-buf-mem-reqs (vk buffer reqs)
  (declare (type vk-model vk) (type (unsigned-byte 64) buffer reqs))
  (when (/= reqs 0)
    (let ((sz 256))
      (declare (type (unsigned-byte 64) sz))
      (when (= (ash buffer -32) #xB0)
        (let ((idx (vk-handle-index buffer)))
          (when (< idx 32)
            (setq sz (max 256 (vk-align-up-u64 (aref (vkm-buf-size vk) idx) 256))))))
      (vk-set (vkm-arena vk) VkMemoryRequirements reqs
              :size sz :alignment 256 :memory-type-bits #x3)))
  nil)

(defun vk-fill-img-mem-reqs (vk image reqs)
  (declare (type vk-model vk) (type (unsigned-byte 64) image reqs))
  (when (/= reqs 0)
    (let ((sz 4096))
      (declare (type (unsigned-byte 64) sz))
      (when (= (ash image -32) #x1A)
        (let ((idx (vk-handle-index image)))
          (when (< idx 32)
            (let ((raw (* (max 1 (aref (vkm-img-width vk) idx))
                          (max 1 (aref (vkm-img-height vk) idx))
                          (max 1 (aref (vkm-img-depth vk) idx))
                          (max 1 (aref (vkm-img-layers vk) idx))
                          4)))
              (setq sz (max 4096 (vk-align-up-u64 raw 4096)))))))
      (vk-set (vkm-arena vk) VkMemoryRequirements reqs
              :size sz :alignment 4096 :memory-type-bits #x3)))
  nil)

(defun vk-fill-img-subresource-layout (vk image mip layer layout)
  (declare (type vk-model vk) (type (unsigned-byte 64) image layout)
           (type (unsigned-byte 32) mip layer))
  (when (/= layout 0)
    (let ((w 1) (h 1) (d 1))
      (declare (type (unsigned-byte 32) w h d))
      (when (= (ash image -32) #x1A)
        (let ((idx (vk-handle-index image)))
          (when (< idx 32)
            (setq w (max 1 (ash (aref (vkm-img-width vk) idx) (- (min mip 15))))
                  h (max 1 (ash (aref (vkm-img-height vk) idx) (- (min mip 15))))
                  d (max 1 (ash (aref (vkm-img-depth vk) idx) (- (min mip 15))))))))
      (let* ((row (* w 4))
             (slice (* row h))
             (size (* slice d)))
        (vk-set (vkm-arena vk) VkSubresourceLayout layout
                :offset (* layer size) :size size :row-pitch row
                :array-pitch size :depth-pitch slice))))
  nil)

(defun vk-fill-phys-props (m props)
  (declare (type vk-arena m) (type (unsigned-byte 64) props))
  (when (/= props 0)
    (vk-set m VkPhysicalDeviceProperties props
            :api-version (logior (ash 1 22) (ash 3 12))
            :driver-version 1
            :vendor-id #x1002
            :device-id #x73DF
            :device-type (vk-value VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)
            :limits.max-image-dimension-1-d 16384
            :limits.max-image-dimension-2-d 16384
            :limits.max-image-dimension-3-d 2048
            :limits.max-image-dimension-cube 16384
            :limits.max-image-array-layers 2048
            :limits.max-push-constants-size 256
            :limits.max-bound-descriptor-sets 8))
  nil)

(defun vk-fill-phys-features (m features)
  (declare (type vk-arena m) (type (unsigned-byte 64) features))
  (when (/= features 0)
    (vk-set m VkPhysicalDeviceFeatures features
            :full-draw-index-uint32 1
            :independent-blend 1
            :logic-op 1
            :multi-draw-indirect 1
            :depth-clamp 1
            :depth-bias-clamp 1
            :fill-mode-non-solid 1
            :depth-bounds 1
            :wide-lines 1
            :multi-viewport 1
            :sampler-anisotropy 1))
  nil)

(defun vk-fill-format-props (m format props)
  (declare (type vk-arena m) (type (unsigned-byte 32) format) (type (unsigned-byte 64) props))
  (when (/= props 0)
    (let ((feats (if (= format 0) 0
                     (logior (vk-value VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT)
                             (vk-value VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT)
                             (vk-value VK_FORMAT_FEATURE_TRANSFER_SRC_BIT)
                             (vk-value VK_FORMAT_FEATURE_TRANSFER_DST_BIT))))
          (buf-feats (if (= format 0) 0
                         (logior (vk-value VK_FORMAT_FEATURE_VERTEX_BUFFER_BIT)
                                 (vk-value VK_FORMAT_FEATURE_UNIFORM_TEXEL_BUFFER_BIT)))))
      (vk-set m VkFormatProperties props
              :linear-tiling-features feats
              :optimal-tiling-features feats
              :buffer-features buf-feats)))
  nil)

(defun vk-fill-image-format-props (m props)
  (declare (type vk-arena m) (type (unsigned-byte 64) props))
  (when (/= props 0)
    (vk-set m VkImageFormatProperties props
            :max-extent.width 16384
            :max-extent.height 16384
            :max-extent.depth 2048
            :max-mip-levels 15
            :max-array-layers 2048
            :sample-counts (vk-value VK_SAMPLE_COUNT_1_BIT)
            :max-resource-size #x100000000))
  nil)

(defun vk-fill-mem-props (m props)
  (declare (type vk-arena m) (type (unsigned-byte 64) props))
  (when (/= props 0)
    (vk-set m VkPhysicalDeviceMemoryProperties props
            :memory-type-count 2
            :memory-types.0.property-flags (vk-value VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)
            :memory-types.0.heap-index 0
            :memory-types.1.property-flags (logior (vk-value VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT)
                                                   (vk-value VK_MEMORY_PROPERTY_HOST_COHERENT_BIT))
            :memory-types.1.heap-index 0
            :memory-heap-count 1
            :memory-heaps.0.size #x100000000
            :memory-heaps.0.flags (vk-value VK_MEMORY_HEAP_DEVICE_LOCAL_BIT)))
  nil)

(defun vk-fill-queue-family-prop (m prop)
  (declare (type vk-arena m) (type (unsigned-byte 64) prop))
  (when (/= prop 0)
    (vk-set m VkQueueFamilyProperties prop
            :queue-flags (logior (vk-value VK_QUEUE_GRAPHICS_BIT)
                                 (vk-value VK_QUEUE_COMPUTE_BIT)
                                 (vk-value VK_QUEUE_TRANSFER_BIT))
            :queue-count 4
            :timestamp-valid-bits 64
            :min-image-transfer-granularity.width 1
            :min-image-transfer-granularity.height 1
            :min-image-transfer-granularity.depth 1))
  nil)

;;; ---- object creation (vkCreate*) ------------------------------------------------------------------

(defvk vkCreateInstance (info allocator instance)
  "create a Vulkan instance handle"
  (:cost :create)
  (when (/= instance 0)
    (vk-out instance 0 (vk-alloc-handle vk #x10)))
  (vk-value VK_SUCCESS))

(definsn vk vkCreateDevice (physical-device info allocator device)
  (:doc "[VKSPEC], \"Features\": a shader stage whose feature is not enabled does not exist on the device")
  (:cost :create)
  (let* ((f2 (vk-chain vk-mem info VkPhysicalDeviceFeatures2))
         (f (if (= f2 0) (vk-in info :p-enabled-features)
                (vk-read vk-mem VkPhysicalDeviceFeatures2 f2 :features))))
    (declare (type (unsigned-byte 64) f2 f))
    (setf (vkm-absent-stages vk)
          (logior (if (and (/= f 0) (/= (vk-read vk-mem VkPhysicalDeviceFeatures f :geometry-shader) 0)) 0
                      (vk-value VK_PIPELINE_STAGE_2_GEOMETRY_SHADER_BIT))
                  (if (and (/= f 0) (/= (vk-read vk-mem VkPhysicalDeviceFeatures f :tessellation-shader) 0)) 0
                      (vk-value VK_PIPELINE_STAGE_2_TESSELLATION_CONTROL_SHADER_BIT
                                VK_PIPELINE_STAGE_2_TESSELLATION_EVALUATION_SHADER_BIT)))))
  (when (/= device 0)
    (vk-out device 0 (vk-alloc-handle vk #xDE)))
  (vk-value VK_SUCCESS))

(defvk vkCreateBuffer (device info allocator buffer)
  "create a VkBuffer, recording its size, usage and synthetic device address"
  (:cost :other)
  (let ((idx (vkm-buf-count vk)))
    (if (< idx 32)
        (let ((sz (vk-in info :size))
              (usage (vk-in info :usage)))
          (setf (vkm-buf-count vk) (+ idx 1)
                (vkm-buf-alive vk) (logior (vkm-buf-alive vk) (ash 1 idx))
                (vkm-live-count vk) (+ (vkm-live-count vk) 1)
                (aref (vkm-buf-size vk) idx) sz
                (aref (vkm-buf-usage vk) idx) usage
                (aref (vkm-buf-mem vk) idx) 0
                (aref (vkm-buf-mem-off vk) idx) 0
                (aref (vkm-buf-bda vk) idx) (+ #x10000000 (* idx #x100000)))
          (when (/= buffer 0)
            (vk-out buffer 0 (vk-tag-handle #xB0 idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_DEVICE_MEMORY))))

(defvk vkCreateBufferView (device info allocator view)
  "create a VkBufferView tagged with its format"
  (:cost :other)
  (when (/= view 0)
    (vk-out view 0 (logior (vk-alloc-handle vk #xB7) (ash (vk-in info :format) 16))))
  (vk-value VK_SUCCESS))

(definsn vk vkCreateImage (device info allocator image)
  (:doc "create a VkImage, recording its format, extent, mip/layer counts, tiling, usage and initial layout")
  (:cost :other)
  (let ((idx (vkm-img-count vk)))
    (if (< idx 32)
        (progn
          (setf (vkm-img-count vk) (+ idx 1)
                (vkm-img-alive vk) (logior (vkm-img-alive vk) (ash 1 idx))
                (vkm-live-count vk) (+ (vkm-live-count vk) 1)
                (aref (vkm-img-format vk) idx) (vk-in info :format)
                (aref (vkm-img-width vk) idx) (vk-in info :extent.width)
                (aref (vkm-img-height vk) idx) (vk-in info :extent.height)
                (aref (vkm-img-depth vk) idx) (max 1 (vk-in info :extent.depth))
                (aref (vkm-img-mips vk) idx) (max 1 (vk-in info :mip-levels))
                (aref (vkm-img-layers vk) idx) (max 1 (vk-in info :array-layers))
                (aref (vkm-img-tiling vk) idx) (vk-in info :tiling)
                (aref (vkm-img-usage vk) idx) (vk-in info :usage)
                (aref (vkm-img-mem vk) idx) 0
                (aref (vkm-img-mem-off vk) idx) 0)
          (setf (sync-layout (+ 32 idx)) (vk-in info :initial-layout))
          (when (/= image 0)
            (vk-out image 0 (vk-tag-handle #x1A idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_DEVICE_MEMORY))))

(defvk vkCreateCommandPool (device info allocator pool)
  "create a VkCommandPool handle"
  (:cost :other)
  (when (/= pool 0)
    (vk-out pool 0 (vk-alloc-handle vk #xC0)))
  (vk-value VK_SUCCESS))

(defvk vkCreateDescriptorPool (device info allocator pool)
  "create a VkDescriptorPool handle"
  (:cost :other)
  (when (/= pool 0)
    (vk-out pool 0 (vk-alloc-handle vk #xD0)))
  (vk-value VK_SUCCESS))

(defvk vkCreateDescriptorSetLayout (device info allocator layout)
  "create a VkDescriptorSetLayout, recording its binding count and descriptor-buffer byte size"
  (:cost :other)
  (let ((idx (vkm-dsl-count vk)))
    (if (< idx 16)
        (let ((bc (vk-in info :binding-count)))
          (setf (vkm-dsl-count vk) (+ idx 1)
                (vkm-live-count vk) (+ (vkm-live-count vk) 1)
                (aref (vkm-dsl-binding-count vk) idx) bc
                (aref (vkm-dsl-size vk) idx) (* (max 1 bc) 32)
                (aref (vkm-dsl-bindless vk) idx) 0)
          ;; "Descriptor Set Layout": a layout is bindless here when shaders may pick a descriptor of it that the
          ;; model does not hold: an array, one past the model's, or flags that let it be unbound
          (dotimes (i bc)
            (let* ((e (vk-elt VkDescriptorSetLayoutBinding (vk-in info :p-bindings) i))
                   (b (vk-read vk-mem VkDescriptorSetLayoutBinding e :binding)))
              (if (or (>= b 21) (> (vk-read vk-mem VkDescriptorSetLayoutBinding e :descriptor-count) 1))
                  (setf (aref (vkm-dsl-bindless vk) idx) 1)
                  (setf (aref (vkm-dsl-stages vk) (+ (* idx 21) b))
                        (vk-read vk-mem VkDescriptorSetLayoutBinding e :stage-flags)))))
          (let ((f (vk-chain vk-mem info VkDescriptorSetLayoutBindingFlagsCreateInfo)))
            (unless (= f 0)
              (dotimes (i (vk-read vk-mem VkDescriptorSetLayoutBindingFlagsCreateInfo f :binding-count))
                (unless (= 0 (vk-read vk-mem VkDescriptorBindingFlags
                                      (vk-elt VkDescriptorBindingFlags
                                              (vk-read vk-mem VkDescriptorSetLayoutBindingFlagsCreateInfo f
                                                       :p-binding-flags) i)))
                  (setf (aref (vkm-dsl-bindless vk) idx) 1)))))
          (when (/= layout 0)
            (vk-out layout 0 (vk-tag-handle #xD5 idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_HOST_MEMORY))))

(defvk vkCreateDescriptorUpdateTemplate (device info allocator template)
  "create a VkDescriptorUpdateTemplate and record up to 8 update entries"
  (:cost :other)
  (let ((idx (vkm-dut-count vk)))
    (if (< idx 16)
        (let ((n (min (vk-in info :descriptor-update-entry-count) 8))
              (entries (vk-in info :p-descriptor-update-entries)))
          (setf (vkm-dut-count vk) (+ idx 1)
                (vkm-live-count vk) (+ (vkm-live-count vk) 1)
                (aref (vkm-dut-entry-count vk) idx) n)
          (when (/= entries 0)
            (dotimes (i n)
              (let ((e (vk-elt VkDescriptorUpdateTemplateEntry entries i))
                    (slot (+ (* idx 8) i)))
                (setf (aref (vkm-dut-dst-binding vk) slot)
                      (vk-read vk-mem VkDescriptorUpdateTemplateEntry e :dst-binding)
                      (aref (vkm-dut-desc-count vk) slot)
                      (vk-read vk-mem VkDescriptorUpdateTemplateEntry e :descriptor-count)
                      (aref (vkm-dut-desc-type vk) slot)
                      (vk-read vk-mem VkDescriptorUpdateTemplateEntry e :descriptor-type)
                      (aref (vkm-dut-offset vk) slot)
                      (ldb (byte 32 0) (vk-read vk-mem VkDescriptorUpdateTemplateEntry e :offset))
                      (aref (vkm-dut-stride vk) slot)
                      (ldb (byte 32 0) (vk-read vk-mem VkDescriptorUpdateTemplateEntry e :stride))))))
          (when (/= template 0)
            (vk-out template 0 (vk-tag-handle #xD7 idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_HOST_MEMORY))))

(definsn vk vkCreatePipelineLayout (device info allocator layout)
  (:doc "[VKSPEC], \"Pipeline Layouts\": the layout of each set")
  (:cost :other)
  (let ((idx (vkm-pl-count vk)))
    (if (< idx 16)
        (progn
          (setf (vkm-pl-count vk) (+ idx 1)
                (vkm-live-count vk) (+ (vkm-live-count vk) 1))
          (dotimes (i (min 8 (vk-in info :set-layout-count)))
            (setf (aref (vkm-pl-sets vk) (+ (* 8 idx) i))
                  (vk-set-layout-number (vk-read vk-mem VkDescriptorSetLayout
                                                 (vk-elt VkDescriptorSetLayout (vk-in info :p-set-layouts) i)))))
          (when (/= layout 0) (vk-out layout 0 (vk-tag-handle #x9A idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_HOST_MEMORY))))

(defvk vkCreatePipelineCache (device info allocator cache)
  "create a VkPipelineCache, recording its initial data size"
  (:cost :other)
  (let ((idx (vkm-pc-count vk)))
    (if (< idx 16)
        (progn
          (setf (vkm-pc-count vk) (+ idx 1)
                (vkm-live-count vk) (+ (vkm-live-count vk) 1)
                (aref (vkm-pc-size vk) idx) (ldb (byte 32 0) (vk-in info :initial-data-size)))
          (when (/= cache 0)
            (vk-out cache 0 (vk-tag-handle #x9C idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_HOST_MEMORY))))

(defvk vkCreateComputePipelines (device cache count infos allocator pipelines)
  "create COUNT compute pipelines, recording each shader module identity"
  (:cost :create)
  (dotimes (i count)
    (let ((idx (vkm-compute-pipe-count vk)))
      (when (< idx 16)
        (setf (vkm-compute-pipe-count vk) (+ idx 1)
              (vkm-live-count vk) (+ (vkm-live-count vk) 1)
              (aref (vkm-compute-pipe-module vk) idx)
              (vk-in infos i :stage.module))
        (when (/= pipelines 0)
          (vk-out pipelines i (vk-tag-handle #xC9 idx))))))
  (vk-value VK_SUCCESS))

(defvk vkCreateRenderPass (device info allocator render-pass)
  "create a legacy VkRenderPass, recording its attachment and subpass counts"
  (:cost :other)
  (let ((idx (vkm-rp-count vk)))
    (if (< idx 16)
        (progn
          (setf (vkm-rp-count vk) (+ idx 1)
                (vkm-live-count vk) (+ (vkm-live-count vk) 1)
                (aref (vkm-rp-att-count vk) idx) (vk-in info :attachment-count)
                (aref (vkm-rp-subpass-count vk) idx) (vk-in info :subpass-count))
          (when (/= render-pass 0)
            (vk-out render-pass 0 (vk-tag-handle #x89 idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_HOST_MEMORY))))

(defvk vkCreateRenderPass2 (device info allocator render-pass)
  "create a Vulkan 1.2 VkRenderPass, recording its attachment and subpass counts"
  (:cost :other)
  (let ((idx (vkm-rp-count vk)))
    (if (< idx 16)
        (progn
          (setf (vkm-rp-count vk) (+ idx 1)
                (vkm-live-count vk) (+ (vkm-live-count vk) 1)
                (aref (vkm-rp-att-count vk) idx) (vk-in info :attachment-count)
                (aref (vkm-rp-subpass-count vk) idx) (vk-in info :subpass-count))
          (when (/= render-pass 0)
            (vk-out render-pass 0 (vk-tag-handle #x89 idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_HOST_MEMORY))))

(defvk vkCreateFramebuffer (device info allocator framebuffer)
  "create a VkFramebuffer, recording its dimensions, layers and attachment count"
  (:cost :other)
  (let ((idx (vkm-fb-count vk)))
    (if (< idx 16)
        (progn
          (setf (vkm-fb-count vk) (+ idx 1)
                (vkm-live-count vk) (+ (vkm-live-count vk) 1)
                (aref (vkm-fb-width vk) idx) (vk-in info :width)
                (aref (vkm-fb-height vk) idx) (vk-in info :height)
                (aref (vkm-fb-layers vk) idx) (max 1 (vk-in info :layers))
                (aref (vkm-fb-att-count vk) idx) (vk-in info :attachment-count))
          (when (/= framebuffer 0)
            (vk-out framebuffer 0 (vk-tag-handle #xFB idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_HOST_MEMORY))))

(definsn vk vkCreateEvent (device info allocator event)
  (:doc "create a VkEvent initialised in the unsignalled state")
  (:cost :other)
  (let ((idx (vkm-event-count vk)))
    (if (< idx 32)
        (progn
          (setf (vkm-event-count vk) (+ idx 1)
                (aref (vkm-event-carrier vk) idx) (vk-new-carrier vk "vkCreateEvent")
                (vkm-event-alive vk) (logior (vkm-event-alive vk) (ash 1 idx))
                (vkm-event-signaled vk)
                (logand (vkm-event-signaled vk) (logxor #xFFFFFFFF (ash 1 idx)))
                (vkm-live-count vk) (+ (vkm-live-count vk) 1))
          (when (/= event 0)
            (vk-out event 0 (vk-tag-handle #xE7 idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_HOST_MEMORY))))

(definsn vk vkCreateFence (device info allocator fence)
  (:doc "create a VkFence, setting its signalled bit if VK_FENCE_CREATE_SIGNALED_BIT is requested")
  (:cost :other)
  (let ((idx (vkm-fence-count vk)))
    (if (< idx 32)
        (let ((signaled (/= (logand (vk-in info :flags) (vk-value VK_FENCE_CREATE_SIGNALED_BIT)) 0)))
          (setf (vkm-fence-count vk) (+ idx 1)
                (aref (vkm-fence-carrier vk) idx) (vk-new-carrier vk "vkCreateFence")
                (vkm-fence-alive vk) (logior (vkm-fence-alive vk) (ash 1 idx))
                (vkm-live-count vk) (+ (vkm-live-count vk) 1))
          (if signaled
              (setf (vkm-fence-signaled vk) (logior (vkm-fence-signaled vk) (ash 1 idx)))
              (setf (vkm-fence-signaled vk)
                    (logand (vkm-fence-signaled vk) (logxor #xFFFFFFFF (ash 1 idx)))))
          (when (/= fence 0)
            (vk-out fence 0 (vk-tag-handle #xFE idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_HOST_MEMORY))))

(definsn vk vkCreateSemaphore (device info allocator semaphore)
  (:doc "create a binary or timeline VkSemaphore (inspecting VkSemaphoreTypeCreateInfo in pNext)")
  (:cost :other)
  (let ((idx (vkm-sem-count vk)))
    (if (< idx 32)
        (let ((tc (vk-chain vk-mem info VkSemaphoreTypeCreateInfo)))
          (setf (vkm-sem-count vk) (+ idx 1)
                (aref (vkm-sem-carrier vk) idx) (vk-new-carrier vk "vkCreateSemaphore")
                (vkm-sem-alive vk) (logior (vkm-sem-alive vk) (ash 1 idx))
                (vkm-live-count vk) (+ (vkm-live-count vk) 1))
          (if (and (/= tc 0)
                   (= (vk-read vk-mem VkSemaphoreTypeCreateInfo tc :semaphore-type)
                      (vk-value VK_SEMAPHORE_TYPE_TIMELINE)))
              (setf (vkm-sem-timeline vk) (logior (vkm-sem-timeline vk) (ash 1 idx))
                    (aref (vkm-sem-value vk) idx)
                    (vk-read vk-mem VkSemaphoreTypeCreateInfo tc :initial-value))
              (setf (vkm-sem-timeline vk)
                    (logand (vkm-sem-timeline vk) (logxor #xFFFFFFFF (ash 1 idx)))
                    (aref (vkm-sem-value vk) idx) 0))
          (when (/= semaphore 0)
            (vk-out semaphore 0 (vk-tag-handle #x5E5 idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_HOST_MEMORY))))

(defvk vkCreateQueryPool (device info allocator query-pool)
  "create a VkQueryPool, recording its query type and count and clearing its slots"
  (:cost :other)
  (let ((idx (vkm-qp-count vk)))
    (if (< idx 16)
        (let ((cnt (min (vk-in info :query-count) 32)))
          (setf (vkm-qp-count vk) (+ idx 1)
                (vkm-live-count vk) (+ (vkm-live-count vk) 1)
                (aref (vkm-qp-type vk) idx) (vk-in info :query-type)
                (aref (vkm-qp-qcount vk) idx) cnt)
          (dotimes (q 32)
            (let ((slot (+ (* idx 32) q)))
              (setf (aref (vkm-qp-values vk) slot) 0
                    (aref (vkm-qp-avail vk) slot) 0)))
          (when (/= query-pool 0)
            (vk-out query-pool 0 (vk-tag-handle #x09 idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_HOST_MEMORY))))

(defvk vkCreateSamplerYcbcrConversion (device info allocator conversion)
  "create a VkSamplerYcbcrConversion handle"
  (:cost :other)
  (when (/= conversion 0)
    (vk-out conversion 0 (vk-alloc-handle vk #x7C)))
  (vk-value VK_SUCCESS))

(defvk vkCreatePrivateDataSlot (device info allocator slot)
  "create a VkPrivateDataSlot handle"
  (:cost :other)
  (when (/= slot 0)
    (vk-out slot 0 (vk-alloc-handle vk #x9D)))
  (vk-value VK_SUCCESS))

(defvk vkCreateDebugUtilsMessengerEXT (instance info allocator messenger)
  "create a VkDebugUtilsMessengerEXT handle"
  (:cost :other)
  (when (/= messenger 0)
    (vk-out messenger 0 (vk-alloc-handle vk #xDB)))
  (vk-value VK_SUCCESS))

(definsn vk vkCreateSwapchainKHR (device info allocator swapchain)
  (:doc "create a VkSwapchainKHR, recording its image count, format and extent")
  (:cost :other)
  (let ((idx (vkm-sc-count vk)))
    (if (< idx 8)
        (let ((n (max 2 (min (vk-in info :min-image-count) 8))))
          (setf (vkm-sc-count vk) (+ idx 1)
                (vkm-sc-alive vk) (logior (vkm-sc-alive vk) (ash 1 idx))
                (vkm-live-count vk) (+ (vkm-live-count vk) 1)
                (aref (vkm-sc-image-count vk) idx) n
                (aref (vkm-sc-next-image vk) idx) 0
                (aref (vkm-sc-width vk) idx) (vk-in info :image-extent.width)
                (aref (vkm-sc-height vk) idx) (vk-in info :image-extent.height)
                (aref (vkm-sc-format vk) idx) (vk-in info :image-format)
                (aref (vkm-sc-present-id vk) idx) 0)
          (dotimes (i 8) (setf (sync-layout (+ 64 (* idx 8) i)) (vk-value VK_IMAGE_LAYOUT_UNDEFINED)))
          (when (/= swapchain 0)
            (vk-out swapchain 0 (vk-tag-handle #x5C idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_DEVICE_MEMORY))))

;;; ---- object destruction (vkDestroy*) --------------------------------------------------------------

(defvk vkDestroyInstance (instance allocator)
  "destroy a VkInstance handle"
  (:cost :other)
  (vk-release-handle vk instance))

(defvk vkDestroyDevice (device allocator)
  "destroy a VkDevice handle"
  (:cost :other)
  (vk-release-handle vk device))

(defvk vkDestroyBuffer (device buffer allocator)
  "destroy a VkBuffer and clear its live bit"
  (:cost :other)
  (when (= (ash buffer -32) #xB0)
    (let ((idx (vk-handle-index buffer)))
      (when (< idx 32)
        (setf (vkm-buf-alive vk) (logand (vkm-buf-alive vk) (logxor #xFFFFFFFF (ash 1 idx)))
              (aref (vkm-buf-size vk) idx) 0
              (aref (vkm-buf-mem vk) idx) 0))))
  (vk-release-handle vk buffer))

(defvk vkDestroyBufferView (device buffer-view allocator)
  "destroy a VkBufferView handle"
  (:cost :other)
  (vk-release-handle vk buffer-view))

(defvk vkDestroyImage (device image allocator)
  "destroy a VkImage and clear its live bit"
  (:cost :other)
  (when (= (ash image -32) #x1A)
    (let ((idx (vk-handle-index image)))
      (when (< idx 32)
        (setf (vkm-img-alive vk) (logand (vkm-img-alive vk) (logxor #xFFFFFFFF (ash 1 idx)))
              (aref (vkm-img-mem vk) idx) 0))))
  (vk-release-handle vk image))

(defvk vkDestroyImageView (device image-view allocator)
  "destroy a VkImageView handle"
  (:cost :other)
  (vk-release-handle vk image-view))

(defvk vkDestroySampler (device sampler allocator)
  "destroy a VkSampler handle"
  (:cost :other)
  (vk-release-handle vk sampler))

(defvk vkDestroySamplerYcbcrConversion (device conversion allocator)
  "destroy a VkSamplerYcbcrConversion handle"
  (:cost :other)
  (vk-release-handle vk conversion))

(defvk vkDestroyShaderModule (device shader-module allocator)
  "destroy a VkShaderModule handle"
  (:cost :other)
  (vk-release-handle vk shader-module))

(defvk vkDestroyPipeline (device pipeline allocator)
  "destroy a graphics or compute VkPipeline handle"
  (:cost :other)
  (when (= (vkm-cmd-compute-pipeline vk) pipeline)
    (setf (vkm-cmd-compute-pipeline vk) 0))
  (vk-release-handle vk pipeline))

(defvk vkDestroyPipelineCache (device cache allocator)
  "destroy a VkPipelineCache handle"
  (:cost :other)
  (vk-release-handle vk cache))

(defvk vkDestroyPipelineLayout (device layout allocator)
  "destroy a VkPipelineLayout handle"
  (:cost :other)
  (vk-release-handle vk layout))

(defvk vkDestroyDescriptorSetLayout (device layout allocator)
  "destroy a VkDescriptorSetLayout handle"
  (:cost :other)
  (vk-release-handle vk layout))

(defvk vkDestroyDescriptorPool (device pool allocator)
  "destroy a VkDescriptorPool and invalidate allocated descriptor sets"
  (:cost :other)
  (when (/= pool 0)
    (setf (vkm-set-count vk) 0))
  (vk-release-handle vk pool))

(defvk vkDestroyDescriptorUpdateTemplate (device template allocator)
  "destroy a VkDescriptorUpdateTemplate handle"
  (:cost :other)
  (vk-release-handle vk template))

(defvk vkDestroyCommandPool (device pool allocator)
  "destroy a VkCommandPool handle"
  (:cost :other)
  (vk-release-handle vk pool))

(defvk vkDestroyRenderPass (device render-pass allocator)
  "destroy a VkRenderPass handle"
  (:cost :other)
  (vk-release-handle vk render-pass))

(defvk vkDestroyFramebuffer (device framebuffer allocator)
  "destroy a VkFramebuffer handle"
  (:cost :other)
  (vk-release-handle vk framebuffer))

(defvk vkDestroyEvent (device event allocator)
  "destroy a VkEvent and clear its live and signalled bits"
  (:cost :other)
  (when (= (ash event -32) #xE7)
    (let ((idx (vk-handle-index event)))
      (when (< idx 32)
        (let ((mask (logxor #xFFFFFFFF (ash 1 idx))))
          (setf (vkm-event-alive vk) (logand (vkm-event-alive vk) mask)
                (vkm-event-signaled vk) (logand (vkm-event-signaled vk) mask))))))
  (vk-release-handle vk event))

(defvk vkDestroyFence (device fence allocator)
  "destroy a VkFence and clear its live and signalled bits"
  (:cost :other)
  (when (= (ash fence -32) #xFE)
    (let ((idx (vk-handle-index fence)))
      (when (< idx 32)
        (let ((mask (logxor #xFFFFFFFF (ash 1 idx))))
          (setf (vkm-fence-alive vk) (logand (vkm-fence-alive vk) mask)
                (vkm-fence-signaled vk) (logand (vkm-fence-signaled vk) mask))))))
  (vk-release-handle vk fence))

(defvk vkDestroySemaphore (device semaphore allocator)
  "destroy a VkSemaphore and clear its live bit"
  (:cost :other)
  (when (= (ash semaphore -32) #x5E5)
    (let ((idx (vk-handle-index semaphore)))
      (when (< idx 32)
        (setf (vkm-sem-alive vk) (logand (vkm-sem-alive vk) (logxor #xFFFFFFFF (ash 1 idx)))
              (aref (vkm-sem-value vk) idx) 0))))
  (vk-release-handle vk semaphore))

(defvk vkDestroyQueryPool (device query-pool allocator)
  "destroy a VkQueryPool handle"
  (:cost :other)
  (vk-release-handle vk query-pool))

(defvk vkDestroyPrivateDataSlot (device slot allocator)
  "destroy a VkPrivateDataSlot handle"
  (:cost :other)
  (vk-release-handle vk slot))

(defvk vkDestroyDebugUtilsMessengerEXT (instance messenger allocator)
  "destroy a VkDebugUtilsMessengerEXT handle"
  (:cost :other)
  (vk-release-handle vk messenger))

(defvk vkDestroySurfaceKHR (instance surface allocator)
  "destroy a VkSurfaceKHR handle"
  (:cost :other)
  (vk-release-handle vk surface))

(defvk vkDestroySwapchainKHR (device swapchain allocator)
  "destroy a VkSwapchainKHR and clear its live bit"
  (:cost :other)
  (when (= (ash swapchain -32) #x5C)
    (let ((idx (vk-handle-index swapchain)))
      (when (< idx 8)
        (setf (vkm-sc-alive vk) (logand (vkm-sc-alive vk) (logxor #xFF (ash 1 idx)))))))
  (vk-release-handle vk swapchain))

;;; ---- memory, command-buffer and descriptor allocation and binding ---------------------------------

(definsn vk vkAllocateCommandBuffers (device info command-buffers)
  (:doc "[VKSPEC], \"Command Buffers\": a handle is the number of the buffer's log")
  (:cost :other)
  (let ((n (vk-in info :command-buffer-count)) (k (vkm-cb-count vk)))
    (if (> (+ k n) (vk-cb-capacity))
        (vk-value VK_ERROR_OUT_OF_HOST_MEMORY)
        (progn
          (dotimes (i n) (vk-out command-buffers i (vk-tag-handle #xCB (+ k i))))
          (setf (vkm-cb-count vk) (+ k n))
          (vk-value VK_SUCCESS)))))

(defvk vkFreeCommandBuffers (device pool count command-buffers)
  "free COUNT command buffers back to POOL"
  (:cost :other)
  (when (/= command-buffers 0)
    (dotimes (i count)
      (vk-release-handle vk (vk-in command-buffers i)))))

(defvk vkFreeDescriptorSets (device pool count descriptor-sets)
  "free COUNT descriptor sets back to POOL"
  (:cost :other)
  (when (/= descriptor-sets 0)
    (dotimes (i count)
      (let ((s (vk-set-index (vk-in descriptor-sets i))))
        (when (< s (vk-set-capacity))
          (dotimes (b 21)
            (setf (aref (vkm-set-type vk) (+ (* s 21) b)) 0))))))
  (vk-value VK_SUCCESS))

(defvk vkAllocateMemory (device info allocator memory)
  "allocate VkDeviceMemory of the requested size and memory type index"
  (:cost :other)
  (let ((idx (vkm-mem-count vk)))
    (if (< idx 32)
        (progn
          (setf (vkm-mem-count vk) (+ idx 1)
                (vkm-mem-alive vk) (logior (vkm-mem-alive vk) (ash 1 idx))
                (vkm-live-count vk) (+ (vkm-live-count vk) 1)
                (aref (vkm-mem-size vk) idx) (vk-in info :allocation-size)
                (aref (vkm-mem-type vk) idx) (vk-in info :memory-type-index)
                (aref (vkm-mem-mapped vk) idx) 0
                (aref (vkm-mem-map-ptr vk) idx) 0)
          (when (/= memory 0)
            (vk-out memory 0 (vk-tag-handle #xAE idx)))
          (vk-value VK_SUCCESS))
        (vk-value VK_ERROR_OUT_OF_DEVICE_MEMORY))))

(defvk vkFreeMemory (device memory allocator)
  "free a VkDeviceMemory allocation"
  (:cost :other)
  (when (= (ash memory -32) #xAE)
    (let ((idx (vk-handle-index memory)))
      (when (< idx 32)
        (setf (vkm-mem-alive vk) (logand (vkm-mem-alive vk) (logxor #xFFFFFFFF (ash 1 idx)))
              (aref (vkm-mem-mapped vk) idx) 0
              (aref (vkm-mem-size vk) idx) 0))))
  (vk-release-handle vk memory))

(defvk vkBindBufferMemory (device buffer memory offset)
  "bind VkDeviceMemory MEMORY at OFFSET to BUFFER"
  (:cost :other)
  (vk-bind-buf-mem vk buffer memory offset)
  (vk-value VK_SUCCESS))

(defvk vkBindBufferMemory2 (device count infos)
  "bind memory to COUNT buffers described by VkBindBufferMemoryInfo"
  (:cost :other)
  (when (/= infos 0)
    (dotimes (i count)
      (vk-bind-buf-mem vk (vk-in infos i :buffer) (vk-in infos i :memory)
                       (vk-in infos i :memory-offset))))
  (vk-value VK_SUCCESS))

(defvk vkBindImageMemory (device image memory offset)
  "bind VkDeviceMemory MEMORY at OFFSET to IMAGE"
  (:cost :other)
  (vk-bind-img-mem vk image memory offset)
  (vk-value VK_SUCCESS))

(defvk vkBindImageMemory2 (device count infos)
  "bind memory to COUNT images described by VkBindImageMemoryInfo"
  (:cost :other)
  (when (/= infos 0)
    (dotimes (i count)
      (vk-bind-img-mem vk (vk-in infos i :image) (vk-in infos i :memory)
                       (vk-in infos i :memory-offset))))
  (vk-value VK_SUCCESS))

(defvk vkMapMemory (device memory offset size flags pp-data)
  "map a host-visible VkDeviceMemory range and return its host pointer in PP-DATA"
  (:cost :other)
  (let ((ptr (+ #x40000000 offset)))
    (declare (type (unsigned-byte 64) ptr))
    (when (= (ash memory -32) #xAE)
      (let ((idx (vk-handle-index memory)))
        (when (< idx 32)
          (let ((actual (if (= size (vk-value VK_WHOLE_SIZE))
                            (- (aref (vkm-mem-size vk) idx) offset)
                            size)))
            (setq ptr (+ #x40000000 (* idx #x100000) offset))
            (setf (aref (vkm-mem-mapped vk) idx) 1
                  (aref (vkm-mem-map-ptr vk) idx) ptr
                  (aref (vkm-mem-map-off vk) idx) offset
                  (aref (vkm-mem-map-size vk) idx) actual)))))
    (when (/= pp-data 0)
      (vka-put64 vk-mem (ldb (byte 32 0) (vka-off vk-mem pp-data)) ptr)))
  (vk-value VK_SUCCESS))

(defvk vkUnmapMemory (device memory)
  "unmap a previously mapped VkDeviceMemory allocation"
  (:cost :other)
  (when (= (ash memory -32) #xAE)
    (let ((idx (vk-handle-index memory)))
      (when (< idx 32)
        (setf (aref (vkm-mem-mapped vk) idx) 0
              (aref (vkm-mem-map-ptr vk) idx) 0)))))

(defvk vkFlushMappedMemoryRanges (device count ranges)
  "flush host writes across COUNT mapped memory ranges so they are visible to the device"
  (:cost :other)
  (setf (vkm-mem-flush-count vk) (+ (vkm-mem-flush-count vk) count))
  (vk-value VK_SUCCESS))

(defvk vkInvalidateMappedMemoryRanges (device count ranges)
  "invalidate host caches across COUNT mapped memory ranges so device writes are visible"
  (:cost :other)
  (setf (vkm-mem-inval-count vk) (+ (vkm-mem-inval-count vk) count))
  (vk-value VK_SUCCESS))

;;; ---- command buffer lifecycle and pool / object resets --------------------------------------------

(definsn vk vkBeginCommandBuffer (begin-info)
  (:doc "[VKSPEC], \"Command Buffers\", \"Command Buffer Lifecycle\": recorded, from empty")
  (:cost :other)
  (when (vk-recording-p vk) (error "vkBeginCommandBuffer: command buffer ~D is still recorded" (vkm-cb vk)))
  (setf (vkm-cmd-recording vk) 1
        (aref (vkm-log-count vk) (vkm-cb vk)) 0
        (vkm-cmd-begin-flags vk) (if (= begin-info 0) 0 (vk-in begin-info :flags)))
  (vk-value VK_SUCCESS))

(definsn vk vkEndCommandBuffer ()
  (:doc "[VKSPEC], \"Command Buffers\", \"Command Buffer Lifecycle\": executable: a submit runs its commands")
  (:cost :other)
  (setf (vkm-cmd-recording vk) 2)
  (vk-value VK_SUCCESS))

(definsn vk vkResetCommandBuffer (flags)
  (:doc "[VKSPEC], \"Command Buffers\", \"Command Buffer Lifecycle\": empty")
  (:cost :other)
  (setf (vkm-cmd-recording vk) 0
        (aref (vkm-log-count vk) (vkm-cb vk)) 0
        (vkm-cmd-begin-flags vk) 0
        (vkm-cmd-subpass vk) 0)
  (vk-value VK_SUCCESS))

(definsn vk vkResetCommandPool (device pool flags)
  (:doc "[VKSPEC], \"Command Buffers\", \"Command Pools\": every command buffer empty (the model has one pool)")
  (:cost :other)
  (dotimes (i (vk-cb-capacity)) (setf (aref (vkm-log-count vk) i) 0))
  (setf (vkm-cmd-recording vk) 0
        (vkm-cmd-subpass vk) 0)
  (vk-value VK_SUCCESS))

(defvk vkTrimCommandPool (device pool flags)
  "return unused command-pool memory to the system"
  (:cost :other)
  nil)

(defvk vkResetDescriptorPool (device pool flags)
  "reset POOL, returning all allocated descriptor sets"
  (:cost :other)
  (setf (vkm-set-count vk) 0)
  (vk-value VK_SUCCESS))

(defvk vkResetQueryPool (device query-pool first-query query-count)
  "host-reset queries [FIRST-QUERY, FIRST-QUERY+QUERY-COUNT) in QUERY-POOL"
  (:cost :other)
  (vk-query-reset-range vk query-pool first-query query-count))

;;; ---- queues, host synchronisation and WSI presentation --------------------------------------------

(defvk vkGetEventStatus (device event)
  "query whether EVENT is currently signalled (VK_EVENT_SET) or unsignalled (VK_EVENT_RESET)"
  (:cost :other)
  (if (and (= (ash event -32) #xE7)
           (let ((idx (vk-handle-index event)))
             (and (< idx 32) (logbitp idx (vkm-event-signaled vk)))))
      (vk-value VK_EVENT_SET)
      (vk-value VK_EVENT_RESET)))

(defvk vkGetSemaphoreCounterValue (device semaphore p-value)
  "read the current counter value of a timeline semaphore into P-VALUE"
  (:cost :other)
  (let ((val 0))
    (declare (type (unsigned-byte 64) val))
    (when (= (ash semaphore -32) #x5E5)
      (let ((idx (vk-handle-index semaphore)))
        (when (< idx 32)
          (setq val (aref (vkm-sem-value vk) idx)))))
    (when (/= p-value 0)
      (vk-out p-value 0 val)))
  (vk-value VK_SUCCESS))

(defvk vkWaitForPresentKHR (device swapchain present-id timeout)
  "wait until SWAPCHAIN has presented at least PRESENT-ID"
  (:cost :other)
  (if (and (= (ash swapchain -32) #x5C)
           (let ((idx (vk-handle-index swapchain)))
             (and (< idx 8) (>= (aref (vkm-sc-present-id vk) idx) present-id))))
      (vk-value VK_SUCCESS)
      (vk-value VK_TIMEOUT)))

(defvk vkQueueBeginDebugUtilsLabelEXT (queue label-info)
  "open a nested debug label region on QUEUE"
  (:cost :other)
  (setf (vkm-queue-label-depth vk) (+ (vkm-queue-label-depth vk) 1)))

(defvk vkQueueEndDebugUtilsLabelEXT (queue)
  "close the innermost debug label region on QUEUE"
  (:cost :other)
  (when (> (vkm-queue-label-depth vk) 0)
    (setf (vkm-queue-label-depth vk) (- (vkm-queue-label-depth vk) 1))))

(defvk vkQueueInsertDebugUtilsLabelEXT (queue label-info)
  "insert a point debug label marker on QUEUE"
  (:cost :other)
  (setf (vkm-debug-msg-count vk) (+ (vkm-debug-msg-count vk) 1)))

;;; ---- WSI swapchain and surface commands -----------------------------------------------------------

(defvk vkGetSwapchainImagesKHR (device swapchain p-count p-images)
  "enumerate the VkImage handles owned by SWAPCHAIN"
  (:cost :other)
  (let ((total 2))
    (declare (type (unsigned-byte 32) total))
    (when (= (ash swapchain -32) #x5C)
      (let ((idx (vk-handle-index swapchain)))
        (when (< idx 8)
          (setq total (max 1 (aref (vkm-sc-image-count vk) idx))))))
    (if (= p-images 0)
        (progn
          (when (/= p-count 0) (vk-out p-count 0 total))
          (vk-value VK_SUCCESS))
        (let* ((cap (if (= p-count 0) total (vk-in p-count 0)))
               (n (min cap total)))
          (dotimes (i n)
            (vk-out p-images i (vk-tag-handle #x51 (+ (* (vk-handle-index swapchain) 8) i))))
          (when (/= p-count 0) (vk-out p-count 0 n))
          (if (< cap total) (vk-value VK_INCOMPLETE) (vk-value VK_SUCCESS))))))

(defvk vkGetPhysicalDeviceSurfaceSupportKHR (physical-device queue-family surface p-supported)
  "report surface presentation support for QUEUE-FAMILY"
  (:cost :other)
  (when (/= p-supported 0)
    (vk-out p-supported 0 (vk-value VK_TRUE)))
  (vk-value VK_SUCCESS))

(defvk vkGetPhysicalDeviceSurfaceCapabilitiesKHR (physical-device surface p-capabilities)
  "populate VkSurfaceCapabilitiesKHR for SURFACE"
  (:cost :other)
  (when (/= p-capabilities 0)
    (vk-set vk-mem VkSurfaceCapabilitiesKHR p-capabilities
            :min-image-count 2
            :max-image-count 8
            :current-extent.width 1280
            :current-extent.height 720
            :min-image-extent.width 1
            :min-image-extent.height 1
            :max-image-extent.width 16384
            :max-image-extent.height 16384
            :max-image-array-layers 1
            :supported-transforms (vk-value VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR)
            :current-transform (vk-value VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR)
            :supported-composite-alpha (vk-value VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR)
            :supported-usage-flags (logior (vk-value VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT)
                                           (vk-value VK_IMAGE_USAGE_TRANSFER_DST_BIT))))
  (vk-value VK_SUCCESS))

(defvk vkGetPhysicalDeviceSurfaceFormatsKHR (physical-device surface p-count p-formats)
  "enumerate supported VkSurfaceFormatKHR pairs for SURFACE"
  (:cost :other)
  (if (= p-formats 0)
      (progn
        (when (/= p-count 0) (vk-out p-count 0 2))
        (vk-value VK_SUCCESS))
      (let* ((cap (if (= p-count 0) 2 (vk-in p-count 0)))
             (n (min cap 2)))
        (when (>= n 1)
          (vk-set vk-mem VkSurfaceFormatKHR (vk-elt VkSurfaceFormatKHR p-formats 0)
                  :format (vk-value VK_FORMAT_B8G8R8A8_SRGB)
                  :color-space (vk-value VK_COLOR_SPACE_SRGB_NONLINEAR_KHR)))
        (when (>= n 2)
          (vk-set vk-mem VkSurfaceFormatKHR (vk-elt VkSurfaceFormatKHR p-formats 1)
                  :format (vk-value VK_FORMAT_R8G8B8A8_UNORM)
                  :color-space (vk-value VK_COLOR_SPACE_SRGB_NONLINEAR_KHR)))
        (when (/= p-count 0) (vk-out p-count 0 n))
        (if (< cap 2) (vk-value VK_INCOMPLETE) (vk-value VK_SUCCESS)))))

(defvk vkGetPhysicalDeviceSurfacePresentModesKHR (physical-device surface p-count p-modes)
  "enumerate supported VkPresentModeKHR modes for SURFACE"
  (:cost :other)
  (if (= p-modes 0)
      (progn
        (when (/= p-count 0) (vk-out p-count 0 2))
        (vk-value VK_SUCCESS))
      (let* ((cap (if (= p-count 0) 2 (vk-in p-count 0)))
             (n (min cap 2)))
        (when (>= n 1) (vk-out p-modes 0 (vk-value VK_PRESENT_MODE_FIFO_KHR)))
        (when (>= n 2) (vk-out p-modes 1 (vk-value VK_PRESENT_MODE_IMMEDIATE_KHR)))
        (when (/= p-count 0) (vk-out p-count 0 n))
        (if (< cap 2) (vk-value VK_INCOMPLETE) (vk-value VK_SUCCESS)))))

(defvk vkGetPhysicalDevicePresentRectanglesKHR (physical-device surface p-count p-rects)
  "enumerate display present rectangles for SURFACE"
  (:cost :other)
  (if (= p-rects 0)
      (progn
        (when (/= p-count 0) (vk-out p-count 0 1))
        (vk-value VK_SUCCESS))
      (let* ((cap (if (= p-count 0) 1 (vk-in p-count 0)))
             (n (min cap 1)))
        (when (>= n 1)
          (vk-set vk-mem VkRect2D p-rects :offset.x 0 :offset.y 0
                  :extent.width 1280 :extent.height 720))
        (when (/= p-count 0) (vk-out p-count 0 n))
        (if (< cap 1) (vk-value VK_INCOMPLETE) (vk-value VK_SUCCESS)))))

(defvk vkGetDeviceGroupPresentCapabilitiesKHR (device p-capabilities)
  "query device-group present capabilities"
  (:cost :other)
  (when (/= p-capabilities 0)
    (vk-set vk-mem VkDeviceGroupPresentCapabilitiesKHR p-capabilities
            :present-mask.0 1
            :modes (vk-value VK_DEVICE_GROUP_PRESENT_MODE_LOCAL_BIT_KHR)))
  (vk-value VK_SUCCESS))

(defvk vkGetDeviceGroupSurfacePresentModesKHR (device surface p-modes)
  "query device-group surface present mode flags"
  (:cost :other)
  (when (/= p-modes 0)
    (vk-out p-modes 0 (vk-value VK_DEVICE_GROUP_PRESENT_MODE_LOCAL_BIT_KHR)))
  (vk-value VK_SUCCESS))

;;; ---- instance and physical-device enumeration and queries -----------------------------------------

(defvk vkEnumerateInstanceVersion (p-api-version)
  "report the highest Vulkan API version supported by the reference model (1.3.0)"
  (:cost :other)
  (when (/= p-api-version 0)
    (vk-out p-api-version 0 (logior (ash 1 22) (ash 3 12))))
  (vk-value VK_SUCCESS))

(defvk vkEnumerateInstanceExtensionProperties (layer-name p-count p-properties)
  "enumerate instance extension properties"
  (:cost :other)
  (when (/= p-count 0)
    (vk-out p-count 0 0))
  (vk-value VK_SUCCESS))

(defvk vkEnumerateInstanceLayerProperties (p-count p-properties)
  "enumerate instance layer properties"
  (:cost :other)
  (when (/= p-count 0)
    (vk-out p-count 0 0))
  (vk-value VK_SUCCESS))

(defvk vkEnumerateDeviceExtensionProperties (physical-device layer-name p-count p-properties)
  "enumerate device extension properties"
  (:cost :other)
  (when (/= p-count 0)
    (vk-out p-count 0 0))
  (vk-value VK_SUCCESS))

(defvk vkEnumerateDeviceLayerProperties (physical-device p-count p-properties)
  "enumerate device layer properties"
  (:cost :other)
  (when (/= p-count 0)
    (vk-out p-count 0 0))
  (vk-value VK_SUCCESS))

(defvk vkEnumeratePhysicalDevices (instance p-count p-physical-devices)
  "enumerate physical devices exposed by INSTANCE"
  (:cost :other)
  (if (= p-physical-devices 0)
      (progn
        (when (/= p-count 0) (vk-out p-count 0 1))
        (vk-value VK_SUCCESS))
      (let* ((cap (if (= p-count 0) 1 (vk-in p-count 0)))
             (n (min cap 1)))
        (when (>= n 1)
          (vk-out p-physical-devices 0 (vk-tag-handle #x91 1)))
        (when (/= p-count 0) (vk-out p-count 0 n))
        (if (< cap 1) (vk-value VK_INCOMPLETE) (vk-value VK_SUCCESS)))))

(defvk vkEnumeratePhysicalDeviceGroups (instance p-count p-groups)
  "enumerate physical device groups exposed by INSTANCE"
  (:cost :other)
  (if (= p-groups 0)
      (progn
        (when (/= p-count 0) (vk-out p-count 0 1))
        (vk-value VK_SUCCESS))
      (let* ((cap (if (= p-count 0) 1 (vk-in p-count 0)))
             (n (min cap 1)))
        (when (>= n 1)
          (vk-set vk-mem VkPhysicalDeviceGroupProperties p-groups
                  :physical-device-count 1
                  :physical-devices.0 (vk-tag-handle #x91 1)
                  :subset-allocation 0))
        (when (/= p-count 0) (vk-out p-count 0 n))
        (if (< cap 1) (vk-value VK_INCOMPLETE) (vk-value VK_SUCCESS)))))

(defvk vkGetInstanceProcAddr (instance p-name)
  "resolve a Vulkan instance function pointer by name"
  (:cost :other)
  (if (= p-name 0) 0 (logior #xF000000000 (ldb (byte 32 0) p-name))))

(defvk vkGetDeviceProcAddr (device p-name)
  "resolve a Vulkan device function pointer by name"
  (:cost :other)
  (if (= p-name 0) 0 (logior #xF100000000 (ldb (byte 32 0) p-name))))

(defvk vkGetPhysicalDeviceProperties (physical-device p-properties)
  "query VkPhysicalDeviceProperties for PHYSICAL-DEVICE"
  (:cost :other)
  (vk-fill-phys-props vk-mem p-properties))

(defvk vkGetPhysicalDeviceProperties2 (physical-device p-properties)
  "query VkPhysicalDeviceProperties2 for PHYSICAL-DEVICE"
  (:cost :other)
  (when (/= p-properties 0)
    (vk-fill-phys-props vk-mem (+ p-properties (vk-offsetof VkPhysicalDeviceProperties2 :properties)))))

(defvk vkGetPhysicalDeviceFeatures (physical-device p-features)
  "query VkPhysicalDeviceFeatures for PHYSICAL-DEVICE"
  (:cost :other)
  (vk-fill-phys-features vk-mem p-features))

(defvk vkGetPhysicalDeviceFeatures2 (physical-device p-features)
  "query VkPhysicalDeviceFeatures2 for PHYSICAL-DEVICE"
  (:cost :other)
  (when (/= p-features 0)
    (vk-fill-phys-features vk-mem (+ p-features (vk-offsetof VkPhysicalDeviceFeatures2 :features)))))

(defvk vkGetPhysicalDeviceFormatProperties (physical-device format p-format-properties)
  "query VkFormatProperties for FORMAT"
  (:cost :other)
  (vk-fill-format-props vk-mem format p-format-properties))

(defvk vkGetPhysicalDeviceFormatProperties2 (physical-device format p-format-properties)
  "query VkFormatProperties2 for FORMAT"
  (:cost :other)
  (when (/= p-format-properties 0)
    (vk-fill-format-props vk-mem format
                          (+ p-format-properties (vk-offsetof VkFormatProperties2 :format-properties)))))

(defvk vkGetPhysicalDeviceImageFormatProperties (physical-device format type tiling usage flags p-props)
  "query VkImageFormatProperties for an image configuration"
  (:cost :other)
  (vk-fill-image-format-props vk-mem p-props)
  (vk-value VK_SUCCESS))

(defvk vkGetPhysicalDeviceImageFormatProperties2 (physical-device info p-props)
  "query VkImageFormatProperties2 for an image configuration"
  (:cost :other)
  (when (/= p-props 0)
    (vk-fill-image-format-props vk-mem (+ p-props (vk-offsetof VkImageFormatProperties2 :image-format-properties))))
  (vk-value VK_SUCCESS))

(defvk vkGetPhysicalDeviceMemoryProperties (physical-device p-mem-props)
  "query VkPhysicalDeviceMemoryProperties"
  (:cost :other)
  (vk-fill-mem-props vk-mem p-mem-props))

(defvk vkGetPhysicalDeviceMemoryProperties2 (physical-device p-mem-props)
  "query VkPhysicalDeviceMemoryProperties2"
  (:cost :other)
  (when (/= p-mem-props 0)
    (vk-fill-mem-props vk-mem (+ p-mem-props (vk-offsetof VkPhysicalDeviceMemoryProperties2 :memory-properties)))))

(defvk vkGetPhysicalDeviceQueueFamilyProperties (physical-device p-count p-props)
  "enumerate VkQueueFamilyProperties for PHYSICAL-DEVICE"
  (:cost :other)
  (if (= p-props 0)
      (when (/= p-count 0) (vk-out p-count 0 1))
      (let* ((cap (if (= p-count 0) 1 (vk-in p-count 0)))
             (n (min cap 1)))
        (when (>= n 1) (vk-fill-queue-family-prop vk-mem p-props))
        (when (/= p-count 0) (vk-out p-count 0 n)))))

(defvk vkGetPhysicalDeviceQueueFamilyProperties2 (physical-device p-count p-props)
  "enumerate VkQueueFamilyProperties2 for PHYSICAL-DEVICE"
  (:cost :other)
  (if (= p-props 0)
      (when (/= p-count 0) (vk-out p-count 0 1))
      (let* ((cap (if (= p-count 0) 1 (vk-in p-count 0)))
             (n (min cap 1)))
        (when (>= n 1)
          (vk-fill-queue-family-prop vk-mem (+ p-props (vk-offsetof VkQueueFamilyProperties2 :queue-family-properties))))
        (when (/= p-count 0) (vk-out p-count 0 n)))))

(defvk vkGetPhysicalDeviceSparseImageFormatProperties (physical-device format type samples usage tiling p-count p-props)
  "enumerate sparse image format properties"
  (:cost :other)
  (when (/= p-count 0)
    (vk-out p-count 0 0)))

(defvk vkGetPhysicalDeviceSparseImageFormatProperties2 (physical-device format-info p-count p-props)
  "enumerate sparse image format properties (Vulkan 1.1)"
  (:cost :other)
  (when (/= p-count 0)
    (vk-out p-count 0 0)))

(defvk vkGetPhysicalDeviceExternalBufferProperties (physical-device info p-props)
  "query external memory capabilities for a buffer configuration"
  (:cost :other)
  (when (/= p-props 0)
    (vk-set vk-mem VkExternalBufferProperties p-props
            :external-memory-properties.external-memory-features 0
            :external-memory-properties.export-from-imported-handle-types 0
            :external-memory-properties.compatible-handle-types 0)))

(defvk vkGetPhysicalDeviceExternalFenceProperties (physical-device info p-props)
  "query external handle capabilities for a fence configuration"
  (:cost :other)
  (when (/= p-props 0)
    (vk-set vk-mem VkExternalFenceProperties p-props
            :export-from-imported-handle-types 0
            :compatible-handle-types 0
            :external-fence-features 0)))

(defvk vkGetPhysicalDeviceExternalSemaphoreProperties (physical-device info p-props)
  "query external handle capabilities for a semaphore configuration"
  (:cost :other)
  (when (/= p-props 0)
    (vk-set vk-mem VkExternalSemaphoreProperties p-props
            :export-from-imported-handle-types 0
            :compatible-handle-types 0
            :external-semaphore-features 0)))

(defvk vkGetPhysicalDeviceToolProperties (physical-device p-count p-props)
  "enumerate active profiling/validation tools on PHYSICAL-DEVICE"
  (:cost :other)
  (when (/= p-count 0)
    (vk-out p-count 0 0))
  (vk-value VK_SUCCESS))

;;; ---- device queries, descriptor buffers, private data, caches and templates -----------------------

(defvk vkGetDeviceQueue (device family-index queue-index p-queue)
  "retrieve a VkQueue handle for FAMILY-INDEX and QUEUE-INDEX"
  (:cost :other)
  (when (/= p-queue 0)
    (vk-out p-queue 0 (vk-tag-handle #x9E (logior (ash family-index 8) queue-index)))))

(defvk vkGetDeviceQueue2 (device queue-info p-queue)
  "retrieve a VkQueue handle using VkDeviceQueueInfo2"
  (:cost :other)
  (when (/= p-queue 0)
    (vk-out p-queue 0 (vk-tag-handle #x9E (logior (ash (vk-in queue-info :queue-family-index) 8)
                                                  (vk-in queue-info :queue-index))))))

(defvk vkGetBufferMemoryRequirements (device buffer p-reqs)
  "query memory requirements for BUFFER"
  (:cost :other)
  (vk-fill-buf-mem-reqs vk buffer p-reqs))

(defvk vkGetBufferMemoryRequirements2 (device info p-reqs)
  "query memory requirements for a buffer via VkBufferMemoryRequirementsInfo2"
  (:cost :other)
  (when (/= p-reqs 0)
    (vk-fill-buf-mem-reqs vk (vk-in info :buffer)
                          (+ p-reqs (vk-offsetof VkMemoryRequirements2 :memory-requirements)))))

(defvk vkGetDeviceBufferMemoryRequirements (device info p-reqs)
  "query memory requirements for a hypothetical buffer from VkDeviceBufferMemoryRequirements"
  (:cost :other)
  (when (/= p-reqs 0)
    (let* ((ci (vk-in info :p-create-info))
           (sz (if (= ci 0) 256 (max 256 (vk-align-up-u64 (vk-read vk-mem VkBufferCreateInfo ci :size) 256)))))
      (vk-set vk-mem VkMemoryRequirements (+ p-reqs (vk-offsetof VkMemoryRequirements2 :memory-requirements))
              :size sz :alignment 256 :memory-type-bits #x3))))

(defvk vkGetImageMemoryRequirements (device image p-reqs)
  "query memory requirements for IMAGE"
  (:cost :other)
  (vk-fill-img-mem-reqs vk image p-reqs))

(defvk vkGetImageMemoryRequirements2 (device info p-reqs)
  "query memory requirements for an image via VkImageMemoryRequirementsInfo2"
  (:cost :other)
  (when (/= p-reqs 0)
    (vk-fill-img-mem-reqs vk (vk-in info :image)
                          (+ p-reqs (vk-offsetof VkMemoryRequirements2 :memory-requirements)))))

(defvk vkGetDeviceImageMemoryRequirements (device info p-reqs)
  "query memory requirements for a hypothetical image from VkDeviceImageMemoryRequirements"
  (:cost :other)
  (when (/= p-reqs 0)
    (let* ((ci (vk-in info :p-create-info))
           (sz (if (= ci 0) 4096
                   (max 4096 (vk-align-up-u64
                              (* (max 1 (vk-read vk-mem VkImageCreateInfo ci :extent.width))
                                 (max 1 (vk-read vk-mem VkImageCreateInfo ci :extent.height))
                                 (max 1 (vk-read vk-mem VkImageCreateInfo ci :extent.depth))
                                 (max 1 (vk-read vk-mem VkImageCreateInfo ci :array-layers))
                                 4)
                              4096)))))
      (vk-set vk-mem VkMemoryRequirements (+ p-reqs (vk-offsetof VkMemoryRequirements2 :memory-requirements))
              :size sz :alignment 4096 :memory-type-bits #x3))))

(defvk vkGetImageSparseMemoryRequirements (device image p-count p-reqs)
  "query sparse memory requirements for IMAGE"
  (:cost :other)
  (when (/= p-count 0) (vk-out p-count 0 0)))

(defvk vkGetImageSparseMemoryRequirements2 (device info p-count p-reqs)
  "query sparse memory requirements for an image (Vulkan 1.1)"
  (:cost :other)
  (when (/= p-count 0) (vk-out p-count 0 0)))

(defvk vkGetDeviceImageSparseMemoryRequirements (device info p-count p-reqs)
  "query sparse memory requirements for a hypothetical image (Vulkan 1.3)"
  (:cost :other)
  (when (/= p-count 0) (vk-out p-count 0 0)))

(defvk vkGetImageSubresourceLayout (device image subresource p-layout)
  "query host memory layout of a linear image subresource"
  (:cost :other)
  (vk-fill-img-subresource-layout vk image
                                  (if (= subresource 0) 0 (vk-in subresource :mip-level))
                                  (if (= subresource 0) 0 (vk-in subresource :array-layer))
                                  p-layout))

(defvk vkGetImageSubresourceLayout2 (device image subresource p-layout)
  "query host memory layout of a linear image subresource (maintenance5)"
  (:cost :other)
  (when (/= p-layout 0)
    (vk-fill-img-subresource-layout vk image
                                    (if (= subresource 0) 0 (vk-in subresource :image-subresource.mip-level))
                                    (if (= subresource 0) 0 (vk-in subresource :image-subresource.array-layer))
                                    (+ p-layout (vk-offsetof VkSubresourceLayout2 :subresource-layout)))))

(defvk vkGetDeviceImageSubresourceLayout (device info p-layout)
  "query host memory layout of a hypothetical image subresource (maintenance5)"
  (:cost :other)
  (when (/= p-layout 0)
    (let* ((ci (vk-in info :p-create-info))
           (w (if (= ci 0) 1 (max 1 (vk-read vk-mem VkImageCreateInfo ci :extent.width))))
           (h (if (= ci 0) 1 (max 1 (vk-read vk-mem VkImageCreateInfo ci :extent.height))))
           (d (if (= ci 0) 1 (max 1 (vk-read vk-mem VkImageCreateInfo ci :extent.depth))))
           (row (* w 4))
           (slice (* row h))
           (size (* slice d)))
      (vk-set vk-mem VkSubresourceLayout (+ p-layout (vk-offsetof VkSubresourceLayout2 :subresource-layout))
              :offset 0 :size size :row-pitch row :array-pitch size :depth-pitch slice))))

(defvk vkGetBufferDeviceAddress (device info)
  "return the 64-bit GPU device address of the buffer named in INFO"
  (:cost :other)
  (let ((buf (vk-in info :buffer)))
    (if (= (ash buf -32) #xB0)
        (let ((idx (vk-handle-index buf)))
          (when (< idx 32) (vk-set-bit (vkm-buf-address vk) idx t))
          (if (< idx 32) (aref (vkm-buf-bda vk) idx) 0))
        0)))

(defvk vkGetBufferOpaqueCaptureAddress (device info)
  "return the opaque capture address of the buffer named in INFO"
  (:cost :other)
  (let ((buf (vk-in info :buffer)))
    (if (= (ash buf -32) #xB0)
        (let ((idx (vk-handle-index buf)))
          (if (< idx 32) (aref (vkm-buf-bda vk) idx) 0))
        0)))

(defvk vkGetDeviceMemoryOpaqueCaptureAddress (device info)
  "return the opaque capture address of the device memory allocation named in INFO"
  (:cost :other)
  (let ((mem (vk-in info :memory)))
    (if (= (ash mem -32) #xAE)
        (let ((idx (vk-handle-index mem)))
          (if (< idx 32) (+ #x40000000 (* idx #x100000)) 0))
        0)))

(defvk vkGetDeviceMemoryCommitment (device memory p-committed)
  "report the lazily-allocated bytes currently committed to MEMORY"
  (:cost :other)
  (let ((sz 0))
    (declare (type (unsigned-byte 64) sz))
    (when (= (ash memory -32) #xAE)
      (let ((idx (vk-handle-index memory)))
        (when (< idx 32)
          (setq sz (aref (vkm-mem-size vk) idx)))))
    (when (/= p-committed 0)
      (vk-out p-committed 0 sz))))

(defvk vkGetDeviceGroupPeerMemoryFeatures (device heap-index local-idx remote-idx p-features)
  "query peer memory access features between physical devices in a device group"
  (:cost :other)
  (when (/= p-features 0)
    (vk-out p-features 0 (logior (vk-value VK_PEER_MEMORY_FEATURE_COPY_SRC_BIT)
                                 (vk-value VK_PEER_MEMORY_FEATURE_COPY_DST_BIT)))))

(defvk vkGetDescriptorSetLayoutSupport (device create-info p-support)
  "query whether the descriptor set layout described by CREATE-INFO is supported"
  (:cost :other)
  (when (/= p-support 0)
    (vk-set vk-mem VkDescriptorSetLayoutSupport p-support :supported (vk-value VK_TRUE))))

(defvk vkGetDescriptorSetLayoutSizeEXT (device layout p-size)
  "query the byte size of a descriptor set layout in a descriptor buffer"
  (:cost :other)
  (let ((sz 32))
    (declare (type (unsigned-byte 64) sz))
    (when (= (ash layout -32) #xD5)
      (let ((idx (vk-handle-index layout)))
        (when (< idx 16)
          (setq sz (aref (vkm-dsl-size vk) idx)))))
    (when (/= p-size 0)
      (vk-out p-size 0 sz))))

(defvk vkGetDescriptorSetLayoutBindingOffsetEXT (device layout binding p-offset)
  "query the byte offset of BINDING within a descriptor set layout"
  (:cost :other)
  (when (/= p-offset 0)
    (vk-out p-offset 0 (* binding 32))))

(defvk vkGetDescriptorEXT (device info data-size p-descriptor)
  "serialise a descriptor payload from INFO into host buffer P-DESCRIPTOR"
  (:cost :other)
  (when (and (/= p-descriptor 0) (>= data-size 8))
    (let ((off (ldb (byte 32 0) (vka-off vk-mem p-descriptor)))
          (dtype (vk-in info :type)))
      (vka-put64 vk-mem off (logior #xDE5C00000000 dtype)))))

(defvk vkGetBufferOpaqueCaptureDescriptorDataEXT (device info p-data)
  "retrieve opaque capture descriptor data for a buffer"
  (:cost :other)
  (when (/= p-data 0)
    (vka-put64 vk-mem (ldb (byte 32 0) (vka-off vk-mem p-data)) (vk-in info :buffer)))
  (vk-value VK_SUCCESS))

(defvk vkGetImageOpaqueCaptureDescriptorDataEXT (device info p-data)
  "retrieve opaque capture descriptor data for an image"
  (:cost :other)
  (when (/= p-data 0)
    (vka-put64 vk-mem (ldb (byte 32 0) (vka-off vk-mem p-data)) (vk-in info :image)))
  (vk-value VK_SUCCESS))

(defvk vkGetImageViewOpaqueCaptureDescriptorDataEXT (device info p-data)
  "retrieve opaque capture descriptor data for an image view"
  (:cost :other)
  (when (/= p-data 0)
    (vka-put64 vk-mem (ldb (byte 32 0) (vka-off vk-mem p-data)) (vk-in info :image-view)))
  (vk-value VK_SUCCESS))

(defvk vkGetSamplerOpaqueCaptureDescriptorDataEXT (device info p-data)
  "retrieve opaque capture descriptor data for a sampler"
  (:cost :other)
  (when (/= p-data 0)
    (vka-put64 vk-mem (ldb (byte 32 0) (vka-off vk-mem p-data)) (vk-in info :sampler)))
  (vk-value VK_SUCCESS))

(defvk vkGetPipelineCacheData (device cache p-data-size p-data)
  "query or retrieve serialised data from a VkPipelineCache"
  (:cost :other)
  (let ((sz 16))
    (declare (type (unsigned-byte 64) sz))
    (when (= (ash cache -32) #x9C)
      (let ((idx (vk-handle-index cache)))
        (when (< idx 16)
          (setq sz (max 16 (aref (vkm-pc-size vk) idx))))))
    (if (= p-data 0)
        (progn
          (when (/= p-data-size 0) (vk-out p-data-size 0 sz))
          (vk-value VK_SUCCESS))
        (let* ((cap (if (= p-data-size 0) sz (vk-in p-data-size 0)))
               (n (min cap sz)))
          (when (>= n 8)
            (vka-put64 vk-mem (ldb (byte 32 0) (vka-off vk-mem p-data)) cache))
          (when (/= p-data-size 0) (vk-out p-data-size 0 n))
          (if (< cap sz) (vk-value VK_INCOMPLETE) (vk-value VK_SUCCESS))))))

(defvk vkMergePipelineCaches (device dst-cache src-count src-caches)
  "merge SRC-COUNT source pipeline caches into DST-CACHE"
  (:cost :other)
  (when (and (= (ash dst-cache -32) #x9C) (/= src-caches 0))
    (let ((didx (vk-handle-index dst-cache)))
      (when (< didx 16)
        (dotimes (i src-count)
          (let ((sc (vk-in src-caches i)))
            (when (= (ash sc -32) #x9C)
              (let ((sidx (vk-handle-index sc)))
                (when (< sidx 16)
                  (setf (aref (vkm-pc-size vk) didx)
                        (+ (aref (vkm-pc-size vk) didx) (aref (vkm-pc-size vk) sidx)))))))))))
  (vk-value VK_SUCCESS))

(defvk vkGetQueryPoolResults (device query-pool first-query query-count data-size p-data stride flags)
  "copy query results from QUERY-POOL into P-DATA respecting 64-bit and availability flags"
  (:cost :other)
  (let ((all-ready t)
        (wide (/= (logand flags (vk-value VK_QUERY_RESULT_64_BIT)) 0))
        (with-avail (/= (logand flags (vk-value VK_QUERY_RESULT_WITH_AVAILABILITY_BIT)) 0)))
    (when (= (ash query-pool -32) #x09)
      (let ((pidx (vk-handle-index query-pool)))
        (when (< pidx 16)
          (dotimes (i query-count)
            (let ((q (+ first-query i)))
              (when (< q 32)
                (let* ((slot (+ (* pidx 32) q))
                       (av (aref (vkm-qp-avail vk) slot))
                       (val (aref (vkm-qp-values vk) slot)))
                  (when (= av 0) (setq all-ready nil))
                  (when (/= p-data 0)
                    (let ((off (ldb (byte 32 0) (vka-off vk-mem (+ p-data (* i stride))))))
                      (if wide
                          (progn
                            (vka-put64 vk-mem off val)
                            (when with-avail (vka-put64 vk-mem (+ off 8) av)))
                          (progn
                            (vka-put32 vk-mem off (ldb (byte 32 0) val))
                            (when with-avail (vka-put32 vk-mem (+ off 4) av)))))))))))))
    (if all-ready (vk-value VK_SUCCESS) (vk-value VK_NOT_READY))))

(defvk vkGetRenderAreaGranularity (device render-pass p-granularity)
  "query optimal render-area granularity for RENDER-PASS"
  (:cost :other)
  (when (/= p-granularity 0)
    (vk-set vk-mem VkExtent2D p-granularity :width 1 :height 1)))

(defvk vkGetRenderingAreaGranularity (device info p-granularity)
  "query optimal rendering-area granularity for dynamic rendering (maintenance5)"
  (:cost :other)
  (when (/= p-granularity 0)
    (vk-set vk-mem VkExtent2D p-granularity :width 1 :height 1)))

(defvk vkSetPrivateData (device object-type object-handle slot data)
  "associate 64-bit DATA with (SLOT, OBJECT-HANDLE)"
  (:cost :other)
  (let ((found nil)
        (n (vkm-pd-count vk)))
    (dotimes (i n)
      (when (and (= (aref (vkm-pd-slot vk) i) slot)
                 (= (aref (vkm-pd-obj vk) i) object-handle))
        (setf (aref (vkm-pd-val vk) i) data
              found t)))
    (when (and (not found) (< n 32))
      (setf (aref (vkm-pd-slot vk) n) slot
            (aref (vkm-pd-obj vk) n) object-handle
            (aref (vkm-pd-val vk) n) data
            (vkm-pd-count vk) (+ n 1))))
  (vk-value VK_SUCCESS))

(defvk vkGetPrivateData (device object-type object-handle slot p-data)
  "retrieve 64-bit private data associated with (SLOT, OBJECT-HANDLE)"
  (:cost :other)
  (let ((val 0)
        (n (vkm-pd-count vk)))
    (declare (type (unsigned-byte 64) val))
    (dotimes (i n)
      (when (and (= (aref (vkm-pd-slot vk) i) slot)
                 (= (aref (vkm-pd-obj vk) i) object-handle))
        (setq val (aref (vkm-pd-val vk) i))))
    (when (/= p-data 0)
      (vk-out p-data 0 val))))

(defvk vkSetDebugUtilsObjectNameEXT (device name-info)
  "record a debug object name assignment"
  (:cost :other)
  (setf (vkm-debug-name-count vk) (+ (vkm-debug-name-count vk) 1))
  (vk-value VK_SUCCESS))

(defvk vkSetDebugUtilsObjectTagEXT (device tag-info)
  "record a debug object tag attachment"
  (:cost :other)
  (setf (vkm-debug-tag-count vk) (+ (vkm-debug-tag-count vk) 1))
  (vk-value VK_SUCCESS))

(defvk vkSubmitDebugUtilsMessageEXT (instance severity types callback-data)
  "dispatch a debug messenger message"
  (:cost :other)
  (setf (vkm-debug-msg-count vk) (+ (vkm-debug-msg-count vk) 1)))

(defvk vkUpdateDescriptorSetWithTemplate (device descriptor-set template data)
  "update DESCRIPTOR-SET using descriptor update TEMPLATE and packed host DATA"
  (:cost :other)
  (vk-apply-descriptor-template-to-set vk (vk-set-index descriptor-set) template data))
