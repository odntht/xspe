;;;; kmd.lisp - the kernel's Intel GPU drivers, i915 and xe, as the description reaches them: their ioctls' argument structs, request numbers and constants.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The goal is the GPU with no Mesa between: the kit writes the command buffer and the shader words
;;;; and gives them to the kernel's own driver, i915 (Linux's drm/i915; FreeBSD's drm-kmod i915kms, the
;;;; same driver over linuxkpi). Scaffolding so far: the interface, not yet the steps (no resolute talks
;;;; to a device). Each struct is the header's, laid out by core's DEFKMD-STRUCT (src/core/kmd.lisp,
;;;; LP64); each request number is made for Linux and for FreeBSD, whose direction bits differ
;;;; (core's KMD-IOC): a write-only request such as GEM_EXECBUFFER2 is 40406469h on Linux and
;;;; 80406469h on FreeBSD.
;;;;
;;;;   (i915-ioctl-number "DRM_IOCTL_I915_GEM_CREATE" :linux)   the request number on an OS
;;;;   (i915-ioctl "DRM_IOCTL_I915_GEM_CREATE" :freebsd)        the same, a constant
;;;;   (i915-kmd-const "I915_EXEC_RENDER")                      a constant of the header
;;;;
;;;; Two drivers: i915 (gens 4 to 12.5 on Linux; FreeBSD's drm-kmod) and xe (Linux's driver for gen 12 on,
;;;; the only one for Xe2 and later), each with ioctls of its own over drm.h's common ones (the syncobjs xe
;;;; waits on). Sources ([MESAINTEL], MIT): include/drm-uapi/i915_drm.h, xe_drm.h and drm.h, Mesa's copies
;;;; of the kernel's uapi headers (Copyright 2003 Tungsten Graphics; MIT). tests/isa/i915/kmdlayout.lisp checks every
;;;; layout, number and constant against them with the compiler's sizeof, offsetof and the macros'
;;;; values (REGEN mode), on the OS the test runs on.

(in-package :isa.i915)

;; Generated immediately after gen/eu.lisp finishes registering all model-active EU opcodes
(define-decoder i915-eu-decode i915-eu)

;;; ---- argument structs -------------------------------------------------------------------------------

;; drm.h's drm_version and drm_gem_close are core's (src/core/kmd.lisp), shared with src/isa/adreno.

;; i915_drm.h
(defkmd-struct drm_i915_getparam (param :s32) (value :ptr))
(defkmd-struct i915_user_extension (next_extension :u64) (name :u32) (flags :u32) (rsvd :u32 4))
(defkmd-struct drm_i915_gem_create (size :u64) (handle :u32) (pad :u32))
(defkmd-struct drm_i915_gem_create_ext (size :u64) (handle :u32) (flags :u32) (extensions :u64))
(defkmd-struct drm_i915_gem_create_ext_memory_regions (base i915_user_extension) (pad :u32) (num_regions :u32)
  (regions :u64))
(defkmd-struct i915_engine_class_instance (engine_class :u16) (engine_instance :u16))
(defkmd-struct drm_i915_gem_mmap_offset (handle :u32) (pad :u32) (offset :u64) (flags :u64) (extensions :u64))
(defkmd-struct drm_i915_gem_set_domain (handle :u32) (read_domains :u32) (write_domain :u32))
(defkmd-struct drm_i915_gem_exec_object2 (handle :u32) (relocation_count :u32) (relocs_ptr :u64) (alignment :u64)
  (offset :u64) (flags :u64) (rsvd1 :u64) (rsvd2 :u64))
(defkmd-struct drm_i915_gem_execbuffer2 (buffers_ptr :u64) (buffer_count :u32) (batch_start_offset :u32)
  (batch_len :u32) (dr1 :u32) (dr4 :u32) (num_cliprects :u32) (cliprects_ptr :u64) (flags :u64) (rsvd1 :u64)
  (rsvd2 :u64))
(defkmd-struct drm_i915_gem_busy (handle :u32) (busy :u32))
(defkmd-struct drm_i915_gem_wait (bo_handle :u32) (flags :u32) (timeout_ns :s64))
(defkmd-struct drm_i915_gem_context_create_ext (ctx_id :u32) (flags :u32) (extensions :u64))
(defkmd-struct drm_i915_gem_context_destroy (ctx_id :u32) (pad :u32))
(defkmd-struct drm_i915_gem_context_param (ctx_id :u32) (size :u32) (param :u64) (value :u64))
(defkmd-struct drm_i915_gem_context_create_ext_setparam (base i915_user_extension) (param drm_i915_gem_context_param))
(defkmd-struct drm_i915_gem_vm_control (extensions :u64) (flags :u32) (vm_id :u32))
(defkmd-struct drm_i915_gem_userptr (user_ptr :u64) (user_size :u64) (flags :u32) (handle :u32))
(defkmd-struct drm_i915_reg_read (offset :u64) (val :u64))
(defkmd-struct drm_i915_query_item (query_id :u64) (length :s32) (flags :u32) (data_ptr :u64))
(defkmd-struct drm_i915_query (num_items :u32) (flags :u32) (items_ptr :u64))

;; drm.h's syncobjs (xe signals one when a bind or a batch is done; SYNCOBJ_WAIT's timeout is absolute,
;; CLOCK_MONOTONIC)
(defkmd-struct drm_syncobj_create (handle :u32) (flags :u32))
(defkmd-struct drm_syncobj_destroy (handle :u32) (pad :u32))
(defkmd-struct drm_syncobj_wait (handles :u64) (timeout_nsec :s64) (count_handles :u32) (flags :u32)
  (first_signaled :u32) (pad :u32) (deadline_nsec :u64))

;; xe_drm.h. A union is its widest member, named by its first (drm_xe_vm_bind_op's obj_offset, also userptr and
;; cpu_addr_mirror_offset; drm_xe_sync's handle and addr: addr; drm_xe_vm_bind's bind and vector_of_binds:
;; bind). drm_xe_query_mem_regions and drm_xe_query_config end in a flexible array (mem_regions[], info[]).
(defkmd-struct drm_xe_user_extension (next_extension :u64) (name :u32) (pad :u32))
(defkmd-struct drm_xe_device_query (extensions :u64) (query :u32) (size :u32) (data :u64) (reserved :u64 2))
(defkmd-struct drm_xe_mem_region (mem_class :u16) (instance :u16) (min_page_size :u32) (total_size :u64) (used :u64)
  (cpu_visible_size :u64) (cpu_visible_used :u64) (reserved :u64 6))
(defkmd-struct drm_xe_query_mem_regions (num_mem_regions :u32) (pad :u32))
(defkmd-struct drm_xe_query_config (num_params :u32) (pad :u32))
(defkmd-struct drm_xe_gem_create (extensions :u64) (size :u64) (placement :u32) (flags :u32) (vm_id :u32) (handle :u32)
  (cpu_caching :u16) (pad :u16 3) (reserved :u64 2))
(defkmd-struct drm_xe_gem_mmap_offset (extensions :u64) (handle :u32) (flags :u32) (offset :u64) (reserved :u64 2))
(defkmd-struct drm_xe_vm_create (extensions :u64) (flags :u32) (vm_id :u32) (reserved :u64 2))
(defkmd-struct drm_xe_vm_destroy (vm_id :u32) (pad :u32) (reserved :u64 2))
(defkmd-struct drm_xe_vm_bind_op (extensions :u64) (obj :u32) (pat_index :u16) (pad :u16) (obj_offset :u64) (range :u64)
  (addr :u64) (op :u32) (flags :u32) (prefetch_mem_region_instance :u32) (pad2 :u32) (reserved :u64 3))
(defkmd-struct drm_xe_vm_bind (extensions :u64) (vm_id :u32) (exec_queue_id :u32) (pad :u32) (num_binds :u32)
  (bind drm_xe_vm_bind_op) (pad2 :u32) (num_syncs :u32) (syncs :u64) (reserved :u64 2))
(defkmd-struct drm_xe_engine_class_instance (engine_class :u16) (engine_instance :u16) (gt_id :u16) (pad :u16))
(defkmd-struct drm_xe_exec_queue_create (extensions :u64) (width :u16) (num_placements :u16) (vm_id :u32) (flags :u32)
  (exec_queue_id :u32) (instances :u64) (reserved :u64 2))
(defkmd-struct drm_xe_exec_queue_destroy (exec_queue_id :u32) (pad :u32) (reserved :u64 2))
(defkmd-struct drm_xe_sync (extensions :u64) (type :u32) (flags :u32) (addr :u64) (timeline_value :u64)
  (reserved :u64 2))
(defkmd-struct drm_xe_exec (extensions :u64) (exec_queue_id :u32) (num_syncs :u32) (syncs :u64) (address :u64)
  (num_batch_buffer :u16) (pad :u16 3) (reserved :u64 2))

;;; ---- request numbers and constants ---------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *i915-ioctls*
    ;; (name dir type nr struct): drm.h's DRM_IOCTL_BASE 'd' (64h) and DRM_COMMAND_BASE 40h; i915_drm.h's
    ;; DRM_I915_* numbers above it (DRM_IOCTL_I915_GEM_MMAP_OFFSET reuses DRM_I915_GEM_MMAP_GTT's 24h,
    ;; DRM_IOCTL_I915_GEM_CONTEXT_CREATE_EXT DRM_I915_GEM_CONTEXT_CREATE's 2Dh)
    '(("DRM_IOCTL_VERSION" :rw #x64 #x00 "drm_version")
      ("DRM_IOCTL_GEM_CLOSE" :w #x64 #x09 "drm_gem_close")
      ("DRM_IOCTL_I915_GETPARAM" :rw #x64 #x46 "drm_i915_getparam")
      ("DRM_IOCTL_I915_GEM_BUSY" :rw #x64 #x57 "drm_i915_gem_busy")
      ("DRM_IOCTL_I915_GEM_CREATE" :rw #x64 #x5B "drm_i915_gem_create")
      ("DRM_IOCTL_I915_GEM_SET_DOMAIN" :w #x64 #x5F "drm_i915_gem_set_domain")
      ("DRM_IOCTL_I915_GEM_MMAP_OFFSET" :rw #x64 #x64 "drm_i915_gem_mmap_offset")
      ("DRM_IOCTL_I915_GEM_EXECBUFFER2" :w #x64 #x69 "drm_i915_gem_execbuffer2")
      ("DRM_IOCTL_I915_GEM_EXECBUFFER2_WR" :rw #x64 #x69 "drm_i915_gem_execbuffer2")
      ("DRM_IOCTL_I915_GEM_WAIT" :rw #x64 #x6C "drm_i915_gem_wait")
      ("DRM_IOCTL_I915_GEM_CONTEXT_CREATE_EXT" :rw #x64 #x6D "drm_i915_gem_context_create_ext")
      ("DRM_IOCTL_I915_GEM_CONTEXT_DESTROY" :w #x64 #x6E "drm_i915_gem_context_destroy")
      ("DRM_IOCTL_I915_REG_READ" :rw #x64 #x71 "drm_i915_reg_read")
      ("DRM_IOCTL_I915_GEM_USERPTR" :rw #x64 #x73 "drm_i915_gem_userptr")
      ("DRM_IOCTL_I915_GEM_CONTEXT_GETPARAM" :rw #x64 #x74 "drm_i915_gem_context_param")
      ("DRM_IOCTL_I915_GEM_CONTEXT_SETPARAM" :rw #x64 #x75 "drm_i915_gem_context_param")
      ("DRM_IOCTL_I915_QUERY" :rw #x64 #x79 "drm_i915_query")
      ("DRM_IOCTL_I915_GEM_VM_CREATE" :rw #x64 #x7A "drm_i915_gem_vm_control")
      ("DRM_IOCTL_I915_GEM_VM_DESTROY" :w #x64 #x7B "drm_i915_gem_vm_control")
      ("DRM_IOCTL_I915_GEM_CREATE_EXT" :rw #x64 #x7C "drm_i915_gem_create_ext")
      ;; drm.h's syncobjs: DRM_IOWR(0xBF ...), 0xC0, 0xC3
      ("DRM_IOCTL_SYNCOBJ_CREATE" :rw #x64 #xBF "drm_syncobj_create")
      ("DRM_IOCTL_SYNCOBJ_DESTROY" :rw #x64 #xC0 "drm_syncobj_destroy")
      ("DRM_IOCTL_SYNCOBJ_WAIT" :rw #x64 #xC3 "drm_syncobj_wait")
      ("DRM_IOCTL_SYNCOBJ_HANDLE_TO_FD" :rw #x64 #xC1 "drm_syncobj_handle")
      ("DRM_IOCTL_SYNCOBJ_FD_TO_HANDLE" :rw #x64 #xC2 "drm_syncobj_handle")
      ("DRM_IOCTL_PRIME_HANDLE_TO_FD" :rw #x64 #x2D "drm_prime_handle")
      ("DRM_IOCTL_PRIME_FD_TO_HANDLE" :rw #x64 #x2E "drm_prime_handle")
      ;; xe_drm.h's DRM_XE_* numbers above DRM_COMMAND_BASE
      ("DRM_IOCTL_XE_DEVICE_QUERY" :rw #x64 #x40 "drm_xe_device_query")
      ("DRM_IOCTL_XE_GEM_CREATE" :rw #x64 #x41 "drm_xe_gem_create")
      ("DRM_IOCTL_XE_GEM_MMAP_OFFSET" :rw #x64 #x42 "drm_xe_gem_mmap_offset")
      ("DRM_IOCTL_XE_VM_CREATE" :rw #x64 #x43 "drm_xe_vm_create")
      ("DRM_IOCTL_XE_VM_DESTROY" :w #x64 #x44 "drm_xe_vm_destroy")
      ("DRM_IOCTL_XE_VM_BIND" :w #x64 #x45 "drm_xe_vm_bind")
      ("DRM_IOCTL_XE_EXEC_QUEUE_CREATE" :rw #x64 #x46 "drm_xe_exec_queue_create")
      ("DRM_IOCTL_XE_EXEC_QUEUE_DESTROY" :w #x64 #x47 "drm_xe_exec_queue_destroy")
      ("DRM_IOCTL_XE_EXEC" :w #x64 #x49 "drm_xe_exec"))
    "the ioctls a submission takes on either driver, as the headers define them")

  (defun i915-ioctl-number (name &optional (os :linux))
    (let ((i (or (assoc name *i915-ioctls* :test #'string=) (error "no ioctl ~A (src/isa/i915/kmd.lisp)" name))))
      (kmd-ioc (second i) (third i) (fourth i) (fifth i) os)))

  (defparameter *i915-kmd-constants*
    '(;; GETPARAM's params
      ("I915_PARAM_HAS_BSD" 10) ("I915_PARAM_CHIPSET_ID" 4) ("I915_PARAM_HAS_EXEC_NO_RELOC" 25) ("I915_PARAM_HAS_EXEC_HANDLE_LUT" 26)
      ("I915_PARAM_REVISION" 32) ("I915_PARAM_HAS_LLC" 17) ("I915_PARAM_SUBSLICE_TOTAL" 33) ("I915_PARAM_EU_TOTAL" 34)
      ("I915_PARAM_CS_TIMESTAMP_FREQUENCY" 51) ("I915_PARAM_HAS_EXEC_FENCE" 44) ("I915_PARAM_HAS_USERPTR_PROBE" 56)
      ;; execbuffer2's flags: the engine, then the ways of naming buffers
      ("I915_EXEC_RING_MASK" #x3F) ("I915_EXEC_DEFAULT" 0) ("I915_EXEC_RENDER" 1) ("I915_EXEC_BSD" 2)
      ("I915_EXEC_BLT" 3) ("I915_EXEC_VEBOX" 4) ("I915_EXEC_NO_RELOC" #x800) ("I915_EXEC_HANDLE_LUT" #x1000)
      ("I915_EXEC_FENCE_IN" #x10000) ("I915_EXEC_FENCE_OUT" #x20000) ("I915_EXEC_BATCH_FIRST" #x40000)
      ("I915_EXEC_FENCE_ARRAY" #x80000)
      ;; GEM_USERPTR's flags, PRIME's (O_CLOEXEC, O_RDWR as Linux numbers them)
      ("I915_USERPTR_READ_ONLY" 1) ("I915_USERPTR_PROBE" 2) ("DRM_CLOEXEC" #x80000) ("DRM_RDWR" 2)
      ;; exec_object2's flags
      ("EXEC_OBJECT_WRITE" #x4) ("EXEC_OBJECT_SUPPORTS_48B_ADDRESS" #x8) ("EXEC_OBJECT_PINNED" #x10)
      ("EXEC_OBJECT_ASYNC" #x40)
      ;; mmap_offset's caching
      ("I915_MMAP_OFFSET_GTT" 0) ("I915_MMAP_OFFSET_WC" 1) ("I915_MMAP_OFFSET_WB" 2) ("I915_MMAP_OFFSET_UC" 3)
      ("I915_MMAP_OFFSET_FIXED" 4)
      ;; set_domain's domains
      ("I915_GEM_DOMAIN_CPU" #x1) ("I915_GEM_DOMAIN_RENDER" #x2) ("I915_GEM_DOMAIN_GTT" #x40)
      ;; contexts
      ("I915_CONTEXT_CREATE_FLAGS_USE_EXTENSIONS" 1) ("I915_CONTEXT_CREATE_EXT_SETPARAM" 0)
      ("I915_CONTEXT_PARAM_BANNABLE" 5) ("I915_CONTEXT_PARAM_RECOVERABLE" 8) ("I915_CONTEXT_PARAM_VM" 9) ("I915_CONTEXT_PARAM_ENGINES" #xA)
      ;; the engines' classes (enum drm_i915_gem_engine_class)
      ("I915_ENGINE_CLASS_RENDER" 0) ("I915_ENGINE_CLASS_COPY" 1) ("I915_ENGINE_CLASS_VIDEO" 2)
      ("I915_ENGINE_CLASS_VIDEO_ENHANCE" 3) ("I915_ENGINE_CLASS_COMPUTE" 4)
      ;; QUERY's items
      ("DRM_I915_QUERY_TOPOLOGY_INFO" 1) ("DRM_I915_QUERY_ENGINE_INFO" 2) ("DRM_I915_QUERY_MEMORY_REGIONS" 4)
      ;; create_ext's extensions
      ("I915_GEM_CREATE_EXT_MEMORY_REGIONS" 0) ("I915_GEM_CREATE_EXT_FLAG_NEEDS_CPU_ACCESS" 1)
      ;; drm.h's syncobjs
      ("DRM_SYNCOBJ_CREATE_SIGNALED" 1) ("DRM_SYNCOBJ_WAIT_FLAGS_WAIT_ALL" 1) ("DRM_SYNCOBJ_WAIT_FLAGS_WAIT_FOR_SUBMIT" 2)
      ("DRM_SYNCOBJ_HANDLE_TO_FD_FLAGS_EXPORT_SYNC_FILE" 1)
      ;; xe: DEVICE_QUERY's queries, CONFIG's items, the memory classes
      ("DRM_XE_DEVICE_QUERY_ENGINES" 0) ("DRM_XE_DEVICE_QUERY_MEM_REGIONS" 1) ("DRM_XE_DEVICE_QUERY_CONFIG" 2)
      ("DRM_XE_DEVICE_QUERY_GT_LIST" 3) ("DRM_XE_QUERY_CONFIG_REV_AND_DEVICE_ID" 0) ("DRM_XE_QUERY_CONFIG_FLAGS" 1)
      ("DRM_XE_QUERY_CONFIG_MIN_ALIGNMENT" 2) ("DRM_XE_QUERY_CONFIG_VA_BITS" 3)
      ("DRM_XE_MEM_REGION_CLASS_SYSMEM" 0) ("DRM_XE_MEM_REGION_CLASS_VRAM" 1)
      ;; xe: buffers, binds, engines, syncs
      ("DRM_XE_GEM_CPU_CACHING_WB" 1) ("DRM_XE_GEM_CPU_CACHING_WC" 2)
      ("DRM_XE_VM_BIND_OP_MAP" 0) ("DRM_XE_VM_BIND_OP_UNMAP" 1) ("DRM_XE_VM_BIND_FLAG_IMMEDIATE" 2)
      ("DRM_XE_ENGINE_CLASS_RENDER" 0) ("DRM_XE_ENGINE_CLASS_COPY" 1) ("DRM_XE_ENGINE_CLASS_VIDEO_DECODE" 2)
      ("DRM_XE_ENGINE_CLASS_VIDEO_ENHANCE" 3) ("DRM_XE_ENGINE_CLASS_COMPUTE" 4)
      ("DRM_XE_SYNC_TYPE_SYNCOBJ" 0) ("DRM_XE_SYNC_TYPE_USER_FENCE" 2) ("DRM_XE_SYNC_FLAG_SIGNAL" 1))
    "the constants of the headers a submission takes")

  (defun i915-kmd-constant (name)
    (or (second (assoc name *i915-kmd-constants* :test #'string=))
        (error "no constant ~A (src/isa/i915/kmd.lisp)" name))))

(defmacro i915-ioctl (name &optional (os :linux)) (i915-ioctl-number name os))
(defmacro i915-kmd-const (name) (i915-kmd-constant name))
