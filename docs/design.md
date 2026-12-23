# Design

## Index

* [Decisions](#decisions)
* [Guests, hosts and machines](#guests-hosts-and-machines)
* [Build switches](#build-switches)
* [Guest addresses on a 32-bit host](#guest-addresses-on-a-32-bit-host)
  * [The PS3 on a 32-bit host](#the-ps3-on-a-32-bit-host)
  * [The PS3 on 32-bit Windows](#the-ps3-on-32-bit-windows)
* [Layout](#layout)

xspe is a kit for emulators ([why.md](why.md) says what it is for,
[direction.md](direction.md) where it is going, and
[machines.md](machines.md) lists its machines). An emulator is not written
in C. It is written as a **machine behaviour
description** in Common Lisp: for the PS3, the Cell PPU and SPUs, the MFC,
the RSX, LV2, the HLE firmware libraries and their hooks, the instruction
match logic, and all observable behaviour. **ctil**, a transpiler written in
C99 that runs only at build time, lowers that description statically to
efficient C99. The emulator binary contains no Lisp runtime.

```
src/**/*.lisp --ctil (C99, build time)--> build/gen/*.c --cc--> emulator
                      |                       ^
                      +-- resolutes ----------+   tools/ctil/resolute/<name>
```

For a CPU guest, that static analysis goes further than lowering: from the
guest's and the host's descriptions, ctil and `src/isel` **generate a
recompiler** from the guest ISA to the host ISA, with translation rules
synthesised and proved at build time and an RVSDG per guest region at run
time. The build never looks at a game; the generated recompiler analyses
executables when they load. See [meta.md](meta.md).

## Decisions

| Topic | Decision |
|---|---|
| Dialect | A strict subset of ANSI Common Lisp. Every file also loads in a real CL (ECL), the reference implementation, which the tests consult only on request (`XSPE_ECL_ORACLE`, [tests.md](tests.md)). |
| Compile time | ctil has its own evaluator. Macros, `eval-when` and helper functions run at transpile time with full Lisp. |
| Run time | Static Lisp only: fixed-width integers, floats, structs, typed arrays. No conses, no GC, no tagged values. |
| Emission | C99. |
| AOT | One generic emulator. At first launch its recompiler translates guest code into an on-disk cache of host code. |
| Host helpers | x86-64 and SPIR-V are modelled extensively in Lisp, with encodings and semantics in the same vocabulary as the guest ISAs. ctil uses them to find the most efficient guest-to-host translation by itself, without hand-written selectors, and proves each translation by SAT. See [isel.md](isel.md) and [meta.md](meta.md). On the PS3, PPU (PowerPC) code goes to x86-64; SPU code goes to SPIR-V. |
| x86-64 source | Scraped from the Intel SDM (Vol. 2) and transliterated to Lisp at build time. The generated Lisp is committed. |
| Costs | One cost model per host ISA, chosen at build time (`XSPE_COST_CPU`, `XSPE_COST_GPU`; `auto`: the building CPU's and GPU's, else the generic models, the median of what ucas measured), generated from ucas and committed. See [cost.md](cost.md). |
| GPU | RSX through Vulkan. SPU programs also become SPIR-V compute work. |
| Audio | One abstract audio state (`src/core/audio/audio.lisp`, [audio.md](audio.md)), as the graphics state is one: voices, buses, effects and streams that machines write, and the output stage, each rule exact (integer arithmetic, its rounding named) so two hosts give the same frames. The host chooses the output's rate, ring and period (`--audio-rate`); the mixer writes the host's ring in place (`src/lib/audout.lisp`), with no copy of ours to a file or to SDL 3. Hosts: the reference on the CPU, SDL 3's streams (`--audio-mix os`); a Sound Blaster 16 fits the interface (designed). A sound chip the machine reads back (the PS SPU) renders in step with the machine, on the reference. |
| Firmware | Entirely HLE. No PUP is needed. |
| Platform | The Lisp calls only abstract host interfaces (`defhost`). A resolute (a C99 directory in `tools/ctil/resolute/`) implements them. [ctil.md](ctil.md), "Resolutes", lists them: `unix` (FreeBSD and Linux), `win32`, `dos`, `vulkan`, `metal`, `dx12`, `sdl3` and the others. Every C name the generated code shares with them starts with a configurable prefix (`ctil --prefix`, `XSPE_PREFIX`, default `kit`). |
| Build-specific | A build is made for the system that builds it: Vulkan limits from that GPU (`XSPE_VK_LIMITS=device`, or the spec's minimums with `spec`), `-march=native -mtune=native` for every C target (`XSPE_NATIVE_CFLAGS`), cost models chosen at build time. Each is a constant of the generated code, so builds made elsewhere (CI) are of limited use. See below. |
| Dependencies | Pinned in `cpmfile.json`, fetched through `cmake/cpmutil` only when generators run (`-DXSPE_REGEN=ON`). The one run-time dependency is the kit's media layer: FFmpeg's decoders for the large codecs (MP3, ATRAC3, ATRAC3plus, JPEG, and the PS Vita's ATRAC9, AAC and H.264; LGPL-2.1+), built from the pinned source at configure time behind the `defhost`s of `src/lib/media.lisp` (`-DXSPE_MEDIA_HOST=none` leaves them out; docs/media.md). The fonts an HLE serves in place of a console's own, the 3DS's shared font stand-in (`cmake/ctr.cmake`), the PS1 BIOS's Kanji font (`cmake/ps1.cmake`), the PS3's (`cmake/ps3.cmake`) and the Switch's shared fonts (`cmake/plfont.cmake`), are fetched at configure time into the package cache too, never committed (`xspe_cpm_file`, `cmake/cpmfile.cmake`); a build that cannot have one configures with a warning, and the machine refuses that font by name (or gives it size 0 in `pl:u`). The Opus decoder's conformance inputs, [RFC6716]'s text and [OPUSVEC]'s vectors, come the same way with `-DXSPE_OPUS_VECTORS=ON` (`cmake/opus.cmake`), only for its tests. A format a few hundred lines of Lisp decode, such as PNG over `src/lib/inflate.lisp`, stays in Lisp. The kit builder (`tools/gui`) has one GUI, the cross-bar GUI (`make xmb`), which needs SDL 3 and FreeType, and fontconfig when it is there; `xmb` also has the tools without a window (`cli.c`), which it runs before it opens a window; `make xmbtools` builds it with no screen, with the system's cc alone, for `make check`. Its MS-DOS build (`make dos`, `xmb.exe`) is xmb with its own back end (`dosfe.c`) and a flat look; it needs DJGPP and draws on the VGA itself, because SDL 3 does not run on DOS. The window in Motif's style on X11 and Windows, the dumb GUI and the old MS-DOS GUI (`gui.exe`) were removed when xmb replaced them. Neither the kit nor the CMake build needs any of these. The archives of the cross-bar GUI for each platform (`tools/dist/dist.sh`, run by `.github/workflows/dist.yml`) build SDL 3 and FreeType from the sources that `cpmfile.json` pins (`sdl3`, `freetype`), with no fontconfig; for Android also the NDK, the build tools and the platform that it pins (`android-ndk`, `android-build-tools`, `android-platform`). `tools/dist/fetch.cmake` checks each by its SHA-512, and the workflow pins each action by its commit. |
| WebAssembly grammar | With XSPE_REGEN, CPM fetches the pinned wasm-spec and wasm-threads archives for tools/isagen/wasm.lisp. Other builds read the committed productions in src/isa/wasm/gen. |
| Dalvik bytecode | With `XSPE_REGEN=ON`, CPM fetches the pinned smali archive. `tools/isagen/dex.lisp` reads dexlib2 [DEXLIB2] and writes `src/isa/dex/gen/opcodes.lisp`. Other builds use the committed table. |
| BPF | With `XSPE_REGEN=ON`, CPM fetches the pinned libpcap source [PCAP105] for the classic opcode constants and combinations. The extended table uses [BINUTILS]. Only regeneration reads these sources. |
| Tables of another project | A table made from another project's sources is committed, under its area's `gen/`, as the ISAs' `gen/` files are: the Switch's SVCs (`src/os/horizon/gen/svc.lisp`, `tools/isagen/svcgen.lisp` from ScarletNX's `hos.svc`), its GPU's class tables (`src/dev/gpu/nvgpu/gen/methods.lisp`, `tools/isagen/mx.lisp` from NVIDIA's open-gpu-doc class headers, MIT, fetched as the pinned cpmfile package `open-gpu-doc` with `-DXSPE_REGEN=ON`; the target `maxwell_gen` and the test `maxwell_regen`), the Vita's NID table (`src/sys/vita/gen/nid.lisp`, `tools/isagen/vnidgen.lisp` from its Vita driver's `.hook` specs), the Orbis libraries' functions by NID (`src/os/orbis/gen/nids.lisp`, `tools/isagen/onidgen.lisp` from AnyPS5's and KytyPS5's library tables, no build loads it; `XSPE_ANYPS5_DIR` and `XSPE_KYTY_DIR`, the target `orbis_nid_gen` and the test `orbis_nid_regen`, `cmake/orbis.cmake`), the PS3's functions by module and LV2's system calls (`src/sys/ps3/gen/funcs.lisp`, `tools/isagen/p3fngen.lisp` from RPCS3's module tables, no build loads it; `XSPE_RPCS3_DIR`, `ps3_funcs_gen`, `ps3_funcs_regen`, `cmake/ps3.cmake`), and the Opus decoder's tables (`src/lib/opus/gen/silktab.lisp`, `tools/isagen/opusgen.lisp` from the Appendix A source of [RFC6716], which `-DXSPE_OPUS_VECTORS=ON` extracts: the target `opus_gen` and the tests `opus_silk_regen` and `opus_celt_regen`). A build reads the committed files and needs no checkout of the other project; they are made again only on request, with `-DXSPE_REGEN=ON` and the checkout (`XSPE_SCARLETNX_DIR`): the targets `horizon_svc_gen`, `vita_nid_gen` rewrite them and the tests `horizon_svc_regen`, `vita_nid_regen` check them (`cmake/horizon.cmake`, `cmake/vita.cmake`); docs/refs.md names the commit they were last made from. The Switch's and the 3DS's IPC interfaces and the Switch's nn hooks are not such tables: they are declared in Lisp, first taken from ScarletNX's `.swipc` and `.hook` files ("Declarations are data for outside tools"). What depends on the build machine (the Vulkan limits, the host CPU, the isel plans searched for it) is not such a table: it stays in `<build>/gen/` (the maintainer's choice, 2026-12-04, replacing generation at build time). |
| Declarations are data for outside tools | A declaration that other tools read (the IPC interfaces and commands: `defipc-interface`, `defipc-alias`, `defipc-type`, `defipc-command`, src/os/horizon/ipc/README.md; the 3DS's `defctr-interface`, `defctr-command`, `defctr-raw-command`, src/sys/ctr/README.md; the nn hooks' `defhook`, src/os/horizon/nn/README.md; the Orbis and Vita HLE's `defhle`, `defhle-todo`, `defvhle`, `defvhle-nid`, `defvhle-todo`, src/core/hook.lisp) is a top-level form whose identifying data are literal atoms after its name, then a keyword plist, then the body: no name or prototype computed by a macro, a loop or a reader conditional, a family of similar commands written out one form each. A tool reads them with an s-expression reader and no Lisp (`tools/ipclist`); the test `horizon_ipclist` keeps the two views the same. |
| Relaxations | The recompiler assumes what a platform's rules make impossible (code read and execute only, read-only data immutable, leaf frames private, vtables intrusive, exceptions cold), each a fact for the solver and never a rule for one instruction sequence; every one is listed, with where it holds and what breaks it, in [relaxations.md](relaxations.md). |
| Licence | GPL-3.0-or-later. RPCS3 (GPL-2.0-only) is a behaviour and facts reference only. No code is translated from it. |
| Hooking is shared | The HLE platforms declare a hooked function in one grammar, core's (`src/core/hook.lisp`): after the literal data that name it, the prototype as a keyword plist (`:ret`, `:args` with formal types: `:bool`, `:u8`..`:i64`, `:usize`, `:isize`, `:addr`, `:f32`, `:f64`, and `:void`; `:variadic`, `:layouts` of structs, `:family`, `:effects`, `:via`), then the body. The tables of the declarations are core's (`*hook-decls*` and the others); each platform names its ABI, and core lays out each argument's place in it (`hook-layout`: `:aapcs64` for the Switch and the Ounce, `:sysv64` for the PS4 and the PS5, `:aapcs32` for the Vita); the platform reads a place from its CPU's state. A hook is installed `:import` (the guest's import: an NID thunk, a stub a lookup gives; the guest's code untouched) or `:patch` (a trap at the function's entry), as its platform supports (the Switch both, the default `:any`; the Orbis libraries and the Vita `:import`); `:none` declares and installs nothing; an unsupported way is refused at transpile time. A hook's effect is pessimistic unless it says otherwise (`:effects :any`: any guest memory and state). The Switch's nn hooks (`defhook`), the Orbis libraries' (`defhle`) and the Vita's (`defvhle`) use it; the Orbis and Vita prototypes were written into their forms by a script from AnyPS5's and KytyPS5's C++ signatures and from the Vita NID table (docs/refs.md, [ANYPS5-SIGS], [KYTYPS5], [SCARLETNX]). `tools/ipclist --hle` collects them; the tests `orbis_hookdecl` and `vita_hookdecl` read every declaration file with ctil, no kit, and compare. |
| HLE, MLE and LLE | A machine's high-level emulation is a layer that can be detached. The three modes have different aims (the maintainer's definitions). **lle** is full system emulation: the hardware modelled from `src/dev` and the machine's bus, running the system's own firmware and boot chain, and, where the system needs it, cycle accurate (the Switch runs Hekate, Atmosphère's fusee and, with its CCPLEX, Exosphère and Horizon's kernel on its T210; a boot ROM the machine does not describe is not run: its payload starts as the ROM leaves one, the `boot-direct` switch). **mle** is intermediate emulation, a traditional emulator, and it must support homebrew: the CPU runs the program, the system's kernel and services are answered by xspe (`XSPE_MACHINE_SERVICE_AREAS`; the Switch's Horizon kernel and SwIPC services), no hardware modelled. **hle** is hooking, as UltraHLE did, whose only aim is commercial games: known functions of a game (those of its SDK) replaced by xspe's own (`XSPE_MACHINE_HLE_AREAS`) on mle's services, and the transpiler may skip guarantees that skew timing or cost speed while what the guest sees stays correct (e.g. float flags no game reads: the PPU's FPSCR flags and the SPU's, single and double precision; cycle-accurate compounds on a constrained host; a flag an instruction exists to give stays, as A64's FPSR.QC of a saturation and FRINTX's Inexact); what only homebrew needs is not an hle goal. Only the Switch is split so yet; the other machines' `XSPE_MACHINE_HLE_AREAS` still hold their systems' services (BIOS, kernels, libraries), mle's by these definitions, and move later. Devices are named by their hardware codenames and derive from a generic family in `src/dev` (`dev` the baseline register file; `gpio`, `fb`, `sdhci`, the `i2c` bus and its chips, the `spi` bus and its chips, `serial` a byte stream both ways with modem lines, `bt` an H4 Bluetooth controller), since devices vary widely: Tegra's blocks are `src/dev/soc/tegra`. The PS1 and PS2 are hle only for now; the PS3 has hle, mle (mle runs the firmware's own libraries from a dump's `/dev_flash`, LV2's kernel answered by xspe and the libraries that need the host kept xspe's: `src/sys/ps3/lv2/README.md`) and lle (LV1 itself on the PPU's hypervisor state, boot-direct at LV1's reset vector; the Cell's units, the Southbridge and the RSX not described yet: `src/sys/ps3/hw/README.md`); the Switch has all three modes; the PS4 and the Vita have hle and lle (in lle the Vita loads its game and runs it with every system import unresolved); no machine may make its loader, CPU, memory map or GPU depend on its HLE layer. See "Build switches". |
| Guest addresses on a 32-bit host | The user's decision, for the i386 host: a 64-bit guest with no translation of its own maps to the flat 4 GiB as **{4:28}**, `host = (guest >> 60) << 28 \| (guest & #x0FFFFFFF)`: 16 regions of 256 MiB; bits 59:28 are dropped and alias, checked only in a build with the switch `mem-alias-check` (a Debug build), at no cost in a release build. A machine may give its own map instead (core's `defmem-host-map`). The map is a build-time choice (`XSPE_HOST_MAP`: `flat`, `r4o28`, `xor:<hex>`), and it is semantics (core's `host-ea`, in every `mem`, `set-mem` and `cas-mem`), so tiles emit it and proofs cover it. The user's further hint: prefer an XOR transform (`guest XOR k`, one instruction, its own inverse, no table) where a machine's regions allow it, and let the cost model choose when more than one map is correct. A `flat` build (every host but i386, the default) expands exactly as before. See "Guest addresses on a 32-bit host" below. |
| Game content | Never in the tree. No code, data or assets of a game or a console's firmware are committed: executables, shader or microcode programs, textures, audio, disc sectors, BIOS images, nor listings or dumps of them, in sources, tests or golden files. A test that needs a game reads it from a user-supplied path at test time and is skipped when it is absent; what may be committed is what we computed about it: frame or state hashes, counts, pad scripts. See [tests.md](tests.md), "Game content". |

## Guests, hosts and machines

The PS3 is one guest system among many ([machines.md](machines.md)). The
kit is organised by what things are, not by the PS3:

* **ISAs, not guests or hosts.** Every instruction set has one description,
  derived from its specification, in `src/isa/<isa>`: the PowerPC (`ppc`),
  the SPU, the RSX (a GPU's command set is an ISA too), x86-64, SPIR-V and
  Vulkan. Guest and host are **roles a build gives an ISA**, not properties
  of it: the same description is decoded, interpreted or recompiled as a
  guest, and gives isel tiles, an emitter and costs as a host. x86 may well
  become a guest (on an ARM host). That is why x86, SPIR-V and Vulkan are
  modelled rigorously from their specifications even where a build uses
  only part of them. How to add one, in either role, is
  [isa.md](isa.md); `src/isa/rv64` is its worked example.
* **CPU models.** What an ISA's specification leaves to the implementation
  is a CPU model chosen at build time, as a cost model is: the PowerPC's
  `XSPE_PPC_MODEL` (`cell` for the PS3; `src/isa/ppc/model/cell.lisp`),
  the host's `XSPE_COST_CPU`. A family with several models in one build
  makes each model its own ISA on one state (the 680x0's `XSPE_M68K_MODELS`:
  the 68000 to the 68060, the CPU32, the SCC68070). The families on the
  shared facility (`cmake/models.cmake`, `src/core/model.lisp`) list a
  build's models in `XSPE_<FAMILY>_MODELS`, each name checked against the
  family's `model/` and its description expanded once per model, with an
  executor and a step for each: MIPS's (`r3000a r5900` for the PS2, `vr4300
  rsp` for the N64), the PDP-11's, the Alpha's, SuperH's, the JVM's
  editions, the 6502 family's (`rp2a03` for the NES), the 680x0's,
  AArch32's (`a9` for the PS Vita, `arm7tdmi` for the GBA;
  `src/isa/arm/a32/model/`). The list's order is the load order and
  decides the names: where the model files name one ISA (AArch32's `a32`,
  `t32`, `t16`), the first model listed keeps those names and each later one
  takes `<isa>-<model>`, so a machine of two lists first the model the other
  areas name (the recompiler, the tests). AArch32's `XSPE_A32_MODEL`, its one
  model's key before the list, is still read: as the list's first.
* **Machines.** `src/sys/<machine>` is a machine: the guest ISAs it needs,
  its firmware (HLE) and its loader. `src/lib` has the formats any machine
  may use (ELF, ISO 9660, inflate, guest structs) and `src/core/crypto` the shared cryptographic algorithms (AES, SHA-1, SHA-256, HMAC-SHA1, AES-CMAC); `src/dev` the devices
  machines share, each described once and instantiated by each machine
  (`src/dev/timer/rcnt`, the root counters of the PS1 and of the PS2's IOP; `src/dev/usb/ohci`, a USB host
  controller, the PS2's IOP's; `src/dev/usb/ehci`, a USB 2.0 one; `src/dev/usb/xhci`, an xHCI one; `src/dev/storage/ata`, an ATA channel with its disk, ATAPI drive and bus master DMA; `src/dev/bus/pci`, a PCI function's interrupts (MSI, MSI-X, INTx) and the messages they send; `src/dev/bus/virtio`, virtio devices of every revision (0.9.5 to 1.3), their split and packed virtqueues and their PCI, MMIO and CCW transports; `src/dev/storage/nvme`, an NVM Express controller with its namespace; `src/dev/storage/blk`, the block medium over a host image that the SD card, the ATA devices and the NVMe namespace read; `src/dev/audio/psg`, the sound channels of the Game Boy and the GBA). The PS3 is the first; the
  PS1 (`-DXSPE_MACHINE=ps1`, src/sys/ps1/README.md) the second: its
  `machine.cmake` routes the R3000A's memory accesses through its memory
  map (the `mips-bus` switch) and runs its guests interpreted (`interp`),
  see "Build switches" below.
* **Pairs.** A guest/host pair has no file of its own: it is a line of
  `cmake/pairplans.cmake` (`XSPE_AUTO_PAIR_<guest><host>`), over the guest's
  part (`src/isel/guest-<guest>.lisp`, `src/rec/<guest>.lisp`) and the host's.
  `tools/ci/check-pairings.py` refuses a pair's file. The matcher and the
  recompiler's core name no ISA.
* **A build** selects the machine (`XSPE_MACHINE`, default `ps3`), the CPU
  host (`XSPE_HOST`, default `x86`) and the GPU host (`XSPE_GPU`, default
  `vk`; `voodoo` a 3dfx Voodoo, its operations planned with the CPU host:
  src/isa/voodoo/README.md); `src/files.cmake` assembles the file list
  from them.
* **Zero cost.** No abstraction may cost speed. ctil joins the guest and
  host descriptions into one program, and every abstraction is resolved at
  build time, by specialisation, constant folding and macro expansion:
  there is no run-time dispatch on the guest, the machine or the CPU model,
  and no generic indirection left in the emitted C.
* **The building system.** What the building machine fixes is fixed by the
  build: the Vulkan limits, features and extensions of its GPU (or the
  spec's minimums, `-DXSPE_VK_LIMITS=spec`; `vk-limit`, `vk-feature`,
  `vk-extension` in `src/isa/vk/limits.lisp`, and `<build>/gen/vklimits.h`
  for C), its CPU's instruction set (`-march=native -mtune=native`,
  `XSPE_NATIVE_CFLAGS`, for ctil, the resolutes and every C compiled from
  generated code; `XSPE_CC` is the compiler as scripts get it), and the cost
  models (`XSPE_COST_CPU`, `XSPE_COST_GPU`). None of them is queried at run
  time. A build therefore runs best, or only, on the system that made it;
  CI builds are of limited use.
* **Neutral names.** Packages are `CORE`, `LIB`, `ISA.PPC`, `ISA.SPU`, ...,
  `SYS.PS3.LV2`, `SYS.PS3.LOADER`, `PRESENT`, `ISEL`, `REC`; ctil and its
  resolutes are machine-neutral, with a configurable C prefix.

## Build switches

What a build turns on or off is decided at build time, by one mechanism
(`cmake/switch.cmake`), and is a constant of the generated code: there is no
run-time dispatch on it.

* **A switch** is declared once, in `cmake/switch.cmake`, with
  `xspe_switch(<name> VAR <variable> DOC <text> [DEFAULT ..] [HLE ..] [MLE ..] [LLE ..])`.
  Its value is, first match wins: the user's `-D<variable>=ON|OFF`; the
  machine's `set(<variable> ON|OFF)` in its `machine.cmake`; the mode's preset;
  its default (off).
* **The mode** is `XSPE_MODE`, `hle`, `mle` or `lle` (the Decisions table): a preset
  of switch defaults. A machine lists the modes it supports in
  `XSPE_MACHINE_MODES`, its default first (`hle` when it lists none); asking
  for another fails at configure time. A machine names its main CPU's model
  in `XSPE_MACHINE_CPU` (the PS3's `cell`, the PS2's `r5900`): the build
  model's `:cpu`, which a window's title says between the machine and the
  mode (`ps3-cell-hle`; docs/run.md). The areas in `XSPE_MACHINE_HLE_AREAS`
  (the PS1's `sys/ps1/bios`, the PS3's `sys/ps3/lv2`) are in the build only
  with the `hle` switch on; those in `XSPE_MACHINE_DEVICE_AREAS` only with the
  `devices` switch on (the shared `dev/*` areas right after the machine's
  base, its own with its areas).
* **For CMake**, each switch's variable is `ON` or `OFF` after the machine's
  `machine.cmake`; areas test it (`src/isa/mips/files.cmake` loads `bus.lisp`
  under `XSPE_MIPS_BUS`).
* **For the Lisp**, the build is a model (docs/norm.md, topic 9): configure
  writes `<build>/gen/build.lisp`, loaded right after core,

  ```lisp
  (defmodel build :family build :role :build :machine :ps1 :mode :hle
    :features (:hle :interp :mips-bus))
  ```

  whose features are the switches that are on, read at transpile time with
  `(build-case (:hle ...) (t ...))`, `(build-has :interp)` and
  `(build-value :mode default)` (`src/core/model.lisp`), with no ISA in scope.
  A test that loads core and one area has no build model: every switch is
  off. The `<isa>-bus` switches put the machine's memory map under the ISA
  ([bus.md](bus.md)).

A machine's start state, the registers its system starts a thread with
where they differ from the ISA's reset, is one Lisp file of the machine
(`XSPE_MACHINE_START` in its `machine.cmake`): the PS3's
`src/sys/ps3/start.lisp`, `((:ppu :vscr #x10000))` (LV2 starts a PPU thread
with VSCR[NJ] set). LV2's files load it first and its thread setup writes it;
the plans a kit searches ahead load it too (`cmake/pairplans.cmake`), and
instruction selection plans a mode field of that register at it
(`src/isel/seeds.lisp`), each plan guarded by the value, so a thread that
changes it runs those instructions in the interpreter.

| Switch | Variable | Set by | What it does |
|---|---|---|---|
| `hle` | `XSPE_HLE` | the mode (hle on, mle and lle off) | the machine's hooks of a game's functions (`XSPE_MACHINE_HLE_AREAS`) are in the build, and guarantees that only cost may be relaxed |
| `services` | `XSPE_SERVICES` | the mode (hle and mle on, lle off) | the system's kernel and services answered by xspe (`XSPE_MACHINE_SERVICE_AREAS`, the Switch's `os/horizon/kernel`) are in the build |
| `devices` | `XSPE_DEVICES` | the mode (lle on, hle and mle off) | the machine's hardware devices are modelled: its `XSPE_MACHINE_DEVICE_AREAS` (`src/dev/*` and the machine's bus, the Switch's `sys/nx/soc`) are in the build |
| `boot-direct` | `XSPE_BOOT_DIRECT` | the machine (the Switch's lle on) | with devices, the run starts where a boot ROM the machine does not describe leaves its payload (its place, the devices at reset): the Switch places a payload in IRAM as RCM does (`src/sys/nx/soc/boot.lisp`) |
| `interp` | `XSPE_MACHINE_INTERP` | the machine's recompiler: off where a guest of its `XSPE_MACHINE_REC` has a register map onto the CPU host (`src/rec/<guest><host>m.lisp` for the machine's CPU, `cmake/recpairs.cmake`: the PS3, the Vita, the 3DS, the N64, the PS1, the PSP, the PS2, the Switch and the Switch 2 on x86-64), on elsewhere, and where the machine says for a host why its recompiler is only for a build that asks (`XSPE_MACHINE_REC_ON_REQUEST_<host>` in its `machine.cmake`: onto PowerPC64 every machine with a pair but the N64, until its number is there); the user's `-DXSPE_MACHINE_INTERP=ON` leaves the recompiler out, and `OFF` for a machine with none is refused, with the reason | the guests run in their interpreters only: no isel pair or recompiler onto the CPU host is needed, and none is loaded. A run's first line says which runs the CPU (docs/run.md, "Mode, time and guest threads"); `--interp` interprets one run of a build with the recompiler |
| `cbc-native` | `XSPE_CBC_NATIVE` | the build (off; refused by `XSPE_MACHINE=cbc`) | the C bitcode's memory is the host's own, 64-bit addresses from 0 (the wide space at base 0): the native memory mode of an ahead-of-time image (`src/isa/cbc/state.lisp`, `xcc --native`) |
| `mips-bus` | `XSPE_MIPS_BUS` | the machine (PS1, PS2) | the MIPS models' loads, stores and fetches go through the machine's memory map (`src/isa/mips/bus.lisp`, core's `defbus`, `src/core/bus.lisp`) |
| `hexagon-bus` | `XSPE_HEXAGON_BUS` | the machine (the aDSP, the cDSP) | Hexagon's loads, stores and fetches go through the machine's memory map (`src/isa/hexagon/bus.lisp`; the map declared once with core's `defbusmap`, `src/core/bus.lisp`) |
| `a32-bus` | `XSPE_A32_BUS` | the machine (Nintendo DS) | AArch32's loads, stores and fetches go through the machine's memory map (`src/isa/arm/a32/bus.lisp`) |
| `a32-cycles` | `XSPE_A32_CYCLES` | the machine (Game Boy Advance) | AArch32's internal cycles and its branches' two more fetches are counted (`src/isa/arm/a32/cycles.lisp`) |
| `m68k-bus` | `XSPE_M68K_BUS` | the machine (Mega Drive) | the 680x0's reads, writes, fetches and interrupt acknowledges go through the machine's memory map (`src/isa/m68k/bus.lisp`) |
| `ppc-bus` | `XSPE_PPC_BUS` | the machine (GameCube) | the PowerPC's loads, stores and fetches go through the machine's memory map, its address translation included (`src/isa/ppc/bus.lisp`) |
| `i386-bus` | `XSPE_I386_BUS` | the machine (Xbox, Q35) | IA-32's loads, stores and fetches go through the machine's memory map (`src/isa/x86/ia32/bus.lisp`) |
| `threads-host` | `XSPE_THREADS_HOST` | the machine (PS3, Switch, N64; the PS3's lle on an x86-64 host alone, refused by name on the others) | the kit carries both schedulers of the thread machinery (`src/core/sched`): a run puts the guest threads on host threads in parallel, one machine lock for the HLE, or with `--deterministic` runs them in turn on one host thread, the deterministic scheduler; off, the kit has the deterministic scheduler alone. The old `XSPE_THREADS=host` or `sched` (a tree's cache, or given) is read as `ON` or `OFF`, with a note once (`cmake/threads.cmake`) |
| `a64-cas` | `XSPE_A64_CAS` | `threads-host` | A64's store-exclusives (STXR, STXP and their ordered forms) are host compare-and-swaps on the wide space (`src/isa/arm/a64/ldst.lisp`, core's `cas-mem`), and its LSE atomics (CAS, CASP, LDADD .. LDUMIN, SWP and their ordered forms) host atomics (`src/isa/arm/a64/lse.lisp`, core's `rmw-mem`), each in the stripe of its line (`line-locked`), so that guest threads on host threads keep their atomics. Without it, an LSE atomic is the plain read and write |
| `ppc-cas` | `XSPE_PPC_CAS` | `threads-host` | the PowerPC's `stwcx.` and `stdcx.` are host compare-and-swaps (`src/isa/ppc/ldst.lisp`) |
| `weak-locks` | `XSPE_WEAK_LOCKS` | the mode (hle on where `threads-host` is, mle and lle off); `ON` in mle or lle, or without `threads-host`, is refused | HLE contention weakening: the uncontended path of an HLE hook (the PS3's `sys_lwmutex_lock`) runs without the machine lock, as its function on the console does not enter the kernel; ctil proves each such path touches nothing the lock guards (`src/core/lock.lisp`, docs/ctil.md "Weak sections"). In mle and lle the guest's own code runs that path, and what reaches xspe is the kernel or the hardware, under the lock. `--deterministic` has no lock and runs the same code in turn |
| `mem-alias-check` | `XSPE_MEM_ALIAS_CHECK` | a Debug build (`CMAKE_BUILD_TYPE=Debug`) | a guest address whose bits 59:28 the {4:28} host map drops calls `host-mem-alias`, which stops the program (`src/core/mem.lisp`, `host-ea`); off, no check is emitted |
| `spu-cas` | `XSPE_SPU_CAS` | `threads-host` | the SPU's getllar, putllc and putlluc take the stripe of their 128-byte line (core's `line-locked`), as the A64's and the PowerPC's store-exclusives do under their switches; a plain store of another thread can still fall between a putllc's compare and its copy |
| `shm-alias` | `XSPE_SHM_ALIAS` | the mode (hle on except Windows and macOS arm64; mle, lle, Windows and macOS arm64 off); `ON` on Windows is refused | Horizon's MapSharedMemory makes the mapping a second view of the shared memory's pages, and UnmapSharedMemory takes it away (core's `host-wmem-alias`, `src/core/mem.lisp`); off, Map copies the bytes in and Unmap copies them back, as ScarletNX does (the maintainer's answer A2) |
| `gpu-thread` | `XSPE_GPU_THREAD` | the mode (hle on, mle and lle off) | the Switch's GPU channels run on a GPU thread of their own: unit 0 of the thread machinery, a host thread in the host mode (`src/os/horizon/service/nvdrv.lisp`); off, they run on the calling thread at a submission, a CPU syncpoint increment and the services tick (the maintainer's answer C1) |
| `nv-short-wait` | `XSPE_NV_SHORT_WAIT` | the mode (hle on, mle and lle off) | nvdrv's SYNCPT_WAIT, SYNCPT_WAITEX and EVENT_WAIT with a timeout, for a value not reached, are answered Timeout at once, counted; off, the IPC request parks in the kernel (its `request-park`) until the value or the timeout comes, and is answered then (the maintainer's answer C2) |
| `pt-sparse` | `XSPE_PT_SPARSE` | the mode (hle on, mle and lle off) | each page table of `src/core/pt.lisp` (the Switch GPU's GMMU, `src/dev/gpu/nvgpu/mmu.lisp`) takes the sparse form: an index by u32 of the small page on a fixed arena, the target and a run hint in one word, no permission checks and no faults but a recoverable format's; off, the fine form: the machine's own entry words, each level walked, each permission checked. `XSPE_PT_FORMS` (`gmmu=fine;i486=sparse`) gives one table the other form; a name no `defpt` declares stops the transpiler (the maintainer's answers to C3, Q1 to Q8) |
| `mme-alu-zero` | `XSPE_MME_ALU_ZERO` | the mode (hle on, mle and lle off) | an MME ALU operation that does not exist (4 to 7, 13 to 31) gives the result 0 with its result operation, as ScarletNX does (`src/isa/nvmme/mme-insn.lisp`); off, the word is no instruction: skipped and counted (the maintainer's answer D3) |

Configure prints the outcome (`-- Build switches: machine ps1, mode hle, on:
:hle :interp :mips-bus`), and `build.lisp`'s header says where each value
came from. A new switch is one `xspe_switch` line and a row here.

## Guest addresses on a 32-bit host

A 64-bit host reserves the guest's flat 4 GiB (or a wide space) in its own
address space. A 32-bit host (`XSPE_HOST=i386`) cannot: its whole address
space is 4 GiB, and its program, libraries and stack are in it. So the
flat memory's offset of a guest address is a build-time choice, the build
model's `:host-map` (`XSPE_HOST_MAP`, `cmake/switch.cmake`), and core's
`host-ea` (`src/core/mem.lisp`) computes it inside `mem`, `set-mem` and
`cas-mem`:

| Map | Offset | Cost (i386) | Aliasing |
|---|---|---|---|
| `flat` (default but on i386) | `guest mod 2^32` | none | a 64-bit guest's bits 63:32 (as before) |
| `r4o28` (default on i386) | `(guest >> 60) << 28 \| (guest & #x0FFFFFFF)` | shift, mask, or: about 4 | bits 59:28; `mem-alias-check` stops on it |
| `xor:<k>` | `(guest XOR k) mod 2^32` | one XOR, folded into the address when k is a displacement | none in 32 bits: a bijection |
| a machine's (`defmem-host-map`) | the machine's macro | the machine's | the machine's |

{4:28} is the generic map, for a 64-bit guest whose machine gives none.
XOR relocates but never compresses: it is a bijection, so which addresses
alias after bits are dropped does not depend on k. It moves a guest's
regions away from the host's own (its program, libraries, stack) at the
price of one instruction. A machine with 32-bit effective addresses (the
PS3's PPU) aliases all of its addresses under {4:28} (all are region 0) and
needs its own map: the options are in the i386 round's report. Tests: `x86_hostmap_{flat,r4o28,xor,alias,hook}`.

### The PS3 on a 32-bit host

The PS3's PPU and SPUs (their DMA) address 32 bits, and the PS3 uses ten
of the sixteen 256 MiB regions:

| Region | What is there | Who chose the place |
|---|---|---|
| 0 | the program and its PRXs | the console (the ELF's segments) |
| 1, 2 | the program's data; the HLE's thunks (`#x2DF00000`) and objects (`#x2E000000`) | the console; the HLE |
| 3 | user memory (`#x30000000`, 213 MiB) | the HLE, as LV2 |
| 4 | LV2's RSX context (driver info, reports) | as LV2 |
| 5 | the first mmapper area (`#x50000000`) | as LV2 |
| 6, 7 | the loader's staging area (`src/lib/util.lisp`) | the kit |
| C | RSX local memory (`#xC0000000`) | the console |
| D | the stacks (`#xD0000000`) | as LV2 |

The regions do not fit a 1 or 2 GiB window, and no map that compresses
them is cheaper than none. So the PS3 keeps the `flat` map (its
addresses are its offsets: `XSPE_MACHINE_I386_MAP`), and its memory is
the `regions` layout (`XSPE_HOST_MEM=regions`, mask `#x30FF`: regions 0
to 7, C and D), each region at its own place in the host's space: guest
address = host address, so an access has no displacement (the
recompilers take the base at run time, `host-mem-base`: 0 here).

On DOS the loader owns the MMU (`tools/dosload/README.md`), so it lays
the linear space out for this. It keeps its own places in regions 8 to
B and F: the physical low 4 MiB a second time at `#x80000000` (it runs
there; linear 0 to 4 MiB is the program's, and is the identity again
only while the CPU switches to and from real mode for DOS and the
BIOS), the program's ELF from `#x80400000`, the console's log at
`#x90000000`, the stack in A, the code cache at `#xB0000000`,
`X_MAPPHYS` and the page tables from `#xF0000000`. Regions 0 to 7 and C
to E can be guest memory (`tools/ctil/resolute/dos/dos.h`). So on DOS
the staging area is 512 MiB as on unix, and the mmapper gives no area
in a region that is not memory in the build (the build model's
`:mem-regions`, `src/sys/ps3/lv2/mmapper.lisp`): one area of 256 MiB,
region 5. A stray guest access where the loader has nothing (region E,
most of 8 to B and F) faults, and the loader's report names the address
(reason 7). One to the loader's log or its low 4 MiB faults too: those
pages are supervisor-only. The cost that is left: a stray guest access
to the program's own ELF (`#x80400000`), its stack (`#xA0000000`, 4 MiB)
or its code cache (`#xB0000000`, 128 MiB) reaches them rather than
faulting, as it would in a unix process.

The DOS baseline is a Pentium II (86Box has no Pentium III) and FreeDOS
(`docs/run.md`). On DOS a PS3 build defaults to `XSPE_GPU=sw`
(`src/sys/ps3/raster.lisp`, direct VBE display; the older Voodoo
presenter was retired) and also runs headless with `--no-gpu`. Other
DOS presets (an i486, SSE) build and are not tested.

### The PS3 on 32-bit Windows

A 32-bit Windows process cannot have the regions at their own addresses.
On Windows 98 SE ([W32-9X], the D600) its own space is `#x00400000` to
`#x7FFFFFFF`, where the program's image starts at `#x00400000`; the
shared arena, `#x80000000` to `#xBFFFFFFF`, holds the system's DLLs in 8
and B and has 9 and A free; from `#xC0000000` all is the system's. Of the
PS3's regions, 1 to 6 are free; 7 holds msvcrt.dll at `#x78000000`; 0, C
and D cannot be had. No XOR fits: one that keeps 0 to 7 under 8 keeps C
and D above it.

So the layout puts some regions at another host region, by a table
(`XSPE_HOST_MEM_PLACE`, cmake/switch.cmake; the user's choice,
2026-12-14, over a 64-bit Windows only and over a page table). The PS3's
(src/sys/ps3/machine.cmake): 0 at 9, C at A, D at 7's first 128 MiB
(the stacks are 16 MiB, src/sys/ps3/lv2/alloc.lisp; an offset past
128 MiB aliases into them), 1 to 6 at their own; 7 is not memory (mask
`#x307F`), so the staging area keeps to 6 (src/lib/util.lisp), as on
DOS. A region that is not memory is at the host's null page, so an
access there faults. The map stays `flat`: an offset is the guest's
address, and only the resolute's step from an offset to a host address
(`CTIL_MEM_PTR`, tools/ctil/resolute/unix/unix.h) looks the region up,
a shift, a load and an add. Every access of the generated code, the
CPU's, the HLE's and the host calls', goes through it, so all see one
memory; a span that runs past its place goes byte by byte. The
recompilers address guest memory as `host-mem-base` plus the offset, so
a placed build is refused unless its guests are interpreted
(`XSPE_MACHINE_INTERP=ON`) until their tiles take the table.

Windows 9x keeps a reservation in its shared arena after the process that
made it has ended, for every process, until something releases it. The
kit releases its places there when it refuses, exits, aborts, or meets
an exception that nothing handles; a kit ended from outside (its process
terminated) leaves them, and the next run is refused, naming what holds
the region, until they are released. A state is not saved or loaded in
the regions layout on Windows yet.

## Layout

```
src/core          the shared vocabulary: types, bits, floats, vectors, memory, ISAs, gfx, audio, crypto, costs, host
src/lib           file formats any machine may use: ELF, ISO 9660, inflate, guest structs (cryptographic modes in src/core/crypto); the audio
                  state's output (audout.lisp)
src/isa/ppc       PowerPC (64-bit + VMX) and its CPU models (model/cell.lisp)
src/isa/spu       the SPU and MFC
src/isa/rsx       the RSX (GPU): methods on the abstract graphics state, the FIFO
src/isa/x86       x86-64: encodings and semantics (gen/ from the SDM), cost models
src/isa/wasm      WebAssembly Core 3.0 and threads, generated binary grammar and stack effects
src/isa/dex       Android Dalvik DEX 039, method frame and generated bytecode formats
src/isa/spirv     SPIR-V: encodings and semantics (gen/ from the grammar), cost models
src/isa/rv64      RISC-V RV32/RV64/RV128: full RV32G (118/118), RV64G (156/156), and RV128G (173/173)
                  semantics (rv32i/g, rv64i/g, rv128i/g models) in both roles (gen/ from
                  riscv-opcodes and QEMU insn32.decode; worked example of isa.md)
src/isa/cbc       the C bitcode: what tools/xcc lowers C to (a guest so far)
src/isa/mips      MIPS: the PS1's R3000A, PS2's R5900, N64's VR4300/RSP, PSP's Allegrex, and Cavium Octeon as models of one description (gen/ from binutils)
src/isa/m68k      the Motorola 680x0: the 68000 to the 68060, the CPU32 and the SCC68070 as models of one
                  description (gen/ from binutils, tools/isagen/m68k.lisp); used by src/sys/md
src/isa/m6502     the MOS 6502 family (6502, 6510, 2A03, 65C02s ...) as models of one description, every bus
                  cycle explicit, in both roles (isel pair name m65)
src/isa/sh        Hitachi SuperH: the SH-1, SH-2 (the Saturn's), SH-3 and SH-4 (the Dreamcast's) as models of
                  one description (gen/ from binutils, tools/isagen/sh.lisp); the CPU only, no machine yet
src/isa/h8300     Hitachi/Renesas H8/300 family: H8/300, H8/300H, H8S and H8SX as models of one description
                  (gen/ from binutils, tools/isagen/h8300.lisp); a guest ISA, the CPU only, no machine yet
src/isa/ns32k     National Semiconductor NS32000 family: NS32032 and NS32532 as models of one description
                  (gen/ from binutils, tools/isagen/ns32k.lisp), all 32 addressing modes, IEEE FPU; no machine yet
src/isa/amd29k    AMD Am29000 / Am29050 RISC family: Am29000 and Am29050 as models of one description
                  (gen/ from GNU binutils 2.15, tools/isagen/amd29k.lisp), register stack cache, IEEE FPU; no machine yet
src/isa/pdp11     DEC PDP-11: the LSI-11, 11/34, 11/45, 11/70 and J-11 as models of one description
                  (gen/ from binutils, tools/isagen/pdp11.lisp); a guest ISA, the CPU and MMU only, no machine yet
src/isa/alpha     DEC Alpha AXP: the EV4 to the EV68 as models of one description (gen/ from binutils,
                  tools/isagen/alpha.lisp), IEEE and VAX floating point, CALL_PAL into a machine's PAL hook; no machine yet
src/isa/ia64      Intel Itanium (IA-64): the Itanium to the 9500 as models, application level (gen/ from
                  binutils, tools/isagen/ia64.lisp), the register stack and RSE, rotation, the ALAT, the 82-bit FP; no machine yet
src/isa/s390      IBM System/360, System/370, S/370-XA, ESA/390 and z/Architecture as models of one description
                  (gen/ from binutils, tools/isagen/s390.lisp), 2/4/6-byte big-endian encodings, 24/31/64-bit addressing,
                  IEEE BFP; a guest ISA, no machine yet
src/isa/nios2     Altera/Intel Nios II (R1 classic 32-bit and R2 with 16-bit CDX, BMU and LL/SC):
                  encodings generated from GNU binutils 2.43.1 (tools/isagen/nios2.lisp), declarative
                  semantics across both models ([NIOS2PRG], [BINUTILS-NIOS2])
src/isa/hexagon   Qualcomm Hexagon: V5 to V85 as models of one description (gen/ from QEMU's tables,
                  tools/isagen/hexagon.lisp), packets, duplexes, .new, hardware loops, HVX (2446/2446); used by src/sys/adsp and cdsp
src/isa/hppa      Hewlett-Packard PA-RISC (HPPA): PA-RISC 1.1 (hppa32) and PA-RISC 2.0 (hppa64) as models of one
                  description (gen/ from QEMU's target/hppa/insns.decode, tools/isagen/hppa.lisp); IAQ delay slots and
                  nullification, IEEE 754 FPU, MAX-2 multimedia (286/286); no machine yet
src/isa/rx        Renesas RX: RXv1, RXv2, and RXv3 as models of one description (gen/ from QEMU's
                  target/rx/insns.decode, tools/isagen/rx.lisp); variable-length CISC, DSP accumulators, string/RMPA,
                  single-precision IEEE 754 FPU (202/202); no machine yet
src/isa/xtensa    Cadence Tensilica Xtensa: one configuration a build as a model (de233, kc705be, lx106), the
                  core and its options (FPU, TLB, debug, timer, cache, system), the encodings generated from QEMU's
                  tables of the three (tools/isagen/xtensa.lisp), the register window, XEA2 exceptions and
                  interrupts; a guest, no machine yet
src/isa/vax       the DEC VAX: the VAX-11/780, MicroVAX II, VAX 8600 and NVAX as models of one description
                  (gen/ from binutils, tools/isagen/vax.lisp); a guest ISA, the CPU only, no machine yet
src/isa/jvm       the Java Virtual Machine: the editions of the specification (JDK 1.0.2 to SE 21) as models of
                  one description, its stack effects in the opcode table; a guest, its runtime in src/sys/jvm
src/isa/subleq    SUBLEQ, the one-instruction computer: 8- to 64-bit cells, the Mazonka-Kolodin and
                  esolangs.org I/O, SUBNEG, as models of one description; a guest, and a host (src/isel/sq.lisp)
src/isa/uxn       Uxn, the 8-bit stack machine of Varvara: the 256 opcodes from 31 stack effects and their
                  modes, a Uxntal assembler; a guest (its machine: src/sys/varvara), and a host for C
                  (src/isel/aot.lisp + src/isel/uxn.lisp)
src/isa/bf        brainfuck: the cell width, the tape length and the end of input as models of one
                  description (Müller's compiler and interpreter, and three others); a guest, the CPU only
src/isa/malbolge  Malbolge: the 10-trit machine of 1998 and Malbolge Unshackled (3-adic values to a bound of
                  the build) as models of one description; a guest, the CPU only
src/isa/tpu       Google's TPU v1: the semantics of its five key instructions, the sizes as model properties;
                  the encoding and the host role refused (no public encoding)
src/isa/i432      the Intel iAPX 432 GDP: bit-aligned instructions, each field a prefix code, the operand stack;
                  a guest of its data operators, its assembler a host part; the objects and the reals refused
src/isa/u1100     the UNIVAC 1100 series (the 1107, the 1108): 36-bit one's complement, each machine a model;
                  a guest, its encoders a host part; the floating point, the I/O and the guard mode refused
src/isa/u1219     the UNIVAC 1219: 18-bit one's complement, a 36-bit A of AU and AL, the time in microseconds;
                  a guest with its teletype on channel 0, its encoders a host part; interrupts refused
src/isa/univac1   the UNIVAC I (1951): words of 12 characters, the decimal adder, the pairs of instructions;
                  a guest, the CPU only (no Uniservo)
src/isa/saturn    the HP Saturn of the HP 48: the 1LR2/1LT8, 1LK7 and 1LF2 levels of SASM as models of one
                  description (gen/ from HP's SASM.DOC, tools/isagen/saturn.lisp); a guest, the CPU only
src/isa/agc       the Apollo Guidance Computer, Block II: 15-bit ones' complement words, the banks, the editing
                  registers, the extracodes; a guest and a host (src/isel/agc.lisp), the CPU only
src/isa/clipper   the CLIPPER C100/C300: parcels, nine address modes, the macro instructions, IEEE singles and
                  doubles; a guest and a host (src/isel/clipper.lisp), the CPU only (no CAMMU)
src/isa/prop1     the Parallax Propeller 1 (P8X32A): a cog with its pipeline and the hub with its window;
                  enc.lisp, its rows checked against the manual (a reference only); a guest and a host
                  (src/isel/prop1.lisp). The Propeller 2 is refused
src/isa/f8        the Fairchild F8: the 3850 CPU with the 3851 PSU or a 3852/3853 memory interface (DC1) as
                  models of one description; a guest and a host (src/isel/f8.lisp), the CPU only
src/isa/avm1      ActionScript 1/2 (AVM1): SWF 3..8+ ActionRecord bytecode, tagged stack, registers, heap objects
src/isa/avm2      ActionScript 3 (AVM2): ABC v46.16 bytecode, tagged frame/scope stacks, multiname boundary
src/isa/psxgpu    the PS1's GPU: GP0/GP1 commands on the abstract graphics state and VRAM, its reference rasterizer
src/isa/mc6847    Motorola's MC6847: a pixel of its picture as instructions, the CoCo's and the MC-10's; no letters yet
src/isa/tms9918a  Texas Instruments' TMS9918A: a pixel of its picture as instructions, for MSX1, ColecoVision, SG-1000, TI-99
src/isa/mw8080    the picture of Midway's 8080 boards: a pixel of their 7 KiB of bits as instructions
src/isa/scanout   a frame buffer in memory: a pixel as a display controller reads it, as instructions; N-Gage, Zeebo, iOS
src/isa/gs        the PS2's GS: its registers as an ISA, local memory layouts, GIF packets, a reference rasterizer
src/isa/rdp       the N64's RDP: its commands as an ISA, TMEM, the rasteriser and pixel pipeline drawing into RDRAM
src/isa/ndsgx     the DS's 3D engine: geometry commands as an ISA, polygon RAM, polygons on the abstract graphics
                  state and its reference rasterizer, the seven texture formats
src/isa/nds2d     the DS's 2D engines A and B: backgrounds, objects, windows, effects, display modes, master
                  brightness, a line at a time
src/isa/gcn       AMD GCN (gfx7, the PS4's GPU): formats and opcodes (gen/ from AMD's guide, tools/gcngen)
src/isa/usse      the PS Vita's GPU shaders (the SGX543's USSE): the operand model, the encodings and
                  semantics, the interpreter, GXP programs (gxp.lisp)
src/isa/pica      the 3DS's GPU (the DMP PICA200): its shader units' ISA (vertex and geometry shaders), the
                  command processor's register lists as GPU state
src/isa/nv2a      the Xbox's GPU (the NVIDIA NV2A): MMIO, the PFIFO pusher, the Kelvin methods as the abstract
                  graphics state, the vertex program (MAC and ILU slots), the register combiners
src/isa/vu        the PS2's vector units in micro mode (upper and lower ISAs) and the VIF
src/isa/rdna      AMD RDNA (gfx10, gfx11, gfx12 / RDNA 4 gfx1201): the PS5 GPU's shaders, the ROCm host, and the raw
                  AMD host (XSPE_GPU=amdgpu: Linux's amdgpu driver, PM4 and RDNA of our own, no Mesa, libdrm or ROCm)
src/isa/adreno    Qualcomm Adreno (a6xx-a8xx): the register database, PM4 packets and ir3 semantics (202/249), from Mesa's XML
src/isa/i915      Intel GPUs (gen 4 to Xe3P): genxml's commands and MMIO registers, the EU encodings, from Mesa
src/isa/nvsass    unified NVIDIA SASS shaders (SM53/SM60/SM61/SM86/SM89): host<->guest ISAs, scheduling control-code bits,
                  and shared DocumentSASS scheduling cost models (src/isa/nvsass/cost)
src/isa/vk        Vulkan as an ISA: commands, structs, the abstract graphics
                  state the RSX is matched against (gen/ from vk.xml)
src/isa/mtl       Metal 4 as an ISA: SDK enums, structs, descriptors, protocol
                  selectors, family models, and build-time limits (gen/ from Metal SDK and [MTLFST])
src/isa/dx12      Direct3D 12 as an ISA: D3D12/DXGI constants, enums, bitmasks, structs, COM
                  commands, feature-level models (fl12_0..fl12_2), C layouts, and DXGI formats
                  (gen/ from pinned MIT DirectX-Headers [DXHEADERS], tools/isagen/dx12.lisp)
src/isa/dxbc      DirectX Bytecode (DXBC, Shader Model 5.0 / 5.1): token-stream
                  encodings, core-vocabulary int/float/memory semantics, GPU cost
                  model, SHDR/SHEX decoder, and DXBC container emitter ([DXBCSPEC])
src/isa/avr       Atmel/Microchip 8-bit AVR RISC (avrxmegau, avr5, avrtiny): encodings
                  generated from GNU binutils (tools/isagen/avr.lisp), full semantics
                  including FIPS 46-3 DES and XMEGA atomic RMW ([AVRISAM], [BINUTILS])
src/isa/bpf       Extended and classic BPF, one 64-bit slot per instruction except wide loads.
                  tools/isagen/bpf.lisp reads binutils 2.44 and libpcap 1.10.5.
src/isa/or1k      OpenRISC 1000 32-bit big-endian (or32, or32nd): all 141 ORBIS32, ORFPX32
                  and ORFPX64A32 encodings generated from GNU binutils (tools/isagen/or1k.lisp)
                  with full integer, MAC, SPR, LL/SC and IEEE 754 FP semantics ([OR1KARCH], [BINUTILS])
src/isa/mn10300   Matsushita/Panasonic MN10300 / AM33 / AM33-2 (am33_2, am33, mn10300):
                  variable-length 1–7 byte little-endian RISC/DSP encodings (834 canonical)
                  generated from GNU binutils (tools/isagen/mn10300.lisp), full integer,
                  zero-overhead loop, MAC, 0xF7 parallel DSP and IEEE 754 FPU semantics ([MN10300ARCH], [BINUTILS])
src/isa/microblaze Xilinx/AMD 32-bit MicroBlaze RISC (mbeb, mbel): encodings generated
                  from QEMU decodetree (tools/isagen/microblaze.lisp), full integer,
                  IMM prefix, delay-slot, LL/SC and IEEE 754 FPU semantics ([MBREF], [QEMU])
src/isa/ez80      Zilog eZ80 8/16/24-bit CPU (ez80adl, ez80z80): all 839 main/CB/ED/DD/FD
                  opcodes generated from GNU binutils (tools/isagen/ez80.lisp), full ADL/Z80
                  mode, .SIS/.LIS/.SIL/.LIL suffixes, LEA/PEA/MLT and block I/O ([EZ80UM], [BINUTILS])
src/isa/bfin      Analog Devices Blackfin DSP/MCU (bf533, bf561, bf609): 16/32-bit
                  formats generated from GNU binutils (tools/isagen/bfin.lisp),
                  64-bit parallel multi-issue packets, dual MACs, circular/BREV DAGs
                  and zero-overhead hardware loops ([BFINPRM], [BINUTILS])
src/isa/m32r      Mitsubishi/Renesas 32-bit M32R/M32RX/M32R2 RISC + DSP (m32r2, m32rx,
                  m32r): 16/32-bit encodings generated from GNU binutils (tools/isagen/m32r.lisp),
                  parallel 16+16 packet execution and 56-bit MAC/accumulator semantics ([M32R2MAN], [BINUTILS])
src/isa/csky      C-SKY ABIv1 and ABIv2 32-bit RISC (ck610, ck801, ck802, ck803, ck807, ck810,
                  ck860): 16-bit and mixed 16/32-bit encodings generated from GNU binutils
                  (tools/isagen/csky.lisp) with integer, bitfield, exception and FPUv2/FPUv3
                  semantics ([CSKY-ABI], [BINUTILS])
src/isa/frv       Fujitsu FR-V 32-bit big-endian VLIW (frv, fr550, fr500, fr400): all 743
                  CGEN encodings generated from GNU binutils (tools/isagen/frv.lisp), VLIW
                  packet execution, predicated ops, single/dual-single/double IEEE 754 FPU
                  and 40-bit media SIMD ([FRVARCH], [BINUTILS])
src/isa/crusoe    Transmeta Crusoe 32-bit little-endian VLIW (tm5900, tm5800, tm5400):
                  64/128-bit molecules, 64 working+shadow GPRs, 4x64 Special Registers,
                  gated store buffer (#b/#nb), hardware-verified and UNVERIFIED CMS ops
                  ([BF-INSIDE])
src/isa/risc86    AMD Zen RISC86 internal microcode ISA (zen1, zen2, zen3, zen4):
                  64-bit little-endian micro-ops in 4-op OpQuads + 32-bit sequence word,
                  32 x 64-bit micro-registers (r0..r15 env/temp, r16..r31 rax..r15),
                  RFLAGS/EFLAGS .ss sync, 28 RegOps, segmented LdStOps (ls/ms/ps/vs),
                  BrOp/SpecOp ([ZENTOOL], [AOHPM], [BOCHUM-UCODE], [US6336178B1])
src/isa/crx       National Semiconductor CompactRISC CRX 32-bit little-endian RISC (crx):
                  16/32/48-bit variable-length encodings, 16 GPRs + banked user regs,
                  64-bit MAC (hi:lo), PSR flags (Z/L/N/C/F), DSP/bit/push-pop ops ([BINUTILS])
src/isa/stm8      STMicroelectronics STM8 8-bit big-endian CISC MCU (stm8): 24-bit linear
                  addressing, 5 prefix pages (base, 72h, 90h, 91h, 92h), A/X/Y/SP/CC,
                  16-bit index/ALU ops, bit ops and extended LDF/CALLF/RETF ([PM0044],
                  [STM8-BINUTILS])
src/isa/pic       Microchip PIC16 14-bit Mid-Range + Enhanced Mid-Range Harvard MCU (pic16):
                  46 opcodes (ALU/bit/literal/control, LSLF/LSRF/ASRF/ADDWFC/SUBWFB, BRA/BRW/CALLW),
                  4-bank RAM + common 70h..7Fh, INDF/FSR, PCL/PCLATH, 16-level stack ([PICMID],
                  [PICENH])
src/isa/videocore Broadcom VideoCore IV 32-bit little-endian VPU scalar core (vc4):
                  16/32/48-bit variable-length instructions, 32 GPRs + 32 P-regs,
                  64-op scalar ALU, addcmpb, pre/post-inc/indexed load/store, IEEE 754
                  scalar FPU ([VC4MAN])
src/isa/vivante   Vivante GCxxx 128-bit little-endian unified shader ISA (gc2000): 4x32-bit
                  instructions, 64 vec4 temporaries, 256 uniforms, address reg a0, split
                  7-bit opcode/3-bit type, IEEE 754 float/vec4, int/atomics ([ETNAVIV])
src/isa/ixp       Intel IXP2400/IXP2800 Microengine v2 40-bit big-endian network processor
                  (ixp2400, ixp2800): 8 hardware contexts, Bank A/B GPRs, transfer and NN
                  registers, Local Memory, 16-entry CAM, CRC, alu_shf/ld_field/ctx_arb;
                  encoding refused (:no-public-encoding; [IXP2400-PRM], [IXP2800-HRM])
src/isa/beam      Erlang/OTP BEAM register virtual machine (otp24, otp27): 64-bit loaded
                  register bytecode matching genop.tab opcodes, 256 X / 32 F registers,
                  stack frames, tagged terms (small int, atom, cons, tuple), guard
                  branches, and single-ISA host register layer (src/isel/beam.lisp; [ERLANG-OTP])
src/isa/rogue     Imagination PowerVR Rogue USC shader ISA (rogue, Mesa PCO): 8 register banks
                  (temp/vtxin/coeff/shared/pixout/idx/special), p0/pe predicate stack, Main/
                  Bitwise/Backend/Control groups ([MESA-PCO])
src/isa/cil       .NET Common Intermediate Language (ECMA-335 Partition III; ecma335, net8):
                  48-bit little-endian stack bytecode (147 core 1-byte and 0xFE opcodes),
                  64-bit evaluation stack slots, single-ISA host stack tiles (src/isel/cil.lisp),
                  arithmetic/overflow, branches/switch, arrays, objects/fields, call/ret ([ECMA-335])
src/isa/tile      Tilera TILE-Gx (64-bit, 313 insns / 549 pipe encodings) and TILEPro
                  (32-bit, 208 insns / 403 pipe encodings) 3-issue VLIW: encodings generated
                  from GNU binutils (tools/isagen/tile.lisp), parallel X/Y bundles, SIMD,
                  atomics and FP assist ([TILEISA], [BINUTILS])
src/isa/score     Sunplus S+core 32-bit RISC+DSP (score7 16/32-bit + PCE parallel, score3
                  16/32/48-bit): encodings generated from GNU binutils (tools/isagen/score.lisp),
                  P-bit stream framing, Custom Engine 64-bit MAC, LL/SC and TLB ([SCOREARCH], [BINUTILS])
src/isa/epiphany  Adapteva Epiphany 32-bit little-endian RISC/FPU (epiphany32): all 200
                  mixed 16/32-bit CGEN encodings generated from GNU binutils (tools/isagen/epiphany.lisp),
                  64 unified GPR/FPU registers, 4 special-register banks, atomic testset,
                  bitfield/LFSR/BITR, dual-mode IEEE 754 FPU and IALU2 ([EPIPHANYARCH], [BINUTILS])
src/isa/dxil      DirectX Intermediate Language (DXIL, SM 6.0+): core-vocabulary
                  int/float/memory semantics, GPU cost model, and LLVM 3.7 bitcode
                  + DXBC container emitter ([DXILSPEC], [LLVM37BC])
src/isa/tricore   Infineon TriCore (TC1.3 through TC1.6.2): 16-bit and 32-bit encodings
                  and CSFR map generated from QEMU target/tricore (tools/isagen/tricore.lisp),
                  PSW flags, CSA upper-context save/restore, atomics and IEEE 754 FPU
                  ([TC16ARCH], [QEMU-TRICORE])
src/isa/cris      Axis Communications 32-bit CRIS v10 / v32 (crisv32, crisv10): encodings
                  generated from GNU binutils (tools/isagen/cris.lisp), full semantics
                  with delay slots, v10 prefixes, 3-level CCS stack and MOVEM ([CRISV32PRM], [BINUTILS])
src/isa/c6x       TI TMS320C6000 VLIW DSP (c62x, c64x, c64xp, c67x, c674x): 32-bit
                  encodings generated from GNU binutils (tools/isagen/c6x.lisp) with dual
                  A/B register files, cross-path, predication, C64x SIMD and C67x/C674x
                  IEEE 754 floating-point semantics ([TIC6X-CPU], [TIC6X-C67], [BINUTILS])
src/isa/sparc     SPARC v7/v8/v9 (sparcv8 32-bit, sparcv9 64-bit): encodings generated from
                  GNU binutils (tools/isagen/sparc.lisp), register windows, ICC/XCC,
                  delay-slot/annulled branches, ASI/atomics and IEEE 754 FPU ([SPARC8], [SPARC9], [BINUTILS])
src/isa/loongarch Loongson LoongArch32 and LoongArch64 (la64, la32): all 1,723 encodings
                  generated from QEMU target/loongarch (tools/isagen/loongarch.lisp),
                  full scalar integer, bit-field, CRC32, LAM/LAMCAS/LLACQ atomics,
                  CSR/IOCSR and IEEE 754 single/double FPU semantics ([LAREF], [QEMU])
src/isa/msp430    Texas Instruments 16-bit MSP430 / 20-bit MSP430X (msp430x, msp430): encodings
                  generated from GNU binutils (tools/isagen/msp430.lisp), constant generators,
                  BCD DADD, extension words, MOVA/CALLA/PUSHM/POPM/RR*M ([MSP430UG], [BINUTILS])
src/isa/arc       Synopsys ARC 32-bit ARCompact / ARCv2 (archs, arcem, arc700): 1,678 mixed
                  16/32-bit encodings generated from GNU binutils (tools/isagen/arc.lisp),
                  middle-endian fetch, LIMM, delay slots, LP hardware loops, AUX registers,
                  LLOCK/SCOND atomics and saturating/MAC ALU semantics ([ARCISA], [BINUTILS])
src/isa/lm32      LatticeMico32 32-bit big-endian RISC (lm32, lm32min): all 62 CGEN encodings
                  generated from GNU binutils (tools/isagen/lm32.lisp), full integer, compare,
                  mul/div, barrel-shift, sign-extend, CSR and exception semantics ([LM32PRM], [BINUTILS])
src/isa/nds32     Andes NDS32 / AndeStar V3 (v3f, v3m): all 676 16/32-bit encodings
                  generated from GNU binutils (tools/isagen/nds32.lisp), full scalar,
                  16-bit compressed, Perf/Perf2, String, Saturating, LLW/SCW, LMW/SMW,
                  PUSH25/POP25, bi-endian data and IEEE 754 SP/DP FPU ([ANDESTARV3], [BINUTILS])
src/isa/v810      NEC V810 / VUE 32-bit little-endian RISC (v810vue, v810): all 91 16/32-bit
                  encodings generated from MAME (tools/isagen/v810.lisp), bit-string ops,
                  CAXI atomic, IEEE 754 single FPU and VUE extensions ([V810UM], [MAME-V810])
src/isa/mep       Toshiba MeP 32-bit little-endian RISC (mepc4, PS Vita F00D): 16/32-bit
                  encodings, ALU/shift/mul/div/DSP, indirect/SP/TP/disp16/abs24 memory,
                  bit-memory, branches, hardware repeat/erepeat, control registers/bus,
                  and auto-extracted single-ISA host tiles (src/isel/mep.lisp)
src/isa/pru       TI PRU-ICSS Rev 3 32-bit fixed-width little-endian RISC (pruv3):
                  32x32-bit GPRs with .b0..b3/.w0..w2 slices, carry, constant table
                  (LBCO/SBCO), LBBO/SBBO bursts, XFR scratchpad/MAC, MVI, quick
                  branches, hardware LOOP/ILOOP, and auto-extracted host tiles (src/isel/pru.lisp)
src/isa/ft32      FTDI FT32 32-bit fixed-width little-endian Harvard RISC (ft32a, FT90x):
                  32x32-bit GPRs ($fp=$r29, $cc=$r30, $sp=$r31), ALU/shift/bitfield,
                  FFU mul/div/mod/string/block/stream, indirect/abs/LPM memory,
                  stack/frame link, and auto-extracted single-ISA host tiles (src/isel/ft32.lisp)
src/sys/ps3       the PlayStation 3: machine.cmake (its ISAs and areas), its glue,
                  main.lisp (the binary's entry, docs/run.md)
src/core/sched    the thread machinery the OS HLE areas (LV2, Horizon's kernel) share: the thread table, the clock, waits,
                  the run loop, deterministic or on host threads (each run picks: --deterministic)
src/sys/ps3/lv2   its HLE firmware: LV2 syscalls, the scheduler's policy, the sce libraries, by NID
src/sys/ps3/loader  its loader: SELF/NPDRM, keys, PARAM.SFO, the disc, boot
src/sys/ps1       the PlayStation: memory map, clock and interrupts, timers, DMA, CD-ROM, SIO
                  (pads, memory cards), SPU, MDEC, its picture through Vulkan; main.lisp
src/sys/ps1/bios  its BIOS, high-level emulated: the A/B/C tables, kernel, events, threads, boot
src/sys/ps2       the PlayStation 2: the EE's bus and devices (DMAC, INTC, timers, GIF, VIF), the EE
                  kernel and the IOP's modules as HLE, the loader, main.lisp (docs/run.md, "The PS2")
src/os/horizon   Horizon, the Switch's OS: its loader; kernel/, its kernel's threads and sync (HLE)
src/os/orbis     the Orbis OS family (PS4, PS5): SELF/ELF and PRX loading, NIDs, the kernel HLE they share
src/os/xbox      the Xbox family (Xbox One, Series X|S): the memory map, the start of a title, the console DLLs' HLE
src/sys/ps4       the PlayStation 4: params.lisp (its constants for os/orbis), its libraries, main.lisp
src/sys/gbads     what the Game Boy Advance and the DS share (their XSPE_MACHINE_BASE): the board's clock,
                  events and interrupts, the CPU's run loop, the BIOS calls both have, the run functions
src/sys/vita      the PlayStation Vita: the memory map, the SELF and SCE ELF loader (relocations, imports
                  bound to the shipped modules, the HLE or unknown thunks), the run loop and its
                  thunks, the module_start chain, the display; main.lisp
src/sys/vita/hle  its HLE by NID: threads and their objects, memory blocks, time, files, the display,
                  the pad, the application's utilities
src/sys/ps5       the PlayStation 5, a stub: x86-64 as a guest, what differs from the PS4 on the
                  shared Orbis loader and kernel; main.lisp
src/sys/jvm       the Java Virtual Machine as a machine: one class file loaded and linked around the
                  instructions of src/isa/jvm, resolution, the run loop; main.lisp
src/sys/jvm/hle   its HLE: the few classes and natives of the Java SE library (System.out.println)
src/sys/flash     Flash Player: SWF loader (FWS/CWS), ABC v46.16 linker, AVM1 and AVM2 runtime; main.lisp
src/sys/subleq    SUBLEQ as a machine: number files loaded from cell 0, the console, --input; main.lisp
src/sys/wasm      WebAssembly: the store of instances linked by name, the runner over src/isa/wasm's
                  executor, a WASI preview 1 subset; a WASI command run from the command line; main.lisp
src/sys/varvara   Varvara: a Uxn ROM and its devices (System, Console, Screen, Controller, Mouse, File,
                  Datetime; no Audio yet), its vectors run 60 frames a second; main.lisp
src/sys/flash/hle its HLE: core ActionScript builtins (trace, Math)
src/sys/gc        the Nintendo GameCube: the Gekko's memory map behind its BATs, PI, VI, EXI, SI, the DSP's
                  interface and ARAM, AI, DI, the DOL boot, the XFB's picture; main.lisp
src/sys/nes       the NES: the 2A03 (m6502's rp2a03) on its bus, twelve master clocks a cycle moving the 2C02's
                  dots (registers, VBlank and the NMI, the picture dot by dot) and the APU's frame counter;
                  NROM; main.lisp
src/sys/gb        the Nintendo Game Boy: the GBSM83's bus, an M-cycle of every device per access (timer, serial,
                  OAM DMA, PPU, APU over src/dev/audio/psg, the cartridge's MBC and clock); main.lisp
src/sys/<other>   25 skeletons (3DO to Q35): a README each, future planning work, and a
                  machine.cmake that stops a build; docs/machines.md lists them
src/dev/timer/rcnt      root counters described once, a bank the PS1 and the PS2's IOP each make (their
                  XSPE_MACHINE_BASE); the clocks, events and lines stay the machine's
src/dev/audio/spu       the voices of the PlayStation sound chips described once (ADPCM, interpolation, ADSR,
                  pitch, noise, the reverb's network), a bank of 24 the PS1's SPU makes and each core of the PS2's SPU2; the
                  registers, the RAM and the mix stay the chip's. Its files are XSPE_DEV_AUDIO_SPU: XSPE_SPU
                  is the Cell's SPU (src/isa/spu)
src/dev/audio/psg       the Game Boy's four sound channels described once (squares, sweep, wave, noise, lengths,
                  envelopes, the frame sequencer's step), behind NR10-NR52 by number: the Game Boy's APU
                  and the GBA's sound make them; the addresses, the clock and the mix stay the machine's
src/dev/audio/djis2     the DJI Sparrow 2 CEVA-X DSP & audio controller on the baseline device (CPM Program
                  and Data DMA, W1C IRQs, and 4-channel DMEM PCM mixing through core's Q15/saturating
                  audio rules); mapped by no machine yet, loaded directly by tests/dev/audio/djis2
src/dev/usb/ohci      an OpenHCI USB host controller on the baseline device (src/dev/dev), no device on its
                  ports yet; the PS2 maps one for its IOP (its XSPE_MACHINE_BASE), and gives it its
                  memory, its clock in bit times and its interrupt line
src/dev/usb/ehci      an EHCI USB 2.0 host controller on the baseline device, no device on its ports yet;
                  no machine maps one yet, and its tests load it themselves
src/dev/usb/xhci      an xHCI USB host controller on the baseline device (registers, ports, command and
                  event rings, interrupter), no device on its ports yet; mapped by no machine yet, as
                  src/dev/usb/ehci
src/dev/storage/blk       a block medium over a host image, raw, Android sparse or Hercules CKD (a track a
                  block, src/lib/cckd.lisp), under a write overlay (its map
                  in the wide space, its blocks in the overlay's file IMAGE.xov that later runs load), or
                  the image written in place (--hdX-rw), and --commit: every device over an image takes its
                  blocks from it (src/dev/storage/sdcard, src/dev/storage/ata, src/dev/storage/nvme)
src/dev/storage/ata       an ATA channel on the baseline device: its task file, an ATA disk over an image
                  file, an ATAPI DVD-ROM drive over an ISO, the PCI IDE bus master DMA; mapped by no
                  machine yet (the Xbox's IDE and the PS2's DEV9 disk would), as src/dev/usb/ehci
src/dev/storage/ahci      an AHCI SATA host bus adapter on the baseline device, as ICH9's at PCI 00:1F.2: its
                  registers, six ports, command lists, received FISes, PRDTs, interrupts (INTA# or MSI
                  through src/dev/bus/pci); each port's device an ATA disk or an ATAPI drive of src/dev/storage/ata
src/dev/storage/ckd       a count-key-data DASD control unit and its disks (2314 to 3390) over Hercules CKD
                  images: the CCW commands MVS 3.8 issues, from Hercules' facts ([HYPERION]); called by
                  the S/370 machine's channel (src/sys/s390)
src/dev/video/vga       a standard VGA with the Bochs VBE, as QEMU's PCI 1234:1111: its registers, the window
                  A0000h-BFFFFh (planar, odd/even, chain 4), the DISPI registers, its memory in the
                  flat space (the linear frame buffer BAR), the MMIO BAR, the option ROM given at run
                  time; its picture pixel by pixel (text, 16 and 256 colours, VBE 8-32 bits) for a
                  machine's DEFINE-PICTURE-SHOW
src/dev/input/ps2       an i8042 keyboard controller with a PS/2 keyboard and mouse (ports 60h, 64h; IRQ 1
                  and 12): commands, queues, set 1 and set 2 keys, IntelliMouse packets; the host's
                  keys (src/lib's host-key-event, HID usages) as its codes, its pointer as the mouse
src/dev/bus/pci       a PCI function's type 0 configuration header (IDs, CMD, STS, BARs, the expansion ROM),
                  and its interrupts, described once for every PCI device: a device keeps a
                  PCI-IRQ in its struct and hands it its MSI and MSI-X capability words, its MSI-X
                  table and PBA (BAR offsets of its choosing), its CMD (BME, Interrupt Disable) and
                  power state. It signals by levels (its interrupt status, a bit a vector: INTA# from
                  bit 0 when MSI and MSI-X are off, a message for each bit that rises when either is
                  on) or by pulses (one event of a vector: a message with MSI or MSI-X on). MSI wins
                  over MSI-X; masked vectors, bus mastering off and D3hot hold a message as a pending
                  bit until they end. A message sent joins one queue for every function, with its
                  requester ID, address and data, which the machine drains and routes to its
                  interrupt controller (PCI-MSG-*); INTA# is the device's baseline line 0
src/dev/bus/virtio    virtio ([VIRTIO095] to [VIRTIO13]): the device types, the status, feature negotiation
                  by revision, the configuration space with its generation, the split ring (indirect
                  descriptors, EVENT_IDX, the legacy layout) and the packed ring (wrap counters, event
                  suppression), a device type declared with DEFVIRTIO; the transports PCI (the legacy
                  I/O BAR, the 1.0+ capabilities, MSI-X and INTx through src/dev/bus/pci), MMIO
                  (version 1 and 2) and CCW (revisions 0 to 2, not wired: no ESA/390 channel
                  subsystem); guest memory and interrupts through notinline hooks; mapped by no
                  machine yet
src/dev/storage/nvme      an NVM Express controller on the baseline device: its PCI Express configuration
                  space, registers, admin and I/O queues, PRP lists, MSI-X and INTx interrupts through
                  src/dev/bus/pci, the Admin command set, one namespace over src/dev/storage/blk with Read, Write,
                  Flush and Write Zeroes; mapped by no machine yet, as src/dev/usb/ehci
src/present       the presenter: the abstract graphics state as Vulkan commands, shown
src/isel          instruction selection: the generic matcher, pair front-ends; aot.lisp:
                  the shared static-bytecode AOT compiler onto 64-bit cell hosts; sq.lisp:
                  SUBLEQ host cells ([MK2011]'s sequences); uxn.lisp: Uxn host 64-bit cells
                  and Uxntal runtime for Varvara
src/rec           the recompiler (x86-64 host): the core, pair glue
src/run           around a machine in the emulator binary: the command line, settings,
                  pacing to real time; the machine's entry is src/sys/<machine>/main.lisp; the
                  shorthands (QEMU's --hda..--hdz, --cdrom, --bios, --vgabios ...): one catalog,
                  each machine declaring the ones it takes and what each becomes there, the
                  others refused by name (docs/run.md, "Shorthands")
tools/btil        the bootstrap transpiler (C99): src/, built as the target ctil
tools/ctil        the transpiler: lisp/prelude.lisp, resolute/, the engines; in Lisp, part by part
tools/xcc          the C compiler to the C bitcode (C99), built with -DXSPE_BUILD_XCC=ON
tools/gui         the kit builder: an X11 window (or MS-DOS's VGA screen), or a command line, that
                  builds a kit with cc and no CMake, running the build's own CMake files in its own
                  reader (tools/gui/README.md)
tools/isagen      the generators of committed Lisp, one Lisp file each, run by ctil --eval (tools/isagen/README.md)
tools/*gen        the generators not yet in isagen (sdmgen, gcngen, mtlgen, sailscaf, costgen, ...)
tests             ctest, mirroring src/ (tests/isa/ppc, tests/sys/ps3/lv2, tests/sys/ps1, ...)
cmake             cpmutil, the dependency glue, the build's Vulkan and Metal limits
                  (vklimits, vkdevice, mtllimits, mtldevice),
                  the build's switches (switch.cmake), kit.cmake (the emulator binary)
docs              this documentation
```

File names are kept to 8 characters where possible.
