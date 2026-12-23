/* SPDX-License-Identifier: GPL-3.0-or-later
   front.h: what xmb (README.md, on each of its back ends) and the tools of the command line (cli.c) share. The program's own path, the source
   tree and the build folder, the kits already built, the children (a build is the program itself with --build),
   and the build without a window. Neither has its own copy of these. */
#ifndef GUI_FRONT_H
#define GUI_FRONT_H

#include "port.h"
#include "proc.h"
#include "mach.h"
#include "mopts.h"
#include "sync.h"

#include <limits.h>
#include <stddef.h>
#include <stdio.h>
#include <sys/types.h>
#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif
#if defined(__ANDROID__) || (defined(__APPLE__) && TARGET_OS_IPHONE)
#define XSPE_SYNC_THREADED 1
#include <pthread.h>
#include <signal.h>
#endif

/* the three modes, in the order of the radio buttons */
extern const char *const mode_name[3];

/* friendly accuracy preset for a mode (docs/direction.md, "Accuracy: hle, mle and lle"; docs/relaxations.md) */
typedef struct {
	const char *mode;        /* "hle", "mle", or "lle" */
	const char *title;       /* "Fast (HLE)", "Balanced (MLE)", or "Accurate (LLE)" */
	const char *summary;     /* 1-line plain-language description */
	const char *relaxations; /* 1-line summary of the mode's relaxations */
	int relaxations_on;      /* 1 when HLE speed relaxations are enabled, 0 when off */
} AccuracyPreset;

const AccuracyPreset *fe_accuracy_preset(const char *mode);
/* the supported accuracy presets of M, read from M->modes (machine.cmake): their count, and the default index */
int fe_accuracy_choices(const MachInfo *m, const AccuracyPreset *out[3], int *default_idx);
/* CMake options for M in MODE (NULL: machine default) into OUT -> 0 on success, -1 if MODE is unsupported */
int fe_accuracy_cmake_opts(const MachInfo *m, const char *mode, char *out, size_t size);
/* --accuracy MACHINE [MODE]: print the machine's supported accuracy presets and CMake option mapping */
int front_accuracy_report(const char *src, const char *machine, const char *mode);

/* this program's absolute path, the build's CMAKE_COMMAND */
void self_path(const char *argv0, char *out, size_t size);
/* 1 when DIR has CMakeLists.txt and src/sys */
int is_tree(const char *dir);
/* resolve PATH to an absolute path even when its final folder does not exist yet (for auto-clone into src/) */
int resolve_src_path(const char *path, char *out, size_t size);
/* the source tree when none is given: CWD or above, ./src, <exe>/src, GUI_SRC, else <exe>/src for auto-clone */
void default_src(char *out, size_t size);
void default_src_for(const char *self, char *out, size_t size);
/* SRC/build-kit/MACHINE.MODE */
void default_out(const char *src, const char *machine, const char *mode, char *out, size_t size);
int ncpu(void);

/* 1 when DIR/NAME is a kit (kit or kit.*, executable, not a .c or .h), its path into PATH */
int is_kit(const char *dir, const char *name, char *path, size_t size);
/* "machine mode" of a kit: from kit.<console>.<model>.<mode>, else from the XSPE_MACHINE and XSPE_MODE of the
   CMakeCache.txt beside it (a CMake build's kit is named kit) */
void kit_machine(const char *path, char *out, size_t size);
/* the kits already built: kit.* in SRC/build-kit/<console>.<mode>, kit and kit.* in CMake's SRC/build*. Their
   count, and their paths sorted into *PATHS (each malloc'd, and the array; NULL when none) */
int kit_list(const char *src, char ***paths);

/* a child in its own process group, its stdout and stderr into the pipe it returns (-1: none started, the reason
   in ERR) */
int spawn_piped(char *const argv[], Proc *pidp, char *err, size_t errsize);
/* the status of the child that spawn_piped started, once its output has ended: its exit code, or 128 + the
   signal that ended it (PROC_STOPPED: child_kill's), or -1 (proc.h) */
void child_wait(Proc pid, int *st);
/* the child's process group (Windows: its job) ended (Stop, Quit) */
void child_kill(Proc pid);

/* --build or --options without a window: configure and build MACHINE in MODE (NULL: its first) from SRC into
   OUT (NULL: default_out), or print the options in OPTFMT (NULL: build). VKSET: 1 when --vk-limits was given.
   DEFS: the -D NAME=VALUE, NULL-terminated. The exit status */
/* --machine-options MACHINE FEATURES: the console's own options as the GUI reads them from its description
   (mopts.h), for the switches FEATURES (a build.lisp's :features, with or without colons, apart by spaces or
   commas): one line each, NAME KIND META NEEDS -> the exit status */
int front_machine_options(const char *src, const char *machine, const char *features);
int front_build(const char *self, const char *src, const char *machine, const char *mode, const char *out,
		int jobs, const char *vk, int vkset, int cfg, const char **defs, const char *optfmt);
/* --sync [ensure|clone|update|status|branches]: sync SRC via libgit2 (BRANCH: NULL main; DEPTH: the commits that
   a clone takes, sync.h's XSPE_SYNC_DEPTH), printing progress and status lines ("@branch NAME" for each branch of
   branches) -> 0 or 1 */
int front_sync(const char *action, const char *url, const char *dir, const char *branch, int depth);

/* ---- the shell: what xmb does, apart from how it looks ----

   The consoles and the kits, the games library, the configuration file, the children (the build, a game, the
   options child) and their output, the options of a console from its description, and a file that a mode
   needs. A front end draws this state and calls these functions; it never has its own copy of them. */

/* the kinds of game file, for its icon */
enum { IC_DISC, IC_PACKAGE, IC_CART, IC_PROGRAM, IC_NKINDS };

typedef struct {
	const char *ext;  /* lower case, without the dot */
	int kind;
	const char *hint; /* the consoles that usually read it, most likely first, in src/sys's names */
} GameExt;

/* the extension of NAME (the part after its last dot, any case) as a game's, or NULL when it is not one */
const GameExt *game_ext(const char *name);
/* 1 when MACHINE (src/sys's name) is in a hint: a console whose games the library lists */
int game_console(const char *machine);

/* the C compiler preference (front.c, build.c, xmb.c): Auto (cc if present, else xcc), System cc, or xcc */
enum { CC_AUTO, CC_SYS, CC_XCC, CC_N };

/* the build's phases and its end */
enum { B_NONE, B_CONFIG, B_STEPS, B_DONE, B_FAILED, B_STOPPED };
/* source sync states */
enum { S_NONE, S_RUNNING, S_DONE, S_UP_TO_DATE, S_FAILED };
/* the branches' list (Fe.br_state), and the job of the sync channel (Fe.sync_job) */
enum { BR_NONE, BR_LISTING, BR_LISTED, BR_FAILED };
enum { SJ_SYNC, SJ_BRANCHES };
/* the kinds of a log line, for its colour */
enum { L_TEXT, L_CMD, L_STATUS, L_ERROR, L_WARN, L_GOOD };
/* the children */
enum { CH_BUILD, CH_GAME, CH_OPTS, CH_SYNC };
/* what the shell asks the front end to show: a message (msg), a needed file (need), or auto-clone prompt (sync) */
enum { FE_ASK_NONE, FE_ASK_MSG, FE_ASK_NEED, FE_ASK_SYNC };
/* the kinds of a short message (say): any, end of a build, or end of a source sync */
enum { FE_SAY, FE_SAY_BUILD, FE_SAY_SYNC };
/* what a file dialog's answer did (fe_picked) */
enum { FE_PICK_NONE, FE_PICK_SETTING, FE_PICK_GAMES, FE_PICK_ERROR, FE_PICK_STARTED };

enum { FE_MAXLOG = 20000 };

typedef struct {
	char *s;
	unsigned char kind;
} LogLine;

typedef struct {
	char *path, *name;
	const GameExt *ext;
	int dir; /* its folder: an index of Fe.gdirs */
} Game;

/* a child's output, a line at a time */
typedef struct {
	Proc pid;
	int fd;
	char part[4096];
	int npart;
} Child;


typedef struct Fe {
	/* the front end: its name (the configuration's file, the options child's folder), and its short messages */
	const char *prog, *conf_file; /* conf_file: --conf FILE, else NULL: $XDG_CONFIG_HOME/xspe/<prog>.cfg */
	void (*say)(void *ui, const char *s, int kind);
	void *ui;
	int ask; /* FE_ASK_*: the front end shows it, then sets it to FE_ASK_NONE */

	char self[PATH_MAX], src[PATH_MAX];
	MachInfo *machs;
	MachGroup *groups; /* the groups of the machines (cmake/kinds.cmake), each machine's in its group */
	int ngroups;
	int nmach, cur, modei, vkdev, jobs, cc;
	char **kits;
	char (*kitmach)[48];
	int nkits;
	char kitname[256], kitfor[48]; /* the kit's file name for the console and mode kitfor ("ps3 hle") */

	Child b; /* the build */
	int phase, step, total, bmach;
	char bmode[4], bout[PATH_MAX], lastline[512];
	FILE *logf;

	Child r; /* the game that runs */
	char rgame[256], rcons[128];

	LogLine *log;
	int nlog, logtop, follow;

	char games[PATH_MAX]; /* the first folder of games, or "" */
	char **gdirs;         /* the folders of games, in the user's order: games.0, games.1 ... of the configuration */
	int ngdir, *gdir_n;   /* their count, and the games of each */
	int pick_add;         /* the folder that the dialog gives is added to them (else it replaces them) */
	Game *gv;
	int ng, gsel, saveconf;
	int conf_bad; /* the settings could not be written the last time */
	int conf_cut; /* the file is emptied or cut by another program, which is said, and not written here since */
	int gdirs_moved; /* somebody else changed the folders of games in it: the list here is an older one */
	int conf_hold; /* a start goes by pointers into the settings: nothing of others is taken over meanwhile */
	char *conf_base; /* the text of the file as it was last read or written here */
	char msg[1024];

	/* the configuration: NAME=VALUE lines: games, gpu.<machine>, opt.<machine>.<mode>.<option> */
	char **ckey, **cval;
	int nconf;
	char pick_key[256]; /* the setting that a file dialog chooses, or "" for the games folder */

	/* the GPU back ends that this console can build: `--options M MODE --format panel` (build.c) in a child */
	Child o;
	char optkey[48], oerr[512], gpudef[24], gpuv[32][24];
	int ostate, ngpu, gpuok[32]; /* ostate: 0 none, 1 reading, 2 read, 3 an error (oerr) */

	/* the console's own options, from its description (mopts.h) with the build's switches: a made kit's, else
	   the options child's @features */
	char **ofeat; /* the @features of optkey's configuration */
	MOpts mo;
	char mokey[PATH_MAX + 64], moerr[512];
	int mostate; /* 0: the switches are not known yet, 1: read, 2: an error (moerr) */

	/* a game waits for a file that its kit's mode needs (FE_ASK_NEED) */
	MOpt need;
	int need_game, need_go;
	char owner[48]; /* the user's own machine shown now (BASE~N, fe_owner), or "" */
	char need_kit[PATH_MAX], need_cons[128], need_key[256], need_mach[64], need_mode[16];

	/* source tree synchronisation child (--sync ensure|update|branches) or background thread (Android/iOS); the
	   branch that it takes (sync.branch, main when not set) */
	Child s;
	char sync_branch[128];
	/* the branches of the remote (fe_branches_start): BRANCHES[NBR], their state (BR_*) and its message */
	char **branches;
	int nbr, br_state, sync_job; /* sync_job: what the child or the thread does (SJ_*) */
	char br_msg[512];
#ifdef XSPE_SYNC_THREADED
	pthread_t sync_thr;
	volatile sig_atomic_t sync_cancel;
#endif
	int sync_state;
	unsigned int sync_done, sync_total;
	size_t sync_bytes;
	char sync_stage[64], sync_head[16], sync_msg[512];
} Fe;

/* the shell of PROG on the tree SRC (absolute), with this program SELF: the configuration (read when READCONF;
   written on each change when SAVECONF) and the games of GAMES (NULL: the configuration's). The consoles come
   after, from fe_tree_read and fe_tree_take */
void fe_init(Fe *a, const char *prog, const char *self, const char *src, const char *conf_file, int readconf,
	     int saveconf, const char *games);

/* what the source tree SRC has: its consoles, their groups and the sources' commit. fe_tree_read reads them from
   SRC alone, so a thread may read them while the window starts (no other cmk.c or strtok work runs then: the
   options and a console's description need the consoles first); fe_tree_take gives them to the shell, with the kits
   built, and asks for the sources when there are no consoles */
typedef struct {
	char src[PATH_MAX];
	MachInfo *machs;
	MachGroup *groups;
	int nmach, ngroups;
	char head[16];
} FeTree;
void fe_tree_read(FeTree *t);
void fe_tree_take(Fe *a, FeTree *t);
/* the console of that name, in MODE when it has it (NULL: its default) -> 1, or 0 when there is none */
int fe_choose_name(Fe *a, const char *machine, const char *mode);
/* whether A->need expects a directory rather than a single file */
int fe_need_is_dir(const Fe *a);
/* picker mode for A->need: MO_PICK_FILE, MO_PICK_DIR, or MO_PICK_EITHER */
int fe_need_pick_mode(const Fe *a);
/* select the console and mode that A->need belongs to (so the UI can open its settings menu) -> 1 ok, 0 none */
int fe_need_open_console(Fe *a);
/* the log in a file, read as a build's output (--log): its progress too -> 0, or -1 */
int fe_load_log(Fe *a, const char *path);
/* the output that the children have now -> 1 when there was some, or one of them ended */
int fe_read_children(Fe *a);
/* the children stopped, at the end of the program */
void fe_quit(Fe *a);
/* a file dialog's answer for pick_key: ST 1 a path, 2 cancelled, 3 an error (PATH its words) -> FE_PICK_* */
int fe_picked(Fe *a, int st, const char *path);

/* the words */
void fe_title(const MachInfo *m, char *out, size_t size);
const char *fe_mode_title(const char *m);
const char *fe_mode_words(const char *m);
const char *fe_mode_relaxations(const char *m);
const char *fe_gpu_words(const char *v);
const char *fe_cc_words(int cc);
const char *fe_cc_key(int cc);

void fe_log_add(Fe *a, const char *s);
void fe_log_clear(Fe *a);
void fe_find_kits(Fe *a);
const char *fe_kit_for(const Fe *a, const char *machine, const char *mode);
int fe_count_ready(const Fe *a);
const char *fe_cur_mode(const Fe *a);
int fe_default_mode(const MachInfo *m);
void fe_choose(Fe *a, int i);
void fe_find_games(Fe *a);
/* the folders of games: DIR added at the end (-> 0, or -1 when it is there already), folder I taken out, or
   moved by D places; each kept in the configuration, and the games found again */
int fe_gdir_add(Fe *a, const char *dir);
void fe_gdir_remove(Fe *a, int i);
void fe_gdir_move(Fe *a, int i, int d);
const char *fe_conf_get(const Fe *a, const char *key);
/* the mark KEY, commit.<machine>.<mode>.hdX: none, good for the file that this disk has now, or worth nothing: the disk
   has another image, or another file is under the image's name, or the mark says no file (of an older menu) */
enum { FE_MARK_NONE, FE_MARK_GOOD, FE_MARK_OTHER, FE_MARK_REPLACED, FE_MARK_OLD };
int fe_commit_marked(const Fe *a, const char *key);
/* the value of a mark for the file IMAGE as it is now into OUT -> 1, or 0: it is not there */
int fe_commit_mark(const char *image, char *out, size_t size);
/* the name of the options in the configuration (opt.NAME.<mode>.<option>, commit.NAME...): the user's own
   machine shown now (owner, "BASE~N"), else the machine's */
const char *fe_owner(const Fe *a);
/* the user's own machine N (mine.N=BASE, mine.N.name=TITLE): a copy of the choices of the machine shown now
   (M its base) -> N; or taken out with its choices */
int fe_mine_save(Fe *a, int m, const char *title);
void fe_mine_remove(Fe *a, int n);
/* KEY set to VALUE (NULL or "": taken out), and the file written -> 1, or 0: it could not be, which is said */
int fe_conf_put(Fe *a, const char *key, const char *value);
/* the value of FROM under the name TO, FROM taken out: one save, so that no file has both */
void fe_conf_move(Fe *a, const char *from, const char *to);
/* the disks of PRE, "opt.<machine>.<mode>.", with one image each: a --hdX beside a --hdX-rw is taken out, and said */
void fe_disk_one(Fe *a, const char *pre);
void fe_build_start(Fe *a);
void fe_build_stop(Fe *a);
/* a run of KIT with the game G (-1: none, the machine boots its own disks), the options of the configuration, and
   --commit NAME for one disk that Disks marked (commit.<machine>.<mode>.hdX, taken out as it is used) */
void fe_game_start(Fe *a, int g, const char *kit, const char *console);
/* the overlay IMAGE.xov of a disk: 1 with BLOCKS its blocks written (its header), 0 a file that is not an
   overlay, -1 none */
int fe_overlay(const char *image, long long *blocks);
void fe_child_stop(Child *c);
void fe_opts_request(Fe *a);
void fe_mo_refresh(Fe *a, const MachInfo *m, const char *mode, const char *kit);
int fe_play_choices(const Fe *a, const Game *g, int *out, int max, int *hinted_n);
int fe_listed(const Fe *a, int i, int all);
const char *fe_kit_name(Fe *a, const MachInfo *m, const char *mode);
const char *fe_phase_words(const Fe *a, char *buf, size_t size);
const char *fe_sync_phase_words(const Fe *a, char *buf, size_t size);
int fe_opts_shown(const Fe *a, const char *mode, int *needed);
void fe_reload_tree(Fe *a);
void fe_sync_start(Fe *a, const char *action);
void fe_sync_stop(Fe *a);
/* list the remote's branches into A->branches (main first, then by name), on the sync channel */
void fe_branches_start(Fe *a);
/* the branch that the sources follow from now on (sync.branch in the configuration); 0 when NAME is no branch's */
int fe_branch_set(Fe *a, const char *name);

#endif
