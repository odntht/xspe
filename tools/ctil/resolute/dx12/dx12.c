/* dx12.c - pure C99 D3D12 runtime resolute over COBJMACROS.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Compiled with -std=c99 -Wall -Wextra -Werror on Windows (MSYS2 UCRT64 /
 * Windows SDK), linking -ld3d12 -ldxgi -ldxguid. Implements D3D12 debug layer
 * + ID3D12InfoQueue validation, DXGI adapter selection, command queues,
 * allocators, command lists, fences, heaps, buffers, textures, descriptor
 * heaps, views, root signatures, PSOs, and command recording wrappers.
 */
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "dx12_priv.h"
#include "../common/setting.h" /* --dx12-*, --dxil-dll: the platform's store */

/* C99 compile-time layout and enum checks against d3d12.h / dxgiformat.h */
#define DX12_CASSERT(name, cond) typedef char dx12_assert_##name[(cond) ? 1 : -1]

DX12_CASSERT(vp_size, sizeof(Dx12Viewport) == sizeof(D3D12_VIEWPORT));
DX12_CASSERT(rect_size, sizeof(Dx12Rect) == sizeof(D3D12_RECT));
DX12_CASSERT(vbv_size, sizeof(Dx12VertexBufferView) == sizeof(D3D12_VERTEX_BUFFER_VIEW));
DX12_CASSERT(ibv_size, sizeof(Dx12IndexBufferView) == sizeof(D3D12_INDEX_BUFFER_VIEW));
DX12_CASSERT(fmt_rgba8, (unsigned)DX12_FORMAT_R8G8B8A8_UNORM == (unsigned)DXGI_FORMAT_R8G8B8A8_UNORM);
DX12_CASSERT(fmt_bgra8, (unsigned)DX12_FORMAT_B8G8R8A8_UNORM == (unsigned)DXGI_FORMAT_B8G8R8A8_UNORM);
DX12_CASSERT(fmt_d32f, (unsigned)DX12_FORMAT_D32_FLOAT == (unsigned)DXGI_FORMAT_D32_FLOAT);
DX12_CASSERT(fmt_d24s8, (unsigned)DX12_FORMAT_D24_UNORM_S8_UINT == (unsigned)DXGI_FORMAT_D24_UNORM_S8_UINT);
DX12_CASSERT(fmt_d16, (unsigned)DX12_FORMAT_D16_UNORM == (unsigned)DXGI_FORMAT_D16_UNORM);
DX12_CASSERT(heap_default, (unsigned)DX12_HEAP_TYPE_DEFAULT == (unsigned)D3D12_HEAP_TYPE_DEFAULT);
DX12_CASSERT(heap_upload, (unsigned)DX12_HEAP_TYPE_UPLOAD == (unsigned)D3D12_HEAP_TYPE_UPLOAD);
DX12_CASSERT(heap_readback, (unsigned)DX12_HEAP_TYPE_READBACK == (unsigned)D3D12_HEAP_TYPE_READBACK);
DX12_CASSERT(heap_flag_shared, (unsigned)DX12_HEAP_FLAG_SHARED == (unsigned)D3D12_HEAP_FLAG_SHARED);
DX12_CASSERT(res_flag_simul,
	     (unsigned)DX12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS ==
		     (unsigned)D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS);

ID3D12Device *CTIL_N(dx12_device) = NULL;
ID3D12PipelineLibrary *CTIL_N(dx12_pso_lib) = NULL;
int CTIL_N(dx12_pso_lib_dirty) = 0;

static ID3D12Debug *g_debug = NULL;
static ID3D12InfoQueue *g_info_queue = NULL;
static int g_debug_requested = 0;
static int g_debug_enabled = 0;
static int32_t g_debug_errors = 0;
#ifdef CTIL_HAVE_HOST_VAR_DX12_STATE
#define g_is_uma (CTIL_N(dx12_state).is_uma)
#define g_is_cc_uma (CTIL_N(dx12_state).is_cc_uma)
#else
static uint32_t g_is_uma = 0;
static uint32_t g_is_cc_uma = 0;
#endif

void CTIL_N(dx12_reset_architecture)(void)
{
	g_is_uma = 0;
	g_is_cc_uma = 0;
}

void CTIL_N(dx12_query_architecture)(ID3D12Device *dev)
{
	D3D12_FEATURE_DATA_ARCHITECTURE1 arch1;
	D3D12_FEATURE_DATA_ARCHITECTURE arch;
	g_is_uma = 0;
	g_is_cc_uma = 0;
	if (!dev)
		return;
	memset(&arch1, 0, sizeof arch1);
	if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(dev, D3D12_FEATURE_ARCHITECTURE1, &arch1, sizeof arch1))) {
		g_is_uma = arch1.UMA ? 1u : 0u;
		g_is_cc_uma = (arch1.UMA && arch1.CacheCoherentUMA) ? 1u : 0u;
		return;
	}
	memset(&arch, 0, sizeof arch);
	if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(dev, D3D12_FEATURE_ARCHITECTURE, &arch, sizeof arch))) {
		g_is_uma = arch.UMA ? 1u : 0u;
		g_is_cc_uma = (arch.UMA && arch.CacheCoherentUMA) ? 1u : 0u;
	}
}

#ifndef CTIL_HOST_BODY_HOST_DX12_IS_UMA
uint32_t CTIL_N(host_dx12_is_uma)(void)
{
	return g_is_uma;
}
#endif

#ifndef CTIL_HOST_BODY_HOST_DX12_IS_CC_UMA
uint32_t CTIL_N(host_dx12_is_cc_uma)(void)
{
	return g_is_cc_uma;
}
#endif

static ID3D12DescriptorHeap *g_null_rtv_heap = NULL;
static ID3D12Device *g_null_rtv_dev = NULL;
static D3D12_CPU_DESCRIPTOR_HANDLE g_null_rtv_cpu = { 0 };

static void dx12_release_null_rtv(void)
{
	if (g_null_rtv_heap) {
		ID3D12DescriptorHeap_Release(g_null_rtv_heap);
		g_null_rtv_heap = NULL;
	}
	g_null_rtv_dev = NULL;
	g_null_rtv_cpu.ptr = 0;
}

static D3D12_CPU_DESCRIPTOR_HANDLE dx12_get_null_rtv(ID3D12GraphicsCommandList *cl)
{
	ID3D12Device *dev = CTIL_N(dx12_device);
	ID3D12Device *cl_dev = NULL;
	if (!dev && cl) {
		if (SUCCEEDED(ID3D12GraphicsCommandList_GetDevice(cl, &IID_ID3D12Device, (void **)&cl_dev)))
			dev = cl_dev;
	}
	if (!dev)
		return g_null_rtv_cpu;
	if (g_null_rtv_heap && g_null_rtv_dev == dev) {
		if (cl_dev)
			ID3D12Device_Release(cl_dev);
		return g_null_rtv_cpu;
	}
	dx12_release_null_rtv();
	{
		D3D12_DESCRIPTOR_HEAP_DESC hd;
		memset(&hd, 0, sizeof hd);
		hd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
		hd.NumDescriptors = 1;
		hd.Flags = D3D12_DESCRIPTOR_HEAP_FLAG_NONE;
		if (SUCCEEDED(ID3D12Device_CreateDescriptorHeap(dev, &hd, &IID_ID3D12DescriptorHeap,
								(void **)&g_null_rtv_heap))) {
			D3D12_RENDER_TARGET_VIEW_DESC rtvd;
			g_null_rtv_cpu = ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(g_null_rtv_heap);
			memset(&rtvd, 0, sizeof rtvd);
			rtvd.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
			rtvd.ViewDimension = D3D12_RTV_DIMENSION_TEXTURE2D;
			rtvd.Texture2D.MipSlice = 0;
			rtvd.Texture2D.PlaneSlice = 0;
			ID3D12Device_CreateRenderTargetView(dev, NULL, &rtvd, g_null_rtv_cpu);
			g_null_rtv_dev = dev;
		}
	}
	if (cl_dev)
		ID3D12Device_Release(cl_dev);
	return g_null_rtv_cpu;
}

static uint32_t dx12_key_hash(const char *s, size_t len)
{
	uint32_t h = 0x811C9DC5u;
	size_t i;
	for (i = 0; i < len; i++) {
		h ^= (uint8_t)s[i];
		h *= 0x01000193u;
	}
	return h;
}

static int dx12_debug_wanted(int *explicit_on)
{
	const char *v = CTIL_N(setting)("DX12_DEBUG");
	*explicit_on = 0;
	if (!v || !v[0])
		return 0; /* off by default; opt in with --dx12-debug 1 */
	if (strcmp(v, "0") == 0 || strcmp(v, "false") == 0 || strcmp(v, "off") == 0)
		return 0;
	*explicit_on = 1;
	return 1;
}

uint64_t CTIL_N(host_dx12_arena_base)(uint8_t *bytes)
{
	return (uint64_t)(uintptr_t)bytes;
}

uint32_t CTIL_N(host_dx12_on)(uint32_t key)
{
	const char *off = CTIL_N(setting)("DX12_OFF");
	const char *p = off;
	while (p && *p) {
		const char *sep = strchr(p, ',');
		size_t len = sep ? (size_t)(sep - p) : strlen(p);
		if (len > 0) {
			if (len > 2 && p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) {
				char buf[32];
				size_t copy = len < sizeof buf - 1 ? len : sizeof buf - 1;
				memcpy(buf, p, copy);
				buf[copy] = '\0';
				if ((uint32_t)strtoul(buf, NULL, 16) == key)
					return 0;
			} else if (dx12_key_hash(p, len) == key) {
				return 0;
			}
		}
		p = sep ? sep + 1 : NULL;
	}
	return 1;
}

/* ---- DXIL runtime in-place signing via dxil.dll IDxcValidator ------------------------------ */

typedef HRESULT (__stdcall *Dx12DxcCreateInstanceProc)(const GUID *rclsid, const GUID *riid, void **ppv);

static const GUID DX12_CLSID_DxcValidator = {
	0x8ca3e215u, 0xf728u, 0x4cf3u, { 0x8cu, 0xddu, 0x88u, 0xafu, 0x91u, 0x75u, 0x87u, 0xa1u }
};
static const GUID DX12_IID_IDxcValidator = {
	0xA6E82BD2u, 0x1FD7u, 0x4826u, { 0x98u, 0x11u, 0x28u, 0x57u, 0xE7u, 0x97u, 0xF4u, 0x9Au }
};
static const GUID DX12_IID_IDxcBlob = {
	0x8BA5FB08u, 0x5195u, 0x40e2u, { 0xACu, 0x58u, 0x0Du, 0x98u, 0x9Cu, 0x3Au, 0x01u, 0x02u }
};

typedef struct Dx12DxilBlob Dx12DxilBlob;
typedef struct Dx12DxilBlobVtbl {
	HRESULT (__stdcall *QueryInterface)(Dx12DxilBlob *self, const GUID *riid, void **ppv);
	ULONG (__stdcall *AddRef)(Dx12DxilBlob *self);
	ULONG (__stdcall *Release)(Dx12DxilBlob *self);
	void *(__stdcall *GetBufferPointer)(Dx12DxilBlob *self);
	SIZE_T (__stdcall *GetBufferSize)(Dx12DxilBlob *self);
} Dx12DxilBlobVtbl;
struct Dx12DxilBlob {
	Dx12DxilBlobVtbl *vtbl;
	void *data;
	SIZE_T size;
};

static HRESULT __stdcall dx12_blob_qi(Dx12DxilBlob *self, const GUID *riid, void **ppv)
{
	if (memcmp(riid, &DX12_IID_IDxcBlob, sizeof(GUID)) == 0) {
		*ppv = self;
		return S_OK;
	}
	*ppv = NULL;
	return E_NOINTERFACE;
}
static ULONG __stdcall dx12_blob_addref(Dx12DxilBlob *self) { (void)self; return 1; }
static ULONG __stdcall dx12_blob_release(Dx12DxilBlob *self) { (void)self; return 1; }
static void *__stdcall dx12_blob_ptr(Dx12DxilBlob *self) { return self->data; }
static SIZE_T __stdcall dx12_blob_sz(Dx12DxilBlob *self) { return self->size; }
static Dx12DxilBlobVtbl g_dx12_blob_vtbl = {
	dx12_blob_qi, dx12_blob_addref, dx12_blob_release, dx12_blob_ptr, dx12_blob_sz
};

typedef struct Dx12DxcOpResult Dx12DxcOpResult;
typedef struct Dx12DxcOpResultVtbl {
	HRESULT (__stdcall *QueryInterface)(Dx12DxcOpResult *self, const GUID *riid, void **ppv);
	ULONG (__stdcall *AddRef)(Dx12DxcOpResult *self);
	ULONG (__stdcall *Release)(Dx12DxcOpResult *self);
	HRESULT (__stdcall *GetStatus)(Dx12DxcOpResult *self, HRESULT *pStatus);
	HRESULT (__stdcall *GetResult)(Dx12DxcOpResult *self, void **ppResult);
	HRESULT (__stdcall *GetErrorBuffer)(Dx12DxcOpResult *self, void **ppErrors);
} Dx12DxcOpResultVtbl;
struct Dx12DxcOpResult {
	Dx12DxcOpResultVtbl *vtbl;
};

typedef struct Dx12DxcValidator Dx12DxcValidator;
typedef struct Dx12DxcValidatorVtbl {
	HRESULT (__stdcall *QueryInterface)(Dx12DxcValidator *self, const GUID *riid, void **ppv);
	ULONG (__stdcall *AddRef)(Dx12DxcValidator *self);
	ULONG (__stdcall *Release)(Dx12DxcValidator *self);
	HRESULT (__stdcall *Validate)(Dx12DxcValidator *self, void *pShader, UINT32 Flags,
		Dx12DxcOpResult **ppResult);
} Dx12DxcValidatorVtbl;
struct Dx12DxcValidator {
	Dx12DxcValidatorVtbl *vtbl;
};

static Dx12DxcValidator *g_dxil_validator = NULL;
static int g_dxil_validator_tried = 0;

static HMODULE dx12_load_dxil_dll(void)
{
	const char *env = CTIL_N(setting)("DXIL_DLL");
	HMODULE dll;
	WIN32_FIND_DATAA fd;
	HANDLE fh;
	char best[512];
	best[0] = '\0';
	if (env && env[0]) {
		dll = LoadLibraryA(env);
		if (dll)
			return dll;
	}
	fh = FindFirstFileA("C:\\Program Files (x86)\\Windows Kits\\10\\bin\\*", &fd);
	if (fh != INVALID_HANDLE_VALUE) {
		do {
			if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) && fd.cFileName[0] >= '0' &&
			    fd.cFileName[0] <= '9') {
				char cand[512];
				int n = snprintf(cand, sizeof cand,
						 "C:\\Program Files (x86)\\Windows Kits\\10\\bin\\%s\\x64\\dxil.dll",
						 fd.cFileName);
				if (n > 0 && (size_t)n < sizeof cand &&
				    GetFileAttributesA(cand) != INVALID_FILE_ATTRIBUTES) {
					if (!best[0] || strcmp(cand, best) > 0)
						snprintf(best, sizeof best, "%s", cand);
				}
			}
		} while (FindNextFileA(fh, &fd));
		FindClose(fh);
	}
	if (best[0]) {
		dll = LoadLibraryA(best);
		if (dll)
			return dll;
	}
	return LoadLibraryA("dxil.dll");
}

static Dx12DxcValidator *dx12_get_dxil_validator(void)
{
	HMODULE dll;
	FARPROC fp;
	Dx12DxcCreateInstanceProc create;
	HRESULT hr;
	if (g_dxil_validator_tried)
		return g_dxil_validator;
	g_dxil_validator_tried = 1;
	dll = dx12_load_dxil_dll();
	if (!dll)
		return NULL;
	fp = GetProcAddress(dll, "DxcCreateInstance");
	if (!fp)
		return NULL;
	memcpy(&create, &fp, sizeof create);
	hr = create(&DX12_CLSID_DxcValidator, &DX12_IID_IDxcValidator, (void **)&g_dxil_validator);
	if (FAILED(hr))
		g_dxil_validator = NULL;
	return g_dxil_validator;
}

static const void *dx12_prepare_dxil(const void *src, uint64_t size, void **owned_out)
{
	const uint8_t *b = (const uint8_t *)src;
	int zero_digest = 1;
	uint32_t i;
	void *copy;
	Dx12DxcValidator *val;
	Dx12DxilBlob blob;
	Dx12DxcOpResult *res = NULL;
	HRESULT hr, status = E_FAIL;

	*owned_out = NULL;
	if (!src || size < 32u || memcmp(b, "DXBC", 4) != 0)
		return src;
	for (i = 4u; i < 20u; i++) {
		if (b[i] != 0) {
			zero_digest = 0;
			break;
		}
	}
	if (!zero_digest)
		return src;
	val = dx12_get_dxil_validator();
	if (!val)
		return src;
	copy = malloc((size_t)size);
	if (!copy)
		return src;
	memcpy(copy, src, (size_t)size);
	blob.vtbl = &g_dx12_blob_vtbl;
	blob.data = copy;
	blob.size = (SIZE_T)size;
	hr = val->vtbl->Validate(val, &blob, 1u, &res);
	if (res) {
		res->vtbl->GetStatus(res, &status);
		if (FAILED(status)) {
			Dx12DxilBlob *err = NULL;
			if (SUCCEEDED(res->vtbl->GetErrorBuffer(res, (void **)&err)) && err) {
				fprintf(stderr, CTIL_NAME ": DXIL validation failed (0x%08lX): %.*s\n",
					(unsigned long)status, (int)err->vtbl->GetBufferSize(err),
					(const char *)err->vtbl->GetBufferPointer(err));
				err->vtbl->Release(err);
			}
		}
		res->vtbl->Release(res);
	}
	if (FAILED(hr) || FAILED(status)) {
		free(copy);
		return src;
	}
	*owned_out = copy;
	return copy;
}

/* ---- Debug layer & ID3D12InfoQueue ------------------------------------------------------------- */

int CTIL_N(dx12_enable_debug_layer)(void)
{
	int explicit_on = 0;
	HRESULT hr;
	g_debug_requested = dx12_debug_wanted(&explicit_on);
	if (!g_debug_requested) {
		g_debug_enabled = 0;
		return 0;
	}
	if (g_debug) {
		g_debug_enabled = 1;
		return 0;
	}
	hr = D3D12GetDebugInterface(&IID_ID3D12Debug, (void **)&g_debug);
	if (FAILED(hr) || !g_debug) {
		g_debug = NULL;
		g_debug_enabled = 0;
		if (explicit_on) {
			fprintf(stderr, CTIL_NAME ": D3D12GetDebugInterface failed (HRESULT 0x%08lX)\n",
				(unsigned long)hr);
			return -1;
		}
		fprintf(stderr, CTIL_NAME ": D3D12 debug layer unavailable (HRESULT 0x%08lX)\n", (unsigned long)hr);
		return 0;
	}
	ID3D12Debug_EnableDebugLayer(g_debug);
	g_debug_enabled = 1;
	return 0;
}

int CTIL_N(dx12_attach_info_queue)(ID3D12Device *dev)
{
	HRESULT hr;
	if (!dev || !g_debug_enabled)
		return 0;
	if (g_info_queue) {
		ID3D12InfoQueue_Release(g_info_queue);
		g_info_queue = NULL;
	}
	hr = ID3D12Device_QueryInterface(dev, &IID_ID3D12InfoQueue, (void **)&g_info_queue);
	if (FAILED(hr) || !g_info_queue) {
		g_info_queue = NULL;
		fprintf(stderr, CTIL_NAME ": ID3D12InfoQueue QueryInterface failed (HRESULT 0x%08lX)\n",
			(unsigned long)hr);
		return -1;
	}
	/* Do not trigger __debugbreak(); poll and report cleanly via dx12_poll_debug_messages */
	ID3D12InfoQueue_SetBreakOnSeverity(g_info_queue, D3D12_MESSAGE_SEVERITY_CORRUPTION, FALSE);
	ID3D12InfoQueue_SetBreakOnSeverity(g_info_queue, D3D12_MESSAGE_SEVERITY_ERROR, FALSE);
	ID3D12InfoQueue_SetBreakOnSeverity(g_info_queue, D3D12_MESSAGE_SEVERITY_WARNING, FALSE);
	{
		/* Suppress clear-value mismatch noise (id=820/821): console games clear
		 * the same render target to varying colors/depths across passes, while
		 * keeping a default pOptimizedClearValue enables hardware fast-clear. */
		D3D12_MESSAGE_ID deny_ids[] = {
			D3D12_MESSAGE_ID_CLEARRENDERTARGETVIEW_MISMATCHINGCLEARVALUE,
			D3D12_MESSAGE_ID_CLEARDEPTHSTENCILVIEW_MISMATCHINGCLEARVALUE
		};
		D3D12_INFO_QUEUE_FILTER filter;
		memset(&filter, 0, sizeof filter);
		filter.DenyList.NumIDs = (UINT)(sizeof deny_ids / sizeof deny_ids[0]);
		filter.DenyList.pIDList = deny_ids;
		ID3D12InfoQueue_PushStorageFilter(g_info_queue, &filter);
	}
	ID3D12InfoQueue_ClearStoredMessages(g_info_queue);
	g_debug_errors = 0;
	return 0;
}

static const char *severity_label(D3D12_MESSAGE_SEVERITY s)
{
	switch (s) {
	case D3D12_MESSAGE_SEVERITY_CORRUPTION:
		return "CORRUPTION";
	case D3D12_MESSAGE_SEVERITY_ERROR:
		return "ERROR";
	case D3D12_MESSAGE_SEVERITY_WARNING:
		return "WARNING";
	case D3D12_MESSAGE_SEVERITY_INFO:
		return "INFO";
	default:
		return "MESSAGE";
	}
}

int32_t CTIL_N(dx12_poll_debug_messages)(const char *context)
{
	UINT64 count, i;
	int32_t batch = 0;
	const char *show_info = CTIL_N(setting)("DX12_DEBUG_INFO");
	if (!g_info_queue)
		return 0;
	count = ID3D12InfoQueue_GetNumStoredMessages(g_info_queue);
	for (i = 0; i < count; i++) {
		SIZE_T len = 0;
		D3D12_MESSAGE *msg;
		HRESULT hr = ID3D12InfoQueue_GetMessage(g_info_queue, i, NULL, &len);
		if (FAILED(hr) || len == 0)
			continue;
		msg = (D3D12_MESSAGE *)malloc(len);
		if (!msg)
			continue;
		if (SUCCEEDED(ID3D12InfoQueue_GetMessage(g_info_queue, i, msg, &len))) {
			int is_err = (msg->Severity == D3D12_MESSAGE_SEVERITY_CORRUPTION ||
				      msg->Severity == D3D12_MESSAGE_SEVERITY_ERROR ||
				      msg->Severity == D3D12_MESSAGE_SEVERITY_WARNING);
			if (is_err) {
				batch++;
				g_debug_errors++;
				fprintf(stderr, CTIL_NAME ": D3D12 %s [%s id=%d]: %s\n",
					severity_label(msg->Severity), context ? context : "d3d12", (int)msg->ID,
					msg->pDescription ? msg->pDescription : "(no description)");
			} else if (show_info && show_info[0] && show_info[0] != '0') {
				fprintf(stderr, CTIL_NAME ": D3D12 %s [%s id=%d]: %s\n",
					severity_label(msg->Severity), context ? context : "d3d12", (int)msg->ID,
					msg->pDescription ? msg->pDescription : "");
			}
		}
		free(msg);
	}
	ID3D12InfoQueue_ClearStoredMessages(g_info_queue);
	return batch;
}

int32_t CTIL_N(dx12_total_debug_errors)(void)
{
	CTIL_N(dx12_poll_debug_messages)("check");
	return g_debug_errors;
}

void CTIL_N(dx12_detach_info_queue)(void)
{
	dx12_release_null_rtv();
	CTIL_N(dx12_poll_debug_messages)("shutdown");
	if (g_info_queue) {
		ID3D12InfoQueue_Release(g_info_queue);
		g_info_queue = NULL;
	}
	if (g_debug) {
		ID3D12Debug_Release(g_debug);
		g_debug = NULL;
	}
	g_debug_enabled = 0;
}

uint32_t CTIL_N(host_dx12_debug_active)(void)
{
	return g_debug_enabled ? 1u : 0u;
}

int32_t CTIL_N(host_dx12_debug_check)(void)
{
	return CTIL_N(dx12_poll_debug_messages)("host_dx12_debug_check");
}

/* ---- Adapter selection ------------------------------------------------------------------------- */

static void wchar_to_utf8(const WCHAR *w, char *out, size_t cap)
{
	int n;
	if (!out || cap == 0)
		return;
	if (!w) {
		out[0] = '\0';
		return;
	}
	n = WideCharToMultiByte(CP_UTF8, 0, w, -1, out, (int)cap, NULL, NULL);
	if (n <= 0)
		out[0] = '\0';
	out[cap - 1] = '\0';
}

int CTIL_N(dx12_select_adapter)(IDXGIFactory4 **out_factory, IDXGIAdapter1 **out_adapter, char *name_buf,
	size_t name_cap)
{
	IDXGIFactory4 *factory = NULL;
	IDXGIAdapter1 *chosen = NULL;
	DXGI_ADAPTER_DESC1 chosen_desc;
	const char *env = CTIL_N(setting)("DX12_ADAPTER");
	UINT flags = g_debug_enabled ? DXGI_CREATE_FACTORY_DEBUG : 0u;
	HRESULT hr;
	UINT i;

	*out_factory = NULL;
	*out_adapter = NULL;
	if (name_buf && name_cap > 0)
		name_buf[0] = '\0';

	hr = CreateDXGIFactory2(flags, &IID_IDXGIFactory4, (void **)&factory);
	if (FAILED(hr) && flags != 0)
		hr = CreateDXGIFactory2(0, &IID_IDXGIFactory4, (void **)&factory);
	if (FAILED(hr) || !factory) {
		fprintf(stderr, CTIL_NAME ": CreateDXGIFactory2 failed (HRESULT 0x%08lX)\n", (unsigned long)hr);
		return -1;
	}

	memset(&chosen_desc, 0, sizeof chosen_desc);
	if (env && env[0]) {
		char *end = NULL;
		unsigned long idx = strtoul(env, &end, 10);
		if (end == env || *end) {
			fprintf(stderr, CTIL_NAME ": %s %s is not an adapter's index (0, 1, ...)\n", CTIL_N(setting_said)("DX12_ADAPTER"), env);
			IDXGIFactory4_Release(factory);
			return -1;
		}
		if (SUCCEEDED(IDXGIFactory4_EnumAdapters1(factory, (UINT)idx, &chosen)) && chosen) {
			IDXGIAdapter1_GetDesc1(chosen, &chosen_desc);
			hr = D3D12CreateDevice((IUnknown *)chosen, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, NULL);
			if (FAILED(hr)) {
				IDXGIAdapter1_Release(chosen);
				chosen = NULL;
			}
		}
	} else {
		IDXGIAdapter1 *ad = NULL;
		/* First pass: discrete / hardware adapter (skip software WARP) */
		for (i = 0; IDXGIFactory4_EnumAdapters1(factory, i, &ad) != DXGI_ERROR_NOT_FOUND; i++) {
			DXGI_ADAPTER_DESC1 desc;
			IDXGIAdapter1_GetDesc1(ad, &desc);
			if (desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) {
				IDXGIAdapter1_Release(ad);
				continue;
			}
			if (SUCCEEDED(D3D12CreateDevice((IUnknown *)ad, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device,
							NULL))) {
				chosen = ad;
				chosen_desc = desc;
				break;
			}
			IDXGIAdapter1_Release(ad);
		}
		/* Second pass: allow WARP software adapter if no hardware adapter succeeded */
		if (!chosen) {
			for (i = 0; IDXGIFactory4_EnumAdapters1(factory, i, &ad) != DXGI_ERROR_NOT_FOUND; i++) {
				DXGI_ADAPTER_DESC1 desc;
				IDXGIAdapter1_GetDesc1(ad, &desc);
				if (SUCCEEDED(D3D12CreateDevice((IUnknown *)ad, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device,
								NULL))) {
					chosen = ad;
					chosen_desc = desc;
					break;
				}
				IDXGIAdapter1_Release(ad);
			}
		}
	}

	if (!chosen) {
		fprintf(stderr, CTIL_NAME ": no D3D12-capable DXGI adapter found\n");
		IDXGIFactory4_Release(factory);
		return -1;
	}
	wchar_to_utf8(chosen_desc.Description, name_buf, name_cap);
	*out_factory = factory;
	*out_adapter = chosen;
	return 0;
}

/* ---- Device, queue, allocator, command list, fence --------------------------------------------- */

uint64_t CTIL_N(host_dx12_create_command_queue)(uint64_t device, uint32_t type, int32_t priority, uint32_t flags)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	D3D12_COMMAND_QUEUE_DESC qd;
	ID3D12CommandQueue *q = NULL;
	HRESULT hr;
	if (!dev)
		return 0;
	memset(&qd, 0, sizeof qd);
	qd.Type = (D3D12_COMMAND_LIST_TYPE)type;
	qd.Priority = (INT)priority;
	qd.Flags = (D3D12_COMMAND_QUEUE_FLAGS)flags;
	hr = ID3D12Device_CreateCommandQueue(dev, &qd, &IID_ID3D12CommandQueue, (void **)&q);
	CTIL_N(dx12_poll_debug_messages)("CreateCommandQueue");
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)q : 0;
}

uint64_t CTIL_N(host_dx12_create_command_allocator)(uint64_t device, uint32_t type)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	ID3D12CommandAllocator *alloc = NULL;
	HRESULT hr;
	if (!dev)
		return 0;
	hr = ID3D12Device_CreateCommandAllocator(dev, (D3D12_COMMAND_LIST_TYPE)type, &IID_ID3D12CommandAllocator,
						 (void **)&alloc);
	CTIL_N(dx12_poll_debug_messages)("CreateCommandAllocator");
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)alloc : 0;
}

int32_t CTIL_N(host_dx12_command_allocator_reset)(uint64_t allocator)
{
	ID3D12CommandAllocator *a = (ID3D12CommandAllocator *)(uintptr_t)allocator;
	HRESULT hr;
	if (!a)
		return -1;
	hr = ID3D12CommandAllocator_Reset(a);
	CTIL_N(dx12_poll_debug_messages)("CommandAllocator::Reset");
	return (int32_t)hr;
}

uint64_t CTIL_N(host_dx12_create_command_list)(uint64_t device, uint32_t node_mask, uint32_t type, uint64_t allocator,
	uint64_t initial_state)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	ID3D12CommandAllocator *alloc = (ID3D12CommandAllocator *)(uintptr_t)allocator;
	ID3D12PipelineState *pso = (ID3D12PipelineState *)(uintptr_t)initial_state;
	ID3D12GraphicsCommandList *cl = NULL;
	HRESULT hr;
	if (!dev || !alloc)
		return 0;
	hr = ID3D12Device_CreateCommandList(dev, node_mask, (D3D12_COMMAND_LIST_TYPE)type, alloc, pso,
					    &IID_ID3D12GraphicsCommandList, (void **)&cl);
	CTIL_N(dx12_poll_debug_messages)("CreateCommandList");
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)cl : 0;
}

int32_t CTIL_N(host_dx12_command_list_close)(uint64_t cmd_list)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	HRESULT hr;
	if (!cl)
		return -1;
	CTIL_N(dx12_cmd_lock)();
	hr = ID3D12GraphicsCommandList_Close(cl);
	if (SUCCEEDED(hr))
		CTIL_N(dx12_cmd_state_reset)(0);
	CTIL_N(dx12_cmd_unlock)();
	CTIL_N(dx12_poll_debug_messages)("CommandList::Close");
	return (int32_t)hr;
}

/* ---- Per-command-list state-bind dedup cache -------------------------------------------------- */

#define DX12_STATE_MAX_VP 16u
#define DX12_STATE_MAX_SC 16u

struct dx12_cmd_state {
	uint64_t cl;
	uint64_t pso;
	uint64_t root_sig;
	D3D12_VIEWPORT vp[DX12_STATE_MAX_VP];
	uint32_t vp_count;
	D3D12_RECT sc[DX12_STATE_MAX_SC];
	uint32_t sc_count;
	FLOAT blend[4];
	int blend_valid;
	uint32_t stencil_ref;
	int stencil_valid;
	uint32_t topology;
	int topology_valid;
};

static struct dx12_cmd_state g_dx12_state;
static int g_dx12_state_closed;
static uint64_t g_dx12_guard_drops;
static INIT_ONCE g_dx12_cmd_lock_once = INIT_ONCE_STATIC_INIT;
static CRITICAL_SECTION g_dx12_cmd_lock;

static BOOL CALLBACK dx12_cmd_lock_init(PINIT_ONCE once, PVOID param, PVOID *ctx)
{
	(void)once;
	(void)param;
	(void)ctx;
	InitializeCriticalSection(&g_dx12_cmd_lock);
	return TRUE;
}

void CTIL_N(dx12_cmd_lock)(void)
{
	InitOnceExecuteOnce(&g_dx12_cmd_lock_once, dx12_cmd_lock_init, NULL, NULL);
	EnterCriticalSection(&g_dx12_cmd_lock);
}

void CTIL_N(dx12_cmd_unlock)(void)
{
	LeaveCriticalSection(&g_dx12_cmd_lock);
}

void CTIL_N(host_dx12_cmd_lock)(void) { CTIL_N(dx12_cmd_lock)(); }
void CTIL_N(host_dx12_cmd_unlock)(void) { CTIL_N(dx12_cmd_unlock)(); }

void CTIL_N(dx12_guard_drops_reset)(void)
{
	CTIL_N(dx12_cmd_lock)();
	g_dx12_guard_drops = 0;
	CTIL_N(dx12_cmd_unlock)();
}

uint32_t CTIL_N(dx12_guard_drops_count)(void)
{
	uint64_t drops;
	CTIL_N(dx12_cmd_lock)();
	drops = g_dx12_guard_drops;
	CTIL_N(dx12_cmd_unlock)();
	return drops > 0xFFFFFFFFu ? 0xFFFFFFFFu : (uint32_t)drops;
}

void CTIL_N(dx12_guard_drops_report)(void)
{
	uint64_t drops;
	CTIL_N(dx12_cmd_lock)();
	drops = g_dx12_guard_drops;
	g_dx12_guard_drops = 0;
	CTIL_N(dx12_cmd_unlock)();
	if (drops > 0) {
		fprintf(stderr, CTIL_NAME ": dx12 cmd guard dropped %llu call(s) total\n",
			(unsigned long long)drops);
	}
}

static void dx12_note_guard_drop(const char *op, const char *reason)
{
	if (g_dx12_guard_drops == 0) {
		fprintf(stderr,
			CTIL_NAME ": dx12 cmd guard dropped %s (%s); further drops will be counted silently\n",
			op, reason);
	}
	g_dx12_guard_drops++;
}

void CTIL_N(dx12_cmd_state_reset)(uint64_t cmd_list)
{
	CTIL_N(dx12_cmd_lock)();
	if (!cmd_list || !g_dx12_state.cl || g_dx12_state.cl == cmd_list) {
		memset(&g_dx12_state, 0, sizeof g_dx12_state);
		g_dx12_state.cl = cmd_list;
		g_dx12_state_closed = (cmd_list == 0);
	}
	CTIL_N(dx12_cmd_unlock)();
}

static int dx12_cmd_has_graphics_rs(uint64_t cmd_list)
{
	return !g_dx12_state_closed && cmd_list != 0 && g_dx12_state.cl == cmd_list && g_dx12_state.root_sig != 0;
}

static int dx12_cmd_has_graphics_pso(uint64_t cmd_list)
{
	return dx12_cmd_has_graphics_rs(cmd_list) && g_dx12_state.pso != 0;
}

static const char *dx12_rs_drop_reason(uint64_t cmd_list)
{
	if (g_dx12_state_closed)
		return "command list closed";
	if (!cmd_list || g_dx12_state.cl != cmd_list)
		return "command list mismatch/uninitialized";
	return "no graphics root signature bound";
}

static const char *dx12_pso_drop_reason(uint64_t cmd_list)
{
	if (!dx12_cmd_has_graphics_rs(cmd_list))
		return dx12_rs_drop_reason(cmd_list);
	return "no graphics pipeline state bound";
}

static struct dx12_cmd_state *dx12_state_for(uint64_t cmd_list)
{
	if (g_dx12_state.cl != cmd_list) {
		memset(&g_dx12_state, 0, sizeof g_dx12_state);
		g_dx12_state.cl = cmd_list;
	}
	return &g_dx12_state;
}

int32_t CTIL_N(host_dx12_command_list_reset)(uint64_t cmd_list, uint64_t allocator, uint64_t initial_state)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	ID3D12CommandAllocator *alloc = (ID3D12CommandAllocator *)(uintptr_t)allocator;
	ID3D12PipelineState *pso = (ID3D12PipelineState *)(uintptr_t)initial_state;
	HRESULT hr;
	if (!cl || !alloc)
		return -1;
	CTIL_N(dx12_cmd_lock)();
	hr = ID3D12GraphicsCommandList_Reset(cl, alloc, pso);
	if (SUCCEEDED(hr)) {
		CTIL_N(dx12_cmd_state_reset)(cmd_list);
		if (initial_state)
			g_dx12_state.pso = initial_state;
	}
	CTIL_N(dx12_cmd_unlock)();
	CTIL_N(dx12_poll_debug_messages)("CommandList::Reset");
	return (int32_t)hr;
}

void CTIL_N(host_dx12_command_queue_execute_command_lists)(uint64_t queue, uint32_t count, uint64_t cmd_lists)
{
	ID3D12CommandQueue *q = (ID3D12CommandQueue *)(uintptr_t)queue;
	const uint64_t *handles = (const uint64_t *)(uintptr_t)cmd_lists;
	ID3D12CommandList *lists[32];
	uint32_t i;
	if (!q || !handles || count == 0 || count > 32)
		return;
	for (i = 0; i < count; i++)
		lists[i] = (ID3D12CommandList *)(uintptr_t)handles[i];
	ID3D12CommandQueue_ExecuteCommandLists(q, count, lists);
	CTIL_N(dx12_poll_debug_messages)("ExecuteCommandLists");
}

uint64_t CTIL_N(host_dx12_create_fence)(uint64_t device, uint64_t initial_value, uint32_t flags)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	ID3D12Fence *f = NULL;
	HRESULT hr;
	if (!dev)
		return 0;
	hr = ID3D12Device_CreateFence(dev, initial_value, (D3D12_FENCE_FLAGS)flags, &IID_ID3D12Fence, (void **)&f);
	CTIL_N(dx12_poll_debug_messages)("CreateFence");
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)f : 0;
}

int32_t CTIL_N(host_dx12_command_queue_signal)(uint64_t queue, uint64_t fence, uint64_t value)
{
	ID3D12CommandQueue *q = (ID3D12CommandQueue *)(uintptr_t)queue;
	ID3D12Fence *f = (ID3D12Fence *)(uintptr_t)fence;
	HRESULT hr;
	if (!q || !f)
		return -1;
	hr = ID3D12CommandQueue_Signal(q, f, value);
	CTIL_N(dx12_poll_debug_messages)("CommandQueue::Signal");
	return (int32_t)hr;
}

int32_t CTIL_N(host_dx12_fence_wait)(uint64_t fence, uint64_t value)
{
	ID3D12Fence *f = (ID3D12Fence *)(uintptr_t)fence;
	HANDLE ev;
	HRESULT hr;
	if (!f)
		return -1;
	if (ID3D12Fence_GetCompletedValue(f) >= value)
		return 0;
	ev = CreateEventA(NULL, FALSE, FALSE, NULL);
	if (!ev)
		return -1;
	hr = ID3D12Fence_SetEventOnCompletion(f, value, ev);
	if (SUCCEEDED(hr))
		WaitForSingleObject(ev, INFINITE);
	CloseHandle(ev);
	CTIL_N(dx12_poll_debug_messages)("Fence::SetEventOnCompletion");
	return SUCCEEDED(hr) ? 0 : (int32_t)hr;
}

uint64_t CTIL_N(host_dx12_fence_get_completed_value)(uint64_t fence)
{
	ID3D12Fence *f = (ID3D12Fence *)(uintptr_t)fence;
	return f ? ID3D12Fence_GetCompletedValue(f) : 0;
}

/* ---- Heaps, resources, descriptor heaps, views ------------------------------------------------- */

uint64_t CTIL_N(host_dx12_create_descriptor_heap)(uint64_t device, uint32_t type, uint32_t num_descriptors,
	uint32_t flags)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	D3D12_DESCRIPTOR_HEAP_DESC hd;
	ID3D12DescriptorHeap *heap = NULL;
	HRESULT hr;
	if (!dev)
		return 0;
	memset(&hd, 0, sizeof hd);
	hd.Type = (D3D12_DESCRIPTOR_HEAP_TYPE)type;
	hd.NumDescriptors = num_descriptors;
	hd.Flags = (D3D12_DESCRIPTOR_HEAP_FLAGS)flags;
	hr = ID3D12Device_CreateDescriptorHeap(dev, &hd, &IID_ID3D12DescriptorHeap, (void **)&heap);
	CTIL_N(dx12_poll_debug_messages)("CreateDescriptorHeap");
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)heap : 0;
}

uint32_t CTIL_N(host_dx12_get_descriptor_handle_increment_size)(uint64_t device, uint32_t type)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	if (!dev)
		return 0;
	return (uint32_t)ID3D12Device_GetDescriptorHandleIncrementSize(dev, (D3D12_DESCRIPTOR_HEAP_TYPE)type);
}

uint64_t CTIL_N(host_dx12_descriptor_heap_cpu_start)(uint64_t heap)
{
	ID3D12DescriptorHeap *h = (ID3D12DescriptorHeap *)(uintptr_t)heap;
	D3D12_CPU_DESCRIPTOR_HANDLE cpu;
	if (!h)
		return 0;
	cpu = ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(h);
	return (uint64_t)cpu.ptr;
}

uint64_t CTIL_N(host_dx12_descriptor_heap_gpu_start)(uint64_t heap)
{
	ID3D12DescriptorHeap *h = (ID3D12DescriptorHeap *)(uintptr_t)heap;
	D3D12_GPU_DESCRIPTOR_HANDLE gpu;
	if (!h)
		return 0;
	gpu = ID3D12DescriptorHeap_GetGPUDescriptorHandleForHeapStart(h);
	return (uint64_t)gpu.ptr;
}

uint64_t CTIL_N(host_dx12_create_heap)(uint64_t device, uint64_t size, uint32_t heap_type, uint32_t flags)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	D3D12_HEAP_DESC hd;
	ID3D12Heap *heap = NULL;
	HRESULT hr;
	if (!dev)
		return 0;
	memset(&hd, 0, sizeof hd);
	hd.SizeInBytes = size;
	hd.Properties.Type = (D3D12_HEAP_TYPE)heap_type;
	hd.Properties.CreationNodeMask = 1;
	hd.Properties.VisibleNodeMask = 1;
	hd.Alignment = D3D12_DEFAULT_RESOURCE_PLACEMENT_ALIGNMENT;
	hd.Flags = (D3D12_HEAP_FLAGS)flags;
	hr = ID3D12Device_CreateHeap(dev, &hd, &IID_ID3D12Heap, (void **)&heap);
	CTIL_N(dx12_poll_debug_messages)("CreateHeap");
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)heap : 0;
}

uint64_t CTIL_N(host_dx12_create_committed_buffer)(uint64_t device, uint32_t heap_type, uint64_t size, uint32_t flags,
	uint32_t initial_state)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	D3D12_HEAP_PROPERTIES hp;
	D3D12_RESOURCE_DESC rd;
	ID3D12Resource *res = NULL;
	HRESULT hr;
	if (!dev || size == 0)
		return 0;
	memset(&hp, 0, sizeof hp);
	hp.Type = (D3D12_HEAP_TYPE)heap_type;
	hp.CreationNodeMask = 1;
	hp.VisibleNodeMask = 1;
	memset(&rd, 0, sizeof rd);
	rd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
	rd.Width = size;
	rd.Height = 1;
	rd.DepthOrArraySize = 1;
	rd.MipLevels = 1;
	rd.Format = DXGI_FORMAT_UNKNOWN;
	rd.SampleDesc.Count = 1;
	rd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
	rd.Flags = (D3D12_RESOURCE_FLAGS)flags;
	hr = ID3D12Device_CreateCommittedResource(dev, &hp, D3D12_HEAP_FLAG_NONE, &rd,
						  (D3D12_RESOURCE_STATES)initial_state, NULL, &IID_ID3D12Resource,
						  (void **)&res);
	CTIL_N(dx12_poll_debug_messages)("CreateCommittedResource(Buffer)");
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)res : 0;
}

uint64_t CTIL_N(host_dx12_create_committed_texture_2d_shared)(uint64_t device, uint32_t heap_type, uint32_t heap_flags,
	uint32_t width, uint32_t height, uint32_t array_size, uint32_t mip_levels, uint32_t format, uint32_t flags,
	uint32_t initial_state, uint64_t p_clear_value)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	D3D12_HEAP_PROPERTIES hp;
	D3D12_RESOURCE_DESC rd;
	D3D12_CLEAR_VALUE cv;
	const D3D12_CLEAR_VALUE *pcv = NULL;
	ID3D12Resource *res = NULL;
	HRESULT hr;
	if (!dev || width == 0 || height == 0)
		return 0;
	memset(&hp, 0, sizeof hp);
	hp.Type = (D3D12_HEAP_TYPE)heap_type;
	hp.CreationNodeMask = 1;
	hp.VisibleNodeMask = 1;
	memset(&rd, 0, sizeof rd);
	rd.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
	rd.Width = width;
	rd.Height = height;
	rd.DepthOrArraySize = (UINT16)(array_size ? array_size : 1);
	rd.MipLevels = (UINT16)(mip_levels ? mip_levels : 1);
	rd.Format = (DXGI_FORMAT)format;
	rd.SampleDesc.Count = 1;
	rd.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
	rd.Flags = (D3D12_RESOURCE_FLAGS)flags;
	if (p_clear_value) {
		const Dx12ClearValue *in_cv = (const Dx12ClearValue *)(uintptr_t)p_clear_value;
		memset(&cv, 0, sizeof cv);
		cv.Format = (DXGI_FORMAT)in_cv->format;
		if (in_cv->is_depth) {
			cv.DepthStencil.Depth = in_cv->depth;
			cv.DepthStencil.Stencil = in_cv->stencil;
		} else {
			memcpy(cv.Color, in_cv->color, sizeof cv.Color);
		}
		pcv = &cv;
	}
	hr = ID3D12Device_CreateCommittedResource(dev, &hp, (D3D12_HEAP_FLAGS)heap_flags, &rd,
						  (D3D12_RESOURCE_STATES)initial_state, pcv, &IID_ID3D12Resource,
						  (void **)&res);
	CTIL_N(dx12_poll_debug_messages)("CreateCommittedResource(Texture2DShared)");
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)res : 0;
}

uint64_t CTIL_N(host_dx12_create_committed_texture_2d)(uint64_t device, uint32_t heap_type, uint32_t width,
	uint32_t height, uint32_t array_size, uint32_t mip_levels, uint32_t format, uint32_t flags,
	uint32_t initial_state, uint64_t p_clear_value)
{
	return CTIL_N(host_dx12_create_committed_texture_2d_shared)(device, heap_type, D3D12_HEAP_FLAG_NONE, width,
								    height, array_size, mip_levels, format, flags,
								    initial_state, p_clear_value);
}

uint64_t CTIL_N(host_dx12_create_shared_handle)(uint64_t device, uint64_t object, uint32_t access)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	ID3D12DeviceChild *child = (ID3D12DeviceChild *)(uintptr_t)object;
	HANDLE h = NULL;
	HRESULT hr;
	if (!dev || !child)
		return 0;
	hr = ID3D12Device_CreateSharedHandle(dev, child, NULL, access ? (DWORD)access : (DWORD)GENERIC_ALL, NULL, &h);
	CTIL_N(dx12_poll_debug_messages)("CreateSharedHandle");
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)h : 0;
}

uint64_t CTIL_N(host_dx12_open_shared_handle)(uint64_t device, uint64_t nt_handle, uint32_t kind)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	const IID *iid = &IID_ID3D12Resource;
	void *obj = NULL;
	HRESULT hr;
	if (!dev || !nt_handle)
		return 0;
	if (kind == DX12_SHARED_KIND_HEAP)
		iid = &IID_ID3D12Heap;
	else if (kind == DX12_SHARED_KIND_FENCE)
		iid = &IID_ID3D12Fence;
	hr = ID3D12Device_OpenSharedHandle(dev, (HANDLE)(uintptr_t)nt_handle, iid, &obj);
	CTIL_N(dx12_poll_debug_messages)("OpenSharedHandle");
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)obj : 0;
}

int32_t CTIL_N(host_dx12_close_shared_handle)(uint64_t nt_handle)
{
	if (!nt_handle)
		return -1;
	return CloseHandle((HANDLE)(uintptr_t)nt_handle) ? 0 : -1;
}

uint64_t CTIL_N(host_dx12_resource_gpu_virtual_address)(uint64_t resource)
{
	ID3D12Resource *res = (ID3D12Resource *)(uintptr_t)resource;
	return res ? (uint64_t)ID3D12Resource_GetGPUVirtualAddress(res) : 0;
}

uint64_t CTIL_N(host_dx12_resource_map)(uint64_t resource, uint32_t subresource)
{
	ID3D12Resource *res = (ID3D12Resource *)(uintptr_t)resource;
	void *ptr = NULL;
	HRESULT hr;
	if (!res)
		return 0;
	hr = ID3D12Resource_Map(res, subresource, NULL, &ptr);
	CTIL_N(dx12_poll_debug_messages)("Resource::Map");
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)ptr : 0;
}

void CTIL_N(host_dx12_resource_unmap)(uint64_t resource, uint32_t subresource)
{
	ID3D12Resource *res = (ID3D12Resource *)(uintptr_t)resource;
	if (res)
		ID3D12Resource_Unmap(res, subresource, NULL);
}

void CTIL_N(host_dx12_create_render_target_view)(uint64_t device, uint64_t resource, uint64_t p_desc,
	uint64_t cpu_handle)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	ID3D12Resource *res = (ID3D12Resource *)(uintptr_t)resource;
	D3D12_CPU_DESCRIPTOR_HANDLE h;
	if (!dev)
		return;
	h.ptr = (SIZE_T)cpu_handle;
	ID3D12Device_CreateRenderTargetView(dev, res, (const D3D12_RENDER_TARGET_VIEW_DESC *)(uintptr_t)p_desc, h);
	CTIL_N(dx12_poll_debug_messages)("CreateRenderTargetView");
}

void CTIL_N(host_dx12_create_depth_stencil_view)(uint64_t device, uint64_t resource, uint64_t p_desc,
	uint64_t cpu_handle)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	ID3D12Resource *res = (ID3D12Resource *)(uintptr_t)resource;
	D3D12_CPU_DESCRIPTOR_HANDLE h;
	if (!dev)
		return;
	h.ptr = (SIZE_T)cpu_handle;
	ID3D12Device_CreateDepthStencilView(dev, res, (const D3D12_DEPTH_STENCIL_VIEW_DESC *)(uintptr_t)p_desc, h);
	CTIL_N(dx12_poll_debug_messages)("CreateDepthStencilView");
}

void CTIL_N(host_dx12_create_shader_resource_view)(uint64_t device, uint64_t resource, uint64_t p_desc,
	uint64_t cpu_handle)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	ID3D12Resource *res = (ID3D12Resource *)(uintptr_t)resource;
	D3D12_CPU_DESCRIPTOR_HANDLE h;
	if (!dev)
		return;
	h.ptr = (SIZE_T)cpu_handle;
	ID3D12Device_CreateShaderResourceView(dev, res, (const D3D12_SHADER_RESOURCE_VIEW_DESC *)(uintptr_t)p_desc, h);
	CTIL_N(dx12_poll_debug_messages)("CreateShaderResourceView");
}

void CTIL_N(host_dx12_create_constant_buffer_view)(uint64_t device, uint64_t gpu_va, uint32_t size,
	uint64_t cpu_handle)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	D3D12_CONSTANT_BUFFER_VIEW_DESC cbv;
	D3D12_CPU_DESCRIPTOR_HANDLE h;
	if (!dev)
		return;
	cbv.BufferLocation = gpu_va;
	cbv.SizeInBytes = (size + 255u) & ~255u;
	h.ptr = (SIZE_T)cpu_handle;
	ID3D12Device_CreateConstantBufferView(dev, &cbv, h);
	CTIL_N(dx12_poll_debug_messages)("CreateConstantBufferView");
}

void CTIL_N(host_dx12_create_unordered_access_view)(uint64_t device, uint64_t resource, uint64_t p_desc,
	uint64_t cpu_handle)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	ID3D12Resource *res = (ID3D12Resource *)(uintptr_t)resource;
	D3D12_CPU_DESCRIPTOR_HANDLE h;
	if (!dev)
		return;
	h.ptr = (SIZE_T)cpu_handle;
	ID3D12Device_CreateUnorderedAccessView(dev, res, NULL,
					       (const D3D12_UNORDERED_ACCESS_VIEW_DESC *)(uintptr_t)p_desc, h);
	CTIL_N(dx12_poll_debug_messages)("CreateUnorderedAccessView");
}

void CTIL_N(host_dx12_create_sampler)(uint64_t device, uint64_t p_desc, uint64_t cpu_handle)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	const Dx12SamplerDesc *in_sd = (const Dx12SamplerDesc *)(uintptr_t)p_desc;
	D3D12_SAMPLER_DESC sd;
	D3D12_CPU_DESCRIPTOR_HANDLE h;
	if (!dev || !in_sd)
		return;
	memset(&sd, 0, sizeof sd);
	sd.Filter = (D3D12_FILTER)in_sd->filter;
	sd.AddressU = in_sd->address_u ? (D3D12_TEXTURE_ADDRESS_MODE)in_sd->address_u : D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
	sd.AddressV = in_sd->address_v ? (D3D12_TEXTURE_ADDRESS_MODE)in_sd->address_v : D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
	sd.AddressW = in_sd->address_w ? (D3D12_TEXTURE_ADDRESS_MODE)in_sd->address_w : D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
	sd.MipLODBias = in_sd->mip_lod_bias;
	sd.MaxAnisotropy = in_sd->max_anisotropy ? in_sd->max_anisotropy : 1u;
	sd.ComparisonFunc =
		in_sd->comparison_func ? (D3D12_COMPARISON_FUNC)in_sd->comparison_func : D3D12_COMPARISON_FUNC_NEVER;
	memcpy(sd.BorderColor, in_sd->border_color, sizeof sd.BorderColor);
	sd.MinLOD = in_sd->min_lod;
	sd.MaxLOD = in_sd->max_lod > 0.0f ? in_sd->max_lod : D3D12_FLOAT32_MAX;
	h.ptr = (SIZE_T)cpu_handle;
	ID3D12Device_CreateSampler(dev, &sd, h);
	CTIL_N(dx12_poll_debug_messages)("CreateSampler");
}

/* ---- Root signatures & pipeline states --------------------------------------------------------- */

uint64_t CTIL_N(host_dx12_create_root_signature_blob)(uint64_t device, uint64_t blob, uint64_t blob_bytes)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	ID3D12RootSignature *rs = NULL;
	HRESULT hr;
	if (!dev || !blob || blob_bytes == 0)
		return 0;
	hr = ID3D12Device_CreateRootSignature(dev, 0, (const void *)(uintptr_t)blob, (SIZE_T)blob_bytes,
					      &IID_ID3D12RootSignature, (void **)&rs);
	CTIL_N(dx12_poll_debug_messages)("CreateRootSignature");
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)rs : 0;
}

uint64_t CTIL_N(host_dx12_create_root_signature)(uint64_t device, uint64_t p_desc)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	const Dx12RootSignatureDesc *in_rs = (const Dx12RootSignatureDesc *)(uintptr_t)p_desc;
	D3D12_ROOT_PARAMETER params[64];
	D3D12_DESCRIPTOR_RANGE ranges[64];
	D3D12_STATIC_SAMPLER_DESC samplers[16];
	D3D12_ROOT_SIGNATURE_DESC rs_desc;
	ID3DBlob *sig_blob = NULL;
	ID3DBlob *err_blob = NULL;
	ID3D12RootSignature *rs = NULL;
	uint32_t i, j, r_used = 0;
	HRESULT hr;

	if (!dev || !in_rs || in_rs->num_parameters > 64 || in_rs->num_static_samplers > 16)
		return 0;
	memset(params, 0, sizeof params);
	memset(ranges, 0, sizeof ranges);
	memset(samplers, 0, sizeof samplers);

	for (i = 0; i < in_rs->num_parameters; i++) {
		const Dx12RootParamDesc *src = &in_rs->parameters[i];
		D3D12_ROOT_PARAMETER *dst = &params[i];
		dst->ParameterType = (D3D12_ROOT_PARAMETER_TYPE)src->parameter_type;
		dst->ShaderVisibility = (D3D12_SHADER_VISIBILITY)src->shader_visibility;
		if (src->parameter_type == DX12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE) {
			if (r_used + src->num_ranges > 64)
				return 0;
			dst->DescriptorTable.NumDescriptorRanges = src->num_ranges;
			dst->DescriptorTable.pDescriptorRanges = &ranges[r_used];
			for (j = 0; j < src->num_ranges; j++) {
				ranges[r_used].RangeType = (D3D12_DESCRIPTOR_RANGE_TYPE)src->ranges[j].range_type;
				ranges[r_used].NumDescriptors = src->ranges[j].num_descriptors;
				ranges[r_used].BaseShaderRegister = src->ranges[j].base_shader_register;
				ranges[r_used].RegisterSpace = src->ranges[j].register_space;
				ranges[r_used].OffsetInDescriptorsFromTableStart =
					src->ranges[j].offset_from_table_start;
				r_used++;
			}
		} else if (src->parameter_type == DX12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS) {
			dst->Constants.ShaderRegister = src->shader_register;
			dst->Constants.RegisterSpace = src->register_space;
			dst->Constants.Num32BitValues = src->num_32bit_values;
		} else {
			dst->Descriptor.ShaderRegister = src->shader_register;
			dst->Descriptor.RegisterSpace = src->register_space;
		}
	}

	for (i = 0; i < in_rs->num_static_samplers; i++) {
		const Dx12StaticSamplerDesc *src = &in_rs->static_samplers[i];
		D3D12_STATIC_SAMPLER_DESC *dst = &samplers[i];
		dst->Filter = (D3D12_FILTER)src->filter;
		dst->AddressU =
			src->address_u ? (D3D12_TEXTURE_ADDRESS_MODE)src->address_u : D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
		dst->AddressV =
			src->address_v ? (D3D12_TEXTURE_ADDRESS_MODE)src->address_v : D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
		dst->AddressW =
			src->address_w ? (D3D12_TEXTURE_ADDRESS_MODE)src->address_w : D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
		dst->MipLODBias = src->mip_lod_bias;
		dst->MaxAnisotropy = src->max_anisotropy ? src->max_anisotropy : 1u;
		dst->ComparisonFunc =
			src->comparison_func ? (D3D12_COMPARISON_FUNC)src->comparison_func : D3D12_COMPARISON_FUNC_NEVER;
		dst->BorderColor = (D3D12_STATIC_BORDER_COLOR)src->border_color;
		dst->MinLOD = src->min_lod;
		dst->MaxLOD = src->max_lod > 0.0f ? src->max_lod : D3D12_FLOAT32_MAX;
		dst->ShaderRegister = src->shader_register;
		dst->RegisterSpace = src->register_space;
		dst->ShaderVisibility = (D3D12_SHADER_VISIBILITY)src->shader_visibility;
	}

	memset(&rs_desc, 0, sizeof rs_desc);
	rs_desc.NumParameters = in_rs->num_parameters;
	rs_desc.pParameters = in_rs->num_parameters ? params : NULL;
	rs_desc.NumStaticSamplers = in_rs->num_static_samplers;
	rs_desc.pStaticSamplers = in_rs->num_static_samplers ? samplers : NULL;
	rs_desc.Flags = (D3D12_ROOT_SIGNATURE_FLAGS)in_rs->flags;

	hr = D3D12SerializeRootSignature(&rs_desc, D3D_ROOT_SIGNATURE_VERSION_1_0, &sig_blob, &err_blob);
	if (FAILED(hr) || !sig_blob) {
		fprintf(stderr, CTIL_NAME ": D3D12SerializeRootSignature failed (0x%08lX): %s\n", (unsigned long)hr,
			err_blob ? (const char *)ID3D10Blob_GetBufferPointer(err_blob) : "(no message)");
		if (err_blob)
			ID3D10Blob_Release(err_blob);
		if (sig_blob)
			ID3D10Blob_Release(sig_blob);
		return 0;
	}
	if (err_blob)
		ID3D10Blob_Release(err_blob);

	hr = ID3D12Device_CreateRootSignature(dev, 0, ID3D10Blob_GetBufferPointer(sig_blob),
					      ID3D10Blob_GetBufferSize(sig_blob), &IID_ID3D12RootSignature,
					      (void **)&rs);
	ID3D10Blob_Release(sig_blob);
	CTIL_N(dx12_poll_debug_messages)("CreateRootSignature");
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)rs : 0;
}

static uint64_t dx12_fnv1a(uint64_t h, const void *data, size_t n)
{
	const uint8_t *p = (const uint8_t *)data;
	size_t i;
	for (i = 0; i < n; i++)
		h = (h ^ (uint64_t)p[i]) * 0x100000001B3ull;
	return h;
}

static void dx12_pso_key_from_desc(const D3D12_GRAPHICS_PIPELINE_STATE_DESC *d, wchar_t out[24])
{
	uint64_t h = 0xCBF29CE484222325ull;
	uint32_t i;
	char buf[24];
	int len;
	h = dx12_fnv1a(h, &d->BlendState, sizeof d->BlendState);
	h = dx12_fnv1a(h, &d->SampleMask, sizeof d->SampleMask);
	h = dx12_fnv1a(h, &d->RasterizerState, sizeof d->RasterizerState);
	h = dx12_fnv1a(h, &d->DepthStencilState, sizeof d->DepthStencilState);
	h = dx12_fnv1a(h, &d->PrimitiveTopologyType, sizeof d->PrimitiveTopologyType);
	h = dx12_fnv1a(h, &d->NumRenderTargets, sizeof d->NumRenderTargets);
	h = dx12_fnv1a(h, d->RTVFormats, sizeof d->RTVFormats);
	h = dx12_fnv1a(h, &d->DSVFormat, sizeof d->DSVFormat);
	h = dx12_fnv1a(h, &d->SampleDesc, sizeof d->SampleDesc);
	h = dx12_fnv1a(h, &d->InputLayout.NumElements, sizeof d->InputLayout.NumElements);
	for (i = 0; i < d->InputLayout.NumElements; i++) {
		const D3D12_INPUT_ELEMENT_DESC *el = &d->InputLayout.pInputElementDescs[i];
		if (el->SemanticName)
			h = dx12_fnv1a(h, el->SemanticName, strlen(el->SemanticName) + 1);
		h = dx12_fnv1a(h, &el->SemanticIndex, sizeof el->SemanticIndex);
		h = dx12_fnv1a(h, &el->Format, sizeof el->Format);
		h = dx12_fnv1a(h, &el->InputSlot, sizeof el->InputSlot);
		h = dx12_fnv1a(h, &el->AlignedByteOffset, sizeof el->AlignedByteOffset);
		h = dx12_fnv1a(h, &el->InputSlotClass, sizeof el->InputSlotClass);
		h = dx12_fnv1a(h, &el->InstanceDataStepRate, sizeof el->InstanceDataStepRate);
	}
	h = dx12_fnv1a(h, &d->VS.BytecodeLength, sizeof d->VS.BytecodeLength);
	if (d->VS.pShaderBytecode && d->VS.BytecodeLength > 0)
		h = dx12_fnv1a(h, d->VS.pShaderBytecode, (size_t)d->VS.BytecodeLength);
	h = dx12_fnv1a(h, &d->PS.BytecodeLength, sizeof d->PS.BytecodeLength);
	if (d->PS.pShaderBytecode && d->PS.BytecodeLength > 0)
		h = dx12_fnv1a(h, d->PS.pShaderBytecode, (size_t)d->PS.BytecodeLength);
	len = snprintf(buf, sizeof buf, "g%016llx", (unsigned long long)h);
	if (len < 0)
		len = 0;
	if (len > 23)
		len = 23;
	for (i = 0; i < (uint32_t)len; i++)
		out[i] = (wchar_t)(unsigned char)buf[i];
	out[len] = L'\0';
}

static uint32_t dx12_read_u32_le(const uint8_t *p)
{
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static int dx12_ascii_ieq(const char *a, const char *b)
{
	if (!a || !b)
		return 0;
	for (;;) {
		unsigned char ca = (unsigned char)*a++;
		unsigned char cb = (unsigned char)*b++;
		if (ca >= 'A' && ca <= 'Z')
			ca = (unsigned char)(ca + ('a' - 'A'));
		if (cb >= 'A' && cb <= 'Z')
			cb = (unsigned char)(cb + ('a' - 'A'));
		if (ca != cb)
			return 0;
		if (ca == 0)
			return 1;
	}
}

uint32_t CTIL_N(dx12_trim_rtv_formats)(const uint32_t *src, uint32_t count, DXGI_FORMAT dst[8])
{
	uint32_t i, n = count < 8u ? count : 8u, active = 0u;
	for (i = 0; i < 8u; i++)
		dst[i] = DXGI_FORMAT_UNKNOWN;
	if (!src)
		return 0u;
	for (i = 0; i < n; i++) {
		dst[i] = (DXGI_FORMAT)src[i];
		if (dst[i] != DXGI_FORMAT_UNKNOWN)
			active = i + 1u;
	}
	return active;
}

uint32_t CTIL_N(dx12_complete_input_layout)(const void *vs_bc, uint64_t vs_sz,
	D3D12_INPUT_ELEMENT_DESC elems[32], uint32_t num_elems, char names[32][32])
{
	const uint8_t *b = (const uint8_t *)vs_bc;
	uint32_t chunk_count, ci;
	if (!b || vs_sz < 32u || memcmp(b, "DXBC", 4) != 0)
		return num_elems;
	chunk_count = dx12_read_u32_le(b + 28u);
	if (chunk_count > 64u || 32u + (uint64_t)chunk_count * 4u > vs_sz)
		return num_elems;
	for (ci = 0; ci < chunk_count; ci++) {
		uint32_t off = dx12_read_u32_le(b + 32u + (size_t)ci * 4u);
		uint32_t csz, elem_count, rec_sz, k;
		const uint8_t *data;
		int is_isg1;
		if ((uint64_t)off + 8u > vs_sz)
			continue;
		is_isg1 = (memcmp(b + off, "ISG1", 4) == 0);
		if (!is_isg1 && memcmp(b + off, "ISGN", 4) != 0)
			continue;
		csz = dx12_read_u32_le(b + off + 4u);
		if (csz < 8u || (uint64_t)off + 8u + (uint64_t)csz > vs_sz)
			continue;
		data = b + off + 8u;
		elem_count = dx12_read_u32_le(data);
		rec_sz = is_isg1 ? 32u : 24u;
		if (elem_count > 64u || 8u + (uint64_t)elem_count * rec_sz > csz)
			continue;
		for (k = 0; k < elem_count && num_elems < 32u; k++) {
			const uint8_t *rec = data + 8u + (size_t)k * rec_sz;
			uint32_t name_off = dx12_read_u32_le(rec + (is_isg1 ? 4u : 0u));
			uint32_t sem_idx = dx12_read_u32_le(rec + (is_isg1 ? 8u : 4u));
			uint32_t sysval = dx12_read_u32_le(rec + (is_isg1 ? 12u : 8u));
			uint32_t comp_ty = dx12_read_u32_le(rec + (is_isg1 ? 16u : 12u));
			char sem_buf[32];
			uint32_t nlen = 0, ei;
			int found = 0;
			if (sysval != 0u || name_off >= csz)
				continue;
			while (name_off + nlen < csz && nlen < 31u && data[name_off + nlen] != 0) {
				sem_buf[nlen] = (char)data[name_off + nlen];
				nlen++;
			}
			sem_buf[nlen] = 0;
			if (nlen == 0u)
				continue;
			for (ei = 0; ei < num_elems; ei++) {
				if (elems[ei].SemanticIndex == sem_idx &&
				    dx12_ascii_ieq(elems[ei].SemanticName, sem_buf)) {
					found = 1;
					break;
				}
			}
			if (found)
				continue;
			memcpy(names[num_elems], sem_buf, (size_t)nlen + 1u);
			elems[num_elems].SemanticName = names[num_elems];
			elems[num_elems].SemanticIndex = sem_idx;
			elems[num_elems].Format =
				(comp_ty == 1u) ? DXGI_FORMAT_R32G32B32A32_UINT
						: ((comp_ty == 2u) ? DXGI_FORMAT_R32G32B32A32_SINT
								   : DXGI_FORMAT_R32G32B32A32_FLOAT);
			elems[num_elems].InputSlot = 0u;
			elems[num_elems].AlignedByteOffset = 0u;
			elems[num_elems].InputSlotClass = D3D12_INPUT_CLASSIFICATION_PER_VERTEX_DATA;
			elems[num_elems].InstanceDataStepRate = 0u;
			num_elems++;
		}
		break;
	}
	return num_elems;
}

uint64_t CTIL_N(host_dx12_create_graphics_pipeline_state)(uint64_t device, uint64_t p_desc)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	const Dx12GraphicsPipelineDesc *d = (const Dx12GraphicsPipelineDesc *)(uintptr_t)p_desc;
	D3D12_GRAPHICS_PIPELINE_STATE_DESC pso_desc;
	D3D12_INPUT_ELEMENT_DESC elems[32];
	char extra_sem_names[32][32];
	ID3D12PipelineState *pso = NULL;
	void *owned_vs = NULL, *owned_ps = NULL;
	uint32_t i, num_elems = 0;
	HRESULT hr;

	if (!dev || !d || d->num_input_elements > 32)
		return 0;
	memset(&pso_desc, 0, sizeof pso_desc);
	pso_desc.pRootSignature = (ID3D12RootSignature *)(uintptr_t)d->root_signature;
	pso_desc.VS.pShaderBytecode = dx12_prepare_dxil(d->vs_bytecode, d->vs_size, &owned_vs);
	pso_desc.VS.BytecodeLength = (SIZE_T)d->vs_size;
	pso_desc.PS.pShaderBytecode = dx12_prepare_dxil(d->ps_bytecode, d->ps_size, &owned_ps);
	pso_desc.PS.BytecodeLength = (SIZE_T)d->ps_size;

	if (d->num_input_elements > 0 && d->input_elements) {
		for (i = 0; i < d->num_input_elements; i++) {
			elems[i].SemanticName =
				d->input_elements[i].semantic_name ? d->input_elements[i].semantic_name : "TEXCOORD";
			elems[i].SemanticIndex = d->input_elements[i].semantic_index;
			elems[i].Format = (DXGI_FORMAT)d->input_elements[i].format;
			elems[i].InputSlot = d->input_elements[i].input_slot;
			elems[i].AlignedByteOffset = d->input_elements[i].aligned_byte_offset;
			elems[i].InputSlotClass = (D3D12_INPUT_CLASSIFICATION)d->input_elements[i].input_slot_class;
			elems[i].InstanceDataStepRate = d->input_elements[i].instance_data_step_rate;
		}
		num_elems = d->num_input_elements;
	}
	num_elems = CTIL_N(dx12_complete_input_layout)(
		pso_desc.VS.pShaderBytecode, (uint64_t)pso_desc.VS.BytecodeLength,
		elems, num_elems, extra_sem_names);
	if (num_elems > 0) {
		pso_desc.InputLayout.pInputElementDescs = elems;
		pso_desc.InputLayout.NumElements = num_elems;
	}

	pso_desc.BlendState.AlphaToCoverageEnable = d->alpha_to_coverage != 0;
	pso_desc.BlendState.IndependentBlendEnable = d->independent_blend != 0;
	for (i = 0; i < 8; i++) {
		const Dx12RtBlendDesc *sb = &d->rt_blend[i];
		D3D12_RENDER_TARGET_BLEND_DESC *db = &pso_desc.BlendState.RenderTarget[i];
		db->BlendEnable = sb->blend_enable != 0;
		db->LogicOpEnable = sb->logic_op_enable != 0;
		db->SrcBlend = sb->src_blend ? (D3D12_BLEND)sb->src_blend : D3D12_BLEND_ONE;
		db->DestBlend = sb->dest_blend ? (D3D12_BLEND)sb->dest_blend : D3D12_BLEND_ZERO;
		db->BlendOp = sb->blend_op ? (D3D12_BLEND_OP)sb->blend_op : D3D12_BLEND_OP_ADD;
		db->SrcBlendAlpha = sb->src_blend_alpha ? (D3D12_BLEND)sb->src_blend_alpha : D3D12_BLEND_ONE;
		db->DestBlendAlpha = sb->dest_blend_alpha ? (D3D12_BLEND)sb->dest_blend_alpha : D3D12_BLEND_ZERO;
		db->BlendOpAlpha = sb->blend_op_alpha ? (D3D12_BLEND_OP)sb->blend_op_alpha : D3D12_BLEND_OP_ADD;
		db->LogicOp = (D3D12_LOGIC_OP)sb->logic_op;
		db->RenderTargetWriteMask = sb->write_mask_none ? 0u : (sb->write_mask ? sb->write_mask : 0x0Fu);
	}

	pso_desc.SampleMask = d->sample_mask ? d->sample_mask : 0xFFFFFFFFu;
	pso_desc.RasterizerState.FillMode = d->fill_mode ? (D3D12_FILL_MODE)d->fill_mode : D3D12_FILL_MODE_SOLID;
	pso_desc.RasterizerState.CullMode = d->cull_mode ? (D3D12_CULL_MODE)d->cull_mode : D3D12_CULL_MODE_NONE;
	pso_desc.RasterizerState.FrontCounterClockwise = d->front_ccw != 0;
	pso_desc.RasterizerState.DepthBias = d->depth_bias;
	pso_desc.RasterizerState.DepthBiasClamp = d->depth_bias_clamp;
	pso_desc.RasterizerState.SlopeScaledDepthBias = d->slope_scaled_depth_bias;
	pso_desc.RasterizerState.DepthClipEnable = d->depth_clip_disable == 0;
	pso_desc.RasterizerState.ConservativeRaster = D3D12_CONSERVATIVE_RASTERIZATION_MODE_OFF;

	pso_desc.DepthStencilState.DepthEnable = d->depth_enable != 0;
	pso_desc.DepthStencilState.DepthWriteMask =
		d->depth_write ? D3D12_DEPTH_WRITE_MASK_ALL : D3D12_DEPTH_WRITE_MASK_ZERO;
	pso_desc.DepthStencilState.DepthFunc =
		d->depth_func ? (D3D12_COMPARISON_FUNC)d->depth_func : D3D12_COMPARISON_FUNC_LESS;
	pso_desc.DepthStencilState.StencilEnable = d->stencil_enable != 0;
	pso_desc.DepthStencilState.StencilReadMask =
		d->stencil_read_mask_zero ? 0u : (d->stencil_read_mask ? d->stencil_read_mask : 0xFFu);
	pso_desc.DepthStencilState.StencilWriteMask =
		d->stencil_write_mask_zero ? 0u : (d->stencil_write_mask ? d->stencil_write_mask : 0xFFu);
	pso_desc.DepthStencilState.FrontFace.StencilFailOp =
		d->front_face.stencil_fail_op ? (D3D12_STENCIL_OP)d->front_face.stencil_fail_op
					      : D3D12_STENCIL_OP_KEEP;
	pso_desc.DepthStencilState.FrontFace.StencilDepthFailOp =
		d->front_face.stencil_depth_fail_op ? (D3D12_STENCIL_OP)d->front_face.stencil_depth_fail_op
						    : D3D12_STENCIL_OP_KEEP;
	pso_desc.DepthStencilState.FrontFace.StencilPassOp =
		d->front_face.stencil_pass_op ? (D3D12_STENCIL_OP)d->front_face.stencil_pass_op
					      : D3D12_STENCIL_OP_KEEP;
	pso_desc.DepthStencilState.FrontFace.StencilFunc =
		d->front_face.stencil_func ? (D3D12_COMPARISON_FUNC)d->front_face.stencil_func
					   : D3D12_COMPARISON_FUNC_ALWAYS;
	pso_desc.DepthStencilState.BackFace.StencilFailOp =
		d->back_face.stencil_fail_op ? (D3D12_STENCIL_OP)d->back_face.stencil_fail_op
					     : D3D12_STENCIL_OP_KEEP;
	pso_desc.DepthStencilState.BackFace.StencilDepthFailOp =
		d->back_face.stencil_depth_fail_op ? (D3D12_STENCIL_OP)d->back_face.stencil_depth_fail_op
						   : D3D12_STENCIL_OP_KEEP;
	pso_desc.DepthStencilState.BackFace.StencilPassOp =
		d->back_face.stencil_pass_op ? (D3D12_STENCIL_OP)d->back_face.stencil_pass_op
					     : D3D12_STENCIL_OP_KEEP;
	pso_desc.DepthStencilState.BackFace.StencilFunc =
		d->back_face.stencil_func ? (D3D12_COMPARISON_FUNC)d->back_face.stencil_func
					  : D3D12_COMPARISON_FUNC_ALWAYS;

	pso_desc.PrimitiveTopologyType = d->primitive_topology_type
						 ? (D3D12_PRIMITIVE_TOPOLOGY_TYPE)d->primitive_topology_type
						 : D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
	pso_desc.NumRenderTargets =
		CTIL_N(dx12_trim_rtv_formats)(d->rtv_formats, d->num_render_targets, pso_desc.RTVFormats);
	pso_desc.DSVFormat = (DXGI_FORMAT)d->dsv_format;
	pso_desc.SampleDesc.Count = d->sample_count ? d->sample_count : 1u;
	pso_desc.SampleDesc.Quality = 0;

	{
		ID3D12PipelineLibrary *lib = (dev == CTIL_N(dx12_device)) ? CTIL_N(dx12_pso_lib) : NULL;
		wchar_t pso_key[24];
		hr = E_FAIL;
		if (lib) {
			dx12_pso_key_from_desc(&pso_desc, pso_key);
			hr = ID3D12PipelineLibrary_LoadGraphicsPipeline(
				lib, pso_key, &pso_desc, &IID_ID3D12PipelineState, (void **)&pso);
		}
		if (FAILED(hr) || !pso) {
			hr = ID3D12Device_CreateGraphicsPipelineState(
				dev, &pso_desc, &IID_ID3D12PipelineState, (void **)&pso);
			if (lib && SUCCEEDED(hr) && pso) {
				if (SUCCEEDED(ID3D12PipelineLibrary_StorePipeline(lib, pso_key, pso)))
					CTIL_N(dx12_pso_lib_dirty) = 1;
			}
		}
	}
	free(owned_vs);
	free(owned_ps);
	CTIL_N(dx12_poll_debug_messages)("CreateGraphicsPipelineState");
	if (FAILED(hr))
		fprintf(stderr, CTIL_NAME ": CreateGraphicsPipelineState failed (HRESULT 0x%08lX)\n",
			(unsigned long)hr);
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)pso : 0;
}

uint64_t CTIL_N(host_dx12_create_compute_pipeline_state)(uint64_t device, uint64_t p_desc)
{
	ID3D12Device *dev = (ID3D12Device *)(uintptr_t)device;
	const Dx12ComputePipelineDesc *d = (const Dx12ComputePipelineDesc *)(uintptr_t)p_desc;
	D3D12_COMPUTE_PIPELINE_STATE_DESC cso;
	ID3D12PipelineState *pso = NULL;
	void *owned_cs = NULL;
	HRESULT hr;
	if (!dev || !d)
		return 0;
	memset(&cso, 0, sizeof cso);
	cso.pRootSignature = (ID3D12RootSignature *)(uintptr_t)d->root_signature;
	cso.CS.pShaderBytecode = dx12_prepare_dxil(d->cs_bytecode, d->cs_size, &owned_cs);
	cso.CS.BytecodeLength = (SIZE_T)d->cs_size;
	hr = ID3D12Device_CreateComputePipelineState(dev, &cso, &IID_ID3D12PipelineState, (void **)&pso);
	free(owned_cs);
	CTIL_N(dx12_poll_debug_messages)("CreateComputePipelineState");
	return SUCCEEDED(hr) ? (uint64_t)(uintptr_t)pso : 0;
}

void CTIL_N(host_dx12_release)(uint64_t obj)
{
	if (obj) {
		IUnknown *u = (IUnknown *)(uintptr_t)obj;
		IUnknown_Release(u);
	}
}

/* ---- Command list recording -------------------------------------------------------------------- */

void CTIL_N(host_dx12_cmd_set_pipeline_state)(uint64_t cmd_list, uint64_t pso)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	struct dx12_cmd_state *st;
	if (!cl || !pso)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (g_dx12_state_closed) {
		dx12_note_guard_drop("SetPipelineState", "command list closed");
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	st = dx12_state_for(cmd_list);
	if (st->pso != pso) {
		st->pso = pso;
		ID3D12GraphicsCommandList_SetPipelineState(cl, (ID3D12PipelineState *)(uintptr_t)pso);
	}
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_set_graphics_root_signature)(uint64_t cmd_list, uint64_t root_sig)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	struct dx12_cmd_state *st;
	if (!cl)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (g_dx12_state_closed) {
		dx12_note_guard_drop("SetGraphicsRootSignature", "command list closed");
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	st = dx12_state_for(cmd_list);
	if (!root_sig) {
		st->root_sig = 0;
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	if (st->root_sig != root_sig) {
		st->root_sig = root_sig;
		ID3D12GraphicsCommandList_SetGraphicsRootSignature(cl, (ID3D12RootSignature *)(uintptr_t)root_sig);
	}
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_set_compute_root_signature)(uint64_t cmd_list, uint64_t root_sig)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (!cl)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed)
		ID3D12GraphicsCommandList_SetComputeRootSignature(cl, (ID3D12RootSignature *)(uintptr_t)root_sig);
	else
		dx12_note_guard_drop("SetComputeRootSignature", "command list closed");
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_set_descriptor_heaps)(uint64_t cmd_list, uint32_t count, uint64_t p_heaps)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	const uint64_t *src = (const uint64_t *)(uintptr_t)p_heaps;
	ID3D12DescriptorHeap *heaps[4];
	uint32_t i;
	if (!cl || !src || count == 0 || count > 4)
		return;
	for (i = 0; i < count; i++)
		heaps[i] = (ID3D12DescriptorHeap *)(uintptr_t)src[i];
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed)
		ID3D12GraphicsCommandList_SetDescriptorHeaps(cl, count, heaps);
	else
		dx12_note_guard_drop("SetDescriptorHeaps", "command list closed");
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_set_graphics_root_descriptor_table)(uint64_t cmd_list, uint32_t root_idx,
	uint64_t gpu_handle)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	D3D12_GPU_DESCRIPTOR_HANDLE h;
	if (!cl)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (dx12_cmd_has_graphics_rs(cmd_list)) {
		h.ptr = gpu_handle;
		ID3D12GraphicsCommandList_SetGraphicsRootDescriptorTable(cl, root_idx, h);
	} else {
		dx12_note_guard_drop("SetGraphicsRootDescriptorTable", dx12_rs_drop_reason(cmd_list));
	}
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_set_graphics_root_32bit_constants)(uint64_t cmd_list, uint32_t root_idx, uint32_t count,
	uint64_t p_data, uint32_t dest_offset)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (!cl || !p_data)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (dx12_cmd_has_graphics_rs(cmd_list))
		ID3D12GraphicsCommandList_SetGraphicsRoot32BitConstants(cl, root_idx, count,
									(const void *)(uintptr_t)p_data, dest_offset);
	else
		dx12_note_guard_drop("SetGraphicsRoot32BitConstants", dx12_rs_drop_reason(cmd_list));
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_set_graphics_root_constant_buffer_view)(uint64_t cmd_list, uint32_t root_idx,
	uint64_t gpu_va)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (!cl)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (dx12_cmd_has_graphics_rs(cmd_list))
		ID3D12GraphicsCommandList_SetGraphicsRootConstantBufferView(cl, root_idx, gpu_va);
	else
		dx12_note_guard_drop("SetGraphicsRootConstantBufferView", dx12_rs_drop_reason(cmd_list));
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_set_graphics_root_shader_resource_view)(uint64_t cmd_list, uint32_t root_idx,
	uint64_t gpu_va)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (!cl)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (dx12_cmd_has_graphics_rs(cmd_list))
		ID3D12GraphicsCommandList_SetGraphicsRootShaderResourceView(cl, root_idx, gpu_va);
	else
		dx12_note_guard_drop("SetGraphicsRootShaderResourceView", dx12_rs_drop_reason(cmd_list));
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_set_compute_root_descriptor_table)(uint64_t cmd_list, uint32_t root_idx, uint64_t gpu_handle)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	D3D12_GPU_DESCRIPTOR_HANDLE h;
	if (!cl)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed) {
		h.ptr = gpu_handle;
		ID3D12GraphicsCommandList_SetComputeRootDescriptorTable(cl, root_idx, h);
	} else {
		dx12_note_guard_drop("SetComputeRootDescriptorTable", "command list closed");
	}
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_set_compute_root_32bit_constants)(uint64_t cmd_list, uint32_t root_idx, uint32_t count,
	uint64_t p_data, uint32_t dest_offset)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (!cl || !p_data)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed)
		ID3D12GraphicsCommandList_SetComputeRoot32BitConstants(cl, root_idx, count,
								       (const void *)(uintptr_t)p_data, dest_offset);
	else
		dx12_note_guard_drop("SetComputeRoot32BitConstants", "command list closed");
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_set_compute_root_constant_buffer_view)(uint64_t cmd_list, uint32_t root_idx,
	uint64_t gpu_va)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (!cl)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed)
		ID3D12GraphicsCommandList_SetComputeRootConstantBufferView(cl, root_idx, gpu_va);
	else
		dx12_note_guard_drop("SetComputeRootConstantBufferView", "command list closed");
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_set_compute_root_shader_resource_view)(uint64_t cmd_list, uint32_t root_idx,
	uint64_t gpu_va)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (!cl)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed)
		ID3D12GraphicsCommandList_SetComputeRootShaderResourceView(cl, root_idx, gpu_va);
	else
		dx12_note_guard_drop("SetComputeRootShaderResourceView", "command list closed");
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_set_compute_root_unordered_access_view)(uint64_t cmd_list, uint32_t root_idx,
	uint64_t gpu_va)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (!cl)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed)
		ID3D12GraphicsCommandList_SetComputeRootUnorderedAccessView(cl, root_idx, gpu_va);
	else
		dx12_note_guard_drop("SetComputeRootUnorderedAccessView", "command list closed");
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_rs_set_viewports)(uint64_t cmd_list, uint32_t count, uint64_t p_viewports)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	const D3D12_VIEWPORT *vps = (const D3D12_VIEWPORT *)(uintptr_t)p_viewports;
	struct dx12_cmd_state *st;
	if (!cl || !vps || count == 0)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (g_dx12_state_closed) {
		dx12_note_guard_drop("RSSetViewports", "command list closed");
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	st = dx12_state_for(cmd_list);
	if (count <= DX12_STATE_MAX_VP) {
		size_t bytes = (size_t)count * sizeof *vps;
		if (st->vp_count == count && memcmp(st->vp, vps, bytes) == 0) {
			CTIL_N(dx12_cmd_unlock)();
			return;
		}
		memcpy(st->vp, vps, bytes);
		st->vp_count = count;
	} else {
		st->vp_count = 0;
	}
	ID3D12GraphicsCommandList_RSSetViewports(cl, count, vps);
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_rs_set_scissor_rects)(uint64_t cmd_list, uint32_t count, uint64_t p_rects)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	const D3D12_RECT *rects = (const D3D12_RECT *)(uintptr_t)p_rects;
	struct dx12_cmd_state *st;
	if (!cl || !rects || count == 0)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (g_dx12_state_closed) {
		dx12_note_guard_drop("RSSetScissorRects", "command list closed");
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	st = dx12_state_for(cmd_list);
	if (count <= DX12_STATE_MAX_SC) {
		size_t bytes = (size_t)count * sizeof *rects;
		if (st->sc_count == count && memcmp(st->sc, rects, bytes) == 0) {
			CTIL_N(dx12_cmd_unlock)();
			return;
		}
		memcpy(st->sc, rects, bytes);
		st->sc_count = count;
	} else {
		st->sc_count = 0;
	}
	ID3D12GraphicsCommandList_RSSetScissorRects(cl, count, rects);
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_om_set_render_targets)(uint64_t cmd_list, uint32_t rtv_count, uint64_t p_rtvs,
	uint32_t single_handle, uint64_t p_dsv)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	D3D12_CPU_DESCRIPTOR_HANDLE rtvs[8];
	D3D12_CPU_DESCRIPTOR_HANDLE dsv;
	const D3D12_CPU_DESCRIPTOR_HANDLE *dsv_ptr = NULL;
	const uint64_t *src = (const uint64_t *)(uintptr_t)p_rtvs;
	uint32_t i;
	if (!cl || rtv_count > 8)
		return;
	CTIL_N(dx12_cmd_lock)();
	dsv.ptr = 0;
	if (p_dsv) {
		dsv.ptr = (SIZE_T) * (const uint64_t *)(uintptr_t)p_dsv;
		if (dsv.ptr != 0 && !CTIL_N(dx12p_dsv_handle_live)((uint64_t)dsv.ptr)) {
			dsv.ptr = 0;
			dsv_ptr = NULL;
			dx12_note_guard_drop("OMSetRenderTargets", "stale DSV handle");
		} else if (dsv.ptr != 0) {
			dsv_ptr = &dsv;
		}
	}
	if (!src)
		rtv_count = 0;
	if (single_handle) {
		if (rtv_count > 0) {
			rtvs[0].ptr = (SIZE_T)src[0];
			if (rtvs[0].ptr == 0) {
				rtv_count = 0;
			} else if (!CTIL_N(dx12p_rtv_handle_live)((uint64_t)rtvs[0].ptr)) {
				rtvs[0].ptr = 0;
				rtv_count = 0;
				dx12_note_guard_drop("OMSetRenderTargets", "stale RTV handle");
			}
		}
	} else {
		for (i = 0; i < rtv_count; i++) {
			rtvs[i].ptr = (SIZE_T)src[i];
			if (rtvs[i].ptr != 0 && !CTIL_N(dx12p_rtv_handle_live)((uint64_t)rtvs[i].ptr)) {
				rtvs[i].ptr = 0;
				dx12_note_guard_drop("OMSetRenderTargets", "stale RTV handle");
			}
		}
		while (rtv_count > 0 && rtvs[rtv_count - 1].ptr == 0)
			rtv_count--;
		for (i = 0; i < rtv_count; i++) {
			if (rtvs[i].ptr == 0) {
				D3D12_CPU_DESCRIPTOR_HANDLE null_rtv = dx12_get_null_rtv(cl);
				if (null_rtv.ptr != 0) {
					rtvs[i] = null_rtv;
				} else {
					rtv_count = i;
					break;
				}
			}
		}
	}
	if (!g_dx12_state_closed) {
		CTIL_N(dx12p_flush_barriers_for_cmd)(cl);
		ID3D12GraphicsCommandList_OMSetRenderTargets(cl, rtv_count, rtv_count ? rtvs : NULL,
							     (rtv_count && single_handle != 0), dsv_ptr);
	} else {
		dx12_note_guard_drop("OMSetRenderTargets", "command list closed");
	}
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_om_set_blend_factor)(uint64_t cmd_list, uint64_t p_rgba)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	const FLOAT *rgba = (const FLOAT *)(uintptr_t)p_rgba;
	struct dx12_cmd_state *st;
	if (!cl || !rgba)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (g_dx12_state_closed) {
		dx12_note_guard_drop("OMSetBlendFactor", "command list closed");
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	st = dx12_state_for(cmd_list);
	if (st->blend_valid && memcmp(st->blend, rgba, sizeof st->blend) == 0) {
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	memcpy(st->blend, rgba, sizeof st->blend);
	st->blend_valid = 1;
	ID3D12GraphicsCommandList_OMSetBlendFactor(cl, rgba);
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_om_set_stencil_ref)(uint64_t cmd_list, uint32_t stencil_ref)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	struct dx12_cmd_state *st;
	if (!cl)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (g_dx12_state_closed) {
		dx12_note_guard_drop("OMSetStencilRef", "command list closed");
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	st = dx12_state_for(cmd_list);
	if (st->stencil_valid && st->stencil_ref == stencil_ref) {
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	st->stencil_ref = stencil_ref;
	st->stencil_valid = 1;
	ID3D12GraphicsCommandList_OMSetStencilRef(cl, stencil_ref);
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_ia_set_primitive_topology)(uint64_t cmd_list, uint32_t topology)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	struct dx12_cmd_state *st;
	if (!cl)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (g_dx12_state_closed) {
		dx12_note_guard_drop("IASetPrimitiveTopology", "command list closed");
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	st = dx12_state_for(cmd_list);
	if (st->topology_valid && st->topology == topology) {
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	st->topology = topology;
	st->topology_valid = 1;
	ID3D12GraphicsCommandList_IASetPrimitiveTopology(cl, (D3D12_PRIMITIVE_TOPOLOGY)topology);
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_ia_set_vertex_buffers)(uint64_t cmd_list, uint32_t start_slot, uint32_t count,
	uint64_t p_views)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (!cl)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed)
		ID3D12GraphicsCommandList_IASetVertexBuffers(cl, start_slot, count,
							     (const D3D12_VERTEX_BUFFER_VIEW *)(uintptr_t)p_views);
	else
		dx12_note_guard_drop("IASetVertexBuffers", "command list closed");
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_ia_set_index_buffer)(uint64_t cmd_list, uint64_t p_view)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (!cl)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed)
		ID3D12GraphicsCommandList_IASetIndexBuffer(cl, (const D3D12_INDEX_BUFFER_VIEW *)(uintptr_t)p_view);
	else
		dx12_note_guard_drop("IASetIndexBuffer", "command list closed");
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_clear_render_target_view)(uint64_t cmd_list, uint64_t rtv_cpu, uint64_t p_rgba,
	uint32_t rect_count, uint64_t p_rects)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	D3D12_CPU_DESCRIPTOR_HANDLE h;
	if (!cl || !p_rgba)
		return;
	h.ptr = (SIZE_T)rtv_cpu;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed) {
		CTIL_N(dx12p_flush_barriers_for_cmd)(cl);
		ID3D12GraphicsCommandList_ClearRenderTargetView(cl, h, (const FLOAT *)(uintptr_t)p_rgba, rect_count,
								(const D3D12_RECT *)(uintptr_t)p_rects);
	} else {
		dx12_note_guard_drop("ClearRenderTargetView", "command list closed");
	}
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_clear_depth_stencil_view)(uint64_t cmd_list, uint64_t dsv_cpu, uint32_t flags, float depth,
	uint8_t stencil, uint32_t rect_count, uint64_t p_rects)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	D3D12_CPU_DESCRIPTOR_HANDLE h;
	if (!cl)
		return;
	h.ptr = (SIZE_T)dsv_cpu;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed) {
		CTIL_N(dx12p_flush_barriers_for_cmd)(cl);
		ID3D12GraphicsCommandList_ClearDepthStencilView(cl, h, (D3D12_CLEAR_FLAGS)flags, depth, stencil,
								rect_count, (const D3D12_RECT *)(uintptr_t)p_rects);
	} else {
		dx12_note_guard_drop("ClearDepthStencilView", "command list closed");
	}
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_resource_barrier_transition)(uint64_t cmd_list, uint64_t resource, uint32_t state_before,
	uint32_t state_after, uint32_t subresource)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	D3D12_RESOURCE_BARRIER b;
	if (!cl || !resource || state_before == state_after)
		return;
	memset(&b, 0, sizeof b);
	b.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
	b.Flags = D3D12_RESOURCE_BARRIER_FLAG_NONE;
	b.Transition.pResource = (ID3D12Resource *)(uintptr_t)resource;
	b.Transition.Subresource = subresource;
	b.Transition.StateBefore = (D3D12_RESOURCE_STATES)state_before;
	b.Transition.StateAfter = (D3D12_RESOURCE_STATES)state_after;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed) {
		CTIL_N(dx12p_flush_barriers_for_cmd)(cl);
		ID3D12GraphicsCommandList_ResourceBarrier(cl, 1, &b);
	} else {
		dx12_note_guard_drop("ResourceBarrier(transition)", "command list closed");
	}
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_resource_barrier_uav)(uint64_t cmd_list, uint64_t resource)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	D3D12_RESOURCE_BARRIER b;
	if (!cl)
		return;
	memset(&b, 0, sizeof b);
	b.Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
	b.Flags = D3D12_RESOURCE_BARRIER_FLAG_NONE;
	b.UAV.pResource = (ID3D12Resource *)(uintptr_t)resource;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed) {
		CTIL_N(dx12p_flush_barriers_for_cmd)(cl);
		ID3D12GraphicsCommandList_ResourceBarrier(cl, 1, &b);
	} else {
		dx12_note_guard_drop("ResourceBarrier(uav)", "command list closed");
	}
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_draw_instanced)(uint64_t cmd_list, uint32_t vertex_count, uint32_t instance_count,
	uint32_t start_vertex, uint32_t start_instance)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (cl) {
		CTIL_N(dx12_cmd_lock)();
		if (dx12_cmd_has_graphics_pso(cmd_list)) {
			CTIL_N(dx12p_flush_barriers_for_cmd)(cl);
			ID3D12GraphicsCommandList_DrawInstanced(cl, vertex_count, instance_count, start_vertex,
								start_instance);
		} else {
			dx12_note_guard_drop("DrawInstanced", dx12_pso_drop_reason(cmd_list));
		}
		CTIL_N(dx12_cmd_unlock)();
	}
}

void CTIL_N(host_dx12_cmd_draw_indexed_instanced)(uint64_t cmd_list, uint32_t index_count, uint32_t instance_count,
	uint32_t start_index, int32_t base_vertex, uint32_t start_instance)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (cl) {
		CTIL_N(dx12_cmd_lock)();
		if (dx12_cmd_has_graphics_pso(cmd_list)) {
			CTIL_N(dx12p_flush_barriers_for_cmd)(cl);
			ID3D12GraphicsCommandList_DrawIndexedInstanced(cl, index_count, instance_count, start_index,
								       base_vertex, start_instance);
		} else {
			dx12_note_guard_drop("DrawIndexedInstanced", dx12_pso_drop_reason(cmd_list));
		}
		CTIL_N(dx12_cmd_unlock)();
	}
}

void CTIL_N(host_dx12_cmd_dispatch)(uint64_t cmd_list, uint32_t gx, uint32_t gy, uint32_t gz)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (!cl)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed) {
		CTIL_N(dx12p_flush_barriers_for_cmd)(cl);
		ID3D12GraphicsCommandList_Dispatch(cl, gx, gy, gz);
	} else {
		dx12_note_guard_drop("Dispatch", "command list closed");
	}
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_copy_buffer_region)(uint64_t cmd_list, uint64_t dst, uint64_t dst_off, uint64_t src,
	uint64_t src_off, uint64_t bytes)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (!cl || !dst || !src)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed) {
		CTIL_N(dx12p_flush_barriers_for_cmd)(cl);
		ID3D12GraphicsCommandList_CopyBufferRegion(cl, (ID3D12Resource *)(uintptr_t)dst, dst_off,
							   (ID3D12Resource *)(uintptr_t)src, src_off, bytes);
	} else {
		dx12_note_guard_drop("CopyBufferRegion", "command list closed");
	}
	CTIL_N(dx12_cmd_unlock)();
}

static void fill_copy_loc(D3D12_TEXTURE_COPY_LOCATION *out, const Dx12TextureCopyLoc *in)
{
	memset(out, 0, sizeof *out);
	out->pResource = (ID3D12Resource *)(uintptr_t)in->resource;
	if (in->is_footprint) {
		out->Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
		out->PlacedFootprint.Offset = in->offset;
		out->PlacedFootprint.Footprint.Format = (DXGI_FORMAT)in->format;
		out->PlacedFootprint.Footprint.Width = in->width;
		out->PlacedFootprint.Footprint.Height = in->height;
		out->PlacedFootprint.Footprint.Depth = in->depth ? in->depth : 1u;
		out->PlacedFootprint.Footprint.RowPitch = in->row_pitch;
	} else {
		out->Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
		out->SubresourceIndex = in->subresource_index;
	}
}

void CTIL_N(host_dx12_cmd_copy_texture_region)(uint64_t cmd_list, uint64_t p_dst, uint32_t dst_x, uint32_t dst_y,
	uint32_t dst_z, uint64_t p_src, uint64_t p_src_box)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	const Dx12TextureCopyLoc *in_dst = (const Dx12TextureCopyLoc *)(uintptr_t)p_dst;
	const Dx12TextureCopyLoc *in_src = (const Dx12TextureCopyLoc *)(uintptr_t)p_src;
	D3D12_TEXTURE_COPY_LOCATION dst, src;
	D3D12_BOX box;
	if (!cl || !in_dst || !in_src)
		return;
	fill_copy_loc(&dst, in_dst);
	fill_copy_loc(&src, in_src);
	if (p_src_box) {
		const Dx12Box *b = (const Dx12Box *)(uintptr_t)p_src_box;
		box.left = b->left;
		box.top = b->top;
		box.front = b->front;
		box.right = b->right;
		box.bottom = b->bottom;
		box.back = b->back;
	}
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed) {
		CTIL_N(dx12p_flush_barriers_for_cmd)(cl);
		ID3D12GraphicsCommandList_CopyTextureRegion(cl, &dst, dst_x, dst_y, dst_z, &src,
							    p_src_box ? &box : NULL);
	} else {
		dx12_note_guard_drop("CopyTextureRegion", "command list closed");
	}
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12_cmd_copy_resource)(uint64_t cmd_list, uint64_t dst, uint64_t src)
{
	ID3D12GraphicsCommandList *cl = (ID3D12GraphicsCommandList *)(uintptr_t)cmd_list;
	if (!cl || !dst || !src)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!g_dx12_state_closed) {
		CTIL_N(dx12p_flush_barriers_for_cmd)(cl);
		ID3D12GraphicsCommandList_CopyResource(cl, (ID3D12Resource *)(uintptr_t)dst,
						       (ID3D12Resource *)(uintptr_t)src);
	} else {
		dx12_note_guard_drop("CopyResource", "command list closed");
	}
	CTIL_N(dx12_cmd_unlock)();
}
