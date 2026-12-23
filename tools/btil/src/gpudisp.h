/* gpudisp.h - runtime GPU slot discovery as data for ctil (tools/btil/src/gpudisp.c).
 * SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef CTIL_GPUDISP_H
#define CTIL_GPUDISP_H

#include <stdint.h>

#define CTIL_GPU_SLOTS_MAX 16

enum {
	CTIL_GPU_TIER_SOFTWARE = 0,
	CTIL_GPU_TIER_WRAPPER = 1,
	CTIL_GPU_TIER_NATIVE = 2,
	CTIL_GPU_TIER_RAW = 3
};

struct ctil_gpu_slot {
	uint32_t index;
	const char *backend; /* "vk", "amdgpu", "i915", "adreno", ... */
	uint32_t vendor_id;
	uint32_t device_id;
	uint32_t driver_id;
	uint32_t driver_version;
	uint8_t tier;     /* CTIL_GPU_TIER_* */
	uint8_t shadowed; /* 1 when same (vendor, device) has a strictly higher tier */
	uint8_t discrete;
	uint8_t uma;
	uint8_t int64_ok;
	uint8_t ban_opsrem;
	uint32_t compute_queues;
	uint32_t shared_mem_bytes;
	uint32_t max_wg_invocations;
	uint32_t subgroup_size;
	uint32_t wg_size;
	uint64_t vram_mib;
	char name[256];
};

/* Discover currently available GPU slots without filtering candidates out; returns 0..max_slots. */
uint32_t ctil_gpu_discover(struct ctil_gpu_slot *out, uint32_t max_slots);

struct ctil_gpu_probe {
	uint32_t index;
	uint8_t ok;             /* 1 when compute probe executed, verified, and produced timings */
	uint8_t used_timestamp; /* 1 when GPU timestamp queries measured compute throughput */
	uint64_t launch_fs;     /* submit+wait round-trip latency of 1-WG dispatch (fs) */
	uint64_t wg_fs;         /* marginal GPU execution time per 64-invocation ALU workgroup (fs) */
	uint64_t op_fs;         /* effective time per 32-bit ALU op across the device (fs) */
	uint64_t lane_fs;       /* time per dependent 32-bit ALU op in one lane running alone: what each op of an
	                         * item costs when the items are fewer than the device's lanes (fs) */
	uint64_t copy_mbps;     /* host-visible -> device-local copy rate (MB/s), 0 if UMA/unmeasured */
	uint64_t stage_mbps;    /* host-visible staging memcpy rate (MB/s) */
	uint64_t cost_fs;       /* composite 64-WG reference batch cost (launch_fs + 64 * wg_fs, fs) */
	uint32_t wg_size;       /* calibrated compute workgroup size (fastest probed multiple of subgroup size) */
	uint32_t warm_dispatches; /* the full-device dispatches run before launch_fs was timed */
	uint32_t launch_runs;   /* the timings (each the median of 5 noop dispatches) launch_fs is the least of */
};

struct ctil_cpu_probe {
	uint8_t ok;       /* 1 when CPU probe executed and produced timings */
	uint64_t op_fs;   /* effective time per 32-bit ALU op on the host CPU (fs) */
	uint64_t item_fs; /* effective time per 64-step work item on the host CPU (fs) */
	uint64_t stage_mbps;
	uint64_t cycle_fs; /* effective time per core cycle on the host CPU (fs): 1-cycle dependent add chain */
};

/* Run compute calibration probes on slot_index (or all compute-capable slots when slot_index == UINT32_MAX).
 * Returns count of probe records written (0..max_slots); degrades cleanly to 0 on nogpu/xcc/headless. */
uint32_t ctil_gpu_probe(uint32_t slot_index, struct ctil_gpu_probe *out, uint32_t max_slots);

/* Run a fast CPU reference calibration probe matching the GPU ALU probe kernel. */
void ctil_cpu_probe(struct ctil_cpu_probe *out);

/* Split n items in whole gran across nslots (<= CTIL_GPU_SLOTS_MAX) by calibrated
 * launch[k] + items * per[k] (femtoseconds; per[k] == 0 excludes slot k).
 * Mirrors core:gpu-split exactly; returns 1 if at least one slot participates, 0 otherwise. */
int ctil_gpu_split(uint64_t n, uint64_t gran, uint32_t nslots,
                   const uint64_t *launch, const uint64_t *per,
                   uint64_t *out, uint64_t *out_end_fs);

struct ctil_gpu_dispatch_desc {
	uint32_t slot_index;       /* discovered Vulkan slot index */
	const void *code;          /* GLCompute SPIR-V module bytes */
	uint32_t code_bytes;
	const uint32_t *u0_words;  /* set 1 binding 0 uniform buffer words (or NULL) */
	uint32_t u0_word_count;
	uint32_t *buf_words;       /* set 2 binding 0 storage buffer words (in/out) */
	uint32_t buf_word_count;
	uint32_t groups_x;
	uint32_t groups_y;
	uint32_t groups_z;
};

/* Dispatch a compiled grvspv GLCompute SPIR-V kernel on slot_index.
 * Returns 1 on success (buf_words updated in place), 0 on failure / nogpu / xcc / headless. */
int ctil_gpu_dispatch(const struct ctil_gpu_dispatch_desc *desc);

enum {
	CTIL_GPU_BUF_READ = 1,
	CTIL_GPU_BUF_WRITE = 2,
	CTIL_GPU_BUF_SLICE_N = 4 /* every kernel access indexes exact iteration gid (0..n-1): stage min(n, len) */
};

struct ctil_gpu_buf_desc {
	void *host_ptr;            /* base pointer to host array */
	uint32_t len;              /* element count */
	uint8_t elem_bytes;        /* raw host element size: 1, 2, 4, 8 */
	uint8_t signed_elem;       /* 1 for signed integer host element */
	uint8_t flags;             /* CTIL_GPU_BUF_READ | CTIL_GPU_BUF_WRITE | CTIL_GPU_BUF_SLICE_N */
	uint8_t is_float;          /* 1 for single-float */
	const uint64_t *epoch_ptr; /* NULL: upload every dispatch; non-NULL + read-only: VRAM-resident per *epoch_ptr */
};

struct ctil_gpu_scalar_desc {
	uint32_t ctx_off;   /* offset in ctx struct */
	uint8_t size_bytes; /* 1, 2, 4, 8 */
	uint8_t signed_val; /* 1 for signed integer */
	uint8_t is_bool;    /* 1 for boolean */
	uint8_t is_float;   /* 1 for single-float */
	const void *addr;   /* not NULL: the value is there (a global, a slot of a global's struct), not in ctx */
};

struct ctil_gpu_kernel_blob {
	const char *backend; /* "vk", "amdgpu", "dx12", "adreno", ... */
	const void *code;
	uint32_t code_bytes;
	uint8_t needs_int64;
	uint8_t ban_opsrem_ok;
	uint8_t max_u0_params; /* 0 or 16: SPIR-V 16-word u0; 8: RDNA2 8-word kernarg push params */
};

struct ctil_gpu_kernel_desc {
	const struct ctil_gpu_buf_desc *bufs;
	uint32_t nbufs;
	const struct ctil_gpu_scalar_desc *scalars;
	uint32_t nscalars;
	uint64_t ops_per_item;
	uint8_t has_exec_counter;
	uint8_t needs_int64;
	uint8_t ban_opsrem_ok;
	const struct ctil_gpu_kernel_blob *blobs;
	uint32_t nblobs;
	uint64_t cal_lat_fs; /* calibrated single-item lane latency floor (fs, 0 if uncalibrated) */
};

struct ctil_gpu_ro_upload {
	const void *host_ptr;
	uint32_t eff_len;
	uint8_t elem_bytes;
	uint8_t signed_elem;
	uint32_t vram_word_off;
	uint32_t word_count;
	uint64_t epoch;
};

struct ctil_gpu_launch_req {
	uint32_t slot_index;
	const struct ctil_gpu_kernel_blob *blob;
	uint32_t wg_size;
	const uint32_t *u0_words;
	uint32_t u0_word_count;
	uint32_t *buf_words;
	uint32_t buf_word_count;
	uint32_t readback_word_count; /* 0: full buf_word_count; >0: read back only [0..readback_word_count) */
	uint32_t ssbo_min_words;      /* 0: buf_word_count; >0: minimum SSBO capacity in words (for resident pools) */
	const struct ctil_gpu_ro_upload *ro_uploads;
	uint32_t nro_uploads;
	uint32_t groups_x;
	uint32_t groups_y;
	uint32_t groups_z;
	uint32_t exec_counter_out;
	uint64_t est_ns;  /* the batch's price: how many parts it is sent in */
	uint64_t most_ns; /* the most that a part may take, else the batch ends there and the CPU does it */
};

struct ctil_gpu_backend_ops {
	const char *backend;
	int (*upload)(void **handle, const struct ctil_gpu_launch_req *req);
	int (*launch)(void *handle, const struct ctil_gpu_launch_req *req);
	int (*readback)(void *handle, struct ctil_gpu_launch_req *req);
	uint32_t (*counter)(void *handle, const struct ctil_gpu_launch_req *req);
	void (*finish)(void *handle);
};

int ctil_gpu_register_backend(const struct ctil_gpu_backend_ops *ops);
const struct ctil_gpu_backend_ops *ctil_gpu_find_backend(const char *backend);
const struct ctil_gpu_kernel_blob *ctil_gpu_find_blob(const struct ctil_gpu_kernel_desc *kdesc, const char *backend);

struct ctil_gpu_stats {
	uint64_t gpu_dispatches;
	uint64_t cpu_fallbacks;
	uint64_t cpu_priced_skips;
	uint64_t trap_fallbacks; /* dispatches an iteration of trapped on the GPU: run again on the CPU */
	uint64_t long_fallbacks; /* dispatches with a part too long for a device that may draw a screen: run again on the CPU */
	uint64_t small_skips;     /* loops that ctil_passplan_pick left on the CPU unasked: under CTIL_GPU_PROBE_MIN_MC */
	uint64_t no_device_skips; /* and those it had no device with a price for */
	uint64_t device_ns;      /* the wall time of the dispatches whose results were taken, uploads and readbacks too */
	uint32_t last_slot;
	uint32_t last_groups_x;
	uint32_t last_exec_counter;
	const char *last_backend;
	/* the last GPU dispatch: its kernel's key (ctil_gpu_kernel_key of its blob), its iterations, and the wall time
	 * of its upload, launch and readback (fs): a per-kernel calibration's measure (ctil --gpu-calibrate) */
	uint64_t last_key;
	uint32_t last_n;
	uint64_t last_dispatch_fs;
	uint64_t ro_resident_hits;    /* read-only buffers served from VRAM resident arena without upload/readback */
	uint64_t ro_resident_uploads; /* read-only buffers uploaded to VRAM resident arena (cold or epoch bump) */
	uint64_t last_xfer_bytes;     /* actual host<->device bytes transferred on the last GPU dispatch */
};

/* A per-kernel calibration's log (tests/isel/gpucal.cmake): FN is called after each GPU dispatch that ran, with its
 * slot, its kernel's key, its iterations and its kernel's time: the dispatch's wall time less the slot's probed
 * launch and its copies at the probed rate (fs, at least 1). NULL stops it. */
void ctil_gpu_set_dispatch_log(void (*fn)(uint32_t slot, uint64_t key, uint32_t n, uint64_t exec_fs));

/* A kernel's identity across builds and calibrations: FNV-1a 64 of its SPIR-V words, each OpSpecConstant's
 * default value left out (the workgroup size a calibration picks, #2500's SpecId 0). 0 for no words. */
uint64_t ctil_gpu_kernel_key(const uint32_t *words, uint32_t nwords);

/* Transactionally execute an independent loop on any calibrated GPU slot via ctil_gpu_backend_ops
 * or fall back to CPU (ctil_engine_par_for) based on calibrated runtime pricing and probes. */
void ctil_gpu_for(void (*fn)(void *, uint32_t), void *ctx, uint32_t n,
                  const struct ctil_gpu_kernel_desc *kdesc,
                  uint64_t gl, uint64_t gp, uint64_t cp);

void ctil_gpu_get_stats(struct ctil_gpu_stats *out);
/* ctil --gpu-stats: this process says at its end what a GPU did for it, and so does each worker that it forks, when any loop
 * had a kernel (stderr). ctil_gpu_stats_say is a worker's end, which runs no atexit. */
void ctil_gpu_stats_on(void);
void ctil_gpu_stats_say(void);
void ctil_gpu_reset_stats(void);
/* Force GPU fallback for testing: 0 = normal, 1 = pre-launch fallback, 2 = post-launch/pre-commit fallback. */
void ctil_gpu_force_fail(int fail);
/* For tests that check the GPU's results against the CPU's: 1 runs every kernel the build has on the GPU,
 * whatever the price (a dispatch still falls back when it fails or traps); 0 = normal, priced. */
void ctil_gpu_force_gpu(int on);
/* For tests: how long a wait for a device lasts, and about how long a part of a batch (ns; 0: the default). */
void ctil_gpu_limits(uint64_t wait_ns, uint64_t part_ns);
/* For a per-kernel calibration: the dispatch runs only on the slot of probe index INDEX (UINT32_MAX: any, priced). */
void ctil_gpu_force_slot(uint32_t index);

/* Runtime dynamic passplan selection for machine-independent multi-target loops (Phase 1.5 ruling 2(b)). */
enum {
	CTIL_PLAN_SERIAL = 0,
	CTIL_PLAN_WORKERS = 1,
	CTIL_PLAN_GPU = 2
};

/* Load a local calibration cache (ctil --gpu-calibrate / gpucal.txt format: cpu/slot/step/kernel lines)
 * into the runtime passplan cache. Returns 1 on success, 0 on error. */
int ctil_gpu_load_cal(const char *path);

/* Uniform runtime cost selector across CPU 1-thread (serial/lanes), CPU workers, and all runtime-probed
 * or calibrated GPU/accelerator slots. Fast-paths small batches with zero Vulkan initialization. */
int ctil_passplan_pick(uint32_t n, const struct ctil_gpu_kernel_desc *kdesc,
                       uint64_t cpu_small_mc, uint64_t cpu_wrk_start_mc,
                       uint64_t cpu_wrk_per_mc, uint32_t wrk_avail);

/* Runtime domain snapshot: the slots that this run probed, or without ALLOW_PROBE only what a calibration file says, the
 * same in every run (Lisp's %LOOP-PRICES -> passplan-loop-count, and the names of the kept searches). */
struct ctil_rt_domain {
	uint32_t slot;
	const char *backend; /* "vk", "amdgpu", ... (NULL defaults to "vk") */
	uint8_t int64_ok;
	uint64_t launch_fs;
	uint64_t op_fs;
	uint64_t lane_fs;
	uint64_t mbps;
	uint64_t klat_fs; /* per-kernel calibrated or runtime-observed lat_fs (0 if none) */
	uint64_t kper_fs; /* per-kernel calibrated or runtime-observed per_fs (0 if none) */
};
uint32_t ctil_gpu_rt_domains(uint64_t kernel_key, int allow_probe,
                             uint64_t *cpu_cycle_fs_out, uint64_t *step_fs_out,
                             struct ctil_rt_domain *out, uint32_t max_out);

#ifndef CTIL_GPU_FOR_KERNEL
#define CTIL_GPU_FOR_KERNEL(fn, ctx, n, kdesc, gl, gp, cp) ctil_gpu_for((fn), (ctx), (n), (kdesc), (gl), (gp), (cp))
#endif
#ifndef CTIL_PASSPLAN_PICK
#define CTIL_PASSPLAN_PICK(n, kdesc, cs, ws, wp, wa) ctil_passplan_pick((n), (kdesc), (cs), (ws), (wp), (wa))
#endif

#endif
