;; a submit that waits for a semaphore nothing has signalled: a device would wait for ever
(in-package :isa.vk)
(let* ((m (make-vk-model)) (a (vkm-arena m)) (out 0))
  (vka-init a)
  (setq out (vk-alloc a VkSemaphore))
  (vk/create-semaphore m 0 (vk-alloc a VkSemaphoreCreateInfo) 0 out)
  (let ((submit (vk-alloc a VkSubmitInfo)) (stages (vk-alloc a VkPipelineStageFlags)))
    (vk-set a VkSubmitInfo submit :wait-semaphore-count 1 :p-wait-semaphores out :p-wait-dst-stage-mask stages)
    (vk/queue-submit m (vk-tag-handle #x9E 0) 1 submit 0)))
