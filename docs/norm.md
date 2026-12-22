# The normalized vocabulary

## Index

* [Contents](#contents)
* [The ISA in scope](#the-isa-in-scope)
* [1. Register files, zero registers, widths](#1-register-files-zero-registers-widths)
  * [Declaring](#declaring)
  * [Reading and writing](#reading-and-writing)
* [2. Flags as registers](#2-flags-as-registers)
  * [The lesson of cc0](#the-lesson-of-cc0)
  * [Declaring fields](#declaring-fields)
  * [Reading and writing](#reading-and-writing-1)
* [3. Exceptions and traps](#3-exceptions-and-traps)
  * [Raising](#raising)
  * [Mapping, once per ISA](#mapping-once-per-isa)
  * [Precise state, stated once](#precise-state-stated-once)
  * [Trap conditions in isel](#trap-conditions-in-isel)
* [4. Control flow and delay slots](#4-control-flow-and-delay-slots)
  * [Declaring](#declaring-1)
  * [Forms](#forms)
* [5. Lanes](#5-lanes)
* [6. Undefined values](#6-undefined-values)
* [7. Arithmetic helpers](#7-arithmetic-helpers)
* [8. Memory and byte order](#8-memory-and-byte-order)
  * [The two layers](#the-two-layers)
  * [The ISA's memory](#the-isas-memory)
* [9. CPU models](#9-cpu-models)
* [How isel, symexec and the prover read the forms](#how-isel-symexec-and-the-prover-read-the-forms)
* [Per ISA: what to convert](#per-isa-what-to-convert)
* [What is not done here](#what-is-not-done-here)

Every ISA of the kit (x86-64, PowerPC, the SPU, RV64, MIPS R3000A/R5900,
the VUs, SPIR-V, the RSX, the PS1 GPU, the GS, and later N64's VR4300 and
AArch64) is described in **one** vocabulary, so that the transpiler, isel,
the prover and the generated recompilers treat a meaning the same way
whichever ISA spelled it. This document is the contract: the exact core
forms for register files, flags, exceptions, control flow, lanes,
undefined values, arithmetic helpers, memory and CPU models, what each
expands to, how isel and the prover read it, and what every ISA must change
to use it. The floating-point primitives are [float.md](float.md)'s (the
IEEE contract); the graphics state is [shade.md](shade.md)'s and
`src/core/gfx/gfx.lisp`'s.

It extends [lisp.md](lisp.md) ("The core vocabulary") and
[isa.md](isa.md) (how to describe an ISA). The rules that hold for every
form below:

* **Resolved at transpile time.** Every form here is a macro that expands,
  for the ISA and model in scope, into the forms of `bits.lisp`, struct
  accessors and `setf`s. Nothing is looked up at run time; the generated C
  is what a hand-written accessor would give (docs/design.md, "Zero cost").
* **One meaning, one spelling.** A description uses the core form where
  one exists, never a private helper with the same meaning. A private
  helper that has no core counterpart yet is a candidate, written as a
  macro over core forms and listed in the ISA's README.
* **Old spellings stay as deprecated aliases** until every ISA has
  converted (each marked `deprecated:` in its file); main keeps building
  at every step.

## Contents

1. [The ISA in scope](#the-isa-in-scope)
2. [Register files, zero registers, widths](#1-register-files-zero-registers-widths)
3. [Flags as registers](#2-flags-as-registers)
4. [Exceptions and traps](#3-exceptions-and-traps)
5. [Control flow and delay slots](#4-control-flow-and-delay-slots)
6. [Lanes](#5-lanes)
7. [Undefined values](#6-undefined-values)
8. [Arithmetic helpers](#7-arithmetic-helpers)
9. [Memory and byte order](#8-memory-and-byte-order)
10. [CPU models](#9-cpu-models)
11. [How isel, symexec and the prover read the forms](#how-isel-symexec-and-the-prover-read-the-forms)
12. [Per ISA: what to convert](#per-isa-what-to-convert)
13. [What is not done here](#what-is-not-done-here)

## The ISA in scope

The forms of topics 1–4, 8 and 9 depend on the ISA (which register files
it has, how it raises, its byte order, its model). They find it the way a
lexical variable is found: `definsn` wraps every body in

```lisp
(with-isa (ppu) ...body...)       ; = (macrolet ((%isa () ''ppu)) ...)
```

and each context-dependent core macro reads `(%isa)` through its
`&environment` (`isa-in-scope`). So an ISA's own helper macros
(`set-gpr32`, `update-cr0`) are ordinary `defmacro`s: they expand inside
the body, where the ISA is in scope, and need no resolution pass of their
own (MIPS's `defmipsmacro` becomes unnecessary). Code outside a `definsn`
(step functions, executors, helpers written as functions, a host form
family such as `defx86`) wraps itself in `(with-isa (isa) ...)`.

The name in scope is an ISA (`defisa`); its state type (`isa-state`)
keys the register, control and memory declarations (so the MIPS models
`r3000a` and `r5900`, two ISAs on one state `mips`, share them), and its
model (topic 9) keys the model forms. A tool that reads bodies outside an
expansion (isel's `canon`) binds `*isa-context*` to the instruction's ISA
(`(insn-canon insn)` does).

A context-dependent form used where no ISA is in scope is a transpile-time
error naming the form, never a silent default.

## 1. Register files, zero registers, widths

### Declaring

```lisp
(defregs ppu                                   ; the state type (isa-state)
  (gpr  :count 32 :width 64 :role :gpr)
  (fpr  :count 32 :width 64)
  (vr   :count 32 :width 128)
  (cr   :width 32 :fields ((crf 28 4 :count 8 :stride -4)
                           (lt 31) (gt 30) (eq 29) (so 28)))
  (xer  :width 64 :fields ((so 31) (ov 30) (ca 29) (count 0 7)))
  (lr   :width 64) (ctr :width 64) (fpscr :width 32) (vscr :width 32))

(defregs mips
  (gpr :count 32 :width (model-value :xlen) :storage 64 :zero 0 :role :gpr)
  (hi :width 64) (lo :width 64) ...)

(defregs rv64 (gpr :count 32 :width 64 :zero 0 :role :gpr :slot rv64-x))
```

A file is `(name &key count width storage zero zero-reads slot role
scratch fields uniform doc)`, or a view of other files' bits, `(name &key
count width alias join doc)`:

| Key | Meaning |
|---|---|
| `:count` | the number of registers; absent: one register (`(reg lr)`) |
| `:width` | the architectural width in bits; may be `(model-value key)`, resolved for the model in scope |
| `:storage` | the slot's element width when wider than `:width` (MIPS: 64-bit slots for a 32-bit model, holding the value zero-extended) |
| `:zero n` | register `n` is hard-wired to 0 and writes to it are dropped (RV64 x0, MIPS r0): its slot stays 0, so a read is a plain read and only `set-reg` tests `n` |
| `:zero-reads n` | register `n` reads as 0 whatever its slot holds (VU vi0: the slot may be written by a move but reads give 0); reads test `n` |
| `:slot` | the state accessor of the file (a function of the state); default `<conc-name><name>`, e.g. `ppu-gpr` |
| `:role` | `:gpr`: the integer file isel reads as the operand `(:reg n)`; `:flags`: a flags register (topic 2); `:end`: 1 when the lane ends (SM53's EXIT); `:discard`: 1 when the fragment is discarded (SM53's KIL), which a GPU translator's control summary reads (`src/isel/front.lisp`, `guest-flow`) |
| `:scratch t` | the register holds nothing between instructions, only what one instruction writes and reads itself (the PPU's `fpx`, the flags of the last floating-point operation): its writes are no instruction's result, and isel drops them |
| `:fields` | named fields at their architectural positions (topic 2) |
| `:codes` | the names of those of its `:fields` that are condition codes, `t` when the whole register is, `()` when none is; a `:role :flags` register must say. A condition code is what a computation leaves beside its result, a sticky one too, and that a later instruction reads as data. On a host, a write of one makes no result of an instruction, and the instruction's tile clobbers the register (`src/isel/host.lisp`). A bit that changes what later instructions do is none (an interrupt level, a register window, x86's direction flag): an instruction that writes one beside a result is no tile |
| `:uniform t` | one file for a group of states that run together, as a warp's uniform registers (SM86's `ugpr` and `upr`): each state of the group reads the same values, and a write is the group's. Its slot is the group's (a slot macro). isel's front names these files (`guest-uniform-files`), and a value that reads only them, fields and constants is the same in each state (`guest-uniform-value-p`): the cover can keep it once for the group or once in each state (the Switch 2 plan's H2) |
| `:alias (base lsb)` | a view: register `n` is bits `lsb` to `lsb + width - 1` of `base`'s register `n` (a file declared before it, with the same count). It has no storage: `(reg mm n)` is `(wrap 64 (reg st n))`, `(set-reg mm n v)` writes those bits and keeps the rest of `base`'s register (IA-32's MMX registers on the x87's) |
| `:join (part ...)` | a view: register `n` is the parts' registers `n`, the first in the low bits; its width is theirs summed. `(set-reg ymm n v)` writes each part its bits (x86-64's `ymm` of `xmm` and `ymmh`) |

`defregs` records the table (`find-regs`, `regs-files`, `regs-file`),
from which isel's kinds, the verifier's random states and the recompiler's
register map are derived (topic 10's work). The files with storage are
`find-regs`'s, the views `regs-views`', and `regs-file` finds either;
`rf-storage-bits` gives the bits of storage a view's register is. A view
is one place with what it names: isel reads `(reg mm n)` as the bits of
`(:rf st n)`, so a write through one name and a read through another are
one value to symexec and the prover (`isel_rview`), and a view named as a
place of its own is refused by the prover and the verifier. It does not define the struct: the struct stays the ISA's
`defstruct`, whose slot names are contracts with other areas
(`ppu-gpr`, `mips-pc`); `defregs` only names them.

PowerPC's `(RA|0)` is not a zero register: r0 is an ordinary GPR, and only
some operand positions read 0 for it. That is spelled at the operand,
`(reg0 gpr ra)`.

An instruction field that is an operand specifier, an addressing mode
and a register, is declared once: `(defspecifiers pdp11 (ss :reg 3
:mode 3) (dd :reg 3 :mode 3) (r :reg 3 :mode 0))` (core `isa.lisp`).
Where the mode is 0 the body reads and writes the field as a register,
`(reg r dd)`; isel takes the field as a register field there, with the
guard `(< dd 8)`, and tries each register the field may name (a guard
`(/= dd 7)` where R7, the PC, differs). A field with no mode bits is a
plain register field whose values are all tried.

A specifier whose mode and register are two fields, as the 680x0 draws
its effective address (Mode, Register), is declared by its mode field:
`(defspecifiers m68k (em :mode-of er :modes (0 1)) (dm :mode-of dr
:modes (0)))`. In each listed mode the body reads and writes the
register field as a register, `(reg d er)` in mode 0 and `(reg a er)`
in mode 1 (the 680x0's `with-ea`, as the PDP-11's `with-operand`, binds
a `macrolet` that names the fields). isel plans the instruction under
each listed mode, with the guard `(= em 0)` or `(= em 1)`, and the
proof keeps the mode fixed and the register fields free. Another mode
has no plan: the recompiler runs it in the interpreter.

### Reading and writing

| Form | Expands to | Notes |
|---|---|---|
| `(reg file n)` | `(aref (slot cpu) n)` (with `:zero-reads`: `(if (= n 0) 0 ...)`) | a register of a file with `:count` |
| `(reg file)` | `(slot cpu)` | a single register |
| `(reg0 file n)` | `(if (= n 0) 0 (reg file n))` | PowerPC's (RA\|0), MIPS's never needed |
| `(set-reg file n v)` / `(set-reg file v)` | `(setf (aref (slot cpu) n) v)`, inside `(unless (= n 0) ...)` with `:zero` | V must already be a value of the file's width: the body's `(wrap w ...)` is the meaning, `set-reg` adds none |
| `(set-reg-ext file n w v how)` | a W-bit result into the file's width WF | `how` is `:zero` (`(wrap w v)`), `:sign` (`(wrap WF (sext w v))`), `:keep` (`(dpb v (byte w 0) (reg file n))`, the high bits kept); when w = WF all three are `(wrap w v)` |

The width conventions, once:

* **A register result is `(wrap w ...)`** of the register's width, or of
  a narrower width when written through `set-reg-ext`.
* **A narrower result says how it extends**: x86's 32-bit writes are
  `(set-reg-ext gpr n 32 v :zero)`, its 8- and 16-bit ones `:keep`
  ([SDM] Vol. 1, 3.4.1.1); MIPS's 32-bit results are `(set-reg-ext gpr rd 32 v
  :sign)`, which in a 32-bit model (WF = 32) is the plain write and in a
  64-bit one the sign extension [MIPSIV] 1.4 — so `set-gpr32`,
  `set-gprx`, `reg32` disappear into one form whose model dependence is
  the file's width.
* **Reads at a narrower width** are `(wrap w (reg file n))` and
  `(sext w (reg file n))`: no form of their own.

## 2. Flags as registers

### The lesson of cc0

GCC described condition codes for most of its history as `cc0`, an
implicit register: "all instructions can have an implicit clobber of the
condition codes", and a flags user had to follow its setter directly
("In the past the definition and use were always adjacent") [GCCINT11,
18.15]. Nothing between a producer and a consumer could be scheduled,
because which instructions changed the flags, and which flags, was not in
the RTL; ports declared the flags' state with `cc_status` and
`NOTICE_UPDATE_CC` beside the instruction patterns. The replacement made
the condition code an ordinary hard register with explicit sets and uses,
and *CC modes* (`MODE_CC`, `SELECT_CC_MODE`) saying which flags a
comparison really produces, so liveness and combination work per kind of
condition [GCCINT11, 18.15.2]. The last cc0 targets were converted and cc0
was deleted in 2021 ("This removes CC0 and all directly related
infrastructure", [GCCCC0]).

What the kit takes from it, made concrete:

1. **No implicit condition code.** Flags live in named registers of the
   state (`rflags`, `cr`, `xer`, `fpscr`, `mxcsr`, `fcr31`, the SPU's
   `fpscr`, VU's `mac`/`status`/`clip`); nothing is "the current flags".
2. **Explicit producer/consumer dataflow.** A writer writes fields of the
   register; a reader names the register and the field. What lies between
   them is ordinary dataflow, so isel and the prover see which instruction
   produced the value a consumer reads (x86's CMP + SETcc pairs in
   `src/isel/x86.lisp` are found this way, not by adjacency).
3. **Per-field liveness.** A field is the unit of reading and writing, so
   a consumer needs exactly the fields it names (JZ needs `zf`, not
   `rflags`), as GCC's CC modes made "which flags" explicit.
4. **Explicit undefined.** A field the architecture leaves undefined is
   written `(undefined 1)` (topic 6), never left out and never written 0
   silently.
5. **Explicit partial writes.** A field an instruction does not change is
   not written (INC keeps `cf`, [SDM] "INC"); a write never implies
   anything about the other fields.

### Declaring fields

Fields are declared on the register, at their architectural bit
positions, LSB-0 (the core's numbering; an MSB-0 manual's bit k of an
n-bit register is n-1-k):

```lisp
(defregs x86
  (rflags :width 64 :role :flags :codes (cf pf af zf sf of)
          :fields ((cf 0) (pf 2) (af 4) (zf 6) (sf 7) (of 11)))
  (mxcsr :width 32 :fields ((ie 0) (de 1) (ze 2) (oe 3) (ue 4) (pe 5) (daz 6)
                            (im 7) (dm 8) (zm 9) (om 10) (um 11) (pm 12) (rc 13 2) (ftz 15)))
  ...)
```

A field is `(name lsb &optional (width 1) &key count stride)`; a field
with `:count` is an array of fields, element i at `lsb + i * stride`
(`stride` defaults to the width; PowerPC's CR fields, CR0 most
significant, are `(crf 28 4 :count 8 :stride -4)`).

### Reading and writing

| Form | Expands to |
|---|---|
| `(reg-field file field)`, `(reg-field file field i)` | `(bit-field (reg file) pos width)` |
| `(set-reg-field file field v)`, `(set-reg-field file (field i) v)` | `(set-reg file (dpb v (byte width pos) (reg file)))` |
| `(set-reg-fields file field1 v1 field2 v2 ...)` | one write: the old value with each field replaced; every `v` is computed from the state *before* the write (as `psetq`) |

Field names are compared by name (symbol name), so `(reg-field rflags cf)`
works in any package. Writing a field whose value is undefined:
`(set-reg-fields rflags af (undefined 1) ...)`.

Examples:

```lisp
;; x86 ADD r/m64, r64 (flags: OF SF ZF AF CF PF per the result)
(set-reg-fields rflags
  cf (carry-out 64 a b) of (add-overflow 64 a b) af (carry-out 4 a b)
  zf (b2i (= r 0)) sf (bit-at r 63) pf (even-parity 8 r))
;; x86 INC: CF is not written
(set-reg-fields rflags of ... sf ... zf ... af ... pf ...)
;; PowerPC record form: CR0 from the result, SO copied from XER
(set-reg-field cr (crf 0) (logior (ash (b2i lt) 3) (ash (b2i gt) 2) (ash (b2i eq) 1)
                                  (reg-field xer so)))
;; a consumer
(when (= (reg-field rflags zf) 1) (branch-to target))
```

A form family whose bodies name flags as variables (`defx86`: `cf`, `zf`
...) keeps that style: its binding reads `(reg-field rflags cf)` and its
write-back is one `set-reg-fields` of the flag variables the body set,
so the expansion and isel see the same per-field dataflow.

## 3. Exceptions and traps

### Raising

```lisp
(raise kind &key address access unit)
```

KIND is a keyword named by meaning. The standard kinds (an ISA maps the
ones it has; an ISA may declare more, documented in its table):

| Kind | Meaning | Examples |
|---|---|---|
| `:illegal` | no instruction has this encoding, or it is reserved | MIPS RI, x86 #UD, PowerPC program (illegal), RV64 illegal instruction |
| `:privileged` | the instruction needs a privilege the state lacks | PowerPC program (privileged), x86 #GP from CPL |
| `:cop-unusable` | a coprocessor/unit is disabled (`:unit n`) | MIPS CpU, x86 #NM |
| `:alignment` | a misaligned access (`:address`, `:access`) | PowerPC alignment, x86 #AC |
| `:address-error` | an address the access may not use, or misaligned where the ISA reports it as an address error (`:address`, `:access` `:fetch`/`:load`/`:store`) | MIPS AdEL/AdES |
| `:bus-error` | the bus refused the access (`:access`) | MIPS IBE/DBE |
| `:page-fault` | translation failed (`:address`, `:access`) | x86 #PF, PowerPC DSI/ISI |
| `:protection` | a protection check failed | x86 #GP, #SS |
| `:overflow` | integer overflow trap | MIPS Ov, x86 #OF (INTO) |
| `:divide-error` | integer division fault | x86 #DE |
| `:bound` | a bounds check failed | x86 #BR |
| `:syscall` | a system call instruction | MIPS Sys, PowerPC sc, RV64 ecall |
| `:breakpoint` | a breakpoint instruction | MIPS Bp, x86 #BP, RV64 ebreak |
| `:trap` | a conditional trap instruction's condition held | PowerPC tw/td, MIPS teq ... |
| `:float` | an enabled floating-point exception | x86 #XM/#MF, PowerPC program (FP) |
| `:debug` | a debug event | x86 #DB |
| `:machine-check` | | x86 #MC |
| `:interrupt` | an external interrupt (taken by a step, not an instruction) | MIPS Int |

### Mapping, once per ISA

```lisp
(defexceptions mips                     ; the state type
  :place (mips-exc cpu)                 ; where the pending code is left
  :record ((:address (aref (mips-cop0 cpu) 8) 32))   ; BadVAddr <- (wrap 32 address)
  :kinds ((:illegal +exc-illegal+) (:syscall +exc-syscall+) (:breakpoint +exc-break+)
          (:overflow +exc-overflow+) (:trap +exc-trap+) (:cop-unusable +exc-cpu+)
          (:address-error (:fetch +exc-adel+) (:load +exc-adel+) (:store +exc-ades+))
          (:bus-error (:fetch +exc-ibe+) (:load +exc-dbe+) (:store +exc-dbe+))))

(defexceptions x86 :place (x86-fault cpu) :exit (return-from x86-sem nil)
  :kinds ((:divide-error 1) (:debug 2) ... (:illegal 7) ...))
```

`(raise kind ...)` expands to the writes of `:record` for the keys given
(each place gets the argument, wrapped to the width given; an entry
`(key place width pos)` writes only bits pos .. pos + width - 1 of the
place, as MIPS's Cause.CE takes the unusable coprocessor), then the code
into `:place`, then `:exit` if the ISA has one. A kind with per-access
codes takes `:access`. A kind the ISA does not map is a transpile-time
error. What the exception *entry* does (vectors, EPC/SRR0, Cause.BD,
status bits) stays the ISA's step-level code (MIPS's
`r3000a-take-exception`, the R5900's), which reads the pending code: an
instruction raises, the step or the machine delivers.

### Precise state, stated once

**An instruction that raises writes nothing else**, except what `:record`
lists (the faulting address), which the exception defines. Its pc stays
at the instruction (the run-loop contract, [isa.md](isa.md)), and a delay
slot's flag says where it was. A body is therefore written in the shape

```lisp
(if TEST (raise kind ...) BODY)        ; or (when TEST (raise kind ...)) when there is no BODY
```

with every effect of the instruction in BODY. `raise` does not exit the
body by itself (except where the ISA's `:exit` says so, as x86's form
family does), so nothing may follow the `if` that writes state.

### Trap conditions in isel

Because every ISA spells a trap so, one recognizer serves all:
`split-traps` (`src/isel/symexec.lisp`) reads `(if TEST (raise ...)
ELSE)` as ELSE under the trap condition TEST: the instruction's value is
ELSE's when no TEST holds, and the plan carries the conditions (a
recompiler tests them and leaves for the interpreter, which raises). A
TEST that reads nothing and is false (a qualifier the encoding lacks:
Alpha's `(when (= (q-u %q) 1) ...)` in a plain CVTQL) raises never, so it
is no condition: only ELSE.
`(raise ...)` anywhere else is an effect (the instruction is not a tile).
It also recognizes the pre-norm spelling `(setf (X-exc cpu) code)` and a
`progn` of state writes ending in a raise, for an ISA not converted yet;
MIPS, converted, reads its traps through it (`symexec-traps`).

The generic front (`src/isel/front.lisp`) plans them for a guest whose
pair names it in `*trap-guests*` (the C bitcode's division by zero): the
instruction writes `(:trap)`, its conditions or'ed, and its other writes
are what it does where they are 0. A host tile that traps itself (x86's
DIV and IDIV, `:traps`) is offered to such an instruction alone; the host
may or its own conditions into `(:trap)` (x86: -2^63 by -1, which IDIV
cannot hold), and the prover holds every such tile's conditions to 0
wherever `(:trap)` is.

## 4. Control flow and delay slots

### Declaring

```lisp
(defcontrol mips
  :pc (mips-pc cpu) :npc (mips-npc cpu) :nnpc (mips-nnpc cpu)
  :taken (mips-jmp cpu)                  ; 1 when the instruction wrote the branch target
  :delay 1                               ; branch delay slots: 0 or 1
  :load-delay (:reg (mips-ldr cpu) :value (mips-ldv cpu) :when (model-has :load-delay))
  :addr-width 32 :insn-bytes 4
  :rel-base (mips-rel-base))             ; :next, or :npc for the VR4300 (a model form)

(defcontrol ppu :pc (ppu-pc cpu) :npc (ppu-npc cpu) :addr-width 64 :insn-bytes 4 :rel-base :pc)
(defcontrol spu :pc (spu-pc cpu) :npc (spu-npc cpu) :addr-width 18 :storage 32 :align 4 :insn-bytes 4 :rel-base :pc)
```

The model, for every ISA: `pc` is the instruction executing; `npc` the
next one; with one delay slot `nnpc` the one after. A step sets the
fall-through (`npc` <- pc + bytes, or `nnpc` <- npc + bytes), runs the
instruction, and with no exception pending moves the chain forward.

### Forms

| Form | Expands to |
|---|---|
| `(insn-pc)` | the pc place's value |
| `(branch-to target)` | delay 0: `npc` <- `(wrap addr-width target)` (aligned down with `:align`); delay 1: `nnpc` <- that, and `:taken` <- 1 |
| `(pc-rel offset)` | `(+ base offset)`, base the pc (`:rel-base :pc`), the delay slot's address as pc + bytes (`:next`, MIPS), or the next instruction's address npc (`:npc`, the VR4300: they differ for a branch in another branch's delay slot); `:rel-base` may be a model form giving the keyword; unwrapped: `branch-to` wraps |
| `(link-address)` | pc + bytes × (1 + delay), or npc + bytes × delay with `:rel-base :npc`: the return address past the delay slot |
| `(nullify)` | delay 1 only: the delay slot is not executed (a branch-likely not taken) |
| `(branch-now target)` | delay 0: `branch-to`; delay 1: a branch without a delay slot, `npc` <- target and `nnpc` <- target + bytes, `:taken` not written (SuperH's BT and BF beside its delayed branches) |
| `(set-reg-load file n v)` | with a load delay in effect (`:load-delay`'s `:when`): the in-flight register and value (a load to register 0 is dropped); else `(set-reg file n v)` |
| `(push-token kind target)` | with a control stack (`defstack`: its kind and target arrays, depth, size, and the exceptions): a token of KIND (a constant) and TARGET on top; past the size, `(raise overflow)` |
| `(pop-token kind)` | to the nearest token of KIND: it and the tokens above it dropped, `(branch-to its-target)`; with none, `(raise underflow)`. A translator follows the stack at translation time (src/isel/spvxlf.lisp) |
| `(end-block)` | nothing at run time: a marker that the instruction ends a translation block although it writes no pc (a context synchronizing instruction, an `mtmsr`) |
| `(step-begin)` / `(step-end)` | the fall-through before the instruction / the chain moved forward after it (no exception pending) |

Absolute targets are `(branch-to (logior (logand (insn-pc) hi-mask) ...))`
as the manual writes them: no form of their own. "Ends a block" is
derived: an instruction whose body (expanded) contains `branch-to`,
`nullify`, `branch-now`, `raise` or `end-block` ends one.

## 5. Lanes

**The canonical numbering is LSB-0: lane 0 is the least significant
w bits** — the same numbering as the core's bits, independent of the
vector's total width (128, 256, the VU's 4 × 32, MMI's 128, a 64-bit
half), and the numbering of x86, MIPS MMI, the VU, RISC-V V and AArch64.
Big-endian element numbering (PowerPC VMX, the SPU, SPIR-V composites
as the kit lays them out, the RSX's) is a **named view**:

| Form | Meaning |
|---|---|
| `(lane-le w v i)`, `(set-lane-le w v i x)`, `(vlanes-le w n (i) expr)` | canonical: lane i at bits [w·i, w·i + w); `vlanes-le` builds an n-lane vector |
| `(lane-be w v i &optional (total 128))`, `(set-lane-be ...)`, `(vlanes-be w (i) expr &optional (total 128))` | the view: element i at lane (total/w − 1 − i) |
| `(vmap w fn v...)`, `(vsplat w x)` | lane-wise; numbering-free |

Transition (the names): today's `lane`, `set-lane` and `vlanes` number
big-endian and stay so, deprecated, while the ISAs convert: each ISA
spells its lanes as its manual does, `lane-be` (PowerPC, the SPU, SPIR-V,
the RSX's programs, `src/core/shade.lisp`) or `lane-le` (x86's
`x86-lane`, MMI's `ele`, the VU's lanes x y z w = 0 1 2 3 from the least
significant). When no deprecated use remains, `lane`, `set-lane` and
`vlanes` become the canonical LSB-0 names (and `lane-le` an alias): that
last step is one commit with no semantic change for any converted ISA.
isel (`canon`) reads both views as canonical lanes with the index
converted, so a guest's `lane-be` and a host's `lane-le` of the same
bits unify.

## 6. Undefined values

Two different things, never confused:

| Form | Meaning | Reference value | isel |
|---|---|---|---|
| `(undefined w)` | the architecture leaves this W-bit value undefined ("the result is undefined", an undefined flag) | 0, and `*undefined*` <- 1 | a guest's may be covered by any host value; a host's never covers a defined guest value |
| `(undefined-behavior)` | nothing is guaranteed, not even a value (SPIR-V's "behavior is undefined") | 0, and `*undefined*` <- 2 | never matched |
| `(unsourced "why")` | *we* do not know what the instruction does here: no source says it. WHY says what the source gives (`"[KEY]: name and encoding only"`) | none: the run stops with the instruction's name and WHY | a guest instruction is refused with WHY in the cases that reach it; a host's makes no tile there |
| `(model-choice x)` / `(model-choice x "source")` | implementation-defined (or architecturally undefined) and *this model* gives X, as observed or as its manual says; cite the source | X | exactly X (it is a real value: `canon` strips the marker) |

`unsourced` is a whole body, or the part of one that no source covers:

```lisp
(definsn gcn v-foo-b32 "..." (unsourced "[KEY]: name and encoding only"))
(definsn gcn v-bar-b32 "... clamp:1 ..."
  (if (= clamp 1) (unsourced "[KEY]: clamp on an integer is not said") (set-reg ...)))
```

The encoding is registered as any other, so the decoder and the listing know
the instruction. Never write a nil body, a counter or a guess in its place: a
nil body says "does nothing" (NOP), and isel plans it as that. A sourced
instruction whose result the architecture leaves open is `(undefined w)`, not
`unsourced`. `tools/isa-sweep.py --list` counts the instructions whose whole
body is the form.

`*undefined*` is for tests: the reference evaluation records that an
undefined value was produced; tests reset it. SPIR-V's `spv-undef` and
`spv-ub` become these two; every "undefined: we write 0" in an ISA
becomes `(undefined w)` when any value is right, or `(model-choice 0
"...")` when the model really gives 0 (the Cell's `fctiw` high word is
`(model-choice ...)` with ps3autotests cited).

## 7. Arithmetic helpers

Moved into `src/core/bits.lisp` under neutral names; each ISA uses them
instead of its own (the old names stay as aliases until converted):

| Form | Meaning | Replaces |
|---|---|---|
| `(borrow-out n a b &optional (bin 0))` | the borrow of n-bit a − b − bin | `x86-borrow-out` |
| `(sub-overflow n a b &optional (bin 0))` | signed overflow of n-bit a − b − bin | `x86-sub-overflow` |
| `(even-parity n x)` | 1 when the low n bits have an even number of ones | `x86-even-parity` |
| `(sats w x)`, `(satu w x)` | the integer X clamped to the signed / unsigned w-bit range | VMX `vmap-sat` bounds, MMI `sat16`, `pack` saturation, GTE limits |
| `(sats-p w x)`, `(satu-p w x)` | 1 when that clamp changes X (VSCR.SAT, the GTE flags) | |
| `(avgr w a b &optional (sign :unsigned))` | ⌊(a + b + 1) / 2⌋ of w-bit values read signed or unsigned | VMX vavg*, x86 pavg*, MMI |
| `(absdiff w a b &optional (sign :unsigned))` | \|a − b\| | VMX vabsdu (SPU absdb), x86 psadbw's terms, MMI pabs* |
| `(cls n x)` | count of the leading bits equal to the sign bit, the sign bit excluded | MMI plzcw, AArch64 CLS |
| `(bitrev n x)` | the n-bit value with its bits reversed | `spv-bitrev`, RV64 Zbkb brev8's parts |
| `(mulh n a b &optional (sign :unsigned))` | the high n bits of the 2n-bit product (an n-bit pattern); `:signed`, `:unsigned` or `:signed-unsigned` | PowerPC mulhw/mulhd, x86 MUL/IMUL's high half, MIPS mult's HI, RV64 mulh* |
| `(lut3 n table a b c)` | the n-bit truth table TABLE (8 bits: bit `4a + 2b + c` the result) of a, b and c, bit by bit; a constant table folds at expansion to its smallest Shannon split (0xC0 `(logand a b)`, 0x96 the XOR of three, 0xF0 a), a run-time one is the minterm sum; a constant past 8 bits is an error | SM53's local `lut3` (LOP3), SM86's LOP3 and PLOP3 (the Switch 2 plan's H7) |
| `(lut3-expression n table a b c)` | the folded form of a constant TABLE, for code that builds forms: symexec folds `(lut3 n table ...)` with it once the table is known | |

Already in core and to be used everywhere: `carry-out`, `add-overflow`,
`saturate`, `clz`, `ctz`, `popcnt`, `bswap`, `rotl`, `rotr`, `ones`.

## 8. Memory and byte order

### The two layers

* **The core memory's own layout is the host's concern.** The guest
  memory (`src/core/mem.lisp`) is a flat 4 GiB byte space; the order in
  which an n-bit `host-mem-read` assembles bytes is `*mem-layout*`
  (`:be` today, a build constant). A guest never assumes it.
* **Every access says its byte order.** `(mem-read n a order)` /
  `(mem-write n a v order)`, ORDER `:be` or `:le` (or a model form
  resolving to one); without ORDER, `:be` (the deprecated pre-norm
  spelling). The expansion swaps (`bswap`) exactly when ORDER differs
  from `*mem-layout*`, so on a little-endian layout the little-endian
  guests' accesses are plain loads.

### The ISA's memory

```lisp
(defmem ppu  :order (model-value :endian) :addr-width 64)   ; ppc64be (cell) or ppc64le
(defmem mips :order :le :addr-width 32)
(defmem rv64 :order :le :addr-width 64)
```

| Form | Expands to |
|---|---|
| `(mem n a)`, `(set-mem n a v)` | `(mem-read n (ea a) order)`, `(mem-write n (ea a) v order)` with the ISA's order |
| `(ea x)` | `(wrap addr-width x)`: the effective address at the ISA's address width |
| `(mem-order)` | the ISA's order, a constant keyword |

The core memory takes the address modulo 2^32 (the flat space); a wider
address space or an MMU is a machine's mapping, as before. An ISA whose
code cannot have its addresses wrapped at 32 bits (A64 on Horizon) says
`:space BITS`: `(mem n a)` is then `(wmem-read n (ldb (byte BITS 0) a)
order)`, an access of the core's **wide space**, a sparse space of 2^BITS
bytes apart from the flat one, little-endian in its layout
(`*wmem-layout*`), which a resolute reserves with `host-wmem-reserve`
before the first access (`(defmem a64 :order :le :addr-width 64 :space
39)`). The flat space's expansions do not change: a build without such
an ISA has nothing of the wide space in its C. A machine
whose devices sit in the address space routes the ISA's accesses through
its bus: `(defmem mips :order :le :addr-width 32 :bus mips-bus)` makes
`(mem 32 a)` the call `(mips-bus-read32 (wrap 32 a))` (functions that
return values already in the ISA's order; MIPS's `bus.lisp`). An ISA's
`bus.lisp` is one form of core's `defbus` (`src/core/bus.lisp`, shared by
every ISA): the functions with the flat memory as their default, and the
`defmem` again. A machine defines them again by hand or declares its map
once with `defbusmap`; how a device access reaches the device (a bus call
an access, or a host fault on a protected page) is chosen at build time
for the guest/host pair from its costs (`bus-mmio-mechanism`).

A space of an ISA's own, held in its state, is `:space BITS :slot ACCESSOR`:
`(defmem spu :order :be :addr-width 18 :space 18 :slot spu-ls :instances 8)`
makes `(mem 128 a)` the access `(smem-read spu-ls 18 128 a :be)` of the byte
array `(spu-ls cpu)`, each byte's address wrapped to BITS (the SPU's 256 KiB
local store). Either kind of declared space has a **write hook**,
`<state>-mem-wrote` (or `:write-hook NAME`), called after each write with
`(cpu addr nbytes)` (`(addr nbytes)` for the wide space, which no state
holds): core defines it empty, and a recompiler whose guest keeps code in
the space redefines it to drop the blocks written over. It returns true
when code was written over: recompiled code that stored there then leaves
its block (docs/rec.md). `:instances N` says
how many states of the ISA a machine runs at once, each with its own space:
what a table of code held in local memory is sized by. Both are read from
`(core::find-mem state)`. isel sees neither hook nor array: CANON reads the
accesses as `(wmem-read n a)` and `(smem-read n a BITS)`, and a host's table
maps them to its own (docs/isel.md, "The generic front").

**PowerPC once, two byte orders.** The PowerPC description is written
with `mem`/`set-mem` and the model's `:endian` (`:big` for the Cell,
`ppc64be`; `:little` for `ppc64le`), [PPCISA] Book I 1.10 and Book III's
MSR[LE]: little-endian mode is a model property chosen at build time,
not a run-time MSR bit (a model that switches at run time would read the
MSR in its `:order`, but none does). Byte-reversed loads (`lwbrx`) are
`(bswap n (mem n a))` in either model. Vector element order follows the
same parameter (`lane-be` in big-endian models; a little-endian model's
VMX numbering is the model's, to be written when ppc64le gets VMX).

**isel's guest-memory models** come from these declarations: `canon`
writes an access with a byte order as the core memory's access, swapped
when the order differs from the layout (`(mem 32 a)` of a little-endian
ISA is `(bswap 32 (mem-read 32 (wrap aw a)))`), the terms
`guest-memory-model` in `ppcx86.lisp` already maps onto a host; the
prover also reads `mem-read`'s third argument (`:le` assembles bytes
little-endian).

## 9. CPU models

One mechanism for PowerPC's models (one per build), MIPS's (several per
build), x86's host CPU, the cost models and RV64's extensions.

```lisp
(defmodel cell :family ppc :isa ppu
  :doc "Cell Broadband Engine PPU: 64-bit PowerPC (PowerISA 2.02) with VMX"
  :endian :big
  :features (:estimate-tables :fctiw-sext :vmx-left-right)
  :cache-line 128 :reservation 128 :timebase-hz 79800000)

(defmodel r3000a :family mips :level 1 :xlen 32 :features (:load-delay :gte))  ; :isa defaults to the name
(defmodel r5900  :family mips :level 3 :xlen 64 :features (:mmi :pipe1 :fpu-single :vu0))
(defmodel host :family x86 :isa x86 :role :host :features (:sse2 :avx2 ...) :march "znver4")
(defmodel rv64gc :family rv64 :isa rv64 :features (:i :m :a :f :d :c :zicsr))
```

* A model has a name, a **family** (the description it instantiates), an
  **ISA** (the `defisa` name its instructions are defined under: the
  model's own name for MIPS, whose models coexist; `ppu` for PowerPC,
  whose build has one), **features** (keywords) and **properties** (any
  other key). `:role` is `:cpu` (default: a CPU the description runs or
  runs on), `:host` (the CPU the build is for: its features say which
  host forms exist) or `:cost` (a cost model, `defcostmodel`, which
  registers itself as a model of its host ISA with its `:props`).
* **Several per build**: every model file loaded is a model of the build;
  a family instantiates its instructions once per model whose ISA it
  defines (`defmips` does so today; a family that wants one model per
  build loads one file, as PowerPC does).
* **Resolved at transpile time**: in a body (an ISA in scope),

  | Form | Value |
  |---|---|
  | `(model-case (:cell form...) ((:gekko :broadway) form...) (t form...))` | the forms of the first clause naming the model in scope (or T); none: nil |
  | `(feature-case (:mmi form...) (t form...))` | the same, by the model's features |
  | `(model-value key)` | the model's property, a constant (an error if it has none) |
  | `(model-has feature)` | `t` or `nil`, a constant |
  | `(with-model (isa) body...)` | BODY with ISA (and so its model) in scope: `with-isa` |

  and at compile time `(find-model name)`, `(isa-model isa)`,
  `(model-prop model key)`, `(model-features model)`,
  `(family-models family &optional role)`, `(model-has-all model
  features)`.
* **Instructions that exist per feature**: `(definsn isa name enc
  (:feature :zbb) ...)` defines the instruction only when the ISA's model
  has every feature listed (RV64's extensions; the R5900's MMI already
  does this by encoding tables). A host form family filters the same
  way against the `:host` model (x86's `:cpuid` lists: `x86-form-host-p`
  is `(model-has-all host-model (x86f-cpuid f))`).
* **Build selection** is unchanged: `XSPE_<ISA>_MODEL` / `XSPE_MIPS_MODELS`
  choose the files, `cmake/hostcpu.cmake` writes the host model
  (`<build>/gen/hostcpu.lisp`), `XSPE_COST_CPU` / `XSPE_COST_GPU` the
  cost models.
* **The build** is a model of role `:build` (`<build>/gen/build.lisp`,
  written by `cmake/switch.cmake`): its features are the build's switches
  that are on (`:hle`, `:interp`, `:mips-bus`), its properties the machine
  and the mode. `build-case`, `build-has` and `build-value` read it
  anywhere, with no ISA in scope (docs/design.md, "Build switches").

The family-specific spellings (`defhostcpu`, `x86-host-has-p`) become
aliases of these and then go; PowerPC's (`defppcmodel`,
`ppc-model-case`, `ppc-model-feature-case`, `ppc-model-value`) and MIPS's
(`defmipsmodel`, `mips-model-case`, `mips-feature-case`,
`mips-model-value`, `defmipsmacro`, `mips-resolve`) are gone, and
`with-mips-model` is `with-isa` of the model's ISA.

## How isel, symexec and the prover read the forms

`canon` (`src/isel/match.lisp`) keeps the core vocabulary as written and
expands the areas' macros. With the ISA in scope (`*isa-context*`,
`insn-canon`) it reads the new forms as:

| Form | canon |
|---|---|
| `(reg F n)`, F of role `:gpr` | `(:reg n)` (as the pre-norm `(gpr n)`) |
| `(reg F n)`, other files | `(:rf F n)`; a single register `(:rf F)` |
| `(reg V n)`, `(set-reg V n v)`, V a view (`:alias`, `:join`) | their expansion: the bits of the files V names |
| `(reg0 F n)` | `(if (= n 0) 0 <reg>)` |
| `(set-reg F n v)` | `(setf <reg> v)`, inside `(unless (= n 0) ...)` for a `:zero` file |
| `(set-reg-ext ...)` | its expansion, then as above |
| `(reg-field F f [i])` | `(:flag F f [i])`: a field is a place of its own (per-field liveness) |
| `(set-reg-field ...)`, `(set-reg-fields ...)` | `(setf (:flag F f) v ...)`, one place per field |
| `(model-choice x ...)` | x |
| `(lane-be ...)`, `(lane-le ...)` | the canonical lane with the index converted |
| `(model-case ...)` and the other model forms | resolved for the model in scope |
| `(mem ...)`, `(set-mem ...)`, `(ea x)`, `(insn-pc)`, `(pc-rel o)`, `(link-address)` | expanded for the ISA in scope; an ordered `mem-read`/`mem-write` as the core memory's access, swapped where the order is not the layout's |
| `(branch-to x)` | expanded for the ISA in scope: the write of `npc` (or of `nnpc` and `:taken`), so a conditional branch is that place chosen between its target and its old value |
| `(set-reg-load f n v)` | expanded for the ISA in scope: the load in flight's register and value, or the register itself without a load delay |
| `(macrolet defs body...)` | `(progn body...)`, its macros expanded with DEFS in scope (the PDP-11's `with-operand`) |
| `(mulh ...)`, `(as-int ...)` | their definitions (`ldb` of the product of the operands read signed or unsigned), until a host tile names `mulh` |

symexec reads a `block` as its body while no `return-from` in it is
reached (the PDP-11's abort exit, left out where every operand is a
register); a reached one makes the instruction unsupported.
symexec records `raise`, `nullify`, `end-block` and `set-mem` as
effects (never dropped, so an instruction
with one is not a plain tile), and reads a `(:rf ...)` or `(:flag ...)`
place written earlier in the instruction as the value written.
`split-traps` turns `(if TEST (raise ...) ELSE)` and `(when TEST (raise
...))` into `(trap-cond TEST)` markers and `symexec-traps` returns the
writes when no trap condition holds and the conditions, as described in
topic 3 (`tests/isel/norm.lisp`, `isel_norm`, shows every form of the
test ISA so read). The prover (`prove.lisp`) reads `(undefined w)` as a
free w-bit input and `mem-read`'s order argument.

## Per ISA: what to convert

Each list is the ISA agent's work; the core forms exist before it starts.
"Keep" means no change is needed.

**x86 (src/isa/x86, tools/sdmgen; agent 1)**

* `defisa x86` (or `with-isa (x86)` in `defx86`'s expansion) so the
  forms have an ISA; `defregs x86`: `gpr` (16 × 64, `:role :gpr`),
  `xmm`/`ymmh`, `rflags` with its fields (the six slots `cf`...`of`
  become fields of one `rflags` slot), `mxcsr`.
* `x86-set-reg` → `set-reg-ext` (`:zero` for 32, `:keep` for 8 and 16);
  `defx86`'s flag write-back → one `set-reg-fields`; reads →
  `reg-field`.
* `(:undefined f...)` flags: write `(undefined 1)` in the body (sdmgen),
  keep the option as documentation.
* `x86-raise` → `(raise kind)` with `defexceptions x86 ... :exit
  (return-from x86-sem nil)`; the fault names map to kinds (de →
  `:divide-error`, ud → `:illegal`, gp → `:protection`, ...).
* `x86-borrow-out`, `x86-sub-overflow`, `x86-even-parity` → the core
  names (sdmgen emits them); `x86-lane` → `lane-le`; `x86-vmap256` keep
  (lane-wise).
* `hostcpu.lisp`: `defhostcpu` → `defmodel host :family x86 :role :host`;
  `x86-host-has-p` → `model-has-all`.
* Cost models: nothing (defcostmodel registers itself as a model).

**PowerPC (src/isa/ppc; agent 2)**

* `defregs ppu` (gpr fpr vr cr xer lr ctr fpscr vscr vrsave), CR and XER
  fields; `gpr`/`fpr`/`vr` → `reg`; `gpr0` → `reg0`; `cr-bit`,
  `cr-field`, `xer-so/ov/ca`, `set-cr-field`, `set-xer-ca/ov` →
  `reg-field`/`set-reg-field(s)` (keep the PowerPC-named macros only as
  MSB-0 conveniences over them, or drop them).
* `raise` (its own) → core `raise` with `defexceptions ppu` (`:trap`,
  `:illegal`, `:privileged` for the SPR case, ...); drop the `(:shadow
  #:raise #:branch-to)` of package.lisp.
* `branch-to` → core, `defcontrol ppu`; `(+ (ppu-pc cpu) ...)` → `pc-rel`.
* Memory: `defmem ppu :order (model-value :endian) :addr-width 64`;
  `mem-read`/`mem-write` → `mem`/`set-mem`; add `:endian :big` to the
  cell model; a `ppc64le` model file (a generic 64-bit little-endian
  PowerPC: no VMX left/right, IEEE estimates).
* `model.lisp` → `defmodel` (`defppcmodel` and the three forms as aliases,
  then gone).
* VMX: `lane`/`set-lane`/`vlanes` → `lane-be`...; `vmap-sat`'s clamps →
  `sats`/`satu`/`sats-p`; vavg → `avgr`; mulh → `mulh`.
* Undefined: fctiw's high word → `(model-choice ...)` (cell) /
  `(undefined 32)`; other "undefined" bits likewise.

**The SPU (src/isa/spu; agent 2)**

* `defregs spu` (gpr 128 × 128, fpscr, srr0); `gpr` → `reg`.
* `branch-to`, `rel-target`, `abs-target` → `defcontrol spu :addr-width 18
  :align 4` and core forms; the halt instructions are not exceptions on
  the SPU (they stop it): keep `spu-halt`, but `spu-illegal` → `raise
  :illegal` mapped to the halted/invalid status.
* Lanes → `lane-be`; local store accesses keep `ls-read` (a private
  memory, big-endian: spell its order explicitly when it is rewritten).
* `soft.lisp`/`float.lisp` are the IEEE agents'.

**RV64 (src/isa/rv64; agent 3)**

* `defregs rv64 (gpr :count 32 :width 64 :zero 0 :role :gpr :slot rv64-x)`;
  `gpr`/`set-gpr` → `reg`/`set-reg`.
* `defcontrol rv64`, `branch-to` → core; `(+ (rv64-pc cpu) (b-imm))` →
  `(pc-rel (b-imm))`.
* `rv-load`/`rv-store` → `defmem rv64 :order :le` and `mem`/`set-mem`.
* `defexceptions rv64` (`:illegal`, `:syscall`, `:breakpoint`).
* A model: `defmodel rv64i :family rv64 :features (:i)`, `XSPE_RV64_MODEL`,
  and `(:feature ...)` on instructions of extensions.

**MIPS (src/isa/mips; agent 3)**

* `defregs mips` (`gpr` with `:width (model-value :xlen) :storage 64 :zero
  0`, gprhi, hi lo hi1 lo1 sa, cop0, fpr, fcr31 with its condition and
  flag fields, cop2d/cop2c, vf, vacc); `set-gpr32`, `set-gprx`, `reg32`,
  `xgpr`, `sgpr` → `set-reg-ext`, `(wrap ...)`/`(sext ...)` of `reg`
  (they need no `defmipsmacro` any more).
* `defcontrol mips` (delay 1, the load delay); `branch-to`,
  `branch-target`, `nullify`, `link-address`, `set-gpr-load` → core;
  exec.lisp's step uses `step-begin`/`step-end`.
* `raise`, `raise-address`, `raise-cpu` → `raise` with `:address`,
  `:access`, `:unit`; `defexceptions mips` as above.
* `mips-load`/`mips-store` → `defmem mips :order :le` (bus.lisp:
  `:bus mips-bus`).
* `model.lisp` → `defmodel`; `defmipsmacro`, `mips-resolve`,
  `with-mips-model` → aliases of `with-isa` (the resolution pass goes).
* MMI: `ele` → `lane-le`, `sat16` → `sats 16`, `lane-flag` keep (a mask
  helper; a core candidate). VU0 macro mode: lanes `lane-le`.
* `isel/mips.lisp`'s `raise-form-p`/`mips-split-traps` → the generic
  `split-traps` (isel agent, or MIPS's agent to keep its pair working).

**VU (src/isa/vu; agent 3)**

* `defregs vu`: vf's lanes as 128 registers of 32 bits (x y z w of vf r at
  4 r .. 4 r + 3; vf0's 0 0 0 1.0 is micro.lisp's `vf`), vi with `:zero 0
  :zero-reads 0`, acc, q p i r, mac and status with their fields, clip;
  `vi`/`set-vi`, the accumulator and the special registers → `reg`/`set-reg`.
* `defcontrol vu :delay 1` on the pc/npc/nnpc chain, as MIPS's (no ISA
  keeps a pending target of its own); `branch` → `branch-to`, `pc-rel`,
  `link-address`; `vu-step` uses `step-begin`/`step-end`.
* `dmem` → `mem`/`set-mem` with `defmem vu :order :le`.
* MAC and status flags: `vu-set-mac` and `vu-set-fdiv` write status's
  fields with `set-reg-fields`.

**SPIR-V (src/isa/spirv; agent 3)**

* `spv-undef` → `(undefined w)`, `spv-ub` → `(undefined-behavior)` (keep
  the old names as aliases until rsxspv/spuspv read the new ones;
  `*spv-undefined*` → `*undefined*`).
* Composites → `lane-be` (component 0 most significant, as now), or move
  the layout to LSB-0 with the shading pipeline (a decision for that
  agent with the plumbing agent, who owns shade.lisp).
* `spv-bitrev` → `bitrev`.

**The RSX, the PS1 GPU, the GS (agent 3, numerics only)**

* RSX `reg` (method registers, defrsx.lisp) shadows core's `reg`: rename
  it (`mreg`) or keep the `(:shadow #:reg)`; its programs' lanes →
  `lane-be`; `vp-sat`/fp saturation → `sats`/`satu` where integer.
* psxgpu `sat5` → `satu 5`; GS saturations likewise.

**src/sys (the plumbing agent)**: `src/sys/ps1/bios/kernel.lisp` defines
its own `reg`/`set-reg` (MIPS registers for HLE): shadowed now; convert
to `(with-isa (r3000a) (reg gpr n))` or rename.

## What is not done here

* Topic 10 (one host-layer framework and one verifier, derived from the
  declarations above) is the later isel agent's: the tables `defregs`,
  `defexceptions`, `defcontrol`, `defmem` keep are its input.
* The graphics state (topics 11–12) and the float primitives
  ([float.md](float.md)) are other agents'.
