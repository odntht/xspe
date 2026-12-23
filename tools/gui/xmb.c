/* SPDX-License-Identifier: GPL-3.0-or-later
   Parts of this file (the layout values, the item positions, the easings and their times, the Electric Blue
   theme's colours, the simple ribbon, the text shadow, the dark layer) are ported from RetroArch v1.22.2
   ([RETROARCH] in docs/refs.md): menu/drivers/xmb.c, gfx/gfx_animation.c, gfx/gfx_display.c, gfx/drivers/gl2.c
   and the simple ribbon's shaders in gfx/drivers/gl_shaders/, GPL-3.0-or-later, with these copyright lines:
     Copyright (C) 2010-2014 - Hans-Kristian Arntzen
     Copyright (C) 2011-2018 - Daniel De Matteis
     Copyright (C) 2012-2015 - Michael Lelli
     Copyright (C) 2014-2018 - Jean-Andre Santoni
     Copyright (C) 2016-2019 - Brad Parker
     Copyright (C) 2018 - Alfredo Monclus
   No icon, picture or font of RetroArch or of its assets is in it: the icons are drawn here in code.

   xmb.c: the cross-bar front end (README.md, "The cross-bar GUI"): the categories on one horizontal line, the
   items of the chosen category in a column under it, the items before it above the line. A choice opens a
   submenu in the same borderless floating XMB style directly over the wave while the parent column glides left.
   The shell is front.c's. The screen, the input and the time are a back end's (xplat.h: sdlfe.c, dosfe.c or
   nofe.c), chosen when xmb is built. */
#include "port.h"
#include "front.h"
#include "proc.h"
#include "cmk.h"
#include "mach.h"
#include "draw.h"
#include "metro.h"
#include "ftext.h"
#include "icons.h"
#include "mopts.h"
#include "xplat.h"
#include "wave.h"
#include "ui/xmbhost.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

/* the smaller and the larger of two values: C99's fmin and fmax, which DJGPP's libm does not have */
static double xmin(double x, double y) { return x < y ? x : y; }
static double xmax(double x, double y) { return x > y ? x : y; }


/* the flat look (README.md, "On MS-DOS"), for a screen of 256 colours and a slow CPU: 1 in the MS-DOS build
   (-DXMB_FLAT=1) and in make xmbflat. It is a constant of the build, so the other builds pay nothing. It removes
   the effects that a VGA cannot show well: the gradients and the wave of the background, the motions (the bar,
   the column, the lists, the dialogs and the start come at once), the fades of the descriptions and of the short
   messages, the shadow under the words and the halo of a chosen option. */
#ifndef XMB_FLAT
#define XMB_FLAT 0
#endif
enum { FLAT = XMB_FLAT };

/* ---- the state ---- */

/* the kinds of category on the bar: the games, a group of machines (cmake/kinds.cmake), the build, the log and the
   settings. The bar has one category of each kind but C_CONSOLES, which has one for each group. */
enum { C_GAMES, C_CONSOLES, C_MAKE, C_MESSAGES, C_SETTINGS };
enum { MAXCAT = 24 };

typedef struct {
	int kind, group; /* group: the machines' group (Fe.groups), -1 all the machines */
	int glyph;
	char name[48];
	char id[16]; /* its name in ui.order and ui.hide: games, making, messages, settings, a group's first kind */
	int hidden;
} Cat;

/* what an item or a row does */
enum {
	A_NONE, A_PICK_GAMES, A_GAME, A_STOP_GAME, A_CONSOLE, A_ALLCONS, A_TO_CONSOLES, A_LOG, A_BUILD_STOP,
	A_BUILD_AGAIN, A_LOG_CLEAR, A_JOBS, A_VK, A_CC, A_SYNC, A_QUIT, A_FOLDERS, A_LOOK, A_MINE, A_BRANCH, A_RSCALE,
	A_PICKER,
	/* the rows of a panel */
	P_MODE, P_MAKE, P_PROGRESS, P_TOGAMES, P_GPU, P_FLAG, P_PATH, P_PATH_DIR, P_CLEAR, P_PLAY, P_GDIR, P_GDIR_ADD, P_THEME, P_BG, P_CAT,
	P_DISK, P_DISK_ADD, P_BOOT, P_MEM, P_DEV, P_MINE_SAVE, P_MINE_DEL, P_BRANCH, P_BRANCHES_AGAIN,
	P_BR_USE, P_BR_UP, P_BR_DIR, P_BR_FILE, P_BR_PLACE, P_BR_PERM
};
/* the panels */
enum { PN_NONE, PN_CONSOLE, PN_PLAY, PN_LOG, PN_FOLDERS, PN_LOOK, PN_BRANCH, PN_BROWSE };
/* what is being changed (App.ed) */
enum { ED_NONE, ED_ITEM, ED_ROW };
enum { DL_NONE, DL_QUIT, DL_MSG, DL_NEED, DL_SYNC, DL_GDIR, DL_DISK };
/* the buttons of DL_DISK */
enum { DB_CHOOSE, DB_COMMIT, DB_RW, DB_REMOVE, DB_CANCEL };
/* the glyphs of the items that are not a game or a console */
enum { G_GAMES, G_CONSOLES, G_MAKE, G_MESSAGES, G_SETTINGS, G_FOLDER, G_STOP, G_AGAIN, G_PAGE, G_TRASH, G_JOBS,
       G_LIMITS, G_QUIT, G_MORE, G_DISC, G_BOX, G_CART, G_WINDOW, G_MODE_HLE, G_MODE_MLE, G_MODE_LLE, G_BUILD,
       G_CHIP, G_CLOCK, G_CHECK, G_WRENCH, G_INFO, G_FILE, G_BACK, G_HANDHELD, G_ARCADE, G_COMPUTER, G_PHONE };
/* an icon: a glyph, a game's kind, or a console's name */
enum { IK_GLYPH, IK_GAME, IK_CONSOLE };
/* the rows of a panel */
enum { R_INFO, R_ITEM };

/* what can be pressed: a kind and an index */
enum { H_CAT = 1, H_ITEM, H_ROW, H_DBTN, H_BACK, H_SHADE, H_LOG_CLEAR };
#define HID(k, i) ((k) << 16 | ((i) & 0xffff))

enum { MAXHOT = 512, MAXITEM = 4200, MAXROW = 512 };

/* subtle translucent status tints, harmonious with Electric Blue */
enum {
	X_GLASS = 0x040d20,  /* translucent frosted-dark drawer/band tint */
	X_INK = 0x01247a,    /* dark blue ink on white console badges */
	X_ICE = 0xb8dcff,    /* cool ice-blue secondary / section headings */
	X_MINT = 0x8ef0b0,   /* ready / success */
	X_AMBER = 0xf8d878,  /* needed / warning / active build */
	X_CORAL = 0xff8a8a,  /* stop / error */
	X_SKY = 0x8ad4ff     /* command / highlight tint */
};

typedef struct {
	int act, arg, icon, glyph, kind;
	int badge; /* 0 none, 1 ready, 2 refused, 3 building */
	const char *ext;
	char title[200], val[64], sub[240];
	uint32_t val_col;
} Item;

typedef struct {
	int kind, act, arg, on, en, tag; /* tag: 1 Needed, 2 Usual/Suggested */
	int icon, glyph;                 /* IK_GLYPH (with glyph) or IK_CONSOLE (with ext) */
	const char *ext;
	char label[300], value[240], sub[260];
} Row;

typedef struct {
	char name[256];
	int is_dir;
	long long size;
} BrEntry;

/* a tween ([RETROARCH] gfx_animation_push): from FROM at T0 to TO */
typedef struct {
	double from, to, t0, last;
	int on;
} Tw;

typedef struct {
	XpView *v;
	Canvas *cv; /* v's picture */
	Fe f;
	double scale, scale_override, t, last; /* t: clock of animations (1/60 s each in --shot) */
	int quit, shot, narrow;

	/* ribbon scratch buffers (allocated on resize, freed on exit); the rows that the wave covers now, RB_YMIN to
	   RB_YMAX + 1, and RB_READY: rb_diff holds its bands for the next background */
	short *rb_diff, *rb_acc;
	uint16_t *rb_f; /* a row's brightness factors (background, wave_row_f) */
	int *rb_c0;            /* each column's cell of the strip (ribbon) */
	int *rb_s0, *rb_s1;    /* a band's span in each column (ribbon) */
	float *rb_k, *rb_prev; /* each column's place in its cell, and the last band's height there */
	int rb_w, rb_h, rb_ymin, rb_ymax, rb_ready;
	int redraw; /* the screen lost its picture (XE_REDRAW) */

	/* the render scale (xp_render_scale): RSEL the setting (ui.rscale: RS_AUTO or a share of the screen's dots),
	   RS the one in effect, RS_AUTO the start's measure (0 until the boot's pictures gave it), from RS_N pictures
	   of RS_SUM seconds; BASE_SCALE the display's scale (scale is it times RS) */
	int rsel, rs_n;
	double rs, rs_auto, rs_sum, base_scale;
	/* the start (README.md, "The start"): BOOT the background's fade from black, 0 to 1; the consoles read by
	   TREE_JOB into TREE while the window starts (TREE_WAIT until they land); CAT_WANT the category of the last
	   time (ui.cat) when its group comes with the consoles, taken unless a key or a press came first (TOUCHED) */
	double boot;
	Tw tw_boot;
	int booting; /* the window started with the boot (not --shot nor --bench): xspe's mark is in it */
	FeTree tree;
	XpJob *tree_job;
	int tree_wait, touched;
	char cat_want[16];

	Cat cats[MAXCAT]; /* the bar, from the left */
	int ncat;
	Cat allcats[MAXCAT]; /* the categories in the user's order, the hidden ones too (Settings, Look) */
	int nall;
	/* the look (Settings, Look): the colours (themes), the background (BG_*); ui.order and ui.hide while a
	   category is moved or hidden in Look, before ENTER keeps them */
	int theme, bg;
	char ord_draft[512], hide_draft[512];
	int cat, isel[MAXCAT], all; /* cat: the place on the bar of the category chosen */
	double catpos, itempos[MAXCAT], intro;
	Tw tw_cat, tw_item[MAXCAT], tw_row, tw_panel, tw_dlg, tw_intro;
	Item *items;
	int nitems;

	int panel, panel_for, psel, psel_act, psel_arg, nrows;
	double panelv, ppos;
	double focus_t, hover_t; /* when the focused / hovered submenu item changed, for delayed descriptions */
	int last_hover_id;
	char ptitle[200], pstatus[64], psub[320];
	uint32_t pstatus_col;
	Row rows[MAXROW];
	int logback;

	int dlg, dsel, ndbtn, dlg_arg; /* dlg_arg: the folder of DL_GDIR, the disk of DL_DISK (DISK_ARG) */
	int dbtn[6];                   /* DL_DISK: the DB_ of each button */
	int mine;                      /* the user's own machine of the panel (mine.N), when f.owner is set */
	int mem_opt, mem_mib;          /* the panel's Memory row: its option (-1 none), the size that it shows */
	double dlgv;

	XpHot hot[MAXHOT];
	int nhot;
	int hover_id, down, dragging, downx, downy, mx, my;
	double dragx, dragy;

	char toast[256];
	double toast_t;

	/* a setting that is being changed: ED_ITEM an item of the column, ED_ROW a row of the open list (its act and
	   arg), and the value that ENTER keeps and ESC drops. Nothing changes before ENTER. */
	int ed, ed_act, ed_arg, ed_val;

	/* file/folder picker setting (ui.picker: PK_AUTO, PK_BUILTIN, PK_NATIVE) and the built-in browser (PN_BROWSE) */
	int picker, br_folder, br_prev_panel, br_prev_for, br_perm, br_ngames, br_nfiles;
	char br_dir[PATH_MAX], br_err[256];
	BrEntry *br_ent;
	int br_nent;
	char br_places[4][PATH_MAX];
	const char *br_place_lbl[4];
	int br_nplace;

	int nstep;
	const XpStep *steps; /* --click and --key, in turn */
	const char *dump;    /* --dump FILE */
} App;

static int S(const App *a, double v) { return (int)(v * a->scale + 0.5); }
static double clampd(double v, double lo, double hi) { return v < lo ? lo : v > hi ? hi : v; }

static void hot(App *a, int id, Rect r)
{
	if (a->nhot < MAXHOT)
		a->hot[a->nhot++] = (XpHot){id, r};
}

/* ---- the drawing: discs, rings, glass panels, and the background ---- */

/* a disc of radius R at (CX, CY), its edge smoothed */
static void disc(Canvas *c, double cx, double cy, double r, uint32_t col, int a)
{
	if (a <= 0 || r <= 0)
		return;
	int x0 = (int)floor(cx - r - 1), x1 = (int)ceil(cx + r + 1);
	int y0 = (int)floor(cy - r - 1), y1 = (int)ceil(cy + r + 1);
	if (x0 < c->clip.x)
		x0 = c->clip.x;
	if (y0 < c->clip.y)
		y0 = c->clip.y;
	if (x1 >= c->clip.x + c->clip.w)
		x1 = c->clip.x + c->clip.w - 1;
	if (y1 >= c->clip.y + c->clip.h)
		y1 = c->clip.y + c->clip.h - 1;
	for (int y = y0; y <= y1; y++)
		for (int x = x0; x <= x1; x++) {
			double dx = x + 0.5 - cx, dy = y + 0.5 - cy, k = r + 0.5 - sqrt(dx * dx + dy * dy);
			if (k > 0)
				mt_dot(c, x, y, col, k >= 1 ? a : (int)(a * k));
		}
}

/* a ring of radius R (its outer edge) and thickness T */
static void ring(Canvas *c, double cx, double cy, double r, double t, uint32_t col, int a)
{
	if (a <= 0 || r <= 0)
		return;
	int x0 = (int)floor(cx - r - 1), x1 = (int)ceil(cx + r + 1);
	int y0 = (int)floor(cy - r - 1), y1 = (int)ceil(cy + r + 1);
	if (x0 < c->clip.x)
		x0 = c->clip.x;
	if (y0 < c->clip.y)
		y0 = c->clip.y;
	if (x1 >= c->clip.x + c->clip.w)
		x1 = c->clip.x + c->clip.w - 1;
	if (y1 >= c->clip.y + c->clip.h)
		y1 = c->clip.y + c->clip.h - 1;
	for (int y = y0; y <= y1; y++)
		for (int x = x0; x <= x1; x++) {
			double dx = x + 0.5 - cx, dy = y + 0.5 - cy, d = sqrt(dx * dx + dy * dy);
			double k = xmin(r + 0.5 - d, d - (r - t) + 0.5);
			if (k > 0)
				mt_dot(c, x, y, col, k >= 1 ? a : (int)(a * k));
		}
}

/* a rectangle with round corners of radius RAD */
static void rrect(Canvas *c, Rect r, int rad, uint32_t col, int a)
{
	if (a <= 0 || r.w <= 0 || r.h <= 0)
		return;
	if (rad < 0)
		rad = 0;
	if (rad * 2 > r.h)
		rad = r.h / 2;
	if (rad * 2 > r.w)
		rad = r.w / 2;
	mt_fill(c, (Rect){r.x + rad, r.y, r.w - 2 * rad, r.h}, col, a);
	mt_fill(c, (Rect){r.x, r.y + rad, rad, r.h - 2 * rad}, col, a);
	mt_fill(c, (Rect){r.x + r.w - rad, r.y + rad, rad, r.h - 2 * rad}, col, a);
	for (int y = 0; y < rad; y++)
		for (int x = 0; x < rad; x++) {
			double dx = rad - x - 0.5, dy = rad - y - 0.5, k = rad + 0.5 - sqrt(dx * dx + dy * dy);
			if (k <= 0)
				continue;
			int al = k >= 1 ? a : (int)(a * k);
			mt_dot(c, r.x + x, r.y + y, col, al);
			mt_dot(c, r.x + r.w - 1 - x, r.y + y, col, al);
			mt_dot(c, r.x + x, r.y + r.h - 1 - y, col, al);
			mt_dot(c, r.x + r.w - 1 - x, r.y + r.h - 1 - y, col, al);
		}
}

/* a triangle, filled: its points in XY */
static void tri(Canvas *c, const double *p, uint32_t col, int a)
{
	if (a <= 0)
		return;
	double y0 = xmin(p[1], xmin(p[3], p[5])), y1 = xmax(p[1], xmax(p[3], p[5]));
	int iy0 = (int)floor(y0), iy1 = (int)ceil(y1);
	if (iy0 < c->clip.y)
		iy0 = c->clip.y;
	if (iy1 >= c->clip.y + c->clip.h)
		iy1 = c->clip.y + c->clip.h - 1;
	for (int y = iy0; y <= iy1; y++) {
		double yc = y + 0.5, lo = 1e9, hi = -1e9;
		for (int e = 0; e < 3; e++) {
			const double *u = p + 2 * e, *v = p + 2 * ((e + 1) % 3);
			if ((u[1] <= yc && v[1] > yc) || (v[1] <= yc && u[1] > yc)) {
				double x = u[0] + (yc - u[1]) * (v[0] - u[0]) / (v[1] - u[1]);
				lo = xmin(lo, x), hi = xmax(hi, x);
			}
		}
		if (lo > hi)
			continue;
		int ix0 = (int)floor(lo), ix1 = (int)ceil(hi);
		if (ix0 < c->clip.x)
			ix0 = c->clip.x;
		if (ix1 > c->clip.x + c->clip.w)
			ix1 = c->clip.x + c->clip.w;
		for (int x = ix0; x < ix1; x++) {
			double cov = xmin(1, xmin(x + 1 - lo, hi - x));
			if (cov > 0)
				mt_dot(c, x, y, col, (int)(a * cov));
		}
	}
}

/* the colours of the background: a colour at each corner (lower left, lower right, upper left, upper right).
   Electric Blue is RetroArch's default ([RETROARCH] menu/drivers/xmb.c, gradient_electric_blue); the others are
   xspe's own. The user chooses one in Settings, Look (ui.theme). */
typedef struct {
	const char *name;
	int corner[4][3];
} Theme;

static const Theme themes[] = {
	{"Electric Blue", {{1, 2, 67}, {1, 73, 183}, {1, 93, 194}, {3, 162, 254}}},
	{"Midnight", {{4, 4, 20}, {22, 18, 64}, {30, 24, 82}, {72, 52, 142}}},
	{"Forest", {{2, 28, 12}, {12, 92, 52}, {14, 100, 60}, {62, 168, 110}}},
	{"Sunset", {{40, 6, 30}, {168, 52, 42}, {118, 30, 72}, {248, 140, 62}}},
	{"Graphite", {{14, 14, 16}, {60, 62, 66}, {56, 58, 62}, {120, 124, 130}}},
};
enum { NTHEME = sizeof themes / sizeof themes[0] };

/* theme T's one colour: the mean of its corners */
static uint32_t theme_flat(int t)
{
	const int(*q)[3] = themes[t].corner;
	uint32_t m = 0;
	for (int ch = 0; ch < 3; ch++)
		m |= (uint32_t)((q[0][ch] + q[1][ch] + q[2][ch] + q[3][ch]) / 4) << (16 - 8 * ch);
	return m;
}

/* the background: the gradient with the ribbon over it, the gradient alone, or one colour (the corners' mean) */
enum { BG_WAVE, BG_GRADIENT, BG_FLAT, NBG };
static const char *const bg_name[NBG] = {"Gradient and wave", "Gradient", "One colour"};
static const char *const bg_key[NBG] = {"wave", "gradient", "flat"};

/* the render scale's settings (ui.rscale): Auto, the measure of the boot's pictures, or a share of the screen's
   dots in each direction, which the GPU scales up (xp_render_scale) */
enum { RS_AUTO, NRSEL = 4 };
static const char *const rs_name[NRSEL] = {"Auto", "100%", "75%", "50%"};
static const char *const rs_key[NRSEL] = {"auto", "100", "75", "50"};
static const double rs_val[NRSEL] = {0, 1, 0.75, 0.5};
/* the file/folder picker's settings (ui.picker): Auto (native dialog when supported, else built-in browser),
   Built-in (always the in-app XMB browser), or Native (always the system dialog) */
enum { PK_AUTO, PK_BUILTIN, PK_NATIVE, NPICKER };
static const char *const picker_name[NPICKER] = {"Auto", "Built-in", "Native"};
static const char *const picker_key[NPICKER] = {"auto", "builtin", "native"};
/* a picture's time that fits a 60 Hz screen's frame */
#define FRAME_BUDGET (1 / 60.0)
/* the boot's pictures that the measure takes, after the first (which renders the glyphs and makes the texture) */
#define RS_TIMED 4

/* the render scale for a whole picture of the screen's size that takes T seconds: the area that fits the frame
   budget (the time goes as the area, the square of the scale), snapped down to 1, 3/4, 2/3 or 1/2 */
static double rs_fit(double t)
{
	static const double steps[] = {1, 0.75, 2 / 3.0, 0.5};
	double s = t > 0 ? sqrt(FRAME_BUDGET / t) : 1;
	for (int i = 0; i < 4; i++)
		if (steps[i] <= s + 1e-9)
			return steps[i];
	return 0.5;
}

/* the render scale of the setting (Auto: the measure, 1 until it is there) to the screen, from the next picture;
   the sizes of the layout follow it (scale) */
static void apply_rs(App *a)
{
	double want = a->rsel == RS_AUTO ? (a->rs_auto > 0 ? a->rs_auto : 1) : rs_val[a->rsel];
	a->rs = xp_render_scale(a->v, want);
	a->scale = a->base_scale * a->rs;
}

/* the setting's words: Auto with what the measure chose */
static const char *rs_words(const App *a, int sel, char *buf, size_t size)
{
	if (sel != RS_AUTO)
		return rs_name[sel];
	if (a->rs_auto > 0)
		snprintf(buf, size, "Auto (%d%%)", (int)(a->rs_auto * 100 + 0.5));
	else
		snprintf(buf, size, "Auto");
	return buf;
}

/* ---- the simple ribbon ([RETROARCH] legacy_pipeline_xmb_ribbon_simple) ----

   Exact same 64 x 64 strip and height function as RetroArch. Since y is always 0 in noise3(x + time/2, 0, 3z),
   fy == 0 and the four y+1 hash terms drop out identically; caching the four hashes per integer (px, pz) cell
   cuts sin() calls from 32,768 to ~350 per frame with bit-identical heights. */

enum { RB_ROWS = 64, RB_COLS = 64 };
/* the ribbon has as many bands as wave.c's table has rows */
typedef char rb_rows_are_wave_rows[(int)RB_ROWS == (int)WAVE_ROWS ? 1 : -1];

static double fract(double v) { return v - floor(v); }
/* floorf and ceilf of V as an int, exactly, for |V| < 2^31: no call into libm where the CPU's baseline has no
   rounding instruction (x86-64 before SSE4.1) */
static int ifloorf(float v)
{
	int t = (int)v;
	return t - (v < (float)t);
}
static int iceilf(float v)
{
	int t = (int)v;
	return t + (v > (float)t);
}
static double iqhash(double n) { return fract(sin(n) * 43758.5453); }

/* the colours and the background on the screen: the user's, or the value being changed in Look (a preview) */
static int look_theme(const App *a);
static int look_bg(const App *a);

/* the ribbon's bands into DIFF: each column of pixels gets the span of rows that each band covers (README.md,
   "The legacy look"); the rows that any band covers are YMIN to YMAX. Band by band, each across the columns: a
   band's spans of next columns are in the same rows, so DIFF is written along its rows (column by column, each
   column's 126 writes were 126 rows apart, more pages than a phone's TLB holds). Each span is the same */
static void ribbon(App *a, int w, int h, short *diff, int *ymin_out, int *ymax_out)
{
	int ymin = h, ymax = -1;
	static float vy[RB_ROWS][RB_COLS];
	double time = a->t * 0.6; /* 0.01 a picture at 60 pictures a second */
	double half_t = time * 0.5;
	double xk[RB_COLS], pxk[RB_COLS], fxk[RB_COLS];
	for (int k = 0; k < RB_COLS; k++) {
		double x = (double)k / (RB_COLS - 1) * 2 - 1;
		xk[k] = x;
		double nx = x + half_t;
		double px = floor(nx), fx = nx - px;
		pxk[k] = px;
		fxk[k] = fx * fx * (3 - 2 * fx);
	}
	for (int r = 0; r < RB_ROWS; r++) {
		double z = (double)r / (RB_ROWS - 1) * 2 - 1;
		double nz = z * 3, pz = floor(nz), fz = nz - pz;
		fz = fz * fz * (3 - 2 * fz);
		double base_z = 113 * pz, phase_z = z / 3 + time;
		double last_px = 1e30, h00 = 0, h10 = 0, h01 = 0, h11 = 0;
		for (int k = 0; k < RB_COLS; k++) {
			double px = pxk[k];
			if (px != last_px) {
				double n = px + base_z;
				h00 = iqhash(n);
				h10 = iqhash(n + 1);
				h01 = iqhash(n + 113);
				h11 = iqhash(n + 114);
				last_px = px;
			}
			double fx = fxk[k];
			double a0 = h00 + (h10 - h00) * fx;
			double a1 = h01 + (h11 - h01) * fx;
			double noise = a0 + (a1 - a0) * fz;
			double ry = -cos((xk[k] + phase_z) * 2) * 0.1 - noise * 0.25;
			vy[r][k] = (float)((1 - ry) * 0.5 * h);
		}
	}
	/* each column's cell of the strip and its place in it; the columns of a cell are a run, RUN[i] to RUN[i + 1] */
	int *cx = a->rb_c0, *s0 = a->rb_s0, *s1 = a->rb_s1, run[RB_COLS + 1], nrun = 0;
	float *kx = a->rb_k, *yp = a->rb_prev;
	for (int x = 0; x < w; x++) {
		double fc = (x + 0.5) / w * (RB_COLS - 1);
		int c0 = (int)fc;
		if (c0 > RB_COLS - 2)
			c0 = RB_COLS - 2;
		cx[x] = c0, kx[x] = (float)(fc - c0);
		if (!x || cx[x - 1] != c0)
			run[nrun++] = x;
		yp[x] = vy[0][c0] + (vy[0][c0 + 1] - vy[0][c0]) * kx[x];
	}
	run[nrun] = w;
	for (int r = 1; r < RB_ROWS; r++) {
		/* the span of each column, a cell's run at a time: its two heights are the run's own, so the loop has no
		   gather and is vector code (the same a + (b - a) * k as one height at a time) */
		for (int i = 0; i < nrun; i++) {
			int c0 = cx[run[i]];
			float h0 = vy[r][c0], dh = vy[r][c0 + 1] - vy[r][c0];
			for (int x = run[i]; x < run[i + 1]; x++) {
				float y = h0 + dh * kx[x], prev = yp[x];
				float lo = y < prev ? y : prev, hi = y < prev ? prev : y;
				int y0 = iceilf(lo - 0.5f), y1 = ifloorf(hi - 0.5f);
				s0[x] = y0 < 0 ? 0 : y0, s1[x] = y1 >= h ? h - 1 : y1;
				yp[x] = y;
			}
		}
		/* no branch on whether a column has the band (a thin band has it in some columns only: a branch that a
		   phone's in-order core guesses wrong): a column without it adds 0, in rows within the table. The columns
		   8 apart, then the next 8 apart: two columns in a row are in one 8-byte word, and a load of a word that
		   a store still holds waits for it on an in-order core (Cortex-A53). The sums are the same in any order */
		for (int o = 0; o < 8; o++)
			for (int x = o; x < w; x += 8) {
				int on = s0[x] <= s1[x], y0 = s0[x] > h ? h : s0[x], y1 = s1[x] + 1 < 0 ? 0 : s1[x] + 1;
				ymin = on && y0 < ymin ? y0 : ymin, ymax = on && y1 - 1 > ymax ? y1 - 1 : ymax;
				diff[(size_t)y0 * w + x] += (short)on;
				diff[(size_t)y1 * w + x] -= (short)on;
			}
	}
	*ymin_out = ymin, *ymax_out = ymax;
}

static void rb_size(App *a)
{
	int w = a->cv->w, h = a->cv->h;
	if (w != a->rb_w || h != a->rb_h) {
		free(a->rb_diff);
		free(a->rb_acc);
		free(a->rb_f);
		free(a->rb_c0);
		free(a->rb_k);
		free(a->rb_prev);
		free(a->rb_s0);
		free(a->rb_s1);
		a->rb_s0 = calloc((size_t)w, sizeof *a->rb_s0);
		a->rb_s1 = calloc((size_t)w, sizeof *a->rb_s1);
		a->rb_c0 = calloc((size_t)w, sizeof *a->rb_c0);
		a->rb_k = calloc((size_t)w, sizeof *a->rb_k);
		a->rb_prev = calloc((size_t)w, sizeof *a->rb_prev);
		a->rb_diff = calloc((size_t)w * (size_t)(h + 2), sizeof *a->rb_diff);
		a->rb_acc = calloc((size_t)w, sizeof *a->rb_acc);
		a->rb_f = calloc((size_t)w, sizeof *a->rb_f);
		a->rb_w = w, a->rb_h = h;
		a->rb_ready = 0;
	}
}

/* the wave's bands at the time now into rb_diff, and the rows that they cover (rb_ymin, rb_ymax); nothing when the
   background has no wave */
static void wave_prepare(App *a)
{
	rb_size(a);
	a->rb_ymin = a->cv->h, a->rb_ymax = -1, a->rb_ready = 0;
	if (FLAT || look_bg(a) != BG_WAVE)
		return;
	ribbon(a, a->cv->w, a->cv->h, a->rb_diff, &a->rb_ymin, &a->rb_ymax);
	a->rb_ready = 1;
}

/* the rows that the wave changes (background draws RB_YMIN to RB_YMAX + 1 with it), 0 high when none */
static Rect wave_rows(const App *a)
{
	int h = a->cv->h, y1 = a->rb_ymax + 2 > h ? h : a->rb_ymax + 2;
	return a->rb_ymax < a->rb_ymin ? (Rect){0, 0, 0, 0} : (Rect){0, a->rb_ymin, a->cv->w, y1 - a->rb_ymin};
}

/* rb_diff all 0 again, as ribbon wants it: the band rows not drawn (none when the picture's rows held them), the
   row past the last, and the sums */
static void wave_done(App *a, int ylo, int yhi)
{
	int w = a->cv->w, h = a->cv->h;
	if (!a->rb_ready)
		return;
	for (int y = a->rb_ymin; y <= a->rb_ymax + 1 && y <= h; y++)
		if (y < ylo || y >= yhi)
			memset(a->rb_diff + (size_t)y * w, 0, (size_t)w * sizeof *a->rb_diff);
	memset(a->rb_diff + (size_t)h * w, 0, (size_t)w * sizeof *a->rb_diff);
	memset(a->rb_acc, 0, (size_t)w * sizeof *a->rb_acc);
	a->rb_ready = 0;
}

/* the background of the canvas's lim (its rows; all of them when it has none): the gradient, with the wave of
   wave_prepare over it */
static void background(App *a)
{
	Canvas *c = a->cv;
	int w = c->w, h = c->h;
	int part = c->lim.w > 0 && c->lim.h > 0, ylo = part ? c->lim.y : 0, yhi = part ? c->lim.y + c->lim.h : h;
	rb_size(a);
	short *diff = a->rb_diff, *acc = a->rb_acc;
	const int(*q)[3] = themes[look_theme(a)].corner;
	int bg = FLAT ? BG_FLAT : look_bg(a), ymin = h, ymax = -1;
	/* the boot's fade from black: the corners' colours times FADE (1 after it: the same dots as before) */
	double fade = a->boot < 1 ? a->boot : 1;
	if (bg == BG_FLAT) {
		uint32_t m = theme_flat(look_theme(a));
		if (fade < 1)
			m = (uint32_t)((m >> 16 & 255) * fade) << 16 | (uint32_t)((m >> 8 & 255) * fade) << 8 |
			    (uint32_t)((m & 255) * fade);
		for (size_t i = (size_t)ylo * (size_t)w; i < (size_t)yhi * (size_t)w; i++)
			c->px[i] = m;
		return;
	}
	if (bg == BG_WAVE) {
		if (!a->rb_ready)
			wave_prepare(a);
		ymin = a->rb_ymin, ymax = a->rb_ymax;
	}
	for (int y = ylo; y < yhi; y++) {
		uint32_t *p = c->px + (size_t)y * (size_t)w;
		short *d = diff + (size_t)y * w;
		double v = 1 - (y + 0.5) / h, du = 1.0 / w;
		int split = (int)ceil((1 - v) * w - 0.5);
		split = split < 0 ? 0 : split > w ? w : split;
		for (int part = 0; part < 2; part++) {
			int x0 = part ? split : 0, x1 = part ? w : split;
			if (x0 >= x1)
				continue;
			int32_t col[3], step[3];
			double u = (x0 + 0.5) / w;
			for (int ch = 0; ch < 3; ch++) {
				double cv, dc;
				if (!part)
					cv = q[0][ch] + u * (q[1][ch] - q[0][ch]) + v * (q[2][ch] - q[0][ch]), dc = q[1][ch] - q[0][ch];
				else
					cv = q[3][ch] + (1 - u) * (q[2][ch] - q[3][ch]) + (1 - v) * (q[1][ch] - q[3][ch]),
					dc = q[3][ch] - q[2][ch];
				if (fade < 1)
					cv *= fade, dc *= fade;
				col[ch] = (int32_t)(cv * 65536), step[ch] = (int32_t)(dc * du * 65536);
			}
			int32_t r = col[0], g = col[1], b = col[2];
			int32_t sr = step[0], sg = step[1], sb = step[2];
			if (y < ymin || y > ymax + 1) {
				for (int x = x0; x < x1; x++) {
					p[x] = (uint32_t)(r >> 16) << 16 | (uint32_t)(g >> 16) << 8 | (uint32_t)(b >> 16);
					r += sr, g += sg, b += sb;
				}
				continue;
			}
			/* the bands over each dot (the sums down the column) and their brightness (the table), wave.c's (NEON on
			   arm64); then the gradient's dot times it, a loop that the compiler makes vector code. The same
			   arithmetic as one loop: r + i * sr is the sum of the steps */
			uint16_t *ft = a->rb_f;
			wave_row_f(acc, d, ft, x0, x1);
			for (int x = x0; x < x1; x++) {
				int32_t i = x - x0, f = ft[x];
				int32_t rr = ((r + i * sr) >> 8) * f >> 16, gg = ((g + i * sg) >> 8) * f >> 16,
					bb = ((b + i * sb) >> 8) * f >> 16;
				p[x] = (uint32_t)(rr > 255 ? 255 : rr) << 16 | (uint32_t)(gg > 255 ? 255 : gg) << 8 |
				       (uint32_t)(bb > 255 ? 255 : bb);
			}
		}
	}
	wave_done(a, ylo, yhi);
}

/* ---- the icons: monochrome XMB glyphs drawn in code ---- */

static void glyph(App *a, int g, double cx, double cy, double sz, uint32_t col, int al)
{
	Canvas *c = a->cv;
	if (al <= 0 || sz < 2)
		return;
	double r = sz / 2, t = xmax(1.5, sz / 16);
	switch (g) {
	case G_GAMES: {
		ring(c, cx, cy, r, t, col, al);
		double p[6] = {cx - r * 0.28, cy - r * 0.42, cx - r * 0.28, cy + r * 0.42, cx + r * 0.46, cy};
		tri(c, p, col, al);
		break;
	}
	case G_CONSOLES: {
		Rect b = {(int)(cx - r), (int)(cy - r * 0.46), (int)(2 * r), (int)(r * 0.92)};
		rrect(c, b, (int)(r * 0.18), col, al);
		Rect s = {(int)(cx - r * 0.72), (int)(cy - r * 0.1), (int)(r * 0.85), (int)xmax(2, r * 0.14)};
		mt_fill(c, s, X_INK, al);
		disc(c, cx + r * 0.55, cy, r * 0.12, X_INK, al);
		break;
	}
	case G_MAKE: {
		ring(c, cx, cy, r * 0.62, r * 0.26, col, al);
		for (int i = 0; i < 8; i++) {
			double an = i * M_PI / 4;
			mt_line(c, (int)(cx + cos(an) * r * 0.6), (int)(cy + sin(an) * r * 0.6), (int)(cx + cos(an) * r * 0.92),
				(int)(cy + sin(an) * r * 0.92), (int)xmax(2, r * 0.22), col, al);
		}
		break;
	}
	case G_MESSAGES: {
		/* speech/console bubble, distinct from the document page icon */
		Rect b = {(int)(cx - r * 0.88), (int)(cy - r * 0.68), (int)(r * 1.76), (int)(r * 1.16)};
		rrect(c, b, (int)(r * 0.22), col, al);
		double tail[6] = {cx - r * 0.42, cy + r * 0.44, cx - r * 0.04, cy + r * 0.44, cx - r * 0.56, cy + r * 0.84};
		tri(c, tail, col, al);
		mt_fill(c, (Rect){(int)(cx - r * 0.56), (int)(cy - r * 0.3), (int)(r * 1.12), (int)xmax(2, r * 0.12)},
			X_INK, al);
		mt_fill(c, (Rect){(int)(cx - r * 0.56), (int)(cy + r * 0.04), (int)(r * 0.76), (int)xmax(2, r * 0.12)},
			X_INK, al);
		break;
	}
	case G_PAGE: {
		Rect b = {(int)(cx - r * 0.72), (int)(cy - r * 0.84), (int)(r * 1.44), (int)(r * 1.68)};
		rrect(c, b, (int)(r * 0.14), col, al);
		for (int i = 0; i < 4; i++)
			mt_fill(c, (Rect){(int)(cx - r * 0.46), (int)(cy - r * 0.48 + i * r * 0.3),
					  (int)(r * (i == 3 ? 0.56 : 0.92)), (int)xmax(2, r * 0.1)},
				X_INK, al);
		break;
	}
	case G_SETTINGS:
		for (int i = 0; i < 3; i++) {
			double y = cy - r * 0.58 + i * r * 0.58, kx = cx + r * (i == 1 ? 0.35 : i ? -0.1 : -0.45);
			mt_fill(c, (Rect){(int)(cx - r), (int)(y - t / 2), (int)(2 * r), (int)xmax(1, t)}, col, al);
			disc(c, kx, y, r * 0.2, col, al);
		}
		break;
	case G_JOBS: {
		/* 2x2 parallel core grid, distinct from Settings */
		int gap = (int)xmax(2, r * 0.22), sq = (int)xmax(3, r * 0.66), rad = (int)xmax(1, sq * 0.2);
		int x0 = (int)(cx - sq - gap / 2.0), y0 = (int)(cy - sq - gap / 2.0);
		for (int gy = 0; gy < 2; gy++)
			for (int gx = 0; gx < 2; gx++)
				rrect(c, (Rect){x0 + gx * (sq + gap), y0 + gy * (sq + gap), sq, sq}, rad, col, al);
		break;
	}
	case G_LIMITS: {
		/* graphics frame / GPU display bounds, distinct from Settings */
		int fw = (int)(r * 1.76), fh = (int)(r * 1.24), th = (int)xmax(2, t * 1.2);
		int fx = (int)(cx - fw / 2.0), fy = (int)(cy - fh / 2.0 - r * 0.14);
		mt_frame(c, (Rect){fx, fy, fw, fh}, th, col, al);
		mt_fill(c, (Rect){(int)(cx - r * 0.42), fy + fh + th, (int)(r * 0.84), th}, col, al);
		mt_fill(c, (Rect){(int)(cx - th / 2.0), fy + fh, th, th}, col, al);
		/* inner spec bars */
		mt_fill(c, (Rect){fx + th * 2, fy + fh / 2 - th / 2, fw - th * 4, th}, col, al * 2 / 3);
		break;
	}
	case G_FOLDER:
		rrect(c, (Rect){(int)(cx - r), (int)(cy - r * 0.6), (int)(r * 0.9), (int)(r * 0.4)}, (int)(r * 0.1), col, al);
		rrect(c, (Rect){(int)(cx - r), (int)(cy - r * 0.4), (int)(2 * r), (int)(r * 1.1)}, (int)(r * 0.12), col, al);
		break;
	case G_STOP:
		rrect(c, (Rect){(int)(cx - r * 0.58), (int)(cy - r * 0.58), (int)(r * 1.16), (int)(r * 1.16)},
		      (int)(r * 0.16), col, al);
		break;
	case G_AGAIN: {
		ring(c, cx, cy, r * 0.78, t * 1.4, col, al);
		double p[6] = {cx + r * 0.48, cy - r * 0.94, cx + r * 1.02, cy - r * 0.44, cx + r * 0.34, cy - r * 0.24};
		tri(c, p, col, al);
		break;
	}
	case G_TRASH: {
		/* monochrome trash bin: lid, handle, body with vertical slots */
		int th = (int)xmax(2, t * 1.1);
		rrect(c, (Rect){(int)(cx - r * 0.34), (int)(cy - r * 0.9), (int)(r * 0.68), (int)xmax(2, r * 0.16)},
		      th / 2, col, al);
		rrect(c, (Rect){(int)(cx - r * 0.8), (int)(cy - r * 0.68), (int)(r * 1.6), (int)xmax(2, r * 0.18)},
		      th / 2, col, al);
		rrect(c, (Rect){(int)(cx - r * 0.62), (int)(cy - r * 0.42), (int)(r * 1.24), (int)(r * 1.24)},
		      (int)xmax(2, r * 0.14), col, al);
		for (int i = -1; i <= 1; i++)
			mt_fill(c, (Rect){(int)(cx + i * r * 0.28 - th / 2.0), (int)(cy - r * 0.22), th, (int)(r * 0.84)},
				X_INK, al);
		break;
	}
	case G_QUIT: {
		/* power symbol: open top arc + vertical stem */
		double ro = r * 0.8, rt = xmax(2, t * 1.35);
		int x0 = (int)floor(cx - ro - 1), x1 = (int)ceil(cx + ro + 1);
		int y0 = (int)floor(cy - ro - 1), y1 = (int)ceil(cy + ro + 1);
		for (int y = y0; y <= y1; y++)
			for (int x = x0; x <= x1; x++) {
				double dx = x + 0.5 - cx, dy = y + 0.5 - cy;
				if (dy < 0 && fabs(dx) < -dy * 0.52)
					continue;
				double d = sqrt(dx * dx + dy * dy);
				double k = xmin(ro + 0.5 - d, d - (ro - rt) + 0.5);
				if (k > 0)
					mt_dot(c, x, y, col, k >= 1 ? al : (int)(al * k));
			}
		int sw = (int)xmax(2, rt);
		rrect(c, (Rect){(int)(cx - sw / 2.0), (int)(cy - r * 0.95), sw, (int)(r * 0.85)}, sw / 2, col, al);
		break;
	}
	case G_MORE:
		for (int i = -1; i <= 1; i++)
			disc(c, cx + i * r * 0.58, cy, r * 0.17, col, al);
		break;
	case G_DISC:
		ring(c, cx, cy, r * 0.88, r * 0.56, col, al);
		break;
	case G_BOX:
		mt_fill(c, (Rect){(int)(cx - r * 0.78), (int)(cy - r * 0.48), (int)(r * 1.56), (int)(r * 1.26)}, col, al);
		mt_fill(c, (Rect){(int)(cx - r * 0.88), (int)(cy - r * 0.78), (int)(r * 1.76), (int)(r * 0.22)}, col, al);
		break;
	case G_CART:
		mt_frame(c, (Rect){(int)(cx - r * 0.68), (int)(cy - r * 0.82), (int)(r * 1.36), (int)(r * 1.42)},
			 (int)xmax(1, t * 1.3), col, al);
		mt_fill(c, (Rect){(int)(cx - r * 0.42), (int)(cy - r * 0.56), (int)(r * 0.84), (int)(r * 0.56)}, col, al);
		mt_fill(c, (Rect){(int)(cx - r * 0.48), (int)(cy + r * 0.6), (int)(r * 0.96), (int)(r * 0.24)}, col, al);
		break;
	case G_WINDOW:
		mt_frame(c, (Rect){(int)(cx - r * 0.88), (int)(cy - r * 0.68), (int)(r * 1.76), (int)(r * 1.36)},
			 (int)xmax(1, t), col, al);
		mt_fill(c, (Rect){(int)(cx - r * 0.88), (int)(cy - r * 0.68), (int)(r * 1.76), (int)(r * 0.28)}, col, al);
		break;
	case G_MODE_HLE: {
		/* gamepad silhouette for Games (HLE) mode */
		rrect(c, (Rect){(int)(cx - r * 0.92), (int)(cy - r * 0.46), (int)(r * 1.84), (int)(r * 0.92)},
		      (int)(r * 0.42), col, al);
		int dw = (int)xmax(2, r * 0.16), dl = (int)xmax(4, r * 0.46);
		mt_fill(c, (Rect){(int)(cx - r * 0.44 - dl / 2.0), (int)(cy - dw / 2.0), dl, dw}, X_INK, al);
		mt_fill(c, (Rect){(int)(cx - r * 0.44 - dw / 2.0), (int)(cy - dl / 2.0), dw, dl}, X_INK, al);
		disc(c, cx + r * 0.34, cy - r * 0.12, r * 0.11, X_INK, al);
		disc(c, cx + r * 0.54, cy + r * 0.12, r * 0.11, X_INK, al);
		break;
	}
	case G_MODE_MLE: {
		/* code/homebrew terminal box for Homebrew (MLE) mode */
		rrect(c, (Rect){(int)(cx - r * 0.86), (int)(cy - r * 0.68), (int)(r * 1.72), (int)(r * 1.36)},
		      (int)(r * 0.18), col, al);
		int th = (int)xmax(2, t * 1.25);
		mt_line(c, (int)(cx - r * 0.48), (int)(cy - r * 0.26), (int)(cx - r * 0.16), (int)cy, th, X_INK, al);
		mt_line(c, (int)(cx - r * 0.16), (int)cy, (int)(cx - r * 0.48), (int)(cy + r * 0.26), th, X_INK, al);
		mt_fill(c, (Rect){(int)(cx + r * 0.02), (int)(cy + r * 0.16), (int)(r * 0.46), th}, X_INK, al);
		break;
	}
	case G_MODE_LLE:
	case G_HANDHELD: {
		/* a body held across, its screen in the middle, a pad at the left and two buttons at the right */
		rrect(c, (Rect){(int)(cx - r), (int)(cy - r * 0.52), (int)(2 * r), (int)(r * 1.04)}, (int)(r * 0.4), col, al);
		rrect(c, (Rect){(int)(cx - r * 0.44), (int)(cy - r * 0.34), (int)(r * 0.88), (int)(r * 0.68)},
		      (int)xmax(1, r * 0.06), X_INK, al);
		int pw = (int)xmax(2, r * 0.1);
		mt_fill(c, (Rect){(int)(cx - r * 0.8), (int)(cy - pw / 2.0), (int)(r * 0.26), pw}, X_INK, al);
		mt_fill(c, (Rect){(int)(cx - r * 0.67 - pw / 2.0), (int)(cy - r * 0.13), pw, (int)(r * 0.26)}, X_INK, al);
		disc(c, cx + r * 0.62, cy - r * 0.1, r * 0.08, X_INK, al);
		disc(c, cx + r * 0.78, cy + r * 0.08, r * 0.08, X_INK, al);
		break;
	}
	case G_ARCADE: {
		/* a stick: a ball on a shaft over a base */
		disc(c, cx, cy - r * 0.48, r * 0.3, col, al);
		mt_fill(c, (Rect){(int)(cx - r * 0.07), (int)(cy - r * 0.3), (int)xmax(2, r * 0.14), (int)(r * 0.6)}, col,
			al);
		rrect(c, (Rect){(int)(cx - r * 0.8), (int)(cy + r * 0.28), (int)(r * 1.6), (int)(r * 0.44)},
		      (int)(r * 0.12), col, al);
		break;
	}
	case G_COMPUTER: {
		/* a screen on a foot, a keyboard under it */
		int th = (int)xmax(2, t * 1.2);
		mt_frame(c, (Rect){(int)(cx - r * 0.78), (int)(cy - r * 0.86), (int)(r * 1.56), (int)(r * 1.08)}, th, col,
			 al);
		mt_fill(c, (Rect){(int)(cx - r * 0.12), (int)(cy + r * 0.22), (int)(r * 0.24), (int)(r * 0.2)}, col, al);
		rrect(c, (Rect){(int)(cx - r), (int)(cy + r * 0.5), (int)(2 * r), (int)(r * 0.36)}, (int)(r * 0.08), col,
		      al);
		break;
	}
	case G_PHONE: {
		/* a body held upright, its screen and its button */
		rrect(c, (Rect){(int)(cx - r * 0.5), (int)(cy - r), (int)(r * 1.0), (int)(2 * r)}, (int)(r * 0.16), col, al);
		mt_fill(c, (Rect){(int)(cx - r * 0.38), (int)(cy - r * 0.78), (int)(r * 0.76), (int)(r * 1.34)}, X_INK, al);
		disc(c, cx, cy + r * 0.78, r * 0.1, X_INK, al);
		break;
	}
	case G_CHIP: {
		/* IC microchip with perimeter pins for Whole console (LLE) / CPU/SPU options */
		int bw = (int)(r * 1.12), bh = (int)(r * 1.12);
		rrect(c, (Rect){(int)(cx - bw / 2.0), (int)(cy - bh / 2.0), bw, bh}, (int)xmax(2, r * 0.14), col, al);
		rrect(c, (Rect){(int)(cx - r * 0.28), (int)(cy - r * 0.28), (int)(r * 0.56), (int)(r * 0.56)},
		      (int)xmax(1, r * 0.08), X_INK, al);
		int pw = (int)xmax(2, r * 0.14), pl = (int)xmax(3, r * 0.26);
		for (int i = -1; i <= 1; i++) {
			int off = (int)(i * r * 0.32);
			mt_fill(c, (Rect){(int)(cx + off - pw / 2.0), (int)(cy - bh / 2.0 - pl), pw, pl}, col, al);
			mt_fill(c, (Rect){(int)(cx + off - pw / 2.0), (int)(cy + bh / 2.0), pw, pl}, col, al);
			mt_fill(c, (Rect){(int)(cx - bw / 2.0 - pl), (int)(cy + off - pw / 2.0), pl, pw}, col, al);
			mt_fill(c, (Rect){(int)(cx + bw / 2.0), (int)(cy + off - pw / 2.0), pl, pw}, col, al);
		}
		break;
	}
	case G_BUILD: {
		/* build action: hammer/wrench inside clean ring or bold play-cog */
		ring(c, cx, cy, r * 0.86, t * 1.35, col, al);
		double p[6] = {cx - r * 0.26, cy - r * 0.4, cx - r * 0.26, cy + r * 0.4, cx + r * 0.46, cy};
		tri(c, p, col, al);
		break;
	}
	case G_CLOCK: {
		/* clock face for timing / frame-flip options */
		ring(c, cx, cy, r * 0.84, xmax(2, t * 1.3), col, al);
		int th = (int)xmax(2, t * 1.2);
		mt_line(c, (int)cx, (int)cy, (int)cx, (int)(cy - r * 0.48), th, col, al);
		mt_line(c, (int)cx, (int)cy, (int)(cx + r * 0.38), (int)(cy + r * 0.16), th, col, al);
		disc(c, cx, cy, r * 0.1, col, al);
		break;
	}
	case G_CHECK: {
		/* circled check for verification / check options */
		ring(c, cx, cy, r * 0.84, xmax(2, t * 1.3), col, al);
		int th = (int)xmax(2, t * 1.35);
		mt_line(c, (int)(cx - r * 0.36), (int)(cy + r * 0.04), (int)(cx - r * 0.08), (int)(cy + r * 0.32), th,
			col, al);
		mt_line(c, (int)(cx - r * 0.08), (int)(cy + r * 0.32), (int)(cx + r * 0.42), (int)(cy - r * 0.26), th,
			col, al);
		break;
	}
	case G_WRENCH: {
		/* diagonal spanner / tool icon for general console options */
		int th = (int)xmax(3, r * 0.24);
		mt_line(c, (int)(cx - r * 0.56), (int)(cy + r * 0.56), (int)(cx + r * 0.26), (int)(cy - r * 0.26), th,
			col, al);
		disc(c, cx + r * 0.36, cy - r * 0.36, r * 0.38, col, al);
		disc(c, cx + r * 0.52, cy - r * 0.52, r * 0.2, X_INK, al);
		disc(c, cx - r * 0.58, cy + r * 0.58, r * 0.18, col, al);
		break;
	}
	case G_INFO: {
		/* circled 'i' information icon */
		ring(c, cx, cy, r * 0.84, xmax(2, t * 1.25), col, al);
		disc(c, cx, cy - r * 0.34, r * 0.12, col, al);
		int sw = (int)xmax(2, r * 0.18);
		rrect(c, (Rect){(int)(cx - sw / 2.0), (int)(cy - r * 0.08), sw, (int)(r * 0.56)}, sw / 2, col, al);
		break;
	}
	case G_FILE: {
		/* executable/binary file sheet with folded corner */
		Rect b = {(int)(cx - r * 0.68), (int)(cy - r * 0.84), (int)(r * 1.36), (int)(r * 1.68)};
		rrect(c, b, (int)(r * 0.14), col, al);
		mt_fill(c, (Rect){(int)(cx + r * 0.18), (int)(cy - r * 0.84), (int)(r * 0.52), (int)(r * 0.52)}, X_INK, al);
		double fold[6] = {cx + r * 0.18, cy - r * 0.84, cx + r * 0.18, cy - r * 0.32, cx + r * 0.68, cy - r * 0.32};
		tri(c, fold, col, al * 2 / 3);
		mt_fill(c, (Rect){(int)(cx - r * 0.42), (int)(cy + r * 0.04), (int)(r * 0.84), (int)xmax(2, r * 0.12)},
			X_INK, al);
		mt_fill(c, (Rect){(int)(cx - r * 0.42), (int)(cy + r * 0.34), (int)(r * 0.56), (int)xmax(2, r * 0.12)},
			X_INK, al);
		break;
	}
	case G_BACK: {
		int th = (int)xmax(2, t * 1.4);
		mt_line(c, (int)(cx + r * 0.28), (int)(cy - r * 0.52), (int)(cx - r * 0.3), (int)cy, th, col, al);
		mt_line(c, (int)(cx - r * 0.3), (int)cy, (int)(cx + r * 0.28), (int)(cy + r * 0.52), th, col, al);
		break;
	}
	}
}

/* a console's icon: a rounded badge with its short name and optional ready dot */
static void console_icon(App *a, const char *name, int badge, double cx, double cy, double sz, int al)
{
	Canvas *c = a->cv;
	int eff = badge == 2 ? al * 55 / 100 : al;
	Rect b = {(int)(cx - sz / 2), (int)(cy - sz * 0.36), (int)sz, (int)(sz * 0.72)};
	rrect(c, b, (int)(sz * 0.14), 0xffffff, eff);
	char up[16];
	size_t n = 0;
	for (; name[n] && n < 6; n++)
		up[n] = (char)toupper((unsigned char)name[n]);
	up[n] = 0;
	int px = (int)xmax(8, sz * (n > 4 ? 0.2 : 0.27));
	int tw = ft_width(up, -1, FT_BOLD, px);
	int maxw = b.w - (int)xmax(6, sz * 0.14);
	while (px > 7 && tw > maxw) {
		px--;
		tw = ft_width(up, -1, FT_BOLD, px);
	}
	/* letters of one size (bfont.c) that still do not fit: fewer letters */
	while (tw > maxw && n > 1) {
		up[--n] = 0;
		tw = ft_width(up, -1, FT_BOLD, px);
	}
	ft_draw(c, (int)(cx - tw / 2.0), (int)(cy - ft_line(FT_BOLD, px) / 2.0), up, -1, FT_BOLD, px, X_INK, eff);
	if (badge == 1 || badge == 3) {
		double dr = xmax(3.5, sz * 0.11);
		double dx = b.x + b.w - dr * 0.7, dy = b.y + b.h - dr * 0.7;
		disc(c, dx, dy, dr + 1.5, X_GLASS, al);
		disc(c, dx, dy, dr, badge == 1 ? X_MINT : X_AMBER, al);
	}
}

static void item_icon(App *a, const Item *it, double cx, double cy, double sz, int al)
{
	if (it->icon == IK_GAME) {
		static const int kg[IC_NKINDS] = {G_DISC, G_BOX, G_CART, G_WINDOW};
		glyph(a, kg[it->kind >= 0 && it->kind < IC_NKINDS ? it->kind : IC_PROGRAM], cx, cy, sz * 0.8, 0xffffff, al);
	} else if (it->icon == IK_CONSOLE) {
		console_icon(a, it->ext, it->badge, cx, cy, sz, al);
	} else {
		glyph(a, it->glyph, cx, cy, sz * 0.8, 0xffffff, al);
	}
}

/* ---- the items of each category ---- */

static Item *add(App *a, int act, int arg, int icon, int g)
{
	if (a->nitems == MAXITEM)
		return &a->items[MAXITEM - 1];
	Item *it = &a->items[a->nitems++];
	memset(it, 0, sizeof *it);
	it->act = act, it->arg = arg, it->icon = icon, it->glyph = g;
	return it;
}

static int building(const App *a) { return a->f.b.pid != 0; }

/* the kind of the category at place P of the bar */
static int catk(const App *a, int p) { return p >= 0 && p < a->ncat ? a->cats[p].kind : -1; }

/* the place of the first category of KIND (C_CONSOLES: of GROUP, or the first group when GROUP is -1), or -1 */
static int cat_of(const App *a, int kind, int group)
{
	for (int p = 0; p < a->ncat; p++)
		if (a->cats[p].kind == kind && (group < 0 || a->cats[p].group == group))
			return p;
	return -1;
}

static int group_glyph(const char *icon)
{
	static const char *const n[] = {"console", "handheld", "arcade", "computer", "phone", "chip"};
	static const int g[] = {G_CONSOLES, G_HANDHELD, G_ARCADE, G_COMPUTER, G_PHONE, G_CHIP};
	for (int i = 0; i < 6; i++)
		if (!strcmp(icon, n[i]))
			return g[i];
	return G_CONSOLES;
}

static void add_cat(Cat *v, int *n, int kind, int group, int glyph_id, const char *name, const char *id)
{
	if (*n == MAXCAT)
		return;
	Cat *c = &v[(*n)++];
	memset(c, 0, sizeof *c);
	c->kind = kind, c->group = group, c->glyph = glyph_id;
	snprintf(c->name, sizeof c->name, "%s", name);
	snprintf(c->id, sizeof c->id, "%.*s", (int)strcspn(id, " "), id);
}

/* 1 when ID is a word of the list L (words apart by commas) */
static int in_list(const char *l, const char *id)
{
	size_t n = strlen(id);
	for (const char *p = l; p && *p; p = strchr(p, ',') ? strchr(p, ',') + 1 : NULL)
		if (!strncmp(p, id, n) && (p[n] == ',' || !p[n]))
			return 1;
	return 0;
}

/* the order and the hidden categories: the drafts while Look changes them, else the configuration's */
static const char *ui_order(const App *a)
{
	const char *s = fe_conf_get(&a->f, "ui.order");
	return a->ord_draft[0] ? a->ord_draft : s ? s : "";
}
static const char *ui_hide(const App *a)
{
	const char *s = fe_conf_get(&a->f, "ui.hide");
	return a->ord_draft[0] ? a->hide_draft : s ? s : "";
}

/* the bar: Games, a category for each group of machines (one for all of them when the tree declares no group),
   Making, Messages and Settings; then in the order of ui.order (a category that it does not name keeps its
   place), less those of ui.hide (never Settings). The chosen category and each one's chosen item stay. */
static void make_cats(App *a)
{
	const Fe *f = &a->f;
	Cat def[MAXCAT];
	int nd = 0;
	add_cat(def, &nd, C_GAMES, -1, G_GAMES, "Games", "games");
	for (int g = 0; g < f->ngroups; g++)
		add_cat(def, &nd, C_CONSOLES, g, group_glyph(f->groups[g].icon), f->groups[g].title, f->groups[g].kinds);
	if (!f->ngroups)
		add_cat(def, &nd, C_CONSOLES, -1, G_CONSOLES, "Consoles", "consoles");
	add_cat(def, &nd, C_MAKE, -1, G_MAKE, "Making", "making");
	add_cat(def, &nd, C_MESSAGES, -1, G_MESSAGES, "Messages", "messages");
	add_cat(def, &nd, C_SETTINGS, -1, G_SETTINGS, "Settings", "settings");
	/* those that ui.order names, in its order; then each other one at its own place */
	const char *ord = ui_order(a), *hide = ui_hide(a);
	int used[MAXCAT] = {0}, n = 0;
	Cat all[MAXCAT];
	for (const char *p = ord; *p;) {
		size_t l = strcspn(p, ",");
		for (int i = 0; i < nd; i++)
			if (!used[i] && strlen(def[i].id) == l && !strncmp(def[i].id, p, l))
				all[n++] = def[i], used[i] = 1;
		p += l + (p[l] == ',');
	}
	for (int i = 0; i < nd; i++)
		if (!used[i]) {
			int at = i < n ? i : n;
			memmove(all + at + 1, all + at, (size_t)(n - at) * sizeof *all);
			all[at] = def[i], n++;
		}
	/* the bar, with the chosen category and items kept by their names */
	char cur[16] = "";
	int oldsel[MAXCAT];
	double oldpos[MAXCAT];
	char oldid[MAXCAT][16];
	int nold = a->ncat;
	if (a->cat >= 0 && a->cat < a->ncat)
		snprintf(cur, sizeof cur, "%s", a->cats[a->cat].id);
	for (int i = 0; i < nold; i++) {
		oldsel[i] = a->isel[i], oldpos[i] = a->itempos[i];
		snprintf(oldid[i], sizeof oldid[i], "%s", a->cats[i].id);
	}
	a->nall = n, a->ncat = 0;
	for (int i = 0; i < n; i++) {
		all[i].hidden = all[i].kind != C_SETTINGS && in_list(hide, all[i].id);
		a->allcats[i] = all[i];
		if (all[i].hidden)
			continue;
		int p = a->ncat;
		a->cats[a->ncat++] = all[i];
		a->isel[p] = 0, a->itempos[p] = 0;
		for (int k = 0; k < nold; k++)
			if (!strcmp(oldid[k], all[i].id))
				a->isel[p] = oldsel[k], a->itempos[p] = oldpos[k];
		if (cur[0] && !strcmp(cur, all[i].id) && a->cat != p)
			a->catpos += p - a->cat, a->cat = p;
	}
	if (a->cat >= a->ncat)
		a->cat = a->ncat - 1;
}

/* 1 when the item or row of ACT and ARG is the setting being changed */
static int editing(const App *a, int ed, int act, int arg)
{
	return a->ed == ed && a->ed_act == act && a->ed_arg == arg;
}

static void clamp_sel(App *a);

static void make_items(App *a, int cat)
{
	Fe *f = &a->f;
	a->nitems = 0;
	char t[128];
	int grp = cat >= 0 && cat < a->ncat ? a->cats[cat].group : -1;
	switch (catk(a, cat)) {
	case C_GAMES:
		if (f->r.pid) {
			Item *it = add(a, A_STOP_GAME, 0, IK_GLYPH, G_STOP);
			snprintf(it->title, sizeof it->title, "Stop %.190s", f->rgame);
			snprintf(it->val, sizeof it->val, "Running");
			it->val_col = X_CORAL;
			snprintf(it->sub, sizeof it->sub, "Running on %s.", f->rcons);
		}
		for (int i = 0; i < f->ng; i++) {
			Item *it = add(a, A_GAME, i, IK_GAME, 0);
			it->kind = f->gv[i].ext->kind, it->ext = f->gv[i].ext->ext;
			snprintf(it->title, sizeof it->title, "%s", f->gv[i].name);
			size_t k = 0;
			it->val[k++] = '.';
			for (const char *p = it->ext; *p && k + 1 < sizeof it->val; p++)
				it->val[k++] = (char)toupper((unsigned char)*p);
			it->val[k] = 0;
			it->val_col = X_ICE;
			const char *gd = f->gdirs[f->gv[i].dir], *gb = strrchr(gd, '/');
			if (f->ngdir > 1)
				snprintf(it->sub, sizeof it->sub, "%s (.%s), in %.150s", icon_words(it->kind), it->ext,
					 gb && gb[1] ? gb + 1 : gd);
			else
				snprintf(it->sub, sizeof it->sub, "%s (.%s)", icon_words(it->kind), it->ext);
		}
		if (f->ngdir) {
			Item *it = add(a, A_FOLDERS, 0, IK_GLYPH, G_FOLDER);
			snprintf(it->title, sizeof it->title, "Games folders");
			snprintf(it->val, sizeof it->val, "%d folder%s", f->ngdir, f->ngdir == 1 ? "" : "s");
			it->val_col = X_ICE;
			snprintf(it->sub, sizeof it->sub, "Add, remove and order the folders that xspe lists games from.");
		} else {
			Item *it = add(a, A_PICK_GAMES, 0, IK_GLYPH, G_FOLDER);
			snprintf(it->title, sizeof it->title, "Choose a games folder");
			snprintf(it->sub, sizeof it->sub, "xspe lists the games in folders. It never changes them.");
		}
		break;
	case C_CONSOLES: {
		if (!f->nmach && xspe_sync_supported()) {
			char sbuf[128];
			Item *it = add(a, A_SYNC, 0, IK_GLYPH, f->s.pid ? G_STOP : G_AGAIN);
			snprintf(it->title, sizeof it->title, "%s",
				 f->s.pid ? "Stop downloading sources" : "Download xspe sources");
			snprintf(it->val, sizeof it->val, "%s", f->s.pid ? "Syncing..." : "Clone");
			it->val_col = f->s.pid ? X_AMBER : X_SKY;
			snprintf(it->sub, sizeof it->sub, "%.230s",
				 f->s.pid ? fe_sync_phase_words(f, sbuf, sizeof sbuf)
					  : "Clone xspe into src/ so consoles can be listed and built.");
			break;
		}
		int hidden = 0;
		for (int i = 0; i < f->nmach; i++) {
			if (grp >= 0 && f->machs[i].group != grp)
				continue;
			if (!fe_listed(f, i, a->all)) {
				hidden++;
				continue;
			}
			const MachInfo *m = &f->machs[i];
			Item *it = add(a, A_CONSOLE, i, IK_CONSOLE, 0);
			it->ext = m->name;
			fe_title(m, it->title, sizeof it->title);
			int ready = fe_kit_for(f, m->name, NULL) != NULL;
			int mine = building(a) && f->bmach == i;
			if (m->refused[0]) {
				it->badge = 2;
				snprintf(it->val, sizeof it->val, "Unfinished");
				it->val_col = X_ICE;
				snprintf(it->sub, sizeof it->sub, "Not finished in xspe yet.");
			} else if (mine) {
				it->badge = 3;
				snprintf(it->val, sizeof it->val, "Making...");
				it->val_col = X_AMBER;
				snprintf(it->sub, sizeof it->sub, "Being made now.");
			} else if (ready) {
				it->badge = 1;
				snprintf(it->val, sizeof it->val, "Ready");
				it->val_col = X_MINT;
				snprintf(it->sub, sizeof it->sub, "Ready to play. Open to configure or rebuild.");
			} else {
				snprintf(it->val, sizeof it->val, "Not made");
				it->val_col = X_ICE;
				snprintf(it->sub, sizeof it->sub, "Not made yet. Open it to make it.");
			}
			if (!m->kind_known && f->ngroups)
				snprintf(it->sub, sizeof it->sub, "Its kind \"%.40s\" is not in cmake/kinds.cmake: it is here "
					 "for that reason.", m->kind);
			/* the user's own machines of this one (mine.N=NAME), under it */
			for (int k = 0; k < f->nconf; k++) {
				int n = 0, len = 0;
				if (sscanf(f->ckey[k], "mine.%d%n", &n, &len) != 1 || f->ckey[k][len] || strcmp(f->cval[k], m->name))
					continue;
				char nk[64];
				snprintf(nk, sizeof nk, "mine.%d.name", n);
				const char *t = fe_conf_get(f, nk);
				Item *u = add(a, A_MINE, n, IK_CONSOLE, 0);
				u->ext = m->name;
				snprintf(u->title, sizeof u->title, "%.100s", t ? t : m->name);
				snprintf(u->val, sizeof u->val, "%s", ready ? "Ready" : "Not made");
				u->val_col = ready ? X_MINT : X_ICE;
				u->badge = ready ? 1 : 0;
				snprintf(u->sub, sizeof u->sub, "Your own %.80s: its own memory, disks, cards and files.",
					 it->title);
			}
		}
		Item *it = add(a, A_ALLCONS, 0, IK_GLYPH, G_MORE);
		snprintf(it->title, sizeof it->title, "%s", a->all ? "Show fewer machines" : "Show all machines");
		snprintf(it->sub, sizeof it->sub,
			 a->all ? "Only those whose games the library lists." : "%d more, some not finished.", hidden);
		break;
	}
	case C_MAKE:
		if (f->phase == B_NONE && !building(a)) {
			Item *it = add(a, A_TO_CONSOLES, 0, IK_GLYPH, G_MAKE);
			snprintf(it->title, sizeof it->title, "Nothing is being made");
			snprintf(it->sub, sizeof it->sub, "Open a console in Consoles, then select Make it.");
		} else {
			char buf[96];
			fe_title(&f->machs[f->bmach], t, sizeof t);
			Item *it = add(a, A_LOG, 0, IK_GLYPH, G_MAKE);
			if (building(a))
				snprintf(it->title, sizeof it->title, "Making %s", t);
			else
				snprintf(it->title, sizeof it->title, "%s emulator", t);
			snprintf(it->val, sizeof it->val, "%s",
				 f->phase == B_DONE	 ? "Ready"
				 : f->phase == B_FAILED	 ? "Failed"
				 : f->phase == B_STOPPED ? "Stopped"
							 : "Working");
			it->val_col = f->phase == B_DONE ? X_MINT : f->phase == B_FAILED ? X_CORAL : X_AMBER;
			snprintf(it->sub, sizeof it->sub, "%s", fe_phase_words(f, buf, sizeof buf));
			if (building(a)) {
				it = add(a, A_BUILD_STOP, 0, IK_GLYPH, G_STOP);
				snprintf(it->title, sizeof it->title, "Stop build");
				snprintf(it->sub, sizeof it->sub, "What is made so far stays: the next time is faster.");
			} else {
				it = add(a, A_BUILD_AGAIN, 0, IK_GLYPH, G_AGAIN);
				snprintf(it->title, sizeof it->title, "Make it again");
				snprintf(it->sub, sizeof it->sub, "%s (%s mode).", t, f->bmode);
			}
			it = add(a, A_LOG, 0, IK_GLYPH, G_PAGE);
			snprintf(it->title, sizeof it->title, "View build log");
			snprintf(it->sub, sizeof it->sub, "%.230s",
				 f->lastline[0] ? f->lastline : "The messages of the build.");
		}
		break;
	case C_MESSAGES: {
		Item *it = add(a, A_LOG, 0, IK_GLYPH, G_PAGE);
		snprintf(it->title, sizeof it->title, "All messages");
		snprintf(it->val, sizeof it->val, "%d line%s", f->nlog, f->nlog == 1 ? "" : "s");
		it->val_col = X_ICE;
		snprintf(it->sub, sizeof it->sub, "Output from builds and running games.");
		it = add(a, A_LOG_CLEAR, 0, IK_GLYPH, G_TRASH);
		snprintf(it->title, sizeof it->title, "Clear messages");
		snprintf(it->sub, sizeof it->sub, "The file log.txt of each build keeps them.");
		break;
	}
	case C_SETTINGS: {
		Item *it = add(a, A_JOBS, 0, IK_GLYPH, G_JOBS);
		int ej = editing(a, ED_ITEM, A_JOBS, 0), ev = editing(a, ED_ITEM, A_VK, 0);
		snprintf(it->title, sizeof it->title, "Jobs at once");
		snprintf(it->val, sizeof it->val, ej ? "< %d >" : "%d", ej ? a->ed_val : f->jobs);
		it->val_col = ej ? X_AMBER : X_SKY;
		snprintf(it->sub, sizeof it->sub, "%s",
			 ej ? "Left and right change it. Enter keeps it, Esc does not."
			    : "How many parts the build makes at once. Enter changes it.");
		it = add(a, A_VK, 0, IK_GLYPH, G_LIMITS);
		snprintf(it->title, sizeof it->title, "Graphics limits");
		snprintf(it->val, sizeof it->val, ev ? "< %s >" : "%s",
			 (ev ? a->ed_val : f->vkdev) ? "This computer's" : "Standard");
		it->val_col = ev ? X_AMBER : X_SKY;
		snprintf(it->sub, sizeof it->sub, "%s",
			 ev ? "Left and right change it. Enter keeps it, Esc does not."
			    : "Standard limits make an emulator that runs on any computer.");
		{
			int ec = editing(a, ED_ITEM, A_CC, 0);
			it = add(a, A_CC, 0, IK_GLYPH, G_WRENCH);
			snprintf(it->title, sizeof it->title, "Compiler");
			snprintf(it->val, sizeof it->val, ec ? "< %s >" : "%s",
				 fe_cc_words(ec ? a->ed_val : f->cc));
			it->val_col = ec ? X_AMBER : X_SKY;
			snprintf(it->sub, sizeof it->sub, "%s",
				 ec ? "Left and right change it. Enter keeps it, Esc does not."
				    : "The C compiler for builds. Auto uses the system cc if present, else xcc.");
		}
		if (!FLAT) {
			int er = editing(a, ED_ITEM, A_RSCALE, 0);
			char rbuf[32];
			it = add(a, A_RSCALE, 0, IK_GLYPH, G_WINDOW);
			snprintf(it->title, sizeof it->title, "Render scale");
			snprintf(it->val, sizeof it->val, er ? "< %s >" : "%s", rs_words(a, er ? a->ed_val : a->rsel, rbuf,
											  sizeof rbuf));
			it->val_col = er ? X_AMBER : X_SKY;
			snprintf(it->sub, sizeof it->sub, "%s",
				 er ? "Left and right change it. Enter keeps it, Esc does not."
				    : "The share of the screen's dots that xspe draws; the GPU scales it up. Auto: "
				      "measured at the start.");
		}
		{
			int ep = editing(a, ED_ITEM, A_PICKER, 0);
			it = add(a, A_PICKER, 0, IK_GLYPH, G_FOLDER);
			snprintf(it->title, sizeof it->title, "File picker");
			snprintf(it->val, sizeof it->val, ep ? "< %s >" : "%s",
				 picker_name[ep ? a->ed_val : a->picker]);
			it->val_col = ep ? X_AMBER : X_SKY;
			snprintf(it->sub, sizeof it->sub, "%s",
				 ep ? "Left and right change it. Enter keeps it, Esc does not."
				    : "How xspe chooses files and folders. Auto uses the system dialog, or the "
				      "built-in browser when unavailable.");
		}
		{
			char sbuf[128];
			it = add(a, A_SYNC, 0, IK_GLYPH, f->s.pid ? G_STOP : G_AGAIN);
			snprintf(it->title, sizeof it->title, "%s",
				 f->s.pid ? "Stop source update"
					  : (f->nmach ? "Update xspe sources" : "Download xspe sources"));
			if (f->s.pid) {
				snprintf(it->val, sizeof it->val, "Syncing...");
				it->val_col = X_AMBER;
			} else if (!xspe_sync_supported()) {
				snprintf(it->val, sizeof it->val, "Unavailable");
				it->val_col = X_ICE;
			} else if (f->sync_head[0]) {
				snprintf(it->val, sizeof it->val, "%s", f->sync_head);
				it->val_col = X_MINT;
			} else {
				snprintf(it->val, sizeof it->val, "%s", f->nmach ? "Pull" : "Clone");
				it->val_col = X_SKY;
			}
			char how[200];
			snprintf(how, sizeof how, "Download or update the last commit of %.100s into src/ via libgit2.",
				 f->sync_branch);
			snprintf(it->sub, sizeof it->sub, "%.230s",
				 f->s.pid || f->sync_msg[0] ? fe_sync_phase_words(f, sbuf, sizeof sbuf) : how);
			if (xspe_sync_supported()) {
				it = add(a, A_BRANCH, 0, IK_GLYPH, G_WRENCH);
				snprintf(it->title, sizeof it->title, "Sources branch");
				snprintf(it->val, sizeof it->val, "%.60s", f->sync_branch);
				it->val_col = X_SKY;
				snprintf(it->sub, sizeof it->sub,
					 "The branch of xspe that Download and Update take. Enter lists the branches.");
			}
		}
		it = add(a, A_LOOK, 0, IK_GLYPH, G_SETTINGS);
		snprintf(it->title, sizeof it->title, "Look");
		snprintf(it->val, sizeof it->val, "%s", themes[a->theme].name);
		it->val_col = X_SKY;
		snprintf(it->sub, sizeof it->sub, "The colours, the background, and the categories of the bar.");
		it = add(a, A_QUIT, 0, IK_GLYPH, G_QUIT);
		snprintf(it->title, sizeof it->title, "Quit");
		snprintf(it->sub, sizeof it->sub, "Close xspe.");
		break;
	}
	}
}

/* ---- the panels: borderless XMB focal-centred submenu rows ---- */

static int mode_glyph(const char *m)
{
	return !strcmp(m, "hle") ? G_MODE_HLE : !strcmp(m, "mle") ? G_MODE_MLE : G_MODE_LLE;
}

static int opt_glyph(const MOpt *o)
{
	if (o->kind == MO_PATH)
		return G_FOLDER;
	const char *w = o->what, *n = o->name;
	if (strstr(w, "time") || strstr(w, "flip") || strstr(w, "clock") || strstr(n, "time"))
		return G_CLOCK;
	if (strstr(w, "check") || strstr(w, "verify") || strstr(n, "check"))
		return G_CHECK;
	if (strstr(w, "SPU") || strstr(w, "PPU") || strstr(w, "CPU") || strstr(w, "interpret") || strstr(w, "recompil"))
		return G_CHIP;
	if (strstr(w, "log") || strstr(w, "call") || strstr(w, "trace") || strstr(n, "log"))
		return G_PAGE;
	return G_WRENCH;
}

static Row *add_row(App *a, int kind, int act, int arg, int glyph_id, const char *label, const char *value,
		    const char *sub)
{
	if (a->nrows == MAXROW)
		return &a->rows[MAXROW - 1];
	Row *r = &a->rows[a->nrows++];
	memset(r, 0, sizeof *r);
	r->kind = kind, r->act = act, r->arg = arg, r->en = 1;
	r->icon = IK_GLYPH, r->glyph = glyph_id;
	snprintf(r->label, sizeof r->label, "%s", label ? label : "");
	snprintf(r->value, sizeof r->value, "%s", value ? value : "");
	snprintf(r->sub, sizeof r->sub, "%s", sub ? sub : "");
	return r;
}

static void make_rows(App *a);
static const char *cur_mode(const App *a);
enum { MAXMEM = 40 };
static int mem_sizes(const MOpt *o, int *v);
static void mem_dev_rows(App *a);
static void say(void *ui, const char *s, int kind);

/* ---- the disks (docs/run.md, "Disks"): a run of options --hda..--hdX (MO_SHAPE_DISKS), each an image whose
   writes go to its overlay IMAGE.xov, or in place with --hdX-rw; Disks marks one to commit at the next run ---- */

#define DISK_ARG(opt, k) ((opt) * 32 + (k))
#define DISK_OPT(arg) ((arg) / 32)
#define DISK_K(arg) ((arg) % 32)

/* the disks of the option O: from its own letter to its :through's */
static int disk_count(const MOpt *o)
{
	size_t n = strlen(o->name), t = strlen(o->through);
	if (o->shape != MO_SHAPE_DISKS || !n || !t)
		return 0;
	int c = o->through[t - 1] - o->name[n - 1] + 1;
	return c < 1 ? 1 : c > 26 ? 26 : c;
}

/* disk K of O: its option's name (--hdb), its short name (hdb) */
static void disk_name(const MOpt *o, int k, char *opt, size_t size, char *s, size_t ssize)
{
	snprintf(opt, size, "%.*s%c", (int)strlen(o->name) - 1, o->name, o->name[strlen(o->name) - 1] + k);
	const char *b = opt;
	while (*b == '-')
		b++;
	snprintf(s, ssize, "%s", b);
}

/* the key of disk K in the configuration: opt.<machine>.<mode>.--hdX, or .--hdX-rw when it is written in place */
static void disk_key(const App *a, const MOpt *o, int k, int rw, char *key, size_t size)
{
	char opt[40], s[40];
	disk_name(o, k, opt, sizeof opt, s, sizeof s);
	snprintf(key, size, "opt.%s.%s.%s%s", fe_owner(&a->f), cur_mode(a), opt, rw ? "-rw" : "");
}

/* disk K's image (NULL: none), RW 1 when it is written in place */
static const char *disk_image(const App *a, const MOpt *o, int k, int *rw)
{
	char key[200];
	for (*rw = 1; *rw >= 0; (*rw)--) {
		disk_key(a, o, k, *rw, key, sizeof key);
		const char *v = fe_conf_get(&a->f, key);
		if (v)
			return v;
	}
	*rw = 0;
	return NULL;
}

/* the key that marks disk K to commit at the next run, its value the image that is marked:
   commit.<machine>.<mode>.hdX (fe_commit_marked, fe_game_start) */
static void commit_key(const App *a, const MOpt *o, int k, char *key, size_t size)
{
	char opt[40], s[40];
	disk_name(o, k, opt, sizeof opt, s, sizeof s);
	snprintf(key, size, "commit.%s.%s.%s", fe_owner(&a->f), cur_mode(a), s);
}

/* the rows of the disks of option I: each disk chosen, with its overlay's state, then "Add a disk" while a
   letter is free */
static void disk_rows(App *a, int i)
{
	const MOpt *o = &a->f.mo.v[i];
	int n = disk_count(o), shown = 0, free_k = -1;
	for (int k = 0; k < n; k++) {
		int rw;
		const char *img = disk_image(a, o, k, &rw);
		if (!img) {
			free_k = free_k < 0 ? k : free_k;
			continue;
		}
		char opt[40], s[40], key[200], sub[480], val[160];
		disk_name(o, k, opt, sizeof opt, s, sizeof s);
		commit_key(a, o, k, key, sizeof key);
		int state = fe_commit_marked(&a->f, key), mark = state == FE_MARK_GOOD;
		long long blocks;
		int ov = fe_overlay(img, &blocks);
		const char *base = strrchr(img, '/') ? strrchr(img, '/') + 1 : img;
		snprintf(val, sizeof val, "%s", base);
		if (rw)
			snprintf(sub, sizeof sub, "%s · Written in place (%s-rw).%s%s", s, opt,
				 ov == 1 && blocks ? " Its old overlay has changes: the run writes nothing until they are committed." : "",
				 mark ? " The next run commits them." : "");
		else if (ov == 1 && blocks)
			snprintf(sub, sizeof sub, "%s · %lld blocks changed, in %s.xov, not committed.%s", s, blocks, base,
				 mark ? " The next run commits them." : "");
		else if (ov == 1)
			snprintf(sub, sizeof sub, "%s · Its overlay %s.xov has no changes.", s, base);
		else if (ov == 0)
			snprintf(sub, sizeof sub, "%s · %s.xov is not its overlay: the run leaves it, and the writes last the run only.", s, base);
		else
			snprintf(sub, sizeof sub, "%s · No changes: the image is never written, only %s.xov.", s, base);
		/* a mark that is worth nothing: said first, for a narrow screen has not all of the line */
		static const char *const stale[] = {
			[FE_MARK_OTHER] = "the mark was for another image",
			[FE_MARK_REPLACED] = "the image was replaced or changed since it was marked",
			[FE_MARK_OLD] = "the mark does not say for which file it was",
		};
		if (state > FE_MARK_GOOD) {
			char rest[320];
			snprintf(rest, sizeof rest, "%s", sub + strlen(s) + strlen(" · "));
			snprintf(sub, sizeof sub, "%s · Nothing is committed: %s. %s", s, stale[state], rest);
		}
		char lab[64];
		snprintf(lab, sizeof lab, "Disk %s", s);
		Row *r = add_row(a, R_ITEM, P_DISK, DISK_ARG(i, k), G_DISC, lab, val, sub);
		r->on = 1;
		r->tag = ov == 1 && blocks && !rw ? 1 : 0;
		shown++;
	}
	if (free_k >= 0) {
		char sub[200];
		char opt[40], s[40];
		disk_name(o, free_k, opt, sizeof opt, s, sizeof s);
		snprintf(sub, sizeof sub, "%s: %.120s", opt, o->what);
		add_row(a, R_ITEM, P_DISK_ADD, DISK_ARG(i, free_k), G_FILE, shown ? "Add a disk" : "Choose a disk", "", sub);
	}
}

/* DL_DISK's buttons for the disk of dlg_arg: the DB_ of each into dbtn */
static int disk_buttons(App *a, const char **b)
{
	const MOpt *o = &a->f.mo.v[DISK_OPT(a->dlg_arg)];
	int k = DISK_K(a->dlg_arg), rw, n = 0;
	const char *img = disk_image(a, o, k, &rw);
	char key[200];
	commit_key(a, o, k, key, sizeof key);
	long long blocks = 0;
	int ov = img ? fe_overlay(img, &blocks) : -1;
	a->dbtn[n] = DB_CHOOSE, b[n++] = "Choose another image";
	if (ov == 1 && blocks && o->rw)
		a->dbtn[n] = DB_COMMIT,
		b[n++] = fe_commit_marked(&a->f, key) == FE_MARK_GOOD ? "Keep the changes apart" : "Commit at the next run";
	if (o->rw)
		a->dbtn[n] = DB_RW, b[n++] = rw ? "Write to its overlay" : "Write in place";
	a->dbtn[n] = DB_REMOVE, b[n++] = "Remove";
	a->dbtn[n] = DB_CANCEL, b[n++] = "Cancel";
	return n;
}

static void start_pick(App *a, int folder);

static void disk_press(App *a, int db)
{
	Fe *f = &a->f;
	const MOpt *o = &f->mo.v[DISK_OPT(a->dlg_arg)];
	int k = DISK_K(a->dlg_arg), rw;
	char key[200], other[200], ck[200], keep[PATH_MAX], mark[PATH_MAX + 64];
	snprintf(key, sizeof key, "opt.%s.%s.", fe_owner(f), cur_mode(a));
	fe_disk_one(f, key);
	const char *img = disk_image(a, o, k, &rw);
	disk_key(a, o, k, rw, key, sizeof key);
	disk_key(a, o, k, !rw, other, sizeof other);
	commit_key(a, o, k, ck, sizeof ck);
	snprintf(keep, sizeof keep, "%s", img ? img : "");
	switch (db) {
	case DB_CHOOSE:
		snprintf(f->pick_key, sizeof f->pick_key, "%s", key);
		f->need_go = 0;
		start_pick(a, 0);
		break;
	case DB_COMMIT:
		if (fe_commit_marked(f, ck) == FE_MARK_GOOD)
			fe_conf_put(f, ck, NULL);
		else if (fe_commit_mark(keep, mark, sizeof mark))
			fe_conf_put(f, ck, mark);
		else
			say(a, "Not marked: the image is not there.", FE_SAY);
		break;
	case DB_RW:
		fe_conf_move(f, key, other);
		break;
	case DB_REMOVE:
		fe_conf_put(f, key, NULL);
		fe_conf_put(f, ck, NULL);
		break;
	}
	make_rows(a);
	clamp_sel(a);
}
static const char *cur_mode(const App *a) { return fe_cur_mode(&a->f); }

static void sync_psel(App *a)
{
	if (a->nrows <= 0) {
		a->psel = -1;
		return;
	}
	/* preserve selection across async options refresh by matching (act, arg) */
	if (a->psel_act) {
		for (int i = 0; i < a->nrows; i++)
			if (a->rows[i].act == a->psel_act && a->rows[i].arg == a->psel_arg) {
				a->psel = i;
				return;
			}
	}
	if (a->psel >= 0 && a->psel < a->nrows) {
		a->psel_act = a->rows[a->psel].act;
		a->psel_arg = a->rows[a->psel].arg;
		return;
	}
	/* on Console submenu, default initial focus to "Make it" / "See build progress" so modes sit above it */
	for (int i = 0; i < a->nrows; i++)
		if (a->rows[i].act == P_MAKE || a->rows[i].act == P_PROGRESS) {
			a->psel = i;
			a->psel_act = a->rows[i].act;
			a->psel_arg = a->rows[i].arg;
			return;
		}
	for (int i = 0; i < a->nrows; i++)
		if (a->rows[i].kind == R_ITEM && a->rows[i].en) {
			a->psel = i;
			a->psel_act = a->rows[i].act;
			a->psel_arg = a->rows[i].arg;
			return;
		}
	a->psel = 0;
}

static int br_parent(const char *dir, char *out, size_t size);
static void br_fmt_size(long long sz, char *out, size_t size);

static void make_rows(App *a)
{
	Fe *f = &a->f;
	a->nrows = 0;
	a->ptitle[0] = a->pstatus[0] = a->psub[0] = 0;
	a->pstatus_col = X_ICE;
	char t[128], v[PATH_MAX + 64];
	if (a->panel == PN_BROWSE) {
		const char *disp = a->br_dir;
		char tail[80];
		size_t dlen = strlen(disp);
		if (dlen > 52) {
			const char *p = disp + dlen - 49;
			const char *sl = strchr(p, '/');
			if (sl && sl[1])
				p = sl;
			snprintf(tail, sizeof tail, "...%s", p);
			disp = tail;
		}
		snprintf(a->ptitle, sizeof a->ptitle, "%s: %s", a->br_folder ? "Choose folder" : "Choose file", disp);
		if (a->br_err[0]) {
			snprintf(a->pstatus, sizeof a->pstatus, "Cannot open");
			a->pstatus_col = X_CORAL;
		} else if (a->br_perm) {
			snprintf(a->pstatus, sizeof a->pstatus, "Permission needed");
			a->pstatus_col = X_AMBER;
		} else if (a->br_folder) {
			if (a->br_ngames > 0) {
				snprintf(a->pstatus, sizeof a->pstatus, "%d game%s", a->br_ngames,
					 a->br_ngames == 1 ? "" : "s");
				a->pstatus_col = X_MINT;
			} else {
				snprintf(a->pstatus, sizeof a->pstatus, "%d folder%s", a->br_nent,
					 a->br_nent == 1 ? "" : "s");
				a->pstatus_col = X_ICE;
			}
		} else {
			snprintf(a->pstatus, sizeof a->pstatus, "%d item%s", a->br_nent, a->br_nent == 1 ? "" : "s");
			a->pstatus_col = X_ICE;
		}
		if (a->br_perm) {
			Row *r = add_row(a, R_ITEM, P_BR_PERM, 0, G_LIMITS, "Allow all files access", "Settings",
					 "Needed to read game files in shared storage. Opens Settings; return here after.");
			r->tag = 1;
		}
		if (a->br_folder && !a->br_err[0]) {
			char sub[300];
			if (a->br_ngames > 0)
				snprintf(sub, sizeof sub, "%.210s (%d game%s here)", a->br_dir, a->br_ngames,
					 a->br_ngames == 1 ? "" : "s");
			else
				snprintf(sub, sizeof sub, "%.255s", a->br_dir);
			Row *r = add_row(a, R_ITEM, P_BR_USE, 0, G_CHECK, "Use this folder", "Select", sub);
			r->tag = 2;
		}
		char par[PATH_MAX];
		if (br_parent(a->br_dir, par, sizeof par))
			add_row(a, R_ITEM, P_BR_UP, 0, G_BACK, "..", "Parent folder", par);
		for (int i = 0; i < a->br_nplace; i++) {
			if (!strcmp(a->br_dir, a->br_places[i]))
				continue;
			add_row(a, R_ITEM, P_BR_PLACE, i, G_FOLDER, a->br_place_lbl[i], "Jump", a->br_places[i]);
		}
		if (a->br_err[0]) {
			add_row(a, R_INFO, 0, 0, G_INFO, "Cannot open folder", a->br_err,
				a->br_perm ? "Select Allow all files access above, or go to another folder."
					   : "Go up to another folder or press Esc to cancel.");
		} else if (a->br_nent == 0) {
			char info_sub[260];
			if (a->br_folder && a->br_ngames > 0)
				snprintf(info_sub, sizeof info_sub, "%d game%s in this folder. Choose Use this folder above.",
					 a->br_ngames, a->br_ngames == 1 ? "" : "s");
			else if (a->br_folder && a->br_nfiles > 0)
				snprintf(info_sub, sizeof info_sub, "%d file%s in this folder. Choose Use this folder above.",
					 a->br_nfiles, a->br_nfiles == 1 ? "" : "s");
			else
				snprintf(info_sub, sizeof info_sub, "%s",
					 a->br_perm ? "Shared storage may hide files until All files access is allowed above."
						    : "This folder is empty.");
			add_row(a, R_INFO, 0, 0, G_INFO, a->br_folder ? "No subfolders" : "Empty folder", "", info_sub);
		} else {
			int shown = 0;
			for (int i = 0; i < a->br_nent && a->nrows < MAXROW - 1; i++, shown++) {
				const BrEntry *e = &a->br_ent[i];
				if (e->is_dir) {
					add_row(a, R_ITEM, P_BR_DIR, i, G_FOLDER, e->name, "Folder",
						"Press Enter to open.");
				} else {
					char sz[32];
					br_fmt_size(e->size, sz, sizeof sz);
					add_row(a, R_ITEM, P_BR_FILE, i, G_FILE, e->name, sz,
						"Press Enter to choose this file.");
				}
			}
			if (shown < a->br_nent) {
				snprintf(t, sizeof t, "%d more", a->br_nent - shown);
				add_row(a, R_INFO, 0, 0, G_INFO, t, "", "Only the first ones fit in this list.");
			}
		}
		sync_psel(a);
		return;
	}
	if (a->panel == PN_LOG) {
		snprintf(a->ptitle, sizeof a->ptitle, "Messages");
		snprintf(a->pstatus, sizeof a->pstatus, "%d line%s", f->nlog, f->nlog == 1 ? "" : "s");
		snprintf(a->psub, sizeof a->psub, "%s",
			 a->logback > 0 ? "Scrolled up. Down or Page Down returns to the end."
					: "Live output from builds and games.");
		return;
	}
	if (a->panel == PN_LOOK) {
		char v[64];
		snprintf(a->ptitle, sizeof a->ptitle, "Look");
		snprintf(a->psub, sizeof a->psub, "Enter changes a row. The screen shows the change before Enter keeps it.");
		int e = editing(a, ED_ROW, P_THEME, 0);
		snprintf(v, sizeof v, e ? "< %s >" : "%s", themes[look_theme(a)].name);
		add_row(a, R_ITEM, P_THEME, 0, G_LIMITS, "Colours", v, "The colours of the background.");
		e = editing(a, ED_ROW, P_BG, 0);
		snprintf(v, sizeof v, e ? "< %s >" : "%s", bg_name[look_bg(a)]);
		if (!FLAT) /* the flat look has one colour only */
			add_row(a, R_ITEM, P_BG, 0, G_PAGE, "Background", v,
				"The wave is drawn each picture: One colour costs the least on a slow computer.");
		add_row(a, R_INFO, 0, 0, G_INFO, "Categories of the bar", "",
			"Enter, then Up and Down move one, Left and Right show or hide it.");
		for (int i = 0; i < a->nall; i++) {
			const Cat *c = &a->allcats[i];
			e = a->ed == ED_ROW && a->ed_act == P_CAT && a->ed_arg == i;
			const char *s = c->kind == C_SETTINGS ? "Always shown" : c->hidden ? "Hidden" : "Shown";
			snprintf(v, sizeof v, e ? "< %s >" : "%s", s);
			Row *r = add_row(a, R_ITEM, P_CAT, i, c->glyph, c->name, v,
					 c->kind == C_SETTINGS ? "Settings cannot be hidden: this list is in it."
							       : "Its place on the bar, and whether it is there.");
			r->on = !c->hidden;
		}
		sync_psel(a);
		return;
	}
	if (a->panel == PN_BRANCH) {
		snprintf(a->ptitle, sizeof a->ptitle, "Sources branch");
		snprintf(a->pstatus, sizeof a->pstatus, "%.60s", f->sync_branch);
		snprintf(a->psub, sizeof a->psub, "Enter on a branch takes its last commit into src/ now.");
		if (f->br_state == BR_LISTING || (f->br_state == BR_NONE && f->s.pid)) {
			add_row(a, R_INFO, 0, 0, G_CLOCK, f->br_state == BR_LISTING ? "Listing the branches..." : "Busy",
				"", f->br_state == BR_LISTING ? "The remote's branches come from origin."
							      : "The sources are being updated; the list comes after.");
		} else if (f->br_state == BR_FAILED) {
			add_row(a, R_ITEM, P_BRANCHES_AGAIN, 0, G_AGAIN, "List the branches again", "", f->br_msg);
		}
		int shown = 0;
		for (int i = 0; i < f->nbr && a->nrows < MAXROW - 1; i++, shown++) {
			int on = !strcmp(f->branches[i], f->sync_branch);
			Row *r = add_row(a, R_ITEM, P_BRANCH, i, on ? G_CHECK : G_PAGE, f->branches[i],
					 on ? "Followed" : "", on ? "The sources follow this branch." : "");
			r->on = on;
		}
		if (shown < f->nbr) {
			snprintf(t, sizeof t, "%d more", f->nbr - shown);
			add_row(a, R_INFO, 0, 0, G_INFO, t, "", "Only the first ones fit in this list.");
		}
		sync_psel(a);
		return;
	}
	if (a->panel == PN_FOLDERS) {
		snprintf(a->ptitle, sizeof a->ptitle, "Games folders");
		snprintf(a->pstatus, sizeof a->pstatus, "%d game%s", f->ng, f->ng == 1 ? "" : "s");
		snprintf(a->psub, sizeof a->psub, "The games of the first folder come first.");
		for (int i = 0; i < f->ngdir; i++) {
			const char *b = strrchr(f->gdirs[i], '/');
			char n[32];
			snprintf(n, sizeof n, "%d game%s", f->gdir_n[i], f->gdir_n[i] == 1 ? "" : "s");
			add_row(a, R_ITEM, P_GDIR, i, G_FOLDER, b && b[1] ? b + 1 : f->gdirs[i], n, f->gdirs[i]);
		}
		add_row(a, R_ITEM, P_GDIR_ADD, 0, G_MORE, "Add a folder", "", "Its games come after the others.");
		sync_psel(a);
		return;
	}
	if (a->panel == PN_PLAY) {
		if (a->panel_for < 0 || a->panel_for >= f->ng)
			return;
		const Game *g = &f->gv[a->panel_for];
		snprintf(a->ptitle, sizeof a->ptitle, "%s", g->name);
		snprintf(a->pstatus, sizeof a->pstatus, "%s · .%s", icon_words(g->ext->kind), g->ext->ext);
		int ch[64], hinted, n = fe_play_choices(f, g, ch, 64, &hinted);
		if (!n) {
			add_row(a, R_ITEM, A_TO_CONSOLES, 0, G_CONSOLES, "Go to Consoles", "Open",
				"No emulator that can play this file is made yet. Choose a console to build one.");
			sync_psel(a);
			return;
		}
		for (int i = 0; i < n; i++) {
			const MachInfo *cm = &f->machs[ch[i]];
			fe_title(cm, t, sizeof t);
			Row *r = add_row(a, R_ITEM, P_PLAY, ch[i], G_GAMES, t, i < hinted ? "Suggested" : "Ready",
					 f->r.pid ? "A game is running now. Stop it in Games first."
						  : (i < hinted ? "File type matches this console. Press Enter to play."
								: "Ready console emulator. Press Enter to play."));
			r->icon = IK_CONSOLE;
			r->ext = cm->name;
			r->tag = i < hinted ? 2 : 0;
			r->en = !f->r.pid;
		}
		sync_psel(a);
		return;
	}
	if (a->panel != PN_CONSOLE || f->cur < 0)
		return;
	const MachInfo *m = &f->machs[f->cur];
	const char *mode = cur_mode(a), *kit = fe_kit_for(f, m->name, mode);
	int mine = building(a) && f->bmach == f->cur;
	fe_title(m, a->ptitle, sizeof a->ptitle);
	if (f->owner[0]) {
		char nk[64];
		snprintf(nk, sizeof nk, "mine.%d.name", a->mine);
		const char *t = fe_conf_get(f, nk);
		snprintf(a->ptitle, sizeof a->ptitle, "%.100s", t ? t : f->owner);
	}
	if (m->refused[0]) {
		snprintf(a->pstatus, sizeof a->pstatus, "Not finished");
		a->pstatus_col = X_ICE;
		add_row(a, R_INFO, 0, 0, G_INFO, "Not finished yet", "", m->refused);
		sync_psel(a);
		return;
	}
	if (mine) {
		snprintf(a->pstatus, sizeof a->pstatus, "Being made");
		a->pstatus_col = X_AMBER;
	} else if (kit) {
		snprintf(a->pstatus, sizeof a->pstatus, "Ready");
		a->pstatus_col = X_MINT;
	} else {
		snprintf(a->pstatus, sizeof a->pstatus, "Not made yet");
		a->pstatus_col = X_ICE;
	}

	/* mode options sit ABOVE "Make it" so the upper XMB space is put to good use */
	if (m->nmodes > 1) {
		for (int i = 0; i < m->nmodes; i++) {
			int on = i == f->modei;
			Row *r = add_row(a, R_ITEM, P_MODE, i, mode_glyph(m->modes[i]), fe_mode_title(m->modes[i]),
					 on ? "Selected" : "", fe_mode_words(m->modes[i]));
			r->on = on;
			r->en = !building(a);
		}
	}

	/* primary build / launch actions centred right at the XMB focal point */
	if (mine)
		add_row(a, R_ITEM, P_PROGRESS, 0, G_MAKE, "See build progress", "Open",
			"This emulator is being built right now. Open Making to watch progress.");
	else
		add_row(a, R_ITEM, P_MAKE, 0, kit ? G_AGAIN : G_BUILD, kit ? "Make it again" : "Make it",
			building(a) ? "Busy" : (kit ? "Rebuild" : "Build"),
			kit ? "Ready to play. Rebuild after updating xspe."
			    : "Before playing its games, xspe builds an emulator for this computer (takes a few minutes).")
			->en = !building(a);
	if (kit && !mine)
		add_row(a, R_ITEM, P_TOGAMES, 0, G_GAMES, "Play a game", "Games", "Open your games library.");

	/* graphics drivers */
	fe_opts_request(f);
	if (f->ostate == 1)
		add_row(a, R_INFO, 0, 0, G_LIMITS, "Graphics driver", "Checking...",
			"Checking which graphics back ends this computer supports.");
	else if (f->ostate == 3)
		add_row(a, R_INFO, 0, 0, G_LIMITS, "Graphics driver", "Unavailable", f->oerr);
	else {
		char gk[64];
		snprintf(gk, sizeof gk, "gpu.%s", m->name);
		const char *gsel = fe_conf_get(f, gk);
		for (int i = 0; i < f->ngpu; i++) {
			if (!f->gpuok[i])
				continue;
			int def = !strcmp(f->gpuv[i], f->gpudef);
			int on = gsel ? !strcmp(gsel, f->gpuv[i]) : def;
			int gicon = !strcmp(f->gpuv[i], "sw") ? G_JOBS : G_LIMITS;
			const char *val = on && def ? "Selected · Usual" : on ? "Selected" : def ? "Usual" : "";
			Row *r = add_row(a, R_ITEM, P_GPU, i, gicon, fe_gpu_words(f->gpuv[i]), val,
					 def ? "Graphics driver · The usual choice for this console and computer."
					     : "Graphics driver · Change only if needed.");
			r->on = on;
			r->en = !building(a);
			r->tag = def ? 2 : 0;
		}
	}

	/* console-specific files and options */
	fe_mo_refresh(f, m, mode, kit);
	int mbit = mopts_mode_bit(mode), needed, shown = fe_opts_shown(f, mode, &needed);
	if (f->mostate == 0)
		add_row(a, R_INFO, 0, 0, G_WRENCH, "Console options", "Reading...",
			"Reading options from this console's description.");
	else if (f->mostate == 2)
		add_row(a, R_INFO, 0, 0, G_WRENCH, "Console options", "Unavailable", f->moerr);
	else if (!shown)
		add_row(a, R_INFO, 0, 0, G_CHECK, "Console options", "None needed",
			"This console needs no extra files or options.");
	for (int pass = 0; f->mostate == 1 && pass < 2; pass++)
		for (int i = 0; i < f->mo.n; i++) {
			const MOpt *o = &f->mo.v[i];
			int need = (o->needs & mbit) != 0;
			if (o->kind == MO_OTHER || (o->needs && !need) || need != (pass == 0))
				continue;
			char key[160];
			snprintf(key, sizeof key, "opt.%s.%s.%s", fe_owner(f), mode, o->name);
			const char *val = fe_conf_get(f, key);
			if (o->kind == MO_FLAG) {
				int e = editing(a, ED_ROW, P_FLAG, i), on = e ? a->ed_val : val != NULL;
				Row *r = add_row(a, R_ITEM, P_FLAG, i, opt_glyph(o), o->what,
						 e ? (on ? "< On >" : "< Off >") : on ? "On" : "Off", o->name);
				r->on = val != NULL;
			} else {
				int pick = mopts_path_pick(o);
				const char *base = val ? strrchr(val, '/') : NULL;
				const char *disp = val ? (base ? base + 1 : val) : (need ? "Needed" : "Not chosen");
				Row *r = add_row(a, R_ITEM, P_PATH, i, pick == MO_PICK_DIR ? G_FOLDER : G_FILE, o->what,
						 disp, o->name);
				r->tag = need ? 1 : 0;
				r->on = val != NULL;
				if (pick == MO_PICK_EITHER)
					add_row(a, R_ITEM, P_PATH_DIR, i, G_FOLDER, "Choose folder instead", "", o->name);
				if (val)
					add_row(a, R_ITEM, P_CLEAR, i, G_TRASH, "Clear chosen path", "", o->name);
			}
		}

	/* the RAM and the cards, then the disks: each chosen image with its overlay; a machine with disks also starts
	   with no game */
	mem_dev_rows(a);
	int disks = 0;
	for (int i = 0; f->mostate == 1 && i < f->mo.n; i++) {
		const MOpt *o = &f->mo.v[i];
		if (o->shape != MO_SHAPE_DISKS || (o->needs && !(o->needs & mbit)))
			continue;
		if (!disks++ && kit && !mine)
			add_row(a, R_ITEM, P_BOOT, 0, G_GAMES, "Start it", "Its disks",
				"Start the machine with no game: it boots from its own disks.")
				->en = !f->r.pid;
		disk_rows(a, i);
	}

	/* the user's own machine: this one's choices saved under a name of its own, or that one taken out */
	if (!f->owner[0])
		add_row(a, R_ITEM, P_MINE_SAVE, 0, G_BOX, "Save as my own machine", "",
			"A copy of these choices (memory, disks, cards, files) as a machine of your own, under this one.");
	else
		add_row(a, R_ITEM, P_MINE_DEL, 0, G_TRASH, "Remove my machine", "",
			"Its choices go. Its disks' images and their files stay.");

	/* console details */
	add_row(a, R_INFO, 0, 0, mode_glyph(mode), "Accuracy", fe_mode_title(mode), fe_mode_relaxations(mode));
	snprintf(v, sizeof v, "%s (%s mode)", m->name, mode);
	add_row(a, R_INFO, 0, 0, G_INFO, "Short name", v, "Machine identifier and active emulation mode.");
	const char *kn = fe_kit_name(f, m, mode);
	add_row(a, R_INFO, 0, 0, G_FILE, "Emulator file", kn[0] ? kn : "(not known)",
		"Output executable name for this console and mode.");
	default_out(f->src, m->name, mode, v, sizeof v);
	const char *bf = strrchr(v, '/');
	add_row(a, R_INFO, 0, 0, G_FOLDER, "Build folder", bf ? bf + 1 : v, v);
	sync_psel(a);
}

/* ---- built-in folder and file browser (PN_BROWSE) ---- */

static int ascii_icmp(const char *a, const char *b)
{
	const unsigned char *p = (const unsigned char *)a, *q = (const unsigned char *)b;
	while (*p && *q) {
		int ca = tolower(*p), cb = tolower(*q);
		if (ca != cb)
			return ca - cb;
		p++, q++;
	}
	if (*p || *q)
		return *p - *q;
	return strcmp(a, b);
}

static int br_cmp(const void *pa, const void *pb)
{
	const BrEntry *a = pa, *b = pb;
	if (a->is_dir != b->is_dir)
		return b->is_dir - a->is_dir;
	return ascii_icmp(a->name, b->name);
}

static void br_join(const char *dir, const char *name, char *out, size_t size)
{
	size_t len = strlen(dir);
	int need_sep = len > 0 && !path_sep(dir[len - 1], GUI_PATH_DOS);
	snprintf(out, size, "%s%s%s", dir, need_sep ? "/" : "", name);
}

static int br_parent(const char *dir, char *out, size_t size)
{
	size_t root = path_root(dir, GUI_PATH_DOS), parent = 0, name = 0;
	size_t end = path_split(dir, GUI_PATH_DOS, &parent, &name);
	if (end <= root)
		return 0;
	if (parent == 0)
		parent = root;
	if (parent >= size)
		parent = size - 1;
	memcpy(out, dir, parent);
	out[parent] = 0;
	return 1;
}

static void br_fmt_size(long long sz, char *out, size_t size)
{
	if (sz >= 1024LL * 1024 * 1024)
		snprintf(out, size, "%.1f GB", (double)sz / (1024.0 * 1024.0 * 1024.0));
	else if (sz >= 1024LL * 1024)
		snprintf(out, size, "%.1f MB", (double)sz / (1024.0 * 1024.0));
	else if (sz >= 1024)
		snprintf(out, size, "%.0f KB", (double)sz / 1024.0);
	else
		snprintf(out, size, "%lld B", sz);
}

static void browse_read(App *a, const char *dir)
{
	char norm[PATH_MAX];
	snprintf(norm, sizeof norm, "%s", dir && dir[0] ? dir : "/");
	size_t root = path_root(norm, GUI_PATH_DOS), len = strlen(norm);
	while (len > root && path_sep(norm[len - 1], GUI_PATH_DOS))
		norm[--len] = 0;
	snprintf(a->br_dir, sizeof a->br_dir, "%s", norm);
	free(a->br_ent);
	a->br_ent = NULL;
	a->br_nent = a->br_ngames = a->br_nfiles = 0;
	a->br_err[0] = 0;
	a->br_perm = xp_storage_perm_needed(a->br_dir);
	a->br_nplace = xp_browse_places(a->br_places, a->br_place_lbl, 4);
	DIR *d = opendir(a->br_dir);
	if (!d) {
		snprintf(a->br_err, sizeof a->br_err, "%s", strerror(errno));
		return;
	}
	int cap = 0;
	for (struct dirent *e; (e = readdir(d));) {
		if (e->d_name[0] == '.')
			continue;
		char full[PATH_MAX];
		br_join(a->br_dir, e->d_name, full, sizeof full);
		struct stat st;
		if (stat(full, &st) != 0)
			continue;
		int is_dir = S_ISDIR(st.st_mode);
		int is_reg = S_ISREG(st.st_mode);
		if (!is_dir && !is_reg)
			continue;
		if (is_reg) {
			a->br_nfiles++;
			if (game_ext(e->d_name))
				a->br_ngames++;
			if (a->br_folder)
				continue;
		}
		if (a->br_nent >= 8192)
			continue;
		if (a->br_nent == cap) {
			int ncap = cap ? cap * 2 : 64;
			BrEntry *ne = realloc(a->br_ent, (size_t)ncap * sizeof *ne);
			if (!ne)
				break;
			a->br_ent = ne, cap = ncap;
		}
		BrEntry *ent = &a->br_ent[a->br_nent++];
		snprintf(ent->name, sizeof ent->name, "%s", e->d_name);
		ent->is_dir = is_dir;
		ent->size = is_reg ? (long long)st.st_size : 0;
	}
	closedir(d);
	if (a->br_nent > 1)
		qsort(a->br_ent, (size_t)a->br_nent, sizeof *a->br_ent, br_cmp);
}

static int br_is_dir(const char *p)
{
	struct stat st;
	return p && p[0] && stat(p, &st) == 0 && S_ISDIR(st.st_mode);
}

static void browse_start_dir(const Fe *f, char *out, size_t size)
{
	out[0] = 0;
	if (f->pick_key[0]) {
		const char *cur = fe_conf_get(f, f->pick_key);
		if (cur && cur[0]) {
			if (br_is_dir(cur))
				snprintf(out, size, "%s", cur);
			else {
				char par[PATH_MAX];
				if (br_parent(cur, par, sizeof par) && br_is_dir(par))
					snprintf(out, size, "%s", par);
			}
		}
	}
	if (!out[0] && f->games[0] && br_is_dir(f->games))
		snprintf(out, size, "%s", f->games);
	if (!out[0])
		xp_browse_home(out, size);
	while (out[0] && !br_is_dir(out)) {
		char par[PATH_MAX];
		if (!br_parent(out, par, sizeof par)) {
			snprintf(out, size, "/");
			break;
		}
		snprintf(out, size, "%s", par);
	}
	if (!out[0])
		snprintf(out, size, "/");
}

static void open_panel(App *a, int p, int arg);

static void browse_open(App *a, int folder)
{
	if (a->panel != PN_BROWSE) {
		a->br_prev_panel = a->panel;
		a->br_prev_for = a->panel_for;
	}
	a->br_folder = folder;
	char start[PATH_MAX];
	browse_start_dir(&a->f, start, sizeof start);
	browse_read(a, start);
	open_panel(a, PN_BROWSE, 0);
}

static void browse_finish(App *a, int chosen_ok, const char *chosen_path)
{
	int prev = a->br_prev_panel, pfor = a->br_prev_for;
	a->br_prev_panel = PN_NONE, a->br_prev_for = 0;
	a->panel = prev, a->panel_for = pfor;
	a->ed = ED_NONE;
	if (prev == PN_NONE)
		a->f.owner[0] = 0;
	fe_picked(&a->f, chosen_ok ? 1 : 2, chosen_ok ? chosen_path : "");
	if (a->panel != PN_NONE) {
		a->psel = -1, a->psel_act = 0, a->psel_arg = 0;
		a->tw_row.on = 0;
		make_rows(a);
		a->ppos = a->psel < 0 ? 0 : a->psel;
	}
	a->focus_t = a->t;
	clamp_sel(a);
}

static void start_pick(App *a, int folder)
{
	a->br_folder = folder;
	if (a->picker == PK_BUILTIN || (a->picker == PK_AUTO && !xp_has_native_pick()))
		browse_open(a, folder);
	else
		xp_pick(&a->f, a->v, folder);
}

/* ---- the actions ---- */

static void open_panel(App *a, int p, int arg)
{
	a->panel = p, a->panel_for = arg, a->psel = -1, a->psel_act = 0, a->psel_arg = 0;
	a->tw_row.on = 0;
	a->focus_t = a->t;
	a->logback = 0;
	make_rows(a);
	a->ppos = a->psel < 0 ? 0 : a->psel;
}

static void close_panel(App *a)
{
	if (a->panel == PN_BROWSE) {
		browse_finish(a, 0, "");
		return;
	}
	a->panel = PN_NONE;
	a->ed = ED_NONE;
	a->f.owner[0] = 0; /* a user's own machine is shown only in its panel */
	a->focus_t = a->t;
}

static void open_dialog(App *a, int d) { a->dlg = d, a->dsel = 0; }

static void go_cat(App *a, int c)
{
	a->cat = c < 0 ? 0 : c >= a->ncat ? a->ncat - 1 : c;
	if (a->panel == PN_BROWSE)
		a->br_prev_panel = PN_NONE;
	close_panel(a);
}

/* to the first category of KIND (C_CONSOLES: the first group) */
static void go_kind(App *a, int kind)
{
	int p = cat_of(a, kind, -1);
	if (p >= 0)
		go_cat(a, p);
}

/* the category of machine I's group, its item chosen (all shown, when it is not listed now), its list open */
static void open_console(App *a, int i)
{
	int p = cat_of(a, C_CONSOLES, a->f.ngroups ? a->f.machs[i].group : -1);
	if (p < 0)
		return;
	go_cat(a, p);
	if (!fe_listed(&a->f, i, a->all))
		a->all = 1;
	make_items(a, p);
	for (int k = 0; k < a->nitems; k++)
		if (a->items[k].act == A_CONSOLE && a->items[k].arg == i)
			a->isel[p] = k;
	open_panel(a, PN_CONSOLE, i);
}

/* ---- a setting changed: ENTER starts it, Left and Right change the value, ENTER keeps it, ESC drops it ---- */

static void ed_start(App *a, int ed, int act, int arg, int val)
{
	a->ed = ed, a->ed_act = act, a->ed_arg = arg, a->ed_val = val;
	a->focus_t = a->t;
}

/* the hidden categories of the draft (Look): ID put in (ON 0) or taken out of hide_draft */
static void hide_set(App *a, const char *id, int shown)
{
	char out[sizeof a->hide_draft] = "";
	size_t n = 0;
	for (int i = 0; i < a->nall; i++) {
		const char *c = a->allcats[i].id;
		int h = !strcmp(c, id) ? !shown : in_list(a->hide_draft, c);
		if (h)
			n += (size_t)snprintf(out + n, n < sizeof out ? sizeof out - n : 0, "%s%s", n ? "," : "", c);
	}
	snprintf(a->hide_draft, sizeof a->hide_draft, "%s", out);
}

/* the value D steps on: Jobs at once from 1 to 256, the colours and the background round, an on-off setting
   round; a category shown or hidden in the draft (never Settings) */
static void ed_step(App *a, int d)
{
	/* the next value is the Lisp's (ui/edit.lisp, ed-next): Jobs and the Memory's place stop at their ends, the
	   colours and the background go round, an on-off value turns on an odd step */
	if (a->ed_act == A_JOBS) {
		a->ed_val = gui_ed_next(GUI_ED_CLAMP, a->ed_val, d, 1, 256);
	} else if (a->ed_act == A_CC) {
		a->ed_val = gui_ed_next(GUI_ED_ROUND, a->ed_val, d, 0, CC_N - 1);
	} else if (a->ed_act == A_RSCALE) {
		a->ed_val = gui_ed_next(GUI_ED_ROUND, a->ed_val, d, 0, NRSEL - 1);
	} else if (a->ed_act == A_PICKER) {
		a->ed_val = gui_ed_next(GUI_ED_ROUND, a->ed_val, d, 0, NPICKER - 1);
	} else if (a->ed_act == P_MEM) {
		int sz[MAXMEM], ns = mem_sizes(&a->f.mo.v[a->ed_arg], sz);
		a->ed_val = gui_ed_next(GUI_ED_CLAMP, a->ed_val, d, 0, ns - 1);
	} else if (a->ed_act == P_THEME || a->ed_act == P_BG) {
		a->ed_val = gui_ed_next(GUI_ED_ROUND, a->ed_val, d, 0, (a->ed_act == P_THEME ? NTHEME : NBG) - 1);
	} else if (a->ed_act == P_CAT) {
		/* Settings is never hidden */
		if (a->ed_arg < a->nall && a->allcats[a->ed_arg].kind != C_SETTINGS) {
			int v = gui_ed_next(GUI_ED_TOGGLE, a->ed_val, d, 0, 1);
			if (v != a->ed_val)
				hide_set(a, a->allcats[a->ed_arg].id, a->ed_val = v);
		}
	} else {
		a->ed_val = gui_ed_next(GUI_ED_TOGGLE, a->ed_val, d, 0, 1);
	}
}

/* Look: the category being changed moved D places in the draft of ui.order */
static void ed_move(App *a, int d)
{
	int i = a->ed_arg, j = i + d;
	if (a->ed_act != P_CAT || j < 0 || j >= a->nall)
		return;
	Cat t = a->allcats[i];
	a->allcats[i] = a->allcats[j], a->allcats[j] = t;
	size_t n = 0;
	a->ord_draft[0] = 0;
	for (int k = 0; k < a->nall; k++)
		n += (size_t)snprintf(a->ord_draft + n, n < sizeof a->ord_draft ? sizeof a->ord_draft - n : 0, "%s%s",
				      k ? "," : "", a->allcats[k].id);
	a->ed_arg = j, a->psel_act = P_CAT, a->psel_arg = j, a->psel = -1;
}

static void ed_keep(App *a)
{
	Fe *f = &a->f;
	char v[16];
	if (a->ed == ED_ITEM && a->ed_act == A_JOBS) {
		f->jobs = a->ed_val;
		snprintf(v, sizeof v, "%d", f->jobs);
		fe_conf_put(f, "jobs", v);
	} else if (a->ed == ED_ITEM && a->ed_act == A_RSCALE) {
		a->rsel = a->ed_val;
		fe_conf_put(f, "ui.rscale", a->rsel == RS_AUTO ? NULL : rs_key[a->rsel]);
		if (!a->shot)
			apply_rs(a);
	} else if (a->ed == ED_ITEM && a->ed_act == A_PICKER) {
		a->picker = a->ed_val;
		fe_conf_put(f, "ui.picker", a->picker == PK_AUTO ? NULL : picker_key[a->picker]);
	} else if (a->ed == ED_ITEM && a->ed_act == A_VK) {
		f->vkdev = a->ed_val;
		fe_conf_put(f, "vk", f->vkdev ? "device" : NULL);
	} else if (a->ed == ED_ITEM && a->ed_act == A_CC) {
		f->cc = a->ed_val;
		fe_conf_put(f, "cc", fe_cc_key(f->cc));
	} else if (a->ed == ED_ROW && a->ed_act == P_FLAG && f->cur >= 0 && a->ed_arg < f->mo.n) {
		char key[160];
		snprintf(key, sizeof key, "opt.%s.%s.%s", fe_owner(f), cur_mode(a), f->mo.v[a->ed_arg].name);
		fe_conf_put(f, key, a->ed_val ? "1" : NULL);
	} else if (a->ed == ED_ROW && a->ed_act == P_MEM && f->cur >= 0 && a->ed_arg < f->mo.n) {
		char key[160], n[16];
		int sz[MAXMEM], ns = mem_sizes(&f->mo.v[a->ed_arg], sz);
		snprintf(key, sizeof key, "opt.%s.%s.%s", fe_owner(f), cur_mode(a), f->mo.v[a->ed_arg].name);
		snprintf(n, sizeof n, "%d", sz[a->ed_val < ns ? a->ed_val : 0]);
		fe_conf_put(f, key, a->ed_val ? n : NULL);
	} else if (a->ed == ED_ROW && a->ed_act == P_DEV && f->cur >= 0 && a->ed_arg / 32 < f->mo.n) {
		const MOpt *o = &f->mo.v[a->ed_arg / 32];
		char key[200];
		snprintf(key, sizeof key, "opt.%s.%s.%s#%s", fe_owner(f), cur_mode(a), o->name,
			 o->drv[a->ed_arg % 32].name);
		fe_conf_put(f, key, a->ed_val ? o->drv[a->ed_arg % 32].name : NULL);
	} else if (a->ed == ED_ROW && a->ed_act == P_THEME) {
		a->theme = a->ed_val;
		fe_conf_put(f, "ui.theme", a->theme ? themes[a->theme].name : NULL);
	} else if (a->ed == ED_ROW && a->ed_act == P_BG) {
		a->bg = a->ed_val;
		fe_conf_put(f, "ui.bg", a->bg ? bg_key[a->bg] : NULL);
	} else if (a->ed == ED_ROW && a->ed_act == P_CAT) {
		fe_conf_put(f, "ui.order", a->ord_draft);
		fe_conf_put(f, "ui.hide", a->hide_draft);
	}
	a->ed = ED_NONE;
	a->ord_draft[0] = a->hide_draft[0] = 0;
	make_cats(a);
}

static void ed_drop(App *a)
{
	a->ed = ED_NONE;
	a->ord_draft[0] = a->hide_draft[0] = 0;
	make_cats(a);
}

static int look_theme(const App *a) { return a->ed == ED_ROW && a->ed_act == P_THEME ? a->ed_val : a->theme; }
static int look_bg(const App *a) { return a->ed == ED_ROW && a->ed_act == P_BG ? a->ed_val : a->bg; }

/* the look of the configuration: ui.theme (a theme's name), ui.bg (wave, gradient or flat) */
static void look_load(App *a)
{
	const char *t = fe_conf_get(&a->f, "ui.theme"), *b = fe_conf_get(&a->f, "ui.bg");
	a->theme = a->bg = 0;
	for (int i = 0; t && i < NTHEME; i++)
		if (!strcmp(t, themes[i].name))
			a->theme = i;
	for (int i = 0; b && i < NBG; i++)
		if (!strcmp(b, bg_key[i]))
			a->bg = i;
	const char *r = fe_conf_get(&a->f, "ui.rscale");
	a->rsel = RS_AUTO;
	for (int i = 0; r && i < NRSEL; i++)
		if (!strcmp(r, rs_key[i]))
			a->rsel = i;
	const char *pk = fe_conf_get(&a->f, "ui.picker");
	a->picker = PK_AUTO;
	for (int i = 0; pk && i < NPICKER; i++)
		if (!strcmp(pk, picker_key[i]))
			a->picker = i;
}

static void act_item(App *a, const Item *it)
{
	Fe *f = &a->f;
	switch (it->act) {
	case A_PICK_GAMES:
		f->pick_key[0] = 0;
		f->pick_add = 1;
		start_pick(a, 1);
		break;
	case A_FOLDERS:
		open_panel(a, PN_FOLDERS, 0);
		break;
	case A_LOOK:
		open_panel(a, PN_LOOK, 0);
		break;
	case A_GAME:
		f->gsel = it->arg;
		open_panel(a, PN_PLAY, it->arg);
		break;
	case A_STOP_GAME:
		if (f->r.pid)
			child_kill(f->r.pid);
		break;
	case A_CONSOLE:
		fe_choose(f, it->arg);
		open_panel(a, PN_CONSOLE, it->arg);
		break;
	case A_MINE: {
		char k[64];
		snprintf(k, sizeof k, "mine.%d", it->arg);
		const char *base = fe_conf_get(f, k);
		for (int i = 0; base && i < f->nmach; i++)
			if (!strcmp(f->machs[i].name, base)) {
				fe_choose(f, i);
				open_panel(a, PN_CONSOLE, i);
				snprintf(f->owner, sizeof f->owner, "%s~%d", base, it->arg);
				a->mine = it->arg;
				make_rows(a);
			}
		break;
	}
	case A_ALLCONS:
		a->all = !a->all;
		break;
	case A_TO_CONSOLES:
		go_kind(a, C_CONSOLES);
		break;
	case A_LOG:
		open_panel(a, PN_LOG, 0);
		break;
	case A_BUILD_STOP:
		fe_build_stop(f);
		break;
	case A_BUILD_AGAIN:
		fe_choose_name(f, f->machs[f->bmach].name, f->bmode);
		fe_build_start(f);
		break;
	case A_LOG_CLEAR:
		fe_log_clear(f);
		break;
	case A_JOBS:
		ed_start(a, ED_ITEM, A_JOBS, 0, f->jobs);
		break;
	case A_VK:
		ed_start(a, ED_ITEM, A_VK, 0, f->vkdev);
		break;
	case A_CC:
		ed_start(a, ED_ITEM, A_CC, 0, f->cc);
		break;
	case A_RSCALE:
		ed_start(a, ED_ITEM, A_RSCALE, 0, a->rsel);
		break;
	case A_PICKER:
		ed_start(a, ED_ITEM, A_PICKER, 0, a->picker);
		break;
	case A_BRANCH:
		open_panel(a, PN_BRANCH, 0);
		if (f->br_state != BR_LISTED && !f->s.pid)
			fe_branches_start(f);
		break;
	case A_SYNC:
		if (f->s.pid)
			fe_sync_stop(f);
		else if (xspe_sync_supported())
			fe_sync_start(f, "ensure");
		else
			f->say(f->ui, "Built without libgit2; update src/ manually with git.", FE_SAY_SYNC);
		break;
	case A_QUIT:
		open_dialog(a, DL_QUIT);
		break;
	}
}

static void act_row(App *a, const Row *r)
{
	Fe *f = &a->f;
	if (r->kind != R_ITEM || !r->en)
		return;
	const MachInfo *m = f->cur >= 0 ? &f->machs[f->cur] : NULL;
	char key[160];
	switch (r->act) {
	case A_TO_CONSOLES:
		go_kind(a, C_CONSOLES);
		break;
	case P_BRANCHES_AGAIN:
		fe_branches_start(f);
		break;
	case P_BRANCH:
		if (r->arg < 0 || r->arg >= f->nbr || !fe_branch_set(f, f->branches[r->arg]))
			break;
		close_panel(a);
		if (f->s.pid) {
			f->say(f->ui, "The sources are being updated: Update takes the new branch after.", FE_SAY_SYNC);
		} else {
			snprintf(key, sizeof key, "Branch %.100s: taking its last commit into src/.", f->sync_branch);
			f->say(f->ui, key, FE_SAY_SYNC);
			fe_sync_start(f, "ensure");
		}
		break;
	case P_PLAY: {
		char t[128];
		fe_title(&f->machs[r->arg], t, sizeof t);
		close_panel(a);
		fe_game_start(f, a->panel_for, fe_kit_for(f, f->machs[r->arg].name, NULL), t);
		break;
	}
	case P_MAKE:
		fe_build_start(f);
		go_kind(a, C_MAKE);
		break;
	case P_PROGRESS:
		go_kind(a, C_MAKE);
		break;
	case P_TOGAMES:
		go_kind(a, C_GAMES);
		break;
	case P_GDIR:
		a->dlg_arg = r->arg;
		open_dialog(a, DL_GDIR);
		break;
	case P_DISK:
		a->dlg_arg = r->arg;
		open_dialog(a, DL_DISK);
		break;
	case P_DISK_ADD: {
		disk_key(a, &f->mo.v[DISK_OPT(r->arg)], DISK_K(r->arg), 0, key, sizeof key);
		snprintf(f->pick_key, sizeof f->pick_key, "%s", key);
		f->need_go = 0;
		start_pick(a, 0);
		break;
	}
	case P_BOOT: {
		char t[128];
		snprintf(t, sizeof t, "%.120s", a->ptitle);
		fe_game_start(f, -1, fe_kit_for(f, m->name, cur_mode(a)), t); /* before the panel and its owner go */
		close_panel(a);
		break;
	}
	case P_MINE_SAVE: {
		char t[160];
		fe_title(m, t, sizeof t);
		int n = fe_mine_save(f, f->cur, "");
		char nk[64], name[180];
		snprintf(nk, sizeof nk, "mine.%d.name", n);
		snprintf(name, sizeof name, n > 1 ? "My %.120s %d" : "My %.120s", t, n);
		fe_conf_put(f, nk, name);
		snprintf(f->owner, sizeof f->owner, "%s~%d", m->name, n);
		a->mine = n;
		char said[256];
		snprintf(said, sizeof said, "Saved as %.100s, under %.100s.", name, t);
		say(a, said, 0);
		a->psel = -1, a->psel_act = 0;
		break;
	}
	case P_MINE_DEL: {
		char said[256];
		snprintf(said, sizeof said, "%s removed.", a->ptitle);
		fe_mine_remove(f, a->mine);
		close_panel(a);
		say(a, said, 0);
		break;
	}
	case P_THEME:
		ed_start(a, ED_ROW, P_THEME, 0, a->theme);
		break;
	case P_MEM: {
		/* the edit starts at the size chosen (its place in the list) */
		int sz[MAXMEM], ns = mem_sizes(&f->mo.v[r->arg], sz), at = 0;
		for (int k = 1; k < ns; k++)
			if (sz[k] == a->mem_mib)
				at = k;
		ed_start(a, ED_ROW, P_MEM, r->arg, at);
		break;
	}
	case P_DEV:
		ed_start(a, ED_ROW, P_DEV, r->arg, r->on);
		break;
	case P_BG:
		ed_start(a, ED_ROW, P_BG, 0, a->bg);
		break;
	case P_CAT: {
		/* the drafts start as the bar is now */
		size_t n = 0, m = 0;
		a->ord_draft[0] = a->hide_draft[0] = 0;
		for (int k = 0; k < a->nall; k++) {
			n += (size_t)snprintf(a->ord_draft + n, n < sizeof a->ord_draft ? sizeof a->ord_draft - n : 0,
					      "%s%s", k ? "," : "", a->allcats[k].id);
			if (a->allcats[k].hidden)
				m += (size_t)snprintf(a->hide_draft + m, m < sizeof a->hide_draft ? sizeof a->hide_draft - m : 0,
						      "%s%s", m ? "," : "", a->allcats[k].id);
		}
		ed_start(a, ED_ROW, P_CAT, r->arg, !a->allcats[r->arg].hidden);
		break;
	}
	case P_GDIR_ADD:
		f->pick_key[0] = 0;
		f->pick_add = 1;
		start_pick(a, 1);
		break;
	case P_BR_USE: {
		char chosen[PATH_MAX];
		snprintf(chosen, sizeof chosen, "%s", a->br_dir);
		browse_finish(a, 1, chosen);
		break;
	}
	case P_BR_UP: {
		char par[PATH_MAX];
		if (br_parent(a->br_dir, par, sizeof par)) {
			browse_read(a, par);
			a->psel = -1, a->psel_act = 0, a->psel_arg = 0;
			make_rows(a);
			a->ppos = a->psel < 0 ? 0 : a->psel;
		}
		break;
	}
	case P_BR_DIR:
		if (r->arg >= 0 && r->arg < a->br_nent && a->br_ent[r->arg].is_dir) {
			char next[PATH_MAX];
			br_join(a->br_dir, a->br_ent[r->arg].name, next, sizeof next);
			browse_read(a, next);
			a->psel = -1, a->psel_act = 0, a->psel_arg = 0;
			make_rows(a);
			a->ppos = a->psel < 0 ? 0 : a->psel;
		}
		break;
	case P_BR_FILE:
		if (r->arg >= 0 && r->arg < a->br_nent && !a->br_ent[r->arg].is_dir) {
			char chosen[PATH_MAX];
			br_join(a->br_dir, a->br_ent[r->arg].name, chosen, sizeof chosen);
			browse_finish(a, 1, chosen);
		}
		break;
	case P_BR_PLACE:
		if (r->arg >= 0 && r->arg < a->br_nplace) {
			char next[PATH_MAX];
			snprintf(next, sizeof next, "%s", a->br_places[r->arg]);
			browse_read(a, next);
			a->psel = -1, a->psel_act = 0, a->psel_arg = 0;
			make_rows(a);
			a->ppos = a->psel < 0 ? 0 : a->psel;
		}
		break;
	case P_BR_PERM:
		if (xp_storage_perm_open())
			say(a, "Allow access in Settings, then return to xspe.", 0);
		else
			say(a, "Open Android Settings -> Apps -> xspe -> All files access.", 0);
		break;
	case P_MODE:
		f->modei = r->arg;
		f->kitname[0] = 0;
		break;
	case P_GPU: {
		char gk[64];
		snprintf(gk, sizeof gk, "gpu.%s", m->name);
		fe_conf_put(f, gk, !strcmp(f->gpuv[r->arg], f->gpudef) ? NULL : f->gpuv[r->arg]);
		break;
	}
	case P_FLAG:
	case P_PATH:
	case P_PATH_DIR:
	case P_CLEAR: {
		const MOpt *o = &f->mo.v[r->arg];
		snprintf(key, sizeof key, "opt.%s.%s.%s", fe_owner(f), cur_mode(a), o->name);
		if (r->act == P_FLAG)
			ed_start(a, ED_ROW, P_FLAG, r->arg, r->on);
		else if (r->act == P_CLEAR)
			fe_conf_put(f, key, NULL);
		else if (r->act == P_PATH_DIR) {
			snprintf(f->pick_key, sizeof f->pick_key, "%s", key);
			f->need_go = 0;
			start_pick(a, 1);
		} else {
			snprintf(f->pick_key, sizeof f->pick_key, "%s", key);
			f->need_go = 0;
			start_pick(a, mopts_path_pick(o) == MO_PICK_DIR);
		}
		break;
	}
	}
}

static int dlg_buttons(const App *a, const char **b)
{
	switch (a->dlg) {
	case DL_QUIT:
		b[0] = "Quit", b[1] = "Stay";
		return 2;
	case DL_NEED:
		if (fe_need_pick_mode(&a->f) == MO_PICK_EITHER) {
			b[0] = "Choose file";
			b[1] = "Choose folder";
			b[2] = "Console settings";
			b[3] = "Cancel";
			return 4;
		}
		b[0] = fe_need_is_dir(&a->f) ? "Choose folder" : "Choose file";
		b[1] = "Console settings";
		b[2] = "Cancel";
		return 3;
	case DL_SYNC:
		b[0] = "Download", b[1] = "Later";
		return 2;
	case DL_MSG:
		b[0] = "OK";
		return 1;
	case DL_GDIR:
		b[0] = "Move up", b[1] = "Move down", b[2] = "Remove", b[3] = "Cancel";
		return 4;
	case DL_DISK:
		return disk_buttons((App *)a, b);
	}
	return 0;
}

static void dlg_press(App *a, int i)
{
	Fe *f = &a->f;
	if (a->dlg == DL_QUIT && i == 0)
		a->quit = 1;
	if (a->dlg == DL_NEED) {
		int pick = fe_need_pick_mode(f);
		int settings_i = pick == MO_PICK_EITHER ? 2 : 1;
		if (i == 0) {
			snprintf(f->pick_key, sizeof f->pick_key, "%s", f->need_key);
			f->need_go = 1;
			start_pick(a, pick == MO_PICK_DIR);
		} else if (pick == MO_PICK_EITHER && i == 1) {
			snprintf(f->pick_key, sizeof f->pick_key, "%s", f->need_key);
			f->need_go = 1;
			start_pick(a, 1);
		} else if (i == settings_i) {
			f->need_go = 0;
			if (fe_need_open_console(f) && f->cur >= 0)
				open_console(a, f->cur);
		} else {
			f->need_go = 0;
		}
	}
	if (a->dlg == DL_SYNC && i == 0)
		fe_sync_start(f, "ensure");
	if (a->dlg == DL_DISK && i >= 0 && i < 6) {
		const char *b[8];
		disk_buttons(a, b);
		int db = a->dbtn[i];
		a->dlg = DL_NONE;
		disk_press(a, db);
		return;
	}
	if (a->dlg == DL_GDIR && i < 3) {
		int k = a->dlg_arg;
		if (i == 2)
			fe_gdir_remove(f, k);
		else
			fe_gdir_move(f, k, i == 0 ? -1 : 1);
		/* the choice follows the folder that moved */
		a->psel_act = i == 2 ? 0 : P_GDIR;
		a->psel_arg = i == 0 ? (k > 0 ? k - 1 : k) : i == 1 ? (k + 1 < f->ngdir ? k + 1 : k) : 0;
		a->psel = i == 2 ? (k < f->ngdir ? k : f->ngdir) : -1;
		make_rows(a);
		clamp_sel(a);
	}
	a->dlg = DL_NONE;
}

/* ---- the layout: RetroArch's legacy XMB ([RETROARCH] xmb_layout_ps3 and xmb_layout_psp) ---- */

typedef struct {
	double sf;
	double icon, sh, sv, top, left;
	double label_left, setting_left;
	double above, active, under;
	int font, font2, font3;
	double shadow;
	double cx, cy;
	Rect safe;
	int hdr_h, ftr_h;
} Lay;

static Lay layout(const App *a)
{
	Lay l;
	l.safe = xp_safe_area(a->v);
	int ps3 = l.safe.w >= l.safe.h;
	/* l.safe is already in canvas pixels (physical pixels on Android/iOS): scale from the
	   bounding 16:9 / 9:16 reference box rather than multiplying again by display scale. */
	l.sf = ps3 ? xmin(l.safe.w / 1920.0, l.safe.h / 1080.0)
		   : xmin(l.safe.w / 1080.0, l.safe.h / 1920.0);
	if (l.sf < 0.42)
		l.sf = 0.42;
	if (a->scale_override > 0)
		l.sf *= a->scale_override;
	l.icon = (ps3 ? 128 : 112) * l.sf;
	l.sh = (ps3 ? 192 : 185) * l.sf;
	l.sv = (ps3 ? 64 : 82) * l.sf;
	l.top = l.safe.y + (256 + 16) * l.sf;
	l.left = l.safe.x + (ps3 ? 336 : 56) * l.sf;
	l.label_left = (ps3 ? 85 : 76) * l.sf;
	l.setting_left = (ps3 ? 670 : 540) * l.sf;
	l.above = -1, l.active = ps3 ? 3 : 2, l.under = ps3 ? 5 : 3;
	/* the letters' least sizes: of the display's scale (base_scale), in the canvas's dots (times the render scale,
	   as scale is), so that a smaller canvas keeps the same layout */
	int hi = a->base_scale > 1.25;
	l.font = (int)xmax((ps3 ? 32 : 30) * l.sf, ps3 ? (hi ? S(a, 14) : 13 * a->rs) : S(a, 15));
	l.font2 = (int)xmax((ps3 ? 21 : 22) * l.sf, ps3 ? (hi ? S(a, 11) : 11 * a->rs) : S(a, 12));
	l.font3 = (int)xmax((ps3 ? 17 : 18) * l.sf, ps3 ? (hi ? S(a, 9) : 10 * a->rs) : S(a, 11));
	if (l.sv < l.font * 1.9)
		l.sv = l.font * 1.9;
	l.shadow = clampd(3 * l.sf, 1, 2);
	if (FLAT) {
		/* the flat look's small screen (MS-DOS's 320x200) with 8x8 letters (bfont.c): the PSP's layout, at the
		   scale where a line of words is 8 dots, and the items above the bar just under the title */
		l.sf = xmin(l.safe.w / 1280.0, l.safe.h / 800.0);
		l.font = l.font2 = l.font3 = 8;
		l.icon = 112 * l.sf;
		l.sh = 185 * l.sf;
		l.left = l.safe.x + 56 * l.sf;
		l.label_left = 76 * l.sf;
		l.setting_left = 540 * l.sf;
		l.sv = xmax(82 * l.sf, ft_line(FT_REG, l.font) * 1.9);
		l.above = -1, l.active = 2, l.under = 3;
		l.shadow = 0;
	}
	l.cx = l.left + l.sh;
	l.cy = l.top;
	l.hdr_h = ft_line(FT_REG, l.font) + (int)xmax(18, 26 * l.sf);
	l.ftr_h = ft_line(FT_REG, l.font3) + (int)xmax(14, 18 * l.sf);
	if (FLAT) {
		l.hdr_h = ft_line(FT_REG, l.font) + 8;
		l.ftr_h = ft_line(FT_REG, l.font3) + 6;
		l.top = l.cy = l.safe.y + l.hdr_h + l.sv * 2;
	}
	return l;
}

static double item_y1(const Lay *l, int d)
{
	if (d < 0)
		return l->top + l->sv * (d + l->above);
	if (d == 0)
		return l->top + l->sv * l->active;
	return l->top + l->sv * (d + l->under);
}

static double item_y(const Lay *l, double d)
{
	double f = floor(d), k = d - f;
	return item_y1(l, (int)f) + (item_y1(l, (int)f + 1) - item_y1(l, (int)f)) * k;
}

/* submenu vertical spacing: keeps the same focal line (d == 0) as the main XMB cross-bar
   while omitting the empty category-ribbon gap above focus so all modes above "Make it" fit cleanly */
static double sub_item_y1(const Lay *l, int d)
{
	if (d < 0)
		return l->top + l->sv * (l->active - 0.8 + d);
	return item_y1(l, d);
}

static double sub_item_y(const Lay *l, double d)
{
	double f = floor(d), k = d - f;
	return sub_item_y1(l, (int)f) + (sub_item_y1(l, (int)f + 1) - sub_item_y1(l, (int)f)) * k;
}

/* ---- the tweens: RetroArch's 166.67 ms out-quad / out-circ easings ---- */

#define XMB_DELAY (166.66667 / 1000.0)
#define XMB_DESC_DELAY 1.25
#define XMB_DESC_FADE 0.25

static double out_quad(double t) { return t <= 0 ? 0 : t >= 1 ? 1 : -t * (t - 2); }
static double out_circ(double t)
{
	double b = clampd(t, 0, 1) - 1;
	return sqrt(1 - b * b);
}

/* delayed description fade: hidden for 1.25 s while browsing, then smoothly fades in over 0.25 s */
static double desc_fade(double hold)
{
	if (hold <= XMB_DESC_DELAY)
		return 0;
	if (FLAT)
		return 1;
	return out_circ((hold - XMB_DESC_DELAY) / XMB_DESC_FADE);
}

static double follow(Tw *w, double cur, double target, double t, double dur, int quad, int *moving)
{
	if (FLAT)
		return (void)w, (void)cur, (void)t, (void)dur, (void)quad, (void)moving, target;
	if (!w->on || target != w->to || cur != w->last)
		w->from = cur, w->to = target, w->t0 = t, w->on = 1;
	double k = (t - w->t0) / dur;
	double v = k >= 1 ? target : w->from + (target - w->from) * (quad ? out_quad(k) : k);
	*moving |= fabs(v - target) > 1e-4;
	if (k >= 1)
		v = target;
	w->last = v;
	return v;
}

/* ---- text and badge helpers ---- */

/* crisp text with translucent black drop shadow (never bright grey on dark surfaces) */
static int text_col(App *a, const Lay *l, int x, int y, int w, const char *s, int face, int px, uint32_t col, int al)
{
	Canvas *c = a->cv;
	if (al <= 0 || w <= 0 || !s || !s[0])
		return 0;
	int o = (int)(l->shadow + 0.5);
	if (!FLAT)
		ft_draw_fit(c, x + o, y + o, w, s, face, px, 0x000000, al * 125 / 255);
	return ft_draw_fit(c, x, y, w, s, face, px, col, al);
}

static int text(App *a, const Lay *l, int x, int y, int w, const char *s, int face, int px, int al)
{
	return text_col(a, l, x, y, w, s, face, px, 0xffffff, al);
}

static int wrap_col(App *a, const Lay *l, int x, int y, int w, const char *s, int face, int px, uint32_t col, int al,
		    int maxlines)
{
	Canvas *c = a->cv;
	if (al <= 0 || w <= 0 || !s || !s[0])
		return 0;
	int o = (int)(l->shadow + 0.5);
	if (!FLAT)
		ft_draw_wrap(c, x + o, y + o, w, s, face, px, 0x000000, al * 125 / 255, maxlines);
	return ft_draw_wrap(c, x, y, w, s, face, px, col, al, maxlines);
}

/* horizontal shift of the parent column when a submenu opens: slides cleanly one XMB step left */
static double panel_shift_x(const Lay *l, double p)
{
	double shift = -xmin(l->sh * 1.15, l->cx - l->safe.x - l->icon * 1.15);
	return shift * out_quad(p);
}

/* ---- main cross-bar drawing ---- */

static void draw_cats(App *a, const Lay *l, int al)
{
	Canvas *c = a->cv;
	double p = a->panelv;
	int ca0 = (int)(al * (1 - out_circ(p)));
	double shx = panel_shift_x(l, p);
	for (int k = 0; k < a->ncat; k++) {
		double d = k - a->catpos, x = l->cx + d * l->sh + a->dragx + shx;
		if (x < -l->sh || x > c->w + l->sh)
			continue;
		double near = 1 - xmin(1, fabs(d));
		double sz = l->icon * (0.5 + 0.5 * near);
		int ca = (int)(ca0 * (0.72 + 0.28 * near));
		/* on landscape keep the open category as a floating breadcrumb; on portrait fade it cleanly */
		if (k == a->cat && p > 0 && !a->narrow)
			ca = (int)(al * (1 - 0.18 * out_circ(p)));
		if (ca <= 0)
			continue;
		int hid = HID(H_CAT, k);
		Rect hr = {(int)(x - l->sh * 0.42), (int)(l->cy - l->icon * 0.52), (int)(l->sh * 0.84), (int)(l->icon * 1.04)};
		if (!a->panel && a->hover_id == hid && k != a->cat)
			ca = al;
		glyph(a, a->cats[k].glyph, x, l->cy, sz * 0.78, 0xffffff, ca);
		if (!a->panel)
			hot(a, hid, hr);
	}
}

static void draw_items(App *a, const Lay *l, int al)
{
	Canvas *c = a->cv;
	int k = (int)floor(a->catpos + 0.5);
	double off = fabs(k - a->catpos);
	if (off > 0.5)
		return;
	int ia = (int)(al * out_circ(1 - off * 2));
	if (k != a->cat)
		make_items(a, k);
	double p = a->panelv, pos = a->itempos[k] - a->dragy / l->sv;
	double x = l->cx + (k - a->catpos) * l->sh + a->dragx + panel_shift_x(l, p);
	int lal = (int)(ia * (1 - out_circ(p)));
	/* clip cleanly below floating header and above bottom margin */
	int top_clip = l->safe.y + l->hdr_h;
	int bot_clip = l->safe.y + l->safe.h - (a->ed || (catk(a, a->cat) == C_SETTINGS && a->isel[a->cat] <= (FLAT ? 2 : 3)) ? l->ftr_h : 12);
	Rect clip = {l->safe.x, top_clip, l->safe.w, bot_clip - top_clip};
	cv_clip(c, clip);
	for (int i = 0; i < a->nitems; i++) {
		double d = i - pos, y = item_y(l, d);
		if (y < clip.y - l->icon || y > clip.y + clip.h + l->icon)
			continue;
		double near = 1 - xmin(1, fabs(d));
		int a1 = (i == a->isel[k] && !a->narrow) ? ia : (int)(ia * (1 - out_circ(p)));
		if (a1 <= 0)
			continue;
		const Item *it = &a->items[i];
		int hid = HID(H_ITEM, i);
		int lx = (int)(x + l->label_left);
		int rpad = (int)xmax(24, 48 * l->sf);
		int rx = l->safe.x + l->safe.w - rpad;
		int hov = !a->panel && lal > 0 && a->hover_id == hid;
		int has_prog = k == a->cat && catk(a, a->cat) == C_MAKE && i == 0 && near > 0.5 &&
			       (a->f.phase == B_STEPS || a->f.phase == B_CONFIG || a->f.phase == B_DONE ||
				a->f.phase == B_FAILED);

		/* pure borderless XMB focus: enlarged icon + bright typography + whisper-soft hover brightness */
		double sz = l->icon * (0.5 + 0.5 * near);
		int icon_a = hov ? a1 : (int)(a1 * (0.72 + 0.28 * near));
		item_icon(a, it, x, y, sz, icon_a);

		if (lal > 0) {
			int la = hov ? lal : lal * (int)(0.72 * 255 + 0.28 * 255 * near) / 255;
			int lh = ft_line(FT_REG, l->font);
			double df = (catk(a, k) == C_SETTINGS) ? desc_fade(a->t - a->focus_t) : 1.0;
			int has_sub = it->sub[0] && near > 0.5 && df > 0.01;
			int ty = (int)(y - lh / 2.0 - (has_prog ? l->font2 * 0.55 : (it->sub[0] && near > 0.5 && catk(a, k) != C_SETTINGS) ? l->font2 * 0.3 : 0));
			int vw = 0;
			if (it->val[0] && !a->narrow && (near > 0.5 || hov)) {
				int vface = near > 0.5 ? FT_BOLD : FT_REG;
				int vpx = l->font2;
				vw = ft_width(it->val, -1, vface, vpx);
				int vx = rx - vw;
				if (vx > lx + (int)xmax(140 * l->sf, l->font * 5)) {
					uint32_t vcol = it->val_col ? it->val_col : 0xffffff;
					int va = hov ? la : (int)(la * (near - 0.5) * 2);
					text_col(a, l, vx, ty + (lh - ft_line(vface, vpx)) / 2, vw + 4, it->val, vface, vpx,
						 vcol, va);
					vw += (int)xmax(18, 28 * l->sf);
				} else {
					vw = 0;
				}
			}
			int lw = rx - lx - vw;
			text(a, l, lx, ty, lw, it->title, near > 0.5 ? FT_BOLD : FT_REG, l->font, la);
			if (has_sub) {
				int sa = (int)(la * (near - 0.5) * 2 * df * 0.88);
				text_col(a, l, lx, ty + lh + (int)xmax(2, 3 * l->sf), lw, it->sub, FT_REG, l->font2, X_ICE, sa);
			}
			if (has_prog) {
				int bw = (int)xmin(rx - lx, 420 * l->sf);
				int by = ty + lh + ft_line(FT_REG, l->font2) + (int)xmax(8, 11 * l->sf);
				int bh = (int)xmax(4, 5 * l->sf);
				rrect(c, (Rect){lx, by, bw, bh}, bh / 2, 0xffffff, lal * 45 / 255);
				if (a->f.phase == B_STEPS && a->f.total > 0) {
					double frac = clampd((double)a->f.step / a->f.total, 0, 1);
					rrect(c, (Rect){lx, by, (int)(bw * frac), bh}, bh / 2, X_SKY, lal);
				} else if (a->f.phase == B_CONFIG) {
					double ph = fmod(a->t * 0.55, 1.25) - 0.25;
					int sw = bw / 4;
					Canvas bc = *c;
					cv_clip(&bc, (Rect){lx, by, bw, bh});
					rrect(&bc, (Rect){lx + (int)(ph * bw), by, sw, bh}, bh / 2, X_AMBER, lal);
				} else {
					rrect(c, (Rect){lx, by, bw, bh}, bh / 2, a->f.phase == B_DONE ? X_MINT : X_CORAL,
					      lal * 210 / 255);
				}
			}
		}
		if (k == a->cat && !a->panel) {
			int hh = near > 0.5 ? (int)(l->sv * 1.55) : (int)l->sv;
			hot(a, hid, (Rect){(int)(x - l->icon * 0.6), (int)(y - hh / 2.0), rx - (int)(x - l->icon * 0.6), hh});
		}
	}
	cv_noclip(c);
	if (k != a->cat)
		make_items(a, a->cat);
}

/* ---- borderless XMB submenus (Console, Play, Messages): focal-centred big-item XMB column ---- */

static void draw_log_view(App *a, const Lay *l, Rect body, int al)
{
	Canvas *c = a->cv;
	int px = (int)xmax(12, S(a, a->narrow ? 11 : 13));
	int lh = ft_line(FT_MONO, px);
	if (lh < 1)
		lh = 1;
	int sbw = (int)xmax(2, 3 * l->sf);
	Rect inner = {body.x, body.y, body.w - sbw - 10, body.h};
	int rows = inner.h / lh;
	if (rows < 1)
		rows = 1;
	int maxback = a->f.nlog > rows ? a->f.nlog - rows : 0;
	a->logback = a->logback > maxback ? maxback : a->logback < 0 ? 0 : a->logback;
	int first = a->f.nlog - rows - a->logback;
	if (first < 0)
		first = 0;
	int o = (int)(l->shadow + 0.5);
	cv_clip(c, inner);
	if (!a->f.nlog) {
		text_col(a, l, inner.x, inner.y + 4, inner.w,
			 "No messages yet. Build output and game logs appear here.", FT_REG, l->font2, X_ICE,
			 al * 220 / 255);
	} else {
		static const uint32_t kcol[] = {0xf4f8ff, X_SKY, X_ICE, X_CORAL, X_AMBER, X_MINT};
		for (int i = 0; i < rows && first + i < a->f.nlog; i++) {
			const LogLine *ln = &a->f.log[first + i];
			uint32_t col = ln->kind < 6 ? kcol[ln->kind] : 0xf4f8ff;
			int ly = inner.y + i * lh;
			if (!FLAT)
				ft_draw(c, inner.x + o, ly + o, ln->s, -1, FT_MONO, px, 0x000000, al * 135 / 255);
			ft_draw(c, inner.x, ly, ln->s, -1, FT_MONO, px, col, al * 245 / 255);
		}
	}
	cv_noclip(c);
	if (a->f.nlog > rows) {
		int trk_x = body.x + body.w - sbw;
		int th = inner.h * rows / a->f.nlog;
		int minth = (int)xmax(20, 26 * l->sf);
		if (th < minth)
			th = minth;
		if (th > inner.h)
			th = inner.h;
		int pos = maxback ? (maxback - a->logback) : 0;
		int ty = inner.y + (inner.h - th) * pos / (maxback ? maxback : 1);
		rrect(c, (Rect){trk_x, ty, sbw, th}, sbw / 2, 0xffffff, al * 70 / 255);
	}
}


/* ---- the RAM (-m, MO_SHAPE_MEM) and the cards (-device, MO_SHAPE_DEVICE) of a machine ---- */


/* the sizes that -m takes, in MiB, into V from V[1] (V[0] = 0: the machine's own size): the board's table when
   the description gives one, else the powers of two from LO to HI -> their count with V[0] */
static int mem_sizes(const MOpt *o, int *v)
{
	int n = 0;
	v[n++] = 0;
	if (o->nbank_rows) {
		for (int k = 0; k < o->nbank_rows && n < MAXMEM; k++)
			v[n++] = o->bank_mib[k];
		return n;
	}
	long hi = o->mib_hi > 0 ? o->mib_hi : o->mib_lo * 1024;
	for (long s = 1; s <= hi && n < MAXMEM; s *= 2)
		if (s >= o->mib_lo)
			v[n++] = (int)s;
	return n;
}

/* the row of the table of MIB, or -1 */
static int mem_row(const MOpt *o, int mib)
{
	for (int k = 0; k < o->nbank_rows; k++)
		if (o->bank_mib[k] == mib)
			return k;
	return -1;
}

/* a SIMM of depth D (M words of BITS bits) in MiB */
static int simm_mib(const MOpt *o, int d) { return d * o->bank_bits / 8; }

/* the words of the banks for MIB: "Bank 0: 2 SIMMs of 16 MiB (4M x 32) · Bank 1: empty" */
static void mem_words(const MOpt *o, int mib, char *out, size_t size)
{
	int k = mem_row(o, mib);
	size_t n = 0;
	out[0] = 0;
	for (int b = 0; k >= 0 && b < o->nbanks; b++) {
		int d = o->bank_depth[k][b];
		if (d)
			n += (size_t)snprintf(out + n, n < size ? size - n : 0, "%sBank %d: %d SIMMs of %d MiB (%dM x %d)",
					      b ? " · " : "", b, o->bank_simms, simm_mib(o, d), d, o->bank_bits);
		else
			n += (size_t)snprintf(out + n, n < size ? size - n : 0, "%sBank %d: empty", b ? " · " : "", b);
	}
}

/* the size that the row of option I shows: the value being changed, else the configuration's (0: its own) */
static int mem_shown(const App *a, int i, const char *val)
{
	int v[MAXMEM], n = mem_sizes(&a->f.mo.v[i], v);
	if (a->ed == ED_ROW && a->ed_act == P_MEM && a->ed_arg == i)
		return v[a->ed_val < n ? a->ed_val : 0];
	return val ? atoi(val) : 0;
}

/* the picture of the banks for the size MIB: each bank a line of its SIMMs, a SIMM a stick with its size, an
   empty socket only its outline; in R */
static void draw_banks(App *a, const Lay *l, const MOpt *o, int mib, Rect r, int al)
{
	Canvas *c = a->cv;
	int k = mem_row(o, mib);
	if (k < 0 || !o->nbanks || !o->bank_simms)
		return;
	int per = o->nbanks * o->bank_simms, gap = (int)xmax(6, 10 * l->sf), bgap = gap * 3;
	int lblw = ft_width("Bank 0", -1, FT_REG, l->font3) + gap;
	int sw = (r.w - lblw * o->nbanks - gap * (per - o->nbanks) - bgap * (o->nbanks - 1)) / per;
	int sh = (int)xmax(14, r.h * 0.5);
	if (sw < 24)
		return;
	int x = r.x, y = r.y + (r.h - sh) / 2;
	for (int b = 0; b < o->nbanks; b++) {
		char t[32];
		snprintf(t, sizeof t, "Bank %d", b);
		text_col(a, l, x, y + (sh - ft_line(FT_REG, l->font3)) / 2, lblw, t, FT_REG, l->font3, X_ICE, al * 200 / 255);
		x += lblw;
		int d = o->bank_depth[k][b];
		for (int s = 0; s < o->bank_simms; s++) {
			Rect st = {x, y, sw, sh};
			if (d) {
				rrect(c, st, 3, X_MINT, al * 200 / 255);
				/* the chips of the stick: the DRAMs on its face */
				int nchip = 4, cw = sw / (nchip * 2 + 1);
				for (int q = 0; q < nchip && cw > 2; q++)
					mt_fill(c, (Rect){x + cw + q * cw * 2, y + sh / 4, cw, sh / 2}, X_INK, al * 120 / 255);
				snprintf(t, sizeof t, "%d MiB", simm_mib(o, d));
				int tw = ft_width(t, -1, FT_BOLD, l->font3);
				if (tw < sw - 4)
					text_col(a, l, x + (sw - tw) / 2, y + sh + 2, tw + 2, t, FT_BOLD, l->font3, 0xffffff, al);
			} else {
				rrect(c, st, 3, 0xffffff, al * 40 / 255);
				rrect(c, (Rect){x + 2, y + 2, sw - 4, sh - 4}, 2, X_INK, al * 60 / 255);
			}
			x += sw + gap;
		}
		x += bgap - gap;
	}
}

/* the key of card DRV of option I: opt.<machine>.<mode>.-device#DRIVER (the run gives -device DRIVER) */
static void dev_key(const App *a, int i, int drv, char *key, size_t size)
{
	snprintf(key, size, "opt.%s.%s.%s#%s", fe_owner(&a->f), cur_mode(a), a->f.mo.v[i].name,
		 a->f.mo.v[i].drv[drv].name);
}

/* the rows of the RAM and of the cards */
static void mem_dev_rows(App *a)
{
	Fe *f = &a->f;
	const char *mode = cur_mode(a);
	int mbit = mopts_mode_bit(mode);
	a->mem_opt = -1;
	for (int i = 0; f->mostate == 1 && i < f->mo.n; i++) {
		const MOpt *o = &f->mo.v[i];
		if (o->needs && !(o->needs & mbit))
			continue;
		char key[200], v[64], sub[400];
		if (o->shape == MO_SHAPE_MEM) {
			snprintf(key, sizeof key, "opt.%s.%s.%s", fe_owner(f), mode, o->name);
			const char *val = fe_conf_get(f, key);
			int mib = mem_shown(a, i, val), e = editing(a, ED_ROW, P_MEM, i);
			char s[32];
			if (mib)
				snprintf(s, sizeof s, "%d MiB", mib);
			else
				snprintf(s, sizeof s, "Its own");
			snprintf(v, sizeof v, e ? "< %s >" : "%s", s);
			if (mib && o->nbank_rows)
				mem_words(o, mib, sub, sizeof sub);
			else
				snprintf(sub, sizeof sub, "%s (%s): %.300s", o->name, mib ? "given" : "not given", o->what);
			Row *r = add_row(a, R_ITEM, P_MEM, i, G_CHIP, "Memory", v, sub);
			r->on = val != NULL;
			a->mem_opt = i, a->mem_mib = mib;
		}
		if (o->shape == MO_SHAPE_DEVICE)
			for (int d = 0; d < o->ndrv; d++) {
				dev_key(a, i, d, key, sizeof key);
				int on = fe_conf_get(f, key) != NULL, e = editing(a, ED_ROW, P_DEV, i * 32 + d);
				if (e)
					on = a->ed_val;
				snprintf(v, sizeof v, e ? (on ? "< On >" : "< Off >") : on ? "On" : "Off");
				snprintf(sub, sizeof sub, "%s %s: %.300s", o->name, o->drv[d].name, o->what);
				Row *r = add_row(a, R_ITEM, P_DEV, i * 32 + d, G_WRENCH, o->drv[d].what, v, sub);
				r->on = fe_conf_get(f, key) != NULL;
			}
	}
}
static void draw_panel(App *a, const Lay *l)
{
	double p = a->panelv;
	if (p <= 0.001)
		return;
	Canvas *c = a->cv;
	int al = (int)(255 * out_circ(p));
	double ease = out_quad(p);

	/* authentic XMB back chevron: floating left of the shifted parent item icon on landscape (never boxed) */
	if (!a->narrow) {
		double parent_x = l->cx + panel_shift_x(l, p);
		double by = item_y(l, 0);
		double bx = parent_x - l->icon * 0.78;
		if (bx < l->safe.x + 18)
			bx = l->safe.x + 18;
		int bsz = (int)xmax(18, l->icon * 0.28);
		int hov = a->hover_id == HID(H_BACK, 0) || a->hover_id == HID(H_SHADE, 0);
		glyph(a, G_BACK, bx, by, bsz, 0xffffff, al * (hov ? 255 : 185) / 255);
		if (a->panel) {
			int left_w = (int)(l->cx - l->icon * 0.65) - l->safe.x;
			if (left_w > 24)
				hot(a, HID(H_SHADE, 0),
				    (Rect){l->safe.x, l->safe.y + l->hdr_h, left_w, l->safe.h - l->hdr_h - l->ftr_h});
			hot(a, HID(H_BACK, 0), (Rect){(int)(bx - bsz), (int)(by - bsz), bsz * 2, bsz * 2});
		}
	}

	/* submenu column glides directly into XMB's native column position l->cx over the open wave */
	double col_x = (a->narrow ? l->safe.x + l->icon * 0.7 : l->cx) + l->icon * 2.0 * (1 - ease);
	int rpad = (int)xmax(20, 48 * l->sf);
	int top_y = l->safe.y + l->hdr_h;
	int bot_y = l->safe.y + l->safe.h - l->ftr_h;
	int right_x = l->safe.x + l->safe.w - rpad;

	if (a->panel == PN_LOG) {
		int y = top_y + (int)xmax(8, 12 * l->sf);
		int lx = a->narrow ? l->safe.x + (int)xmax(16, 20 * l->sf) : (int)(col_x - l->icon * 0.3);
		if (a->psub[0])
			y += wrap_col(a, l, lx, y, right_x - lx, a->psub, FT_REG, l->font2, X_ICE, al * 215 / 255, 2) +
			     (int)xmax(12, 16 * l->sf);
		draw_log_view(a, l, (Rect){lx, y, right_x - lx + 12, bot_y - y - 6}, al);
		return;
	}

	/* focal-centred XMB column: identical vertical geometry & big-item focus as the main cross-bar */
	double pos = a->ppos - a->dragy / l->sv;
	int tx = (int)(col_x + (a->narrow ? l->icon * 0.68 : l->label_left));
	int item_px = a->narrow ? l->font2 : l->font;
	int lh = ft_line(FT_REG, item_px);
	double focus_df = desc_fade(a->t - a->focus_t);

	Rect clip = {l->safe.x, top_y, l->safe.w, bot_y - top_y};
	cv_clip(c, clip);
	for (int i = 0; i < a->nrows; i++) {
		const Row *r = &a->rows[i];
		double d = i - pos, y = sub_item_y(l, d);
		if (y < clip.y - l->icon || y > clip.y + clip.h + l->icon)
			continue;
		double near = 1 - xmin(1, fabs(d));
		int hid = HID(H_ROW, i);
		int hov = a->panel && a->hover_id == hid;
		double hov_boost = hov && near < 0.5 ? 0.35 : 0;
		double eff_near = xmin(1, near + hov_boost);

		/* full 1.0x focal icon down to 0.5x passive icon — identical to main XMB cross-bar */
		double sz = l->icon * (0.5 + 0.5 * eff_near);
		int ra = r->en ? (r->on ? al : (int)(al * (0.68 + 0.32 * eff_near))) : al * 95 / 255;
		if (r->kind == R_INFO)
			ra = (int)(al * (0.68 + 0.27 * eff_near));

		if (r->icon == IK_CONSOLE && r->ext) {
			console_icon(a, r->ext, 1, col_x, y, sz, ra);
		} else {
			uint32_t gcol = r->on ? X_MINT : 0xffffff;
			glyph(a, r->glyph, col_x, y, sz * 0.8, gcol, ra);
		}

		/* details and delayed descriptions appear only on the focused or hovered item */
		double df = near > 0.5 ? focus_df : (hov ? desc_fade(a->t - a->hover_t) : 0);
		int active = near > 0.5 || hov;
		/* the Memory row with the board's table: the picture of its banks in place of its words */
		int banks = r->act == P_MEM && a->mem_opt >= 0 && a->f.mo.v[a->mem_opt].nbank_rows && a->mem_mib;
		int show_desc = r->sub[0] && df > 0.01 && active && !(banks && near > 0.5);
		int ty = (int)(y - lh / 2.0);
		int vw = 0;
		if (r->value[0] && active) {
			int vface = (r->tag || r->on || near > 0.5) ? FT_BOLD : FT_REG;
			int vpx = l->font2;
			int max_vw = (right_x - tx) / 3;
			int tw2 = ft_width(r->value, -1, vface, vpx);
			if (tw2 > max_vw)
				tw2 = max_vw;
			uint32_t vcol = (r->tag == 1 && !r->on) ? X_AMBER
					: (r->tag == 1 && r->on) ? X_MINT
					: (r->tag == 2 || r->on) ? X_MINT
								 : X_ICE;
			int va = hov ? ra : (int)(ra * (near - 0.5) * 2);
			text_col(a, l, right_x - tw2, ty + (lh - ft_line(vface, vpx)) / 2, tw2 + 2, r->value, vface, vpx,
				 vcol, va);
			vw = tw2 + (int)xmax(16, 24 * l->sf);
		}
		int lface = (near > 0.5 || r->on) ? FT_BOLD : FT_REG;
		double cr = xmax(6.5, lh * 0.34);
		int badge_pad = (int)xmax(10, 14 * l->sf);
		int badge_space = r->on ? (int)(cr * 2 + badge_pad + 6) : 0;
		int lw = right_x - tx - vw - badge_space;
		text(a, l, tx, ty, lw, r->label, lface, item_px, ra);
		if (r->on && lw > 0) {
			int tw_lbl = ft_width(r->label, -1, lface, item_px);
			if (tw_lbl > lw)
				tw_lbl = lw;
			double bx = tx + tw_lbl + badge_pad + cr;
			double by = ty + lh * 0.52;
			int ba = r->en ? al : al * 120 / 255;
			/* soft luminous halo + crisp mint check-disc so the active choice reads at a glance */
			if (!FLAT)
				disc(c, bx, by, cr * 1.35, X_MINT, ba * 55 / 255);
			disc(c, bx, by, cr, X_MINT, ba);
			int ct = (int)xmax(2, cr * 0.28);
			mt_line(c, (int)(bx - cr * 0.42), (int)(by + cr * 0.04), (int)(bx - cr * 0.1), (int)(by + cr * 0.38),
				ct, X_INK, ba);
			mt_line(c, (int)(bx - cr * 0.1), (int)(by + cr * 0.38), (int)(bx + cr * 0.46), (int)(by - cr * 0.34),
				ct, X_INK, ba);
		}
		if (banks && near > 0.5 && df > 0.01)
			draw_banks(a, l, &a->f.mo.v[a->mem_opt], a->mem_mib,
				   (Rect){tx, ty + lh + (int)xmax(3, 5 * l->sf), right_x - tx, (int)(lh * 1.6)},
				   (int)(ra * df * (near - 0.5) * 2));
		if (show_desc) {
			int sa = (int)(ra * df * (near > 0.5 ? (near - 0.5) * 2 : 1.0) * 0.9);
			wrap_col(a, l, tx, ty + lh + (int)xmax(3, 5 * l->sf), right_x - tx, r->sub, FT_REG, l->font2, X_ICE,
				 sa, near > 0.5 ? 2 : 1);
		}
		if (a->panel) {
			int hh = near > 0.5 ? (int)(l->sv * 1.55) : (int)l->sv;
			int hx0 = (int)(col_x - l->icon * 0.58);
			hot(a, hid, (Rect){hx0, (int)(y - hh / 2.0), right_x - hx0 + 12, hh});
		}
	}
	cv_noclip(c);
}

/* ---- borderless PS3/RetroArch XMB confirmation dialog ---- */

static void draw_dialog(App *a, const Lay *l)
{
	double p = a->dlgv;
	if (p <= 0.001)
		return;
	Canvas *c = a->cv;
	Fe *f = &a->f;
	int al = (int)(255 * out_circ(p));
	mt_fill(c, (Rect){0, 0, c->w, c->h}, 0x000000, al * 188 / 255);
	if (!a->dlg)
		return;
	a->nhot = 0; /* modal takes all presses */
	char title[128], body[1200], small[700] = "";
	const char *b[8];
	int nb = dlg_buttons(a, b);
	if (a->dlg == DL_QUIT) {
		snprintf(title, sizeof title, "Quit xspe?");
		snprintf(body, sizeof body, "%s",
			 f->b.pid && f->r.pid ? "A build and a game are running now. Quitting stops both."
			 : f->b.pid	      ? "An emulator is being made now. Quitting stops it; what is made so far stays."
			 : f->r.pid	      ? "A game is running now. Quitting stops it."
					      : "Your choices are kept for the next time.");
	} else if (a->dlg == DL_NEED) {
		int pick = fe_need_pick_mode(f);
		snprintf(title, sizeof title,
			 pick == MO_PICK_EITHER ? "One file or folder needed first"
			 : pick == MO_PICK_DIR  ? "One folder needed first"
						: "One file needed first");
		snprintf(body, sizeof body,
			 "%s needs a %s from your own console before a game can start. Choose it once or open Console settings.",
			 f->need_cons,
			 pick == MO_PICK_EITHER ? "file or folder" : pick == MO_PICK_DIR ? "folder" : "file");
		snprintf(small, sizeof small, "%s (%s)", f->need.what, f->need.name);
	} else if (a->dlg == DL_SYNC) {
		snprintf(title, sizeof title, "Download xspe sources?");
		snprintf(body, sizeof body, "%s", f->msg);
	} else if (a->dlg == DL_GDIR && a->dlg_arg < f->ngdir) {
		snprintf(title, sizeof title, "This games folder");
		snprintf(body, sizeof body, "%.1000s", f->gdirs[a->dlg_arg]);
		snprintf(small, sizeof small, "Remove takes it out of the list only: its files stay.");
	} else if (a->dlg == DL_DISK) {
		const MOpt *o = &f->mo.v[DISK_OPT(a->dlg_arg)];
		int rw;
		char opt[40], s[40];
		disk_name(o, DISK_K(a->dlg_arg), opt, sizeof opt, s, sizeof s);
		const char *img = disk_image(a, o, DISK_K(a->dlg_arg), &rw);
		snprintf(title, sizeof title, "Disk %s", s);
		snprintf(body, sizeof body, "%.1000s", img ? img : "");
		snprintf(small, sizeof small,
			 "A commit writes the overlay's changes into the image, then removes the overlay: it cannot be "
			 "undone. Remove takes the disk out of the machine only: its files stay.");
	} else {
		snprintf(title, sizeof title, "xspe");
		snprintf(body, sizeof body, "%s", f->msg);
	}

	int w = (int)xmin(l->safe.w - 4 * l->font, l->font * 26);
	if (w < 240)
		w = l->safe.w - 24;
	int x = l->safe.x + (l->safe.w - w) / 2;
	int title_h = ft_line(FT_BOLD, l->font);
	int body_h = ft_draw_wrap_centre(NULL, 0, 0, w, body, FT_REG, l->font2, 0, 0, 6);
	int small_h = small[0] ? ft_draw_wrap_centre(NULL, 0, 0, w, small, FT_REG, l->font3, 0, 0, 3) + l->font3 / 2 : 0;
	int btn_h = ft_line(FT_BOLD, l->font) + (int)xmax(16, 20 * l->sf);
	int total_h = title_h + l->font2 / 2 + body_h + small_h + (int)xmax(24, 34 * l->sf) + btn_h;
	int y = l->safe.y + (l->safe.h - total_h) / 2;

	int tw = ft_width(title, -1, FT_BOLD, l->font);
	text(a, l, l->safe.x + (l->safe.w - tw) / 2, y, w, title, FT_BOLD, l->font, al);
	y += title_h + l->font2 / 2;
	y += ft_draw_wrap_centre(c, x, y, w, body, FT_REG, l->font2, 0xffffff, al * 235 / 255, 6);
	if (small[0]) {
		y += l->font3 / 2;
		y += ft_draw_wrap_centre(c, x, y, w, small, FT_REG, l->font3, X_ICE, al * 200 / 255, 3);
	}
	y += (int)xmax(24, 34 * l->sf);

	a->ndbtn = nb;
	int gap = (int)xmax(24, 44 * l->sf);
	int want_bw = (int)xmax(120, 180 * l->sf);
	for (int i = 0; i < nb; i++) {
		int lbl_w = ft_width(b[i], -1, FT_BOLD, l->font) + l->font * 2;
		if (lbl_w > want_bw)
			want_bw = lbl_w;
	}
	int max_bw = nb > 0 ? (w - (nb - 1) * gap) / nb : w;
	int bw = want_bw < max_bw ? want_bw : max_bw;
	int total_bw = nb * bw + (nb - 1) * gap;
	int bx0 = l->safe.x + (l->safe.w - total_bw) / 2;
	for (int i = 0; i < nb; i++) {
		Rect br = {bx0 + i * (bw + gap), y, bw, btn_h};
		int on = i == a->dsel;
		int hov = !on && a->hover_id == HID(H_DBTN, i);
		int face = on ? FT_BOLD : FT_REG;
		int lw = ft_width(b[i], -1, face, l->font);
		int tx = br.x + (br.w - lw) / 2;
		int ty = br.y + (br.h - ft_line(face, l->font)) / 2;
		if (on || hov)
			rrect(c, br, (int)xmax(4, 8 * l->sf), 0xffffff, al * (on ? 24 : 12) / 255);
		text(a, l, tx, ty, br.w - 8, b[i], face, l->font, on ? al : hov ? al * 230 / 255 : al * 175 / 255);
		hot(a, HID(H_DBTN, i), br);
	}
}

/* ---- clean floating XMB header & contextual bottom hints (no black bars, no lines) ---- */

static void draw_chrome(App *a, const Lay *l)
{
	Canvas *c = a->cv;
	Fe *f = &a->f;
	int px = (int)xmax(16, 28 * l->sf);
	int top_y = l->safe.y;
	int hy = top_y + (l->hdr_h - ft_line(FT_REG, l->font)) / 2;
	int x = l->safe.x + px;

	/* on portrait, a clean borderless '<' chevron floats directly left of the breadcrumb */
	if (a->panel && a->narrow) {
		int bs = (int)xmax(20, ft_line(FT_REG, l->font));
		int hov = a->hover_id == HID(H_BACK, 0);
		glyph(a, G_BACK, x + bs * 0.35, hy + bs / 2.0, bs * 0.62, 0xffffff, hov ? 255 : 210);
		hot(a, HID(H_BACK, 0), (Rect){x - 8, top_y, bs + 24, l->hdr_h});
		x += bs + 6;
	}

	/* floating breadcrumb title directly over the wave */
	char title[260];
	if (a->panel == PN_LOG && catk(a, a->cat) == C_MESSAGES)
		snprintf(title, sizeof title, "Messages  ›  Log");
	else if (a->panel && a->ptitle[0] && strcmp(a->cats[a->cat].name, a->ptitle))
		snprintf(title, sizeof title, "%s  ›  %.180s", a->cats[a->cat].name, a->ptitle);
	else
		snprintf(title, sizeof title, "%s", a->cats[a->cat].name);

	/* floating top-right status (and borderless 'Clear' action when viewing a non-empty log) */
	int rx = l->safe.x + l->safe.w - px;
	int sw = 0;
	if (a->panel == PN_LOG && a->f.nlog > 0) {
		int hov = a->hover_id == HID(H_LOG_CLEAR, 0);
		int cw = ft_width("Clear", -1, hov ? FT_BOLD : FT_REG, l->font2);
		int cy = top_y + (l->hdr_h - ft_line(FT_REG, l->font2)) / 2;
		text_col(a, l, rx - cw, cy, cw + 4, "Clear", hov ? FT_BOLD : FT_REG, l->font2,
			 hov ? 0xffffff : X_ICE, hov ? 255 : 215);
		hot(a, HID(H_LOG_CLEAR, 0), (Rect){rx - cw - 12, top_y, cw + 24, l->hdr_h});
		rx -= cw + (int)xmax(16, 22 * l->sf);
		sw += cw + (int)xmax(16, 22 * l->sf);
	}

	char status[300], buf[96];
	status[0] = 0;
	uint32_t scol = X_ICE;
	if (f->b.pid) {
		char t[128];
		fe_title(&f->machs[f->bmach], t, sizeof t);
		snprintf(status, sizeof status, "Making %s: %s", t, fe_phase_words(f, buf, sizeof buf));
		scol = X_AMBER;
	} else if (f->s.pid) {
		snprintf(status, sizeof status, "Sources: %s", fe_sync_phase_words(f, buf, sizeof buf));
		scol = X_AMBER;
	} else if (f->r.pid) {
		snprintf(status, sizeof status, "Playing %.200s", f->rgame);
		scol = X_MINT;
	} else if (a->panel && a->pstatus[0] && !a->narrow) {
		snprintf(status, sizeof status, "%s", a->pstatus);
		scol = a->pstatus_col;
	} else if (!a->panel && !a->narrow) {
		int ready = fe_count_ready(f);
		snprintf(status, sizeof status, "%d game%s  ·  %d ready", f->ng, f->ng == 1 ? "" : "s", ready);
	}
	int live_status = f->b.pid || f->s.pid || f->r.pid;
	if (status[0] && (!a->narrow || live_status)) {
		int tw = (int)xmin(ft_width(status, -1, FT_REG, l->font2), l->safe.w * (a->narrow ? 0.55 : 0.4));
		text_col(a, l, rx - tw, top_y + (l->hdr_h - ft_line(FT_REG, l->font2)) / 2, tw + 2, status, FT_REG,
			 l->font2, scol, 225);
		sw += tw + px;
	}
	text(a, l, x, hy, l->safe.x + l->safe.w - px - sw - x, title, FT_REG, l->font, 255);

	/* toast notification floating cleanly near the bottom */
	int fy = l->safe.y + l->safe.h - l->ftr_h;
	if (a->toast[0]) {
		double k = a->t - a->toast_t;
		if (k > 4) {
			a->toast[0] = 0;
			return;
		}
		int ta = FLAT ? 255 : (int)(255 * xmin(1, xmin(k / XMB_DELAY, (4 - k) * 2)));
		int tw = (int)xmin(ft_width(a->toast, -1, FT_REG, l->font2) + l->font2 * 2, l->safe.w - 2 * px);
		int th = ft_line(FT_REG, l->font2) + (int)xmax(12, 16 * l->sf);
		Rect r = {l->safe.x + (l->safe.w - tw) / 2, fy - th - (int)xmax(8, 12 * l->sf), tw, th};
		rrect(c, r, th / 2, 0x000000, ta * 135 / 255);
		ft_draw_fit(c, r.x + l->font2, r.y + (r.h - ft_line(FT_REG, l->font2)) / 2, tw - l->font2 * 2, a->toast,
			    FT_REG, l->font2, 0xffffff, ta);
	}
}

/* contextual bottom hints: drawn after dialogs so dialog hints remain crisp, no dark bar, no line */
static void draw_hints(App *a, const Lay *l)
{
	const char *hints = NULL;
	if (a->dlg)
		hints = "Left/Right: Choose   ·   Enter: Confirm   ·   Esc: Cancel";
	else if (a->ed)
		hints = "Left/Right: Change   ·   Enter: Keep   ·   Esc: Cancel";
	else if (a->panel == PN_LOG)
		hints = "Up/Down, PgUp/PgDn: Scroll   ·   Left / Esc: Back";
	else if (a->panel == PN_BROWSE)
		hints = "Up/Down: Select   ·   Enter: Open / Choose   ·   Esc: Cancel";
	else if (a->panel)
		hints = "Up/Down: Select   ·   Enter: Choose   ·   Left / Esc: Back";
	else if (catk(a, a->cat) == C_SETTINGS && a->isel[a->cat] <= (FLAT ? 3 : 4))
		hints = "Enter: Change";
	if (!hints)
		return;
	int px = (int)xmax(16, 28 * l->sf);
	int fy = l->safe.y + l->safe.h - l->ftr_h;
	int fty = fy + (l->ftr_h - ft_line(FT_REG, l->font3)) / 2;
	text_col(a, l, l->safe.x + px, fty, l->safe.w - 2 * px, hints, FT_REG, l->font3, X_ICE, 195);
}

/* the picture, in LIM's rows only when LIM is not 0 wide (the rows that changed: the others keep the last picture) */
static void frame(App *a, Rect lim)
{
	Canvas *c = a->cv;
	c->lim = lim;
	Lay l = layout(a);
	a->narrow = l.safe.w < l.safe.h;
	a->nhot = 0;
	make_cats(a); /* the tree (a source update) or Look may have changed them */
	mt_layer = 255;
	cv_noclip(c);
	background(a);
	if (a->booting && a->intro < 1) {
		/* xspe's mark (Wimsy) in the middle: in with the background, out as the bar comes in */
		int mw, mh;
		const uint32_t *mk = xp_mark(a->v, &mw, &mh);
		double ma = (a->boot < 1 ? a->boot : 1) * (1 - out_circ(a->intro));
		if (mk && ma > 0.004) {
			int sz = (int)xmin(l.safe.h * 0.42, l.safe.w * 0.42);
			mt_image(c, mk, mw, mh, (Rect){l.safe.x + (l.safe.w - sz) / 2, l.safe.y + (l.safe.h - sz) / 2, sz, sz},
				 (int)(255 * ma));
		}
	}
	int al = (int)(255 * out_circ(a->intro));
	make_items(a, a->cat);
	if (a->panel || a->panelv > 0.001)
		make_rows(a);
	draw_cats(a, &l, al);
	draw_items(a, &l, al);
	draw_panel(a, &l);
	draw_chrome(a, &l);
	draw_dialog(a, &l);
	draw_hints(a, &l);
	int nh = a->mx >= 0 && a->my >= 0 ? xp_hot_at(a->hot, 0, a->nhot, a->mx, a->my) : 0;
	if (nh != a->last_hover_id) {
		a->last_hover_id = nh;
		a->hover_t = a->t;
	}
	a->hover_id = nh;
	c->lim = (Rect){0, 0, 0, 0};
	cv_noclip(c);
}

/* the rows of R and S: from the first's top to the last's bottom (0 high: none) */
static Rect rows_union(Rect r, Rect s)
{
	if (r.h <= 0)
		return s;
	if (s.h <= 0)
		return r;
	int y0 = r.y < s.y ? r.y : s.y, y1 = r.y + r.h > s.y + s.h ? r.y + r.h : s.y + s.h;
	return (Rect){0, y0, r.w > s.w ? r.w : s.w, y1 - y0};
}

/* the toast fades in, fades out, or goes (frame drops it after 4 s): it changes the picture by itself */
static int toast_moving(const App *a)
{
	if (!a->toast[0])
		return 0;
	double k = a->t - a->toast_t;
	return k <= XMB_DELAY + 1 / 30.0 || k >= 3.5 - 1 / 30.0;
}

/* ---- the motion ---- */

static int step(App *a)
{
	int m = 0;
	/* the boot (README.md, "The start"): the background and xspe's mark fade in, then the bar slides to its
	   category and the items fade in (intro) as the mark fades out */
	a->boot = follow(&a->tw_boot, a->boot, 1, a->t, XMB_DELAY * 2, 0, &m);
	a->catpos = follow(&a->tw_cat, a->catpos, a->boot >= 1 ? a->cat : a->catpos, a->t, XMB_DELAY, 1, &m);
	for (int i = 0; i < a->ncat; i++)
		a->itempos[i] = follow(&a->tw_item[i], a->itempos[i], a->isel[i], a->t, XMB_DELAY, 1, &m);
	a->ppos = follow(&a->tw_row, a->ppos, a->psel < 0 ? 0 : a->psel, a->t, XMB_DELAY, 1, &m);
	a->panelv = follow(&a->tw_panel, a->panelv, a->panel ? 1 : 0, a->t, XMB_DELAY, 0, &m);
	a->dlgv = follow(&a->tw_dlg, a->dlgv, a->dlg ? 1 : 0, a->t, XMB_DELAY, 0, &m);
	a->intro = follow(&a->tw_intro, a->intro, a->boot >= 1 ? 1 : 0, a->t, XMB_DELAY * 4, 0, &m);
	return m;
}

/* ---- the input ---- */

static void clamp_sel(App *a)
{
	make_items(a, a->cat);
	if (a->isel[a->cat] >= a->nitems)
		a->isel[a->cat] = a->nitems - 1;
	if (a->isel[a->cat] < 0)
		a->isel[a->cat] = 0;
}

static void row_step(App *a, int d)
{
	make_rows(a);
	if (a->nrows <= 0)
		return;
	int n = a->psel + d;
	if (n < 0)
		n = 0;
	if (n >= a->nrows)
		n = a->nrows - 1;
	if (n != a->psel) {
		a->psel = n;
		a->psel_act = a->rows[n].act;
		a->psel_arg = a->rows[n].arg;
		a->focus_t = a->t;
	}
}


static void nav(App *a, int k)
{
	if (a->dlg) {
		if (k == K_HOME || k == K_END)
			a->dsel = k == K_HOME ? 0 : a->ndbtn - 1;
		else if (k == K_LEFT || k == K_UP)
			a->dsel = a->dsel > 0 ? a->dsel - 1 : 0;
		else if (k == K_RIGHT || k == K_DOWN)
			a->dsel = a->dsel + 1 < a->ndbtn ? a->dsel + 1 : a->dsel;
		else if (k == K_OK)
			dlg_press(a, a->dsel);
		else if (k == K_BACK)
			a->dlg = DL_NONE;
		return;
	}
	if (a->ed) {
		/* the keys that move through the list do nothing now: only Left, Right and the pages change it */
		if (k == K_LEFT || k == K_RIGHT)
			ed_step(a, k == K_LEFT ? -1 : 1);
		else if ((k == K_UP || k == K_DOWN) && a->ed_act == P_CAT)
			ed_move(a, k == K_UP ? -1 : 1); /* Look: Up and Down move the category on the bar */
		else if (k == K_PGUP || k == K_PGDN)
			ed_step(a, k == K_PGUP ? 8 : -8);
		else if (k == K_OK)
			ed_keep(a);
		else if (k == K_BACK)
			ed_drop(a);
		return;
	}
	if (a->panel == PN_LOG) {
		if (k == K_UP || k == K_PGUP)
			a->logback += k == K_UP ? 1 : 20;
		else if (k == K_DOWN || k == K_PGDN)
			a->logback -= k == K_DOWN ? 1 : 20;
		else if (k == K_HOME || k == K_END)
			a->logback = k == K_HOME ? a->f.nlog : 0; /* the first line, or the last one (and it follows) */
		else if (k == K_BACK || k == K_LEFT || k == K_OK)
			close_panel(a);
		return;
	}
	if (a->panel) {
		if (k == K_UP || k == K_DOWN)
			row_step(a, k == K_UP ? -1 : 1);
		else if (k == K_PGUP || k == K_PGDN)
			for (int i = 0; i < 6; i++)
				row_step(a, k == K_PGUP ? -1 : 1);
		else if (k == K_HOME || k == K_END)
			for (int i = 0; i < a->nrows; i++)
				row_step(a, k == K_HOME ? -1 : 1);
		else if (k == K_OK && a->psel >= 0) {
			make_rows(a);
			if (a->psel >= 0 && a->psel < a->nrows)
				act_row(a, &a->rows[a->psel]);
		} else if (k == K_BACK || (k == K_LEFT && !a->narrow))
			close_panel(a);
		return;
	}
	make_items(a, a->cat);
	int *s = &a->isel[a->cat];
	switch (k) {
	case K_LEFT:
	case K_RIGHT:
		go_cat(a, a->cat + (k == K_LEFT ? -1 : 1));
		break;
	case K_UP:
	case K_DOWN:
	case K_PGUP:
	case K_PGDN:
		*s += (k == K_UP ? -1 : k == K_DOWN ? 1 : k == K_PGUP ? -8 : 8);
		clamp_sel(a);
		a->focus_t = a->t;
		break;
	case K_HOME:
	case K_END:
		*s = k == K_HOME ? 0 : a->nitems - 1;
		clamp_sel(a);
		a->focus_t = a->t;
		break;
	case K_OK:
		if (*s < a->nitems)
			act_item(a, &a->items[*s]);
		break;
	case K_BACK:
		open_dialog(a, DL_QUIT);
		break;
	}
}

static void press_at(App *a, int x, int y)
{
	int id = xp_hot_at(a->hot, 0, a->nhot, x, y);
	int kind = id >> 16, i = id & 0xffff;
	if (a->dlg) {
		if (kind == H_DBTN)
			dlg_press(a, i);
		return;
	}
	if (a->ed) {
		/* a press on the setting keeps the change, a press anywhere else drops it */
		int on = (a->ed == ED_ITEM && kind == H_ITEM && i == a->isel[a->cat]) ||
			 (a->ed == ED_ROW && kind == H_ROW && i == a->psel);
		if (on)
			ed_keep(a);
		else
			ed_drop(a);
		return;
	}
	if (a->panel) {
		if (kind == H_LOG_CLEAR) {
			fe_log_clear(&a->f);
		} else if (kind == H_ROW) {
			make_rows(a);
			if (i >= 0 && i < a->nrows) {
				if (a->psel != i) {
					a->psel = i;
					a->psel_act = a->rows[i].act;
					a->psel_arg = a->rows[i].arg;
					a->focus_t = a->t;
				}
				act_row(a, &a->rows[i]);
			}
		} else if (kind == H_BACK || kind == H_SHADE) {
			close_panel(a);
		}
		return;
	}
	if (kind == H_CAT) {
		go_cat(a, i);
	} else if (kind == H_ITEM) {
		a->isel[a->cat] = i;
		make_items(a, a->cat);
		if (i < a->nitems)
			act_item(a, &a->items[i]);
	}
}

static void drag_end(App *a)
{
	Lay l = layout(a);
	if (a->panel == PN_LOG) {
		int lh = ft_line(FT_MONO, (int)xmax(11, S(a, a->narrow ? 11 : 13)));
		a->logback += (int)(a->dragy / (lh ? lh : 1));
	} else if (a->panel) {
		int n = (int)floor(-a->dragy / l.sv + 0.5);
		a->ppos -= a->dragy / l.sv;
		row_step(a, n);
	} else if (fabs(a->dragx) > fabs(a->dragy)) {
		int n = (int)floor(-a->dragx / l.sh + 0.5);
		a->catpos += a->dragx / l.sh;
		go_cat(a, a->cat + n);
	} else {
		int n = (int)floor(-a->dragy / l.sv + 0.5);
		a->itempos[a->cat] -= a->dragy / l.sv;
		a->isel[a->cat] += n;
		clamp_sel(a);
	}
	a->dragx = a->dragy = 0;
}

static void on_event(App *a, const XpEv *e)
{
	switch (e->type) {
	case XE_QUIT:
		if (a->f.b.pid || a->f.r.pid)
			open_dialog(a, DL_QUIT);
		else
			a->quit = 1;
		break;
	case XE_SCALE:
		a->base_scale = xp_scale(a->v, a->scale_override);
		a->scale = a->base_scale * a->rs;
		break;
	case XE_REDRAW:
		a->redraw = 1;
		if (a->panel == PN_BROWSE && (a->br_perm || a->br_err[0]))
			browse_read(a, a->br_dir);
		break;
	case XE_LEAVE:
		a->mx = a->my = -1;
		break;
	case XE_KEY:
		a->touched = 1;
		nav(a, e->key);
		break;
	case XE_DOWN:
		a->touched = 1;
		a->down = 1, a->dragging = 0, a->downx = e->x, a->downy = e->y;
		break;
	case XE_MOVE:
		a->mx = e->x, a->my = e->y;
		if (a->down && !a->dlg && !a->ed) {
			int dx = a->mx - a->downx, dy = a->my - a->downy;
			if (!a->dragging && dx * dx + dy * dy > S(a, 10) * S(a, 10))
				a->dragging = 1;
			if (a->dragging) {
				int horiz = abs(dx) > abs(dy) && !a->panel;
				a->dragx = horiz ? dx : 0, a->dragy = horiz ? 0 : dy;
			}
		}
		break;
	case XE_UP:
		if (!a->down)
			break;
		a->down = 0;
		if (a->dragging)
			drag_end(a);
		else
			press_at(a, e->x, e->y);
		a->dragging = 0;
		if (e->touch)
			a->mx = a->my = -1;
		break;
	case XE_WHEEL: {
		double wy = e->wy, wx = e->wx;
		if (a->ed) {
			if (wy || wx)
				ed_step(a, (wy ? wy : wx) > 0 ? 1 : -1);
		} else if (fabs(wx) > fabs(wy) && !a->panel && !a->dlg)
			nav(a, wx > 0 ? K_RIGHT : K_LEFT);
		else if (a->panel == PN_LOG)
			a->logback += (int)(wy * 3);
		else if (a->panel && wy)
			row_step(a, wy > 0 ? -1 : 1);
		else if (wy)
			nav(a, wy > 0 ? K_UP : K_DOWN);
		break;
	}
	case XE_PICKED: {
		int ng = a->f.need_go;
		if (xp_pick_take(&a->f) == FE_PICK_ERROR && a->picker == PK_AUTO) {
			a->f.ask = FE_ASK_NONE;
			a->f.need_go = ng;
			browse_open(a, a->br_folder);
		}
		break;
	}
	}
}

/* the question of the shell (Fe.ask) as a dialog -> 1 when there was one */
static int take_ask(App *a)
{
	if (!a->f.ask)
		return 0;
	open_dialog(a, a->f.ask == FE_ASK_NEED ? DL_NEED : a->f.ask == FE_ASK_SYNC ? DL_SYNC : DL_MSG);
	a->f.ask = FE_ASK_NONE;
	return 1;
}

static void say(void *ui, const char *s, int kind)
{
	App *a = ui;
	(void)kind;
	snprintf(a->toast, sizeof a->toast, "%s", s);
	a->toast_t = a->t;
}

/* --key NAME: the key that nav takes, or -1 */
static int key_named(const char *s)
{
	static const char *const names[] = {"left", "right", "up", "down", "enter", "esc", "pgup", "pgdn", "home", "end"};
	for (int i = 0; i < (int)(sizeof names / sizeof names[0]); i++)
		if (!strcmp(s, names[i]))
			return i;
	return -1;
}

/* --dump FILE: what the screen shows, as text, for the tests: the bar, the column, the open list, the dialog
   and the last short message -> 0, or 1 when the file cannot be written */
static int dump(App *a, const char *path)
{
	FILE *f = fopen(path, "w");
	if (!f) {
		fprintf(stderr, "xmb: %s: %s\n", path, strerror(errno));
		return 1;
	}
	fprintf(f, "bar:");
	for (int c = 0; c < a->ncat; c++)
		fprintf(f, " %s%s%s", c == a->cat ? "[" : "", a->cats[c].name, c == a->cat ? "]" : "");
	fprintf(f, "\n");
	make_items(a, a->cat);
	for (int i = 0; i < a->nitems; i++) {
		const Item *it = &a->items[i];
		fprintf(f, "%s item %s", i == a->isel[a->cat] ? ">" : " ", it->title);
		if (it->val[0])
			fprintf(f, " = %s", it->val);
		fprintf(f, "\n");
		if (i == a->isel[a->cat] && it->sub[0] && !a->panel)
			fprintf(f, "    about: %s\n", it->sub);
	}
	if (a->panel) {
		make_rows(a);
		fprintf(f, "list: %s", a->ptitle);
		if (a->pstatus[0])
			fprintf(f, " (%s)", a->pstatus);
		fprintf(f, "\n");
		for (int i = 0; i < a->nrows; i++) {
			const Row *r = &a->rows[i];
			fprintf(f, "%s %s %s", i == a->psel ? ">" : " ", r->kind == R_INFO ? "info" : r->en ? "row" : "off",
				r->label);
			if (r->value[0])
				fprintf(f, " = %s", r->value);
			fprintf(f, "\n");
			if (i == a->psel && r->sub[0] && !a->dlg)
				fprintf(f, "    about: %s\n", r->sub);
		}
		/* Messages: its lines */
		for (int i = 0; a->panel == PN_LOG && i < a->f.nlog; i++)
			fprintf(f, "  log %s\n", a->f.log[i].s);
	}
	if (a->dlg) {
		const char *b[8];
		int n = dlg_buttons(a, b);
		fprintf(f, "dialog:");
		for (int i = 0; i < n; i++)
			fprintf(f, " %s%s%s", i == a->dsel ? "[" : "", b[i], i == a->dsel ? "]" : "");
		fprintf(f, "\n");
	}
	if (a->toast[0])
		fprintf(f, "said: %s\n", a->toast);
	return fclose(f) ? 1 : 0;
}

/* the wave's next picture when nothing else moves, this long after the last one is shown: the loop's pace before it
   drew on changes only (a picture, then a wait of 33 ms). The wave follows the clock: a slower computer shows fewer
   of its pictures, not a slower wave */
#define WAVE_GAP 0.033
/* the output of the children (a build's log, the sources' progress) shown at most this often, in seconds */
#define CHILD_EVERY 0.1

/* the window until it closes. A picture is drawn when something changed: an event, the children's output (at most
   each CHILD_EVERY), a dialog of the shell, the screen's loss of its picture, or what moves by itself (the motions,
   the fades, a press held, the build's bar while it configures). Else, with the wave, only the wave's rows are
   drawn, WAVE_GAP after the last picture: the others hold the same dots. --shot draws each pass whole, as before */
static int run(App *a, const char *shot, int wait_ms)
{
	int nc = 0, frames = 0, whole = 1, pend = 0;
	double end = -1, next_wave = 0, child_t = -1;
	Rect wave_was = {0, 0, 0, 0}; /* the wave's rows in the picture on the screen */
	a->last = xp_now();
	while (!a->quit) {
		XpEv e;
		while (xp_poll(a->v, &e))
			on_event(a, &e), whole = 1;
		pend |= fe_read_children(&a->f);
		if (a->tree_wait && xp_job_done(a->tree_job)) {
			/* the consoles landed: the bar gets their groups, and the category of the last time comes back */
			a->tree_wait = 0, a->tree_job = NULL;
			fe_tree_take(&a->f, &a->tree);
			make_cats(a);
			for (int i = 0; !a->touched && a->cat_want[0] && i < a->ncat; i++)
				if (!strcmp(a->cats[i].id, a->cat_want))
					a->cat = i;
			whole = 1;
		}
		whole |= take_ask(a);
		double n = xp_now(), dt = shot ? 1 / 60.0 : xmin(0.1, n - a->last);
		a->last = n;
		a->t += dt;
		if (pend && n - child_t >= CHILD_EVERY)
			whole = 1, pend = 0, child_t = n;
		int moving = step(a);
		int fading_desc = (a->panel && a->panel != PN_LOG &&
				   (a->t - a->focus_t >= XMB_DESC_DELAY &&
				    a->t - a->focus_t <= XMB_DESC_DELAY + XMB_DESC_FADE + 0.05)) ||
				  (a->hover_id && (a->t - a->hover_t >= XMB_DESC_DELAY &&
						   a->t - a->hover_t <= XMB_DESC_DELAY + XMB_DESC_FADE + 0.05));
		int busy = moving || fading_desc || a->down || toast_moving(a) ||
			   (a->f.b.pid && a->f.phase == B_CONFIG);
		int wave = !FLAT && look_bg(a) == BG_WAVE;
		if (shot || busy || a->redraw)
			whole = 1;
		if (whole || (wave && n >= next_wave)) {
			double f0 = xp_now();
			int again = 0; /* the render scale changed: the next picture at its size */
			int resized = xp_begin(a->v);
			Rect all = {0, 0, a->cv->w, a->cv->h}, r = all;
			wave_prepare(a);
			if (!whole && !resized)
				r = rows_union(wave_was, wave_rows(a));
			if (r.h > 0) {
				frame(a, r.y == 0 && r.h == all.h ? (Rect){0, 0, 0, 0} : r);
				xp_present(a->v, r);
			} else {
				wave_done(a, 0, 0);
			}
			/* the start's whole pictures (the boot's) measure the render scale, once: the first not (it renders
			   the glyphs and makes the texture), the next RS_TIMED, each as at the screen's whole size */
			if (!shot && a->rs_auto <= 0 && r.h == all.h && ++a->rs_n > 1) {
				a->rs_sum += xp_now() - f0;
				if (a->rs_n == RS_TIMED + 1) {
					double t = a->rs_sum / RS_TIMED / (a->rs * a->rs);
					char m[160];
					a->rs_auto = rs_fit(t);
					snprintf(m, sizeof m, "== render scale: a picture of the screen's %dx%d dots takes %.1f ms; Auto is "
						 "%d%%", (int)(all.w / a->rs + 0.5), (int)(all.h / a->rs + 0.5), t * 1000,
						 (int)(a->rs_auto * 100 + 0.5));
					fe_log_add(&a->f, m);
					if (a->rsel == RS_AUTO && a->rs_auto != a->rs)
						apply_rs(a), again = 1;
				}
			}
			wave_was = wave_rows(a);
			whole = again, a->redraw = 0;
			next_wave = xp_now() + WAVE_GAP;
			frames++;
		}
		if (shot) {
			int still = !moving && !a->down;
			if (nc < a->nstep && frames > 2 && still) {
				const XpStep *st = &a->steps[nc++];
				if (!st->key)
					xp_click(a->v, st->x, st->y);
				else if (key_named(st->key) < 0) {
					fprintf(stderr, "xmb: --key %s: no such key\n", st->key);
					return 2;
				} else
					nav(a, key_named(st->key));
				continue;
			}
			/* --dump waits for the options child too, so that its text is the same each time */
			if (nc == a->nstep && end < 0 && still && !(a->dump && a->f.o.pid))
				end = xp_now() + wait_ms / 1000.0;
			if (end >= 0 && xp_now() >= end) {
				xp_begin(a->v);
				frame(a, (Rect){0, 0, 0, 0});
				int rc = a->dump ? dump(a, a->dump) : 0;
				if (shot[0] && !rc)
					rc = xp_shot_write(a->cv, shot, "xmb");
				fe_quit(&a->f);
				return rc;
			}
			xp_delay(4);
			continue;
		}
		/* the wait: to the next picture of what moves, of the wave, or of the children's output (polled each
		   33 ms while one runs, as their pipes are no events of the screen) */
		double to = busy ? 0.016 : 0.033;
		if (wave && next_wave - xp_now() < to)
			to = next_wave - xp_now();
		if (pend && child_t + CHILD_EVERY - xp_now() < to)
			to = child_t + CHILD_EVERY - xp_now();
		int ms = (int)(to * 1000 + 0.5);
		if (xp_wait(a->v, &e, ms < 1 ? 1 : ms))
			on_event(a, &e), whole = 1;
	}
	/* the category of the bar, for the next start (ui.cat) */
	if (a->cat >= 0 && a->cat < a->ncat)
		fe_conf_put(&a->f, "ui.cat", a->cats[a->cat].kind == C_GAMES ? NULL : a->cats[a->cat].id);
	fe_quit(&a->f);
	return 0;
}

/* the consoles' job (xp_job): fe_tree_read on the tree that it names */
static void tree_job(void *p) { fe_tree_read(p); }

/* --bench N, the wave's part: N pictures that only the wave changes, drawn in its rows only as run draws them when
   nothing else moves; each 8th is drawn whole again at the same time, and must be the same dots -> 0, or 1 when one
   is not */
static int bench_wave(App *a, int n)
{
	if (FLAT || look_bg(a) != BG_WAVE)
		return 0;
	a->toast[0] = 0;
	a->t += 2; /* past the descriptions' fades */
	for (int k = 0; k < 600 && step(a); k++)
		a->t += 1 / 60.0;
	size_t np = (size_t)a->cv->w * (size_t)a->cv->h;
	uint32_t *part = xmalloc(np * sizeof *part);
	xp_begin(a->v);
	wave_prepare(a);
	frame(a, (Rect){0, 0, 0, 0});
	Rect was = wave_rows(a);
	double tw = 0;
	long rows = 0;
	int diff = 0;
	for (int i = 0; i < n; i++) {
		a->t += 1 / 60.0;
		step(a);
		double s = xp_now();
		wave_prepare(a);
		Rect r = rows_union(was, wave_rows(a));
		if (r.h > 0)
			frame(a, r);
		else
			wave_done(a, 0, 0);
		tw += xp_now() - s;
		rows += r.h;
		was = wave_rows(a);
		if (i % 8 == 7 || i == n - 1) {
			memcpy(part, a->cv->px, np * sizeof *part);
			wave_prepare(a);
			frame(a, (Rect){0, 0, 0, 0});
			diff += memcmp(part, a->cv->px, np * sizeof *part) != 0;
		}
	}
	free(part);
	printf("xmb: %d pictures of the wave alone, %.3f ms each, %.1f%% of the rows; drawn whole again: %s\n", n,
	       tw * 1000.0 / n, 100.0 * rows / ((double)n * a->cv->h), diff ? "NOT the same dots" : "the same dots");
	return diff != 0;
}

int main(int argc, char **argv)
{
	App *a = calloc(1, sizeof *a);
	XpArgs o = {0};
	o.w = 1280, o.h = 720;
	int bench = 0;
	for (int i = 1; i + 1 < argc; i++)
		if (!strcmp(argv[i], "--bench")) {
			bench = atoi(argv[i + 1]);
			memmove(argv + i, argv + i + 2, (size_t)(argc - i - 1) * sizeof *argv);
			argc -= 2;
			break;
		}
	int rc = xp_args(argc, argv, "xmb", "games|consoles|console|build|log|settings", "play|quit", &o);
	if (rc >= 0) {
		free(a);
		return rc;
	}
	a->items = calloc(MAXITEM, sizeof *a->items);
	a->nstep = o.nstep;
	a->steps = o.step;
	a->dump = o.dump;
	a->scale_override = o.scale;
	a->mx = a->my = -1;
	if (!(a->v = xp_open(&o, "xmb", &a->scale))) {
		free(a->items);
		free(a);
		return 1;
	}
	a->cv = xp_canvas(a->v);
	/* the colours that a screen of few colours keeps exact: the words', the accents', the themes' */
	uint32_t cols[32];
	int ncol = 0;
	static const uint32_t own[] = {0xffffff, 0x000000, X_GLASS, X_INK, X_ICE, X_MINT, X_AMBER, X_CORAL, X_SKY};
	for (int i = 0; i < (int)(sizeof own / sizeof own[0]); i++)
		cols[ncol++] = own[i];
	for (int i = 0; i < NTHEME; i++)
		cols[ncol++] = theme_flat(i);
	xp_colours(a->v, cols, ncol);
	a->shot = o.shot != NULL;
	a->f.say = say, a->f.ui = a;
	fe_init(&a->f, "xmb", o.self, o.srcbuf, o.conf, !o.shot || o.conf, !o.shot || (o.save && o.conf), o.games);
	/* the consoles: at once for --shot, --bench and the options that name a console or a screen; else on a job,
	   while the window starts, and they land in run */
	snprintf(a->tree.src, sizeof a->tree.src, "%s", a->f.src);
	int now = o.shot || bench > 0 || o.machine || o.screen || o.dialog || o.logp;
	if (now) {
		fe_tree_read(&a->tree);
		fe_tree_take(&a->f, &a->tree);
	} else {
		a->tree_wait = 1;
		a->tree_job = xp_job(tree_job, &a->tree);
	}
	take_ask(a);
	fe_choose_name(&a->f, o.machine, o.mode);
	look_load(a);
	a->base_scale = a->scale, a->rs = 1;
	if (!o.shot && bench <= 0)
		apply_rs(a); /* a share that the setting names; Auto: 1 until the boot's pictures measure it */
	a->all = o.more;
	make_cats(a);
	a->cat = cat_of(a, C_GAMES, -1);
	/* the category of the last time (ui.cat), when it is still on the bar */
	const char *last = fe_conf_get(&a->f, "ui.cat");
	for (int i = 0; last && i < a->ncat; i++)
		if (!strcmp(a->cats[i].id, last))
			a->cat = i, a->catpos = i;
	if (last && a->tree_wait)
		snprintf(a->cat_want, sizeof a->cat_want, "%s", last);
	if (o.screen) {
		static const char *const names[] = {"games", "consoles", "console", "build", "log", "settings"};
		static const int cats[] = {C_GAMES, C_CONSOLES, C_CONSOLES, C_MAKE, C_MESSAGES, C_SETTINGS};
		for (int i = 0; i < 6; i++)
			if (!strcmp(o.screen, names[i]) && cat_of(a, cats[i], -1) >= 0)
				a->cat = cat_of(a, cats[i], -1);
		if (!strcmp(o.screen, "console")) {
			xp_choose_default(&a->f);
			if (a->f.cur >= 0)
				open_console(a, a->f.cur);
		}
		if (!strcmp(o.screen, "log"))
			open_panel(a, PN_LOG, 0);
	}
	if (o.logp && fe_load_log(&a->f, o.logp))
		fprintf(stderr, "xmb: %s: %s\n", o.logp, strerror(errno));
	if (o.dialog) {
		if (!strcmp(o.dialog, "quit"))
			open_dialog(a, DL_QUIT);
		else if (!strcmp(o.dialog, "play") && o.game >= 0 && o.game < a->f.ng) {
			a->cat = cat_of(a, C_GAMES, -1);
			make_items(a, a->cat);
			for (int i = 0; i < a->nitems; i++)
				if (a->items[i].act == A_GAME && a->items[i].arg == o.game)
					a->isel[a->cat] = i;
			a->f.gsel = o.game;
			open_panel(a, PN_PLAY, o.game);
		}
	}
	a->catpos = a->cat;
	clamp_sel(a);
	for (int i = 0; i < a->ncat; i++)
		a->itempos[i] = a->isel[i];
	if (a->panel)
		a->panelv = 1;
	if (a->dlg)
		a->dlgv = 1;
	/* the boot: the background fades in from black with xspe's mark, then the bar slides in to its category with
	   the items' fade (intro); --shot and --bench draw the cross bar as it is after it */
	a->boot = 1;
	if (!o.shot && bench <= 0)
		a->boot = 0, a->booting = 1, a->catpos = a->cat + 2;
	if (bench > 0) {
		xp_begin(a->v);
		double t0 = xp_now();
		for (int i = 0; i < bench; i++) {
			a->t += 1 / 60.0;
			step(a);
			xp_begin(a->v);
			frame(a, (Rect){0, 0, 0, 0});
		}
		double ms = (xp_now() - t0) * 1000.0 / bench;
		printf("xmb: %d pictures of %dx%d, %.3f ms each\n", bench, a->cv->w, a->cv->h, ms);
		rc = bench_wave(a, bench);
		fe_quit(&a->f);
	} else {
		rc = run(a, o.shot, o.wait_ms);
	}
	while (a->tree_wait && !xp_job_done(a->tree_job)) /* the consoles' job, when the window closed first */
		xp_delay(5);
	xp_close(a->v);
	free(a->rb_diff);
	free(a->rb_acc);
	free(a->rb_f);
	free(a->rb_c0);
	free(a->rb_s0);
	free(a->rb_s1);
	free(a->rb_k);
	free(a->rb_prev);
	free(a->br_ent);
	free(a->items);
	free(a);
	return rc;
}
