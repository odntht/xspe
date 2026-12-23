/* framewait.h - the frame's one deadline wait, driven by the build's command-ISA table (docs/hostisa.md).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Included once, by unix.c. The build solves the kit's frame (cmake/hostisa.cmake: the resolved hosts' tables in
 * src/hostisa/<option>/<host>.lisp) and writes its choice as gen/hostisa_kit.h (CTIL_HOSTISA_TABLE): two rows,
 * the best schedule with a fake CRTC's latch (a server's timer: Xvfb's Present) and with a real display's. The run
 * loop (src/run/machine.lisp) then runs a guest frame at once from its start to its present, and waits between two
 * frames in one kernel wait with a deadline (the build's wait host, XSPE_WAIT_HOST: kevent, io_uring, epoll, poll's
 * ppoll or select; one a build, never a run-time switch) that also watches the back ends' fds (the window's
 * connection: its events pumped at once; a GPU batch's sync file, for one wake: the presenter then shows the picture
 * that is done, PRESENT-LOOK).
 *
 * io_uring (Linux 5.5): each watched fd a one-shot IORING_OP_POLL_ADD, queued again at the next wait once it
 * completed, and one IORING_OP_TIMEOUT to the absolute deadline (CLOCK_MONOTONIC, IORING_TIMEOUT_ABS), all in the
 * one io_uring_enter that waits; the completions read from the CQ ring (uring.h, the ring the file and network hosts
 * use too). A kernel that refuses it (no io_uring, kernel.io_uring_disabled, a seccomp filter, a kernel before 5.5
 * that has no absolute TIMEOUT) is said once at the run's start, naming the build's wait host and what the run does
 * instead: the table off, pace-wait's order (--frame-table 0's); a run never changes the wait host.
 *
 * The start of the next frame (the table's anchor):
 *   HA_VBLANK      the vblank it aims at less the lead: the next vblank V(n) = phase + k period with
 *                  V(n) - lead >= max(now, the virtual clock's due time), n after the last aimed;
 *                  lead = the guest's frame (the build's estimate, replaced by the measured one: up at once,
 *                  down by 1/8 a frame) + the rest of the critical path + the latch + the margin;
 *   HA_COMPLETION  the last frame's completion (FIFO's order);
 *   HA_PACE        the virtual clock's due time: no vblank to aim at (a picture copied at once).
 * The vblank's period and phase come from the presenters' stamps (frame_vblank: X Present's CompleteNotify,
 * VK_KHR_present_wait, a DRM page-flip event): the period the mean over the longest baseline, the phase the lower
 * envelope of the last 32 stamps (a stamp is never early). Until there are two, the window state's refresh.
 *
 * --frame-table 0 turns the table off (today's order: pace-wait's sleep, the presenter's display thread), to
 * compare; --frame-stats 1 says at the exit what the frames cost (latency from a frame's start to the vblank that
 * showed it, or to its present's return where there is no vblank; late frames; time blocked in an API; asleep by
 * plan). --frame-crtc fake|real gives the display's kind where the back end cannot tell. */

#include <errno.h>
#include <poll.h>
#include <sys/select.h>
/* the wait host (XSPE_WAIT_HOST, cmake/switch.cmake): one a build; a binary with none (a test's) polls */
#if defined(CTIL_WAIT_KEVENT)
#include <sys/event.h>
#define HF_KQUEUE 1
#elif defined(CTIL_WAIT_EPOLL)
#include <sys/epoll.h>
#define HF_EPOLL 1
#elif defined(CTIL_WAIT_IO_URING)
#include "uring.h"
#define HF_IO_URING 1
#elif defined(CTIL_WAIT_SELECT)
#define HF_SELECT 1
#elif defined(CTIL_WAIT_PORT) || defined(CTIL_WAIT_DEVPOLL) || defined(CTIL_WAIT_POLLSET)
#error "this wait host is declared (src/hostisa/wait), not written yet: XSPE_WAIT_HOST=poll"
#endif

#ifdef CTIL_HOSTISA_TABLE
#include CTIL_HOSTISA_TABLE
#else
/* no table in this build (a test's binary): the run loop keeps pace-wait */
#define HOSTISA_KIT 0
#define HOSTISA_VBLANK 0
#define HOSTISA_REFRESH_NS 16666667ull
#define HOSTISA_REAL_LATCH_VERIFIED 0
enum { HA_VBLANK, HA_COMPLETION, HA_PACE };
enum { HW_BLOCK, HW_HELPER, HW_FIBER, HW_POLL, HW_MUX };
struct hostisa_row { unsigned char anchor, way, mix_after; unsigned long long guest_ns, rest_ns, latch_ns, margin_ns; };
static const struct hostisa_row hostisa_rows[2] = {
	{ HA_PACE, HW_HELPER, 0, 0, 0, 0, 0 }, { HA_PACE, HW_HELPER, 0, 0, 0, 0, 0 } };
#endif

#define HF_FDS 8
#define HF_STAMPS 32
#define HF_RING 4096       /* frames kept for the latency's statistics */

static struct {
	int on;                /* the table drives the run loop */
	int row;               /* hostisa_rows[row]: 0 a fake CRTC, 1 a real one */
	int crtc_said;
	int q;                 /* the kqueue or epoll fd, -1 none */
	int fd[HF_FDS], nfd;   /* the places used so far; an fd of -1: free, -2: free once io_uring's poll of it ends */
	unsigned char once[HF_FDS]; /* watched for one wake: the place is free after it */
	void (*wake[4])(void); /* the back ends' polls, at each wake (a presenter's pending present, a window's pump) */
	int nwake;
	/* the vblank's grid, CLOCK_MONOTONIC ns */
	uint64_t stamp[HF_STAMPS];
	uint32_t nstamp;
	uint64_t first_stamp, first_msc, last_stamp, last_msc, period, phase;
	/* the frame */
	uint64_t start;        /* this frame's start */
	uint64_t aimed;        /* the vblank this frame aims at, 0 none */
	uint64_t guest_ns;     /* the guest's frame, fed back: up at once, down by 1/8 */
	uint64_t seq;          /* frames shown */
	uint64_t prev_issue;   /* without the table: the last present's issue, the next frame's start */
	/* statistics (--frame-stats) */
	int stats;
	uint64_t f_start[HF_RING], f_aim[HF_RING], f_issue[HF_RING], f_shown[HF_RING];
	uint64_t blocked_ns, asleep_ns, late, repeats, wakes;
} HF = { .q = -1 };

static uint64_t hf_now(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

#if HF_IO_URING
/* the ring: at most HF_FDS polls and two TIMEOUTs in flight (the deadline's and one a past wait left, about to
   complete), so its 16 entries and the CQ's 32 never fill */
#define HF_URING_SQ 16u
#define HF_URING_TIMEOUT (1ull << 32) /* a TIMEOUT's user data: this bit and its number; a poll's: its fd's index + 1 */
static struct uring hf_ring;
static uint32_t hf_armed;    /* bit i: the poll of HF.fd[i] is in flight */
static uint32_t hf_failed;   /* bit i: its poll failed (said once): left out of the wait */
static uint64_t hf_tmo_at;   /* the deadline of the TIMEOUT in flight, 0 none */
static uint32_t hf_tmo_seq;  /* its number */
static struct __kernel_timespec hf_tmo_ts; /* the kernel copies it when it takes the entry, at the next submit */

/* a TIMEOUT to the absolute DEADLINE queued, its user data DATA -> 0 when the queue is full */
static int hf_uring_timeout(uint64_t deadline, uint64_t data)
{
	struct io_uring_sqe *e = uring_sqe(&hf_ring);
	if (!e)
		return 0;
	hf_tmo_ts.tv_sec = (long long)(deadline / 1000000000ull);
	hf_tmo_ts.tv_nsec = (long long)(deadline % 1000000000ull);
	e->opcode = IORING_OP_TIMEOUT;
	e->addr = (uint64_t)(uintptr_t)&hf_tmo_ts;
	e->len = 1;
	e->off = 0; /* the time alone, no count of completions */
	e->timeout_flags = IORING_TIMEOUT_ABS;
	e->user_data = data;
	return 1;
}

/* the ring, and the kernel's absolute TIMEOUT (Linux 5.5) asked once: one already due completes with -ETIME
   -> 0, or the negative errno of the refusal; *WHAT the step refused */
static int hf_uring_open(const char **what)
{
	int r, res = 0;
	*what = "io_uring_setup";
	r = uring_open_flags(&hf_ring, HF_URING_SQ, uring_wait_flags());
	if (r != 0)
		return r;
	*what = "an absolute IORING_OP_TIMEOUT";
	hf_uring_timeout(hf_now(), HF_URING_TIMEOUT);
	r = uring_submit(&hf_ring, 1);
	if (r != 0) {
		uring_close(&hf_ring);
		return r;
	}
	URING_EACH_CQE(&hf_ring, data, cres, {
		(void)data;
		res = cres;
	});
	if (res == -ETIME)
		return 0;
	uring_close(&hf_ring);
	return res ? res : -EIO;
}

/* one io_uring_enter to the absolute DEADLINE: the polls of the fds with none in flight and the deadline's TIMEOUT
   (when it has none yet) submitted, and its wait -> the fds woken, or -1 and errno */
static int hf_uring_wait(uint64_t deadline)
{
	struct io_uring_sqe *e;
	int i, r, woke = 0;
	for (i = 0; i < HF.nfd; i++) {
		if (HF.fd[i] < 0 || (hf_armed | hf_failed) >> i & 1u)
			continue;
		if (!(e = uring_sqe(&hf_ring)))
			break;
		e->opcode = IORING_OP_POLL_ADD;
		e->fd = HF.fd[i];
		e->poll32_events = POLLIN;
		e->user_data = (uint64_t)i + 1u;
		hf_armed |= 1u << i;
	}
	/* a TIMEOUT a past wait left is due by now: its completion is dropped, by its number */
	if (hf_tmo_at != deadline && hf_uring_timeout(deadline, HF_URING_TIMEOUT | (hf_tmo_seq + 1u))) {
		hf_tmo_seq++;
		hf_tmo_at = deadline;
	}
	r = uring_submit(&hf_ring, 1);
	if (r != 0) {
		errno = -r;
		return -1;
	}
	URING_EACH_CQE(&hf_ring, data, res, {
		if (data & HF_URING_TIMEOUT) {
			if ((uint32_t)data == hf_tmo_seq)
				hf_tmo_at = 0;
		} else if (data >= 1u && data <= (uint64_t)HF.nfd) {
			i = (int)data - 1;
			hf_armed &= ~(1u << i);
			if (HF.fd[i] == -2) {
				HF.fd[i] = -1;
			} else if (HF.once[i]) {
				/* a poll that failed ends the watch too: the presenter's own look says what the file has */
				HF.fd[i] = -1;
				woke++;
			} else if (res < 0) {
				hf_failed |= 1u << i;
				fprintf(stderr, "frame: io_uring's poll of fd %d failed (%d): the wait leaves it out\n", HF.fd[i],
					(int)res);
			} else
				woke++;
		}
	});
	return woke;
}
#endif

/* ---- the presenters' side ---- */

/* the display's kind: REAL 1 a display's CRTC, 0 a server's timer (Xvfb's Present); the row follows */
void CTIL_N(frame_crtc)(int real)
{
	HF.row = real ? 1 : 0;
	HF.crtc_said = 1;
}

/* the table row's way for WAIT (0 the completion's): HW_HELPER keeps a presenter's display thread */
int CTIL_N(frame_way)(void)
{
	return HF.on ? hostisa_rows[HF.row].way : HW_HELPER;
}

/* 1 when the table drives the run loop (a presenter shows on the machine's thread) */
int CTIL_N(frame_driven)(void) { return HF.on; }

/* the fd of place I joins the queue -> 0, or -1 when the kernel refuses it */
static int hf_add(int i)
{
#if HF_KQUEUE
	struct kevent ev;
	EV_SET(&ev, HF.fd[i], EVFILT_READ, EV_ADD | (HF.once[i] ? EV_ONESHOT : 0), 0, 0, 0);
	return kevent(HF.q, &ev, 1, NULL, 0, NULL);
#elif HF_EPOLL
	struct epoll_event ev;
	memset(&ev, 0, sizeof ev);
	ev.events = EPOLLIN;
	ev.data.fd = HF.fd[i];
	return epoll_ctl(HF.q, EPOLL_CTL_ADD, HF.fd[i], &ev);
#else
	/* io_uring: its poll queued at the next wait, in the same io_uring_enter (hf_uring_wait) */
	(void)i;
	return 0;
#endif
}

/* a free place, or -1 */
static int hf_place(void)
{
	int i;
	for (i = 0; i < HF.nfd; i++)
		if (HF.fd[i] == -1)
			return i;
	return HF.nfd < HF_FDS ? HF.nfd++ : -1;
}

/* place I is watched no more. FIRED 1: its one wake came, and kqueue has dropped it by itself */
static void hf_drop(int i, int fired)
{
#if HF_KQUEUE
	if (!fired && HF.q >= 0) {
		struct kevent ev;
		EV_SET(&ev, HF.fd[i], EVFILT_READ, EV_DELETE, 0, 0, 0);
		kevent(HF.q, &ev, 1, NULL, 0, NULL);
	}
#elif HF_EPOLL
	(void)fired;
	if (HF.q >= 0)
		epoll_ctl(HF.q, EPOLL_CTL_DEL, HF.fd[i], NULL);
#else
	(void)fired;
#endif
#if HF_IO_URING
	if (hf_armed >> i & 1u) {
		HF.fd[i] = -2;
		return;
	}
#endif
	HF.fd[i] = -1;
}

#if !HF_IO_URING /* its completions name the place themselves (hf_uring_wait) */
/* FD woke the wait: its place is free when it was watched for one wake */
static void hf_woke(int fd)
{
	int i;
	for (i = 0; i < HF.nfd; i++)
		if (HF.fd[i] == fd && HF.once[i])
			hf_drop(i, 1);
}
#endif

/* FD joins the deadline wait: readable, the wait wakes and the back ends' polls run */
void CTIL_N(frame_watch_fd)(int fd)
{
	int i;
	if (fd < 0)
		return;
	for (i = 0; i < HF.nfd; i++)
		if (HF.fd[i] == fd)
			return;
	if ((i = hf_place()) < 0)
		return;
	HF.fd[i] = fd;
	HF.once[i] = 0;
	if (HF.q >= 0)
		hf_add(i);
}

/* a sync file, or any fd that is readable once: the deadline wait wakes for it once, and the kit's PRESENT-LOOK runs
   (src/isa/i915/drm.lisp's HOST-DEV-WATCH) -> 1, or 0: not watched, for there is no such wait, no place, or the kernel
   refuses this kind of file */
uint32_t CTIL_N(host_dev_watch)(int32_t fd)
{
	int i;
	if (!HF.on || fd < 0 || (i = hf_place()) < 0)
		return 0;
	HF.fd[i] = fd;
	HF.once[i] = 1;
	if (HF.q >= 0 && hf_add(i) != 0) {
		HF.fd[i] = -1;
		return 0;
	}
	return 1;
}

/* FD is about to be closed: watched no more */
void CTIL_N(host_dev_unwatch)(int32_t fd)
{
	int i;
	for (i = 0; fd >= 0 && i < HF.nfd; i++)
		if (HF.fd[i] == fd && HF.once[i])
			hf_drop(i, 0);
}

/* FN runs at each wake of the deadline wait (and once before it sleeps) */
void CTIL_N(frame_on_wake)(void (*fn)(void))
{
	if (HF.nwake < 4)
		HF.wake[HF.nwake++] = fn;
}

/* NS of the calling thread's time blocked in a host API (an acquire's wait, a reply's): the statistics' */
void CTIL_N(frame_blocked)(uint64_t ns) { HF.blocked_ns += ns; }

/* the frame's present was issued now -> its number, for frame_vblank */
uint64_t CTIL_N(frame_shown)(void)
{
	uint64_t s = HF.seq++, i = s % HF_RING, now = hf_now();
	/* without the table a guest frame starts when the last one's present returned: the machine goes on */
	if (!HF.on) {
		HF.f_start[i] = HF.prev_issue;
		HF.prev_issue = now;
	} else
		HF.f_start[i] = HF.start;
	HF.f_aim[i] = HF.aimed;
	HF.f_issue[i] = now;
	HF.f_shown[i] = 0;
	return s;
}

/* the number frame_shown gives next (hostframe.h) */
uint64_t CTIL_N(frame_next)(void) { return HF.seq; }

/* the vblank this frame aims at, 0 none (hostframe.h) */
uint64_t CTIL_N(frame_aimed)(void) { return HF.aimed; }

/* frame SEQ was shown at the vblank of NS (CLOCK_MONOTONIC), its counter MSC (0 when the source has none) */
void CTIL_N(frame_vblank)(uint64_t seq, uint64_t ns, uint64_t msc)
{
	uint32_t k;
	if (seq < HF.seq && HF.seq - seq <= HF_RING && HF.f_shown[seq % HF_RING] == 0)
		HF.f_shown[seq % HF_RING] = ns;
	/* the grid: the period over the longest baseline (by the counter when there is one, else by the stamps'
	   nearest multiple of the last period), the phase the lower envelope of the last stamps */
	if (HF.nstamp == 0) {
		HF.first_stamp = ns;
		HF.first_msc = msc;
	} else if (msc > HF.first_msc && msc != HF.last_msc) {
		HF.period = (ns - HF.first_stamp) / (msc - HF.first_msc);
	} else if (msc == 0 && ns > HF.last_stamp) {
		uint64_t p = HF.period ? HF.period : HOSTISA_REFRESH_NS, d = ns - HF.first_stamp;
		uint64_t n = (d + p / 2) / p;
		if (n > 0)
			HF.period = d / n;
	}
	HF.last_stamp = ns;
	HF.last_msc = msc;
	HF.stamp[HF.nstamp % HF_STAMPS] = ns;
	HF.nstamp++;
	if (HF.period) {
		/* the phase: the earliest of the last stamps, each brought to the last one's period */
		uint64_t best = ns, n = HF.nstamp < HF_STAMPS ? HF.nstamp : HF_STAMPS;
		for (k = 0; k < n; k++) {
			uint64_t s = HF.stamp[k];
			uint64_t m = (ns - s + HF.period / 2) / HF.period;
			uint64_t at = s + m * HF.period;
			if (at < best)
				best = at;
		}
		HF.phase = best;
	}
}

/* ---- the run loop's side (src/run/hosts.lisp) ---- */

static void hf_say(void);

static void hf_open(void)
{
	const char *t = CTIL_N(setting)("FRAME_TABLE"), *c = CTIL_N(setting)("FRAME_CRTC"),
		   *s = CTIL_N(setting)("FRAME_STATS");
	int i;
	HF.stats = s && *s && *s != '0';
	if (HF.stats)
		atexit(hf_say);
	HF.guest_ns = hostisa_rows[0].guest_ns;
	if (!HOSTISA_KIT || (t && *t == '0'))
		return;
	if (c && !strcmp(c, "real"))
		CTIL_N(frame_crtc)(1);
	else if (c && !strcmp(c, "fake"))
		CTIL_N(frame_crtc)(0);
#if HF_KQUEUE
	HF.q = kqueue();
#elif HF_EPOLL
	HF.q = epoll_create1(EPOLL_CLOEXEC);
#elif HF_IO_URING
	{
		const char *what, *why;
		int r = hf_uring_open(&what);
		if (r != 0) {
			why = r == -ENOSYS ? "no io_uring in this kernel" :
			      r == -EPERM  ? "kernel.io_uring_disabled, a seccomp filter (an Android app's) or SELinux" :
			      r == -EINVAL ? "a kernel before Linux 5.5" : "";
			fprintf(stderr, "frame: XSPE_WAIT_HOST is io_uring, and this host refuses %s (%d, %s%s%s): the frame "
				"table off, the run loop keeps pace-wait (--frame-table 0's order); a build for this host: "
				"XSPE_WAIT_HOST=epoll or poll\n", what, r, strerror(-r), *why ? ": " : "", why);
			return;
		}
	}
#endif
	HF.on = 1;
	/* the fds given before the queue was made */
	for (i = 0; HF.q >= 0 && i < HF.nfd; i++)
		hf_add(i);
}

/* 1 when the build's table drives the run loop: called once, at the run's start (after the presenter opened) */
uint32_t CTIL_N(host_frame_on)(void)
{
	static int opened;
	if (!opened) {
		opened = 1;
		hf_open();
	}
	return HF.on ? 1u : 0u;
}

/* the kit's look at what its GPU has done (src/present/i9raster.lisp); weak: most presenters have none */
#if defined(__APPLE__)
__attribute__((weak)) void CTIL_N(present_look)(void) {}
#define HF_LOOK() CTIL_N(present_look)()
#elif defined(__GNUC__) || defined(__xspe_cc__)
__attribute__((weak)) void CTIL_N(present_look)(void);
#define HF_LOOK() (CTIL_N(present_look) ? CTIL_N(present_look)() : (void)0)
#else
#define HF_LOOK() ((void)0)
#endif

static void hf_wakes(void)
{
	int i;
	for (i = 0; i < HF.nwake; i++)
		HF.wake[i]();
	HF_LOOK();
}

/* one kernel wait until DEADLINE (ns), woken early by a watched fd: the back ends' polls run at each wake */
static void hf_wait_until(uint64_t deadline)
{
	for (;;) {
		uint64_t now = hf_now(), d;
		int n;
		if (now >= deadline)
			return;
		d = deadline - now;
		/* the kernel may wake a timeout late by a share of it (FreeBSD's kern.timecounter.alloweddeviation, 5 %:
		   300 us of a 4.7 ms wait, tests/hostisa/waitlate.c): ask for 1/16 less, and wait the rest again */
		if (d > 200000ull)
			d -= d / 16;
#if HF_KQUEUE
		{
			struct kevent ev[HF_FDS];
			struct timespec ts;
			ts.tv_sec = (time_t)(d / 1000000000ull);
			ts.tv_nsec = (long)(d % 1000000000ull);
			n = HF.q >= 0 ? kevent(HF.q, NULL, 0, ev, HF_FDS, &ts) : (nanosleep(&ts, NULL), 0);
			for (int k = 0; k < n; k++)
				hf_woke((int)ev[k].ident);
		}
#elif HF_IO_URING
		/* the deadline itself, not 1/16 short: the TIMEOUT is an hrtimer with no slack (Linux's 50 us is poll's,
		   epoll's and nanosleep's), late 29 us median (tests/hostisa/waitlinux.c) */
		(void)d;
		n = hf_uring_wait(deadline);
#elif HF_EPOLL
		{
			struct epoll_event ev[HF_FDS];
			/* epoll_wait's milliseconds are too coarse for a deadline: epoll_pwait2's timespec */
			struct timespec ts;
			ts.tv_sec = (time_t)(d / 1000000000ull);
			ts.tv_nsec = (long)(d % 1000000000ull);
			n = HF.q >= 0 ? epoll_pwait2(HF.q, ev, HF_FDS, &ts, NULL) : (nanosleep(&ts, NULL), 0);
			for (int k = 0; k < n; k++)
				hf_woke(ev[k].data.fd);
		}
#elif HF_SELECT
		{
			fd_set rd;
			struct timeval tv;
			int i, top = -1;
			FD_ZERO(&rd);
			for (i = 0; i < HF.nfd; i++) {
				if (HF.fd[i] < 0)
					continue;
				FD_SET(HF.fd[i], &rd);
				if (HF.fd[i] > top)
					top = HF.fd[i];
			}
			tv.tv_sec = (time_t)(d / 1000000000ull);
			tv.tv_usec = (suseconds_t)((d % 1000000000ull) / 1000u);
			n = select(top + 1, &rd, NULL, NULL, &tv);
			for (i = 0; n > 0 && i < HF.nfd; i++)
				if (HF.fd[i] >= 0 && FD_ISSET(HF.fd[i], &rd))
					hf_woke(HF.fd[i]);
		}
#else
		{
			struct pollfd p[HF_FDS];
			struct timespec ts;
			int i;
			for (i = 0; i < HF.nfd; i++) {
				p[i].fd = HF.fd[i];
				p[i].events = POLLIN;
				p[i].revents = 0;
			}
			/* poll's milliseconds: the whole ones waited with the fds, the rest slept */
			if (d >= 1000000ull) {
				int k, places = HF.nfd;
				n = poll(p, (nfds_t)places, (int)(d / 1000000ull));
				for (k = 0; n > 0 && k < places; k++)
					if (p[k].revents)
						hf_woke(p[k].fd);
			} else {
				ts.tv_sec = 0;
				ts.tv_nsec = (long)d;
				nanosleep(&ts, NULL);
				n = 0;
			}
		}
#endif
		HF.wakes++;
		if (n < 0 && errno != EINTR)
			return;
		if (n > 0)
			hf_wakes();
	}
}

/* the vblank at or after T on the grid (0: no grid yet) */
static uint64_t hf_vblank_at(uint64_t t)
{
	uint64_t p = HF.period, k;
	if (!p || !HF.phase)
		return 0;
	if (t <= HF.phase)
		return HF.phase - ((HF.phase - t) / p) * p;
	k = (t - HF.phase + p - 1) / p;
	return HF.phase + k * p;
}

/* A guest frame ended (or the first is about to start): DUE_US is the real time (host_real_usec's clock) at which
   the virtual clock's next frame is due. Measures the frame just ended (the guest's time, fed back), sleeps to the
   next frame's start in the one deadline wait, and starts it -> the microseconds slept */
uint64_t CTIL_N(host_frame_wait)(uint64_t due_us)
{
	const struct hostisa_row *r = &hostisa_rows[HF.row];
	uint64_t now = hf_now(), t, start, lead, guest, due;
	uint64_t real_us = CTIL_N(host_real_usec)();
	if (!HF.on)
		return 0;
	fflush(stdout);
	/* the guest's frame just measured: up at once, down by 1/8 a frame */
	if (HF.start) {
		guest = now - HF.start;
		if (guest > HF.guest_ns)
			HF.guest_ns = guest;
		else
			HF.guest_ns -= (HF.guest_ns - guest) / 8;
	}
	/* what the back ends have for us now (a pending present, the window's events) */
	hf_wakes();
	due = due_us > real_us ? now + (due_us - real_us) * 1000ull : now;
	start = due;
	HF.aimed = 0;
	if (r->anchor == HA_VBLANK && HOSTISA_VBLANK) {
		uint64_t v;
		lead = HF.guest_ns + r->rest_ns;
		t = (due > now ? due : now) + lead;
		v = hf_vblank_at(t);
		if (v) {
			uint64_t last = HF.seq ? HF.f_aim[(HF.seq - 1) % HF_RING] : 0;
			/* never two frames on one vblank: the one after the last aimed */
			if (last && v <= last + HF.period / 2)
				v = last + HF.period;
			HF.aimed = v;
			start = v - lead;
		}
	}
	if (start > now) {
		hf_wait_until(start);
		HF.asleep_ns += hf_now() - now;
	}
	HF.start = hf_now();
	return (HF.start - now) / 1000u;
}

static int hf_cmp(const void *a, const void *b)
{
	uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
	return x < y ? -1 : x > y;
}

/* --frame-stats: what the frames cost, at the exit (the first 10 left out) */
static void hf_say(void)
{
	static uint64_t lat[HF_RING];
	uint64_t n = 0, i, from = HF.seq > HF_RING ? HF.seq - HF_RING : 0, sum = 0, late = 0, shown_v = 0;
	for (i = from + 10; i < HF.seq; i++) {
		uint64_t k = i % HF_RING, end = HF.f_shown[k] ? HF.f_shown[k] : HF.f_issue[k];
		if (!HF.f_start[k] || end < HF.f_start[k])
			continue;
		if (HF.f_shown[k])
			shown_v++;
		if (HF.f_aim[k] && HF.f_shown[k] && HF.f_shown[k] > HF.f_aim[k] + HF.period / 2)
			late++;
		lat[n++] = end - HF.f_start[k];
		sum += end - HF.f_start[k];
	}
	if (!n) {
		fprintf(stderr, "frame: no frames measured\n");
		return;
	}
	qsort(lat, (size_t)n, sizeof lat[0], hf_cmp);
	fprintf(stderr, "frame: %s, row %s%s, %llu frames (%llu with a vblank's stamp): latency mean %.2f p50 %.2f p99 %.2f ms; "
		"late %llu; guest %.2f ms; period %.3f ms; blocked in the API %.1f ms; asleep by plan %.1f ms; wakes %llu\n",
		HF.on ? "table" : "no table", HF.row ? "real" : "fake", HF.crtc_said ? "" : " (assumed)",
		(unsigned long long)n, (unsigned long long)shown_v, (double)sum / (double)n / 1e6, (double)lat[n / 2] / 1e6,
		(double)lat[(n * 99) / 100] / 1e6, (unsigned long long)late, (double)HF.guest_ns / 1e6,
		(double)HF.period / 1e6, (double)HF.blocked_ns / 1e6, (double)HF.asleep_ns / 1e6,
		(unsigned long long)HF.wakes);
}
