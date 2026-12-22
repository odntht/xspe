;; Vulkan's commands on the queues' state (src/isa/vk/sync.lisp): what a stream of calls leaves unordered. Each
;; stream is run whole, then once without each of its calls that orders something: NEEDED, a race appears without
;; it; SPARE, none does. The answers are worked out from [VKSPEC], "Synchronization and Cache Control".

(in-package :isa.vk)

(setq *print-pretty* nil)

(defvar *m* nil)
(defvar *a* nil)
(defvar *q* 0)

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
  (fresh)
  (loop for (nil . f) in steps for i from 0 unless (eql i skip) do (funcall f))
  (races))

(defun show (what steps)
  (format t "~A: ~[no race~:;~:*race ~D~]" what (run-stream steps nil))
  (loop for (name) in steps for i from 0
        when name do (format t ", ~A ~:[spare~;needed~]" name (/= (run-stream steps i) 0)))
  (terpri))

(defmacro stream (what &rest steps)
  "each step a form, or (:order name form...): one whose need is told"
  `(show ,what (list ,@(mapcar (lambda (s)
                                 (if (eq (car s) :order)
                                     `(cons ,(second s) (lambda () ,@(cddr s)))
                                     `(cons nil (lambda () ,s))))
                               steps))))

(defmacro to-read ()
  `(barrier (stage "ALL_TRANSFER") (access "TRANSFER_WRITE") (stage "ALL_TRANSFER") (access "TRANSFER_READ")))

(stream "copy, copy of what it wrote" (copy 0 1) (copy 1 2))
(stream "copy, barrier, copy of what it wrote" (copy 0 1) (:order "barrier" (to-read)) (copy 1 2))
(stream "the same, the barrier twice" (copy 0 1) (:order "first" (to-read)) (:order "second" (to-read)) (copy 1 2))
(stream "two copies of one buffer" (copy 0 1) (:order "barrier" (to-read)) (copy 0 2))
;; a write after a read needs the order alone
(stream "copy, barrier with no access, write of its source" (copy 0 1)
  (:order "barrier" (barrier (stage "ALL_TRANSFER") 0 (stage "ALL_TRANSFER") 0)) (copy 2 0))
(stream "copy, barrier with no access, copy of what it wrote" (copy 0 1)
  (barrier (stage "ALL_TRANSFER") 0 (stage "ALL_TRANSFER") 0) (copy 1 2))
;; "Pipeline Stages": the source's earlier stages are ordered too, but only the named ones' writes are available
(stream "copy, barrier from a later pipeline, copy" (copy 0 1)
  (barrier (stage "COLOR_ATTACHMENT_OUTPUT") (access "MEMORY_WRITE") (stage "ALL_TRANSFER") (access "TRANSFER_READ"))
  (copy 1 2))
(stream "copy, barrier of all commands and memory, copy" (copy 0 1)
  (:order "barrier"
    (barrier (stage "ALL_COMMANDS") (access "MEMORY_WRITE") (stage "ALL_COMMANDS") (access "MEMORY_READ")))
  (copy 1 2))
;; TOP_OF_PIPE is no stage as a source, BOTTOM_OF_PIPE none as a destination
(stream "copy, barrier from the top of the pipe, copy" (copy 0 1)
  (barrier (stage "TOP_OF_PIPE") 0 (stage "ALL_TRANSFER") (access "TRANSFER_READ")) (copy 1 2))
(stream "copy, to the bottom of the pipe, copy" (copy 0 1)
  (barrier (stage "ALL_TRANSFER") (access "TRANSFER_WRITE") (stage "BOTTOM_OF_PIPE") 0) (copy 1 2))
;; the buffer a barrier names is the one whose writes it shows; its stages order all of them
(flet ((of (b) (vk/cmd-pipeline-barrier *m* (stage "ALL_TRANSFER") (stage "ALL_TRANSFER") 0 0 0 1
                                        (at VkBufferMemoryBarrier :src-access-mask (access "TRANSFER_WRITE")
                                            :dst-access-mask (access "TRANSFER_READ") :buffer (buf b)) 0 0)))
  (stream "copy, barrier of its buffer, copy" (copy 0 1) (:order "barrier" (of 1)) (copy 1 2))
  (stream "copy, barrier of another buffer, copy" (copy 0 1) (of 3) (copy 1 2)))
(flet ((two (src dst) (vk/cmd-pipeline-barrier2 *m*
                        (at VkDependencyInfo :memory-barrier-count 1 :p-memory-barriers
                            (at VkMemoryBarrier2 :src-stage-mask src :src-access-mask (access "TRANSFER_WRITE")
                                :dst-stage-mask dst :dst-access-mask (access "TRANSFER_READ"))))))
  (stream "copy, barrier2, copy" (copy 0 1)
    (:order "barrier" (two (stage "ALL_TRANSFER") (stage "ALL_TRANSFER"))) (copy 1 2))
  ;; what the state cannot tell: COPY holds four stages, and a scope that names one does not count
  (stream "copy, barrier2 of the copy stage alone (a false alarm)" (copy 0 1)
    (two (stage "COPY") (stage "ALL_TRANSFER")) (copy 1 2)))

;;; ---- layouts: "Image Layout Transitions" -----------------------------------------------------------------

(defun upload (i &optional (layout (layout "TRANSFER_DST_OPTIMAL")))
  (vk/cmd-copy-buffer-to-image *m* (buf 0) i layout 1 (at VkBufferImageCopy)))
(defun download (i)
  (vk/cmd-copy-image-to-buffer *m* i (layout "TRANSFER_SRC_OPTIMAL") (buf 1) 1 (at VkBufferImageCopy)))
(defmacro to-dst (&optional (old "UNDEFINED"))
  `(image-barrier (img 0) (layout ,old) (layout "TRANSFER_DST_OPTIMAL") (stage "ALL_TRANSFER") 0
                  (stage "ALL_TRANSFER") (access "TRANSFER_WRITE")))
(defmacro to-src (written)
  `(image-barrier (img 0) (layout "TRANSFER_DST_OPTIMAL") (layout "TRANSFER_SRC_OPTIMAL")
                  (stage "ALL_TRANSFER") ,written (stage "ALL_TRANSFER") (access "TRANSFER_READ")))
(stream "image: to destination, upload, to source, download" (:order "first change" (to-dst)) (upload (img 0))
  (:order "second change" (to-src (access "TRANSFER_WRITE"))) (download (img 0)))
(stream "the second change names no write" (to-dst) (upload (img 0)) (to-src 0) (download (img 0)))
(stream "upload in a layout the image is not in" (to-dst) (upload (img 0) (layout "GENERAL")))
(stream "a change from a layout the image is not in" (to-dst "GENERAL") (upload (img 0)))

;;; ---- events: "Events" ------------------------------------------------------------------------------------

(defun event () (made (vk/create-event *m* 0 (at VkEventCreateInfo) 0 out) VkEvent))
(let ((e 0))
  (flet ((wait () (vk/cmd-wait-events *m* 1 (handles e) (stage "ALL_TRANSFER") (stage "ALL_TRANSFER") 1
                                      (at VkMemoryBarrier :src-access-mask (access "TRANSFER_WRITE")
                                          :dst-access-mask (access "TRANSFER_READ")) 0 0 0 0)))
    (stream "copy, event set, waited for, copy" (setq e (event)) (copy 0 1)
      (vk/cmd-set-event *m* e (stage "ALL_TRANSFER")) (:order "wait" (wait)) (copy 1 2))
    (stream "event set, copy, waited for, copy" (setq e (event))
      (vk/cmd-set-event *m* e (stage "ALL_TRANSFER")) (copy 0 1) (wait) (copy 1 2))))
(let ((e 0) (d 0))
  (stream "copy, event set, copy of another buffer, waited for (2), copy" (setq e (event)) (copy 0 1)
    (setq d (at VkDependencyInfo :memory-barrier-count 1 :p-memory-barriers
                (at VkMemoryBarrier2 :src-stage-mask (stage "ALL_TRANSFER") :src-access-mask (access "TRANSFER_WRITE")
                    :dst-stage-mask (stage "ALL_TRANSFER") :dst-access-mask (access "TRANSFER_READ"))))
    (vk/cmd-set-event2 *m* e d) (copy 3 4) (:order "wait" (vk/cmd-wait-events2 *m* 1 (handles e) d)) (copy 1 2)))

;;; ---- queues ----------------------------------------------------------------------------------------------

(defun semaphore (&optional timeline)
  (made (vk/create-semaphore *m* 0 (at VkSemaphoreCreateInfo
                                       :p-next (if timeline (at VkSemaphoreTypeCreateInfo :semaphore-type
                                                                (vk-value VK_SEMAPHORE_TYPE_TIMELINE)) 0)) 0 out)
        VkSemaphore))
(defun fence () (made (vk/create-fence *m* 0 (at VkFenceCreateInfo) 0 out) VkFence))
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

(let ((s 0))
  (flet ((both () (setq s (semaphore)) (record 0 (lambda () (copy 0 1))) (record 1 (lambda () (copy 1 2)))))
    (stream "copy on queue 0, copy of it on queue 1" (both) (submit 0 0) (submit 1 1))
    (stream "the same with a semaphore" (both) (submit 0 0 :signal s) (submit 1 1 :wait s))
    ;; the reader is recorded before the writer: the queue's order counts, not the calls'
    (stream "the reader recorded first" (setq s (semaphore)) (record 1 (lambda () (copy 1 2)))
      (record 0 (lambda () (copy 0 1))) (submit 0 0 :signal s) (submit 1 1 :wait s))
    (stream "the wait is for another stage" (both) (submit 0 0 :signal s)
      (submit 1 1 :wait s :stages (stage "COMPUTE_SHADER")))
    (stream "one queue, two submits, no barrier" (both) (submit 0 0) (submit 0 1))
    (stream "one queue, the semaphore between" (both) (submit 0 0 :signal s) (submit 0 1 :wait s))))
;; "Semaphore Waiting": a timeline's earlier value was signalled before the second copy
(let ((s 0))
  (flet ((three () (setq s (semaphore t)) (record 0 (lambda () (copy 0 1))) (record 1 (lambda () (copy 0 2)))
           (submit 0 0 :signal s :signal-value 1) (submit 0 1 :signal s :signal-value 2)))
    (stream "timeline: 1 after a copy, 2 after another; 2 waited for, the second read" (three)
      (record 2 (lambda () (copy 2 3))) (submit 1 2 :wait s :wait-value 2))
    (stream "timeline: 1 waited for, the second read" (three)
      (record 2 (lambda () (copy 2 3))) (submit 1 2 :wait s :wait-value 1))))

;;; ---- the CPU: "Fences", "Memory Model" -------------------------------------------------------------------

(defun host-read (r) (let ((cpu *m*)) (with-isa (vk) (sync-read r (sync-host-read)))))
(defun host-write (r) (let ((cpu *m*)) (with-isa (vk) (sync-write r (sync-host-write) (vk-host)))))
(let ((f 0))
  (flet ((copies (to-host)
           (setq f (fence))
           (record 0 (lambda () (copy 0 1)
                       (when to-host
                         (barrier (stage "ALL_TRANSFER") (access "TRANSFER_WRITE")
                                  (stage "HOST") (access "HOST_READ"))))))
         (wait () (vk/wait-for-fences *m* 0 1 (handles f) 1 0)))
    (stream "copy to the CPU: barrier, fence" (copies t) (submit 0 0 :fence f) (:order "wait" (wait)) (host-read 1))
    (stream "the same with no barrier to the host" (copies nil) (submit 0 0 :fence f) (wait) (host-read 1))
    (stream "the CPU writes again what the queue only read" (host-write 0) (copies nil) (submit 0 0 :fence f)
      (:order "wait" (wait)) (host-write 0))
    (stream "queue idle in the fence's place" (copies t) (submit 0 0)
      (:order "idle" (vk/queue-wait-idle *m* (queue 0))) (host-read 1))
    (stream "another queue idle" (copies t) (submit 0 0) (vk/queue-wait-idle *m* (queue 1)) (host-read 1))
    (stream "device idle" (copies t) (submit 0 0) (:order "idle" (vk/device-wait-idle *m* 0)) (host-read 1))))

;;; ---- a frame: "WSI Swapchain" ----------------------------------------------------------------------------

(let ((sc 0) (got 0) (done 0) (i 0) (idx 0))
  (flet ((frame (wait-stage from-stage)
           (vk/acquire-next-image-khr *m* 0 sc 0 got 0 idx)
           (setq i (vk-tag-handle #x51 (+ (* 8 (vk-handle-index sc)) (vk-read *a* "uint32_t" idx))))
           (record 0 (lambda ()
                       (image-barrier i (layout "UNDEFINED") (layout "TRANSFER_DST_OPTIMAL") from-stage 0
                                      (stage "ALL_TRANSFER") (access "TRANSFER_WRITE"))
                       (upload i)
                       (image-barrier i (layout "TRANSFER_DST_OPTIMAL") (layout "PRESENT_SRC_KHR")
                                      (stage "ALL_TRANSFER") (access "TRANSFER_WRITE") (stage "BOTTOM_OF_PIPE") 0)))
           (submit 0 0 :wait got :stages wait-stage :signal done)
           (vk/queue-present-khr *m* (queue 0)
             (at VkPresentInfoKHR :wait-semaphore-count 1 :p-wait-semaphores (handles done) :swapchain-count 1
                 :p-swapchains (handles sc) :p-image-indices idx)))
         (start ()
           (setq got (semaphore) done (semaphore) idx (vk-alloc *a* "uint32_t")
                 sc (made (vk/create-swapchain-khr *m* 0 (at VkSwapchainCreateInfoKHR :min-image-count 2) 0 out)
                          VkSwapchainKHR))))
    ;; three frames on two images: the third writes the image the first showed
    (stream "three frames, each waits for its image at the copy" (start)
      (dotimes (k 3) (frame (stage "ALL_TRANSFER") (stage "ALL_TRANSFER"))))
    ;; the layout change does not start where the wait ended: it may overtake the display's read
    (stream "the first barrier starts elsewhere" (start)
      (dotimes (k 3) (frame (stage "COLOR_ATTACHMENT_OUTPUT") (stage "ALL_TRANSFER"))))
    (stream "one frame is safe either way" (start) (frame (stage "COLOR_ATTACHMENT_OUTPUT") (stage "ALL_TRANSFER")))))

;;; ---- the shader stages of a device -----------------------------------------------------------------------

;; GEOMETRY holds every shader before the rasterizer: the vertex stage alone names it where there is no other
(flet ((points (features)
         (fresh)
         (when features
           (vk/create-device *m* 0 (at VkDeviceCreateInfo :p-enabled-features
                                       (at VkPhysicalDeviceFeatures :geometry-shader 1)) 0 0))
         (list (vk-written *m* (stage "VERTEX_SHADER") (access "SHADER_WRITE"))
               (vk-written *m* (stage "PRE_RASTERIZATION_SHADERS") (access "SHADER_WRITE")))))
  (format t "vertex writes, pre-raster writes: ~{~X~^ ~}; with a geometry shader ~{~X~^ ~}~%" (points nil) (points t)))
(fresh)
(format t "colour output: from ~X to ~X; late tests: from ~X to ~X; all: ~X ~X~%"
        (vk-from *m* (stage "COLOR_ATTACHMENT_OUTPUT")) (vk-to *m* (stage "COLOR_ATTACHMENT_OUTPUT"))
        (vk-from *m* (stage "LATE_FRAGMENT_TESTS")) (vk-to *m* (stage "LATE_FRAGMENT_TESTS"))
        (vk-from *m* (stage "ALL_COMMANDS")) (vk-to *m* (stage "ALL_COMMANDS")))

;;; ---- each transfer ---------------------------------------------------------------------------------------

;; what it reads and writes, as places of queue 0: copy-read 100000, copy-write 200000
(defmacro transfer (form)
  `(progn (fresh) ,form
          (format t "~(~A~):" ',(first form))
          (dotimes (r 64)
            (let ((w (aref (vkm-writers *m*) r)) (rd (aref (vkm-readers *m*) r)))
              (unless (= 0 (logior w rd))
                (format t " ~A ~D~@[ read ~X~]~@[ written ~X~]" (if (< r 32) "buffer" "image") (mod r 32)
                        (and (/= rd 0) rd) (and (/= w 0) w)))))
          (format t "~[~:; layout ~:*~D~]~%" (logand (races) 8))))
(defmacro general () `(layout "GENERAL"))
(defun known () (dotimes (i 4) (setf (aref (vkm-layout *m*) (+ 32 i)) (general))))
(transfer (vk/cmd-copy-buffer *m* (buf 1) (buf 2) 1 0))
(transfer (vk/cmd-copy-buffer2 *m* (at VkCopyBufferInfo2 :src-buffer (buf 1) :dst-buffer (buf 2))))
(transfer (vk/cmd-copy-image *m* (img 1) (general) (img 2) (general) 1 0))
(transfer (vk/cmd-copy-image2 *m* (progn (known) (at VkCopyImageInfo2 :src-image (img 1) :dst-image (img 2)
                                                     :src-image-layout (general) :dst-image-layout (general)))))
(transfer (vk/cmd-copy-buffer-to-image *m* (buf 1) (img 2) (progn (known) (general)) 1 0))
(transfer (vk/cmd-copy-buffer-to-image2 *m* (at VkCopyBufferToImageInfo2 :src-buffer (buf 1) :dst-image (img 2))))
(transfer (vk/cmd-copy-image-to-buffer *m* (img 1) (progn (known) (general)) (buf 2) 1 0))
(transfer (vk/cmd-copy-image-to-buffer2 *m* (at VkCopyImageToBufferInfo2 :src-image (img 1) :dst-buffer (buf 2))))
(transfer (vk/cmd-blit-image *m* (img 1) (progn (known) (general)) (img 2) (general) 1 0 0))
(transfer (vk/cmd-blit-image2 *m* (at VkBlitImageInfo2 :src-image (img 1) :dst-image (img 2))))
(transfer (vk/cmd-resolve-image *m* (img 1) (progn (known) (general)) (img 2) (general) 1 0))
(transfer (vk/cmd-resolve-image2 *m* (at VkResolveImageInfo2 :src-image (img 1) :dst-image (img 2))))
(transfer (vk/cmd-fill-buffer *m* (buf 2) 0 64 0))
(transfer (vk/cmd-update-buffer *m* (buf 2) 0 64 0))
(transfer (vk/cmd-clear-color-image *m* (img 2) (progn (known) (general)) 0 1 0))
(transfer (vk/cmd-clear-depth-stencil-image *m* (img 2) (progn (known) (general)) 0 1 0))
(transfer (vk/cmd-copy-query-pool-results *m* 0 0 1 (buf 2) 0 8 0))
