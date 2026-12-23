;;;; drm.lisp - the freebsd-drm host: the kernel's Intel GPU driver, i915 or xe, reached through the unix resolute's open, ioctl and mmap.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The GPU with no Mesa and no Vulkan between: these steps open the driver's render node, check its chip
;;;; against the build's model, make a context, allocate and map buffers, submit a batch buffer and wait.
;;;; They use core's device primitives (HOST-DEV-*, src/core/kmd.lisp; tools/ctil/resolute/unix) and the
;;;; structs, numbers and constants of kmd.lisp. The request numbers are Linux's (KMD-IOC's), fixed when the
;;;; description is lowered; on FreeBSD the unix resolute re-encodes each as sys/ioccom.h makes it ([FBSDIOC]:
;;;; the direction bits swapped, no argument as IOC_VOID; tools/ctil/resolute/unix/devioc.h).
;;;;
;;;; The driver is picked by its name (DRM_IOCTL_VERSION): the first render node whose driver is i915 or xe.
;;;; The steps are the same for both; each takes the driver's own ioctls:
;;;;
;;;;   (i915-drm-open d)           the first render node (renderD128 to renderD191) whose driver is i915 or xe:
;;;;                               1, or 0 (DRM-DRIVER: +DRM-I915+ or +DRM-XE+)
;;;;   (i915-drm-check-chip d)     the device id (i915: I915_PARAM_CHIPSET_ID; xe: DEVICE_QUERY's CONFIG) against
;;;;                               the model's :device-id: 1, or 0 with both named; then the chip's own counts of
;;;;                               subslices and EUs (DRM-SUBSLICES, DRM-EUS) in place of the model's
;;;;   (i915-drm-context d)        i915: a context (GEM_CONTEXT_CREATE_EXT, no extension), not recoverable
;;;;                               and bannable (CONTEXT_SETPARAM: a hang resets and bans it alone); xe: a VM, the system
;;;;                               memory's placement (DEVICE_QUERY's MEM_REGIONS), a queue on the render engine
;;;;                               (EXEC_QUEUE_CREATE) and a syncobj: 1, or 0
;;;;   (i915-drm-alloc d size)     a buffer (GEM_CREATE), mapped write-combined (GEM_MMAP_OFFSET, mmap), at a
;;;;                               GPU address of its own (xe: VM_BIND there, the model's :pat-wc, waited for):
;;;;                               its number from 0, or -1
;;;;   (i915-drm-alloc-rw d size)  the same for a buffer that the processor writes and reads: where an i915 shares its
;;;;                               last-level cache, one map for both, which the processor caches
;;;;   (i915-drm-read-map d bo)    the map to read through what the GPU wrote: the buffer's own where that is cached, else
;;;;                               a second one of the buffer, which the processor caches. A word read through a
;;;;                               write-combined map takes about 100 ns, for the processor caches none of it (a Kaby
;;;;                               Lake: 65,536 words in 6 ms, and in 0.06 cached)
;;;;   (i915-drm-uses-none d) (i915-drm-uses d bo mode)   what the next batches do with each buffer: +DRM-UNUSED+
;;;;                               (not given to them: an address in it is refused), +DRM-READ+ or +DRM-WRITTEN+, a
;;;;                               new buffer's. The driver orders two batches only where one writes what the
;;;;                               other uses
;;;;   (i915-drm-exec d bo dwords engine)  the DWORDS of buffer BO, checked (bcheck.lisp), run as a batch on ENGINE (i915:
;;;;                               I915_EXEC_RENDER, _BLT; xe: the queue's, the render engine), the buffers it
;;;;                               uses given to it (xe: all are bound in the VM): 1, or 0
;;;;   (i915-drm-wait d bo)        i915: GEM_WAIT on BO; xe: SYNCOBJ_WAIT on the batch's syncobj; one second at
;;;;                               most: 1, or 0
;;;;
;;;; What units share, with no copy (each is a unit: another GPU, another driver, the CPU):
;;;;   (i915-drm-import-user d addr size)   guest memory's data: the CPU's own pages as a buffer (GEM_USERPTR), in each
;;;;                               unit that uses them; nobody exports
;;;;   (i915-drm-alloc-shared d size) (i915-drm-export d bo) (i915-drm-import d fd size)   any other data: a buffer made
;;;;                               to be shared, given as a dma-buf's file descriptor (the caller closes it), taken by
;;;;                               the other unit. A buffer not made for it is refused
;;;;   (i915-drm-exec-fenced d bo dwords engine fence-in)   the order: a batch after a sync file (-1: none; several are
;;;;                               merged before: I915-DRM-FENCE-MERGE), giving the sync file of its end (the caller
;;;;                               closes both). Once it is signalled every unit sees what the batch wrote: a batch that
;;;;                               ends before its data cache is flushed is refused. The driver's own order between
;;;;                               batches that touch one buffer (its implicit fences) is not taken for shared ones: the
;;;;                               sync file is the order (a GPU with no shared last-level cache keeps it, for the CPU's
;;;;                               cache is flushed with it)
;;;;   (i915-drm-exec-file d bo dwords engine)   as I915-DRM-EXEC, and the sync file of its end for the CPU alone (the caller
;;;;                               closes it): i915's by the batch, xe's from the syncobj right after it, so that each batch
;;;;                               has its own. -1: the batch does not run. -2: it runs and the kernel gives no file, which
;;;;                               is said once, and the wait is I915-DRM-WAIT's
;;;;   (i915-drm-fence-ready fence)         is it signalled? 1, 0 not yet, or -errno; no wait
;;;;   (i915-drm-fence-wait fence)          the CPU waits for a sync file, any driver's, one second at most: 1, or 0 said
;;;; A way a unit does not have is refused with its reason, never done by a copy here: the planner prices the copy.
;;;;
;;;;   (i915-drm-close d)
;;;;
;;;; Every buffer is pinned at the address the steps give it (EXEC_OBJECT_PINNED, "softpin": buffer i at
;;;; the next free 16 MiB slot from 16 MiB on, below 4 GiB), so a batch names its addresses itself and no
;;;; relocation is made (I915_EXEC_NO_RELOC). The batch is the first object (I915_EXEC_BATCH_FIRST).
;;;; Sources ([MESAINTEL], MIT): include/drm-uapi/i915_drm.h (the structs, the flags; the context id in
;;;; execbuffer2's rsvd1, i915_execbuffer2_set_context_id), xe_drm.h (a batch ends at its
;;;; MI_BATCH_BUFFER_END, DRM_XE_EXEC names its address alone; a syncobj signalled when it is done), drm.h.
;;;;
;;;; Evaluated (ctil --eval), the reference kernel at the end of this file answers: it prints each ioctl with
;;;; the struct it was given and runs a batch's MI_STORE_DATA_IMM and MI_BATCH_BUFFER_END on the maps.

(in-package :isa.i915)

(defconstant +drm-device-id+ (model-prop (i915-model) :device-id) "the model's PCI device id")
(defconstant +drm-pat-wc+ (getf (find-model (i915-model)) :pat-wc #xFFFF)
  "the model's write-combined PAT index for xe's VM_BIND (FFFFh: the model has none, xe is refused)")
(defconstant +drm-model-subslices+ (getf (find-model (i915-model)) :num-subslices 0)
  "the model's subslices (0: the model does not give them)")
(defconstant +drm-model-eus+ (* +drm-model-subslices+ (getf (find-model (i915-model)) :max-eus-per-subslice 0))
  "the model's EUs with none fused off (0: the model does not give them)")
(defconstant +drm-i915+ 1 "DRM-DRIVER of the i915 driver")
(defconstant +drm-xe+ 2 "DRM-DRIVER of the xe driver")
(defconstant +drm-aux+ 1024 "the argument block's second struct (an xe query's data, an engine, a sync)")
(defconstant +drm-bos+ 32 "the buffers a device has at most: as many maps as the unix resolute keeps (DEV_MAPS)")
(defconstant +drm-slot+ #x1000000 "the GPU address space is given in slots of 16 MiB, the first left free")
(defconstant +drm-space+ #x100000000 "the end of the addresses given: 4 GiB (a base with an A32 offset reaches them)")
(defconstant +drm-unused+ 0 "DRM-USE: the batch is not given the buffer")
(defconstant +drm-read+ 1 "DRM-USE: the batch reads the buffer")
(defconstant +drm-written+ 2 "DRM-USE: the batch writes the buffer")

(defmacro drm-ioctl (name) (i915-ioctl-number name :linux))

;; a struct at BASE (its byte offset in the argument block)
(defmacro drm-put (base struct field value)
  (destructuring-bind (off bytes) (kmd-field struct field)
    (ecase bytes
      ;; a 16-bit field: its dword read, the half replaced
      (2 `(let ((at (logand (+ ,base ,off) #xFFFFFFFC)) (sh (* 8 (logand (+ ,base ,off) 2))))
            (host-dev-arg-set32 at (logior (logand (host-dev-arg-get32 at) (lognot (ash #xFFFF sh)))
                                           (ash (logand ,value #xFFFF) sh)))))
      (4 `(host-dev-arg-set32 (+ ,base ,off) ,value))
      (8 `(host-dev-arg-set64 (+ ,base ,off) ,value)))))

(defmacro drm-get (base struct field)
  (destructuring-bind (off bytes) (kmd-field struct field)
    (ecase bytes
      (2 `(ldb (byte 16 (* 8 (logand (+ ,base ,off) 2))) (host-dev-arg-get32 (logand (+ ,base ,off) #xFFFFFFFC))))
      (4 `(host-dev-arg-get32 (+ ,base ,off)))
      (8 `(host-dev-arg-get64 (+ ,base ,off))))))

(defstruct (i915-drm (:conc-name drm-))
  (fd -1 :type (signed-byte 32))
  (driver 0 :type (unsigned-byte 8))
  (ctx 0 :type (unsigned-byte 32))
  (vm 0 :type (unsigned-byte 32))
  (queue 0 :type (unsigned-byte 32))
  (sync 0 :type (unsigned-byte 32))
  (placement 0 :type (unsigned-byte 32))
  (chip 0 :type (unsigned-byte 32))
  ;; the model's, then the chip's own (DRM-TOPOLOGY): a part can have an EU fused off
  (subslices +drm-model-subslices+ :type (unsigned-byte 32))
  (eus +drm-model-eus+ :type (unsigned-byte 32))
  (nbos 0 :type (unsigned-byte 8))
  ;; the kernel's answer (DRM-FACTS): 1 where the GPU's writes go through the CPU's last-level cache
  (llc 0 :type (unsigned-byte 8))
  (next +drm-slot+ :type (unsigned-byte 64))   ; the next buffer's address
  ;; 1: the buffer is shared with another unit (made for it, another's, or the CPU's pages)
  (shared (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (32)))
  ;; 1: the batch checked last ends with writes still in the data cache (bcheck.lisp)
  (unflushed 0 :type (unsigned-byte 8))
  (size-said 0 :type (unsigned-byte 8))        ; 1: said that the system gives no dma-buf's size
  (no-file 0 :type (unsigned-byte 8))          ; 1: the kernel refused a batch's sync file, and that is said
  (use (make-array 32 :element-type '(unsigned-byte 8) :initial-element +drm-written+)
   :type (simple-array (unsigned-byte 8) (32)))
  (handle (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (32)))
  (gpu (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (32)))
  (bytes (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (32)))
  (map (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (32)))
  ;; the map to read through (I915-DRM-READ-MAP), 0 while nobody asked for one
  (rmap (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (32))))

(defun drm-say-failed (what e)
  "\"i915: WHAT: <strerror> (errno E)\""
  (declare (type (signed-byte 32) e))
  (host-write-string "i915: ")
  (host-write-string what)
  (host-write-string ": ")
  (host-dev-say-errno e)
  (host-write-string " (errno ")
  (host-write-dec e)
  (host-write-string ")")
  (host-newline))

(defun drm-driver-of (fd)
  "DRM_IOCTL_VERSION on FD: +DRM-I915+ or +DRM-XE+ when its driver is one (the name read into the block at
   256), else 0"
  (declare (type (signed-byte 32) fd))
  (host-dev-arg-clear)
  (drm-put 0 "drm_version" "name_len" 64)
  (drm-put 0 "drm_version" "name" (host-dev-arg-addr 256))
  (cond ((/= (host-dev-ioctl fd (drm-ioctl "DRM_IOCTL_VERSION")) 0) 0)
        ((= (host-dev-arg-is 256 "i915") 1) +drm-i915+)
        ((= (host-dev-arg-is 256 "xe") 1) +drm-xe+)
        (t 0)))

(defun i915-drm-open (d)
  "the first render node whose driver is i915 or xe: 1, or 0 with what was tried (the first refusal's error)"
  (declare (type i915-drm d))
  (let ((found 0) (first-error 0))
    (declare (type (signed-byte 32) first-error))
    (dotimes (i 64)
      (when (= found 0)
        (let ((fd (host-dev-open "/dev/dri/renderD" (+ 128 i))))
          (if (>= fd 0)
              (let ((k (drm-driver-of fd)))
                (if (/= k 0)
                    (setf (drm-fd d) fd (drm-driver d) k found 1)
                    (host-dev-close fd)))
              (when (and (= first-error 0) (/= fd -2)) (setq first-error (- fd)))))))
    (when (= found 0)
      (if (/= first-error 0)
          (drm-say-failed "no render node of the i915 or xe driver among /dev/dri/renderD128 to renderD191" first-error)
          (progn (host-write-string "i915: no render node of the i915 or xe driver among /dev/dri/renderD128 to renderD191")
                 (host-newline))))
    (when (and (= found 1) (= (drm-driver d) +drm-xe+) (= +drm-pat-wc+ #xFFFF))
      (host-write-string "i915: the driver is xe, and the build's model has no PAT index for it (:pat-wc)")
      (host-newline)
      (host-dev-close (drm-fd d))
      (setf (drm-fd d) -1 found 0))
    found))

(defun drm-xe-query (d query)
  "xe's DEVICE_QUERY of QUERY, its data at +DRM-AUX+ of the block (3 KiB at most): its size, or 0 and why"
  (declare (type i915-drm d) (type (unsigned-byte 32) query))
  (host-dev-arg-clear)
  (drm-put 0 "drm_xe_device_query" "query" query)
  (let ((rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_XE_DEVICE_QUERY"))) (size 0))
    (declare (type (signed-byte 32) rc) (type (unsigned-byte 32) size))
    (setq size (drm-get 0 "drm_xe_device_query" "size"))
    (cond ((< rc 0) (drm-say-failed "a device query" (- rc)) 0)
          ((or (= size 0) (> size 3072)) (host-write-string "i915: a device query of no size or over 3 KiB") (host-newline) 0)
          (t
           (drm-put 0 "drm_xe_device_query" "data" (host-dev-arg-addr +drm-aux+))
           (setq rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_XE_DEVICE_QUERY")))
           (if (< rc 0) (progn (drm-say-failed "a device query" (- rc)) 0) size)))))

(defun drm-param (d param)
  "i915: GETPARAM of PARAM, its value at 256 of the block: 0, or the refusal's negative error"
  (declare (type i915-drm d) (type (signed-byte 32) param))
  (host-dev-arg-clear)
  (drm-put 0 "drm_i915_getparam" "param" param)
  (drm-put 0 "drm_i915_getparam" "value" (host-dev-arg-addr 256))
  (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_I915_GETPARAM")))

(defun drm-count (d param what model)
  "i915: the chip's own count of WHAT (GETPARAM of PARAM), or MODEL's, said with the refusal"
  (declare (type i915-drm d) (type (signed-byte 32) param) (type string what) (type (unsigned-byte 32) model))
  (let ((rc (drm-param d param)))
    (declare (type (signed-byte 32) rc))
    (cond ((= rc 0) (host-dev-arg-get32 256))
          (t (drm-say-failed what (- rc))
             (host-write-string "i915: the model's count is taken: ")
             (host-write-udec model)
             (host-newline)
             model))))

(defun drm-facts (d)
  "what the kernel says of the memory: DRM-LLC (i915: I915_PARAM_HAS_LLC, 0 when it is refused, said: the cache is then
   cleaned and invalidated; xe keeps the caches coherent itself: 1)"
  (declare (type i915-drm d))
  (if (= (drm-driver d) +drm-xe+)
      (setf (drm-llc d) 1)
      (let ((rc (drm-param d (i915-kmd-const "I915_PARAM_HAS_LLC"))))
        (declare (type (signed-byte 32) rc))
        (if (< rc 0)
            (progn (drm-say-failed "whether the GPU shares the last-level cache (taken: it does not)" (- rc))
                   (setf (drm-llc d) 0))
            (setf (drm-llc d) (if (= (host-dev-arg-get32 256) 0) 0 1)))))
  nil)

(defun drm-topology (d)
  "the chip's own subslices and EUs in DRM-SUBSLICES and DRM-EUS (i915; the xe driver gives masks, not
   described here: the model's stay)"
  (declare (type i915-drm d))
  (when (= (drm-driver d) +drm-i915+)
    (setf (drm-subslices d) (drm-count d (i915-kmd-const "I915_PARAM_SUBSLICE_TOTAL") "the chip's subslices"
                                       +drm-model-subslices+)
          (drm-eus d) (drm-count d (i915-kmd-const "I915_PARAM_EU_TOTAL") "the chip's EUs" +drm-model-eus+)))
  nil)

(defun drm-chip-id (d)
  "the device id the driver reports (i915: I915_PARAM_CHIPSET_ID; xe: the low 16 bits of CONFIG's
   REV_AND_DEVICE_ID) in DRM-CHIP: 1, or 0 and why"
  (declare (type i915-drm d))
  (if (= (drm-driver d) +drm-xe+)
      (if (< (drm-xe-query d (i915-kmd-const "DRM_XE_DEVICE_QUERY_CONFIG")) 16)
          0
          (progn (setf (drm-chip d) (logand (host-dev-arg-get32 (+ +drm-aux+ (kmd-sizeof "drm_xe_query_config")
                                                                     (* 8 (i915-kmd-const "DRM_XE_QUERY_CONFIG_REV_AND_DEVICE_ID"))))
                                            #xFFFF))
                 1))
      (let ((rc (drm-param d (i915-kmd-const "I915_PARAM_CHIPSET_ID"))))
        (declare (type (signed-byte 32) rc))
        (setf (drm-chip d) (host-dev-arg-get32 256))
        (if (< rc 0) (progn (drm-say-failed "I915_PARAM_CHIPSET_ID" (- rc)) 0) 1))))

(defun i915-drm-check-chip (d)
  "the device id the driver reports against the model's: 1 when they agree, else 0 with both named"
  (declare (type i915-drm d))
  (let ((ok (drm-chip-id d)))
    (declare (type (unsigned-byte 32) ok))
    (cond ((= ok 0) 0)
          ((/= (drm-chip d) +drm-device-id+)
           (host-write-string "i915: the GPU is device ")
           (host-write-hex (drm-chip d) 4)
           (host-write-string ", the build's model ")
           (host-write-hex +drm-device-id+ 4)
           (host-newline)
           0)
          (t (drm-topology d) (drm-facts d) 1))))

(defun drm-xe-sysmem (d)
  "the placement bit of the system memory (MEM_REGIONS' first region of class SYSMEM) in DRM-PLACEMENT: 1, or
   0 and why"
  (declare (type i915-drm d))
  (when (= (drm-xe-query d (i915-kmd-const "DRM_XE_DEVICE_QUERY_MEM_REGIONS")) 0)
    (return-from drm-xe-sysmem 0))
  (let ((n (min 32 (drm-get +drm-aux+ "drm_xe_query_mem_regions" "num_mem_regions"))) (found 0))
    (declare (type (unsigned-byte 32) n found))
    (dotimes (k n)
      (let ((at (+ +drm-aux+ (kmd-sizeof "drm_xe_query_mem_regions") (* k (kmd-sizeof "drm_xe_mem_region")))))
        (when (and (= found 0) (= (drm-get at "drm_xe_mem_region" "mem_class") (i915-kmd-const "DRM_XE_MEM_REGION_CLASS_SYSMEM"))
                   (< (drm-get at "drm_xe_mem_region" "instance") 32))
          (setf (drm-placement d) (ash 1 (drm-get at "drm_xe_mem_region" "instance")) found 1))))
    (when (= found 0) (host-write-string "i915: xe reports no system memory region") (host-newline))
    found))

(defun drm-xe-context (d)
  "xe: a VM, the system memory's placement, a queue on render engine 0 of GT 0, a syncobj: 1, or 0 and why"
  (declare (type i915-drm d))
  (let ((rc 0))
    (declare (type (signed-byte 32) rc))
    (host-dev-arg-clear)
    (setq rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_XE_VM_CREATE")))
    (setf (drm-vm d) (drm-get 0 "drm_xe_vm_create" "vm_id"))
    (when (< rc 0) (drm-say-failed "a VM" (- rc)) (return-from drm-xe-context 0))
    (when (= (drm-xe-sysmem d) 0) (return-from drm-xe-context 0))
    (host-dev-arg-clear)
    (drm-put +drm-aux+ "drm_xe_engine_class_instance" "engine_class" (i915-kmd-const "DRM_XE_ENGINE_CLASS_RENDER"))
    (drm-put 0 "drm_xe_exec_queue_create" "width" 1)
    (drm-put 0 "drm_xe_exec_queue_create" "num_placements" 1)
    (drm-put 0 "drm_xe_exec_queue_create" "vm_id" (drm-vm d))
    (drm-put 0 "drm_xe_exec_queue_create" "instances" (host-dev-arg-addr +drm-aux+))
    (setq rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_XE_EXEC_QUEUE_CREATE")))
    (setf (drm-queue d) (drm-get 0 "drm_xe_exec_queue_create" "exec_queue_id"))
    (when (< rc 0) (drm-say-failed "a queue" (- rc)) (return-from drm-xe-context 0))
    (host-dev-arg-clear)
    (setq rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_SYNCOBJ_CREATE")))
    (setf (drm-sync d) (drm-get 0 "drm_syncobj_create" "handle"))
    (setf (drm-ctx d) (drm-queue d))
    (if (< rc 0) (progn (drm-say-failed "a syncobj" (- rc)) 0) 1)))

(defun drm-ctx-param (d param value)
  "i915: the context's PARAM set to VALUE (GEM_CONTEXT_SETPARAM): 1, or 0 and why"
  (declare (type i915-drm d) (type (unsigned-byte 64) param value))
  (host-dev-arg-clear)
  (drm-put 0 "drm_i915_gem_context_param" "ctx_id" (drm-ctx d))
  (drm-put 0 "drm_i915_gem_context_param" "param" param)
  (drm-put 0 "drm_i915_gem_context_param" "value" value)
  (let ((rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_I915_GEM_CONTEXT_SETPARAM"))))
    (declare (type (signed-byte 32) rc))
    (if (< rc 0) (progn (drm-say-failed "a context parameter" (- rc)) 0) 1)))

(defun i915-drm-context (d)
  "a context of its own (xe: a VM and a queue): 1, or 0 and why"
  (declare (type i915-drm d))
  (if (= (drm-driver d) +drm-xe+)
      (drm-xe-context d)
      (progn
        (host-dev-arg-clear)
        (let ((rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_I915_GEM_CONTEXT_CREATE_EXT"))))
          (declare (type (signed-byte 32) rc))
          (setf (drm-ctx d) (drm-get 0 "drm_i915_gem_context_create_ext" "ctx_id"))
          (cond ((< rc 0) (drm-say-failed "a context" (- rc)) 0)
                ;; a hang of a batch of ours resets this context only, which is then banned and not run again
                ((= (drm-ctx-param d (i915-kmd-const "I915_CONTEXT_PARAM_RECOVERABLE") 0) 0) 0)
                ((= (drm-ctx-param d (i915-kmd-const "I915_CONTEXT_PARAM_BANNABLE") 1) 0) 0)
                (t 1))))))

(defun drm-xe-sync-wait (d what)
  "xe: SYNCOBJ_WAIT on the syncobj, one second at most from now: 1, or 0 and why (WHAT waited for)"
  (declare (type i915-drm d) (type string what))
  (host-dev-arg-clear)
  (host-dev-arg-set32 +drm-aux+ (drm-sync d))
  (drm-put 0 "drm_syncobj_wait" "handles" (host-dev-arg-addr +drm-aux+))
  (drm-put 0 "drm_syncobj_wait" "count_handles" 1)
  (drm-put 0 "drm_syncobj_wait" "flags" (logior (i915-kmd-const "DRM_SYNCOBJ_WAIT_FLAGS_WAIT_ALL")
                                                (i915-kmd-const "DRM_SYNCOBJ_WAIT_FLAGS_WAIT_FOR_SUBMIT")))
  (drm-put 0 "drm_syncobj_wait" "timeout_nsec" (+ (host-dev-now-ns) 1000000000))
  (let ((rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_SYNCOBJ_WAIT"))))
    (declare (type (signed-byte 32) rc))
    (if (< rc 0) (progn (drm-say-failed what (- rc)) 0) 1)))

(defun drm-xe-sync-at (at)
  "the block's drm_xe_sync at AT: the syncobj, signalled"
  (declare (type (unsigned-byte 32) at))
  (drm-put at "drm_xe_sync" "type" (i915-kmd-const "DRM_XE_SYNC_TYPE_SYNCOBJ"))
  (drm-put at "drm_xe_sync" "flags" (i915-kmd-const "DRM_XE_SYNC_FLAG_SIGNAL")))

(defun drm-xe-bind (d i)
  "xe: buffer I bound in the VM at its address, write-combined (the model's PAT index), waited for: 1, or 0"
  (declare (type i915-drm d) (type (unsigned-byte 8) i))
  (host-dev-arg-clear)
  (drm-put +drm-aux+ "drm_xe_sync" "addr" (drm-sync d))
  (drm-xe-sync-at +drm-aux+)
  (drm-put 0 "drm_xe_vm_bind" "vm_id" (drm-vm d))
  (drm-put 0 "drm_xe_vm_bind" "num_binds" 1)
  (let ((b (kmd-off "drm_xe_vm_bind" "bind")))
    (drm-put b "drm_xe_vm_bind_op" "obj" (aref (drm-handle d) i))
    (drm-put b "drm_xe_vm_bind_op" "pat_index" +drm-pat-wc+)
    (drm-put b "drm_xe_vm_bind_op" "range" (aref (drm-bytes d) i))
    (drm-put b "drm_xe_vm_bind_op" "addr" (aref (drm-gpu d) i))
    (drm-put b "drm_xe_vm_bind_op" "op" (i915-kmd-const "DRM_XE_VM_BIND_OP_MAP")))
  (drm-put 0 "drm_xe_vm_bind" "num_syncs" 1)
  (drm-put 0 "drm_xe_vm_bind" "syncs" (host-dev-arg-addr +drm-aux+))
  (let ((rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_XE_VM_BIND"))))
    (declare (type (signed-byte 32) rc))
    (if (< rc 0) (progn (drm-say-failed "a bind" (- rc)) 0) (drm-xe-sync-wait d "the bind"))))

(defun drm-room (d size)
  "1 when the device takes one more buffer of SIZE bytes, else 0 with the value and the limit"
  (declare (type i915-drm d) (type (unsigned-byte 64) size))
  (cond ((>= (drm-nbos d) +drm-bos+)
         (host-write-string "i915: a buffer refused: the device has ")
         (host-write-udec (drm-nbos d))
         (host-write-string ", the most it takes")
         (host-newline)
         0)
        ((> size (- +drm-space+ (drm-next d)))
         (host-write-string "i915: a buffer refused: ")
         (host-write-udec size)
         (host-write-string " bytes, the addresses below 4 GiB have ")
         (host-write-udec (- +drm-space+ (drm-next d)))
         (host-write-string " left")
         (host-newline)
         0)
        (t 1)))

(defun drm-take (d handle size map shared)
  "the kernel's buffer HANDLE of SIZE bytes, mapped as MAP (0: not mapped), as the device's next: its number. At
   least a page is left free after it: an access past its end faults and does not reach the next buffer"
  (declare (type i915-drm d) (type (unsigned-byte 32) handle map) (type (unsigned-byte 64) size)
           (type (unsigned-byte 8) shared))
  (let ((i (drm-nbos d)))
    (declare (type (unsigned-byte 8) i))
    (setf (aref (drm-handle d) i) handle (aref (drm-bytes d) i) size (aref (drm-map d) i) map
          (aref (drm-gpu d) i) (drm-next d) (aref (drm-use d) i) +drm-written+ (aref (drm-shared d) i) shared
          (drm-nbos d) (1+ i)
          (drm-next d) (+ (drm-next d) (* +drm-slot+ (ceiling (+ size 4096) +drm-slot+))))
    i))

(defun i915-drm-alloc-mode (d size wb)
  "a buffer of SIZE bytes (a multiple of 4096), mapped write-combined (WB 0) or CPU-cached WRITEBACK (WB 1;
   use I915-DRM-SYNC-CACHE on non-LLC hosts): its number (from 0), or -1 and why"
  (declare (type i915-drm d) (type (unsigned-byte 64) size) (type (unsigned-byte 8) wb))
  (let ((i (drm-nbos d)) (rc 0) (offset 0))
    (declare (type (signed-byte 32) rc) (type (unsigned-byte 64) offset))
    (cond ((= (drm-room d size) 0) -1)
          (t
           (host-dev-arg-clear)
           (if (= (drm-driver d) +drm-xe+)
               (progn
                 ;; not private to the VM (vm_id 0): bound below
                 (drm-put 0 "drm_xe_gem_create" "size" size)
                 (drm-put 0 "drm_xe_gem_create" "placement" (drm-placement d))
                 (drm-put 0 "drm_xe_gem_create" "cpu_caching"
                          (if (= wb 1) (i915-kmd-const "DRM_XE_GEM_CPU_CACHING_WB")
                              (i915-kmd-const "DRM_XE_GEM_CPU_CACHING_WC")))
                 (setq rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_XE_GEM_CREATE")))
                 (setf (aref (drm-handle d) i) (drm-get 0 "drm_xe_gem_create" "handle"))
                 (when (= rc 0)
                   (host-dev-arg-clear)
                   (drm-put 0 "drm_xe_gem_mmap_offset" "handle" (aref (drm-handle d) i))
                   (setq rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_XE_GEM_MMAP_OFFSET")))
                   (setq offset (drm-get 0 "drm_xe_gem_mmap_offset" "offset"))))
               (progn
                 (drm-put 0 "drm_i915_gem_create" "size" size)
                 (setq rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_I915_GEM_CREATE")))
                 (setf (aref (drm-handle d) i) (drm-get 0 "drm_i915_gem_create" "handle"))
                 (when (= rc 0)
                   (host-dev-arg-clear)
                   (drm-put 0 "drm_i915_gem_mmap_offset" "handle" (aref (drm-handle d) i))
                   (drm-put 0 "drm_i915_gem_mmap_offset" "flags"
                            (if (= wb 1) (i915-kmd-const "I915_MMAP_OFFSET_WB")
                                (i915-kmd-const "I915_MMAP_OFFSET_WC")))
                   (setq rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_I915_GEM_MMAP_OFFSET")))
                   (setq offset (drm-get 0 "drm_i915_gem_mmap_offset" "offset")))))
           (if (< rc 0)
               (progn (drm-say-failed "a buffer" (- rc)) -1)
               (let ((m (host-dev-map (drm-fd d) offset size)))
                 (if (= m 0)
                     (progn (drm-say-failed "its mapping" (host-dev-errno)) -1)
                     (progn (drm-take d (aref (drm-handle d) i) size m 0)
                            (when (= wb 1) (setf (aref (drm-rmap d) i) m))   ; it is read through its own map
                            (if (and (= (drm-driver d) +drm-xe+) (= (drm-xe-bind d i) 0)) -1 i)))))))))

(defun i915-drm-alloc (d size)
  "a buffer of SIZE bytes (a multiple of 4096), mapped write-combined: its number (from 0), or -1 and why"
  (declare (type i915-drm d) (type (unsigned-byte 64) size))
  (i915-drm-alloc-mode d size 0))

(defun i915-drm-alloc-wb (d size)
  "a buffer of SIZE bytes (a multiple of 4096), mapped CPU-cached WRITEBACK: its number (from 0), or -1"
  (declare (type i915-drm d) (type (unsigned-byte 64) size))
  (i915-drm-alloc-mode d size 1))

(defun i915-drm-alloc-rw (d size)
  "a buffer of SIZE bytes that the processor both writes and reads: its number (from 0), or -1. Where an i915 shares the
   processor's last-level cache (DRM-LLC 1) its one map is cached: the GPU sees what is written there, and no page has
   two memory types, which Intel does not support (the software developer's manual, volume 3, Programming the PAT: a
   write-combined page must never be aliased to a cacheable one, since such writes may not check the caches). Else as
   I915-DRM-ALLOC, and I915-DRM-READ-MAP. xe too: DRM-XE-BIND's PAT index is write-combined, and xe_drm.h has the kernel
   refuse that for a cached buffer"
  (declare (type i915-drm d) (type (unsigned-byte 64) size))
  (i915-drm-alloc-mode d size (if (and (= (drm-driver d) +drm-i915+) (= (drm-llc d) 1)) 1 0)))

(defun i915-drm-read-map (d bo)
  "the map of buffer BO for the processor's reading: cached, made when it is first asked for; the buffer's own where
   that is cached (I915-DRM-ALLOC-RW, I915-DRM-ALLOC-WB) or there is no other (xe, whose buffers have one kind of
   map; a kernel that refuses it, which is said once). What the processor writes goes through the buffer's own map.
   Where the GPU does not share the processor's last-level cache (DRM-LLC 0), I915-DRM-SYNC-CACHE with 2 comes before
   each reading"
  (declare (type i915-drm d) (type (unsigned-byte 8) bo))
  (when (/= (aref (drm-rmap d) bo) 0) (return-from i915-drm-read-map (aref (drm-rmap d) bo)))
  (let ((m (aref (drm-map d) bo)))
    (declare (type (unsigned-byte 32) m))
    (when (and (/= m 0) (= (drm-driver d) +drm-i915+))
      (host-dev-arg-clear)
      (drm-put 0 "drm_i915_gem_mmap_offset" "handle" (aref (drm-handle d) bo))
      (drm-put 0 "drm_i915_gem_mmap_offset" "flags" (i915-kmd-const "I915_MMAP_OFFSET_WB"))
      (let ((rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_I915_GEM_MMAP_OFFSET"))) (c 0))
        (declare (type (signed-byte 32) rc) (type (unsigned-byte 32) c))
        (when (= rc 0)
          (setq c (host-dev-map (drm-fd d) (drm-get 0 "drm_i915_gem_mmap_offset" "offset") (aref (drm-bytes d) bo))))
        (if (= c 0)
            (drm-say-failed "a cached map to read through" (if (< rc 0) (- rc) (host-dev-errno)))
            (setq m c))))
    (setf (aref (drm-rmap d) bo) m)))

(defun i915-drm-sync-cache (d bo op)
  "PR 9 non-coherent cache maintenance on buffer BO: OP 1 clean (CPU writes -> GPU via GEM_SET_DOMAIN GTT),
   OP 2 invalidate (GPU writes -> CPU via GEM_SET_DOMAIN CPU). No-op on xe (VM_BIND coherent) -> 1 or 0"
  (declare (type i915-drm d) (type (unsigned-byte 8) bo op))
  (when (= (drm-driver d) +drm-xe+)
    (return-from i915-drm-sync-cache 1))
  (host-dev-arg-clear)
  (drm-put 0 "drm_i915_gem_set_domain" "handle" (aref (drm-handle d) bo))
  (if (= op 1)
      (progn
        (drm-put 0 "drm_i915_gem_set_domain" "read_domains" (i915-kmd-const "I915_GEM_DOMAIN_GTT"))
        (drm-put 0 "drm_i915_gem_set_domain" "write_domain" 0))
      (progn
        (drm-put 0 "drm_i915_gem_set_domain" "read_domains" (i915-kmd-const "I915_GEM_DOMAIN_CPU"))
        (drm-put 0 "drm_i915_gem_set_domain" "write_domain" 0)))
  (let ((rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_I915_GEM_SET_DOMAIN"))))
    (declare (type (signed-byte 32) rc))
    (if (< rc 0) (progn (drm-say-failed "cache domain sync" (- rc)) 0) 1)))

(defun i915-drm-uses-none (d)
  "no buffer is given to the next batches, until I915-DRM-USES says so"
  (declare (type i915-drm d))
  (dotimes (i +drm-bos+) (setf (aref (drm-use d) i) +drm-unused+))
  nil)

(defun i915-drm-uses (d bo mode)
  "the next batches do MODE with buffer BO: +DRM-UNUSED+, +DRM-READ+ or +DRM-WRITTEN+"
  (declare (type i915-drm d) (type (unsigned-byte 8) bo mode))
  (setf (aref (drm-use d) bo) mode)
  nil)

(defun drm-object (d i k flags)
  "object K of the block's list at 256 (56 bytes each): buffer I, pinned at its address, with FLAGS"
  (declare (type i915-drm d) (type (unsigned-byte 8) i) (type (unsigned-byte 32) k) (type (unsigned-byte 64) flags))
  (let ((at (+ 256 (* k (kmd-sizeof "drm_i915_gem_exec_object2")))))
    (drm-put at "drm_i915_gem_exec_object2" "handle" (aref (drm-handle d) i))
    (drm-put at "drm_i915_gem_exec_object2" "offset" (aref (drm-gpu d) i))
    (drm-put at "drm_i915_gem_exec_object2" "flags" (logior (i915-kmd-const "EXEC_OBJECT_PINNED") flags))))

(defun drm-xe-exec (d bo)
  "xe: buffer BO's batch run on the queue (it ends at its MI_BATCH_BUFFER_END), the syncobj signalled when
   done: 1, or 0 and why"
  (declare (type i915-drm d) (type (unsigned-byte 8) bo))
  (host-dev-arg-clear)
  (drm-put +drm-aux+ "drm_xe_sync" "addr" (drm-sync d))
  (drm-xe-sync-at +drm-aux+)
  (drm-put 0 "drm_xe_exec" "exec_queue_id" (drm-queue d))
  (drm-put 0 "drm_xe_exec" "num_syncs" 1)
  (drm-put 0 "drm_xe_exec" "syncs" (host-dev-arg-addr +drm-aux+))
  (drm-put 0 "drm_xe_exec" "address" (aref (drm-gpu d) bo))
  (drm-put 0 "drm_xe_exec" "num_batch_buffer" 1)
  (let ((rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_XE_EXEC"))))
    (declare (type (signed-byte 32) rc))
    (if (< rc 0) (progn (drm-say-failed "the batch" (- rc)) 0) 1)))

(defun drm-exec (d bo dwords engine fence-in fence-out)
  "DWORDS of buffer BO run as a batch on ENGINE after the sync file FENCE-IN is signalled (-1: none), with the
   buffers it uses (I915-DRM-USES) pinned: 0, or with FENCE-OUT 1 the sync file of its end; -1 and why. The
   objects at 256 of the block (56 bytes each), BO first; execbuffer2 at 0"
  (declare (type i915-drm d) (type (unsigned-byte 8) bo fence-out) (type (unsigned-byte 32) dwords engine)
           (type (signed-byte 32) fence-in))
  (host-dev-arg-clear)
  (drm-object d bo 0 0)
  (let ((k 1))
    (declare (type (unsigned-byte 32) k))
    (dotimes (i (drm-nbos d))
      (when (and (/= i bo) (/= (aref (drm-use d) i) +drm-unused+))
        (drm-object d i k (logior (if (= (aref (drm-use d) i) +drm-written+) (i915-kmd-const "EXEC_OBJECT_WRITE") 0)
                                  ;; the driver then flushes no CPU cache for it either: only where it is shared
                                  (if (and (= (aref (drm-shared d) i) 1) (= (drm-llc d) 1))
                                      (i915-kmd-const "EXEC_OBJECT_ASYNC")
                                      0)))
        (setq k (1+ k))))
    (drm-put 0 "drm_i915_gem_execbuffer2" "buffers_ptr" (host-dev-arg-addr 256))
    (drm-put 0 "drm_i915_gem_execbuffer2" "buffer_count" k)
    (drm-put 0 "drm_i915_gem_execbuffer2" "batch_len" (* 4 dwords))
    (drm-put 0 "drm_i915_gem_execbuffer2" "flags"
             (logior engine (i915-kmd-const "I915_EXEC_NO_RELOC") (i915-kmd-const "I915_EXEC_BATCH_FIRST")
                     (if (>= fence-in 0) (i915-kmd-const "I915_EXEC_FENCE_IN") 0)
                     (if (= fence-out 1) (i915-kmd-const "I915_EXEC_FENCE_OUT") 0)))
    (drm-put 0 "drm_i915_gem_execbuffer2" "rsvd1" (drm-ctx d))
    (when (>= fence-in 0)
      (drm-put 0 "drm_i915_gem_execbuffer2" "rsvd2" (wrap 32 fence-in))))
  ;; the fence comes back in the struct: the request that the kernel writes (_WR)
  (let ((rc (if (= fence-out 1)
                (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_I915_GEM_EXECBUFFER2_WR"))
                (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_I915_GEM_EXECBUFFER2")))))
    (declare (type (signed-byte 32) rc))
    (cond ((< rc 0) (drm-say-failed "the batch" (- rc)) -1)
          ((= fence-out 1) (sext 32 (ldb (byte 32 32) (drm-get 0 "drm_i915_gem_execbuffer2" "rsvd2"))))
          (t 0))))

(defun i915-drm-exec (d bo dwords engine)
  "DWORDS of buffer BO run as a batch on ENGINE with the buffers it uses (I915-DRM-USES): 1, or 0 and why. On
   xe, the queue's engine"
  (declare (type i915-drm d) (type (unsigned-byte 8) bo) (type (unsigned-byte 32) dwords engine))
  ;; no batch reaches the driver unchecked (bcheck.lisp)
  (cond ((= (i915-batch-check d bo dwords) 0) 0)
        ((= (drm-driver d) +drm-xe+) (drm-xe-exec d bo))
        ((< (drm-exec d bo dwords engine -1 0) 0) 0)
        (t 1)))

(defun i915-drm-exec-fenced (d bo dwords engine fence-in)
  "as I915-DRM-EXEC, after the sync file FENCE-IN is signalled (-1: none): the sync file of the batch's end, which
   any driver's work or the screen's flip can wait for (the caller closes both: HOST-DEV-CLOSE), or -1 and why"
  (declare (type i915-drm d) (type (unsigned-byte 8) bo) (type (unsigned-byte 32) dwords engine)
           (type (signed-byte 32) fence-in))
  (cond ((= (drm-only-i915 d "a sync file") 0) -1)
        ((= (i915-batch-check d bo dwords) 0) -1)
        ((= (drm-unflushed d) 1)
         (host-write-string "i915: a batch's sync file refused: the batch ends with writes in the data cache (no DC flush after its last dispatch)")
         (host-newline)
         -1)
        (t (drm-exec d bo dwords engine fence-in 1))))

(defun drm-no-sync-file (d)
  "the kernel gives no sync file: said once -> -2"
  (declare (type i915-drm d))
  (when (= (drm-no-file d) 0)
    (setf (drm-no-file d) 1)
    (host-write-string "i915: no sync file of a batch from this kernel: its end is waited for in the driver")
    (host-newline))
  -2)

(defun drm-xe-sync-file (d)
  "xe: what the syncobj stands for now, the batch given last, as a sync file of its own (SYNCOBJ_HANDLE_TO_FD), or -2"
  (declare (type i915-drm d))
  (when (= (drm-no-file d) 1) (return-from drm-xe-sync-file -2))
  (host-dev-arg-clear)
  (drm-put 0 "drm_syncobj_handle" "handle" (drm-sync d))
  (drm-put 0 "drm_syncobj_handle" "flags" (i915-kmd-const "DRM_SYNCOBJ_HANDLE_TO_FD_FLAGS_EXPORT_SYNC_FILE"))
  (let ((rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_SYNCOBJ_HANDLE_TO_FD"))))
    (declare (type (signed-byte 32) rc))
    (cond ((< rc 0) (drm-say-failed "a batch's sync file" (- rc)) (drm-no-sync-file d))
          (t (sext 32 (drm-get 0 "drm_syncobj_handle" "fd"))))))

(defun i915-drm-exec-file (d bo dwords engine)
  "DWORDS of buffer BO run as I915-DRM-EXEC does -> the sync file of the batch's end (the caller closes it), -1 when the
   batch does not run, and why, or -2 when it runs and there is no file (I915-DRM-WAIT then)"
  (declare (type i915-drm d) (type (unsigned-byte 8) bo) (type (unsigned-byte 32) dwords engine))
  (cond ((= (i915-batch-check d bo dwords) 0) -1)
        ((= (drm-driver d) +drm-xe+) (if (= (drm-xe-exec d bo) 0) -1 (drm-xe-sync-file d)))
        ((= (drm-no-file d) 1) (if (< (drm-exec d bo dwords engine -1 0) 0) -1 -2))
        (t (let ((fence (drm-exec d bo dwords engine -1 1)))
             (declare (type (signed-byte 32) fence))
             ;; refused with the file asked for: the batch alone says which of the two it was
             (cond ((>= fence 0) fence)
                   ((< (drm-exec d bo dwords engine -1 0) 0) -1)
                   (t (drm-no-sync-file d)))))))

;; Three host primitives beside core's (src/core/kmd.lisp), whose file every plan search reads: tools/ctil/resolute/unix
;;   (host-dev-fence-ready fd)   HOST-DEV-FENCE-WAIT that does not wait: 1 signalled, 0 not yet, or -errno
;;   (host-dev-watch fd)         the run loop's one wait between two frames wakes when the sync file FD is signalled, once, and
;;                               runs the kit's entry PRESENT-LOOK -> 1; 0: this run has no such wait, or it takes no more or
;;                               not this kind
;;   (host-dev-unwatch fd)       before FD is closed
(defvar *drm-ref-late* nil "a function of a sync file: true when a look at it finds its batch still running, on the reference kernel")
(defhost host-dev-fence-ready ((fd (signed-byte 32))) (signed-byte 32)
  (cond ((< fd 0) -9) ((and *drm-ref-late* (funcall *drm-ref-late* fd)) 0) (t 1)))
(defhost host-dev-watch ((fd (signed-byte 32))) (unsigned-byte 32) (declare (ignore fd)) 0)
(defhost host-dev-unwatch ((fd (signed-byte 32))) nil (declare (ignore fd)) nil)

(defun i915-drm-fence-ready (fence)
  "is the sync file FENCE signalled? 1, 0 not yet, or -errno; it does not wait"
  (declare (type (signed-byte 32) fence))
  (host-dev-fence-ready fence))

(defun i915-drm-fence-wait (fence)
  "the CPU waits for the sync file FENCE, any driver's, one second at most: 1, or 0 and why"
  (declare (type (signed-byte 32) fence))
  (let ((r (host-dev-fence-wait fence (+ (host-dev-now-ns) 1000000000))))
    (declare (type (signed-byte 32) r))
    (cond ((= r 1) 1)
          ((= r 0) (host-write-string "i915: a sync file is not signalled after one second") (host-newline) 0)
          (t (drm-say-failed "a sync file's wait" (- r)) 0))))

;;; ---- memory and buffers shared, with no copy ---------------------------------------------------------------

(defun drm-only-i915 (d what)
  "1 on the i915 driver; on xe 0, WHAT refused: its way is not described yet"
  (declare (type i915-drm d) (type string what))
  (cond ((= (drm-driver d) +drm-i915+) 1)
        (t (host-write-string "i915: ")
           (host-write-string what)
           (host-write-string ": not described for the xe driver yet")
           (host-newline)
           0)))

(defun i915-drm-import-user (d addr size)
  "the SIZE bytes of the CPU's memory at ADDR (both multiples of 4096) as a buffer, the pages themselves (GEM_USERPTR,
   the range probed where the kernel can): its number, or -1 and why. It has no map: the CPU has the memory"
  (declare (type i915-drm d) (type (unsigned-byte 64) addr size))
  (when (= (drm-only-i915 d "user pages") 0) (return-from i915-drm-import-user -1))
  (when (or (= size 0) (/= (logand (logior addr size) 4095) 0))
    (host-write-string "i915: user pages refused: ")
    (host-write-udec size)
    (host-write-string " bytes at ")
    (host-write-hex addr 12)
    (host-write-string ", not whole pages of 4096")
    (host-newline)
    (return-from i915-drm-import-user -1))
  (when (= (drm-room d size) 0) (return-from i915-drm-import-user -1))
  (let ((probe (if (and (= (drm-param d (i915-kmd-const "I915_PARAM_HAS_USERPTR_PROBE")) 0) (/= (host-dev-arg-get32 256) 0))
                   (i915-kmd-const "I915_USERPTR_PROBE")
                   0))
        (rc 0))
    (declare (type (unsigned-byte 32) probe) (type (signed-byte 32) rc))
    (host-dev-arg-clear)
    (drm-put 0 "drm_i915_gem_userptr" "user_ptr" addr)
    (drm-put 0 "drm_i915_gem_userptr" "user_size" size)
    (drm-put 0 "drm_i915_gem_userptr" "flags" probe)
    (setq rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_I915_GEM_USERPTR")))
    (if (< rc 0)
        (progn (drm-say-failed "user pages" (- rc)) -1)
        (drm-take d (drm-get 0 "drm_i915_gem_userptr" "handle") size 0 1))))

(defun i915-drm-alloc-shared (d size)
  "a buffer of SIZE bytes made to be shared (I915-DRM-EXPORT), in the system's memory, mapped write-combined: its
   number, or -1 and why"
  (declare (type i915-drm d) (type (unsigned-byte 64) size))
  (when (= (drm-only-i915 d "a shared buffer") 0) (return-from i915-drm-alloc-shared -1))
  (let ((i (i915-drm-alloc d size)))
    (declare (type (signed-byte 32) i))
    (when (>= i 0) (setf (aref (drm-shared d) i) 1))
    i))

(defun i915-drm-export (d bo)
  "buffer BO, made by I915-DRM-ALLOC-SHARED, as a dma-buf, which another device's driver imports: its file
   descriptor (the caller closes it), or -1 and why"
  (declare (type i915-drm d) (type (unsigned-byte 8) bo))
  (when (= (aref (drm-shared d) bo) 0)
    (host-write-string "i915: a dma-buf refused: buffer ")
    (host-write-udec bo)
    (host-write-string " was not made to be shared")
    (host-newline)
    (return-from i915-drm-export -1))
  (host-dev-arg-clear)
  (drm-put 0 "drm_prime_handle" "handle" (aref (drm-handle d) bo))
  (drm-put 0 "drm_prime_handle" "flags" (logior (i915-kmd-const "DRM_CLOEXEC") (i915-kmd-const "DRM_RDWR")))
  (let ((rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_PRIME_HANDLE_TO_FD"))))
    (declare (type (signed-byte 32) rc))
    (if (< rc 0)
        (progn (drm-say-failed "a buffer's dma-buf" (- rc)) -1)
        (sext 32 (drm-get 0 "drm_prime_handle" "fd")))))

(defun drm-size-right (d fd size)
  "1 when the dma-buf FD has SIZE bytes, else 0 with both said: past its pages a batch would fault, short of them the
   kernel would map it into the next buffer. Where the system gives no size, that is said once and SIZE taken"
  (declare (type i915-drm d) (type (signed-byte 32) fd) (type (unsigned-byte 64) size))
  (let ((n (host-dev-fd-size fd)))
    (declare (type (signed-byte 64) n))
    (cond ((and (>= n 0) (= n size)) 1)
          ((>= n 0)
           (host-write-string "i915: a dma-buf refused: it has ")
           (host-write-udec (wrap 64 n))
           (host-write-string " bytes, not the ")
           (host-write-udec size)
           (host-write-string " given")
           (host-newline)
           0)
          ;; no such descriptor (EBADF): not a system without the answer
          ((= n -9) (drm-say-failed "a dma-buf" 9) 0)
          (t (when (= (drm-size-said d) 0)
               (setf (drm-size-said d) 1)
               (drm-say-failed "the system gives no dma-buf's size, the giver's is taken" (wrap 31 (- n))))
             1))))

(defun i915-drm-import (d fd size)
  "the dma-buf FD of SIZE bytes, another device's buffer, as a buffer: its number, or -1 and why. One this device has
   already (imported before, or its own) is the number it has: the kernel gives the same handle and counts it once. A
   new one has no map: the device that made it has one"
  (declare (type i915-drm d) (type (signed-byte 32) fd) (type (unsigned-byte 64) size))
  (when (or (= (drm-only-i915 d "a dma-buf") 0) (= (drm-size-right d fd size) 0)) (return-from i915-drm-import -1))
  (host-dev-arg-clear)
  (drm-put 0 "drm_prime_handle" "fd" (wrap 32 fd))
  (let ((rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_PRIME_FD_TO_HANDLE"))) (handle 0))
    (declare (type (signed-byte 32) rc) (type (unsigned-byte 32) handle))
    (when (< rc 0) (drm-say-failed "a dma-buf" (- rc)) (return-from i915-drm-import -1))
    (setq handle (drm-get 0 "drm_prime_handle" "handle"))
    (dotimes (i (drm-nbos d))
      (when (= (aref (drm-handle d) i) handle) (return-from i915-drm-import i)))
    (if (= (drm-room d size) 1)
        (drm-take d handle size 0 1)
        ;; not kept: the handle the kernel made is closed
        (progn (host-dev-arg-clear)
               (drm-put 0 "drm_gem_close" "handle" handle)
               (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_GEM_CLOSE"))
               -1))))

(defun i915-drm-fence-merge (a b)
  "a sync file signalled once A and B are, any drivers': a batch waits for one, and may depend on two units. The
   caller closes all three. -1 and why when there is none"
  (declare (type (signed-byte 32) a b))
  (let ((f (host-dev-fence-merge a b)))
    (declare (type (signed-byte 32) f))
    (if (< f 0) (progn (drm-say-failed "two sync files' merge" (- f)) -1) f)))

(defun i915-drm-wait (d bo)
  "wait for buffer BO's work, at most one second: 1, or 0 and why"
  (declare (type i915-drm d) (type (unsigned-byte 8) bo))
  (when (= (drm-driver d) +drm-xe+)
    (return-from i915-drm-wait (drm-xe-sync-wait d "the wait")))
  (host-dev-arg-clear)
  (drm-put 0 "drm_i915_gem_wait" "bo_handle" (aref (drm-handle d) bo))
  (drm-put 0 "drm_i915_gem_wait" "timeout_ns" 1000000000)
  (let ((rc (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_I915_GEM_WAIT"))))
    (declare (type (signed-byte 32) rc))
    (if (< rc 0) (progn (drm-say-failed "the wait" (- rc)) 0) 1)))

(defun i915-drm-close (d)
  "every map unmapped, every buffer closed, the node closed"
  (declare (type i915-drm d))
  (dotimes (i (drm-nbos d))
    (host-dev-unmap (aref (drm-map d) i))
    (unless (or (= (aref (drm-rmap d) i) 0) (= (aref (drm-rmap d) i) (aref (drm-map d) i)))
      (host-dev-unmap (aref (drm-rmap d) i)))
    (setf (aref (drm-rmap d) i) 0)
    (host-dev-arg-clear)
    (drm-put 0 "drm_gem_close" "handle" (aref (drm-handle d) i))
    (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_GEM_CLOSE")))
  (setf (drm-nbos d) 0 (drm-next d) +drm-slot+)
  (when (and (= (drm-driver d) +drm-xe+) (>= (drm-fd d) 0))
    (host-dev-arg-clear)
    (drm-put 0 "drm_syncobj_destroy" "handle" (drm-sync d))
    (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_SYNCOBJ_DESTROY"))
    (host-dev-arg-clear)
    (drm-put 0 "drm_xe_exec_queue_destroy" "exec_queue_id" (drm-queue d))
    (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_XE_EXEC_QUEUE_DESTROY"))
    (host-dev-arg-clear)
    (drm-put 0 "drm_xe_vm_destroy" "vm_id" (drm-vm d))
    (host-dev-ioctl (drm-fd d) (drm-ioctl "DRM_IOCTL_XE_VM_DESTROY")))
  (when (>= (drm-fd d) 0) (host-dev-close (drm-fd d)) (setf (drm-fd d) -1))
  nil)

;;; ---- the reference kernel (ctil --eval) ---------------------------------------------------------------
;;;
;;; core's DEV-REF-OPEN and DEV-REF-IOCTL defined again: renderD128 is the node of *DRM-REF-DRIVER* ("i915" or
;;; "xe") on the model's device (or *DRM-REF-CHIP*'s), the others absent; each ioctl is printed with its struct and answered with
;;; fixed handles; a buffer's mmap offset is its handle times 1 MiB; a batch runs MI_STORE_DATA_IMM (to a
;;; pinned or bound buffer) and ends at MI_BATCH_BUFFER_END; the commands of *DRM-REF-STATE* are printed and
;;; kept, and GPGPU_WALKER's threads run on the EU guest where the model has one (euexec.lisp, gen 9); any
;;; other command refused. On xe a bind's PAT
;;; index must be the model's, a wait's absolute timeout later than the clock.

(defvar *drm-trace* t "print each reference ioctl")
(defvar *drm-ref-handles* 0)
(defvar *drm-ref-sync-clean* 0 "reference count of GEM_SET_DOMAIN clean (GTT) ioctls")
(defvar *drm-ref-sync-inv* 0 "reference count of GEM_SET_DOMAIN invalidate (CPU) ioctls")
(defvar *drm-ref-alloc-wb* 0 "reference count of WB mmap_offset allocations")
(defvar *drm-ref-alloc-wc* 0 "reference count of WC mmap_offset allocations")
(defvar *drm-ref-driver* "i915" "the reference node's driver")
(defvar *drm-ref-chip* 0 "the device id the reference node reports: 0 the model's own, else another device's")
(defvar *drm-ref-subslices* nil "the subslices the reference i915 node reports: nil the model's, a negative number a refusal's errno")
(defvar *drm-ref-eus* nil "its EUs, the same")
(defvar *drm-ref-llc* nil "1 or 0, whether it shares the CPU's last-level cache, the same")
(defvar *drm-ref-objects* nil "the last batch's buffers: ((handle . flags) ...), the batch first")
(defvar *drm-ref-user* nil "((handle address . size) ...): the buffers that are guest memory's own pages")
(defvar *drm-ref-same* nil "((handle . another's) ...): the buffers imported from a dma-buf")
(defvar *drm-ref-files* nil "((handle . fd) ...): the buffers that live, each in the open file it was made for")
(defvar *drm-ref-no-file* nil "true: the reference kernel gives no sync file with a batch or of a syncobj")
(defvar *drm-ref-no-size* nil "true: the reference system gives no dma-buf's size")
(defvar *drm-ref-fds* nil "((fd . handle) ...) the dma-bufs, ((fd . :fence) ...) the sync files, given so far")
(defvar *drm-ref-binds* nil "xe: ((address . handle) ...), the VM's binds")
(defvar *drm-ref-state* '("PIPE_CONTROL" "PIPELINE_SELECT" "STATE_BASE_ADDRESS" "MEDIA_VFE_STATE" "MEDIA_CURBE_LOAD"
                          "MEDIA_INTERFACE_DESCRIPTOR_LOAD" "GPGPU_WALKER" "MEDIA_STATE_FLUSH")
  "the commands the reference reads (printed, their length checked): state and dispatches")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun drm-ioctl-named (request)
    (or (find request *i915-ioctls* :key (lambda (i) (i915-ioctl-number (first i) :linux)))
        (error "the reference kernel has no ioctl ~8,'0X" request)))
  (defun drm-trace-struct (base struct)
    (format t "~{ ~{~A=~X~}~}" (mapcar (lambda (f) (list (first f) (dev-ref-get (+ base (second f)) (min 8 (third f)))))
                                      (fourth (kmd-struct struct)))))
  (defun drm-ref-chip ()
    "the device id the reference node reports (*DRM-REF-CHIP*, 0 the model's)"
    (if (= *drm-ref-chip* 0) (model-prop (i915-model) :device-id) *drm-ref-chip*))
  (defun drm-ref-map-of (handle)
    "the reference map of the buffer HANDLE (its mmap offset handle * 1 MiB): one imported is the one exported"
    (setq handle (or (cdr (assoc handle *drm-ref-same*)) handle))
    (or (find (* handle #x100000) *dev-maps* :key #'second) (error "buffer ~D is not mapped" handle)))
  (defun drm-ref-bytes (handle)
    "the buffer HANDLE's bytes; guest memory's own pages are copied here for the batch's run (DRM-REF-USER-BACK)"
    (let ((u (cdr (assoc handle *drm-ref-user*))))
      (if u
          (let ((b (make-array (cdr u) :element-type '(unsigned-byte 8))))
            (dotimes (i (cdr u) b) (setf (aref b i) (mem-read 8 (wrap 32 (+ (- (car u) +dev-guest-base+) i))))))
          (cddr (drm-ref-map-of handle)))))
  (defun drm-ref-user-back (handle flags bytes)
    "after a batch: BYTES back into the guest pages of HANDLE; changed though the batch was given them to read: an error"
    (let ((u (cdr (assoc handle *drm-ref-user*))))
      (when u
        (dotimes (i (cdr u))
          (let ((ea (wrap 32 (+ (- (car u) +dev-guest-base+) i))))
            (unless (= (aref bytes i) (mem-read 8 ea))
              (unless (logtest flags (i915-kmd-constant "EXEC_OBJECT_WRITE"))
                (error "a batch wrote buffer ~D, given to it to read" handle))
              (mem-write 8 ea (aref bytes i))))))))
  (defun drm-ref-root (handle)
    "the buffer that HANDLE is: one imported is the one exported"
    (or (cdr (assoc handle *drm-ref-same*)) handle))
  (defun drm-ref-new-handle (fd)
    "a new handle in the open file FD"
    (incf *drm-ref-handles*)
    (push (cons *drm-ref-handles* fd) *drm-ref-files*)
    *drm-ref-handles*)
  (defun drm-ref-fd (what)
    "a new file descriptor for WHAT (a buffer's handle, or :fence)"
    (let ((fd (+ 100 (length *drm-ref-fds*)))) (push (cons fd what) *drm-ref-fds*) fd))
  (defun drm-ref-run (batch objects)
    "run BATCH's bytes as a batch buffer; OBJECTS ((gpu . bytes) ...) the pinned buffers"
    (let ((at 0) (state nil))
      (labels ((dw (n) (let ((v 0)) (dotimes (i 4 v) (setq v (logior v (ash (aref batch (+ at (* 4 n) i)) (* 8 i)))))))
               (store (addr v)
                 (let ((o (find-if (lambda (o) (and (>= addr (car o)) (< addr (+ (car o) (length (cdr o)))))) objects)))
                   (unless o (error "MI_STORE_DATA_IMM to ~X, in no buffer given" addr))
                   (dotimes (i 4) (setf (aref (cdr o) (+ (- addr (car o)) i)) (ldb (byte 8 (* 8 i)) v))))))
        (loop
          (let* ((w (dw 0)) (names (i915-cmd-of w "render")))
            (cond ((member "MI_BATCH_BUFFER_END" names :test #'string=)
                   (when *drm-trace* (format t "  MI_BATCH_BUFFER_END~%"))
                   (return))
                  ((member "MI_NOOP" names :test #'string=) (incf at 4))
                  ((member "MI_STORE_DATA_IMM" names :test #'string=)
                   ;; "Store Qword" (bit 21): the "Immediate Data" whole, a qword at an 8-aligned address
                   (let ((addr (logior (logand (dw 1) #xFFFFFFFC) (ash (logand (dw 2) #xFFFF) 32)))
                         (qword (ldb (byte 1 21) w)) (len (+ 2 (ldb (byte 10 0) w))))
                     (unless (= len (+ 4 qword))
                       (error "MI_STORE_DATA_IMM of ~D dwords with Store Qword ~D" len qword))
                     (when (and (= qword 1) (/= (logand addr 7) 0))
                       (error "MI_STORE_DATA_IMM of a qword at ~X, not 8-aligned" addr))
                     (when *drm-trace*
                       (format t "  MI_STORE_DATA_IMM ~X <- ~8,'0X~:[~;~:* ~8,'0X~]~%" addr (dw 3) (and (= qword 1) (dw 4))))
                     (store addr (dw 3))
                     (when (= qword 1) (store (+ addr 4) (dw 4)))
                     (incf at (* 4 len))))
                  ((intersection names *drm-ref-state* :test #'string=)
                   ;; a command of state or a dispatch: its length read, printed, not run (no EU here)
                   (let* ((name (first (intersection names *drm-ref-state* :test #'string=)))
                          (spec (i915-cmd-spec name))
                          (f (find "DWord Length" (i915-spec-fields spec) :key #'first :test #'string=))
                          (len (if f (+ (ldb (byte (1+ (- (third f) (second f))) (second f)) w) (getf (second spec) :bias))
                                   (getf (second spec) :length))))
                     (when *drm-trace*
                       (format t "  ~A (~D dwords)~:[~;~:*: ~{~8,'0X~^ ~}~]~%" name len
                               (and (string= name "GPGPU_WALKER") (loop for k from 1 below len collect (dw k)))))
                     ;; the state a dispatch reads kept; a dispatch run by the EU guest where the model has one
                     ;; (euexec.lisp's DRM-REF-WALK)
                     (let ((words (loop for k below len collect (dw k))))
                       (setq state (cons (cons name words) (remove name state :key #'car :test #'string=)))
                       (when (and (string= name "GPGPU_WALKER") (fboundp 'drm-ref-walk))
                         (funcall 'drm-ref-walk state objects)))
                     (incf at (* 4 len))))
                  (t (error "the reference runs no command ~8,'0X (~{~A~^ ~})" w names)))))))))

(defun dev-ref-open (path n)
  ;; the first descriptor from 3 on whose file has no buffer left: a file closed by I915-DRM-CLOSE is one
  (cond ((and (string= path "/dev/dri/renderD") (= n 128))
         (let ((fd (loop for f from 3 unless (rassoc f *drm-ref-files*) return f)))
           (format t "open ~A~D: fd ~D~%" path n fd)
           fd))
        (t (setq *dev-errno* 2) -2)))

(defun dev-ref-map (fd offset size)
  "a buffer mapped a second time, cached beside write-combined, has the same bytes"
  (declare (ignore fd))
  (let ((before (find offset *dev-maps* :key #'second)))
    (if before (cddr before) (make-array size :element-type '(unsigned-byte 8) :initial-element 0))))

(defun dev-ref-fence-merge (a b)
  (let ((x (cdr (assoc a *drm-ref-fds*))) (y (cdr (assoc b *drm-ref-fds*))))
    (cond ((or (null x) (null y)) -9)
          ((and (eq x :fence) (eq y :fence)) (drm-ref-fd :fence))
          (t -2))))

(defun dev-ref-fd-size (fd)
  (let ((h (cdr (assoc fd *drm-ref-fds*))))
    (cond ((null h) -9)
          ((or *drm-ref-no-size* (eq h :fence)) -29)
          (t (length (drm-ref-bytes (drm-ref-root h)))))))

(defun dev-ref-ioctl (fd request)
  (let* ((i (drm-ioctl-named request)) (name (first i)) (struct (fifth i)))
    (when *drm-trace*
      (format t "ioctl ~A (~8,'0X) on fd ~D:" name request fd)
      (drm-trace-struct 0 struct)
      (terpri))
    (flet ((put (field v) (dev-ref-set (first (kmd-field struct field)) (second (kmd-field struct field)) v)))
      (cond ((string= name "DRM_IOCTL_VERSION")
             (let ((at (- (dev-ref-get (first (kmd-field struct "name")) 8) +dev-arg-base+)) (n (length *drm-ref-driver*)))
               (dotimes (k n) (setf (aref *dev-arg* (+ at k)) (char-code (char *drm-ref-driver* k))))
               (setf (aref *dev-arg* (+ at n)) 0)
               (put "name_len" n)))
            ((string= name "DRM_IOCTL_I915_GETPARAM")
             (let* ((p (dev-ref-get 0 4))
                    (v (cond ((= p (i915-kmd-constant "I915_PARAM_CHIPSET_ID")) (drm-ref-chip))
                             ((= p (i915-kmd-constant "I915_PARAM_SUBSLICE_TOTAL")) (or *drm-ref-subslices* +drm-model-subslices+))
                             ((= p (i915-kmd-constant "I915_PARAM_EU_TOTAL")) (or *drm-ref-eus* +drm-model-eus+))
                             ((= p (i915-kmd-constant "I915_PARAM_HAS_USERPTR_PROBE")) 1)
                             ((= p (i915-kmd-constant "I915_PARAM_HAS_LLC"))
                              (or *drm-ref-llc* (if (getf (find-model (i915-model)) :has-llc) 1 0)))
                             (t (error "the reference has no answer to GETPARAM ~D" p)))))
               (when (< v 0) (return-from dev-ref-ioctl v))
               (dev-ref-set (- (dev-ref-get 8 8) +dev-arg-base+) 4 v)))
            ((string= name "DRM_IOCTL_I915_GEM_CONTEXT_CREATE_EXT") (put "ctx_id" 1))
            ((string= name "DRM_IOCTL_I915_GEM_CREATE") (put "handle" (drm-ref-new-handle fd)))
            ((string= name "DRM_IOCTL_I915_GEM_MMAP_OFFSET")
             (if (= (dev-ref-get (first (kmd-field struct "flags")) 8) (i915-kmd-constant "I915_MMAP_OFFSET_WB"))
                 (incf *drm-ref-alloc-wb*)
                 (incf *drm-ref-alloc-wc*))
             (put "offset" (* (dev-ref-get 0 4) #x100000)))
            ((string= name "DRM_IOCTL_I915_GEM_SET_DOMAIN")
             (let ((rd (dev-ref-get (first (kmd-field struct "read_domains")) 4)))
               (cond ((= rd (i915-kmd-constant "I915_GEM_DOMAIN_GTT")) (incf *drm-ref-sync-clean*))
                     ((= rd (i915-kmd-constant "I915_GEM_DOMAIN_CPU")) (incf *drm-ref-sync-inv*)))))
            ((string= name "DRM_IOCTL_I915_GEM_USERPTR")
             (put "handle" (drm-ref-new-handle fd))
             (push (list* *drm-ref-handles* (dev-ref-get (first (kmd-field struct "user_ptr")) 8)
                          (dev-ref-get (first (kmd-field struct "user_size")) 8))
                   *drm-ref-user*))
            ((string= name "DRM_IOCTL_PRIME_HANDLE_TO_FD")
             (put "fd" (drm-ref-fd (dev-ref-get (first (kmd-field struct "handle")) 4))))
            ((string= name "DRM_IOCTL_PRIME_FD_TO_HANDLE")
             (let ((h (cdr (assoc (dev-ref-get (first (kmd-field struct "fd")) 4) *drm-ref-fds*))))
               (unless (integerp h) (return-from dev-ref-ioctl -9))   ; EBADF
               ;; a buffer this file has already keeps its handle (drm.h, DRM_IOCTL_PRIME_FD_TO_HANDLE)
               (let ((mine (find-if (lambda (e) (and (= (cdr e) fd) (= (drm-ref-root (car e)) (drm-ref-root h))))
                                    *drm-ref-files*)))
                 (put "handle" (if mine (car mine) (drm-ref-new-handle fd)))
                 (unless mine (push (cons *drm-ref-handles* (drm-ref-root h)) *drm-ref-same*)))))
            ((string= name "DRM_IOCTL_GEM_CLOSE")
             (let ((e (assoc (dev-ref-get (first (kmd-field struct "handle")) 4) *drm-ref-files*)))
               (unless (and e (= (cdr e) fd)) (return-from dev-ref-ioctl -22))   ; EINVAL: closed twice, or another's
               (setq *drm-ref-files* (remove e *drm-ref-files*))))
            ((member name '("DRM_IOCTL_I915_GEM_EXECBUFFER2" "DRM_IOCTL_I915_GEM_EXECBUFFER2_WR") :test #'string=)
             (let* ((n (dev-ref-get 8 4)) (base (- (dev-ref-get 0 8) +dev-arg-base+))
                    (objs (loop for k below n
                                collect (let ((at (+ base (* k (kmd-sizeof "drm_i915_gem_exec_object2")))))
                                          (when *drm-trace*
                                            (format t "  object ~D:" k)
                                            (drm-trace-struct at "drm_i915_gem_exec_object2")
                                            (terpri))
                                          (cons (dev-ref-get (+ at 24) 8) (drm-ref-bytes (dev-ref-get at 4))))))
                    (flags (dev-ref-get (first (kmd-field struct "flags")) 8))
                    (fence (first (kmd-field struct "rsvd2"))))
               (setq *drm-ref-objects*
                     (loop for k below n for at = (+ base (* k (kmd-sizeof "drm_i915_gem_exec_object2")))
                           collect (cons (dev-ref-get at 4)
                                         (dev-ref-get (+ at (first (kmd-field "drm_i915_gem_exec_object2" "flags"))) 8))))
               (when (and *drm-ref-no-file* (logtest flags (i915-kmd-constant "I915_EXEC_FENCE_OUT")))
                 (return-from dev-ref-ioctl -22))
               ;; a buffer listed twice: EINVAL
               (unless (= (length *drm-ref-objects*) (length (remove-duplicates *drm-ref-objects* :key #'car)))
                 (return-from dev-ref-ioctl -22))
               ;; a batch runs when it is given: a fence to wait for is one given before
               (when (and (logtest flags (i915-kmd-constant "I915_EXEC_FENCE_IN"))
                          (not (eq (cdr (assoc (dev-ref-get fence 4) *drm-ref-fds*)) :fence)))
                 (return-from dev-ref-ioctl -22))
               (drm-ref-run (cdr (first objs)) objs)
               (loop for (h . f) in *drm-ref-objects* for (nil . bytes) in objs do (drm-ref-user-back h f bytes))
               (when (logtest flags (i915-kmd-constant "I915_EXEC_FENCE_OUT"))
                 (unless (string= name "DRM_IOCTL_I915_GEM_EXECBUFFER2_WR")
                   (error "a batch's sync file asked for by the request that does not give it back"))
                 (dev-ref-set (+ fence 4) 4 (drm-ref-fd :fence)))))
            ((string= name "DRM_IOCTL_XE_DEVICE_QUERY")
             (let* ((q (dev-ref-get 8 4)) (data (dev-ref-get 16 8))
                    (size (cond ((= q (i915-kmd-constant "DRM_XE_DEVICE_QUERY_CONFIG")) (+ 8 (* 5 8)))
                                ((= q (i915-kmd-constant "DRM_XE_DEVICE_QUERY_MEM_REGIONS"))
                                 (+ 8 (second (kmd-struct "drm_xe_mem_region"))))
                                (t (error "the reference answers no query ~D" q)))))
               (put "size" size)
               (unless (= data 0)
                 (let ((at (- data +dev-arg-base+)))
                   (if (= q (i915-kmd-constant "DRM_XE_DEVICE_QUERY_CONFIG"))
                       (progn (dev-ref-set at 4 5) (dev-ref-set (+ at 8) 8 (drm-ref-chip)))
                       ;; one region: system memory, instance 0
                       (progn (dev-ref-set at 4 1) (dev-ref-set (+ at 8) 2 0) (dev-ref-set (+ at 10) 2 0)))))))
            ((string= name "DRM_IOCTL_XE_VM_CREATE") (put "vm_id" 1))
            ((string= name "DRM_IOCTL_XE_EXEC_QUEUE_CREATE")
             (let ((inst (- (dev-ref-get (first (kmd-field struct "instances")) 8) +dev-arg-base+)))
               (unless (= (dev-ref-get inst 2) (i915-kmd-constant "DRM_XE_ENGINE_CLASS_RENDER"))
                 (error "a queue on engine class ~D" (dev-ref-get inst 2)))
               (put "exec_queue_id" 1)))
            ((string= name "DRM_IOCTL_SYNCOBJ_CREATE") (put "handle" 7))
            ((string= name "DRM_IOCTL_SYNCOBJ_HANDLE_TO_FD")
             (unless (= (dev-ref-get (first (kmd-field struct "flags")) 4) 1) (error "a syncobj given as itself, not as a sync file"))
             (when *drm-ref-no-file* (return-from dev-ref-ioctl -22))
             (put "fd" (drm-ref-fd :fence)))
            ((string= name "DRM_IOCTL_XE_GEM_CREATE") (put "handle" (drm-ref-new-handle fd)))
            ((string= name "DRM_IOCTL_XE_GEM_MMAP_OFFSET") (put "offset" (* (dev-ref-get 8 4) #x100000)))
            ((string= name "DRM_IOCTL_XE_VM_BIND")
             (let ((b (first (kmd-field struct "bind"))))
               (flet ((op (f) (dev-ref-get (+ b (first (kmd-field "drm_xe_vm_bind_op" f))) (second (kmd-field "drm_xe_vm_bind_op" f)))))
                 (unless (= (op "pat_index") (model-prop (i915-model) :pat-wc))
                   (error "a bind of PAT index ~D, the model's ~D" (op "pat_index") (model-prop (i915-model) :pat-wc)))
                 (when *drm-trace* (format t "  bind ~X: buffer ~D, ~X bytes~%" (op "addr") (op "obj") (op "range")))
                 (push (cons (op "addr") (op "obj")) *drm-ref-binds*))))
            ((string= name "DRM_IOCTL_XE_EXEC")
             (let* ((addr (dev-ref-get (first (kmd-field struct "address")) 8))
                    (objs (mapcar (lambda (b) (cons (car b) (cddr (drm-ref-map-of (cdr b))))) *drm-ref-binds*))
                    (batch (find addr objs :key #'car)))
               (unless batch (error "a batch at ~X, bound nowhere" addr))
               (drm-ref-run (cdr batch) objs)))
            ((string= name "DRM_IOCTL_SYNCOBJ_WAIT")
             (unless (> (dev-ref-get 8 8) *dev-now-ns*) (error "a wait with no time left")))))
    0))
