<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# USSE: the PS Vita's GPU shaders

Package `ISA.USSE`. The SGX543 of the PS Vita runs vertex and fragment
programs on its USSE: 64-bit instruction words, one invocation (a vertex,
a pixel) per instance. The description holds one invocation's state, every
encoding and its semantics, a reference interpreter and the GXP program
format.

Sources ([SCARLETNX], [VITA3K], `docs/refs.md`): ScarletNX's
`src/vita/gpu/usse.decode`, `sail/usse*.sail` and `usse.c` (its port of
Vita3K's translator), and Vita3K's patterns and translator for what
ScarletNX does not have (SOP3, the VLDST store, SMP queries). No document
of the SGX from Imagination is used. What no source gives is marked
*(unverified)* in the files.

| File | What |
|---|---|
| `state.lisp` | `defisa usse`, the state: the banks temp, pa, sa, out (256 words each), fpi (the internal registers, 4 of 4 words), the predicates P0-P3, the index registers, the link register; `defregs`, `defexceptions` (`:illegal`, `:unsupported`), `defcontrol`, `defmem` |
| `ops.lisp` | the operand model: bank decode, doubled registers, internal registers, the FPCONSTANT tables, swizzles, types, loads, stores, conversions, repeats |
| `defusse.lisp` | `defusse`, the forms of a body (`usse-src`, `usse-srcc`, `usse-vec-write`, `usse-int-write`), the texture and derivative hooks |
| `semf.lisp` | VMAD, VMAD2, V32NMAD and V16NMAD (an encoding for each ALU operation), VDP, VCOMP (one for each operation), VDUAL |
| `semd.lisp` | VMOV (the plain move) and VMOVC (the conditional ones), VPCK, LIMM, SMLSI, SMBO, PHAS, NOP, SPEC |
| `semi.lisp` | VBW (one encoding for each operation), SOP2, SOP2M, SOP3, I8MAD, I8MAD2, I16MAD, I32MAD, I32MAD2 and I32MAD2-SN |
| `semt.lisp` | VTST, VTSTMSK |
| `semm.lisp` | VLDST (loads and stores of guest memory), SMP (reads, gathers, queries, cubes), KILL, DEPTHF, BR (and its call form) |
| `exec.lisp` | the decoder, the executor, the guard predicate, `usse-step`, `usse-run` |
| `gxp.lisp` | the GXP program in guest memory: `gxp-parse`, its tables, `gxp-setup`, `gxp-run`, `gxp-hash` |
| `asm.lisp` | `usse-assemble`, `usse-disassemble`, the field helpers of the tests |

## The choice: committed Lisp, written from usse.decode

The encodings are committed Lisp (the DEFUSSE strings), written from
`usse.decode` by hand, not generated at build time and not scaffolded with
`tools/sailscaf`:

- `usse.decode` is a QEMU decodetree file (formats, argument sets, `{ }`
  groups), which sailscaf does not read (it reads the SM53 decode syntax),
  and it has 35 patterns: a generator is more code than the table.
- The Sail of the USSE describes ScarletNX's translator (slots, values,
  `Load`, `Store`), not the hardware state, so sailscaf's stubs give little.
- A build-time table needs `XSPE_SCARLETNX_DIR` in every build, and the
  tests of each ISA run in every build.

`usse_sem` checks the fixed bits of 13 encodings against Vita3K's own
pattern strings (an independent source), and that every word decodes to the
most specific encoding that matches it (the order of usse.decode's groups).

Where one pattern holds several operations that a field selects (NMAD's ALU
operation, VCOMP's, VBW's), each value is its own encoding, so that each
body is one operation that `src/isel/ussespv.lisp` can match.

## The model

A value is a vec4 of 32-bit lanes, component x in lane 0 (core's VEC4):
a float type's components as f32 bits, an integer type's as the integer.
`usse-load` reads the components a mask enables in the slot's type (F32 a
word each, F16 two halves, U8 and I8 four bytes, C10 three 10-bit values,
U16 and I16 two halves), swizzled, with the modifiers; `usse-store` writes
them back. This is ScarletNX's `load` and `store` with the components kept
in their places.

Choices *(unverified)*, which the maintainer can change:

- a multiply-add rounds twice (Vulkan allows GLSL Fma either way);
- MIN and MAX keep the first operand on a NaN;
- float tests are ordered (false on a NaN);
- GLSL's Round in conversions to integers rounds half to even;
- BR with save_link is a call: the link register takes the next instruction;
  no return is described (no pattern in Vita3K);
- SMP's query writes (u, v, trilinear fraction) as unsigned bytes and the
  level as an integer.

## Not done

- The index registers and the indexed banks as operands, the global
  registers: refused (`:unsupported`, `usse-why`).
- The return from a call.

## Not covered by the matcher

`src/isel/ussespv.lisp` covers 32 of 57 operations with SPIR-V tiles:
VMAD, VMAD2, the NMAD multiply, add, FRC, MIN and MAX (F32 and F16),
VCOMP's four, VMOV, VMOVC, VBW's AND, OR, XOR, shifts and rotates, I16MAD,
I32MAD, I32MAD2 and its pass-through, VTST and VTSTMSK.

The translator translates one word at a time. So the word's fields, and
the operand types that the decode gives from the word alone, are known
values then: the lane reader keeps them in the lane body as static leaves
(`lane-map :static`, `*static-leaves*`), and the cover makes each test on
them a choice that the emitter makes at translation (the maintainer chose
this generic mechanism, round 3 a). The static tests on the way to the
write (an encoding that is refused, a test across the lanes) are choices
too: a choice with no plan is refused with its name. So VMOVC's comparison
(in src0's type), and VTST's and VTSTMSK's ALU operation and comparison,
are the plan's choices, not hand cases. VTST writes a predicate:
`(usse-pred-write n c v)`, lane C of a 0 or 1 lane map. VTST's and
VTSTMSK's dot product and derivatives read other lanes: they have no plan,
and the translator refuses them. The decoded types are not free of the
fields: the decode gives them from the fields (a test's sources are floats
for ALU select 0 only). `usse-static-rows` (guest-usse.lisp) runs the
decode at build time on the words of every value of the fields the tests
read, and of the fields a type they read depends on, and gives the
assignments that occur; `static-split` drops each outcome no assignment
reaches (the maintainer chose (a3)). VTST and VTSTMSK: 140 outcomes, 138
with a plan (the other two are the refused encodings and the tests across
the lanes), where they were 322 (242). A rotate is described as two shifts
whose right one is by `(32 - n) mod 32`, which needs no select at 0;
VBW-ROL16 (the partial bit set) is an instruction of its own, so that each
body is one lane map. The shifts match the SPIR-V shifts through the
matcher's rule for a guarded host operation: a shift by `(logand b 31)` is
provably below the width (src/isel/tile.lisp, `guard-false-p`).

The others are written in `src/isel/ussespvt.lisp`, each for a reason:

| Operation | Why the matcher cannot cover it yet |
|---|---|
| NMAD's dot product, VDP | a lane reads the other lanes; the cover is lane by lane |
| NMAD's DSX and DSY | the SPIR-V side has no semantics of derivatives |
| SMP | the SPIR-V side has no semantics of images |
| VTST's and VTSTMSK's dot product and derivatives | refused: a lane reads the other lanes (see NMAD's) |
| VPCK, SOP2 | conversions between integer and float lanes: spv.lisp has no conversion tiles yet |
| VDUAL | two results from one word; each of its ALU operations is one that NMAD or VCOMP has |
| LIMM | an immediate written, no operation |
| KILL, DEPTHF, BR, SMLSI, SMBO, PHAS, NOP, SPEC | control and state: no value |

Refused with a reason by the translator (the interpreter has them): SOP2M,
SOP3, I8MAD, I8MAD2, VLDST, the SMP gathers and queries.

## As a host (XSPE_GPU=sgx)

The same semantics serve the USSE as a GPU host:

- `src/isel/guest-usse.lisp` reads each operation's lane map, for both
  roles.
- `src/isel/usse.lisp`, the host layer: each operation that writes a lane
  map is a tile; VCOMP, which reads one component, is a tile of one lane.
  F32 lanes only. `usse-plan-words` makes a cover into words.
- `enc.lisp`, `usse-encode`: the word whose decode gives the wanted
  operands, found by running the instruction's own decode (no field named
  by hand).
- `cost.lisp`: the SGX543MP4+'s `:role :gpu` cost model; every figure
  *(unverified)*, docs/refs.md [SGXGAPS].

Not done as a host: integer lanes, constants (LIMM), the GXP writer, the
reference executor and a presenter.

## The interface for sceGxm (branch `vita-gxm`)

Two entry points. The sceGxm side calls them with the guest address of a
GXP program (what the game gives `sceGxmShaderPatcherRegisterProgram`).

- `(isa.usse:gxp-parse addr)` -> a `gxp` struct: the parsed header of the
  program at `addr`, its tables' offsets as guest addresses. It is
  `isa.usse:*gxp*`, which the next call fills again. Fields: `gxp-valid`
  (the magic is there), `gxp-fragment`, `gxp-flags`, `gxp-param-count`,
  `gxp-params`, `gxp-primary-count`, `gxp-primary`, `gxp-secondary-count`,
  `gxp-secondary`, `gxp-default-uniforms`, `gxp-literal-count`,
  `gxp-literals`, `gxp-dep-count`, `gxp-deps`, `gxp-ubuf-count`,
  `gxp-ubufs`, `gxp-container-count`, `gxp-containers`, `gxp-vo1`,
  `gxp-vo2`, `gxp-out-reg`, `gxp-out-type`, `gxp-in-count`, `gxp-inputs`,
  `gxp-sa-base`. A parameter: `(gxp-param g i)` and `gxp-param-name`,
  `-category`, `-type`, `-components`, `-container`, `-semantic`,
  `-semantic-index`, `-array-size`, `-resource`. `(gxp-container g index)`,
  `(gxp-hash g)`.
- `(isel:ussespv-program addr stage key)` -> an `isel:ussespv-module`: the
  SPIR-V words (`usm-words`, `usm-count`) and the stage interface
  (`usm-iface`, a `shade-iface`) of the program for `stage` (a
  `shade-stage` code) under `key` (an `isel:usse-shade-key`: `usk-attr-kind`,
  the kind of each attribute, 0 floats; `usk-tex-format`, each texture
  unit's `SceGxmTextureFormat`). A count of 0: no module. Then `usm-why`,
  `usm-fail-op` and `usm-fail-pc` say why (an instruction refused, its
  decoder number and place). The module is the cache's until a later call
  replaces it.

The bindings the module uses (the contract with the presenter, in the
headers of `src/isel/ussespvt.lisp` and `src/present/gxm.lisp`): set 1,
binding 2, the draw's data block (a storage buffer of words: each
container's uniform buffer at a word offset, the viewport's z, its state
and the pass's size); set 0, binding u, a fragment program's texture unit
u, a vertex program's at 16 + u (2D, or a cube from the sampler
parameter). Inputs and outputs: `sif-in-*` and `sif-out-*`, as
`docs/shade.md` gives.

`(isa.usse:gxp-run cpu g uniforms limit)` runs a program on the reference
interpreter (tests).
