# Tests

## Index

* [Game content](#game-content)
* [Running tests](#running-tests)
* [Golden tests](#golden-tests)
  * [Accepting new output](#accepting-new-output)
  * [The run cache and ccache](#the-run-cache-and-ccache)
* [The ECL oracle](#the-ecl-oracle)
* [The lowered tests on a big-endian computer](#the-lowered-tests-on-a-big-endian-computer)
* [Other tests](#other-tests)
* [Who can test on what](#who-can-test-on-what)
* [Discs: Amberlith](#discs-amberlith)
* [Game runs](#game-runs)
* [A round on GitHub's machines is a part of the tests](#a-round-on-githubs-machines-is-a-part-of-the-tests)
* [Continuous integration](#continuous-integration)
* [The tests a change reaches](#the-tests-a-change-reaches)
* [The run cache's check](#the-run-caches-check)
* [The documentation's check](#the-documentations-check)
* [The sys/ boundary check](#the-sys-boundary-check)
* [The core/ and present/ boundary check](#the-core-and-present-boundary-check)
* [The host functions check](#the-host-functions-check)
* [The src/hostisa/ boundary check](#the-srchostisa-boundary-check)
* [A kit's C before and after a change](#a-kits-c-before-and-after-a-change)

The tests are configured only in a tree given `-DXSPE_ENABLE_TESTING=ON`: a new tree takes OFF, so a
user's build makes no test target and registers no test (configure says so once). A tree configured before
the option existed keeps its tests (ON), and says why. A run names the tests it runs ([Running
tests](#running-tests)); nothing needs ECL. `tests/`
mirrors `src/`: `tests/isa/<isa>`, `tests/sys/ps3/{lv2,loader,auto}`,
`tests/isel`, `tests/rec`, `tests/present`, `tests/core`; `tests/lower`
lowers the areas to C, `tests/reader`, `tests/eval` and `tests/reject`
check ctil itself. Each area directory has a `tests.cmake` that
`tests/CMakeLists.txt` includes.

## Game content

Nothing of a game or of a console's firmware is committed (docs/design.md,
"Game content"): no executables, shader or microcode programs, textures,
audio, disc sectors or BIOS images, and no listings, disassemblies or dumps
of them, whether in a test's source, a golden file or a fixture. The kit
cannot distribute them.

* No test needs a game. A game's run is a build target, `gamerun_<name>`,
  that takes its image from a cache variable (`XSPE_TEST_DISC`,
  `XSPE_TEST_PS1_CUE`, ...) and is not registered when it is absent; a
  test's own input is a program of ours, or a test program such as
  Amberlith or the N64 test ROMs.
* Golden files of such tests hold only what the kit computed: frame and
  state hashes, counts, timings, the names of HLE functions called. Pad
  scripts are ours and may be committed.
* Test programs are written for the test (assembled from the description,
  or generated at random), never taken from a game. A program dumped from
  a game to reproduce a bug stays outside the tree (a local directory or
  the build tree), and the committed test reproduces the behaviour with a
  program of its own.

## Running tests

`tools/ci/run-tests.py` builds and runs the tests a selection names, and no others. It is Python 3 and calls
cmake, ctest, ninja and git with no shell, so it is the same command on Linux, the BSDs, macOS and Windows:

```sh
tools/ci/run-tests.py --build build origin/main..HEAD     # the tests the change reaches (affected-tests.py)
tools/ci/run-tests.py --build build -R '^isel_spua64$'    # by name (ctest -R)
tools/ci/run-tests.py --build build -L golden             # by label (ctest -L)
tools/ci/run-tests.py --build build vk_bans isel_tile     # these tests
tools/ci/run-tests.py --build build --accept -R '^isel_'  # write their goldens, then check them
```

* A selection is required: there is no form that runs the whole suite.
* It builds only the targets the selected tests read (the map of [The tests a change
  reaches](#the-tests-a-change-reaches)); a test whose read it cannot place builds the whole tree, and says so.
* It refuses a tree whose ctil run cache or plan-search cache is the tree's own: a test that runs ctil again on
  inputs another tree has run already costs minutes. Configure with `-C cmake/dev-cache.cmake`, or give
  `--local-cache`.
* `--accept` configures `-DXSPE_ACCEPT=ON`, runs the selection, configures back to `OFF` (also when the run stops),
  lists the files the run wrote, and runs the selection again as the check. A selected test whose command passes
  no `-DACCEPT=ON` (`xspe_golden_args`, read by `tests/golden.cmake`) cannot write a golden: each is named in a
  line of its own.
* A test with `RUN_SERIAL` (the GPU's: ctest runs each alone and leaves the other CPUs idle) gets a ctest of its
  own, side by side beside the ctest of the others, all within one budget of `-j` (half of it for the
  `RUN_SERIAL` tests when there are both kinds). The setups of the fixtures they require run once, first, and each
  `RUN_SERIAL` ctest skips them (`-FS`); each ctest writes its own JUnit file under
  `<build>/Testing/run-tests/`, so no run reads another's results. A `RUN_SERIAL` test whose fixture's setup did
  not pass is not run, as ctest does not run it when it runs the setup itself.
* A fixture whose setup did not pass is said once, as the cause: `fixture X failed (its setup S did not pass): N
  test(s) not run because of it: ...`, followed through a fixture whose own setup needs it. Each of those tests
  counts as one that did not pass, never as a pass, and the count line names only the tests that failed
  themselves. A skipped test (`SKIP_RETURN_CODE`, `SKIP_REGULAR_EXPRESSION`, `DISABLED`) is named as skipped, and
  counts as neither.
* SIGTERM stops it as an interrupt does: `--accept` still configures the tree back to `OFF`.
* `--dry-run` says the tests and targets and stops; `--wrap CMD` runs each build and ctest under CMD; `-j` and
  `--timeout` go to the build and ctest. Without `-j` and with `CMAKE_BUILD_PARALLEL_LEVEL` set, neither the build
  nor ctest gets a job count from run-tests: `cmake --build` reads that variable and ctest its own,
  `CTEST_PARALLEL_LEVEL` (unset, one test at a time), and its value is the budget of the `RUN_SERIAL` split. With it
  unset, the CPUs.

Exit 0 when each selected test passed, 1 when one did not, 2 when refused. `ci_run_tests` runs it on a
throwaway project.

A ctest run names its tests. Every test requires the fixture `xspe_ctest_scope`, whose setup
(`tools/ci/ctest-scope.py`, `cmake/ctestscope.cmake`) reads the command line of the ctest that started it. With no
`-R`, `-L`, `-I`, `--tests-from-file` or `--rerun-failed` it fails, and ctest runs no test. To run every test on
purpose, name them all: `ctest -R .`. For agents, `.claude/hooks/guard.py` also stops a ctest with no selection or
with `-R .`, and `make test`, `ninja test` and `--target test`. The gate fixture writes nothing a test reads, so
`affected-tests.py` leaves it out of what the tests that require it read. `ci_ctest_scope` tests the command lines
and a throwaway project.

## Golden tests

Most tests run ctil and compare what comes out with a checked-in file
(`tests/goldcmp.cmake`). Before the comparison the build tree becomes
`<bin>` and the source tree `<src>`, so the files do not depend on where
the checkout lives. A mismatch leaves the output in
`build/tests/golden/<file>.got` and prints the `diff -u` to run.

A plan golden file (`isel_*.out`, `rec_*.out`) is one-sided: `tools/ci/goldplan.py` reads each moved line as a
priced plan record (`name [price]`, `...: cost N`, `name=price`, `bytes addr N hash`), a variant of one (its write
and guard), a proof's status, a list of what has no plan (`with a plan:`, `not covered:`, `not native:`) or a count
of plans, proofs or a recompiler's native instructions. The test fails on a lost plan, variant or proof, a dearer plan or variant, a refuted proof
(a claim marked `(false` or `(not proved` is expected to be refuted), a changed exit status, a new `timed out`
line (machine-local: run it again on an unloaded machine) or a moved line goldplan cannot read. When every moved
line is the same price, cheaper or gained, it passes, prints the improvements and keeps the `.got` to accept:
a golden file holds the best plans known, so a loss stays red until it is fixed. With no `python3` such a file is
compared exactly, and the failure says so. Every other golden file is compared exactly. `ci_goldplan` checks both
ways on fake golden pairs.

* **ctil's own checks** (`ctil_golden`): `tests/reader/*.lisp` through
  `ctil --read`, `tests/eval/*.lisp` through `ctil --eval`, and
  `tests/reject/*.lisp` (after `src/core`) through `ctil --emit`. Each
  `.out` beside its input holds stdout, then stderr, then the exit status
  as `[exit N]`. `basic.lisp` and `package.lisp` cover what ctil accepts;
  the `err_*.lisp` files and `tests/reject/` what it rejects, with the
  message and status it gives (an unsupported form, FLET or a special
  binding in lowered code, a declaration's type, an undefined function at
  lowering...). A new `err_*.lisp` or `reject/*.lisp` is picked up by the
  next configure.
* **Evaluation tests** (`xspe_eval_test(name files...)`, with
  `${XSPE_CORE}` or `${XSPE_LISP}` first): description files and a test
  file through `ctil --eval`, against `tests/golden/<name>.out` (output and
  exit status). The test files check themselves where they can (an error
  shows as `[exit 1]`) and print what they computed.
* **Lowering tests** (`xspe_lower_test(name files...)`, `tests/lowcmp.cmake`):
  `ctil --emit`, the C compiled with `-Wall -Wextra -Werror` against the
  unix resolute and run; it must exit 0, and its stdout and stderr must be
  `tests/golden/lower_<name>.out`. `rec_diff`, `lower_x86` and `vk_trace`
  (the emitter against a trace resolute) are the same kind. The C prefix is
  the build's `XSPE_PREFIX` (`tests/prefix.cmake`).
* `spirv_module_val` compares the module `tests/isa/spirv/module.lisp`
  writes with `tests/golden/spirv_module_val.spv` and runs `spirv-val` on it.

All golden tests carry the label `golden`.
A test that takes minutes on the build machine also carries the label
`slow` (`set_property(TEST name APPEND PROPERTY LABELS slow)`), so that a
quick run can leave it out: `ctest -LE slow`. Today: `voodoo_combine`
(the combine matcher's search and proofs, about 9 minutes).
A test that reads what a build target makes through a folder, not a file
on its command line, names that target with the label `build:<target>`;
`tools/ci/run-tests.py` builds it before the test runs, and
`tools/ci/affected-tests.py` counts its sources as the test's. Today: the GPU
tests that link the resolute objects of `tests/present/resolute.cmake`
(`build:xspe_vk_resolute`, `build:xspe_vk_resolute_pinned`).

### Accepting new output

```sh
cmake -B build -DXSPE_ACCEPT=ON && ctest --test-dir build -L golden -j3
cmake -B build -DXSPE_ACCEPT=OFF
git diff tests/          # review every change before committing it
```

With `XSPE_ACCEPT=ON` the golden tests write their files instead of
comparing (`-R <name>` limits it to some). A lowered program that fails to
compile or exits non-zero still fails. The files in `tests/golden/` hold
the output of the default build selection (`XSPE_PPC_MODEL`,
`XSPE_COST_CPU`, `XSPE_COST_GPU`, ...); a build that selects other models
sets `-DXSPE_GOLDEN_DIR=<dir>` and accepts its own there.

### The run cache and ccache

Every test that runs ctil keeps its runs in ctil's run cache (`XSPE_CTIL_CACHE`, [ctil.md](ctil.md#the-run-cache)),
and compiles the C ctil emits through the build's launcher (`XSPE_CCACHE`): a run on the same inputs takes what
the last one gave, a compilation of the same bytes takes its object.

* A test that runs ctil itself puts `${xspe_ctil_cache_args}` after the mode (`ctil --eval`, `ctil --emit <file>`).
* A test whose script runs ctil gives it `${xspe_test_caches}` (`-DRUN_CACHE`, `-DRUN_CACHE_MAX`,
  `-DCC_LAUNCHER`). The script includes `tests/caches.cmake`, puts `${ctil_cache_args}` after ctil's mode, builds
  its C with `xspe_cc_build` (each source compiled alone, which ccache can keep, then linked), and takes ctil's
  lines about the cache out of a stderr it compares (`xspe_runcache_quiet`). `tests/lowcmp.cmake` compiles in one
  command yet: a part's key holds the headers that command opened (`-H`).
* ctil keeps no run whose Lisp opens a file for writing. A test whose evaluation makes files (the SPIR-V
  modules of `tests/isel/usseval.cmake` and `rsxgpu.cmake`, the containers of the `*val.cmake` scripts) prints
  them instead (`tests/isel/fileout.lisp`: a line `#xspe-file NAME HEX` each), and its script writes them
  (`xspe_files_from_out`, `tests/fileout.c`), so the run is kept and the next one takes the same bytes.
* A test that runs ctil without the cache on purpose (it tests a cache, a profile or ctil's command line) gives
  `-DRUN_CACHE=OFF`.

`ci_ctil_cache` (`tools/ci/check-ctil-cache.py`) reads the build's tests from ctest and refuses one that runs
ctil with neither, a script given the cache that does not read it, and a script that compiles C with no
`-DCC_LAUNCHER`; `ci_check_ctil_cache` tests the check.

## The ECL oracle

ctil is meant to implement a subset of Common Lisp, and ECL is the
reference: where they differ, ctil is wrong. A golden file only records
what ctil printed when it was accepted, so after a change to ctil's
evaluator or to the CL semantics a description relies on, check against
ECL deliberately:

```sh
cmake -B build -DXSPE_ECL_ORACLE=ON && ctest --test-dir build -L oracle -j3
```

`XSPE_ECL_ORACLE` (default OFF; only then is `ecl` looked for) adds the
cross-checks, with the label `oracle`:

* `<name>_ecl` for every evaluation test (`tests/eclcmp.cmake`: ctil and
  ECL load the same files and must print the same) and `eval_*_ecl`;
* `lower_<name>_ecl`, `rec_diff_ecl` and `vk_trace_ecl`: the generated C
  against the files loaded in ECL (the test files end with `#-ctil (main)`
  so that ECL runs the entry);
* `spirv_module_val_ecl`: the module ECL writes against ctil's.

## The lowered tests on a big-endian computer

Every host xspe runs on daily is little-endian. `XSPE_BE_CC` (default empty), a C compiler for a big-endian
computer with its options, adds `<name>_be` for every lowered test, with the label `bigendian`: the same C compiled
by it, run under `XSPE_BE_RUN` and held to the same golden file. For PowerPC64 with nothing installed,
`tools/besys.sh` makes the C library from zig's package:

```sh
tools/besys.sh <zig-0.17.1>/zig <root>
cmake -B build "-DXSPE_BE_CC=clang;--target=powerpc64-linux-musl;--sysroot=<root>;-mcpu=970;-static;-fuse-ld=lld" \
    "-DXSPE_BE_RUN=qemu-ppc64;-cpu;970" && ctest --test-dir build -L bigendian -j3
```

## Other tests

* **Generated Lisp** (`src/isa/*/gen/`, and the cost models in `src/isa/*/cost/`,
  `cost_regen`, which also needs `-DXSPE_UCAS_DIR`) is checked against its generator when
  the inputs are available (`-DXSPE_REGEN=ON`, inputs from `cpmfile.json`;
  `CPM_SOURCE_CACHE` may point at an existing cache).
* **The Opus decoder's conformance** (`tests/lib/opus`, the label `opus`) needs the public inputs that
  `-DXSPE_OPUS_VECTORS=ON` fetches into the package cache (`cmake/opus.cmake`): [RFC6716]'s text, from which
  the configure extracts the Appendix A source and the tests build `opus_compare`, and the vectors of
  [RFC8251]. Without them those tests are not added; `opus_fixq` always runs.
* **The devicetree** (`tests/lib/fdt`, `ctest -R fdt`): the builder and the blob reader evaluated and lowered,
  and, with `-DXSPE_BUILD_FDT=ON` (the tools are not built by default), goldens of `xdtc`'s and `xfdtdump`'s
  output and of the sources it refuses; then, when dtc 1.7.1, fdtdump,
  fdtget and fdtput are in `/usr/local/bin` (not BSD's `/usr/bin/dtc`), the blobs byte for byte dtc's under its
  layout options, the answers of `xfdtget` and `xfdtput` theirs, and the trees `qemu-system-aarch64` and
  `qemu-system-riscv64` make for `-machine virt` (`dumpdtb`) read as dtc reads them. `-DXSPE_FDT_LINUX=` a Linux
  devicetree tree (FreeBSD's `/usr/src/sys/contrib/device-tree`) adds `fdt_linux`: every
  `XSPE_FDT_LINUX_STEP`-th arm64, riscv and arm board through cpp, compiled by both.
* **ctil's stages** (`ctil_stages_<engine>`, `tools/ctil/stages.cmake`): each engine lowered again by `ctil`
  must be the C `ctil2` lowered it to, byte for byte (the fixed point of a compiler that compiles itself;
  docs/ctil.md, "Engines"). `ctil1`'s C is not compared: it has no plan engine, so its independent loops'
  plans differ.
* `rec_bench` is a build target, not a test (`ninja rec_bench`): it prints the recompiler's speed against
  the interpreter's and fails when a loop recompiled ends in another state than interpreted ("DIFFER"),
  the check `rec_diff` makes on more programs; `rec_bench_differ` holds the target to that failure.
* `rocm_bench` is a build target too (`ninja rocm_bench`, its sizes in `-DXSPE_ROCM_BENCH_ARGS`): the same SM53
  programs (`tests/isel/sm53bench.lisp`) timed through ROCm (the RDNA translator's code objects) and through Vulkan
  (the SPIR-V translator's modules) on one AMD GPU, each runtime's own clock and the time to the end of the wait,
  in passes that alternate which runs first; every timed run's results must be the interpreter's. It writes every
  round to `bench.csv` and prints each program's p50 and p99 for both. `isel_sm53rdna_bench` runs it small.
* **Inputs git never holds** (a disc, a ROM, a suite's checkout) are named by a variable
  (`tests/input.cmake`): empty, what needs it is left out and configure says so; a path
  that does not exist stops configure, naming the variable and its value. Nothing is
  skipped at run time for a missing input.
* **Vulkan** (`vk_layout`, `vk_resolute`, `present_gpu`, `present_sdl3`, `present_vk_floor_refusal`)
  run where the headers, the library or a device are found. A GPU test
  whose pixels come from a float-to-UNORM8 conversion passes `-DUNORM_TOL=1`
  and `-DUNORM_LINES=<regex>` to `tests/present/gpu.cmake`: a line the regex
  names (a colour the test's shader or clear computes, and its copies) may
  differ by `+-1` per interior channel, which the run prints line by line;
  every other line, counts, buffer words, texels carried through and
  `00`/`FF` included, must match exactly (`present_unorm_check`). A test
  that samples a block-compressed format natively passes `-DTEXEL_TOL=N`
  (at most 8, the Khronos/D3D BC1–BC3 3% UNORM8 spec bound; 0 by default): each channel of each texel on its `format NN:`
  lines may be `N` off the exact decode, as the device's own decoder rounds
  the interpolated texels its way (`present_texbc_native`: 1 on lavapipe, 2 on
  RADV, 3/4/5 for BC1/BC2/BC3 on NVIDIA RTX 4090). The run prints how many it took; its golden holds the exact texels,
  so `ACCEPT` is refused there.
* **AIR and Metal** (`air_val`, `isel_airval`, `isel_airgpu`): the shared AIR validation
  harness and differential compute runner. Generators print emitted `.metallib`, case and input
  files as `#xspe-file` lines on every platform. Offline `val.cmake` checks the MTLB header,
  wrapper and metadata with `metal-readobj` or `metal-objdump` when one is found, and with
  `llvm-dis` when it and Python for inner bitcode extraction are found. On Apple with
  `XSPE_WITH_METAL=ON`, `air_val` loads libraries and builds pipeline states, `isel_airval`
  loads libraries and checks their entry-point types, and `isel_airgpu` runs the compute
  cases, all on the Metal device under `MTL_DEBUG_LAYER=1`. Elsewhere the offline checks
  still run.
* **Input** (`hid_win32_rawinput`, `hid_win32_xinput`, `hid_win32_xinput_dll` on Windows): tests Win32 rawinput
  alone, direct-linked `rawinput_xinput`, and dynamically loaded `rawinput_xinput_dll` XInput polling,
  button/stick/trigger mapping, slot 0 keyboard-as-pad merging, and per-slot `dwPacketNumber` timestamp
  updates (`tests/lib/hidwin32.c`, [docs/hid.md](hid.md)).
* **Recompiler IA-32 space** (`rec_spui386_space`): lowers `src/rec/spu.lisp` and `src/rec/space.lisp`
  via `ctil --emit` and checks the decoded IA-32 cdecl store-check sequence (`rec-space-store-check`) and
  declared-space operand encoding (`rec-x86-space`).
* **ROCm** (`rdna_hsa`, `rdna_sem_gpu`, `isel_sm53rdna_gpu`, `rdna_kit_gpu`): the ROCm host's kernels run through
  ROCm's HSA runtime (the hsa resolute, `tools/ctil/resolute/hsa`, which opens it with `dlopen`: under
  `tests/isel/hsarun.c`, and under a lowered kit in `rdna_kit_gpu`) from `-DXSPE_ROCM_DIR=<prefix>` (with
  `lib/libhsa-runtime64.so.1` and `include/hsa/hsa.h`; AMD's `hsa-rocr` and `hsa-rocr-dev` packages hold
  them), each a code object of our own for the agent's processor (`src/isa/rdna/elf.lisp`: no assembler,
  no linker). Without it, `/dev/kfd` or a GPU agent they print `SKIP:` and what is missing (configure says it once). No
  `HSA_OVERRIDE_GFX_VERSION` is needed: the kernels are made for the processor the agent names (gfx1031
  for an RX 6700 XT).
* **PS3 autotests** (`tests/sys/ps3/auto/`, `auto_<name>`, label `auto`) boot the prebuilt programs of a
  [RPCS3/ps3autotests](https://github.com/RPCS3/ps3autotests) checkout
  (`-DXSPE_AUTOTESTS=<dir>`; the fork with `tests/rsx` and `lv2/sys_semaphore`)
  in the emulator binary (`--no-gpu --deterministic`, [run.md](run.md)) and
  compare their TTY output or `/app_home/output.txt` with the `.expected` of
  a real PS3, as its `run-tests.py` does. A run leaves `log.txt`, `tty.log`,
  the files written (`fs/`) and, on a mismatch, `got.txt` in
  `build/tests/auto/<name>/`. Known failures are listed, with the reason, in
  `tests/sys/ps3/auto/tests.cmake`.
The autotests run the `kit` target ([run.md](run.md)), which `cmake --build
build` builds with everything else.

## Who can test on what

Each test runs one time, by the author of a change (`AGENTS.md`). When a pull request needs hardware that its
author does not have, its `Unverified / Skipped` section names the card or the console, and the author asks the
person in this table. Correct your own row when it changes.

| Hardware or system | Ask |
|---|---|
| Windows with an RTX 4090, the Switch | gidoneon |
| GTX 1050, GTX 1060, RTX 3060 Ti, Steam Deck, UHD 630, Vega, all on Linux | Frankbot |
| RX 9070 XT (RDNA 4), Radeon 610M and RTX 2080, on Linux | Phee |
| RX 6700 XT, a PS3 as host, Adreno phones, FreeBSD, Kaby Lake graphics | Aogo |

## Discs: Amberlith

The disc paths (a CUE and its BIN, an ISO and its SYSTEM.CNF, a PS3 disc's `PS3_GAME`) are
tested on Amberlith (scarletnx/amberlith), a test program whose releases carry it as each
machine's disc: `tests/amberlith/release.cmake` pins one release, each image by its sha256.
In that machine's build (label `amberlith`, `tests/amberlith/tests.cmake`), each test holds
the image it is given to the pin (an image that differs is an error naming both sha256),
boots it headless and deterministic, and compares Amberlith's report with its file in
`tests/golden`, which names every case that did not pass:

* `amberlith_ps1_disc` (`XSPE_TEST_AMBERLITH_PS1_CUE`, the release zip's `amberlith.cue`
  unpacked beside its BIN): the run to its summary.
* `amberlith_ps2_disc` (`XSPE_TEST_AMBERLITH_PS2_ISO`): the run to its summary.
* `amberlith_ps3_disc` (`XSPE_TEST_AMBERLITH_PS3_ISO`): Amberlith's judge runs its references in
  every mode, hours in the binary, so the run stops after a fixed count of instructions and the
  cases reported by then are compared; its golden file names the last.
  `amberlith_ps3_disc_full` runs it to its summary (`-DXSPE_TEST_AMBERLITH_PS3_FULL=ON`), with
  the mode file `quick` under `--fs-root` (`dev_hdd0/game/AMBR00001/USRDIR/mode`).
* `amberlith_nds_card` (nds, `hle` and `mle`; `XSPE_TEST_AMBERLITH_NDS`, the release's `amberlith-1.30.0.nds`):
  the run to its summary, begun by a scripted press, its report on no$gba's debug port. Its one failed case wants a
  card that homebrew can write to (DLDI), which the machine does not have.
* `amberlith_gba_rom` (gba; `XSPE_TEST_AMBERLITH_GBA`, the release's `amberlith-1.30.0.gba`): the run to its
  summary, its report in the cartridge's save file.

On the Switch's machines Amberlith is a Switch program, pinned by the same release in that
file, and its report is a file on the SD card (`tests/amberlith/card.cmake`). The test writes the
mode file `quick cpu kernel service display` (`sdmc:/amberlith/mode`, under `--fs-root` at
`nx/sdmc`): the families with neither NVN nor Amberlith's `hooks` mode. Its golden file has the line
that says why the run stopped (an SVC or a service with no body, an exception, a deadlock), then the
report's summary and each case that did not pass, or `no report`. Each mode of the build has its own
golden file, `<name>_<mode>.out`:

* `amberlith_nx_nro` (nx; `XSPE_TEST_AMBERLITH_NRO`, the release's `amberlith-1.30.0.nro`).
* `amberlith_ounce_exefs` (ounce; `XSPE_TEST_AMBERLITH_OUNCE_EXEFS`, the `exefs` folder of the
  release's `amberlith-ounce-1.30.0.zip`, unpacked). Since 1.7.0, Amberlith's Switch 2 build has
  the four families too (cpu, kernel, service and display), beside the judge's suites and nvn.

On the Vita Amberlith is the release's VPK, its report a file on the memory card (`card.cmake`, at
`ux0:data` under `--fs-root`), run on the device, headless (skipped with no Vulkan device), with no mode
file: its default families, graphics and libc.

* `amberlith_vita_vpk` (vita; `XSPE_TEST_AMBERLITH_VPK`, the release's `amberlith-1.30.0.vpk`): the
  judge's Wimsy references take tens of billions of instructions each, so the run stops after a fixed
  count (`XSPE_AMBERLITH_VITA_INSNS`) and the cases reported by then are compared. The default build runs
  it recompiled (a32x86), one with `-DXSPE_MACHINE_INTERP=ON` interpreted, against the same golden file:
  the recompiler's check from end to end.

On the 3DS Amberlith is the release's 3DSX, its report a file on the SD card (`card.cmake`, at `3ds/sdmc`
under `--fs-root`), with every family of the 3DS frontend in its mode file.

* `amberlith_ctr_3dsx` (ctr; `XSPE_TEST_AMBERLITH_3DSX`, the release's `amberlith-1.30.0.3dsx`): the
  judge's Wimsy references come before the 3DS's families, so the run stops after a fixed count
  (`XSPE_AMBERLITH_CTR_INSNS`) and the cases reported by then are compared. The default build runs it
  recompiled (a32x86), one with `-DXSPE_MACHINE_INTERP=ON` interpreted, against the same golden file.

`amberlith_disc_check` and `amberlith_card_check` check the pin itself, in every build.

## Game runs

A run of a real disc or ROM is not a test: the suite runs anywhere from the repository
alone. The game runs stay for real games. Each is a build target, `gamerun_<name>`, registered when its image is given
(`tests/input.cmake`), run with `cmake --build build --target gamerun_<name>`:

* `gamerun_kit_disc`: the binary boots `XSPE_TEST_DISC` headless and deterministic for
  120 flips and requires 100 at least, with no call of an unknown import or of an HLE
  function without a body (`tests/sys/ps3/loader/kitdisc.cmake`; the frames stay in
  `build/tests/kit_disc/frames`).
* `gamerun_rec_disc`: the same image in the lowered program, interpreted and recompiled;
  both runs must end alike.
* `gamerun_ps1_disc`, `gamerun_ps1_game`, `gamerun_ps1_game_raster` (`XSPE_TEST_PS1_CUE`),
  `gamerun_ps2_disc`, `gamerun_ps2_disc_3d` (`XSPE_TEST_PS2_DISC`) and `gamerun_n64_rom`
  (`XSPE_TEST_N64_ROM`): frame hashes against their files, as below.
* `gamerun_vita_game` and `gamerun_vita_game_gxm` (`XSPE_TEST_VITA_GAME`, a game's
  folder): the loader's counts and image hash (`tests/sys/vita/game.txt`), and the
  draws and frames of a run with the GPU (`tests/sys/vita/game.cmake`).
* `gamerun_nx_dump` (`XSPE_TEST_NX_DUMP`, a Switch game's NSP or XCI; `XSPE_TEST_NX_EXTRACT`,
  its extraction by ScarletNX's `-x`; `XSPE_TEST_NX_KEYS`, else the prod.keys where ScarletNX
  keeps it; `XSPE_TEST_NX_UPDATE`, an update laid over the dump, the extraction then `-x` with
  `--update`): each ExeFS and RomFS file read in place from the dump, byte for byte against the
  extraction's (`tests/os/horizon/dumpchk.lisp`), in any build.

* **Another machine's build** (`-DXSPE_MACHINE=ps1`) runs its own tests
  besides the ISAs' and the core's: tests/sys/ps1 (`ps1_dev`, the MDEC
  against xps1emu's `ps1_mdecdiff`; the game runs `gamerun_ps1_disc` and
  `gamerun_ps1_game` boot Vib-Ribbon in that build's binary and compare
  frame hashes). The PS3's machine tests (lv2, loader, the autotests) and
  the presenter's are left out of it. The
  GPU's tests (`psxgpu_cmd`, `psxgpu_rastdiff` against xps1emu's
  rasterizer) are an ISA's and run in every build.
  A PS5 build (`-DXSPE_MACHINE=ps5`) runs tests/sys/ps5's `ps5_load`:
  `mkps5.c` writes an executable of ours (an ELF, and the same in a SELF
  with the PS5's magic), which the binary loads, links and stops at the
  entry point of.

## A round on GitHub's machines is a part of the tests

A round that is run on GitHub's machines by hand, outside the workflows below, takes the tests that are ctil
on the tree's own files (`tests/golden.cmake`): nothing that the build generates, no kit, no GPU. In a PS3 tree
that is about 1,500 of 3,400 tests. A green round says nothing of the others; its report names them as not run:

* about 630 load a Lisp file that the build writes (`gen/texdecspv.lisp`, `gen/grvspvpl.lisp`,
  `gen/vkformats.lisp`, the limits' files, the plans of a pair). Nearly every golden of a shader back end is
  among them (`isel_grvdxil`, `isel_spvdxil`, most of `present_`)
* about 450 compile C (`lower_`)
* about 420 are a program or a script
* the rest need the kit, a compiled test or the searches of a pair

A change to what they read needs them run on a machine with a build tree, by name.

## Continuous integration

`.github/workflows/ci.yml` builds and tests each machine (`ps3`, `ps1`, `ps2`) on GitHub's Ubuntu runners with
Clang, on every pull request and every push to main. The GPU tests run on lavapipe, Mesa's Vulkan on the CPU.
The C is built for x86-64-v3 (`XSPE_NATIVE_CFLAGS`), not for the runner's CPU, since runners differ, against the
Vulkan headers `cpmfile.json` pins (Ubuntu's are older). CPM's sources, the built FFmpeg (`XSPE_DEPS_CACHE`)
and ccache are kept between runs.

A pull request runs the suite its change calls for. `tools/ci/suite-set.py` configures the change's tree and
its base's, reads from each what every test reads (the files and folders its command line names, ctil's
sources, what the build reads to make a generated input) and what the build reads (`ninja -t inputs`, the
configure step's files), and compares them with the changed files:

* `ps3` always runs; `ps1` and `ps2` run when a file their build or tests read changed, or one of their tests
  changed.
* The heavy tests (`HEAVY` in the script: `isel_prove`, `isel_synth`, `isel_egraph`, `isel_ppu`, `rec_enc`,
  `rec_diff`, `all_areas`, each over 5 minutes) run when a file they read changed, or their command line
  changed; the rest of the suite always runs.
* Where a test's inputs cannot be read, or there is no base, the areas decide instead (`AREA_HEAVY`,
  `AREA_SHARED`).

The choice and its reasons open each job's summary. A push to main, the `ci: full` label, a manual run with
`full`, or a change to the CI itself (`.github/`, `tools/ci/`) runs everything. `ci_suite_set` tests the
choices on fixed trees.

Tests that fail for an open issue are left out by name (`KNOWN_FAILURES` in the workflow, with the issue).

## The tests a change reaches

`tools/ci/affected-tests.py --build DIR RANGE` names the tests of a configured tree that a commit range reaches,
so that a change runs those and not the whole suite. RANGE is `A..B` or `A...B` (what B changed since its merge
base with A), or `B` alone (since its merge base with `origin/main`); DIR is a tree configured from B. A tree
whose source is at another commit, or whose configure step is older than a file it read (ninja would run CMake
again; in a tree with a `CONFIGURE_DEPENDS` glob, which ninja re-checks on every run, the files' times and CMake's
own glob check, run apart, decide), is refused, with both values. A test reaches a changed file when it reads it:

* a file or folder its command line names (and its `ENVIRONMENT` and `WORKING_DIRECTORY`): its golden file,
  its Lisp files (ctil loads only the files it is given), a `cmake -P` script and what that script includes or
  names under the source tree. A script that hands the source root itself on (`-S ${SRC}`, `-DXSPE_SRC=${SRC}`)
  and a script run by its interpreter (Python, sh) read the whole tree;
* for a file the build makes (ctil, the kit, the tiles and plans): what ninja reads to make it (`ninja -t
  inputs`), the source files its objects' compile definitions name (ctil's `prelude.lisp` and `clsyms.lisp`) and
  the headers each object was compiled with (`ninja -t deps`; in a tree not built yet, the headers in the
  object's source and `-I` folders);
* what the setup tests of a fixture it requires read (`rec_diff` reads what `rec_search` reads).

A CMake file the configure step reads (`CMakeLists.txt`, a `.cmake` file) whose comments or layout alone changed
reaches nothing. Any other change to a file the configure step reads (those, `cpmfile.json`, a file it copies)
reaches the tests that are new, or whose command line, build inputs or configure-written files differ from a tree
configured from the merge base, as `suite-set.py` compares them. The script makes that tree itself in `DIR/affected-base` (a detached worktree and a configure-only build
with DIR's cache keys; a key declared in a changed file takes the base's own default, said with both values),
says where and how long it took, and keeps it for the next run; `--base-build` names one instead. When DIR's
`XSPE_MACHINE` has no `src/sys/<machine>/machine.cmake` at the merge base (a range that adds the machine), the
base tree is not configured and every test of DIR is counted as new. A changed file
that no test reads, and that the configure step does not read, is said with the tests that run its folder's
targets in another configuration (a generator's `*_regen` tests, under `-DXSPE_REGEN=ON`).

The output is the `ctest -R '^(...)$'` command, then each test with the changed files that reach it, how many
tests reach none, each changed file that only the tests reading the whole tree read, and each changed file that
reaches no test, with why. `ci_affected_tests` runs it on a
throwaway project: a git repository with four tests (a fixture's setup, a test that requires it, one whose
program the build makes), never built, ranges of one and two commits, and its refusals.

## The run cache's check

A test that takes ctil's output from the run cache (docs/ctil.md, "The run cache") passes on a stale result
when the run reads an input that its key does not hold. `ci_cache_verify` runs `tools/ci/cache-verify.py` on
the tree's run cache (`XSPE_CTIL_CACHE`): a few runs that the cache keeps start again with this build's ctil
and `ctil --cache-verify`, which takes nothing from the run cache or the plan-search cache and holds the
emitted file, stdout and what the run read to the kept run. A run that differs fails the test, named with
its folder, its command and the two results. The candidates are the runs of this build's ctil first, then the
lists written last; none that took a plan search from its cache (it would search again), none that took more
than 5 seconds when it was kept. Three runs, within 30 seconds (`--runs`, `--budget`, `--max-run`). A run of
another ctil, or one whose file is gone or changed, has nothing to verify and is counted apart.

```sh
tools/ci/cache-verify.py --ctil build/tools/ctil/ctil --cache ~/.cache/xspe/ctil-cache --runs 10 --budget 120
```

`ci_cache_verify_selftest` runs the check and `ctil --cache-verify` on a throwaway cache: a run kept and
verified, the cache the same after; its result changed by hand, found; a false green made by hand (the key's
list forgets the file the run opens, the file changes, a run takes the stale result), found; a run whose file
is gone, and a key with no kept run, nothing to verify.

## The documentation's check

`tools/ci/check-docs.py` holds the documentation to the checkout, so that a
change to the binary's options cannot leave the documents behind. It names
no machine: the machines are the folders of `src/sys` with a `main.lisp`,
read when it runs, so a new machine is held from the commit that adds it.
Three tests run it (`tests/CMakeLists.txt`), and each failure is a line
that names its file and line:

| Test | |
|---|---|
| `docs_check` | the checkout: each option and setting a declaration file has (`define-machine-options`) is in its page's tables and back (docs/run.md for `src/run/machine.lisp`, `src/sys/<machine>/README.md` for a machine's `main.lisp`), each setting the resolutes read is declared, a machine's page says the modes of its `XSPE_MACHINE_MODES`, an option a document names is one a machine declares, links resolve, a path of ours in a code span is there or has its line in `tools/ci/doc-paths-left.txt` (which may only shrink), a long document of docs/ has its `## Index`, README.md links every document of docs/, each folder of `tools/` has its row in docs/tools.md |
| `ci_check_docs` | the check itself (`tools/ci/test-check-docs.py`): a small tree in order passes, a new machine with its page passes, and 36 changes that let a tree drift (a new machine with no page and a new tool with no row among them) each give the one failure that names the change |
| `kit_help_docs` | the build's own binary: each option and setting its `--help` lists has its row in docs/run.md or in its machine's page |

A new shared option needs its row in docs/run.md's table under
`<!-- options -->`, with a default; a machine's option needs it in the
table under the same marker in the machine's page. A new setting needs its
declaration (`:setting` or `:env`) and its row under `<!-- settings -->` in
the same page. A new machine needs its page with the line of its modes
under `<!-- modes -->`. `tools/ci/check-docs.py --index` writes each
`## Index` again after a section is added or renamed. docs/run.md, "Keeping
this document current", lists what the check holds.

The command line has two tests of its own: `run_options` (a test machine,
`tests/run/options.lisp`: every refusal as one line on stderr with exit
status 2, `--help`'s groups, a run's first line) and `kit_options` (the
build's own binary, whatever its machine; a machine's own refusals are the
lines of its `tests/sys/<machine>/kitopts.txt`, when it has one).
A window's title has `run_title` (`tests/run/title.lisp`, evaluated with
the build model): the build's words, the frames a second, what follows the
hyphen (the run's time and scheduler, the commit, the host, the device, the
cost models), a ps2 build's and a ps3 build's title whole, and the first
part within 32 characters; it runs in each machine's build with that
build's words.

## The sys/ boundary check

`tools/ci/check-sys.py` keeps host GPU and CPU backend specifics out of
`src/sys/`: host lowering belongs in `src/isel/` or `src/present/`.
Two tests run it (`tests/CMakeLists.txt`), and each failure names its
file and line:

| Test | |
|---|---|
| `sys_check` | the checkout (`src/sys/`): rejects new host-backend-named `.lisp` files outside `LEGACY_BACKEND_FILES`, new `if`/`elseif` branches on `XSPE_GPU` or `XSPE_HOST` in `.cmake` files outside `LEGACY_CMAKE_BRANCHES`, and stale allowlist entries once legacy files are removed |
| `ci_check_sys` | the check itself (`tools/ci/test-check-sys.py`): clean synthetic trees, host-backend filenames, CMake `XSPE_GPU`/`XSPE_HOST` branches, Lisp host API references, names in a save state that no variable has, and stale allowlist detection |

## The core/ and present/ boundary check

`tools/ci/check-arch-boundary.py` reads the Lisp code of `src/core/` and `src/present/` (comments, strings and
character literals left out) for the packages it names:

- `src/core/` names no `isa.<x>` package: no qualified symbol, `:use`, `:import-from`, `in-package` or quoted
  designator. The ISA code belongs in `src/isa/` or `src/isel/`.
- `src/present/` names no `sys.<x>`, `dev.<x>` or `os.<x>` package: a presenter knows no machine, device or OS, and
  a machine gives it hooks.
- A presenter names the ISAs of one GPU host at most. `GPU_ISA_FAMILY` counts the parts of one host interface as
  one (Vulkan's `vk` and `spirv`, Direct3D 12's `dx12`, `dxil` and `dxbc`, Metal's `mtl` and `air`), so a guest
  GPU paired with a host GPU in one file (an M x N pair) fails. An ISA the table lacks fails too, and so does a
  table entry `src/isa/` has no folder of.
- `LEGACY_GPU_PAIR_FILES` holds the pairs left, none now (`src/present/pcraster.lisp`, the last, takes the PS1's
  span rule from `src/core/gfx/gfx.lisp`); an entry whose file is gone or names one family now fails until it is
  dropped.

| Test | |
|---|---|
| `arch_boundary_check` | the checkout |
| `ci_check_arch_boundary` | the check itself (`tools/ci/test-check-arch-boundary.py`): a clean synthetic tree, names in comments, block comments, strings and character literals, each rule's failure, and stale entries |

## The host functions check

`tools/ci/check-hosts.py` keeps one implementation of a host function in a kit: the body that a host layer
gives it in Lisp ([ctil.md](ctil.md#resolutes)) or a resolute's C function, not both. It reads each
`DEFHOST-BODY` and `DEFHOST-BODIES` under `src/` and each definition under `tools/ctil/resolute/`. `LAYERS`
says, for each layer, which resolutes are in its kit and which macro leaves C functions out of them; a layer with
no row fails.

| Test | |
|---|---|
| `hosts_check` | the checkout |
| `ci_check_hosts` | the check itself (`tools/ci/test-check-hosts.py`): a clean tree, a body and a C function by name and by a rule, a layer with no row, and stale rows |

## The src/hostisa/ boundary check

`tools/ci/check-hostisa-boundary.py` keeps duplicate guest command descriptions out of `src/hostisa/`. It
reads each `DEFHOSTISA` and `DEFHOSTCMD` under `src/hostisa/` and the guest API commands in
`src/isa/<api>/wait.lisp` (`DEFAPICALL`, and wrapper calls such as `DEFVKWAIT` and `DEFKGSLCALL`). A
`DEFHOSTCMD` for the same API and command name duplicates that guest ISA description (PR #3056 added Metal
`commit` and `presentDrawable:atTime:` this way). `LEGACY_DUPLICATES` is empty after those two entries were
removed: any duplicate fails, and any stale entry fails until it is removed.

| Test | |
|---|---|
| `hostisa_boundary_check` | the checkout |
| `ci_check_hostisa_boundary` | the check itself (`tools/ci/test-check-hostisa-boundary.py`): a clean tree, the `src/hostisa/gpu/mtl.lisp` Metal duplicates, a new duplicate, stale entries, another API's command and a wrapper macro command |

## A kit's C before and after a change

A change that only moves, merges or renames Lisp files leaves the C of every kit as it was. `tools/ci/kit-c-compare.py`
shows it: it makes the C of the machines it is given from two commits or two source trees, with a `ctil` that is there
already, and compares.

```sh
tools/ci/kit-c-compare.py --ctil build/tools/ctil/ctil origin/main HEAD n64:sw+rec n64:sw+lle
tools/ci/kit-c-compare.py build-before build-after     # two build folders, or two C files: no ctil runs
```

A machine is named as `check-machines.py` takes it; its file list comes from there, so nothing is configured or
compiled, and a recompiler has a few sampled plans. The mode is an option too (`+hle`, `+mle`, `+lle`).

A checked access carries the place of its form in the C (`"si.lisp:42"`), so the C of a moved file is never the same
byte for byte. The places are masked. What is left has one of three answers, each with its exit status:

| Answer | Exit | |
|---|---|---|
| `SAME` | 0 | the C is the same but for the places |
| `ORDER` | 3 | every type, variable and function is there, and what is another is named: their order, a number that `ctil` gave, a section, a part |
| `DIFFERS` | 1 | the first difference with its form in both trees and the first line of C; also whatever the script cannot name |

Exit 2 is for what could not be compared: a kit that `ctil` does not make, an empty or broken C, a folder with a
`kit.c` and parts, two commits with the same `src`, `cmake` and `tools`. A longer file name alone can move a function out
of the hot section, for `ctil` reckons the section's size from the letters of the C, places and all: that is `ORDER`.
A case of `check-machines.py` that leaves files out names them in the answer.

| Test | |
|---|---|
| `ci_kit_c_compare` | the script itself (`tools/ci/test-kit-c-compare.py`): small texts of C with one change each, folders in parts, and a tiny machine in a git repository, whose files are merged, whose entries change places and whose code is changed |
