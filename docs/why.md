<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Why xspe

## Index

* [The problem](#the-problem)
* [What xspe does instead](#what-xspe-does-instead)
  * [One description, two roles](#one-description-two-roles)
  * [ctil: the description becomes C](#ctil-the-description-becomes-c)
  * [The search: translations found and proved](#the-search-translations-found-and-proved)
  * [The recompiler](#the-recompiler)
  * [Machines](#machines)
  * [The judge: Amberlith](#the-judge-amberlith)
* [What it gives today](#what-it-gives-today)
  * [One part, several machines](#one-part-several-machines)
  * [Native instructions for each pair](#native-instructions-for-each-pair)
  * [Speed against the interpreter](#speed-against-the-interpreter)
  * [The same run both ways](#the-same-run-both-ways)
* [What it does not do yet](#what-it-does-not-do-yet)
* [Where to read next](#where-to-read-next)

xspe is a program that makes emulators and recompilers. This page says
what problem that answers, how xspe answers it, and what the answer gives
today, in numbers a test or a merged pull request states. Nothing here is
an estimate: each number names where it is printed.

## The problem

An emulator is usually one program for one console. Its heart is a
translator from the console's instruction set (the guest) to the
computer's (the host): an interpreter, which is simple and slow, or a
recompiler, which is fast and written by hand, an instruction at a time.
A hand-written recompiler is the work of years, it is checked by running
games, and it serves one guest on one host. A second host (a phone's CPU
beside a PC's) means writing it again; a second console means another
project.

```mermaid
flowchart LR
  subgraph hand["Written by hand: one translator for each pair"]
    direction LR
    g1[guest A] --> t1[A to x86-64] --> h1[x86-64]
    g1 --> t2[A to ARM64] --> h2[ARM64]
    g2[guest B] --> t3[B to x86-64] --> h1
    g2 --> t4[B to ARM64] --> h2
  end
```

With G guests and H hosts that is G times H translators, each with its
own mistakes. The knowledge in them is the same every time: what an
instruction does. It is written in the manuals, once.

## What xspe does instead

xspe writes that knowledge down once, as the manuals give it, and lets a
program do the rest.

```mermaid
flowchart TD
  spec["Specifications: manuals, opcode tables, Sail models"]
  gen["tools/*gen, tools/sailscaf: the encodings, generated"]
  isa["src/isa: each instruction set described once, in Common Lisp"]
  sys["src/sys: each machine, its devices and its system software"]
  ctil["ctil: runs the build-time Lisp, lowers the rest to C99"]
  isel["src/isel: the search for host code, each result proved by SAT"]
  cost["cost models of the host, measured by ucas"]
  rec["src/rec: the recompiler made for the guest and host pair"]
  interp["the interpreter: the description itself, lowered"]
  kit["the emulator binary, no Lisp in it"]
  amb["Amberlith: the same cases on the console and on the binary"]
  spec --> gen --> isa
  spec --> isa
  isa --> ctil
  sys --> ctil
  isa --> isel
  cost --> isel
  isel --> rec --> ctil
  ctil --> interp --> kit
  ctil --> kit
  kit --> amb
```

### One description, two roles

Every instruction set has one description in `src/isa/<isa>`, written from
its specification in one vocabulary ([norm.md](norm.md)): what each
instruction reads, what it writes, what it raises. Guest and host are
roles a build gives a description, not kinds of description: the same text
is decoded and interpreted as a guest, and gives the matcher its tiles,
the emitter its encodings and the planner its costs as a host
([design.md](design.md), "Guests, hosts and machines"). The encodings come
from the specification by a generator where one can be read: the Intel
SDM's tables for x86-64, binutils' opcode tables, riscv-opcodes, the Sail
of the Arm architecture ([tools.md](tools.md)).

`src/isa` has 49 instruction sets: CPUs from the PDP-11, the 6502 and the
680x0 to AArch64 and x86-64, and the GPUs' command sets and shader
languages, which are instruction sets too ([processors.md](processors.md)).

### ctil: the description becomes C

ctil ([ctil.md](ctil.md)) is a transpiler in C99 that runs only when xspe
is built. It runs the Lisp that works at build time (macros, the searches,
the proofs) and lowers the rest, a static subset with fixed-width
integers, structs and arrays, to C99. The binary holds no Lisp runtime and
no dispatch on the machine or the CPU model: every choice a build makes is
a constant of the generated code ([design.md](design.md), "Zero cost").
The lowered description is already an interpreter, and it stays the
reference a recompiled run is held to.

### The search: translations found and proved

Nobody writes "this guest instruction becomes these host instructions".
`src/isel` executes a guest instruction symbolically, which gives each
value it writes as an expression in the core vocabulary, and searches the
host's instructions, described in the same vocabulary, for the cheapest
sequence that computes that expression under the build's cost model
([isel.md](isel.md), [meta.md](meta.md), [cost.md](cost.md)). Each result
on integers then goes to a SAT solver, which proves it equal to the
guest's semantics for every input, or refutes it. The methods are known
ones, each cited where it is used: tiling as in [BURS88], superoptimization
as in [MASS87] and [BA06], selectors generated from descriptions as in
[DR10], equality saturation as in [EGG21] ([refs.md](refs.md)).

What a search cannot reach is a gap to name and fix in a description, not
a special case to write for one pair or one game.

### The recompiler

`src/rec` ([rec.md](rec.md)) makes host code from the plans the search
found: blocks of guest code, a map of guest registers onto host registers,
a code cache, links between blocks. Its core names no instruction set. An
instruction with no plan calls the interpreter's own code for that
instruction inside the block, so a pair works from its first plan and
grows a plan at a time, and a recompiled run can be compared with an
interpreted one at any point.

### Machines

A machine (`src/sys/<machine>`) is described the same way: its memory map,
its devices, its loader and its system software, at one of three levels of
detail (`hle`, `mle`, `lle`: [design.md](design.md), "HLE, MLE and LLE").
What two machines share is written once: a CPU family's description, a
device in `src/dev`, the thread machinery in `src/core/sched`, the formats in
`src/lib`. [machines.md](machines.md) lists the 20 machines with code and
the 22 planned.

### The judge: Amberlith

A translator that is proved still has to be the machine. Amberlith
(`scarletnx/amberlith`) is a test program built for each machine, whose
every case works out the answer it expects and writes a report that a
console and an emulator, or two builds, can be compared by. xspe pins one
release of it and holds each machine that has a build of it to its report
([tests.md](tests.md), "Discs: Amberlith"). No game is part of any test.

## What it gives today

### One part, several machines

| Written once | Serves |
|---|---|
| the MIPS description (`src/isa/mips`) and the recompiler's MIPS glue (`src/rec/mips.lisp`) | the PS1's R3000A, the N64's VR4300 and RSP, the PSP's Allegrex; the PS2's R5900 interpreted |
| the AArch32 description (`src/isa/a32`) and the pair `a32x86` | the Vita, the 3DS, the DS's ARM9 and the GBA |
| the PowerPC description (`src/isa/ppc`) and the pair `ppcx86` | the PS3's PPU (model `cell`) and the GameCube's Gekko (model `gekko`) |
| the A64 description (`src/isa/a64`) and the pair `a64x86` | the Switch and the Switch 2 |
| the x86 description (`src/isa/x86`, including `ia32/`) | the host of every pair above, and the guest of the PS4, the PS5, Q35 and the Xbox |

Eleven machines run their CPU recompiled by default (`XSPE_MACHINE_REC` in
each `machine.cmake`): `ps3`, `ps1`, `psp`, `n64`, `gc`, `gba`, `nds`,
`ctr`, `vita`, `nx`, `ounce`.

### Native instructions for each pair

What the search covers, as the tests print it (`tests/golden/isel_*.out`;
each test counts the instructions its line names, so the totals are not
one measure across pairs):

| Guest to host | Covered | Printed by |
|---|---|---|
| PowerPC (`cell`) to x86-64 | 268 of 377 instructions with native code | `isel_ppu` |
| SPU to x86-64, a PS3 build | 177 of 194 instructions | `isel_spux86f` |
| SPU to x86-64, flags kept as an `lle` build keeps them | 162 of 194 | `isel_spux86` |
| VR4300 to x86-64 | 35 of 39 instructions with one register result | `isel_vr4300x86` |
| VR4300 to IA-32 | 19 of 28 | `isel_vr4300i386` |
| R5900 to x86-64 (the auto pair) | all proved instructions | `isel_r5900x86` |
| R3000A to x86-64 (the auto pair) | all proved instructions | `isel_r3000ax86` |
| Allegrex to x86-64 (the auto pair) | 89 of 443 instructions | `isel_allegrexx86` |
| RSP to x86-64 | 24 of 30 | `isel_rspx86` |
| Alpha (`ev67`), the 680x0 (`m68020`), SuperH (`sh2`), the PDP-11 (`j11`) to x86-64 | 179 of 179, 41 of 41, 49 of 49, 25 of 25 with one register result or a store | `isel_alpha`, `isel_m68k`, `isel_sh`, `isel_p11` |
| ARM7TDMI (A32 and T16) to x86-64 | 104 of 181 instructions | pull request #655 |
| PowerPC (`gekko`) to x86-64 | 62 of 220 instructions | pull request #706 |

Proofs, as `isel_prove`, `isel_prove_a32` and `isel_prove_rv64` print
them: 303 of the 304 PowerPC coverings proved and 1 unknown (past the
solver's budget), 101 of 101 AArch32 ones, 29 of 29 SPU ones onto SPIR-V,
9 of 9 RV64 ones; none refuted.

### Speed against the interpreter

One binary, run interpreted (`--interp`) and recompiled, headless and
deterministic, in interleaved rounds. Higher is better in every row: the
last column is the interpreter's time divided by the recompiler's.

| Machine | What ran | Interpreted | Recompiled | Times as fast | Stated in |
|---|---|---|---|---|---|
| PS1 | a game from boot, 3000 frames | 222.3 frames a second | 411.4 | 1.85 | pull request #654, `src/sys/ps1/README.md` |
| N64 | a game's title and demo, 1800 frames | 16.97 frames a second | 36.49 | 2.15 | [rec.md](rec.md), "The VR4300 on x86-64" |
| N64, the CPU recompiled in both | a game, the RSP interpreted against the RSP recompiled | 71.55 frames a second | 79.07 | 1.11 | [rec.md](rec.md), "The RSP on x86-64" |
| GameCube | Amberlith's GameCube build to its end | 86.85 s | 63.50 s | 1.37 | pull request #706 |
| GBA | Amberlith's GBA build, 1200 frames | 1328 ms | 1307 ms | 1.02 | pull request #655 |
| GBA | a loop of 30 additions, 1200 frames | 1231 ms | 670 ms | 1.84 | pull request #655 |
| GBA | a loop of one instruction | 1068 ms | 1284 ms | 0.83 | pull request #655 |

```mermaid
xychart-beta
  title "Recompiled against interpreted (times as fast; above 1 is faster)"
  x-axis ["PS1 game", "N64 game", "N64 RSP", "GameCube Amberlith", "GBA Amberlith", "GBA 30 adds", "GBA 1-insn loop"]
  y-axis "times as fast" 0 --> 2.5
  bar [1.85, 2.15, 1.11, 1.37, 1.02, 1.84, 0.83]
```

The rows are not one experiment: each pull request measured on its own
machine, and each names it. The last three rows say where the gain stops
today, and "What it does not do yet" says why.

### The same run both ways

A recompiled run is held to the interpreted one, not to a picture that
looks right:

| Machine | The check | Result | Stated in |
|---|---|---|---|
| PS1 | Amberlith's PS1 disc, interpreted and recompiled | 111 cases, every report line the same; the same 68224019 instructions and virtual time | pull request #654 |
| PS1 | a game from boot, 3000 frames | the 30 frame hashes the same, 780590760 instructions both ways, 93% of the instructions in blocks native | pull request #654 |
| GBA | Amberlith's GBA build | 75 passed, 0 failed, 8 skipped, the same state hash, frame hashes, instructions and cycles | pull request #655 |
| GameCube | Amberlith's GameCube build, 400 frames | 126 passed, 2 skipped both ways; the same lines, picture hashes and instruction count | pull request #706 |
| every pair | random programs, recompiled against interpreted | the same final state: 81 of 81 (VR4300), 128 of 128 (RSP), 25 of 25 (R3000A) | [rec.md](rec.md), pull request #654 |

## What it does not do yet

* A load or a store through a machine's bus has no plan on the GBA and
  the GameCube: each goes through the interpreter, and their blocks
  average about two instructions on Amberlith (pull requests #655 and
  #706). That is why Amberlith's GBA build gains 2% and a loop of one
  instruction loses 17%.
* Stores, the multipliers and the coprocessors of the MIPS CPUs, and the
  Gekko's floating point, call the interpreter ([rec.md](rec.md)).
* One PowerPC covering's proof ends unknown, and float coverings are
  proved by derivation and checked on samples, not by SAT
  ([meta.md](meta.md), "Proofs").
* The recompiler's CPU hosts are x86-64 and IA-32 (the pair files of
  `src/rec`). The other descriptions can play the host, and no machine's
  recompiler has one yet.
* 22 of the 42 machines are skeletons: a page and a build that stops and
  names what is missing ([machines.md](machines.md)).

## Where to read next

| To | Read |
|---|---|
| build and run a machine | [run.md](run.md) |
| see the decisions and the layout | [design.md](design.md) |
| see where xspe is going | [direction.md](direction.md) |
| add an instruction set | [isa.md](isa.md), [lisp.md](lisp.md), [norm.md](norm.md) |
| follow the search and the proofs | [meta.md](meta.md), [isel.md](isel.md) |
| follow the recompiler | [rec.md](rec.md) |
| know what each tool makes | [tools.md](tools.md) |
| run the tests | [tests.md](tests.md) |
