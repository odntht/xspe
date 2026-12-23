/* SPDX-License-Identifier: GPL-3.0-or-later
   xargs.c: the parts of xmb's back ends that do not depend on the system (xplat.h): the command line, --shot's
   picture and the places that a press hits. */
#include "port.h"
#include "xplat.h"
#include "cli.h"
#include "cmk.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int xp_hot_at(const XpHot *hot, int from, int n, int x, int y)
{
	for (int i = n - 1; i >= from; i--)
		if (xp_inside(hot[i].r, x, y))
			return hot[i].id;
	return 0;
}

int xp_shot_write(const Canvas *c, const char *path, const char *prog)
{
	if (cv_write_ppm(c, path)) {
		fprintf(stderr, "%s: cannot write %s\n", prog, path);
		return 1;
	}
	return 0;
}

void xp_choose_default(Fe *f)
{
	if (f->cur >= 0)
		return;
	for (int i = 0; i < f->nmach; i++)
		if (!f->machs[i].refused[0]) {
			fe_choose(f, i);
			return;
		}
}

/* ---- the command line ---- */

static void usage(FILE *f, const char *prog, const char *screens, const char *dialogs)
{
	fprintf(f,
		"usage: %s [--src DIR] [--games DIR] [--conf FILE] [--font FILE] [--scale F]   the window (%s)\n"
		"       %s --shot FILE.ppm [--screen %s] [--machine M]\n"
		"           [--mode M] [--more] [--dialog %s] [--game N] [--log FILE] [--size WxH]\n"
		"           [--click X,Y]... [--key NAME]... [--wait MS] [--dump FILE]   the window drawn into a PPM\n"
		"           file (with SDL: its offscreen driver unless SDL_VIDEODRIVER says another): the presses and the\n"
		"           keys in turn, then WAIT ms (400). --dump FILE: what the screen shows, as text\n"
		"The source tree is --src (auto-cloned when libgit2 is built in and there is none).\n"
		"The games folder is --games, else the ones chosen last time.\n"
		"The choices are kept in --conf FILE, else $XDG_CONFIG_HOME/xspe/%s.cfg (~/.config/xspe/%s.cfg).\n"
		"--shot reads them only from --conf, and writes them there only with --save.\n"
		"The tools without a window:\n",
		prog, xp_name, prog, screens, dialogs, prog, prog);
	cli_usage(f, prog);
}

int xp_args(int argc, char **argv, const char *prog, const char *screens, const char *dialogs, XpArgs *o)
{
	self_path(argv[0], o->self, sizeof o->self);
	/* the tools of the command line (cli.c), the build's cmake -P and -E among them */
	int rc = cli_run(argc, argv, prog, o->self);
	if (rc != -1)
		return rc;
	if (!o->w)
		o->w = 1280, o->h = 760;
	o->wait_ms = 400;
	for (int i = 1; i < argc; i++) {
		const char *s = argv[i];
		int more_args = i + 1 < argc;
		if (!strcmp(s, "--help") || !strcmp(s, "-h")) {
			usage(stdout, prog, screens, dialogs);
			rc = 0;
			goto out;
		} else if (!strcmp(s, "--src") && more_args) {
			o->src = argv[++i];
		} else if (!strcmp(s, "--conf") && more_args) {
			o->conf = argv[++i];
		} else if (!strcmp(s, "--save")) {
			o->save = 1;
		} else if (!strcmp(s, "--games") && more_args) {
			o->games = argv[++i];
		} else if (!strcmp(s, "--font") && more_args) {
			o->font = argv[++i];
		} else if (!strcmp(s, "--scale") && more_args) {
			o->scale = atof(argv[++i]);
		} else if (!strcmp(s, "--shot") && more_args) {
			o->shot = argv[++i];
		} else if (!strcmp(s, "--screen") && more_args) {
			o->screen = argv[++i];
		} else if (!strcmp(s, "--machine") && more_args) {
			o->machine = argv[++i];
		} else if (!strcmp(s, "--mode") && more_args) {
			o->mode = argv[++i];
		} else if (!strcmp(s, "--more")) {
			o->more = 1;
		} else if (!strcmp(s, "--dialog") && more_args) {
			o->dialog = argv[++i];
		} else if (!strcmp(s, "--game") && more_args) {
			o->game = atoi(argv[++i]);
		} else if (!strcmp(s, "--log") && more_args) {
			o->logp = argv[++i];
		} else if (!strcmp(s, "--wait") && more_args) {
			o->wait_ms = atoi(argv[++i]);
		} else if (!strcmp(s, "--click") && more_args) {
			if (o->nclick < XP_MAXCLICK &&
			    sscanf(argv[++i], "%d,%d", &o->click_xy[2 * o->nclick], &o->click_xy[2 * o->nclick + 1]) == 2) {
				if (o->nstep < (int)(sizeof o->step / sizeof o->step[0]))
					o->step[o->nstep++] =
						(XpStep){o->click_xy[2 * o->nclick], o->click_xy[2 * o->nclick + 1], NULL};
				o->nclick++;
			}
		} else if (!strcmp(s, "--key") && more_args) {
			if (o->nstep < (int)(sizeof o->step / sizeof o->step[0]))
				o->step[o->nstep++] = (XpStep){0, 0, argv[i + 1]};
			i++;
		} else if (!strcmp(s, "--dump") && more_args) {
			o->dump = argv[++i];
		} else if (!strcmp(s, "--size") && more_args) {
			if (sscanf(argv[++i], "%dx%d", &o->w, &o->h) != 2 || o->w < 320 || o->h < 200) {
				fprintf(stderr, "%s: --size wants WxH, at least 320x200\n", prog);
				rc = 2;
				goto out;
			}
		} else {
			fprintf(stderr, "%s: %s is not an option here\n", prog, s);
			usage(stderr, prog, screens, dialogs);
			rc = 2;
			goto out;
		}
	}
	if (o->dump && !o->shot)
		o->shot = ""; /* the run of --shot, with no picture written */
	if (o->src) {
		if (resolve_src_path(o->src, o->srcbuf, sizeof o->srcbuf) < 0) {
			fprintf(stderr, "%s: %s: %s\n", prog, o->src, strerror(errno));
			rc = 1;
			goto out;
		}
	} else {
		default_src_for(o->self, o->srcbuf, sizeof o->srcbuf);
	}
out:
	return rc;
}
