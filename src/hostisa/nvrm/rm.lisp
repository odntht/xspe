;;;; rm.lisp - OS-independent NVIDIA RM classes, control commands, arch IDs and GPFIFO/pushbuffer encoders.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Shared across host OS transports (Windows WDDM src/hostisa/d3dkmt/nv.lisp and Linux /dev/nvidia*
;;;; src/hostisa/nvrm/linux.lisp). Class numbers, control commands, architecture IDs and RM parameter
;;;; structs follow [NVRM-ABI] (NVIDIA/open-gpu-kernel-modules 620.85.02 MIT SDK headers); compute and
;;;; I2M method offsets follow [OPENGPUDOC] (classes/compute/clc7c0.h and clc9c0.h, MIT), the 3D classes' numbers
;;;; its classes/3d/clc097.h, clc197.h, clc597.h, clc797.h and clc997.h; their methods are cls3d.lisp's.

(in-package :hostisa.nvrm)

;;; ---- OS-independent NVIDIA RM parameter structs (LP64 / Win64 LLP64 identical) ----------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *nvrm-rm-structs* nil "ordered list of (kmd-name c-name) for OS-independent RM parameter structs"))

(defmacro defnvrm-rm-struct (name c-name &rest fields)
  "Declare an OS-independent NVIDIA RM parameter struct via core DEFKMD-STRUCT and record its C name."
  `(progn
     (defkmd-struct ,name ,@fields)
     (eval-when (:compile-toplevel :load-toplevel :execute)
       (let ((kname (string-downcase (symbol-name ',name))))
         (setq *nvrm-rm-structs*
               (append (remove kname *nvrm-rm-structs* :key #'first :test #'string=)
                       (list (list kname ,c-name))))))))

(defnvrm-rm-struct nv_rm_mc_arch_info "NV2080_CTRL_MC_GET_ARCH_INFO_PARAMS"
  (architecture :u32) (implementation :u32) (revision :u32) (sub_revision :u8) (_pad0 :u8) (_pad1 :u16))
(defnvrm-rm-struct nv0000_ctrl_gpu_get_attached_ids_params "NV0000_CTRL_GPU_GET_ATTACHED_IDS_PARAMS"
  (gpu_ids :u32 32))
(defnvrm-rm-struct nv0080_alloc_parameters "NV0080_ALLOC_PARAMETERS"
  (device_id :u32) (h_client_share :u32) (h_target_client :u32) (h_target_device :u32) (flags :u32) (_pad0 :u32)
  (va_space_size :u64) (va_start_internal :u64) (va_limit_internal :u64) (va_mode :u32) (_pad1 :u32))
(defnvrm-rm-struct nv2080_alloc_parameters "NV2080_ALLOC_PARAMETERS"
  (sub_device_id :u32))
(defnvrm-rm-struct nv_vaspace_alloc_params "NV_VASPACE_ALLOCATION_PARAMETERS"
  (index :u32) (flags :u32) (va_size :u64) (va_start_internal :u64) (va_limit_internal :u64)
  (big_page_size :u32) (_pad0 :u32) (va_base :u64) (pasid :u32) (_pad1 :u32))
(defnvrm-rm-struct nv_memory_desc_params "NV_MEMORY_DESC_PARAMS"
  (base :u64) (size :u64) (address_space :u32) (cache_attrib :u32))
(defnvrm-rm-struct nv_channel_alloc_params "NV_CHANNEL_ALLOC_PARAMS"
  (h_object_error :u32) (h_object_buffer :u32) (gp_fifo_offset :u64) (gp_fifo_entries :u32) (flags :u32)
  (h_context_share :u32) (h_vaspace :u32) (h_handle_vaspace :u32) (h_userd_memory :u32 8)
  (userd_offset :u64 8) (engine_type :u32) (cid :u32) (sub_device_id :u32) (h_object_ecc_error :u32)
  (instance_mem nv_memory_desc_params) (userd_mem nv_memory_desc_params)
  (ramfc_mem nv_memory_desc_params) (mthdbuf_mem nv_memory_desc_params)
  (h_phys_channel_group :u32) (internal_flags :u32)
  (error_notifier_mem nv_memory_desc_params) (ecc_error_notifier_mem nv_memory_desc_params)
  (process_id :u32) (sub_process_id :u32) (encrypt_iv :u32 3) (decrypt_iv :u32 3) (hmac_nonce :u32 8)
  (tpc_config_id :u32) (_pad :u32))
(defnvrm-rm-struct nv_memory_allocation_params "NV_MEMORY_ALLOCATION_PARAMS"
  (owner :u32) (type :u32) (flags :u32) (width :u32) (height :u32) (pitch :s32)
  (attr :u32) (attr2 :u32) (format :u32) (compr_covg :u32) (zcull_covg :u32)
  (range_lo :u64) (range_hi :u64) (size :u64) (alignment :u64) (offset :u64)
  (limit :u64) (address :u64) (ctag_offset :u32) (h_vaspace :u32)
  (internal_flags :u32) (tag :u32) (numa_node :s32))
(defnvrm-rm-struct nv_memory_virtual_allocation_params "NV_MEMORY_VIRTUAL_ALLOCATION_PARAMS"
  (offset :u64) (limit :u64) (h_vaspace :u32))
(defnvrm-rm-struct nv_channel_group_alloc_params "NV_CHANNEL_GROUP_ALLOCATION_PARAMETERS"
  (h_object_error :u32) (h_object_ecc_error :u32) (h_vaspace :u32) (engine_type :u32)
  (b_is_calling_context_vgpu_plugin :u8) (reserved :u32) (reserved2 :u32) (internal_flags :u32))
(defnvrm-rm-struct nv_ctxshare_alloc_params "NV_CTXSHARE_ALLOCATION_PARAMETERS"
  (h_vaspace :u32) (flags :u32) (subctx_id :u32) (reserved :u32))
(defnvrm-rm-struct nva06f_ctrl_gpfifo_schedule_params "NVA06F_CTRL_GPFIFO_SCHEDULE_PARAMS"
  (b_enable :u8) (b_skip_submit :u8) (b_skip_enable :u8))
(defnvrm-rm-struct nvc36f_ctrl_cmd_gpfifo_get_work_submit_token_params "NVC36F_CTRL_CMD_GPFIFO_GET_WORK_SUBMIT_TOKEN_PARAMS"
  (work_submit_token :u32))
(defnvrm-rm-struct nv_gr_alloc_params "NV_GR_ALLOCATION_PARAMETERS"
  (version :u32) (flags :u32) (size :u32) (caps :u32))
(defnvrm-rm-struct nv_hopper_usermode_a_params "NV_HOPPER_USERMODE_A_PARAMS"
  (b_bar1_mapping :u8) (b_priv :u8))
;; [NVRM-ABI] ctrl2080fb.h: fbInfoListSize, then NV2080_CTRL_FB_INFO_MAX_LIST_SIZE (128) {index, data} pairs
(defnvrm-rm-struct nv2080_ctrl_fb_get_info_v2_params "NV2080_CTRL_FB_GET_INFO_V2_PARAMS"
  (fb_info_list_size :u32) (fb_info_list :u32 256))

;;; ---- OS-independent RM classes, control commands, arch IDs and methods ------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *nvrm-constants*
    '(;; PCI vendor ID
      ("PCI_VENDOR_NVIDIA" #x10DE)
      ;; NVIDIA RM classes ([NVRM-ABI] cl0002.h, cl0040.h, cl0080.h, cl2080.h, cl90f1.h, clc56f.h, clc7c0.h, clc9c0.h)
      ("NV01_CONTEXT_DMA" #x00000002)
      ("NV01_MEMORY_SYSTEM" #x0000003E)
      ("NV01_MEMORY_LOCAL_USER" #x00000040)
      ("NV01_ROOT_CLIENT" #x00000041)
      ("NV01_MEMORY_VIRTUAL" #x00000070)
      ("NV01_DEVICE_0" #x00000080)
      ("NV20_SUBDEVICE_0" #x00002080)
      ("NV50_MEMORY_VIRTUAL" #x000050A0)
      ("FERMI_CONTEXT_SHARE_A" #x00009067)
      ("FERMI_VASPACE_A" #x000090F1)
      ("KEPLER_CHANNEL_GROUP_A" #x0000A06C)
      ("MAXWELL_CHANNEL_GPFIFO_A" #x0000B06F)
      ("PASCAL_CHANNEL_GPFIFO_A" #x0000C06F)
      ("PASCAL_A" #x0000C097)                                ; the 3D classes: [OPENGPUDOC] classes/3d
      ("PASCAL_B" #x0000C197)
      ("PASCAL_COMPUTE_A" #x0000C0C0)
      ("PASCAL_COMPUTE_B" #x0000C1C0)
      ("VOLTA_USERMODE_A" #x0000C361)
      ("VOLTA_CHANNEL_GPFIFO_A" #x0000C36F)
      ("TURING_USERMODE_A" #x0000C461)
      ("TURING_CHANNEL_GPFIFO_A" #x0000C46F)
      ("TURING_A" #x0000C597)
      ("TURING_COMPUTE_A" #x0000C5C0)
      ("AMPERE_USERMODE_A" #x0000C561)
      ("AMPERE_CHANNEL_GPFIFO_A" #x0000C56F)
      ("HOPPER_USERMODE_A" #x0000C661)
      ("AMPERE_CHANNEL_GPFIFO_B" #x0000C76F)
      ("AMPERE_B" #x0000C797)
      ("AMPERE_COMPUTE_B" #x0000C7C0)
      ("HOPPER_CHANNEL_GPFIFO_A" #x0000C86F)
      ("BLACKWELL_CHANNEL_GPFIFO_A" #x0000C96F)
      ("ADA_A" #x0000C997)
      ("ADA_COMPUTE_A" #x0000C9C0)
      ;; Usermode & USERD offsets ([NVRM-ABI] clc361.h, clc56f.h)
      ("NVC361_NV_USERMODE_SIZE" #x00010000)
      ("NVC361_NOTIFY_CHANNEL_PENDING" #x00000090)
      ("NVC56F_USERD_GPGET" #x00000088)
      ("NVC56F_USERD_GPPUT" #x0000008C)
      ;; Pre-Volta USERD page ([NVDRIVER] fifo.rs USERD_GP_PUT): the same GPGET/GPPUT words
      ("NVC06F_USERD_GPGET" #x00000088)
      ("NVC06F_USERD_GPPUT" #x0000008C)
      ;; Engine & RM control commands ([NVRM-ABI] ctrl0000gpu.h, ctrl2080mc.h, ctrla06c.h, ctrla06fgpfifo.h, ctrlc36f.h)
      ("NV2080_ENGINE_TYPE_GR0" 1)
      ("NV0000_CTRL_CMD_GPU_GET_ATTACHED_IDS" #x00000201)
      ("NV0000_CTRL_CMD_GPU_GET_ID_INFO_V2" #x00000205)
      ("NV0080_CTRL_CMD_GPU_GET_NUM_SUBDEVICES" #x00800280)
      ("NV2080_CTRL_CMD_GPU_GET_NAME_STRING" #x20800110)
      ("NV2080_CTRL_CMD_GPU_GET_SHORT_NAME_STRING" #x20800111)
      ("NV2080_CTRL_CMD_MC_GET_ARCH_INFO" #x20801701)
      ("NV2080_CTRL_CMD_FB_GET_INFO_V2" #x20801303)         ; [NVRM-ABI] ctrl2080fb.h
      ("NV2080_CTRL_FB_INFO_INDEX_RAM_SIZE" 7)               ; KiB of framebuffer memory on the subdevice
      ("NVA06C_CTRL_CMD_GPFIFO_SCHEDULE" #xA06C0101)
      ("NVA06F_CTRL_CMD_GPFIFO_SCHEDULE" #xA06F0103)
      ("NVC36F_CTRL_CMD_GPFIFO_GET_WORK_SUBMIT_TOKEN" #xC36F0108)
      ;; Allocation & DMA mapping flags ([NVRM-ABI] nvos.h, alloc_channel.h)
      ("NVOS32_FUNCTION_ALLOC_SIZE" 2)
      ("NVOS32_TYPE_IMAGE" 0)
      ("NVOS32_TYPE_DEPTH" 1)
      ("NVOS32_ATTR_DEPTH_32" #x00000004)
      ("NVOS32_ATTR_FORMAT_BLOCK_LINEAR" #x00020000)
      ("NVOS32_ATTR_Z_TYPE_FLOAT" #x00040000)
      ("NVOS32_ATTR_ZS_PACKING_Z32" #x00100000)
      ("NVOS32_ALLOC_FLAGS_ALIGNMENT_FORCE" #x00000100)
      ("NVOS32_ALLOC_FLAGS_MEMORY_HANDLE_PROVIDED" #x00004000)
      ("NVOS32_ALLOC_FLAGS_MAP_NOT_REQUIRED" #x00008000)
      ("NVOS32_ALLOC_FLAGS_VIRTUAL" #x00080000)
      ("NVOS32_ATTR_PAGE_SIZE_4KB" #x00800000)
      ("NVOS32_ATTR_LOCATION_VIDMEM" #x00000000)
      ("NVOS32_ATTR_LOCATION_PCI" #x02000000)
      ("NVOS32_ATTR_PHYSICALITY_NONCONTIGUOUS" #x08000000)
      ("NVOS32_ATTR_PHYSICALITY_CONTIGUOUS" #x10000000)
      ("NVOS32_ATTR_PHYSICALITY_ALLOW_NONCONTIGUOUS" #x18000000)
      ("NVOS32_ATTR_COHERENCY_UNCACHED" #x00000000)
      ("NVOS32_ATTR_COHERENCY_CACHED" #x20000000)
      ("NVOS32_ATTR_COHERENCY_WRITE_COMBINE" #x40000000)
      ("NVOS32_ATTR2_GPU_CACHEABLE_NO" #x00000008)
      ("NVOS46_FLAGS_ACCESS_READ_WRITE" #x00000000)
      ("NVOS46_FLAGS_CACHE_SNOOP_ENABLE" #x00000010)
      ("NVOS46_FLAGS_DMA_OFFSET_FIXED_TRUE" #x00008000)
      ("NVOS04_FLAGS_DELAY_CHANNEL_SCHEDULING_TRUE" #x00000040)
      ("NV_CTXSHARE_ALLOCATION_FLAGS_SUBCONTEXT_SYNC" #x00000000)
      ;; Architecture IDs ([NVRM-ABI] ctrl2080mc.h; pre-Turing values *(unverified)*)
      ("NV_ARCH_MAXWELL" #x0120)
      ("NV_ARCH_PASCAL" #x0130)
      ("NV_ARCH_VOLTA" #x0140)
      ("NV_ARCH_TURING" #x0160)
      ("NV_ARCH_AMPERE" #x0170)
      ("NV_ARCH_HOPPER" #x0180)
      ("NV_ARCH_ADA" #x0190)
      ("NV_ARCH_BLACKWELL" #x01A0)              ; GB100 (SM100)
      ("NV_ARCH_BLACKWELL_GB200" #x01B0)        ; GB200 (SM120)
      ("NV_ARCH_RUBIN" #x01C0)
      ;; RM status codes
      ("NV_STATUS_OK" 0)
      ("NV_STATUS_NOT_SUPPORTED" #x56)
      ;; GPFIFO & pushbuffer encoding ([NVRM-ABI] clc56f.h, [NVDRIVER-WIN] channels.rs)
      ("NV_GPFIFO_FMT_MAXWELL" 0)
      ("NV_GPFIFO_FMT_TURING" 1)
      ("NV_GPFIFO_FMT_HOPPER" 2)
      ("NV_PB_MODE_INCREMENT" 1)
      ("NV_PB_MODE_NON_INCREMENT" 3)
      ("NV_PB_MODE_INCREMENT_ONCE" 5)
      ("NVC56F_SET_OBJECT" #x0000)
      ("NVC56F_NOP" #x0008)
      ("NVC56F_SEMAPHOREA" #x0010)
      ("NVC56F_SEMAPHOREB" #x0014)
      ("NVC56F_SEMAPHOREC" #x0018)
      ("NVC56F_SEMAPHORED" #x001C)
      ("NVC56F_SEMAPHORED_OP_RELEASE" #x00000002)
      ("NVC56F_SEMAPHORED_RELEASE_WFI" #x10000002)
      ("NVC56F_NON_STALL_INTERRUPT" #x0020)
      ("NVC56F_WFI" #x0078)
      ;; Shared Ampere (0xC7C0) / Ada (0xC9C0) I2M & compute methods ([OPENGPUDOC] clc7c0.h, clc9c0.h)
      ("NVRM_I2M_SUBCH" 1)
      ("NVRM_LINE_LENGTH_IN" #x0180)
      ("NVRM_LINE_COUNT" #x0184)
      ("NVRM_OFFSET_OUT_UPPER" #x0188)
      ("NVRM_OFFSET_OUT" #x018C)
      ("NVRM_LAUNCH_DMA" #x01B0)
      ("NVRM_LAUNCH_DMA_INLINE_PITCH" #x00000011)
      ("NVRM_LOAD_INLINE_DATA" #x01B4)
      ("NVRM_COMPUTE_SUBCH" 1)
      ("NVRM_3D_SUBCH" 0)                                    ; [MESATU] nv_push.h: 3D 0, compute 1
      ("NVRM_COMP_SET_OBJECT" #x0000)
      ("NVRM_INVALIDATE_SHADER_CACHES" #x021C)
      ("NVRM_SET_SHADER_SHARED_MEMORY_WINDOW_A" #x02A0)
      ("NVRM_SET_SHADER_SHARED_MEMORY_WINDOW_B" #x02A4)
      ("NVRM_SET_CWD_SLOT_COUNT" #x02B0)
      ("NVRM_SEND_PCAS_A" #x02B4)
      ("NVRM_SEND_SIGNALING_PCAS_B" #x02BC)                  ; [OPENGPUDOC] clc5c0.h (Turing; no PCAS2)
      ("NVRM_PCAS_B_INVALIDATE_SCHEDULE" #x00000003)         ; INVALIDATE 0:0 and SCHEDULE 1:1 TRUE
      ("NVRM_SEND_SIGNALING_PCAS2_B" #x02C0)
      ("NVRM_PCAS2_SCHEDULE" #x00000002)
      ("NVRM_PCAS2_INVALIDATE_COPY_SCHEDULE" #x00000003)
      ("NVRM_PCAS2_PREFETCH_SCHEDULE" #x00000009)
      ("NVRM_PCAS2_INVALIDATE_PREFETCH_COPY_SCHEDULE" #x0000000A)
      ("NVRM_SET_SHADER_LOCAL_MEMORY_NON_THROTTLED_A" #x02E4)
      ("NVRM_SET_SHADER_LOCAL_MEMORY_NON_THROTTLED_B" #x02E8)
      ("NVRM_SET_SHADER_LOCAL_MEMORY_NON_THROTTLED_C" #x02EC)
      ("NVRM_SET_SPA_VERSION" #x0310)
      ("NVRM_SPA_VERSION_PASCAL_60" #x00000600)              ; MAJOR 15:8, MINOR 7:0: SM 6.0 *(unverified)*
      ("NVRM_SPA_VERSION_PASCAL_61" #x00000601)              ; SM 6.1 *(unverified)*
      ("NVRM_SPA_VERSION_TURING" #x00000705)                 ; MAJOR 15:8, MINOR 7:0: SM 7.5 *(unverified)*
      ("NVRM_SPA_VERSION_AMPERE" #x00000806)
      ("NVRM_SPA_VERSION_ADA" #x00000809)
      ("NVRM_SET_SHADER_LOCAL_MEMORY_A" #x0790)
      ("NVRM_SET_SHADER_LOCAL_MEMORY_B" #x0794)
      ("NVRM_SET_SHADER_LOCAL_MEMORY_WINDOW_A" #x07B0)
      ("NVRM_SET_SHADER_LOCAL_MEMORY_WINDOW_B" #x07B4)
      ("NVRM_SET_SHADER_EXCEPTIONS" #x1528)
      ("NVRM_SET_PROGRAM_REGION_A" #x1608)                   ; [OPENGPUDOC] clc0c0.h / clc1c0.h (Pascal)
      ("NVRM_SET_PROGRAM_REGION_B" #x160C)
      ("NVRM_INVALIDATE_SHADER_CACHES_NO_WFI" #x1698)
      ("NVRM_INVALIDATE_SHADER_CACHES_ALL" #x00001011)
      ;; QMD enums of every version (CWD_MEMBAR_TYPE_L1_SYSMEMBAR: clc0c0qmd.h, clc5c0qmd.h, clc7c0qmd.h, clc9c0qmd.h)
      ("NVRM_QMD_CWD_MEMBAR_L1_SYSMEMBAR" 1)
      ;; QMD v2.01 enums of Pascal 0xC0C0/0xC1C0 ([OPENGPUDOC] clc0c0qmd.h, clc1c0qmd.h)
      ("NVRM_QMDV02_01_BYTES" 256)
      ("NVRM_QMDV02_01_RELEASE_MEMBAR_FE_SYSMEMBAR" 1)
      ("NVRM_QMDV02_01_RELEASE_STRUCT_FOUR_WORDS" 0)
      ;; QMD v2.03 enums of Turing 0xC5C0 ([OPENGPUDOC] clc5c0qmd.h)
      ("NVRM_QMDV02_03_BYTES" 256)
      ("NVRM_QMDV02_03_RELEASE_MEMBAR_FE_SYSMEMBAR" 1)
      ("NVRM_QMDV02_03_RELEASE_STRUCT_FOUR_WORDS" 0)
      ;; QMD v3.00 enums shared by Ampere 0xC7C0 and Ada 0xC9C0 ([OPENGPUDOC] clc7c0qmd.h, clc9c0qmd.h)
      ("NVRM_QMDV03_00_BYTES" 256)
      ("NVRM_QMDV03_00_MAJOR_VERSION" 3)
      ("NVRM_QMDV03_00_MINOR_VERSION" 0)
      ("NVRM_QMDV03_00_CWD_MEMBAR_L1_NONE" 0)
      ("NVRM_QMDV03_00_CWD_MEMBAR_L1_SYSMEMBAR" 1)
      ("NVRM_QMDV03_00_CWD_MEMBAR_L1_MEMBAR" 3)
      ("NVRM_QMDV03_00_SM_CONFIG_32KB" #x09)
      ("NVRM_QMDV03_00_SM_CONFIG_100KB" #x1A)
      ("NVRM_QMDV03_00_SASS_VERSION_AMPERE" #x86)
      ("NVRM_QMDV03_00_SASS_VERSION_ADA" #x89)
      ("NVRM_QMDV03_00_RELEASE_MEMBAR_SYSMEMBAR" 1)
      ("NVRM_QMDV03_00_RELEASE_STRUCT_FOUR_WORDS" 0)
      ("NVRM_QMDV03_00_RELEASE_STRUCT_ONE_WORD" 1)
      ("NVRM_QMDV03_00_RELEASE_STRUCT_TWO_WORDS" 2)
      ("NVRM_QMDV03_00_DEPENDENT_ACTION_SCHEDULE" 1)
      ("NVRM_QMDV03_00_DEPENDENT_ACTION_INVALIDATE_COPY_SCHEDULE" 3)
      ("NVRM_QMDV03_00_DEPENDENT_ACTION_DECREMENT_DEPENDENCE" 4)
      ;; Minimal SM75+ compute instruction opcodes ([NAK] sm70_encode.rs / src/isa/nvsass/gen/sm86-enc.lisp)
      ("NV_SM89_SR_LANEID" #x00)
      ("NV_SM89_SR_TID_X" #x21)
      ("NV_SM89_SR_TID_Y" #x22)
      ("NV_SM89_SR_TID_Z" #x23)
      ("NV_SM89_SR_CTAID_X" #x25)
      ("NV_SM89_SR_CTAID_Y" #x26)
      ("NV_SM89_SR_CTAID_Z" #x27)
      ("NV_SM89_OP_IADD3_RR" #x210)
      ("NV_SM89_OP_LOP3_RR" #x212)
      ("NV_SM89_OP_IMAD_RR" #x224)
      ("NV_SM89_OP_SEL_RR" #x207)
      ("NV_SM89_OP_IMNMX_RR" #x217)
      ("NV_SM89_OP_PRMT_RR" #x216)
      ("NV_SM89_OP_SHF_RR" #x219)
      ("NV_SM89_OP_FMUL_RR" #x220)
      ("NV_SM89_OP_FADD_RR" #x221)
      ("NV_SM89_OP_FFMA_RR" #x223)
      ("NV_SM89_OP_F2I_RR" #x305)
      ("NV_SM89_OP_I2F_RR" #x306)
      ("NV_SM89_OP_ISETP_RR" #x20C)
      ("NV_SM89_OP_ISETP_IR" #x80C)
      ("NV_SM89_OP_MOV_IR" #x802)
      ("NV_SM89_OP_MOV_CR" #xA02)
      ("NV_SM89_OP_SHF_IR" #x819)
      ("NV_SM89_OP_S2R" #x919)
      ("NV_SM89_OP_BRA" #x947)
      ("NV_SM89_OP_LDG" #x981)
      ("NV_SM89_OP_LDS" #x984)
      ("NV_SM89_OP_STG" #x986)
      ("NV_SM89_OP_STS" #x988)
      ("NV_SM89_OP_ATOMG_NOU" #x3A8)
      ("NV_SM89_OP_RED" #x98E)
      ("NV_SM89_OP_SHFL_II" #xF89)
      ("NV_SM89_OP_BAR" #xB1D)
      ("NV_SM89_OP_EXIT" #x94D)
      ("NV_SM89_SHFL_IDX" 0)
      ("NV_SM89_SHFL_UP" 1)
      ("NV_SM89_SHFL_DOWN" 2)
      ("NV_SM89_SHFL_BFLY" 3)
      ("NV_SM89_ATOM_TYPE_U32" 0)
      ("NV_SM89_ATOM_TYPE_S32" 1)
      ("NV_SM89_ATOM_OP_ADD" 0)
      ("NV_SM89_ATOM_OP_MIN" 1)
      ("NV_SM89_ATOM_OP_MAX" 2)
      ("NV_SM89_ATOM_OP_AND" 5)
      ("NV_SM89_ATOM_OP_OR" 6)
      ("NV_SM89_ATOM_OP_XOR" 7)
      ("NV_SM89_ATOM_OP_EXCH" 8)
      ("NV_SM89_ICMP_LT" 1)
      ("NV_SM89_ICMP_EQ" 2)
      ("NV_SM89_ICMP_LE" 3)
      ("NV_SM89_ICMP_GT" 4)
      ("NV_SM89_ICMP_NE" 5)
      ("NV_SM89_ICMP_GE" 6)))

  (defun nvrm-const-value (name)
    (let ((c (assoc name *nvrm-constants* :test #'string=)))
      (unless c (error "nvrm: no constant ~A" name))
      (second c))))

(defmacro nvrm-const (name) (nvrm-const-value name))

(defconstant +nvrm-nvc56f-non-stall-intr+ #x0020)

;;; ---- Architecture, SM, compute class and SPA/SASS helpers -------------------------------------------

(defun nvrm-arch-sm-code (arch-id impl-id)
  "Map NVIDIA ARCH-ID ([NVRM-ABI] ctrl2080mc.h) + IMPL-ID to numeric SM code (53..120), or 0."
  (declare (type u32 arch-id impl-id))
  (let ((major (logand arch-id #xFFFFFFF0))
        (minor (if (/= impl-id 0) impl-id (logand arch-id #xF))))
    (declare (type u32 major minor))
    (case major
      (#x0120 53)                                      ; GM20x Maxwell *(unverified)*
      (#x0130 (if (= minor 0) 60 61))                   ; GP100 is sm60, GP102..GP108 sm61 ([NVDRIVER] class_db.rs)
      (#x0140 70)                                      ; GV10x Volta *(unverified)*
      (#x0160 75)                                      ; TU10x Turing
      (#x0170 (cond ((= minor 0) 80)                   ; GA100 -> sm80
                    ((= minor #x0B) 87)                ; GA10B -> sm87
                    (t 86)))                           ; GA102/103/104/106/107 -> sm86
      (#x0180 90)                                      ; GH100 Hopper
      (#x0190 89)                                      ; AD10x Ada Lovelace
      (#x01A0 100)                                     ; GB10x Blackwell
      (#x01B0 120)                                     ; GB20x Blackwell
      (otherwise 0))))

;;; ---- The SMs xspe drives: one declared table, read at run time and by the configure -------------------
;;;
;;; One form a line: (defnvrm-sm SM "CHIPS" "COMPUTE" "CHANNEL" "GPFIFO" QMD SMEM-KIB "SPA" "3D"). CHIPS is a
;;; regular expression of the DEFGPUCHIP names of src/isa/vk/gpus.lisp with this SM (GP100 is sm60, GP102..
;;; GP108 sm61, TU102..TU117 are sm75, GA102..GA107 sm86, AD102..AD107 sm89; GA100 is sm80): cmake/nvrmsm.cmake
;;; reads these lines and gives XSPE_GPU=nvrm no GPU slot on another chip, with the reason, once. COMPUTE,
;;; CHANNEL and GPFIFO name the compute class, the GPFIFO channel class and its GPFIFO entry format ([NVRM-ABI]
;;; clc0c0.h, clc1c0.h, clc06f.h, clc5c0.h, clc46f.h, clc7c0.h, clc56f.h, clc9c0.h), QMD the major version of
;;; the compute class's QMD (qmd1.lisp, qmd2.lisp, qmd3.lisp), SMEM-KIB the largest shared-memory carveout of
;;; an SM ([MESATU] nouveau_device.c: Pascal GP100 64 KiB and GP10x 96 KiB, Turing 32 or 64 KiB, Ampere GA10x
;;; and Ada up to 100 KiB), SPA the SET_SPA_VERSION payload and 3D the 3D class ([OPENGPUDOC] classes/3d: its
;;; number; which chip has it is by the family's name *(unverified)*), whose method table cls3d.lisp names. A GPU
;;; whose SM has no row is refused, named, once (card.lisp).

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *nvrm-sms* nil "rows (SM CHIPS COMPUTE CHANNEL GPFIFO QMD SMEM-KIB SPA 3D) of the SMs xspe drives, in SM order")
  (defun nvrm-sm-row-value (row field)
    (ecase field
      (:sm (first row))
      (:compute (nvrm-const-value (third row)))
      (:channel (nvrm-const-value (fourth row)))
      (:gpfifo (nvrm-const-value (fifth row)))
      (:qmd (sixth row))
      (:smem-kib (seventh row))
      (:spa (nvrm-const-value (eighth row)))
      (:class-3d (nvrm-const-value (nth 8 row))))))

(defmacro defnvrm-sm (sm chips compute channel gpfifo qmd smem-kib spa class-3d)
  "Declare that xspe drives SM (gpus.lisp's chips matching CHIPS) with these classes, QMD version and limits."
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *nvrm-sms*
           (sort (cons (list ,sm ,chips ,compute ,channel ,gpfifo ,qmd ,smem-kib ,spa ,class-3d)
                       (remove ,sm *nvrm-sms* :key #'first))
                 #'< :key #'first))))

(defnvrm-sm 60 "GP100" "PASCAL_COMPUTE_A" "PASCAL_CHANNEL_GPFIFO_A" "NV_GPFIFO_FMT_MAXWELL" 1 64 "NVRM_SPA_VERSION_PASCAL_60" "PASCAL_A")
(defnvrm-sm 61 "GP10[2-8]" "PASCAL_COMPUTE_B" "PASCAL_CHANNEL_GPFIFO_A" "NV_GPFIFO_FMT_MAXWELL" 1 96 "NVRM_SPA_VERSION_PASCAL_61" "PASCAL_B")
(defnvrm-sm 75 "TU1[01][0-9]" "TURING_COMPUTE_A" "TURING_CHANNEL_GPFIFO_A" "NV_GPFIFO_FMT_TURING" 2 64 "NVRM_SPA_VERSION_TURING" "TURING_A")
(defnvrm-sm 86 "GA10[2-7]" "AMPERE_COMPUTE_B" "AMPERE_CHANNEL_GPFIFO_A" "NV_GPFIFO_FMT_TURING" 3 100 "NVRM_SPA_VERSION_AMPERE" "AMPERE_B")
(defnvrm-sm 89 "AD10[2-7]" "ADA_COMPUTE_A" "AMPERE_CHANNEL_GPFIFO_A" "NV_GPFIFO_FMT_TURING" 3 100 "NVRM_SPA_VERSION_ADA" "ADA_A")

(defmacro nvrm-sm-select (sm field)
  "FIELD of SM's row of the SM table, or 0 when xspe does not drive SM."
  `(case ,sm
     ,@(mapcar (lambda (row) `(,(first row) ,(nvrm-sm-row-value row field))) *nvrm-sms*)
     (otherwise 0)))

(defmacro nvrm-class-select (class-id field)
  "FIELD of the SM table's row whose compute class is CLASS-ID, or 0."
  `(case ,class-id
     ,@(mapcar (lambda (row) `(,(nvrm-sm-row-value row :compute) ,(nvrm-sm-row-value row field))) *nvrm-sms*)
     (otherwise 0)))

(defun nvrm-compute-class-for-sm (sm)
  "The compute class of numeric SM code SM (60 -> 0xC0C0, 61 -> 0xC1C0, 75 -> 0xC5C0, 86 -> 0xC7C0, 89 -> 0xC9C0), or 0."
  (declare (type u32 sm))
  (nvrm-sm-select sm :compute))

(defun nvrm-3d-class-for-sm (sm)
  "The 3D class of SM (60 -> 0xC097, 61 -> 0xC197, 75 -> 0xC597, 86 -> 0xC797, 89 -> 0xC997), or 0."
  (declare (type u32 sm))
  (nvrm-sm-select sm :class-3d))

(defun nvrm-channel-class-for-sm (sm)
  "The GPFIFO channel class of SM (60 and 61 -> 0xC06F, 75 -> 0xC46F, 86 and 89 -> 0xC56F), or 0."
  (declare (type u32 sm))
  (nvrm-sm-select sm :channel))

(defun nvrm-gpfifo-format-for-sm (sm)
  "The GPFIFO entry format of SM's channel (Maxwell 0 on Pascal, Turing 1 on Turing/Ampere/Ada), or 0."
  (declare (type u32 sm))
  (nvrm-sm-select sm :gpfifo))

(defun nvrm-qmd-major-for-class (class-id)
  "The QMD major version of compute CLASS-ID (0xC0C0/0xC1C0 -> 1, 0xC5C0 -> 2, 0xC7C0/0xC9C0 -> 3), or 0."
  (declare (type u32 class-id))
  (nvrm-class-select class-id :qmd))

(defun nvrm-smem-max-kib-for-class (class-id)
  "The largest shared-memory carveout in KiB of an SM of compute CLASS-ID, or 0."
  (declare (type u32 class-id))
  (nvrm-class-select class-id :smem-kib))

(defmacro nvrm-say-supported-sms ()
  "Print the SMs of the SM table as SM60/SM61/SM75/SM86/SM89."
  `(progn
     ,@(let ((lead t) (out nil))
         (dolist (row *nvrm-sms* (nreverse out))
           (push `(host-write-string ,(format nil "~:[/~;~]SM~D" lead (first row))) out)
           (setq lead nil)))
     nil))

(defun nvrm-usermode-class-for-sm (sm)
  "Return the USERMODE class ID for numeric SM code (75 -> 0xC461, 80/86/87/89 -> 0xC561, 90 -> 0xC661), or 0.
Pascal (60, 61) has no USERMODE object: its channel's USERD is a BAR1 page that the channel handle maps
([NVDRIVER] node.rs, channel.rs)."
  (declare (type u32 sm))
  (case sm
    (75 (nvrm-const "TURING_USERMODE_A"))
    ((80 86 87 89) (nvrm-const "AMPERE_USERMODE_A"))
    (90 (nvrm-const "HOPPER_USERMODE_A"))
    (otherwise 0)))

(defun nvrm-qmd3-sass-version (class-id)
  "Return QMD v3.00 SASS_VERSION for compute CLASS-ID (0xC7C0 -> #x86, 0xC9C0 -> #x89), or 0."
  (declare (type u32 class-id))
  (case class-id
    (#xC7C0 (nvrm-const "NVRM_QMDV03_00_SASS_VERSION_AMPERE"))
    (#xC9C0 (nvrm-const "NVRM_QMDV03_00_SASS_VERSION_ADA"))
    (otherwise 0)))

(defun nvrm-spa-version-for-class (class-id)
  "Return SET_SPA_VERSION payload for compute CLASS-ID (0xC0C0 -> #x0600, 0xC1C0 -> #x0601, 0xC5C0 -> #x0705,
0xC7C0 -> #x0806, 0xC9C0 -> #x0809), or 0."
  (declare (type u32 class-id))
  (nvrm-class-select class-id :spa))

(defun nvrm-sass-version-for-sm (sm)
  "The QMD SASS_VERSION of numeric SM code SM: major in bits 7:4, minor in 3:0 (61 -> #x61, 86 -> #x86), or 0."
  (declare (type u32 sm))
  (if (= sm 0) 0 (logior (ash (floor sm 10) 4) (mod sm 10))))

(defun nvrm-say-sm (sm)
  "Print numeric SM code SM as smNN, or sm? when unknown."
  (declare (type u32 sm))
  (host-write-string "sm")
  (if (> sm 0)
      (host-write-udec sm)
      (host-write-string "?"))
  nil)

;;; ---- GPFIFO & pushbuffer encoders -------------------------------------------------------------------

(defun nvrm-gpfifo-encode (fmt addr bytes wait-p)
  "Encode a 64-bit GPFIFO entry for FMT (MAXWELL=0, TURING=1, HOPPER=2), 4B-aligned ADDR/BYTES -> u64 or 0."
  (declare (type u32 fmt bytes wait-p) (type u64 addr))
  (when (or (/= (logand addr 3) 0) (/= (logand bytes 3) 0) (= bytes 0) (> (ash bytes -2) #x1FFFFF))
    (return-from nvrm-gpfifo-encode 0))
  (let ((end (+ addr (1- bytes)))
        (low-mask #xFFFFFFFFFF))
    (declare (type u64 end low-mask))
    (when (and (< fmt 2) (> end low-mask))
      (return-from nvrm-gpfifo-encode 0))
    (let ((lo (logand (wrap 32 addr) #xFFFFFFFC))
          (hi (logior (logand (wrap 32 (ash addr -32)) #xFF)
                      (ash (ash bytes -2) 10)
                      (if (= fmt (nvrm-const "NV_GPFIFO_FMT_MAXWELL")) (ash 1 8) 0)
                      (if (/= wait-p 0) (ash 1 31) 0))))
      (declare (type u32 lo hi))
      (logior (wrap 64 lo) (ash (wrap 64 hi) 32)))))

(defun nvrm-pb-header (mode method subchannel count)
  "Encode a 32-bit pushbuffer method header (MODE=1 Inc/3 NonInc/5 IncOnce, byte offset METHOD) -> u32 or 0."
  (declare (type u32 mode method subchannel count))
  (when (or (/= (logand method 3) 0) (> (ash method -2) #xFFF) (> subchannel 7) (= count 0) (> count #x1FFF))
    (return-from nvrm-pb-header 0))
  (when (and (/= mode 1) (/= mode 3) (/= mode 5))
    (return-from nvrm-pb-header 0))
  (logior (ash mode 29) (ash count 16) (ash subchannel 13) (ash method -2)))

;;; ---- Single-source-of-truth pushbuffer & bitfield emitter macros ------------------------------------

(defmacro nvrm-set-bits-body (get32 set32 arg-off lo-bit hi-bit val)
  "Write unsigned integer VAL into bit range [HI-BIT:LO-BIT] relative to byte offset ARG-OFF."
  (let ((base (gensym "BASE")) (b (gensym "B")) (hi (gensym "HI")) (v (gensym "V"))
        (w-off (gensym "WOFF")) (bit-idx (gensym "BIDX")) (bit-mask (gensym "BMASK"))
        (cur (gensym "CUR")))
    `(let ((,base ,arg-off)
           (,b ,lo-bit)
           (,hi ,hi-bit)
           (,v ,val))
       (declare (type u32 ,base ,b ,hi) (type u64 ,v))
       (loop while (<= ,b ,hi) do
         (let* ((,w-off (+ ,base (* (ash ,b -5) 4)))
                (,bit-idx (logand ,b 31))
                (,bit-mask (wrap 32 (ash 1 ,bit-idx)))
                (,cur (,get32 ,w-off)))
           (declare (type u32 ,w-off ,bit-idx ,bit-mask ,cur))
           (if (/= (logand ,v 1) 0)
               (,set32 ,w-off (logior ,cur ,bit-mask))
               (,set32 ,w-off (logand ,cur (logxor #xFFFFFFFF ,bit-mask)))))
         (setq ,v (ash ,v -1))
         (incf ,b))
       nil)))

(defmacro nvrm-pb-emit-sem-release-body (set32 arg-off gpu-va payload)
  "Emit a 5-dword NVC56F_SEMAPHOREA..D WFI release packet via SET32 at byte offset ARG-OFF -> 20."
  (let ((off (gensym "OFF")) (va (gensym "VA")) (pay (gensym "PAY")))
    `(let ((,off ,arg-off) (,va ,gpu-va) (,pay ,payload))
       (declare (type u32 ,off ,pay) (type u64 ,va))
       (,set32 ,off (nvrm-pb-header (nvrm-const "NV_PB_MODE_INCREMENT")
                                    (nvrm-const "NVC56F_SEMAPHOREA") 0 4))
       (,set32 (+ ,off 4) (wrap 32 (ash ,va -32)))
       (,set32 (+ ,off 8) (wrap 32 ,va))
       (,set32 (+ ,off 12) ,pay)
       (,set32 (+ ,off 16) (nvrm-const "NVC56F_SEMAPHORED_RELEASE_WFI"))
       20)))

(defmacro nvrm-pb-emit-non-stall-intr-body (set32 arg-off)
  "Emit a 2-dword NVC56F_NON_STALL_INTERRUPT packet via SET32 at byte offset ARG-OFF -> 8."
  (let ((off (gensym "OFF")))
    `(let ((,off ,arg-off))
       (declare (type u32 ,off))
       (,set32 ,off (nvrm-pb-header (nvrm-const "NV_PB_MODE_INCREMENT")
                                    +nvrm-nvc56f-non-stall-intr+ 0 1))
       (,set32 (+ ,off 4) 0)
       8)))

(defmacro nvrm-pb-emit-i2m-body (set32 arg-off dst-gpu-va w0 w1 w2 w3)
  "Emit a 12-dword subchannel-1 I2M inline copy packet (16B payload) via SET32 at ARG-OFF -> 48."
  (let ((off (gensym "OFF")) (dst (gensym "DST")) (subch (gensym "SUBCH"))
        (v0 (gensym "W0")) (v1 (gensym "W1")) (v2 (gensym "W2")) (v3 (gensym "W3")))
    `(let ((,off ,arg-off) (,dst ,dst-gpu-va)
           (,v0 ,w0) (,v1 ,w1) (,v2 ,w2) (,v3 ,w3)
           (,subch (nvrm-const "NVRM_I2M_SUBCH")))
       (declare (type u32 ,off ,subch ,v0 ,v1 ,v2 ,v3) (type u64 ,dst))
       (,set32 ,off (nvrm-pb-header (nvrm-const "NV_PB_MODE_INCREMENT")
                                    (nvrm-const "NVRM_LINE_LENGTH_IN") ,subch 4))
       (,set32 (+ ,off 4) 16)
       (,set32 (+ ,off 8) 1)
       (,set32 (+ ,off 12) (wrap 32 (ash ,dst -32)))
       (,set32 (+ ,off 16) (wrap 32 ,dst))
       (,set32 (+ ,off 20) (nvrm-pb-header (nvrm-const "NV_PB_MODE_INCREMENT")
                                           (nvrm-const "NVRM_LAUNCH_DMA") ,subch 1))
       (,set32 (+ ,off 24) (nvrm-const "NVRM_LAUNCH_DMA_INLINE_PITCH"))
       (,set32 (+ ,off 28) (nvrm-pb-header (nvrm-const "NV_PB_MODE_NON_INCREMENT")
                                           (nvrm-const "NVRM_LOAD_INLINE_DATA") ,subch 4))
       (,set32 (+ ,off 32) ,v0)
       (,set32 (+ ,off 36) ,v1)
       (,set32 (+ ,off 40) ,v2)
       (,set32 (+ ,off 44) ,v3)
       48)))

;;; ---- Pure word-array pushbuffer emitters ------------------------------------------------------------

(defun nvrm-pb-emit-sem-release (words byte-off gpu-va payload)
  "Write a 5-dword NVC56F_SEMAPHOREA..D WFI release packet into WORDS at BYTE-OFF -> 20 (bytes)."
  (declare (type (simple-array u32 (*)) words) (type u32 byte-off payload) (type u64 gpu-va))
  (macrolet ((w-set (o v) `(setf (aref words (ash ,o -2)) ,v)))
    (nvrm-pb-emit-sem-release-body w-set byte-off gpu-va payload)))

(defun nvrm-pb-emit-non-stall-intr (words byte-off)
  "Write a 2-dword NVC56F_NON_STALL_INTERRUPT packet into WORDS at BYTE-OFF -> 8 (bytes)."
  (declare (type (simple-array u32 (*)) words) (type u32 byte-off))
  (macrolet ((w-set (o v) `(setf (aref words (ash ,o -2)) ,v)))
    (nvrm-pb-emit-non-stall-intr-body w-set byte-off)))

(defun nvrm-pb-emit-i2m (words byte-off dst-gpu-va w0 w1 w2 w3)
  "Write a 12-dword subchannel-1 I2M inline copy packet (16B) into WORDS at BYTE-OFF -> 48 (bytes)."
  (declare (type (simple-array u32 (*)) words) (type u32 byte-off w0 w1 w2 w3) (type u64 dst-gpu-va))
  (macrolet ((w-set (o v) `(setf (aref words (ash ,o -2)) ,v)))
    (nvrm-pb-emit-i2m-body w-set byte-off dst-gpu-va w0 w1 w2 w3)))
