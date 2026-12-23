/* ctil's bounds and its value word: build options, one place.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Every container of objects has a fixed upper bound, a macro here that CMake may set (-DCTIL_MAX_CONS=...):
 * reaching it is an error naming the kind, the macro, its value and the count asked for. The value word's
 * tag and immediate range are here too, so that a change of range is this file alone (value.h's encode and
 * decode follow the macros; their round trip is proved by ucas, see value.h).
 */
#ifndef CTIL_CONFIG_H
#define CTIL_CONFIG_H

/* ---- the value word: uint32_t, its top bit a tag (Liz) ---- */
#define CTIL_IMM_BIT 0x80000000u   /* 1: an integer immediate, the low 31 bits; 0: a handle */
#define CTIL_HANDLE_MASK 0x7FFFFFFFu /* a handle: 31 bits, the word 0 NIL and the invalid handle */
#define CTIL_IMM_MIN 0LL
#define CTIL_IMM_MAX 0x7FFFFFFFLL   /* 2^31 - 1; a negative integer and one from 2^31 are bignums */

/* ---- a collection runs only where a call returns (apply_lisp), once this many objects were made since the
 * last one (Liz, 2026-12-04, option (a)), or once a container used half the room the last one left it:
 * a container is full only if one call, between two returns, takes the other half ---- */
#ifndef CTIL_PHASE_OBJECTS
#define CTIL_PHASE_OBJECTS (1u << 25)
#endif

/* ---- the containers' bounds: the objects of each kind alive at once (between two collections, what
 * was alive at the last one and what was made since); the evaluator's stack is CTIL_MAX_FRAME_SLOTS of
 * the conses. Each sizes static arrays (lisp.h's struct ctil_objs, about 780 MiB of zero pages with these
 * values, touched only as used): on x86-64 the whole image must stay under 0x77000000 bytes, for Windows starts
 * none larger (tests/ctil/imagesize.py holds it, with room), and under 2 GiB, the small code model's reach ---- */
#ifndef CTIL_MAX_CONS
#define CTIL_MAX_CONS (3u << 24)
#endif
#ifndef CTIL_MAX_FRAME_SLOTS
#define CTIL_MAX_FRAME_SLOTS (1u << 21)
#endif
#ifndef CTIL_MAX_SYMBOLS
#define CTIL_MAX_SYMBOLS (1u << 21)
#endif
#ifndef CTIL_MAX_BIGNUMS
#define CTIL_MAX_BIGNUMS (7u << 18)
#endif
#ifndef CTIL_MAX_FLOATS
#define CTIL_MAX_FLOATS (1u << 20)
#endif
/* a machine's descriptions keep some 550 thousand strings: with 2^20 they were over half, and each collection was for
 * the strings alone, the conses at a fifth of their room */
#ifndef CTIL_MAX_STRINGS
#define CTIL_MAX_STRINGS (1u << 21)
#endif
#ifndef CTIL_MAX_CHARS
#define CTIL_MAX_CHARS (1u << 20)
#endif
#ifndef CTIL_MAX_PRIMS
#define CTIL_MAX_PRIMS (1u << 12)
#endif
#ifndef CTIL_MAX_CLOSURES
#define CTIL_MAX_CLOSURES (1u << 21)
#endif
#ifndef CTIL_MAX_VECTORS
#define CTIL_MAX_VECTORS (1u << 20)
#endif
#ifndef CTIL_MAX_PVECS
#define CTIL_MAX_PVECS (1u << 16)
#endif
#ifndef CTIL_MAX_STRUCTS
#define CTIL_MAX_STRUCTS (1u << 18)
#endif
#ifndef CTIL_MAX_HASHES
#define CTIL_MAX_HASHES (1u << 19)
#endif
#ifndef CTIL_MAX_STREAMS
#define CTIL_MAX_STREAMS (1u << 17)
#endif
#ifndef CTIL_MAX_PACKAGES
#define CTIL_MAX_PACKAGES (1u << 10)
#endif

/* ---- lowering's type store (lower.c): one entry per (specialisation, form, variable), all the
 * specialisations' in one arena that is never collected; entry 0 is none. Its index has twice as many
 * slots, a power of two, so that it is never more than half full ---- */
#ifndef CTIL_MAX_TYPE_ENTRIES
#define CTIL_MAX_TYPE_ENTRIES (1u << 20)
#endif

#endif
