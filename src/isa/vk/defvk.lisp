;;;; defvk.lisp - Vulkan as an ISA: its DEFISA, the reference model, canonical enumerations.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A Vulkan command is an instruction; its operands are its parameters and
;;;; the structs they point to. The DEFINSN of a command gives its effects on
;;;; the abstract graphics state (src/core/gfx/gfx.lisp) and on the state of
;;;; the queues (src/core/gfx/gpusync.lisp):
;;;;
;;;;   (definsn vk vkCmdSetViewport (first count viewports)
;;;;     (dotimes (i count)
;;;;       (let ((v (+ first i)))
;;;;         (setf (gs viewport v x) (vk-in viewports i :x)
;;;;               ...))))
;;;;
;;;; * The parameters name the command's parameters in order, without the
;;;;   VkCommandBuffer of a vkCmd* (the model's CB stands for it). The definer
;;;;   checks the count against the registry, and derives the encoding: the
;;;;   command's place in the registry, then a field a parameter.
;;;; * A scalar parameter is its value: uint32_t, VkBool32, enums and 32-bit
;;;;   flags u32; int32_t s32; VkDeviceSize, 64-bit flags and handles u64;
;;;;   float single-float. A pointer (or C array) parameter is a host
;;;;   address (arena.lisp).
;;;; * (vk-in p i :path) reads member PATH of element I of what pointer
;;;;   parameter P points to, with P's registry type; (vk-in p :path) is
;;;;   element 0; (vk-in p i) an element of a scalar array. (vk-out p i v)
;;;;   writes an element (an output handle).
;;;; * (vk->gfx kind x) turns a Vulkan enumerant into the canonical code;
;;;;   (vk-bool x) a VkBool32 into a u1.
;;;; * Options before the body: (:doc "..."), (:cost class) (cost.lisp),
;;;;   (:inputs "vkCommand" ...): the commands that make the objects its
;;;;   parameters name, which a plan that takes it makes first (cost.lisp:
;;;;   vkCmdBindDescriptorSets binds a set that vkAllocateDescriptorSets
;;;;   and vkUpdateDescriptorSets made).
;;;;
;;;; The body is static Lisp. The ISA's registry holds it unexpanded
;;;; (VK-SEM-BODY) for the matcher, and the fields it assigns (VK-WRITES); and
;;;; (VK/NAME vk args...) applies the command to the reference model VK: the
;;;; state GFX of the command buffer being recorded, the arena the pointers
;;;; point into, the objects created so far, and the queues.
;;;;
;;;; A vkCmd* has two moments ([VKSPEC], "Implicit Synchronization
;;;; Guarantees"): it is recorded in a command buffer on the host, and the
;;;; queue the buffer is submitted to executes it.
;;;;
;;;;   recorded   changes the recorder's state, what the next commands find:
;;;;              GFX, the bound pipeline and descriptors, push constants
;;;;   executed   changes the queue's: accesses, orders, layouts, events, and
;;;;              all that a body puts in (VK-AT-EXECUTION ...). It runs on the
;;;;              queue QUEUE
;;;;
;;;; Between vkBeginCommandBuffer and vkEndCommandBuffer a vkCmd* goes into the
;;;; log of command buffer CB, the program that a submit runs between its waits
;;;; and its signals. So what a queue does comes in the queue's order, though
;;;; the calls came in another. The structs a logged command points to must
;;;; keep their contents until then. Outside the two, a vkCmd* is executed at
;;;; once, on queue QUEUE: a stream with no submit.
;;;;
;;;; DEFVK is DEFINSN for the commands that are not written as one yet.

(in-package :isa.vk)

(defmacro vk-pipeline-capacity () 16)

(defmacro vk-resource-count () 144)     ; 32 buffers, 32 images, 8 swapchains of 8 images, 16 query pools
(defmacro vk-cb-capacity () 8)
(defmacro vk-log-capacity () 256)       ; the commands of a command buffer
(defmacro vk-log-args () 10)            ; the most parameters a vkCmd* has, less the command buffer
(defmacro vk-bound-unknown () 255)      ; of BOUND-SET
(defmacro vk-word-bits () 512)          ; of an encoding: the opcode and the widest parameters

(defmacro define-vk-model (&rest slots)
  "the model: SLOTS, and the registers of the queues' state"
  `(progn (defstruct (vk-model (:conc-name vkm-)) ,@slots ,@(sync-slot-specs))
          (defregs vk-model ,@(sync-reg-specs "VKM-"))))

(define-vk-model
  (gfx (make-gfx) :type gfx)
  (arena (make-vk-arena) :type vk-arena)
  ;; pipeline handle h (1-based) is element h-1: its baked state and the
  ;; dynamic states it leaves to commands (bits, see VK-DYNAMIC-BIT)
  (pipes (let ((v (make-array (vk-pipeline-capacity))))
           (dotimes (i (vk-pipeline-capacity) v) (setf (aref v i) (make-gfx))))
   :type (simple-array gfx (16)))
  (pipe-dynamic (make-array (vk-pipeline-capacity) :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (16)))
  (pipe-count 0 :type (unsigned-byte 8))
  ;; descriptor set s (handle (VK-SET-HANDLE s)) holds, for binding b at element s * 21 + b, what
  ;; vkUpdateDescriptorSets wrote there: the descriptor's type + 1 (0: nothing), view, sampler, layout
  (set-type (make-array (* 16 21) :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (336)))
  (set-view (make-array (* 16 21) :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (336)))
  (set-sampler (make-array (* 16 21) :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (336)))
  (set-layout (make-array (* 16 21) :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (336)))
  (set-count 0 :type (unsigned-byte 8))
  (set-layout-of (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)      ; its layout + 1
   :type (simple-array (unsigned-byte 8) (16)))
  ;; the set + 1 and its layout + 1 at slot s of bind point p (0 graphics, 1 compute), element 8 p + s; 255: a set
  ;; whose descriptors the model does not hold
  (bound-set (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (16)))
  (bound-layout (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (16)))
  ;; monotonic handle counter and live object count for general lifecycle tracking
  (next-handle 1 :type (unsigned-byte 32))
  (live-count 0 :type (unsigned-byte 32))
  ;; compute pipelines (16 slots, tagged #xC900000000)
  (compute-pipe-module (make-array 16 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (16)))
  (compute-pipe-count 0 :type (unsigned-byte 8))
  (cmd-compute-pipeline 0 :type (unsigned-byte 64))
  ;; buffers (32 slots, tagged #xB000000000)
  (buf-size (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (buf-usage (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (buf-mem (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (buf-mem-off (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (buf-bda (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (buf-alive 0 :type (unsigned-byte 32))
  (buf-count 0 :type (unsigned-byte 8))
  ;; images (32 slots, tagged #x1A00000000)
  (img-format (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (img-width (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (img-height (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (img-depth (make-array 32 :element-type '(unsigned-byte 32) :initial-element 1)
   :type (simple-array (unsigned-byte 32) (32)))
  (img-mips (make-array 32 :element-type '(unsigned-byte 32) :initial-element 1)
   :type (simple-array (unsigned-byte 32) (32)))
  (img-layers (make-array 32 :element-type '(unsigned-byte 32) :initial-element 1)
   :type (simple-array (unsigned-byte 32) (32)))
  (img-tiling (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (img-usage (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (img-mem (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (img-mem-off (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (img-alive 0 :type (unsigned-byte 32))
  (img-count 0 :type (unsigned-byte 8))
  ;; device memory (32 slots, tagged #xAE00000000)
  (mem-size (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (mem-type (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (mem-mapped (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (32)))
  (mem-map-ptr (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (mem-map-off (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (mem-map-size (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (mem-alive 0 :type (unsigned-byte 32))
  (mem-count 0 :type (unsigned-byte 8))
  (mem-flush-count 0 :type (unsigned-byte 32))
  (mem-inval-count 0 :type (unsigned-byte 32))
  ;; the pass's attachments (0 to 7 colour, 8 depth, 9 stencil): their store operations and resolve views
  (pass-flags 0 :type (unsigned-byte 32))
  (att-written 0 :type (unsigned-byte 32))
  (att-store (make-array 10 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (10)))
  (att-resolve (make-array 10 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (10)))
  ;; how an access that a command makes perhaps counts, and the first alarm (access.lisp); OP: the command that runs
  (unknowns 1 :type (unsigned-byte 8))
  (buf-address 0 :type (unsigned-byte 32))
  (op 0 :type (unsigned-byte 16))
  (alarm-bits 0 :type (unsigned-byte 8))
  (alarm-op 0 :type (unsigned-byte 16))
  (alarm-resource 0 :type (unsigned-byte 32))
  (alarm-place 0 :type (unsigned-byte 8))
  (alarm-set 0 :type (unsigned-byte 8))
  (alarm-binding 0 :type (unsigned-byte 8))
  ;; the queues: the one that executes, and for each command buffer the commands its log holds (their places in
  ;; the registry, their arguments as bits)
  (queue 0 :type (unsigned-byte 8))
  ;; the pipeline stages a device was made without; before one is made, those that are features
  (absent-stages (vk-value VK_PIPELINE_STAGE_2_GEOMETRY_SHADER_BIT VK_PIPELINE_STAGE_2_TESSELLATION_CONTROL_SHADER_BIT
                           VK_PIPELINE_STAGE_2_TESSELLATION_EVALUATION_SHADER_BIT)
   :type (unsigned-byte 64))
  (cb 0 :type (unsigned-byte 8))
  (cb-count 0 :type (unsigned-byte 8))
  (log-count (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (log-op (make-array 2048 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (2048)))
  (log-arg (make-array 20480 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (20480)))
  ;; command buffer recording & extended state: CB is 1 while it is recorded, 2 when it can be submitted
  (cmd-recording 0 :type (unsigned-byte 8))
  (cmd-begin-flags 0 :type (unsigned-byte 32))
  (cmd-device-mask 1 :type (unsigned-byte 32))
  (cmd-subpass 0 :type (unsigned-byte 32))
  (cmd-renderpass 0 :type (unsigned-byte 64))
  (cmd-framebuffer 0 :type (unsigned-byte 64))
  (cmd-line-raster-mode 0 :type (unsigned-byte 32))
  (cmd-tess-origin 0 :type (unsigned-byte 32))
  ;; push constants (256 bytes)
  (push-constants (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (256)))
  (push-stages 0 :type (unsigned-byte 32))
  ;; descriptor buffers (8 slots) and layouts (16 slots)
  (desc-buf-addr (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (8)))
  (desc-buf-usage (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (desc-buf-count 0 :type (unsigned-byte 8))
  (desc-set-buf-idx (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (desc-set-buf-off (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (8)))
  (desc-embedded-mask 0 :type (unsigned-byte 32))
  (dsl-binding-count (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (dsl-size (make-array 16 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (16)))
  (dsl-count 0 :type (unsigned-byte 8))
  ;; the shader stages of binding b of layout l (VkShaderStageFlags), element 21 l + b; BINDLESS: shaders may use
  ;; descriptors of it that this does not name
  (dsl-stages (make-array 336 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (336)))
  (dsl-bindless (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (16)))
  ;; pipeline layouts: the set layout + 1 of slot s of layout l, element 8 l + s
  (pl-sets (make-array 128 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (128)))
  (pl-count 0 :type (unsigned-byte 8))
  ;; descriptor update templates (16 templates x 8 entries = 128)
  (dut-entry-count (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (16)))
  (dut-dst-binding (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (dut-desc-count (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (dut-desc-type (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (dut-offset (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (dut-stride (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (dut-count 0 :type (unsigned-byte 8))
  ;; synchronisation: fences, events, semaphores (32 slots each), and the place of each among the carriers of the
  ;; queues' state. EVENT-QUEUE: the queue that set it (255: the host). SEM-BEFORE: a timeline's value before its
  ;; last signal
  (carrier-count 0 :type (unsigned-byte 8))
  (fence-carrier (make-array 32 :element-type '(unsigned-byte 8) :initial-element 255)
   :type (simple-array (unsigned-byte 8) (32)))
  (event-carrier (make-array 32 :element-type '(unsigned-byte 8) :initial-element 255)
   :type (simple-array (unsigned-byte 8) (32)))
  (sem-carrier (make-array 32 :element-type '(unsigned-byte 8) :initial-element 255)
   :type (simple-array (unsigned-byte 8) (32)))
  (event-queue (make-array 32 :element-type '(unsigned-byte 8) :initial-element 255)
   :type (simple-array (unsigned-byte 8) (32)))
  (fence-signaled 0 :type (unsigned-byte 32))
  (fence-alive 0 :type (unsigned-byte 32))
  (fence-count 0 :type (unsigned-byte 8))
  (event-signaled 0 :type (unsigned-byte 32))
  (event-alive 0 :type (unsigned-byte 32))
  (event-count 0 :type (unsigned-byte 8))
  (sem-value (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (sem-before (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (sem-timeline 0 :type (unsigned-byte 32))
  (sem-alive 0 :type (unsigned-byte 32))
  (sem-count 0 :type (unsigned-byte 8))
  ;; query pools (16 pools x 32 queries = 512)
  (qp-type (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (qp-qcount (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (qp-values (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (512)))
  (qp-avail (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (512)))
  (qp-count 0 :type (unsigned-byte 8))
  (qp-active-pool 0 :type (unsigned-byte 64))
  (qp-active-idx 0 :type (unsigned-byte 32))
  (qp-timestamp 0 :type (unsigned-byte 64))
  ;; compute dispatches, indirect-count draws, transfers, off-pass clears, queue ops
  (dispatch-serial 0 :type (unsigned-byte 32))
  (dispatch-x 0 :type (unsigned-byte 32))
  (dispatch-y 0 :type (unsigned-byte 32))
  (dispatch-z 0 :type (unsigned-byte 32))
  (dispatch-base-x 0 :type (unsigned-byte 32))
  (dispatch-base-y 0 :type (unsigned-byte 32))
  (dispatch-base-z 0 :type (unsigned-byte 32))
  (dispatch-indirect-buf 0 :type (unsigned-byte 64))
  (dispatch-indirect-off 0 :type (unsigned-byte 64))
  (draw-count-buf 0 :type (unsigned-byte 64))
  (draw-count-off 0 :type (unsigned-byte 64))
  ;; swapchains (8 slots)
  (sc-image-count (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (sc-next-image (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (sc-width (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (sc-height (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (sc-format (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (sc-present-id (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (8)))
  (sc-alive 0 :type (unsigned-byte 8))
  (sc-count 0 :type (unsigned-byte 8))
  ;; render passes, framebuffers, pipeline caches (16 slots each)
  (rp-att-count (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (rp-subpass-count (make-array 16 :element-type '(unsigned-byte 32) :initial-element 1)
   :type (simple-array (unsigned-byte 32) (16)))
  (rp-count 0 :type (unsigned-byte 8))
  (fb-width (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (fb-height (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (fb-layers (make-array 16 :element-type '(unsigned-byte 32) :initial-element 1)
   :type (simple-array (unsigned-byte 32) (16)))
  (fb-att-count (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (fb-count 0 :type (unsigned-byte 8))
  (pc-size (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (pc-count 0 :type (unsigned-byte 8))
  ;; private data (32 entries: slot, object, value)
  (pd-slot (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (pd-obj (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (pd-val (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (pd-count 0 :type (unsigned-byte 8))
  ;; debug utils tracking
  (debug-label-depth 0 :type (unsigned-byte 32))
  (queue-label-depth 0 :type (unsigned-byte 32))
  (debug-msg-count 0 :type (unsigned-byte 32))
  (debug-name-count 0 :type (unsigned-byte 32))
  (debug-tag-count 0 :type (unsigned-byte 32)))

(defun vk-model-reset (vk)
  "Reset guest vk-model arena, pipeline/set counters, and core:gfx clear/draw serials."
  (declare (type vk-model vk))
  (vka-reset (vkm-arena vk))
  (setf (vkm-pipe-count vk) 0 (vkm-set-count vk) 0
        (core:gfx-clear-serial (vkm-gfx vk)) 0 (core:gfx-draw-serial (vkm-gfx vk)) 0)
  0)

(defmacro vk-set-capacity () 16)
(defmacro vk-set-handle (s) `(logior #x5E7000000000 ,s))
(defmacro vk-set-index (handle) `(logand ,handle #xFF))
(defmacro vk-tag-handle (tag idx) `(logior (ash ,tag 32) ,idx))
(defmacro vk-handle-index (handle) `(logand ,handle #xFFFFFFFF))

(defmacro vk-image-known-p (image)
  "is IMAGE a handle of the model's (VK-IMAGE-RESOURCE takes it)?"
  `(or (and (= (ash ,image -32) #x1A) (< (vk-handle-index ,image) 32))
       (and (= (ash ,image -32) #x51) (< (vk-handle-index ,image) 64))))

(defmacro vk-set-bit (place i on)
  "bit I of PLACE, a u32, is ON"
  `(setf ,place (if ,on (logior ,place (ash 1 ,i)) (logand ,place (logxor #xFFFFFFFF (ash 1 ,i))))))

(defun vk-alloc-handle (vk tag)
  "allocate a fresh tagged handle and count it as live"
  (declare (type vk-model vk) (type (unsigned-byte 32) tag))
  (let ((id (vkm-next-handle vk)))
    (setf (vkm-next-handle vk) (+ id 1)
          (vkm-live-count vk) (+ (vkm-live-count vk) 1))
    (vk-tag-handle tag id)))

(defun vk-release-handle (vk handle)
  "release a non-null handle, decrementing the live object counter"
  (declare (type vk-model vk) (type (unsigned-byte 64) handle))
  (when (and (/= handle 0) (> (vkm-live-count vk) 0))
    (setf (vkm-live-count vk) (- (vkm-live-count vk) 1)))
  nil)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun vk-lisp-name (name)
    "vkCmdSetViewportWithCount -> \"CMD-SET-VIEWPORT-WITH-COUNT\""
    (let ((s (if (and (> (length name) 2) (string= (subseq name 0 2) "vk")) (subseq name 2) name))
          (out nil))
      (dotimes (i (length s))
        (let ((c (char s i)))
          (when (and (> i 0) (upper-case-p c)
                     (or (lower-case-p (char s (1- i))) (digit-char-p (char s (1- i)))))
            (push #\- out))
          (push (char-upcase c) out)))
      (coerce (nreverse out) 'string)))

  (defun vk-sem-fn-name (name)
    (intern (concatenate 'string "VK/" (vk-lisp-name name)) :isa.vk))

  (defun vk-param-type (m)
    "the Lisp type of a command parameter's value"
    (if (or (> (vkm-ptr m) 0) (vkm-array m))
        '(unsigned-byte 64)
        (let ((c (vk-scalar-class (vkm-type m) 0)))
          (cond ((eq c :float) 'single-float)
                ((eq c :struct) (error "~A is passed by value" (vkm-name m)))
                ((eq c :ptr) '(unsigned-byte 64))
                ((third c) `(signed-byte ,(* 8 (second c))))
                (t `(unsigned-byte ,(* 8 (second c))))))))

  (defun vk-recorded-p (cmd)
    "is CMD a vkCmd*, recorded in a command buffer?"
    (let ((n (vkc-name cmd))) (and (> (length n) 5) (string= "vkCmd" (subseq n 0 5)))))

  (defun vk-semantic-params (cmd)
    "the parameters a DEFINSN names: a command's without its command buffer"
    (let ((ps (vkc-params cmd)))
      (if (and ps (string= (vkm-type (car ps)) "VkCommandBuffer")) (cdr ps) ps)))

  (defun vk-opcode (cmd) "CMD's place in the registry, from 0" (length (cdr (member cmd *vk-command-list*))))

  (defun vk-param-bits (m) (let ((ty (vk-param-type m))) (if (eq ty 'single-float) 32 (second ty))))

  (defun vk-encoding (cmd names)
    "the encoding of CMD with the parameters NAMES: the opcode, a field each, the word's rest free"
    (let* ((fields (loop for n in names for m in (vk-semantic-params cmd)
                         collect (format nil "~A:~D" n (vk-param-bits m))))
           (rest (- (vk-word-bits) 16 (reduce #'+ (mapcar #'vk-param-bits (vk-semantic-params cmd))))))
      (format nil "~16,'0B~{ ~A~}~@[ ~A~]" (vk-opcode cmd) fields
              (and (> rest 0) (make-string rest :initial-element #\.)))))

  (defparameter *vk-handle-forms*
    '((vk-buffer . vk-buffer-resource) (vk-image . vk-image-resource) (vk-queue . vk-queue-number)
      (vk-event . vk-event-index) (vk-fence . vk-fence-index) (vk-semaphore . vk-semaphore-index))
    "in a body, (FORM handle): the model's number of an object (sync.lisp)")

  (defun vk-rewrite (body params name)
    "BODY with (vk-in p ...) and (vk-out p ...) given P's registry type, and the lookups of an object's handle
     (*VK-HANDLE-FORMS*) the command's NAME, which they refuse one by"
    (flet ((again (x) (vk-rewrite x params name)))
      (cond ((atom body) body)
            ((and (member (car body) '(vk-in vk-out)) (assoc (second body) params))
             (let* ((m (cdr (assoc (second body) params)))
                    (args (cddr body)))
               (if (eq (car body) 'vk-out)
                   `(vk-set vk-mem ,(vkm-type m) (vk-elt ,(vkm-type m) ,(second body) ,(first args))
                            ,(again (second args)))
                   (let ((i (if (or (null args) (keywordp (first args))) 0 (first args)))
                         (path (find-if #'keywordp args)))
                     `(vk-read vk-mem ,(vkm-type m) (vk-elt ,(vkm-type m) ,(second body) ,(again i))
                               ,@(and path (list path)))))))
            ((assoc (car body) *vk-handle-forms*)
             `(,(cdr (assoc (car body) *vk-handle-forms*)) vk ,(again (second body)) ,name))
            (t (mapcar #'again body)))))

  (defun vk-register-insn (name params fn body options)
    (let ((cmd (vk-find-command name)))
      (setf (vkc-insn cmd)
            (register-insn 'vk name (vk-encoding cmd params) nil (second (assoc :doc options)) body nil
                           (list :params params :cost (second (assoc :cost options))
                                 :inputs (cdr (assoc :inputs options)) :writes (gfx-collect-writes body)))
            (insn-fn (vkc-insn cmd)) fn)))

  (defun vk-definer (name params options body)
    "DEFINSN of the ISA vk (DEFISA's :definer): NAME registered, and (VK/NAME vk args...)"
    (let* ((cmd (vk-find-command name))
           (regs (vk-semantic-params cmd))
           (fn (vk-sem-fn-name (vkc-name cmd)))
           (pairs (mapcar #'cons params regs)))
      (unless (= (length params) (length regs))
        (error "~A takes ~D parameters (~{~A~^ ~}), not ~D" (vkc-name cmd) (length regs)
               (mapcar #'vkm-name regs) (length params)))
      (dolist (o options)
        (unless (member (car o) '(:doc :cost :inputs)) (error "~A: no option ~S" (vkc-name cmd) o)))
      `(progn
         (eval-when (:compile-toplevel :load-toplevel :execute)
           (vk-register-insn ',name ',params ',fn ',body ',options))
         (defun ,fn (vk ,@params)
           (declare (type vk-model vk)
                    ,@(mapcar (lambda (p) `(type ,(vk-param-type (cdr p)) ,(car p))) pairs)
                    (ignorable ,@params))
           (setf (vkm-op vk) ,(vk-opcode cmd))
           ,@(when (vk-recorded-p cmd)
               `((when (vk-recording-p vk)
                   (vk-log vk ,(vk-opcode cmd) ,@(mapcar (lambda (p) (vk-arg-bits (cdr p) (car p))) pairs)))))
           (let ((cpu vk) (vk-mem (vkm-arena vk)) (gfx (vkm-gfx vk)))
             (declare (ignorable cpu vk-mem gfx))
             (with-isa (vk) ,@(vk-rewrite body pairs (vkc-name cmd)))))
         ',fn)))

  (defun vk-arg-bits (m x)
    "argument X of parameter M as 64 bits, and back"
    (let ((ty (vk-param-type m)))
      (cond ((eq ty 'single-float) `(f32-bits ,x)) ((eq (car ty) 'signed-byte) `(ldb (byte 64 0) ,x)) (t x))))
  (defun vk-bits-arg (m x)
    (let* ((ty (vk-param-type m)) (w (vk-param-bits m)) (v (if (= w 64) x `(ldb (byte ,w 0) ,x))))
      (cond ((eq ty 'single-float) `(bits-f32 ,v)) ((eq (car ty) 'signed-byte) `(sext ,w ,v)) (t v)))))

(defisa vk :width 64 :word 512 :endian :little :state vk-model :definer vk-definer
  :doc "Vulkan's commands: the registry's opcode, then a field a parameter ([VKSPEC])")

(defmacro defvk (name params &body body)
  (let ((doc (and (stringp (car body)) (cdr body) (pop body))))
    `(definsn vk ,name ,params ,@(when doc `((:doc ,doc))) ,@body)))

;;; ---- the log of a command buffer -------------------------------------------------------------------

(defmacro vk-recording-p (vk) `(= (vkm-cmd-recording ,vk) 1))

(defmacro vk-at-execution (&body body)
  "what the queue does when it executes the command"
  `(unless (vk-recording-p vk) ,@body))

(defun vk-log-next (vk op)
  "the place of the arguments of one more command OP in CB's log"
  (declare (type vk-model vk) (type (unsigned-byte 16) op))
  (let* ((cb (vkm-cb vk)) (n (aref (vkm-log-count vk) cb)) (at (+ (* cb (vk-log-capacity)) n)))
    (declare (type (unsigned-byte 32) n at))
    (when (>= n (vk-log-capacity))
      (error "command buffer ~D: its log holds ~D commands, not more" cb (vk-log-capacity)))
    (setf (aref (vkm-log-count vk) cb) (+ n 1)
          (aref (vkm-log-op vk) at) op)
    (* at (vk-log-args))))

(defmacro vk-log (vk op &rest args)
  (let ((at (gensym "AT")))
    `(let ((,at (vk-log-next ,vk ,op)))
       (declare (ignorable ,at))
       ,@(loop for a in args for i from 0 collect `(setf (aref (vkm-log-arg ,vk) (+ ,at ,i)) ,a))
       nil)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vk-fact (c key)
    "what the DEFINSN of C, a command or its name, says under KEY (:params :cost :inputs :writes); nil without one"
    (let ((c (if (vk-command-p c) c (vk-find-command c))))
      (and (vkc-insn c) (getf (insn-props (vkc-insn c)) key))))

  (defun vk-sem-body (name)
    "the semantics of command NAME as its DEFINSN has it: (params . body)"
    (cons (vk-fact name :params) (insn-body (vkc-insn (vk-find-command name)))))

  (defun vk-writes (name)
    "the (group field) pairs of the graphics state that command NAME assigns"
    (vk-fact name :writes)))

;;; ---- canonical enumerations <-> Vulkan values ------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *vk-enum-maps* nil "((kind . ((vulkan-value . code) ...)) ...)")

  (defun vk-enum-map (kind)
    (or (cdr (assoc kind *vk-enum-maps*)) (error "no Vulkan map for ~S" kind))))

;; (define-vk-enum kind "VK_PREFIX_"): code c of KIND is the Vulkan value
;; named prefix + the name of c (upper case, _ for -), with _BIT, _EXT or
;; _KHR appended if that is the registry's name. Names Vulkan lacks stay
;; unmapped.
(defmacro define-vk-enum (kind prefix)
  (let ((pairs nil) (code 0))
    (dolist (n (gfx-enum-names kind))
      (let ((base (concatenate 'string prefix (substitute #\_ #\- (symbol-name n)))))
        (dolist (suffix '("" "_BIT" "_EXT" "_KHR"))
          (let ((v (vk-find-value (concatenate 'string base suffix) nil)))
            (when v (push (cons v code) pairs) (return)))))
      (incf code))
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *vk-enum-maps* (cons '(,kind ,@(nreverse pairs)) (remove ',kind *vk-enum-maps* :key #'car)))
       ',kind)))

(defmacro vk->gfx (kind x)
  "the canonical code of the Vulkan value X of enumeration KIND"
  (let ((m (vk-enum-map kind)))
    (if (every (lambda (p) (= (car p) (cdr p))) m)
        x
        `(case ,x ,@(mapcar (lambda (p) `(,(car p) ,(cdr p))) m) (otherwise 0)))))

(defmacro gfx->vk (kind x)
  "the Vulkan value of the canonical code X of enumeration KIND (0 if Vulkan lacks it)"
  (let ((m (vk-enum-map kind)))
    (if (every (lambda (p) (= (car p) (cdr p))) m)
        x
        `(case ,x ,@(mapcar (lambda (p) `(,(cdr p) ,(car p))) m) (otherwise 0)))))

(defmacro vk-bool (x) `(b2i (/= ,x 0)))

(define-vk-enum topology "VK_PRIMITIVE_TOPOLOGY_")
(define-vk-enum cull-mode "VK_CULL_MODE_")
(define-vk-enum front-face "VK_FRONT_FACE_")
(define-vk-enum polygon-mode "VK_POLYGON_MODE_")
(define-vk-enum provoking-vertex "VK_PROVOKING_VERTEX_MODE_")
(define-vk-enum compare-op "VK_COMPARE_OP_")
(define-vk-enum stencil-op "VK_STENCIL_OP_")
(define-vk-enum blend-factor "VK_BLEND_FACTOR_")
(define-vk-enum blend-op "VK_BLEND_OP_")
(define-vk-enum logic-op "VK_LOGIC_OP_")
(define-vk-enum index-type "VK_INDEX_TYPE_")
(define-vk-enum input-rate "VK_VERTEX_INPUT_RATE_")
(define-vk-enum descriptor-type "VK_DESCRIPTOR_TYPE_")

;;; ---- dynamic states as bits ------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *vk-dynamic-list* nil
    "(states . list): VK-DYNAMIC-LIST's list and the *VK-DYNAMIC-STATES* it was made from")

  (defun vk-dynamic-list ()
    "((VK_DYNAMIC_STATE_ name . command) ...) in registry order: bit i is element i. Made again only when
     *VK-DYNAMIC-STATES* is another list (VK-DYNAMIC-STATE makes a new one): the pipeline macros ask for it
     once per field"
    (unless (eq (car *vk-dynamic-list*) *vk-dynamic-states*)
      (let ((out nil))
        (dolist (d *vk-dynamic-states*)
          (dolist (c (getf (cdr d) :commands))
            (when (second c) (pushnew (cons (second c) (first c)) out :key #'car :test #'string=))))
        (setq *vk-dynamic-list* (cons *vk-dynamic-states* (nreverse out)))))
    (cdr *vk-dynamic-list*))

  (defun vk-dynamic-bit (state)
    (or (position (string state) (vk-dynamic-list) :key #'car :test #'string-equal)
        (error "~A is not a dynamic state of the selection" state))))

(defmacro vk-dynamic-bit-of (state)
  "the bit number of the VkDynamicState named STATE"
  (vk-dynamic-bit state))

(defmacro vk-dynamic-mask (value)
  "the bit (as a mask) of the VkDynamicState VALUE, 0 for one outside the model"
  `(case ,value
     ,@(let ((i -1))
         (mapcar (lambda (d) (incf i) `(,(vk-find-value (car d)) ,(ash 1 i)))
                 (vk-dynamic-list)))
     (otherwise 0)))
