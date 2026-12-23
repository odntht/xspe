/* SPDX-License-Identifier: GPL-3.0-or-later
   front.c: what xmb and the tools (cli.c) share (front.h), so that neither keeps its own copy. */
#include "port.h"
#include "front.h"
#include "mopts.h"
#include "build.h"
#include "cmk.h"
#include "mach.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/types.h>
#ifdef __DJGPP__
#include <sys/wait.h>
#endif
#include "spawn.h"
#include <unistd.h>
#if defined(__ANDROID__)
#include <dlfcn.h>
#endif
#if defined(__FreeBSD__) || defined(__DragonFly__)
#include <sys/sysctl.h>
#endif
#if defined(__APPLE__)
#include <mach-o/dyld.h>
#endif

#ifndef GUI_SRC
#define GUI_SRC ""
#endif

const char *const mode_name[3] = {"hle", "mle", "lle"};

static const AccuracyPreset accuracy_presets[3] = {
	{
		"hle",
		"Fast (HLE)",
		"Fastest for commercial games. Hooks known SDK functions and enables speed relaxations.",
		"Relaxations on: SDK hooks, direct stack, sparse page tables, async GPU",
		1,
	},
	{
		"mle",
		"Balanced (MLE)",
		"Balanced accuracy for games and homebrew. Runs the guest CPU without SDK hooks or relaxations; xspe answers OS services.",
		"Relaxations off: unrelaxed guest stack & fine page tables; OS services answered by xspe",
		0,
	},
	{
		"lle",
		"Accurate (LLE)",
		"Full-system accuracy. Models console hardware and runs original system firmware with all relaxations off. Needs system files.",
		"Relaxations off: full hardware modelled, console's own firmware & boot chain",
		0,
	},
};

const AccuracyPreset *fe_accuracy_preset(const char *mode)
{
	if (!mode)
		return NULL;
	for (int i = 0; i < 3; i++)
		if (!strcmp(accuracy_presets[i].mode, mode))
			return &accuracy_presets[i];
	return NULL;
}

int fe_accuracy_choices(const MachInfo *m, const AccuracyPreset *out[3], int *default_idx)
{
	int n = 0;
	if (!m) {
		if (default_idx)
			*default_idx = 0;
		return 0;
	}
	int def = fe_default_mode(m);
	for (int k = 0; k < m->nmodes && n < 3; k++) {
		const AccuracyPreset *p = fe_accuracy_preset(m->modes[k]);
		if (p) {
			if (out)
				out[n] = p;
			if (default_idx && k == def)
				*default_idx = n;
			n++;
		}
	}
	if (default_idx && (*default_idx < 0 || *default_idx >= n))
		*default_idx = 0;
	return n;
}

int fe_accuracy_cmake_opts(const MachInfo *m, const char *mode, char *out, size_t size)
{
	if (!m || !out || !size)
		return -1;
	if (!mode || !mode[0])
		mode = m->nmodes ? m->modes[fe_default_mode(m)] : "hle";
	int ok = 0;
	for (int k = 0; k < m->nmodes; k++)
		if (!strcmp(m->modes[k], mode))
			ok = 1;
	if (!ok)
		return -1;
	const AccuracyPreset *p = fe_accuracy_preset(mode);
	if (!p)
		return -1;
	const char *rel = p->relaxations_on ? "ON" : "OFF";
	snprintf(out, size,
		 "-DXSPE_MODE=%s -DXSPE_DIRECT_STACK=%s -DXSPE_PT_SPARSE=%s -DXSPE_GPU_THREAD=%s "
		 "-DXSPE_MEDIA_UNSAFE_DECODE=%s",
		 p->mode, rel, rel, rel, rel);
	return 0;
}

int front_accuracy_report(const char *src, const char *machine, const char *mode)
{
	MachInfo *ms = NULL;
	int n = mach_list(src, &ms);
	const MachInfo *m = NULL;
	for (int i = 0; i < n; i++)
		if (!strcmp(ms[i].name, machine)) {
			m = &ms[i];
			break;
		}
	if (!m) {
		fprintf(stderr, "accuracy: unknown machine %s\n", machine);
		free(ms);
		return 1;
	}
	const AccuracyPreset *choices[3];
	int def = 0;
	int nc = fe_accuracy_choices(m, choices, &def);
	const char *chosen = mode && mode[0] ? mode : (nc ? choices[def]->mode : "hle");
	char opts[256];
	if (fe_accuracy_cmake_opts(m, chosen, opts, sizeof opts) < 0) {
		fprintf(stderr, "accuracy: machine %s does not support mode %s\n", machine, chosen);
		free(ms);
		return 1;
	}
	const AccuracyPreset *p = fe_accuracy_preset(chosen);
	printf("machine\t%s\n", m->name);
	printf("default\t%s\n", nc ? choices[def]->mode : "hle");
	printf("modes\t");
	for (int i = 0; i < nc; i++)
		printf("%s%s", i ? "," : "", choices[i]->mode);
	printf("\n");
	printf("selected\t%s\t%s\n", p->mode, p->title);
	printf("relaxations\t%s\n", p->relaxations_on ? "on" : "off");
	printf("cmake\t%s\n", opts);
	free(ms);
	return 0;
}

/* ---- the program's own path, the build's CMAKE_COMMAND ---- */

void self_path(const char *argv0, char *out, size_t size)
{
	out[0] = 0;
#if defined(__ANDROID__)
	/* In the app this code is libmain.so in app_process (/proc/self/exe is app_process): the program that runs the
	   app's builds and options is libxspe_cli.so beside it, in the native library folder, the one folder an app
	   may run its programs from (tools/dist/dist.sh); in that program, the program itself. */
	Dl_info di;
	if (dladdr((void *)self_path, &di) && di.dli_fname && di.dli_fname[0] == '/') {
		const char *sl = strrchr(di.dli_fname, '/');
		if (!strcmp(sl, "/libmain.so"))
			snprintf(out, size, "%.*s/libxspe_cli.so", (int)(sl - di.dli_fname), di.dli_fname);
		else
			snprintf(out, size, "%s", di.dli_fname);
		return;
	}
#endif
#if defined(__FreeBSD__) || defined(__DragonFly__)
	int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PATHNAME, -1};
	size_t n = size;
	if (sysctl(mib, 4, out, &n, NULL, 0) == 0 && out[0])
		return;
#elif defined(__linux__)
	ssize_t n = readlink("/proc/self/exe", out, size - 1);
	if (n > 0) {
		out[n] = 0;
		return;
	}
#elif defined(__APPLE__)
	char tmp[PATH_MAX];
	uint32_t n = (uint32_t)sizeof tmp;
	if (_NSGetExecutablePath(tmp, &n) == 0 && realpath(tmp, out))
		return;
#endif
	if (strchr(argv0, '/')) {
		if (!realpath(argv0, out))
			snprintf(out, size, "%s", argv0);
		return;
	}
	const char *path = getenv("PATH");
	char *p = xstrdup(path ? path : "/usr/bin:/bin");
	for (char *d = strtok(p, ":"); d; d = strtok(NULL, ":")) {
		char t[PATH_MAX];
		snprintf(t, sizeof t, "%s/%s", d, argv0);
		if (!access(t, X_OK) && realpath(t, out)) {
			free(p);
			return;
		}
	}
	free(p);
	snprintf(out, size, "%s", argv0);
}

int is_tree(const char *dir)
{
	char p[PATH_MAX];
	snprintf(p, sizeof p, "%s/src/sys", dir);
	struct stat st;
	if (stat(p, &st) || !S_ISDIR(st.st_mode))
		return 0;
	snprintf(p, sizeof p, "%s/CMakeLists.txt", dir);
	return !access(p, R_OK);
}

int resolve_src_path(const char *path, char *out, size_t size)
{
	if (!path || !path[0] || !out || !size)
		return -1;
	if (realpath(path, out))
		return 0;
	if (errno != ENOENT)
		return -1;
	/* target folder does not exist yet (e.g. --src src before auto-clone): resolve its parent, which is the
	   current folder for a name alone; on Windows "sub\dir", "C:\dir" and "C:dir" too (port.h's path_split) */
	char copy[PATH_MAX], pbuf[PATH_MAX];
	snprintf(copy, sizeof copy, "%s", path);
	size_t parent, name, end = path_split(copy, GUI_PATH_DOS, &parent, &name);
	copy[end] = 0;
	if (name == end) {
		errno = ENOENT;
		return -1;
	}
	if (parent == 0) {
		if (!getcwd(pbuf, sizeof pbuf))
			return -1;
	} else {
		char dir[PATH_MAX];
		snprintf(dir, sizeof dir, "%.*s", (int)parent, copy);
		if (!realpath(dir, pbuf))
			return -1;
	}
	size_t n = strlen(pbuf);
	snprintf(out, size, "%s%s%s", pbuf, n && path_sep(pbuf[n - 1], GUI_PATH_DOS) ? "" : "/", copy + name);
	/* the '/' of realpath's paths on Windows (win/winport.c), also where getcwd gave '\' */
	for (char *c = out; GUI_PATH_DOS && *c; c++)
		if (*c == '\\')
			*c = '/';
	return 0;
}

/* the source tree when none is given: CWD or above, ./src, <exe>/src, GUI_SRC, else <exe>/src for auto-clone */
void default_src_for(const char *self, char *out, size_t size)
{
	char d[PATH_MAX], cand[PATH_MAX];
	if (getcwd(d, sizeof d)) {
		char walk[PATH_MAX];
		snprintf(walk, sizeof walk, "%s", d);
		for (;;) {
			if (is_tree(walk)) {
				snprintf(out, size, "%s", walk);
				return;
			}
			/* up one folder, never past the root ("/", or "C:\" on Windows) */
			size_t parent, name;
			path_split(walk, GUI_PATH_DOS, &parent, &name);
			if (parent == 0 || name <= path_root(walk, GUI_PATH_DOS))
				break;
			walk[parent] = 0;
		}
		snprintf(cand, sizeof cand, "%s/src", d);
		if (is_tree(cand)) {
			snprintf(out, size, "%s", cand);
			return;
		}
	}
	char exesrc[PATH_MAX] = "";
#ifndef __ANDROID__
	/* On Android /proc/self/exe is /system/bin/app_process*, never an xspe directory. */
	if (self && self[0]) {
		size_t parent, name;
		path_split(self, GUI_PATH_DOS, &parent, &name);
		if (parent > path_root(self, GUI_PATH_DOS)) {
			snprintf(exesrc, sizeof exesrc, "%.*s/src", (int)parent, self);
			if (is_tree(exesrc)) {
				snprintf(out, size, "%s", exesrc);
				return;
			}
		}
	}
#else
	(void)self;
#endif
	if (GUI_SRC[0] && is_tree(GUI_SRC)) {
		snprintf(out, size, "%s", GUI_SRC);
		return;
	}
	if (exesrc[0]) {
		snprintf(out, size, "%s", exesrc);
		return;
	}
	const char *home = getenv("HOME");
	if (home && home[0] && strcmp(home, "/")) {
		snprintf(out, size, "%s/src", home);
		return;
	}
	if (getcwd(d, sizeof d) && strcmp(d, "/"))
		snprintf(out, size, "%s/src", d);
	else
		snprintf(out, size, "src");
}

void default_src(char *out, size_t size) { default_src_for(NULL, out, size); }

void default_out(const char *src, const char *machine, const char *mode, char *out, size_t size)
{
	snprintf(out, size, "%s/build-kit/%s.%s", src, machine, mode);
}

int ncpu(void)
{
#ifdef _SC_NPROCESSORS_ONLN
	long n = sysconf(_SC_NPROCESSORS_ONLN);
	return n > 0 ? (int)n : 1;
#else
	return 1; /* DOS */
#endif
}

int is_kit(const char *dir, const char *name, char *path, size_t size)
{
	if (strcmp(name, "kit") && strncmp(name, "kit.", 4))
		return 0;
	size_t n = strlen(name);
	if (n > 2 && name[n - 2] == '.' && (name[n - 1] == 'c' || name[n - 1] == 'h'))
		return 0;
	snprintf(path, size, "%s/%s", dir, name);
	struct stat st;
	return !stat(path, &st) && S_ISREG(st.st_mode) && (st.st_mode & 0111);
}

void kit_machine(const char *path, char *out, size_t size)
{
	const char *b = strrchr(path, '/');
	b = b ? b + 1 : path;
	char m[32] = "", md[8] = "";
	if (sscanf(b, "kit.%31[^.].%*[^.].%7s", m, md) == 2) {
		snprintf(out, size, "%s %s", m, md);
		return;
	}
	char cache[PATH_MAX];
	snprintf(cache, sizeof cache, "%.*s/CMakeCache.txt", (int)(b - path - 1 > 0 ? b - path - 1 : 0), path);
	FILE *f = fopen(cache, "r");
	char line[1024];
	while (f && fgets(line, sizeof line, f)) {
		char *eq = strchr(line, '=');
		if (!eq)
			continue;
		if (!strncmp(line, "XSPE_MACHINE:", 13))
			sscanf(eq + 1, "%31s", m);
		else if (!strncmp(line, "XSPE_MODE:", 10))
			sscanf(eq + 1, "%7s", md);
	}
	if (f)
		fclose(f);
	snprintf(out, size, "%s %s", m[0] ? m : "?", md[0] ? md : "hle");
}

static void kits_in(const char *dir, char ***paths, int *n)
{
	DIR *d = opendir(dir);
	struct dirent *e;
	while (d && (e = readdir(d)) != NULL) {
		char p[PATH_MAX];
		if (!is_kit(dir, e->d_name, p, sizeof p))
			continue;
		*paths = xrealloc(*paths, (size_t)(*n + 1) * sizeof **paths);
		(*paths)[(*n)++] = xstrdup(p);
	}
	if (d)
		closedir(d);
}

static int cmp_path(const void *x, const void *y) { return strcmp(*(char *const *)x, *(char *const *)y); }

int kit_list(const char *src, char ***paths)
{
	int n = 0;
	*paths = NULL;
	DIR *d = opendir(src);
	struct dirent *e;
	while (d && (e = readdir(d)) != NULL) {
		if (strncmp(e->d_name, "build", 5))
			continue;
		char p[PATH_MAX];
		snprintf(p, sizeof p, "%s/%s", src, e->d_name);
		kits_in(p, paths, &n);
		if (!strcmp(e->d_name, "build-kit")) {
			DIR *k = opendir(p);
			struct dirent *f;
			while (k && (f = readdir(k)) != NULL) {
				if (f->d_name[0] == '.')
					continue;
				char q[PATH_MAX + 256];
				snprintf(q, sizeof q, "%s/%s", p, f->d_name);
				kits_in(q, paths, &n);
			}
			if (k)
				closedir(k);
		}
	}
	if (d)
		closedir(d);
	if (n > 1)
		qsort(*paths, (size_t)n, sizeof **paths, cmp_path);
	return n;
}

/* a child in its own process group, its stdout and stderr into the pipe it returns (-1: none started) */
#ifdef __DJGPP__
/* DOS: the child's status, as spawn_piped ran it to its end (spawn.h) */
static int dos_status;
#endif

void child_wait(Proc pid, int *st)
{
#ifdef __DJGPP__
	(void)pid;
	*st = WEXITSTATUS(dos_status);
#else
	*st = proc_wait(pid);
#endif
}

void child_kill(Proc pid)
{
#ifdef __DJGPP__
	(void)pid; /* nothing runs beside the GUI on DOS */
#else
	proc_kill(pid);
#endif
}

int spawn_piped(char *const argv[], Proc *pidp, char *err, size_t errsize)
{
#ifdef __DJGPP__
	/* DOS: no fork(): the command runs to its end now, its output into a file the caller reads as a pipe */
	char path[PATH_MAX];
	snprintf(path, sizeof path, "%s/gui-run.txt", getenv("TMPDIR") ? getenv("TMPDIR") : ".");
	dos_status = dos_run(argv, NULL, path);
	int fd = open(path, O_RDONLY);
	if (fd < 0) {
		snprintf(err, errsize, "%s: %s", path, strerror(errno));
		return -1;
	}
	*pidp = 1;
	return fd;
#else
	int fd = -1;
	*pidp = proc_start(argv, NULL, PROC_GROUP | PROC_MERGE, &fd, NULL, err, errsize);
	return *pidp ? fd : -1;
#endif
}

/* ---- without a window ---- */

int front_build(const char *self, const char *src, const char *machine, const char *mode, const char *out,
		int jobs, const char *vk, int vkset, int cfg, const char **defs, const char *optfmt)
{
	char outbuf[PATH_MAX];
	if (!mode) {
		MachInfo *ms;
		int n = mach_list(src, &ms);
		static char first[4] = "hle";
		for (int i = 0; i < n; i++)
			if (!strcmp(ms[i].name, machine))
				snprintf(first, sizeof first, "%s", ms[i].modes[0]);
		free(ms);
		mode = first;
	}
	if (!out) {
		default_out(src, machine, mode, outbuf, sizeof outbuf);
	} else {
		snprintf(outbuf, sizeof outbuf, "%s", out);
		if (!path_is_abs(out)) {
			char cwd[PATH_MAX];
			if (getcwd(cwd, sizeof cwd))
				snprintf(outbuf, sizeof outbuf, "%s/%s", cwd, out);
		}
	}
	setvbuf(stdout, NULL, _IOLBF, 0);
	BuildOpts o = {src, outbuf, machine, mode, optfmt && vkset != 1 ? NULL : vk, self, jobs > 0 ? jobs : ncpu(),
		       cfg, defs};
	return optfmt ? kit_options(&o, optfmt) : kit_build(&o);
}

int front_machine_options(const char *src, const char *machine, const char *features)
{
	char *fs = xstrdup(features), **feat = xmalloc((strlen(fs) / 2 + 2) * sizeof *feat);
	int nf = 0;
	for (char *t = strtok(fs, " ,"); t; t = strtok(NULL, " ,"))
		feat[nf++] = t[0] == ':' ? t + 1 : t;
	feat[nf] = NULL;
	MOpts mo;
	char err[512];
	int r = mopts_read(src, machine, feat, &mo, err, sizeof err);
	if (r < 0)
		fprintf(stderr, "%s\n", err);
	for (int i = 0; r == 0 && i < mo.n; i++) {
		const MOpt *o = &mo.v[i];
		printf("%s\t%s\t%s\t%s%s\n", o->name, o->kind == MO_PATH ? "path" : o->kind == MO_FLAG ? "flag" : "other",
		       o->meta, o->needs & MO_NEEDS_MLE ? "mle " : "", o->needs & MO_NEEDS_LLE ? "lle" : "");
		/* what an option of another kind is (xmb shows it): a line under it */
		if (o->shape == MO_SHAPE_DISKS)
			printf("\tdisks through %s%s\n", o->through, o->rw ? ", each -rw too, --commit" : "");
		if (o->shape == MO_SHAPE_MEM) {
			printf("\tmemory %ld..%ld MiB", o->mib_lo, o->mib_hi);
			if (o->nbank_rows)
				printf(", %d banks of %d SIMMs of %d bits:", o->nbanks, o->bank_simms, o->bank_bits);
			for (int k = 0; k < o->nbank_rows; k++) {
				printf(" %d=", o->bank_mib[k]);
				for (int b = 0; b < o->nbanks; b++)
					printf("%s%d", b ? "+" : "", o->bank_depth[k][b]);
			}
			printf("\n");
		}
		if (o->shape == MO_SHAPE_DEVICE) {
			printf("\tdevices");
			for (int k = 0; k < o->ndrv; k++)
				printf(" %s", o->drv[k].name);
			printf("\n");
		}
	}
	mopts_free(&mo);
	free(fs), free(feat);
	return r < 0;
}

typedef struct {
	const char *last_stage;
	unsigned int last_done, last_total;
} SyncPrintState;

static int front_sync_cb(void *ctx, const SyncProgress *p)
{
	SyncPrintState *st = ctx;
	int stage_changed = !st->last_stage || strcmp(st->last_stage, p->stage);
	/* throttle noisy object/checkout callbacks to keep pipe output brisk */
	if (!stage_changed && p->total > 0 && p->done < p->total && p->done - st->last_done < 32 &&
	    p->total == st->last_total)
		return 0;
	st->last_stage = p->stage;
	st->last_done = p->done;
	st->last_total = p->total;
	printf("@sync\t%s\t%u\t%u\t%lu\n", p->stage, p->done, p->total, (unsigned long)p->bytes);
	return 0;
}

static void front_branch_cb(void *ctx, const char *name)
{
	(void)ctx;
	printf("@branch\t%s\n", name);
}

int front_sync(const char *action, const char *url, const char *dir, const char *branch, int depth)
{
	setvbuf(stdout, NULL, _IOLBF, 0);
	if (!action || !action[0])
		action = "ensure";
	if (!strcmp(action, "status")) {
		char head[16] = "";
		int sup = xspe_sync_supported();
		int repo = xspe_sync_is_repo(dir);
		int tree = is_tree(dir);
		xspe_sync_head(dir, head, sizeof head);
		printf("supported\t%d\nrepo\t%d\ntree\t%d\nhead\t%s\ndir\t%s\n", sup, repo, tree, head, dir);
		return 0;
	}
	SyncPrintState ps = {NULL, 0, 0};
	SyncStatus st;
	SyncResult r;
	if (!strcmp(action, "clone"))
		r = xspe_sync_clone(url, dir, branch, depth, front_sync_cb, &ps, &st);
	else if (!strcmp(action, "update"))
		r = xspe_sync_update(dir, branch, front_sync_cb, &ps, &st);
	else if (!strcmp(action, "ensure"))
		r = xspe_sync_ensure(url, dir, branch, depth, front_sync_cb, &ps, &st);
	else if (!strcmp(action, "branches"))
		r = xspe_sync_branches(url, dir, front_branch_cb, NULL, &st);
	else {
		fprintf(stderr, "sync: unknown action '%s' (want ensure, clone, update, status, or branches)\n", action);
		return 2;
	}
	printf("@sync-done\t%d\t%s\t%s\n", (int)r, st.head, st.msg);
	if (r < 0)
		fprintf(stderr, "sync: %s\n", st.msg);
	return r < 0 ? 1 : 0;
}

/* ---- the shell (front.h): what xmb does, apart from how it looks ---- */

static const GameExt exts[] = {
	{"iso", IC_DISC, "ps2 ps3 psp gc xbox ps1"},
	{"cue", IC_DISC, "ps1"},
	{"bin", IC_DISC, "ps1 md a2600"},
	{"chd", IC_DISC, "ps1 ps2"},
	{"cso", IC_DISC, "psp"},
	{"pkg", IC_PACKAGE, "ps3 ps4 ps5"},
	{"vpk", IC_PACKAGE, "vita"},
	{"nsp", IC_PACKAGE, "nx ounce"},
	{"cia", IC_PACKAGE, "ctr"},
	{"xci", IC_CART, "nx ounce"},
	{"nes", IC_CART, "nes"},
	{"gb", IC_CART, "gb gbc"},
	{"gbc", IC_CART, "gbc"},
	{"gba", IC_CART, "gba"},
	{"nds", IC_CART, "nds"},
	{"3ds", IC_CART, "ctr"},
	{"z64", IC_CART, "n64"},
	{"n64", IC_CART, "n64"},
	{"v64", IC_CART, "n64"},
	{"md", IC_CART, "md"},
	{"gen", IC_CART, "md"},
	{"smd", IC_CART, "md"},
	{"a26", IC_CART, "a2600"},
	{"elf", IC_PROGRAM, "ps3 ps2 ps1 psp"},
	{"self", IC_PROGRAM, "ps3"},
	{"nro", IC_PROGRAM, "nx"},
	{"nso", IC_PROGRAM, "nx"},
	{"xbe", IC_PROGRAM, "xbox"},
	{"exe", IC_PROGRAM, "win32 ps1"},
	{"dol", IC_PROGRAM, "gc"},
	{"pbp", IC_PROGRAM, "psp"},
	{"jar", IC_PROGRAM, "jvm"},
	{"swf", IC_PROGRAM, "flash"},
};

const GameExt *game_ext(const char *name)
{
	const char *dot = strrchr(name, '.');
	if (!dot || dot == name || strlen(dot + 1) >= 8)
		return NULL;
	char e[8];
	size_t n = 0;
	for (const char *p = dot + 1; *p; p++)
		e[n++] = (char)tolower((unsigned char)*p);
	e[n] = 0;
	for (size_t i = 0; i < sizeof exts / sizeof *exts; i++)
		if (!strcmp(exts[i].ext, e))
			return &exts[i];
	return NULL;
}

int game_console(const char *machine)
{
	size_t n = strlen(machine);
	for (size_t i = 0; i < sizeof exts / sizeof *exts; i++)
		for (const char *h = exts[i].hint; (h = strstr(h, machine)) != NULL; h += n)
			if ((h == exts[i].hint || h[-1] == ' ') && (h[n] == ' ' || !h[n]))
				return 1;
	return 0;
}

/* ---- the words ---- */

/* the console's name for people: README.md's first heading without "the ", else its folder's name */
void fe_title(const MachInfo *m, char *out, size_t size)
{
	const char *t = m->title;
	if (!t[0] || !strncmp(t, "src/sys/", 8)) {
		size_t i = 0;
		for (; m->name[i] && i + 1 < size; i++)
			out[i] = (char)toupper((unsigned char)m->name[i]);
		out[i] = 0;
		return;
	}
	if (!strncmp(t, "the ", 4) || !strncmp(t, "The ", 4))
		t += 4;
	snprintf(out, size, "%s", t);
	out[0] = (char)toupper((unsigned char)out[0]);
	/* a heading that names its own folder, or says that it is a skeleton: "Not finished" says that */
	static const char *const tails[] = {" (src/sys/", " (a skeleton)", " (skeleton)"};
	for (size_t i = 0; i < sizeof tails / sizeof *tails; i++) {
		char *p = strstr(out, tails[i]);
		if (p)
			*p = 0;
	}
}

/* a mode in plain words: friendly accuracy label and explanation (docs/direction.md, docs/relaxations.md) */
const char *fe_mode_title(const char *m)
{
	const AccuracyPreset *p = fe_accuracy_preset(m);
	return p ? p->title : m;
}

const char *fe_mode_words(const char *m)
{
	const AccuracyPreset *p = fe_accuracy_preset(m);
	return p ? p->summary : "";
}

const char *fe_mode_relaxations(const char *m)
{
	const AccuracyPreset *p = fe_accuracy_preset(m);
	return p ? p->relaxations : "";
}

const char *fe_cc_words(int cc)
{
	return cc == CC_SYS ? "System cc" : cc == CC_XCC ? "xcc" : "Auto";
}

const char *fe_cc_key(int cc)
{
	return cc == CC_SYS ? "cc" : cc == CC_XCC ? "xcc" : NULL;
}

/* a GPU back end (XSPE_GPU, src/files.cmake's doc) in plain words */
const char *fe_gpu_words(const char *v)
{
	static const char *const w[][2] = {
		{"auto", "Automatic: the processor and every GPU of this computer"},
		{"vk", "Vulkan"},
		{"mtl", "Metal (Fele)"},
		{"dx12", "Direct3D 12 (Windows)"},
		{"vk-cuda", "Vulkan with CUDA (NVIDIA)"},
		{"cuda", "CUDA only (NVIDIA)"},
		{"vk-cuda-rop", "Vulkan, drawing in CUDA (NVIDIA)"},
		{"vk-rocm", "Vulkan with ROCm (AMD)"},
		{"rocm", "ROCm only (AMD)"},
		{"d3dkmt_nv", "NVIDIA on Windows, direct"},
		{"voodoo", "3dfx Voodoo card"},
		{"sgx", "PlayStation Vita's GPU"},
		{"pica", "Nintendo 3DS's GPU"},
		{"i915", "Intel GPU, direct"},
		{"amdgpu", "AMD GPU, direct"},
		{"sw", "No GPU: the processor draws"},
		{"adreno", "Adreno (Qualcomm), direct"},
	};
	for (size_t i = 0; i < sizeof w / sizeof *w; i++)
		if (!strcmp(w[i][0], v))
			return w[i][1];
	return v;
}

/* ---- the log ---- */

static int fe_line_kind(const char *s)
{
	if (!strncmp(s, "$ ", 2))
		return L_CMD;
	if (!strncmp(s, "== made", 7))
		return L_GOOD;
	if (!strncmp(s, "== ", 3))
		return strstr(s, "failed") || strstr(s, "stopped") ? L_ERROR : L_STATUS;
	if (!strncmp(s, "-- ", 3))
		return L_STATUS;
	if (strstr(s, "error") || strstr(s, "Error") || strstr(s, "FAILED"))
		return L_ERROR;
	if (strstr(s, "warning"))
		return L_WARN;
	return L_TEXT;
}

void fe_log_add(Fe *a, const char *s)
{
	if (a->nlog == FE_MAXLOG) {
		/* the oldest quarter goes: the file <build>/gui/log.txt keeps all of it */
		int drop = FE_MAXLOG / 4;
		for (int i = 0; i < drop; i++)
			free(a->log[i].s);
		memmove(a->log, a->log + drop, (size_t)(FE_MAXLOG - drop) * sizeof *a->log);
		a->nlog -= drop;
		a->logtop = a->logtop > drop ? a->logtop - drop : 0;
	}
	if (!a->log)
		a->log = xmalloc(FE_MAXLOG * sizeof *a->log);
	a->log[a->nlog].s = xstrdup(s);
	a->log[a->nlog].kind = (unsigned char)fe_line_kind(s);
	a->nlog++;
	if (a->logf) {
		fputs(s, a->logf);
		fputc('\n', a->logf);
	}
}

void fe_log_clear(Fe *a)
{
	for (int i = 0; i < a->nlog; i++)
		free(a->log[i].s);
	a->nlog = a->logtop = 0;
	a->follow = 1;
}

/* the build's progress from its lines: "-- " while it configures, "[n/total]" for each step */
static void fe_build_line(Fe *a, const char *s)
{
	int n, t;
	if (s[0] == '[' && sscanf(s, "[%d/%d]", &n, &t) == 2) {
		a->phase = B_STEPS, a->step = n, a->total = t;
	}
	if (s[0])
		snprintf(a->lastline, sizeof a->lastline, "%s", s);
	fe_log_add(a, s);
}

/* the children: KIND 0 the build, 1 a game, 2 the options of the CMake files */
static void fe_child_line(Fe *a, int kind, const char *s);

/* the bytes of a child as lines; 0 at the end of its output */
static int fe_child_read(Fe *a, Child *c, int kind)
{
	char buf[8192];
	ssize_t n = read(c->fd, buf, sizeof buf);
	if (n < 0 && errno == EINTR)
		return 1;
	if (n > 0) {
		for (ssize_t i = 0; i < n; i++) {
			if (buf[i] == '\n' || c->npart == (int)sizeof c->part - 1) {
				c->part[c->npart] = 0;
				fe_child_line(a, kind, c->part);
				c->npart = 0;
				if (buf[i] == '\n')
					continue;
			}
			if (buf[i] != '\r')
				c->part[c->npart++] = buf[i];
		}
		return 1;
	}
	if (c->npart) {
		c->part[c->npart] = 0;
		fe_child_line(a, kind, c->part);
		c->npart = 0;
	}
	close(c->fd);
	c->fd = -1;
	return 0;
}

/* ---- the tree: the consoles and the kits ---- */

void fe_find_kits(Fe *a)
{
	for (int i = 0; i < a->nkits; i++)
		free(a->kits[i]);
	free(a->kits);
	a->nkits = kit_list(a->src, &a->kits);
	a->kitmach = xrealloc(a->kitmach, (size_t)(a->nkits + 1) * sizeof *a->kitmach);
	for (int i = 0; i < a->nkits; i++)
		kit_machine(a->kits[i], a->kitmach[i], sizeof a->kitmach[i]);
}

/* the kit of MACHINE, in MODE when one is built for it (MODE NULL: any mode), or NULL */
const char *fe_kit_for(const Fe *a, const char *machine, const char *mode)
{
	const char *any = NULL;
	for (int i = 0; i < a->nkits; i++) {
		char m[32] = "", md[8] = "";
		sscanf(a->kitmach[i], "%31s %7s", m, md);
		if (strcmp(m, machine))
			continue;
		if (mode && !strcmp(md, mode))
			return a->kits[i];
		if (!any)
			any = a->kits[i];
	}
	return mode ? NULL : any;
}

int fe_count_ready(const Fe *a)
{
	int n = 0;
	for (int i = 0; i < a->nmach; i++)
		n += !a->machs[i].refused[0] && fe_kit_for(a, a->machs[i].name, NULL) != NULL;
	return n;
}

const char *fe_cur_mode(const Fe *a)
{
	if (a->cur < 0)
		return "hle";
	const MachInfo *m = &a->machs[a->cur];
	return m->nmodes ? m->modes[a->modei < m->nmodes ? a->modei : 0] : "hle";
}

/* the mode a console starts in: its declared default (XSPE_MACHINE_MODES[0]) */
int fe_default_mode(const MachInfo *m)
{
	(void)m;
	return 0;
}

void fe_choose(Fe *a, int i)
{
	if (i != a->cur)
		a->modei = fe_default_mode(&a->machs[i]);
	a->cur = i;
	a->kitname[0] = 0;
}

/* ---- the games: the files of a folder whose extension is a game's, never opened ---- */

static int fe_cmp_game(const void *x, const void *y)
{
	const Game *g = x, *h = y;
	return strcasecmp(g->name, h->name);
}

static void fe_games_in(Fe *a, const char *dir, int depth, int di)
{
	DIR *d = opendir(dir);
	struct dirent *e;
	while (d && (e = readdir(d)) != NULL && a->ng < 4000) {
		if (e->d_name[0] == '.')
			continue;
		char p[PATH_MAX];
		snprintf(p, sizeof p, "%s/%s", dir, e->d_name);
		struct stat st;
		if (stat(p, &st))
			continue;
		if (S_ISDIR(st.st_mode)) {
			if (depth < 2)
				fe_games_in(a, p, depth + 1, di);
			continue;
		}
		/* a folder inside another folder of games: its games once, in the first */
		int seen = 0;
		for (int i = 0; i < a->ng && !seen; i++)
			seen = !strcmp(a->gv[i].path, p);
		if (seen)
			continue;
		const GameExt *x = game_ext(e->d_name);
		if (!x)
			continue;
		size_t n = strlen(e->d_name) - strlen(x->ext) - 1;
		if (!strcmp(x->ext, "bin")) {
			/* a track of a disc whose .cue is beside it: the .cue is the game */
			char cue[PATH_MAX];
			snprintf(cue, sizeof cue, "%s/%.*s.cue", dir, (int)n, e->d_name);
			if (!access(cue, F_OK))
				continue;
		}
		a->gv = xrealloc(a->gv, (size_t)(a->ng + 1) * sizeof *a->gv);
		Game *g = &a->gv[a->ng++];
		g->path = xstrdup(p);
		g->name = xmalloc(n + 1);
		memcpy(g->name, e->d_name, n);
		g->name[n] = 0;
		for (char *c = g->name; *c; c++)
			if (*c == '_')
				*c = ' ';
		g->ext = x;
		g->dir = di;
	}
	if (d)
		closedir(d);
}

/* the games of each folder in the user's order, each folder's by name */
void fe_find_games(Fe *a)
{
	for (int i = 0; i < a->ng; i++)
		free(a->gv[i].path), free(a->gv[i].name);
	a->ng = 0;
	a->gdir_n = xrealloc(a->gdir_n, (size_t)(a->ngdir + 1) * sizeof *a->gdir_n);
	for (int k = 0; k < a->ngdir; k++) {
		int from = a->ng;
		fe_games_in(a, a->gdirs[k], 0, k);
		if (a->ng - from > 1)
			qsort(a->gv + from, (size_t)(a->ng - from), sizeof *a->gv, fe_cmp_game);
		a->gdir_n[k] = a->ng - from;
	}
	snprintf(a->games, sizeof a->games, "%s", a->ngdir ? a->gdirs[0] : "");
}

static int fe_conf_save(Fe *a);
static void fe_conf_again(Fe *a);
static int gdir_index(Fe *a, int i);

/* the folders into the configuration: games.0, games.1 ... (the older games= taken out), written once */
static void fe_gdir_save(Fe *a)
{
	char k[32];
	int save = a->saveconf;
	a->saveconf = 0;
	fe_conf_put(a, "games", NULL);
	for (int i = 0; i < a->ngdir + 64; i++) {
		snprintf(k, sizeof k, "games.%d", i);
		fe_conf_put(a, k, i < a->ngdir ? a->gdirs[i] : NULL);
	}
	a->saveconf = save;
	fe_conf_save(a);
}

static void fe_gdir_clear(Fe *a)
{
	for (int i = 0; i < a->ngdir; i++)
		free(a->gdirs[i]);
	a->ngdir = 0;
}

static void fe_gdir_push(Fe *a, const char *dir)
{
	a->gdirs = xrealloc(a->gdirs, (size_t)(a->ngdir + 1) * sizeof *a->gdirs);
	a->gdirs[a->ngdir++] = xstrdup(dir);
}

int fe_gdir_add(Fe *a, const char *dir)
{
	fe_conf_again(a);
	for (int i = 0; i < a->ngdir; i++)
		if (!strcmp(a->gdirs[i], dir))
			return -1;
	fe_gdir_push(a, dir);
	fe_gdir_save(a);
	fe_find_games(a);
	return 0;
}

void fe_gdir_remove(Fe *a, int i)
{
	if ((i = gdir_index(a, i)) < 0)
		return;
	free(a->gdirs[i]);
	memmove(a->gdirs + i, a->gdirs + i + 1, (size_t)(a->ngdir - i - 1) * sizeof *a->gdirs);
	a->ngdir--;
	fe_gdir_save(a);
	fe_find_games(a);
}

void fe_gdir_move(Fe *a, int i, int d)
{
	int j = (i = gdir_index(a, i)) + d;
	if (i < 0 || j < 0 || j >= a->ngdir || !d)
		return;
	char *s = a->gdirs[i];
	if (d > 0)
		memmove(a->gdirs + i, a->gdirs + i + 1, (size_t)d * sizeof *a->gdirs);
	else
		memmove(a->gdirs + j + 1, a->gdirs + j, (size_t)-d * sizeof *a->gdirs);
	a->gdirs[j] = s;
	fe_gdir_save(a);
	fe_find_games(a);
}

/* the games folders are kept in the front end's file ($XDG_CONFIG_HOME/xspe/xmb.cfg) as "games.N=PATH" */

static int fe_conf_path(const Fe *a, char *out, size_t size, int dirs)
{
	if (a->conf_file) {
		snprintf(out, size, "%s", a->conf_file);
		return 1;
	}
	const char *x = getenv("XDG_CONFIG_HOME"), *h = getenv("HOME");
	char d[PATH_MAX];
	if (x && x[0])
		snprintf(d, sizeof d, "%s", x);
	else if (h && h[0])
		snprintf(d, sizeof d, "%s/.config", h);
	else
		return 0;
	if (dirs)
		mkdir(d, 0777);
	size_t n = strlen(d);
	snprintf(d + n, sizeof d - n, "/xspe");
	if (dirs)
		mkdir(d, 0777);
	snprintf(out, size, "%s/%s.cfg", d, a->prog);
	return 1;
}

const char *fe_conf_get(const Fe *a, const char *key)
{
	for (int i = 0; i < a->nconf; i++)
		if (!strcmp(a->ckey[i], key))
			return a->cval[i];
	return NULL;
}

/* the reason of a failure, which is one also where the C library gives none (a short write on MS-DOS) */
#define CONF_ERR (errno ? errno : EIO)

/* the text of the file P and, when SIZE is given, its bytes (more than the text has when a zero is in it), or NULL */
static char *conf_text(const char *p, size_t *size)
{
	FILE *f = fopen(p, "r");
	size_t n = 0, cap = 4096, got;
	char *s = f ? xmalloc(cap) : NULL;
	while (f && (got = fread(s + n, 1, cap - n - 1, f)) > 0)
		if ((n += got) + 1 == cap)
			s = xrealloc(s, cap *= 2);
	if (s)
		s[n] = 0;
	if (size)
		*size = n;
	if (f)
		fclose(f);
	return s;
}

/* the name of a file beside P: END behind P's. A name of DOS has one extension, so there END takes its place (x.cfg.new
   would be x.cfg itself) */
static void conf_beside(char *out, size_t size, const char *p, const char *end)
{
	int n = (int)strlen(p);
#ifdef __DJGPP__
	const char *dot = strrchr(p, '.');
	if (dot && !strpbrk(dot, "/\\"))
		n = (int)(dot - p);
#endif
	snprintf(out, size, "%.*s%s", n, p, end);
}

/* the settings as the file has them */
static char *conf_compose(const Fe *a)
{
	size_t n = 1, at = 0;
	for (int i = 0; i < a->nconf; i++)
		n += strlen(a->ckey[i]) + strlen(a->cval[i]) + 2;
	char *s = xmalloc(n);
	for (int i = 0; i < a->nconf; i++)
		at += (size_t)snprintf(s + at, n - at, "%s=%s\n", a->ckey[i], a->cval[i]);
	s[at] = 0;
	return s;
}

/* the value of KEY in the TEXT of a file into a new string, or NULL */
static char *conf_value(const char *text, const char *key)
{
	size_t k = strlen(key);
	for (const char *l = text; l && *l; l = strchr(l, '\n') ? strchr(l, '\n') + 1 : NULL)
		if (!strncmp(l, key, k) && l[k] == '=') {
			size_t n = strcspn(l + k + 1, "\n");
			char *v = xmalloc(n + 1);
			memcpy(v, l + k + 1, n);
			v[n] = 0;
			return v;
		}
	return NULL;
}

static int fe_conf_index(const Fe *a, const char *key)
{
	int i = 0;
	while (i < a->nconf && strcmp(a->ckey[i], key))
		i++;
	return i;
}

/* What somebody else changed in the file P since it was read or written here (a second menu, this one or the one in Lisp, or an
   editor) is taken over, but for what was changed here too: each writes the whole file, and the last one would undo the other.
   A program that writes the file in place empties it first, and may stop there. So a file of less than half of what it was,
   or with a zero in it, is nobody's change: nothing of it is taken over, and the next save here writes what is held here.
   What it had is kept beside it, as .was */
static void conf_merge(Fe *a, const char *p)
{
	size_t n = 0;
	char *now = conf_text(p, &n), was_file[PATH_MAX + 32], s[2 * PATH_MAX + 300];
	/* (no file at the start: all that is in one now is new) */
	const char *base = a->conf_base ? a->conf_base : "";
	int save = a->saveconf;
	if (now && (strlen(now) != n || 2 * n < strlen(base))) {
		conf_beside(was_file, sizeof was_file, p, ".was");
		FILE *f = n ? fopen(was_file, "w") : NULL;
		int kept = f && fwrite(now, 1, n, f) == n;
		if (f && fclose(f))
			kept = 0;
		if (!a->conf_cut) {
			a->say(a->ui, "Another program emptied or cut the settings file. What is set here is kept.", FE_SAY);
			snprintf(s, sizeof s, "== another program emptied or cut %s (%zu bytes, and it had %zu): what is set here is "
				 "kept%s%s", p, n, strlen(base), kept ? ", and what is left of it is in " : "", kept ? was_file : "");
			fe_log_add(a, s);
		}
		a->conf_cut = 1;
		free(now);
		return;
	}
	if (!now || !strcmp(now, base)) {
		free(now);
		return;
	}
	a->saveconf = 0;
	for (char *l = now, *e; *l; l = e) {
		e = l + strcspn(l, "\n");
		char *eq = memchr(l, '=', (size_t)(e - l)), end = *e;
		*e = 0;
		if (eq) {
			*eq = 0;
			int i = fe_conf_index(a, l);
			char *was = conf_value(base, l);
			/* new there; or changed there, and here as it was */
			if (i == a->nconf ? !was : was && strcmp(was, eq + 1) && !strcmp(was, a->cval[i])) {
				fe_conf_put(a, l, eq + 1);
				a->gdirs_moved |= !strncmp(l, "games", 5);
			}
			free(was);
			*eq = '=';
		}
		*e = end;
		e += end != 0;
	}
	for (int i = a->nconf - 1; i >= 0; i--) {
		char *was = conf_value(base, a->ckey[i]), *is = conf_value(now, a->ckey[i]);
		if (was && !is && !strcmp(was, a->cval[i])) {
			char *key = xstrdup(a->ckey[i]);
			a->gdirs_moved |= !strncmp(key, "games", 5);
			fe_conf_put(a, key, NULL);
			free(key);
		}
		free(was), free(is);
	}
	a->saveconf = save;
	free(a->conf_base);
	a->conf_base = now;
}

/* the settings into the file P: whole into one beside it first, which then takes its name, so that a full disk or a
   crash leaves the old file as it was -> 0, or errno */
static int conf_write(const char *p, const char *text)
{
	char real[PATH_MAX], tmp[PATH_MAX + 32];
	struct stat st;
	int old = !stat(p, &st), e = 0;
	errno = 0;
	/* (a link to the file stays a link) */
	if (old && realpath(p, real))
		p = real;
	if (old && access(p, W_OK))
		return CONF_ERR;
	conf_beside(tmp, sizeof tmp, p, ".new");
	FILE *f = fopen(tmp, "w");
	if (!f)
		return CONF_ERR;
	if (fputs(text, f) < 0)
		e = CONF_ERR;
	/* (no fsync: the menu's window would stand still until a busy disk answers, which can take minutes) */
	if (!e && fflush(f))
		e = CONF_ERR;
	if (fclose(f) && !e)
		e = CONF_ERR;
	if (!e && old && chmod(tmp, st.st_mode & 0777))
		e = CONF_ERR;
	if (!e && rename(tmp, p))
		e = CONF_ERR;
	if (e)
		remove(tmp);
	return e;
}

/* -> 1, or 0: the settings have a file and it could not be written. That is said, once in the messages until a save
   works again, and the file is as it was. (Without a file, a scripted run or no home folder, there is nothing to fail) */
static int fe_conf_save(Fe *a)
{
	char p[PATH_MAX + 16], s[PATH_MAX + 200];
	if (!a->saveconf || !fe_conf_path(a, p, sizeof p, 1))
		return 1;
	if (!a->conf_hold)
		conf_merge(a, p);
	char *text = conf_compose(a);
	int e = conf_write(p, text);
	if (!e) {
		free(a->conf_base);
		a->conf_base = text;
		a->conf_cut = 0;
	} else {
		free(text);
		snprintf(s, sizeof s, "The settings are not saved: %s. They hold until the menu closes.", strerror(e));
		a->say(a->ui, s, FE_SAY);
		snprintf(s, sizeof s, "== %s could not be written (%s): it is as it was, and what is chosen now holds until "
			 "the menu closes", p, strerror(e));
		if (!a->conf_bad)
			fe_log_add(a, s);
	}
	a->conf_bad = e != 0;
	return !e;
}

/* KEY set to VALUE (NULL or "": taken out), and the file written again */
const char *fe_owner(const Fe *a) { return a->owner[0] ? a->owner : a->cur >= 0 ? a->machs[a->cur].name : ""; }

int fe_mine_save(Fe *a, int m, const char *title)
{
	fe_conf_again(a);
	char k[64], from[96], to[96];
	int n = 1;
	for (;; n++) {
		snprintf(k, sizeof k, "mine.%d", n);
		if (!fe_conf_get(a, k))
			break;
	}
	snprintf(from, sizeof from, "opt.%s.", fe_owner(a));
	snprintf(to, sizeof to, "opt.%s~%d.", a->machs[m].name, n);
	/* the choices of the machine shown now (the machine or one of the user's), under the new name */
	for (int i = 0, nc = a->nconf; i < nc; i++)
		if (!strncmp(a->ckey[i], from, strlen(from))) {
			char nk[512], *v = xstrdup(a->cval[i]);
			snprintf(nk, sizeof nk, "%s%s", to, a->ckey[i] + strlen(from));
			fe_conf_put(a, nk, v);
			free(v);
		}
	fe_conf_put(a, k, a->machs[m].name);
	char nk[80], name[160];
	snprintf(nk, sizeof nk, "mine.%d.name", n);
	snprintf(name, sizeof name, "%s", title);
	fe_conf_put(a, nk, name);
	return n;
}

void fe_mine_remove(Fe *a, int n)
{
	char k[64], id[96], o[112], c[112];
	snprintf(k, sizeof k, "mine.%d", n);
	const char *base = fe_conf_get(a, k);
	if (!base)
		return;
	snprintf(id, sizeof id, "%s~%d", base, n);
	snprintf(o, sizeof o, "opt.%s.", id);
	snprintf(c, sizeof c, "commit.%s.", id);
	for (int i = a->nconf - 1; i >= 0; i--)
		if (i < a->nconf && (!strncmp(a->ckey[i], o, strlen(o)) || !strncmp(a->ckey[i], c, strlen(c)))) {
			char *key = xstrdup(a->ckey[i]);
			fe_conf_put(a, key, NULL);
			free(key);
		}
	snprintf(o, sizeof o, "mine.%d.name", n);
	fe_conf_put(a, o, NULL);
	fe_conf_put(a, k, NULL);
	if (!strcmp(a->owner, id))
		a->owner[0] = 0;
}

int fe_conf_put(Fe *a, const char *key, const char *value)
{
	int i = 0;
	while (i < a->nconf && strcmp(a->ckey[i], key))
		i++;
	if (!value || !value[0]) {
		if (i < a->nconf) {
			free(a->ckey[i]), free(a->cval[i]);
			a->ckey[i] = a->ckey[a->nconf - 1], a->cval[i] = a->cval[a->nconf - 1];
			a->nconf--;
		}
	} else if (i < a->nconf) {
		free(a->cval[i]);
		a->cval[i] = xstrdup(value);
	} else {
		a->ckey = xrealloc(a->ckey, (size_t)(a->nconf + 1) * sizeof *a->ckey);
		a->cval = xrealloc(a->cval, (size_t)(a->nconf + 1) * sizeof *a->cval);
		a->ckey[a->nconf] = xstrdup(key), a->cval[a->nconf++] = xstrdup(value);
	}
	return fe_conf_save(a);
}

void fe_conf_move(Fe *a, const char *from, const char *to)
{
	const char *old = fe_conf_get(a, from);
	char *v = xstrdup(old ? old : "");
	int save = a->saveconf;
	a->saveconf = 0;
	fe_conf_put(a, from, NULL);
	fe_conf_put(a, to, v);
	a->saveconf = save;
	fe_conf_save(a);
	free(v);
}

/* the folders of games: games.0, games.1 ... in their order; else the one games= of an older file */
static void gdirs_load(Fe *a)
{
	fe_gdir_clear(a);
	char k[32];
	for (int i = 0;; i++) {
		snprintf(k, sizeof k, "games.%d", i);
		const char *g = fe_conf_get(a, k);
		if (!g)
			break;
		fe_gdir_push(a, g);
	}
	const char *g = fe_conf_get(a, "games");
	if (!a->ngdir && g)
		fe_gdir_push(a, g);
	a->gdirs_moved = 0;
}

/* what others changed in the file, before something here goes by the whole of a list in it */
static void fe_conf_again(Fe *a)
{
	char p[PATH_MAX + 16];
	if (!a->saveconf || !fe_conf_path(a, p, sizeof p, 0))
		return;
	conf_merge(a, p);
	if (a->gdirs_moved)
		gdirs_load(a);
}

/* the place of the folder I of the list after that, or -1: it is not in the list any more */
static int gdir_index(Fe *a, int i)
{
	if (i < 0 || i >= a->ngdir)
		return -1;
	char *dir = xstrdup(a->gdirs[i]);
	fe_conf_again(a);
	for (i = a->ngdir - 1; i >= 0 && strcmp(a->gdirs[i], dir); i--)
		;
	if (i < 0) {
		a->say(a->ui, "This folder is not in the list any more.", FE_SAY);
		fe_find_games(a);
	}
	free(dir);
	return i;
}

static void fe_conf_load(Fe *a)
{
	char p[PATH_MAX + 16], l[PATH_MAX + 300];
	FILE *f = fe_conf_path(a, p, sizeof p, 0) ? fopen(p, "r") : NULL;
	int save = a->saveconf;
	a->saveconf = 0;
	free(a->conf_base);
	a->conf_base = f ? conf_text(p, NULL) : NULL;
	while (f && fgets(l, sizeof l, f)) {
		l[strcspn(l, "\n")] = 0;
		char *eq = strchr(l, '=');
		if (!eq)
			continue;
		*eq = 0;
		fe_conf_put(a, l, eq + 1);
	}
	if (f)
		fclose(f);
	a->saveconf = save;
	gdirs_load(a);
	/* the build's settings that a front end keeps: jobs=N, vk=device, cc=cc|xcc */
	const char *j = fe_conf_get(a, "jobs"), *vk = fe_conf_get(a, "vk"), *cc = fe_conf_get(a, "cc");
	if (j && atoi(j) >= 1 && atoi(j) <= 256)
		a->jobs = atoi(j);
	a->vkdev = vk && !strcmp(vk, "device");
	a->cc = (cc && !strcmp(cc, "cc")) ? CC_SYS : (cc && !strcmp(cc, "xcc")) ? CC_XCC : CC_AUTO;
	/* the branch of the sources: a name that is no branch's is said, and main taken */
	const char *br = fe_conf_get(a, "sync.branch");
	if (br && xspe_sync_branch_ok(br)) {
		snprintf(a->sync_branch, sizeof a->sync_branch, "%s", br);
	} else if (br) {
		char m[400];
		snprintf(m, sizeof m, "sync.branch '%.200s' is not a branch's name: the sources follow %s", br,
			 XSPE_SYNC_DEFAULT_BRANCH);
		fe_log_add(a, m);
	}
}

/* ---- the children: the build, and a game in a kit ---- */

void fe_build_start(Fe *a)
{
	if (a->b.pid || a->cur < 0 || a->machs[a->cur].refused[0])
		return;
	MachInfo *m = &a->machs[a->cur];
	snprintf(a->bmode, sizeof a->bmode, "%s", fe_cur_mode(a));
	default_out(a->src, m->name, a->bmode, a->bout, sizeof a->bout);
	char jobs[16], gdir[PATH_MAX + 8], logp[PATH_MAX + 16];
	snprintf(jobs, sizeof jobs, "%d", a->jobs);
	char bk[PATH_MAX + 16];
	snprintf(bk, sizeof bk, "%s/build-kit", a->src);
	mkdir(bk, 0777);
	mkdir(a->bout, 0777);
	snprintf(gdir, sizeof gdir, "%s/gui", a->bout);
	mkdir(gdir, 0777);
	snprintf(logp, sizeof logp, "%s/gui/log.txt", a->bout);
	if (a->logf)
		fclose(a->logf);
	a->logf = fopen(logp, "w");
	char key[64], gpu[48], ccdef[32] = "";
	snprintf(key, sizeof key, "gpu.%s", m->name);
	const char *g = fe_conf_get(a, key);
	snprintf(gpu, sizeof gpu, "XSPE_GPUS=%s", g ? g : "");
	if (fe_cc_key(a->cc))
		snprintf(ccdef, sizeof ccdef, "CMAKE_C_COMPILER=%s", fe_cc_key(a->cc));
	/* the GPU back end: the CMake files' default (XSPE_GPUS=auto) unless More chose another, alone (-D, as
	   cmake -D); the C compiler when Settings chose System cc or xcc */
	char *argv[20];
	int na = 0;
	argv[na++] = a->self;
	argv[na++] = "--build";
	argv[na++] = m->name;
	argv[na++] = a->bmode;
	argv[na++] = "--src";
	argv[na++] = a->src;
	argv[na++] = "--out";
	argv[na++] = a->bout;
	argv[na++] = "--jobs";
	argv[na++] = jobs;
	argv[na++] = "--vk-limits";
	argv[na++] = a->vkdev ? "device" : "spec";
	if (g) {
		argv[na++] = "-D";
		argv[na++] = gpu;
	}
	if (ccdef[0]) {
		argv[na++] = "-D";
		argv[na++] = ccdef;
	}
	argv[na] = NULL;
	char cmd[PATH_MAX * 4];
	size_t k = 0;
	for (int i = 0; argv[i]; i++)
		k += (size_t)snprintf(cmd + k, k < sizeof cmd ? sizeof cmd - k : 0, "%s%s", i ? " " : "$ ", argv[i]);
	fe_log_add(a, "");
	fe_log_add(a, cmd);
	char err[256] = "";
	a->b.fd = spawn_piped(argv, &a->b.pid, err, sizeof err);
	a->b.npart = 0;
	a->bmach = a->cur;
	a->step = a->total = 0;
	a->lastline[0] = 0;
	a->follow = 1;
	if (a->b.fd < 0) {
		a->b.pid = 0;
		a->phase = B_FAILED;
		snprintf(a->lastline, sizeof a->lastline, "%s", err);
		fe_log_add(a, err);
		return;
	}
	a->phase = B_CONFIG;
}

static void fe_build_end(Fe *a)
{
	int st = 0;
	child_wait(a->b.pid, &st);
	a->b.pid = 0;
	if (a->phase != B_STOPPED)
		a->phase = st == 0 ? B_DONE : B_FAILED;
	if (a->logf) {
		fclose(a->logf);
		a->logf = NULL;
	}
	fe_find_kits(a);
	char t[128], s[256];
	fe_title(&a->machs[a->bmach], t, sizeof t);
	snprintf(s, sizeof s, a->phase == B_DONE ? "%s is ready." : a->phase == B_STOPPED ? "Making %s was stopped."
										   : "Making %s did not work.",
		 t);
	a->say(a->ui, s, FE_SAY_BUILD);
}

void fe_build_stop(Fe *a)
{
	if (a->b.pid) {
		child_kill(a->b.pid);
		a->phase = B_STOPPED;
		fe_log_add(a, "== stopped by the Stop button");
	}
}

static int fe_mo_read(Fe *a, const char *machine, const char *kit, char *const *feat, MOpts *out, char *err,
		   size_t errsz);

/* the first option that KIT's mode needs (its :needs) and that has no value -> 1 with it in A->need */
static int fe_kit_needs(Fe *a, const char *kit)
{
	char km[48], mach[32] = "", mode[8] = "";
	kit_machine(kit, km, sizeof km);
	sscanf(km, "%31s %7s", mach, mode);
	int bit = mopts_mode_bit(mode);
	if (!bit)
		return 0; /* hle needs no file of the system */
	MOpts mo = {0};
	char err[512];
	if (fe_mo_read(a, mach, kit, NULL, &mo, err, sizeof err) <= 0)
		return 0; /* the kit says it, if it needs one */
	int found = 0;
	for (int i = 0; i < mo.n && !found; i++) {
		snprintf(a->need_key, sizeof a->need_key, "opt.%s.%s.%s", a->owner[0] ? a->owner : mach, mode, mo.v[i].name);
		if ((mo.v[i].needs & bit) && mo.v[i].kind == MO_PATH && !fe_conf_get(a, a->need_key)) {
			a->need = mo.v[i];
			snprintf(a->need_mach, sizeof a->need_mach, "%s", mach);
			snprintf(a->need_mode, sizeof a->need_mode, "%s", mode);
			found = 1;
		}
	}
	mopts_free(&mo);
	return found;
}

int fe_need_is_dir(const Fe *a)
{
	return mopts_path_pick(&a->need) == MO_PICK_DIR;
}

int fe_need_pick_mode(const Fe *a)
{
	return mopts_path_pick(&a->need);
}

int fe_need_open_console(Fe *a)
{
	if (!a->need_mach[0])
		return 0;
	return fe_choose_name(a, a->need_mach, a->need_mode[0] ? a->need_mode : NULL);
}

int fe_overlay(const char *image, long long *blocks)
{
	char p[PATH_MAX + 8];
	unsigned char h[40];
	*blocks = 0;
	snprintf(p, sizeof p, "%s.xov", image);
	FILE *f = fopen(p, "rb");
	if (!f)
		return -1;
	size_t n = fread(h, 1, sizeof h, f);
	fclose(f);
	if (n < sizeof h || memcmp(h, "XSPEXOV1", 8))
		return 0;
	unsigned long long v = 0;
	for (int i = 7; i >= 0; i--)
		v = v << 8 | h[32 + i];
	*blocks = (long long)v;
	return 1;
}

/* A disk has one image: --hdX-rw's when the settings have that key, else --hdX's. The page shows that one, a mark is for
   that one, and a run gets that one alone, for a kit takes the later of the two on its command line. KEY,
   opt.<machine>.<mode>.--hdX, with a --hdX-rw beside it (written by hand, or by another menu)
   counts for nothing -> 1 */
static int fe_disk_hidden(const Fe *a, const char *key)
{
	char k[PATH_MAX];
	int n = snprintf(k, sizeof k, "%s-rw", key);
	return !strncmp(key, "opt.", 4) && n < (int)sizeof k && fe_conf_get(a, k);
}

void fe_disk_one(Fe *a, const char *pre)
{
	for (int i = a->nconf - 1; i >= 0; i--) {
		if (i >= a->nconf || strncmp(a->ckey[i], pre, strlen(pre)) || !fe_disk_hidden(a, a->ckey[i]))
			continue;
		char k[PATH_MAX], s[3 * PATH_MAX];
		snprintf(k, sizeof k, "%s", a->ckey[i]);
		const char *opt = k + strlen(pre), *img = a->cval[i];
		snprintf(s, sizeof s, "== %s=%s is taken out of the settings: the disk has %s-rw too, whose image is the one "
			 "that its row shows", opt, img, opt);
		fe_log_add(a, s);
		fe_conf_put(a, k, NULL);
	}
}

/* A mark to commit a disk at the next run, commit.<machine>.<mode>.hdX=BYTES SECONDS IMAGE, is for the file that it names
   and that had this size and this time of its last change: the run writes the overlay's changes into it, which cannot be
   undone. An image is not written while it has an overlay, so another size or time is another file under the same name
   (a copy put back, a link that points elsewhere), or one that something else changed. The disk's image in the settings
   (opt.<machine>.<mode>.--hdX, or .--hdX-rw) may be another one by now too: chosen in this menu or in another, or written
   there by hand */
int fe_commit_mark(const char *image, char *out, size_t size)
{
	struct stat st;
	if (stat(image, &st))
		return 0;
	int n = snprintf(out, size, "%lld %lld %s", (long long)st.st_size, (long long)st.st_mtime, image);
	return n > 0 && (size_t)n < size;
}

/* the image of the disk that the mark KEY is for, as its row shows it, or NULL */
static const char *fe_commit_image(const Fe *a, const char *key)
{
	const char *name = strrchr(key, '.');
	if (strncmp(key, "commit.", 7) || !name)
		return NULL;
	size_t who = (size_t)(name - key - 7), n = strlen(++name);
	for (int i = 0; i < a->nconf; i++) {
		const char *k = a->ckey[i];
		if (strncmp(k, "opt.", 4) || strncmp(k + 4, key + 7, who) || k[4 + who] != '.')
			continue;
		for (k += 5 + who; *k == '-';)
			k++;
		if (!strncmp(k, name, n) && (!k[n] || !strcmp(k + n, "-rw")) && !fe_disk_hidden(a, a->ckey[i]))
			return a->cval[i];
	}
	return NULL;
}

int fe_commit_marked(const Fe *a, const char *key)
{
	const char *mark = fe_conf_get(a, key), *image = fe_commit_image(a, key), *p = mark;
	char now[PATH_MAX + 64];
	if (!mark)
		return FE_MARK_NONE;
	for (int i = 0; i < 2; i++) {
		size_t n = strspn(p, "0123456789");
		if (!n || p[n] != ' ')
			return FE_MARK_OLD;
		p += n + 1;
	}
	if (!image || strcmp(p, image))
		return FE_MARK_OTHER;
	return fe_commit_mark(image, now, sizeof now) && !strcmp(mark, now) ? FE_MARK_GOOD : FE_MARK_REPLACED;
}

/* the marks whose key begins with PRE and whose disk has another file than the marked one: taken out, and said */
static void fe_commit_drop(Fe *a, const char *pre)
{
	for (int i = a->nconf - 1; i >= 0; i--) {
		char k[200], s[PATH_MAX + 300];
		if (i >= a->nconf || strncmp(a->ckey[i], pre, strlen(pre)))
			continue;
		int mark = fe_commit_marked(a, a->ckey[i]);
		if (mark == FE_MARK_NONE || mark == FE_MARK_GOOD)
			continue;
		snprintf(k, sizeof k, "%s", a->ckey[i]);
		const char *disk = strrchr(k, '.') ? strrchr(k, '.') + 1 : k, *image = a->cval[i];
		for (int j = 0; mark != FE_MARK_OLD && j < 2; j++)
			image = strchr(image, ' ') + 1;
		if (mark == FE_MARK_OLD)
			snprintf(s, sizeof s, "== %s was marked to be committed, and the mark does not say which file it was "
				 "for: it is taken out, mark the disk again", disk);
		else if (mark == FE_MARK_REPLACED)
			snprintf(s, sizeof s, "== %s was marked to be committed, and %s is another file now, or it was changed: "
				 "the mark is taken out", disk, image);
		else
			snprintf(s, sizeof s, "== %s was marked to be committed when it had %s, and it has another image now: "
				 "the mark is taken out", disk, image);
		fe_log_add(a, s);
		fe_conf_put(a, k, NULL);
	}
}

/* the disks to commit for MACH in MODE (commit.<machine>.<mode>.hdX, Disks in xmb): the first one's name into
   OUT, its key taken out -> 1, or 0 when none. One at a time: --commit NAME names one disk, and --commit alone
   would commit the disks that the user keeps too. A mark that stays in the file, which could not be written, would
   commit the disk again at a later run: then this one commits nothing, and the mark stays */
static int fe_commit_next(Fe *a, const char *mach, const char *mode, char *out, size_t size)
{
	char pre[96];
	snprintf(pre, sizeof pre, "commit.%s.%s.", a->owner[0] ? a->owner : mach, mode);
	fe_commit_drop(a, pre);
	for (int i = 0; i < a->nconf; i++)
		if (!strncmp(a->ckey[i], pre, strlen(pre))) {
			snprintf(out, size, "%s", a->ckey[i] + strlen(pre));
			char k[160], s[300], image[PATH_MAX];
			snprintf(k, sizeof k, "%s", a->ckey[i]);
			snprintf(image, sizeof image, "%s", a->cval[i]);
			if (fe_conf_put(a, k, NULL))
				return 1;
			int save = a->saveconf;
			a->saveconf = 0;
			fe_conf_put(a, k, image);
			a->saveconf = save;
			snprintf(s, sizeof s, "== %s is not committed: its mark could not be taken out of the settings, and a "
				 "later run would commit it again. It stays marked", out);
			fe_log_add(a, s);
			return 0;
		}
	return 0;
}

void fe_game_start(Fe *a, int g, const char *kit, const char *console)
{
	if (a->r.pid || g < -1 || g >= a->ng)
		return;
	if (fe_kit_needs(a, kit)) {
		a->need_game = g;
		snprintf(a->need_kit, sizeof a->need_kit, "%s", kit);
		snprintf(a->need_cons, sizeof a->need_cons, "%s", console);
		a->ask = FE_ASK_NEED;
		return;
	}
	/* the kit's options from the configuration: opt.<machine>.<mode>.<option>, a flag's value "1" */
	char km[48], mach[32] = "", mode[8] = "", pre[112];
	kit_machine(kit, km, sizeof km);
	sscanf(km, "%31s %7s", mach, mode);
	snprintf(pre, sizeof pre, "opt.%s.%s.", a->owner[0] ? a->owner : mach, mode);
	/* (from here on ARGV points into the settings) */
	fe_conf_again(a);
	fe_disk_one(a, pre);
	a->conf_hold = 1;
	char **argv = xmalloc((size_t)(2 * a->nconf + 6) * sizeof *argv);
	char **made = xmalloc((size_t)(a->nconf + 1) * sizeof *made); /* the option names cut at '#' */
	int na = 0, nmade = 0;
	argv[na++] = (char *)kit;
	for (int i = 0; i < a->nconf; i++)
		if (!strncmp(a->ckey[i], pre, strlen(pre))) {
			/* an option given more than once (-device#sb16, -device#ne2k): its name before '#' */
			char *o = a->ckey[i] + strlen(pre), *h = strchr(o, '#');
			if (h) {
				made[nmade] = xmalloc((size_t)(h - o) + 1);
				memcpy(made[nmade], o, (size_t)(h - o));
				made[nmade][h - o] = 0;
				o = made[nmade++];
			}
			argv[na++] = o;
			if (strcmp(a->cval[i], "1"))
				argv[na++] = a->cval[i];
		}
	/* the game (none: the machine starts with its own media), then --commit NAME, whose NAME must follow it */
	char commit[32];
	if (g >= 0)
		argv[na++] = a->gv[g].path;
	if (fe_commit_next(a, mach, mode, commit, sizeof commit))
		argv[na++] = "--commit", argv[na++] = commit;
	argv[na] = NULL;
	char cmd[PATH_MAX * 3];
	size_t k = 0;
	for (int i = 0; argv[i]; i++)
		k += (size_t)snprintf(cmd + k, k < sizeof cmd ? sizeof cmd - k : 0, "%s%s", i ? " " : "$ ", argv[i]);
	fe_log_add(a, "");
	fe_log_add(a, cmd);
	char err[256] = "";
	a->r.fd = spawn_piped(argv, &a->r.pid, err, sizeof err);
	free(argv);
	a->conf_hold = 0;
	while (nmade)
		free(made[--nmade]);
	free(made);
	a->r.npart = 0;
	snprintf(a->rgame, sizeof a->rgame, "%s", g >= 0 ? a->gv[g].name : console);
	snprintf(a->rcons, sizeof a->rcons, "%s", console);
	char s[512];
	if (a->r.fd < 0) {
		a->r.pid = 0;
		fe_log_add(a, err);
		snprintf(s, sizeof s, "The game did not start. Messages has the reason.");
	} else {
		snprintf(s, sizeof s, g >= 0 ? "Starting %s on the %s." : "Starting the %.0s%s.", a->rgame, a->rcons);
	}
	a->say(a->ui, s, FE_SAY);
}

static void fe_game_end(Fe *a)
{
	int st = 0;
	child_wait(a->r.pid, &st);
	a->r.pid = 0;
	char s[512];
	if (st == 0)
		snprintf(s, sizeof s, "%s has stopped.", a->rgame);
	else if (st == PROC_STOPPED)
		snprintf(s, sizeof s, "%s was stopped.", a->rgame);
	else
		snprintf(s, sizeof s, "%s stopped with a problem. Messages has the details.", a->rgame);
	a->say(a->ui, s, FE_SAY);
}

/* a child that is not needed now: stopped, and waited for */
void fe_child_stop(Child *c)
{
	if (!c->pid)
		return;
	int st;
	child_kill(c->pid);
	if (c->fd >= 0)
		close(c->fd), c->fd = -1;
	child_wait(c->pid, &st);
	c->pid = 0;
}

/* the GPU back ends of the console and mode chosen: this program's `--options M MODE --format panel`, once for
   each console and mode (it configures the tree once for each back end: some seconds) */
void fe_opts_request(Fe *a)
{
	if (a->cur < 0 || a->machs[a->cur].refused[0])
		return;
	char key[48], gk[64], gd[48] = "", ccdef[32] = "";
	snprintf(gk, sizeof gk, "gpu.%s", a->machs[a->cur].name);
	const char *g = fe_conf_get(a, gk);
	if (g)
		snprintf(gd, sizeof gd, "XSPE_GPUS=%s", g);
	if (fe_cc_key(a->cc))
		snprintf(ccdef, sizeof ccdef, "CMAKE_C_COMPILER=%s", fe_cc_key(a->cc));
	snprintf(key, sizeof key, "%s %s %d %s", a->machs[a->cur].name, fe_cur_mode(a), a->cc, g ? g : "");
	if (!strcmp(key, a->optkey))
		return;
	fe_child_stop(&a->o);
	snprintf(a->optkey, sizeof a->optkey, "%s", key);
	a->ngpu = 0, a->gpudef[0] = 0, a->oerr[0] = 0;
	mopts_features_free(a->ofeat);
	a->ofeat = NULL;
	char out[PATH_MAX];
	snprintf(out, sizeof out, "%s/xspe-%s-%ld-options", getenv("TMPDIR") ? getenv("TMPDIR") : "/tmp", a->prog,
		 (long)getpid());
	/* the GPU chosen and C compiler preference: the switches (@features) are those of the build that Make it starts */
	char *argv[18];
	int na = 0;
	argv[na++] = a->self;
	argv[na++] = "--options";
	argv[na++] = a->machs[a->cur].name;
	argv[na++] = (char *)fe_cur_mode(a);
	argv[na++] = "--format";
	argv[na++] = "panel";
	argv[na++] = "--src";
	argv[na++] = a->src;
	argv[na++] = "--out";
	argv[na++] = out;
	if (g) {
		argv[na++] = "-D";
		argv[na++] = gd;
	}
	if (ccdef[0]) {
		argv[na++] = "-D";
		argv[na++] = ccdef;
	}
	argv[na] = NULL;
	a->o.fd = spawn_piped(argv, &a->o.pid, a->oerr, sizeof a->oerr);
	a->o.npart = 0;
	a->ostate = a->o.fd < 0 ? 3 : 1;
	if (a->o.fd < 0)
		a->o.pid = 0;
}

static void fe_opts_line(Fe *a, const char *l)
{
	char f[4][2048] = {"", "", "", ""};
	int n = 0;
	for (const char *p = l; n < 4 && p;) {
		const char *t = strchr(p, '\t');
		snprintf(f[n++], sizeof f[0], "%.*s", t ? (int)(t - p) : (int)strlen(p), p);
		p = t ? t + 1 : NULL;
	}
	if (!strcmp(f[0], "@opt") && !strcmp(f[1], "XSPE_GPUS")) {
		/* the usual choice is XSPE_GPUS's default, auto: the processor and every GPU */
		/* @opt NAME TYPE VALUE DEFAULT ...: the default is the 5th field */
		const char *t = l;
		for (int k = 0; k < 4 && t; k++)
			t = strchr(t, '\t'), t = t ? t + 1 : NULL;
		if (t)
			snprintf(a->gpudef, sizeof a->gpudef, "%.*s", (int)strcspn(t, "\t"), t);
	} else if (!strcmp(f[0], "@features")) {
		/* the switches of the configuration, as its build.lisp has them: ":hle :services ..." */
		int n = 0;
		mopts_features_free(a->ofeat);
		a->ofeat = xmalloc(sizeof *a->ofeat);
		for (char *t = strtok(f[1], " "); t; t = strtok(NULL, " ")) {
			a->ofeat = xrealloc(a->ofeat, (size_t)(n + 2) * sizeof *a->ofeat);
			a->ofeat[n++] = xstrdup(t[0] == ':' ? t + 1 : t);
		}
		a->ofeat[n] = NULL;
	} else if (!strcmp(f[0], "@gpu") && a->ngpu < 32) {
		snprintf(a->gpuv[a->ngpu], sizeof a->gpuv[0], "%s", f[1]);
		a->gpuok[a->ngpu++] = !f[2][0];
	} else if (!strcmp(f[0], "@end")) {
		a->ostate = 2;
	} else if (!strcmp(f[0], "@error")) {
		a->ostate = 3;
		snprintf(a->oerr, sizeof a->oerr, "%s", f[1]);
	}
}

/* the build folder of a kit: the folder of its file */
static void fe_kit_dir(const char *kit, char *out, size_t size)
{
	snprintf(out, size, "%s", kit);
	char *sl = strrchr(out, '/');
	if (sl)
		*sl = 0;
}

/* the options of MACHINE (in MODE) from its description, with the switches of the kit KIT (its build's
   gen/build.lisp), else FEAT (the options child's) -> 1 read, 0 the switches are not known, -1 an error (ERR) */
static int fe_mo_read(Fe *a, const char *machine, const char *kit, char *const *feat, MOpts *out, char *err,
		   size_t errsz)
{
	char **own = NULL;
	if (kit) {
		char d[PATH_MAX], bl[PATH_MAX + 32];
		fe_kit_dir(kit, d, sizeof d);
		snprintf(bl, sizeof bl, "%s/gen/build.lisp", d);
		if (mopts_features(bl, &own) < 0) {
			mopts_features_free(own);
			own = NULL;
		}
	}
	if (!own && !feat)
		return 0;
	int r = mopts_read(a->src, machine, own ? own : feat, out, err, errsz);
	mopts_features_free(own);
	return r < 0 ? -1 : 1;
}

/* the options of the console on the screen, read again when its kit or its switches change */
void fe_mo_refresh(Fe *a, const MachInfo *m, const char *mode, const char *kit)
{
	char key[sizeof a->mokey], ok[64];
	snprintf(ok, sizeof ok, "%s %s ", m->name, mode);
	int have = a->ofeat && !strncmp(a->optkey, ok, strlen(ok));
	snprintf(key, sizeof key, "%s %s %s %s", m->name, mode, kit ? kit : "-", kit ? "" : have ? a->optkey : "?");
	if (!strcmp(key, a->mokey))
		return;
	snprintf(a->mokey, sizeof a->mokey, "%s", key);
	mopts_free(&a->mo);
	int r = fe_mo_read(a, m->name, kit, have ? a->ofeat : NULL, &a->mo, a->moerr, sizeof a->moerr);
	a->mostate = r > 0 ? 1 : r < 0 ? 2 : 0;
	if (!r)
		a->mokey[0] = 0; /* asked again when the switches come */
}

/* main first, then by name */
static int branch_cmp(const void *x, const void *y)
{
	const char *p = *(char *const *)x, *q = *(char *const *)y;
	int pm = !strcmp(p, XSPE_SYNC_DEFAULT_BRANCH), qm = !strcmp(q, XSPE_SYNC_DEFAULT_BRANCH);
	return pm != qm ? qm - pm : strcmp(p, q);
}

static void fe_branches_clear(Fe *a)
{
	for (int i = 0; i < a->nbr; i++)
		free(a->branches[i]);
	free(a->branches);
	a->branches = NULL, a->nbr = 0;
}

static void fe_sync_line(Fe *a, const char *s)
{
	if (a->sync_job == SJ_BRANCHES) {
		if (!strncmp(s, "@branch\t", 8)) {
			a->branches = xrealloc(a->branches, (size_t)(a->nbr + 1) * sizeof *a->branches);
			a->branches[a->nbr++] = xstrdup(s + 8);
		} else if (!strncmp(s, "@sync-done\t", 11)) {
			const char *t1 = strchr(s + 11, '\t'), *t2 = t1 ? strchr(t1 + 1, '\t') : NULL;
			a->br_state = atoi(s + 11) == SYNC_OK ? BR_LISTED : BR_FAILED;
			snprintf(a->br_msg, sizeof a->br_msg, "%s", t2 ? t2 + 1 : "");
			qsort(a->branches, (size_t)a->nbr, sizeof *a->branches, branch_cmp);
		} else if (s[0]) {
			snprintf(a->br_msg, sizeof a->br_msg, "%s", s);
		}
		return;
	}
	if (!strncmp(s, "@sync\t", 6)) {
		char stage[64] = "";
		unsigned int done = 0, total = 0;
		unsigned long bytes = 0;
		if (sscanf(s + 6, "%63[^\t]\t%u\t%u\t%lu", stage, &done, &total, &bytes) >= 1) {
			snprintf(a->sync_stage, sizeof a->sync_stage, "%s", stage);
			a->sync_done = done;
			a->sync_total = total;
			a->sync_bytes = (size_t)bytes;
		}
		return;
	}
	if (!strncmp(s, "@sync-done\t", 11)) {
		int code = -1;
		char head[16] = "", msg[512] = "";
		const char *p = s + 11;
		const char *t1 = strchr(p, '\t');
		if (t1) {
			code = atoi(p);
			const char *t2 = strchr(t1 + 1, '\t');
			if (t2) {
				snprintf(head, sizeof head, "%.*s", (int)(t2 - (t1 + 1)), t1 + 1);
				snprintf(msg, sizeof msg, "%s", t2 + 1);
			}
		}
		if (head[0])
			snprintf(a->sync_head, sizeof a->sync_head, "%s", head);
		snprintf(a->sync_msg, sizeof a->sync_msg, "%s", msg);
		a->sync_state = code == SYNC_OK ? S_DONE : code == SYNC_UP_TO_DATE ? S_UP_TO_DATE : S_FAILED;
		fe_log_add(a, msg[0] ? msg : (code >= 0 ? "== sources synced" : "== source sync failed"));
		return;
	}
	fe_log_add(a, s);
}

void fe_reload_tree(Fe *a)
{
	char prev_name[32] = "";
	if (a->cur >= 0 && a->cur < a->nmach)
		snprintf(prev_name, sizeof prev_name, "%s", a->machs[a->cur].name);
	free(a->machs);
	a->machs = NULL;
	a->nmach = mach_list(a->src, &a->machs);
	free(a->groups);
	a->ngroups = mach_groups(a->src, a->machs, a->nmach, &a->groups);
	a->cur = -1;
	a->kitname[0] = a->kitfor[0] = a->optkey[0] = a->mokey[0] = 0;
	fe_find_kits(a);
	xspe_sync_head(a->src, a->sync_head, sizeof a->sync_head);
	if (prev_name[0])
		fe_choose_name(a, prev_name, NULL);
}

#ifdef XSPE_SYNC_THREADED
typedef struct {
	char action[16];
	char src[PATH_MAX];
	char branch[128];
	int wfd;
	volatile sig_atomic_t *cancel;
} SyncThreadArg;

typedef struct {
	SyncPrintState ps;
	int wfd;
	volatile sig_atomic_t *cancel;
} SyncPipeCtx;

static void sync_write_all(int fd, const char *s, size_t n)
{
	while (n > 0) {
		ssize_t w = write(fd, s, n);
		if (w < 0) {
			if (errno == EINTR)
				continue;
			break;
		}
		s += w;
		n -= (size_t)w;
	}
}

static int sync_pipe_cb(void *ctx, const SyncProgress *p)
{
	SyncPipeCtx *sc = ctx;
	if (sc->cancel && *sc->cancel)
		return 1;
	int stage_changed = !sc->ps.last_stage || strcmp(sc->ps.last_stage, p->stage);
	if (!stage_changed && p->total > 0 && p->done < p->total && p->done - sc->ps.last_done < 32 &&
	    p->total == sc->ps.last_total)
		return 0;
	sc->ps.last_stage = p->stage;
	sc->ps.last_done = p->done;
	sc->ps.last_total = p->total;
	char line[256];
	int len = snprintf(line, sizeof line, "@sync\t%s\t%u\t%u\t%lu\n", p->stage, p->done, p->total,
			   (unsigned long)p->bytes);
	if (len > 0)
		sync_write_all(sc->wfd, line, (size_t)len < sizeof line ? (size_t)len : sizeof line - 1);
	return 0;
}

static void sync_pipe_branch(void *ctx, const char *name)
{
	SyncPipeCtx *sc = ctx;
	char line[320];
	int len = snprintf(line, sizeof line, "@branch\t%s\n", name);
	if (len > 0 && (size_t)len < sizeof line)
		sync_write_all(sc->wfd, line, (size_t)len);
}

static void *sync_thread_fn(void *vp)
{
	SyncThreadArg *arg = vp;
	SyncPipeCtx sc = {{NULL, 0, 0}, arg->wfd, arg->cancel};
	SyncStatus st;
	SyncResult r;
	if (!strcmp(arg->action, "clone"))
		r = xspe_sync_clone(NULL, arg->src, arg->branch, XSPE_SYNC_DEPTH, sync_pipe_cb, &sc, &st);
	else if (!strcmp(arg->action, "update"))
		r = xspe_sync_update(arg->src, arg->branch, sync_pipe_cb, &sc, &st);
	else if (!strcmp(arg->action, "branches"))
		r = xspe_sync_branches(NULL, arg->src, sync_pipe_branch, &sc, &st);
	else
		r = xspe_sync_ensure(NULL, arg->src, arg->branch, XSPE_SYNC_DEPTH, sync_pipe_cb, &sc, &st);
	char line[768];
	int len = snprintf(line, sizeof line, "@sync-done\t%d\t%s\t%s\n", (int)r, st.head, st.msg);
	if (len > 0)
		sync_write_all(arg->wfd, line, (size_t)len < sizeof line ? (size_t)len : sizeof line - 1);
	close(arg->wfd);
	free(arg);
	return NULL;
}
#endif

void fe_sync_start(Fe *a, const char *action)
{
	if (a->s.pid || a->b.pid)
		return;
	if (!action || !action[0])
		action = "ensure";
	a->sync_job = !strcmp(action, "branches") ? SJ_BRANCHES : SJ_SYNC;
	const char *branch = a->sync_branch[0] ? a->sync_branch : XSPE_SYNC_DEFAULT_BRANCH;
	a->s.npart = 0;
	a->sync_done = a->sync_total = 0;
	a->sync_bytes = 0;
	snprintf(a->sync_stage, sizeof a->sync_stage, "Connecting");
	a->sync_msg[0] = 0;
#ifdef XSPE_SYNC_THREADED
	/* Android apps (app_process) and iOS cannot re-exec self; run libgit2 directly in a worker thread. */
	char cmd[PATH_MAX + 256];
	snprintf(cmd, sizeof cmd, "$ sync %s --src %s --branch %s", action, a->src, branch);
	fe_log_add(a, "");
	fe_log_add(a, cmd);
	int pfd[2];
	if (pipe(pfd) != 0) {
		if (a->sync_job == SJ_BRANCHES)
			a->br_state = BR_FAILED;
		else
			a->sync_state = S_FAILED;
		snprintf(a->sync_msg, sizeof a->sync_msg, "pipe: %s", strerror(errno));
		fe_log_add(a, a->sync_msg);
		a->say(a->ui, "Could not start source update.", FE_SAY_SYNC);
		return;
	}
	SyncThreadArg *arg = xmalloc(sizeof *arg);
	snprintf(arg->action, sizeof arg->action, "%s", action);
	snprintf(arg->src, sizeof arg->src, "%s", a->src);
	snprintf(arg->branch, sizeof arg->branch, "%s", branch);
	arg->wfd = pfd[1];
	a->sync_cancel = 0;
	arg->cancel = &a->sync_cancel;
	int err = pthread_create(&a->sync_thr, NULL, sync_thread_fn, arg);
	if (err != 0) {
		close(pfd[0]);
		close(pfd[1]);
		free(arg);
		if (a->sync_job == SJ_BRANCHES)
			a->br_state = BR_FAILED;
		else
			a->sync_state = S_FAILED;
		snprintf(a->sync_msg, sizeof a->sync_msg, "pthread_create: %s", strerror(err));
		fe_log_add(a, a->sync_msg);
		a->say(a->ui, "Could not start source update.", FE_SAY_SYNC);
		return;
	}
	a->s.fd = pfd[0];
	a->s.pid = 1;
	if (a->sync_job == SJ_SYNC)
		a->sync_state = S_RUNNING;
#else
	char *argv[] = {a->self, "--sync", (char *)action, "--src", a->src, "--branch", (char *)branch, NULL};
	char cmd[PATH_MAX * 2 + 256];
	snprintf(cmd, sizeof cmd, "$ %s --sync %s --src %s --branch %s", a->self, action, a->src, branch);
	fe_log_add(a, "");
	fe_log_add(a, cmd);
	char err[256] = "";
	a->s.fd = spawn_piped(argv, &a->s.pid, err, sizeof err);
	if (a->s.fd < 0) {
		a->s.pid = 0;
		if (a->sync_job == SJ_BRANCHES) {
			a->br_state = BR_FAILED;
			snprintf(a->br_msg, sizeof a->br_msg, "%s", err);
		} else {
			a->sync_state = S_FAILED;
			snprintf(a->sync_msg, sizeof a->sync_msg, "%s", err);
		}
		fe_log_add(a, err);
		a->say(a->ui, "Could not start source update.", FE_SAY_SYNC);
		return;
	}
	if (a->sync_job == SJ_SYNC)
		a->sync_state = S_RUNNING;
#endif
}

void fe_branches_start(Fe *a)
{
	if (a->s.pid || a->b.pid)
		return;
	fe_branches_clear(a);
	a->br_state = BR_LISTING;
	a->br_msg[0] = 0;
	fe_sync_start(a, "branches");
}

int fe_branch_set(Fe *a, const char *name)
{
	if (!xspe_sync_branch_ok(name))
		return 0;
	snprintf(a->sync_branch, sizeof a->sync_branch, "%s", name);
	fe_conf_put(a, "sync.branch", strcmp(name, XSPE_SYNC_DEFAULT_BRANCH) ? name : NULL);
	return 1;
}

void fe_sync_stop(Fe *a)
{
	if (!a->s.pid)
		return;
#ifdef XSPE_SYNC_THREADED
	a->sync_cancel = 1;
	snprintf(a->sync_stage, sizeof a->sync_stage, "Stopping");
	fe_log_add(a, "== stopping source sync");
#else
	fe_child_stop(&a->s);
	a->sync_state = S_FAILED;
	snprintf(a->sync_msg, sizeof a->sync_msg, "Source sync stopped.");
	fe_log_add(a, "== source sync stopped");
#endif
}

static void fe_sync_end(Fe *a)
{
	int st = 0;
	if (a->sync_job == SJ_BRANCHES) {
#ifdef XSPE_SYNC_THREADED
		pthread_join(a->sync_thr, NULL);
#else
		child_wait(a->s.pid, &st);
#endif
		a->s.pid = 0;
		a->sync_job = SJ_SYNC;
		if (a->br_state == BR_LISTING) {
			a->br_state = BR_FAILED;
			if (!a->br_msg[0])
				snprintf(a->br_msg, sizeof a->br_msg, "The list of branches ended before its end (exit %d).",
					 st);
		}
		if (a->br_state == BR_FAILED)
			a->say(a->ui, a->br_msg, FE_SAY_SYNC);
		return;
	}
#ifdef XSPE_SYNC_THREADED
	pthread_join(a->sync_thr, NULL);
	a->s.pid = 0;
	if (a->sync_cancel && a->sync_state == S_RUNNING) {
		a->sync_state = S_FAILED;
		snprintf(a->sync_msg, sizeof a->sync_msg, "Source sync stopped.");
	}
#else
	child_wait(a->s.pid, &st);
	a->s.pid = 0;
#endif
	if (a->sync_state == S_RUNNING) {
		a->sync_state = st == 0 ? S_DONE : S_FAILED;
		if (!a->sync_msg[0])
			snprintf(a->sync_msg, sizeof a->sync_msg,
				 st == 0 ? "Sources synced." : "Source sync failed (exit %d).", st);
	}
	if (a->sync_state == S_DONE || a->sync_state == S_UP_TO_DATE)
		fe_reload_tree(a);
	a->say(a->ui, a->sync_msg[0] ? a->sync_msg : "Source sync finished.", FE_SAY_SYNC);
}

static void fe_child_line(Fe *a, int kind, const char *s)
{
	switch (kind) {
	case CH_BUILD:
		fe_build_line(a, s);
		break;
	case CH_GAME:
		fe_log_add(a, s);
		break;
	case CH_SYNC:
		fe_sync_line(a, s);
		break;
	default:
		fe_opts_line(a, s);
		break;
	}
}

/* the children's output there is now */
int fe_read_children(Fe *a)
{
	int got = 0;
	if (a->gdirs_moved) {
		/* the last save took over another list of folders */
		gdirs_load(a);
		fe_find_games(a);
		got = 1;
	}
	Child *cs[4] = {&a->b, &a->r, &a->o, &a->s};
	for (int k = 0; k < 4; k++) {
		Child *ch = cs[k];
		for (int i = 0; i < 64 && ch->fd >= 0; i++) {
			if (proc_poll(&ch->fd, 1, 0, NULL) <= 0)
				break;
			if (!fe_child_read(a, ch, k)) {
				if (k == CH_BUILD)
					fe_build_end(a);
				else if (k == CH_GAME)
					fe_game_end(a);
				else if (k == CH_SYNC)
					fe_sync_end(a);
				else {
					int st;
					child_wait(ch->pid, &st);
					ch->pid = 0;
					if (k == CH_OPTS && a->ostate == 1) {
						a->ostate = 3;
						snprintf(a->oerr, sizeof a->oerr, "the options ended before their end (exit %d)",
							 st);
					}
				}
				got = 1; /* its end changes what the screen says */
				break;
			}
			got = 1;
		}
	}
	return got;
}


static void say_none(void *ui, const char *s, int kind) { (void)ui, (void)s, (void)kind; }

void fe_init(Fe *a, const char *prog, const char *self, const char *src, const char *conf_file, int readconf,
	     int saveconf, const char *games)
{
	a->prog = prog, a->conf_file = conf_file;
	if (!a->say)
		a->say = say_none;
	snprintf(a->self, sizeof a->self, "%s", self);
	snprintf(a->src, sizeof a->src, "%s", src);
	a->b.fd = a->r.fd = a->o.fd = a->s.fd = -1;
	a->cur = -1;
	a->jobs = ncpu();
	snprintf(a->sync_branch, sizeof a->sync_branch, "%s", XSPE_SYNC_DEFAULT_BRANCH);
	a->follow = 1;
	a->saveconf = saveconf;
	if (readconf)
		fe_conf_load(a);
	/* --games DIR: the one folder of this run (the configuration keeps its own) */
	if (games) {
		char p[PATH_MAX];
		if (!realpath(games, p))
			snprintf(p, sizeof p, "%s", games);
		fe_gdir_clear(a);
		fe_gdir_push(a, p);
	}
	fe_find_games(a);
}

void fe_tree_read(FeTree *t)
{
	t->nmach = mach_list(t->src, &t->machs);
	t->ngroups = mach_groups(t->src, t->machs, t->nmach, &t->groups);
	xspe_sync_head(t->src, t->head, sizeof t->head);
}

void fe_tree_take(Fe *a, FeTree *t)
{
	free(a->machs);
	free(a->groups);
	a->machs = t->machs, a->nmach = t->nmach, a->groups = t->groups, a->ngroups = t->ngroups;
	t->machs = NULL, t->groups = NULL;
	snprintf(a->sync_head, sizeof a->sync_head, "%s", t->head);
	fe_find_kits(a);
	if (!a->nmach) {
		if (xspe_sync_supported()) {
			snprintf(a->msg, sizeof a->msg,
				 "xspe's source files are not in %s yet. Download them from %s now?",
				 a->src, XSPE_SYNC_DEFAULT_URL);
			a->ask = FE_ASK_SYNC;
		} else {
			snprintf(a->msg, sizeof a->msg,
				 "xspe's source files were not found in %s. Start this program from the xspe folder, "
				 "or with --src FOLDER.",
				 a->src);
			a->ask = FE_ASK_MSG;
		}
	}
}

int fe_choose_name(Fe *a, const char *machine, const char *mode)
{
	for (int i = 0; machine && i < a->nmach; i++)
		if (!strcmp(a->machs[i].name, machine)) {
			fe_choose(a, i);
			for (int k = 0; mode && k < a->machs[i].nmodes; k++)
				if (!strcmp(a->machs[i].modes[k], mode))
					a->modei = k;
			return 1;
		}
	return 0;
}

int fe_load_log(Fe *a, const char *path)
{
	FILE *f = fopen(path, "r");
	char l[4096];
	a->bmach = a->cur >= 0 ? a->cur : 0;
	a->phase = B_CONFIG;
	while (f && fgets(l, sizeof l, f)) {
		l[strcspn(l, "\r\n")] = 0;
		fe_build_line(a, l);
		if (!strncmp(l, "== made", 7))
			a->phase = B_DONE;
		else if (!strncmp(l, "== the build failed", 19))
			a->phase = B_FAILED;
	}
	if (!f)
		return -1;
	fclose(f);
	return 0;
}

void fe_quit(Fe *a)
{
	if (a->b.pid) {
		int st;
		child_kill(a->b.pid);
		child_wait(a->b.pid, &st);
		a->b.pid = 0;
	}
	if (a->r.pid) {
		int st;
		child_kill(a->r.pid);
		child_wait(a->r.pid, &st);
		a->r.pid = 0;
	}
	fe_child_stop(&a->o);
#ifdef XSPE_SYNC_THREADED
	if (a->s.pid) {
		a->sync_cancel = 1;
		if (a->s.fd >= 0)
			close(a->s.fd), a->s.fd = -1;
		pthread_join(a->sync_thr, NULL);
		a->s.pid = 0;
	}
#else
	fe_child_stop(&a->s);
#endif
}

int fe_picked(Fe *a, int st, const char *path)
{
	int r = FE_PICK_NONE;
	if (st == 1 && a->pick_key[0]) {
		fe_conf_put(a, a->pick_key, path);
		fe_commit_drop(a, "commit.");
		r = FE_PICK_SETTING;
		if (a->need_go) {
			a->need_go = 0;
			fe_game_start(a, a->need_game, a->need_kit, a->need_cons);
			return FE_PICK_STARTED;
		}
	} else if (st == 1) {
		/* a folder added to the others (xmb's Add a folder), or the one folder (--games) */
		if (!a->pick_add)
			fe_gdir_clear(a);
		if (fe_gdir_add(a, path) < 0)
			a->say(a->ui, "That folder is in the list already.", FE_SAY);
		r = FE_PICK_GAMES;
	} else if (st == 3) {
		snprintf(a->msg, sizeof a->msg,
			 a->pick_key[0] ? "The window to choose a file did not open (%s). Set Settings -> File "
					  "picker to Built-in to browse inside xspe."
					: "The window to choose a folder did not open (%s). Set Settings -> File "
					  "picker to Built-in, or start with --games FOLDER.",
			 path);
		a->ask = FE_ASK_MSG;
		r = FE_PICK_ERROR;
	}
	a->need_go = 0;
	return r;
}

/* the consoles that can play game G (a made kit), those its extension hints at first: their count, into OUT; the
   hinted ones' count in HINTED_N */
int fe_play_choices(const Fe *a, const Game *g, int *out, int max, int *hinted_n)
{
	int n = 0;
	*hinted_n = 0;
	char hint[64];
	snprintf(hint, sizeof hint, " %s ", g->ext->hint);
	for (int pass = 0; pass < 2; pass++)
		for (int i = 0; i < a->nmach && n < max; i++) {
			char key[40];
			snprintf(key, sizeof key, " %s ", a->machs[i].name);
			int hinted = strstr(hint, key) != NULL;
			if (hinted == !pass && !a->machs[i].refused[0] && fe_kit_for(a, a->machs[i].name, NULL)) {
				out[n++] = i;
				*hinted_n += hinted;
			}
		}
	return n;
}

/* 1 when the console I is listed: ALL, or one whose games the library has */
int fe_listed(const Fe *a, int i, int all)
{
	return all || (!a->machs[i].refused[0] && game_console(a->machs[i].name));
}

/* the kit's file name for M in MODE (kitname), from the CMake files as the build reads them: asked once for each
   console and mode */
const char *fe_kit_name(Fe *a, const MachInfo *m, const char *mode)
{
	char key[48];
	snprintf(key, sizeof key, "%s %s", m->name, mode);
	if (strcmp(a->kitfor, key)) {
		char *d = mach_describe(a->src, m->name, mode, a->kitname, sizeof a->kitname, NULL);
		free(d);
		snprintf(a->kitfor, sizeof a->kitfor, "%s", key);
	}
	return a->kitname;
}

/* how many of the console's options MODE shows (those of no mode, and its own), and how many it needs */
int fe_opts_shown(const Fe *a, const char *mode, int *needed)
{
	int mbit = mopts_mode_bit(mode), shown = 0;
	*needed = 0;
	for (int i = 0; i < a->mo.n; i++) {
		shown += a->mo.v[i].kind != MO_OTHER && (!a->mo.v[i].needs || (a->mo.v[i].needs & mbit));
		*needed += a->mo.v[i].kind != MO_OTHER && (a->mo.v[i].needs & mbit) != 0;
	}
	return shown;
}

/* the build's phase in plain words (BUF holds them when they have numbers) */
const char *fe_phase_words(const Fe *a, char *buf, size_t size)
{
	switch (a->phase) {
	case B_CONFIG:
		return "Getting ready...";
	case B_STEPS:
		snprintf(buf, size, "Making it: step %d of %d", a->step, a->total);
		return buf;
	case B_DONE:
		return "Done. It is ready to play.";
	case B_FAILED:
		return "Something went wrong.";
	case B_STOPPED:
		return "Stopped.";
	}
	return "";
}

/* the sync progress in plain words */
const char *fe_sync_phase_words(const Fe *a, char *buf, size_t size)
{
	if (a->sync_state == S_RUNNING) {
		if (a->sync_total > 0)
			snprintf(buf, size, "%s: %u / %u", a->sync_stage[0] ? a->sync_stage : "Syncing",
				 a->sync_done, a->sync_total);
		else
			snprintf(buf, size, "%s...", a->sync_stage[0] ? a->sync_stage : "Syncing");
		return buf;
	}
	if (a->sync_msg[0])
		return a->sync_msg;
	if (a->sync_head[0]) {
		snprintf(buf, size, "Commit %s", a->sync_head);
		return buf;
	}
	return a->nmach ? "Ready" : "Not downloaded";
}
