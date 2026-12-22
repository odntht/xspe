/* engine.h - an engine: a part of ctil written in the static subset and lowered into ctil itself.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * ctil --emit OUT.c --engine NAME lowers the entries of engine NAME (core's DEFINE-ENGINE-ENTRY) and writes
 * after them a table for ctil's evaluator (engine.c): each entry's Lisp symbol, its arguments' and result's
 * integer types, and a call through one signature. The generated file includes this header, and nothing
 * here knows ctil's objects (lisp.h).
 */
#ifndef CTIL_ENGINE_H
#define CTIL_ENGINE_H

#include <stdint.h>
#include "gpudisp.h"

#define CTIL_ENGINE_ARGS 8 /* the most arguments an engine's entry takes */

/* an integer type: N for (unsigned-byte N), -N for (signed-byte N), N from 1 to 64 */
struct ctil_engine_entry {
	const char *package, *name; /* the Lisp function's symbol */
	int nargs;
	signed char args[CTIL_ENGINE_ARGS];
	signed char ret;
	uint64_t (*call)(const uint64_t *args); /* each argument and the result as their 64-bit two's complement */
};

/* an independent loop of an engine as plancore priced it with a calibration that has an effort step's price
 * (ctil --gpu-cal, lower.c): plancore's table of the loop, so that the Lisp can pick a count with the same solve
 * (%LOOP-PRICES, passplan's PP-RT-ITEMS-WITHIN); prices in the build CPU model's thousandths of a cycle */
#define CTIL_LOOP_DOMS 8
struct ctil_loop_prices {
	const char *fn;     /* the function the loop is in, in upper case */
	uint64_t step;      /* an effort step's price (core's EFFORT-CHECK), 0 when resolved dynamically at runtime */
	uint64_t fixed_in, item_in, item_out; /* bytes copied to a GPU once, and each iteration in and back */
	uint32_t ndom;
	uint32_t avail[CTIL_LOOP_DOMS], mem[CTIL_LOOP_DOMS], kind[CTIL_LOOP_DOMS], slot[CTIL_LOOP_DOMS];
	uint64_t launch[CTIL_LOOP_DOMS], per[CTIL_LOOP_DOMS], lat[CTIL_LOOP_DOMS];
	uint64_t xfer_kib[CTIL_LOOP_DOMS]; /* memory M's copies from and to the host's (memory 0), a KiB */
	uint64_t ops_per_item;             /* weighted operations per iteration (for runtime GPU domain pricing) */
	uint64_t kernel_key;               /* ctil_gpu_kernel_key of the loop's SPIR-V blob, or 0 */
	uint8_t gpu_eligible;              /* 1 when the loop has a GPU kernel blob eligible for runtime offload */
	uint8_t needs_int64;               /* 1 when the loop's kernel requires shaderInt64 */
};

/* the compiler, its version, flags and runtime headers that make an engine's C into code, in hex
 * (tools/ctil/CMakeLists.txt); empty where the build does not say: %ENGINE-DIGEST then names nothing */
#ifndef CTIL_ENGINE_BUILD
#define CTIL_ENGINE_BUILD ""
#endif

struct ctil_engine {
	const char *name;   /* as (%engine 'name) names it, in upper case */
	const char *file;   /* the file of its entries, without its directory */
	const char *sha256; /* that file's bytes, in hex */
	const char *c_sha256; /* the C lowered from it (up to this table), in hex */
	const char *build;    /* CTIL_ENGINE_BUILD: what compiled that C */
	int n;
	const struct ctil_engine_entry *entries;
	const struct ctil_loop_prices *loops; /* lowered with a calibration (--gpu-cal): its loops' tables, else none */
	int nloops;
};

/* the prover's solver as its C lowered with serial loops names itself (cmake/ctilid.cmake): the plans of its loops, priced
 * for the build's CPU, change no answer, so they are not in the name; empty in ctil's first stage, which has no engine */
extern const char ctil_solver_id[];

/* a signed argument from its 64-bit two's complement, without C's implementation-defined conversion */
static inline int64_t ctil_engine_signed(uint64_t x)
{
	return x <= (uint64_t)INT64_MAX ? (int64_t)x : -(int64_t)(~x) - 1;
}

/* the engines this ctil was built with, ended by a null (stage 1: none; docs/ctil.md, "Engines") */
extern const struct ctil_engine *const ctil_engines[];

/* an engine's lowered code traps (ctilrt.h's <prefix>_trap): the evaluation that called it stops with an
 * error */
#if defined(__GNUC__)
__attribute__((noreturn))
#endif
void ctil_engine_trap(const char *engine, const char *what, const char *where);

/* an engine's loop of the workers plan (lower.c's lw_independent): its iterations on ctil's pool
 * (pool.c); CTIL_PAR_WORKER() the number of the worker that runs the caller. A trap in an iteration
 * ends it (ctil_engine_pool_trap does not return there; elsewhere it gives 0), and the loop's caller
 * signals it when the workers are back */
void ctil_engine_par_for(void (*fn)(void *ctx, uint32_t i), void *ctx, uint32_t n);
uint32_t ctil_engine_par_worker(void);
int ctil_engine_pool_trap(const char *engine, const char *what, const char *where);
#define CTIL_PAR_FOR(fn, ctx, n) ctil_engine_par_for((fn), (ctx), (n))
#define CTIL_PAR_WORKER() ctil_engine_par_worker()
#define CTIL_GPU_FOR(fn, ctx, n, gl, gp, cp)                                                               \
	do {                                                                                               \
		(void)(gl);                                                                                \
		(void)(gp);                                                                                \
		(void)(cp);                                                                                \
		ctil_engine_par_for((fn), (ctx), (n));                                                     \
	} while (0)
#define CTIL_GPU_FOR_KERNEL(fn, ctx, n, kdesc, gl, gp, cp)                                                 \
	ctil_gpu_for((fn), (ctx), (n), (kdesc), (gl), (gp), (cp))
#define CTIL_PASSPLAN_PICK(n, kdesc, cs, ws, wp, wa)                                                       \
	ctil_passplan_pick((n), (kdesc), (cs), (ws), (wp), (wa))

#endif
