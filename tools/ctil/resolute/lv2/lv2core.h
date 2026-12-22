/* lv2core.h - what the lv2 resolute's files share of its core (lv2.c): the console and its log, the end, the clock,
 * memory, threads and their locks.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#ifndef CTIL_LV2CORE_H
#define CTIL_LV2CORE_H

#include <stdint.h>

#include "lv2sc.h"

/* LV2's errors that the resolute tells apart, the low 32 bits of a call's answer (src/sys/ps3/lv2/error.lisp) */
#define LV2_EINVAL 0x80010002u
#define LV2_ENOENT 0x80010006u
#define LV2_EBUSY 0x8001000Au
#define LV2_ETIMEDOUT 0x8001000Bu
#define LV2_EISDIR 0x80010012u
#define LV2_EEXIST 0x80010014u
#define LV2_ENFILE 0x80010022u
#define LV2_EBADF 0x8001002Au
#define LV2_EMFILE 0x8001002Cu
#define LV2_ENOTDIR 0x8001002Eu
#define LV2_ENOTEMPTY 0x80010036u

/* the console: LV2's TTY and the log beside the program, written at the end of each line. The main thread's alone;
 * another thread says only its last words (lv2_fatal) */
void lv2_putc(int c);
void lv2_puts(const char *s);
void lv2_flush(void);
/* LV2_CALL(EXPECTED, WHAT, sys_fs_open, ...): the call as LV2_SC, its failure said on a line of its own with the
 * call's name and number, LV2's answer and WHAT it was for, unless it is the error EXPECTED (0: none) -> the answer.
 * lv2_answer says it for a module's function too, whose NR is 0: it has no number */
#define LV2_CALL(expected, what, name, ...) \
	lv2_answer(#name, LV2_NR_##name, what, expected, LV2_SC(name, __VA_ARGS__))
int64_t lv2_answer(const char *call, uint32_t nr, const char *what, uint32_t expected, int64_t r);

/* a fatal error: the message, where the calls came from, both kept in the log, then exit status 70 (EX_SOFTWARE) */
__attribute__((noreturn)) void lv2_fatal(const char *what, const char *where);
/* not 0 once somebody asked the program to end, host_stop_requested's answer: the system (the XMB's "Quit Game"), or in a
 * program that the folder's menu started (LV2_SECOND, lv2.c) the pads: L3 and R3 held for a second */
enum { LV2_STOP_SYSTEM = 1, LV2_STOP_PADS = 2 };
#ifdef CTIL_HOST_H
#include CTIL_HOST_H
#endif
#ifdef CTIL_HAVE_HOST_VAR_STOP_SIGNAL /* the kit's own variable, which its Lisp reads (src/hostisa/platform/lv2body.lisp) */
#define lv2_stop CTIL_N(stop_signal)
#else
extern volatile int32_t lv2_stop;
#endif
extern int32_t lv2_second;

/* CLOSE is called before another program starts in the place of this one: what the firmware's modules have open for the
 * program (the sound, the pads, the window). The last one given is the first to be called */
void lv2_closer(void (*close)(void));
/* a line of the log that is on the disk when this comes back: what is about to be done */
void lv2_step(const char *what);

/* the time base (mftb), its ticks a second, and microseconds of it */
uint64_t lv2_ticks(void);
extern uint64_t lv2_tick_hz;
uint64_t lv2_usec(void);

/* BYTES of zeros for the resolute's own use, in pages of 64 KiB, never given back -> the memory, or NULL with LV2's
 * answer in *ERROR */
void *lv2_alloc(uint32_t bytes, int64_t *error);

/* a thread running FN(ARG) with STACK bytes of stack at priority PRIO (0 to 3071, the lowest number first), its id
 * in *ID -> 0 or LV2's error; it has thread-local storage of its own. JOIN waits for its end */
int64_t lv2_thread_start(uint64_t *id, void (*fn)(void *), void *arg, int32_t prio, uint32_t stack, const char *name);
int64_t lv2_thread_join(uint64_t id);

/* a mutex (not recursive), a condition of it: LV2's ids, NAME of at most 7 letters. The answers are LV2's; a wait
 * of USEC microseconds (0: no limit) that ends by the time is LV2_ETIMEDOUT, the mutex held again */
int64_t lv2_mutex_make(uint32_t *m, const char *name);
int64_t lv2_mutex_lock(uint32_t m);
int64_t lv2_mutex_unlock(uint32_t m);
int64_t lv2_mutex_free(uint32_t m);
int64_t lv2_cond_make(uint32_t *c, uint32_t m, const char *name);
int64_t lv2_cond_wait(uint32_t c, uint64_t usec);
int64_t lv2_cond_signal(uint32_t c);
int64_t lv2_cond_free(uint32_t c);

#endif
