# xspe

xspe is a meta-recompiler. Each ISA and each machine has one description in Common Lisp (`src/`), from its
specification. At build time, ctil (`tools/ctil/`, C99 bootstrap in `tools/btil/`) lowers the description to C99 and
builds a recompiler with `src/isel`. The binary (`build/kit.ps3.cell.hle`, `<prefix>.<console>.<model>.<mode>`) holds
no Lisp runtime.

The default machine is the PS3. `docs/machines.md` lists all machines. The Switch (`nx`) and Switch 2 (`ounce`) share
`src/os/horizon/`, and the PS4 and PS5 share `src/os/orbis/`. Read `README.md` for the document index and
`docs/design.md` for decisions and layout. Path-scoped rules for host back ends, build models, Horizon ports and
benchmarks live in `.claude/rules/`.

## Rules

- **Describe the machine, do not hack it.** Describe each machine, ISA and API in Common Lisp from its specification.
  Describe what it does, not how to make it fast. The transpiler (ctil) lowers the description. The matcher finds host
  code or an equivalent sequence when the host lacks an operation.
- **A peephole is a last resort.** Do not write a hack, an optimisation, a fallback path or a special case. Fix the
  description, the cover or a declared rewrite first. If no other method works, name the peephole, give its reason and
  record the gap.
- **Refuse what you cannot describe yet.** Name the reason.
- **Agent files use ASD-STE100.** `AGENTS.md` (`CLAUDE.md` symlinks to it) and the Markdown files in `.claude/`
  follow Simplified Technical English (`ste100` skill). The edit hook checks changed paragraphs, and the ctest
  `claude_ste100` checks all agent files.
- **No game or firmware content goes into git or leaves this machine.** Disc images, executables, keys, shaders,
  textures, frames and dumps stay local (`docs/tests.md`, "Game content"). A game run is a build target
  `gamerun_<name>` with a cache variable (`XSPE_TEST_DISC`, `XSPE_TEST_PS1_CUE`). Golden files hold only kit outputs.
  `.claude/hooks/guard.py` blocks the obvious paths.
- **Declare the meaning, never hand-write translations.** Special cases for one pair or game are wrong (PRs #44, #46,
  #54). Put shared identities in `src/core/` or the generic matcher. Keep each host isel file small, build host tiles
  from `DEFINSN` through `guest-writes` with a SAT proof, and put shared passes in new files, not in `tile.lisp`.
- **Read each touched area's README before you edit.** Read `AGENTS.md`, `docs/direction.md` and each touched area's
  `README.md` before you change code. Obey that area's boundary, name and exclusion rules. Do not copy a pattern from
  another area when a local README forbids it.
- **Check placement before you write code.** If a helper or identity names no ISA or host, put it in `src/core/`
  (`bits.lisp`, `float.lisp`, `rules.lisp`, `analysis.lisp`, `cost.lisp`). Keep `src/isel/` thin (`src/isel/` net
  `<= 0`). Run `python3 tools/ci/check-placement.py --base origin/main` before you start slow `ctest` runs.
- **Generalise across platforms and back ends.** Lift shared logic into `src/core/`, `src/present/` or `tools/gui/src/`.
  Wire every applicable host OS (`Linux`, `Android`, `Windows`, `macOS`, `iOS`, `FreeBSD`, `DOS`) and presenter back end
  within its mode limits. Do not leave other platforms as empty stubs.
- **Use the normalised vocabulary (`docs/norm.md`).** Use core forms (`defregs`, `reg`, `set-reg`, `branch-to`,
  `raise`, `defmodel`, `defmem`, IEEE primitives in `float.lisp`). Do not shadow core symbols. Core bit numbers are
  LSB-0, and MSB-0 ISAs convert in their own helpers.
- **Keep run-time code in the static subset (`docs/lisp.md`).** Run-time bodies use fixed-width integers, floats,
  structs and typed arrays, with no conses, closures, `flet` or run-time strings (except host arguments). Wrap
  register results with `wrap`. Every file must load in ECL. Use `#+ctil` and `#-ctil` only in `src/core/`.
- **When ctil fails on valid Lisp, fix ctil.** Do not flatten or inline macros to work around ctil. Make a minimal
  case, fix ctil and add a test (`xspe-ctil` skill).
- **Respect `XSPE_MODE` (`docs/design.md`, "HLE, MLE and LLE"):**
  - `lle`: full hardware emulation that boots system firmware. Cycle accurate where the system needs it.
  - `mle`: CPU runs the program while xspe answers kernel and services (no hardware model). Must run homebrew.
  - `hle`: SDK function hooks on top of `mle`, for commercial games only. Do not add `hle` hooks only for homebrew.
- **Zero cost.** Make build choices constants (`cmake/switch.cmake`, `defmodel`, `model-case`, `build-case`). Never
  test machine, guest, CPU model or switch at run time.
- **Golden files are not proofs.** Check new output against the manual, `llvm-mc`, `qemu-aarch64` or hardware, and
  review every line of `git diff tests/`.
- **PR test gate and golden policy** (`xspe-test`, `xspe-pr`):
  - Open a draft PR right after the commit. Run `python3 tools/ci/check-placement.py --base origin/main` and
    `python3 tools/ci/affected-tests.py --build build origin/main...HEAD`.
  - Pass a shared `XSPE_CTIL_CACHE` and `-DXSPE_CTIL_WORKERS=6` on local builds. The kit takes the published plans
    (`XSPE_PLAN_SET`, [docs/isel.md](docs/isel.md)) and proves each one, so the search is the one that users have.
  - Run only the `-L golden` tests and the tests of the changed files in one targeted `ctest -j6 -R <regex>` job.
  - Never run full `ctest` on a small change. Restore `-DXSPE_ACCEPT=OFF` on the final check.
  - Skip tree-wide `ci_*`, `cmake_*` and `claude_*` lint unless their inputs changed. Mark the PR ready when green.
  - Update golden files that your change moved in the same PR, with reasons. Never update goldens that fail on `main`
    at the base ("fails on main", tell the author). A timeout is a failure.
- **Run each test one time. Do not verify everything before a merge.**
  - The author runs the tests of the changed area. Write the command, the commit and the counts under `Verification`.
    Write what nobody ran under `Unverified / Skipped`, with the name of the card, console or system that it needs.
  - The reviewer trusts that list and does not run it again. Run the unverified tests if you have the hardware. Then
    look for new faults: plant a fault, use a random model, or run on another machine or build.
  - One review is enough. Put a small known fault in an issue with an owner and merge.
  - Some changes wait for all their tests. These are major changes, and changes that can break the build for all, lose
    user data or hang a machine.
  - After a rebase without a conflict, run no test again. After a conflict, run the tests of the files in conflict.
  - `docs/tests.md`, "Who can test on what", tells whom to ask for hardware. Do not build the same kit two times.
- **Put changes to searched files into a plan group.** A plan search reads `src/isel/`, most of `src/core/`, the
  descriptions in `src/isa/` and ctil itself. If one of these files changes, the searches of its machines run again for
  all of us. A changed comment is sufficient.
  - `gen/*.bulk` in a build tree lists the files that the searches of that machine read.
  - Write "for a plan group" in the PR body. The coordinator merges all these PRs together, with one search for all of
    them.
  - A group closes at a time that the coordinator gives. A PR without its review or its tests at that time goes into
    the next group.
  - A group merges when its checks are green. Its closing time is not a date for the merge.
  - Do not change a searched file in a PR that does not need it.
  - A PR that changes no searched file does not wait for a group.
- **Every fix needs a test that fails without it.** Assemble or generate the test program. Never copy game content.
- **Refuse, count or name what the kit cannot do, one time.** A silent wrong result is a bug (PRs #25, #30, #48, #53).
- **Golden tests use Vulkan `spec` limits (`xspe_vk_test_limits`).** Test optional features in a separate test with
  support forced on (PRs #24, #25).
- **Keep dependencies small.** Put large libraries behind `defhost`, keep small decoders in Lisp (`src/lib/`), pin
  each dependency in `cpmfile.json` and update `docs/design.md`.
- **Cite each fact (`docs/refs.md`).** Give an exact edition, tag or commit and cite the key in code (for example
  `[RPCS3]`). Mark facts from memory *(unverified)*. Never reuse or renumber a key.
- **Ask about design with lettered options.** Put "For the maintainer: (a) ... (b) ..." in the PR body, and record the
  answer in the PR body and commit.
- **No `getenv` (`tools/ci/check-getenv.py`).** Pass settings as command-line options (`ctil --workers`,
  `ctil --set NAME=VALUE`, `define-options`, CMake `-D`, or `xspe_ctil_opts` in tests). Read only platform variables
  (`HOME`, `XDG_*`, `PATH`, `TMPDIR`, `DISPLAY`) and host-owned variables (`VK_DRIVER_FILES`). Read platform settings
  only in a resolute, never in the description.
- **File names.** Keep file names to 8 characters where possible. Start each Lisp file with `;;;; name.lisp - one line`
  and the SPDX line. Give each area one package named for what it is.

## Environment

- The Bash tool runs zsh. Repository scripts are sh or bash.
- Put temporary files in the session scratchpad, never in the repository. Use `run_in_background` for long builds or
  tests.
- Run builds and tests in parallel through slot gates on machines with enough RAM and cores. Keep time benchmarks
  interleaved and note machine load.
- Never use `pkill` or `killall`. List processes with `pgrep -a NAME`, then `kill PID`.
- Do not use `sudo` and do not install system packages. Tell the user what you need.
- Never print a whole golden file, log or generated file. Use `grep -n`, `tail` or `diff -u`.

## Build and test

```sh
cmake -S . -B build -G Ninja -DXSPE_ACCEPT=OFF -DXSPE_CTIL_WORKERS=6 && cmake --build build
python3 tools/ci/check-placement.py --base origin/main
python3 tools/ci/affected-tests.py --build build origin/main...HEAD
ctest --test-dir build -j6 -R '^(...)$' --output-on-failure
```

Use one build folder per machine (`build`, `build-ps1`, `build-nx` with `-DXSPE_MACHINE=<m>`). Read `xspe-build` and `xspe-test` for build switches, modes, Vulkan and Metal limits and `XSPE_ACCEPT`. They also
cover `XSPE_ECL_ORACLE`, `XSPE_REGEN` and external-tool tests.

## Where things are

| Area | Files |
| --- | --- |
| Core vocabulary | `src/core/` (`docs/lisp.md`, `docs/norm.md`) |
| ISAs | `src/isa/<isa>/`, one package each, generated encodings in `gen/` from `tools/<x>gen/` or `tools/sailscaf/` (`docs/isa.md`) |
| Host APIs | `src/hostisa/` (`docs/hostisa.md`) |
| Instruction selection | `src/isel/`: `symexec`, `tile`, `match`, `search`, `egraph`, `synth`, `prove`, `verify` and pair front ends (`docs/isel.md`, `docs/meta.md`) |
| Recompiler | `src/rec/`: `block`, `emit`, `gen`, `regmap` and pair glue (`docs/rec.md`) |
| Cost models | `src/isa/x86/cost/`, `src/isa/spirv/cost/`, `src/core/cost/` through `tools/costgen` (`docs/cost.md`) |
| Machines | `src/sys/<machine>/`: `machine.cmake`, `main.lisp`, machine HLE (`ps3`, `ps1`, `ps2`, `n64`, `ps4`, `ps5`, `nx`, `ounce` and others) |
| Shared OS layers | `src/os/`: `orbis/` (`ps4`, `ps5`), `horizon/` (`nx`, `ounce`), `xbox/` (`xsx`, `xone`), `android/`, `darwin/`, `win32/` |
| Presenter | `src/present/`: abstract graphics state to Vulkan, Metal 4, Direct3D 12, raw Adreno, raw RDNA, raw NV or software (`docs/gfx.md`, `docs/shade.md`, `docs/texfmt.md`) |
| Around a machine | `src/run/` (`define-options`, pace, machine interface), `src/lib/` (ELF, ISO 9660, AES, inflate, PNG, SHA-1, guest structs) |
| ctil and C toolchain | `tools/btil/src/`, `tools/ctil/lisp/prelude.lisp`, `tools/ctil/resolute/`, `tools/xcc/` (Lisp C compiler), `tools/cbcaot/` (`docs/ctil.md`) |
| Build | `CMakeLists.txt`, `src/files.cmake`, `cmake/switch.cmake`, `cmake/kit.cmake`, `cmake/vklimits.cmake`, `cmake/mtllimits.cmake`, `cmake/horizon.cmake`, `cpmfile.json` |
| Tests | `tests/` mirrors `src/`, golden files in `tests/golden/` (`docs/tests.md`) |
| References and CI | `docs/refs.md`, `tools/ci/check-placement.py`, `.github/workflows/ci-sync.yml` (docs/sys/placement/table sync on PRs), `.github/workflows/dist.yml` (release archives) |

## Git and pull requests

- `origin` is `github.com/scarletnx/xspe`. Never push directly to `main`, never force-push `main` or another
  contributor's branch, and never merge `main` into a feature branch.
- Open a draft PR right after the commit and mark it ready when the test gate passes. Maintainers merge by rebase.
- After you rebase your own open PR branch onto `origin/main`, update it in place with
  `git push --force-with-lease --force-if-includes` and do not open a duplicate replacement PR. Keep PR stacks
  short (`<= 3` deep) and link stacked PRs with `gh stack` (`gh stack link`).
- Subject format: `area: phrase` that tells the state after the change, with British forms (colour, licence). Wrap
  body lines at 72 columns and stage files by name. Read the `xspe-pr` skill for the full PR checklist.

## License

xspe is GPL-3.0-or-later (`COPYING`). Start each new file with `SPDX-License-Identifier: GPL-3.0-or-later`.

- You can port code under GPL-3.0, GPL-2.0-or-later (Eden, yuzu), LGPL, MIT, BSD, ISC, zlib or Apache 2.0. Keep
  copyright lines and name the source. ScarletNX is GPL-3.0-or-later.
- Never port GPL-2.0-only code (RPCS3, AnyPS5, Atmosphère). Read them for facts only and write the behaviour in our own
  Lisp. Treat shadPS4 as a facts reference only (`docs/refs.md`). Cite each source in `docs/refs.md` with its licence.
