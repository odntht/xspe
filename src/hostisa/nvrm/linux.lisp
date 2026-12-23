;;;; linux.lisp - Linux /dev/nvidiactl + /dev/nvidia* ioctl ABI, defhosts and Lisp reference kernel.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Struct layouts and _IOWR('F', nr, T) ioctl numbers follow [NVRM-ABI]
;;;; (NVIDIA/open-gpu-kernel-modules 620.85.02 MIT headers: nv-ioctl-numbers.h, nv-ioctl.h,
;;;; nv_escape.h, nv-unix-nvos-params-wrappers.h, nvos.h, ctrl2080mc.h, ctrl0000gpu.h).
;;;; The C resolute is tools/ctil/resolute/nvrm/{nvrm.h,nvrm.c}.

(in-package :hostisa.nvrm)

;;; ---- Linux NVRM wire structs (LP64 via core DEFKMD-STRUCT) ------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *nvrm-linux-structs* nil "ordered list of (kmd-name c-name) for Linux NVRM ioctl structs"))

(defmacro defnvrm-linux-struct (name c-name &rest fields)
  "Declare a Linux NVRM wire struct via core DEFKMD-STRUCT and record its C header type name."
  `(progn
     (defkmd-struct ,name ,@fields)
     (eval-when (:compile-toplevel :load-toplevel :execute)
       (let ((kname (string-downcase (symbol-name ',name))))
         (setq *nvrm-linux-structs*
               (append (remove kname *nvrm-linux-structs* :key #'first :test #'string=)
                       (list (list kname ,c-name))))))))

(defnvrm-linux-struct nv_pci_info "nv_pci_info_t"
  (domain :u32) (bus :u8) (slot :u8) (function :u8) (vendor_id :u16) (device_id :u16))
(defnvrm-linux-struct nv_ioctl_card_info "nv_ioctl_card_info_t"
  (valid :u8) (pci_info nv_pci_info) (gpu_id :u32) (interrupt_line :u16)
  (reg_address :u64) (reg_size :u64) (fb_address :u64) (fb_size :u64)
  (minor_number :u32) (dev_name :u8 10))
(defnvrm-linux-struct nv_ioctl_card_info_table nil
  (cards nv_ioctl_card_info 32))
(defnvrm-linux-struct nv_ioctl_rm_api_version "nv_ioctl_rm_api_version_t"
  (cmd :u32) (reply :u32) (version_string :u8 64))
(defnvrm-linux-struct nv_ioctl_xfer "nv_ioctl_xfer_t"
  (cmd :u32) (size :u32) (ptr :u64))
(defnvrm-linux-struct nv_ioctl_register_fd "nv_ioctl_register_fd_t"
  (ctl_fd :s32))
(defnvrm-linux-struct nv_ioctl_alloc_os_event "nv_ioctl_alloc_os_event_t"
  (h_client :u32) (h_device :u32) (fd :u32) (status :u32))
(defnvrm-linux-struct nv_ioctl_free_os_event "nv_ioctl_free_os_event_t"
  (h_client :u32) (h_device :u32) (fd :u32) (status :u32))
(defnvrm-linux-struct nv_ioctl_status_code "nv_ioctl_status_code_t"
  (domain :u32) (bus :u8) (slot :u8) (status :u32))
(defnvrm-linux-struct nv_ioctl_sys_params "nv_ioctl_sys_params_t"
  (memblock_size :u64))
(defnvrm-linux-struct nv_ioctl_wait_open_complete "nv_ioctl_wait_open_complete_t"
  (rc :s32) (adapter_status :u32))
(defnvrm-linux-struct nvos00_parameters "NVOS00_PARAMETERS"
  (h_root :u32) (h_object_parent :u32) (h_object_old :u32) (status :u32))
(defnvrm-linux-struct nvos02_parameters "NVOS02_PARAMETERS"
  (h_root :u32) (h_object_parent :u32) (h_object_new :u32) (h_class :u32)
  (flags :u32) (p_memory :u64) (limit :u64) (status :u32))
(defnvrm-linux-struct nv_ioctl_nvos02_with_fd "nv_ioctl_nvos02_parameters_with_fd"
  (params nvos02_parameters) (fd :s32))
(defnvrm-linux-struct nvos05_parameters "NVOS05_PARAMETERS"
  (h_root :u32) (h_object_parent :u32) (h_object_new :u32) (h_class :u32) (status :u32))
(defnvrm-linux-struct nvos21_parameters "NVOS21_PARAMETERS"
  (h_root :u32) (h_object_parent :u32) (h_object_new :u32) (h_class :u32)
  (p_alloc_parms :u64) (params_size :u32) (status :u32))
(defnvrm-linux-struct nvos32_parameters "NVOS32_PARAMETERS"
  (h_root :u32) (h_object_parent :u32) (function :u32) (h_vaspace :u32)
  (ivc_heap_number :u16) (status :u32) (total :u64) (free :u64) (data :u8 144))
(defnvrm-linux-struct nvos32_alloc_size nil
  (owner :u32) (h_memory :u32) (type :u32) (flags :u32) (attr :u32)
  (format :u32) (compr_covg :u32) (zcull_covg :u32) (partition_stride :u32)
  (width :u32) (height :u32)
  (size :u64) (alignment :u64) (offset :u64) (limit :u64) (address :u64)
  (range_begin :u64) (range_end :u64)
  (attr2 :u32) (ctag_offset :u32) (numa_node :s32))
(defnvrm-linux-struct nvos33_parameters "NVOS33_PARAMETERS"
  (h_client :u32) (h_device :u32) (h_memory :u32) (offset :u64) (length :u64)
  (p_linear_address :u64) (status :u32) (flags :u32))
(defnvrm-linux-struct nv_ioctl_nvos33_with_fd "nv_ioctl_nvos33_parameters_with_fd"
  (params nvos33_parameters) (fd :s32))
(defnvrm-linux-struct nvos34_parameters "NVOS34_PARAMETERS"
  (h_client :u32) (h_device :u32) (h_memory :u32) (p_linear_address :u64) (status :u32) (flags :u32))
(defnvrm-linux-struct nvos39_parameters "NVOS39_PARAMETERS"
  (h_object_parent :u32) (h_sub_device :u32) (h_object_new :u32) (h_class :u32)
  (flags :u32) (selector :u32) (h_memory :u32) (offset :u64) (limit :u64) (status :u32))
(defnvrm-linux-struct nvos46_parameters "NVOS46_PARAMETERS"
  (h_client :u32) (h_device :u32) (h_dma :u32) (h_memory :u32)
  (offset :u64) (length :u64) (flags :u32) (flags2 :u32) (kind_override :u32)
  (dma_offset :u64) (status :u32))
(defnvrm-linux-struct nvos47_parameters "NVOS47_PARAMETERS"
  (h_client :u32) (h_device :u32) (h_dma :u32) (h_memory :u32)
  (flags :u32) (dma_offset :u64) (size :u64) (status :u32))
(defnvrm-linux-struct nvos49_parameters "NVOS49_PARAMETERS"
  (h_client :u32) (h_channel :u32) (h_ctx_dma :u32) (status :u32))
(defnvrm-linux-struct nvos54_parameters "NVOS54_PARAMETERS"
  (h_client :u32) (h_object :u32) (cmd :u32) (flags :u32)
  (params :u64) (params_size :u32) (status :u32))
(defnvrm-linux-struct nvos55_parameters "NVOS55_PARAMETERS"
  (h_client :u32) (h_parent :u32) (h_object :u32) (h_client_src :u32)
  (h_object_src :u32) (flags :u32) (status :u32))
(defnvrm-linux-struct rs_share_policy "RS_SHARE_POLICY"
  (target :u32) (access_mask :u32) (type :u16) (action :u8))
(defnvrm-linux-struct nvos57_parameters "NVOS57_PARAMETERS"
  (h_client :u32) (h_object :u32) (share_policy rs_share_policy) (status :u32))
(defnvrm-linux-struct nvos64_parameters "NVOS64_PARAMETERS"
  (h_root :u32) (h_object_parent :u32) (h_object_new :u32) (h_class :u32)
  (p_alloc_parms :u64) (p_rights_requested :u64) (params_size :u32) (flags :u32) (status :u32))

;;; ---- Linux NVRM escape numbers and ioctl request codes ([NVRM-ABI]) ---------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *nvrm-linux-constants*
    `(("NV_IOCTL_MAGIC" #x46)
      ("NV_IOCTL_BASE" 200)
      ("NV_MAX_DEVICES" 32)
      ("NV_RM_API_VERSION_STRING_LENGTH" 64)
      ("NV_RM_API_VERSION_CMD_STRICT" 0)
      ("NV_RM_API_VERSION_CMD_RELAXED" 49)
      ("NV_RM_API_VERSION_CMD_QUERY" 50)
      ("NV_RM_API_VERSION_REPLY_UNRECOGNIZED" 0)
      ("NV_RM_API_VERSION_REPLY_RECOGNIZED" 1)
      ;; nv-ioctl-numbers.h escape numbers
      ("NV_ESC_CARD_INFO" 200)
      ("NV_ESC_REGISTER_FD" 201)
      ("NV_ESC_ALLOC_OS_EVENT" 206)
      ("NV_ESC_FREE_OS_EVENT" 207)
      ("NV_ESC_STATUS_CODE" 209)
      ("NV_ESC_CHECK_VERSION_STR" 210)
      ("NV_ESC_IOCTL_XFER_CMD" 211)
      ("NV_ESC_ATTACH_GPUS_TO_FD" 212)
      ("NV_ESC_QUERY_DEVICE_INTR" 213)
      ("NV_ESC_SYS_PARAMS" 214)
      ("NV_ESC_EXPORT_TO_DMABUF_FD" 217)
      ("NV_ESC_WAIT_OPEN_COMPLETE" 218)
      ;; nv_escape.h RM escape numbers
      ("NV_ESC_RM_ALLOC_MEMORY" #x27)
      ("NV_ESC_RM_ALLOC_OBJECT" #x28)
      ("NV_ESC_RM_FREE" #x29)
      ("NV_ESC_RM_CONTROL" #x2A)
      ("NV_ESC_RM_ALLOC" #x2B)
      ("NV_ESC_RM_DUP_OBJECT" #x34)
      ("NV_ESC_RM_SHARE" #x35)
      ("NV_ESC_RM_I2C_ACCESS" #x39)
      ("NV_ESC_RM_VID_HEAP_CONTROL" #x4A)
      ("NV_ESC_RM_MAP_MEMORY" #x4E)
      ("NV_ESC_RM_UNMAP_MEMORY" #x4F)
      ("NV_ESC_RM_ALLOC_CONTEXT_DMA2" #x54)
      ("NV_ESC_RM_MAP_MEMORY_DMA" #x57)
      ("NV_ESC_RM_UNMAP_MEMORY_DMA" #x58)
      ("NV_ESC_RM_BIND_CONTEXT_DMA" #x59)
      ;; Precomputed Linux _IOWR('F', nr, struct) ioctl request numbers
      ("NV_IOCTL_CARD_INFO_ONE" ,(kmd-ioc :rw #x46 200 "nv_ioctl_card_info" :linux))
      ("NV_IOCTL_CARD_INFO" ,(kmd-ioc :rw #x46 200 "nv_ioctl_card_info_table" :linux))
      ("NV_IOCTL_REGISTER_FD" ,(kmd-ioc :rw #x46 201 "nv_ioctl_register_fd" :linux))
      ("NV_IOCTL_ALLOC_OS_EVENT" ,(kmd-ioc :rw #x46 206 "nv_ioctl_alloc_os_event" :linux))
      ("NV_IOCTL_FREE_OS_EVENT" ,(kmd-ioc :rw #x46 207 "nv_ioctl_free_os_event" :linux))
      ("NV_IOCTL_STATUS_CODE" ,(kmd-ioc :rw #x46 209 "nv_ioctl_status_code" :linux))
      ("NV_IOCTL_CHECK_VERSION_STR" ,(kmd-ioc :rw #x46 210 "nv_ioctl_rm_api_version" :linux))
      ("NV_IOCTL_XFER_CMD" ,(kmd-ioc :rw #x46 211 "nv_ioctl_xfer" :linux))
      ("NV_IOCTL_SYS_PARAMS" ,(kmd-ioc :rw #x46 214 "nv_ioctl_sys_params" :linux))
      ("NV_IOCTL_WAIT_OPEN_COMPLETE" ,(kmd-ioc :rw #x46 218 "nv_ioctl_wait_open_complete" :linux))
      ("NV_IOCTL_RM_ALLOC_MEMORY" ,(kmd-ioc :rw #x46 #x27 "nv_ioctl_nvos02_with_fd" :linux))
      ("NV_IOCTL_RM_ALLOC_OBJECT" ,(kmd-ioc :rw #x46 #x28 "nvos05_parameters" :linux))
      ("NV_IOCTL_RM_FREE" ,(kmd-ioc :rw #x46 #x29 "nvos00_parameters" :linux))
      ("NV_IOCTL_RM_CONTROL" ,(kmd-ioc :rw #x46 #x2A "nvos54_parameters" :linux))
      ("NV_IOCTL_RM_ALLOC" ,(kmd-ioc :rw #x46 #x2B "nvos64_parameters" :linux))
      ("NV_IOCTL_RM_ALLOC21" ,(kmd-ioc :rw #x46 #x2B "nvos21_parameters" :linux))
      ("NV_IOCTL_RM_DUP_OBJECT" ,(kmd-ioc :rw #x46 #x34 "nvos55_parameters" :linux))
      ("NV_IOCTL_RM_SHARE" ,(kmd-ioc :rw #x46 #x35 "nvos57_parameters" :linux))
      ("NV_IOCTL_RM_VID_HEAP_CONTROL" ,(kmd-ioc :rw #x46 #x4A "nvos32_parameters" :linux))
      ("NV_IOCTL_RM_MAP_MEMORY" ,(kmd-ioc :rw #x46 #x4E "nv_ioctl_nvos33_with_fd" :linux))
      ("NV_IOCTL_RM_UNMAP_MEMORY" ,(kmd-ioc :rw #x46 #x4F "nvos34_parameters" :linux))
      ("NV_IOCTL_RM_ALLOC_CONTEXT_DMA2" ,(kmd-ioc :rw #x46 #x54 "nvos39_parameters" :linux))
      ("NV_IOCTL_RM_MAP_MEMORY_DMA" ,(kmd-ioc :rw #x46 #x57 "nvos46_parameters" :linux))
      ("NV_IOCTL_RM_UNMAP_MEMORY_DMA" ,(kmd-ioc :rw #x46 #x58 "nvos47_parameters" :linux))
      ("NV_IOCTL_RM_BIND_CONTEXT_DMA" ,(kmd-ioc :rw #x46 #x59 "nvos49_parameters" :linux))))

  (defun nvrm-linux-const-value (name)
    (let ((c (assoc name *nvrm-linux-constants* :test #'string=)))
      (if c (second c) (nvrm-const-value name)))))

(defmacro nvrm-linux-const (name) (nvrm-linux-const-value name))
(defmacro nvrm-sizeof (struct) (second (kmd-struct struct)))
(defmacro nvrm-off (struct field) (first (kmd-field struct field)))

;;; ---- Thin Linux NVRM defhosts and Lisp reference kernel (tools/ctil/resolute/nvrm) ------------------

(defconstant +nvrm-ref-arg-bytes+ 16384)
(defconstant +nvrm-ref-arg-base+ #x7D0000000000)

(defvar *nvrm-ref-mode* :none "evaluated reference mode: :none or :linux")
(defvar *nvrm-ref-vendor* #x10DE)
(defvar *nvrm-ref-device* #x2489)
(defvar *nvrm-ref-arch* #x0170)
(defvar *nvrm-ref-impl* #x04)
(defvar *nvrm-ref-rev* #xA1)
(defvar *nvrm-ref-subrev* 1)
(defvar *nvrm-ref-version* "620.85.02")
(defvar *nvrm-ref-gpu-id* #x2600)
(defvar *nvrm-ref-fb-size* #x200000000)
(defvar *nvrm-ref-ram-kib* #x800000 "NV2080_CTRL_FB_INFO_INDEX_RAM_SIZE answer: 8 GiB of VRAM")
(defvar *nvrm-ref-arg* (make-array +nvrm-ref-arg-bytes+ :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *nvrm-ref-errno* 0)
(defvar *nvrm-ref-ns* 1000000000)
(defvar *nvrm-ref-next-fd* 3)
(defvar *nvrm-ref-open-fds* nil "the descriptors open: a test sees one that is left")
(defvar *nvrm-ref-refuse-map* 0 "a handle whose RM_MAP_MEMORY fails, for a test of what an open undoes")
(defvar *nvrm-ref-refuse-dma* 0 "a handle whose RM_MAP_MEMORY_DMA fails, for the same")
(defvar *nvrm-ref-refuse-open* nil "true while every open of a device node fails, for the same")
(defvar *nvrm-ref-refuse-mmap* nil "true while every mmap fails, for the same")
(defvar *nvrm-ref-refuse-class* 0 "a class whose RM_ALLOC fails, for a test of what goes on without it")
(defvar *nvrm-ref-refuse-bind* 0 "a 3D class whose SET_OBJECT stops the channel, for the same")
(defvar *nvrm-ref-refuse-beside* 0 "a 3D class beside whose object no compute object is made, for the same")
(defvar *nvrm-ref-hung* nil "true once the channel stopped: it does nothing more until another is made")
(defvar *nvrm-ref-bound-3d* 0 "the class SET_OBJECT bound to the 3D subchannel, 0: none")
(defvar *nvrm-ref-lins* nil "handles RM_MAP_MEMORY mapped and RM_UNMAP_MEMORY has not: a test sees one that is left")
(defvar *nvrm-ref-freed* nil "the handles RM_FREE freed, the last first")
(defvar *nvrm-ref-ctl-fd* -1)
(defvar *nvrm-ref-dev-fd* -1)
(defvar *nvrm-ref-next-client* #xC1D00001)
(defvar *nvrm-ref-objects* nil "list of (hroot hparent hobj hclass)")
(defvar *nvrm-ref-maps* nil "list of (map-id . byte-vec)")
(defvar *nvrm-ref-mems* nil "list of (hmem . byte-vec): the memory objects' bytes, the CPU's and the GPU's")
(defvar *nvrm-ref-fd-mems* nil "list of (fd . hmem): what RM_MAP_MEMORY gave a descriptor to map")
(defvar *nvrm-ref-vas* nil "list of (gpu-va hmem byte-vec length): what RM_MAP_MEMORY_DMA mapped")
(defvar *nvrm-ref-userd* 0 "the channel's USERD memory object, 0 on Pascal")
(defvar *nvrm-ref-gp-va* 0 "the GPFIFO ring's GPU address")
(defvar *nvrm-ref-next-gpu-va* #x200000000)
(defvar *nvrm-ref-gp-put* 0)
(defvar *nvrm-ref-gp-get* 0)
(defvar *nvrm-ref-prog-region* 0)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun nvrm-ref-get (off bytes)
    (let ((v 0))
      (dotimes (i bytes v)
        (setq v (logior v (ash (aref *nvrm-ref-arg* (+ off i)) (* 8 i)))))))
  (defun nvrm-ref-set (off bytes v)
    (dotimes (i bytes)
      (setf (aref *nvrm-ref-arg* (+ off i)) (ldb (byte 8 (* 8 i)) v))))
  (defun nvrm-ref-set-ascii (off text)
    (dotimes (i (length text))
      (setf (aref *nvrm-ref-arg* (+ off i)) (char-code (char text i))))))

(defun nvrm-ref-ptr-off (ptr)
  (when (and (>= ptr +nvrm-ref-arg-base+)
             (< ptr (+ +nvrm-ref-arg-base+ +nvrm-ref-arg-bytes+)))
    (- ptr +nvrm-ref-arg-base+)))

(defun nvrm-ref-enable (&key (vendor #x10DE) (device #x2489) (arch #x0170) (impl #x04)
                             (rev #xA1) (subrev 1) (version "620.85.02")
                             (gpu-id #x2600) (fb-size #x200000000) (ram-kib #x800000))
  "Enable the evaluated Linux NVRM reference kernel for the given GPU identity."
  (setq *nvrm-ref-mode* :linux
        *nvrm-ref-vendor* vendor
        *nvrm-ref-device* device
        *nvrm-ref-arch* arch
        *nvrm-ref-impl* impl
        *nvrm-ref-rev* rev
        *nvrm-ref-subrev* subrev
        *nvrm-ref-version* version
        *nvrm-ref-gpu-id* gpu-id
        *nvrm-ref-fb-size* fb-size
        *nvrm-ref-ram-kib* ram-kib
        *nvrm-ref-errno* 0
        *nvrm-ref-ctl-fd* -1
        *nvrm-ref-dev-fd* -1
        *nvrm-ref-next-client* #xC1D00001
        *nvrm-ref-objects* nil
        *nvrm-ref-maps* nil
        *nvrm-ref-next-gpu-va* #x200000000
        *nvrm-ref-lins* nil
        *nvrm-ref-freed* nil
        *nvrm-ref-mems* nil
        *nvrm-ref-fd-mems* nil
        *nvrm-ref-vas* nil
        *nvrm-ref-userd* 0
        *nvrm-ref-gp-va* 0
        *nvrm-ref-gp-put* 0
        *nvrm-ref-gp-get* 0
        *nvrm-ref-prog-region* 0
        *nvrm-ref-refuse-class* 0
        *nvrm-ref-refuse-bind* 0
        *nvrm-ref-refuse-beside* 0
        *nvrm-ref-hung* nil
        *nvrm-ref-bound-3d* 0)
  nil)

(defun nvrm-ref-open (path n)
  (when (eq *nvrm-ref-mode* :none)
    (setq *nvrm-ref-errno* 2)
    (return-from nvrm-ref-open -2))
  (when *nvrm-ref-refuse-open*
    (setq *nvrm-ref-errno* 24)
    (return-from nvrm-ref-open -24))
  (let ((fd (incf *nvrm-ref-next-fd*)))
    (cond
      ((and (< n 0) (string= path "/dev/nvidiactl"))
       (when (< *nvrm-ref-ctl-fd* 0) (setq *nvrm-ref-ctl-fd* fd))
       (push fd *nvrm-ref-open-fds*)
       fd)
      ((and (= n 0) (string= path "/dev/nvidia"))
       (when (< *nvrm-ref-dev-fd* 0) (setq *nvrm-ref-dev-fd* fd))
       (push fd *nvrm-ref-open-fds*)
       fd)
      (t (setq *nvrm-ref-errno* 2) -2))))

(defun nvrm-ref-vec-get32 (vec off)
  (logior (aref vec off)
          (ash (aref vec (+ off 1)) 8)
          (ash (aref vec (+ off 2)) 16)
          (ash (aref vec (+ off 3)) 24)))

(defun nvrm-ref-vec-set32 (vec off v)
  (dotimes (i 4)
    (setf (aref vec (+ off i)) (ldb (byte 8 (* 8 i)) v))))

(defun nvrm-ref-gpu-mapping (va)
  "the entry of *NVRM-REF-VAS* that holds the 4 bytes at VA, or nil"
  (dolist (m *nvrm-ref-vas* nil)
    (when (and (>= va (first m)) (<= (+ va 4) (+ (first m) (length (third m)))))
      (return m))))

(defun nvrm-ref-gpu-read-u32 (va)
  (let ((m (nvrm-ref-gpu-mapping va)))
    (if m (nvrm-ref-vec-get32 (third m) (- va (first m))) 0)))

(defun nvrm-ref-gpu-write-u32 (va v)
  (let ((m (nvrm-ref-gpu-mapping va)))
    (when m (nvrm-ref-vec-set32 (third m) (- va (first m)) v)))
  nil)

(defun nvrm-ref-bind-3d (class)
  "SET_OBJECT of CLASS on the 3D subchannel: the class of an object the channel has, or the channel stops"
  (if (and (find class *nvrm-ref-objects* :key #'fourth) (/= class *nvrm-ref-refuse-bind*))
      (setq *nvrm-ref-bound-3d* class)
      (setq *nvrm-ref-hung* t)))

(defun nvrm-ref-fire-doorbell ()
  (let ((ring *nvrm-ref-gp-va*))
    (when (and (/= ring 0) (not *nvrm-ref-hung*))
      (loop while (/= *nvrm-ref-gp-get* *nvrm-ref-gp-put*) do
        (let* ((slot (logand *nvrm-ref-gp-get* #x3FF))
               (gva (+ ring (* slot 8)))
               (glo (nvrm-ref-gpu-read-u32 gva))
               (ghi (nvrm-ref-gpu-read-u32 (+ gva 4)))
               (pb-va (logior (logand glo #xFFFFFFFC)
                              (ash (logand ghi #xFF) 32)))
               (pb-dwords (logand (ash ghi -10) #x1FFFFF))
               (idx 0)
               (i2m-len 0) (i2m-out-hi 0) (i2m-out-lo 0) (i2m-armed nil)
               (qmd-va 0))
          (setq *nvrm-ref-gp-get* (mod (1+ slot) 1024))
          (loop while (and (< idx pb-dwords) (not *nvrm-ref-hung*)) do
            (let ((hdr (nvrm-ref-gpu-read-u32 (+ pb-va (* idx 4)))))
              (if (= hdr 0)
                  (incf idx)
                  (let ((mode (ldb (byte 3 29) hdr))
                        (cnt (ldb (byte 13 16) hdr))
                        (subch (ldb (byte 3 13) hdr))
                        (meth (ash (ldb (byte 12 0) hdr) 2)))
                    (incf idx)
                    (when (or (= cnt 0) (> (+ idx cnt) pb-dwords))
                      (return))
                    (cond
                      ((and (= subch 0) (= meth +nvrm-nvc56f-non-stall-intr+))
                       nil)
                      ((and (= subch 0) (= meth (nvrm-const "NVC56F_SEMAPHOREA")) (>= cnt 4))
                       (let* ((hi (nvrm-ref-gpu-read-u32 (+ pb-va (* idx 4))))
                              (lo (nvrm-ref-gpu-read-u32 (+ pb-va (* (1+ idx) 4))))
                              (pay (nvrm-ref-gpu-read-u32 (+ pb-va (* (+ idx 2) 4))))
                              (op (nvrm-ref-gpu-read-u32 (+ pb-va (* (+ idx 3) 4))))
                              (addr (logior (ash hi 32) lo)))
                         (when (= (logand op #x3) 2)
                           (nvrm-ref-gpu-write-u32 addr pay))))
                      ;; of the 3D class the reference machine knows the bind alone: it draws and clears nothing
                      ((and (= subch (nvrm-const "NVRM_3D_SUBCH")) (= meth (nvrm-3d-method set-object)))
                       (nvrm-ref-bind-3d (logand (nvrm-ref-gpu-read-u32 (+ pb-va (* idx 4))) #xFFFF)))
                      ((= subch (nvrm-const "NVRM_COMPUTE_SUBCH"))
                       (dotimes (k cnt)
                         (let* ((m (+ meth (if (= mode 1) (* k 4) 0)))
                                (w (nvrm-ref-gpu-read-u32 (+ pb-va (* (+ idx k) 4)))))
                           (cond
                             ((= m (nvrm-const "NVRM_LINE_LENGTH_IN")) (setq i2m-len w))
                             ((= m (nvrm-const "NVRM_OFFSET_OUT_UPPER")) (setq i2m-out-hi w))
                             ((= m (nvrm-const "NVRM_OFFSET_OUT")) (setq i2m-out-lo w))
                             ((= m (nvrm-const "NVRM_LAUNCH_DMA")) (setq i2m-armed t))
                             ((and i2m-armed (= m (nvrm-const "NVRM_LOAD_INLINE_DATA")) (>= i2m-len 4))
                              (let ((dst (logior (ash i2m-out-hi 32) i2m-out-lo)))
                                (nvrm-ref-gpu-write-u32 (+ dst (* k 4)) w)))
                             ((= m (nvrm-const "NVRM_SET_PROGRAM_REGION_A"))
                              (setq *nvrm-ref-prog-region*
                                    (logior (logand *nvrm-ref-prog-region* #xFFFFFFFF)
                                            (ash (logand w #x1FFFF) 32))))
                             ((= m (nvrm-const "NVRM_SET_PROGRAM_REGION_B"))
                              (setq *nvrm-ref-prog-region*
                                    (logior (logand *nvrm-ref-prog-region* (lognot #xFFFFFFFF))
                                            (logand w #xFFFFFFFF))))
                             ((= m (nvrm-const "NVRM_SEND_PCAS_A"))
                              (setq qmd-va (ash w 8)))
                             ((and (= m (nvrm-const "NVRM_SEND_SIGNALING_PCAS_B")) (/= qmd-va 0))
                              (when (/= (logand w 2) 0)
                                (when (and (= (nvrm-ref-read-bits #'nvrm-ref-gpu-read-u32 qmd-va 580 583) 2)
                                           (= (nvrm-ref-read-bits #'nvrm-ref-gpu-read-u32 qmd-va 576 579) 1))
                                  (nvrm-ref-exec-qmd1 #'nvrm-ref-gpu-read-u32 #'nvrm-ref-gpu-write-u32
                                                      qmd-va *nvrm-ref-prog-region*))))
                             ((and (= m (nvrm-const "NVRM_SEND_SIGNALING_PCAS2_B")) (/= qmd-va 0))
                              (let ((act (logand w #xF)))
                                (when (or (= act (nvrm-const "NVRM_PCAS2_SCHEDULE"))
                                          (= act (nvrm-const "NVRM_PCAS2_INVALIDATE_COPY_SCHEDULE"))
                                          (= act (nvrm-const "NVRM_PCAS2_PREFETCH_SCHEDULE"))
                                          (= act (nvrm-const "NVRM_PCAS2_INVALIDATE_PREFETCH_COPY_SCHEDULE")))
                                  (nvrm-ref-exec-qmd3 #'nvrm-ref-gpu-read-u32 #'nvrm-ref-gpu-write-u32 qmd-va)))))))))
                    (incf idx cnt))))))))))

(defun nvrm-ref-rm-alloc-status (hnew hcls poff)
  "Do what allocating HNEW does besides making the object, by its parameters at POFF -> RM status."
  (cond
    ((or (= hcls *nvrm-ref-refuse-class*)
         (and (/= *nvrm-ref-refuse-beside* 0) (= (logand hcls #xFF) #xC0)
              (find *nvrm-ref-refuse-beside* *nvrm-ref-objects* :key #'fourth)))
     (return-from nvrm-ref-rm-alloc-status (nvrm-const "NV_STATUS_NOT_SUPPORTED")))
    ((and poff (or (= hcls (nvrm-const "NV01_MEMORY_SYSTEM")) (= hcls (nvrm-const "NV01_MEMORY_LOCAL_USER"))))
     (let ((size (nvrm-ref-get (+ poff (nvrm-off "nv_memory_allocation_params" "size")) 8)))
       ;; the reference machine has as much system memory as video memory; NV_ERR_NO_MEMORY ([NVRM-ABI] nvstatuscodes.h)
       (when (> size (* 1024 *nvrm-ref-ram-kib*))
         (return-from nvrm-ref-rm-alloc-status #x51))
       (push (cons hnew (make-array size :element-type '(unsigned-byte 8) :initial-element 0)) *nvrm-ref-mems*)))
    ((and poff (find hcls *nvrm-sms* :key (lambda (row) (nvrm-sm-row-value row :channel)) :test #'eql))
     (setq *nvrm-ref-gp-va* (nvrm-ref-get (+ poff (nvrm-off "nv_channel_alloc_params" "gp_fifo_offset")) 8)
           *nvrm-ref-userd* (nvrm-ref-get (+ poff (nvrm-off "nv_channel_alloc_params" "h_userd_memory")) 4)
           *nvrm-ref-gp-put* 0
           *nvrm-ref-gp-get* 0
           *nvrm-ref-hung* nil
           *nvrm-ref-bound-3d* 0)))
  0)

(defun nvrm-ref-ioctl (fd request)
  (declare (ignore fd))
  (when (eq *nvrm-ref-mode* :none)
    (setq *nvrm-ref-errno* 38)
    (return-from nvrm-ref-ioctl -38))
  (cond
    ((= request (nvrm-linux-const "NV_IOCTL_CHECK_VERSION_STR"))
     (nvrm-ref-set (nvrm-off "nv_ioctl_rm_api_version" "reply") 4
                   (nvrm-linux-const "NV_RM_API_VERSION_REPLY_RECOGNIZED"))
     (nvrm-ref-set-ascii (nvrm-off "nv_ioctl_rm_api_version" "version_string") *nvrm-ref-version*)
     0)
    ((= request (nvrm-linux-const "NV_IOCTL_CARD_INFO"))
     (nvrm-ref-set (nvrm-off "nv_ioctl_card_info" "valid") 1 1)
     (nvrm-ref-set (+ (nvrm-off "nv_ioctl_card_info" "pci_info") (nvrm-off "nv_pci_info" "domain")) 4 0)
     (nvrm-ref-set (+ (nvrm-off "nv_ioctl_card_info" "pci_info") (nvrm-off "nv_pci_info" "bus")) 1 #x26)
     (nvrm-ref-set (+ (nvrm-off "nv_ioctl_card_info" "pci_info") (nvrm-off "nv_pci_info" "slot")) 1 0)
     (nvrm-ref-set (+ (nvrm-off "nv_ioctl_card_info" "pci_info") (nvrm-off "nv_pci_info" "function")) 1 0)
     (nvrm-ref-set (+ (nvrm-off "nv_ioctl_card_info" "pci_info") (nvrm-off "nv_pci_info" "vendor_id")) 2 *nvrm-ref-vendor*)
     (nvrm-ref-set (+ (nvrm-off "nv_ioctl_card_info" "pci_info") (nvrm-off "nv_pci_info" "device_id")) 2 *nvrm-ref-device*)
     (nvrm-ref-set (nvrm-off "nv_ioctl_card_info" "gpu_id") 4 *nvrm-ref-gpu-id*)
     (nvrm-ref-set (nvrm-off "nv_ioctl_card_info" "fb_size") 8 *nvrm-ref-fb-size*)
     (nvrm-ref-set (nvrm-off "nv_ioctl_card_info" "minor_number") 4 0)
     0)
    ((= request (nvrm-linux-const "NV_IOCTL_REGISTER_FD"))
     (if (= (nvrm-ref-get 0 4) *nvrm-ref-ctl-fd*) 0 (progn (setq *nvrm-ref-errno* 22) -22)))
    ((= request (nvrm-linux-const "NV_IOCTL_RM_ALLOC"))
     (let* ((hroot (nvrm-ref-get (nvrm-off "nvos64_parameters" "h_root") 4))
            (hpar (nvrm-ref-get (nvrm-off "nvos64_parameters" "h_object_parent") 4))
            (hnew (nvrm-ref-get (nvrm-off "nvos64_parameters" "h_object_new") 4))
            (hcls (nvrm-ref-get (nvrm-off "nvos64_parameters" "h_class") 4))
            (poff (nvrm-ref-ptr-off (nvrm-ref-get (nvrm-off "nvos64_parameters" "p_alloc_parms") 8))))
       (if (= hcls (nvrm-const "NV01_ROOT_CLIENT"))
           (let ((hc (if (/= hnew 0) hnew (incf *nvrm-ref-next-client*))))
             (push (list hc hc hc hcls) *nvrm-ref-objects*)
             (nvrm-ref-set (nvrm-off "nvos64_parameters" "h_object_new") 4 hc)
             (nvrm-ref-set (nvrm-off "nvos64_parameters" "status") 4 0))
           (let ((st (nvrm-ref-rm-alloc-status hnew hcls poff)))
             (when (= st 0) (push (list hroot hpar hnew hcls) *nvrm-ref-objects*))
             (nvrm-ref-set (nvrm-off "nvos64_parameters" "status") 4 st)))
       0))
    ((= request (nvrm-linux-const "NV_IOCTL_RM_CONTROL"))
     (let* ((cmd (nvrm-ref-get (nvrm-off "nvos54_parameters" "cmd") 4))
            (ptr (nvrm-ref-get (nvrm-off "nvos54_parameters" "params") 8))
            (poff (nvrm-ref-ptr-off ptr)))
       (nvrm-ref-set (nvrm-off "nvos54_parameters" "status") 4 0)
       (cond
         ((and poff (= cmd (nvrm-const "NV0000_CTRL_CMD_GPU_GET_ATTACHED_IDS")))
          (dotimes (i 32)
            (nvrm-ref-set (+ poff (* i 4)) 4 #xFFFFFFFF))
          (nvrm-ref-set poff 4 *nvrm-ref-gpu-id*))
         ((and poff (= cmd (nvrm-const "NV2080_CTRL_CMD_MC_GET_ARCH_INFO")))
          (nvrm-ref-set (+ poff (nvrm-off "nv_rm_mc_arch_info" "architecture")) 4 *nvrm-ref-arch*)
          (nvrm-ref-set (+ poff (nvrm-off "nv_rm_mc_arch_info" "implementation")) 4 *nvrm-ref-impl*)
          (nvrm-ref-set (+ poff (nvrm-off "nv_rm_mc_arch_info" "revision")) 4 *nvrm-ref-rev*)
          (nvrm-ref-set (+ poff (nvrm-off "nv_rm_mc_arch_info" "sub_revision")) 1 *nvrm-ref-subrev*))
         ((and poff (= cmd (nvrm-const "NV2080_CTRL_CMD_FB_GET_INFO_V2")))
          (let ((lst (+ poff (nvrm-off "nv2080_ctrl_fb_get_info_v2_params" "fb_info_list"))))
            (dotimes (i (nvrm-ref-get poff 4))
              (when (= (nvrm-ref-get (+ lst (* i 8)) 4) (nvrm-const "NV2080_CTRL_FB_INFO_INDEX_RAM_SIZE"))
                (nvrm-ref-set (+ lst (* i 8) 4) 4 *nvrm-ref-ram-kib*)))))
         ((or (= cmd (nvrm-const "NVA06C_CTRL_CMD_GPFIFO_SCHEDULE"))
              (= cmd (nvrm-const "NVA06F_CTRL_CMD_GPFIFO_SCHEDULE")))
          nil)
         ((and poff (= cmd (nvrm-const "NVC36F_CTRL_CMD_GPFIFO_GET_WORK_SUBMIT_TOKEN")))
          (nvrm-ref-set (+ poff (nvrm-off "nvc36f_ctrl_cmd_gpfifo_get_work_submit_token_params" "work_submit_token"))
                        4 #x123)))
       0))
    ((= request (nvrm-linux-const "NV_IOCTL_RM_VID_HEAP_CONTROL"))
     (let* ((hroot (nvrm-ref-get (nvrm-off "nvos32_parameters" "h_root") 4))
            (hpar (nvrm-ref-get (nvrm-off "nvos32_parameters" "h_object_parent") 4))
            (fn (nvrm-ref-get (nvrm-off "nvos32_parameters" "function") 4))
            (doff (nvrm-off "nvos32_parameters" "data")))
       (when (= fn (nvrm-const "NVOS32_FUNCTION_ALLOC_SIZE"))
         (let ((hmem (nvrm-ref-get (+ doff (nvrm-off "nvos32_alloc_size" "h_memory")) 4)))
           (push (list hroot hpar hmem (nvrm-const "NV01_MEMORY_SYSTEM")) *nvrm-ref-objects*)))
       (nvrm-ref-set (nvrm-off "nvos32_parameters" "status") 4 0)
       0))
    ((= request (nvrm-linux-const "NV_IOCTL_RM_MAP_MEMORY"))
     (let* ((pbase (nvrm-off "nv_ioctl_nvos33_with_fd" "params"))
            (hmem (nvrm-ref-get (+ pbase (nvrm-off "nvos33_parameters" "h_memory")) 4)))
       (if (and (/= hmem *nvrm-ref-refuse-map*) (find hmem *nvrm-ref-objects* :key #'third :test #'=))
           (progn
             (push hmem *nvrm-ref-lins*)
             (push (cons (nvrm-ref-get (nvrm-off "nv_ioctl_nvos33_with_fd" "fd") 4) hmem) *nvrm-ref-fd-mems*)
             (nvrm-ref-set (+ pbase (nvrm-off "nvos33_parameters" "p_linear_address")) 8
                           ;; Pascal's USERD, 512 bytes, lies inside a page: here always second, after another channel's
                           (+ #x7E0000000000 (ash (logand hmem #xFFFF) 16)
                              (if (= (nvrm-ref-get (+ pbase (nvrm-off "nvos33_parameters" "length")) 8) 512) 512 0)))
             (nvrm-ref-set (+ pbase (nvrm-off "nvos33_parameters" "status")) 4 0))
           (nvrm-ref-set (+ pbase (nvrm-off "nvos33_parameters" "status")) 4 1))
       0))
    ((= request (nvrm-linux-const "NV_IOCTL_RM_UNMAP_MEMORY"))
     (let ((hmem (nvrm-ref-get (nvrm-off "nvos34_parameters" "h_memory") 4)))
       (nvrm-ref-set (nvrm-off "nvos34_parameters" "status") 4 (if (member hmem *nvrm-ref-lins*) 0 1))
       (setq *nvrm-ref-lins* (remove hmem *nvrm-ref-lins* :count 1))
       0))
    ((= request (nvrm-linux-const "NV_IOCTL_RM_MAP_MEMORY_DMA"))
     (let* ((len (nvrm-ref-get (nvrm-off "nvos46_parameters" "length") 8))
            (aligned (logand (+ len 4095) (lognot 4095)))
            (hmem (nvrm-ref-get (nvrm-off "nvos46_parameters" "h_memory") 4))
            (vec (cdr (assoc hmem *nvrm-ref-mems* :test #'=)))
            (va *nvrm-ref-next-gpu-va*))
       (cond
         ((and vec (/= hmem *nvrm-ref-refuse-dma*) (<= len (length vec)))
          (incf *nvrm-ref-next-gpu-va* aligned)
          (push (list va hmem vec len) *nvrm-ref-vas*)
          (nvrm-ref-set (nvrm-off "nvos46_parameters" "dma_offset") 8 va)
          (nvrm-ref-set (nvrm-off "nvos46_parameters" "status") 4 0))
         (t (nvrm-ref-set (nvrm-off "nvos46_parameters" "status") 4 1)))
       0))
    ((= request (nvrm-linux-const "NV_IOCTL_RM_UNMAP_MEMORY_DMA"))
     (let ((m (find (nvrm-ref-get (nvrm-off "nvos47_parameters" "dma_offset") 8) *nvrm-ref-vas* :key #'first)))
       ;; the handle and the size are the mapping's, or it stays
       (unless (and m (= (nvrm-ref-get (nvrm-off "nvos47_parameters" "h_memory") 4) (second m))
                    (= (nvrm-ref-get (nvrm-off "nvos47_parameters" "size") 8) (fourth m)))
         (setq m nil))
       (setq *nvrm-ref-vas* (remove m *nvrm-ref-vas*))
       (nvrm-ref-set (nvrm-off "nvos47_parameters" "status") 4 (if m 0 1))
       0))
    ((= request (nvrm-linux-const "NV_IOCTL_RM_FREE"))
     (let ((hobj (nvrm-ref-get (nvrm-off "nvos00_parameters" "h_object_old") 4)))
       (push hobj *nvrm-ref-freed*)
       (setq *nvrm-ref-objects* (remove hobj *nvrm-ref-objects* :key #'third :test #'=)
             *nvrm-ref-mems* (remove hobj *nvrm-ref-mems* :key #'car :test #'=))
       (nvrm-ref-set (nvrm-off "nvos00_parameters" "status") 4 0)
       0))
    (t (setq *nvrm-ref-errno* 22) -22)))

(defhost host-nvrm-arg-clear () nil (fill *nvrm-ref-arg* 0) nil)
(defhost host-nvrm-arg-set8 ((off u32) (v u8)) nil (nvrm-ref-set off 1 v) nil)
(defhost host-nvrm-arg-set16 ((off u32) (v u16)) nil (nvrm-ref-set off 2 v) nil)
(defhost host-nvrm-arg-set32 ((off u32) (v u32)) nil (nvrm-ref-set off 4 v) nil)
(defhost host-nvrm-arg-set64 ((off u32) (v u64)) nil (nvrm-ref-set off 8 v) nil)
(defhost host-nvrm-arg-get8 ((off u32)) u8 (nvrm-ref-get off 1))
(defhost host-nvrm-arg-get16 ((off u32)) u16 (nvrm-ref-get off 2))
(defhost host-nvrm-arg-get32 ((off u32)) u32 (nvrm-ref-get off 4))
(defhost host-nvrm-arg-get64 ((off u32)) u64 (nvrm-ref-get off 8))
(defhost host-nvrm-arg-addr ((off u32)) u64 (+ +nvrm-ref-arg-base+ off))
(defhost host-nvrm-arg-is ((off u32) (text string)) u32
  (if (and (loop for k below (length text) always (= (char-code (char text k)) (aref *nvrm-ref-arg* (+ off k))))
           (= (aref *nvrm-ref-arg* (+ off (length text))) 0))
      1 0))
(defhost host-nvrm-say-arg ((off u32) (max-bytes u32)) nil
  (dotimes (i max-bytes)
    (let ((b (aref *nvrm-ref-arg* (+ off i))))
      (when (= b 0) (return))
      (write-char (code-char b))))
  nil)

(defhost host-nvrm-open ((path string) (n s32)) s32 (nvrm-ref-open path n))
(defhost host-nvrm-close ((fd s32)) nil
  (setq *nvrm-ref-open-fds* (remove fd *nvrm-ref-open-fds*)
        *nvrm-ref-fd-mems* (remove fd *nvrm-ref-fd-mems* :key #'car))
  (when (= fd *nvrm-ref-ctl-fd*) (setq *nvrm-ref-ctl-fd* -1))
  (when (= fd *nvrm-ref-dev-fd*) (setq *nvrm-ref-dev-fd* -1))
  nil)
(defhost host-nvrm-ioctl ((fd s32) (request u64)) s32 (nvrm-ref-ioctl fd request))
(defhost host-nvrm-map ((fd s32) (offset u64) (size u64)) u32
  (declare (ignore offset))
  (if (or (eq *nvrm-ref-mode* :none) *nvrm-ref-refuse-mmap*)
      (progn (setq *nvrm-ref-errno* (if *nvrm-ref-refuse-mmap* 12 38)) 0)
      (let ((id (if *nvrm-ref-maps*
                    (1+ (loop for m in *nvrm-ref-maps* maximize (car m)))
                    1))
            ;; the memory object's own bytes; a doorbell page and Pascal's USERD page are no memory object
            (vec (cdr (assoc (cdr (assoc fd *nvrm-ref-fd-mems*)) *nvrm-ref-mems*))))
        (push (cons id (or vec (make-array size :element-type '(unsigned-byte 8) :initial-element 0))) *nvrm-ref-maps*)
        id)))
(defhost host-nvrm-unmap ((map u32)) nil
  (setq *nvrm-ref-maps* (remove map *nvrm-ref-maps* :key #'car :test #'=))
  nil)
(defhost host-nvrm-map-write32 ((map u32) (off u64) (v u32)) nil
  (let ((b (cdr (assoc map *nvrm-ref-maps* :test #'=))))
    (when b
      (dotimes (i 4) (setf (aref b (+ off i)) (ldb (byte 8 (* 8 i)) v)))
      (cond
        ((and (eq b (cdr (assoc *nvrm-ref-userd* *nvrm-ref-mems*))) (= off (nvrm-const "NVC56F_USERD_GPPUT")))
         (setq *nvrm-ref-gp-put* v))
        ;; Pascal's USERD page is the channel's BAR1 page: the GPPUT write is the doorbell
        ((and (= (length b) 1024) (= off (+ 512 (nvrm-const "NVC06F_USERD_GPPUT"))))
         (setq *nvrm-ref-gp-put* v)
         (nvrm-ref-fire-doorbell)))
      (when (and (= (length b) (nvrm-const "NVC361_NV_USERMODE_SIZE"))
                 (= off (nvrm-const "NVC361_NOTIFY_CHANNEL_PENDING"))
                 (null (rassoc b *nvrm-ref-mems* :test #'eq))) ; the doorbell page, no memory of the same size
        (nvrm-ref-fire-doorbell))))
  nil)
(defhost host-nvrm-map-write64 ((map u32) (off u64) (v u64)) nil
  (let ((b (cdr (assoc map *nvrm-ref-maps* :test #'=))))
    (when b (dotimes (i 8) (setf (aref b (+ off i)) (ldb (byte 8 (* 8 i)) v)))))
  nil)
(defhost host-nvrm-map-read32 ((map u32) (off u64)) u32
  (let ((b (cdr (assoc map *nvrm-ref-maps* :test #'=))) (v 0))
    (if b (dotimes (i 4 v) (setq v (logior v (ash (aref b (+ off i)) (* 8 i))))) 0)))
(defhost host-nvrm-map-read64 ((map u32) (off u64)) u64
  (let ((b (cdr (assoc map *nvrm-ref-maps* :test #'=))) (v 0))
    (if b (dotimes (i 8 v) (setq v (logior v (ash (aref b (+ off i)) (* 8 i))))) 0)))
(defhost host-nvrm-map-write-arg ((map u32) (dst-off u64) (arg-off u32) (bytes u32)) nil
  (let ((b (cdr (assoc map *nvrm-ref-maps* :test #'=))))
    (when b (dotimes (i bytes) (setf (aref b (+ dst-off i)) (aref *nvrm-ref-arg* (+ arg-off i))))))
  nil)
(defhost host-nvrm-map-read-arg ((map u32) (src-off u64) (arg-off u32) (bytes u32)) nil
  (let ((b (cdr (assoc map *nvrm-ref-maps* :test #'=))))
    (when b (dotimes (i bytes) (setf (aref *nvrm-ref-arg* (+ arg-off i)) (aref b (+ src-off i))))))
  nil)
(defhost host-nvrm-map-zero ((map u32) (dst-off u64) (bytes u32)) nil
  (let ((b (cdr (assoc map *nvrm-ref-maps* :test #'=))))
    (when b (dotimes (i bytes) (setf (aref b (+ dst-off i)) 0))))
  nil)
(defhost host-nvrm-fence () nil nil)
(defhost host-nvrm-errno () s32 *nvrm-ref-errno*)
(defhost host-nvrm-say-errno ((e s32)) nil
  (format t "~A" (case e (2 "No such file or directory") (13 "Permission denied")
                         (22 "Invalid argument") (38 "Function not implemented") (t "error")))
  nil)
(defhost host-nvrm-now-ns () u64 (incf *nvrm-ref-ns* 1000000))

;;; ---- Field accessors & Linux NVRM client operations -------------------------------------------------

(defmacro nvrm-put (base struct field value)
  (destructuring-bind (off bytes) (kmd-field struct field)
    (ecase bytes
      (1 `(host-nvrm-arg-set8 (+ ,base ,off) ,value))
      (2 `(host-nvrm-arg-set16 (+ ,base ,off) ,value))
      (4 `(host-nvrm-arg-set32 (+ ,base ,off) ,value))
      (8 `(host-nvrm-arg-set64 (+ ,base ,off) ,value)))))

(defmacro nvrm-get (base struct field)
  (destructuring-bind (off bytes) (kmd-field struct field)
    (ecase bytes
      (1 `(host-nvrm-arg-get8 (+ ,base ,off)))
      (2 `(host-nvrm-arg-get16 (+ ,base ,off)))
      (4 `(host-nvrm-arg-get32 (+ ,base ,off)))
      (8 `(host-nvrm-arg-get64 (+ ,base ,off))))))

(defstruct (nvrm-linux (:conc-name nvrml-))
  (ctl-fd -1 :type s32)
  (dev-fd -1 :type s32)
  (minor 0 :type u32)
  (pci-domain 0 :type u32)
  (pci-bus 0 :type u32)
  (pci-slot 0 :type u32)
  (pci-func 0 :type u32)
  (vendor-id 0 :type u32)
  (device-id 0 :type u32)
  (gpu-id 0 :type u32)
  (fb-size 0 :type u64)                 ; nv_ioctl_card_info.fb_size: the BAR1 aperture, not the VRAM
  (vram-kib 0 :type u64)                ; NV2080_CTRL_FB_INFO_INDEX_RAM_SIZE (nvrm-linux-rm-get-vram)
  (ver-reply 0 :type u32)
  (rm-client 0 :type u32)
  (hdevice 0 :type u32)
  (hsubdevice 0 :type u32)
  (arch-id 0 :type u32)
  (impl-id 0 :type u32)
  (rev-id 0 :type u32)
  (subrev-id 0 :type u32)
  (sm 0 :type u32)
  (compute-class 0 :type u32))

(defun nvrm-arg-zero-range (off bytes)
  (declare (type u32 off bytes))
  (let ((i 0))
    (declare (type u32 i))
    (loop while (< i bytes) do
      (host-nvrm-arg-set32 (+ off i) 0)
      (incf i 4)))
  nil)

(defun nvrm-linux-open-ctl (n)
  "Open /dev/nvidiactl into N -> 1 on success, 0 on failure (check HOST-NVRM-ERRNO)."
  (declare (type nvrm-linux n))
  (let ((fd (host-nvrm-open "/dev/nvidiactl" -1)))
    (declare (type s32 fd))
    (if (>= fd 0)
        (progn (setf (nvrml-ctl-fd n) fd) 1)
        0)))

(defun nvrm-linux-check-version (n)
  "Query NV_ESC_CHECK_VERSION_STR; leaves version string at arg offset 8 -> 0 or -errno."
  (declare (type nvrm-linux n))
  (host-nvrm-arg-clear)
  (nvrm-put 0 "nv_ioctl_rm_api_version" "cmd" (nvrm-linux-const "NV_RM_API_VERSION_CMD_QUERY"))
  (let ((rc (host-nvrm-ioctl (nvrml-ctl-fd n) (nvrm-linux-const "NV_IOCTL_CHECK_VERSION_STR"))))
    (declare (type s32 rc))
    (when (= rc 0)
      (setf (nvrml-ver-reply n) (nvrm-get 0 "nv_ioctl_rm_api_version" "reply")))
    rc))

(defun nvrm-linux-query-card-info (n vendor-id &optional (place #xFFFFFFFF))
  "Query NV_ESC_CARD_INFO and populate N with the first valid card matching VENDOR-ID (0 = any) and, unless it is all
ones, the PLACE on the bus (gpucard:pci-place) -> 1 or 0."
  (declare (type nvrm-linux n) (type u32 vendor-id place))
  (host-nvrm-arg-clear)
  (let ((rc (host-nvrm-ioctl (nvrml-ctl-fd n) (nvrm-linux-const "NV_IOCTL_CARD_INFO"))))
    (declare (type s32 rc))
    (when (/= rc 0) (return-from nvrm-linux-query-card-info 0))
    (let ((stride (nvrm-sizeof "nv_ioctl_card_info"))
          (i 0))
      (declare (type u32 stride i))
      (loop while (< i (nvrm-linux-const "NV_MAX_DEVICES")) do
        (let* ((base (* i stride))
               (valid (nvrm-get base "nv_ioctl_card_info" "valid")))
          (declare (type u32 base valid))
          (when (/= valid 0)
            (let* ((pbase (+ base (nvrm-off "nv_ioctl_card_info" "pci_info")))
                   (vid (wrap 32 (nvrm-get pbase "nv_pci_info" "vendor_id"))))
              (declare (type u32 pbase vid))
              (when (and (or (= vendor-id 0) (= vid vendor-id))
                         (or (= place #xFFFFFFFF)
                             (= place (wrap 32 (logior (ash (wrap 32 (nvrm-get pbase "nv_pci_info" "domain")) 16)
                                                       (ash (wrap 32 (nvrm-get pbase "nv_pci_info" "bus")) 8)
                                                       (ash (wrap 32 (nvrm-get pbase "nv_pci_info" "slot")) 3)
                                                       (wrap 32 (nvrm-get pbase "nv_pci_info" "function")))))))
                (setf (nvrml-pci-domain n) (nvrm-get pbase "nv_pci_info" "domain")
                      (nvrml-pci-bus n) (wrap 32 (nvrm-get pbase "nv_pci_info" "bus"))
                      (nvrml-pci-slot n) (wrap 32 (nvrm-get pbase "nv_pci_info" "slot"))
                      (nvrml-pci-func n) (wrap 32 (nvrm-get pbase "nv_pci_info" "function"))
                      (nvrml-vendor-id n) vid
                      (nvrml-device-id n) (wrap 32 (nvrm-get pbase "nv_pci_info" "device_id"))
                      (nvrml-gpu-id n) (nvrm-get base "nv_ioctl_card_info" "gpu_id")
                      (nvrml-fb-size n) (nvrm-get base "nv_ioctl_card_info" "fb_size")
                      (nvrml-minor n) (nvrm-get base "nv_ioctl_card_info" "minor_number"))
                (return-from nvrm-linux-query-card-info 1)))))
        (incf i)))
    0))

(defun nvrm-linux-open-dev (n minor)
  "Open /dev/nvidia<MINOR> and register ctl_fd via NV_ESC_REGISTER_FD -> 0 or -errno."
  (declare (type nvrm-linux n) (type u32 minor))
  (let ((fd (host-nvrm-open "/dev/nvidia" (sext 32 minor))))
    (declare (type s32 fd))
    (when (< fd 0) (return-from nvrm-linux-open-dev fd))
    (host-nvrm-arg-clear)
    (nvrm-put 0 "nv_ioctl_register_fd" "ctl_fd" (nvrml-ctl-fd n))
    (let ((rc (host-nvrm-ioctl fd (nvrm-linux-const "NV_IOCTL_REGISTER_FD"))))
      (declare (type s32 rc))
      (if (= rc 0)
          (progn (setf (nvrml-dev-fd n) fd (nvrml-minor n) minor) 0)
          (progn (host-nvrm-close fd) rc)))))

(defun nvrm-linux-open (n &optional (place #xFFFFFFFF))
  "Open /dev/nvidiactl, verify version, discover the NVIDIA GPU at PLACE (nvrm-linux-query-card-info), or the first, and
open/register /dev/nvidiaN -> 1 or 0."
  (declare (type nvrm-linux n) (type u32 place))
  (when (= (nvrm-linux-open-ctl n) 0) (return-from nvrm-linux-open 0))
  (when (/= (nvrm-linux-check-version n) 0)
    (nvrm-linux-close n)
    (return-from nvrm-linux-open 0))
  (when (= (nvrm-linux-query-card-info n (nvrm-const "PCI_VENDOR_NVIDIA") place) 0)
    (nvrm-linux-close n)
    (return-from nvrm-linux-open 0))
  (when (/= (nvrm-linux-open-dev n (nvrml-minor n)) 0)
    (nvrm-linux-close n)
    (return-from nvrm-linux-open 0))
  1)

(defun nvrm-linux-rm-free (n hroot hparent hobj)
  "Invoke NV_ESC_RM_FREE (NVOS00_PARAMETERS) -> RM status (0 = OK, -1 on ioctl error)."
  (declare (type nvrm-linux n) (type u32 hroot hparent hobj))
  (nvrm-arg-zero-range 0 (nvrm-sizeof "nvos00_parameters"))
  (nvrm-put 0 "nvos00_parameters" "h_root" hroot)
  (nvrm-put 0 "nvos00_parameters" "h_object_parent" hparent)
  (nvrm-put 0 "nvos00_parameters" "h_object_old" hobj)
  (let ((rc (host-nvrm-ioctl (nvrml-ctl-fd n) (nvrm-linux-const "NV_IOCTL_RM_FREE"))))
    (declare (type s32 rc))
    (if (= rc 0) (sext 32 (nvrm-get 0 "nvos00_parameters" "status")) -1)))

(defun nvrm-linux-close (n)
  "Free active RM subdevice/device/root handles and close /dev/nvidia* fds."
  (declare (type nvrm-linux n))
  (let ((ctl (nvrml-ctl-fd n))
        (hc (nvrml-rm-client n)))
    (declare (type s32 ctl) (type u32 hc))
    (when (and (>= ctl 0) (/= hc 0))
      (when (/= (nvrml-hsubdevice n) 0)
        (nvrm-linux-rm-free n hc (nvrml-hdevice n) (nvrml-hsubdevice n))
        (setf (nvrml-hsubdevice n) 0))
      (when (/= (nvrml-hdevice n) 0)
        (nvrm-linux-rm-free n hc hc (nvrml-hdevice n))
        (setf (nvrml-hdevice n) 0))
      (nvrm-linux-rm-free n hc hc hc)
      (setf (nvrml-rm-client n) 0))
    (when (>= (nvrml-dev-fd n) 0)
      (host-nvrm-close (nvrml-dev-fd n))
      (setf (nvrml-dev-fd n) -1))
    (when (>= ctl 0)
      (host-nvrm-close ctl)
      (setf (nvrml-ctl-fd n) -1)))
  nil)

(defun nvrm-linux-rm-alloc (n hroot hparent hnew hclass params-off params-size)
  "Invoke NV_ESC_RM_ALLOC (NVOS64_PARAMETERS) using params at PARAMS-OFF -> RM status (-1 on ioctl error)."
  (declare (type nvrm-linux n) (type u32 hroot hparent hnew hclass params-off params-size))
  (nvrm-arg-zero-range 0 (nvrm-sizeof "nvos64_parameters"))
  (nvrm-put 0 "nvos64_parameters" "h_root" hroot)
  (nvrm-put 0 "nvos64_parameters" "h_object_parent" hparent)
  (nvrm-put 0 "nvos64_parameters" "h_object_new" hnew)
  (nvrm-put 0 "nvos64_parameters" "h_class" hclass)
  (nvrm-put 0 "nvos64_parameters" "p_alloc_parms" (if (> params-size 0) (host-nvrm-arg-addr params-off) 0))
  (nvrm-put 0 "nvos64_parameters" "params_size" params-size)
  (let ((rc (host-nvrm-ioctl (nvrml-ctl-fd n) (nvrm-linux-const "NV_IOCTL_RM_ALLOC"))))
    (declare (type s32 rc))
    (if (= rc 0) (sext 32 (nvrm-get 0 "nvos64_parameters" "status")) -1)))

(defun nvrm-linux-rm-alloc-root (n)
  "Allocate an NV01_ROOT_CLIENT handle -> hClient or 0."
  (declare (type nvrm-linux n))
  (let ((st (nvrm-linux-rm-alloc n 0 0 0 (nvrm-const "NV01_ROOT_CLIENT") 0 0)))
    (declare (type s32 st))
    (if (= st 0)
        (let ((hc (nvrm-get 0 "nvos64_parameters" "h_object_new")))
          (declare (type u32 hc))
          (setf (nvrml-rm-client n) hc)
          hc)
        0)))

(defun nvrm-linux-rm-alloc-device (n hnew dev-id)
  "Allocate an NV01_DEVICE_0 handle HNEW for DEV-ID under N's RM client -> RM status."
  (declare (type nvrm-linux n) (type u32 hnew dev-id))
  (let ((poff 256)
        (hc (nvrml-rm-client n)))
    (declare (type u32 poff hc))
    (nvrm-arg-zero-range poff (nvrm-sizeof "nv0080_alloc_parameters"))
    (nvrm-put poff "nv0080_alloc_parameters" "device_id" dev-id)
    (let ((st (nvrm-linux-rm-alloc n hc hc hnew (nvrm-const "NV01_DEVICE_0")
                                   poff (nvrm-sizeof "nv0080_alloc_parameters"))))
      (declare (type s32 st))
      (when (= st 0) (setf (nvrml-hdevice n) hnew))
      st)))

(defun nvrm-linux-rm-alloc-subdevice (n hdevice hnew subdev-id)
  "Allocate an NV20_SUBDEVICE_0 handle HNEW under HDEVICE -> RM status."
  (declare (type nvrm-linux n) (type u32 hdevice hnew subdev-id))
  (let ((poff 256))
    (declare (type u32 poff))
    (nvrm-arg-zero-range poff (nvrm-sizeof "nv2080_alloc_parameters"))
    (nvrm-put poff "nv2080_alloc_parameters" "sub_device_id" subdev-id)
    (let ((st (nvrm-linux-rm-alloc n (nvrml-rm-client n) hdevice hnew (nvrm-const "NV20_SUBDEVICE_0")
                                   poff (nvrm-sizeof "nv2080_alloc_parameters"))))
      (declare (type s32 st))
      (when (= st 0) (setf (nvrml-hsubdevice n) hnew))
      st)))

(defun nvrm-linux-rm-alloc-vaspace (n hdevice hnew)
  "Allocate a FERMI_VASPACE_A handle HNEW under HDEVICE -> RM status."
  (declare (type nvrm-linux n) (type u32 hdevice hnew))
  (let ((poff 256))
    (declare (type u32 poff))
    (nvrm-arg-zero-range poff (nvrm-sizeof "nv_vaspace_alloc_params"))
    (nvrm-linux-rm-alloc n (nvrml-rm-client n) hdevice hnew (nvrm-const "FERMI_VASPACE_A")
                         poff (nvrm-sizeof "nv_vaspace_alloc_params"))))

(defun nvrm-linux-rm-control (n hobject cmd params-off params-size)
  "Invoke NV_ESC_RM_CONTROL (NVOS54_PARAMETERS) with params at PARAMS-OFF -> RM status (-1 on ioctl error)."
  (declare (type nvrm-linux n) (type u32 hobject cmd params-off params-size))
  (nvrm-arg-zero-range 0 (nvrm-sizeof "nvos54_parameters"))
  (nvrm-put 0 "nvos54_parameters" "h_client" (nvrml-rm-client n))
  (nvrm-put 0 "nvos54_parameters" "h_object" hobject)
  (nvrm-put 0 "nvos54_parameters" "cmd" cmd)
  (nvrm-put 0 "nvos54_parameters" "params" (if (> params-size 0) (host-nvrm-arg-addr params-off) 0))
  (nvrm-put 0 "nvos54_parameters" "params_size" params-size)
  (let ((rc (host-nvrm-ioctl (nvrml-ctl-fd n) (nvrm-linux-const "NV_IOCTL_RM_CONTROL"))))
    (declare (type s32 rc))
    (if (= rc 0) (sext 32 (nvrm-get 0 "nvos54_parameters" "status")) -1)))

(defun nvrm-linux-rm-get-attached-ids (n params-off)
  "Invoke NV0000_CTRL_CMD_GPU_GET_ATTACHED_IDS storing 32 u32 IDs at PARAMS-OFF -> RM status."
  (declare (type nvrm-linux n) (type u32 params-off))
  (nvrm-arg-zero-range params-off (nvrm-sizeof "nv0000_ctrl_gpu_get_attached_ids_params"))
  (nvrm-linux-rm-control n (nvrml-rm-client n) (nvrm-const "NV0000_CTRL_CMD_GPU_GET_ATTACHED_IDS")
                         params-off (nvrm-sizeof "nv0000_ctrl_gpu_get_attached_ids_params")))

(defun nvrm-linux-rm-get-arch-info (n hsubdev)
  "Query NV2080_CTRL_CMD_MC_GET_ARCH_INFO on HSUBDEV; updates arch, impl, rev, subrev, sm, compute-class."
  (declare (type nvrm-linux n) (type u32 hsubdev))
  (let ((poff 256))
    (declare (type u32 poff))
    (nvrm-arg-zero-range poff (nvrm-sizeof "nv_rm_mc_arch_info"))
    (let ((st (nvrm-linux-rm-control n hsubdev (nvrm-const "NV2080_CTRL_CMD_MC_GET_ARCH_INFO")
                                     poff (nvrm-sizeof "nv_rm_mc_arch_info"))))
      (declare (type s32 st))
      (when (= st 0)
        (let* ((arch (nvrm-get poff "nv_rm_mc_arch_info" "architecture"))
               (impl (nvrm-get poff "nv_rm_mc_arch_info" "implementation"))
               (rev (nvrm-get poff "nv_rm_mc_arch_info" "revision"))
               (subrev (wrap 32 (nvrm-get poff "nv_rm_mc_arch_info" "sub_revision")))
               (sm (nvrm-arch-sm-code arch impl)))
          (declare (type u32 arch impl rev subrev sm))
          (setf (nvrml-arch-id n) arch
                (nvrml-impl-id n) impl
                (nvrml-rev-id n) rev
                (nvrml-subrev-id n) subrev
                (nvrml-sm n) sm
                (nvrml-compute-class n) (nvrm-compute-class-for-sm sm))))
      st)))

(defun nvrm-linux-rm-get-vram (n hsubdev)
  "Query NV2080_CTRL_CMD_FB_GET_INFO_V2 RAM_SIZE on HSUBDEV ([NVRM-ABI] ctrl2080fb.h: the KiB of framebuffer
memory physically on the subdevice); updates vram-kib -> RM status."
  (declare (type nvrm-linux n) (type u32 hsubdev))
  (let* ((poff 256)
         (lst (+ poff (nvrm-off "nv2080_ctrl_fb_get_info_v2_params" "fb_info_list"))))
    (declare (type u32 poff lst))
    (nvrm-arg-zero-range poff (nvrm-sizeof "nv2080_ctrl_fb_get_info_v2_params"))
    (nvrm-put poff "nv2080_ctrl_fb_get_info_v2_params" "fb_info_list_size" 1)
    (host-nvrm-arg-set32 lst (nvrm-const "NV2080_CTRL_FB_INFO_INDEX_RAM_SIZE"))
    (let ((st (nvrm-linux-rm-control n hsubdev (nvrm-const "NV2080_CTRL_CMD_FB_GET_INFO_V2")
                                     poff (nvrm-sizeof "nv2080_ctrl_fb_get_info_v2_params"))))
      (declare (type s32 st))
      (when (= st 0)
        (setf (nvrml-vram-kib n) (wrap 64 (host-nvrm-arg-get32 (+ lst 4)))))
      st)))

;;; ---- Argument-block QMD & pushbuffer wrappers by compute class (qmd.lisp, qmd2.lisp, qmd3.lisp) -----

(defun nvrm-arg-qmd-init (arg-off class-id prog-gpu-va gx gy gz bx by bz gpr-count)
  "Populate the 256-byte QMD of CLASS-ID's version in the argument block at ARG-OFF -> 256."
  (declare (type u32 arg-off class-id gx gy gz bx by bz gpr-count) (type u64 prog-gpu-va))
  (nvrm-qmd-init-class-body host-nvrm-arg-get32 host-nvrm-arg-set32
                            arg-off class-id prog-gpu-va gx gy gz bx by bz gpr-count))

(defun nvrm-arg-qmd-set-cbuf (arg-off class-id slot cb-gpu-va cb-bytes)
  "Configure constant buffer SLOT (0..7) of CLASS-ID's QMD in the argument block at ARG-OFF."
  (declare (type u32 arg-off class-id slot cb-bytes) (type u64 cb-gpu-va))
  (nvrm-qmd-set-cbuf-class-body host-nvrm-arg-get32 host-nvrm-arg-set32
                                arg-off class-id slot cb-gpu-va cb-bytes))

(defun nvrm-arg-qmd-set-release (arg-off class-id slot sem-gpu-va payload)
  "Configure RELEASE slot SLOT (0 or 1) of CLASS-ID's QMD, a 4-word FE_SYSMEMBAR release, at ARG-OFF."
  (declare (type u32 arg-off class-id slot payload) (type u64 sem-gpu-va))
  (nvrm-qmd-set-release-class-body host-nvrm-arg-get32 host-nvrm-arg-set32
                                   arg-off class-id slot sem-gpu-va payload))

(defun nvrm-arg-qmd-set-shared (arg-off class-id shared-bytes barrier-count)
  "Configure CTA shared memory and BARRIER_COUNT of CLASS-ID's QMD in the argument block at ARG-OFF."
  (declare (type u32 arg-off class-id shared-bytes barrier-count))
  (nvrm-qmd-set-shared-class-body host-nvrm-arg-get32 host-nvrm-arg-set32
                                  arg-off class-id shared-bytes barrier-count))

(defun nvrm-arg-pb-emit-compute-bind (arg-off class-id)
  "Emit subchannel-1 compute object bind + init state into the argument block at ARG-OFF -> 84."
  (declare (type u32 arg-off class-id))
  (nvrm-pb-emit-compute-bind-body host-nvrm-arg-set32 arg-off class-id))

(defun nvrm-arg-pb-emit-compute-init (arg-off)
  "Emit subchannel-1 shared/local memory window state into the argument block at ARG-OFF -> 24."
  (declare (type u32 arg-off))
  (nvrm-pb-emit-compute-init-body host-nvrm-arg-set32 arg-off))

(defun nvrm-arg-pb-emit-qmd-launch (arg-off qmd-gpu-va class-id)
  "Emit cache invalidation, SEND_PCAS_A and CLASS-ID's signalling method at ARG-OFF -> 24."
  (declare (type u32 arg-off class-id) (type u64 qmd-gpu-va))
  (nvrm-pb-emit-qmd-launch-class-body host-nvrm-arg-set32 arg-off qmd-gpu-va class-id))

(defun nvrm-arg-pb-emit-program-region (arg-off region-gpu-va)
  "Emit subchannel-1 SET_PROGRAM_REGION_A/B (#x1608/#x160C) for Pascal QMD v2.01 at ARG-OFF -> 12."
  (declare (type u32 arg-off) (type u64 region-gpu-va))
  (nvrm-pb-emit-program-region-body host-nvrm-arg-set32 arg-off region-gpu-va))

(defun nvrm-arg-pb-emit-sem-release (arg-off gpu-va payload)
  "Emit a 5-dword NVC56F_SEMAPHOREA..D WFI release packet in the argument block at ARG-OFF -> 20."
  (declare (type u32 arg-off payload) (type u64 gpu-va))
  (nvrm-pb-emit-sem-release-body host-nvrm-arg-set32 arg-off gpu-va payload))

(defun nvrm-arg-pb-emit-3d-bind (arg-off class-id)
  "Write SET_OBJECT of the 3D class CLASS-ID on its subchannel at ARG-OFF -> 8 (bytes)."
  (declare (type u32 arg-off class-id))
  (nvrm-3d-emit-bind-body host-nvrm-arg-set32 arg-off class-id))

(defun nvrm-arg-pb-emit-3d-release (arg-off gpu-va payload)
  "Write the 3D engine's semaphore release of PAYLOAD at GPU-VA at ARG-OFF -> 20 (bytes)."
  (declare (type u32 arg-off payload) (type u64 gpu-va))
  (nvrm-3d-emit-release-body host-nvrm-arg-set32 arg-off gpu-va payload))

(defun nvrm-arg-pb-emit-3d-clear (arg-off gpu-va pitch width height format x0 y0 x1 y1 r g b a)
  "Write at ARG-OFF the 3D class's clear (cls3d.lisp) of pixels X0 <= x < X1, Y0 <= y < Y1 of a linear colour target
-> bytes, or 0 for what it cannot do: an address or pitch that is no multiple of 128, a size past 16384, a rectangle
that is empty or leaves the target."
  (declare (type u32 arg-off pitch width height format x0 y0 x1 y1 r g b a) (type u64 gpu-va))
  (if (or (= gpu-va 0) (/= (logand gpu-va 127) 0) (= pitch 0) (/= (logand pitch 127) 0) (> pitch #xFFFFFFF)
          (> width 16384) (> height 16384) (>= x0 x1) (>= y0 y1) (> x1 width) (> y1 height))
      0
      (nvrm-3d-emit-clear-body host-nvrm-arg-set32 arg-off gpu-va pitch width height format x0 y0 x1 y1 r g b a)))

(define-nvrm-sm89-builders nvrm-arg-sm89 host-nvrm-arg-get32 host-nvrm-arg-set32)
(define-nvrm-sm61-kernels nvrm-arg-sm61 host-nvrm-arg-set32)

;;; ---- Linux RM memory, VA, channel, TSG, usermode and compute wrappers -------------------------------

(defun nvrm-linux-rm-alloc-mem (n hdevice hnew class-id bytes attr attr2 &optional (type 0))
  "Allocate an RM memory object HNEW of CLASS-ID and BYTES bytes, of TYPE (NVOS32_TYPE_*: an image), under HDEVICE -> RM status."
  (declare (type nvrm-linux n) (type u32 hdevice hnew class-id attr attr2 type) (type u64 bytes))
  (let ((poff 256))
    (declare (type u32 poff))
    (nvrm-arg-zero-range poff (nvrm-sizeof "nv_memory_allocation_params"))
    (nvrm-put poff "nv_memory_allocation_params" "owner" (nvrml-rm-client n))
    (nvrm-put poff "nv_memory_allocation_params" "type" type)
    (nvrm-put poff "nv_memory_allocation_params" "flags" (nvrm-const "NVOS32_ALLOC_FLAGS_ALIGNMENT_FORCE"))
    (nvrm-put poff "nv_memory_allocation_params" "attr" attr)
    (nvrm-put poff "nv_memory_allocation_params" "attr2" attr2)
    (nvrm-put poff "nv_memory_allocation_params" "size" bytes)
    (nvrm-put poff "nv_memory_allocation_params" "alignment" 4096)
    (nvrm-linux-rm-alloc n (nvrml-rm-client n) hdevice hnew class-id
                         poff (nvrm-sizeof "nv_memory_allocation_params"))))

(defun nvrm-linux-rm-alloc-sysmem (n hdevice hnew bytes attr attr2)
  "Allocate an NV01_MEMORY_SYSTEM object HNEW of BYTES bytes under HDEVICE -> RM status."
  (declare (type nvrm-linux n) (type u32 hdevice hnew attr attr2) (type u64 bytes))
  (nvrm-linux-rm-alloc-mem n hdevice hnew (nvrm-const "NV01_MEMORY_SYSTEM") bytes attr attr2))

(defun nvrm-linux-rm-alloc-vram (n hdevice hnew bytes attr attr2 &optional (type 0))
  "Allocate an NV01_MEMORY_LOCAL_USER (VRAM) object HNEW of BYTES bytes under HDEVICE -> RM status."
  (declare (type nvrm-linux n) (type u32 hdevice hnew attr attr2 type) (type u64 bytes))
  (nvrm-linux-rm-alloc-mem n hdevice hnew (nvrm-const "NV01_MEMORY_LOCAL_USER") bytes attr attr2 type))

(defun nvrm-linux-rm-alloc-virt-range (n hdevice hvaspace hnew offset limit)
  "Allocate an NV01_MEMORY_VIRTUAL range [OFFSET, LIMIT] inside HVASPACE -> RM status."
  (declare (type nvrm-linux n) (type u32 hdevice hvaspace hnew) (type u64 offset limit))
  (let ((poff 256))
    (declare (type u32 poff))
    (nvrm-arg-zero-range poff (nvrm-sizeof "nv_memory_virtual_allocation_params"))
    (nvrm-put poff "nv_memory_virtual_allocation_params" "offset" offset)
    (nvrm-put poff "nv_memory_virtual_allocation_params" "limit" limit)
    (nvrm-put poff "nv_memory_virtual_allocation_params" "h_vaspace" hvaspace)
    (nvrm-linux-rm-alloc n (nvrml-rm-client n) hdevice hnew (nvrm-const "NV01_MEMORY_VIRTUAL")
                         poff (nvrm-sizeof "nv_memory_virtual_allocation_params"))))

(defun nvrm-linux-rm-map-memory (n hdev-or-sub hmem offset length flags map-fd)
  "Invoke NV_ESC_RM_MAP_MEMORY on ctl_fd with MAP-FD; leaves p_linear_address in nvos33_parameters -> RM status."
  (declare (type nvrm-linux n) (type u32 hdev-or-sub hmem flags) (type u64 offset length) (type s32 map-fd))
  (let ((pbase (nvrm-off "nv_ioctl_nvos33_with_fd" "params")))
    (declare (type u32 pbase))
    (nvrm-arg-zero-range 0 (nvrm-sizeof "nv_ioctl_nvos33_with_fd"))
    (nvrm-put pbase "nvos33_parameters" "h_client" (nvrml-rm-client n))
    (nvrm-put pbase "nvos33_parameters" "h_device" hdev-or-sub)
    (nvrm-put pbase "nvos33_parameters" "h_memory" hmem)
    (nvrm-put pbase "nvos33_parameters" "offset" offset)
    (nvrm-put pbase "nvos33_parameters" "length" length)
    (nvrm-put pbase "nvos33_parameters" "flags" flags)
    (nvrm-put 0 "nv_ioctl_nvos33_with_fd" "fd" map-fd)
    (let ((rc (host-nvrm-ioctl (nvrml-ctl-fd n) (nvrm-linux-const "NV_IOCTL_RM_MAP_MEMORY"))))
      (declare (type s32 rc))
      (if (= rc 0) (sext 32 (nvrm-get pbase "nvos33_parameters" "status")) -1))))

(defun nvrm-linux-rm-unmap-memory (n hdev-or-sub hmem linear-addr flags)
  "Invoke NV_ESC_RM_UNMAP_MEMORY using the saved LINEAR-ADDR from map-memory -> RM status."
  (declare (type nvrm-linux n) (type u32 hdev-or-sub hmem flags) (type u64 linear-addr))
  (nvrm-arg-zero-range 0 (nvrm-sizeof "nvos34_parameters"))
  (nvrm-put 0 "nvos34_parameters" "h_client" (nvrml-rm-client n))
  (nvrm-put 0 "nvos34_parameters" "h_device" hdev-or-sub)
  (nvrm-put 0 "nvos34_parameters" "h_memory" hmem)
  (nvrm-put 0 "nvos34_parameters" "p_linear_address" linear-addr)
  (nvrm-put 0 "nvos34_parameters" "flags" flags)
  (let ((rc (host-nvrm-ioctl (nvrml-ctl-fd n) (nvrm-linux-const "NV_IOCTL_RM_UNMAP_MEMORY"))))
    (declare (type s32 rc))
    (if (= rc 0) (sext 32 (nvrm-get 0 "nvos34_parameters" "status")) -1)))

(defun nvrm-linux-rm-map-memory-dma (n hdevice hdma hmem offset length flags dma-off)
  "Invoke NV_ESC_RM_MAP_MEMORY_DMA; leaves resulting GPU VA in nvos46_parameters.dma_offset -> RM status."
  (declare (type nvrm-linux n) (type u32 hdevice hdma hmem flags) (type u64 offset length dma-off))
  (nvrm-arg-zero-range 0 (nvrm-sizeof "nvos46_parameters"))
  (nvrm-put 0 "nvos46_parameters" "h_client" (nvrml-rm-client n))
  (nvrm-put 0 "nvos46_parameters" "h_device" hdevice)
  (nvrm-put 0 "nvos46_parameters" "h_dma" hdma)
  (nvrm-put 0 "nvos46_parameters" "h_memory" hmem)
  (nvrm-put 0 "nvos46_parameters" "offset" offset)
  (nvrm-put 0 "nvos46_parameters" "length" length)
  (nvrm-put 0 "nvos46_parameters" "flags" flags)
  (nvrm-put 0 "nvos46_parameters" "dma_offset" dma-off)
  (let ((rc (host-nvrm-ioctl (nvrml-ctl-fd n) (nvrm-linux-const "NV_IOCTL_RM_MAP_MEMORY_DMA"))))
    (declare (type s32 rc))
    (if (= rc 0) (sext 32 (nvrm-get 0 "nvos46_parameters" "status")) -1)))

(defun nvrm-linux-rm-unmap-memory-dma (n hdevice hdma hmem flags dma-off size)
  "Invoke NV_ESC_RM_UNMAP_MEMORY_DMA -> RM status."
  (declare (type nvrm-linux n) (type u32 hdevice hdma hmem flags) (type u64 dma-off size))
  (nvrm-arg-zero-range 0 (nvrm-sizeof "nvos47_parameters"))
  (nvrm-put 0 "nvos47_parameters" "h_client" (nvrml-rm-client n))
  (nvrm-put 0 "nvos47_parameters" "h_device" hdevice)
  (nvrm-put 0 "nvos47_parameters" "h_dma" hdma)
  (nvrm-put 0 "nvos47_parameters" "h_memory" hmem)
  (nvrm-put 0 "nvos47_parameters" "flags" flags)
  (nvrm-put 0 "nvos47_parameters" "dma_offset" dma-off)
  (nvrm-put 0 "nvos47_parameters" "size" size)
  (let ((rc (host-nvrm-ioctl (nvrml-ctl-fd n) (nvrm-linux-const "NV_IOCTL_RM_UNMAP_MEMORY_DMA"))))
    (declare (type s32 rc))
    (if (= rc 0) (sext 32 (nvrm-get 0 "nvos47_parameters" "status")) -1)))

(defun nvrm-linux-rm-alloc-channel-group (n hdevice hvaspace hnew engine-type)
  "Allocate a KEPLER_CHANNEL_GROUP_A (TSG) handle HNEW under HDEVICE -> RM status."
  (declare (type nvrm-linux n) (type u32 hdevice hvaspace hnew engine-type))
  (let ((poff 256))
    (declare (type u32 poff))
    (nvrm-arg-zero-range poff (nvrm-sizeof "nv_channel_group_alloc_params"))
    (nvrm-put poff "nv_channel_group_alloc_params" "h_vaspace" hvaspace)
    (nvrm-put poff "nv_channel_group_alloc_params" "engine_type" engine-type)
    (nvrm-linux-rm-alloc n (nvrml-rm-client n) hdevice hnew (nvrm-const "KEPLER_CHANNEL_GROUP_A")
                         poff (nvrm-sizeof "nv_channel_group_alloc_params"))))

(defun nvrm-linux-rm-alloc-ctxshare (n htsg hvaspace hnew flags)
  "Allocate a FERMI_CONTEXT_SHARE_A handle HNEW under TSG HTSG -> RM status."
  (declare (type nvrm-linux n) (type u32 htsg hvaspace hnew flags))
  (let ((poff 256))
    (declare (type u32 poff))
    (nvrm-arg-zero-range poff (nvrm-sizeof "nv_ctxshare_alloc_params"))
    (nvrm-put poff "nv_ctxshare_alloc_params" "h_vaspace" hvaspace)
    (nvrm-put poff "nv_ctxshare_alloc_params" "flags" flags)
    (nvrm-linux-rm-alloc n (nvrml-rm-client n) htsg hnew (nvrm-const "FERMI_CONTEXT_SHARE_A")
                         poff (nvrm-sizeof "nv_ctxshare_alloc_params"))))

(defun nvrm-linux-rm-alloc-channel (n htsg hctxshare huserd gp-gpu-va gp-entries engine-type hnew)
  "Allocate the GPFIFO channel class of N's SM under TSG HTSG (h_vaspace stays 0 per kernel_channel.c) -> RM status.
HUSERD 0 asks RM for the channel's own BAR1 USERD slot, as Pascal does ([NVDRIVER] channel.rs)."
  (declare (type nvrm-linux n) (type u32 htsg hctxshare huserd gp-entries engine-type hnew) (type u64 gp-gpu-va))
  (let ((poff 256))
    (declare (type u32 poff))
    (nvrm-arg-zero-range poff (nvrm-sizeof "nv_channel_alloc_params"))
    (nvrm-put poff "nv_channel_alloc_params" "gp_fifo_offset" gp-gpu-va)
    (nvrm-put poff "nv_channel_alloc_params" "gp_fifo_entries" gp-entries)
    (nvrm-put poff "nv_channel_alloc_params" "h_context_share" hctxshare)
    (nvrm-put poff "nv_channel_alloc_params" "h_vaspace" 0)
    (host-nvrm-arg-set32 (+ poff (nvrm-off "nv_channel_alloc_params" "h_userd_memory")) huserd)
    (host-nvrm-arg-set64 (+ poff (nvrm-off "nv_channel_alloc_params" "userd_offset")) 0)
    (nvrm-put poff "nv_channel_alloc_params" "engine_type" engine-type)
    (nvrm-linux-rm-alloc n (nvrml-rm-client n) htsg hnew (nvrm-channel-class-for-sm (nvrml-sm n))
                         poff (nvrm-sizeof "nv_channel_alloc_params"))))

(defun nvrm-linux-rm-alloc-compute (n hchannel hnew compute-class)
  "Allocate COMPUTE-CLASS (0xC5C0 Turing / 0xC7C0 Ampere / 0xC9C0 Ada) under HCHANNEL -> RM status."
  (declare (type nvrm-linux n) (type u32 hchannel hnew compute-class))
  (nvrm-linux-rm-alloc n (nvrml-rm-client n) hchannel hnew compute-class 0 0))

(defun nvrm-linux-rm-alloc-3d (n hchannel hnew class-3d)
  "Allocate the 3D class CLASS-3D under HCHANNEL, with no parameters as the compute class -> RM status."
  (declare (type nvrm-linux n) (type u32 hchannel hnew class-3d))
  (nvrm-linux-rm-alloc n (nvrml-rm-client n) hchannel hnew class-3d 0 0))

(defun nvrm-linux-rm-schedule-group (n htsg enable)
  "Invoke NVA06C_CTRL_CMD_GPFIFO_SCHEDULE on TSG HTSG -> RM status."
  (declare (type nvrm-linux n) (type u32 htsg enable))
  (let ((poff 256))
    (declare (type u32 poff))
    (nvrm-arg-zero-range poff 4)
    (nvrm-put poff "nva06f_ctrl_gpfifo_schedule_params" "b_enable" (wrap 8 enable))
    (nvrm-linux-rm-control n htsg (nvrm-const "NVA06C_CTRL_CMD_GPFIFO_SCHEDULE")
                           poff (nvrm-sizeof "nva06f_ctrl_gpfifo_schedule_params"))))

(defun nvrm-linux-rm-get-work-submit-token (n hchannel)
  "Query NVC36F_CTRL_CMD_GPFIFO_GET_WORK_SUBMIT_TOKEN; stores token at arg offset 256 -> RM status."
  (declare (type nvrm-linux n) (type u32 hchannel))
  (let ((poff 256))
    (declare (type u32 poff))
    (nvrm-arg-zero-range poff (nvrm-sizeof "nvc36f_ctrl_cmd_gpfifo_get_work_submit_token_params"))
    (nvrm-linux-rm-control n hchannel (nvrm-const "NVC36F_CTRL_CMD_GPFIFO_GET_WORK_SUBMIT_TOKEN")
                           poff (nvrm-sizeof "nvc36f_ctrl_cmd_gpfifo_get_work_submit_token_params"))))

(defun nvrm-linux-rm-alloc-usermode (n hsubdev hnew um-class)
  "Allocate UM-CLASS (0xC561 AMPERE_USERMODE_A for GA10x/AD10x) under HSUBDEV -> RM status."
  (declare (type nvrm-linux n) (type u32 hsubdev hnew um-class))
  (nvrm-linux-rm-alloc n (nvrml-rm-client n) hsubdev hnew um-class 0 0))

;;; ---- Linux NVRM compute channel / GPFIFO / doorbell / QMD v2.01-v3.00 execution ----------------------

(defstruct (nvrm-linux-exec (:conc-name nvrmx-))
  (sm 0 :type u32)
  (hvaspace 0 :type u32)
  (hvirt 0 :type u32)
  (huserd 0 :type u32)
  (userd-hobj 0 :type u32)
  (hbuf 0 :type u32)
  (htsg 0 :type u32)
  (hctxshare 0 :type u32)
  (hchannel 0 :type u32)
  (hcompute 0 :type u32)
  (h3d 0 :type u32)                     ; the 3D object, 0: the channel has none, and the two fields below say why
  (step-3d 0 :type u32)                 ; 0 no reason, 1 RM refused the object, 2 the channel stopped at its bind,
                                        ; 3 a step after the object was made failed
  (err-3d 0 :type s32)
  (husermode 0 :type u32)
  (userd-fd -1 :type s32)
  (userd-map 0 :type u32)
  (userd-lin 0 :type u64)
  (userd-off 0 :type u32)              ; of the USERD in the mapped page: Pascal's channels share one, 512 bytes each
  (buf-fd -1 :type s32)
  (buf-map 0 :type u32)
  (buf-lin 0 :type u64)
  (buf-gpu-va 0 :type u64)
  (buf-bytes 0 :type u32)
  (um-fd -1 :type s32)
  (um-map 0 :type u32)
  (um-lin 0 :type u64)
  (gp-entries 1024 :type u32)
  (gp-put 0 :type u32)
  (cmd-base #x3000 :type u32)
  (cmd-bytes 0 :type u32)
  (sem-off #x2000 :type u32)
  (compute-class 0 :type u32)
  (class-3d 0 :type u32)
  (usermode-class 0 :type u32)
  (work-token 0 :type u32)
  (next-hmem #xD0000100 :type u32)      ; the handle of the next buffer (nvrm-linux-mem-alloc)
  (fail-step 0 :type u32)
  (last-err 0 :type s32)
  (free-err 0 :type s32))

(defun nvrm-linux-exec-record-free (e st)
  (declare (type nvrm-linux-exec e) (type s32 st))
  (when (and (/= st 0) (= (nvrmx-free-err e) 0))
    (setf (nvrmx-free-err e) st))
  nil)

(defun nvrm-linux-exec-unmap-userd (e n)
  "Unmap E's USERD page (host mapping, RM mapping of USERD-HOBJ and fd) -> nil.
USERD-HOBJ is the USERD memory object on Turing and later, or the channel itself on Pascal."
  (declare (type nvrm-linux-exec e) (type nvrm-linux n))
  (when (/= (nvrmx-userd-map e) 0)
    (host-nvrm-unmap (nvrmx-userd-map e))
    (setf (nvrmx-userd-map e) 0
          (nvrmx-userd-off e) 0))
  (when (and (/= (nvrmx-userd-lin e) 0) (/= (nvrmx-userd-hobj e) 0)
             (/= (nvrml-rm-client n) 0) (/= (nvrml-hdevice n) 0))
    (nvrm-linux-exec-record-free e (nvrm-linux-rm-unmap-memory n (nvrml-hdevice n)
                                                                 (nvrmx-userd-hobj e) (nvrmx-userd-lin e) 0))
    (setf (nvrmx-userd-lin e) 0))
  (when (>= (nvrmx-userd-fd e) 0)
    (host-nvrm-close (nvrmx-userd-fd e))
    (setf (nvrmx-userd-fd e) -1))
  (setf (nvrmx-userd-hobj e) 0)
  nil)

(defun nvrm-linux-exec-stop (e n)
  "Free the doorbell, 3D and compute objects, channel, context share and TSG: after it the GPU runs nothing of E, also
after a hung dispatch, and buffers in E's virtual range may be freed. nvrm-linux-exec-close frees the rest
-> first non-zero RM status or 0."
  (declare (type nvrm-linux-exec e) (type nvrm-linux n))
  (let ((hc (nvrml-rm-client n))
        (hdev (nvrml-hdevice n))
        (hsub (nvrml-hsubdevice n)))
    (declare (type u32 hc hdev hsub))
    (when (/= (nvrmx-um-map e) 0)
      (host-nvrm-unmap (nvrmx-um-map e))
      (setf (nvrmx-um-map e) 0))
    (when (and (/= (nvrmx-um-lin e) 0) (/= hc 0) (/= hsub 0) (/= (nvrmx-husermode e) 0))
      (nvrm-linux-exec-record-free e (nvrm-linux-rm-unmap-memory n hsub (nvrmx-husermode e) (nvrmx-um-lin e) 0))
      (setf (nvrmx-um-lin e) 0))
    (when (>= (nvrmx-um-fd e) 0)
      (host-nvrm-close (nvrmx-um-fd e))
      (setf (nvrmx-um-fd e) -1))
    (when (and (/= (nvrmx-husermode e) 0) (/= hc 0) (/= hsub 0))
      (nvrm-linux-exec-record-free e (nvrm-linux-rm-free n hc hsub (nvrmx-husermode e)))
      (setf (nvrmx-husermode e) 0))
    ;; On Pascal the USERD page is the channel's BAR1 page: release its mapping before the channel.
    (when (and (/= (nvrmx-userd-hobj e) 0) (= (nvrmx-userd-hobj e) (nvrmx-hchannel e)))
      (nvrm-linux-exec-unmap-userd e n))
    (when (and (/= (nvrmx-h3d e) 0) (/= hc 0) (/= (nvrmx-hchannel e) 0))
      (nvrm-linux-exec-record-free e (nvrm-linux-rm-free n hc (nvrmx-hchannel e) (nvrmx-h3d e)))
      (setf (nvrmx-h3d e) 0))
    (when (and (/= (nvrmx-hcompute e) 0) (/= hc 0) (/= (nvrmx-hchannel e) 0))
      (nvrm-linux-exec-record-free e (nvrm-linux-rm-free n hc (nvrmx-hchannel e) (nvrmx-hcompute e)))
      (setf (nvrmx-hcompute e) 0))
    (when (and (/= (nvrmx-hchannel e) 0) (/= hc 0) (/= (nvrmx-htsg e) 0))
      (nvrm-linux-exec-record-free e (nvrm-linux-rm-free n hc (nvrmx-htsg e) (nvrmx-hchannel e)))
      (setf (nvrmx-hchannel e) 0))
    (when (and (/= (nvrmx-hctxshare e) 0) (/= hc 0) (/= (nvrmx-htsg e) 0))
      (nvrm-linux-exec-record-free e (nvrm-linux-rm-free n hc (nvrmx-htsg e) (nvrmx-hctxshare e)))
      (setf (nvrmx-hctxshare e) 0))
    (when (and (/= (nvrmx-htsg e) 0) (/= hc 0) (/= hdev 0))
      (nvrm-linux-exec-record-free e (nvrm-linux-rm-free n hc hdev (nvrmx-htsg e)))
      (setf (nvrmx-htsg e) 0)))
  (nvrmx-free-err e))

(defun nvrm-linux-exec-close (e n)
  "Stop the channel unless nvrm-linux-exec-stop did, then unmap and free the workspace, virtual range and VA space and
close the mapping fds -> first non-zero RM status of both or 0."
  (declare (type nvrm-linux-exec e) (type nvrm-linux n))
  (nvrm-linux-exec-stop e n)
  (let ((hc (nvrml-rm-client n))
        (hdev (nvrml-hdevice n)))
    (declare (type u32 hc hdev))
    (when (and (/= (nvrmx-buf-gpu-va e) 0) (/= hc 0) (/= hdev 0) (/= (nvrmx-hvirt e) 0) (/= (nvrmx-hbuf e) 0))
      (nvrm-linux-exec-record-free e (nvrm-linux-rm-unmap-memory-dma n hdev (nvrmx-hvirt e) (nvrmx-hbuf e)
                                                                     0 (nvrmx-buf-gpu-va e)
                                                                     (wrap 64 (nvrmx-buf-bytes e))))
      (setf (nvrmx-buf-gpu-va e) 0))
    (when (/= (nvrmx-buf-map e) 0)
      (host-nvrm-unmap (nvrmx-buf-map e))
      (setf (nvrmx-buf-map e) 0))
    (when (and (/= (nvrmx-buf-lin e) 0) (/= hc 0) (/= hdev 0) (/= (nvrmx-hbuf e) 0))
      (nvrm-linux-exec-record-free e (nvrm-linux-rm-unmap-memory n hdev (nvrmx-hbuf e) (nvrmx-buf-lin e) 0))
      (setf (nvrmx-buf-lin e) 0))
    (when (>= (nvrmx-buf-fd e) 0)
      (host-nvrm-close (nvrmx-buf-fd e))
      (setf (nvrmx-buf-fd e) -1))
    (when (/= (nvrmx-userd-hobj e) 0)
      (nvrm-linux-exec-unmap-userd e n))
    (when (and (/= (nvrmx-hbuf e) 0) (/= hc 0) (/= hdev 0))
      (nvrm-linux-exec-record-free e (nvrm-linux-rm-free n hc hdev (nvrmx-hbuf e)))
      (setf (nvrmx-hbuf e) 0))
    (when (and (/= (nvrmx-huserd e) 0) (/= hc 0) (/= hdev 0))
      (nvrm-linux-exec-record-free e (nvrm-linux-rm-free n hc hdev (nvrmx-huserd e)))
      (setf (nvrmx-huserd e) 0))
    (when (and (/= (nvrmx-hvirt e) 0) (/= hc 0) (/= hdev 0))
      (nvrm-linux-exec-record-free e (nvrm-linux-rm-free n hc hdev (nvrmx-hvirt e)))
      (setf (nvrmx-hvirt e) 0))
    (when (and (/= (nvrmx-hvaspace e) 0) (/= hc 0) (/= hdev 0))
      (nvrm-linux-exec-record-free e (nvrm-linux-rm-free n hc hdev (nvrmx-hvaspace e)))
      (setf (nvrmx-hvaspace e) 0)))
  (setf (nvrmx-gp-put e) 0 (nvrmx-buf-bytes e) 0 (nvrmx-cmd-bytes e) 0
        (nvrmx-work-token e) 0)
  (nvrmx-free-err e))

(defun nvrm-linux-exec-fail (e n step err)
  (declare (type nvrm-linux-exec e) (type nvrm-linux n) (type u32 step) (type s32 err))
  (setf (nvrmx-fail-step e) step
        (nvrmx-last-err e) err)
  (nvrm-linux-exec-close e n)
  0)

(defun nvrm-linux-exec-wait-u32 (e buf-off want-val timeout-ms)
  "Poll u32 at BUF-OFF inside E's mapped buffer until >= WANT-VAL or TIMEOUT-MS elapses -> 1 or 0."
  (declare (type nvrm-linux-exec e) (type u32 buf-off want-val timeout-ms))
  (let* ((start (host-nvrm-now-ns))
         (limit (+ start (* (wrap 64 timeout-ms) 1000000))))
    (declare (type u64 start limit))
    (loop
      (let ((got (host-nvrm-map-read32 (nvrmx-buf-map e) (wrap 64 buf-off))))
        (declare (type u32 got))
        (when (>= got want-val)
          (return-from nvrm-linux-exec-wait-u32 1)))
      (when (>= (host-nvrm-now-ns) limit)
        (return-from nvrm-linux-exec-wait-u32 0)))))

(defun nvrm-linux-exec-wait-sem (e want-val timeout-ms)
  "Poll E's internal channel semaphore until >= WANT-VAL or TIMEOUT-MS elapses -> 1 or 0."
  (declare (type nvrm-linux-exec e) (type u32 want-val timeout-ms))
  (nvrm-linux-exec-wait-u32 e (nvrmx-sem-off e) want-val timeout-ms))

(defun nvrm-linux-exec-submit-pb (e buf-off pb-bytes)
  "Encode a GPFIFO entry of E's SM format for [buf-gpu-va + BUF-OFF, PB-BYTES], update GPPut and ring the
doorbell -> 0 or -1. Turing and later write the USERMODE page after GPPUT; on Pascal the GPPUT write is the
doorbell, and the USERD page is the channel's BAR1 page ([NVDRIVER] fifo.rs, node.rs)."
  (declare (type nvrm-linux-exec e) (type u32 buf-off pb-bytes))
  (when (or (= (nvrmx-buf-map e) 0) (= (nvrmx-userd-map e) 0)
            (= pb-bytes 0) (/= (logand buf-off 3) 0) (/= (logand pb-bytes 3) 0)
            (> (+ (wrap 64 buf-off) (wrap 64 pb-bytes)) (wrap 64 (nvrmx-buf-bytes e))))
    (return-from nvrm-linux-exec-submit-pb -1))
  (let* ((entries (nvrmx-gp-entries e))
         (slot (nvrmx-gp-put e))
         (next-put (if (= (1+ slot) entries) 0 (1+ slot)))
         (pb-va (+ (nvrmx-buf-gpu-va e) (wrap 64 buf-off)))
         (gp (nvrm-gpfifo-encode (nvrm-gpfifo-format-for-sm (nvrmx-sm e)) pb-va pb-bytes 0)))
    (declare (type u32 entries slot next-put) (type u64 pb-va gp))
    (when (= gp 0) (return-from nvrm-linux-exec-submit-pb -1))
    (host-nvrm-map-write64 (nvrmx-buf-map e) (wrap 64 (* slot 8)) gp)
    (host-nvrm-fence)
    (if (= (nvrmx-usermode-class e) 0)
        (host-nvrm-map-write32 (nvrmx-userd-map e)
                               (+ (wrap 64 (nvrmx-userd-off e)) (wrap 64 (nvrm-const "NVC06F_USERD_GPPUT"))) next-put)
        (host-nvrm-map-write32 (nvrmx-userd-map e) (wrap 64 (nvrm-const "NVC56F_USERD_GPPUT")) next-put))
    (host-nvrm-fence)
    (when (/= (nvrmx-um-map e) 0)
      (host-nvrm-map-write32 (nvrmx-um-map e) (wrap 64 (nvrm-const "NVC361_NOTIFY_CHANNEL_PENDING"))
                             (nvrmx-work-token e)))
    (setf (nvrmx-gp-put e) next-put)
    0))

(defconstant +nvrm-step-bind-3d+ 25)    ; the fail step of an open whose channel stopped at the 3D class's bind

(defun nvrm-linux-exec-bind-3d (e)
  "Bind E's 3D class to its subchannel, in a pushbuffer of its own after the compute class's, and wait for the
channel to pass it -> 0, or a negative errno."
  (declare (type nvrm-linux-exec e))
  (host-nvrm-arg-clear)
  (let ((len (nvrm-arg-pb-emit-3d-bind 0 (nvrmx-class-3d e))) (st 0)
        (sem (+ (nvrmx-sem-off e) 16)))   ; not the channel's own semaphore, whose payloads are its user's
    (declare (type u32 len sem) (type s32 st))
    (incf len (nvrm-arg-pb-emit-sem-release len (+ (nvrmx-buf-gpu-va e) (wrap 64 sem)) 1))
    (host-nvrm-map-write-arg (nvrmx-buf-map e) #x2200 0 len)
    (setq st (nvrm-linux-exec-submit-pb e #x2200 len))
    (cond ((/= st 0) st)
          ((= (nvrm-linux-exec-wait-u32 e sem 1 3000) 0) -110)
          (t 0))))

(defun nvrm-linux-exec-open-with (e n cmd-bytes class-3d)
  "Allocate VA space, sysmem ring/USERD/workspace, TSG, ctxshare, channel, the object of CLASS-3D unless
that is 0, compute object and doorbell -> 1 or 0. RM's refusal of the 3D object alone leaves the channel without it
(H3D 0).
Pascal (QMD v2.01) maps the channel's BAR1 USERD and has no USERMODE object; Turing and later map a USERD
memory object and a USERMODE doorbell page."
  (declare (type nvrm-linux-exec e) (type nvrm-linux n) (type u32 cmd-bytes class-3d))
  (let ((hc (nvrml-rm-client n))
        (hdev (nvrml-hdevice n))
        (hsub (nvrml-hsubdevice n))
        (comp-cls (nvrml-compute-class n))
        (um-cls (nvrm-usermode-class-for-sm (nvrml-sm n)))
        (min-cmd (if (< cmd-bytes #x10000) #x10000 cmd-bytes)))
    (declare (type u32 hc hdev hsub comp-cls um-cls min-cmd))
    (nvrm-linux-exec-close e n)
    (setf (nvrmx-fail-step e) 0 (nvrmx-last-err e) 0 (nvrmx-free-err e) 0)
    (when (or (= hc 0) (= hdev 0) (= hsub 0) (= comp-cls 0)
              (and (= um-cls 0) (/= (nvrm-qmd-major-for-class comp-cls) 1)))
      (setf (nvrmx-fail-step e) 1 (nvrmx-last-err e) -22)
      (return-from nvrm-linux-exec-open-with 0))
    (let* ((cmd-base #x3000)
           (buf-sz (wrap 32 (logand (+ (wrap 64 cmd-base) (wrap 64 min-cmd) 4095) (lognot 4095))))
           (st 0)
           (fd -1)
           (m 0)
           (pbase (nvrm-off "nv_ioctl_nvos33_with_fd" "params"))
           (attr-u (logior (nvrm-const "NVOS32_ATTR_PAGE_SIZE_4KB")
                           (nvrm-const "NVOS32_ATTR_LOCATION_VIDMEM")
                           (nvrm-const "NVOS32_ATTR_PHYSICALITY_CONTIGUOUS")
                           (nvrm-const "NVOS32_ATTR_COHERENCY_UNCACHED")))
           (attr-b (logior (nvrm-const "NVOS32_ATTR_PAGE_SIZE_4KB")
                           (nvrm-const "NVOS32_ATTR_LOCATION_PCI")
                           (nvrm-const "NVOS32_ATTR_PHYSICALITY_NONCONTIGUOUS")
                           (nvrm-const "NVOS32_ATTR_COHERENCY_CACHED")))
           (attr2 (nvrm-const "NVOS32_ATTR2_GPU_CACHEABLE_NO"))
           (gr0 (nvrm-const "NV2080_ENGINE_TYPE_GR0"))
           (um-sz (wrap 64 (nvrm-const "NVC361_NV_USERMODE_SIZE")))
           (va-lo #x200000000)
           (va-hi #xFFFFFFFFFF))
      (declare (type u32 cmd-base buf-sz m pbase attr-u attr-b attr2 gr0) (type s32 st fd)
               (type u64 um-sz va-lo va-hi))
      (setf (nvrmx-cmd-base e) cmd-base
            (nvrmx-cmd-bytes e) (- buf-sz cmd-base)
            (nvrmx-buf-bytes e) buf-sz
            (nvrmx-gp-entries e) 1024
            (nvrmx-gp-put e) 0
            (nvrmx-sem-off e) #x2000
            (nvrmx-sm e) (nvrml-sm n)
            (nvrmx-compute-class e) comp-cls
            (nvrmx-class-3d e) class-3d
            (nvrmx-usermode-class e) um-cls)
      ;; 2. VA space (FERMI_VASPACE_A)
      (setq st (nvrm-linux-rm-alloc-vaspace n hdev #xD0000010))
      (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 2 st)))
      (setf (nvrmx-hvaspace e) #xD0000010)
      ;; 3. Virtual range (40-bit VA, above 0xFE000000/0xFF000000 windows)
      (setq st (nvrm-linux-rm-alloc-virt-range n hdev (nvrmx-hvaspace e) #xD0000011 va-lo va-hi))
      (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 3 st)))
      (setf (nvrmx-hvirt e) #xD0000011)
      ;; 4. USERD in 4096B VRAM (NV01_MEMORY_LOCAL_USER) + fresh /dev/nvidiaN BAR1 mmap
      ;;    (sysmem USERD intermittently fails RM_ALLOC(channel) with NV_ERR_INVALID_ADDRESS = 30
      ;;     when Linux allocates a physical page outside RM's USERD address window). Pascal has no
      ;;    USERMODE object: the channel's BAR1 USERD page is mapped from the channel handle instead (7b).
      (when (/= um-cls 0)
        (setq st (nvrm-linux-rm-alloc-vram n hdev #xD0000012 4096 attr-u attr2))
        (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 4 st)))
        (setf (nvrmx-huserd e) #xD0000012
              (nvrmx-userd-hobj e) #xD0000012)
        (setq fd (host-nvrm-open "/dev/nvidia" (sext 32 (nvrml-minor n))))
        (when (< fd 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 5 fd)))
        (setf (nvrmx-userd-fd e) fd)
        (setq st (nvrm-linux-rm-map-memory n hdev (nvrmx-huserd e) 0 4096 0 fd))
        (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 6 st)))
        (setf (nvrmx-userd-lin e) (nvrm-get pbase "nvos33_parameters" "p_linear_address"))
        (setq m (host-nvrm-map fd 0 4096))
        (when (= m 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 7 (- (host-nvrm-errno)))))
        (setf (nvrmx-userd-map e) m)
        (host-nvrm-map-zero m 0 4096))
      ;; 5. Unified GPFIFO/sem/pushbuffer/workspace sysmem + fresh /dev/nvidiactl mmap + GPU VA map
      (setq st (nvrm-linux-rm-alloc-sysmem n hdev #xD0000013 (wrap 64 buf-sz) attr-b attr2))
      (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 8 st)))
      (setf (nvrmx-hbuf e) #xD0000013)
      (setq fd (host-nvrm-open "/dev/nvidiactl" -1))
      (when (< fd 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 9 fd)))
      (setf (nvrmx-buf-fd e) fd)
      (setq st (nvrm-linux-rm-map-memory n hdev (nvrmx-hbuf e) 0 (wrap 64 buf-sz) 0 fd))
      (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 10 st)))
      (setf (nvrmx-buf-lin e) (nvrm-get pbase "nvos33_parameters" "p_linear_address"))
      (setq m (host-nvrm-map fd 0 (wrap 64 buf-sz)))
      (when (= m 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 11 (- (host-nvrm-errno)))))
      (setf (nvrmx-buf-map e) m)
      (host-nvrm-map-zero m 0 buf-sz)
      (setq st (nvrm-linux-rm-map-memory-dma n hdev (nvrmx-hvirt e) (nvrmx-hbuf e) 0 (wrap 64 buf-sz)
                                             (nvrm-const "NVOS46_FLAGS_CACHE_SNOOP_ENABLE") 0))
      (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 12 st)))
      (setf (nvrmx-buf-gpu-va e) (nvrm-get 0 "nvos46_parameters" "dma_offset"))
      ;; 6. TSG (KEPLER_CHANNEL_GROUP_A) + context share (FERMI_CONTEXT_SHARE_A)
      (setq st (nvrm-linux-rm-alloc-channel-group n hdev (nvrmx-hvaspace e) #xD0000014 gr0))
      (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 13 st)))
      (setf (nvrmx-htsg e) #xD0000014)
      (setq st (nvrm-linux-rm-alloc-ctxshare n (nvrmx-htsg e) (nvrmx-hvaspace e) #xD0000015
                                             (nvrm-const "NV_CTXSHARE_ALLOCATION_FLAGS_SUBCONTEXT_SYNC")))
      (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 14 st)))
      (setf (nvrmx-hctxshare e) #xD0000015)
      ;; 7. GPFIFO channel (PASCAL_CHANNEL_GPFIFO_A / TURING_CHANNEL_GPFIFO_A / AMPERE_CHANNEL_GPFIFO_A) under TSG
      (setq st (nvrm-linux-rm-alloc-channel n (nvrmx-htsg e) (nvrmx-hctxshare e) (nvrmx-huserd e)
                                            (nvrmx-buf-gpu-va e) (nvrmx-gp-entries e) gr0 #xD0000016))
      (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 15 st)))
      (setf (nvrmx-hchannel e) #xD0000016)
      ;; 7b. Pre-Volta USERD: the channel's 512-byte BAR1 page, mapped from the channel handle
      ;; ([NVDRIVER] node.rs, channel.rs), then mmapped. The GPPUT write is the doorbell.
      (when (= um-cls 0)
        (setq fd (host-nvrm-open "/dev/nvidia" (sext 32 (nvrml-minor n))))
        (when (< fd 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 19 fd)))
        ;; the close unmaps by this handle and closes the descriptor only with it, also when the mapping fails
        (setf (nvrmx-userd-fd e) fd
              (nvrmx-userd-hobj e) (nvrmx-hchannel e))
        (setq st (nvrm-linux-rm-map-memory n hdev (nvrmx-hchannel e) 0 512 0 fd))
        (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 20 st)))
        (setf (nvrmx-userd-lin e) (nvrm-get pbase "nvos33_parameters" "p_linear_address")
              ;; a mapping starts at a page, and RM gives a program's channels neighbouring parts of one
              (nvrmx-userd-off e) (wrap 32 (logand (nvrmx-userd-lin e) 4095)))
        (setq m (host-nvrm-map fd 0 (+ (wrap 64 (nvrmx-userd-off e)) 512)))
        (when (= m 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 21 (- (host-nvrm-errno)))))
        (setf (nvrmx-userd-map e) m)
        (host-nvrm-map-zero m (wrap 64 (nvrmx-userd-off e)) 512))
      ;; 8. 3D engine object (0xC097/0xC197 Pascal / 0xC597 Turing / 0xC797 Ampere / 0xC997 Ada), before the compute
      ;; object. With that one first the first clear of a GP107 (driver 580) faults: the graphics engine writes a
      ;; buffer of its context at address 0. RM seems to map such buffers for the first object alone. A GA104 takes both.
      ;; A refusal made nothing, so there is nothing to give back, and the channel goes on with compute alone.
      (when (/= class-3d 0)
        (setq st (nvrm-linux-rm-alloc-3d n (nvrmx-hchannel e) #xD0000019 class-3d))
        (if (= st 0)
            (setf (nvrmx-h3d e) #xD0000019 (nvrmx-step-3d e) 3)   ; 3 until the open is through
            (setf (nvrmx-step-3d e) 1 (nvrmx-err-3d e) st)))
      ;; 8b. Compute engine object (0xC0C0/0xC1C0 Pascal / 0xC5C0 Turing / 0xC7C0 Ampere / 0xC9C0 Ada)
      (setq st (nvrm-linux-rm-alloc-compute n (nvrmx-hchannel e) #xD0000017 comp-cls))
      (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 16 st)))
      (setf (nvrmx-hcompute e) #xD0000017)
      ;; 9. Schedule TSG & query workSubmitToken (Volta+ USERMODE doorbell only)
      (setq st (nvrm-linux-rm-schedule-group n (nvrmx-htsg e) 1))
      (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 17 st)))
      (when (/= um-cls 0)
        (setq st (nvrm-linux-rm-get-work-submit-token n (nvrmx-hchannel e)))
        (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 18 st)))
        (setf (nvrmx-work-token e)
              (nvrm-get 256 "nvc36f_ctrl_cmd_gpfifo_get_work_submit_token_params" "work_submit_token")))
      ;; 10. USERMODE doorbell (TURING_USERMODE_A 0xC461 / AMPERE_USERMODE_A 0xC561) under hsubdevice + mmap.
      ;; Pascal has none: its doorbell is the USERD GPPUT write of 7b.
      (when (/= um-cls 0)
        (setq st (nvrm-linux-rm-alloc-usermode n hsub #xD0000018 um-cls))
        (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 19 st)))
        (setf (nvrmx-husermode e) #xD0000018)
        (setq fd (host-nvrm-open "/dev/nvidia" (sext 32 (nvrml-minor n))))
        (when (< fd 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 20 fd)))
        (setf (nvrmx-um-fd e) fd)
        (setq st (nvrm-linux-rm-map-memory n hsub (nvrmx-husermode e) 0 um-sz 0 fd))
        (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 21 st)))
        (setf (nvrmx-um-lin e) (nvrm-get pbase "nvos33_parameters" "p_linear_address"))
        (setq m (host-nvrm-map fd 0 um-sz))
        (when (= m 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 22 (- (host-nvrm-errno)))))
        (setf (nvrmx-um-map e) m))
      ;; 11. Emit compute bind (+ SET_PROGRAM_REGION on Pascal QMD v1) + initial semaphore release (payload 1)
      (host-nvrm-arg-clear)
      (let ((pb-len (nvrm-arg-pb-emit-compute-bind 0 comp-cls)))
        (declare (type u32 pb-len))
        (when (= (nvrm-qmd-major-for-class comp-cls) 1)
          (incf pb-len (nvrm-arg-pb-emit-program-region
                         pb-len (logand (nvrmx-buf-gpu-va e) (lognot #xFFFFFFFF)))))
        (incf pb-len (nvrm-arg-pb-emit-sem-release pb-len (+ (nvrmx-buf-gpu-va e) (wrap 64 (nvrmx-sem-off e))) 1))
        (host-nvrm-map-write-arg (nvrmx-buf-map e) #x2100 0 pb-len)
        (setq st (nvrm-linux-exec-submit-pb e #x2100 pb-len)))
      (when (/= st 0) (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 23 st)))
      (when (= (nvrm-linux-exec-wait-sem e 1 3000) 0)
        (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n 24 -110)))
      ;; 12. The 3D class's bind, once the channel is known to run
      (when (/= (nvrmx-h3d e) 0)
        (setq st (nvrm-linux-exec-bind-3d e))
        (when (/= st 0)
          (return-from nvrm-linux-exec-open-with (nvrm-linux-exec-fail e n +nvrm-step-bind-3d+ st)))
        (setf (nvrmx-step-3d e) 0))
      1)))

(defun nvrm-linux-exec-open (e n cmd-bytes)
  "Open the channel with the compute class and, when RM and the GPU take it, the 3D class of N's SM -> 1 or 0. When
H3D is 0 after a 1, STEP-3D and ERR-3D say why. A channel that stopped at the 3D class's bind runs nothing more, and a
later step may fail because the 3D object is there: all is given back and it is opened again without that object."
  (declare (type nvrm-linux-exec e) (type nvrm-linux n) (type u32 cmd-bytes))
  (setf (nvrmx-step-3d e) 0 (nvrmx-err-3d e) 0)
  (let ((ok (nvrm-linux-exec-open-with e n cmd-bytes (nvrm-3d-class-for-sm (nvrml-sm n)))))
    (declare (type u32 ok))
    (when (and (= ok 0) (= (nvrmx-step-3d e) 3))
      (setf (nvrmx-step-3d e) (if (= (nvrmx-fail-step e) +nvrm-step-bind-3d+) 2 3)
            (nvrmx-err-3d e) (nvrmx-last-err e))
      (setq ok (nvrm-linux-exec-open-with e n cmd-bytes 0)))
    ok))


;;; ---- Video and system memory buffers with GPU addresses ----------------------------------------------
;;;
;;; A buffer is an RM memory object mapped in the channel's virtual range, where RM chooses the address, and on
;;; request also mapped for the CPU: video memory through the card's BAR1 (/dev/nvidiaN), system memory through
;;; /dev/nvidiactl, each with a descriptor of its own. What an allocation took is given back when a later step
;;; fails. A new buffer's bytes are not defined. Free a buffer once the GPU is done with it, or
;;; after nvrm-linux-exec-stop when that is not known (a hung dispatch), and before nvrm-linux-exec-close, which frees
;;; the virtual range it is mapped in.

(defstruct (nvrm-linux-mem (:conc-name nvrmm-))
  (hmem 0 :type u32)                    ; the memory object, 0: no buffer
  (hvirt 0 :type u32)
  (gpu-va 0 :type u64)
  (bytes 0 :type u64)
  (used 0 :type u64)                    ; what nvrm-linux-mem-take has given out
  (fd -1 :type s32)
  (map 0 :type u32)                     ; the CPU's mapping, 0: none
  (lin 0 :type u64)
  (fail-step 0 :type u32)
  (last-err 0 :type s32))

(defun nvrm-linux-mem-free (b n)
  "Unmap and free buffer B; nothing to do for one that holds none -> the first non-zero RM status, or 0."
  (declare (type nvrm-linux-mem b) (type nvrm-linux n))
  (let ((hc (nvrml-rm-client n)) (hdev (nvrml-hdevice n)) (first-st 0) (st 0))
    (declare (type u32 hc hdev) (type s32 first-st st))
    (when (/= (nvrmm-map b) 0)
      (host-nvrm-unmap (nvrmm-map b)))
    (when (/= (nvrmm-lin b) 0)
      (setq first-st (nvrm-linux-rm-unmap-memory n hdev (nvrmm-hmem b) (nvrmm-lin b) 0)))
    (when (>= (nvrmm-fd b) 0)
      (host-nvrm-close (nvrmm-fd b)))
    (when (/= (nvrmm-gpu-va b) 0)
      (setq st (nvrm-linux-rm-unmap-memory-dma n hdev (nvrmm-hvirt b) (nvrmm-hmem b) 0 (nvrmm-gpu-va b)
                                               (nvrmm-bytes b)))
      (when (= first-st 0) (setq first-st st)))
    (when (/= (nvrmm-hmem b) 0)
      (setq st (nvrm-linux-rm-free n hc hdev (nvrmm-hmem b)))
      (when (= first-st 0) (setq first-st st)))
    (setf (nvrmm-hmem b) 0 (nvrmm-hvirt b) 0 (nvrmm-gpu-va b) 0 (nvrmm-bytes b) 0 (nvrmm-used b) 0
          (nvrmm-fd b) -1 (nvrmm-map b) 0 (nvrmm-lin b) 0)
    first-st))

(defun nvrm-linux-mem-fail (b n step err)
  "Give back what B took and note why its allocation failed -> 0."
  (declare (type nvrm-linux-mem b) (type nvrm-linux n) (type u32 step) (type s32 err))
  (nvrm-linux-mem-free b n)
  (setf (nvrmm-fail-step b) step
        (nvrmm-last-err b) err)
  0)

(defun nvrm-linux-mem-alloc (b e n bytes video mapped &optional (type 0) (layout 0))
  "Allocate BYTES (rounded up to 4 KiB) of video (VIDEO 1) or system memory (0) into B, with an address in E's virtual
range, and map it for the CPU when MAPPED is 1. Video memory for a tiled target has a TYPE (NVOS32_TYPE_*) and a LAYOUT
(NVOS32_ATTR_FORMAT_* and what it says of the pixels), from which RM takes the pages' kind -> 1, or 0 with FAIL-STEP and LAST-ERR set: 1 the arguments, or B
holds a buffer (it keeps it), 2 the allocation, 3 the GPU's mapping, 4 the descriptor, 5 RM's CPU mapping, 6 the mmap."
  (declare (type nvrm-linux-mem b) (type nvrm-linux-exec e) (type nvrm-linux n) (type u64 bytes)
           (type u32 video mapped type layout))
  (when (/= (nvrmm-hmem b) 0)
    (setf (nvrmm-fail-step b) 1 (nvrmm-last-err b) -16)
    (return-from nvrm-linux-mem-alloc 0))
  (setf (nvrmm-fail-step b) 0 (nvrmm-last-err b) 0)
  (let* ((hdev (nvrml-hdevice n))
         (hvirt (nvrmx-hvirt e))
         (hmem (nvrmx-next-hmem e))
         (size (logand (wrap 64 (+ bytes 4095)) #xFFFFFFFFFFFFF000))
         (pbase (nvrm-off "nv_ioctl_nvos33_with_fd" "params"))
         (st 0)
         (fd -1)
         (m 0))
    (declare (type u32 hdev hvirt hmem pbase m) (type u64 size) (type s32 st fd))
    (when (or (= hdev 0) (= hvirt 0) (= size 0))
      (return-from nvrm-linux-mem-alloc (nvrm-linux-mem-fail b n 1 -22)))
    (setq st (if (/= video 0)
                 (nvrm-linux-rm-alloc-vram n hdev hmem size
                                           (logior layout (nvrm-const "NVOS32_ATTR_PAGE_SIZE_4KB")
                                                   (nvrm-const "NVOS32_ATTR_LOCATION_VIDMEM")
                                                   (nvrm-const "NVOS32_ATTR_PHYSICALITY_ALLOW_NONCONTIGUOUS")
                                                   (nvrm-const "NVOS32_ATTR_COHERENCY_UNCACHED"))
                                           0 type)
                 (nvrm-linux-rm-alloc-sysmem n hdev hmem size
                                             (logior (nvrm-const "NVOS32_ATTR_PAGE_SIZE_4KB")
                                                     (nvrm-const "NVOS32_ATTR_LOCATION_PCI")
                                                     (nvrm-const "NVOS32_ATTR_PHYSICALITY_NONCONTIGUOUS")
                                                     (nvrm-const "NVOS32_ATTR_COHERENCY_CACHED"))
                                             (nvrm-const "NVOS32_ATTR2_GPU_CACHEABLE_NO"))))
    (when (/= st 0) (return-from nvrm-linux-mem-alloc (nvrm-linux-mem-fail b n 2 st)))
    (setf (nvrmx-next-hmem e) (wrap 32 (+ hmem 1))
          (nvrmm-hmem b) hmem (nvrmm-hvirt b) hvirt (nvrmm-bytes b) size (nvrmm-used b) 0)
    (setq st (nvrm-linux-rm-map-memory-dma n hdev hvirt hmem 0 size
                                           (if (/= video 0) 0 (nvrm-const "NVOS46_FLAGS_CACHE_SNOOP_ENABLE")) 0))
    (when (/= st 0) (return-from nvrm-linux-mem-alloc (nvrm-linux-mem-fail b n 3 st)))
    (setf (nvrmm-gpu-va b) (nvrm-get 0 "nvos46_parameters" "dma_offset"))
    (when (/= mapped 0)
      (setq fd (if (/= video 0)
                   (host-nvrm-open "/dev/nvidia" (sext 32 (nvrml-minor n)))
                   (host-nvrm-open "/dev/nvidiactl" -1)))
      (when (< fd 0) (return-from nvrm-linux-mem-alloc (nvrm-linux-mem-fail b n 4 fd)))
      (setf (nvrmm-fd b) fd)
      (setq st (nvrm-linux-rm-map-memory n hdev hmem 0 size 0 fd))
      (when (/= st 0) (return-from nvrm-linux-mem-alloc (nvrm-linux-mem-fail b n 5 st)))
      (setf (nvrmm-lin b) (nvrm-get pbase "nvos33_parameters" "p_linear_address"))
      (setq m (host-nvrm-map fd 0 size))
      (when (= m 0) (return-from nvrm-linux-mem-alloc (nvrm-linux-mem-fail b n 6 (- (host-nvrm-errno)))))
      (setf (nvrmm-map b) m))
    1))

(defun nvrm-linux-mem-take (b bytes align)
  "Take BYTES of B at the next GPU address that is a multiple of ALIGN, a power of 2 -> that address, or 0 when B has
no room for them. They are given back with the whole buffer."
  (declare (type nvrm-linux-mem b) (type u64 bytes align))
  (let* ((up (wrap 64 (+ (nvrmm-gpu-va b) (nvrmm-used b) (- align 1))))
         (off (wrap 64 (- up (logand up (- align 1)) (nvrmm-gpu-va b)))))
    (declare (type u64 up off))
    (when (or (= bytes 0) (= (nvrmm-gpu-va b) 0) (> off (nvrmm-bytes b)) (> bytes (- (nvrmm-bytes b) off)))
      (return-from nvrm-linux-mem-take 0))
    (setf (nvrmm-used b) (wrap 64 (+ off bytes)))
    (wrap 64 (+ (nvrmm-gpu-va b) off))))

;;; bytes kept free after a heap's last program: the GPU fetches instructions ahead of the pc *(unverified: how far)*
(defconstant +nvrm-prog-tail+ 4096)

(defun nvrm-linux-prog-put (b arg-off bytes)
  "Copy the program of BYTES bytes at ARG-OFF of the argument block into heap B, a buffer mapped for the CPU -> its GPU
address, a multiple of 256, or 0 when B has no room for it. No program crosses a 4 GiB boundary: Pascal's QMD gives
32 bits of the address, SET_PROGRAM_REGION the rest."
  (declare (type nvrm-linux-mem b) (type u32 arg-off bytes))
  (let ((room (wrap 64 (+ (nvrmm-used b) (wrap 64 bytes) 256 +nvrm-prog-tail+))) (va 0))
    (declare (type u64 room va))
    (when (or (= (nvrmm-map b) 0) (= bytes 0) (> room (nvrmm-bytes b)))
      (return-from nvrm-linux-prog-put 0))
    (setq va (nvrm-linux-mem-take b (wrap 64 bytes) 256))
    (when (or (= va 0) (/= (ash va -32) (ash (wrap 64 (+ va (- bytes 1))) -32)))
      (return-from nvrm-linux-prog-put 0))
    (host-nvrm-map-write-arg (nvrmm-map b) (wrap 64 (- va (nvrmm-gpu-va b))) arg-off bytes)
    va))
