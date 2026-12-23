/* amdgpu_wddm.inc - Windows D3DKMT (amdgpu-wddm / bc250kmd) transport shim for amdgpu.c.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Implements the same host_amdgpu_* C ABI as the Linux amdgpu DRM path so src/isa/rdna/
 * and src/present/am*.lisp run unmodified across both OSes. Loads gdi32.dll D3DKMT* thunks
 * dynamically (no WDK headers or import libs required).
 *
 * Protocol constants, blob layouts, and create_alloc_pdata checksum follow the open-source
 * D-Ogi/amdgpu-wddm (bc250kmd) user-mode contract (BC25/BC2A/BC2C/BC2S). When running on
 * stock vendor drivers that do not answer the BC25 capability blob on KMTQAITYPE_UMDRIVERPRIVATE,
 * host_amdgpu_open() returns -ENOSYS cleanly without touching undocumented private blobs.
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>

/* ---- minimal D3DKMT ABI definitions (x64 Windows WDDM 2.x, no WDK headers) ---- */

typedef LONG WDDM_NTSTATUS;
typedef UINT WDDM_HANDLE;
#define WDDM_NT_SUCCESS(s) ((WDDM_NTSTATUS)(s) >= 0)

#define WDDM_KMTQAITYPE_UMDRIVERPRIVATE 0u
#define WDDM_KMTQAITYPE_PHYSICALADAPTERDEVICEIDS 31u

#define WDDM_SYNCOBJ_TYPE_MONITORED_FENCE 5u

#define WDDM_MAX_ADAPTERS 32u
#define WDDM_MAX_BOS 512u
#define WDDM_MAX_CTXS 64u
#define WDDM_MAX_BO_LISTS 64u
#define WDDM_MAX_SYNCOBJS 128u
#define WDDM_MAX_IBS 16u

/* bc250kmd private data magics and sizes ("BC2A", "BC2C", "BC2S", "BC25" LE) */
#define WDDM_ALLOC_MAGIC 0x41324342u
#define WDDM_CONTEXT_MAGIC 0x43324342u
#define WDDM_SUBMIT_MAGIC 0x53324342u
#define WDDM_CAPS_MAGIC 0x35324342u

#define WDDM_ALLOC_VERSION 2u
#define WDDM_CONTEXT_VERSION 3u
#define WDDM_SUBMIT_VERSION 1u

#define WDDM_CTX_COMPUTE 0x4u
#define WDDM_IP_GFX 0u
#define WDDM_HEAP_GTT 0x2u
#define WDDM_HEAP_VRAM 0x4u

#define WDDM_CAPS_BYTES 1472u
#define WDDM_CAPS_OFF_MAGIC 0u
#define WDDM_CAPS_OFF_VERSION 4u
#define WDDM_CAPS_OFF_DEVICE 16u
#define WDDM_CAPS_OFF_VA_OFFSET (WDDM_CAPS_OFF_DEVICE + 144u)
#define WDDM_CAPS_OFF_VA_MAX (WDDM_CAPS_OFF_DEVICE + 152u)
#define WDDM_CAPS_OFF_MEMORY 464u
#define WDDM_CAPS_OFF_HW_IP 560u
#define WDDM_CAPS_OFF_DRM_MAJOR 1272u
#define WDDM_CAPS_OFF_DRM_MINOR 1276u
#define WDDM_CAPS_OFF_DRM_PATCH 1280u

#define WDDM_SUBMIT_PREFIX_BYTES 40u
#define WDDM_VA_WINDOW_START 0x0000004000000000ull
#define WDDM_ALLOC_PRIORITY_NORMAL 0x78000000u

/* Linux DRM / amdgpu ioctl numbers matching src/isa/rdna/kmd.lisp (LP64) */
#define WDDM_IOC_VERSION 0xc0406400ull
#define WDDM_IOC_GEM_CLOSE 0x40086409ull
#define WDDM_IOC_SYNCOBJ_CREATE 0xc00864bfull
#define WDDM_IOC_SYNCOBJ_DESTROY 0xc00864c0ull
#define WDDM_IOC_SYNCOBJ_WAIT 0xc02064c3ull
#define WDDM_IOC_GEM_CREATE 0xc0206440ull
#define WDDM_IOC_GEM_MMAP 0xc0086441ull
#define WDDM_IOC_CTX 0xc0106442ull
#define WDDM_IOC_BO_LIST 0xc0186443ull
#define WDDM_IOC_CS 0xc0186444ull
#define WDDM_IOC_INFO 0x40206445ull
#define WDDM_IOC_GEM_VA 0x40386448ull
#define WDDM_IOC_WAIT_CS 0xc0186449ull

#define WDDM_AMDGPU_INFO_HW_IP_INFO 0x02u
#define WDDM_AMDGPU_INFO_TIMESTAMP 0x05u
#define WDDM_AMDGPU_INFO_DEV_INFO 0x16u
#define WDDM_AMDGPU_INFO_MEMORY 0x19u

#define WDDM_CTX_OP_ALLOC 1u
#define WDDM_CTX_OP_FREE 2u
#define WDDM_BO_LIST_OP_CREATE 0u
#define WDDM_BO_LIST_OP_DESTROY 1u
#define WDDM_VA_OP_MAP 1u
#define WDDM_VA_OP_UNMAP 2u
#define WDDM_VA_OP_REPLACE 4u
#define WDDM_CS_CHUNK_ID_IB 0x01u

/* D3DKMT structs */
typedef struct {
    WDDM_HANDLE hAdapter;
    LUID AdapterLuid;
    ULONG NumOfSources;
    BOOL bPresentMoveRegionsPreferred;
} wddm_adapter_info_t;

typedef struct {
    ULONG NumAdapters;
    wddm_adapter_info_t *pAdapters;
} wddm_enum_adapters2_t;

typedef struct {
    WDDM_HANDLE hAdapter;
    UINT Type;
    VOID *pPrivateDriverData;
    UINT PrivateDriverDataSize;
} wddm_query_adapter_info_t;

typedef struct {
    WDDM_HANDLE hAdapter;
} wddm_close_adapter_t;

typedef struct {
    union {
        WDDM_HANDLE hAdapter;
        VOID *pAdapter;
    };
    UINT Flags;
    WDDM_HANDLE hDevice;
    VOID *pCommandBuffer;
    UINT CommandBufferSize;
    VOID *pAllocationList;
    UINT AllocationListSize;
    VOID *pPatchLocationList;
    UINT PatchLocationListSize;
} wddm_create_device_t;

typedef struct {
    WDDM_HANDLE hDevice;
} wddm_destroy_device_t;

typedef struct {
    WDDM_HANDLE hDevice;
    UINT Priority;
    WDDM_HANDLE hPagingQueue;
    WDDM_HANDLE hSyncObject;
    VOID *FenceValueCPUVirtualAddress;
    UINT PhysicalAdapterIndex;
} wddm_create_paging_queue_t;

typedef struct {
    WDDM_HANDLE hPagingQueue;
} wddm_destroy_paging_queue_t;

typedef struct {
    WDDM_HANDLE hDevice;
    UINT _pad0;
    UINT Type;
    UINT Flags;
    UINT64 InitialFenceValue;
    VOID *FenceValueCPUVirtualAddress;
    UINT64 FenceValueGPUVirtualAddress;
    UINT EngineAffinity;
    UINT _pad1;
    UINT64 Reserved[6];
    WDDM_HANDLE hSyncObject;
    UINT _pad2;
} wddm_create_syncobj2_t;

typedef struct {
    WDDM_HANDLE hSyncObject;
} wddm_destroy_syncobj_t;

typedef struct {
    WDDM_HANDLE hDevice;
    UINT ObjectCount;
    const WDDM_HANDLE *ObjectHandleArray;
    const UINT64 *FenceValueArray;
    HANDLE hAsyncEvent;
    UINT Flags;
} wddm_wait_syncobj_cpu_t;

typedef struct {
    WDDM_HANDLE hDevice;
    UINT NodeOrdinal;
    UINT EngineAffinity;
    UINT Flags;
    VOID *pPrivateDriverData;
    UINT PrivateDriverDataSize;
    UINT ClientHint;
    WDDM_HANDLE hContext;
} wddm_create_ctx_virtual_t;

typedef struct {
    WDDM_HANDLE hContext;
} wddm_destroy_ctx_t;

typedef struct {
    WDDM_HANDLE hAllocation;
    UINT _pad0;
    const VOID *pSystemMem;
    VOID *pPrivateDriverData;
    UINT PrivateDriverDataSize;
    UINT VidPnSourceId;
    UINT Flags;
    UINT _pad1;
    UINT64 GpuVirtualAddress;
    UINT64 Priority;
    ULONG_PTR Reserved[5];
} wddm_alloc_info2_t;

typedef struct {
    WDDM_HANDLE hDevice;
    WDDM_HANDLE hResource;
    WDDM_HANDLE hGlobalShare;
    UINT _pad0;
    const VOID *pPrivateRuntimeData;
    UINT PrivateRuntimeDataSize;
    UINT _pad1;
    const VOID *pPrivateDriverData;
    UINT PrivateDriverDataSize;
    UINT NumAllocations;
    wddm_alloc_info2_t *pAllocationInfo2;
    UINT Flags;
    UINT _pad2;
    HANDLE hKMResource;
} wddm_create_alloc2_t;

typedef struct {
    WDDM_HANDLE hDevice;
    WDDM_HANDLE hResource;
    const WDDM_HANDLE *phAllocationList;
    UINT AllocationCount;
    UINT Flags;
} wddm_destroy_alloc2_t;

typedef struct {
    WDDM_HANDLE hDevice;
    WDDM_HANDLE hAllocation;
    UINT Flags;
    UINT _pad0;
    VOID *pData;
} wddm_lock2_t;

typedef struct {
    WDDM_HANDLE hDevice;
    WDDM_HANDLE hAllocation;
} wddm_unlock2_t;

typedef struct {
    WDDM_HANDLE hPagingQueue;
    UINT _pad0;
    UINT64 BaseAddress;
    UINT64 MinimumAddress;
    UINT64 MaximumAddress;
    WDDM_HANDLE hAllocation;
    UINT _pad1;
    UINT64 OffsetInPages;
    UINT64 SizeInPages;
    UINT64 Protection;
    UINT64 DriverProtection;
    UINT Reserved0;
    UINT _pad2;
    UINT64 Reserved1;
    UINT64 VirtualAddress;
    UINT64 PagingFenceValue;
} wddm_map_gpu_va_t;

typedef struct {
    WDDM_HANDLE hAdapter;
    UINT _pad0;
    UINT64 BaseAddress;
    UINT64 Size;
} wddm_free_gpu_va_t;

typedef struct {
    WDDM_HANDLE hPagingQueue;
    UINT NumAllocations;
    const WDDM_HANDLE *AllocationList;
    const UINT *PriorityList;
    UINT Flags;
    UINT _pad0;
    UINT64 PagingFenceValue;
    UINT64 NumBytesToTrim;
} wddm_make_resident_t;

typedef struct {
    UINT64 Commands;
    UINT CommandLength;
    UINT Flags;
    UINT BroadcastContextCount;
    WDDM_HANDLE BroadcastContext[64];
    VOID *pPrivateDriverData;
    UINT PrivateDriverDataSize;
    UINT NumPrimaries;
    WDDM_HANDLE WrittenPrimaries[16];
    UINT NumHistoryBuffers;
    UINT _pad0;
    WDDM_HANDLE *HistoryBufferArray;
    UINT64 PresentHistoryToken;
    UINT64 Reserved;
} wddm_submit_command_t;

/* bc250kmd private data blobs */
typedef struct {
    uint32_t magic, version, size, flags;
    uint64_t alloc_size;
    uint64_t phys_alignment;
    uint32_t preferred_heap;
    uint32_t reserved0;
    uint64_t gem_flags;
    uint64_t requested_va;
    uint64_t va_size;
    uint64_t va_flags;
    uint64_t va_offset;
    uint32_t metadata_size;
    uint32_t metadata[16];
    uint32_t reserved[11];
} wddm_alloc_blob_t;

typedef struct {
    uint32_t adapter_id;
    uint32_t _dw1;
    uint32_t flags;
    uint32_t checksum;
    uint32_t reserved[11];
    uint32_t pdata_size;
} wddm_create_alloc_pdata_t;

typedef struct {
    uint32_t magic, version, size, flags;
    uint32_t ip_type, ip_instance, ring, priority, stable_pstate;
    uint32_t reserved[7];
    uint32_t node_ordinal;
    uint32_t reserved_v2[3];
} wddm_context_blob_t;

typedef struct {
    uint64_t va_start;
    uint32_t ib_bytes;
    uint32_t ip_type;
    uint32_t ip_instance;
    uint32_t ring;
    uint32_t ib_flags;
    uint32_t reserved;
} wddm_ib_blob_t;

typedef struct {
    uint32_t magic, version, size, flags;
    uint32_t ip_type;
    uint32_t num_ibs;
    uint64_t fence_va;
    uint64_t fence_value;
    wddm_ib_blob_t ib[WDDM_MAX_IBS];
    uint32_t reserved[6];
} wddm_submit_blob_t;

_Static_assert(sizeof(wddm_alloc_blob_t) == 192u, "wddm_alloc_blob_t size");
_Static_assert(sizeof(wddm_context_blob_t) == 80u, "wddm_context_blob_t size");
_Static_assert(sizeof(wddm_submit_blob_t) == 576u, "wddm_submit_blob_t size");

/* Dynamic gdi32.dll D3DKMT entrypoints */
typedef WDDM_NTSTATUS (WINAPI *pfn_enum_adapters2_t)(wddm_enum_adapters2_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_query_adapter_info_t)(wddm_query_adapter_info_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_close_adapter_t)(wddm_close_adapter_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_create_device_t)(wddm_create_device_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_destroy_device_t)(wddm_destroy_device_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_create_paging_queue_t)(wddm_create_paging_queue_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_destroy_paging_queue_t)(wddm_destroy_paging_queue_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_create_syncobj2_t)(wddm_create_syncobj2_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_destroy_syncobj_t)(wddm_destroy_syncobj_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_wait_syncobj_cpu_t)(wddm_wait_syncobj_cpu_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_create_ctx_virtual_t)(wddm_create_ctx_virtual_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_destroy_ctx_t)(wddm_destroy_ctx_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_create_alloc2_t)(wddm_create_alloc2_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_destroy_alloc2_t)(wddm_destroy_alloc2_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_lock2_t)(wddm_lock2_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_unlock2_t)(wddm_unlock2_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_map_gpu_va_t)(wddm_map_gpu_va_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_free_gpu_va_t)(wddm_free_gpu_va_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_make_resident_t)(wddm_make_resident_t *);
typedef WDDM_NTSTATUS (WINAPI *pfn_submit_command_t)(wddm_submit_command_t *);

static struct {
    int loaded;
    int open;
    HMODULE gdi32;
    pfn_enum_adapters2_t enum_adapters2;
    pfn_query_adapter_info_t query_adapter_info;
    pfn_close_adapter_t close_adapter;
    pfn_create_device_t create_device;
    pfn_destroy_device_t destroy_device;
    pfn_create_paging_queue_t create_paging_queue;
    pfn_destroy_paging_queue_t destroy_paging_queue;
    pfn_create_syncobj2_t create_syncobj2;
    pfn_destroy_syncobj_t destroy_syncobj;
    pfn_wait_syncobj_cpu_t wait_syncobj_cpu;
    pfn_create_ctx_virtual_t create_ctx_virtual;
    pfn_destroy_ctx_t destroy_ctx;
    pfn_create_alloc2_t create_alloc2;
    pfn_destroy_alloc2_t destroy_alloc2;
    pfn_lock2_t lock2;
    pfn_unlock2_t unlock2;
    pfn_map_gpu_va_t map_gpu_va;
    pfn_free_gpu_va_t free_gpu_va;
    pfn_make_resident_t make_resident;
    pfn_submit_command_t submit_command;

    WDDM_HANDLE adapter;
    WDDM_HANDLE device;
    WDDM_HANDLE paging_queue;
    WDDM_HANDLE paging_fence;
    WDDM_HANDLE fence_sync;
    volatile uint64_t *fence_cpu;
    uint64_t fence_gpu_va;
    uint64_t fence_next;

    uint8_t caps[WDDM_CAPS_BYTES];
    uint64_t va_min;
    uint64_t va_max;
    uint64_t va_cursor;

    struct {
        int used;
        WDDM_HANDLE h_alloc;
        uint64_t size;
        uint64_t gpu_va;
        void *cpu_ptr;
    } bos[WDDM_MAX_BOS];

    struct {
        int used;
        WDDM_HANDLE h_ctx;
    } ctxs[WDDM_MAX_CTXS];

    struct {
        int used;
    } bo_lists[WDDM_MAX_BO_LISTS];

    struct {
        int used;
        uint64_t fence_value;
    } syncobjs[WDDM_MAX_SYNCOBJS];

    WDDM_HANDLE map_alloc[AMDGPU_MAPS];
} wddm;

static uint32_t wddm_pdata_checksum(const uint32_t *data, uint32_t dword_count)
{
    uint32_t acc[8] = { 0, 0, 0, 0, 0, 0, 0, 0 };
    for (uint32_t i = 0; i < dword_count; i++)
        acc[i % 8u] += i ^ data[i];
    return acc[0] + acc[1] + acc[2] + acc[3] + acc[4] + acc[5] + acc[6] + acc[7];
}

static uint32_t wddm_u32(const uint8_t *p, uint32_t off)
{
    uint32_t v;
    memcpy(&v, p + off, 4);
    return v;
}

static uint64_t wddm_u64(const uint8_t *p, uint32_t off)
{
    uint64_t v;
    memcpy(&v, p + off, 8);
    return v;
}

static int wddm_load(void)
{
    if (wddm.loaded)
        return wddm.gdi32 != NULL && wddm.enum_adapters2 != NULL;
    wddm.loaded = 1;
    wddm.gdi32 = LoadLibraryA("gdi32.dll");
    if (!wddm.gdi32)
        return 0;
#define WDDM_SYM(field, name) \
    do { \
        FARPROC p = GetProcAddress(wddm.gdi32, name); \
        memcpy(&wddm.field, &p, sizeof(p)); \
    } while (0)
    WDDM_SYM(enum_adapters2, "D3DKMTEnumAdapters2");
    WDDM_SYM(query_adapter_info, "D3DKMTQueryAdapterInfo");
    WDDM_SYM(close_adapter, "D3DKMTCloseAdapter");
    WDDM_SYM(create_device, "D3DKMTCreateDevice");
    WDDM_SYM(destroy_device, "D3DKMTDestroyDevice");
    WDDM_SYM(create_paging_queue, "D3DKMTCreatePagingQueue");
    WDDM_SYM(destroy_paging_queue, "D3DKMTDestroyPagingQueue");
    WDDM_SYM(create_syncobj2, "D3DKMTCreateSynchronizationObject2");
    WDDM_SYM(destroy_syncobj, "D3DKMTDestroySynchronizationObject");
    WDDM_SYM(wait_syncobj_cpu, "D3DKMTWaitForSynchronizationObjectFromCpu");
    WDDM_SYM(create_ctx_virtual, "D3DKMTCreateContextVirtual");
    WDDM_SYM(destroy_ctx, "D3DKMTDestroyContext");
    WDDM_SYM(create_alloc2, "D3DKMTCreateAllocation2");
    WDDM_SYM(destroy_alloc2, "D3DKMTDestroyAllocation2");
    WDDM_SYM(lock2, "D3DKMTLock2");
    WDDM_SYM(unlock2, "D3DKMTUnlock2");
    WDDM_SYM(map_gpu_va, "D3DKMTMapGpuVirtualAddress");
    WDDM_SYM(free_gpu_va, "D3DKMTFreeGpuVirtualAddress");
    WDDM_SYM(make_resident, "D3DKMTMakeResident");
    WDDM_SYM(submit_command, "D3DKMTSubmitCommand");
#undef WDDM_SYM
    return wddm.enum_adapters2 && wddm.query_adapter_info && wddm.close_adapter &&
           wddm.create_device && wddm.destroy_device && wddm.create_paging_queue &&
           wddm.destroy_paging_queue && wddm.create_syncobj2 && wddm.destroy_syncobj &&
           wddm.wait_syncobj_cpu && wddm.create_ctx_virtual && wddm.destroy_ctx &&
           wddm.create_alloc2 && wddm.destroy_alloc2 && wddm.lock2 && wddm.unlock2 &&
           wddm.map_gpu_va && wddm.free_gpu_va && wddm.make_resident && wddm.submit_command;
}

static int wddm_wait_fence(WDDM_HANDLE sync_obj, uint64_t val)
{
    wddm_wait_syncobj_cpu_t w;
    if (val == 0)
        return 0;
    memset(&w, 0, sizeof(w));
    w.hDevice = wddm.device;
    w.ObjectCount = 1u;
    w.ObjectHandleArray = &sync_obj;
    w.FenceValueArray = &val;
    return WDDM_NT_SUCCESS(wddm.wait_syncobj_cpu(&w)) ? 0 : -EIO;
}

static void wddm_close_adapter(WDDM_HANDLE h)
{
    if (h) {
        wddm_close_adapter_t ca;
        ca.hAdapter = h;
        (void)wddm.close_adapter(&ca);
    }
}

static void wddm_teardown(void)
{
    for (uint32_t i = 0; i < AMDGPU_MAPS; i++) {
        if (__atomic_load_n(&maps[i].p, __ATOMIC_RELAXED)) {
            CTIL_N(host_amdgpu_unmap)(i + 1u);
        }
    }
    for (uint32_t i = 0; i < WDDM_MAX_BOS; i++) {
        if (wddm.bos[i].used) {
            if (wddm.bos[i].cpu_ptr) {
                wddm_unlock2_t ul;
                ul.hDevice = wddm.device;
                ul.hAllocation = wddm.bos[i].h_alloc;
                (void)wddm.unlock2(&ul);
            }
            if (wddm.bos[i].gpu_va) {
                wddm_free_gpu_va_t fv;
                memset(&fv, 0, sizeof(fv));
                fv.hAdapter = wddm.adapter;
                fv.BaseAddress = wddm.bos[i].gpu_va;
                fv.Size = wddm.bos[i].size;
                (void)wddm.free_gpu_va(&fv);
            }
            wddm_destroy_alloc2_t da;
            memset(&da, 0, sizeof(da));
            da.hDevice = wddm.device;
            da.phAllocationList = &wddm.bos[i].h_alloc;
            da.AllocationCount = 1u;
            (void)wddm.destroy_alloc2(&da);
            wddm.bos[i].used = 0;
        }
    }
    for (uint32_t i = 0; i < WDDM_MAX_CTXS; i++) {
        if (wddm.ctxs[i].used) {
            wddm_destroy_ctx_t dc;
            dc.hContext = wddm.ctxs[i].h_ctx;
            (void)wddm.destroy_ctx(&dc);
            wddm.ctxs[i].used = 0;
        }
    }
    if (wddm.fence_sync) {
        wddm_destroy_syncobj_t ds;
        ds.hSyncObject = wddm.fence_sync;
        (void)wddm.destroy_syncobj(&ds);
        wddm.fence_sync = 0;
    }
    if (wddm.paging_queue) {
        wddm_destroy_paging_queue_t dpq;
        dpq.hPagingQueue = wddm.paging_queue;
        (void)wddm.destroy_paging_queue(&dpq);
        wddm.paging_queue = 0;
        wddm.paging_fence = 0;
    }
    if (wddm.device) {
        wddm_destroy_device_t dd;
        dd.hDevice = wddm.device;
        (void)wddm.destroy_device(&dd);
        wddm.device = 0;
    }
    wddm_close_adapter(wddm.adapter);
    wddm.adapter = 0;
    wddm.open = 0;
}

static int wddm_find_amd_bc25_adapter(void)
{
    wddm_adapter_info_t list[WDDM_MAX_ADAPTERS];
    wddm_enum_adapters2_t en;
    memset(list, 0, sizeof(list));
    memset(&en, 0, sizeof(en));
    en.NumAdapters = WDDM_MAX_ADAPTERS;
    en.pAdapters = list;
    if (!WDDM_NT_SUCCESS(wddm.enum_adapters2(&en)) || en.NumAdapters == 0)
        return -ENODEV;

    for (ULONG i = 0; i < en.NumAdapters; i++) {
        uint32_t ids[8] = { 0 };
        wddm_query_adapter_info_t q;
        memset(&q, 0, sizeof(q));
        q.hAdapter = list[i].hAdapter;
        q.Type = WDDM_KMTQAITYPE_PHYSICALADAPTERDEVICEIDS;
        q.pPrivateDriverData = ids;
        q.PrivateDriverDataSize = 28u;
        if (!wddm.adapter && WDDM_NT_SUCCESS(wddm.query_adapter_info(&q)) && ids[1] == 0x1002u) {
            memset(wddm.caps, 0, sizeof(wddm.caps));
            q.Type = WDDM_KMTQAITYPE_UMDRIVERPRIVATE;
            q.pPrivateDriverData = wddm.caps;
            q.PrivateDriverDataSize = WDDM_CAPS_BYTES;
            if (WDDM_NT_SUCCESS(wddm.query_adapter_info(&q)) &&
                wddm_u32(wddm.caps, WDDM_CAPS_OFF_MAGIC) == WDDM_CAPS_MAGIC &&
                wddm_u32(wddm.caps, WDDM_CAPS_OFF_VERSION) >= 3u) {
                wddm.adapter = list[i].hAdapter;
                continue;
            }
        }
        wddm_close_adapter(list[i].hAdapter);
    }
    return wddm.adapter ? 0 : -ENOSYS;
}

int32_t CTIL_N(host_amdgpu_open)(const char *path, int32_t n)
{
    (void)path;
    (void)n;
    if (wddm.open)
        return 3;
    if (!wddm_load()) {
        last_errno = ENOSYS;
        return -ENOSYS;
    }
    int rc = wddm_find_amd_bc25_adapter();
    if (rc < 0) {
        last_errno = -rc;
        return rc;
    }
    wddm_create_device_t cd;
    memset(&cd, 0, sizeof(cd));
    cd.hAdapter = wddm.adapter;
    if (!WDDM_NT_SUCCESS(wddm.create_device(&cd)) || !cd.hDevice) {
        wddm_teardown();
        last_errno = EIO;
        return -EIO;
    }
    wddm.device = cd.hDevice;

    wddm_create_paging_queue_t pq;
    memset(&pq, 0, sizeof(pq));
    pq.hDevice = wddm.device;
    if (!WDDM_NT_SUCCESS(wddm.create_paging_queue(&pq)) || !pq.hPagingQueue) {
        wddm_teardown();
        last_errno = EIO;
        return -EIO;
    }
    wddm.paging_queue = pq.hPagingQueue;
    wddm.paging_fence = pq.hSyncObject;

    wddm_create_syncobj2_t so;
    memset(&so, 0, sizeof(so));
    so.hDevice = wddm.device;
    so.Type = WDDM_SYNCOBJ_TYPE_MONITORED_FENCE;
    so.EngineAffinity = 1u;
    if (!WDDM_NT_SUCCESS(wddm.create_syncobj2(&so)) || !so.hSyncObject) {
        wddm_teardown();
        last_errno = EIO;
        return -EIO;
    }
    wddm.fence_sync = so.hSyncObject;
    wddm.fence_cpu = (volatile uint64_t *)so.FenceValueCPUVirtualAddress;
    wddm.fence_gpu_va = so.FenceValueGPUVirtualAddress;
    wddm.fence_next = 1u;

    wddm.va_min = wddm_u64(wddm.caps, WDDM_CAPS_OFF_VA_OFFSET);
    wddm.va_max = wddm_u64(wddm.caps, WDDM_CAPS_OFF_VA_MAX);
    wddm.va_cursor = WDDM_VA_WINDOW_START;
    if (wddm.va_cursor < wddm.va_min)
        wddm.va_cursor = wddm.va_min;
    wddm.open = 1;
    return 3;
}

/* the adapter's place on the bus is not asked for yet: none is found by it */
int32_t CTIL_N(host_amdgpu_open_place)(uint32_t place)
{
    (void)place;
    last_errno = ENODEV;
    return -ENODEV;
}

int32_t CTIL_N(host_amdgpu_open_env)(void)
{
    const char *p = CTIL_N(setting)("AMDGPU_DEVICE");
    if (!p || !*p) {
        last_errno = ENOENT;
        return -ENOENT;
    }
    return CTIL_N(host_amdgpu_open)(p, -1);
}

void CTIL_N(host_amdgpu_close)(int32_t fd)
{
    (void)fd;
    if (wddm.open)
        wddm_teardown();
}

static uint64_t wddm_alloc_va(uint64_t size, uint64_t align)
{
    uint64_t a = align < 4096u ? 4096u : align;
    uint64_t va = (wddm.va_cursor + a - 1u) & ~(a - 1u);
    if (va < wddm.va_min || va > wddm.va_max || size > wddm.va_max - va)
        return 0;
    wddm.va_cursor = va + ((size + 4095u) & ~4095ull);
    return va;
}

static int wddm_ioc_info(void)
{
    uint64_t ret_ptr = CTIL_N(host_amdgpu_arg_get64)(0);
    uint32_t ret_sz = CTIL_N(host_amdgpu_arg_get32)(8);
    uint32_t query = CTIL_N(host_amdgpu_arg_get32)(12);
    uint32_t arg0 = CTIL_N(host_amdgpu_arg_get32)(16);
    void *dst = (void *)(uintptr_t)ret_ptr;
    if (!dst || ret_sz == 0)
        return -EINVAL;
    switch (query) {
    case WDDM_AMDGPU_INFO_DEV_INFO: {
        uint32_t n = ret_sz < 448u ? ret_sz : 448u;
        memcpy(dst, wddm.caps + WDDM_CAPS_OFF_DEVICE, n);
        return 0;
    }
    case WDDM_AMDGPU_INFO_MEMORY: {
        uint32_t n = ret_sz < 96u ? ret_sz : 96u;
        memcpy(dst, wddm.caps + WDDM_CAPS_OFF_MEMORY, n);
        return 0;
    }
    case WDDM_AMDGPU_INFO_HW_IP_INFO: {
        uint32_t n = ret_sz < 36u ? ret_sz : 36u;
        (void)arg0;
        memcpy(dst, wddm.caps + WDDM_CAPS_OFF_HW_IP, n);
        return 0;
    }
    case WDDM_AMDGPU_INFO_TIMESTAMP: {
        uint64_t ts = CTIL_N(host_amdgpu_now_ns)();
        uint32_t n = ret_sz < 8u ? ret_sz : 8u;
        memcpy(dst, &ts, n);
        return 0;
    }
    default:
        return -EINVAL;
    }
}

static int wddm_ioc_gem_create(void)
{
    uint64_t size = (CTIL_N(host_amdgpu_arg_get64)(0) + 4095u) & ~4095ull;
    uint64_t align = CTIL_N(host_amdgpu_arg_get64)(8);
    uint64_t domains = CTIL_N(host_amdgpu_arg_get64)(16);
    uint64_t flags = CTIL_N(host_amdgpu_arg_get64)(24);
    uint32_t slot = WDDM_MAX_BOS;
    for (uint32_t i = 0; i < WDDM_MAX_BOS; i++)
        if (!wddm.bos[i].used) { slot = i; break; }
    if (slot == WDDM_MAX_BOS || size == 0)
        return -ENOMEM;

    wddm_alloc_blob_t blob;
    memset(&blob, 0, sizeof(blob));
    blob.magic = WDDM_ALLOC_MAGIC;
    blob.version = WDDM_ALLOC_VERSION;
    blob.size = sizeof(blob);
    blob.alloc_size = size;
    blob.phys_alignment = align < 4096u ? 4096u : align;
    blob.preferred_heap = (domains & 0x4u) ? WDDM_HEAP_VRAM : WDDM_HEAP_GTT;
    blob.va_size = size;
    blob.gem_flags = flags;

    wddm_create_alloc_pdata_t pdata;
    memset(&pdata, 0, sizeof(pdata));
    pdata.flags = 0x80u;
    pdata.pdata_size = sizeof(blob);
    pdata.checksum = wddm_pdata_checksum((const uint32_t *)&pdata, sizeof(pdata) / 4u);

    wddm_alloc_info2_t info;
    memset(&info, 0, sizeof(info));
    info.pPrivateDriverData = &blob;
    info.PrivateDriverDataSize = sizeof(blob);
    info.VidPnSourceId = 0xFFFFFFFFu;
    info.Priority = WDDM_ALLOC_PRIORITY_NORMAL;

    wddm_create_alloc2_t ca;
    memset(&ca, 0, sizeof(ca));
    ca.hDevice = wddm.device;
    ca.pPrivateDriverData = &pdata;
    ca.PrivateDriverDataSize = sizeof(pdata);
    ca.NumAllocations = 1u;
    ca.pAllocationInfo2 = &info;
    ca.Flags = 0x1u | 0x2u; /* CreateResource | NonSecure */
    if (!WDDM_NT_SUCCESS(wddm.create_alloc2(&ca)) || !info.hAllocation)
        return -ENOMEM;

    wddm_make_resident_t mr;
    memset(&mr, 0, sizeof(mr));
    mr.hPagingQueue = wddm.paging_queue;
    mr.NumAllocations = 1u;
    mr.AllocationList = &info.hAllocation;
    if (!WDDM_NT_SUCCESS(wddm.make_resident(&mr))) {
        wddm_destroy_alloc2_t da;
        memset(&da, 0, sizeof(da));
        da.hDevice = wddm.device;
        da.phAllocationList = &info.hAllocation;
        da.AllocationCount = 1u;
        (void)wddm.destroy_alloc2(&da);
        return -ENOMEM;
    }
    if (mr.PagingFenceValue)
        (void)wddm_wait_fence(wddm.paging_fence, mr.PagingFenceValue);

    wddm.bos[slot].used = 1;
    wddm.bos[slot].h_alloc = info.hAllocation;
    wddm.bos[slot].size = size;
    wddm.bos[slot].gpu_va = 0;
    wddm.bos[slot].cpu_ptr = NULL;
    CTIL_N(host_amdgpu_arg_set32)(0, slot + 1u);
    CTIL_N(host_amdgpu_arg_set32)(4, 0u);
    return 0;
}

static int wddm_ioc_gem_close(void)
{
    uint32_t h = CTIL_N(host_amdgpu_arg_get32)(0);
    if (h < 1u || h > WDDM_MAX_BOS || !wddm.bos[h - 1u].used)
        return -EINVAL;
    uint32_t i = h - 1u;
    if (wddm.bos[i].cpu_ptr) {
        wddm_unlock2_t ul;
        ul.hDevice = wddm.device;
        ul.hAllocation = wddm.bos[i].h_alloc;
        (void)wddm.unlock2(&ul);
    }
    if (wddm.bos[i].gpu_va) {
        wddm_free_gpu_va_t fv;
        memset(&fv, 0, sizeof(fv));
        fv.hAdapter = wddm.adapter;
        fv.BaseAddress = wddm.bos[i].gpu_va;
        fv.Size = wddm.bos[i].size;
        (void)wddm.free_gpu_va(&fv);
    }
    wddm_destroy_alloc2_t da;
    memset(&da, 0, sizeof(da));
    da.hDevice = wddm.device;
    da.phAllocationList = &wddm.bos[i].h_alloc;
    da.AllocationCount = 1u;
    (void)wddm.destroy_alloc2(&da);
    wddm.bos[i].used = 0;
    return 0;
}

static int wddm_ioc_gem_va(void)
{
    uint32_t h = CTIL_N(host_amdgpu_arg_get32)(0);
    uint32_t op = CTIL_N(host_amdgpu_arg_get32)(8);
    uint64_t va = CTIL_N(host_amdgpu_arg_get64)(16);
    uint64_t bo_off = CTIL_N(host_amdgpu_arg_get64)(24);
    uint64_t map_sz = CTIL_N(host_amdgpu_arg_get64)(32);
    if (h < 1u || h > WDDM_MAX_BOS || !wddm.bos[h - 1u].used)
        return -EINVAL;
    uint32_t i = h - 1u;
    if (op == WDDM_VA_OP_UNMAP) {
        if (wddm.bos[i].gpu_va) {
            wddm_free_gpu_va_t fv;
            memset(&fv, 0, sizeof(fv));
            fv.hAdapter = wddm.adapter;
            fv.BaseAddress = va ? va : wddm.bos[i].gpu_va;
            fv.Size = map_sz ? map_sz : wddm.bos[i].size;
            (void)wddm.free_gpu_va(&fv);
            wddm.bos[i].gpu_va = 0;
        }
        return 0;
    }
    if (op == WDDM_VA_OP_MAP || op == WDDM_VA_OP_REPLACE) {
        if (!va)
            va = wddm_alloc_va(map_sz ? map_sz : wddm.bos[i].size, 4096u);
        wddm_map_gpu_va_t mv;
        memset(&mv, 0, sizeof(mv));
        mv.hPagingQueue = wddm.paging_queue;
        mv.BaseAddress = va;
        mv.hAllocation = wddm.bos[i].h_alloc;
        mv.OffsetInPages = bo_off >> 12;
        mv.SizeInPages = (map_sz ? map_sz : wddm.bos[i].size) >> 12;
        mv.Protection = 0x1u | 0x2u; /* Write | Execute */
        if (!WDDM_NT_SUCCESS(wddm.map_gpu_va(&mv)))
            return -EIO;
        if (mv.PagingFenceValue)
            (void)wddm_wait_fence(wddm.paging_fence, mv.PagingFenceValue);
        wddm.bos[i].gpu_va = mv.VirtualAddress ? mv.VirtualAddress : va;
        return 0;
    }
    return -EINVAL;
}

static int wddm_ioc_ctx(void)
{
    uint32_t op = CTIL_N(host_amdgpu_arg_get32)(0);
    uint32_t ctx_id = CTIL_N(host_amdgpu_arg_get32)(8);
    if (op == WDDM_CTX_OP_ALLOC) {
        uint32_t slot = WDDM_MAX_CTXS;
        for (uint32_t i = 0; i < WDDM_MAX_CTXS; i++)
            if (!wddm.ctxs[i].used) { slot = i; break; }
        if (slot == WDDM_MAX_CTXS)
            return -ENOSPC;
        wddm_context_blob_t blob;
        memset(&blob, 0, sizeof(blob));
        blob.magic = WDDM_CONTEXT_MAGIC;
        blob.version = WDDM_CONTEXT_VERSION;
        blob.size = sizeof(blob);
        blob.flags = WDDM_CTX_COMPUTE;
        blob.ip_type = WDDM_IP_GFX;
        blob.node_ordinal = 0u;
        wddm_create_ctx_virtual_t cc;
        memset(&cc, 0, sizeof(cc));
        cc.hDevice = wddm.device;
        cc.NodeOrdinal = 0u;
        cc.EngineAffinity = 1u;
        cc.pPrivateDriverData = &blob;
        cc.PrivateDriverDataSize = sizeof(blob);
        if (!WDDM_NT_SUCCESS(wddm.create_ctx_virtual(&cc)) || !cc.hContext)
            return -EIO;
        wddm.ctxs[slot].used = 1;
        wddm.ctxs[slot].h_ctx = cc.hContext;
        CTIL_N(host_amdgpu_arg_set32)(0, slot + 1u);
        CTIL_N(host_amdgpu_arg_set32)(4, 0u);
        return 0;
    }
    if (op == WDDM_CTX_OP_FREE) {
        if (ctx_id < 1u || ctx_id > WDDM_MAX_CTXS || !wddm.ctxs[ctx_id - 1u].used)
            return -EINVAL;
        wddm_destroy_ctx_t dc;
        dc.hContext = wddm.ctxs[ctx_id - 1u].h_ctx;
        (void)wddm.destroy_ctx(&dc);
        wddm.ctxs[ctx_id - 1u].used = 0;
        return 0;
    }
    return -EINVAL;
}

static int wddm_ioc_cs(void)
{
    uint32_t ctx_id = CTIL_N(host_amdgpu_arg_get32)(0);
    uint32_t num_chunks = CTIL_N(host_amdgpu_arg_get32)(8);
    uint64_t chunks_ptr = CTIL_N(host_amdgpu_arg_get64)(16);
    if (ctx_id < 1u || ctx_id > WDDM_MAX_CTXS || !wddm.ctxs[ctx_id - 1u].used)
        return -EINVAL;
    const uint64_t *chunk_ptrs = (const uint64_t *)(uintptr_t)chunks_ptr;
    wddm_submit_blob_t blob;
    memset(&blob, 0, sizeof(blob));
    blob.magic = WDDM_SUBMIT_MAGIC;
    blob.version = WDDM_SUBMIT_VERSION;
    blob.ip_type = WDDM_IP_GFX;
    for (uint32_t i = 0; i < num_chunks && blob.num_ibs < WDDM_MAX_IBS; i++) {
        const uint8_t *ch = (const uint8_t *)(uintptr_t)chunk_ptrs[i];
        uint32_t ch_id = wddm_u32(ch, 0);
        if (ch_id != WDDM_CS_CHUNK_ID_IB)
            continue;
        const uint8_t *ib = (const uint8_t *)(uintptr_t)wddm_u64(ch, 8);
        blob.ib[blob.num_ibs].va_start = wddm_u64(ib, 8);
        blob.ib[blob.num_ibs].ib_bytes = wddm_u32(ib, 16);
        blob.ib[blob.num_ibs].ip_type = WDDM_IP_GFX;
        blob.num_ibs++;
    }
    if (blob.num_ibs == 0)
        return -EINVAL;
    uint64_t fval = wddm.fence_next++;
    blob.size = WDDM_SUBMIT_PREFIX_BYTES + blob.num_ibs * (uint32_t)sizeof(wddm_ib_blob_t);
    blob.fence_va = wddm.fence_gpu_va;
    blob.fence_value = fval;

    wddm_submit_command_t sc;
    memset(&sc, 0, sizeof(sc));
    sc.Commands = blob.ib[0].va_start;
    sc.CommandLength = blob.ib[0].ib_bytes;
    sc.BroadcastContextCount = 1u;
    sc.BroadcastContext[0] = wddm.ctxs[ctx_id - 1u].h_ctx;
    sc.pPrivateDriverData = &blob;
    sc.PrivateDriverDataSize = blob.size;
    MemoryBarrier();
    if (!WDDM_NT_SUCCESS(wddm.submit_command(&sc)))
        return -EIO;
    CTIL_N(host_amdgpu_arg_set64)(0, fval);
    return 0;
}

static int wddm_ioc_wait_cs(void)
{
    uint64_t fval = CTIL_N(host_amdgpu_arg_get64)(0);
    if (wddm.fence_cpu && *wddm.fence_cpu >= fval) {
        CTIL_N(host_amdgpu_arg_set64)(0, 0);
        return 0;
    }
    if (wddm_wait_fence(wddm.fence_sync, fval) < 0)
        return -ETIMEDOUT;
    CTIL_N(host_amdgpu_arg_set64)(0, 0);
    return 0;
}

int32_t CTIL_N(host_amdgpu_ioctl)(int32_t fd, uint64_t request)
{
    (void)fd;
    if (!wddm.open) {
        last_errno = EBADF;
        return -EBADF;
    }
    int rc = -EINVAL;
    switch (request) {
    case WDDM_IOC_VERSION: {
        uint64_t name_ptr = CTIL_N(host_amdgpu_arg_get64)(24);
        uint64_t name_len = CTIL_N(host_amdgpu_arg_get64)(16);
        CTIL_N(host_amdgpu_arg_set32)(0, wddm_u32(wddm.caps, WDDM_CAPS_OFF_DRM_MAJOR));
        CTIL_N(host_amdgpu_arg_set32)(4, wddm_u32(wddm.caps, WDDM_CAPS_OFF_DRM_MINOR));
        CTIL_N(host_amdgpu_arg_set32)(8, wddm_u32(wddm.caps, WDDM_CAPS_OFF_DRM_PATCH));
        if (name_ptr && name_len >= 7u) {
            memcpy((void *)(uintptr_t)name_ptr, "amdgpu", 7u);
            CTIL_N(host_amdgpu_arg_set64)(16, 6u);
        }
        rc = 0;
        break;
    }
    case WDDM_IOC_INFO:
        rc = wddm_ioc_info();
        break;
    case WDDM_IOC_GEM_CREATE:
        rc = wddm_ioc_gem_create();
        break;
    case WDDM_IOC_GEM_CLOSE:
        rc = wddm_ioc_gem_close();
        break;
    case WDDM_IOC_GEM_MMAP: {
        uint32_t h = CTIL_N(host_amdgpu_arg_get32)(0);
        if (h < 1u || h > WDDM_MAX_BOS || !wddm.bos[h - 1u].used)
            rc = -EINVAL;
        else {
            CTIL_N(host_amdgpu_arg_set64)(0, (uint64_t)h << 12);
            rc = 0;
        }
        break;
    }
    case WDDM_IOC_GEM_VA:
        rc = wddm_ioc_gem_va();
        break;
    case WDDM_IOC_CTX:
        rc = wddm_ioc_ctx();
        break;
    case WDDM_IOC_BO_LIST: {
        uint32_t op = CTIL_N(host_amdgpu_arg_get32)(0);
        if (op == WDDM_BO_LIST_OP_CREATE) {
            uint32_t slot = WDDM_MAX_BO_LISTS;
            for (uint32_t i = 0; i < WDDM_MAX_BO_LISTS; i++)
                if (!wddm.bo_lists[i].used) { slot = i; break; }
            if (slot == WDDM_MAX_BO_LISTS) { rc = -ENOSPC; break; }
            wddm.bo_lists[slot].used = 1;
            CTIL_N(host_amdgpu_arg_set32)(0, slot + 1u);
            CTIL_N(host_amdgpu_arg_set32)(4, 0u);
            rc = 0;
        } else if (op == WDDM_BO_LIST_OP_DESTROY) {
            uint32_t lh = CTIL_N(host_amdgpu_arg_get32)(4);
            if (lh >= 1u && lh <= WDDM_MAX_BO_LISTS)
                wddm.bo_lists[lh - 1u].used = 0;
            rc = 0;
        }
        break;
    }
    case WDDM_IOC_CS:
        rc = wddm_ioc_cs();
        break;
    case WDDM_IOC_WAIT_CS:
        rc = wddm_ioc_wait_cs();
        break;
    case WDDM_IOC_SYNCOBJ_CREATE: {
        uint32_t slot = WDDM_MAX_SYNCOBJS;
        for (uint32_t i = 0; i < WDDM_MAX_SYNCOBJS; i++)
            if (!wddm.syncobjs[i].used) { slot = i; break; }
        if (slot == WDDM_MAX_SYNCOBJS) { rc = -ENOSPC; break; }
        wddm.syncobjs[slot].used = 1;
        wddm.syncobjs[slot].fence_value = 0;
        CTIL_N(host_amdgpu_arg_set32)(0, slot + 1u);
        rc = 0;
        break;
    }
    case WDDM_IOC_SYNCOBJ_DESTROY: {
        uint32_t sh = CTIL_N(host_amdgpu_arg_get32)(0);
        if (sh >= 1u && sh <= WDDM_MAX_SYNCOBJS)
            wddm.syncobjs[sh - 1u].used = 0;
        rc = 0;
        break;
    }
    case WDDM_IOC_SYNCOBJ_WAIT: {
        uint64_t handles_ptr = CTIL_N(host_amdgpu_arg_get64)(0);
        uint32_t count = CTIL_N(host_amdgpu_arg_get32)(16);
        const uint32_t *hs = (const uint32_t *)(uintptr_t)handles_ptr;
        uint64_t max_f = 0;
        for (uint32_t i = 0; i < count; i++) {
            if (hs[i] >= 1u && hs[i] <= WDDM_MAX_SYNCOBJS && wddm.syncobjs[hs[i] - 1u].used) {
                uint64_t v = wddm.syncobjs[hs[i] - 1u].fence_value;
                if (v > max_f) max_f = v;
            }
        }
        rc = max_f ? wddm_wait_fence(wddm.fence_sync, max_f) : 0;
        break;
    }
    default:
        rc = -ENOSYS;
        break;
    }
    if (rc < 0)
        last_errno = -rc;
    return rc;
}

uint32_t CTIL_N(host_amdgpu_map)(int32_t fd, uint64_t offset, uint64_t size)
{
    (void)fd;
    uint32_t h = (uint32_t)(offset >> 12);
    if (!wddm.open || h < 1u || h > WDDM_MAX_BOS || !wddm.bos[h - 1u].used) {
        last_errno = EINVAL;
        return 0;
    }
    uint32_t bi = h - 1u;
    void *p = wddm.bos[bi].cpu_ptr;
    if (!p) {
        wddm_lock2_t lk;
        memset(&lk, 0, sizeof(lk));
        lk.hDevice = wddm.device;
        lk.hAllocation = wddm.bos[bi].h_alloc;
        if (!WDDM_NT_SUCCESS(wddm.lock2(&lk)) || !lk.pData) {
            last_errno = EIO;
            return 0;
        }
        p = lk.pData;
        wddm.bos[bi].cpu_ptr = p;
    }
    for (uint32_t i = 0; i < AMDGPU_MAPS; i++) {
        void *none = NULL; /* another thread may take the place first */
        if (__atomic_compare_exchange_n(&maps[i].p, &none, p, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
            maps[i].size = size ? size : wddm.bos[bi].size;
            wddm.map_alloc[i] = wddm.bos[bi].h_alloc;
            return i + 1u;
        }
    }
    last_errno = ENOMEM;
    return 0;
}

void CTIL_N(host_amdgpu_unmap)(uint32_t map)
{
    void *p = (map >= 1u && map <= AMDGPU_MAPS) ? __atomic_load_n(&maps[map - 1u].p, __ATOMIC_RELAXED) : NULL;
    if (p) {
        maps[map - 1u].size = 0;
        wddm.map_alloc[map - 1u] = 0;
        __atomic_store_n(&maps[map - 1u].p, NULL, __ATOMIC_RELEASE); /* last: from here on it is another's */
    }
}

uint64_t CTIL_N(host_amdgpu_now_ns)(void)
{
    static LARGE_INTEGER freq;
    LARGE_INTEGER now;
    if (!freq.QuadPart)
        QueryPerformanceFrequency(&freq);
    if (!freq.QuadPart)
        return 0;
    QueryPerformanceCounter(&now);
    return (uint64_t)((now.QuadPart / freq.QuadPart) * 1000000000ll) +
           (uint64_t)(((now.QuadPart % freq.QuadPart) * 1000000000ll) / freq.QuadPart);
}
