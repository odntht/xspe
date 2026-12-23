<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

# PS3 as a host

xspe plans to build kits that run directly on Cell Broadband Engine (PS3) hardware with `-DXSPE_PLATFORM=lv2` (or
`-DXSPE_PLATFORM=unix` on OtherOS Linux `ppc64be`). `XSPE_HOST` is derived automatically from the platform and
[src/isa/ppc/cpuhost.cmake](../src/isa/ppc/cpuhost.cmake) (`ppc`) — never hand-wired by the user.

The long-term goal is **zero hand-written glue and zero external SDK/compiler lock-in**:
- Reuse the declarative descriptions already in the tree (`src/isa/ppc/`, `src/isa/spu/`, `src/sys/ps3/lv2/`,
  `src/dev/gpu/rsx/`) rather than wrapping third-party SDKs (no mandatory PSL1GHT or `ppu-gcc`).
- Bootstrap Phase 1 with freestanding Clang + `ld.lld` (the same pattern as `cmake/dosplat.cmake`), then retire
  the Clang dependency in Phase 2 once `src/rec/emitppc.lisp` enables `XSPE_KIT_CC=xcc` + `cbcaot_ppc64` for
  self-contained cross-target builds to any PPC64 system.

## Index

* [Design principles](#design-principles)
* [Existing building blocks](#existing-building-blocks)
* [Phased bring-up plan](#phased-bring-up-plan)
  * [Phase 1: LV2 platform resolute, big-endian audit, and SW bring-up](#phase-1-lv2-platform-resolute-big-endian-audit-and-sw-bring-up)
  * [Phase 2: declarative PPC64 host emitter, JIT, and xcc/cbcaot_ppc64](#phase-2-declarative-ppc64-host-emitter-jit-and-xcccbcaot_ppc64)
  * [Phase 3: raw RSX presenter and SPU offload](#phase-3-raw-rsx-presenter-and-spu-offload)
* [Platform constraints](#platform-constraints)
  * [The kit's ABI](#the-kits-abi)
  * [Memory budget and arena layout](#memory-budget-and-arena-layout)
  * [Host endianness](#host-endianness)
  * [Code cache and executable pages](#code-cache-and-executable-pages)
* [Build configuration](#build-configuration)
* [Back ends](#back-ends)
  * [Window and display](#window-and-display)
  * [Audio](#audio)
  * [Input](#input)
  * [Files and threads](#files-and-threads)
  * [The program's folder](#the-programs-folder)
  * [What the core asks of LV2](#what-the-core-asks-of-lv2)
* [Verification and bring-up gate](#verification-and-bring-up-gate)
* [Non-overlapping ownership](#non-overlapping-ownership)

## Design principles

- **Platform = OS/ABI, Host = ISA (derived automatically):** `XSPE_PLATFORM` names the OS/ABI (`unix`, `dos`,
  `android`, `win32`, and now `lv2`), while `XSPE_HOST` is automatically selected from `src/isa/*/cpuhost.cmake`
  (`cmake/hostdefault.cmake`, `src/files.cmake`). Under `XSPE_PLATFORM=lv2`, `XSPE_HOST` resolves to `ppc`
  automatically; under OtherOS Linux `ppc64be`, `XSPE_PLATFORM=unix` already applies without adding a new platform.
- **Derive from existing declarative data, avoid hand-written glue** ([isel.md](isel.md), [norm.md](norm.md)):
  - PPC64 host tiles (`src/rec/`) and NV40/RSX shader plans (`src/present/`) are synthesized from `src/isa/ppc`
    and `src/dev/gpu/rsx` via `DEFINSN` and SAT equivalence proofs — no manual translation tables.
  - LV2 syscall stubs and RSX FIFO packets reuse the numbers and layouts already declared in `src/sys/ps3/lv2/`
    and `src/dev/gpu/rsx/`, following the same zero-SDK philosophy as raw `amdgpu`/`adreno`/`i915` (`kmd.lisp`)
    and freestanding MS-DOS (`cmake/dosplat.cmake`).
- **Clang to bootstrap, `xcc + cbcaot` to scale:** freestanding Clang + `ld.lld` brings up Phase 1 immediately
  without external console toolchains; once Phase 2 lands `emitppc.lisp`, the same host emitter powers
  `cbcaot_ppc64` so `XSPE_KIT_CC=xcc` targets PPC64/LV2 (and any future ISA) without hitting external compiler
  limits.
- **No regressions on existing hosts:** every phase lands cleanly behind `XSPE_PLATFORM=lv2` / `XSPE_HOST=ppc` /
  `XSPE_GPU=rsx` with all existing PC/Android tests green and hardware bring-up results recorded in the PR body.

## Existing building blocks

| Piece | Location | Status |
|---|---|---|
| Cell PPU ISA (`ppc64be`, PowerISA 2.02 + VMX) | `src/isa/ppc/` | Complete (guest & cost descriptions) |
| Cell PPU CPU host descriptor | `src/isa/ppc/cpuhost.cmake` | Already discovered by `xspe_cpu_hosts` (`REC_FAMILY=none`) |
| Cell SPU ISA | `src/isa/spu/` | Complete |
| LV2 syscall numbers & ABI contracts | `src/sys/ps3/lv2/` | Complete (can be shared/derived for host stubs) |
| RSX method/register definitions | `src/dev/gpu/rsx/` | Complete |
| Software rasterizer (`XSPE_GPU=sw`) | `src/present/swraster.lisp`, `src/present/swframe.lisp` | Complete (used in Phase 1 bring-up) |
| Target guest machines | `src/sys/ps1/`, `src/sys/gc/`, `src/sys/gba/` | Running on x86-64; GC→PS3 is PPC BE → PPC BE |

## Phased bring-up plan

### Phase 1: LV2 platform resolute, big-endian audit, and SW bring-up

Goal: compile a standalone freestanding C99 kit (`ps1` / `gba`, interpreted with `XSPE_GPU=sw`) using Clang +
`ld.lld` (zero mandatory PSL1GHT/`ppu-gcc`), package a `.self` for HEN/CFW GameOS, and display frames on hardware.

1. **CMake platform module (`cmake/lv2plat.cmake`):**
   - Mirror `cmake/dosplat.cmake` and `cmake/android.cmake`: `ctil` and all generators run natively on the build
     host; only the kit target is cross-compiled freestanding for `powerpc64-unknown-none-elf` (big-endian, the
     ELFv2 ABI: [The kit's ABI](#the-kits-abi)) and linked with `ld.lld` (plus a minimal `.self` packager script
     under `tools/` if needed, never hard-coding external SDK paths).
   - Register `lv2` in `cmake/switch.cmake`, `cmake/hostrow.cmake`, `cmake/kit.cmake`, and `src/files.cmake` (so
     `XSPE_PLATFORM=lv2` automatically sets default `XSPE_HOST=ppc`, caps `XSPE_HOST_MEM_WINDOW` within GameOS XDR
     limits, and picks `lv2` or `none` host rows).
2. **Direct LV2 resolute (`tools/ctil/resolute/lv2/`):**
   - Emit direct PowerPC `sc` syscalls (`r11` = syscall number, `r3..r10` = args) derived from / kept in sync with
     `src/sys/ps3/lv2/` — no external libc or PSL1GHT dependency:
     - `lv2.c` / `lv2.h`: guest memory arena (`sys_memory_allocate` / `sys_mmapper_*`), monotonic clock (`mftb` /
       `sys_time_get_current_time`), waits (`sys_timer_usleep`), filesystem (`/dev_hdd0`, `/dev_usb000` via
       `sys_fs_*`), PPU threads/mutexes/condvars.
     - `winlv2.c`: RSX/GCM double-buffered framebuffer flip (via minimal LV2 RSX memory/context syscalls or thin
       display bring-up) presenting RGBA frames from `swraster.lisp`.
     - `padlv2.c` and `audlv2.c`: DualShock 3 polling into `host-hid-sample` and 48 kHz PCM output.
3. **Host big-endian audit (`ppc64be`):**
   - Audit `tools/ctil/resolute/common/ctilrt.h` (multi-byte loads/stores, `be_scatter_rewrite`,
     `loop_widen_rewrite`, bitfields, RGBA pixel order) and `tools/ctil/` runtime helpers wherever little-endian
     host layout is assumed. Guard with `#if __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__` and verify via `qemu-ppc64`
     (which also enables `XSPE_PLATFORM=unix` on big-endian Linux `ppc64be`).

### Phase 2: declarative PPC64 host emitter, JIT, and xcc/cbcaot_ppc64

Goal: enable native PPC64 code generation in `src/rec/` — unlocking both the runtime JIT (PS1 MIPS→PPC64 and
near-1:1 GC PPC32 BE→PPC64 BE) **and** self-contained `XSPE_KIT_CC=xcc` + `cbcaot_ppc64` builds without Clang.

1. **Activate `ppc` in `src/rec/`:**
   - Switch `XSPE_CPU_HOST_REC_FAMILY_ppc` from `none` to `ppc` in `src/isa/ppc/cpuhost.cmake`.
   - Add `:ppc64` to `*REC-HOST-LAYERS*` in `src/rec/regmap.lisp` (ELFv1/ELFv2 ABI roles: `r1` stack, `r2` TOC,
     `LR`, callee-saved `r14..r31`, scratch `r3..r12`).
2. **Declarative host emitter and plan lowering (`src/rec/emitppc.lisp`, `src/rec/genppc.lisp`):**
   - Mirror `emita64.lisp`/`gena64.lisp` and `emitrv64.lisp`/`genrv64.lisp`, emitting PPC64 words directly from
     `src/isa/ppc` (zero hand-coded guest→host instruction tables).
   - Flush PPU icache in `host-code-commit` (`dcbst` + `sync` + `icbi` + `isync`).
3. **Guest→PPC64 `isel` pairs, PPU cost model, and `cbcaot_ppc64`:**
   - Wire `mips→ppc`, `ppc→ppc`, and `cbc→ppc` through the declarative solver and calibrate `src/core/cost/` for
     Cell PPU's in-order pipeline (branch mispredict and load-hit-store penalties).
   - Add `cbcaot_ppc64` in `tools/cbcaot/` (reusing `emitppc.lisp` + `src/rec/aot.lisp`) and `ppc64-elf` target
     support in `tools/xcc/`, retiring the Clang bootstrap requirement for `XSPE_PLATFORM=lv2` and `ppc64` Linux.
   - Verify emitted blocks and AOT binaries against `src/isa/ppc` oracle and `qemu-ppc64` in `tests/rec/` and
     `tests/xcc/`.

### Phase 3: raw RSX presenter and SPU offload

Goal: move 3D rasterization and parallel workloads off the in-order PPU onto RSX and the 6 user SPUs.

1. **Raw RSX presenter (`XSPE_GPU=rsx`, `src/present/rsx*.lisp`):**
   - Follow the raw GPU presenter architecture (`am*.lisp`, `i9*.lisp`, `nvrm*.lisp`, `pica`, `sgx`), writing
     NV40/RSX FIFO commands from `src/dev/gpu/rsx` definitions and lowering `grv` shaders to NV40 VP/FP via `isel`.
2. **SPU worker offload (`src/core/par.lisp` / `src/isa/spu`):**
   - Expose the 6 user SPUs as worker slots for tiled software rasterization, texture decoding, or audio mixing.

## Platform constraints

### The kit's ABI

LV2 and the firmware's modules are ELFv1 code: a function is a descriptor in memory, here with 32-bit halves (the
code's address and the TOC). The kit inside is ELFv2 code, big-endian (`-mabi=elfv2`), because `ld.lld` links ELFv1
objects with no error and then branches to a function's descriptor instead of its code (clang 23.1.6 and `ld.lld` 23,
2026-12-22). ELFv2 has no descriptors, so they are made by hand only where the two sides meet
([lv2sc.h](../tools/ctil/resolute/lv2/lv2sc.h)): the entry, a thread's entry, a callback (`LV2_OPD`), and the
functions the kit imports from a module. A call into a module leaves ELFv1's frame below it (48 bytes of links and 64
for the parameters), which an ELFv2 caller does not. Phase 2's recompiler (`src/rec/emitppc.lisp`) writes ELFv1 code
today, so its blocks need the same care at their entry.

### Memory budget and arena layout

PS3 hardware has 256 MiB XDR main RAM plus 256 MiB GDDR3 VRAM on the RSX.
GameOS leaves a program 209 MiB of the main memory (214,016 KiB, measured on 2026-12-23 with system software 4.92 and
HEN); with the N64's kit in it, its code region of 64 MiB included, 52 MiB are free.
Guest memory is a window of addresses (`XSPE_HOST_MEM_WINDOW`, 1 GiB by default; an access past it stops the
program), and the host puts RAM only behind the parts the machine names in its `machine.cmake`
(`XSPE_MACHINE_MEM_PARTS`): 41 MiB for the GBA. A machine that names none is refused.
Guest memory windows must stay compact (e.g., 2–32 MiB for PS1/GC kits, never assuming multi-GiB sparse virtual
reservations), and large static tables in `kit.c` must be audited for RAM footprint.

### Host endianness

All currently active `xspe` hosts (x86-64, IA-32, AArch64, RV64) are little-endian. Cell PPU under LV2 GameOS and
classic OtherOS is big-endian (`ppc64be`). Any resolute or runtime helper that reinterprets integers as byte arrays
or exchanges little-endian guest words must guard with `#if __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__`.

### Code cache and executable pages

LV2 gives a program no memory that may run. The recompiler writes its code into the kit's own code segment, whose end is
free for it (`tools/ctil/resolute/lv2/codelv2.c`, `.codecache` in `lv2.ld`): PS3HEN maps every program's code
segment writable too, and a console runs what is written there and what is written over it (system software 4.92). Each
write is followed by `dcbst`, `sync`, `icbi`, `sync` and `isync`. The block tables are smaller than on a PC (the switch
`rec-small`, on for LV2), since LV2 gives memory whole.

A system that keeps the code segment read-only would end the program at its first block. So the kit asks LV2 for the page's
attribute (call 351) before its main runs, and where the answer is read-only it says so by name and adds `--interp`: the
guest's program is interpreted. No console without PS3HEN was tried.

How large the region is follows from what is left (`cmake/lv2mem.cmake`): 200 MiB of what GameOS leaves a program
(`XSPE_LV2_RAM_MIB`), less the machine's parts, the kit's own 12 and 32 to stay free, and 64 at most. The segment is there
before the program's first instruction, so the build has to say it. Both of today's machines get 64. When the region is
full every block is dropped and made again, at about 80 microseconds each: a scene of the N64 has 16,654 different blocks in
40 MiB, and with a region of 16 MiB made 55,512, a tenth of its time. The kit says at its start what LV2 has free, and at its
end how often the region was full.

The N64 recompiles by default; the GBA interprets, as that was the faster way in its heavy frames (its `machine.cmake` says
so), and recompiles with `-DXSPE_MACHINE_INTERP=OFF`. A kit that recompiles, of a machine that names a guest for them
(`XSPE_MACHINE_REC_SPU`, today the N64's RSP), also writes that guest's code for the SPUs: the switch `rec-spu`, on for it.
`cbcaot_ppc64` ahead-of-time compilation needs none of this.

In such a kit the N64's RSP runs on an SPU (`src/sys/n64/rspspu.lisp`): one SPU thread takes jobs, each a run of the RSP up to
an instruction that is the PPU's, such as the start of a DMA. `--no-rsp-spu` leaves the RSP to the PPU. Where LV2 gives no SPU
the log has the call and its error, and the PPU runs the RSP. `--rsp-spu-check N` lets the PPU run each job again up to field
N and says what differs.

## Build configuration

Planned CMake invocation (`XSPE_HOST` resolves automatically to `ppc` from `XSPE_PLATFORM=lv2`):

```sh
# Phase 1 bootstrap (freestanding Clang + ld.lld, interpreted SW bring-up)
cmake -S . -B build-lv2 -G Ninja \
  -DXSPE_PLATFORM=lv2 -DXSPE_GPU=sw -DXSPE_MACHINE_INTERP=ON \
  -DXSPE_MACHINE=ps1 -DXSPE_MODE=hle
cmake --build build-lv2 --target kit

# Phase 2+ target (self-contained xcc + cbcaot_ppc64, no Clang required)
cmake -S . -B build-lv2-xcc -G Ninja \
  -DXSPE_PLATFORM=lv2 -DXSPE_KIT_CC=xcc -DXSPE_GPU=sw \
  -DXSPE_MACHINE=gc -DXSPE_MODE=hle
cmake --build build-lv2-xcc --target kit
```

| Cache variable | Default | Meaning |
|---|---|---|
| `XSPE_PLATFORM` | `unix` | Set to `lv2` for PS3 GameOS (`cmake/lv2plat.cmake`, `tools/ctil/resolute/lv2/`); use `unix` on OtherOS Linux `ppc64be` |
| `XSPE_HOST` | auto (`ppc` on `lv2`) | Derived automatically from `src/isa/ppc/cpuhost.cmake` |
| `XSPE_KIT_CC` | `cc` (`xcc` in Phase 2+) | Freestanding Clang + `ld.lld` in Phase 1; self-contained `xcc` + `cbcaot_ppc64` in Phase 2+ |
| `XSPE_GPU` | `sw` (`rsx` in Phase 3) | Phase 1 software rasterizer into RSX framebuffer; Phase 3 adds raw `rsx` |

## Back ends

### Window and display

Double-buffered 720p/480p scanout surfaces in the RSX's GDDR3 memory, flipped on the vertical blank
(`tools/ctil/resolute/window/winlv2.c`). The video output's mode and the XMB's requests go through the firmware's
`cellSysutil`, for which LV2 has no public call. The RSX is opened by LV2's `sys_rsx_*` syscalls and given its own
commands, with no library between (`XSPE_WINDOW_HOST=lv2_rsx`, `lv2rsx.c`): it scales the machine's picture from main
memory into the display buffer and flips. On a console (system software 4.92) the picture comes back after the XMB's
menu was open over it.

A module's function is declared where it is called (`LV2_PRX`, `tools/ctil/resolute/lv2/lv2prx.h`), and the build
writes its import and its stub from the PS3's own description (`tools/lv2/lv2imp.lisp`).

### Audio

`XSPE_AUDIO_HOST=lv2_audio` (`tools/ctil/resolute/lv2/audlv2.c`): a stereo port of the firmware's `cellAudio`, 48 kHz.
The port is a circle of 16 blocks of 256 frames of floats in the program's memory; a period of `src/lib/audout.lisp`'s
ring is a block, stored in place. The mixer runs 8 blocks (43 ms) ahead at most, and the port paces the machine. A port
that does not move for 200 ms is said and no longer waited for.

### Input

`XSPE_INPUT_HOST=lv2_pad` (`tools/ctil/resolute/lv2/padlv2.c`): the firmware's `cellPad`, asked at each
`host-hid-sample` and read into the abstract state ([hid.md](hid.md)). LV2's own calls under it (`sys_hid_manager_*`)
are not documented.

### Files and threads

`XSPE_FILE_HOST=lv2_fs` reads images and saves from `/dev_hdd0/` and `/dev_usb000/` via direct `sys_fs_*` syscalls.
Threading uses `sys_ppu_thread_*` and LV2 mutex/cond syscalls (single-threaded deterministic scheduler first in
Phase 1).

### The program's folder

The XMB starts a program with no options, and a console shows nobody its TTY. So the core
([lv2.c](../tools/ctil/resolute/lv2/lv2.c)) keeps what a user gives and reads in the program's folder
(`/dev_hdd0/game/<id>/USRDIR` for an installed one):

| File | What it is |
|---|---|
| `xspe.txt` | the options, one a line, an option's value after the first blank (`--scale 2`), or a file's name alone; `#` starts a comment. Options that LV2 itself gives come after them |
| `xspe.log` | all the run said, each line with the seconds since the start before it (`[   75.312] `). A failed call is one line with its name, its number and LV2's answer. The last line of every run that ended by itself is `exit status N`, or `starts PATH` where another program came in its place; without either, LV2 ended the program. The first 256 lines are written to the disk one by one. If the folder takes no file, the log is in `/dev_hdd0/tmp` |
| `NAME.txt`, `NAME.log` | the same of another program of the folder, `NAME` or `NAME.self`: a menu, `bar.self`, and the kits that it starts (`host-exec-run`). The system starts `EBOOT.BIN` alone, which starts the menu (`tools/lv2/launch.c`). A kit's end starts the menu again. L3 and R3, held for a second, end it; the XMB's "Quit Game" ends it too, and goes to the XMB. Before the change the sound, the pads and the window are closed, a line of the log before each step, and a program that is still there after 5 seconds ends. All but `EBOOT.BIN` are plain signed programs: a console of 4.92 starts those from a running program, and one signed for the store (NPDRM) not |
| `xspe.old.log` | the log of the run before |
| `fs/` | the guest's files (saves), unless `--fs-root` names another folder. A save is written as `<name>.part` and then takes the old one's place |

### What the core asks of LV2

A GBA kit (`XSPE_GPU=sw`, interpreted, no window, audio or input host) asks its host for 62 functions. The core
answers those that are not the screen's with these syscalls. The last column says what is known of each on a console:
**C**, Amberlith's source makes it in a run that a console with HEN 4.92 finished; **P**, a program of `tests/lv2`
(`first.c`, `probe.c`, `fault.c`, `trap.c`) made it there on 2026-12-22 and LV2 answered as the core expects; **?**, nothing. All have run in
the PS3's kit, in hle and mle, 327 and 58 on host threads only.

| For | Syscalls | Console |
|---|---|---|
| guest memory: one area of 256 MiB of addresses for a GBA, memory behind the parts the build names | 330 `sys_mmapper_allocate_address`, 332 `sys_mmapper_allocate_shared_memory` | C |
| | 334 `sys_mmapper_map_shared_memory` (337, which PSL1GHT uses, takes no address) | P |
| | 335, 329, 331 (all given back before a second try with 64 KiB pages), 352 `sys_memory_get_user_memory_size` | P |
| memory of the resolute's own | 348 `sys_memory_allocate` | P |
| an access where guest memory has no part: its last words | 128 `sys_event_queue_create`, 130 `sys_event_queue_receive` | C |
| | 327 `sys_mmapper_enable_page_fault_notification`, 58 `sys_ppu_thread_get_page_fault_context` (below). If LV2 refuses 327, the run goes on without the watch. In the PS3's kit an access stops with `--deterministic` too, so a program that touches memory the console has not given fails there as on the console | P |
| the clock | `mftb`, 147 `sys_time_get_timebase_frequency`, 145 `sys_time_get_current_time`, 141 `sys_timer_usleep` | C |
| the TTY | 403 `sys_tty_write` | C |
| files | 801 open, 802 read, 803 write, 804 close, 808 stat, 809 fstat, 811 mkdir, 814 unlink, 818 lseek, 834 chmod | C |
| | 812 rename, which is refused with `EEXIST` onto a file that is there; 820 fsync, about 10 ms for a small file | P |
| a folder's names | 805 opendir, 806 readdir, 807 closedir | P |
| threads | liblv2's `sys_ppu_thread_create` and `sys_ppu_thread_exit`, which lay out and free a thread's storage, and 44 `sys_ppu_thread_join` | C |
| locks | 100 to 102 and 104 (mutex), 105 to 108 (condition) | C |
| the end | liblv2's `sys_process_exit` | C |
| the end after a trap | 22 `_sys_process_exit` | P |

**What 327 takes.** A PS3 of 4.92 was asked 96 times (`tests/lv2/fault.c`; its words are `tests/lv2/fault.console`, and the
PS3's kit is held to them). Pages of 1 MiB or 64 KiB, memory mapped before or after, and three kinds of queue make no
difference:

| Access rights of the area (330's flags) | without 0x10000 | with 0x10000, "SPU threads may cause page faults" |
|---|---|---|
| 0xF, any | 327 answers `EINVAL` | taken |
| 0xC or 8, the PPU's alone | taken | 330 answers `EINVAL` |
| none said | 327 answers `EINVAL`, as for 0xF | 330 answers `EINVAL` |

A queue that is not there gives `ESRCH`, even for an area that would be refused; an address that is no area's start gives
`EINVAL`; an area that is watched already, `EBUSY`. A PPU thread's access where nothing is mapped then stops it: the event
has the key 0xFFFE000000000000, the address, the thread's id and the cause 2, 58 gives its registers with the pc at the
access itself, and after memory is mapped there 57 lets it go on, the access made. The core's area is 0xF with 0x10000, so
that SPU programs of a kit may read guest memory.

Refused by name: save states, a fresh directory for one run (`--deterministic` needs `--fs-root`). There is no
control mode and no network.

## Verification and bring-up gate

1. **Host regression gate (required to merge):** all existing PC tests (`tools/ci/affected-tests.py`,
   `ci_check_docs`, `ci_check_machines`, `ci_check_placement`) pass with zero regressions.
2. **Cross-compile gate:** `XSPE_PLATFORM=lv2` builds `kit.ps1` (and `kit.gba`) to a valid freestanding PPU
   ELF/`.self` with zero new warnings.
3. **Hardware gate:** test boot and framebuffer output on a HEN/CFW PS3 console (documenting partial results in
   the PR body per workspace bring-up policy; leave the console at the XMB when done).
4. **Phase 2 oracle gate:** emitted PPC64 blocks and `cbcaot_ppc64` outputs verified against `src/isa/ppc`
   interpreter and `qemu-ppc64` in `tests/rec/` and `tests/xcc/` before hardware runs.

## Non-overlapping ownership

Aligned with [docs/plan.md](plan.md) ([#3385](https://github.com/scarletnx/xspe/issues/3385)):

| Phase | Roadmap Track | Owner | Owned paths |
|---|---|---|---|
| Phase 0 (Plan & Docs) | `[Phase 3]` | Gena | `docs/ps3-host.md`, `docs/plan.md`, `docs/handoffs/plan-phases-0-2.md`, `README.md`, `docs/todo/host.md` |
| Phase 1 (LV2 Platform & BE Audit) | Track D (`D2`) | Aogo | `cmake/lv2plat.cmake`, `cmake/switch.cmake` / `src/files.cmake` (`lv2` rows & auto `XSPE_HOST=ppc`), `tools/ctil/resolute/lv2/`, big-endian fixes in `tools/ctil/resolute/common/ctilrt.h` |
| Phase 2 (Declarative PPC64 Host & `cbcaot_ppc64`) | Track B (`B2`) | Phee | `src/isa/ppc/cpuhost.cmake`, `src/rec/regmap.lisp` (`:ppc64`), `src/rec/emitppc.lisp`, `src/rec/genppc.lisp`, `tools/cbcaot/` (`cbcaot_ppc64`), `tools/xcc/` (`ppc64` target), `tests/rec/`, `tests/xcc/` |
| Phase 3 (Raw RSX & SPU Offload) | Track C (`C2`) | TBD (post-Phase 2) | `src/present/rsx*.lisp`, `src/core/par.lisp` SPU workers |
