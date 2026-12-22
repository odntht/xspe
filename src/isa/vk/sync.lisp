;;;; sync.lisp - what Vulkan's commands do to memory's order: the accesses of copies, barriers, events, submits.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The state is src/core/gfx/gpusync.lisp's: for each resource the last writers, the places that see them, the
;;;; readers since, the layout. Here are Vulkan's names for its places (a stage and an access), its resources
;;;; (handles) and its carriers (fences, events, semaphores), and the commands whose effect is on that state.
;;;;
;;;; The source is [VKSPEC], "Synchronization and Cache Control", unless a form names another chapter:
;;;;
;;;;   "Pipeline Stages"   a stage named as the source stands for the ones logically before it too, one named as
;;;;                       the destination for the ones after it. An access scope has the stages named alone
;;;;   "Access Types"      MEMORY_READ and MEMORY_WRITE are every access, SHADER_READ the sampled and storage
;;;;                       reads, SHADER_WRITE the storage writes
;;;;
;;;; A place of the state may stand for several stages: GEOMETRY for every shader before the rasterizer, COPY for
;;;; the copy, blit, resolve and clear stages. A scope names it only when it names all of them (the state then
;;;; calls a race what may be none, never the other way round). The shader stages a device was not made with do
;;;; not count: vkCreateDevice's features say which it has.
;;;;
;;;; What the state does not hold: the bytes themselves; ranges of a buffer, levels, layers and aspects of an
;;;; image; two resources bound to the same memory; the owning queue family (the model's device has one family);
;;;; whether memory is host coherent. A submit runs when it is called, so a wait for a value nothing has signalled
;;;; yet is refused, though a device would wait for it. What draws, dispatches and passes touch: access.lisp.

(in-package :isa.vk)

;;; ---- objects: a handle's number in the state -------------------------------------------------------

(defmacro vk-every-resource () #xFFFFFFFF)
(defmacro vk-no-carrier () 255)

(defmacro vk-refuse-handle (x name what low high)
  "command NAME was given handle X, which is no WHAT of the model's, LOW to HIGH"
  `(error "~A: ~X is no ~A of the model's: they are ~X to ~X" ,name ,x ,what ,low ,high))

(defun vk-buffer-resource (vk buffer name)
  "BUFFER's resource: 0 to 31. NAME, the command, refuses another handle"
  (declare (type vk-model vk) (type (unsigned-byte 64) buffer) (ignorable vk))
  (if (and (= (ash buffer -32) #xB0) (< (vk-handle-index buffer) 32))
      (vk-handle-index buffer)
      (vk-refuse-handle buffer name "buffer" (vk-tag-handle #xB0 0) (vk-tag-handle #xB0 31))))

(defun vk-image-resource (vk image name)
  "IMAGE's resource: 32 to 63, a swapchain's image 64 to 127"
  (declare (type vk-model vk) (type (unsigned-byte 64) image) (ignorable vk))
  (let ((tag (ash image -32)) (i (vk-handle-index image)))
    (cond ((and (= tag #x1A) (< i 32)) (+ 32 i))
          ((and (= tag #x51) (< i 64)) (+ 64 i))
          ((= tag #x51) (vk-refuse-handle image name "swapchain image" (vk-tag-handle #x51 0) (vk-tag-handle #x51 63)))
          (t (vk-refuse-handle image name "image" (vk-tag-handle #x1A 0) (vk-tag-handle #x1A 31))))))

(defun vk-queue-number (vk queue name)
  (declare (type vk-model vk) (type (unsigned-byte 64) queue) (ignorable vk))
  (if (and (= (ash queue -32) #x9E) (sync-queue-p (vk-handle-index queue)))
      (vk-handle-index queue)
      (vk-refuse-handle queue name "queue" (vk-tag-handle #x9E 0) (vk-tag-handle #x9E (- +sync-queues+ 1)))))

(defmacro define-vk-carrier (name what tag file count)
  "NAME, the index of an object WHAT of handle TAG that was created: COUNT were, each with a carrier in FILE"
  `(defun ,name (vk handle name)
     (declare (type vk-model vk) (type (unsigned-byte 64) handle))
     (let ((i (vk-handle-index handle)))
       (cond ((and (= (ash handle -32) ,tag) (< i 32) (sync-carrier-p (aref (,file vk) i))) i)
             ((= (,count vk) 0) (error "~A: ~X is no ~A of the model's: none was created" name handle ,what))
             (t (vk-refuse-handle handle name ,what (vk-tag-handle ,tag 0) (vk-tag-handle ,tag (- (,count vk) 1))))))))

(define-vk-carrier vk-event-index "event" #xE7 vkm-event-carrier vkm-event-count)
(define-vk-carrier vk-fence-index "fence" #xFE vkm-fence-carrier vkm-fence-count)
(define-vk-carrier vk-semaphore-index "semaphore" #x5E5 vkm-sem-carrier vkm-sem-count)

(defun vk-new-carrier (vk name)
  "a place of the state for a new fence, event or semaphore"
  (declare (type vk-model vk))
  (let ((k (vkm-carrier-count vk)))
    (unless (sync-carrier-p k)
      (error "~A: the state has room for ~D fences, events and semaphores together" name +sync-carriers+))
    (setf (vkm-carrier-count vk) (+ k 1))
    k))

;;; ---- scopes: stages and accesses as places ---------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vk-stage-bits (names)
    (reduce #'logior (mapcar (lambda (n) (vk-find-value (format nil "VK_PIPELINE_STAGE_2_~A_BIT" n))) names)
            :initial-value 0))
  (defun vk-access-bits (names)
    (reduce #'logior (mapcar (lambda (n) (vk-find-value (format nil "VK_ACCESS_2_~A_BIT" n))) names)
            :initial-value 0))

  (defparameter *vk-pre-raster-stages*
    '("VERTEX_SHADER" "TESSELLATION_CONTROL_SHADER" "TESSELLATION_EVALUATION_SHADER" "GEOMETRY_SHADER"))
  (defparameter *vk-pipelines*
    `(("DRAW_INDIRECT" "INDEX_INPUT" "VERTEX_ATTRIBUTE_INPUT" ,@*vk-pre-raster-stages* "EARLY_FRAGMENT_TESTS"
       "FRAGMENT_SHADER" "LATE_FRAGMENT_TESTS" "COLOR_ATTACHMENT_OUTPUT")
      ("DRAW_INDIRECT" "COMPUTE_SHADER")
      ("COPY") ("BLIT") ("RESOLVE") ("CLEAR"))
    "the stages of each pipeline in their logical order")
  (defparameter *vk-stage-groups*
    `(("ALL_COMMANDS" ,@(remove-duplicates (apply #'append *vk-pipelines*) :test #'string=))
      ("ALL_GRAPHICS" ,@(first *vk-pipelines*))
      ("PRE_RASTERIZATION_SHADERS" ,@*vk-pre-raster-stages*)
      ("VERTEX_INPUT" "INDEX_INPUT" "VERTEX_ATTRIBUTE_INPUT")
      ("ALL_TRANSFER" "COPY" "BLIT" "RESOLVE" "CLEAR"))
    "the stages that stand for others")
  (defparameter *vk-access-points*
    `((command-read "INDIRECT_COMMAND_READ" "DRAW_INDIRECT")
      (index-read "INDEX_READ" "INDEX_INPUT")
      (vertex-read "VERTEX_ATTRIBUTE_READ" "VERTEX_ATTRIBUTE_INPUT")
      ,@(loop for (stage . names) in `(("GEOMETRY" ,@*vk-pre-raster-stages*) ("FRAGMENT" "FRAGMENT_SHADER")
                                       ("COMPUTE" "COMPUTE_SHADER"))
              append (loop for (use access) in '(("CONSTANT" "UNIFORM_READ") ("SAMPLE" "SHADER_SAMPLED_READ")
                                                 ("READ" "SHADER_STORAGE_READ") ("WRITE" "SHADER_STORAGE_WRITE"))
                           collect (list* (intern (format nil "~A-~A" stage use) :core) access names)))
      (fragment-input "INPUT_ATTACHMENT_READ" "FRAGMENT_SHADER")
      (color-read "COLOR_ATTACHMENT_READ" "COLOR_ATTACHMENT_OUTPUT")
      (color-write "COLOR_ATTACHMENT_WRITE" "COLOR_ATTACHMENT_OUTPUT")
      ;; a load is at the early tests and a store at the late ones ("Render Pass", "Render Pass Load Operations",
      ;; "Render Pass Store Operations"): the one is the first access of a pass, the other its last
      (depth-read "DEPTH_STENCIL_ATTACHMENT_READ" (:first "EARLY_FRAGMENT_TESTS" :last "LATE_FRAGMENT_TESTS"))
      (depth-write "DEPTH_STENCIL_ATTACHMENT_WRITE" (:first "EARLY_FRAGMENT_TESTS" :last "LATE_FRAGMENT_TESTS"))
      (copy-read "TRANSFER_READ" "COPY" "BLIT" "RESOLVE")
      (copy-write "TRANSFER_WRITE" "COPY" "BLIT" "RESOLVE" "CLEAR"))
    "((point of ACCESS-POINT, its access, its stages) ...); (:first S :last S): as a destination, as a source")

  (defun vk-point-stages (stages side)
    (vk-stage-bits (if (consp (first stages)) (list (getf (first stages) side)) stages)))

  (defun vk-set-of (x tests)
    "the form ORing, for each (bits . value) of TESTS, VALUE where X has one of BITS"
    `(logior ,@(loop for (bits . value) in tests collect `(if (= (logand ,x ,bits) 0) 0 ,value)))))

(defun vk-stages (mask)
  "MASK with the stages its groups stand for"
  (declare (type (unsigned-byte 64) mask))
  (macrolet ((groups () (vk-set-of 'mask (loop for (g . names) in *vk-stage-groups*
                                               collect (cons (vk-stage-bits (list g)) (vk-stage-bits names))))))
    (logior mask (groups))))

(defun vk-stages-before (mask)
  "a source's stages: MASK's and those logically before them. BOTTOM_OF_PIPE is all of them"
  (declare (type (unsigned-byte 64) mask))
  (let ((s (vk-stages mask)))
    (declare (type (unsigned-byte 64) s))
    (macrolet ((before ()
                 (vk-set-of 's (append (loop for p in *vk-pipelines*
                                             append (loop for n in p for i from 1
                                                          collect (cons (vk-stage-bits (list n))
                                                                        (vk-stage-bits (subseq p 0 i)))))
                                       (list (cons (vk-stage-bits '("BOTTOM_OF_PIPE"))
                                                   (vk-stage-bits (rest (first *vk-stage-groups*)))))))))
      (logior s (before)))))

(defun vk-stages-after (mask)
  "a destination's stages: MASK's and those logically after them. TOP_OF_PIPE is all of them"
  (declare (type (unsigned-byte 64) mask))
  (let ((s (vk-stages mask)))
    (declare (type (unsigned-byte 64) s))
    (macrolet ((after ()
                 (vk-set-of 's (append (loop for p in *vk-pipelines*
                                             append (loop for (n . more) on p
                                                          collect (cons (vk-stage-bits (list n))
                                                                        (vk-stage-bits (cons n more)))))
                                       (list (cons (vk-stage-bits '("TOP_OF_PIPE"))
                                                   (vk-stage-bits (rest (first *vk-stage-groups*)))))))))
      (logior s (after)))))

(defun vk-accesses (mask)
  "MASK with the accesses its groups stand for"
  (declare (type (unsigned-byte 64) mask))
  (macrolet ((groups ()
               (flet ((all (end) (loop for (nil a) in *vk-access-points*
                                       when (search end a :start2 (- (length a) (length end))) collect a)))
                 (vk-set-of 'mask
                            (loop for (g . names) in `(("MEMORY_READ" "HOST_READ" ,@(all "READ"))
                                                       ("MEMORY_WRITE" "HOST_WRITE" ,@(all "WRITE"))
                                                       ("SHADER_READ" "SHADER_SAMPLED_READ" "SHADER_STORAGE_READ")
                                                       ("SHADER_WRITE" "SHADER_STORAGE_WRITE"))
                                  collect (cons (vk-access-bits (list g)) (vk-access-bits names)))))))
    (logior mask (groups))))

(defmacro define-vk-points (name side)
  "NAME, the points of one queue that STAGES and ACCESSES name as SIDE (:first, a destination; :last, a source)"
  `(defun ,name (vk stages accesses)
     (declare (type vk-model vk) (type (unsigned-byte 64) stages accesses))
     (let ((s (logior stages (vkm-absent-stages vk))))
       (declare (type (unsigned-byte 64) s))
       (logior ,@(loop for (point access . names) in *vk-access-points*
                       collect `(if (and (= (logandc2 ,(vk-point-stages names side) s) 0)
                                         (/= (logand accesses ,(vk-access-bits (list access))) 0))
                                    (sync-place 0 ,point) 0))
               ;; the queue's own work is named by a scope that has every stage
               (if (= (logandc2 ,(vk-stage-bits (rest (first *vk-stage-groups*))) s) 0) (sync-place 0 queue) 0)))))

(define-vk-points vk-source-points :last)
(define-vk-points vk-target-points :first)

(defmacro vk-any-access () #xFFFFFFFFFFFFFFFF)
(defmacro vk-on-queue (points queue) `(ash (logand ,points #xFFFFFF) (* 24 ,queue)))
(defmacro vk-host () `(logior (sync-host-read) (sync-host-write)))
(defmacro vk-has (mask &rest names) `(/= (logand ,mask (vk-value ,@names)) 0))

(defun vk-from (vk stages)
  "the first synchronization scope of a command of the executing queue, STAGES its source stages"
  (declare (type vk-model vk) (type (unsigned-byte 64) stages))
  (logior (vk-on-queue (vk-source-points vk (vk-stages-before stages) (vk-any-access)) (vkm-queue vk))
          (if (vk-has stages VK_PIPELINE_STAGE_2_HOST_BIT) (vk-host) 0)))

(defun vk-to (vk stages)
  "the second: the CPU comes after what the queue does only once it has waited for the queue, so a scope with the
   host stage goes to the place HOST"
  (declare (type vk-model vk) (type (unsigned-byte 64) stages))
  (vk-on-queue (logior (vk-target-points vk (vk-stages-after stages) (vk-any-access))
                       (if (vk-has stages VK_PIPELINE_STAGE_2_HOST_BIT) (sync-place 0 host) 0))
               (vkm-queue vk)))

(defun vk-written (vk stages accesses)
  "the first access scope: the writes made available"
  (declare (type vk-model vk) (type (unsigned-byte 64) stages accesses))
  (let ((a (vk-accesses accesses)))
    (declare (type (unsigned-byte 64) a))
    (logior (vk-on-queue (vk-source-points vk (vk-stages stages) a) (vkm-queue vk))
            (if (and (vk-has stages VK_PIPELINE_STAGE_2_HOST_BIT) (vk-has a VK_ACCESS_2_HOST_WRITE_BIT))
                (sync-host-write) 0))))

(defun vk-shown (vk stages accesses)
  "the second access scope: where they are visible ([VKSPEC], \"Memory Model\", \"Availability, Visibility, and
   Domain Operations\": to the host domain with a host access)"
  (declare (type vk-model vk) (type (unsigned-byte 64) stages accesses))
  (let ((a (vk-accesses accesses)))
    (declare (type (unsigned-byte 64) a))
    (vk-on-queue (logior (vk-target-points vk (vk-stages stages) a)
                         (if (and (vk-has stages VK_PIPELINE_STAGE_2_HOST_BIT)
                                  (vk-has a VK_ACCESS_2_HOST_READ_BIT VK_ACCESS_2_HOST_WRITE_BIT))
                             (sync-place 0 host) 0))
                 (vkm-queue vk))))

;;; ---- dependencies ----------------------------------------------------------------------------------

(defmacro vk-each-resource ((r) &body body) `(dotimes (,r (vk-resource-count)) ,@body))

(defmacro define-vk-order (name params doc &body body)
  "a function of the model over the state's registers"
  `(defun ,name (vk ,@params)
     ,doc
     (declare (type vk-model vk))
     (let ((cpu vk)) (declare (ignorable cpu)) (with-isa (vk) ,@body))
     nil))

(defmacro vk-noting ((r place &optional (set 255) (binding 255)) &body body)
  "BODY, which may raise a bit of R's RACED: the first alarm of the model is kept, with the command that runs"
  `(let* ((noted ,r) (before (reg raced noted)) (place ,place) (blind (logandc2 place (reg seen noted))))
     (declare (type (unsigned-byte 32) noted before) (type u128 place blind))
     ,@body
     (let ((bits (logandc2 (reg raced noted) before)))
       ;; of an access at several places, one that does not see the write
       (vk-note vk noted (if (and (/= (logand bits 3) 0) (/= blind 0)) blind place) ,set ,binding bits))))

(defun vk-note (vk r place set binding bits)
  (declare (type vk-model vk) (type (unsigned-byte 32) r set binding bits) (type u128 place))
  (when (and (/= bits 0) (= (vkm-alarm-bits vk) 0))
    (setf (vkm-alarm-bits vk) bits
          (vkm-alarm-op vk) (vkm-op vk)
          (vkm-alarm-resource vk) r
          (vkm-alarm-place vk) (if (= place 0) 255 (- (integer-length place) 1))
          (vkm-alarm-set vk) set
          (vkm-alarm-binding vk) binding))
  nil)

(defmacro vk-unknown-layout () #xFFFFFFFF)     ; an image's, after a render pass object

(define-vk-order vk-depend (half k r src dst src-access dst-access old new)
  "One memory dependency of the executing queue. It orders every resource by its stages; its accesses are resource
   R's (VK-EVERY-RESOURCE: all), whose layout becomes NEW when it is not OLD. HALF: 0 a barrier; 1 its first half,
   up to the event of carrier K; 2 its second, from there"
  (let ((from (if (= half 2) (sync-carrier k) (vk-from vk src)))
        (to (if (= half 1) (sync-carrier k) (vk-to vk dst)))
        (written (vk-written vk src src-access))
        (shown (if (= half 1) 0 (vk-shown vk dst dst-access)))
        (own (and (/= old new) (/= half 1))))
    (declare (type u128 from to written shown))
    (vk-each-resource (i)
      (cond ((and (= i r) own)
             ;; "Image Layout Transitions": the old layout is the current one, or UNDEFINED
             (vk-noting (i (sync-place (vkm-queue vk) queue))
               (unless (or (= old (vk-value VK_IMAGE_LAYOUT_UNDEFINED)) (= (sync-layout i) (vk-unknown-layout)))
                 (sync-expect-layout i old))
               (sync-transition i (vkm-queue vk) new from to written shown)))
            ((or (= i r) (= r (vk-every-resource))) (sync-join i from to written shown))
            (t (sync-join i from to 0 0))))))

(defmacro vk-barrier-parts (type b src dst &optional (old 0) (new 0) (resource '(vk-every-resource)))
  "VK-DEPEND of the barrier structure TYPE at B"
  `(vk-depend vk half k ,resource ,src ,dst (vk-read m ,type ,b :src-access-mask) (vk-read m ,type ,b :dst-access-mask)
              ,old ,new))

(define-vk-order vk-depend-each (half k src dst mc mb bc bb ic ib name)
  "the barriers of command NAME, which has one pair of stage masks, SRC and DST: MC memory barriers at MB, BC of
   buffers at BB, IC of images at IB. With none, the order alone"
  (let ((m (vkm-arena vk)))
    (vk-depend vk half k (vk-every-resource) src dst 0 0 0 0)
    (dotimes (i mc) (let ((b (vk-elt VkMemoryBarrier mb i))) (vk-barrier-parts VkMemoryBarrier b src dst)))
    (dotimes (i bc)
      (let ((b (vk-elt VkBufferMemoryBarrier bb i)))
        (vk-barrier-parts VkBufferMemoryBarrier b src dst 0 0
                          (vk-buffer-resource vk (vk-read m VkBufferMemoryBarrier b :buffer) name))))
    (dotimes (i ic)
      (let ((b (vk-elt VkImageMemoryBarrier ib i)))
        (vk-barrier-parts VkImageMemoryBarrier b src dst
                          (vk-read m VkImageMemoryBarrier b :old-layout) (vk-read m VkImageMemoryBarrier b :new-layout)
                          (vk-image-resource vk (vk-read m VkImageMemoryBarrier b :image) name))))))

(defmacro vk-each-barrier2 ((b type count pointer) &rest parts)
  `(dotimes (i (vk-read m VkDependencyInfo info ,count))
     (let ((,b (vk-elt ,type (vk-read m VkDependencyInfo info ,pointer) i)))
       (vk-barrier-parts ,type ,b (vk-read m ,type ,b :src-stage-mask) (vk-read m ,type ,b :dst-stage-mask) ,@parts))))

(define-vk-order vk-depend-info (half k info name)
  "the barriers of the VkDependencyInfo at INFO, each with stage masks of its own"
  (let ((m (vkm-arena vk)))
    (vk-each-barrier2 (b VkMemoryBarrier2 :memory-barrier-count :p-memory-barriers))
    (vk-each-barrier2 (b VkBufferMemoryBarrier2 :buffer-memory-barrier-count :p-buffer-memory-barriers)
                      0 0 (vk-buffer-resource vk (vk-read m VkBufferMemoryBarrier2 b :buffer) name))
    (vk-each-barrier2 (b VkImageMemoryBarrier2 :image-memory-barrier-count :p-image-memory-barriers)
                      (vk-read m VkImageMemoryBarrier2 b :old-layout) (vk-read m VkImageMemoryBarrier2 b :new-layout)
                      (vk-image-resource vk (vk-read m VkImageMemoryBarrier2 b :image) name))))

(definsn vk vkCmdPipelineBarrier (src-stage-mask dst-stage-mask dependency-flags
                                  mem-count mem-barriers buf-count buf-barriers img-count img-barriers)
  (:doc "\"Pipeline Barriers\": what the source stages did before it comes before the destination's after it")
  (:cost :other)
  (vk-at-execution
    (vk-depend-each vk 0 0 src-stage-mask dst-stage-mask mem-count mem-barriers buf-count buf-barriers
                    img-count img-barriers "vkCmdPipelineBarrier")))

(definsn vk vkCmdPipelineBarrier2 (dependency-info)
  (:doc "vkCmdPipelineBarrier, each barrier with stage masks of its own")
  (:cost :other)
  (vk-at-execution (vk-depend-info vk 0 0 dependency-info "vkCmdPipelineBarrier2")))

;;; ---- events ----------------------------------------------------------------------------------------

(define-vk-order vk-event-state (e on queue)
  "event E is set (by QUEUE, 255 the host) or reset, and then orders nothing any more"
  (vk-set-bit (vkm-event-signaled vk) e on)
  (setf (aref (vkm-event-queue vk) e) queue)
  (unless on (vk-each-resource (r) (sync-forget r (sync-carrier (aref (vkm-event-carrier vk) e))))))

(defun vk-event-waited (vk e name)
  "the carrier of event E, for a wait of the executing queue: it was set, by this queue or by the host"
  (declare (type vk-model vk) (type (unsigned-byte 32) e))
  (let ((q (aref (vkm-event-queue vk) e)))
    (unless (and (logbitp e (vkm-event-signaled vk)) (or (= q 255) (= q (vkm-queue vk))))
      (error "~A: event ~D is not set by queue ~D or by the host" name e (vkm-queue vk)))
    (aref (vkm-event-carrier vk) e)))

(definsn vk vkCmdSetEvent (event stage-mask)
  (:doc "\"Events\": set after what the stages did before it. It has no accesses: the wait names them")
  (:cost :other)
  (let ((e (vk-event event)))
    (vk-at-execution
      (vk-event-state vk e t (vkm-queue vk))
      (vk-depend vk 1 (aref (vkm-event-carrier vk) e) (vk-every-resource) stage-mask 0 0 0 0 0))))

(definsn vk vkCmdSetEvent2 (event dependency-info)
  (:doc "\"Events\": the first half of the barriers that the wait for it names again")
  (:cost :other)
  (let ((e (vk-event event)))
    (vk-at-execution
      (vk-event-state vk e t (vkm-queue vk))
      (vk-depend-info vk 1 (aref (vkm-event-carrier vk) e) dependency-info "vkCmdSetEvent2"))))

(definsn vk vkCmdResetEvent (event stage-mask)
  (:doc "\"Events\": unsignalled")
  (:cost :other)
  (let ((e (vk-event event))) (vk-at-execution (vk-event-state vk e nil (vkm-queue vk)))))

(definsn vk vkCmdResetEvent2 (event stage-mask)
  (:doc "\"Events\": unsignalled")
  (:cost :other)
  (let ((e (vk-event event))) (vk-at-execution (vk-event-state vk e nil (vkm-queue vk)))))

(definsn vk vkCmdWaitEvents (event-count events src-stage-mask dst-stage-mask
                             mem-count mem-barriers buf-count buf-barriers img-count img-barriers)
  (:doc "\"Events\": what came before the events were set comes before the destination stages, and the barriers'
   writes among it are seen there")
  (:cost :other)
  (vk-at-execution
    (dotimes (i event-count)
      (vk-depend-each vk 2 (vk-event-waited vk (vk-event (vk-in events i)) "vkCmdWaitEvents")
                      src-stage-mask dst-stage-mask mem-count mem-barriers buf-count buf-barriers
                      img-count img-barriers "vkCmdWaitEvents"))))

(definsn vk vkCmdWaitEvents2 (event-count events dependency-infos)
  (:doc "\"Events\": the second half of the barriers each event was set with")
  (:cost :other)
  (vk-at-execution
    (dotimes (i event-count)
      (vk-depend-info vk 2 (vk-event-waited vk (vk-event (vk-in events i)) "vkCmdWaitEvents2")
                      (vk-elt VkDependencyInfo dependency-infos i) "vkCmdWaitEvents2"))))

(definsn vk vkSetEvent (device event)
  (:doc "\"Events\": set by the host, after what the host did")
  (:cost :other)
  (let ((e (vk-event event)))
    (vk-event-state vk e t 255)
    (vk-each-resource (r) (sync-join r (vk-host) (sync-carrier (aref (vkm-event-carrier vk) e)) 0 0)))
  (vk-value VK_SUCCESS))

(definsn vk vkResetEvent (device event)
  (:doc "\"Events\": unsignalled by the host")
  (:cost :other)
  (vk-event-state vk (vk-event event) nil 255)
  (vk-value VK_SUCCESS))

;;; ---- semaphores and fences -------------------------------------------------------------------------

(define-vk-order vk-signal-carrier (k from)
  "\"Semaphore Signaling\", \"Fences\": K is signalled after what the executing queue did at FROM, with all its
   writes available. What it has made available to the CPU, K shows to the CPU that waits for it"
  (let ((q (vkm-queue vk)))
    (vk-each-resource (r)
      (sync-join r from (sync-carrier k) (sync-queue q) 0)
      (sync-join r (sync-place q host) (sync-carrier k) 0 (sync-carrier k)))))

(define-vk-order vk-wait-carrier (k to)
  "\"Semaphore Waiting\": what K was signalled after comes before the executing queue's TO, which sees it"
  (let ((q (vkm-queue vk)))
    (vk-each-resource (r)
      (sync-join r (sync-carrier k) (logior to (sync-place q host)) 0
                 (logior to (if (sync-seen-p r (sync-carrier k)) (sync-place q host) 0))))))

(define-vk-order vk-host-waited (k)
  "the CPU has waited for K: it comes after what K was signalled after, and sees what was made available to it"
  (vk-each-resource (r)
    (sync-join r (sync-carrier k) (vk-host) 0 (if (sync-seen-p r (sync-carrier k)) (vk-host) 0))))

(define-vk-order vk-queue-idle (q)
  "\"Wait Idle Operations\": the CPU has waited for all that queue Q did"
  (vk-each-resource (r)
    (sync-join r (sync-queue q) (vk-host) (sync-queue q) 0)
    (sync-join r (sync-place q host) (vk-host) 0 (vk-host))))

(define-vk-order vk-forget-carrier (k)
  "K is unsignalled"
  (vk-each-resource (r) (sync-forget r (sync-carrier k))))

(defmacro vk-timeline-p (vk s) `(logbitp ,s (vkm-sem-timeline ,vk)))

(defun vk-semaphore-value (vk s value)
  "semaphore S is signalled: a timeline to VALUE, which must be higher than its last, a binary one to 1"
  (declare (type vk-model vk) (type (unsigned-byte 32) s) (type (unsigned-byte 64) value))
  (let ((now (aref (vkm-sem-value vk) s)))
    (cond ((not (vk-timeline-p vk s)) (setf (aref (vkm-sem-value vk) s) 1))
          ((> value now) (setf (aref (vkm-sem-before vk) s) now
                               (aref (vkm-sem-value vk) s) value))
          (t (error "timeline semaphore ~D: signalled to ~D, at ~D already" s value now))))
  nil)

(defun vk-signal-semaphore (vk s value from)
  (declare (type vk-model vk) (type (unsigned-byte 32) s) (type (unsigned-byte 64) value) (type u128 from))
  (vk-semaphore-value vk s value)
  (vk-signal-carrier vk (aref (vkm-sem-carrier vk) s) from))

(defmacro vk-last-value-p (vk s value)
  "does VALUE wait for timeline S's last signal? An earlier one's order the carrier no longer has apart: waited
   for, it orders nothing here"
  `(> ,value (aref (vkm-sem-before ,vk) ,s)))

(defun vk-wait-semaphore (vk s value to name)
  "command NAME, of the executing queue, waits for S at TO; a binary one is unsignalled by that"
  (declare (type vk-model vk) (type (unsigned-byte 32) s) (type (unsigned-byte 64) value) (type u128 to))
  (let ((k (aref (vkm-sem-carrier vk) s)) (timeline (vk-timeline-p vk s)))
    (when (< (aref (vkm-sem-value vk) s) (if timeline value 1))
      (error "~A: semaphore ~D is at ~D, and nothing has signalled the ~D it waits for"
             name s (aref (vkm-sem-value vk) s) (if timeline value 1)))
    (when (or (not timeline) (vk-last-value-p vk s value)) (vk-wait-carrier vk k to))
    (unless timeline
      (setf (aref (vkm-sem-value vk) s) 0)
      (vk-forget-carrier vk k)))
  nil)

(defun vk-signal-fence (vk f from)
  (declare (type vk-model vk) (type (unsigned-byte 32) f) (type u128 from))
  (vk-set-bit (vkm-fence-signaled vk) f t)
  (vk-signal-carrier vk (aref (vkm-fence-carrier vk) f) from))

(defmacro vk-fence-signaled-p (vk f) `(logbitp ,f (vkm-fence-signaled ,vk)))

(definsn vk vkResetFences (device count fences)
  (:doc "\"Fences\": unsignalled")
  (:cost :other)
  (dotimes (i count)
    (let ((f (vk-fence (vk-in fences i))))
      (vk-set-bit (vkm-fence-signaled vk) f nil)
      (vk-forget-carrier vk (aref (vkm-fence-carrier vk) f))))
  (vk-value VK_SUCCESS))

(definsn vk vkGetFenceStatus (device fence)
  (:doc "\"Fences\": VK_SUCCESS is a wait that has ended")
  (:cost :other)
  (let ((f (vk-fence fence)))
    (if (vk-fence-signaled-p vk f)
        (progn (vk-host-waited vk (aref (vkm-fence-carrier vk) f)) (vk-value VK_SUCCESS))
        (vk-value VK_NOT_READY))))

(definsn vk vkWaitForFences (device count fences wait-all timeout)
  (:doc "\"Fences\": for all of them, or for one: which one it was the CPU does not know, unless COUNT is 1")
  (:cost :other)
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (dotimes (i count) (when (vk-fence-signaled-p vk (vk-fence (vk-in fences i))) (setq n (+ n 1))))
    (cond ((= n count)
           (dotimes (i count) (vk-host-waited vk (aref (vkm-fence-carrier vk) (vk-fence (vk-in fences i)))))
           (vk-value VK_SUCCESS))
          ((and (= wait-all 0) (> n 0)) (vk-value VK_SUCCESS))
          (t (vk-value VK_TIMEOUT)))))

(definsn vk vkSignalSemaphore (device signal-info)
  (:doc "\"Host Operations on Semaphores\": signalled after what the host did")
  (:cost :other)
  (let ((s (vk-semaphore (vk-in signal-info :semaphore))))
    (vk-semaphore-value vk s (vk-in signal-info :value))
    (vk-each-resource (r) (sync-join r (vk-host) (sync-carrier (aref (vkm-sem-carrier vk) s)) (sync-host-write) 0)))
  (vk-value VK_SUCCESS))

(definsn vk vkWaitSemaphores (device wait-info timeout)
  (:doc "\"Host Operations on Semaphores\": the CPU waits for all of them, or for one (vkWaitForFences)")
  (:cost :other)
  (let ((count (vk-in wait-info :semaphore-count)) (n 0))
    (declare (type (unsigned-byte 32) n))
    (macrolet ((sem (i)
                 `(vk-semaphore (vk-read vk-mem VkSemaphore (vk-elt VkSemaphore (vk-in wait-info :p-semaphores) ,i))))
               (target (i) `(vk-read vk-mem "uint64_t" (vk-elt "uint64_t" (vk-in wait-info :p-values) ,i))))
      (dotimes (i count) (when (>= (aref (vkm-sem-value vk) (sem i)) (target i)) (setq n (+ n 1))))
      (cond ((= n count)
             (dotimes (i count)
               (let ((s (sem i)))
                 (when (vk-last-value-p vk s (target i)) (vk-host-waited vk (aref (vkm-sem-carrier vk) s)))))
             (vk-value VK_SUCCESS))
            ((and (vk-has (vk-in wait-info :flags) VK_SEMAPHORE_WAIT_ANY_BIT) (> n 0)) (vk-value VK_SUCCESS))
            (t (vk-value VK_TIMEOUT))))))

;;; ---- submits ---------------------------------------------------------------------------------------

(define-vk-order vk-submit-host (name)
  "\"Host Write Ordering Guarantees\": what the CPU did before the submit comes before all the queue does from now
   on, and its writes are seen there"
  (when (vk-recording-p vk) (error "~A: command buffer ~D is still recorded" name (vkm-cb vk)))
  (let ((q (vkm-queue vk)))
    (vk-each-resource (r) (sync-join r (vk-host) (sync-queue q) (sync-host-write) (sync-queue q)))))

(defmacro vk-all-stages () `(vk-value VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT))
(defmacro vk-in-array (type pointer i &optional path)
  "member PATH of element I of the array of TYPE at POINTER"
  `(vk-read vk-mem ,type (vk-elt ,type ,pointer ,i) ,@(and path (list path))))

(definsn vk vkQueueSubmit (queue submit-count submits fence)
  (:doc "[VKSPEC], \"Command Buffers\", \"Command Buffer Submission\": for each batch its waits, each before the
   batch's stages of its mask, the commands of its command buffers, its signals; then the fence")
  (:cost :other)
  (setf (vkm-queue vk) (vk-queue queue))
  (vk-submit-host vk "vkQueueSubmit")
  (dotimes (i submit-count)
    (dotimes (k (vk-in submits i :wait-semaphore-count))
      (vk-wait-semaphore vk (vk-semaphore (vk-in-array VkSemaphore (vk-in submits i :p-wait-semaphores) k))
                         (vk-submit-value vk-mem (vk-elt VkSubmitInfo submits i) nil k)
                         (vk-to vk (vk-in-array VkPipelineStageFlags (vk-in submits i :p-wait-dst-stage-mask) k))
                         "vkQueueSubmit"))
    (dotimes (k (vk-in submits i :command-buffer-count))
      (vk-run-commands vk (vk-in-array VkCommandBuffer (vk-in submits i :p-command-buffers) k) "vkQueueSubmit"))
    (dotimes (k (vk-in submits i :signal-semaphore-count))
      (vk-signal-semaphore vk (vk-semaphore (vk-in-array VkSemaphore (vk-in submits i :p-signal-semaphores) k))
                           (vk-submit-value vk-mem (vk-elt VkSubmitInfo submits i) t k)
                           (sync-queue (vkm-queue vk)))))
  (unless (= fence 0) (vk-signal-fence vk (vk-fence fence) (sync-queue (vkm-queue vk))))
  (vk-value VK_SUCCESS))

(defun vk-submit-value (m submit signal k)
  "the value of the K-th wait or SIGNAL of the VkSubmitInfo at SUBMIT: VkTimelineSemaphoreSubmitInfo's, 1 without"
  (declare (type vk-arena m) (type (unsigned-byte 64) submit) (type (unsigned-byte 32) k))
  (let* ((x (vk-chain m submit VkTimelineSemaphoreSubmitInfo))
         (p (cond ((= x 0) 0)
                  (signal (vk-read m VkTimelineSemaphoreSubmitInfo x :p-signal-semaphore-values))
                  (t (vk-read m VkTimelineSemaphoreSubmitInfo x :p-wait-semaphore-values)))))
    (declare (type (unsigned-byte 64) x p))
    (if (= p 0) 1 (vk-read m "uint64_t" (vk-elt "uint64_t" p k)))))

(definsn vk vkQueueSubmit2 (queue submit-count submits fence)
  (:doc "vkQueueSubmit, where a signal has a stage mask too")
  (:cost :other)
  (setf (vkm-queue vk) (vk-queue queue))
  (vk-submit-host vk "vkQueueSubmit2")
  (dotimes (i submit-count)
    (dotimes (k (vk-in submits i :wait-semaphore-info-count))
      (let ((p (vk-in submits i :p-wait-semaphore-infos)))
        (vk-wait-semaphore vk (vk-semaphore (vk-in-array VkSemaphoreSubmitInfo p k :semaphore))
                           (vk-in-array VkSemaphoreSubmitInfo p k :value)
                           (vk-to vk (vk-in-array VkSemaphoreSubmitInfo p k :stage-mask)) "vkQueueSubmit2")))
    (dotimes (k (vk-in submits i :command-buffer-info-count))
      (vk-run-commands vk (vk-in-array VkCommandBufferSubmitInfo (vk-in submits i :p-command-buffer-infos) k
                                       :command-buffer)
                       "vkQueueSubmit2"))
    (dotimes (k (vk-in submits i :signal-semaphore-info-count))
      (let ((p (vk-in submits i :p-signal-semaphore-infos)))
        (vk-signal-semaphore vk (vk-semaphore (vk-in-array VkSemaphoreSubmitInfo p k :semaphore))
                             (vk-in-array VkSemaphoreSubmitInfo p k :value)
                             (vk-from vk (vk-in-array VkSemaphoreSubmitInfo p k :stage-mask))))))
  (unless (= fence 0) (vk-signal-fence vk (vk-fence fence) (sync-queue (vkm-queue vk))))
  (vk-value VK_SUCCESS))

(definsn vk vkQueueBindSparse (queue bind-count bind-infos fence)
  (:doc "[VKSPEC], \"Sparse Resources\": a batch's waits and signals. The memory it binds is not held")
  (:cost :other)
  (setf (vkm-queue vk) (vk-queue queue))
  (vk-submit-host vk "vkQueueBindSparse")
  (dotimes (i bind-count)
    (dotimes (k (vk-in bind-infos i :wait-semaphore-count))
      (vk-wait-semaphore vk (vk-semaphore (vk-in-array VkSemaphore (vk-in bind-infos i :p-wait-semaphores) k))
                         (vk-submit-value vk-mem (vk-elt VkBindSparseInfo bind-infos i) nil k)
                         (vk-to vk (vk-all-stages)) "vkQueueBindSparse"))
    (dotimes (k (vk-in bind-infos i :signal-semaphore-count))
      (vk-signal-semaphore vk (vk-semaphore (vk-in-array VkSemaphore (vk-in bind-infos i :p-signal-semaphores) k))
                           (vk-submit-value vk-mem (vk-elt VkBindSparseInfo bind-infos i) t k)
                           (sync-queue (vkm-queue vk)))))
  (unless (= fence 0) (vk-signal-fence vk (vk-fence fence) (sync-queue (vkm-queue vk))))
  (vk-value VK_SUCCESS))

(definsn vk vkCmdExecuteCommands (count command-buffers)
  (:doc "[VKSPEC], \"Command Buffers\", \"Secondary Command Buffer Execution\": their commands, in order")
  (:cost :other)
  (vk-at-execution
    (dotimes (i count) (vk-run-commands vk (vk-in command-buffers i) "vkCmdExecuteCommands"))))

(definsn vk vkQueueWaitIdle (queue)
  (:doc "\"Wait Idle Operations\"")
  (:cost :other)
  (vk-queue-idle vk (vk-queue queue))
  (vk-value VK_SUCCESS))

(definsn vk vkDeviceWaitIdle (device)
  (:doc "\"Wait Idle Operations\": of every queue")
  (:cost :other)
  (dotimes (q +sync-queues+) (vk-queue-idle vk q))
  (vk-value VK_SUCCESS))

;;; ---- the swapchain ---------------------------------------------------------------------------------

(defmacro vk-swapchain-resource (vk swapchain i name)
  "the resource of image I of SWAPCHAIN"
  `(vk-image-resource ,vk (vk-tag-handle #x51 (+ (* (vk-handle-index ,swapchain) 8) ,i)) ,name))

(define-vk-order vk-acquire (swapchain semaphore fence p-index name)
  "[VKSPEC], \"Window System Integration\", \"WSI Swapchain\": the next image, whose SEMAPHORE and FENCE are
   signalled after the display's last read of it. Until then the image must not be written"
  (let ((sc (vk-handle-index swapchain)) (m (vkm-arena vk)))
    (unless (and (= (ash swapchain -32) #x5C) (< sc 8))
      (vk-refuse-handle swapchain name "swapchain" (vk-tag-handle #x5C 0) (vk-tag-handle #x5C 7)))
    (let* ((i (aref (vkm-sc-next-image vk) sc)) (r (vk-swapchain-resource vk swapchain i name)))
      (declare (type (unsigned-byte 32) i r))
      (setf (aref (vkm-sc-next-image vk) sc) (mod (+ i 1) (max 1 (aref (vkm-sc-image-count vk) sc))))
      (vk-set m "uint32_t" p-index i)
      (unless (= semaphore 0)
        (let ((s (vk-semaphore-index vk semaphore name)))
          (vk-semaphore-value vk s 1)
          (sync-join r (sync-display) (sync-carrier (aref (vkm-sem-carrier vk) s)) 0 0)))
      (unless (= fence 0)
        (let ((f (vk-fence-index vk fence name)))
          (vk-set-bit (vkm-fence-signaled vk) f t)
          (sync-join r (sync-display) (sync-carrier (aref (vkm-fence-carrier vk) f)) 0 0))))))

(definsn vk vkAcquireNextImageKHR (device swapchain timeout semaphore fence p-image-index)
  (:doc "the swapchain's next image (VK-ACQUIRE)")
  (:cost :other)
  (vk-acquire vk swapchain semaphore fence p-image-index "vkAcquireNextImageKHR")
  (vk-value VK_SUCCESS))

(definsn vk vkAcquireNextImage2KHR (device acquire-info p-image-index)
  (:doc "the swapchain's next image (VK-ACQUIRE)")
  (:cost :other)
  (vk-acquire vk (vk-in acquire-info :swapchain) (vk-in acquire-info :semaphore) (vk-in acquire-info :fence)
              p-image-index "vkAcquireNextImage2KHR")
  (vk-value VK_SUCCESS))

(definsn vk vkQueuePresentKHR (queue present-info)
  (:doc "[VKSPEC], \"Window System Integration\", \"WSI Swapchain\": the display reads each image after the
   semaphores, and sees what was available. The image is in the layout PRESENT_SRC")
  (:cost :other)
  (setf (vkm-queue vk) (vk-queue queue))
  (dotimes (k (vk-in present-info :wait-semaphore-count))
    (vk-wait-semaphore vk (vk-semaphore (vk-in-array VkSemaphore (vk-in present-info :p-wait-semaphores) k)) 1
                       (sync-display) "vkQueuePresentKHR"))
  (let ((pid (vk-chain vk-mem present-info VkPresentIdKHR)) (res (vk-in present-info :p-results)))
    (dotimes (i (vk-in present-info :swapchain-count))
      (let* ((sc (vk-in-array VkSwapchainKHR (vk-in present-info :p-swapchains) i)) (idx (vk-handle-index sc))
             (r (vk-swapchain-resource vk sc (vk-in-array "uint32_t" (vk-in present-info :p-image-indices) i)
                                       "vkQueuePresentKHR"))
             (ids (if (= pid 0) 0 (vk-read vk-mem VkPresentIdKHR pid :p-present-ids)))
             (last (aref (vkm-sc-present-id vk) idx)))
        (declare (type (unsigned-byte 64) ids last))
        (vk-noting (r (sync-display))
          (sync-expect-layout r (vk-value VK_IMAGE_LAYOUT_PRESENT_SRC_KHR))
          (sync-read r (sync-display)))
        (setf (aref (vkm-sc-present-id vk) idx) (if (= ids 0) (+ last 1) (max last (vk-in-array "uint64_t" ids i))))
        (unless (= res 0) (vk-set vk-mem VkResult (vk-elt VkResult res i) (vk-value VK_SUCCESS))))))
  (vk-value VK_SUCCESS))

;;; ---- copies and clears outside a pass --------------------------------------------------------------
;;;
;;; [VKSPEC], "Copy Commands", "Clear Commands", "Queries": each is a transfer: reads and writes at the transfer
;;; stages. An image is in the layout the command names. The bytes are not held, nor how many there are.

(defmacro vk-transfer (from from-layout to to-layout)
  "a transfer reads resource FROM and writes TO (nil: none; a layout nil: no image)"
  `(vk-at-execution
     (let ((q (vkm-queue vk)) ,@(and from `((from ,from))) (to ,to))
       (declare (type (unsigned-byte 32) q ,@(and from '(from)) to))
       ;; the command orders its own read before its write
       ,@(and from `((vk-noting (from (sync-place q copy-read))
                       ,@(and from-layout `((sync-expect-layout from ,from-layout)))
                       (sync-read from (sync-place q copy-read) (if (= from to) (sync-place q copy-write) 0)))))
       (vk-noting (to (sync-place q copy-write))
         ,@(and to-layout `((sync-expect-layout to ,to-layout)))
         (sync-write to (sync-place q copy-write))))))

(defmacro define-vk-transfers (&rest rows)
  "((command params) from from-layout to to-layout), and the same command with its VkCopy...Info2, where the four
   are its members"
  `(progn
     ,@(loop for (name params from from-layout to to-layout) in rows
             collect `(definsn vk ,name ,params (:cost :draw) (vk-transfer ,from ,from-layout ,to ,to-layout)))))

(define-vk-transfers
  (vkCmdCopyBuffer (src dst count regions) (vk-buffer src) nil (vk-buffer dst) nil)
  (vkCmdCopyImage (src src-layout dst dst-layout count regions) (vk-image src) src-layout (vk-image dst) dst-layout)
  (vkCmdCopyBufferToImage (src dst dst-layout count regions) (vk-buffer src) nil (vk-image dst) dst-layout)
  (vkCmdCopyImageToBuffer (src src-layout dst count regions) (vk-image src) src-layout (vk-buffer dst) nil)
  (vkCmdBlitImage (src src-layout dst dst-layout count regions filter)
                  (vk-image src) src-layout (vk-image dst) dst-layout)
  (vkCmdResolveImage (src src-layout dst dst-layout count regions)
                     (vk-image src) src-layout (vk-image dst) dst-layout)
  (vkCmdCopyBuffer2 (info) (vk-buffer (vk-in info :src-buffer)) nil (vk-buffer (vk-in info :dst-buffer)) nil)
  (vkCmdCopyImage2 (info) (vk-image (vk-in info :src-image)) (vk-in info :src-image-layout)
                   (vk-image (vk-in info :dst-image)) (vk-in info :dst-image-layout))
  (vkCmdCopyBufferToImage2 (info) (vk-buffer (vk-in info :src-buffer)) nil
                           (vk-image (vk-in info :dst-image)) (vk-in info :dst-image-layout))
  (vkCmdCopyImageToBuffer2 (info) (vk-image (vk-in info :src-image)) (vk-in info :src-image-layout)
                           (vk-buffer (vk-in info :dst-buffer)) nil)
  (vkCmdBlitImage2 (info) (vk-image (vk-in info :src-image)) (vk-in info :src-image-layout)
                   (vk-image (vk-in info :dst-image)) (vk-in info :dst-image-layout))
  (vkCmdResolveImage2 (info) (vk-image (vk-in info :src-image)) (vk-in info :src-image-layout)
                      (vk-image (vk-in info :dst-image)) (vk-in info :dst-image-layout))
  ;; the data is in the command: read when it is recorded
  (vkCmdFillBuffer (dst offset size data) nil nil (vk-buffer dst) nil)
  (vkCmdUpdateBuffer (dst offset size data) nil nil (vk-buffer dst) nil)
  (vkCmdClearColorImage (image layout color count ranges) nil nil (vk-image image) layout)
  (vkCmdClearDepthStencilImage (image layout depth-stencil count ranges) nil nil (vk-image image) layout)
  ;; what the queries hold is no memory access: their availability orders it
  (vkCmdCopyQueryPoolResults (pool first count dst offset stride flags) nil nil (vk-buffer dst) nil))

;;; ---- a command buffer's program --------------------------------------------------------------------

(defmacro define-vk-dispatch ()
  "(VK-DISPATCH vk op at): the vkCmd* of opcode OP, its arguments from AT in the log"
  `(defun vk-dispatch (vk op at)
     (declare (type vk-model vk) (type (unsigned-byte 16) op) (type (unsigned-byte 32) at))
     (let ((a (vkm-log-arg vk)))
       (case op
         ,@(loop for c in (reverse *vk-command-list*)
                 when (and (vkc-insn c) (vk-recorded-p c))
                   collect `(,(vk-opcode c)
                             (,(insn-fn (vkc-insn c)) vk
                              ,@(loop for p in (vk-semantic-params c) for i from 0
                                      collect (vk-bits-arg p `(aref a (+ at ,i)))))))
         (t (error "no vkCmd* has the opcode ~D" op))))
     nil))

(define-vk-dispatch)

(defun vk-run-commands (vk handle name)
  "command NAME has the executing queue run command buffer HANDLE's log"
  (declare (type vk-model vk) (type (unsigned-byte 64) handle))
  (let ((cb (vk-handle-index handle)))
    (unless (and (= (ash handle -32) #xCB) (< cb (vk-cb-capacity)))
      (vk-refuse-handle handle name "command buffer" (vk-tag-handle #xCB 0)
                        (vk-tag-handle #xCB (- (vk-cb-capacity) 1))))
    (dotimes (i (aref (vkm-log-count vk) cb))
      (let ((at (+ (* cb (vk-log-capacity)) i)))
        (declare (type (unsigned-byte 32) at))
        (vk-dispatch vk (aref (vkm-log-op vk) at) (* at (vk-log-args))))))
  nil)
