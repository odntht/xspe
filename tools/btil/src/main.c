/* ctil driver.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 *   ctil --read FILE...            print every form read (reader tests)
 *   ctil --gpu-calibrate FILE      this machine's GPU slots as gpudisp.c's probes measured them, for --gpu-cal
 *   ctil --eval [--cache DIR [--cache-max MIB] [--cache-verify]] [-P PRELUDE] FILE...
 *                                    load the CL prelude, then evaluate the
 *                                    files (evaluator tests: golden output)
 *   ctil --emit OUT.c [--cache DIR [--cache-max MIB] [--cache-verify]] [-P PRELUDE] [-R RESOLUTES]
 *              [--prefix NAME] [--engine ENGINE] FILE...
 *                                    evaluate the files, then lower every
 *                                    function reachable from the entries
 *                                    (define-entry) to C99; RESOLUTES is a
 *                                    comma-separated list (default unix,
 *                                    none with --engine);
 *                                    NAME_ starts every C name the code
 *                                    shares with the resolutes (default kit);
 *                                    ENGINE: the entries of that engine
 *                                    instead (define-engine-entry), with
 *                                    their table for ctil's evaluator
 *                                    (engine.h, docs/ctil.md "Engines")
 *
 *   @FILE                          read whitespace-separated arguments from
 *                                    FILE (single/double quotes kept, @FILE
 *                                    may nest up to 8 levels)
 *
 * Interleaved with FILE... (positional, in load order; also allowed inside @FILE):
 *   --package-alias FROM=TO        alias package FROM to TO (case-insensitive, uppercased) for subsequent files
 *   --package-alias FROM=          clear the alias for FROM for subsequent files
 *   --package-alias-clear          clear all active package aliases for subsequent files
 *
 * Options of every mode, before it or after it (take_options; ctil reads no environment variable):
 *   --workers N        the most worker processes of a WORKER-MAP (1, the default: none)
 *   --set NAME=VALUE   a setting the Lisp reads with (%SETTING "NAME"); part of a kept run's key
 *   --time             each file's and the lowering's wall time on stderr when ctil ends
 *   --gc-stats         each collection on stderr;  --gc-stress N  a collection every N allocations
 *   --independent P    the plans an independent loop may have: serial, workers, lanes, gpu or all (default)
 *   --indep-debug      each independent loop's checks;  --plan-debug  each one's facts and plan
 *   --recognise        a DOTIMES proved independent from its accesses is planned as one (recog.inc)
 *   --multi-target     emit machine-independent CPU+GPU blobs with dynamic runtime passplan (default off)
 *   --gpu-plan         calibrate CPU/GPU probes for plancore +PLNK-GPU+ dispatch (default off: CPU)
 *   --gpu-cal FILE     the same, from FILE's measures (ctil --gpu-calibrate FILE writes them), not this run's
 *   --gpu-backends L   the back ends that may open a GPU: all, none, or a list of vk,amdgpu,amdgpu_gfx9,d3dkmt_nv
 *                      (default: the build's XSPE_CTIL_GPU_BACKENDS)
 *   --gpu-stats        what a GPU did for ctil and for each worker, said at each one's end
 *   --profile FILE     the Lisp functions' CPU time, sampled in ctil and its workers, to FILE (prof.c)
 *   --profile-us N     the interval of its samples that ctil asks, microseconds (1000)
 *
 * --cache DIR: a run with the same inputs as one DIR keeps takes its output from there and evaluates
 * nothing; another is kept there when it ends well (runcache.c). --cache-max MIB: the most DIR's results
 * may take (0, the default: no limit). --cache-verify: a run that DIR keeps is run again, the run cache and the
 * plan-search cache unread, and what it gives is held to what DIR keeps (exit 1 when it differs, 3 when DIR keeps
 * no run of these inputs); nothing is kept. Every option of every mode but --workers, --time, --profile,
 * --profile-us and --set is an input of a kept run's key as it was given; --set is one when the Lisp reads it.
 */
#include "lisp.h"
#include "lower.h"
#include "gpudisp.h"
#include "gpuback.h"

#include <ctype.h>
#include <stdlib.h>
#include <string.h>

void lisp_init_symbols(void);
extern const char *ctil_prefix;
void eval_prims_init(void);

static void usage(void)
{
	fputs("usage: ctil --read FILE...\n"
	      "       ctil --gpu-calibrate FILE\n"
	      "       ctil --eval [--cache DIR [--cache-max MIB] [--cache-verify]] [-P PRELUDE] FILE...\n"
	      "       ctil --check [--cache DIR [--cache-max MIB] [--cache-verify]] [-P PRELUDE] FILE...\n"
	      "       ctil --emit OUT.c [--cache DIR [--cache-max MIB] [--cache-verify]] [-P PRELUDE] [-R RESOLUTES]\n"
	      "                         [--prefix NAME] [--engine ENGINE] FILE...\n"
	      "       ctil --cbc|--cbc-native -o OUT.cbc [--cache DIR [--cache-max MIB] [--cache-verify]] [-P PRELUDE]\n"
	      "                              [-R RESOLUTES] [--prefix NAME] FILE...\n"
	      "       @FILE reads whitespace-separated arguments from FILE (quotes kept)\n"
	      "  interleaved with FILE...: --package-alias FROM=TO, --package-alias FROM=, --package-alias-clear\n"
	      "  options of every mode: --workers N, --set NAME=VALUE, --time, --gc-stats, --gc-stress N,\n"
	      "                         --independent serial|workers|lanes|gpu|all, --indep-debug, --plan-debug,\n"
	      "                         --recognise, --multi-target, --gpu-plan, --gpu-cal FILE, --profile FILE [--profile-us N],\n"
	      "                         --gpu-backends all|none|LIST (vk,amdgpu,amdgpu_gfx9,d3dkmt_nv), --gpu-stats\n",
	      stderr);
	exit(2);
}

typedef struct {
	char **v;
	int n, cap;
} rsp_vec;

static rsp_vec rsp_owned;

static void rsp_free(void)
{
	int i;
	for (i = 0; i < rsp_owned.n; i++)
		free(rsp_owned.v[i]);
	free(rsp_owned.v);
	rsp_owned.v = NULL;
	rsp_owned.n = rsp_owned.cap = 0;
}

static void rsp_push(rsp_vec *out, char *s)
{
	if (out->n == out->cap) {
		int cap = out->cap ? out->cap * 2 : 32;
		char **v = realloc(out->v, (size_t)cap * sizeof *v);
		if (!v) {
			fputs("ctil: out of memory reading response file\n", stderr);
			exit(1);
		}
		out->v = v;
		out->cap = cap;
	}
	out->v[out->n++] = s;
}

static int rsp_space(unsigned char c)
{
	return c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\v' || c == '\f';
}

/* read a whole @FILE into one buffer and register it for cleanup on exit */
static char *rsp_slurp(const char *path)
{
	FILE *f = fopen(path, "rb");
	char *buf = NULL;
	size_t len = 0, cap = 0;
	if (!f) {
		fprintf(stderr, "ctil: cannot open response file %s\n", path);
		exit(1);
	}
	for (;;) {
		size_t got;
		if (len + 4096 + 1 > cap) {
			size_t ncap = cap ? cap * 2 : 8192;
			char *nbuf;
			while (ncap < len + 4096 + 1)
				ncap *= 2;
			nbuf = realloc(buf, ncap);
			if (!nbuf) {
				free(buf);
				fclose(f);
				fprintf(stderr, "ctil: out of memory reading response file %s\n", path);
				exit(1);
			}
			buf = nbuf;
			cap = ncap;
		}
		got = fread(buf + len, 1, 4096, f);
		len += got;
		if (got < 4096)
			break;
	}
	if (ferror(f)) {
		free(buf);
		fclose(f);
		fprintf(stderr, "ctil: error reading response file %s\n", path);
		exit(1);
	}
	fclose(f);
	if (!buf) {
		buf = malloc(1);
		if (!buf) {
			fputs("ctil: out of memory reading response file\n", stderr);
			exit(1);
		}
	}
	buf[len] = '\0';
	rsp_push(&rsp_owned, buf);
	return buf;
}

/* expand @FILE into out; quotes (' and ") keep whitespace without altering backslashes */
static void rsp_expand_file(rsp_vec *out, const char *path, int depth)
{
	char *buf, *p;
	if (!*path) {
		fputs("ctil: empty response file '@'\n", stderr);
		exit(2);
	}
	if (depth >= 8) {
		fprintf(stderr, "ctil: response files nested past 8: %s\n", path);
		exit(2);
	}
	buf = rsp_slurp(path);
	p = buf;
	if ((unsigned char)p[0] == 0xEF && (unsigned char)p[1] == 0xBB && (unsigned char)p[2] == 0xBF)
		p += 3;
	while (*p) {
		char *tok, *w;
		char q = 0;
		while (*p && rsp_space((unsigned char)*p))
			p++;
		if (!*p)
			break;
		tok = w = p;
		while (*p) {
			if (!q) {
				if (rsp_space((unsigned char)*p)) {
					p++;
					break;
				}
				if (*p == '"' || *p == '\'')
					q = *p++;
				else
					*w++ = *p++;
			} else {
				if (*p == q) {
					p++;
					q = 0;
				} else
					*w++ = *p++;
			}
		}
		if (q) {
			fprintf(stderr, "ctil: unterminated quote in response file %s\n", path);
			exit(2);
		}
		*w = '\0';
		if (tok[0] == '@')
			rsp_expand_file(out, tok + 1, depth + 1);
		else
			rsp_push(out, tok);
	}
}

/* expand any @FILE arguments after worker_boot keeps the compact command line for Windows child workers */
static void expand_rsp(int *argcp, char ***argvp)
{
	int i, argc = *argcp;
	char **argv = *argvp;
	rsp_vec out = { NULL, 0, 0 };
	for (i = 1; i < argc; i++)
		if (argv[i][0] == '@')
			break;
	if (i == argc)
		return;
	atexit(rsp_free);
	rsp_push(&out, argv[0]);
	for (i = 1; i < argc; i++) {
		if (argv[i][0] == '@')
			rsp_expand_file(&out, argv[i] + 1, 0);
		else
			rsp_push(&out, argv[i]);
	}
	rsp_push(&out, NULL);
	*argcp = out.n - 1;
	*argvp = out.v;
	rsp_push(&rsp_owned, (char *)out.v);
}

/* --cache-max's MiB: a whole number from 0 */
static long cache_max_arg(const char *a)
{
	char *end;
	long n = strtol(a, &end, 10);
	if (!*a || *end || n < 0 || n > 1L << 30) {
		fprintf(stderr, "ctil: --cache-max %s is not a count of MiB from 0 to %ld (0: no limit)\n", a, 1L << 30);
		exit(2);
	}
	return n;
}

/* the files a run loads, in order: the prelude, the symbols' file, then FILES; and whether a kept run with
 * the same inputs gave this run's output already (runcache.c) */
static int run_taken(const char *cache, long cache_max, const char *mode, const char *out, const char *res,
		     const char *prefix, const char *prelude, int nfiles, char **files)
{
	char **all;
	int taken, k;
	if (!cache)
		return 0;
	all = malloc((size_t)(nfiles + 3) * sizeof *all);
	if (!all) {
		fprintf(stderr, "ctil: --cache %s: no memory for the list of %d files\n", cache, nfiles + 3);
		exit(1);
	}
	all[0] = (char *)prelude, all[1] = (char *)ctil_lisp_paths[1];
	for (k = 0; k < nfiles; k++)
		all[2 + k] = files[k];
	/* --gpu-cal's file: its measures are the plans' (lower.c) */
	if (ctil_opt.gpu_cal)
		all[2 + nfiles++] = (char *)ctil_opt.gpu_cal;
	taken = runcache_take(cache, cache_max, mode, out, res, prefix, nfiles + 2, all);
	free(all);
	return taken;
}

/* --cache-verify checks a kept run against this one: there is none without --cache, nor with --profile (a run
 * with a profile keeps nothing and takes nothing) */
static void verify_needs(const char *cache)
{
	if (!ctil_cache_verify)
		return;
	if (!cache) {
		fputs("ctil: --cache-verify checks the run cache's result of this run: give --cache DIR\n", stderr);
		exit(2);
	}
	if (ctil_opt.profile) {
		fprintf(stderr, "ctil: --cache-verify with --profile %s: a run with a profile uses no run cache\n",
			ctil_opt.profile);
		exit(2);
	}
}

/* a file ctil was started with: its bytes are in the run's key, not among what the Lisp read besides */
static void load_started_with(const char *path)
{
	runcache_static_load();
	load_file(path);
}

enum load_step_kind {
	STEP_FILE,
	STEP_ALIAS_SET,
	STEP_ALIAS_CLEAR_ONE,
	STEP_ALIAS_CLEAR_ALL
};

struct load_step {
	enum load_step_kind kind;
	const char *path;
	char *from;
	char *to;
};

struct load_plan {
	struct load_step *steps;
	int nsteps;
	char **files;
	int nfiles;
	char *alias_key;
};

static char *dup_upper_n(const char *s, size_t n)
{
	size_t i;
	char *r = malloc(n + 1);
	if (!r) {
		fputs("ctil: out of memory parsing --package-alias\n", stderr);
		exit(1);
	}
	for (i = 0; i < n; i++)
		r[i] = (char)toupper((unsigned char)s[i]);
	r[n] = '\0';
	return r;
}

static void key_buf_append(char **buf, size_t *len, size_t *cap, const char *s)
{
	size_t sl = strlen(s);
	if (*len + sl + 1 > *cap) {
		size_t ncap = *cap ? *cap * 2 : 128;
		char *nb;
		while (ncap < *len + sl + 1)
			ncap *= 2;
		nb = realloc(*buf, ncap);
		if (!nb) {
			fputs("ctil: out of memory building alias key\n", stderr);
			exit(1);
		}
		*buf = nb;
		*cap = ncap;
	}
	memcpy(*buf + *len, s, sl + 1);
	*len += sl;
}

static struct load_plan parse_load_plan(int nargv, char **args)
{
	struct load_plan plan = { NULL, 0, NULL, 0, NULL };
	size_t klen = 0, kcap = 0;
	int k;
	if (nargv > 0) {
		plan.steps = calloc((size_t)nargv, sizeof *plan.steps);
		plan.files = calloc((size_t)nargv, sizeof *plan.files);
		if (!plan.steps || !plan.files) {
			fputs("ctil: out of memory for load plan\n", stderr);
			exit(1);
		}
	}
	for (k = 0; k < nargv; k++) {
		if (!strcmp(args[k], "--package-alias-clear")) {
			char line[64];
			plan.steps[plan.nsteps++].kind = STEP_ALIAS_CLEAR_ALL;
			snprintf(line, sizeof line, "--package-alias-clear\t%d\n", plan.nfiles);
			key_buf_append(&plan.alias_key, &klen, &kcap, line);
		} else if (!strcmp(args[k], "--package-alias")) {
			const char *v, *eq;
			char *from, *to, *line;
			if (k + 1 >= nargv) {
				fputs("ctil: --package-alias requires FROM=TO (or FROM= to clear)\n", stderr);
				exit(2);
			}
			v = args[++k];
			eq = strchr(v, '=');
			if (!eq || eq == v || strchr(eq + 1, '=') != NULL) {
				fprintf(stderr, "ctil: --package-alias %s is not FROM=TO (or FROM= to clear)\n", v);
				exit(2);
			}
			from = dup_upper_n(v, (size_t)(eq - v));
			to = dup_upper_n(eq + 1, strlen(eq + 1));
			line = malloc(strlen(from) + strlen(to) + 48);
			if (!line) {
				fputs("ctil: out of memory building alias key\n", stderr);
				exit(1);
			}
			if (to[0] == '\0') {
				free(to);
				plan.steps[plan.nsteps].kind = STEP_ALIAS_CLEAR_ONE;
				plan.steps[plan.nsteps].from = from;
				plan.nsteps++;
				sprintf(line, "--package-alias\t%d\t%s=\n", plan.nfiles, from);
			} else {
				plan.steps[plan.nsteps].kind = STEP_ALIAS_SET;
				plan.steps[plan.nsteps].from = from;
				plan.steps[plan.nsteps].to = to;
				plan.nsteps++;
				sprintf(line, "--package-alias\t%d\t%s=%s\n", plan.nfiles, from, to);
			}
			key_buf_append(&plan.alias_key, &klen, &kcap, line);
			free(line);
		} else {
			plan.steps[plan.nsteps].kind = STEP_FILE;
			plan.steps[plan.nsteps].path = args[k];
			plan.nsteps++;
			plan.files[plan.nfiles++] = args[k];
		}
	}
	return plan;
}

static void exec_load_plan(const struct load_plan *plan)
{
	int k;
	for (k = 0; k < plan->nsteps; k++) {
		const struct load_step *st = &plan->steps[k];
		switch (st->kind) {
		case STEP_FILE:
			load_started_with(st->path);
			break;
		case STEP_ALIAS_SET:
			pkg_alias_set(st->from, st->to);
			ctil_note_input("pkg-alias", st->from, strlen(st->from), st->to, strlen(st->to));
			break;
		case STEP_ALIAS_CLEAR_ONE:
			pkg_alias_unset(st->from);
			ctil_note_input("pkg-alias", st->from, strlen(st->from), "", 0);
			break;
		case STEP_ALIAS_CLEAR_ALL:
			pkg_alias_clear();
			ctil_note_input("pkg-alias-clear", "", 0, "", 0);
			break;
		}
	}
}

static void free_load_plan(struct load_plan *plan)
{
	int k;
	for (k = 0; k < plan->nsteps; k++) {
		free(plan->steps[k].from);
		free(plan->steps[k].to);
	}
	free(plan->steps);
	free(plan->files);
	free(plan->alias_key);
	plan->steps = NULL;
	plan->files = NULL;
	plan->alias_key = NULL;
	plan->nsteps = plan->nfiles = 0;
}

static void append_keyed(const char *extra)
{
	size_t cur, add;
	char *nb;
	if (!extra || !*extra)
		return;
	cur = ctil_opt.keyed ? strlen(ctil_opt.keyed) : 0;
	add = strlen(extra);
	nb = realloc(ctil_opt.keyed, cur + add + 1);
	if (!nb) {
		fputs("ctil: no memory for the options\n", stderr);
		exit(1);
	}
	memcpy(nb + cur, extra, add + 1);
	ctil_opt.keyed = nb;
}

struct ctil_opts ctil_opt = {.workers = 1};
int ctil_cache_verify;

/* The options of take_options that are no input of a kept run's key as they were given (runcache.c): the ones
 * whose value a run's output does not show (--workers: the output is the same with any count; --time and the
 * profile: on stderr after the run is kept, or with no cache), and --set, which is an input each time the Lisp
 * reads it (%SETTING), not before. Every other option is an input with its last value, the options in one order:
 * an option added to take_options is part of the key until it is put here */
static const char *const unkeyed_options[] = {"--workers", "--time", "--profile", "--profile-us", "--set", NULL};

/* the options of the key, "OPTION TAB VALUE" each: an option given again replaces its line, as its value does */
static char **keyed_lines;
static int nkeyed;

/* option A (with its value V, or NULL) among the key's options unless it is one of unkeyed_options */
static void key_option(const char *a, const char *v)
{
	char *line;
	int k;
	for (k = 0; unkeyed_options[k]; k++)
		if (!strcmp(a, unkeyed_options[k]))
			return;
	line = malloc(strlen(a) + (v ? strlen(v) : 0) + 3);
	if (!line || !(keyed_lines = realloc(keyed_lines, (size_t)(nkeyed + 1) * sizeof *keyed_lines))) {
		fprintf(stderr, "ctil: no memory for the option %s\n", a);
		exit(1);
	}
	sprintf(line, "%s\t%s\n", a, v ? v : "");
	for (k = 0; k < nkeyed; k++)
		if (!strncmp(keyed_lines[k], line, strlen(a) + 1)) {
			free(keyed_lines[k]);
			keyed_lines[k] = line;
			return;
		}
	keyed_lines[nkeyed++] = line;
}

static int line_cmp(const void *x, const void *y) { return strcmp(*(char *const *)x, *(char *const *)y); }

/* ctil_opt.keyed: the key's options in one order, whatever the order they were given in */
static void key_options_end(void)
{
	size_t n = 1;
	int k;
	if (!nkeyed)
		return;
	qsort(keyed_lines, (size_t)nkeyed, sizeof *keyed_lines, line_cmp);
	for (k = 0; k < nkeyed; k++)
		n += strlen(keyed_lines[k]);
	if (!(ctil_opt.keyed = malloc(n))) {
		fputs("ctil: no memory for the options\n", stderr);
		exit(1);
	}
	ctil_opt.keyed[0] = 0;
	for (k = 0; k < nkeyed; k++)
		strcat(ctil_opt.keyed, keyed_lines[k]);
}

const char *ctil_setting(const char *name)
{
	int k;
	for (k = 0; k < ctil_opt.nsets; k++)
		if (strlen(name) == ctil_opt.set_name_len[k] && !strncmp(ctil_opt.set_name[k], name, ctil_opt.set_name_len[k]))
			return ctil_opt.set_value[k];
	return NULL;
}

static long opt_count(const char *opt, const char *a, long lo, long hi)
{
	char *end;
	long n = strtol(a, &end, 10);
	if (!*a || *end || n < lo || n > hi) {
		fprintf(stderr, "ctil: %s %s is not a count from %ld to %ld\n", opt, a, lo, hi);
		exit(2);
	}
	return n;
}

/* the options of every mode (ctil_opt), taken out of ARGV wherever they are, before the mode or after it
 * (a response file of the build's options comes first: ctil @ctil.rsp --eval ...); the rest stay in their
 * order. A later --set of a name replaces the earlier */
static void take_options(int *argc, char **argv)
{
	int i, o = 1;
	for (i = 1; i < *argc; i++) {
		const char *a = argv[i], *v = i + 1 < *argc ? argv[i + 1] : NULL;
		int at = i;
		if (!strcmp(a, "--time"))
			ctil_time_on = 1;
		else if (!strcmp(a, "--gc-stats"))
			ctil_opt.gc_stats = 1;
		else if (!strcmp(a, "--indep-debug"))
			ctil_opt.indep_debug = 1;
		else if (!strcmp(a, "--recognise"))
			ctil_opt.recognise = 1;
		else if (!strcmp(a, "--multi-target"))
			ctil_opt.multi_target = 1;
		else if (!strcmp(a, "--plan-debug"))
			ctil_opt.plan_debug = 1;
		else if (!strcmp(a, "--gpu-plan"))
			ctil_opt.gpu_plan = 1;
		else if (v && !strcmp(a, "--gpu-cal"))
			ctil_opt.gpu_plan = 1, ctil_opt.gpu_cal = v, i++;
		else if (v && !strcmp(a, "--gpu-backends")) {
			char bad[64];
			if (!ctil_gpu_backends(v, bad, sizeof bad)) {
				fprintf(stderr, "ctil: --gpu-backends %s: '%s' is none of %s\n", v, bad, CTIL_GPU_BACKENDS_KNOWN);
				exit(2);
			}
			i++;
		} else if (!strcmp(a, "--gpu-stats"))
			ctil_gpu_stats_on();
		else if (v && !strcmp(a, "--profile"))
			ctil_opt.profile = v, i++;
		else if (v && !strcmp(a, "--profile-us"))
			ctil_opt.profile_us = opt_count(a, v, 100, 1000000), i++;
		else if (v && !strcmp(a, "--workers"))
			ctil_opt.workers = opt_count(a, v, 1, 256), i++;
		else if (v && !strcmp(a, "--emit-parts"))
			ctil_opt.emit_parts = opt_count(a, v, 1, 64), i++;
		else if (v && !strcmp(a, "--gc-stress"))
			ctil_opt.gc_stress = opt_count(a, v, 0, 0x7FFFFFFFL), i++;
		else if (v && !strcmp(a, "--independent")) {
			if (strcmp(v, "serial") && strcmp(v, "workers") && strcmp(v, "lanes") &&
			    strcmp(v, "gpu") && strcmp(v, "all")) {
				fprintf(stderr, "ctil: --independent %s is not one of serial, workers, lanes, gpu, all\n", v);
				exit(2);
			}
			ctil_opt.independent = v, i++;
		} else if (v && !strcmp(a, "--set")) {
			const char *eq = strchr(v, '=');
			int k;
			if (!eq || eq == v) {
				fprintf(stderr, "ctil: --set %s is not NAME=VALUE\n", v);
				exit(2);
			}
			for (k = 0; k < ctil_opt.nsets; k++)
				if (ctil_opt.set_name_len[k] == (size_t)(eq - v) && !strncmp(ctil_opt.set_name[k], v, (size_t)(eq - v)))
					break;
			if (k == CTIL_SETS_MAX) {
				fprintf(stderr, "ctil: more than %d --set\n", CTIL_SETS_MAX);
				exit(2);
			}
			ctil_opt.set_name[k] = v, ctil_opt.set_name_len[k] = (size_t)(eq - v), ctil_opt.set_value[k] = eq + 1;
			if (k == ctil_opt.nsets)
				ctil_opt.nsets++;
			i++;
		} else {
			argv[o++] = argv[i];
			continue;
		}
		key_option(a, i > at ? argv[i] : NULL);
	}
	key_options_end();
	argv[o] = NULL;
	*argc = o;
}

/* the run, after main has made the command line: argc and argv do not change after the setjmp of an error */
static int run(int argc, char **argv)
{
	int i;
	jmp_buf top;
	gc_init(&top);
	if (ctil_opt.profile && !worker_is_child())
		prof_start(ctil_opt.profile, ctil_opt.profile_us ? ctil_opt.profile_us : 1000);
	lisp_init_symbols();
	add_feature(":CTIL");
	ctil_err_jmp = &top;
	if (CTIL_SETJMP(top)) {
		worker_fail(ctil_err_msg); /* in a worker: the message to ctil, and the worker ends */
		fprintf(stderr, "ctil: %s\n", ctil_err_msg);
		return 1;
	}
	if (!strcmp(argv[1], "--gpu-calibrate")) {
		if (argc != 3)
			usage();
		return ctil_gpu_calibrate(argv[2]);
	}
	if (!strcmp(argv[1], "--read")) {
		struct load_plan plan = parse_load_plan(argc - 2, argv + 2);
		int k;
		SYM_VALUE(intern("*PACKAGE*")) = pkg_user->obj;
		for (k = 0; k < plan.nsteps; k++) {
			const struct load_step *st = &plan.steps[k];
			if (st->kind == STEP_ALIAS_SET)
				pkg_alias_set(st->from, st->to);
			else if (st->kind == STEP_ALIAS_CLEAR_ONE)
				pkg_alias_unset(st->from);
			else if (st->kind == STEP_ALIAS_CLEAR_ALL)
				pkg_alias_clear();
			else {
				L forms = read_file(st->path);
				for (; CONSP(forms); forms = CDR(forms)) {
					prin1(stdout, CAR(forms));
					putchar('\n');
				}
			}
		}
		free_load_plan(&plan);
		return 0;
	}
	if (!strcmp(argv[1], "--eval") || !strcmp(argv[1], "--check")) {
		int do_check = !strcmp(argv[1], "--check");
		const char *prelude = ctil_lisp_paths[0], *cache = NULL;
		long cache_max = 0;
		struct load_plan plan;
		i = 2;
		for (;;) {
			if (i + 1 < argc && !strcmp(argv[i], "--cache")) {
				cache = argv[i + 1];
				i += 2;
			} else if (i < argc && !strcmp(argv[i], "--cache-verify")) {
				ctil_cache_verify = 1;
				i++;
			} else if (i + 1 < argc && !strcmp(argv[i], "--cache-max")) {
				cache_max = cache_max_arg(argv[i + 1]);
				i += 2;
			} else if (i + 1 < argc && !strcmp(argv[i], "-P")) {
				prelude = argv[i + 1];
				i += 2;
			} else
				break;
		}
		plan = parse_load_plan(argc - i, argv + i);
		append_keyed(plan.alias_key);
		verify_needs(cache);
		if (!worker_is_child() && !ctil_opt.profile &&
		    run_taken(cache, cache_max, do_check ? "check" : "eval", NULL, "", "", prelude, plan.nfiles,
			      plan.files)) {
			free_load_plan(&plan);
			return 0;
		}
		eval_init();
		builtins_init();
		digest_init();
		engine_init();
		worker_init();
		eval_prims_init();
		lower_init();
		if (ctil_opt.gpu_cal && !ctil_gpu_load_cal(ctil_opt.gpu_cal))
			ctil_error(ABSENT, "--gpu-cal %s: cannot read calibration", ctil_opt.gpu_cal);
		load_started_with(prelude);
		load_started_with(ctil_lisp_paths[1]);
		SYM_VALUE(intern("*PACKAGE*")) = pkg_user->obj;
		exec_load_plan(&plan);
		free_load_plan(&plan);
		fflush(stdout);
		if (do_check) {
			uint64_t t0 = ctil_time_on ? ctil_now_us() : 0;
			lower_program(NULL, "", NULL);
			if (ctil_time_on)
				ctil_time_note("check", "<check>", ctil_now_us() - t0);
		}
		if (!worker_is_child())
			runcache_keep();
		if (!worker_is_child()) {
			ctil_time_report();
			prof_report();
		}
		return 0;
	}
	if (!strcmp(argv[1], "--emit") && argc >= 3) {
		const char *prelude = ctil_lisp_paths[0], *res = NULL, *outp = argv[2], *cache = NULL, *engine = NULL;
		long cache_max = 0;
		struct load_plan plan;
		FILE *out;
		i = 3;
		for (;;) {
			if (i + 1 < argc && !strcmp(argv[i], "--cache")) {
				cache = argv[i + 1];
				i += 2;
			} else if (i < argc && !strcmp(argv[i], "--cache-verify")) {
				ctil_cache_verify = 1;
				i++;
			} else if (i + 1 < argc && !strcmp(argv[i], "--cache-max")) {
				cache_max = cache_max_arg(argv[i + 1]);
				i += 2;
			} else if (i + 1 < argc && !strcmp(argv[i], "-P")) {
				prelude = argv[i + 1];
				i += 2;
			} else if (i + 1 < argc && !strcmp(argv[i], "-R")) {
				res = argv[i + 1];
				i += 2;
			} else if (i + 1 < argc && !strcmp(argv[i], "--prefix")) {
				const char *p = argv[i + 1];
				if (!*p || isdigit((unsigned char)*p))
					usage();
				for (; *p; p++)
					if (!isalnum((unsigned char)*p) && *p != '_')
						usage();
				ctil_prefix = argv[i + 1];
				i += 2;
			} else if (i + 1 < argc && !strcmp(argv[i], "--engine")) {
				engine = argv[i + 1];
				i += 2;
			} else if (i + 1 < argc && !strcmp(argv[i], "--emit-host-h")) {
				ctil_opt.emit_host_h = argv[i + 1];
				i += 2;
			} else
				break;
		}
		if (!res)
			res = engine ? "" : "unix"; /* an engine runs inside ctil: no resolute */
		if (engine && ctil_opt.emit_parts > 1) {
			fprintf(stderr, "ctil: --emit-parts %ld cannot be used with --engine %s\n", ctil_opt.emit_parts, engine);
			return 2;
		}
		plan = parse_load_plan(argc - i, argv + i);
		append_keyed(plan.alias_key);
		{
			/* the engine lowered and --emit-host-h are part of the run's key */
			char mode[128];
			snprintf(mode, sizeof mode, "emit%s%.80s%s", engine ? " --engine " : "", engine ? engine : "",
				 ctil_opt.emit_host_h ? " --emit-host-h" : "");
			verify_needs(cache);
			/* --gpu-plan's plans are the probes' of this run (lower.c's plan_calibrate_gpu): no key has them, so
			 * such a run takes nothing from the cache and keeps nothing there. --gpu-cal's are its file's, one
			 * of the key's files (run_taken) */
			if (!worker_is_child() && !ctil_opt.profile && (!ctil_opt.gpu_plan || ctil_opt.gpu_cal) &&
			    run_taken(cache, cache_max, mode, outp, res, ctil_prefix, prelude, plan.nfiles, plan.files)) {
				free_load_plan(&plan);
				return 0;
			}
		}
		eval_init();
		builtins_init();
		digest_init();
		engine_init();
		worker_init();
		eval_prims_init();
		lower_init();
		if (ctil_opt.gpu_cal && !ctil_gpu_load_cal(ctil_opt.gpu_cal))
			ctil_error(ABSENT, "--gpu-cal %s: cannot read calibration", ctil_opt.gpu_cal);
		load_started_with(prelude);
		load_started_with(ctil_lisp_paths[1]);
		SYM_VALUE(intern("*PACKAGE*")) = pkg_user->obj;
		exec_load_plan(&plan);
		free_load_plan(&plan);
		fflush(stdout);
		out = fopen(worker_is_child() ? "nul" : outp, "w");
		if (!out) {
			fprintf(stderr, "ctil: cannot write %s\n", outp);
			return 1;
		}
		{
			uint64_t t0 = ctil_time_on ? ctil_now_us() : 0;
			ctil_opt.emit_out_path = worker_is_child() ? NULL : outp;
			lower_program(out, res, engine);
			ctil_opt.emit_out_path = NULL;
			if (ctil_time_on)
				ctil_time_note("lower", outp, ctil_now_us() - t0);
		}
		if (fclose(out) != 0) {
			fprintf(stderr, "ctil: cannot write %s\n", outp);
			return 1;
		}
		if (!worker_is_child())
			runcache_keep();
		if (!worker_is_child()) {
			ctil_time_report();
			prof_report();
		}
		return 0;
	}
	if ((!strcmp(argv[1], "--cbc") || !strcmp(argv[1], "--cbc-native")) && argc >= 3) {
		int native_mode = !strcmp(argv[1], "--cbc-native");
		const char *prelude = ctil_lisp_paths[0], *res = "", *outp = NULL, *cache = NULL;
		long cache_max = 0;
		struct load_plan plan;
		FILE *out;
		i = 2;
		for (;;) {
			if (i + 1 < argc && !strcmp(argv[i], "-o")) {
				outp = argv[i + 1];
				i += 2;
			} else if (i + 1 < argc && !strcmp(argv[i], "--cache")) {
				cache = argv[i + 1];
				i += 2;
			} else if (i < argc && !strcmp(argv[i], "--cache-verify")) {
				ctil_cache_verify = 1;
				i++;
			} else if (i + 1 < argc && !strcmp(argv[i], "--cache-max")) {
				cache_max = cache_max_arg(argv[i + 1]);
				i += 2;
			} else if (i + 1 < argc && !strcmp(argv[i], "-P")) {
				prelude = argv[i + 1];
				i += 2;
			} else if (i + 1 < argc && !strcmp(argv[i], "-R")) {
				res = argv[i + 1];
				i += 2;
			} else if (i + 1 < argc && !strcmp(argv[i], "--prefix")) {
				const char *p = argv[i + 1];
				if (!*p || isdigit((unsigned char)*p))
					usage();
				for (; *p; p++)
					if (!isalnum((unsigned char)*p) && *p != '_')
						usage();
				ctil_prefix = argv[i + 1];
				i += 2;
			} else
				break;
		}
		if (!outp && i + 1 < argc)
			outp = argv[i++];
		if (!outp || i >= argc)
			usage();
		plan = parse_load_plan(argc - i, argv + i);
		append_keyed(plan.alias_key);
		verify_needs(cache);
		if (!worker_is_child() && !ctil_opt.profile &&
		    run_taken(cache, cache_max, native_mode ? "cbc-native" : "cbc", outp, res, ctil_prefix, prelude,
			      plan.nfiles, plan.files)) {
			free_load_plan(&plan);
			return 0;
		}
		eval_init();
		builtins_init();
		digest_init();
		engine_init();
		worker_init();
		eval_prims_init();
		lower_init();
		load_started_with(prelude);
		load_started_with(ctil_lisp_paths[1]);
		SYM_VALUE(intern("*PACKAGE*")) = pkg_user->obj;
		exec_load_plan(&plan);
		free_load_plan(&plan);
		fflush(stdout);
		out = fopen(worker_is_child() ? "nul" : outp, "wb");
		if (!out) {
			fprintf(stderr, "ctil: cannot write %s\n", outp);
			return 1;
		}
		{
			uint64_t t0 = ctil_time_on ? ctil_now_us() : 0;
			lower_program_cbc(out, res, native_mode);
			if (ctil_time_on)
				ctil_time_note("lower-cbc", outp, ctil_now_us() - t0);
		}
		if (fclose(out) != 0) {
			fprintf(stderr, "ctil: cannot write %s\n", outp);
			return 1;
		}
		if (!worker_is_child())
			runcache_keep();
		if (!worker_is_child()) {
			ctil_time_report();
			prof_report();
		}
		return 0;
	}
	usage();
	return 2;
}

int main(int argc, char **argv)
{
	if (argc < 2)
		usage();
	ctil_argv0 = argv[0];
	worker_boot(&argc, argv);
	expand_rsp(&argc, &argv);
	if (argc < 2)
		usage();
	runcache_command(argc, argv); /* the command again, for a check of a kept run (runcache.c, "cmd" lines) */
	take_options(&argc, argv);
	if (argc < 2)
		usage();
	return run(argc, argv);
}
