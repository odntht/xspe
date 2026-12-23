<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# tools/gui: the kit builder

`tools/gui` builds a kit for people who do not want to use CMake. You choose
a console, read what it is made of, choose a mode and build it. The
program builds `kit.<console>.<model>.<mode>` with the system's `cc`, and
shows each command that it runs and that command's output.

It has these programs:

- `xmb` is the GUI: SDL 3 and FreeType, with the cross bar of RetroArch's
  legacy XMB menu (see [The cross-bar GUI](#the-cross-bar-gui)). On MS-DOS
  it draws on the VGA itself (see [On MS-DOS](#on-ms-dos)). It also has the
  tools of the command line (see [Without a window](#without-a-window)).

The window in Motif's style on X11 and Windows, and the dumb GUI, were
removed on 2026-12-13 (the user's choice). The MS-DOS GUI (`gui.exe`, with
the Welcome, Kit manager, Board, Viewer, ISA and Compiler Explorer tabs)
was removed after them, when `xmb` came to MS-DOS (the maintainer's choice).
`xmb` replaces them all.

```sh
cd tools/gui && make        # xmb: POSIX make, pkg-config, SDL 3 and FreeType
./xmb                       # the GUI
./xmb --build ps3 hle       # the same build with no window
```

The program finds the source tree in this order:

1. `--src DIR`.
2. The working folder, or the first folder above it that has
   `CMakeLists.txt` and `src/sys`.
3. `./src` or `<program>/src` when it already has `CMakeLists.txt` and `src/sys`.
4. The tree the program was built in.
5. Otherwise `<program>/src` (or `./src`), where the GUI can automatically
   clone `https://github.com/scarletnx/xspe.git` via `libgit2` when built
   with `libgit2` support (`--sync ensure|clone|update|status|branches`).

The clone takes one branch (main, or Settings, Sources branch:
`sync.branch` in the configuration) and its last commit only (a shallow
clone, `--depth 1`): about 13 000 objects and 30 MiB, where the whole
history of all the branches was about 88 000 objects, 52 MiB to download
and 1.1 GiB to inflate and hash (2026-12-15). Update fetches the branch's
last commit, checks its tree out and moves HEAD to it; it refuses changed
tracked files and commits of the clone's own, and keeps the untracked files
(`build-kit/`). The branch can be another one: the clone then switches to
it. A full clone (a checkout of your own, or `--depth 0`) is fast-forwarded
on its own branch only, as before. libgit2's local transport refuses a
shallow clone, so a path or a `file://` URL needs `--depth 0`.

xspe does not compile itself yet, so the builder needs the sources: it reads
the tree when it runs, and it builds from that tree.

## Without a window

The tools of the command line are in `cli.c`. `xmb` runs them before it
opens its window: when the command line names a tool, `xmb` opens no
window. There is no separate program for the tools (the maintainer chose
this on 2026-12-13). `make xmbtools` builds the same xmb with no screen
(`nofe.c`) and with the 8x8 letters of `bfont.c` in place of FreeType. It
needs only the system's cc, and libgit2 when it is there. `make check` runs
the tools through `xmbtools`, so the tests need no SDL and no FreeType.

```
xmb --build MACHINE [MODE] [--src DIR] [--out DIR] [--jobs N] [--vk-limits spec|device]
    [--configure-only] [-D NAME=VALUE]...
xmb --list [--src DIR]                      the consoles and their modes
xmb --describe MACHINE [MODE] [--src DIR]   a console, its kit and its parts, as text
xmb --options MACHINE [MODE] [--format lh|gui|panel] [-D NAME=VALUE]...
                                            the CMake files' cache entries (lh: as cmake -LH)
xmb --machine-options MACHINE FEATURES      the console's own options, read from its description
xmb --accuracy MACHINE [MODE]               the accuracy preset and its CMake options
xmb --isa-list ISA|all                      the reading of src/isa
xmb --sync [ensure|clone|update|status|branches] [--url URL] [--branch NAME] [--depth N]
xmb -P SCRIPT | -E COMMAND...               the build's own `cmake -P` and `cmake -E`
```

`-D NAME=VALUE` sets a cache entry after the GUI's own entries, as `cmake -D`
would. For example, `-D XSPE_CTIL_WORKERS=1` runs ctil's searches in one
process.

`--configure-only` runs the CMake files and prints what they decided: the
Lisp files in their order, the kit's C sources and the ctil command. You
can compare that output with a real `cmake` configure.


## Every menu has every row

One list of rows serves every system: PC, console, telephone, and MS-DOS when its
turn comes. A row that a system cannot do is there all the same, in its place, and
grey. It can be reached and read; the line under it says why it is grey ("Needs a
compiler, which this system has not"), and a press on it changes nothing. No row
is left out, and no system has a list of its own.

In the Lisp menu a row names what it needs (`:needs can-build`, `src/lists.lisp`),
and `src/system.lisp` alone says which systems have it. Three tests hold the rule:
`gui_panels` makes each list, dialog and machine's page on each system, holds its rows
and their order against the first system's, and prints how many are grey;
`gui_panels_same` wants the text cases of the C menu (`tests/xmb.txt`) from the Lisp
menu, word for word; `gui_options_same` wants the options that `mopts.c` reads
(`tests/mopts.txt`).

## On MS-DOS

`xmb` runs on MS-DOS with its own back end, `dosfe.c` (`xplat.h`), for a
DJGPP program under a DPMI host (CWSDPMI or HDPMI32). The maintainer chose
this on 2026-12-13, in place of the old MS-DOS GUI (`gui.exe`). The logic
is the same as on the other systems: `xmb.c` and the Lisp of `ui/`,
lowered by ctil. The back end uses these:

- The screen: VGA mode 13h, 320x200 in 256 colours.
- The letters: the 8x8 font that the VGA BIOS already has, found with
  int 10h AX=1130h BH=03h, drawn by `bfont.c` in place of FreeType. The
  bold face has each dot also one to the right. The words outside ASCII
  that xmb has (the middle dot, the em dash, the angle of a path) become
  `-`, `-` and `>`.
- The input: the keys through int 16h (the arrows, Page Up and Page Down,
  Home, End, Enter and Space for OK, Esc and Backspace for Back, Tab and
  Shift+Tab), and the mouse through the int 33h driver (the left button
  presses, the right button is Back).
- The time: `uclock()`.

The facts are in [DOSVGA] and are not checked yet.

The palette holds xmb's own colours exactly (white, black, the accents
and the one colour of each theme), then a 6x6x6 cube and greys. Each
other colour goes to the nearest entry, through `draw.c`'s table of 32768
cells, 5 bits a channel.

The MS-DOS build has the flat look (`XMB_FLAT`, a constant of the build).
These effects are removed, because a VGA in 256 colours or a slow CPU
cannot show them well:

- The background's gradient and its wave: the background is the theme's
  one colour. Look has no Background row.
- The motions: the bar, the column, the lists, the dialogs and the start
  come at once, with no glide.
- The fades: a description shows at once after its wait, and a short
  message shows at full strength for its 4 seconds.
- The shadow under the words, and under the lines of Messages.
- The halo around the chosen option's check.
- The grey dots at the edges of the letters (FreeType's anti-aliasing):
  the 8x8 letters have none.

The layout on 320x200 is the PSP's, at the scale where a line of words is
8 dots, with the items above the bar just under the title. A console's
badge that is too narrow for its name shows fewer letters.

What MS-DOS does not have in xmb:

- No system file dialog: `File picker` in Settings defaults to `Auto`, which
  opens xmb's built-in folder and file browser when the system has no dialog
  (MS-DOS, Android, iOS, or Linux without a desktop portal). Users can also
  choose `Built-in` or `Native` in Settings (`ui.picker`).
- No mouse wheel and no gamepad.
- DOS has no `fork()`, so each command runs to its end with
  `spawnvp(P_WAIT)` (`spawn.c`). Its output goes to a file, and the log
  reads it when the command ends. A build runs one job at a time. Stop
  has nothing to stop, because xmb waits while a command runs.

```sh
make dos        # xmb.exe, with i586-pc-msdosdjgpp-gcc (`make dos DJGPP=...` for another)
make xmbflat    # xmb on SDL 3 with the flat look and the 8x8 letters, to see that look without DOS
./xmbflat --size 320x200
```

`make dos` builds `xmb.exe`, but it is not tested. There is no DJGPP
compiler on the machine this was written on: `dosfe.c` and the other
sources of `xmb.exe` were only checked for syntax with the system's cc,
against stand-in headers. `make xmbflat` draws the same flat look with
SDL. Its letters are `font.h`'s 5x8 font, the stand-in of the BIOS
font, in cells of 8x8.

## On Windows

`make win-xmb` makes `w64/xmb.exe` with MinGW-w64's cross compiler
(`WINCC`, `x86_64-w64-mingw32-gcc` by default), when `WINPKG` names a
`pkg-config` that finds SDL 3 and FreeType for MinGW. Each system has one
code path, chosen when the program is compiled:

- The children (`proc.c`): POSIX has `fork`, `execv`, pipes, `poll`,
  `waitpid` and a process group. Windows has `CreateProcess` with
  anonymous pipes, `PeekNamedPipe` to know that a pipe has bytes (an
  anonymous pipe has no event to wait on), `WaitForMultipleObjects` for
  the build's jobs, and a job object, so that Stop ends what the child
  started too. A stopped child's status is 143 on both (`PROC_STOPPED`).
- The POSIX names that Windows' C library has not (`win/`): `uname`,
  `fnmatch`, `glob`, `realpath` (with `/` between the names), `setenv`,
  `sysconf`, and `mkdir` with two arguments. There are no symbolic links.
- An absolute path is one from `/` or from a drive (`C:/`), in the CMake
  reader and the build (`path_is_abs`).

Tested under Wine 11 (no Windows machine here): `-P` of `regex.cmake` and
`relpath.cmake` gives cmake's output; `execute_process` gives a child's
stdout, stderr, exit code and working folder; a program that is not there
gives 127; `file(GLOB)` and `file(GLOB_RECURSE)` find files from a drive;
`--machine-options` reads the fixture. Not tested: `xmb` on Windows,
and a kit's build there. The build needs a C compiler that the Windows
side can run (`cc` on the `PATH`, or `-D CMAKE_C_COMPILER=...`), and the tree's CMake files and
ctil have not been run on Windows.

## The cross-bar GUI

`xmb` is the GUI of the kit builder. It has the look of RetroArch's legacy
XMB menu ([RETROARCH] in `docs/refs.md`, v1.22.2): the categories (Games,
a category for each group of machines, Making, Messages, Settings) are on
one horizontal line, and the items of the chosen category are in a column
under it. The items before the chosen one go above the line. A choice opens
a list of its own, which comes in from the right while the column moves to
the left.

The groups of machines come from the tree, not from the GUI: each
`machine.cmake` gives its kind (`XSPE_MACHINE_KIND`), and
`cmake/kinds.cmake` gives the order of the kinds, the words of each kind's
group and its icon (docs/machines.md, "The names"). The groups now are Home
consoles, Handhelds, Arcade, Computers, Phones and Miscellaneous (programs
and chips). A group with no machine is not shown. A machine of a kind that
the file does not declare is in the last group, and its item says so. A
tree with no `cmake/kinds.cmake` has one category, Consoles, for all the
machines.

```sh
cd tools/gui && make xmb    # needs pkg-config, SDL 3 and FreeType; fontconfig if it is there
./xmb                       # the window
./xmb --games ~/Games       # the window, with this games folder
```

Most of its logic is the shell in `front.c` (the consoles, the
kits, the games, the configuration, the build, a game, the options child,
a file that a mode needs). The screen, the events, the time and the file
dialogs are a back end's (`xplat.h`), one in each build, chosen when it is
built: `sdlfe.c` (SDL 3), `dosfe.c` (MS-DOS, see [On MS-DOS](#on-ms-dos))
or `nofe.c` (no screen). The command line and
`--shot`'s presses are in `xargs.c`. The drawing and the input are in
`xmb.c`, and a part of its logic is in Lisp (see
[The Lisp UI](#the-lisp-ui)). Its choices go in `xmb.cfg`. They are written
whole into `xmb.cfg.new`, which then takes its name, so a full disk or a
crash leaves the old file. When that fails, the menu and Messages say why.
The menu in Lisp (`src/`) has the same file, and two menus may be open: before a
save the file is read again, and what somebody else changed in it stays, but for
what was changed here too.

### The start

The window shows its first picture before the consoles are read: the
shell reads the configuration, and a job of the back end (`xp_job`: an SDL
thread; at once on MS-DOS and with no screen) reads the tree's consoles,
their groups and the sources' commit (`fe_tree_read`). They land in the
running window (`fe_tree_take`): the bar gets its groups, the category of
the last time (`ui.cat`) comes back unless a key or a press came first, and
the question about the sources comes when there are none. `--shot`,
`--bench`, `--machine`, `--screen`, `--dialog` and `--log` read them at
once, as they need them.

The first pictures are xmb's boot, in its own look: the background fades in
from black with xspe's mark (Wimsy, `dist/mascot.svg`, the PNG that the
build draws for the window's icon) in the middle, then the bar slides in to
its category and the items fade in as the mark fades out. It does not wait
for the consoles or for anything else, and the input works from the first
picture. `--shot` and `--bench` draw the cross bar as it is after it.

The boot's whole pictures also measure the render scale, once. The first
is not timed (it renders the glyphs and makes the texture); the next 4 give
the time of a picture of the screen's whole size (the time goes as the area,
so a picture at a scale S is divided by S squared). Auto is the scale whose
picture fits a frame of a 60 Hz screen, `sqrt(1/60 s / time)`, snapped down
to 1, 3/4, 2/3 or 1/2, from the next picture on; Messages says what it
measured. Settings, Render scale (`ui.rscale=auto|100|75|50`) keeps Auto or
a fixed share. Below 1 the canvas is that share of the screen's dots in each
direction, and the GPU scales it up with a linear filter (the renderer of
[How it draws](#how-it-draws)); the layout and the letters' least sizes
follow it, so the picture has the same layout. A POCO M3 (2026-12-15, its
2340x1080 dots) sits at the budget's edge: one start measured 16.5 ms
(Auto 100%), another more than 16.7 ms (Auto 75%); a desktop is 100%.

### Games folders

The games come from one or more folders. The last item of Games, **Games
folders**, opens their list: each folder with the number of its games, and
**Add a folder**, which opens the folder dialog. Enter on a folder opens a
dialog with **Move up**, **Move down**, **Remove** and **Cancel**. Remove
takes the folder out of the list only. The games of the first folder come
first, each folder's in the order of their names, and a game of a folder
inside another folder of the list is shown once. With more than one
folder, the words under a game name its folder.

The folders are kept in the configuration as `games.0=DIR`,
`games.1=DIR` and so on, in their order. A file with the older `games=DIR`
gives the first folder, and the next change writes `games.0`. `--games
DIR` gives the one folder of this run and does not change the file.

### Disks

A machine whose description declares a run of disks (`:shorthand "--hda"
... :through "--hdd"`, docs/run.md "Disks") gets these rows in its
console's panel:

- **Start it**: the machine starts with no game, from its own disks.
- **Disk hdX**, for each disk chosen: its image, and in the row's words
  its overlay `IMAGE.xov` (read from the overlay's header): the blocks
  changed and not committed, no changes, or a file that is not its
  overlay. Enter opens its choices: choose another image, commit at the
  next run (or keep the changes apart), write in place (`--hdX-rw`) or to
  its overlay, and remove.
- **Add a disk**: an image for the first free letter.

The disks are kept as the options of the run
(`opt.<machine>.<mode>.--hdX` or `.--hdX-rw`). A mark to commit is
`commit.<machine>.<mode>.hdX=<bytes> <seconds> <image>`, for that file alone, by
its size and the time of its last change. The next run gives
`--commit hdX` after IMAGE, and the mark goes. When the disk has another image by
then, or another file is under the image's name, however it came to that, the disk's
row says so, nothing is committed and the mark goes too. A disk with both keys has the image of
`.--hdX-rw`, in its row, for its mark and for the run; the other key is taken out of the settings, and Messages says
so. The mark goes out of the file before the run; when the file cannot be written, nothing is committed and the mark
stays. The kit takes one NAME after `--commit`, so
two marked disks take two runs. A commit cannot be undone: the dialog
says so.

### Memory and cards

A machine whose description declares `-m` (`:shorthand "-m" ... :mib (LO
HI)`) gets a **Memory** row. Enter, then Left and Right step through the
sizes, and Enter keeps one (`opt.<machine>.<mode>.-m=MIB`). The first
size is "Its own": the run gives no `-m`. When the description also gives
the board's banks (`:banks (:simms 2 :bits 32 :table +simm-table+)`, the
table a list or a constant in the machine's own Lisp files, read as
data), the sizes are the rows of that table. The focused row then shows
a picture of the banks: each bank's SIMMs with their size, and an empty
socket as an outline. The row's words say the same ("Bank 0: 2 SIMMs of
16 MiB (4M x 32)"). Without a table, the sizes are the powers of two from
LO to HI.

Each card that a `-device` declares gets a row, On or Off, changed as a
setting is (`opt.<machine>.<mode>.-device#DRIVER=DRIVER`). The run gives
`-device DRIVER` for each card that is on. The cards' properties
(`irq=`, `iobase=`) are not shown yet: each card has its defaults.

### My own machines

A console's panel ends with **Save as my own machine**. It copies the
choices shown (memory, disks, cards, files, flags) to a machine of the
user's own, "My TITLE" (`mine.N=BASE`, `mine.N.name=TITLE`, and the
choices as `opt.BASE~N.<mode>.<option>`). The new machine is listed under
its base in the category, uses the base's emulator, and opens its own
panel, where each change is its own. **Remove my machine** takes out its
choices: the files of its disks stay. A user's machine cannot be renamed
in xmb yet (no text entry): the name is in the configuration file.

### Look

Settings, **Look** opens the choices of the look. Each row changes as a
setting does (Enter, Left and Right, Enter or Escape), and the screen shows
the new value before Enter keeps it:

- **Colours**: the four corners of the background. Electric Blue is
  RetroArch's default (below); Midnight, Forest, Sunset and Graphite are
  xspe's own. Kept as `ui.theme=NAME`.
- **Background**: the gradient and the wave, the gradient alone, or one
  colour (the mean of the corners). The wave's next picture comes 33 ms
  after the last one (as before), and only the rows that it covers are drawn
  again; the gradient and one colour draw nothing while nothing changes. Kept as `ui.bg=wave|gradient|flat`.
- **Categories of the bar**: each category, in the order of the bar. Enter,
  then Up and Down move it, and Left and Right show or hide it. Settings
  cannot be hidden, because this list is in it. Kept as
  `ui.order=games,home,...` (a category by its name: `games`, `making`,
  `messages`, `settings`, or the first kind of a group of machines) and
  `ui.hide=...`. A category that `ui.order` does not name (a new group of
  machines) keeps its own place.

### The legacy look

The values come from RetroArch's `menu/drivers/xmb.c` and
`gfx/gfx_animation.c` (GPL-3.0-or-later; `xmb.c` keeps their copyright
lines):

- The layout is `xmb_layout_ps3`, at a scale of width / 1920: icons of
  128, a horizontal spacing of 192 and a vertical spacing of 64, the top
  margin 272 and the left margin 336, the label 85 after the icon, a value
  670 after the label, the labels at 32 and the sublabels at 22. The chosen
  item is 3 steps under the line, the next ones 5 steps and more, and the
  ones before it go above the line (`xmb_item_y`). A passive icon is at
  half size and at 0.75 opacity.
- A screen held upright gets `xmb_layout_psp` (spacings 250 and 82, the
  left margin 136, the labels at 26 and 18), at width / 1920 * 1.5.
  RetroArch takes this layout only for a screen of 320x240 or less. xspe
  takes it for a phone, and keeps the scale at 0.42 or more and the letters
  at 15 and 12 points or more, so that they can be read.
- The colours are the Electric Blue theme, RetroArch's default
  (`gradient_electric_blue`): one colour at each corner of the screen,
  1,2,67 at the lower left, 1,73,183 at the lower right, 1,93,194 at the
  upper left and 3,162,254 at the upper right. The quad is two triangles,
  as in GL, and each colour changes linearly in each triangle. The words
  are white, with a drop shadow of the colour times 0.3, at 1 to 2 dots.
- Over the gradient is the simple ribbon (`pipeline_xmb_ribbon_simple`):
  a strip of 64 x 64 points that waves with time. Each of its triangles
  makes the colour under it 5% brighter, so a fold of the strip, where
  triangles lie over triangles, is brighter.
- The moves are tweens of 166.67 ms (`XMB_DELAY`): the positions with an
  out-quad ease, the opacities with an out-circ ease. The list fades in at
  the start in 4 times that. A dialog is a black layer at 0.75 opacity
  with its words in the middle.

No file comes from RetroArch or its assets: each icon (the categories,
the actions, the kinds of game, the radios and switches) is drawn in
`xmb.c` from lines, discs, rings and fills, in the flat white style of the
monochrome theme. The console boxes show the console's short name. The
letters are the system's font, through FreeType.

The drawing is light enough for a software rasteriser. The heights of the
ribbon's 4096 points are computed as RetroArch's vertex shader does. Between
two columns of points, each band of the strip lies between two straight
lines, so each column of pixels gets the span of rows that each band
covers: 63 spans for each column. The spans go into a table of
differences, and the pass over the rows adds them up. Each pixel of the
background is written once, with the gradient times 1.05 to the power of
the number of bands over it, from a table. Rows with no band get the
gradient alone. There is no blur, and no pixel is read many times.
`xmb --bench N` draws N pictures and prints the mean time; then N pictures
that only the wave changes, in its rows only (as the window draws them when
nothing else moves), each eighth one drawn whole again at the same time: the
dots must be the same (else the exit status is 1). On the build
machine: 1.4 to 1.5 ms at 1280x720, 0.7 to 0.8 ms at 640x480 (0.16 to
0.19 ms and 0.06 to 0.14 ms with the gradient alone). Of 1.4 ms, about
0.26 ms is the points, 0.29 ms the spans, and the rest the pixels.

### The input

- Keys: Left and Right move along the bar, Up and Down along the column,
  Page Up and Page Down by 8, Home and End to the first and the last item,
  row, button or line of Messages. Enter or Space opens; Escape or
  Backspace goes back (at the top: the Quit dialog). The category of the
  bar at the end is the first one at the next start (`ui.cat`).
- A setting with a value (Jobs at once, Graphics limits, Compiler, Render scale, an on-off option
  of a console) does not change while you move through the list. Enter
  starts the change: the value shows between `<` and `>`, and Left and
  Right (Page Up and Page Down: 8 for a number, the wheel: 1) change it.
  Enter keeps the new value, Escape keeps the old one. While a value
  changes, Up and Down do nothing. A press on the setting keeps the value,
  a press anywhere else keeps the old one. Jobs at once, Graphics
  limits, and Compiler are kept in the configuration (`jobs=N`,
  `vk=device`, `cc=cc` or `cc=xcc`), so the next start has them too.
- A mouse or a finger: a press on a category or an item chooses and opens
  it. A drag across moves the bar, and a drag up or down moves the column
  or the open list. The wheel does the same. The arrow at the left of an
  open list closes it. SDL gives a finger's touches as presses of the
  mouse.
- An SDL gamepad: the pad and the left stick move, A (south) opens, B
  (east) and Back go back, the shoulders move by 8.

`--shot FILE.ppm` runs the real window loop with SDL's offscreen video driver
(unless `SDL_VIDEODRIVER` names another), then writes the picture as a PPM
file:

- `--click` is a press and its release, given to SDL as events. The
  presses go in turn, each after the screen and the dialogs stop fading.
- `--wait` is the time after the last press (400 ms by default). A small
  value shows a fade in its middle.
- `--log` reads a file as a build's output, with its progress.
- `--size 390x800` shows the phone layout.
- With `--shot`, the configuration file is read only when `--conf FILE`
  names it, and written only with `--save`. A test gives its own file, for example
  with `gpu.ps1=voodoo` or `opt.nx.mle.--keys=PATH`.

Its screens and dialogs are `--screen games|consoles|console|build|log|settings`,
`--dialog play|quit`. In `--shot`, the animations use a clock of 1/60 s for
each picture, so the pictures are the same each time; `--wait` is in real
time, so a child (the options child) has its time.

Two more options are for the tests:

- `--key NAME` gives a key to the input, in turn with the `--click`
  presses: `left`, `right`, `up`, `down`, `enter`, `esc`, `pgup` and
  `pgdn`, `home` and `end`. An unknown name stops the program with exit status 2.
- `--dump FILE` writes what the screen shows as text: the bar (the chosen
  category in brackets), the items of the column, the open list with its
  rows (`>` is the chosen one, `info` a row that does nothing, `off` a row
  that is off now), the dialog's buttons and the last short message. With
  `--dump`, `--shot` is not necessary, and the picture is written only when
  `--shot` names a file. The text is written when the moves stop and the
  options child has ended, so that it is the same each time.

`make check-xmb` runs `tests/xmb.sh`: each case runs `xmb` with SDL's
offscreen driver on the tree of the tests (`tests/tree`, machines with no
build), with kits that are shell scripts and games that are empty files,
and compares the text with `tests/xmb.txt`. It does not use the user's
display or configuration.

Not tested yet: the drags and the wheel (`--click` makes only presses), a
real gamepad, a real touch screen, and the window on a display (the tests
use SDL's offscreen driver).

### How it draws

The program writes 32-bit pixels (0x00RRGGBB) into memory, with `draw.h`'s
`Canvas`. When the window surface is 32-bit XRGB (X11, Windows, SDL's
offscreen driver), the canvas is the surface's own pixels, and
`SDL_UpdateWindowSurfaceRects` shows the rows that changed. Elsewhere SDL
makes the window's surface a GPU texture of another format (on Android
GLES2's ARGB8888) and would convert each whole picture to it. There the
canvas is the program's own memory, its changed rows go into a streaming
texture of the canvas's own format (`SDL_UpdateTexture`, no conversion), and
an `SDL_Renderer` draws the texture on the window. A render scale below 1
([The start](#the-start)) takes this renderer on every system, the canvas
at that share of the window's pixels and the texture scaled up with a linear
filter; the renderer's logical size is the canvas's, so the pointer comes in
the canvas's dots.

The letters come from the system's FreeType (`ftext.c`). The fonts are the
system's: fontconfig's choice for `sans-serif` (regular, bold and light)
and `monospace` (the log), when the build has fontconfig. Else the first
file of a fixed list of the usual paths that FreeType can open (DejaVu,
Noto and Liberation on Linux and the BSDs, Arial on macOS, Segoe UI on
Windows). `--font FILE` gives one file for all. When no font is found, the
program stops and names the paths it tried. No font is in the tree.

Each glyph is rendered once for each size and kept. A picture is drawn only
when something changes: an event, a child's output (at most 10 times a
second), a dialog, the screen's loss of its picture, or what moves by
itself (the motions, the fades, a press held, the build's bar while it
configures). With the wave and nothing else moving, a picture 33 ms after
the last one (the old loop's pace: the wave follows the clock, so a slow
computer shows fewer of its pictures, not a slower wave) draws only the rows
of the wave's last and new place (`Canvas.lim`, which every clip stays in);
the other rows keep their dots. A source sync
does not make the window draw more often.

### The Lisp UI

xmb's logic moves to Lisp, in steps. Each step moves one part, and its
test checks the lowered Lisp. The window, the input, the fonts and the
files stay in C. The Lisp reaches them only through `defhost`.

- `ui/package.lisp` and `ui/edit.lisp` are in the package `GUI.UI` and use
  the static subset of `docs/lisp.md`.
- `make xmb` builds `ctil0`, the C99 ctil of `tools/btil`, with the
  system's cc (in about 3 seconds). It then lowers core's `package`,
  `types`, `bits` and `host` files and the files of `ui/` to `ui.c`, with
  the prefix `gui`.
- `ui/xmbhost.h` declares the entries (`gui_ENTRY`) and the host
  functions (`gui_host_NAME`). `uihost.c` has the trap.
- `make check-ui` runs each entry over a table of cases
  (`tests/uitest.c`, `tests/ui.txt`). The answers come from the rules
  above, by hand.

Ported now:

- **edit.lisp**: `ed-next`, the next value of a setting while it changes.
  A number stops at its ends (Jobs at once, the Memory's sizes). A list of
  names goes round (the colours, the background). An on-off value turns
  on an odd step.

Next steps: the keys' routing (`nav`: dialog, edit, panel, column), the
motion (the springs of the bar and the column), and the layout of
RetroArch's legacy XMB. The state moves to Lisp structs, and C only draws
them.

## How a kit is built without CMake

The build's decisions stay in the build's own CMake files. The GUI runs those
files and does not copy any of them.

1. **The compiler.** `-D CMAKE_C_COMPILER=...`'s (from the command line or the
   Settings Compiler picker: `Auto`, `System cc`, or `xcc`), or else `cc` from
   the `PATH`, or else xcc: the one beside this program (a dist's,
   `tools/dist/dist.sh`), then one on the `PATH`. When `CMAKE_C_COMPILER=xcc`
   is chosen, the bundled xcc beside this program is preferred before `PATH`.
   Its `--version` gives the compiler ID (Clang, AppleClang, GNU or
   XCC, as `cmake/xccid.cmake` names it) and the version that the CMake files
   test. xcc links with the cbcaot and the C library beside it
   (`tools/xcc/README.md`, "With no system C compiler"), which is how far a
   kit's build goes with no system C compiler today. Before the CMake files,
   the compiler makes a program of a small C file in `<build>/CMakeFiles`
   (`cctest.c`), as CMake's `project()` checks it: the log says
   `Check for working C compiler: CC - works`, or the compiler's messages
   and its exit status, and the build stops there.
2. **Configure.** `cmk.c` reads the CMake language ([CMAKE]) and runs the
   top `CMakeLists.txt`. It starts with the cache that a first
   `cmake -S SRC -B OUT` would have, plus these settings:
   - `XSPE_MACHINE`
   - `XSPE_MODE`
   - `XSPE_VK_LIMITS` (`spec` by default)
   - `XSPE_MEDIA_HOST=none`
   - `XSPE_WITH_EXPLORE=ON` (the Explore tab runs `KIT --explore`)
   - `XSPE_ENABLE_TESTING=OFF`

   The files run as they do under CMake:
   - `src/files.cmake` picks the machine's areas and switches and writes
     `gen/build.lisp`.
   - `cmake/vklimits.cmake`, `hostcpu.cmake` and `hostgpu.cmake` write the
     build's Vulkan limits, the host CPU (`-march=native` and its cost
     model) and the GPU model into `<build>/gen`. `hostcpu.cmake` builds and
     runs its probe with `cc`, or asks `xcc --host-cpu`.
   - `cmake/ps3.cmake` and the other font files fetch the stand-in fonts into
     the package cache (with `curl` or `fetch`).
   - `tools/ctil/CMakeLists.txt` and `cmake/kit.cmake` declare the targets
     and their custom commands.

   `execute_process` runs the commands those files call, and the log shows
   each one.
3. **Build.** `build.c` builds the target `kit` and what it depends on, as
   Ninja would. It handles these node types:
   - each C source of ctil and of the kit, compiled to an object with `cc`
     (with the `-MD` dependency lists, and with `ccache` when the CMake files
     find it);
   - ctil, linked;
   - the isel plan searches (`cmake/isplans.cmake`, run by this program as
     `cmake -P`);
   - `ctil --emit kit.c` over the machine's Lisp files;
   - the icon header, then the kit, linked.

   Up to `--jobs` commands run at once (by default, one for each CPU). A step
   is done again only when one of these changed: its command, an input's
   modification time, or a header in its dependency list. The stamps are in
   `<build>/gui/stamps`. A build with nothing changed starts no command.
4. **The kit.** `<build>/kit.<console>.<model>.<mode>`, named as
   `cmake/kit.cmake` names it (docs/run.md).

The program also stands in for the `cmake` binary: `CMAKE_COMMAND` is the
program itself. The build's own commands call `cmake -E env`, `-E copy`,
`-E make_directory` and the other `-E` commands, and `cmake -P` for the
plan searches and the icon.

### What still needs CMake

- **FFmpeg.** `cmake/ffmpeg.cmake` builds FFmpeg's decoders from
  `cpmfile.json`'s pins through CPM. That is a separate configure and build
  of another project, and the GUI leaves it out: it sets
  `XSPE_MEDIA_HOST=none`. A kit from the GUI has no MP3, ATRAC, AAC, H.264
  or JPEG decoders. A game that needs one refuses that codec by name.
- **The tests.** ctest and `XSPE_ENABLE_TESTING` are CMake's.
- **The generators** (`-DXSPE_REGEN=ON`, the `*_gen` targets). The window
  sets only the options listed in step 2, and the other options of
  `CMakeLists.txt` keep their defaults; `--build` takes them with `-D`.

The GUI's CMake reader can do what the build's files do. It is not a full
CMake: if a file uses a command the reader does not have, the run stops with
that command's name and its place, and the reader must be extended. Only the
target types the kit uses are built: executables, OBJECT and STATIC
libraries, and custom commands and targets.

## Files

| File | What it is |
|---|---|
| `cli.c`, `cli.h` | The tools of the command line: `--build`, `--options`, `--list`, `--describe`, `--machine-options`, `--accuracy`, `--isa-list`, `--sync`, `-P`, `-E` |
| `front.c`, `front.h` | What the front ends share: the program's path, the source tree and the build folder, the kits built, the children, `--build`, `--accuracy`, `--sync` and `--machine-options`; friendly accuracy presets (`Fast (HLE)` / `Balanced (MLE)` / `Accurate (LLE)`); and the shell of xmb: the consoles and kits, the games and their file extensions, the configuration, the build, source sync, a game and the options child, a file that a mode needs |
| `sync.c`, `sync.h` | Source-tree auto-clone of one branch into `src/` (shallow by default), its update or switch to another branch, and the remote's branches, via `libgit2` (`#ifdef XSPE_HAVE_LIBGIT2`), with an offline/no-libgit2 fallback for MS-DOS and minimal builds |
| `xplat.h` | What xmb needs of a system: the screen, the events, the time and the file dialogs. One back end is in each build |
| `sdlfe.c` | xmb's back end on SDL 3: the window and its canvas, the keys, the mouse, the gamepads and the file dialogs |
| `dosfe.c` | xmb's back end on MS-DOS: DJGPP, DPMI, VGA mode 13h, the BIOS's 8x8 font, int 33h, int 16h |
| `nofe.c` | xmb's back end with no screen, for `make xmbtools`: the tools of the command line only |
| `xargs.c` | What xmb's back ends share: the command line, the picture of `--shot`, the places that a press hits |
| `mopts.c`, `mopts.h` | A console's own options, read from its `define-machine-options` with the build's switches (`--machine-options MACHINE FEATURES` prints them) |
| `xmb.c` | The cross-bar GUI: its bar, column and panels, its pictures and background, its input |
| `metro.c`, `metro.h` | xmb's flat drawing with alpha, and its palette |
| `wave.c`, `wave.h` | a row of the wave's background: the bands over each dot and their brightness from a table, NEON on arm64 (`tests/wavetest.c`, in `make check`, checks it against the plain C) |
| `ftext.c`, `ftext.h` | xmb's letters: the system's FreeType, and the system's fonts through fontconfig or a list of paths |
| `bfont.c` | xmb's letters from an 8x8 bitmap font, with no FreeType: the BIOS's on MS-DOS, `font.h`'s stand-in in `xmbtools` and `xmbflat` |
| `ftlay.c` | The lines of xmb's text for each source of letters: UTF-8, the widths, a line cut with "...", the wraps |
| `icons.c`, `icons.h` | A game's icon from its kind (front.c has the kind of each file name extension), drawn with rectangles and letters |
| `proc.c`, `proc.h` | The children: one interface, one code path for POSIX and one for Windows |
| `win/` | The POSIX headers and names that Windows' C library has not (`winport.c`) |
| `spawn.c`, `spawn.h` | MS-DOS's way to run a command: `spawnvp` to its end, its output to a file |
| `draw.c`, `draw.h`, `font.h` | xmb's picture in memory: the clip (within the part drawn now, `lim`), the PPM of `--shot`, the VGA's palette, and the 5x8 stand-in of the BIOS font |
| `mach.c`, `mach.h` | The consoles and their components, read from the tree; the board's parts; the kit's name |
| `cmk.c`, `cmk.h` | The CMake reader and `-P`/`-E` ([CMAKE]); SHA-512 for `file(SHA512)` ([FIPS180]) |
| `rx.c`, `rx.h` | CMake's regular expressions, with CMake's matching: the first alternative that matches wins, not the longest as in POSIX |
| `sexp.c`, `sexp.h` | Lisp read as data, for a machine's options and `--isa-list`; the index of the tree's `def...` lines |
| `isa.c`, `isa.h` | `--isa-list`'s reading of `src/isa/<isa>`: the definers, the encodings, the contents |
| `tests/` | `make check`: `regex.cmake` run by the GUI against `regex.txt`, which is what cmake 3.31.12 prints; `relpath.cmake` against `relpath.txt`, what cmake 4.5.1 prints for `file(RELATIVE_PATH)`; `proc.cmake` against `proc.txt`, what cmake prints for `execute_process` (its pipes, its status, a folder); `cmakepath.cmake` against `cmakepath.txt`, what cmake 4.3.4 prints for `cmake_path` (`SET` with `NORMALIZE`, `GET`, `ABSOLUTE_PATH`); `srccheck.cmake` against `srccheck.txt`, what CMake 4.3.4's modules answer for `check_c_source_compiles` and `cmake_push_check_state`; `mopts.sh` against `mopts.txt`, the options read from the fixture `mopts/src/sys/t1/main.lisp` for three sets of switches; `options/`, the cache entries `cmake -LH` gives for nx, ps3 and n64 (`golden.sh` makes them), compared with `xmbtools --options`. `pathtest.c`, `port.h`'s split of a path into its folder and last name as POSIX and as Windows and MS-DOS read it (`\` and a drive's `C:`), for `--src` and the local URLs of the sync. `make check-ui`: `uitest.c` against `ui.txt`, the Lisp logic lowered. `make check-xmb`: `xmb.sh` against `xmb.txt`, the cross-bar GUI on the tree `tree/` |
| `build.c`, `build.h` | The configure, the build graph and its jobs |
| `modules/` | The CMake modules the build includes (`CheckCCompilerFlag`, `CheckIncludeFile`, `CheckCSourceCompiles`, `CMakePushCheckState`), written for the reader |
| `fontgen.c` | Makes `font.h` from the misc-fixed 5x8 PCF file |
| `Makefile` | POSIX make: `xmb`, `xmbtools`, `xmbflat`, `win-xmb`, `dos`, `check`, `check-xmb`, `check-ui`, `fonts` |
