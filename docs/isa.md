# Adding an ISA

## Index

* [Contents](#contents)
* [One description, two roles](#one-description-two-roles)
* [Layout](#layout)
  * [The directory and its package](#the-directory-and-its-package)
  * [`files.cmake` and how the build finds it](#filescmake-and-how-the-build-finds-it)
  * [Where else to mention it](#where-else-to-mention-it)
* [State, encodings and decoding](#state-encodings-and-decoding)
  * [`defisa` and the state](#defisa-and-the-state)
  * [Encodings: `definsn` and fixed-width ISAs](#encodings-definsn-and-fixed-width-isas)
  * [Variable-length ISAs: host-form registries](#variable-length-isas-host-form-registries)
  * [Decoder and executor](#decoder-and-executor)
  * [Emitter (host role)](#emitter-host-role)
* [Semantics](#semantics)
  * [The vocabulary](#the-vocabulary)
  * [What symbolic execution understands](#what-symbolic-execution-understands)
  * [Checking semantics](#checking-semantics)
* [Generating from a specification](#generating-from-a-specification)
  * [Candidate sources for the next ISAs](#candidate-sources-for-the-next-isas)
* [As a guest](#as-a-guest)
* [As a host](#as-a-host)
  * [1. Tiles: the host layer `src/isel/<host>.lisp`](#1-tiles-the-host-layer-srcisellisp)
  * [2. A cost model: `src/isa/<host>/cost/<model>.lisp`](#2-a-cost-model-srcisacostlisp)
  * [3. The recompiler](#3-the-recompiler)
  * [4. The pair: `src/isel/<guest><host>.lisp`](#4-the-pair-srcisellisp)
* [GPU hosts](#gpu-hosts)
* [Model variants](#model-variants)
* [Tests](#tests)
* [Checklist](#checklist)

This is the guide for describing a new instruction set in the kit: a CPU such
as RISC-V or AArch64, a guest such as SH-4 or VAX, or a GPU API. It assumes
[design.md](design.md) (guests, hosts, machines) and [lisp.md](lisp.md) (the
static subset, the core vocabulary) and refers to the other documents for
depth. `src/isa/rv64` is a small, real, buildable example of every step
below. It covers RV64G's encodings and semantics (156/156 across `rv64i` and
`rv64g` models) in both
roles, and the text quotes it alongside x86-64 (`src/isa/x86`, a host),
PowerPC (`src/isa/ppc`, a guest) and SPIR-V (`src/isa/spirv`, a GPU host).
A new ISA is written in the normalized vocabulary from the start
([norm.md](norm.md): `defregs`, `defexceptions`, `defcontrol`, `defmem`,
`defmodel`, and the forms they give its bodies); the existing ISAs are
being converted to it, so their spellings quoted below may be the
pre-norm ones.

## Contents

1. [One description, two roles](#one-description-two-roles)
2. [Layout](#layout)
3. [State, encodings and decoding](#state-encodings-and-decoding)
4. [Semantics](#semantics)
5. [Generating from a specification](#generating-from-a-specification)
6. [As a guest](#as-a-guest)
7. [As a host](#as-a-host)
8. [GPU hosts](#gpu-hosts)
9. [Model variants](#model-variants)
10. [Tests](#tests)
11. [Checklist](#checklist)

## One description, two roles

An ISA has **one** description in `src/isa/<isa>`, derived from its
specification. *Guest* and *host* are roles that a build gives it
(`XSPE_MACHINE` chooses the guests, `XSPE_HOST` and `XSPE_GPU` the hosts). They
are not properties of the description. The same `definsn` body is what the
interpreter runs when the ISA is a guest, and it is what instruction
selection reads as a tile when the ISA is a host. That is why a host is
modelled as rigorously as a guest, including instructions that no build
uses yet.

| Part | Shared | Guest role | Host role |
|---|---|---|---|
| state struct, register accessors | ✓ (the semantics run on it in both roles) | the machine state | sample states for tests and verification |
| encodings (`definsn` / `defx86`), decoder | ✓ | decoding guest code | the emitter's bytes, decoding emitted code in tests |
| semantics in the core vocabulary | ✓ | executed (interpreter) | read as tiles (isel), executed to verify plans |
| executor, step and run loop | | `define-executor`, `<isa>-step`, `<isa>-run` | |
| assembler | test programs (both) | | |
| run-time encoder/emitter | | | `rv64-enc/*`, `x86-emit` |
| cost model | | | `cost/<model>.lisp` |
| isel host layer and tiles | | the guest side of a pair | `src/isel/<isa>.lisp`, the host side of a pair |
| recompiler | | the pair glue's guest half | register map, trampolines, code cache |

`src/isel/pair.lisp` (`insn-pair-tilings`, `verify-insn-pair`) shows both roles working together for RV64 (as do
`src/isel/mips.lisp` and `pair.lisp` for MIPS, whose models are hosts
of each other: the R5900 covers the R3000A). It is the
identity pair RV64 → RV64. The generic matcher covers each RV64 guest
instruction with RV64 host tiles taken from the same description, and
`verify-insn-pair` checks every covering against the interpreter on random
inputs (test `isel_rv64`). Both roles therefore read the semantics the
same way.

Everything is resolved at build time. A role, a pair or a model is chosen
by CMake and expanded by ctil, and the generated C never dispatches on the
guest or the host at run time ([design.md](design.md), "Zero cost").

## Layout

### The directory and its package

```
src/isa/<isa>/
  files.cmake      the files in load order (package.lisp first)
  package.lisp     (defpackage :isa.<isa> (:use :cl :core) (:export ...))
  state.lisp       defisa, the state struct, accessor macros
  gen/             Lisp generated from the specification, committed
  ...              semantics, executor, assembler, encoder (below)
  cost/            cost models, if it can be a host (generated)
  model/           CPU model variants, if the family has them
  README.md        what the ISA covers, its forms, its sources
```

* **Name**: lower case, short (`ppc`, `spu`, `x86`, `rv64`; `a64` would be
  a good name for AArch64). File names have at most 8 characters where
  possible ([design.md](design.md)). In pair file names an ISA uses its
  *pair name*, which is its directory name unless its `files.cmake` sets
  `XSPE_PAIR_NAME_<isa>`. SPIR-V does so (`set(XSPE_PAIR_NAME_spirv spv)`),
  which gives `spuspv.lisp`.
* **Package**: `ISA.<NAME>`, using `CL` and `CORE` only. Export the state
  contract (the struct, its accessors) and the entry points other areas
  call, nothing else. ctil names C symbols after the last part of the
  package (`ISA.RV64::RV64-STEP` becomes `rv64__rv64_step`).
* **Headers**: every file starts with `;;;; name.lisp - one line` and
  `;;;; SPDX-License-Identifier: GPL-3.0-or-later`, then `(in-package
  :isa.<isa>)`.

### `files.cmake` and how the build finds it

`src/isa/rv64/files.cmake`:

```cmake
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/state.lisp
    ${CMAKE_CURRENT_LIST_DIR}/defrv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gen/opcodes.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rv64i.lisp
    ${CMAKE_CURRENT_LIST_DIR}/exec.lisp
    ${CMAKE_CURRENT_LIST_DIR}/enc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/asm.lisp)
```

You do not register the ISA anywhere. `src/files.cmake` globs
`src/isa/*/files.cmake`, sets `XSPE_<ISA>` (`XSPE_RV64`) to each ISA's
files whatever its role, and lists the names in `XSPE_ISAS`. Only the ISAs
the build gives a role (the machine's `XSPE_GUESTS`, `XSPE_HOST` and the
GPU's ISAs) go into `XSPE_LISP`, the program the emulator binary is made
from. Tests load `${XSPE_CORE} ${XSPE_<ISA>}` directly, so a new ISA is
tested in every build from its first commit. `tests/CMakeLists.txt`
includes `tests/isa/<isa>/tests.cmake` for every ISA in `XSPE_ISAS`.

A `files.cmake` can select a variant before it appends its files (see
[Model variants](#model-variants) and `src/isa/ppc/files.cmake`). Choices that
belong to a role are made only in that role. `src/isa/x86/files.cmake`
validates `XSPE_COST_CPU` only when `XSPE_HOST` is `x86`; otherwise it loads its
default model (for its tests).

### Where else to mention it

* `README.md`: the Contents row for `src/isa/*/README.md` already covers a
  new `src/isa/<isa>/README.md`.
* `docs/design.md`, "Layout": one line for the new directory.
* `docs/refs.md`: every specification used, with an exact version.
* `docs/lisp.md`, "Packages": the new `ISA.<NAME>`.
* `.claude/skills/`: a skill if contributors will keep working on it.

## State, encodings and decoding

### `defisa` and the state

```lisp
(defisa rv64 :width 32 :endian :little :state rv64
  :doc "RISC-V RV64 (RV64I so far): the skeleton of a new ISA, docs/isa.md")

(defstruct (rv64 (:conc-name rv64-))
  (x (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (pc 0 :type (unsigned-byte 64))
  (npc 0 :type (unsigned-byte 64))
  (exc 0 :type (unsigned-byte 8)))
```

* `:width` is the instruction word's width in bits, which is what `definsn`
  encodings fill. `:state` names the struct that every semantics body sees
  as `cpu`.
* The state holds the architected state of the specification: registers,
  flags, `pc`, and `npc` (the next instruction, which a taken branch
  writes). It also holds `exc`, an exception left for the run loop.
  Slot types are fixed width. The struct is the ISA's contract with other
  areas: slots may be added, never renamed (`src/isa/ppc/state.lisp` says so
  in its header). The PPU's HLE reads arguments from `ppu-gpr`, and the
  recompiler addresses slots by `(slot-offset ppu gpr)`.
* **Registers** are declared once (`defregs`, [norm.md](norm.md) topic 1)
  and read and written with core's `(reg gpr n)` and `(set-reg gpr n v)`.
  `canon` (`src/isel/match.lisp`) turns a read of the file of role `:gpr`
  into the operand `(:reg n)`. A hard-wired zero register (RISC-V x0,
  AArch64 XZR in most encodings) is the file's `:zero`: `set-reg` drops a
  write to it, so `x[0]` stays 0 and a read is a plain read. isel then
  finds `(/= rd 0)` as a guard by itself (see below). The exceptions, the
  control flow and the memory are declared the same way (`defexceptions`,
  `defcontrol`, `defmem`), as `src/isa/rv64/state.lisp` does.
* MSB-0 manuals (PowerPC, SPU) convert in the ISA's own helpers
  (`msb-bit`, `msb-field` in `src/isa/ppc/util.lisp`). The core is LSB-0.

### Encodings: `definsn` and fixed-width ISAs

A fixed-width ISA writes each instruction as a `definsn`
(`src/core/isa.lisp`):

```lisp
(definsn ppu addi "001110 rt:5 ra:5 si:16"
  (:asm "addi" rt ra si)
  (:doc "Add Immediate")
  (set-reg gpr rt (wrap 64 (+ (reg0 gpr ra) (sext 16 si)))))
```

The encoding string runs MSB first. `0`/`1` are fixed bits, `.` or `-` are
bits that are not decoded, and `name:width` is a field. A field written
`name:width!bits` takes every value but `bits` (width binary digits): the
decoders leave a word with that value to the other encodings that match it,
as a decode clause that says "see" another for it does (A64's shifts by
immediate, `immh:4!0000`: immh 0000 is the modified immediates' MOVI, MVNI,
ORR and BIC). The widths must add up to `:width`. Each field is bound as `(unsigned-byte width)` in the body,
alongside `cpu` and `insn`. The function is `ISA/NAME` (`RV64/ADD`), and
`(isa-encode 'rv64 'add :rd 1 :rs1 2 :rs2 3)` and `(isa-fields-of 'rv64 'add
word)` encode and take apart words at compile time.

An ISA usually wraps `definsn` so that encodings stay readable as the
manual prints them. PowerPC's `defppu` builds the string from decimal
opcodes, `(defppu add ((31 6) "rt:5 ra:5 rb:5 oe:1" (266 9) "rc:1") ...)`.
RV64's `defrv` takes the string from the generated table, so no encoding is
typed by hand:

```lisp
;; gen/opcodes.lisp (tools/isagen/rv64.lisp, from riscv-opcodes)
(defrvenc add "0000000 rs2:5 rs1:5 000 rd:5 01100 11" :ext :rv-i)
;; rv64i.lisp
(defrv add (:asm "add" rd rs1 rs2) (:doc "Add")
  (set-reg gpr rd (wrap 64 (+ (reg gpr rs1) (reg gpr rs2)))))
```

Fields keep the specification's names (`rs1`, `imm12hi`, `bimm12lo`). Split
immediates are put together in helper macros that quote the manual
(`b-imm` in `src/isa/rv64/state.lisp`).

Several mnemonics often share one encoding with flag fields. PowerPC's `add`
covers `add.`, `addo` and `addo.` through `rc` and `oe`, and the assembler
derives the suffixes (`src/isa/ppc/asm.lisp`). Keep that: one `definsn` per
encoding.

### Variable-length ISAs: host-form registries

x86-64 does not fit `definsn`'s fixed word. Its unit is the *form*, an
SDM row with operands, defined with `defx86` (`src/isa/x86/defx86.lisp`):

```lisp
(defx86 add.r/m64.r64 "REX.W + 01 /r"
  ((dest :rm gpr 64 :rw :mem 64) (src :reg gpr 64 :r))
  (:asm "ADD r/m64, r64") (:page "ADD") (:opsize 64)
  (psetq dest (wrap 64 (+ dest src))
        cf (carry-out 64 dest src) ...)
  (setq pf (x86-even-parity 8 dest) zf (b2i (= dest 0)) sf (bit-at dest 63)))
```

The opcode column is read at compile time into one *encoding word*, which
both the emitter and the decoder use, and the body reads operands by name.
A variable-length ISA (or a 16/32-bit mix such as Thumb or RISC-V C)
needs its own registry like this. It must still give one encoding datum
for both directions, operands with a role, class, width and access, and a
body in the core vocabulary. isel reads x86 forms through
`x86f-operands`/`x86f-body`. A new registry needs the same accessors and
its own tile reader (below).

An ISA whose instruction is an opcode and a few operand bytes can still
use `definsn`. The 6502 (`src/isa/m6502`) does this: its instruction word
is the opcode and the bytes after it, little-endian, in a fixed
`:insn-bits` word. An encoding leaves the bytes that the instruction
lacks undecoded (`"---------------- 11101010"` for a one-byte NOP), and
`defcontrol`'s `:insn-bytes :variable` lets the step tell the length to
`step-begin`.

An ISA whose bytes are not one window (prefixes, ModRM and SIB, immediates
of several sizes) writes its encodings over a *normalised word* instead:
`(defisa x :width 8 :word 32 :encoder x-units ...)`. `:width` is the unit
in memory, `:word` the bits of the encoding strings, and each field of the
word is a fact of the instruction (a prefix, the opcode, a register, an
immediate), not a place in its bytes. `isa-encode` gives the word,
`isa-encode-units` the units in memory through the `:encoder`, a function
of the instruction and its word. `definsn`'s `(:operands ...)` and
`(:props ...)` keep what a tool reads beyond the fields (the operands'
roles, classes, widths and access; facts of the encoding), as
`insn-operands` and `insn-props`. `(:order before after)` says that the
instruction's access keeps an order of its own for the other threads (A64's
LDAR and STLR), the pairs of accesses as `order-accesses` takes them: the body
stays the access alone, and `insn-ordering` gives the rest
(`src/core/order.lisp`). `(:atomic :op ... :width ... ...)` declares an
instruction's guaranteed single-copy atomicity or atomic read-modify-write
semantics, alignment, memory order (fixed `:order` or encoding `:fields` and
`:rcsc`), optional model `:when` feature, relative `:cost`, and specification
`:ref`: `insn-atomic`, `choose-atomic-insn` and `atomic-strategy`
(`src/core/atomic.lisp`) derive host atomic selection from those facts rather
than hardcoding instruction names in emitters. `tests/core/isaword.lisp` is a small
example (four IA-32 forms against llvm-mc). This is the first step of
x86-64's move from `defx86` to `definsn`.

An ISA whose instructions are built by machinery of its own names it with
`(defisa ... :definer fn)`: its `definsn` expands as `(fn name encoding
options body)`, the options the leading keyword lists as written. x86-64
and IA-32 do so (`src/isa/x86/defx86.lisp`): sdmgen writes each generated
form as `(definsn x86 name "imm:64 vvvv:5 rm:5 reg:5 <60 bits>" (:operands
...) (:props :opcode ... :asm ... :page ...) body)`, the definer checks
the word against the one the opcode column gives, and expands to the form's
functions `X86/name` and `X86M/name`.

### Decoder and executor

```lisp
(define-executor rv64-execute rv64 :illegal rv64-illegal)   ; (rv64-execute cpu insn)
(define-decoder rv64-decode rv64)                           ; (rv64-decode insn) -> index or -1
```

Both are decision trees made at compile time from every `definsn` loaded
before them, so put them in a file after all the semantics
(`exec.lisp`). The decoder's index is the definition order (`insn-index`),
which recompilers dispatch on (`rec-native`, [rec.md](rec.md)).

A device's command is a register write: its word is the address above the
value, so that each field of the value is a field of the encoding. The
executor of such an ISA takes the two apart and never puts the word
together: `(define-executor vc-write vc :parts ((addr 8) (value 64)))`
defines `(vc-write cpu addr value)`, each semantics in line on the parts. A
body reads the value whole as `(ldb (byte 64 0) insn)`, which isel reads as
the encoding's fields.

### Emitter (host role)

A host writes instruction words at run time, from the same encodings:

* x86: `(x86-emit buf pos form reg rm vvvv imm)` and `x86-emit-mem`
  (`src/isa/x86/enc.lisp`), with `form` a constant `(x86-form-index
  'add.r/m64.r64)`.
* RV64: `define-rv64-encoders` (`src/isa/rv64/enc.lisp`) makes
  `(rv64-enc/add rs2 rs1 rd)`, one function per instruction, taking the
  fields MSB first. Each is a constant OR'ed with shifted fields.
  `(rv64-emit32 code pos word)` stores the word little-endian.

An emitter refuses a value the form's encoding cannot hold: it never masks
one into its field. x86's and IA-32's (`x86-unfit-p`, `src/isa/x86/encfit.lisp`)
check each register against what its role's field holds in that encoding
(VEX's 4 bits stop at xmm15, EVEX's 5 at xmm31, a GPR at r15, or r7 in 32-bit
mode, an opmask, MMX or x87 register at 7, a segment register at 5), a
register given for a role the form has not, each immediate against its bytes
(signed or not), SIB's base, index and scale, a displacement against its 32
bits, and a memory r/m against a form
whose r/m is a register (or none), and the other way round. The refusal says
the value, the field and the form (`x86-emit: xmm17 cannot be encoded in VEX
(4 bits: xmm0 to xmm15) as ModRM.reg: VPCMPEQD.XMM.XMM.XMM/M128`), then stops
the run (`x86_encrefuse`, `x86_encrefuse_lower`, `i386_encrefuse`).

Emitters and decoders are static-subset functions, because a recompiler
lowered to C calls them. Test them against an independent assembler.
`tests/isa/rv64/enc.lisp` compares with `llvm-mc --triple=riscv64
-show-encoding` (LLVM 23.1.2, [LLVMMC]), and `tests/isa/x86/enc.lisp` decodes
every emitted form.

## Semantics

### The vocabulary

Bodies use only the core vocabulary ([lisp.md](lisp.md), `src/core`) and CL
arithmetic. isel can match a guest body against a host body only if both
spell one meaning the same way:

| Meaning | Spelling | Not |
|---|---|---|
| an n-bit register result | `(wrap n x)` | `(logand x #xFFFF...)`, `(ldb (byte n 0) x)` |
| sign extension of a field | `(sext n x)` | `(if (logbitp ...) (- x ...) x)` |
| a single bit / a bit field (LSB-0) | `(bit-at x i)`, `(bit-field x pos w)` | `(ldb ...)` |
| a flag from a test | `(b2i test)` | `(if test 1 0)` |
| carry, signed overflow | `(carry-out n a b [cin])`, `(add-overflow n a b [cin])` | ad hoc formulas |
| rotate, byte swap, counts | `rotl`, `rotr`, `bswap`, `clz`, `ctz`, `popcnt` | shifts and ORs |
| guest memory, in the ISA's byte order | `(mem n a)`, `(set-mem n a v)` (`defmem`, norm.md topic 8) | `(bswap n (mem-read n a))` |
| vector lanes | `vmap`, `lane`, `vsplat` (lane 0 most significant) | |

Rules that make matching work:

* **Wrap every register result** at its register's width: `(set-reg gpr rd
  (wrap 64 (+ (reg gpr rs1) (reg gpr rs2))))`. Integers are exact inside, so `(+ a
  b)` is the true sum, and the wrap is where the hardware truncates. A
  32-bit result zero- or sign-extended into a 64-bit register is `(wrap 32
  ...)` or `(wrap 64 (sext 32 ...))`. Keep the wrap even where it looks
  redundant, because the normal form (`simp`) uses a same-width wrap to mark
  "a register value".
* **Write shift amounts as the hardware masks them**: RV64's `sll` is
  `(wrap 64 (ash (reg gpr rs1) (wrap 6 (reg gpr rs2))))` ("only the low 6 bits of rs2
  are considered"). Don't rely on CL's unbounded `ash`.
* **Flags as separate writes.** x86 writes `cf`, `zf` ... with `psetq`
  beside the result; PowerPC writes `CR0` and `XER` only under `rc`/`oe`.
  A tile is a form with one result, and symbolic execution drops the
  flags the guest does not read. Write flags only under the conditions the
  manual gives, and in their own places (state slots or named variables),
  never folded into the result.
* **Undefined results**: if the specification leaves a value undefined,
  either pick the value a reference implementation gives and say so in the
  file's header (PowerPC's `alu.lisp`: division by zero gives 0), or use the
  core's undefined forms (`(undefined w)`, `(undefined-behavior)`,
  docs/norm.md topic 6: a host's never matches a defined guest value). A defined guest result never matches an undefined host result.
* **Effects**: memory writes go through `set-mem`. A call to any function
  outside `CL` and `CORE` is an effect too (`effectful-p` in
  `src/isel/symexec.lisp`), so isel never drops it.
* **Control flow** writes `npc` (core's `branch-to`, `defcontrol`; a
  relative target is `pc-rel`). An instruction that writes `npc` ends a
  recompiler block.
* **Helpers** that compute values are macros (they expand into the
  vocabulary, which `canon` sees through). A helper *function* is opaque to
  isel: PowerPC's rotates call functions, and the PPU's `rlwinm` is not
  covered yet for that reason ([isel.md](isel.md), "Next").

### What symbolic execution understands

`symexec` (`src/isel/symexec.lisp`) turns a body into "what it writes, as
expressions over what it reads". It handles `let`, `let*`, `setq`, `psetq`,
`setf` of a register (`set-reg`, which `canon` makes `(setf (:reg n) v)`) and of other places, `if` (folded when the test is
constant under the field assumptions, otherwise both branches run), CL
macros (`when`, `unless`, `cond`, `case`, `and`, `or`), `(the type x)`
(as `x`), a `block` that no `return-from` leaves (as its body), and
calls. It does **not** handle loops, `return-from`, `flet`/`labels` or
`tagbody`. A body that uses them has no symbolic result: it still runs in
the interpreter but is never covered or used as a tile. Write
straight-line semantics where the manual allows it.

The field assumptions come from the instruction itself
(`src/isel/guest.lisp`): a register field (one the body uses as a GPR
number) gets a nonzero value, the same for its name across the ISA (RV64's
`rd = 1, rs1 = 2, rs2 = 3`), and a flag field (1 bit, not an assembler
operand: PowerPC's `rc oe lk aa`) gets 0. A *guard* is an assumption that
changes what the instruction writes when it is broken. isel finds the
guards by trying each alternative (`guest-guards`): `(= rc 0)`, `(/= ra 0)`,
`(/= rd 0)`. The recompiler emits a plan only when
its guards hold.

### Checking semantics

* **Sample values from the manual** (`tests/isa/rv64/sem.lisp`,
  `tests/isa/x86/sem.lisp`, `tests/isa/ppc/int.lisp`): each instruction
  runs once through the executor, and the result is compared with what the
  specification says, including corner cases (overflow, x0, shift amounts
  past the width, the sign of immediates, memory byte order).
* **Programs** assembled from the same encodings and run by the
  interpreter, both evaluated and lowered to C (`tests/isa/rv64/prog.lisp`,
  `tests/lower/ppu.lisp`).
* **Differential tests against a reference**: run the same random
  instructions in the description and in an independent implementation, and
  compare whole states. Sources the kit already uses: real hardware results
  (the PPU's `ps3autotests`, the GT 1030 for SPIR-V in `isel_rsxspv_gpu`).
  For RISC-V and AArch64, the natural references are `qemu-riscv64` /
  `qemu-aarch64` in user mode (FreeBSD and Linux packages) and the Sail
  models (below). Generate a program with the assembler, run it in both, and
  compare register dumps. Cite the reference's exact version in
  [refs.md](refs.md).
* **Every file behaves the same in ECL** (`-DXSPE_ECL_ORACLE=ON`,
  [tests.md](tests.md)). The oracle is optional, but run it after anything
  that relies on CL semantics in a new way.

## Generating from a specification

Where a machine-readable specification exists, the Lisp is generated from it,
committed, and checked against a fresh run. The pattern, as for x86 (the
SDM), SPIR-V (the grammar JSON), Vulkan (vk.xml) and RV64 (riscv-opcodes):

1. **Pin the input** in `cpmfile.json` with an exact version and a SHA-512:

   ```json
   "riscv-opcodes": {
       "hash": "1db6a761...",
       "package": "riscv-opcodes",
       "repo": "riscv/riscv-opcodes",
       "version": "0d854ad60bdd23ddbd13986563005a7187313e78"
   }
   ```

   `cmake/deps.cmake` fetches it only when `-DXSPE_REGEN=ON`
   (`AddJsonPackage(NAME riscv-opcodes DOWNLOAD_ONLY FORCE_BUNDLED_PACKAGE
   ON)`; `CPM_SOURCE_CACHE` may point at an existing cache). A normal build
   needs no network.
2. **Write the generator** in Lisp, one file in `tools/isagen/` (`rv64.lisp`,
   `spirv.lisp`, `vk.lisp`), run by `ctil --eval` with its settings. Give it
   a line `xspe_isagen(...)` in `tools/isagen/sources.cmake`: that makes the
   target that rewrites the committed file and the test `<name>_regen`
   (`tools/isagen/README.md`). The output depends only on the input (a rerun gives
   identical bytes) and its header names the generator, the input and its
   version.
3. **Generate data, not behaviour you could get wrong silently**: encodings,
   operand lists, enumerants, registries. Semantics are generated only where
   the specification states them formally. The SDM's Operation sections
   are pseudo-code, which sdmgen transliterates and the tests run.
   Otherwise they are written by hand from the prose, quoting it (RV64's
   `rv64i.lisp`).
4. **Commit `src/isa/<isa>/gen/`** and add a regeneration test under
   `if(XSPE_REGEN AND TARGET <x>gen)` (`tools/isagen/sources.cmake`,
   `rv64_regen`) that regenerates into the build tree and requires
   identical files.
5. **Cite** the input in [refs.md](refs.md), with the same version.

Regenerate:

```sh
CPM_SOURCE_CACHE=$HOME/.cache/cpm cmake -S . -B build -DXSPE_REGEN=ON
cmake --build build --target rv64-regen && git diff src/isa/rv64/gen
```

### Candidate sources for the next ISAs

[processors.md](processors.md) lists every processor of the machines with the public source that
describes it, its licence and whether a generator can read it. For RISC-V and AArch64:

**RISC-V** (checked for this document):

| Source | What it gives | Licence | How it plugs in |
|---|---|---|---|
| [riscv-opcodes](https://github.com/riscv/riscv-opcodes) [RVOPC] | every instruction's fixed bits and operand fields per extension (`extensions/rv_*`), field positions (`arg_lut.csv`), CSR numbers (`csrs.csv`) | BSD-3-Clause | **used**: `tools/isagen/rv64.lisp` reads `arg_lut.csv` + the extension files, writes `(defrvenc name "encoding" :ext ...)`; `defrv` attaches semantics. Add an extension by adding it to the `exts` setting of `rv64` (`tools/isagen/sources.cmake`) and regenerating. Compressed (16-bit) instructions need a second ISA width or a host-form registry. |
| [sail-riscv](https://github.com/riscv/sail-riscv) | the formal model: every instruction's semantics in Sail, executable (it builds an emulator) | BSD-2-Clause (its `LICENCE`; third-party dependencies carry their own) | a generator could transliterate Sail's `execute` clauses into core-vocabulary bodies (Sail's bitvector operations map to `wrap`/`sext`/`bit-field`), as sdmgen does with the SDM's Operation. Its emulator is also a differential reference. |
| [riscv-unified-db](https://github.com/riscv-software-src/riscv-unified-db) | YAML per instruction: encoding, assembly syntax, an IDL `operation()` body, the extension and its version | per file under `REUSE.toml`: BSD-3-Clause-Clear, CC-BY-4.0, CC0-1.0 and MIT texts ship with it; check the files you read | the most complete single source: encodings and semantics in one machine-readable file; a generator reads the YAML (a small YAML subset) and its IDL into `defrv` forms. |
| The ISA manual [RVUNPRIV] | the normative prose | CC-BY-4.0 (riscv/riscv-isa-manual) | the citation for hand-written semantics. |

**AArch64** (what Arm's release contains is from memory and *unverified*;
check the licence text of the release you pin and add it to refs.md before
using it):

| Source | What it gives | How it plugs in |
|---|---|---|
| Arm's *Machine Readable Architecture* specification (the A-profile XML release, "ISA_A64", and the newer JSON/ASL release) | every encoding (the decode tree with fixed bits and fields), the assembler syntax, and the instruction semantics as ASL pseudo-code | `tools/a64gen` reads the encodings XML into `definsn` strings (AArch64 is fixed 32-bit, so `definsn` fits as for RV64) and transliterates ASL `Operation` sections the way sdmgen transliterates the SDM. The release carries Arm's own licence, so pin and read it. |
| [sail-arm](https://github.com/rems-project/sail-arm) | the ASL translated to Sail, executable; its README says the models are BSD-3-Clause-Clear (the `LICENSE` in each model's directory) | as sail-riscv: semantics source and differential reference. |
| `llvm-mc --triple=aarch64` | an independent encoder | the encoding test's expectations, as for RV64. |

## As a guest

A guest ISA needs, beyond the shared description:

1. **The executor and decoder** (`define-executor`, `define-decoder`).
2. **A step function and a run loop** with the kit's contract
   (`src/isa/ppc/exec.lisp`, `src/isa/rv64/exec.lisp`):

   ```lisp
   (defun rv64-step (cpu)
     (with-isa (rv64)
       (let ((insn (rv64-fetch (insn-pc))))
         (step-begin)                       ; npc <- pc + 4 (defcontrol rv64)
         (rv64-execute cpu insn)
         (when (= (rv64-exc cpu) 0)
           (step-end)))))                   ; pc <- npc
   ;; (rv64-run cpu stop max): step until pc = STOP, an exception, or MAX steps -> steps run
   ```

   A recompiler's `rec-run` is a drop-in for this run loop
   ([rec.md](rec.md)). An exception is left in the state with `pc` at the
   instruction, and the caller decides what happens (a machine's firmware or
   HLE, or a test).
3. **Memory.** The core's guest memory is a flat 4 GiB big-endian space
   (`mem-read`, `mem-write`, `src/core/mem.lisp`), which the unix resolute
   maps so that accesses are plain host loads at `membase + (wrap 32 a)`. An
   ISA's `defmem` gives its byte order: a little-endian guest's `mem` is the
   byte swap of the core's access, and isel's `simp` removes double swaps. A guest with a larger address space, or with an MMU, needs a
   machine-level mapping. That is not done yet; RV64 takes addresses modulo
   2^32 for now.
4. **An assembler** at compile time, built from the `:asm` specs
   (`ppu-assemble`, `rv64-assemble`), for test programs.
5. **A machine that uses it**: `src/sys/<machine>/machine.cmake` lists it in
   `XSPE_GUESTS` and sets its model defaults:

   ```cmake
   set(XSPE_GUESTS ppc spu rsx)
   set(XSPE_PPC_MODEL cell CACHE STRING "PowerPC CPU model: src/isa/ppc/model/<model>.lisp")
   set(XSPE_MACHINE_AREAS sys/ps3/lv2 sys/ps3/loader)
   set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
   ```

   The machine's system (firmware, loader, the binary's entry `main.lisp`)
   lives beside it. A guest needs no machine to be described and tested,
   because its tests load `XSPE_<ISA>` directly.
6. **Pairs to existing hosts**, for speed only. Without a pair the guest
   runs in the interpreter, which is always correct. A pair is
   `src/isel/<guest><host>.lisp` (the guest side: what each instruction
   writes, its assumptions and guards, the memory model on that host, and
   verification) and, for a CPU host with a recompiler,
   `src/rec/<guest><host>m.lisp` and `<guest><host>.lisp` (the register map
   and the glue). See the next section for what the pair binds.

## As a host

A CPU host needs four things before a build can select it with
`-DXSPE_HOST=<isa>`. `src/files.cmake` checks for them and lists the ones
missing in a configure warning (`XSPE_HOST_MISSING`); the emulator binary is
then not built, while the descriptions and all their tests still are:

```
$ cmake -S . -B build-rv64 -G Ninja -DXSPE_HOST=rv64
CMake Warning at src/files.cmake:105 (message):
  XSPE_HOST=rv64 is not a complete CPU host yet; it lacks

    - an isel pair for a guest of ps3 (src/isel/<guest>rv64.lisp, guests: ppc spu rsx, docs/isel.md)
    - a recompiler (its host layer, and src/rec/<guest>rv64m.lisp and <guest>rv64.lisp, docs/rec.md)

  The emulator binary is not built; the descriptions and their tests are.
  See docs/isa.md.
...
-- XSPE_HOST=rv64 is incomplete: the emulator binary is not built
```

A machine whose guests run only in their interpreters (a new machine
before its pairs and recompiler exist) names no guest with glue onto the
host in `XSPE_MACHINE_REC` (its `machine.cmake`), and the `interp` switch,
`XSPE_MACHINE_INTERP`, is then on by default (docs/design.md, "Build
switches"); its binary then needs no isel pair and no recompiler onto
the CPU host, only prices for its forms. A machine that has a recompiler and
leaves it out of one mode unsets `XSPE_MACHINE_REC` there and says why in
`XSPE_MACHINE_NO_REC_WHY`, which the configuration prints.

Such a build registers 178 tests instead of 201: no rec tests, no binary.
The ISA tests, including x86's and the PPU → x86 isel tests, still pass
against the default golden files. Tests that load `${XSPE_LISP}`
(`all_areas`) differ, because the program differs; a complete new host
accepts its own golden files with `-DXSPE_GOLDEN_DIR`.

### 1. Tiles: the host layer `src/isel/<host>.lisp`

A **tile** is a plist that the generic matcher covers guest expressions with
(`cover`, `src/isel/tile.lisp`):

```lisp
(:op     add                         ; the host instruction (form name)
 :rkind  :i64                        ; the result's kind; :effect for a store
 :params (rs2 rs1)                   ; the operands, pattern variables of :body
 :okinds (:i64 :i64)                 ; each operand's kind
 :body   (wrap 64 (+ rs1 rs2)))      ; the value, in normal form
```

* Make tiles from the host's own semantics, never by hand. Run each body
  through `symexec` under the host's field assumptions, keep the forms that
  write **one** register result and nothing else (flags the guest does not
  read fall away) or memory and nothing else, and substitute the operand
  variables. A host written with DEFINSN needs no code of its own for this:
  `insn-tiles` (`src/isel/host.lisp`) makes MIPS's and RV64's tiles. Where
  its instructions write condition codes beside their result, its `defregs`
  names them (`:codes`, [norm.md](norm.md)), as the 680x0's does: their
  writes fall away and the tile clobbers their register.
  `x86-tile-variant` (`src/isel/x86.lisp`) adds operand widths, the
  zero extension of 32-bit writes, and memory operands. A host with
  fixed registers and no register fields, such as the 6502
  (`src/isel/m65.lisp`), reads the same symbolic writes. It makes each
  register its own kind (`:a`, `:x`, `:y`), treats the flags it writes
  as clobbers, and drops the step's cycle bookkeeping.
* **Kinds** are the host's to define, and they say what may bind:
  `:i64` (a 64-bit register), `(:imm w :sext)` (an x86 immediate),
  `(:field w)` (an RV64 encoding field), `:effect`. The host provides
  `*leaf-p*` (which guest leaves an operand kind takes directly),
  `*bind-target*` (what a register operand bound to a subtree must cover,
  e.g. `(wrap 64 ...)`), `*alternatives*` (other spellings of a value),
  `*leaf-cost*` (a constant in a register costs its load) and `*tile-cost*`
  (from the cost model). Each of these is a special variable in `tile.lisp`
  with a documented default.
* **Normal form**: guest and host values must be simplified the same way
  before unification. Use `simp` with `*uwidth-leaf*` saying how wide
  registers and fields are (`width-normal` in `host.lisp`, for a DEFINSN host).
* Put the host-side code in `src/isel/<host>.lisp` (its pair name).
  `src/isel/files.cmake` loads it for a build with that host (before the
  pairs) and sets `XSPE_ISEL_<HOST>` in every build for tests. Today x86's
  host side still lives inside `ppcx86.lisp`; moving it to
  `src/isel/x86.lisp` is the first step before a second guest pairs with
  x86.

### 2. A cost model: `src/isa/<host>/cost/<model>.lisp`

```lisp
(defcostmodel znver4 :isa :x86 :role :cpu :unit :cycle
  :doc "AMD Zen 4: ..."
  :props (:features ("sse2" ... "avx2" ...) ...)
  :rows ((:alu (:x 1 0.25 1 "ALU0 ALU1 ALU2 ALU3" :d)) ...))
```

* `:role :cpu` makes the model the build's `*cost-cpu*` (a GPU host's
  model takes `:role :gpu`, giving `*cost-gpu*`). Nothing in `src/core`
  names a host.
* A row is `(class (width latency reciprocal-throughput uops "ports"
  source) ...)` in the model's `:unit` (cycles for a CPU). `cost-units`
  turns an entry into the integer the matcher sums: `round(1000 * rtp) +
  round(latency)` ([cost.md](cost.md)).
* The host maps its own forms to classes (`x86-form-cost` in
  `src/isa/x86/cost.lisp`, `spv-op-cost` in `src/isa/spirv/cost.lisp`) and
  binds `*tile-cost*` to it. A form whose class the model lacks (an
  extension the core does not have, per `:features`) has no price and is
  never selected. That is how a model restricts selection to the
  building CPU.
* `files.cmake` globs `cost/*.lisp`, validates `XSPE_COST_CPU` against
  them **only when the ISA is `XSPE_HOST`** (`src/isa/x86/files.cmake`), and
  loads one.
* **Where the numbers come from**: generate the models; don't hand-type
  them. x86's come from ucas (`tools/costgen`, regenerated with
  `-DXSPE_UCAS_DIR`, test `cost_regen`). For a new CPU, measure latency and
  reciprocal throughput per class with a microbenchmark harness on the
  hardware (dependent chains for latency, independent streams for
  throughput), or take published tables (uops.info for x86; the vendors'
  software optimisation guides for Arm Neoverse/Cortex cores; for RISC-V the
  core vendors' documents or LLVM's scheduling models, cited with their
  version). Mark the source of every row (the `source` letter) and estimates
  as such.
* **No model of its own** (no core of the ISA measured yet): price the
  forms with core's generic CPU model (`generic-cpu`,
  `src/core/cost/generic.lisp`, the median of ucas's x86-64 cores per kind
  of operation) in a `src/isa/<host>/cost.lisp`. A DEFINSN host needs only
  `cost-sem-entry` on each instruction's body (`src/isa/rv64/cost.lisp`);
  a host with its own classes maps them to the model's kinds
  (`x86-class-kind`). Either counts as prices for `XSPE_HOST_MISSING`
  ([cost.md](cost.md), "The generic models").
* Until isel uses the prices, `*tile-cost*`'s default prices every tile at
  1. `isel_rv64` prints that, and the coverings are still correct, only not
  chosen for speed.

### 3. The recompiler

The recompiler (`src/rec`, [rec.md](rec.md)) is today written for x86-64. Its
files divide like this:

| File | Neutral to | x86-specific |
|---|---|---|
| `package.lisp` | | uses `ISA.X86` |
| `hosts.lisp` (the code cache interface) | guest and host | |
| `block.lisp` (blocks, the block table, two passes) | guest and host | |
| `regmap.lisp` (`define-regmap`, roles) | guest | x86 register names, SysV callee-saved list, `check-regmap`'s rules |
| `emit.lisp` (registers, trampolines, fallbacks) | guest | every byte (`x86-emit`), SysV calls, the stack layout |
| `gen.lisp` (plan → emitter) | guest | operand roles from `x86f-operands`, `x86-tiles` |
| `<guest>x86m.lisp`, `<guest>x86.lisp` | | the pair |

A new host therefore provides its own versions of `regmap.lisp`, `emit.lisp`
and `gen.lisp`. The plan is to name them `src/rec/<host>regs.lisp`,
`<host>emit.lisp` and `<host>gen.lisp`, and have `src/rec/files.cmake` pick
them by `XSPE_HOST`. That split is left until the native-coverage work on
`src/rec` has landed, so as not to move files under it. The interface they
implement for `block.lisp` and the pair glue:

| Function | Contract |
|---|---|
| `(rec-emit-prologue)` → entry offset | start a block in `*rec-code*`: the exit sequence first (early exits jump back to it), then the entry: save the callee-saved registers the block uses, move the state pointer and the guest memory base into their roles, load the hot guest registers |
| `(rec-emit-end pc n)` | store written aliases, `pc = npc = PC`, return N in the C ABI's return register |
| `(rec-emit-fallback pc i insn)` | make the state exact, call the guest's step entry `(rec-step-address insn)` with (state, word) through the C ABI, leave the block with `i + 1` if it returns true, else reload the aliases |
| `(rec-begin-insn)`, `(rec-temp)`, `(rec-gpr-in g)`, `(rec-const-in v)`, `(rec-dest want rwin o1 o2)`, `(rec-gpr-out g r)` | register placement used by the generated emitters (rec.md, "From plan to emitter"); `rec-dest` handles two-address forms, which a three-address host such as RV64 or AArch64 doesn't need |
| `(rec-count g)`, `(rec-need-temps n)`, `(rec-choose-hot)` | the first pass: guest register uses, hot aliases |
| `(define-<guest>-emitters)` via `gen-emitter` | `(rec-native/NAME insn emit)` from each plan: post-order over the plan, each node an encoder call |

The register map is derived for each pair (`define-auto-regmap`, `src/rec/regmap.lisp`). Written out, a map is a table:

```lisp
(define-regmap
    ((:membase r9) (:context r10) (:gpr-alias r11 r12 r13 r14 r15)
     (:vec-scratch xmm0) (:vec-alias xmm1 ... xmm15)
     (:scratch rax rcx rdx rsi rdi r8 rbx rbp)))
```

On a new host the same roles apply: membase and context in callee-saved
registers (or reloaded after each call), hot aliases, and scratch registers
that include the ABI's argument and return registers. For RV64 (LP64 ABI)
those are `a0`–`a7` for arguments, `a0` for the result, and `s0`–`s11`
callee-saved. For AArch64 (AAPCS64) they are `x0`–`x7`, the result in `x0`,
`x19`–`x28` callee-saved, `x18` platform-reserved, and `sp`/`x29`/`x30`.

**Trampolines and ABI.** A block is the C function `uint32_t block(void
*state, uint8_t *mem)`, called by the unix resolute's `host_code_run`, so the
block follows the host's C calling convention on entry and exit, and on the
calls it makes to the interpreter's step entries. Keep the stack aligned as
the ABI requires (16 bytes on all three).

**The code cache** (`src/rec/hosts.lisp`, the unix resolute's
`host_code_commit`) is host-neutral: a 256 MiB region kept W^X (written while
read-write, executed while read-execute). After each copy it calls
`__builtin___clear_cache`, which is required on AArch64 and RISC-V, whose
instruction fetch does not see data stores, and does nothing on x86-64.
A block's entry is an offset in that region.

**What a Lisp cannot run.** ECL and `ctil --eval` run no machine code, so
`host-code-run`'s reference (`rec-reference-run` in the pair glue)
interprets the guest instructions a block was made from. The lowered C runs
the real code, and the golden output compares the two (`rec_diff`). A new
host's recompiler is tested the same way, which needs a machine of that
host (or `qemu-<arch>` user mode) to run the lowered test.

### 4. The pair: `src/isel/<guest><host>.lisp`

The pair binds the generic matcher to one guest and one host:

```lisp
(let ((*tile-source* (lambda () (insn-tiles 'rv64))) (*leaf-p* #'insn-leaf-p) ...)
  (cover expr (if dest :i64 :effect) leaves (make-hash-table :test 'equal)))
```

Its guest side gives the expression to cover: `ppu-result` and
`rv64-guest-result` run the guest body symbolically and keep instructions
that write one register, or memory and nothing else. When the guest and host
memory layouts differ it also rewrites guest memory accesses into the
host's terms (`guest-memory-model` in `ppcx86.lisp`: a big-endian guest
read is `(bswap n (le-mem n (wrap 32 a)))`). It computes guards
(`guest-guards`), and it prints and verifies the coverings.

**Verify every covering** on random inputs: `verify-plans` (`src/isel/verify.lisp`;
`verify-ppu`, `verify-mips`, `verify-rv64` call it). Run the guest
instruction's function on a state with random registers and fields (some
equal, so that aliasing is exercised), set through the ISA's declarations,
evaluate the plan through the host tiles' bodies on the same values, and
compare every sampled register (what the plan writes, and that nothing else
moved), the bytes stored, and that a trap happens exactly when the guest
raises. Loads read random bytes. A pair's test prints every plan with `verified n/n`
(`tests/isel/ppu.lisp`, `tests/isel/rv64.lisp`) against a golden file, so a
wrong rule or a wrong semantics cannot hide.

## GPU hosts

GPUs are bidirectional like CPUs. A GPU API or command processor is
described as effects on the abstract graphics state (`src/core/gfx/gfx.lisp`),
and its shader ISA as programs in the abstract pipeline
(`src/core/shade.lisp`), never as inherently a guest or a host. Today the
build has the pair RSX → Vulkan (`rsxspv`); the same descriptions allow
Vulkan → RSX (Vulkan command streams covered by RSX methods, SPIR-V covered
by RSX vertex/fragment microcode) as another pair, with the usual work of
finding the cheapest exact covering and reporting what has no equivalent.

A GPU host is described the same way, at a different granularity. Vulkan and
SPIR-V are the example:

* **The shading language as an ISA** (`src/isa/spirv`): the instruction
  grammar is generated from the machine-readable grammar (`tools/isagen/spirv.lisp`),
  and semantics are per component (`defspv`, `src/isa/spirv/sem.lisp`):

  ```lisp
  (defspv OpIAdd (a b) (:int (w) (wrap w (+ a b))))
  ```

  instantiated per type as `vmap` bodies, so that isel matches guest lane
  maps against them (`src/isel/spugrv.lisp`, `src/isel/grvspv.lisp`). A module writer
  (`src/isa/spirv/emit.lisp`) is the emitter. GPU cost models take `:role
  :gpu` (`src/isa/spirv/cost/nvidia/pascal/gp108.lisp`).
* **The API as an ISA** (`src/isa/vk`): commands are instructions and their
  arguments are operands; semantics are effects on the **abstract graphics
  state** (`src/core/gfx/gfx.lisp`, `defgfxstate`), which the guest GPU's
  methods (`src/isa/rsx`) also write. Registries (`vk.xml`) are generated
  (`tools/isagen/vk.lisp`).
* **Shared vocabulary**: `src/core/gfx/gfx.lisp` (the state), `src/core/shade.lisp`
  (the programmable pipeline: values, interfaces, sampling), and
  `src/core/texfmt.lisp` (texel formats, layouts, derived conversions),
  described in [shade.md](shade.md) and [texfmt.md](texfmt.md).

A Metal or D3D12-like target follows the same plan:
`src/isa/<api>` for the API's commands as effects on the gfx state,
`src/isa/<il>` for its shading IL (MSL/AIR or DXIL) with semantics in the
same lane vocabulary, a cost model with `:role :gpu`, its pairs
(`rsx<il>.lisp`), and a resolute for the platform calls
(`tools/ctil/resolute/<api>`). `XSPE_GPU` accepts `vk`, `voodoo` and
`sgx` (`src/files.cmake`, the GPU ISAs listed per value); a new target adds
its value there first.

The Vita's SGX (`sgx`) is the second GPU host whose API and shader ISA are
both described: SceGxm's calls as instructions (`src/isa/gxm/cmd.lisp`,
DEFGXM) that a planner inverts (`plan.lisp`, DEFINE-GXM-CALLS bakes the calls
a presenter wants), and the USSE as a host (`src/isel/usse.lisp`: tiles from
its semantics, words from its decode inverted). Each command is a host
function (`src/isa/gxm/host.lisp`); without a Vita the reference SGX answers
it (`ref.lisp`: the USSE interpreter and a rasterizer on a device memory of
its own, `src/isa/usse/dev.lisp`).

Qualcomm's Adreno (`src/isa/adreno`) is described below its API: the command processor's register
writes are the instructions (`defa6xx`: a value's effects on the abstract graphics state), the shader
ISA ir3 is generated from Mesa's description, its ALU semantics written from Mesa's ir3 compiler and
judged by NIR's constant folding (`alu.lisp`), and a resolute is to hand the streams to the kernel's
devices (msm DRM, KGSL) with no Vulkan in between (its README.md).

Intel's GPUs (`src/isa/i915`) are scaffolding for the same goal on FreeBSD and Linux, with no Mesa in
between: the command streamer's commands, the MMIO registers, the enums and structs (from Mesa's genxml,
one form for the generations where it is the same) and the EU's encodings and opcodes (from Mesa's EU
compiler, elk's for gens 4 to 8) are generated by `tools/isagen/i915.lisp` for every generation Mesa describes,
gen 4 to Xe3P; `kmd.lisp` has the i915 and xe drivers' interfaces over core's `defkmd-struct`
(src/core/kmd.lisp, shared with Adreno), and `drm.lisp` the freebsd-drm host that drives either. No EU
semantics yet (its README.md).

## Model variants

What a specification leaves to the implementation, or what differs between
members of a family, is a **model** chosen at build time and expanded at
transpile time, never tested at run time: core's `defmodel` and its forms
([norm.md](norm.md), topic 9). PowerPC's build is the template:

```cmake
# src/isa/ppc/files.cmake
file(GLOB xspe_ppc_models RELATIVE ${CMAKE_CURRENT_LIST_DIR}/model ${CMAKE_CURRENT_LIST_DIR}/model/*.lisp)
set(XSPE_PPC_MODEL cell CACHE STRING "PowerPC CPU model: src/isa/ppc/model/<model>.lisp")
... validate ...
list(APPEND XSPE_LISP ... ${CMAKE_CURRENT_LIST_DIR}/model/${XSPE_PPC_MODEL}.lisp ...)
```

```lisp
;; model/cell.lisp
(defmodel cell :family ppc :isa ppu :endian :big
  :features (:estimate-tables :fctiw-sext :vmx-left-right)
  :cache-line 128 :reservation 128 :timebase-hz 79800000)
;; in semantics (the ISA, so its model, in scope)
(feature-case (:estimate-tables (fres-estimate cpu b)) (t (fp-div-op ...)))
(model-case ((:gekko :broadway) ...) (t ...))
(model-value :cache-line)
(defvls lvlx 519 "Load Vector Left Indexed" (:feature :vmx-left-right) ...)
```

For RISC-V the model is the set of extensions and the implementation's
parameters: `XSPE_RV64_MODEL` (e.g. `rv64gc`, `rva23`) with `model/<name>.lisp`
listing `:features (:m :a :f :d :c :zba :zbb :v ...)` and parameters such as
`:vlen 256`. The `defrv` forms of an extension go under `(rv64-model-feature-case
(:zbb ...))`, or in a file that `files.cmake` loads only when the model has the
extension. As a host, the model is what the build's CPU implements
(`-march=native`'s counterpart), and a cost model's `:features` must agree
with it. For AArch64 the same holds with `:features` from the
architecture's feature names (FEAT_LSE, FEAT_SVE ...) and the
Armv8.x/v9.x level. A machine sets the default (`set(XSPE_PPC_MODEL cell
CACHE ...)` in `src/sys/ps3/machine.cmake`).

The 6502 family (`src/isa/m6502`) shows the other way: several models
loaded together, each one its own ISA on one state, as MIPS does. Its
features (`:nmos`, `:cmos`, `:bitops`, `:port` ...) select both the
opcodes (`DEFOP` entries, with `(not F)` for the models without F) and the
behaviour inside a body (`feature-case`).

## Tests

Tests live in `tests/isa/<isa>/tests.cmake`, which `tests/CMakeLists.txt`
includes for every ISA. Use the helpers ([tests.md](tests.md)):

| Helper | What it does | Example |
|---|---|---|
| `xspe_eval_test(name files...)` | `ctil --eval` over the files, stdout+stderr+status against `tests/golden/<name>.out` | `xspe_eval_test(rv64_enc ${XSPE_CORE} ${XSPE_RV64} ${rv64_t}/enc.lisp)` |
| `xspe_lower_test(name files...)` | `ctil --emit`, the C compiled with `-Wall -Wextra -Werror` against the unix resolute and run, output against `tests/golden/lower_<name>.out`; the last file defines `(define-entry main "main" () ...)` and ends with `#-ctil (main)` | `xspe_lower_test(rv64 ${XSPE_CORE} ${XSPE_RV64} ${rv64_t}/prog.lisp)` |
| `xspe_lower_run(test golden files...)` | the same with another test name | `rec_diff` |
| a `regen.cmake` under `if(XSPE_REGEN AND TARGET <x>gen)` | the committed `gen/` against a fresh run | `rv64_regen` |

Always load `${XSPE_CORE}` first, then only what the test needs. A test file
checks itself where it can (an `error` shows as `[exit 1]` in the golden
file) and prints what it computed. Accept new golden files and review them:

```sh
cmake -B build -DXSPE_ACCEPT=ON && ctest --test-dir build -R 'rv64' -j3
cmake -B build -DXSPE_ACCEPT=OFF && git diff tests/golden
```

The set RV64 has, and a new ISA should start with:

| Test | Checks |
|---|---|
| `rv64_enc` | the generated table read, the assembler's and the encoders' words against LLVM's, decoding them back, 200 random encode/decode round trips |
| `rv64_sem` | each instruction on sample values against the manual (x0, overflow, shift masks, byte order, branches, an illegal word) |
| `rv64_prog`, `lower_rv64` | a looping program assembled from the encodings and run by the interpreter, evaluated and as C: the same output |
| `isel_rv64` | the RV64 → RV64 coverings, each verified 50 times |
| `rv64_regen` | `gen/opcodes.lisp` against `tools/isagen/rv64.lisp` (with `-DXSPE_REGEN=ON`) |

MIPS (`tests/isa/mips`) adds, for an ISA whose own instructions no
independent assembler knows (the R5900's MMI, FPU and VU0), a second
decoder written apart from the generator's source: PCSX2's decode tables
(`pcsx2.lisp`, `mips_eeenc`), against which every instruction with
semantics is decoded.

IA-64 (`tests/isa/ia64`) adds two checks against independent tools. Its
table's every encoding, with random fields, is assembled as data by gas
and read back by binutils' objdump (`ia64_enc`, `enc.cmake`). And small
programs (`qemu/*.s`) are assembled by gas and run both in a reference
user-mode emulator (qemu-ia64, nephrite-ia64) and in the interpreter:
the record a common wrapper writes after the body returns (the GRs with
their NaTs, the predicates, LC, EC, the FRs) must be the same
(`ia64_qemu`, `ia64_nephrite`). What the architecture leaves to an
implementation (an ALAT entry's lifetime, a NaT register's value) is kept
out of the record.

Hexagon (`tests/isa/hexagon`) checks the same way with references made
once and committed, so that the tests need no LLVM or QEMU. Two packets
for each scalar and duplex instruction are disassembled by llvm-mc
(`encref.lisp`); each must decode to its instruction and print the same
text (`hexagon_enc`). Small programs (`qprog/*.s`) built by LLVM are run
on qemu-system-hexagon, whose CPU log gives the registers at the
program's final jump to itself (`qemuref.lisp`); the interpreter must end
with the same (`hexagon_qemu`).

Golden files hold the default build selection's output. A build with another
host or other models sets `-DXSPE_GOLDEN_DIR=<dir>` and accepts its own
([tests.md](tests.md)).

Never use ECL in a test's path: ECL is an optional oracle
(`-DXSPE_ECL_ORACLE=ON` adds `<name>_ecl` twins).

## Checklist

**Every ISA**

- [ ] `src/isa/<isa>/` with `package.lisp` (`ISA.<NAME>`), `files.cmake`, `README.md`; SPDX headers.
- [ ] `defisa` with `:width`, `:endian`, `:state`; the state struct; `defregs` (register files, zero registers, flag fields), `defexceptions`, `defcontrol`, `defmem` ([norm.md](norm.md)).
- [ ] Encodings generated from a machine-readable source where one exists: `tools/<x>gen`, `cpmfile.json`, `cmake/deps.cmake`, committed `gen/`, `<isa>_regen` test.
- [ ] Semantics in the core vocabulary, quoting the specification; wraps at register width, shift masks, flags only where the manual writes them, undefined values documented.
- [ ] `define-executor`, `define-decoder` after all semantics.
- [ ] An assembler from the `:asm` specs.
- [ ] Tests: encodings against an independent assembler, semantics on manual values, a program evaluated and lowered; `-DXSPE_ECL_ORACLE=ON` once.
- [ ] `docs/refs.md`: the specification and every generator input, exact versions; `docs/design.md` layout line; `docs/lisp.md` packages row.

**As a guest**

- [ ] `<isa>-step`, `<isa>-run` with the run-loop contract.
- [ ] Memory accesses in the core's terms (byte order, address width).
- [ ] A machine (`src/sys/<machine>/machine.cmake`, `XSPE_GUESTS`) or tests that load it directly.
- [ ] Optional: pairs `src/isel/<guest><host>.lisp` (+ `src/rec/<guest><host>{m,}.lisp`), each covering verified.

**As a CPU host**

- [ ] Run-time encoders/emitters from the same encodings, tested against an independent assembler.
- [ ] `src/isel/<host>.lisp`: tiles from the semantics, kinds, `*leaf-p*`, `*bind-target*`, normal form.
- [ ] `src/isa/<host>/cost/<model>.lisp` with `:role :cpu`, a form-to-class map, `XSPE_COST_CPU` validated only in the host role; a generator from measurements or published tables. Until then, `cost.lisp` pricing the forms under core's `generic-cpu`.
- [ ] `src/rec/<host>{regs,emit,gen}.lisp` implementing the interface above; a register map per pair; trampolines in the host's C ABI.
- [ ] `-DXSPE_HOST=<isa>` configures with no `XSPE_HOST_MISSING` warning; `rec_diff` passes on that host.

**As a GPU host**

- [ ] The IL as an ISA (lane semantics) and the API as an ISA (effects on the gfx state); `:role :gpu` cost model; `XSPE_GPU` mapping; a resolute.

**Variants**

- [ ] `model/<name>.lisp`, `XSPE_<ISA>_MODEL`, `<isa>-model-case` / `-feature-case` / `-value`, the machine's default.
