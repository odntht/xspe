/* audlv2.c - the sound of a PS3 (XSPE_AUDIO_HOST=lv2_audio; docs/audio.md, "Hosts"): a stereo port of the firmware's
 * cellAudio, which the system plays at 48 kHz.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * A port is a circle of blocks of 256 frames of floats in the program's memory. The system plays one after another
 * and says at an address which one it is at. A period of the mixer's ring is a block, so each frame goes where the
 * system plays it from (audlv2.h), with no copy. The port paces the machine: the mixer waits for room in its ring,
 * asleep a millisecond at a time.
 *
 * Positions here count blocks since the port was opened: AT is the system's, NEXT the mixer's. The address gives AT
 * only within the circle, so after a long time with no look the turns come from the clock. When the system has
 * reached NEXT, the machine was late: the mixer goes on AHEAD blocks further, and what the system plays meanwhile is
 * silence, for each block is cleared once it is played. The circle is longer than the ring and AHEAD together, so the
 * mixer never comes round to the block that is being played.
 *
 * The structures and numbers: src/sys/ps3/lv2/audio.lisp; what the calls do: [PSL1GHT] (ppu/include/audio/audio.h).
 */
#include <string.h>

#include "lv2.h"
#include "lv2core.h"
#include "lv2prx.h"
#include "setting.h"

LV2_PRX(int32_t, cellAudioInit, void);
LV2_PRX(int32_t, cellAudioPortOpen, uint32_t param, uint32_t port);
LV2_PRX(int32_t, cellAudioGetPortConfig, uint32_t port, uint32_t config);
LV2_PRX(int32_t, cellAudioPortStart, uint32_t port);
LV2_PRX(int32_t, cellAudioPortStop, uint32_t port);
LV2_PRX(int32_t, cellAudioPortClose, uint32_t port);
LV2_PRX(int32_t, cellAudioQuit, void);

struct port_param {
	uint64_t channels, blocks, attribute;
	float level;
};
struct port_config {
	uint32_t index, status;
	uint64_t channels, blocks;
	uint32_t bytes, data;
};

enum {
	RATE = 48000, FRAMES = 256,
	BLOCKS = 16,            /* the circle (cellAudio takes 8, 16 or 32) */
	RING = 8,               /* the most the mixer runs ahead: 43 ms */
	AHEAD = 2,
	INITIAL_LEVEL = 0x1000,
	SLEEP_US = 1000, STALL_US = 200000
};

static struct {
	int up, stalled;
	uint32_t port;
	const volatile uint64_t *index; /* the block the system is at, 0 to BLOCKS - 1 */
	float *data;
	uint64_t at, next;
	uint64_t first;                 /* the mixer's first block since it was late last */
	uint64_t cleared;               /* the blocks before it are cleared */
	uint64_t committed;             /* blocks given to the system */
	uint64_t looked, moved;         /* the clock at the last look, and when AT was last seen to move: microseconds */
	uint32_t late;                  /* how often the mixer was */
} A;

static float own[2 * FRAMES];
float *CTIL_N(lv2_block) = own;

static float *block(uint64_t k) { return A.data + (k % BLOCKS) * (2 * FRAMES); }

static void clear(float *p)
{
	uint32_t i;
	for (i = 0; i < 2 * FRAMES; i++)
		p[i] = 0;
}

/* where the system is now */
static void look(void)
{
	uint64_t now = lv2_usec(), blocks = (now - A.looked) * RATE / (FRAMES * 1000000ull);
	uint64_t step = (*A.index - A.at) % BLOCKS;
	/* the turns since the last look, which the address does not show */
	if (blocks > step + BLOCKS / 2)
		step += (blocks - step + BLOCKS / 2) / BLOCKS * BLOCKS;
	A.looked = now;
	if (step == 0)
		return;
	A.at += step;
	A.moved = now;
	if (A.cleared + BLOCKS < A.at)
		A.cleared = A.at - BLOCKS;
	for (; A.cleared < A.at; A.cleared++)
		if (A.cleared + BLOCKS >= A.next)       /* else the mixer has filled that place again */
			clear(block(A.cleared));
}

/* the blocks given that the system has not played to their end */
static uint64_t held(void)
{
	uint64_t from = A.at > A.first ? A.at : A.first;
	return A.next > from ? A.next - from : 0;
}

uint32_t CTIL_N(host_audio_info)(uint32_t what)
{
	switch (what) {
	case 0: return RATE;
	case 1: return FRAMES * RING;
	case 2: return FRAMES;
	case 3: return 2;
	case 4: return 255;             /* no rule asked: the machine's own */
#ifndef CTIL_AUDIO_PACE_FREE
	case 6: return A.up && !A.stalled;
#endif
	default: return 0;
	}
}

/* --audio: none, or this build's host by its name; no option is the host */
static int wanted(void)
{
	const char *host = CTIL_N(setting)("AUDIO");
	if (CTIL_N(setting)("AUDIO_OUT"))
		lv2_puts("audio: --audio-out is not on the LV2 host: no file is written\n");
	if (!host || !strcmp(host, "lv2_audio"))
		return 1;
	if (strcmp(host, "none")) {
		lv2_puts("audio: --audio ");
		lv2_puts(host);
		lv2_puts(": this build has none and lv2_audio: no sound\n");
	}
	return 0;
}

/* before another program starts (lv2.c) */
static void close_sound(void)
{
	if (A.up) {
		lv2_step("stops the sound's port");
		LV2_PRX_CALL("the port's stop", cellAudioPortStop, A.port);
		lv2_step("closes the sound's port");
		LV2_PRX_CALL("the port's end", cellAudioPortClose, A.port);
	}
	A.up = 0;
	lv2_step("ends the sound");
	LV2_PRX_CALL("the sound's end", cellAudioQuit);
}

uint32_t CTIL_N(host_audio_open)(uint32_t ea, uint32_t rate)
{
	struct port_param p = { 2, BLOCKS, INITIAL_LEVEL, 1.0f };
	struct port_config c = { 0 };
	uint32_t port = 0;
	(void)ea, (void)rate;
	if (A.up)
		return 1;
	if (!wanted())
		return 0;
	if (LV2_PRX_CALL("the sound", cellAudioInit) != 0)
		return 0;
	lv2_closer(close_sound);
	if (LV2_PRX_CALL("a stereo port", cellAudioPortOpen, lv2_ptr(&p), lv2_ptr(&port)) != 0 ||
	    LV2_PRX_CALL("the port's memory", cellAudioGetPortConfig, port, lv2_ptr(&c)) != 0)
		return 0;
	if (c.channels != 2 || c.blocks != BLOCKS || !c.data || !c.index) {
		lv2_puts("audio: a port of 2 channels and 16 blocks was asked for, and it has ");
		CTIL_N(host_write_udec)(c.channels);
		lv2_puts(" and ");
		CTIL_N(host_write_udec)(c.blocks);
		lv2_puts(": no sound\n");
		return 0;
	}
	A.data = (float *)(uintptr_t)c.data;
	A.index = (const volatile uint64_t *)(uintptr_t)c.index;
	if (LV2_PRX_CALL("the port's start", cellAudioPortStart, port) != 0)
		return 0;
	A.at = A.cleared = *A.index % BLOCKS;
	A.next = A.first = A.at + AHEAD;
	A.looked = A.moved = lv2_usec();
	A.port = port;
	A.up = 1;
	lv2_puts("audio: a stereo port at 48000 Hz\n");
	return 1;
}

uint64_t CTIL_N(host_audio_played)(void)
{
	if (!A.up || A.stalled)
		return A.committed * FRAMES;
	look();
	return (A.committed - held()) * FRAMES;
}

uint64_t CTIL_N(host_audio_wait)(uint64_t frames)
{
	uint64_t given = CTIL_N(host_audio_played)();
	while (given < frames && !A.stalled) {
		if (A.looked - A.moved > STALL_US) {
			A.stalled = 1;
			lv2_puts("audio: the port has not moved for 200 ms: the run goes on without it\n");
		}
		LV2_SC(sys_timer_usleep, SLEEP_US);
		given = CTIL_N(host_audio_played)();
	}
	return given;
}

void CTIL_N(host_audio_begin)(uint32_t at, uint32_t frames)
{
	(void)at, (void)frames;
	CTIL_N(lv2_block) = own;
	if (!A.up || A.stalled)
		return;
	look();
	if (A.next <= A.at) {
		/* late; not before the first block, when there was nothing to play yet */
		if (A.committed && A.late++ == 0)
			lv2_puts("audio: the machine was late, a silence in the sound (said once)\n");
		A.next = A.first = A.at + AHEAD;
	}
	CTIL_N(lv2_block) = block(A.next);
}

uint64_t CTIL_N(host_audio_commit)(uint32_t ea, uint32_t frames, uint64_t end)
{
	(void)ea, (void)frames, (void)end;
	A.committed++;
	if (CTIL_N(lv2_block) != own) {
		/* the samples are in memory before the block counts */
		__asm__ __volatile__("sync" : : : "memory");
		A.next++;
	}
	return CTIL_N(host_audio_played)();
}

/* ---- the machines that give their sound in blocks (src/lib/hosts.lisp, host-audio-block): 256 frames at 48 kHz, of
 * floats, which is a block of the port's; one or more ports' are mixed until their period ends ---- */

static float mix[2 * FRAMES];
static int blocks_open; /* 1 once the port was asked for, by the first block */
#ifdef CTIL_AUDIO_PACE_FREE
static uint32_t dropped; /* periods that found the ring full */
#endif

static float sample(uint32_t ea)
{
	uint32_t u = CTIL_N(host_mem_read32)(ea);
	float f;
	memcpy(&f, &u, sizeof f);
	return f;
}

void CTIL_N(host_audio_block)(uint32_t port, uint32_t ea, uint32_t channels, uint32_t level)
{
	float scale;
	uint32_t i;
	(void)port;
	if (!blocks_open) {
		blocks_open = 1;
		CTIL_N(host_audio_open)(0, RATE);
	}
	if (!A.up || A.stalled)
		return;
	memcpy(&scale, &level, sizeof scale);
	for (i = 0; i < FRAMES; i++) {
		uint32_t s = ea + i * channels * 4;
		float l = sample(s), r = channels > 1 ? sample(s + 4) : l;
		if (channels >= 6) {
			/* L R C LFE Ls Rs (Lb Rb): the centre and the surrounds folded in, as unix.c folds them */
			float c = sample(s + 8) * 0.7071f;
			l += c + sample(s + 16) * 0.7071f;
			r += c + sample(s + 20) * 0.7071f;
			if (channels >= 8) {
				l += sample(s + 24) * 0.7071f;
				r += sample(s + 28) * 0.7071f;
			}
		}
		mix[2 * i] += l * scale;
		mix[2 * i + 1] += r * scale;
	}
}

/* the period's mix into the port's next block, once the ring has room for it: the port paces the run here too. A build
 * with no wait drops the period that finds the ring full, as the ring's own mixer does (src/lib/audout.lisp) */
void CTIL_N(host_audio_period)(uint64_t counter)
{
	uint32_t i;
	(void)counter;
	if (!A.up || A.stalled)
		return;
#ifdef CTIL_AUDIO_PACE_FREE
	look();
	if (held() >= RING) {
		if (dropped++ == 0)
			lv2_puts("audio: the ring was full (the machine ran ahead of the port), a period dropped (said once)\n");
		memset(mix, 0, sizeof mix);
		return;
	}
#else
	if (A.committed >= RING)
		CTIL_N(host_audio_wait)((A.committed - RING + 1) * FRAMES);
#endif
	CTIL_N(host_audio_begin)(0, FRAMES);
	for (i = 0; i < 2 * FRAMES; i++) {
		float x = mix[i];
		CTIL_N(lv2_block)[i] = x > 1.0f ? 1.0f : x < -1.0f ? -1.0f : x;
		mix[i] = 0;
	}
	CTIL_N(host_audio_commit)(0, FRAMES, 0);
}

/* no sound chip */
uint32_t CTIL_N(host_synth_open)(uint32_t chip)
{
	(void)chip;
	return 0;
}
void CTIL_N(host_synth_write)(uint32_t reg, uint32_t val, uint64_t frame) { (void)reg, (void)val, (void)frame; }
uint32_t CTIL_N(host_synth_pending)(void) { return 0; }
