# AArch32 from the Sail: A32, T32 and T16

## Index

* [The source](#the-source)
* [The encodings](#the-encodings)
* [The state](#the-state)
* [The models](#the-models)
* [The privileged state](#the-privileged-state)
* [The condition and the IT block](#the-condition-and-the-it-block)
* [Sharing the semantics](#sharing-the-semantics)
* [Tests](#tests)
* [Floating point](#floating-point)
* [Advanced SIMD](#advanced-simd)
* [The unconditional space](#the-unconditional-space)
* [What has no form yet](#what-has-no-form-yet)

xspe describes AArch32's three instruction sets as it describes A64
([a64-from-sail.md](a64-from-sail.md)): the encodings are generated from
the Sail, and the semantics are written by hand from it in the normalized
vocabulary ([norm.md](norm.md)). This note says what differs.

## The source

The Sail is sail-arm's Armv9.4-A model (`arm-v9.4-a/src/instrs32.sail`,
BSD-3-Clause-Clear, copyright Arm Limited and its authors), at the commit
that ScarletNX's `src/common/cpu/arm/sail/README.md` names
(`5416ef6b43e9527c38dc71fb752259c1d01a47e1`). ScarletNX's own `a32.sail` is
a copy of that file cut to what its block compiler generates (T16, and
A32's data processing and branches), so it is not the input here: the
other groups are not in it.

The pipeline, the `a32-regen` target of `tools/sailscaf/CMakeLists.txt`:

1. ScarletNX's `tools/sailgen --extract` copies, from `instrs32.sail`, the
   decode functions that `tools/sailscaf/a32.roots` names, the decode
   clauses that call them and the execute functions they call. Only
   `instrs32.sail` is read: the helpers of `v8_base.sail` (`AddWithCarry`,
   `Shift_C`, `A32ExpandImm_C`) are not copied, so the stubs list them as
   primitives, with the form each takes here. (`tools/sailscaf`'s parser,
   ScarletNX's, does not read all of `v8_base.sail`.)
2. `sailscaf --arm32` reads that copy and writes `src/isa/arm/a32/gen/enc.lisp`
   (one `defa32enc` for each root's clause) and, where none is,
   `gen/stubs.lisp` (the decode and execute functions as comments).

`a32.roots` takes every decode function that a program at EL0 runs on
ARMv7-A or ARMv8.0-A's AArch32: 1020 encodings, 477 A32, 462 T32 and 81
T16. The first 508 are the integer instruction sets; the others are the
exclusives and the acquire and release forms, the barriers, the
coprocessor transfers (CP15's EL0 registers), CRC32, the crypto, the VFP
and Advanced SIMD. It leaves out SETEND, the coprocessor loads and stores
(LDC, STC), what a privileged mode or a debugger does (CPS, ERET, HVC, SMC,
SRS, RFE, the LDM and STM forms of the banked registers, DCPS, HLT), and
what came after ARMv8.0 (BF16, the FP16 arithmetic, the dot products, the
complex and matrix forms, VQRDMLAH): the a9 and a57 models do not have
them, so they decode as no instruction (UNDEFINED). The privileged models
(below) have LDM (exception return), LDM and STM (User registers), SRS,
RFE, CPS and SETEND, whose encodings src/isa/a32/priv.lisp writes by hand
from [ARMARM7] and [ARMARM5].

## The encodings

sail-arm's decode clauses of `__DecodeA32_*` (a word), `__DecodeT32` (a
32-bit Thumb instruction, its first halfword the high bits, as the Arm ARM
draws it) and `__DecodeT16` (a halfword) give each encoding's fixed bits
and its fields, as A64's do. An encoding's name is its decode function's
without `decode_aarch32_instrs_` and `enc_A_txt`: `ADD_i_A1enc_A_txt` is
`add-i-a1`, `LDR_i_T4enc_A_txt` is `ldr-i-t4`. Each line says its set:

```lisp
(defa32enc add-i-a1 "cond:4 0010100 s:1 rn:4 rd:4 imm12:12" :set a32 :sail "decode_...")
```

The clauses are tried in their order in the Sail, and a decode function
that finds its encoding is another's (`Error_See`, "SEE ADR") goes on to
the next. xspe's decoder tries the most specific encoding first instead,
which is the same where the encoding the SEE names fixes more bits; where
it does not, the body handles the case (LDR (literal) with P 0 and W 1 is
LDRT with Rn 15, UNPREDICTABLE). Most A32 clauses also have the guard
`cond != 1111`, which the stubs quote: that space is the unconditional
instructions'.

## The state

`src/isa/arm/a32/state.lisp`, one state for three ISAs (`defisa a32`, `t32`,
`t16`, each `:state arm`, as the MIPS models share theirs):

| Declaration | What |
|---|---|
| `defregs arm` | `gpr`, R0-R15 (slot 15 not used: R15 is the pc place); `cpsr` with its fields at their places: `n z c v q` (31-27), `it-lo` (26-25), `ge` (19-16), `it-hi` (15-10), `e`, `thumb` (T, 5), `m`; `d`, D0-D31 (S0-S31 the halves of D0-D15, Q0-Q15 the pairs); `fpscr` with `n z c v qc ahp dn fz rmode stride len` and the cumulative flags `idc ixc ufc ofc dzc ioc` at their places; `tpidrurw`, `tpidruro` |
| the exclusive monitor | struct slots (not registers): armed, the address, log2 of the size, the value read; `arm-clear-exclusive` for a machine's thread switch |
| `defexceptions arm` | `:illegal` (UNDEFINED), `:unpredictable` (the Sail's `Error_Unpredictable`, an ISA kind of its own: the machine chooses), `:syscall` (SVC), `:breakpoint` (BKPT), `:alignment` (MemA and MemS, LDRD, LDM, and a fetch from an A32 address that is not word-aligned) |
| `defcontrol arm` | `:insn-bytes :variable`: the step says 2 or 4, and `link-address` is the next instruction's address |
| `defmem arm` | little-endian, 32-bit addresses |

What differs between A32 and Thumb is resolved at transpile time by the ISA
in scope: `(r 15)` is the pc plus 8 in A32 and plus 4 in Thumb (the Sail's
`R_read`), `alu-write-pc` interworks in A32 and branches in Thumb,
`branch-write-pc` aligns to 4 or 2.

Both models (below) run EL0 with unaligned word and halfword accesses
allowed (SCTLR.A 0), data little-endian (CPSR.E 0), integer division by
zero giving 0 where there is a divide, and a BX to an A32 address with bit
1 set keeping the bit (the `Unpredictable_A32FORCEALIGNPC` choice false),
so the next fetch raises `:alignment`.

## The models

`XSPE_A32_MODEL` chooses the CPU model at configure time, as
`XSPE_PPC_MODEL` does (src/isa/a32/files.cmake loads `model/<name>.lisp`,
a `defmodel` of the ISAs `a32`, `t32` and `t16` together): `a57`, the
Switch's Cortex-A57 (ARMv8.0-A's AArch32, the default), `a9`, the PS
Vita's Cortex-A9 MPCore (ARMv7-A), `arm7tdmi`, the DS's ARM7 (ARMv4T),
`arm946e`, the DS's ARM9 (ARMv5TE), or `arm11`, the 3DS's ARM11 MPCore
(ARMv6K with VFPv2). An encoding the model lacks is not
defined (`(:feature ...)` on its `defa32`), so it decodes as no
instruction and raises `:illegal`; a body that differs reads the model
with `feature-case`. Nothing is decided at run time.

The architecture version each encoding needs is a table
(src/isa/a32/arch.lisp, from [ARMARM7]'s "Encoding" lines and
[ARMARM5]): `defa32`, `deft32` and `deft16` add its features to the
encoding's. An encoding the table does not name is ARMv4T's. The a9 and
a57 models have every one of these features, so their builds define the
same instructions as before (their lowered C is the same).

| Feature | a57, a9 | arm11 | arm946e | arm7tdmi | What |
|---|---|---|---|---|---|
| `:armv5t` | yes | yes | yes | no | CLZ, BKPT, BLX (immediate, register) |
| `:armv5te` | yes | yes | yes | no | QADD, QSUB, QDADD, QDSUB, the halfword multiplies, LDRD, STRD, PLD, MCRR, MRRC |
| `:armv6` | yes | yes | no | no | the media instructions, REV*, the extends, SSAT, USAT, UMAAL, LDREX, STREX |
| `:armv6k` | yes | yes | no | no | LDREX and STREX of B, H, D; CLREX; A32's YIELD, WFE, WFI, SEV (SEVL a NOP hint) |
| `:thumb2` | yes | no | no | no | every T32 encoding; A32's MOVW, MOVT, BFC, BFI, SBFX, UBFX, RBIT, MLS, LDRHT, LDRSBT, LDRSHT, STRHT; T16's CBZ, CBNZ, IT, the hints |
| `:armv7` | yes | no | no | no | DMB, DSB, ISB, PLI |
| `:vfp` | yes | yes | no | no | VFPv2: the VFP's data processing, loads, stores, moves, VMRS, VMSR |
| `:vfpv3` | yes | no | no | no | the VFP's VMOV (immediate), VCVT (fixed point) |
| `:fp16` | yes | no | no | no | VCVTB, VCVTT, VCVT.F16.F32 |
| `:neon` | yes | no | no | no | Advanced SIMD; without it a VMOV of a byte or halfword scalar is UNDEFINED |
| `:d32` | yes | no | - | - | D16-D31; without it an operand there is UNDEFINED |
| `:bl-halves` | no | yes | yes | yes | Thumb's BL and BLX (immediate) as two 16-bit instructions (below) |
| `:privileged` | no | yes | yes | yes | every processor mode ("The privileged state") |
| `:swp` | no | yes | yes | yes | SWP, SWPB (not in the Sail: ldst.lisp) |

What the older architectures do otherwise, decided by the model when
the body expands ([ARMARM5]):

| Behaviour | Models | Here |
|---|---|---|
| a word load from an address not word-aligned | without `:armv7` | the aligned word rotated right by 8 times bits 1-0 (LDR, SWP); a halfword's ignores bit 0; a store's address ignores the bits below its size |
| the address of a legacy load or store, with a machine's bus (the a32-bus switch) | without `:armv7` | the address goes to the bus whole and the bus drops the bits below the width, as the machines' memories do; one 8 bits wide (the GBA's save memory) answers the byte the whole address names; without a bus the model drops them (above) |
| LDM's and STM's address | without `:armv7` | bits 1-0 ignored; the a9 and a57 raise `:alignment` |
| SCTLR.U and SCTLR.A (control register bits 22 and 1), read at run time | `:armv6` with `:cp15` (arm11) | U 0 and A 0: the legacy rows above; U 1: LDR, STR, LDRH, STRH, LDRSH and their T forms reach any address, LDM, STM and SWP raise `:alignment` for one not word-aligned; A 1: every unaligned access raises `:alignment` ([ARMARM7] appendix on ARMv6, its alignment table *(unverified: the section from memory)*). LDRD, STRD and the exclusives always need alignment. The machine sets U (the 3DS's kernel boots with it 1: libctru's gxCmdQueueClear stores a word at an offset of 6 *(unverified)*) |
| a load of the pc (LDR, LDM, Thumb's POP) | without `:armv5t` | a branch in the current state (no interworking); ARMv5T interworks |
| LDM's write-back of a base it loads | without `:armv7` | ARMv4 keeps the loaded value; ARMv5 and ARMv6 write back where the base is the only register or not the last *(unverified)*; ARMv7 UNPREDICTABLE |
| LDM and STM ^ (User registers) with write-back | `:privileged` without `:armv6` | the User bank transferred, the new base written to the current mode's Rn after it ([ARMARM5]: UNPREDICTABLE; the ARM7TDMI's and ARM946E-S's behaviour as [SCARLETNX] and melonDS have it *(unverified)*); the arm11 raises `:unpredictable` |
| STM ^ (User registers) in System mode | `:user-store-in-sys` (arm926ej) | the registers stored, which are System mode's own ([ARMARM5]: UNPREDICTABLE; the start code of a console with an ARM926EJ-S saves a thread's registers so); else `:unpredictable`, as LDM ^ is there on every model |
| STM of the base, not the lowest, with write-back | without `:armv7` | the written-back value *(unverified)*; ARMv7 UNKNOWN |
| a store of R15 (STR, STM) | `:pc-store-offset 12` (arm7tdmi) | the instruction's address + 12; else + 8 *(unverified for the ARM7TDMI)* |
| TST, TEQ, CMP, CMN with Rd 1111 (ARMv2's and ARMv3's P forms) | `:psr-tests` (arm7tdmi) | the flags set, then CPSR := SPSR (User and System: the flags kept, the mode stays), no result, the pc not written (priv.lisp); else the words are undefined *(unverified: [GBATESTS] checks it)* |
| a write-back to the register a single load or store transfers | `:wback-rt` (arm7tdmi) | the write-back, then a load's data (the data wins); a store stores the register as it was; else `:unpredictable` *(unverified: [GBATESTS] checks it)* |
| LDRH and LDRSH from an odd address | `:half-rotate` (arm7tdmi) | LDRH the aligned halfword rotated right by 8 in 32 bits, LDRSH the byte sign-extended; else bit 0 ignored (above) *(unverified: [GBATESTS] checks it)* |
| an empty register list (LDM, STM, Thumb's PUSH and POP) | `:empty-list` (arm7tdmi) | the pc alone transferred at the list's start, the addresses and write-back of sixteen registers (Rn moves by 40h); a store gives the instruction's address + 12 (A32) or + 6 (Thumb); else `:unpredictable` *(unverified: [GBATESTS] checks it)* |
| a fetch in A32 state at a pc with bit 1 set (after BX) | `:fetch-aligns` (arm7tdmi) | the word below the pc runs, and the pc and R15 keep the bit ([MGBA2964], a test on a GBA); else `:alignment` |
| R15 as Rn or Rm of a register-shifted register form | `:pc-shift-offset 12` (arm7tdmi) | the instruction's address + 12 (its shift by a register takes a cycle in which the pc moves on); Rd 15 writes the pc; Rs 15 raises `:unpredictable`; else every register 15 raises `:unpredictable` ([ARMARM5]) *(unverified for the ARM7TDMI: [GBATESTS] checks Rm and Rn)* |
| MRC, MCR to p14 and p15 | `:privileged` without `:cp15` | UNDEFINED (the ARM7TDMI has no CP15) |
| MRC, MCR to p15 | `:cp15` (arm946e, arm11) | the model's CP15 registers (src/isa/a32/cp15.lisp); User mode UNDEFINED; the machine's hook `arm-cp15-written` after a write |

Before ARMv6T2 every Thumb instruction is a halfword. Thumb's BL and BLX
(immediate) are two: the first (bits 15-11 11110) puts PC +
SignExtend(offset << 12) in LR, the second (11111, BL; 11101, BLX, ARMv5T)
branches to LR + (offset << 1) and writes the return address ([ARMARM5]
A7.1.17). The models without `:thumb2` describe them so, as two T16
instructions (`bl-hi-t1`, `bl-lo-t1`, `blx-lo-t1`, which are not in the
Sail), and not as one 32-bit pair: each half is an instruction of its own
on that hardware (an interrupt can come between them, and a second half
alone branches from whatever LR holds), which a pair does not describe. A
program that has the usual pair runs the same. The step and the
recompiler's fetch read 32-bit Thumb instructions only with `:thumb2`
(`thumb32-first-p`, exec.lisp).

The ARMv7 and ARMv8 differences of a9 and a57:

| Feature | a57 | a9 | What |
|---|---|---|---|
| `:armv8` | yes | no | LDA, STL, LDAEX, STLEX and their B, H, D forms; VSEL, VRINT*, VCVTA/N/P/M, VMAXNM, VMINNM; VCVTB/VCVTT between f16 and f64; the FPSCR's Len and Stride RES0 (a9: kept, a nonzero one makes the VFP's data processing UNDEFINED) |
| `:vfpv4` | yes | no | VFMA, VFMS, VFNMA, VFNMS (VFP and Advanced SIMD) |
| `:idiv` | yes | no | SDIV, UDIV in A32 and T32: the Cortex-A9 has no hardware divide [A9TRM] |
| `:crc32` | yes | no | CRC32, CRC32C |
| `:crypto` | yes | no | AES, SHA1, SHA256, VMULL.P64 |
| `:generic-timer` | yes | no | CNTFRQ (MRC), CNTPCT, CNTVCT (MRRC) at EL0; the Cortex-A9 has no generic timer [A9TRM] |
| SEVL | a hint | a NOP | ARMv7 executes an unallocated hint as a NOP; neither does anything here |
| VRECPS, VRSQRTS | fused | product rounded | ARMv8's FPRecipStepFused, FPRSqrtStepFused against ARMv7's FPRecipStep, FPRSqrtStep [ARMARM7] |
| the FPSCR's Len, Stride | RES0 | kept | ARMv7's short vectors' fields: with either nonzero the VFP's vector-capable data processing is UNDEFINED, the Cortex-A9 having no short vectors [A9FPU] |

Both models allow unaligned word and halfword accesses with SCTLR.A 0
(the same IMPLEMENTATION DEFINED choice), have VFP and Advanced SIMD with
32 D registers, the half-precision conversions (VCVTB, VCVTT between f16
and f32, and Advanced SIMD's VCVT.F16.F32), and trap no FP exception.

The tests pin the model they were written for (`a32_a9` the a9).

## The privileged state

The arm7tdmi, arm946e and arm11 models have the feature `:privileged`:
every processor mode, the banked registers, the SPSRs, exception entry and
return, and the IRQ and FIQ lines (src/isa/a32/mode.lisp, priv.lisp;
[ARMARM5] A2.2-A2.6). The a9 and a57 models run User mode alone, as
before: their state has no bank, SPSR or line, and the code a build of
them generates is the same.

The register file holds the current mode's view of R0-R14; the other
modes' R13 and R14, and FIQ's R8-R12, are in `bank`, and a change of
CPSR.M exchanges them (`arm-switch-mode`). An instruction reads and writes
its registers as at User mode; only a mode change pays. MRS reads the
CPSR whole or the mode's SPSR; MSR writes the bytes its mask selects, the
mode's rights applied (User mode the flags and GE alone; never T); an
ALU instruction with S that writes the pc, LDM with ^ and the pc, and RFE
return from an exception (CPSR := SPSR). The ^ forms without the pc
reach the User bank. In User and System modes, which have no SPSR, these
are UNPREDICTABLE.

An instruction raises as at User mode, and the machine chooses: it takes
the exception at its vector (`arm-take-exception`, the architecture's
behaviour), or runs it itself (an HLE BIOS's SWI). The step takes a
pending FIQ, then IRQ, before the next instruction. The vector base is 0
or #xFFFF0000 (`arm-vbase`, CP15's V bit). src/isa/a32/README.md lists
the names a machine uses.

## The condition and the IT block

The Sail runs a decode function's body only `if ConditionPassed()`, its
UNPREDICTABLE checks included. `defa32`, `deft32` and `deft16` (defa.lisp)
say it once for each set:

* A32: an encoding with a cond field runs where `(condition-holds cond)`;
  cond 1111 is UNDEFINED for it (the unconditional space has encodings of
  its own, more specific, which the decoder tries first).
* Thumb: an encoding runs where the IT block's condition holds
  (`ITSTATE<7:4>`, or AL outside a block). B's T1 and T3 encodings, which
  carry a condition, test their own (`(:own-cond t)`).

The step (exec.lisp) fetches a halfword in Thumb state, and a second one
where the first's bits 15-11 are 11101, 11110 or 11111. After a Thumb
instruction that ran in an IT block it advances ITSTATE
(`AArch32_ITAdvance`). IT itself runs outside a block (in one it is
UNPREDICTABLE), so the step keeps the ITSTATE that IT writes; nothing else
at EL0 writes ITSTATE. An instruction that raises leaves it as it was.

## Sharing the semantics

An execute function of the Sail (`execute_aarch32_instrs_ADD_i_OpA_A_txt`)
is one macro here (`arith-op`), which every encoding of the instruction
calls, in each set: an encoding's body is only its decode function (the
operands and the UNPREDICTABLE cases). The Sail has an `OpA` and an `OpT`
execute function where A32 and Thumb differ (A32's data processing writes
the pc through `ALUWritePC`); the ISA in scope makes the difference here.

## Tests

`tests/isa/arm/a32`: `a32_sem` runs words that llvm-mc encoded (`--triple
armv8a`, and `thumbv8a` for Thumb) through the step, on values worked out
by hand from the Arm ARM's rules (the Sail the stubs quote), with the edge
cases of each group: the shifter's amounts 0, 32 and above, RRX, the
rotated immediates' carry, the flags each form keeps, the pc as an
operand, the conditions, UNPREDICTABLE and UNDEFINED encodings, unaligned
and misaligned accesses, write-back, interworking, saturation and the GE
flags. `a32_prog` and `lower_a32` run a program, evaluated and lowered to
C, with the same output. `a32_sync`, `a32_vfp`, `a32_neonint`,
`a32_neonfp` and `a32_neonmem` do as `a32_sem` for the exclusives,
barriers and CP15, the VFP, and Advanced SIMD (`--triple armv8a` with
`-mattr=+neon,+vfp4,+d32,+fp-armv8,+crc,+crypto`), the crypto checked whole
against [FIPS197]'s and [FIPS180]'s vectors; `a32_a9` runs the a9
model's differences, and `a32_v4t`, `a32_v5` and `a32_v6` the
arm7tdmi's, arm946e's and arm11's (their privileged state and CP15 too). Each pins its model. There is no differential
check: this host has no qemu-arm (nor qemu-aarch64, which A64's tests
also lack).

## Floating point

The FP is docs/float.md's IEEE primitives with Arm's rules around them
(src/isa/a32/armfp.lisp), each written once as a function of an FPSCR
value: the VFP runs under the FPSCR, Advanced SIMD under the standard
value (DN and FZ set, round to nearest, AHP kept). Arm's choices, from the
pseudocode the stubs quote (FPProcessNaNs, FPUnpack, FPRound):

| Rule | Here |
|---|---|
| NaN operands | the first signalling NaN in operand order, quieted (IOC), else the first quiet one; with DN the default NaN 0x7FC00000 (the core's) |
| fused multiply-add | NaN order addend, then factors; a quiet NaN addend with infinity times zero gives the default NaN (IOC) |
| tininess | detected before rounding (`fflags ... :tiny :before`) |
| flush to zero (FZ) | a subnormal f32 or f64 operand reads as a zero of its sign (IDC); a result tiny before rounding, or an exact subnormal one, is a zero of its sign (UFC alone); f16 values are never flushed |
| the flags | FPSCR's IOC DZC OFC UFC IXC are `fflags`' mask as it is; neither model traps (the enables are RAZ/WI) |
| FPNeg, FPAbs | the sign bit: VNMUL's and VNMLA's negation flips a NaN's sign too |
| alternative half precision (AHP) | exponent 31 is a number's; a NaN gives a zero, an infinity or an overflow the largest value, each IOC alone |

## Advanced SIMD

src/isa/a32/neon*.lisp, on the D registers as the pseudocode has them:
an element is a lane, LSB-0, of a 64-bit D value; a Q operand is two D,
read whole before any write (the pseudocode's Din and Qin), so an
overlapping destination reads its sources as they were. The size field's
element size is a constant in each body (NEON-SIZED writes it once per
size), so the core's `sext`, `sats` and lanes keep constant widths. The
floating point runs under the standard FPSCR value (above); saturation sets
FPSCR.QC. A 64-bit element's saturating sum, difference or shift tests the
carry, the overflow or the bits shifted out rather than forming a wider
integer: the lowered C keeps every intermediate within 64 bits.

## The unconditional space

An A32 word with cond 1111 belongs to the encodings that fix bits 31-28
(the Advanced SIMD data processing and loads and stores, PLD, BLX
(immediate), CLREX, the barriers, ARMv8's VSEL ...). The decoder of all of
A32 tries the most specific encoding first and, between two that fix as
many bits, the first defined: for some such words that is a conditional
encoding (TST (immediate) against VHSUB), whose cond 1111 is UNDEFINED.
So the step decodes a cond 1111 word among the unconditional encodings
alone (`a32-uncond-execute`). Among those, the Sail's "SEE" redirections
are the bodies': an encoding whose size 11 is VEXT's (VADDL, VQRDMULH by
scalar ...) runs VEXT, as the decoder prefers it over VEXT's, which fixes
fewer bits.

## What has no form yet

| Need | Why |
|---|---|
| memory order for host threads | the acquire and release forms order nothing between threads (DMB, DSB and ISB do, `src/core/order.lisp`); the exclusives compare with plain accesses (A64's gap too) |
| a big-endian data mode | SETEND, CPSR.E: `defmem`'s order is a constant. The arm11's SETEND BE, and an MSR that sets E, raise `:unpredictable` as a refusal; SETEND LE does nothing |
| hints with a meaning | YIELD, WFE, SEV, SEVL do nothing here; a machine gives them one. WFI halts a privileged model (`arm-halted`) |
| the arm11's MMU, caches and TLB | CP15 stores TTBR0, TTBR1, TTBCR, DACR, PRRR, NMRR; the translation is not described (the memory is the machine's flat map); the cache and TLB operations do nothing |
| the UNPREDICTABLE of ARMv8's unconditional forms in an IT block | VSEL, VRINTA, VMAXNM, CRC32, the crypto ... run under the block's condition in T32 |
| a check against hardware | the semantics are checked against the pseudocode only (no qemu-arm, no Cortex-A9 or A57 here) |
