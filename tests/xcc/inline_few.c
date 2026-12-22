/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Bodies in place where few calls name the function (inline_few.cmake; tools/xcc/src/linl.lisp, INL_FEW): each body
 * here is larger than that of a static function called from anywhere may be. named_twice and by_block go in place;
 * by_block has more objects than there are registers for one body, but few in any one block. The others stay calls:
 * three_places, with_loop, address_taken, not_inline. bits_known passes a constant that a switch asks for. */
#include <stdint.h>
#include <stdio.h>

static uint64_t
named_twice(uint64_t x)
{
	uint64_t r = x * 3 + 1, s = x ^ (x >> 7);

	if (r > s)
		r = r - s + (x & 15);
	else
		s = s - r + (x & 31);
	if ((r ^ s) & 4)
		r += (s >> 3) * 5;
	s = (s << 5) + (r >> 2) + (x | 9);
	r = (r & 0xffff) * (s & 0xff) + (s >> 11);
	return r * 7 + s;
}

static uint64_t
by_block(uint64_t x)
{
	uint64_t r = x;

#define BLOCK(n) { uint64_t a = r, b = x, c = a, d = b; r += (c ^ n) * d; }
	BLOCK(1) BLOCK(2) BLOCK(3) BLOCK(4) BLOCK(5) BLOCK(6) BLOCK(7) BLOCK(8) BLOCK(9) BLOCK(10) BLOCK(11)
	return r;
}

static uint64_t
three_places(uint64_t x)
{
	uint64_t r = x * 3 + 1, s = x ^ (x >> 7);

	if (r > s)
		r = r - s + (x & 15);
	else
		s = s - r + (x & 31);
	if ((r ^ s) & 4)
		r += (s >> 3) * 5;
	s = (s << 5) + (r >> 2) + (x | 9);
	r = (r & 0xffff) * (s & 0xff) + (s >> 11);
	return r * 7 + s;
}

static uint64_t
with_loop(uint64_t x)
{
	uint64_t r = x * 3 + 1, s = x ^ (x >> 7);

	if (r > s)
		r = r - s + (x & 15);
	else
		s = s - r + (x & 31);
	if ((r ^ s) & 4)
		r += (s >> 3) * 5;
	s = (s << 5) + (r >> 2) + (x | 9);
	r = (r & 0xffff) * (s & 0xff) + (s >> 11);
	while (s & 0x700)
		s = (s >> 1) ^ (r & 3);
	return r * 7 + s;
}

static uint64_t
address_taken(uint64_t x)
{
	uint64_t r = x * 3 + 1, s = x ^ (x >> 7);

	if (r > s)
		r = r - s + (x & 15);
	else
		s = s - r + (x & 31);
	if ((r ^ s) & 4)
		r += (s >> 3) * 5;
	s = (s << 5) + (r >> 2) + (x | 9);
	r = (r & 0xffff) * (s & 0xff) + (s >> 11);
	return r * 7 + s;
}

static __attribute__((noinline)) uint64_t
not_inline(uint64_t x)
{
	uint64_t r = x * 3 + 1, s = x ^ (x >> 7);

	if (r > s)
		r = r - s + (x & 15);
	else
		s = s - r + (x & 31);
	if ((r ^ s) & 4)
		r += (s >> 3) * 5;
	s = (s << 5) + (r >> 2) + (x | 9);
	r = (r & 0xffff) * (s & 0xff) + (s >> 11);
	return r * 7 + s;
}

static uint64_t
width_of(uint64_t x, int bits)
{
	uint64_t r = x * 3 + 1, s = x ^ (x >> 7);

	if (r > s)
		r = r - s + (x & 15);
	else
		s = s - r + (x & 31);
	if ((r ^ s) & 4)
		r += (s >> 3) * 5;
	s = (s << 5) + (r >> 2) + (x | 9);
	r = (r & 0xffff) * (s & 0xff) + (s >> 11);
	switch (bits) {
	case 8:
		return (uint8_t)(r + s);
	case 16:
		return (uint16_t)(r ^ s);
	case 32:
		return (uint32_t)(r - s);
	default:
		break;
	}
	return r * 7 + s;
}

uint64_t (*volatile through)(uint64_t) = address_taken;

uint64_t use_twice(uint64_t x) { return named_twice(x) + named_twice(x + 1); }
uint64_t use_blocks(uint64_t x) { return by_block(x) ^ by_block(x * 5); }
uint64_t use_three(uint64_t x) { return three_places(x) + three_places(x + 2) * three_places(x + 3); }
uint64_t use_loop(uint64_t x) { return with_loop(x) + 1; }
uint64_t use_loop_too(uint64_t x) { return with_loop(x + 9) + 2; }
uint64_t use_taken(uint64_t x) { return address_taken(x) + through(x + 1); }
uint64_t use_never(uint64_t x) { return not_inline(x) + 3; }
uint64_t bits_known(uint64_t x) { return width_of(x, 8) + 1; }
uint64_t bits_known_too(uint64_t x) { return width_of(x, 16) + 2; }

int
main(void)
{
	for (uint64_t x = 1, k = 0; k < 64; k++, x = x * 0x5851f42d4c957f2du + 0x14057b7ef767814fu)
		printf("%llx %llx %llx %llx %llx %llx %llx %llx %llx\n", (unsigned long long)use_twice(x),
		    (unsigned long long)use_blocks(x), (unsigned long long)use_three(x), (unsigned long long)use_loop(x),
		    (unsigned long long)use_loop_too(x), (unsigned long long)use_taken(x), (unsigned long long)use_never(x),
		    (unsigned long long)bits_known(x), (unsigned long long)bits_known_too(x));
	return 0;
}
