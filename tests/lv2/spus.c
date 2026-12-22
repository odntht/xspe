/* spus.c - SPUs of a group that write into each other's local store as they start (tests/lv2/spus.cmake).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * LV2 starts a group's SPUs together, so none of them is reached by another before it is under way. A chain of six, its
 * first one signalled before the start: that one hands its value to the last at once, and so on down to the second. Rings
 * of three and of two, each SPU writing to the next with its first instructions. ROUNDS of each, a new group every time;
 * a line says how many lost a value, and the status is 1 when any did. An SPU whose start-up code is written over may
 * halt, and the join then never returns: the kit's log says so.
 */
#include "lv2sc.h"
#include "spucode.h"

#define ROUNDS 200

struct segment {
	uint32_t type, ls, size, pad;
	uint32_t from, pad2;
};
struct image {
	uint32_t type, entry, segments;
	int32_t count;
};

static struct segment segment;
static struct image image;
static uint32_t group_attr[4], thread_attr[3], threads[6];
static uint64_t args[6][4];

static uint32_t length(const char *s)
{
	uint32_t n = 0;

	while (s[n])
		n++;
	return n;
}

static void say(const char *s)
{
	uint32_t done = 0;

	LV2_SC(sys_tty_write, 0, lv2_ptr(s), length(s), lv2_ptr(&done));
}

static void say_number(uint32_t v)
{
	char b[12];
	int i = 11;

	b[i] = 0;
	do
		b[--i] = (char)('0' + v % 10);
	while (v /= 10);
	say(b + i);
}

/* LV2's answer R to the call NAME: a refusal is said */
static int refused(const char *name, int64_t r)
{
	static const char digits[] = "0123456789ABCDEF";
	char b[9];
	int i;

	if (r == 0)
		return 0;
	for (i = 0; i < 8; i++)
		b[i] = digits[(r >> (28 - 4 * i)) & 15];
	b[8] = 0;
	say("spus: ");
	say(name);
	say(" was refused: ");
	say(b);
	say("\n");
	return 1;
}
#define CALL(name, ...) refused(#name, LV2_SC(name, __VA_ARGS__))

/* one group of N -> 0 all right, 1 a value was lost, 2 a call was refused */
static int once(uint32_t n, uint32_t ring)
{
	uint32_t group = 0, cause = 0, status = 0, i, k;
	int bad = 0;

	if (CALL(sys_spu_thread_group_create, lv2_ptr(&group), n, 100, lv2_ptr(group_attr)))
		return 2;
	for (i = 0; i < n; i++) {
		uint32_t next = ring ? (i + 1) % n : i == 0 ? n - 1 : i - 1;

		args[i][0] = ring || next ? 0xF0000000u + next * 0x100000u : 0;
		args[i][1] = 1u << i;
		args[i][2] = ring;
		if (CALL(sys_spu_thread_initialize, lv2_ptr(&threads[i]), group, i, lv2_ptr(&image),
			   lv2_ptr(thread_attr), lv2_ptr(args[i])))
			return 2;
	}
	if (!ring && CALL(sys_spu_thread_write_snr, threads[0], 0, 1))
		return 2;
	if (CALL(sys_spu_thread_group_start, group) ||
	    CALL(sys_spu_thread_group_join, group, lv2_ptr(&cause), lv2_ptr(&status)))
		return 2;
	for (i = 0; i < n; i++) {
		uint32_t got = 0, want = 1;

		if (ring)
			want = (1u << i) + (1u << (i + n - 1) % n);
		else if (i)
			for (k = i; k < n; k++)
				want += 1u << k;
		if (CALL(sys_spu_thread_get_exit_status, threads[i], lv2_ptr(&got)))
			return 2;
		bad |= got != want;
	}
	return CALL(sys_spu_thread_group_destroy, group) ? 2 : bad;
}

static int rounds(const char *name, uint32_t n, uint32_t ring)
{
	uint32_t lost = 0, r;

	for (r = 0; r < ROUNDS; r++) {
		int b = once(n, ring);

		if (b == 2)
			return 1;
		lost += (uint32_t)b;
	}
	say("spus: ");
	say(name);
	say(" that lost a value: ");
	say_number(lost);
	say("\n");
	return lost != 0;
}

int main(int argc, char **argv, char **envp)
{
	int bad;

	(void)argc;
	(void)argv;
	(void)envp;
	segment.type = 1; /* a copy */
	segment.size = sizeof spu_code;
	segment.from = lv2_ptr(spu_code);
	image.segments = lv2_ptr(&segment);
	image.count = 1;
	if (CALL(sys_spu_initialize, 6, 0))
		return 1;
	bad = rounds("chains of six", 6, 0);
	bad |= rounds("rings of three", 3, 1);
	bad |= rounds("rings of two", 2, 1);
	say(bad ? "spus: FAIL\n" : "spus: PASS\n");
	return bad;
}
