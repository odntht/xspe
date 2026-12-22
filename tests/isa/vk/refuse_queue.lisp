;; a queue the model has no room for: the submit refuses it by its own name, and says which there are
(in-package :isa.vk)
(vk/queue-submit (make-vk-model) (vk-tag-handle #x9E 4) 0 0 0)
