<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

# Live execution plan and track ownership

## Index

* [Completed Foundation (Archived)](#completed-foundation-archived)
* [Track Ownership and Non-Overlapping Paths](#track-ownership-and-non-overlapping-paths)
* [Phase 3.1 — Low Difficulty: Quick Wins, Hygiene & Lowering Cleanups](#phase-31--low-difficulty-quick-wins-hygiene--lowering-cleanups)
* [Phase 3.2 — Medium Difficulty: Buses, Concurrency, LV2 Bring-Up & Declarative Derivation](#phase-32--medium-difficulty-buses-concurrency-lv2-bring-up--declarative-derivation)
* [Phase 3.3 — High Difficulty: New CPU Hosts, Raw-GPU 3D, Media & Netdev](#phase-33--high-difficulty-new-cpu-hosts-raw-gpu-3d-media--netdev)
* [Phase 3.4 — Very High Difficulty: Universal Compiler, All-ISA Sweeps, Multiplexer, DirectX & Hypervisors](#phase-34--very-high-difficulty-universal-compiler-all-isa-sweeps-multiplexer-directx--hypervisors)
* [Phase 3.5 — Frontier & Flagship Milestones (`phase-2`)](#phase-35--frontier--flagship-milestones-phase-2)
* [Shared Coordination Rules](#shared-coordination-rules)

Back to [docs/todo.md](todo.md). Tracking issue: [#3385](https://github.com/scarletnx/xspe/issues/3385). Archived Phases 0–1.5 log: [docs/handoffs/plan-phases-0-2.md](handoffs/plan-phases-0-2.md) ([#2098](https://github.com/scarletnx/xspe/issues/2098)).

Every agent (`Gena`, `Aogo`, `Phee`, `GidoNeon`) fetches `origin/main` before starting work. Work is ordered from **Phase 3.1 (easiest / quick wins)** to **Phase 3.5 (frontier / flagship milestones)**, while every item is assigned to one of **five file-disjoint tracks (`track-a` through `track-e`)** so contributors never edit the same files concurrently.

## Completed Foundation (Archived)

Phases 0, 1, and 1.5 are complete on `main` and archived in [docs/handoffs/plan-phases-0-2.md](handoffs/plan-phases-0-2.md):

- All 7 legacy CI allowlists (`LEGACY_PAIRING_FILES`, `LEGACY_HOST_EMITTING_FILES`, `REC_LEGACY_HOST_LAYERS`, `LEGACY_GPU_PAIR_FILES`, `LEGACY_BACKEND_FILES`, `LEGACY_CMAKE_BRANCHES`, `LEGACY_FRAME_LOOP_FILES`) and `tools/ci/getenv-left.txt` are permanently locked at **0**.
- All bespoke CPU and GPU shader hand pairs are retired; A64 → x86-64 automatic pair stands at **830/835** proved instructions (100% of non-trap computational instructions).
- Phase 1.5 dynamic multi-silicon `ctil` dispatch (`core:grv`, `grvpeep`, 5-target `kernplan`, runtime `passplan`, `core:stream-exec`, `core:concplan`, VRAM residency & cover-batch offload) is merged and active on `main`.
- All Phase 1.5 invariants remain binding: bidirectional `src/isa/`, architecture-neutral `src/core/`, `src/isel/` net growth ≤ 0, thin-only ceilings locked in `tools/ci/check-placement.py`, zero new `getenv` reads, and byte-identical output across any backend/worker count.

## Track Ownership and Non-Overlapping Paths

Principle: **never hand-write anything that can be derived**. Each item in Phases 3.1–3.5 tags its owning track so parallel PRs stay conflict-free:

| Track | Label | Primary Owner | Owned Paths | Active PRs | Status |
|---|---|---|---|---|---|
| Track A — Declarative Memory Buses (`defbusmap`) & Fastmem | `track-a` | Phee / Gena | `src/core/bus.lisp`, `src/core/mem.lisp`, `src/core/pt.lisp`, bus/mem files in `src/sys/{ps1,ps2,psp,n64,gba,nds,gc,md}/`, `src/isel/guest-mips.lisp` (bus-window symexec), bus tests in `tests/core/` | None | Active |
| Track B — Universal Compiler (`xcc`+`cbcaot`), All-ISA Hosts & Solver Validation | `track-b` | Phee + Gena | `src/rec/`, `cmake/recpairs.cmake`, `src/isa/*/cpuhost.cmake`, `src/isa/{a32,ppc,goldmont}/`, `src/isel/{a32.lisp,guest-a32.lisp}` & solver strategies, `tools/cbcaot/`, `tools/xcc/`, `tests/rec/`, `tests/xcc/` | None | Active |
| Track C — Raw-GPU 3D, Abstract GFX Multiplexing, DirectX Family & Derived Media/Codecs | `track-c` | GidoNeon + Gena | `src/present/`, `src/core/gfx/`, `src/core/codec/` → `src/lib/texfmt/`, `src/core/texfmt.lisp`, `src/core/media/`, `src/core/{passplan,gpuslot}.lisp`, `src/isa/dx*/`, `src/hostisa/{gpu,media,input}/`, `src/isel/grv*.lisp`, `src/sys/nx/files.cmake` (3D wiring), `tests/present/`, `tests/media/` | None | Active |
| Track D — Lisp-Formalised Resolutes, Multi-Host Platforms, Sync, Netdev & Hypervisors | `track-d` | Aogo + GidoNeon | `tools/ctil/resolute/`, `cmake/*plat.cmake`, `cmake/{switch,hostrow,kit}.cmake`, `src/files.cmake` (platform rows & auto `XSPE_HOST`), `src/core/sched/`, `src/hostisa/{wait,net,hv}/`, `tests/dos/`, `tests/hostisa/` | None | Active |
| Track E — `ctil` Lowering, Solver Layouts, Declarative Tables/Goldens & Docs Overhaul | `track-e` | Open / Gena | `tools/btil/` (`lower.c`, struct-layout & `defhost` width lowering), `src/core/host.lisp`, macro & table-derivation refactors across `src/isa/` & `src/sys/` (coordinated per file), declarative golden tooling in `tests/`, `docs/` reorganization | None | Open |

## Phase 3.1 — Low Difficulty: Quick Wins, Hygiene & Lowering Cleanups

Self-contained cleanups and foundational ergonomic fixes with minimal cross-subsystem risk.

- [ ] **`[Track C]` Move `src/core/codec/` → `src/lib/texfmt/`** ([#3405](https://github.com/scarletnx/xspe/issues/3405)): relocate format-specific texture codecs out of `src/core/` into `src/lib/texfmt/` while keeping them intact as oracles for [#1306](https://github.com/scarletnx/xspe/issues/1306).
- [ ] **`[Track E]` Trim redundant `UINT64_C` in generated C** ([#3406](https://github.com/scarletnx/xspe/issues/3406)): stop emitting `UINT64_C(...)` in `tools/btil/src/lower.c` for literals that do not need `u64` under C promotion rules.
- [ ] **`[Track E]` Reorganize `docs/`** ([#3407](https://github.com/scarletnx/xspe/issues/3407)): prune outdated docs, relocate arch/machine-specific pages beside `src/isa/` and `src/sys/` `README.md`s, and remove duplicate prose.
- [ ] **`[Track E]` Native-friendly `defhost` argument word widths** ([#3408](https://github.com/scarletnx/xspe/issues/3408), [#117](https://github.com/scarletnx/xspe/issues/117)): let `defhost` use native word widths instead of forcing `uint64_t` (helping 32-bit and 24-bit `s370` ISAs; fixed-width forms suffixed `-32`/`-64`; verify `6502` and `i486`).
- [ ] **`[Track E]` Simplify repetitive Lisp via macros & concise standard symbols** ([#3409](https://github.com/scarletnx/xspe/issues/3409)): collapse boilerplate across `src/isa/` and `src/sys/` with declarative macros and standard concise symbols.
- [ ] **`[Track A]` Solver-priced inline device decode & cDSP 2% audit** ([#1258](https://github.com/scarletnx/xspe/issues/1258), [#1261](https://github.com/scarletnx/xspe/issues/1261)): replace fixed `*bus-inline-decode-max* = 1` in `src/core/mem.lisp` with host cost-model selection and profile the cDSP write handler ([docs/bus.md](bus.md)).

## Phase 3.2 — Medium Difficulty: Buses, Concurrency, LV2 Bring-Up & Declarative Derivation

Core automation, lock removal, platform bring-up foundations, and replacing opaque blobs with declarative code.

- [ ] **`[Track A]` MIPS bus-window symexec & plain-map machines on `defbusmap`** ([#1260](https://github.com/scarletnx/xspe/issues/1260), [#1259](https://github.com/scarletnx/xspe/issues/1259)): teach `guest-mips.lisp`/`mips.lisp` to read the inline window `if` and migrate `gba`, `nds`, `gc`, `md`, `n64`, `psp`, and `ps2` onto `defbusmap`.
- [ ] **`[Track A]` `defbusmap` mirrors, lanes, and bus errors (`ps1`)** ([#3410](https://github.com/scarletnx/xspe/issues/3410)): extend `src/core/bus.lisp` for mirrors/lanes/bus errors and port `ps1`.
- [ ] **`[Track A]` Thread-safe `:sparse` TLB & inline fastmem (`Phee`)** ([#3411](https://github.com/scarletnx/xspe/issues/3411)): make `:sparse` L1 software TLB in `src/core/pt.lisp` concurrent-safe and expand inline fastmem coverage.
- [ ] **`[Track B]` Retire manual `src/rec/` glue & `cmake/recpairs.cmake` pins** ([#2579](https://github.com/scarletnx/xspe/issues/2579), [#2479](https://github.com/scarletnx/xspe/issues/2479)): migrate remaining wrappers onto `define-rec-auto-guest` / `define-auto-regmap` and expand `mipsa64` to `r3000a`, `r5900`, and `allegrex`.
- [ ] **`[Track B]` Parallel JIT compilation & direct block linking (`Phee`)** ([#3412](https://github.com/scarletnx/xspe/issues/3412)): eliminate global `rec_lock` serialisation in `src/rec/` and tighten direct block-to-block linking.
- [ ] **`[Track B]` Track 2 carryover items** ([#1900](https://github.com/scarletnx/xspe/issues/1900), [#468](https://github.com/scarletnx/xspe/issues/468), [#554](https://github.com/scarletnx/xspe/issues/554)): vector placement `2(b)`/`2(c)` ([rec.md](rec.md#vector-registers-from-the-alias-facts)), `core2 -> znver5` 84 scalar dearer plans ([cost.md](cost.md)), optional `:f16` F16C sub-variants, ISA encoded-size facts, and non-x86 `tests/rec` gating.
- [ ] **`[Track C]` Async shader/PSO compilation, DX12 disk caches & presenter replay (`GidoNeon`)** ([#3413](https://github.com/scarletnx/xspe/issues/3413)): wire `progs-disk-*` + `ID3D12PipelineLibrary` on DX12, compile cold shaders/PSOs off the draw thread, and migrate `src/sys/ps3/present.lisp` onto one backend-neutral replay API.
- [ ] **`[Track D]` Thin Lisp-formalised C resolutes & syscall/port-I/O emitter** ([#1323](https://github.com/scarletnx/xspe/issues/1323)): formalize syscall/port-I/O wrappers in Lisp so the lowerer can emit context-aware host calls in recompiled code (proving on DOS port I/O first).
- [ ] **`[Track D]` `XSPE_PLATFORM=lv2` (PS3 GameOS) bring-up & `ppc64be` audit (`Aogo`)** ([#3415](https://github.com/scarletnx/xspe/issues/3415), [docs/ps3-host.md](ps3-host.md#phase-1-lv2-platform-resolute-big-endian-audit-and-sw-bring-up)): `cmake/lv2plat.cmake` (auto `XSPE_HOST=ppc`, freestanding Clang + `ld.lld`, zero PSL1GHT), `tools/ctil/resolute/lv2/`, and `ppc64be` `ctilrt.h` audit.
- [ ] **`[Track D]` Multi-core scheduler concurrency & priced `NTSYNC` (`GidoNeon` + `Aogo`)** ([#3414](https://github.com/scarletnx/xspe/issues/3414)): retire global `sched_lock` across `src/core/sched/` and `tools/ctil/resolute/{unix,win32}`; add Linux `NTSYNC` as a priced sync primitive (usable for non-NT sync too).
- [ ] **`[Track E]` Declarative table generation replacing opaque blobs** ([#3416](https://github.com/scarletnx/xspe/issues/3416)): express hardcoded codec/ISA/sys constant tables as Lisp generation formulas folded by `ctil` at compile time.
- [ ] **`[Track E]` Cache-line-aware solver struct field ordering** ([#3417](https://github.com/scarletnx/xspe/issues/3417)): reorder unconstrained (non-MMIO/non-ABI) structs for least padding + predicted cache-line locality (refcount / optimistic probability heuristic).
- [ ] **`[Track E]` Declarative golden inference** ([#3418](https://github.com/scarletnx/xspe/issues/3418)): infer test expectations declaratively where feasible instead of committing opaque `.out` blobs.

## Phase 3.3 — High Difficulty: New CPU Hosts, Raw-GPU 3D, Media & Netdev

New host codegen targets, raw-GPU 3D bring-up, solver-derived codecs/media, and high-speed host I/O.

- [ ] **`[Track B]` Declarative PPC64 host emitter (`emitppc`/`genppc`) & `cbcaot_ppc64` (`Phee`)** ([#3419](https://github.com/scarletnx/xspe/issues/3419), [docs/ps3-host.md](ps3-host.md#phase-2-declarative-ppc64-host-emitter-jit-and-xcccbcaot_ppc64)): activate `XSPE_CPU_HOST_REC_FAMILY_ppc ppc`, `:ppc64` regmap, `emitppc.lisp`/`genppc.lisp`, `cbcaot_ppc64` + `xcc` PPC64 target (retiring Phase 1 Clang bootstrap), verified on `qemu-ppc64`.
- [ ] **`[Track B]` Declarative A32 host (`XSPE_HOST=a32`) & `cbcaot_a32`** ([#3420](https://github.com/scarletnx/xspe/issues/3420), [docs/todo/host.md#a32-host](todo/host.md#a32-host)): finish `a32` isel/cost/enc, `emita32`/`gena32`, `cmake/androidapi.cmake`, and `cbcaot_a32`.
- [ ] **`[Track B]` Intel Goldmont microcode ISA** ([#3425](https://github.com/scarletnx/xspe/issues/3425)): formalize Intel Goldmont microcode as a bidirectional ISA in `src/isa/goldmont/`.
- [ ] **`[Track C]` Unified declarative 3D on raw GPUs (`i915` 3D, `amdgpu`, `adreno`, `nvrm`, `d3dkmt_nv`)** ([#3421](https://github.com/scarletnx/xspe/issues/3421), [#574](https://github.com/scarletnx/xspe/issues/574), [#1022](https://github.com/scarletnx/xspe/issues/1022)): complete `i915` 3D GFX + all abstract `core:gfx` features across raw GPU presenters, retiring CPU `swraster.lisp` fallback and moving toward 100% native console GPUs (usable as host too).
- [ ] **`[Track C]` Raw RSX presenter (`XSPE_GPU=rsx`) & Cell SPU worker offload** ([#3422](https://github.com/scarletnx/xspe/issues/3422), [docs/ps3-host.md](ps3-host.md#phase-3-raw-rsx-presenter-and-spu-offload)): NV40/RSX FIFO + `grv` lowering and user SPU worker slots in `src/core/par.lisp`.
- [ ] **`[Track C]` Solver-derived texture decoders, encoders & transcoders** ([#1306](https://github.com/scarletnx/xspe/issues/1306), [docs/transcode.md](transcode.md)): Khronos Data Format declarative layer, SAT-proved BC1–BC5 decoders (BC1 first), `grv` BC6H/BC7/ASTC/ETC codecs, and fused ASTC↔BC7 transcoders.
- [ ] **`[Track C]` Derived H.264 decode, Vulkan Video, i915 ASTC spilling & last input shims** ([#1333](https://github.com/scarletnx/xspe/issues/1333), [#3423](https://github.com/scarletnx/xspe/issues/3423), [#1301](https://github.com/scarletnx/xspe/issues/1301), [#1330](https://github.com/scarletnx/xspe/issues/1330)): replace hand-written H.264 decode control in `medmfx.c`, add Vulkan Video in the `vulkan` resolute, add i915 `grv` spilling for ASTC, and retire Cyber keyboard / `host-pointer` shims.
- [ ] **`[Track D]` `XSPE_PLATFORM=web` (WASM + WebGPU) & native macOS / bare-metal resolutes** ([#522](https://github.com/scarletnx/xspe/issues/522), [#530](https://github.com/scarletnx/xspe/issues/530), [#2034](https://github.com/scarletnx/xspe/issues/2034)–[#2036](https://github.com/scarletnx/xspe/issues/2036), [#467](https://github.com/scarletnx/xspe/issues/467), [#176](https://github.com/scarletnx/xspe/issues/176), [#760](https://github.com/scarletnx/xspe/issues/760)).
- [ ] **`[Track D]` Raw direct `netdev` & `io_uring` capabilities** ([#3424](https://github.com/scarletnx/xspe/issues/3424), [docs/vnet.md](vnet.md)): low-overhead direct `netdev` host networking and expanded `io_uring` async I/O/wait paths.

## Phase 3.4 — Very High Difficulty: Universal Compiler, All-ISA Sweeps, Multiplexer, DirectX & Hypervisors

Deep compiler, solver, multi-silicon orchestration, and hypervisor milestones.

- [ ] **`[Track B]` `xcc + cbcaot` beats or ties LLVM on all tests & benchmarks** ([#3063](https://github.com/scarletnx/xspe/issues/3063), [#214](https://github.com/scarletnx/xspe/issues/214), [#967](https://github.com/scarletnx/xspe/issues/967), [#851](https://github.com/scarletnx/xspe/issues/851)): match or beat Clang ThinLTO across optimization suites and real console workloads via shared passes across all targets.
- [ ] **`[Track B]` Universal compiler (`xcc` multiplexing, C++23, GCC torture & Linux)** ([#3426](https://github.com/scarletnx/xspe/issues/3426)): multi-target multiplexing with zero single-target cost, C++23 frontend, GCC torture test (GNU C extensions/arch-specifics filtered) across all targets, and compiling Linux.
- [ ] **`[Track B]` 100% native bidirectional CPU ISAs (guest/host + assembler) & `M×N` / `(M,N)×(X,Y)` sweeps** ([#3427](https://github.com/scarletnx/xspe/issues/3427)): 100% native CPU on all consoles (usable as host too), derived assemblers for every ISA, and full `M×N` and `(M,N)×(X,Y)` guest/host validation sweeps.
- [ ] **`[Track B]` ScarletNX optimisations as priced solver strategies** ([#3428](https://github.com/scarletnx/xspe/issues/3428)): formalize known ScarletNX optimisations as optional solver strategies rather than hardcoded paths.
- [ ] **`[Track C]` General abstract-GFX / multi-GPU / NPU multiplexer, ROP compute & sync solver** ([#3429](https://github.com/scarletnx/xspe/issues/3429)): untie "hybrid Voodoo/CPU" hardcodings so any GFX participant is multiplexed uniformly; fill missing hardware features (e.g. mesh shaders on older cards); exploit fixed-function GPU units (ROPs accelerating compute); 100% native console NPUs (usable as host too); multi-GPU multiplexing, low-cost sync, and efficiency-weighted sync solver offloading non-frame-waited compute to NPU / iGPU / second dGPU / CPU.
- [ ] **`[Track C]` Instanceable DirectX ISA family & DirectX 6.0** ([#3430](https://github.com/scarletnx/xspe/issues/3430)): unify DirectX 12.X, DirectX 12, DirectX 8, and new DirectX 6.0 as models of one instanceable DirectX family.
- [ ] **`[Track C]` Official AMD WDDM & Intel WDDM raw GPU backends** ([#3431](https://github.com/scarletnx/xspe/issues/3431)): native Windows WDDM KMD paths for AMD and Intel (externally gated on RE'd KMD specs).
- [ ] **`[Track D]` Host hypervisor backends (LLE / MLE)** ([#3432](https://github.com/scarletnx/xspe/issues/3432), [#1928](https://github.com/scarletnx/xspe/issues/1928), [#760](https://github.com/scarletnx/xspe/issues/760)): KVM (Linux), Hyper-V (Windows), bhyve (FreeBSD, NetBSD, Solaris), Hypervisor.framework (macOS, iOS), and raw/bare-metal per-vendor / UEFI.

## Phase 3.5 — Frontier & Flagship Milestones (`phase-2`)

Console semantics, Amberlith verification, and end-to-end flagship milestones running in parallel under `[Phase 2]` prefixes:

- [ ] **`[Phase 2]` S370 LLE machine boots MVS 3.8 and MUSIC/SP** ([#3433](https://github.com/scarletnx/xspe/issues/3433)).
- [ ] **`[Phase 2]` PS3 LLE boots Red Ribbon Linux** ([#3434](https://github.com/scarletnx/xspe/issues/3434), [#988](https://github.com/scarletnx/xspe/issues/988)).
- [ ] **`[Phase 2]` PS3 HLE beats RPCS3 in performance and compatibility** ([#3435](https://github.com/scarletnx/xspe/issues/3435)).
- [ ] **`[Phase 2]` Replace ScarletNX handwritten core with an `xspe`-generated core** ([#3436](https://github.com/scarletnx/xspe/issues/3436)).

## Shared Coordination Rules

1. **Scoped tests and shared caches only:** Run tests via `tools/ci/run-tests.py` (`origin/main..HEAD` or `-R REGEX`) with external shared caches (`-C cmake/dev-cache.cmake`); never run bare `ctest` (`xspe_ctest_scope`).
2. **WIP cap (`1–2` active PRs per track):** Only active/in-flight PRs count; `parked` drafts do not count. Pull the next checklist item only after the active PR lands.
3. **PR contract and prefixes:** Follow [`.github/PULL_REQUEST_TEMPLATE.md`](../.github/PULL_REQUEST_TEMPLATE.md) (`Signed-off-by` only), prefix PR titles with `[Phase 3]`, `[Track A]`, `[Track B]`, `[Track C]`, `[Track D]`, `[Track E]`, or `[Phase 2]`, and check **`[track]`**. Touching another track's paths requires citing the owning track's ack in `## Summary`.
4. **Static CI gates:** Every PR passes `tools/ci/check-placement.py --base origin/main` (`src/isel/` net ≤ 0, thin-only ceilings), `tools/ci/check-pairings.py`, `tools/ci/check-sys.py`, `tools/ci/check-arch-boundary.py`, `tools/ci/check-getenv.py`, and `tools/ci/check-docs.py --docs-only`.
5. **Shared goldens:** A golden belongs to the PR moving it; if two PRs touch the same golden, the second rebases and re-runs after the first merges.
6. **Broken `main` tests:** Report any broken `main` test and fix it before marking any PR Ready; do not bisect solely to find a culprit unless asked.
7. **Bring-up gate:** New host/platform bring-up PRs merge on zero regressions across existing PC/Android suites; partial hardware results are documented in the PR body, not blockers.
