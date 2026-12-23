/* SPDX-License-Identifier: GPL-3.0-or-later
   cmk.c: a reader of the CMake language for tools/gui (cmk.h). It runs the build's own files: src/files.cmake
   and what it includes, cmake/vklimits.cmake, cmake/hostcpu.cmake, cmake/kit.cmake, tools/ctil/CMakeLists.txt.
   Their decisions (the areas of a machine, the switches of a mode, the generated Lisp files, the C sources and
   flags) stay in those files: the GUI copies none of them.

   The language is as the CMake 3.31 documentation gives it ([CMAKE]: cmake-language(7), the commands of
   cmake-commands(7), the policies of the build's cmake_minimum_required set to NEW): arguments quoted, unquoted
   and in brackets, variable references nested, lists split at a semicolon, the scopes of a function and of a
   directory, a macro's arguments replaced in its text, if()'s operators in their order, the cache beside the
   normal variables (CMP0126). The commands are those the files use. A command that is not here stops the run,
   with its name and its place.
   Regular expressions are CMake's, with its matching (rx.c). */
#include "port.h"
#include "cmk.h"
#include "rx.h"
#include "proc.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <fnmatch.h>
#include <glob.h>
#include <limits.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include "spawn.h"
#include <unistd.h>

/* ---- memory, strings, lists ---- */

void *xmalloc(size_t n)
{
	void *p = malloc(n ? n : 1);
	if (!p) {
		fputs("gui: out of memory\n", stderr);
		exit(2);
	}
	return p;
}

void *xrealloc(void *p, size_t n)
{
	p = realloc(p, n ? n : 1);
	if (!p) {
		fputs("gui: out of memory\n", stderr);
		exit(2);
	}
	return p;
}

char *xstrdup(const char *s)
{
	size_t n = strlen(s) + 1;
	char *p = xmalloc(n);
	memcpy(p, s, n);
	return p;
}

static char *xstrndup(const char *s, size_t n)
{
	char *p = xmalloc(n + 1);
	memcpy(p, s, n);
	p[n] = 0;
	return p;
}

void strs_push(Strs *s, const char *x)
{
	if (s->n == s->cap) {
		s->cap = s->cap ? 2 * s->cap : 8;
		s->v = xrealloc(s->v, s->cap * sizeof *s->v);
	}
	s->v[s->n++] = xstrdup(x);
}

void strs_free(Strs *s)
{
	for (size_t i = 0; i < s->n; i++)
		free(s->v[i]);
	free(s->v);
	s->v = NULL;
	s->n = s->cap = 0;
}

static void strs_copy(Strs *to, const Strs *from)
{
	for (size_t i = 0; i < from->n; i++)
		strs_push(to, from->v[i]);
}

typedef struct {
	char *p;
	size_t n, cap;
} Buf;

static void buf_put(Buf *b, const char *s, size_t n)
{
	if (b->n + n + 1 > b->cap) {
		while (b->n + n + 1 > b->cap)
			b->cap = b->cap ? 2 * b->cap : 64;
		b->p = xrealloc(b->p, b->cap);
	}
	memcpy(b->p + b->n, s, n);
	b->n += n;
	b->p[b->n] = 0;
}

static void buf_puts(Buf *b, const char *s) { buf_put(b, s, strlen(s)); }
static void buf_putc(Buf *b, char c) { buf_put(b, &c, 1); }

static const char *buf_str(Buf *b)
{
	if (!b->p)
		buf_put(b, "", 0);
	return b->p;
}

static char *buf_take(Buf *b)
{
	buf_str(b);
	char *p = b->p;
	b->p = NULL;
	b->n = b->cap = 0;
	return p;
}

/* a list's elements, split at each semicolon that no backslash escapes; "" is the empty list, and empty
   elements between two semicolons stay (list(LENGTH "a;;b") is 3) */
void list_split(const char *s, Strs *out)
{
	if (!s || !*s)
		return;
	const char *e = s;
	for (;;) {
		Buf b = {0};
		const char *p = e;
		while (*p) {
			if (*p == '\\' && p[1] == ';') {
				buf_putc(&b, ';');
				p += 2;
				continue;
			}
			if (*p == ';')
				break;
			buf_putc(&b, *p++);
		}
		strs_push(out, buf_str(&b));
		free(b.p);
		if (!*p)
			break;
		e = p + 1;
	}
}

char *list_join(const Strs *s, const char *sep)
{
	Buf b = {0};
	for (size_t i = 0; i < s->n; i++) {
		if (i)
			buf_puts(&b, sep);
		buf_puts(&b, s->v[i]);
	}
	return buf_take(&b);
}

/* ---- a map of names to values; a value of NULL hides the name of an outer scope (unset) ---- */

typedef struct Ent {
	char *k, *v;
	struct Ent *next;
} Ent;

typedef struct {
	Ent **b;
	size_t nb, n;
} Map;

/* FNV-1a, 64 bits, cut to size_t (32 bits on i386: DOS) */
static size_t hash(const char *s)
{
	uint64_t h = 1469598103934665603u;
	while (*s)
		h = (h ^ (unsigned char)*s++) * 1099511628211u;
	return (size_t)h;
}

static Ent *map_find(const Map *m, const char *k)
{
	if (!m->nb)
		return NULL;
	for (Ent *e = m->b[hash(k) & (m->nb - 1)]; e; e = e->next)
		if (!strcmp(e->k, k))
			return e;
	return NULL;
}

static void map_put(Map *m, const char *k, const char *v)
{
	Ent *e = map_find(m, k);
	if (e) {
		free(e->v);
		e->v = v ? xstrdup(v) : NULL;
		return;
	}
	if (m->n + 1 > m->nb * 3 / 4) {
		size_t nb = m->nb ? 2 * m->nb : 64;
		Ent **b = calloc(nb, sizeof *b);
		if (!b)
			exit(2);
		for (size_t i = 0; i < m->nb; i++)
			for (Ent *x = m->b[i], *nx; x; x = nx) {
				nx = x->next;
				size_t h = hash(x->k) & (nb - 1);
				x->next = b[h];
				b[h] = x;
			}
		free(m->b);
		m->b = b;
		m->nb = nb;
	}
	e = xmalloc(sizeof *e);
	e->k = xstrdup(k);
	e->v = v ? xstrdup(v) : NULL;
	size_t h = hash(k) & (m->nb - 1);
	e->next = m->b[h];
	m->b[h] = e;
	m->n++;
}

static void map_free(Map *m)
{
	for (size_t i = 0; i < m->nb; i++)
		for (Ent *e = m->b[i], *n; e; e = n) {
			n = e->next;
			free(e->k);
			free(e->v);
			free(e);
		}
	free(m->b);
	m->b = NULL;
	m->nb = m->n = 0;
}

/* ---- the parsed files ---- */

enum { ARG_UNQUOTED, ARG_QUOTED, ARG_BRACKET };

typedef struct {
	char *text;
	int kind;
} Arg;

typedef struct {
	char *name; /* lower case */
	Arg *a;
	int na;
	int line;
	const char *file;
} Cmd;

typedef struct File {
	char *path;
	Cmd *c;
	int n;
	struct File *next;
} File;

typedef struct Def {
	char *name;
	Strs params;
	Cmd *c;
	int lo, hi;
	int macro;
	struct Def *next;
} Def;

typedef struct Scope {
	Map vars;
	struct Scope *up;
} Scope;

struct Cmk {
	CmkSay say;
	void *user;
	Scope *top, *cur;
	Map cache, props, guards, srcopts, srcdeps;
	Map regex; /* pattern -> index in rx */
	Rx **rx;
	size_t nrx;
	File *files;
	Def *defs;
	Target **tg;
	size_t ntg;
	Rule **rules;
	size_t nrules;
	char *err;
	int depth;
	const Cmd *at; /* the command running, for messages */
	CmkOpt *opts;  /* the cache entries the files defined (cmk.h) */
	size_t nopts;
};

enum { ST_OK, ST_BREAK, ST_CONTINUE, ST_RETURN, ST_FATAL };

static CmkOpt *opt_rec(Cmk *m, const char *name, const char *type, const char *doc, const char *def);

static int fail(Cmk *m, const char *fmt, ...)
{
	char text[4096];
	va_list ap;
	va_start(ap, fmt);
	vsnprintf(text, sizeof text, fmt, ap);
	va_end(ap);
	if (!m->err) {
		Buf b = {0};
		if (m->at) {
			char where[PATH_MAX + 64];
			snprintf(where, sizeof where, "%s:%d: %s(): ", m->at->file, m->at->line, m->at->name);
			buf_puts(&b, where);
		}
		buf_puts(&b, text);
		m->err = buf_take(&b);
	}
	return ST_FATAL;
}

static char *slurp(const char *path, size_t *len)
{
	FILE *f = fopen(path, "rb");
	if (!f)
		return NULL;
	Buf b = {0};
	char tmp[65536];
	size_t n;
	while ((n = fread(tmp, 1, sizeof tmp, f)) > 0)
		buf_put(&b, tmp, n);
	fclose(f);
	if (len)
		*len = b.n;
	return buf_take(&b);
}

/* a bracket's opening "[" "="* "[" at s: the count of "=", or -1 */
static int bracket_open(const char *s)
{
	if (*s != '[')
		return -1;
	int k = 0;
	s++;
	while (*s == '=')
		k++, s++;
	return *s == '[' ? k : -1;
}

/* past the closing "]" "="*k "]" from s: NULL when there is none */
static const char *bracket_close(const char *s, int k)
{
	for (; *s; s++) {
		if (*s != ']')
			continue;
		int j = 0;
		while (s[1 + j] == '=')
			j++;
		if (j == k && s[1 + j] == ']')
			return s;
	}
	return NULL;
}

static File *parse(Cmk *m, const char *path)
{
	for (File *f = m->files; f; f = f->next)
		if (!strcmp(f->path, path))
			return f;
	char *src = slurp(path, NULL);
	if (!src)
		return NULL;
	File *f = xmalloc(sizeof *f);
	memset(f, 0, sizeof *f);
	f->path = xstrdup(path);
	int cap = 0, line = 1;
	const char *s = src;
	for (;;) {
		/* space, newlines and comments between commands */
		for (;;) {
			while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n')
				line += *s++ == '\n';
			if (*s != '#')
				break;
			int k = bracket_open(s + 1);
			if (k >= 0) {
				const char *e = bracket_close(s + 3 + k, k);
				if (!e) {
					free(src);
					m->at = NULL;
					fail(m, "%s:%d: a bracket comment that does not end", path, line);
					return NULL;
				}
				for (const char *p = s; p < e; p++)
					line += *p == '\n';
				s = e + 2 + k;
			} else
				while (*s && *s != '\n')
					s++;
		}
		if (!*s)
			break;
		if (!(isalpha((unsigned char)*s) || *s == '_')) {
			free(src);
			m->at = NULL;
			fail(m, "%s:%d: a command name was expected", path, line);
			return NULL;
		}
		const char *n0 = s;
		while (isalnum((unsigned char)*s) || *s == '_')
			s++;
		Cmd c = {0};
		c.name = xstrndup(n0, (size_t)(s - n0));
		for (char *p = c.name; *p; p++)
			*p = (char)tolower((unsigned char)*p);
		c.line = line;
		c.file = f->path;
		while (*s == ' ' || *s == '\t')
			s++;
		if (*s != '(') {
			free(src);
			m->at = NULL;
			fail(m, "%s:%d: \"(\" was expected after %s", path, line, c.name);
			return NULL;
		}
		s++;
		int depth = 1, acap = 0;
		for (;;) {
			while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n' || *s == '#') {
				if (*s == '#') {
					int k = bracket_open(s + 1);
					if (k >= 0) {
						const char *e = bracket_close(s + 3 + k, k);
						if (!e)
							break;
						for (const char *p = s; p < e; p++)
							line += *p == '\n';
						s = e + 2 + k;
						continue;
					}
					while (*s && *s != '\n')
						s++;
					continue;
				}
				line += *s++ == '\n';
			}
			if (!*s) {
				free(src);
				m->at = NULL;
				fail(m, "%s:%d: %s( does not end", path, c.line, c.name);
				return NULL;
			}
			Arg a = {0};
			if (*s == ')') {
				s++;
				if (--depth == 0)
					break;
				a.text = xstrdup(")");
			} else if (*s == '(') {
				s++;
				depth++;
				a.text = xstrdup("(");
			} else if (*s == '"') {
				const char *b = ++s;
				while (*s && *s != '"') {
					if (*s == '\\' && s[1])
						s++;
					line += *s++ == '\n';
				}
				a.text = xstrndup(b, (size_t)(s - b));
				a.kind = ARG_QUOTED;
				if (*s)
					s++;
			} else if (bracket_open(s) >= 0) {
				int k = bracket_open(s);
				const char *b = s + 2 + k;
				if (*b == '\r' && b[1] == '\n')
					b += 2;
				else if (*b == '\n')
					b++;
				const char *e = bracket_close(b, k);
				if (!e) {
					free(src);
					m->at = NULL;
					fail(m, "%s:%d: a bracket argument that does not end", path, line);
					return NULL;
				}
				a.text = xstrndup(b, (size_t)(e - b));
				for (const char *p = s; p < e; p++)
					line += *p == '\n';
				a.kind = ARG_BRACKET;
				s = e + 2 + k;
			} else {
				/* unquoted, with the legacy quoted parts (-DX="a b") kept as they are written */
				const char *b = s;
				while (*s && !strchr(" \t\r\n()#", *s)) {
					if (*s == '\\' && s[1])
						s += 2;
					else if (*s == '"') {
						s++;
						while (*s && *s != '"') {
							if (*s == '\\' && s[1])
								s++;
							line += *s++ == '\n';
						}
						if (*s)
							s++;
					} else if (*s == '$' && s[1] == '{') {
						/* a reference may hold any character but its brace */
						int d = 0;
						for (; *s; s++) {
							if (*s == '{')
								d++;
							else if (*s == '}' && --d == 0) {
								s++;
								break;
							}
						}
					} else
						s++;
				}
				a.text = xstrndup(b, (size_t)(s - b));
			}
			if (c.na == acap) {
				acap = acap ? 2 * acap : 8;
				c.a = xrealloc(c.a, (size_t)acap * sizeof *c.a);
			}
			c.a[c.na++] = a;
		}
		if (f->n == cap) {
			cap = cap ? 2 * cap : 64;
			f->c = xrealloc(f->c, (size_t)cap * sizeof *f->c);
		}
		f->c[f->n++] = c;
	}
	free(src);
	f->next = m->files;
	m->files = f;
	return f;
}

/* ---- variables ---- */

static const char *lookup(Cmk *m, const char *name)
{
	for (Scope *s = m->cur; s; s = s->up) {
		Ent *e = map_find(&s->vars, name);
		if (e)
			return e->v;
	}
	Ent *e = map_find(&m->cache, name);
	return e ? e->v : NULL;
}

static const char *lookup_cache(Cmk *m, const char *name)
{
	Ent *e = map_find(&m->cache, name);
	return e ? e->v : NULL;
}

static void setvar(Cmk *m, const char *name, const char *v) { map_put(&m->cur->vars, name, v); }

static void setvar_parent(Cmk *m, const char *name, const char *v)
{
	Scope *up = m->cur->up;
	if (!up)
		return;
	/* the scope keeps the value it had: copy it in before the parent's changes */
	if (!map_find(&m->cur->vars, name)) {
		const char *old = NULL;
		for (Scope *s = up; s; s = s->up) {
			Ent *e = map_find(&s->vars, name);
			if (e) {
				old = e->v;
				break;
			}
		}
		map_put(&m->cur->vars, name, old);
	}
	map_put(&up->vars, name, v);
}

const char *cmk_get(Cmk *m, const char *name) { return lookup(m, name); }
const char *cmk_cache_get(Cmk *m, const char *name) { return lookup_cache(m, name); }
void cmk_set(Cmk *m, const char *name, const char *value) { map_put(&m->top->vars, name, value); }
void cmk_cache(Cmk *m, const char *name, const char *value) { map_put(&m->cache, name, value); }
const char *cmk_error(Cmk *m) { return m->err ? m->err : ""; }

/* ---- expansion: escapes and ${...}, $ENV{...}, $CACHE{...} ---- */

static void expand_ref(Cmk *m, const char **sp, Buf *out);

static int ref_start(const char *s)
{
	if (s[0] != '$')
		return 0;
	if (s[1] == '{')
		return 2;
	if (!strncmp(s + 1, "ENV{", 4))
		return 5;
	if (!strncmp(s + 1, "CACHE{", 6))
		return 7;
	return 0;
}

static void expand_text(Cmk *m, const char *s, Buf *out)
{
	while (*s) {
		if (*s == '\\' && s[1]) {
			char c = s[1];
			s += 2;
			switch (c) {
			case 'n': buf_putc(out, '\n'); break;
			case 't': buf_putc(out, '\t'); break;
			case 'r': buf_putc(out, '\r'); break;
			case ';': buf_puts(out, "\\;"); break;
			case '\n': break;
			default: buf_putc(out, c);
			}
		} else if (ref_start(s))
			expand_ref(m, &s, out);
		else
			buf_putc(out, *s++);
	}
}

static void expand_ref(Cmk *m, const char **sp, Buf *out)
{
	const char *s = *sp;
	int k = ref_start(s);
	int env = k == 5, cache = k == 7;
	s += k;
	Buf name = {0};
	while (*s && *s != '}') {
		if (ref_start(s))
			expand_ref(m, &s, &name);
		else
			buf_putc(&name, *s++);
	}
	if (*s == '}')
		s++;
	const char *n = buf_str(&name), *v;
	if (env)
		v = getenv(n);
	else if (cache)
		v = lookup_cache(m, n);
	else
		v = lookup(m, n);
	if (v)
		buf_puts(out, v);
	free(name.p);
	*sp = s;
}

static char *expand(Cmk *m, const char *s)
{
	Buf b = {0};
	expand_text(m, s, &b);
	return buf_take(&b);
}

/* an unquoted argument's elements: split at the semicolons, empty ones dropped */
static void split_unquoted(const char *v, Strs *out)
{
	const char *e = v;
	for (;;) {
		const char *p = e;
		while (*p && !(*p == ';' && (p == v || p[-1] != '\\')))
			p++;
		if (p > e) {
			char *x = xstrndup(e, (size_t)(p - e));
			strs_push(out, x);
			free(x);
		}
		if (!*p)
			break;
		e = p + 1;
	}
}

typedef struct {
	Strs v;
	int *q; /* quoted or bracket */
} QArgs;

static void args_eval(Cmk *m, const Cmd *c, Strs *out, int **quoted)
{
	size_t qcap = 0;
	if (quoted)
		*quoted = NULL;
	for (int i = 0; i < c->na; i++) {
		size_t before = out->n;
		if (c->a[i].kind == ARG_BRACKET)
			strs_push(out, c->a[i].text);
		else {
			char *v = expand(m, c->a[i].text);
			if (c->a[i].kind == ARG_QUOTED)
				strs_push(out, v);
			else
				split_unquoted(v, out);
			free(v);
		}
		if (quoted) {
			if (out->n > qcap) {
				qcap = out->cap;
				*quoted = xrealloc(*quoted, qcap * sizeof **quoted);
			}
			for (size_t j = before; j < out->n; j++)
				(*quoted)[j] = c->a[i].kind != ARG_UNQUOTED;
		}
	}
}

/* ---- regular expressions ---- */

static Rx *rx(Cmk *m, const char *pat)
{
	Ent *e = map_find(&m->regex, pat);
	if (e)
		return m->rx[atoi(e->v)];
	char msg[256];
	Rx *r = rx_compile(pat, msg, sizeof msg);
	if (!r) {
		fail(m, "the regular expression \"%s\": %s", pat, msg);
		return NULL;
	}
	m->rx = xrealloc(m->rx, (m->nrx + 1) * sizeof *m->rx);
	m->rx[m->nrx] = r;
	char idx[32];
	snprintf(idx, sizeof idx, "%zu", m->nrx++);
	map_put(&m->regex, pat, idx);
	return r;
}

/* match PAT in S from the start; sets CMAKE_MATCH_<n> as CMake does: 1 on a match */
static int rx_match(Cmk *m, Rx *r, const char *s, RxMatch *g, int notbol)
{
	return rx_exec(r, s, g, notbol);
}

static void set_matches(Cmk *m, const char *s, const RxMatch *g, int ok)
{
	char name[32];
	int count = 0;
	for (int i = 0; i < 10; i++) {
		snprintf(name, sizeof name, "CMAKE_MATCH_%d", i);
		if (ok && g[i].so >= 0) {
			char *v = xstrndup(s + g[i].so, (size_t)(g[i].eo - g[i].so));
			setvar(m, name, v);
			free(v);
			if (i)
				count = i;
		} else
			setvar(m, name, "");
	}
	snprintf(name, sizeof name, "%d", count);
	setvar(m, "CMAKE_MATCH_COUNT", name);
}

/* REGEX REPLACE: every match of R in S replaced, \0 to \9 in REPL its groups */
static char *rx_replace(Rx *r, const char *s, const char *repl)
{
	Buf b = {0};
	RxMatch g[10];
	const char *p = s;
	int flags = 0;
	while (*p || p == s) {
		if (!rx_exec(r, p, g, flags)) {
			buf_puts(&b, p);
			break;
		}
		buf_put(&b, p, (size_t)g[0].so);
		for (const char *q = repl; *q; q++) {
			if (*q == '\\' && q[1] >= '0' && q[1] <= '9') {
				int k = *++q - '0';
				if (g[k].so >= 0)
					buf_put(&b, p + g[k].so, (size_t)(g[k].eo - g[k].so));
			} else if (*q == '\\' && q[1])
				buf_putc(&b, *++q);
			else
				buf_putc(&b, *q);
		}
		if (g[0].eo == g[0].so) {
			/* an empty match: the next character is kept, and the search goes on past it */
			if (!p[g[0].eo]) {
				p += g[0].eo;
				break;
			}
			buf_putc(&b, p[g[0].eo]);
			p += g[0].eo + 1;
		} else
			p += g[0].eo;
		flags = 0; /* ^ matches again at each search's start, as cmake 3.31 does (CMP0186 is later) */
		if (!*p)
			break;
	}
	return buf_take(&b);
}

/* ---- if() and while() ---- */

static int is_number(const char *s, double *d)
{
	char *e;
	if (!*s)
		return 0;
	*d = strtod(s, &e);
	return *e == 0;
}

static int ieq(const char *a, const char *b)
{
	for (; *a && *b; a++, b++)
		if (toupper((unsigned char)*a) != toupper((unsigned char)*b))
			return 0;
	return *a == *b;
}

static int false_const(const char *v)
{
	size_t n = strlen(v);
	double d;
	if (!*v || ieq(v, "0") || ieq(v, "OFF") || ieq(v, "NO") || ieq(v, "FALSE") || ieq(v, "N") || ieq(v, "IGNORE") ||
	    ieq(v, "NOTFOUND"))
		return 1;
	if (n >= 9 && ieq(v + n - 9, "-NOTFOUND"))
		return 1;
	if (is_number(v, &d))
		return d == 0;
	return 0;
}

static int true_const(const char *v)
{
	double d;
	if (ieq(v, "1") || ieq(v, "ON") || ieq(v, "YES") || ieq(v, "TRUE") || ieq(v, "Y"))
		return 1;
	return is_number(v, &d) && d != 0;
}

typedef struct {
	Cmk *m;
	char **a;
	int *q;
	int n, i;
	int err;
} Cond;

static int c_is(Cond *c, const char *kw)
{
	return c->i < c->n && !c->q[c->i] && !strcmp(c->a[c->i], kw);
}

/* an operand: an unquoted name of a variable gives its value */
static const char *c_value(Cond *c, int i)
{
	if (!c->q[i]) {
		const char *v = lookup(c->m, c->a[i]);
		if (v)
			return v;
	}
	return c->a[i];
}

static int c_truth(Cond *c, int i)
{
	const char *s = c->a[i];
	if (true_const(s))
		return 1;
	if (false_const(s))
		return 0;
	if (c->q[i])
		return 0;
	const char *v = lookup(c->m, s);
	return v && !false_const(v);
}

/* versions as CMake compares them: numbers separated by dots, a missing one 0 */
static int vercmp(const char *a, const char *b)
{
	while (*a || *b) {
		unsigned long x = strtoul(a, (char **)&a, 10), y = strtoul(b, (char **)&b, 10);
		if (x != y)
			return x < y ? -1 : 1;
		while (*a && *a != '.')
			a++;
		while (*b && *b != '.')
			b++;
		if (*a == '.')
			a++;
		if (*b == '.')
			b++;
	}
	return 0;
}

static int c_or(Cond *c);

static Target *find_target(Cmk *m, const char *name);

static int c_prim(Cond *c)
{
	Cmk *m = c->m;
	if (c->i >= c->n) {
		c->err = 1;
		return 0;
	}
	if (c_is(c, "(")) {
		c->i++;
		int v = c_or(c);
		if (!c_is(c, ")"))
			c->err = 1;
		c->i++;
		return v;
	}
	static const char *unary[] = {"EXISTS", "DEFINED", "COMMAND", "IS_DIRECTORY", "IS_ABSOLUTE", "TARGET",
				      "POLICY", "IS_SYMLINK", "IS_READABLE", "TEST", NULL};
	for (int k = 0; unary[k]; k++)
		if (c_is(c, unary[k]) && c->i + 1 < c->n) {
			const char *op = unary[k], *x = c->a[c->i + 1];
			struct stat st;
			c->i += 2;
			if (!strcmp(op, "EXISTS"))
				return *x && stat(x, &st) == 0;
			if (!strcmp(op, "IS_DIRECTORY"))
				return *x && stat(x, &st) == 0 && S_ISDIR(st.st_mode);
			if (!strcmp(op, "IS_SYMLINK"))
				return *x && lstat(x, &st) == 0 && S_ISLNK(st.st_mode);
			if (!strcmp(op, "IS_READABLE"))
				return *x && access(x, R_OK) == 0;
			if (!strcmp(op, "IS_ABSOLUTE"))
				return path_is_abs(x);
			if (!strcmp(op, "POLICY"))
				return 1;
			if (!strcmp(op, "TEST"))
				return 0;
			if (!strcmp(op, "TARGET"))
				return find_target(m, x) != NULL;
			if (!strcmp(op, "COMMAND")) {
				for (Def *d = m->defs; d; d = d->next)
					if (ieq(d->name, x))
						return 1;
				return 0;
			}
			/* DEFINED */
			if (!strncmp(x, "CACHE{", 6) || !strncmp(x, "ENV{", 4)) {
				int env = x[0] == 'E';
				char *n = xstrdup(x + (env ? 4 : 6));
				size_t l = strlen(n);
				if (l && n[l - 1] == '}')
					n[l - 1] = 0;
				int r = env ? getenv(n) != NULL : lookup_cache(m, n) != NULL;
				free(n);
				return r;
			}
			return lookup(m, x) != NULL;
		}
	int left = c->i++;
	static const char *binary[] = {"STREQUAL", "STRLESS", "STRGREATER", "STRLESS_EQUAL", "STRGREATER_EQUAL",
				       "EQUAL", "LESS", "GREATER", "LESS_EQUAL", "GREATER_EQUAL", "VERSION_EQUAL",
				       "VERSION_LESS", "VERSION_GREATER", "VERSION_LESS_EQUAL",
				       "VERSION_GREATER_EQUAL", "MATCHES", "IN_LIST", "PATH_EQUAL",
				       "IS_NEWER_THAN", NULL};
	for (int k = 0; binary[k]; k++)
		if (c_is(c, binary[k])) {
			const char *op = binary[k];
			if (c->i + 1 >= c->n) {
				c->err = 1;
				return 0;
			}
			int right = c->i + 1;
			c->i += 2;
			const char *a = c_value(c, left), *b = c_value(c, right);
			if (!strcmp(op, "MATCHES")) {
				Rx *r = rx(m, c->a[right]);
				RxMatch g[10];
				if (!r) {
					c->err = 2;
					return 0;
				}
				int ok = rx_match(m, r, a, g, 0);
				set_matches(m, a, g, ok);
				return ok;
			}
			if (!strcmp(op, "IN_LIST")) {
				const char *l = lookup(m, c->a[right]);
				Strs s = {0};
				list_split(l, &s);
				int found = 0;
				for (size_t j = 0; j < s.n && !found; j++)
					found = !strcmp(s.v[j], a);
				strs_free(&s);
				return found;
			}
			if (!strncmp(op, "STR", 3)) {
				int r = strcmp(a, b);
				if (!strcmp(op, "STREQUAL"))
					return r == 0;
				if (!strcmp(op, "STRLESS"))
					return r < 0;
				if (!strcmp(op, "STRGREATER"))
					return r > 0;
				if (!strcmp(op, "STRLESS_EQUAL"))
					return r <= 0;
				return r >= 0;
			}
			if (!strcmp(op, "PATH_EQUAL"))
				return !strcmp(a, b);
			if (!strcmp(op, "IS_NEWER_THAN")) {
				struct stat sa, sb;
				if (stat(a, &sa) || stat(b, &sb))
					return 1;
				return sa.st_mtime >= sb.st_mtime;
			}
			if (!strncmp(op, "VERSION_", 8)) {
				int r = vercmp(a, b);
				op += 8;
				if (!strcmp(op, "EQUAL"))
					return r == 0;
				if (!strcmp(op, "LESS"))
					return r < 0;
				if (!strcmp(op, "GREATER"))
					return r > 0;
				if (!strcmp(op, "LESS_EQUAL"))
					return r <= 0;
				return r >= 0;
			}
			double x, y;
			if (!is_number(a, &x) || !is_number(b, &y))
				return 0;
			if (!strcmp(op, "EQUAL"))
				return x == y;
			if (!strcmp(op, "LESS"))
				return x < y;
			if (!strcmp(op, "GREATER"))
				return x > y;
			if (!strcmp(op, "LESS_EQUAL"))
				return x <= y;
			return x >= y;
		}
	return c_truth(c, left);
}

static int c_not(Cond *c)
{
	if (c_is(c, "NOT")) {
		c->i++;
		return !c_not(c);
	}
	return c_prim(c);
}

static int c_and(Cond *c)
{
	int v = c_not(c);
	while (c_is(c, "AND")) {
		c->i++;
		int r = c_not(c);
		v = v && r;
	}
	return v;
}

static int c_or(Cond *c)
{
	int v = c_and(c);
	while (c_is(c, "OR")) {
		c->i++;
		int r = c_and(c);
		v = v || r;
	}
	return v;
}

/* 1, 0, or -1 with the error set */
static int condition(Cmk *m, const Cmd *cmd)
{
	Strs a = {0};
	int *q = NULL;
	args_eval(m, cmd, &a, &q);
	if (!a.n) {
		free(q);
		return 0;
	}
	Cond c = {m, a.v, q, (int)a.n, 0, 0};
	int v = c_or(&c);
	if (!c.err && c.i != c.n)
		c.err = 1;
	if (c.err == 1) {
		char *t = list_join(&a, " ");
		fail(m, "a condition it cannot read: %s", t);
		free(t);
	}
	int bad = c.err;
	strs_free(&a);
	free(q);
	return bad ? -1 : v;
}

/* ---- math(EXPR) ---- */

typedef struct {
	const char *s;
	int err;
} Ex;

static void ex_ws(Ex *e)
{
	while (*e->s == ' ' || *e->s == '\t')
		e->s++;
}

static int64_t ex_or(Ex *e);

static int64_t ex_atom(Ex *e)
{
	ex_ws(e);
	if (*e->s == '(') {
		e->s++;
		int64_t v = ex_or(e);
		ex_ws(e);
		if (*e->s == ')')
			e->s++;
		else
			e->err = 1;
		return v;
	}
	if (*e->s == '-') {
		e->s++;
		return -ex_atom(e);
	}
	if (*e->s == '+') {
		e->s++;
		return ex_atom(e);
	}
	if (*e->s == '~') {
		e->s++;
		return ~ex_atom(e);
	}
	char *end;
	int64_t v;
	if (e->s[0] == '0' && (e->s[1] == 'x' || e->s[1] == 'X'))
		v = (int64_t)strtoull(e->s + 2, &end, 16);
	else
		v = (int64_t)strtoll(e->s, &end, 10);
	if (end == e->s)
		e->err = 1;
	e->s = end;
	return v;
}

static int64_t ex_mul(Ex *e)
{
	int64_t v = ex_atom(e);
	for (;;) {
		ex_ws(e);
		char o = *e->s;
		if (o != '*' && o != '/' && o != '%')
			return v;
		e->s++;
		int64_t r = ex_atom(e);
		if ((o == '/' || o == '%') && r == 0) {
			e->err = 1;
			return 0;
		}
		v = o == '*' ? (int64_t)((uint64_t)v * (uint64_t)r) : o == '/' ? v / r : v % r;
	}
}

static int64_t ex_add(Ex *e)
{
	int64_t v = ex_mul(e);
	for (;;) {
		ex_ws(e);
		char o = *e->s;
		if (o != '+' && o != '-')
			return v;
		e->s++;
		int64_t r = ex_mul(e);
		v = (int64_t)(o == '+' ? (uint64_t)v + (uint64_t)r : (uint64_t)v - (uint64_t)r);
	}
}

static int64_t ex_shift(Ex *e)
{
	int64_t v = ex_add(e);
	for (;;) {
		ex_ws(e);
		if (!((e->s[0] == '<' && e->s[1] == '<') || (e->s[0] == '>' && e->s[1] == '>')))
			return v;
		int left = e->s[0] == '<';
		e->s += 2;
		int64_t r = ex_add(e);
		v = left ? (int64_t)((uint64_t)v << r) : v >> r;
	}
}

static int64_t ex_band(Ex *e)
{
	int64_t v = ex_shift(e);
	for (;;) {
		ex_ws(e);
		if (*e->s != '&')
			return v;
		e->s++;
		v &= ex_shift(e);
	}
}

static int64_t ex_xor(Ex *e)
{
	int64_t v = ex_band(e);
	for (;;) {
		ex_ws(e);
		if (*e->s != '^')
			return v;
		e->s++;
		v ^= ex_band(e);
	}
}

static int64_t ex_or(Ex *e)
{
	int64_t v = ex_xor(e);
	for (;;) {
		ex_ws(e);
		if (*e->s != '|')
			return v;
		e->s++;
		v |= ex_xor(e);
	}
}

/* ---- a small JSON reader for string(JSON): a value's span ---- */

static const char *js_ws(const char *s)
{
	while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n')
		s++;
	return s;
}

/* past the value at s, or NULL */
static const char *js_skip(const char *s)
{
	s = js_ws(s);
	if (*s == '"') {
		for (s++; *s && *s != '"'; s++)
			if (*s == '\\' && s[1])
				s++;
		return *s ? s + 1 : NULL;
	}
	if (*s == '{' || *s == '[') {
		char close = *s == '{' ? '}' : ']';
		s = js_ws(s + 1);
		if (*s == close)
			return s + 1;
		for (;;) {
			if (close == '}') {
				s = js_skip(s);
				if (!s)
					return NULL;
				s = js_ws(s);
				if (*s != ':')
					return NULL;
				s++;
			}
			s = js_skip(s);
			if (!s)
				return NULL;
			s = js_ws(s);
			if (*s == ',') {
				s++;
				continue;
			}
			return *s == close ? s + 1 : NULL;
		}
	}
	const char *b = s;
	while (*s && !strchr(",}] \t\r\n", *s))
		s++;
	return s > b ? s : NULL;
}

static char *js_string(const char *s)
{
	Buf b = {0};
	for (s++; *s && *s != '"'; s++) {
		if (*s != '\\') {
			buf_putc(&b, *s);
			continue;
		}
		s++;
		switch (*s) {
		case 'n': buf_putc(&b, '\n'); break;
		case 't': buf_putc(&b, '\t'); break;
		case 'r': buf_putc(&b, '\r'); break;
		case 'b': buf_putc(&b, '\b'); break;
		case 'f': buf_putc(&b, '\f'); break;
		case 'u': {
			unsigned u = (unsigned)strtoul((char[5]){s[1], s[2], s[3], s[4], 0}, NULL, 16);
			s += 4;
			if (u < 0x80)
				buf_putc(&b, (char)u);
			else if (u < 0x800) {
				buf_putc(&b, (char)(0xC0 | u >> 6));
				buf_putc(&b, (char)(0x80 | (u & 63)));
			} else {
				buf_putc(&b, (char)(0xE0 | u >> 12));
				buf_putc(&b, (char)(0x80 | (u >> 6 & 63)));
				buf_putc(&b, (char)(0x80 | (u & 63)));
			}
			break;
		}
		default: buf_putc(&b, *s);
		}
	}
	return buf_take(&b);
}

/* the member or element KEY of the object or array at s: its start, or NULL */
static const char *js_child(const char *s, const char *key)
{
	s = js_ws(s);
	if (*s == '{') {
		s = js_ws(s + 1);
		while (*s == '"') {
			char *k = js_string(s);
			s = js_ws(js_skip(s));
			if (*s != ':') {
				free(k);
				return NULL;
			}
			s = js_ws(s + 1);
			int hit = !strcmp(k, key);
			free(k);
			if (hit)
				return s;
			s = js_skip(s);
			if (!s)
				return NULL;
			s = js_ws(s);
			if (*s == ',')
				s = js_ws(s + 1);
		}
		return NULL;
	}
	if (*s == '[') {
		char *e;
		long idx = strtol(key, &e, 10);
		if (*e)
			return NULL;
		s = js_ws(s + 1);
		for (long i = 0; *s && *s != ']'; i++) {
			if (i == idx)
				return s;
			s = js_skip(s);
			if (!s)
				return NULL;
			s = js_ws(s);
			if (*s == ',')
				s = js_ws(s + 1);
		}
	}
	return NULL;
}

/* ---- files and processes ---- */

/* an absolute path: from /, or on Windows from a drive (C:/, C:\\) */
int path_is_abs(const char *p)
{
#ifdef _WIN32
	if (((p[0] | 32) >= 'a' && (p[0] | 32) <= 'z') && p[1] == ':' && (p[2] == '/' || p[2] == '\\'))
		return 1;
#endif
	return p[0] == '/';
}

static char *path_join(const char *base, const char *p)
{
	if (path_is_abs(p) || !base || !*base)
		return xstrdup(p);
	Buf b = {0};
	buf_puts(&b, base);
	if (b.n && b.p[b.n - 1] != '/')
		buf_putc(&b, '/');
	buf_puts(&b, p);
	return buf_take(&b);
}

/* "." and "x/.." taken out of an absolute path, as CMake does with the path of an included file */
static void collapse(char *p)
{
	if (!path_is_abs(p))
		return;
	char *out = p + 1;
	const char *s = p + 1;
	while (*s) {
		const char *e = strchr(s, '/');
		size_t n = e ? (size_t)(e - s) : strlen(s);
		int last = !e;
		if (n == 0 || (n == 1 && s[0] == '.')) {
			/* nothing */
		} else if (n == 2 && s[0] == '.' && s[1] == '.') {
			if (out > p + 1) {
				out--;
				while (out > p + 1 && out[-1] != '/')
					out--;
			}
		} else {
			memmove(out, s, n);
			out += n;
			if (last)
				break;
			*out++ = '/';
		}
		if (last)
			break;
		s += n + 1;
	}
	if (out > p + 1 && out[-1] == '/')
		out--;
	*out = 0;
}

static const char *cur_src(Cmk *m)
{
	const char *d = lookup(m, "CMAKE_CURRENT_SOURCE_DIR");
	return d ? d : "";
}

static const char *cur_bin(Cmk *m)
{
	const char *d = lookup(m, "CMAKE_CURRENT_BINARY_DIR");
	return d ? d : "";
}

static int mkdir_p(const char *path)
{
	char *p = xstrdup(path);
	for (char *s = p + 1; *s; s++)
		if (*s == '/') {
			*s = 0;
			mkdir(p, 0777);
			*s = '/';
		}
	int rc = mkdir(p, 0777);
	free(p);
	return rc == 0 || errno == EEXIST ? 0 : -1;
}

static int write_file(const char *path, const char *text, size_t n, const char *mode)
{
	char *dir = xstrdup(path);
	char *slash = strrchr(dir, '/');
	if (slash && slash != dir) {
		*slash = 0;
		mkdir_p(dir);
	}
	free(dir);
	FILE *f = fopen(path, mode);
	if (!f)
		return -1;
	size_t w = fwrite(text, 1, n, f);
	return fclose(f) == 0 && w == n ? 0 : -1;
}

/* write only when the bytes differ, so that what depends on the file is not made again */
static int write_if_changed(const char *path, const char *text)
{
	size_t n;
	char *old = slurp(path, &n);
	int same = old && n == strlen(text) && !memcmp(old, text, n);
	free(old);
	return same ? 0 : write_file(path, text, strlen(text), "wb");
}

/* run ARGV in DIR: its output into *out and *err (NULL: passed through, or dropped when quiet). The exit status,
   or 128 + the signal that ended it, or -1 when it could not run */
int run_capture(char *const argv[], const char *dir, char **out, char **err, int quiet)
{
#ifdef __DJGPP__
	/* DOS: the command to its end (spawn.h), its output and errors through one file read back as the output */
	const char *tmp = getenv("TMPDIR") ? getenv("TMPDIR") : ".";
	char fo[PATH_MAX];
	snprintf(fo, sizeof fo, "%s/gui-out.txt", tmp);
	int dst = dos_run(argv, dir, out || err || quiet ? fo : NULL);
	size_t len;
	if (out && !(*out = slurp(fo, &len)))
		*out = xstrdup("");
	if (err)
		*err = xstrdup("");
	remove(fo);
	return WEXITSTATUS(dst);
#else
	int fo = -1, fe = -1;
	char msg[512];
	Proc pid = proc_start(argv, dir, PROC_SEARCH | (quiet ? PROC_QUIET : 0), out ? &fo : NULL, err ? &fe : NULL, msg,
			      sizeof msg);
	if (!pid) {
		/* not started (Windows: CreateProcess found no program): 127, as POSIX's child that execvp failed in */
		fprintf(stderr, "%s\n", msg);
		return 127;
	}
	Buf bo = {0}, be = {0};
	while (fo >= 0 || fe >= 0) {
		int fds[2], n = 0, ready[2];
		if (fo >= 0)
			fds[n++] = fo;
		if (fe >= 0)
			fds[n++] = fe;
		if (proc_poll(fds, n, -1, ready) < 0)
			break;
		for (int k = 0; k < n; k++) {
			if (!ready[k])
				continue;
			char tmp[8192];
			int r = (int)read(fds[k], tmp, sizeof tmp);
			Buf *b = fds[k] == fo ? &bo : &be;
			if (r > 0) {
				buf_put(b, tmp, (size_t)r);
			} else {
				close(fds[k]);
				if (fds[k] == fo)
					fo = -1;
				else
					fe = -1;
			}
		}
	}
	int st = proc_wait(pid);
	if (out)
		*out = buf_take(&bo);
	if (err)
		*err = buf_take(&be);
	return st;
#endif
}

/* ---- SHA-512, for file(SHA512) (FIPS 180-4, [FIPS180]) ---- */

static const uint64_t K512[80] = {
	0x428a2f98d728ae22ull, 0x7137449123ef65cdull, 0xb5c0fbcfec4d3b2full, 0xe9b5dba58189dbbcull, 0x3956c25bf348b538ull,
	0x59f111f1b605d019ull, 0x923f82a4af194f9bull, 0xab1c5ed5da6d8118ull, 0xd807aa98a3030242ull, 0x12835b0145706fbeull,
	0x243185be4ee4b28cull, 0x550c7dc3d5ffb4e2ull, 0x72be5d74f27b896full, 0x80deb1fe3b1696b1ull, 0x9bdc06a725c71235ull,
	0xc19bf174cf692694ull, 0xe49b69c19ef14ad2ull, 0xefbe4786384f25e3ull, 0x0fc19dc68b8cd5b5ull, 0x240ca1cc77ac9c65ull,
	0x2de92c6f592b0275ull, 0x4a7484aa6ea6e483ull, 0x5cb0a9dcbd41fbd4ull, 0x76f988da831153b5ull, 0x983e5152ee66dfabull,
	0xa831c66d2db43210ull, 0xb00327c898fb213full, 0xbf597fc7beef0ee4ull, 0xc6e00bf33da88fc2ull, 0xd5a79147930aa725ull,
	0x06ca6351e003826full, 0x142929670a0e6e70ull, 0x27b70a8546d22ffcull, 0x2e1b21385c26c926ull, 0x4d2c6dfc5ac42aedull,
	0x53380d139d95b3dfull, 0x650a73548baf63deull, 0x766a0abb3c77b2a8ull, 0x81c2c92e47edaee6ull, 0x92722c851482353bull,
	0xa2bfe8a14cf10364ull, 0xa81a664bbc423001ull, 0xc24b8b70d0f89791ull, 0xc76c51a30654be30ull, 0xd192e819d6ef5218ull,
	0xd69906245565a910ull, 0xf40e35855771202aull, 0x106aa07032bbd1b8ull, 0x19a4c116b8d2d0c8ull, 0x1e376c085141ab53ull,
	0x2748774cdf8eeb99ull, 0x34b0bcb5e19b48a8ull, 0x391c0cb3c5c95a63ull, 0x4ed8aa4ae3418acbull, 0x5b9cca4f7763e373ull,
	0x682e6ff3d6b2b8a3ull, 0x748f82ee5defb2fcull, 0x78a5636f43172f60ull, 0x84c87814a1f0ab72ull, 0x8cc702081a6439ecull,
	0x90befffa23631e28ull, 0xa4506cebde82bde9ull, 0xbef9a3f7b2c67915ull, 0xc67178f2e372532bull, 0xca273eceea26619cull,
	0xd186b8c721c0c207ull, 0xeada7dd6cde0eb1eull, 0xf57d4f7fee6ed178ull, 0x06f067aa72176fbaull, 0x0a637dc5a2c898a6ull,
	0x113f9804bef90daeull, 0x1b710b35131c471bull, 0x28db77f523047d84ull, 0x32caab7b40c72493ull, 0x3c9ebe0a15c9bebcull,
	0x431d67c49c100d4cull, 0x4cc5d4becb3e42b6ull, 0x597f299cfc657e2aull, 0x5fcb6fab3ad6faecull, 0x6c44198c4a475817ull};

static uint64_t ror64(uint64_t x, int n) { return x >> n | x << (64 - n); }

static void sha512_block(uint64_t h[8], const unsigned char *p)
{
	uint64_t w[80];
	for (int i = 0; i < 16; i++) {
		w[i] = 0;
		for (int j = 0; j < 8; j++)
			w[i] = w[i] << 8 | p[8 * i + j];
	}
	for (int i = 16; i < 80; i++) {
		uint64_t s0 = ror64(w[i - 15], 1) ^ ror64(w[i - 15], 8) ^ w[i - 15] >> 7;
		uint64_t s1 = ror64(w[i - 2], 19) ^ ror64(w[i - 2], 61) ^ w[i - 2] >> 6;
		w[i] = w[i - 16] + s0 + w[i - 7] + s1;
	}
	uint64_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], k = h[7];
	for (int i = 0; i < 80; i++) {
		uint64_t t1 = k + (ror64(e, 14) ^ ror64(e, 18) ^ ror64(e, 41)) + ((e & f) ^ (~e & g)) + K512[i] + w[i];
		uint64_t t2 = (ror64(a, 28) ^ ror64(a, 34) ^ ror64(a, 39)) + ((a & b) ^ (a & c) ^ (b & c));
		k = g, g = f, f = e, e = d + t1, d = c, c = b, b = a, a = t1 + t2;
	}
	h[0] += a, h[1] += b, h[2] += c, h[3] += d, h[4] += e, h[5] += f, h[6] += g, h[7] += k;
}

int sha512_file(const char *path, char hex[129])
{
	FILE *f = fopen(path, "rb");
	if (!f)
		return -1;
	uint64_t h[8] = {0x6a09e667f3bcc908ull, 0xbb67ae8584caa73bull, 0x3c6ef372fe94f82bull, 0xa54ff53a5f1d36f1ull,
			 0x510e527fade682d1ull, 0x9b05688c2b3e6c1full, 0x1f83d9abfb41bd6bull, 0x5be0cd19137e2179ull};
	unsigned char blk[128];
	uint64_t total = 0;
	size_t n;
	while ((n = fread(blk, 1, 128, f)) == 128) {
		sha512_block(h, blk);
		total += 128;
	}
	fclose(f);
	total += n;
	unsigned char tail[256] = {0};
	memcpy(tail, blk, n);
	tail[n] = 0x80;
	size_t len = n + 1 + 16 <= 128 ? 128 : 256;
	uint64_t bits = total * 8;
	for (int i = 0; i < 8; i++)
		tail[len - 1 - i] = (unsigned char)(bits >> (8 * i));
	sha512_block(h, tail);
	if (len == 256)
		sha512_block(h, tail + 128);
	for (int i = 0; i < 8; i++)
		snprintf(hex + 16 * i, 17, "%016llx", (unsigned long long)h[i]);
	return 0;
}

/* ---- SHA-256, for file(SHA256) and string(SHA256) (FIPS 180-4, [FIPS180]) ---- */

static const uint32_t K256[64] = {
	0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
	0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
	0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
	0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
	0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
	0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
	0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
	0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u};

static uint32_t ror32(uint32_t x, int n) { return x >> n | x << (32 - n); }

static void sha256_block(uint32_t h[8], const unsigned char *p)
{
	uint32_t w[64];
	for (int i = 0; i < 16; i++)
		w[i] = (uint32_t)p[4 * i] << 24 | (uint32_t)p[4 * i + 1] << 16 | (uint32_t)p[4 * i + 2] << 8 |
		       (uint32_t)p[4 * i + 3];
	for (int i = 16; i < 64; i++) {
		uint32_t s0 = ror32(w[i - 15], 7) ^ ror32(w[i - 15], 18) ^ w[i - 15] >> 3;
		uint32_t s1 = ror32(w[i - 2], 17) ^ ror32(w[i - 2], 19) ^ w[i - 2] >> 10;
		w[i] = w[i - 16] + s0 + w[i - 7] + s1;
	}
	uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], k = h[7];
	for (int i = 0; i < 64; i++) {
		uint32_t t1 = k + (ror32(e, 6) ^ ror32(e, 11) ^ ror32(e, 25)) + ((e & f) ^ (~e & g)) + K256[i] + w[i];
		uint32_t t2 = (ror32(a, 2) ^ ror32(a, 13) ^ ror32(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
		k = g, g = f, f = e, e = d + t1, d = c, c = b, b = a, a = t1 + t2;
	}
	h[0] += a, h[1] += b, h[2] += c, h[3] += d, h[4] += e, h[5] += f, h[6] += g, h[7] += k;
}

static const uint32_t sha256_start[8] = {0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
					 0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u};

/* the last N bytes (below 64) of a text of TOTAL, and the digest as HEX */
static void sha256_end(uint32_t h[8], const unsigned char *last, size_t n, uint64_t total, char hex[65])
{
	unsigned char tail[128] = {0};
	memcpy(tail, last, n);
	tail[n] = 0x80;
	size_t len = n + 1 + 8 <= 64 ? 64 : 128;
	uint64_t bits = total * 8;
	for (int i = 0; i < 8; i++)
		tail[len - 1 - i] = (unsigned char)(bits >> (8 * i));
	sha256_block(h, tail);
	if (len == 128)
		sha256_block(h, tail + 64);
	for (int i = 0; i < 8; i++)
		snprintf(hex + 8 * i, 9, "%08x", (unsigned)h[i]);
}

static void sha256_text(const char *s, char hex[65])
{
	uint32_t h[8];
	size_t n = strlen(s), at = 0;
	memcpy(h, sha256_start, sizeof h);
	for (; n - at >= 64; at += 64)
		sha256_block(h, (const unsigned char *)s + at);
	sha256_end(h, (const unsigned char *)s + at, n - at, n, hex);
}

int sha256_file(const char *path, char hex[65])
{
	FILE *f = fopen(path, "rb");
	if (!f)
		return -1;
	uint32_t h[8];
	memcpy(h, sha256_start, sizeof h);
	unsigned char blk[64];
	uint64_t total = 0;
	size_t n;
	while ((n = fread(blk, 1, 64, f)) == 64) {
		sha256_block(h, blk);
		total += 64;
	}
	fclose(f);
	total += n;
	sha256_end(h, blk, n, total, hex);
	return 0;
}

/* ---- the commands ---- */

typedef int (*CmdFn)(Cmk *m, Strs *a);

static int need(Cmk *m, Strs *a, size_t n)
{
	if (a->n < n)
		return fail(m, "%zu arguments at least, %zu given", n, a->n);
	return ST_OK;
}

static int cm_set(Cmk *m, Strs *a)
{
	if (need(m, a, 1))
		return ST_FATAL;
	const char *name = a->v[0];
	if (!strncmp(name, "ENV{", 4)) {
		char *n = xstrdup(name + 4);
		char *b = strchr(n, '}');
		if (b)
			*b = 0;
		if (a->n > 1)
			setenv(n, a->v[1], 1);
		else
			unsetenv(n);
		free(n);
		return ST_OK;
	}
	size_t n = a->n;
	int force = n >= 5 && !strcmp(a->v[n - 1], "FORCE") && !strcmp(a->v[n - 4], "CACHE");
	size_t at_cache = force ? n - 4 : n >= 4 && !strcmp(a->v[n - 3], "CACHE") ? n - 3 : 0;
	if (at_cache) {
		Strs v = {0};
		for (size_t i = 1; i < at_cache; i++)
			strs_push(&v, a->v[i]);
		char *val = list_join(&v, ";");
		strs_free(&v);
		CmkOpt *o = opt_rec(m, name, a->v[at_cache + 1], at_cache + 2 < n && !(force && at_cache + 2 == n - 1)
								   ? a->v[at_cache + 2] : "", val);
		if (force) {
			free(o->type);
			o->type = xstrdup(a->v[at_cache + 1]);
		}
		if (force || !strcmp(a->v[at_cache + 1], "INTERNAL") || !lookup_cache(m, name))
			map_put(&m->cache, name, val);
		free(val);
		return ST_OK;
	}
	int parent = n >= 2 && !strcmp(a->v[n - 1], "PARENT_SCOPE");
	size_t end = parent ? n - 1 : n;
	if (end == 1) {
		if (parent)
			setvar_parent(m, name, NULL);
		else
			setvar(m, name, NULL);
		return ST_OK;
	}
	Strs v = {0};
	for (size_t i = 1; i < end; i++)
		strs_push(&v, a->v[i]);
	char *val = list_join(&v, ";");
	strs_free(&v);
	if (parent)
		setvar_parent(m, name, val);
	else
		setvar(m, name, val);
	free(val);
	return ST_OK;
}

static int cm_unset(Cmk *m, Strs *a)
{
	if (need(m, a, 1))
		return ST_FATAL;
	if (!strncmp(a->v[0], "ENV{", 4)) {
		char *n = xstrdup(a->v[0] + 4);
		char *b = strchr(n, '}');
		if (b)
			*b = 0;
		unsetenv(n);
		free(n);
	} else if (a->n > 1 && !strcmp(a->v[1], "CACHE")) {
		Ent *e = map_find(&m->cache, a->v[0]);
		if (e) {
			free(e->v);
			e->v = NULL;
		}
	} else if (a->n > 1 && !strcmp(a->v[1], "PARENT_SCOPE"))
		setvar_parent(m, a->v[0], NULL);
	else
		setvar(m, a->v[0], NULL);
	return ST_OK;
}

/* the record of cache entry NAME, made on its first definition */
static CmkOpt *opt_rec(Cmk *m, const char *name, const char *type, const char *doc, const char *def)
{
	for (size_t i = 0; i < m->nopts; i++)
		if (!strcmp(m->opts[i].name, name))
			return &m->opts[i];
	m->opts = xrealloc(m->opts, (m->nopts + 1) * sizeof *m->opts);
	CmkOpt *o = &m->opts[m->nopts++];
	memset(o, 0, sizeof *o);
	o->name = xstrdup(name);
	o->type = xstrdup(type);
	o->doc = xstrdup(doc ? doc : "");
	o->def = xstrdup(def ? def : "");
	const char *f = lookup(m, "CMAKE_CURRENT_LIST_FILE");
	o->file = xstrdup(f ? f : "");
	o->line = m->at ? m->at->line : 0;
	return o;
}

size_t cmk_nopts(Cmk *m) { return m->nopts; }
const CmkOpt *cmk_opt(Cmk *m, size_t i) { return i < m->nopts ? &m->opts[i] : NULL; }

/* whether NAME is a normal variable of a scope (not the cache) */
static int scope_has(Cmk *m, const char *name)
{
	for (Scope *s = m->cur; s; s = s->up)
		if (map_find(&s->vars, name))
			return 1;
	return 0;
}

static int cm_mark_as_advanced(Cmk *m, Strs *a)
{
	int clear = a->n && !strcmp(a->v[0], "CLEAR");
	for (size_t i = 0; i < a->n; i++) {
		if (!strcmp(a->v[i], "CLEAR") || !strcmp(a->v[i], "FORCE"))
			continue;
		for (size_t k = 0; k < m->nopts; k++)
			if (!strcmp(m->opts[k].name, a->v[i]))
				m->opts[k].advanced = !clear;
	}
	return ST_OK;
}

static int cm_option(Cmk *m, Strs *a)
{
	if (need(m, a, 2))
		return ST_FATAL;
	/* CMP0077 (the tree's cmake_minimum_required is past 3.13): a normal variable of the name makes option() do
	   nothing; an entry already in the cache (-D) keeps its value and takes the type and the doc */
	if (scope_has(m, a->v[0]))
		return ST_OK;
	opt_rec(m, a->v[0], "BOOL", a->v[1], a->n > 2 ? a->v[2] : "OFF");
	if (lookup(m, a->v[0]))
		return ST_OK;
	map_put(&m->cache, a->v[0], a->n > 2 ? a->v[2] : "OFF");
	return ST_OK;
}

static void list_put(Cmk *m, const char *name, Strs *l)
{
	char *v = list_join(l, ";");
	setvar(m, name, v);
	free(v);
}

static int list_index(long i, size_t n, size_t *out)
{
	if (i < 0)
		i += (long)n;
	if (i < 0 || (size_t)i >= n)
		return -1;
	*out = (size_t)i;
	return 0;
}

static int cmpstr(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }

static int cm_list(Cmk *m, Strs *a)
{
	if (need(m, a, 2))
		return ST_FATAL;
	const char *op = a->v[0], *name = a->v[1];
	Strs l = {0};
	list_split(lookup(m, name), &l);
	int rc = ST_OK;
	char num[32];
	if (!strcmp(op, "APPEND") || !strcmp(op, "PREPEND")) {
		if (a->n > 2) {
			Strs r = {0};
			if (!strcmp(op, "PREPEND"))
				for (size_t i = 2; i < a->n; i++)
					strs_push(&r, a->v[i]);
			strs_copy(&r, &l);
			if (!strcmp(op, "APPEND"))
				for (size_t i = 2; i < a->n; i++)
					strs_push(&r, a->v[i]);
			list_put(m, name, &r);
			strs_free(&r);
		}
	} else if (!strcmp(op, "LENGTH")) {
		if ((rc = need(m, a, 3)) == ST_OK) {
			snprintf(num, sizeof num, "%zu", l.n);
			setvar(m, a->v[2], num);
		}
	} else if (!strcmp(op, "GET")) {
		if ((rc = need(m, a, 4)) == ST_OK) {
			Strs r = {0};
			for (size_t i = 2; i + 1 < a->n; i++) {
				size_t k;
				if (list_index(strtol(a->v[i], NULL, 10), l.n, &k)) {
					rc = fail(m, "index %s is out of the list %s, of %zu", a->v[i], name, l.n);
					break;
				}
				strs_push(&r, l.v[k]);
			}
			if (rc == ST_OK)
				list_put(m, a->v[a->n - 1], &r);
			strs_free(&r);
		}
	} else if (!strcmp(op, "FIND")) {
		if ((rc = need(m, a, 4)) == ST_OK) {
			long at = -1;
			for (size_t i = 0; i < l.n && at < 0; i++)
				if (!strcmp(l.v[i], a->v[2]))
					at = (long)i;
			snprintf(num, sizeof num, "%ld", at);
			setvar(m, a->v[3], num);
		}
	} else if (!strcmp(op, "JOIN")) {
		if ((rc = need(m, a, 4)) == ST_OK) {
			char *v = list_join(&l, a->v[2]);
			setvar(m, a->v[3], v);
			free(v);
		}
	} else if (!strcmp(op, "SUBLIST")) {
		if ((rc = need(m, a, 5)) == ST_OK) {
			long b = strtol(a->v[2], NULL, 10), len = strtol(a->v[3], NULL, 10);
			Strs r = {0};
			for (long i = b; i < (long)l.n && (len < 0 || i < b + len); i++)
				if (i >= 0)
					strs_push(&r, l.v[i]);
			list_put(m, a->v[4], &r);
			strs_free(&r);
		}
	} else if (!strcmp(op, "REMOVE_ITEM")) {
		Strs r = {0};
		for (size_t i = 0; i < l.n; i++) {
			int drop = 0;
			for (size_t j = 2; j < a->n && !drop; j++)
				drop = !strcmp(l.v[i], a->v[j]);
			if (!drop)
				strs_push(&r, l.v[i]);
		}
		if (lookup(m, name))
			list_put(m, name, &r);
		strs_free(&r);
	} else if (!strcmp(op, "REMOVE_AT")) {
		Strs r = {0};
		char *drop = calloc(l.n + 1, 1);
		for (size_t j = 2; j < a->n; j++) {
			size_t k;
			if (list_index(strtol(a->v[j], NULL, 10), l.n, &k) == 0)
				drop[k] = 1;
		}
		for (size_t i = 0; i < l.n; i++)
			if (!drop[i])
				strs_push(&r, l.v[i]);
		free(drop);
		list_put(m, name, &r);
		strs_free(&r);
	} else if (!strcmp(op, "REMOVE_DUPLICATES")) {
		Strs r = {0};
		for (size_t i = 0; i < l.n; i++) {
			int seen = 0;
			for (size_t j = 0; j < r.n && !seen; j++)
				seen = !strcmp(r.v[j], l.v[i]);
			if (!seen)
				strs_push(&r, l.v[i]);
		}
		if (lookup(m, name))
			list_put(m, name, &r);
		strs_free(&r);
	} else if (!strcmp(op, "INSERT")) {
		if ((rc = need(m, a, 3)) == ST_OK) {
			long at = strtol(a->v[2], NULL, 10);
			if (at < 0)
				at += (long)l.n;
			if (at < 0 || at > (long)l.n)
				rc = fail(m, "index %s is out of the list %s, of %zu", a->v[2], name, l.n);
			else {
				Strs r = {0};
				for (long i = 0; i < at; i++)
					strs_push(&r, l.v[i]);
				for (size_t j = 3; j < a->n; j++)
					strs_push(&r, a->v[j]);
				for (size_t i = (size_t)at; i < l.n; i++)
					strs_push(&r, l.v[i]);
				list_put(m, name, &r);
				strs_free(&r);
			}
		}
	} else if (!strcmp(op, "SORT")) {
		int desc = 0;
		for (size_t j = 2; j + 1 < a->n; j++)
			if (!strcmp(a->v[j], "ORDER") && !strcmp(a->v[j + 1], "DESCENDING"))
				desc = 1;
		qsort(l.v, l.n, sizeof *l.v, cmpstr);
		if (desc)
			for (size_t i = 0; i < l.n / 2; i++) {
				char *t = l.v[i];
				l.v[i] = l.v[l.n - 1 - i];
				l.v[l.n - 1 - i] = t;
			}
		if (lookup(m, name))
			list_put(m, name, &l);
	} else if (!strcmp(op, "REVERSE")) {
		for (size_t i = 0; i < l.n / 2; i++) {
			char *t = l.v[i];
			l.v[i] = l.v[l.n - 1 - i];
			l.v[l.n - 1 - i] = t;
		}
		if (lookup(m, name))
			list_put(m, name, &l);
	} else if (!strcmp(op, "FILTER")) {
		if ((rc = need(m, a, 5)) == ST_OK) {
			int inc = !strcmp(a->v[2], "INCLUDE");
			Rx *r = rx(m, a->v[4]);
			if (!r)
				rc = ST_FATAL;
			else {
				Strs o = {0};
				for (size_t i = 0; i < l.n; i++)
					if ((rx_exec(r, l.v[i], NULL, 0)) == inc)
						strs_push(&o, l.v[i]);
				list_put(m, name, &o);
				strs_free(&o);
			}
		}
	} else if (!strcmp(op, "TRANSFORM")) {
		if ((rc = need(m, a, 3)) == ST_OK) {
			const char *act = a->v[2], *out = name, *x = NULL, *y = NULL;
			size_t j = 3;
			if (!strcmp(act, "APPEND") || !strcmp(act, "PREPEND"))
				x = j < a->n ? a->v[j++] : "";
			else if (!strcmp(act, "REPLACE")) {
				x = j < a->n ? a->v[j++] : "";
				y = j < a->n ? a->v[j++] : "";
			}
			for (; j < a->n; j++)
				if (!strcmp(a->v[j], "OUTPUT_VARIABLE") && j + 1 < a->n)
					out = a->v[++j];
				else
					rc = fail(m, "TRANSFORM's selector %s is not read here", a->v[j]);
			Rx *r = y ? rx(m, x) : NULL;
			if (y && !r)
				rc = ST_FATAL;
			if (rc == ST_OK) {
				Strs o = {0};
				for (size_t i = 0; i < l.n; i++) {
					Buf b = {0};
					if (!strcmp(act, "APPEND"))
						buf_puts(&b, l.v[i]), buf_puts(&b, x);
					else if (!strcmp(act, "PREPEND"))
						buf_puts(&b, x), buf_puts(&b, l.v[i]);
					else if (!strcmp(act, "TOUPPER") || !strcmp(act, "TOLOWER")) {
						buf_puts(&b, l.v[i]);
						for (size_t k = 0; k < b.n; k++)
							b.p[k] = (char)(act[2] == 'U' ? toupper((unsigned char)b.p[k])
										       : tolower((unsigned char)b.p[k]));
					} else if (!strcmp(act, "STRIP")) {
						const char *s = l.v[i], *e = s + strlen(s);
						while (isspace((unsigned char)*s))
							s++;
						while (e > s && isspace((unsigned char)e[-1]))
							e--;
						buf_put(&b, s, (size_t)(e - s));
					} else if (!strcmp(act, "REPLACE")) {
						char *t = rx_replace(r, l.v[i], y);
						buf_puts(&b, t);
						free(t);
					} else {
						rc = fail(m, "TRANSFORM %s is not read here", act);
						free(b.p);
						break;
					}
					strs_push(&o, buf_str(&b));
					free(b.p);
				}
				if (rc == ST_OK)
					list_put(m, out, &o);
				strs_free(&o);
			}
		}
	} else if (!strcmp(op, "POP_FRONT") || !strcmp(op, "POP_BACK")) {
		int front = op[4] == 'F';
		Strs r = {0};
		size_t j = 2;
		while (l.n && j < a->n) {
			size_t k = front ? 0 : l.n - 1;
			setvar(m, a->v[j++], l.v[k]);
			free(l.v[k]);
			if (front)
				memmove(l.v, l.v + 1, (l.n - 1) * sizeof *l.v);
			l.n--;
		}
		strs_copy(&r, &l);
		list_put(m, name, &r);
		strs_free(&r);
	} else
		rc = fail(m, "list(%s) is not read here", op);
	strs_free(&l);
	return rc;
}

static char *concat_from(Strs *a, size_t from)
{
	Buf b = {0};
	for (size_t i = from; i < a->n; i++)
		buf_puts(&b, a->v[i]);
	return buf_take(&b);
}

static int cm_string(Cmk *m, Strs *a)
{
	if (need(m, a, 2))
		return ST_FATAL;
	const char *op = a->v[0];
	char num[32];
	if (!strcmp(op, "APPEND") || !strcmp(op, "PREPEND")) {
		const char *old = lookup(m, a->v[1]);
		char *add = concat_from(a, 2);
		Buf b = {0};
		if (op[0] == 'A')
			buf_puts(&b, old ? old : ""), buf_puts(&b, add);
		else
			buf_puts(&b, add), buf_puts(&b, old ? old : "");
		setvar(m, a->v[1], buf_str(&b));
		free(b.p);
		free(add);
	} else if (!strcmp(op, "CONCAT")) {
		char *v = concat_from(a, 2);
		setvar(m, a->v[1], v);
		free(v);
	} else if (!strcmp(op, "JOIN")) {
		if (need(m, a, 3))
			return ST_FATAL;
		Buf b = {0};
		for (size_t i = 3; i < a->n; i++) {
			if (i > 3)
				buf_puts(&b, a->v[1]);
			buf_puts(&b, a->v[i]);
		}
		setvar(m, a->v[2], buf_str(&b));
		free(b.p);
	} else if (!strcmp(op, "TOUPPER") || !strcmp(op, "TOLOWER")) {
		if (need(m, a, 3))
			return ST_FATAL;
		char *v = xstrdup(a->v[1]);
		for (char *p = v; *p; p++)
			*p = (char)(op[2] == 'U' ? toupper((unsigned char)*p) : tolower((unsigned char)*p));
		setvar(m, a->v[2], v);
		free(v);
	} else if (!strcmp(op, "LENGTH")) {
		if (need(m, a, 3))
			return ST_FATAL;
		snprintf(num, sizeof num, "%zu", strlen(a->v[1]));
		setvar(m, a->v[2], num);
	} else if (!strcmp(op, "SUBSTRING")) {
		if (need(m, a, 5))
			return ST_FATAL;
		size_t n = strlen(a->v[1]);
		long b = strtol(a->v[2], NULL, 10), len = strtol(a->v[3], NULL, 10);
		if (b < 0 || (size_t)b > n)
			return fail(m, "SUBSTRING's start %ld is outside \"%s\"", b, a->v[1]);
		if (len < 0 || (size_t)(b + len) > n)
			len = (long)(n - (size_t)b);
		char *v = xstrndup(a->v[1] + b, (size_t)len);
		setvar(m, a->v[4], v);
		free(v);
	} else if (!strcmp(op, "FIND")) {
		if (need(m, a, 4))
			return ST_FATAL;
		const char *h = a->v[1], *p = strstr(h, a->v[2]);
		if (a->n > 4 && !strcmp(a->v[4], "REVERSE") && p)
			for (const char *q = p; (q = strstr(q + 1, a->v[2])) != NULL;)
				p = q;
		snprintf(num, sizeof num, "%ld", p ? (long)(p - h) : -1L);
		setvar(m, a->v[3], num);
	} else if (!strcmp(op, "REPLACE")) {
		if (need(m, a, 4))
			return ST_FATAL;
		char *in = concat_from(a, 4);
		const char *f = a->v[1], *r = a->v[2];
		Buf b = {0};
		size_t fl = strlen(f);
		for (const char *p = in; *p;) {
			if (fl && !strncmp(p, f, fl)) {
				buf_puts(&b, r);
				p += fl;
			} else
				buf_putc(&b, *p++);
		}
		setvar(m, a->v[3], buf_str(&b));
		free(b.p);
		free(in);
	} else if (!strcmp(op, "SHA256")) {
		/* string(SHA256 <var> <text>) */
		if (need(m, a, 3))
			return ST_FATAL;
		char hex[65];
		sha256_text(a->v[2], hex);
		setvar(m, a->v[1], hex);
	} else if (!strcmp(op, "RANDOM")) {
		long len = 5;
		const char *alpha = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
		int seeded = 0;
		uint64_t seed = 0;
		size_t i = 1;
		while (i + 1 < a->n) {
			if (!strcmp(a->v[i], "LENGTH") && i + 2 < a->n)
				len = strtol(a->v[i + 1], NULL, 10), i += 2;
			else if (!strcmp(a->v[i], "ALPHABET") && i + 2 < a->n)
				alpha = a->v[i + 1], i += 2;
			else if (!strcmp(a->v[i], "RANDOM_SEED") && i + 2 < a->n)
				seed = (uint64_t)strtoull(a->v[i + 1], NULL, 10), seeded = 1, i += 2;
			else
				break;
		}
		if (i + 1 != a->n)
			return fail(m, "string(RANDOM): unexpected arguments");
		size_t alen = strlen(alpha);
		if (len < 0 || !alen)
			return fail(m, "string(RANDOM): length %ld or empty alphabet", len);
		static int rng_seeded = 0;
		static uint64_t rng_state = 0;
		if (!rng_seeded) {
			rng_state = seeded ? (seed ^ 0x9e3779b97f4a7c15ull)
					   : ((uint64_t)time(NULL) * 0x517cc1b727220a95ull ^
					      (uint64_t)getpid() * 0x94d049bb133111ebull ^
					      (uint64_t)(uintptr_t)m ^ 0x9e3779b97f4a7c15ull);
			rng_seeded = 1;
		}
		char *out = xmalloc((size_t)len + 1);
		for (long k = 0; k < len; k++) {
			rng_state += 0x9e3779b97f4a7c15ull;
			uint64_t z = rng_state;
			z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ull;
			z = (z ^ (z >> 27)) * 0x94d049bb133111ebull;
			z ^= z >> 31;
			out[k] = alpha[z % alen];
		}
		out[len] = 0;
		setvar(m, a->v[i], out);
		free(out);
	} else if (!strcmp(op, "REPEAT")) {
		if (need(m, a, 4))
			return ST_FATAL;
		Buf b = {0};
		for (long i = strtol(a->v[2], NULL, 10); i > 0; i--)
			buf_puts(&b, a->v[1]);
		setvar(m, a->v[3], buf_str(&b));
		free(b.p);
	} else if (!strcmp(op, "STRIP")) {
		if (need(m, a, 3))
			return ST_FATAL;
		const char *s = a->v[1], *e = s + strlen(s);
		while (isspace((unsigned char)*s))
			s++;
		while (e > s && isspace((unsigned char)e[-1]))
			e--;
		char *v = xstrndup(s, (size_t)(e - s));
		setvar(m, a->v[2], v);
		free(v);
	} else if (!strcmp(op, "COMPARE")) {
		if (need(m, a, 5))
			return ST_FATAL;
		int r = strcmp(a->v[2], a->v[3]);
		const char *k = a->v[1];
		int v = !strcmp(k, "EQUAL") ? r == 0 : !strcmp(k, "NOTEQUAL") ? r != 0 : !strcmp(k, "LESS") ? r < 0
		      : !strcmp(k, "GREATER") ? r > 0 : !strcmp(k, "LESS_EQUAL") ? r <= 0 : r >= 0;
		setvar(m, a->v[4], v ? "1" : "0");
	} else if (!strcmp(op, "REGEX")) {
		if (need(m, a, 5))
			return ST_FATAL;
		const char *how = a->v[1];
		Rx *r = rx(m, a->v[2]);
		if (!r)
			return ST_FATAL;
		RxMatch g[10];
		if (!strcmp(how, "MATCH")) {
			char *in = concat_from(a, 4);
			int ok = rx_match(m, r, in, g, 0);
			set_matches(m, in, g, ok);
			char *v = ok ? xstrndup(in + g[0].so, (size_t)(g[0].eo - g[0].so)) : xstrdup("");
			setvar(m, a->v[3], v);
			free(v);
			free(in);
		} else if (!strcmp(how, "MATCHALL")) {
			char *in = concat_from(a, 4);
			Strs o = {0};
			const char *p = in;
			int flags = 0;
			while (*p && rx_match(m, r, p, g, flags)) {
				char *v = xstrndup(p + g[0].so, (size_t)(g[0].eo - g[0].so));
				strs_push(&o, v);
				free(v);
				p += g[0].eo > g[0].so ? g[0].eo : g[0].eo + 1;
				flags = 0; /* ^ matches again at each search's start, as cmake 3.31 does (CMP0186 is later) */
			}
			list_put(m, a->v[3], &o);
			strs_free(&o);
			free(in);
		} else if (!strcmp(how, "REPLACE")) {
			if (need(m, a, 5))
				return ST_FATAL;
			char *in = concat_from(a, 5);
			char *v = rx_replace(r, in, a->v[3]);
			setvar(m, a->v[4], v);
			free(v);
			free(in);
		} else
			return fail(m, "string(REGEX %s) is not read here", how);
	} else if (!strcmp(op, "JSON")) {
		/* string(JSON <out> [ERROR_VARIABLE <e>] GET|TYPE|MEMBER|LENGTH <json> <path>...) */
		size_t j = 2;
		const char *out = a->v[1], *errv = NULL;
		if (j + 1 < a->n && !strcmp(a->v[j], "ERROR_VARIABLE"))
			errv = a->v[j + 1], j += 2;
		if (j + 1 >= a->n)
			return fail(m, "string(JSON) wants a mode and a document");
		const char *mode = a->v[j], *doc = a->v[j + 1];
		size_t last = a->n;
		if (!strcmp(mode, "MEMBER"))
			last--;
		const char *s = js_ws(doc);
		const char *bad = NULL;
		for (size_t k = j + 2; k < last && s; k++) {
			s = js_child(s, a->v[k]);
			if (!s)
				bad = a->v[k];
		}
		if (!s) {
			if (errv) {
				char msg[512];
				snprintf(msg, sizeof msg, "member '%s' not found", bad ? bad : "?");
				setvar(m, errv, msg);
				setvar(m, out, "NOTFOUND");
				return ST_OK;
			}
			return fail(m, "string(JSON): no member %s", bad ? bad : "?");
		}
		if (errv)
			setvar(m, errv, "NOTFOUND");
		s = js_ws(s);
		const char *e = js_skip(s);
		if (!e)
			return fail(m, "string(JSON): a document it cannot read");
		if (!strcmp(mode, "GET")) {
			char *v = *s == '"' ? js_string(s) : xstrndup(s, (size_t)(e - s));
			if (!strcmp(v, "true"))
				strcpy(v, "ON");
			else if (!strcmp(v, "false")) {
				free(v);
				v = xstrdup("OFF");
			} else if (!strcmp(v, "null")) {
				free(v);
				v = xstrdup("");
			}
			setvar(m, out, v);
			free(v);
		} else if (!strcmp(mode, "TYPE")) {
			const char *t = *s == '"' ? "STRING" : *s == '{' ? "OBJECT" : *s == '[' ? "ARRAY"
				      : *s == 't' || *s == 'f' ? "BOOLEAN" : *s == 'n' ? "NULL" : "NUMBER";
			setvar(m, out, t);
		} else if (!strcmp(mode, "LENGTH") || !strcmp(mode, "MEMBER")) {
			long want = !strcmp(mode, "MEMBER") ? strtol(a->v[a->n - 1], NULL, 10) : -1, n = 0;
			char close = *s == '{' ? '}' : ']';
			const char *p = js_ws(s + 1);
			while (*p && *p != close) {
				if (close == '}') {
					if (n == want) {
						char *k = js_string(p);
						setvar(m, out, k);
						free(k);
						return ST_OK;
					}
					p = js_ws(js_skip(p));
					p = js_ws(p + 1);
				}
				p = js_skip(p);
				if (!p)
					return fail(m, "string(JSON): a document it cannot read");
				p = js_ws(p);
				if (*p == ',')
					p = js_ws(p + 1);
				n++;
			}
			if (want >= 0)
				return fail(m, "string(JSON MEMBER): index %ld is out of the object", want);
			snprintf(num, sizeof num, "%ld", n);
			setvar(m, out, num);
		} else
			return fail(m, "string(JSON %s) is not read here", mode);
	} else
		return fail(m, "string(%s) is not read here", op);
	return ST_OK;
}

static int cm_math(Cmk *m, Strs *a)
{
	if (need(m, a, 3) || strcmp(a->v[0], "EXPR"))
		return fail(m, "math(EXPR <out> <expression>) is the form read here");
	Ex e = {a->v[2], 0};
	int64_t v = ex_or(&e);
	ex_ws(&e);
	if (e.err || *e.s)
		return fail(m, "math(EXPR): \"%s\" is not an expression it reads", a->v[2]);
	char num[40];
	if (a->n > 4 && !strcmp(a->v[3], "OUTPUT_FORMAT") && !strcmp(a->v[4], "HEXADECIMAL"))
		snprintf(num, sizeof num, "0x%llx", (unsigned long long)v);
	else
		snprintf(num, sizeof num, "%lld", (long long)v);
	setvar(m, a->v[1], num);
	return ST_OK;
}

static int cm_message(Cmk *m, Strs *a)
{
	static const char *modes[] = {"STATUS", "WARNING", "AUTHOR_WARNING", "SEND_ERROR", "FATAL_ERROR",
				      "DEPRECATION", "NOTICE", "VERBOSE", "DEBUG", "TRACE", "CHECK_START",
				      "CHECK_PASS", "CHECK_FAIL", NULL};
	const char *mode = "NOTICE";
	size_t from = 0;
	for (int i = 0; a->n && modes[i]; i++)
		if (!strcmp(a->v[0], modes[i]))
			mode = modes[i], from = 1;
	char *t = concat_from(a, from);
	int rc = ST_OK;
	if (!strcmp(mode, "FATAL_ERROR") || !strcmp(mode, "SEND_ERROR")) {
		rc = fail(m, "%s", t);
	} else if (strcmp(mode, "VERBOSE") && strcmp(mode, "DEBUG") && strcmp(mode, "TRACE") && m->say)
		m->say(m->user, mode, t);
	free(t);
	return rc;
}

static void glob_recurse(const char *dir, const char *rel, const char *pat, int dirs, Strs *out)
{
	DIR *d = opendir(dir);
	if (!d)
		return;
	struct dirent *e;
	while ((e = readdir(d)) != NULL) {
		if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, ".."))
			continue;
		char *full = path_join(dir, e->d_name);
		char *r = *rel ? path_join(rel, e->d_name) : xstrdup(e->d_name);
		struct stat st;
		int isdir = stat(full, &st) == 0 && S_ISDIR(st.st_mode);
		if ((!isdir || dirs) && fnmatch(pat, r, 0) == 0)
			strs_push(out, full);
		if (isdir)
			glob_recurse(full, r, pat, dirs, out);
		free(full);
		free(r);
	}
	closedir(d);
}

/* PATH with all that is under it; a link is taken away, and not what it names */
static void remove_tree(const char *path)
{
	struct stat st;
	if (lstat(path, &st))
		return;
	if (!S_ISDIR(st.st_mode)) {
		unlink(path);
		return;
	}
	DIR *d = opendir(path);
	if (d) {
		for (struct dirent *e; (e = readdir(d));) {
			if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, ".."))
				continue;
			char *p = path_join(path, e->d_name);
			remove_tree(p);
			free(p);
		}
		closedir(d);
	}
	rmdir(path);
}

static int cm_file(Cmk *m, Strs *a)
{
	if (need(m, a, 1))
		return ST_FATAL;
	const char *op = a->v[0];
	if (!strcmp(op, "GLOB") || !strcmp(op, "GLOB_RECURSE")) {
		if (need(m, a, 2))
			return ST_FATAL;
		const char *rel = NULL;
		int dirs = !strcmp(op, "GLOB");
		Strs out = {0};
		for (size_t i = 2; i < a->n; i++) {
			if (!strcmp(a->v[i], "RELATIVE") && i + 1 < a->n) {
				rel = a->v[++i];
				continue;
			}
			if (!strcmp(a->v[i], "LIST_DIRECTORIES") && i + 1 < a->n) {
				dirs = !false_const(a->v[++i]);
				continue;
			}
			if (!strcmp(a->v[i], "CONFIGURE_DEPENDS") || !strcmp(a->v[i], "FOLLOW_SYMLINKS"))
				continue;
			char *pat = path_join(cur_src(m), a->v[i]);
			Strs one = {0};
			if (op[4] == '_') {
				/* the folder before the first wildcard, then any depth */
				char *base = xstrdup(pat);
				char *w = strpbrk(base, "*?[");
				char *slash = w ? w : base + strlen(base);
				while (slash > base && *slash != '/')
					slash--;
				*slash = 0;
				glob_recurse(base, "", pat + strlen(base) + 1, dirs, &one);
				free(base);
				qsort(one.v, one.n, sizeof *one.v, cmpstr);
			} else {
				glob_t g;
				if (glob(pat, 0, NULL, &g) == 0) {
					for (size_t k = 0; k < g.gl_pathc; k++) {
						struct stat st;
						if (!dirs && stat(g.gl_pathv[k], &st) == 0 && S_ISDIR(st.st_mode))
							continue;
						strs_push(&one, g.gl_pathv[k]);
					}
					globfree(&g);
				}
			}
			for (size_t k = 0; k < one.n; k++) {
				const char *p = one.v[k];
				size_t rl = rel ? strlen(rel) : 0;
				if (rel && !strncmp(p, rel, rl) && p[rl] == '/')
					p += rl + 1;
				strs_push(&out, p);
			}
			strs_free(&one);
			free(pat);
		}
		list_put(m, a->v[1], &out);
		strs_free(&out);
		return ST_OK;
	}
	if (!strcmp(op, "READ")) {
		if (need(m, a, 3))
			return ST_FATAL;
		char *p = path_join(cur_src(m), a->v[1]);
		size_t n;
		char *t = slurp(p, &n);
		if (!t) {
			int rc = fail(m, "file(READ): %s: %s", p, strerror(errno));
			free(p);
			return rc;
		}
		int hex = 0;
		for (size_t i = 3; i < a->n; i++)
			hex |= !strcmp(a->v[i], "HEX");
		if (hex) {
			char *h = xmalloc(2 * n + 1);
			for (size_t i = 0; i < n; i++)
				snprintf(h + 2 * i, 3, "%02x", (unsigned char)t[i]);
			h[2 * n] = 0;
			free(t);
			t = h;
		}
		setvar(m, a->v[2], t);
		free(t);
		free(p);
		return ST_OK;
	}
	if (!strcmp(op, "STRINGS")) {
		if (need(m, a, 3))
			return ST_FATAL;
		char *p = path_join(cur_src(m), a->v[1]);
		char *t = slurp(p, NULL);
		if (!t) {
			int rc = fail(m, "file(STRINGS): %s: %s", p, strerror(errno));
			free(p);
			return rc;
		}
		Rx *r = NULL;
		for (size_t i = 3; i + 1 < a->n; i++)
			if (!strcmp(a->v[i], "REGEX"))
				r = rx(m, a->v[i + 1]);
		Strs out = {0};
		for (char *s = t; *s;) {
			char *e = strchr(s, '\n');
			if (e)
				*e = 0;
			size_t n = strlen(s);
			if (n && s[n - 1] == '\r')
				s[n - 1] = 0;
			if (*s && (!r || rx_exec(r, s, NULL, 0))) {
				/* a semicolon in a line stays in it */
				Buf b = {0};
				for (char *q = s; *q; q++) {
					if (*q == ';')
						buf_putc(&b, '\\');
					buf_putc(&b, *q);
				}
				strs_push(&out, buf_str(&b));
				free(b.p);
			}
			if (!e)
				break;
			s = e + 1;
		}
		list_put(m, a->v[2], &out);
		strs_free(&out);
		free(t);
		free(p);
		return ST_OK;
	}
	if (!strcmp(op, "WRITE") || !strcmp(op, "APPEND")) {
		if (need(m, a, 2))
			return ST_FATAL;
		char *p = path_join(cur_bin(m), a->v[1]);
		char *t = concat_from(a, 2);
		int rc = write_file(p, t, strlen(t), op[0] == 'W' ? "wb" : "ab");
		free(t);
		if (rc) {
			rc = fail(m, "file(%s): %s: %s", op, p, strerror(errno));
			free(p);
			return rc;
		}
		free(p);
		return ST_OK;
	}
	if (!strcmp(op, "REMOVE") || !strcmp(op, "REMOVE_RECURSE")) {
		for (size_t i = 1; i < a->n; i++) {
			if (!*a->v[i])
				continue;	/* an empty name is no file, and not the build folder */
			char *p = path_join(cur_bin(m), a->v[i]);
			if (op[6])
				remove_tree(p);
			else
				unlink(p);
			free(p);
		}
		return ST_OK;
	}
	if (!strcmp(op, "MAKE_DIRECTORY")) {
		for (size_t i = 1; i < a->n; i++) {
			char *p = path_join(cur_bin(m), a->v[i]);
			mkdir_p(p);
			free(p);
		}
		return ST_OK;
	}
	if (!strcmp(op, "RENAME") || !strcmp(op, "COPY_FILE") || !strcmp(op, "CREATE_LINK")) {
		if (need(m, a, 3))
			return ST_FATAL;
		char *from = path_join(cur_bin(m), a->v[1]), *to = path_join(cur_bin(m), a->v[2]);
		int rc = 0;
		const char *resv = NULL;
		for (size_t i = 3; i + 1 < a->n; i++)
			if (!strcmp(a->v[i], "RESULT"))
				resv = a->v[i + 1];
		if (op[0] == 'R')
			rc = rename(from, to);
		else if (op[0] == 'C' && op[1] == 'R') {
			unlink(to);
			rc = symlink(from, to);
		} else {
			size_t n;
			char *t = slurp(from, &n);
			rc = -1;
			if (t) {
				size_t on;
				char *old = slurp(to, &on);
				rc = old && on == n && !memcmp(old, t, n) ? 0 : write_file(to, t, n, "wb");
				free(old);
				free(t);
			}
		}
		int st = ST_OK;
		if (resv)	/* the caller's to read: 0, or what went wrong */
			setvar(m, resv, rc ? strerror(errno) : "0");
		else if (rc)
			st = fail(m, "file(%s) %s %s: %s", op, from, to, strerror(errno));
		free(from);
		free(to);
		return st;
	}
	if (!strcmp(op, "TOUCH")) {
		for (size_t i = 1; i < a->n; i++) {
			char *p = path_join(cur_bin(m), a->v[i]);
			int fd = open(p, O_WRONLY | O_CREAT, 0666);
			if (fd >= 0)
				close(fd);
			free(p);
		}
		return ST_OK;
	}
	if (!strcmp(op, "CONFIGURE")) {
		const char *out = NULL, *content = NULL;
		int at_only = 0;
		for (size_t i = 1; i < a->n; i++) {
			if (!strcmp(a->v[i], "OUTPUT") && i + 1 < a->n)
				out = a->v[++i];
			else if (!strcmp(a->v[i], "CONTENT") && i + 1 < a->n)
				content = a->v[++i];
			else if (!strcmp(a->v[i], "@ONLY"))
				at_only = 1;
		}
		if (!out || !content)
			return fail(m, "file(CONFIGURE) wants OUTPUT and CONTENT");
		Buf b = {0};
		for (const char *s = content; *s;) {
			if (*s == '@') {
				const char *e = s + 1;
				while (isalnum((unsigned char)*e) || *e == '_' || *e == '-' || *e == '.')
					e++;
				if (*e == '@' && e > s + 1) {
					char *n = xstrndup(s + 1, (size_t)(e - s - 1));
					const char *v = lookup(m, n);
					buf_puts(&b, v ? v : "");
					free(n);
					s = e + 1;
					continue;
				}
			}
			if (!at_only && ref_start(s)) {
				expand_ref(m, &s, &b);
				continue;
			}
			buf_putc(&b, *s++);
		}
		char *p = path_join(cur_bin(m), out);
		int rc = write_if_changed(p, buf_str(&b));
		free(b.p);
		if (rc) {
			rc = fail(m, "file(CONFIGURE): %s: %s", p, strerror(errno));
			free(p);
			return rc;
		}
		free(p);
		return ST_OK;
	}
	if (!strcmp(op, "SHA256")) {
		if (need(m, a, 3))
			return ST_FATAL;
		char *p = path_join(cur_src(m), a->v[1]);
		char hex[65];
		int rc = sha256_file(p, hex);
		if (rc) {
			rc = fail(m, "file(SHA256): %s: %s", p, strerror(errno));
			free(p);
			return rc;
		}
		free(p);
		setvar(m, a->v[2], hex);
		return ST_OK;
	}
	if (!strcmp(op, "SHA512")) {
		if (need(m, a, 3))
			return ST_FATAL;
		char *p = path_join(cur_src(m), a->v[1]);
		char hex[129];
		int rc = sha512_file(p, hex);
		if (rc) {
			rc = fail(m, "file(SHA512): %s: %s", p, strerror(errno));
			free(p);
			return rc;
		}
		free(p);
		setvar(m, a->v[2], hex);
		return ST_OK;
	}
	if (!strcmp(op, "DOWNLOAD")) {
		/* through the system's fetch(1) or curl(1); STATUS as CMake gives it: "<code>;<text>" */
		if (need(m, a, 3))
			return ST_FATAL;
		const char *status = NULL, *most = NULL;
		for (size_t i = 3; i + 1 < a->n; i++)
			if (!strcmp(a->v[i], "STATUS"))
				status = a->v[i + 1];
			else if (!strcmp(a->v[i], "TIMEOUT"))	/* the seconds that the whole of it may take */
				most = a->v[i + 1];
		char *dir = xstrdup(a->v[2]);
		char *slash = strrchr(dir, '/');
		if (slash)
			*slash = 0, mkdir_p(dir);
		free(dir);
		if (m->say) {
			char line[PATH_MAX * 2];
			snprintf(line, sizeof line, "download %s -> %s", a->v[1], a->v[2]);
			m->say(m->user, "COMMAND", line);
		}
		char *cv[] = {"curl", "-fsSL", "-o", a->v[2], a->v[1], most ? "--max-time" : NULL, (char *)most, NULL};
		char *fv[] = {"fetch", "-q", "-o", a->v[2], most ? "-T" : a->v[1], (char *)most, a->v[1], NULL};
		if (!most)
			fv[5] = NULL;
		char *err = NULL;
		int rc = run_capture(cv, NULL, NULL, &err, 1);
		if (rc == 127) {
			free(err);
			err = NULL;
			rc = run_capture(fv, NULL, NULL, &err, 1);
		}
		char st[512];
		if (rc == 0)
			snprintf(st, sizeof st, "0;\"No error\"");
		else {
			size_t n = err ? strlen(err) : 0;
			while (n && (err[n - 1] == '\n' || err[n - 1] == '\r'))
				err[--n] = 0;
			for (char *q = err; q && *q; q++)
				if (*q == ';')
					*q = ',';
			snprintf(st, sizeof st, "%d;\"%s\"", rc ? rc : 1, err && *err ? err : "the download failed");
		}
		free(err);
		if (status)
			setvar(m, status, st);
		else if (rc)
			return fail(m, "file(DOWNLOAD) %s: %s", a->v[1], st);
		return ST_OK;
	}
	if (!strcmp(op, "TO_CMAKE_PATH") || !strcmp(op, "TO_NATIVE_PATH")) {
		if (need(m, a, 3))
			return ST_FATAL;
		setvar(m, a->v[2], a->v[1]);
		return ST_OK;
	}
	if (!strcmp(op, "REAL_PATH")) {
		if (need(m, a, 3))
			return ST_FATAL;
		char buf[PATH_MAX];
		setvar(m, a->v[2], realpath(a->v[1], buf) ? buf : a->v[1]);
		return ST_OK;
	}
	if (!strcmp(op, "RELATIVE_PATH")) {
		/* file(RELATIVE_PATH VAR DIR FILE): FILE from DIR, by the words of the paths (no links followed, as
		   CMake; empty words dropped): the common folders dropped, "../" for each other folder of DIR, then the
		   rest of FILE ("" when they are the same; "../" alone when FILE is a folder above DIR, as CMake) */
		if (need(m, a, 4))
			return ST_FATAL;
		Strs dw = {0}, fw = {0};
		for (int k = 0; k < 2; k++) {
			char *t = xstrdup(a->v[2 + k]);
			for (char *s = strtok(t, "/"); s; s = strtok(NULL, "/"))
				strs_push(k ? &fw : &dw, s);
			free(t);
		}
		size_t c = 0;
		while (c < dw.n && c < fw.n && !strcmp(dw.v[c], fw.v[c]))
			c++;
		Strs o = {0};
		for (size_t k = c; k < dw.n; k++)
			strs_push(&o, "..");
		for (size_t k = c; k < fw.n; k++)
			strs_push(&o, fw.v[k]);
		char *r = list_join(&o, "/");
		if (c == fw.n && c < dw.n) {
			char *t = xmalloc(strlen(r) + 2);
			sprintf(t, "%s/", r);
			free(r);
			r = t;
		}
		setvar(m, a->v[1], r);
		free(r);
		strs_free(&dw), strs_free(&fw), strs_free(&o);
		return ST_OK;
	}
	return fail(m, "file(%s) is not read here", op);
}

static int cm_get_filename_component(Cmk *m, Strs *a)
{
	if (need(m, a, 3))
		return ST_FATAL;
	const char *p = a->v[1], *mode = a->v[2];
	const char *slash = strrchr(p, '/');
	const char *name = slash ? slash + 1 : p;
	char *v;
	if (!strcmp(mode, "DIRECTORY") || !strcmp(mode, "PATH"))
		v = slash ? xstrndup(p, (size_t)(slash == p ? 1 : slash - p)) : xstrdup("");
	else if (!strcmp(mode, "NAME"))
		v = xstrdup(name);
	else if (!strcmp(mode, "NAME_WE") || !strcmp(mode, "EXT")) {
		const char *dot = strchr(name, '.');
		v = mode[0] == 'N' ? xstrndup(name, dot ? (size_t)(dot - name) : strlen(name)) : xstrdup(dot ? dot : "");
	} else if (!strcmp(mode, "NAME_WLE") || !strcmp(mode, "LAST_EXT")) {
		const char *dot = strrchr(name, '.');
		v = mode[0] == 'N' ? xstrndup(name, dot ? (size_t)(dot - name) : strlen(name)) : xstrdup(dot ? dot : "");
	} else if (!strcmp(mode, "ABSOLUTE") || !strcmp(mode, "REALPATH")) {
		const char *base = cur_src(m);
		for (size_t i = 3; i + 1 < a->n; i++)
			if (!strcmp(a->v[i], "BASE_DIR"))
				base = a->v[i + 1];
		v = path_join(base, p);
		char buf[PATH_MAX];
		if (mode[0] == 'R' && realpath(v, buf)) {
			free(v);
			v = xstrdup(buf);
		}
	} else
		return fail(m, "get_filename_component(%s) is not read here", mode);
	setvar(m, a->v[0], v);
	free(v);
	return ST_OK;
}

/* cmake_path's normal form, by the words of the path (no links followed), as CMake's "Normalization": one "/"
   between words, "." taken out, a word and the ".." after it taken out (a ".." just below the root too), "/" kept
   at the end where a word was taken out there or the path ended with one, but not after ".."; "." for nothing */
static char *path_normal(const char *p)
{
	if (!*p)
		return xstrdup("");
	int abs = p[0] == '/', trail = 0;
	Strs w = {0};
	for (const char *s = p; *s;) {
		while (*s == '/')
			s++;
		if (!*s) {
			trail = 1;
			break;
		}
		const char *e = strchr(s, '/');
		size_t n = e ? (size_t)(e - s) : strlen(s);
		if (n == 1 && s[0] == '.') {
			trail = 1;
		} else if (n == 2 && s[0] == '.' && s[1] == '.') {
			if (w.n && strcmp(w.v[w.n - 1], "..")) {
				free(w.v[--w.n]);
				trail = 1;
			} else if (!abs) {
				strs_push(&w, "..");
				trail = 0;
			} else {
				trail = 1;
			}
		} else {
			char *x = xstrndup(s, n);
			strs_push(&w, x);
			free(x);
			trail = 0;
		}
		s += n;
	}
	Buf b = {0};
	if (abs)
		buf_putc(&b, '/');
	for (size_t i = 0; i < w.n; i++) {
		if (i)
			buf_putc(&b, '/');
		buf_puts(&b, w.v[i]);
	}
	if (trail && w.n && strcmp(w.v[w.n - 1], ".."))
		buf_putc(&b, '/');
	if (!b.n)
		buf_putc(&b, '.');
	strs_free(&w);
	return buf_take(&b);
}

/* cmake_path(SET <var> [NORMALIZE] <input>), cmake_path(GET <var> PARENT_PATH|FILENAME <out>) and
   cmake_path(ABSOLUTE_PATH <var> [BASE_DIRECTORY <dir>] [NORMALIZE] [OUTPUT_VARIABLE <out>]), on the words of
   the path as CMake's; the other forms are refused by name */
static int cm_cmake_path(Cmk *m, Strs *a)
{
	if (need(m, a, 2))
		return ST_FATAL;
	const char *op = a->v[0], *var = a->v[1];
	if (!strcmp(op, "SET")) {
		int norm = a->n > 3 && !strcmp(a->v[2], "NORMALIZE");
		if (a->n != (size_t)(3 + norm))
			return fail(m, "cmake_path(SET %s) wants [NORMALIZE] and one path", var);
		char *v = norm ? path_normal(a->v[3]) : xstrdup(a->v[2]);
		setvar(m, var, v);
		free(v);
		return ST_OK;
	}
	const char *in = lookup(m, var);
	if (!in)
		in = "";
	if (!strcmp(op, "GET")) {
		if (a->n != 4)
			return fail(m, "cmake_path(GET %s) wants a component and an output variable", var);
		const char *what = a->v[2], *slash = strrchr(in, '/');
		char *v;
		if (!strcmp(what, "FILENAME"))
			v = xstrdup(slash ? slash + 1 : in);
		else if (!strcmp(what, "PARENT_PATH")) {
			/* the path without its last word, and the "/" before it but for the root's */
			size_t n = slash ? (size_t)(slash - in) : 0;
			while (slash && slash[1] && n > 0 && in[n - 1] == '/')
				n--;
			v = n == 0 && in[0] == '/' ? xstrdup("/") : xstrndup(in, n);
		} else
			return fail(m, "cmake_path(GET %s %s): the GUI's reader takes PARENT_PATH and FILENAME", var, what);
		setvar(m, a->v[3], v);
		free(v);
		return ST_OK;
	}
	if (!strcmp(op, "ABSOLUTE_PATH")) {
		const char *base = cur_src(m), *out = var;
		int norm = 0;
		for (size_t i = 2; i < a->n; i++) {
			if (!strcmp(a->v[i], "NORMALIZE"))
				norm = 1;
			else if (!strcmp(a->v[i], "BASE_DIRECTORY") && i + 1 < a->n)
				base = a->v[++i];
			else if (!strcmp(a->v[i], "OUTPUT_VARIABLE") && i + 1 < a->n)
				out = a->v[++i];
			else
				return fail(m, "cmake_path(ABSOLUTE_PATH %s): %s is not read here", var, a->v[i]);
		}
		char *v = in[0] == '/' ? xstrdup(in) : path_join(base, in);
		if (norm) {
			char *x = path_normal(v);
			free(v);
			v = x;
		}
		setvar(m, out, v);
		free(v);
		return ST_OK;
	}
	return fail(m, "cmake_path(%s): the GUI's reader takes SET, GET and ABSOLUTE_PATH", op);
}

static int run_file(Cmk *m, const char *path);

static int cm_include(Cmk *m, Strs *a)
{
	if (need(m, a, 1))
		return ST_FATAL;
	int optional = 0;
	const char *resvar = NULL;
	for (size_t i = 1; i < a->n; i++) {
		if (!strcmp(a->v[i], "OPTIONAL"))
			optional = 1;
		else if (!strcmp(a->v[i], "RESULT_VARIABLE") && i + 1 < a->n)
			resvar = a->v[++i];
	}
	const char *f = a->v[0];
	char *path = NULL;
	size_t fl = strlen(f);
	if (fl > 6 && !strcmp(f + fl - 6, ".cmake")) {
		path = path_join(cur_src(m), f);
		collapse(path);
	} else {
		Strs dirs = {0};
		list_split(lookup(m, "CMAKE_MODULE_PATH"), &dirs);
		for (size_t i = 0; i < dirs.n && !path; i++) {
			char *p = path_join(dirs.v[i], f);
			Buf b = {0};
			buf_puts(&b, p);
			buf_puts(&b, ".cmake");
			free(p);
			if (access(b.p, R_OK) == 0)
				path = buf_take(&b);
			else
				free(b.p);
		}
		strs_free(&dirs);
		if (!path) {
			if (optional)
				return ST_OK;
			return fail(m, "the module %s is CMake's own, which the GUI does not have", f);
		}
	}
	if (access(path, R_OK)) {
		int rc = optional ? ST_OK : fail(m, "%s: %s", path, strerror(errno));
		if (resvar)
			setvar(m, resvar, "NOTFOUND");
		free(path);
		return rc;
	}
	if (resvar)
		setvar(m, resvar, path);
	int rc = run_file(m, path);
	free(path);
	return rc == ST_FATAL ? ST_FATAL : ST_OK;
}

static int cm_include_guard(Cmk *m, Strs *a)
{
	(void)a;
	const char *f = lookup(m, "CMAKE_CURRENT_LIST_FILE");
	if (!f)
		return ST_OK;
	if (map_find(&m->guards, f))
		return ST_RETURN;
	map_put(&m->guards, f, "1");
	return ST_OK;
}

static int cm_add_subdirectory(Cmk *m, Strs *a)
{
	if (need(m, a, 1))
		return ST_FATAL;
	char *src = path_join(cur_src(m), a->v[0]);
	collapse(src);
	char *bin = a->n > 1 && strcmp(a->v[1], "EXCLUDE_FROM_ALL") ? path_join(cur_bin(m), a->v[1]) : NULL;
	if (!bin) {
		/* the binary folder mirrors the source folder under the top one */
		const char *top = lookup(m, "CMAKE_SOURCE_DIR"), *topb = lookup(m, "CMAKE_BINARY_DIR");
		size_t tl = top ? strlen(top) : 0;
		if (top && !strncmp(src, top, tl) && src[tl] == '/')
			bin = path_join(topb, src + tl + 1);
		else
			bin = path_join(cur_bin(m), a->v[0]);
	}
	int rc = cmk_subdir(m, src, bin);
	free(src);
	free(bin);
	return rc ? ST_FATAL : ST_OK;
}

static int cm_execute_process(Cmk *m, Strs *a)
{
	Strs argv = {0};
	const char *dir = NULL, *resv = NULL, *outv = NULL, *errv = NULL, *outf = NULL;
	int quiet_out = 0, quiet_err = 0, strip_out = 0, strip_err = 0, fatal = 0, ncmd = 0;
	static const char *kws[] = {"WORKING_DIRECTORY", "TIMEOUT", "RESULT_VARIABLE", "RESULTS_VARIABLE",
				    "OUTPUT_VARIABLE", "ERROR_VARIABLE", "INPUT_FILE", "OUTPUT_FILE", "ERROR_FILE",
				    "OUTPUT_QUIET", "ERROR_QUIET", "OUTPUT_STRIP_TRAILING_WHITESPACE",
				    "ERROR_STRIP_TRAILING_WHITESPACE", "ENCODING", "ECHO_OUTPUT_VARIABLE",
				    "ECHO_ERROR_VARIABLE", "COMMAND_ERROR_IS_FATAL", "COMMAND_ECHO", NULL};
	int in_cmd = 0;
	for (size_t i = 0; i < a->n; i++) {
		const char *x = a->v[i];
		if (!strcmp(x, "COMMAND")) {
			if (++ncmd > 1) {
				strs_free(&argv);
				return fail(m, "execute_process with a pipeline of commands is not read here");
			}
			in_cmd = 1;
			continue;
		}
		int kw = -1;
		for (int k = 0; kws[k]; k++)
			if (!strcmp(x, kws[k]))
				kw = k;
		if (kw < 0 && in_cmd) {
			strs_push(&argv, x);
			continue;
		}
		in_cmd = 0;
		const char *val = i + 1 < a->n ? a->v[i + 1] : "";
		switch (kw) {
		case 0: dir = val, i++; break;
		case 1: case 6: case 8: case 13: case 17: i++; break;
		case 2: resv = val, i++; break;
		case 3: i++; break;
		case 4: outv = val, i++; break;
		case 5: errv = val, i++; break;
		case 7: outf = val, i++; break;
		case 9: quiet_out = 1; break;
		case 10: quiet_err = 1; break;
		case 11: strip_out = 1; break;
		case 12: strip_err = 1; break;
		case 14: case 15: break;
		case 16: fatal = 1, i++; break;
		default: strs_free(&argv); return fail(m, "execute_process: %s is not read here", x);
		}
	}
	if (!argv.n)
		return fail(m, "execute_process without a COMMAND");
	if (m->say) {
		char *line = list_join(&argv, " ");
		m->say(m->user, "COMMAND", line);
		free(line);
	}
	strs_push(&argv, "");
	free(argv.v[argv.n - 1]);
	argv.v[argv.n - 1] = NULL;
	char *out = NULL, *err = NULL;
	int same = outv && errv && !strcmp(outv, errv);
	int rc = run_capture(argv.v, dir, outv || outf || quiet_out ? &out : NULL, errv || quiet_err ? &err : NULL, 0);
	argv.n--;
	strs_free(&argv);
	if (same && out && err) {
		Buf b = {0};
		buf_puts(&b, out);
		buf_puts(&b, err);
		free(out);
		out = buf_take(&b);
	}
	if (strip_out && out)
		for (size_t n = strlen(out); n && isspace((unsigned char)out[n - 1]);)
			out[--n] = 0;
	if (strip_err && err)
		for (size_t n = strlen(err); n && isspace((unsigned char)err[n - 1]);)
			err[--n] = 0;
	if (outf && out)
		write_file(outf, out, strlen(out), "wb");
	if (outv)
		setvar(m, outv, out ? out : "");
	if (errv && !same)
		setvar(m, errv, err ? err : "");
	if (resv) {
		char num[32];
		if (rc < 0)
			snprintf(num, sizeof num, "could not run");
		else
			snprintf(num, sizeof num, "%d", rc);
		setvar(m, resv, num);
	}
	free(out);
	free(err);
	if (fatal && rc != 0)
		return fail(m, "the command failed (%d)", rc);
	return ST_OK;
}

static int cm_cmake_parse_arguments(Cmk *m, Strs *a)
{
	if (need(m, a, 4))
		return ST_FATAL;
	size_t from = 4;
	Strs args = {0};
	const char *pre;
	Strs opt = {0}, one = {0}, multi = {0};
	if (!strcmp(a->v[0], "PARSE_ARGV")) {
		if (need(m, a, 5))
			return ST_FATAL;
		long k = strtol(a->v[1], NULL, 10);
		pre = a->v[2];
		list_split(a->v[3], &opt), list_split(a->v[4], &one);
		if (a->n > 5)
			list_split(a->v[5], &multi);
		const char *argc = lookup(m, "ARGC");
		for (long i = k; argc && i < strtol(argc, NULL, 10); i++) {
			char n[32];
			snprintf(n, sizeof n, "ARGV%ld", i);
			const char *v = lookup(m, n);
			strs_push(&args, v ? v : "");
		}
	} else {
		pre = a->v[0];
		list_split(a->v[1], &opt), list_split(a->v[2], &one), list_split(a->v[3], &multi);
		for (size_t i = from; i < a->n; i++)
			strs_push(&args, a->v[i]);
	}
	Map got = {0};
	Strs unparsed = {0};
	const char *cur = NULL;
	int cur_multi = 0;
	Strs acc = {0};
	char name[512];
#define FLUSH()                                                                                                   \
	do {                                                                                                      \
		if (cur) {                                                                                        \
			char *v = list_join(&acc, ";");                                                           \
			map_put(&got, cur, acc.n || cur_multi ? v : NULL);                                        \
			free(v);                                                                                  \
		}                                                                                                 \
		strs_free(&acc);                                                                                  \
		cur = NULL;                                                                                       \
	} while (0)
	for (size_t i = 0; i < args.n; i++) {
		const char *x = args.v[i];
		int kind = 0;
		for (size_t k = 0; k < opt.n; k++)
			if (!strcmp(opt.v[k], x))
				kind = 1;
		for (size_t k = 0; k < one.n; k++)
			if (!strcmp(one.v[k], x))
				kind = 2;
		for (size_t k = 0; k < multi.n; k++)
			if (!strcmp(multi.v[k], x))
				kind = 3;
		if (kind) {
			FLUSH();
			if (kind == 1)
				map_put(&got, x, "TRUE");
			else
				cur = x, cur_multi = kind == 3;
			continue;
		}
		if (cur) {
			strs_push(&acc, x);
			if (!cur_multi)
				FLUSH();
		} else
			strs_push(&unparsed, x);
	}
	FLUSH();
#undef FLUSH
	for (size_t k = 0; k < opt.n; k++) {
		snprintf(name, sizeof name, "%s_%s", pre, opt.v[k]);
		setvar(m, name, map_find(&got, opt.v[k]) ? "TRUE" : "FALSE");
	}
	Strs *lists[2] = {&one, &multi};
	for (int l = 0; l < 2; l++)
		for (size_t k = 0; k < lists[l]->n; k++) {
			snprintf(name, sizeof name, "%s_%s", pre, lists[l]->v[k]);
			Ent *e = map_find(&got, lists[l]->v[k]);
			setvar(m, name, e && e->v && *e->v ? e->v : NULL);
		}
	snprintf(name, sizeof name, "%s_UNPARSED_ARGUMENTS", pre);
	if (unparsed.n)
		list_put(m, name, &unparsed);
	else
		setvar(m, name, NULL);
	map_free(&got);
	strs_free(&unparsed), strs_free(&args), strs_free(&opt), strs_free(&one), strs_free(&multi);
	return ST_OK;
}

static int cm_get_cmake_property(Cmk *m, Strs *a)
{
	/* get_cmake_property(<var> <property>) */
	if (need(m, a, 2))
		return ST_FATAL;
	const char *out = a->v[0], *prop = a->v[1];
	if (!strcmp(prop, "VARIABLES") || !strcmp(prop, "CACHE_VARIABLES")) {
		Map seen = {0};
		Strs names = {0};
		if (!strcmp(prop, "VARIABLES")) {
			for (Scope *s = m->cur; s; s = s->up) {
				for (size_t i = 0; i < s->vars.nb; i++) {
					for (Ent *e = s->vars.b[i]; e; e = e->next) {
						if (map_find(&seen, e->k))
							continue;
						map_put(&seen, e->k, "1");
						if (e->v)
							strs_push(&names, e->k);
					}
				}
			}
		}
		for (size_t i = 0; i < m->cache.nb; i++) {
			for (Ent *e = m->cache.b[i]; e; e = e->next) {
				if (map_find(&seen, e->k))
					continue;
				map_put(&seen, e->k, "1");
				if (e->v)
					strs_push(&names, e->k);
			}
		}
		if (names.n > 1)
			qsort(names.v, names.n, sizeof *names.v, cmpstr);
		char *joined = list_join(&names, ";");
		setvar(m, out, joined);
		free(joined);
		strs_free(&names);
		map_free(&seen);
		return ST_OK;
	}
	Ent *e = map_find(&m->props, prop);
	setvar(m, out, e && e->v ? e->v : "NOTFOUND");
	return ST_OK;
}

/* get_directory_property(<var> <property>), of the folder that is read: the options and definitions that its
   add_compile_options and add_compile_definitions gave (cm_dir_list), as the build takes them */
static int cm_get_directory_property(Cmk *m, Strs *a)
{
	if (need(m, a, 2))
		return ST_FATAL;
	const char *prop = a->v[a->n - 1], *var;
	if (a->n > 2)
		return fail(m, "get_directory_property(%s %s) is not read here: only <var> <property>", a->v[0], a->v[1]);
	if (!strcmp(prop, "COMPILE_OPTIONS"))
		var = "__gui_compile_options";
	else if (!strcmp(prop, "COMPILE_DEFINITIONS"))
		var = "__gui_compile_definitions";
	else
		return fail(m, "get_directory_property(%s) is not read here", prop);
	const char *v = lookup(m, var);
	setvar(m, a->v[0], v ? v : "");
	return ST_OK;
}

static int cm_property(Cmk *m, Strs *a, int get)
{
	if (get) {
		/* get_property(<var> GLOBAL PROPERTY <name> [SET|DEFINED]) */
		if (need(m, a, 4))
			return ST_FATAL;
		if (strcmp(a->v[1], "GLOBAL"))
			return fail(m, "get_property(%s) is not read here", a->v[1]);
		Ent *e = map_find(&m->props, a->v[3]);
		if (a->n > 4)
			setvar(m, a->v[0], e ? "1" : "0");
		else
			setvar(m, a->v[0], e && e->v ? e->v : NULL);
		return ST_OK;
	}
	if (need(m, a, 1))
		return ST_FATAL;
	if (!strcmp(a->v[0], "GLOBAL")) {
		size_t i = 1;
		int append = 0;
		if (i < a->n && (!strcmp(a->v[i], "APPEND") || !strcmp(a->v[i], "APPEND_STRING")))
			append = 1, i++;
		if (i + 1 >= a->n || strcmp(a->v[i], "PROPERTY"))
			return fail(m, "set_property(GLOBAL) wants PROPERTY");
		const char *name = a->v[i + 1];
		Strs v = {0};
		Ent *e = map_find(&m->props, name);
		if (append && e && e->v)
			list_split(e->v, &v);
		for (size_t k = i + 2; k < a->n; k++)
			strs_push(&v, a->v[k]);
		char *s = list_join(&v, ";");
		map_put(&m->props, name, s);
		free(s);
		strs_free(&v);
		return ST_OK;
	}
	if (!strcmp(a->v[0], "TARGET")) {
		size_t i = 1;
		Strs ts = {0};
		while (i < a->n && strcmp(a->v[i], "PROPERTY"))
			strs_push(&ts, a->v[i++]);
		if (i + 2 < a->n && !strcmp(a->v[i + 1], "OUTPUT_NAME"))
			for (size_t k = 0; k < ts.n; k++) {
				Target *t = find_target(m, ts.v[k]);
				if (t) {
					free(t->output_name);
					t->output_name = xstrdup(a->v[i + 2]);
				}
			}
		strs_free(&ts);
	}
	/* SOURCE: the files that an object waits for (OBJECT_DEPENDS), a header that a rule makes among them, and its
	   COMPILE_DEFINITIONS */
	if (!strcmp(a->v[0], "SOURCE")) {
		size_t i = 1;
		int append = 0;
		Strs fs = {0};
		while (i < a->n && strcmp(a->v[i], "PROPERTY")) {
			if (!strcmp(a->v[i], "APPEND"))
				append = 1;
			else if (!strcmp(a->v[i], "DIRECTORY") || !strcmp(a->v[i], "TARGET_DIRECTORY"))
				i++;
			else {
				char *p = path_join(cur_src(m), a->v[i]);
				strs_push(&fs, p);
				free(p);
			}
			i++;
		}
		if (i + 1 < a->n && !strcmp(a->v[i + 1], "OBJECT_DEPENDS"))
			for (size_t k = 0; k < fs.n; k++) {
				Strs v = {0};
				if (append)
					list_split(cmk_source_depends(m, fs.v[k]), &v);
				for (size_t j = i + 2; j < a->n; j++)
					strs_push(&v, a->v[j]);
				char *s = list_join(&v, ";");
				map_put(&m->srcdeps, fs.v[k], s);
				free(s);
				strs_free(&v);
			}
		else if (i + 1 < a->n && !strcmp(a->v[i + 1], "COMPILE_DEFINITIONS"))
			/* as options of that source; more of them come behind those that it has */
			for (size_t k = 0; k < fs.n; k++) {
				Strs v = {0};
				list_split(cmk_source_opts(m, fs.v[k]), &v);
				for (size_t j = i + 2; j < a->n; j++) {
					Buf b = {0};
					buf_puts(&b, "-D");
					buf_puts(&b, a->v[j]);
					char *d = buf_take(&b);
					strs_push(&v, d);
					free(d);
				}
				char *s = list_join(&v, ";");
				map_put(&m->srcopts, fs.v[k], s);
				free(s);
				strs_free(&v);
			}
		strs_free(&fs);
	}
	/* CACHE: the menu of a cache entry (STRINGS), kept for the Config panel; DIRECTORY: nothing the build needs */
	if (!strcmp(a->v[0], "CACHE")) {
		size_t i = 1;
		Strs names = {0};
		while (i < a->n && strcmp(a->v[i], "PROPERTY"))
			strs_push(&names, a->v[i++]);
		if (i + 1 < a->n && !strcmp(a->v[i + 1], "STRINGS"))
			for (size_t k = 0; k < names.n; k++)
				for (size_t o = 0; o < m->nopts; o++)
					if (!strcmp(m->opts[o].name, names.v[k])) {
						strs_free(&m->opts[o].strings);
						for (size_t j = i + 2; j < a->n; j++)
							strs_push(&m->opts[o].strings, a->v[j]);
					}
		strs_free(&names);
	}
	return ST_OK;
}

static int cm_configure_file(Cmk *m, Strs *a)
{
	if (need(m, a, 2))
		return ST_FATAL;
	char *in = path_join(cur_src(m), a->v[0]), *out = path_join(cur_bin(m), a->v[1]);
	struct stat st;
	if (stat(out, &st) == 0 && S_ISDIR(st.st_mode)) {
		const char *base = strrchr(in, '/');
		char *o = path_join(out, base ? base + 1 : in);
		free(out);
		out = o;
	}
	int copyonly = 0, at_only = 0;
	for (size_t i = 2; i < a->n; i++)
		copyonly |= !strcmp(a->v[i], "COPYONLY"), at_only |= !strcmp(a->v[i], "@ONLY");
	size_t n;
	char *t = slurp(in, &n);
	int rc = ST_OK;
	if (!t)
		rc = fail(m, "configure_file: %s: %s", in, strerror(errno));
	else if (copyonly) {
		size_t on;
		char *old = slurp(out, &on);
		if (!(old && on == n && !memcmp(old, t, n)) && write_file(out, t, n, "wb"))
			rc = fail(m, "configure_file: %s: %s", out, strerror(errno));
		free(old);
	} else {
		Strs c = {0};
		strs_push(&c, "CONFIGURE"), strs_push(&c, "OUTPUT"), strs_push(&c, out), strs_push(&c, "CONTENT");
		strs_push(&c, t);
		if (at_only)
			strs_push(&c, "@ONLY");
		char *saved = xstrdup(cur_bin(m));
		rc = cm_file(m, &c);
		free(saved);
		strs_free(&c);
	}
	free(t);
	free(in);
	free(out);
	return rc;
}

static char *search_dirs(const Strs *dirs, const char *name, const char *suffix_list)
{
	for (size_t i = 0; i < dirs->n; i++) {
		const char *s = suffix_list;
		do {
			const char *e = strchr(s, '|');
			size_t sl = e ? (size_t)(e - s) : strlen(s);
			Buf b = {0};
			buf_puts(&b, dirs->v[i]);
			buf_putc(&b, '/');
			buf_puts(&b, name);
			buf_put(&b, s, sl);
			if (access(b.p, F_OK) == 0)
				return buf_take(&b);
			free(b.p);
			s = e ? e + 1 : NULL;
		} while (s);
	}
	return NULL;
}

/* find_program, find_path, find_library: the names in HINTS, PATHS and then the system's folders. The answer
   is cached as CMake caches it (a found entry is not looked for again) */
static int cm_find(Cmk *m, Strs *a, int kind)
{
	if (need(m, a, 2))
		return ST_FATAL;
	const char *var = a->v[0];
	const char *old = lookup(m, var);
	if (old && *old && !false_const(old))
		return ST_OK;
	Strs names = {0}, dirs = {0};
	int mode = 0, nodef = 0, required = 0;
	for (size_t i = 1; i < a->n; i++) {
		const char *x = a->v[i];
		if (!strcmp(x, "NAMES"))
			mode = 0;
		else if (!strcmp(x, "HINTS") || !strcmp(x, "PATHS"))
			mode = 1;
		else if (!strcmp(x, "PATH_SUFFIXES") || !strcmp(x, "DOC"))
			mode = 2;
		else if (!strncmp(x, "NO_", 3) && strstr(x, "DEFAULT_PATH"))
			nodef = !strcmp(x, "NO_DEFAULT_PATH");
		else if (!strcmp(x, "REQUIRED"))
			required = 1;
		else if (mode == 0)
			strs_push(&names, x);
		else if (mode == 1)
			strs_push(&dirs, x);
	}
	if (!nodef) {
		if (kind == 0) {
			const char *path = getenv("PATH");
			Strs p = {0};
			if (path) {
				char *pp = xstrdup(path);
				for (char *s = strtok(pp, ":"); s; s = strtok(NULL, ":"))
					strs_push(&p, s);
				free(pp);
			}
			strs_copy(&dirs, &p);
			strs_free(&p);
		} else if (kind == 1) {
			strs_push(&dirs, "/usr/local/include");
			strs_push(&dirs, "/usr/include");
		} else {
			if (sizeof(void *) == 8) {
				strs_push(&dirs, "/usr/local/lib64");
				strs_push(&dirs, "/usr/lib64");
				strs_push(&dirs, "/lib64");
				strs_push(&dirs, "/usr/lib/x86_64-linux-gnu");
				strs_push(&dirs, "/usr/lib/aarch64-linux-gnu");
			}
			strs_push(&dirs, "/usr/local/lib");
			strs_push(&dirs, "/usr/lib");
			strs_push(&dirs, "/lib");
		}
	}
	{
		/* the entry it makes, with CMake's words for it (cmFindProgramCommand and the others), or DOC's */
		const char *cmd = m->at ? m->at->name : "";
		const char *doc = kind == 0 ? "Path to a program." : kind == 2 ? "Path to a library." : "Path to a file.";
		for (size_t i = 1; i + 1 < a->n; i++)
			if (!strcmp(a->v[i], "DOC"))
				doc = a->v[i + 1];
		opt_rec(m, var, !strcasecmp(cmd, "find_path") ? "PATH" : "FILEPATH", doc, "");
	}
	char *found = NULL;
	for (size_t i = 0; i < names.n && !found; i++) {
		if (kind == 0) {
			if (path_is_abs(names.v[i]) && access(names.v[i], X_OK) == 0)
				found = xstrdup(names.v[i]);
			else
				found = search_dirs(&dirs, names.v[i], "");
		} else if (kind == 1) {
			found = search_dirs(&dirs, names.v[i], "");
			if (found) {
				/* the folder the name is in, less the name's own folders */
				found[strlen(found) - strlen(names.v[i]) - 1] = 0;
			}
		} else {
			Buf b = {0};
			buf_puts(&b, "lib");
			buf_puts(&b, names.v[i]);
			found = search_dirs(&dirs, b.p, ".so|.a|.dylib");
			free(b.p);
			if (!found && strchr(names.v[i], '.'))
				found = search_dirs(&dirs, names.v[i], "");
		}
	}
	int rc = ST_OK;
	if (found)
		map_put(&m->cache, var, found);
	else {
		Buf b = {0};
		buf_puts(&b, var);
		buf_puts(&b, "-NOTFOUND");
		map_put(&m->cache, var, b.p);
		free(b.p);
		if (required)
			rc = fail(m, "%s: none of the names was found", var);
	}
	free(found);
	strs_free(&names);
	strs_free(&dirs);
	return rc;
}

static Target *new_target(Cmk *m, const char *name, int kind);

static int cm_find_package(Cmk *m, Strs *a)
{
	if (need(m, a, 1))
		return ST_FATAL;
	const char *p = a->v[0];
	int required = 0;
	for (size_t i = 1; i < a->n; i++)
		required |= !strcmp(a->v[i], "REQUIRED");
	char name[256];
	snprintf(name, sizeof name, "%s_FOUND", p);
	if (!strcmp(p, "Threads")) {
		setvar(m, name, "TRUE");
		setvar(m, "CMAKE_THREAD_LIBS_INIT", "-pthread");
		if (!find_target(m, "Threads::Threads"))
			new_target(m, "Threads::Threads", TGT_CUSTOM);
		return ST_OK;
	}
	if (!strcmp(p, "Git")) {
		Strs f = {0};
		strs_push(&f, "GIT_EXECUTABLE");
		strs_push(&f, "git");
		int rc = cm_find(m, &f, 0);
		strs_free(&f);
		const char *g = lookup(m, "GIT_EXECUTABLE");
		setvar(m, "GIT_FOUND", g && !false_const(g) ? "TRUE" : "FALSE");
		setvar(m, "Git_FOUND", g && !false_const(g) ? "TRUE" : "FALSE");
		return rc;
	}
	if (!strcmp(p, "PkgConfig")) {
		Strs f = {0};
		strs_push(&f, "PKG_CONFIG_EXECUTABLE");
		strs_push(&f, "pkg-config");
		int rc = cm_find(m, &f, 0);
		strs_free(&f);
		Strs adv = {0};
		strs_push(&adv, "PKG_CONFIG_EXECUTABLE");
		cm_mark_as_advanced(m, &adv);
		strs_free(&adv);
		const char *pc = lookup(m, "PKG_CONFIG_EXECUTABLE");
		const char *ok = pc && !false_const(pc) ? "TRUE" : "FALSE";
		setvar(m, "PKG_CONFIG_FOUND", ok);
		setvar(m, "PkgConfig_FOUND", ok);
		if (required && !strcmp(ok, "FALSE"))
			return fail(m, "PkgConfig: pkg-config not found");
		return rc;
	}
	setvar(m, name, "FALSE");
	if (required)
		return fail(m, "the package %s: the GUI looks for Threads, Git and PkgConfig only", p);
	return ST_OK;
}

static void split_ws(const char *s, Strs *out)
{
	if (!s)
		return;
	char *t = xstrdup(s);
	for (char *w = strtok(t, " \t\r\n"); w; w = strtok(NULL, " \t\r\n"))
		strs_push(out, w);
	free(t);
}

static int cm_pkg_check_modules(Cmk *m, Strs *a)
{
	if (need(m, a, 2))
		return ST_FATAL;
	const char *prefix = a->v[0];
	int required = 0, imported = 0;
	Strs mods = {0};
	for (size_t i = 1; i < a->n; i++) {
		const char *w = a->v[i];
		if (!strcmp(w, "REQUIRED"))
			required = 1;
		else if (!strcmp(w, "IMPORTED_TARGET"))
			imported = 1;
		else if (!strcmp(w, "QUIET") || !strcmp(w, "GLOBAL") ||
		         !strcmp(w, "NO_CMAKE_PATH") || !strcmp(w, "NO_CMAKE_ENVIRONMENT_PATH"))
			continue;
		else
			strs_push(&mods, w);
	}
	const char *pc = lookup(m, "PKG_CONFIG_EXECUTABLE");
	if (!pc || false_const(pc) || mods.n == 0) {
		strs_free(&mods);
		char vn[256];
		snprintf(vn, sizeof vn, "%s_FOUND", prefix);
		setvar(m, vn, "0");
		return required ? fail(m, "pkg_check_modules(%s): pkg-config not found", prefix) : ST_OK;
	}
	char **av = xmalloc((mods.n + 4) * sizeof *av);
	av[0] = (char *)pc;
	av[1] = "--exists";
	for (size_t i = 0; i < mods.n; i++)
		av[2 + i] = mods.v[i];
	av[2 + mods.n] = NULL;
	int st = run_capture(av, NULL, NULL, NULL, 1);
	char vn[256];
	snprintf(vn, sizeof vn, "%s_FOUND", prefix);
	if (st != 0) {
		free(av);
		strs_free(&mods);
		setvar(m, vn, "0");
		return required ? fail(m, "pkg_check_modules(%s): package not found", prefix) : ST_OK;
	}
	setvar(m, vn, "1");
	char *cf_out = NULL, *lb_out = NULL;
	av[1] = "--cflags";
	run_capture(av, NULL, &cf_out, NULL, 1);
	av[1] = "--libs";
	run_capture(av, NULL, &lb_out, NULL, 1);
	free(av);
	strs_free(&mods);
	Strs cflags = {0}, lflags = {0}, incs = {0}, defs = {0}, copts = {0};
	split_ws(cf_out, &cflags);
	split_ws(lb_out, &lflags);
	for (size_t i = 0; i < cflags.n; i++) {
		const char *f = cflags.v[i];
		if (!strncmp(f, "-I", 2) && f[2])
			strs_push(&incs, f + 2);
		else if (!strncmp(f, "-D", 2) && f[2])
			strs_push(&defs, f + 2);
		else
			strs_push(&copts, f);
	}
	snprintf(vn, sizeof vn, "%s_INCLUDE_DIRS", prefix);
	list_put(m, vn, &incs);
	snprintf(vn, sizeof vn, "%s_CFLAGS", prefix);
	list_put(m, vn, &cflags);
	snprintf(vn, sizeof vn, "%s_LDFLAGS", prefix);
	list_put(m, vn, &lflags);
	snprintf(vn, sizeof vn, "%s_LIBRARIES", prefix);
	list_put(m, vn, &lflags);
	if (imported) {
		char tn[256];
		snprintf(tn, sizeof tn, "PkgConfig::%s", prefix);
		Target *t = find_target(m, tn);
		if (!t)
			t = new_target(m, tn, TGT_IMPORTED);
		for (size_t i = 0; i < incs.n; i++)
			strs_push(&t->incs, incs.v[i]);
		for (size_t i = 0; i < defs.n; i++)
			strs_push(&t->defs, defs.v[i]);
		for (size_t i = 0; i < copts.n; i++)
			strs_push(&t->copts, copts.v[i]);
		for (size_t i = 0; i < lflags.n; i++)
			strs_push(&t->libs, lflags.v[i]);
	}
	free(cf_out);
	free(lb_out);
	strs_free(&cflags);
	strs_free(&lflags);
	strs_free(&incs);
	strs_free(&defs);
	strs_free(&copts);
	return ST_OK;
}

static int cm_separate_arguments(Cmk *m, Strs *a)
{
	if (need(m, a, 1))
		return ST_FATAL;
	const char *in = a->n >= 3 ? a->v[a->n - 1] : lookup(m, a->v[0]);
	Strs o = {0};
	if (in) {
		char *t = xstrdup(in);
		for (char *s = strtok(t, " \t\n"); s; s = strtok(NULL, " \t\n"))
			strs_push(&o, s);
		free(t);
	}
	list_put(m, a->v[0], &o);
	strs_free(&o);
	return ST_OK;
}

/* ---- targets and custom commands: recorded for build.c ---- */

static Target *find_target(Cmk *m, const char *name)
{
	for (size_t i = 0; i < m->ntg; i++)
		if (!strcmp(m->tg[i]->name, name))
			return m->tg[i];
	return NULL;
}

Target *cmk_target(Cmk *m, const char *name) { return find_target(m, name); }
size_t cmk_ntargets(Cmk *m) { return m->ntg; }
Target *cmk_target_at(Cmk *m, size_t i) { return i < m->ntg ? m->tg[i] : NULL; }

Rule *cmk_rule_for(Cmk *m, const char *output)
{
	for (size_t i = 0; i < m->nrules; i++)
		for (size_t j = 0; j < m->rules[i]->outputs.n; j++)
			if (!strcmp(m->rules[i]->outputs.v[j], output))
				return m->rules[i];
	return NULL;
}

const char *cmk_source_opts(Cmk *m, const char *path)
{
	Ent *e = map_find(&m->srcopts, path);
	return e ? e->v : NULL;
}

const char *cmk_source_depends(Cmk *m, const char *path)
{
	Ent *e = map_find(&m->srcdeps, path);
	return e ? e->v : NULL;
}

static Target *new_target(Cmk *m, const char *name, int kind)
{
	Target *t = xmalloc(sizeof *t);
	memset(t, 0, sizeof *t);
	t->name = xstrdup(name);
	t->kind = kind;
	t->srcdir = xstrdup(cur_src(m));
	t->bindir = xstrdup(cur_bin(m));
	/* the directory's compile options and definitions as they are now (add_compile_options), and the
	   language standard (CMAKE_C_STANDARD, CMAKE_C_EXTENSIONS) */
	list_split(lookup(m, "__gui_compile_options"), &t->copts);
	list_split(lookup(m, "__gui_compile_definitions"), &t->defs);
	list_split(lookup(m, "__gui_include_directories"), &t->incs);
	m->tg = xrealloc(m->tg, (m->ntg + 1) * sizeof *m->tg);
	m->tg[m->ntg++] = t;
	return t;
}

static int is_genex(const char *s) { return s[0] == '$' && s[1] == '<'; }

static void push_source(Cmk *m, Target *t, const char *s)
{
	if (is_genex(s) || path_is_abs(s))
		strs_push(&t->srcs, s);
	else {
		char *p = path_join(cur_src(m), s);
		if (access(p, F_OK)) {
			/* a generated source of the binary folder */
			char *q = path_join(cur_bin(m), s);
			if (cmk_rule_for(m, q) || access(p, F_OK)) {
				free(p);
				p = q;
			} else
				free(q);
		}
		strs_push(&t->srcs, p);
		free(p);
	}
}

static int cm_add_target(Cmk *m, Strs *a, int lib)
{
	if (need(m, a, 1))
		return ST_FATAL;
	if (find_target(m, a->v[0]))
		return fail(m, "the target %s is made twice", a->v[0]);
	size_t i = 1;
	int kind = lib ? TGT_OBJLIB : TGT_EXE;
	if (lib && i < a->n) {
		if (!strcmp(a->v[i], "INTERFACE") || !strcmp(a->v[i], "SHARED") || !strcmp(a->v[i], "MODULE"))
			return fail(m, "add_library(%s): only OBJECT and STATIC libraries are made here", a->v[i]);
		if (!strcmp(a->v[i], "OBJECT") || !strcmp(a->v[i], "STATIC"))
			i++;
	}
	Target *t = new_target(m, a->v[0], kind);
	for (; i < a->n; i++) {
		if (!strcmp(a->v[i], "WIN32") || !strcmp(a->v[i], "MACOSX_BUNDLE") || !strcmp(a->v[i], "EXCLUDE_FROM_ALL"))
			continue;
		push_source(m, t, a->v[i]);
	}
	return ST_OK;
}

static int cm_target_add(Cmk *m, Strs *a, int what)
{
	if (need(m, a, 1))
		return ST_FATAL;
	Target *t = find_target(m, a->v[0]);
	if (!t)
		return fail(m, "no target %s", a->v[0]);
	for (size_t i = 1; i < a->n; i++) {
		const char *x = a->v[i];
		if (!strcmp(x, "PRIVATE") || !strcmp(x, "PUBLIC") || !strcmp(x, "INTERFACE") || !strcmp(x, "BEFORE") ||
		    !strcmp(x, "SYSTEM") || !strcmp(x, "AFTER"))
			continue;
		switch (what) {
		case 0: push_source(m, t, x); break;
		case 1: strs_push(&t->copts, x); break;
		case 2: strs_push(&t->defs, x[0] == '-' && x[1] == 'D' ? x + 2 : x); break;
		case 3: {
			char *p = is_genex(x) ? xstrdup(x) : path_join(cur_src(m), x);
			strs_push(&t->incs, p);
			free(p);
			break;
		}
		case 4: strs_push(&t->libs, x); break;
		case 5: strs_push(&t->lopts, x); break;
		case 6: strs_push(&t->deps, x); break;
		}
	}
	return ST_OK;
}

static int cm_set_target_properties(Cmk *m, Strs *a)
{
	size_t i = 0;
	Strs ts = {0};
	while (i < a->n && strcmp(a->v[i], "PROPERTIES"))
		strs_push(&ts, a->v[i++]);
	for (i++; i + 1 < a->n; i += 2)
		if (!strcmp(a->v[i], "OUTPUT_NAME"))
			for (size_t k = 0; k < ts.n; k++) {
				Target *t = find_target(m, ts.v[k]);
				if (t) {
					free(t->output_name);
					t->output_name = xstrdup(a->v[i + 1]);
				}
			}
	strs_free(&ts);
	return ST_OK;
}

static int cm_set_source_files_properties(Cmk *m, Strs *a)
{
	size_t i = 0;
	Strs fs = {0};
	while (i < a->n && strcmp(a->v[i], "PROPERTIES")) {
		if (!strcmp(a->v[i], "DIRECTORY") || !strcmp(a->v[i], "TARGET_DIRECTORY")) {
			i += 2;
			continue;
		}
		char *p = path_join(cur_src(m), a->v[i++]);
		strs_push(&fs, p);
		free(p);
	}
	for (i++; i + 1 < a->n; i += 2)
		if (!strcmp(a->v[i], "COMPILE_OPTIONS") || !strcmp(a->v[i], "COMPILE_FLAGS"))
			for (size_t k = 0; k < fs.n; k++)
				map_put(&m->srcopts, fs.v[k], a->v[i + 1]);
		else if (!strcmp(a->v[i], "OBJECT_DEPENDS"))
			for (size_t k = 0; k < fs.n; k++)
				map_put(&m->srcdeps, fs.v[k], a->v[i + 1]);
	strs_free(&fs);
	return ST_OK;
}

/* the COMMAND lists, DEPENDS, WORKING_DIRECTORY and COMMENT of add_custom_command and add_custom_target, from
   argument FROM */
static void custom_parts(Cmk *m, Strs *a, size_t from, Strs **cmds, size_t *ncmds, Strs *outs, Strs *deps,
			 Strs *byp, char **workdir, char **comment, int first_is_cmd)
{
	enum { NONE, OUT, CMD, DEP, BYP, SKIP1, SKIPN };
	int mode = first_is_cmd ? CMD : NONE;
	if (first_is_cmd) {
		*cmds = xrealloc(*cmds, (*ncmds + 1) * sizeof **cmds);
		memset(&(*cmds)[(*ncmds)++], 0, sizeof **cmds);
	}
	for (size_t i = from; i < a->n; i++) {
		const char *x = a->v[i];
		if (!strcmp(x, "OUTPUT"))
			mode = OUT;
		else if (!strcmp(x, "COMMAND")) {
			mode = CMD;
			*cmds = xrealloc(*cmds, (*ncmds + 1) * sizeof **cmds);
			memset(&(*cmds)[(*ncmds)++], 0, sizeof **cmds);
		} else if (!strcmp(x, "DEPENDS") || !strcmp(x, "MAIN_DEPENDENCY"))
			mode = DEP;
		else if (!strcmp(x, "BYPRODUCTS"))
			mode = BYP;
		else if (!strcmp(x, "WORKING_DIRECTORY") && i + 1 < a->n) {
			free(*workdir);
			*workdir = path_join(cur_bin(m), a->v[++i]);
		} else if (!strcmp(x, "COMMENT") && i + 1 < a->n) {
			free(*comment);
			*comment = xstrdup(a->v[++i]);
		} else if (!strcmp(x, "VERBATIM") || !strcmp(x, "USES_TERMINAL") || !strcmp(x, "COMMAND_EXPAND_LISTS") ||
			   !strcmp(x, "APPEND") || !strcmp(x, "ALL") || !strcmp(x, "CODEGEN"))
			continue;
		else if (!strcmp(x, "DEPFILE") || !strcmp(x, "JOB_POOL") || !strcmp(x, "IMPLICIT_DEPENDS") ||
			 !strcmp(x, "JOB_SERVER_AWARE"))
			i++, mode = NONE;
		else if (!strcmp(x, "SOURCES"))
			mode = SKIPN;
		else if (mode == OUT) {
			char *p = path_join(cur_bin(m), x);
			strs_push(outs, p);
			free(p);
		} else if (mode == CMD)
			strs_push(&(*cmds)[*ncmds - 1], x);
		else if (mode == DEP) {
			char *p = strchr(x, '/') && !path_is_abs(x) && !is_genex(x) ? path_join(cur_src(m), x) : xstrdup(x);
			strs_push(deps, p);
			free(p);
		} else if (mode == BYP) {
			char *p = path_join(cur_bin(m), x);
			strs_push(byp, p);
			free(p);
		}
	}
}

static int cm_add_custom_command(Cmk *m, Strs *a)
{
	if (need(m, a, 2))
		return ST_FATAL;
	if (strcmp(a->v[0], "OUTPUT"))
		return fail(m, "add_custom_command(TARGET ...) is not read here");
	Rule *r = xmalloc(sizeof *r);
	memset(r, 0, sizeof *r);
	custom_parts(m, a, 0, &r->cmds, &r->ncmds, &r->outputs, &r->depends, &r->byproducts, &r->workdir, &r->comment,
		     0);
	if (!r->workdir)
		r->workdir = xstrdup(cur_bin(m));
	m->rules = xrealloc(m->rules, (m->nrules + 1) * sizeof *m->rules);
	m->rules[m->nrules++] = r;
	return ST_OK;
}

static int cm_add_custom_target(Cmk *m, Strs *a)
{
	if (need(m, a, 1))
		return ST_FATAL;
	if (find_target(m, a->v[0]))
		return fail(m, "the target %s is made twice", a->v[0]);
	Target *t = new_target(m, a->v[0], TGT_CUSTOM);
	size_t i = 1;
	if (i < a->n && !strcmp(a->v[i], "ALL"))
		t->all = 1, i++;
	Strs outs = {0}, byp = {0};
	int first = i < a->n && strcmp(a->v[i], "COMMAND") && strcmp(a->v[i], "DEPENDS") &&
		    strcmp(a->v[i], "WORKING_DIRECTORY") && strcmp(a->v[i], "COMMENT") && strcmp(a->v[i], "VERBATIM") &&
		    strcmp(a->v[i], "BYPRODUCTS") && strcmp(a->v[i], "SOURCES");
	custom_parts(m, a, i, &t->cmds, &t->ncmds, &outs, &t->cdepends, &byp, &t->workdir, &t->comment, first);
	if (!t->workdir)
		t->workdir = xstrdup(cur_bin(m));
	strs_free(&outs);
	strs_free(&byp);
	return ST_OK;
}

/* add_compile_options and friends: the directory's own, kept in a variable of its scope so that a subdirectory
   inherits them and its own stay in it */
static int cm_dir_list(Cmk *m, Strs *a, const char *var)
{
	Strs l = {0};
	list_split(lookup(m, var), &l);
	for (size_t i = 0; i < a->n; i++) {
		if (!strcmp(a->v[i], "BEFORE") || !strcmp(a->v[i], "AFTER") || !strcmp(a->v[i], "SYSTEM"))
			continue;
		if (!strcmp(var, "__gui_include_directories")) {
			char *p = path_join(cur_src(m), a->v[i]);
			strs_push(&l, p);
			free(p);
		} else
			strs_push(&l, a->v[i][0] == '-' && a->v[i][1] == 'D' && strstr(var, "definitions") ? a->v[i] + 2
													       : a->v[i]);
	}
	list_put(m, var, &l);
	strs_free(&l);
	return ST_OK;
}

/* cmake_host_system_information(RESULT <var> QUERY <key>...): the counts of cores and the memory */
static int cm_host_info(Cmk *m, Strs *a)
{
	if (need(m, a, 4) || strcmp(a->v[0], "RESULT") || strcmp(a->v[2], "QUERY"))
		return fail(m, "cmake_host_system_information(RESULT <var> QUERY <key>...) is the form read here");
	Strs o = {0};
	for (size_t i = 3; i < a->n; i++) {
		char num[64];
		const char *k = a->v[i];
		if (!strcmp(k, "NUMBER_OF_PHYSICAL_CORES") || !strcmp(k, "NUMBER_OF_LOGICAL_CORES"))
#ifdef _SC_NPROCESSORS_ONLN
			snprintf(num, sizeof num, "%ld", sysconf(_SC_NPROCESSORS_ONLN));
#else
			snprintf(num, sizeof num, "1"); /* DOS */
#endif
		else if (!strcmp(k, "TOTAL_PHYSICAL_MEMORY")) {
			long long mib = 4096;
#ifdef _SC_PHYS_PAGES
			mib = (long long)sysconf(_SC_PHYS_PAGES) * sysconf(_SC_PAGESIZE) / (1024 * 1024);
#endif
			snprintf(num, sizeof num, "%lld", mib);
		} else {
			strs_free(&o);
			return fail(m, "cmake_host_system_information(QUERY %s) is not read here", k);
		}
		strs_push(&o, num);
	}
	list_put(m, a->v[1], &o);
	strs_free(&o);
	return ST_OK;
}

static int cm_nothing(Cmk *m, Strs *a)
{
	(void)m, (void)a;
	return ST_OK;
}

/* ---- running ---- */

static int run(Cmk *m, Cmd *c, int lo, int hi);

/* the index of the command closing the block that c[i] opens (OPEN ... CLOSE nested), or -1 */
static int block_end(Cmd *c, int i, int hi, const char *open, const char *close)
{
	int d = 0;
	for (int k = i; k < hi; k++) {
		if (!strcmp(c[k].name, open))
			d++;
		else if (!strcmp(c[k].name, close) && --d == 0)
			return k;
	}
	return -1;
}

static int call_def(Cmk *m, Def *d, Strs *a)
{
	char num[32], name[64];
	if (m->depth > 200)
		return fail(m, "calls nested more than 200 deep");
	if (a->n < d->params.n)
		return fail(m, "%s wants %zu arguments, %zu given", d->name, d->params.n, a->n);
	Strs argn = {0};
	for (size_t i = d->params.n; i < a->n; i++)
		strs_push(&argn, a->v[i]);
	char *argn_s = list_join(&argn, ";"), *argv_s = list_join(a, ";");
	strs_free(&argn);
	snprintf(num, sizeof num, "%zu", a->n);
	int rc;
	m->depth++;
	if (!d->macro) {
		Scope *s = xmalloc(sizeof *s);
		memset(s, 0, sizeof *s);
		s->up = m->cur;
		m->cur = s;
		for (size_t i = 0; i < d->params.n; i++)
			setvar(m, d->params.v[i], a->v[i]);
		setvar(m, "ARGN", argn_s);
		setvar(m, "ARGV", argv_s);
		setvar(m, "ARGC", num);
		for (size_t i = 0; i < a->n; i++) {
			snprintf(name, sizeof name, "ARGV%zu", i);
			setvar(m, name, a->v[i]);
		}
		setvar(m, "CMAKE_CURRENT_FUNCTION", d->name);
		/* the file the function is defined in */
		const char *ff = d->c[d->lo - 1].file;
		char *fd = xstrdup(ff);
		char *sl = strrchr(fd, '/');
		if (sl)
			*sl = 0;
		setvar(m, "CMAKE_CURRENT_FUNCTION_LIST_FILE", ff);
		setvar(m, "CMAKE_CURRENT_FUNCTION_LIST_DIR", fd);
		free(fd);
		rc = run(m, d->c, d->lo, d->hi);
		m->cur = s->up;
		map_free(&s->vars);
		free(s);
		if (rc == ST_RETURN || rc == ST_BREAK || rc == ST_CONTINUE)
			rc = ST_OK;
	} else {
		/* a macro: its parameters' references replaced in the text of its commands, which then run in the
		   caller's scope */
		Strs keys = {0}, vals = {0};
		for (size_t i = 0; i < d->params.n; i++)
			strs_push(&keys, d->params.v[i]), strs_push(&vals, a->v[i]);
		strs_push(&keys, "ARGN"), strs_push(&vals, argn_s);
		strs_push(&keys, "ARGV"), strs_push(&vals, argv_s);
		strs_push(&keys, "ARGC"), strs_push(&vals, num);
		for (size_t i = 0; i < a->n && i < 10; i++) {
			snprintf(name, sizeof name, "ARGV%zu", i);
			strs_push(&keys, name), strs_push(&vals, a->v[i]);
		}
		int n = d->hi - d->lo;
		Cmd *cc = xmalloc((size_t)(n ? n : 1) * sizeof *cc);
		for (int k = 0; k < n; k++) {
			const Cmd *o = &d->c[d->lo + k];
			cc[k] = *o;
			cc[k].a = xmalloc((size_t)(o->na ? o->na : 1) * sizeof *cc[k].a);
			for (int j = 0; j < o->na; j++) {
				cc[k].a[j].kind = o->a[j].kind;
				if (o->a[j].kind == ARG_BRACKET) {
					cc[k].a[j].text = xstrdup(o->a[j].text);
					continue;
				}
				Buf b = {0};
				for (const char *s = o->a[j].text; *s;) {
					size_t hit = keys.n;
					if (s[0] == '$' && s[1] == '{')
						for (size_t q = 0; q < keys.n; q++) {
							size_t kl = strlen(keys.v[q]);
							if (!strncmp(s + 2, keys.v[q], kl) && s[2 + kl] == '}') {
								hit = q;
								break;
							}
						}
					if (hit < keys.n) {
						buf_puts(&b, vals.v[hit]);
						s += strlen(keys.v[hit]) + 3;
					} else
						buf_putc(&b, *s++);
				}
				cc[k].a[j].text = buf_take(&b);
			}
		}
		rc = run(m, cc, 0, n);
		for (int k = 0; k < n; k++) {
			for (int j = 0; j < cc[k].na; j++)
				free(cc[k].a[j].text);
			free(cc[k].a);
		}
		free(cc);
		strs_free(&keys);
		strs_free(&vals);
	}
	m->depth--;
	free(argn_s);
	free(argv_s);
	return rc;
}

static const struct {
	const char *name;
	CmdFn fn;
} builtins[] = {
	{"set", cm_set},
	{"unset", cm_unset},
	{"option", cm_option},
	{"list", cm_list},
	{"string", cm_string},
	{"math", cm_math},
	{"message", cm_message},
	{"file", cm_file},
	{"get_filename_component", cm_get_filename_component},
	{"cmake_path", cm_cmake_path},
	{"include", cm_include},
	{"include_guard", cm_include_guard},
	{"add_subdirectory", cm_add_subdirectory},
	{"execute_process", cm_execute_process},
	{"cmake_parse_arguments", cm_cmake_parse_arguments},
	{"configure_file", cm_configure_file},
	{"find_package", cm_find_package},
	{"pkg_check_modules", cm_pkg_check_modules},
	{"separate_arguments", cm_separate_arguments},
	{"add_custom_command", cm_add_custom_command},
	{"add_custom_target", cm_add_custom_target},
	{"set_target_properties", cm_set_target_properties},
	{"set_source_files_properties", cm_set_source_files_properties},
	{"cmake_minimum_required", cm_nothing},
	{"cmake_policy", cm_nothing},
	{"project", cm_nothing},
	{"enable_language", cm_nothing},
	{"enable_testing", cm_nothing},
	{"add_test", cm_nothing},
	{"set_tests_properties", cm_nothing},
	{"install", cm_nothing},
	{"mark_as_advanced", cm_mark_as_advanced},
	{"set_directory_properties", cm_nothing},
	{"get_cmake_property", cm_get_cmake_property},
	{"get_directory_property", cm_get_directory_property},
	{"cmake_host_system_information", cm_host_info},
};

static int call(Cmk *m, Cmd *c)
{
	const char *n = c->name;
	Strs a = {0};
	args_eval(m, c, &a, NULL);
	int rc = ST_OK;
	for (Def *d = m->defs; d; d = d->next)
		if (ieq(d->name, n)) {
			rc = call_def(m, d, &a);
			strs_free(&a);
			return rc;
		}
	size_t nb = sizeof builtins / sizeof *builtins, i;
	for (i = 0; i < nb; i++)
		if (!strcmp(builtins[i].name, n)) {
			rc = builtins[i].fn(m, &a);
			break;
		}
	if (i == nb) {
		if (!strcmp(n, "get_property"))
			rc = cm_property(m, &a, 1);
		else if (!strcmp(n, "set_property"))
			rc = cm_property(m, &a, 0);
		else if (!strcmp(n, "find_program"))
			rc = cm_find(m, &a, 0);
		else if (!strcmp(n, "find_path") || !strcmp(n, "find_file"))
			rc = cm_find(m, &a, 1);
		else if (!strcmp(n, "find_library"))
			rc = cm_find(m, &a, 2);
		else if (!strcmp(n, "add_executable"))
			rc = cm_add_target(m, &a, 0);
		else if (!strcmp(n, "add_library"))
			rc = cm_add_target(m, &a, 1);
		else if (!strcmp(n, "target_sources"))
			rc = cm_target_add(m, &a, 0);
		else if (!strcmp(n, "target_compile_options"))
			rc = cm_target_add(m, &a, 1);
		else if (!strcmp(n, "target_compile_definitions"))
			rc = cm_target_add(m, &a, 2);
		else if (!strcmp(n, "target_include_directories"))
			rc = cm_target_add(m, &a, 3);
		else if (!strcmp(n, "target_link_libraries"))
			rc = cm_target_add(m, &a, 4);
		else if (!strcmp(n, "target_link_options"))
			rc = cm_target_add(m, &a, 5);
		else if (!strcmp(n, "add_dependencies"))
			rc = cm_target_add(m, &a, 6);
		else if (!strcmp(n, "add_compile_options"))
			rc = cm_dir_list(m, &a, "__gui_compile_options");
		else if (!strcmp(n, "add_compile_definitions") || !strcmp(n, "add_definitions"))
			rc = cm_dir_list(m, &a, "__gui_compile_definitions");
		else if (!strcmp(n, "include_directories"))
			rc = cm_dir_list(m, &a, "__gui_include_directories");
		else
			rc = fail(m, "the GUI's reader of CMake has no command %s", n);
	}
	strs_free(&a);
	return rc;
}

static int run(Cmk *m, Cmd *c, int lo, int hi)
{
	for (int i = lo; i < hi; i++) {
		Cmd *x = &c[i];
		const Cmd *saved = m->at;
		m->at = x;
		const char *n = x->name;
		int rc = ST_OK;
		if (!strcmp(n, "if")) {
			int end = block_end(c, i, hi, "if", "endif");
			if (end < 0)
				return fail(m, "if() without endif()");
			/* the branches: if, then each elseif and else at this depth */
			int at = i, done = 0;
			while (at < end && !done) {
				int next = end, d = 0;
				for (int k = at + 1; k < end; k++) {
					if (!strcmp(c[k].name, "if"))
						d++;
					else if (!strcmp(c[k].name, "endif"))
						d--;
					else if (d == 0 && (!strcmp(c[k].name, "elseif") || !strcmp(c[k].name, "else"))) {
						next = k;
						break;
					}
				}
				int take;
				if (!strcmp(c[at].name, "else"))
					take = 1;
				else {
					m->at = &c[at];
					take = condition(m, &c[at]);
					if (take < 0)
						return ST_FATAL;
				}
				if (take) {
					rc = run(m, c, at + 1, next);
					done = 1;
				}
				at = next;
			}
			i = end;
		} else if (!strcmp(n, "foreach")) {
			int end = block_end(c, i, hi, "foreach", "endforeach");
			if (end < 0)
				return fail(m, "foreach() without endforeach()");
			Strs a = {0}, items = {0};
			args_eval(m, x, &a, NULL);
			if (!a.n) {
				strs_free(&a);
				return fail(m, "foreach() without a variable");
			}
			const char *var = a.v[0];
			if (a.n > 1 && !strcmp(a.v[1], "RANGE")) {
				long b = 0, e, st = 1;
				if (a.n == 3)
					e = strtol(a.v[2], NULL, 10);
				else {
					b = a.n > 2 ? strtol(a.v[2], NULL, 10) : 0;
					e = a.n > 3 ? strtol(a.v[3], NULL, 10) : 0;
					st = a.n > 4 ? strtol(a.v[4], NULL, 10) : 1;
				}
				for (long k = b; st > 0 ? k <= e : k >= e; k += st) {
					char num[32];
					snprintf(num, sizeof num, "%ld", k);
					strs_push(&items, num);
					if (!st)
						break;
				}
			} else if (a.n > 1 && !strcmp(a.v[1], "IN")) {
				int lists = 0;
				for (size_t k = 2; k < a.n; k++) {
					if (!strcmp(a.v[k], "LISTS"))
						lists = 1;
					else if (!strcmp(a.v[k], "ITEMS"))
						lists = 0;
					else if (!strcmp(a.v[k], "ZIP_LISTS")) {
						strs_free(&a);
						return fail(m, "foreach(IN ZIP_LISTS) is not read here");
					} else if (lists)
						list_split(lookup(m, a.v[k]), &items);
					else
						strs_push(&items, a.v[k]);
				}
			} else
				for (size_t k = 1; k < a.n; k++)
					strs_push(&items, a.v[k]);
			const char *old = lookup(m, var);
			char *saved_v = old ? xstrdup(old) : NULL;
			int had = map_find(&m->cur->vars, var) != NULL;
			for (size_t k = 0; k < items.n; k++) {
				setvar(m, var, items.v[k]);
				rc = run(m, c, i + 1, end);
				if (rc == ST_BREAK) {
					rc = ST_OK;
					break;
				}
				if (rc == ST_CONTINUE)
					rc = ST_OK;
				if (rc != ST_OK)
					break;
			}
			/* the loop's variable gets its value from before the loop again, as CMake's foreach does */
			(void)had;
			setvar(m, var, saved_v);
			free(saved_v);
			strs_free(&a);
			strs_free(&items);
			i = end;
		} else if (!strcmp(n, "while")) {
			int end = block_end(c, i, hi, "while", "endwhile");
			if (end < 0)
				return fail(m, "while() without endwhile()");
			for (long guard = 0;; guard++) {
				m->at = x;
				int v = condition(m, x);
				if (v < 0)
					return ST_FATAL;
				if (!v)
					break;
				if (guard > 10000000)
					return fail(m, "a while() that does not end");
				rc = run(m, c, i + 1, end);
				if (rc == ST_BREAK) {
					rc = ST_OK;
					break;
				}
				if (rc == ST_CONTINUE)
					rc = ST_OK;
				if (rc != ST_OK)
					break;
			}
			i = end;
		} else if (!strcmp(n, "function") || !strcmp(n, "macro")) {
			int macro = n[0] == 'm';
			int end = block_end(c, i, hi, n, macro ? "endmacro" : "endfunction");
			if (end < 0)
				return fail(m, "%s() without its end", n);
			Strs a = {0};
			args_eval(m, x, &a, NULL);
			if (!a.n) {
				strs_free(&a);
				return fail(m, "%s() without a name", n);
			}
			Def *d = xmalloc(sizeof *d);
			memset(d, 0, sizeof *d);
			d->name = xstrdup(a.v[0]);
			for (size_t k = 1; k < a.n; k++)
				strs_push(&d->params, a.v[k]);
			d->c = c;
			d->lo = i + 1;
			d->hi = end;
			d->macro = macro;
			d->next = m->defs;
			m->defs = d;
			strs_free(&a);
			i = end;
		} else if (!strcmp(n, "return"))
			return ST_RETURN;
		else if (!strcmp(n, "break"))
			return ST_BREAK;
		else if (!strcmp(n, "continue"))
			return ST_CONTINUE;
		else if (!strcmp(n, "else") || !strcmp(n, "elseif") || !strcmp(n, "endif") || !strcmp(n, "endforeach") ||
			 !strcmp(n, "endwhile") || !strcmp(n, "endfunction") || !strcmp(n, "endmacro"))
			return fail(m, "%s() without its opening", n);
		else
			rc = call(m, x);
		m->at = saved;
		if (rc != ST_OK)
			return rc;
	}
	return ST_OK;
}

static int run_file(Cmk *m, const char *path)
{
	File *f = parse(m, path);
	if (!f) {
		if (!m->err)
			fail(m, "%s: %s", path, strerror(errno));
		return ST_FATAL;
	}
	const char *of = lookup(m, "CMAKE_CURRENT_LIST_FILE"), *od = lookup(m, "CMAKE_CURRENT_LIST_DIR");
	char *old_f = of ? xstrdup(of) : NULL, *old_d = od ? xstrdup(od) : NULL;
	char *dir = xstrdup(path);
	char *slash = strrchr(dir, '/');
	if (slash)
		*slash = 0;
	setvar(m, "CMAKE_CURRENT_LIST_FILE", path);
	setvar(m, "CMAKE_CURRENT_LIST_DIR", dir);
	const Cmd *saved = m->at;
	int rc = run(m, f->c, 0, f->n);
	m->at = saved;
	setvar(m, "CMAKE_CURRENT_LIST_FILE", old_f);
	setvar(m, "CMAKE_CURRENT_LIST_DIR", old_d);
	free(old_f);
	free(old_d);
	free(dir);
	return rc == ST_FATAL ? ST_FATAL : ST_OK;
}

int cmk_include(Cmk *m, const char *path) { return run_file(m, path) == ST_FATAL ? -1 : 0; }

int cmk_project(Cmk *m, const char *srcdir, const char *bindir)
{
	setvar(m, "CMAKE_CURRENT_SOURCE_DIR", srcdir);
	setvar(m, "CMAKE_CURRENT_BINARY_DIR", bindir);
	mkdir_p(bindir);
	char *path = path_join(srcdir, "CMakeLists.txt");
	int rc = run_file(m, path);
	free(path);
	return rc == ST_FATAL ? -1 : 0;
}

int cmk_subdir(Cmk *m, const char *srcdir, const char *bindir)
{
	Scope *s = xmalloc(sizeof *s);
	memset(s, 0, sizeof *s);
	s->up = m->cur;
	m->cur = s;
	setvar(m, "CMAKE_CURRENT_SOURCE_DIR", srcdir);
	setvar(m, "CMAKE_CURRENT_BINARY_DIR", bindir);
	mkdir_p(bindir);
	char *path = path_join(srcdir, "CMakeLists.txt");
	int rc = run_file(m, path);
	free(path);
	m->cur = s->up;
	map_free(&s->vars);
	free(s);
	return rc == ST_FATAL ? -1 : 0;
}

Cmk *cmk_new(CmkSay say, void *user)
{
	Cmk *m = xmalloc(sizeof *m);
	memset(m, 0, sizeof *m);
	m->say = say;
	m->user = user;
	m->top = m->cur = xmalloc(sizeof *m->top);
	memset(m->top, 0, sizeof *m->top);
	return m;
}

void cmk_free(Cmk *m)
{
	if (!m)
		return;
	map_free(&m->top->vars);
	free(m->top);
	map_free(&m->cache);
	map_free(&m->props);
	for (size_t i = 0; i < m->nopts; i++) {
		CmkOpt *o = &m->opts[i];
		free(o->name), free(o->type), free(o->doc), free(o->def), free(o->file);
		strs_free(&o->strings);
	}
	free(m->opts);
	map_free(&m->guards);
	map_free(&m->srcopts);
	map_free(&m->srcdeps);
	map_free(&m->regex);
	for (size_t i = 0; i < m->nrx; i++) {
		rx_free(m->rx[i]);
	}
	free(m->rx);
	for (File *f = m->files, *n; f; f = n) {
		n = f->next;
		for (int i = 0; i < f->n; i++) {
			for (int j = 0; j < f->c[i].na; j++)
				free(f->c[i].a[j].text);
			free(f->c[i].a);
			free(f->c[i].name);
		}
		free(f->c);
		free(f->path);
		free(f);
	}
	for (Def *d = m->defs, *n; d; d = n) {
		n = d->next;
		free(d->name);
		strs_free(&d->params);
		free(d);
	}
	for (size_t i = 0; i < m->ntg; i++) {
		Target *t = m->tg[i];
		free(t->name), free(t->srcdir), free(t->bindir), free(t->workdir), free(t->comment), free(t->output_name);
		strs_free(&t->srcs), strs_free(&t->copts), strs_free(&t->defs), strs_free(&t->incs);
		strs_free(&t->lopts), strs_free(&t->libs), strs_free(&t->deps), strs_free(&t->cdepends);
		for (size_t k = 0; k < t->ncmds; k++)
			strs_free(&t->cmds[k]);
		free(t->cmds);
		free(t);
	}
	free(m->tg);
	for (size_t i = 0; i < m->nrules; i++) {
		Rule *r = m->rules[i];
		strs_free(&r->outputs), strs_free(&r->depends), strs_free(&r->byproducts);
		for (size_t k = 0; k < r->ncmds; k++)
			strs_free(&r->cmds[k]);
		free(r->cmds), free(r->workdir), free(r->comment), free(r->env);
		free(r);
	}
	free(m->rules);
	free(m->err);
	free(m);
}

/* ---- `cmake -P` and `cmake -E` ---- */

static void say_stdout(void *user, const char *kind, const char *text)
{
	(void)user;
	if (!strcmp(kind, "STATUS"))
		printf("-- %s\n", text);
	else if (!strcmp(kind, "COMMAND"))
		printf("$ %s\n", text);
	else if (!strcmp(kind, "WARNING") || !strcmp(kind, "AUTHOR_WARNING") || !strcmp(kind, "DEPRECATION"))
		fprintf(stderr, "CMake Warning: %s\n", text);
	else
		fprintf(stderr, "%s\n", text);
	fflush(stdout);
}

int cmk_main(int argc, char **argv, const char *self)
{
	if (argc >= 2 && !strcmp(argv[1], "-E")) {
		if (argc < 3)
			return 1;
		const char *op = argv[2];
		if (!strcmp(op, "env")) {
			int i = 3;
			for (; i < argc && strchr(argv[i], '=') && argv[i][0] != '-'; i++) {
				char *kv = xstrdup(argv[i]);
				char *eq = strchr(kv, '=');
				*eq = 0;
				setenv(kv, eq + 1, 1);
				free(kv);
			}
			if (i >= argc)
				return 0;
			return proc_exec(argv + i);
		}
		if (!strcmp(op, "make_directory")) {
			for (int i = 3; i < argc; i++)
				if (mkdir_p(argv[i]))
					return 1;
			return 0;
		}
		if (!strcmp(op, "touch")) {
			for (int i = 3; i < argc; i++) {
				int fd = open(argv[i], O_WRONLY | O_CREAT, 0666);
				if (fd < 0)
					return 1;
				close(fd);
			}
			return 0;
		}
		if (!strcmp(op, "rm") || !strcmp(op, "remove")) {
			for (int i = 3; i < argc; i++)
				if (argv[i][0] != '-')
					unlink(argv[i]);
			return 0;
		}
		if (!strcmp(op, "copy") || !strcmp(op, "copy_if_different")) {
			if (argc != 5)
				return 1;
			size_t n;
			char *t = slurp(argv[3], &n);
			if (!t)
				return 1;
			int rc = write_file(argv[4], t, n, "wb");
			free(t);
			return rc ? 1 : 0;
		}
		if (!strcmp(op, "tar") && argc == 5 && (!strcmp(argv[3], "tf") || !strcmp(argv[3], "xf"))) {
			/* the list of an archive's files, or the files, in the working folder: the system's tar(1) */
			char *tv[] = {"tar", argv[3], argv[4], NULL};
			return proc_exec(tv);
		}
		if (!strcmp(op, "echo")) {
			for (int i = 3; i < argc; i++)
				printf("%s%s", i > 3 ? " " : "", argv[i]);
			printf("\n");
			return 0;
		}
		if (!strcmp(op, "true"))
			return 0;
		if (!strcmp(op, "false"))
			return 1;
		fprintf(stderr, "gui: cmake -E %s is not done here\n", op);
		return 1;
	}
	Cmk *m = cmk_new(say_stdout, NULL);
	const char *script = NULL;
	for (int i = 1; i < argc; i++) {
		if (!strncmp(argv[i], "-D", 2)) {
			const char *kv = argv[i][2] ? argv[i] + 2 : i + 1 < argc ? argv[++i] : "";
			char *k = xstrdup(kv);
			char *eq = strchr(k, '=');
			if (eq) {
				*eq = 0;
				char *colon = strchr(k, ':');
				if (colon)
					*colon = 0;
				cmk_cache(m, k, eq + 1);
			}
			free(k);
		} else if (!strcmp(argv[i], "-P") && i + 1 < argc)
			script = argv[++i];
	}
	if (!script) {
		fprintf(stderr, "gui: as cmake, only -P SCRIPT and -E are done\n");
		cmk_free(m);
		return 1;
	}
	char cwd[PATH_MAX];
	if (!getcwd(cwd, sizeof cwd))
		strcpy(cwd, ".");
	char *abs = path_join(cwd, script);
	cmk_set(m, "CMAKE_COMMAND", self);
	cmk_set(m, "CMAKE_CURRENT_SOURCE_DIR", cwd);
	cmk_set(m, "CMAKE_CURRENT_BINARY_DIR", cwd);
	cmk_set(m, "CMAKE_HOST_UNIX", "1");
	cmk_set(m, "UNIX", "1");
	cmk_set(m, "CMAKE_SCRIPT_MODE_FILE", abs);
	int rc = cmk_include(m, abs);
	if (rc)
		fprintf(stderr, "CMake Error: %s\n", cmk_error(m));
	free(abs);
	cmk_free(m);
	return rc ? 1 : 0;
}
