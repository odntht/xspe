/* fakeport.h - a port of cellAudio's played by a test (port.c, ahead.c): the functions here stand for the firmware's,
 * and the back end (tools/ctil/resolute/lv2/audlv2.c) is included after them, so the program imports none of those.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "check.h"

static float memory[16 * 512];
static uint64_t index;
static int32_t init_answer;
static uint32_t blocks_given = 16, started, inits;

static int32_t cellAudioInit(void)
{
	inits++;
	return init_answer;
}

static int32_t cellAudioPortOpen(uint32_t param, uint32_t port)
{
	const uint64_t *w = (const uint64_t *)(uintptr_t)param;
	const float *level = (const float *)(uintptr_t)(param + 24);
	CHECK(w[0] == 2 && w[1] == 16 && w[2] == 0x1000, w[1]);
	CHECK(*level == 1.0f, 0);
	*(uint32_t *)(uintptr_t)port = 5;
	return 0;
}

static int32_t cellAudioGetPortConfig(uint32_t port, uint32_t config)
{
	uint32_t *w = (uint32_t *)(uintptr_t)config;
	CHECK(port == 5, port);
	memset(w, 0, 32);
	w[0] = (uint32_t)(uintptr_t)&index;
	w[3] = 2;
	w[5] = blocks_given;
	w[7] = (uint32_t)(uintptr_t)memory;
	return 0;
}

static int32_t cellAudioPortStart(uint32_t port)
{
	CHECK(port == 5, port);
	started++;
	return 0;
}

/* the end, in the one order that is right: 1 the port stopped, 2 closed, 3 all of it */
static __attribute__((unused)) uint32_t ended;
static int32_t cellAudioPortStop(uint32_t port)
{
	CHECK(port == 5 && ended == 0, ended);
	ended = 1;
	return 0;
}
static int32_t cellAudioPortClose(uint32_t port)
{
	CHECK(port == 5 && ended == 1, ended);
	ended = 2;
	return 0;
}
static int32_t cellAudioQuit(void)
{
	CHECK(ended == 2, ended);
	ended = 3;
	return 0;
}

#include "../../tools/ctil/resolute/lv2/audlv2.c"

/* the first left sample of the port's block K, as an s16 */
static int32_t at(uint32_t k) { return (int32_t)(memory[(k % 16) * 512] * 32768.0f); }
