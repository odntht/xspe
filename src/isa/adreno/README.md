# src/isa/adreno: Qualcomm Adreno GPUs (a6xx, a7xx, a8xx)

Package `ISA.ADRENO`. The GPUs of Snapdragon phones, described as the kit describes any GPU: the command
processor's packets and registers (what a command stream writes), and the shader ISA ir3. The first
target is the a6xx (the Poco M3's Adreno 610, model `a610`); the tables cover the a7xx and a8xx too (the
POCO F8's Adreno 830, model `a830`). The goal (scarletnx/xspe#574) is a GPU host with no Vulkan in
between: the kit writes the command streams and the shader words itself, and a resolute hands them to
the kernel's devices (msm DRM on Linux, KGSL on Android).

Nothing here is typed from a manual: Qualcomm publishes no register or shader documentation. The facts
come from Mesa's freedreno driver ([MESAFD], MIT), which describes both in XML; `tools/isagen/adreno.lisp` reads
the XML and writes `gen/`. Qualcomm's own kernel driver KGSL ([QCKGSL], GPL-2.0-only, facts only) is
the cross-check for registers and packets; it has no shader ISA.

| File | What |
|---|---|
| `package.lisp` | `ISA.ADRENO` |
| `model/a610.lisp`, `model/a830.lisp` | the models (core `defmodel`, role `:gpu`): `:chip` (the register database's variant, 6 or 8), `:isa-gen` (ir3's generation, 600 or 800), Mesa's device properties |
| `defregs.lisp` | `defadreno-enum`, `-bitset`, `-domain`, `-reg`, `-array`, their registry, and the lookups on the model's chip (`adreno-reg-spec`, `adreno-reg-fields`, `adreno-reg-name-at` ...); the run-time macros `adreno-reg`, `adreno-reg-value`, `adreno-field`, `adreno-enum-value` |
| `gen/regs.lisp` | the register database (generated): 183 enums, 101 bitsets, 78 domains (A6XX, the GPU's, and one per PM4 packet payload), 2147 registers, 184 arrays; each form with the chips it exists on |
| `defir3.lisp` | `defir3-enum`, `-expr`, `-root`, `-leaf`, their registry, the model's leaves (`ir3-type-leaves`), `ir3-overlaps`, `ir3-encode-ct`, `ir3-fields-ct` |
| `gen/ir3.lisp` | ir3 (generated): 37 roots, 313 leaves (265 instructions across the generations, 48 cases of field sub-encodings), each flattened: fixed bits, don't-care bits, fields, generations, the mnemonics its display templates print, override cases |
| `pm4.lisp` | the command processor's packet headers both ways: `adreno-pkt4` (register writes), `adreno-pkt7` (opcodes), their fields, `adreno-pkt-valid` (the parity bits), `adreno-op` / `adreno-op-name` by chip |
| `format.lisp` | the colour, texture and vertex formats: every `a6xx_format` value read from its name (the components' widths from bit 0 up and their kind; the codecs named as Vulkan's classes), under each `a3xx_color_swap`, as src/core/texfmt.lisp host formats, codes `#x1A000` + 1024 scaled + 256 swap + format; `adreno-format`, `adreno-vertex-format` (a register's fields to a code), `adreno-formats-not-described` (each value it leaves out, with why) |
| `host.lisp` | the a6xx as an abstract graphics host: `defa6xx` (a register's value as effects on the abstract graphics state, src/core/gfx/gfx.lisp), the reference command processor `a6xx-cp-run`; isel's search over its state groups is `src/isel/adreno.lisp` |
| `kmd.lisp` | the kernel's devices: msm DRM and KGSL's argument structs, ioctl numbers and steps, over the adreno resolute (below) |
| `ubwc.lisp` | UBWC's layout of a one-level colour buffer: the flag plane, then the colour plane (Mesa's fd6 rules, checked against gralloc on the POCO F8 Pro) |
| `present.lisp` | the raw present writer: the 2D engine's copy of a frame into a scanout buffer, linear or UBWC ("The raw present") |
| `alu.lisp` | ir3's ALU semantics: `defir3sem` (the value of each single-register cat2, cat3 and cat4 instruction a source describes, at each width, in the core vocabulary), `defir3cov` (the conversions, cat1), the source modifiers, `ir3-sem-form`, `ir3-alu-not-described`; and from them the ISA's DEFINSNs, one a leaf (`define-ir3-alu-insns`) |
| `ir3sem.lisp` | ir3's non-ALU instruction semantics: `defir3sem` for cat0 flow/predication/election/preamble, cat1 moves/swz/gat/sct/movmsk, cat2 interpolation (`bary.f`, `flat.b`), cat3 `wmm`/`wmm.accu`, cat5 texture/queries/derivatives/quad shuffles, cat6 global/local/private/constant/UAV memory, atomics, `shfl`, system IDs and ray intersection, cat7 barriers/caches/locks/alias; the instructions no source describes, refused by name with why (`defir3opnone`); `ir3-op-not-described` lists them, and stops where one has neither a body nor a reason |
| `ir3.lisp` | ir3's decoder for the model's generation (`ir3-decode`: core's decision tree over the leaves' fixed bits; `ir3-decode-type` for a field's sub-encoding), `ir3-say-op`, the encoder macro `ir3-encode` and `ir3-field`; the ISA `adreno` for the core: a fiber's state, its operands ("The instructions as DEFINSNs") |

## Generating the tables

`tools/isagen/adreno.lisp` (Lisp, run by ctil only with `-DXSPE_REGEN=ON`) reads Mesa's release tarball, which
`cpmfile.json` pins (`mesa`, 26.3.1, SHA-512), through its own XML reader:

* `src/freedreno/registers/adreno/a6xx.xml` and what it imports (rules-ng-ng): every enum, bitset,
  domain, register and array in the files' order, as `defadreno-*` forms. A form's `:chip (lo hi)` is the
  chips it exists on, from its `variants` and those of the elements around it (`A6XX-A7XX` is `(6 7)`,
  `A8XX-` is `(8 nil)`); the variants of another varset (the descriptors' `DESC_*`) stay as written.
* `src/freedreno/isa/ir3.xml` and what it imports (isaspec): every leaf bitset (one no other extends),
  its ancestors' patterns, fields and asserts merged into its own, its generations (isaspec's gpu id, 100
  times the chip's generation, as `ir3_shader.c` sets it), its override cases.

It reads data only (names, numbers, bit positions, the sources' type names); Mesa's display templates
and encoder maps (C for its compiler) and its documentation are not read. Every element and attribute
the two formats have is known to it: a new one stops it with the file, the line and the name. It
repeats the checks isaspec's `isa.py` makes (a bit defined twice, a leaf bit no pattern or field covers,
a pattern of the wrong length, a field of an unknown type or of a sub-bitset of another size) and the
register database's (an unknown type, a variant naming no chip, a field outside its register, a boolean
wider than a bit).

Regenerate: `cmake -S . -B build -DXSPE_REGEN=ON && cmake --build build --target adreno-regen`; the
test `adreno_regen` (REGEN mode) requires identical files.

## Errata

What Mesa's XML says that a reader must not take as it stands, each found by a check above:

| # | Where | What | Here |
|---|---|---|---|
| M-1 | `ir3-cat6.xml` | `ldl`, `ldp`, `ldlw`, `stl`, `stp`, `stlw` (gen 300 and up) and `ldib.b`, `stib.b` (gen 600 and up) fix bits that some words satisfy for both: 9 pairs on a6xx, 10 on a7xx (with `ray_intersection`) | listed by `adreno_tables_*`; isaspec's decoder refuses such a word ("bitset conflict"; ir3-disasm prints "no match: c060000000e18001" for ldl's and ldib.b's), and so does this one (`-2`). Mesa's reference decodes of real shaders never hit one |
| M-2 | `ir3-cat1.xml` | on a8xx, `mova-r-immed` and `mova-r-gpr` (gen 800) are `mov-immed`, `mov-gpr`, `movs-*`, `mov-rel*` with DST a0.x and DST_REL fixed: 6 more pairs | as M-1 |
| M-3 | `adreno_pm4.xml` | `INDEX_SIZE_INVALID` (`pc_di_index_size`) has no value: `rnn.c` keeps it without one, `gen_header.py` gives it 0 | `nil`; `adreno-enum-value-of` refuses it (`adreno_refuse_enum`) |
| M-4 | `a6xx.xml` | fields typed `a3xx_regid`, which no file defines | a builtin type, as `gen_header.py` has it |
| M-5 | `a6xx.xml` | the debug controller's DBGC_* registers (for every chip up to a7xx) are at 635h-665h; Qualcomm's KGSL puts them at 640h-69Eh (`a6xx_reg.h`, `gen7_reg.h`): 5 differ on a6xx, 10 on a7xx | kept as Mesa has them (no description here uses them); which is right is a device's read |
| M-6 | `nir_opcodes.py` | `imadsh_mix16`'s constant expression multiplies two values each shifted up 16 bits in 32-bit arithmetic: the product is always 0 there, and the fold gives the third operand alone (733 of the judge's 1129 folds differ from the instruction) | `madsh.m16` is what `emit_alu` writes in its place for the scalar ALU: the low half of the first source times the high half of the second, shifted up 16, plus the third (`ir3_nir_imul.py`'s 32-bit product is then the product, `adreno_alu_*`) |

Qualcomm's KGSL ([QCKGSL]) checks the register offsets wherever both name a register (its
`A6XX_`, `GEN7_` and `GEN8_` defines against the database on chips 6, 7 and 8; the script and its
output are in the task's notes, not in the tree, as KGSL is GPL-2.0-only): 322 of 327 agree on a6xx,
255 of 265 on a7xx, 435 of 435 on a8xx; the others are M-5. Its packet headers agree with
`pm4.lisp`'s (the same layout and parity; its decoder reads 19 bits of a PKT4's register, as Mesa's).

## Decoding and encoding

A word is the leaf whose fixed bits it has (isaspec's rule); a word that two leaves' fixed bits accept
(M-1, M-2) is refused, `-2`, as isaspec refuses it. Which override case of the leaf the word is in is
its expressions' business: `ir3-eval` reads isaspec's expressions (C's operators over the fields and
derived fields, `ISA_GPU_ID()`, the parameters a sub-encoding's field passes), and `ir3-case-of` picks,
at each level of the leaf's chain, the first case that holds; its fields and asserts replace the default
case's on their bits, and a narrower field there leaves the rest unread (a 16-bit immediate in a 32-bit
field). `ir3-reencode` writes a word back from that reading. The run-time decoder names the leaf; the
case reading is compile-time so far (the semantics will need it at run time).

Mesa's own decoders judge all of it (REGEN mode):

* its reference decodes (`src/freedreno/tests/reference/*.log`: cffdump on command streams recorded on
  an a630 and an a640, two on an a840; the ir3 disassembler's text for every shader word): every shader
  word is decoded to the instruction whose name or display mnemonic Mesa printed and written back to
  itself; every register cffdump named (rnndec's rules: the first register or array element in the
  database's order, `NAME_HI` or `NAME+0x1` for a 64-bit register's second dword, `ARRAY[i]+off` where no
  member is, the offset in hex where nothing is), every opcode and every packet header is read the same,
  and every value a PKT4 writes is printed by `adreno-format-reg` exactly as cffdump printed it (rnndec's
  rules: a bitset's set booleans by name and the other fields as `NAME = value`, enums by name, C's `%#x`,
  `%f` and `%lf` from the exact values, the bits no field has appended);
* its ir3-disasm, built from the same tarball (`-DXSPE_MESA_IR3_DISASM=`; Meson, `-Dtools=freedreno`,
  target `src/freedreno/isa/ir3-disasm`), on one word of every instruction of the model.

| | a610 (a630, a640 streams) | a830 (a840 streams) |
|---|---|---|
| shader words of real shaders | 4305, all agree | 2248, all agree |
| register names, opcodes, packet headers | 581, 236, 811, all agree | 97, 51, 147, all agree |
| register values (each PKT4's, decoded field by field as cffdump prints it) | 837, all agree | 142, all agree |
| ir3-disasm on every instruction | 218, all agree | 231, all agree |

## As a graphics host

`src/isa/vk` describes a Vulkan command by what it does to the abstract graphics state; here a register
value does it, the command processor's PKT4 writes being the host's instructions and a draw packet
reading what they left (the shape of src/isa/vk, mtl and dx12, one level lower: no API, the registers):

```lisp
(defa6xx "GRAS_SU_CNTL" (cull_front cull_back front_cw)
  ((raster cull-mode) (logior cull_front (ash cull_back 1)))
  ((raster front-face) (if (= front_cw 1) (gfx-code front-face clockwise) (gfx-code front-face counter-clockwise))))
```

Each clause is a place of the state and its new value, an expression over the register's fields
(integers, the core's arithmetic and logic, `if`, `(state PLACE)`: a place's value before the write);
declarative, so both directions read the same text.

The fields named are checked against the database on the model's chip (the a8xx has GRAS_SU_CNTL at
8209h, the a6xx at 8090h: one description serves both). The same description runs both ways:

* **guest to state**: `a6xx-cp-run` runs a command stream (PKT4 writes through `a6xx-apply`,
  `CP_DRAW_INDX_OFFSET`, `CP_NOP`; any other packet counted, a header that is no packet stopping the run)
  and leaves the abstract state, as src/isa/pm4 does for the PS4's GPU;
* **state to host**, what isel needs: `a6xx-solve-group` (`src/isel/adreno.lisp`) finds the values of
  every register that writes a state group at once, by SAT (`prove-same`: the group's constraints
  bit-blasted, a satisfying assignment of the registers' fields read from its counterexample), a
  `(state PLACE)` replaced by the expression of the group's register that writes it, so registers that
  read each other's places are solved together (the scissor's corner GRAS_SC_SCREEN_SCISSOR[0].TL and
  its extent, BR); the answer is run back through `a6xx-apply` and refused if it does not give the state.
  Liz's call (07/12): the search over a whole group, not one register at a time. The values are then
  judged by Mesa's cffdump: the planned stream (`planstream.lisp`) is written as an `.rd` file
  (`mkrd.c`), decoded, and every value must read, field by field, as the database says
  (`adreno_plan_*`: `RB_DEPTH_CNTL: { Z_TEST_ENABLE | Z_WRITE_ENABLE | ZFUNC = FUNC_LEQUAL }`).

Described so far, 125 registers in eleven state groups: cull mode and front face (GRAS_SU_CNTL), depth
test, write and compare (RB_DEPTH_CNTL), the stencil test and both faces' compare and operations
(RB_STENCIL_CNTL), scissor 0 (GRAS_SC_SCREEN_SCISSOR[0]), each colour target's blend (RB_MRT[i].CONTROL:
the enable, the write mask; BLEND_CONTROL: the factors and operations), memory (BASE, a 64-bit
register; PITCH; BUF_INFO's tile mode) and format (BUF_INFO's COLOR_FORMAT and COLOR_SWAP), each vertex
buffer (VFD_VERTEX_BUFFER[i]: BASE, SIZE, STRIDE), each attribute's binding, offset and format
(VFD_FETCH_INSTR[i].INSTR: IDX, OFFSET, FORMAT, SWAP, FLOAT), each binding's rate and divisor, the draw's
topology and index count (CP_DRAW_INDX_OFFSET). The database's compare functions and stencil operations are in the abstract
state's order; its blend factors, blend operations and primitive types map by name
(`*adreno-gfx-names*`), and a value the abstract state has no name for is counted, never guessed (a
colour enable that differs from the alpha enable is such a value).

### The attributes' rate

The abstract state keeps the rate (per vertex or per instance) and the divisor of a binding, as Vulkan
does; the a6xx keeps them in each attribute, as turnip writes them: VFD_FETCH_INSTR[i].INSTR's INSTANCED
for every attribute of an instanced binding, and the divisor in its STEP_RATE. So a clause's place may
name its element by an expression, here the attribute's IDX or the binding it read (`(vertex-binding
idx input-rate)`, `(vertex-binding (state (vertex-attribute i binding)) divisor)`): the command
processor writes that element, and counts an element past the group's 16. The group search wants the
value of every register that names the element (an attribute pointing at the binding must carry its
rate), and of one at least, unless the value is a fresh state's (per vertex, divisor 1); a rate no value
gives is refused naming all sixteen writers (`adreno_refuse_rate`). cffdump reads the planned values as
`{ IDX = 1 | OFFSET = 0 | INSTANCED | ... }` and `STEP_RATE: 2`.

### Formats

`format.lisp` reads every `a6xx_format` value from its name: `FMT6_10_10_10_2_UNORM` is X in bits 0..9,
Y 10..19, Z 20..29, W 30..31, all unorm; widths alike and whole bytes lie one per word
(`16_16_16_16_FLOAT`), the rest in one little-endian word. The swap's letters, read from the right, name
the channel of X, Y, Z and W (WZYX: RGBA; WXYZ: BGRA; XYZW: ABGR; ZYXW: ARGB). The exceptions are
Mesa's own facts: `1_5_5_5_UNORM` keeps W's one bit first (what fd6_texture_format samples linear
A1R5G5B5 through), A8 is an alpha alone, the depth formats put D in the low 24 bits. A vertex
attribute's integer format with FLOAT set reads its components as floats (USCALED, SSCALED: a second
reading, code + 1024). Not described, each with its reason in `adreno-formats-not-described`: the 16.16
fixed-point formats (the core has no such kind), L8_A8, the YUV and planar ones,
`Z24_UNORM_S8_UINT_AS_R8G8B8A8`, NONE.

Judged by Mesa (`adreno_fmtjudge_*`, REGEN mode): every row of fd6_format_table.c, for each use it has
(vertex, texture, colour target), against Gallium's layout of the same format (u_format.yaml): every
channel Gallium stores lies at the bits and has the kind of one of ours, ours lie on Gallium's channels,
and for the RGB formats each of r g b a reads the same bits. 465 uses judged on each model (390 plain,
313 of them channel by channel, 75 codecs), none disagree; the exceptions Mesa's code makes are applied
and counted (linear A1R5G5B5 and A1B5G5R5 sampled as 1_5_5_5, X24S8 under XYZW, the 5_5_5_1 colour
targets of tiled memory only).

## The ALU

`alu.lisp` says what an instruction computes, one `defir3sem` for each width it runs at (32: full
registers; 16: half registers):

```lisp
(defir3sem "add.f" (32 16) :float "fadd; fsub with (neg) on the second source"
  (ir3-fres ir3-fmt (ir3-sat) (fadd ir3-fmt :rne (ir3-fin ir3-fmt (ir3-s 0)) (ir3-fin ir3-fmt (ir3-s 1)))))
```

The body is the core vocabulary (docs/norm.md, docs/float.md's primitives on bit patterns) over the
instruction's own state: `(ir3-s i)`, a source as the instruction reads it, its modifier applied;
`(ir3-sat)`, the `(sat)` flag; `(ir3-cond)`, a compare's condition; `(ir3-round)`, a conversion's rounding;
`(ir3-sign)` and `(ir3-pack)`, a dot product's SRC_SIGN and SRC_PACK.
`ir3-sem-form` gives the value form with those replaced, for a cover or a test.

Qualcomm documents none of it. The facts are Mesa's ir3 compiler's ([MESAFD]): `emit_alu` and `create_cov`
(`ir3_compiler_nir.c`) turn each NIR operation into the instruction that computes it, so the instruction's
value on those operands is the operation's; the string of each `defir3sem` names it. With them:

| Fact | From | Here |
|---|---|---|
| which sources take which modifier | `ir3_cat2_absneg`, `ir3_cat3_absneg` (`ir3.c`) | a cat2 float instruction's sources `(abs)` and `(neg)` as floats; `absneg.s`'s as integers; a bitwise one's `(not)`; the integer adds, compares, minima and multiplies none; cat3's `mad.f` `(neg)`; `sad`'s second source `(neg)` as an integer. A modifier a source does not take is refused (`adreno_refuse_mod`) |
| what a modifier does | `ir3_evaluate_src_mods` (`ir3_shader.c`) | abs before neg; the float ones change the sign bit alone ("source modifiers don't flush", a NaN keeps its bits); the integer ones wrap at the width |
| the width | the leaf's `FULL` (gen/ir3.lisp); `cat3_half_opc`, `cat4_half_opc` (`ir3.h`) | a bit of the word for cat2, cat4 and `shrm` and its kin; fixed by the leaf for cat3's pairs (`mad.f32` and `mad.f16`, `sel.b32` and `sel.b16`, `sad.s32` and `sad.s16`); `rsq`, `log2` and `exp2` at 16 bits are `hrsq`, `hlog2`, `hexp2`. A semantics at a width the encoding has not is refused (`adreno_refuse_width`) |
| denormals | `ir3_shader.c` ("float ALU input and outputs flush"), `tu_device.cc` | `ir3-fin`, `ir3-fout`: a float instruction reads a denormal as a zero of its sign and writes one as such; 32-bit ones on every chip, 16-bit ones by the model's `:f16-denormals` (flushed up to the a7xx, kept from the a8xx on). A select and a modifier do not flush |
| `(sat)` | `is_sat_compatible` (`instr-a3xx.h`); `emit_alu`'s fsat, uadd_sat, iadd_sat | on a cat2 or cat3 float result, the clamp to [0, 1] (a NaN and -0 give +0); on `add.u`, `sub.u` the unsigned range and on `add.s`, `sub.s` the signed one, the only thing the pairs differ in; "doesn't work on cat4" |
| multiply-add is not fused | `emit_alu` ("at least on a6xx+ mad is unfused") | `mad.f32`, `mad.f16`: the product rounded and flushed, then the sum |
| 24-bit multiplies | `ir3_cf.c` ("always return 32b result regardless of its sources size", "mad.x24 doesn't work with 16-bit in/out") | `mul.s24`, `mul.u24`, `mad.s24` at 32 bits; `mul.s24` at 16 only as `emit_alu` uses it, the product's low 16 bits |
| shift amounts | `resize_shift_amount` | the second source's low bits, as many as index the width |
| a count of no bit | `nir_opt_algebraic.py`'s ufind_msb, `emit_alu`'s find_lsb | `clz.b` of 0 is -1 |
| the bit count | `emit_alu` ("16b at a time on a5xx+a6xx") | `cbits.b` at 16 bits only |
| a conversion's rounding | `create_cov` (`ROUND_ZERO` left for f2f16_rtz, `ROUND_EVEN` set for f2f16_rtne and under SPIR-V's RTE) | `(ir3-round)` 0 toward zero, 1 to nearest even; 2 and 3 by the enum's names |
| the booleans | `ir3_compiler.c` (`bool_type` u16 from the a5xx on) | a compare gives 1 or 0; b2f and b2i are conversions from u16 |
| the 8-bit dot products | `emit_alu_dot_4x8_as_dp4acc`, `_as_dp2acc` | `dp4acc`: four products of the first two sources' bytes added to the third; SRC_SIGN reads the first source's bytes unsigned or signed ("the LHS signedness attribute"). On a chip Mesa calls compliant (`has_compliant_dp4acc`, the model's `:dp4acc-compliant`: the a7xx gen 3 on) SRC_PACK reads the second's signed ("the RHS signedness attribute") and `(sat)` clamps the sum, unsigned bytes to the unsigned range; on the others "(sat) doesn't work in unsigned case" and Mesa writes no signed second source: `(undefined 32)` there. `dp2acc` (a6xx and a7xx): two of the four products, SRC_PACK the low or the high pair |

63 ALU instructions have a `defir3sem` in `alu.lisp` (104 semantics across their widths) and 30 conversions
between f16, f32, u16, u32, s16 and s32; `bary.f`, `flat.b`, `wmm` and `wmm.accu` are multi-register or
varying operations described in `ir3sem.lisp`, with the cat0, cat1, cat5, cat6 and cat7 ones (139 non-ALU:
202 of 249 across all generations). The other 47 are refused by name (`defir3none`, `defir3opnone`), in the
executor too: Mesa gives their name and encoding, its compiler builds none, and each reason says what no
source gives. A value read off the name is no semantics. The 8-bit types'
conversions (`create_cov`'s masks and double conversions) are not described (`adreno_refuse_cov`). A semantics
is the instruction's, whatever chip has it: Mesa's table gives the a610 (a6xx gen 1, low tier) no `sad`,
`dp2acc` or `dp4acc`.

### The instructions as DEFINSNs

`(defisa adreno ...)` in `ir3.lisp`: the state is one fiber (`gpr`, the group's `shared` file r48.x to r55.w, the
constants), and each cat2, cat3 and cat4 instruction and each mov is one DEFINSN on its leaf's bits. Nothing is
written twice: `define-ir3-alu-insns` takes the bits from `gen/ir3.lisp` and the value from `defir3sem` or
`defir3cov`, and `ir3exec.lisp` runs the DEFINSNs. What the word adds is in the body:

| Part of the word | What the body does | Said by |
|---|---|---|
| `FULL`, half registers | half component n is a half of full component n / 2 | `ir3_reg_file_offset` (`ir3.h`) |
| constants, immediates, the float table, `r<a0.x + n>` | each operand encoding read; a half float instruction narrows a 32-bit constant, within an ULP | `ir3-common.xml`, `ir3-cat3.xml`, `lower_immed` (`ir3_cp.c`), `ir3_flut` (`ir3.c`) |
| `REPEAT` and (r) | a source with (r) steps with the destination; with `REPEAT` 0 the bits are nops | `#cat2-cat3-nop-encoding` |
| `DST_CONV` | the result converted to the other size, toward zero | `ir3_output_conv_type`, `ir3_cf.c` |
| p0.c, and a cat2's a0.c | the predicate p0.c | `#dst-gpr-cat2` |

`(unsourced "why")` stands where the word can say what no source gives: the 23 instructions above that are of these
categories, (sat) on an instruction Mesa never saturates, a modifier the source does not take, `DST_CONV` on an
instruction with no output conversion, the 8-bit types, a predicate written from a value other than 0 and 1.
The delay slots are not modelled: a body reads what is written.

An operand that says its kind is split in the DEFINSN's encoding: `SRC1` is `src1_m` (a `#multisrc`'s modifiers),
`src1_k` (the kind) and `src1_n` (the low 8 bits). With the kind 0 it is a register, a field of its own, which is
what isel takes as a tile's operand. `ir3-encode` and the leaves keep `SRC1` whole.

**The judge is NIR's constant folding** (`adreno_alujudge_*`, REGEN mode with `-DXSPE_MESA_NIR_BUILD=`).
`tests/isa/nirfold.c` (the judge mali shares: `tests/isa/nirjudge.cmake`, `tests/isa/alujudge.lisp`) links Mesa's own libnir and folds each of the 98 NIR operations (`nirops.txt`) `emit_alu` and
`create_cov` take, at each width, on every pair of a fixed set of edge values and on random ones, as
turnip's shaders are folded (32-bit denormals flushed, 16-bit ones as the model has them): 124460 folds.
Each is computed through the instructions Mesa writes for the operation (`alumap.lisp`: `fsub` is `add.f`
with `(neg)`, `find_lsb` is `clz.b` of `bfrev.b`, a 32-bit `bit_count` is two `cbits.b` of 16 bits, a
16-bit shift takes its amount through a conversion), in every way it writes it on a chip like the model
(for a shared destination, whose scalar ALU has no `mad`, `sad` or `madsh`: the multiply and the add; the
dot products with `dp4acc`, compliant or not, and with two `dp2acc`), and each way must give NIR's bits; a
NaN where NIR has a NaN; for the functions, NIR's value (the C library's) or one within two units in the
last place of it.

| | a610 | a830 |
|---|---|---|
| values judged | 134413, none disagree | 132155, none disagree |
| as `emit_alu` writes the operation; for a shared destination | 117686; 7695 | 117686; 7695 |
| the dot products with `dp4acc`; with `dp2acc` | 4516; 4516 | 6774 (compliant); no such instruction |
| poison in NIR, `(undefined w)` here | 648 | 658 |
| `imadsh_mix16`, where NIR's fold gives its third operand (M-6) and the value here is the middle term's sum | 1466 | 1466 |
| `fquantize2f16` where the half is a denormal the model keeps (the two conversions give it back, NIR gives zero) | 0 | 7 |
| folds no way writes on such a chip (sdot without a compliant `dp4acc`) | 2258 | 0 |

Eighteen wrong semantics tried by hand against it (a count off by one, a fused multiply-add, an amount
of 5 bits at 16, a rounding exchanged, a NaN that wins a minimum, the signed range for an unsigned
conversion, a dot product's second source read signed ...) were each caught.

What NIR cannot judge is written as what it is, and waits for a device:

* **A NaN result's bits.** The primitives give the kit's quiet NaN; NIR's are the building machine's.
* **A float converted outside the integer's range** (and a NaN, and a negative value to an unsigned
  integer): poison to NIR, by SPIR-V's rule; `(undefined w)` here, which as a host never covers a defined value.
* **The functions' precision.** `rcp` and `rsq` carry Vulkan's bounds as `fapprox` (2.5 and 2 ULP,
  [VKSPEC]: turnip passes its conformance with them); `sqrt`, `log2`, `exp2`, `sin` and `cos` carry none
  (Vulkan's depend on the operand). The value is the exact function's.
* **A conversion to float at ROUND 0** from an integer: toward zero by the field's name and by what
  `create_cov` leaves for f2f16_rtz; NIR judges the integer ones under RTE only.
* **`fquantize2f16` on the a8xx**: with 16-bit denormals kept, Mesa's two conversions do not give the zero
  SPIR-V's OpQuantizeToF16 asks for a value below the smallest normal half; whether a conversion flushes
  there is a device's read.
* **`mul.s24` of 16-bit sources as 32 bits**, `sel.b`'s `(neg)` (the chips with `has_sel_b_fneg`), the
  `le` and `gt` conditions (read from their names: `emit_alu` uses lt, ge, eq and ne).

The Mesa build the judge links (`XSPE_MESA_NIR_BUILD`): the pinned tarball, Meson, with turnip on so that
libnir is the real one (the tools build's is a stub):

```sh
meson setup $B mesa-26.3.1 --wrap-mode=nodownload -Dbuildtype=release -Dgallium-drivers= \
  -Dvulkan-drivers=freedreno -Dplatforms= -Dglx=disabled -Degl=disabled -Dgbm=disabled -Dopengl=false \
  -Dgles1=disabled -Dgles2=disabled -Dllvm=disabled -Dvalgrind=disabled -Dlibunwind=disabled \
  -Dfreedreno-kmds=kgsl -Dbuild-tests=false -Dzstd=disabled -Dexpat=disabled
ninja -C $B src/compiler/nir/libnir.a src/util/libmesa_util.a src/util/blake3/libblake3.a \
  src/util/libmesa_util_simd.a src/compiler/libcompiler.a
```

(FreeBSD: Mesa's util takes C11's threads from libstdthreads, which `tests/isa/nirjudge.cmake` links where it
finds it.)

### Next: what isel needs beyond this PR

1. The rest of the draw state as `defa6xx`: the viewports (GRAS_CL_VIEWPORT: offset and scale are
   floats, which the search does not bit-blast, docs/meta.md "Floats": by Liz's rule a hand inverse
   with its reason, scale = extent / 2 exact and offset = corner + scale, checked by running back, or
   the float search ucas's fpsat shows), primitive restart (PC_*), the depth target's format (`a6xx_depth_format`), the textures' descriptors.
   Which uses each format has on the GPU (vertex fetch, sampling, a colour target: the columns of
   Mesa's fd6_format_table.c) is the next part of the formats, for the plans that lower a guest's
   formats onto these (as src/isa/vk/format.lisp does onto Vulkan's).
2. The programs: a guest shader translated into ir3 words (isel's SAT search over `alu.lisp`'s semantics,
   as #569 does for RDNA) and loaded with `CP_LOAD_STATE6`. Still to write: a word's reading as its
   semantics (the sources' registers, immediates and constants, `DST_CONV`, `ir3-case-of` at run time), the
   varyings, textures, memory and flow; and the device's answers to what "The ALU"
   leaves open (a run of each instruction on the a610 and the a830 against these values).
3. The plan as a stream: the planner's register values grouped into PKT4 runs (`CP_SET_DRAW_STATE`
   groups for the state that changes per draw), the events and waits Mesa's turnip emits between passes
   (CCU flushes, `CP_WAIT_FOR_IDLE`), GMEM and its bins (sysmem rendering first).
4. A cost model of role `:gpu` (`src/isa/adreno/cost/`): the price of a register write, a packet, an
   ir3 instruction (measured on the a610 and the a830).
5. `XSPE_GPU=adreno`, once a machine's GPU can be lowered onto it, and the resolute below.

## The kernel's devices: kmd.lisp and the adreno resolute

The description reaches the GPU through the kernel's own interface, with no Vulkan driver between:
the msm DRM's render node on Linux, KGSL's `/dev/kgsl-3d0` on Android. `kmd.lisp` holds everything about
them, once for every platform: each ioctl's argument struct (its C layout, LP64), each ioctl number
(Linux's `_IOC`), the constants, and the steps in the order Mesa's turnip takes them, with its flags
(`tu_knl_drm_msm.cc`, `tu_knl_kgsl.cc`):

| Step | msm DRM (`msm_drm.h`) | KGSL (`msm_kgsl.h`) |
|---|---|---|
| `kmd-open-msm`, `kmd-open-kgsl` | the first of `/dev/dri/renderD128` to `renderD191` whose driver (`DRM_IOCTL_VERSION`) is msm | `/dev/kgsl-3d0` |
| `kmd-check-chip` | `DRM_IOCTL_MSM_GET_PARAM`, `MSM_PARAM_CHIP_ID` | `IOCTL_KGSL_DEVICE_GETPROPERTY`, `KGSL_PROP_DEVICE_INFO` |
| `kmd-context` | `DRM_IOCTL_MSM_SUBMITQUEUE_NEW` | `IOCTL_KGSL_DRAWCTXT_CREATE` (SAVE_GMEM, NO_GMEM_ALLOC, PREAMBLE) |
| `kmd-alloc` | `DRM_IOCTL_MSM_GEM_NEW` (WC), `DRM_IOCTL_MSM_GEM_INFO` (the iova, the mmap offset), mmap | `IOCTL_KGSL_GPUMEM_ALLOC_ID` (write-combined), mmap at the id's page |
| `kmd-submit` | `DRM_IOCTL_MSM_GEM_SUBMIT`: one buffer, one `MSM_SUBMIT_CMD_BUF` | `IOCTL_KGSL_GPU_COMMAND`: one `kgsl_command_object`, `KGSL_CMDLIST_IB` |
| `kmd-wait` | `DRM_IOCTL_MSM_WAIT_FENCE` (an absolute CLOCK_MONOTONIC time) | `IOCTL_KGSL_DEVICE_WAITTIMESTAMP_CTXTID` |

The chip check compares the kernel's chip id with the model's (`:chip-id`), its patch byte aside (Mesa's
`GPUId(610)` takes any patch level) and so the msm kernel's ffff above bit 31; a different GPU is
refused, naming both ids. Each failure says what it tried and why (`adreno: /dev/kgsl-3d0: No such
file or directory (errno 2)`).

The resolute `tools/ctil/resolute/adreno` (a derivative of the unix one: its console, trap and `main`
are unix's) gives the system calls and nothing else: open, close, ioctl on an argument block of 4 KiB it
owns (the description writes the structs into it, `kmd-put`), the block's address for a struct's
pointers, mmap and the mapped words, errno and its text, CLOCK_MONOTONIC. Off Linux every open says
ENOSYS. Evaluated (`ctil --eval`), the defhosts' reference bodies play a kernel instead (none, msm or
KGSL), print every ioctl with its struct, and answer with fixed handles and addresses: the steps run
whole with no device.

### Running on a device

`tests/isa/adreno/devrun.lisp` is the first run: it opens the device, checks the chip, makes a context,
allocates two buffers, writes `CP_MEM_WRITE` of C0FFEE to the second into the first, submits it, waits
a second and reads the second back (`adreno: PASS`). It needs a phone and the maintainer's OK, so it is
not a ctest. From a build tree (`build`) and Android's NDK r30 (`$NDK`), for the Poco M3 (Adreno 610):

```sh
cmake --build build --target adreno_devrun_a610
R=tools/ctil/resolute
$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android30-clang -std=c99 -O2 \
  -DCTIL_PREFIX=kit '-DCTIL_ENV_PREFIX="KIT_"' -I$R/common -I$R/unix -I$R/adreno \
  build/tests/adreno_devrun_a610.c $R/unix/unix.c $R/unix/media.c $R/adreno/adreno.c -lm -o build/adreno-devrun-a610
adb -s $PHONE push build/adreno-devrun-a610 /data/local/tmp/
adb -s $PHONE shell 'cd /data/local/tmp && ./adreno-devrun-a610'
adb -s $PHONE shell rm /data/local/tmp/adreno-devrun-a610
```

and for the POCO F8 Pro (Adreno 830), the same with `a830`.

On the Poco M3 (LineageOS, Android 17, SELinux enforcing; 07/12) it prints `adreno: PASS`: every step
went through for adb's shell user (uid 2000, context `u:r:shell:s0`). KGSL's node
`/dev/kgsl-3d0` is `crw-rw-rw- system system`, so any user may open it, and the context, the two
allocations, the submit and the wait were all granted; `/dev/dri/card0` and `renderD128` are there too
(`crw-rw-rw- root graphics`), not used by the run. On the POCO F8 Pro (Adreno 830v2, Android 16; 09/12) the
a830 build prints `adreno: PASS` the same way.

## The raw present

`present.lisp` writes a frame into a scanout buffer with the GPU's 2D engine, the way turnip copies a buffer into an
image: `adreno-present-init` puts the context's state a 2D copy reads (thread control, the CCU, LRZ and cache
invalidates, `SP_UPDATE_CNTL`, the CCU's layout in sysmem mode) at the command buffer's start, and
`adreno-present-copy` the copy of a W x H RGBA8 frame from a linear buffer into the destination, linear or UBWC
(`ubwc.lisp`: the flag plane first, the colour plane after it), the caches cleaned and invalidated around it. The
a6xx (the a610) and the a8xx (the a830); a model with no CCU layout is refused, said, and so is a frame whose
pitch the chip's source pitch cannot hold (an a6xx's counts 64 bytes).

The stream is turnip's own on each chip (the a610 on the Poco M3 too, the same way). Mesa 26.3.1 (the pinned source) built for Android with the NDK (turnip
alone, KGSL, the Android stubs), opened through its `HMI` symbol on the POCO F8 Pro, ran a `vkCmdCopyBufferToImage`
into a UBWC image with `FD_RD_DUMP=full`; Mesa's `cffdump` decoded the capture. The facts it gave:

| What | Value on the a830 |
|---|---|
| the context's opening | `CP_THREAD_CONTROL` both; `CCU_INVALIDATE_COLOR`, `_DEPTH`, `LRZ_CACHE_INVALIDATE`, `CACHE_INVALIDATE7`; WFI; `SP_UPDATE_CNTL` 3f; WFI |
| the CCU in sysmem mode | `RB_CCU_CACHE_CNTL` 087009f0: colour at 9f0000, depth at 870000, both full (the model's `:ccu-sysmem-color-offset`, `-depth-offset`) |
| around each copy | `CCU_CLEAN_COLOR`, `_DEPTH`, `CCU_INVALIDATE_COLOR`, `_DEPTH`, `CACHE_CLEAN`, `CACHE_INVALIDATE7`; the bindless invalidates; `CP_WAIT_MEM_WRITES`, WFI, `CP_WAIT_FOR_ME` |
| a UBWC destination | `RB_A2D_DEST_BUFFER_INFO` 1330 (`FMT6_8_8_8_8_UNORM`, `TILE6_3`, `FLAGS`); its pitch in 64 bytes; the flag plane's base, its pitch in 64 bytes and its array pitch the plane's size in dwords in 128s |
| a linear source | `TPL1_A2D_BLT_CNTL` `A6XX_TEX_IMG_BUFFER`; `TPL1_A2D_SRC_TEXTURE_INFO` 500030 (with `UNK20`, `UNK22`); the pitch in bytes |

Where the a610 differs: `CP_EVENT_WRITE` (not `_7`), with the CCU and cache cleans timestamped into a scratch
dword; `RB_CCU_CNTL` 01000001 for the sysmem CCU (`GMEM_FAST_CLEAR_DISABLE`, colour at 2000); `SP_UPDATE_CNTL`'s
bindless fields around each copy; no `CP_WAIT_FOR_ME`, no `TPL1_A2D_BLT_CNTL`; the source pitch in 64 bytes (the
field's own shift, read from the database by `apr-shr`).

`tests/isa/adreno/present.lisp` checks the writer's dwords against each capture's word for word (the copy into a
UBWC image at the capture's addresses: 75 dwords on the a830, 91 on the a610).

On the device: `presentrun.lisp` (lowered with the adreno resolute) takes a dma-buf's fd and copies a frame into it;
`ahbcheck.c` allocates the buffer as android_sc does (an AHardwareBuffer, with `VENDOR_0` for UBWC), runs
presentrun, and reads the buffer back through the phone's own Vulkan driver, which decompresses UBWC:

```sh
cmake --build build --target adreno_presentrun_a830
R=tools/ctil/resolute
CC=$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android30-clang
$CC -std=c99 -O2 -DCTIL_PREFIX=kit '-DCTIL_ENV_PREFIX="KIT_"' -I$R/common -I$R/unix -I$R/adreno \
  build/tests/adreno_presentrun_a830.c $R/unix/unix.c $R/unix/media.c $R/adreno/adreno.c -lm -o presentrun
$CC -std=c99 -O2 tests/isa/adreno/ahbcheck.c -landroid -lvulkan -o ahbcheck
adb -s $PHONE push presentrun ahbcheck /data/local/tmp/
adb -s $PHONE shell 'cd /data/local/tmp && ./ahbcheck ./presentrun 1280 720 ubwc && ./ahbcheck ./presentrun 1280 720 linear'
```

On the POCO F8 Pro and the Poco M3 (09/12) both pass at 17x5, 100x100, 256x64, 1280x720, 1080x2400, 2400x1080,
2712x1220, 2049x129 and 4096x2160 (build `adreno_presentrun_a610` for the M3). `ahbprobe.c` says what gralloc gives android_sc's usage there: linear (stride x align(h, 32)); with
`VENDOR_0` UBWC, its size and pitch `ubwc.lisp`'s at eleven sizes (a 1 x 1 one stays linear).

The whole present in an app's window, no Vulkan anywhere: `tests/isa/adreno/presentwin.lisp`, packed into an APK by
`tests/isa/adreno/bringup/presentapk.sh`. It opens the activity's window (android_sc), takes its three scanout
buffers in the layout the model bakes (`:scanout-ubwc`: UBWC on both phones; an argument asks linear or UBWC
instead), imports them, and each frame copies a scrolling pattern into the next one, the copy waiting on the GPU
for the display's release fence of that buffer (`kmd-submit-after`), the show taking the copy's sync file:

```
tests/isa/adreno/bringup/presentapk.sh build a830 OUT     # after ninja -C build adreno_presentwin_a830
adb -s $PHONE install -r OUT/presentwin-a830.apk
adb -s $PHONE shell am start -n dev.xspe.presentwin/android.app.NativeActivity --es args "'300 0'"
adb -s $PHONE shell cat /sdcard/Android/data/dev.xspe.presentwin/files/kit.log
```

On 09/12, 300 frames each, the gralloc buffers exactly `ubwc-size` (UBWC) or at least stride x h (linear):

| Phone | Window | UBWC | linear |
|---|---|---|---|
| POCO F8 Pro (a830) | 1156 x 2510 | 60.1 frames a second | 60.2 |
| Poco M3 (a610) | 1080 x 2340 | 58.0 | 47.2 |

The F8 runs at the display's pace either way; the M3's GPU writes the compressed buffer faster. Its screenshots
match the pattern to the unit in every layout; the F8's are identical in every layout, its colour mode moving them
all alike (the bytes themselves `ahbcheck` checks, above).

## The raw compute dispatch

`compute.lisp` sends a compute dispatch through KGSL with no driver: the CS state for an ir3 program, a bindless
descriptor set with the storage buffer's descriptor (`A8XX_TEX_MEMOBJ`, 16-bit elements as turnip's), the grid
(`SP_CS_NDRANGE_*`) and `CP_EXEC_CS`, the caches cleaned after. An a8xx only for now (the a830); an a6xx's CS state
is other registers, refused, said.

The stream is turnip's own for `vkCmdDispatch` on the a830 (`tests/isa/adreno/bringup/tucomp.c` under
`FD_RD_DUMP=full`, decoded by `cffdump`; the descriptor's bytes read from the capture file). Two differences: no
preamble (`EARLYPREAMBLE` off) and no driver-params UBO, since the program reads only the IDs the hardware gives
(the workgroup's in `r48.x`, the invocation's in `r0.x`).

| Fact | Value | From |
|---|---|---|
| CS registers | turnip's values but `SP_CS_CNTL_0`'s `EARLYPREAMBLE` | the capture |
| program size | `SP_CS_INSTR_SIZE` in 16 instructions (128 bytes), counted before the nops that pad it | Mesa's `instr_align` and `instrlen`; turnip's 18 instructions give 2 |
| descriptor | 16 dwords: base, `A6XX_TEX_BUFFER` with 1 texel a struct, the 16-bit element count, `FMT6_16_UINT` | the capture file |
| shared registers | `r48`-`r55`: an ALU write reaches a later read only after `(ss)` | the F8: nops alone gave each workgroup its first word |

`tests/isa/adreno/csprog.lisp` is the program (word I of the buffer is 3 I + 7), encoded by `ir3-encode-ct` from
Mesa's ir3 description; `tests/isa/adreno/compute.lisp` checks the dispatch's registers, the descriptor and five
instruction words against turnip's. The device run:

```
ninja -C build adreno_computerun_a830
$CC -std=gnu23 -O2 -DCTIL_PREFIX=kit '-DCTIL_ENV_PREFIX="KIT_"' -I$R/common -I$R/unix -I$R/adreno \
  build/tests/adreno_computerun_a830.c $R/unix/unix.c $R/unix/media.c $R/adreno/adreno.c -lm -o computerun
adb -s $PHONE push computerun /data/local/tmp/ && adb -s $PHONE shell /data/local/tmp/computerun 1024
```

On the POCO F8 Pro (09/12) every word is right at 1, 4, 64, 1024 and 16384 workgroups (64 to 1048576 invocations),
read back through the buffer's own KGSL mapping.

## grv on the Adreno

`src/isel/grvadreno.lisp` lowers a grv graph (src/isel/grv.lisp: the RSX's programs as rsxgrv.lisp makes them,
SX's shaders) to an ir3 compute program, as `grvi915.lisp` lowers one to gen 9's EU; `compute.lisp` dispatches it.

| Piece | File | What |
|---|---|---|
| forms | `src/isel/ir3forms.lisp`, `src/isel/ir3.lisp` | ir3's ALU instructions at 32 bits as tiles, each read from its DEFINSN with the form's choices in the word's fields (`ir3-form-fields`): the integer ones, and add.f, mul.f, mad.f32, min.f, max.f, floor/ceil/rndne/trunc.f and cmps.f; the host table `:ir3-scalar` |
| plans | `cmake/grvadreno.lisp` | grvrules.lisp proves each kind's form and the two-node fusions by SAT, once a build; the kinds ir3 has no form of (division, popcnt, clz) are grvexp.lisp's expansions |
| back end | `src/isel/grvadreno.lisp` | a component per value, sources in the forms ir3 takes, the latencies and (sy)/(ss) by a scoreboard, γ as sel.b32 or a branch, θ as a loop, ldib/stib/atomic on bindless UAVs, the barrier |
| guest | `ir3exec.lisp` | a work group's 64 fibers in lockstep by the instructions' semantics: the reference without a device |
| kernels | `tests/grv/kernels.lisp` | gen 9's kernels, shared: division, loops, branches, the order of loads and stores, atomics and a barrier; and the float kernels (a kind over 26 IEEE specials' pairs and random words) |
| float judge | `tests/isa/adreno/fkref.lisp` | each float lane against the flushed meaning, a line per kernel, the same on the guest (`grvfk.lisp`) and on a device |

ir3 flushes f32 denormals (alu.lisp's `ir3-fin` and `ir3-fout`), so the host table carries `:flush-meaning`
(Liz's (a), 09/12): a float kind is proved against its meaning with each float primitive's operands read through
FDAZ and its result written through FFTZ, which is what an ir3 form computes. fadd, fmul, ffloor, ftrunc, fround and
the compares plan to forms; fmad, fsub, fmin2, fmax2, fne and ffract are grvexp.lisp's expansions over them; frcp is
the chip's `rcp` and fdiv `mul.f` by it (within 2.5 ULP, not exact). A float form takes no immediate (ir3 reads one as no f32). Not yet: images
(kernel 3 is refused, said), fsqrt and the transcendentals (cat4), and the conversions.

A cat6 word has no (ss): its bit 44 is part of the UAV (Mesa's ir3-disasm read a float kernel's ldib, (ss) set, as
UAV 8), so a pending (ss) goes on a nop before one.

What the device showed (09/12, the F8):

| Fact | Value |
|---|---|
| `atomic.b.add`'s first source | a pair: `.x` gets the old value, `.y` is the value added (Mesa's `emit_intrinsic_atomic_ssbo`) |
| `SP_CS_INSTR_SIZE` | 16 instructions a unit: a program of 786 cut at 32 a unit ran half and wrote nothing |
| shared registers `r48`-`r55` | never written by the program: the group id read where the hardware put it |

`adreno_grv_a610` and `_a830` run the kernels on the guest; on a device:

```
ninja -C build adreno_grvkdev_a830
$CC -std=gnu23 -O1 -w -DCTIL_PREFIX=kit '-DCTIL_ENV_PREFIX="KIT_"' -I$R/common -I$R/unix -I$R/adreno \
  build/tests/adreno_grvkdev_a830.c $R/unix/unix.c $R/unix/media.c $R/adreno/adreno.c -lm -o grvkdev
adb -s $PHONE push grvkdev /data/local/tmp/ && adb -s $PHONE shell /data/local/tmp/grvkdev
```

On the POCO F8 Pro (09/12): "grvkdev: PASS", every word of kernels 1, 2, 4 and 5 Lisp's, over 37 to 200 lanes, and
the 15 float kernels' lines the guest's (`tests/golden/adreno_grvfk_a830.out`) to the checksum: every lane the
flushed meaning; the lanes unlike the exact meaning are the subnormal ones the flush moves. Since fdiv and frcp are
made with `rcp`, a device may give another word than the guest there: every one must be a quotient within `rcp`'s bound
(`rcpbound.lisp`, tested by `adreno_rcpjudge`). On the F8 (22/12): "grvkdev: PASS", 53 lanes of fdiv and 83 of frcp
unlike the guest's, all within it, and the other 13 lines the guest's.

## The raw draw

`draw.lisp` draws a triangle list through KGSL with no driver (`adreno-draw`): vertices already shaded (a vec4
position in clip space and N vec4 varyings, floats), a pass-through vertex program, an ir3 fragment program (its
branch stack, whether its quads run whole, its constants given), a linear target in sysmem, RGBA8 unorm or RGBA32 uint (the
colour register's bits as they are). Its state is turnip's draw's, register by register, from turnip's own captures
(`bringup/tudraw.c`): the a830's 282 registers and the a610's 236, plus the a6xx's init (`tu6_init_hw`); the draw's
own values (target, viewport and scissors, vertex fetch, the stages' outputs and the VPC's locations, programs) are
the same registers on both chips. `tests/isa/adreno/draw.lisp` holds ours to turnip's: the a830 266 of 282 the
same, the a610 222 of 236, every difference the design's (one varying, the linear target, no preamble).

What the device showed (the M3, 09/12):

| Fact | Value |
|---|---|
| `CP_DRAW_INDX_OFFSET` auto-indexed | three payload dwords; a fourth (`FIRST_INDX`, an indexed draw's) is the next header to the CP, which then took a TS event's address as an opcode ("CP opcode error interrupt", the GPU hung after most of the draw) |
| a6xx programs | loaded into their stages by `CP_LOAD_STATE6` (`SS6_INDIRECT`), as turnip; the a8xx fetches from `SP_*_BASE` |
| sysmem | `CP_SET_VISIBILITY_OVERRIDE 1` and `CP_SET_MODE 0` before the draw, as turnip's sysmem pass |
| a depth buffer and blending | turnip's registers for them (`tudraw ... zblend` on the M3): `RB_DEPTH_CNTL`, the D32 buffer's info, pitch and base, `RB_DEPTH_BOUND_MAX`, `SP_BLEND_CNTL`, `RB_BLEND_CNTL`, target 0's blend; no LRZ |

`drawrun` (built as computerun, run on the phone) draws a target-wide quad of an interpolated colour and checks
every pixel; `drawrun W H 1` copies the target with the 2D engine first and checks the copy; `drawrun W H 0 N`
submits the stream's first N dwords alone (the bisection that found the draw packet). On the M3: every pixel at
64 x 64, 300 x 200 and 1280 x 720, directly and through the 2D copy, no GPU fault. The a830's draw is the same
code; its device run waits for the F8.

The draw's state (`adreno-draw`'s ST, a vector of 16 words, all 0 for no depth buffer, no blending, the whole target):
a D32 depth buffer, target 0's blending, the viewport (Vulkan's offsets and scales) and the scissor. `adreno_draw_a610`
holds the depth and blending registers to turnip's zblend capture; `drawzrun [W [H]]` chains five target-wide quads in
one submit (a clear at z = 1 with ALWAYS, one drawn with LESS, one hidden behind it, one blended at alpha 1/2, one in
a scissor of the left half through a given viewport) and checks every pixel. On the M3: every pixel at 64 x 64,
300 x 200, 1280 x 720 and 33 x 17. The a830's registers wait for its capture on the F8.

## grv's fragment stage

`grvadreno-compile-fs` lowers a grv graphics graph (src/isel/grvrun.lisp's kinds) as an ir3 fragment program for
the raw draw: the barycentrics in r0.x and r0.y; input k (an INPUT node's IMM) is `bary.f` of VPC location k, every
one at the program's start so that every fiber runs the last one's `(ei)`; output slot s, component c, is r(1 + s).c
(the draw's colour register r1 for slot 0); a kill is `kill` on p0.x; ddx and ddy are the quad's fine differences,
grvrun's, as Mesa makes them (`dsxpp.1` then `dsxpp.1.p`, `dsypp.1` likewise, the draw's `LODPIXMASK` set); a
constant bank's word at a constant index (the RSX's inline constants) is c[16 + n], loaded by the draw; a sample of a
2D texture is Mesa's `emit_tex` (`sam`, `samb`, `saml`, `samgq` by bindless immediate indices: unit u's texture
the set's slot u, its sampler slot 8 + u; a projected one's s and t times `rcp` of q first). A bank word at a
computed index (why 7), another sample (why 8: 1D, 3D, cube, shadow, layers, units past 7) and an input, output, kill
or derivative in a compute program (why 6) are refused, each with its kind named.

`tex.lisp` writes a texture's and a sampler's descriptors (a linear 2D texture of a format of `format.lisp`, its swap and
the component each of r g b a reads; nearest or linear, the wraps)
in the a6xx's and the a8xx's layouts, as Mesa's `fd6_view.cc`; `adreno_tex_<model>` reads them back field by field.

What the device showed (the M3, 09/12):

| Fact | Value |
|---|---|
| `dsx`, `dsy` | coarse: every lane of a quad gets its top row's difference (`dsx`) or its left column's (`dsy`); a graph's ddx was 3216/4096 where the fine one is 3248/4096 |
| `dsxpp.1` with its `.p` half | the fine difference, each row (column) its own |
| `kill` | the lane writes nothing and still runs for its quad's derivatives (Mesa emits demote as the same instruction) |
| `sam.p` | no projection: s was sampled as it was (Mesa: "a4xx seems to have *no* sam.p", its `lower_txp`) |
| an ALU result read by `rcp` 3 slots on | the register's old value: a cat4, cat5 or cat6 reader waits 6 slots (Mesa's `ir3_delayslots`, `non_alu`); ir3exec checks every program the guest tests make |

`tests/isa/adreno/fsgraphs.lisp` holds eight graphs (blends, a loop, kills, derivatives, the integer kinds, the float
forms, an input read only in a branch's arm, the inputs as they come, a bank's words at constant indices, the five
ways of sampling). `adreno_grvfs_a610` and `_a830` run them on the
guest Adreno (`ir3exec.lisp`, 8 lanes in two quads) against grvrun; on a device, `adreno_grvfsdev_<model>` draws one
triangle past a 64 x 64 RGBA32 uint target's corners, reads each pixel's interpolated inputs back (graph 4), and
checks every pixel of every graph's every slot against grvrun run on those inputs, quad by quad:

```
ninja -C build adreno_grvfsdev_a610
$CC -std=gnu23 -O1 -w -DCTIL_PREFIX=kit '-DCTIL_ENV_PREFIX="KIT_"' -I$R/common -I$R/unix -I$R/adreno \
  build/tests/adreno_grvfsdev_a610.c $R/unix/unix.c $R/unix/media.c $R/adreno/adreno.c -lm -o grvfsdev
adb -s $PHONE push grvfsdev /data/local/tmp/ && adb -s $PHONE shell /data/local/tmp/grvfsdev
```

On the M3 (09/12): "grvfsdev: PASS", every pixel of the eight draws grvrun's (1536 and 1280 of them killed in two),
the constants loaded inline (`CP_LOAD_STATE6`, `ST6_CONSTANTS`) read as written, a 16x16 texture sampled nearest by
the hardware as Lisp reads it (471 components whose coordinate lies within 1/64 texel of an edge, the hardware's
fixed point's to round, not compared). On the F8 (22/12) too, 1077 pixels of graph 2's quotient within `rcp`'s bound.

### The vertex stage

`grvadreno-compile-vs` lowers a grv graph's inputs and outputs to a vertex program, for any guest: input component k comes
in the register component that `*ad-inloc*` names, where the draw's vertex fetch puts it, and output component k is left in
the one `*ad-outloc*` names, where the VPC takes it. An output it names none for is not computed (`grv-output-drop`). A
constant bank's word at a constant index is a constant of the program's, as a fragment program's; one at an index the
program computes is refused (why 7). `draw.lisp` draws with it when `*adr-vs*` is on: the fetch into those registers, the
registers and branch levels, the constants (`CP_LOAD_STATE6_GEOM`), the culling the chip then has to do, and the clip w as a
varying (r0.w named a second time). Off, the vertices come ready made and the program is its `end` alone.

`adreno_grvvs_a610` and `_a830` run it on the guest; `tests/isa/adreno/grvvsdev.lisp` on a device, built as `grvfsdev` is
(target `adreno_grvvsdev_<model>`): a mesh drawn with its vertices ready made and by the chip, the two pictures compared.
On the M3 (22/12): "grvvsdev: PASS", both programs' pictures the same bit by bit, one of them with an arm and a loop.

## The Adreno screen

`-DXSPE_GPU=adreno` is a kit's GPU host: the presenter's screen (`host-scr-*`) is src/present/a8hosts.lisp, the raw
present of presentwin.lisp under vdhosts.lisp's interface. A picture is written into a KGSL buffer the CPU maps and
copied by the 2D engine into the next of the window's three scanout buffers, in the model's layout (UBWC on the a610
and the a830); the copy waits on the GPU for the display's release fence, its sync file the show's acquire fence. The
buffers are the picture's size and the composer scales them into the window in their aspect. When the activity's
surface goes (another app or an overlay in front), the show says -2 and the next takes the buffers again, the old
imports given back (`kmd-free-from`). The pictures themselves are still the software rasterizer's: the RSX's draws in
ir3 come next.

On the F8 (09/12) the PS3 kit ran Amberlith 1.32.0 so (docs/android.md, "A kit on a phone"): its start, running and
results screens, the window sent behind the launcher and brought back with its pictures.

## The models

`-DXSPE_ADRENO_MODEL=<model>` picks `model/<model>.lisp` (a610 by default). A model is the chip the
register lookups and the packet opcodes resolve for, and the ir3 generation the decoder is made for.

| Model | GPU | `:chip` | `:isa-gen` |
|---|---|---|---|
| `a610` | Adreno 610, the Snapdragon 662's (the Poco M3) | 6 | 600 |
| `a830` | Adreno 830, the Snapdragon 8 Elite's (the POCO F8) | 8 | 800 |

## Tests (`tests/isa/adreno`)

| Test | What |
|---|---|
| `adreno_tables_a610`, `adreno_tables_a830` | the tables on each model: counts, the registers a command stream writes (offsets agree with KGSL's `a6xx_reg.h` and `gen8_reg.h`), array elements, the names cffdump gives offsets, enum values and opcodes by chip, ir3's leaves and the pairs one word matches (M-1, M-2), instructions encoded and read back |
| `adreno_host_a610`, `adreno_host_a830` | a command stream (cull, depth, stencil, scissor, a colour target's format, an instanced attribute with its divisor, an attribute naming a binding past the 16, a draw, a packet not run, a bad header) through the reference command processor: the abstract state it leaves; isel's group search for the raster, depth, scissor (two registers at once), stencil-face, blend, attachment, vertex, colour-target format, attribute format and binding rate groups, equal to the values written by hand, run back to the same state |
| `adreno_plan_a610`, `adreno_plan_a830` | REGEN mode with `XSPE_MESA_CFFDUMP`: isel's search for every state group described (raster, depth, both stencil faces, scissor 0, blend, a colour target's memory and format, a vertex buffer, binding and attribute, an attribute's format), the planned stream decoded by cffdump and judged as the reference decodes are (`COLOR_FORMAT = FMT6_8_8_8_8_UNORM ... COLOR_SWAP = WXYZ`), a binding's rate and divisor |
| `adreno_formats_a610`, `adreno_formats_a830` | every `a6xx_format` value described or named as not (with why), the layouts of the common formats under each swap, the codes `adreno-format` and `adreno-vertex-format` give register fields, -1 where none |
| `adreno_fmtjudge_a610`, `adreno_fmtjudge_a830` | REGEN mode: the formats against Mesa's fd6_format_table.c and Gallium's u_format.yaml (`mesafmt.c` reads both, `fmtjudge.lisp` judges): each use of each row, bits and kinds, channel by channel for RGB |
| `adreno_kmd_a610`, `adreno_kmd_a830` | every ioctl number and argument struct; the steps against the reference kernels: no device (each refusal), KGSL and msm (every ioctl with its struct, a `CP_MEM_WRITE` stream submitted and waited for) |
| `lower_adreno_kmd` | the steps lowered with the adreno resolute on this host: KGSL's refusal (`/dev/kgsl-3d0: No such file or directory`), the msm scan's (this host's render node is amdgpu's) |
| `adreno_kmd_layout` | REGEN mode: every struct's size and offsets and every ioctl number and constant against Mesa's `msm_drm.h` and its copy of KGSL's `msm_kgsl.h` (the same structs as Qualcomm's at [QCKGSL]'s commit) |
| `adreno_refuse_field`, `_enum`, `_chip`, `_fit`, `_plan`, `_rate`, `_mod`, `_cov`, `_width` | what the lookups, the group search and the ALU's semantics refuse, each naming the value given and what the chip, the group, the source or the encoding has |
| `adreno_alu_a610`, `adreno_alu_a830` | every instruction and conversion with a semantics (width, the modifiers its sources take, the fact it is written from) and every one without, with why; through the instructions `emit_alu` writes (`alumap.lisp`): values arithmetic fixes (the modifiers, `(sat)`, the compares, shift amounts, each rounding of a conversion, `(undefined w)` where NIR has poison); every way Mesa writes fmad, iadd3, imad24, imadsh_mix16 and the dot products on a chip like the model (the instruction, the scalar ALU's expansion, `dp4acc`, two `dp2acc`) giving one value on random operands; `ir3_nir_imul.py`'s 32-bit product, the 32-bit bit count and find_lsb against exact arithmetic |
| `adreno_insn_a610`, `adreno_insn_a830` | the DEFINSNs on encoded words: about 1200 values worked out with exact arithmetic in Python (`insnvec.py` writes `insnvec.lisp`), and by hand what the word adds: operand kinds, halves, repeats, the other size's destination, predicates, the shared file |
| `adreno_alujudge_a610`, `adreno_alujudge_a830` | REGEN mode with `XSPE_MESA_NIR_BUILD`: the semantics against NIR's constant folding, 124460 folds of 98 operations, each way Mesa writes an operation (`nirfold.c` links Mesa's libnir; `alujudge.lisp` judges) |
| `adreno_ir3_a610`, `adreno_ir3_a830` | every leaf of every type, 16 words each with random fields (a sub-encoding's field gets a word of its type), through the run-time decoder: named right, written back in its case; 20000 random words: each one named is that leaf's and writes itself back; the encoder macro on add.f r1.x, r2.x, r3.x (40100004_000C0008, as ir3-disasm reads it) |
| `lower_adreno` | the decoder and the headers lowered to C, on an a640's words |
| `adreno_regen` | REGEN mode: `gen/` against a fresh run of its generator |
| `adreno_mesa_a610`, `adreno_mesa_a830` | REGEN mode: Mesa's reference decodes, as above (`mesalog.c` reads the logs, `mesa.lisp` judges) |
| `adreno_disasm_a610`, `adreno_disasm_a830` | REGEN mode with `XSPE_MESA_IR3_DISASM`: ir3-disasm on a word of every instruction (`words.lisp`, `disasm.cmake`) |
