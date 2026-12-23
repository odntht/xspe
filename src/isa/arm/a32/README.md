<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# AArch32: A32, T32 and T16

A 32-bit program of a Switch's Cortex-A57 runs AArch32 at EL0, and a PS
Vita's program the ARMv7-A of its Cortex-A9 at PL0. The ARM7DI/ARM60
(ARMv3), ARM7TDMI (ARMv4T), ARM946E-S (ARMv5TE), ARM926EJ-S (ARMv5TEJ) and
ARM11 MPCore (ARMv6K) are models of the same description (`a57`, `a9`,
`a9sys`, `arm7di`, `arm7tdmi`, `arm946e`, `arm926ej`, `arm11`, plus the
Android host floors `v5te`, `v7a`, `v7aneon`), a build's in the list
`XSPE_A32_MODELS` (cmake/models.cmake; the old `XSPE_A32_MODEL` is read as
its first). The
description is made as [docs/a32-from-sail.md](../../../../docs/a32-from-sail.md)
says: the encodings come from the decode clauses of sail-arm's
`instrs32.sail` (Armv9.4-A, BSD-3-Clause-Clear), and the semantics are
written by hand in the normalized vocabulary (docs/norm.md) from the stubs.
The three instruction sets share one state and the Sail's execute
functions; each encoding adds its decode.

A build may hold two models (a machine with two AArch32 CPUs). Each
instruction is then defined once per model and its body expanded for that
model (`model-case`, `feature-case`, and the macros that read the model
through their `&environment`: `a32-has-in`); each model has its executors,
decoders and step. The list's order decides the names: the first model
keeps the ISAs `a32`, `t32`, `t16` and the functions `a32-execute`,
`arm-step` ...; a later model gets `a32-<model>` ... and `arm-step-<model>`,
reached as `(arm-step-of <model> cpu)`. So a machine lists first the model
whose names the other areas use (the recompiler, the tests). Code outside an
instruction that reads the model is written once with `defun-each-model`
(`state.lisp`) and exists for each: CP15, and the entries of an exception,
an interrupt and a reset, which a machine reaches as
`arm-take-exception-of` and `arm-reset-of`. The FP helpers are the first
model's: a second model shares them.

| File | Contents |
|---|---|
| `model/a57.lisp`, `model/a9.lisp` | the CPU models, one or more per build: `defmodel` of the ISAs `a32`, `t32`, `t16` with their features (`:armv8`, `:vfpv4`, `:idiv`, `:crc32`, `:crypto`, `:generic-timer`: the a57 has them, the a9 none; both have every feature of arch.lisp); docs/a32-from-sail.md, "The models" |
| `model/arm7di.lisp`, `model/arm7tdmi.lisp`, `model/arm946e.lisp`, `model/arm926ej.lisp`, `model/arm11.lisp` | ARM7DI/ARM60 (ARMv3, A32 only, no Thumb/MULL/halfword loads), ARM7TDMI (ARMv4T), ARM946E-S (ARMv5TE), ARM926EJ-S (ARMv5TEJ, BXJ, ARMv5 MMU CP15) and ARM11 MPCore (ARMv6K, VFPv2-D16): fewer of arch.lisp's features, and `:bl-halves` on ARMv4T-ARMv6K |
| `arch.lisp` | the architecture version each encoding needs (`:armv3m`, `:armv4`, `:armv4t`, `:armv5t`, `:armv5te`, `:jazelle`, `:armv6`, `:armv6k`, `:thumb2`, `:armv7`, `:vfp`, `:vfpv3`, `:fp16`, `:neon`), which `defa32`, `deft32`, `deft16` add to the encoding's features |
| `mode.lisp` | the privileged state (`:privileged`): the modes, the banked registers (the file holds the current mode's view, `bank` the others'), the SPSRs, exception entry (`arm-enter-exception`, `arm-take-exception`), the IRQ and FIQ lines (`arm-take-interrupt`, which the step calls), exception return, reset |
| `cp15.lisp` | CP15 of a model with `:cp15`: the arm946e's (control, protection regions, TCM regions, wait for interrupt), the arm926ej's (MIDR #x41069265, control, ARMv5 MMU registers, DCache test-and-clean, TLB ops, TCM regions, wait for interrupt), the arm11's and the a9sys's, as an array of registers; MRC and MCR reach it; the machine's hook `arm-cp15-written` |
| `priv.lisp` | the privileged instructions the Sail's roots leave out: LDM (exception return), LDM and STM (User registers), SRS, RFE, CPS (A32, T16), SETEND (LE; BE refused) |
| `state.lisp` | `defisa a32`, `t32`, `t16` on one state `arm`; `defregs` (`gpr`, R0-R15, 15 the pc place; `cpsr` with N Z C V Q, GE, IT, E, T as `thumb`, M; `d`, D0-D31; `fpscr` with its fields; `tpidrurw`, `tpidruro`), `defexceptions`, `defcontrol` (variable length), `defmem` (little-endian); `r` (R15 the pc + 8 or + 4), the pc writes (`branch-write-pc`, `bx-write-pc`, `alu-write-pc`, `load-write-pc`), ITSTATE, `condition-holds`, the flags of a sum and of a logical result; `dreg`, `sreg` (S0-S31 as halves of D0-D15); the exclusive monitor's slots and `arm-clear-exclusive` |
| `defa.lisp` | `defa32enc` (a generated encoding), `defa32`, `deft32`, `deft16`: an encoding's body under its condition (A32's cond, Thumb's IT block) |
| `gen/enc.lisp` | 1020 encodings (477 A32, 462 T32, 81 T16), one for each root of `tools/sailscaf/a32.roots`, from `tools/sailscaf --arm32` |
| `gen/stubs.lisp` | not loaded: each encoding's decode and execute functions as comments, the Sail primitives they reach with their forms, and a `(todo)` body |
| `shift.lisp` | the Sail's `DecodeImmShift`, `Shift_C` (`shift-value`, `shift-carry`), `A32ExpandImm(_C)`, `T32ExpandImm(_C)` |
| `int.lisp` | the data processing: ADD, ADC, SUB, SBC, RSB, RSC, CMP, CMN, AND, EOR, ORR, ORN, BIC, MOV, MVN, TST, TEQ (immediate, register, register-shifted register), ADD and SUB (SP), ADR, MOVW, MOVT; A32's encodings |
| `mul.lisp` | MUL, MLA, MLS, UMULL, UMLAL, SMULL, SMLAL, UMAAL, the halfword multiplies (SMLA<x><y>, SMUL<x><y>, SMLAL<x><y>, SMLAW<y>, SMULW<y>), the dual ones (SMLAD, SMLSD, SMUAD, SMUSD, SMLALD, SMLSLD), SMMLA, SMMLS, SMMUL, SDIV, UDIV; A32's encodings |
| `ldst.lisp` | LDR, LDRB, LDRH, LDRSB, LDRSH, STR, STRB, STRH (immediate, literal, register), LDRD, STRD, and the unprivileged forms (LDRT ... STRHT); A32's encodings |
| `ldm.lisp` | LDM, LDMIB, LDMDA, LDMDB, STM, STMIB, STMDA, STMDB (PUSH and POP are these); A32's encodings |
| `branch.lisp` | B, BL, BLX (immediate, register), BX; A32's encodings |
| `sys.lisp` | MRS and MSR (the APSR), the hints (NOP, YIELD, WFE, WFI, SEV, SEVL, PLD, PLI), SVC, BKPT, UDF; A32's encodings |
| `sat.lisp` | SSAT, USAT, SSAT16, USAT16, QADD, QSUB, QDADD, QDSUB; the 36 parallel adds and subtracts (S, Q, SH, U, UQ, UH of ADD16, ASX, SAX, SUB16, ADD8, SUB8); SEL, USAD8, USADA8, PKHBT, PKHTB; A32's encodings |
| `ext.lisp` | SXTB, SXTH, UXTB, UXTH, their A forms and 16 forms, CLZ, RBIT, REV, REV16, REVSH, BFC, BFI, SBFX, UBFX; A32's encodings |
| `thumb-int.lisp` | T32's and T16's data processing: their decode on int.lisp's execute functions (T16's flags outside an IT block only, the high registers, the shifts) |
| `thumb-media.lisp` | T32's and T16's multiplies, saturation, parallel arithmetic, extends, bit fields, status register moves, hints, SVC, BKPT, UDF |
| `thumb-ldst.lisp` | T32's and T16's loads and stores of one, two and several registers, PUSH and POP |
| `thumb-branch.lisp` | T32's and T16's B, BL, BLX, BX, CBZ, CBNZ, TBB, TBH, and IT |
| `sync.lisp` | LDREX, STREX, their B, H, D forms, CLREX and the exclusive monitor; LDA, STL, LDAEX, STLEX (`:armv8`); DMB, DSB, ISB; MRC, MCR, MRRC, MCRR to CP15's EL0 registers (TPIDRURW, TPIDRURO, the CP15 barriers, the generic timer's CNTFRQ, CNTPCT, CNTVCT under `:generic-timer`; A32 and T32 |
| `armfp.lisp` | Arm's FP rules around the core's IEEE primitives (docs/float.md), as functions of an FPSCR value: FPProcessNaNs (and the fused multiply-add's order), flush to zero on input (IDC) and output (UFC, tininess before rounding), the cumulative flags, FPToFixed, FixedToFP, FPConvert (f16 with AHP, f32, f64, FPConvertNaN), FPRoundInt, FPMax/Min(Num), FPCompare, FPRecipEstimate and FPRSqrtEstimate (tables made at transpile time), FPRecipStep and FPRSqrtStep (ARMv7's, rounded product) or their fused ARMv8 forms; the standard FPSCR value of Advanced SIMD; state-free but for the flags, for A64's FP to share |
| `vfp.lisp` | the VFP's data processing: VADD, VSUB, VMUL, VDIV, VMLA, VMLS, VNMLA, VNMLS, VNMUL, VFMA, VFMS, VFNMA, VFNMS (`:vfpv4`), VABS, VNEG, VSQRT, VMOV (register, immediate), VCMP, VCMPE, VCVT (f32-f64, integer, fixed point, VCVTR), VCVTB, VCVTT (f64 forms `:armv8`), VRINT*, VCVTA/N/P/M, VMAXNM, VMINNM, VSEL (`:armv8`); A32 and T32 |
| `vfpldst.lisp` | VLDR, VSTR, VLDM, VSTM (VPUSH, VPOP), the VMOVs between core registers and S, D and scalars, VMRS (APSR_nzcv too), VMSR; A32 and T32 |
| `neon.lisp` | the Advanced SIMD vocabulary: elements as LSB-0 lanes of 64-bit D values (`el`, `lanes`, `lanes128`), `neon-sized` (ESIZE per size field value), a Q register as two D read whole (`qreg`), `satq` with FPSCR.QC, `neon-map3`, `neon-map2`; VEXT (`vext-op`), which the encodings whose size 11 is VEXT's run |
| `neon-int.lisp` | Advanced SIMD integer: the three-register forms (VADD ... VQRDMULH, VMUL.P8), long, wide and narrow (VADDL ... VQDMULL, VMULL.P64 `:crypto`), by scalar (integer long and doubling), two-register (VPADDL, VPADAL, VCLS, VCLZ, VCNT, VMVN, VQABS, VQNEG, VMOVN, VQMOVN, VQMOVUN, VSHLL by the size) |
| `neon-sh.lisp` | Advanced SIMD shifts by immediate (VSHR ... VQRSHRUN, VSHLL, VMOVL) and by register (VSHL, VRSHL, VQSHL, VQRSHL) |
| `neon-fp.lisp` | Advanced SIMD floating point under the standard FPSCR value: arithmetic, compares, VRECPE, VRSQRTE, VRECPS, VRSQRTS, conversions (integer, fixed point, f16), the F-bit encodings whole (VABS, VNEG, compares with zero, VMUL and VMLA by scalar), VFMA (`:vfpv4`), VMAXNM, VRINT*, VCVTA/N/P/M (`:armv8`) |
| `neon-mem.lisp` | VLD1-VLD4, VST1-VST4: multiple structures, one lane, all lanes |
| `neon-perm.lisp` | VDUP, VTBL, VTBX, VZIP, VUZP, VTRN, VSWP, VREV16/32/64, the immediates VMOV, VMVN, VORR, VBIC |
| `crypto.lisp` | CRC32, CRC32C (`:crc32`); AESE, AESD, AESMC, AESIMC, SHA1*, SHA256* (`:crypto`) |
| `exec.lisp` | the executors and decoders of the three sets, A32's unconditional space decoded apart (`a32-uncond-execute`, `a32-uncond-decode`: a cond 1111 word among the encodings that fix bits 31-28), the step (A32 or Thumb by CPSR.T, the IT block's advance) and the run loop |

Tests (`tests/isa/a32`): `a32_sem` runs words that `llvm-mc` encoded (an
encoder independent of the Sail) through the step, on values worked out
from the Arm ARM's rules, with each group's edge cases; `a32_prog` and
`lower_a32` run a program evaluated and lowered to C, with the same
output. `a32_sync`, `a32_vfp`, `a32_neonint`, `a32_neonfp` and
`a32_neonmem` (tdefs.lisp and sync.lisp, vfp.lisp, neonint.lisp,
neonfp.lisp, neonmem.lisp) do the same for the later groups;
`a32_a9` checks the a9 model's differences, `a32_v3` and `lower_a32_v3` the
arm7di's (ARMv3: A32 only, ARMv3M/v4/v4T/v5/Thumb/CP15 UNDEFINED, MOV pc
not setting T, MUL/MLA/SWP/modes/exceptions), `a32_v4t` the arm7tdmi's
(ARMv4T: the UNDEFINED ARMv5 words, LDR's rotation, the load of the pc,
LDM's write-back, the store of R15, SWP, the modes, banks, exceptions,
the IRQ and FIQ lines, the exception returns, Thumb's BL halves),
`a32_v5` the arm946e's (the DSP additions, BLX, the interworking load of
the pc, LDM's ARMv5 write-back, CP15 and its hook, the wait for
interrupt, Thumb's BLX halves), `a32_v5tej` and `lower_a32_v5tej` the
arm926ej's (ARMv5TEJ: DSP, CLZ, BLX, LDRD, BXJ fallback, CP15 MIDR
#x41069265 and MMU registers, DCache test-and-clean, Thumb-1), and `a32_v6`
the arm11's (the media instructions, the exclusives of each size, CPS,
SRS, RFE, SETEND, WFI, CP15's thread ID registers in User mode, VFPv2 with
D16-D31 UNDEFINED). All but `a32_a9`, `a32_v3*`, `a32_v4t`, `a32_v5*` and
`a32_v6` pin the a57 model. The semantics have no independent check: this
host has no qemu-arm.

## The privileged state, for a machine

A model with `:privileged` (arm7tdmi, arm946e, arm11) runs every mode
(mode.lisp). The a9 and a57 models do not: their state has none of the
slots below, and their code is the same as before. A machine uses:

| Name | What |
|---|---|
| `(setf (arm-irq-line cpu) 1)`, `(setf (arm-fiq-line cpu) 1)` | the IRQ and FIQ inputs, 0 or 1, which the machine drives (level: it sets 0 when the device's request ends). The step takes FIQ, then IRQ, before the next instruction where CPSR.F or CPSR.I is 0 |
| `(arm-take-interrupt cpu)` | the same check, for a run loop that does not step (a recompiled block's end): 1 when it entered one |
| `(arm-mode cpu)` | CPSR.M: `+mode-usr+` #x10, `+mode-fiq+`, `+mode-irq+`, `+mode-svc+`, `+mode-abt+`, `+mode-und+`, `+mode-sys+` #x1F |
| `(arm-cpsr cpu)`, `(arm-write-cpsr cpu value)` | read the CPSR; write it whole, the new mode's registers banked in (never `setf` M directly) |
| `(arm-spsr-of cpu)`, `(arm-set-spsr-of cpu v)` | the current mode's SPSR |
| `(arm-user-r cpu n)`, `(arm-set-user-r cpu n v)`, `(arm-mode-r13 cpu mode)`, `(arm-set-mode-r13 cpu mode v)` | a register of another bank (a machine sets each mode's stack so) |
| `(setf (arm-vbase cpu) #xFFFF0000)` | the vector base: 0 or the high vectors; CP15's V bit writes it on the arm946e and arm11 (cp15.lisp): a machine whose reset value of V is 1 (the ARM946E-S's VINITHI input) writes `+cp15-control+` and `arm-vbase` before `arm-reset` |
| `(arm-reset cpu)` | the reset: Supervisor mode, A32, I and F set, the pc at `arm-vbase` |
| `(arm-take-exception cpu)` | after a step that raised (`arm-exc` not 0): enter its exception (`:illegal` undefined, `:syscall` SWI, `:breakpoint` prefetch abort, `:alignment` data abort) -> 1; 0 for `:unpredictable`, the machine's choice. An HLE machine handles `:syscall` itself instead, and clears `arm-exc` |
| `(arm-handle-exception cpu (:swi dispatcher :vectors t) fault...)` | after a step, deliver SVC to an optional immediate dispatcher and resume at `arm-npc`. Remaining exceptions go to the guest vectors by default, with the fault body for unhandled cases. `define-arm-swi-hooks` supplies AAPCS32 register and stack bindings for the shared SWI hook table. |
| `(arm-halted cpu)` | 1 while waiting for an interrupt (WFI, CP15's c7, c0, 4): the step runs nothing until the IRQ or FIQ line is 1, which clears it, masked or not. A machine's halt register sets it too |
| `(defun arm-cp15-written (cpu key value) ...)` | the CP15 hook (`:cp15` models): the ISA calls it after each MCR that writes a register and after a wait for interrupt, KEY opc1:crn:crm:opc2 as #xOCMP (#x0100 control, #x0910 the DTCM region, #x0911 the ITCM region, #x06M0 protection region M, #x0704 or #x0782 wait for interrupt). The default does nothing; the machine area, loaded after the ISA, redefines it |
| `(setf (aref (arm-cp15 cpu) +cp15-mpidr+) n)` | the arm11's CPU ID register (c0, c0, 5), which only the machine writes: the core's number in bits 1-0 (and bit 31, the multiprocessor format) |
| `(arm-tpidrurw cpu)`, `(arm-tpidruro cpu)`, `(aref (arm-cp15 cpu) +cp15-tpidrprw+)` | the arm11's thread ID registers (c13, c0, 2-4): User mode reads and writes TPIDRURW, reads TPIDRURO |
| `(aref (arm-cp15 cpu) +cp15-dtcm+)`, `(arm-tcm-base reg)`, `(arm-tcm-size reg)` | the arm946e's CP15 values the machine reads: `+cp15-control+` (bit 16 DTCM enable, 18 ITCM enable, 13 V), `+cp15-dtcm+`, `+cp15-itcm+`, `+cp15-region+` + n (n 0-7), ...; a TCM region's base (bits 31-12) and size (512 << bits 5-1) |
| `(arm-enter-exception cpu vector link)` | enter VECTOR (`+vec-reset+` #x00, `+vec-undef+` #x04, `+vec-svc+` #x08, `+vec-pabt+` #x0C, `+vec-dabt+` #x10, `+vec-irq+` #x18, `+vec-fiq+` #x1C) with LINK in its R14: a data abort a device gives |

## Candidates: helpers with no core form

| Helper | Meaning |
|---|---|
| `shift-value`, `shift-carry` | the Sail's `Shift_C`, a value and its carry: the core has no form of two results, so a body takes the one it needs |
| `sat-signed`, `sat-unsigned` | saturation to a width the encoding gives (SSAT, USAT): the core's `sats` and `satu` take a constant width |
| `bfx-op`'s sign extension | `sext` of a width known only at run time (SBFX), as A64's |
| `half` | a 16-bit half of a register read signed, the top one by a bit of the encoding |
| `satq`, `qadd`, `qacc`, `qshl` | SatQ with FPSCR.QC; a 64-bit saturating add, subtract or left shift tested without the 65-bit or wider intermediate |
| `pmul8`, `clmul64-lo`, `clmul64-hi` | the carry-less (polynomial) products of VMULL.P8 and VMULL.P64 (A64's PMULL need, docs/a64-from-sail.md) |
| `neon-sized`, `shift-sized` | a body once per element size, ESIZE a constant in it: the core's `sext`, `sats` and lanes take constant widths |
| `fp-*` (armfp.lisp) | Arm's FP rules around the IEEE primitives; A64's FP needs the same (FPCR, FPSR) |

The parts of the architecture that the description does not have yet are
in docs/a32-from-sail.md ("What has no form yet").
