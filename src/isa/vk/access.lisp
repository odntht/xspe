;;;; access.lisp - what Vulkan's draws, dispatches and passes read and write, on the queues' state (sync.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A draw touches what the state names when it is executed: the vertex buffers its attributes read, the index and
;;;; indirect buffers, the descriptors of the bound sets, the targets of the pass. The source is [VKSPEC]:
;;;; "Pipeline Stages" and "Access Types" for the place of each, "Render Pass Load Operations" and "Render Pass
;;;; Store Operations" for a pass's own, "Drawing Commands", "Dispatching Commands".
;;;;
;;;; What a command touches is not always known: a set that shaders index as they like (bindless), a descriptor
;;;; buffer, a buffer whose address was asked for, a render pass object, a view made of an image the model does not
;;;; have, a storage descriptor (it may be written). Such an access is stated as a possible one (VK-MAY). The
;;;; model's UNKNOWNS says how it counts, so a stream has three answers:
;;;;
;;;;   1 (the default)   for every resource it may be
;;;;   0                 for none
;;;;
;;;;   a race with 0: a race. A race with 1 alone: not known. None with 1: no race
;;;;
;;;; A pipeline's shaders are only an identity here, so a draw is taken to use every binding its layouts declare for
;;;; a stage. The first alarm is kept (VK-ALARM): the command, the resource, the place, and the set and binding
;;;; that named it. A reader can so tell a binding the shader never reads from a race.

(in-package :isa.vk)

;;; ---- one access --------------------------------------------------------------------------------------

(defmacro vk-none () 255)                        ; no resource known, no set, no binding

(define-vk-order vk-touch (r place write own set binding)
  "an access of resource R at PLACE, one place or several; OWN as SYNC-READ's; SET and BINDING name it in an alarm"
  (vk-noting (r place set binding)
    (if (= write 1) (sync-write r place own) (sync-read r place own))))

(defmacro vk-may (&body body) "what a command does perhaps" `(when (= (vkm-unknowns vk) 1) ,@body))

(defmacro vk-stage-places (q stages &rest uses)
  "the points GEOMETRY-, FRAGMENT- and COMPUTE- each of USES of queue Q, for the shader STAGES"
  `(logior
     ,@(loop for (prefix . bits) in '(("GEOMETRY" . #x0F) ("FRAGMENT" . #x10) ("COMPUTE" . #x20))
             collect `(if (= (logand ,stages ,bits) 0) 0
                          (logior ,@(loop for use in uses
                                          collect `(sync-place ,q ,(intern (format nil "~A-~A" prefix use) :core))))))))

(define-vk-order vk-reads-and-may-write (r reads writes set binding)
  "one command reads R at READS and perhaps writes it at WRITES, after its own reads. Its accesses are one at several
   places: between them the shaders keep the order, not the queue"
  (if (= (vkm-unknowns vk) 1)
      (progn (vk-touch vk r reads 0 writes set binding)
             (vk-touch vk r writes 1 0 set binding))
      (vk-touch vk r reads 0 0 set binding)))

(define-vk-order vk-shaders-may (q stages set binding)
  "shaders of STAGES may read and write anything"
  (unless (= stages 0)
    (vk-may
      (vk-each-resource (r)
        (vk-reads-and-may-write vk r (vk-stage-places q stages constant sample read) (vk-stage-places q stages write)
                                set binding)))))

;;; ---- descriptors --------------------------------------------------------------------------------------

(defun vk-view-number (view)
  "the resource of an image view of the model's (vkCreateImageView), VK-NONE without one"
  (declare (type (unsigned-byte 64) view))
  (let ((r (ash view -48))) (if (and (= (logand (ash view -32) #xFF) #x1E) (> r 0)) (- r 1) (vk-none))))

(defun vk-buffer-number (buffer)
  (declare (type (unsigned-byte 64) buffer))
  (if (and (= (ash buffer -32) #xB0) (< (vk-handle-index buffer) 32)) (vk-handle-index buffer) (vk-none)))

(defmacro vk-type-in (type &rest names) `(or ,@(mapcar (lambda (n) `(= ,type (gfx-code descriptor-type ,n))) names)))

(define-vk-order vk-descriptor-used (q stages type object layout set binding)
  "a shader of STAGES uses the descriptor of TYPE for OBJECT, an image view or a buffer"
  (let ((r (cond ((vk-type-in type sampler) (vk-none))
                 ((vk-type-in type uniform-buffer storage-buffer uniform-buffer-dynamic storage-buffer-dynamic)
                  (vk-buffer-number object))
                 (t (vk-view-number object)))))
    (declare (type (unsigned-byte 32) r))
    (cond ((or (vk-type-in type sampler) (= stages 0)) nil)
          ((= r (vk-none)) (vk-shaders-may vk q stages set binding))
          ((vk-type-in type uniform-buffer uniform-buffer-dynamic) 
           (vk-touch vk r (vk-stage-places q stages constant) 0 0 set binding))
          ((vk-type-in type storage-buffer storage-buffer-dynamic)
           (vk-reads-and-may-write vk r (vk-stage-places q stages read) (vk-stage-places q stages write) set binding))
          (t (vk-expect vk r layout set binding)
             (cond ((vk-type-in type storage-image)
                    (vk-reads-and-may-write vk r (vk-stage-places q stages read) (vk-stage-places q stages write)
                                            set binding))
                   ((vk-type-in type input-attachment)
                    (vk-touch vk r (sync-place q fragment-input) 0 0 set binding))
                   (t (vk-touch vk r (vk-stage-places q stages sample) 0 0 set binding)))))))

(define-vk-order vk-expect (r layout set binding)
  "a command names LAYOUT as image R's. After a render pass object it is not known"
  (if (= (sync-layout r) (vk-unknown-layout))
      (vk-may (vk-noting (r 0 set binding) (sync-expect-layout r layout)))
      (vk-noting (r 0 set binding) (sync-expect-layout r layout))))

(define-vk-order vk-shaders-use (q point stages)
  "a draw's (POINT 0) or a dispatch's (1) shaders, of STAGES, use the descriptors of the sets bound there"
  (dotimes (set 8)
    (let* ((at (+ (* 8 point) set)) (s (aref (vkm-bound-set vk) at)) (layout (aref (vkm-bound-layout vk) at)))
      (declare (type (unsigned-byte 32) at s layout))
      (cond ((= s 0) nil)
            ((= s (vk-bound-unknown)) (vk-shaders-may vk q stages set (vk-none)))
            (t (when (and (/= layout 0) (/= (aref (vkm-dsl-bindless vk) (- layout 1)) 0))
                 (vk-shaders-may vk q stages set (vk-none)))
               (dotimes (b 21)
                 ;; set 0 of the draws is in the graphics state, pushed or bound (gfx DESCRIPTOR)
                 (let* ((pushed (and (= point 0) (= set 0))) (e (+ (* (- s 1) 21) b)) (gfx (vkm-gfx vk))
                        (type (if pushed (if (= (gs descriptor b bound) 0) 0 (+ 1 (gs descriptor b type)))
                                  (aref (vkm-set-type vk) e)))
                        (object (if pushed (gs descriptor b view) (aref (vkm-set-view vk) e)))
                        (image (if pushed (gs descriptor b layout) (aref (vkm-set-layout vk) e)))
                        (at (if (= layout 0) stages
                                (logand stages (aref (vkm-dsl-stages vk) (+ (* (- layout 1) 21) b))))))
                   (declare (type (unsigned-byte 32) e type image at) (type (unsigned-byte 64) object))
                   (unless (= type 0)
                     (if (= layout 0)          ; which stages use it is not known
                         (vk-may (vk-descriptor-used vk q at (- type 1) object image set b))
                         (vk-descriptor-used vk q at (- type 1) object image set b)))))))))
  ;; a buffer whose address a shader may have been given
  (vk-may
    (dotimes (r 32)
      (when (logbitp r (vkm-buf-address vk))
        (vk-reads-and-may-write vk r (vk-stage-places q stages read) (vk-stage-places q stages write)
                                (vk-none) (vk-none))))))

(define-vk-order vk-buffer-read (q object place)
  "a fixed-function read of buffer OBJECT at PLACE: vertices, indices, the arguments of an indirect command"
  (let ((r (vk-buffer-number object)))
    (cond ((/= r (vk-none)) (vk-touch vk r place 0 0 (vk-none) (vk-none)))
          ((/= object 0) (vk-may (dotimes (r 32) (vk-touch vk r place 0 0 (vk-none) (vk-none))))))))

;;; ---- targets --------------------------------------------------------------------------------------------
;;;
;;; Attachment 0 to 7 is a colour one, 8 the depth, 9 the stencil: in an alarm, the binding of the set PASS. The
;;; accesses to a target keep the order of the primitives ("Drawing Commands", "Primitive Order") within a pass. The
;;; next pass's come after them by a synchronisation alone, though it has the same targets ("Render Pass").

(defmacro vk-pass-set () 254)
(defmacro vk-target-own (q)
  "the places of a target's accesses, a colour one's or a depth's (its resolve is at the colour stage)"
  `(logior (sync-place ,q color-read) (sync-place ,q color-write) (sync-place ,q depth-read)
           (sync-place ,q depth-write)))

(define-vk-order vk-target (q i view reads writes last)
  "attachment I, the image view VIEW, is read, written, or both. LAST: with it the pass's order ends"
  (let* ((depth (>= i 8)) (r (vk-view-number view))
         (rd (if depth (sync-place q depth-read) (sync-place q color-read)))
         (wr (if depth (sync-place q depth-write) (sync-place q color-write))))
    (declare (type u128 rd wr))
    (flet ((touch (r)
             (when (= reads 1) (vk-touch vk r rd 0 (vk-target-own q) (vk-pass-set) i))
             (when (= writes 1)
               (vk-set-bit (vkm-att-written vk) i t)
               (vk-touch vk r wr 1 (if (= last 1) 0 (vk-target-own q)) (vk-pass-set) i))))
      (cond ((/= r (vk-none)) (touch r))
            ((/= view 0) (vk-may (loop for r from 32 below 128 do (touch r))))))))

(defun vk-attachment-view (vk i)
  (declare (type vk-model vk) (type (unsigned-byte 32) i))
  (let ((gfx (vkm-gfx vk)))
    (cond ((< i 8) (gs attachment i view))
          ((= i 8) (gs depth-attachment view))
          (t (gs depth-attachment stencil-view)))))

(define-vk-order vk-attachment-begins (i info)
  "attachment I of vkCmdBeginRendering at INFO (0: none): the layout it names, its load, and what its end will do"
  (let ((m (vkm-arena vk)) (q (vkm-queue vk)) (view 0))
    (setf (aref (vkm-att-store vk) i) (vk-value VK_ATTACHMENT_STORE_OP_NONE)
          (aref (vkm-att-resolve vk) i) 0)
    (vk-set-bit (vkm-att-written vk) i nil)
    (unless (= info 0) (setq view (vk-read m VkRenderingAttachmentInfo info :image-view)))
    (unless (= view 0)
      (let ((r (vk-view-number view)) (load (vk-read m VkRenderingAttachmentInfo info :load-op)))
        (setf (aref (vkm-att-store vk) i) (vk-read m VkRenderingAttachmentInfo info :store-op))
        (unless (= (vk-read m VkRenderingAttachmentInfo info :resolve-mode) 0)
          (setf (aref (vkm-att-resolve vk) i) (vk-read m VkRenderingAttachmentInfo info :resolve-image-view)))
        (unless (= r (vk-none))
          (vk-expect vk r (vk-read m VkRenderingAttachmentInfo info :image-layout) (vk-pass-set) i))
        ;; a clear writes; so may one that does not care
        (unless (vk-has (vkm-pass-flags vk) VK_RENDERING_RESUMING_BIT)
          (if (= load (vk-value VK_ATTACHMENT_LOAD_OP_LOAD))
              (vk-target vk q i view 1 0 0)
              (vk-target vk q i view 0 1 0)))))))

(define-vk-order vk-pass-ends ()
  "the pass's resolves, which read at the colour stage, depth too, then the stores of its attachments"
  (let ((q (vkm-queue vk)))
    (unless (vk-has (vkm-pass-flags vk) VK_RENDERING_SUSPENDING_BIT)
      (dotimes (i 10)
        (let* ((view (vk-attachment-view vk i)) (r (vk-view-number view)) (to (aref (vkm-att-resolve vk) i)))
          (declare (type (unsigned-byte 64) view to) (type (unsigned-byte 32) r))
          (unless (or (= to 0) (= r (vk-none)))
            (vk-touch vk r (sync-place q color-read) 0 (vk-target-own q) (vk-pass-set) i))
          ;; stored or not, what the pass wrote is written; what it only read has no store with NONE
          (cond ((= view 0) nil)
                ((or (/= (aref (vkm-att-store vk) i) (vk-value VK_ATTACHMENT_STORE_OP_NONE))
                     (logbitp i (vkm-att-written vk)))
                 (vk-target vk q i view 0 1 1))
                ((/= r (vk-none)) (sync-order-ends r)))
          (unless (= to 0) (vk-target vk q (logand i 7) to 0 1 1)))))))

(define-vk-order vk-pass-object ()
  "[VKSPEC], \"Render Pass\": a render pass object's attachments, their layouts and its dependencies are not held:
   it may touch every image, and leave one that can be a target in another layout"
  (let ((q (vkm-queue vk)))
    (vk-may (dotimes (i 9) (when (or (= i 0) (= i 8)) (loop for r from 32 below 128 do
              (vk-target vk q i (logior (ash (+ r 1) 48) #x1E00000000) 1 1 1)))))
    (dotimes (i 32)
      (when (vk-has (aref (vkm-img-usage vk) i) VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT
                    VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT)
        (setf (sync-layout (+ 32 i)) (vk-unknown-layout))))))

;;; ---- draws and dispatches -----------------------------------------------------------------------------------

(define-vk-order vk-draws (indexed arguments counts)
  "what a draw touches; ARGUMENTS and COUNTS: the buffers an indirect one reads, 0 without"
  (let ((q (vkm-queue vk)) (gfx (vkm-gfx vk)) (bindings 0))
    (declare (type (unsigned-byte 32) bindings))
    (vk-buffer-read vk q arguments (sync-place q command-read))
    (vk-buffer-read vk q counts (sync-place q command-read))
    (when (= indexed 1) (vk-buffer-read vk q (gs index buffer) (sync-place q index-read)))
    (dotimes (l 32)
      (when (= (gs vertex-attribute l enable) 1)
        (setq bindings (logior bindings (ash 1 (gs vertex-attribute l binding))))))
    (dotimes (b 16)
      (when (logbitp b bindings) (vk-buffer-read vk q (gs vertex-buffer b buffer) (sync-place q vertex-read))))
    (vk-shaders-use vk q 0 #x1F)
    (when (and (= (gs pass active) 1) (= (gs raster discard) 0))
      (dotimes (i 8)
        (let ((view (gs attachment i view)))
          (unless (or (= view 0) (= (gs blend i write-mask) 0) (= (gs blend i write-enable) 0))
            (vk-target vk q i view (gs blend i enable) 1 0))
          ;; in the layout GENERAL a draw may read it where it writes it
          (unless (or (= view 0) (= (gs attachment i read) 0) (= (vk-view-number view) (vk-none)))
            (vk-may (vk-touch vk (vk-view-number view) (sync-place q fragment-input) 0 0 (vk-pass-set) i)))))
      (when (= (gs depth test) 1) (vk-target vk q 8 (gs depth-attachment view) 1 (gs depth write) 0))
      (when (= (gs stencil test) 1) (vk-target vk q 9 (gs depth-attachment stencil-view) 1 1 0)))))

(define-vk-order vk-dispatches (arguments)
  "what a dispatch touches; ARGUMENTS: the buffer an indirect one reads, 0 without"
  (let ((q (vkm-queue vk)))
    (vk-buffer-read vk q arguments (sync-place q command-read))
    (vk-shaders-use vk q 1 #x20)))

(define-vk-order vk-clears-attachment (i aspects)
  "vkCmdClearAttachments writes colour attachment I, or the depth and the stencil"
  (let ((q (vkm-queue vk)))
    (when (logbitp 0 aspects) (vk-target vk q i (vk-attachment-view vk i) 0 1 0))
    (when (logbitp 1 aspects) (vk-target vk q 8 (vk-attachment-view vk 8) 0 1 0))
    (when (logbitp 2 aspects) (vk-target vk q 9 (vk-attachment-view vk 9) 0 1 0))))

;;; ---- the alarm ------------------------------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vk-resource-text (r)
    (cond ((< r 32) (format nil "buffer ~D" r)) ((< r 64) (format nil "image ~D" (- r 32)))
          ((< r 128) (format nil "image ~D of swapchain ~D" (mod r 8) (floor (- r 64) 8)))
          (t (format nil "query pool ~D" (- r 128)))))

  (defun vk-alarm (vk)
    "the first alarm of model VK as text, or nil: the command, what it touches and through what, what was missing"
    (let ((bits (vkm-alarm-bits vk)) (p (vkm-alarm-place vk)) (set (vkm-alarm-set vk)) (b (vkm-alarm-binding vk)))
      (unless (= bits 0)
        (format nil "~A: ~A~A~A~{ ~A~^,~}"
                (vkc-name (find (vkm-alarm-op vk) *vk-command-list* :key #'vk-opcode))
                (vk-resource-text (vkm-alarm-resource vk))
                (if (< p 96)
                    (format nil " at queue ~D's ~(~A~)" (floor p 24) (nth (mod p 24) (gfx-enum-names 'access-point)))
                    "")
                (cond ((= set 255) "") ((= set 254) (format nil ", attachment ~D," b))
                      ((= b 255) (format nil ", any binding of set ~D," set))
                      (t (format nil ", set ~D binding ~D," set b)))
                (loop for (bit text) in '((8 "is in another layout") (1 "does not see the last write")
                                          (2 "does not see the last write") (4 "is not ordered after a read"))
                      when (/= (logand bits bit) 0) collect text))))))
