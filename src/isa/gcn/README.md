# src/isa/gcn: AMD GCN (gfx7)

Package `ISA.GCN`. The shader ISA of the PS4's GPU (Liverpool: Graphics
Core Next, Sea Islands / gfx7), a guest of the PS4 (`XSPE_GUESTS x86 gcn`).
Its formats and opcodes are not written by hand: `tools/gcngen` (C99, run
only with `-DXSPE_REGEN=ON`) reads chapter 13, "Microcode Formats", of AMD's
*Sea Islands Series Instruction Set Architecture* Reference Guide,
Revision 1.3, December 2013 [AMDCI] (pinned in `cpmfile.json` as
`amd-gcn-ci-isa`, SHA-512) and writes `gen/`, which is committed.

| File | What |
|---|---|
| `defgcn.lisp` | `defgcnformat`, `defgcnop`, their registry, `gcn-field` |
| `gen/enc.lisp` | 18 formats (SOP2 SOPK SOP1 SOPC SOPP SMRD VOP2 VOP1 VOPC VOP3a VOP3b VINTRP DS MUBUF MTBUF MIMG EXP FLAT): fields and ENCODING; 790 opcodes with the guide's description (generated) |
| `gen/unread.lisp` | `*gcn-unread*`: what is not read, with why (generated) |
| `sem.lisp` | `defgcnsem` / `defgcnsem-hand`, lane and wave/memory/DS/image/interp primitives, and the hand-written semantics of the 608 opcodes `gen/sem.lisp` does not have |
| `fpmode.lisp` | GCN's float mode declared (`src/core/fmode.lisp`): the canonical NaN `:nan-rule :default`, `:default-nan :core` |
| `gen/sem.lisp` | 271 opcodes' semantics read from the guide's descriptions by `tools/gcngen/sem.c` (generated) |
| `decode.lisp` | `gcn-decode`, `gcn-insn-size`, `gcn-say-op`: formats by their ENCODING, the widest first |

Regenerate: `cmake -S . -B build -DXSPE_REGEN=ON && cmake --build build
--target gcn-regen`; the test `gcn_regen` (REGEN mode) requires identical
files. gcngen checks every format: fields that overlap, bits no field has
(printed as reserved in `enc.lisp`), an ENCODING without its value.

## Errata

Mended in `tools/gcngen/gcngen.c` (`k_errata`, `k_missing`), each found by
the checks above.

| # | Format | The table says | Meant | Found by |
|---|---|---|---|---|
| G-1 | SMRD | OP [26:21] | [26:22] (5 bits) | overlaps SDST [21:15] |
| G-2 | VOP3a, VOP3b | SRC0 [39:32] | [40:32] (its enum(9)) | overlaps SRC1 |
| G-3 | MUBUF | OP [15:8] | [24:18] | overlaps OFFSET and the flags |
| G-4 | VOP3a, VOP3b | SRC1 [48:40], SRC2 [57:49], OMOD [59:58], NEG [63:60] | [49:41], [58:50], [60:59], [63:61] | overlaps (one bit low) |
| G-5 | DS | no DATA1 row | DATA1 [55:48] | bits 48-55 no field's |
| G-6 | VOP2, MTBUF | no ENCODING row / no 'Must be' | bit 31 = 0; [31:26] = 111010 | no ENCODING |

The VOPC compares (and VOP3's copies, 0..255) are read from the families'
table (`V_CMP_{OP16}_F32 0x00 ...`) and the OP16/OP8 tables: 196 opcodes
each (`add_family`). Semantics errata (`tools/gcngen/sem.c`, `k_sem_errata`; "hand" is a body of `sem.lisp`).
Chapter 12 describes most ALU opcodes a second time, and where chapter 13's table (which gcngen reads) differs
from it, chapter 12 and the tables of chapters 5 and 6 agree with each other and with the RDNA 1 guide
[RDNA1ISA]:

| # | Opcode | The guide says | Read as |
|---|---|---|---|
| G-7 | s_mov_b64 | `D/u = S0.u` | `D.u = S0.u` |
| G-8 | s_ashr_i32/i64 | `signtext(S0.i)` | an arithmetic shift of S0.i |
| G-9 | v_ldexp_f32 | `D.d = pow(S0.f, S1.i)` | ldexp, as chapter 12 says |
| G-10 | v_madmk_f32 | (as the VOP2 table) | `S0.f * K + S1.f` |
| G-11 | v_sin/cos_f32 | `sin(S0.f)` | `sin(S0.f * 2pi)` (chapter 12: input in revolutions) |
| G-12 | v_floor/ceil/trunc_f32 | an implementation in statements | floor, ceil, trunc |
| G-13 | s_cmpk_* | a parenthesis left open | closed |
| G-14 | v_bfe_i32, s_bfe_i32 | the field not sign-extended | chapter 12's three cases (hand) |
| G-15 | s_cmpk_le_u32 | `D.u = SCC = (D.u <= SIMM16)` | `SCC = (D.u <= SIMM16)`, no D write |
| G-16 | s_absdiff_i32 | `abs(S0.i >> S1.i)` | `abs(S0.i - S1.i)` (12.1, table 5.2) |
| G-17 | s_cmpk_gt_i32 | `D.i != signext(SIMM16)` | `D.i > signext(SIMM16)` (12.2) |
| G-18 | v_mul_legacy_f32, v_mac_legacy_f32, v_mad_legacy_f32 | the formula, then "DX9 rules, 0.0*x = 0.0" | the zero rule in the formula |
| G-19 | v_min_legacy_f32, v_max_legacy_f32 | `min(...)`, "DX9 rules for NaN" | 12.7's If: S1 when either is a NaN |
| G-20 | v_med3_f32 | `median(...)` | 12.10's code: with a NaN, the minimum of the three |
| G-21 | v_mad_i32_i24, v_mad_u32_u24 | `S0 * S1 + S2` | `S0[23:0] * S1[23:0] + S2` (12.10) |
| G-22 | v_fma_f32 | `S0.f * S1.f + S2.f`, as v_mad_f32 | one rounding (12.10: fused) |
| G-23 | v_rsq_legacy_f32 | `1.0 / sqrt(S0.f)` | +0 for +-0 (12.8; hand) |
| G-24 | v_div_fixup_f32 | 12.10's code takes the sign of S0, the quotient | of S2, the numerator ([RDNA1ISA] 12.12; hand) |

The reader refuses what it does not know (`unread.lisp`): a sentence after the formula (the clamps of v_rcp_clamp,
v_rsq_clamp, v_log_clamp and v_rcp_legacy, once dropped) and a pair {S0,S1} of whole operands (v_alignbit,
v_alignbyte, once read as two halves of 16 bits). "SCC = 1 if S0 is min" is the comparison that picks S0, 0 in a
tie ([RDNA1ISA] 12.1: SCC = (S0.i < S1.i)). Open: S_MULK_I32's SCC (12.2 and 13 say "SCC = overflow", table 5.2
and [RDNA1ISA] that it writes none; the body writes none), and what V_CVT_PK_U8_F32 and V_CVT_PKACCUM_U8_F32 make
of a value over 255 (12.10 says "flt32_to_uint(S0.f) & 0xff", [RDNA1ISA] "flt32_to_uint8(S0.f) & 0xff"; the
bodies saturate).

| # | Family | The table says | Read as |
|---|---|---|---|
| (U) | v_cmp_u_* | `!isNaN(S0) \|\| !isNaN(S1)` | `isNaN(S0) \|\| isNaN(S1)` |

The test `gcn_bodies` holds the 464 ALU opcodes with exact results to `tests/isa/gcn/vectors.lisp`, which
`tests/isa/gcn/ref.py` prints, a second reading of the guides in Python that shares no code with the kit, and to
the 100 worked examples that [RDNA1ISA] prints for opcodes GCN has too.

All 879 unique opcodes in `gen/enc.lisp` have declarative semantics (271
generated in `gen/sem.lisp` and 608 hand-written in `sem.lisp`, including
64-bit integer and binary64 ALU/VOPC, packed conversions, SAD/QSAD/MQSAD,
wave/branch/fork control, SMRD, DS including `src2`/GWS, FLAT, MUBUF, MTBUF,
MIMG, and VINTRP). `gcn-alu-sem-p` separates single-lane ALU semantics for
the static SALU walker in `src/isel/guest-gcn.lisp`. `gcn-say-op` prints the
opcode's name (1182 strings: ctil's lowering of the PS4 machine takes them
since the arena fix 2bd14e9; before it printed a format and an opcode index).

## Not done yet, and the seams

* gfx10 (RDNA, the PS5 and the Xbox Series): `gcngen --family gfx10` is
  `tools/gcngen/gfx10.c`, which reads the RDNA 1 and RDNA 2 guides' opcode tables into
  `src/isa/rdna/gen/rdna1.lisp` and `rdna2.lisp` (`defrdnaenc`, src/isa/rdna/README.md).
* The Liverpool command processor (PM4) is its own ISA (to come:
  `src/isa/pm4`), writing the abstract graphics state (docs/gfx.md).
