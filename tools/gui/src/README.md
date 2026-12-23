# Lisp cross-bar

Enable `XSPE_BUILD_XMB_LISP` in a kit build with a native window and input
host. For example, from the repository root on Linux with Vulkan and X11:

```sh
cmake -S . -B build -G Ninja -DXSPE_MACHINE=ps3 -DXSPE_GPU=vk \
    -DXSPE_WITH_SDL3=OFF -DXSPE_BUILD_XMB_LISP=ON
cmake --build build --target xspe_xmb_lisp
build/tools/gui/src/xspe_xmb_lisp . xspe.conf
```

The two optional arguments are the browser's root and the settings' file. Without
them the menu starts as a player starts it: on `xspe.conf` in the current folder when
it is there, else on the C menu's file, `$XDG_CONFIG_HOME/xspe/xmb.cfg` or
`~/.config/xspe/xmb.cfg` (on Windows with no `HOME`, `%APPDATA%/xspe/xmb.cfg`), else on
a new `xspe.conf`, where a system has no such folder, as a console. The browser starts
in the user's own folder and goes up to the root of it all. Below, `xspe.conf` stands
for that file. A save writes it whole beside itself and renames it, and keeps what
another menu or an editor changed in it meanwhile, but for what was changed here too.
Left and right switch categories.
Use up and down to select a row, Enter to open it, and Escape to return or
quit. Activating a game row resolves its kit path (`kit.<machine>` in
`xspe.conf`, else a sibling `kit.<machine>[.<model>][.<mode>]` executable), adds
the machine's options out of `xspe.conf` (`opt.<machine>.<mode>.<option>`, the C
menu's keys) and either launches it via `host-exec-run` or writes a cross-platform `machine`/`kit`/`game`
handoff file when `--launch-out PATH` (or `launch.out` in `xspe.conf`) is set.

## On Windows

A build by a Windows toolchain takes the same option. A release is made on another
system: the menu is lowered to C there, once for every CPU, and the target's compiler
makes the programs of it (`release.cmake`).

```sh
cmake -S . -B build -G Ninja -DXSPE_MACHINE=cbc -DXSPE_XMB_RELEASE=windows
cmake --build build --target xspe_xmb_release
x86_64-w64-mingw32-clang -O2 @build/xmb-windows/menu.rsp -o xspe.exe
x86_64-w64-mingw32-clang -O2 @build/xmb-windows/builder.rsp -o xmbtools.exe
```

What each needs beside itself:

- `xspe.exe` needs nothing but Windows: `kernel32`, `user32`, `gdi32`, the Universal C
  Runtime, and `xinput1_4.dll` for the pads where it is there. The compiler's own
  runtime is linked in.
- Its letters are Windows' own, read in place: `C:/Windows/Fonts/segoeui.ttf` and
  `segoeuib.ttf`, else `ui.font` and `ui.font.bold`. With neither, they are the menu's
  5 by 8 dots, ASCII alone, and the log says so.
- "Make it" and "Update xspe sources" need `xmbtools.exe` in the same folder. Without
  it both rows are grey and say so. The sources need libgit2 in it, which the caller
  links (`XSPE_HAVE_LIBGIT2`), and an emulator needs a C compiler: a system's own or
  xspe's `xcc`.

## Touch

The raw RGBA touch controller overlay (`src/lib/touch.lisp`, shared by both the
cross-bar and every console kit presenter) draws hollow 1-2 px geometric
outlines (D-pad, A/B/X/Y, L/R, Select, Menu, Start) with zero SDL and zero
alpha-blending passes, only when enabled (`--touch-overlay` or
`touch.overlay=on|1`) or after the first touch in auto mode (`touch.overlay=auto`,
enabled by default on Android kits and interactive XMB runs). On Android, build
the opt-in `xspe_xmb_lisp_apk` target to package `libxspe_xmb_lisp.so` as
`dev.xspe.xmb` (`tools/gui/src/xmb.apk`) via `tools/android/apk.sh`.

The scanner reads the configured folders at startup and after adding a folder.
It skips hidden names and visits two levels below each root. Limits per scan
are 128 directories, 8192 directory queries and 256 matching paths. A limit
or access failure appears in a note above the last line. The extension
memberships, the kinds of games and the 5 by 8 bitmap glyphs come from the
existing frontend at configure time.

On the PS3 (`XSPE_PLATFORM=lv2`, `lv2.cmake`) the bar is the menu of a folder with
kits: `bar.self`, which a small `EBOOT.BIN` starts (`tools/lv2/launch.c`). Cross
opens a row and circle returns. A game starts its kit (`kit.gba`) in the place of
the bar, and the kit's end, or L3 and R3 held for a second in it, starts the bar
again (docs/ps3-host.md).

## A machine's page

A press on a machine opens its page: its modes, its emulator, its games, its
graphics drivers, its own options and what it is. The menu names no machine and no
option. The build reads them out of the machines' descriptions (`machine.cmake`,
and the `DEFINE-MACHINE-OPTIONS` form in `main.lisp`) into tables of the program,
so a system with none of xspe's sources shows the same page. A machine that gets an
option gets its row with the next build.

"Make it" runs xspe's own builder beside the menu (`making.lisp`): the C menu's, as
the program `xmbtools`, which CMake builds into the menu's folder on a computer that
can make programs for itself. The menu looks for it there, then in the sources'
`tools/gui`, or takes `builder=FILE` from `xspe.conf`. The sources are the working
folder or one above it, the menu's own folder or one above it, or `src=FOLDER`. The
build goes to `<sources>/build-kit/<machine>.<mode>`, where both menus find each
other's emulators, and its `gui/log.txt` has every line that Messages shows. One
emulator is made at a time, and the menu stays in use meanwhile. Where there is no
compiler, no sources or no builder, the row is grey and says so.

The same builder fetches the sources and brings them up to date, in Settings
(`sources.lisp`): "Download" where there are none, into `src=FOLDER` or where the
builder would put them, else "Update", and "Sources branch" for the branch that they
follow (`sync.branch`, `main` without it). It needs libgit2, which CMake takes where
pkg-config knows it; a builder without it leaves both rows grey. A folder with changes
or commits of the user's own is not touched, and the row says so.

A computer's memory, cards and disks are rows too (`own.lisp`), and a copy of all
choices can be kept as a machine of the user's own, `mine.N`. The keys are the C
menu's. A disk marked to be committed is committed by the next run only while it has
the file that it had when it was marked, by its size and the time of its last change; the
row and Messages say why when it is not. A disk with both keys, `--hdX` and
`--hdX-rw`, has the image of the second one, in its row, for its mark and for the run.
The mark goes out of the settings before the run. When they can't be written, nothing
is committed, the mark stays, and Messages says why.

An option that only another build has is grey, and names the switch. A build says its
switches in `gen/build.lisp` beside the emulator, as for the C menu; one that says
nothing counts as having none. A value that such a row has in the settings already is
not given to the emulator, which would end at once, and it can be cleared. One that a mode
cannot do without stands first and says "Needed"; a game is not started without it.

## The look

The bar looks as the C menu does (`tools/gui/xmb.c`): the same places, sizes,
motion, signs, colours and wave, with no SDL and no FreeType. In 14 states
(at rest, moving, upright, small, with an open list) the two pictures were the
same dot for dot, drawn with one set of letters.

| File | Role |
|---|---|
| `canvas.lisp` | the picture in memory: boxes, lines, discs, rings, triangles, blended with an opacity |
| `icons.lisp` | the signs, each drawn from those shapes |
| `letters.lisp` | words in the machine's own fonts (`src/lib/truetype.lisp`), each glyph drawn once a size and kept |
| `ground.lisp` | the colours from corner to corner, the wave, and the plain ground with two waves |
| `machines.cmake` | the machines, their groups, modes and graphics drivers, out of each `machine.cmake` at build time |
| `optiongen.lisp` | each machine's own options, out of its `DEFINE-MACHINE-OPTIONS` form at build time |
| `system.lisp` | what each system has, and the sentence for a row without it |
| `rows.lisp` | the table of rows that the picture, the keys, a press and the text cases read |
| `kits.lisp` | the emulators that are here, and the options that each takes |
| `making.lisp` | the builder beside the menu, the messages |
| `sources.lisp` | xspe's sources fetched and brought up to date, and their branch |
| `lists.lisp` | what the lists hold, the settings, the look, the dialogs, what the keys do |
| `own.lisp` | a machine's memory, cards and disks, and the user's own machines |
| `machine.lisp` | a machine's page |
| `words.lisp` | a line put together from parts |
| `look.lisp` | the places, the motion, the bar, its column, an open list, a dialog |
| `parts.lisp` | what a picture's time goes to, while the start measures |
| `splash.lisp` | the mark of the start, which stands for a second |
| `screen.lisp` | the picture as a whole: size, fonts, ground, the choice of the start |

The picture has the window's own dots. Where one with the wave takes longer
than a frame of a 60 Hz screen, the ground is the plain one with two waves;
where that takes longer too, the picture is made smaller and scaled up. The
first start measures it behind xspe's mark, before the menu shows, and what the
menu comes in with stays. The log says what a picture took and its parts:
ground, waves, letters, signs, the rest of the look, its way to the screen.
A file beside the configuration, with `.look` behind its name, keeps the choice
for the next start and under it what was measured. The next start measures again
only for another window size, commit, presenter or other settings here, or when
that file is deleted. A program from a tree with changes, or from no checkout,
keeps nothing. The settings overrule it:

- `ui.bg`: `auto`, `wave`, `waves` (the plain ground), `gradient` or `flat`.
- `ui.rscale`: `auto`, `100`, `75` or `50`, the picture's share of the window.
- `ui.font` and `ui.font.bold`: a TrueType file each. Else the first of the
  usual places that has one is taken; with none, the letters are the 5 by 8
  ones, ASCII alone, and the log says so.

It is drawn again when something of it changes, and 30 times a second while the
ground moves.

Select `XSPE_GPU=sw` for direct
window output or `vk` for Vulkan. On Android the app target produces
`libxspe_xmb_lisp.so` for the native activity. The `adreno` backend uses
KGSL scanout with the kit's matching device model and window host.

For a single offscreen frame with Vulkan or software presentation, supply an
existing output directory as the final argument:

```sh
build/tools/gui/src/xspe_xmb_lisp --headless . xspe.conf /tmp
```
