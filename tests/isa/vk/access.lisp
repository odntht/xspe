;; What Vulkan's draws, dispatches and passes touch (src/isa/vk/access.lisp), as streams (streams.lisp). The answers
;; are worked out from [VKSPEC]: "Synchronization and Cache Control", "Render Pass", "Drawing Commands".

(in-package :isa.vk)

(setq *print-pretty* nil *alarms* t)

(defvar *views* nil)

(defun image (layout)
  "a new image in LAYOUT that can be a target and a texture, and its view"
  (let* ((i (made (vk/create-image *m* 0 (at VkImageCreateInfo :format 37
                                             :usage (vk-value VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT
                                                              VK_IMAGE_USAGE_SAMPLED_BIT)) 0 out) VkImage))
         (v (made (vk/create-image-view *m* 0 (at VkImageViewCreateInfo :image i :format 37) 0 out) VkImageView)))
    (setf (aref (vkm-layout *m*) (vk-image-resource *m* i "test")) layout)
    (setq *views* (append *views* (list v)))))
(defun view (n) (nth n *views*))
(defun start (&rest layouts) (setq *views* nil) (dolist (l layouts) (image l)))

(defmacro color () `(layout "COLOR_ATTACHMENT_OPTIMAL"))
(defmacro depth () `(layout "DEPTH_ATTACHMENT_OPTIMAL"))
(defmacro sampled () `(layout "SHADER_READ_ONLY_OPTIMAL"))
(defmacro op (name) `(vk-value ,(format nil "VK_ATTACHMENT_~A" name)))

(defun attachment (n layout load store &optional resolve)
  (at VkRenderingAttachmentInfo :image-view (view n) :image-layout layout :load-op load :store-op store
      :resolve-mode (if resolve 1 0) :resolve-image-view (if resolve (view resolve) 0)))
(defun begin (color &optional (depth 0))
  (vk/cmd-begin-rendering *m* (at VkRenderingInfo :layer-count 1 :color-attachment-count (if (= color 0) 0 1)
                                  :p-color-attachments color :p-depth-attachment depth)))
(defun end () (vk/cmd-end-rendering *m*))
(defun draw () (vk/cmd-draw *m* 3 1 0 0))
(defun target (n &optional (load (op "LOAD_OP_LOAD")) (store (op "STORE_OP_STORE")) resolve)
  (let ((gfx (vkm-gfx *m*))) (setf (gs blend 0 write-mask) 15 (gs blend 0 write-enable) 1))
  (begin (attachment n (color) load store resolve)))
(defun pass (n) (target n) (draw) (end))

(defun binds (stages type &key (view 0) (buffer 0) (layout 0) (binding 2) (count 1) flags (point 0))
  "a set of one binding for shader STAGES, bound at bind point POINT"
  (let* ((b (at VkDescriptorSetLayoutBinding :binding binding :descriptor-type type :descriptor-count count
                :stage-flags stages))
         (more (if flags (at VkDescriptorSetLayoutBindingFlagsCreateInfo :binding-count 1
                             :p-binding-flags (at VkDescriptorBindingFlags flags)) 0))
         (dsl (made (vk/create-descriptor-set-layout *m* 0
                      (at VkDescriptorSetLayoutCreateInfo :binding-count 1 :p-bindings b :p-next more) 0 out)
                    VkDescriptorSetLayout))
         (set (made (vk/allocate-descriptor-sets *m* 0 (at VkDescriptorSetAllocateInfo :descriptor-set-count 1
                                                           :p-set-layouts (handles dsl)) out) VkDescriptorSet)))
    (vk/update-descriptor-sets *m* 0 1
      (at VkWriteDescriptorSet :dst-set set :dst-binding binding :descriptor-count 1 :descriptor-type type
          :p-image-info (at VkDescriptorImageInfo :image-view view :image-layout layout)
          :p-buffer-info (at VkDescriptorBufferInfo :buffer buffer)) 0 0)
    (vk/cmd-bind-descriptor-sets *m* point 0 0 1 (handles set) 0 0)))
(defmacro of-type (name) `(vk-value ,(format nil "VK_DESCRIPTOR_TYPE_~A" name)))
(defconstant +vertex+ 1)
(defconstant +fragment+ 16)
(defconstant +compute+ 32)
(defun samples (n stages) (binds stages (of-type "COMBINED_IMAGE_SAMPLER") :view (view n) :layout (sampled)))

(defun to-sampled (n dst)
  "target N of the last pass becomes a texture, for the stages DST"
  (image-barrier (img n) (color) (sampled) (stage "COLOR_ATTACHMENT_OUTPUT") (access "COLOR_ATTACHMENT_WRITE")
                 dst (access "SHADER_READ")))

;;; ---- targets --------------------------------------------------------------------------------------------

(defmacro color-order (&rest dst) `(barrier (stage "COLOR_ATTACHMENT_OUTPUT") (access "COLOR_ATTACHMENT_WRITE")
                                            (stage "COLOR_ATTACHMENT_OUTPUT") (access ,@dst)))
(stream "a pass, two draws" (start (color)) (target 0) (draw) (draw) (end))
(stream "two passes on one target" (start (color)) (pass 0) (pass 0))
(stream "a barrier between" (start (color)) (pass 0)
  (:order "barrier" (color-order "COLOR_ATTACHMENT_READ" "COLOR_ATTACHMENT_WRITE")) (pass 0))
(stream "a barrier that shows the writes to no load" (start (color)) (pass 0)
  (color-order "COLOR_ATTACHMENT_WRITE") (pass 0))
(stream "the same, and the next pass clears" (start (color)) (pass 0)
  (:order "barrier" (color-order "COLOR_ATTACHMENT_WRITE"))
  (target 0 (op "LOAD_OP_CLEAR")) (end))
(stream "a target in a layout it is not in" (start (sampled)) (pass 0))

;; a depth that a pass only reads: with the store NONE nothing is written, so its reads need no order among passes
(flet ((depth-pass (store write)
         (let ((gfx (vkm-gfx *m*))) (setf (gs depth test) 1 (gs depth write) write))
         (begin 0 (attachment 0 (depth) (op "LOAD_OP_LOAD") store)) (draw) (end)))
  (stream "two passes that test a depth, stores NONE" (start (depth))
    (depth-pass (op "STORE_OP_NONE") 0) (depth-pass (op "STORE_OP_NONE") 0))
  (stream "two passes that test a depth and store it" (start (depth))
    (depth-pass (op "STORE_OP_STORE") 0) (depth-pass (op "STORE_OP_STORE") 0))
  (stream "one tests it, the next writes it" (start (depth))
    (depth-pass (op "STORE_OP_NONE") 0) (depth-pass (op "STORE_OP_STORE") 1))
  (stream "an order between" (start (depth)) (depth-pass (op "STORE_OP_NONE") 0)
    (:order "barrier" (barrier (stage "EARLY_FRAGMENT_TESTS" "LATE_FRAGMENT_TESTS") 0
                               (stage "EARLY_FRAGMENT_TESTS" "LATE_FRAGMENT_TESTS") 0))
    (depth-pass (op "STORE_OP_STORE") 1)))

;;; ---- textures -------------------------------------------------------------------------------------------

(stream "drawn, then sampled by a fragment shader" (start (color) (color)) (pass 0)
  (:order "change" (to-sampled 0 (stage "FRAGMENT_SHADER"))) (samples 0 +fragment+) (pass 1))
(stream "sampled by a vertex shader too, behind a barrier for fragments" (start (color) (color)) (pass 0)
  (to-sampled 0 (stage "FRAGMENT_SHADER")) (samples 0 (logior +vertex+ +fragment+)) (pass 1))
(stream "drawn, then sampled with no barrier" (start (color) (color)) (pass 0) (samples 0 +fragment+) (pass 1))
(stream "bound, and nothing drawn" (start (color) (color)) (pass 0) (samples 0 +fragment+))
(stream "resolved, then sampled" (start (color) (color) (color))
  (progn (target 0 (op "LOAD_OP_CLEAR") (op "STORE_OP_DONT_CARE") 1) (draw) (end))
  (:order "change" (to-sampled 1 (stage "FRAGMENT_SHADER"))) (samples 1 +fragment+) (pass 2))
(stream "sampled by a dispatch" (start (color)) (pass 0) (:order "change" (to-sampled 0 (stage "COMPUTE_SHADER")))
  (binds +compute+ (of-type "SAMPLED_IMAGE") :view (view 0) :layout (sampled) :point 1) (vk/cmd-dispatch *m* 1 1 1))

;;; ---- buffers --------------------------------------------------------------------------------------------

(defun vertices (b read)
  (when read
    (let ((gfx (vkm-gfx *m*))) (setf (gs vertex-attribute 0 enable) 1 (gs vertex-attribute 0 binding) 3)))
  (vk/cmd-bind-vertex-buffers *m* 3 1 (handles (buf b)) (handles 0)))
(defmacro copied-to (stage access)
  `(barrier (stage "ALL_TRANSFER") (access "TRANSFER_WRITE") (stage ,stage) (access ,access)))
(stream "copy, drawn from" (copy 0 1) (vertices 1 t) (draw))
(stream "a barrier between" (copy 0 1) (vertices 1 t)
  (:order "barrier" (copied-to "VERTEX_INPUT" "VERTEX_ATTRIBUTE_READ")) (draw))
(stream "a vertex buffer that no attribute reads" (copy 0 1) (vertices 1 nil) (draw))
(stream "copy into the indices, a barrier for the vertices" (copy 0 1) (vk/cmd-bind-index-buffer *m* (buf 1) 0 0)
  (copied-to "VERTEX_INPUT" "VERTEX_ATTRIBUTE_READ") (vk/cmd-draw-indexed *m* 3 1 0 0 0))
(stream "copy into the arguments of an indirect draw" (copy 0 1)
  (:order "barrier" (copied-to "DRAW_INDIRECT" "INDIRECT_COMMAND_READ")) (vk/cmd-draw-indirect *m* (buf 1) 0 1 0))
(stream "copy into a uniform buffer" (copy 0 1) (:order "barrier" (copied-to "VERTEX_SHADER" "UNIFORM_READ"))
  (binds +vertex+ (of-type "UNIFORM_BUFFER") :buffer (buf 1)) (draw))
(stream "two passes recorded" (start (color)) (record 0 (lambda () (pass 0) (pass 0))))
(stream "and submitted" (start (color)) (record 0 (lambda () (pass 0) (pass 0))) (submit 0 0))

;;; ---- what is not known ----------------------------------------------------------------------------------

(defun storage (b) (binds +compute+ (of-type "STORAGE_BUFFER") :buffer (buf b) :point 1) (vk/cmd-dispatch *m* 1 1 1))
;; either may write it, or neither
(stream "two dispatches with one storage buffer" (storage 1) (storage 1))
(stream "a barrier between" (storage 1)
  (:order "barrier" (barrier (stage "COMPUTE_SHADER") (access "SHADER_WRITE") (stage "COMPUTE_SHADER")
                             (access "SHADER_READ" "SHADER_WRITE"))) (storage 1))
(defun bindless () (binds +fragment+ (of-type "SAMPLED_IMAGE") :count 1000 :flags 4 :binding 0))
(stream "copy, a draw with a bindless set" (copy 0 1) (bindless) (draw))
(stream "a barrier of everything between" (copy 0 1) (bindless)
  (:order "barrier" (barrier (stage "ALL_COMMANDS") (access "MEMORY_WRITE") (stage "ALL_COMMANDS")
                             (access "MEMORY_READ" "MEMORY_WRITE"))) (draw))
(defun address-of (b) (vk/get-buffer-device-address *m* 0 (at VkBufferDeviceAddressInfo :buffer (buf b))))
(stream "copy into a buffer whose address was asked for" (copy 0 1) (address-of 1) (binds 0 0) (draw))
(stream "copy into another buffer" (copy 0 2) (address-of 1) (draw))
(stream "a descriptor buffer" (copy 0 1)
  (vk/cmd-set-descriptor-buffer-offsets-ext *m* 0 0 1 1 (handles 0) (handles 0)) (draw))
(stream "a render pass object, after an upload" (start (color)) (upload (img 0) (color))
  (vk/cmd-begin-render-pass *m* (at VkRenderPassBeginInfo) 0))
(stream "a view of an image the model does not have" (copy 0 1)
  (binds +fragment+ (of-type "SAMPLED_IMAGE") :view (vk-tag-handle #x1E 37)) (draw))
