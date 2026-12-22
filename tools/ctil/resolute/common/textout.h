/* textout.h - the console's text (src/core/console.lisp's host-write-*) over a host's one function that puts a
 * character: for the freestanding resolutes, which have no stdio (../dos/dos.c, ../lv2/lv2.c).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * From the includer: TEXT_PUTC(c), and text_mid, not 0 while the text has not ended its line.
 */
#ifndef CTIL_TEXTOUT_H
#define CTIL_TEXTOUT_H

static void text_puts(const char *s)
{
	while (*s)
		TEXT_PUTC((unsigned char)*s++);
}

/* X as digits of BASE, at least WIDTH of them */
static void put_num(uint64_t x, unsigned base, unsigned width)
{
	char d[24];
	unsigned n = 0;
	do {
		unsigned v = (unsigned)(x % base);
		d[n++] = (char)(v < 10 ? '0' + v : 'A' + v - 10);
		x /= base;
	} while (x);
	while (n < width && n < sizeof d)
		d[n++] = '0';
	while (n)
		TEXT_PUTC(d[--n]);
}

void CTIL_N(host_write_host_string)(const char *s) { text_puts(s); }
void CTIL_N(host_write_string)(const char *s)
{
	while (*s)
		TEXT_PUTC(ctil_kit_to_host_byte((uint8_t)*s++));
}
void CTIL_N(host_write_buf)(const char *s, uint32_t n)
{
	for (uint32_t i = 0; i < n; i++)
		TEXT_PUTC(ctil_kit_to_host_byte((uint8_t)s[i]));
}
void CTIL_N(host_write_dec)(int64_t x)
{
	if (x < 0) {
		TEXT_PUTC('-');
		put_num((uint64_t)0 - (uint64_t)x, 10, 1);
	} else
		put_num((uint64_t)x, 10, 1);
}
void CTIL_N(host_write_udec)(uint64_t x) { put_num(x, 10, 1); }
void CTIL_N(host_write_hex)(uint64_t x, uint8_t digits) { put_num(x, 16, digits); }
void CTIL_N(host_newline)(void) { TEXT_PUTC('\n'); }
void CTIL_N(host_fresh_line)(void)
{
	if (text_mid)
		TEXT_PUTC('\n');
}
void CTIL_N(host_write_char)(uint32_t c) { TEXT_PUTC((int)ctil_guest_to_host_byte((uint8_t)c)); }

/* a thing the host does not have (HOST names it): said once for each WHAT */
static void text_refuse(const char *host, const char *what, unsigned *said)
{
	if (*said)
		return;
	*said = 1;
	text_puts(CTIL_NAME ": not on the ");
	text_puts(host);
	text_puts(" host: ");
	text_puts(what);
	TEXT_PUTC('\n');
}

#endif
