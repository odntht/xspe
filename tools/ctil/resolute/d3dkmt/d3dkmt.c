/* d3dkmt.c - the d3dkmt resolute: shared Win32 D3DKMT (gdi32.dll) WDDM backend.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Implements the generic Windows WDDM D3DKMT user-mode thunks dynamically via
 * LoadLibraryA("gdi32.dll") and GetProcAddress so no WDK headers or import libraries are required.
 * Wire structs and query constants are specified in src/hostisa/d3dkmt/wddm.lisp ([NVDRIVER-WIN]).
 */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "d3dkmt.h"
#include "unix.h"
#include "../common/setting.h" /* --d3dkmt-adapter: the platform's store */

#define D3DKMT_ARG_BYTES 65536u
#define D3DKMT_MAX_ADAPTERS 32u
#define D3DKMT_STATUS_NOT_SUPPORTED ((int32_t)0xC00000BBu)
#define D3DKMT_STATUS_NO_SUCH_DEVICE ((int32_t)0xC000000Eu)
#define D3DKMT_STATUS_INVALID_PARAM ((int32_t)0xC000000Du)

/* 8-byte aligned static argument and escape packet buffer (zero per-call heap allocations) */
static union {
	unsigned char b[D3DKMT_ARG_BYTES];
	uint64_t align;
} d3dkmt_block;
#define d3dkmt_arg d3dkmt_block.b

static int32_t last_nt_status;
static uint32_t last_win32_err;
static uint32_t last_ioctl_bytes;
static uint32_t cached_luid_lo;
static int32_t cached_luid_hi;
static uint32_t cached_vendor;
static uint32_t cached_device;
static uint32_t cached_subsys;
static uint32_t cached_rev;
static uint32_t cached_bustype;

unsigned char *CTIL_N(d3dkmt_arg_at)(uint32_t off, uint32_t bytes)
{
	if (off > D3DKMT_ARG_BYTES || bytes > D3DKMT_ARG_BYTES - off) {
		CTIL_TRAP_HOST("an argument block access past its 65536 bytes", "d3dkmt");
		return d3dkmt_arg;
	}
	return d3dkmt_arg + off;
}

void CTIL_N(d3dkmt_set_last)(int32_t nt_status, uint32_t win32_err, uint32_t ioctl_bytes)
{
	last_nt_status = nt_status;
	last_win32_err = win32_err;
	last_ioctl_bytes = ioctl_bytes;
}

void CTIL_N(host_d3dkmt_arg_clear)(void) { memset(d3dkmt_arg, 0, D3DKMT_ARG_BYTES); }

void CTIL_N(host_d3dkmt_arg_set8)(uint32_t off, uint8_t v) { *CTIL_N(d3dkmt_arg_at)(off, 1) = v; }

void CTIL_N(host_d3dkmt_arg_set16)(uint32_t off, uint16_t v)
{
	memcpy(CTIL_N(d3dkmt_arg_at)(off, 2), &v, 2);
}

void CTIL_N(host_d3dkmt_arg_set32)(uint32_t off, uint32_t v)
{
	memcpy(CTIL_N(d3dkmt_arg_at)(off, 4), &v, 4);
}

void CTIL_N(host_d3dkmt_arg_set64)(uint32_t off, uint64_t v)
{
	memcpy(CTIL_N(d3dkmt_arg_at)(off, 8), &v, 8);
}

uint8_t CTIL_N(host_d3dkmt_arg_get8)(uint32_t off) { return *CTIL_N(d3dkmt_arg_at)(off, 1); }

uint16_t CTIL_N(host_d3dkmt_arg_get16)(uint32_t off)
{
	uint16_t v;
	memcpy(&v, CTIL_N(d3dkmt_arg_at)(off, 2), 2);
	return v;
}

uint32_t CTIL_N(host_d3dkmt_arg_get32)(uint32_t off)
{
	uint32_t v;
	memcpy(&v, CTIL_N(d3dkmt_arg_at)(off, 4), 4);
	return v;
}

uint64_t CTIL_N(host_d3dkmt_arg_get64)(uint32_t off)
{
	uint64_t v;
	memcpy(&v, CTIL_N(d3dkmt_arg_at)(off, 8), 8);
	return v;
}

uint64_t CTIL_N(host_d3dkmt_arg_addr)(uint32_t off)
{
	return (uint64_t)(uintptr_t)CTIL_N(d3dkmt_arg_at)(off, 0);
}

uint32_t CTIL_N(host_d3dkmt_arg_is)(uint32_t off, const char *text)
{
	char tbuf[256];
	const char *ht = ctil_kit_name(text, tbuf, sizeof tbuf);
	size_t n = strlen(ht);
	unsigned char *p = CTIL_N(d3dkmt_arg_at)(off, (uint32_t)n + 1u);
	return memcmp(p, ht, n) == 0 && p[n] == 0;
}

void CTIL_N(host_d3dkmt_say_arg)(uint32_t off, uint32_t max_bytes)
{
	unsigned char *p = CTIL_N(d3dkmt_arg_at)(off, max_bytes);
	char text[512];
	uint32_t cap = max_bytes < (uint32_t)(sizeof text - 1) ? max_bytes : (uint32_t)(sizeof text - 1);
	uint32_t i = 0;
	while (i < cap && p[i] != 0)
		i++;
	memcpy(text, p, i);
	text[i] = 0;
	CTIL_N(host_write_host_string)(text);
}

uint32_t CTIL_N(host_d3dkmt_adapter_luid_lo)(void) { return cached_luid_lo; }
int32_t CTIL_N(host_d3dkmt_adapter_luid_hi)(void) { return cached_luid_hi; }
uint32_t CTIL_N(host_d3dkmt_adapter_vendor)(void) { return cached_vendor; }
uint32_t CTIL_N(host_d3dkmt_adapter_device)(void) { return cached_device; }
uint32_t CTIL_N(host_d3dkmt_adapter_subsys)(void) { return cached_subsys; }
uint32_t CTIL_N(host_d3dkmt_adapter_rev)(void) { return cached_rev; }
uint32_t CTIL_N(host_d3dkmt_adapter_bustype)(void) { return cached_bustype; }
int32_t CTIL_N(host_d3dkmt_last_status)(void) { return last_nt_status; }
uint32_t CTIL_N(host_d3dkmt_last_error)(void) { return last_win32_err; }
uint32_t CTIL_N(host_d3dkmt_last_bytes)(void) { return last_ioctl_bytes; }

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>

/* D3DKMT user-mode ABI structs matching Windows WDK d3dkmthk.h on x86_64/Win32 */
struct wddm_d3dkmt_adapterinfo {
	uint32_t h_adapter;
	uint32_t luid_low;
	int32_t luid_high;
	uint32_t num_of_sources;
	uint32_t b_precise_present_preferred;
};

struct wddm_d3dkmt_enumadapters2 {
	uint32_t num_adapters;
	uint32_t pad0;
	struct wddm_d3dkmt_adapterinfo *p_adapters;
};

struct wddm_d3dkmt_closeadapter {
	uint32_t h_adapter;
};

struct wddm_d3dkmt_queryadapterinfo {
	uint32_t h_adapter;
	uint32_t type;
	uint64_t p_private_driver_data; /* D3DKMT_PTR 64-bit ABI */
	uint32_t private_driver_data_size;
	uint32_t pad0;
};

struct wddm_d3dkmt_createdevice {
	uint64_t h_adapter; /* union { D3DKMT_HANDLE hAdapter; VOID *pAdapter; } */
	uint32_t flags;
	uint32_t h_device;
	uint64_t p_command_buffer;
	uint32_t command_buffer_size;
	uint32_t pad1;
	uint64_t p_allocation_list;
	uint32_t allocation_list_size;
	uint32_t pad2;
	uint64_t p_patch_location_list;
	uint32_t patch_location_list_size;
	uint32_t pad3;
};

struct wddm_d3dkmt_destroydevice {
	uint32_t h_device;
};

struct wddm_d3dkmt_escape {
	uint32_t h_adapter;
	uint32_t h_device;
	uint32_t type;
	uint32_t flags;
	uint64_t p_private_driver_data; /* D3DKMT_PTR 64-bit ABI */
	uint32_t private_driver_data_size;
	uint32_t h_context;
};

struct wddm_d3dkmt_phys_device_ids {
	uint32_t physical_adapter_index;
	uint32_t vendor_id;
	uint32_t device_id;
	uint32_t sub_vendor_id;
	uint32_t sub_system_id;
	uint32_t revision_id;
	uint32_t bus_type;
};

struct wddm_d3dkmt_handle_arg {
	uint32_t handle;
};

struct wddm_d3dkmt_createcontextvirtual {
	uint32_t h_device;
	uint32_t node_ordinal;
	uint32_t engine_affinity;
	uint32_t flags;
	uint64_t p_private_driver_data;
	uint32_t private_driver_data_size;
	uint32_t client_hint;
	uint32_t h_context;
	uint32_t pad0;
};

struct wddm_d3dkmt_createhwqueue {
	uint32_t h_hw_context;
	uint32_t flags;
	uint32_t private_driver_data_size;
	uint32_t pad0;
	uint64_t p_private_driver_data;
	uint32_t h_hw_queue;
	uint32_t h_hw_queue_progress_fence;
	uint64_t fence_cpu_va;
	uint64_t fence_gpu_va;
};

struct wddm_d3dkmt_createpagingqueue {
	uint32_t h_device;
	uint32_t priority;
	uint32_t h_paging_queue;
	uint32_t h_sync_object;
	uint64_t fence_cpu_va;
	uint32_t physical_adapter_index;
	uint32_t pad0;
};

struct wddm_d3dkmt_createsync2 {
	uint32_t h_device;
	uint32_t pad0;
	uint32_t info_type;
	uint32_t info_flags;
	uint64_t initial_fence_value;
	uint64_t fence_cpu_va;
	uint64_t fence_gpu_va;
	uint32_t engine_affinity;
	uint32_t pad1;
	uint64_t reserved[5];
	uint32_t h_sync_object;
	uint32_t pad2;
};

struct wddm_d3dkmt_signal_cpu {
	uint32_t h_device;
	uint32_t object_count;
	uint64_t object_handle_array;
	uint64_t fence_value_array;
	uint32_t flags;
	uint32_t pad0;
};

struct wddm_d3dkmt_wait_cpu {
	uint32_t h_device;
	uint32_t object_count;
	uint64_t object_handle_array;
	uint64_t fence_value_array;
	uint64_t h_async_event;
	uint32_t flags;
	uint32_t pad0;
};

struct wddm_d3dkmt_sync_gpu {
	uint32_t h_context;
	uint32_t object_count;
	uint64_t object_handle_array;
	uint64_t monitored_fence_value_array;
	uint64_t reserved[7];
};

struct wddm_d3dddi_reserve_gpu_va {
	uint32_t h_paging_or_adapter;
	uint32_t pad0;
	uint64_t base_address;
	uint64_t minimum_address;
	uint64_t maximum_address;
	uint64_t size;
	uint32_t reservation_type;
	uint32_t pad1;
	uint64_t driver_protection;
	uint64_t virtual_address;
	uint64_t paging_fence_value;
};

struct wddm_d3dddi_map_gpu_va {
	uint32_t h_paging_queue;
	uint32_t pad0;
	uint64_t base_address;
	uint64_t minimum_address;
	uint64_t maximum_address;
	uint32_t h_allocation;
	uint32_t pad1;
	uint64_t offset_in_pages;
	uint64_t size_in_pages;
	uint64_t protection;
	uint64_t driver_protection;
	uint32_t reserved0;
	uint32_t pad2;
	uint64_t reserved1;
	uint64_t virtual_address;
	uint64_t paging_fence_value;
};

struct wddm_d3dkmt_free_gpu_va {
	uint32_t h_adapter;
	uint32_t pad0;
	uint64_t base_address;
	uint64_t size;
};

struct wddm_d3dddi_allocationinfo2 {
	uint32_t h_allocation;
	uint32_t pad0;
	uint64_t p_system_mem;
	uint64_t p_private_driver_data;
	uint32_t private_driver_data_size;
	uint32_t vidpn_source_id;
	uint32_t flags;
	uint32_t pad1;
	uint64_t gpu_virtual_address;
	uint32_t priority;
	uint32_t pad2;
	uint64_t reserved[5];
};

struct wddm_d3dkmt_lock2 {
	uint32_t h_device;
	uint32_t h_allocation;
	uint32_t flags;
	uint32_t pad0;
	uint64_t p_data;
};

struct wddm_d3dkmt_unlock2 {
	uint32_t h_device;
	uint32_t h_allocation;
};

struct wddm_d3dddi_makeresident {
	uint32_t h_paging_queue;
	uint32_t num_allocations;
	uint64_t allocation_list;
	uint64_t priority_list;
	uint32_t flags;
	uint32_t pad0;
	uint64_t paging_fence_value;
	uint64_t num_bytes_to_trim;
};

struct wddm_d3dkmt_evict {
	uint32_t h_device;
	uint32_t num_allocations;
	uint64_t allocation_list;
	uint32_t flags;
	uint32_t pad0;
	uint64_t num_bytes_to_trim;
};

struct wddm_d3dkmt_createstdalloc {
	uint32_t type;
	uint32_t pad0;
	uint64_t existing_heap_size;
	uint32_t flags;
	uint32_t pad1;
};

struct wddm_d3dkmt_createallocation {
	uint32_t h_device;
	uint32_t h_resource;
	uint32_t h_global_share;
	uint32_t pad0;
	uint64_t p_private_runtime_data;
	uint32_t private_runtime_data_size;
	uint32_t pad1;
	uint64_t p_standard_allocation;
	uint32_t private_driver_data_size;
	uint32_t num_allocations;
	uint64_t p_allocation_info2;
	uint32_t flags;
	uint32_t pad2;
	uint64_t h_private_runtime_resource_handle;
};

struct wddm_d3dkmt_destroyallocation2 {
	uint32_t h_device;
	uint32_t h_resource;
	uint64_t p_allocation_list;
	uint32_t allocation_count;
	uint32_t flags;
};

struct wddm_d3dkmt_submitcommand {
	uint64_t commands;
	uint32_t command_length;
	uint32_t flags;
	uint64_t present_history_token;
	uint32_t broadcast_context_count;
	uint32_t broadcast_context[64];
	uint32_t pad0;
	uint64_t p_private_driver_data;
	uint32_t private_driver_data_size;
	uint32_t num_primaries;
	uint32_t written_primaries[16];
	uint32_t num_history_buffers;
	uint32_t pad1;
	uint64_t history_buffer_array;
};

struct wddm_d3dkmt_submitcommand_hwq {
	uint32_t h_hw_queue;
	uint32_t pad0;
	uint64_t hw_queue_progress_fence_id;
	uint64_t command_buffer;
	uint32_t command_length;
	uint32_t private_driver_data_size;
	uint64_t p_private_driver_data;
	uint32_t num_primaries;
	uint32_t pad1;
	uint64_t written_primaries;
};

typedef int32_t(WINAPI *pfn_enum_adapters2_t)(struct wddm_d3dkmt_enumadapters2 *);
typedef int32_t(WINAPI *pfn_close_adapter_t)(const struct wddm_d3dkmt_closeadapter *);
typedef int32_t(WINAPI *pfn_query_adapter_info_t)(struct wddm_d3dkmt_queryadapterinfo *);
typedef int32_t(WINAPI *pfn_create_device_t)(struct wddm_d3dkmt_createdevice *);
typedef int32_t(WINAPI *pfn_destroy_device_t)(const struct wddm_d3dkmt_destroydevice *);
typedef int32_t(WINAPI *pfn_escape_t)(const struct wddm_d3dkmt_escape *);
typedef int32_t(WINAPI *pfn_destroy_handle_t)(const struct wddm_d3dkmt_handle_arg *);
typedef int32_t(WINAPI *pfn_create_ctx_virt_t)(struct wddm_d3dkmt_createcontextvirtual *);
typedef int32_t(WINAPI *pfn_create_hw_queue_t)(struct wddm_d3dkmt_createhwqueue *);
typedef int32_t(WINAPI *pfn_create_paging_q_t)(struct wddm_d3dkmt_createpagingqueue *);
typedef int32_t(WINAPI *pfn_create_sync2_t)(struct wddm_d3dkmt_createsync2 *);
typedef int32_t(WINAPI *pfn_signal_cpu_t)(const struct wddm_d3dkmt_signal_cpu *);
typedef int32_t(WINAPI *pfn_wait_cpu_t)(const struct wddm_d3dkmt_wait_cpu *);
typedef int32_t(WINAPI *pfn_sync_gpu_t)(const struct wddm_d3dkmt_sync_gpu *);
typedef int32_t(WINAPI *pfn_reserve_va_t)(struct wddm_d3dddi_reserve_gpu_va *);
typedef int32_t(WINAPI *pfn_map_va_t)(struct wddm_d3dddi_map_gpu_va *);
typedef int32_t(WINAPI *pfn_free_va_t)(const struct wddm_d3dkmt_free_gpu_va *);
typedef int32_t(WINAPI *pfn_create_alloc2_t)(struct wddm_d3dkmt_createallocation *);
typedef int32_t(WINAPI *pfn_destroy_alloc2_t)(const struct wddm_d3dkmt_destroyallocation2 *);
typedef int32_t(WINAPI *pfn_lock2_t)(struct wddm_d3dkmt_lock2 *);
typedef int32_t(WINAPI *pfn_unlock2_t)(const struct wddm_d3dkmt_unlock2 *);
typedef int32_t(WINAPI *pfn_make_resident_t)(struct wddm_d3dddi_makeresident *);
typedef int32_t(WINAPI *pfn_evict_t)(struct wddm_d3dkmt_evict *);
typedef int32_t(WINAPI *pfn_submit_cmd_t)(const struct wddm_d3dkmt_submitcommand *);
typedef int32_t(WINAPI *pfn_submit_hwq_t)(const struct wddm_d3dkmt_submitcommand_hwq *);

static HMODULE gdi_mod;
static pfn_enum_adapters2_t p_enum_adapters2;
static pfn_close_adapter_t p_close_adapter;
static pfn_query_adapter_info_t p_query_adapter_info;
static pfn_create_device_t p_create_device;
static pfn_destroy_device_t p_destroy_device;
static pfn_escape_t p_escape;
static pfn_create_ctx_virt_t p_create_context_virtual;
static pfn_destroy_handle_t p_destroy_context;
static pfn_create_hw_queue_t p_create_hw_queue;
static pfn_destroy_handle_t p_destroy_hw_queue;
static pfn_create_paging_q_t p_create_paging_queue;
static pfn_destroy_handle_t p_destroy_paging_queue;
static pfn_create_sync2_t p_create_sync2;
static pfn_destroy_handle_t p_destroy_sync;
static pfn_signal_cpu_t p_signal_cpu;
static pfn_wait_cpu_t p_wait_cpu;
static pfn_sync_gpu_t p_signal_gpu;
static pfn_sync_gpu_t p_wait_gpu;
static pfn_reserve_va_t p_reserve_gpu_va;
static pfn_map_va_t p_map_gpu_va;
static pfn_free_va_t p_free_gpu_va;
static pfn_create_alloc2_t p_create_alloc2;
static pfn_destroy_alloc2_t p_destroy_alloc2;
static pfn_lock2_t p_lock2;
static pfn_unlock2_t p_unlock2;
static pfn_make_resident_t p_make_resident;
static pfn_evict_t p_evict;
static pfn_submit_cmd_t p_submit_command;
static pfn_submit_hwq_t p_submit_hw_queue;

static int load_d3dkmt(void)
{
	if (p_enum_adapters2)
		return 1;
	gdi_mod = LoadLibraryA("gdi32.dll");
	if (!gdi_mod) {
		last_win32_err = GetLastError();
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return 0;
	}
	p_enum_adapters2 = (pfn_enum_adapters2_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTEnumAdapters2");
	p_close_adapter = (pfn_close_adapter_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTCloseAdapter");
	p_query_adapter_info = (pfn_query_adapter_info_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTQueryAdapterInfo");
	p_create_device = (pfn_create_device_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTCreateDevice");
	p_destroy_device = (pfn_destroy_device_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTDestroyDevice");
	p_escape = (pfn_escape_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTEscape");
	if (!p_enum_adapters2 || !p_close_adapter || !p_query_adapter_info || !p_create_device ||
	    !p_destroy_device || !p_escape) {
		last_win32_err = GetLastError();
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		p_enum_adapters2 = NULL;
		return 0;
	}
	p_create_context_virtual =
	    (pfn_create_ctx_virt_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTCreateContextVirtual");
	p_destroy_context = (pfn_destroy_handle_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTDestroyContext");
	p_create_hw_queue = (pfn_create_hw_queue_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTCreateHwQueue");
	p_destroy_hw_queue = (pfn_destroy_handle_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTDestroyHwQueue");
	p_create_paging_queue = (pfn_create_paging_q_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTCreatePagingQueue");
	p_destroy_paging_queue =
	    (pfn_destroy_handle_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTDestroyPagingQueue");
	p_create_sync2 =
	    (pfn_create_sync2_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTCreateSynchronizationObject2");
	p_destroy_sync =
	    (pfn_destroy_handle_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTDestroySynchronizationObject");
	p_signal_cpu =
	    (pfn_signal_cpu_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTSignalSynchronizationObjectFromCpu");
	p_wait_cpu =
	    (pfn_wait_cpu_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTWaitForSynchronizationObjectFromCpu");
	p_signal_gpu =
	    (pfn_sync_gpu_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTSignalSynchronizationObjectFromGpu");
	p_wait_gpu =
	    (pfn_sync_gpu_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTWaitForSynchronizationObjectFromGpu");
	p_reserve_gpu_va =
	    (pfn_reserve_va_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTReserveGpuVirtualAddress");
	p_map_gpu_va = (pfn_map_va_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTMapGpuVirtualAddress");
	p_free_gpu_va = (pfn_free_va_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTFreeGpuVirtualAddress");
	p_create_alloc2 = (pfn_create_alloc2_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTCreateAllocation2");
	p_destroy_alloc2 = (pfn_destroy_alloc2_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTDestroyAllocation2");
	p_lock2 = (pfn_lock2_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTLock2");
	p_unlock2 = (pfn_unlock2_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTUnlock2");
	p_make_resident = (pfn_make_resident_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTMakeResident");
	p_evict = (pfn_evict_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTEvict");
	p_submit_command = (pfn_submit_cmd_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTSubmitCommand");
	p_submit_hw_queue = (pfn_submit_hwq_t)(uintptr_t)GetProcAddress(gdi_mod, "D3DKMTSubmitCommandToHwQueue");
	return 1;
}

static void close_one_adapter(uint32_t h)
{
	struct wddm_d3dkmt_closeadapter c;
	if (h && p_close_adapter) {
		c.h_adapter = h;
		(void)p_close_adapter(&c);
	}
}

uint32_t CTIL_N(host_d3dkmt_open)(uint32_t vendor_id)
{
	struct wddm_d3dkmt_adapterinfo adapters[D3DKMT_MAX_ADAPTERS];
	struct wddm_d3dkmt_enumadapters2 req;
	const char *env = CTIL_N(setting)("D3DKMT_ADAPTER");
	long want_idx = -1;
	long seen = 0;
	uint32_t chosen = 0;
	uint32_t i;

	cached_luid_lo = 0;
	cached_luid_hi = 0;
	cached_vendor = 0;
	cached_device = 0;
	cached_subsys = 0;
	cached_rev = 0;
	cached_bustype = 0;

	if (!load_d3dkmt())
		return 0;
	if (env && *env) {
		char *end = NULL;
		want_idx = strtol(env, &end, 10);
		if (!end || *end != 0 || want_idx < 0) {
			last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
			return 0;
		}
	}

	memset(adapters, 0, sizeof adapters);
	memset(&req, 0, sizeof req);
	req.num_adapters = D3DKMT_MAX_ADAPTERS;
	req.p_adapters = adapters;
	last_nt_status = p_enum_adapters2(&req);
	if (last_nt_status != 0)
		return 0;
	if (req.num_adapters > D3DKMT_MAX_ADAPTERS)
		req.num_adapters = D3DKMT_MAX_ADAPTERS;

	for (i = 0; i < req.num_adapters; i++) {
		uint32_t h = adapters[i].h_adapter;
		struct wddm_d3dkmt_phys_device_ids ids;
		struct wddm_d3dkmt_queryadapterinfo q;
		int take = 0;
		if (!h)
			continue;
		memset(&ids, 0, sizeof ids);
		memset(&q, 0, sizeof q);
		q.h_adapter = h;
		q.type = 31u; /* KMTQAITYPE_PHYSICALADAPTERDEVICEIDS */
		q.p_private_driver_data = (uint64_t)(uintptr_t)&ids;
		q.private_driver_data_size = (uint32_t)sizeof ids;
		if (p_query_adapter_info(&q) == 0 && (vendor_id == 0u || ids.vendor_id == vendor_id)) {
			if (!chosen && (want_idx < 0 || seen == want_idx)) {
				chosen = h;
				cached_luid_lo = adapters[i].luid_low;
				cached_luid_hi = adapters[i].luid_high;
				cached_vendor = ids.vendor_id;
				cached_device = ids.device_id;
				cached_subsys = ids.sub_system_id;
				cached_rev = ids.revision_id;
				cached_bustype = ids.bus_type;
				take = 1;
			}
			seen++;
		}
		if (!take)
			close_one_adapter(h);
	}
	if (!chosen)
		last_nt_status = D3DKMT_STATUS_NO_SUCH_DEVICE;
	else
		last_nt_status = 0;
	return chosen;
}

void CTIL_N(host_d3dkmt_close)(uint32_t h_adapter)
{
	close_one_adapter(h_adapter);
}

int32_t CTIL_N(host_d3dkmt_query_adapter_info)(uint32_t h_adapter, uint32_t qai_type, uint32_t off, uint32_t size)
{
	struct wddm_d3dkmt_queryadapterinfo q;
	unsigned char *p = CTIL_N(d3dkmt_arg_at)(off, size);
	if (!load_d3dkmt())
		return last_nt_status;
	if (!h_adapter || !size) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&q, 0, sizeof q);
	q.h_adapter = h_adapter;
	q.type = qai_type;
	q.p_private_driver_data = (uint64_t)(uintptr_t)p;
	q.private_driver_data_size = size;
	last_nt_status = p_query_adapter_info(&q);
	return last_nt_status;
}

uint32_t CTIL_N(host_d3dkmt_create_device)(uint32_t h_adapter)
{
	struct wddm_d3dkmt_createdevice cd;
	if (!load_d3dkmt())
		return 0;
	if (!h_adapter) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return 0;
	}
	memset(&cd, 0, sizeof cd);
	cd.h_adapter = (uint64_t)h_adapter;
	last_nt_status = p_create_device(&cd);
	if (last_nt_status != 0)
		return 0;
	return cd.h_device;
}

int32_t CTIL_N(host_d3dkmt_destroy_device)(uint32_t h_device)
{
	struct wddm_d3dkmt_destroydevice dd;
	if (!load_d3dkmt())
		return last_nt_status;
	if (!h_device)
		return 0;
	dd.h_device = h_device;
	last_nt_status = p_destroy_device(&dd);
	return last_nt_status;
}

int32_t CTIL_N(host_d3dkmt_escape)(uint32_t h_adapter, uint32_t h_device, uint32_t h_context, uint32_t esc_type,
				     uint32_t flags, uint32_t off, uint32_t size)
{
	struct wddm_d3dkmt_escape esc;
	unsigned char *p = CTIL_N(d3dkmt_arg_at)(off, size);
	if (!load_d3dkmt())
		return last_nt_status;
	if (!h_adapter || !size) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&esc, 0, sizeof esc);
	esc.h_adapter = h_adapter;
	esc.h_device = h_device;
	esc.type = esc_type;
	esc.flags = flags;
	esc.p_private_driver_data = (uint64_t)(uintptr_t)p;
	esc.private_driver_data_size = size;
	esc.h_context = h_context;
	last_nt_status = p_escape(&esc);
	return last_nt_status;
}

static int32_t destroy_handle_op(pfn_destroy_handle_t pfn, uint32_t handle)
{
	struct wddm_d3dkmt_handle_arg arg;
	if (!load_d3dkmt() || !pfn) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!handle)
		return 0;
	arg.handle = handle;
	last_nt_status = pfn(&arg);
	return last_nt_status;
}

static int32_t sync_gpu_op(pfn_sync_gpu_t pfn, uint32_t h_context, uint32_t h_sync, uint64_t fence_val)
{
	struct wddm_d3dkmt_sync_gpu sg;
	if (!load_d3dkmt() || !pfn) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_context || !h_sync) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&sg, 0, sizeof sg);
	sg.h_context = h_context;
	sg.object_count = 1u;
	sg.object_handle_array = (uint64_t)(uintptr_t)&h_sync;
	sg.monitored_fence_value_array = (uint64_t)(uintptr_t)&fence_val;
	last_nt_status = pfn(&sg);
	return last_nt_status;
}

uint32_t CTIL_N(host_d3dkmt_create_context_virtual_hint)(uint32_t h_device, uint32_t node_ordinal,
							 uint32_t engine_affinity, uint32_t flags,
							 uint32_t client_hint, uint32_t pdd_off, uint32_t pdd_size)
{
	struct wddm_d3dkmt_createcontextvirtual ccv;
	unsigned char *pdd = pdd_size ? CTIL_N(d3dkmt_arg_at)(pdd_off, pdd_size) : NULL;
	if (!load_d3dkmt() || !p_create_context_virtual) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return 0;
	}
	if (!h_device) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return 0;
	}
	memset(&ccv, 0, sizeof ccv);
	ccv.h_device = h_device;
	ccv.node_ordinal = node_ordinal;
	ccv.engine_affinity = engine_affinity;
	ccv.flags = flags;
	ccv.client_hint = client_hint;
	ccv.p_private_driver_data = (uint64_t)(uintptr_t)pdd;
	ccv.private_driver_data_size = pdd_size;
	last_nt_status = p_create_context_virtual(&ccv);
	return last_nt_status == 0 ? ccv.h_context : 0;
}

uint32_t CTIL_N(host_d3dkmt_create_context_virtual)(uint32_t h_device, uint32_t node_ordinal, uint32_t engine_affinity,
						    uint32_t flags, uint32_t pdd_off, uint32_t pdd_size)
{
	return CTIL_N(host_d3dkmt_create_context_virtual_hint)(h_device, node_ordinal, engine_affinity, flags, 0u,
							       pdd_off, pdd_size);
}

int32_t CTIL_N(host_d3dkmt_destroy_context)(uint32_t h_context)
{
	return destroy_handle_op(p_destroy_context, h_context);
}

int32_t CTIL_N(host_d3dkmt_create_hw_queue)(uint32_t h_hw_context, uint32_t flags, uint32_t pdd_off, uint32_t pdd_size,
					      uint32_t out_off)
{
	struct wddm_d3dkmt_createhwqueue hq;
	unsigned char *pdd = pdd_size ? CTIL_N(d3dkmt_arg_at)(pdd_off, pdd_size) : NULL;
	unsigned char *out = CTIL_N(d3dkmt_arg_at)(out_off, (uint32_t)sizeof hq);
	if (!load_d3dkmt() || !p_create_hw_queue) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_hw_context) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&hq, 0, sizeof hq);
	hq.h_hw_context = h_hw_context;
	hq.flags = flags;
	hq.private_driver_data_size = pdd_size;
	hq.p_private_driver_data = (uint64_t)(uintptr_t)pdd;
	last_nt_status = p_create_hw_queue(&hq);
	memcpy(out, &hq, sizeof hq);
	return last_nt_status;
}

int32_t CTIL_N(host_d3dkmt_destroy_hw_queue)(uint32_t h_hw_queue)
{
	return destroy_handle_op(p_destroy_hw_queue, h_hw_queue);
}

int32_t CTIL_N(host_d3dkmt_create_paging_queue)(uint32_t h_device, uint32_t priority, uint32_t phys_idx,
						uint32_t out_off)
{
	struct wddm_d3dkmt_createpagingqueue pq;
	unsigned char *out = CTIL_N(d3dkmt_arg_at)(out_off, (uint32_t)sizeof pq);
	if (!load_d3dkmt() || !p_create_paging_queue) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_device) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&pq, 0, sizeof pq);
	pq.h_device = h_device;
	pq.priority = priority;
	pq.physical_adapter_index = phys_idx;
	last_nt_status = p_create_paging_queue(&pq);
	memcpy(out, &pq, sizeof pq);
	return last_nt_status;
}

int32_t CTIL_N(host_d3dkmt_destroy_paging_queue)(uint32_t h_paging_queue)
{
	return destroy_handle_op(p_destroy_paging_queue, h_paging_queue);
}

int32_t CTIL_N(host_d3dkmt_create_monitored_fence)(uint32_t h_device, uint64_t initial_val, uint32_t engine_affinity,
						   uint32_t flags, uint32_t out_off)
{
	struct wddm_d3dkmt_createsync2 cs;
	unsigned char *out = CTIL_N(d3dkmt_arg_at)(out_off, (uint32_t)sizeof cs);
	if (!load_d3dkmt() || !p_create_sync2) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_device) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&cs, 0, sizeof cs);
	cs.h_device = h_device;
	cs.info_type = 5u; /* D3DDDI_MONITORED_FENCE */
	cs.info_flags = flags;
	cs.initial_fence_value = initial_val;
	cs.engine_affinity = engine_affinity;
	last_nt_status = p_create_sync2(&cs);
	memcpy(out, &cs, sizeof cs);
	return last_nt_status;
}

int32_t CTIL_N(host_d3dkmt_destroy_sync_object)(uint32_t h_sync)
{
	return destroy_handle_op(p_destroy_sync, h_sync);
}

int32_t CTIL_N(host_d3dkmt_signal_from_cpu)(uint32_t h_device, uint32_t h_sync, uint64_t fence_val, uint32_t flags)
{
	struct wddm_d3dkmt_signal_cpu sc;
	if (!load_d3dkmt() || !p_signal_cpu) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_device || !h_sync) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&sc, 0, sizeof sc);
	sc.h_device = h_device;
	sc.object_count = 1u;
	sc.object_handle_array = (uint64_t)(uintptr_t)&h_sync;
	sc.fence_value_array = (uint64_t)(uintptr_t)&fence_val;
	sc.flags = flags;
	last_nt_status = p_signal_cpu(&sc);
	return last_nt_status;
}

int32_t CTIL_N(host_d3dkmt_wait_from_cpu_timeout)(uint32_t h_device, uint32_t h_sync, uint64_t fence_val,
						    uint32_t flags, uint32_t timeout_ms)
{
	struct wddm_d3dkmt_wait_cpu wc;
	HANDLE ev = NULL;
	if (!load_d3dkmt() || !p_wait_cpu) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_device || !h_sync) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&wc, 0, sizeof wc);
	wc.h_device = h_device;
	wc.object_count = 1u;
	wc.object_handle_array = (uint64_t)(uintptr_t)&h_sync;
	wc.fence_value_array = (uint64_t)(uintptr_t)&fence_val;
	wc.flags = flags;
	if (timeout_ms != 0xFFFFFFFFu) {
		ev = CreateEventA(NULL, FALSE, FALSE, NULL);
		if (!ev) {
			last_win32_err = GetLastError();
			last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
			return last_nt_status;
		}
		wc.h_async_event = (uint64_t)(uintptr_t)ev;
	}
	last_nt_status = p_wait_cpu(&wc);
	if (ev) {
		if (last_nt_status == 0) {
			DWORD wr = WaitForSingleObject(ev, timeout_ms);
			if (wr == WAIT_TIMEOUT) {
				last_nt_status = (int32_t)0x00000102;
			} else if (wr != WAIT_OBJECT_0) {
				last_win32_err = GetLastError();
				last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
			}
		}
		CloseHandle(ev);
	}
	return last_nt_status;
}

int32_t CTIL_N(host_d3dkmt_wait_from_cpu)(uint32_t h_device, uint32_t h_sync, uint64_t fence_val, uint32_t flags)
{
	return CTIL_N(host_d3dkmt_wait_from_cpu_timeout)(h_device, h_sync, fence_val, flags, 0xFFFFFFFFu);
}

int32_t CTIL_N(host_d3dkmt_signal_from_gpu)(uint32_t h_context, uint32_t h_sync, uint64_t fence_val)
{
	return sync_gpu_op(p_signal_gpu, h_context, h_sync, fence_val);
}

int32_t CTIL_N(host_d3dkmt_wait_from_gpu)(uint32_t h_context, uint32_t h_sync, uint64_t fence_val)
{
	return sync_gpu_op(p_wait_gpu, h_context, h_sync, fence_val);
}

int32_t CTIL_N(host_d3dkmt_reserve_gpu_va)(uint32_t h_paging_or_adapter, uint64_t base_va, uint64_t min_va,
					     uint64_t max_va, uint64_t size, uint32_t out_off)
{
	struct wddm_d3dddi_reserve_gpu_va rva;
	unsigned char *out = CTIL_N(d3dkmt_arg_at)(out_off, (uint32_t)sizeof rva);
	if (!load_d3dkmt() || !p_reserve_gpu_va) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_paging_or_adapter || !size) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&rva, 0, sizeof rva);
	rva.h_paging_or_adapter = h_paging_or_adapter;
	rva.base_address = base_va;
	rva.minimum_address = min_va;
	rva.maximum_address = max_va;
	rva.size = size;
	last_nt_status = p_reserve_gpu_va(&rva);
	memcpy(out, &rva, sizeof rva);
	return last_nt_status;
}

int32_t CTIL_N(host_d3dkmt_map_gpu_va)(uint32_t h_paging_queue, uint32_t h_alloc, uint64_t offset_pages,
					 uint64_t size_pages, uint64_t protection, uint32_t out_off)
{
	struct wddm_d3dddi_map_gpu_va mva;
	unsigned char *out = CTIL_N(d3dkmt_arg_at)(out_off, (uint32_t)sizeof mva);
	if (!load_d3dkmt() || !p_map_gpu_va) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_paging_queue || !h_alloc || !size_pages) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&mva, 0, sizeof mva);
	mva.h_paging_queue = h_paging_queue;
	mva.h_allocation = h_alloc;
	mva.offset_in_pages = offset_pages;
	mva.size_in_pages = size_pages;
	mva.protection = protection;
	last_nt_status = p_map_gpu_va(&mva);
	memcpy(out, &mva, sizeof mva);
	return last_nt_status;
}

int32_t CTIL_N(host_d3dkmt_free_gpu_va)(uint32_t h_adapter, uint64_t base_va, uint64_t size)
{
	struct wddm_d3dkmt_free_gpu_va fva;
	if (!load_d3dkmt() || !p_free_gpu_va) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_adapter || !base_va || !size) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&fva, 0, sizeof fva);
	fva.h_adapter = h_adapter;
	fva.base_address = base_va;
	fva.size = size;
	last_nt_status = p_free_gpu_va(&fva);
	return last_nt_status;
}

uint32_t CTIL_N(host_d3dkmt_create_alloc_sysmem)(uint32_t h_device, uint64_t size_bytes, uint32_t out_cpu_va_off)
{
	struct wddm_d3dkmt_createstdalloc stdalloc;
	struct wddm_d3dddi_allocationinfo2 ai;
	struct wddm_d3dkmt_createallocation ca;
	void *mem;
	uint64_t cpu_va;
	unsigned char *out = CTIL_N(d3dkmt_arg_at)(out_cpu_va_off, 8u);
	if (!load_d3dkmt() || !p_create_alloc2) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return 0;
	}
	if (!h_device || !size_bytes) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return 0;
	}
	mem = VirtualAlloc(NULL, (SIZE_T)size_bytes, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
	if (!mem) {
		last_win32_err = GetLastError();
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return 0;
	}
	memset(&stdalloc, 0, sizeof stdalloc);
	memset(&ai, 0, sizeof ai);
	memset(&ca, 0, sizeof ca);
	stdalloc.type = 1u; /* D3DKMT_STANDARDALLOCATIONTYPE_EXISTINGHEAP */
	stdalloc.existing_heap_size = size_bytes;
	ai.p_system_mem = (uint64_t)(uintptr_t)mem;
	ca.h_device = h_device;
	ca.p_standard_allocation = (uint64_t)(uintptr_t)&stdalloc;
	ca.num_allocations = 1u;
	ca.p_allocation_info2 = (uint64_t)(uintptr_t)&ai;
	ca.flags = 0x00010020u; /* StandardAllocation (0x00010000) | ExistingSysMem (0x00000020) */
	last_nt_status = p_create_alloc2(&ca);
	if (last_nt_status != 0 || !ai.h_allocation) {
		VirtualFree(mem, 0, MEM_RELEASE);
		return 0;
	}
	cpu_va = (uint64_t)(uintptr_t)mem;
	memcpy(out, &cpu_va, 8);
	return ai.h_allocation;
}

uint32_t CTIL_N(host_d3dkmt_create_alloc2_pdd)(uint32_t h_device, uint32_t flags, uint32_t pdd_off, uint32_t pdd_size)
{
	struct wddm_d3dddi_allocationinfo2 ai;
	struct wddm_d3dkmt_createallocation ca;
	unsigned char *pdd = pdd_size ? CTIL_N(d3dkmt_arg_at)(pdd_off, pdd_size) : NULL;
	if (!load_d3dkmt() || !p_create_alloc2) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return 0;
	}
	if (!h_device) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return 0;
	}
	memset(&ai, 0, sizeof ai);
	memset(&ca, 0, sizeof ca);
	ai.p_private_driver_data = (uint64_t)(uintptr_t)pdd;
	ai.private_driver_data_size = pdd_size;
	ca.h_device = h_device;
	ca.num_allocations = 1u;
	ca.p_allocation_info2 = (uint64_t)(uintptr_t)&ai;
	ca.flags = flags;
	last_nt_status = p_create_alloc2(&ca);
	return last_nt_status == 0 ? ai.h_allocation : 0;
}

int32_t CTIL_N(host_d3dkmt_lock2)(uint32_t h_device, uint32_t h_alloc, uint32_t flags, uint32_t out_cpu_va_off)
{
	struct wddm_d3dkmt_lock2 lk;
	unsigned char *out = CTIL_N(d3dkmt_arg_at)(out_cpu_va_off, 8u);
	if (!load_d3dkmt() || !p_lock2) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_device || !h_alloc) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&lk, 0, sizeof lk);
	lk.h_device = h_device;
	lk.h_allocation = h_alloc;
	lk.flags = flags;
	last_nt_status = p_lock2(&lk);
	memcpy(out, &lk.p_data, 8);
	return last_nt_status;
}

int32_t CTIL_N(host_d3dkmt_unlock2)(uint32_t h_device, uint32_t h_alloc)
{
	struct wddm_d3dkmt_unlock2 ul;
	if (!load_d3dkmt() || !p_unlock2) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_device || !h_alloc) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	ul.h_device = h_device;
	ul.h_allocation = h_alloc;
	last_nt_status = p_unlock2(&ul);
	return last_nt_status;
}

int32_t CTIL_N(host_d3dkmt_make_resident)(uint32_t h_paging_queue, uint32_t allocs_off, uint32_t count,
					    uint32_t flags, uint32_t out_off)
{
	struct wddm_d3dddi_makeresident mr;
	unsigned char *list = count ? CTIL_N(d3dkmt_arg_at)(allocs_off, count * 4u) : NULL;
	unsigned char *out = CTIL_N(d3dkmt_arg_at)(out_off, (uint32_t)sizeof mr);
	if (!load_d3dkmt() || !p_make_resident) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_paging_queue || !count) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&mr, 0, sizeof mr);
	mr.h_paging_queue = h_paging_queue;
	mr.num_allocations = count;
	mr.allocation_list = (uint64_t)(uintptr_t)list;
	mr.flags = flags;
	last_nt_status = p_make_resident(&mr);
	memcpy(out, &mr, sizeof mr);
	return last_nt_status;
}

int32_t CTIL_N(host_d3dkmt_evict)(uint32_t h_device, uint32_t allocs_off, uint32_t count, uint32_t flags)
{
	struct wddm_d3dkmt_evict ev;
	unsigned char *list = count ? CTIL_N(d3dkmt_arg_at)(allocs_off, count * 4u) : NULL;
	if (!load_d3dkmt() || !p_evict) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_device || !count) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&ev, 0, sizeof ev);
	ev.h_device = h_device;
	ev.num_allocations = count;
	ev.allocation_list = (uint64_t)(uintptr_t)list;
	ev.flags = flags;
	last_nt_status = p_evict(&ev);
	return last_nt_status;
}

int32_t CTIL_N(host_d3dkmt_destroy_alloc_sysmem)(uint32_t h_device, uint32_t h_alloc, uint64_t cpu_va)
{
	struct wddm_d3dkmt_destroyallocation2 da;
	int32_t st = 0;
	if (!load_d3dkmt() || !p_destroy_alloc2) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (h_device && h_alloc) {
		memset(&da, 0, sizeof da);
		da.h_device = h_device;
		da.p_allocation_list = (uint64_t)(uintptr_t)&h_alloc;
		da.allocation_count = 1u;
		st = p_destroy_alloc2(&da);
		last_nt_status = st;
	}
	if (cpu_va)
		VirtualFree((void *)(uintptr_t)cpu_va, 0, MEM_RELEASE);
	return st;
}

uint64_t CTIL_N(host_d3dkmt_read_u64)(uint64_t cpu_va)
{
	if (!cpu_va)
		return 0;
	return *(volatile const uint64_t *)(uintptr_t)cpu_va;
}

uint32_t CTIL_N(host_d3dkmt_read_u32)(uint64_t cpu_va)
{
	if (!cpu_va)
		return 0;
	return *(volatile const uint32_t *)(uintptr_t)cpu_va;
}

void CTIL_N(host_d3dkmt_write_u32)(uint64_t cpu_va, uint32_t val)
{
	if (cpu_va)
		*(volatile uint32_t *)(uintptr_t)cpu_va = val;
}

void CTIL_N(host_d3dkmt_read_mem)(uint32_t arg_off, uint64_t src_cpu_va, uint32_t bytes)
{
	unsigned char *dst = CTIL_N(d3dkmt_arg_at)(arg_off, bytes);
	if (src_cpu_va && bytes)
		memcpy(dst, (const void *)(uintptr_t)src_cpu_va, bytes);
}

void CTIL_N(host_d3dkmt_write_mem)(uint64_t dst_cpu_va, uint32_t arg_off, uint32_t bytes)
{
	unsigned char *src = CTIL_N(d3dkmt_arg_at)(arg_off, bytes);
	if (dst_cpu_va && bytes)
		memcpy((void *)(uintptr_t)dst_cpu_va, src, bytes);
}

uint32_t CTIL_N(host_d3dkmt_current_pid)(void) { return (uint32_t)GetCurrentProcessId(); }

int32_t CTIL_N(host_d3dkmt_submit_command)(uint64_t commands_va, uint32_t command_len, uint32_t flags,
					     uint32_t h_context, uint32_t pdd_off, uint32_t pdd_size)
{
	struct wddm_d3dkmt_submitcommand sub;
	unsigned char *pdd = pdd_size ? CTIL_N(d3dkmt_arg_at)(pdd_off, pdd_size) : NULL;
	if (!load_d3dkmt() || !p_submit_command) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_context) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&sub, 0, sizeof sub);
	sub.commands = commands_va;
	sub.command_length = command_len;
	sub.flags = flags;
	sub.broadcast_context_count = 1u;
	sub.broadcast_context[0] = h_context;
	sub.p_private_driver_data = (uint64_t)(uintptr_t)pdd;
	sub.private_driver_data_size = pdd_size;
	last_nt_status = p_submit_command(&sub);
	return last_nt_status;
}

int32_t CTIL_N(host_d3dkmt_submit_command_to_hw_queue)(uint32_t h_hw_queue, uint64_t fence_id, uint64_t cmd_va,
						       uint32_t cmd_len, uint32_t pdd_off, uint32_t pdd_size)
{
	struct wddm_d3dkmt_submitcommand_hwq sub;
	unsigned char *pdd = pdd_size ? CTIL_N(d3dkmt_arg_at)(pdd_off, pdd_size) : NULL;
	if (!load_d3dkmt() || !p_submit_hw_queue) {
		last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
		return last_nt_status;
	}
	if (!h_hw_queue) {
		last_nt_status = D3DKMT_STATUS_INVALID_PARAM;
		return last_nt_status;
	}
	memset(&sub, 0, sizeof sub);
	sub.h_hw_queue = h_hw_queue;
	sub.hw_queue_progress_fence_id = fence_id;
	sub.command_buffer = cmd_va;
	sub.command_length = cmd_len;
	sub.private_driver_data_size = pdd_size;
	sub.p_private_driver_data = (uint64_t)(uintptr_t)pdd;
	last_nt_status = p_submit_hw_queue(&sub);
	return last_nt_status;
}

uint64_t CTIL_N(host_d3dkmt_now_ns)(void)
{
	static LARGE_INTEGER freq;
	LARGE_INTEGER ctr;
	uint64_t q, f;
	if (!freq.QuadPart)
		QueryPerformanceFrequency(&freq);
	if (!freq.QuadPart || !QueryPerformanceCounter(&ctr))
		return 0;
	q = (uint64_t)ctr.QuadPart;
	f = (uint64_t)freq.QuadPart;
	return (q / f) * 1000000000ULL + ((q % f) * 1000000000ULL) / f;
}
#else
/* non-Windows hosts: no WDDM / D3DKMT driver */
uint32_t CTIL_N(host_d3dkmt_open)(uint32_t vendor_id)
{
	(void)vendor_id;
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return 0;
}
void CTIL_N(host_d3dkmt_close)(uint32_t h_adapter) { (void)h_adapter; }
int32_t CTIL_N(host_d3dkmt_query_adapter_info)(uint32_t h_adapter, uint32_t qai_type, uint32_t off, uint32_t size)
{
	(void)h_adapter;
	(void)qai_type;
	(void)CTIL_N(d3dkmt_arg_at)(off, size);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
uint32_t CTIL_N(host_d3dkmt_create_device)(uint32_t h_adapter)
{
	(void)h_adapter;
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return 0;
}
int32_t CTIL_N(host_d3dkmt_destroy_device)(uint32_t h_device)
{
	(void)h_device;
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_escape)(uint32_t h_adapter, uint32_t h_device, uint32_t h_context, uint32_t esc_type,
				     uint32_t flags, uint32_t off, uint32_t size)
{
	(void)h_adapter;
	(void)h_device;
	(void)h_context;
	(void)esc_type;
	(void)flags;
	(void)CTIL_N(d3dkmt_arg_at)(off, size);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}

uint32_t CTIL_N(host_d3dkmt_create_context_virtual_hint)(uint32_t h_device, uint32_t node_ordinal,
							 uint32_t engine_affinity, uint32_t flags,
							 uint32_t client_hint, uint32_t pdd_off, uint32_t pdd_size)
{
	(void)h_device;
	(void)node_ordinal;
	(void)engine_affinity;
	(void)flags;
	(void)client_hint;
	if (pdd_size)
		(void)CTIL_N(d3dkmt_arg_at)(pdd_off, pdd_size);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return 0;
}
uint32_t CTIL_N(host_d3dkmt_create_context_virtual)(uint32_t h_device, uint32_t node_ordinal, uint32_t engine_affinity,
						    uint32_t flags, uint32_t pdd_off, uint32_t pdd_size)
{
	return CTIL_N(host_d3dkmt_create_context_virtual_hint)(h_device, node_ordinal, engine_affinity, flags, 0u,
							       pdd_off, pdd_size);
}
int32_t CTIL_N(host_d3dkmt_destroy_context)(uint32_t h_context)
{
	(void)h_context;
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_create_hw_queue)(uint32_t h_hw_context, uint32_t flags, uint32_t pdd_off, uint32_t pdd_size,
					      uint32_t out_off)
{
	(void)h_hw_context;
	(void)flags;
	if (pdd_size)
		(void)CTIL_N(d3dkmt_arg_at)(pdd_off, pdd_size);
	(void)CTIL_N(d3dkmt_arg_at)(out_off, 48u);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_destroy_hw_queue)(uint32_t h_hw_queue)
{
	(void)h_hw_queue;
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_create_paging_queue)(uint32_t h_device, uint32_t priority, uint32_t phys_idx,
						uint32_t out_off)
{
	(void)h_device;
	(void)priority;
	(void)phys_idx;
	(void)CTIL_N(d3dkmt_arg_at)(out_off, 32u);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_destroy_paging_queue)(uint32_t h_paging_queue)
{
	(void)h_paging_queue;
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_create_monitored_fence)(uint32_t h_device, uint64_t initial_val, uint32_t engine_affinity,
						   uint32_t flags, uint32_t out_off)
{
	(void)h_device;
	(void)initial_val;
	(void)engine_affinity;
	(void)flags;
	(void)CTIL_N(d3dkmt_arg_at)(out_off, 96u);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_destroy_sync_object)(uint32_t h_sync)
{
	(void)h_sync;
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_signal_from_cpu)(uint32_t h_device, uint32_t h_sync, uint64_t fence_val, uint32_t flags)
{
	(void)h_device;
	(void)h_sync;
	(void)fence_val;
	(void)flags;
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_wait_from_cpu_timeout)(uint32_t h_device, uint32_t h_sync, uint64_t fence_val,
						    uint32_t flags, uint32_t timeout_ms)
{
	(void)h_device;
	(void)h_sync;
	(void)fence_val;
	(void)flags;
	(void)timeout_ms;
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_wait_from_cpu)(uint32_t h_device, uint32_t h_sync, uint64_t fence_val, uint32_t flags)
{
	return CTIL_N(host_d3dkmt_wait_from_cpu_timeout)(h_device, h_sync, fence_val, flags, 0xFFFFFFFFu);
}
int32_t CTIL_N(host_d3dkmt_signal_from_gpu)(uint32_t h_context, uint32_t h_sync, uint64_t fence_val)
{
	(void)h_context;
	(void)h_sync;
	(void)fence_val;
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_wait_from_gpu)(uint32_t h_context, uint32_t h_sync, uint64_t fence_val)
{
	(void)h_context;
	(void)h_sync;
	(void)fence_val;
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_reserve_gpu_va)(uint32_t h_paging_or_adapter, uint64_t base_va, uint64_t min_va,
					     uint64_t max_va, uint64_t size, uint32_t out_off)
{
	(void)h_paging_or_adapter;
	(void)base_va;
	(void)min_va;
	(void)max_va;
	(void)size;
	(void)CTIL_N(d3dkmt_arg_at)(out_off, 72u);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_map_gpu_va)(uint32_t h_paging_queue, uint32_t h_alloc, uint64_t offset_pages,
					 uint64_t size_pages, uint64_t protection, uint32_t out_off)
{
	(void)h_paging_queue;
	(void)h_alloc;
	(void)offset_pages;
	(void)size_pages;
	(void)protection;
	(void)CTIL_N(d3dkmt_arg_at)(out_off, 104u);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_free_gpu_va)(uint32_t h_adapter, uint64_t base_va, uint64_t size)
{
	(void)h_adapter;
	(void)base_va;
	(void)size;
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
uint32_t CTIL_N(host_d3dkmt_create_alloc_sysmem)(uint32_t h_device, uint64_t size_bytes, uint32_t out_cpu_va_off)
{
	(void)h_device;
	(void)size_bytes;
	(void)CTIL_N(d3dkmt_arg_at)(out_cpu_va_off, 8u);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return 0;
}
uint32_t CTIL_N(host_d3dkmt_create_alloc2_pdd)(uint32_t h_device, uint32_t flags, uint32_t pdd_off, uint32_t pdd_size)
{
	(void)h_device;
	(void)flags;
	if (pdd_size)
		(void)CTIL_N(d3dkmt_arg_at)(pdd_off, pdd_size);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return 0;
}
int32_t CTIL_N(host_d3dkmt_destroy_alloc_sysmem)(uint32_t h_device, uint32_t h_alloc, uint64_t cpu_va)
{
	(void)h_device;
	(void)h_alloc;
	(void)cpu_va;
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_lock2)(uint32_t h_device, uint32_t h_alloc, uint32_t flags, uint32_t out_cpu_va_off)
{
	(void)h_device;
	(void)h_alloc;
	(void)flags;
	(void)CTIL_N(d3dkmt_arg_at)(out_cpu_va_off, 8u);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_unlock2)(uint32_t h_device, uint32_t h_alloc)
{
	(void)h_device;
	(void)h_alloc;
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_make_resident)(uint32_t h_paging_queue, uint32_t allocs_off, uint32_t count,
					    uint32_t flags, uint32_t out_off)
{
	(void)h_paging_queue;
	(void)flags;
	if (count)
		(void)CTIL_N(d3dkmt_arg_at)(allocs_off, count * 4u);
	(void)CTIL_N(d3dkmt_arg_at)(out_off, 48u);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_evict)(uint32_t h_device, uint32_t allocs_off, uint32_t count, uint32_t flags)
{
	(void)h_device;
	(void)flags;
	if (count)
		(void)CTIL_N(d3dkmt_arg_at)(allocs_off, count * 4u);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
uint64_t CTIL_N(host_d3dkmt_read_u64)(uint64_t cpu_va)
{
	(void)cpu_va;
	return 0;
}
uint32_t CTIL_N(host_d3dkmt_read_u32)(uint64_t cpu_va)
{
	(void)cpu_va;
	return 0;
}
void CTIL_N(host_d3dkmt_write_u32)(uint64_t cpu_va, uint32_t val)
{
	(void)cpu_va;
	(void)val;
}
void CTIL_N(host_d3dkmt_read_mem)(uint32_t arg_off, uint64_t src_cpu_va, uint32_t bytes)
{
	(void)src_cpu_va;
	(void)CTIL_N(d3dkmt_arg_at)(arg_off, bytes);
}
void CTIL_N(host_d3dkmt_write_mem)(uint64_t dst_cpu_va, uint32_t arg_off, uint32_t bytes)
{
	(void)dst_cpu_va;
	(void)CTIL_N(d3dkmt_arg_at)(arg_off, bytes);
}
uint32_t CTIL_N(host_d3dkmt_current_pid)(void) { return 0; }
int32_t CTIL_N(host_d3dkmt_submit_command)(uint64_t commands_va, uint32_t command_len, uint32_t flags,
					     uint32_t h_context, uint32_t pdd_off, uint32_t pdd_size)
{
	(void)commands_va;
	(void)command_len;
	(void)flags;
	(void)h_context;
	if (pdd_size)
		(void)CTIL_N(d3dkmt_arg_at)(pdd_off, pdd_size);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
int32_t CTIL_N(host_d3dkmt_submit_command_to_hw_queue)(uint32_t h_hw_queue, uint64_t fence_id, uint64_t cmd_va,
						       uint32_t cmd_len, uint32_t pdd_off, uint32_t pdd_size)
{
	(void)h_hw_queue;
	(void)fence_id;
	(void)cmd_va;
	(void)cmd_len;
	if (pdd_size)
		(void)CTIL_N(d3dkmt_arg_at)(pdd_off, pdd_size);
	last_nt_status = D3DKMT_STATUS_NOT_SUPPORTED;
	return last_nt_status;
}
uint64_t CTIL_N(host_d3dkmt_now_ns)(void) { return 0; }
#endif
