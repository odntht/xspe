/* hid.c - the abstract HID state (hid.h; src/lib/hid.lisp, docs/hid.md): the sample, the none back end, the pad
 * script's layer, and src/lib/hosts.lisp's pad interfaces on the state.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Included by the platform resolute's C file (unix.c, win32.c, dos.c), after its header, so that every build
 * of a platform has it. The platform defines hid_clock_ns (its monotonic clock, nanoseconds; hid.h), and
 * CTIL_HID_SCRIPT when it reads files (the pad script, the tests' hand, the route: stdio). Their settings
 * (--pad-script, --pad-live, --pad-route, --control-log) come from the platform's store (setting.h).
 *
 * The latency path (docs/hid.md, "Latency"): the host's device -> its driver -> the back end's pump, called
 * by host_hid_sample at the guest's own sample point -> the back end's arrays (SDL's gamepad state, its
 * keyboard array) read in place into this state -> the guest's report, made by the build's transform. Nothing
 * is queued between the host and the guest but the key events, which a guest keyboard's FIFO takes in order.
 */

#include "../common/setting.h"

struct ctil_hid_state CTIL_N(hid);
struct ctil_hid_latency CTIL_N(hid_latency);

#ifndef CTIL_INPUT_EXTERN
/* ---- the none back end (XSPE_INPUT_HOST=none, and a test's binary that names no back end): no device; slot 0
   is a pad with nothing pressed. Every other back end is a file of its own, and the build defines
   CTIL_INPUT_EXTERN with it (cmake/kit.cmake) ---- */
void CTIL_N(hidb_pump)(void)
{
}

int CTIL_N(hidb_pad)(uint32_t slot, uint32_t *buttons, int16_t axis[6])
{
	int i;
	*buttons = 0;
	for (i = 0; i < 6; i++)
		axis[i] = 0;
	return slot == 0 ? 0 : -1;
}

const unsigned char *CTIL_N(hidb_keys)(void)
{
	return NULL;
}

int CTIL_N(hidb_key_event)(uint32_t *event)
{
	(void)event;
	return -1;
}

int CTIL_N(hidb_pointer)(uint32_t panel, uint32_t *x, uint32_t *y)
{
	(void)panel;
	(void)x;
	(void)y;
	return -1;
}

uint64_t CTIL_N(hidb_now)(void)
{
	return CTIL_N(hid_clock_ns)();
}

uint64_t CTIL_N(hidb_stamp)(uint32_t slot)
{
	(void)slot;
	return 0;
}
#endif

#ifndef CTIL_HID_KBD_RAW
/* ---- the raw keyboard stream (src/lib/hidpath.lisp HOST-KBD-BYTE): only the dos back end has one (its :stream row);
   elsewhere none waits, and the tests' injection is the pad script's ---- */
uint32_t CTIL_N(host_kbd_byte)(void)
{
	return 0x100;
}

void CTIL_N(host_kbd_feed)(uint32_t b)
{
	(void)b;
}
#endif

/* ---- the back end as the rest of this file asks it. With the host's devices off (host_hid_devices 0:
   --input-dev none) it is not asked: what the none back end gives, slot 0 a pad at rest, comes back ---- */
void CTIL_N(host_hid_devices)(uint32_t on)
{
	CTIL_N(hid).devices_off = on == 0;
}

static int dev_pad(uint32_t slot, uint32_t *buttons, int16_t axis[6])
{
	int i;
	if (!CTIL_N(hid).devices_off) {
		CTIL_N(hidb_pump)();
		return CTIL_N(hidb_pad)(slot, buttons, axis);
	}
	*buttons = 0;
	for (i = 0; i < 6; i++)
		axis[i] = 0;
	return slot == 0 ? 0 : -1;
}

static int dev_key_event(uint32_t *event)
{
	return CTIL_N(hid).devices_off ? -1 : CTIL_N(hidb_key_event)(event);
}

static int dev_pointer(uint32_t panel, uint32_t *x, uint32_t *y)
{
	if (CTIL_N(hid).devices_off)
		return -1;
	CTIL_N(hidb_pump)();
	return CTIL_N(hidb_pointer)(panel, x, y);
}

/* a stick's byte, centred at 0x80 (host_pad_axes', the script's), as the state's s16: the byte is its high byte
   less 0x80, so that the byte comes back exactly */
static int16_t hid_s16_of_byte(uint32_t b)
{
	return (int16_t)((int32_t)(b & 0xFF) * 256 - 32768);
}

static uint32_t hid_byte_of_s16(int32_t v)
{
	return (uint32_t)(v + 32768) >> 8 & 0xFF;
}

/* lx ly rx ry as host_pad_axes' bytes: right x, right y, left x, left y from the top */
static uint32_t hid_axes_bytes(const int16_t ax[6])
{
	return hid_byte_of_s16(ax[2]) << 24 | hid_byte_of_s16(ax[3]) << 16 | hid_byte_of_s16(ax[0]) << 8 |
	       hid_byte_of_s16(ax[1]);
}

#ifdef CTIL_HID_SCRIPT
/* ---- a pad script, the control mode, the tests' hand: the script's layer over slot 0 ---- */

/* CellPadData's digital bytes: digital1 in bits 0-7, digital2 in bits 8-15
   (the sdl3 resolute's mapping) */
static const struct {
	const char *name;
	uint32_t bit;
} pad_names[] = {
	{"select", 0x01}, {"l3", 0x02}, {"r3", 0x04}, {"start", 0x08}, {"up", 0x10}, {"right", 0x20},
	{"down", 0x40}, {"left", 0x80}, {"l2", 0x100}, {"r2", 0x200}, {"l1", 0x400}, {"r1", 0x800},
	{"triangle", 0x1000}, {"circle", 0x2000}, {"cross", 0x4000}, {"square", 0x8000},
};

static int pad_scripted;                /* a script or the control mode drives pad 0 */
static uint32_t pad_digital, pad_axes = 0x80808080u;
static FILE *pad_script, *pad_log;
static char pad_line[512];
static int pad_pending;                 /* pad_line holds the next script line */
static uint64_t pad_line_frame;
static uint64_t pad_touch[2];           /* the touch panels: host_pointer's value, 0 when not touched */

static uint32_t pad_axis(const char *v)
{
	double x = atof(v);
	long b = (long)(128.0 + x * 127.5);
	return (uint32_t)(b < 0 ? 0 : b > 255 ? 255 : b);
}

/* a place 0..1 across the machine's picture (not the window: --screens moves nothing) as host_pointer's 0..65535 */
static uint64_t pad_place(const char *v)
{
	double x = atof(v);
	long b = (long)(x * 65535.0 + 0.5);
	return (uint64_t)(b < 0 ? 0 : b > 65535 ? 65535 : b);
}

/* -- the keyboard's keys (host_key_event) --
   Key events, oldest first: a key's USB HID usage (page 7) in bits 0-15, bit 16 a press, the modifiers held after
   it in bits 24-31 (the HID boot report's byte 0). The scripts' and the control mode's key commands queue them
   here; the back end's keyboard queues its own (hidb_key_event). Names are the usages' as SDL names its scancodes,
   lower case. */
static const struct {
	const char *name;
	uint16_t usage;
} key_names[] = {
	{"enter", 0x28}, {"return", 0x28}, {"esc", 0x29}, {"escape", 0x29}, {"backspace", 0x2A}, {"tab", 0x2B},
	{"space", 0x2C}, {"minus", 0x2D}, {"equals", 0x2E}, {"leftbracket", 0x2F}, {"rightbracket", 0x30},
	{"backslash", 0x31}, {"semicolon", 0x33}, {"apostrophe", 0x34}, {"grave", 0x35}, {"comma", 0x36},
	{"period", 0x37}, {"slash", 0x38}, {"capslock", 0x39}, {"f1", 0x3A}, {"f2", 0x3B}, {"f3", 0x3C},
	{"f4", 0x3D}, {"f5", 0x3E}, {"f6", 0x3F}, {"f7", 0x40}, {"f8", 0x41}, {"f9", 0x42}, {"f10", 0x43},
	{"f11", 0x44}, {"f12", 0x45}, {"printscreen", 0x46}, {"scrolllock", 0x47}, {"pause", 0x48},
	{"insert", 0x49}, {"home", 0x4A}, {"pageup", 0x4B}, {"delete", 0x4C}, {"end", 0x4D}, {"pagedown", 0x4E},
	{"right", 0x4F}, {"left", 0x50}, {"down", 0x51}, {"up", 0x52}, {"numlock", 0x53}, {"kp_divide", 0x54},
	{"kp_multiply", 0x55}, {"kp_minus", 0x56}, {"kp_plus", 0x57}, {"kp_enter", 0x58}, {"kp_1", 0x59},
	{"kp_2", 0x5A}, {"kp_3", 0x5B}, {"kp_4", 0x5C}, {"kp_5", 0x5D}, {"kp_6", 0x5E}, {"kp_7", 0x5F},
	{"kp_8", 0x60}, {"kp_9", 0x61}, {"kp_0", 0x62}, {"kp_period", 0x63}, {"nonusbackslash", 0x64},
	{"application", 0x65}, {"menu", 0x65}, {"lctrl", 0xE0}, {"lshift", 0xE1}, {"lalt", 0xE2}, {"lgui", 0xE3},
	{"rctrl", 0xE4}, {"rshift", 0xE5}, {"ralt", 0xE6}, {"rgui", 0xE7},
};

static uint32_t key_queue[1024];
static uint32_t key_at, key_n;
static uint32_t key_mods;               /* the script's modifiers held: the boot report's byte */

static void key_put(uint32_t usage, int down)
{
	CTIL_N(hid).script_keys[usage & (CTIL_HID_KEYS - 1)] = (unsigned char)(down ? 1 : 0);
	if (usage >= 0xE0 && usage <= 0xE7)
		key_mods = down ? key_mods | 1u << (usage - 0xE0) : key_mods & ~(1u << (usage - 0xE0));
	if (key_n == sizeof key_queue / sizeof key_queue[0]) {
		static int said;
		if (!said++)
			fprintf(stderr, "keys: more than %u key events wait for the machine: the newest are dropped\n",
				(unsigned)(sizeof key_queue / sizeof key_queue[0]));
		return;
	}
	key_queue[(key_at + key_n++) % (sizeof key_queue / sizeof key_queue[0])] =
		usage | (down ? 1u << 16 : 0) | key_mods << 24;
}

/* a key's name -> its usage: a letter or digit itself, else key_names; 0 for none */
static uint32_t key_usage(const char *name)
{
	size_t i;
	if (name[0] && !name[1]) {
		uint8_t a = ctil_host_to_guest_byte((uint8_t)name[0]);
		if (a >= 0x61u && a <= 0x7Au)
			return 0x04 + (uint32_t)(a - 0x61u);
		if (a >= 0x31u && a <= 0x39u)
			return 0x1E + (uint32_t)(a - 0x31u);
		if (a == 0x30u)
			return 0x27;
	}
	for (i = 0; i < sizeof key_names / sizeof key_names[0]; i++)
		if (!strcmp(name, key_names[i].name))
			return key_names[i].usage;
	return 0;
}

/* a character typed on a US keyboard -> its usage, bit 8 set when it takes Shift; 0 for none */
static uint32_t key_of_char(char ch)
{
	static const char plain[] = "-=[]\\;'`,./", shifted[] = "_+{}|:\"~<>?", digits_shifted[] = ")!@#$%^&*(";
	static const uint8_t usage[] = {0x2D, 0x2E, 0x2F, 0x30, 0x31, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38};
	const char *p;
	uint8_t a = ctil_host_to_guest_byte((uint8_t)ch);
	if (a >= 0x61u && a <= 0x7Au)
		return 0x04 + (uint32_t)(a - 0x61u);
	if (a >= 0x41u && a <= 0x5Au)
		return 0x104 + (uint32_t)(a - 0x41u);
	if (a >= 0x31u && a <= 0x39u)
		return 0x1E + (uint32_t)(a - 0x31u);
	if (a == 0x30u)
		return 0x27;
	if (ch == ' ')
		return 0x2C;
	if (ch == '\t')
		return 0x2B;
	if (ch && (p = strchr(plain, ch)))
		return usage[p - plain];
	if (ch && (p = strchr(shifted, ch)))
		return 0x100 | usage[p - shifted];
	if (ch && (p = strchr(digits_shifted, ch)))
		return 0x100 | (p == digits_shifted ? 0x27u : 0x1Eu + (uint32_t)(p - digits_shifted) - 1);
	return 0;
}

/* a key command: key NAME (pressed and released), keydown NAME, keyup NAME, type TEXT (each character pressed and
   released, with Shift where a US keyboard takes it; the rest of the line, '#' ending it as a comment) -> 0, or -1
   when it is not one, or names no key */
static int key_command(const char *line)
{
	char verb[16], a[32];
	uint32_t u;
	int n = sscanf(line, "%15s %31s", verb, a);
	if (n >= 1 && !strcmp(verb, "type")) {
		const char *t = line + strspn(line, " \t") + 4;
		if (*t == ' ' || *t == '\t')
			t++;
		for (; *t; t++) {
			u = key_of_char(*t);
			if (!u)
				return -1;
			if (u & 0x100)
				key_put(0xE1, 1);
			key_put(u & 0xFF, 1);
			key_put(u & 0xFF, 0);
			if (u & 0x100)
				key_put(0xE1, 0);
		}
		return 0;
	}
	if (n != 2 || !(u = key_usage(a)))
		return -1;
	if (!strcmp(verb, "key")) {
		key_put(u, 1);
		key_put(u, 0);
		return 0;
	}
	if (!strcmp(verb, "keydown") || !strcmp(verb, "keyup")) {
		key_put(u, verb[3] == 'd');
		return 0;
	}
	return -1;
}

uint32_t CTIL_N(host_key_event)(void)
{
	uint32_t e;
	if (key_n) {
		e = key_queue[key_at];
		key_at = (key_at + 1) % (sizeof key_queue / sizeof key_queue[0]);
		key_n--;
		return e;
	}
	if (dev_key_event(&e) == 0)
		return e;
	return 0;
}

/* one pad command onto a pad's state: press NAME, release NAME, stick L|R X Y
   (-1..1, y down positive), touch front|rear X Y (0..1 from the top left),
   untouch front|rear, neutral -> 0, or -1 when it is not a pad command */
static int pad_command_on(const char *line, uint32_t *digital, uint32_t *axes, uint64_t touch[2])
{
	char verb[32], a[32], b[32], c[32];
	size_t i;
	int n = sscanf(line, "%31s %31s %31s %31s", verb, a, b, c);
	if (key_command(line) == 0)
		return 0;
	if (n >= 2 && (!strcmp(verb, "press") || !strcmp(verb, "release"))) {
		for (i = 0; i < sizeof pad_names / sizeof pad_names[0]; i++)
			if (!strcmp(a, pad_names[i].name)) {
				if (verb[0] == 'p')
					*digital |= pad_names[i].bit;
				else
					*digital &= ~pad_names[i].bit;
				return 0;
			}
		return -1;
	}
	if (n == 4 && !strcmp(verb, "stick")) {
		uint32_t x = pad_axis(b), y = pad_axis(c);
		if (a[0] == 'L' || a[0] == 'l')
			*axes = (*axes & 0xFFFF0000u) | x << 8 | y;
		else
			*axes = (*axes & 0x0000FFFFu) | x << 24 | y << 16;
		return 0;
	}
	if (n == 4 && !strcmp(verb, "touch") && (!strcmp(a, "front") || !strcmp(a, "rear"))) {
		touch[a[0] == 'r'] = (uint64_t)1 << 32 | pad_place(b) << 16 | pad_place(c);
		return 0;
	}
	if (n == 2 && !strcmp(verb, "untouch") && (!strcmp(a, "front") || !strcmp(a, "rear"))) {
		touch[a[0] == 'r'] = 0;
		return 0;
	}
	if (n >= 1 && !strcmp(verb, "neutral")) {
		*digital = 0;
		*axes = 0x80808080u;
		touch[0] = touch[1] = 0;
		return 0;
	}
	return -1;
}

/* a command onto the script's state (the pad script's, the control mode's) */
static int pad_command(const char *line)
{
	return pad_command_on(line, &pad_digital, &pad_axes, pad_touch);
}

static void pad_logged(uint64_t frame, const char *line)
{
	if (!pad_log) {
		static int tried;
		const char *path = CTIL_N(setting)("CONTROL_LOG");
		if (!path || !*path || tried)
			return;
		tried = 1;
		pad_log = setting_file("CONTROL_LOG", path, "w", "the pad commands are not logged");
		if (!pad_log)
			return;
	}
	fprintf(pad_log, "%" PRIu64 " %s\n", frame, line);
	fflush(pad_log);
}

/* the pad script (--pad-script): lines "FRAME COMMAND" in frame order, a
   pad command applied once FRAME flips have happened; # starts a comment */
static void pad_script_apply(uint64_t frame)
{
	if (!pad_script && !pad_pending) {
		const char *path = CTIL_N(setting)("PAD_SCRIPT");
		if (!path || !*path || pad_scripted == 2)
			return;
		pad_script = fopen(path, "r");
		pad_scripted = 2;
		if (!pad_script) {
			fprintf(stderr, "pad script %s: cannot open it\n", path);
			return;
		}
	}
	for (;;) {
		if (!pad_pending) {
			char *s;
			if (!pad_script || !fgets(pad_line, sizeof pad_line, pad_script))
				return;
			s = strchr(pad_line, '#');
			if (s)
				*s = 0;
			s = pad_line + strspn(pad_line, " \t");
			if (!*s || *s == '\n')
				continue;
			pad_line_frame = strtoull(s, &s, 10);
			memmove(pad_line, s + strspn(s, " \t"), strlen(s + strspn(s, " \t")) + 1);
			pad_line[strcspn(pad_line, "\n")] = 0;
			pad_pending = 1;
		}
		if (pad_line_frame > frame)
			return;
		if (pad_command(pad_line))
			fprintf(stderr, "pad script: not a pad command: %s\n", pad_line);
		pad_logged(frame, pad_line);
		pad_pending = 0;
	}
}

/* -- the live keyboard and pad over a script --
   A scripted run (a pad script, the control mode) still reads the keyboard and
   the first gamepad, unless the back end is none, and merges them over the script
   each frame: a live press holds its button whatever the script says, a live
   stick off its centre wins for that stick. Each live press is said on the
   error stream ("pad: live press NAME at frame N") and counted, and the run
   ends with "run: touched by hand: N presses". With --pad-route the input as
   the guest got it, script and live merged, is written there as a pad script,
   so a route played by hand replays. --pad-live, a pad script read as live
   input, is the tests' hand; its line "close" is the window's close button
   (host_hand_close). */
static uint32_t live_digital, live_axes = 0x80808080u;   /* the hand's input this frame */
static uint64_t live_touch[2];
static uint32_t merged_digital, merged_axes = 0x80808080u; /* what pad 0 gives the guest */
static uint32_t route_digital, route_axes = 0x80808080u;   /* the last state the route wrote */
static uint64_t live_presses;
static FILE *pad_route, *live_script;
static char live_line[512];
static int live_pending, live_tried, route_tried;
static uint64_t live_line_frame;
static int hand_closed;   /* the hand's "close" applied */

static void pad_touched_say(void)
{
	printf("run: touched by hand: %" PRIu64 " presses\n", live_presses);
	fflush(stdout);
}

/* the tests' hand: --pad-live's lines due by FRAME onto the live state */
static void live_script_apply(uint64_t frame)
{
	if (!live_tried) {
		const char *path = CTIL_N(setting)("PAD_LIVE");
		live_tried = 1;
		if (path && *path)
			live_script = setting_file("PAD_LIVE", path, "r", "no live input from a file");
	}
	while (live_script) {
		if (!live_pending) {
			char *s;
			if (!fgets(live_line, sizeof live_line, live_script))
				return;
			s = strchr(live_line, '#');
			if (s)
				*s = 0;
			s = live_line + strspn(live_line, " \t");
			if (!*s || *s == '\n')
				continue;
			live_line_frame = strtoull(s, &s, 10);
			memmove(live_line, s + strspn(s, " \t"), strlen(s + strspn(s, " \t")) + 1);
			live_line[strcspn(live_line, "\n")] = 0;
			live_pending = 1;
		}
		if (live_line_frame > frame)
			return;
		if (!strcmp(live_line, "close"))
			hand_closed = 1;
		else if (pad_command_on(live_line, &live_digital, &live_axes, live_touch))
			fprintf(stderr, "pad live: not a pad command: %s\n", live_line);
		live_pending = 0;
	}
}


/* a stick (L: the low 16 bits, R: the high) off its centre by more than a
   pad's rest wobble */
static int stick_moved(uint32_t axes, int right)
{
	uint32_t x = (axes >> (right ? 24 : 8)) & 0xFF, y = (axes >> (right ? 16 : 0)) & 0xFF;
	return x + 24 < 0x80 || x > 0x80 + 24 || y + 24 < 0x80 || y > 0x80 + 24;
}

/* a stick's byte B as the -1..1 a pad script gives it: (B - 127.5) / 127.5 is what pad_axis turns back into B
   (128 + x * 127.5 = B + 0.5, truncated), with room for the four decimals */
static void route_stick(uint64_t frame, uint32_t axes, int right)
{
	uint32_t x = (axes >> (right ? 24 : 8)) & 0xFF, y = (axes >> (right ? 16 : 0)) & 0xFF;
	fprintf(pad_route, "%" PRIu64 " stick %c %.4f %.4f\n", frame, right ? 'R' : 'L', ((double)x - 127.5) / 127.5,
		((double)y - 127.5) / 127.5);
}

static void pad_merge(uint64_t frame)
{
	static uint32_t last_hand;
	uint32_t was, hand, hand_axes, now;
	size_t i;
	live_script_apply(frame);
	hand = live_digital;
	hand_axes = live_axes;
	{
		uint32_t d, a;
		int16_t ax[6];
		if (dev_pad(0, &d, ax) == 0) {
			a = hid_axes_bytes(ax);
			hand |= d;
			if (stick_moved(a, 0))
				hand_axes = (hand_axes & 0xFFFF0000u) | (a & 0xFFFFu);
			if (stick_moved(a, 1))
				hand_axes = (hand_axes & 0x0000FFFFu) | (a & 0xFFFF0000u);
		}
	}
	was = last_hand;
	last_hand = hand;
	for (i = 0; i < sizeof pad_names / sizeof pad_names[0]; i++)
		if ((hand & pad_names[i].bit) && !(was & pad_names[i].bit)) {
			fprintf(stderr, "pad: live press %s at frame %" PRIu64 "\n", pad_names[i].name, frame);
			live_presses++;
		}
	merged_digital = pad_digital | hand;
	merged_axes = pad_axes;
	if (stick_moved(hand_axes, 0))
		merged_axes = (merged_axes & 0xFFFF0000u) | (hand_axes & 0xFFFFu);
	if (stick_moved(hand_axes, 1))
		merged_axes = (merged_axes & 0x0000FFFFu) | (hand_axes & 0xFFFF0000u);
	if (!route_tried) {
		const char *path = CTIL_N(setting)("PAD_ROUTE");
		route_tried = 1;
		if (path && *path)
			pad_route = setting_file("PAD_ROUTE", path, "w", "the route is not written");
	}
	if (!pad_route)
		return;
	now = merged_digital;
	for (i = 0; i < sizeof pad_names / sizeof pad_names[0]; i++)
		if ((now ^ route_digital) & pad_names[i].bit)
			fprintf(pad_route, "%" PRIu64 " %s %s\n", frame, now & pad_names[i].bit ? "press" : "release",
				pad_names[i].name);
	if ((merged_axes ^ route_axes) & 0xFFFFu)
		route_stick(frame, merged_axes, 0);
	if ((merged_axes ^ route_axes) & 0xFFFF0000u)
		route_stick(frame, merged_axes, 1);
	route_digital = now;
	route_axes = merged_axes;
	fflush(pad_route);
}

void CTIL_N(host_pad_script_step)(uint64_t frame)
{
	static int said;
	pad_script_apply(frame);
	if (!pad_scripted)
		return;
	if (!said) {
		said = 1;
		atexit(pad_touched_say);
	}
	pad_merge(frame);
}

#endif

#ifndef CTIL_HID_SCRIPT
/* a platform with no files to read: no script, no hand; the keys are the back end's alone */
static int pad_scripted;
static uint32_t pad_digital, pad_axes = 0x80808080u, live_digital, live_axes = 0x80808080u;
static uint64_t pad_touch[2];

static int stick_moved(uint32_t axes, int right)
{
	uint32_t x = (axes >> (right ? 24 : 8)) & 0xFF, y = (axes >> (right ? 16 : 0)) & 0xFF;
	return x + 24 < 0x80 || x > 0x80 + 24 || y + 24 < 0x80 || y > 0x80 + 24;
}

uint32_t CTIL_N(host_key_event)(void)
{
	uint32_t e;
	return dev_key_event(&e) == 0 ? e : 0;
}

void CTIL_N(host_pad_script_step)(uint64_t frame)
{
	(void)frame;
}
#endif

/* ---- the sample: the guest's read of a slot ---- */

#ifdef CTIL_HID_ONE_PLAYER
/* A handheld has one player, who may hold any of the host's pads: slot 0 is all of them. A button is down when it is on
   one of them, a stick is the first pad's whose stick is off its centre, a trigger the one pressed furthest. ON: is
   there a pad in slot 0; *ST: the newest event of them all -> is there one at all */
static int one_player(int on, uint32_t *b, int16_t ax[6], uint64_t *st)
{
	uint32_t k, more;
	int16_t a[6];
	for (k = 1; k < CTIL_HID_SLOTS && !CTIL_N(hid).devices_off; k++) {
		uint64_t t;
		int i;
		if (CTIL_N(hidb_pad)(k, &more, a) != 0)
			continue;
		*b = on ? *b | more : more;
		for (i = 0; i < 2; i++)
			if (!on || (!stick_moved(hid_axes_bytes(ax), i) && stick_moved(hid_axes_bytes(a), i))) {
				ax[2 * i] = a[2 * i];
				ax[2 * i + 1] = a[2 * i + 1];
			}
		for (i = 4; i < 6; i++)
			if (!on || a[i] > ax[i])
				ax[i] = a[i];
		t = CTIL_N(hidb_stamp)(k);
		*st = t > *st ? t : *st;
		on = 1;
	}
	return on;
}
#endif

/* SLOT now: the back end pumped and read, the script's layer merged over slot 0 (a button pressed by
   either; a stick off its centre wins: the device's, then the tests' hand's, then the script's), a trigger's
   axis and its button made to agree, the read stamped and its latency counted */
uint64_t CTIL_N(host_hid_sample)(uint32_t slot)
{
	struct ctil_hid_state *h = &CTIL_N(hid);
	uint32_t b = 0;
	int16_t ax[6];
	int on, i;
	uint64_t now, st;
	if (slot >= CTIL_HID_SLOTS)
		return 0;
	on = dev_pad(slot, &b, ax) == 0;
	st = CTIL_N(hid).devices_off ? 0 : CTIL_N(hidb_stamp)(slot);
#ifdef CTIL_HID_ONE_PLAYER
	if (slot == 0)
		on = one_player(on, &b, ax, &st);
#endif
	if (pad_scripted && slot == 0) {
		uint32_t a = hid_axes_bytes(ax), sa = pad_axes;
		if (stick_moved(live_axes, 0))
			sa = (sa & 0xFFFF0000u) | (live_axes & 0xFFFFu);
		if (stick_moved(live_axes, 1))
			sa = (sa & 0x0000FFFFu) | (live_axes & 0xFFFF0000u);
		b |= pad_digital | live_digital;
		if (!stick_moved(a, 0)) {
			ax[0] = hid_s16_of_byte(sa >> 8);
			ax[1] = hid_s16_of_byte(sa);
		}
		if (!stick_moved(a, 1)) {
			ax[2] = hid_s16_of_byte(sa >> 24);
			ax[3] = hid_s16_of_byte(sa >> 16);
		}
		on = 1;
	}
	/* L2 and R2 (bits 8 and 9) are triggers: a button pressed with no axis behind it (a script's, a key's)
	   presses its trigger all the way */
	for (i = 0; i < 2; i++)
		if (b >> (8 + i) & 1 && ax[4 + i] <= 16384)
			ax[4 + i] = 32767;
	if (!on)
		b = 0;
	h->buttons[slot] = b;
	h->connected[slot] = (uint8_t)on;
	for (i = 0; i < 6; i++)
		h->axis[i][slot] = ax[i];
	h->keys = h->devices_off ? NULL : CTIL_N(hidb_keys)();
	now = CTIL_N(hidb_now)();
	if (st > h->stamp_ns[slot] && now >= st) {
		struct ctil_hid_latency *l = &CTIL_N(hid_latency);
		uint64_t d = now - st;
		l->min_ns = l->n == 0 || d < l->min_ns ? d : l->min_ns;
		l->max_ns = d > l->max_ns ? d : l->max_ns;
		l->sum_ns += d;
		l->n++;
	}
	h->stamp_ns[slot] = st;
	h->read_ns[slot] = now;
	return on ? (uint64_t)1 << 32 | b : 0;
}

/* ---- src/lib/hosts.lisp's pad interfaces, on the state: a machine not yet ported reads them ---- */

/* SLOT's connection and its digital buttons, DualShock order (the abstract bits 0..15) */
uint64_t CTIL_N(host_pad_state)(uint32_t port)
{
	uint64_t s = CTIL_N(host_hid_sample)(port);
	return s >> 32 & 1 ? (uint64_t)1 << 32 | (s & 0xFFFF) : 0;
}

/* SLOT's sticks as bytes: right x, right y, left x, left y from the top */
uint32_t CTIL_N(host_pad_axes)(uint32_t port)
{
	int16_t ax[6];
	int i;
	if (port >= CTIL_HID_SLOTS)
		return 0x80808080u;
	CTIL_N(host_hid_sample)(port);
	for (i = 0; i < 6; i++)
		ax[i] = CTIL_N(hid).axis[i][port];
	return hid_axes_bytes(ax);
}

/* a touch panel: the script's touches when a script drives the pad, else the back end's pointer
   (panel 0 front, 1 rear, 2..4 simultaneous multi-touch pointers on front touchscreen) */
uint64_t CTIL_N(host_pointer)(uint32_t panel)
{
	uint32_t x, y;
	if (panel > 4)
		return 0;
	if (pad_scripted)
		return panel < 2 ? pad_touch[panel] : 0;
	if (dev_pointer(panel, &x, &y) == 0)
		return (uint64_t)1 << 32 | (uint64_t)x << 16 | y;
	return 0;
}
