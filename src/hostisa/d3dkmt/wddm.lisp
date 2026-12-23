;;;; wddm.lisp - shared Windows WDDM D3DKMT interface (hostisa.d3dkmt): layouts, thunks and adapter steps.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Generic across Windows WDDM GPU vendors (NVIDIA d3dkmt_nv, and future AMD, Intel, Matrox backends).
;;;; Struct layouts follow Win64 LLP64 and WDK <d3dkmthk.h> / [NVDRIVER-WIN] (src/common/abi/src/wddm.rs &
;;;; tools/live_wire_probe/src/main.rs). The C resolute is tools/ctil/resolute/d3dkmt.

(in-package :hostisa.d3dkmt)

;;; ---- WDDM user-mode thunk structs (Win64 LLP64 via core's DEFKMD-STRUCT) ----------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *d3dkmt-structs* nil "ordered list of (kmd-name wdk-c-name) for generic WDDM structs"))

(defmacro defwddm-struct (name wdk-c-name &rest fields)
  "Declare a generic WDDM wire struct via core DEFKMD-STRUCT and record its optional WDK C name."
  `(progn
     (defkmd-struct ,name ,@fields)
     (eval-when (:compile-toplevel :load-toplevel :execute)
       (let ((kname (string-downcase (symbol-name ',name))))
         (setq *d3dkmt-structs*
               (append (remove kname *d3dkmt-structs* :key #'first :test #'string=)
                       (list (list kname ,wdk-c-name))))))))

(defwddm-struct d3dkmt_adapterinfo "D3DKMT_ADAPTERINFO"
  (hadapter :u32) (luid_low :u32) (luid_high :s32) (num_of_sources :u32) (precise_present :u32))
(defwddm-struct d3dkmt_enumadapters2 "D3DKMT_ENUMADAPTERS2"
  (num_adapters :u32) (_pad :u32) (p_adapters :ptr))
(defwddm-struct d3dkmt_openadapterfromluid "D3DKMT_OPENADAPTERFROMLUID"
  (luid_low :u32) (luid_high :s32) (hadapter :u32))
(defwddm-struct d3dkmt_closeadapter "D3DKMT_CLOSEADAPTER"
  (hadapter :u32))
(defwddm-struct d3dkmt_queryadapterinfo "D3DKMT_QUERYADAPTERINFO"
  (hadapter :u32) (type :u32) (p_private_driver_data :u64) (private_driver_data_size :u32) (_pad :u32))
(defwddm-struct d3dkmt_escape "D3DKMT_ESCAPE"
  (hadapter :u32) (hdevice :u32) (type :u32) (flags :u32)
  (p_private_driver_data :u64) (private_driver_data_size :u32) (hcontext :u32))
(defwddm-struct d3dkmt_createdevice "D3DKMT_CREATEDEVICE"
  (hadapter :u64) (flags :u32) (hdevice :u32)
  (p_command_buffer :u64) (command_buffer_size :u32) (_pad1 :u32)
  (p_allocation_list :u64) (allocation_list_size :u32) (_pad2 :u32)
  (p_patch_location_list :u64) (patch_location_list_size :u32) (_pad3 :u32))
(defwddm-struct d3dkmt_destroydevice "D3DKMT_DESTROYDEVICE"
  (hdevice :u32))
(defwddm-struct d3dkmt_query_device_ids "D3DKMT_QUERY_DEVICE_IDS"
  (physical_adapter_index :u32) (vendor_id :u32) (device_id :u32) (sub_vendor_id :u32)
  (sub_system_id :u32) (revision_id :u32) (bus_type :u32))
(defwddm-struct d3dkmt_createcontextvirtual "D3DKMT_CREATECONTEXTVIRTUAL"
  (hdevice :u32) (node_ordinal :u32) (engine_affinity :u32) (flags :u32)
  (p_private_driver_data :u64) (private_driver_data_size :u32) (client_hint :u32)
  (hcontext :u32) (_pad :u32))
(defwddm-struct d3dkmt_destroycontext "D3DKMT_DESTROYCONTEXT"
  (hcontext :u32))
(defwddm-struct d3dkmt_createhwqueue "D3DKMT_CREATEHWQUEUE"
  (hhw_context :u32) (flags :u32) (private_driver_data_size :u32) (_pad0 :u32)
  (p_private_driver_data :u64) (hhw_queue :u32) (hhw_queue_progress_fence :u32)
  (fence_cpu_va :u64) (fence_gpu_va :u64))
(defwddm-struct d3dkmt_destroyhwqueue "D3DKMT_DESTROYHWQUEUE"
  (hhw_queue :u32))
(defwddm-struct d3dkmt_createpagingqueue "D3DKMT_CREATEPAGINGQUEUE"
  (hdevice :u32) (priority :u32) (hpaging_queue :u32) (hsync_object :u32)
  (fence_cpu_va :u64) (physical_adapter_index :u32) (_pad :u32))
(defwddm-struct d3dddi_destroypagingqueue "D3DDDI_DESTROYPAGINGQUEUE"
  (hpaging_queue :u32))
(defwddm-struct d3dkmt_createsynchronizationobject2 "D3DKMT_CREATESYNCHRONIZATIONOBJECT2"
  (hdevice :u32) (_pad0 :u32)
  (info_type :u32) (info_flags :u32)
  (initial_fence_value :u64) (fence_value_cpu_va :u64) (fence_value_gpu_va :u64)
  (engine_affinity :u32) (_info_pad0 :u32)
  (_info_pad1 :u64) (_info_pad2 :u64) (_info_pad3 :u64) (_info_pad4 :u64) (_info_pad5 :u64)
  (hsync_object :u32) (_pad1 :u32))
(defwddm-struct d3dkmt_destroysynchronizationobject "D3DKMT_DESTROYSYNCHRONIZATIONOBJECT"
  (hsync_object :u32))
(defwddm-struct d3dkmt_waitforsynchronizationobjectfromcpu "D3DKMT_WAITFORSYNCHRONIZATIONOBJECTFROMCPU"
  (hdevice :u32) (object_count :u32) (object_handle_array :u64) (fence_value_array :u64)
  (hasync_event :u64) (flags :u32) (_pad :u32))
(defwddm-struct d3dkmt_signalsynchronizationobjectfromcpu "D3DKMT_SIGNALSYNCHRONIZATIONOBJECTFROMCPU"
  (hdevice :u32) (object_count :u32) (object_handle_array :u64) (fence_value_array :u64)
  (flags :u32) (_pad :u32))
(defwddm-struct d3dkmt_waitforsynchronizationobjectfromgpu "D3DKMT_WAITFORSYNCHRONIZATIONOBJECTFROMGPU"
  (hcontext :u32) (object_count :u32) (object_handle_array :u64) (monitored_fence_value_array :u64)
  (_reserved :u64 7))
(defwddm-struct d3dkmt_signalsynchronizationobjectfromgpu "D3DKMT_SIGNALSYNCHRONIZATIONOBJECTFROMGPU"
  (hcontext :u32) (object_count :u32) (object_handle_array :u64) (monitored_fence_value_array :u64)
  (_reserved :u64 7))
(defwddm-struct d3dddi_reservegpuvirtualaddress "D3DDDI_RESERVEGPUVIRTUALADDRESS"
  (hpaging_queue :u32) (_pad0 :u32) (base_address :u64) (minimum_address :u64) (maximum_address :u64)
  (size :u64) (reservation_type :u32) (_pad1 :u32) (driver_protection :u64)
  (virtual_address :u64) (paging_fence_value :u64))
(defwddm-struct d3dddi_mapgpuvirtualaddress "D3DDDI_MAPGPUVIRTUALADDRESS"
  (hpaging_queue :u32) (_pad0 :u32) (base_address :u64) (minimum_address :u64) (maximum_address :u64)
  (hallocation :u32) (_pad1 :u32) (offset_in_pages :u64) (size_in_pages :u64)
  (protection :u64) (driver_protection :u64) (reserved0 :u32) (_pad2 :u32) (reserved1 :u64)
  (virtual_address :u64) (paging_fence_value :u64))
(defwddm-struct d3dkmt_freegpuvirtualaddress "D3DKMT_FREEGPUVIRTUALADDRESS"
  (hadapter :u32) (_pad0 :u32) (base_address :u64) (size :u64))
(defwddm-struct d3dddi_allocationinfo2 "D3DDDI_ALLOCATIONINFO2"
  (hallocation :u32) (_pad0 :u32) (p_system_mem :u64) (p_private_driver_data :u64)
  (private_driver_data_size :u32) (vidpn_source_id :u32) (flags :u32) (_pad1 :u32)
  (gpu_virtual_address :u64) (priority :u32) (_pad2 :u32) (_reserved :u64 5))
(defwddm-struct d3dkmt_createstandardallocation "D3DKMT_CREATESTANDARDALLOCATION"
  (type :u32) (_pad0 :u32) (existing_heap_size :u64) (flags :u32) (_pad1 :u32))
(defwddm-struct d3dkmt_createallocation "D3DKMT_CREATEALLOCATION"
  (hdevice :u32) (hresource :u32) (hglobal_share :u32) (_pad0 :u32)
  (p_private_runtime_data :u64) (private_runtime_data_size :u32) (_pad1 :u32)
  (p_standard_allocation :u64) (private_driver_data_size :u32) (num_allocations :u32)
  (p_allocation_info2 :u64) (flags :u32) (_pad2 :u32) (h_private_runtime_resource_handle :u64))
(defwddm-struct d3dkmt_destroyallocation2 "D3DKMT_DESTROYALLOCATION2"
  (hdevice :u32) (hresource :u32) (p_allocation_list :u64) (allocation_count :u32) (flags :u32))
(defwddm-struct d3dkmt_lock2 "D3DKMT_LOCK2"
  (hdevice :u32) (hallocation :u32) (flags :u32) (_pad0 :u32) (p_data :u64))
(defwddm-struct d3dkmt_unlock2 "D3DKMT_UNLOCK2"
  (hdevice :u32) (hallocation :u32))
(defwddm-struct d3dddi_makeresident "D3DDDI_MAKERESIDENT"
  (hpaging_queue :u32) (num_allocations :u32) (allocation_list :u64) (priority_list :u64)
  (flags :u32) (_pad0 :u32) (paging_fence_value :u64) (num_bytes_to_trim :u64))
(defwddm-struct d3dkmt_evict "D3DKMT_EVICT"
  (hdevice :u32) (num_allocations :u32) (allocation_list :u64) (flags :u32) (_pad0 :u32)
  (num_bytes_to_trim :u64))
(defwddm-struct d3dkmt_submitcommand "D3DKMT_SUBMITCOMMAND"
  (commands :u64) (command_length :u32) (flags :u32) (present_history_token :u64)
  (broadcast_context_count :u32) (broadcast_context :u32 64) (_pad0 :u32)
  (p_private_driver_data :u64) (private_driver_data_size :u32) (num_primaries :u32)
  (written_primaries :u32 16) (num_history_buffers :u32) (_pad1 :u32) (history_buffer_array :u64))
(defwddm-struct d3dkmt_submitcommandtohwqueue "D3DKMT_SUBMITCOMMANDTOHWQUEUE"
  (hhw_queue :u32) (_pad0 :u32) (hw_queue_progress_fence_id :u64) (command_buffer :u64)
  (command_length :u32) (private_driver_data_size :u32) (p_private_driver_data :u64)
  (num_primaries :u32) (_pad1 :u32) (written_primaries :u64))

;;; ---- Generic WDDM Constants ([NVDRIVER-WIN] wddm.rs & WDK d3dkmthk.h) ------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *d3dkmt-constants*
    '(;; WDDM interface version constants accepted by displib!DxgkInitialize
      ("DXGKDDI_INTERFACE_VERSION_WDDM2_0" #x5023)
      ("DXGKDDI_INTERFACE_VERSION_WDDM2_4" #x9006)
      ("DXGKDDI_INTERFACE_VERSION_WDDM2_5" #xA00B)
      ("DXGKDDI_INTERFACE_VERSION_WDDM2_6" #xB004)
      ("DXGKDDI_INTERFACE_VERSION_WDDM2_7" #xB004)
      ("DXGKDDI_INTERFACE_VERSION_WDDM3_0" #xE003)
      ("DXGKDDI_INTERFACE_VERSION_WDDM3_1" #xF003)
      ("DXGKDDI_INTERFACE_VERSION_WDDM3_2" #x10004)
      ("DXGKDDI_INTERFACE_VERSION_WDDM3_3" #x11007)
      ("DRIVER_INITIALIZATION_DATA_SIZE_WDDM3_3" #x0608)
      ("IOCTL_DXGK_INITIALIZE_V1" #x0023003F)
      ("IOCTL_DXGK_INITIALIZE_V2" #x00230047)
      ;; User-mode D3DKMTQueryAdapterInfo KMTQUERYADAPTERINFOTYPE values (d3dkmthk.h)
      ("KMTQAITYPE_UMDRIVERPRIVATE" 0)
      ("KMTQAITYPE_UMDRIVERNAME" 1)
      ("KMTQAITYPE_ADAPTERREGISTRYINFO" 8)
      ("KMTQAITYPE_DRIVERVERSION" 13)
      ("KMTQAITYPE_PHYSICALADAPTERDEVICEIDS" 31)
      ("KMTQAITYPE_QUERY_GPUMMU_CAPS" 34)
      ("KMTQAITYPE_KMD_DRIVER_VERSION" 49)
      ;; Kernel-mode DXGK_QUERYADAPTERINFOTYPE values (wddm.rs QueryAdapterInfoType)
      ("DXGKQAITYPE_UMDRIVERPRIVATE" 0)
      ("DXGKQAITYPE_DRIVERCAPS" 1)
      ("DXGKQAITYPE_QUERYSEGMENT" 2)
      ("DXGKQAITYPE_QUERYSEGMENT2" 4)
      ("DXGKQAITYPE_QUERYSEGMENT3" 5)
      ("DXGKQAITYPE_NUMPOWERCOMPONENTS" 6)
      ("DXGKQAITYPE_QUERYSEGMENT4" 11)
      ("DXGKQAITYPE_SEGMENTMEMORYSTATE" 12)
      ("DXGKQAITYPE_GPUMMUCAPS" 13)
      ("DXGKQAITYPE_PAGETABLELEVELDESC" 14)
      ("DXGKQAITYPE_PHYSICALADAPTERCAPS" 15)
      ("DXGKQAITYPE_DISPLAYDRIVERCAPSEXT" 16)
      ("DXGKQAITYPE_QUERYCOLORIMETRYOVERRIDES" 19)
      ("DXGKQAITYPE_NODEPERFDATA" 24)
      ("DXGKQAITYPE_ADAPTERPERFDATA" 25)
      ("DXGKQAITYPE_ADAPTERPERFDATACAPS" 26)
      ("DXGKQAITYPE_GPUVERSION" 27)
      ("DXGKQAITYPE_DEVICETYPECAPS" 28)
      ("DXGKQAITYPE_WDDMDEVICECAPS" 29)
      ("D3DKMT_ESCAPE_DRIVERPRIVATE" 0)
      ;; PCI vendor IDs for WDDM adapter enumeration
      ("PCI_VENDOR_ANY" 0)
      ("PCI_VENDOR_NVIDIA" #x10DE)
      ("PCI_VENDOR_AMD" #x1002)
      ("PCI_VENDOR_INTEL" #x8086)
      ("PCI_VENDOR_MATROX" #x102B)
      ;; WDDM synchronization, context, allocation & submission flags (d3dukmdt.h / d3dkmthk.h)
      ("D3DDDI_MONITORED_FENCE" 5)
      ("D3DDDI_CREATECONTEXTFLAGS_NULL_RENDERING" #x01)
      ("D3DDDI_CREATECONTEXTFLAGS_DISABLE_GPU_TIMEOUT" #x04)
      ("D3DDDI_CREATECONTEXTFLAGS_SYNCHRONIZATION_ONLY" #x08)
      ("D3DDDI_CREATECONTEXTFLAGS_HW_QUEUE_SUPPORTED" #x10)
      ("D3DDDI_CREATECONTEXTFLAGS_NO_KMD_ACCESS" #x20)
      ("D3DDDI_ALLOCATION_PROTECTION_WRITE" 1)
      ("D3DKMT_STANDARDALLOCATIONTYPE_EXISTINGHEAP" 1)
      ("D3DKMT_CREATEALLOCATIONFLAGS_EXISTING_SYSMEM" #x00000020)
      ("D3DKMT_CREATEALLOCATIONFLAGS_ZEROED" #x00004000)
      ("D3DKMT_CREATEALLOCATIONFLAGS_STANDARD_ALLOCATION" #x00010000)
      ("D3DKMT_CLIENTHINT_CUDA" 5)
      ("D3DKMT_SUBMITCOMMANDFLAGS_NULL_RENDERING" 1)
      ;; Common NTSTATUS codes
      ("NT_STATUS_SUCCESS" 0)
      ("NT_STATUS_TIMEOUT" #x00000102)
      ("NT_STATUS_PENDING" #x00000103)
      ("NT_STATUS_INVALID_PARAMETER" #xC000000D)
      ("NT_STATUS_NO_SUCH_DEVICE" #xC000000E)
      ("NT_STATUS_NOT_SUPPORTED" #xC00000BB)))

  (defun d3dkmt-const-value (name)
    (let ((c (assoc name *d3dkmt-constants* :test #'string=)))
      (unless c (error "d3dkmt: no constant ~A" name))
      (second c))))

(defmacro d3dkmt-const (name) (d3dkmt-const-value name))
(defmacro d3dkmt-sizeof (struct) (second (kmd-struct struct)))
(defmacro d3dkmt-off (struct field) (first (kmd-field struct field)))

;;; ---- Generic WDDM defhosts & reference simulator (tools/ctil/resolute/d3dkmt) -----------------------

(defvar *d3dkmt-ref-mode* :none "evaluated reference mode: :none, :mock, or a vendor keyword (:nv, ...)")
(defvar *d3dkmt-ref-vendor* #x10DE)
(defvar *d3dkmt-ref-device* #x2684)
(defvar *d3dkmt-ref-subsys* 0)
(defvar *d3dkmt-ref-rev* #xA1)
(defvar *d3dkmt-ref-qai-fn* nil "optional evaluated callback (hadapter qai-type off size) -> NTSTATUS")
(defvar *d3dkmt-ref-escape-fn* nil "optional evaluated callback (hadapter hdevice hcontext esc-type flags off size) -> NTSTATUS")
(defvar *d3dkmt-ref-submit-hwq-fn* nil "optional evaluated callback (hhw-queue fence-id cmd-va cmd-len pdd-off pdd-size) -> NTSTATUS")
(defvar *d3dkmt-ref-arg* (make-array 65536 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *d3dkmt-ref-status* 0)
(defvar *d3dkmt-ref-err* 0)
(defvar *d3dkmt-ref-bytes* 0)
(defvar *d3dkmt-ref-ns* 1000000000)
(defvar *d3dkmt-ref-next-handle* #x40000010)
(defvar *d3dkmt-ref-gpu-va* #x10000000)
(defvar *d3dkmt-ref-fences* nil "list of (hsync cpu-va val gpu-va)")
(defvar *d3dkmt-ref-sysmems* nil "list of (hallocation cpu-va byte-vec)")
(defvar *d3dkmt-ref-gpu-maps* nil "list of (gpu-va size-bytes halloc)")
(defvar *d3dkmt-ref-hwqs* nil "list of (hhw-queue fence-gpu-va ring-gpu-va)")
(defvar *d3dkmt-ref-paging-syncs* nil "alist of (hpaging-queue . hsync)")
(defvar *d3dkmt-ref-submissions* nil "list of (kind handle va len fence-id)")

(defun d3dkmt-ref-alloc-handle ()
  (incf *d3dkmt-ref-next-handle*))

(defun d3dkmt-ref-make-fence (initial-val)
  (let* ((h (d3dkmt-ref-alloc-handle))
         (slot (1+ (length *d3dkmt-ref-fences*)))
         (cpu-va (+ #x7E1000000000 (* slot 8)))
         (gpu-va (+ #x20000 (* slot 8))))
    (push (list h cpu-va initial-val gpu-va) *d3dkmt-ref-fences*)
    (values h cpu-va gpu-va)))

(defun d3dkmt-ref-fence-entry (h-or-va &key by-va by-gpu-va)
  (find h-or-va *d3dkmt-ref-fences* :key (cond (by-va #'second) (by-gpu-va #'fourth) (t #'first)) :test #'=))

(defun d3dkmt-ref-gpu-slice (gpu-va bytes)
  (let ((gm (find-if (lambda (m)
                       (and (>= gpu-va (first m))
                            (<= (+ (- gpu-va (first m)) bytes) (second m))))
                     *d3dkmt-ref-gpu-maps*)))
    (when gm
      (let ((me (find (third gm) *d3dkmt-ref-sysmems* :key #'first :test #'=)))
        (when me
          (let ((off (- gpu-va (first gm)))
                (vec (third me)))
            (when (<= (+ off bytes) (length vec))
              (values vec off))))))))

(defun d3dkmt-ref-gpu-read-u32 (gpu-va)
  (multiple-value-bind (vec off) (d3dkmt-ref-gpu-slice gpu-va 4)
    (if vec
        (let ((v 0)) (dotimes (i 4 v) (setq v (logior v (ash (aref vec (+ off i)) (* 8 i))))))
        (let ((fe (d3dkmt-ref-fence-entry gpu-va :by-gpu-va t)))
          (if fe (ldb (byte 32 0) (third fe)) 0)))))

(defun d3dkmt-ref-gpu-write-u32 (gpu-va val)
  (let ((fe (d3dkmt-ref-fence-entry gpu-va :by-gpu-va t)))
    (when fe
      (setf (third fe) (logand val #xFFFFFFFF))
      (return-from d3dkmt-ref-gpu-write-u32 t)))
  (multiple-value-bind (vec off) (d3dkmt-ref-gpu-slice gpu-va 4)
    (when vec
      (dotimes (i 4) (setf (aref vec (+ off i)) (ldb (byte 8 (* 8 i)) val)))
      t)))

(defun d3dkmt-ref-gpu-read-u64 (gpu-va)
  (logior (d3dkmt-ref-gpu-read-u32 gpu-va)
          (ash (d3dkmt-ref-gpu-read-u32 (+ gpu-va 4)) 32)))

(defun d3dkmt-ref-gpu-write-u64 (gpu-va val)
  (let ((fe (d3dkmt-ref-fence-entry gpu-va :by-gpu-va t)))
    (when fe
      (setf (third fe) val)
      (return-from d3dkmt-ref-gpu-write-u64 t)))
  (and (d3dkmt-ref-gpu-write-u32 gpu-va (ldb (byte 32 0) val))
       (d3dkmt-ref-gpu-write-u32 (+ gpu-va 4) (ldb (byte 32 32) val))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun d3dkmt-ref-get (off bytes)
    (let ((v 0))
      (dotimes (i bytes v) (setq v (logior v (ash (aref *d3dkmt-ref-arg* (+ off i)) (* 8 i)))))))
  (defun d3dkmt-ref-set (off bytes v)
    (dotimes (i bytes) (setf (aref *d3dkmt-ref-arg* (+ off i)) (ldb (byte 8 (* 8 i)) v))))
  (defun d3dkmt-ref-set-ascii (off text)
    (dotimes (i (length text)) (setf (aref *d3dkmt-ref-arg* (+ off i)) (char-code (char text i))))))

(defun d3dkmt-ref-open (vendor-id)
  (if (and (not (eq *d3dkmt-ref-mode* :none))
           (or (= vendor-id 0) (= vendor-id *d3dkmt-ref-vendor*)))
      (progn (setq *d3dkmt-ref-status* 0) #x40000001)
      (progn (setq *d3dkmt-ref-status* (if (eq *d3dkmt-ref-mode* :none) #xC00000BB #xC000000E)) 0)))

(defun d3dkmt-ref-query-adapter-info (hadapter qai-type off size)
  (when (eq *d3dkmt-ref-mode* :none)
    (setq *d3dkmt-ref-status* #xC00000BB)
    (return-from d3dkmt-ref-query-adapter-info (sext 32 #xC00000BB)))
  (when (= qai-type 31)
    (d3dkmt-ref-set (+ off 4) 4 *d3dkmt-ref-vendor*)
    (d3dkmt-ref-set (+ off 8) 4 *d3dkmt-ref-device*)
    (d3dkmt-ref-set (+ off 16) 4 *d3dkmt-ref-subsys*)
    (d3dkmt-ref-set (+ off 20) 4 *d3dkmt-ref-rev*)
    (d3dkmt-ref-set (+ off 24) 4 1)
    (setq *d3dkmt-ref-status* 0)
    (return-from d3dkmt-ref-query-adapter-info 0))
  (if *d3dkmt-ref-qai-fn*
      (funcall *d3dkmt-ref-qai-fn* hadapter qai-type off size)
      (progn (setq *d3dkmt-ref-status* #xC00000BB) (sext 32 #xC00000BB))))

(defun d3dkmt-ref-escape (hadapter hdevice hcontext esc-type flags off size)
  (when (eq *d3dkmt-ref-mode* :none)
    (setq *d3dkmt-ref-status* #xC00000BB)
    (return-from d3dkmt-ref-escape (sext 32 #xC00000BB)))
  (if *d3dkmt-ref-escape-fn*
      (funcall *d3dkmt-ref-escape-fn* hadapter hdevice hcontext esc-type flags off size)
      (progn (setq *d3dkmt-ref-status* #xC00000BB) (sext 32 #xC00000BB))))

(defhost host-d3dkmt-arg-clear () nil (fill *d3dkmt-ref-arg* 0) nil)
(defhost host-d3dkmt-arg-set8 ((off u32) (v u8)) nil (d3dkmt-ref-set off 1 v) nil)
(defhost host-d3dkmt-arg-set16 ((off u32) (v u16)) nil (d3dkmt-ref-set off 2 v) nil)
(defhost host-d3dkmt-arg-set32 ((off u32) (v u32)) nil (d3dkmt-ref-set off 4 v) nil)
(defhost host-d3dkmt-arg-set64 ((off u32) (v u64)) nil (d3dkmt-ref-set off 8 v) nil)
(defhost host-d3dkmt-arg-get8 ((off u32)) u8 (d3dkmt-ref-get off 1))
(defhost host-d3dkmt-arg-get16 ((off u32)) u16 (d3dkmt-ref-get off 2))
(defhost host-d3dkmt-arg-get32 ((off u32)) u32 (d3dkmt-ref-get off 4))
(defhost host-d3dkmt-arg-get64 ((off u32)) u64 (d3dkmt-ref-get off 8))
(defhost host-d3dkmt-arg-addr ((off u32)) u64 (+ #x7E0000000000 off))
(defhost host-d3dkmt-arg-is ((off u32) (text string)) u32
  (if (and (loop for k below (length text) always (= (char-code (char text k)) (aref *d3dkmt-ref-arg* (+ off k))))
           (= (aref *d3dkmt-ref-arg* (+ off (length text))) 0))
      1 0))
(defhost host-d3dkmt-say-arg ((off u32) (max-bytes u32)) nil
  (dotimes (i max-bytes)
    (let ((b (aref *d3dkmt-ref-arg* (+ off i))))
      (when (= b 0) (return))
      (write-char (code-char b))))
  nil)

(defhost host-d3dkmt-open ((vendor-id u32)) u32 (d3dkmt-ref-open vendor-id))
(defhost host-d3dkmt-close ((hadapter u32)) nil (declare (ignore hadapter)) nil)
(defhost host-d3dkmt-adapter-luid-lo () u32 (if (not (eq *d3dkmt-ref-mode* :none)) #x1001 0))
(defhost host-d3dkmt-adapter-luid-hi () s32 0)
(defhost host-d3dkmt-adapter-vendor () u32 (if (not (eq *d3dkmt-ref-mode* :none)) *d3dkmt-ref-vendor* 0))
(defhost host-d3dkmt-adapter-device () u32 (if (not (eq *d3dkmt-ref-mode* :none)) *d3dkmt-ref-device* 0))
(defhost host-d3dkmt-adapter-subsys () u32 (if (not (eq *d3dkmt-ref-mode* :none)) *d3dkmt-ref-subsys* 0))
(defhost host-d3dkmt-adapter-rev () u32 (if (not (eq *d3dkmt-ref-mode* :none)) *d3dkmt-ref-rev* 0))
(defhost host-d3dkmt-adapter-bustype () u32 (if (not (eq *d3dkmt-ref-mode* :none)) 1 0))
(defhost host-d3dkmt-query-adapter-info ((hadapter u32) (qai-type u32) (off u32) (size u32)) s32
  (d3dkmt-ref-query-adapter-info hadapter qai-type off size))
(defhost host-d3dkmt-create-device ((hadapter u32)) u32
  (declare (ignore hadapter))
  (if (not (eq *d3dkmt-ref-mode* :none)) #x40000002 0))
(defhost host-d3dkmt-destroy-device ((hdevice u32)) s32
  (declare (ignore hdevice))
  (if (not (eq *d3dkmt-ref-mode* :none)) 0 (sext 32 #xC00000BB)))
(defhost host-d3dkmt-escape ((hadapter u32) (hdevice u32) (hcontext u32) (esc-type u32) (flags u32)
                             (off u32) (size u32)) s32
  (d3dkmt-ref-escape hadapter hdevice hcontext esc-type flags off size))
(defhost host-d3dkmt-create-context-virtual-hint ((hdevice u32) (node-ordinal u32) (engine-affinity u32)
                                                  (flags u32) (client-hint u32) (pdd-off u32) (pdd-size u32)) u32
  (declare (ignore hdevice node-ordinal engine-affinity flags client-hint pdd-off pdd-size))
  (if (not (eq *d3dkmt-ref-mode* :none))
      (progn (setq *d3dkmt-ref-status* 0) (d3dkmt-ref-alloc-handle))
      (progn (setq *d3dkmt-ref-status* #xC00000BB) 0)))
(defhost host-d3dkmt-create-context-virtual ((hdevice u32) (node-ordinal u32) (engine-affinity u32)
                                             (flags u32) (pdd-off u32) (pdd-size u32)) u32
  (host-d3dkmt-create-context-virtual-hint hdevice node-ordinal engine-affinity flags 0 pdd-off pdd-size))
(defhost host-d3dkmt-destroy-context ((hcontext u32)) s32
  (declare (ignore hcontext))
  (if (not (eq *d3dkmt-ref-mode* :none)) 0 (sext 32 #xC00000BB)))
(defhost host-d3dkmt-create-hw-queue ((hhw-context u32) (flags u32) (pdd-off u32) (pdd-size u32)
                                      (out-off u32)) s32
  (declare (ignore hhw-context flags pdd-off pdd-size))
  (if (eq *d3dkmt-ref-mode* :none)
      (sext 32 #xC00000BB)
      (multiple-value-bind (hsync cpu-va gpu-va) (d3dkmt-ref-make-fence 0)
        (let ((hq (d3dkmt-ref-alloc-handle))
              (ring-va (if (>= pdd-size #x20) (d3dkmt-ref-get (+ pdd-off #x18) 8) 0)))
          (push (list hq gpu-va ring-va) *d3dkmt-ref-hwqs*)
          (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dkmt_createhwqueue" "hhw_queue")) 4 hq)
          (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dkmt_createhwqueue" "hhw_queue_progress_fence")) 4 hsync)
          (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dkmt_createhwqueue" "fence_cpu_va")) 8 cpu-va)
          (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dkmt_createhwqueue" "fence_gpu_va")) 8 gpu-va)
          (setq *d3dkmt-ref-status* 0)
          0))))
(defhost host-d3dkmt-destroy-hw-queue ((hhw-queue u32)) s32
  (setq *d3dkmt-ref-hwqs* (remove hhw-queue *d3dkmt-ref-hwqs* :key #'first))
  (if (not (eq *d3dkmt-ref-mode* :none)) 0 (sext 32 #xC00000BB)))
(defhost host-d3dkmt-create-paging-queue ((hdevice u32) (priority u32) (phys-idx u32) (out-off u32)) s32
  (declare (ignore hdevice priority phys-idx))
  (if (eq *d3dkmt-ref-mode* :none)
      (sext 32 #xC00000BB)
      (multiple-value-bind (hsync cpu-va gpu-va) (d3dkmt-ref-make-fence 0)
        (declare (ignore gpu-va))
        (let ((hpq (d3dkmt-ref-alloc-handle)))
          (push (cons hpq hsync) *d3dkmt-ref-paging-syncs*)
          (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dkmt_createpagingqueue" "hpaging_queue")) 4 hpq)
          (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dkmt_createpagingqueue" "hsync_object")) 4 hsync)
          (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dkmt_createpagingqueue" "fence_cpu_va")) 8 cpu-va)
          (setq *d3dkmt-ref-status* 0)
          0))))
(defhost host-d3dkmt-destroy-paging-queue ((hpaging-queue u32)) s32
  (declare (ignore hpaging-queue))
  (if (not (eq *d3dkmt-ref-mode* :none)) 0 (sext 32 #xC00000BB)))
(defhost host-d3dkmt-create-monitored-fence ((hdevice u32) (initial-val u64) (engine-affinity u32)
                                             (flags u32) (out-off u32)) s32
  (declare (ignore hdevice engine-affinity flags))
  (if (eq *d3dkmt-ref-mode* :none)
      (sext 32 #xC00000BB)
      (multiple-value-bind (hsync cpu-va gpu-va) (d3dkmt-ref-make-fence initial-val)
        (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dkmt_createsynchronizationobject2" "hsync_object")) 4 hsync)
        (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dkmt_createsynchronizationobject2" "fence_value_cpu_va")) 8 cpu-va)
        (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dkmt_createsynchronizationobject2" "fence_value_gpu_va")) 8 gpu-va)
        (setq *d3dkmt-ref-status* 0)
        0)))
(defhost host-d3dkmt-destroy-sync-object ((hsync u32)) s32
  (declare (ignore hsync))
  (if (not (eq *d3dkmt-ref-mode* :none)) 0 (sext 32 #xC00000BB)))
(defhost host-d3dkmt-signal-from-cpu ((hdevice u32) (hsync u32) (fence-val u64) (flags u32)) s32
  (declare (ignore hdevice flags))
  (let ((e (d3dkmt-ref-fence-entry hsync)))
    (cond
      ((eq *d3dkmt-ref-mode* :none) (sext 32 #xC00000BB))
      (e (setf (third e) fence-val) (setq *d3dkmt-ref-status* 0) 0)
      (t (sext 32 #xC000000D)))))
(defhost host-d3dkmt-wait-from-cpu-timeout ((hdevice u32) (hsync u32) (fence-val u64) (flags u32)
                                            (timeout-ms u32)) s32
  (declare (ignore hdevice flags))
  (let ((e (d3dkmt-ref-fence-entry hsync)))
    (cond
      ((eq *d3dkmt-ref-mode* :none) (sext 32 #xC00000BB))
      ((and e (= timeout-ms #xFFFFFFFF))
       (when (< (third e) fence-val) (setf (third e) fence-val))
       (setq *d3dkmt-ref-status* 0)
       0)
      (e
       (let ((st (if (>= (third e) fence-val) 0 #x00000102)))
         (setq *d3dkmt-ref-status* st)
         st))
      (t (sext 32 #xC000000D)))))
(defhost host-d3dkmt-wait-from-cpu ((hdevice u32) (hsync u32) (fence-val u64) (flags u32)) s32
  (host-d3dkmt-wait-from-cpu-timeout hdevice hsync fence-val flags #xFFFFFFFF))
(defhost host-d3dkmt-signal-from-gpu ((hcontext u32) (hsync u32) (fence-val u64)) s32
  (declare (ignore hcontext))
  (let ((e (d3dkmt-ref-fence-entry hsync)))
    (cond
      ((eq *d3dkmt-ref-mode* :none) (sext 32 #xC00000BB))
      (e (setf (third e) fence-val) (setq *d3dkmt-ref-status* 0) 0)
      (t (sext 32 #xC000000D)))))
(defhost host-d3dkmt-wait-from-gpu ((hcontext u32) (hsync u32) (fence-val u64)) s32
  (declare (ignore hcontext hsync fence-val))
  (if (not (eq *d3dkmt-ref-mode* :none)) 0 (sext 32 #xC00000BB)))
(defhost host-d3dkmt-reserve-gpu-va ((hpaging-or-adapter u32) (base-va u64) (min-va u64) (max-va u64)
                                     (size u64) (out-off u32)) s32
  (declare (ignore hpaging-or-adapter min-va max-va))
  (if (eq *d3dkmt-ref-mode* :none)
      (sext 32 #xC00000BB)
      (let ((va (if (/= base-va 0) base-va
                    (prog1 *d3dkmt-ref-gpu-va* (incf *d3dkmt-ref-gpu-va* (max 4096 size))))))
        (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dddi_reservegpuvirtualaddress" "virtual_address")) 8 va)
        (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dddi_reservegpuvirtualaddress" "paging_fence_value")) 8 0)
        0)))
(defhost host-d3dkmt-map-gpu-va ((hpaging-queue u32) (halloc u32) (offset-pages u64) (size-pages u64)
                                 (protection u64) (out-off u32)) s32
  (declare (ignore hpaging-queue halloc offset-pages protection))
  (if (eq *d3dkmt-ref-mode* :none)
      (sext 32 #xC00000BB)
      (let* ((va *d3dkmt-ref-gpu-va*)
             (sz (* (max 1 size-pages) 4096))
             (psync (cdr (assoc hpaging-queue *d3dkmt-ref-paging-syncs* :test #'=)))
             (fe (and psync (d3dkmt-ref-fence-entry psync)))
             (pf (if fe (incf (third fe)) 1)))
        (incf *d3dkmt-ref-gpu-va* sz)
        (push (list va sz halloc) *d3dkmt-ref-gpu-maps*)
        (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dddi_mapgpuvirtualaddress" "virtual_address")) 8 va)
        (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dddi_mapgpuvirtualaddress" "paging_fence_value")) 8 pf)
        0)))
(defhost host-d3dkmt-free-gpu-va ((hadapter u32) (base-va u64) (size u64)) s32
  (declare (ignore hadapter base-va size))
  (if (not (eq *d3dkmt-ref-mode* :none)) 0 (sext 32 #xC00000BB)))
(defhost host-d3dkmt-create-alloc-sysmem ((hdevice u32) (size-bytes u64) (out-cpu-va-off u32)) u32
  (declare (ignore hdevice))
  (if (eq *d3dkmt-ref-mode* :none)
      (progn (setq *d3dkmt-ref-status* #xC00000BB) 0)
      (let* ((h (d3dkmt-ref-alloc-handle))
             (slot (1+ (length *d3dkmt-ref-sysmems*)))
             (cpu-va (+ #x7E2000000000 (* slot #x100000)))
             (vec (make-array size-bytes :element-type '(unsigned-byte 8) :initial-element 0)))
        (push (list h cpu-va vec) *d3dkmt-ref-sysmems*)
        (d3dkmt-ref-set out-cpu-va-off 8 cpu-va)
        (setq *d3dkmt-ref-status* 0)
        h)))
(defhost host-d3dkmt-destroy-alloc-sysmem ((hdevice u32) (halloc u32) (cpu-va u64)) s32
  (declare (ignore hdevice cpu-va))
  (if (eq *d3dkmt-ref-mode* :none)
      (sext 32 #xC00000BB)
      (progn
        (setq *d3dkmt-ref-sysmems* (remove halloc *d3dkmt-ref-sysmems* :key #'first :test #'=))
        0)))
(defhost host-d3dkmt-create-alloc2-pdd ((hdevice u32) (flags u32) (pdd-off u32) (pdd-size u32)) u32
  (declare (ignore hdevice flags))
  (if (eq *d3dkmt-ref-mode* :none)
      (progn (setq *d3dkmt-ref-status* #xC00000BB) 0)
      (let* ((h (d3dkmt-ref-alloc-handle))
             (sz (if (>= pdd-size #x24) (max 4096 (d3dkmt-ref-get (+ pdd-off #x20) 4)) 65536))
             (slot (1+ (length *d3dkmt-ref-sysmems*)))
             (cpu-va (+ #x7E2000000000 (* slot #x100000)))
             (vec (make-array sz :element-type '(unsigned-byte 8) :initial-element 0)))
        (push (list h cpu-va vec) *d3dkmt-ref-sysmems*)
        (setq *d3dkmt-ref-status* 0)
        h)))
(defhost host-d3dkmt-lock2 ((hdevice u32) (halloc u32) (flags u32) (out-cpu-va-off u32)) s32
  (declare (ignore hdevice flags))
  (if (eq *d3dkmt-ref-mode* :none)
      (sext 32 #xC00000BB)
      (let ((me (find halloc *d3dkmt-ref-sysmems* :key #'first :test #'=)))
        (if me
            (progn (d3dkmt-ref-set out-cpu-va-off 8 (second me)) (setq *d3dkmt-ref-status* 0) 0)
            (sext 32 #xC000000D)))))
(defhost host-d3dkmt-unlock2 ((hdevice u32) (halloc u32)) s32
  (declare (ignore hdevice halloc))
  (if (not (eq *d3dkmt-ref-mode* :none)) 0 (sext 32 #xC00000BB)))
(defhost host-d3dkmt-make-resident ((hpaging-queue u32) (allocs-off u32) (count u32)
                                    (flags u32) (out-off u32)) s32
  (declare (ignore hpaging-queue allocs-off count flags))
  (if (eq *d3dkmt-ref-mode* :none)
      (sext 32 #xC00000BB)
      (progn
        (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dddi_makeresident" "paging_fence_value")) 8 0)
        (d3dkmt-ref-set (+ out-off (d3dkmt-off "d3dddi_makeresident" "num_bytes_to_trim")) 8 0)
        (setq *d3dkmt-ref-status* 0)
        0)))
(defhost host-d3dkmt-evict ((hdevice u32) (allocs-off u32) (count u32) (flags u32)) s32
  (declare (ignore hdevice allocs-off count flags))
  (if (not (eq *d3dkmt-ref-mode* :none)) 0 (sext 32 #xC00000BB)))
(defun d3dkmt-ref-sysmem-entry (cpu-va bytes)
  (find-if (lambda (s)
             (and (>= cpu-va (second s))
                  (<= (+ (- cpu-va (second s)) bytes) (length (third s)))))
           *d3dkmt-ref-sysmems*))

(defhost host-d3dkmt-read-u64 ((cpu-va u64)) u64
  (let ((fe (d3dkmt-ref-fence-entry cpu-va :by-va t)))
    (if fe
        (third fe)
        (let ((me (d3dkmt-ref-sysmem-entry cpu-va 8)))
          (if me
              (let ((off (- cpu-va (second me))) (vec (third me)) (v 0))
                (dotimes (i 8 v) (setq v (logior v (ash (aref vec (+ off i)) (* 8 i))))))
              0)))))
(defhost host-d3dkmt-read-u32 ((cpu-va u64)) u32
  (let ((me (d3dkmt-ref-sysmem-entry cpu-va 4)))
    (if me
        (let ((off (- cpu-va (second me))) (vec (third me)) (v 0))
          (dotimes (i 4 v) (setq v (logior v (ash (aref vec (+ off i)) (* 8 i))))))
        0)))
(defhost host-d3dkmt-write-u32 ((cpu-va u64) (val u32)) nil
  (let ((me (d3dkmt-ref-sysmem-entry cpu-va 4)))
    (when me
      (let ((off (- cpu-va (second me))) (vec (third me)))
        (dotimes (i 4) (setf (aref vec (+ off i)) (ldb (byte 8 (* 8 i)) val))))))
  nil)
(defhost host-d3dkmt-read-mem ((arg-off u32) (src-cpu-va u64) (bytes u32)) nil
  (let ((me (d3dkmt-ref-sysmem-entry src-cpu-va bytes)))
    (when me
      (let ((off (- src-cpu-va (second me))) (vec (third me)))
        (dotimes (i bytes)
          (setf (aref *d3dkmt-ref-arg* (+ arg-off i)) (aref vec (+ off i)))))))
  nil)
(defhost host-d3dkmt-write-mem ((dst-cpu-va u64) (arg-off u32) (bytes u32)) nil
  (let ((me (d3dkmt-ref-sysmem-entry dst-cpu-va bytes)))
    (when me
      (let ((off (- dst-cpu-va (second me))) (vec (third me)))
        (dotimes (i bytes)
          (setf (aref vec (+ off i)) (aref *d3dkmt-ref-arg* (+ arg-off i)))))))
  nil)
(defhost host-d3dkmt-current-pid () u32
  (if (not (eq *d3dkmt-ref-mode* :none)) 1234 0))
(defhost host-d3dkmt-submit-command ((commands-va u64) (command-len u32) (flags u32) (hcontext u32)
                                     (pdd-off u32) (pdd-size u32)) s32
  (declare (ignore flags pdd-off pdd-size))
  (if (eq *d3dkmt-ref-mode* :none)
      (sext 32 #xC00000BB)
      (progn
        (push (list :submit hcontext commands-va command-len 0) *d3dkmt-ref-submissions*)
        (setq *d3dkmt-ref-status* 0)
        0)))
(defhost host-d3dkmt-submit-command-to-hw-queue ((hhw-queue u32) (fence-id u64) (cmd-va u64) (cmd-len u32)
                                                 (pdd-off u32) (pdd-size u32)) s32
  (if (eq *d3dkmt-ref-mode* :none)
      (sext 32 #xC00000BB)
      (let ((st (if *d3dkmt-ref-submit-hwq-fn*
                    (funcall *d3dkmt-ref-submit-hwq-fn* hhw-queue fence-id cmd-va cmd-len pdd-off pdd-size)
                    0)))
        (when (= st 0)
          (push (list :hwqueue hhw-queue cmd-va cmd-len fence-id) *d3dkmt-ref-submissions*))
        (setq *d3dkmt-ref-status* st)
        st)))
(defhost host-d3dkmt-last-status () s32 (sext 32 *d3dkmt-ref-status*))
(defhost host-d3dkmt-last-error () u32 *d3dkmt-ref-err*)
(defhost host-d3dkmt-last-bytes () u32 *d3dkmt-ref-bytes*)
(defhost host-d3dkmt-now-ns () u64 (incf *d3dkmt-ref-ns* 1000000))

;;; ---- Field accessors & shared WDDM adapter helpers ---------------------------------------------------

(defmacro d3dkmt-put (base struct field value)
  (destructuring-bind (off bytes) (kmd-field struct field)
    (ecase bytes
      (1 `(host-d3dkmt-arg-set8 (+ ,base ,off) ,value))
      (2 `(host-d3dkmt-arg-set16 (+ ,base ,off) ,value))
      (4 `(host-d3dkmt-arg-set32 (+ ,base ,off) ,value))
      (8 `(host-d3dkmt-arg-set64 (+ ,base ,off) ,value)))))

(defmacro d3dkmt-get (base struct field)
  (destructuring-bind (off bytes) (kmd-field struct field)
    (ecase bytes
      (1 `(host-d3dkmt-arg-get8 (+ ,base ,off)))
      (2 `(host-d3dkmt-arg-get16 (+ ,base ,off)))
      (4 `(host-d3dkmt-arg-get32 (+ ,base ,off)))
      (8 `(host-d3dkmt-arg-get64 (+ ,base ,off))))))

(defstruct (d3dkmt-adapter (:conc-name d3da-))
  (hadapter 0 :type u32)
  (hdevice 0 :type u32)
  (vendor 0 :type u32)
  (device 0 :type u32)
  (subsys 0 :type u32)
  (rev 0 :type u32)
  (bustype 0 :type u32)
  (luid-lo 0 :type u32)
  (luid-hi 0 :type s32))

(defun d3dkmt-open-vendor (a vendor-id)
  "Open a WDDM adapter matching VENDOR-ID (0 = any) and create a D3DKMT device handle -> 1, or 0."
  (declare (type d3dkmt-adapter a) (type u32 vendor-id))
  (let ((ha (host-d3dkmt-open vendor-id)))
    (declare (type u32 ha))
    (when (= ha 0)
      (return-from d3dkmt-open-vendor 0))
    (let ((hd (host-d3dkmt-create-device ha)))
      (declare (type u32 hd))
      (when (= hd 0)
        (host-d3dkmt-close ha)
        (return-from d3dkmt-open-vendor 0))
      (setf (d3da-hadapter a) ha
            (d3da-hdevice a) hd
            (d3da-vendor a) (host-d3dkmt-adapter-vendor)
            (d3da-device a) (host-d3dkmt-adapter-device)
            (d3da-subsys a) (host-d3dkmt-adapter-subsys)
            (d3da-rev a) (host-d3dkmt-adapter-rev)
            (d3da-bustype a) (host-d3dkmt-adapter-bustype)
            (d3da-luid-lo a) (host-d3dkmt-adapter-luid-lo)
            (d3da-luid-hi a) (host-d3dkmt-adapter-luid-hi))
      1)))

(defun d3dkmt-close (a)
  "Destroy the D3DKMT device and close the WDDM adapter handle."
  (declare (type d3dkmt-adapter a))
  (when (/= (d3da-hdevice a) 0)
    (host-d3dkmt-destroy-device (d3da-hdevice a))
    (setf (d3da-hdevice a) 0))
  (when (/= (d3da-hadapter a) 0)
    (host-d3dkmt-close (d3da-hadapter a))
    (setf (d3da-hadapter a) 0))
  nil)

(defun d3dkmt-query-adapter-info (a qai-type off size)
  "Invoke D3DKMTQueryAdapterInfo on adapter A at packet offset OFF -> NTSTATUS."
  (declare (type d3dkmt-adapter a) (type u32 qai-type off size))
  (host-d3dkmt-query-adapter-info (d3da-hadapter a) qai-type off size))

(defun d3dkmt-escape-on (a hdevice hcontext esc-type flags off size)
  "Invoke D3DKMTEscape with explicit HDEVICE and ESC-TYPE on packet at OFF -> NTSTATUS."
  (declare (type d3dkmt-adapter a) (type u32 hdevice hcontext esc-type flags off size))
  (host-d3dkmt-escape (d3da-hadapter a) hdevice hcontext esc-type flags off size))

(defun d3dkmt-escape (a esc-type flags off size)
  "Invoke D3DKMTEscape using A's D3DKMT hDevice handle on packet at OFF -> NTSTATUS."
  (declare (type d3dkmt-adapter a) (type u32 esc-type flags off size))
  (d3dkmt-escape-on a (d3da-hdevice a) 0 esc-type flags off size))

(defun d3dkmt-create-context-virtual (a node-ordinal engine-affinity flags pdd-off pdd-size)
  "Create a WDDM virtual context on adapter A -> hContext or 0."
  (declare (type d3dkmt-adapter a) (type u32 node-ordinal engine-affinity flags pdd-off pdd-size))
  (host-d3dkmt-create-context-virtual (d3da-hdevice a) node-ordinal engine-affinity flags pdd-off pdd-size))

(defun d3dkmt-create-context-virtual-hint (a node-ordinal engine-affinity flags client-hint pdd-off pdd-size)
  "Create a WDDM virtual context with D3DKMT_CLIENTHINT on adapter A -> hContext or 0."
  (declare (type d3dkmt-adapter a) (type u32 node-ordinal engine-affinity flags client-hint pdd-off pdd-size))
  (host-d3dkmt-create-context-virtual-hint (d3da-hdevice a) node-ordinal engine-affinity flags client-hint
                                           pdd-off pdd-size))

(defun d3dkmt-destroy-context (hcontext)
  "Destroy a WDDM context handle."
  (declare (type u32 hcontext))
  (if (/= hcontext 0) (host-d3dkmt-destroy-context hcontext) 0))

(defun d3dkmt-create-hw-queue (hhw-context flags pdd-off pdd-size out-off)
  "Create a WDDM 2.3 hardware queue under HHW-CONTEXT, storing d3dkmt_createhwqueue at OUT-OFF -> NTSTATUS."
  (declare (type u32 hhw-context flags pdd-off pdd-size out-off))
  (host-d3dkmt-create-hw-queue hhw-context flags pdd-off pdd-size out-off))

(defun d3dkmt-destroy-hw-queue (hhw-queue)
  "Destroy a WDDM hardware queue handle."
  (declare (type u32 hhw-queue))
  (if (/= hhw-queue 0) (host-d3dkmt-destroy-hw-queue hhw-queue) 0))

(defun d3dkmt-create-paging-queue (a priority phys-idx out-off)
  "Create a WDDM 2.0 paging queue on A, storing d3dkmt_createpagingqueue at OUT-OFF -> NTSTATUS."
  (declare (type d3dkmt-adapter a) (type u32 priority phys-idx out-off))
  (host-d3dkmt-create-paging-queue (d3da-hdevice a) priority phys-idx out-off))

(defun d3dkmt-destroy-paging-queue (hpaging-queue)
  "Destroy a WDDM paging queue handle."
  (declare (type u32 hpaging-queue))
  (if (/= hpaging-queue 0) (host-d3dkmt-destroy-paging-queue hpaging-queue) 0))

(defun d3dkmt-create-monitored-fence (a initial-val engine-affinity flags out-off)
  "Create a WDDM monitored fence on A, storing d3dkmt_createsynchronizationobject2 at OUT-OFF -> NTSTATUS."
  (declare (type d3dkmt-adapter a) (type u64 initial-val) (type u32 engine-affinity flags out-off))
  (host-d3dkmt-create-monitored-fence (d3da-hdevice a) initial-val engine-affinity flags out-off))

(defun d3dkmt-destroy-sync-object (hsync)
  "Destroy a WDDM synchronization object."
  (declare (type u32 hsync))
  (if (/= hsync 0) (host-d3dkmt-destroy-sync-object hsync) 0))

(defun d3dkmt-signal-from-cpu (a hsync fence-val flags)
  "Signal monitored fence HSYNC from CPU to FENCE-VAL -> NTSTATUS."
  (declare (type d3dkmt-adapter a) (type u32 hsync flags) (type u64 fence-val))
  (host-d3dkmt-signal-from-cpu (d3da-hdevice a) hsync fence-val flags))

(defun d3dkmt-wait-from-cpu (a hsync fence-val flags)
  "Wait on CPU until monitored fence HSYNC reaches FENCE-VAL -> NTSTATUS."
  (declare (type d3dkmt-adapter a) (type u32 hsync flags) (type u64 fence-val))
  (host-d3dkmt-wait-from-cpu (d3da-hdevice a) hsync fence-val flags))

(defun d3dkmt-wait-from-cpu-timeout (a hsync fence-val flags timeout-ms)
  "Wait up to TIMEOUT-MS on CPU until monitored fence HSYNC reaches FENCE-VAL -> NTSTATUS."
  (declare (type d3dkmt-adapter a) (type u32 hsync flags timeout-ms) (type u64 fence-val))
  (host-d3dkmt-wait-from-cpu-timeout (d3da-hdevice a) hsync fence-val flags timeout-ms))

(defun d3dkmt-signal-from-gpu (hcontext hsync fence-val)
  "Submit GPU fence signal of HSYNC to FENCE-VAL on HCONTEXT -> NTSTATUS."
  (declare (type u32 hcontext hsync) (type u64 fence-val))
  (host-d3dkmt-signal-from-gpu hcontext hsync fence-val))

(defun d3dkmt-wait-from-gpu (hcontext hsync fence-val)
  "Submit GPU fence wait for HSYNC >= FENCE-VAL on HCONTEXT -> NTSTATUS."
  (declare (type u32 hcontext hsync) (type u64 fence-val))
  (host-d3dkmt-wait-from-gpu hcontext hsync fence-val))

(defun d3dkmt-reserve-gpu-va (hpaging-or-adapter base-va min-va max-va size out-off)
  "Reserve a GPU VA range, writing d3dddi_reservegpuvirtualaddress at OUT-OFF -> NTSTATUS."
  (declare (type u32 hpaging-or-adapter out-off) (type u64 base-va min-va max-va size))
  (host-d3dkmt-reserve-gpu-va hpaging-or-adapter base-va min-va max-va size out-off))

(defun d3dkmt-map-gpu-va (hpaging-queue halloc offset-pages size-pages protection out-off)
  "Map allocation HALLOC into GPU VA space, writing d3dddi_mapgpuvirtualaddress at OUT-OFF -> NTSTATUS."
  (declare (type u32 hpaging-queue halloc out-off) (type u64 offset-pages size-pages protection))
  (host-d3dkmt-map-gpu-va hpaging-queue halloc offset-pages size-pages protection out-off))

(defun d3dkmt-free-gpu-va (a base-va size)
  "Release GPU VA range BASE-VA..(+ BASE-VA SIZE) on adapter A -> NTSTATUS."
  (declare (type d3dkmt-adapter a) (type u64 base-va size))
  (host-d3dkmt-free-gpu-va (d3da-hadapter a) base-va size))

(defun d3dkmt-create-alloc-sysmem (a size-bytes out-cpu-va-off)
  "Allocate ExistingSysMem WDDM allocation on A, writing CPU VA u64 at OUT-CPU-VA-OFF -> hAllocation or 0."
  (declare (type d3dkmt-adapter a) (type u64 size-bytes) (type u32 out-cpu-va-off))
  (host-d3dkmt-create-alloc-sysmem (d3da-hdevice a) size-bytes out-cpu-va-off))

(defun d3dkmt-create-alloc2-pdd (a flags pdd-off pdd-size)
  "Create a WDDM D3DKMTCreateAllocation2 with driver-private allocation data -> hAllocation or 0."
  (declare (type d3dkmt-adapter a) (type u32 flags pdd-off pdd-size))
  (host-d3dkmt-create-alloc2-pdd (d3da-hdevice a) flags pdd-off pdd-size))

(defun d3dkmt-lock2 (a halloc flags out-cpu-va-off)
  "Lock allocation HALLOC on A for CPU access, writing CPU VA u64 at OUT-CPU-VA-OFF -> NTSTATUS."
  (declare (type d3dkmt-adapter a) (type u32 halloc flags out-cpu-va-off))
  (host-d3dkmt-lock2 (d3da-hdevice a) halloc flags out-cpu-va-off))

(defun d3dkmt-unlock2 (a halloc)
  "Unlock allocation HALLOC on A -> NTSTATUS."
  (declare (type d3dkmt-adapter a) (type u32 halloc))
  (host-d3dkmt-unlock2 (d3da-hdevice a) halloc))

(defun d3dkmt-make-resident (hpaging-queue allocs-off count flags out-off)
  "Make COUNT allocations at ALLOCS-OFF resident on HPAGING-QUEUE, writing d3dddi_makeresident at OUT-OFF -> NTSTATUS."
  (declare (type u32 hpaging-queue allocs-off count flags out-off))
  (host-d3dkmt-make-resident hpaging-queue allocs-off count flags out-off))

(defun d3dkmt-evict (a allocs-off count flags)
  "Evict COUNT allocations at ALLOCS-OFF on A -> NTSTATUS."
  (declare (type d3dkmt-adapter a) (type u32 allocs-off count flags))
  (host-d3dkmt-evict (d3da-hdevice a) allocs-off count flags))

(defun d3dkmt-destroy-alloc-sysmem (a halloc cpu-va)
  "Destroy ExistingSysMem allocation HALLOC and free backing memory CPU-VA."
  (declare (type d3dkmt-adapter a) (type u32 halloc) (type u64 cpu-va))
  (host-d3dkmt-destroy-alloc-sysmem (d3da-hdevice a) halloc cpu-va))

(defun d3dkmt-submit-command (commands-va command-len flags hcontext pdd-off pdd-size)
  "Submit a command buffer via D3DKMTSubmitCommand on HCONTEXT -> NTSTATUS."
  (declare (type u64 commands-va) (type u32 command-len flags hcontext pdd-off pdd-size))
  (host-d3dkmt-submit-command commands-va command-len flags hcontext pdd-off pdd-size))

(defun d3dkmt-submit-command-to-hw-queue (hhw-queue fence-id cmd-va cmd-len pdd-off pdd-size)
  "Submit a command buffer via D3DKMTSubmitCommandToHwQueue on HHW-QUEUE -> NTSTATUS."
  (declare (type u32 hhw-queue cmd-len pdd-off pdd-size) (type u64 fence-id cmd-va))
  (host-d3dkmt-submit-command-to-hw-queue hhw-queue fence-id cmd-va cmd-len pdd-off pdd-size))

(define-host-setting "D3DKMT_ADAPTER" "N"
  "the matching WDDM adapter by index (default: the first matching vendor adapter)"
  :when :gpu-d3dkmt-nv)
