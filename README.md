# xspe
<p align="center">
  <img src="./dist/mascot.svg" alt="The xspe mascot" width="200"><br>
  <b>The xspe mascot</b>
</p>

A meta-recompiler: a program that makes recompilers. Each ISA and machine is
described once, from its specification, as a behaviour description in Common
Lisp (`src/`). At build time **ctil**, the Clisp TranspILer (`tools/ctil/`),
lowers the descriptions to C99 and generates from them a recompiler for the
chosen guest/host pair, so every ISA can play guest or host.
[docs/why.md](docs/why.md) says why it is made this way, and
[docs/machines.md](docs/machines.md) lists the machines. The
[progress map](https://scarletnx.github.io/manual/xspe-progress/), made by the site's build from this
repository, shows how much of each ISA and machine is described.

<p align="center">
  <img src="https://scarletnx.github.io/manual/xspe-progress/detail.svg" alt="Progress map"><br>
</p>

## Contents

| Document | What it covers |
|---|---|
| [docs/why.md](docs/why.md) | Why xspe: the problem of one hand-written translator a console, what xspe does instead, what that gives today in measured numbers, and what is not done |
| [tools/gui/README.md](tools/gui/README.md) | The kit builder: a window (plain X11, in Motif's style) or a command line that builds `kit.<console>.<model>.<mode>` with the system's `cc` and no CMake. Its tabs: Welcome, Kit manager (choose the console and the mode, read the components, follow the commands in the log) and Compiler Explorer (guest assembly in, the kit's host code out). Also what still needs CMake |
| [docs/run.md](docs/run.md) | The emulator binary: building, the mode (`hle`, `mle`, `lle`), time and guest threads a run says first, the options of every machine and of each one, what the command line refuses, settings (`KIT_*`), keys, the pad, save states, dumps, profiling |
| [docs/machines.md](docs/machines.md) | Every machine of `src/sys`: the ones with code, the skeletons, the work they share |
| [docs/processors.md](docs/processors.md) | Every processor of every machine (CPUs, GPUs, DSPs, coprocessors): whether xspe describes it, the public source that does, its licence and whether a generator can read it |
| [docs/direction.md](docs/direction.md) | Where xspe is going: one universal recompiler by contextual semantic optimisations, over any compute or behaviour resource (CPUs, GPUs, host calls, threads, ABIs, accelerators), the principles, accuracy modes, costs at build time, searches that resume, and what that asks of contributors; what is done and what is direction |
| [docs/design.md](docs/design.md) | Goals, decisions, guests, hosts and machines, repository layout |
| [docs/isa.md](docs/isa.md) | Adding an ISA, as a guest or a host: layout, encodings, semantics, generating from a spec, isel tiles, cost models, the recompiler's interface, tests, a checklist (`src/isa/rv64` is the example) |
| [docs/lisp.md](docs/lisp.md) | Writing the description: the static subset, the core vocabulary, ISAs |
| [docs/norm.md](docs/norm.md) | The normalized vocabulary: the one set of core forms every ISA is described in |
| [docs/float.md](docs/float.md) | Floating point: the IEEE primitives every ISA's float semantics is written with |
| [docs/a64-from-sail.md](docs/a64-from-sail.md), [docs/a32-from-sail.md](docs/a32-from-sail.md) | The ISAs taken from Sail models: SM53, SM86 and A64 from ScarletNX's, AArch32's A32, T32 and T16 |
| [docs/ctil.md](docs/ctil.md) | The transpiler: reader, evaluator, lowering, resolutes |
| [docs/isel.md](docs/isel.md) | Guest to host translation: the generic matcher, the pairs PowerPC to x86-64 and SPU to SPIR-V |
| [docs/meta.md](docs/meta.md) | The meta-recompiler: how ctil generates a recompiler from the descriptions; rules synthesised and proved (SAT) at build time, an RVSDG per region at run time, the plan |
| [docs/rec.md](docs/rec.md) | The recompiler: x86-64 code from the isel plans, register map, trampolines, code cache |
| [docs/relaxations.md](docs/relaxations.md) | The recompiler's relaxations: assumptions handed to the solver as facts, what each buys, and how a guest breaking one is caught |
| [docs/cost.md](docs/cost.md) | Cost models of the host ISAs (from ucas), chosen at build time |
| [docs/multigpu.md](docs/multigpu.md) | More than one GPU in a build: the slots, their prices and the split of a dispatch |
| [docs/vnet.md](docs/vnet.md) | Virtual networks: the network back end of a build, a VNet of nodes (a firewall, false DNS, a tap) between the console and the host |
| [docs/hostisa.md](docs/hostisa.md) | Host APIs as command ISAs: commands, resources, blocking waits, build-time frame scheduling and back-end declarations |
| [docs/bus.md](docs/bus.md) | The bus: a machine's memory map under an ISA's loads, stores and fetches (`defbus`, `defbusmap`), each ISA's bus, the map's window inline in every access, the MMIO mechanism, measurements |
| [docs/todo.md](docs/todo.md) | Open work and open decisions, indexed by area, each with what to do and why |
| [docs/plan.md](docs/plan.md) | Live execution plan: Phase 3 zero-glue automation, universal compiler & multi-host roadmap, non-overlapping track ownership (`track-a..e`), checklists, and shared test/WIP rules |
| [docs/build-models.md](docs/build-models.md) | What a build knows of its host: native (probed), a baseline (x86-64-v2, vk-1.3-desktop ...) or dynamic (checked at run time), per family (`XSPE_BUILD_MODEL`, `XSPE_CPU_MODEL`, `XSPE_GPU_MODEL`, `XSPE_WINDOW_MODEL`) |
| [docs/android.md](docs/android.md) | Android as a host (`XSPE_PLATFORM=android`): API levels, ABIs, rooted kits and APKs, window/audio/input back ends and raw GPU present |
| [docs/ps3-host.md](docs/ps3-host.md) | PS3 (Cell PPU/RSX/SPU) as a host (`XSPE_PLATFORM=lv2`, auto `XSPE_HOST=ppc`): zero-SDK LV2 resolute, big-endian audit, declarative PPC64 JIT/`cbcaot_ppc64`, and raw RSX/SPU roadmap |
| [docs/window.md](docs/window.md) | The abstract window state: per-window state, events, wants, screen multiplexing and the window back ends (`XSPE_WINDOW_HOST`) |
| [docs/gfx.md](docs/gfx.md) | The abstract graphics state: one model of rasterization the RSX, the PS1 GPU, the GS and Vulkan write; combining, texels, formats and layouts, rasterization rules, exactness |
| [docs/draw-facts.md](docs/draw-facts.md) | What repeats from draw to draw, as ScarletNX counted it, and 25 ideas for a cheaper draw that were measured and gained nothing |
| [docs/xbox-gfx.md](docs/xbox-gfx.md) | The Xbox Series X\|S's D3D12 frames on the abstract graphics state: the design and its first slice (clears and present) |
| [docs/gpustate.md](docs/gpustate.md) | Declarative raw GPU state shadowing, context-roll elimination, hazard-safe draw-batch grouping, and fast-clear/compression metadata state machine (`src/core/gfx/gpustate.lisp`) |
| [docs/audio.md](docs/audio.md) | The abstract audio state: voices, buses, effects and streams machines write, the exact resampling to the host's rate, the host's ring written in place, the hosts (the reference, SDL 3's mixer, the Sound Blaster 16's design), copies and latency, the machines on it, cross-verification |
| [docs/hid.md](docs/hid.md) | The abstract input state: player slots (on a handheld every connected pad is player 1), buttons, axes, keys by HID usage, read in place; guest pads solved onto it at build time and proved; the input back ends (SDL 3, none) chosen at build time; the latency path and its measurement |
| [docs/media.md](docs/media.md) | The abstract media state: streams by handle, their output planes described as data, the copies counted; the media host (ffmpeg, none) chosen at build time and priced as a command ISA; the codecs' bitstreams described as data and parsers derived from them; FFmpeg benchmarked per stage as the derived decoders' baseline; raw video engines (i915 MFX, NVDEC, V4L2, VA-API) planned |
| [docs/shade.md](docs/shade.md) | Shader programs: the abstract programmable pipeline, the RSX's vertex and fragment programs, their translation to SPIR-V |
| [docs/texfmt.md](docs/texfmt.md) | Texture, vertex and surface formats: one vocabulary, derived host formats and conversions, layouts, the texture cache |
| [docs/transcode.md](docs/transcode.md) | Plan: texture codecs and transcoders derived by the solver from formats as data (BC1 first), not written by hand |
| [docs/tools.md](docs/tools.md) | Every tool of `tools/`: the transpilers, the generators and what each reads and writes, the cost and measurement tools, and the projects beside xspe (ucas, Amberlith, ScarletNX) |
| [docs/tests.md](docs/tests.md) | Tests: golden files, accepting output, the ECL oracle, generated files, the documentation's check |
| [docs/refs.md](docs/refs.md) | References: specifications, papers and projects the description relies on |
| `src/isa/*/README.md`, `src/sys/*/README.md`, `src/sys/ps3/*/README.md`, `src/os/horizon/*/README.md`, `src/present/README.md`, `src/core/sched/README.md`, `src/lib/README.md` | Each ISA, each machine, the PS3's firmware and loader, Horizon's areas, the presenter, the thread machinery the OS areas share, the formats and codecs |
| `tools/*/README.md` | The tools with a page of their own: `xcc`, `vkcost`, `dosload` ([docs/tools.md](docs/tools.md) lists every tool) |
| [src/sys/ps1/README.md](src/sys/ps1/README.md) | The PS1 machine (`-DXSPE_MACHINE=ps1`): its hardware, its HLE BIOS, its state |
| [src/sys/n64/README.md](src/sys/n64/README.md) | The N64 machine (`-DXSPE_MACHINE=n64`): its hardware around the VR4300, RSP and RDP, the HLE boot, the areas' contracts |
| [src/sys/ps4/README.md](src/sys/ps4/README.md) | The PS4 machine (`-DXSPE_MACHINE=ps4`): x86-64 as a guest, its address space, the game |
| [src/os/orbis/README.md](src/os/orbis/README.md) | The Orbis OS family's shared area (PS4, PS5): SELF/ELF and PRX loading, NIDs, the kernel HLE |
| [src/sys/ps5/README.md](src/sys/ps5/README.md) | The PS5 machine (`-DXSPE_MACHINE=ps5`), a stub: its hardware, its system software and how it relates to the PS4's, what is stubbed, the plan |
| [AGENTS.md](AGENTS.md) (`CLAUDE.md` symlink), [.claude/](.claude/) | Agent policy: the rules sessions get wrong, the skills (building, testing, ctil, ISAs, the Sail, isel pairs, HLE, the PS3's LV2, PPU and RSX, ...), the experts and reviewers, and the hooks (the command guard, the ASD-STE100 checker) |

Licence: GPL-3.0-or-later ([COPYING](COPYING)).
