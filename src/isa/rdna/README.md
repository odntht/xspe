# src/isa/rdna: AMD RDNA (gfx10, gfx11, gfx12), the shader ISA of the PS5's, the Xbox Series' and Samsung Xclipse GPUs

Package `ISA.RDNA`. The shader instruction set of AMD's gfx10 GPUs (RDNA 1
and RDNA 2): the GPU of `src/sys/ps5`, and of the Xbox Series X and S
(model `xbsx`; no machine yet). After AMD's *"RDNA 2" Instruction Set
Architecture Reference Guide*, 30 November 2020 [RDNA2ISA], and *"RDNA
1.0" Instruction Set Architecture Reference Guide*, 25 September 2020
[RDNA1ISA], and its *Machine-Readable GPU ISA Specification* [AMDMRISA]
(docs/refs.md; pinned in `cpmfile.json` as `amd-rdna2-isa`,
`amd-rdna1-isa`, `amd-mr-isa`). So far: **encodings, the RDNA 1-4 opcode
tables, a decoder, an encoder, wave32/wave64 compute execution, and complete
semantics across all 1527 opcodes (100%)**. It is a guest of `-DXSPE_MACHINE=ps5`,
whose binary loads it, and the ROCm / raw amdgpu host's ISA (`src/isel/rdna.lisp`:
its VALU opcodes are the tiles a guest's shader is covered with).

| File | What |
|---|---|
| `package.lisp` | `ISA.RDNA` and its exports |
| `state.lisp` | `defisa rdna` (32-bit little-endian dwords), the state of one wave (`rdna`: the scalar operand space with the SGPRs, VCC, TTMP, M0, NULL and EXEC in it; VGPRs by lane; SCC; wave32/64; MODE, STATUS, TRAPSTS; PC), docs/norm.md's declarations (`defregs`: NULL hard-wired to zero; `defexceptions`; `defcontrol`: branches relative to the next instruction, a 48-bit PC; `defmem`: little-endian), the operand codes (`+src-...+`) |
| `model/gfx902.lisp`, `model/gfx90c.lisp`, `model/gfx1013.lisp`, `model/gfx1030.lisp`, `model/xbsx.lisp`, `model/gfx1100.lisp` (RDNA 3), `model/gfx1201.lisp` (RDNA 4) | the models (core `defmodel`), one loaded per build (`XSPE_RDNA_MODEL`): what differs between GFX9 and RDNA GPUs (below) |
| `tile.lisp` | `rt-tile-offset`: where an element of a surface of the render-target tile mode (#x1B, every PS5 scan-out buffer's) lies: 64 KiB blocks in rows, the XOR swizzle inside a block for 1 to 16 bytes an element [KYTYPS5]; `std-tile-offset`: the standard swizzles 256B_S, 4KB_S, 64KB_S (modes 1, 5, 9) from addrlib's patterns [MESAADDR] (test `rdna_tile`) |
| `defrdna.lisp` | the tables: `defrdnafmt` (an encoding family), `defrdnaenc` (an instruction: its family and opcode), `defrdnavop3` (a family's VOP3 forms), `defrdnatail` (the dwords after a family's own); `rdna-encoding`, `rdna-field`, `define-rdna-classifier` |
| `gen/fmt-gfx9.lisp`, `gen/fmt-rdna1.lisp`, `gen/fmt-rdna2.lisp`, `gen/fmt-rdna3.lisp`, `gen/fmt-rdna4.lisp` | each table's encoding families (24 on GFX9, 25 on RDNA 1-4) and the VOP3 offsets of VOPC, VOP2, VOP1 (and VINTRP on gfx9/gfx10) (generated: `tools/gcngen --family gfx9` or `--family gfx10 --xml`) |
| `formats.lisp` | what the hand adds to the families: EXP's one instruction (gfx9-11) and the tails; the run-time classifier `rdna-format-of` / `rdna-format-dwords` |
| `gen/gfx9.lisp`, `gen/rdna1.lisp`, `gen/rdna2.lisp`, `gen/rdna3.lisp`, `gen/rdna4.lisp` | GFX9's opcode table (1175 instructions), RDNA 1's (1148), RDNA 2's (1152), RDNA 3's (1147) and RDNA 4's (1264) (generated: `tools/gcngen`) |
| `add/bvh.lisp` | RDNA 2's two BVH instructions, which gfx1013 adds to RDNA 1's table (`:opcodes-add`) |
| `add/atc.lisp` | S_ATC_PROBE and S_ATC_PROBE_BUFFER, which the specification leaves out of RDNA 2 and gfx1030 and xbsx add |
| `decode.lisp` | `rdna-decode`, `rdna-insn-dwords`, `rdna-say-op`, made from the tables above |
| `encode.lisp` | `rdna-encode`, `rdna-encode-vop3`: an instruction of the opcode table and its fields -> its dwords, from the same tables read the other way; `rdna-vgpr-operand`, `rdna-inline-operand` |
| `cost.lisp`, `cost/amd/rdna2/navi22.lisp` | `defrdnacost`, `*rdna-cost*`, `rdna-op-cost-units`: a chip's prices by opcode, for the ROCm host's tiles; the RX 6700 XT's model `navi22-rdna` (generated: `tools/costgen --rdna`, each opcode at the price of its ucas class, the class read off its semantics; docs/cost.md) |
| `rop.lisp` | the ROCm host's two combinations (`*rocm-combinations*`: Vulkan + SPIR-V + RDNA, RDNA alone) and `rocm-rop-plan`: who runs the pixel output in each, and why |
| `elf.lisp` | `rdna-co-write` (in the subset ctil lowers: a kit writes it at run time) and `rdna-code-object` (the same, evaluated, behind checks that name what they refuse): a kernel's dwords as the shared object ROCm's HSA runtime loads (the ELF header for the agent's processor, the kernel descriptor, the metadata note, both symbol tables), with no assembler or linker |
| `host.lisp` | where RDNA is the GPU host's: the HSA runtime's calls a kit dispatches with (`host-hsa-open`, `-load`, `-alloc`, `-dispatch` ...; the hsa resolute, `tools/ctil/resolute/hsa`) |
| `sem.lisp` | `defrdnasem` (one lane's semantics in the core vocabulary), the lane forms (`rdna-s`, `rdna-d`, `rdna-vcc` ...), the hand-written remainder, `rdna-int-valu` (the integer VALU view the ROCm host's tiles take) |
| `gen/sem-rdna1.lisp`, `gen/unread-rdna1.lisp`, `gen/sem-rdna2.lisp`, `gen/unread-rdna2.lisp` | RDNA 1's ALU opcodes' semantics read from chapter 12's pseudo-code of its guide (423, 172 not read with why) and RDNA 2's (420, 173) (generated: `tools/gcngen --family gfx10 --sem`); 16-bit, 32-bit and 64-bit scalar and vector operands, carries and borrows |
| `rdnaexec.lisp` | wave32/wave64 compute executor generated from `*rdna-sems*` and the decoder tables (`rdna-exec-step`, `rdna-exec-run`, `rdna-exec-dispatch-w32`, VA-mapped device memory): SALU, VALU (32/64-bit, VOP3 modifiers), EXEC-mask control flow, SMEM, GLOBAL/FLAT loads, stores and 32/64-bit atomics; lowers to C (`rdna_exec`, `lower_rdna_exec`) |

## The families

| Family | Dwords | Section | Family | Dwords | Section |
|---|---|---|---|---|---|
| SOP2 | 1 | 13.1.1 | VOP3P | 2 | 13.3.6 |
| SOPK | 1 | 13.1.2 | SDWA, SDWAB (after VOP1/2/C) | +1 | 13.3.7-8 |
| SOP1 | 1 | 13.1.3 | DPP16, DPP8 (after VOP1/2/C) | +1 | 13.3.9-10 |
| SOPC | 1 | 13.1.4 | VINTRP | 1 | 13.4.1 |
| SOPP | 1 | 13.1.5 | DS | 2 | 13.5.1 |
| SMEM | 2 | 13.2.1 | MTBUF, MUBUF | 2 | 13.6.1-2 |
| VOP2, VOP1, VOPC | 1 | 13.3.1-3 | MIMG (+NSA dwords) | 2 | 13.7.1 |
| VOP3A, VOP3B | 2 | 13.3.4-5 | FLAT, SCRATCH, GLOBAL | 2 | 13.8 |
| | | | EXP | 2 | 13.9.1 |

### GCN 5 / Vega (gfx9)

GFX9 (Vega / GCN 5.0 `model/gfx902.lisp` and GCN 5.1 `model/gfx90c.lisp`,
`:gfx 9 :wave 64 :opcodes :gfx9 :amdgpu-family 142`) adds `gen/fmt-gfx9.lisp` (24
families), `gen/gfx9.lisp` (1175 instructions; EXP is in `formats.lisp`),
`gen/sem-gfx9.lisp` (428 ALU opcodes) and `gen/unread-gfx9.lisp` (158),
generated by `tools/gcngen --family gfx9` from AMD's *"Vega" Instruction
Set Architecture Reference Guide* (document 70656, `[VEGAISA]`, pinned in
`cpmfile.json` as `amd-vega-isa`). `cmake/costauto.cmake` maps `RENOIR`
(`1002:15e7`, Vega 8 iGPU) to `gfx90c` and `RAVEN` (`1002:15d8`, `1002:15dd`,
Raven Ridge / Picasso Vega 8 iGPU) to `gfx902`.

* Microcode differences from gfx10: `VOP3A`/`VOP3B`/`VOP3P` use encoding
  `110100` (with no 32-bit literal tail), `SMEM` uses `110000` with
  `imm`/`soe`, `GLOBAL`/`FLAT`/`SCRATCH` use 13-bit offsets (`saddr=0`
  for `flat`, `+src-saddr-off+ = 127` for `global`/`scratch`), `MTBUF`
  carries `dfmt`/`nfmt`, `MIMG` has no `nsa`, `EXP` uses `110001`, and
  `DPP8` does not exist. VOP3 offsets are `VOPC +0x000`, `VOP2 +0x100`,
  `VOP1 +0x140`, `VINTRP +0x270`.
* Errata: **V-1** — Table 76 prints VOP3P `ENCODING` as `[31:24] =
  11010011` and omits bit 23, which hardware and LLVM require to be `1`
  (`[31:23] = 110100111`). **V-2** — Section 12.7 prints
  `V_SUBBREV_CO_U32`'s borrow condition as `S1.u + VCC[threadId] > S0.u`,
  reversed from `D.u = S1.u - S0.u - VCC[threadId]`; `tools/gcngen/sem.c`
  uses `S0.u + VCC[threadId] > S1.u`.
* Compute PM4/ELF/executor: `pm4.lisp` emits GFX9 6-dword compute
  `PKT3_ACQUIRE_MEM` (`CP_COHER_CNTL` in dword 1), 4-VGPR / 8-SGPR
  `COMPUTE_PGM_RSRC1` granules (`#x00A00000` base), no `COMPUTE_PGM_RSRC3`,
  and `COMPUTE_DISPATCH_INITIATOR = 5` (`rdna-ib-dispatch-w64*`).
  `elf.lisp` writes `e_flags = 0x232` (`gfx90c`, `xnack-`) or `0x22d` (`gfx902`, `xnack-`),
  `.wavefront_size = 64` and clears `ENABLE_WAVEFRONT_SIZE32`.
  `rdnaexec.lisp` adds `rdna-exec-dispatch-w64`, GFX9 SMEM `imm`/`soe`,
  and GFX9 GLOBAL/FLAT opcode mapping (where x3 and x4 are swapped relative
  to RDNA 2).

Tests: `rdna_decode_gfx90c`, `rdna_encode_llvm_gfx902`,
`rdna_encode_llvm_gfx90c`, `rdna_llvm_gfx902` / `rdna_llvm_gfx90c`
(`XSPE_REGEN`), `rdna_gfx9`, `lower_rdna_exec_gfx90c`, `rdna_model_auto`,
and `rdna_regen`.

### RDNA 3 (gfx11)

RDNA 3 has a third table, `gen/fmt-rdna3.lisp` and `gen/rdna3.lisp`
(1147 instructions under their RDNA 3 names, `s_load_b32` and not its
alias `s_load_dword`), from `amdgpu_isa_rdna3.xml` of [AMDMRISA]; no
RDNA 3 guide is read, so it has no semantics. A model with `:gfx 11`
and `:opcodes :rdna3` (`model/gfx1100.lisp`, and the Xclipse models)
takes it, and the shared files follow the model's `:gfx`
(`rdna-gfx`, `state.lisp`):

| What | gfx10 | gfx11 |
|---|---|---|
| families | above | no SDWA, SDWAB, VINTRP; VINTERP (2 dwords), LDSDIR (1), VOPD (2) are new |
| operands 124, 125 | M0, NULL | NULL, M0 |
| VOP3, VOP3P with SRC0 250, 233/234 | - | a DPP16 or DPP8 dword after the two |
| VOPD | - | two instructions in one word: `rdna-decode` names the Y half (OP), `rdna-vopd-x` the X half (OPX); a literal for SRCX0/SRCY0 255 or V_DUAL_FMAAK/FMAMK in either half (`:op-fields`) |

Test `rdna_decode_gfx1100` (the table against itself and llvm-mc 23's
gfx1100 words), `rdna_llvm_gfx1100` (every instruction through llvm-mc
20 or later, `XSPE_REGEN`).

### RDNA 4 (gfx12)

RDNA 4 adds a fourth table, `gen/fmt-rdna4.lisp` and `gen/rdna4.lisp`
(1264 instructions under their RDNA 4 names, e.g. `s_wait_loadcnt`,
`global_load_b32`, `ds_load_b32`), from `amdgpu_isa_rdna4.xml` of
[AMDMRISA]. A model with `:gfx 12` and `:opcodes :rdna4`
(`model/gfx1201.lisp`, `:amdgpu-family 152`) selects it:

* 96-bit (3-dword) vector memory families replace gfx10/11's 64-bit
  ones: `VBUFFER`, `VIMAGE`, `VSAMPLE`, `VFLAT`, `VSCRATCH` and
  `VGLOBAL` (fixed 3 dwords, with no NSA tail).
* `VDS`, `VDSDIR` and `VEXPORT` replace `DS`, `LDSDIR` and `EXP`;
  `VEXPORT` carries its single opcode in `gen/rdna4.lisp`.
* `SOP2` gains literal-carrying `s_fmaak_f32` and `s_fmamk_f32`.
* Operands 124 and 125 stay NULL and M0 (as gfx11), and VOP3/VOP3P DPP
  and VOPD literal tails follow gfx11.

Tests: `rdna_decode_gfx1201` (every table instruction and VOP3 form plus
48 llvm-mc 23.1.6 gfx1201 vectors), `rdna_llvm_gfx1201` (all 1264/1264
instructions through `llvm-mc --disassemble -mcpu=gfx1201`, `XSPE_REGEN`),
and `rdna_encode_llvm_gfx1201` (31 encoded gfx1201 instructions read back
by `llvm-mc`).

Each family is one `defrdnafmt` in `gen/fmt-<table>.lisp`, written from
the specification's `<Encoding>`: its fields by bit offset and width
under the guide's names in lower case (`-` for `_`; `clmp`, `opsel`,
`unrm` and `target` as chapter 13 abbreviates them), a bit no field
holds `.`, and the bits its identifier fixes as 0 and 1: the ENCODING
field, and SEG, which tells FLAT (0), SCRATCH (1) and GLOBAL (2) apart.
Where an opcode is split, OP is its low bits and OP-HI its high bits
(MTBUF: bit 53 above bits 18-16; MIMG: bit 0 above bits 24-18). VOP3A
and VOP3B are one encoding and one opcode space, VOP3B the layout of
the instructions that write an SGPR too (V_ADD_CO_U32, V_DIV_SCALE).
DPP16, DPP8, SDWA and SDWAB are the second dword of a VOP1, VOP2 or VOPC
whose SRC0 is 250, 233 or 234, 249 (`:ext`, numbered over that dword).
The two tables' families are the same 25.

```lisp
(defrdnafmt sop2 32 "10 op:7 sdst:7 ssrc1:8 ssrc0:8" :section "13.1.1")
(defrdnavop3 vop2 #x100)                                ; v_add_f32's VOP3 form is opcode 103h
(defrdnatail vop2 :literal (src0) :ext src0 :literal-ops (v_fmamk_f32 ...))
(rdna-format-of #xBF810000)          ; -> the index of SOPP (s_endpgm's first dword)
(rdna-decode #xBF810000 0)           ; -> s_endpgm's index in (rdna-encodings)
(rdna-insn-dwords #x8000FF01 0)      ; -> 2: s_add_u32 with a literal
```

## The decoder

`rdna-decode` takes an instruction's first two dwords: the classifier
gives the family, the family's OP (with OP-HI above it, MTBUF's and
MIMG's) gives the instruction. VOP3A and VOP3B are one encoding and one
opcode space; the VOP3 forms of VOPC, VOP2, VOP1 and VINTRP are in it at
the offsets of `defrdnavop3`, and decode to the instruction itself
(`rdna-format-of` says which form it is). `rdna-insn-dwords` adds the
dwords after the family's own, as `defrdnatail` declares them: one
literal when a source field is 255 or the instruction always takes one
(S_SETREG_IMM32_B32, V_FMAMK/FMAAK), one DPP16/DPP8/SDWA dword when VOP1,
VOP2 or VOPC's SRC0 says so, MIMG's NSA dwords.

## Generating the families and the opcode table

Neither is typed. `tools/gcngen --family gfx10 --xml ISA.XML --model
rdna1|rdna2` (`tools/gcngen/xml10.c`, C99, run only with
`-DXSPE_REGEN=ON`) reads `amdgpu_isa_rdna1.xml` or `amdgpu_isa_rdna2.xml`
of [AMDMRISA] and writes `gen/fmt-<model>.lisp` (the families, and for
each one-dword vector family the offset of its VOP3 forms: the
difference between an instruction's opcode in its own encoding and in
`ENC_VOP3`, which must be one number for the whole family) and
`gen/<model>.lisp`, one `defrdnaenc` for each instruction in its own
family. It stops with the value named on an encoding a family needs and
the XML lacks, a field it has no name for, an instruction listed twice,
or a VOP3 offset that differs inside a family. A model's `:opcodes`
names its table, and `:opcodes-add` what it adds from `add/`;
`files.cmake` loads them.

Regenerate: `cmake -S . -B build -DXSPE_REGEN=ON && cmake --build build
--target rdna-regen`; the test `rdna_regen` (REGEN mode) requires
identical files.

## The specification against the guides

Compared by script, family by family and opcode by opcode (the
specification's release 2026-02-20 against [RDNA1ISA] and [RDNA2ISA]):

* The 25 families are the guide's chapter 13 field for field, but for
  MIMG's `da` (bit 14), which Table 99 leaves out, and for the three
  errata below (R-1 to R-3), where the specification has what LLVM has.
* Every instruction of the guides' opcode tables has the same family and
  opcode in the specification, except S_ATC_PROBE and
  S_ATC_PROBE_BUFFER (SMEM 38 and 39): [RDNA2ISA]'s Table 69 has them,
  RDNA 1's XML has them, RDNA 2's XML does not, and LLVM's gfx1030
  disassembles both. They stay, in `add/atc.lisp`.
* The specification lists instructions the guides' tables do not: 34 in
  RDNA 2 (IMAGE_LOAD/STORE's `_PCK`, `_BY2`, `_BY4` forms with their MIP
  ones, IMAGE_GATHER4H/8H_PCK, the 16 IMAGE_SAMPLE_CD and
  IMAGE_SAMPLE_C_CD forms), and in RDNA 1 those and 8 more:
  IMAGE_MSAA_LOAD, S_GL1_INV, S_WAITCNT_DEPCTR, S_WAIT_IDLE,
  S_GET_WAVEID_IN_WORKGROUP and the three S_SCRATCH_LOAD_DWORD.
  [RDNA2ISA]'s "Instruction Changes" gives IMAGE_MSAA_LOAD, S_GL1_INV
  and S_WAITCNT_DEPCTR as new in RDNA 2; the specification has them in
  RDNA 1 as well, and gfx1013's table follows it. LLVM 23.1.6
  disassembles all of these for gfx1030 and for gfx1013 but the 18 `_PCK`,
  `_BY2` and `_BY4` image forms (`rdna_llvm_gfx1030`, `rdna_llvm_gfx1013`).
* What still differs between the two tables as the guide says: RDNA 1
  has V_MAC_F32, V_MAD_F32, V_MADMK_F32, V_MADAK_F32 and the legacy
  multiply-adds; RDNA 2 has the dot products, the BVH instructions, the
  clamped-subtract atomics and Add-TID.

## The semantics

`tools/gcngen --family gfx10 --text ISA.TXT --model rdna2 --sem` (`gfx10.c`'s reader,
`sem.c`'s expressions, as GCN's) reads chapter 12, "Instructions", of
[RDNA2ISA] (30 November 2020): the ALU sections 12.1-12.4 (SOP2, SOPK,
SOP1, SOPC), 12.7-12.9 (VOP2, VOP1, VOPC) and 12.12 (VOP3A and VOP3B).
An opcode's pseudo-code is its lines that start with a statement (`D.`,
`D[`, `SCC`, `VCC`, `if` ...) and the lines indented under them; the
types carry their widths (`.u32 .i32 .b32 .f32`, `.u24 .i24` the low 24
bits), a compare writes `D[threadId]`, `{S0,S1}` is the 64-bit value. A
body is one result and the SCC or VCC sentences after it; an opcode with
anything else (a loop, an `if` on floats, a 16-bit or 64-bit operand, a
function of the guide's) is listed in `gen/unread-rdna2.lisp` with why.

```lisp
(defrdnasem v_add_nc_u32 32 (rdna-d (wrap 32 (+ (rdna-s 0) (rdna-s 1)))))
(defrdnasem v_cmp_lt_i32 32 (rdna-d (b2i (< (sext 32 (rdna-s 0)) (sext 32 (rdna-s 1))))))
```

The test `rdna_sem_ext` (`tests/isa/rdna/semext.lisp`) executes concrete
vectors across the generated and hand-written semantics (16/32/64-bit ALU,
carries, borrows, shifts, bitfields, f16/f32/f64, packed ops, dot products,
cubemap, div fixup, VOPD, RDNA 3/4 renames, control flow, hardware registers,
`v_mbcnt`, QSAD/MQSAD, SMEM, DS, GLOBAL/FLAT/SCRATCH/MUBUF/MTBUF, MIMG,
interpolation, and WMMA) and checks 100% opcode coverage (1527/1527).
The test `rdna_sem_gpu` (`tests/isa/rdna/semgpu.lisp`) runs every 32-bit
integer VALU opcode the semantics hold (64) on the device through ROCm
(`tests/isel/rocmgpu.cmake`, `-DXSPE_ROCM_DIR`) and compares each result
with the body, bit for bit, on 1024 invocations of edge, small and random
operands. It found R-4 and the end of G-14 below.

## The ROCm host's modes

ROCm runs compute; a GPU's ROP hardware (blend, depth and stencil, the
render target's writes) is not reachable through it, as it is not through
CUDA. The ROCm host therefore comes in the two combinations CUDA's does
(the maintainer's choice, #569):

| `XSPE_GPU` | `XSPE_GPU_ISAS` | Shaders | ROPs | Present |
|---|---|---|---|---|
| `vk-rocm` | `spirv vk rdna` | SPIR-V + RDNA | hardware (Vulkan) | Vulkan |
| `rocm` | `rdna` | RDNA | emulated, in compute | ROCm |

Configure prints which one the build is and why (`XSPE_GPU=vk-rocm: the
pixel output on Vulkan's hardware ROPs, as the build has Vulkan; ...`),
the same sentence `rocm-rop-plan` gives for the build's GPU ISAs; the
switches `gpu-rocm` and `gpu-rocm-rop` say it to the Lisp. As the ROCm
host's ISA the model is `gfx1030` by default (the host GPU's, not the
PS5's), and the kit loads the host layer and the generated translator
(`src/isel/rdna.lisp`, `gpuxl.lisp`, `grvxl.lisp`, `grvrdna.lisp`). A machine whose guest
is RDNA (the PS5) is refused with either mode: a build holds one RDNA
model.

A kit of either mode is compiled with the hsa resolute
(`tools/ctil/resolute/hsa`, against the headers of `-DXSPE_ROCM_DIR`, which
configure asks for): ROCm's HSA runtime opened with `dlopen` when the kit
first calls `host-hsa-open` (`--hsa-runtime` names another than
`libhsa-runtime64.so.1`), code objects loaded, buffers in system memory or
the GPU's, a kernel dispatched and waited for, its time on the GPU
(`host.lisp`). `rdna_kit_gpu` lowers the whole path (the translator, the
code object writer, the dispatch) with that resolute and runs it on the
device. What the modes do not do yet: no machine instantiates the
translator or dispatches a guest's shader, and the emulated ROPs have no
kernels. Their semantics exist once, in
`src/isa/cuda/rop.lisp` (`cuda-rop-depth-test` ...: core's canonical
enumerants, nothing of CUDA's); where both hosts take them from is open
(core, which every build loads; or a file the two ISAs share).

## The code object

`(rdna-code-object dwords :processor "gfx1031" :vgprs 6 :sgprs 13)`
(`elf.lisp`), or in a kit `(rdna-co-write co dwords n mach args vgprs sgprs
max-workgroup)` (the same writer, lowered: the bytes in a fixed buffer, the
processor's `EF_AMDGPU_MACH` from `rdna-elf-mach-of`, a value it cannot write
refused with a reason), gives the bytes of the file `hsa_code_object_reader_create_from_memory`
takes: an `ET_DYN` for `amdgcn-amd-amdhsa` as LLVM's AMDGPU documentation
describes it [LLVMAMDGPU] ("Code Object V3 and above": the ELF header's
OS ABI, ABI version and `EF_AMDGPU_MACH`; the `NT_AMDGPU_METADATA` note,
a MessagePack map; the 64-byte kernel descriptor, `NAME.kd`). The device
(ROCr 7.2.4, an RX 6700 XT) settled what the documentation leaves open:
the loader looks a kernel up in the static symbol table, so `.symtab`
and `.strtab` are written beside `.dynsym` (a file with the dynamic
table alone loads and then has no symbol of that name). The kernel shape
is the harness's one: wave32, global-buffer pointers as arguments behind
`s[0:1]`, the workgroup's X in `s2`. RDNA 1 processors are refused until
a device loads one (LLVM sets the XNACK flag with their machine).

## Errata

| # | Where | The guide says | Meant | Found by |
|---|---|---|---|---|
| R-1 | 12.8.1, 12.9.1 (both guides) | "The VOP3 opcode is: VOP2 opcode + 0x180" (VOP1), "+ 0x000" (VOPC) | the VOP1 (VOPC) opcode | the sense; LLVM's v_mov_b32_e64 is 181h; [AMDMRISA]: each VOP1 instruction's ENC_VOP3 opcode is its own + 180h |
| R-2 | 12.11.1 (both guides) | VINTRP's VOP3 opcode is "VOP2 opcode + 0x270" | + 200h: v_interp_p1_f32_e64 is 200h, v_interp_mov_f32_e64 202h | llvm-mc [LLVMMC-AMDGPU]; 270h-272h are no instruction's in Table 83; [AMDMRISA] gives 200h-202h |
| R-3 | Table 94 (DS; RDNA 1's Table 91) | GDS [16], OP [24:17] | GDS [17], OP [25:18], as GCN's DS | `rdna_llvm`: every DS opcode disassembled as another; `ds_add_u32 v1, v2 gds` is D8020000h; [AMDMRISA]'s ENC_DS has GDS at 17 and OP at 18 |
| R-4 | 12.12, V_ALIGNBYTE_B32 | `D.u = ({S0,S1} >> (8*S2.u[4:0])) & 0xffffffff` | `8*S2.u[1:0]`: the byte position is S2's low two bits | `rdna_sem_gpu` (S2 6 shifts by 16 bits on the device); `tools/gcngen/sem.c`'s `k_sem_errata_rdna` |
| R-5 | V_MUL_LEGACY_F32, V_MULLIT_F32, V_MAC_LEGACY_F32, V_MAD_LEGACY_F32, V_FMA_LEGACY_F32, V_FMAC_LEGACY_F32 (also [VEGAISA]) | the plain formula, then "DX9 rules, 0.0 * x = 0.0" | the zero rule in the formula; V_MULLIT's "Specific INF, NaN, overflow rules" are not given: -FLT_MAX when S1 is a NaN, -infinity or -FLT_MAX, and when S2 is a NaN or not above 0 | the guides' prose; V_MULLIT's from a card (`rdna_half_gpu`, and NaNs by hand on gfx1031) |
| R-6 | V_MAC_LEGACY_F32 (RDNA 1), V_FMAC_LEGACY_F32 (RDNA 2) | `... + S2.f32` | `+ D.f32`: a VOP2 has no S2 | the prose: "accumulate the result with the destination" |
| R-7 | 12.12, V_MUL_LO_U16 (both guides) | "Supports saturation (unsigned 16-bit integer domain)", and CLAMP "clamps the result to the largest and smallest representable value" (6.5) | **the silicon ignores CLAMP here:** the plain low 16 bits, the register's upper half kept | `rdna_half_gpu`, the result's word 221, on gfx1031 and gfx1036: each of 972 products past FFFFh gave its low 16 bits, none saturated. Not measured on GCN, RDNA 1, 3 and 4 |
| R-8 | 12.12, V_SUB_NC_I16 (both guides) | "Supports saturation (unsigned 16-bit integer domain)" | the signed domain, as V_ADD_NC_I16's | LLVM's use of it; `rdna_half_gpu` on the same two chips. Not measured on RDNA 1, 3 and 4 |
| R-9 | 12.8, V_FRACT_F16, V_FRACT_F32 (both guides) | `S0 + -floor(S0)` | the largest number below 1 where that rounds to 1 (a small negative S0) | `rdna_half_gpu` on the same two chips; LLVM's pattern for the opcode |
| V-3 | [VEGAISA] V_MADAK_F32 | `S0.f * S1.f + K` | `+ K.f` | "K is a 32-bit literal constant" |
| G-14 | 12.12, V_BFE_I32 | the field not sign-extended (as GCN's guide) | sign-extended; a field past bit 31 (offset + width > 32) is bits 31..offset, sign-extended from bit 31 | LLVM's BFE_I32; the device (`rdna_sem_gpu`: S0 80000001h, offset 24, width 22 gives FFFFFF80h); hand-written in `sem.lisp` |

Every V_FMA*, V_FMAC*, V_FMAMK and V_FMAAK is "fused" in the prose and an unfused sum in the formula; the reader makes
them one rounding (`tools/gcngen/sem.c`).

V_CVT_F16_F32 rounds by MODE.FP_ROUND ("respects the current rounding mode", under V_CVT_PKRTZ_F16_F32), as every
binary16 and binary64 operation does. The bodies are static: to nearest even, FP_ROUND's 0. For a shader that asks for
another rounding they are wrong. The shader translator refuses S_SETREG by name, but it passes over S_ROUND_MODE, and
nothing reads the FLOAT_MODE a program starts with, so those two go unnoticed today.

## Tests

| Test | What |
|---|---|
| `rdna_decode`, `rdna_decode_gfx1013` | for the gfx1030 and the gfx1013 model: every instruction of the table, encoded from its string, decodes to itself with its length; every VOP3 form decodes to its instruction; 20 instructions from llvm-mc (literals, DPP16, DPP8, SDWA, a VOP3 literal, NSA, BVH, EXP; the same bytes for both gfx) give llvm-mc's name and length |
| `lower_rdna` | the decoder lowered to C (ctil `--emit`): a stream of llvm-mc's instructions walked by `rdna-insn-dwords` |
| `rdna_regen` | REGEN mode: the generated files of `gen/` against a fresh gcngen run (the families and opcodes of RDNA 1-4 from the XML, RDNA 1 and 2's semantics from the guides) |
| `rdna_llvm_gfx1030`, `rdna_llvm_gfx1013`, `rdna_llvm_gfx1100`, `rdna_llvm_gfx1201` | REGEN mode and an `llvm-mc`: every instruction of the model, as words, through `llvm-mc --disassemble -mcpu=<gfx>`, which must give its name: 1137/1155 (gfx1030), 1133/1151 (gfx1013), 1148/1148 (gfx1100) and 1264/1264 (gfx1201) do with LLVM 23.1.6; the 18 missing on gfx10 are the packed and subsampled image forms (`image_load_pck2`, `image_store_by4` ...), which the specification lists and LLVM has no instruction for |
| `rdna_rop` | the two combinations' roles and plan, in any order and case of the ISAs; a set that is neither refused with its ISAs and the ones there are |
| `rdna_cost` | the cost model: it is `*rdna-cost*` and leaves `*cost-gpu*` alone; each of the 64 integer VALU opcodes with its class and units, a float opcode with none |
| `rdna_encode`, `rdna_encode_refuse` | the encoder's instructions (every integer VALU opcode's VOP3 form, one-dword forms, constants, a literal, the kernels' loads, stores and waits), and a value its field cannot hold refused with both named |
| `rdna_encode_llvm`, `rdna_encode_llvm_gfx1201` | the encoder's bytes through llvm-mc's disassembler for gfx1030 (81 instructions) and gfx1201 (31 instructions): each must read back as its text |
| `rdna_sem`, `rdna_sem_ext` | the semantics registry and 105 concrete lane execution vectors across the generated and hand-written 16/32/64-bit SALU, VALU and VOPD bodies |
| `rdna_bodies_gfx1013`, `rdna_bodies_gfx1030`, `rdna_bodies_gfx90c` | the lane semantics of RDNA 1, RDNA 2 and Vega: the 100 worked examples of [RDNA1ISA], the opcodes GCN has too on `tests/isa/gcn/vectors.lisp`, and the fused and legacy multiply-adds on values worked out by hand. The golden names the opcodes that still differ: 11, all hand-written in `sem.lisp` |
| `rdna_elf`, `rdna_elf_refuse` | the code object writer: a file's header, segments, sections, symbols, descriptor and note read back out of its bytes, the VGPR granules of 1 to 256 VGPRs (as LLVM's assembler writes them); a processor with no machine flag refused with its name |
| `rdna_elf_llvm` | with an `llvm-readelf` beside the compiler (else SKIP): its reading of the same file, which must name gfx1030, both symbols in both tables and the metadata's values, and warn of nothing |
| `lower_rdna_elf` | the writer lowered to C (`elflow.lisp`): five kernels' files (two names, five processors, 1 to 15 arguments, 2 to 16384 dwords), each its size and hash, and seven values it refuses with their reason; evaluated, the same file prints the same |
| `rdna_hsa` | with `-DXSPE_ROCM_DIR` (else SKIP, naming the option): a kernel of the encoder's dwords in a code object of ours (`hsasmoke.lisp`), run through ROCm's HSA runtime against its formula (`tests/isel/hsarun.c`, on the hsa resolute) |
| `rdna_sem_gpu` | with `-DXSPE_ROCM_DIR`: the 32-bit integer VALU semantics against the device (above) |

The tests load the `gfx1030` and `gfx1013` models whatever `XSPE_RDNA_MODEL` is.

## Models

`-DXSPE_RDNA_MODEL=<model>` (a cache string, as `XSPE_PPC_MODEL`; docs/isa.md,
"Model variants") picks `model/<model>.lisp`: `gfx1013` by default where
RDNA is a guest, `gfx1030` where it is the ROCm host's ISA alone. The encoding families are
shared; a model holds what differs: its `:features` (for `feature-case`
and an instruction's `(:feature ...)`) and `:opcodes`, the opcode table
it loads.

| Model | What | `:opcodes` | Features |
|---|---|---|---|
| `gfx1013` (default) | the PS5's GPU as [ANYPS5] decodes it: RDNA 1 (gfx10.1) opcodes plus RDNA 2's BVH instructions (as LLVM's gfx1013) | `:rdna1`, add `:bvh` | `:bvh :mac-legacy :madmk` |
| `gfx1030` | RDNA 2 (gfx10.3), [RDNA2ISA] | `:rdna2` | `:bvh :dot :image-msaa-load :global-addtid :atomic-csub :fma-legacy` |
| `xbsx` | the Xbox Series X and S: RDNA 2 [XBSXHC] *(unverified)*, taken as gfx1030 (the maintainer chose) | `:rdna2` | as gfx1030 |
| `gfx1031` | Navi 21/22/23/24 discrete (e.g. Radeon RX 6700 XT): RDNA 2, `:amdgpu-family` 143 (`AMDGPU_FAMILY_NV`) | `:rdna2` | as gfx1030 |
| `gfx1033` | Van Gogh / Sephiroth (the Steam Deck): RDNA 2, `:amdgpu-family` 144 | `:rdna2` | as gfx1030 |
| `gfx1036` | Raphael and Granite Ridge's integrated GPU (Radeon 610M): RDNA 2, `:amdgpu-family` 149 | `:rdna2` | as gfx1030 |
| `gfx1100` | RDNA 3 (gfx11), [AMDMRISA]'s table | `:rdna3` | `:bvh :dot :wmma :vopd` |
| `gfx1201` | RDNA 4 (gfx12), `:amdgpu-family` 152, [AMDMRISA]'s table | `:rdna4` | `:bvh :dot :wmma :vopd` |
| `xclipse920`, `xclipse940`, `xclipse950` | Samsung's Xclipse (below): gfx11 shader core | `:rdna3` | `:bvh :dot :vopd` |

The features follow the guide's "Feature Changes in RDNA2 Devices" and
"Instruction Changes": what RDNA 2 adds, and the RDNA 1 multiply-adds it
removes (`V_MAC_F32`, `V_MADMK_F32`, `V_MADAK_F32`, the legacy ones).
Which of RDNA 2's other additions gfx1013 has is not established; it
lists none of them until a source says so.

## The amdgpu kernel interface

`kmd.lisp` is Linux's amdgpu DRM interface with no Mesa, libdrm, ROCm or
HSA between: the structs and request numbers ([LNXAMDGPU-UAPI], checked
against the system's header by `rdna_kmd_layout`), and the steps (open a
render node, query it, a context, buffers in GTT mapped or in VRAM, bound
in the GPU's VM, a PM4 indirect buffer on the compute ring, a wait with a
timeout) over the amdgpu resolute's system calls. `pm4.lisp` writes the
compute ring's packets.

The render node is the model's: a model with `:amdgpu-family` (gfx1033:
144, gfx1036: 149) takes the first of renderD128 to renderD191 whose
DEV_INFO family is its own, and closes the others at once; a model with
none takes the first amdgpu node. `--amdgpu-device` names a node,
which must also be of the model's family. On a desktop with a discrete
GPU and an integrated one, the compositor usually draws with the
discrete GPU, renderD128; a kit of gfx1036 never opens it. The kit's
context has the priority LOW, so the other contexts of the GPU go first.
Only the render node is used: no mode setting, no scanout buffer, no
register written but through the packets of our own buffers.

Tests: `rdna_kmd` (the steps on the reference kernel, which answers for
one or more nodes: the model's node behind another family's, none of the
model's family refused); `rdna_deckrun` and `rdna_igpurun` (targets, not
ctests: `deckrun.lisp` for gfx1033 and gfx1036, a PM4 write and a wave32
kernel of 64 lanes checked bit by bit on the device).

## The raw AMD host (`XSPE_GPU=amdgpu`)

A GPU host of its own, beside i915's: the kit drives an AMD GPU through
the steps above, with no Mesa, libdrm, ROCm or Vulkan in the binary
(`cmake -S . -B build-amd -G Ninja -DXSPE_GPU=amdgpu`, Linux only). Under
`XSPE_GPU_MODEL=native` (the default), CMake probes `/sys/bus/pci/devices`
through `src/isa/vk/gpus.lisp` (`cmake/costauto.cmake`) to pick the matching
`XSPE_RDNA_MODEL` — preferring an integrated RDNA GPU such as `gfx1036` when
both an integrated and a discrete AMD GPU are present, otherwise selecting the
discrete GPU (`gfx1031` for Navi 2x, `gfx1201` for RDNA 4) and falling back to
`gfx1036` when no supported AMD GPU is found or under non-native build models
(explicit `-DXSPE_RDNA_MODEL=<model>` always overrides); the kit is built with
the resolutes `unix,amdgpu,screen`, and the presenter is
`src/present/amframe.lisp` (src/present/README.md, "On an AMD GPU"). A
machine whose guest is RDNA (the PS5) is refused with it, as with the
ROCm host: a build holds one RDNA model.

The render target is in VRAM, and the CPU never touches it. All the
buffers are made when the GPU opens, and none in a frame. A frame's
clears are one submission: each clear records its fill dispatch over a
region of its own, and the flip finishes the job with one copy dispatch
of all the regions to a readback in GTT, then one wait. The rows then go
to guest memory (src/present/README.md, "On an AMD GPU").

Tests: `rdna_fill` (the presenter's fill on the reference kernel: the
node, the two kernels' words read back by the decoder, the buffers'
domains, the frame's indirect buffer, one submission a frame and the
early ones, the regions of whole rows, the copy back, the refusals);
`rdna_fill_hw_gfx902`, `_gfx1033` and `_gfx1036` (the fill and a guest's
programs on this machine's card, every pixel read back; skipped where the
card is of another model).

### Direct3D 12 on the raw AMD host

`src/isa/dx12/stream.lisp` + `src/present/amframe.lisp` run a guest's D3D12 commands here, compute
only (the maintainer chose this order: draws come with the graphics
ring):

- `ClearRenderTargetView`: the colour is packed by the target's DXGI
  format with D3D's FLOAT -> UNORM rule ([D3D11FS] 3.2.3.6). The packers
  are made at build time from the formats' fields in core:texfmt: every
  4-byte format of UNORM channels. Then the presenter's fill runs. A clear
  of another format (sRGB, float, integer, depth) is refused, said once
  and counted.
- `Dispatch`: a DXIL kernel translated at build time through `grv`
  (`src/isel/grvop.lisp` -> `src/isel/grvrdna.lisp`). Each DXIL operation
  is covered by `grv`'s kinds and proved by SAT (`grv-op-plan`), and
  `grvrdna-compile` lowers the graph to RDNA 2 wave32 dwords using the
  build's proved RDNA plans. `present-am-compute` runs the kernel as one
  job, after the frame's clears, with binding 0 in the kernarg pointing to
  the io words. The kernel is dispatched with FLOAT_MODE F0h
  (`rdna-ib-dispatch-w32-mode`: no denormal flushed, [LLVMAMDGPU]),
  because the proofs use DXIL's float environment (f32 denormals
  preserved). The fill kernel keeps C0h.
- `DrawInstanced`: refused, said once and counted.

All 43 integer and 37 float DXIL guest operations are proved by SAT on
`grv`'s kinds and lowered to RDNA 2 wave32 by `grvrdna-compile`.

Tests: `isel_dxilrdna` (every DXIL op proved and lowered, kernels decoded
and executed on `rdnaexec`), `isel_dxilrdna_llvm` (kernels read back by
llvm-mc), `dx12rdna_trace` (the clears' packing and fills, a dispatch's
dwords, io words and IB, the refusals, on the reference kernel);
`dx12rdna_dev` (target, not a ctest: a clear and a dispatch on the device,
each pixel and the result read back and compared with the description's
values: the packer's pixel, the DXIL semantics' result):

```sh
cmake --build build --target dx12rdna_dev && build/tests/dx12rdna_dev
```

## Samsung Xclipse

Samsung's Xclipse GPUs (Exynos 2200 and later) are AMD RDNA in an
Exynos, driven by Samsung's own kernel driver sgpu [SGPU-S22]
[SGPU-S24]. radv-xclipse [RADVXCLIPSE] calls them "GFX10_3 command
processor and registers, GFX11 shader core", and the kernel agrees: its
CWSR trap handler, loaded for every Xclipse, is gfx11 code (llvm-mc
23.1.2 decodes all of it as gfx1100, 191 words not as gfx1030). So the
models take RDNA 3's table (`:gfx 11 :opcodes :rdna3`) and keep the
command processor's generation apart (`:cp-gfx 103`).

| Model | SoC | sgpu's identity | Shape | Clock |
|---|---|---|---|---|
| `xclipse920` | Exynos 2200 (s5e9925), VANGOGHLITE | family 144, chip_rev 0x00600201 | 1 SE, 1 SH, 6 CUs (3 WGPs), 3 RBs | 303-1306 MHz |
| `xclipse940` | Exynos 2400 (s5e9945), MAGELLAN CARL | family 147, chip_rev 0x02600200 | 1 SE, 2 SHs, 12 CUs (6 WGPs), 4 RBs | to 1095 MHz |
| `xclipse950` | Exynos 2500 (s5e9955), GALILEO | family 147, chip_rev 0x03600200 | 2 SEs, 16 CUs (8 WGPs), 8 RBs *(unverified)* [EXY2500] | to 999 MHz *(unverified)* [GB-XC950] |

What differs from AMD's parts:

* The identity: no PCI. DEV_INFO's device_id is 0x73A0 for every chip
  (inside Navi 21's range), family 144 (VGH) for the 920 and 147 (MGFX)
  after; chip_rev (GRBM_CHIP_REVISION) bits 31:16 name the chip.
* The IP blocks: GFX and compute only (no SDMA, VCN, PSP, SMU); HW_IP_INFO
  says GFX 10.0 whatever the shader core. The shader ISA comes from the
  model, never from the HW IP version.
* Register map: the 920's is VANGOGH_LITE's (gc_10_4_0), the 940's and
  950's the TITAN one (gc_10_4_0 _m1/_m2). Nothing here writes those
  registers yet (pm4.lisp is the ROCm host's, gfx10.3).
* Formats and descriptors: gfx11's (radv-xclipse's desc_gfx_level GFX11);
  no Xclipse-specific format, tiling or descriptor is modelled, so they
  are AMD's gfx11 ones.

### The kernel: sgpu against amdgpu

sgpu is amdgpu's interface (`sgpu.lisp`): the DRM name "amdgpu", the node
/dev/dri/renderD128, amdgpu's ioctl numbers, domains, VA ops, CS chunks
and HW IP numbers. Its structs are shorter (drm_amdgpu_info_device ends
at tcc_disabled_mask, 368 bytes against 448; info_hw_ip 32 against 40;
gem_va 40 against 64), which the DRM core takes (drm_ioctl matches the
number alone and copies in the caller's size), so kmd.lisp's steps run
unchanged. Different: AMDGPU_GEM_CREATE_UNCACHED is 0x800 (amdgpu 0x4000);
Samsung's ioctls (SGPU_GEM_CREATE 0x16, INSTANCE_DATA 0x5d, WGP_GATING
0x5e, MEM_PROFILE_ADD 0x5f) and queries (0x100-0x103).

So the loading is a **mode, not a resolute**: `sgpu-open` is
`amdgpu-open` + `amdgpu-query-info` + `sgpu-check`, which refuses by name
a device that is not an Xclipse, an Xclipse of no known chip, or another
Xclipse than the build's model. The reference kernel has an `:sgpu` mode
that answers with the model's values. A derivative resolute would have
copied amdgpu's open/ioctl/mmap for no difference.

Against the other phone GPUs: Adreno has two kernels with two
interfaces, KGSL (/dev/kgsl-3d0, its own ioctls) and msm (a DRM render
node), so src/isa/adreno has its own kmd.lisp and resolute (a derivative
of unix); Mali has kbase (/dev/mali0, its own ioctls) and panthor (DRM),
again a kernel interface of its own (not written yet). The Xclipse is
the one phone GPU whose kernel speaks a desktop driver's interface.

Tests: `rdna_xclipse920`, `rdna_xclipse940`, `rdna_xclipse950` (each
model: its properties, its table against itself, a VOPD word, the steps
on the reference kernel's `:sgpu`, the refusals of another chip);
`rdna_sgpu` (the struct sizes and constants against amdgpu's, the
Steam Deck's answers refused); `lower_sgpu_kmd` (the steps lowered with
the amdgpu resolute on a host with no Xclipse: the refusals; not
registered where /dev/kfd exists).

Not done: a run on an Xclipse (a phone with Samsung's kernel), PM4 with
the TITAN register map, gfx11 semantics, an Exynos 2200 or later machine
(the S20+ target under src/sys/android is a Snapdragon 865 or an Exynos 990, neither an Xclipse).

## Not done

* The remaining unread semantics (`gen/unread-rdna2.lisp`: memory/image/DS/SMEM,
  wave-wide lane-permute/DPP/WMMA/interpolation ops, and IEEE_MODE/special
  transcendental edge cases).
* A step function that consumes the literal, DPP/SDWA and NSA dwords.
* A machine for the Xbox Series.
