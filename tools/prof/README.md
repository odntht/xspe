# `tools/prof/` — Cross-Console & Cross-GPU Profiling and Debug CLI

Pure Python 3 standard-library tools (zero third-party packages, Windows/Linux/macOS)
for analyzing runtime performance, running A/B/B/A interleaved benchmarks, and
inspecting guest binaries and traces across every `xspe` console target (`nx`,
`ps3`, `wii`, `gc`, `n64`, `ps1`, `psp`, `gba`, `dos`, etc.) and host GPU backend
(`vk`, `dx12`, `mtl`, `sw`).

## Tools

### 1. `analyze_stats.py`

Parses `prof:` `--stats` lines, `--log 1..4` frame lines, and ScarletNX-style
`--stats` output. Reports frame-time stats (`avg`, `p50`, `p95`, `p99`, `min`,
`max`, slow-frame %), `finish`/`wait`/`upload`/`dispatch` totals, top slow
phases/sites, and exact A/B deltas.

```sh
# Single log (auto-detects console & GPU backend from log hints)
python3 tools/prof/analyze_stats.py run.log
python3 tools/prof/analyze_stats.py run.log --console nx --gpu vk --json

# A/B comparison across any backend or target
python3 tools/prof/analyze_stats.py --compare baseline.log candidate.log
python3 tools/prof/analyze_stats.py --compare wii_vk.log wii_dx12.log --slow-ms 16.67 --json

# Export Perfetto / Chrome Trace (chrome://tracing) JSON timeline
python3 tools/prof/analyze_stats.py run.log --chrome-trace trace.json
```

### 2. `profile_run.py`

Cross-platform runner for any `xspe` kit (`kit.<machine>.<mode>`) with the
A/B/B/A interleaved protocol (`--runs N --interleave --compare-bin`) to cancel
thermal and clock drift. Captures wall time, CPU time, peak RSS (POSIX `resource`
/ Windows `GetProcessMemoryInfo` via `ctypes`), and summarizes `prof:` output via
`analyze_stats.py`.

```sh
# Preview A/B/B/A schedule without running or needing a game dump
python3 tools/prof/profile_run.py --kit kit.nx.lle --compare-bin kit.nx.lle.cand \
    --gpu vk --runs 2 --interleave --dry-run

# Profile across consoles and GPU backends
python3 tools/prof/profile_run.py --kit kit.ps3.lle --gpu vk --image game.elf --runs 2
python3 tools/prof/profile_run.py --kit kit.gc.lle --gpu dx12 --image demo.dol --runs 2 --json
python3 tools/prof/profile_run.py --kit kit.wii.lle --gpu mtl --image test.elf --runs 1
python3 tools/prof/profile_run.py --kit kit.nx.hle --gpu sw --image test.nro --runs 1
```

### 3. `debug_inspect.py`

Unified cross-console binary and trace inspection CLI:

```sh
# 32/64-bit LE/BE ELF summary (PS3 PPC64 BE, Wii/GC PPC32 BE, PSP MIPS LE, NX AArch64 LE, x86/x64)
python3 tools/prof/debug_inspect.py elf-summary path/to/guest.elf
python3 tools/prof/debug_inspect.py elf-summary path/to/ps3_app.elf --json

# Group --watch / --watch-pa / --log traces by PC, address, SVC, or device
python3 tools/prof/debug_inspect.py watch-filter trace.log --group-by all --top 15
python3 tools/prof/debug_inspect.py watch-filter trace.log --group-by pc --filter nvn

# Audit src/sys/nx/ and src/os/horizon/ for NVN hooks, SVCs, IPC commands, stubs, UNVERIFIED
python3 tools/prof/debug_inspect.py nvn-audit .
python3 tools/prof/debug_inspect.py nvn-audit . --json
```

### 4. `symbols.py`

Cross-arch pure-Python ELF symbol resolver for 32/64-bit LE/BE guest binaries
(ARM64/NX, ARM32, PPC32/64 GC/Wii/PS3, MIPS N64/PS1/PSP, x86/x86-64, RISC-V, SH4).
Reads `.symtab` and falls back to `.dynsym` when stripped.

```sh
# Resolve raw PC addresses (exact or nearest symbol+0xoffset)
python3 tools/prof/symbols.py lookup guest.elf 0x00401000 0x00401028 --base 0x00400000
python3 tools/prof/symbols.py lookup guest.elf 0x00401028 --json

# Annotate hex addresses inside profile.txt or watch logs
python3 tools/prof/symbols.py annotate guest.elf profile.txt --base 0x00400000

# List symbols with optional substring filter and limit
python3 tools/prof/symbols.py list guest.elf --filter render --limit 20 --json
```

### 5. `compare_runs.py`

Cross-console, cross-GPU A/B regression gate and scorecard CLI. Reuses
`analyze_stats.py` directly to compare baseline vs candidate `--stats` logs and
flags regressions in average frame time, slow frames, or skipped dispatches.
Exits `0` on `PASS`, `1` on `REGRESSION`, and `2` on invalid input or empty
logs.

```sh
# Text scorecard (default thresholds: +5% frame time, +0 slow frames, +10% dispatch skips)
python3 tools/prof/compare_runs.py baseline.log candidate.log

# GitHub-ready markdown table for PR comments
python3 tools/prof/compare_runs.py base.log cand.log --format markdown --label "nx/vk"

# Structured JSON with custom thresholds
python3 tools/prof/compare_runs.py base.log cand.log --format json \
    --max-frame-regression-pct 3.0 --max-slow-delta 1 --max-skip-regression-pct 5.0
```

### 6. `guest_cost.py` (with `marks.c` and `isadump.lisp`)

Where a recompiled guest's time goes, for every guest of a kit that exists: no build of its own, no root, no counter in a
block. Linux on x86-64, an AMD core with IBS. It says each guest's share of the cycles, its blocks' length and what ends
them, host instructions a guest instruction (body, prologue, exit and links apart), the guest instructions that cost most,
those that go to the interpreter, and how much of a body only moves guest state.

```sh
# 30 s of a run, from the first line of the kit's output that matches; --build: the tree the kit was built in
python3 tools/prof/guest_cost.py run --out DIR --build BUILD --when '^frame ' --seconds 30 -- BUILD/kit.gba.arm7tdmi.hle --headless game.gba
python3 tools/prof/guest_cost.py report DIR --top 10
# how often the instructions of a name ran (a frame too), and the host code of the hottest one
python3 tools/prof/guest_cost.py report DIR --count '^(stlr|dmb)' --code 'subs-addsub-imm-64'
```

Host instructions a guest instruction are ratios inside a block and do not depend on the machine's load; shares of cycles do
a little. How often an instruction ran is the kit's own count, shared out by the samples; the report says both.

## Running the Unit Tests

```sh
python3 -m unittest discover -s tests/tools -p 'test_prof*.py' -v
```
