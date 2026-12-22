/* port.c - the PS3's sound (tools/ctil/resolute/lv2/audlv2.c) against a port played here: refused, not as asked for,
 * moving by hand, looked at after more than a turn, and standing still for good, which must not hold the run. Before
 * that, --audio none, or the name of a host that the build has not, leaves the port alone.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "fakeport.h"
#include "setting.h"

/* a period of VALUE -> the frames given back */
static uint64_t give(int32_t value)
{
	uint32_t i;
	CTIL_N(host_audio_begin)(0, 256);
	for (i = 0; i < 256; i++)
		CTIL_N(host_audio_store)(i, value, value);
	return CTIL_N(host_audio_commit)(0, 256, 0);
}

void CTIL_N(main)(void)
{
	uint64_t r, start;
	uint32_t i;
	CTIL_N(setting_put)("AUDIO", "--audio", "none");
	CHECK(CTIL_N(host_audio_open)(0, 48000) == 0 && inits == 0, inits);
	CTIL_N(setting_put)("AUDIO", "--audio", "alsa");
	CHECK(CTIL_N(host_audio_open)(0, 48000) == 0 && inits == 0, inits);
	CTIL_N(setting_put)("AUDIO", "--audio", "lv2_audio");
	init_answer = (int32_t)0x80310702;
	CHECK(CTIL_N(host_audio_open)(0, 48000) == 0, 1);
	init_answer = 0;
	blocks_given = 8;
	CHECK(CTIL_N(host_audio_open)(0, 48000) == 0, 1);
	CHECK(started == 0, started);
	blocks_given = 16;
	index = 14;
	CHECK(CTIL_N(host_audio_open)(0, 48000) == 1, 0);
	/* the system is at 14: the first periods go to 0, 1 ..., none given back, eight of them the ring */
	for (i = 0; i < 8; i++) {
		r = give(100 + (int32_t)i);
		CHECK(r == 0, r);
		CHECK(at(i) == 100 + (int32_t)i, at(i));
	}
	index = 0;
	r = CTIL_N(host_audio_played)();
	CHECK(r == 0, r);       /* it is playing the first */
	index = 3;
	r = CTIL_N(host_audio_played)();
	CHECK(r == 3 * 256, r);
	CHECK(at(2) == 0 && at(3) == 103, at(2)); /* what is played is cleared, what is being played is not */
	r = give(108);
	CHECK(r == 3 * 256 && at(8) == 108, at(8));
	/* 100 ms with no look: a turn and near three blocks more, which the address shows as three */
	start = lv2_usec();
	while (lv2_usec() - start < 100000)
		LV2_SC(sys_timer_usleep, 1000);
	index = 6;
	r = CTIL_N(host_audio_played)();
	CHECK(r == 9 * 256, r);
	/* late: on, two blocks further */
	r = give(200);
	CHECK(r == 9 * 256 && at(8) == 200, at(8));
	/* it stands still for good: the wait ends, and everything counts as given back */
	start = lv2_usec();
	r = CTIL_N(host_audio_wait)(10 * 256);
	CHECK(r == 10 * 256, r);
	CHECK(lv2_usec() - start < 400000, lv2_usec() - start);
	CHECK(CTIL_N(host_audio_info)(6) == 0, 1);
	r = give(300);
	CHECK(r == 11 * 256, r);
	/* closed before another program starts (lv2.c); what is given after that goes nowhere */
	close_sound();
	CHECK(ended == 3, ended);
	memory[0] = 0.5f;
	r = give(400);
	CHECK(r == 12 * 256, r);
	for (i = 0; i < 16; i++)
		CHECK(at(i) != 400, i);
	check_end("port");
}
