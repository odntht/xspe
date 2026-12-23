# The recompiler's relaxations

The recompiler does not reproduce everything a guest could in principle observe. Where a platform's rules, its
ABI or how its programs are built make a behaviour impossible or irrelevant, the recompiler assumes it does not
happen, and uses that assumption to compile less code or to compile it better. This page lists every such
assumption: what is assumed, where (which guests, which mode), what it buys, and what happens when a guest breaks it
(a check and a fallback, or nothing: a wrong result). [rec.md](rec.md) describes the recompiler itself.

A relaxation is a fact handed to the solver (the recompiler's value analysis and cost model, [isel.md](isel.md)),
never a rule for one instruction sequence: a prologue, a thunk or a virtual call is simplified because the facts make
its effect nil or its target constant, not because its shape was recognised.

What an HLE build alone relaxes, against the exact way that MLE and LLE keep, has a name (`defweakening`,
`src/core/weaken.lisp`), and the name's section here has a line **Weakening.** with it. Most have a condition that is
checked, and where it does not hold the exact way is taken. One that says **always** after its name has none: it holds in
every HLE build and in every run, and nothing falls back. A run's first lines name those that its build takes, the ones
without a condition marked so.

Status: **in place** (on main), or **in progress** with the branch that adds it. Update this page in the commit that
adds, changes or drops a relaxation.

## Index

* [Summary](#summary)
* [Code is read and execute only](#code-is-read-and-execute-only)
* [Read-only data is immutable](#read-only-data-is-immutable)
* [The guest stack is always ours](#the-guest-stack-is-always-ours)
* [Function entries are function starts](#function-entries-are-function-starts)
* [The class hierarchy is closed](#the-class-hierarchy-is-closed)
* [RTTI and vtables are intrusive](#rtti-and-vtables-are-intrusive)
* [Exceptions are cold](#exceptions-are-cold)
* [Hooks: effects and call sites](#hooks-effects-and-call-sites)
* [Hooks preserve guest registers](#hooks-preserve-guest-registers)
* [Syscall-like entries dispatch as declared](#syscall-like-entries-dispatch-as-declared)
* [Observable state only at observable points](#observable-state-only-at-observable-points)
* [The machine lock](#the-machine-lock)
* [The VU's status flags](#the-vus-status-flags)
* [What is not relaxed](#what-is-not-relaxed)

## Summary

| Relaxation | Where | Buys | If broken | Status |
|---|---|---|---|---|
| Code is read and execute only | PS4/PS5, Switch/Switch 2 (W^X systems), the PPU | no code-write checks, no invalidation, AOT code kept for the whole run | JIT mappings go to the JIT path; a write into translated code is not seen | in place (PPU: no invalidation, rec.md "The code cache"); AOT: in progress |
| Read-only data is immutable | the same | loads from it are constants: pointer chasing, GOT/PLT and vtable targets, devirtualisation | a guest that makes such pages writable (mprotect) must drop the facts | in progress (sce-hooks) |
| The guest stack is always ours | every console whose games are mainly compiled C/C++ (PS1 onward, N64, GameCube/Wii, Xbox, the handhelds from the GBA on, ...) | stack accesses are direct host moves; leaf frames' spills and saves become values | an overrun is not caught; a stack pointer outside directly mapped guest RAM falls back to generic accesses (checked) | PS1: direct loads and stores through `sp` in place (`src/rec/mips.lisp`, `ps1.lisp`); leaf-frame facts for x86-64 in place, no recompiler uses them yet; A64 and the other guests not started |
| Function entries are function starts | vtable slots, CFI ranges, symbols | a slot maps straight to its recompiled entry | a slot into a split function falls back to the lookup (checked) | in progress (sce-hooks) |
| The class hierarchy is closed | RTTI devirtualisation | the hierarchy's facts (a leaf class, one implementation of a slot) rank the guarded calls | nothing wrong: every guard compares exact values (the vptr, or the slot's word) | decision in place, not yet relied on for a call without a guard (branch rtti, src/core/rtti.lisp) |
| RTTI and vtables are intrusive | `:via :vtable` hooks | a hook is a rewritten slot, no patched code | a guest reading or comparing the slot sees our value | declaration and the slots to rewrite in place (branch rtti); no platform installs one yet |
| Exceptions are cold | functions with an LSDA | landing pads not compiled ahead of time | none: they run on the slow path, exactly | cold-code facts for x86-64 in place, no AOT recompiler uses them yet (ehframe-leaf) |
| Hook effects are pessimistic | every hook | nothing assumed, so nothing to break | — | in place (`:effects :any`, src/core/hook.lisp); precise effects (`(:writes dst n)`) and call-site plans in place for the N64's bzero/bcopy (REP STOSB/MOVSB, src/rec/n64.lisp) |
| Hooks preserve guest registers | every hook | a recompiler keeps values in any register but the result's across a hook call; HLE bodies are short | a guest that relied on a hooked function clobbering a register (none that follows its ABI) | in place: the clobber set is the ABI's result registers for `:ret` (src/core/hook.lisp, "Registers"), `:clobbers` overrides; the ABI none must declare it |
| Syscall-like entries dispatch as declared | hooks with a :selector (the PS1 BIOS's A0h/B0h/C0h, t1) | a call site whose selector the fold knows binds to its hook with no run-time lookup; the dispatch's setup writes (t2, t1) to caller-saved registers are dead past the call | a program that patches a table entry (the binding is guarded on it, as inline sites are) or reads t1/t2 after a BIOS call (none that follows o32) | decision and counts in place on the PS1 (src/rec/mips.lisp); the bound host code and the dropped writes next |
| Observable state at observable points | every recompiled guest | dead flags, fewer state writes | a fault or HLE reads exact state (guards) | in place (guards, dead fields) |
| The machine lock | the HLE of the machines with host threads (PS3, Switch) | an uncontended call runs without the lock | ctil refuses the program; under contention the lock is taken | in place |
| The VU's status flags | the PS2's VU1, HLE alone, while no loaded program reads status | no flags computed where MAC is dead too | a program that brings a reader finds only the sticky bits set since; a read through VU0's window stops the run; a saved state lacks the bits | in progress (#4119) |

## Code is read and execute only

**Assumed.** Once a module is loaded and relocated, its code is not written again. The systems whose programs the
recompiler compiles ahead of time enforce this themselves: the PS4/PS5 kernel and Horizon map code read-execute and
give a program writable executable memory only through their JIT interfaces (`sceKernelJit*`, Horizon's JIT
sessions); the PS3's PPU code is treated the same way today.

**Buys.** No check of guest stores against code pages, no invalidation, and code compiled ahead of time stays valid
for the whole run.

**If broken.** Memory a program asks for through a JIT interface is not compiled ahead of time; it goes to the JIT
path (today the PS5's JIT calls are refused, `src/sys/ps5/hle/kps5.lisp`). A write into translated code that does
not go through those interfaces is not seen: the old translation keeps running. On the PPU this is the known gap of
rec.md ("there is no invalidation yet", "Next").

**Not relaxed** on the older consoles, whose programs write code as data (N64, PS1, PSP, PS2, the RSP's IMEM, the
SPU's local store): there a write into code drops the blocks that hold it (rec.md, each guest's section).

## Read-only data is immutable

**Assumed.** Data the module maps read-only after relocation (`.rodata`, `.data.rel.ro` after relro, vtables and
typeinfo, the GOT once its imports are bound) does not change. Its values are facts for the analysis: a load from
such an address with a known value is that constant.

**Buys.** The solver follows constant pointers on its own: an import thunk's GOT load, a vtable's slot, a table of
function pointers; an indirect branch whose target is such a constant becomes a direct one, and an HLE behind it can
be inlined.

**If broken.** A program that makes such pages writable (`mprotect`) breaks the facts. The facts must then be dropped
for those pages, with the code compiled from them (today `mprotect` is accepted and ignored,
`src/os/orbis/hle/posix.lisp`; it has to report the range before this relaxation is relied on).

## The guest stack is always ours

**Assumed.** On every console whose games are mainly compiled C or C++ (the PS1 onward, the N64, the GameCube and
the Wii, the Xbox consoles, the PS3, the PSP and the Vita, the Switch consoles, the GBA, the DS and the 3DS, the
Dreamcast, ...), the stack is used the way the compiler and the ABI use it: the stack pointer is a plain pointer into
the program's RAM, aligned as the ABI says, frames are made and unmade in pairs, and programs do not overrun their
stacks. So the guest's stack pointer is addressed directly as host memory (the host address of guest RAM plus the
pointer's offset in it): a load or store at an offset from it is one host move, with no address translation, no bus
check and no slow path. On the systems with an HLE kernel (PS4/PS5, the Switch consoles) a thread's stack is memory
that kernel gives, in host-native stack memory.

This is a property each platform declares, and the solver takes it into account like any other fact: nothing in the
recompiler tests for a console by name. The declaration is in two parts, in the machine's `machine.cmake`:

* `XSPE_MACHINE_ABI`, the calling convention its programs are compiled to, a name of `src/core/abi.lisp` (`defabi`:
  the stack pointer, its alignment, the red zone, the frame pointer and whether a compiler may omit it, the link,
  the argument, result, callee-saved and reserved registers). The build model's `:abi`. A machine whose programs
  follow no convention (hand-written assembly: the 2600, the NES, the Game Boy, the Mega Drive) names `none`, and so
  does one that names nothing: no fact, so no direct stack, no `:stack-host`, generic everywhere.
* `XSPE_MACHINE_STACK_RAM`, the RAM a stack lives in, mapped directly: `0xBASE+0xSIZE` ranges, SIZE a power of two
  and BASE a multiple of it, guest addresses BASE.. being guest memory's offsets `address AND (SIZE - 1)`. The build
  model's `:stack-ram`. A machine that gives none keeps the generic way.

Whether a build uses it follows the emulation mode (cmake/switch.cmake, the switch `direct-stack`): on in an `hle`
build, which takes the programs' conventions as given, off in `mle` and `lle`, which run the console's own system
code on its own terms. `-DXSPE_DIRECT_STACK=ON` or `OFF` overrides the mode's choice either way (`OFF` to measure what
it saves; `ON` to measure it in an `lle` build). The PS1's only mode is `hle` (its `XSPE_MACHINE_MODES`; its BIOS runs
as the machine's code, but the build is an hle one), so its default builds have the direct stack and the gain below is
theirs.

The host's side is the host's ABI, in the same file (System V AMD64, System V i386, AAPCS64). From the two, the
recompiler's register map gives the guest's stack pointer a host register of its own (`src/rec/regmap.lisp`,
`regmap-stack-host`, the role `:stack-host`): it holds the host address of the guest's stack pointer. Which one is
the ABIs' fact, not a console's: the host's frame pointer where the host ABI lets code omit it (blocks keep no frame)
and makes it callee-saved (it lives across the blocks' calls of the interpreter and the devices): RBP on x86-64. The
host's stack pointer would be the natural home, but a block calls host code (the interpreter's step, a device) and
that code would run on the guest's stack, below its pointer, in the guest's RAM: it needs the blocks to switch to a
host stack around each call, which no emitter does yet (docs/todo.md). A guest frame pointer that the CFI says a
function keeps would take the host's frame pointer the same way once the stack pointer is in the host's; until then
it is an ordinary register, which the per-block choice of hot registers gives an alias when it is used.

Fibers and user-level threads change nothing: a fiber switch only loads another value into the stack pointer (a
stack the program allocated in its own RAM), and that value is addressed directly like any other.

**Buys.** Direct stack accesses for every function (frames, spills, saved registers, arguments on the stack). On top
of that, for a leaf function (no calls, no indirect jumps out) whose frame the module's call frame information
describes (`.eh_frame`, `.eh_frame_hdr`: its CFA and saved registers at each point), the frame below the CFA is
private while it runs and dead once it returns: stores into it and the loads back are values, a callee-saved
register saved and restored unchanged has no net effect, the stack pointer's adjustments are arithmetic, and the
solver drops what has no effect, so prologues and epilogues cost nothing.

**If broken.** An overrun is not caught (a guard page, where the host gives one, faults; the guest sees no
console-like stack fault). A write to the stack pointer other than a small adjustment checks that the pointer is
still in RAM the host maps directly and aligned; a failed check (a stack in a scratchpad, a mirror, I/O space) makes
the code fall back to generic stack accesses (for good, as xps1emu does, or until the pointer is back). The frame of a
leaf function stays in memory when an address of it escapes (passed, stored, returned). A signal or fault handler
that reads below the stack pointer would see stale values: guest-visible state is written back wherever such an
observer can run (see the last section). On a guest whose code is written as data, stores through the stack pointer
still tell the code table (a write into code drops its blocks, rec.md), as every store into RAM does.

**Prior art.** xpos's PS1 emulator (`~/xpos/src/bin/xps1emu/rec.c`, "sp host") recompiles MIPS to m68k with a host
register holding the host address of `sp`: each access at a fixed offset from `sp` is one move, `addiu sp,sp,n`
moves it along, any other write to `sp` checks it is still in main RAM, and a failed check falls back to generic
stack accesses for good.

**Not relaxed** on the consoles whose games are mainly hand-written assembly (the 8- and 16-bit consoles: NES, SNES,
Mega Drive, PC Engine, the Game Boy, the Atari machines, ...): their programs use the stack as data, switch it at
will and run it over regions the bus decodes, so the stack pointer goes through the bus.

**Status: the PS1.** The R3000A's recompiler addresses its stack directly (rec.md, "The R3000A on x86-64"). The
exact rules (`src/rec/mips.lisp`, "The direct guest stack"; `src/rec/ps1.lisp`):

* *The run loop's fact*: before each run of blocks, `sp` is tested to be in the RAM range blocks were translated for
  and aligned to 4 (the widest access a block makes directly): `(sp - BASE) AND (NOT (SIZE - 1) OR 3) = 0`. Where it
  is not, every block is dropped and the range `sp` is in now (or none: the generic way) is the next blocks'; after
  16 such changes, the generic way for good (xps1emu goes generic at the first).
* *A block's entry* computes H, the host address (`lea rbp, [r9 + (sp AND (SIZE - 1))]`), and the block starts with
  the fact that H is right.
* *An instruction whose one result is `sp` plus a static value aligned to 4* (what its semantics say: ADDIU sp, sp, n)
  moves H along (`add rbp, n`) and keeps the fact: the stack stays in its RAM (the relaxation). Any other write of
  `sp` (natively, by the interpreter, a load put in flight to it) ends the fact for the rest of the block; the
  accesses through `sp` after it take the generic way, and the block's link to the next tests `sp` as the run loop
  does before it goes on.
* *An access through `sp` with the fact* at a static offset aligned to its size is one host access at that offset
  from H. A load has no other way: no address arithmetic, no test that it is RAM, no mask. A store first looks at the
  code line it writes (the PS1's code is data, rec.md "Code in a guest's own memory"): a line that holds translated
  code sends it the interpreter's way, which drops the blocks; else one host store.
* *If broken*: a frame that crosses the end of its RAM range is read and written past it in guest memory (not
  through the mirror the console would use); an overrun below the range reaches guest memory below RAM's host
  address. Neither happens in a program that keeps its stack.

Measured on Vib-Ribbon (Europe), 3000 frames with the pad script of `tests/sys/ps1/game.pad` (docs/run.md), the
same run with `-DXSPE_DIRECT_STACK=OFF` and ON, identical in every count (926897460 instructions, 1081686 draws,
407199709 pixels, the same final pc): of the 36140 accesses through `sp` the translator met, 33933 are direct (14413
loads, 19520 stores) and 2207 (6 %) generic; the stores now native turn 40.4 M interpreter calls into native
instructions (in blocks 769.5 M of 846.8 M ran native, then 809.9 M); 16.67 s of user time becomes 15.66 s (-6.1 %,
three runs each, fbsd-srv). The rest of the time is not the stack's: 13.8 M device exits and 80 M stepped
instructions.

**Status: the frames.** The leaf-frame facts exist for the x86-64 guest (PS4, PS5):
`src/lib/cfi.lisp` reads the CFI and `src/isa/x86/frame.lisp` (`x86-frame-scan`) states, per function, whether it is
a private leaf and which instructions have no net effect. No recompiler uses them yet: the x86-64 guest runs in the
interpreter only (there is no x86-64 to x86-64 pair or AOT path, rec.md "Frames from .eh_frame").
The exact rules `x86-frame-scan` implements:

* *Leaf*: no form that writes RIP and stores to memory itself (a call), no direct branch outside the FDE's range (a
  tail call), no indirect branch but a return (RIP loaded from memory the form reads itself). What a form does is
  read from its declared semantics at build time, not from its opcode.
* *Frame registers*: at each instruction, RSP and the CFA's register of the CFI row in effect (RBP in a frame-pointer
  function). RSP's offset from the CFA is the row's where the CFA is RSP-based; elsewhere it is carried from the
  previous instruction (by the declared RSP arithmetic of PUSH, POP, LEAVE..., or an explicit add/sub of an
  immediate, or a copy of the CFA's register), and is unknown after a branch target.
* *Escape check*: a frame register read as a value (an operand, or LEA's address) by a form that writes anything but
  frame registers (RSP and every register some row names as the CFA's) or memory: the frame escapes, and is kept.
  RSP written from a register not of the frame is a stack switch: kept.
* *Slots*: an access through a frame register needs no index and a known offset from the CFA. Below CFA - 8 (the
  return address) it is the function's own: the rows' frame or the SysV red zone, both dead to the caller after
  RET, because the caller's RSP is then the CFA and the ABI leaves memory below RSP to the callee. An access that
  touches [CFA - 8, CFA) other than RET's is refused; at or above the CFA it is the caller's memory and stays.
* *No net effect*: an instruction whose only effects are on frame slots, RSP or a frame register (stores into the
  frame, RSP's adjustments, PUSH of a register, MOV RBP, RSP, the POP of the frame register), and a POP of a register
  from the slot the CFI says it is saved in, when only its save stores there (the register is restored to its entry
  value; the solver renames its uses in between). A load from the frame becomes a move of the value stored.
* *Observation points*: the return, and any fault or trap. Orbis delivers no signal to a game, so a fault stops the
  run; a recompiler that delivers one writes the frame back first.

Measured on a PS5 game's executable (rec.md, "Frames from .eh_frame"): 7474 of 42808 functions are private leaves,
and 7278 instructions (0.10 %) have no net effect; 43 % of its memory accesses are at a fixed offset from RSP or RBP,
which the direct stack makes single host moves.

**Not yet.** Eliding non-leaf frames: that needs to know which arguments and which part of the stack a callee reads
(docs/todo.md, "Frames of non-leaf functions"). The direct stack on the other guests (docs/todo.md, "The direct
guest stack": A64 next, and which of the others take it by declaration alone).

## Function entries are function starts

**Assumed.** An address a vtable slot, a call frame information range or a symbol gives is the start of a function,
never the middle of one the recompiler split into blocks.

**Buys.** Such an address maps directly to the recompiled function's host entry (a table made ahead of time), without
the general guest-address lookup; a vtable slot's call goes straight to host code.

**If broken.** Checked ahead of time: a slot whose target is not a function entry of the recompiled code is said, and
keeps the general lookup.

## The class hierarchy is closed

**Assumed.** For devirtualisation, the classes the RTTI reader found in the loaded modules are all the classes there
are: a virtual method with one implementation across the hierarchy, or a final class, calls that implementation.

**Buys.** Indirect calls through vtables become direct calls (proven), or a vtable-pointer compare and a direct call
with the indirect call as fallback (guarded), as the cost model weighs it; inlining and hooks then apply.

**If broken.** A module loaded later can add an implementation: the proven devirtualisations that its classes
contradict must be dropped then (or compiled guarded from the start where modules are loaded at run time).

**Status (branch rtti).** The devirtualisation (docs/rec.md, "Devirtualisation") makes no call direct on this
relaxation: a call is direct only where the vptr's value is proven (a constructor's store in the block, a
constant, a word of read-only data: "Read-only data is immutable"), and every other decision is guarded by an
exact compare, the vptr with the vtable seen or the slot's word with the one function every vtable has there. The
guard needs no relaxation; a failed guard takes the indirect call. The hierarchy's facts (a leaf class, one
implementation across the hierarchy) only rank the guarded calls. A program built with no RTTI (most Switch
titles measured) gives vtables of no known class, so no hierarchy facts at all.

**The fold's own rule.** A vptr is proven from a constructor's store until the object's register is written or a
store goes through another register (which may alias the object); a store through the same register at another
offset is taken to miss the vptr, which holds unless it overlaps the vptr's bytes (an unaligned or a wider store
just below it): no compiler's code does that past construction.

## RTTI and vtables are intrusive

**Assumed.** A program does not inspect its vtables' slots as data.

**Buys.** A hook on a virtual method (`:via :vtable`) is installed by rewriting the slot in the class and in every
derived class that does not override it: no code is patched.

**If broken.** A program that reads a slot, compares function pointers taken from vtables, or checksums its read-only
data, sees the hook's value. The non-intrusive ways remain (`:via :patch` / `:match` with `:install :thunk`).

## Exceptions are cold

**Assumed.** C++ exceptions are rare.

**Buys.** Landing pads (catch and cleanup, from each function's LSDA in `.gcc_except_table`) and the code only they
reach are not compiled ahead of time; entering them is one jump into a slow path that runs the guest from there with
the JIT or the interpreter. The throw runs as the guest's own code on that path. The hot code's analysis may assume a
call returns normally.

**If broken.** Nothing is wrong, only slow: a program that throws often runs its handlers on the slow path.

**Status (branch ehframe-leaf).** The facts exist for the x86-64 guest: `src/lib/cfi.lisp` reads each FDE's LSDA
(its call-site records and landing pads, [LIBCXXRT]'s layout) and `x86-frame-cold` (`src/isa/x86/frame.lisp`) finds
the cold code: the instructions reached from a landing pad and not from the function's entry, by a walk of each
(fall through unless the form always branches, direct targets inside the function, a call returns). A function whose
entry reaches an indirect jump (targets not known) or past 64 KiB gets no cold code. No AOT recompiler uses it: the
x86-64 guest has none, so there is no slow path to jump to yet (rec.md, "Frames from .eh_frame"). The jump into the
slow path, and a throw and catch run through it against the interpreter, come with that recompiler.

## Hooks: effects and call sites

**Assumed.** An HLE hook's effect is pessimistic unless its declaration says otherwise: it may read and write any guest
memory and state. Precise effects are declared per function, first `memcpy` and `memset` (writes `dst[0..n)`, reads
`src[0..n)`).

**Buys.** Nothing by default (it is the safe side). With a declared effect, a call site whose arguments the analysis
knows (a constant small size) becomes the hook's specialised form in the host code (`rep movsb`), with no call.

**If broken.** A wrong declared effect is a wrong result: effects are only declared from the function's definition.

**Status.** The pessimistic default is in place: every hook declaration of the shared grammar (src/core/hook.lisp:
the Switch's `defhook`, the Orbis libraries' `defhle`, the Vita's `defvhle`) has `:effects :any`, also when it gives
none; `*hook-effects*` lists the effects a declaration may give, and has no narrower one yet. The Switch's `:pure 1`
keeps its own meaning. Precise effects and call-site specialisation: in progress (sce-hooks).

## Hooks preserve guest registers

**Assumed.** A hooked function changes no guest register but those its result is returned in: by default the
ABI's result registers for its declared `:ret` (src/core/abi.lisp's `:results`, with `:word-bits` and
`:float-bits` deciding a pair: v0 or v0/v1 on o32, RAX or XMM0 on SysV, X0 or V0 on AAPCS64, R0 or R0/R1 and S0
or S0/S1 on AAPCS32; nothing for `:void`). The ABI's other caller-saved registers count as preserved too. A hook
that changes more declares it: `:clobbers (REG...)`, or `:clobbers :abi` (every register the ABI does not have a
callee keep). Under the ABI `none` (no convention) nothing is inferred: a declaration without `:clobbers` is
refused at transpile time.

**Buys.** A recompiler may keep guest values in any register across a hook call, and needs to reload only the
clobbered ones; an HLE body writes its result alone. The call-site plans (src/rec/n64.lisp) write no guest
register at all (their functions return `:void`).

**If broken.** A guest that relied on a hooked function clobbering a register, which no code that follows its
ABI does (a caller may not rely on what a callee leaves in a caller-saved register). The guest's own function,
where a hook is not taken (a declined HLE, a failed plan guard), changes what it changes, as always.

**Status.** In place: HOOK-DECLARE records the set (`:clobbers` in each declaration of `*hook-decls*`) for the
Switch, the Orbis libraries, the Vita, the Xbox Series and the N64; tests core_hookclob, core_hookclob_none,
n64_libultra.

## Syscall-like entries dispatch as declared

**Assumed.** One entry that serves many functions by a selector (src/core/hook.lisp, "Addresses": the PS1
BIOS's A0h/B0h/C0h with the number in t1) runs the function its declarations give for the selector's value. A
call site whose selector the recompiler's fold knows is bound to that hook statically (docs/rec.md, "Solver
strategies"). The registers that only set up the dispatch (the entry's address in t2, the number in t1, the
latter often in the jump's delay slot) are caller-saved under the ABI, so the caller cannot rely on them past the
call: their writes are dead when nothing before the call reads them (the hook's declared :args would).

**Buys.** No table read and no dispatch on the selector at run time; the setup's register writes not emitted.

**If broken.** A program that patches a table entry the BIOS's dispatch reads (the bound site is guarded on the
entry, as inline sites are on their code lines), or code that reads t1/t2 after a BIOS call (none that follows
o32).

**Status.** The binding decision and its counts are in place on the PS1; the bound site's host code, its guard
and the dropped writes are next (docs/todo.md).

## Observable state only at observable points

**Assumed.** The guest state (registers, flags, memory) has to be exact only where something can observe it: a
block's exit, an instruction that can fault or trap, an HLE call, a point where another thread or a signal can run.
Between those, values that nothing reads (dead flags, intermediate register values) are not computed.

**Buys.** Dead-field elimination and the guards of rec.md / isel.md.

**If broken.** A guard that fails takes the exact path; a fault reports exact state at the faulting instruction.

## The machine lock

**Weakening.** `machine-lock` (`src/core/weaken.lisp`): in an HLE build with the `weak-locks` switch, which is on
where the machine has host threads; MLE and LLE take the lock for every call.

**Assumed.** While nobody else holds or waits for the lock, a call's uncontended path (a lightweight mutex that
is free, a thread's own number) sees and changes nothing that the lock guards.

**Buys.** Such a call runs beside the other threads' calls. On the console it does not enter the kernel either.

**If broken.** ctil refuses the program when code outside a `strongly` touches what the lock guards
([ctil.md](ctil.md), "Weak sections"); what it cannot check is listed there. Once the path meets another thread,
it takes the lock and goes on under it.

**Status.** In place: the PS3's LV2 and Horizon.

## The VU's status flags

**Weakening.** `vu-status` (`src/core/weaken.lisp`): in an HLE build alone; MLE and LLE compute every flag.

**Assumed.** While no instruction in VU1's micro memory reads the status register (FSAND, FSEQ, FSOR), nobody
sees that the recompiled code leaves its flags out. Each FMAC instruction of the VU also ORs its flags into
sticky copies, so by what follows alone no write of status is ever dead.

**Checked.** Before a program runs, the recompiler looks through all of micro memory for such an instruction, if it was
written since the last look (`vu-rec-status-ask`, `src/rec/vu.lisp`). With one there, the program's blocks compute status.
A block that leaves it out never holds a reader: where one turns up, a write was not told, and the answer is asked anew.
Within a block, an FMAC leaves its flags out only where the next one writes MAC before anything can read it; the block's
last flags are always computed.

**Buys.** 23% of a multiply-add's host code computes MAC and status (#4115).

**If broken.** A program that brings a reader after others ran without one finds only the sticky bits set since then. A
read of status through VU0's window onto VU1's registers stops the run and says so. A saved state holds status without
the bits left out. `--exact vu-status` computes every flag for a run.

**Status.** In progress (#4119).

## What is not relaxed

* Determinism: a run with `--deterministic` gives the same frames every time; no relaxation may depend on timing.
* Memory ordering between guest threads beyond what the host's own model gives the recompiled code (rec.md,
  "Several threads").
* Floating point: results are the guest's, bit for bit, unless a build chooses an unsafe float model
  (`grv-host-fusions`, docs/todo.md).
