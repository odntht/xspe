# Running the emulator

## Index

* [Building](#building)
  * [The binary's name](#the-binarys-name)
  * [The kit's compiler](#the-kits-compiler)
  * [The tools' compiler](#the-tools-compiler)
  * [The GPU a run opens](#the-gpu-a-run-opens)
* [Usage](#usage)
* [Mode, time and guest threads](#mode-time-and-guest-threads)
* [Options of every machine](#options-of-every-machine)
* [Shorthands](#shorthands)
* [Disks](#disks)
* [ACPI tables](#acpi-tables)
* [What the command line refuses](#what-the-command-line-refuses)
* [Time](#time)
  * [The files a mode needs](#the-files-a-mode-needs)
* [Settings: options and environment variables](#settings-options-and-environment-variables)
* [The Switch's shared fonts](#the-switchs-shared-fonts)
* [The firmware's flash](#the-firmwares-flash)
* [Keys](#keys)
* [Window, pad and audio](#window-pad-and-audio)
* [Video out](#video-out)
* [Network](#network)
* [The file host](#the-file-host)
* [Scripted input](#scripted-input)
* [Save states](#save-states)
* [Dumps for debugging](#dumps-for-debugging)
* [Explore](#explore)
* [Each machine's page](#each-machines-page)
* [One machine interface](#one-machine-interface)
* [The PS3](#the-ps3)
* [The PS2](#the-ps2)
* [The PS1](#the-ps1)
  * [The PS1's CD drive speed](#the-ps1s-cd-drive-speed)
* [The N64](#the-n64)
* [The GameCube](#the-gamecube)
* [The Atari 2600](#the-atari-2600)
* [The Mega Drive](#the-mega-drive)
* [Input](#input)
* [MS-DOS](#ms-dos)
  * [The PS3 on MS-DOS](#the-ps3-on-ms-dos)
* [Windows 98](#windows-98)
* [The Vita](#the-vita)
* [A synthetic emuMMC](#a-synthetic-emummc)
* [The JVM](#the-jvm)
* [The C bitcode](#the-c-bitcode)
* [Profiling the binary](#profiling-the-binary)
* [Tests that run the binary](#tests-that-run-the-binary)
* [Keeping this document current](#keeping-this-document-current)

The build makes one emulator binary, named after the C prefix, the console,
the CPU model and the mode (`build/kit.ps3.cell.hle` with the defaults, see
[The binary's name](#the-binarys-name)). It holds the machine the build selected
(`XSPE_MACHINE=ps3`), the recompiler for the CPU host (`XSPE_HOST=x86`) and
the presenter for the GPU host (`XSPE_GPU=auto`: raw GPU first on native builds,
widest-coverage GPU API on non-native/CI builds, falling back to `sw`). All of it is lowered from the
description by ctil at build time.

## Building

```sh
cmake -S . -B build -G Ninja && cmake --build build --target kit
```

`cmake/kit.cmake` runs `ctil --emit build/kit.c -R unix,vulkan` over
`XSPE_LISP` (every area, then `src/run`), plus the machine's entry
(`XSPE_MAIN`: `src/sys/ps3/main.lisp`). It compiles the result with the
unix and vulkan resolutes, and with the sdl3 resolute when SDL 3 is
installed (`-DXSPE_WITH_SDL3=OFF` leaves it out; ON without SDL 3 is a
configure warning). The window's icon is `dist/mascot.svg`, drawn at 256 x
256 by `rsvg-convert` (librsvg) when the binary is built
(`cmake/icon.cmake`); without it the configure says so and the window has
the desktop's default icon. Lowering takes about 40 s
and the C compile another 20 s. Without Vulkan headers and a loader, the
binary is not built.

The media layer (`src/lib/media.lisp`, the resolute's `media.c`) decodes the
consoles' audio and pictures with FFmpeg 9.0.2, built from the source
`cpmfile.json` pins (`cmake/ffmpeg.cmake`) with only the decoders a
console's HLE uses: MP3 (the fixed-point one, the same samples on every
machine), ATRAC3, ATRAC3plus and JPEG, and libswscale for pixel formats; no `--enable-gpl` or `--enable-nonfree`, so
LGPL-2.1+. It needs a POSIX shell, make and NASM; configure and build take
about 20 s, and once built for a toolchain it is kept in `XSPE_DEPS_CACHE`
when that names a folder. `-DXSPE_MEDIA_HOST=none` leaves it out: every
decoder then answers that the build has none (docs/media.md; the old
`XSPE_WITH_FFMPEG` still works this cycle, with a deprecation message).

A build is for the machine that builds it unless a build model says otherwise ([build-models.md](build-models.md)):
`-DXSPE_BUILD_MODEL=dynamic` builds for any x86-64 CPU and any conforming Vulkan 1.3 GPU, checked at run time;
`-DXSPE_CPU_MODEL=x86-64-v2 -DXSPE_GPU_MODEL=dynamic` (the preset `portable`) is tuned for an x86-64-v2 CPU and
leaves the GPU to the run. A dynamic GPU build refuses, at start, a device below the Vulkan spec's floor, each
shortfall named.

The configure refuses Clang 22: LLVM 22's x86 code generator miscompiles
vector shifts on AVX-512 targets at -O2 and above, which a build for an
AVX-512 CPU is (`cmake/compilercheck.cmake` says how). Use Clang 23 or
later; `-DXSPE_ALLOW_LLVM22=ON` builds with 22 anyway, with a warning.

### The binary's name

The binary is `<prefix>.<console>.<model>.<mode>`, in lower case
(`cmake/kit.cmake`). The prefix is `XSPE_PREFIX` (`kit`), the console
`XSPE_MACHINE` and the mode `XSPE_MODE`. The model is the machine's main CPU:
`XSPE_MACHINE_CPU` in its `src/sys/<machine>/machine.cmake`, the model that
the window's title also gives. A machine that sets no `XSPE_MACHINE_CPU`
takes the first model of its first guest (`XSPE_<ISA>_MODELS`). A guest
without models gives the name of its ISA. Thus the builds of two machines or
two modes can be in one folder. The CMake target is always `kit`
(`--target kit`, `$<TARGET_FILE:kit>` in the tests).

| Machine | Name with the default mode |
|---|---|
| PS3 | `kit.ps3.cell.hle` |
| PS2 | `kit.ps2.r5900.hle` |
| PS1 | `kit.ps1.r3000a.hle` |
| PS4, PS5 | `kit.ps4.x86.hle`, `kit.ps5.x86.hle` |
| PSP | `kit.psp.allegrex.hle` |
| Vita | `kit.vita.a9.hle` |
| Switch | `kit.nx.a57.hle` (`kit.nx.a57.mle`, `kit.nx.a57.lle`) |
| Switch 2 | `kit.ounce.a78c.hle` |
| N64 | `kit.n64.vr4300.hle` |
| GameCube | `kit.gc.gekko.hle` |
| 3DS | `kit.ctr.arm11.hle` |
| DS | `kit.nds.arm946e.hle` (`kit.nds.arm946e.mle`, `kit.nds.arm946e.lle`) |
| GBA | `kit.gba.arm7tdmi.hle` |
| Game Boy, Color | `kit.gb.gbsm83.hle`, `kit.gbc.gbsm83.hle` |
| NES | `kit.nes.rp2a03.hle` |
| Atari 2600 | `kit.a2600.mos6507.hle` |
| Xbox | `kit.xbox.p3.mle` |
| JVM | `kit.jvm.se21.hle` |

An option that changes the model (`-DXSPE_PPC_MODEL`, `-DXSPE_A32_MODELS`)
changes the name too. On MS-DOS the binary has the same name and no `.elf`
([MS-DOS](#ms-dos)). A build with the tests can make the kit's twin
beside it, `<name>.xcc` (`kit.ps3.cell.hle.xcc`, target `kit_xcc`; [The
kit's compiler](#the-kits-compiler)).

A build is specific to the system that makes it (README, "Builds are
specific to the building system"): the C is compiled with
`XSPE_NATIVE_CFLAGS` (default `-march=native -mtune=native`), and the
Vulkan limits are build-time constants (`XSPE_VK_LIMITS=auto|device|spec|profile|dynamic`,
default `auto`: tries `device` via `vulkaninfo` and falls back cleanly to `spec`
without ending the build, `<build>/gen/vklimits.{lisp,h}`). In a `device` build the binary opens
the GPU the limits were taken from, by its identity ([The GPU a run
opens](#the-gpu-a-run-opens)); `--vk-device` still overrides it. Copy a
binary only to a system with the same CPU and GPU.

### The kit's compiler

`XSPE_KIT_CC` chooses what compiles `kit.c` (`cmake/kitcc.cmake`):

| Value | What compiles kit.c |
|---|---|
| `cc` (the default) | the build's C compiler (`CMAKE_C_COMPILER`) |
| `xcc` | `tools/xcc --native --exe` into an image of the C bitcode, then `tools/cbcaot` into an object of its blocks, linked in kit.c's place with the runtime's library (`cbcaot_lib`) |

With `xcc` the resolutes are still compiled by the build's C compiler, and
the binary keeps its name, so every test of the tree runs on the kit that
xcc built. It needs `-DXSPE_BUILD_XCC=ON`, and runs where `tools/cbcaot`
builds: x86-64 with the unix resolute. The configure refuses the rest,
naming the value given: `XSPE_KIT_CC=gcc is not one of: cc (the build's C
compiler, ...), xcc (tools/xcc and tools/cbcaot)`, `XSPE_KIT_CC=xcc needs
-DXSPE_BUILD_XCC=ON (given OFF)`, and `XSPE_KIT_CC=xcc needs tools/cbcaot,
which builds on x86-64 with the unix resolute; this build is aarch64,
XSPE_PLATFORM=unix` (`kit_cc_*` in `tests/xcc/kitcc.cmake`).

```sh
cmake -S . -B build-xcc -G Ninja -DXSPE_BUILD_XCC=ON -DXSPE_KIT_CC=xcc && cmake --build build-xcc --target kit
```

A build with the tests (`-DXSPE_ENABLE_TESTING=ON`), `-DXSPE_BUILD_XCC=ON`
and `cc`, where `tools/cbcaot` builds, also has the target `kit_xcc`. It
makes the kit's twin, `<name>.xcc` beside the binary: the same binary but for kit.c's object, which xcc and cbcaot
make. `xcc_kit_twin` runs both on the command lines `kit_options` and the
network refusals use, and wants the same exit status and output, so a
machine whose kit no longer builds or answers with xcc shows in its own
tree; in a JVM build `xcc_kit_state` also saves a state on each and loads
each one's in the other ([Save states](#save-states)). `all` does not
build the twin, for it costs xcc, cbcaot and a second link. `run-tests.py`
builds it for its tests.

In a build with `-DXSPE_BUILD_XCC=ON`, `--target kit_cc_report` compiles
the tree's kit.c with xcc (and cbcaot), clang -O2 and gcc -O2 and compares
them ([tools/xcc/README.md](../tools/xcc/README.md#the-kit-compile-report)).

### The tools' compiler

`XSPE_TOOLS_CC` chooses what compiles the build's own compilers, `tools/xcc`
and `tools/ctil` (`cmake/kitcc.cmake`, `cmake/toolscc.cmake`):

| Value | What compiles xcc and ctil |
|---|---|
| `cc` (the default) | the build's C compiler (`CMAKE_C_COMPILER`) |
| `xcc` | xcc: the build's C compiler makes `xcc_cc`, which compiles xcc's C and `tools/xcc/libc` with `xcc --native --exe` into an image of the C bitcode, which `tools/cbcaot` makes an object linked with its runtime (`cbcaot_rt`). ctil: that xcc makes `ctil` and `ctil_moved` from ctil's third stage the same way |

`cc` stays the default until the tools xcc builds are as fast as the build's
C compiler's, or faster. Today (2026-12-09) they are not: xcc built by xcc
runs about 11 times the instructions of xcc built by clang -O2 on a kit's
C, and ctil built by xcc about 9 times those of clang's, so the build's own
lowering is that much slower: a JVM tree's kit.c takes ctil built by xcc
371 billion instructions against 41 billion (31.0 s against 4.1 s here),
and its tests' PPU plans 540 s against 76 s. The gap is the code
`tools/cbcaot` makes of the bitcode.

With `xcc` every later step of the build and every test runs the xcc and ctil
that xcc made (`tools_cc_built` checks it). The bootstrap's own stages stay
the build's C compiler's: `xcc_cc`, ctil's first two stages, and
`tools/cbcaot` with its runtimes, which ctil's second stage lowers (the same
program as the third). The option needs what
`XSPE_KIT_CC=xcc` needs, and the configure refuses the rest in the same
words: `XSPE_TOOLS_CC=gcc is not one of: cc (the build's C compiler, ...),
xcc (tools/xcc and tools/cbcaot)`, `XSPE_TOOLS_CC=xcc needs
-DXSPE_BUILD_XCC=ON (given OFF)`, and `XSPE_TOOLS_CC=xcc needs tools/cbcaot,
which builds on x86-64 with the unix resolute; this build is aarch64,
XSPE_PLATFORM=unix` (`tools_cc_*` in `tests/xcc/kitcc.cmake`).

```sh
cmake -S . -B build-tools-xcc -G Ninja -DXSPE_BUILD_XCC=ON -DXSPE_TOOLS_CC=xcc && cmake --build build-tools-xcc
```

### The GPU a run opens

A `device` build (`XSPE_VK_LIMITS=auto` where `vulkaninfo` succeeds, or
explicit `XSPE_VK_LIMITS=device`) takes its facts from one GPU: the Vulkan limits, formats and driver
bans (`<build>/gen/vklimits.*`) and the GPU cost model (`cmake/hostgpu.cmake`).
The run must open that GPU, and the tests must see no other. What decides it:

* `XSPE_VK_ICD`, a cache variable: the ICD manifest (JSON) of the build's
  GPU's driver. When it is set, every `vulkaninfo` the configure and the
  build run (`cmake/vklimits.cmake`, `cmake/vkdevice.cmake`, the target
  `vk_limits`) runs with `VK_DRIVER_FILES` and `VK_ICD_FILENAMES` naming it
  alone, and every test ctest runs has them in its `ENVIRONMENT` (a test that
  names `VK_DRIVER_FILES` itself, as `present_swgpu` and the window tests do,
  keeps its own): the loader cannot load another driver, so no probe and no
  test touches another GPU. It is pinned at the first configure
  (`cmake/vkgpuid.cmake`): from `VK_DRIVER_FILES` (or `VK_ICD_FILENAMES`) when
  that names one file; else, in a device build, by finding GPU `XSPE_VK_GPU`
  of all drivers in one of the manifests the loader reads (each asked with
  `vulkaninfo --summary`), with `XSPE_VK_GPU` renumbered among that driver's
  GPUs. Only a first configure with neither enumerates every driver; give
  `-DXSPE_VK_ICD=<manifest>` (or export `VK_DRIVER_FILES`) to keep even that
  one from another GPU. On fbsd-srv lavapipe's is
  `/usr/local/share/vulkan/icd.d/lvp_icd.x86_64.json`.
* `XSPE_VK_GPU`: the GPU's index in `vulkaninfo`'s enumeration, among
  `XSPE_VK_ICD`'s GPUs when that is set (default 0).
* `<build>/gen/vkgpu.h`, written by the configure from `vulkaninfo --summary`
  of that GPU: its name, vendorID, deviceID, driverID and deviceUUID. The
  presenter (`tools/ctil/resolute/vulkan/gpupick.h`) and the GPU test runners
  open the GPU with that vendorID, deviceID and driverID, wherever the loader
  enumerates it (among equal GPUs, the one with its UUID, else its index at
  configure; the UUID alone does not decide, as a driver update changes it for
  some drivers). When no GPU of the system has that identity, the run refuses
  to open one: its facts are of a GPU the system does not have.
* `--vk-device <n>` opens device `n` of the run's enumeration instead (a
  value that is no device is said and not used).
* A build with no device (`XSPE_VK_LIMITS=spec`, `profile` or `dynamic`, as a
  `-DXSPE_GPU_MODEL=dynamic` build): `--vk-device`, else the first discrete
  GPU, else device 0. `XSPE_VK_ICD`, when given, still keeps the tests on its
  driver.

At start the presenter says what it opened and why, on stderr:
`present: Vulkan device 0 of 1, llvmpipe (LLVM 19.1.7, 256 bits) (the build's
device)`; the window's title names the device too. The test `present_gpu`
fails when the device it opened is not the build's, `present_gpupick` checks
the choice against stand-in devices, and `hostgpu_vkgpuid` the pin against a
stand-in `vulkaninfo` with two drivers.

## Usage

```
kit [options] IMAGE
```

`IMAGE` is what the build's machine boots: for the PS3 a disc image (`.iso`;
`PS3_GAME/USRDIR/EBOOT.BIN` is booted), a SELF, or a plain PPU ELF. Each
machine's page says what its `IMAGE` is. One `IMAGE` is taken, and
an option may come before or after it.

`kit --help` prints all of this for the build at hand: the build's machine
and mode, the options of every machine, the options of this machine, and the
settings that have no option. It is made from the same declarations as the
parser (`define-options`, `src/run/cli.lisp`), and `tools/ci/check-docs.py`
holds this document to them ("Keeping this document current").

A number may be decimal or hex (`0x...`, `#x...`), and may carry a `k`, `M`
or `G` suffix (`--insns 500M`).

## Mode, time and guest threads

A run's first line (at `--log 1`, the default) says what runs and how:

```
run: machine ps3, mode hle; cpu recompiled (--interp: interpreted); time paced; guest threads on host threads
```

`--help` says the same of the build in its second line (`this build: machine
ps3, mode hle (the build's, -DXSPE_MODE; the machine's modes: hle)`). The
four parts are independent.

**The mode** is the build's, one of three (`-DXSPE_MODE=hle|mle|lle`;
docs/design.md, "HLE, MLE and LLE"). A binary has one mode and no option
changes it:

| Mode | What it is |
|---|---|
| `hle` | Hooking. Known functions of a game (those of its SDK) are replaced by xspe's own. Its only aim is commercial games. |
| `mle` | A traditional emulator. The CPU runs the program, and xspe answers the system's kernel and services. No hardware is modelled. It must run homebrew. |
| `lle` | Full system emulation. The hardware is modelled, and the system's own firmware and boot chain run on it. |

A machine has one, two or all three of them (`XSPE_MACHINE_MODES` in its
`machine.cmake`; the first is the default), and its own page says which
("Each machine's page").

Only the Switch is split in three so far. The other machines' `hle` still
holds their system's services, which are `mle`'s by these definitions
(docs/design.md). The PS3's `mle` runs the firmware's own libraries from a
dump's `/dev_flash` (`--flash`) where its `hle` answers them itself.

**The CPU** is the build's and the run's. A machine whose
`machine.cmake` names the guests its recompiler runs (`XSPE_MACHINE_REC`:
the PS3's PPU and SPUs, the Vita's and the 3DS's A32, the N64's VR4300, the
PS1's R3000A, the PSP's Allegrex, the PS2's R5900) and whose recompiler has a
register map onto the CPU host for its CPU (`src/rec/<guest><host>m.lisp`,
`cmake/recpairs.cmake`, docs/rec.md) runs it by default: `cpu recompiled
(--interp: interpreted)`.
An instruction with no plan still runs through its interpreter inside a
block, so this changes the speed, never the result. The line says how the
CPU is interpreted otherwise: `cpu interpreted (--interp)` for this run;
`cpu interpreted (-DXSPE_MACHINE_INTERP=ON)` for a build that leaves the
recompiler out; `cpu interpreted (no recompiler for this machine on x86)`
for a machine that has none onto the host (`x86` or `i386`, the build's
`XSPE_HOST`), where `--interp` changes nothing. A build with
`-DXSPE_MACHINE_INTERP=OFF` for such a machine is refused when it is
configured, with the reason.

**The time** is the run's: `time paced` (the default) or `time deterministic`
(`--deterministic`). See "Time".

**The guest threads** are the run's too. A build with host threads
(`XSPE_THREADS_HOST=ON`: the PS3's, the Switch's and the N64's default) says
`guest threads on host threads`: each guest thread runs on a host thread, in
parallel (on the N64, the RSP beside the CPU). With `--deterministic`, and in every build without host threads,
the line says `guest threads on the deterministic scheduler`: the guest
threads run in turn on one host thread, the same way every time. Save
states and the PS3's `--watch` need the deterministic scheduler, and are
refused on host threads.

## Options of every machine

The shared options (`*shared-options*` in `src/run/machine.lisp`). A
machine's own are in its page ("Each machine's page").

<!-- options -->
| Option | Default | |
|---|---|---|
| `--headless` | off: a window when a display is there | render offscreen, no window |
| `--touch-overlay` | off | draw the raw touch controller overlay and map touches to pad 0 |
| `--no-gpu` | off | no presenter at all: the machine's GPU still runs, nothing is drawn or shown |
| `--frames N` | 0: no limit | stop after N of the machine's frames (the PS3's flips, the Switch's frames that vi shows, the others' vertical blanks) |
| `--insns N` | 0: no limit | stop after N guest instructions |
| `--dump-frames DIR` | none written | headless: write each frame shown as `DIR/frame-NNNNN.ppm`; refused with `--no-gpu` |
| `--interp` | off: recompiled where the machine has a recompiler onto the host | interpret every guest instruction: the CPU part of the run's first line says which runs ("Mode, time and guest threads") |
| `--deterministic` | off: time paced | time deterministic: the virtual clock alone, as fast as the host goes, the same run every time with the same input; the guest threads on the deterministic scheduler. The host's keyboard and pads are read: `--input-dev none` for two runs to compare ("Time") |
| `--unpaced` | off: time paced | time unpaced: keep host threads, disable real-time frame pacing (run as fast as the host goes) |
| `--log N` | 1 | 0 quiet, 1 boot and summary, more: the machine's |
| `--pad-script FILE` | the keyboard and the first gamepad | pad 0 from a script ("Scripted input") |
| `--pad-route FILE` | none written | a scripted run's input as the guest got it, the live presses merged over the script, as a pad script that replays it ("Scripted input") |
| `--control` | off | wait for commands on stdin between runs ("Scripted input") |
| `--control-log FILE` | no log | with `--control`: log the pad commands with their frames, a pad script; refused without `--control` |
| `--load-state FILE` | none | start from a save state ("Save states") |
| `--width N`, `--height N` | 0: the machine's size | the presenter's size |
| `--peek ADDR` | 0: none | at the end: 64 guest words from ADDR, for a disassembler |
| `--watchdog S` | 60 | after S seconds of running with no new frame, every guest thread's state, once; 0: never |
| `--shot` | off | headless: at the end, the shown frame to `kit-shot.ppm` in the working directory |
| `--video-out MODE` | auto | the video modes the console offers the game: `auto`, the best it has ("Video out"); the only value so far |
| `--net MODE` | loop | the network the console has ("Network"): `loop`, its loopback alone; `off`, none; `lan` and `host`, the host's, in a build with it |
| `--fullscreen` | off: a window the size of the console's mode | the window full screen, at the screen's resolution, the picture in its aspect; refused with `--headless` and `--no-gpu` |
| `--help` | off | print the build's machine and mode, the options and the settings, and exit |
| `--explore FILE` | none: a game runs | a kit built with `-DXSPE_WITH_EXPLORE=ON`: the main CPU's program in FILE through the kit's recompiler, the host code on stdout, no IMAGE ("Explore"); refused in a kit without it |
| `--acpi-oem-id ID` | `XSPE` | a machine with ACPI tables: the OEM ID of every table and of the RSDP ("ACPI tables") |
| `--acpi-oem-table-id ID` | `XSPE` and the signature | a machine with ACPI tables: the OEM Table ID of every table |
| `--acpi-oem-revision N` | 1 | a machine with ACPI tables: the OEM Revision of every table |
| `--acpi-creator-id ID` | `XSPE` | a machine with ACPI tables: the Creator ID of every table |
| `--acpi-creator-revision N` | 1 | a machine with ACPI tables: the Creator Revision of every table |
| `--acpi-tables FILE` | none: the machine's tables | a machine with ACPI tables: dumped tables served in their place, pointers and checksums made again |
| `--acpi-merge FILE` | none | a machine with ACPI tables: dumped tables over the machine's, each in place of its signature's, an SSDT added |

Examples:

```sh
# a game in a window (a gamepad or the keyboard is pad 0)
build/kit.ps3.cell.hle game.iso
# 300 frames offscreen, each written as a PPM
build/kit.ps3.cell.hle --headless --deterministic --frames 300 --dump-frames frames game.iso
# a test program, its TTY in a file
build/kit.ps3.cell.hle --no-gpu --deterministic --tty tty.log test.ppu.self
```

## Shorthands

QEMU names a machine's media and firmware the same way on every machine
(`-hda`, `-cdrom`, `-bios`), and so does the kit, with two dashes: a
shorthand is the thing of that machine most like what QEMU means by it.
`--hda` is the first hard disk, or what the machine has for one (an
S/370's DASD, a Quadra's SCSI disk); `--cdrom` the disc of its CD-ROM
drive. The catalog (`*shorthands*` in `src/run/machine.lisp`):

| Shorthand | What it stands for |
|---|---|
| `--hda FILE` .. `--hdz FILE` | a hard disk: the first, the second, .. |
| `--cdrom FILE` | a CD-ROM drive's disc |
| `--fda FILE`, `--fdb FILE` | a floppy disk |
| `--sd FILE` | an SD card |
| `--bios FILE` | the firmware's ROM image |
| `--vgabios FILE` | the video card's option ROM image, QEMU's `romfile=` |
| `-m SIZE` | the RAM's size: MiB, or with a suffix M, G or T (MiB, GiB, TiB), as QEMU's `-m` |

A machine declares the ones it takes among its options, each with what it
becomes there (its page's table), `(:shorthand "--cdrom" VAR "FILE"
"what")`, or a run of them with `:through "--hdz"` (VAR then an array,
one element each); `-m`, the one shorthand with one dash as QEMU spells
it, with `:mib (LO HI)`, the sizes it takes in MiB. Every other one is refused by name, with what it is
and the ones the machine takes:

```
$ build-n64/kit.n64.vr4300.hle --cdrom game.iso rom.z64
kit: --cdrom (QEMU's shorthand for a CD-ROM drive's disc) names nothing this machine has; it takes no shorthand; kit --help lists the options
```

A firmware file with a usual place (a package's `share/qemu`) has that
place as its default: lib's `arg-path` reads the option's path, else the
first default that opens. A medium is read-only by default: a disk's
writes go to its overlay (next section), a CD-ROM's disc takes none.

## Disks

A disk's image is never written unless the command line says so
(`src/dev/storage/blk`; the maintainer chose this on 2026-12-13). On the
machines whose disks take `:rw` (xpsh266, q35):

| Option | Where the disk's writes go |
| --- | --- |
| `--hdb FILE` | `FILE.xov`, the overlay beside the image. Each write goes to it at once. The next run with the same image loads it and goes on: the changes add up over runs. |
| `--hdb-rw FILE` | The image itself, opened read-write. Refused (no writes, said) for an Android sparse image and a compressed CKD image (`CKD_C370`), and while `FILE.xov` exists: its blocks would hide the new ones. |
| `--commit` | Before the run starts, each disk's overlay is written into its image, then removed. |
| `--commit NAME` | The same for one disk: `hda`..`hdz`, or the image's path as the command line gives it. NAME is the argument after `--commit`: put IMAGE before it. A NAME that names no disk is said, and nothing is committed. |

An overlay is a sparse host file: a 64-byte header (the magic
`XSPEXOV1`, the block size, the image's bytes and blocks, the blocks
written), a map of a bit a block, then each block written at its offset
from the first 4096 bytes past the map. An overlay made for another image
(another size or block size) is left as it is, and the writes then last
the run, as they do when the file cannot be made. A disk over 128 GiB
takes no overlay: write it in place, or its writes are aborted.

A save state has the machine's memory in it, not its disks. It records the
disks it was made with, in their order: the drive, where the writes go, the
image's size and block size, and its name without the folder. In a run where
one of these differs the state is refused, in a line with this run's disk
and the size and the place of the writes on both sides, and nothing is
written to a disk: with `--hdb-rw` on one side only, say, or with a disk
more. Where they agree the disk goes on as its file is now, with what
the guest wrote after the state was made, and the load says so: the
machine's memory may then be older than its disk, as after a power cut. For
a state and a disk that belong together, copy the image and its `.xov` when
you save. Writes that last the run are in the state.

```
$ build-xpsh/kit.xpsh266.pentium2.lle --bios upd.bin --hdb win98.img fd14.img
blk: win98.img: its writes go to win98.img.xov
$ build-xpsh/kit.xpsh266.pentium2.lle --bios upd.bin win98.img --commit hda
blk: win98.img: its overlay committed, N blocks
```

xmb (`tools/gui`) lists the disks of a machine in its console's panel.
Each disk shows its image and its overlay: the blocks changed and not
committed, no changes, or a file that is not its overlay. A disk can be
marked to commit at the next run (`--commit hdX` after IMAGE, one disk
for each run), set to write in place (`--hdX-rw`), changed or removed.
A machine with disks also starts with no game, from its own disks.

## ACPI tables

A machine with ACPI tables (a PC: q35) makes them with `src/lib/acpi`
and takes the same options as every other one (`*acpi-options*` in
`src/run/machine.lisp`; it names `(:acpi)` among its options). They let
a run look like a real board's firmware:

| Option | What |
|---|---|
| `--acpi-oem-id ID` | the OEM ID of every table and of the RSDP, up to 6 characters (default `XSPE`) |
| `--acpi-oem-table-id ID` | the OEM Table ID of every table, up to 8 characters (default `XSPE` and the table's signature) |
| `--acpi-oem-revision N` | the OEM Revision of every table (default 1) |
| `--acpi-creator-id ID` | the Creator ID of every table, up to 4 characters (default `XSPE`) |
| `--acpi-creator-revision N` | the Creator Revision of every table (default 1) |
| `--acpi-tables FILE` | dumped tables served in place of the machine's |
| `--acpi-merge FILE` | dumped tables over the machine's: each in place of the machine's table of its signature, an SSDT added |

A dump is binary tables one after another (what `iasl` and acpiasm
write), ACPICA acpidump's text, or a RAM image (its RSDP found). Its
RSDP, RSDT and XSDT are made again, the FADT's FACS and DSDT pointers
pointed at the set's, every checksum and the firmware's table-loader
script made again (`src/lib/acpi/dump.lisp`). Addresses inside dumped
AML are not moved. The defaults stay `XSPE`, not QEMU's `BOCHS`/`BXPC`:
the tables are this kit's, and a guest that keys on QEMU's IDs should
not take them for QEMU's; the options give any board's.

```
$ build-q35/kit.q35... --bios bios-256k.bin --acpi-oem-id DELL --acpi-oem-table-id CBX3 --acpi-merge dell.dat disk.iso
```

## What the command line refuses

Nothing wrong on the command line is taken silently. Each refusal is one
line, the only thing the binary writes, on stderr, and the exit status is 2.
The line names the value given, and for an option the binary does not have,
the one it is near:

```
$ build-ps1/kit.ps1.r3000a.hle --bioses scph1001.bin game.cue
kit: unknown option --bioses (did you mean --bios?); kit --help lists the options
$ build-ps1/kit.ps1.r3000a.hle --cpi 0 game.cue
kit: --cpi takes 1 to 64, and was given 0; kit --help lists the options
```

| Refused | The line |
|---|---|
| an option no declaration has | `unknown option --bioses (did you mean --bios?)` |
| a value that is not a number | `--frames needs a number, and was given 'abc'` |
| a value that is not there | `--frames needs a number, and the command line ends after it` |
| a number outside the option's values | `--cpi takes 1 to 64, and was given 0`; `--rdram takes 4 or 8, and was given 5` |
| a second `IMAGE` | `a second IMAGE, 'b.iso', after 'a.iso': one IMAGE is taken, and an option's value goes right after the option` |
| no `IMAGE` | `no IMAGE given (kit [options] IMAGE)` |
| no file that the build's mode needs | `--bios FILE is needed in this build's mode, lle: a BIOS image (512 KiB) instead of the HLE BIOS` ([The files a mode needs](#the-files-a-mode-needs)) |
| an option that would do nothing | `--dump-frames writes the frames the presenter shows, and --no-gpu opens none: no frame would be written` |
| options a machine does not take together | the machine's own line (its page) |
| a shorthand the machine does not take | `--cdrom (QEMU's shorthand for a CD-ROM drive's disc) names nothing this machine has; it takes no shorthand` ([Shorthands](#shorthands)) |
| `--explore` in a kit built without it | `this kit was built without --explore (-DXSPE_WITH_EXPLORE=ON puts it in a build)` |
| `--explore` in a kit whose CPU it cannot show | `--explore shows what the recompiler makes of the main CPU's code, and this kit has none: ...`, with the reason ([Explore](#explore)) |

A value is never clamped or replaced: an option's values are declared with
it (`:range`, `:one-of` in `define-options`), and the machines'
`machine-options-check` refuses the combinations that would leave an option
without effect. Tests: `run_options` (a test machine, every refusal) and
`kit_options` (the build's own binary).

The run ends at a limit, when the process exits, at a fault, at a deadlock
(every thread waits on something nothing will do), when the window is
closed (also while the program does not flip), or on SIGTERM or SIGINT
(`run: stopped by signal 15`). A run that does not get back to its loop
within 5 s of the signal ends anyway, and a second signal ends it at once, saying so; one within 200 ms of the
first is the same request (coreutils' `timeout` signals the program, then its process group).
It ends with a summary:

```
run: instructions 1164000000, threads 15, flips 300, draws 0, clears 0, transfers 0, blits 0, frames the CPU wrote 0
run: todo calls 0, unknown calls 0
run: virtual 11.64 s, real 9.39 s; fps emulated 25.76, real 31.94; 123 M instructions/s
run: blocks 69411, entered 153025937, native 356701, interpreted 365554, code cache full 0
```

The first line's counts come from the RSX, with or without a presenter:
*draws* and *clears* the 3D engine's, *transfers* the NV0039 copies, *blits*
the NV308A uploads and NV3089 scaled blits, and *frames the CPU wrote* the
flips that show a display buffer whose bytes changed since its previous flip
with no RSX write into it (a PPU thread's or an SPU's: a frame not drawn by
the RSX). Two lines follow when they apply: `run: first draw in frame N`
and `run: first flip showing more than one colour: N`.

Either SPU option is said at boot (`run: the SPUs interpreted, the PPU
recompiled (--spu-interp)`, `run: every recompiled SPU block checked
against the interpreter (--spu-lockstep)`). With SPUs running, a line
counts their blocks (`run: spu blocks N, found
by content N, new epochs N, entered N, instructions in them N, natively N`:
docs/rec.md,
"Code in a guest's own memory"); with `--spu-lockstep`, one says what the
check found (`run: spu lockstep: blocks checked N (N up to a call into
the machine), mismatches N, stale N`), each mismatch said as it happens
with its SPU and block (docs/rec.md, "The SPU").

*todo calls* counts calls of HLE functions and syscalls that have no body
yet, and *unknown calls* counts calls of imports or syscalls the HLE does
not know. Each is logged when called (`hle: TODO ...`, `hle: unknown NID
...`), and the program goes on with the HLE's default result. *fps
emulated* is flips per virtual second, *real* flips per host second. The
last line counts the recompiler's blocks and the static instructions it
translated natively or through interpreter calls, and the times its code
cache was full and dropped every block (each block is translated again
after that: a number that grows during a run means the cache is too small).

The exit status is 0 for a limit or an exit, 1 when the image did not boot
(or a state did not load), 2 for a refused command line ("What the command
line refuses"), 3 for a fault or a deadlock, and 128 + the signal for
SIGTERM or SIGINT.

## Time

The machine keeps time on a virtual clock (`src/sys/ps3/lv2/thread.lisp`).
It advances one microsecond per 100 guest instructions run, and jumps to
the next deadline (a sleep, a timeout, a timer, the next vblank) when no
thread is ready. Vblanks (at the video mode's rate: 59.94 Hz, 50 Hz at
576), the audio periods and the system times the game reads are all on it.

A run's first line names which of the two it is, `time paced` or `time
deterministic`:

* **Paced** (the default): the virtual clock is not allowed to run more
  than 2 ms ahead of real time (`src/run/pace.lisp`). Each scheduler run
  stops at the pace limit (`*sched-until*`), and the loop sleeps until real
  time catches up. A machine fast enough for the game thus runs it at real
  speed: vblanks at the mode's rate in real time, an idle game sleeping. A slower one never
  waits; its clock falls behind, as a loaded console's would.
  Every machine's run (the shared run loop, `src/run/machine.lisp`) ends a
  paced run with a line that says whether it kept up: `run: paced, kept up
  with real time: virtual 5.01 s in real 4.99 s` when its virtual time was at
  least 98% of the real time it took, else `run: paced, fell behind real
  time: virtual 2.31 s in real 5.00 s, 0.46 of real speed`. The control mode
  (which waits for its commands in real time) has no such line.
  A kit built with a frame table (`cmake/hostisa.cmake`, docs/hostisa.md,
  "The run time") paces by frames instead: each guest frame runs at once,
  up to `*frame-ahead*` (100 ms) of virtual time, and the loop waits once
  between frames, to the table's start (the vblank it aims at less the
  frame's lead, or the virtual clock's due time), watching the back ends'
  fds. `--frame-table 0` keeps the 2 ms pace; `--frame-stats 1` says
  the frames' latency at the exit. DOS has no table yet.
* **Deterministic** (`--deterministic`): the virtual clock alone, as fast
  as the host goes. The same image and options give the same instructions,
  flips and frames every time; the tests use it. The option also puts the
  guest threads on the deterministic scheduler ("Mode, time and guest
  threads"). A deterministic run can be played, so the host's keyboard, pads
  and pointer are read, and the run says so: with the `evdev` back end a key
  typed in another program is the guest's too. Two runs that are to be
  compared take `--input-dev none`: their input is then a script's or the
  control mode's ("Scripted input"), or none. On the PS3 the guest's date and
  the PPU's time base (`mftb`) are the host's on host threads, and a fixed
  date and the virtual clock's on the deterministic scheduler
  (`src/sys/ps3/main.lisp`).

### The files a mode needs

A path option names the modes that need it, after its words:
`(:path "--bios" VAR "FILE" "what" :needs (:lle))` (a path shorthand takes
the key too). The modes are `:mle` and `:lle`: `hle` replaces the system's
own code, so it needs no file of it, and a `:needs` that names `:hle` stops
the build. In a kit of one of those modes, a run without the option is
refused before the machine boots, in one line (above); in the other modes
the option stays optional. `--help` needs no such option.

| Machine | Option | Needed in | Why |
|---|---|---|---|
| ps1 | `--bios` | `lle` | the R3000A starts at its reset vector BFC00000h, in the BIOS ROM ([PSXSPX], "Memory Map") |

The GUIs read the same declaration from the machine's `main.lisp` before
the kit is made (`tools/gui/mopts.c`), and ask for such a file before a
game starts (`tools/gui/README.md`). Test: `run_needs` (a test machine built
as `lle`: refused without the option, booted with it, `--help` without it).

## Settings: options and environment variables

Options that configure the platform rather than the machine are *settings*.
Each is declared once, with the option that sets it: a subsystem's
`define-host-setting` (`src/core/host.lisp`), whose option is its name in
lower case, each `_` a `-` (`VK_DEVICE`: `--vk-device`, `FS_ROOT`:
`--fs-root`), or `(:setting "--flash" "FLASH" ...)` among a machine's
options. Every binary takes the options of the settings its subsystems
declare: a machine's parse lists them last in `--help`, as the options of
the platform, and the entry of any other program (a test's, say) hands them
on before its body runs (`src/core/setting.lisp`), its other arguments its
own. Either hands the option's value to the platform with
`host-arg-setting`, which keeps it for the resolutes under its name
(`tools/ctil/resolute/common/setting.h`). A
resolute that does not read that store yet reads a setting as the
environment variable `<PREFIX>_<NAME>`, which the platform sets from the
option too (the option wins); those reads go one resolute at a time
(`tools/ci/getenv-left.txt`), and `--help` names a setting's variable in
`[ ]` at the end of its option's line until then. The machine's own words
(`--net`, `--video-aspect`, `--video-out`, ...) are options alone: no
variable sets them. These are the settings of every machine; a machine's
own are in its page ("Each machine's page").

<!-- settings -->
| Variable | Option | |
|---|---|---|
| `KIT_PRESENT_DUMP` | `--dump-frames` | the directory headless frames go to (default: none written) |
| `KIT_PAD_SCRIPT` | `--pad-script` | a pad script ("Scripted input"; default: none) |
| `KIT_PAD_ROUTE` | `--pad-route` | where a scripted run's input is written as a pad script ("Scripted input"; default: none written) |
| `KIT_PAD_LIVE` | `--pad-live` | a pad script read as live input, merged over a scripted run's script as the keyboard and the gamepad are, its line `close` the window's close button: the tests' hand (default: none) |
| `KIT_INPUT_DEV` | `--input-dev` | `none`: the host's keyboard, pads and pointer are not read, whichever the input host; in a build with the `evdev` one also input device paths, comma separated (default: every device; `evdev`: `/dev/input/event0` to `event31`, those that open). A path in another build is refused |
| `KIT_INPUT_GRAB` | `--input-grab` | a build with the `evdev` input host: `1` takes each device exclusively with `EVIOCGRAB` (default `0`: shared) |
| `KIT_JOY` | `--joy` | MS-DOS, the dos input back end: the gameport's form, `2x2` (two joysticks, A pad 0 and B pad 1, two axes and two buttons each), `4axis` (one stick of four axes and four buttons, as the CH Flightstick and ThrustMaster FCS) or `none` (the port not read) (default `2x2`; no card or no stick: not read) ([hid.md](hid.md), "The dos back end") |
| `KIT_JOY_MS` | `--joy-ms` | MS-DOS: the axes are timed at most every this many milliseconds (a measure takes up to 1.2 ms; the buttons are read at every poll) (default 8) |
| `KIT_JOY_CAL` | `--joy-cal` | MS-DOS: each axis's ends and centre in microseconds, `lo:mid:hi`, A-X, A-Y, B-X, B-Y apart by commas (default: the centre measured at start, the stick let go, the ends from the pot's model and widened by what is seen) |
| `KIT_CONTROL_LOG` | `--control-log` | a file the control mode's pad commands are logged to (default: none) |
| `KIT_LOAD_STATE` | `--load-state` | a save state to start from (default: none) |
| `KIT_FS_ROOT` | `--fs-root` | the root of the guest's file systems on the host (default `./kit-fs`); with `--deterministic` and no root given, a fresh, empty directory (under `$TMPDIR` or `/tmp`), removed at exit, so that a run does not depend on what an earlier one saved. A deterministic run holds the root it is given alone: a second run on it, or a deterministic one on a root in use, is refused; runs that are not deterministic may share one |
| `KIT_SHADER_CACHE` | `--shader-cache` | on Unix and Win32: persistent on-disk shader cache directory, or `0`/`off`/`false`/`none` to disable (default `<fs-root>/shader-cache`, i.e. `./kit-fs/shader-cache`). The shaders of each build of the kit lie in a folder of its own there; when a new build makes one, the least recently used go until three are left. The `.bin` files beside those folders, `./kit-fs/shader-cache/*.bin`, are the driver's compiled pipelines, which come again, and shaders that kits before the folders kept, which no kit reads any more: they can be deleted while no kit runs |
| `KIT_VK_DEVICE` | `--vk-device` | the Vulkan physical device by index (default: the build's GPU by its identity in a device build, else the first discrete GPU; [The GPU a run opens](#the-gpu-a-run-opens)) |
| `KIT_VK_OFF` | `--vk-off` | keys turned off as the driver table (`tools/ctil/resolute/vulkan/bans.h`) turns them off, a comma list: an extension (`VK_KHR_push_descriptor`, `VK_KHR_dynamic_rendering_local_read`, `VK_EXT_depth_clip_control`, ...) or a command (`vkCmdPushDescriptorSet`); the planner takes another plan (a test of it; default: none) |
| `KIT_VK_UPLOAD_CHUNK` | `--vk-upload-chunk` | the upload buffer in allocations of at most this many MB (a test of the split; default: the driver's maximum allocation) |
| `KIT_VK_UPLOAD_HOST` | `--vk-upload-host` | a Vulkan build: `1` keeps the upload buffer in host RAM instead of device-local host-visible memory (default `0`: device-local when available) |
| `KIT_VK_PIPELINE_RECORDS` | `--vk-pipeline-records` | a folder that receives each graphics pipeline's state (`pipeline.txt`, `device.txt`, and `.spv` shaders) before driver creation, kept on driver error or crash for standalone replay (default: none) |
| `KIT_VK_SYNC_WRITEBACK` | `--vk-sync-writeback` | a Vulkan build: `1` waits for each GPU readback synchronously instead of reading asynchronously (default `0`: async) |
| `KIT_PRESENT_MODE` | `--present-mode` | a Vulkan build: the initial present mode (`fifo`, `mailbox` or `immediate`; default: the presenter's choice) |
| `KIT_PRESENT_TIMING` | `--present-timing` | a Vulkan build: enable present timing telemetry (default: off) |
| `KIT_MTL_DEVICE` | `--mtl-device` | a Metal build: the Metal physical device by index (default `0`: the system default / first Metal 4 device) |
| `KIT_MTL_OFF` | `--mtl-off` | a Metal build: features turned off, a comma list of names or `0x` keys (default: none) |
| `KIT_MTL_ARCHIVE` | `--mtl-archive` | a Metal build: path to a Metal binary archive loaded and updated with compiled pipelines (default: none) |
| `KIT_MTL_CAPTURE` | `--mtl-capture` | a Metal build: write a Metal GPU capture trace document to this path (requires `MTL_CAPTURE_ENABLED=1`; default: off) |
| `KIT_DX12_ADAPTER` | `--dx12-adapter` | a build with the dx12 resolute: the DXGI adapter by index (default: the first hardware one that makes a Direct3D 12 device, else a software one); a value that is not a number is refused, `invalid KIT_DX12_ADAPTER=<value>` |
| `KIT_DX12_OFF` | `--dx12-off` | a build with the dx12 resolute: features turned off, a comma list of names or of `0x` keys (default: none) |
| `KIT_DX12_DEBUG` | `--dx12-debug` | a build with the dx12 resolute: `1` turns Direct3D 12's debug layer on, where the SDK layers are installed (default: `0`, off) |
| `KIT_DX12_DEBUG_INFO` | `--dx12-debug-info` | a build with the dx12 resolute: the debug layer's information messages are printed too (default: errors and warnings alone) |
| `KIT_DX12_UPLOAD_HOST` | `--dx12-upload-host` | a build with the dx12 resolute: `1` keeps the upload ring in system memory (default: `0`, in the GPU's own memory where Direct3D 12 offers an upload heap there) |
| `KIT_DXIL_DLL` | `--dxil-dll` | a build with the dx12 resolute: the `dxil.dll` that signs shaders (default: the newest under the Windows Kits' `bin`) |
| `KIT_HSA_RUNTIME` | `--hsa-runtime` | a build with the hsa resolute: ROCm's HSA runtime library (default: `libhsa-runtime64.so.1`) |
| `KIT_AMDGPU_DEVICE` | `--amdgpu-device` | a build with the amdgpu resolute: the amdgpu render node it opens (default: the first of `/dev/dri/renderD128` to `renderD191` whose driver is amdgpu); a node given is the only one tried: one that does not open, or is not an amdgpu node of the build's GPU family, is refused by name with the error |
| `KIT_D3DKMT_ADAPTER` | `--d3dkmt-adapter` | a build with the `d3dkmt` resolute: the matching WDDM adapter by index (default: the first matching vendor adapter found via `D3DKMTEnumAdapters2`) |
| `KIT_STATS` | `--stats` | the frame statistics (submits, dispatches, uploads, waits) printed every N presents (default `0`: none) |
| `KIT_PAR_WORKERS` | `--par-workers` | the worker threads that run the description's independent loops ([docs/ctil.md](ctil.md#independent-loops): the software rasterizer's vertices and tiles, `XSPE_GPU=sw`); 1 runs them on the calling thread alone (default: the online CPUs, at most 32) |
| `KIT_FRAME_TABLE` | `--frame-table` | on Unix and Win32: `0` disables the build's frame deadline wait table and keeps the 2 ms pace (default `1`: enabled) |
| `KIT_FRAME_CRTC` | `--frame-crtc` | on Unix and Win32: frame deadline phase source, `real` (display vblank) or `fake` (synthetic) (default: automatic) |
| `KIT_FRAME_STATS` | `--frame-stats` | on Unix and Win32: `1` prints frame pacing latency statistics at exit; `2` also logs GPU submission stats on Vulkan (default `0`: off) |
| `KIT_SHADE_DEBUG` | `--shade-debug` | a number the machine's presenter reads for a debug view of its shaders (default 0: none) |
| `KIT_AUDIO_OUT` | `--audio-out` | write the audio as raw stereo s16le (`KIT_AUDIO_FORMAT`'s samples) to this file instead of playing it, at `KIT_AUDIO_RATE` for a machine on the audio state, else at 48 kHz (default: played); with `KIT_AUDIO` naming the build's device host, played and also written, each period as the ring holds it (a check: one copy) |
| `KIT_AUDIO_RATE` | `--audio-rate` | the audio state's output rate, 8000 to 192000 ([audio.md](audio.md); default 48000) |
| `KIT_AUDIO_PERIOD` | `--audio-period` | the audio state's ring period, 16 to 8192 frames (default 256) |
| `KIT_AUDIO_PERIODS` | `--audio-periods` | the periods in the audio state's ring, 2 to 64: the most the mixer runs ahead of the device (default 8) |
| `KIT_AUDIO_RESAMPLE` | `--audio-resample` | the audio state's resampling to the output rate: `hold`, `nearest`, `linear`, `gauss-spu` or `sinc` (default: the machine's own, as before the audio state: `hold`, the N64's `linear`) |
| `KIT_AUDIO_FORMAT` | `--audio-format` | the audio state's ring and `KIT_AUDIO_OUT`'s samples: `s16le`, `s16be`, `s8` or `u8` (default `s16le`) |
| `KIT_AUDIO_MIX` | `--audio-mix` | `os`: the ring at the machine's own rate, the host's mixer resamples it (SDL's stream, the kernel's feeder, ALSA's plug, the server) (default `ref`: the reference resamples) |
| `KIT_AUDIO` | `--audio` | `none`: no audio; the build's host by name (`sdl`, `oss`, `alsa`, `pulse`, `pipewire`, `asio`: `XSPE_AUDIO_HOST`, [audio.md](audio.md), "Hosts"): played even with `KIT_AUDIO_OUT`; in a build with no wait (`XSPE_AUDIO_PACE=free`) the device plays only then (default: played, unless `KIT_AUDIO_OUT` writes a file). The host is chosen when the kit is built, not here |
| `KIT_AUDIO_DEV` | `--audio-dev` | the device host's device: OSS's (default `/dev/dsp`, FreeBSD's default unit; `/dev/dspN` a unit), ALSA's PCM (default `default`; `hw:N`: the mixer stores into the device's buffer), PulseAudio's sink, PipeWire's target node (default: the server's default) |
| `KIT_WL_LEASE` | `--wl-lease` | a build with the wayland_lease window host: the connector the compositor leases, by its name, such as `DP-2` (default: the first one it offers). With no connector to lease (none offered, this one not offered, or the lease refused), the build that chose the lease way refuses, with the names offered; the run's choice (a dynamic build) shows a window of the compositor instead, said once ([window.md](window.md), "wayland_lease") |
| `KIT_DRM_DEV` | `--drm-dev` | a build with the android_kms window host: the DRM card driven (default `/dev/dri/card0`) |
| `KIT_FB_DEV` | `--fb-dev` | a build with the android_fbdev window host: the framebuffer (default `/dev/graphics/fb0`, else `/dev/fb0`) |
| `KIT_SCREENS` | `--screens` | a machine of two screens, in a window: `native`, `row` (side by side) or `column` (stacked) ([window.md](window.md#layout); default: the one that fits the display best) |
| `KIT_X11_ERRORS` | `--x11-errors` | a build with the x11_raw or x11_raw_iouring window host: say each error the X server sends, with its request and sequence (default: none said) |
| `KIT_ASIO_DRIVER` | `--asio-driver` | a build with the ASIO audio host (`XSPE_AUDIO_HOST=asio`, Windows): the driver, by its name under `HKEY_LOCAL_MACHINE\SOFTWARE\ASIO` (default: the first there); one not there is refused, with the names there are ([audio.md](audio.md), "ASIO"). `KIT_AUDIO_RATE` asks the driver's rate (else its own) and `KIT_AUDIO_PERIOD` its buffer size (else its preferred) |
| `KIT_AUDIO_QUEUE` | `--audio-queue` | `adaptive`: SDL's queue held at a target that the device's underruns raise, by the stream's rate (default: the queue as deep as it filled while the device opened, a block dropped over 200 ms) |
| `KIT_AUDIO_STRETCH` | `--audio-stretch` | pitch-preserving WSOLA time-stretching on live playback when the producer is slower than real time (`tools/ctil/resolute/common/audstretch.h`; `auto`, `on`, or `off`, default `auto`): active on live `host-audio-period` output and auto-engaged on first underrun for live `host-audio-commit` output; bit-identical passthrough at 1.0x speed, never alters `KIT_AUDIO_OUT` or emulation timing |

The wait for the audio device is a build option, `-DXSPE_AUDIO_PACE`:
`device` (the machine waits when the device's ring is full; the default
with `XSPE_ENABLE_TESTING` OFF) or `free` (no wait is compiled: a full ring
drops the period, and a device host plays only when `--audio` names it;
the default with `XSPE_ENABLE_TESTING` ON, so the tests' kits run at the
machine's speed). `nes_pcm_bits` needs `device` and is skipped otherwise
([audio.md](audio.md), "Pacing").

A setting is declared declaratively in Lisp where it belongs:
`(define-host-setting "NAME" "META" "what" :when ...)` in the subsystem Lisp
file that owns the host interface (`src/present/hosts.lisp`,
`src/lib/audout.lisp`, `src/lib/window.lisp`, `src/lib/hid.lisp`, etc.), or
`(:setting "--option" "NAME" ...)` / `(:env "NAME" ...)` in
`src/run/machine.lisp` or the machine's `main.lisp`. `--help` is generated at
build time from the active declarations of the loaded subsystems (omitting
settings of inactive back ends). One the resolutes read (`CTIL_ENV("NAME")`)
and no declaration names — or a declaration no resolute reads — fails the test
`docs_check`.

## The Switch's shared fonts

No system data is needed. pl:u gives the six shared fonts in a shared memory
of the console's size, 0x1100000 bytes (src/os/horizon/service/pl.lisp). The
fonts are the stand-ins that ScarletNX compiles in: Noto Sans JP, SC, TC and
KR subsets, and yuzu's button glyphs (docs/refs.md [NXFONTS]), each pinned in
cpmfile.json (`noto-sans-*-subset`, `yuzu-oss-extension`). The build compiles them
into the binary (cmake/plfont.cmake, tools/plfont): it reads them from
`XSPE_PL_FONT_DIR`, from ScarletNX's package cache (`<XSPE_SCARLETNX_DIR>/.cache/cpm`),
or otherwise fetches them at configure time into the package cache
(`cmake/cpmfile.cmake`). A file that is not there (no network and no cache, or
missing from `XSPE_PL_FONT_DIR`) is a warning at configure time, and the configure
goes on. The kit then gives those fonts a size of 0, and says so the first time a
program asks pl:u.

## The firmware's flash

No firmware is needed. A program that reads the firmware's fonts as files
(`/dev_flash/data/font/SCE-PS3-*.TTF`) gets open fonts in their place, one
regular face for each script: Noto Sans, Noto Sans JP, Noto Sans SC and Noto
Sans KR (docs/refs.md [NOTOFONTS]; src/sys/ps3/lv2/README.md, `flash.lisp`).
The build fetches the four files into the package cache (cmake/ps3.cmake,
`CPM_SOURCE_CACHE`), which is where the kit reads them; one that could not be
fetched is a warning at configure time, which goes on, and the kit refuses it
by the name of the font asked for.

With a firmware dump, `/dev_flash` is the dump's directory, read-only:
`--flash DIR` names it, and without it `FS-ROOT/dev_flash` is
used when that is a directory. Its files open through cellFs as the disc's do,
and every change is refused with `CELL_EROFS`; a font file the dump has is the
console's own and opens in place of its stand-in, while the codecs' images
stay the HLE's (the firmware's are SPU programs the HLE stands in for). The kit
says, the first time the guest looks at the flash, which setting is in effect
and whether its directory is there: `kit: --flash DIR: /dev_flash
is this firmware dump, read-only`, or `kit: /dev_flash: --flash is
not given, so its default FS-ROOT/dev_flash, PATH, is in effect: not a directory,
so no firmware dump: only the HLE's own files of it open`.

## Keys

A disc image that is still encrypted needs its disc key (Redump's `.dkey`
files hold it as 32 hex digits). The loader asks the host for it
(`host-disc-key`); the unix resolute looks in this order:

1. `--dkey`: the 32 hex digits, or the path of a `.dkey` file;
2. `<--keys>/<image name>.dkey`, the image name being the
   image's file name without its extension;
3. `keys/<image name>.dkey` in the image's directory. For
   `/tank/ps3/<title>.iso`, that is `/tank/ps3/keys/<title>.dkey`.

A key is only ever read, never printed or logged. An image that is
decrypted already (BLES02219's) needs no key.

The other machines whose images are encrypted take a file with `--keys`,
from the user's own console: the Switch and the Switch 2 (`prod.keys`), the
3DS (`aes_keys.txt`), the Wii (a line `wii_common_key = 32 hex digits`, or
the key's 16 bytes alone). Each machine's page says where the file is looked
for when the option is not given, and what is refused without it.

## Window, pad and audio

The frames are shown in a window when a display is there. Which window
system shows them is fixed when the binary is built: `XSPE_WINDOW_HOST`
(default `auto`).
- On native builds, `auto` chooses the most raw and lightweight back end that
  builds for the host and GPU (`x11_raw` on Unix/BSD, `wayland_raw` on a pure
  Wayland session with a compatible raw/software GPU, `sdl3` on Windows (with `win_raw` for `dx12` or when SDL 3 is absent),
  `sdl3` on macOS, `android` on Android, `none` on MS-DOS), falling back
  cleanly to `none` when no window system is available;
- On non-native/CI builds (`XSPE_BUILD_MODEL` or `XSPE_WINDOW_MODEL` not
  `native`), `auto` chooses the back end with the widest platform coverage
  (`sdl3` first where compatible, then native raw hosts, else `none`);
- Explicit names (`sdl`, `x11`, `x11_raw`, `x11_raw_iouring`, `x11_xcb`, `x11_xlib`,
  `wayland_raw`, `wayland_raw_iouring`, `win`, `android`, `none`) stay strict;
- see docs/window.md.

With SDL 3 the display is `DISPLAY`, `WAYLAND_DISPLAY` or a driver named by
`SDL_VIDEODRIVER`. With x11 it is `DISPLAY`.

Closing the window ends the run. At `--log 1` the run says how long after
the close it stopped. A build that multiplexes a machine's screens
(`XSPE_WINDOW_MUX`, on by default for the DS and the 3DS) opens one window
per screen. Closing either ends the run. Its title says what runs, as
`ps3-cell-hle (50 FPS) - NPXX00000 - paced, host threads, 954cab1, FreeBSD
15.0 clang 22.1.8, <the Vulkan device>, gpu ga104, cpu znver4`: the machine,
its main CPU's model where the machine names one, and the mode; the frames
shown in the last second of real time. After the first hyphen, the game's
ID when the machine knows one (the PS3's PARAM.SFO `TITLE_ID`, the serial
of a PS1 or PS2 disc's boot file, `ABCD-12345`), and no hyphen for it when
there is none: the binary is a core, and its frontend finds the game's name
from the machine and the ID. Then, in this order: the run's
time (paced or deterministic) and its guest threads' scheduler, as the
run's first line says them; the checkout's commit (with a `+` when the
tree had changes not committed); the system and the C compiler the binary
was built for, with their versions; the Vulkan device's name; the GPU and
CPU cost models the build selected, where it has them. The part before
the hyphen fits in 32 characters, for a title bar that cuts the rest. Pad 0 is the first gamepad (on a handheld, which has one player, every connected one)
(SDL's standard mapping) and, while the window has focus, the keyboard:

| PS3 | Keyboard | Gamepad |
|---|---|---|
| D-pad | arrow keys | D-pad |
| cross, circle, square, triangle | K, L, J, I | south, east, west, north |
| L1, R1 | R, U | shoulders |
| L2, R2 | 4, 8 | triggers (past half) |
| L3, R3 | V, N | stick buttons |
| start, select | Return, Backspace | start, back |
| left stick | W A S D | left stick |
| right stick | T F G H | right stick |

The keys are solved from their places when xspe is built ([hid.md](hid.md),
"The keyboard as a pad").

In press mode (`cellPadSetPortSetting`) a pressed button reports full
pressure. The audio is mixed to stereo and played through SDL
(`src/sys/ps3/lv2/README.md`, "Audio").

A machine with a keyboard of its own (the Q35's PS/2 keyboard; a Sun's,
an ADB one, ...) reads the window's keyboard as keys, not as pad 0: each
key pressed or released, at the level of its key (its USB HID usage,
which an SDL scancode is), with the modifiers held, in the order typed
(src/lib's `host-key-event`); a key held repeats at the host's rate. The
machine's keyboard makes them its own codes (the PS/2 keyboard's set 2,
or set 1 as the i8042 translates them: `src/dev/input/ps2`). Scripts type with
key commands ("Scripted input"). A kit built with `-DXSPE_INPUT_HOST=none`
("Input") reads no keys either.

## Video out

The console offers the game the video modes its system settings and cables
give, and the game chooses among them. `--video-out auto` (the default, and
the only value so far) is the best each console has; the machine's own
options set each part of it by hand, with auto's values as their defaults,
so that a frontend that runs the binary as a core sets them too (each has
its `KIT_` variable). The answer depends on the options alone, never on the
host's screen: a run with the same options is the same on every machine.

| Machine | `auto` | Its own options |
|---|---|---|
| PS3 | a television of 1080 progressive, 16:9, 59.94 Hz, that takes every mode under it: `cellVideoOutGetState` says the highest mode both the television and the game's `PARAM.SFO` `RESOLUTION` allow (1080 when unspecified) until the game configures a mode, `cellVideoOutGetResolutionAvailability` says 1 for 1080, 720, 576 and 480 | `--video-resolution`, `--video-scan`, `--video-aspect`, `--video-refresh` |
| PS2 | a console with an HDTV's component cable: the OSD configuration says the video output is component (Y Cb/Cr) and the screen 4:3; the kernel takes the mode the game gives `SetGsCrt` (a PAL mode's 50 Hz; the window the size of a DTV mode's picture) | `--video-aspect`, `--osd-video`, `--console-region` |
| PS1 | nothing to offer: the game sets its GPU's mode, and the console has no video setting it reads | `--video-aspect` (the window only) |

The window follows the mode the game chose: its size is the mode's TV
picture (1920 x 1080 for the PS3's 1080, 768 x 576 for a PAL picture), or
the largest of that shape the display's usable area takes, unless `--width`
or `--height` gave one; `--fullscreen` fills the screen. Each frame is shown
in the mode's aspect, centred, black around it (`present-video-mode`,
`src/present/frame.lisp`); a resized window gets a swapchain of its size.

## Network

The console's sockets are on the network state (`src/lib/net.lisp`), the same for each machine. `--net MODE`
selects its backend for the whole run, and a run's second line says it:

| Mode | The console has |
| --- | --- |
| `loop` (the default) | its loopback alone (127.0.0.0/8 and `::1`), in Lisp, as a console with no network: deterministic, and no host socket opens |
| `off` | no network: each socket's open is refused (ENETDOWN), as with no network service |
| `lan` | the host's network, to its loopback, the private ranges, link-local and the LAN's multicast and broadcast alone |
| `host` | the host's network, to each address |

`lan` and `host` need a build with the host's network: `-DXSPE_NET_HOST` names its back end, one a build
(docs/vnet.md, "Back ends"). `auto` (the default everywhere) takes the platform's best that builds: on native
Linux `io_uring_raw` (when the kernel and headers allow it), then `sockets`; on non-native/CI
Linux and other unix systems `sockets`; on Windows `wsapoll`; on MS-DOS, Android and i386 `none`. A build without it refuses `lan` and
`host`, and says why. With no `--net`, no host socket opens, and the run calls no host network
function.

On `lan` and `host`, each socket of the console is a host socket (`src/lib/nethost.lisp`, answered by the
unified Lisp host layer `src/hostisa/netbody.lisp` over direct OS calls), also for the loopback addresses:

- `--deterministic` with `lan` or `host` is refused: the host's network is not deterministic.
- No host call waits. A call that would block parks the guest's thread, and the machine's tick polls the host
  sockets with no wait and wakes it when one's events change.
- `lan` refuses another address with ENETUNREACH before the host sees it.
- The run says the first address outside the machine that a socket sends to, once, and its last lines count the
  host's calls (`run: host network calls N`).
- A raw socket stays the console's own: nothing that it sends leaves the machine. A sub-port (the Vita's P2P
  virtual port) has no host form: a socket that uses one is refused (EOPNOTSUPP). Each is said once.
- A save state keeps the sockets. At a load, the host sockets of the run before it are gone: each host socket's
  next call is ECONNRESET, as on a console that lost its network.
- The console is online on `lan` and `host` when the host has an interface up that is not loopback. The
  Switch's nifm then reports the interface with the default route: its IPv4 address, mask and gateway, its DNS
  servers (the public 1.1.1.1 and 1.0.0.1 for each one on 127.0.0.0/8), Wi-Fi or Ethernet, and its name. On
  `loop` and `off`, and on a host with no such interface, nifm says that the console has no internet
  connection. A host that is not Linux or Windows gives no gateway (0.0.0.0), and its interface is Ethernet.
- Names (the Switch's sfdnsres, `src/lib/netdns.lisp`): a dotted IPv4 address and `localhost` resolve on each
  mode. On `host` another name asks the host's resolver, which waits for its answer (the one host call that can
  wait). On `loop`, `off` and `lan` another name is EAI_AGAIN, as on a console with no connection: `lan` sends no
  query out of the LAN. The console's own servers, and others that refuse an emulated console (ScarletNX's list),
  are EAI_AGAIN on each mode, said once. IPv4 alone, and a service is a port number: a service name is
  EAI_SERVICE, said once.
- Local play (the Switch's ldn, `src/os/horizon/service/ldnlan.lisp`) speaks ldn_mitm's protocol, as ScarletNX
  does, on port 11452: a console on `lan` or `host` finds the networks of the others on the LAN and joins them.
  Its address is the host's interface's, or 127.0.0.N with the first N that no other console on this host has
  (the Switch's `--ldn-addr loop`, for several consoles on one host). A bind of the game's socket to 0.0.0.0 then
  binds that address. On `loop` and `off` a scan finds nothing.

## The file host

`-DXSPE_FILE_HOST=` chooses how the kit reads a host file that the run opened: the image, the ROM, the ELF
(`host_file_read`). It is a host option (`cmake/switch.cmake`): one form a build, and a run never changes it. The
guest's own file system (`host_fs_*`) and the writes are not in it: they stay `read`, `write` and `pwrite`.

| Value | Platforms | What a read is |
| --- | --- | --- |
| `pread` | unix, Windows, Android | `pread(2)` for each piece, or `ReadFile` at an offset on Windows |
| `mmap` | unix, Windows, Android | the file mapped at its first read (`mmap(2)`, or `CreateFileMapping` on Windows), and each piece a copy from the map: no system call for a read. A write of the file drops the map |
| `io_uring_raw` | Linux 5.6 | the pieces of a read as `IORING_OP_READ`, all submitted by one `io_uring_enter` that waits for them, by the raw system calls (`unix/uring.h`, the network's ring code) |
| `io_uring` | Linux | alias for `io_uring_raw` |
| `iocp` | Windows | the image opened `FILE_FLAG_OVERLAPPED`, joined to one I/O completion port: the pieces issued together, and their completions taken by `GetQueuedCompletionStatusEx`. A file that the kit made is not overlapped, and is read as in `pread` |
| `int21` | DOS | DOS's own reads (`dos/dos.c`) |
| `auto` | | `io_uring` on native Linux when the kernel and headers allow it, `mmap` on non-native/CI Linux and other unix, `iocp` on Windows, `int21` on DOS |

A read is a batch of pieces next to each other in the file: one piece, or one piece for each page where guest
memory is mapped page by page. A map, a ring or a port that the host refuses is said once, and each read then
fails. The Windows forms are built with mingw-w64 alone: UNVERIFIED, as no run on Windows tested them. The tests
`lib_filerd_<form>` read a file of their own in each form that the machine can run.

## Scripted input

Pad 0 can be driven by text, in two ways that share one format. When either
is used, the keyboard and the first gamepad still reach pad 0 (unless the
kit's input back end is `none`, or the run has `--input-dev none`), merged over
the script each frame: a live press holds its button whatever the script
says, and a live stick off its centre wins for that stick. Each live press
is said on the error stream (`pad: live press cross at frame 412`) and the
run ends with `run: touched by hand: N presses`.
`--pad-route FILE` (setting `PAD_ROUTE`) writes the input as the guest got
it, script and live presses merged, as a pad script: a route played by hand
over a script replays from it. `--pad-live FILE`, a pad script read as live
input, is the tests' hand; its line `close` is the window's close button.

**Pad scripts** (`--pad-script FILE`, setting `PAD_SCRIPT`): one command per
line, after the number of flips at which it applies; `#` starts a comment.

```
900  press cross       # buttons: cross circle square triangle l1 r1 l2 r2 l3 r3
905  release cross     #          start select up down left right
1500 stick L 0 -1      # a stick: L or R, x and y from -1 to 1 (y down positive)
1550 touch front .5 .5 # a touch panel: front or rear, x and y from 0 to 1 (top left 0 0)
1555 untouch front
1600 neutral           # nothing pressed, sticks centred, nothing touched
```

The buttons are the host pad's: a machine with other names takes each by its place on the pad (the DS's A is
`circle`, B `cross`, X `triangle`, Y `square`). A touch is a place in the machine's picture, however the windows
show it: the DS's lower screen is `y` from 0.5 to 1, with `--screens row` too. The mouse is not a script: it
touches the screen it is on.

**Key commands**, in a pad script and in the control mode, type on a
machine's keyboard (above, "Window, pad and audio"); a machine with none
ignores them:

```
200  key enter         # a key pressed and released: a-z, 0-9, enter, esc, backspace, tab, space,
205  keydown lshift    # minus, equals, leftbracket, rightbracket, backslash, semicolon, apostrophe,
206  key a             # grave, comma, period, slash, capslock, f1-f12, printscreen, scrolllock, pause,
207  keyup lshift      # insert, home, pageup, delete, end, pagedown, up, down, left, right, numlock,
210  type root         # kp_0-kp_9, kp_divide ... kp_period, kp_enter, menu, lctrl lshift lalt lgui,
212  type ls -l /      # rctrl rshift ralt rgui; type: the rest of the line, a US keyboard's keys
```

`type` presses and releases each character's key, with Shift where a US
keyboard takes it; `#` ends a line, so it cannot be typed. The events
queue up, and the machine takes them as fast as its keyboard does.

A line applies before the scheduler's next slice once that many flips have
happened (a slice is at most 2 million instructions, under a frame). With
`--deterministic` a script replays the same run every time.

**The control mode** (`--control`) keeps the emulator waiting for commands
on stdin, one per line, each answered by one line starting with `ok` or
`error`, on a line of its own after text the guest left without a newline.
While it waits, the window keeps answering its window manager, and a close
asked then ends the run (`run: the window was asked to close while the
control mode waited for a command: the run ends at frame F`); one asked
during `run` answers it at the frame it came, then ends the run so:

| Command | |
|---|---|
| `run N` | run N more flips; `ok frame F` |
| `press B`, `release B`, `stick L\|R X Y`, `touch front\|rear X Y`, `untouch front\|rear`, `neutral` | change pad 0 now |
| `key K`, `keydown K`, `keyup K`, `type TEXT` | type on the machine's keyboard now |
| `shot` | the shown frame (headless) to `kit-shot.ppm` in the working directory |
| `status` | frame, instructions, threads, the current thread's pc, draws, skipped draws, shader modules made, failed translations, untranslated instructions; on the PS3 then the RSX's own counts (`rsx draws`, `clears`, `transfers`, `blits`, `cpu frames`), which `--no-gpu` keeps too |
| `save FILE`, `load FILE` | write the machine's state to FILE, or go on from the one in FILE (below) |
| `trace N` | print a line per draw of the next N frames: on the PS3 programs, counts, the state that decides where it lands, whether the presenter skipped it (`src/sys/ps3/present.lisp`); on the PS2 each GS primitive's attributes and vertices, and the registers that place and colour it when they changed (`src/sys/ps2/present.lisp`) |
| `quit` | end the run (so does the end of input) |

`--control-log FILE` (setting `CONTROL_LOG`) writes every pad command with
the frame it applied at, as a pad script: a session replays with
`--pad-script FILE`. A pad script can also lead a control session (both
options): its commands apply as the frames come.

```sh
build/kit.ps3.cell.hle --headless --deterministic --control --control-log play.pad game.iso
run 900
press cross
run 5
release cross
shot
```

## Save states

A save state is the machine at a frame: `save FILE` in the control mode
writes it, `load FILE` or `--load-state FILE` (setting `LOAD_STATE`) goes on
from it (`kit_state`, in a JVM build: JvmTest saved at its start and run from
the state, `tests/run/state.cmake`). The image is booted first either way (the loader's state is the
image's), then the state replaces the machine's:

```sh
# once: boot to the bike ride without the GPU (about 5 minutes), keeping states
printf 'run 2850\nsave st/f2850.st\nrun 550\nsave st/f3400.st\nquit\n' |
  build/kit.ps3.cell.hle --no-gpu --deterministic --control --pad-script bike.pad game.iso
# then, as often as needed: 60 frames from the ride in 25 s
build/kit.ps3.cell.hle --headless --deterministic --control --pad-script bike.pad --load-state st/f3400.st game.iso
```

What a state holds is declared by the machine (`define-lv2-state` in
`src/sys/ps3/lv2/dispatch.lisp`, from `src/sys/ps3/main.lisp`): every global
of the HLE (kernel objects, the RSX and its registers) and of the thread
machinery (`define-machine-state` in `src/core/sched`: the threads, their waits,
the clock), the boot thread's PPU and the run's counters, less the HLE's call
counters (they are for profiles and hang reports) and the thread machinery's
host-mode bookkeeping and run-loop controls. ctil lists those
globals for the platform
(`<prefix>_state[]`: C name, address, size), which writes them with the
platform's share of the machine (pad 0, the guest's open files, by the guest's
paths, and their positions) and guest memory (the pages in memory or in swap that
are not all zero; about 150 MB for BLES02219 in play). Not in it: the presenter
(host objects: surfaces and textures are made again from the RSX state and
guest memory, so a texture rendered before the save and sampled after it
is black until drawn again), the recompiler (it starts empty) and the
options (they apply again after a load). Nor what the PS1's and the PS2's
memory cards hold (`--cards`), for all games share a card's file: after a load the game
finds the card as it is now. When that is not as it was at the save, the slot
is empty for a second and the card is a changed one to the game; a save that
it was in the middle of at that moment fails, and what is on the card stays.

A state is for the build that wrote it and the ones whose machine is the
same: loading checks each global by name and size, refuses a state whose
globals changed size (it was saved by another version of this machine's kit), and reports (keeping the booted value) a global that
is only on one side. Its open files are reopened under the roots the load
runs with (`--fs-root`, the disc, `--app-home`, `--flash`), so a state saved from one
copy of the guest's files goes on in another; a file that cannot be reopened
is said with the path tried and the guest's. A state names the kit
that saved it (`ps2.r5900.hle`: the machine, its CPU and the mode; `common/statefile.h`),
and one of another machine or mode is refused, naming both. A state of another version
(its magic is `KITSTAT6` now) is refused too, naming both: before 6 it did not name its
kit; before 5 it may lack pages that were in swap when it was saved, and nothing in it
tells; before 4 the PS3's and the Switch's held none of the thread machinery. A load
refused for one of these, or for a global's size, changes nothing: a run in the control
mode goes on, its open files as they were, and the game's own save files are not touched. A machine can
have a version of its own too (`define-state-version`, `src/run/machine.lisp`):
it raises it when its states gain or lose a part of the machine, and a state of
another version, or from before it had one, is refused with both said, and the run ends,
for the state is in by then. The Game
Boy, the Game Boy Advance, the Mega Drive and the Atari 2600 are at version 2,
the first that holds their sound devices (`tests/run/statesnd.cmake`). The DS is at
version 1: its 2D engines say which kind they are. The PS3 is at
version 1: a flip that waits for the vblank has the RSX's FIFO past it. The guest's
clock (the timebase, which reads the host's monotonic clock) goes on from the
one the state recorded, so a state saved before a reboot does not see time go
back by the host's uptime. The PS3 also checks its HLE function list: guest memory
holds the thunks and import stubs of the build that saved it, each trap index
a position in that build's list, so the state records the list's count and
hash, and a state from another list, or from before the list was recorded,
is refused with both lists said (the machine's `machine-state-check`). On Linux a save asks
`/proc/self/pagemap` which pages are in swap, and is refused where that file cannot
be read. FreeBSD has no such answer: the whole of guest memory is read there, and a
page in swap of a wide space of more than 4 GiB is not in the state, which the save
says. Changes to the presenter, the shaders or the
recompiler keep states valid; a changed HLE structure does not. With
`--deterministic`, a run from a state goes on as the run that wrote it (the
frame at 3460 from `f3400.st` is the full run's): a pad script's lines up to the state's frame apply at once (the state holds the
pad already), the rest as usual.

## Dumps for debugging

* `--dump-frames DIR`: each flip, as the presenter showed it, as a 1280x720 PPM.
* `--dump-programs DIR`: `vp-NNNN.txt` and `fp-NNNN.txt`, one for each
  distinct program a draw uses, written when it is first used. A vertex
  program's header is `vp id <identity> start <slot> uploads <n>`, followed
  by its words (4 per instruction) up to the instruction with the end
  bit. A fragment program's header is `fp address <guest address>`,
  followed by its words as they are stored (big-endian, 16-bit halves
  swapped) up to the end bit, constant slots included. And `tx-NNNN.txt`,
  one for each texture an enabled fragment unit holds at a draw (by
  address, format and size): `tx unit <u> address <guest address>`, then
  the unit's nine registers (OFFSET FORMAT ADDRESS CONTROL0 CONTROL1
  FILTER IMAGE_RECT BORDER_COLOR CONTROL3).
* `--profile`: `calls N module::function` / `calls N syscall S` for every
  HLE function and syscall called at least once per million instructions,
  then `slices N pc ADDR thread ID` for the guest addresses where at least
  50 scheduler slices ended. A thread that spins (polling a label,
  retrying a lock) shows at the top. A function that has a path without
  the machine lock (`sys_lwmutex_lock`; src/core/sched/README.md) says
  `calls N module::function (weak W strong S)`: W calls done without the
  lock, S that took it.
  On host threads, `--profile` also prints per-caller machine-lock hold, wait,
  and wake-to-reacquire times (`sched_lock <caller>: calls=...`), and `run: spu
  sleeps for a lost reservation that a store ended N` counts the SPUs woken at
  the store that took their reservation.
* `--peek ADDR`: guest words, for `llvm-mc --disassemble -triple=powerpc64`.
* `--log 4` on Horizon (the Switch and the Switch 2, a build with the
  kernel: the `hle` and `mle` modes): the IPC trace. One line for each
  request when its reply is written, after the handler ran:

  ```
  ipc: [trace] thread 0, handle 0x00008000, nn::sm::detail::IUserInterface cmd 1, in 0x08: 7365743A 73797300 -> 0x00000, out 0x00, move 0x00018002 (nn::settings::ISystemSettingsServer)
  ipc: [trace] thread 0, handle 0x00010001, nn::settings::ISettingsServer cmd 0, in 0x00 -> 0x00000, out 0x08: 656E2D55 53000000
  nx: [trace] thread 0, svcBreak at 0008000100, lr 0008000204, reason 00000000, info 0006100FE0, size 00000100, 0x20 bytes readable
  nx: [trace]   +00: 20212223 24252627 28292A2B 2C2D2E2F
  ```

  The thread's id, the session's handle, the interface of the object
  (`domain object N` in a domain message, `control` for a control
  request, `tipc` for TIPC), the command, the size of the raw data in, the
  result, the size of the raw data out, then the reply's copy handles,
  move handles (with the interface of each one that is a session) and,
  in a domain, the ids of the objects out (with their interfaces). A raw
  data of 64 bytes or less is written in full, in the guest's byte order,
  a space after each 4 bytes; the data in is copied before the handler
  runs, so a stub that zeroes the message does not change it. A request
  with no reply (a handle that is no session, a closed session, a
  message that the kernel refuses) has a line with `no reply` and the
  SVC's result. Each svcBreak, a notice too, has `nx: [trace]` lines: the
  thread, the address of the SVC, x30, the reason, the info's address and
  size, a line of the registers (sp and x0 to x29), the pc (the SVC's
  address) and the lr (x30 less 4) in the function symbol that holds each
  (its module, name, `+0xoffset size 0xsize`, `none` when none does), then
  the 64 bytes at the info's address, 16 to a line, as far as
  they are mapped, read at the call. The test `horizon_ipc_trace` holds
  the lines. The trace only reads: the run, its
  instruction count and its other output are the same at `--log 3`. The
  last lines before an abort name the answer that the program got last.

  The same `--log 4` traces the SVCs, the exceptions and the imports:

  ```
  svc: [trace] thread 0, SetMemoryPermission at 0008000100, lr 0008000204, address 0010000010, size 0000001000, perm 00000001 -> 0x0CC01
  svc: [trace] thread 0, WaitSynchronization at 0010000100, lr 0010000200, its wait ends -> 0x0EA01
  nx: [trace] import unbound: main, missing_fn, slot 0008004000
  nx: [trace] thread 0, exception at 0000000000, lr 0008000124 (main+0x124), sp 0007FFFF00
  nx: [trace]   x00 0000000000000000 x01 0000000000001111 x02 0000000000002222 x03 0000000000003333
  nx: [trace]   pc in none
  nx: [trace]   lr in main here_fn +0x20 size 0x40
  nx: [trace] import 0: main, missing_fn, slot 0008004000
  ```

  An SVC that returns a result other than Success has an `svc: [trace]`
  line: the thread's id, the SVC's name, its address, x30, each argument
  that it takes in (by the names of ScarletNX's `hos.svc`, a 64-bit one
  in 10 digits or more, a 32-bit one in 8, a signed one as its bits) and
  the result. A wait that ends with a result other than Success (a
  timeout, a cancel) has a line with `its wait ends`: its arguments are
  not in its registers any more. Success and the SVCs that return no
  result have no line. At the boot, each import that no module defines
  has an `import unbound` line: the module, the symbol's name, the
  address of the word that rtld writes (the slot), and `weak` for a weak
  import, which rtld binds to 0. An exception has `nx: [trace]` lines
  after its `nx: exception` line: the thread, the pc, x30 with its module
  and offset (a jump to 0 through `blr` leaves its caller there), sp,
  then x0 to x29, 4 to a line, then the pc and the lr (x30 less 4) in the
  function symbol that holds each (as above: module, name, `+0xoffset size
  0xsize`, `none`), and the 9 words around the pc (`pc-16` to `pc+16`), 4
  bytes to a line. An exception at address 0 then has an `import 0` line
  for each import whose slot holds 0. The test
  `horizon_svc_trace` holds the lines. These lines also only read.

  On the Switch in hle, the same `--log 4` traces the NVN lookups:

  ```
  nvn: [trace] thread 0, nvnDeviceGetProcAddress nvnQueuePresentTexture -> 0, lr 0008000204 (main+0x204): its hook has no body
  nvn: [trace] lookups: 3 gave a function, 5 gave 0
  ```

  Each call of `nvnBootstrapLoader` or `nvnDeviceGetProcAddress` that
  gives 0 has a line: the thread, the loader, the name (`(no name)` at
  address 0), x30 with its module and offset (the caller of the lookup),
  and why: `the name's address is 0`, `no hook has the name` (the name
  is not in ScarletNX's `nvn.hook`), `its hook has no body` (the kit
  declares it but does not answer it) or `no hook site is free`. A game
  that calls the 0 it got jumps to address 0. A lookup that gives a
  function has no line. The counts of the two kinds come one time, at
  the first frame shown, or at the exit when no frame was shown, and
  only when a lookup was made. The test `nx_nvn_trace` holds the lines.
  These lines also only read.

## Explore

A kit built with `-DXSPE_WITH_EXPLORE=ON` (cmake/switch.cmake; off by
default) is also a compiler explorer: `--explore FILE` reads a program of
the machine's main CPU from FILE, puts it through the kit's own recompiler,
and writes the host code that the recompiler makes on stdout. It takes no
IMAGE and runs no game. tools/gui's Explore tab runs it (tools/gui/README.md).

```
$ build-nx/kit.nx.a57.hle --explore tests/run/explore/nx.s
; a64 on x86-64: 7 guest instructions from 0x00010000, through the kit's recompiler
; block at 0x00010000: 6 instructions, 4 native, 2 interpreted; 439 bytes
...
; 00010000: 91048C41  [add-addsub-imm-64, native]
0034: 4D 89 EB                       mov r11, r13
0037: 49 81 C3 23 01 00 00           add r11, 0x123
```

FILE is text, at most 65536 bytes, one statement a line:

- `name:` is a label. A label can come before a statement on the same line.
- `.org ADDRESS` puts the program there (0x10000 by default), before its
  first word.
- `.word`, `.long`, `.inst` or `.4byte`, with one or more 32-bit values or
  labels, gives the words.
- Any other line is an instruction in the guest's assembler (below).
  Operands are numbers (decimal, `0x` hexadecimal, negative), labels, or
  registers (letters and then a number, such as `r3`; a `%` or `$` before
  one is skipped). Commas and parentheses separate operands, so
  `lwz r4, 8(r5)` has three.
- A comment starts with `;` or `//`, or with `#` at the start of a line.

The program is cut into blocks as the recompiler cuts a game's code (at
most 64 instructions, up to a branch). For each block the output has:

- a header line: the guest address, the instructions, how many are native
  (translated) and how many interpreted (the block calls the interpreter
  for them), and the size of the host code;
- the exit sequence (the block leaves through it), then the entry;
- for each guest instruction, a line `; ADDRESS: WORD  SOURCE  [name,
  native|interpreted]` and the host instructions it became;
- the end (the guest's pc and the instruction count stored, the link to the
  next block), then the constant pool as `.quad` lines when the block has
  one.

Each host instruction is shown as its offset in the block, its bytes, and
the instruction in Intel syntax ([SDM], docs/refs.md), decoded by the kit's x86 tables
(src/isa/x86/dis.lisp, from the same forms that the recompiler emits). The
host addresses in the code (the interpreter's entries, the link cells) are
the kit's own and differ from build to build. An error stops the run with
one line on stderr, `kit: FILE:LINE: what is wrong`, and exit status 1.

| Machine | `--explore` |
|---|---|
| nx, ounce (A64) | yes, words only: xspe has no A64 assembler, so the program is `.word` lines |
| ps3 (PPU), gc (Gekko) | yes, with the PPU assembler of src/isa/ppc/asm.lisp and its extended mnemonics (`li`, `mr`, `bne`, `blr`, `mfcr`, ...), except those that compute a field from an operand (`subi`, `slwi`, `sldi`, `srdi`); gc is not tested |
| n64, ps1, ps2, psp (MIPS); ctr, gba, nds, vita (A32) | refused: their recompilers translate through block.lisp's hooks, which the explorer does not drive yet |
| a build with `-DXSPE_MACHINE_INTERP=ON`, or a machine with no recompiler on the host | refused, with the reason |
| an i386 host | the host code as bytes only (the disassembler is x86-64's) |

The PPU's SPU blocks are not shown: `--explore` shows the main CPU. A build
for MS-DOS refuses `-DXSPE_WITH_EXPLORE=ON` at configure time, because the
dos resolute does not read FILE.

## Each machine's page

This document has what every machine's binary shares. What is a machine's
own is in the machine's page, `src/sys/<machine>/README.md`, under "The
command line": its modes, its own options with their defaults, and its own
settings. docs/machines.md lists the machines. No list of machines is kept
here: a new machine brings its page, and the check ("Keeping this document
current") finds the machine by its `src/sys/<machine>/main.lisp` and holds
the page to it from that commit on.

The sections further down ("The PS3", "The PS2", "The PS1", "The N64",
"The GameCube", "The Vita", "The JVM") say how those machines are built and
run; their options are in their pages.

## One machine interface

Every machine's binary is the same program around a different machine
(`src/run/machine.lisp`). The shared part: the command line's shared
options ("Options of every machine") and its refusals, the run's first
line, the run loop and its pacing, pad scripts, the control mode (every
command, `save`/`load` included), save states, the presenter (opened at the
machine's default size), the exit status.
A machine's `main.lisp` declares only its own options and settings
(`define-machine-options`), its state (`define-state`) and the hooks
the run calls (`machine-options-check`, `machine-boot`, `machine-run`,
`machine-frames`, `machine-clock`, `machine-insns`, `machine-status`,
`machine-trace`, `machine-loaded`, `machine-summary`, `machine-peek`,
`machine-size`, `machine-open`, `machine-deterministic-p`,
`machine-exit-status`), the counters
and the state's reload most machines write as one form
(`define-machine-counters :frames :insns :clock :loaded`), then
`(define-machine-entry)`. Pads and the audio sink
are the platform's host interfaces, declared once (`src/lib/hosts.lisp`).
Frames are the machine's: flips (PS3), vblanks (PS1, PS2). The exit
status: 0 at a limit, the program's end its `machine-exit-status` (0 but
where the program gives one: the C bitcode's exit), 1 when the image did
not boot (or a state did not load), 2 for a refused command line, 3 for a
fault. A machine whose program takes arguments declares `(:rest "--" VAR
"ARGS" "what")` among its options: the arguments after `--` are the
program's, the first one's index in VAR, and the kit reads no option past
it.

Save states work for the three machines: the PS1's state is its
packages' globals (`sys.ps1`, `sys.ps1.bios`: the CPU, the devices, the
GPU with VRAM) with guest memory (RAM); the PS2's `sys.ps2`'s.

Frame-paced machines use `lib:run-until-frame-end` for stepping and
`lib:define-event-slots` for scheduled events. In the kit,
`(run:define-machine-frame run stop frame-limit insn-limit)` sets the next
frame and instruction limits and translates stop 1 as a limit and 2 as a fault.
With `:exit-code value`, stop 2 returns the guest status and 3 signals a fault.

Declare SWI handlers with `define-swi-hook-macro` and generate dispatch with
`define-swi-dispatch` (`src/core/hook.lisp`). Zeebo and N-Gage use
`define-arm-swi-hooks` for AAPCS32 and `arm-handle-exception` to intercept SVC.
Without an HLE dispatcher, 3DO delivers SVC through the guest vector.
`tools/ci/check-sys.py` rejects new hand-rolled `*frame-done*` loops under
`src/sys/`.

## The PS3

The default build (`-DXSPE_MACHINE=ps3`, src/sys/ps3): the PPU and the SPUs
recompiled, LV2 and the firmware's libraries as HLE, the RSX through
Vulkan. `IMAGE` is a disc image (`.iso`; `PS3_GAME/USRDIR/EBOOT.BIN` is
booted), a SELF, or a plain PPU ELF. Most of this document's sections
("Keys", "Window, pad and audio", "Save states", "Dumps for debugging")
describe this machine. Its own options and settings are in its page,
[src/sys/ps3/README.md](../src/sys/ps3/README.md#the-command-line).

`--log N`: 0 quiet, 1 boot and summary, 2 every import too, 3 thread
events.

## The PS2

A build with `-DXSPE_MACHINE=ps2` makes the PS2's binary
(src/sys/ps2/README.md): the EE recompiled on x86-64 (docs/rec.md, "The
R5900 on x86-64"; `--interp` interprets it). Its command line follows the
PS3's:

```
kit [options] IMAGE
```

`IMAGE` is a disc image (a DVD's `.iso` of 2048-byte sectors, or a CD's
`.bin` of 2352-byte sectors: give the `.bin`, not the `.cue`) whose
SYSTEM.CNF's BOOT2 is booted, a PS2 ELF executable, or an IRX the IOP runs
alone (as ps2link's `execiop`).

The shared options mean what they do for every machine ("Options of every
machine"): the GS draws in software with or without a presenter (`--gs`
keeps its local memory, its transfers and its picture on the presenter's
device, which draws there too: the default where it has shaderInt64), frames are
vertical blanks (59.94 a virtual second), `--dump-frames` writes each new
picture (a vertical blank whose picture could have changed), and `--peek`
reads EE memory. `--log N`: 0 quiet, 1 boot, modules, binds and the
summary, 2 every syscall and RPC call. Its own options are in its page,
[src/sys/ps2/README.md](../src/sys/ps2/README.md#the-command-line).

```sh
cmake -S . -B build-ps2 -G Ninja -DXSPE_MACHINE=ps2 && ninja -C build-ps2 kit
build-ps2/kit.ps2.r5900.hle --headless --deterministic --frames 1800 --dump-frames /tmp/frames SCPS-11032.bin
```

The summary: instructions, vertical blanks, pictures, threads, syscalls;
with `--gs gpu` the primitives drawn on the device and those left to the
reference, the dispatches (the CLUT loads among them), the pixels transferred there, the transfers left
to the CPU's copy, the pages uploaded from it and the reads back (with
`check`, the pictures checked and the words that differed, near and far);
the GS's primitives,
pixels and transfers, DMA quadwords, VU programs;
syscalls without a body (*todo*) or unknown, RPC calls and those to
servers without HLE; virtual and real time. Exit status 0 at a limit or
the program's exit, 1 when the image did not boot, 2 for a refused command
line, 3 for an exception or a deadlock.

## The PS1

A build with `-DXSPE_MACHINE=ps1` makes the PlayStation's binary
(src/sys/ps1/README.md): the R3000A recompiled on x86-64 (docs/rec.md, "The
R3000A on x86-64"; `--interp` interprets it), the HLE BIOS, the GPU's
picture through Vulkan.

```sh
cmake -S . -B build-ps1 -DXSPE_MACHINE=ps1 && cmake --build build-ps1 --target kit
build-ps1/kit.ps1.r3000a.hle [options] IMAGE
```

`IMAGE` is a CUE sheet with its BIN tracks (`.cue`), a raw single-track
`.bin`, an `.iso` of 2048-byte sectors, or with `--exe` a PS-X EXE. The
disc boots through SYSTEM.CNF's BOOT. The shared options mean what they do
for every machine ("Options of every machine"); frames are vblanks (50 a
second in PAL, 60 in NTSC), and the presenter's default size is 640 x 480:
the display area is scaled to it, so with its own size (`--width 320
--height 240`, say) the PPMs of `--dump-frames` are its exact pixels.
`--log N`: 0 quiet, 1 boot and summary, 2 unknown BIOS calls, 3 the
CD-ROM's commands and BIOS calls, 4 every I/O port access, 5 every GP0
command. Its own options and its setting are in its page,
[src/sys/ps1/README.md](../src/sys/ps1/README.md#the-command-line).

Time is the machine's clock, CPU cycles (33.8688 MHz): a run is the same
for the same image and input whether paced or not; paced (the default),
it never gets ahead of real time. The pad (pad 0, port 1) is a digital
pad: the keyboard and gamepad of the PS3's table, or a pad script; the
PS3's L3, R3 and sticks are not used. The audio (CD-DA, XA-ADPCM and the
SPU) goes through the audio state ([audio.md](audio.md)) to SDL, or raw stereo s16le
at `--audio-rate` (default 48 kHz; 44100 gives the SPU's own frames) to `--audio-out`.

The summary:

```
run: instructions 1017944986, frames 3000, draws 675883, pixels 405485782, flips 2412
run: bios calls 123019, unknown calls 0, pc 800595E4
run: virtual 60.11 s, real 15.34 s; fps emulated 49.90, real 195.56; 66 M instructions/s
```

*flips* counts changes of the display start (a game's buffer flips),
*draws* the primitives drawn, *pixels* those written; *unknown calls*
counts calls of BIOS functions the HLE does not have (each logged with
`--log 2`). The exit status is 0 for a limit or the program's end, 1 when
the image did not boot, 2 for a refused command line.

```sh
# Vib-Ribbon headless, every 100th frame as an exact 512 x 240 PPM
build-ps1/kit.ps1.r3000a.hle --headless --deterministic --frames 3000 --present-every 100 \
    --width 512 --height 240 --dump-frames /tmp/vib \
    "/tank/ps1/Vib Ribbon (Europe) (En,Fr,De,Es,It)/Vib-Ribbon (Europe) (En,Fr,De,Es,It).cue"
# into its first stage with a pad script (tests/sys/ps1/game.pad), sound to a file
build-ps1/kit.ps1.r3000a.hle --audio-out /tmp/vib.raw --no-gpu --deterministic --frames 3000 \
    --pad-script tests/sys/ps1/game.pad "/tank/ps1/Vib Ribbon (Europe) (En,Fr,De,Es,It)/Vib-Ribbon (Europe) (En,Fr,De,Es,It).cue"
```

### The PS1's CD drive speed

`--cd-read-speed SPEED` takes `1`, the
console's drive (the default), `2`, `4`, `8` or `max`. Above 1, a data read
at double speed delivers its sectors that many times as fast and seeks
(SeekL, a read's own seek) take that fraction of their time; `max` is as fast
as 8, and each next sector comes 2000 cycles after the program read the last
one's data. Reads at single speed, with XA-ADPCM or CD-DA on in Setmode,
plays, and the sectors after a real-time one (its subheader's submode bit 6)
keep the console's pace, as streamed sound and video need it. A sector due
while a command the program sent waits to execute comes after it: on the
console a Pause sent after the last sector a program wants executes long
before the next one, so that sector never arrives.

The console's drive never waits for the program: it reads at 75 or 150
sectors a second, the program only chooses the speed and pauses it, and
programs build their own flow control on that fixed rate. At `2` the
programs tried so far run. From `4` up, three of the four tried stop: at a
black screen, at an assert of their own, frozen in a cutscene streamed from
the disc. Two causes were read at `max`: a ring of sector buffers the main
loop empties once a frame overflows, and the program pauses and restarts the
read in a loop; and a stream parsed while the interrupt's handler fills it is
overwritten before it is read, so its parser stops on a bad record. A program
that only waits for its files to load runs at every value. Whoever raises the
speed takes that risk; nothing here knows which programs do what, and a run
above `1` says so in its first lines. The ps1cd cases of Amberlith (the
read's rate) fail above 1, by design.

Its tests (in a ps1 build): `ps1_dev` and `ps1_mdecdiff`. With the disc
(`XSPE_TEST_PS1_CUE`) the game runs `gamerun_ps1_disc` (1000 frames of boot) and
`gamerun_ps1_game` (3000 frames into the first stage), frame hashes against
golden files, and `gamerun_ps1_game_raster` (the same with `--raster 1`, VRAM
compared every 250 frames) (tests/sys/ps1/tests.cmake; docs/tests.md, "Game runs").

## The N64

A build with `-DXSPE_MACHINE=n64` makes the Nintendo 64's binary
(src/sys/n64/README.md): the VR4300 recompiled (docs/rec.md, "The VR4300
on x86-64"; `--interp` interprets it) and the RSP interpreted (two models
of the MIPS description) on a host thread of its own (`--deterministic`: in
step on the CPU's), the RDP, the RCP's interfaces, the VI's picture through
Vulkan. The modes are `hle` (the default) and `lle`
(`-DXSPE_MODE=lle`, in its own build folder).

```sh
cmake -S . -B build-n64 -G Ninja -DXSPE_MACHINE=n64 && cmake --build build-n64 --target kit
build-n64/kit.n64.vr4300.hle [options] IMAGE
```

`IMAGE` is a cartridge's ROM image: `.z64` (big-endian), `.v64`
(halfwords swapped) or `.n64` (words swapped), told apart by their first
bytes, not by their names. The HLE boot skips the PIF ROM: the
cartridge's IPL3 runs from DMEM with the registers and the RCP's state
that the PIF and IPL2 leave (src/sys/n64/boot.lisp). The CIC comes from
the IPL3's CRC-32, the TV standard from the header's country, the save
chip from the header (`ED` homebrew header) or a list of known games. The
shared options mean what they do for every machine ("Options of every
machine"); frames are vertical blanks (60 a second in NTSC, 50 in PAL).
The N64's own options and settings are in its page,
[src/sys/n64/README.md](../src/sys/n64/README.md#the-command-line).

Time is the machine's clock, PClocks: a run is the same for the same
image and input. Each CPU instruction takes `--cpi` PClocks (its real
cycle counts are not described); the RSP runs in step, 2/3 of them. Power
on clears RDRAM; a reset keeps it, as the console's does. The pad is controller 1, with a Controller Pak: A is
Cross, B Square, Z L2 or R2, L and R L1 and R1, the C buttons the right
stick (and C-up Triangle, C-down Circle), the stick the left stick. The
AI's samples go through the audio state ([audio.md](audio.md)) to SDL, or raw to `--audio-out` at `--audio-rate`.

The summary:

```
run: instructions 940172400, RSP instructions 118405057, frames 600, pc 80029FC4
run: virtual 10.02 s, real 18.29 s; fps emulated 59.82, real 32.80; 51 M instructions/s
```

The exit status is 0 for a limit, 1 when the image did not boot, 2 for a
refused command line.

Its tests (in an n64 build): `n64_dev` (in an lle build `n64_dev_lle`,
the hardware on hand-made cases), `n64_low` and `lower_n64_low` (a boot,
DMA, frames and their hashes, evaluated and lowered to C), and with a ROM
image (`XSPE_TEST_N64_ROM`) the game run `gamerun_n64_rom` (60 frames)
(tests/sys/n64/tests.cmake).

## The GameCube

A build with `-DXSPE_MACHINE=gc` makes the Nintendo GameCube's binary
(src/sys/gc/README.md): the Gekko recompiled to x86-64 (the `gekko` model
of the PowerPC description, 32-bit, with paired singles; `--interp`
interprets it), its accesses through
the memory map behind its BATs, the VI's picture through Vulkan. The only
mode is `hle`: the IPL is not run.

```sh
cmake -S . -B build-gc -G Ninja -DXSPE_MACHINE=gc && cmake --build build-gc --target kit
build-gc/kit.gc.gekko.hle [options] IMAGE
```

`IMAGE` is a DOL (a program built with devkitPPC and libogc). It starts as
the IPL leaves a program: MSR, the BATs, HID0-2 and low memory set
(src/sys/gc/dol.lisp). Frames are the VI's fields (60 a second in NTSC).
GX draws through its reference rasterizer (src/isa/gx), on the CPU; the
picture shown is the XFB the program copies to memory. The GameCube's own options are in its page,
[src/sys/gc/README.md](../src/sys/gc/README.md#the-command-line).

Time is the machine's clock, core cycles: a run is the same for the same
DOL and input. Each instruction takes `--cpi` cycles (the 750's own cycle
counts are not described). The summary:

```
run: instructions 968863415, frames 120, pc 8000BE40, unmapped accesses 0, UART bytes 0
run: virtual 1.99 s, real 11.63 s; fps emulated 60.19, real 10.31; 83 M instructions/s
```

The exit status is 0 for a limit, 1 when the DOL did not load, 2 for a
refused command line.

Its tests (in a gc build): `gc_dev` (the devices on hand-made cases),
`gc_low` and `lower_gc_low` (a DOL of ours boots, draws its XFB and takes
interrupts, evaluated and lowered to C) (tests/sys/gc/tests.cmake).

## The Atari 2600

A build with `-DXSPE_MACHINE=a2600` makes the Atari 2600's binary
(src/sys/a2600/README.md): the 6507 interpreted, the TIA and the 6532 RIOT
raced cycle by cycle. The three modes hle, mle and lle are the same
machine: the console has no firmware.

```sh
cmake -S . -B build-a2600 -G Ninja -DXSPE_MACHINE=a2600 && cmake --build build-a2600 --target kit
build-a2600/kit.a2600.mos6507.hle [options] IMAGE
```

`IMAGE` is a cartridge image of 2 KiB or 4 KiB, told apart by its size: a 2 KiB
board answers twice in the window (`$1000` and `$1800`). The program is the
cartridge, from its reset vector at `$FFFC`, which the 6507 sees at `$1FFC`.
An image of another size names a bankswitching board, which is not
described yet: the run refuses it and says so. The shared options mean
the same as for the PS3's binary; the 2600's own:

| Option | |
|---|---|
| `--tv N` | the TV standard: 1 NTSC (default), 2 PAL |
| `--difficulty N` | the console's difficulty switches: bit 0 player 0, bit 1 player 1; a bit set is pro (A) |
| `--bw` | the colour / black and white switch at black and white |
| `--p0 N`, `--p1 N` | a port's controller: 0 a joystick (default), 1 paddles |

Time is the machine's clock, the CPU's cycles: one is three of the TIA's
colour clocks, so a cycle is 88/105 microseconds on NTSC and 3000000/3546895
on PAL. A frame ends where the program ends VSYNC, or at 400 lines with
no VSYNC (the guard), so a run is the same for the same image and input.

The picture is not drawn yet: the playfield, the objects and the palette
are not described (src/sys/a2600/README.md, "What is not described yet"),
the window is black and the summary says so. The sound is not modelled
either.

The pad is the console's controllers. The joystick is the host pad's
d-pad and its Cross button (the fire, on the TIA's INPT4 and INPT5, read
through the VBLANK latch); the paddles are the two sticks (the left port's
two paddles from pad 0's left stick, the right port's from pad 1's) with
their triggers on Cross and Circle. The console's two slide switches are
the options above; game select and game reset are the host pad's Select
and Start buttons, held for as long as the script or the window presses
them. A pad script's button names are the usual ones (up, down, left,
right, cross, circle, select, start; docs/run.md, "Scripted input").

A save state holds the whole machine: the CPU, the RIOT's RAM and
registers, the TIA's latches, the cartridge and the counters (the console
has no other state).

## The Mega Drive

A build with `-DXSPE_MACHINE=md` makes the Sega Mega Drive / Genesis
binary ([src/sys/md/README.md](../src/sys/md/README.md)): the 68000
interpreted (`m68000` model of `src/isa/m68k`, with `m68k-bus`), the Z80
sound CPU (`src/isa/z80`), the 315-5313 VDP reference renderer through
Vulkan, 6-button pads on ports 1 and 2, and 48 kHz stereo audio from the
YM2612 (FM/DAC) and SN76489 PSG. The one mode is `hle`.

```sh
cmake -S . -B build-md -G Ninja -DXSPE_MACHINE=md && cmake --build build-md --target kit
build-md/kit [options] IMAGE
```

`IMAGE` is a cartridge ROM image as the 68000 sees it (`.md` or `.bin`,
up to 4 MiB). The console's region is chosen from the header (`--region`
overrides it: `auto`, `us`, `eu`, `jp`). Frames are vertical blanks
(60 a second in NTSC, 50 in PAL), shown at 4:3. Its own options are in
its page, [src/sys/md/README.md](../src/sys/md/README.md#options).

The pads on ports 1 and 2 are 6-button controllers (backward compatible
with 3-button games): Square is A, Cross is B, Circle is C, Start is
Start, L1 is X, Triangle is Y, R1 is Z, Select is Mode, and the d-pad is
the directions.

Its tests (in an md build): `md_dev` (the hardware on hand-made cases),
and with a ROM image (`XSPE_TEST_MD_GAME`) the game run `gamerun_md_game`
(1800 frames, frame hashes against `tests/golden/md_game.out`)
(`tests/sys/md/tests.cmake`).

## Input

The input back end is a build option, `-DXSPE_INPUT_HOST` (docs/hid.md),
defaulting to `auto`: it pairs with the resolved `XSPE_WINDOW_HOST` and picks
the most raw and lightweight back end on native builds (for example
`x11_raw_xi2` on FreeBSD/Linux with `x11_raw`, falling back to `x11_raw_core`
if the probed server lacks XI 2.0; `sdl3` on Windows with `win_raw`, falling
back to `rawinput_xinput` when SDL3 is absent; `dos` on MS-DOS; `ainput`/`evdev`
on Android) or the broadest-coverage back end on non-native/CI builds (`sdl3`
with `sdl3`, `x11_raw` with `x11_raw`, `sdl3` falling back to `rawinput_xinput_dll`
with `win_raw`), falling back cleanly to `none`.
Configure prints what `auto` resolves to. Only the chosen back end is compiled in;
it replaces the `KIT_INPUT` setting of earlier kits. The guest reads the
host's state at its own poll, with no queue between (docs/hid.md,
"Latency").

## MS-DOS

A build with `-DXSPE_PLATFORM=dos -DXSPE_HOST=i386 -DXSPE_I386_MODELS=i486`
makes the binary for MS-DOS: `<build>/kit.n64.vr4300.hle`, a static 32-bit
ELF, with the same name as on unix ([The binary's name](#the-binarys-name))
and no `.elf`. On machines whose guest is also IA-32 (`q35`, `xbox`),
`XSPE_I386_MODELS` stays the guest CPU model (`qemu64`, `i686`) while the
host compiler `-march` defaults to `i486` on DOS and can be set separately
with `-DXSPE_I386_HOST_MARCH`. The loader `XSPE.COM` runs it (tools/dosload/README.md).
DOS uses names of 8.3 characters, and xspe does not make a short name: it
uses the name's first 8.3 part, `KIT.N64` (`kit` and the first three
characters of the console). Copy the binary to the DOS disk under that name
(`mcopy -i disk.img build-dos/kit.n64.vr4300.hle ::/KIT.N64`; a copy that
keeps long names gives a short name of its own, `KITN64~1.HLE`). This
assumes that a DOS build is HLE, as most are, and that no two builds on one
disk have the same short name: `kit.ps3.cell.hle` and `kit.ps3.cell.mle`
are both `KIT.PS3`. clang and ld.lld are
necessary. The build has no Vulkan, SDL 3, FFmpeg or host threads. Guest
memory is one window of at most 1 GiB. Measure the speed with an
`XSPE_MODE=hle` build.

```sh
cmake -S . -B build-dos -G Ninja -DCMAKE_C_COMPILER=clang -DXSPE_PLATFORM=dos \
    -DXSPE_HOST=i386 -DXSPE_I386_MODELS=i486 -DXSPE_MACHINE=n64 -DXSPE_MODE=hle -DXSPE_MACHINE_INTERP=ON
cmake --build build-dos --target kit dosload
```

On DOS (FreeDOS or MS-DOS with HimemX, no EMM386, an i486 with an FPU):

```
XSPE KIT.N64 --no-gpu D:\240P.Z64
```

The N64 shows its pictures on a 3dfx Voodoo2 when there is one
(src/present/vddisp.lisp). Without one, it runs and does not show them.
`--frame-hash` does not need the card. No pads and no save states on
DOS.

The audio host is a build option, `-DXSPE_AUDIO_HOST`: `auto` (the default,
resolving on DOS to `pcm`: a Gravis UltraSound by `ULTRASND`, else a Sound Blaster by
`BLASTER`), `pcm`, `sb` or `gus` (that card alone), `opl2` or `opl3` (the chip at 388h plays the audio as voices),
`speaker` (the PC speaker plays one voice) or `none`. The cards and chips are
DOS builds only, and only the chosen one's code is in the binary. A run on a
PC without the chip the build is for says so and has no audio
(docs/audio.md, "Synth hosts").

```sh
cmake -S . -B build-dos-opl -G Ninja -DCMAKE_C_COMPILER=clang -DXSPE_PLATFORM=dos \
    -DXSPE_HOST=i386 -DXSPE_I386_MODELS=i486 -DXSPE_MACHINE=n64 -DXSPE_MODE=hle -DXSPE_MACHINE_INTERP=ON \
    -DXSPE_AUDIO_HOST=opl2
``` In 86Box (tools/dosload/dos86.py, bench.py), on the
Intel Classic/PCI with an i486DX2-66 and a Voodoo2, the interpreted hle
build gives the same frame hashes as the FreeBSD build. In the 240p Test
Suite it uses 9.4 MiB of a 16 MiB machine. Power on gives RDRAM and its
hidden bits (12 MiB) as zeros through host-mem-zero. On DOS, those pages
stay without frames until the game touches them.
It runs at about 0.1 M guest instructions a second:

| Image | Frames | Real time | ms a frame |
|---|---|---|---|
| n64-systemtest | 30 | 289.7 s | 9656 |
| 240p Test Suite | 31 | 590.9 s | 19060 |

(Boot included. The real time is the guest's: the loader's PIT clock.
16 MiB and 32 MiB give the same times.) The command above builds the
interpreter (`-DXSPE_MACHINE_INTERP=ON`) for that 16 MiB machine. Without
it, the build is the recompiled one, the default on IA-32, which gives the
same hashes. It needs a 64 MiB
machine for the recompiler's block table, and in the first 5 frames of the
240p Test Suite it takes 19178 ms a frame (12170 interpreted): those frames
are mostly translation.
`gamerun_n64_dos` (tests/dos/tests.cmake) runs `XSPE_TEST_N64_ROM` for 60
frames on that machine, with 64 MiB for a recompiled build.

### The PS3 on MS-DOS

The PS3's DOS baseline is a Pentium II (MMX, SYSENTER, FXSAVE; 86Box has
no Pentium III) and FreeDOS, using direct VBE display (`-DXSPE_GPU=sw`,
the default on DOS). Its guest
memory is the `regions` layout, not a window (docs/design.md, "The PS3 on
a 32-bit host"): the machine sets it, nothing to give. On DOS a guest
address is the host address: the loader keeps the low half of the linear
space free for it (tools/dosload/README.md), and a guest access to a
region that is not memory ends the run with the loader's reason 7 and
the address as `cr2=`.

```sh
cmake -S . -B build-dos-ps3 -G Ninja -DCMAKE_C_COMPILER=clang -DXSPE_PLATFORM=dos \
    -DXSPE_HOST=i386 -DXSPE_I386_MODEL=i686 -DXSPE_I386_FEATURES="mmx;sep;fxsr" \
    -DXSPE_MACHINE=ps3 -DXSPE_MODE=hle -DXSPE_GPU=sw -DXSPE_MACHINE_INTERP=ON
cmake --build build-dos-ps3 --target kit dosload
```

This build is the interpreted one (`XSPE_MACHINE_INTERP=ON`). With
`XSPE_MACHINE_INTERP=OFF` the SPUs are recompiled (src/rec/spu.lisp: a
128-bit register as four 32-bit words, the local store's loads native; the
stores and the floats interpreted) and the PPU is recompiled
(src/rec/ppci386.lisp: a 64-bit register as two 32-bit halves, the integer
core native, branches, the FPU and VMX interpreted; docs/rec.md, "The PPU
on IA-32"); `--spu-lockstep` checks each SPU block against the
interpreter. On DOS:

```
XSPE KIT.PS3 --deterministic --fs-root FS D:\BASIC.ELF
```

DOS has no host threads, so the guest threads are always on the
deterministic scheduler; `--fs-root` names the folder that holds the
console's file system. With `XSPE_GPU=sw` (`src/sys/ps3/raster.lisp`),
the software rasterizer draws clears and primitives on the CPU and a flip
shows the display buffer into the VBE linear framebuffer (`docs/window.md`,
"The direct display").
In 86Box on the Intel SE440BX-2 with a Pentium II 400 and 512 MiB
(`dos86.py --machine p2`), the ps3autotests' `cpu/basic` prints its
`Hello World!` and exits 0, 31 s from power on. A test that writes
`/app_home/output.txt` runs with `dos86.py --fs DIR` (DIR holding an empty
`app_home/`) and the kit's `--fs-root FS`; the file comes back as
`<out>/fs/app_home/output.txt`.

The names on DOS. FreeDOS (no long-name driver) takes 8.3 names in one
case; the PS3's file systems take long names and tell cases apart. The dos
resolute (`tools/ctil/resolute/dos/dos.c`, "Names") gives each guest name
a DOS name in its folder: an upper-case 8.3 name is itself; a lower-case
8.3 name is its upper-case form (`dev_hdd0` is `DEV_HDD0`); any other
name, or one whose other case is there already, is an alias: up to 3 of
its letters, `~`, 4 digits of a hash, its extension when that is 3 letters
or fewer (`AMBR00001` is `AMB~C0LN`, `report.jsonl` `REP~51QL`). The
folder's `XSPENAME.LST` holds a line `ALIAS real-name` for each name that
is not itself, so a listing gives the real names (the list is hidden) and
the names stay from run to run. A name whose upper-case form is a file
that no line names (put there by DOS tools) is that file. `dos86.py --fs`
makes the aliases and lists for the folder it copies in, and gives the
real names back to what it copies out. DOS takes paths of at most 66
bytes: a folder whose entries could pass that is made far, below
`FS\~FAR` (tools/dosload/README.md); `dos86.py --fs` makes and reads
those too, so `<out>/fs` holds each folder in its place, under its real
name. Unlink, rmdir, rename, directory
entries, ftruncate and times work; a directory moved to another directory
is refused (MS-DOS renames a directory in its own folder only), and a
file's time is the DOS clock's, not the guest's date.

## Windows 98

A build with `-DXSPE_PLATFORM=win32 -DXSPE_HOST=i386` makes the binary for
Windows 98 Second Edition: `<build>/kit.gba.arm7tdmi.hle.exe`, a 32-bit
console program (subsystem 4.0) that imports kernel32, msvcrt.dll and
winmm alone. As on Android, the build stays the building system's: ctil
and the tools are its programs, and only the kit is compiled and linked by
mingw-w64's gcc (`XSPE_WIN32_CC`, default `i686-w64-mingw32-gcc`;
cmake/win32plat.cmake). `XSPE_WIN32_OS` is the oldest Windows the kit runs
on, `win98se` the one value now: the headers are given its version
(`_WIN32_WINDOWS`, `WINVER` 0x0410, `_WIN32_WINNT` 0x0400), so that a call
of a later Windows does not compile, and a host row says the version it
needs as `win32>=<version>` (cmake/hostrow.cmake: 500 is Windows 2000, 600
Vista). The C library is msvcrt.dll (`-mcrtdll=msvcrt-os`), never the
UCRT, and winpthreads is not linked. The CPU is the IA-32 model's
(`XSPE_I386_MODELS`; `-DXSPE_I386_FEATURES='mmx;fxsr;sse'` for a Pentium III
or later). The build has no Vulkan, SDL 3 or FFmpeg. The window is `win_gdi`
(docs/window.md): a Win32 window drawn by the GDI alone, its picture a DIB
section copied by StretchBlt, with no wait for a vblank (Windows 98 has no
compositor, and the frame's schedule paces). The input is `winmm`
(docs/hid.md): the window's keystroke and mouse button messages, and
winmm's joysticks. The audio host is `none` until its Windows 98 host is
there.

```sh
cmake -S . -B build-w98 -G Ninja -DXSPE_PLATFORM=win32 -DXSPE_HOST=i386 -DXSPE_I386_MODELS=i686 \
    -DXSPE_I386_FEATURES='mmx;fxsr;sse' -DXSPE_MACHINE=gba -DXSPE_GPU=sw
cmake --build build-w98 --target kit
```

The win32 resolute is the one of later Windows, with Windows 98's forms of
the calls that Windows 98 has not, in tools/ctil/resolute/win32/win9x.h
([W32-9X], measured on Windows 98 SE): the slim locks as a lock word, the
condition variables as a count and a semaphore, `InitOnceExecuteOnce`, the
vectored exception handler (guest memory's commit on a fault) as one
unhandled-exception filter, a read or write at an offset as
`SetFilePointer` and the call under one lock, and every wide path call as
its ANSI call in the code page (a name the code page cannot hold is
refused; a path is at most 260 bytes). Windows 98's UTF-8 conversion takes
no flag, so a path's UTF-8 is checked by a round trip. The file host is
`pread`; `iocp` needs Vista. The run loop's waits are `Sleep` with the
timer at 1 ms, and src/hostisa/platform/win32.lisp prices them
(tests/hostisa/w32cal.c, measured on the machine).

To check a kit on Windows 98 itself, `tests/win32/impchk.c` (built for it
as its header says) reads the kit's imports and asks Windows for each: a
kit that Windows 98 loads has none missing. `tests/win32/w9xtest.c` runs
win9x.h's forms there (`w9xtest C:\TEMP`, "w9xtest: 0 failed"); ctest's
`win32_w9x` builds it and checks its imports on any machine with mingw-w64,
and runs it under wine with `XSPE_TEST_WIN_WINEPREFIX`. On the D600
(Pentium M 1.4 GHz) the GBA's cartridges of tests/sys/gba (`gba_boot`,
`gba_devices`, `gba_eeprom`, `gba_bioscalls`, `gba_sound`, `gba_rtc`,
`gba_rec`) give their tests' peek words, interpreted (the GBA has no
recompiler on i386, so `gba_rec`'s recompiler lines do not come), 10
frames in 50 to 81 ms, and a paced run keeps up with real time.

The PS3 on Windows 98 is interpreted (`XSPE_MACHINE_INTERP=ON`), its
regions placed where a Windows 98 process can have them (docs/design.md,
"The PS3 on 32-bit Windows"):

```sh
cmake -S . -B build-w98ps3 -G Ninja -DXSPE_PLATFORM=win32 -DXSPE_HOST=i386 -DXSPE_I386_MODELS=i686 \
    -DXSPE_I386_FEATURES='mmx;fxsr;sse' -DXSPE_MACHINE=ps3 -DXSPE_MODE=hle -DXSPE_GPU=sw \
    -DXSPE_MACHINE_INTERP=ON
cmake --build build-w98ps3 --target kit
```

On the D600, `ps3_synth`'s program (tests/sys/ps3/loader/synth.s) prints
its line and exits 0, 389 instructions as on x86-64: in 169 ms from start
to exit with `--deterministic`, and in 171 to 338 ms (two runs) with the
guest threads on host threads.

## The Vita

A build with `-DXSPE_MACHINE=vita` makes the PS Vita's binary
(src/sys/vita/README.md): the Cortex-A9's A32 and Thumb recompiled to x86-64
(the pair `a32x86`; `--interp` or `-DXSPE_MACHINE_INTERP=ON` interprets), the
system's software as HLE by NID, its NID table made from ScarletNX's Vita
driver's `.hook` specs and committed (docs/design.md, "Tables of another
project"); `-DXSPE_MODE=lle` leaves the HLE out (every system import
unknown).

```sh
cmake -S . -B build-vita -DXSPE_MACHINE=vita
cmake --build build-vita --target kit -j3
build-vita/kit.vita.a9.hle [options] GAME
```

`GAME` is a game's folder as the console keeps it, `ux0:app/<title ID>`
(`eboot.bin`, `sce_module/`, `sce_sys/`), decrypted (a dump for Vita3K: an
encrypted SELF does not load). Its update, `ux0:patch/<title ID>`, is found
beside it (`.../patch/<title ID>` for `.../app/<title ID>`) or given with
`--update DIR`: its `eboot.bin` and `sce_module/` are the ones loaded, and
its files are seen over the game's in app0:. Nothing is copied; files are
read in place as the game asks for them. `GAME` may also be a VPK (a zip of
a game's folder, as homebrew ships): it is installed first, as the
console's installers do, into `ux0:app/<title ID>` below the platform's
root (`vita/ux0/app/<title ID>`, the title ID from its `param.sfo`), each
member checked and written unless the file there has its size and CRC-32
already, and the game is read from there; its update is the one at
`ux0:patch/<title ID>` beside it (`--update` is refused with a VPK). The shared options mean what they
do for every machine ("Options of every machine"); frames are vblanks (60 a
virtual second). `--log N`: 1 the loader's summary, module starts, threads,
unknown imports at their first call; 2 every import's binding, the files
opened, memory blocks, the threads and HLE call counts at the end; 3 every
HLE call and every unknown call. Its own options are in its page,
[src/sys/vita/README.md](../src/sys/vita/README.md#the-command-line).

The guest's clock is its instructions at 444 MHz; an HLE call counts as
one. Threads run one at a time on a deterministic scheduler, so a run is
the same every time. ux0: and savedata0: are directories below the
platform's root (`--fs-root`): `vita/ux0/...`, the save data
in `vita/ux0/user/00/savedata/<title ID>`. Pad 0 is the PS3's table's
keyboard and gamepad (L1 and R1 are the Vita's L and R). The window's
mouse touches the front panel with its left button and the rear panel with
its right button; a pad script touches them with `touch front|rear X Y`.
The motion sensors report a console at rest, face up.

The GPU (src/isa/gxm) draws through the presenter (src/isel/gxmvk*.lisp):
SceGxm's scenes and draws become the abstract graphics state; a frame buffer
the GPU drew is shown from its image. At the end of a run it says its draws
and why any was skipped, its programs and textures (`gxmvk:` lines). Until
the USSE translation merges, programs are a stub's flat colours (positions
taken as clip coordinates, a sampled texture when the program has a sampler).

```sh
# PCSA00017 with its update, 5 million instructions
build-vita/kit.vita.a9.hle --no-gpu --deterministic --insns 5M app/PCSA00017
```

The summary: instructions, vblanks, frame buffers set and shown, HLE
functions without a body (*todo*) and unknown imports called, virtual and
real time. Exit status 0 at a limit or the program's exit, 1 when the game
did not load, 2 for a refused command line, 3 for a CPU exception (an instruction the
interpreter lacks: src/isa/a32 has no VFP, NEON, exclusives or CP15 yet) or
a deadlock.

Its tests (in a vita build): `vita_load` (fixtures from our own assembly),
tests/sys/vita/tests.cmake; its game runs (docs/tests.md, "Game runs"):
`gamerun_vita_game` and `gamerun_vita_game_gxm`, registered when
`XSPE_TEST_VITA_GAME` is given.

## A synthetic emuMMC

An `nx` build in `lle` mode (src/sys/nx/README.md) boots a payload such as
Hekate, and Atmosphère's fusee after it. fusee reads the console's eMMC,
which xspe does not have: `tools/emummc` makes an emuMMC for it instead,
from a "stripped firmware" (a folder of a firmware's NCAs, the files of a
system update, not an image of a console's eMMC) and a keys file:

```sh
build/tools/emummc/emummc --fw FIRMWARE --keys prod.keys --sd sd.img -o sd.simg
build-nxlle/kit.nx.a57.lle --headless --frames 1500 hekate.bin --sd sd.simg --keys prod.keys
```

`sd.simg` is the SD card image `sd.img` (an MBR, a FAT32 first partition:
Hekate and Atmosphère's release) with the emuMMC after it, at the first 16
MiB boundary, and `emummc/emummc.ini` on its FAT32 naming that sector
(Atmosphère's partition emuMMC). It is a sparse image: about the
firmware's size on disk, 30 GiB as a card. Without `--sd`, the output is
the emuMMC alone (BOOT0, BOOT1, the user area), for a card's sector of
your own.

The emuMMC holds what a console's eMMC does where the firmware gives it:
the BCTs and package1 in BOOT0 and BOOT1, a GPT with the 32 GB eMMC's
partitions, package2 in BCPKG2-1 to -4, and SYSTEM and USER as FAT32
volumes encrypted with the keys file's `bis_key_02` and `bis_key_03`,
SYSTEM holding every NCA where ncm looks for it (Atmosphère's ncm builds
its content database from them). PRODINFO holds a synthetic calibration
binary (CAL0) for a console of its own, as the zero secure boot key makes
its keys its own: a valid header (its CRC-16 and the body's SHA-256), every
block's CRC-16 or SHA-256, serial number `XAW00000000000` (Atmosphère's
blank one), region USA, product model Nx; settings reads its region code
from it, erpt its serial number. With the keys file's `eticket_rsa_kek` it
holds an eTicket device key, which es has Exosphère import at boot: an
RSA-2048 key pair made from a fixed seed (the same in every image),
encrypted and MACed as Exosphère checks it, for device id 0 (xspe's fuses),
and its public part in the eTicket certificate, unsigned. The other keys
and certificates are zeros, no signature is made. PRODINFOF is an empty
FAT12. Both are
encrypted with BIS key 0 as Exosphère makes it on xspe's console, whose
fuses read below patch version 7Fh (the calibration's secure data from the
device key); `--fuse-patched` makes it from `bis_key_source_00` as on a
later console. The values, and which of them are *unverified*, are in
`tools/emummc/cal0.c`. Not made: SAFE, the repair BCPKG2s and the
keyblobs.
`--mariko` takes Mariko's package1 and BCT, `--exfat` the exFAT boot
packages. The keys file needs `header_key`, the `key_area_key_system_NN`
of the firmware's NCAs and the two BIS keys. The firmware, the keys and
the image are a console's content: they stay on this machine.

## The JVM

A build with `-DXSPE_MACHINE=jvm` makes a binary that runs the static
`main` of one Java class file (src/sys/jvm/README.md). The bytecode is
interpreted as the edition `XSPE_JVM_MODELS` names first (`se21` by
default) describes it. The class library is HLE: only the few classes and
natives that print values with `System.out.println`. `-DXSPE_MODE=lle`
leaves the HLE out: the class loads, and its first reference to the
library stops the run with the class's name. The machine has no display:
it runs as with `--no-gpu`, so it needs neither Vulkan nor SDL3.

```sh
cmake -S . -B build-jvm -DXSPE_MACHINE=jvm -DXSPE_MEDIA_HOST=none -DXSPE_WITH_VULKAN=OFF -DXSPE_WITH_SDL3=OFF
cmake --build build-jvm --target kit -j2
build-jvm/kit.jvm.se21.hle [options] Hello.class
```

The class file is read through the platform's host files. A "frame" is a
slice of 1000000 instructions (for `--frames` and the watchdog); the
virtual clock counts 1000 instructions a microsecond, a nominal rate. A
run stops with a named reason when the runtime cannot do a thing (a
second class, `<clinit>`, a full heap, ...), and exits with status 3.

## The C bitcode

A build with `-DXSPE_MACHINE=cbc` makes a binary that runs one program
`tools/xcc` made (`xcc --exe`, src/sys/cbc/README.md): C lowered to the C
bitcode of `src/isa/cbc`, recompiled onto x86-64 (`XSPE_AUTO_PAIR_cbcx86`, `cmake/pairplans.cmake`),
its system calls answered by the platform's resolute. It is how xspe runs
C it compiled itself. The machine has no display: it runs as with
`--no-gpu`, so it needs neither Vulkan nor SDL3.

```sh
cmake -S . -B build-cbc -DXSPE_MACHINE=cbc -DXSPE_BUILD_XCC=ON -DXSPE_MEDIA_HOST=none -DXSPE_WITH_VULKAN=OFF -DXSPE_WITH_SDL3=OFF
cmake --build build-cbc --target kit xcc -j2
build-cbc/kit --deterministic --log 0 hello.exe -- one two
```

The program's arguments follow `--`; its argument 0 is IMAGE. The run
ends when it calls `exit` (or runs a `halt`), and the binary's exit status
is the program's. `--deterministic` runs it as fast as the host goes,
with no pacing and no pace line; `--log 0` leaves the output the
program's alone.

## Profiling the binary

On FreeBSD, use `pmcstat` with `--no-gpu`. It stops sampling once the NVIDIA
driver is loaded.

```sh
pmcstat -n 50000 -P CPU_CLK_UNHALTED.THREAD_P -O /tmp/kit.pmc build/kit.ps3.cell.hle --no-gpu --deterministic --frames 60 game.iso
pmcstat -R /tmp/kit.pmc -G /tmp/kit.txt     # call graph, hottest functions first
```

The functions of the lowered description keep their names
(`f_<package>__<name>_<n>`). Recompiled guest code shows as unknown.

## Tests that run the binary

| Test | |
|---|---|
| `auto_<name>` (label `auto`) | each ps3autotests program (`-DXSPE_AUTOTESTS`, an RPCS3/ps3autotests checkout) run with `--no-gpu --deterministic`, its TTY or `/app_home/output.txt` against the `.expected` (`tests/sys/ps3/auto`); known failures are listed there |
| `gamerun_ps2_disc` (a game run, a build target) | a PS2 build: `XSPE_TEST_PS2_DISC` with `--no-gpu --deterministic --frame-hashes` for the frames `tests/sys/ps2/disc.txt` gives; the pictures it lists must appear, and no syscall without HLE be called (`tests/sys/ps2/kitdisc.cmake`; the log stays in `build-ps2/tests/sys/ps2/ps2_disc`) |
| `gamerun_n64_gfx` (a game run, a build target) | an N64 build with `-DXSPE_N64_GFX_CHECK=ON`: `XSPE_TEST_N64_ROM` for 600 fields with each graphics task run on the RSP and then in HLE from the same state; passes when tasks were compared and none differs (`tests/sys/n64/gfxrom.cmake`, src/sys/n64/gfx/README.md) |
| `gamerun_kit_disc` (a game run, a build target) | the disc image `XSPE_TEST_DISC` headless and deterministic for 120 flips: at least 100, no call of an unknown import or an HLE function without a body (`tests/sys/ps3/loader/kitdisc.cmake`); the frames stay in `build/tests/kit_disc/frames` |

## Keeping this document current

`tools/ci/check-docs.py` (test `docs_check`) holds this document and the
machines' pages to the checkout. It names no machine: the machines are the
folders of `src/sys` with a `main.lisp`, read when it runs. A change that
adds an option without its row fails it, and so does a new machine without
its page:

* each option `src/run/machine.lisp` declares has a row in this document's
  table under `<!-- options -->`, with a default, and each row is of a
  declared option; the same for each machine's `main.lisp` and the table
  under `<!-- options -->` in its page;
* each setting the resolutes read (`CTIL_ENV("NAME")`) is declared, so that
  `--help` lists it, and has its row under `<!-- settings -->` in the page
  of the file that declares it;
* the line under `<!-- modes -->` in a machine's page is the machine's
  `XSPE_MACHINE_MODES`;
* the words of a run's first line are the ones this document uses;
* an option named in this document, in README.md, in docs/tests.md or in a
  machine's README is one a machine declares;
* links resolve, and a long document of docs/ has its `## Index`
  (`tools/ci/check-docs.py --index` writes it);
* each folder of `tools/` has its row in [tools.md](tools.md).

The test `kit_help_docs` runs the build's own binary: each option and
setting its `--help` lists has its row here or in its machine's page. The
test `kit_options` takes a machine's own refusals from
`tests/sys/<machine>/kitopts.txt` when the machine has that file.
