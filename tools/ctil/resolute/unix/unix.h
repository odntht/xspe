/* unix.h - the unix resolute: host interfaces on POSIX (FreeBSD, Linux).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Every defhost of the description that this resolute provides is defined
 * here, inline where it is on a hot path (guest memory).
 */
#ifndef CTIL_UNIX_H
#define CTIL_UNIX_H

#include <stdint.h>
#include <string.h>

#include "ctilrt.h"
/* the abstract HID state and the pads on it (hid.c is unix.c's) */
#include "../hid/hid.h"
#include "../common/hostframe.h"   /* host-frame-on, host-frame-wait: the frame's deadline wait (docs/hostisa.md) */

/* console (src/core/console.lisp): cold, each write a sad path, so that the C compiler moves the code that
 * leads to one out of the hot paths. A run of output forms is one host_write_buf (docs/ctil.md, "Text") */
CTIL_COLD void CTIL_N(host_write_buf)(const char *s, uint32_t n);
CTIL_COLD void CTIL_N(host_write_string)(const char *s);
CTIL_COLD void CTIL_N(host_write_dec)(int64_t x);
CTIL_COLD void CTIL_N(host_write_udec)(uint64_t x);
CTIL_COLD void CTIL_N(host_write_hex)(uint64_t x, uint8_t digits);
CTIL_COLD void CTIL_N(host_newline)(void);
CTIL_COLD void CTIL_N(host_fresh_line)(void);

/* the guest timebase (src/isa/ppc/branch.lisp): monotonic, at the
 * frequency of the build's PPC model (the Cell's 79.8 MHz) */
uint64_t CTIL_N(host_timebase)(void);
uint64_t CTIL_N(host_tsc)(void);
uint64_t CTIL_N(host_tsc_scale)(uint32_t hz);
uint64_t CTIL_N(host_tsc_offset)(uint32_t hz);

/* the A64 counter, CNTVCT_EL0 (src/isa/a64/sys.lisp): monotonic, at HZ
 * ticks a second, the build's frequency (the Switch's 19.2 MHz, the
 * Switch 2's 31.25 MHz) */
uint64_t CTIL_N(host_a64_counter)(uint32_t hz);

/* the AArch32 counter, CNTVCT and CNTPCT of the a57 model (src/isa/a32/sync.lisp): the
 * A64 counter's */
uint64_t CTIL_N(host_a32_counter)(void);

/* file loading (src/lib/hosts.lisp): host files read into guest memory, the
 * command line; the PS3 loader's (src/sys/ps3/loader/hosts.lisp): the
 * user's disc key and NPDRM licenses */
int32_t CTIL_N(host_file_open)(uint32_t path, uint32_t len);
int32_t CTIL_N(host_asset_path)(uint32_t rel, uint32_t rlen, uint32_t ea, uint32_t max);
int64_t CTIL_N(host_file_size)(uint32_t h);
int64_t CTIL_N(host_file_read)(uint32_t h, uint64_t off, uint32_t ea, uint32_t n);
int32_t CTIL_N(host_file_close)(uint32_t h);
int32_t CTIL_N(host_file_create)(uint32_t path, uint32_t len);
int64_t CTIL_N(host_file_write)(uint32_t h, uint64_t off, uint32_t ea, uint32_t n);
int32_t CTIL_N(host_file_mkdir)(uint32_t path, uint32_t len);
int32_t CTIL_N(host_file_open_rw)(uint32_t path, uint32_t len);
int32_t CTIL_N(host_file_remove)(uint32_t path, uint32_t len);
int64_t CTIL_N(host_file_time)(uint32_t path, uint32_t len);
int32_t CTIL_N(host_file_replace)(uint32_t path, uint32_t len, uint32_t ea, uint32_t n);
/* the C bitcode's system calls (src/isa/cbc/sys.lisp): its numbering, its error numbers */
int64_t CTIL_N(host_cbc_sys)(uint32_t k, uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3, uint64_t a4,
                             uint64_t a5);
/* the bitcode's hcall K (src/isa/cbc/sys.lisp): no host function here, said, -ENOSYS */
int64_t CTIL_N(host_cbc_hcall)(uint32_t k);
void CTIL_N(host_write_bytes)(uint32_t ea, uint32_t len);
int32_t CTIL_N(host_arg)(uint32_t i, uint32_t ea, uint32_t max);
int32_t CTIL_N(host_program)(uint32_t ea, uint32_t max);
int32_t CTIL_N(host_self_dir)(uint32_t ea, uint32_t max);
int32_t CTIL_N(host_user_dir)(uint32_t which, uint32_t ea, uint32_t max);
uint32_t CTIL_N(host_file_exec_p)(uint32_t path, uint32_t len);
int32_t CTIL_N(host_exec_run)(uint32_t ea, uint32_t len);
int32_t CTIL_N(host_child_start)(uint32_t slot, uint32_t ea, uint32_t len);
int32_t CTIL_N(host_child_read)(uint32_t slot, uint32_t ea, uint32_t max);
int32_t CTIL_N(host_child_end)(uint32_t slot);
void CTIL_N(host_child_stop)(uint32_t slot);
int32_t CTIL_N(host_file_chmod_exec)(uint32_t path, uint32_t len);
uint64_t CTIL_N(host_strtod)(uint32_t ea, uint32_t len, uint32_t single);
/* the host's CPU (src/lib/hosts.lisp, common/cpuidrt.h, common/cputoport.h): CPUID/XGETBV on x86,
 * AT_HWCAP/AT_HWCAP2/prctl on Linux/Android AArch64, and runtime sysfs CPU cluster topology on Linux/Android */
uint32_t CTIL_N(host_cpuid_ok)(void);
uint32_t CTIL_N(host_cpuid)(uint32_t leaf, uint32_t sub, uint32_t reg);
uint64_t CTIL_N(host_xgetbv0)(void);
uint32_t CTIL_N(host_auxv_ok)(void);
uint64_t CTIL_N(host_auxv_hwcap)(uint32_t which);
uint64_t CTIL_N(host_a64_features_from_hwcap)(uint64_t h1, uint64_t h2);
uint64_t CTIL_N(host_a64_features)(void);
uint64_t CTIL_N(host_crypto_mask)(uint32_t kind);
uint32_t CTIL_N(host_cputopo_probe)(void);
uint32_t CTIL_N(host_cputopo_count)(void);
uint64_t CTIL_N(host_cputopo_field)(uint32_t idx, uint32_t field);
/* shared persistent host blob cache (tools/ctil/resolute/common/blobcache.h, src/core/gfx/progs.lisp) */
int32_t CTIL_N(host_blobcache_get)(uint64_t key_lo, uint64_t key_hi, uint8_t *dst, uint32_t cap);
int32_t CTIL_N(host_blobcache_put)(uint64_t key_lo, uint64_t key_hi, const uint8_t *src, uint32_t len);
int32_t CTIL_N(host_blobcache_kit_get)(uint64_t kit, uint64_t key_lo, uint64_t key_hi, uint8_t *dst, uint32_t cap);
int32_t CTIL_N(host_blobcache_kit_put)(uint64_t kit, uint64_t key_lo, uint64_t key_hi, const uint8_t *src, uint32_t len);
int32_t CTIL_N(host_disc_key)(uint32_t ea);
int32_t CTIL_N(host_npdrm_license)(uint32_t cid, uint32_t ea);
/* the Switch's keys files (src/os/horizon/loader/keys.lisp) */
int32_t CTIL_N(host_nx_keys_path)(uint32_t which, uint32_t ea, uint32_t max);
int32_t CTIL_N(host_ctr_keys_path)(uint32_t ea, uint32_t max);
/* the 3DS's software keyboard's answer given ahead, $KIT_SWKBD_TEXT (src/sys/ctr/service/applets.lisp) */
int32_t CTIL_N(host_swkbd_text)(uint32_t ea, uint32_t max);

/* the host interfaces of src/sys/ps3/lv2 (hosts.lisp, fsdir.lisp,
 * audio.lisp), the PS3's HLE firmware: the log, the console, clocks, pads,
 * the guest file system below a sandbox root (--fs-root, default
 * ./kit-fs; /dev_bdvd from --bdvd and /app_home from --app-home when
 * given, /dev_flash from --flash, else FS-ROOT/dev_flash) and the audio sink (--audio-out: raw 48 kHz stereo s16le, else the
 * samples are dropped). The options are the platform's store (setting.h). */
void CTIL_N(host_hle_log)(uint32_t what, const char *module, const char *name, uint32_t id);
uint32_t CTIL_N(host_tty_write)(uint32_t ch, uint32_t ea, uint32_t len);
uint64_t CTIL_N(host_time_usec)(uint32_t clock);
void CTIL_N(host_process_exit)(int32_t status);
int32_t CTIL_N(host_file_dirent)(uint32_t path, uint32_t len, uint32_t index, uint32_t name, uint32_t max);
int64_t CTIL_N(host_file_dirent_size)(uint32_t path, uint32_t len, uint32_t index);
uint32_t CTIL_N(host_control_wait)(uint64_t frame, uint32_t usec);
uint32_t CTIL_N(host_control_read)(uint64_t frame);
uint64_t CTIL_N(host_control_arg)(void);
uint8_t CTIL_N(host_hand_close)(void);
int32_t CTIL_N(host_state_save)(void);
int32_t CTIL_N(host_state_load)(void);
void CTIL_N(host_fs_guest_time)(int64_t seconds);
uint8_t CTIL_N(host_state_given)(void);
int32_t CTIL_N(host_fs_open)(uint32_t path, uint32_t len, uint32_t flags);
int32_t CTIL_N(host_fs_close)(uint32_t h);
int64_t CTIL_N(host_fs_read)(uint32_t h, uint32_t ea, uint64_t n);
int64_t CTIL_N(host_fs_write)(uint32_t h, uint32_t ea, uint64_t n);
int64_t CTIL_N(host_fs_seek)(uint32_t h, int64_t off, uint32_t whence);
int64_t CTIL_N(host_fs_size)(uint32_t h);
int64_t CTIL_N(host_fs_stat)(uint32_t path, uint32_t len);
int32_t CTIL_N(host_fs_mkdir)(uint32_t path, uint32_t len);
int32_t CTIL_N(host_fs_unlink)(uint32_t path, uint32_t len);
int32_t CTIL_N(host_fs_rmdir)(uint32_t path, uint32_t len);
int32_t CTIL_N(host_fs_rename)(uint32_t from, uint32_t flen, uint32_t to, uint32_t tlen);
int32_t CTIL_N(host_fs_replace)(uint32_t from, uint32_t flen, uint32_t to, uint32_t tlen);
int32_t CTIL_N(host_fs_dirent)(uint32_t path, uint32_t len, uint32_t index, uint32_t name, uint32_t max);
int64_t CTIL_N(host_fs_mtime)(uint32_t path, uint32_t len);
uint32_t CTIL_N(host_fs_name_max)(void);
int32_t CTIL_N(host_fs_ftruncate)(uint32_t h, uint64_t size);
void CTIL_N(host_audio_block)(uint32_t port, uint32_t ea, uint32_t channels, uint32_t level);
void CTIL_N(host_audio_period)(uint64_t counter);
uint32_t CTIL_N(host_audio_info)(uint32_t what);
uint32_t CTIL_N(host_audio_open)(uint32_t ea, uint32_t rate);
uint64_t CTIL_N(host_audio_commit)(uint32_t ea, uint32_t frames, uint64_t end);
uint64_t CTIL_N(host_audio_played)(void);
uint64_t CTIL_N(host_audio_wait)(uint64_t frames);
uint32_t CTIL_N(host_synth_open)(uint32_t model);
void CTIL_N(host_synth_write)(uint32_t reg, uint32_t val, uint64_t frame);
uint32_t CTIL_N(host_synth_pending)(void);
/* HOST-AUDIO-BEGIN and HOST-AUDIO-STORE (src/lib/audout.lisp): a build whose host keeps the ring (the switch
 * audio-store): the unix resolute's ALSA, PulseAudio and PipeWire hosts (pcmput.h: the frame into the period's
 * buffer the host began, inline), the win32 resolute's ASIO host (win32.h, which defines CTIL_AUDIO_STORE and its
 * own). A build whose ring is in guest memory calls neither: the stubs below are never called */
#if defined(CTIL_AUDIO_ALSA) || defined(CTIL_AUDIO_PULSE) || defined(CTIL_AUDIO_PIPEWIRE)
#define CTIL_AUDIO_STORE 1
#include "pcmput.h"
extern struct pcm_put CTIL_N(pcm_put);
void CTIL_N(host_audio_begin)(uint32_t at, uint32_t frames);
static inline void CTIL_N(host_audio_store)(uint32_t i, int32_t l, int32_t r)
{
	pcm_put_store(&CTIL_N(pcm_put), i, l, r);
}
#elif !defined(CTIL_AUDIO_STORE)
static inline void CTIL_N(host_audio_begin)(uint32_t at, uint32_t frames)
{
	(void)at;
	(void)frames;
}
static inline void CTIL_N(host_audio_store)(uint32_t i, int32_t l, int32_t r)
{
	(void)i;
	(void)l;
	(void)r;
}
#endif

/* the host network (src/lib/nethost.lisp; net.c): the network state's sockets
 * on the host's, in Linux's numbering, a negative answer -errno */
int32_t CTIL_N(host_net_open)(uint32_t domain, uint32_t type, uint32_t proto);
int32_t CTIL_N(host_net_close)(uint32_t h);
void CTIL_N(host_net_reset)(void);
int32_t CTIL_N(host_net_bind)(uint32_t h, uint32_t ea);
int32_t CTIL_N(host_net_connect)(uint32_t h, uint32_t ea);
int32_t CTIL_N(host_net_listen)(uint32_t h, uint32_t backlog);
int32_t CTIL_N(host_net_accept)(uint32_t h, uint32_t ea);
int32_t CTIL_N(host_net_send)(uint32_t h, uint32_t ea, uint32_t n, uint32_t flags, uint32_t to);
int32_t CTIL_N(host_net_recv)(uint32_t h, uint32_t ea, uint32_t n, uint32_t flags, uint32_t from);
int32_t CTIL_N(host_net_shutdown)(uint32_t h, uint32_t how);
int32_t CTIL_N(host_net_name)(uint32_t h, uint32_t peer, uint32_t ea);
int32_t CTIL_N(host_net_setopt)(uint32_t h, uint32_t level, uint32_t name, uint32_t value);
int32_t CTIL_N(host_net_error)(uint32_t h);
int32_t CTIL_N(host_net_pending)(uint32_t h);
int32_t CTIL_N(host_net_poll)(uint32_t ea, uint32_t count);
int32_t CTIL_N(host_net_iface)(uint32_t ea);
int32_t CTIL_N(host_net_resolve)(uint32_t ea, uint32_t n, uint32_t out, uint32_t max);
int32_t CTIL_N(host_net_rname)(uint32_t a4, uint32_t out, uint32_t max);

/* the media layer (src/lib/media.lisp; media.c): audio packets to 16-bit
 * PCM and pictures to pixels, on the abstract media state (../media/media.h)
 * and the build's media host (XSPE_MEDIA_HOST: CTIL_MEDIA_FFMPEG, or none) */
int32_t CTIL_N(host_media_open)(uint32_t codec);
int32_t CTIL_N(host_media_open_config)(uint32_t codec, uint32_t ea, uint32_t n, uint32_t align,
				       uint32_t channels, uint32_t rate);
void CTIL_N(host_media_close)(uint32_t h);
void CTIL_N(host_media_put)(uint32_t h, uint32_t i, uint32_t b);
int32_t CTIL_N(host_media_decode)(uint32_t h, uint32_t n);
int32_t CTIL_N(host_media_flush)(uint32_t h);
uint32_t CTIL_N(host_media_channels)(uint32_t h);
int32_t CTIL_N(host_media_sample)(uint32_t h, uint32_t ch, uint32_t i);
int32_t CTIL_N(host_media_input)(uint32_t h, uint32_t ea, uint32_t n);
uint32_t CTIL_N(host_media_width)(uint32_t h);
uint32_t CTIL_N(host_media_height)(uint32_t h);
uint32_t CTIL_N(host_media_components)(uint32_t h);
uint32_t CTIL_N(host_media_color)(uint32_t h);
int32_t CTIL_N(host_media_image)(uint32_t h, uint32_t ea, uint32_t pitch, uint32_t format);
int32_t CTIL_N(host_media_target)(uint32_t h, uint32_t ea, uint32_t bytes);
uint32_t CTIL_N(host_media_plane)(uint32_t h, uint32_t p);
uint32_t CTIL_N(host_media_pitch)(uint32_t h, uint32_t p);

/* the recompiler's code cache (src/rec/hosts.lisp): an executable region,
 * written through a read-write view, run from a read-execute one */
void CTIL_N(host_code_reset)(void);
uint32_t CTIL_N(host_code_resets)(void);
uint32_t CTIL_N(host_code_commit)(const uint8_t *buf, uint32_t len);
uint32_t CTIL_N(host_code_used)(void);
uint32_t CTIL_N(host_code_run)(uint32_t entry, void *cpu);
/* a block with prefix exits (src/rec/block.lisp): FIT, the most instructions it may run, its third argument */
uint32_t CTIL_N(host_code_run_upto)(uint32_t entry, void *cpu, uint32_t fit);
/* the host address of guest memory, 32 bits (an IA-32 host's blocks) */
uint32_t CTIL_N(host_mem_base)(void);
uint32_t CTIL_N(host_code_run_spu)(uint32_t entry, void *cpu);
uint32_t CTIL_N(host_code_run_rsp)(uint32_t entry, void *cpu);
uint32_t CTIL_N(host_code_run_vu)(uint32_t entry, void *cpu);
/* a grv graph's AVX2 kernel (src/isel/grvx64.lisp): committed under the translation lock, called on a frame */
uint32_t CTIL_N(host_code_commit_grv)(const uint8_t *buf, uint32_t len);
uint32_t CTIL_N(host_code_run_grv)(uint32_t entry, uint32_t *frame, const uint32_t *banks, uint32_t resume);
uint32_t CTIL_N(host_code_epoch_grv)(void);
/* a compiled native kernel over a contiguous guest-memory span (src/lib/hosts.lisp) */
uint32_t CTIL_N(host_code_commit_kern)(const uint8_t *buf, uint32_t len);
uint32_t CTIL_N(host_code_epoch_kern)(void);
uint32_t CTIL_N(host_code_run_mem)(uint32_t entry, uint32_t ea, uint32_t blocks, const uint8_t *rk, uint8_t *iv);
uint32_t CTIL_N(host_code_run_spans)(uint32_t entry, uint32_t src_ea, uint32_t src_len,
                                     uint32_t dst_ea, uint32_t dst_len,
                                     uint32_t aux_ea, uint32_t aux_len,
                                     const uint8_t *tbl, uint64_t *state);
uint64_t CTIL_N(host_code_link_at)(uint32_t cell);
void CTIL_N(host_code_link)(uint32_t cell, uint32_t entry, uint64_t pc, uint32_t len);
uint32_t CTIL_N(host_code_unlink)(uint64_t lo, uint64_t hi, uint32_t n);
uint32_t CTIL_N(host_code_run_chain)(uint32_t entry, void *cpu, uint32_t left);
uint32_t CTIL_N(host_code_chain_native)(void);
uint32_t CTIL_N(host_code_chain_probed)(void);
void CTIL_N(host_code_link_probe_set)(uint32_t cell, uint8_t v);
uint64_t CTIL_N(host_code_base)(void);
uint64_t CTIL_N(host_code_stub)(const uint8_t *buf, uint32_t len);
void CTIL_N(host_rec_pending_set)(uint32_t cell, uint64_t pc, uint32_t gen);
uint32_t CTIL_N(host_rec_pending_cell)(void);
uint64_t CTIL_N(host_rec_pending_pc)(void);
uint32_t CTIL_N(host_rec_pending_gen)(void);
uint32_t CTIL_N(host_code_last_cell)(void);
void CTIL_N(host_code_chain_ctx)(uint32_t inst, const uint64_t *stamps);
void CTIL_N(host_code_link_own)(uint32_t cell, uint32_t entry, uint64_t pc, uint32_t len, uint64_t epoch, uint32_t pages);
uint32_t CTIL_N(host_code_run_chain_spu)(uint32_t entry, void *cpu, uint32_t left);
/* a block of a guest whose memory is the wide space (src/rec/space.lisp, define-rec-wide-space): its membase
 * argument is the wide space's base, not the flat memory's; alone, or with the blocks its exits link to */
uint32_t CTIL_N(host_code_run_wide)(uint32_t entry, void *cpu);
uint32_t CTIL_N(host_code_run_chain_wide)(uint32_t entry, void *cpu, uint32_t left);

/* blocks run by several host threads (src/rec/hosts.lisp): one translation at a
 * time, a block's tag stored after its fields and read before them, and the run
 * counters kept per thread, summed when read */
uint8_t CTIL_N(host_rec_lock)(void);
void CTIL_N(host_rec_unlock)(void);
#if UINTPTR_MAX > 0xFFFFFFFFu
static inline uint64_t CTIL_N(host_rec_tag)(const uint64_t *tags, uint32_t i)
{
	return __atomic_load_n(&tags[i], __ATOMIC_ACQUIRE);
}
static inline void CTIL_N(host_rec_tag_set)(uint64_t *tags, uint32_t i, uint64_t v)
{
	__atomic_store_n(&tags[i], v, __ATOMIC_RELEASE);
}
#else
/* a 32-bit host (IA-32) runs its blocks on one host thread, and its uint64_t is 4-aligned */
static inline uint64_t CTIL_N(host_rec_tag)(const uint64_t *tags, uint32_t i) { return tags[i]; }
static inline void CTIL_N(host_rec_tag_set)(uint64_t *tags, uint32_t i, uint64_t v) { tags[i] = v; }
#endif
/* a host thread's own: none to tell apart in a build of one thread (CTIL_ONE_THREAD, the dos resolute, whose
 * loader sets up no thread-local storage) */
#ifdef CTIL_ONE_THREAD
#define CTIL_THREAD_OWN
#else
#define CTIL_THREAD_OWN __thread
#endif
/* the host address of a recompiler's table that generated code reads (src/rec/ps1.lisp: the code lines) */
static inline uint64_t CTIL_N(host_rec_lines_at)(const uint8_t *lines) { return (uint64_t)(uintptr_t)lines; }
/* the host addresses of block.lisp's table, which a linked exit's table probe reads (src/rec/hosts.lisp) */
static inline uint64_t CTIL_N(host_rec_tags_at)(const uint64_t *tags) { return (uint64_t)(uintptr_t)tags; }
static inline uint64_t CTIL_N(host_rec_entries_at)(const uint32_t *e) { return (uint64_t)(uintptr_t)e; }
static inline uint64_t CTIL_N(host_rec_bytes_at)(const uint8_t *b) { return (uint64_t)(uintptr_t)b; }
/* the host addresses of a local code table, which a linked exit's fast-table probe reads (src/rec/lcode.lisp) */
static inline uint64_t CTIL_N(host_lcode_fast_u32_at)(const uint32_t *a) { return (uint64_t)(uintptr_t)a; }
static inline uint64_t CTIL_N(host_lcode_fast_u64_at)(const uint64_t *a) { return (uint64_t)(uintptr_t)a; }
static inline uint64_t CTIL_N(host_lcode_entries_at)(const uint32_t *e) { return (uint64_t)(uintptr_t)e; }
static inline uint64_t CTIL_N(host_lcode_bytes_at)(const uint8_t *b) { return (uint64_t)(uintptr_t)b; }
#define REC_COUNTS 16 /* +rec-counts+ */
struct CTIL_N(rec_counts) {
	uint64_t n[REC_COUNTS];
	struct CTIL_N(rec_counts) *next; /* the next thread's, in rec_counts_all */
	int joined;                      /* in rec_counts_all */
};
extern CTIL_THREAD_OWN struct CTIL_N(rec_counts) CTIL_N(rec_counts_mine);
void CTIL_N(rec_counts_join)(void);
uint64_t CTIL_N(host_rec_count)(uint32_t k);
/* this host thread's counters, joined: an image of the C bitcode (tools/xcc), which reaches no host thread's own
 * object by its name, asks for them once and keeps their address in its own thread-local block */
struct CTIL_N(rec_counts) *CTIL_N(rec_counts_here)(void);
#ifdef __xspe_cc__
static CTIL_THREAD_OWN struct CTIL_N(rec_counts) *CTIL_N(rec_counts_at);
#endif
/* a local code table (src/rec/lcode.lisp): its tags as the block table's, and
 * this host thread's armed instance (stored + 1, so 0 is none: +lcode-none+)
 * and its mark to leave the block */
static inline uint32_t CTIL_N(host_lcode_tag)(const uint32_t *tags, uint32_t i)
{
	return __atomic_load_n(&tags[i], __ATOMIC_ACQUIRE);
}
static inline void CTIL_N(host_lcode_tag_set)(uint32_t *tags, uint32_t i, uint32_t v)
{
	__atomic_store_n(&tags[i], v, __ATOMIC_RELEASE);
}
struct CTIL_N(lcode_thread) {
	uint32_t unit_1; /* the armed instance + 1, 0: none */
	uint8_t leave;
};
#ifdef __xspe_cc__
/* only the kit reads and writes it: an image of the C bitcode (tools/xcc), which reaches no host thread's own
 * object, keeps it in its own thread-local block */
static CTIL_THREAD_OWN struct CTIL_N(lcode_thread) CTIL_N(lcode_mine);
#else
extern CTIL_THREAD_OWN struct CTIL_N(lcode_thread) CTIL_N(lcode_mine);
#endif
static inline uint32_t CTIL_N(host_lcode_unit)(void) { return CTIL_N(lcode_mine).unit_1 - 1u; }
static inline void CTIL_N(host_lcode_arm)(uint32_t inst)
{
	CTIL_N(lcode_mine).unit_1 = inst + 1u;
	CTIL_N(lcode_mine).leave = 0;
}
static inline uint8_t CTIL_N(host_lcode_leave)(void) { return CTIL_N(lcode_mine).leave; }
static inline void CTIL_N(host_lcode_leave_set)(uint8_t v) { CTIL_N(lcode_mine).leave = v; }

/* only this thread writes its counters: a plain add, stored whole for the summing reader */
static inline void CTIL_N(host_rec_count_add)(uint32_t k, uint64_t n)
{
#ifdef __xspe_cc__
	struct CTIL_N(rec_counts) *c = CTIL_N(rec_counts_at);
	CTIL_CHECK(k < REC_COUNTS, "rec counter out of range", "CTIL_N(host_rec_count_add)");
	if (!c)
		c = CTIL_N(rec_counts_at) = CTIL_N(rec_counts_here)();
#else
	struct CTIL_N(rec_counts) *c = &CTIL_N(rec_counts_mine);
	CTIL_CHECK(k < REC_COUNTS, "rec counter out of range", "CTIL_N(host_rec_count_add)");
	if (!c->joined)
		CTIL_N(rec_counts_join)();
#endif
#if UINTPTR_MAX > 0xFFFFFFFFu
	__atomic_store_n(&c->n[k], c->n[k] + n, __ATOMIC_RELAXED);
#else
	c->n[k] += n; /* one host thread on a 32-bit host */
#endif
}

/* an emulator binary (src/run/hosts.lisp): the command line byte by byte,
 * options that are settings (environment variables <PREFIX>_<NAME>), real
 * time, sleeping, the exit status main returns */
int32_t CTIL_N(host_arg_byte)(uint32_t i, uint32_t k);
int32_t CTIL_N(host_arg_setting)(const char *name, uint32_t i);
/* the file argument I names read into BUF (--explore's, src/run/explore.lisp) */
int32_t CTIL_N(host_arg_file_read)(uint32_t i, uint8_t *buf, uint32_t max);
void CTIL_N(host_write_char)(uint32_t c);
void CTIL_N(host_console_error)(uint8_t on);
uint8_t CTIL_N(host_setting_given)(const char *name);
int32_t CTIL_N(host_setting_fresh_dir)(const char *name);
int32_t CTIL_N(host_fs_root_hold)(uint32_t alone);
int32_t CTIL_N(host_setting_byte)(const char *name, uint32_t k);
int32_t CTIL_N(host_setting_set)(const char *name, uint32_t ea, uint32_t len);
uint64_t CTIL_N(host_real_usec)(void);
void CTIL_N(host_sleep_usec)(uint64_t us);
void CTIL_N(host_exit_status)(int32_t status);
int32_t CTIL_N(host_stop_requested)(void);

/* RSX programs dumped (src/sys/ps3/present.lisp; $KIT_RSX_DUMP) */
int32_t CTIL_N(host_rsx_dump_open)(uint32_t kind, uint64_t id);
void CTIL_N(host_rsx_dump_word)(uint32_t w);
void CTIL_N(host_rsx_dump_close)(void);
/* the PS1 GPU's port words, recorded (src/sys/ps1/bus.lisp) */
void CTIL_N(host_ps1_gpu_record)(uint32_t port, uint32_t w);
void CTIL_N(host_gb_serial_out)(uint32_t b);
uint32_t CTIL_N(host_n64_rdp_recorded)(uint32_t frame);
void CTIL_N(host_n64_rdp_record)(uint32_t kind, uint32_t a, uint32_t b);

/* guest main memory (src/core/mem.lisp): the offsets core's host-ea gives. A
 * 64-bit host reserves all 4 GiB at start-up, unless its build gives CTIL_MEM_WINDOW (the lv2 resolute, on a
 * console of 256 MiB: the window layout below). A 32-bit host (XSPE_HOST=i386)
 * cannot: its program, libraries and stack share its 4 GiB. Its build chooses
 * one of two layouts (XSPE_HOST_MEM, cmake/i386host.cmake):
 *   window   CTIL_MEM_WINDOW bytes (default 1 GiB) reserved at CTIL_N(mem);
 *            an access past them stops the program (host_mem_outside)
 *   regions  CTIL_MEM_REGIONS, a mask of the 16 regions of 256 MiB: each one
 *            mapped at its own host address (MAP_FIXED, refused when the
 *            host has something there), CTIL_N(mem) is 0, so an offset is a
 *            host address; an access outside them faults
 * CTIL_MEM_TOP is the last offset there is. */
extern uint8_t *CTIL_N(mem) CTIL_KIT_GLOBAL;
#ifndef CTIL_FORCE_SOFT_ALIAS
#define CTIL_FORCE_SOFT_ALIAS 0
#endif
/* CTIL_WMEM_NATIVE 1: the wide space is the host's own memory whole, at base 0, so that a guest address is a
 * host pointer: the C bitcode's native memory mode (XSPE_CBC_NATIVE, src/isa/cbc/state.lisp), which an
 * ahead-of-time program's runtime is built with (tools/cbcaot). Its system calls take host pointers too */
#ifndef CTIL_WMEM_NATIVE
#define CTIL_WMEM_NATIVE 0
#endif
/* CTIL_MEM_IN_WMEM BITS (XSPE_MEM_WIDE, cmake/kit.cmake): the wide space, 2^BITS bytes, is mapped at the start and the
 * flat 4 GiB is its first 4 GiB (CTIL_N(mem) == CTIL_N(wmem)): one guest memory, its 32-bit accesses and its wide ones
 * the same bytes (src/core/mem.lisp, mem-read under :mem-wide) */
#if defined(CTIL_MEM_IN_WMEM) && (CTIL_WMEM_NATIVE || defined(CTIL_MEM_REGIONS) || defined(CTIL_MEM_WINDOW))
#error "CTIL_MEM_IN_WMEM: the flat memory is the wide space's start, so it has no regions, no window and no native mode"
#endif
#ifndef CTIL_SOFT_ALIAS
#if CTIL_FORCE_SOFT_ALIAS || !(defined(__x86_64__) || defined(__i386__))
#define CTIL_SOFT_ALIAS 1
#else
#define CTIL_SOFT_ALIAS 0
#endif
#endif
#if CTIL_SOFT_ALIAS
/* the 4 KiB software page table of guest memory, NULL until an alias needs it (hosts of larger pages, unix.c's
   fmem_soft_ensure): an access reads the pointer with a plain load, and only a table it sees after an acquire fence,
   which pairs with the release store that published the table (C11 7.17.4) */
extern uint8_t **CTIL_N(fmem_soft) CTIL_KIT_GLOBAL;
#endif
#if defined(CTIL_MEM_REGIONS)
#define CTIL_MEM_TOP 0xFFFFFFFFu
#elif UINTPTR_MAX > 0xFFFFFFFFu && !defined(CTIL_MEM_WINDOW)
#define CTIL_MEM_TOP 0xFFFFFFFFu
#else
#ifndef CTIL_MEM_WINDOW
#define CTIL_MEM_WINDOW (UINT32_C(1) << 30)
#endif
#define CTIL_MEM_TOP ((uint32_t)(CTIL_MEM_WINDOW - 1u))
#define CTIL_MEM_CHECKED 1
#endif
#define CTIL_MEM_SIZE ((uint64_t)CTIL_MEM_TOP + 1)
/* the host address of offset EA: an unsigned add, so that a base whose offsets would wrap past the top of a
 * 32-bit host's addresses wraps as the host's addressing does, not as C's pointer arithmetic, which may assume it
 * does not; and a base of 0 (the regions) is not a null pointer's arithmetic */
#ifdef CTIL_MEM_PLACED
#include "memplace.h" /* CTIL_MEM_PLACE, the build's (cmake/switch.cmake, XSPE_HOST_MEM_PLACE) */
#endif
#if defined(CTIL_MEM_PLACE) && CTIL_SOFT_ALIAS
#error "CTIL_MEM_PLACE and the software alias table (CTIL_SOFT_ALIAS) are not built together"
#endif
#if defined(CTIL_MEM_PLACE)
/* the placed regions (XSPE_HOST_MEM_PLACE, cmake/switch.cmake; the win32 resolute): CTIL_MEM_PLACE is the
 * initializer of 16 places, one for each 256 MiB region of offsets: the host address BASE of its offset 0 and
 * the MASK of its offsets kept (an offset past MASK aliases into the place). A region that is not memory is
 * base 0 and mask 0, the host's null page, so an access there faults. No place is at host address 0 */
#ifndef CTIL_MEM_REGIONS
#error "CTIL_MEM_PLACE places the regions of the regions layout: CTIL_MEM_REGIONS too"
#endif
struct CTIL_N(mem_place) {
	uint32_t base, mask;
};
static const struct CTIL_N(mem_place) CTIL_N(mem_places)[16] = { CTIL_MEM_PLACE };
static inline uint8_t *CTIL_N(mem_placed)(uint32_t ea)
{
	const struct CTIL_N(mem_place) *pl = &CTIL_N(mem_places)[ea >> 28];
	return (uint8_t *)(uintptr_t)(pl->base + (ea & pl->mask));
}
#define CTIL_MEM_PTR(ea) CTIL_N(mem_placed)((uint32_t)(ea))
#else
#define CTIL_MEM_PTR(ea) ((uint8_t *)((uintptr_t)CTIL_N(mem) + (uint32_t)(ea)))
#endif
/* an access at offset EA past the window: reports it and stops */
void CTIL_N(host_mem_outside)(uint32_t ea);
/* the host address of offset EA (one byte) */
CTIL_INLINE uint8_t *CTIL_N(mem_at)(uint32_t ea)
{
#ifdef CTIL_MEM_CHECKED
	if (ea > CTIL_MEM_TOP)
		CTIL_N(host_mem_outside)(ea);
#endif
#if CTIL_SOFT_ALIAS
	{
		uint8_t **tab = __atomic_load_n(&CTIL_N(fmem_soft), __ATOMIC_RELAXED);
		if (__builtin_expect(tab != NULL, 0)) {
			uint8_t *pg;
			__atomic_thread_fence(__ATOMIC_ACQUIRE);
			pg = __atomic_load_n(&tab[ea >> 12], __ATOMIC_ACQUIRE);
			if (__builtin_expect(pg != NULL, 0))
				return pg + (ea & 4095u);
		}
	}
#endif
	return CTIL_MEM_PTR(ea);
}
/* the host pointer for N contiguous bytes at EA when they sit in one backing block, else NULL */
CTIL_INLINE uint8_t *CTIL_N(mem_span)(uint32_t ea, uint32_t n);
/* P, from mem_span, is a span. Without the software page table mem_span cannot fail: this is the constant 1,
 * and the byte-at-a-time path after it is not compiled. A test of P against NULL is wrong there: in the regions
 * layout (CTIL_N(mem) is 0) the span at offset 0 is the host address 0, and gcc 16 took the path where P is
 * NULL for one that reads at address 0 (-Werror=array-bounds in lower_m68k_a) */
#if CTIL_SOFT_ALIAS || defined(CTIL_MEM_PLACE)
#define CTIL_MEM_SPAN_OK(p) ((p) != NULL)
#else
#define CTIL_MEM_SPAN_OK(p) 1
#endif
CTIL_INLINE uint8_t *CTIL_N(mem_span)(uint32_t ea, uint32_t n)
{
#if CTIL_SOFT_ALIAS
	uint8_t **tab = __atomic_load_n(&CTIL_N(fmem_soft), __ATOMIC_RELAXED);
	if (__builtin_expect(tab != NULL, 0)) {
		uint8_t *pg;
		if (n > 4096u - (ea & 4095u))
			return NULL;
		__atomic_thread_fence(__ATOMIC_ACQUIRE);
		pg = __atomic_load_n(&tab[ea >> 12], __ATOMIC_ACQUIRE);
		return pg ? pg + (ea & 4095u) : CTIL_MEM_PTR(ea);
	}
#elif defined(CTIL_MEM_PLACE)
	/* the N bytes are one span only within their place: none that runs past its mask (into the next region or
	   the alias), and none in a region that is not memory (the null page) */
	{
		const struct CTIL_N(mem_place) *pl = &CTIL_N(mem_places)[ea >> 28];
		uint32_t off = ea & 0x0FFFFFFFu;
		if (pl->base == 0 || off > pl->mask || (n != 0 && n - 1u > pl->mask - off))
			return NULL;
		return (uint8_t *)(uintptr_t)(pl->base + off);
	}
#else
	(void)n;
#endif
	return CTIL_MEM_PTR(ea);
}
static inline void CTIL_N(mem_copy_from)(uint8_t *dst, uint32_t ea, uint32_t n)
{
	uint8_t *p = CTIL_N(mem_span)(ea, n);
	/* p != NULL also where CTIL_MEM_SPAN_OK is 1: a caller that saw a NULL span comes here with it known
	   (vulkan/present.c's put_guest and get_guest), and gcc 16 refuses memcpy of a known NULL (-Wnonnull) */
	if (__builtin_expect(p != NULL && CTIL_MEM_SPAN_OK(p), 1)) {
		memcpy(dst, p, n);
		return;
	}
	while (n > 0) {
		uint32_t chunk = 4096u - (ea & 4095u);
		if (chunk > n)
			chunk = n;
		memcpy(dst, CTIL_N(mem_at)(ea), chunk);
		dst += chunk;
		ea += chunk;
		n -= chunk;
	}
}
static inline void CTIL_N(mem_copy_to)(uint32_t ea, const uint8_t *src, uint32_t n)
{
	uint8_t *p = CTIL_N(mem_span)(ea, n);
	/* p != NULL also where CTIL_MEM_SPAN_OK is 1: a caller that saw a NULL span comes here with it known
	   (vulkan/present.c's put_guest and get_guest), and gcc 16 refuses memcpy of a known NULL (-Wnonnull) */
	if (__builtin_expect(p != NULL && CTIL_MEM_SPAN_OK(p), 1)) {
		memcpy(p, src, n);
		return;
	}
	while (n > 0) {
		uint32_t chunk = 4096u - (ea & 4095u);
		if (chunk > n)
			chunk = n;
		memcpy(CTIL_N(mem_at)(ea), src, chunk);
		src += chunk;
		ea += chunk;
		n -= chunk;
	}
}
/* the bytes from offset EA to the top of the memory (0 past it) */
static inline uint64_t CTIL_N(mem_room)(uint32_t ea) { return ea > CTIL_MEM_TOP ? 0 : CTIL_MEM_SIZE - ea; }

/* ---- what every resolute's answer to the C bitcode's sys shares (host_cbc_sys, src/isa/cbc/sys.lisp) ----
 * A pointer is a guest address, taken mod 2^32 as the bitcode's memory takes it; in the native memory mode
 * (CTIL_WMEM_NATIVE) a host pointer. */

/* the host's errno, for a program xcc made with --native: its <errno.h> names this object, so that the host's
 * calls by name and the library's sys calls set one errno. Not prefixed, as the program names it; the unix
 * resolute defines it in its native memory mode only, the one copy in a binary that runs such a program (a kit's
 * xcc twin links a second resolute beside it) */
int *__xcc_errno(void);

/* open's FLAGS one every host maps: an access mode (0 to 2), O_CREAT #x40, O_TRUNC #x200, O_APPEND #x400 and
 * nothing else; a host gives -EINVAL for any other rather than open without it */
static inline int CTIL_N(cbc_open_flags_ok)(uint64_t flags)
{
	return (flags & 3) != 3 && (flags & ~(uint64_t)0x643) == 0;
}
#if CTIL_WMEM_NATIVE
/* the N bytes at EA, of which one host read or write takes at most 1 GiB -> their count, the span in *P */
static inline uint32_t CTIL_N(cbc_span)(uint64_t ea, uint64_t n, uint8_t **p)
{
	*p = (uint8_t *)(uintptr_t)ea;
	return n > 0x40000000u ? 0x40000000u : (uint32_t)n;
}

/* the string at EA, its zero byte included, into BUF of SIZE bytes -> 1, or 0 when it is longer */
static inline int CTIL_N(cbc_path)(uint64_t ea, char *buf, size_t size)
{
	const char *s = (const char *)(uintptr_t)ea;
	size_t i;

	for (i = 0; i < size; i++)
		if ((buf[i] = s[i]) == 0)
			return 1;
	return 0;
}

/* map: N bytes of fresh pages, 64 KiB aligned, in order from a reservation of 64 GiB -> their address, or 0
 * when they do not fit (unix.c) */
uint64_t CTIL_N(cbc_map)(uint64_t n);

/* N bytes from SRC to EA -> 1 */
static inline int CTIL_N(cbc_put)(uint64_t ea, const void *src, uint32_t n)
{
	memcpy((void *)(uintptr_t)ea, src, n);
	return 1;
}

/* arg and env: V's bytes and a zero at EA when they fit MAX -> V's length */
static inline int64_t CTIL_N(cbc_string_out)(const char *v, uint64_t ea, uint64_t max)
{
	size_t len = strlen(v);

	if (len + 1 <= max)
		memcpy((void *)(uintptr_t)ea, v, len + 1);
	return (int64_t)len;
}
#else

/* the host span of the first bytes of the N at guest EA that one host read or write may take: no more than
 * reach the memory's top (mem_room) or 1 GiB, and within one backing block where pages are aliased
 * (mem_span) -> their count, the span in *P; a read or write of fewer is the bitcode's to go on with */
static inline uint32_t CTIL_N(cbc_span)(uint64_t ea, uint64_t n, uint8_t **p)
{
	uint32_t at = (uint32_t)ea, m;
	uint64_t room = CTIL_N(mem_room)(at);

	if (n > room)
		n = room;
	m = n > 0x40000000u ? 0x40000000u : (uint32_t)n;
	*p = CTIL_N(mem_span)(at, m);
	if (!CTIL_MEM_SPAN_OK(*p)) {
		m = m < 4096u - (at & 4095u) ? m : 4096u - (at & 4095u);
		*p = CTIL_N(mem_at)(at);
	}
	return m;
}

/* the guest string at EA, its zero byte included, into BUF of SIZE bytes -> 1, or 0 when it is longer */
static inline int CTIL_N(cbc_path)(uint64_t ea, char *buf, size_t size)
{
	size_t i;

	for (i = 0; i < size; i++)
		if ((buf[i] = (char)*CTIL_N(mem_at)((uint32_t)(ea + i))) == 0)
			return 1;
	return 0;
}

/* map: N bytes of fresh pages, 64 KiB aligned, from 1 GiB up to 0xF0000000 as the reference gives them
 * (sys.lisp); the flat memory reads as zeros where never written -> their address, or 0 when they do not fit */
static inline uint64_t CTIL_N(cbc_map)(uint64_t n)
{
	static uint64_t next = 0x40000000u;
	uint64_t at = next, size = (n + 0xFFFFu) & ~(uint64_t)0xFFFFu;

	if (size < n || at + size > 0xF0000000u || at + size - 1 > CTIL_MEM_TOP)
		return 0;
	next = at + size;
	return at;
}

/* arg and env: V's bytes and a zero at guest EA when they fit MAX -> V's length */
static inline int64_t CTIL_N(cbc_string_out)(const char *v, uint64_t ea, uint64_t max)
{
	size_t len = strlen(v);

	if (len + 1 <= max && len + 1 <= CTIL_N(mem_room)((uint32_t)ea))
		CTIL_N(mem_copy_to)((uint32_t)ea, (const uint8_t *)v, (uint32_t)(len + 1));
	return (int64_t)len;
}

/* N bytes from SRC to guest EA -> 1, or 0 when they run past the memory's top */
static inline int CTIL_N(cbc_put)(uint64_t ea, const void *src, uint32_t n)
{
	if (CTIL_N(mem_room)((uint32_t)ea) < n)
		return 0;
	CTIL_N(mem_copy_to)((uint32_t)ea, (const uint8_t *)src, n);
	return 1;
}
#endif

/* a 64-bit hash of guest memory, eight bytes a step (src/core/mem.lisp) */
uint64_t CTIL_N(host_mem_hash)(uint32_t ea, uint32_t bytes);
/* BYTES of guest memory at EA become zero (src/core/mem.lisp) */
void CTIL_N(host_mem_zero)(uint32_t ea, uint32_t bytes);
/* BYTES of guest memory move from SRC to DST, overlap-safe (src/core/mem.lisp) */
void CTIL_N(host_mem_move)(uint32_t dst, uint32_t src, uint32_t bytes);
/* two views of the same pages of guest memory (src/core/mem.lisp, HOST-FMEM-ALIAS): host_fmem_share makes the
 * size bytes at from one memory with no file behind it, mapped there; host_fmem_alias maps the part of a shared
 * memory at from at to as well (from not in one: it becomes a shared memory of its own), until host_fmem_unalias
 * gives to pages of its own again, zeroed. Each argument is on a 4 KiB page; a size of 0 does nothing. On 4 KiB
 * hosts at most CTIL_FMEM_ALIASES ranges are shared in a run; on larger host pages a 4 KiB software page table
 * tracks aliased pages directly. A state load forgets them all: guest memory is mapped again */
#define CTIL_FMEM_ALIASES 16
void CTIL_N(host_fmem_share)(uint32_t from, uint32_t size);
/* display memory (HOST-FMEM-DISPLAY): shared where the window shows a display buffer in place (unix.c). Then
 * host_fmem_dmabuf gives a dma-buf (a udmabuf, Linux) of the pages of SIZE bytes at EA: *OFFSET is EA's in it,
 * *HOST its pixels in this process -> its fd, or -1 (not shared, no udmabuf). host_fmem_gen changes when guest
 * memory is mapped again (a state load): a dma-buf made before shows the pages of before */
void CTIL_N(host_fmem_display)(uint32_t from, uint32_t size);
int CTIL_N(host_fmem_dmabuf)(uint32_t ea, uint32_t size, uint32_t *offset, uint8_t **host);
uint32_t CTIL_N(host_fmem_gen)(void);
void CTIL_N(host_fmem_alias)(uint32_t to, uint32_t from, uint32_t size);
void CTIL_N(host_fmem_unalias)(uint32_t to, uint32_t size);
/* guest memory with nothing behind it (src/core/mem.lisp, HOST-MEM-GUARD): with ON the SIZE bytes at EA, whole host
 * pages, lose their rights, and an access there runs the description's entry (define-entry ... "mem_fault" ...) in the
 * fault's handler, on the thread that made it: 1, the access is made again; 0, the fault is reported as any other.
 * -> 0, or -1 with nothing changed */
int32_t CTIL_N(host_mem_guard)(uint32_t ea, uint32_t size, uint8_t on);
int32_t CTIL_N(host_wmem_guard)(uint64_t ea, uint64_t size, uint8_t on);

CTIL_INLINE uint8_t CTIL_N(host_mem_read8)(uint32_t ea) { return *CTIL_N(mem_at)(ea); }
CTIL_INLINE void CTIL_N(host_mem_write8)(uint32_t ea, uint8_t v) { *CTIL_N(mem_at)(ea) = v; }

/* N bytes between host memory and guest memory at EA (ctil's %mem-get and %mem-put: an SPU's DMA, a loop
 * of bytes in the description): one copy where the range does not run past the top, else a byte at a time
 * as the reference does */
#define CTIL_MEM_RANGE_FITS(ea, n) ((n) == 0 || (ea) <= CTIL_MEM_TOP - ((n) - 1))
static inline void CTIL_N(host_mem_get)(uint8_t *dst, uint32_t ea, uint32_t n);
static inline void CTIL_N(host_mem_put)(const uint8_t *src, uint32_t ea, uint32_t n);

/* Big-endian guest words: one host load or store and a byte swap, except
 * for an access that wraps past the top of the memory (a byte at a time,
 * as the reference does; past a window's top a byte stops the program).
 * CTIL_MEM_BE<n>(v) is that swap: the word itself on a big-endian host */
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
#define CTIL_MEM_BE16(v) (v)
#define CTIL_MEM_BE32(v) (v)
#define CTIL_MEM_BE64(v) (v)
#else
#define CTIL_MEM_BE16(v) __builtin_bswap16(v)
#define CTIL_MEM_BE32(v) __builtin_bswap32(v)
#define CTIL_MEM_BE64(v) __builtin_bswap64(v)
#endif
#define CTIL_MEM_FITS(ea, n) ((ea) <= CTIL_MEM_TOP - ((n) - 1))

/* a range that runs past the top (unix.c): out of line, so that a range known at compile time is not
 * folded with the copy that fits. FreeBSD clang 19.1.7 at -O2 read a byte loop over (uint32_t)(ea + k)
 * inlined with EA = FFFFFFF8 as one 16-byte load at EA, past the memory (lower_memcopy) */
void CTIL_N(host_mem_get_wrapped)(uint8_t *dst, uint32_t ea, uint32_t n);
void CTIL_N(host_mem_put_wrapped)(const uint8_t *src, uint32_t ea, uint32_t n);

static inline void CTIL_N(host_mem_get)(uint8_t *dst, uint32_t ea, uint32_t n)
{
	if (CTIL_MEM_RANGE_FITS(ea, n)) {
		CTIL_N(mem_copy_from)(dst, ea, n);
		return;
	}
	CTIL_N(host_mem_get_wrapped)(dst, ea, n);
}

static inline void CTIL_N(host_mem_put)(const uint8_t *src, uint32_t ea, uint32_t n)
{
	if (CTIL_MEM_RANGE_FITS(ea, n)) {
		CTIL_N(mem_copy_to)(ea, src, n);
		return;
	}
	CTIL_N(host_mem_put_wrapped)(src, ea, n);
}

/* no software page table in use (CTIL_SOFT_ALIAS): a word at EA that fits is at CTIL_MEM_PTR(EA), with no span
   to test (mem_span's NULL is the table's); 0 without the table, where mem_span is that pointer already */
#if CTIL_SOFT_ALIAS
#define CTIL_MEM_PLAIN() __builtin_expect(__atomic_load_n(&CTIL_N(fmem_soft), __ATOMIC_RELAXED) == NULL, 1)
#else
#define CTIL_MEM_PLAIN() 0
#endif

/* a word's bytes one at a time, where they are not one span (past the memory's top, or across an aliased page): out
   of line (CTIL_SPLIT), so that each use inlines only the one load or store and its byte swap */
CTIL_SPLIT uint16_t CTIL_N(host_mem_read16_split)(uint32_t ea)
{
	return (uint16_t)((unsigned)CTIL_N(host_mem_read8)(ea) << 8 | CTIL_N(host_mem_read8)((uint32_t)(ea + 1)));
}

CTIL_INLINE uint16_t CTIL_N(host_mem_read16)(uint32_t ea)
{
	uint16_t v;
	if (CTIL_MEM_FITS(ea, 2)) {
		uint8_t *p;
		if (CTIL_MEM_PLAIN()) {
			memcpy(&v, CTIL_MEM_PTR(ea), 2);
			return CTIL_MEM_BE16(v);
		}
		p = CTIL_N(mem_span)(ea, 2);
		if (__builtin_expect(CTIL_MEM_SPAN_OK(p), 1)) {
			memcpy(&v, p, 2);
			return CTIL_MEM_BE16(v);
		}
	}
	return CTIL_N(host_mem_read16_split)(ea);
}

CTIL_SPLIT uint32_t CTIL_N(host_mem_read32_split)(uint32_t ea)
{
	return (uint32_t)CTIL_N(host_mem_read16)(ea) << 16 | CTIL_N(host_mem_read16)((uint32_t)(ea + 2));
}

CTIL_INLINE uint32_t CTIL_N(host_mem_read32)(uint32_t ea)
{
	uint32_t v;
	if (CTIL_MEM_FITS(ea, 4)) {
		uint8_t *p;
		if (CTIL_MEM_PLAIN()) {
			memcpy(&v, CTIL_MEM_PTR(ea), 4);
			return CTIL_MEM_BE32(v);
		}
		p = CTIL_N(mem_span)(ea, 4);
		if (__builtin_expect(CTIL_MEM_SPAN_OK(p), 1)) {
			memcpy(&v, p, 4);
			return CTIL_MEM_BE32(v);
		}
	}
	return CTIL_N(host_mem_read32_split)(ea);
}

CTIL_SPLIT uint64_t CTIL_N(host_mem_read64_split)(uint32_t ea)
{
	return (uint64_t)CTIL_N(host_mem_read32)(ea) << 32 | CTIL_N(host_mem_read32)((uint32_t)(ea + 4));
}

CTIL_INLINE uint64_t CTIL_N(host_mem_read64)(uint32_t ea)
{
	uint64_t v;
	if (CTIL_MEM_FITS(ea, 8)) {
		uint8_t *p;
		if (CTIL_MEM_PLAIN()) {
			memcpy(&v, CTIL_MEM_PTR(ea), 8);
			return CTIL_MEM_BE64(v);
		}
		p = CTIL_N(mem_span)(ea, 8);
		if (__builtin_expect(CTIL_MEM_SPAN_OK(p), 1)) {
			memcpy(&v, p, 8);
			return CTIL_MEM_BE64(v);
		}
	}
	return CTIL_N(host_mem_read64_split)(ea);
}

CTIL_SPLIT void CTIL_N(host_mem_write16_split)(uint32_t ea, uint16_t v)
{
	CTIL_N(host_mem_write8)(ea, (uint8_t)(v >> 8));
	CTIL_N(host_mem_write8)((uint32_t)(ea + 1), (uint8_t)v);
}

CTIL_INLINE void CTIL_N(host_mem_write16)(uint32_t ea, uint16_t v)
{
	if (CTIL_MEM_FITS(ea, 2)) {
		uint8_t *p;
		if (CTIL_MEM_PLAIN()) {
			v = CTIL_MEM_BE16(v);
			memcpy(CTIL_MEM_PTR(ea), &v, 2);
			return;
		}
		p = CTIL_N(mem_span)(ea, 2);
		if (__builtin_expect(CTIL_MEM_SPAN_OK(p), 1)) {
			v = CTIL_MEM_BE16(v);
			memcpy(p, &v, 2);
			return;
		}
	}
	CTIL_N(host_mem_write16_split)(ea, v);
}

CTIL_SPLIT void CTIL_N(host_mem_write32_split)(uint32_t ea, uint32_t v)
{
	CTIL_N(host_mem_write16)(ea, (uint16_t)(v >> 16));
	CTIL_N(host_mem_write16)((uint32_t)(ea + 2), (uint16_t)v);
}

CTIL_INLINE void CTIL_N(host_mem_write32)(uint32_t ea, uint32_t v)
{
	if (CTIL_MEM_FITS(ea, 4)) {
		uint8_t *p;
		if (CTIL_MEM_PLAIN()) {
			v = CTIL_MEM_BE32(v);
			memcpy(CTIL_MEM_PTR(ea), &v, 4);
			return;
		}
		p = CTIL_N(mem_span)(ea, 4);
		if (__builtin_expect(CTIL_MEM_SPAN_OK(p), 1)) {
			v = CTIL_MEM_BE32(v);
			memcpy(p, &v, 4);
			return;
		}
	}
	CTIL_N(host_mem_write32_split)(ea, v);
}

CTIL_SPLIT void CTIL_N(host_mem_write64_split)(uint32_t ea, uint64_t v)
{
	CTIL_N(host_mem_write32)(ea, (uint32_t)(v >> 32));
	CTIL_N(host_mem_write32)((uint32_t)(ea + 4), (uint32_t)v);
}

CTIL_INLINE void CTIL_N(host_mem_write64)(uint32_t ea, uint64_t v)
{
	if (CTIL_MEM_FITS(ea, 8)) {
		uint8_t *p;
		if (CTIL_MEM_PLAIN()) {
			v = CTIL_MEM_BE64(v);
			memcpy(CTIL_MEM_PTR(ea), &v, 8);
			return;
		}
		p = CTIL_N(mem_span)(ea, 8);
		if (__builtin_expect(CTIL_MEM_SPAN_OK(p), 1)) {
			v = CTIL_MEM_BE64(v);
			memcpy(p, &v, 8);
			return;
		}
	}
	CTIL_N(host_mem_write64_split)(ea, v);
}

static inline CTIL_N(u128) CTIL_N(host_mem_read128)(uint32_t ea)
{
	return CTIL_N(mk128)(CTIL_N(host_mem_read64)(ea), CTIL_N(host_mem_read64)((uint32_t)(ea + 8)));
}

static inline void CTIL_N(host_mem_write128)(uint32_t ea, CTIL_N(u128) v)
{
	CTIL_N(host_mem_write64)(ea, v.hi);
	CTIL_N(host_mem_write64)((uint32_t)(ea + 8), v.lo);
}

/* the thread machinery's host mode (src/core/sched/hosts.lisp, host.lisp): a
 * host thread for each guest thread, one machine lock, a condition
 * variable for each slot and one (WHO = 256) for the run loop. unix.c's
 * host_sched_start runs the entry the description defines with
 * (define-entry ... "sched_thread" ...). */
int32_t CTIL_N(host_sched_start)(uint32_t slot);
void CTIL_N(host_sched_lock)(void);
void CTIL_N(host_sched_unlock)(void);
void CTIL_N(host_sched_wait)(uint32_t who, uint64_t usec);
void CTIL_N(host_sched_signal)(uint32_t who);
void CTIL_N(host_sched_broadcast)(void);
uint32_t CTIL_N(host_sched_self)(void);
uint8_t CTIL_N(host_sched_held)(void);
uint64_t CTIL_N(host_sched_usec)(void);
int32_t CTIL_N(host_sched_affinity)(uint64_t lo, uint64_t hi);

/* in-kernel multi-object syncpoint wait (/dev/ntsync on Linux and FreeBSD,
 * src/core/sched/hosts.lisp): 0/1 availability, event/semaphore handles (0..255),
 * and wait-any / wait-all over up to 4 handles. timeout_us: 0 = non-blocking poll,
 * UINT64_MAX = infinite wait, else relative microseconds. Wait returns ready index
 * (0..count-1; 0 for wait-all), -1 on timeout, -2 on error or unavailable. */
uint8_t CTIL_N(host_ntsync_avail)(void);
int32_t CTIL_N(host_ntsync_event_create)(uint8_t manual, uint8_t signaled);
int32_t CTIL_N(host_ntsync_sem_create)(uint32_t count, uint32_t max_count);
int32_t CTIL_N(host_ntsync_close)(int32_t handle);
int32_t CTIL_N(host_ntsync_event_set)(int32_t handle);
int32_t CTIL_N(host_ntsync_event_reset)(int32_t handle);
int32_t CTIL_N(host_ntsync_sem_release)(int32_t handle, uint32_t count);
int32_t CTIL_N(host_ntsync_wait)(uint8_t wait_all, int32_t h0, int32_t h1,
				 int32_t h2, int32_t h3, uint32_t count,
				 uint64_t timeout_us);

/* the waits (src/core/wait.lisp): how late a sleep ends here, nanoseconds;
   wait NS nanoseconds by WAY (1 sleep, 2 spin pause, 3 spin mwaitx, 4 and 5
   the sleep then that spin), the spins counting the time-stamp counter at
   MHZ ticks a microsecond */
uint64_t CTIL_N(host_wait_late)(void);
void CTIL_N(host_wait_run)(uint64_t ns, uint8_t way, uint32_t mhz);

/* the wide space (src/core/mem.lisp): 2^bits bytes reserved by
 * host_wmem_reserve, sparse (the system gives a page memory when it is first
 * touched), with a page past its end so that an access at its top end stays
 * in the reservation. The description masks each address to the space's
 * bits before the access. Its accesses are little-endian. */
extern uint8_t *CTIL_N(wmem) CTIL_KIT_GLOBAL;
#if CTIL_SOFT_ALIAS
/* its software page table, as guest memory's (fmem_soft): a plain load of the pointer, an acquire fence once seen */
extern uint8_t ***CTIL_N(wmem_soft) CTIL_KIT_GLOBAL;
extern size_t CTIL_N(wmem_soft_n) CTIL_KIT_GLOBAL;
#endif
void CTIL_N(host_wmem_reserve)(uint8_t bits);
/* two views of the same pages (src/core/mem.lisp, HOST-WMEM-ALIAS): the size bytes at to are
 * the pages at from until host_wmem_unalias, which gives to pages of its own again, zeroed. Each argument is on
 * a 4 KiB page. On 4 KiB hosts the pages at from become one memory with no file behind it, mapped at both places
 * (at most CTIL_WMEM_ALIASES ranges); on larger host pages a 4 KiB software page table tracks aliased pages directly */
#define CTIL_WMEM_ALIASES 16
void CTIL_N(host_wmem_alias)(uint64_t to, uint64_t from, uint64_t size);
void CTIL_N(host_wmem_unalias)(uint64_t to, uint64_t size);
/* the size bytes at to become zero (src/core/mem.lisp, HOST-WMEM-ZERO): the whole host pages are pages of their
 * own again, which the system gives memory when they are next touched, and the parts at the ends get zeros
 * written. No page of the range is the to of an alias */
void CTIL_N(host_wmem_zero)(uint64_t to, uint64_t size);
/* bulk copy between flat guest memory and the wide space (src/core/mem.lisp) */
uint32_t CTIL_N(host_wmem_copy_from_flat)(uint64_t dst, uint32_t src, uint32_t n);
uint32_t CTIL_N(host_wmem_copy_to_flat)(uint32_t dst, uint64_t src, uint32_t n);

#if CTIL_WMEM_NATIVE
static inline uint8_t *CTIL_N(wmem_at)(uint64_t ea) { return (uint8_t *)(uintptr_t)ea; }
static inline uint8_t *CTIL_N(wmem_span)(uint64_t ea, uint32_t n)
{
	(void)n;
	return (uint8_t *)(uintptr_t)ea;
}
#else
CTIL_INLINE uint8_t *CTIL_N(wmem_at)(uint64_t ea)
{
#if CTIL_SOFT_ALIAS
	uint8_t ***l1 = __atomic_load_n(&CTIL_N(wmem_soft), __ATOMIC_RELAXED);
	if (__builtin_expect(l1 != NULL, 0)) {
		size_t i1 = (size_t)(ea >> 24);
		__atomic_thread_fence(__ATOMIC_ACQUIRE);
		if (i1 < CTIL_N(wmem_soft_n)) {
			uint8_t **l2 = __atomic_load_n(&l1[i1], __ATOMIC_ACQUIRE);
			if (l2 != NULL) {
				uint8_t *pg = __atomic_load_n(&l2[(ea >> 12) & 4095u], __ATOMIC_ACQUIRE);
				if (__builtin_expect(pg != NULL, 0))
					return pg + (ea & 4095u);
			}
		}
	}
#endif
	return CTIL_N(wmem) + ea;
}

CTIL_INLINE uint8_t *CTIL_N(wmem_span)(uint64_t ea, uint32_t n)
{
#if CTIL_SOFT_ALIAS
	uint8_t ***l1 = __atomic_load_n(&CTIL_N(wmem_soft), __ATOMIC_RELAXED);
	if (__builtin_expect(l1 != NULL, 0)) {
		size_t i1;
		if (n > 4096u - (uint32_t)(ea & 4095u))
			return NULL;
		__atomic_thread_fence(__ATOMIC_ACQUIRE);
		i1 = (size_t)(ea >> 24);
		if (i1 < CTIL_N(wmem_soft_n)) {
			uint8_t **l2 = __atomic_load_n(&l1[i1], __ATOMIC_ACQUIRE);
			if (l2 != NULL) {
				uint8_t *pg = __atomic_load_n(&l2[(ea >> 12) & 4095u], __ATOMIC_ACQUIRE);
				if (__builtin_expect(pg != NULL, 0))
					return pg + (ea & 4095u);
			}
		}
	}
#else
	(void)n;
#endif
	return CTIL_N(wmem) + ea;
}
#endif

/* P, from wmem_span, is a span. Without the software page table, or in the native wide mode (where no software
 * page table is used), wmem_span never splits across a page boundary: this is the constant 1, so the fallback
 * path after it is not compiled. Testing P != NULL in CTIL_WMEM_NATIVE lets GCC take the fallback path as an
 * access at address 0 (-Werror=array-bounds on uint8_t[0]). */
#if !CTIL_WMEM_NATIVE && CTIL_SOFT_ALIAS
#define CTIL_WMEM_SPAN_OK(p) ((p) != NULL)
#else
#define CTIL_WMEM_SPAN_OK(p) 1
#endif

#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
#define CTIL_WMEM_LE16(v) __builtin_bswap16(v)
#define CTIL_WMEM_LE32(v) __builtin_bswap32(v)
#define CTIL_WMEM_LE64(v) __builtin_bswap64(v)
#else
#define CTIL_WMEM_LE16(v) (v)
#define CTIL_WMEM_LE32(v) (v)
#define CTIL_WMEM_LE64(v) (v)
#endif

static inline uint8_t CTIL_N(host_wmem_read8)(uint64_t ea) { return *CTIL_N(wmem_at)(ea); }
static inline void CTIL_N(host_wmem_write8)(uint64_t ea, uint8_t v) { *CTIL_N(wmem_at)(ea) = v; }
static inline uint16_t CTIL_N(host_wmem_read16)(uint64_t ea)
{
	uint8_t *p = CTIL_N(wmem_span)(ea, 2);
	if (__builtin_expect(CTIL_WMEM_SPAN_OK(p), 1)) {
		uint16_t v;
		memcpy(&v, p, 2);
		return CTIL_WMEM_LE16(v);
	}
	return (uint16_t)((unsigned)CTIL_N(host_wmem_read8)(ea) | (unsigned)CTIL_N(host_wmem_read8)(ea + 1) << 8);
}
static inline uint32_t CTIL_N(host_wmem_read32)(uint64_t ea)
{
	uint8_t *p = CTIL_N(wmem_span)(ea, 4);
	if (__builtin_expect(CTIL_WMEM_SPAN_OK(p), 1)) {
		uint32_t v;
		memcpy(&v, p, 4);
		return CTIL_WMEM_LE32(v);
	}
	return (uint32_t)CTIL_N(host_wmem_read16)(ea) | (uint32_t)CTIL_N(host_wmem_read16)(ea + 2) << 16;
}
static inline uint64_t CTIL_N(host_wmem_read64)(uint64_t ea)
{
	uint8_t *p = CTIL_N(wmem_span)(ea, 8);
	if (__builtin_expect(CTIL_WMEM_SPAN_OK(p), 1)) {
		uint64_t v;
		memcpy(&v, p, 8);
		return CTIL_WMEM_LE64(v);
	}
	return (uint64_t)CTIL_N(host_wmem_read32)(ea) | (uint64_t)CTIL_N(host_wmem_read32)(ea + 4) << 32;
}
static inline void CTIL_N(host_wmem_write16)(uint64_t ea, uint16_t v)
{
	uint8_t *p = CTIL_N(wmem_span)(ea, 2);
	if (__builtin_expect(CTIL_WMEM_SPAN_OK(p), 1)) {
		v = CTIL_WMEM_LE16(v);
		memcpy(p, &v, 2);
		return;
	}
	CTIL_N(host_wmem_write8)(ea, (uint8_t)v);
	CTIL_N(host_wmem_write8)(ea + 1, (uint8_t)(v >> 8));
}
static inline void CTIL_N(host_wmem_write32)(uint64_t ea, uint32_t v)
{
	uint8_t *p = CTIL_N(wmem_span)(ea, 4);
	if (__builtin_expect(CTIL_WMEM_SPAN_OK(p), 1)) {
		v = CTIL_WMEM_LE32(v);
		memcpy(p, &v, 4);
		return;
	}
	CTIL_N(host_wmem_write16)(ea, (uint16_t)v);
	CTIL_N(host_wmem_write16)(ea + 2, (uint16_t)(v >> 16));
}
static inline void CTIL_N(host_wmem_write64)(uint64_t ea, uint64_t v)
{
	uint8_t *p = CTIL_N(wmem_span)(ea, 8);
	if (__builtin_expect(CTIL_WMEM_SPAN_OK(p), 1)) {
		v = CTIL_WMEM_LE64(v);
		memcpy(p, &v, 8);
		return;
	}
	CTIL_N(host_wmem_write32)(ea, (uint32_t)v);
	CTIL_N(host_wmem_write32)(ea + 4, (uint32_t)(v >> 32));
}
static inline CTIL_N(u128) CTIL_N(host_wmem_read128)(uint64_t ea)
{
	return CTIL_N(mk128)(CTIL_N(host_wmem_read64)(ea + 8), CTIL_N(host_wmem_read64)(ea));
}
static inline void CTIL_N(host_wmem_write128)(uint64_t ea, CTIL_N(u128) v)
{
	CTIL_N(host_wmem_write64)(ea, v.lo);
	CTIL_N(host_wmem_write64)(ea + 8, v.hi);
}

/* Horizon's shared fonts (src/os/horizon/service/pl.lisp): the stand-in of each type that a build with
 * CTIL_PL_FONTS compiles in, from the file tools/plfont writes (cmake/plfont.cmake), and no font in another build
 * (the lowered tests, the dos resolute, a kit built with no font files). host_pl_font_size gives the bytes of
 * TYPE's font (0 to 5), 0 for none; host_pl_font_copy writes them at TO in the wide space */
#ifdef CTIL_PL_FONTS
extern const unsigned char *const xspe_pl_font[6];
extern const uint32_t xspe_pl_font_size[6];
#endif
static inline uint32_t CTIL_N(host_pl_font_size)(uint32_t type)
{
#ifdef CTIL_PL_FONTS
	return type < 6 ? xspe_pl_font_size[type] : 0;
#else
	(void)type;
	return 0;
#endif
}
static inline void CTIL_N(host_pl_font_copy)(uint32_t type, uint64_t to)
{
#ifdef CTIL_PL_FONTS
	uint32_t at = 0, size = CTIL_N(host_pl_font_size)(type);
	while (at < size) {
		uint32_t n = 4096u - (uint32_t)((to + at) & 4095u);
		uint8_t *p;
		if (n > size - at)
			n = size - at;
		p = CTIL_N(wmem_span)(to + at, n);
		if (CTIL_WMEM_SPAN_OK(p)) {
			memcpy(p, xspe_pl_font[type] + at, n);
		} else {
			uint32_t i;
			for (i = 0; i < n; i++)
				CTIL_N(host_wmem_write8)(to + at + i, xspe_pl_font[type][at + i]);
		}
		at += n;
	}
#else
	(void)type, (void)to;
#endif
}

/* compare-and-swap (src/core/mem.lisp, MEM-CAS and WMEM-CAS): 1 when the
 * word held OLD and now holds NEW, else 0. The guest's exclusives and
 * reservations in a build whose guest threads are host threads
 * (XSPE_THREADS_HOST). Values come in the description's order (the flat
 * space big-endian, the wide space little-endian) and are stored as its
 * other accesses store them. A word that wraps at the end of the flat
 * space, and anything the host cannot swap in one instruction, goes under
 * one lock (unix.c), atomic against the others that take it. */
void CTIL_N(host_cas_lock)(void);
/* the stripe of the 128-byte line that holds EA (src/core/mem.lisp,
 * LINE-LOCKED): the reservation stores of a line take it, so that they are
 * atomic with each other (the SPU's putllc compares and copies 128 bytes) */
/* core's HOST-MEM-ALIAS (src/core/mem.lisp): a guest address whose bits 59:28 the {4:28} host map
 * drops, in a build with the switch mem-alias-check; reports it and aborts */
void CTIL_N(host_mem_alias)(uint64_t ea);
void CTIL_N(host_line_lock)(uint64_t ea);
void CTIL_N(host_line_unlock)(uint64_t ea);
void CTIL_N(host_cas_unlock)(void);
uint8_t CTIL_N(host_wmem_cas128)(uint64_t ea, uint64_t oldlo, uint64_t oldhi, uint64_t newlo, uint64_t newhi);

/* the accesses before it and after it stay in order (src/core/order.lisp): bits 1 load-load, 2 load-store,
 * 4 store-store, 8 store-load. A fence of the compiler's, which knows what its host needs an instruction for */
static inline void CTIL_N(host_barrier)(uint8_t order)
{
	if (order & 8)
		__atomic_thread_fence(__ATOMIC_SEQ_CST);
	else if (order & 4)
		__atomic_thread_fence(__ATOMIC_ACQ_REL);
	else if (order)
		__atomic_thread_fence(__ATOMIC_ACQUIRE);
}

/* CTIL_ONE_THREAD (the dos resolute: one thread, and no interrupt handler touches guest memory): a plain compare
 * and store, which an i386 build's 8-byte words at 4-byte alignment would otherwise take to compiler-rt's locked
 * __atomic_compare_exchange (a system's futex) */
#ifdef CTIL_ONE_THREAD
#define CTIL_CAS(p, o, n)                                                                                       \
	__extension__({                                                                                         \
		__typeof__(p) cas_p_ = (p);                                                                     \
		uint8_t cas_r_ = *cas_p_ == (o);                                                                \
		if (cas_r_)                                                                                     \
			*cas_p_ = (n);                                                                          \
		cas_r_;                                                                                         \
	})
#else
#define CTIL_CAS(p, o, n) ((uint8_t)__atomic_compare_exchange_n((p), &(o), (n), 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST))
#endif

static inline uint8_t CTIL_N(host_mem_cas32)(uint32_t ea, uint32_t old, uint32_t new_)
{
	uint8_t r;
	if (CTIL_MEM_FITS(ea, 4) && !(ea & 3)) {
		uint32_t o = CTIL_MEM_BE32(old);
		return CTIL_CAS((uint32_t *)(void *)CTIL_N(mem_at)(ea), o, CTIL_MEM_BE32(new_));
	}
	CTIL_N(host_cas_lock)();
	r = CTIL_N(host_mem_read32)(ea) == old;
	if (r)
		CTIL_N(host_mem_write32)(ea, new_);
	CTIL_N(host_cas_unlock)();
	return r;
}
static inline uint8_t CTIL_N(host_mem_cas64)(uint32_t ea, uint64_t old, uint64_t new_)
{
	uint8_t r;
	if (CTIL_MEM_FITS(ea, 8) && !(ea & 7)) {
		uint64_t o = CTIL_MEM_BE64(old);
		return CTIL_CAS((uint64_t *)(void *)CTIL_N(mem_at)(ea), o, CTIL_MEM_BE64(new_));
	}
	CTIL_N(host_cas_lock)();
	r = CTIL_N(host_mem_read64)(ea) == old;
	if (r)
		CTIL_N(host_mem_write64)(ea, new_);
	CTIL_N(host_cas_unlock)();
	return r;
}
static inline uint8_t CTIL_N(host_wmem_cas8)(uint64_t ea, uint8_t old, uint8_t new_)
{
	return CTIL_CAS(CTIL_N(wmem_at)(ea), old, new_);
}
/* an unaligned word: x86-64's locked compare-exchange takes it (a split lock); other hosts take the lock */
#if defined(__x86_64__)
#define CTIL_WMEM_ATOMIC_ALIGNED(ea, n) 1
#else
#define CTIL_WMEM_ATOMIC_ALIGNED(ea, n) (((ea) & ((uint64_t)(n) - 1u)) == 0)
#endif

static inline uint8_t CTIL_N(host_wmem_cas16)(uint64_t ea, uint16_t old, uint16_t new_)
{
	uint8_t r;
	if (CTIL_WMEM_ATOMIC_ALIGNED(ea, 2)) {
		uint8_t *p = CTIL_N(wmem_span)(ea, 2);
		if (__builtin_expect(CTIL_WMEM_SPAN_OK(p), 1)) {
			uint16_t o = CTIL_WMEM_LE16(old);
			return CTIL_CAS((uint16_t *)(void *)p, o, CTIL_WMEM_LE16(new_));
		}
	}
	CTIL_N(host_cas_lock)();
	r = CTIL_N(host_wmem_read16)(ea) == old;
	if (r)
		CTIL_N(host_wmem_write16)(ea, new_);
	CTIL_N(host_cas_unlock)();
	return r;
}
static inline uint8_t CTIL_N(host_wmem_cas32)(uint64_t ea, uint32_t old, uint32_t new_)
{
	uint8_t r;
	if (CTIL_WMEM_ATOMIC_ALIGNED(ea, 4)) {
		uint8_t *p = CTIL_N(wmem_span)(ea, 4);
		if (__builtin_expect(CTIL_WMEM_SPAN_OK(p), 1)) {
			uint32_t o = CTIL_WMEM_LE32(old);
			return CTIL_CAS((uint32_t *)(void *)p, o, CTIL_WMEM_LE32(new_));
		}
	}
	CTIL_N(host_cas_lock)();
	r = CTIL_N(host_wmem_read32)(ea) == old;
	if (r)
		CTIL_N(host_wmem_write32)(ea, new_);
	CTIL_N(host_cas_unlock)();
	return r;
}
static inline uint8_t CTIL_N(host_wmem_cas64)(uint64_t ea, uint64_t old, uint64_t new_)
{
	uint8_t r;
	if (CTIL_WMEM_ATOMIC_ALIGNED(ea, 8)) {
		uint8_t *p = CTIL_N(wmem_span)(ea, 8);
		if (__builtin_expect(CTIL_WMEM_SPAN_OK(p), 1)) {
			uint64_t o = CTIL_WMEM_LE64(old);
			return CTIL_CAS((uint64_t *)(void *)p, o, CTIL_WMEM_LE64(new_));
		}
	}
	CTIL_N(host_cas_lock)();
	r = CTIL_N(host_wmem_read64)(ea) == old;
	if (r)
		CTIL_N(host_wmem_write64)(ea, new_);
	CTIL_N(host_cas_unlock)();
	return r;
}

/* an atomic read-modify-write of the wide space (src/core/mem.lisp, RMW-MEM): the word at EA becomes OP of it and
 * V, -> the word it held. OP is the position in core's *RMW-OPS*, a constant of each call: 0 add, 1 and, 2 or, 3 xor,
 * 4 smax, 5 smin, 6 umax, 7 umin, 8 swap, 9 cas (V when the word is C). Sequentially consistent, as the
 * compare-and-swaps are. On a little-endian host the operations the host has are one instruction; the others, and
 * each one on a big-endian host (the word is stored little-endian), a compare-and-swap loop */
#define CTIL_RMW_NEW(T, S, op, o, v, c)                                                                         \
	((op) == 0   ? (T)((o) + (v))                                                                           \
	 : (op) == 1 ? (T)((o) & (v))                                                                           \
	 : (op) == 2 ? (T)((o) | (v))                                                                           \
	 : (op) == 3 ? (T)((o) ^ (v))                                                                           \
	 : (op) == 4 ? ((S)(o) > (S)(v) ? (o) : (v))                                                            \
	 : (op) == 5 ? ((S)(o) < (S)(v) ? (o) : (v))                                                            \
	 : (op) == 6 ? ((o) > (v) ? (o) : (v))                                                                  \
	 : (op) == 7 ? ((o) < (v) ? (o) : (v))                                                                  \
	 : (op) == 8 ? (v)                                                                                      \
		     : ((o) == (c) ? (v) : (o)))
#define CTIL_LE8(v) (v)
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
#define CTIL_RMW_NATIVE 0
#else
#define CTIL_RMW_NATIVE 1
#endif
#define CTIL_RMW_FN(N, T, S, LE)                                                                                \
	static inline T CTIL_N(host_wmem_rmw##N)(uint64_t ea, uint8_t op, T v, T c)                             \
	{                                                                                                       \
		uint8_t *raw = NULL;                                                                            \
		int ok = 0;                                                                                     \
		T *p;                                                                                           \
		T o, n;                                                                                         \
		if (CTIL_WMEM_ATOMIC_ALIGNED(ea, sizeof(T))) {                                                  \
			raw = CTIL_N(wmem_span)(ea, (uint32_t)sizeof(T));                                       \
			ok = CTIL_WMEM_SPAN_OK(raw);                                                            \
		}                                                                                               \
		if (__builtin_expect(!ok, 0)) {                                                                 \
			CTIL_N(host_cas_lock)();                                                                \
			o = CTIL_N(host_wmem_read##N)(ea);                                                      \
			n = (T)CTIL_RMW_NEW(T, S, op, o, v, c);                                                 \
			if (op != 9 || o == c)                                                                  \
				CTIL_N(host_wmem_write##N)(ea, n);                                              \
			CTIL_N(host_cas_unlock)();                                                              \
			return o;                                                                               \
		}                                                                                               \
		p = (T *)(void *)raw;                                                                           \
		if (op == 9) {                                                                                  \
			o = LE(c);                                                                              \
			__atomic_compare_exchange_n(p, &o, LE(v), 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);       \
			return LE(o);                                                                           \
		}                                                                                               \
		if (CTIL_RMW_NATIVE) {                                                                          \
			switch (op) {                                                                           \
			case 0: return __atomic_fetch_add(p, v, __ATOMIC_SEQ_CST);                              \
			case 1: return __atomic_fetch_and(p, v, __ATOMIC_SEQ_CST);                              \
			case 2: return __atomic_fetch_or(p, v, __ATOMIC_SEQ_CST);                               \
			case 3: return __atomic_fetch_xor(p, v, __ATOMIC_SEQ_CST);                              \
			case 8: return __atomic_exchange_n(p, v, __ATOMIC_SEQ_CST);                             \
			default: break;                                                                         \
			}                                                                                       \
		}                                                                                               \
		o = __atomic_load_n(p, __ATOMIC_RELAXED);                                                       \
		do {                                                                                            \
			T x = LE(o);                                                                            \
			n = LE((T)CTIL_RMW_NEW(T, S, op, x, v, c));                                             \
		} while (!__atomic_compare_exchange_n(p, &o, n, 1, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED));       \
		return LE(o);                                                                                   \
	}
CTIL_RMW_FN(8, uint8_t, int8_t, CTIL_LE8)
CTIL_RMW_FN(16, uint16_t, int16_t, CTIL_WMEM_LE16)
CTIL_RMW_FN(32, uint32_t, int32_t, CTIL_WMEM_LE32)
CTIL_RMW_FN(64, uint64_t, int64_t, CTIL_WMEM_LE64)
/* the 16 bytes at EA, 16-aligned, the low doubleword first: a compare-and-swap, -> what they held (unix.c) */
/* the same through the values' addresses, for tools/xcc, which passes no struct to a host function */
void CTIL_N(host_wmem_cmpxchg128_at)(uint64_t ea, const CTIL_N(u128) *v, const CTIL_N(u128) *c, CTIL_N(u128) *old);
#ifdef __xspe_cc__
static inline CTIL_N(u128) CTIL_N(host_wmem_cmpxchg128)(uint64_t ea, CTIL_N(u128) v, CTIL_N(u128) c)
{
	CTIL_N(u128) old;
	CTIL_N(host_wmem_cmpxchg128_at)(ea, &v, &c, &old);
	return old;
}
#else
CTIL_N(u128) CTIL_N(host_wmem_cmpxchg128)(uint64_t ea, CTIL_N(u128) v, CTIL_N(u128) c);
#endif

/* a device node's driver (src/core/kmd.lisp's defhosts): open, ioctl and mmap, over an argument block this file
 * owns, so that a GPU host talks to the kernel's driver with no library between (src/isa/i915/drm.lisp) */
/* open PATH (followed by N in decimal when N >= 0) read-write, close-on-exec: an fd, or -errno */
int32_t CTIL_N(host_dev_open)(const char *path, int32_t n);
void CTIL_N(host_dev_close)(int32_t fd);
/* ioctl(FD, REQUEST, the argument block): 0, or -errno (EINTR and EAGAIN retried). REQUEST is in Linux's encoding
 * (src/core/kmd.lisp's KMD-IOC), re-encoded for the BSDs and macOS (devioc.h); one with no form on this OS is
 * refused, said on stderr: -EINVAL (over the BSDs' 8191 bytes) or -ENOSYS (an OS of neither encoding) */
int32_t CTIL_N(host_dev_ioctl)(int32_t fd, uint64_t request);
/* the argument block (4 KiB): cleared, written, read little-endian at a byte offset; its address plus OFF */
void CTIL_N(host_dev_arg_clear)(void);
void CTIL_N(host_dev_arg_set32)(uint32_t off, uint32_t v);
void CTIL_N(host_dev_arg_set64)(uint32_t off, uint64_t v);
uint32_t CTIL_N(host_dev_arg_get32)(uint32_t off);
uint64_t CTIL_N(host_dev_arg_get64)(uint32_t off);
uint64_t CTIL_N(host_dev_arg_addr)(uint32_t off);
/* 1 when the block holds TEXT and a 0 at OFF */
uint32_t CTIL_N(host_dev_arg_is)(uint32_t off, const char *text);
/* mmap(FD, OFFSET, SIZE), read-write, shared: a map number from 1, 0 when it fails (see _errno) */
uint32_t CTIL_N(host_dev_map)(int32_t fd, uint64_t offset, uint64_t size);
void CTIL_N(host_dev_unmap)(uint32_t map);
void CTIL_N(host_dev_map_write32)(uint32_t map, uint64_t off, uint32_t v);
uint32_t CTIL_N(host_dev_map_read32)(uint32_t map, uint64_t off);
/* the map's address plus OFF, N bytes on from it inside the map (a picture read in place), else a trap */
uint64_t CTIL_N(host_dev_map_addr)(uint32_t map, uint64_t off, uint64_t n);
/* N bytes of the map at OFF copied to guest memory at EA (a GPU's result written back), else a trap */
void CTIL_N(host_dev_map_to_guest)(uint32_t map, uint64_t off, uint32_t ea, uint32_t n);
/* the address of N bytes of guest memory at EA (a driver takes the CPU's own pages by it), else a trap */
uint64_t CTIL_N(host_dev_guest_addr)(uint32_t ea, uint32_t n);
/* a sync file signalled by DEADLINE (CLOCK_MONOTONIC, ns): 1, 0 not by then, -errno */
int32_t CTIL_N(host_dev_fence_wait)(int32_t fd, uint64_t deadline);
int32_t CTIL_N(host_dev_fence_ready)(int32_t fd);
uint32_t CTIL_N(host_dev_watch)(int32_t fd);
void CTIL_N(host_dev_unwatch)(int32_t fd);
/* a sync file signalled once A and B are: its fd, or -errno (-ENOSYS off Linux) */
int32_t CTIL_N(host_dev_fence_merge)(int32_t a, int32_t b);
/* a dma-buf's bytes, or -errno where the system gives none */
int64_t CTIL_N(host_dev_fd_size)(int32_t fd);
/* the last failure's errno, and an errno's text printed (strerror) */
/* CLOCK_MONOTONIC in nanoseconds (the clock of a DRM syncobj wait's absolute timeout) */
uint64_t CTIL_N(host_dev_now_ns)(void);
int32_t CTIL_N(host_dev_errno)(void);
void CTIL_N(host_dev_say_errno)(int32_t e);

/* independent loops' workers (ctilrt.h, docs/ctil.md "Independent loops"): FN's iterations 0..N-1 run on
 * a pool of host threads and the caller, back when all are done; a call from inside a worker runs its
 * loop there. <PREFIX>_PAR_WORKERS=n sets the count (1: the caller alone), default the online CPUs */
void CTIL_N(host_par_for)(ctil_par_fn fn, void *ctx, uint32_t n);
uint32_t CTIL_N(host_par_worker)(void);
#define CTIL_PAR_FOR(fn, ctx, n) CTIL_N(host_par_for)((fn), (ctx), (n))
#define CTIL_PAR_WORKER() CTIL_N(host_par_worker)()

/* the abstract window state (tools/ctil/resolute/window; window.c is this resolute's C file's) */
#include "../window/window.h"

#endif
