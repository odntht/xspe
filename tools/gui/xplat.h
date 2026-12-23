/* SPDX-License-Identifier: GPL-3.0-or-later
   xplat.h: what xmb needs of a system, apart from its look and its logic: a screen, the input, the time and the
   file dialogs. One back end is in each build, chosen when it is made (README.md, "The cross-bar GUI"):
   sdlfe.c (SDL 3: Linux, the BSDs, macOS, Windows, Android, iOS), dosfe.c (MS-DOS: the VGA, int 16h and
   int 33h) and nofe.c (no screen: the tools of the command line only, for make check). xargs.c has the parts
   that all of them share: the command line, --shot's picture and the places that a press hits. */
#ifndef GUI_XPLAT_H
#define GUI_XPLAT_H

#include "draw.h"
#include "front.h"

#include <limits.h>

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

/* the keys that xmb's nav takes; each back end gives its keys and buttons as these */
enum { K_LEFT, K_RIGHT, K_UP, K_DOWN, K_OK, K_BACK, K_PGUP, K_PGDN, K_HOME, K_END };

/* an event of the screen:
   XE_QUIT    the window is closed
   XE_SCALE   the display's scale changed (xp_scale again)
   XE_LEAVE   the pointer left the window
   XE_KEY     KEY, a K_ value: a key, a gamepad's button, the mouse's back button
   XE_DOWN    the main button pressed at (X, Y)
   XE_MOVE    the pointer at (X, Y)
   XE_UP      the main button released at (X, Y); TOUCH: by a finger, which leaves no pointer
   XE_WHEEL   the wheel turned by (WX, WY), up and right positive
   XE_PICKED  a file dialog has an answer (xp_pick_take)
   XE_REDRAW  the screen lost its picture (shown again, resized, its GPU's textures reset): draw all of it */
enum { XE_NONE, XE_QUIT, XE_SCALE, XE_LEAVE, XE_KEY, XE_DOWN, XE_MOVE, XE_UP, XE_WHEEL, XE_PICKED, XE_REDRAW };

typedef struct {
	int type, key, x, y, touch;
	double wx, wy;
} XpEv;

/* a back end's screen (sdlfe.c, dosfe.c, nofe.c) */
typedef struct XpView XpView;

typedef struct {
	int id;
	Rect r;
} XpHot;

enum { XP_MAXCLICK = 16 };

typedef struct {
	int x, y;
	const char *key;
} XpStep;

typedef struct {
	const char *src, *shot, *games, *font, *logp, *screen, *dialog, *machine, *mode, *conf, *dump;
	int save; /* --save: a --shot writes the settings too */
	int w, h, wait_ms, more, game, nclick, click_xy[2 * XP_MAXCLICK];
	int nstep;
	XpStep step[XP_MAXCLICK * 4]; /* --click and --key, in turn */
	double scale;
	char srcbuf[PATH_MAX], self[PATH_MAX];
} XpArgs;

/* ---- xargs.c ---- */

static inline int xp_inside(Rect r, int x, int y) { return x >= r.x && y >= r.y && x < r.x + r.w && y < r.y + r.h; }
/* the id of the last of HOT[FROM..N) that holds (X, Y), or 0 */
int xp_hot_at(const XpHot *hot, int from, int n, int x, int y);
/* if no console is chosen yet, pick the first finished one */
void xp_choose_default(Fe *f);
/* the picture of --shot into PATH (a PPM) -> 0, or 1 with the reason on stderr */
int xp_shot_write(const Canvas *c, const char *path, const char *prog);
/* PROG's command line: the window's options into O -> -1, or the exit status when it was a tool's (cli.c: the
   build, the options, cmake -P/-E, --machine-options), --help's, or wrong. SCREENS: the names of --screen,
   DIALOGS: those of --dialog, for --help */
int xp_args(int argc, char **argv, const char *prog, const char *screens, const char *dialogs, XpArgs *o);

/* ---- each back end ---- */

/* the back end's name and its screen, for --help and the About lines */
extern const char xp_name[];
/* seconds from a fixed time */
double xp_now(void);
/* the screen, as O asks (its size, --shot, --font) -> NULL with the reason on stderr. *SCALE_OUT: the display's
   scale */
XpView *xp_open(const XpArgs *o, const char *prog, double *scale_out);
void xp_close(XpView *v);
/* the picture that xmb draws into, kept from one picture to the next; xp_begin sizes it to the screen (1 when its
   size or its memory changed: draw all of it) */
Canvas *xp_canvas(XpView *v);
int xp_begin(XpView *v);
/* show the picture; R: the part that changed since the last one (all of it after xp_begin's 1 or XE_REDRAW) */
void xp_present(XpView *v, Rect r);
/* xspe's mark (Wimsy, dist/mascot.svg, as the build drew it into a PNG): its dots (0xAARRGGBB, not premultiplied)
   and size, or NULL where the build has none */
const uint32_t *xp_mark(XpView *v, int *w, int *h);
/* FN(ARG) on a thread of its own where the back end has threads, else at once -> its handle (NULL: FN ran at
   once); xp_job_done: 1 once FN has returned (the handle is gone then), 0 while it runs */
typedef struct XpJob XpJob;
XpJob *xp_job(void (*fn)(void *), void *arg);
int xp_job_done(XpJob *j);
/* the canvas at RS (1/2 to 1) of the screen's dots in each direction, which the GPU scales up to the screen with a
   linear filter, from the next xp_begin (which says 1) -> the RS in effect: 1 where the back end cannot */
double xp_render_scale(XpView *v, double rs);
/* the part of the screen that is not under a notch or a bar, in the canvas's dots */
Rect xp_safe_area(XpView *v);
/* the display's scale, or OVERRIDE when it is above 0 */
double xp_scale(XpView *v, double override_scale);
/* the next event into *E -> 1, or 0 when there is none (xp_poll) or after MS milliseconds (xp_wait) */
int xp_poll(XpView *v, XpEv *e);
int xp_wait(XpView *v, XpEv *e, int ms);
/* wait MS milliseconds */
void xp_delay(int ms);
/* the colours that xmb draws with most (N of COL), which a screen of few colours (dosfe.c) keeps exact; the
   others are near. Called once, after xp_open */
void xp_colours(XpView *v, const uint32_t *col, int n);
/* a press of the main button at (X, Y), as --click makes it: the events come from xp_poll */
void xp_click(XpView *v, int x, int y);
/* a file dialog for a file or a FOLDER: its answer comes later as XE_PICKED, then xp_pick_take gives it to
   fe_picked -> FE_PICK_* */
void xp_pick(Fe *f, XpView *v, int folder);
int xp_pick_take(Fe *f);
/* 1 when the system has a native file/folder dialog that returns POSIX paths (0 on Android, iOS, MS-DOS, nofe) */
int xp_has_native_pick(void);
/* the built-in folder/file browser's starting folder into OUT (size SIZE) */
void xp_browse_home(char *out, size_t size);
/* quick-jump folders for the built-in browser (e.g. Android shared storage / app folder) -> count */
int xp_browse_places(char paths[][PATH_MAX], const char **labels, int max);
/* 1 when the OS restricts reading PATH and needs shared-storage permission (Android), 0 otherwise */
int xp_storage_perm_needed(const char *path);
/* open the OS settings or runtime permission prompt for shared storage on demand -> 1 if opened, 0 otherwise */
int xp_storage_perm_open(void);

#endif
