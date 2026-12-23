# The abstract graphics state

## Index

* [Form](#form)
* [The machine](#the-machine)
* [The model](#the-model)
  * [Combining](#combining)
  * [Combine stages](#combine-stages)
  * [Texels](#texels)
  * [Formats and layouts (`texfmt.lisp`)](#formats-and-layouts-texfmtlisp)
* [A GPU with a CPU assist (the Voodoo)](#a-gpu-with-a-cpu-assist-the-voodoo)
* [Rasterization rules](#rasterization-rules)
* [Exactness](#exactness)

One model of rasterization, in the core (`src/core/gfx/gfx.lisp`, with the
formats and layouts of `texfmt.lisp` and the programmable stages of
`shade.lisp`, [shade.md](shade.md)), that every GPU writes: the guests'
(the RSX, the PS1's GPU, the PS2's GS) and the host's (Vulkan, whose
commands are described by their effect on it, `src/isa/vk`). A guest's
command says what it means there; whoever consumes the state draws it: a
guest's reference rasterizer (the PS1's reads it, `src/isa/psxgpu/raster.lisp`),
the one presenter on Vulkan (`src/present`). Nothing in it names a GPU:
a concept is named by what it does, and its documentation says which GPUs
have it.

A host API whose calls set a state (SceGxm, Direct3D 8) is described the
same way, its calls as instructions on that state and the state derived
as this one: `src/core/callplan.lisp` (`defcallapi`, `defapicmd`) holds
the one planner that inverts them, the calls that give the places a
presenter wants (`call-state-plan`, `call-op-plan`, `define-api-calls`).
Each call it solves keeps every earlier want, those the state met before
any call included: one call that gives two places (Direct3D 8's FVF gives
the colour and the texel coordinate) is solved for both.

## Form

```lisp
(setf (gs depth test) 1)              ; field TEST of group DEPTH of the state GFX
(setf (gs immediate 2 color) c)       ; element 2 of an indexed group
(gs scissor count)                    ; the element count of a counted group
(gfx-code combine-color destination)  ; a canonical enumerant
(gfx-draw gfx kind count 1 0 0 0)     ; an operation: a draw of the current state
```

A group is either *baked* (a pipeline holds it: `:part` says which part of
Vulkan's graphics pipeline library) or a *binding* (held per draw: buffers,
textures, immediate vertices, the render targets' memory) or an *event*
(the last draw, the last clear). A baked field that Vulkan has as fixed
function is set by a dynamic-state command or a pipeline; one it does not
have (the combine equation, the mask bit, dithering, fog, the alpha test)
is a key of the presenter's own shaders: `src/isa/vk/cost.lisp`'s planner
says so for every field (`:shader-key`).

## The machine

The graphics state is a machine, declared the way an ISA is:

- `(defgpu gfx :state gfx)` names it and its state type.
- Every field of the state is a register of `defregs`. `(find-regs 'gfx)` lists them: file `group-field`, with the group's element count when the group is indexed, and the width of its type (an enumeration's code is 8 bits; an f32 register holds a single-float).
- Its operations are `defgfxop`s, each a function `gfx-<op>` of the state whose body is its meaning:

| Operation | Meaning |
|---|---|
| `draw kind count instances first vertex-offset first-instance` | a draw of the current state (kind `direct` or `indexed`) |
| `draw-indirect kind buffer offset draw-count stride` | draws whose parameters are in a buffer |
| `clear aspects attachment r g b a depth stencil x y width height` | a clear of a rectangle of the targets |
| `clear-masked ... mask ...` | a clear of the colour channels in `mask` only |
| `flip buffer address width height pitch format` | an image in guest memory shown: a display buffer |
| `dispatch x y z` | a compute workgroup grid dispatch (`(x, y, z)` groups) with the current compute program and bindings |
| `dispatch-indirect buffer offset` | a compute dispatch whose `(x, y, z)` grid dimensions are read from `buffer` at `offset` |
| `texel format address` | a texture's texel, read through its format: its canonical value |
| `vertex-element format address` | a vertex attribute's element, read through its format |
| `write-back format address` | a target's pixel, stored in guest memory, as the guest reads it back |

A guest front calls the operations: the RSX's draw, clear and flip methods, the PS1 GPU's and the GS's primitives. A host command whose `definsn` calls one makes that operation, with the parameters its call fixes. `vkCmdDraw` is a `draw` of kind `direct` and vertex offset 0. `vkCmdDrawIndexed` is one of kind `indexed`. `vkCmdClearAttachments` and `vkCmdBeginRendering` (a load op) make a `clear`. `(vk-op-plan 'draw :kind k ...)` in `src/isa/vk/cost.lisp` picks the cheapest such command. An operation that no command makes (`flip`, `clear-masked`) is the presenter's own, at run time.

The last three are the format primitives (`defgfxread`: they read, through a format, and change nothing). Their meaning is a texel's canonical value, four single floats r g b a: each channel's field through its kind, or the channel's constant (`texfmt-texel`, made once every format is registered). Each one is matched per guest format at build time, for its uses: texel for `:texture` and `:shadow`, vertex-element for `:vertex`, write-back for `:color` and `:depth`. The match picks the Vulkan format and the transform (a copy, a byte swap or a repack) by cost, through `vk-plan`, which `vk-op-plan 'texel :format code` returns. rsx_fmtdiff runs every RSX plan against the meaning: random guest texels through the transform, both sides read as canonical values, the host's through the view swizzle. A unorm or snorm that a plan widens or narrows may be one host step off.

## The model

| Concept | Groups | RSX | PS1 GPU | GS |
|---|---|---|---|---|
| primitives | `primitive topology`, `immediate` vertices or `vertex-binding`/`vertex-attribute`/`vertex-buffer`/`index` | arrays and indices in memory, quads, polygons | immediate: triangles (a quad a strip), lines, `rectangle-list` | immediate: one point, line, triangle or `rectangle-list` (a sprite) per kick |
| coordinates | `coordinates` (offset, fractional bits, perspective), `viewport` | clip space through the viewport | pixels, the drawing offset added | 12.4, XYOFFSET subtracted; ST/Q or UV |
| shading | `raster shade-model`, `fog` | flat or smooth | Gouraud | IIP; FOG with FOGCOL |
| programs | `program`, `shade.lisp` | vertex and fragment programs | (fixed function) | (fixed function) |
| textures | `texture`, `sampler` | 20 units, formats of `isa/rsx/format.lisp`, swizzled (morton) or linear | unit 0: the page, 4/8-bit CLUT or 15-bit, the window as `region-repeat`, texel 0 not drawn | unit 0: TEX0's PSM in local memory (`gs-swizzle`), CLUT (CSA), TEXA, CLAMP's four modes, TFX/TCC |
| tests | `alpha-test` (with `fail`), `depth`, `stencil`, `stencil-face`, `scissor` | all | the drawing area | ATE/ATST/AFAIL, ZTE/ZTST, SCISSOR |
| blending | `blend` (Vulkan's factors and ops), `combine` ((A - B) * C >> 7) + D | `blend` | `combine`: its four modes | `combine`: ALPHA, PABE (`select`), COLCLAMP (`clamp`) |
| the mask bit | `mask-bit force`, `test`, `pass` | - | E6h's set and check | FBA; DATE/DATM |
| dithering | `raster dither`, `dither-matrix` | dither enable | E1h bit 9 on shaded/modulated primitives, the fixed matrix | DTHE on 16-bit buffers, DIMX |
| writes | `blend write-mask` (channels), `write-bits` (bits), `depth write` | colour mask | - | FBMSK, ZMSK |
| targets | `color-target`, `depth-target` (formats), `attachment`, `depth-attachment` (address, pitch, `layout`), `pass` | surfaces in memory (linear or swizzled) | VRAM: `a1b5g5r5` at 0, pitch 2048 | FRAME, ZBUF: PSM in local memory |
| lines | `raster line-skip` | - | - | SCANMSK |

The PS Vita's GPU (src/isa/gxm, derive.lisp) writes the same groups from
SceGxm's state: colour target 0 and the depth target (layouts `linear`,
`tile32`, `morton-yx`), the viewport (a negative height flips y; the depth
range [0, 1], as the translated vertex program applies the z offset and
scale itself; the pass when the viewport is off), the region clip as scissor 0, both stencil
faces, blend 0, and the textures' units 0..15 (fragment) and 16..19 (vertex).

The DS's 3D engine (src/isa/ndsgx, render.lisp) says each polygon of its
render list as a draw: up to 10 `immediate` vertices (a clipped polygon)
with their `w` for perspective-correct interpolation, topology `polygon`,
texture 0 in one of its seven formats, the texture functions `toon` and
`toon-highlight`, the alpha test, blend 0, depth less or equal, fog with
source `depth-table`, rules `nds-spans`. Its polygon IDs (translucency,
edges, shadows) and tables stay its own; its reference rasterizer reads
both.

The GameCube's GX (src/isa/gx, derive.lisp) writes its TEV as `tev-stage`
(up to 16 stages in GX's own codes: d + ((1 - c) a + c b) + bias times the
scale, or a compare; konst, swap tables, the rasterized channel, the texel),
`tev-swap` and `tev-alpha` (two compares joined); the depth test, blend 0 or
the logic op, culling and scissor 0. Envshade's GX mode (src/present/envgx.lisp)
draws them in integers, as its reference rasterizer computes them; the
registers' first values, the constants and the alpha references are the
draw's data.

The Switch's Maxwell 3D engine (src/isa/sm53, draw.lisp, fmtgfx.lisp,
tic.lisp) derives its state from a channel's 3D registers at each draw and
clear: up to 8 colour targets (via `SET_CT_SELECT`) and the depth target
(layouts `linear` or `block-linear`, `tile-mode` holding log2 of the block's
GOBs high and deep) with the surface clip as `pass`; up to 16 viewports
(scale/offset transform or the surface clip when off, `z-clip` as
`depth-negative-one`, `-y` swizzle flipping `y`, window origin as
`coordinates origin-bottom` and `origin-height`) and 16 scissors (`0..65536`
when off); `raster` (`discard`, `depth-clamp`, `depth-clip`, `cull-mode`,
`front-face` inverted by `flip-y`, front and back `polygon-mode`, smooth or
aliased `line-width`, `provoking-vertex`, `point-size`, rules `vulkan`),
`depth-bias` (enabled per front polygon mode), and `multisample`; `depth`
(with bounds), `stencil` and two-sided or mirrored `stencil-face`, and
`alpha-test`; `blend` (up to 8 targets, per-target or common equations,
per-target or single write mask), `blend-constant`, and `logic-op`;
`primitive`, up to 16 `vertex-binding`/`vertex-buffer` streams (limit on
GM20B, size on GA10F), up to 32 `vertex-attribute` slots (0..31; `fmtgfx.lisp`
texel formats with R/B swap), `index`, `program` (vertex with VertexA
`prefix`, fragment, tessellation, geometry, compute), 90 `constant-buffer` slots (cbuf.lisp), and `texture` /
`sampler` units from the channel's TIC/TSC pools (tex.lisp).
Modern GPUs (Maxwell, Ampere, Vulkan, D3D12) also share five backend-neutral
concepts in the state: per-viewport coordinate swizzles (`viewport swizzle-x`
through `swizzle-w`, `viewport-swizzle` in `VK_NV_viewport_swizzle` order,
defaulting to `+x +y +z +w`), conservative rasterization (`raster conservative`:
`disabled`, `overestimate`, `underestimate`), transform feedback / stream-out
(`stream-out enable` and up to 4 `stream-out-buffer` targets with guest
`address`, host `buffer`/`offset`/`size`, and `stride`), conditional rendering /
predication (`condition`: `mode` `always`, `never`, `non-zero`, `equal`,
`not-equal`, with `invert` and guest `address` or host `buffer`/`offset`), and
compute dispatches (`dispatch` event with `x`/`y`/`z`, `base-x`/`base-y`/`base-z`,
dynamic workgroup `block-x`/`block-y`/`block-z`, `shared-memory`, and indirect
`buffer`/`offset`, driven by `gfx-dispatch` and `gfx-dispatch-indirect`).
The Xbox's NV2A (src/isa/nv2a, kelvin.lisp) writes its register combiners as
`rc-stage` (up to 8 general stages: the colour and alpha input and output
words and the two constants of each stage, in the Kelvin class's own words)
and `rc-final` (the final combiner's two input words, its constants, the
COMBINER_CONTROL flags, the texture stages' program, their inputs and the dot
product mapping). src/isa/nv2a/combine.lisp gives the arithmetic of these
words.

### Combining

Vulkan's blending (`blend`: source and destination factors, an operation)
is what the RSX has. The PS1 and the GS blend by one equation on the
target's channels as stored, integers:

    C = ((A - B) * C' >> 7) + D,  A, B, D in {source, destination, 0},  C' in {source alpha, destination alpha, FIXED}

with 128 as 1.0, then clamped to the channel (or wrapped: the GS's
COLCLAMP off). The PS1's semi-transparency modes are four of its cases
(the shift is a floor, so B/2+F/2 = B + ((F - B) * 64 >> 7) exactly):

| PS1 mode | A | B | C' | D |
|---|---|---|---|---|
| 0: B/2 + F/2 | source | destination | 64 | destination |
| 1: B + F | source | 0 | 128 | destination |
| 2: B - F | 0 | source | 128 | destination |
| 3: B + F/4 | source | 0 | 32 | destination |

A guest's description declares the equations it can state
(`gfx-declare-combines`; the PS1's four in `src/isa/psxgpu/gp0.lisp`). A GPU
host that plans each one when the presenter is built reads them
(`*gfx-combines*`): the PICA's blend unit (`pica-blend-match`,
`src/isel/pica.lisp`, used by `src/present/pcraster.lisp`),
matched by one search (`config-match`, `src/isel/prove.lisp`) against the
guest's stored channel (`gfx-combine-channel-form`): proved by SAT, or by
exhaustion where the host's form has float conversions the prover does not
take and the domain is every input.

`select`: every pixel, or only those whose source alpha's top bit is set
(the GS's PABE; on the PS1 a textured pixel's texel bit 15, its 1-bit
alpha in `a1b5g5r5`).

### Combine stages

A fixed-function colour combiner (the Voodoo's TMUs' texture combine units
and its colour and alpha combine units, the N64's colour combiner) is a
list of `stage`s, each one equation per channel on values in 0..1:

    out = clamp((A - B) * C + D),  C as 1 - C with c-complement,  out as 1 - out with invert

with A, B, C, D of `combine-source`: `zero`, `one`, `shade` (the iterated
colour), `texel0`, `texel1`, `constant0`, `constant1`, `previous` (the
stage before), `depth`, `lod`, `lod-fraction`, `w`, and each colour's
`-alpha` (its alpha in every channel). Colour and alpha have their own
operands. `stage count` 0 means no stages: TEXTURE 0's `function` then
says what a texel does (the PS1, the GS). The Voodoo's: its last TMU's
texture combine is stage 0 (other = `zero`, local = `texel1`), TMU0's next
(other = `previous`, local = `texel0`), then fbzColorPath's (other: `shade`,
`previous` or `constant1`; local: `shade` or `constant0`); A is other or
`zero`, B local or `zero`, D `zero`, local or its alpha
(src/isa/voodoo/sem.lisp). The Voodoo's factor is complemented when its
reverse-blend bit is 0 ([SST1] 5.16): c-complement is NOT reverse-blend.
The hardware's arithmetic (9-bit signed difference, the factor plus one,
truncation) is the reference's (src/isa/voodoo/raster.lisp); `stage`
states only what is combined.

Around the stages: `chroma-key` (a pixel whose colour equals the key is
not drawn), `stipple` (a 32-bit mask, rotated each pixel or indexed by
position), `fog` with `source` (a vertex's fog, the `fog-table`, the
iterated alpha, depth or w) and the Voodoo's controls `add-zero`,
`mult-zero` and `constant`; `fog-table` is 64 entries of a factor (8.0)
and a step to the next (6.2), indexed by the exponent and high mantissa
bits of the W-buffer's float. `depth kind`: `z`, or `w-float` (1/w as a
4.12 float: the Voodoo's W-buffer, [SST1] 5.19); `depth source-constant`
tests `depth constant` (zaColor) instead of the pixel's. `raster
dither-rule`: `add` (the matrix value added to the 8-bit channel, then
truncated: the PS1's) or `ordered` (the channel scaled to the narrow
levels against a threshold: the Voodoo's), `dither-size` 4 or 2.
`coordinates origin-bottom` with `origin-height`: y grows up (fbzMode bit
17). The blend factor `color-before-fog` is the source colour before the
fog unit (the Voodoo's A_COLORBEFOREFOG, a destination factor).

### Texels

A texture is a format (`texfmt.lisp` code), an address, a layout, a pitch
and a size, with `kind` (`none`, `d2`, `d3`, `cube`, `d2-shadow`,
`cube-shadow`, `d2-array`, `cube-array`, `d2-array-shadow`,
`cube-array-shadow`, `buffer`; 1D is `d2` with height 1, 1D array is
`d2-array` with height 1), mipmap and array subresource range (`levels`,
`base-level`, `layers`, `base-layer`), and multisample count (`samples`,
default 1). Indexed formats (`index4`, `index8`, `index8h`, `index4hl`,
`index4hh`) look up a CLUT (`clut-format`, `clut-address`, `clut-offset`:
the GS's CLUT buffer holds what was loaded from local memory; a presenter
uploads the buffer, or makes the loads itself from its own copy of local
memory: `gs-clut-loaded-elsewhere`). What a texel does: `function` (modulate: Ct * Cf >> 7,
saturated; decal; highlight; highlight2), `use-alpha`; `zero-discard` (the
PS1's texel 0000h), `alpha0`/`alpha1`/`black-clear` (the GS's TEXA for
formats without a full alpha). Coordinates wrap by `sampler`'s address
modes: Vulkan's, the RSX's, and `region-clamp` (to [U0, U1]) and
`region-repeat` ((u AND U0) OR U1: the GS's REGION_REPEAT, the PS1's
texture window with U0 = NOT mask and U1 = offset AND mask).

### Formats and layouts (`texfmt.lisp`)

The rasterizers' formats are little-endian words, codes #x13000 and up:
`a8b8g8r8` (PSMCT32), `x8b8g8r8` (PSMCT24), `a1b5g5r5` (the PS1's VRAM
pixel, PSMCT16 and PSMCT16S), the index formats, `d32`, `x8d24`, `d16`.
Layouts: `linear` (rows `pitch` bytes apart: VRAM), `morton` (the RSX's
swizzled textures), and the GS's local memory `gs-swizzle` (`-s` PSMCT16S's
block order, `-z` the Z formats', `-zs` PSMZ16S's), whose addresses are
`texfmt-gs-addr32/16/8/4` [GSUM], checked against [PCSX2]'s tables.

## A GPU with a CPU assist (the Voodoo)

A model of role `:gpu` (core/model.lisp) is a graphics host that does not
run the guest's CPU. The Voodoo (src/isa/voodoo) is the first. It has no
form for some of the guest's operations, and some it does at a higher cost
than the build's CPU host (`XSPE_HOST`: x86-64, i386, ppc, any). The plan
for a guest operation is therefore a hybrid: a part on the GPU, a part on
the CPU, and the bus between them. Both parts are described forms with a
cost; nothing is a hand-written path:

| side | its forms | its cost |
|---|---|---|
| GPU | DEFVD register writes (src/isa/voodoo/sem.lisp) | src/isa/voodoo/cost.lisp, graphics clocks |
| CPU | the guest-side Lisp of the same meaning (the gfx state's own semantics: the PS1's CLUT lookup, the plane equations, a blend's arithmetic) | the CPU host's cost model (`:role :cpu`, e.g. src/isa/x86/cost/*.lisp, src/core/cost/generic.lisp) |
| bus | a PCI write of a word (`:pci-write`), a texel download (`:texel-download`), an LFB read | cost.lisp, 33 MHz PCI over the core clock |

The planner prices each split and takes the cheapest that is exact (or
refuses with the reason). The candidates, and why:

- **Triangle setup.** The SST-1 takes start values and gradients
  ([SST1] 5.7-5.10); the Voodoo2 can also take vertices (`sSetupMode`,
  [V2SPEC]). On the SST-1 the CPU computes the plane equations: about 30
  multiplies and one divide a triangle on the host's model, plus 25 to 30
  PCI words. On the Voodoo2 the setup unit costs `:setup` (7 clocks) and
  fewer words. The planner compares these; on a fast host and the SST-1 the
  CPU part is the only form.
- **Palette expansion and texture conversion.** The Voodoo samples only
  its own formats (format.lisp: no 4-bit CLUT index, no PS1 15-bit
  ABGR1555). The CPU side expands the index through the CLUT and repacks;
  the cost is the host's per-texel cost plus `:texel-download` for each
  texel. The planner must also price the alternative (an 8-bit palette
  texture, format P8, when the model has it) and keep a converted texture
  while its source is not written again.
- **A blend or combine with no form.** First the GPU's own sequences: a
  search over several passes of the same primitive (src/present/vdraster.lisp,
  vp-blend-search). The PS1's B - F is three passes: 255 - B with a
  white source and factor one-minus-destination, then + F, then 255 - x
  again; exact on all 65536 pairs. When no sequence exists, the CPU side:
  an LFB read of the covered pixels, the guest's equation on the CPU, an
  LFB write; priced at the pixel count times (LFB read + host arithmetic +
  `:pci-write`).
- **LFB reads and writes.** A guest's writes to VRAM other than by drawing
  (uploads, fills outside the drawing area, copies) are LFB writes from the
  CPU side ([SST1] 5.20, format and lanes by planning lfbMode).

The CPU side's cost comes from whatever cost model the CPU host has, so an
i386 under MS-DOS without SSE (x87 only) needs no special case.

The presenter on the Voodoo (`-DXSPE_GPU=voodoo`, src/present/vd*.lisp,
src/isa/voodoo/README.md "The GPU host") does this per primitive of the
abstract state, for every machine that says it in this state. Two modes
(the `vd-hybrid` switch): HYBRID takes the cheaper side, and the side the
card has no form for is the CPU's; FULL draws on the card only and refuses
the rest by name, counted. The CPU side of a machine whose reference
rasterizer draws every primitive anyway (the PS1's) is the LFB upload of
what it drew.

The software rasterizer (`-DXSPE_GPU=sw`, src/present/sw*.lisp,
src/present/README.md "On the CPU") draws the state on the CPU by the
`vulkan` rules below, for cross-verification with a Vulkan device: the same
frame on both, compared pixel by pixel (tests/present/swgpu.cmake). Its
loops over vertices, tiles and a tile's rows are independent loops that
ctil maps onto the host's workers and lanes (docs/ctil.md).

## Rasterization rules

`raster rules` says how primitives cover pixels and attributes
interpolate: `vulkan` (pixel centres, the top-left rule, perspective-
correct: the RSX), `psx-spans` (the PS1's: spans stepped by a 16.16 DDA
from the top vertex, pixels whose top-left corner is inside, colours and
texel coordinates in 20.12 from the first vertex), `gs-corners` (the GS's:
pixel corners in 12.4 less XYOFFSET, the top-left rule), `voodoo` (pixel
centres in 12.4, the top-left rule; every parameter is its start value at
vertex A stepped by d/dx and d/dy, from vertex A's pixel or, with subpixel
correction, from its exact position: [SST1] 5.15, 9.4).

## Exactness

The reference rasterizers are the GPUs' exact behaviour as far as it is
known (the PS1's against [XPS1EMU], tests/isa/psxgpu; the GS's after
[PCSX2]). The presenter draws the RSX's state with Vulkan's fixed
function; the PS1's with compute shaders that compute each pixel as the
reference does, so its VRAM on the device equals the reference's
(tests/present `present_raster`, and the PS1 binary's `--raster-check`; its
`--raster-check-draws N` checks each primitive the GPU host drew and names the
first N that differ, with their state and whether their texture's page and CLUT
differ),
except for a primitive that samples texels it draws itself
([src/present/README.md](../src/present/README.md)). The GS's local memory
is kept on the GPU (src/sys/ps2/gsqueue.lisp, the PS2's `--gs`): its transfers are
unpacked there, its CLUT loads made there and its picture made there, each
word as the reference writes it, and its primitives drawn there by compute shaders that repeat
the reference's steps. The picture's hash (`--frame-hashes`) is the device layer's FNV-1a of a
copy the frame makes at its end, taken when the device has run that frame (two frames are in
flight, so its line comes a picture or two later, in order), with no wait of its own; `--gs
check` and the summary's last picture hash read theirs back at once. A triangle's colour and
depth, and a triangle's and a sprite's U and V, are whole numbers on both sides, the exact
quotients of its planes rounded down (the
maintainer's choice of 2026-12-22): the reference divides (`gs-plane`, src/isa/gs/draw.lisp), and
the shader guesses the quotient in floats and puts it right by the remainder, so every device
gives the same ones. Floats had missed the colour by one step in about one value of 100000, and
doubles the depth in one of 20 million; a sprite drawn texel for pixel by U and V had 3.8 % of
its pixels on the texel beside their own, in repeated columns. The other float steps (S, T and Q,
fog, lines) are, in an HLE build, the GPU's own floats, OpFDiv's 2.5 ULP included
(the maintainer's choice of 2026-12-05): on lavapipe, whose floats are IEEE's, the device's memory
equals the reference's; on RADV a few words a thousand primitives land a float step
apart (tests/present `present_gsraster`), and a quotient a step under an
exact integer (S/Q, a line's position over its length)
moves a texel or a line's pixel one over, which the PS2's `--gs check`
counts as far. Quotients taken in f64 instead made RADV's memory equal the
reference's over a game's menus; their cost is measured again once the game
draws that screen right (the 1.9% measured before was on wrong work), and until then
the division stays Vulkan's. The exact form of those steps too, for MLE and LLE
builds, is not written yet: the PS2 has no MLE or LLE build. Each PSM a primitive names is drawn as the
reference draws it: FRAME in a Z format or a texture format through that
format's layout and field, and a PSM the GS does not name (FRAME's, ZBUF's,
a texture's) as PSMCT32's words, a depth in one held to 16 bits. A primitive that samples pages it writes, or
writes FRAME and ZBUF on a shared page (or tests ZBUF there, GEQUAL or GREATER), is drawn by the reference, unless
it is a sprite or a triangle whose pages meet only between bands of its
frame's page rows: the device then draws it band after band, top first,
as the reference walks its rows. A sprite or a triangle whose FRAME and
ZBUF have one base (a clear of both, often) is drawn page by page: one
invocation a page walks that page's pixels row by row, as the reference
walks the primitive's, since a pixel's colour and depth words are on its
own page and no other page's pixels touch them; a point is its one pixel.
A primitive that samples pages it writes is drawn by the device where the
reference's order (each pixel reads its texels before it writes, the
pixels row by row) gives what parallel invocations give: the bits it
samples are none it writes (PSMT8H of a frame whose alpha FBMSK keeps:
the frame's write changes only the bits it may), or its texture is its
own frame buffer and no pixel samples a texel a pixel before it wrote
(the texels from a copy of the sampled pages made before it, rows 2048
on of the memory, opened 4096 rows high). A sprite's texel column hangs
on its pixel's column alone and its row on its row, so one pass over
each decides; a triangle's offset from texel to pixel is bounded by its
vertices. A primitive that reads a texel one of its earlier pixels wrote
stays with the reference: only a walk in its order gives that. The other sprites, triangles and points
are queued and drawn in batches, one dispatch each: a batch's invocation
for a pixel walks its primitives in the queue's order, so each pixel gets
them in the reference's order with no barrier between them. A batch holds
only primitives whose pixels own their words (the pages it reaches through
FRAME and ZBUF are reached through one buffer each, spanning fewer than 512
pages; no page it samples is written in it); a primitive that breaks this,
a line, a banded primitive, a full queue and every other command on the
memory draw it first, but a CLUT load: each load makes the next row of a
ring of 1024 CLUT rows, and each queued primitive reads the row that was
the CLUT when it was queued, so a load draws the batch first only when the
batch writes a page the load reads, or reads the row the load makes.
Transfers are queued as chunks and dispatched together, one invocation a
pixel, their words copied into the upload buffer in one host call a
dispatch; a transfer that may write bits a queued one writes (on its page
through another buffer, or on its pixels) dispatches the queue first, and
the queue goes before each batch, before a CLUT load of one of its pages
and before every other command. The upload buffer the words, records and
primitives go through is device memory the host writes when the device has
resizable BAR (the PS2 never reads it back; src/present/README.md), so
the shaders read them without crossing the bus. Under `--gs gpu` a transfer the device
takes is stored there alone: the machine's copy is not written (the pages
newer in it go up before the transfer starts), and its pages are marked
newer on the device, as a drawn primitive's are, so they come back when
the reference reads them (a local to host transfer, a declined primitive,
a save state). A game that reads back what it just sent pays that wait;
the summary's "reads back of pages a transfer sent" line counts it.
`--gs check` stores every transfer on both sides, as before.
