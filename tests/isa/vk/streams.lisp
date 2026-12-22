;; streams of Vulkan calls on the model's queues (sync.lisp, access.lisp use it): each is run whole, then once without
;; each of its calls that orders something: NEEDED, the answer gets worse without it; SPARE, it does not. The answer
;; (src/isa/vk/access.lisp): a race; not known, when only an access that a command makes perhaps would race; no race

(in-package :isa.vk)

(defvar *m* nil)
(defvar *a* nil)
(defvar *q* 0)
(defvar *alarms* nil "print each stream's first alarm?")

(defun fresh ()
  (setq *m* (make-vk-model) *a* (vkm-arena *m*) *q* 0)
  (vka-init *a*))

(defun buf (i) (vk-tag-handle #xB0 i))
(defun img (i) (vk-tag-handle #x1A i))
(defun queue (i) (vk-tag-handle #x9E i))
(defmacro stage (&rest names) `(vk-value ,@(mapcar (lambda (n) (format nil "VK_PIPELINE_STAGE_2_~A_BIT" n)) names)))
(defmacro access (&rest names) `(vk-value ,@(mapcar (lambda (n) (format nil "VK_ACCESS_2_~A_BIT" n)) names)))
(defmacro layout (name) `(vk-value ,(format nil "VK_IMAGE_LAYOUT_~A" name)))
(defmacro at (type &rest members)
  `(let ((p (vk-alloc *a* ,type))) ,@(when members `((vk-set *a* ,type p ,@members))) p))
(defun handles (&rest h)
  (let ((p (vk-alloc *a* "uint64_t" 4)))
    (loop for x in h for i from 0 do (vk-set *a* "uint64_t" (vk-elt "uint64_t" p i) x))
    p))
(defmacro made (form type) `(let ((out (vk-alloc *a* ,type))) ,form (vk-read *a* ,type out)))

(defun copy (src dst) (vk/cmd-copy-buffer *m* (buf src) (buf dst) 1 (at VkBufferCopy :size 64)))
(defun barrier (src src-access dst dst-access)
  "vkCmdPipelineBarrier with one memory barrier"
  (vk/cmd-pipeline-barrier *m* src dst 0 1 (at VkMemoryBarrier :src-access-mask src-access :dst-access-mask dst-access)
                           0 0 0 0))
(defun image-barrier (i old new src src-access dst dst-access)
  (vk/cmd-pipeline-barrier *m* src dst 0 0 0 0 0 1
                           (at VkImageMemoryBarrier :src-access-mask src-access :dst-access-mask dst-access
                               :old-layout old :new-layout new :image i)))
(defun races (&optional (n (vk-resource-count)))
  (let ((x 0)) (dotimes (r n x) (setq x (logior x (aref (vkm-raced *m*) r))))))

;;; ---- streams ---------------------------------------------------------------------------------------------

(defun run-stream (steps skip)
  "the bits of the races of STEPS less step SKIP, and 2 a race, 1 not known, 0 no race"
  (flet ((run (unknowns)
           (fresh)
           (setf (vkm-unknowns *m*) unknowns)
           (loop for (nil . f) in steps for i from 0 unless (eql i skip) do (funcall f))
           (races)))
    (let ((sure (run 0)))
      (if (/= sure 0) (values sure 2) (let ((may (run 1))) (values may (if (= may 0) 0 1)))))))

(defun show (what steps)
  (multiple-value-bind (bits answer) (run-stream steps nil)
    (let ((alarm (and *alarms* (vk-alarm *m*))))
      (format t "~A: ~[no race~;not known~;race ~D~]" what answer bits)
      (loop for (name) in steps for i from 0
            when name do (format t ", ~A ~:[spare~;needed~]" name (> (nth-value 1 (run-stream steps i)) answer)))
      (format t "~@[~%    ~A~]~%" alarm))))

(defmacro stream (what &rest steps)
  "each step a form, or (:order name form...): one whose need is told"
  `(show ,what (list ,@(mapcar (lambda (s)
                                 (if (eq (car s) :order)
                                     `(cons ,(second s) (lambda () ,@(cddr s)))
                                     `(cons nil (lambda () ,s))))
                               steps))))

(defun upload (i &optional (layout (layout "TRANSFER_DST_OPTIMAL")))
  (vk/cmd-copy-buffer-to-image *m* (buf 0) i layout 1 (at VkBufferImageCopy)))

(defun record (cb f)
  "F's commands into command buffer CB, which nothing executes yet"
  (setf (vkm-cb *m*) cb)
  (vk/begin-command-buffer *m* 0) (funcall f) (vk/end-command-buffer *m*))

(defun submit (q cb &key wait (stages (stage "ALL_COMMANDS")) signal (fence 0) wait-value signal-value)
  (vk/queue-submit *m* (queue q) 1
    (at VkSubmitInfo :command-buffer-count (if cb 1 0) :p-command-buffers (handles (vk-tag-handle #xCB (or cb 0)))
        :wait-semaphore-count (if wait 1 0) :p-wait-semaphores (handles (or wait 0))
        :p-wait-dst-stage-mask (at VkPipelineStageFlags stages)
        :signal-semaphore-count (if signal 1 0) :p-signal-semaphores (handles (or signal 0))
        :p-next (at VkTimelineSemaphoreSubmitInfo :p-wait-semaphore-values (handles (or wait-value 1))
                    :p-signal-semaphore-values (handles (or signal-value 1))))
    fence))
