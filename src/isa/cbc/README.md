# src/isa/cbc: the C bitcode

Package `ISA.CBC`. This is the instruction set that `tools/xcc` lowers C to. It
is ours: this file and the comments of the Lisp files are its specification.
It is an ISA as the others are, so ctil makes from it an interpreter now and,
with a pair, a recompiler onto a CPU: a program in C becomes machine code
without a toolchain for that CPU.

## The machine

* 256 registers of 64 bits, `r0` to `r255`, a `pc`, and a pending exception.
* No C type is left. A value is an integer of 8, 16, 32 or 64 bits, or the
  bits of an IEEE 754 binary32 (C's `float`) or binary64 (`double`) in the
  same registers. A pointer is the target's integer. `tools/xcc` lowers a
  struct to offsets and a bit-field to shifts and masks.
* A register that holds a W-bit value holds it zero-extended. Each
  instruction of width W reads the low W bits of its sources and writes a
  result below 2^W.
* Memory is little-endian. Its addresses are taken mod 2^32 at the flat
  memory's base, the bitcode's own memory; in a build with
  `XSPE_CBC_NATIVE` (`docs/design.md`, "Build switches") it is the host's
  own: 64-bit addresses from 0, the wide space whole at base 0, so that an
  address is a host pointer (the native memory mode of an ahead-of-time
  image, Liz's C3 (a) on #214; `isel_cbcx86_native` proves its plans).
* `r254` takes the return address of a call. `r252` is the thread pointer:
  the host sets it for each thread to the thread's TLS block (the image's,
  `src/sys/cbc`), and no instruction writes it. All other uses of registers
  are the convention of `tools/xcc`: `r255` the stack pointer, `r253` the
  scratch of a frame offset past 16 bits, arguments from `r0`, the result in
  `r0`.

## The encoding

One 64-bit little-endian word for each instruction, MSB first:

```
op:8 w:4 0:4 d:16 a:16 b:16
```

`w` is the width: 0 for 8 bits, 1 for 16, 2 for 32, 3 for 64. It is 0 where
the instruction has no width. `d`, `a` and `b` each hold a register number in
their low 8 bits, with the high 8 bits zero, or an immediate:

| Shape | d | a | b | Instructions |
| --- | --- | --- | --- | --- |
| `:dab` | rd | ra | rb | arithmetic, bitwise, shifts, comparisons |
| `:da` | rd | ra | 0 | `zext`, `sext` |
| `:dai` | rd | ra | signed 16 | `addi`, `ld` |
| `:iab` | signed 16 | ra | rb | `st` |
| `:ab` | 0 | ra | rb | `stl` |
| `:di` | rd | signed 32 in a and b | | `li`, `lih` |
| `:ai` | ra | signed 32 in a and b | | `bnz`, `bz` |
| `:i` | 0 | signed 32 in a and b | | `br`, `call`, `tail` |
| `:a` | 0 | ra | 0 | `callr`, `jr` |
| `:none` | 0 | 0 | 0 | `halt`, the fences |

A word that is no instruction raises `:illegal`. A register field with a bit
set in its high 8 bits is such a word.

## The instructions

| Opcode | Mnemonic | What it does |
| --- | --- | --- |
| `01` to `03` | `add` `sub` `mul` | modulo 2^W |
| `04` to `07` | `divu` `divs` `remu` `rems` | the quotient toward zero; the remainder with the sign of the dividend |
| `08` to `0A` | `and` `or` `xor` | |
| `0B` to `0D` | `shl` `shru` `shrs` | the count modulo W |
| `10` to `15` | `eq` `ne` `ltu` `lts` `leu` `les` | 1 or 0 |
| `18` `19` | `zext` `sext` | the low W bits to 64, with zeros or their sign above |
| `1A` `1B` | `li` `lih` | a signed 32-bit constant; the high 32 bits, the low 32 kept |
| `1C` | `addi` | 64 bits, a signed 16-bit constant |
| `20` `21` | `ld` `st` | W bits at `ra` + a signed 16-bit offset |
| `22` `23` | `lda` `stl` | W bits at `ra`: acquire, release (`atomic.lisp` below) |
| `24` | `cas` | `[ra]` becomes `rb` when it holds `rd`; `rd` the old W bits: seq_cst |
| `25` to `29` | `amoadd` `amoand` `amoor` `amoxor` `amoxchg` | `rd` the old W bits, `[ra]` the sum, AND, OR, XOR with `rb`, or `rb`: seq_cst |
| `2A` | `fence` `fencear` `fenceld` `fencesig` | a barrier, its kind in the width's place: full (seq_cst); acquire and release; loads done before what follows starts; for the compiler alone |
| `30` to `32` | `br` `bnz` `bz` | to the instruction's address + a signed 32-bit offset in bytes |
| `33` `34` | `call` `callr` | the address of the next instruction to `r254`, then the branch |
| `35` | `jr` | a jump through a register: a return, a `switch` |
| `36` | `sys` | system call K (the immediate): `sys.lisp` below |
| `37` | `hcall` | host function K of the image's host table, `r0` to `r7` its arguments, `r0` its result: only an ahead-of-time object calls one (`sys.lisp`) |
| `38` | `tail` | a branch to a function for good: `r254` is the caller's return address, put back, and the callee returns there |
| `3F` | `halt` | the program is done: raises `:breakpoint` |
| `40` to `43` | `fadd` `fsub` `fmul` `fdiv` | binary32 or binary64, rounded to nearest, ties to even |
| `44` | `fsqrt` | the square root, rounded so |
| `48` to `4B` | `feq` `fne` `flt` `fle` | 1 or 0; a NaN is unordered: only `fne` gives 1 |
| `4C` | `fcvt` | from the other format: `fcvt64` widens a binary32, `fcvt32` rounds a binary64 |
| `4D` `4E` | `itof` `utof` | from a signed, or an unsigned, 64-bit integer |
| `4F` `50` | `ftoi` `ftou` | to a signed, or an unsigned, 64-bit integer, toward zero |

An instruction with a width has four mnemonics: `add8`, `add16`, `add32`,
`add64`. A floating one has two, for width codes 2 and 3: `fadd32` on
binary32, `fadd64` on binary64; codes 0 and 1 are no instruction. No
floating instruction records an exception or traps, and none reads a
rounding mode (C's default, with no `FENV_ACCESS`).

## The system

`sys K` is the one instruction that leaves the machine (the maintainer's
choice on #214): system call K, in the bitcode's own numbering, the same on
every host (`sys.lisp` lists them: exit, read, write, open, close, seek,
unlink, rename, clock, getpid, map, unmap, arg, env). Its arguments are in `r0` to
`r5`, its result in `r0`: a value, or minus an error number of `tools/xcc`'s
`<errno.h>`. It is a call effect (core's `defcall`) with every effect
declared: it may read and write any of the bitcode's memory and its
registers, and it ends a block. Each host's resolute answers it
(`host-cbc-sys`; `tools/ctil/resolute/unix` so far), turning the numbers
into its own; what a host needs beyond that is its resolute's, never the
bitcode's or a pair's. Call 0, exit, ends the program in the bitcode: `r0`
keeps the status and the instruction raises `:breakpoint`, as `halt`. The
evaluator answers write to fds 1 and 2, getpid, map, unmap, and no
argument and no environment, and says `-ENOSYS` for the others.

## Where C has no meaning

C leaves these undefined ([C23] 6.5.5, 6.5.7). The bitcode gives each a
meaning, so that the interpreter and each recompiler agree:

* A shift takes its count modulo W.
* The signed division of the least value by -1 gives the least value, and
  its remainder 0.
* A division by zero raises `:divide-error`, and writes no register.
* A floating result that is a NaN is the first source that is a NaN, quieted,
  else the default NaN with its sign set (x86's SSE rule; [C23] F leaves the
  NaN open). This rule is `cbc-nan` in `float.lisp` and nowhere else: a host
  whose FPU makes other NaNs (the VAX has none, the Alpha and ARM their own
  default NaN) gives these bits with a fix-up in its own pair.
* `ftoi` and `ftou` saturate a value out of range, and give 0 for a NaN (C:
  undefined, 6.3.1.4).

## Not done

* Inline assembly: an instruction that carries a host's instructions with
  their operands.
* A host role, and a pair.
* `host-cbc-sys` in the resolutes other than unix's (DOS, Windows).
* Constants are two instructions (`li`, `lih`), not a second word (the
  maintainer chose this): a word
  that is data would make the instructions of two lengths.

## The atomics

C11's atomics are instructions of their own (`atomic.lisp`, the maintainer's
choice on #214), each with its memory order declared in `+cbc-orders+`, so a
pair keeps what the order asks and no more. Their address is a register,
with no offset. The interpreter runs the values one guest thread sees, which
is what `src/sys/cbc` runs. On x86-64's total store order `lda` and `stl`
are moves, and a seq_cst one needs a `lock`-prefixed instruction or `xchg`
(`fence` is a locked OR of 0): the plans of the cbcx86 pair (one guest thread, the JIT) carry no
prefix yet; the ahead-of-time output, whose programs run threads, adds it.
`lda` and `stl` also say which accesses they order (`:order`,
`src/core/order.lisp`): an ahead-of-time object for AArch64, which keeps none
of them, has the barriers (`DMB ISHLD` after a load, `DMB ISH` before a
store).
