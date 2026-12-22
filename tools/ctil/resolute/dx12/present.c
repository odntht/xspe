/* present.c - D3D12 presenter device layer (pure C99).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Direct3D 12 counterpart of tools/ctil/resolute/vulkan/present.c and
 * tools/ctil/resolute/metal/present.m, compiled with -std=c99 -Wall -Wextra
 * -Werror on Windows. Manages ID3D12Device, ID3D12CommandQueue, per-slot
 * ID3D12CommandAllocator + ID3D12GraphicsCommandList, ID3D12Fence sync,
 * descriptor heaps (RTV, DSV, CBV/SRV/UAV, SAMPLER), upload ring, offscreen
 * render targets, textures, readback staging, pixel query, and PPM dump.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "dx12_priv.h"
#include "../common/setting.h" /* --dump-frames, --shade-debug: the platform's store */
#if defined(__has_include) && __has_include("unix.h")
#include "unix.h"
#endif

#ifdef CTIL_HOSTISA_TABLE
#include CTIL_HOSTISA_TABLE
#endif

#ifndef HC_DX12_PRESENT_INDEPENDENT_FLIP
#define HC_DX12_PRESENT_INDEPENDENT_FLIP 1
#define HC_DX12_PRESENT_DWM_FLIP 2
#define HC_DX12_PRESENT_BLT_COPY 3
#endif
#ifndef HOSTISA_DX12_PRESENT
#define HOSTISA_DX12_PRESENT 0
#endif
#ifndef HC_DX12_TEARING_ALLOW_TEARING
#define HC_DX12_TEARING_ALLOW_TEARING 1
#define HC_DX12_TEARING_VSYNC 2
#endif
#ifndef HOSTISA_DX12_TEARING
#define HOSTISA_DX12_TEARING 0
#endif
#ifndef HC_DX12_ANCHOR_FRAME_STATS
#define HC_DX12_ANCHOR_FRAME_STATS 1
#define HC_DX12_ANCHOR_D3DKMT_VBLANK 2
#define HC_DX12_ANCHOR_PACE 3
#endif
#ifndef HOSTISA_DX12_ANCHOR
#define HOSTISA_DX12_ANCHOR 0
#endif
#ifndef HC_DX12_WAIT_WAITABLE
#define HC_DX12_WAIT_WAITABLE 1
#define HC_DX12_WAIT_FENCE_POLL 2
#endif
#ifndef HOSTISA_DX12_WAIT
#define HOSTISA_DX12_WAIT 0
#endif

#define DX12P_CAN(choice, alt) (HOSTISA_DX12_##choice == 0 || HOSTISA_DX12_##choice == HC_DX12_##choice##_##alt)

#if defined(CTIL_WINDOW_WIN) && !defined(CTIL_WINDOW_GDI)
#define DX12P_WINDOW 1
#include "../window/window.h"
#include "hostframe.h"
#else
#define DX12P_WINDOW 0
#endif

#if defined(__has_include)
#if __has_include("xspe_commit.h")
#include "xspe_commit.h"
#endif
#endif
#ifndef XSPE_COMMIT
#define XSPE_COMMIT "no commit"
#endif

#define DX12P_IN_FLIGHT 2u
#ifdef CTIL_HOST_BODY_HOST_DX12P_IN_FLIGHT
_Static_assert(DX12P_IN_FLIGHT == 2u, "src/hostisa/gpu/dx12body.lisp has another DX12P_IN_FLIGHT");
#endif
#ifdef CTIL_HAVE_HOST_VAR_DX12_STATE
#define DX12P_STATE_SYNC() do { \
	CTIL_N(dx12_state).tex_stage_used = P.tex_stage_used; \
	CTIL_N(dx12_state).upload_size = P.upload_size; \
} while (0)
#define DX12P_IS_UMA() (CTIL_N(dx12_state).is_uma)
#define DX12P_IS_CC_UMA() (CTIL_N(dx12_state).is_cc_uma)
#else
#define DX12P_STATE_SYNC() ((void)0)
#define DX12P_IS_UMA() CTIL_N(host_dx12_is_uma)()
#define DX12P_IS_CC_UMA() CTIL_N(host_dx12_is_cc_uma)()
#endif
#define DX12P_SWAPCHAIN_BUFFERS 3u
#define DX12P_MAX_IMAGES 2048u
#define DX12P_MAX_SRV_VIEWS 2048u
#define DX12P_MAX_SAMPLER_DEFS 512u
#define DX12P_MAX_PERSIST_SAMPLERS 256u
#define DX12P_MAX_EXTRA_SRV 32768u
#define DX12P_MAX_CBV_EXTRA_BANKS 18u
#define DX12P_MAX_EXTRA_CBV 32768u
#define DX12P_MAX_SAMPLERS 2048u
#define DX12P_SMP_TABLES_PER_SLOT 44u
#define DX12P_SRV_TABLES_PER_SLOT 819u
#define DX12P_SRV_CACHE_SLOTS 64u
#define DX12P_MAX_SHADERS 2048u
#define DX12P_UPLOAD_DEFAULT (256u * 1024u * 1024u)
#define DX12P_UPLOAD_MIN (1u * 1024u * 1024u)
#define DX12P_TEX_STAGE_SIZE (64u * 1024u * 1024u)
#define DX12P_WRITEBACK_SIZE (16u * 1024u * 1024u)
#define DX12P_BARRIER_BATCH_MAX 32u

struct dx12p_target {
	ID3D12Resource *res;
	uint32_t w;
	uint32_t h;
	uint32_t d;
	uint32_t layers;
	uint32_t levels;
	DXGI_FORMAT fmt;
	D3D12_RESOURCE_STATES state;
	int is_depth;
	int has_rtv;
	int has_dsv;
	int has_srv;
	int is_uma_direct;
	uint32_t flags;
	uint32_t gen;
};

static struct {
	int open;
	uint32_t width;
	uint32_t height;
	uint32_t frames;
	IDXGIFactory4 *factory;
	IDXGIAdapter1 *adapter;
	char adapter_name[256];
	ID3D12Device *dev;
	ID3D12Device1 *dev1;
	ID3D12PipelineLibrary *pso_lib;
	uint8_t *pso_lib_buf;
	uint64_t pso_lib_key_lo;
	uint64_t pso_lib_key_hi;
	ID3D12CommandQueue *queue;
	ID3D12CommandAllocator *alloc[DX12P_IN_FLIGHT];
	ID3D12GraphicsCommandList *cl;
	ID3D12Fence *fence;
	HANDLE fence_event;
	uint64_t next_fence_val;
	uint64_t slot_fence_val[DX12P_IN_FLIGHT];
	uint32_t slot;
	int recording;
	D3D12_RESOURCE_BARRIER pending_barriers[DX12P_BARRIER_BATCH_MAX];
	uint32_t pending_barrier_n;
	/* Descriptor heaps */
	ID3D12DescriptorHeap *rtv_heap;
	ID3D12DescriptorHeap *dsv_heap;
	ID3D12DescriptorHeap *srv_heap;
	ID3D12DescriptorHeap *sampler_heap;
	ID3D12DescriptorHeap *srv_cpu_heap;
	ID3D12DescriptorHeap *smp_cpu_heap;
	uint32_t rtv_inc;
	uint32_t dsv_inc;
	uint32_t srv_inc;
	uint32_t sampler_inc;
	uint32_t next_sampler;
	uint8_t srv_view_used[DX12P_MAX_SRV_VIEWS];
	uint32_t srv_gen[DX12P_MAX_SRV_VIEWS];
	uint8_t smp_def_used[DX12P_MAX_SAMPLER_DEFS];
	uint32_t srv_tbl_used[DX12P_IN_FLIGHT];
	uint64_t srv_last_keys[DX12P_IN_FLIGHT][20];
	uint64_t srv_last_gpu[DX12P_IN_FLIGHT];
	int srv_last_valid[DX12P_IN_FLIGHT];
	uint64_t srv_cache_keys[DX12P_IN_FLIGHT][DX12P_SRV_CACHE_SLOTS][20];
	uint64_t srv_cache_gpu[DX12P_IN_FLIGHT][DX12P_SRV_CACHE_SLOTS];
	uint8_t srv_cache_valid[DX12P_IN_FLIGHT][DX12P_SRV_CACHE_SLOTS];
	uint32_t smp_tbl_count[DX12P_IN_FLIGHT];
	uint32_t smp_tbl_keys[DX12P_IN_FLIGHT][DX12P_SMP_TABLES_PER_SLOT][20];
	uint32_t cbv_desc_used[DX12P_IN_FLIGHT];
	uint32_t cbv_last_count[DX12P_IN_FLIGHT][2];
	uint32_t cbv_last_off[DX12P_IN_FLIGHT][2][DX12P_MAX_CBV_EXTRA_BANKS];
	uint32_t cbv_last_sz[DX12P_IN_FLIGHT][2][DX12P_MAX_CBV_EXTRA_BANKS];
	uint64_t cbv_last_gpu[DX12P_IN_FLIGHT][2];
	int cbv_last_valid[DX12P_IN_FLIGHT][2];
	int heaps_bound;
	uint32_t srv_root_slot;
	uint32_t smp_root_slot;
	void *shaders[DX12P_MAX_SHADERS];
	uint32_t nshaders;
	ID3D12RootSignature *root_sig;
	/* Upload ring */
	ID3D12Resource *upload_buf;
	uint8_t *upload_ptr;
	uint64_t upload_gpu_va;
	uint32_t upload_size;
	uint32_t upload_chunk;
	int up_want_local;
	int up_local;
	/* Aligned texture upload staging buffer */
	ID3D12Resource *tex_stage_buf;
	uint8_t *tex_stage_ptr;
	uint32_t tex_stage_used;
	/* CPU-cached scratch for texture staging (avoids scattered writes and WC reads from upload_ptr) */
	uint8_t *tex_cpu_buf;
	uint32_t tex_cpu_cap;
	uint32_t tex_cpu_base;
	uint32_t tex_cpu_len;
	uint32_t uma_uploads;
	uint32_t uma_readbacks;
	/* Writeback staging + host mirror */
	ID3D12Resource *wb_staging;
	uint64_t wb_staging_cap;
	uint8_t *wb_ptr;
	int wb_pending;
	uint64_t wb_fence_val;
	struct {
		uint64_t fp_off;
		uint64_t total_bytes;
		uint32_t off;
		uint32_t w;
		uint32_t h;
		uint32_t texel_bytes;
		uint32_t pitch;
	} wb_entries[16];
	uint32_t wb_count;
	uint64_t wb_stage_used;
	/* Offscreen frame readback buffer + host copy */
	ID3D12Resource *read_buf;
	uint64_t read_cap;
	uint8_t *read_host;
	size_t read_host_cap;
	uint32_t read_w;
	uint32_t read_h;
	int read_is_bgra;
	uint32_t last_shown_img;
	int read_stale;
	/* Tracked images & deferred retirement */
	struct dx12p_target img[DX12P_MAX_IMAGES];
	uint32_t nimg;
	ID3D12Resource *retire[DX12P_IN_FLIGHT][DX12P_MAX_IMAGES];
	uint32_t nretire[DX12P_IN_FLIGHT];
	/* Title / show rect state */
	char title_buf[256];
	size_t title_len;
	uint32_t rect_x;
	uint32_t rect_y;
	uint32_t rect_w;
	uint32_t rect_h;
	/* Windowed DXGI swapchain state (DX12P_WINDOW) */
	int window;
	int fullscreen;
	int follow;
	IDXGISwapChain3 *swapchain;
	ID3D12DescriptorHeap *sc_rtv_heap;
	ID3D12Resource *sc_buf[DX12P_SWAPCHAIN_BUFFERS];
	uint64_t sc_buf_fence[DX12P_SWAPCHAIN_BUFFERS];
	uint32_t sc_w;
	uint32_t sc_h;
	DXGI_FORMAT sc_fmt;
	UINT sc_flags;
	int allow_tearing;
	HANDLE sc_waitable;
	int sc_attached;
	uint32_t sc_bb;
	int sc_bb_valid;
	/* Split frame_end (prepare / submit / present) state */
	int pending_present_mode;
	D3D12_PLACED_SUBRESOURCE_FOOTPRINT dump_fp;
	UINT64 dump_total_bytes;
	uint32_t dump_image;
	uint32_t dump_slot;
	uint64_t dump_fence_val;
} P;

static int is_depth_format(DXGI_FORMAT fmt)
{
	switch (fmt) {
	case DXGI_FORMAT_D16_UNORM:
	case DXGI_FORMAT_D24_UNORM_S8_UINT:
	case DXGI_FORMAT_D32_FLOAT:
	case DXGI_FORMAT_D32_FLOAT_S8X24_UINT:
		return 1;
	default:
		return 0;
	}
}

static int is_bgra_format(DXGI_FORMAT fmt)
{
	return fmt == DXGI_FORMAT_B8G8R8A8_UNORM || fmt == DXGI_FORMAT_B8G8R8A8_UNORM_SRGB ||
	       fmt == DXGI_FORMAT_B8G8R8X8_UNORM || fmt == DXGI_FORMAT_B8G8R8X8_UNORM_SRGB;
}

static int is_typeless_format(DXGI_FORMAT fmt)
{
	switch (fmt) {
	case DXGI_FORMAT_R32G32B32A32_TYPELESS:
	case DXGI_FORMAT_R32G32B32_TYPELESS:
	case DXGI_FORMAT_R16G16B16A16_TYPELESS:
	case DXGI_FORMAT_R32G32_TYPELESS:
	case DXGI_FORMAT_R32G8X24_TYPELESS:
	case DXGI_FORMAT_R10G10B10A2_TYPELESS:
	case DXGI_FORMAT_R8G8B8A8_TYPELESS:
	case DXGI_FORMAT_R16G16_TYPELESS:
	case DXGI_FORMAT_R32_TYPELESS:
	case DXGI_FORMAT_R24G8_TYPELESS:
	case DXGI_FORMAT_R8G8_TYPELESS:
	case DXGI_FORMAT_R16_TYPELESS:
	case DXGI_FORMAT_R8_TYPELESS:
	case DXGI_FORMAT_BC1_TYPELESS:
	case DXGI_FORMAT_BC2_TYPELESS:
	case DXGI_FORMAT_BC3_TYPELESS:
	case DXGI_FORMAT_BC4_TYPELESS:
	case DXGI_FORMAT_BC5_TYPELESS:
	case DXGI_FORMAT_B8G8R8A8_TYPELESS:
	case DXGI_FORMAT_B8G8R8X8_TYPELESS:
	case DXGI_FORMAT_BC6H_TYPELESS:
	case DXGI_FORMAT_BC7_TYPELESS:
		return 1;
	default:
		return 0;
	}
}

static DXGI_FORMAT depth_typeless_format(DXGI_FORMAT fmt)
{
	switch (fmt) {
	case DXGI_FORMAT_D16_UNORM:
		return DXGI_FORMAT_R16_TYPELESS;
	case DXGI_FORMAT_D32_FLOAT:
		return DXGI_FORMAT_R32_TYPELESS;
	case DXGI_FORMAT_D24_UNORM_S8_UINT:
		return DXGI_FORMAT_R24G8_TYPELESS;
	case DXGI_FORMAT_D32_FLOAT_S8X24_UINT:
		return DXGI_FORMAT_R32G8X24_TYPELESS;
	default:
		return fmt;
	}
}

static void format_block_info(DXGI_FORMAT fmt, uint32_t *bw, uint32_t *bh, uint32_t *bbytes)
{
	switch ((uint32_t)fmt) {
	case DXGI_FORMAT_BC1_UNORM:
	case DXGI_FORMAT_BC1_UNORM_SRGB:
	case DXGI_FORMAT_BC4_UNORM:
	case DXGI_FORMAT_BC4_SNORM:
		*bw = 4u;
		*bh = 4u;
		*bbytes = 8u;
		return;
	case DXGI_FORMAT_BC2_UNORM:
	case DXGI_FORMAT_BC2_UNORM_SRGB:
	case DXGI_FORMAT_BC3_UNORM:
	case DXGI_FORMAT_BC3_UNORM_SRGB:
	case DXGI_FORMAT_BC5_UNORM:
	case DXGI_FORMAT_BC5_SNORM:
	case DXGI_FORMAT_BC6H_UF16:
	case DXGI_FORMAT_BC6H_SF16:
	case DXGI_FORMAT_BC7_UNORM:
	case DXGI_FORMAT_BC7_UNORM_SRGB:
		*bw = 4u;
		*bh = 4u;
		*bbytes = 16u;
		return;
	case DXGI_FORMAT_A8_UNORM:
	case DXGI_FORMAT_R8_UNORM:
	case DXGI_FORMAT_R8_SNORM:
	case DXGI_FORMAT_R8_UINT:
	case DXGI_FORMAT_R8_SINT:
		*bw = 1u;
		*bh = 1u;
		*bbytes = 1u;
		return;
	case DXGI_FORMAT_R16_UNORM:
	case DXGI_FORMAT_R16_SNORM:
	case DXGI_FORMAT_R16_UINT:
	case DXGI_FORMAT_R16_SINT:
	case DXGI_FORMAT_R16_FLOAT:
	case DXGI_FORMAT_D16_UNORM:
	case DXGI_FORMAT_R8G8_UNORM:
	case DXGI_FORMAT_R8G8_SNORM:
	case DXGI_FORMAT_R8G8_UINT:
	case DXGI_FORMAT_R8G8_SINT:
	case DXGI_FORMAT_B5G6R5_UNORM:
	case DXGI_FORMAT_B5G5R5A1_UNORM:
	case DXGI_FORMAT_B4G4R4A4_UNORM:
	case 191u: /* DXGI_FORMAT_A4B4G4R4_UNORM */
	case DXGI_FORMAT_R16_TYPELESS:
		*bw = 1u;
		*bh = 1u;
		*bbytes = 2u;
		return;
	case DXGI_FORMAT_R32G32_UINT:
	case DXGI_FORMAT_R32G32_SINT:
	case DXGI_FORMAT_R32G32_FLOAT:
	case DXGI_FORMAT_R16G16B16A16_UNORM:
	case DXGI_FORMAT_R16G16B16A16_SNORM:
	case DXGI_FORMAT_R16G16B16A16_UINT:
	case DXGI_FORMAT_R16G16B16A16_SINT:
	case DXGI_FORMAT_R16G16B16A16_FLOAT:
	case DXGI_FORMAT_D32_FLOAT_S8X24_UINT:
		*bw = 1u;
		*bh = 1u;
		*bbytes = 8u;
		return;
	case DXGI_FORMAT_R32G32B32_FLOAT:
	case DXGI_FORMAT_R32G32B32_UINT:
	case DXGI_FORMAT_R32G32B32_SINT:
		*bw = 1u;
		*bh = 1u;
		*bbytes = 12u;
		return;
	case DXGI_FORMAT_R32G32B32A32_FLOAT:
	case DXGI_FORMAT_R32G32B32A32_UINT:
	case DXGI_FORMAT_R32G32B32A32_SINT:
		*bw = 1u;
		*bh = 1u;
		*bbytes = 16u;
		return;
	default:
		*bw = 1u;
		*bh = 1u;
		*bbytes = 4u;
		return;
	}
}

static D3D12_CPU_DESCRIPTOR_HANDLE heap_cpu_at(ID3D12DescriptorHeap *heap, uint32_t inc, uint32_t idx)
{
	D3D12_CPU_DESCRIPTOR_HANDLE h = ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(heap);
	h.ptr += (SIZE_T)idx * (SIZE_T)inc;
	return h;
}

static D3D12_GPU_DESCRIPTOR_HANDLE heap_gpu_at(ID3D12DescriptorHeap *heap, uint32_t inc, uint32_t idx)
{
	D3D12_GPU_DESCRIPTOR_HANDLE h = ID3D12DescriptorHeap_GetGPUDescriptorHandleForHeapStart(heap);
	h.ptr += (UINT64)idx * (UINT64)inc;
	return h;
}

static void drain_retire(uint32_t s)
{
	uint32_t i;
	for (i = 0; i < P.nretire[s]; i++) {
		if (P.retire[s][i])
			ID3D12Resource_Release(P.retire[s][i]);
	}
	P.nretire[s] = 0;
}

static void wait_fence_value(uint64_t val)
{
	if (!P.fence || val == 0)
		return;
	if (ID3D12Fence_GetCompletedValue(P.fence) < val) {
		if (SUCCEEDED(ID3D12Fence_SetEventOnCompletion(P.fence, val, P.fence_event)))
			WaitForSingleObject(P.fence_event, INFINITE);
	}
}

static void finish_pending_wb(void)
{
	D3D12_RANGE rr;
	D3D12_RANGE empty_wr;
	void *mapped = NULL;
	uint32_t i, y;
	if (!P.wb_pending || !P.wb_staging || !P.wb_ptr || P.wb_count == 0 || P.wb_stage_used == 0) {
		P.wb_pending = 0;
		P.wb_count = 0;
		P.wb_stage_used = 0;
		P.wb_fence_val = 0;
		return;
	}
	if (P.wb_fence_val > 0 && P.fence && ID3D12Fence_GetCompletedValue(P.fence) < P.wb_fence_val)
		return;
	rr.Begin = 0;
	rr.End = (SIZE_T)P.wb_stage_used;
	empty_wr.Begin = 0;
	empty_wr.End = 0;
	if (SUCCEEDED(ID3D12Resource_Map(P.wb_staging, 0, &rr, &mapped)) && mapped) {
		for (i = 0; i < P.wb_count; i++) {
			uint32_t row_bytes = P.wb_entries[i].w * P.wb_entries[i].texel_bytes;
			const uint8_t *src = (const uint8_t *)mapped + P.wb_entries[i].fp_off;
			uint8_t *dst = P.wb_ptr + P.wb_entries[i].off;
			uint32_t pitch = P.wb_entries[i].pitch;
			uint32_t copy_bytes = row_bytes <= pitch ? row_bytes : pitch;
			for (y = 0; y < P.wb_entries[i].h; y++)
				memcpy(dst + (size_t)y * row_bytes, src + (size_t)y * pitch, copy_bytes);
		}
		ID3D12Resource_Unmap(P.wb_staging, 0, &empty_wr);
	}
	P.wb_pending = 0;
	P.wb_count = 0;
	P.wb_stage_used = 0;
	P.wb_fence_val = 0;
}

static void flush_pending_barriers(void)
{
	if (!P.recording || !P.cl || P.pending_barrier_n == 0u)
		return;
	ID3D12GraphicsCommandList_ResourceBarrier(P.cl, P.pending_barrier_n, P.pending_barriers);
	P.pending_barrier_n = 0u;
}

void CTIL_N(dx12p_flush_barriers_for_cmd)(ID3D12GraphicsCommandList *cl)
{
	if (P.recording && P.cl && P.cl == cl && P.pending_barrier_n > 0u)
		flush_pending_barriers();
}

static void queue_transition_barrier(ID3D12Resource *res, D3D12_RESOURCE_STATES before,
	D3D12_RESOURCE_STATES after)
{
	D3D12_RESOURCE_BARRIER *b;
	uint32_t i;
	if (!P.recording || !P.cl || !res || before == after)
		return;
	if (P.pending_barrier_n >= DX12P_BARRIER_BATCH_MAX) {
		flush_pending_barriers();
	} else {
		for (i = 0; i < P.pending_barrier_n; i++) {
			if (P.pending_barriers[i].Transition.pResource == res) {
				flush_pending_barriers();
				break;
			}
		}
	}
	b = &P.pending_barriers[P.pending_barrier_n++];
	memset(b, 0, sizeof *b);
	b->Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
	b->Flags = D3D12_RESOURCE_BARRIER_FLAG_NONE;
	b->Transition.pResource = res;
	b->Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
	b->Transition.StateBefore = before;
	b->Transition.StateAfter = after;
}

static void transition_target(struct dx12p_target *t, D3D12_RESOURCE_STATES want)
{
	if (!P.recording || !P.cl || !t || !t->res || t->state == want)
		return;
	queue_transition_barrier(t->res, t->state, want);
	t->state = want;
}

static int create_committed_buf_props(UINT64 size, const D3D12_HEAP_PROPERTIES *hp,
	D3D12_RESOURCE_STATES initial_state, ID3D12Resource **out_res)
{
	D3D12_RESOURCE_DESC rd;
	HRESULT hr;
	memset(&rd, 0, sizeof rd);
	rd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
	rd.Width = size;
	rd.Height = 1;
	rd.DepthOrArraySize = 1;
	rd.MipLevels = 1;
	rd.Format = DXGI_FORMAT_UNKNOWN;
	rd.SampleDesc.Count = 1;
	rd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
	hr = ID3D12Device_CreateCommittedResource(P.dev, hp, D3D12_HEAP_FLAG_NONE, &rd, initial_state, NULL,
						  &IID_ID3D12Resource, (void **)out_res);
	CTIL_N(dx12_poll_debug_messages)("create_committed_buf");
	return SUCCEEDED(hr) ? 0 : -1;
}

static int create_committed_buf(UINT64 size, D3D12_HEAP_TYPE heap_type, D3D12_RESOURCE_STATES initial_state,
	ID3D12Resource **out_res)
{
	D3D12_HEAP_PROPERTIES hp;
	memset(&hp, 0, sizeof hp);
	hp.Type = heap_type;
	hp.CreationNodeMask = 1;
	hp.VisibleNodeMask = 1;
	return create_committed_buf_props(size, &hp, initial_state, out_res);
}

static int ensure_read_buffer(uint64_t bytes, uint32_t w, uint32_t h)
{
	size_t host_bytes = (size_t)w * (size_t)h * 4u;
	if (host_bytes > P.read_host_cap) {
		uint8_t *nh = (uint8_t *)realloc(P.read_host, host_bytes);
		if (!nh)
			return -1;
		P.read_host = nh;
		P.read_host_cap = host_bytes;
	}
	if (P.read_buf && P.read_cap >= bytes)
		return 0;
	if (P.read_buf) {
		ID3D12Resource_Release(P.read_buf);
		P.read_buf = NULL;
		P.read_cap = 0;
	}
	if (create_committed_buf(bytes, D3D12_HEAP_TYPE_READBACK, D3D12_RESOURCE_STATE_COPY_DEST, &P.read_buf) != 0)
		return -1;
	P.read_cap = bytes;
	return 0;
}

static int ensure_wb_staging(uint64_t bytes)
{
	if (P.wb_staging && P.wb_staging_cap >= bytes)
		return 0;
	if (P.wb_staging) {
		ID3D12Resource_Release(P.wb_staging);
		P.wb_staging = NULL;
		P.wb_staging_cap = 0;
	}
	if (create_committed_buf(bytes, D3D12_HEAP_TYPE_READBACK, D3D12_RESOURCE_STATE_COPY_DEST, &P.wb_staging) != 0)
		return -1;
	P.wb_staging_cap = bytes;
	return 0;
}

static int try_make_upload_ring(const D3D12_HEAP_PROPERTIES *hp, int is_local)
{
	uint32_t sz = DX12P_UPLOAD_DEFAULT;
	D3D12_RESOURCE_STATES init_state = (hp->Type == (D3D12_HEAP_TYPE)5)
						   ? D3D12_RESOURCE_STATE_COMMON
						   : D3D12_RESOURCE_STATE_GENERIC_READ;
	while (sz >= DX12P_UPLOAD_MIN) {
		ID3D12Resource *buf = NULL;
		if (create_committed_buf_props(sz, hp, init_state, &buf) == 0) {
			void *ptr = NULL;
			if (SUCCEEDED(ID3D12Resource_Map(buf, 0, NULL, &ptr)) && ptr) {
				P.upload_buf = buf;
				P.upload_ptr = (uint8_t *)ptr;
				P.upload_gpu_va = (uint64_t)ID3D12Resource_GetGPUVirtualAddress(buf);
				P.upload_size = sz;
				P.upload_chunk = sz;
				P.up_local = is_local;
				DX12P_STATE_SYNC();
				return 0;
			}
			ID3D12Resource_Release(buf);
		}
		sz >>= 1;
	}
	return -1;
}

static int make_upload_ring(void)
{
	D3D12_HEAP_PROPERTIES hp;
	const char *up_host = CTIL_N(setting)("DX12_UPLOAD_HOST");
	int up_host_off = (up_host && up_host[0] && strcmp(up_host, "0") != 0);

	if (P.up_want_local && !up_host_off) {
		/* Local compat struct: D3D12_FEATURE_D3D12_OPTIONS16 (45) & D3D12_HEAP_TYPE_GPU_UPLOAD (5) */
		struct {
			BOOL DynamicDepthBiasSupported;
			BOOL GPUUploadHeapSupported;
		} opt16;
		D3D12_FEATURE_DATA_ARCHITECTURE1 arch1;

		memset(&opt16, 0, sizeof opt16);
		if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(P.dev, (D3D12_FEATURE)45, &opt16, sizeof opt16)) &&
		    opt16.GPUUploadHeapSupported) {
			memset(&hp, 0, sizeof hp);
			hp.Type = (D3D12_HEAP_TYPE)5;
			hp.CreationNodeMask = 1;
			hp.VisibleNodeMask = 1;
			if (try_make_upload_ring(&hp, 1) == 0)
				return 0;
		} else {
			memset(&arch1, 0, sizeof arch1);
			arch1.NodeIndex = 0;
			if (SUCCEEDED(ID3D12Device_CheckFeatureSupport(P.dev, D3D12_FEATURE_ARCHITECTURE1, &arch1,
								       sizeof arch1)) &&
			    arch1.UMA) {
				memset(&hp, 0, sizeof hp);
				hp.Type = D3D12_HEAP_TYPE_CUSTOM;
				hp.CPUPageProperty = D3D12_CPU_PAGE_PROPERTY_WRITE_COMBINE;
				hp.MemoryPoolPreference = D3D12_MEMORY_POOL_L0;
				hp.CreationNodeMask = 1;
				hp.VisibleNodeMask = 1;
				if (try_make_upload_ring(&hp, 1) == 0)
					return 0;
			}
		}
	}

	memset(&hp, 0, sizeof hp);
	hp.Type = D3D12_HEAP_TYPE_UPLOAD;
	hp.CreationNodeMask = 1;
	hp.VisibleNodeMask = 1;
	return try_make_upload_ring(&hp, 0);
}

static int make_default_root_signature(void)
{
	Dx12DescriptorRangeDesc srv_range;
	Dx12DescriptorRangeDesc smp_range;
	Dx12RootParamDesc params[4];
	Dx12RootSignatureDesc rs_desc;
	memset(&srv_range, 0, sizeof srv_range);
	srv_range.range_type = DX12_DESCRIPTOR_RANGE_TYPE_SRV;
	srv_range.num_descriptors = 20;
	srv_range.base_shader_register = 0;
	srv_range.register_space = 0;
	srv_range.offset_from_table_start = 0;

	memset(&smp_range, 0, sizeof smp_range);
	smp_range.range_type = DX12_DESCRIPTOR_RANGE_TYPE_SAMPLER;
	smp_range.num_descriptors = 20;
	smp_range.base_shader_register = 0;
	smp_range.register_space = 0;
	smp_range.offset_from_table_start = 0;

	memset(params, 0, sizeof params);
	params[0].parameter_type = DX12_ROOT_PARAMETER_TYPE_CBV;
	params[0].shader_visibility = DX12_SHADER_VISIBILITY_ALL;
	params[0].shader_register = 0;
	params[1].parameter_type = DX12_ROOT_PARAMETER_TYPE_CBV;
	params[1].shader_visibility = DX12_SHADER_VISIBILITY_ALL;
	params[1].shader_register = 1;
	params[2].parameter_type = DX12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
	params[2].shader_visibility = DX12_SHADER_VISIBILITY_ALL;
	params[2].ranges = &srv_range;
	params[2].num_ranges = 1;
	params[3].parameter_type = DX12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
	params[3].shader_visibility = DX12_SHADER_VISIBILITY_ALL;
	params[3].ranges = &smp_range;
	params[3].num_ranges = 1;

	memset(&rs_desc, 0, sizeof rs_desc);
	rs_desc.parameters = params;
	rs_desc.num_parameters = 4;
	rs_desc.flags = DX12_ROOT_SIGNATURE_FLAG_ALLOW_INPUT_ASSEMBLER_INPUT_LAYOUT;

	P.root_sig = (ID3D12RootSignature *)(uintptr_t)CTIL_N(host_dx12_create_root_signature)(
		(uint64_t)(uintptr_t)P.dev, (uint64_t)(uintptr_t)&rs_desc);
	return P.root_sig ? 0 : -1;
}

#if DX12P_WINDOW
static const GUID dx12p_IID_IDXGIFactory5 = {
	0x7632e1f5u, 0xee65u, 0x4dcau, { 0x87u, 0xfdu, 0x84u, 0xcdu, 0x75u, 0xf8u, 0x83u, 0x8du }
};
static const GUID dx12p_IID_IDXGISwapChain3 = {
	0x94d99bdbu, 0xf1f8u, 0x4ab0u, { 0xb2u, 0x36u, 0x7du, 0xa0u, 0x17u, 0x0eu, 0xdau, 0xb1u }
};

static uint64_t dx12p_now_ns(void)
{
	static LARGE_INTEGER freq;
	LARGE_INTEGER c;
	if (!freq.QuadPart)
		QueryPerformanceFrequency(&freq);
	QueryPerformanceCounter(&c);
	return (uint64_t)(c.QuadPart / freq.QuadPart) * 1000000000ull +
	       (uint64_t)(c.QuadPart % freq.QuadPart) * 1000000000ull / (uint64_t)freq.QuadPart;
}

static void dx12p_wake(void)
{
	if (P.open && P.window)
		CTIL_N(win_pump)();
}

static void release_swapchain_buffers(void)
{
	uint32_t i;
	for (i = 0; i < DX12P_SWAPCHAIN_BUFFERS; i++) {
		if (P.sc_buf[i]) {
			ID3D12Resource_Release(P.sc_buf[i]);
			P.sc_buf[i] = NULL;
		}
		P.sc_buf_fence[i] = 0;
	}
}

static int acquire_swapchain_buffers(void)
{
	uint32_t i;
	if (!P.swapchain || !P.sc_rtv_heap)
		return -1;
	for (i = 0; i < DX12P_SWAPCHAIN_BUFFERS; i++) {
		HRESULT hr = IDXGISwapChain3_GetBuffer(P.swapchain, i, &IID_ID3D12Resource, (void **)&P.sc_buf[i]);
		if (FAILED(hr) || !P.sc_buf[i]) {
			release_swapchain_buffers();
			return -1;
		}
		ID3D12Device_CreateRenderTargetView(P.dev, P.sc_buf[i], NULL,
						    heap_cpu_at(P.sc_rtv_heap, P.rtv_inc, i));
		P.sc_buf_fence[i] = 0;
	}
	return 0;
}

static void destroy_swapchain(void)
{
	if (P.sc_attached) {
		CTIL_N(win_dxgi_swapchain)(0, NULL);
		P.sc_attached = 0;
	}
	release_swapchain_buffers();
	if (P.sc_rtv_heap) {
		ID3D12DescriptorHeap_Release(P.sc_rtv_heap);
		P.sc_rtv_heap = NULL;
	}
	if (P.sc_waitable) {
		CloseHandle(P.sc_waitable);
		P.sc_waitable = NULL;
	}
	if (P.swapchain) {
		IDXGISwapChain3_Release(P.swapchain);
		P.swapchain = NULL;
	}
	P.sc_w = 0;
	P.sc_h = 0;
	P.sc_flags = 0;
	P.allow_tearing = 0;
}

static int create_swapchain(HWND hwnd, uint32_t w, uint32_t h)
{
	D3D12_DESCRIPTOR_HEAP_DESC hd;
	DXGI_SWAP_CHAIN_DESC1 scd;
	IDXGISwapChain1 *sc1 = NULL;
	IDXGIFactory5 *fac5 = NULL;
	BOOL tear_ok = FALSE;
	HRESULT hr;

	if (!hwnd || !P.factory || !P.queue || !P.dev)
		return -1;
	if (w == 0)
		w = 1;
	if (h == 0)
		h = 1;

	memset(&hd, 0, sizeof hd);
	hd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
	hd.NumDescriptors = DX12P_SWAPCHAIN_BUFFERS;
	hd.Flags = D3D12_DESCRIPTOR_HEAP_FLAG_NONE;
	if (FAILED(ID3D12Device_CreateDescriptorHeap(P.dev, &hd, &IID_ID3D12DescriptorHeap, (void **)&P.sc_rtv_heap)))
		return -1;

	P.allow_tearing = 0;
	if (DX12P_CAN(TEARING, ALLOW_TEARING) &&
	    SUCCEEDED(IDXGIFactory4_QueryInterface(P.factory, &dx12p_IID_IDXGIFactory5, (void **)&fac5)) && fac5) {
		if (SUCCEEDED(IDXGIFactory5_CheckFeatureSupport(fac5, DXGI_FEATURE_PRESENT_ALLOW_TEARING, &tear_ok,
								sizeof tear_ok)) &&
		    tear_ok)
			P.allow_tearing = 1;
		IDXGIFactory5_Release(fac5);
	}

	memset(&scd, 0, sizeof scd);
	scd.Width = w;
	scd.Height = h;
	scd.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
	scd.SampleDesc.Count = 1;
	scd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
	scd.BufferCount = DX12P_SWAPCHAIN_BUFFERS;
	scd.Scaling = DXGI_SCALING_STRETCH;
	scd.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;
	scd.AlphaMode = DXGI_ALPHA_MODE_UNSPECIFIED;
	if (P.allow_tearing)
		scd.Flags |= DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING;
	if (DX12P_CAN(WAIT, WAITABLE))
		scd.Flags |= DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT;

	hr = IDXGIFactory4_CreateSwapChainForHwnd(P.factory, (IUnknown *)P.queue, hwnd, &scd, NULL, NULL, &sc1);
	if (FAILED(hr) && (scd.Flags & DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING)) {
		P.allow_tearing = 0;
		scd.Flags &= ~(UINT)DXGI_SWAP_CHAIN_FLAG_ALLOW_TEARING;
		hr = IDXGIFactory4_CreateSwapChainForHwnd(P.factory, (IUnknown *)P.queue, hwnd, &scd, NULL, NULL, &sc1);
	}
	if (FAILED(hr) && (scd.Flags & DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT)) {
		scd.Flags &= ~(UINT)DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT;
		hr = IDXGIFactory4_CreateSwapChainForHwnd(P.factory, (IUnknown *)P.queue, hwnd, &scd, NULL, NULL, &sc1);
	}
	if (FAILED(hr) || !sc1) {
		fprintf(stderr, CTIL_NAME ": CreateSwapChainForHwnd failed (HRESULT 0x%08lX)\n", (unsigned long)hr);
		destroy_swapchain();
		return -1;
	}

	IDXGIFactory4_MakeWindowAssociation(P.factory, hwnd, DXGI_MWA_NO_ALT_ENTER);
	hr = IDXGISwapChain1_QueryInterface(sc1, &dx12p_IID_IDXGISwapChain3, (void **)&P.swapchain);
	IDXGISwapChain1_Release(sc1);
	if (FAILED(hr) || !P.swapchain) {
		fprintf(stderr, CTIL_NAME ": IDXGISwapChain3 QueryInterface failed (HRESULT 0x%08lX)\n",
			(unsigned long)hr);
		destroy_swapchain();
		return -1;
	}

	P.sc_w = w;
	P.sc_h = h;
	P.sc_fmt = scd.Format;
	P.sc_flags = scd.Flags;
	if (P.sc_flags & DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT) {
		IDXGISwapChain3_SetMaximumFrameLatency(P.swapchain, 1u);
		P.sc_waitable = IDXGISwapChain3_GetFrameLatencyWaitableObject(P.swapchain);
	}
	if (acquire_swapchain_buffers() != 0) {
		destroy_swapchain();
		return -1;
	}
	if (DX12P_CAN(ANCHOR, FRAME_STATS) && CTIL_N(win_dxgi_swapchain)(0, P.swapchain) == 0)
		P.sc_attached = 1;
	return 0;
}

static int resize_swapchain(uint32_t w, uint32_t h, DXGI_FORMAT fmt)
{
	HRESULT hr;
	if (!P.swapchain || w == 0 || h == 0)
		return -1;
	CTIL_N(host_dx12p_wait)();
	release_swapchain_buffers();
	hr = IDXGISwapChain3_ResizeBuffers(P.swapchain, DX12P_SWAPCHAIN_BUFFERS, w, h, fmt, P.sc_flags);
	if (FAILED(hr)) {
		fprintf(stderr, CTIL_NAME ": IDXGISwapChain3::ResizeBuffers(%ux%u) failed (HRESULT 0x%08lX)\n", w, h,
			(unsigned long)hr);
		return -1;
	}
	P.sc_w = w;
	P.sc_h = h;
	P.sc_fmt = fmt;
	return acquire_swapchain_buffers();
}

static DXGI_FORMAT compatible_swapchain_format(DXGI_FORMAT fmt)
{
	if (fmt == DXGI_FORMAT_B8G8R8A8_UNORM || fmt == DXGI_FORMAT_B8G8R8A8_UNORM_SRGB)
		return DXGI_FORMAT_B8G8R8A8_UNORM;
	if (fmt == DXGI_FORMAT_R8G8B8A8_UNORM || fmt == DXGI_FORMAT_R8G8B8A8_UNORM_SRGB)
		return DXGI_FORMAT_R8G8B8A8_UNORM;
	return DXGI_FORMAT_UNKNOWN;
}
#endif

#define DX12P_PSO_LIB_MAX_BYTES (32u << 20) /* 32 MiB cap for persisted ID3D12PipelineLibrary blobs */

static uint64_t pso_lib_fnv1a(uint64_t h, const uint8_t *data, size_t n)
{
	size_t i;
	for (i = 0; i < n; i++)
		h = (h ^ (uint64_t)data[i]) * 0x100000001B3ull;
	return h;
}

static void pso_lib_put_u32(uint8_t *p, uint32_t v)
{
	p[0] = (uint8_t)(v & 0xFFu);
	p[1] = (uint8_t)((v >> 8) & 0xFFu);
	p[2] = (uint8_t)((v >> 16) & 0xFFu);
	p[3] = (uint8_t)((v >> 24) & 0xFFu);
}

/* deterministic 128-bit blobcache key for this adapter's ID3D12PipelineLibrary:
 * FNV-1a over domain tag "dx12-pso-v1" and VendorId/DeviceId/SubSysId/Revision. */
static void pso_lib_key(const DXGI_ADAPTER_DESC1 *desc, uint64_t *lo, uint64_t *hi)
{
	static const uint8_t tag[11] = { 'd', 'x', '1', '2', '-', 'p', 's', 'o', '-', 'v', '1' };
	static const uint8_t tag_lo[2] = { 'l', 'o' };
	static const uint8_t tag_hi[2] = { 'h', 'i' };
	uint8_t buf[16];
	pso_lib_put_u32(buf + 0, (uint32_t)desc->VendorId);
	pso_lib_put_u32(buf + 4, (uint32_t)desc->DeviceId);
	pso_lib_put_u32(buf + 8, (uint32_t)desc->SubSysId);
	pso_lib_put_u32(buf + 12, (uint32_t)desc->Revision);
	*lo = pso_lib_fnv1a(pso_lib_fnv1a(pso_lib_fnv1a(0xCBF29CE484222325ull, tag, sizeof tag),
					  tag_lo, sizeof tag_lo),
			    buf, sizeof buf);
	*hi = pso_lib_fnv1a(pso_lib_fnv1a(pso_lib_fnv1a(0x84222325CBF29CE4ull, tag, sizeof tag),
					  tag_hi, sizeof tag_hi),
			    buf, sizeof buf);
}

static void pso_lib_open(void)
{
	DXGI_ADAPTER_DESC1 desc;
	uint8_t *buf = NULL;
	uint32_t cap = DX12P_PSO_LIB_MAX_BYTES;
	int32_t got = 0;
	HRESULT hr;

	P.dev1 = NULL;
	P.pso_lib = NULL;
	P.pso_lib_buf = NULL;
	CTIL_N(dx12_pso_lib) = NULL;
	CTIL_N(dx12_pso_lib_dirty) = 0;

	if (!P.dev || !P.adapter)
		return;
	if (FAILED(IDXGIAdapter1_GetDesc1(P.adapter, &desc)))
		return;
	hr = ID3D12Device_QueryInterface(P.dev, &IID_ID3D12Device1, (void **)&P.dev1);
	if (FAILED(hr) || !P.dev1) {
		P.dev1 = NULL;
		return;
	}

	pso_lib_key(&desc, &P.pso_lib_key_lo, &P.pso_lib_key_hi);
	while (cap >= (2u << 20)) {
		buf = (uint8_t *)malloc(cap);
		if (buf)
			break;
		cap >>= 1;
	}
	if (buf) {
		got = CTIL_N(host_blobcache_get)(P.pso_lib_key_lo, P.pso_lib_key_hi, buf, cap);
		if (got <= 0)
			got = 0;
	}

	hr = E_FAIL;
	if (got > 0) {
		hr = ID3D12Device1_CreatePipelineLibrary(
			P.dev1, buf, (SIZE_T)got, &IID_ID3D12PipelineLibrary, (void **)&P.pso_lib);
		if (SUCCEEDED(hr) && P.pso_lib) {
			P.pso_lib_buf = buf;
			buf = NULL;
		}
	}
	if (FAILED(hr) || !P.pso_lib) {
		P.pso_lib = NULL;
		hr = ID3D12Device1_CreatePipelineLibrary(
			P.dev1, NULL, 0, &IID_ID3D12PipelineLibrary, (void **)&P.pso_lib);
	}
	if (buf)
		free(buf);

	if (SUCCEEDED(hr) && P.pso_lib) {
		CTIL_N(dx12_pso_lib) = P.pso_lib;
	} else {
		P.pso_lib = NULL;
		ID3D12Device1_Release(P.dev1);
		P.dev1 = NULL;
	}
}

static void pso_lib_close(void)
{
	if (P.pso_lib) {
		if (CTIL_N(dx12_pso_lib_dirty)) {
			SIZE_T sz = ID3D12PipelineLibrary_GetSerializedSize(P.pso_lib);
			if (sz > 0 && sz <= DX12P_PSO_LIB_MAX_BYTES) {
				uint8_t *buf = (uint8_t *)malloc(sz);
				if (buf) {
					if (SUCCEEDED(ID3D12PipelineLibrary_Serialize(P.pso_lib, buf, sz)))
						CTIL_N(host_blobcache_put)(P.pso_lib_key_lo, P.pso_lib_key_hi,
									   buf, (uint32_t)sz);
					free(buf);
				}
			}
		}
		ID3D12PipelineLibrary_Release(P.pso_lib);
		P.pso_lib = NULL;
	}
	if (P.pso_lib_buf) {
		free(P.pso_lib_buf);
		P.pso_lib_buf = NULL;
	}
	CTIL_N(dx12_pso_lib) = NULL;
	CTIL_N(dx12_pso_lib_dirty) = 0;
	if (P.dev1) {
		ID3D12Device1_Release(P.dev1);
		P.dev1 = NULL;
	}
}

int32_t CTIL_N(host_dx12p_open)(uint32_t width, uint32_t height, uint32_t mode)
{
	D3D12_COMMAND_QUEUE_DESC qd;
	D3D12_DESCRIPTOR_HEAP_DESC hd;
	HRESULT hr;
	uint32_t i;
	uint32_t kind = mode & 3u;
	int want_win = 0;
#if DX12P_WINDOW
	static int wake_hooked;
	void *hwnd = NULL;
#endif
	if (P.open)
		return 0;
	if (kind == 1) {
#if DX12P_WINDOW
		want_win = 1;
#else
		fprintf(stderr, "present: dx12 window mode requires win_raw (not available in this build)\n");
		return -2;
#endif
	} else if (kind == 0) {
#if DX12P_WINDOW
		if (CTIL_N(win_available)())
			want_win = 1;
#endif
	}
	memset(&P, 0, sizeof P);
	DX12P_STATE_SYNC();
	CTIL_N(dx12_guard_drops_reset)();
	P.width = width;
	P.height = height;
	P.fullscreen = (mode & 4u) != 0;
	P.follow = (mode & 8u) == 0;
	P.up_want_local = (mode & 16u) != 0u;
	P.srv_root_slot = 2u;
	P.smp_root_slot = 3u;

#if DX12P_WINDOW
	if (want_win) {
		if (CTIL_N(win_open)(0, width, height, P.fullscreen ? CTIL_WIN_OPEN_FULLSCREEN : 0) != 0)
			return -2;
		P.window = 1;
	}
#else
	(void)want_win;
#endif

	if (CTIL_N(dx12_enable_debug_layer)() != 0) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}

	if (CTIL_N(dx12_select_adapter)(&P.factory, &P.adapter, P.adapter_name, sizeof P.adapter_name) != 0) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}

	hr = D3D12CreateDevice((IUnknown *)P.adapter, D3D_FEATURE_LEVEL_12_0, &IID_ID3D12Device, (void **)&P.dev);
	if (FAILED(hr))
		hr = D3D12CreateDevice((IUnknown *)P.adapter, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device,
				       (void **)&P.dev);
	if (FAILED(hr) || !P.dev) {
		fprintf(stderr, CTIL_NAME ": D3D12CreateDevice failed (HRESULT 0x%08lX)\n", (unsigned long)hr);
		CTIL_N(host_dx12p_close)();
		return -1;
	}
	CTIL_N(dx12_device) = P.dev;
	CTIL_N(dx12_query_architecture)(P.dev);
	if (CTIL_N(dx12_attach_info_queue)(P.dev) != 0) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}
	pso_lib_open();
	fprintf(stderr, CTIL_NAME ": D3D12 adapter \"%s\" (debug layer: %s, UMA: %u, CC-UMA: %u)\n", P.adapter_name,
		CTIL_N(host_dx12_debug_active)() ? "active" : "off",
		(unsigned)DX12P_IS_UMA(),
		(unsigned)DX12P_IS_CC_UMA());

	memset(&qd, 0, sizeof qd);
	qd.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
	qd.Priority = D3D12_COMMAND_QUEUE_PRIORITY_NORMAL;
	hr = ID3D12Device_CreateCommandQueue(P.dev, &qd, &IID_ID3D12CommandQueue, (void **)&P.queue);
	if (FAILED(hr) || !P.queue) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}

	for (i = 0; i < DX12P_IN_FLIGHT; i++) {
		hr = ID3D12Device_CreateCommandAllocator(P.dev, D3D12_COMMAND_LIST_TYPE_DIRECT,
							 &IID_ID3D12CommandAllocator, (void **)&P.alloc[i]);
		if (FAILED(hr) || !P.alloc[i]) {
			CTIL_N(host_dx12p_close)();
			return -1;
		}
	}

	hr = ID3D12Device_CreateCommandList(P.dev, 0, D3D12_COMMAND_LIST_TYPE_DIRECT, P.alloc[0], NULL,
					    &IID_ID3D12GraphicsCommandList, (void **)&P.cl);
	if (FAILED(hr) || !P.cl) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}
	ID3D12GraphicsCommandList_Close(P.cl);

	hr = ID3D12Device_CreateFence(P.dev, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, (void **)&P.fence);
	if (FAILED(hr) || !P.fence) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}
	P.fence_event = CreateEventA(NULL, FALSE, FALSE, NULL);
	if (!P.fence_event) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}

	memset(&hd, 0, sizeof hd);
	hd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
	hd.NumDescriptors = DX12P_MAX_IMAGES;
	hd.Flags = D3D12_DESCRIPTOR_HEAP_FLAG_NONE;
	if (FAILED(ID3D12Device_CreateDescriptorHeap(P.dev, &hd, &IID_ID3D12DescriptorHeap, (void **)&P.rtv_heap))) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}
	hd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_DSV;
	hd.NumDescriptors = DX12P_MAX_IMAGES;
	if (FAILED(ID3D12Device_CreateDescriptorHeap(P.dev, &hd, &IID_ID3D12DescriptorHeap, (void **)&P.dsv_heap))) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}
	hd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV;
	hd.NumDescriptors = DX12P_MAX_IMAGES + DX12P_MAX_EXTRA_SRV + 16u + DX12P_MAX_EXTRA_CBV;
	hd.Flags = D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE;
	if (FAILED(ID3D12Device_CreateDescriptorHeap(P.dev, &hd, &IID_ID3D12DescriptorHeap, (void **)&P.srv_heap))) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}
	hd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER;
	hd.NumDescriptors = DX12P_MAX_SAMPLERS;
	hd.Flags = D3D12_DESCRIPTOR_HEAP_FLAG_SHADER_VISIBLE;
	if (FAILED(ID3D12Device_CreateDescriptorHeap(P.dev, &hd, &IID_ID3D12DescriptorHeap, (void **)&P.sampler_heap))) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}
	hd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV;
	hd.NumDescriptors = DX12P_MAX_IMAGES + DX12P_MAX_SRV_VIEWS + 1u;
	hd.Flags = D3D12_DESCRIPTOR_HEAP_FLAG_NONE;
	if (FAILED(ID3D12Device_CreateDescriptorHeap(P.dev, &hd, &IID_ID3D12DescriptorHeap, (void **)&P.srv_cpu_heap))) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}
	hd.Type = D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER;
	hd.NumDescriptors = DX12P_MAX_SAMPLER_DEFS + 1u;
	hd.Flags = D3D12_DESCRIPTOR_HEAP_FLAG_NONE;
	if (FAILED(ID3D12Device_CreateDescriptorHeap(P.dev, &hd, &IID_ID3D12DescriptorHeap, (void **)&P.smp_cpu_heap))) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}

	P.rtv_inc = ID3D12Device_GetDescriptorHandleIncrementSize(P.dev, D3D12_DESCRIPTOR_HEAP_TYPE_RTV);
	P.dsv_inc = ID3D12Device_GetDescriptorHandleIncrementSize(P.dev, D3D12_DESCRIPTOR_HEAP_TYPE_DSV);
	P.srv_inc = ID3D12Device_GetDescriptorHandleIncrementSize(P.dev, D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
	P.sampler_inc = ID3D12Device_GetDescriptorHandleIncrementSize(P.dev, D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER);

	{
		D3D12_SHADER_RESOURCE_VIEW_DESC ns;
		D3D12_SAMPLER_DESC nsmp;
		memset(&ns, 0, sizeof ns);
		ns.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
		ns.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
		ns.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
		ns.Texture2D.MipLevels = 1;
		ID3D12Device_CreateShaderResourceView(
			P.dev, NULL, &ns, heap_cpu_at(P.srv_cpu_heap, P.srv_inc, DX12P_MAX_IMAGES + DX12P_MAX_SRV_VIEWS));
		memset(&nsmp, 0, sizeof nsmp);
		nsmp.Filter = D3D12_FILTER_MIN_MAG_MIP_POINT;
		nsmp.AddressU = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
		nsmp.AddressV = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
		nsmp.AddressW = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
		nsmp.MaxAnisotropy = 1;
		nsmp.ComparisonFunc = D3D12_COMPARISON_FUNC_NEVER;
		nsmp.MaxLOD = D3D12_FLOAT32_MAX;
		ID3D12Device_CreateSampler(
			P.dev, &nsmp, heap_cpu_at(P.smp_cpu_heap, P.sampler_inc, DX12P_MAX_SAMPLER_DEFS));
		{
			D3D12_UNORDERED_ACCESS_VIEW_DESC nuav;
			uint32_t u;
			memset(&nuav, 0, sizeof nuav);
			nuav.Format = DXGI_FORMAT_R32_TYPELESS;
			nuav.ViewDimension = D3D12_UAV_DIMENSION_BUFFER;
			nuav.Buffer.NumElements = 1;
			nuav.Buffer.Flags = D3D12_BUFFER_UAV_FLAG_RAW;
			for (u = 0; u < 16u; u++) {
				ID3D12Device_CreateUnorderedAccessView(
					P.dev, NULL, NULL, &nuav,
					heap_cpu_at(P.srv_heap, P.srv_inc, DX12P_MAX_IMAGES + DX12P_MAX_EXTRA_SRV + u));
			}
		}
	}

	if (make_upload_ring() != 0) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}
	if (create_committed_buf(DX12P_TEX_STAGE_SIZE, D3D12_HEAP_TYPE_UPLOAD, D3D12_RESOURCE_STATE_GENERIC_READ,
				 &P.tex_stage_buf) != 0 ||
	    FAILED(ID3D12Resource_Map(P.tex_stage_buf, 0, NULL, (void **)&P.tex_stage_ptr))) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}
	P.wb_ptr = (uint8_t *)calloc(1, DX12P_WRITEBACK_SIZE);
	if (!P.wb_ptr) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}
	if (make_default_root_signature() != 0) {
		CTIL_N(host_dx12p_close)();
		return -1;
	}

#if DX12P_WINDOW
	if (P.window) {
		if (CTIL_N(win_dxgi_hwnd)(0, &hwnd) != 0 || !hwnd ||
		    create_swapchain((HWND)hwnd, width, height) != 0) {
			CTIL_N(host_dx12p_close)();
			return -2;
		}
		if (!wake_hooked && CTIL_N(host_frame_on)()) {
			wake_hooked = 1;
			CTIL_N(frame_on_wake)(dx12p_wake);
		}
	}
#endif

	CTIL_N(dx12_poll_debug_messages)("open");
	P.open = 1;
	return 0;
}

void CTIL_N(host_dx12p_close)(void)
{
	uint32_t i;
	if (P.open || P.fence)
		CTIL_N(host_dx12p_wait)();
#if DX12P_WINDOW
	destroy_swapchain();
	if (P.window) {
		CTIL_N(win_close)(0);
		P.window = 0;
	}
#endif
	for (i = 0; i < DX12P_IN_FLIGHT; i++)
		drain_retire(i);
	for (i = 0; i < P.nimg; i++) {
		if (P.img[i].res) {
			ID3D12Resource_Release(P.img[i].res);
			P.img[i].res = NULL;
		}
	}
	P.nimg = 0;
	if (P.root_sig) {
		ID3D12RootSignature_Release(P.root_sig);
		P.root_sig = NULL;
	}
	if (P.read_buf) {
		ID3D12Resource_Release(P.read_buf);
		P.read_buf = NULL;
	}
	free(P.read_host);
	P.read_host = NULL;
	P.read_host_cap = 0;
	if (P.wb_staging) {
		ID3D12Resource_Release(P.wb_staging);
		P.wb_staging = NULL;
	}
	free(P.wb_ptr);
	P.wb_ptr = NULL;
	if (P.tex_stage_buf) {
		ID3D12Resource_Unmap(P.tex_stage_buf, 0, NULL);
		ID3D12Resource_Release(P.tex_stage_buf);
		P.tex_stage_buf = NULL;
		P.tex_stage_ptr = NULL;
	}
	free(P.tex_cpu_buf);
	P.tex_cpu_buf = NULL;
	P.tex_cpu_cap = 0;
	P.tex_cpu_base = 0;
	P.tex_cpu_len = 0;
	if (P.upload_buf) {
		ID3D12Resource_Unmap(P.upload_buf, 0, NULL);
		ID3D12Resource_Release(P.upload_buf);
		P.upload_buf = NULL;
		P.upload_ptr = NULL;
	}
	for (i = 0; i < P.nshaders; i++) {
		free(P.shaders[i]);
		P.shaders[i] = NULL;
	}
	P.nshaders = 0;
	if (P.smp_cpu_heap) {
		ID3D12DescriptorHeap_Release(P.smp_cpu_heap);
		P.smp_cpu_heap = NULL;
	}
	if (P.srv_cpu_heap) {
		ID3D12DescriptorHeap_Release(P.srv_cpu_heap);
		P.srv_cpu_heap = NULL;
	}
	if (P.sampler_heap) {
		ID3D12DescriptorHeap_Release(P.sampler_heap);
		P.sampler_heap = NULL;
	}
	if (P.srv_heap) {
		ID3D12DescriptorHeap_Release(P.srv_heap);
		P.srv_heap = NULL;
	}
	if (P.dsv_heap) {
		ID3D12DescriptorHeap_Release(P.dsv_heap);
		P.dsv_heap = NULL;
	}
	if (P.rtv_heap) {
		ID3D12DescriptorHeap_Release(P.rtv_heap);
		P.rtv_heap = NULL;
	}
	if (P.fence_event) {
		CloseHandle(P.fence_event);
		P.fence_event = NULL;
	}
	if (P.fence) {
		ID3D12Fence_Release(P.fence);
		P.fence = NULL;
	}
	CTIL_N(dx12_guard_drops_report)();
	CTIL_N(dx12_reset_architecture)();
	if (P.cl) {
		ID3D12GraphicsCommandList_Release(P.cl);
		P.cl = NULL;
	}
	for (i = 0; i < DX12P_IN_FLIGHT; i++) {
		if (P.alloc[i]) {
			ID3D12CommandAllocator_Release(P.alloc[i]);
			P.alloc[i] = NULL;
		}
	}
	if (P.queue) {
		ID3D12CommandQueue_Release(P.queue);
		P.queue = NULL;
	}
	pso_lib_close();
	CTIL_N(dx12_detach_info_queue)();
	if (P.dev) {
		ID3D12Device_Release(P.dev);
		P.dev = NULL;
	}
	CTIL_N(dx12_device) = NULL;
	if (P.adapter) {
		IDXGIAdapter1_Release(P.adapter);
		P.adapter = NULL;
	}
	if (P.factory) {
		IDXGIFactory4_Release(P.factory);
		P.factory = NULL;
	}
	P.last_shown_img = 0;
	P.read_stale = 0;
	P.up_local = 0;
	P.up_want_local = 0;
	P.open = 0;
}

uint64_t CTIL_N(host_dx12p_device)(void) { return (uint64_t)(uintptr_t)P.dev; }
uint64_t CTIL_N(host_dx12p_queue)(void) { return (uint64_t)(uintptr_t)P.queue; }
uint64_t CTIL_N(host_dx12p_root_signature)(void) { return (uint64_t)(uintptr_t)P.root_sig; }
uint64_t CTIL_N(host_dx12p_srv_heap)(void) { return (uint64_t)(uintptr_t)P.srv_heap; }
uint64_t CTIL_N(host_dx12p_sampler_heap)(void) { return (uint64_t)(uintptr_t)P.sampler_heap; }
uint64_t CTIL_N(host_dx12p_rtv_heap)(void) { return (uint64_t)(uintptr_t)P.rtv_heap; }
uint64_t CTIL_N(host_dx12p_dsv_heap)(void) { return (uint64_t)(uintptr_t)P.dsv_heap; }
const char *CTIL_N(host_dx12p_adapter_name)(void) { return P.adapter_name[0] ? P.adapter_name : "none"; }

int32_t CTIL_N(host_dx12p_debug_errors)(void)
{
	return CTIL_N(dx12_total_debug_errors)();
}

uint32_t CTIL_N(host_dx12p_guard_drops)(void)
{
	return CTIL_N(dx12_guard_drops_count)();
}

int32_t CTIL_N(host_dx12p_poll)(void)
{
#if DX12P_WINDOW
	if (P.window) {
		CTIL_N(win_pump)();
		return (CTIL_N(host_win_get)(0, CTIL_WIN_GET_FLAGS) & CTIL_WIN_CLOSE) != 0 ? 1 : 0;
	}
#endif
	return 0;
}

void CTIL_N(host_dx12p_title)(uint32_t c)
{
	if (c == 0) {
		P.title_buf[P.title_len] = '\0';
		P.title_len = 0;
	} else if (P.title_len + 1 < sizeof P.title_buf) {
		P.title_buf[P.title_len++] = (char)c;
	}
#if DX12P_WINDOW
	if (P.window)
		CTIL_N(host_win_title)(0, c);
#endif
}

void CTIL_N(host_dx12p_title_fact)(uint32_t which)
{
	const char *s = "?";
	if (which == 1)
		s = P.adapter_name[0] ? P.adapter_name : "no device";
	else if (which == 2)
		s = XSPE_COMMIT;
	for (; *s; s++)
		CTIL_N(host_dx12p_title)((uint32_t)(unsigned char)*s);
}

void CTIL_N(host_dx12p_video_mode)(uint32_t width, uint32_t height)
{
#if DX12P_WINDOW
	if (P.window && P.follow && !P.fullscreen && width > 0 && height > 0)
		CTIL_N(host_win_want)(0, CTIL_WIN_WANT_FIT, (width & 0xFFFFu) | ((height & 0xFFFFu) << 16));
#else
	(void)width;
	(void)height;
#endif
}

uint32_t CTIL_N(host_dx12p_surface_size)(void)
{
#if DX12P_WINDOW
	if (P.window && P.sc_w > 0 && P.sc_h > 0)
		return (P.sc_w & 0xFFFFu) | ((P.sc_h & 0xFFFFu) << 16);
#endif
	return (P.width & 0xFFFFu) | ((P.height & 0xFFFFu) << 16);
}

void CTIL_N(host_dx12p_show_rect)(uint32_t x, uint32_t y, uint32_t w, uint32_t h)
{
	P.rect_x = x;
	P.rect_y = y;
	P.rect_w = w;
	P.rect_h = h;
}

/* ---- Images & textures ------------------------------------------------------------------------- */

static uint32_t alloc_image_slot(void)
{
	uint32_t i;
	for (i = 0; i < P.nimg; i++)
		if (!P.img[i].res)
			return i;
	if (P.nimg >= DX12P_MAX_IMAGES)
		return DX12P_MAX_IMAGES;
	return P.nimg++;
}

static DXGI_FORMAT srv_format_for_depth(DXGI_FORMAT fmt)
{
	switch (fmt) {
	case DXGI_FORMAT_D16_UNORM:
		return DXGI_FORMAT_R16_UNORM;
	case DXGI_FORMAT_D32_FLOAT:
		return DXGI_FORMAT_R32_FLOAT;
	case DXGI_FORMAT_D24_UNORM_S8_UINT:
		return DXGI_FORMAT_R24_UNORM_X8_TYPELESS;
	case DXGI_FORMAT_D32_FLOAT_S8X24_UINT:
		return DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS;
	default:
		return fmt;
	}
}

static void dx12p_target_reset(struct dx12p_target *t)
{
	uint32_t next_gen = t->gen + 1u;
	memset(t, 0, sizeof *t);
	t->gen = next_gen ? next_gen : 1u;
}

static uint64_t dx12p_srv_key(uint32_t sv)
{
	if (sv == 0u)
		return 0ull;
	if (sv <= DX12P_MAX_IMAGES)
		return ((uint64_t)P.img[sv - 1u].gen << 32) | (uint64_t)sv;
	if (sv <= DX12P_MAX_IMAGES + DX12P_MAX_SRV_VIEWS)
		return ((uint64_t)P.srv_gen[sv - 1u - DX12P_MAX_IMAGES] << 32) | (uint64_t)sv;
	return 0ull;
}

static uint32_t dx12p_register_image_slot(uint32_t idx, ID3D12Resource *res, uint32_t width, uint32_t height,
	DXGI_FORMAT fmt, D3D12_RESOURCE_STATES init_state, int depth)
{
	struct dx12p_target *t = &P.img[idx];
	dx12p_target_reset(t);
	t->res = res;
	t->w = width;
	t->h = height;
	t->d = 1;
	t->layers = 1;
	t->levels = 1;
	t->fmt = fmt;
	t->state = init_state;
	t->is_depth = depth;

	if (depth) {
		D3D12_DEPTH_STENCIL_VIEW_DESC dsv;
		D3D12_SHADER_RESOURCE_VIEW_DESC srv;
		memset(&dsv, 0, sizeof dsv);
		dsv.Format = fmt;
		dsv.ViewDimension = D3D12_DSV_DIMENSION_TEXTURE2D;
		ID3D12Device_CreateDepthStencilView(P.dev, res, &dsv, heap_cpu_at(P.dsv_heap, P.dsv_inc, idx));
		t->has_dsv = 1;
		memset(&srv, 0, sizeof srv);
		srv.Format = srv_format_for_depth(fmt);
		srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
		srv.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
		srv.Texture2D.MipLevels = 1;
		ID3D12Device_CreateShaderResourceView(P.dev, res, &srv, heap_cpu_at(P.srv_heap, P.srv_inc, idx));
		ID3D12Device_CreateShaderResourceView(P.dev, res, &srv, heap_cpu_at(P.srv_cpu_heap, P.srv_inc, idx));
		t->has_srv = 1;
	} else {
		ID3D12Device_CreateRenderTargetView(P.dev, res, NULL, heap_cpu_at(P.rtv_heap, P.rtv_inc, idx));
		t->has_rtv = 1;
		ID3D12Device_CreateShaderResourceView(P.dev, res, NULL, heap_cpu_at(P.srv_heap, P.srv_inc, idx));
		ID3D12Device_CreateShaderResourceView(P.dev, res, NULL, heap_cpu_at(P.srv_cpu_heap, P.srv_inc, idx));
		t->has_srv = 1;
	}
	CTIL_N(dx12_poll_debug_messages)("host_dx12p_image_views");
	return idx + 1u;
}

static uint32_t dx12p_image_create_ex(uint32_t width, uint32_t height, uint32_t format,
	const Dx12ClearValue *clear_val, int shared)
{
	D3D12_HEAP_PROPERTIES hp;
	D3D12_RESOURCE_DESC rd;
	D3D12_CLEAR_VALUE cv;
	D3D12_RESOURCE_STATES init_state;
	D3D12_HEAP_FLAGS heap_flags;
	DXGI_FORMAT fmt = (DXGI_FORMAT)format;
	ID3D12Resource *res = NULL;
	uint32_t idx;
	int depth;
	HRESULT hr;

	if (!P.open || !P.dev || width == 0 || height == 0 || fmt == DXGI_FORMAT_UNKNOWN)
		return 0;
	idx = alloc_image_slot();
	if (idx >= DX12P_MAX_IMAGES)
		return 0;
	depth = is_depth_format(fmt);
	heap_flags = shared ? D3D12_HEAP_FLAG_SHARED : D3D12_HEAP_FLAG_NONE;
	init_state = shared ? D3D12_RESOURCE_STATE_COMMON
			    : (depth ? D3D12_RESOURCE_STATE_DEPTH_WRITE : D3D12_RESOURCE_STATE_RENDER_TARGET);

	memset(&hp, 0, sizeof hp);
	hp.Type = D3D12_HEAP_TYPE_DEFAULT;
	hp.CreationNodeMask = 1;
	hp.VisibleNodeMask = 1;
	memset(&rd, 0, sizeof rd);
	rd.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
	rd.Width = width;
	rd.Height = height;
	rd.DepthOrArraySize = 1;
	rd.MipLevels = 1;
	rd.Format = depth ? depth_typeless_format(fmt) : fmt;
	rd.SampleDesc.Count = 1;
	rd.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
	rd.Flags = depth ? D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL
			 : (D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET |
			    (shared ? D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS : D3D12_RESOURCE_FLAG_NONE));

	/* Always provide pOptimizedClearValue to preserve hardware fast-clear (DCC/Z-compression). */
	memset(&cv, 0, sizeof cv);
	cv.Format = fmt;
	if (depth) {
		cv.DepthStencil.Depth = clear_val ? clear_val->depth : 1.0f;
		cv.DepthStencil.Stencil = clear_val ? clear_val->stencil : 0;
	} else if (clear_val) {
		memcpy(cv.Color, clear_val->color, sizeof cv.Color);
	} else {
		cv.Color[0] = 0.0f;
		cv.Color[1] = 0.0f;
		cv.Color[2] = 0.0f;
		cv.Color[3] = 1.0f;
	}

	hr = ID3D12Device_CreateCommittedResource(P.dev, &hp, heap_flags, &rd, init_state, &cv,
						  &IID_ID3D12Resource, (void **)&res);
	CTIL_N(dx12_poll_debug_messages)(shared ? "host_dx12p_image_shared" : "host_dx12p_image");
	if (FAILED(hr) || !res)
		return 0;
	return dx12p_register_image_slot(idx, res, width, height, fmt, init_state, depth);
}

uint32_t CTIL_N(host_dx12p_image_clear)(uint32_t width, uint32_t height, uint32_t format,
	const Dx12ClearValue *clear_val)
{
	return dx12p_image_create_ex(width, height, format, clear_val, 0);
}

uint32_t CTIL_N(host_dx12p_image)(uint32_t width, uint32_t height, uint32_t format)
{
	return CTIL_N(host_dx12p_image_clear)(width, height, format, NULL);
}

uint32_t CTIL_N(host_dx12p_image_shared)(uint32_t width, uint32_t height, uint32_t format)
{
	return dx12p_image_create_ex(width, height, format, NULL, 1);
}

uint64_t CTIL_N(host_dx12p_image_export_handle)(uint32_t image)
{
	if (!P.open || !P.dev || image == 0 || image > P.nimg || !P.img[image - 1u].res)
		return 0;
	return CTIL_N(host_dx12_create_shared_handle)(
		(uint64_t)(uintptr_t)P.dev, (uint64_t)(uintptr_t)P.img[image - 1u].res, 0u);
}

uint32_t CTIL_N(host_dx12p_image_import_handle)(uint64_t nt_handle, uint32_t width, uint32_t height, uint32_t format)
{
	DXGI_FORMAT fmt = (DXGI_FORMAT)format;
	ID3D12Resource *res;
	uint32_t idx;
	int depth;
	if (!P.open || !P.dev || !nt_handle || width == 0 || height == 0 || fmt == DXGI_FORMAT_UNKNOWN)
		return 0;
	idx = alloc_image_slot();
	if (idx >= DX12P_MAX_IMAGES)
		return 0;
	res = (ID3D12Resource *)(uintptr_t)CTIL_N(host_dx12_open_shared_handle)(
		(uint64_t)(uintptr_t)P.dev, nt_handle, DX12_SHARED_KIND_RESOURCE);
	if (!res)
		return 0;
	depth = is_depth_format(fmt);
	return dx12p_register_image_slot(idx, res, width, height, fmt, D3D12_RESOURCE_STATE_COMMON, depth);
}

int32_t CTIL_N(host_dx12p_close_handle)(uint64_t nt_handle)
{
	return CTIL_N(host_dx12_close_shared_handle)(nt_handle);
}

static int is_stencil_srv_format(DXGI_FORMAT fmt)
{
	return fmt == DXGI_FORMAT_X24_TYPELESS_G8_UINT || fmt == DXGI_FORMAT_X32_TYPELESS_G8X24_UINT;
}

static uint32_t depth_copy_bytes(DXGI_FORMAT fmt, uint32_t aspect)
{
	if (aspect)
		return 1u;
	if (fmt == DXGI_FORMAT_D16_UNORM)
		return 2u;
	return 4u;
}

static int dx12p_texture_desc_valid(uint32_t width, uint32_t height, uint32_t depth, uint32_t layers,
	uint32_t levels, int is_3d, int is_cube, int is_depth, DXGI_FORMAT res_fmt)
{
	uint32_t eff_depth = is_3d ? (depth ? depth : 1u) : 1u;
	uint32_t eff_layers = is_3d ? 1u : (layers ? layers : 1u);
	uint32_t eff_levels = levels ? levels : 1u;
	uint32_t max_dim = width > height ? width : height;
	uint32_t max_levels = 1u;
	uint32_t m;

	if (width == 0 || height == 0 || res_fmt == DXGI_FORMAT_UNKNOWN)
		return 0;
	if (is_depth && is_3d)
		return 0;
	if (is_3d) {
		if (width > 2048u || height > 2048u || eff_depth > 2048u)
			return 0;
		if (eff_depth > max_dim)
			max_dim = eff_depth;
	} else {
		if (width > 16384u || height > 16384u || eff_layers > 2048u)
			return 0;
		if (is_cube && (width != height || eff_layers != 6u))
			return 0;
	}
	for (m = max_dim; m > 1u; m >>= 1)
		max_levels++;
	if (eff_levels > max_levels || eff_levels > 15u)
		return 0;
	return 1;
}

uint32_t CTIL_N(host_dx12p_texture)(uint32_t width, uint32_t height, uint32_t depth, uint32_t layers, uint32_t levels,
	uint32_t format, uint32_t flags)
{
	D3D12_HEAP_PROPERTIES hp;
	D3D12_RESOURCE_DESC rd;
	D3D12_SHADER_RESOURCE_VIEW_DESC srv;
	DXGI_FORMAT fmt = (DXGI_FORMAT)format;
	int is_depth = is_depth_format(fmt);
	DXGI_FORMAT res_fmt = is_depth ? depth_typeless_format(fmt) : fmt;
	DXGI_FORMAT srv_fmt = srv_format_for_depth(fmt);
	ID3D12Resource *res = NULL;
	struct dx12p_target *t;
	uint32_t idx;
	int is_3d = (flags & 2u) != 0 || depth > 1u;
	int is_cube = !is_3d && (flags & 4u) != 0 && (layers == 6u);
	int is_uma_direct = 0;
	HRESULT hr = E_FAIL;

	if (!P.open || !P.dev)
		return 0;
	if (!dx12p_texture_desc_valid(width, height, depth, layers, levels, is_3d, is_cube, is_depth, res_fmt))
		return 0;
	idx = alloc_image_slot();
	if (idx >= DX12P_MAX_IMAGES)
		return 0;

	memset(&rd, 0, sizeof rd);
	rd.Dimension = is_3d ? D3D12_RESOURCE_DIMENSION_TEXTURE3D : D3D12_RESOURCE_DIMENSION_TEXTURE2D;
	rd.Width = width;
	rd.Height = height;
	rd.DepthOrArraySize = (UINT16)(is_3d ? (depth ? depth : 1u) : (layers ? layers : 1u));
	rd.MipLevels = (UINT16)(levels ? levels : 1u);
	rd.Format = res_fmt;
	rd.SampleDesc.Count = 1;
	rd.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
	rd.Flags = D3D12_RESOURCE_FLAG_NONE;
	if (is_depth)
		rd.Flags |= D3D12_RESOURCE_FLAG_ALLOW_DEPTH_STENCIL;
	else if (flags & 1u)
		rd.Flags |= D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;

	/* On UMA adapters, try a direct CPU-accessible CUSTOM L0 heap so eligible
	   2D sampled textures can use WriteToSubresource without a staging copy. */
	if (DX12P_IS_UMA() && !is_depth && !(flags & 1u) && !is_3d && !is_cube) {
		memset(&hp, 0, sizeof hp);
		hp.Type = D3D12_HEAP_TYPE_CUSTOM;
		hp.CPUPageProperty = DX12P_IS_CC_UMA()
			? D3D12_CPU_PAGE_PROPERTY_WRITE_BACK
			: D3D12_CPU_PAGE_PROPERTY_WRITE_COMBINE;
		hp.MemoryPoolPreference = D3D12_MEMORY_POOL_L0;
		hp.CreationNodeMask = 1;
		hp.VisibleNodeMask = 1;
		hr = ID3D12Device_CreateCommittedResource(P.dev, &hp, D3D12_HEAP_FLAG_NONE, &rd,
							  D3D12_RESOURCE_STATE_COPY_DEST, NULL, &IID_ID3D12Resource,
							  (void **)&res);
		if (SUCCEEDED(hr) && res) {
			is_uma_direct = 1;
		} else {
			res = NULL;
		}
	}

	if (!res) {
		memset(&hp, 0, sizeof hp);
		hp.Type = D3D12_HEAP_TYPE_DEFAULT;
		hp.CreationNodeMask = 1;
		hp.VisibleNodeMask = 1;
		hr = ID3D12Device_CreateCommittedResource(P.dev, &hp, D3D12_HEAP_FLAG_NONE, &rd,
							  D3D12_RESOURCE_STATE_COPY_DEST, NULL, &IID_ID3D12Resource,
							  (void **)&res);
	}
	CTIL_N(dx12_poll_debug_messages)("host_dx12p_texture");
	if (FAILED(hr) || !res)
		return 0;

	t = &P.img[idx];
	dx12p_target_reset(t);
	t->res = res;
	t->w = width;
	t->h = height;
	t->d = is_3d ? (depth ? depth : 1u) : 1u;
	t->layers = is_3d ? 1u : (layers ? layers : 1u);
	t->levels = levels ? levels : 1u;
	t->fmt = fmt;
	t->state = D3D12_RESOURCE_STATE_COPY_DEST;
	t->is_depth = is_depth;
	t->is_uma_direct = is_uma_direct;
	t->flags = flags | 8u;

	memset(&srv, 0, sizeof srv);
	srv.Format = srv_fmt;
	srv.Shader4ComponentMapping = D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
	if (is_3d) {
		srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE3D;
		srv.Texture3D.MipLevels = t->levels;
	} else if (is_cube) {
		srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURECUBE;
		srv.TextureCube.MipLevels = t->levels;
	} else if (t->layers > 1u) {
		srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2DARRAY;
		srv.Texture2DArray.MipLevels = t->levels;
		srv.Texture2DArray.ArraySize = t->layers;
	} else {
		srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
		srv.Texture2D.MipLevels = t->levels;
	}
	ID3D12Device_CreateShaderResourceView(P.dev, res, &srv, heap_cpu_at(P.srv_heap, P.srv_inc, idx));
	ID3D12Device_CreateShaderResourceView(P.dev, res, &srv, heap_cpu_at(P.srv_cpu_heap, P.srv_inc, idx));
	t->has_srv = 1;
	if (flags & 1u) {
		if (is_depth) {
			D3D12_DEPTH_STENCIL_VIEW_DESC dsv;
			memset(&dsv, 0, sizeof dsv);
			dsv.Format = fmt;
			dsv.ViewDimension = D3D12_DSV_DIMENSION_TEXTURE2D;
			ID3D12Device_CreateDepthStencilView(P.dev, res, &dsv, heap_cpu_at(P.dsv_heap, P.dsv_inc, idx));
			t->has_dsv = 1;
		} else {
			ID3D12Device_CreateRenderTargetView(P.dev, res, NULL, heap_cpu_at(P.rtv_heap, P.rtv_inc, idx));
			t->has_rtv = 1;
		}
	}
	CTIL_N(dx12_poll_debug_messages)("host_dx12p_texture_srv");
	return idx + 1u;
}

uint64_t CTIL_N(host_dx12p_image_handle)(uint32_t image)
{
	if (image == 0 || image > P.nimg)
		return 0;
	return (uint64_t)(uintptr_t)P.img[image - 1u].res;
}

uint32_t CTIL_N(host_dx12p_image_format)(uint32_t image)
{
	if (!P.open || image == 0 || image > P.nimg || !P.img[image - 1u].res)
		return 0;
	return (uint32_t)P.img[image - 1u].fmt;
}

uint32_t CTIL_N(host_dx12p_image_size)(uint32_t image)
{
	struct dx12p_target *t;
	if (!P.open || image == 0 || image > P.nimg || !P.img[image - 1u].res)
		return 0;
	t = &P.img[image - 1u];
	return (t->w & 0xFFFFu) | ((t->h & 0xFFFFu) << 16);
}

uint64_t CTIL_N(host_dx12p_image_view)(uint32_t image)
{
	struct dx12p_target *t;
	if (!P.open || image == 0 || image > P.nimg || !P.img[image - 1u].res)
		return 0;
	t = &P.img[image - 1u];
	if (t->has_dsv)
		return (uint64_t)heap_cpu_at(P.dsv_heap, P.dsv_inc, image - 1u).ptr;
	if (t->has_rtv)
		return (uint64_t)heap_cpu_at(P.rtv_heap, P.rtv_inc, image - 1u).ptr;
	return 0;
}

uint64_t CTIL_N(host_dx12p_image_srv_cpu)(uint32_t image)
{
	if (!P.open || image == 0 || image > P.nimg || !P.img[image - 1u].has_srv)
		return 0;
	return (uint64_t)heap_cpu_at(P.srv_heap, P.srv_inc, image - 1u).ptr;
}

uint64_t CTIL_N(host_dx12p_image_srv_gpu)(uint32_t image)
{
	if (!P.open || image == 0 || image > P.nimg || !P.img[image - 1u].has_srv)
		return 0;
	return (uint64_t)heap_gpu_at(P.srv_heap, P.srv_inc, image - 1u).ptr;
}

static void copy_read_buf_to_host(const struct dx12p_target *src, const D3D12_PLACED_SUBRESOURCE_FOOTPRINT *fp,
	UINT64 total_bytes)
{
	D3D12_RANGE rr, empty_wr;
	void *mapped = NULL;
	if (!src || !P.read_buf || !P.read_host || total_bytes == 0)
		return;
	rr.Begin = 0;
	rr.End = (SIZE_T)total_bytes;
	empty_wr.Begin = 0;
	empty_wr.End = 0;
	if (SUCCEEDED(ID3D12Resource_Map(P.read_buf, 0, &rr, &mapped)) && mapped) {
		uint32_t y;
		uint32_t copy_row = src->w * 4u;
		const uint8_t *m = (const uint8_t *)mapped + fp->Offset;
		for (y = 0; y < src->h; y++)
			memcpy(P.read_host + (size_t)y * copy_row, m + (size_t)y * fp->Footprint.RowPitch, copy_row);
		ID3D12Resource_Unmap(P.read_buf, 0, &empty_wr);
		P.read_w = src->w;
		P.read_h = src->h;
		P.read_is_bgra = is_bgra_format(src->fmt);
	}
}

static void materialize_headless_readback(void)
{
	struct dx12p_target *src;
	D3D12_RESOURCE_DESC rd;
	D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp;
	D3D12_TEXTURE_COPY_LOCATION dst_loc, src_loc;
	D3D12_RESOURCE_STATES prev_state;
	UINT num_rows = 0;
	UINT64 row_bytes = 0, total_bytes = 0;
	ID3D12CommandList *lists[1];
	uint64_t val;
	uint32_t s;
	HRESULT hr;

	if (!P.open || (P.window && P.swapchain) || !P.read_stale)
		return;
	P.read_stale = 0;
	CTIL_N(host_dx12p_wait)();
	src = (P.last_shown_img >= 1u && P.last_shown_img <= P.nimg &&
	       P.img[P.last_shown_img - 1u].res && !P.img[P.last_shown_img - 1u].is_depth)
		      ? &P.img[P.last_shown_img - 1u]
		      : NULL;
	if (!src)
		return;

	memset(&fp, 0, sizeof fp);
	rd = ID3D12Resource_GetDesc(src->res);
	ID3D12Device_GetCopyableFootprints(P.dev, &rd, 0, 1, 0, &fp, &num_rows, &row_bytes, &total_bytes);
	if (total_bytes == 0 || ensure_read_buffer(total_bytes, src->w, src->h) != 0)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!P.recording && CTIL_N(host_dx12p_frame_begin)() == 0) {
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	s = P.slot;
	prev_state = src->state;
	transition_target(src, D3D12_RESOURCE_STATE_COPY_SOURCE);
	memset(&dst_loc, 0, sizeof dst_loc);
	dst_loc.pResource = P.read_buf;
	dst_loc.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
	dst_loc.PlacedFootprint = fp;
	memset(&src_loc, 0, sizeof src_loc);
	src_loc.pResource = src->res;
	src_loc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
	src_loc.SubresourceIndex = 0;
	flush_pending_barriers();
	ID3D12GraphicsCommandList_CopyTextureRegion(P.cl, &dst_loc, 0, 0, 0, &src_loc, NULL);
	transition_target(src, prev_state);
	flush_pending_barriers();

	hr = ID3D12GraphicsCommandList_Close(P.cl);
	P.recording = 0;
	CTIL_N(dx12_cmd_state_reset)(0);
	if (FAILED(hr)) {
		CTIL_N(dx12_cmd_unlock)();
		CTIL_N(dx12_poll_debug_messages)("CommandList::Close");
		return;
	}
	lists[0] = (ID3D12CommandList *)P.cl;
	ID3D12CommandQueue_ExecuteCommandLists(P.queue, 1, lists);
	val = ++P.next_fence_val;
	hr = ID3D12CommandQueue_Signal(P.queue, P.fence, val);
	if (FAILED(hr)) {
		CTIL_N(dx12_cmd_unlock)();
		CTIL_N(dx12_poll_debug_messages)("CommandQueue::Signal");
		return;
	}
	P.slot_fence_val[s] = val;
	if (P.wb_pending && P.wb_fence_val == 0)
		P.wb_fence_val = val;
	P.slot = (s + 1u) % DX12P_IN_FLIGHT;
	CTIL_N(dx12_cmd_unlock)();
	wait_fence_value(val);
	P.slot_fence_val[s] = 0;
	drain_retire(s);
	finish_pending_wb();
	copy_read_buf_to_host(src, &fp, total_bytes);
}

void CTIL_N(host_dx12p_image_free)(uint32_t image)
{
	uint32_t s, i;
	struct dx12p_target *t;
	ID3D12Resource *res;
	if (image == 0 || image > P.nimg)
		return;
	if (image == P.last_shown_img && P.read_stale)
		materialize_headless_readback();
	CTIL_N(dx12_cmd_lock)();
	if (image == 0 || image > P.nimg || !P.img[image - 1u].res) {
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	if (image == P.last_shown_img)
		P.last_shown_img = 0;
	s = P.slot;
	t = &P.img[image - 1u];
	if (P.recording || P.slot_fence_val[0] > 0 || P.slot_fence_val[1] > 0) {
		if (P.nretire[s] < DX12P_MAX_IMAGES) {
			P.retire[s][P.nretire[s]++] = t->res;
			dx12p_target_reset(t);
			CTIL_N(dx12_cmd_unlock)();
			return;
		}
		CTIL_N(dx12_cmd_unlock)();
		CTIL_N(host_dx12p_wait)();
		CTIL_N(dx12_cmd_lock)();
		for (i = 0; i < DX12P_IN_FLIGHT; i++) {
			if (!P.recording || i != P.slot)
				drain_retire(i);
		}
		if (image == 0 || image > P.nimg || !P.img[image - 1u].res) {
			CTIL_N(dx12_cmd_unlock)();
			return;
		}
		s = P.slot;
		t = &P.img[image - 1u];
		if ((P.recording || P.slot_fence_val[0] > 0 || P.slot_fence_val[1] > 0) &&
		    P.nretire[s] < DX12P_MAX_IMAGES) {
			P.retire[s][P.nretire[s]++] = t->res;
			dx12p_target_reset(t);
			CTIL_N(dx12_cmd_unlock)();
			return;
		}
	}
	res = t->res;
	dx12p_target_reset(t);
	CTIL_N(dx12_cmd_unlock)();
	ID3D12Resource_Release(res);
}

int CTIL_N(dx12p_rtv_handle_live)(uint64_t handle)
{
	uint64_t base, span;
	uint32_t idx;
	if (handle == 0)
		return 0;
	if (!P.open || !P.rtv_heap || P.rtv_inc == 0)
		return 1;
	base = (uint64_t)ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(P.rtv_heap).ptr;
	span = (uint64_t)DX12P_MAX_IMAGES * (uint64_t)P.rtv_inc;
	if (handle < base || handle >= base + span)
		return 1;
	idx = (uint32_t)((handle - base) / P.rtv_inc);
	return (idx < P.nimg && P.img[idx].res != NULL && P.img[idx].has_rtv) ? 1 : 0;
}

int CTIL_N(dx12p_dsv_handle_live)(uint64_t handle)
{
	uint64_t base, span;
	uint32_t idx;
	if (handle == 0)
		return 0;
	if (!P.open || !P.dsv_heap || P.dsv_inc == 0)
		return 1;
	base = (uint64_t)ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(P.dsv_heap).ptr;
	span = (uint64_t)DX12P_MAX_IMAGES * (uint64_t)P.dsv_inc;
	if (handle < base || handle >= base + span)
		return 1;
	idx = (uint32_t)((handle - base) / P.dsv_inc);
	return (idx < P.nimg && P.img[idx].res != NULL && P.img[idx].has_dsv) ? 1 : 0;
}

void CTIL_N(host_dx12p_image_use)(uint32_t image, uint32_t use)
{
	struct dx12p_target *t;
	D3D12_RESOURCE_STATES want;
	if (!P.open || image == 0 || image > P.nimg || !P.img[image - 1u].res)
		return;
	t = &P.img[image - 1u];
	switch (use) {
	case 0:
		want = t->is_depth ? D3D12_RESOURCE_STATE_DEPTH_WRITE : D3D12_RESOURCE_STATE_RENDER_TARGET;
		break;
	case 1:
		want = t->is_depth ? (D3D12_RESOURCE_STATE_DEPTH_READ | D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE |
				      D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE)
				   : (D3D12_RESOURCE_STATE_PIXEL_SHADER_RESOURCE |
				      D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
		break;
	case 2:
		want = D3D12_RESOURCE_STATE_COPY_SOURCE;
		break;
	case 4:
		want = D3D12_RESOURCE_STATE_UNORDERED_ACCESS;
		break;
	case 5:
		want = t->is_depth ? D3D12_RESOURCE_STATE_DEPTH_WRITE : D3D12_RESOURCE_STATE_RENDER_TARGET;
		break;
	case 6:
		want = D3D12_RESOURCE_STATE_COMMON;
		break;
	default:
		want = D3D12_RESOURCE_STATE_COPY_DEST;
		break;
	}
	CTIL_N(dx12_cmd_lock)();
	if (t->state == want) {
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	if (!P.recording && CTIL_N(host_dx12p_frame_begin)() == 0) {
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	transition_target(t, want);
	CTIL_N(dx12_cmd_unlock)();
}

#ifndef CTIL_HOST_BODY_HOST_DX12P_TEX_STAGE_USED
uint32_t CTIL_N(host_dx12p_tex_stage_used)(void)
{
	return P.tex_stage_used;
}
#endif

void CTIL_N(host_dx12p_tex_cpu_begin)(uint32_t offset, uint32_t bytes)
{
	P.tex_cpu_len = 0;
	if (!P.open || bytes == 0 || bytes > DX12P_TEX_STAGE_SIZE)
		return;
	if (bytes > P.tex_cpu_cap) {
		uint32_t ncap = P.tex_cpu_cap ? P.tex_cpu_cap : (1u * 1024u * 1024u);
		uint8_t *nbuf;
		while (ncap < bytes)
			ncap = (ncap <= DX12P_TEX_STAGE_SIZE / 2u) ? (ncap * 2u) : DX12P_TEX_STAGE_SIZE;
		nbuf = (uint8_t *)realloc(P.tex_cpu_buf, ncap);
		if (!nbuf)
			return;
		P.tex_cpu_buf = nbuf;
		P.tex_cpu_cap = ncap;
	}
	P.tex_cpu_base = offset;
	P.tex_cpu_len = bytes;
}

void CTIL_N(host_dx12p_tex_cpu_end)(void)
{
	P.tex_cpu_len = 0;
}

void CTIL_N(host_dx12p_texture_copy_box)(uint32_t image, uint32_t level, uint32_t layer, uint32_t x, uint32_t y,
	uint32_t z, uint32_t width, uint32_t height, uint32_t depth, uint32_t offset, uint32_t aspect)
{
	struct dx12p_target *t;
	D3D12_TEXTURE_COPY_LOCATION dst, src;
	D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp;
	DXGI_FORMAT copy_fmt;
	uint32_t bw, bh, bbytes, row_blocks, row_count, d, src_row_bytes, dst_row_pitch, total_bytes, staged_off;
	uint32_t zi, yi, plane_stride, fp_w, fp_h;
	uint64_t copy_bytes;
	int from_cpu = 0;
	const uint8_t *src_cpu = NULL;
	const uint8_t *src_base;

	if (!P.open || !P.upload_ptr || image == 0 || image > P.nimg ||
	    !P.img[image - 1u].res || width == 0 || height == 0) {
		P.tex_cpu_len = 0;
		return;
	}
	t = &P.img[image - 1u];
	d = depth ? depth : 1u;
	if (t->is_depth) {
		D3D12_RESOURCE_DESC box_rd = ID3D12Resource_GetDesc(t->res);
		UINT num_rows = 0;
		UINT64 rb64 = 0, tb64 = 0;
		box_rd.Width = width;
		box_rd.Height = height;
		box_rd.DepthOrArraySize = 1;
		box_rd.MipLevels = 1;
		ID3D12Device_GetCopyableFootprints(P.dev, &box_rd, aspect ? 1u : 0u, 1, 0, &fp, &num_rows, &rb64,
						   &tb64);
		copy_fmt = fp.Footprint.Format;
		fp_w = fp.Footprint.Width;
		fp_h = fp.Footprint.Height;
		row_count = (uint32_t)num_rows;
		src_row_bytes = width * depth_copy_bytes(t->fmt, aspect);
		dst_row_pitch = fp.Footprint.RowPitch;
		total_bytes = dst_row_pitch * row_count * d;
	} else {
		if (aspect) {
			P.tex_cpu_len = 0;
			return;
		}
		copy_fmt = t->fmt;
		format_block_info(t->fmt, &bw, &bh, &bbytes);
		row_blocks = (width + bw - 1u) / bw;
		row_count = (height + bh - 1u) / bh;
		src_row_bytes = row_blocks * bbytes;
		dst_row_pitch = (src_row_bytes + 255u) & ~255u;
		total_bytes = dst_row_pitch * row_count * d;
		fp_w = (bw > 1u) ? (row_blocks * bw) : width;
		fp_h = (bh > 1u) ? (row_count * bh) : height;
	}
	copy_bytes = (uint64_t)src_row_bytes * row_count * d;
	if ((uint64_t)offset + copy_bytes > P.upload_size) {
		P.tex_cpu_len = 0;
		return;
	}
	if (P.tex_cpu_len) {
		if (offset >= P.tex_cpu_base &&
		    (uint64_t)(offset - P.tex_cpu_base) + copy_bytes <= P.tex_cpu_len) {
			from_cpu = 1;
			src_cpu = P.tex_cpu_buf + (offset - P.tex_cpu_base);
		} else {
			fprintf(stderr,
				CTIL_NAME ": dx12p texture copy [%u, +%llu) outside staged CPU scratch [%u, +%u); refused\n",
				(unsigned)offset, (unsigned long long)copy_bytes,
				(unsigned)P.tex_cpu_base, (unsigned)P.tex_cpu_len);
			P.tex_cpu_len = 0;
			return;
		}
	}

	/* UMA direct zero-copy path: write straight into L0 CPU-accessible texture memory,
	   skipping the staging buffer copy and GPU CopyTextureRegion. */
	if (t->is_uma_direct && !t->is_depth && !aspect && d == 1u) {
		D3D12_BOX dst_box;
		UINT subres = level + layer * t->levels;
		dst_box.left = x;
		dst_box.top = y;
		dst_box.front = z;
		dst_box.right = x + width;
		dst_box.bottom = y + height;
		dst_box.back = z + d;
		if (SUCCEEDED(ID3D12Resource_WriteToSubresource(t->res, subres, &dst_box,
								from_cpu ? src_cpu : (P.upload_ptr + offset),
								src_row_bytes,
								src_row_bytes * row_count))) {
			P.uma_uploads++;
			if (from_cpu)
				P.tex_cpu_len = 0;
			return;
		}
	}

	CTIL_N(dx12_cmd_lock)();
	if (!P.recording && CTIL_N(host_dx12p_frame_begin)() == 0) {
		if (from_cpu)
			P.tex_cpu_len = 0;
		CTIL_N(dx12_cmd_unlock)();
		return;
	}

	memset(&src, 0, sizeof src);
	if (!t->is_depth && (offset & 511u) == 0u && src_row_bytes == dst_row_pitch && P.upload_buf) {
		if (from_cpu)
			memcpy(P.upload_ptr + offset, src_cpu, (size_t)copy_bytes);
		src.pResource = P.upload_buf;
		src.PlacedFootprint.Offset = offset;
	} else {
		if (!P.tex_stage_ptr) {
			if (from_cpu)
				P.tex_cpu_len = 0;
			CTIL_N(dx12_cmd_unlock)();
			return;
		}
		staged_off = (P.tex_stage_used + 511u) & ~511u;
		if (staged_off + total_bytes > DX12P_TEX_STAGE_SIZE) {
			fprintf(stderr, CTIL_NAME ": dx12p texture staging buffer exhausted\n");
			if (from_cpu)
				P.tex_cpu_len = 0;
			CTIL_N(dx12_cmd_unlock)();
			return;
		}
		src_base = from_cpu ? src_cpu : (P.upload_ptr + offset);
		for (zi = 0; zi < d; zi++) {
			for (yi = 0; yi < row_count; yi++) {
				const uint8_t *srow = src_base + ((size_t)zi * row_count + yi) * src_row_bytes;
				uint8_t *drow =
					P.tex_stage_ptr + staged_off + ((size_t)zi * row_count + yi) * dst_row_pitch;
				memcpy(drow, srow, src_row_bytes);
			}
		}
		P.tex_stage_used = staged_off + total_bytes;
		DX12P_STATE_SYNC();
		src.pResource = P.tex_stage_buf;
		src.PlacedFootprint.Offset = staged_off;
	}
	if (from_cpu)
		P.tex_cpu_len = 0;

	CTIL_N(host_dx12p_image_use)(image, 3);
	plane_stride = t->levels * ((t->flags & 2u) || t->d > 1u ? 1u : t->layers);
	memset(&dst, 0, sizeof dst);
	dst.pResource = t->res;
	dst.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
	dst.SubresourceIndex = (aspect ? 1u : 0u) * plane_stride + level + layer * t->levels;

	src.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
	src.PlacedFootprint.Footprint.Format = copy_fmt;
	src.PlacedFootprint.Footprint.Width = fp_w;
	src.PlacedFootprint.Footprint.Height = fp_h;
	src.PlacedFootprint.Footprint.Depth = d;
	src.PlacedFootprint.Footprint.RowPitch = dst_row_pitch;

	flush_pending_barriers();
	ID3D12GraphicsCommandList_CopyTextureRegion(P.cl, &dst, x, y, z, &src, NULL);
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12p_texture_copy)(uint32_t image, uint32_t level, uint32_t layer, uint32_t width, uint32_t height,
	uint32_t depth, uint32_t offset)
{
	CTIL_N(host_dx12p_texture_copy_box)(image, level, layer, 0, 0, 0, width, height, depth, offset, 0);
}

void CTIL_N(host_dx12p_copy_image_rect)(uint32_t dst_image, uint32_t src_image, uint32_t sx, uint32_t sy,
	uint32_t width, uint32_t height)
{
	struct dx12p_target *dst, *src;
	D3D12_TEXTURE_COPY_LOCATION dloc, sloc;
	D3D12_BOX box;
	D3D12_RESOURCE_STATES prev_dst, prev_src;
	if (!P.open || dst_image == 0 || dst_image > P.nimg || src_image == 0 || src_image > P.nimg || width == 0 ||
	    height == 0)
		return;
	dst = &P.img[dst_image - 1u];
	src = &P.img[src_image - 1u];
	if (!dst->res || !src->res)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!P.recording && CTIL_N(host_dx12p_frame_begin)() == 0) {
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	prev_dst = dst->state;
	prev_src = src->state;
	transition_target(dst, D3D12_RESOURCE_STATE_COPY_DEST);
	transition_target(src, D3D12_RESOURCE_STATE_COPY_SOURCE);
	memset(&dloc, 0, sizeof dloc);
	dloc.pResource = dst->res;
	dloc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
	memset(&sloc, 0, sizeof sloc);
	sloc.pResource = src->res;
	sloc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
	box.left = sx;
	box.top = sy;
	box.front = 0;
	box.right = sx + width;
	box.bottom = sy + height;
	box.back = 1;
	flush_pending_barriers();
	ID3D12GraphicsCommandList_CopyTextureRegion(P.cl, &dloc, 0, 0, 0, &sloc, &box);
	if (dst->is_depth && src->is_depth &&
	    (dst->fmt == DXGI_FORMAT_D24_UNORM_S8_UINT || dst->fmt == DXGI_FORMAT_D32_FLOAT_S8X24_UINT) &&
	    dst->fmt == src->fmt) {
		dloc.SubresourceIndex = 1;
		sloc.SubresourceIndex = 1;
		ID3D12GraphicsCommandList_CopyTextureRegion(P.cl, &dloc, 0, 0, 0, &sloc, &box);
	}
	transition_target(dst, prev_dst);
	transition_target(src, prev_src);
	CTIL_N(dx12_cmd_unlock)();
}

uint32_t CTIL_N(host_dx12p_srv_make)(uint32_t image, uint32_t format, uint32_t view_type, uint32_t mapping,
	uint32_t levels)
{
	struct dx12p_target *t;
	D3D12_SHADER_RESOURCE_VIEW_DESC srv;
	uint32_t s;
	DXGI_FORMAT fmt;
	int is_stencil;
	if (!P.open || !P.dev || !P.srv_cpu_heap || image == 0 || image > P.nimg || !P.img[image - 1u].res)
		return 0;
	for (s = 0; s < DX12P_MAX_SRV_VIEWS; s++) {
		if (!P.srv_view_used[s])
			break;
	}
	if (s >= DX12P_MAX_SRV_VIEWS)
		return 0;
	t = &P.img[image - 1u];
	fmt = format ? (is_stencil_srv_format((DXGI_FORMAT)format) ? (DXGI_FORMAT)format
								   : srv_format_for_depth((DXGI_FORMAT)format))
		     : srv_format_for_depth(t->fmt);
	if (!t->is_depth && format != 0 && fmt != t->fmt && !is_typeless_format(t->fmt))
		fmt = t->fmt;
	is_stencil = is_stencil_srv_format(fmt);
	memset(&srv, 0, sizeof srv);
	srv.Format = fmt;
	srv.Shader4ComponentMapping = mapping ? mapping : D3D12_DEFAULT_SHADER_4_COMPONENT_MAPPING;
	if (view_type == 1u) {
		srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE3D;
		srv.Texture3D.MipLevels = levels ? levels : t->levels;
	} else if (view_type == 2u) {
		srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURECUBE;
		srv.TextureCube.MipLevels = levels ? levels : t->levels;
	} else if (view_type == 3u) {
		srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE1D;
		srv.Texture1D.MipLevels = levels ? levels : t->levels;
	} else if (view_type == 4u) {
		srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2DARRAY;
		srv.Texture2DArray.MipLevels = levels ? levels : t->levels;
		srv.Texture2DArray.ArraySize = t->layers;
		srv.Texture2DArray.PlaneSlice = is_stencil ? 1u : 0u;
	} else {
		srv.ViewDimension = D3D12_SRV_DIMENSION_TEXTURE2D;
		srv.Texture2D.MipLevels = levels ? levels : t->levels;
		srv.Texture2D.PlaneSlice = is_stencil ? 1u : 0u;
	}
	ID3D12Device_CreateShaderResourceView(
		P.dev, t->res, &srv, heap_cpu_at(P.srv_cpu_heap, P.srv_inc, DX12P_MAX_IMAGES + s));
	CTIL_N(dx12_poll_debug_messages)("host_dx12p_srv_make");
	P.srv_view_used[s] = 1;
	P.srv_gen[s] = (P.srv_gen[s] + 1u) ? (P.srv_gen[s] + 1u) : 1u;
	return DX12P_MAX_IMAGES + 1u + s;
}

void CTIL_N(host_dx12p_srv_free)(uint32_t srv_id)
{
	if (srv_id > DX12P_MAX_IMAGES && srv_id <= DX12P_MAX_IMAGES + DX12P_MAX_SRV_VIEWS) {
		uint32_t s = srv_id - 1u - DX12P_MAX_IMAGES;
		P.srv_view_used[s] = 0;
		P.srv_gen[s] = (P.srv_gen[s] + 1u) ? (P.srv_gen[s] + 1u) : 1u;
	}
}

uint64_t CTIL_N(host_dx12p_sampler_create)(const Dx12SamplerDesc *desc)
{
	uint32_t idx;
	D3D12_CPU_DESCRIPTOR_HANDLE cpu;
	if (!P.open || !P.dev || !P.sampler_heap || !desc || P.next_sampler >= DX12P_MAX_PERSIST_SAMPLERS)
		return 0;
	idx = P.next_sampler++;
	cpu = heap_cpu_at(P.sampler_heap, P.sampler_inc, idx);
	CTIL_N(host_dx12_create_sampler)((uint64_t)(uintptr_t)P.dev, (uint64_t)(uintptr_t)desc, (uint64_t)cpu.ptr);
	return (uint64_t)heap_gpu_at(P.sampler_heap, P.sampler_inc, idx).ptr;
}

uint32_t CTIL_N(host_dx12p_sampler_make)(uint64_t p_desc)
{
	uint32_t s;
	D3D12_CPU_DESCRIPTOR_HANDLE cpu;
	if (!P.open || !P.dev || !P.smp_cpu_heap || !p_desc)
		return 0;
	for (s = 0; s < DX12P_MAX_SAMPLER_DEFS; s++) {
		if (!P.smp_def_used[s])
			break;
	}
	if (s >= DX12P_MAX_SAMPLER_DEFS)
		return 0;
	cpu = heap_cpu_at(P.smp_cpu_heap, P.sampler_inc, s);
	CTIL_N(host_dx12_create_sampler)((uint64_t)(uintptr_t)P.dev, p_desc, (uint64_t)cpu.ptr);
	CTIL_N(dx12_poll_debug_messages)("host_dx12p_sampler_make");
	P.smp_def_used[s] = 1;
	return s + 1u;
}

void CTIL_N(host_dx12p_sampler_free)(uint32_t smp_id)
{
	if (smp_id >= 1u && smp_id <= DX12P_MAX_SAMPLER_DEFS)
		P.smp_def_used[smp_id - 1u] = 0;
}

void CTIL_N(host_dx12p_texture_slots)(uint32_t srv_slot, uint32_t smp_slot)
{
	P.srv_root_slot = srv_slot;
	P.smp_root_slot = smp_slot;
}

void CTIL_N(host_dx12p_bind_cbv_table)(uint32_t root_slot, uint32_t stage, uint32_t count, const uint32_t *offsets,
	const uint32_t *sizes)
{
	uint32_t s, i, half_cap, region_base, desc_base;
	D3D12_GPU_DESCRIPTOR_HANDLE gpu;

	if (!P.open || !P.dev || !P.cl || !P.srv_heap || !offsets || !sizes || count == 0 ||
	    count > DX12P_MAX_CBV_EXTRA_BANKS || stage >= 2u)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!P.recording) {
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	if (!P.heaps_bound) {
		ID3D12DescriptorHeap *heaps[2];
		heaps[0] = P.srv_heap;
		heaps[1] = P.sampler_heap;
		ID3D12GraphicsCommandList_SetDescriptorHeaps(P.cl, 2, heaps);
		P.heaps_bound = 1;
	}

	s = P.slot;
	if (P.cbv_last_valid[s][stage] && P.cbv_last_count[s][stage] == count &&
	    memcmp(P.cbv_last_off[s][stage], offsets, count * sizeof(uint32_t)) == 0 &&
	    memcmp(P.cbv_last_sz[s][stage], sizes, count * sizeof(uint32_t)) == 0) {
		gpu.ptr = P.cbv_last_gpu[s][stage];
	} else {
		half_cap = DX12P_MAX_EXTRA_CBV / 2u;
		region_base = DX12P_MAX_IMAGES + DX12P_MAX_EXTRA_SRV + 16u + s * half_cap;
		if (P.cbv_desc_used[s] + count > half_cap)
			P.cbv_desc_used[s] = 0;
		desc_base = region_base + P.cbv_desc_used[s];
		for (i = 0; i < count; i++) {
			D3D12_CONSTANT_BUFFER_VIEW_DESC cbv;
			uint32_t raw = sizes[i];
			uint32_t sz;
			if (raw > 65536u)
				raw = 65536u;
			sz = (raw + 255u) & ~255u;
			if (sz < 256u)
				sz = 256u;
			cbv.BufferLocation = P.upload_gpu_va + (uint64_t)offsets[i];
			cbv.SizeInBytes = sz;
			ID3D12Device_CreateConstantBufferView(
				P.dev, &cbv, heap_cpu_at(P.srv_heap, P.srv_inc, desc_base + i));
		}
		P.cbv_desc_used[s] += count;
		gpu = heap_gpu_at(P.srv_heap, P.srv_inc, desc_base);
		P.cbv_last_count[s][stage] = count;
		memcpy(P.cbv_last_off[s][stage], offsets, count * sizeof(uint32_t));
		memcpy(P.cbv_last_sz[s][stage], sizes, count * sizeof(uint32_t));
		P.cbv_last_gpu[s][stage] = gpu.ptr;
		P.cbv_last_valid[s][stage] = 1;
	}

	ID3D12GraphicsCommandList_SetGraphicsRootDescriptorTable(P.cl, root_slot, gpu);
	CTIL_N(dx12_cmd_unlock)();
}

void CTIL_N(host_dx12p_bind_textures)(uint32_t mask, const uint32_t *srv_ids, const uint32_t *smp_ids)
{
	uint32_t eff_srv[20], eff_smp[20], u, s, tbl_idx;
	uint64_t eff_srv_key[20];
	uint32_t srv_base, smp_base;
	D3D12_GPU_DESCRIPTOR_HANDLE srv_gpu, smp_gpu;
	D3D12_CPU_DESCRIPTOR_HANDLE null_srv, null_smp;

	if (!P.open || !P.cl || !P.srv_heap || !P.sampler_heap || !P.srv_cpu_heap || !P.smp_cpu_heap)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!P.recording) {
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	if (!P.heaps_bound) {
		ID3D12DescriptorHeap *heaps[2];
		heaps[0] = P.srv_heap;
		heaps[1] = P.sampler_heap;
		ID3D12GraphicsCommandList_SetDescriptorHeaps(P.cl, 2, heaps);
		P.heaps_bound = 1;
	}

	s = P.slot;
	null_srv = heap_cpu_at(P.srv_cpu_heap, P.srv_inc, DX12P_MAX_IMAGES + DX12P_MAX_SRV_VIEWS);
	null_smp = heap_cpu_at(P.smp_cpu_heap, P.sampler_inc, DX12P_MAX_SAMPLER_DEFS);

	for (u = 0; u < 20u; u++) {
		uint32_t sv = ((mask & (1u << u)) && srv_ids) ? srv_ids[u] : 0u;
		uint32_t sp = ((mask & (1u << u)) && smp_ids) ? smp_ids[u] : 0u;
		eff_srv[u] = (sv >= 1u && sv <= DX12P_MAX_IMAGES + DX12P_MAX_SRV_VIEWS) ? sv : 0u;
		eff_srv_key[u] = dx12p_srv_key(eff_srv[u]);
		eff_smp[u] = (sp >= 1u && sp <= DX12P_MAX_SAMPLER_DEFS) ? sp : 0u;
	}

	if (P.srv_last_valid[s] && memcmp(P.srv_last_keys[s], eff_srv_key, sizeof eff_srv_key) == 0) {
		srv_gpu.ptr = P.srv_last_gpu[s];
	} else {
		uint32_t h = 2166136261u;
		uint32_t base_slot, put_slot = UINT32_MAX, k;
		int cache_hit = 0;
		for (u = 0; u < 20u; u++) {
			h ^= (uint32_t)eff_srv_key[u];
			h *= 16777619u;
			h ^= (uint32_t)(eff_srv_key[u] >> 32);
			h *= 16777619u;
		}
		base_slot = h & (DX12P_SRV_CACHE_SLOTS - 1u);
		for (k = 0; k < 4u; k++) {
			uint32_t cs = (base_slot + k) & (DX12P_SRV_CACHE_SLOTS - 1u);
			if (P.srv_cache_valid[s][cs]) {
				if (memcmp(P.srv_cache_keys[s][cs], eff_srv_key, sizeof eff_srv_key) == 0) {
					srv_gpu.ptr = P.srv_cache_gpu[s][cs];
					memcpy(P.srv_last_keys[s], eff_srv_key, sizeof eff_srv_key);
					P.srv_last_gpu[s] = srv_gpu.ptr;
					P.srv_last_valid[s] = 1;
					cache_hit = 1;
					break;
				}
			} else if (put_slot == UINT32_MAX) {
				put_slot = cs;
			}
		}
		if (!cache_hit) {
			if (P.srv_tbl_used[s] >= DX12P_SRV_TABLES_PER_SLOT) {
				/* Overflow safety: wrap inside half-heap */
				srv_gpu = heap_gpu_at(P.srv_heap, P.srv_inc, DX12P_MAX_IMAGES + s * (DX12P_MAX_EXTRA_SRV / 2u));
			} else {
				D3D12_CPU_DESCRIPTOR_HANDLE src_hs[20];
				D3D12_CPU_DESCRIPTOR_HANDLE dst_h;
				UINT dst_n = 20u;
				srv_base = DX12P_MAX_IMAGES + s * (DX12P_MAX_EXTRA_SRV / 2u) + P.srv_tbl_used[s] * 20u;
				for (u = 0; u < 20u; u++) {
					src_hs[u] = eff_srv[u] ? heap_cpu_at(P.srv_cpu_heap, P.srv_inc, eff_srv[u] - 1u) : null_srv;
				}
				dst_h = heap_cpu_at(P.srv_heap, P.srv_inc, srv_base);
				ID3D12Device_CopyDescriptors(
					P.dev, 1, &dst_h, &dst_n, 20, src_hs, NULL, D3D12_DESCRIPTOR_HEAP_TYPE_CBV_SRV_UAV);
				P.srv_tbl_used[s]++;
				srv_gpu = heap_gpu_at(P.srv_heap, P.srv_inc, srv_base);
				if (put_slot == UINT32_MAX)
					put_slot = base_slot;
				memcpy(P.srv_cache_keys[s][put_slot], eff_srv_key, sizeof eff_srv_key);
				P.srv_cache_gpu[s][put_slot] = srv_gpu.ptr;
				P.srv_cache_valid[s][put_slot] = 1;
				memcpy(P.srv_last_keys[s], eff_srv_key, sizeof eff_srv_key);
				P.srv_last_gpu[s] = srv_gpu.ptr;
				P.srv_last_valid[s] = 1;
			}
		}
	}

	tbl_idx = UINT32_MAX;
	for (u = 0; u < P.smp_tbl_count[s]; u++) {
		if (memcmp(P.smp_tbl_keys[s][u], eff_smp, sizeof eff_smp) == 0) {
			tbl_idx = u;
			break;
		}
	}
	if (tbl_idx == UINT32_MAX) {
		if (P.smp_tbl_count[s] < DX12P_SMP_TABLES_PER_SLOT) {
			D3D12_CPU_DESCRIPTOR_HANDLE src_hs[20];
			D3D12_CPU_DESCRIPTOR_HANDLE dst_h;
			UINT dst_n = 20u;
			tbl_idx = P.smp_tbl_count[s]++;
			smp_base = DX12P_MAX_PERSIST_SAMPLERS + s * 896u + tbl_idx * 20u;
			memcpy(P.smp_tbl_keys[s][tbl_idx], eff_smp, sizeof eff_smp);
			for (u = 0; u < 20u; u++) {
				src_hs[u] = eff_smp[u] ? heap_cpu_at(P.smp_cpu_heap, P.sampler_inc, eff_smp[u] - 1u) : null_smp;
			}
			dst_h = heap_cpu_at(P.sampler_heap, P.sampler_inc, smp_base);
			ID3D12Device_CopyDescriptors(
				P.dev, 1, &dst_h, &dst_n, 20, src_hs, NULL, D3D12_DESCRIPTOR_HEAP_TYPE_SAMPLER);
		} else {
			tbl_idx = 0;
		}
	}
	smp_base = DX12P_MAX_PERSIST_SAMPLERS + s * 896u + tbl_idx * 20u;
	smp_gpu = heap_gpu_at(P.sampler_heap, P.sampler_inc, smp_base);

	ID3D12GraphicsCommandList_SetGraphicsRootDescriptorTable(P.cl, P.srv_root_slot, srv_gpu);
	ID3D12GraphicsCommandList_SetGraphicsRootDescriptorTable(P.cl, P.smp_root_slot, smp_gpu);
	if (P.smp_root_slot > 1u) {
		ID3D12GraphicsCommandList_SetGraphicsRootDescriptorTable(
			P.cl, P.smp_root_slot + 1u,
			heap_gpu_at(P.srv_heap, P.srv_inc, DX12P_MAX_IMAGES + DX12P_MAX_EXTRA_SRV));
	}
	CTIL_N(dx12_cmd_unlock)();
}

uint64_t CTIL_N(host_dx12p_shader_make)(const uint8_t *bytes, uint32_t len)
{
	void *buf;
	uint32_t i;
	if (!bytes || len == 0)
		return 0;
	buf = malloc(len);
	if (!buf)
		return 0;
	memcpy(buf, bytes, len);
	for (i = 0; i < P.nshaders; i++) {
		if (!P.shaders[i]) {
			P.shaders[i] = buf;
			return (uint64_t)(uintptr_t)buf;
		}
	}
	if (P.nshaders < DX12P_MAX_SHADERS)
		P.shaders[P.nshaders++] = buf;
	return (uint64_t)(uintptr_t)buf;
}

void CTIL_N(host_dx12p_shader_free)(uint64_t handle)
{
	uint32_t i;
	void *p = (void *)(uintptr_t)handle;
	if (!p)
		return;
	for (i = 0; i < P.nshaders; i++) {
		if (P.shaders[i] == p) {
			P.shaders[i] = NULL;
			break;
		}
	}
	free(p);
}

/* ---- Upload ring & writeback helpers ----------------------------------------------------------- */

uint64_t CTIL_N(host_dx12p_upload_buffer)(uint32_t k)
{
	(void)k;
	return (uint64_t)(uintptr_t)P.upload_buf;
}

uint64_t CTIL_N(host_dx12p_upload_gpu_va)(uint32_t offset)
{
	if (!P.upload_buf || offset >= P.upload_size)
		return 0;
	return P.upload_gpu_va + offset;
}

#ifndef CTIL_HOST_BODY_HOST_DX12P_UPLOAD_SIZE
uint32_t CTIL_N(host_dx12p_upload_size)(void) { return P.upload_size; }
#endif
uint32_t CTIL_N(host_dx12p_upload_chunk)(void) { return P.upload_chunk; }
#ifndef CTIL_HOST_BODY_HOST_DX12P_IN_FLIGHT
uint32_t CTIL_N(host_dx12p_in_flight)(void) { return DX12P_IN_FLIGHT; }
#endif
uint32_t CTIL_N(host_dx12p_recording)(void) { return (uint32_t)P.recording; }

static inline uint8_t *upload_write_ptr(uint32_t offset, uint32_t bytes)
{
	if (P.tex_cpu_len && offset >= P.tex_cpu_base &&
	    (uint64_t)(offset - P.tex_cpu_base) + bytes <= P.tex_cpu_len)
		return P.tex_cpu_buf + (offset - P.tex_cpu_base);
	if (P.upload_ptr && (uint64_t)offset + bytes <= P.upload_size)
		return P.upload_ptr + offset;
	return NULL;
}

void CTIL_N(host_dx12p_put8)(uint32_t offset, uint32_t value)
{
	uint8_t *dst = upload_write_ptr(offset, 1u);
	if (dst)
		*dst = (uint8_t)value;
}

void CTIL_N(host_dx12p_put16)(uint32_t offset, uint32_t value)
{
	uint8_t *dst = upload_write_ptr(offset, 2u);
	if (dst) {
		uint16_t v = (uint16_t)value;
		memcpy(dst, &v, 2);
	}
}

void CTIL_N(host_dx12p_put32)(uint32_t offset, uint32_t value)
{
	uint8_t *dst = upload_write_ptr(offset, 4u);
	if (dst)
		memcpy(dst, &value, 4);
}

uint32_t CTIL_N(host_dx12p_get)(uint32_t offset, uint32_t bytes)
{
	uint32_t v = 0;
	if (P.wb_pending && P.wb_fence_val > 0) {
		wait_fence_value(P.wb_fence_val);
		finish_pending_wb();
	}
	if (P.wb_ptr && (bytes == 1u || bytes == 2u || bytes == 4u) &&
	    (uint64_t)offset + bytes <= DX12P_WRITEBACK_SIZE)
		memcpy(&v, P.wb_ptr + offset, bytes);
	return v;
}

void CTIL_N(host_dx12p_put_bytes)(uint32_t offset, const void *src, uint32_t bytes)
{
	uint8_t *dst = src ? upload_write_ptr(offset, bytes) : NULL;
	if (dst)
		memcpy(dst, src, bytes);
}

void CTIL_N(host_dx12p_put_wmem)(uint32_t offset, uint64_t ea, uint32_t bytes)
{
#ifdef CTIL_WMEM_SPAN_OK
	uint8_t *dst;
	uint8_t *src;
	uint32_t done = 0;
	if (bytes == 0)
		return;
	dst = upload_write_ptr(offset, bytes);
	if (!dst)
		return;
	src = CTIL_N(wmem_span)(ea, bytes);
	if (CTIL_WMEM_SPAN_OK(src)) {
		memcpy(dst, src, bytes);
		return;
	}
	while (done < bytes) {
		uint32_t n = 4096u - (uint32_t)((ea + done) & 4095u);
		if (n > bytes - done)
			n = bytes - done;
		src = CTIL_N(wmem_span)(ea + done, n);
		if (CTIL_WMEM_SPAN_OK(src)) {
			memcpy(dst + done, src, n);
		} else {
			uint32_t i;
			for (i = 0; i < n; i++)
				dst[done + i] = CTIL_N(host_wmem_read8)(ea + done + i);
		}
		done += n;
	}
#else
	(void)offset;
	(void)ea;
	(void)bytes;
#endif
}

void CTIL_N(host_dx12p_zero)(uint32_t offset, uint32_t bytes)
{
	uint8_t *dst = bytes ? upload_write_ptr(offset, bytes) : NULL;
	if (dst)
		memset(dst, 0, bytes);
}

void CTIL_N(host_dx12p_put_constants)(uint32_t offset, const uint32_t *words, uint32_t bytes)
{
	if (P.upload_ptr && words && (uint64_t)offset + bytes <= P.upload_size)
		memcpy(P.upload_ptr + offset, words, bytes);
}

/* ---- Frame lifecycle --------------------------------------------------------------------------- */

uint64_t CTIL_N(host_dx12p_frame_begin)(void)
{
	uint64_t cl_val;
	HRESULT hr;
	if (!P.open)
		return 0;
	CTIL_N(dx12_cmd_lock)();
	if (P.recording) {
		cl_val = (uint64_t)(uintptr_t)P.cl;
		CTIL_N(dx12_cmd_unlock)();
		return cl_val;
	}
	if (P.slot_fence_val[P.slot] > 0) {
		wait_fence_value(P.slot_fence_val[P.slot]);
		P.slot_fence_val[P.slot] = 0;
		drain_retire(P.slot);
	}
	finish_pending_wb();
	P.tex_stage_used = 0;
	DX12P_STATE_SYNC();
	P.heaps_bound = 0;
	P.srv_tbl_used[P.slot] = 0;
	P.srv_last_valid[P.slot] = 0;
	memset(P.srv_cache_valid[P.slot], 0, sizeof P.srv_cache_valid[P.slot]);
	P.smp_tbl_count[P.slot] = 0;
	P.cbv_desc_used[P.slot] = 0;
	P.cbv_last_valid[P.slot][0] = 0;
	P.cbv_last_valid[P.slot][1] = 0;

	hr = ID3D12CommandAllocator_Reset(P.alloc[P.slot]);
	if (FAILED(hr)) {
		CTIL_N(dx12_cmd_unlock)();
		return 0;
	}
	hr = ID3D12GraphicsCommandList_Reset(P.cl, P.alloc[P.slot], NULL);
	if (FAILED(hr)) {
		CTIL_N(dx12_cmd_unlock)();
		return 0;
	}
	CTIL_N(dx12_cmd_state_reset)((uint64_t)(uintptr_t)P.cl);
	P.pending_barrier_n = 0u;
	P.recording = 1;
	cl_val = (uint64_t)(uintptr_t)P.cl;
	CTIL_N(dx12_cmd_unlock)();
	CTIL_N(dx12_poll_debug_messages)("frame_begin");
	return cl_val;
}

void CTIL_N(host_dx12p_pass_barrier)(void)
{
	D3D12_RESOURCE_BARRIER b;
	if (!P.open)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!P.recording && CTIL_N(host_dx12p_frame_begin)() == 0) {
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	flush_pending_barriers();
	memset(&b, 0, sizeof b);
	b.Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
	b.Flags = D3D12_RESOURCE_BARRIER_FLAG_NONE;
	b.UAV.pResource = NULL;
	ID3D12GraphicsCommandList_ResourceBarrier(P.cl, 1, &b);
	CTIL_N(dx12_cmd_unlock)();
}

static int32_t dx12p_dump_host(const char *path);

static void dump_frame(void)
{
	const char *dir = CTIL_N(setting)("PRESENT_DUMP");
	char path[1024];
	if (!dir || !dir[0])
		return;
	snprintf(path, sizeof path, "%s/frame-%05u.ppm", dir, P.frames);
	dx12p_dump_host(path);
}

int32_t CTIL_N(host_dx12p_frame_prepare)(uint32_t image)
{
	if (!P.open)
		return -1;
#if DX12P_WINDOW
	if (P.window && P.swapchain) {
		struct dx12p_target *src =
			(image >= 1u && image <= P.nimg && P.img[image - 1u].res && !P.img[image - 1u].is_depth)
				? &P.img[image - 1u]
				: NULL;
		uint32_t pix = CTIL_N(win).pixels[0];
		uint32_t pw = pix & 0xFFFFu, ph = pix >> 16;
		DXGI_FORMAT want_fmt = src ? compatible_swapchain_format(src->fmt) : P.sc_fmt;
		uint32_t bb;

		if (want_fmt == DXGI_FORMAT_UNKNOWN)
			want_fmt = P.sc_fmt;
		if (src && P.rect_w == 0 && src->w > 0 && src->h > 0) {
			pw = src->w;
			ph = src->h;
		}
		if (pw == 0 || ph == 0) {
			pw = P.sc_w;
			ph = P.sc_h;
		}
		if (pw != P.sc_w || ph != P.sc_h || want_fmt != P.sc_fmt) {
			if (resize_swapchain(pw, ph, want_fmt) != 0)
				return -1;
		}
		/* Wait on the swapchain waitable object and backbuffer fence unlocked so draws are not stalled. */
		if (P.sc_waitable) {
			uint64_t t0 = dx12p_now_ns();
			WaitForSingleObjectEx(P.sc_waitable, 1000u, TRUE);
			CTIL_N(frame_blocked)(dx12p_now_ns() - t0);
		}
		bb = IDXGISwapChain3_GetCurrentBackBufferIndex(P.swapchain);
		if (bb >= DX12P_SWAPCHAIN_BUFFERS || !P.sc_buf[bb])
			return -1;
		if (P.sc_buf_fence[bb] > 0) {
			wait_fence_value(P.sc_buf_fence[bb]);
			P.sc_buf_fence[bb] = 0;
		}
		P.sc_bb = bb;
		P.sc_bb_valid = 1;
	}
#else
	(void)image;
#endif
	return 0;
}

int32_t CTIL_N(host_dx12p_frame_submit)(uint32_t image)
{
	struct dx12p_target *src =
		(image >= 1u && image <= P.nimg && P.img[image - 1u].res && !P.img[image - 1u].is_depth)
			? &P.img[image - 1u]
			: NULL;
	D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp;
	UINT num_rows = 0;
	UINT64 row_bytes = 0, total_bytes = 0;
	D3D12_RESOURCE_STATES prev_state = D3D12_RESOURCE_STATE_COMMON;
	ID3D12CommandList *lists[1];
	uint64_t val;
	uint32_t s;
	HRESULT hr;

	if (!P.open)
		return -1;
	if (!P.window && !src) {
		const char *dump_dir = CTIL_N(setting)("PRESENT_DUMP");
		if (!(dump_dir && dump_dir[0])) {
			CTIL_N(dx12_cmd_lock)();
			P.pending_present_mode = 0;
			if (!P.recording && !P.wb_pending) {
				s = P.slot;
				if (P.slot_fence_val[s] > 0 && P.fence &&
				    ID3D12Fence_GetCompletedValue(P.fence) >= P.slot_fence_val[s]) {
					P.slot_fence_val[s] = 0;
					drain_retire(s);
				}
				P.slot = (s + 1u) % DX12P_IN_FLIGHT;
				P.last_shown_img = image;
				P.read_stale = 0;
				P.frames++;
				CTIL_N(dx12_cmd_unlock)();
				return 0;
			}
			CTIL_N(dx12_cmd_unlock)();
		}
	}

#if DX12P_WINDOW
	if (P.window && P.swapchain) {
		uint32_t bb;

		CTIL_N(dx12_cmd_lock)();
		P.pending_present_mode = 0;
		if (P.sc_bb_valid) {
			bb = P.sc_bb;
			P.sc_bb_valid = 0;
		} else {
			bb = IDXGISwapChain3_GetCurrentBackBufferIndex(P.swapchain);
		}
		if (bb >= DX12P_SWAPCHAIN_BUFFERS || !P.sc_buf[bb]) {
			CTIL_N(dx12_cmd_unlock)();
			return -1;
		}
		if (!P.recording && CTIL_N(host_dx12p_frame_begin)() == 0) {
			CTIL_N(dx12_cmd_unlock)();
			return -1;
		}
		s = P.slot;
		if (src && compatible_swapchain_format(src->fmt) == P.sc_fmt &&
		    src->w == P.sc_w && src->h == P.sc_h && P.rect_w == 0) {
			queue_transition_barrier(P.sc_buf[bb], D3D12_RESOURCE_STATE_PRESENT,
						 D3D12_RESOURCE_STATE_COPY_DEST);
			prev_state = src->state;
			transition_target(src, D3D12_RESOURCE_STATE_COPY_SOURCE);
			flush_pending_barriers();
			ID3D12GraphicsCommandList_CopyResource(P.cl, P.sc_buf[bb], src->res);
			transition_target(src, prev_state);
			queue_transition_barrier(P.sc_buf[bb], D3D12_RESOURCE_STATE_COPY_DEST,
						 D3D12_RESOURCE_STATE_PRESENT);
		} else {
			static const float black[4] = { 0.0f, 0.0f, 0.0f, 1.0f };
			D3D12_CPU_DESCRIPTOR_HANDLE rtv = heap_cpu_at(P.sc_rtv_heap, P.rtv_inc, bb);
			queue_transition_barrier(P.sc_buf[bb], D3D12_RESOURCE_STATE_PRESENT,
						 D3D12_RESOURCE_STATE_RENDER_TARGET);
			flush_pending_barriers();
			ID3D12GraphicsCommandList_ClearRenderTargetView(P.cl, rtv, black, 0, NULL);

			if (src && compatible_swapchain_format(src->fmt) == P.sc_fmt) {
				uint32_t cw = src->w < P.sc_w ? src->w : P.sc_w;
				uint32_t ch = src->h < P.sc_h ? src->h : P.sc_h;
				uint32_t dx = P.rect_w ? P.rect_x : (P.sc_w - cw) / 2u;
				uint32_t dy = P.rect_h ? P.rect_y : (P.sc_h - ch) / 2u;
				if (dx < P.sc_w && dy < P.sc_h && cw > 0 && ch > 0) {
					D3D12_TEXTURE_COPY_LOCATION dst_loc, src_loc;
					D3D12_BOX box;
					if (dx + cw > P.sc_w)
						cw = P.sc_w - dx;
					if (dy + ch > P.sc_h)
						ch = P.sc_h - dy;
					queue_transition_barrier(P.sc_buf[bb], D3D12_RESOURCE_STATE_RENDER_TARGET,
								 D3D12_RESOURCE_STATE_COPY_DEST);
					prev_state = src->state;
					transition_target(src, D3D12_RESOURCE_STATE_COPY_SOURCE);
					flush_pending_barriers();
					memset(&dst_loc, 0, sizeof dst_loc);
					dst_loc.pResource = P.sc_buf[bb];
					dst_loc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
					dst_loc.SubresourceIndex = 0;
					memset(&src_loc, 0, sizeof src_loc);
					src_loc.pResource = src->res;
					src_loc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
					src_loc.SubresourceIndex = 0;
					box.left = 0;
					box.top = 0;
					box.front = 0;
					box.right = cw;
					box.bottom = ch;
					box.back = 1;
					ID3D12GraphicsCommandList_CopyTextureRegion(P.cl, &dst_loc, dx, dy, 0,
										    &src_loc, &box);
					transition_target(src, prev_state);
					queue_transition_barrier(P.sc_buf[bb], D3D12_RESOURCE_STATE_COPY_DEST,
								 D3D12_RESOURCE_STATE_PRESENT);
				} else {
					queue_transition_barrier(P.sc_buf[bb], D3D12_RESOURCE_STATE_RENDER_TARGET,
								 D3D12_RESOURCE_STATE_PRESENT);
				}
			} else {
				queue_transition_barrier(P.sc_buf[bb], D3D12_RESOURCE_STATE_RENDER_TARGET,
							 D3D12_RESOURCE_STATE_PRESENT);
			}
		}

		flush_pending_barriers();
		hr = ID3D12GraphicsCommandList_Close(P.cl);
		P.recording = 0;
		CTIL_N(dx12_cmd_state_reset)(0);
		if (FAILED(hr)) {
			CTIL_N(dx12_cmd_unlock)();
			CTIL_N(dx12_poll_debug_messages)("CommandList::Close");
			return -1;
		}
		lists[0] = (ID3D12CommandList *)P.cl;
		ID3D12CommandQueue_ExecuteCommandLists(P.queue, 1, lists);
		val = ++P.next_fence_val;
		hr = ID3D12CommandQueue_Signal(P.queue, P.fence, val);
		if (FAILED(hr)) {
			CTIL_N(dx12_cmd_unlock)();
			CTIL_N(dx12_poll_debug_messages)("CommandQueue::Signal");
			return -1;
		}
		P.slot_fence_val[s] = val;
		if (P.wb_pending && P.wb_fence_val == 0)
			P.wb_fence_val = val;
		P.sc_buf_fence[bb] = val;
		P.slot = (s + 1u) % DX12P_IN_FLIGHT;
		P.pending_present_mode = 1;
		CTIL_N(dx12_cmd_unlock)();
		return 0;
	}
#endif

	{
		const char *dump_dir = CTIL_N(setting)("PRESENT_DUMP");
		int need_dump = (dump_dir && dump_dir[0]);
		if (!need_dump) {
			CTIL_N(dx12_cmd_lock)();
			P.pending_present_mode = 0;
			if (!P.recording && CTIL_N(host_dx12p_frame_begin)() == 0) {
				CTIL_N(dx12_cmd_unlock)();
				return -1;
			}
			s = P.slot;
			flush_pending_barriers();
			hr = ID3D12GraphicsCommandList_Close(P.cl);
			P.recording = 0;
			CTIL_N(dx12_cmd_state_reset)(0);
			if (FAILED(hr)) {
				CTIL_N(dx12_cmd_unlock)();
				CTIL_N(dx12_poll_debug_messages)("CommandList::Close");
				return -1;
			}
			lists[0] = (ID3D12CommandList *)P.cl;
			ID3D12CommandQueue_ExecuteCommandLists(P.queue, 1, lists);
			val = ++P.next_fence_val;
			hr = ID3D12CommandQueue_Signal(P.queue, P.fence, val);
			if (FAILED(hr)) {
				CTIL_N(dx12_cmd_unlock)();
				CTIL_N(dx12_poll_debug_messages)("CommandQueue::Signal");
				return -1;
			}
			P.slot_fence_val[s] = val;
			if (P.wb_pending && P.wb_fence_val == 0)
				P.wb_fence_val = val;
			P.slot = (s + 1u) % DX12P_IN_FLIGHT;
			P.last_shown_img = image;
			P.read_stale = (src != NULL);
			P.frames++;
			P.pending_present_mode = 3;
			CTIL_N(dx12_cmd_unlock)();
			return 0;
		}
	}

	CTIL_N(dx12_cmd_lock)();
	P.pending_present_mode = 0;
	if (!P.recording && CTIL_N(host_dx12p_frame_begin)() == 0) {
		CTIL_N(dx12_cmd_unlock)();
		return -1;
	}
	s = P.slot;
	memset(&fp, 0, sizeof fp);
	if (src) {
		D3D12_RESOURCE_DESC rd = ID3D12Resource_GetDesc(src->res);
		D3D12_TEXTURE_COPY_LOCATION dst_loc, src_loc;
		ID3D12Device_GetCopyableFootprints(P.dev, &rd, 0, 1, 0, &fp, &num_rows, &row_bytes, &total_bytes);
		if (ensure_read_buffer(total_bytes, src->w, src->h) == 0) {
			prev_state = src->state;
			transition_target(src, D3D12_RESOURCE_STATE_COPY_SOURCE);
			memset(&dst_loc, 0, sizeof dst_loc);
			dst_loc.pResource = P.read_buf;
			dst_loc.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
			dst_loc.PlacedFootprint = fp;
			memset(&src_loc, 0, sizeof src_loc);
			src_loc.pResource = src->res;
			src_loc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
			src_loc.SubresourceIndex = 0;
			flush_pending_barriers();
			ID3D12GraphicsCommandList_CopyTextureRegion(P.cl, &dst_loc, 0, 0, 0, &src_loc, NULL);
			transition_target(src, prev_state);
		}
	}

	flush_pending_barriers();
	hr = ID3D12GraphicsCommandList_Close(P.cl);
	P.recording = 0;
	CTIL_N(dx12_cmd_state_reset)(0);
	if (FAILED(hr)) {
		CTIL_N(dx12_cmd_unlock)();
		CTIL_N(dx12_poll_debug_messages)("CommandList::Close");
		return -1;
	}

	lists[0] = (ID3D12CommandList *)P.cl;
	ID3D12CommandQueue_ExecuteCommandLists(P.queue, 1, lists);
	val = ++P.next_fence_val;
	hr = ID3D12CommandQueue_Signal(P.queue, P.fence, val);
	if (FAILED(hr)) {
		CTIL_N(dx12_cmd_unlock)();
		CTIL_N(dx12_poll_debug_messages)("CommandQueue::Signal");
		return -1;
	}
	P.slot_fence_val[s] = val;
	if (P.wb_pending && P.wb_fence_val == 0)
		P.wb_fence_val = val;
	P.slot = (s + 1u) % DX12P_IN_FLIGHT;
	P.dump_fp = fp;
	P.dump_total_bytes = total_bytes;
	P.dump_image = image;
	P.dump_slot = s;
	P.dump_fence_val = val;
	P.pending_present_mode = 2;
	CTIL_N(dx12_cmd_unlock)();
	return 0;
}

int32_t CTIL_N(host_dx12p_frame_present)(void)
{
	int mode;
	D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp;
	UINT64 total_bytes;
	uint32_t image, s;
	uint64_t val;

	if (!P.open)
		return -1;
	CTIL_N(dx12_cmd_lock)();
	mode = P.pending_present_mode;
	P.pending_present_mode = 0;
	fp = P.dump_fp;
	total_bytes = P.dump_total_bytes;
	image = P.dump_image;
	s = P.dump_slot;
	val = P.dump_fence_val;
	CTIL_N(dx12_cmd_unlock)();

	if (mode == 0)
		return 0;
#if DX12P_WINDOW
	if (mode == 1) {
		if (P.window && P.swapchain) {
			UINT sync_int = 1u, pflags = 0u;
			uint32_t want_p = CTIL_N(win).want[CTIL_WIN_WANT_PRESENT][0];
			BOOL fs_now = FALSE;
			HRESULT hr;

			if (HOSTISA_DX12_TEARING != HC_DX12_TEARING_VSYNC) {
				if (want_p == CTIL_WIN_IMMEDIATE) {
					sync_int = 0u;
					if (P.allow_tearing) {
						if (FAILED(IDXGISwapChain3_GetFullscreenState(P.swapchain, &fs_now,
											      NULL)) ||
						    !fs_now)
							pflags = DXGI_PRESENT_ALLOW_TEARING;
					}
				} else if (want_p == CTIL_WIN_MAILBOX) {
					sync_int = 0u;
				}
			}
			hr = IDXGISwapChain3_Present(P.swapchain, sync_int, pflags);
			if (FAILED(hr) && pflags != 0u)
				hr = IDXGISwapChain3_Present(P.swapchain, sync_int, 0u);
			if (FAILED(hr)) {
				fprintf(stderr, CTIL_NAME ": IDXGISwapChain3::Present failed (HRESULT 0x%08lX)\n",
					(unsigned long)hr);
				return -1;
			}
			if (P.sc_attached) {
				UINT pc = 0;
				if (SUCCEEDED(IDXGISwapChain3_GetLastPresentCount(P.swapchain, &pc)))
					CTIL_N(win_dxgi_presented)(0, pc);
			}
			CTIL_N(frame_shown)();
			P.frames++;
			if (CTIL_N(dx12_poll_debug_messages)("frame_end") > 0)
				return -1;
		}
		return 0;
	}
#endif
	if (mode == 2) {
		struct dx12p_target *src =
			(image >= 1u && image <= P.nimg && P.img[image - 1u].res && !P.img[image - 1u].is_depth)
				? &P.img[image - 1u]
				: NULL;
		wait_fence_value(val);
		CTIL_N(dx12_cmd_lock)();
		P.slot_fence_val[s] = 0;
		drain_retire(s);
		finish_pending_wb();
		CTIL_N(dx12_cmd_unlock)();

		copy_read_buf_to_host(src, &fp, total_bytes);
		P.last_shown_img = image;
		P.read_stale = 0;

		P.frames++;
		dump_frame();
		if (CTIL_N(dx12_poll_debug_messages)("frame_end") > 0)
			return -1;
		return 0;
	}
	if (mode == 3) {
		if (CTIL_N(dx12_poll_debug_messages)("frame_end") > 0)
			return -1;
		return 0;
	}
	return 0;
}

int32_t CTIL_N(host_dx12p_frame_end)(uint32_t image)
{
	int32_t rc = CTIL_N(host_dx12p_frame_prepare)(image);
	if (rc != 0)
		return rc;
	rc = CTIL_N(host_dx12p_frame_submit)(image);
	if (rc != 0)
		return rc;
	return CTIL_N(host_dx12p_frame_present)();
}

void CTIL_N(host_dx12p_wait)(void)
{
	uint32_t s;
	uint64_t wait_val = (P.wb_pending && P.wb_fence_val > 0) ? P.wb_fence_val : 0;
	if (!P.open || !P.fence)
		return;
	for (s = 0; s < DX12P_IN_FLIGHT; s++)
		if (P.slot_fence_val[s] > wait_val) wait_val = P.slot_fence_val[s];
	for (s = 0; s < DX12P_SWAPCHAIN_BUFFERS; s++)
		if (P.sc_buf_fence[s] > wait_val) wait_val = P.sc_buf_fence[s];
	if (P.queue) {
		uint64_t sig = ++P.next_fence_val;
		if (SUCCEEDED(ID3D12CommandQueue_Signal(P.queue, P.fence, sig)) && sig > wait_val)
			wait_val = sig;
	}
	if (wait_val > 0)
		wait_fence_value(wait_val);
	for (s = 0; s < DX12P_IN_FLIGHT; s++) {
		P.slot_fence_val[s] = 0;
		if (!P.recording || s != P.slot)
			drain_retire(s);
	}
	for (s = 0; s < DX12P_SWAPCHAIN_BUFFERS; s++)
		P.sc_buf_fence[s] = 0;
	finish_pending_wb();
	CTIL_N(dx12_poll_debug_messages)("wait");
}

void CTIL_N(host_dx12p_flush)(void)
{
	ID3D12CommandList *lists[1];
	uint64_t val;
	uint32_t s;
	HRESULT hr;
	if (!P.open)
		return;
	CTIL_N(dx12_cmd_lock)();
	if (!P.recording) {
		int wb = P.wb_pending;
		CTIL_N(dx12_cmd_unlock)();
		if (wb)
			CTIL_N(host_dx12p_wait)();
		return;
	}
	s = P.slot;
	flush_pending_barriers();
	hr = ID3D12GraphicsCommandList_Close(P.cl);
	P.recording = 0;
	CTIL_N(dx12_cmd_state_reset)(0);
	if (FAILED(hr)) {
		CTIL_N(dx12_cmd_unlock)();
		return;
	}
	lists[0] = (ID3D12CommandList *)P.cl;
	ID3D12CommandQueue_ExecuteCommandLists(P.queue, 1, lists);
	val = ++P.next_fence_val;
	if (SUCCEEDED(ID3D12CommandQueue_Signal(P.queue, P.fence, val))) {
		P.slot_fence_val[s] = val;
		if (P.wb_pending && P.wb_fence_val == 0)
			P.wb_fence_val = val;
	}
	P.slot = (s + 1u) % DX12P_IN_FLIGHT;
	CTIL_N(dx12_cmd_unlock)();
}

int32_t CTIL_N(host_dx12p_read_image_rect)(uint32_t image, uint32_t x, uint32_t y, uint32_t width, uint32_t height,
	uint32_t offset, uint32_t texel_bytes, uint32_t plane)
{
	struct dx12p_target *t;
	D3D12_RESOURCE_DESC rd, tile_rd;
	D3D12_PLACED_SUBRESOURCE_FOOTPRINT fp;
	D3D12_TEXTURE_COPY_LOCATION dst_loc, src_loc;
	D3D12_BOX box;
	D3D12_RESOURCE_STATES prev;
	UINT num_rows = 0;
	UINT64 row_bytes = 0, total_bytes = 0, stage_off = 0, need_cap;

	if (!P.open || image == 0 || image > P.nimg || !P.img[image - 1u].res || width == 0 || height == 0)
		return -1;
	if ((uint64_t)offset + (uint64_t)width * height * texel_bytes > DX12P_WRITEBACK_SIZE)
		return -1;
	t = &P.img[image - 1u];
	rd = ID3D12Resource_GetDesc(t->res);
	tile_rd = rd;
	tile_rd.Width = width;
	tile_rd.Height = height;
	tile_rd.DepthOrArraySize = 1;
	tile_rd.MipLevels = 1;
	ID3D12Device_GetCopyableFootprints(P.dev, &tile_rd, plane ? 1u : 0u, 1, 0, &fp, &num_rows, &row_bytes,
					   &total_bytes);
	if (total_bytes == 0)
		return -1;

	if (P.wb_pending && P.wb_fence_val > 0) {
		wait_fence_value(P.wb_fence_val);
		finish_pending_wb();
	}
	stage_off = (P.wb_pending && P.wb_fence_val == 0)
		? ((P.wb_stage_used + 511ull) & ~511ull) : 0ull;
	if (P.wb_pending && P.wb_fence_val == 0 &&
	    (P.wb_count >= 16u || stage_off + total_bytes > P.wb_staging_cap)) {
		CTIL_N(host_dx12p_flush)();
		if (P.wb_fence_val > 0)
			wait_fence_value(P.wb_fence_val);
		finish_pending_wb();
		stage_off = 0;
	}
	if (stage_off == 0) {
		need_cap = total_bytes > DX12P_WRITEBACK_SIZE ? total_bytes : DX12P_WRITEBACK_SIZE;
		if (ensure_wb_staging(need_cap) != 0)
			return -1;
	}
	CTIL_N(dx12_cmd_lock)();
	if (!P.recording && CTIL_N(host_dx12p_frame_begin)() == 0) {
		CTIL_N(dx12_cmd_unlock)();
		return -1;
	}
	prev = t->state;
	transition_target(t, D3D12_RESOURCE_STATE_COPY_SOURCE);
	memset(&dst_loc, 0, sizeof dst_loc);
	dst_loc.pResource = P.wb_staging;
	dst_loc.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
	dst_loc.PlacedFootprint = fp;
	dst_loc.PlacedFootprint.Offset = stage_off;
	memset(&src_loc, 0, sizeof src_loc);
	src_loc.pResource = t->res;
	src_loc.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
	src_loc.SubresourceIndex = plane ? 1u : 0u;
	box.left = x;
	box.top = y;
	box.front = 0;
	box.right = x + width;
	box.bottom = y + height;
	box.back = 1;
	flush_pending_barriers();
	ID3D12GraphicsCommandList_CopyTextureRegion(P.cl, &dst_loc, 0, 0, 0, &src_loc, &box);
	transition_target(t, prev);

	P.wb_entries[P.wb_count].fp_off = stage_off;
	P.wb_entries[P.wb_count].total_bytes = total_bytes;
	P.wb_entries[P.wb_count].off = offset;
	P.wb_entries[P.wb_count].w = width;
	P.wb_entries[P.wb_count].h = height;
	P.wb_entries[P.wb_count].texel_bytes = texel_bytes;
	P.wb_entries[P.wb_count].pitch = fp.Footprint.RowPitch;
	P.wb_count++;
	P.wb_stage_used = stage_off + total_bytes;
	P.wb_pending = 1;
	CTIL_N(dx12_cmd_unlock)();
	return 0;
}

int32_t CTIL_N(host_dx12p_read_image)(uint32_t image, uint32_t width, uint32_t height, uint32_t offset,
	uint32_t texel_bytes)
{
	return CTIL_N(host_dx12p_read_image_rect)(image, 0, 0, width, height, offset, texel_bytes, 0);
}

uint32_t CTIL_N(host_dx12p_pixel)(uint32_t x, uint32_t y)
{
	const uint8_t *p;
	materialize_headless_readback();
	if (!P.read_host || x >= P.read_w || y >= P.read_h)
		return 0;
	p = P.read_host + ((size_t)y * P.read_w + x) * 4u;
	if (P.read_is_bgra)
		return ((uint32_t)p[2] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[0] << 8) | p[3];
	return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

static int32_t dx12p_dump_host(const char *path)
{
	FILE *f;
	uint8_t *row;
	uint32_t x, y;
	materialize_headless_readback();
	if (!P.read_host || P.read_w == 0 || P.read_h == 0 || !path)
		return -1;
	f = fopen(path, "wb");
	if (!f)
		return -1;
	row = (uint8_t *)malloc((size_t)P.read_w * 3u);
	if (!row) {
		fclose(f);
		return -1;
	}
	fprintf(f, "P6\n%u %u\n255\n", P.read_w, P.read_h);
	for (y = 0; y < P.read_h; y++) {
		const uint8_t *p = P.read_host + (size_t)y * P.read_w * 4u;
		for (x = 0; x < P.read_w; x++) {
			const uint8_t *px = p + 4u * x;
			if (P.read_is_bgra) {
				row[3u * x + 0] = px[2];
				row[3u * x + 1] = px[1];
				row[3u * x + 2] = px[0];
			} else {
				row[3u * x + 0] = px[0];
				row[3u * x + 1] = px[1];
				row[3u * x + 2] = px[2];
			}
		}
		fwrite(row, 3, P.read_w, f);
	}
	free(row);
	fclose(f);
	return 0;
}

int32_t CTIL_N(host_dx12p_dump)(const char *path)
{
	char pbuf[1024];
	return dx12p_dump_host(ctil_kit_name(path, pbuf, sizeof pbuf));
}

uint32_t CTIL_N(host_dx12p_format_features)(uint32_t format)
{
	D3D12_FEATURE_DATA_FORMAT_SUPPORT fs;
	uint32_t bits = 0;
	if (!P.open || !P.dev)
		return 0;
	memset(&fs, 0, sizeof fs);
	fs.Format = (DXGI_FORMAT)format;
	if (FAILED(ID3D12Device_CheckFeatureSupport(P.dev, D3D12_FEATURE_FORMAT_SUPPORT, &fs, sizeof fs)))
		return 0;
	if (fs.Support1 & D3D12_FORMAT_SUPPORT1_DEPTH_STENCIL)
		bits |= 1u;
	if (fs.Support1 & D3D12_FORMAT_SUPPORT1_RENDER_TARGET)
		bits |= 2u;
	if (fs.Support1 & D3D12_FORMAT_SUPPORT1_SHADER_SAMPLE)
		bits |= 4u;
	if (fs.Support1 & (D3D12_FORMAT_SUPPORT1_TEXTURE2D | D3D12_FORMAT_SUPPORT1_TEXTURE3D))
		bits |= 8u | 16u;
	if (fs.Support1 & D3D12_FORMAT_SUPPORT1_TYPED_UNORDERED_ACCESS_VIEW)
		bits |= 32u;
	return bits;
}

void CTIL_N(host_dx12p_say_depth_formats)(void)
{
	static const struct {
		DXGI_FORMAT fmt;
		const char *name;
	} d[] = {
		{ DXGI_FORMAT_D24_UNORM_S8_UINT, "D24_UNORM_S8_UINT" },
		{ DXGI_FORMAT_D32_FLOAT_S8X24_UINT, "D32_FLOAT_S8X24_UINT" },
		{ DXGI_FORMAT_D32_FLOAT, "D32_FLOAT" },
		{ DXGI_FORMAT_D16_UNORM, "D16_UNORM" },
	};
	size_t i;
	fprintf(stderr, "present: depth/stencil formats the D3D12 device has:");
	for (i = 0; i < sizeof d / sizeof d[0]; i++)
		fprintf(stderr, " %s %s", d[i].name,
			(CTIL_N(host_dx12p_format_features)((uint32_t)d[i].fmt) & 1u) ? "yes" : "no");
	fprintf(stderr, "\n");
}

uint32_t CTIL_N(host_dx12p_shade_debug)(void)
{
	const char *v = CTIL_N(setting)("SHADE_DEBUG");
	char *end;
	unsigned long n;
	if (!v || !*v)
		return 0;
	n = strtoul(v, &end, 10);
	return (*end || n > 0xFFFFFFFFul) ? 0u : (uint32_t)n;
}

void CTIL_N(host_dx12p_say)(const char *s)
{
	if (s)
		fprintf(stderr, "%s\n", s);
}
