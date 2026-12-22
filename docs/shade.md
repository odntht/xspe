# Shader programs

## Index

* [The abstract programmable pipeline (`CORE`)](#the-abstract-programmable-pipeline-core)
* [The RSX's programs (`ISA.RSX`)](#the-rsxs-programs-isarsx)
* [Translation to SPIR-V](#translation-to-spir-v)
  * [Matched at build time (`rsxspv.lisp`)](#matched-at-build-time-rsxspvlisp)
  * [Written by hand (`rsxspvt.lisp`), and why](#written-by-hand-rsxspvtlisp-and-why)
  * [The stage interface](#the-stage-interface)
  * [Keys and caches](#keys-and-caches)
* [Translation to grv (`rsxgrv.lisp`)](#translation-to-grv-rsxgrvlisp)
  * [Vertex programs (`rsxgrv-vp-graph`)](#vertex-programs-rsxgrv-vp-graph)
* [The PS Vita's programs (`ISA.USSE`, `ussegrv.lisp` -> `grvspv.lisp`)](#the-ps-vitas-programs-isausse-ussegrvlisp---grvspvlisp)
* [The Switch's programs (`ISA.SM53`, `grvxl.lisp`)](#the-switchs-programs-isasm53-grvxllisp)
* [Tests](#tests)
* [Open](#open)

A GPU's programmable stages are described the way its fixed state is
([design.md](design.md)): one guest- and host-neutral vocabulary in the
core, the guest's programs as an ISA written in it, the host's shading
language realising it, and a pair front-end that matches the two at build
time and writes the translator that runs.

| Where | What |
|---|---|
| `src/core/shade.lisp` | the abstract programmable pipeline: stages, interfaces, 4-lane values, the shading machine |
| `src/isa/rsx/vp.lisp`, `fp.lisp` | the RSX's vertex and fragment programs: encodings, decoders, semantics, interpreters, assemblers |
| `src/isa/spirv/shade.lisp` | the pipeline in SPIR-V, at run time: registers, interface slots, uniform banks, samplers, control, a test harness |
| `src/isel/rsxgrv.lisp` | RSX vertex and fragment programs lowered to `core:grv` RVSDG graphs (operations covered at build time; structured flow, stage keys and interfaces at run time) |
| `src/isel/grvspv.lisp` | `core:grv` RVSDG graphs lowered to SPIR-V (Compute, Vertex, and Fragment stages) |
| `src/isa/nv2a/vp.lisp`, `combine.lisp` | the Xbox NV2A's vertex program (MAC and ILU slots) and register combiners |
| `src/isel/guest-nv2a.lisp` | the NV2A's vertex program lane maps and lowering to `grv` RVSDG nodes (`grvspv` compiles to SPIR-V; no run-time translator yet) |
| `src/isel/rsxvkpg.lisp` | modules per program and key, cached; constants uploaded per draw |

## The abstract programmable pipeline (`CORE`)

**Values.** A shading value is a vec4: four IEEE singles in a v128, component
x in lane 0 (the most significant, as `vec.lisp` numbers lanes). It is also
how `src/isa/spirv` models a `v4f32`, so a lane-wise operation is the same
`VMAP` on both sides. `FMAP` writes one, its body with the IEEE primitives
on the lanes' bits ([float.md](float.md)), the same primitives SPIR-V's
semantics use; `(fconst :f32 1.0)` is a constant's bits:

```lisp
(fmap (a b) (fmul :f32 :rne a b) x y)
;; => (vmap 32 (lambda (a b) (fmul :f32 :rne a b)) x y)
```

Swizzles (`VEC4-SWIZZLE`: component k of the result from bits 2k..2k+1 of
the selector), write masks (`VEC4-MERGE`: bit k is component k), dot
products (`VEC4-DOT`, summed in order, each step rounded), saturation,
floor, fraction and sign on bits, condition masks (`SHADE-COND-MASK`: the
lanes of a condition register that compare with 0 as lt/eq/gt ask), binary16
(`F16-BITS`, `BITS16-F32`), packing as GLSL.std.450 defines it [GLSL450],
sRGB [SRGB].

**Stages and interfaces.** A stage (`shade-stage`: vertex, fragment) reads
input slots and writes output slots, each carrying a `shade-slot`:
attribute, varying (with a `shade-interp`: smooth, flat, noperspective),
position, point size, clip distance, frag coord, front facing, colour
target, depth. It reads uniform banks and samples textures of a `shade-dim`
(1D, 2D, 3D, cube) with a `shade-lod` (implicit, bias, explicit, gradient)
and the flags projective and shadow compare. A translator records what a
program uses in a `SHADE-IFACE`; the host declares from it.

**The machine.** `SHADE` is one invocation's state for reference
interpreters: 64 temporaries, 16 inputs and outputs, 512 constants, 2
condition and 2 address registers, a program counter, a call stack, loop
and if stacks, the kill flag. Texture sampling and derivatives are hooks
(`SHADE-SAMPLE`, `SHADE-DERIVATIVE`) that a harness defines again.

Nothing in it names the RSX. A GameCube/Wii TEV stage (a fixed-function
combiner) is a short program of the same values: lane maps (`FMAP` of
`(a - b) * c + d` forms), clamps, the compare modes as `SHADE-COND-MASK`
selects, texture reads through `SHADE-SAMPLE`; its registers are
temporaries, its konst colours a uniform bank.

## The RSX's programs (`ISA.RSX`)

Facts from [RPCS3] (by file in [refs.md](refs.md)); what no source covers is
marked *(unverified)* in the files.

**Vertex programs** live in the RSX (544 slots of four words, uploaded with
`NV4097_SET_TRANSFORM_PROGRAM`), run from `SET_TRANSFORM_PROGRAM_START`. A
slot issues a vector and a scalar operation on shared sources, so the
128-bit word is two ISAs, `RSX-VPV` (vector opcode, D1 bits 22..26) and
`RSX-VPS` (scalar, D1 bits 27..31), each ignoring the other's opcode:

```lisp
(defvp vec vmad #x04 "Multiply and add, rounded twice"
  (vp-vec-write (fmap (a b c) (fadd :f32 :rne (fmul :f32 :rne a b) c) (vp-src 0) (vp-src 1) (vp-src 2))))
(defvp sca srcp #x02 "Reciprocal"
  (vp-sca-write (fmap (c) (fdiv :f32 :rne (fconst :f32 1.0) c) (vp-srcx 2))))
```

`VP-SRC` is a source (temporary, input, constant direct or through an
address register; swizzle, abs, negate), `VP-SRCX` its x in every lane (the
scalar slot's input), `VP-VEC-WRITE`/`VP-SCA-WRITE` the writeback (mask,
saturate, conditional lanes, temporary and/or output, else the condition
register). Branches and calls (BRA BRI BRB CAL CLI CLB RET) move the
machine's program counter. `VP-RUN` interprets a program.

**Fragment programs** live in guest memory; each 32-bit word is stored with
its 16-bit halves swapped (`FP-FETCH`), and an instruction reading a
constant is followed by the constant. `RSX-FP` has the 67 opcodes; the
writeback (`FP-WRITE-RESULT`) applies scale, the half-register store,
saturation and the precisions (f16, fixed12, fixed9) as RPCS3's hardware
notes describe, and conditions. R registers are 4 words; H registers are
packed halves of them (H2n in R n's x and y words), so mixing the two is
exact. IFE, LOOP/REP, BRK, RET and KIL are structured. `FP-RUN` interprets.

Not done: VP PSH/POP; FP CAL (not emitted by the Cg compiler, per RPCS3),
TEXBEM, TXPBEM, BEMLUM, TIMESWTEX. *(unverified)*: the order of a VP slot's
two operations (here vector first), EXP/LOG (as NV_vertex_program defines
them), the TXL/TXB level (source 1's x), the f16 truncation (RPCS3's model).

## Translation to SPIR-V

### Matched at build time (`rsxspv.lisp`)

Every RSX operation whose semantics is a result written from a lane map of
its sources is covered by SPIR-V tiles with the generic matcher
([isel.md](isel.md)): v4f32 operations (`OpFAdd` `OpFSub` `OpFMul` `OpFDiv`
`OpFNegate`, GLSL `FAbs` `Floor` `Sqrt` `InverseSqrt` `Exp2` `Log2` `Sin`
`Cos` `Pow`), comparisons to v4bool and `OpSelect`, instantiated from their
`DEFSPV` semantics and priced by the GPU cost model. The cheapest cover
becomes a branch of a generated emitter (`RSXSPV-PLAN-RSX-VPV` ...), C after
ctil.

Both sides are written with the same IEEE primitives, so a lane body
matches as it is (float constants are their bits). On the SPIR-V side,
under the environment the modules declare (NaNs and infinities preserved:
`SignedZeroInfNanPreserve` [FLOATCTL] where the device supports it), the
guards spelling IEEE behaviour out are the primitive's own behaviour
(`x / 0` is `fdiv`'s signed infinity, the square root of a negative number
`fsqrt`'s NaN), each an IEEE identity checked on samples (`isel_rsxspv`).
The RSX's own rules (MIN/MAX as `b < a ? b : a`, SGE as `b <= a`, the
precision clamps, RCC's range) are written around the primitives in
vp.lisp and fp.lisp; its transcendental functions use the local helpers
`fexp2` `flog2` `fsin` `fcos` `fpow` (src/core/shade.lisp).

**Pair policy.** The precision Vulkan allows an operation [VKSPEC] (division
2.5 ULP, transcendentals) is accepted for the RSX's, which is itself not
exact; the GPU tests compare within a tolerance. An undefined host result
never matches (`FMin` and `FMax` are undefined on a NaN, so they are covered
by a compare and a select; RSX `POW` is `2^(y log2 x)`, which is how the
RSX computes it).

Matched (51 of 112 operations; every covering verified against the RSX
semantics on 80 samples with zeros, infinities, NaNs and denormals):

| Slot | Operations |
|---|---|
| VP vector | MOV MUL ADD MAD MIN MAX SLT SGE SEQ SGT SLE SNE FLR FRC SSG SFL STR |
| VP scalar | MOV RCP RCC RSQ LG2 EX2 SIN COS |
| FP | MOV MUL ADD MAD MIN MAX SLT SGE SLE SGT SNE SEQ FRC FLR RCP RSQ EX2 LG2 LRP COS SIN POW DIV DIVSQ SFL STR |

The lane-wise steps around an operation are matched the same way. They
are a fragment source's modifiers (saturation, absolute value, precision,
negation) and a result's scale, half storage and precision. fp.lisp
writes them as lane functions (`DEFLANE`, src/core/shade.lisp), with IF
over comparisons and the bits through LOGAND. Their bodies are covered by
the float tiles together with the integer ones, the bitcasts between a
float lane and its bits, and GLSL `Trunc`. A parameter other than the
lane is the instruction's choice, a test on it is static, and the
generated emitter (`RSXSPV-LANE-<NAME>`) branches on it when the
instruction is translated. `isel_rsxspvlane` checks each cover against
its lane function on every choice and on special and random lanes.

The steps on whole vectors are matched with a vec4 kind. A source's
swizzle and modifiers (`VP-OPERAND-VALUE`, `FP-OPERAND-VALUE`) and a
result's masked, conditional write (`SHADE-WRITE-MERGE`, its condition the
lane function `SHADE-COND-LANE`) are vector functions (`DEFVEC`,
src/core/shade.lisp), and the interpreters call them. Their cover keeps a
vector a v4f32 id: VEC4-SWIZZLE is an `OpVectorShuffle` of the vector
with itself, VEC4-MERGE with a mask of choices an `OpVectorShuffle` of two
vectors, and a merge under the condition an `OpSelect` on the v4bool of
SHADE-COND-LANE (a :bool lane cover), merged under the mask. A VMAP's
lambda is covered as a lane. The selector and the mask are the
instruction's choices: the generated emitter (`RSXSPV-VEC-<NAME>`)
computes the literals from them. `isel_rsxspvvec` checks the shuffle and
the select against SPIR-V's own semantics on every selector and mask, and
each cover against its function on every choice. The register reads
themselves (a temporary, an input, a constant) stay the translator's.

### Written by hand (`rsxspvt.lisp`), and why

| What | Why |
|---|---|
| register reads (temporaries, inputs, constants, the half registers' packing), the choice of destination | where a value lives, not what it is |
| DP2/DP3/DP4/DPH/DP2A, DST, LIT/LIF, EXP/LOG, NRM, REFL, BEM | not lane maps (lanes read other lanes); written over `SPS-DOT` and composites |
| ARL | an integer result in the address registers |
| packing (PK*/UP*), DDX/DDY, texture samples | no SPIR-V semantics to match (images, derivatives, packing) |
| control flow | the VP's unstructured branches and calls become a dispatcher: a structured loop around a switch on the program counter, one case per basic block, an explicit return stack, a trip limit; straight-line code when there is no branch. The FP's IFE/LOOP/REP/BRK/RET/KIL are selections, loops, returns and kills in a body function |

### The stage interface

| | |
|---|---|
| vertex inputs | location i = RSX attribute i, a vec4 (the presenter's vertex input, `src/present/vertex.lisp`) |
| vertex outputs | o[0] Position; o[k] location k (k = 1..15), (0, 0, 0, 1) where the output mask leaves it out; point size o[6].x; clip distances o[5].yzw, o[6].yzw by `SET_USER_CLIP_PLANE_CONTROL` (LT keeps the negative side) |
| fragment inputs | WPOS FragCoord (y from the window height for a bottom-left origin); COL0 1, COL1 2 (the back colours 3 and 4 with two-sided lighting, by FrontFacing), clamped to [0, 1]; FOGC 5; TEX0..7 7..14; TEX8 15; TEX9 6; SSA ±1 from FrontFacing |
| fragment outputs | colour targets from R0 R2 R3 R4 (H0 H4 H6 H8 for 16-bit exports); FragDepth from R1.z with depth export; the alpha test as a discard |
| uniforms | set 1 binding 0: vertex constants c[0..511], parameters c[512] (point size, transform branch bits); set 1 binding 1: fragment parameters u[0] (alpha reference, window height), the program's constants from u[4]; dynamic offsets into the upload buffer, aligned to `minUniformBufferOffsetAlignment` |
| textures | set 0 binding u = fragment unit u, 16 + u = vertex unit u (pushed, or a set of the frame's pool without push descriptors: `src/isel/rsxvktx.lisp`); the kind and the shader's share of the format (BX2, signed, sRGB, unnormalised coordinates, alpha kill) come from the texture layer |

### Keys and caches

A module depends on the program and on an `RSX-SHADE-KEY`: the output mask,
clip planes, vertex texture kinds (vertex); shader control, texture
coordinate control, texture kinds and format work, two-sided lighting, flat
shading, the number of colour targets, the alpha test's function, the window
origin (fragment). `src/isel/rsxvkpg.lisp` keeps 64 modules per stage by
the hash of the program's code (fragment constants left out) and the key's.
Per draw it uploads the vertex constants and parameters and the fragment
program's constants (read from guest memory at their slots), and binds them.

## Translation to grv (`rsxgrv.lisp`)

`src/isel/rsxgrv.lisp` makes a fragment program into a graph of grv, the
run-time RVSDG ([RVSDG20], `src/core/grv.lisp`), for grv's back ends
(`grvrun.lisp`, `grvx64.lisp`). It has two halves.

At build time each ALU operation's lane function in `fp.lisp` is made
scalar (the vectors of `shade.lisp` split into components) and covered by
grv's kinds as tiles. The cover is the normal isel cover (`tile.lisp`); a
small set of identities (`*RSXGRV-REWRITES*`: `ldb` and `wrap` as masks,
`>=` and `>` as `<=`, the half conversions of a masked field, FNE's shape,
a rounding to the nearest integer as `f2i` of `fround`) lets it read the
core's forms, and `*RSXGRV-SPELLINGS*` spell a signed byte as `shl` and
`asr`. The test proves each identity by SAT; the rounding, which the
bit-blaster does not take, is derived in `rsxgrv.lisp` and checked on
IEEE's special values and random ones. LIT, LIF, PKG and UPG take the kind
`fpow` (shade.lisp's FPOW, the host's power); PK4 and PK16 `fround` and
`f2i`; UP4 the shifts. The
result is one plan per operation and component, written as code that makes
grv nodes.

At run time `(rsxgrv-fp-graph address control)` reads the program from
guest memory and makes the graph. It keeps the value of each register word
(R0..R63, the half registers' packing included), of the condition
registers, and of the flags killed, done and broken, as grv nodes. Then:

| RSX | grv |
|---|---|
| a source | `input` (index 4 i + c, i the FP-RUN input), `cbank` bank 1 (dword 2048 + 4 s + c, s the constant's slot), or a register's node; swizzle, negation, absolute value and precision as FP-OPERAND |
| a write | `select` on the lane's condition and the program's "on" value; scale, saturation, precision and setcc as FP-WRITE-RESULT; the condition register gets the register's result |
| H and R | a half write packs into its word (`f2h`, shifts, `or`); a half read of a value written as a half is `fquant16`, else `h2f` of the word |
| IFE | γ over the words the two sides write (at most 252 values) |
| LOOP, REP | θ over the words the body writes, its broken flag, the turn and aL; not unrolled, so the graph grows with the program and not with the count |
| BRK, RET, KIL | the lane's broken, done or killed flag; later writes see "on" = not done and not broken |
| TEX TXP TXB TXL TXD | `grv-sample` (2D; TXP projected; bias, level or the two gradients); BX2 after |
| DDX, DDY | `ddx`, `ddy` |
| outputs | R0 R2 R3 R4 (H0 H4 H6 H8 without control bit 6) at 4 t + c; depth R1.z at 16 when the control exports it; kill from the killed flag |

`(rsxgrv-fp-hash address control)` hashes the instruction slots (not the
constants) and the control. `(rsxgrv-fp-constants address banks)` writes
the constants into bank 1.

It refuses (`*RSXGRV-WHY*`, `rsxgrv-why-say`) CAL; TEXBEM, TXPBEM, BEMLUM
and TIMESWTEX; a program with no end bit; IFE
and LOOP nesting deeper than FP-RUN keeps; more values than a region
takes; a full grv arena.

`isel_rsxgrv` runs each program by FP-RUN on one SHADE per lane and as a
graph by GRVRUN on eight lanes, with the same inputs (random values and
IEEE's special values), and compares the presenter's outputs, R0..R5, the
condition registers and the kill masks bit for bit: each operation alone,
60 random programs, nested IFEs, LOOP and REP with BRK and aL, a BRK in an
IFE of an inner loop that the outer loop runs again, KIL, RET, derivatives
against the quads' differences, and samples against the default hooks.

FP-RUN's limit of 65536 steps (`src/sys/ps3/raster.lisp`) is the interpreter's own
guard against a program that does not end; the graph and its compiled code
have none: a loop's turns are its counts (at most 255 a loop, 4 loops
nested), so a graph always ends. A program that reaches the limit in FP-RUN
(more than 65536 instructions run) gives other outputs than its graph.

### Vertex programs (`rsxgrv-vp-graph`)

`(rsxgrv-vp-graph program start limit)` makes the vertex program of the
544 slots in `program`, run from `start` with VP-RUN's `limit` of
instructions, into a graph that gives VP-RUN's outputs bit for bit.

At build time the operations of both slots are covered as the FP's are.
The same `define-rsxgrv-plans` runs on `rsx-vpv` and `rsx-vps`: `VP-SRC`
and `VP-SRCX` are the leaves, and `VP-VEC-WRITE` and `VP-SCA-WRITE` the
writes. That covers 21 vector and 11 scalar operations, with vp.lisp's own
precision: RCC's clamp, EXP and LOG as NV_vertex_program defines them, and
LIT's power with its clamped exponent. A source's swizzle, absolute value
and negation are `VP-OPERAND-VALUE`'s lane, taken from its `DEFVEC`. The
cover reads `COND` as the IFs it is. Written by hand, and why:

| What | Why |
|---|---|
| ARL | an integer in the address registers. `fcvt-to-int :rdn` saturated at ±2^62 and wrapped to 32 bits: below 2^31 in magnitude `f2i` of `ffloor` (exact there); above, the value is whole and its low 32 bits are the significand shifted left by the exponent less 150, negated for a negative value; from 2^55, an infinity or a NaN (exponent 255), 0. Checked on the conversion's edges |
| TXL | a sample: unit 16 + n, 2D, the level the coordinates' w |
| the writeback | where a value goes: saturation, the mask, the conditional lanes (`SHADE-COND-LANE`), the temporary, the output or the condition register as `VP-WRITE-VEC` and `VP-WRITE-SCA` choose |
| the flow | below |

At run time the state is VP-RUN's registers as nodes: R0..R63's words,
o[0..15] (`SHADE-RESET`'s (0 0 0 1) at first), the two condition registers
and the two address registers. Each lane also has three values:

* on: the lane runs this slot;
* pend: where a lane that is not on goes on. This is a slot, `+RV-RET+`
  when it returned from its frame, or `+RV-NONE+` when it is done;
* steps: the instructions it has run.

| RSX | grv |
|---|---|
| a source | a temporary's node, `input` (4 i + c), `cbank` bank 0 at dword 4 c + k. Through an address register the index is a node, `(a + csrc) mod 512` (a call out on the CPU: `grvx64.lisp`); a direct index past 467 reads 0 |
| an instruction | the vector operation, then the scalar one, which reads what the vector one wrote. Neither runs when its condition test can never hold (cct with condition 0) |
| a write | `select` on the write's condition and on |
| BRI, BRB | the lanes that take the branch are no longer on, and their pend is the target (past slot 543: done). At a branch's target, the lanes whose pend it is are on again. BRB reads the transform branch bits as parameter word 0, a uniform value |
| a backward branch | a loop from its target (the head) to the last slot that branches back to it: a θ. It carries the values its code (and the code it calls) may write, and on, pend and steps. It goes on for the lanes that branched back to the head. Loops must nest |
| CAL, CLI, CLB | the callee's frame, inlined at the call: its slots reachable from the target, translated with the calling lanes on. The lanes that return go on after the call. VP-RUN's stack of 16 bounds the inlining: a deeper call ends the lane, as VP-RUN does. A call with the end bit ends the lane before the callee runs |
| RET | in a callee: returned; in the program's own frame: done |
| the end bit, slot 544 | done |
| VP-RUN's limit | where the instructions translated so far may reach the limit (in and after a loop), each slot first ends the lanes whose count has reached it |
| the outputs | o[k].c at 4 k + c, all 64 |

Calls are inlined, not made a region, for three reasons:

* A call can return from any slot its code reaches. A frame is a set of
  slots, not a range, so it does not fit a γ.
* A call's lanes differ from its caller's. Inlined, the callee runs under
  its own on value and its graph folds with the caller's constants.
* VP-RUN's stack makes a recursion bounded, so the inlining is exact: at
  most 16 frames deep.

Branches are predication, not γs. A VP's branches go to any slot, so
they do not nest as IFE does. One on value and one pend value per lane
express any forward branch exactly, and loops become θs.

Refused (`*RSXGRV-WHY*`), with VP-RUN as the fallback:

* BRA, which branches to the address register's value: a computed slot
  per lane;
* loops that overlap without nesting;
* loops and calls nested deeper than 31;
* a graph past grv's capacity, or more than 32768 slots translated with
  the calls inlined;
* more values changed than a θ holds;
* an operation with no cover. There is none today: PSH and POP are VP-RUN's
  no-ops.

`(rsxgrv-vp-hash program start limit)` hashes the 544 slots, the start
and the limit. `(rsxgrv-vp-constants constants banks)` writes c[0..467]
into bank 0 and c[468..511] as 0.

The software presenter (`src/present/swlanes.lisp`, the RSX's hooks in
`src/sys/ps3/rastergrv.lisp`) compiles a draw's vertex program the way it
compiles its fragment program: once per hash, in a table that empties with
the code region. The rasterizer shades eight
vertices a call (`PRESENT-SW-VERTEX-LANES`), one frame of lanes. Below
AVX2 the build's class runs that frame as two groups of four. Each lane's
inputs are staged as `PRESENT-SW-VERTEX` stages VP-RUN's. A refused
program runs on VP-RUN, one vertex at a time.

## The PS Vita's programs (`ISA.USSE`, `ussegrv.lisp` -> `grvspv.lisp`)

The SGX543's USSE programs (src/isa/usse/README.md) are 64-bit words over
banks of 32-bit registers, read in a type per operand. Facts from
[SCARLETNX] and [VITA3K] (refs.md).

| Where | What |
|---|---|
| `src/isa/usse` | the state, the operand model, 54 encodings and their semantics, `usse-run`, the GXP format (`gxp-parse`, `gxp-run`) |
| `src/isel/ussegrv.lisp` | build-time USSE -> `grv` covering (`ussegrv-plans`: 32 of 57 operations covered by `grv` tiles) and run-time GXP/code -> `grv` RVSDG translator (`ussegrv-translate-graph`, `ussegrv-code-graph`) |
| `src/isel/grvspv.lisp` | shared `core:grv` -> SPIR-V back end (`grvspv-compile-stage`) |
| `src/isel/gxmvk.lisp` | GXM Vulkan presenter; translates GXP programs via `ussegrv-translate-graph` + `grvspv-compile-stage` and caches Vulkan shader modules by key |

Interface (the contract with the presenter's draws, `src/isel/gxmvk.lisp`):
attribute parameter i (its rank among the attributes) at location i (vec4
floats) into PA; the varyings at ScarletNX's locations (colour 0 1, colour
1 2, fog 3, texture coordinates 4-13); Position from O0-3 through the
viewport's z (`z' = zscale z + zoffset w`; or z as it is when the key's
`usk-depth-form` is 1, the viewport's depth range then the transform), or
from window coordinates when the viewport is off; the colour at location 0; each container's
uniform buffer (0-13, 14 the default) into SA from the draw's data block
(set 1 binding 2, a storage buffer: the buffers' word offsets, the
viewport's z, its state and the pass's size, then the words); textures in
set 0, a fragment program's unit u at binding u, a vertex program's at
16 + u.

Not done: SOP2M, SOP3, VLDST, the SMP gathers and queries in
SPIR-V (the interpreter has them); integer vertex attributes; the call and
return. A program that reads its pixel's colour (GXP flag 7) starts with it
in O0 in its output type, read as input attachment 0 (set 0 binding 20,
colour target 0 read in place: VK_KHR_dynamic_rendering_local_read,
`usk-local-read`); on a device without it it is refused
(why 33). A program with one of them gets no module, and the
module's failure code says which (`ussegrv-say-why` names it).

| Test | What |
|---|---|
| `usse_sem`, `usse_prog`, `lower_usse`, `usse_gxp` | the decoder, the encodings against Vita3K's patterns, each instruction on values, a program evaluated and lowered, a GXP program parsed and run |
| `isel_ussespv` | the plans, each against the USSE semantics on samples |
| `lower_ussespv`, `isel_ussespv_val` | the translator lowered to C, its modules through `spirv-val` |
| `isel_ussespv_gpu` | three programs on 64 invocations: the interpreter against the device |

## The Switch's programs (`ISA.SM53`, `grvxl.lisp`)

The translator is generated from SM53's description (`define-spv-translator`,
`src/isel/spvxl.lisp`); the build's instance is `MXSPV` in
`src/sys/nx/gpuvk-sm53.lisp` (step 9f), its modules made by `src/sys/nx/gpuvk-prog.lisp`. What a draw gives it:

| Part | Where |
|---|---|
| program group | the abstract state's `PROGRAM`, one element for each shade-stage: `IDENTITY` the program's GPU address (slot 1 or 5), `PREFIX` a program that runs first in the same stage (slot 0, NVN's VertexA) |
| interface | `AIN` and `AOUT` are register files of 256 words (`src/isa/nvsass/sm53-state.lisp`); `MX-SPH-IFACE` (`src/dev/gpu/nvgpu/sph.lisp`) maps each word that the header names onto a `SHADE-IFACE` slot; a word with no slot is refused (reason 10) |
| vertex inputs | generic vector v (0x80 + 16 v) is the attribute at location v, as the state's vertex attribute v |
| vertex outputs | the position (0x70), the point size (0x6c), generic vector v as the varying at location v |
| fragment inputs | FragCoord (0x70-0x7c, 1/w at 0x7c); generic vector v as the varying at location v, flat, smooth or noperspective; a smooth word is the value times FragCoord.w |
| fragment outputs | registers at the end: four for each enabled colour target, then the sample mask, then the depth |
| dual vertex program | one module, two parts (`PARTS`): VertexA's end goes on to VertexB; the header is B's with the union of the maps (`MX-SPH-DUAL`, unverified) |
| constant banks | a storage buffer, set 1 binding 2 (the draw's data block, `host-vkp-bind-gcn`): entry 18 g + b (bind group g, bank b) at words 2 e (the bank's first word) and 2 e + 1 (its words); a word past them reads 0 |
| textures (step 9g) | TEXS, TLDS, TLD4S, TEX and TLD (`src/isa/nvsass/sm53-tex.lisp`) read the handle word OFFSET of the file `TH` (`:io :handles`) and call the core's `SHADE-TEX-SAMPLE`, `-FETCH` and `-GATHER`, one component each; the tiles of `spv.lisp` write one image instruction for a block's four components. Each handle word the module reads is a unit of set 0: the fragment stage's units 0-15, the vertex stage's 16-19. At the draw, the handle is word OFFSET of the stage's constant bank that `SET_BINDLESS_TEXTURE` selects; its TIC and TSC entries give the texture and the sampler (`MX-DERIVE-TEXTURE`). A unit that is not made refuses the draw (reason 7), and an integer texture too (reason 8) |
| cache | `src/core/gfx/progs.lisp`: by address, prefix, stage and key; good while its bytes hash the same (on a 4096-bucket alias where the full span hashes unchanged, `PROGS-CHECK` refreshes the entry's serial via `TEXCACHE-RANGE-NOW`; truncated hashes still invalidate on range-invalid buckets). An entry keeps its module's units (`PROGS-UNIT`: the handle word, the sample's flags and dimension) |

## Tests

| Test | What |
|---|---|
| `rsx_vp`, `rsx_fp` | decoders on every operation, listings of one game's programs (`tests/isa/rsx/gameprogs`), the interpreters (branches, loops, aliasing) |
| `isel_grvspv_gfx` | `grvspv.lisp` Vertex and Fragment graphics stages (inputs, outputs, built-ins, `cbank`, `sample` dims/LOD/shadow/unnorm, `ddx`/`ddy`, `kill`/`demote`, stage refusals) through `spirv-val` |
| `isel_rsxspv_val` | 112 modules (every operation, control flow, precisions, texture kinds, state variants, reference game programs) via `rsxgrv` -> `grvspv` through `spirv-val` |
| `lower_rsxspv` | `rsxgrv` -> `grvspv` lowered to C on reference game programs |
| `isel_rsxspv_gpu` | 52 random and structured programs, the interpreters against the device (compute harness, `tests/isel/gpurun.c`) |
| `present_gpu`, `present_texgpu` | frames drawn with translated programs on the device |
| `isel_rsxgrv` | fragment programs as graphs against FP-RUN, and vertex programs against VP-RUN: each operation, ARL's edges, random dual-issue programs, loops, calls, recursion past the stack, an entry inside a loop, the limit, random flow; on grvrun's eight lanes, bit for bit |
| `isel_rsxgrv_vp` | the same kinds of vertex program compiled by `grvx64.lisp` at the build's x86-64 level and run eight lanes a call, against VP-RUN word for word |
| `isel_rsxfp_tiles` | the RSX as a host: every tile of both programs (`src/isel/rsxfp.lisp`) as an instruction, run by FP-RUN and VP-RUN on edge and random values |
| `isel_grvrsx_vp` | vertex programs through `grv` and back (`rsxgrv.lisp`, `grvrsx.lisp`), both run by VP-RUN: the outputs bit for bit; the refused ones counted by the kind with no form |
| `present_swgpu_grv`, `present_swgpu_grv_reset` | the software rasterizer's frame with both programs compiled, byte for byte the interpreters'; the reset compiles them again |
| `lower_recurse`, `lower_condmod` | the ctil fixes the translator needed |
| `lower_sm53spv`, `isel_sm53spv_val` | SM53's translator: stage programs with their interfaces (`SM53IO`: ALD, AST, IPA, the colour from registers, a dual vertex program, an unmapped word; TEXS, TEX with two units, TLDS and TLD4S), through `spirv-val` |
| `isel_sm86spv_core_val`, `sm86_host` | SM86's translator core (`src/isel/guest-sm86.lisp`, `src/isa/nvsass/sass128-host.lisp`): 32-word SPH v4 vertex/dual-VS/fragment interfaces, combined modifiers, bindless handle tracking (`TXQ.B`, `TEX.B`, `TLD4.B`) and refusals, through `spirv-val` |
| `isel_handles` | The bindless handle tracker made from a GPU ISA's description (`src/isel/handles.lisp`, `define-handle-tracker`; SM53's in `src/sys/nx/gpuvk-sm53.lisp`), on SM53 programs: immediates, constant bank words (LDC by RZ, by a register, `dyn`, size 5), their sums and ORs, guards, two predecessors |
| `present_mxdrawt`, `present_mxdraw` | the Switch's first draws: translated, cached, a dual vertex program, a branch refused, a textured draw (TEXS by a bound handle), a handle with no header refused |
| `sm53spv_corpus` | local only: the build's translator on a ScarletNX shader corpus (`XSPE_TEST_SM53_CORPUS`), counts |

## Open

Fixed-function fog in the fragment epilogue; `SET_TEX_COORD_CONTROL`'s 2D
mask and centroid; the pixel centre of `SET_SHADER_WINDOW`; point sprites;
denormals (the GT 1030 cannot preserve them); VP PSH/POP; FP TEXBEM and
friends; VP BRA in grv (a computed target per lane).
