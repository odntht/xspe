/* pads.c - the PS3's pads (tools/ctil/resolute/lv2/padlv2.c) against a console's side played here: a pad that is not
 * there, one that comes, is pressed, says nothing new, is taken by the XMB, goes and comes back, or is changed for
 * another between two looks. The back end is included after the functions here that stand for cellPad's, so it calls
 * these, and the program imports none of the firmware's.
 * SPDX-License-Identifier: GPL-3.0-or-later */
#include "check.h"
#include "../../tools/ctil/resolute/hid/hid.h"

/* what the console has now, at port PORT */
static uint32_t status, system_info, capability = 0x1F, port = 0;
static uint16_t code[64];
static int32_t len, got_setting = -1, inits, ends;

static int32_t cellPadInit(uint32_t max)
{
	inits++;
	return max == 7 ? 0 : (int32_t)0x80121102;
}

static int32_t cellPadEnd(void)
{
	ends++;
	return 0;
}

static int32_t cellPadGetInfo2(uint32_t info)
{
	uint32_t *w = (uint32_t *)(uintptr_t)info;
	memset(w, 0, 31 * 4);
	w[0] = 7;
	w[1] = status & 1;
	w[2] = system_info;
	w[3 + port] = status;
	w[17 + port] = capability;
	status &= ~2u;
	return 0;
}

static int32_t cellPadGetData(uint32_t k, uint32_t data)
{
	*(int32_t *)(uintptr_t)data = len;
	if (len)
		memcpy((uint8_t *)(uintptr_t)data + 4, code, sizeof code);
	len = 0;
	return k == port && (status & 1) ? 0 : (int32_t)0x80121107;
}

static int32_t cellPadSetPortSetting(uint32_t k, uint32_t setting)
{
	got_setting = (int32_t)(k << 8 | setting);
	return 0;
}

#include "../../tools/ctil/resolute/lv2/padlv2.c"

#ifdef CTIL_HAVE_HOST_VAR_STOP_SIGNAL
int32_t CTIL_N(stop_in_lisp)(void); /* padshost.lisp */
#endif

static void say_pad(int32_t n, uint32_t digital, uint32_t rx, uint32_t ry, uint32_t lx, uint32_t ly)
{
	len = n;
	code[2] = digital & 0xFF;
	code[3] = (uint16_t)(digital >> 8);
	code[4] = (uint16_t)rx;
	code[5] = (uint16_t)ry;
	code[6] = (uint16_t)lx;
	code[7] = (uint16_t)ly;
}

#define AXIS(k, a) CTIL_N(host_hid_axis)(k, a)
#define THERE (1ull << 32)

void CTIL_N(main)(void)
{
	uint64_t s = CTIL_N(host_hid_sample)(0);
	CHECK(s == 0, s);
	CHECK(inits == 1, inits);
	/* it comes, with nothing to say yet */
	status = 1 | 2;
	s = CTIL_N(host_hid_sample)(0);
	CHECK(s == THERE, s);
	CHECK(got_setting == 2, got_setting);
	/* cross and left, the left stick to its left end and the right one to its lower end */
	say_pad(8, CTIL_HID_SOUTH | CTIL_HID_LEFT, 0x80, 0xFF, 0, 0x80);
	s = CTIL_N(host_hid_sample)(0);
	CHECK(s == (THERE | CTIL_HID_SOUTH | CTIL_HID_LEFT), s);
	CHECK(AXIS(0, 0) == -32768, AXIS(0, 0));
	CHECK(AXIS(0, 1) == 0, AXIS(0, 1));
	CHECK(AXIS(0, 2) == 0, AXIS(0, 2));
	CHECK(AXIS(0, 3) == 32767, AXIS(0, 3));
	/* nothing new: it stands */
	s = CTIL_N(host_hid_sample)(0);
	CHECK(s == (THERE | CTIL_HID_SOUTH | CTIL_HID_LEFT), s);
	CHECK(AXIS(0, 0) == -32768, AXIS(0, 0));
	/* L2 half way, R2 not at all */
	code[18] = 0x80;
	code[19] = 0;
	say_pad(24, 0, 0x80, 0x80, 0x80, 0x80);
	s = CTIL_N(host_hid_sample)(0);
	CHECK(s == THERE, s);
	CHECK(AXIS(0, 4) == 0x80 * 32767 / 255, AXIS(0, 4));
	CHECK(AXIS(0, 5) == 0, AXIS(0, 5));
	/* held, and the XMB opens over it: let go; the pad is still there */
	say_pad(8, CTIL_HID_START, 0x80, 0x80, 0xFF, 0x80);
	s = CTIL_N(host_hid_sample)(0);
	CHECK(s == (THERE | CTIL_HID_START), s);
	system_info = 1;
	s = CTIL_N(host_hid_sample)(0);
	CHECK(s == THERE, s);
	CHECK(AXIS(0, 0) == 0, AXIS(0, 0));
	system_info = 0;
	s = CTIL_N(host_hid_sample)(0);
	CHECK(s == THERE, s);
	/* held, and it goes: nothing is left down; it comes back with nothing pressed */
	say_pad(8, CTIL_HID_EAST, 0x80, 0x80, 0x80, 0);
	s = CTIL_N(host_hid_sample)(0);
	CHECK(s == (THERE | CTIL_HID_EAST), s);
	status = 2;
	s = CTIL_N(host_hid_sample)(0);
	CHECK(s == 0, s);
	CHECK(AXIS(0, 1) == 0, AXIS(0, 1));
	got_setting = -1;
	status = 1 | 2;
	s = CTIL_N(host_hid_sample)(0);
	CHECK(s == THERE, s);
	CHECK(got_setting == 2, got_setting);
	/* held, and another pad in its place between two looks */
	say_pad(8, CTIL_HID_NORTH, 0x80, 0x80, 0x80, 0x80);
	s = CTIL_N(host_hid_sample)(0);
	CHECK(s == (THERE | CTIL_HID_NORTH), s);
	status = 1 | 2;
	s = CTIL_N(host_hid_sample)(0);
	CHECK(s == THERE, s);
	/* a pad without the press mode, as player 3: not asked for it, L2 a button pressed all the way */
	status = 0;
	(void)CTIL_N(host_hid_sample)(0);
	port = 2;
	capability = 1;
	got_setting = -1;
	status = 1 | 2;
	say_pad(8, CTIL_HID_L2, 0x80, 0x80, 0x80, 0x80);
	s = CTIL_N(host_hid_sample)(2);
	CHECK(s == (THERE | CTIL_HID_L2), s);
	CHECK(AXIS(2, 4) == 32767, AXIS(2, 4));
	CHECK(got_setting == -1, got_setting);
	s = CTIL_N(host_hid_sample)(0);
	CHECK(s == 0, s);
	s = CTIL_N(host_hid_sample)(7);
	CHECK(s == 0, s);
	CHECK(inits == 1, inits);
	/* L3 and R3 held for a second: in a program that no menu started, nothing; in one that a menu did, the end of the
	 * run, and not before the second is over, nor when one of them was let go in between */
	say_pad(8, CTIL_HID_L3 | CTIL_HID_R3, 0x80, 0x80, 0x80, 0x80);
	(void)CTIL_N(host_hid_sample)(2);
	CTIL_N(host_sleep_usec)(1100000);
	(void)CTIL_N(host_hid_sample)(2);
	CHECK(lv2_stop == 0, lv2_stop);
	lv2_second = 1;
	(void)CTIL_N(host_hid_sample)(2);
	CTIL_N(host_sleep_usec)(600000);
	say_pad(8, CTIL_HID_L3, 0x80, 0x80, 0x80, 0x80);
	(void)CTIL_N(host_hid_sample)(2);
	say_pad(8, CTIL_HID_L3 | CTIL_HID_R3, 0x80, 0x80, 0x80, 0x80);
	(void)CTIL_N(host_hid_sample)(2);
	CTIL_N(host_sleep_usec)(600000);
	(void)CTIL_N(host_hid_sample)(2);
	CHECK(lv2_stop == 0, lv2_stop);
	CTIL_N(host_sleep_usec)(600000);
	(void)CTIL_N(host_hid_sample)(2);
	CHECK(lv2_stop == LV2_STOP_PADS, lv2_stop);
	CHECK(CTIL_N(host_stop_requested)() == LV2_STOP_PADS, lv2_stop);
#ifdef CTIL_HAVE_HOST_VAR_STOP_SIGNAL
	CHECK(CTIL_N(stop_in_lisp)() == LV2_STOP_PADS, CTIL_N(stop_in_lisp)());
#endif
	/* closed for another program, and that one did not start: nothing is held, and the next look asks for them again */
	close_pads();
	CHECK(ends == 1, ends);
	s = CTIL_N(host_hid_sample)(2);
	CHECK(inits == 2, inits);
	CHECK(s == 0 || s == THERE, s);
	check_end("pads");
}
