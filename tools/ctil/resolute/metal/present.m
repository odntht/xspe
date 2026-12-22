/* present.m - Metal 4 presenter device layer (Objective-C MRC).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Metal 4 equivalent of tools/ctil/resolute/vulkan/present.c, compiled with
 * -fno-objc-arc -Wall -Wextra -Werror on Apple platforms. Uses
 * MTL4CommandQueue, per-slot MTL4CommandAllocator + MTL4CommandBuffer,
 * MTLSharedEvent + dispatch_semaphore_t triple buffering, MTLResidencySet,
 * MTLStorageModeShared upload rings, MTLStorageModePrivate render targets,
 * MTLStorageModeMemoryless transient depth/MSAA, SDL3 CAMetalLayer windowing
 * [SDL3MTL], and MTLCaptureManager .gputrace capture [MTLSDK] [MTLTBDR]
 * [MTLVAL] [MTLPROF] [APPLEM5].
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#import "metal_priv.h"
#include "../common/setting.h" /* --mtl-capture: the platform's store */

/* the window: the window state's (tools/ctil/resolute/window), its sdl3 back end's layer (XSPE_WINDOW_HOST=sdl;
   cmake/switch.cmake refuses Metal with another) */
#if defined(CTIL_WINDOW_SDL)
#define PRESENT_WINDOW 1
#include "../window/window.h"

/* the window's size in pixels to WIDTH and HEIGHT, as its back end last noted it (left as they are before) */
static void win_pixel_size(uint32_t *width, uint32_t *height)
{
	uint32_t p = CTIL_N(win).pixels[0];
	if (p) {
		*width = p & 0xFFFF;
		*height = p >> 16;
	}
}
#endif

#if defined(__has_include)
#if __has_include("xspe_commit.h")
#include "xspe_commit.h"
#endif
#endif
#ifndef XSPE_COMMIT
#define XSPE_COMMIT "no commit"
#endif

#define MTLP_IN_FLIGHT 3u
#define MTLP_MAX_IMAGES 2048u
#define MTLP_MAX_IMPORTS 64u
/* the compute rasteriser's threadgroup: 8 x 8 lanes, one slice */
#define MTLP_RASTER_TG_W 8u
#define MTLP_RASTER_TG_H 8u
#define MTLP_RASTER_TG_D 1u
#define MTLP_RASTER_TG_THREADS (MTLP_RASTER_TG_W * MTLP_RASTER_TG_H * MTLP_RASTER_TG_D)
#define MTLP_UPLOAD_DEFAULT (16u * 1024u * 1024u)
#define MTLP_UPLOAD_MIN (1u * 1024u * 1024u)

struct mtlp_target {
	id<MTLTexture> tex;
	uint32_t w;
	uint32_t h;
	uint32_t d;
	uint32_t layers;
	uint32_t levels;
	MTLPixelFormat fmt;
	int memoryless;
};

/* guest memory imported with no copy: an MTLBuffer over the host pointer of one page-aligned range */
struct mtlp_import {
	id<MTLBuffer> buf;
	uint64_t ptr;
	uint32_t bytes;
	uint32_t gen;
	uint64_t gpu;
};

static struct {
	int open;
	uint32_t width;
	uint32_t height;
	int fullscreen;
	int follow;
	int window;
	id<MTLDevice> dev;
	id<MTL4Compiler> comp;   /* the Metal 4 compiler, made with the first compute pipeline */
	id<MTL4CommandQueue> queue;
	id<MTLResidencySet> residency_set;
	id<MTLBinaryArchive> binary_archive;
	char archive_path[1024];
	id<MTL4CommandAllocator> alloc[MTLP_IN_FLIGHT];
	id<MTL4CommandBuffer> cb[MTLP_IN_FLIGHT];
	uint64_t slot_fence_val[MTLP_IN_FLIGHT];
	id<MTLSharedEvent> shared_event;
	uint64_t next_fence_val;
	dispatch_semaphore_t frame_sem;
	uint32_t slot;
	int frame_recording;
	id<MTLBuffer> upload_buf;
	uint8_t *upload_ptr;
	uint32_t upload_size;
	uint32_t upload_chunk;
	struct mtlp_import imports[MTLP_MAX_IMPORTS];
	uint32_t nimports;
	uint32_t import_gen;
	id<MTLBuffer> read_buf;
	uint8_t *read_ptr;
	uint32_t read_cap;
	uint32_t read_w;
	uint32_t read_h;
	int read_is_bgra;
	struct mtlp_target img[MTLP_MAX_IMAGES];
	uint32_t nimg;
	CAMetalLayer *metal_layer;
	uint32_t layer_w;
	uint32_t layer_h;
	int capturing;
	char capture_path[1024];
	char title_buf[256];
	size_t title_len;
	uint32_t rect_x;
	uint32_t rect_y;
	uint32_t rect_w;
	uint32_t rect_h;
} P;

static int is_depth_or_stencil_format(MTLPixelFormat fmt)
{
	switch (fmt) {
	case MTLPixelFormatDepth16Unorm:
	case MTLPixelFormatDepth32Float:
	case MTLPixelFormatStencil8:
	case MTLPixelFormatDepth32Float_Stencil8:
		return 1;
	default:
		return 0;
	}
}

static int is_bgra_format(MTLPixelFormat fmt)
{
	return fmt == MTLPixelFormatBGRA8Unorm || fmt == MTLPixelFormatBGRA8Unorm_sRGB;
}

static void residency_add(id<MTLAllocation> alloc)
{
	if (P.residency_set && alloc) {
		[P.residency_set addAllocation:alloc];
		[P.residency_set commit];
	}
}

static void residency_remove(id<MTLAllocation> alloc)
{
	if (P.residency_set && alloc && [P.residency_set containsAllocation:alloc]) {
		[P.residency_set removeAllocation:alloc];
		[P.residency_set commit];
	}
}

static void imports_clear(void)
{
	uint32_t i;
	for (i = 0; i < P.nimports; i++) {
		if (P.imports[i].buf) {
			residency_remove(P.imports[i].buf);
			[P.imports[i].buf release];
			P.imports[i].buf = nil;
		}
		memset(&P.imports[i], 0, sizeof P.imports[i]);
	}
	P.nimports = 0;
}

static int ensure_read_buffer(uint32_t bytes)
{
	if (P.read_buf && P.read_cap >= bytes)
		return 0;
	if (P.read_buf) {
		residency_remove(P.read_buf);
		[P.read_buf release];
		P.read_buf = nil;
		P.read_ptr = NULL;
		P.read_cap = 0;
	}
	/* MTLStorageModeShared enables zero-copy CPU readback on Apple Silicon unified memory [MTLTBDR] [APPLEM5]. */
	P.read_buf = [P.dev newBufferWithLength:bytes options:MTLResourceStorageModeShared];
	if (!P.read_buf)
		return -1;
	P.read_ptr = (uint8_t *)[P.read_buf contents];
	P.read_cap = bytes;
	residency_add(P.read_buf);
	return 0;
}

static int make_upload_ring(void)
{
	uint32_t sz = MTLP_UPLOAD_DEFAULT;
	while (sz >= MTLP_UPLOAD_MIN) {
		P.upload_buf = [P.dev newBufferWithLength:sz options:MTLResourceStorageModeShared];
		if (P.upload_buf) {
			P.upload_ptr = (uint8_t *)[P.upload_buf contents];
			P.upload_size = sz;
			P.upload_chunk = sz;
			residency_add(P.upload_buf);
			return 0;
		}
		sz >>= 1;
	}
	return -1;
}

static void start_capture_if_requested(void)
{
	const char *cap_path = CTIL_N(setting)("MTL_CAPTURE");
	if (!cap_path || !cap_path[0])
		return;
	NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
	MTLCaptureManager *mgr = [MTLCaptureManager sharedCaptureManager];
	if (![mgr supportsDestination:MTLCaptureDestinationGPUTraceDocument]) {
		fprintf(stderr,
			CTIL_NAME ": %s \"%s\" asked for a capture, but MTLCaptureDestinationGPUTraceDocument is unavailable "
			"(Metal's MTL_CAPTURE_ENABLED=1 in the environment enables it) [MTLPROF]\n",
			CTIL_N(setting_said)("MTL_CAPTURE"), cap_path);
		[pool drain];
		return;
	}
	NSString *ns_path = [NSString stringWithUTF8String:cap_path];
	NSURL *url = [NSURL fileURLWithPath:ns_path];
	[[NSFileManager defaultManager] removeItemAtURL:url error:nil];
	MTLCaptureDescriptor *cd = [[MTLCaptureDescriptor alloc] init];
	cd.captureObject = P.dev;
	cd.destination = MTLCaptureDestinationGPUTraceDocument;
	cd.outputURL = url;
	NSError *err = nil;
	if ([mgr startCaptureWithDescriptor:cd error:&err]) {
		P.capturing = 1;
		snprintf(P.capture_path, sizeof P.capture_path, "%s", cap_path);
	} else {
		fprintf(stderr, CTIL_NAME ": MTLCaptureManager startCapture failed for \"%s\": %s\n",
			cap_path, err ? [[err localizedDescription] UTF8String] : "unknown error");
	}
	[cd release];
	[pool drain];
}

int32_t CTIL_N(host_mtlp_open)(uint32_t width, uint32_t height, uint32_t mode)
{
	uint32_t kind = mode & 3u;
	uint32_t i;
	if (P.open)
		return 0;
	memset(&P, 0, sizeof P);
	P.width = width;
	P.height = height;
	P.fullscreen = (mode & 4u) != 0;
	P.follow = (mode & 8u) == 0;

	P.dev = CTIL_N(mtl_select_device)();
	if (!P.dev)
		return -1;
	CTIL_N(mtl_log_validation_status)(P.dev);

#ifdef PRESENT_WINDOW
	if (kind == 1 || (kind == 0 && CTIL_N(win_available)())) {
		void *layer = NULL;
		if (CTIL_N(win_open)(0, width, height, CTIL_WIN_OPEN_METAL | (P.fullscreen ? CTIL_WIN_OPEN_FULLSCREEN : 0)) != 0 ||
		    CTIL_N(win_metal_layer)(0, &layer) != 0) {
			CTIL_N(win_close)(0);
			if (kind == 1) {
				[P.dev release];
				P.dev = nil;
				return -5;
			}
		} else {
			P.window = 1;
			P.metal_layer = (CAMetalLayer *)layer;
			if (P.metal_layer) {
				uint32_t pw = width;
				uint32_t ph = height;
				P.metal_layer.device = P.dev;
				P.metal_layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
				P.metal_layer.framebufferOnly = YES;
				win_pixel_size(&pw, &ph);
				P.metal_layer.drawableSize = CGSizeMake((CGFloat)pw, (CGFloat)ph);
				P.layer_w = pw;
				P.layer_h = ph;
			}
		}
	}
#else
	if (kind == 1) {
		[P.dev release];
		P.dev = nil;
		return -5;
	}
#endif

	NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
	MTL4CommandQueueDescriptor *qd = [[MTL4CommandQueueDescriptor alloc] init];
	qd.label = @CTIL_NAME ".queue";
	NSError *err = nil;
	P.queue = [P.dev newMTL4CommandQueueWithDescriptor:qd error:&err];
	[qd release];
	if (!P.queue) {
		fprintf(stderr, CTIL_NAME ": newMTL4CommandQueue failed: %s\n",
			err ? [[err localizedDescription] UTF8String] : "unknown error");
		[pool drain];
		CTIL_N(host_mtlp_close)();
		return -1;
	}

	MTLResidencySetDescriptor *rd = [[MTLResidencySetDescriptor alloc] init];
	rd.label = @CTIL_NAME ".residency";
	rd.initialCapacity = 64;
	err = nil;
	P.residency_set = [P.dev newResidencySetWithDescriptor:rd error:&err];
	[rd release];
	if (!P.residency_set) {
		fprintf(stderr, CTIL_NAME ": newResidencySet failed: %s\n",
			err ? [[err localizedDescription] UTF8String] : "unknown error");
		[pool drain];
		CTIL_N(host_mtlp_close)();
		return -1;
	}
	[P.queue addResidencySet:P.residency_set];
	[P.residency_set requestResidency];
	if (P.window && P.metal_layer) {
		if (@available(macOS 26.0, iOS 26.0, *))
			[P.queue addResidencySet:P.metal_layer.residencySet];
	}

	P.binary_archive = CTIL_N(mtl_open_binary_archive)(P.dev, P.archive_path, sizeof P.archive_path);
	CTIL_N(mtl_active_archive) = P.binary_archive;

	P.shared_event = [P.dev newSharedEvent];
	if (!P.shared_event) {
		[pool drain];
		CTIL_N(host_mtlp_close)();
		return -1;
	}
	P.frame_sem = dispatch_semaphore_create((long)MTLP_IN_FLIGHT);
	if (!P.frame_sem) {
		[pool drain];
		CTIL_N(host_mtlp_close)();
		return -1;
	}

	for (i = 0; i < MTLP_IN_FLIGHT; i++) {
		MTL4CommandAllocatorDescriptor *ad = [[MTL4CommandAllocatorDescriptor alloc] init];
		ad.label = [NSString stringWithFormat:@CTIL_NAME ".alloc.%u", i];
		err = nil;
		P.alloc[i] = [P.dev newCommandAllocatorWithDescriptor:ad error:&err];
		[ad release];
		P.cb[i] = [P.dev newCommandBuffer];
		if (!P.alloc[i] || !P.cb[i]) {
			[pool drain];
			CTIL_N(host_mtlp_close)();
			return -1;
		}
	}

	if (make_upload_ring() != 0) {
		[pool drain];
		CTIL_N(host_mtlp_close)();
		return -1;
	}

	P.open = 1;
	start_capture_if_requested();
	[pool drain];
	return 0;
}

void CTIL_N(host_mtlp_close)(void)
{
	uint32_t i;
	if (P.open)
		CTIL_N(host_mtlp_wait)();
	if (P.capturing) {
		[[MTLCaptureManager sharedCaptureManager] stopCapture];
		P.capturing = 0;
	}
	if (P.binary_archive) {
		CTIL_N(mtl_save_binary_archive)(P.binary_archive, P.archive_path);
		CTIL_N(mtl_active_archive) = nil;
		[P.binary_archive release];
		P.binary_archive = nil;
	}
	for (i = 0; i < P.nimg; i++) {
		if (P.img[i].tex) {
			if (!P.img[i].memoryless)
				residency_remove(P.img[i].tex);
			[P.img[i].tex release];
			P.img[i].tex = nil;
		}
	}
	P.nimg = 0;
	if (P.read_buf) {
		residency_remove(P.read_buf);
		[P.read_buf release];
		P.read_buf = nil;
		P.read_ptr = NULL;
	}
	if (P.upload_buf) {
		residency_remove(P.upload_buf);
		[P.upload_buf release];
		P.upload_buf = nil;
		P.upload_ptr = NULL;
	}
	imports_clear();
	if (P.residency_set) {
		if (P.queue)
			[P.queue removeResidencySet:P.residency_set];
		[P.residency_set endResidency];
		[P.residency_set release];
		P.residency_set = nil;
	}
	if (P.window && P.metal_layer) {
		if (P.queue) {
			if (@available(macOS 26.0, iOS 26.0, *))
				[P.queue removeResidencySet:P.metal_layer.residencySet];
		}
		P.metal_layer = nil;
	}
	for (i = 0; i < MTLP_IN_FLIGHT; i++) {
		if (P.cb[i]) {
			[P.cb[i] release];
			P.cb[i] = nil;
		}
		if (P.alloc[i]) {
			[P.alloc[i] release];
			P.alloc[i] = nil;
		}
	}
	if (P.shared_event) {
		[P.shared_event release];
		P.shared_event = nil;
	}
	if (P.frame_sem) {
		dispatch_release(P.frame_sem);
		P.frame_sem = NULL;
	}
	if (P.queue) {
		[P.queue release];
		P.queue = nil;
	}
	if (P.comp) {
		[P.comp release];
		P.comp = nil;
	}
	if (P.dev) {
		[P.dev release];
		P.dev = nil;
	}
#ifdef PRESENT_WINDOW
	if (P.window) {
		CTIL_N(win_close)(0);
		P.window = 0;
	}
#endif
	P.open = 0;
}

uint64_t CTIL_N(host_mtlp_device)(void)
{
	return (uint64_t)(uintptr_t)P.dev;
}

uint64_t CTIL_N(host_mtlp_queue)(void)
{
	return (uint64_t)(uintptr_t)P.queue;
}

uint64_t CTIL_N(host_mtlp_residency_set)(void)
{
	return (uint64_t)(uintptr_t)P.residency_set;
}

uint64_t CTIL_N(host_mtlp_binary_archive)(void)
{
	return (uint64_t)(uintptr_t)P.binary_archive;
}

int32_t CTIL_N(host_mtlp_poll)(void)
{
#ifdef PRESENT_WINDOW
	if (P.window)
		return (CTIL_N(win_pump)(), (CTIL_N(host_win_get)(0, CTIL_WIN_GET_FLAGS) & CTIL_WIN_CLOSE) != 0);
#endif
	return 0;
}

void CTIL_N(host_mtlp_title)(uint32_t c)
{
	if (c == 0) {
		P.title_buf[P.title_len] = '\0';
#ifdef PRESENT_WINDOW
		if (P.window) {
			const char *t = P.title_buf;
			for (; *t; t++)
				CTIL_N(host_win_title)(0, (uint32_t)(unsigned char)*t);
			CTIL_N(host_win_title)(0, 0);
		}
#endif
		P.title_len = 0;
	} else if (P.title_len + 1 < sizeof P.title_buf) {
		P.title_buf[P.title_len++] = (char)c;
	}
}

void CTIL_N(host_mtlp_title_fact)(uint32_t which)
{
	const char *s = "?";
	if (which == 1)
		s = P.dev ? [[P.dev name] UTF8String] : "no device";
	else if (which == 2)
		s = XSPE_COMMIT;
	for (; *s; s++)
		CTIL_N(host_mtlp_title)((uint32_t)(unsigned char)*s);
}

void CTIL_N(host_mtlp_video_mode)(uint32_t width, uint32_t height)
{
	if (width == 0 || height == 0)
		return;
#ifdef PRESENT_WINDOW
	if (P.window && !P.fullscreen && P.follow)
		CTIL_N(host_win_want)(0, CTIL_WIN_WANT_FIT, (width & 0xFFFF) | (height & 0xFFFF) << 16);
#endif
}

uint32_t CTIL_N(host_mtlp_surface_size)(void)
{
#ifdef PRESENT_WINDOW
	if (P.window) {
		uint32_t w = P.width;
		uint32_t h = P.height;
		win_pixel_size(&w, &h);
		return (w << 16) | (h & 0xFFFFu);
	}
#endif
	return (P.width << 16) | (P.height & 0xFFFFu);
}

void CTIL_N(host_mtlp_show_rect)(uint32_t x, uint32_t y, uint32_t w, uint32_t h)
{
	P.rect_x = x;
	P.rect_y = y;
	P.rect_w = w;
	P.rect_h = h;
}

static uint32_t alloc_image_slot(void)
{
	uint32_t i;
	for (i = 0; i < P.nimg; i++)
		if (!P.img[i].tex)
			return i;
	if (P.nimg >= MTLP_MAX_IMAGES)
		return MTLP_MAX_IMAGES;
	return P.nimg++;
}

static uint32_t make_texture_2d(uint32_t width, uint32_t height, uint32_t depth, uint32_t layers, uint32_t levels,
	uint32_t format, MTLStorageMode storage, MTLTextureUsage usage, int memoryless)
{
	if (!P.open || !P.dev || width == 0 || height == 0)
		return 0;
	uint32_t idx = alloc_image_slot();
	if (idx >= MTLP_MAX_IMAGES)
		return 0;
	NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
	MTLTextureDescriptor *td = [[MTLTextureDescriptor alloc] init];
	MTLPixelFormat pf = (MTLPixelFormat)format;
	td.pixelFormat = pf;
	td.width = width;
	td.height = height;
	td.depth = depth ? depth : 1;
	td.mipmapLevelCount = levels ? levels : 1;
	td.arrayLength = layers ? layers : 1;
	if (depth > 1)
		td.textureType = MTLTextureType3D;
	else if (layers > 1)
		td.textureType = MTLTextureType2DArray;
	else
		td.textureType = MTLTextureType2D;
	td.storageMode = storage;
	td.usage = usage;
	id<MTLTexture> tex = [P.dev newTextureWithDescriptor:td];
	[td release];
	[pool drain];
	if (!tex)
		return 0;
	P.img[idx].tex = tex;
	P.img[idx].w = width;
	P.img[idx].h = height;
	P.img[idx].d = depth ? depth : 1;
	P.img[idx].layers = layers ? layers : 1;
	P.img[idx].levels = levels ? levels : 1;
	P.img[idx].fmt = pf;
	P.img[idx].memoryless = memoryless;
	if (!memoryless)
		residency_add(tex);
	return idx + 1;
}

uint32_t CTIL_N(host_mtlp_image)(uint32_t width, uint32_t height, uint32_t format)
{
	MTLPixelFormat pf = (MTLPixelFormat)format;
	MTLTextureUsage usage = is_depth_or_stencil_format(pf)
					? MTLTextureUsageRenderTarget
					: (MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
	/* MTLStorageModePrivate enables TBDR lossless compression [MTLTBDR]. */
	return make_texture_2d(width, height, 1, 1, 1, format, MTLStorageModePrivate, usage, 0);
}

uint32_t CTIL_N(host_mtlp_image_memoryless)(uint32_t width, uint32_t height, uint32_t format)
{
	/* MTLStorageModeMemoryless keeps transient depth/MSAA targets in tile memory only [MTLTBDR]. */
	return make_texture_2d(width, height, 1, 1, 1, format, MTLStorageModeMemoryless, MTLTextureUsageRenderTarget,
			       1);
}

uint32_t CTIL_N(host_mtlp_texture)(uint32_t width, uint32_t height, uint32_t depth, uint32_t layers, uint32_t levels,
	uint32_t format, uint32_t flags)
{
	MTLTextureUsage usage = MTLTextureUsageShaderRead;
	if (flags & 1u)
		usage |= MTLTextureUsageRenderTarget;
	if (flags & 2u)
		usage |= MTLTextureUsageShaderWrite;
	return make_texture_2d(width, height, depth, layers, levels, format, MTLStorageModePrivate, usage, 0);
}

uint64_t CTIL_N(host_mtlp_image_handle)(uint32_t image)
{
	if (image == 0 || image > P.nimg)
		return 0;
	return (uint64_t)(uintptr_t)P.img[image - 1].tex;
}

void CTIL_N(host_mtlp_image_free)(uint32_t image)
{
	if (image == 0 || image > P.nimg || !P.img[image - 1].tex)
		return;
	struct mtlp_target *t = &P.img[image - 1];
	CTIL_N(host_mtlp_wait)();
	if (!t->memoryless)
		residency_remove(t->tex);
	[t->tex release];
	memset(t, 0, sizeof *t);
}

static void pass_barrier_cb(id<MTL4CommandBuffer> cb)
{
	id<MTL4ComputeCommandEncoder> comp = [cb computeCommandEncoder];
	MTLStages stages = MTLStageVertex | MTLStageFragment | MTLStageTile | MTLStageDispatch | MTLStageBlit;
	[comp barrierAfterStages:stages beforeQueueStages:stages visibilityOptions:MTL4VisibilityOptionDevice];
	[comp endEncoding];
}

void CTIL_N(host_mtlp_texture_copy)(uint32_t image, uint32_t level, uint32_t layer, uint32_t width, uint32_t height,
	uint32_t depth, uint32_t row_bytes, uint32_t offset)
{
	if (!P.open || !P.upload_buf || image == 0 || image > P.nimg || !P.img[image - 1].tex)
		return;
	if (!P.frame_recording)
		CTIL_N(host_mtlp_frame_begin)();
	id<MTL4CommandBuffer> cb = P.cb[P.slot];
	id<MTLTexture> dst = P.img[image - 1].tex;
	uint32_t d = depth ? depth : 1;
	NSUInteger bpr = (NSUInteger)row_bytes;
	NSUInteger bpi = bpr * (NSUInteger)height;
	id<MTL4ComputeCommandEncoder> comp = [cb computeCommandEncoder];
	[comp barrierAfterQueueStages:(MTLStageVertex | MTLStageFragment | MTLStageTile | MTLStageDispatch |
				       MTLStageBlit)
			 beforeStages:MTLStageBlit
		    visibilityOptions:MTL4VisibilityOptionDevice];
	[comp copyFromBuffer:P.upload_buf
		       sourceOffset:(NSUInteger)offset
		  sourceBytesPerRow:bpr
		sourceBytesPerImage:bpi
			 sourceSize:MTLSizeMake(width, height, d)
			  toTexture:dst
		   destinationSlice:(NSUInteger)layer
		   destinationLevel:(NSUInteger)level
		  destinationOrigin:MTLOriginMake(0, 0, 0)];
	[comp endEncoding];
	/* the fragment stage samples what this copy wrote: order it after the blit */
	pass_barrier_cb(cb);
}

uint64_t CTIL_N(host_mtlp_upload_buffer)(uint32_t k)
{
	(void)k;
	return P.upload_buf ? (uint64_t)[P.upload_buf gpuAddress] : 0;
}

uint32_t CTIL_N(host_mtlp_upload_size)(void)
{
	return P.upload_size;
}

const uint8_t *CTIL_N(host_mtlp_upload_ptr)(void)
{
	return P.upload_ptr;
}

static int import_full_said = 0;

uint64_t CTIL_N(host_mtlp_guest_import)(uint64_t ptr, uint32_t bytes, uint32_t offset, uint32_t gen)
{
	uint32_t i;
	id<MTLBuffer> b;
	if (!P.open || !P.dev || ptr == 0 || bytes == 0)
		return 0;
	if (gen != P.import_gen) {
		if (P.nimports)
			CTIL_N(host_mtlp_wait)();
		imports_clear();
		P.import_gen = gen;
	}
	for (i = 0; i < P.nimports; i++) {
		if (P.imports[i].ptr == ptr && P.imports[i].bytes == bytes)
			return P.imports[i].gpu + offset;
	}
	if (P.nimports >= MTLP_MAX_IMPORTS) {
		if (!import_full_said) {
			import_full_said = 1;
			fprintf(stderr, CTIL_NAME ": guest import slots full (%u); the guest bridge falls back to copies\n",
				(unsigned)MTLP_MAX_IMPORTS);
		}
		return 0;
	}
	b = [P.dev newBufferWithBytesNoCopy:(void *)(uintptr_t)ptr
				     length:(NSUInteger)bytes
				    options:MTLResourceStorageModeShared
				deallocator:nil];
	if (!b)
		return 0;
	residency_add(b);
	i = P.nimports++;
	P.imports[i].buf = b;
	P.imports[i].ptr = ptr;
	P.imports[i].bytes = bytes;
	P.imports[i].gen = gen;
	P.imports[i].gpu = (uint64_t)[b gpuAddress];
	return P.imports[i].gpu + offset;
}

uint32_t CTIL_N(host_mtlp_upload_chunk)(void)
{
	return P.upload_chunk;
}

uint32_t CTIL_N(host_mtlp_in_flight)(void)
{
	return MTLP_IN_FLIGHT;
}

void CTIL_N(host_mtlp_put8)(uint32_t offset, uint32_t value)
{
	if (P.upload_ptr && offset < P.upload_size)
		P.upload_ptr[offset] = (uint8_t)value;
}

void CTIL_N(host_mtlp_put16)(uint32_t offset, uint32_t value)
{
	if (P.upload_ptr && offset + 2u <= P.upload_size) {
		uint16_t v = (uint16_t)value;
		memcpy(P.upload_ptr + offset, &v, 2);
	}
}

void CTIL_N(host_mtlp_put32)(uint32_t offset, uint32_t value)
{
	if (P.upload_ptr && offset + 4u <= P.upload_size)
		memcpy(P.upload_ptr + offset, &value, 4);
}

uint32_t CTIL_N(host_mtlp_get)(uint32_t offset, uint32_t bytes)
{
	uint32_t v = 0;
	if (P.upload_ptr && (bytes == 1 || bytes == 2 || bytes == 4) && offset + bytes <= P.upload_size)
		memcpy(&v, P.upload_ptr + offset, bytes);
	return v;
}

void CTIL_N(host_mtlp_put_constants)(uint32_t offset, const uint32_t *words, uint32_t bytes)
{
	if (P.upload_ptr && words && offset + bytes <= P.upload_size)
		memcpy(P.upload_ptr + offset, words, bytes);
}

uint64_t CTIL_N(host_mtlp_library_function)(uint64_t lib, const char *name)
{
	char nbuf[256];
	id<MTLLibrary> l = (id<MTLLibrary>)(uintptr_t)lib;
	if (!l || !name)
		return 0;
	NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
	NSString *fn_name = [NSString stringWithUTF8String:ctil_kit_name(name, nbuf, sizeof nbuf)];
	id<MTLFunction> fn = fn_name ? [l newFunctionWithName:fn_name] : nil;
	[pool drain];
	return (uint64_t)(uintptr_t)fn;
}

uint64_t CTIL_N(host_mtlp_frame_begin)(void)
{
	if (!P.open)
		return 0;
	if (P.frame_recording)
		return (uint64_t)(uintptr_t)P.cb[P.slot];
	dispatch_semaphore_wait(P.frame_sem, DISPATCH_TIME_FOREVER);
	if (P.slot_fence_val[P.slot] > 0)
		[P.shared_event waitUntilSignaledValue:P.slot_fence_val[P.slot] timeoutMS:UINT64_MAX];
	[P.alloc[P.slot] reset];
	[P.cb[P.slot] beginCommandBufferWithAllocator:P.alloc[P.slot]];
	/* MTL4CommandBuffer resets residency bindings on beginCommandBufferWithAllocator: [MTLSDK]. */
	[P.cb[P.slot] useResidencySet:P.residency_set];
	if (P.window && P.metal_layer) {
		if (@available(macOS 26.0, iOS 26.0, *))
			[P.cb[P.slot] useResidencySet:P.metal_layer.residencySet];
	}
	P.frame_recording = 1;
	return (uint64_t)(uintptr_t)P.cb[P.slot];
}

void CTIL_N(host_mtlp_pass_barrier)(void)
{
	if (!P.open)
		return;
	if (!P.frame_recording)
		CTIL_N(host_mtlp_frame_begin)();
	pass_barrier_cb(P.cb[P.slot]);
}

int32_t CTIL_N(host_mtlp_frame_end)(uint32_t image)
{
	if (!P.open)
		return -1;
	if (!P.frame_recording)
		CTIL_N(host_mtlp_frame_begin)();
	uint32_t s = P.slot;
	id<MTL4CommandBuffer> cb = P.cb[s];
	struct mtlp_target *src = (image >= 1 && image <= P.nimg && !P.img[image - 1].memoryless) ? &P.img[image - 1]
												   : NULL;
	id<CAMetalDrawable> drawable = nil;

	NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
	if (P.window && P.metal_layer) {
#ifdef PRESENT_WINDOW
		uint32_t pw = P.layer_w;
		uint32_t ph = P.layer_h;
		win_pixel_size(&pw, &ph);
		if (pw > 0 && ph > 0 && (pw != P.layer_w || ph != P.layer_h)) {
			P.metal_layer.drawableSize = CGSizeMake((CGFloat)pw, (CGFloat)ph);
			P.layer_w = pw;
			P.layer_h = ph;
		}
#endif
		drawable = [P.metal_layer nextDrawable];
		if (drawable && src && src->tex) {
			id<MTLTexture> dst = drawable.texture;
			NSUInteger cw = src->w < dst.width ? src->w : dst.width;
			NSUInteger ch = src->h < dst.height ? src->h : dst.height;
			if (cw > 0 && ch > 0) {
				id<MTL4ComputeCommandEncoder> comp = [cb computeCommandEncoder];
				[comp barrierAfterQueueStages:(MTLStageVertex | MTLStageFragment | MTLStageTile |
							       MTLStageDispatch | MTLStageBlit)
						 beforeStages:MTLStageBlit
					    visibilityOptions:MTL4VisibilityOptionDevice];
				[comp copyFromTexture:src->tex
					  sourceSlice:0
					  sourceLevel:0
					 sourceOrigin:MTLOriginMake(0, 0, 0)
					   sourceSize:MTLSizeMake(cw, ch, 1)
					    toTexture:dst
				     destinationSlice:0
				     destinationLevel:0
				    destinationOrigin:MTLOriginMake(0, 0, 0)];
				[comp endEncoding];
			}
		}
	} else if (src && src->tex) {
		uint32_t bytes = src->w * src->h * 4u;
		if (ensure_read_buffer(bytes) == 0) {
			id<MTL4ComputeCommandEncoder> comp = [cb computeCommandEncoder];
			[comp barrierAfterQueueStages:(MTLStageVertex | MTLStageFragment | MTLStageTile |
						       MTLStageDispatch | MTLStageBlit)
					 beforeStages:MTLStageBlit
				    visibilityOptions:MTL4VisibilityOptionDevice];
			[comp copyFromTexture:src->tex
				  sourceSlice:0
				  sourceLevel:0
				 sourceOrigin:MTLOriginMake(0, 0, 0)
				   sourceSize:MTLSizeMake(src->w, src->h, 1)
				     toBuffer:P.read_buf
			    destinationOffset:0
		       destinationBytesPerRow:(NSUInteger)src->w * 4u
		     destinationBytesPerImage:(NSUInteger)bytes];
			[comp endEncoding];
			P.read_w = src->w;
			P.read_h = src->h;
			P.read_is_bgra = is_bgra_format(src->fmt);
		}
	}

	[cb endCommandBuffer];
	uint64_t val = ++P.next_fence_val;
	dispatch_semaphore_t sem = P.frame_sem;
	MTL4CommitOptions *opts = [[MTL4CommitOptions alloc] init];
	[opts addFeedbackHandler:^(id<MTL4CommitFeedback> feedback) {
		if (feedback.error) {
			fprintf(stderr, CTIL_NAME ": MTL4 commit error: %s\n",
				[[feedback.error localizedDescription] UTF8String]);
			if (CTIL_N(mtl_validation_active)) {
				NSArray<id<MTLCommandBufferEncoderInfo>> *infos =
					feedback.error.userInfo[MTLCommandBufferEncoderInfoErrorKey];
				for (id<MTLCommandBufferEncoderInfo> info in infos) {
					fprintf(stderr, CTIL_NAME ":   encoder \"%s\" state=%ld\n",
						info.label ? [info.label UTF8String] : "(unlabeled)",
						(long)info.errorState);
				}
			}
		}
		dispatch_semaphore_signal(sem);
	}];
	if (drawable)
		[P.queue waitForDrawable:drawable];
	[P.queue commit:&cb count:1 options:opts];
	[P.queue signalEvent:P.shared_event value:val];
	if (drawable) {
		[P.queue signalDrawable:drawable];
		[drawable present];
	}
	[opts release];
	P.slot_fence_val[s] = val;
	P.frame_recording = 0;
	P.slot = (s + 1u) % MTLP_IN_FLIGHT;
	if (!P.window)
		[P.shared_event waitUntilSignaledValue:val timeoutMS:UINT64_MAX];
	[pool drain];
	return 0;
}

void CTIL_N(host_mtlp_wait)(void)
{
	if (!P.open || !P.shared_event || P.next_fence_val == 0)
		return;
	[P.shared_event waitUntilSignaledValue:P.next_fence_val timeoutMS:UINT64_MAX];
}

void CTIL_N(host_mtlp_flush)(void)
{
	if (P.open && P.frame_recording)
		CTIL_N(host_mtlp_frame_end)(0);
	CTIL_N(host_mtlp_wait)();
}

int32_t CTIL_N(host_mtlp_read_image)(uint32_t image, uint32_t width, uint32_t height, uint32_t offset,
	uint32_t texel_bytes)
{
	if (!P.open || !P.upload_buf || image == 0 || image > P.nimg || !P.img[image - 1].tex)
		return -1;
	uint32_t bytes = width * height * texel_bytes;
	if (offset + bytes > P.upload_size)
		return -1;
	if (!P.frame_recording)
		CTIL_N(host_mtlp_frame_begin)();
	id<MTL4CommandBuffer> cb = P.cb[P.slot];
	id<MTL4ComputeCommandEncoder> comp = [cb computeCommandEncoder];
	[comp barrierAfterQueueStages:(MTLStageVertex | MTLStageFragment | MTLStageTile | MTLStageDispatch |
				       MTLStageBlit)
			 beforeStages:MTLStageBlit
		    visibilityOptions:MTL4VisibilityOptionDevice];
	[comp copyFromTexture:P.img[image - 1].tex
		  sourceSlice:0
		  sourceLevel:0
		 sourceOrigin:MTLOriginMake(0, 0, 0)
		   sourceSize:MTLSizeMake(width, height, 1)
		     toBuffer:P.upload_buf
	    destinationOffset:(NSUInteger)offset
       destinationBytesPerRow:(NSUInteger)width * texel_bytes
     destinationBytesPerImage:(NSUInteger)bytes];
	[comp endEncoding];
	return CTIL_N(host_mtlp_frame_end)(0);
}

uint32_t CTIL_N(host_mtlp_pixel)(uint32_t x, uint32_t y)
{
	if (!P.read_ptr || x >= P.read_w || y >= P.read_h)
		return 0;
	const uint8_t *p = P.read_ptr + ((size_t)y * P.read_w + x) * 4u;
	if (P.read_is_bgra)
		return (uint32_t)p[2] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[0] << 8 | p[3];
	return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

int32_t CTIL_N(host_mtlp_dump)(const char *path)
{
	char pbuf[1024];
	FILE *f;
	uint8_t *row;
	uint32_t x, y;
	if (!P.read_ptr || P.read_w == 0 || P.read_h == 0)
		return -1;
	f = fopen(ctil_kit_name(path, pbuf, sizeof pbuf), "wb");
	if (!f)
		return -1;
	row = (uint8_t *)malloc((size_t)P.read_w * 3u);
	if (!row) {
		fclose(f);
		return -1;
	}
	fprintf(f, "P6\n%u %u\n255\n", P.read_w, P.read_h);
	for (y = 0; y < P.read_h; y++) {
		const uint8_t *p = P.read_ptr + (size_t)y * P.read_w * 4u;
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

void CTIL_N(host_mtlp_say)(const char *s)
{
	char sbuf[1024];
	if (s)
		fprintf(stderr, "%s\n", ctil_kit_str(s, sbuf, sizeof sbuf));
}

void CTIL_N(host_mtlp_release)(uint64_t handle)
{
	if (handle) {
		id obj = (id)(uintptr_t)handle;
		[obj release];
	}
}

uint32_t CTIL_N(host_mtlp_host_mem_import_align)(void)
{
	long pg = sysconf(_SC_PAGESIZE);
	return pg > 0 ? (uint32_t)pg : 0u;
}

/* ---- the compute rasteriser: pipeline, argument table, dispatch and readback ------------------- */

static id<MTL4ComputeCommandEncoder> g_raster_comp = nil;

uint64_t CTIL_N(host_mtlp_compute_pipeline)(uint64_t library, const char *name)
{
	char nbuf[256];
	id<MTLLibrary> lib = (id<MTLLibrary>)(uintptr_t)library;
	if (!P.open || !P.dev || !lib || !name)
		return 0;
	name = ctil_kit_name(name, nbuf, sizeof nbuf);
	NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
	NSError *err = nil;
	/* the encoder is Metal 4's, so the pipeline must be too: a Metal 3 pipeline state passed to
	 * setComputePipelineState: on an MTL4ComputeCommandEncoder dispatches nothing, silently. The
	 * compiler compiles the library's function (the AIR MTLB loaded as an MTLLibrary). */
	if (!P.comp) {
		MTL4CompilerDescriptor *cd = [[MTL4CompilerDescriptor alloc] init];
		if (cd) {
			P.comp = [P.dev newCompilerWithDescriptor:cd error:&err];
			[cd release];
		}
	}
	id<MTLComputePipelineState> ps = nil;
	if (P.comp) {
		MTL4LibraryFunctionDescriptor *fd = [[MTL4LibraryFunctionDescriptor alloc] init];
		MTL4ComputePipelineDescriptor *pd = [[MTL4ComputePipelineDescriptor alloc] init];
		if (fd && pd) {
			fd.library = lib;
			fd.name = [NSString stringWithUTF8String:name];
			pd.computeFunctionDescriptor = fd;
			pd.maxTotalThreadsPerThreadgroup = MTLP_RASTER_TG_THREADS;
			pd.threadGroupSizeIsMultipleOfThreadExecutionWidth = YES;
			ps = [P.comp newComputePipelineStateWithDescriptor:pd compilerTaskOptions:nil error:&err];
		}
		if (fd) [fd release];
		if (pd) [pd release];
	}
	if (!ps)
		fprintf(stderr, CTIL_NAME ": compute pipeline failed: %s\n",
			err ? [[err localizedDescription] UTF8String] : "unknown error");
	[pool drain];
	return ps ? (uint64_t)(uintptr_t)ps : 0;
}

uint64_t CTIL_N(host_mtlp_argument_table)(uint32_t buffers, uint32_t textures, uint32_t samplers)
{
	if (!P.open || !P.dev)
		return 0;
	MTL4ArgumentTableDescriptor *d = [[MTL4ArgumentTableDescriptor alloc] init];
	d.maxBufferBindCount = buffers;
	d.maxTextureBindCount = textures;
	d.maxSamplerStateBindCount = samplers;
	NSError *err = nil;
	id<MTL4ArgumentTable> t = [P.dev newArgumentTableWithDescriptor:d error:&err];
	[d release];
	return t ? (uint64_t)(uintptr_t)t : 0;
}

void CTIL_N(host_mtlp_compute_begin)(uint64_t pipeline, uint64_t table)
{
	if (!P.open)
		return;
	if (!P.frame_recording)
		CTIL_N(host_mtlp_frame_begin)();
	g_raster_comp = [P.cb[P.slot] computeCommandEncoder];
	/* the dispatches and the upload's blit share the VRAM: order all prior work
	   before this dispatch, or the same seed gives two different pictures. */
	[g_raster_comp barrierAfterQueueStages:(MTLStageVertex | MTLStageFragment | MTLStageTile | MTLStageDispatch |
					       MTLStageBlit)
			   beforeStages:MTLStageDispatch
		      visibilityOptions:MTL4VisibilityOptionDevice];
	[g_raster_comp setComputePipelineState:(id<MTLComputePipelineState>)(uintptr_t)pipeline];
	if (table)
		[g_raster_comp setArgumentTable:(id<MTL4ArgumentTable>)(uintptr_t)table];
}

void CTIL_N(host_mtlp_compute_texture)(uint64_t table, uint32_t slot, uint64_t texture)
{
	if (!table)
		return;
	id<MTL4ArgumentTable> t = (id<MTL4ArgumentTable>)(uintptr_t)table;
	id<MTLTexture> tex = (id<MTLTexture>)(uintptr_t)texture;
	[t setTexture:tex.gpuResourceID atIndex:(NSUInteger)slot];
}

void CTIL_N(host_mtlp_compute_sampler)(uint64_t table, uint32_t slot, uint64_t sampler)
{
	if (!table)
		return;
	id<MTL4ArgumentTable> t = (id<MTL4ArgumentTable>)(uintptr_t)table;
	id<MTLSamplerState> smp = (id<MTLSamplerState>)(uintptr_t)sampler;
	[t setSamplerState:smp.gpuResourceID atIndex:(NSUInteger)slot];
}

void CTIL_N(host_mtlp_compute_address)(uint64_t table, uint32_t slot, uint64_t address)
{
	if (!table)
		return;
	id<MTL4ArgumentTable> t = (id<MTL4ArgumentTable>)(uintptr_t)table;
	[t setAddress:(uint64_t)address atIndex:(NSUInteger)slot];
}

void CTIL_N(host_mtlp_compute_dispatch)(uint32_t gx, uint32_t gy, uint32_t gz)
{
	if (!g_raster_comp)
		return;
	[g_raster_comp dispatchThreadgroups:MTLSizeMake((NSUInteger)gx, (NSUInteger)gy, (NSUInteger)gz)
	       threadsPerThreadgroup:MTLSizeMake(MTLP_RASTER_TG_W, MTLP_RASTER_TG_H, MTLP_RASTER_TG_D)];
}

void CTIL_N(host_mtlp_compute_end)(void)
{
	if (!g_raster_comp)
		return;
	[g_raster_comp endEncoding];
	g_raster_comp = nil;
}

int32_t CTIL_N(host_mtlp_read_texture)(uint32_t image, uint32_t x, uint32_t y, uint32_t w, uint32_t h,
	uint32_t offset, uint32_t texel_bytes)
{
	if (!P.open || !P.upload_buf || image == 0 || image > P.nimg || !P.img[image - 1].tex)
		return -1;
	uint32_t bytes = w * h * texel_bytes;
	if (offset + bytes > P.upload_size)
		return -1;
	if (!P.frame_recording)
		CTIL_N(host_mtlp_frame_begin)();
	id<MTL4CommandBuffer> cb = P.cb[P.slot];
	id<MTL4ComputeCommandEncoder> comp = [cb computeCommandEncoder];
	[comp barrierAfterQueueStages:(MTLStageVertex | MTLStageFragment | MTLStageTile | MTLStageDispatch |
				       MTLStageBlit)
			 beforeStages:MTLStageBlit
		    visibilityOptions:MTL4VisibilityOptionDevice];
	[comp copyFromTexture:P.img[image - 1].tex
		  sourceSlice:0
		  sourceLevel:0
		 sourceOrigin:MTLOriginMake((NSUInteger)x, (NSUInteger)y, 0)
		   sourceSize:MTLSizeMake((NSUInteger)w, (NSUInteger)h, 1)
		     toBuffer:P.upload_buf
	    destinationOffset:(NSUInteger)offset
       destinationBytesPerRow:(NSUInteger)w * texel_bytes
     destinationBytesPerImage:(NSUInteger)w * (NSUInteger)h * texel_bytes];
	[comp endEncoding];
	return CTIL_N(host_mtlp_frame_end)(0);
}

void CTIL_N(host_mtlp_upload_texture)(uint32_t image, uint32_t x, uint32_t y, uint32_t w, uint32_t h,
	uint32_t offset, uint32_t texel_bytes)
{
	if (!P.open || !P.upload_buf || image == 0 || image > P.nimg || !P.img[image - 1].tex)
		return;
	if (!P.frame_recording)
		CTIL_N(host_mtlp_frame_begin)();
	id<MTL4CommandBuffer> cb = P.cb[P.slot];
	id<MTL4ComputeCommandEncoder> comp = [cb computeCommandEncoder];
	[comp barrierAfterQueueStages:(MTLStageVertex | MTLStageFragment | MTLStageTile | MTLStageDispatch |
				       MTLStageBlit)
			 beforeStages:MTLStageBlit
		    visibilityOptions:MTL4VisibilityOptionDevice];
	[comp copyFromBuffer:P.upload_buf
		       sourceOffset:(NSUInteger)offset
		  sourceBytesPerRow:(NSUInteger)w * texel_bytes
		sourceBytesPerImage:(NSUInteger)w * (NSUInteger)h * texel_bytes
			 sourceSize:MTLSizeMake((NSUInteger)w, (NSUInteger)h, 1)
			  toTexture:P.img[image - 1].tex
		   destinationSlice:0
		   destinationLevel:0
		  destinationOrigin:MTLOriginMake((NSUInteger)x, (NSUInteger)y, 0)];
	[comp endEncoding];
}
