/* present.c - the vulkan resolute's device layer: device, frames, targets, presentation.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * What the presenter (src/present) cannot say in Vulkan commands alone:
 * the instance and the device, the images the RSX surfaces become, a
 * host-visible upload buffer, the frame's command buffer and its
 * submission, and showing an image: blitted to the window's swapchain (the
 * build's window host, tools/ctil/resolute/window: its surface), or to an
 * offscreen image that is read back (headless), whose pixels the
 * description can read and dump as a PPM.
 *
 * Layouts: colour targets stay in COLOR_ATTACHMENT_OPTIMAL (GENERAL on a
 * device that reads a pixel's colour in place, below), depth targets
 * in DEPTH_ATTACHMENT_OPTIMAL or DEPTH_STENCIL_ATTACHMENT_OPTIMAL, between
 * and within frames; a frame ends with the shown image blitted out and put
 * back. One frame is in flight: frame_begin waits for the last one.
 *
 * Textures (src/present/texture.lisp): sampled images with levels and
 * layers (cube faces, 3D slices) filled from the upload buffer, and a
 * write-back buffer that images are copied into for the description to
 * store in guest memory, or to hash (host_vkp_hash_rgb; host_vkp_hash_later
 * hashes a picture once its frame has run, in its slot's area of the
 * buffer, with no wait of its own). Every image's layout is tracked; host_vkp_image_use
 * moves it to what it is used as next (attachment, sampled, transfer).
 * The pipeline layout's set 0 is the texture set: 20 combined image
 * samplers. The description's planner puts them there (src/isa/vk/
 * sampler.lisp, VK-EMIT-DESCRIPTORS): pushed (VK_KHR_push_descriptor; the
 * set layout then made for pushes), or written into a set of tex_pool
 * (host_vkp_texture_pool; frame_begin empties it) and bound.
 *
 * A pixel's colour read in place (a Vita fragment program's GXP flag 7):
 * with VK_KHR_dynamic_rendering_local_read, colour targets carry
 * INPUT_ATTACHMENT usage and set 0 has binding 20, an input attachment (the
 * fragment stage). A pass whose draws read their colour has its colour
 * targets in GENERAL (host_vkp_image_use 5; src/present/frame.lisp), others
 * in COLOR_ATTACHMENT_OPTIMAL; host_vkp_read_barrier orders the earlier
 * draws' writes before such a draw's reads (a by-region barrier).
 *
 * What the device takes (host_vk_on, the description's VK-ON): the
 * extensions it was made with, and every other key (a command, a feature,
 * a form) but those the driver table (bans.h) or --vk-off turns off.
 * The planner of the description chooses among the plans that remain.
 *
 * The upload buffer: UPLOAD_SIZE bytes of offsets, one allocation where the
 * device gives one that large, else UPLOAD_SIZE / chunk allocations of a
 * power-of-two chunk (make_upload: the driver's maximum allocation size, a
 * heap of less than 16 x UPLOAD_SIZE, or an allocation refused). A range
 * the description uses lies in one chunk (src/present/frame.lisp keeps it
 * so); every offset here is an offset of the whole space, the chunk it
 * falls in found from it. Set 1 and the rasterizers' set are made once
 * per chunk. Its memory is host memory the device reads (HOST_VISIBLE |
 * HOST_COHERENT), or, when the description says it never reads the buffer
 * back (host_vkp_open's mode 16) and a DEVICE_LOCAL | HOST_VISIBLE |
 * HOST_COHERENT type lies on a heap of 16 x UPLOAD_SIZE or more (resizable
 * BAR; an integrated GPU's one heap), device memory the host writes through
 * the BAR: the shaders then read it without crossing the bus. The host only
 * writes it then (write-combined: reads would be uncached), and
 * host_vkp_upload_to_guest refuses. Which one is said at open when asked.
 *
 * Settings (the options, setting.h): --vk-device <n> picks a physical device (default: the
 * build's device by identity, gpupick.h; with none, the first discrete GPU); --vk-upload-chunk <MB> splits the upload buffer into chunks of
 * at most that size (a test of the split); --vk-upload-host 1 keeps it in host memory when
 * device memory was asked for (a test of the fallback); --vk-off <key>,... turns keys off as the
 * driver table does (a test of the other plans); --dump-frames <dir> writes every
 * headless frame as <dir>/frame-NNNNN.ppm.
 */
#if !defined(_WIN32) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <pthread.h>
#include <time.h>
#include <vulkan/vulkan.h>

#include "vulkan.h"
#include "../common/setting.h" /* the settings the run was given: CTIL_N(setting)("VK_OFF") */
#include "pipeline_record.h"
#include "bans.h"
#include "handover.h"       /* the frame handed to the thread that shows it in the window */
#include "swapcopy.h"       /* swap_copy: guest bytes to host bytes, every n reversed */
#include "unix.h"
#include "vklimits.h"       /* this build's Vulkan limits, features, extensions (<build>/gen) */
#include "vkexts.h"         /* the extensions this build's Vulkan headers declare (<build>/gen, cmake/vkexts.cmake) */
#if defined(__has_include)
#if __has_include("vkgpu.h")
#include "vkgpu.h"          /* this build's GPU by identity (<build>/gen, cmake/vkgpuid.cmake) */
#endif
#endif
#include "gpupick.h"

/* The paths of optional extensions compiled in: in a baked build those vklimits.h's constants allow (the build's
   device or profile has them), in a dynamic build (KIT_VK_DYNAMIC: vklimits.h's names read the run's device,
   cmake/vkdynamic.cmake) every one the headers know, each behind the run's check (docs/build-models.md) */
#if defined(KIT_VK_DYNAMIC)
#define PRESENT_CUSTOM_BORDER 1
#elif defined(KIT_VK_EXTENSION_EXT_CUSTOM_BORDER_COLOR) && KIT_VK_FEATURE_CUSTOM_BORDER_COLORS && \
	KIT_VK_FEATURE_CUSTOM_BORDER_COLOR_WITHOUT_FORMAT
#define PRESENT_CUSTOM_BORDER 1
#else
#define PRESENT_CUSTOM_BORDER 0
#endif
#if XSPE_VK_HAS_KHR_SHADER_FMA && defined(KIT_VK_DYNAMIC)
#define PRESENT_FMA 1
#elif XSPE_VK_HAS_KHR_SHADER_FMA && defined(KIT_VK_EXTENSION_KHR_SHADER_FMA) && KIT_VK_FEATURE_SHADER_FMA_FLOAT32
#define PRESENT_FMA 1
#else
#define PRESENT_FMA 0
#endif

/* the build's window host (XSPE_WINDOW_HOST, docs/window.md): a window, unless it is none */
#if defined(CTIL_WINDOW_SDL) || defined(CTIL_WINDOW_X11) || defined(CTIL_WINDOW_WIN)
#define PRESENT_WINDOW 1
#include "../window/window.h"
#include "hostframe.h"      /* the frame's deadline wait: its stamps, the way it shows (docs/hostisa.md) */
#ifdef CTIL_HOSTISA_TABLE
/* the build's table, its constants only (its rows are framewait.h's): the present path it priced for MAILBOX and
   IMMEDIATE (HOSTISA_VULKAN_PATH, src/hostisa/gpu/vk.lisp :paths) */
#define HOSTISA_CONSTANTS_ONLY 1
#include CTIL_HOSTISA_TABLE
#endif

/* window I's size in pixels to W and H, as the state has it (left as they are before the window says one) */
static void win_pixel_size(uint32_t i, uint32_t *w, uint32_t *h)
{
	uint32_t p = CTIL_N(win).pixels[CTIL_WIN_I(i)];
	if ((p & 0xFFFF) && (p >> 16)) {
		*w = p & 0xFFFF;
		*h = p >> 16;
	}
}
#endif

extern VkDevice CTIL_N(vk_device);    /* vulkan.c: extension commands are looked up through it */
extern VkPipelineCache CTIL_N(vk_pipeline_cache);
extern uint32_t CTIL_N(vk_pipeline_cache_used);
extern void (*CTIL_N(vk_retire_sampler_fn))(VkDevice dev, VkSampler s, const VkAllocationCallbacks *alloc);
extern void (*CTIL_N(vk_retire_image_view_fn))(VkDevice dev, VkImageView v, const VkAllocationCallbacks *alloc);
extern void (*CTIL_N(vk_flush_barriers_fn))(VkCommandBuffer cb);

#define VKP_BARRIER_BATCH_MAX 32u

#define MAX_IMAGES 2048
#define UPLOAD_SIZE (256u << 20)    /* the upload space */
#ifdef CTIL_HOST_BODY_HOST_VKP_UPLOAD_SIZE
_Static_assert(UPLOAD_SIZE == 0x10000000u, "src/hostisa/gpu/vkbody.lisp has another UPLOAD_SIZE");
#endif
#ifdef CTIL_HAVE_HOST_VAR_VKP_STATE
#define VKP_STATE_SYNC() do { \
	CTIL_N(vkp_state).up_chunk = P.up_chunk; \
	CTIL_N(vkp_state).up_cached = P.up_cached; \
	CTIL_N(vkp_state).hash_n = P.hash_n; \
	CTIL_N(vkp_state).q_accum = P.q_accum; \
} while (0)
#else
#define VKP_STATE_SYNC() ((void)0)
#endif
#define UPLOAD_CHUNKS 8               /* its allocations at most: chunks of 32 MB or more */
#define WRITEBACK_SIZE (16u << 20)
/* a picture copied at its frame's end to be hashed once the frame has run (host_vkp_hash_later): slot S's area of the
   write-back buffer, the upper half (a read back, the GS's pages included, uses the lower), 4 MiB each */
#define HASH_AREA_SIZE (4u << 20)
#define HASH_AREA(s) (WRITEBACK_SIZE / 2 + (s) * HASH_AREA_SIZE)
#define HASH_RING 8 /* the hashes made and not yet taken */
#define TEXTURE_BINDINGS 20

struct target {
	VkImage image;
	VkImageView view;
	VkImageView *layer_views;
	VkDeviceMemory mem;
	uint32_t width, height, format, depth;
	VkImageLayout layout;
	uint32_t extent, layers, levels, flags;  /* textures: depth (3D), layers, levels, host_vkp_texture flags */
	uint32_t host_transfer;                  /* 1: created with VK_IMAGE_USAGE_HOST_TRANSFER_BIT_EXT */
};

#define RASTER_PIPES 64 /* the rasterizers' compute pipelines kept (raster.lisp makes 4, gsvk.lisp 9; a machine's
			   picture made from its rules one a program, 32 at most: pixelpicture.lisp) */
#define FRAMES_IN_FLIGHT 2 /* double-buffered command buffers, fences, pools, and retire lists */
#define QUERY_POOL_CAP 256 /* occlusion queries per frame-in-flight slot */
#define PIPE_CACHE_MAX_BYTES (32u << 20) /* 32 MiB cap for persisted VkPipelineCache blobs */

/* The queue has two users in a window, the frame's thread and the display's (show_thread), and Vulkan wants
   its submits, presents and waits one at a time: each takes this lock for the call alone. */
static pthread_mutex_t queue_lock = PTHREAD_MUTEX_INITIALIZER;

static VkResult queue_submit(const VkSubmitInfo *si, VkFence fence);
static void device_wait_idle(void);
#ifdef PRESENT_WINDOW
static int show_start(void);
static uint64_t hf_ns(void);
static void show_stop(void);
static void show_mark_stale(uint32_t w);
static int show_stale(void);
static void show_remake(void);
#endif

/* a window's presentation (one a window: the multiplexer's windows, CTIL_WIN_N, each its own surface and swapchain;
   docs/window.md, "Several screens") */
struct swin {
	VkSurfaceKHR surface;
	VkSwapchainKHR swapchain;
	VkImage images[8];
	uint32_t count;
	VkExtent2D extent;
	uint32_t format;
	uint32_t mode, asked;          /* the present mode in use (CTIL_WIN_FIFO ...), and the one asked for */
	VkSemaphore rendered[8];       /* an image's commands done: its present waits for it */
	VkSemaphore acquired_sem[FRAMES_IN_FLIGHT]; /* direct: the image acquired, the frame's commands wait for it */
	VkFence acquired;              /* copied: the image acquired, the display's thread waits for it on the CPU */
	struct target show;            /* copied: SHOW, the picture the display's thread copies to the image */
	int stale;                     /* the display's thread found the swapchain out of date (under queue_lock) */
};

static struct {
	int open, window;
	VkInstance inst;
	VkPhysicalDevice pd;
	VkDevice dev;
	VkPipelineCache pipe_cache;
	uint64_t pipe_cache_key_lo, pipe_cache_key_hi, pipe_cache_init_hash;
	size_t pipe_cache_init_size;
	VkQueue queue;
	uint32_t family;
	VkCommandPool pool;
	VkCommandBuffer cb[FRAMES_IN_FLIGHT];
	VkFence fence[FRAMES_IN_FLIGHT];
	VkFence one_shot_fence;
	int recording, submitted[FRAMES_IN_FLIGHT];
	VkImageMemoryBarrier pending_img_barriers[VKP_BARRIER_BATCH_MAX];
	uint32_t pending_img_barrier_n;
	VkCommandBuffer pending_barrier_cb;
	VkPipelineStageFlags pending_barrier_src_stage;
	VkPipelineStageFlags pending_barrier_dst_stage;
	uint32_t in_flight, slot, last_submit_slot;
	uint32_t width, height, frames;
	uint32_t vram_visible, frame_dump, use_direct, sync_wb;
	uint32_t host_image_copy, hic_uploads;
#if defined(VK_EXT_host_image_copy)
	PFN_vkCopyMemoryToImageEXT copy_mem_to_image;
	PFN_vkTransitionImageLayoutEXT transition_image_layout;
#endif
	uint32_t ext_mem_host;
	uint64_t ext_mem_host_align;
#ifdef VK_EXT_external_memory_host
	PFN_vkGetMemoryHostPointerPropertiesEXT get_mem_host_props;
	struct {
		VkBuffer buf;
		VkDeviceMemory mem;
		uint64_t size;
	} host_bufs[64];
#endif
	uint32_t last_shown_img, read_stale;
	/* lazy display/surface write-back: deferred until readback/pixel/dump/free or superseded by next flip */
	struct {
		uint32_t valid, image, width, height, texel_bytes, ea, dst_pitch, swap;
	} lazy_wb;
	/* the picture's place in the shown image (host_vkp_show_rect): 0 wide, all of it */
	uint32_t show_x, show_y, show_w, show_h;
	/* window: full screen, and whether its size follows the console's mode (not when the user gave one) */
	int fullscreen, follow;
	/* the windows. Two ways to a swapchain's image (docs/window.md, "Present paths"):
	   - copied (FIFO on a window, where an acquire waits for a vertical blank): the frame's end only blits the
	     picture into each window's SHOW and says so (HAND); the display's thread (show_thread) waits for the
	     swapchains' next images and copies SHOW to them. So nobody who ends a frame waits for the display: its
	     caller holds the machine lock (src/core/sched). SHOW rests in TRANSFER_SRC_OPTIMAL between the commands of
	     either thread. The image the swapchain gives is waited for on the CPU by the display's thread: a batch
	     that waited on the GPU for it would hold every later batch of the shared queue, and the frame's thread
	     waits for those (frame_begin), the machine lock held.
	   - direct (DIRECT: MAILBOX or IMMEDIATE on every window, where an acquire does not wait for the display):
	     the frame's end acquires each window's image without waiting (a window with none free skips the frame),
	     blits the picture straight into it in the frame's own commands, and presents: no SHOW, no second copy,
	     no thread. */
	struct swin win[CTIL_WIN_N];
	int direct;
	struct handover hand;
	pthread_t shower;
	int shower_on;
	VkCommandPool show_pool;
	VkCommandBuffer show_cb;
	VkFence show_fence;
	/* --present-timing: the frame's end to its present's return, microseconds (the frames presented, their
	   sum, the most), and the frames a direct window skipped (no image free) */
	int timing;
	uint64_t t_end, t_n, t_sum, t_max, skipped;
	/* the frame's table (docs/hostisa.md), one copied window: SCHED, the frame's end shows SHOW on the machine's
	   thread (show_try: acquire with timeout 0 and window 0's fence ACQUIRED polled, an image not free yet retried
	   at the deadline wait's wakes); PENDING, SHOW holds a frame not shown yet; ACQ_PENDING, an image acquired
	   whose fence is not signalled yet (ACQ_INDEX) */
	int sched, pending, acq_pending, show_cb_busy;
	uint64_t present_ns, presents;    /* show_try's time and count (--frame-stats) */
	uint32_t acq_index;
	/* VK_KHR_present_wait: each present's id (PID), and the stamp thread that waits for each and reads the clock:
	   (seq, ns) pairs in STAMPS, drained into the frame's grid at the machine's wakes */
	int present_wait, stamper_on, stamp_stop;
	PFN_vkWaitForPresentKHR wait_present;
	uint64_t pid, pid_waited, pid_seq[64];
	pthread_t stamper;
	pthread_mutex_t stamp_lock;
	pthread_cond_t stamp_cond;
	uint64_t stamps[64][2];
	uint32_t nstamps;
	/* headless: the shown image and its read-back copy */
	struct target out;
	VkBuffer read_buf;
	VkDeviceMemory read_mem;
	uint8_t *read_ptr;
	/* render targets, the upload buffer, the empty pipeline layout */
	struct target img[MAX_IMAGES];
	uint32_t nimg;
	uint32_t img_gen[MAX_IMAGES];   /* how often free_slot gave each number (host_vkp_image_gen) */
	/* images freed while a frame is recording or in flight: destroyed once that slot's fence completes */
	struct target retire[FRAMES_IN_FLIGHT][MAX_IMAGES];
	uint32_t nretire[FRAMES_IN_FLIGHT];
	/* image views and samplers freed while a frame is recording or in flight */
	VkImageView *retire_views[FRAMES_IN_FLIGHT];
	uint32_t nretire_views[FRAMES_IN_FLIGHT], cap_retire_views[FRAMES_IN_FLIGHT];
	VkSampler *retire_samplers[FRAMES_IN_FLIGHT];
	uint32_t nretire_samplers[FRAMES_IN_FLIGHT], cap_retire_samplers[FRAMES_IN_FLIGHT];
	/* textures: the write-back buffer, the texture set layout */
	VkBuffer wb_buf;
	VkDeviceMemory wb_mem;
	uint8_t *wb_ptr;
	/* host_vkp_hash_later: the pixels copied into each slot's hash area (0 none), the hashes made, oldest first */
	uint32_t hash_px[FRAMES_IN_FLIGHT];
	uint64_t hashes[HASH_RING];
	uint32_t hash_head, hash_n;
	VkDescriptorSetLayout tex_layout;
	int push_descriptor, custom_border, local_read, depth_clip, color_write, fma;
	int provoking_vertex, list_restart, patch_list_restart;
	int tex_bc, tex_astc_ldr, tex_etc2; /* compressed texture features enabled on P.dev */
	int int64;                        /* shaderInt64 on: 64-bit integers in the rasterizers' shaders */
	int float64;                      /* shaderFloat64 on: 64-bit floats in them (the GS's HLE depth) */
	/* without VK_KHR_push_descriptor: each draw's textures are a set of
	   tex_pool[slot], which frame_begin empties once that slot's fence completes */
	VkDescriptorPool tex_pool[FRAMES_IN_FLIGHT];
	/* what the device takes (host_vk_on): the keys turned off, the extensions it was made with */
	uint32_t off[64], noff, ext_on[32], next_on;
	uint32_t no_format;     /* render targets asked for with format 0 */
	VkBuffer up_buf[UPLOAD_CHUNKS];
	VkDeviceMemory up_mem[UPLOAD_CHUNKS];
	uint8_t *up_ptr[UPLOAD_CHUNKS];
	uint32_t up_chunk, up_n;          /* the chunk's bytes (a power of two), the allocations */
	uint32_t up_want_local;           /* host_vkp_open's mode 16: the description never reads it back */
	uint32_t up_local;                /* 1: it is DEVICE_LOCAL memory the host writes (never reads) */
	uint32_t up_cached;               /* 1: the upload memory type has VK_MEMORY_PROPERTY_HOST_CACHED_BIT */
	/* CPU-cached scratch for texture staging when up_cached == 0 (avoids scattered WC writes & HIC WC reads) */
	uint8_t *tex_cpu_buf;
	uint32_t tex_cpu_cap;
	uint32_t tex_cpu_base;
	uint32_t tex_cpu_len;
	VkPipelineLayout layout;
	PFN_vkCmdBindVertexBuffers2 cmd_bind_vb2;
	/* translated programs: set 1 = the constant banks (dynamic offsets into
	   the upload buffer); set 0 is empty without push descriptors */
	VkDescriptorSetLayout prog_layout;
	VkDescriptorPool dpool;
	VkDescriptorSet prog_set[UPLOAD_CHUNKS];
	/* the rasterizers' memory (host_vkp_raster_*): an R16_UINT storage image, the compute
	   pipelines' layout and set (0 the memory, 1 the parameters, 2 the output picture) */
	struct target raster;
	uint32_t raster_out;              /* the output picture: an image number, 0 none */
	VkDescriptorSetLayout raster_set_layout;
	VkPipelineLayout raster_layout;
	VkDescriptorPool raster_pool;
	VkDescriptorSet raster_set[UPLOAD_CHUNKS];
	VkDescriptorSet raster_recs_set[UPLOAD_CHUNKS];
	VkBuffer recs_buf;
	VkDeviceMemory recs_mem;
	uint8_t *recs_ptr;
	uint32_t recs_size;
	uint32_t recs_kind;
	uint32_t raster_data_range;        /* binding 3's bytes from a chunk's start: the chunk (make_upload
	                                      keeps a chunk within maxStorageBufferRange), less only when
	                                      that range is under UPLOAD_SIZE / UPLOAD_CHUNKS */
	VkPipeline raster_pipes[RASTER_PIPES]; /* the compute pipelines made, destroyed at close */
	uint32_t nraster_pipes;
	/* GCN compute programs (host_vkp_compute_*): set 0 = the textures and storage images, a set of
	   comp_pool[slot] per dispatch (frame_begin empties it); set 1 = prog_layout */
	VkDescriptorSetLayout comp_set_layout;
	VkPipelineLayout comp_layout;
	VkDescriptorPool comp_pool[FRAMES_IN_FLIGHT];
	uint32_t comp_sets[FRAMES_IN_FLIGHT];
	/* occlusion queries (ZPASS_PIXEL_CNT / SAMPLES_PASSED) */
	int occ_precise;
	VkQueryPool qpool[FRAMES_IN_FLIGHT];
	uint32_t q_used[FRAMES_IN_FLIGHT];
	uint32_t q_base[FRAMES_IN_FLIGHT];
	uint32_t q_dirty[FRAMES_IN_FLIGHT];
	uint64_t q_slot_gen[FRAMES_IN_FLIGHT];
	uint64_t q_gen;
	uint64_t q_accum;
	uint32_t q_active;
} P;

static void fail(const char *what, VkResult r)
{
	fprintf(stderr, "present: %s failed (%d)\n", what, (int)r);
}

static int32_t memory_type(uint32_t bits, VkMemoryPropertyFlags want)
{
	VkPhysicalDeviceMemoryProperties mp;
	uint32_t i;
	vkGetPhysicalDeviceMemoryProperties(P.pd, &mp);
	for (i = 0; i < mp.memoryTypeCount; i++)
		if ((bits & (1u << i)) && (mp.memoryTypes[i].propertyFlags & want) == want)
			return (int32_t)i;
	return -1;
}

static int alloc_bind(VkMemoryRequirements *req, VkMemoryPropertyFlags want, VkDeviceMemory *mem)
{
	VkMemoryAllocateInfo ai;
	int32_t t = memory_type(req->memoryTypeBits, want);
	VkResult r;
	if (t < 0)
		return -1;
	memset(&ai, 0, sizeof ai);
	ai.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
	ai.allocationSize = req->size;
	ai.memoryTypeIndex = (uint32_t)t;
	r = vkAllocateMemory(P.dev, &ai, NULL, mem);
	if (r != VK_SUCCESS) {
		fail("vkAllocateMemory", r);
		return -1;
	}
	return 0;
}

/* a host-visible buffer of SIZE mapped at *PTR in memory of properties LOCAL (0: the host's, as make_buffer
   picks it), or -1 */
static int make_buffer_in(VkDeviceSize size, VkBufferUsageFlags usage, VkMemoryPropertyFlags local, VkBuffer *buf,
	VkDeviceMemory *mem, uint8_t **ptr);

static int make_buffer(VkDeviceSize size, VkBufferUsageFlags usage, VkBuffer *buf, VkDeviceMemory *mem,
	uint8_t **ptr)
{
	return make_buffer_in(size, usage, 0, buf, mem, ptr);
}

static int make_buffer_in(VkDeviceSize size, VkBufferUsageFlags usage, VkMemoryPropertyFlags local, VkBuffer *buf,
	VkDeviceMemory *mem, uint8_t **ptr)
{
	VkBufferCreateInfo bi;
	VkMemoryRequirements req;
	void *p;
	memset(&bi, 0, sizeof bi);
	bi.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO;
	bi.size = size;
	bi.usage = usage;
	if (vkCreateBuffer(P.dev, &bi, NULL, buf) != VK_SUCCESS)
		return -1;
	vkGetBufferMemoryRequirements(P.dev, *buf, &req);
	if (local) {
		if (alloc_bind(&req, local, mem)) {
			vkDestroyBuffer(P.dev, *buf, NULL);
			*buf = VK_NULL_HANDLE;
			return -1;
		}
	} else
	/* what the host reads back is best cached (uncached reads are slow) */
	if (!((usage & VK_BUFFER_USAGE_TRANSFER_DST_BIT) &&
		    alloc_bind(&req, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT |
			    VK_MEMORY_PROPERTY_HOST_CACHED_BIT, mem) == 0) &&
	    alloc_bind(&req, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT, mem)) {
		vkDestroyBuffer(P.dev, *buf, NULL);
		*buf = VK_NULL_HANDLE;
		return -1;
	}
	vkBindBufferMemory(P.dev, *buf, *mem, 0);
	if (vkMapMemory(P.dev, *mem, 0, size, 0, &p) != VK_SUCCESS) {
		vkDestroyBuffer(P.dev, *buf, NULL);
		vkFreeMemory(P.dev, *mem, NULL);
		*buf = VK_NULL_HANDLE;
		*mem = VK_NULL_HANDLE;
		return -1;
	}
	*ptr = p;
	return 0;
}

/* the upload space at OFFSET for BYTES: its host address, NULL unless the range is in one chunk */
static uint8_t *up_at(uint32_t offset, uint32_t bytes)
{
	uint32_t k, local;
	if (P.tex_cpu_len && offset >= P.tex_cpu_base &&
	    (uint64_t)(offset - P.tex_cpu_base) + bytes <= P.tex_cpu_len)
		return P.tex_cpu_buf + (offset - P.tex_cpu_base);
	if (P.up_n == 0)
		return NULL;
	k = offset / P.up_chunk;
	local = offset % P.up_chunk;
	if (k >= P.up_n || (uint64_t)local + bytes > P.up_chunk)
		return NULL;
	return P.up_ptr[k] + local;
}

/* the chunk OFFSET falls in */
static uint32_t up_index(uint32_t offset)
{
	uint32_t k = P.up_chunk ? offset / P.up_chunk : 0;
	return k < P.up_n ? k : 0;
}

/* the upload space's allocations: UPLOAD_SIZE in one, or in chunks of half as much at each refusal */
static int make_upload(void)
{
	VkPhysicalDeviceMaintenance3Properties m3;
	VkPhysicalDeviceProperties2 pp;
	VkPhysicalDeviceMemoryProperties mp;
	VkBufferCreateInfo bi;
	VkMemoryRequirements req;
	VkBuffer probe;
	uint32_t chunk = UPLOAD_SIZE, k;
	int32_t t, host_t = -1, local_t = -1;
	const char *why = NULL, *local_why = NULL;
	const VkMemoryPropertyFlags bar = VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT | VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
		VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
	VkMemoryPropertyFlags local = 0;
	VkBufferUsageFlags usage = VK_BUFFER_USAGE_VERTEX_BUFFER_BIT | VK_BUFFER_USAGE_INDEX_BUFFER_BIT |
		VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT | VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
	memset(&m3, 0, sizeof m3);
	m3.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_3_PROPERTIES;
	memset(&pp, 0, sizeof pp);
	pp.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2;
	pp.pNext = &m3;
	vkGetPhysicalDeviceProperties2(P.pd, &pp);
	if (m3.maxMemoryAllocationSize < chunk) {
		while (chunk > m3.maxMemoryAllocationSize && chunk > UPLOAD_SIZE / UPLOAD_CHUNKS)
			chunk >>= 1;
		why = "the driver's maximum allocation size";
	}
	/* a chunk binding 3 of the raster's set reaches whole (host_vkp_raster_data_range counts from a chunk's
	   start): else the offsets past maxStorageBufferRange are refused, and each frame of the second slot is
	   flushed at its first slice (lavapipe: 128 MiB of a 256 MiB chunk), so a frame's use of the space and the
	   frames submitted depend on the device */
	if (pp.properties.limits.maxStorageBufferRange < chunk) {
		while (chunk > pp.properties.limits.maxStorageBufferRange && chunk > UPLOAD_SIZE / UPLOAD_CHUNKS)
			chunk >>= 1;
		why = "the driver's maximum storage buffer range";
	}
	/* --vk-upload-chunk MB: chunks of at most that many megabytes (a power of two; for tests) */
	{
		const char *given = CTIL_N(setting)("VK_UPLOAD_CHUNK");
		if (given) {
			char *end;
			unsigned long mb = strtoul(given, &end, 10);
			if (end == given || *end || mb == 0)
				fprintf(stderr, "present: %s %s is not a number of megabytes from 1: the chunks stay %llu MB\n",
					CTIL_N(setting_said)("VK_UPLOAD_CHUNK"), given, (unsigned long long)(chunk >> 20));
			else {
				while (chunk > UPLOAD_SIZE / UPLOAD_CHUNKS && (chunk >> 20) > mb)
					chunk >>= 1;
				if (chunk < UPLOAD_SIZE)
					why = CTIL_N(setting_said)("VK_UPLOAD_CHUNK");
			}
		}
	}
	memset(&bi, 0, sizeof bi);
	bi.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO;
	bi.size = chunk;
	bi.usage = usage;
	vkGetPhysicalDeviceMemoryProperties(P.pd, &mp);
	const char *up_host = CTIL_N(setting)("VK_UPLOAD_HOST");
	int up_host_off = up_host && strcmp(up_host, "0") != 0;
	/* device memory the host writes (mode 16): a DEVICE_LOCAL | HOST_VISIBLE | HOST_COHERENT type on a heap of
	   16 x UPLOAD_SIZE or more, so the buffer is at most a sixteenth of it (a 256 MB BAR without resizable BAR
	   is not taken) */
	if (P.up_want_local && vkCreateBuffer(P.dev, &bi, NULL, &probe) == VK_SUCCESS) {
		vkGetBufferMemoryRequirements(P.dev, probe, &req);
		vkDestroyBuffer(P.dev, probe, NULL);
		host_t = memory_type(req.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
		t = memory_type(req.memoryTypeBits, bar);
		if (up_host_off)
			local_why = CTIL_N(setting_said)("VK_UPLOAD_HOST");
		else if (t < 0)
			local_why = "no DEVICE_LOCAL | HOST_VISIBLE | HOST_COHERENT memory type";
		else if (mp.memoryHeaps[mp.memoryTypes[t].heapIndex].size < 16ull * UPLOAD_SIZE)
			local_why = "the device memory the host sees is less than 4 GB (no resizable BAR)";
		else
			local = bar, local_t = t;
	}
	/* the heap the upload memory comes from: one allocation at most a sixteenth of it */
	if (!local && chunk == UPLOAD_SIZE && vkCreateBuffer(P.dev, &bi, NULL, &probe) == VK_SUCCESS) {
		vkGetBufferMemoryRequirements(P.dev, probe, &req);
		vkDestroyBuffer(P.dev, probe, NULL);
		t = memory_type(req.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
		if (t >= 0 && mp.memoryHeaps[mp.memoryTypes[t].heapIndex].size < 16ull * UPLOAD_SIZE) {
			chunk >>= 1;
			why = "a heap of less than 4 GB";
		}
	}
	for (;;) {
		P.up_chunk = chunk;
		VKP_STATE_SYNC();
		P.up_n = UPLOAD_SIZE / chunk;
		for (k = 0; k < P.up_n; k++)
			if (make_buffer_in(chunk, usage, local, &P.up_buf[k], &P.up_mem[k], &P.up_ptr[k]))
				break;
		if (k == P.up_n)
			break;
		while (k > 0) {
			k--;
			vkDestroyBuffer(P.dev, P.up_buf[k], NULL);
			vkFreeMemory(P.dev, P.up_mem[k], NULL);
		}
		P.up_n = 0;
		/* device memory refused: host memory, the chunk as it was */
		if (local) {
			local = 0;
			local_why = "its allocation was refused";
			continue;
		}
		if (chunk <= UPLOAD_SIZE / UPLOAD_CHUNKS)
			return -1;
		chunk >>= 1;
		why = "an allocation refused";
	}
	if (P.up_n > 1)
		fprintf(stderr, "present: the upload buffer is %u allocations of %u MB (%s)\n", (unsigned)P.up_n,
			(unsigned)(chunk >> 20), why ? why : "?");
	P.up_local = local != 0;
	{
		VkMemoryRequirements ureq;
		int32_t ut, bt;
		vkGetBufferMemoryRequirements(P.dev, P.up_buf[0], &ureq);
		ut = memory_type(ureq.memoryTypeBits,
			local ? local : (VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT));
		P.up_cached = (ut >= 0 && (mp.memoryTypes[ut].propertyFlags & VK_MEMORY_PROPERTY_HOST_CACHED_BIT)) ? 1u : 0u;
		VKP_STATE_SYNC();
		bt = memory_type(ureq.memoryTypeBits, bar);
		P.vram_visible = (bt >= 0 && !up_host_off &&
			mp.memoryHeaps[mp.memoryTypes[bt].heapIndex].size >= 16ull * UPLOAD_SIZE) ? 1u : 0u;
	}
	if (P.up_want_local) {
		if (P.up_local)
			fprintf(stderr, "present: the upload buffer is in device memory the host writes (memory type %d, heap of "
				"%llu MB)\n", (int)local_t,
				(unsigned long long)(mp.memoryHeaps[mp.memoryTypes[local_t].heapIndex].size >> 20));
		else
			fprintf(stderr, "present: the upload buffer is in host memory (memory type %d): %s\n", (int)host_t,
				local_why ? local_why : "?");
	}
	return 0;
}

static int is_depth(uint32_t format)
{
	return format == VK_FORMAT_D16_UNORM || format == VK_FORMAT_D24_UNORM_S8_UINT ||
		format == VK_FORMAT_D32_SFLOAT || format == VK_FORMAT_D32_SFLOAT_S8_UINT ||
		format == VK_FORMAT_X8_D24_UNORM_PACK32;
}

static int has_stencil(uint32_t format)
{
	return format == VK_FORMAT_D24_UNORM_S8_UINT || format == VK_FORMAT_D32_SFLOAT_S8_UINT;
}

static VkImageAspectFlags aspects(uint32_t format)
{
	if (!is_depth(format))
		return VK_IMAGE_ASPECT_COLOR_BIT;
	return VK_IMAGE_ASPECT_DEPTH_BIT | (has_stencil(format) ? VK_IMAGE_ASPECT_STENCIL_BIT : 0);
}

static void layout_sync_src(VkImageLayout layout, uint32_t format,
	VkPipelineStageFlags *stage, VkAccessFlags *access)
{
	switch (layout) {
	case VK_IMAGE_LAYOUT_UNDEFINED:
		*stage = VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT;
		*access = 0;
		break;
	case VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL:
		*stage = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
		*access = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
		break;
	case VK_IMAGE_LAYOUT_DEPTH_ATTACHMENT_OPTIMAL:
	case VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL:
		*stage = VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT;
		*access = VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
		break;
	case VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL:
		*stage = VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT
			| VK_PIPELINE_STAGE_VERTEX_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT
			| VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT;
		*access = 0;
		break;
	case VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL:
		*stage = VK_PIPELINE_STAGE_VERTEX_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT
			| VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT;
		*access = 0;
		break;
	case VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL:
		*stage = VK_PIPELINE_STAGE_TRANSFER_BIT;
		*access = 0;
		break;
	case VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL:
		*stage = VK_PIPELINE_STAGE_TRANSFER_BIT;
		*access = VK_ACCESS_TRANSFER_WRITE_BIT;
		break;
	case VK_IMAGE_LAYOUT_PRESENT_SRC_KHR:
		*stage = VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT;
		*access = 0;
		break;
	case VK_IMAGE_LAYOUT_GENERAL:
		/* GENERAL is shared by compute storage, transfer, sampled reads, and local-read attachments */
		*stage = VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT
			| VK_PIPELINE_STAGE_VERTEX_SHADER_BIT | VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT
			| VK_PIPELINE_STAGE_TRANSFER_BIT;
		*access = VK_ACCESS_SHADER_WRITE_BIT | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT
			| VK_ACCESS_TRANSFER_WRITE_BIT;
		if (is_depth(format)) {
			*stage |= VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT;
			*access |= VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
		}
		break;
	default:
		*stage = VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
		*access = VK_ACCESS_MEMORY_WRITE_BIT;
		break;
	}
}

static void layout_sync_dst(VkImageLayout layout, uint32_t format,
	VkPipelineStageFlags *stage, VkAccessFlags *access)
{
	switch (layout) {
	case VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL:
		*stage = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
		*access = VK_ACCESS_COLOR_ATTACHMENT_READ_BIT | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
		break;
	case VK_IMAGE_LAYOUT_DEPTH_ATTACHMENT_OPTIMAL:
	case VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL:
		*stage = VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT;
		*access = VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT | VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
		break;
	case VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL:
		*stage = VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT
			| VK_PIPELINE_STAGE_VERTEX_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT
			| VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT;
		*access = VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT | VK_ACCESS_SHADER_READ_BIT;
		break;
	case VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL:
		*stage = VK_PIPELINE_STAGE_VERTEX_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT
			| VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT;
		*access = VK_ACCESS_SHADER_READ_BIT;
		break;
	case VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL:
		*stage = VK_PIPELINE_STAGE_TRANSFER_BIT;
		*access = VK_ACCESS_TRANSFER_READ_BIT;
		break;
	case VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL:
		*stage = VK_PIPELINE_STAGE_TRANSFER_BIT;
		*access = VK_ACCESS_TRANSFER_WRITE_BIT;
		break;
	case VK_IMAGE_LAYOUT_PRESENT_SRC_KHR:
		*stage = VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT;
		*access = 0;
		break;
	case VK_IMAGE_LAYOUT_GENERAL:
		*stage = VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT
			| VK_PIPELINE_STAGE_VERTEX_SHADER_BIT | VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT
			| VK_PIPELINE_STAGE_TRANSFER_BIT;
		*access = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT
			| VK_ACCESS_INPUT_ATTACHMENT_READ_BIT
			| VK_ACCESS_COLOR_ATTACHMENT_READ_BIT | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT
			| VK_ACCESS_TRANSFER_READ_BIT | VK_ACCESS_TRANSFER_WRITE_BIT;
		if (is_depth(format)) {
			*stage |= VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT;
			*access |= VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT
				| VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
		}
		break;
	default:
		*stage = VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
		*access = VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT;
		break;
	}
}

static void flush_img_barriers(VkCommandBuffer cb)
{
	if (P.pending_img_barrier_n == 0u)
		return;
	if (cb && cb != P.pending_barrier_cb)
		return;
	vkCmdPipelineBarrier(P.pending_barrier_cb, P.pending_barrier_src_stage,
		P.pending_barrier_dst_stage, 0, 0, NULL, 0, NULL,
		P.pending_img_barrier_n, P.pending_img_barriers);
	P.pending_img_barrier_n = 0u;
	P.pending_barrier_cb = VK_NULL_HANDLE;
	P.pending_barrier_src_stage = 0;
	P.pending_barrier_dst_stage = 0;
}

static void barrier(VkCommandBuffer cb, VkImage image, uint32_t format, VkImageLayout from, VkImageLayout to)
{
	VkImageMemoryBarrier b;
	VkPipelineStageFlags src_stage, dst_stage;
	uint32_t i;
	if (from == to)
		return;
	memset(&b, 0, sizeof b);
	b.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER;
	layout_sync_src(from, format, &src_stage, &b.srcAccessMask);
	layout_sync_dst(to, format, &dst_stage, &b.dstAccessMask);
	b.oldLayout = from;
	b.newLayout = to;
	b.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
	b.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
	b.image = image;
	b.subresourceRange.aspectMask = aspects(format);
	b.subresourceRange.levelCount = VK_REMAINING_MIP_LEVELS;
	b.subresourceRange.layerCount = VK_REMAINING_ARRAY_LAYERS;
	/* Only batch on the main recording command buffer to avoid racing with show_thread. */
	if (P.recording && cb == P.cb[P.slot]) {
		if (P.pending_img_barrier_n > 0u) {
			int need_flush = (cb != P.pending_barrier_cb ||
				P.pending_img_barrier_n >= VKP_BARRIER_BATCH_MAX ||
				src_stage != P.pending_barrier_src_stage ||
				dst_stage != P.pending_barrier_dst_stage);
			if (!need_flush) {
				for (i = 0; i < P.pending_img_barrier_n; i++) {
					if (P.pending_img_barriers[i].image == image) {
						need_flush = 1;
						break;
					}
				}
			}
			if (need_flush)
				flush_img_barriers(VK_NULL_HANDLE);
		}
		if (P.pending_img_barrier_n == 0u) {
			P.pending_barrier_cb = cb;
			P.pending_barrier_src_stage = src_stage;
			P.pending_barrier_dst_stage = dst_stage;
		}
		P.pending_img_barriers[P.pending_img_barrier_n++] = b;
		return;
	}
	vkCmdPipelineBarrier(cb, src_stage, dst_stage, 0, 0, NULL, 0, NULL, 1, &b);
}

#ifdef PRESENT_WINDOW
/* direct present: the acquire semaphore wait is at TRANSFER_BIT, so chain UNDEFINED -> TRANSFER_DST on TRANSFER_BIT */
static void barrier_swapchain_acquire(VkCommandBuffer cb, VkImage image, uint32_t format)
{
	VkImageMemoryBarrier b;
	memset(&b, 0, sizeof b);
	b.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER;
	b.srcAccessMask = 0;
	b.dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
	b.oldLayout = VK_IMAGE_LAYOUT_UNDEFINED;
	b.newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
	b.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
	b.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
	b.image = image;
	b.subresourceRange.aspectMask = aspects(format);
	b.subresourceRange.levelCount = VK_REMAINING_MIP_LEVELS;
	b.subresourceRange.layerCount = VK_REMAINING_ARRAY_LAYERS;
	vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, NULL, 0, NULL,
		1, &b);
}
#endif

static int make_layered_image(struct target *t, uint32_t width, uint32_t height, uint32_t format,
	uint32_t layers, VkImageUsageFlags usage)
{
	VkImageCreateInfo ii;
	VkImageViewCreateInfo vi;
	VkMemoryRequirements req;
	VkResult r;
	if (layers == 0)
		layers = 1;
	memset(t, 0, sizeof *t);
	memset(&ii, 0, sizeof ii);
	ii.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO;
	ii.flags = is_depth(format) ? 0 : VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT;
	ii.imageType = VK_IMAGE_TYPE_2D;
	ii.format = (VkFormat)format;
	ii.extent.width = width;
	ii.extent.height = height;
	ii.extent.depth = 1;
	ii.mipLevels = 1;
	ii.arrayLayers = layers;
	ii.samples = VK_SAMPLE_COUNT_1_BIT;
	ii.tiling = VK_IMAGE_TILING_OPTIMAL;
	ii.usage = usage;
	ii.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
	r = vkCreateImage(P.dev, &ii, NULL, &t->image);
	if (r != VK_SUCCESS) {
		fail("vkCreateImage", r);
		return -1;
	}
	vkGetImageMemoryRequirements(P.dev, t->image, &req);
	if (alloc_bind(&req, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, &t->mem)) {
		vkDestroyImage(P.dev, t->image, NULL);
		t->image = VK_NULL_HANDLE;
		return -1;
	}
	vkBindImageMemory(P.dev, t->image, t->mem, 0);
	t->width = width;
	t->height = height;
	t->format = format;
	t->depth = (uint32_t)is_depth(format);
	t->layout = VK_IMAGE_LAYOUT_UNDEFINED;
	t->layers = layers;
	if (!(usage & (VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT)))
		return 0;       /* a transfer image: no view */
	memset(&vi, 0, sizeof vi);
	vi.sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO;
	vi.image = t->image;
	vi.viewType = layers > 1 ? VK_IMAGE_VIEW_TYPE_2D_ARRAY : VK_IMAGE_VIEW_TYPE_2D;
	vi.format = (VkFormat)format;
	vi.subresourceRange.aspectMask = aspects(format);
	vi.subresourceRange.levelCount = 1;
	vi.subresourceRange.layerCount = layers;
	r = vkCreateImageView(P.dev, &vi, NULL, &t->view);
	if (r != VK_SUCCESS) {
		fail("vkCreateImageView", r);
		return -1;
	}
	return 0;
}

static int make_image(struct target *t, uint32_t width, uint32_t height, uint32_t format, VkImageUsageFlags usage)
{
	return make_layered_image(t, width, height, format, 1, usage);
}

static void destroy_image(struct target *t)
{
	if (t->layer_views) {
		uint32_t i;
		for (i = 0; i < t->layers; i++)
			if (t->layer_views[i])
				vkDestroyImageView(P.dev, t->layer_views[i], NULL);
		free(t->layer_views);
	}
	if (t->view)
		vkDestroyImageView(P.dev, t->view, NULL);
	if (t->image)
		vkDestroyImage(P.dev, t->image, NULL);
	if (t->mem)
		vkFreeMemory(P.dev, t->mem, NULL);
	memset(t, 0, sizeof *t);
}

static void drain_retire(uint32_t s)
{
	uint32_t i;
	for (i = 0; i < P.nretire[s]; i++)
		destroy_image(&P.retire[s][i]);
	P.nretire[s] = 0;
	for (i = 0; i < P.nretire_views[s]; i++)
		if (P.retire_views[s][i])
			vkDestroyImageView(P.dev, P.retire_views[s][i], NULL);
	P.nretire_views[s] = 0;
	for (i = 0; i < P.nretire_samplers[s]; i++)
		if (P.retire_samplers[s][i])
			vkDestroySampler(P.dev, P.retire_samplers[s][i], NULL);
	P.nretire_samplers[s] = 0;
}

static uint32_t active_retire_slot(void)
{
	if (P.recording)
		return P.slot;
	if (P.submitted[P.last_submit_slot])
		return P.last_submit_slot;
	if (P.in_flight > 1u && P.submitted[P.last_submit_slot ^ 1u])
		return P.last_submit_slot ^ 1u;
	return P.slot;
}

static void retire_or_destroy_image_view(VkDevice dev, VkImageView v, const VkAllocationCallbacks *alloc)
{
	uint32_t s;
	if (!v)
		return;
	if (!P.open || dev != P.dev || alloc || (!P.recording && !P.submitted[0] && !P.submitted[1])) {
		vkDestroyImageView(dev, v, alloc);
		return;
	}
	s = active_retire_slot();
	if (P.nretire_views[s] == P.cap_retire_views[s]) {
		uint32_t ncap = P.cap_retire_views[s] ? P.cap_retire_views[s] * 2u : 64u;
		VkImageView *np = (VkImageView *)realloc(P.retire_views[s], (size_t)ncap * sizeof *np);
		if (!np) {
			device_wait_idle();
			drain_retire(0);
			drain_retire(1);
			vkDestroyImageView(dev, v, alloc);
			return;
		}
		P.retire_views[s] = np;
		P.cap_retire_views[s] = ncap;
	}
	P.retire_views[s][P.nretire_views[s]++] = v;
}

static void retire_or_destroy_sampler(VkDevice dev, VkSampler smp, const VkAllocationCallbacks *alloc)
{
	uint32_t s;
	if (!smp)
		return;
	if (!P.open || dev != P.dev || alloc || (!P.recording && !P.submitted[0] && !P.submitted[1])) {
		vkDestroySampler(dev, smp, alloc);
		return;
	}
	s = active_retire_slot();
	if (P.nretire_samplers[s] == P.cap_retire_samplers[s]) {
		uint32_t ncap = P.cap_retire_samplers[s] ? P.cap_retire_samplers[s] * 2u : 64u;
		VkSampler *np = (VkSampler *)realloc(P.retire_samplers[s], (size_t)ncap * sizeof *np);
		if (!np) {
			device_wait_idle();
			drain_retire(0);
			drain_retire(1);
			vkDestroySampler(dev, smp, alloc);
			return;
		}
		P.retire_samplers[s] = np;
		P.cap_retire_samplers[s] = ncap;
	}
	P.retire_samplers[s][P.nretire_samplers[s]++] = smp;
}

static uint64_t hash_rgb(const uint8_t *p, uint32_t pixels);

/* a hash made (host_vkp_hash_later), after those before it; a full ring forgets its oldest */
static void hash_push(uint64_t h)
{
	if (P.hash_n == HASH_RING) {
		P.hash_head = (P.hash_head + 1) % HASH_RING;
		P.hash_n--;
	}
	P.hashes[(P.hash_head + P.hash_n) % HASH_RING] = h;
	P.hash_n++;
	VKP_STATE_SYNC();
}

/* slot S's fence was waited for: what its frame freed, occlusion query results, and the hash of the picture it copied */
static void slot_done(uint32_t s)
{
	drain_retire(s);
	if (P.qpool[s] && P.q_used[s] > 0) {
		if (P.q_slot_gen[s] == P.q_gen && P.q_base[s] < P.q_used[s]) {
			uint32_t n = P.q_used[s] - P.q_base[s];
			uint64_t vals[QUERY_POOL_CAP];
			if (vkGetQueryPoolResults(P.dev, P.qpool[s], P.q_base[s], n,
						  (size_t)n * sizeof(uint64_t), vals, sizeof(uint64_t),
						  VK_QUERY_RESULT_64_BIT | VK_QUERY_RESULT_WAIT_BIT) == VK_SUCCESS) {
				uint32_t k;
				for (k = 0; k < n; k++)
					P.q_accum += vals[k];
				VKP_STATE_SYNC();
			}
		}
		P.q_used[s] = 0;
		P.q_base[s] = 0;
		P.q_dirty[s] = 1;
	}
	if (P.hash_px[s]) {
		hash_push(hash_rgb(P.wb_ptr + HASH_AREA(s), P.hash_px[s]));
		P.hash_px[s] = 0;
	}
}

/* run one command buffer to completion (set-up work outside frames) */
static VkCommandBuffer one_shot_begin(void)
{
	VkCommandBufferAllocateInfo ai;
	VkCommandBufferBeginInfo bi;
	VkCommandBuffer cb;
	memset(&ai, 0, sizeof ai);
	ai.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO;
	ai.commandPool = P.pool;
	ai.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
	ai.commandBufferCount = 1;
	if (vkAllocateCommandBuffers(P.dev, &ai, &cb) != VK_SUCCESS)
		return VK_NULL_HANDLE;
	memset(&bi, 0, sizeof bi);
	bi.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
	bi.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
	vkBeginCommandBuffer(cb, &bi);
	return cb;
}

static void one_shot_end(VkCommandBuffer cb)
{
	VkSubmitInfo si;
	VkResult r;
	vkEndCommandBuffer(cb);
	memset(&si, 0, sizeof si);
	si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
	si.commandBufferCount = 1;
	si.pCommandBuffers = &cb;
	pthread_mutex_lock(&queue_lock);
	r = vkQueueSubmit(P.queue, 1, &si, P.one_shot_fence);
	pthread_mutex_unlock(&queue_lock);
	if (r == VK_SUCCESS) {
		vkWaitForFences(P.dev, 1, &P.one_shot_fence, VK_TRUE, UINT64_MAX);
		vkResetFences(P.dev, 1, &P.one_shot_fence);
	} else {
		fail("vkQueueSubmit (one_shot)", r);
	}
	vkFreeCommandBuffers(P.dev, P.pool, 1, &cb);
}

static VkResult queue_submit(const VkSubmitInfo *si, VkFence fence)
{
	VkResult r;
	pthread_mutex_lock(&queue_lock);
	r = vkQueueSubmit(P.queue, 1, si, fence);
	pthread_mutex_unlock(&queue_lock);
	return r;
}

static void device_wait_idle(void)
{
	pthread_mutex_lock(&queue_lock);
	vkDeviceWaitIdle(P.dev);
	pthread_mutex_unlock(&queue_lock);
}

static VkImageLayout attachment_layout(uint32_t format)
{
	if (!is_depth(format))
		return VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
	return has_stencil(format) ? VK_IMAGE_LAYOUT_DEPTH_STENCIL_ATTACHMENT_OPTIMAL
				   : VK_IMAGE_LAYOUT_DEPTH_ATTACHMENT_OPTIMAL;
}

/* the device can make storage images of FORMAT (optimal tiling) */
static int storage_ok(uint32_t format)
{
	VkFormatProperties fp;
	if (is_depth(format))
		return 0;
	vkGetPhysicalDeviceFormatProperties(P.pd, (VkFormat)format, &fp);
	return (fp.optimalTilingFeatures & VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT) != 0;
}

/* ---- the instance and the device -------------------------------------------------------- */

static int has_extension(VkExtensionProperties *ext, uint32_t n, const char *name)
{
	uint32_t i;
	for (i = 0; i < n; i++)
		if (!strcmp(ext[i].extensionName, name))
			return 1;
	return 0;
}

/* NAMES (NULL last) that the device has, on one stderr line ending in WHY (none: nothing said) */
static void say_had(VkExtensionProperties *ext, uint32_t n, const char *const *names, const char *why)
{
	unsigned i, c = 0;
	for (i = 0; names[i]; i++)
		if (has_extension(ext, n, names[i]))
			fprintf(stderr, c++ ? ", %s" : "present: warning: the device has %s", names[i]);
	if (c)
		fprintf(stderr, ", %s\n", why);
}

/* the extensions compiled out of this build (vkexts.h, cmake/vkexts.cmake) that the device has, said once: the
   build's Vulkan headers are older than the device (or XSPE_VK_EXT_OFF took them out), and the presenter goes
   without them, as on a device that has not them */
static void say_compiled_out(VkExtensionProperties *ext, uint32_t n)
{
	static const char *const lack[] = { XSPE_VK_HEADERS_LACK NULL };
	static const char *const off[] = { XSPE_VK_EXT_TAKEN_OFF NULL };
	static int said;
	char why[256];
	if (said)
		return;
	said = 1;
	snprintf(why, sizeof why, "which this build's Vulkan headers (VK_HEADER_VERSION %u) lack: the headers are older "
		 "than the device, and the build goes without them; newer Vulkan headers let it use them",
		 (unsigned)VK_HEADER_VERSION);
	say_had(ext, n, lack, why);
	say_had(ext, n, off, "which XSPE_VK_EXT_OFF took out of this build: it goes without them");
}

/* the device the run opens (gpupick.h): --vk-device, else the build's device by identity (<build>/gen/vkgpu.h),
   else the first discrete GPU; said on stderr ("present: Vulkan device ...") */
static int pick_device(void)
{
	VkPhysicalDevice pds[16];
	VkGpuId ids[16];
	VkGpuWant want;
	uint32_t n = 16, i;
	int has_want = vkgpu_build_want(&want), why, env_bad, pick;
	const char *env = CTIL_N(setting)("VK_DEVICE");
	VkPhysicalDeviceProperties pp;
	static const char *const said[] = {"", "chosen by --vk-device", "the build's device",
		"the first discrete GPU: a build with no device", "device 0: no discrete GPU, a build with no device"};
	if (vkEnumeratePhysicalDevices(P.inst, &n, pds) < 0 || n == 0)
		return -1;
	for (i = 0; i < n; i++)
		vkgpu_id_of(pds[i], &ids[i]);
	pick = vkgpu_choose(ids, n, env, has_want ? &want : NULL, &why, &env_bad);
	if (env_bad)
		fprintf(stderr, "present: %s %s is not a device of this system (0 to %u): not used\n",
			CTIL_N(setting_said)("VK_DEVICE"), env, (unsigned)(n - 1));
	if (pick < 0) {
		fprintf(stderr, "present: this build is for the Vulkan device %s (vendor %#x, device %#x, driver %u), "
			"which is none of this system's %u; --vk-device <n> opens another, with facts that "
			"are not its own (docs/run.md, \"The GPU a run opens\")\n", want.name, (unsigned)want.vendor,
			(unsigned)want.device, (unsigned)want.driver, (unsigned)n);
		return -1;
	}
	P.pd = pds[pick];
	vkGetPhysicalDeviceProperties(P.pd, &pp);
	fprintf(stderr, "present: Vulkan device %d of %u, %s (%s)\n", pick, (unsigned)n, pp.deviceName, said[why]);
	return 0;
}

/* the FNV-1a hash of a key's name, as the description's VK-KEY-HASH */
static uint32_t key_hash(const char *k)
{
	uint32_t h = 0x811C9DC5u;
	while (*k)
		h = (h ^ (uint8_t)*k++) * 0x01000193u;
	return h;
}

static int key_off(const char *k)
{
	uint32_t h = key_hash(k), i;
	for (i = 0; i < P.noff; i++)
		if (P.off[i] == h)
			return 1;
	return 0;
}

static void turn_off(const char *k)
{
	if (!key_off(k) && P.noff < 64)
		P.off[P.noff++] = key_hash(k);
}

static const char *ban_system(void)
{
#if defined(__FreeBSD__)
	return "freebsd";
#elif defined(__OpenBSD__)
	return "openbsd";
#elif defined(__NetBSD__)
	return "netbsd";
#elif defined(__ANDROID__)
	return "android";
#elif defined(__linux__)
	return "linux";
#elif defined(_WIN32)
	return "windows";
#elif defined(__APPLE__)
	return "macos";
#else
	return "";
#endif
}

/* the driver table's lines that hold for the device, each said; --vk-off's keys */
static void vk_bans_apply(void)
{
	VkPhysicalDeviceDriverProperties dp;
	VkPhysicalDeviceProperties2 pp;
	struct vk_ban_device d;
	const char *env = CTIL_N(setting)("VK_OFF");
	unsigned i, k;
	memset(&dp, 0, sizeof dp);
	dp.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES;
	memset(&pp, 0, sizeof pp);
	pp.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2;
	pp.pNext = &dp;
	vkGetPhysicalDeviceProperties2(P.pd, &pp);
	d.driver_id = (uint32_t)dp.driverID;
	d.driver_version = pp.properties.driverVersion;
	d.system = ban_system();
#if defined(KIT_VK_BAN_CFG_COUNT) && KIT_VK_BAN_CFG_COUNT > 0
	{
		static const char *const cfg_keys[] = { KIT_VK_BAN_CFG_KEYS };
#if KIT_VK_BAN_APPLIED_COUNT > 0
		static const char *const applied_keys[] = { KIT_VK_BAN_APPLIED_KEYS };
#else
		static const char *const *const applied_keys = NULL;
#endif
		struct vk_ban_build build_info;
		struct vk_ban_runtime rt_info;
		build_info.driver_id = KIT_VK_BAN_BUILD_DRIVER_ID;
		build_info.driver_version = KIT_VK_BAN_BUILD_DRIVER_VERSION;
		build_info.vendor_id = KIT_VK_BAN_BUILD_VENDOR_ID;
		build_info.device_id = KIT_VK_BAN_BUILD_DEVICE_ID;
		build_info.driver_name = KIT_VK_BAN_BUILD_DRIVER_NAME;
		build_info.version_text = KIT_VK_BAN_BUILD_DRIVER_VERSION_TEXT;
		build_info.cfg_keys = cfg_keys;
		build_info.n_cfg = KIT_VK_BAN_CFG_COUNT;
		build_info.applied_keys = applied_keys;
		build_info.n_applied = KIT_VK_BAN_APPLIED_COUNT;
		rt_info.dev = d;
		rt_info.vendor_id = pp.properties.vendorID;
		rt_info.device_id = pp.properties.deviceID;
		rt_info.driver_name = dp.driverName;
		vk_bans_check(&build_info, &rt_info, stderr);
	}
#endif
	P.noff = 0;
	for (i = 0; i < sizeof vk_bans / sizeof vk_bans[0]; i++) {
		const struct vk_ban *b = &vk_bans[i];
		int holds = vk_ban_holds(b, &d), off = b->action[0] == 'o', avoidable = 0;
		if (holds < 0) {
			fprintf(stderr, "present: driver table line for %s does not read (ScarletNX line %u)\n", b->key,
				b->line);
			continue;
		}
		if (!holds)
			continue;
		for (k = 0; k < sizeof vk_ban_avoidable / sizeof vk_ban_avoidable[0]; k++)
			if (!strcmp(vk_ban_avoidable[k], b->key))
				avoidable = 1;
		if (off)
			turn_off(b->key);
		{
			unsigned maj = (unsigned)(d.driver_version >> 22);
			unsigned min = d.driver_id == 4 ? (unsigned)(d.driver_version >> 14 & 0xffu)
							: (unsigned)(d.driver_version >> 12 & 0x3ffu);
			if (b->line)
				fprintf(stderr,
					"present: %s %s on this driver (%s %u.%u): it %s (%s; ScarletNX extension_bans.txt:%u)%s\n",
					b->key, off ? "off" : "said", dp.driverName, maj, min, b->breaks, b->source,
					b->line, off && !avoidable ? "; xspe has no other way yet" : "");
			else
				fprintf(stderr, "present: %s %s on this driver (%s %u.%u): it %s (%s)%s\n",
					b->key, off ? "off" : "said", dp.driverName, maj, min, b->breaks, b->source,
					off && !avoidable ? "; xspe has no other way yet" : "");
		}
	}
	while (env && *env) {
		char key[96];
		unsigned n = 0;
		while (*env && *env != ',' && n < sizeof key - 1)
			key[n++] = *env++;
		key[n] = 0;
		if (*env == ',')
			env++;
		if (n) {
			turn_off(key);
			fprintf(stderr, "present: %s off (%s)\n", key, CTIL_N(setting_said)("VK_OFF"));
		}
	}
}

/* NAME, an extension the presenter can use: enabled (added to NAMES) when the device has it and no key
   turns it off */
static int want_extension(VkExtensionProperties *ext, uint32_t n, const char *name, const char **names,
	uint32_t *next)
{
	if (!has_extension(ext, n, name) || key_off(name) || P.next_on >= 32)
		return 0;
	names[(*next)++] = name;
	P.ext_on[P.next_on++] = key_hash(name);
	return 1;
}

/* the description's VK-ON: 1 when the device takes the key of hash KEY. An extension the presenter
   can use is taken when the device was made with it; any other key unless it was turned off */
static const char *const known_extensions[] = {
	"VK_EXT_depth_clip_enable", "VK_EXT_provoking_vertex", "VK_EXT_color_write_enable",
	"VK_KHR_line_rasterization", "VK_EXT_line_rasterization", "VK_KHR_swapchain", "VK_KHR_push_descriptor",
	"VK_EXT_custom_border_color", "VK_EXT_depth_clip_control", "VK_EXT_depth_range_unrestricted",
	"VK_KHR_dynamic_rendering_local_read", "VK_KHR_shader_fma",
	"VK_EXT_primitive_topology_list_restart",
};

#ifdef KIT_VK_DYNAMIC
/* a dynamic build's questions of the description (VK-FEATURE-RT, VK-LIMIT-RT; src/isa/vk/host.lisp): feature or
   limit INDEX of src/isa/vk/gen/limits.lisp, as kit_vk_rt_fill read it from the run's device */
uint32_t CTIL_N(host_vk_feature)(uint32_t index)
{
	if (index >= KIT_VK_RT_NFEATURES)
		return 0;
	return *(const VkBool32 *)((const char *)&kit_vk_rt + kit_vk_rt_feature_off[index]) ? 1u : 0u;
}

static const char *rt_limit_at(uint32_t index, uint32_t element)
{
	if (index >= KIT_VK_RT_NLIMITS || element >= kit_vk_rt_limit[index].count)
		return NULL;
	return (const char *)&kit_vk_rt + kit_vk_rt_limit[index].off + element * kit_vk_rt_limit[index].size;
}

uint64_t CTIL_N(host_vk_limit_u64)(uint32_t index, uint32_t element)
{
	const char *p = rt_limit_at(index, element);
	uint64_t v = 0;
	if (!p || kit_vk_rt_limit[index].flt)
		return 0;
	if (kit_vk_rt_limit[index].size == 8)
		memcpy(&v, p, 8);
	else if (kit_vk_rt_limit[index].size == 4) {
		uint32_t w;
		memcpy(&w, p, 4);
		v = w;
	}
	return v;
}

uint32_t CTIL_N(host_vk_limit_f32)(uint32_t index, uint32_t element)
{
	const char *p = rt_limit_at(index, element);
	uint32_t bits = 0;
	if (p && kit_vk_rt_limit[index].flt)
		memcpy(&bits, p, 4);
	return bits;
}
#endif

uint32_t CTIL_N(host_vk_on)(uint32_t key)
{
	uint32_t i;
	if (!P.open)
		return 0;
	for (i = 0; i < P.noff; i++)
		if (P.off[i] == key)
			return 0;
	for (i = 0; i < sizeof known_extensions / sizeof known_extensions[0]; i++)
		if (key_hash(known_extensions[i]) == key) {
			uint32_t k;
			for (k = 0; k < P.next_on; k++)
				if (P.ext_on[k] == key)
					return 1;
			return 0;
		}
	return 1;
}

static uint64_t pipe_cache_fnv1a(uint64_t h, const uint8_t *data, size_t n)
{
	size_t i;
	for (i = 0; i < n; i++)
		h = (h ^ (uint64_t)data[i]) * 0x100000001B3ull;
	return h;
}

/* deterministic 128-bit blobcache key for this device's VkPipelineCache:
   vendorID, deviceID, driverVersion, pipelineCacheUUID, and domain tag "vk-pipe-cache-v1" */
static void pipe_cache_key(const VkPhysicalDeviceProperties *pp, uint64_t *lo, uint64_t *hi)
{
	static const char domain[] = "vk-pipe-cache-v1";
	static const uint8_t tag_lo[4] = { 'l', 'o', 0, 1 };
	static const uint8_t tag_hi[4] = { 'h', 'i', 0, 2 };
	uint8_t buf[12 + VK_UUID_SIZE + (sizeof domain - 1u)];
	uint32_t v = pp->vendorID, d = pp->deviceID, drv = pp->driverVersion;
	buf[0] = (uint8_t)(v & 0xFFu);
	buf[1] = (uint8_t)((v >> 8) & 0xFFu);
	buf[2] = (uint8_t)((v >> 16) & 0xFFu);
	buf[3] = (uint8_t)((v >> 24) & 0xFFu);
	buf[4] = (uint8_t)(d & 0xFFu);
	buf[5] = (uint8_t)((d >> 8) & 0xFFu);
	buf[6] = (uint8_t)((d >> 16) & 0xFFu);
	buf[7] = (uint8_t)((d >> 24) & 0xFFu);
	buf[8] = (uint8_t)(drv & 0xFFu);
	buf[9] = (uint8_t)((drv >> 8) & 0xFFu);
	buf[10] = (uint8_t)((drv >> 16) & 0xFFu);
	buf[11] = (uint8_t)((drv >> 24) & 0xFFu);
	memcpy(buf + 12, pp->pipelineCacheUUID, VK_UUID_SIZE);
	memcpy(buf + 12 + VK_UUID_SIZE, domain, sizeof domain - 1u);
	*lo = pipe_cache_fnv1a(pipe_cache_fnv1a(0xCBF29CE484222325ull, tag_lo, sizeof tag_lo), buf, sizeof buf);
	*hi = pipe_cache_fnv1a(pipe_cache_fnv1a(0x84222325CBF29CE4ull, tag_hi, sizeof tag_hi), buf, sizeof buf);
}

/* validate VkPipelineCacheHeaderVersionOne fields before handing a cached blob to the driver */
static int pipe_cache_blob_matches(const uint8_t *data, size_t n, const VkPhysicalDeviceProperties *pp)
{
	uint32_t hdr_size, hdr_ver, vendor_id, device_id;
	if (!data || n < 16u + VK_UUID_SIZE)
		return 0;
	memcpy(&hdr_size, data + 0, 4);
	memcpy(&hdr_ver, data + 4, 4);
	memcpy(&vendor_id, data + 8, 4);
	memcpy(&device_id, data + 12, 4);
	if (hdr_ver != (uint32_t)VK_PIPELINE_CACHE_HEADER_VERSION_ONE)
		return 0;
	if (hdr_size < 16u + VK_UUID_SIZE || (size_t)hdr_size > n)
		return 0;
	if (vendor_id != pp->vendorID || device_id != pp->deviceID)
		return 0;
	if (memcmp(data + 16, pp->pipelineCacheUUID, VK_UUID_SIZE) != 0)
		return 0;
	return 1;
}

/* open and seed P.pipe_cache from host_blobcache_get; fall back to an empty cache on miss or corrupt data */
static void pipe_cache_open(void)
{
	VkPhysicalDeviceProperties pp;
	VkPipelineCacheCreateInfo ci;
	uint8_t *buf = NULL;
	uint32_t cap = PIPE_CACHE_MAX_BYTES;
	int32_t got = 0;
	VkResult r;

	P.pipe_cache = VK_NULL_HANDLE;
	P.pipe_cache_init_size = 0;
	P.pipe_cache_init_hash = 0;
	CTIL_N(vk_pipeline_cache) = VK_NULL_HANDLE;
	CTIL_N(vk_pipeline_cache_used) = 0;

	vkGetPhysicalDeviceProperties(P.pd, &pp);
	pipe_cache_key(&pp, &P.pipe_cache_key_lo, &P.pipe_cache_key_hi);

	while (cap >= (2u << 20)) {
		buf = (uint8_t *)malloc(cap);
		if (buf)
			break;
		cap >>= 1;
	}
	if (buf) {
		got = CTIL_N(host_blobcache_get)(P.pipe_cache_key_lo, P.pipe_cache_key_hi, buf, cap);
		if (got <= 0 || !pipe_cache_blob_matches(buf, (size_t)got, &pp))
			got = 0;
	}

	memset(&ci, 0, sizeof ci);
	ci.sType = VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO;
	if (got > 0) {
		ci.initialDataSize = (size_t)got;
		ci.pInitialData = buf;
	}
	r = vkCreatePipelineCache(P.dev, &ci, NULL, &P.pipe_cache);
	if (r != VK_SUCCESS && got > 0) {
		got = 0;
		ci.initialDataSize = 0;
		ci.pInitialData = NULL;
		P.pipe_cache = VK_NULL_HANDLE;
		r = vkCreatePipelineCache(P.dev, &ci, NULL, &P.pipe_cache);
	}
	if (r == VK_SUCCESS) {
		if (got > 0) {
			P.pipe_cache_init_size = (size_t)got;
			P.pipe_cache_init_hash = pipe_cache_fnv1a(0xCBF29CE484222325ull, buf, (size_t)got);
		}
		CTIL_N(vk_pipeline_cache) = P.pipe_cache;
	} else {
		P.pipe_cache = VK_NULL_HANDLE;
	}
	free(buf);
}

/* serialize P.pipe_cache back to host_blobcache_put if pipelines were created and the blob changed, then destroy it */
static void pipe_cache_close(void)
{
	if (P.pipe_cache == VK_NULL_HANDLE)
		return;
	if (CTIL_N(vk_pipeline_cache_used)) {
		size_t sz = 0;
		if (vkGetPipelineCacheData(P.dev, P.pipe_cache, &sz, NULL) == VK_SUCCESS &&
		    sz > 0 && sz <= PIPE_CACHE_MAX_BYTES) {
			uint8_t *buf = (uint8_t *)malloc(sz);
			if (buf) {
				VkResult r = vkGetPipelineCacheData(P.dev, P.pipe_cache, &sz, buf);
				if (r == VK_SUCCESS && sz > 0 && sz <= PIPE_CACHE_MAX_BYTES) {
					uint64_t h = pipe_cache_fnv1a(0xCBF29CE484222325ull, buf, sz);
					if (sz != P.pipe_cache_init_size || h != P.pipe_cache_init_hash)
						CTIL_N(host_blobcache_put)(P.pipe_cache_key_lo, P.pipe_cache_key_hi,
							buf, (uint32_t)sz);
				}
				free(buf);
			}
		}
	}
	vkDestroyPipelineCache(P.dev, P.pipe_cache, NULL);
	P.pipe_cache = VK_NULL_HANDLE;
	CTIL_N(vk_pipeline_cache) = VK_NULL_HANDLE;
	CTIL_N(vk_pipeline_cache_used) = 0;
}

static int make_device(void)
{
	VkQueueFamilyProperties qf[16];
	uint32_t nq = 16, i, next = 0;
	VkExtensionProperties ext[512];
	uint32_t next_n = 512;
	const char *names[32];
	float prio = 1.0f;
	VkDeviceQueueCreateInfo qi;
	VkDeviceCreateInfo di;
	VkPhysicalDeviceVulkan12Features f12;
	VkPhysicalDeviceVulkan13Features f13;
	VkPhysicalDeviceDepthClipEnableFeaturesEXT clip;
	VkPhysicalDeviceColorWriteEnableFeaturesEXT cw;
	VkPhysicalDeviceCustomBorderColorFeaturesEXT cb;
#if defined(VK_EXT_provoking_vertex)
	VkPhysicalDeviceProvokingVertexFeaturesEXT pv_f, has_pv;
#endif
#if defined(VK_EXT_primitive_topology_list_restart)
	VkPhysicalDevicePrimitiveTopologyListRestartFeaturesEXT lr_f, has_lr;
#endif
#if XSPE_VK_HAS_KHR_DYNAMIC_RENDERING_LOCAL_READ
	VkPhysicalDeviceDynamicRenderingLocalReadFeaturesKHR lr;
#endif
#if defined(VK_EXT_host_image_copy)
	VkPhysicalDeviceHostImageCopyFeaturesEXT hic_f;
#endif
	VkPhysicalDeviceDepthClipControlFeaturesEXT dcc;
#ifdef PRESENT_WINDOW
	VkPhysicalDevicePresentIdFeaturesKHR pid_f;
	VkPhysicalDevicePresentWaitFeaturesKHR pw_f;
#endif
#if PRESENT_FMA
	VkPhysicalDeviceShaderFmaFeaturesKHR fma;
#endif
	VkPhysicalDeviceFeatures2 f2, qf2;
	VkPhysicalDeviceVulkan12Features has12;
	VkPhysicalDeviceDepthClipEnableFeaturesEXT has_clip;
	VkPhysicalDeviceColorWriteEnableFeaturesEXT has_cw;
#if PRESENT_CUSTOM_BORDER
	VkPhysicalDeviceCustomBorderColorFeaturesEXT has_cb;
#endif
#if PRESENT_FMA
	VkPhysicalDeviceShaderFmaFeaturesKHR has_fma;
#endif
	VkPhysicalDeviceFeatures has;
	VkResult r;

	vkGetPhysicalDeviceQueueFamilyProperties(P.pd, &nq, qf);
	P.family = nq;
	for (i = 0; i < nq; i++) {
		VkBool32 ok = VK_TRUE;
		uint32_t w;
		/* a family that presents to every window's surface */
		for (w = 0; w < CTIL_WIN_N && ok; w++)
			if (P.win[w].surface)
				vkGetPhysicalDeviceSurfaceSupportKHR(P.pd, i, P.win[w].surface, &ok);
		if ((qf[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) && ok) {
			P.family = i;
			break;
		}
	}
	if (P.family == nq)
		return -1;
	vkEnumerateDeviceExtensionProperties(P.pd, NULL, &next_n, ext);
	say_compiled_out(ext, next_n);
#ifdef KIT_VK_DYNAMIC
	/* a dynamic build: the run's device, against the floor the build planned for */
	if (kit_vk_rt_fill(P.pd, ext, next_n))
		return -1;
#endif
	vk_bans_apply();
#ifdef KIT_VK_DYNAMIC
	/* the driver table's keys out of the run's facts, as a device build has them out at configure time */
	kit_vk_rt_bans(key_off);
#endif
	P.next_on = 0;
	/* Query actual physical-device support before enabling optional core/extension features so
	   vkCreateDevice never fails with VK_ERROR_FEATURE_NOT_PRESENT on a conforming GPU lacking an optional bit. */
	memset(&qf2, 0, sizeof qf2);
	qf2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2;
	memset(&has12, 0, sizeof has12);
	has12.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES;
	qf2.pNext = &has12;
	memset(&has_clip, 0, sizeof has_clip);
	has_clip.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DEPTH_CLIP_ENABLE_FEATURES_EXT;
	if (has_extension(ext, next_n, "VK_EXT_depth_clip_enable")) {
		has_clip.pNext = qf2.pNext;
		qf2.pNext = &has_clip;
	}
	memset(&has_cw, 0, sizeof has_cw);
	has_cw.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_COLOR_WRITE_ENABLE_FEATURES_EXT;
	if (has_extension(ext, next_n, "VK_EXT_color_write_enable")) {
		has_cw.pNext = qf2.pNext;
		qf2.pNext = &has_cw;
	}
#if PRESENT_CUSTOM_BORDER
	memset(&has_cb, 0, sizeof has_cb);
	has_cb.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_CUSTOM_BORDER_COLOR_FEATURES_EXT;
	if (has_extension(ext, next_n, "VK_EXT_custom_border_color")) {
		has_cb.pNext = qf2.pNext;
		qf2.pNext = &has_cb;
	}
#endif
#if PRESENT_FMA
	memset(&has_fma, 0, sizeof has_fma);
	has_fma.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_FMA_FEATURES_KHR;
	if (has_extension(ext, next_n, "VK_KHR_shader_fma")) {
		has_fma.pNext = qf2.pNext;
		qf2.pNext = &has_fma;
	}
#endif
#if defined(VK_EXT_provoking_vertex)
	memset(&has_pv, 0, sizeof has_pv);
	has_pv.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROVOKING_VERTEX_FEATURES_EXT;
	if (has_extension(ext, next_n, "VK_EXT_provoking_vertex")) {
		has_pv.pNext = qf2.pNext;
		qf2.pNext = &has_pv;
	}
#endif
#if defined(VK_EXT_primitive_topology_list_restart)
	memset(&has_lr, 0, sizeof has_lr);
	has_lr.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRIMITIVE_TOPOLOGY_LIST_RESTART_FEATURES_EXT;
	if (has_extension(ext, next_n, VK_EXT_PRIMITIVE_TOPOLOGY_LIST_RESTART_EXTENSION_NAME)) {
		has_lr.pNext = qf2.pNext;
		qf2.pNext = &has_lr;
	}
#endif
	vkGetPhysicalDeviceFeatures2(P.pd, &qf2);
	has = qf2.features;
	/* the pipeline create info of src/isa/vk/emit.lisp chains these */
	P.depth_clip = has_clip.depthClipEnable && want_extension(ext, next_n, "VK_EXT_depth_clip_enable", names, &next);
	P.provoking_vertex = 0;
#if defined(VK_EXT_provoking_vertex)
	P.provoking_vertex = has_pv.provokingVertexLast &&
		want_extension(ext, next_n, "VK_EXT_provoking_vertex", names, &next);
#else
	want_extension(ext, next_n, "VK_EXT_provoking_vertex", names, &next);
#endif
	if (!P.provoking_vertex) {
		static int warned_pv;
		if (!warned_pv) {
			warned_pv = 1;
			fprintf(stderr, "present: VK_EXT_provoking_vertex (provokingVertexLast) is missing; "
				"src/isa/vk/emit.lisp chains VkPipelineRasterizationProvokingVertexStateCreateInfoEXT unconditionally\n");
		}
	}
	P.list_restart = 0;
	P.patch_list_restart = 0;
#if defined(VK_EXT_primitive_topology_list_restart)
	if ((has_lr.primitiveTopologyListRestart || has_lr.primitiveTopologyPatchListRestart) &&
	    want_extension(ext, next_n, VK_EXT_PRIMITIVE_TOPOLOGY_LIST_RESTART_EXTENSION_NAME, names, &next)) {
		P.list_restart = has_lr.primitiveTopologyListRestart == VK_TRUE;
		P.patch_list_restart = has_lr.primitiveTopologyPatchListRestart == VK_TRUE;
	}
#endif
	P.color_write = has_cw.colorWriteEnable && want_extension(ext, next_n, "VK_EXT_color_write_enable", names, &next);
	if (!want_extension(ext, next_n, "VK_KHR_line_rasterization", names, &next))
		want_extension(ext, next_n, "VK_EXT_line_rasterization", names, &next);
	if (P.window)
		want_extension(ext, next_n, "VK_KHR_swapchain", names, &next);
	/* textures: pushed descriptors (the planner's other plan: a set of tex_pool), custom border colours
	   (build-time: vklimits.h) */
	P.push_descriptor = !key_off("vkCmdPushDescriptorSet") &&
		want_extension(ext, next_n, "VK_KHR_push_descriptor", names, &next);
#if PRESENT_CUSTOM_BORDER
	P.custom_border = KIT_VK_FEATURE_CUSTOM_BORDER_COLORS && KIT_VK_FEATURE_CUSTOM_BORDER_COLOR_WITHOUT_FORMAT &&
		has_cb.customBorderColors && has_cb.customBorderColorWithoutFormat &&
		want_extension(ext, next_n, "VK_EXT_custom_border_color", names, &next);
#endif
	/* OpFmaKHR, where the build's translators write it (build-time: vklimits.h; src/sys/nx/gpuvk-sm53.lisp) */
	P.fma = 0;
#if PRESENT_FMA
	P.fma = KIT_VK_FEATURE_SHADER_FMA_FLOAT32 && has_fma.shaderFmaFloat32 &&
		want_extension(ext, next_n, "VK_KHR_shader_fma", names, &next);
#endif
	/* the depth transform in the viewport (src/isel/gxmvk.lisp's form 1): clip z in [-w, w], any depth range */
	memset(&dcc, 0, sizeof dcc);
	dcc.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DEPTH_CLIP_CONTROL_FEATURES_EXT;
	if (has_extension(ext, next_n, "VK_EXT_depth_clip_control") &&
	    has_extension(ext, next_n, "VK_EXT_depth_range_unrestricted")) {
		memset(&f2, 0, sizeof f2);
		f2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2;
		f2.pNext = &dcc;
		vkGetPhysicalDeviceFeatures2(P.pd, &f2);
		if (!dcc.depthClipControl || !want_extension(ext, next_n, "VK_EXT_depth_clip_control", names, &next) ||
		    !want_extension(ext, next_n, "VK_EXT_depth_range_unrestricted", names, &next))
			dcc.depthClipControl = VK_FALSE;
		dcc.pNext = NULL;
	}
	/* a pixel's colour read in place (headers without the extension: compiled out, the device taken as without it) */
	P.local_read = 0;
#if XSPE_VK_HAS_KHR_DYNAMIC_RENDERING_LOCAL_READ
	memset(&lr, 0, sizeof lr);
	lr.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DYNAMIC_RENDERING_LOCAL_READ_FEATURES_KHR;
	if (has_extension(ext, next_n, "VK_KHR_dynamic_rendering_local_read")) {
		memset(&f2, 0, sizeof f2);
		f2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2;
		f2.pNext = &lr;
		vkGetPhysicalDeviceFeatures2(P.pd, &f2);
		if (lr.dynamicRenderingLocalRead)
			P.local_read = want_extension(ext, next_n, "VK_KHR_dynamic_rendering_local_read", names, &next);
		lr.pNext = NULL;
	}
#endif
	P.host_image_copy = 0;
#if defined(VK_EXT_host_image_copy)
	memset(&hic_f, 0, sizeof hic_f);
	hic_f.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_HOST_IMAGE_COPY_FEATURES_EXT;
	if (!key_off("VK_EXT_host_image_copy") && has_extension(ext, next_n, "VK_EXT_host_image_copy")) {
		VkPhysicalDeviceHostImageCopyPropertiesEXT hic_p;
		VkPhysicalDeviceProperties2 p2;
		memset(&f2, 0, sizeof f2);
		f2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2;
		f2.pNext = &hic_f;
		vkGetPhysicalDeviceFeatures2(P.pd, &f2);
		memset(&hic_p, 0, sizeof hic_p);
		hic_p.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_HOST_IMAGE_COPY_PROPERTIES_EXT;
		memset(&p2, 0, sizeof p2);
		p2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2;
		p2.pNext = &hic_p;
		vkGetPhysicalDeviceProperties2(P.pd, &p2);
		if (hic_f.hostImageCopy && want_extension(ext, next_n, "VK_EXT_host_image_copy", names, &next))
			P.host_image_copy = 1;
		hic_f.pNext = NULL;
	}
#endif

	memset(&qi, 0, sizeof qi);
	qi.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO;
	qi.queueFamilyIndex = P.family;
	qi.queueCount = 1;
	qi.pQueuePriorities = &prio;
	memset(&cw, 0, sizeof cw);
	cw.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_COLOR_WRITE_ENABLE_FEATURES_EXT;
	cw.colorWriteEnable = VK_TRUE;
	memset(&clip, 0, sizeof clip);
	clip.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DEPTH_CLIP_ENABLE_FEATURES_EXT;
	clip.pNext = &cw;
	clip.depthClipEnable = VK_TRUE;
	memset(&f13, 0, sizeof f13);
	f13.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES;
	f13.pNext = &clip;
	f13.dynamicRendering = VK_TRUE;
	memset(&f12, 0, sizeof f12);
	f12.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES;
	f12.pNext = &f13;
	f12.separateDepthStencilLayouts = VK_TRUE;
	memset(&f2, 0, sizeof f2);
	f2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2;
	f2.pNext = &f12;
	f2.features.fillModeNonSolid = has.fillModeNonSolid;
	f2.features.wideLines = has.wideLines;
	f2.features.depthClamp = has.depthClamp;
	f2.features.depthBounds = KIT_VK_FEATURE_DEPTH_BOUNDS && has.depthBounds ? VK_TRUE : VK_FALSE;
	f2.features.logicOp = has.logicOp;
	f2.features.samplerAnisotropy = KIT_VK_FEATURE_SAMPLER_ANISOTROPY && has.samplerAnisotropy ? VK_TRUE : VK_FALSE;
	f2.features.textureCompressionBC =
		!key_off("textureCompressionBC") && KIT_VK_FEATURE_TEXTURE_COMPRESSION_BC && has.textureCompressionBC ? VK_TRUE : VK_FALSE;
	f2.features.textureCompressionASTC_LDR =
		!key_off("textureCompressionASTC_LDR") && KIT_VK_FEATURE_TEXTURE_COMPRESSION_ASTC_LDR && has.textureCompressionASTC_LDR
			? VK_TRUE : VK_FALSE;
	f2.features.textureCompressionETC2 =
		!key_off("textureCompressionETC2") && KIT_VK_FEATURE_TEXTURE_COMPRESSION_ETC2 && has.textureCompressionETC2 ? VK_TRUE : VK_FALSE;
	f12.samplerMirrorClampToEdge =
		KIT_VK_FEATURE_SAMPLER_MIRROR_CLAMP_TO_EDGE && has12.samplerMirrorClampToEdge ? VK_TRUE : VK_FALSE;
	f12.samplerFilterMinmax =
		KIT_VK_FEATURE_SAMPLER_FILTER_MINMAX && has12.samplerFilterMinmax ? VK_TRUE : VK_FALSE;
	f2.features.shaderClipDistance =
		KIT_VK_FEATURE_SHADER_CLIP_DISTANCE && has.shaderClipDistance ? VK_TRUE : VK_FALSE; /* translated vertex programs */
	/* the GS's rasterizer (raster.lisp's 32-bit memory) needs it; asked of this device, not the build's */
	f2.features.robustBufferAccess = !key_off("robustBufferAccess") ? has.robustBufferAccess : VK_FALSE;
	f2.features.independentBlend = has.independentBlend;
	f2.features.largePoints = has.largePoints;
	f2.features.occlusionQueryPrecise = has.occlusionQueryPrecise;
	P.occ_precise = has.occlusionQueryPrecise == VK_TRUE;
	f2.features.shaderInt64 = has.shaderInt64;
	P.int64 = has.shaderInt64 == VK_TRUE;
	f2.features.shaderFloat64 = has.shaderFloat64;
	P.float64 = has.shaderFloat64 == VK_TRUE;
	f2.features.fragmentStoresAndAtomics = has.fragmentStoresAndAtomics;
#if defined(KIT_VK_FORMAT_PICK) && !defined(KIT_VK_DYNAMIC)
	/* a spec or profile build samples the compressed formats the device has (present-pick-formats): enable them */
	f2.features.textureCompressionBC = !key_off("textureCompressionBC") ? has.textureCompressionBC : VK_FALSE;
	f2.features.textureCompressionASTC_LDR =
		!key_off("textureCompressionASTC_LDR") ? has.textureCompressionASTC_LDR : VK_FALSE;
	f2.features.textureCompressionETC2 = !key_off("textureCompressionETC2") ? has.textureCompressionETC2 : VK_FALSE;
#endif
	P.tex_bc = f2.features.textureCompressionBC == VK_TRUE;
	P.tex_astc_ldr = f2.features.textureCompressionASTC_LDR == VK_TRUE;
	P.tex_etc2 = f2.features.textureCompressionETC2 == VK_TRUE;
	if (!P.depth_clip)
		f13.pNext = P.color_write ? (void *)&cw : NULL;
	else if (!P.color_write)
		clip.pNext = NULL;
	memset(&di, 0, sizeof di);
	di.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO;
	di.pNext = &f2;
	if (P.custom_border) {
		memset(&cb, 0, sizeof cb);
		cb.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_CUSTOM_BORDER_COLOR_FEATURES_EXT;
		cb.customBorderColors = VK_TRUE;
		cb.customBorderColorWithoutFormat = VK_TRUE;
		cb.pNext = f2.pNext;
		f2.pNext = &cb;
	}
#if XSPE_VK_HAS_KHR_DYNAMIC_RENDERING_LOCAL_READ
	if (P.local_read) {
		lr.dynamicRenderingLocalRead = VK_TRUE;
		lr.pNext = f2.pNext;
		f2.pNext = &lr;
	}
#endif
#if defined(VK_EXT_host_image_copy)
	if (P.host_image_copy) {
		hic_f.hostImageCopy = VK_TRUE;
		hic_f.pNext = f2.pNext;
		f2.pNext = &hic_f;
	}
#endif
	if (dcc.depthClipControl) {
		dcc.pNext = f2.pNext;
		f2.pNext = &dcc;
	}
#if PRESENT_FMA
	if (P.fma) {
		memset(&fma, 0, sizeof fma);
		fma.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_FMA_FEATURES_KHR;
		fma.shaderFmaFloat32 = VK_TRUE;
		fma.pNext = f2.pNext;
		f2.pNext = &fma;
	}
#endif
#if defined(VK_EXT_provoking_vertex)
	if (P.provoking_vertex) {
		memset(&pv_f, 0, sizeof pv_f);
		pv_f.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROVOKING_VERTEX_FEATURES_EXT;
		pv_f.provokingVertexLast = VK_TRUE;
		pv_f.pNext = f2.pNext;
		f2.pNext = &pv_f;
	}
#endif
#if defined(VK_EXT_primitive_topology_list_restart)
	if (P.list_restart || P.patch_list_restart) {
		memset(&lr_f, 0, sizeof lr_f);
		lr_f.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRIMITIVE_TOPOLOGY_LIST_RESTART_FEATURES_EXT;
		lr_f.primitiveTopologyListRestart = P.list_restart ? VK_TRUE : VK_FALSE;
		lr_f.primitiveTopologyPatchListRestart = P.patch_list_restart ? VK_TRUE : VK_FALSE;
		lr_f.pNext = f2.pNext;
		f2.pNext = &lr_f;
	}
#endif
#ifdef PRESENT_WINDOW
	/* VK_KHR_present_id and VK_KHR_present_wait, where the device has both: the vblank each frame was shown at,
	   the frame schedule's stamp (docs/hostisa.md) */
	P.present_wait = 0;
	if (P.window && has_extension(ext, next_n, "VK_KHR_present_id") && has_extension(ext, next_n, "VK_KHR_present_wait")) {
		VkPhysicalDeviceFeatures2 q2;
		memset(&q2, 0, sizeof q2);
		memset(&pid_f, 0, sizeof pid_f);
		memset(&pw_f, 0, sizeof pw_f);
		q2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2;
		pid_f.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_ID_FEATURES_KHR;
		pw_f.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PRESENT_WAIT_FEATURES_KHR;
		q2.pNext = &pid_f;
		pid_f.pNext = &pw_f;
		vkGetPhysicalDeviceFeatures2(P.pd, &q2);
		if (pid_f.presentId && pw_f.presentWait && want_extension(ext, next_n, "VK_KHR_present_id", names, &next) &&
		    want_extension(ext, next_n, "VK_KHR_present_wait", names, &next)) {
			pid_f.pNext = &pw_f;
			pw_f.pNext = f2.pNext;
			f2.pNext = &pid_f;
			P.present_wait = 1;
		}
	}
#endif
#ifdef VK_EXT_external_memory_host
	P.ext_mem_host = 0;
	P.ext_mem_host_align = 0;
	if (!key_off("VK_EXT_external_memory_host") &&
	    want_extension(ext, next_n, VK_EXT_EXTERNAL_MEMORY_HOST_EXTENSION_NAME, names, &next)) {
		VkPhysicalDeviceProperties2 p2;
		VkPhysicalDeviceExternalMemoryHostPropertiesEXT hp;
		memset(&p2, 0, sizeof p2);
		memset(&hp, 0, sizeof hp);
		p2.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2;
		hp.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTERNAL_MEMORY_HOST_PROPERTIES_EXT;
		p2.pNext = &hp;
		vkGetPhysicalDeviceProperties2(P.pd, &p2);
		if (hp.minImportedHostPointerAlignment > 0 &&
		    (hp.minImportedHostPointerAlignment & (hp.minImportedHostPointerAlignment - 1)) == 0) {
			P.ext_mem_host = 1;
			P.ext_mem_host_align = (uint64_t)hp.minImportedHostPointerAlignment;
		}
	}
#endif
	di.queueCreateInfoCount = 1;
	di.pQueueCreateInfos = &qi;
	di.enabledExtensionCount = next;
	di.ppEnabledExtensionNames = names;
	r = vkCreateDevice(P.pd, &di, NULL, &P.dev);
	if (r != VK_SUCCESS) {
		fail("vkCreateDevice", r);
		return -1;
	}
	CTIL_N(vk_record_device)(P.pd, &di);
#if defined(VK_EXT_host_image_copy)
	if (P.host_image_copy) {
		P.copy_mem_to_image =
			(PFN_vkCopyMemoryToImageEXT)vkGetDeviceProcAddr(P.dev, "vkCopyMemoryToImageEXT");
		P.transition_image_layout =
			(PFN_vkTransitionImageLayoutEXT)vkGetDeviceProcAddr(P.dev, "vkTransitionImageLayoutEXT");
		if (!P.copy_mem_to_image || !P.transition_image_layout)
			P.host_image_copy = 0;
	}
#endif
#ifdef PRESENT_WINDOW
	if (P.present_wait) {
		P.wait_present = (PFN_vkWaitForPresentKHR)vkGetDeviceProcAddr(P.dev, "vkWaitForPresentKHR");
		if (!P.wait_present)
			P.present_wait = 0;
	}
#endif
	vkGetDeviceQueue(P.dev, P.family, 0, &P.queue);
#ifdef VK_EXT_external_memory_host
	P.get_mem_host_props = NULL;
	if (P.ext_mem_host) {
		P.get_mem_host_props = (PFN_vkGetMemoryHostPointerPropertiesEXT)
			vkGetDeviceProcAddr(P.dev, "vkGetMemoryHostPointerPropertiesEXT");
		if (!P.get_mem_host_props) {
			P.ext_mem_host = 0;
			P.ext_mem_host_align = 0;
		}
	}
#endif
	CTIL_N(vk_device) = P.dev;
	pipe_cache_open();
	P.cmd_bind_vb2 = NULL;
	if (!key_off("vkCmdBindVertexBuffers2")) {
		P.cmd_bind_vb2 = (PFN_vkCmdBindVertexBuffers2)vkGetDeviceProcAddr(P.dev, "vkCmdBindVertexBuffers2");
		if (!P.cmd_bind_vb2 && !key_off("vkCmdBindVertexBuffers2EXT"))
			P.cmd_bind_vb2 = (PFN_vkCmdBindVertexBuffers2)vkGetDeviceProcAddr(P.dev,
				"vkCmdBindVertexBuffers2EXT");
	}
	return 0;
}

#ifdef PRESENT_WINDOW
/* window W's swapchain at the surface's size now; a second call (the window's size changed, or the swapchain is
 * out of date) makes the new one from the old, which then goes */
static int make_swapchain(uint32_t w)
{
	struct swin *sw = &P.win[w];
	VkSurfaceCapabilitiesKHR caps;
	VkSurfaceFormatKHR formats[32];
	uint32_t nf = 32, i;
	VkSwapchainCreateInfoKHR si;
	VkSemaphoreCreateInfo sem;
	VkSwapchainKHR old = sw->swapchain;
	VkResult r;
	vkGetPhysicalDeviceSurfaceCapabilitiesKHR(P.pd, sw->surface, &caps);
	vkGetPhysicalDeviceSurfaceFormatsKHR(P.pd, sw->surface, &nf, formats);
	memset(&si, 0, sizeof si);
	si.sType = VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR;
	si.surface = sw->surface;
	si.minImageCount = caps.minImageCount + 1;
	if (caps.maxImageCount && si.minImageCount > caps.maxImageCount)
		si.minImageCount = caps.maxImageCount;
	si.imageFormat = formats[0].format;
	si.imageColorSpace = formats[0].colorSpace;
	for (i = 0; i < nf; i++)
		if (formats[i].format == VK_FORMAT_B8G8R8A8_UNORM) {
			si.imageFormat = formats[i].format;
			si.imageColorSpace = formats[i].colorSpace;
		}
	si.imageExtent = caps.currentExtent;
	if (si.imageExtent.width == 0xFFFFFFFFu) {
		uint32_t pw = P.width, ph = P.height;
		win_pixel_size(w, &pw, &ph);
		si.imageExtent.width = pw;
		si.imageExtent.height = ph;
	}
	si.imageArrayLayers = 1;
	si.imageUsage = VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
	si.imageSharingMode = VK_SHARING_MODE_EXCLUSIVE;
	si.preTransform = caps.currentTransform;
	si.compositeAlpha = VK_COMPOSITE_ALPHA_OPAQUE_BIT_KHR;
	/* the present mode the run wants (the window state's, --present), where the surface has it; FIFO, which every
	   surface has [VKSPEC] (VkPresentModeKHR), else. The one in use goes back into the state */
	si.presentMode = VK_PRESENT_MODE_FIFO_KHR;
	{
		static const VkPresentModeKHR want[3] = { VK_PRESENT_MODE_FIFO_KHR, VK_PRESENT_MODE_MAILBOX_KHR,
							  VK_PRESENT_MODE_IMMEDIATE_KHR };
		VkPresentModeKHR modes[8];
		uint32_t nm = 8, m = CTIL_N(win).want[CTIL_WIN_WANT_PRESENT][CTIL_WIN_I(w)];
		if (m < 3 && vkGetPhysicalDeviceSurfacePresentModesKHR(P.pd, sw->surface, &nm, modes) >= 0)
			for (i = 0; i < nm; i++)
				if (modes[i] == want[m])
					si.presentMode = want[m];
		sw->asked = m;
		sw->mode = m < 3 && si.presentMode == want[m] ? m : CTIL_WIN_FIFO;
		CTIL_N(win).present[CTIL_WIN_I(w)] = sw->mode;
	}
	si.clipped = VK_TRUE;
	si.oldSwapchain = old;
	r = vkCreateSwapchainKHR(P.dev, &si, NULL, &sw->swapchain);
	if (old != VK_NULL_HANDLE)
		vkDestroySwapchainKHR(P.dev, old, NULL);
	for (i = 0; i < 8; i++)
		if (sw->rendered[i]) {
			vkDestroySemaphore(P.dev, sw->rendered[i], NULL);
			sw->rendered[i] = VK_NULL_HANDLE;
		}
	if (r != VK_SUCCESS) {
		sw->swapchain = VK_NULL_HANDLE;
		sw->count = 0;
		fail("vkCreateSwapchainKHR", r);
		return -1;
	}
	sw->extent = si.imageExtent;
	sw->format = (uint32_t)si.imageFormat;
	sw->count = 8;
	vkGetSwapchainImagesKHR(P.dev, sw->swapchain, &sw->count, sw->images);
	memset(&sem, 0, sizeof sem);
	sem.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO;
	/* one a swapchain image: a present still waiting on an image's semaphore never shares it with the next */
	for (i = 0; i < sw->count; i++)
		vkCreateSemaphore(P.dev, &sem, NULL, &sw->rendered[i]);
	for (i = 0; i < FRAMES_IN_FLIGHT; i++)
		if (sw->acquired_sem[i] == VK_NULL_HANDLE)
			vkCreateSemaphore(P.dev, &sem, NULL, &sw->acquired_sem[i]);
	return 0;
}

/* every window's swapchain, and whether the frames go to them directly: MAILBOX or IMMEDIATE on all of them, and
   the direct path the one the build's table priced best (else copied in every mode, said once); with the paths
   unpriced for the build's device (HOSTISA_VULKAN_PATH 0), the mode's path, said once */
static int make_swapchains(void)
{
	uint32_t w;
	P.direct = 1;
	for (w = 0; w < CTIL_WIN_N; w++) {
		VkFormatProperties fp;
		if (make_swapchain(w))
			return -1;
		vkGetPhysicalDeviceFormatProperties(P.pd, (VkFormat)P.win[w].format, &fp);
		if (P.win[w].mode == CTIL_WIN_FIFO || !(fp.optimalTilingFeatures & VK_FORMAT_FEATURE_BLIT_DST_BIT))
			P.direct = 0;
	}
#if defined(HOSTISA_VULKAN_PATH) && defined(HC_VULKAN_PATH_DIRECT)
#if HOSTISA_VULKAN_PATH == 0
	/* the paths are priced on another device than the build's: the path the mode gives is kept, said once */
	{
		static int said;
		if (!said++)
			fprintf(stderr, "present: present path unpriced for %s: %s kept (src/hostisa/gpu/vk.lisp :paths, no cost "
					"model measured on this device)\n", HOSTISA_VULKAN_PATH_UNPRICED, P.direct ? "direct" : "copied");
	}
#else
	if (P.direct && HOSTISA_VULKAN_PATH != HC_VULKAN_PATH_DIRECT) {
		static int said;
		P.direct = 0;
		if (!said++)
			fprintf(stderr, "present: MAILBOX or IMMEDIATE, the frames copied, not direct: the build's table priced the "
					"copied path better (HOSTISA_VULKAN_PATH, src/hostisa/gpu/vk.lisp)\n");
	}
#endif
#endif
	P.use_direct = (uint32_t)P.direct;
	return 0;
}
#endif

/* the texture sets a frame may bind without push descriptors: its draws */
#define TEXTURE_SETS 4096

/* set 0 of the pipeline layout: TEXTURE_BINDINGS combined image samplers,
   pushed (VK_KHR_push_descriptor) or, without it, a set of tex_pool written
   and bound per draw (the description's planner: VK-EMIT-DESCRIPTORS) */
static int make_texture_set_layout(void)
{
	VkDescriptorSetLayoutBinding b[TEXTURE_BINDINGS + 1];
	VkDescriptorSetLayoutCreateInfo ci;
	uint32_t i;
	memset(b, 0, sizeof b);
	for (i = 0; i < TEXTURE_BINDINGS; i++) {
		b[i].binding = i;
		b[i].descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
		b[i].descriptorCount = 1;
		b[i].stageFlags = VK_SHADER_STAGE_VERTEX_BIT | VK_SHADER_STAGE_FRAGMENT_BIT;
	}
	/* binding 20: colour target 0 read in place (the description writes it with the textures) */
	b[TEXTURE_BINDINGS].binding = TEXTURE_BINDINGS;
	b[TEXTURE_BINDINGS].descriptorType = VK_DESCRIPTOR_TYPE_INPUT_ATTACHMENT;
	b[TEXTURE_BINDINGS].descriptorCount = 1;
	b[TEXTURE_BINDINGS].stageFlags = VK_SHADER_STAGE_FRAGMENT_BIT;
	memset(&ci, 0, sizeof ci);
	ci.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
	ci.flags = P.push_descriptor ? VK_DESCRIPTOR_SET_LAYOUT_CREATE_PUSH_DESCRIPTOR_BIT_KHR : 0;
	ci.bindingCount = TEXTURE_BINDINGS + (P.local_read ? 1 : 0);
	ci.pBindings = b;
	if (vkCreateDescriptorSetLayout(P.dev, &ci, NULL, &P.tex_layout) != VK_SUCCESS)
		return -1;
	CTIL_N(vk_record_set_layout)(P.tex_layout, &ci);
	if (!P.push_descriptor) {
		VkDescriptorPoolSize ps[2];
		VkDescriptorPoolCreateInfo pi;
		uint32_t s;
		ps[0].type = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
		ps[0].descriptorCount = TEXTURE_SETS * TEXTURE_BINDINGS;
		ps[1].type = VK_DESCRIPTOR_TYPE_INPUT_ATTACHMENT;
		ps[1].descriptorCount = TEXTURE_SETS;
		memset(&pi, 0, sizeof pi);
		pi.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO;
		pi.maxSets = TEXTURE_SETS;
		pi.poolSizeCount = P.local_read ? 2 : 1;
		pi.pPoolSizes = ps;
		for (s = 0; s < FRAMES_IN_FLIGHT; s++) {
			if (vkCreateDescriptorPool(P.dev, &pi, NULL, &P.tex_pool[s]) != VK_SUCCESS)
				return -1;
		}
	}
	return 0;
}

/* the pool of texture sets (0 with push descriptors) and their layout, for the description's
   VK-EMIT-DESCRIPTORS: a frame that draws more than TEXTURE_SETS times with textures has its later draws'
   sets refused there */
uint64_t CTIL_N(host_vkp_texture_pool)(void)
{
	return (uint64_t)(uintptr_t)P.tex_pool[P.slot];
}

uint64_t CTIL_N(host_vkp_texture_set_layout)(void)
{
	return (uint64_t)(uintptr_t)P.tex_layout;
}

/* in the rendering, before a draw whose fragment program reads its pixel's colour (set 0's binding 20,
   the description's): the earlier draws' colour writes made visible to the draw's reads (a by-region
   barrier; overlapping primitives of one draw read each other's undefined) */
void CTIL_N(host_vkp_read_barrier)(uint64_t command_buffer)
{
	VkMemoryBarrier mb;
	if (!P.local_read)
		return;
	memset(&mb, 0, sizeof mb);
	mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
	mb.srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
	mb.dstAccessMask = VK_ACCESS_INPUT_ATTACHMENT_READ_BIT;
	vkCmdPipelineBarrier((VkCommandBuffer)(uintptr_t)command_buffer, VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
		VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, VK_DEPENDENCY_BY_REGION_BIT, 1, &mb, 0, NULL, 0, NULL);
}

/* set 1 of the pipeline layout, for translated programs: bindings 0 and 1 =
   the RSX's vertex and fragment constant banks (src/isel/rsxspvt.lisp),
   uniform buffers in the upload buffer at dynamic offsets
   (host_vkp_bind_programs); binding 2 = a GCN draw's data (src/isel/gcnspvt.lisp:
   its scalar tables and the buffers it reads), a storage buffer of GCN_DATA_BYTES
   at a dynamic offset (host_vkp_bind_gcn) */
#define VP_BANK_BYTES (516 * 16)
#define FP_BANK_BYTES (256 * 16)
#define GCN_DATA_BYTES (16u << 20)
static uint32_t prog_offsets[3];
static int prog_bound_valid;
static uint32_t prog_bound_chunk;
static uint32_t prog_bound_offsets[3];

/* set 1 at OFFSETS (offsets of the upload space), in CHUNK's set: a machine uses bindings 0
   and 1 or binding 2, and those of the other keep what they were, in range of any chunk */
static void bind_program_set(VkCommandBuffer cb, VkPipelineBindPoint point, VkPipelineLayout layout,
	const uint32_t *offsets, uint32_t chunk)
{
	uint32_t local[3], gcn_range;
	if (P.up_chunk == 0 || chunk >= P.up_n)
		return;
	gcn_range = GCN_DATA_BYTES < P.up_chunk ? GCN_DATA_BYTES : P.up_chunk;
	local[0] = offsets[0] % P.up_chunk;
	local[1] = offsets[1] % P.up_chunk;
	local[2] = offsets[2] % P.up_chunk;
	if (VP_BANK_BYTES > P.up_chunk || (uint64_t)local[0] + VP_BANK_BYTES > P.up_chunk)
		local[0] = 0;
	if (FP_BANK_BYTES > P.up_chunk || (uint64_t)local[1] + FP_BANK_BYTES > P.up_chunk)
		local[1] = 0;
	if ((uint64_t)local[2] + gcn_range > P.up_chunk)
		local[2] = 0;
	if (point == VK_PIPELINE_BIND_POINT_GRAPHICS) {
		if (prog_bound_valid && prog_bound_chunk == chunk &&
		    prog_bound_offsets[0] == local[0] && prog_bound_offsets[1] == local[1] &&
		    prog_bound_offsets[2] == local[2])
			return;
		prog_bound_valid = 1;
		prog_bound_chunk = chunk;
		prog_bound_offsets[0] = local[0];
		prog_bound_offsets[1] = local[1];
		prog_bound_offsets[2] = local[2];
	}
	vkCmdBindDescriptorSets(cb, point, layout, 1, 1, &P.prog_set[chunk], 3, local);
}
static int make_program_set(void)
{
	VkDescriptorSetLayoutBinding b[3];
	VkDescriptorSetLayoutCreateInfo dl;
	VkDescriptorPoolSize ps[2];
	VkDescriptorPoolCreateInfo pi;
	VkDescriptorSetAllocateInfo ai;
	VkDescriptorBufferInfo bi[3];
	VkWriteDescriptorSet w[2];
	uint32_t i;
	memset(b, 0, sizeof b);
	for (i = 0; i < 3; i++) {
		b[i].binding = i;
		b[i].descriptorType = i < 2 ? VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC : VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC;
		b[i].descriptorCount = 1;
		b[i].stageFlags = VK_SHADER_STAGE_VERTEX_BIT | VK_SHADER_STAGE_FRAGMENT_BIT | VK_SHADER_STAGE_COMPUTE_BIT;
	}
	memset(&dl, 0, sizeof dl);
	dl.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
	dl.bindingCount = 3;
	dl.pBindings = b;
	if (vkCreateDescriptorSetLayout(P.dev, &dl, NULL, &P.prog_layout) != VK_SUCCESS)
		return -1;
	CTIL_N(vk_record_set_layout)(P.prog_layout, &dl);
	ps[0].type = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC;
	ps[0].descriptorCount = 2;
	ps[1].type = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC;
	ps[1].descriptorCount = 1;
	memset(&pi, 0, sizeof pi);
	pi.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO;
	ps[0].descriptorCount *= P.up_n;
	ps[1].descriptorCount *= P.up_n;
	pi.maxSets = P.up_n;
	pi.poolSizeCount = 2;
	pi.pPoolSizes = ps;
	if (vkCreateDescriptorPool(P.dev, &pi, NULL, &P.dpool) != VK_SUCCESS)
		return -1;
	for (i = 0; i < P.up_n; i++) {
		memset(&ai, 0, sizeof ai);
		ai.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO;
		ai.descriptorPool = P.dpool;
		ai.descriptorSetCount = 1;
		ai.pSetLayouts = &P.prog_layout;
		if (vkAllocateDescriptorSets(P.dev, &ai, &P.prog_set[i]) != VK_SUCCESS)
			return -1;
		bi[0].buffer = bi[1].buffer = bi[2].buffer = P.up_buf[i];
		bi[0].offset = bi[1].offset = bi[2].offset = 0;
		bi[0].range = VP_BANK_BYTES < P.up_chunk ? VP_BANK_BYTES : P.up_chunk;
		bi[1].range = FP_BANK_BYTES < P.up_chunk ? FP_BANK_BYTES : P.up_chunk;
		bi[2].range = GCN_DATA_BYTES < P.up_chunk ? GCN_DATA_BYTES : P.up_chunk;
		memset(w, 0, sizeof w);
		w[0].sType = w[1].sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
		w[0].dstSet = w[1].dstSet = P.prog_set[i];
		w[0].descriptorCount = 2;
		w[0].descriptorType = VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER_DYNAMIC;
		w[0].pBufferInfo = bi;
		w[1].dstBinding = 2;
		w[1].descriptorCount = 1;
		w[1].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC;
		w[1].pBufferInfo = &bi[2];
		vkUpdateDescriptorSets(P.dev, 2, w, 0, NULL);
	}
	return 0;
}

uint32_t CTIL_N(host_vkp_shade_debug)(void)
{
	static int said;
	const char *v = CTIL_N(setting)("SHADE_DEBUG");
	char *end;
	unsigned long n;
	if (!v || !*v)
		return 0;
	n = strtoul(v, &end, 10);
	if (*end || n > 0xFFFFFFFFul) {
		if (!said)
			fprintf(stderr, "present: %s %s is not a number: the debug view is 0, none\n",
				CTIL_N(setting_said)("SHADE_DEBUG"), v);
		said = 1;
		return 0;
	}
	return (uint32_t)n;
}

/* the constant banks of the draws that follow: offsets into the upload buffer
   (multiples of minUniformBufferOffsetAlignment) */
void CTIL_N(host_vkp_bind_programs)(uint32_t vp_offset, uint32_t fp_offset)
{
	prog_offsets[0] = vp_offset;
	prog_offsets[1] = fp_offset;
	if (P.recording)
		bind_program_set(P.cb[P.slot], VK_PIPELINE_BIND_POINT_GRAPHICS, P.layout, prog_offsets, up_index(vp_offset));
}

/* a GCN draw's data from OFFSET (a multiple of minStorageBufferOffsetAlignment, at most
   UPLOAD_SIZE - GCN_DATA_BYTES) for the draws that follow */
void CTIL_N(host_vkp_bind_gcn)(uint32_t offset)
{
	prog_offsets[2] = offset;
	if (P.recording)
		bind_program_set(P.cb[P.slot], VK_PIPELINE_BIND_POINT_GRAPHICS, P.layout, prog_offsets, up_index(offset));
}

void CTIL_N(host_vkp_bind_vertex_buffer)(uint64_t command_buffer, uint32_t binding, uint64_t buffer,
	uint64_t offset, uint64_t size)
{
	VkBuffer buf = (VkBuffer)(uintptr_t)buffer;
	VkDeviceSize off = (VkDeviceSize)offset;
	VkDeviceSize sz = (VkDeviceSize)size;
	uint32_t k;
	if (!P.open || !command_buffer || !buf || binding >= 16)
		return;
	for (k = 0; k < P.up_n; k++) {
		if (buf == P.up_buf[k]) {
			if (off >= P.up_chunk)
				return;
			if (sz == 0 || sz > (VkDeviceSize)P.up_chunk - off)
				sz = (VkDeviceSize)P.up_chunk - off;
			break;
		}
	}
	if (P.cmd_bind_vb2)
		P.cmd_bind_vb2((VkCommandBuffer)(uintptr_t)command_buffer, binding, 1, &buf, &off,
			sz ? &sz : NULL, NULL);
	else
		vkCmdBindVertexBuffers((VkCommandBuffer)(uintptr_t)command_buffer, binding, 1, &buf, &off);
}

int32_t CTIL_N(host_vkp_open)(uint32_t width, uint32_t height, uint32_t mode)
{
	VkApplicationInfo app;
	VkInstanceCreateInfo ii;
	VkCommandPoolCreateInfo pi;
	VkCommandBufferAllocateInfo ai;
	VkFenceCreateInfo fi;
	VkPipelineLayoutCreateInfo li;
	const char *exts[8];
	uint32_t next = 0;
	VkResult r;

	uint32_t kind = mode & 3;

	if (P.open)
		return 0;
	memset(&P, 0, sizeof P);
	VKP_STATE_SYNC();
	memset(prog_offsets, 0, sizeof prog_offsets);
	prog_bound_valid = 0;
	P.width = width;
	P.height = height;
	P.fullscreen = (mode & 4) != 0;
	P.follow = (mode & 8) == 0;
	P.up_want_local = (mode & 16) != 0;
#ifdef PRESENT_WINDOW
	if (kind == 1 || (kind == 0 && CTIL_N(win_available)())) {
		uint32_t n = 0, i, w;
		const char *const *se;
#if CTIL_SCREENS > 1
		{
			/* the screens' layout for the display (docs/window.md, "Layout"): the multiplexer's windows placed
			   so, or the one window's picture arranged so */
			uint32_t d = CTIL_N(win_display_now)();
			struct ctil_win_layout l;
			const char *ask = CTIL_N(setting)("SCREENS");
			if (CTIL_N(win_layout_ask)(ask))
				fprintf(stderr, "window: --screens %s is none of native, row and column: the layout that "
					"fits the display best is taken\n", ask);
			CTIL_N(win_layout_pick)(d & 0xFFFF, d >> 16, &l);
			CTIL_N(win_layout_say)();
		}
#endif
		for (w = 0; w < CTIL_WIN_N; w++) {
			uint32_t ww = width, wh = height;
#if CTIL_SCREENS > 1
			CTIL_N(win_screen_size)(w, width, height, &ww, &wh);
#endif
			if (CTIL_N(win_open)(w, ww, wh, CTIL_WIN_OPEN_VULKAN | (P.fullscreen ? CTIL_WIN_OPEN_FULLSCREEN : 0))) {
				while (w--)
					CTIL_N(win_close)(w);
				return -2;
			}
		}
		se = CTIL_N(win_vk_extensions)(&n);
		for (i = 0; i < n && next < 8; i++)
			exts[next++] = se[i];
		P.window = 1;
		{
			const char *dump = CTIL_N(setting)("PRESENT_DUMP");
			if (dump)
				fprintf(stderr, "present: --dump-frames %s writes the frames of a headless "
					"run, and this one shows them in a window: none is written (give --headless)\n", dump);
		}
	}
#else
	if (kind == 1) {
		fprintf(stderr, "present: no window (built with no window host, XSPE_WINDOW_HOST=none)\n");
		return -2;
	}
	/* a display is there and a window is what the run asks for: this build has none to give */
	if (kind == 0 && (getenv("DISPLAY") != NULL || getenv("WAYLAND_DISPLAY") != NULL))
		return -5;
#endif
	memset(&app, 0, sizeof app);
	app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
	app.pApplicationName = CTIL_NAME;
	app.apiVersion = VK_API_VERSION_1_3;
	memset(&ii, 0, sizeof ii);
	ii.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
	ii.pApplicationInfo = &app;
	ii.enabledExtensionCount = next;
	ii.ppEnabledExtensionNames = exts;
	r = vkCreateInstance(&ii, NULL, &P.inst);
	if (r != VK_SUCCESS) {
		fail("vkCreateInstance", r);
		return -1;
	}
	if (pick_device())
		return -1;
#ifdef PRESENT_WINDOW
	if (P.window) {
		uint32_t w;
		for (w = 0; w < CTIL_WIN_N; w++)
			if (CTIL_N(win_vk_surface)(w, P.inst, &P.win[w].surface))
				return -2;
	}
#endif
	CTIL_N(vk_record_start)(CTIL_N(setting)("VK_PIPELINE_RECORDS"));
	if (make_device())
		return -1;
	memset(&pi, 0, sizeof pi);
	pi.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO;
	pi.flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
	pi.queueFamilyIndex = P.family;
	vkCreateCommandPool(P.dev, &pi, NULL, &P.pool);
	/* headless too: a frame records while the device runs the one before (host_vkp_frame_end) */
	P.in_flight = FRAMES_IN_FLIGHT;
	P.slot = 0;
	memset(&ai, 0, sizeof ai);
	ai.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO;
	ai.commandPool = P.pool;
	ai.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
	ai.commandBufferCount = FRAMES_IN_FLIGHT;
	vkAllocateCommandBuffers(P.dev, &ai, P.cb);
	memset(&fi, 0, sizeof fi);
	fi.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO;
	{
		uint32_t s;
		VkQueryPoolCreateInfo qi;
		memset(&qi, 0, sizeof qi);
		qi.sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO;
		qi.queryType = VK_QUERY_TYPE_OCCLUSION;
		qi.queryCount = QUERY_POOL_CAP;
		for (s = 0; s < FRAMES_IN_FLIGHT; s++) {
			vkCreateFence(P.dev, &fi, NULL, &P.fence[s]);
			if (vkCreateQueryPool(P.dev, &qi, NULL, &P.qpool[s]) == VK_SUCCESS)
				P.q_dirty[s] = 1;
		}
		vkCreateFence(P.dev, &fi, NULL, &P.one_shot_fence);
	}
	if (make_upload())
		return -1;
	{
		VkDescriptorSetLayout sets[2];
		memset(&li, 0, sizeof li);
		li.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO;
		if (make_texture_set_layout()) {
			fail("the texture set layout", VK_ERROR_INITIALIZATION_FAILED);
			return -1;
		}
		sets[0] = P.tex_layout;             /* set 0: textures (src/isel/rsxvktx.lisp) */
		if (make_program_set())
			return -1;
		sets[1] = P.prog_layout;            /* set 1: the programs' constants (src/present/program.lisp) */
		li.setLayoutCount = 2;
		li.pSetLayouts = sets;
		if (vkCreatePipelineLayout(P.dev, &li, NULL, &P.layout) != VK_SUCCESS)
			return -1;
		CTIL_N(vk_record_pipeline_layout)(P.layout, &li);
	}
	if (make_buffer(WRITEBACK_SIZE, VK_BUFFER_USAGE_TRANSFER_DST_BIT, &P.wb_buf, &P.wb_mem, &P.wb_ptr))
		return -1;
#ifdef PRESENT_WINDOW
	if (P.window) {
		const char *mode = CTIL_N(setting)("PRESENT_MODE");
		P.timing = CTIL_N(setting)("PRESENT_TIMING") != NULL;
		/* --present-mode fifo|mailbox|immediate: the present mode wanted at the start, as host-win-want's (the
		   description may want another later) */
		if (mode) {
			uint32_t m = !strcmp(mode, "mailbox") ? CTIL_WIN_MAILBOX : !strcmp(mode, "immediate") ? CTIL_WIN_IMMEDIATE
				   : CTIL_WIN_FIFO, k;
			for (k = 0; k < CTIL_WIN_N; k++)
				CTIL_N(win).want[CTIL_WIN_WANT_PRESENT][k] = m;
		}
		if (make_swapchains() || show_start())
			return -1;
	} else
#endif
	{
		if (make_image(&P.out, width, height, VK_FORMAT_R8G8B8A8_UNORM,
			    VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT))
			return -1;
		if (make_buffer((VkDeviceSize)width * height * 4, VK_BUFFER_USAGE_TRANSFER_DST_BIT, &P.read_buf,
			    &P.read_mem, &P.read_ptr))
			return -1;
		memset(P.read_ptr, 0, (size_t)width * height * 4);
		P.out.layout = VK_IMAGE_LAYOUT_UNDEFINED;
		P.frame_dump = CTIL_N(setting)("PRESENT_DUMP") != NULL ? 1u : 0u;
	}
	P.open = 1;
	CTIL_N(vk_retire_sampler_fn) = retire_or_destroy_sampler;
	CTIL_N(vk_retire_image_view_fn) = retire_or_destroy_image_view;
	CTIL_N(vk_flush_barriers_fn) = flush_img_barriers;
	{
		const char *wb = CTIL_N(setting)("VK_SYNC_WRITEBACK");
		P.sync_wb = (wb && strcmp(wb, "0") != 0) ? 1u : 0u;
	}
	return 0;
}

void CTIL_N(host_vkp_close)(void)
{
	uint32_t i;
	if (!P.open)
		return;
	if (P.no_format > 1)
		fprintf(stderr, "present: %u render targets of format 0 asked for in all, none made\n",
			(unsigned)P.no_format);
#ifdef PRESENT_WINDOW
	show_stop();
#endif
	device_wait_idle();
	CTIL_N(vk_retire_sampler_fn) = NULL;
	CTIL_N(vk_retire_image_view_fn) = NULL;
	CTIL_N(vk_flush_barriers_fn) = NULL;
	P.pending_img_barrier_n = 0u;
	P.pending_barrier_cb = VK_NULL_HANDLE;
	for (i = 0; i < FRAMES_IN_FLIGHT; i++) {
		drain_retire(i);
		free(P.retire_views[i]);
		free(P.retire_samplers[i]);
		P.retire_views[i] = NULL;
		P.retire_samplers[i] = NULL;
		P.cap_retire_views[i] = 0;
		P.cap_retire_samplers[i] = 0;
	}
	for (i = 0; i < P.nimg; i++)
		destroy_image(&P.img[i]);
	destroy_image(&P.out);
	if (P.read_buf) {
		vkDestroyBuffer(P.dev, P.read_buf, NULL);
		vkFreeMemory(P.dev, P.read_mem, NULL);
	}
	for (i = 0; i < P.up_n; i++) {
		vkDestroyBuffer(P.dev, P.up_buf[i], NULL);
		vkFreeMemory(P.dev, P.up_mem[i], NULL);
	}
	P.up_n = 0;
	free(P.tex_cpu_buf);
	P.tex_cpu_buf = NULL;
	P.tex_cpu_cap = 0;
	P.tex_cpu_base = 0;
	P.tex_cpu_len = 0;
#ifdef VK_EXT_external_memory_host
	for (i = 0; i < (uint32_t)(sizeof P.host_bufs / sizeof P.host_bufs[0]); i++) {
		if (P.host_bufs[i].buf)
			vkDestroyBuffer(P.dev, P.host_bufs[i].buf, NULL);
		if (P.host_bufs[i].mem)
			vkFreeMemory(P.dev, P.host_bufs[i].mem, NULL);
		P.host_bufs[i].buf = VK_NULL_HANDLE;
		P.host_bufs[i].mem = VK_NULL_HANDLE;
		P.host_bufs[i].size = 0;
	}
#endif
	vkDestroyBuffer(P.dev, P.wb_buf, NULL);
	vkFreeMemory(P.dev, P.wb_mem, NULL);
	if (P.recs_buf) {
		vkDestroyBuffer(P.dev, P.recs_buf, NULL);
		vkFreeMemory(P.dev, P.recs_mem, NULL);
		P.recs_buf = VK_NULL_HANDLE;
		P.recs_mem = VK_NULL_HANDLE;
		P.recs_ptr = NULL;
	}
	destroy_image(&P.raster);
	for (i = 0; i < P.nraster_pipes; i++)
		vkDestroyPipeline(P.dev, P.raster_pipes[i], NULL);
	if (P.comp_layout) {
		vkDestroyPipelineLayout(P.dev, P.comp_layout, NULL);
		for (i = 0; i < FRAMES_IN_FLIGHT; i++)
			if (P.comp_pool[i])
				vkDestroyDescriptorPool(P.dev, P.comp_pool[i], NULL);
		vkDestroyDescriptorSetLayout(P.dev, P.comp_set_layout, NULL);
	}
	if (P.raster_layout) {
		vkDestroyPipelineLayout(P.dev, P.raster_layout, NULL);
		vkDestroyDescriptorPool(P.dev, P.raster_pool, NULL);
		vkDestroyDescriptorSetLayout(P.dev, P.raster_set_layout, NULL);
	}
	vkDestroyPipelineLayout(P.dev, P.layout, NULL);
	vkDestroyDescriptorPool(P.dev, P.dpool, NULL);
	vkDestroyDescriptorSetLayout(P.dev, P.prog_layout, NULL);
	for (i = 0; i < FRAMES_IN_FLIGHT; i++)
		if (P.tex_pool[i])
			vkDestroyDescriptorPool(P.dev, P.tex_pool[i], NULL);
	if (P.tex_layout)
		vkDestroyDescriptorSetLayout(P.dev, P.tex_layout, NULL);
	for (i = 0; i < FRAMES_IN_FLIGHT; i++) {
		if (P.qpool[i])
			vkDestroyQueryPool(P.dev, P.qpool[i], NULL);
		if (P.fence[i])
			vkDestroyFence(P.dev, P.fence[i], NULL);
	}
	if (P.one_shot_fence)
		vkDestroyFence(P.dev, P.one_shot_fence, NULL);
	vkDestroyCommandPool(P.dev, P.pool, NULL);
#ifdef PRESENT_WINDOW
	if (P.window) {
		uint32_t w, k;
		if (P.timing && P.t_n)
			fprintf(stderr, "present: %s: %llu frames presented, the frame's end to the present's return %llu us "
				"on average, %llu us at most; %llu skipped (no image free)\n",
				P.direct ? "direct" : "copied", (unsigned long long)P.t_n,
				(unsigned long long)(P.t_sum / P.t_n), (unsigned long long)P.t_max,
				(unsigned long long)P.skipped);
		if (P.show_pool) {
			vkDestroyFence(P.dev, P.show_fence, NULL);
			vkDestroyCommandPool(P.dev, P.show_pool, NULL);
			P.show_pool = VK_NULL_HANDLE;
		}
		for (w = 0; w < CTIL_WIN_N; w++) {
			struct swin *sw = &P.win[w];
			destroy_image(&sw->show);
			if (sw->acquired)
				vkDestroyFence(P.dev, sw->acquired, NULL);
			for (k = 0; k < 8; k++)
				if (sw->rendered[k])
					vkDestroySemaphore(P.dev, sw->rendered[k], NULL);
			for (k = 0; k < FRAMES_IN_FLIGHT; k++)
				if (sw->acquired_sem[k])
					vkDestroySemaphore(P.dev, sw->acquired_sem[k], NULL);
			vkDestroySwapchainKHR(P.dev, sw->swapchain, NULL);
		}
	}
#endif
	pipe_cache_close();
	vkDestroyDevice(P.dev, NULL);
	CTIL_N(vk_record_stop)();
	CTIL_N(vk_device) = VK_NULL_HANDLE;
#ifdef PRESENT_WINDOW
	if (P.window) {
		uint32_t w;
		for (w = 0; w < CTIL_WIN_N; w++) {
			vkDestroySurfaceKHR(P.inst, P.win[w].surface, NULL);
			CTIL_N(win_close)(w);
		}
	}
#endif
	vkDestroyInstance(P.inst, NULL);
	memset(&P, 0, sizeof P);
	VKP_STATE_SYNC();
}

uint64_t CTIL_N(host_vkp_device)(void)
{
	return (uint64_t)(uintptr_t)P.dev;
}

uint64_t CTIL_N(host_vkp_pipeline_layout)(void)
{
	return (uint64_t)(uintptr_t)P.layout;
}

int32_t CTIL_N(host_vkp_poll)(void)
{
#ifdef PRESENT_WINDOW
	if (P.window) {
		uint32_t w, closed = 0;
		CTIL_N(win_pump)();
		/* any window's close ends the run (docs/window.md, "Several screens") */
		for (w = 0; w < CTIL_WIN_N; w++)
			closed |= CTIL_N(host_win_get)(w, CTIL_WIN_GET_FLAGS) & CTIL_WIN_CLOSE;
		return closed != 0;
	}
#endif
	return 0;
}

/* the window's title, a character a call: 0 ends it and the window takes it at its next pump (the window state's,
 * host_win_title: in place, no copy here); without a window it is dropped */
void CTIL_N(host_vkp_title)(uint32_t c)
{
#ifdef PRESENT_WINDOW
	if (P.window) {
		uint32_t w;
		for (w = 0; w < CTIL_WIN_N; w++)
			CTIL_N(host_win_title)(w, c);
	}
#else
	(void)c;
#endif
}

/* the console's output mode is WIDTH x HEIGHT: a window whose size follows it (no --width/--height, not full
 * screen) takes that size, or the largest of its shape that fits its display's usable area */
void CTIL_N(host_vkp_video_mode)(uint32_t width, uint32_t height)
{
#ifdef PRESENT_WINDOW
	/* a machine of several screens keeps its windows' layout: their sizes are the screens', not the mode's */
	if (CTIL_SCREENS == 1 && P.window && P.follow && !P.fullscreen && width > 0 && height > 0)
		CTIL_N(host_win_want)(0, CTIL_WIN_WANT_FIT, (width & 0xFFFF) | (height & 0xFFFF) << 16);
#else
	(void)width;
	(void)height;
#endif
}

/* the shown image's size now, width + 65536 * height: the window's in pixels, or the offscreen image's */
uint32_t CTIL_N(host_vkp_surface_size)(void)
{
	uint32_t w = P.width, h = P.height;
#ifdef PRESENT_WINDOW
	if (P.window)
		win_pixel_size(0, &w, &h);
#endif
	return (w & 0xFFFF) | (h & 0xFFFF) << 16;
}

/* the frames shown from now on fill X, Y, W x H of the shown image (the rest black); W 0: all of it, as a
 * rectangle that does not fit the image is */
void CTIL_N(host_vkp_show_rect)(uint32_t x, uint32_t y, uint32_t w, uint32_t h)
{
	P.show_x = x;
	P.show_y = y;
	P.show_w = w;
	P.show_h = h;
}

/* the checkout's commit, from the header cmake/commit.cmake makes at each build of the binary; a binary built
 * without it (a test's) has none to say */
#if defined(__has_include)
#if __has_include("xspe_commit.h")
#include "xspe_commit.h"
#endif
#endif
#ifndef XSPE_COMMIT
#define XSPE_COMMIT "no commit"
#endif

/* a fact to the title being written: WHICH 1 the Vulkan device's name (before a device: "no device"), 2 the
 * checkout's commit; another is a "?" */
void CTIL_N(host_vkp_title_fact)(uint32_t which)
{
	VkPhysicalDeviceProperties pp;
	const char *s = "?";

	if (which == 1) {
		s = "no device";
		if (P.pd) {
			vkGetPhysicalDeviceProperties(P.pd, &pp);
			s = pp.deviceName;
		}
	} else if (which == 2) {
		s = XSPE_COMMIT;
	}
	for (; *s; ++s)
		CTIL_N(host_vkp_title)((uint32_t)(unsigned char)*s);
}

/* ---- render targets ---------------------------------------------------------------------- */

/* the lowest free image number (a freed image's, or the next new one), of a new generation: every image gets its
   number here, so a cache that keeps something of an image by its number tells it from the next one with
   host_vkp_image_gen */
static uint32_t free_slot(void)
{
	uint32_t i;
	for (i = 0; i < P.nimg; i++)
		if (!P.img[i].image)
			break;
	if (i < MAX_IMAGES)
		P.img_gen[i]++;
	return i;
}

uint32_t CTIL_N(host_vkp_image_layers)(uint32_t width, uint32_t height, uint32_t format, uint32_t layers)
{
	struct target *t;
	VkCommandBuffer cb;
	VkImageUsageFlags usage = VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT;
	uint32_t slot = free_slot();
	if (!P.open || slot >= MAX_IMAGES || width == 0 || height == 0)
		return 0;
	if (layers == 0)
		layers = 1;
	if (format == VK_FORMAT_UNDEFINED) {
		/* a surface format with no Vulkan format under the build's limits */
		if (P.no_format++ == 0)
			fprintf(stderr, "present: render target %ux%u of format 0 (VK_FORMAT_UNDEFINED): its surface "
				"format has no Vulkan format under this build's limits; not made\n",
				(unsigned)width, (unsigned)height);
		return 0;
	}
	usage |= VK_IMAGE_USAGE_SAMPLED_BIT;
	usage |= is_depth(format) ? VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT : VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
	if (P.local_read && !is_depth(format))
		usage |= VK_IMAGE_USAGE_INPUT_ATTACHMENT_BIT;   /* read in place (set 0 binding 20) */
	if (storage_ok(format))
		usage |= VK_IMAGE_USAGE_STORAGE_BIT;     /* a compute program may store to it */
	t = &P.img[slot];
	if (make_layered_image(t, width, height, format, layers, usage)) {
		destroy_image(t);
		return 0;
	}
	{
		VkImageSubresourceRange range;
		memset(&range, 0, sizeof range);
		range.aspectMask = aspects(format);
		range.levelCount = 1;
		range.layerCount = layers;
		cb = (VkCommandBuffer)(uintptr_t)CTIL_N(host_vkp_frame_begin)();
		if (!cb) {
			destroy_image(t);
			return 0;
		}
		barrier(cb, t->image, format, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
		flush_img_barriers(cb);
		if (is_depth(format)) {
			VkClearDepthStencilValue dz;
			dz.depth = 1.0f;
			dz.stencil = 0;
			vkCmdClearDepthStencilImage(cb, t->image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &dz, 1, &range);
		} else {
			VkClearColorValue zero;
			memset(&zero, 0, sizeof zero);
			vkCmdClearColorImage(cb, t->image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &zero, 1, &range);
		}
		barrier(cb, t->image, format, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, attachment_layout(format));
	}
	t->layout = attachment_layout(format);
	t->levels = t->extent = 1;
	if (slot == P.nimg)
		P.nimg++;
	return slot + 1;
}

uint32_t CTIL_N(host_vkp_image)(uint32_t width, uint32_t height, uint32_t format)
{
	return CTIL_N(host_vkp_image_layers)(width, height, format, 1);
}

uint64_t CTIL_N(host_vkp_image_view)(uint32_t image)
{
	if (!P.open || image == 0 || image > P.nimg)
		return 0;
	return (uint64_t)(uintptr_t)P.img[image - 1].view;
}

uint64_t CTIL_N(host_vkp_image_layer_view)(uint32_t image, uint32_t layer)
{
	struct target *t;
	VkImageViewCreateInfo vi;
	VkResult r;
	if (!P.open || image == 0 || image > P.nimg || !P.img[image - 1].image)
		return 0;
	t = &P.img[image - 1];
	if (layer >= t->layers)
		return 0;
	if (layer == 0 && t->layers <= 1)
		return (uint64_t)(uintptr_t)t->view;
	if (!t->layer_views) {
		t->layer_views = (VkImageView *)calloc(t->layers, sizeof(VkImageView));
		if (!t->layer_views)
			return 0;
	}
	if (t->layer_views[layer])
		return (uint64_t)(uintptr_t)t->layer_views[layer];
	memset(&vi, 0, sizeof vi);
	vi.sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO;
	vi.image = t->image;
	vi.viewType = VK_IMAGE_VIEW_TYPE_2D;
	vi.format = (VkFormat)t->format;
	vi.subresourceRange.aspectMask = aspects(t->format);
	vi.subresourceRange.levelCount = 1;
	vi.subresourceRange.baseArrayLayer = layer;
	vi.subresourceRange.layerCount = 1;
	r = vkCreateImageView(P.dev, &vi, NULL, &t->layer_views[layer]);
	if (r != VK_SUCCESS) {
		fail("vkCreateImageView(layer)", r);
		return 0;
	}
	return (uint64_t)(uintptr_t)t->layer_views[layer];
}

/* ---- the upload buffer -------------------------------------------------------------------- */

/* the buffer of the upload space's chunk K (its offsets K x chunk ... (K + 1) x chunk - 1) */
uint64_t CTIL_N(host_vkp_upload_buffer)(uint32_t k)
{
	return k < P.up_n ? (uint64_t)(uintptr_t)P.up_buf[k] : 0;
}

#ifndef CTIL_HOST_BODY_HOST_VKP_UPLOAD_SIZE
uint32_t CTIL_N(host_vkp_upload_size)(void)
{
	return UPLOAD_SIZE;
}
#endif

uint32_t CTIL_N(host_vkp_in_flight)(void)
{
	return P.open ? P.in_flight : 1u;
}

/* the bytes of a chunk of the upload space (UPLOAD_SIZE when it is one allocation) */
#ifndef CTIL_HOST_BODY_HOST_VKP_UPLOAD_CHUNK
uint32_t CTIL_N(host_vkp_upload_chunk)(void)
{
	return P.up_chunk;
}
#endif

/* 1 when the upload buffer's memory type has VK_MEMORY_PROPERTY_HOST_CACHED_BIT, else 0 */
#ifndef CTIL_HOST_BODY_HOST_VKP_UPLOAD_CACHED
uint32_t CTIL_N(host_vkp_upload_cached)(void)
{
	return P.up_cached;
}
#endif

/* 1 when a DEVICE_LOCAL | HOST_VISIBLE | HOST_COHERENT heap >= 16 x UPLOAD_SIZE is available (ReBAR/UMA) */
uint32_t CTIL_N(host_vkp_vram_visible)(void)
{
	return P.open ? P.vram_visible : 0u;
}

/* 1 when VK_EXT_host_image_copy is enabled on the active device */
uint32_t CTIL_N(host_vkp_host_image_copy)(void)
{
	return P.open ? P.host_image_copy : 0u;
}

/* 1 when VkPhysicalDeviceFeatures.textureCompressionASTC_LDR is enabled on the active device */
uint32_t CTIL_N(host_vkp_astc_ldr)(void)
{
	return P.open ? (uint32_t)P.tex_astc_ldr : 0u;
}

/* minImportedHostPointerAlignment in bytes when VK_EXT_external_memory_host is active, else 0 */
uint32_t CTIL_N(host_vkp_host_mem_import_align)(void)
{
	return (P.open && P.ext_mem_host) ? (uint32_t)P.ext_mem_host_align : 0u;
}

/* Import aligned host pointer range [ptr, ptr+size) as a VkBuffer via VK_EXT_external_memory_host.
   Returns buffer handle (non-zero) on success, or 0 cleanly when unsupported or unaligned. */
uint64_t CTIL_N(host_vkp_import_host_buffer)(uint64_t ptr, uint64_t size)
{
#ifdef VK_EXT_external_memory_host
	uint32_t slot, nslots = (uint32_t)(sizeof P.host_bufs / sizeof P.host_bufs[0]);
	uint32_t mask, best = UINT32_MAX, i;
	VkMemoryHostPointerPropertiesEXT hp;
	VkExternalMemoryBufferCreateInfo eb;
	VkBufferCreateInfo bi;
	VkMemoryRequirements mr;
	VkPhysicalDeviceMemoryProperties mp;
	VkImportMemoryHostPointerInfoEXT ip;
	VkMemoryAllocateInfo ai;
	VkBuffer buf = VK_NULL_HANDLE;
	VkDeviceMemory mem = VK_NULL_HANDLE;
	VkMemoryPropertyFlags want = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;

	if (!P.open || !P.ext_mem_host || !P.ext_mem_host_align || !P.get_mem_host_props || !ptr || !size)
		return 0;
	if ((ptr & (P.ext_mem_host_align - 1u)) != 0 || (size & (P.ext_mem_host_align - 1u)) != 0)
		return 0;

	for (slot = 0; slot < nslots; slot++)
		if (!P.host_bufs[slot].buf)
			break;
	if (slot >= nslots)
		return 0;

	memset(&hp, 0, sizeof hp);
	hp.sType = VK_STRUCTURE_TYPE_MEMORY_HOST_POINTER_PROPERTIES_EXT;
	if (P.get_mem_host_props(P.dev, VK_EXTERNAL_MEMORY_HANDLE_TYPE_HOST_ALLOCATION_BIT_EXT,
	                         (const void *)(uintptr_t)ptr, &hp) != VK_SUCCESS || !hp.memoryTypeBits)
		return 0;

	memset(&eb, 0, sizeof eb);
	eb.sType = VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_BUFFER_CREATE_INFO;
	eb.handleTypes = VK_EXTERNAL_MEMORY_HANDLE_TYPE_HOST_ALLOCATION_BIT_EXT;

	memset(&bi, 0, sizeof bi);
	bi.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO;
	bi.pNext = &eb;
	bi.size = size;
	bi.usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT |
	           VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_VERTEX_BUFFER_BIT |
	           VK_BUFFER_USAGE_INDEX_BUFFER_BIT | VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT;
	bi.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
	if (vkCreateBuffer(P.dev, &bi, NULL, &buf) != VK_SUCCESS)
		return 0;

	vkGetBufferMemoryRequirements(P.dev, buf, &mr);
	mask = mr.memoryTypeBits & hp.memoryTypeBits;
	if (!mask) {
		vkDestroyBuffer(P.dev, buf, NULL);
		return 0;
	}

	vkGetPhysicalDeviceMemoryProperties(P.pd, &mp);
	for (i = 0; i < mp.memoryTypeCount; i++) {
		if ((mask & (1u << i)) && (mp.memoryTypes[i].propertyFlags & want) == want) {
			best = i;
			break;
		}
	}
	if (best == UINT32_MAX) {
		for (i = 0; i < mp.memoryTypeCount; i++) {
			if (mask & (1u << i)) {
				best = i;
				break;
			}
		}
	}
	if (best == UINT32_MAX) {
		vkDestroyBuffer(P.dev, buf, NULL);
		return 0;
	}

	memset(&ip, 0, sizeof ip);
	ip.sType = VK_STRUCTURE_TYPE_IMPORT_MEMORY_HOST_POINTER_INFO_EXT;
	ip.handleType = VK_EXTERNAL_MEMORY_HANDLE_TYPE_HOST_ALLOCATION_BIT_EXT;
	ip.pHostPointer = (void *)(uintptr_t)ptr;

	memset(&ai, 0, sizeof ai);
	ai.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
	ai.pNext = &ip;
	ai.allocationSize = size;
	ai.memoryTypeIndex = best;
	if (vkAllocateMemory(P.dev, &ai, NULL, &mem) != VK_SUCCESS) {
		vkDestroyBuffer(P.dev, buf, NULL);
		return 0;
	}
	if (vkBindBufferMemory(P.dev, buf, mem, 0) != VK_SUCCESS) {
		vkFreeMemory(P.dev, mem, NULL);
		vkDestroyBuffer(P.dev, buf, NULL);
		return 0;
	}

	P.host_bufs[slot].buf = buf;
	P.host_bufs[slot].mem = mem;
	P.host_bufs[slot].size = size;
	return (uint64_t)(uintptr_t)buf;
#else
	(void)ptr;
	(void)size;
	return 0;
#endif
}

/* Free a VkBuffer + VkDeviceMemory previously returned by host_vkp_import_host_buffer. */
void CTIL_N(host_vkp_free_imported_buffer)(uint64_t handle)
{
#ifdef VK_EXT_external_memory_host
	uint32_t i, nslots = (uint32_t)(sizeof P.host_bufs / sizeof P.host_bufs[0]);
	VkBuffer target = (VkBuffer)(uintptr_t)handle;
	if (!P.open || !handle)
		return;
	for (i = 0; i < nslots; i++) {
		if (P.host_bufs[i].buf == target) {
			vkDestroyBuffer(P.dev, P.host_bufs[i].buf, NULL);
			if (P.host_bufs[i].mem)
				vkFreeMemory(P.dev, P.host_bufs[i].mem, NULL);
			P.host_bufs[i].buf = VK_NULL_HANDLE;
			P.host_bufs[i].mem = VK_NULL_HANDLE;
			P.host_bufs[i].size = 0;
			return;
		}
	}
#else
	(void)handle;
#endif
}

uint32_t CTIL_N(host_vkp_present_direct)(void)
{
	return (P.open && P.window && P.direct) ? 1u : 0u;
}

void CTIL_N(host_vkp_set_present_direct)(uint32_t on)
{
	P.use_direct = on ? 1u : 0u;
}

uint32_t CTIL_N(host_vkp_frame_dump)(void)
{
	return P.open ? P.frame_dump : 0u;
}

uint32_t CTIL_N(host_vkp_sync_writeback)(void)
{
	return P.open ? P.sync_wb : 0u;
}

void CTIL_N(host_vkp_set_frame_dump)(uint32_t on)
{
	P.frame_dump = on ? 1u : 0u;
}

uint64_t CTIL_N(host_vkp_now_ns)(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

/* what the device can do with FORMAT (a VkFormat) in optimal tiling: bit 0
   depth/stencil attachment, 1 colour attachment, 2 sampled, 3 transfer
   source, 4 transfer destination, 5 storage image; 0 when no device is open */
uint32_t CTIL_N(host_vkp_format_features)(uint32_t format)
{
	VkFormatProperties fp;
	VkFormatFeatureFlags f;
	if (!P.open)
		return 0;
	if ((format >= VK_FORMAT_BC1_RGB_UNORM_BLOCK && format <= VK_FORMAT_BC7_SRGB_BLOCK && !P.tex_bc) ||
	    (format >= VK_FORMAT_ETC2_R8G8B8_UNORM_BLOCK && format <= VK_FORMAT_EAC_R11G11_SNORM_BLOCK && !P.tex_etc2) ||
	    (format >= VK_FORMAT_ASTC_4x4_UNORM_BLOCK && format <= VK_FORMAT_ASTC_12x12_SRGB_BLOCK && !P.tex_astc_ldr))
		return 0;
	vkGetPhysicalDeviceFormatProperties(P.pd, (VkFormat)format, &fp);
	f = fp.optimalTilingFeatures;
	return ((f & VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT) ? 1u : 0u)
		| ((f & VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT) ? 2u : 0u)
		| ((f & VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT) ? 4u : 0u)
		| ((f & VK_FORMAT_FEATURE_TRANSFER_SRC_BIT) ? 8u : 0u)
		| ((f & VK_FORMAT_FEATURE_TRANSFER_DST_BIT) ? 16u : 0u)
		| ((f & VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT) ? 32u : 0u)
		| ((f & VK_FORMAT_FEATURE_BLIT_SRC_BIT) ? 64u : 0u)
		| ((f & VK_FORMAT_FEATURE_BLIT_DST_BIT) ? 128u : 0u);
}

/* 1 when KEY is off on this device (a driver table line, --vk-off), else 0 */
uint32_t CTIL_N(host_vkp_key_off)(const char *key)
{
	char kbuf[256];
	return key_off(ctil_kit_name(key, kbuf, sizeof kbuf)) ? 1u : 0u;
}

/* a line on stderr: what depends on the device (the GPU tests compare stdout) */
void CTIL_N(host_vkp_say)(const char *s)
{
	char sbuf[1024];
	fprintf(stderr, "%s\n", ctil_kit_str(s, sbuf, sizeof sbuf));
}

/* which depth/stencil formats the device can attach, one line on stderr */
void CTIL_N(host_vkp_say_depth_formats)(void)
{
	static const struct { VkFormat f; const char *name; } d[] = {
		{ VK_FORMAT_D24_UNORM_S8_UINT, "D24_UNORM_S8_UINT" }, { VK_FORMAT_D32_SFLOAT_S8_UINT, "D32_SFLOAT_S8_UINT" },
		{ VK_FORMAT_X8_D24_UNORM_PACK32, "X8_D24_UNORM_PACK32" }, { VK_FORMAT_D32_SFLOAT, "D32_SFLOAT" },
		{ VK_FORMAT_D16_UNORM, "D16_UNORM" },
	};
	size_t i;
	fprintf(stderr, "present: depth/stencil formats the device has:");
	for (i = 0; i < sizeof d / sizeof d[0]; i++)
		fprintf(stderr, " %s %s", d[i].name, (CTIL_N(host_vkp_format_features)(d[i].f) & 1) ? "yes" : "no");
	fprintf(stderr, "\n");
}

void CTIL_N(host_vkp_put8)(uint32_t offset, uint32_t value)
{
	uint8_t *q = up_at(offset, 1);
	if (q)
		*q = (uint8_t)value;
}

void CTIL_N(host_vkp_put16)(uint32_t offset, uint32_t value)
{
	uint16_t v = (uint16_t)value;
	uint8_t *q = up_at(offset, 2);
	if (q)
		memcpy(q, &v, 2);
}

void CTIL_N(host_vkp_put32)(uint32_t offset, uint32_t value)
{
	uint8_t *q = up_at(offset, 4);
	if (q)
		memcpy(q, &value, 4);
}

void CTIL_N(host_vkp_put64)(uint32_t offset, uint64_t value)
{
	uint8_t *q = up_at(offset, 8);
	if (q)
		memcpy(q, &value, 8);
}

uint64_t CTIL_N(host_vkp_up_get64)(uint32_t offset)
{
	uint64_t v = 0;
	uint8_t *q = up_at(offset, 8);
	if (q)
		memcpy(&v, q, 8);
	return v;
}

/* COUNT of the 256 WORDS from word FROM at OFFSET: a parameter block or its bulk data in one copy */
void CTIL_N(host_vkp_put_words)(uint32_t offset, const uint32_t *words, uint32_t from, uint32_t count)
{
	uint8_t *q;
	if (from > 256 || count > 256 - from)
		return;
	q = up_at(offset, count * 4);
	if (q)
		memcpy(q, words + from, (size_t)count * 4);
}

/* COUNT 32-bit words of WORDS (up to PUT_SPAN_MAX, e.g. gsm-mem's 1048576 words or +PUT-SPAN-WORDS+)
   from word FROM into the upload buffer at OFFSET: bulk data or GS pages in one copy */
#define PUT_SPAN_MAX 1048576u
void CTIL_N(host_vkp_put_span)(uint32_t offset, const uint32_t *words, uint32_t from, uint32_t count)
{
	uint8_t *q;
	if (count == 0 || from > PUT_SPAN_MAX || count > PUT_SPAN_MAX - from)
		return;
	q = up_at(offset, count * 4);
	if (q)
		memcpy(q, words + from, (size_t)count * 4);
}

void CTIL_N(host_vkp_put_pages)(uint32_t offset, const uint32_t *words, uint32_t from, uint32_t count)
{
	CTIL_N(host_vkp_put_span)(offset, words, from, count);
}

/* COUNT 64-bit words of WORDS, a span of PUT_SPAN64_WORDS (hosts.lisp's +PUT-SPAN64-WORDS+), from word FROM
   into the upload buffer at OFFSET, each its low 32 bits first (the host is little-endian, as the device's
   words are): a GS transfer's words in one copy */
#define PUT_SPAN64_WORDS 524288u
void CTIL_N(host_vkp_put_span64)(uint32_t offset, const uint64_t *words, uint32_t from, uint32_t count)
{
	uint8_t *q;
	if (from > PUT_SPAN64_WORDS || count > PUT_SPAN64_WORDS - from)
		return;
	q = up_at(offset, count * 8);
	if (q)
		memcpy(q, words + from, (size_t)count * 8);
}

/* ---- frames --------------------------------------------------------------------------------- */

uint64_t CTIL_N(host_vkp_frame_begin)(void)
{
	VkCommandBufferBeginInfo bi;
	VkMemoryBarrier mb;
	uint32_t s = P.slot;
	if (!P.open)
		return 0;
	if (P.recording)
		return (uint64_t)(uintptr_t)P.cb[s];
	if (P.submitted[s]) {
		vkWaitForFences(P.dev, 1, &P.fence[s], VK_TRUE, UINT64_MAX);
		vkResetFences(P.dev, 1, &P.fence[s]);
		P.submitted[s] = 0;
		slot_done(s);
	}
	/* a picture copied in a frame whose submission failed: its hash 0, so the others keep their places */
	if (P.hash_px[s]) {
		hash_push(0);
		P.hash_px[s] = 0;
	}
	/* this slot's previous frame's descriptor sets are free again */
	if (P.tex_pool[s])
		vkResetDescriptorPool(P.dev, P.tex_pool[s], 0);
	if (P.comp_pool[s]) {
		vkResetDescriptorPool(P.dev, P.comp_pool[s], 0);
		P.comp_sets[s] = 0;
	}
	vkResetCommandBuffer(P.cb[s], 0);
	memset(&bi, 0, sizeof bi);
	bi.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
	bi.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
	vkBeginCommandBuffer(P.cb[s], &bi);
	CTIL_N(vk_cmd_state_reset)((uint64_t)(uintptr_t)P.cb[s]);
	P.pending_img_barrier_n = 0u;
	P.pending_barrier_cb = VK_NULL_HANDLE;
	P.pending_barrier_src_stage = 0;
	P.pending_barrier_dst_stage = 0;
	prog_bound_valid = 0;
	if (P.qpool[s]) {
		if (P.q_used[s] > 0) {
			P.q_used[s] = 0;
			P.q_base[s] = 0;
			P.q_dirty[s] = 1;
		}
		if (P.q_dirty[s]) {
			vkCmdResetQueryPool(P.cb[s], P.qpool[s], 0, QUERY_POOL_CAP);
			P.q_dirty[s] = 0;
		}
	}
	{
		VkPipelineStageFlags src_stage = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT
			| VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT
			| VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT | VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT
			| VK_PIPELINE_STAGE_TRANSFER_BIT;
		VkPipelineStageFlags dst_stage = src_stage | VK_PIPELINE_STAGE_VERTEX_INPUT_BIT
			| VK_PIPELINE_STAGE_VERTEX_SHADER_BIT;
		memset(&mb, 0, sizeof mb);
		mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
		mb.srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT
			| VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT
			| VK_ACCESS_SHADER_WRITE_BIT | VK_ACCESS_TRANSFER_WRITE_BIT;
		mb.dstAccessMask = VK_ACCESS_COLOR_ATTACHMENT_READ_BIT | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT
			| VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT | VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT
			| VK_ACCESS_INPUT_ATTACHMENT_READ_BIT | VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT
			| VK_ACCESS_TRANSFER_READ_BIT | VK_ACCESS_TRANSFER_WRITE_BIT
			| VK_ACCESS_VERTEX_ATTRIBUTE_READ_BIT | VK_ACCESS_INDEX_READ_BIT | VK_ACCESS_UNIFORM_READ_BIT;
		vkCmdPipelineBarrier(P.cb[s], src_stage, dst_stage, 0, 1, &mb, 0, NULL, 0, NULL);
	}
	P.recording = 1;
	return (uint64_t)(uintptr_t)P.cb[s];
}

void CTIL_N(host_vkp_pass_barrier)(void)
{
	VkMemoryBarrier mb;
	VkPipelineStageFlags src_stage, dst_stage;
	if (!P.recording)
		return;
	flush_img_barriers(P.cb[P.slot]);
	src_stage = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT
		| VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT
		| VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT | VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT
		| VK_PIPELINE_STAGE_TRANSFER_BIT;
	dst_stage = src_stage | VK_PIPELINE_STAGE_VERTEX_INPUT_BIT | VK_PIPELINE_STAGE_VERTEX_SHADER_BIT;
	memset(&mb, 0, sizeof mb);
	mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
	mb.srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT
		| VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT
		| VK_ACCESS_SHADER_WRITE_BIT | VK_ACCESS_TRANSFER_WRITE_BIT;
	mb.dstAccessMask = VK_ACCESS_COLOR_ATTACHMENT_READ_BIT | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT
		| VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT | VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT
		| VK_ACCESS_INPUT_ATTACHMENT_READ_BIT | VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT
		| VK_ACCESS_TRANSFER_READ_BIT | VK_ACCESS_TRANSFER_WRITE_BIT
		| VK_ACCESS_VERTEX_ATTRIBUTE_READ_BIT | VK_ACCESS_INDEX_READ_BIT | VK_ACCESS_UNIFORM_READ_BIT;
	vkCmdPipelineBarrier(P.cb[P.slot], src_stage, dst_stage, 0, 1, &mb, 0, NULL, 0, NULL);
}

void CTIL_N(host_vkp_pass_barrier_domains)(uint32_t domains)
{
	VkMemoryBarrier mb;
	VkPipelineStageFlags src_stage = 0, dst_stage = 0;
	if (!P.recording || domains == 0)
		return;
	flush_img_barriers(P.cb[P.slot]);
	memset(&mb, 0, sizeof mb);
	mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
	if (domains & 1u) { /* :color */
		src_stage |= VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT;
		mb.srcAccessMask |= VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT;
		dst_stage |= VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT
			| VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_TRANSFER_BIT;
		mb.dstAccessMask |= VK_ACCESS_COLOR_ATTACHMENT_READ_BIT | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT
			| VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_TRANSFER_READ_BIT | VK_ACCESS_TRANSFER_WRITE_BIT;
	}
	if (domains & 2u) { /* :depth */
		src_stage |= VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT;
		mb.srcAccessMask |= VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
		dst_stage |= VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT
			| VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT | VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT
			| VK_PIPELINE_STAGE_TRANSFER_BIT;
		mb.dstAccessMask |= VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT
			| VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT | VK_ACCESS_SHADER_READ_BIT
			| VK_ACCESS_TRANSFER_READ_BIT | VK_ACCESS_TRANSFER_WRITE_BIT;
	}
	if (domains & 4u) { /* :shader / :texture */
		src_stage |= VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT | VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT;
		mb.srcAccessMask |= VK_ACCESS_SHADER_WRITE_BIT;
		dst_stage |= VK_PIPELINE_STAGE_VERTEX_SHADER_BIT | VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT
			| VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT;
		mb.dstAccessMask |= VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT;
	}
	if (src_stage == 0) {
		CTIL_N(host_vkp_pass_barrier)();
		return;
	}
	vkCmdPipelineBarrier(P.cb[P.slot], src_stage, dst_stage, 0, 1, &mb, 0, NULL, 0, NULL);
}

static void clear_black(VkCommandBuffer cb, VkImage dst);

/* the clear's writes before the blits', into the same image */
static void transfer_barrier(VkCommandBuffer cb)
{
	VkMemoryBarrier mb;
	memset(&mb, 0, sizeof mb);
	mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
	mb.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
	mb.dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
	flush_img_barriers(cb);
	vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 1, &mb, 0, NULL, 0,
			     NULL);
}

/* SRC's rectangle (SX, SY) SW x SH into DST's (DX, DY) DW x DH; SRC in TRANSFER_SRC_OPTIMAL, DST in
   TRANSFER_DST_OPTIMAL */
static void blit_rect(VkCommandBuffer cb, struct target *src, VkImage dst, int32_t sx, int32_t sy, int32_t sw,
		      int32_t sh, int32_t dx, int32_t dy, int32_t dw, int32_t dh, VkFilter filter)
{
	VkImageBlit b;
	memset(&b, 0, sizeof b);
	b.srcSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	b.srcSubresource.layerCount = 1;
	b.srcOffsets[0].x = sx;
	b.srcOffsets[0].y = sy;
	b.srcOffsets[1].x = sx + sw;
	b.srcOffsets[1].y = sy + sh;
	b.srcOffsets[1].z = 1;
	b.dstSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	b.dstSubresource.layerCount = 1;
	b.dstOffsets[0].x = dx;
	b.dstOffsets[0].y = dy;
	b.dstOffsets[1].x = dx + dw;
	b.dstOffsets[1].y = dy + dh;
	b.dstOffsets[1].z = 1;
	flush_img_barriers(cb);
	vkCmdBlitImage(cb, src->image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, dst, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
		1, &b, filter);
}

/* SRC scaled into the picture's place (host_vkp_show_rect) of DST, DW x DH: the rest black */
static void blit(VkCommandBuffer cb, struct target *src, VkImage dst, uint32_t dw, uint32_t dh)
{
	uint32_t x = 0, y = 0, w = dw, h = dh;
	if (P.show_w != 0 && P.show_x + P.show_w <= dw && P.show_y + P.show_h <= dh) {
		x = P.show_x, y = P.show_y, w = P.show_w, h = P.show_h;
		if (w != dw || h != dh) {
			clear_black(cb, dst);
			transfer_barrier(cb);
		}
	}
	if (src->layout != VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL)
		barrier(cb, src->image, src->format, src->layout, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
	blit_rect(cb, src, dst, 0, 0, (int32_t)src->width, (int32_t)src->height, (int32_t)x, (int32_t)y, (int32_t)w,
		  (int32_t)h, VK_FILTER_LINEAR);
	if (src->layout != VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL)
		barrier(cb, src->image, src->format, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, src->layout);
}

/* the windows' shows (a build with a window: PRESENT_WINDOW) */
#ifdef PRESENT_WINDOW
#if CTIL_SCREENS > 1
/* A machine of several screens (window.h, CTIL_SCREENS): SRC is its picture in the native layout; window W shows
   its screens as the layout has them (window.c win_layout_now): with the multiplexer screen W alone, without it
   every screen in the layout's place. The arrangement takes the largest whole scale of DW x DH (nearest: each
   pixel a square of pixels), or the largest fraction when it is larger than DST (linear); centred, the rest black.
   Each screen is one blit: no copy beside it. */
static void show_screens(VkCommandBuffer cb, struct target *src, uint32_t w, VkImage dst, uint32_t dw, uint32_t dh)
{
	const struct ctil_win_layout *l = CTIL_N(win_layout_now)();
	struct ctil_win_rect at[CTIL_SCREENS];
	uint32_t nw, nh, lw, lh, tw, th, k, k0 = 0, k1 = CTIL_SCREENS;
	VkFilter filter = VK_FILTER_NEAREST;
	CTIL_N(win_native_size)(&nw, &nh);
#if CTIL_WIN_N > 1
	k0 = w < CTIL_SCREENS ? w : 0;
	k1 = k0 + 1;
	at[k0].x = at[k0].y = 0;
	at[k0].w = lw = l->at[k0].w;
	at[k0].h = lh = l->at[k0].h;
#else
	(void)w;
	for (k = 0; k < CTIL_SCREENS; k++)
		at[k] = l->at[k];
	lw = l->w;
	lh = l->h;
#endif
	if (dw >= lw && dh >= lh) {
		uint32_t s = dw / lw < dh / lh ? dw / lw : dh / lh;
		tw = lw * s;
		th = lh * s;
	} else {
		filter = VK_FILTER_LINEAR;
		if ((uint64_t)dw * lh <= (uint64_t)dh * lw) {
			tw = dw;
			th = (uint32_t)((uint64_t)lh * dw / lw);
		} else {
			th = dh;
			tw = (uint32_t)((uint64_t)lw * dh / lh);
		}
	}
	clear_black(cb, dst);
	transfer_barrier(cb);
	if (src->layout != VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL)
		barrier(cb, src->image, src->format, src->layout, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
	for (k = k0; k < k1; k++) {
		const struct ctil_win_rect *r = &CTIL_N(win_screens)[k];
		uint32_t ox = (dw - tw) / 2, oy = (dh - th) / 2;
		blit_rect(cb, src, dst, (int32_t)((uint64_t)r->x * src->width / nw), (int32_t)((uint64_t)r->y * src->height / nh),
			  (int32_t)((uint64_t)r->w * src->width / nw), (int32_t)((uint64_t)r->h * src->height / nh),
			  (int32_t)(ox + (uint64_t)at[k].x * tw / lw), (int32_t)(oy + (uint64_t)at[k].y * th / lh),
			  (int32_t)((uint64_t)at[k].w * tw / lw), (int32_t)((uint64_t)at[k].h * th / lh), filter);
	}
	if (src->layout != VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL)
		barrier(cb, src->image, src->format, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, src->layout);
}
#endif

/* SRC as window W shows it into DST, DW x DH in TRANSFER_DST_OPTIMAL (black for no SRC) */
static void show_into(VkCommandBuffer cb, struct target *src, uint32_t w, VkImage dst, uint32_t dw, uint32_t dh)
{
	if (!src) {
		clear_black(cb, dst);
		return;
	}
#if CTIL_SCREENS > 1
	show_screens(cb, src, w, dst, dw, dh);
#else
	(void)w;
	blit(cb, src, dst, dw, dh);
#endif
}
#endif

static void clear_black(VkCommandBuffer cb, VkImage dst)
{
	VkClearColorValue black;
	VkImageSubresourceRange range;
	memset(&black, 0, sizeof black);
	black.float32[3] = 1.0f;
	memset(&range, 0, sizeof range);
	range.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	range.levelCount = 1;
	range.layerCount = 1;
	flush_img_barriers(cb);
	vkCmdClearColorImage(cb, dst, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &black, 1, &range);
}

/* ---- the windows' presentation ---------------------------------------------------------------- */

#ifdef PRESENT_WINDOW
/* --frame-stats 2: each present call's CPU time, its median and 99th percentile at the exit (the lavapipe cost
   model's numbers, src/isa/spirv/cost/mesa/lavapipe.lisp) */
enum { CS_ACQUIRE, CS_FENCE, CS_SUBMIT, CS_PRESENT, CS_N };
static const char *const cs_name[CS_N] = { "vkAcquireNextImageKHR", "vkGetFenceStatus", "vkQueueSubmit",
	"vkQueuePresentKHR" };
static uint32_t cs_t[CS_N][8192], cs_n[CS_N];
static int cs_on;

static int cs_cmp(const void *a, const void *b)
{
	uint32_t x = *(const uint32_t *)a, y = *(const uint32_t *)b;
	return x < y ? -1 : x > y;
}

static uint64_t cs_stamps, cs_stamp_err;
static char cs_device[VK_MAX_PHYSICAL_DEVICE_NAME_SIZE];
static int cs_stamp_last;
static void cs_say(void)
{
	int k;
	fprintf(stderr, "present: device %s\n", cs_device);
	fprintf(stderr, "present: VK_KHR_present_wait %s, %llu stamps, %llu waits failed (last %d)\n",
		P.present_wait ? "on" : "off", (unsigned long long)cs_stamps, (unsigned long long)cs_stamp_err,
		cs_stamp_last);
	for (k = 0; k < CS_N; k++) {
		uint32_t n = cs_n[k] < 8192 ? cs_n[k] : 8192;
		if (!n)
			continue;
		qsort(cs_t[k], n, sizeof cs_t[k][0], cs_cmp);
		fprintf(stderr, "present: %s: %u calls, median %u ns, p99 %u ns\n", cs_name[k], n, cs_t[k][n / 2],
			cs_t[k][(n * 99) / 100]);
	}
}

static void cs_open(void)
{
	const char *s = CTIL_N(setting)("FRAME_STATS");
	VkPhysicalDeviceProperties dp;
	cs_on = s && *s == '2';
	vkGetPhysicalDeviceProperties(P.pd, &dp);
	memcpy(cs_device, dp.deviceName, sizeof cs_device);
	if (cs_on)
		atexit(cs_say);
}

static void cs_add(int k, uint64_t t0)
{
	if (cs_on)
		cs_t[k][cs_n[k]++ % 8192] = (uint32_t)(hf_ns() - t0);
}

/* window 0's SHOW copied into its swapchain's image INDEX (acquired, its fence signalled) and presented, with the next present
   id where VK_KHR_present_wait is on -> the present's failure said (SAID: the last said, said once) */
static VkResult show_present(uint32_t index, VkResult said)
{
	struct swin *sw = &P.win[0];
	VkCommandBufferBeginInfo bi;
	VkImageCopy c;
	VkSubmitInfo si;
	VkPresentInfoKHR pi;
	VkPresentIdKHR pid;
	uint64_t id = 0, seq;
	VkResult r, w;
	/* the command buffer is free once the last frame's copy ran: long ago at a frame's pace */
	if (P.show_cb_busy) {
		if (vkGetFenceStatus(P.dev, P.show_fence) != VK_SUCCESS) {
			uint64_t t0 = hf_ns();
			vkWaitForFences(P.dev, 1, &P.show_fence, VK_TRUE, UINT64_MAX);
			CTIL_N(frame_blocked)(hf_ns() - t0);
		}
		vkResetFences(P.dev, 1, &P.show_fence);
		P.show_cb_busy = 0;
	}
	memset(&bi, 0, sizeof bi);
	bi.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
	bi.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
	vkBeginCommandBuffer(P.show_cb, &bi);
	barrier(P.show_cb, sw->images[index], sw->show.format, VK_IMAGE_LAYOUT_UNDEFINED,
		VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
	memset(&c, 0, sizeof c);
	c.srcSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	c.srcSubresource.layerCount = 1;
	c.dstSubresource = c.srcSubresource;
	c.extent.width = sw->show.width < sw->extent.width ? sw->show.width : sw->extent.width;
	c.extent.height = sw->show.height < sw->extent.height ? sw->show.height : sw->extent.height;
	c.extent.depth = 1;
	vkCmdCopyImage(P.show_cb, sw->show.image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, sw->images[index],
		VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &c);
	barrier(P.show_cb, sw->images[index], sw->show.format, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
		VK_IMAGE_LAYOUT_PRESENT_SRC_KHR);
	vkEndCommandBuffer(P.show_cb);
	memset(&si, 0, sizeof si);
	si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
	si.commandBufferCount = 1;
	si.pCommandBuffers = &P.show_cb;
	si.signalSemaphoreCount = 1;
	si.pSignalSemaphores = &sw->rendered[index];
	memset(&pi, 0, sizeof pi);
	pi.sType = VK_STRUCTURE_TYPE_PRESENT_INFO_KHR;
	pi.waitSemaphoreCount = 1;
	pi.pWaitSemaphores = &sw->rendered[index];
	pi.swapchainCount = 1;
	pi.pSwapchains = &sw->swapchain;
	pi.pImageIndices = &index;
	if (P.present_wait) {
		memset(&pid, 0, sizeof pid);
		pid.sType = VK_STRUCTURE_TYPE_PRESENT_ID_KHR;
		pid.swapchainCount = 1;
		pthread_mutex_lock(&P.stamp_lock);
		id = ++P.pid;
		pthread_mutex_unlock(&P.stamp_lock);
		pid.pPresentIds = &id;
		pi.pNext = &pid;
	}
	pthread_mutex_lock(&queue_lock);
	{
		uint64_t t0 = hf_ns(), t1;
		r = vkQueueSubmit(P.queue, 1, &si, P.show_fence);
		cs_add(CS_SUBMIT, t0);
		t1 = hf_ns();
		w = r == VK_SUCCESS ? vkQueuePresentKHR(P.queue, &pi) : VK_SUCCESS;
		cs_add(CS_PRESENT, t1);
	}
	if (w == VK_ERROR_OUT_OF_DATE_KHR)
		sw->stale = 1;  /* no failure: the frame's end makes the swapchain again */
	pthread_mutex_unlock(&queue_lock);
	if (r != VK_SUCCESS) {
		fail("vkQueueSubmit of the shown frame", r);
		return VK_ERROR_DEVICE_LOST;
	}
	P.show_cb_busy = 1;
	seq = CTIL_N(frame_shown)();
	if (id) {
		/* the stamp thread waits for this id */
		pthread_mutex_lock(&P.stamp_lock);
		P.pid_seq[id % 64] = seq;
		pthread_cond_signal(&P.stamp_cond);
		pthread_mutex_unlock(&P.stamp_lock);
	}
	if (w < 0 && w != said && w != VK_ERROR_OUT_OF_DATE_KHR)
		fprintf(stderr, "present: vkQueuePresentKHR failed (%d): the window shows no new frame until it "
			"presents again\n", (int)w);
	return w < 0 ? w : VK_SUCCESS;
}

/* --present-timing: a present returned, the frame ended at T_END (host_real_usec) */
static void timing_note(uint64_t t_end)
{
	uint64_t d = CTIL_N(host_real_usec)() - t_end;
	P.t_n++;
	P.t_sum += d;
	if (d > P.t_max)
		P.t_max = d;
}

/* Copied (FIFO): show the frames handed over (host_vkp_frame_end), each when every window's swapchain has an image
   for it: that wait is the display's pace, and here it holds nobody. Frames ended while one is shown are one to
   show, the last. The swapchains, their fences and semaphores are this thread's alone; the queue is shared. The
   windows' images are copied in one batch and presented in one vkQueuePresentKHR. */
static void *show_thread(void *arg)
{
	/* the last failure said of each call, so that a window stuck on one says it once */
	VkResult said = VK_SUCCESS, said_present = VK_SUCCESS;
	(void)arg;
	while (handover_take(&P.hand)) {
		VkCommandBufferBeginInfo bi;
		VkSubmitInfo si;
		VkPresentInfoKHR pi;
		VkSwapchainKHR scs[CTIL_WIN_N];
		VkSemaphore sems[CTIL_WIN_N];
		uint32_t index[CTIL_WIN_N], ws[CTIL_WIN_N], n = 0, w, k;
		uint64_t t_end = __atomic_load_n(&P.t_end, __ATOMIC_ACQUIRE);
		VkResult r, q;
		int stopped = 0;
		for (w = 0; w < CTIL_WIN_N && !stopped; w++) {
			struct swin *sw = &P.win[w];
			uint32_t i = 0;
			/* in turns of a tenth of a second, so that a window that gives no image (minimized) still closes */
			do
				r = vkAcquireNextImageKHR(P.dev, sw->swapchain, 100000000ull, VK_NULL_HANDLE, sw->acquired, &i);
			while ((r == VK_TIMEOUT || r == VK_NOT_READY) && !(stopped = handover_stopped(&P.hand)));
			if (r == VK_ERROR_OUT_OF_DATE_KHR)
				show_mark_stale(w);  /* no failure: the frame's end makes the swapchain again */
			if (r != VK_SUCCESS && r != VK_SUBOPTIMAL_KHR) {
				if (r != said && r != VK_TIMEOUT && r != VK_NOT_READY && r != VK_ERROR_OUT_OF_DATE_KHR)
					fprintf(stderr, "present: vkAcquireNextImageKHR failed (%d): the window shows no new frame "
						"until the swapchain gives an image\n", (int)r);
				said = r;
				continue;
			}
			said = VK_SUCCESS;
			do
				q = vkWaitForFences(P.dev, 1, &sw->acquired, VK_TRUE, 100000000ull);
			while (q == VK_TIMEOUT && !(stopped = handover_stopped(&P.hand)));
			if (q != VK_SUCCESS) {
				if (q != VK_TIMEOUT)
					fail("vkWaitForFences of the acquired image", q);
				/* stopped with the image not given yet, or a lost device: the thread ends */
				return NULL;
			}
			vkResetFences(P.dev, 1, &sw->acquired);
			ws[n] = w;
			index[n] = i;
			scs[n] = sw->swapchain;
			sems[n] = sw->rendered[i];
			n++;
		}
		if (n == 0)
			continue;
		memset(&bi, 0, sizeof bi);
		bi.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO;
		bi.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
		vkBeginCommandBuffer(P.show_cb, &bi);
		for (k = 0; k < n; k++) {
			struct swin *sw = &P.win[ws[k]];
			VkImageCopy c;
			VkImage img = sw->images[index[k]];
			barrier(P.show_cb, img, sw->show.format, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
			memset(&c, 0, sizeof c);
			c.srcSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
			c.srcSubresource.layerCount = 1;
			c.dstSubresource = c.srcSubresource;
			c.extent.width = sw->show.width < sw->extent.width ? sw->show.width : sw->extent.width;
			c.extent.height = sw->show.height < sw->extent.height ? sw->show.height : sw->extent.height;
			c.extent.depth = 1;
			vkCmdCopyImage(P.show_cb, sw->show.image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, img,
				VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &c);
			barrier(P.show_cb, img, sw->show.format, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
				VK_IMAGE_LAYOUT_PRESENT_SRC_KHR);
		}
		vkEndCommandBuffer(P.show_cb);
		memset(&si, 0, sizeof si);
		si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
		si.commandBufferCount = 1;
		si.pCommandBuffers = &P.show_cb;
		si.signalSemaphoreCount = n;
		si.pSignalSemaphores = sems;
		memset(&pi, 0, sizeof pi);
		pi.sType = VK_STRUCTURE_TYPE_PRESENT_INFO_KHR;
		pi.waitSemaphoreCount = n;
		pi.pWaitSemaphores = sems;
		pi.swapchainCount = n;
		pi.pSwapchains = scs;
		pi.pImageIndices = index;
		pthread_mutex_lock(&queue_lock);
		{
			uint64_t t0 = hf_ns(), t1;
			r = vkQueueSubmit(P.queue, 1, &si, P.show_fence);
			cs_add(CS_SUBMIT, t0);
			t1 = hf_ns();
			q = r == VK_SUCCESS ? vkQueuePresentKHR(P.queue, &pi) : VK_SUCCESS;
			cs_add(CS_PRESENT, t1);
		}
		if (q == VK_ERROR_OUT_OF_DATE_KHR)
			for (k = 0; k < n; k++)
				P.win[ws[k]].stale = 1;  /* no failure: the frame's end makes the swapchain again */
		pthread_mutex_unlock(&queue_lock);
		if (r != VK_SUCCESS) {
			fail("vkQueueSubmit of the shown frame", r);
			continue;
		}
		CTIL_N(frame_shown)();  /* the frame's statistics (--frame-stats): its present's return */
		if (P.timing && t_end)
			timing_note(t_end);
		if (q < 0 && q != said_present && q != VK_ERROR_OUT_OF_DATE_KHR)
			fprintf(stderr, "present: vkQueuePresentKHR failed (%d): the window shows no new frame until it "
				"presents again\n", (int)q);
		said_present = q < 0 ? q : VK_SUCCESS;
		/* the command buffer is free for the next frame once this one ran */
		vkWaitForFences(P.dev, 1, &P.show_fence, VK_TRUE, UINT64_MAX);
		vkResetFences(P.dev, 1, &P.show_fence);
	}
	return NULL;
}

static uint64_t hf_ns(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

/* ---- the frame's table: SHOW shown on the machine's thread (docs/hostisa.md) ---- */

/* the frame in SHOW to the swapchain, without waiting: an image acquired with timeout 0 and its fence polled; an
   image not free yet (FIFO's queue full), or its fence not signalled, waits for the deadline wait's next wake */
static void show_try(void)
{
	VkResult r;
	uint64_t t0;
	if (!P.pending || !P.sched || P.win[0].swapchain == VK_NULL_HANDLE)
		return;
	t0 = hf_ns();
	if (!P.acq_pending) {
		uint32_t index = 0;
		r = vkAcquireNextImageKHR(P.dev, P.win[0].swapchain, 0, VK_NULL_HANDLE, P.win[0].acquired, &index);
		cs_add(CS_ACQUIRE, t0);
		if (r == VK_NOT_READY || r == VK_TIMEOUT)
			return;
		if (r == VK_ERROR_OUT_OF_DATE_KHR) {
			show_mark_stale(0);  /* the frame's end makes the swapchain again */
			return;
		}
		if (r != VK_SUCCESS && r != VK_SUBOPTIMAL_KHR) {
			fprintf(stderr, "present: vkAcquireNextImageKHR failed (%d): the frame is not shown\n", (int)r);
			P.pending = 0;
			return;
		}
		P.acq_pending = 1;
		P.acq_index = index;
	}
	{
		uint64_t t1 = hf_ns();
		r = vkGetFenceStatus(P.dev, P.win[0].acquired);
		cs_add(CS_FENCE, t1);
		if (r != VK_SUCCESS)
			return;
	}
	vkResetFences(P.dev, 1, &P.win[0].acquired);
	P.acq_pending = 0;
	P.pending = 0;
	show_present(P.acq_index, VK_SUCCESS);
	P.present_ns += hf_ns() - t0;
	P.presents++;
}

/* the stamps the stamp thread read, into the frame's grid: on the machine's thread, at the deadline wait's wakes */
static void show_drain(void)
{
	uint64_t st[64][2];
	uint32_t n, i;
	if (!P.present_wait)
		return;
	pthread_mutex_lock(&P.stamp_lock);
	n = P.nstamps;
	memcpy(st, P.stamps, n * sizeof st[0]);
	P.nstamps = 0;
	pthread_mutex_unlock(&P.stamp_lock);
	for (i = 0; i < n; i++)
		CTIL_N(frame_vblank)(st[i][0], st[i][1], 0);
}

static void show_wake(void)
{
	show_drain();
	show_try();
}

/* VK_KHR_present_wait's stamps: wait for each present id in turn and read the clock when it is shown. Nothing is
   handed back to the machine but the (frame, ns) pairs, drained at its wakes */
static void *stamp_thread(void *arg)
{
	(void)arg;
	pthread_mutex_lock(&P.stamp_lock);
	while (!P.stamp_stop) {
		uint64_t id = P.pid_waited + 1, seq;
		VkResult r;
		if (id > P.pid) {
			pthread_cond_wait(&P.stamp_cond, &P.stamp_lock);
			continue;
		}
		seq = P.pid_seq[id % 64];
		pthread_mutex_unlock(&P.stamp_lock);
		r = P.wait_present(P.dev, P.win[0].swapchain, id, 100000000ull);
		pthread_mutex_lock(&P.stamp_lock);
		if (r == VK_TIMEOUT)
			continue;
		if (r != VK_SUCCESS && r != VK_SUBOPTIMAL_KHR) {
			cs_stamp_err++;
			cs_stamp_last = (int)r;
		}
		if (r == VK_SUCCESS || r == VK_SUBOPTIMAL_KHR) {
			cs_stamps++;
			if (P.nstamps < 64) {
				P.stamps[P.nstamps][0] = seq;
				P.stamps[P.nstamps][1] = hf_ns();
				P.nstamps++;
			}
		}
		P.pid_waited = id;
	}
	pthread_mutex_unlock(&P.stamp_lock);
	return NULL;
}

static void stamp_start(void)
{
	if (!P.present_wait || P.stamper_on)
		return;
	P.stamp_stop = 0;
	P.pid_waited = P.pid;
	if (pthread_create(&P.stamper, NULL, stamp_thread, NULL) == 0)
		P.stamper_on = 1;
}

static void stamp_stop(void)
{
	if (!P.stamper_on)
		return;
	pthread_mutex_lock(&P.stamp_lock);
	P.stamp_stop = 1;
	pthread_cond_signal(&P.stamp_cond);
	pthread_mutex_unlock(&P.stamp_lock);
	pthread_join(P.stamper, NULL);
	P.stamper_on = 0;
}

/* window W's swapchain out of date, for the frame's end to make again: the display's thread uses it and may not */
static void show_mark_stale(uint32_t w)
{
	pthread_mutex_lock(&queue_lock);
	P.win[w].stale = 1;
	pthread_mutex_unlock(&queue_lock);
}

static int show_stale(void)
{
	int stale = 0;
	uint32_t w;
	pthread_mutex_lock(&queue_lock);
	for (w = 0; w < CTIL_WIN_N; w++)
		stale |= P.win[w].stale;
	pthread_mutex_unlock(&queue_lock);
	return stale;
}

/* window W's SHOW, the picture the frames are shown from, at its swapchain's size and black (copied only) */
static int show_picture(uint32_t w)
{
	struct swin *sw = &P.win[w];
	VkCommandBuffer cb;
	if (make_image(&sw->show, sw->extent.width, sw->extent.height, sw->format,
		    VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT))
		return -1;
	cb = one_shot_begin();
	if (!cb) {
		destroy_image(&sw->show);
		return -1;
	}
	barrier(cb, sw->show.image, sw->show.format, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
	clear_black(cb, sw->show.image);
	barrier(cb, sw->show.image, sw->show.format, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
		VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
	one_shot_end(cb);
	sw->show.layout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
	return 0;
}

/* copied: the windows' SHOW pictures and the display's thread; direct: neither */
static int show_run(void)
{
	static int hooked, locks;
	uint32_t w;
	if (!locks) {
		locks = 1;
		pthread_mutex_init(&P.stamp_lock, NULL);
		pthread_cond_init(&P.stamp_cond, NULL);
		cs_open();
	}
	if (!hooked && CTIL_N(host_frame_on)()) {
		/* the stamps drained (and a pending copied frame shown) at the deadline wait's wakes */
		hooked = 1;
		CTIL_N(frame_on_wake)(show_wake);
	}
	/* direct (MAILBOX, IMMEDIATE): the frame's end acquires with no wait and presents on the machine's thread
	   already, table or not; only the stamps are added */
	P.sched = 0;
	if (P.direct) {
		if (CTIL_WIN_N == 1)
			stamp_start();
		return 0;
	}
	for (w = 0; w < CTIL_WIN_N; w++)
		if (show_picture(w))
			return -1;
	/* the build's table: one copied window shown on the machine's thread, unless the table says a display thread
	   (HW_HELPER); several windows keep the display thread (one present of them all) */
	P.sched = CTIL_WIN_N == 1 && CTIL_N(host_frame_on)() && CTIL_N(frame_way)() != CTIL_FRAME_WAY_HELPER;
	if (P.sched) {
		P.pending = P.acq_pending = 0;
		stamp_start();
		return 0;
	}
	handover_init(&P.hand);
	if (pthread_create(&P.shower, NULL, show_thread, NULL) != 0) {
		fprintf(stderr, "present: the display's thread did not start\n");
		handover_destroy(&P.hand);
		return -1;
	}
	P.shower_on = 1;
	return 0;
}

/* the display thread's own command buffer and fences, then show_run */
static int show_start(void)
{
	VkCommandPoolCreateInfo pi;
	VkCommandBufferAllocateInfo ai;
	VkFenceCreateInfo fi;
	uint32_t w;
	memset(&pi, 0, sizeof pi);
	pi.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO;
	pi.flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT;
	pi.queueFamilyIndex = P.family;
	vkCreateCommandPool(P.dev, &pi, NULL, &P.show_pool);
	memset(&ai, 0, sizeof ai);
	ai.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO;
	ai.commandPool = P.show_pool;
	ai.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
	ai.commandBufferCount = 1;
	vkAllocateCommandBuffers(P.dev, &ai, &P.show_cb);
	memset(&fi, 0, sizeof fi);
	fi.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO;
	vkCreateFence(P.dev, &fi, NULL, &P.show_fence);
	for (w = 0; w < CTIL_WIN_N; w++)
		vkCreateFence(P.dev, &fi, NULL, &P.win[w].acquired);
	return show_run();
}

/* the display's thread ends: the frame it shows is its last */
static void show_stop(void)
{
	stamp_stop();
	if (P.sched && P.acq_pending) {
		/* an image acquired and not presented: its fence before the swapchain goes */
		vkWaitForFences(P.dev, 1, &P.win[0].acquired, VK_TRUE, 1000000000ull);
		vkResetFences(P.dev, 1, &P.win[0].acquired);
		P.acq_pending = 0;
	}
	if (!P.shower_on)
		return;
	handover_stop(&P.hand);
	pthread_join(P.shower, NULL);
	handover_destroy(&P.hand);
	P.shower_on = 0;
}

/* the swapchains at the windows' sizes and present modes, and SHOW with them, made while the display's thread,
   which uses both, is stopped; a swapchain not made leaves no thread, and the windows show no new frame */
static void show_remake(void)
{
	VkFenceCreateInfo fi;
	uint32_t w;
	show_stop();
	device_wait_idle();
	memset(&fi, 0, sizeof fi);
	fi.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO;
	for (w = 0; w < CTIL_WIN_N; w++) {
		struct swin *sw = &P.win[w];
		sw->stale = 0;
		/* a thread stopped while it waited for an image left that image's fence to be signalled later: a new one */
		vkDestroyFence(P.dev, sw->acquired, NULL);
		vkCreateFence(P.dev, &fi, NULL, &sw->acquired);
		destroy_image(&sw->show);
	}
	if (make_swapchains())
		return;
	show_run();
}

/* direct (MAILBOX, IMMEDIATE): the frame's commands in CB end with the picture blitted into each window's acquired
   image; they are submitted, and the images presented -> the submit's result */
static VkResult frame_present_direct(VkCommandBuffer cb, struct target *src, uint32_t s, VkSubmitInfo *si,
				     uint64_t t_end)
{
	VkSemaphore waits[CTIL_WIN_N], sigs[CTIL_WIN_N];
	VkPipelineStageFlags stages[CTIL_WIN_N];
	VkSwapchainKHR scs[CTIL_WIN_N];
	uint32_t index[CTIL_WIN_N], n = 0, w;
	VkPresentInfoKHR pi;
	VkPresentIdKHR pid;
	uint64_t id = 0;
	VkResult r, q = VK_SUCCESS;
	for (w = 0; w < CTIL_WIN_N; w++) {
		struct swin *sw = &P.win[w];
		uint32_t i = 0;
		if (!sw->swapchain)
			continue;
		/* no wait: a window whose images are all queued skips this frame (the newest one wins anyway) */
		{
			uint64_t t0 = hf_ns();
			r = vkAcquireNextImageKHR(P.dev, sw->swapchain, 0, sw->acquired_sem[s], VK_NULL_HANDLE, &i);
			cs_add(CS_ACQUIRE, t0);
		}
		if (r == VK_ERROR_OUT_OF_DATE_KHR)
			sw->stale = 1;
		if (r != VK_SUCCESS && r != VK_SUBOPTIMAL_KHR) {
			P.skipped++;
			continue;
		}
		barrier_swapchain_acquire(cb, sw->images[i], sw->format);
		show_into(cb, src, w, sw->images[i], sw->extent.width, sw->extent.height);
		barrier(cb, sw->images[i], sw->format, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VK_IMAGE_LAYOUT_PRESENT_SRC_KHR);
		waits[n] = sw->acquired_sem[s];
		stages[n] = VK_PIPELINE_STAGE_TRANSFER_BIT;
		sigs[n] = sw->rendered[i];
		scs[n] = sw->swapchain;
		index[n] = i;
		n++;
	}
	if (P.q_active && P.qpool[s]) {
		vkCmdEndQuery(cb, P.qpool[s], P.q_used[s]);
		P.q_used[s]++;
		P.q_active = 0;
	}
	flush_img_barriers(cb);
	vkEndCommandBuffer(cb);
	si->waitSemaphoreCount = n;
	si->pWaitSemaphores = waits;
	si->pWaitDstStageMask = stages;
	si->signalSemaphoreCount = n;
	si->pSignalSemaphores = sigs;
	{
		uint64_t t0 = hf_ns();
		r = queue_submit(si, P.fence[s]);
		cs_add(CS_SUBMIT, t0);
	}
	if (r != VK_SUCCESS || n == 0)
		return r;
	memset(&pi, 0, sizeof pi);
	pi.sType = VK_STRUCTURE_TYPE_PRESENT_INFO_KHR;
	pi.waitSemaphoreCount = n;
	pi.pWaitSemaphores = sigs;
	pi.swapchainCount = n;
	pi.pSwapchains = scs;
	pi.pImageIndices = index;
	/* one window with VK_KHR_present_wait: the present's id, for the stamp thread (docs/hostisa.md) */
	if (P.present_wait && n == 1 && P.stamper_on) {
		memset(&pid, 0, sizeof pid);
		pid.sType = VK_STRUCTURE_TYPE_PRESENT_ID_KHR;
		pid.swapchainCount = 1;
		pthread_mutex_lock(&P.stamp_lock);
		id = ++P.pid;
		pthread_mutex_unlock(&P.stamp_lock);
		pid.pPresentIds = &id;
		pi.pNext = &pid;
	}
	pthread_mutex_lock(&queue_lock);
	{
		uint64_t t0 = hf_ns();
		q = vkQueuePresentKHR(P.queue, &pi);
		cs_add(CS_PRESENT, t0);
	}
	pthread_mutex_unlock(&queue_lock);
	if (q == VK_ERROR_OUT_OF_DATE_KHR)
		for (w = 0; w < CTIL_WIN_N; w++)
			P.win[w].stale = 1;
	else if (q < 0)
		fail("vkQueuePresentKHR", q);
	{
		uint64_t seq = CTIL_N(frame_shown)();
		if (id) {
			pthread_mutex_lock(&P.stamp_lock);
			P.pid_seq[id % 64] = seq;
			pthread_cond_signal(&P.stamp_cond);
			pthread_mutex_unlock(&P.stamp_lock);
		}
	}
	if (P.timing)
		timing_note(t_end);
	return r;
}
#endif

static int32_t vkp_dump_host(const char *path);

static void dump_frame(void)
{
	const char *dir = CTIL_N(setting)("PRESENT_DUMP");
	char path[1024];
	if (!dir || P.window)
		return;
	snprintf(path, sizeof path, "%s/frame-%05u.ppm", dir, P.frames);
	vkp_dump_host(path);
}

/* headless: the frames submitted run to completion before the shown frame's pixels are read */
static void settle(void)
{
	if (P.submitted[0] || P.submitted[1])
		CTIL_N(host_vkp_wait)();
}

static void materialize_lazy_writeback(void);

/* headless lazy readback (V12): when frame_dump == 0, host_vkp_frame_end elides the per-frame blit +
   copy-to-read_buf; materialize on demand before host_vkp_pixel, host_vkp_dump, or freeing the last shown image */
static void materialize_headless_readback(void)
{
	VkCommandBuffer cb;
	VkBufferImageCopy c;
	struct target *src;
	if (!P.open || P.window || !P.read_stale || !P.read_ptr)
		return;
	settle();
	src = (P.last_shown_img && P.last_shown_img <= P.nimg && P.img[P.last_shown_img - 1].image &&
	       !P.img[P.last_shown_img - 1].depth) ? &P.img[P.last_shown_img - 1] : NULL;
	cb = one_shot_begin();
	if (!cb)
		return;
	if (P.out.layout != VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL) {
		barrier(cb, P.out.image, P.out.format, P.out.layout, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
		P.out.layout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
	}
	if (src)
		blit(cb, src, P.out.image, P.width, P.height);
	else
		clear_black(cb, P.out.image);
	barrier(cb, P.out.image, P.out.format, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
		VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
	memset(&c, 0, sizeof c);
	c.imageSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	c.imageSubresource.layerCount = 1;
	c.imageExtent.width = P.width;
	c.imageExtent.height = P.height;
	c.imageExtent.depth = 1;
	vkCmdCopyImageToBuffer(cb, P.out.image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, P.read_buf, 1, &c);
	barrier(cb, P.out.image, P.out.format, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
		VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
	one_shot_end(cb);
	P.read_stale = 0;
}

int32_t CTIL_N(host_vkp_frame_end)(uint32_t image)
{
	VkSubmitInfo si;
	struct target *src = (image && image <= P.nimg && !P.img[image - 1].depth) ? &P.img[image - 1] : NULL;
	VkResult r;
	if (!P.open)
		return -1;
	CTIL_N(host_vkp_frame_begin)();
	{
		uint32_t s = P.slot;
		VkCommandBuffer cb = P.cb[s];
		if (P.q_active && P.qpool[s]) {
			vkCmdEndQuery(cb, P.qpool[s], P.q_used[s]);
			P.q_used[s]++;
			P.q_active = 0;
		}
		memset(&si, 0, sizeof si);
		si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
		si.commandBufferCount = 1;
		si.pCommandBuffers = &cb;
#ifdef PRESENT_WINDOW
		if (P.window) {
			uint64_t t_end = P.timing ? CTIL_N(host_real_usec)() : 0;
			uint32_t w;
			int remake = show_stale();
			/* a window's size changed (the console's mode, the user, full screen), its present mode is not the one
			   asked for, or a swapchain is out of date: swapchains of the windows' sizes and modes */
			for (w = 0; w < CTIL_WIN_N; w++) {
				struct swin *sw = &P.win[w];
				uint32_t pw = sw->extent.width, ph = sw->extent.height;
				uint32_t m = CTIL_N(win).want[CTIL_WIN_WANT_PRESENT][CTIL_WIN_I(w)];
				win_pixel_size(w, &pw, &ph);
				if ((pw != sw->extent.width || ph != sw->extent.height) && pw > 0 && ph > 0)
					remake = 1;
				if (m != sw->asked)
					remake = 1;
			}
			if (remake)
				show_remake();
			if (P.direct && P.use_direct) {
				r = frame_present_direct(cb, src, s, &si, t_end);
			} else {
				/* the picture goes into each SHOW, and the display's thread is told: it does the waiting */
				for (w = 0; w < CTIL_WIN_N; w++) {
					struct swin *sw = &P.win[w];
					if (!sw->show.image)
						continue;
					barrier(cb, sw->show.image, sw->show.format, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
						VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
					show_into(cb, src, w, sw->show.image, sw->show.width, sw->show.height);
					barrier(cb, sw->show.image, sw->show.format, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
						VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
				}
				flush_img_barriers(cb);
				vkEndCommandBuffer(cb);
				r = queue_submit(&si, P.fence[s]);
				if (r == VK_SUCCESS && P.shower_on) {
					__atomic_store_n(&P.t_end, t_end, __ATOMIC_RELEASE);
					handover_put(&P.hand);
				} else if (r == VK_SUCCESS && P.sched) {
					/* the frame's table: shown now if an image is free, else at the deadline wait's wakes */
					P.pending = 1;
					show_try();
				}
			}
			P.recording = 0;
			P.submitted[s] = (r == VK_SUCCESS);
			if (r == VK_SUCCESS)
				P.last_submit_slot = s;
			if (P.in_flight > 1u)
				P.slot ^= 1u;
			P.frames++;
			return r == VK_SUCCESS ? 0 : -1;
		}
#endif
		{
			if (P.frame_dump) {
				VkBufferImageCopy c;
				if (P.out.layout != VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL) {
					barrier(cb, P.out.image, P.out.format, P.out.layout,
						VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
					P.out.layout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
				}
				if (src)
					blit(cb, src, P.out.image, P.width, P.height);
				else
					clear_black(cb, P.out.image);
				barrier(cb, P.out.image, P.out.format, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
					VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
				memset(&c, 0, sizeof c);
				c.imageSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
				c.imageSubresource.layerCount = 1;
				c.imageExtent.width = P.width;
				c.imageExtent.height = P.height;
				c.imageExtent.depth = 1;
				flush_img_barriers(cb);
				vkCmdCopyImageToBuffer(cb, P.out.image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, P.read_buf, 1, &c);
				barrier(cb, P.out.image, P.out.format, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
					VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
				P.read_stale = 0;
			} else {
				P.read_stale = 1;
			}
			P.last_shown_img = image;
			flush_img_barriers(cb);
			vkEndCommandBuffer(cb);
			r = queue_submit(&si, P.fence[s]);
			P.recording = 0;
			if (r != VK_SUCCESS) {
				fail("vkQueueSubmit", r);
				return -1;
			}
			P.submitted[s] = 1;
			P.last_submit_slot = s;
			P.frames++;
			if (P.frame_dump)
				dump_frame();
			if (P.in_flight > 1u)
				P.slot ^= 1u;
			return 0;
		}
	}
}

/* ---- the shown frame, headless ---------------------------------------------------------------- */

uint32_t CTIL_N(host_vkp_pixel)(uint32_t x, uint32_t y)
{
	const uint8_t *p;
	if (!P.read_ptr || x >= P.width || y >= P.height)
		return 0;
	materialize_lazy_writeback();
	materialize_headless_readback();
	settle();
	p = P.read_ptr + ((size_t)y * P.width + x) * 4;
	return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

static int32_t vkp_dump_host(const char *path)
{
	FILE *f;
	uint8_t *row;
	uint32_t x, y;
	if (!P.read_ptr)
		return -1;
	materialize_lazy_writeback();
	materialize_headless_readback();
	settle();
	f = fopen(path, "wb");
	if (!f)
		return -1;
	row = malloc((size_t)P.width * 3);
	if (!row) {
		fclose(f);
		return -1;
	}
#if !CTIL_EXEC_EBCDIC
	fprintf(f, "P6\n%u %u\n255\n", P.width, P.height);
#else
	{
		char hdr[64];
		int hn = snprintf(hdr, sizeof hdr, "P6\n%u %u\n255\n", P.width, P.height);
		int k;
		for (k = 0; k < hn && k < (int)sizeof hdr; k++)
			putc((int)ctil_host_to_guest_byte((uint8_t)hdr[k]), f);
	}
#endif
	for (y = 0; y < P.height; y++) {
		const uint8_t *p = P.read_ptr + (size_t)y * P.width * 4;
		for (x = 0; x < P.width; x++)
			memcpy(row + 3 * x, p + 4 * x, 3);
		fwrite(row, 3, P.width, f);
	}
	free(row);
	fclose(f);
	return 0;
}

int32_t CTIL_N(host_vkp_dump)(const char *path)
{
	char pbuf[1024];
	return vkp_dump_host(ctil_kit_name(path, pbuf, sizeof pbuf));
}

/* ---- textures (src/present/texture.lisp) ------------------------------------------------------ */

/* FLAGS: bit 0 cube (6 layers per cube), bit 1 3D, bit 2 a view may use another format of the
   same size (sRGB) -> the image number, 0 on failure. The image starts UNDEFINED. */
uint32_t CTIL_N(host_vkp_texture)(uint32_t width, uint32_t height, uint32_t depth, uint32_t layers,
	uint32_t levels, uint32_t format, uint32_t flags)
{
	VkImageCreateInfo ii;
	VkMemoryRequirements req;
	struct target *t;
	uint32_t slot = free_slot();
	if (!P.open || slot >= MAX_IMAGES || width == 0 || height == 0 || format == VK_FORMAT_UNDEFINED ||
	    ((flags & 2) && depth == 0))
		return 0;
	t = &P.img[slot];
	memset(t, 0, sizeof *t);
	memset(&ii, 0, sizeof ii);
	ii.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO;
	ii.flags = ((flags & 1) ? VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT : 0) |
		   ((flags & 4) ? VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT : 0);
	ii.imageType = (flags & 2) ? VK_IMAGE_TYPE_3D : VK_IMAGE_TYPE_2D;
	ii.format = (VkFormat)format;
	ii.extent.width = width;
	ii.extent.height = height;
	ii.extent.depth = (flags & 2) ? depth : 1;
	ii.mipLevels = levels ? levels : 1;
	ii.arrayLayers = (flags & 2) ? 1 : (layers ? layers : 1);
	ii.samples = VK_SAMPLE_COUNT_1_BIT;
	ii.tiling = VK_IMAGE_TILING_OPTIMAL;
	ii.usage = VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
	/* a compute program may store to a 2D texture (not one whose views change format: an sRGB view
	   cannot be a storage image) */
	if (!(flags & 7) && storage_ok(format))
		ii.usage |= VK_IMAGE_USAGE_STORAGE_BIT;
#if defined(VK_EXT_host_image_copy)
	if (P.host_image_copy && !is_depth(format) && !(flags & 3u)) {
		VkFormatProperties3 fp3;
		VkFormatProperties2 fp2;
		memset(&fp3, 0, sizeof fp3);
		fp3.sType = VK_STRUCTURE_TYPE_FORMAT_PROPERTIES_3;
		memset(&fp2, 0, sizeof fp2);
		fp2.sType = VK_STRUCTURE_TYPE_FORMAT_PROPERTIES_2;
		fp2.pNext = &fp3;
		vkGetPhysicalDeviceFormatProperties2(P.pd, (VkFormat)format, &fp2);
		if (fp3.optimalTilingFeatures & VK_FORMAT_FEATURE_2_HOST_IMAGE_TRANSFER_BIT_EXT) {
			ii.usage |= VK_IMAGE_USAGE_HOST_TRANSFER_BIT_EXT;
			t->host_transfer = 1;
		}
	}
#endif
	ii.initialLayout = VK_IMAGE_LAYOUT_UNDEFINED;
	if (vkCreateImage(P.dev, &ii, NULL, &t->image) != VK_SUCCESS) {
		memset(t, 0, sizeof *t);
		return 0;
	}
	vkGetImageMemoryRequirements(P.dev, t->image, &req);
	if (alloc_bind(&req, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT, &t->mem)) {
		destroy_image(t);
		return 0;
	}
	vkBindImageMemory(P.dev, t->image, t->mem, 0);
	t->width = width;
	t->height = height;
	t->format = format;
	t->depth = (uint32_t)is_depth(format);
	t->layout = VK_IMAGE_LAYOUT_UNDEFINED;
	t->extent = ii.extent.depth;
	t->layers = ii.arrayLayers;
	t->levels = ii.mipLevels;
	t->flags = flags | 8;   /* bit 3: a texture */
	if (slot == P.nimg)
		P.nimg++;
	return slot + 1;
}

/* forget IMAGE (a texture's; deferred until the active frame slot's fence completes) */
void CTIL_N(host_vkp_image_free)(uint32_t image)
{
	uint32_t s = active_retire_slot();
	if (image == 0 || image > P.nimg || !P.img[image - 1].image)
		return;
	if (image == P.last_shown_img) {
		if (P.read_stale)
			materialize_headless_readback();
		P.last_shown_img = 0;
	}
	if (P.lazy_wb.valid && P.lazy_wb.image == image)
		materialize_lazy_writeback();
	if (P.recording || P.submitted[0] || P.submitted[1]) {
		if (P.nretire[s] < MAX_IMAGES) {
			P.retire[s][P.nretire[s]++] = P.img[image - 1];
			memset(&P.img[image - 1], 0, sizeof P.img[image - 1]);
			return;
		}
		device_wait_idle();
		drain_retire(0);
		drain_retire(1);
	}
	destroy_image(&P.img[image - 1]);
}

/* the generation of IMAGE's number: another once the number went to another image */
uint32_t CTIL_N(host_vkp_image_gen)(uint32_t image)
{
	return image == 0 || image > MAX_IMAGES ? 0 : P.img_gen[image - 1];
}

uint64_t CTIL_N(host_vkp_image_handle)(uint32_t image)
{
	if (image == 0 || image > P.nimg)
		return 0;
	return (uint64_t)(uintptr_t)P.img[image - 1].image;
}

/* move IMAGE to what it is used as next, in the frame's commands: 0 attachment, 1 sampled,
   2 transfer source, 3 transfer destination, 4 storage (GENERAL; outside a rendering), 5 a colour
   attachment its draws read in place (GENERAL; src/present/frame.lisp) */
void CTIL_N(host_vkp_image_use)(uint32_t image, uint32_t use)
{
	struct target *t;
	VkImageLayout want;
	if (image == 0 || image > P.nimg || !P.img[image - 1].image)
		return;
	t = &P.img[image - 1];
	switch (use) {
	case 0: want = attachment_layout(t->format); break;
	/* a texture has no depth attachment usage, which DEPTH_STENCIL_READ_ONLY needs */
	case 1: want = t->depth && !(t->flags & 8) ? VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL
				: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL; break;
	case 2: want = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL; break;
	case 4: want = VK_IMAGE_LAYOUT_GENERAL; break;
	case 5: want = t->depth ? attachment_layout(t->format) : VK_IMAGE_LAYOUT_GENERAL; break;
	default: want = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL; break;
	}
	if (want == t->layout)
		return;
	CTIL_N(host_vkp_frame_begin)();
	barrier(P.cb[P.slot], t->image, t->format, t->layout, want);
	t->layout = want;
}

/* record a copy of the upload buffer at OFFSET (tightly packed rows) into LEVEL, LAYER, box (X, Y, Z)
   WIDTH x HEIGHT x DEPTH of IMAGE; ASPECT (0 = image's depth/color default, else VkImageAspectFlags).
   The image is moved to transfer destination first */
void CTIL_N(host_vkp_tex_cpu_begin)(uint32_t offset, uint32_t bytes)
{
	P.tex_cpu_len = 0;
	if (!P.open || !P.host_image_copy || P.up_cached || bytes == 0 || bytes > (64u * 1024u * 1024u))
		return;
	if (bytes > P.tex_cpu_cap) {
		uint32_t ncap = P.tex_cpu_cap ? P.tex_cpu_cap : (1u * 1024u * 1024u);
		uint8_t *nbuf;
		while (ncap < bytes)
			ncap = (ncap <= (32u * 1024u * 1024u)) ? (ncap * 2u) : (64u * 1024u * 1024u);
		nbuf = (uint8_t *)realloc(P.tex_cpu_buf, ncap);
		if (!nbuf)
			return;
		P.tex_cpu_buf = nbuf;
		P.tex_cpu_cap = ncap;
	}
	P.tex_cpu_base = offset;
	P.tex_cpu_len = bytes;
}

void CTIL_N(host_vkp_tex_cpu_end)(void)
{
	P.tex_cpu_len = 0;
}

void CTIL_N(host_vkp_texture_copy_box)(uint32_t image, uint32_t level, uint32_t layer, uint32_t x, uint32_t y,
	uint32_t z, uint32_t width, uint32_t height, uint32_t depth, uint32_t offset, uint32_t aspect)
{
	struct target *t;
	VkBufferImageCopy c;
	uint32_t eff_d, mw, mh, md;
	int from_cpu = 0;
	uint32_t cpu_off = 0, cpu_len = 0;
	if (!P.open || image == 0 || image > P.nimg || !P.img[image - 1].image || width == 0 || height == 0 ||
	    P.up_chunk == 0 || (offset / P.up_chunk) >= P.up_n) {
		P.tex_cpu_len = 0;
		return;
	}
	t = &P.img[image - 1];
	eff_d = depth ? depth : 1u;
	mw = level < 32 ? (t->width >> level) : 0u;
	mh = level < 32 ? (t->height >> level) : 0u;
	md = level < 32 ? ((t->extent ? t->extent : 1u) >> level) : 0u;
	if (!mw)
		mw = 1u;
	if (!mh)
		mh = 1u;
	if (!md)
		md = 1u;
	if (level >= t->levels || layer >= t->layers ||
	    (uint64_t)x + width > mw || (uint64_t)y + height > mh || (uint64_t)z + eff_d > md) {
		P.tex_cpu_len = 0;
		return;
	}
	if (P.tex_cpu_len) {
		if (offset >= P.tex_cpu_base && (offset - P.tex_cpu_base) < P.tex_cpu_len) {
			from_cpu = 1;
			cpu_off = offset - P.tex_cpu_base;
			cpu_len = P.tex_cpu_len - cpu_off;
		} else {
			fprintf(stderr,
				CTIL_NAME ": vkp texture copy offset %u outside staged CPU scratch [%u, +%u); refused\n",
				(unsigned)offset, (unsigned)P.tex_cpu_base, (unsigned)P.tex_cpu_len);
			P.tex_cpu_len = 0;
			return;
		}
	}
#if defined(VK_EXT_host_image_copy)
	/* Direct host-to-image copy for newly allocated (UNDEFINED) eligible 2D textures,
	   skipping the GPU staging buffer copy and command-buffer barrier.
	   Only run when the source pointer is CPU-cached (never read back Write-Combined ReBAR VRAM). */
	if ((P.up_cached || from_cpu) && t->host_transfer && P.host_image_copy && !t->depth && !aspect &&
	    !(t->flags & 3u) && eff_d == 1u && t->levels == 1u && t->layers == 1u &&
	    t->layout == VK_IMAGE_LAYOUT_UNDEFINED) {
		const uint8_t *src_ptr =
			from_cpu ? (P.tex_cpu_buf + cpu_off) : (P.up_ptr[up_index(offset)] + (offset % P.up_chunk));
		VkHostImageLayoutTransitionInfoEXT tr;
		VkMemoryToImageCopyEXT region;
		VkCopyMemoryToImageInfoEXT ci;
		memset(&tr, 0, sizeof tr);
		tr.sType = VK_STRUCTURE_TYPE_HOST_IMAGE_LAYOUT_TRANSITION_INFO_EXT;
		tr.image = t->image;
		tr.oldLayout = VK_IMAGE_LAYOUT_UNDEFINED;
		tr.newLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
		tr.subresourceRange.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
		tr.subresourceRange.baseMipLevel = 0;
		tr.subresourceRange.levelCount = t->levels;
		tr.subresourceRange.baseArrayLayer = 0;
		tr.subresourceRange.layerCount = t->layers;
		if (P.transition_image_layout(P.dev, 1, &tr) == VK_SUCCESS) {
			t->layout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
			memset(&region, 0, sizeof region);
			region.sType = VK_STRUCTURE_TYPE_MEMORY_TO_IMAGE_COPY_EXT;
			region.pHostPointer = src_ptr;
			region.imageSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
			region.imageSubresource.mipLevel = level;
			region.imageSubresource.baseArrayLayer = layer;
			region.imageSubresource.layerCount = 1;
			region.imageOffset.x = (int32_t)x;
			region.imageOffset.y = (int32_t)y;
			region.imageOffset.z = (int32_t)z;
			region.imageExtent.width = width;
			region.imageExtent.height = height;
			region.imageExtent.depth = eff_d;
			memset(&ci, 0, sizeof ci);
			ci.sType = VK_STRUCTURE_TYPE_COPY_MEMORY_TO_IMAGE_INFO_EXT;
			ci.dstImage = t->image;
			ci.dstImageLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
			ci.regionCount = 1;
			ci.pRegions = &region;
			if (P.copy_mem_to_image(P.dev, &ci) == VK_SUCCESS) {
				P.hic_uploads++;
				if (from_cpu)
					P.tex_cpu_len = 0;
				return;
			}
		}
	}
#endif
	if (from_cpu) {
		uint32_t k = up_index(offset);
		uint32_t local = offset % P.up_chunk;
		if (k < P.up_n && (uint64_t)local + cpu_len <= P.up_chunk)
			memcpy(P.up_ptr[k] + local, P.tex_cpu_buf + cpu_off, cpu_len);
		P.tex_cpu_len = 0;
	}
	CTIL_N(host_vkp_image_use)(image, 3);
	memset(&c, 0, sizeof c);
	c.bufferOffset = offset % P.up_chunk;
	c.imageSubresource.aspectMask = aspect ? (VkImageAspectFlags)aspect
					       : (t->depth ? VK_IMAGE_ASPECT_DEPTH_BIT : VK_IMAGE_ASPECT_COLOR_BIT);
	c.imageSubresource.mipLevel = level;
	c.imageSubresource.baseArrayLayer = layer;
	c.imageSubresource.layerCount = 1;
	c.imageOffset.x = (int32_t)x;
	c.imageOffset.y = (int32_t)y;
	c.imageOffset.z = (int32_t)z;
	c.imageExtent.width = width;
	c.imageExtent.height = height;
	c.imageExtent.depth = eff_d;
	flush_img_barriers(P.cb[P.slot]);
	vkCmdCopyBufferToImage(P.cb[P.slot], P.up_buf[up_index(offset)], t->image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &c);
}

/* record a copy of the upload buffer at OFFSET (tightly packed rows) into LEVEL, LAYER (or the
   3D level's DEPTH slices) of IMAGE; ASPECT (0 = image's depth/color default, else VkImageAspectFlags).
   The image is moved to transfer destination first */
void CTIL_N(host_vkp_texture_copy_aspect)(uint32_t image, uint32_t level, uint32_t layer, uint32_t width,
	uint32_t height, uint32_t depth, uint32_t offset, uint32_t aspect)
{
	CTIL_N(host_vkp_texture_copy_box)(image, level, layer, 0, 0, 0, width, height, depth, offset, aspect);
}

void CTIL_N(host_vkp_texture_copy)(uint32_t image, uint32_t level, uint32_t layer, uint32_t width,
	uint32_t height, uint32_t depth, uint32_t offset)
{
	CTIL_N(host_vkp_texture_copy_aspect)(image, level, layer, width, height, depth, offset, 0);
}

/* BYTES of wide guest memory at EA into the upload buffer at OFFSET */
void CTIL_N(host_vkp_put_wmem)(uint32_t offset, uint64_t ea, uint32_t bytes)
{
	uint8_t *q = up_at(offset, bytes);
	uint8_t *src;
	uint32_t done = 0;
	if (!q || bytes == 0)
		return;
	src = CTIL_N(wmem_span)(ea, bytes);
	if (CTIL_WMEM_SPAN_OK(src)) {
		memcpy(q, src, bytes);
		return;
	}
	while (done < bytes) {
		uint32_t n = 4096u - (uint32_t)((ea + done) & 4095u);
		if (n > bytes - done)
			n = bytes - done;
		src = CTIL_N(wmem_span)(ea + done, n);
		if (CTIL_WMEM_SPAN_OK(src)) {
			memcpy(q + done, src, n);
		} else {
			uint32_t i;
			for (i = 0; i < n; i++)
				q[done + i] = CTIL_N(host_wmem_read8)(ea + done + i);
		}
		done += n;
	}
}

void CTIL_N(host_vkp_zero)(uint32_t offset, uint32_t bytes)
{
	uint8_t *q = up_at(offset, bytes);
	if (q && bytes)
		memset(q, 0, bytes);
}

/* BYTES of guest memory at EA into the upload buffer at OFFSET, every SWAP bytes reversed (0, 1: none) */
void CTIL_N(host_vkp_put_guest)(uint32_t offset, uint32_t ea, uint32_t bytes, uint32_t swap)
{
	uint8_t *q = up_at(offset, bytes);
	uint8_t *src;
	if (!q || (uint64_t)ea + bytes > 0x100000000ull)
		return;
	src = CTIL_N(mem_span)(ea, bytes);
	if (__builtin_expect(src != NULL, 1)) {
		swap_copy(q, src, bytes, swap);
		return;
	}
	if (swap <= 1) {
		CTIL_N(mem_copy_from)(q, ea, bytes);
		return;
	}
	if (swap <= 4096) {
		uint8_t buf[4096];
		uint32_t step = (4096u / swap) * swap;
		while (bytes >= swap) {
			uint32_t n = bytes < step ? (bytes / swap) * swap : step;
			CTIL_N(mem_copy_from)(buf, ea, n);
			swap_copy(q, buf, n, swap);
			q += n;
			ea += n;
			bytes -= n;
		}
		return;
	}
	{
		uint8_t *tmp = malloc(bytes);
		if (!tmp)
			return;
		CTIL_N(mem_copy_from)(tmp, ea, bytes);
		swap_copy(q, tmp, bytes, swap);
		free(tmp);
	}
}

/* COUNT indices of guest memory at EA, big-endian, 4 bytes each when WIDE else 2, into the upload buffer at OFFSET as
   u32, RESTART_INDEX as all ones when RESTART -> the largest other index but all ones (0 for none), 0xFFFFFFFF when they do not fit:
   a draw's index array in one call rather than a call an index */
uint32_t CTIL_N(host_vkp_put_indices)(uint32_t offset, uint32_t ea, uint32_t count, uint32_t wide, uint32_t restart,
	uint32_t restart_index)
{
	uint32_t size = wide ? 4 : 2, largest = 0, k;
	const uint8_t *s;
	uint8_t *q;
	if ((uint64_t)count * 4 > 0xFFFFFFFFull || (uint64_t)ea + (uint64_t)count * size > 0x100000000ull)
		return 0xFFFFFFFFu;
	q = up_at(offset, count * 4);
	if (!q)
		return 0xFFFFFFFFu;
	s = CTIL_N(mem_span)(ea, count * size);
	for (k = 0; k < count; k++) {
		uint32_t i;
		if (__builtin_expect(s != NULL, 1)) {
			i = wide ? (uint32_t)s[0] << 24 | (uint32_t)s[1] << 16 | (uint32_t)s[2] << 8 | s[3]
				 : (uint32_t)s[0] << 8 | s[1];
			s += size;
		} else {
			uint32_t at = ea + k * size;
			i = wide ? CTIL_N(host_mem_read32)(at) : CTIL_N(host_mem_read16)(at);
		}
		if (restart && i == restart_index)
			i = 0xFFFFFFFFu;
		else if (i != 0xFFFFFFFFu && i > largest)
			largest = i;
		memcpy(q + 4 * (size_t)k, &i, 4);
	}
	return largest;
}

/* QUAD_COUNT sequential quad-list quads from vertex FIRST expanded into 6 * QUAD_COUNT u32 triangle-list
   indices (0, 1, 2, 0, 2, 3 per quad) at OFFSET in one call */
int32_t CTIL_N(host_vkp_put_quad_indices)(uint32_t offset, uint32_t quad_count, uint32_t first)
{
	uint8_t *q;
	uint32_t *out;
	uint32_t i;
	if ((uint64_t)quad_count * 24ull > 0xFFFFFFFFull)
		return -1;
	q = up_at(offset, quad_count * 24u);
	if (!q)
		return -1;
	out = (uint32_t *)q;
	for (i = 0; i < quad_count; i++) {
		uint32_t b = first + i * 4u;
		out[0] = b;
		out[1] = b + 1u;
		out[2] = b + 2u;
		out[3] = b;
		out[4] = b + 2u;
		out[5] = b + 3u;
		out += 6;
	}
	return 0;
}

/* BYTES of the upload space at SRC to DST (both of this frame): a block a draw takes again whole */
/* the RSX's 1872 words of transform constants at OFFSET, zeros after them to BYTES: the words come from the host's
   memory, as the upload buffer is uncached where the GPU is discrete and reading it back is slow */
void CTIL_N(host_vkp_put_constants)(uint32_t offset, const uint32_t *words, uint32_t bytes)
{
	const uint32_t n = 1872 * 4;
	uint8_t *q = up_at(offset, bytes);
	if (!q)
		return;
	memcpy(q, words, bytes < n ? bytes : n);
	if (bytes > n)
		memset(q + n, 0, bytes - n);
}

/* COUNT elements of BYTES of guest memory, STRIDE apart from EA, into the upload buffer STEP apart from OFFSET,
   every SWAP bytes reversed: an array of interleaved vertices, the loop over them here rather than a call each */
void CTIL_N(host_vkp_put_guest_strided)(uint32_t offset, uint32_t ea, uint32_t count, uint32_t stride, uint32_t bytes,
	uint32_t step, uint32_t swap)
{
	uint64_t span = count ? (uint64_t)(count - 1) * step + bytes : 0, from = count ? (uint64_t)(count - 1) * stride + bytes : 0;
	uint8_t *q, *src;
	if (count == 0 || span > 0xFFFFFFFFull || (uint64_t)ea + from > 0x100000000ull)
		return;
	q = up_at(offset, (uint32_t)span);
	if (!q)
		return;
	src = from <= 0xFFFFFFFFull ? CTIL_N(mem_span)(ea, (uint32_t)from) : NULL;
	if (__builtin_expect(src != NULL, 1)) {
		swap_copy_strided(q, src, count, bytes, stride, step, swap);
		return;
	}
	{
		uint8_t stack[256];
		uint8_t *tmp = bytes <= sizeof stack ? stack : malloc(bytes);
		uint32_t k;
		if (!tmp)
			return;
		for (k = 0; k < count; k++) {
			uint32_t src_ea = (uint32_t)(ea + (uint64_t)k * stride);
			uint8_t *dst = q + (size_t)k * step;
			if (swap <= 1) {
				CTIL_N(mem_copy_from)(dst, src_ea, bytes);
			} else {
				const uint8_t *sp = CTIL_N(mem_span)(src_ea, bytes);
				if (sp) {
					swap_copy(dst, sp, bytes, swap);
				} else {
					CTIL_N(mem_copy_from)(tmp, src_ea, bytes);
					swap_copy(dst, tmp, bytes, swap);
				}
			}
		}
		if (tmp != stack)
			free(tmp);
	}
}

/* record a copy of WIDTH x HEIGHT texels at (X, Y) of level 0, layer 0 of IMAGE (ASPECT 0 = default
   depth/color, else VkImageAspectFlags) to the write-back buffer at OFFSET -> 0, or -1 when it does not fit */
int32_t CTIL_N(host_vkp_read_image_rect)(uint32_t image, uint32_t x, uint32_t y, uint32_t width, uint32_t height,
	uint32_t offset, uint32_t texel_bytes, uint32_t aspect)
{
	struct target *t;
	VkBufferImageCopy c;
	VkImageLayout was;
	if (!P.open || image == 0 || image > P.nimg || !P.img[image - 1].image || width == 0 || height == 0 ||
	    texel_bytes == 0)
		return -1;
	t = &P.img[image - 1];
	if ((uint64_t)x + width > t->width || (uint64_t)y + height > t->height)
		return -1;
	if ((uint64_t)offset + (uint64_t)width * height * texel_bytes > WRITEBACK_SIZE)
		return -1;
	was = t->layout;
	CTIL_N(host_vkp_image_use)(image, 2);
	memset(&c, 0, sizeof c);
	c.bufferOffset = offset;
	c.imageSubresource.aspectMask = aspect ? (VkImageAspectFlags)aspect
					       : (t->depth ? VK_IMAGE_ASPECT_DEPTH_BIT : VK_IMAGE_ASPECT_COLOR_BIT);
	c.imageSubresource.layerCount = 1;
	c.imageOffset.x = (int32_t)x;
	c.imageOffset.y = (int32_t)y;
	c.imageExtent.width = width;
	c.imageExtent.height = height;
	c.imageExtent.depth = 1;
	flush_img_barriers(P.cb[P.slot]);
	vkCmdCopyImageToBuffer(P.cb[P.slot], t->image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, P.wb_buf, 1, &c);
	if (was != VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL && was != VK_IMAGE_LAYOUT_UNDEFINED) {
		barrier(P.cb[P.slot], t->image, t->format, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, was);
		t->layout = was;
	}
	return 0;
}

/* record a blit of WIDTH x HEIGHT texels of level 0, layer 0 of colour image SRC onto DST's, nearest: the
   device's own reading of SRC's format (a compressed one decoded) written in DST's. SRC is moved to transfer
   source and DST to transfer destination first; the caller makes sure both formats can blit (format features
   bits 6 and 7) -> 1, or 0 when it was not recorded */
uint32_t CTIL_N(host_vkp_image_blit)(uint32_t src, uint32_t dst, uint32_t level, uint32_t layer, uint32_t width,
	uint32_t height)
{
	struct target *s, *d;
	VkImageBlit b;
	if (!P.open || src == 0 || src > P.nimg || !P.img[src - 1].image || dst == 0 || dst > P.nimg ||
	    !P.img[dst - 1].image || src == dst || width == 0 || height == 0)
		return 0;
	s = &P.img[src - 1];
	d = &P.img[dst - 1];
	if (s->depth || d->depth || width > s->width || height > s->height || level >= (d->levels ? d->levels : 1u) ||
	    layer >= (d->layers ? d->layers : 1u) || width > (d->width >> level ? d->width >> level : 1u) ||
	    height > (d->height >> level ? d->height >> level : 1u))
		return 0;
	CTIL_N(host_vkp_image_use)(src, 2);
	CTIL_N(host_vkp_image_use)(dst, 3);
	flush_img_barriers(P.cb[P.slot]);
	/* one format: a copy, which every colour format can (a blit is a feature of the format's) */
	if (s->format == d->format) {
		VkImageCopy c;
		memset(&c, 0, sizeof c);
		c.srcSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
		c.srcSubresource.layerCount = 1;
		c.dstSubresource = c.srcSubresource;
		c.dstSubresource.mipLevel = level;
		c.dstSubresource.baseArrayLayer = layer;
		c.extent.width = width;
		c.extent.height = height;
		c.extent.depth = 1;
		vkCmdCopyImage(P.cb[P.slot], s->image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, d->image,
			VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &c);
		return 1;
	}
	memset(&b, 0, sizeof b);
	b.srcSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	b.srcSubresource.layerCount = 1;
	b.dstSubresource = b.srcSubresource;
	b.dstSubresource.mipLevel = level;
	b.dstSubresource.baseArrayLayer = layer;
	b.srcOffsets[1].x = (int32_t)width;
	b.srcOffsets[1].y = (int32_t)height;
	b.srcOffsets[1].z = 1;
	b.dstOffsets[1] = b.srcOffsets[1];
	vkCmdBlitImage(P.cb[P.slot], s->image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, d->image,
		VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &b, VK_FILTER_NEAREST);
	return 1;
}

/* record a copy of WIDTH x HEIGHT texels of level 0, layer 0 of IMAGE (ASPECT 0 = default depth/color,
   else VkImageAspectFlags) to the write-back buffer at OFFSET -> 0, or -1 when it does not fit */
int32_t CTIL_N(host_vkp_read_image_aspect)(uint32_t image, uint32_t width, uint32_t height, uint32_t offset,
	uint32_t texel_bytes, uint32_t aspect)
{
	return CTIL_N(host_vkp_read_image_rect)(image, 0, 0, width, height, offset, texel_bytes, aspect);
}

int32_t CTIL_N(host_vkp_read_image)(uint32_t image, uint32_t width, uint32_t height, uint32_t offset,
	uint32_t texel_bytes)
{
	return CTIL_N(host_vkp_read_image_aspect)(image, width, height, offset, texel_bytes, 0);
}

/* wait until the GPU has run every submitted frame (the write-back buffer is then filled); the older slot first
   (the one recorded next: the newest submission is the other), so the hashes of host_vkp_hash_later are made in
   their frames' order */
void CTIL_N(host_vkp_wait)(void)
{
	uint32_t i;
	if (!P.open)
		return;
	for (i = 0; i < FRAMES_IN_FLIGHT; i++) {
		uint32_t s = (P.slot + i) % FRAMES_IN_FLIGHT;
		if (P.submitted[s]) {
			vkWaitForFences(P.dev, 1, &P.fence[s], VK_TRUE, UINT64_MAX);
			vkResetFences(P.dev, 1, &P.fence[s]);
			P.submitted[s] = 0;
			slot_done(s);
		}
	}
	if (!P.recording) {
		drain_retire(0);
		drain_retire(1);
	}
}

/* wait ONLY for the most recently submitted slot's fence (PR 7 per-slot readback wait),
   preserving FIFO deferred-hash order if both slots carry deferred hashes */
void CTIL_N(host_vkp_wait_last)(void)
{
	uint32_t s = P.last_submit_slot;
	uint32_t other;
	if (!P.open || s >= FRAMES_IN_FLIGHT)
		return;
	if (!P.submitted[0] && !P.submitted[1])
		return;
	other = (P.in_flight > 1u) ? (s ^ 1u) : s;
	if (other != s && P.submitted[other] && P.hash_px[other] && P.hash_px[s]) {
		vkWaitForFences(P.dev, 1, &P.fence[other], VK_TRUE, UINT64_MAX);
		vkResetFences(P.dev, 1, &P.fence[other]);
		P.submitted[other] = 0;
		slot_done(other);
	}
	if (P.submitted[s]) {
		vkWaitForFences(P.dev, 1, &P.fence[s], VK_TRUE, UINT64_MAX);
		vkResetFences(P.dev, 1, &P.fence[s]);
		P.submitted[s] = 0;
		slot_done(s);
	}
}

/* BYTES of the write-back buffer at OFFSET into guest memory at EA, every SWAP bytes reversed */
void CTIL_N(host_vkp_get_guest)(uint32_t ea, uint32_t offset, uint32_t bytes, uint32_t swap)
{
	uint8_t *dst;
	const uint8_t *src;
	if ((uint64_t)offset + bytes > WRITEBACK_SIZE || (uint64_t)ea + bytes > 0x100000000ull)
		return;
	dst = CTIL_N(mem_span)(ea, bytes);
	src = P.wb_ptr + offset;
	if (__builtin_expect(dst != NULL, 1)) {
		swap_copy(dst, src, bytes, swap);
		return;
	}
	if (swap <= 1) {
		CTIL_N(mem_copy_to)(ea, src, bytes);
		return;
	}
	if (swap <= 4096) {
		uint8_t buf[4096];
		uint32_t step = (4096u / swap) * swap;
		while (bytes >= swap) {
			uint32_t n = bytes < step ? (bytes / swap) * swap : step;
			swap_copy(buf, src, n, swap);
			CTIL_N(mem_copy_to)(ea, buf, n);
			src += n;
			ea += n;
			bytes -= n;
		}
		return;
	}
	{
		uint8_t *tmp = malloc(bytes);
		if (!tmp)
			return;
		swap_copy(tmp, src, bytes, swap);
		CTIL_N(mem_copy_to)(ea, tmp, bytes);
		free(tmp);
	}
}

/* HEIGHT packed rows of ROW_BYTES from the write-back buffer at OFFSET into guest memory at EA with
   stride DST_PITCH, every SWAP bytes reversed, in one call */
void CTIL_N(host_vkp_get_guest_rect)(uint32_t ea, uint32_t offset, uint32_t row_bytes, uint32_t height,
	uint32_t dst_pitch, uint32_t swap)
{
	uint32_t y;
	uint64_t total_src, total_dst;
	uint8_t *dst_span;
	if (!P.wb_ptr || row_bytes == 0 || height == 0)
		return;
	if (dst_pitch < row_bytes)
		dst_pitch = row_bytes;
	total_src = (uint64_t)offset + (uint64_t)row_bytes * height;
	total_dst = (uint64_t)ea + (uint64_t)(height - 1u) * dst_pitch + row_bytes;
	if (total_src > WRITEBACK_SIZE || total_dst > 0x100000000ull)
		return;
	dst_span = CTIL_N(mem_span)(ea, (uint32_t)(total_dst - ea));
	if (__builtin_expect(dst_span != NULL, 1)) {
		const uint8_t *src = P.wb_ptr + offset;
		if (dst_pitch == row_bytes) {
			swap_copy(dst_span, src, row_bytes * height, swap);
			return;
		}
		for (y = 0; y < height; y++)
			swap_copy(dst_span + (size_t)y * dst_pitch, src + (size_t)y * row_bytes, row_bytes, swap);
		return;
	}
	for (y = 0; y < height; y++)
		CTIL_N(host_vkp_get_guest)((uint32_t)(ea + (uint64_t)y * dst_pitch), offset + y * row_bytes, row_bytes,
					   swap);
}

/* materialize any deferred surface write-back on demand (pixel/dump/free) without stalling regular frames */
static void materialize_lazy_writeback(void)
{
	struct target *t;
	VkCommandBuffer cb;
	VkBufferImageCopy c;
	VkImageLayout was;
	uint32_t image, width, height, texel_bytes, ea, dst_pitch, swap;
	if (!P.open || !P.lazy_wb.valid)
		return;
	image = P.lazy_wb.image;
	width = P.lazy_wb.width;
	height = P.lazy_wb.height;
	texel_bytes = P.lazy_wb.texel_bytes;
	ea = P.lazy_wb.ea;
	dst_pitch = P.lazy_wb.dst_pitch;
	swap = P.lazy_wb.swap;
	P.lazy_wb.valid = 0;
	if (image == 0 || image > P.nimg || !P.img[image - 1].image || width == 0 || height == 0 ||
	    (uint64_t)width * height * texel_bytes > WRITEBACK_SIZE)
		return;
	settle();
	t = &P.img[image - 1];
	was = t->layout;
	cb = one_shot_begin();
	if (!cb)
		return;
	if (was != VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL)
		barrier(cb, t->image, t->format, was, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
	memset(&c, 0, sizeof c);
	c.bufferOffset = 0;
	c.imageSubresource.aspectMask = t->depth ? VK_IMAGE_ASPECT_DEPTH_BIT : VK_IMAGE_ASPECT_COLOR_BIT;
	c.imageSubresource.layerCount = 1;
	c.imageExtent.width = width;
	c.imageExtent.height = height;
	c.imageExtent.depth = 1;
	vkCmdCopyImageToBuffer(cb, t->image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, P.wb_buf, 1, &c);
	if (was != VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL)
		barrier(cb, t->image, t->format, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, was);
	one_shot_end(cb);
	CTIL_N(host_vkp_get_guest_rect)(ea, 0, width * texel_bytes, height, dst_pitch, swap);
}

/* register a lazy display/surface write-back: elided across frames until host_vkp_pixel/dump/free */
int32_t CTIL_N(host_vkp_defer_writeback)(uint32_t image, uint32_t width, uint32_t height, uint32_t texel_bytes,
	uint32_t ea, uint32_t dst_pitch, uint32_t swap)
{
	if (!P.open || image == 0 || image > P.nimg || !P.img[image - 1].image || width == 0 || height == 0 ||
	    (uint64_t)width * height * texel_bytes > WRITEBACK_SIZE)
		return -1;
	P.lazy_wb.valid = 1;
	P.lazy_wb.image = image;
	P.lazy_wb.width = width;
	P.lazy_wb.height = height;
	P.lazy_wb.texel_bytes = texel_bytes;
	P.lazy_wb.ea = ea;
	P.lazy_wb.dst_pitch = dst_pitch;
	P.lazy_wb.swap = swap;
	return 0;
}

/* a word of the write-back buffer (little-endian), BYTES 1, 2 or 4 */
uint32_t CTIL_N(host_vkp_get)(uint32_t offset, uint32_t bytes)
{
	uint32_t v = 0;
	if ((uint64_t)offset + bytes > WRITEBACK_SIZE || bytes > 4)
		return 0;
	memcpy(&v, P.wb_ptr + offset, bytes);
	return v;
}

/* COUNT 32-bit words of the write-back buffer at OFFSET into WORDS from word FROM in one copy */
void CTIL_N(host_vkp_get_span)(uint32_t offset, uint32_t *words, uint32_t from, uint32_t count)
{
	uint64_t bytes = (uint64_t)count * 4u;
	if (!P.wb_ptr || count == 0 || from > PUT_SPAN_MAX || count > PUT_SPAN_MAX - from ||
	    (uint64_t)offset + bytes > WRITEBACK_SIZE)
		return;
	memcpy(words + from, P.wb_ptr + offset, (size_t)bytes);
}

/* the 64-bit FNV-1a of PIXELS RGBA8 pixels at P, each pixel's R G B taken as one word R << 16 | G << 8 | B (alpha
   left out): the PS2's picture hash, the CPU's (src/sys/ps2/present.lisp) */
static uint64_t hash_rgb(const uint8_t *p, uint32_t pixels)
{
	uint64_t h = 0xCBF29CE484222325ull;
	uint32_t i;
	for (i = 0; i < pixels; i++, p += 4)
		h = (h ^ ((uint32_t)p[0] << 16 | (uint32_t)p[1] << 8 | p[2])) * 0x100000001B3ull;
	return h;
}

/* the hash of PIXELS RGBA8 pixels of the write-back buffer at OFFSET (hash_rgb; after host_vkp_wait), 0 when they
   do not fit: one call for a picture instead of a host_vkp_get a pixel */
uint64_t CTIL_N(host_vkp_hash_rgb)(uint32_t offset, uint32_t pixels)
{
	if ((uint64_t)offset + (uint64_t)pixels * 4 > WRITEBACK_SIZE)
		return 0;
	return hash_rgb(P.wb_ptr + offset, pixels);
}

/* the hash of picture IMAGE (WIDTH x HEIGHT, RGBA8; hash_rgb) without waiting for it: the frame being recorded
   copies it into its slot's hash area, and the hash is made when that slot's fence is next waited for (the slot's
   next frame_begin, host_vkp_wait), after those of the frames before it; host_vkp_hashes and host_vkp_hash_take
   give them. -> 0, or -1 when no frame is recording, the slot's frame copies one already, or it does not fit (the
   caller then hashes it now: host_vkp_read_image, host_vkp_wait, host_vkp_hash_rgb) */
int32_t CTIL_N(host_vkp_hash_later)(uint32_t image, uint32_t width, uint32_t height)
{
	uint32_t s = P.slot;
	if (!P.open || !P.recording || P.hash_px[s] || width == 0 || height == 0 ||
	    (uint64_t)width * height * 4 > HASH_AREA_SIZE)
		return -1;
	if (CTIL_N(host_vkp_read_image)(image, width, height, HASH_AREA(s), 4) != 0)
		return -1;
	P.hash_px[s] = width * height;
	return 0;
}

/* the hashes host_vkp_hash_later made and host_vkp_hash_take has not given yet */
#ifndef CTIL_HOST_BODY_HOST_VKP_HASHES
uint32_t CTIL_N(host_vkp_hashes)(void)
{
	return P.hash_n;
}
#endif

/* the oldest of them, taken; 0 when there is none */
uint64_t CTIL_N(host_vkp_hash_take)(void)
{
	uint64_t h;
	if (P.hash_n == 0)
		return 0;
	h = P.hashes[P.hash_head];
	P.hash_head = (P.hash_head + 1) % HASH_RING;
	P.hash_n--;
	VKP_STATE_SYNC();
	return h;
}

/* ---- the rasterizers' memory ---------------------------------------------------------------------
   A GPU that keeps its frame buffer and textures in one memory of its own (the PS1's VRAM) is
   drawn by compute shaders (src/present/raster.lisp) into a storage image of that memory, R16_UINT
   (the PS1's halfwords) or R32_UINT (the GS's words), kept in the GENERAL layout. A dispatch reads
   its parameters from the upload buffer at a dynamic offset (binding 1) and bulk data (a transfer's
   words, a CLUT) from the whole chunk its parameters lie in (binding 3); a display shader writes the
   output picture (binding 2, RGBA8), which frame_end shows like any image. */

#define RASTER_PARAMS_BYTES 1024

/* the memory: WIDTH x HEIGHT texels of BITS (16 or 32) bits, zero -> 0, or negative */
int32_t CTIL_N(host_vkp_raster_open)(uint32_t width, uint32_t height, uint32_t bits)
{
	VkDescriptorSetLayoutBinding b[4];
	VkDescriptorSetLayoutCreateInfo dl;
	VkDescriptorPoolSize ps[3];
	VkDescriptorPoolCreateInfo pi;
	VkDescriptorSetAllocateInfo ai;
	VkPipelineLayoutCreateInfo li;
	VkImageViewCreateInfo vi;
	VkDescriptorImageInfo ii;
	VkDescriptorBufferInfo bi, bc;
	VkWriteDescriptorSet w[3];
	VkClearColorValue zero;
	VkImageSubresourceRange range;
	VkCommandBuffer cb;
	VkFormat format;
	VkPhysicalDeviceProperties dp;
	uint32_t i;
	if (!P.open)
		return -1;
	if (bits != 16 && bits != 32) {
		fprintf(stderr, "present: raster memory of %u-bit texels: only 16 and 32 are made\n", (unsigned)bits);
		return -1;
	}
	format = bits == 16 ? VK_FORMAT_R16_UINT : VK_FORMAT_R32_UINT;
	if (P.raster.image) {
		if (P.raster.format == (uint32_t)format && P.raster.width == width && P.raster.height == height)
			return 0;
		fprintf(stderr, "present: raster memory %ux%u of %u-bit texels asked, %ux%u of %u-bit texels already open: a run has one\n",
			(unsigned)width, (unsigned)height, (unsigned)bits, (unsigned)P.raster.width,
			(unsigned)P.raster.height, P.raster.format == VK_FORMAT_R16_UINT ? 16u : 32u);
		return -1;
	}
	if (make_image(&P.raster, width, height, format, VK_IMAGE_USAGE_STORAGE_BIT |
		    VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT))
		return -1;
	memset(&vi, 0, sizeof vi);
	vi.sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO;
	vi.image = P.raster.image;
	vi.viewType = VK_IMAGE_VIEW_TYPE_2D;
	vi.format = format;
	vi.subresourceRange.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	vi.subresourceRange.levelCount = 1;
	vi.subresourceRange.layerCount = 1;
	if (vkCreateImageView(P.dev, &vi, NULL, &P.raster.view) != VK_SUCCESS)
		return -1;
	memset(b, 0, sizeof b);
	for (i = 0; i < 4; i++) {
		b[i].binding = i;
		b[i].descriptorCount = 1;
		b[i].stageFlags = VK_SHADER_STAGE_COMPUTE_BIT;
	}
	b[0].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
	b[1].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC;
	b[2].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
	b[3].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
	memset(&dl, 0, sizeof dl);
	dl.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
	dl.bindingCount = 4;
	dl.pBindings = b;
	if (vkCreateDescriptorSetLayout(P.dev, &dl, NULL, &P.raster_set_layout) != VK_SUCCESS)
		return -1;
	CTIL_N(vk_record_set_layout)(P.raster_set_layout, &dl);
	memset(&li, 0, sizeof li);
	li.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO;
	li.setLayoutCount = 1;
	li.pSetLayouts = &P.raster_set_layout;
	if (vkCreatePipelineLayout(P.dev, &li, NULL, &P.raster_layout) != VK_SUCCESS)
		return -1;
	CTIL_N(vk_record_pipeline_layout)(P.raster_layout, &li);
	vkGetPhysicalDeviceProperties(P.pd, &dp);
	P.raster_data_range = P.up_chunk < dp.limits.maxStorageBufferRange ? P.up_chunk
		: dp.limits.maxStorageBufferRange & ~3u;
	ps[0].type = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
	ps[0].descriptorCount = 2;
	ps[1].type = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC;
	ps[1].descriptorCount = 1;
	ps[2].type = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
	ps[2].descriptorCount = 1;
	memset(&pi, 0, sizeof pi);
	pi.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO;
	ps[0].descriptorCount *= 2u * P.up_n;
	ps[1].descriptorCount *= 2u * P.up_n;
	ps[2].descriptorCount *= 2u * P.up_n;
	pi.maxSets = 2u * P.up_n;
	pi.poolSizeCount = 3;
	pi.pPoolSizes = ps;
	if (vkCreateDescriptorPool(P.dev, &pi, NULL, &P.raster_pool) != VK_SUCCESS)
		return -1;
	for (i = 0; i < P.up_n; i++) {
		memset(&ai, 0, sizeof ai);
		ai.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO;
		ai.descriptorPool = P.raster_pool;
		ai.descriptorSetCount = 1;
		ai.pSetLayouts = &P.raster_set_layout;
		if (vkAllocateDescriptorSets(P.dev, &ai, &P.raster_set[i]) != VK_SUCCESS)
			return -1;
		memset(&ii, 0, sizeof ii);
		ii.imageView = P.raster.view;
		ii.imageLayout = VK_IMAGE_LAYOUT_GENERAL;
		bi.buffer = P.up_buf[i];
		bi.offset = 0;
		bi.range = RASTER_PARAMS_BYTES;
		bc.buffer = P.up_buf[i];
		bc.offset = 0;
		bc.range = P.raster_data_range;
		memset(w, 0, sizeof w);
		w[0].sType = w[1].sType = w[2].sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
		w[0].dstSet = w[1].dstSet = w[2].dstSet = P.raster_set[i];
		w[0].dstBinding = 0;
		w[0].descriptorCount = 1;
		w[0].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
		w[0].pImageInfo = &ii;
		w[1].dstBinding = 1;
		w[1].descriptorCount = 1;
		w[1].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC;
		w[1].pBufferInfo = &bi;
		w[2].dstBinding = 3;
		w[2].descriptorCount = 1;
		w[2].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
		w[2].pBufferInfo = &bc;
		vkUpdateDescriptorSets(P.dev, 3, w, 0, NULL);
	}
	memset(&zero, 0, sizeof zero);
	memset(&range, 0, sizeof range);
	range.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	range.levelCount = 1;
	range.layerCount = 1;
	cb = one_shot_begin();
	if (!cb) {
		destroy_image(&P.raster);
		return -1;
	}
	barrier(cb, P.raster.image, P.raster.format, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_GENERAL);
	vkCmdClearColorImage(cb, P.raster.image, VK_IMAGE_LAYOUT_GENERAL, &zero, 1, &range);
	one_shot_end(cb);
	P.raster.layout = VK_IMAGE_LAYOUT_GENERAL;
	return 0;
}

/* PR 6: allocate dedicated batch records/states buffer in KIND memory (0 host-cached, 1 host-wc, 2 device-mapped)
   and bind it as binding 3 on P.raster_recs_set[0..up_n-1] -> 0 or -1 */
int32_t CTIL_N(host_vkp_recs_open)(uint32_t size, uint32_t kind)
{
	VkMemoryPropertyFlags want;
	VkDescriptorSetAllocateInfo ai;
	VkDescriptorImageInfo ii, oi;
	VkDescriptorBufferInfo bi, bc;
	VkWriteDescriptorSet w[4];
	uint32_t i;
	if (!P.open || !P.raster.image || !P.raster_pool || size == 0)
		return -1;
	if (P.recs_buf) {
		if (P.recs_size >= size)
			return 0;
		return -1;
	}
	if (kind == 2u)
		want = VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT | VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
			VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
	else if (kind == 0u)
		want = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT |
			VK_MEMORY_PROPERTY_HOST_CACHED_BIT;
	else
		want = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
	if (make_buffer_in(size, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT, want, &P.recs_buf, &P.recs_mem, &P.recs_ptr)) {
		/* clean fallback to plain host-visible coherent if requested memory type is unavailable */
		if (make_buffer_in(size, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,
			    VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT,
			    &P.recs_buf, &P.recs_mem, &P.recs_ptr))
			return -1;
	}
	P.recs_size = size;
	P.recs_kind = kind;
	for (i = 0; i < P.up_n; i++) {
		uint32_t nw = 3;
		memset(&ai, 0, sizeof ai);
		ai.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO;
		ai.descriptorPool = P.raster_pool;
		ai.descriptorSetCount = 1;
		ai.pSetLayouts = &P.raster_set_layout;
		if (vkAllocateDescriptorSets(P.dev, &ai, &P.raster_recs_set[i]) != VK_SUCCESS)
			return -1;
		memset(&ii, 0, sizeof ii);
		ii.imageView = P.raster.view;
		ii.imageLayout = VK_IMAGE_LAYOUT_GENERAL;
		bi.buffer = P.up_buf[i];
		bi.offset = 0;
		bi.range = RASTER_PARAMS_BYTES;
		bc.buffer = P.recs_buf;
		bc.offset = 0;
		bc.range = size;
		memset(w, 0, sizeof w);
		w[0].sType = w[1].sType = w[2].sType = w[3].sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
		w[0].dstSet = w[1].dstSet = w[2].dstSet = w[3].dstSet = P.raster_recs_set[i];
		w[0].dstBinding = 0;
		w[0].descriptorCount = 1;
		w[0].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
		w[0].pImageInfo = &ii;
		w[1].dstBinding = 1;
		w[1].descriptorCount = 1;
		w[1].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER_DYNAMIC;
		w[1].pBufferInfo = &bi;
		w[2].dstBinding = 3;
		w[2].descriptorCount = 1;
		w[2].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
		w[2].pBufferInfo = &bc;
		if (P.raster_out && P.img[P.raster_out - 1].view) {
			memset(&oi, 0, sizeof oi);
			oi.imageView = P.img[P.raster_out - 1].view;
			oi.imageLayout = VK_IMAGE_LAYOUT_GENERAL;
			w[3].dstBinding = 2;
			w[3].descriptorCount = 1;
			w[3].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
			w[3].pImageInfo = &oi;
			nw = 4;
		}
		vkUpdateDescriptorSets(P.dev, nw, w, 0, NULL);
	}
	return 0;
}

void CTIL_N(host_vkp_recs_put32)(uint32_t offset, uint32_t value)
{
	if (P.recs_ptr && (uint64_t)offset + 4u <= P.recs_size)
		memcpy(P.recs_ptr + offset, &value, 4);
}

void CTIL_N(host_vkp_recs_put_span)(uint32_t offset, const uint32_t *words, uint32_t from, uint32_t count)
{
	uint64_t bytes = (uint64_t)count * 4u;
	if (!P.recs_ptr || count == 0 || from > PUT_SPAN_MAX || count > PUT_SPAN_MAX - from ||
	    (uint64_t)offset + bytes > P.recs_size)
		return;
	memcpy(P.recs_ptr + offset, words + from, (size_t)bytes);
}

uint64_t CTIL_N(host_vkp_raster_layout)(void)
{
	return (uint64_t)(uintptr_t)P.raster_layout;
}

/* the bytes from a chunk's start that binding 3 reaches: data a shader reads lies there */
uint32_t CTIL_N(host_vkp_raster_data_range)(void)
{
	return P.raster.image ? P.raster_data_range : 0u;
}

/* 1 when the device was made with shaderFloat64 (a shader may declare the Float64 capability) */
uint32_t CTIL_N(host_vkp_shader_float64)(void)
{
	return P.open && P.float64 ? 1u : 0u;
}

/* 1 when the device was made with shaderInt64 (a shader may declare the Int64 capability) */
uint32_t CTIL_N(host_vkp_shader_int64)(void)
{
	return P.open && P.int64 ? 1u : 0u;
}

/* a compute pipeline of shader MODULE (entry "main") in the raster layout -> its handle, 0 on failure.
   MODULE is the call's to destroy, made into a pipeline or not; the pipeline lives until close */
uint64_t CTIL_N(host_vkp_raster_pipeline)(uint64_t module)
{
	VkComputePipelineCreateInfo ci;
	VkPipeline pipe;
	VkResult r;
	if (!P.raster_layout || !module) {
		fprintf(stderr, "present: raster pipeline: no %s\n", module ? "layout" : "shader module");
		if (module && P.dev)
			vkDestroyShaderModule(P.dev, (VkShaderModule)(uintptr_t)module, NULL);
		return 0;
	}
	if (P.nraster_pipes == RASTER_PIPES) {
		fprintf(stderr, "present: raster pipeline: %u kept already, all there is room for; this one not made\n",
			(unsigned)P.nraster_pipes);
		vkDestroyShaderModule(P.dev, (VkShaderModule)(uintptr_t)module, NULL);
		return 0;
	}
	memset(&ci, 0, sizeof ci);
	ci.sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO;
	ci.stage.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
	ci.stage.stage = VK_SHADER_STAGE_COMPUTE_BIT;
	ci.stage.module = (VkShaderModule)(uintptr_t)module;
	ci.stage.pName = "main";
	ci.layout = P.raster_layout;
	r = vkCreateComputePipelines(P.dev, P.pipe_cache, 1, &ci, NULL, &pipe);
	vkDestroyShaderModule(P.dev, ci.stage.module, NULL);
	if (r != VK_SUCCESS) {
		fail("vkCreateComputePipelines", r);
		return 0;
	}
	if (P.pipe_cache != VK_NULL_HANDLE)
		CTIL_N(vk_pipeline_cache_used) = 1u;
	P.raster_pipes[P.nraster_pipes++] = pipe;
	return (uint64_t)(uintptr_t)pipe;
}

/* PR 10: hazard-driven raster barrier derived from bufplan-barrier:
   KIND: 0 :none, 1 :wait (execution-only, 0 memory barriers), 2 :visible (memory barrier).
   SRC_STAGE / DST_STAGE: stage bitmask (1 compute, 2 transfer, 3 compute|transfer) */
void CTIL_N(host_vkp_raster_barrier)(uint32_t kind, uint32_t src_stage, uint32_t dst_stage)
{
	VkPipelineStageFlags ss = 0, ds = 0;
	VkMemoryBarrier mb;
	if (!P.open || kind == 0 || src_stage == 0 || dst_stage == 0)
		return;
	CTIL_N(host_vkp_frame_begin)();
	flush_img_barriers(P.cb[P.slot]);
	if (src_stage & 1u) ss |= VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT;
	if (src_stage & 2u) ss |= VK_PIPELINE_STAGE_TRANSFER_BIT;
	if (dst_stage & 1u) ds |= VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT;
	if (dst_stage & 2u) ds |= VK_PIPELINE_STAGE_TRANSFER_BIT;
	if (kind == 1u) {
		vkCmdPipelineBarrier(P.cb[P.slot], ss, ds, 0, 0, NULL, 0, NULL, 0, NULL);
		return;
	}
	memset(&mb, 0, sizeof mb);
	mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
	if (src_stage & 1u) mb.srcAccessMask |= VK_ACCESS_SHADER_WRITE_BIT;
	if (src_stage & 2u) mb.srcAccessMask |= VK_ACCESS_TRANSFER_WRITE_BIT;
	if (dst_stage & 1u) mb.dstAccessMask |= VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT;
	if (dst_stage & 2u) mb.dstAccessMask |= VK_ACCESS_TRANSFER_READ_BIT | VK_ACCESS_TRANSFER_WRITE_BIT;
	vkCmdPipelineBarrier(P.cb[P.slot], ss, ds, 0, 1, &mb, 0, NULL, 0, NULL);
}

/* in the frame: PIPELINE over GX x GY workgroups with the parameters at OFFSET of the upload
   buffer; caller emits the exact pre-pass hazard barrier via host_vkp_raster_barrier */
void CTIL_N(host_vkp_raster_dispatch)(uint64_t pipeline, uint32_t offset, uint32_t gx, uint32_t gy)
{
	if (!P.open || !P.raster_layout || !pipeline || gx == 0 || gy == 0 ||
	    P.up_chunk == 0 || (offset / P.up_chunk) >= P.up_n ||
	    (uint64_t)(offset % P.up_chunk) + RASTER_PARAMS_BYTES > P.up_chunk)
		return;
	CTIL_N(host_vkp_frame_begin)();
	CTIL_N(host_vk_cmd_bind_pipeline)((uint64_t)(uintptr_t)P.cb[P.slot], VK_PIPELINE_BIND_POINT_COMPUTE, pipeline);
	{
		uint32_t local = offset % P.up_chunk;
		vkCmdBindDescriptorSets(P.cb[P.slot], VK_PIPELINE_BIND_POINT_COMPUTE, P.raster_layout, 0, 1,
			&P.raster_set[up_index(offset)], 1, &local);
	}
	flush_img_barriers(P.cb[P.slot]);
	vkCmdDispatch(P.cb[P.slot], gx, gy, 1);
}

void CTIL_N(host_vkp_raster_dispatch_recs)(uint64_t pipeline, uint32_t offset, uint32_t gx, uint32_t gy)
{
	VkDescriptorSet set;
	if (!P.open || !P.raster_layout || !pipeline || gx == 0 || gy == 0 ||
	    P.up_chunk == 0 || (offset / P.up_chunk) >= P.up_n ||
	    (uint64_t)(offset % P.up_chunk) + RASTER_PARAMS_BYTES > P.up_chunk)
		return;
	CTIL_N(host_vkp_frame_begin)();
	CTIL_N(host_vk_cmd_bind_pipeline)((uint64_t)(uintptr_t)P.cb[P.slot], VK_PIPELINE_BIND_POINT_COMPUTE, pipeline);
	{
		uint32_t k = up_index(offset);
		uint32_t local = offset % P.up_chunk;
		set = P.recs_buf ? P.raster_recs_set[k] : P.raster_set[k];
		vkCmdBindDescriptorSets(P.cb[P.slot], VK_PIPELINE_BIND_POINT_COMPUTE, P.raster_layout, 0, 1,
			&set, 1, &local);
	}
	flush_img_barriers(P.cb[P.slot]);
	vkCmdDispatch(P.cb[P.slot], gx, gy, 1);
}

/* the upload buffer at OFFSET (W x H texels, rows packed) into the memory at (X, Y) */
void CTIL_N(host_vkp_raster_upload)(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t offset)
{
	VkBufferImageCopy c;
	uint64_t bytes;
	if (!P.open || !P.raster.image || w == 0 || h == 0 || P.up_chunk == 0 || (offset / P.up_chunk) >= P.up_n ||
	    (uint64_t)x + w > P.raster.width || (uint64_t)y + h > P.raster.height)
		return;
	bytes = (uint64_t)w * h * (P.raster.format == VK_FORMAT_R16_UINT ? 2u : 4u);
	if ((uint64_t)(offset % P.up_chunk) + bytes > P.up_chunk)
		return;
	CTIL_N(host_vkp_frame_begin)();
	memset(&c, 0, sizeof c);
	c.bufferOffset = offset % P.up_chunk;
	c.imageSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	c.imageSubresource.layerCount = 1;
	c.imageOffset.x = (int32_t)x;
	c.imageOffset.y = (int32_t)y;
	c.imageExtent.width = w;
	c.imageExtent.height = h;
	c.imageExtent.depth = 1;
	flush_img_barriers(P.cb[P.slot]);
	vkCmdCopyBufferToImage(P.cb[P.slot], P.up_buf[up_index(offset)], P.raster.image, VK_IMAGE_LAYOUT_GENERAL, 1, &c);
}

/* the memory's rectangle (X, Y, W, H) into the write-back buffer at OFFSET, rows packed -> 0, or -1
   when it does not fit (host_vkp_flush and host_vkp_wait, then host_vkp_get read it) */
int32_t CTIL_N(host_vkp_raster_read)(uint32_t x, uint32_t y, uint32_t w, uint32_t h, uint32_t offset)
{
	VkBufferImageCopy c;
	if (!P.open || !P.raster.image || w == 0 || h == 0 ||
	    (uint64_t)x + w > P.raster.width || (uint64_t)y + h > P.raster.height ||
	    (uint64_t)offset + (uint64_t)w * h * (P.raster.format == VK_FORMAT_R16_UINT ? 2u : 4u) > WRITEBACK_SIZE)
		return -1;
	CTIL_N(host_vkp_frame_begin)();
	memset(&c, 0, sizeof c);
	c.bufferOffset = offset;
	c.imageSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	c.imageSubresource.layerCount = 1;
	c.imageOffset.x = (int32_t)x;
	c.imageOffset.y = (int32_t)y;
	c.imageExtent.width = w;
	c.imageExtent.height = h;
	c.imageExtent.depth = 1;
	flush_img_barriers(P.cb[P.slot]);
	vkCmdCopyImageToBuffer(P.cb[P.slot], P.raster.image, VK_IMAGE_LAYOUT_GENERAL, P.wb_buf, 1, &c);
	return 0;
}

/* PR 7 (V6): copy NRUNS disjoint runs of GS pages (each STARTS[i]..STARTS[i]+COUNTS[i]-1, 2 rows per page)
   from the raster image into P.wb_buf at bufferOffset = STARTS[i] * 8192 in ONE vkCmdCopyImageToBuffer */
int32_t CTIL_N(host_vkp_raster_read_runs)(const uint32_t *starts, const uint32_t *counts, uint32_t nruns)
{
	VkBufferImageCopy regs[256];
	uint32_t i;
	if (!P.raster.image || nruns == 0 || nruns > 256 || P.raster.width < 1024 || P.raster.format != VK_FORMAT_R32_UINT)
		return -1;
	for (i = 0; i < nruns; i++) {
		uint32_t p = starts[i], n = counts[i];
		if (n == 0 || p + n > 512 || (uint64_t)(p + n) * 8192u > WRITEBACK_SIZE / 2u ||
		    2u * (p + n) > P.raster.height)
			return -1;
		memset(&regs[i], 0, sizeof regs[i]);
		regs[i].bufferOffset = (VkDeviceSize)p * 8192u;
		regs[i].imageSubresource.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
		regs[i].imageSubresource.layerCount = 1;
		regs[i].imageOffset.x = 0;
		regs[i].imageOffset.y = (int32_t)(2u * p);
		regs[i].imageExtent.width = 1024;
		regs[i].imageExtent.height = 2u * n;
		regs[i].imageExtent.depth = 1;
	}
	CTIL_N(host_vkp_frame_begin)();
	flush_img_barriers(P.cb[P.slot]);
	vkCmdCopyImageToBuffer(P.cb[P.slot], P.raster.image, VK_IMAGE_LAYOUT_GENERAL, P.wb_buf, nruns, regs);
	return 0;
}

/* the output picture, W x H RGBA8, as binding 2 (made again when its size changes) -> its image
   number, 0 on failure */
uint32_t CTIL_N(host_vkp_raster_output)(uint32_t w, uint32_t h)
{
	struct target *t;
	VkImageViewCreateInfo vi;
	VkDescriptorImageInfo ii;
	VkWriteDescriptorSet wr;
	uint32_t slot, k;
	if (!P.raster.image || w == 0 || h == 0)
		return 0;
	if (P.raster_out && P.img[P.raster_out - 1].width == w && P.img[P.raster_out - 1].height == h)
		return P.raster_out;
	/* the set is in the frame's commands: they run first */
	CTIL_N(host_vkp_flush)();
	CTIL_N(host_vkp_wait)();
	device_wait_idle();
	if (P.raster_out) {
		if (P.raster_out == P.last_shown_img) {
			if (P.read_stale)
				materialize_headless_readback();
			P.last_shown_img = 0;
		}
		destroy_image(&P.img[P.raster_out - 1]);
	}
	P.raster_out = 0;
	slot = free_slot();
	if (slot >= MAX_IMAGES)
		return 0;
	t = &P.img[slot];
	if (make_image(t, w, h, VK_FORMAT_R8G8B8A8_UNORM, VK_IMAGE_USAGE_STORAGE_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT)) {
		destroy_image(t);
		return 0;
	}
	memset(&vi, 0, sizeof vi);
	vi.sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO;
	vi.image = t->image;
	vi.viewType = VK_IMAGE_VIEW_TYPE_2D;
	vi.format = VK_FORMAT_R8G8B8A8_UNORM;
	vi.subresourceRange.aspectMask = VK_IMAGE_ASPECT_COLOR_BIT;
	vi.subresourceRange.levelCount = 1;
	vi.subresourceRange.layerCount = 1;
	if (vkCreateImageView(P.dev, &vi, NULL, &t->view) != VK_SUCCESS) {
		destroy_image(t);
		return 0;
	}
	t->layers = t->levels = t->extent = 1;
	CTIL_N(host_vkp_frame_begin)();
	barrier(P.cb[P.slot], t->image, t->format, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_GENERAL);
	t->layout = VK_IMAGE_LAYOUT_GENERAL;
	memset(&ii, 0, sizeof ii);
	ii.imageView = t->view;
	ii.imageLayout = VK_IMAGE_LAYOUT_GENERAL;
	memset(&wr, 0, sizeof wr);
	wr.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
	wr.dstBinding = 2;
	wr.descriptorCount = 1;
	wr.descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
	wr.pImageInfo = &ii;
	for (k = 0; k < P.up_n; k++) {
		wr.dstSet = P.raster_set[k];
		vkUpdateDescriptorSets(P.dev, 1, &wr, 0, NULL);
		if (P.recs_buf && P.raster_recs_set[k]) {
			wr.dstSet = P.raster_recs_set[k];
			vkUpdateDescriptorSets(P.dev, 1, &wr, 0, NULL);
		}
	}
	if (slot == P.nimg)
		P.nimg++;
	P.raster_out = slot + 1;
	return P.raster_out;
}

/* ---- GCN compute programs ------------------------------------------------------------------------
   A PS4 compute dispatch (src/isel/pm4vkwg.lisp) runs in its own pipeline layout: set 0 =
   TEXTURE_BINDINGS combined image samplers then STORAGE_BINDINGS storage images (bindings 20..),
   written per dispatch into a set of comp_pool; set 1 = the programs' set, binding 2 the
   dispatch's data (its tables and the buffers it reads and stores to, host_vkp_upload_to_guest
   copying those back). */

#define STORAGE_BINDINGS 4      /* maxPerStageDescriptorStorageImages is 4 at least */
#define COMPUTE_SETS 4096

static int make_compute_layout(void)
{
	VkDescriptorSetLayoutBinding b[TEXTURE_BINDINGS + STORAGE_BINDINGS];
	VkDescriptorSetLayoutCreateInfo dl;
	VkDescriptorSetLayout sets[2];
	VkPipelineLayoutCreateInfo li;
	VkDescriptorPoolSize ps[2];
	VkDescriptorPoolCreateInfo pi;
	uint32_t i;
	memset(b, 0, sizeof b);
	for (i = 0; i < TEXTURE_BINDINGS + STORAGE_BINDINGS; i++) {
		b[i].binding = i;
		b[i].descriptorType = i < TEXTURE_BINDINGS ? VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER
							   : VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
		b[i].descriptorCount = 1;
		b[i].stageFlags = VK_SHADER_STAGE_COMPUTE_BIT;
	}
	memset(&dl, 0, sizeof dl);
	dl.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
	dl.bindingCount = TEXTURE_BINDINGS + STORAGE_BINDINGS;
	dl.pBindings = b;
	if (vkCreateDescriptorSetLayout(P.dev, &dl, NULL, &P.comp_set_layout) != VK_SUCCESS)
		return -1;
	CTIL_N(vk_record_set_layout)(P.comp_set_layout, &dl);
	sets[0] = P.comp_set_layout;
	sets[1] = P.prog_layout;
	memset(&li, 0, sizeof li);
	li.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO;
	li.setLayoutCount = 2;
	li.pSetLayouts = sets;
	if (vkCreatePipelineLayout(P.dev, &li, NULL, &P.comp_layout) != VK_SUCCESS)
		return -1;
	CTIL_N(vk_record_pipeline_layout)(P.comp_layout, &li);
	ps[0].type = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
	ps[0].descriptorCount = COMPUTE_SETS * TEXTURE_BINDINGS;
	ps[1].type = VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
	ps[1].descriptorCount = COMPUTE_SETS * STORAGE_BINDINGS;
	memset(&pi, 0, sizeof pi);
	pi.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO;
	pi.maxSets = COMPUTE_SETS;
	pi.poolSizeCount = 2;
	pi.pPoolSizes = ps;
	{
		uint32_t s;
		for (s = 0; s < FRAMES_IN_FLIGHT; s++) {
			if (vkCreateDescriptorPool(P.dev, &pi, NULL, &P.comp_pool[s]) != VK_SUCCESS)
				return -1;
		}
	}
	return 0;
}

/* a compute pipeline of shader MODULE (entry "main") in the compute layout -> its handle, 0 on failure */
uint64_t CTIL_N(host_vkp_compute_pipeline)(uint64_t module)
{
	VkComputePipelineCreateInfo ci;
	VkPipeline pipe;
	VkResult r;
	if (!P.open || !module)
		return 0;
	if (!P.comp_layout && make_compute_layout()) {
		fail("the compute layout", VK_ERROR_INITIALIZATION_FAILED);
		return 0;
	}
	memset(&ci, 0, sizeof ci);
	ci.sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO;
	ci.stage.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
	ci.stage.stage = VK_SHADER_STAGE_COMPUTE_BIT;
	ci.stage.module = (VkShaderModule)(uintptr_t)module;
	ci.stage.pName = "main";
	ci.layout = P.comp_layout;
	r = vkCreateComputePipelines(P.dev, P.pipe_cache, 1, &ci, NULL, &pipe);
	if (r != VK_SUCCESS) {
		fail("vkCreateComputePipelines", r);
		return 0;
	}
	if (P.pipe_cache != VK_NULL_HANDLE)
		CTIL_N(vk_pipeline_cache_used) = 1u;
	return (uint64_t)(uintptr_t)pipe;
}

/* in the frame, outside a rendering: PIPELINE over GX x GY x GZ workgroups; set 0 written by the N
   writes at WRITES (VkWriteDescriptorSet, their set filled in here), the data at OFFSET (set 1,
   binding 2). A barrier after: what it stored is seen by the commands that follow */
void CTIL_N(host_vkp_compute_dispatch)(uint64_t pipeline, uint32_t offset, uint32_t n, uint64_t writes,
	uint32_t gx, uint32_t gy, uint32_t gz)
{
	VkWriteDescriptorSet *w = (VkWriteDescriptorSet *)(uintptr_t)writes;
	VkDescriptorSetAllocateInfo ai;
	VkDescriptorSet set;
	VkMemoryBarrier mb;
	uint32_t offsets[3], i;
	if (!P.open || !P.comp_layout || !pipeline || gx == 0 || gy == 0 || gz == 0 ||
	    (n > 0 && !w) || n > TEXTURE_BINDINGS + STORAGE_BINDINGS ||
	    P.up_chunk == 0 || (offset / P.up_chunk) >= P.up_n)
		return;
	CTIL_N(host_vkp_frame_begin)();
	if (P.comp_sets[P.slot] >= COMPUTE_SETS) {
		fprintf(stderr, "present: compute set %u of this frame not allocated: the pool holds %u\n",
			(unsigned)P.comp_sets[P.slot] + 1, (unsigned)COMPUTE_SETS);
		return;
	}
	memset(&ai, 0, sizeof ai);
	ai.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO;
	ai.descriptorPool = P.comp_pool[P.slot];
	ai.descriptorSetCount = 1;
	ai.pSetLayouts = &P.comp_set_layout;
	if (vkAllocateDescriptorSets(P.dev, &ai, &set) != VK_SUCCESS)
		return;
	P.comp_sets[P.slot]++;
	for (i = 0; i < n; i++)
		w[i].dstSet = set;
	if (n)
		vkUpdateDescriptorSets(P.dev, n, w, 0, NULL);
	offsets[0] = prog_offsets[0];
	offsets[1] = prog_offsets[1];
	offsets[2] = offset;
	CTIL_N(host_vk_cmd_bind_pipeline)((uint64_t)(uintptr_t)P.cb[P.slot], VK_PIPELINE_BIND_POINT_COMPUTE, pipeline);
	vkCmdBindDescriptorSets(P.cb[P.slot], VK_PIPELINE_BIND_POINT_COMPUTE, P.comp_layout, 0, 1, &set, 0, NULL);
	bind_program_set(P.cb[P.slot], VK_PIPELINE_BIND_POINT_COMPUTE, P.comp_layout, offsets, up_index(offset));
	flush_img_barriers(P.cb[P.slot]);
	vkCmdDispatch(P.cb[P.slot], gx, gy, gz);
	memset(&mb, 0, sizeof mb);
	mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
	mb.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT;
	mb.dstAccessMask = VK_ACCESS_VERTEX_ATTRIBUTE_READ_BIT | VK_ACCESS_INDEX_READ_BIT
		| VK_ACCESS_UNIFORM_READ_BIT | VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT
		| VK_ACCESS_COLOR_ATTACHMENT_READ_BIT | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT
		| VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT | VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT
		| VK_ACCESS_TRANSFER_READ_BIT | VK_ACCESS_TRANSFER_WRITE_BIT | VK_ACCESS_HOST_READ_BIT;
	vkCmdPipelineBarrier(P.cb[P.slot], VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
		VK_PIPELINE_STAGE_VERTEX_INPUT_BIT | VK_PIPELINE_STAGE_VERTEX_SHADER_BIT
		| VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT | VK_PIPELINE_STAGE_EARLY_FRAGMENT_TESTS_BIT
		| VK_PIPELINE_STAGE_LATE_FRAGMENT_TESTS_BIT | VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT
		| VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT | VK_PIPELINE_STAGE_TRANSFER_BIT
		| VK_PIPELINE_STAGE_HOST_BIT,
		0, 1, &mb, 0, NULL, 0, NULL);
}

/* BYTES of the upload buffer at OFFSET into guest memory at EA (after host_vkp_wait); nothing when it is device memory
   the host only writes (host_vkp_open's mode 16) */
void CTIL_N(host_vkp_upload_to_guest)(uint32_t ea, uint32_t offset, uint32_t bytes)
{
	uint8_t *q = P.open && !P.up_local ? up_at(offset, bytes) : NULL;
	static int said;
	if (P.open && P.up_local && !said++)
		fprintf(stderr, "present: the upload buffer is device memory the host only writes (host_vkp_open's mode "
			"16): it is not read back into guest memory\n");
	if (!q || (uint64_t)ea + bytes > 0x100000000ull)
		return;
	CTIL_N(mem_copy_to)(ea, q, bytes);
}

/* submit what the frame recorded without showing anything (host_vkp_wait waits for it) */
void CTIL_N(host_vkp_flush)(void)
{
	VkSubmitInfo si;
	uint32_t s = P.slot;
	if (!P.open || !P.recording)
		return;
	if (P.q_active && P.qpool[s]) {
		vkCmdEndQuery(P.cb[s], P.qpool[s], P.q_used[s]);
		P.q_used[s]++;
		P.q_active = 0;
	}
	flush_img_barriers(P.cb[s]);
	vkEndCommandBuffer(P.cb[s]);
	memset(&si, 0, sizeof si);
	si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO;
	si.commandBufferCount = 1;
	si.pCommandBuffers = &P.cb[s];
	P.recording = 0;
	P.submitted[s] = (queue_submit(&si, P.fence[s]) == VK_SUCCESS);
	if (P.submitted[s])
		P.last_submit_slot = s;
	if (P.in_flight > 1u)
		P.slot ^= 1u;
}

uint32_t CTIL_N(host_vkp_query_begin)(void)
{
	uint32_t s = P.slot;
	if (!P.open || !P.recording || !P.qpool[s] || P.q_active || P.q_used[s] >= QUERY_POOL_CAP)
		return 0;
	if (P.q_used[s] == 0) {
		P.q_slot_gen[s] = P.q_gen;
		P.q_base[s] = 0;
	}
	vkCmdBeginQuery(P.cb[s], P.qpool[s], P.q_used[s],
			P.occ_precise ? VK_QUERY_CONTROL_PRECISE_BIT : 0);
	P.q_active = 1;
	return 1;
}

void CTIL_N(host_vkp_query_end)(void)
{
	uint32_t s = P.slot;
	if (!P.q_active)
		return;
	vkCmdEndQuery(P.cb[s], P.qpool[s], P.q_used[s]);
	P.q_used[s]++;
	P.q_active = 0;
}

uint32_t CTIL_N(host_vkp_query_room)(void)
{
	uint32_t s = P.slot;
	if (!P.open || !P.qpool[s] || P.q_used[s] >= QUERY_POOL_CAP)
		return 0;
	return QUERY_POOL_CAP - P.q_used[s];
}

void CTIL_N(host_vkp_query_clear)(void)
{
	P.q_accum = 0;
	VKP_STATE_SYNC();
	P.q_gen++;
	if (P.recording) {
		P.q_slot_gen[P.slot] = P.q_gen;
		P.q_base[P.slot] = P.q_used[P.slot];
	}
}

#ifndef CTIL_HOST_BODY_HOST_VKP_QUERY_READ
uint64_t CTIL_N(host_vkp_query_read)(void)
{
	return P.q_accum;
}
#endif
