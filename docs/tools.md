<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Tools

## Index

* [The transpilers](#the-transpilers)
* [Generators: an ISA from its specification](#generators-an-isa-from-its-specification)
* [Generators: a system's tables from another project](#generators-a-systems-tables-from-another-project)
* [Costs and measurements](#costs-and-measurements)
* [Fonts and codec tables](#fonts-and-codec-tables)
* [Around a run](#around-a-run)
* [The checks of the tree](#the-checks-of-the-tree)
* [The projects beside xspe](#the-projects-beside-xspe)

Every folder of `tools/`, what it makes, what it reads and where its
document is. A tool with no page of its own is described in the comment
at the top of its main source file, which gives its command line. A
generator's output is committed under its area's `gen/`; a build reads the
committed file, and only `-DXSPE_REGEN=ON` fetches the pinned source
(`cpmfile.json`) and runs the generator again, with a `_regen` test that
holds the committed file to it ([tests.md](tests.md)). The check of the
documentation holds this page to the folders of `tools/`
([tests.md](tests.md), "The documentation's check").

## The transpilers

| Tool | What it does | Document |
|---|---|---|
| `tools/btil` | The bootstrap of ctil, C99 (`src/`): the reader, the evaluator, the lowering and the workers that ctil was. `tools/ctil/CMakeLists.txt` builds it with ctil's Lisp files, and the target `ctil` is its binary until ctil in Lisp passes the tests | [ctil.md](ctil.md) |
| `tools/ctil` | The Clisp TranspILer (its C99 now in `tools/btil/src`): the reader, the evaluator that runs the build-time Lisp (macros, `src/isel`'s searches and proofs, its SAT solver), the lowering of the static subset to C99, and the resolutes (`resolute/`), the C that implements the host interfaces of a platform | [ctil.md](ctil.md), [lisp.md](lisp.md) |
| `tools/xcc` | C source to the C bitcode of `src/isa/cbc`, so that a test builds its program with no toolchain for the guest; built with `-DXSPE_BUILD_XCC=ON` | [tools/xcc/README.md](../tools/xcc/README.md), [src/isa/cbc/README.md](../src/isa/cbc/README.md) |
| `tools/cbcaot` | an image `xcc --native --exe` made, ahead of time: every block through the recompiler's cbc pair (`src/rec/aot.lisp`) into an ELF object, which links with its runtime (`libcbcaot_rt.a`) into a binary of its own; built with `-DXSPE_BUILD_XCC=ON`, on x86-64 with the unix resolute; `cbcaot_a64`, the same with the A64 host's recompiler (the cbc guest layer, `src/isel/guest-cbc.lisp`), writes AArch64 executables for Linux and Android, its runtime built by `XSPE_XCC_A64_CC` | [tools/xcc/README.md](../tools/xcc/README.md#ahead-of-time) |

## Generators: an ISA from its specification

Each reads a specification, a manual or a machine-readable table whose
licence allows it, and writes Lisp forms the ISA's own macros read
([isa.md](isa.md), "Generating from a specification";
[processors.md](processors.md) lists the sources not read yet).

| Tool | Reads | Writes | Document |
|---|---|---|---|
| `tools/isagen` | each generator's input, as its `--set` settings give it (`tools/isagen/sources.cmake`); one Lisp file a generator, run by `ctil --eval`, with ECL as its oracle | the committed gen files the rows below name; the test `<name>_regen` requires them identical | [tools/isagen/README.md](../tools/isagen/README.md) |
| `tools/sdmgen` | the Intel SDM, Volume 2, as `pdftotext -layout` gives it, with the overrides of `sdm/` and `sdm32/` | `src/isa/x86/gen` (64-bit mode), `src/isa/x86/ia32/gen` (`--mode 32`); each row it does not read goes to `unread.lisp` with why | [src/isa/x86/README.md](../src/isa/x86/README.md), [norm.md](norm.md) |
| `tools/isagen/t210gen.lisp` | the Tegra X1 TRM as `pdftotext -layout` gives it (not in git) | a block's reset values and writable bits from its register chapters: `src/dev/soc/tegra/gen/xusb.lisp` (`xusb`: 22.16.7-22.16.15) | [src/dev/soc/tegra/xusb.lisp](../src/dev/soc/tegra/xusb.lisp) |
| `tools/sailscaf` | the Sail of an ISA (ScarletNX's for A64 and the Switch's GPUs, sail-arm's for AArch32) and a decode file | the encodings (`gen/enc.lisp`) and the stubs a person writes the semantics from (`gen/stubs.lisp`, not loaded) of `src/isa/arm/a64`, `a32`, `sm53` and `sm86` | [a64-from-sail.md](a64-from-sail.md), [a32-from-sail.md](a32-from-sail.md) |
| `tools/isagen/rv64.lisp` | riscv-opcodes | `src/isa/rv64/gen` | [isa.md](isa.md), [src/isa/rv64/README.md](../src/isa/rv64/README.md) |
| `tools/isagen/mips.lisp` | GNU binutils' `opcodes/mips-opc.c` | `src/isa/mips/gen/opcodes.lisp` | [src/isa/mips/README.md](../src/isa/mips/README.md) |
| `tools/isagen/agx.lisp` | the Mesa fork with the Asahi driver ([MESAAGX]): `src/asahi/isa/AGX2.xml` and `src/asahi/genxml/cmdbuf.xml`; built only with `-DXSPE_AGX_MESA_SRC` | `src/isa/agx/gen` (the shader ISA and the command structures) | [src/isa/agx/README.md](../src/isa/agx/README.md) |
| `tools/isagen/vfpu.lisp` | PPSSPP's fitted tables of the VFPU's functions | `src/isa/mips/gen/vfputab.lisp` | [src/isa/mips/README.md](../src/isa/mips/README.md) |
| `tools/isagen/ppc.lisp` | GNU binutils' `opcodes/ppc-opc.c`: the Gekko's paired singles | `src/isa/ppc/gen/ps.lisp` | [src/isa/ppc/README.md](../src/isa/ppc/README.md) |
| `tools/isagen/m68k.lisp` | GNU binutils' `opcodes/m68k-opc.c` | `src/isa/m68k/gen` | [src/isa/m68k/README.md](../src/isa/m68k/README.md) |
| `tools/isagen/sh.lisp` | GNU binutils' `opcodes/sh-opc.h` | `src/isa/sh/gen` | [src/isa/sh/README.md](../src/isa/sh/README.md) |
| `tools/isagen/h8300.lisp` | GNU binutils' `include/opcode/h8300.h` | `src/isa/h8300/gen` | [src/isa/h8300/README.md](../src/isa/h8300/README.md) |
| `tools/isagen/ns32k.lisp` | GNU binutils' `include/opcode/ns32k.h` | `src/isa/ns32k/gen` | [src/isa/ns32k/README.md](../src/isa/ns32k/README.md) |
| `tools/isagen/amd29k.lisp` | GNU binutils 2.15's `include/opcode/a29k.h` | `src/isa/amd29k/gen` | [src/isa/amd29k/README.md](../src/isa/amd29k/README.md) |
| `tools/isagen/pdp11.lisp` | GNU binutils' `opcodes/pdp11-opc.c` | `src/isa/pdp11/gen` | [src/isa/pdp11/README.md](../src/isa/pdp11/README.md) |
| `tools/isagen/vax.lisp` | GNU binutils' `include/opcode/vax.h` | `src/isa/vax/gen` | [src/isa/vax/README.md](../src/isa/vax/README.md) |
| `tools/isagen/alpha.lisp` | GNU binutils' `opcodes/alpha-opc.c` | `src/isa/alpha/gen` | [src/isa/alpha/README.md](../src/isa/alpha/README.md) |
| `tools/isagen/ia64.lisp` | GNU binutils' `opcodes/ia64-opc-*.c` and `bfd/cpu-ia64-opc.c` | `src/isa/ia64/gen` | [src/isa/ia64/README.md](../src/isa/ia64/README.md) |
| `tools/isagen/s390.lisp` | GNU binutils' `opcodes/s390-opc.txt` and `opcodes/s390-opc.c` | `src/isa/s390/gen` | [src/isa/s390/README.md](../src/isa/s390/README.md) |
| `tools/isagen/csky.lisp` | GNU binutils' `include/opcode/csky.h` and `opcodes/csky-opc.h` | `src/isa/csky/gen` | [src/isa/csky/README.md](../src/isa/csky/README.md) |
| `tools/isagen/c6x.lisp` | GNU binutils' `include/opcode/tic6x*.h` | `src/isa/c6x/gen` | [src/isa/c6x/README.md](../src/isa/c6x/README.md) |
| `tools/isagen/nios2.lisp` | GNU binutils 2.43.1 `opcodes/nios2-opc.c` and `include/opcode/nios2*.h` | `src/isa/nios2/gen` | [src/isa/nios2/README.md](../src/isa/nios2/README.md) |
| `tools/isagen/hexagon.lisp` | QEMU's `target/hexagon` (`imported/*.def`, `*.idef`, `tag_rev_info.c.inc`, `attribs_def.h.inc`) | `src/isa/hexagon/gen` | [src/isa/hexagon/README.md](../src/isa/hexagon/README.md) |
| `tools/isagen/hppa.lisp` | QEMU's `target/hppa/insns.decode` | `src/isa/hppa/gen/opcodes.lisp` | [src/isa/hppa/README.md](../src/isa/hppa/README.md) |
| `tools/isagen/rx.lisp` | QEMU's `target/rx/insns.decode` | `src/isa/rx/gen/opcodes.lisp` | [src/isa/rx/README.md](../src/isa/rx/README.md) |
| `tools/isagen/tricore.lisp` | QEMU's `target/tricore` (`tricore-opcodes.h`, `csfr.h.inc`) | `src/isa/tricore/gen` | [src/isa/tricore/README.md](../src/isa/tricore/README.md) |
| `tools/isagen/xtensa.lisp` | QEMU's `target/xtensa/core-*/xtensa-modules.c.inc` and `core-isa.h` | `src/isa/xtensa/gen/opcodes.lisp` | [src/isa/xtensa/README.md](../src/isa/xtensa/README.md) |
| `tools/isagen/gbsm83.lisp` | gbdev's gb-opcodes (`Opcodes.json`) | `src/isa/gbsm83/gen` | [src/isa/gbsm83/README.md](../src/isa/gbsm83/README.md) |
| `tools/isagen/gcdsp.lisp` | the LaTeX source of the GameCube DSP's user's manual, for its facts | `src/isa/gcdsp/gen` | [src/isa/gcdsp/README.md](../src/isa/gcdsp/README.md) |
| `tools/isagen/spirv.lisp` | SPIRV-Headers' JSON grammar | `src/isa/spirv/gen` | [src/isa/spirv/README.md](../src/isa/spirv/README.md) |
| `tools/isagen/vk.lisp` | the Vulkan registry, `vk.xml` | `src/isa/vk/gen` | [src/isa/vk/README.md](../src/isa/vk/README.md), [texfmt.md](texfmt.md) |
| `tools/isagen/dx12.lisp` | Microsoft's DirectX-Headers IDLs | `src/isa/dx12/gen` | [src/isa/dx12/README.md](../src/isa/dx12/README.md) |
| `tools/mtlgen` | Apple's Metal framework headers | `src/isa/mtl/gen` | [src/isa/mtl/README.md](../src/isa/mtl/README.md) |
| `tools/gcngen` | AMD's ISA reference guides, as `pdftotext -layout` gives them, and the machine-readable RDNA specification | `src/isa/gcn/gen`, `src/isa/rdna/gen` | [src/isa/gcn/README.md](../src/isa/gcn/README.md), [src/isa/rdna/README.md](../src/isa/rdna/README.md) |
| `tools/isagen/r700.lisp` | AMD's R700-family ISA guide | `src/isa/r700/gen` | [src/isa/r700/README.md](../src/isa/r700/README.md) |
| `tools/isagen/adreno.lisp` | Mesa's freedreno XML: the register database and the shader ISA ir3 | `src/isa/adreno/gen` | [src/isa/adreno/README.md](../src/isa/adreno/README.md) |
| `tools/isagen/i915.lisp` | Mesa's genxml and its EU encodings (`src/intel/genxml`, `src/intel/compiler/gen`) | `src/isa/i915/gen` | [src/isa/i915/README.md](../src/isa/i915/README.md) |
| `tools/isagen/mali.lisp` | Mesa's panfrost genxml and Arm's Valhall ISA XML (`src/panfrost/genxml`, `src/panfrost/compiler/kraid`) | `src/isa/mali/gen` | [src/isa/mali/README.md](../src/isa/mali/README.md) |
| `tools/isagen/mx.lisp` | NVIDIA's open-gpu-doc class headers | `src/dev/gpu/nvgpu/gen` (the class methods, the formats, the GMMU, the compute launch descriptor) | [src/dev/gpu/nvgpu/README.md](../src/dev/gpu/nvgpu/README.md) |
| `tools/isagen/mme2.lisp` | Mesa's description of the Turing macro unit | `src/isa/nvmme/gen` | [src/isa/nvmme/README.md](../src/isa/nvmme/README.md) |
| `tools/isagen/voodoo.lisp` | 3dfx's specifications of the Voodoo Graphics and the Voodoo2 | `src/isa/voodoo/gen` | [src/isa/voodoo/README.md](../src/isa/voodoo/README.md) |

## Generators: a system's tables from another project

A table made from another project's sources is committed as the ISAs'
generated files are ([design.md](design.md), "Tables of another
project").

| Tool | Reads | Writes | Document |
|---|---|---|---|
| `tools/isagen/svcgen.lisp` | ScarletNX's `hos.svc` | the Switch's SVCs, `src/os/horizon/gen/svc.lisp` | [src/os/horizon/kernel/README.md](../src/os/horizon/kernel/README.md) |
| `tools/ipclist` | the Lisp files of src/os/horizon (no Lisp run) | Horizon's IPC interfaces and commands as JSON, or their raw sizes (`--sizes`, the test `horizon_ipclist`) | [src/os/horizon/ipc/README.md](../src/os/horizon/ipc/README.md) |
| `tools/isagen/vnidgen.lisp` | the `.hook` specifications of ScarletNX's Vita driver | the Vita's functions by NID, `src/sys/vita/gen/nid.lisp` | [src/sys/vita/README.md](../src/sys/vita/README.md) |
| `tools/isagen/psp.lisp` | pspsdk's `pspkerror.h`, for its facts | the PSP's kernel error codes, `src/sys/psp/gen/sce.lisp` | [refs.md](refs.md) |
| `tools/isagen/xkgen.lisp` | nxdk's `xboxkrnl.exe.def` | the Xbox kernel's exports by ordinal, `src/sys/xbox/kernel/gen/exports.lisp` | [src/sys/xbox/README.md](../src/sys/xbox/README.md) |
| `tools/isagen/agcdefs.lisp` | KytyPS5's `agcRegisterDefaults.inc` (its values, as data) and Mesa's `gfx103.json` (the registers' names by address) | libSceAgc's register-default tables, `src/sys/ps5/hle/agcregs.lisp` | [refs.md](refs.md) ([KYTYPS5], [MESAREGS]); its usage in `tools/isagen/agcdefs.lisp` |
| `tools/isagen/onidgen.lisp` | AnyPS5's `core/libs/prx` headers and KytyPS5's `LIB_NAME`/`LIB_FUNC` tables (names, NIDs, library names only) | the Orbis libraries' functions by NID, `src/os/orbis/gen/nids.lisp` (no build loads it: the universe the HLE is counted against) | [refs.md](refs.md) ([ANYPS5], [KYTYPS5]); `cmake/orbis.cmake` |
| `tools/isagen/p3fngen.lisp` | RPCS3's module registrations and LV2 system call table (names and numbers only) | the PS3's PRX functions by module and LV2's named system calls, `src/sys/ps3/gen/funcs.lisp` (no kit loads it: the universe the HLE is counted against, and the names `tools/lv2` numbers) | [refs.md](refs.md) ([RPCS3]); `cmake/ps3.cmake` |
| `tools/winspec` | Wine's `.spec` files | Windows DLL export stubs, one Lisp file a DLL under `src/os/win32/dll` | `cmake/win32.cmake`; `tools/winspec/winspec.py` |
| `tools/dexpar` | Java sources (ScarletNX's Android framework, `src/android/framework`), read by the JDK's own parser (`jsrc.java`) | each class, field and method, each method's body in the Dalvik instructions that run it (`dex-iget`, `dex-invoke-virtual`, `dex-new-instance`, ...), one Lisp file a top-level library under `src/os/android/java` (`android.*` one a second package), in the short forms of `src/os/android/defjava.lisp`; the methods the sources only call and the native ones as `:todo` stubs | [refs.md](refs.md) ([SCARLETNX-ANDROID], [DEXFMT], [DEX039]); `tools/dexpar/jsrc.java` (the test `android_jsrc`); `shapes.py` counts the shapes of its output, `same.py` compares two outputs form for form |
| `tools/xgdkgen` | Blackwall's console DLL export headers (one-time import, not pinned) | `src/os/xbox/gen/exports.lisp` | [refs.md](refs.md); `tools/xgdkgen/xgdkgen.py` |
| `tools/isagen/keypad.lisp`, `tools/isagen/set1.lisp` | `src/lib/hidkeys.lisp` and `src/lib/hidpc.lisp` (through `ctil --eval`) | committed C lookup tables for the HID back ends (`hidkeypad.h`, `hidset1.h`) | [hid.md](hid.md) |
| `tools/isagen/mfmt.lisp`, `tools/isagen/mfx.lisp` | `src/lib/mediafmt` and `src/isa/i915` (through `ctil --eval` at build time) | build-time C parsers (`mfmt.h`) and i915 MFX command tables (`mfxcmd.h`), never committed | [media.md](media.md) |

## Costs and measurements

| Tool | What it does | Document |
|---|---|---|
| `tools/costgen` | ucas's cost models as xspe's Lisp cost tables: the x86-64 microarchitectures (compiled together with ucas's `src/x86data.c`) into `src/isa/x86/cost`, the GPU models into `src/isa/spirv/cost`, the generic models into `src/core/cost` | [cost.md](cost.md) |
| `tools/isagen/costmean.lisp` | derives the generic GPU cost model of each API family from the committed GPU cost models under `src/isa/spirv/cost` (the tests `cost_mean_<family>_regen` check them) | [cost.md](cost.md), [build-models.md](build-models.md) |
| `tools/isameas` | a CPU cost model measured on a core (x86-64, A64; `tools/x86meas` before): the latency and the reciprocal throughput of each cost class, from the description's own forms and encodings, on a base model's rows; an OS-neutral `bench.c` of kernels that `harness.c` (POSIX) or Amberlith's cost probe runs (target `isameas`, tests `isameas_x86` and `isameas_a64`) | [tools/isameas/README.md](../tools/isameas/README.md), [cost.md](cost.md) |
| `tools/vkcost` | the GPU and CPU price of Vulkan commands on one machine, measured on the card, for the Vulkan rows of a GPU cost model; a standalone program, nothing of xspe linked in; the runs kept are under `tools/vkcost/results` | [tools/vkcost/README.md](../tools/vkcost/README.md), [tools/vkcost/results/README.md](../tools/vkcost/results/README.md), [cost.md](cost.md) |
| `tools/placecal` | measures, on the machine it runs on, the constants by which `src/rec/place.lisp` chooses the CPU or the GPU for an SPU program: the CPU's units for a GPU unit, a dispatch's fixed cost, a local store window's round trip | [rec.md](rec.md), "Where a program runs" |
| `tools/risc86` | offline AMD Zen microcode ROM / OpQuad listing analyzer (`rom_decomp.py`): decodes dumped 64-bit RISC86 OpQuads into declarative `defx86decomp` Lisp forms and `znver*` µop cost reports (no vendor ROMs committed) | [src/isa/risc86/README.md](../src/isa/risc86/README.md) |
| `tools/prof` | cross-console and cross-GPU profiling and debug CLI suite (`analyze_stats.py`, `profile_run.py`, `debug_inspect.py`): parses `prof:` `--stats` / `--log` output with A/B diffs, runs interleaved A/B/B/A kit benchmarks across GPU backends, and inspects ELFs, watch traces, and NVN/Horizon coverage | [tools/prof/README.md](../tools/prof/README.md) |

## Fonts and codec tables

| Tool | What it does | Document |
|---|---|---|
| `tools/plfont` | the stand-ins of Horizon's shared fonts as a C file of byte arrays, made at build time from the font files the configure step finds, which never go into git (`cmake/plfont.cmake`) | [run.md](run.md), "The Switch's shared fonts" |
| `tools/isagen/ctrfont.lisp` | the 3DS's shared font stand-in as a file, from the pinned package the configure step fetches (`cmake/ctr.cmake`) | [design.md](design.md), "Dependencies"; [refs.md](refs.md) |
| `tools/isagen/opusgen.lisp` | the Opus decoder's tables, `src/lib/opus/gen`, read from the source of RFC 6716's Appendix A | [src/lib/opus/README.md](../src/lib/opus/README.md) |

## Around a run

| Tool | What it does | Document |
|---|---|---|
| `tools/android` | `apk.sh`: packages a non-rooted Android `NativeActivity` kit library (`lib<kit>.so`) into a signed APK with `aapt2` and `apksigner` | [android.md](android.md), "App" |
| `tools/dist` | `dist.sh` and its CMake/make helpers: packages release archives of the `xmb` GUI (`tools/gui`, with `libgit2` auto-clone/update of `src/`) together with `xcc` for each platform (bundling `src/` by default only for `dos-*`, or with `-S`) | `tools/dist/dist.sh`, [tools/gui/README.md](../tools/gui/README.md) |
| `tools/lv2` | what a kit for the PS3's GameOS needs at build time (a build with `XSPE_PLATFORM=lv2`): LV2's syscall numbers and the firmware functions' NIDs as a C header, from `src/sys/ps3` (`lv2nums.lisp`), and the import table and stubs of the firmware modules' functions that the lv2 resolute declares (`lv2imp.lisp`); and the packer of a program as a debug SELF or a package, with no key (`lv2pack.py`) | [ps3-host.md](ps3-host.md) |
| `tools/dosload` | `XSPE.COM`, the loader that runs a 32-bit xspe program on MS-DOS (a build with `XSPE_PLATFORM=dos`), and the scripts that run and time one on an emulated PC | [tools/dosload/README.md](../tools/dosload/README.md), [run.md](run.md), "MS-DOS" |
| `tools/wlprobe` | configure-time probe of the running Wayland compositor and dma-buf devices (`XSPE_WINDOW_MODEL=native`), printing `:needs` facts for `wayland_raw` | [window.md](window.md), [build-models.md](build-models.md) |
| `tools/x11probe` | configure-time probe of the target X server (`XSPE_WINDOW_MODEL=native`), writing `x11facts.h` for the X11 window back ends | [window.md](window.md), [build-models.md](build-models.md) |
| `tools/emummc` | a synthetic emuMMC for the Switch's `lle` mode, from a folder of a firmware's files and a keys file | [run.md](run.md), "A synthetic emuMMC" |
| `tools/acpi` | `acpidis`, `acpiasm` and `acpichk`: ACPI tables printed as ASL or as their Lisp form, made from that form or from ASL (as `iasl -oa` makes them), and checked (checksums, lengths, pointers); a machine's table set and its loader script | [tools/acpi/README.md](../tools/acpi/README.md), [src/lib/acpi/README.md](../src/lib/acpi/README.md) |
| `tools/fdt` | `xdtc`, `xfdtdump`, `xfdtget` and `xfdtput`: devicetree source and blobs compiled, decompiled, dumped, read and written as dtc 1.7.1's tools do, lowered from `src/lib/fdt`; built with `-DXSPE_BUILD_FDT=ON`, on unix | [tools/fdt/README.md](../tools/fdt/README.md) |
| `tools/gui` | the kit builder: a window (plain X11 in Motif's style, or the VGA on MS-DOS) or a command line that runs the tree's own CMake files with a reader of its own and builds `kit.<console>.<model>.<mode>` with the system's `cc`, no CMake; its tabs also show a console's parts and board, its Lisp files, and the host code a kit makes of guest assembly (Compiler Explorer) | [tools/gui/README.md](../tools/gui/README.md) |
| `tools/x86use` | `unread-forms-used.py BINARY` names each x86 form an x86-64 program's code uses that `src/isa/x86` leaves unread, from its disassembly (objdump's, in Intel syntax): the form, how often, its first address and why it is unread, so that the forms a guest program needs next are known before it runs; its test beside it | [unread-forms-used.py](../tools/x86use/unread-forms-used.py) |

## The checks of the tree

| Tool | What it does | Document |
|---|---|---|
| `tools/ci` | `check-docs.py` holds the documentation to the checkout (`--docs-only` for links, paths, indexes, front page, processors and tools); `check-sys.py` enforces keeping host GPU/CPU backend specifics out of `src/sys/`; `check-arch-boundary.py` keeps ISA packages out of `src/core/` and machines and guest x host GPU pairs out of `src/present/`; `check-reads.py` puts every Lisp file of `src`, `tools` and `cmake` through `ctil`'s reader; `check-machines.py` does that first, then loads and lowers representative machines with a built `ctil`, some with their recompilers and a few sampled plans (`+rec`), lists what no case loads with `--unloaded`, and with `--names` says the names that their functions call and nobody defines (what is right all the same is in `undefined-names-ok.txt`); `kit-c-compare.py` makes a kit's C from two commits with a built `ctil` and says whether it is the same but for the places of the forms, which is the test of a change that only moves files; `check-placement.py` runs the fast static placement gate (architecture-neutral `src/core/`, thin-only `src/isel/` ceilings, and arch-free `defun` placement in `--base` diff mode); `check-pr-contract.py` enforces the pull request sign-off contract in `.github/PULL_REQUEST_TEMPLATE.md` (wired into `.github/workflows/pr-contract.yml`); `check-hostisa-boundary.py` rejects duplicate guest API command descriptions in `src/hostisa/` (wired into `.github/workflows/ci-sync.yml`); `check-hosts.py` refuses a host function that has both a Lisp body in a host layer and a C function in one kit (wired there too); `todo-sync.py` cross-checks `docs/todo.md`, `docs/todo/*.md` and `docs/todo/archive.md` links against GitHub or Forgejo (`git.scarletnx.dev`) issues, wired into `.github/workflows/ci-sync.yml` (fast PR/push check); `suite-set.py` chooses the tests a change needs in continuous integration; `affected-tests.py` names the tests of a configured tree that a commit range reaches; `run-tests.py` builds and runs the tests a range, a name, a regex or a label selects, and no others; `ctest-scope.py` stops a ctest run that names no tests; each has its own test beside it | [tests.md](tests.md), "The documentation's check", "The sys/ boundary check", "The host functions check", "A kit's C before and after a change", "Continuous integration", "Running tests" and "The tests a change reaches"; [todo.md](todo.md) |

Standalone top-level scripts under `tools/`:

* [tools/isa-sweep.py](../tools/isa-sweep.py) (tested by [tools/test-isa-sweep.py](../tools/test-isa-sweep.py), ctest `isa_sweep_unit`): discovers all ISAs under `src/isa/` (including unified sub-ISAs), runs live `(guest -> host)` pairings through `ctil` and `src/isel/autopair.lisp` (with automatic `insn-host` fallback and per-instruction search-cache memoization checks), supports `--list`, `--dry-run`, `--unordered`, `--shard K/N`, `--jobs J`, and `--resume STATE.jsonl`, and writes coverage %, missing-feature clusters, refusal histograms, and memoize-failure tables (`--summary`, `--markdown`, `--json`, `--report-only`).

## The projects beside xspe

xspe uses three projects of the same organisation. Each has its own
repository and its own documents; this is what xspe takes from each and
where xspe's side of it is written.

| Project | What it is | What xspe takes from it | xspe's side |
|---|---|---|---|
| ucas (`scarletnx/ucas`) | a computer algebra system for programmers, with cost models of CPUs and GPUs that it measures | the cost models of the host ISAs, through `tools/costgen`; the preprocessor and the parser of `tools/xcc` | [cost.md](cost.md), [tools/xcc/README.md](../tools/xcc/README.md), [refs.md](refs.md) |
| Amberlith (`scarletnx/amberlith`) | a test suite for consoles and their emulators, one engine built for each machine, whose every case works out the answer it expects | one pinned release, run on each machine that has a build of it, its report compared with a golden file | [tests.md](tests.md), "Discs: Amberlith"; [processors.md](processors.md), "What Amberlith already runs on" |
| ScarletNX (`scarletnx/ScarletNX`) | a static recompiler for the Switch with a translation layer of its system | its Sail of A64 and of the Switch's GPUs (`tools/sailscaf`), and its tables of the Switch's SVCs, IPC interfaces and hooks, and of the Vita's functions | [a64-from-sail.md](a64-from-sail.md), [a32-from-sail.md](a32-from-sail.md), [design.md](design.md), "Tables of another project" |
