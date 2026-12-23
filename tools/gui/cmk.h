/* SPDX-License-Identifier: GPL-3.0-or-later
   cmk.h: the reader of the CMake language that tools/gui runs the build's own .cmake files with
   (README.md, "How a kit is built without CMake"). It knows the commands the files of src/ and cmake/ use, and
   records the targets and the custom commands, which build.c then runs. A command it does not know stops it,
   with the command's name. */
#ifndef GUI_CMK_H
#define GUI_CMK_H

#include <stddef.h>

typedef struct {
	char **v;
	size_t n, cap;
} Strs;

void strs_push(Strs *s, const char *x);
void strs_free(Strs *s);
char *xstrdup(const char *s);
void *xmalloc(size_t n);
/* an absolute path: from /, or on Windows from a drive (C:/) */
int path_is_abs(const char *p);
void *xrealloc(void *p, size_t n);

/* a custom command: OUTPUT, its COMMANDs (each an argument list), DEPENDS */
typedef struct {
	Strs outputs, depends, byproducts;
	Strs *cmds;
	size_t ncmds;
	char *workdir, *comment, *env;
	int done; /* build.c: run or found up to date */
} Rule;

enum { TGT_EXE, TGT_OBJLIB, TGT_CUSTOM, TGT_IMPORTED };

typedef struct {
	char *name;
	int kind;
	int all;          /* add_custom_target(... ALL) */
	char *srcdir, *bindir;
	Strs srcs;        /* as given: absolute, or relative to srcdir; generator expressions kept */
	Strs copts;       /* the directory's options when it was made, then its own */
	Strs defs, incs, lopts, libs, deps;
	Strs *cmds;       /* TGT_CUSTOM */
	size_t ncmds;
	Strs cdepends;    /* TGT_CUSTOM: DEPENDS */
	char *workdir, *comment;
	char *output_name;
	int built;        /* build.c */
} Target;

typedef struct Cmk Cmk;

/* the sink of message() and of the reader's own notes: kind is "STATUS", "WARNING", "NOTICE", "ERROR"... */
typedef void (*CmkSay)(void *user, const char *kind, const char *text);

Cmk *cmk_new(CmkSay say, void *user);
void cmk_free(Cmk *m);
/* a normal variable of the top scope, a cache entry */
void cmk_set(Cmk *m, const char *name, const char *value);
void cmk_cache(Cmk *m, const char *name, const char *value);
/* the value a reference ${name} gives (NULL: not defined) */
const char *cmk_get(Cmk *m, const char *name);
/* run a file as include() does (0), or as a directory's CMakeLists.txt (add_subdirectory). -1: an error,
   whose text cmk_error gives */
int cmk_include(Cmk *m, const char *path);
int cmk_subdir(Cmk *m, const char *srcdir, const char *bindir);
/* the top CMakeLists.txt of SRCDIR in the top scope, whose variables stay for cmk_get */
int cmk_project(Cmk *m, const char *srcdir, const char *bindir);
const char *cmk_error(Cmk *m);
/* the targets and the custom commands recorded */
Target *cmk_target(Cmk *m, const char *name);
size_t cmk_ntargets(Cmk *m);
Target *cmk_target_at(Cmk *m, size_t i);
Rule *cmk_rule_for(Cmk *m, const char *output);
/* a source file's COMPILE_OPTIONS (set_source_files_properties), or NULL */
const char *cmk_source_opts(Cmk *m, const char *path);
/* what its object waits for besides (OBJECT_DEPENDS, a list of files), or NULL */
const char *cmk_source_depends(Cmk *m, const char *path);
/* run `cmake [-D NAME=VALUE]... -P SCRIPT` or `cmake -E ...` as the CMake binary would: the exit status */
int cmk_main(int argc, char **argv, const char *self);

/* a cache entry the CMake files defined, as `cmake -LH` lists them: option() (BOOL), set(... CACHE TYPE DOC),
   and find_program/find_library/find_path/find_file (FILEPATH or PATH, CMake's own words for their doc unless
   DOC gives them); set_property(CACHE ... PROPERTY STRINGS) gives its choices, mark_as_advanced its advanced
   flag. FILE is the list file that defined it first, LINE its line. Its value is cmk_get's at the end */
typedef struct {
	char *name, *type, *doc, *def, *file;
	Strs strings;
	int advanced, line;
} CmkOpt;

size_t cmk_nopts(Cmk *m);
/* a cache entry's value (NULL: none) */
const char *cmk_cache_get(Cmk *m, const char *name);
const CmkOpt *cmk_opt(Cmk *m, size_t i);

/* the list helpers the build shares */
void list_split(const char *s, Strs *out);
char *list_join(const Strs *s, const char *sep);
int run_capture(char *const argv[], const char *dir, char **out, char **err, int quiet);
int sha256_file(const char *path, char hex[65]);
int sha512_file(const char *path, char hex[129]);

#endif
