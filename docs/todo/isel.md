<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

# Open work: instruction selection and recompilers

Back to [docs/todo.md](../todo.md).

## The bus

The bus layer is in [docs/bus.md](../bus.md). These items come from the work that put every ISA on `defbus` and the
map's window inline in every access.

1. **The whole device decode inline, for maps with more than one device.** Today only the window compare is
   inline (`*bus-inline-decode-max*` is 1 in `src/core/mem.lisp`). The window alone already gives the time of a
   build with no bus on the cDSP interpreter, and a full decode adds each device's compare at every access site.
   Proposal: do not inline the decode with a fixed limit. Let the solver price the window alone against the full
   decode for each map, with the host's cost model, and choose.
2. **The hand-written buses that are plain maps, on `defbusmap`.** The buses of the PS1, PS2, PSP, N64, GBA, DS,
   GameCube and Mega Drive are hand-written, so their accesses are always calls and get no inline window. Port the
   ones that are a plain map. The PS1's mirrors, bus errors and lanes do not fit `defbusmap` today: describe what
   they need first.
3. **The MIPS recompiler and the window.** The recompiler's symbolic execution (`src/isel/guest-mips.lisp`,
   `src/rec/mips.lisp`) takes `(mips-bus-readN va)` as an effect it cannot see into. Teach it to read the
   window's `if` before a MIPS machine (the PS1, PS2, PSP, N64) gets a `defbusmap`; without it, a MIPS map
   breaks that pair.
4. **The 2% that stays on the cDSP interpreter.** With the window inline, the bench gave the no-bus time on the
   tree it was measured on (2.80 s), but 2.88 s against 2.81 s on a later main. The bench's addresses are above
   the window, so the cause is not the VTCM's compare. Profile the memory write handler of a kit with the bus
   against one without it (`kit-ram` and `kit-nobus2` in the bench folder of that work) before more maps use
   the window.

## The CPU shader path (grvx64)

1. **AVX-512.** x86-64-v4 uses the AVX2 class with v4 prices. EVEX forms, 16 lanes and k masks need a 16-lane
   frame, and the frame contract is 8 lanes. Proposal: keep 8 lanes, and add EVEX 256-bit tiles (for example
   VPLZCNTD for clz) only when a v4 host can run the tests.
2. **Legacy BLENDVPS** (SSE4.1, fixed XMM0) is not used; v2 uses the 3-operand xor blend. Proposal: keep it (one
   back end, no fixed-register handling) unless a benchmark shows a gain.
3. **A dynamic CPU build uses the v1 class** (4 lanes) with no run-time dispatch. Proposal: keep it until a
   measurement shows a gain.
4. **VP decisions, each with a proposal:** branches are predication; add γs that skip untaken regions only when
    a profile shows it matters. Dynamic cbank (a0-relative c[]) is a call-out; a VPGATHERDD plan on AVX2. BRA
    stays refused (Cg does not emit it). The cache key hashes all 2176 program words plus start and limit; keep
    it unless the per-draw hash shows in a profile. BRB/CLB bits are run-time values, not in the key; keep (one
    compile serves every pattern). The presenter zeroes sh-const 1872..2047 (FP-RUN's constants) so c[468..511]
    read 0 as in VP-RUN: confirm. The step-limit check inside loops matches VP-RUN exactly; drop it only where
    the trip bound proves the limit unreachable.

## Frames and the guest stack

* **A recompiler for the x86-64 guest.** The PS4's and the PS5's code runs in the interpreter only. The facts of
  `src/isa/x86/frame.lisp` (leaf frames; docs/relaxations.md) wait for it: an x86-64 to x86-64 pair, or an AOT path
  over a module's FDE ranges (rec.md, "Frames from .eh_frame").
* **Cold landing pads in an AOT recompiler.** `x86-frame-cold` gives each function's cold code; the AOT path (not
  there yet) compiles a landing pad and what only it reaches as one jump into its run-time path (the JIT or the
  interpreter), and its test throws and catches through a module of ours against the interpreter.
* **Frames of non-leaf functions.** `x86-frame-scan` stops at a call. To go on, the callee's facts must say which
  argument registers and which part of the caller's stack (above its CFA: the stack arguments) it reads, and that it
  keeps the callee-saved registers (its own CFI says where it saves them). With those, the caller's frame below the
  outgoing arguments stays private across the call.
* **The direct guest stack** ([#1281](https://github.com/scarletnx/xspe/issues/1281), docs/relaxations.md, "The guest stack is always ours"). The declaration
  (`XSPE_MACHINE_ABI`, `XSPE_MACHINE_STACK_RAM`, `src/core/abi.lisp`) and the PS1 are done. Open:
  1. **A64 (the Switch).** ([#1281](https://github.com/scarletnx/xspe/issues/1281)) A thread's stack is memory the HLE kernel gives (`src/os/horizon/kernel`): declare its
     range, and in `src/rec/a64.lisp` hold SP's host address in the `:stack-host` register (RBP) the way
     `mips.lisp` does, its accesses `[rbp + off]` without the wide space's mask. First measure how many accesses
     are through SP on a game (the PS5's eboot has 26 % through RSP).
  2. **The host's stack pointer for the guest's.** `regmap-stack-host` gives RBP because a block's host calls (the
     interpreter's step, a device) would run on the guest's stack. An emitter that switches to a host stack around
     each call (the host's RSP saved in the context) could hold the guest's stack pointer in RSP and its frame
     pointer, where the CFI says a function keeps one, in RBP.
  3. **The other guests**, from rec.md and the code; none takes it by declaration alone today:
     * *N64* (VR4300, `mips.lisp` + `n64.lisp`): the same glue; needs `XSPE_MACHINE_STACK_RAM` (KSEG0 RDRAM, 4 or
       8 MiB), and the three machine hooks the PS1 has in `ps1.lisp` (`rec-sp-mode` in its run loop,
       `rec-stack-store-check` on its 32768 code lines, the link guard), plus `sp` as a sign-extended 64-bit
       register (the range test on its low word and its sign). A TLB-mapped stack stays generic.
     * *PSP* (Allegrex, `psp.lisp`): the same three hooks; its ABI (the PSP's EABI-like convention: `$4`-`$11`
       arguments) needs a `defabi`; user RAM at 08800000h in a power-of-two range (08000000h + 32 MiB).
     * *PS2* (R5900, `ps2.lisp`): the same hooks and an EE ABI `defabi` (64-bit registers); stacks in the
       scratchpad (70000000h) are common and would take the generic way.
     * *PPU* (PS3, `ppc.lisp`): its map is already flat (`[r9 + (wrap 32 a)]`, no RAM test), so the gain is one add
       an access; needs the ppc glue to follow r1 (`ppc64-elf` is declared).
     * *Gekko* (GameCube): no load or store has a plan yet (every access through the bus behind the BATs): first
       plans for loads and stores.
     * *Vita* (A32 → x86-64, `a32x86.lisp`): `aapcs32` is declared; the glue would follow R13 as `mips.lisp`
       follows `sp`, and the Vita's memory map must give the stack's range.
  4. **`XSPE_MACHINE_ABI` for the rest**: the PSP, the PS2, the GameCube and the Wii (PowerPC EABI), the Xbox (the
     i386 conventions of `src/sys/xbox/kernel/abi.lisp`) have no `defabi` yet; the HLEs of the PS3 (`lv2/abi.lisp`),
     the Xbox, the Vita, the PSP and the Switch (`nn/hook.lisp`) still read their own register lists, to be moved
     onto `abi-args` / `abi-results` when each is next touched with its tests (the PS4/PS5's `*hle-arg-regs*`, the
     CFI reader's stack pointer and the host register map already read `abi.lisp`).
* **Stale x86 goldens ([#961](https://github.com/scarletnx/xspe/issues/961))**: `x86_vec`, `x86_semall`, and the isel x86 tile goldens (`isel_x86alltiles`,
  `isel_x86tileof`, `isel_x86tiles`) were not rerun after the new forms.
* **Recompiled tests on the build's own CPU** (b09beb74b, WIP): the rec tests that run native code now load
  `XSPE_X86_BUILD` instead of the all-features `hostall.lisp` (the SIGILL of `rec_a64_x86`: a `vmovdqu64` on the
  i5-9400), and `rec-vmove-form` picks moves by their forms' CPUID tags. Open: run `rec_a64_x86`, `rec_cbc_x86`,
  `rec_vr4300_x86`, `rec_rsp_x86`, `rec_r3000a_ps1`, `rec_vmoves` to the end (each over 40 min of ctil from an empty
  plan cache), update moved counts, confirm `rec_cbc_x86`'s SIGILL had the same cause. Host features still tested by
  name: `src/isel/x86.lisp` (two places) and `src/rec/spux86m.lisp`; make them read the forms' tags.
* **A64 direct stack, groundwork**: 25-36 % of a Switch game's memory accesses go through SP (4 dumps,
  `~/.cache/ehframe/a64/count.sh`), 11-18 % of them pre/post-indexed. `isel:guest-effects` gives "base + constant"
  and the SP write-back but refuses `stp`; the shared stack code would be a new file used by the MIPS glue
  (`define-mips-block-glue`) and `define-rec-guest`. Decide first: a shared emit path from those facts, or an SP
  memory model in isel (new plan searches).

## Shared hooks: left when sce-hooks stopped (2026-12-10)

1. The recompiler's call glue (`REC-CALL-DECIDE`, `src/rec/n64.lisp`) does not use the hooks' clobber sets yet
   (6af178891, WIP); `rec_vr4300_ultra` and `rec_vr4300_x86` were not rerun after it.
2. One solver strategy (docs/rec.md, "Solver strategies"): the fold, `REC-CALL-DECIDE` and dethunking out of
   `src/rec/mips.lisp` into the shared layer; `DEFINE-MIPS-FOLD` as a fold built from any ISA's description, no
   per-ISA cases; dethunking of ret-only, jump-only, call-then-ret, chains, register-constant calls and rewritten
   thunks (inlined by the `:inline` cost decision, also for devirtualised slots), tested on MIPS and A64.
3. **RTTI and devirtualisation follow-ups** (the reader `src/core/rtti.lisp`, fold `src/rec/devirt.lisp`, and
   `:via :vtable` landed; docs/rec.md, "Devirtualisation"). Left:
   - the guarded call is in place (`define-rec-guest-devirt`, x86-64's exit; docs/rec.md, "Devirtualisation"):
     a machine declares its fold once its loader feeds the reader (the PS3's does: its PPU first, devirt.lisp then
     in its build's files); the A64 host's and IA-32's exits (their own price, the known-pc link); the target into
     the same call decision as a static call's (item 2: dethunking, `:inline`);
   - slots to recompiled entries (docs/relaxations.md, "Function entries are function starts");
   - the loaders give the reader its ranges and symbols, each machine its `define-rtti`: the PS3's executable is
     fed (`src/sys/ps3/loader/rtti.lisp`, through `define-rtti-symbols`, `src/lib/rttisym.lisp`); left: the PS3's
     PRX modules (loaded and unloaded at run time), Horizon's NSO/NRO loader (the `_ZTV` exports and the type_info
     classes' `_ZTV` imports, read once the modules are relocated), Orbis's, the Vita's;
   - `:via :vtable` in a platform's ways (the Switch's `*hook-nx-vias*`) and its install (the slot rewrite);
   - the fold made for the other ISAs whose symexec it reads (PowerPC, A32, x86-64: its memory operands through
     ModRM are not one GPR plus a constant yet);
   - the PS2's/PSP's g++ 2.x object model, if a source is found (mips-o32 has `:object-model nil`); the relative
     vtable variant has no test image yet; MSVC 32-bit (absolute references, no pSelf) is not described;
   - the reader's lookups are linear (a class, a vtable by address): a table by address before a game's
     thousands of vtables are read at load time.
4. The libultra sites and calls measured on a real N64 game with the n64 kit.
5. `hook-layout` under the ABI `none`: no facts (a hook there must declare `:clobbers`, already refused otherwise).
6. Syscall-like hooks: the bound site's host code (a jump to the hook's own entry, guarded on the
   program-patchable table entry still being the HLE's) and the dispatch's dead writes dropped (t2's target, t1's
   selector in the delay slot: caller-saved under the ABI, nothing before the call reads them; the `rand` stub
   `addiu $10,$0,160; j $10; addiu $9,$0,47` compiled with no write to $9/$10), in the shared strategy (the delay
   slot from `defcontrol` :delay). Decision and counts are in place (docs/rec.md, "Syscall-like hooks").
7. Invariant registers in the generic fold (user, 2026-12-10): registers with a value known at load (the PS-X
   EXE header's gp0 at +14h [PSXSPX] "CDROM File Formats"; a MIPS ELF's `_gp`; PowerPC EABI's r13/r2 small-data
   bases `_SDA_BASE_`/`_SDA2_BASE_` on the GameCube/Wii; the PS3's TOC r2 per module from the OPD; an ARM static
   base) or set once and kept (learnt the first time the program sets it). The loader declares them in hle mode
   only (mle/lle keep nothing unless observed); `src/core/abi.lisp`'s reserved registers (gp, TOC, SDA) name the
   candidates. The fold seeds every block with them, so `lw $x,off($gp)` is a constant-address access. Guarded:
   a write to the register (seen when a block is formed, or from an HLE body or exception path) drops the fact and
   the blocks compiled under it (the code-line/inline-site mechanism), or the block checks the register at entry
   where the solver judges that cheaper. Generic: core/fold read the facts, platforms declare them. Docs: rec.md
   "Solver strategies", relaxations.md (if broken: none, guarded; cost: recompiles when it changes). Measure on a
   PS1 game: $gp-relative accesses, and how many became constant-address.
8. Failing on main when sce-hooks stopped, not from its change: `ps5_pad`, `ps5_audio`, `ps5_rudp`, `ps5_fiber`
   (ctil: `HLE/..._NID_POSTFIX` / `HLE/NID-...` have no runtime definition), traced to the "_nid_postfix names
   registered under the plain name's NID" change.

## MIPS -> x86-64 recompiler flaws (branch mips-flaws, stopped 2026-12-11)

Measured on Vib-Ribbon (Europe), 3000 frames, `game.pad`, in the configuration of docs/rec.md ("Measuring"):
user 15.24 s and 15.08 s (two runs; instructions 926897460, draws 1081686, pixels 407199709, flips 2411, BIOS
calls 451710). pmcstat (3.5 M samples): the recompiled code is 9.3% of the time; with the interpreter calls it
makes, 26%. The rest is the run around the blocks. Register jumps in blocks (`ad4b3f65f`) and delay-slot loads/stores (`738cb676c`) have since landed (see also [#672](https://github.com/scarletnx/xspe/issues/672));
the remaining flaws below are open, with the first written but not verified.

1. **Time charged per instruction after the block** (`rec-account` 20.5%, `fetch-cycles` 14.8%, part of
   `ps1-cpu-charge` 4.4%): each native instruction's fetch goes through the I-cache model in C, one call each,
   with ctil's 128-bit checked arithmetic (`*now*` added without `wrap`, `fetch-cycles` returning an untyped sum).
   WIP (not built into a run, not tested): a whole block charged at once where its fetches cost one known value
   (`r3k-icache-hits-p`, `sys.ps1::fetch-run-cycles`). Left: verify identity and time; type `fetch-cycles` and the
   run loop's `(+ *now* worst)` so that ctil emits 64-bit code; the notion as a declared fact (a machine's "run of
   fetches is steady" test) for the other machines that charge time (MD, GBA, DS).
2. **The run loop per block** (`ps1-run` 17%): 42.8 M entries, only 16.6 M through links. The block table probe
   (`rec-slot`) misses the data cache (a 2^20-slot table); `rec-may-run-p`, `rec-code-check`, `rec-sp-mode` run
   every entry.

3. **Stores in blocks call the interpreter** ([#672](https://github.com/scarletnx/xspe/issues/672)) but those through `sp`: the PS1 gives `define-rec-ram-write` no step.
   The PS2's steps fit (`(:code :sys.ps1)` after the RAM steps); `rec-step` must then leave the block after an
   interpreted instruction that sets SR.IsC, so that native stores and loads never run isolated.
4. **Device exits and steps for events** ([#672](https://github.com/scarletnx/xspe/issues/672)): 13.8 M device exits and 33.5 M steps for an event (80 M stepped in all).
   Polling loops on I_STAT/GPUSTAT go block, exit, step, block. The N64 counts the turns of a loop that only waits
   (`src/core/waitturn.lisp`), as its devices are declared. Open: the PS1's devices in that form, and a register that
   says when it changes next, as most of these loops also ask timer 1, which moves with time.
5. **Load delay through the state** (example: `lw v0,16(sp); nop; addiu v0,v0,-1`): each load writes ldv and ldr,
   and the next instruction copies ldv to lfv and the GPR and clears ldr: five memory operations per load. The
   ldr writes are dead when the landing is in the same block; the value is already in a host register.
   Generic: dead state writes over `defcontrol` :load-delay (block.lisp's `define-rec-fields-backward`).
6. **Aliases flushed before every access**: `rec-flush-dirty` runs on the fast path of each load and store; only
   the interpreter's way needs the state. Move the flush into the out-of-line path (mips.lisp).
7. **Code-line test on each store through `sp`** (lea, sub, shr, movabs, cmp per store): hoist one test per block
   for the lines its `sp` offsets touch, or a relaxation that the stack range holds no code.
8. **Branch condition through memory**: SETcc, store to nnpc, reload, NEG/AND/ADD, three stores of pc/npc/nnpc.
   The condition could stay in a register (CMOV or Jcc) when the slot is native.
9. **Links reload everything**: a link pops, jumps, and the next block pushes, loads its aliases and computes the
    stack host register again. A loop of two blocks pays this each iteration (a busy-wait counter loop is the
    hottest recompiled code, 2.1%).
10. **No store-to-load forwarding** (`sw v0,16(sp); lw v0,16(sp)`): open in docs/rec.md "Solver strategies".
11. **Constant addresses not folded**: `lui v0,0x8004; lw v0,0x2968(v0)` writes v0's constant back, adds the
    offset and runs the RAM range and alignment tests at run time, though the fold knows the address. The fold's
    known values should reach the address plan (the RAM tests then hold at translation time). `$gp`: the game's
    `gp` is 0 at Exec (the BIOS log), so item 7 of "Shared hooks" gives nothing here.

## Recompiler strategies

The audit is docs/rec.md, "Solver strategies". Each step is one commit with no change of behaviour, verified by
the rec tests of each recompiler it touches. The shared code reads declared facts only, never which ISA, host or
console it is.

Steps 1 to 10 landed (2026-12-10); address-keyed run loops, block-boundary state, step bodies and summary lines
are complete. What is left of the remaining items:

1. **Code lines**: done for the N64, PS1, PS2 and PSP (`define-code-watch`, core/mem.lisp;
   `define-rec-code-check`, block.lisp). Open: the GameCube (`sys/gc/bus.lisp`, its own `define-code-lines`), the
   Mega Drive (`sys/md/mem.lisp`), the GBA and the DS (their `bus.lisp`): each keeps its own protocol.
2. **Budget-fit run loop**: done for the PS2 and the PSP (`define-rec-slice-steps`, block.lisp). Open: the N64's
   and the PS1's loops (time budgets; the N64's self-loops and RSP thread).
3. **The npc walk of block ends**: done for A64 and cbc (`rec-names-npc-p`, `rec-always-raises-p`). Open: the
   PPU's predicate reads its effects list (PPU-WRITES), which also finds its HLE hooks.
4. **Memory access lowering**: done for the PS1, PS2 and PSP (`define-rec-ram-read`, mips.lisp). Open: the N64's,
   which needs a sign-extension step and the byte swap on both hosts.
5. **Flag liveness**: the backward pass is block.lisp's (`define-rec-fields-backward`), A32 gives its hooks. Open:
   PPC CR/XER, A64 NZCV, m68k CCR to give the hooks.
6. **Idle loops**: what one turn proves is `src/core/waitturn.lisp`'s, for any ISA and machine; the N64's only use.
    Cycle accounting stays glue: the PS1's and the Mega Drive's share no step (docs/rec.md).
7. **AOT value numbering** (`aot.lisp`): done. Purity (no effect, no raise, no memory order) and the operands
    come from each instruction's description (`define-aot-vn`, isel's `guest-writes`), a node's operation is the
    instruction's meaning; the floating-point instructions and sext64 join the pass (`rec_aotvn`).

**Test status (2026-12-10, one batch, fbsd-srv i5-9400).** Pass: rec_vr4300_x86 (47 s from empty caches, 8.5 s
warm; it ran over 69 minutes on one core before the PCLMULQDQ tile cap and the ctil EQUAL fix), rec_vr4300_i486,
rec_vr4300_ultra, rec_rsp_x86, rec_vmoves, rec_threads, rec_search, rec_r3000a_ps1, rec_m68000_md, gc_rec, gc_rec_same,
gc_code, gba_rec, gba_rec_same, gba_rec_lines, gba_rec_links, nds_rec, nds_rec_links and nds_rec_same (the GBA's and
the DS's after the kit.cmake fix for guest-a32.lisp). Golden differences: rec_a64_x86, rec_cbc_x86, rec_diff,
rec_r5900_ps2 and rec_allegrex_psp. In each one, every program still says "same" (the recompiled run equals the
interpreted one), but the random programs differ from the golden's. Their output is byte for byte the same as on
main with the build fixes alone (no extraction), so the strategies did not change it. The cause is b09beb74b: the
rec tests now take the build CPU's selection (XSPE_X86_BUILD: skl cost model, no AVX-512), so the covered
instructions, and with them the programs the tests draw, follow the machine. Open: decide whether those goldens are
remade per machine, or whether the program draw is made independent of the plans. b09beb74b's AVX-512 SIGILL is
gone: rec_a64_x86 and rec_cbc_x86 run to the end on the i5-9400. rec_a64_x86 takes 35 to 40 minutes: A64-NAMES
(tests/rec/a64diff.lisp) canonicalises every covered instruction again for each random instruction.

Not in this list: the fold, the call decision, dethunking and hooks (sce-hooks); the direct stack and leaf frames
(ehframe-leaf).

## Open GitHub issues

- [#124](https://github.com/scarletnx/xspe/issues/124) — rec: the PPU's blocks fill the 256 MiB code region in about 40 minutes of a game's battle
- [#159](https://github.com/scarletnx/xspe/issues/159) — isel: fewer per-architecture pair files, the covers derived by the engine (`src/isel/`, `src/isel`)
- [#199](https://github.com/scarletnx/xspe/issues/199) — rec: lossy run-time cost model from a build-time MCMC table
- [#329](https://github.com/scarletnx/xspe/issues/329) — Static IR constraints and extraction contracts for closer-to-optimal superoptimization (`src/isa/`)
- [#342](https://github.com/scarletnx/xspe/issues/342) — spu, x86: remaining native SPU instruction coverage and AVX2/AVX-512VL codegen optimizations (`src/rec/vec.lisp`, `tools/sdmgen`, `cmake/hostcpu.c`)
- [#432](https://github.com/scarletnx/xspe/issues/432) — a32x86: the forms that still call the interpreter, by count (`tests/amberlith/release.cmake`, `src/rec/a32x86.lisp`)
- [#527](https://github.com/scarletnx/xspe/issues/527) — rec, isel: guest CPU lowering and browser binary WebAssembly recompiler (RVSDG to .wasm) (`src/isel/`, `src/rec/`, `src/core/vec.lisp`)
- [#657](https://github.com/scarletnx/xspe/issues/657) — a32x86: on a bus build, LDM, STM, PUSH and POP variants whose guards never hold (`src/isel/symexec.lisp`)
- [#672](https://github.com/scarletnx/xspe/issues/672) — rec: the PS1's R3000A, what still leaves its blocks for the interpreter (`docs/rec.md`)
- [#699](https://github.com/scarletnx/xspe/issues/699) — isel: the gekko's ppcx86 search finds no plan for rlwinm, srawi, cntlzw, mulhwu, divwu
- [#757](https://github.com/scarletnx/xspe/issues/757) — isel/rdna: why our RDNA code runs at 0.4-0.55x the driver's in #707's bench (read from the code) (`src/isel/grvxl.lisp`, `src/isel/grvrdna.lisp`)
- [#797](https://github.com/scarletnx/xspe/issues/797) — isel: the sampled verifier passes utof32 onto VCVTUSI2SS's 32-bit form (`tools/sdmgen`)
- [#844](https://github.com/scarletnx/xspe/issues/844) — rec: the SPU's blocks on IA-32 do not link (`src/rec/spui386.lisp`, `tools/ctil/resolute/dos/dos.c`, `tests/dos`)
- [#869](https://github.com/scarletnx/xspe/issues/869) — isel: SM53's reason-9 refusals left after #762 (F2F, F2I, FSETP, FMUL; FADD neg-b+ftz under flush)
- [#870](https://github.com/scarletnx/xspe/issues/870) — tests: isel_sm53rdna's single-process search sits at ctil's cons bound (`src/isel/tile.lisp`)
- [#878](https://github.com/scarletnx/xspe/issues/878) — rec: rec-room-p holds a block's pool reads to the values' bound (512), not the reads' (6144) (`src/rec/guest.lisp:127`)
- [#897](https://github.com/scarletnx/xspe/issues/897) — isel: fesd and frds on x86-64, the conversions' value has no cover (hle too)
- [#905](https://github.com/scarletnx/xspe/issues/905) — isel/a64: the Advanced SIMD group's arrangements that still run in the interpreter (`src/isel/a64x86.lisp`)
- [#910](https://github.com/scarletnx/xspe/issues/910) — tests: isel_spux86l and isel_spux86f goldens wait for #883's copy cost
- [#919](https://github.com/scarletnx/xspe/issues/919) — isel/x86: x86-64 takes operands fixed to a register (CL), as IA-32 does (`src/isel/x86.lisp:43`, `src/rec/emit.lisp`)
- [#935](https://github.com/scarletnx/xspe/issues/935) — tests: five isel goldens red on main for other causes (egraph, spui386, coverord, sm89cuda, spuchan)
- [#938](https://github.com/scarletnx/xspe/issues/938) — rec/rsp: the RSP's block links cost more instructions than they save in an N64 game
- [#956](https://github.com/scarletnx/xspe/issues/956) — tests: isel_spux86l's mutant checks mutate tiles no plan uses since e1f1edfd2
- [#960](https://github.com/scarletnx/xspe/issues/960) — isel: the VR4300 on IA-32, the 9 instructions with no variant (double shifts, carries, dsrl32, slti)
- [#987](https://github.com/scarletnx/xspe/issues/987) — isel/cbc: the atomics on x86-64 as atomic.lisp's contract says: cas, amo* and fence with LOCK (`src/isa/cbc/atomic.lisp`)
- [#996](https://github.com/scarletnx/xspe/issues/996) — rec: all_areas prints 13 SPU float operations interpreted in a ps3 mle tree, not #884's three (`src/isa`, `src/isel`, `src/rec`)
- [#997](https://github.com/scarletnx/xspe/issues/997) — isel goldens that fail on main bdac35c07: egraph, spui386, spux86l, spuchan, coverord, workers, proofworkers
- [#1008](https://github.com/scarletnx/xspe/issues/1008) — isel: what the generic pair still leaves uncovered on the CDC 60-bit machines, and the other pairs' wider reading
