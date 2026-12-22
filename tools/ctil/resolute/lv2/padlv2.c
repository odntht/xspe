/* padlv2.c - the input back end of a PS3 (XSPE_INPUT_HOST=lv2_pad; docs/hid.md): its pads through the firmware's
 * cellPad, port K the abstract slot K.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * CellPadData's two digital bytes are the abstract buttons as they stand (hid.h). The sticks are bytes about 80h. The
 * press mode is asked for at each pad, for L2 and R2 as triggers; a pad without it has them as buttons, which hid.c
 * presses all the way. The PS button is the system's: no program sees it. So the way back to the program that started
 * this one is L3 and R3, held for a second at any pad (lv2.c, LV2_SECOND).
 *
 * cellPadGetData fills its structure only when something changed since the last look, so what a pad said last stands
 * until then. A pad that is gone, or that the system has taken (the XMB's menu is open), holds nothing down.
 * The structures and numbers: src/sys/ps3/lv2/pad.lisp; what the calls do: [PSL1GHT] (ppu/include/io/pad.h).
 */
#include "lv2.h"
#include "lv2core.h"
#include "lv2prx.h"
#include "../hid/hid.h"

LV2_PRX(int32_t, cellPadInit, uint32_t max_connect);
LV2_PRX(int32_t, cellPadEnd, void);
LV2_PRX(int32_t, cellPadGetInfo2, uint32_t info);
LV2_PRX(int32_t, cellPadGetData, uint32_t port, uint32_t data);
LV2_PRX(int32_t, cellPadSetPortSetting, uint32_t port, uint32_t setting);

enum { PORTS = 7, CODES = 64 };

struct pad_info {
	uint32_t max, now, system;
	uint32_t status[PORTS], setting[PORTS], capability[PORTS], type[PORTS];
};
struct pad_data {
	int32_t len;            /* of CODE that is filled, 0 for nothing new */
	uint16_t code[CODES];
};

enum {
	SYSTEM_TOOK = 1,        /* SYSTEM: the pads are the XMB's now */
	CONNECTED = 1, CHANGED = 2,     /* STATUS: a pad is there; it came or went since the last look */
	PRESS_MODE = 2,         /* CAPABILITY and SETTING */
	/* CODE's places */
	DIGITAL_1 = 2, DIGITAL_2 = 3, RIGHT_X = 4, RIGHT_Y = 5, LEFT_X = 6, LEFT_Y = 7, PRESS_L2 = 18, PRESS_R2 = 19,
	LEN_STICKS = 8, LEN_PRESS = 20,
	L3_R3 = CTIL_HID_L3 | CTIL_HID_R3, HOLD_US = 1000000
};

static struct {
	uint32_t tried, up;
	uint32_t there;         /* the ports with a pad, a bit each */
	uint32_t buttons[PORTS];
	int16_t axis[PORTS][6]; /* lx ly rx ry lt rt */
	uint64_t stamp[PORTS];
	uint64_t held[PORTS];   /* since when L3 and R3 are down, in microseconds, 0: they are not */
} P;

static void clear(uint32_t k)
{
	uint32_t i;
	P.buttons[k] = 0;
	for (i = 0; i < 6; i++)
		P.axis[k][i] = 0;
}

/* a stick's byte: 0 -32768, 80h 0, FFh 32767 */
static int16_t stick(uint32_t v)
{
	int32_t d = (int32_t)(v & 0xFF) - 128;
	return (int16_t)(d < 0 ? d * 256 : d * 32767 / 127);
}

static void say(const char *what, uint32_t k)
{
	lv2_puts("pad: ");
	lv2_puts(what);
	CTIL_N(host_write_udec)(k + 1);
	lv2_putc('\n');
}

/* a pad came to port K */
static void arrived(uint32_t k, const struct pad_info *info)
{
	clear(k);
	say("connected as player ", k);
	if (info->capability[k] & PRESS_MODE)
		LV2_PRX_CALL("L2 and R2 as triggers", cellPadSetPortSetting, k, PRESS_MODE);
}

static void read_port(uint32_t k, uint64_t now)
{
	struct pad_data d = { 0 };
	const uint16_t *c = d.code;
	if (LV2_PRX_CALL("a pad's state", cellPadGetData, k, lv2_ptr(&d)) != 0 || d.len < LEN_STICKS)
		return;
	P.buttons[k] = (c[DIGITAL_1] & 0xFFu) | (c[DIGITAL_2] & 0xFFu) << 8;
	P.axis[k][0] = stick(c[LEFT_X]);
	P.axis[k][1] = stick(c[LEFT_Y]);
	P.axis[k][2] = stick(c[RIGHT_X]);
	P.axis[k][3] = stick(c[RIGHT_Y]);
	P.axis[k][4] = d.len >= LEN_PRESS ? (int16_t)((c[PRESS_L2] & 0xFF) * 32767 / 255) : 0;
	P.axis[k][5] = d.len >= LEN_PRESS ? (int16_t)((c[PRESS_R2] & 0xFF) * 32767 / 255) : 0;
	P.stamp[k] = now;
}

/* L3 and R3 of the pad at port K, for a second: the end of a program that another one started */
static void look_back(uint32_t k)
{
	uint64_t now = lv2_usec();
	if ((P.buttons[k] & L3_R3) != L3_R3)
		P.held[k] = 0;
	else if (!P.held[k])
		P.held[k] = now;
	else if (now - P.held[k] >= HOLD_US && !lv2_stop) {
		say("L3 and R3 were held, the end of the run: player ", k);
		lv2_stop = LV2_STOP_PADS;
	}
}

/* before another program starts (lv2.c); a program that goes on after all asks for them again */
static void close_pads(void)
{
	uint32_t k;
	lv2_step("ends the pads");
	LV2_PRX_CALL("the pads' end", cellPadEnd);
	P.tried = P.up = P.there = 0;
	for (k = 0; k < PORTS; k++)
		clear(k);
}

void CTIL_N(hidb_pump)(void)
{
	struct pad_info info = { 0 };
	uint32_t k;
	uint64_t now = CTIL_N(hidb_now)();
	if (!P.tried) {
		P.tried = 1;
		P.up = LV2_PRX_CALL("the pads", cellPadInit, PORTS) == 0;
		if (P.up)
			lv2_closer(close_pads);
	}
	if (!P.up || LV2_PRX_CALL("which pads are there", cellPadGetInfo2, lv2_ptr(&info)) != 0)
		return;
	for (k = 0; k < PORTS; k++) {
		uint32_t bit = 1u << k, there = info.status[k] & CONNECTED;
		/* a pad that went and came back between two looks is another pad */
		if ((P.there & bit) && (!there || (info.status[k] & CHANGED))) {
			P.there &= ~bit;
			clear(k);
			say("gone: player ", k);
		}
		if (there && !(P.there & bit)) {
			P.there |= bit;
			arrived(k, &info);
		}
		if (info.system & SYSTEM_TOOK)
			clear(k);
		else if (there)
			read_port(k, now);
		if (lv2_second)
			look_back(k);
	}
}

int CTIL_N(hidb_pad)(uint32_t slot, uint32_t *buttons, int16_t axis[6])
{
	uint32_t i, k = slot < PORTS ? slot : 0;
	int there = slot < PORTS && (P.there >> slot & 1);
	*buttons = there ? P.buttons[k] : 0;
	for (i = 0; i < 6; i++)
		axis[i] = there ? P.axis[k][i] : 0;
	return there ? 0 : -1;
}

uint64_t CTIL_N(hidb_now)(void) { return CTIL_N(hid_clock_ns)(); }

uint64_t CTIL_N(hidb_stamp)(uint32_t slot) { return slot < PORTS ? P.stamp[slot] : 0; }

/* no keyboard, no touch panel */
const unsigned char *CTIL_N(hidb_keys)(void) { return 0; }

int CTIL_N(hidb_key_event)(uint32_t *event)
{
	(void)event;
	return -1;
}

int CTIL_N(hidb_pointer)(uint32_t panel, uint32_t *x, uint32_t *y)
{
	(void)panel, (void)x, (void)y;
	return -1;
}
