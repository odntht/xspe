# src/isa/gs: the PS2's Graphics Synthesizer, described as an ISA

The GS is driven by 64-bit writes to its general registers (through the
GIF's packets) and by the EE's accesses to its privileged registers. Its
instructions are those register writes, as the RSX's are method writes
(`src/isa/rsx`). Package `ISA.GS` (uses `CL` and `CORE`).

| File | Role |
|---|---|
| `package.lisp` | the package and its exports |
| `state.lisp` | the machine (`gsm`): 4 MiB local memory, registers, the vertex queue, transfers, the CLUT, counters; its ISAs (`defisa gs`, `gs-priv`) and register files (`defregs gsm`); `gs-reset`; the PSM codes |
| `lmem.lisp` | local memory through the core's layouts (`texfmt-gs-addr32/16/8/4`): `gs-read-pixel`, `gs-write-pixel`, `gs-color32` |
| `regs.lisp` | `defgsreg`: every general register's address(es), fields and semantics, one `definsn` an address; `gs-write`, the executor on an address and a value; `gs-field`, `gs-put` |
| `draw.lisp` | the vertex kick, primitives as the abstract state (`gs-state`), the reference rasterizer and pixel pipeline, the CLUT load |
| `xfer.lisp` | transfers: host to local (HWREG), local to host, local to local |
| `gif.lisp` | GIF packets: GIFtags (`defisa gif`), PACKED data (`defisa gif-packed`), REGLIST, IMAGE (`gif-qword`) |
| `priv.lisp` | privileged registers (`defprivreg`, of `gs-priv`: PMODE ... BGCOLOR, CSR, IMR, SIGLBLID), VSYNC, the interrupt, the picture the display circuits read |
| `pixel.lisp` | the pixel's rules as an ISA (`defisa gs-pixel`): one instruction a rule, its word a stage's number above the register that rules it; `gs-pixel-program`, a state's list of words. Nothing draws with it yet |
| `prim.lisp` | a triangle as instructions: what is worked out once for it (`defisa gs-setup`) and once for each of its rows (`defisa gs-row`); what is left for each pixel is in `pixel.lisp` |

## The register form

```lisp
(defgsreg TEST (#x47 #x48) ((ate 0 1) (atst 1 3) (alpha-ref 4 8) (afail 12 2) ...)
  "Pixel tests: alpha, destination alpha, depth")
(defgsreg UV #x03 ((u 0 14) (v 16 14))
  "Vertex texel coordinates U, V (12.4 fixed point)"
  (set-reg cur-u u)
  (set-reg cur-v v))
```

A register has one address, or two for the drawing contexts' pairs
(`_1`, `_2`: `ctx` is 0 or 1 in the body); its fields are `(name lsb
size)`. Each address is one `definsn` of the ISA `gs`, whose word is the
address (8 bits) above the value (64): `TEST_1` and `TEST_2` here. A write
stores the value in its register (`gen`, by address); the body is what else
it does to the registers of `defregs gsm`, and what it sets off, a call by
name:

| Write | Sets off |
|---|---|
| XYZ2, XYZF2 (XYZ3, XYZF3 queue without it) | `gs-draw-prim`, when the vertex queue holds a primitive |
| TEX0, TEX2 | `gs-clut-load`, as CLD and CBP0/CBP1 say |
| TRXDIR | `gs-transfer-begun`, `gs-local-to-host`, `gs-local-to-local` |
| HWREG | `gs-hwreg`: 64 bits of the transfer under way |
| SIGNAL, FINISH | `gs-event`: CSR's bit, which the machine's interrupt reads |

What several writes share (the vertex kick, CLD, the events) is a
`defsemantics`: a function for the machine, the forms themselves for a tool
that reads the body. `gs-write` is the ISA's executor on the address and the
value apart (`define-executor`'s `:parts`), so no kit makes a 72-bit word.
`(gs-field NAME field v)` reads a field of a register's value, `(greg NAME
[ctx])` a register's last value (drawing decodes the context's registers
once per primitive, `gs-setup`), `(gs-put NAME field v ...)` is a write.

The GIF's commands are two ISAs more: `gif`, a GIFtag (PACKED, REGLIST,
IMAGE), whose state is the GIF's own registers, and `gif-packed`, a PACKED
quadword under its descriptor, which writes general registers. The EE's
writes of the privileged registers are `gs-priv`, the register's number
above the value.

Not described, for want of a source: what a write of an address with no
register does (`gs-unassigned` keeps the value and counts it), PACKED's
descriptor 11, the fields of SRFSH, SYNCH1 and SYNCH2. Not done: a SIGNAL
while CSR's SIGNAL is still set stalls the GIF ([PCSX2] `Gif_Unit.cpp`);
here it takes effect at once.

Each primitive drawn is said in the abstract graphics state
([docs/gfx.md](../../../docs/gfx.md)) from its context's registers
(`gs-state`, draw.lisp), before the reference draws it: the queued
vertices as `immediate` (12.4 positions less XYOFFSET: `coordinates`
fraction 4, ST/Q when FST is 0), one primitive's topology (a sprite a
`rectangle-list`), FRAME and ZBUF as `color-target 0`/`attachment 0` and
`depth-target`/`depth-attachment` (format codes of `texfmt.lisp`, layouts
`gs-swizzle...`, FBMSK as `blend 0 write-bits`), SCISSOR, SCANMSK (`raster
line-skip`), DTHE/DIMX, TEST (alpha test with AFAIL, DATE/DATM as
`mask-bit test`/`pass`, the depth test), ALPHA/PABE/COLCLAMP as `combine`,
FBA as `mask-bit force`, FOGCOL, TEX0/TEX1/TEXA/CLAMP as `texture 0` and
`sampler 0` (CLUT format and offset; region clamp and repeat).

## Local memory (`lmem.lisp`)

512 pages of 8 KiB, 32 blocks of 256 bytes a page. A buffer starts at a
block and is a number of 64-pixel units wide; the pixel's block depends on
the format's page and block shape, its place in the block on the column
layout ([GSUM]). The layouts are the core's (`src/core/texfmt.lisp`,
`texfmt-gs-addr32` ... : the layout `gs-swizzle` of the abstract state),
written as bit interleavings (bit i of the result from bit j of x or y)
and checked against PCSX2's tables ([PCSX2] `pcsx2/GS/GSTables.cpp`) for
every position; the Z formats' block numbers are those xor `#x18`. PSMT8H /
PSMT4HL / PSMT4HH live in the top bits of a PSMCT32 word. Memory is
kept exact: transfers, reads back and drawing share it byte for byte,
but for what a presenter took (below): its pages come back before the
reference reads them.

## Drawing (`draw.lisp`)

The reference rasterizer: coverage at pixels' top-left corners in the
12.4 coordinates less XYOFFSET, top-left fill rule; sprites cover `[x0,
x1)` rounded up. A triangle's colour and depth are the exact quotients of
its planes, rounded down (`gs-plane`), in whole numbers. The pixel pipeline: scissor, SCANMSK, texture (all
PSMs, CLAMP's four wrap modes, CLUT CSM1/CSM2, TEXA), the four texture
functions, nearest or (TEX1.MMAG) bilinear texels, fog, alpha test with
AFAIL, destination alpha test, depth test (Z32/24/16/16S), blending with
PABE, DIMX dithering on 16-bit buffers, COLCLAMP, FBA, FBMSK. A
primitive whose texture lies in the pages it writes reads each texel as
it was before the primitive (PCSX2's rule). Open: which texels a
console's texture page buffer still holds then, texel by texel; a small
program on a console could tell. Not yet:
minification by the LOD and mipmaps (MMAG's filter serves every size), AA1, the
hardware's exact texel and line rules.

## The pixel as instructions (`pixel.lisp`)

What a pixel goes through after a primitive gave it is described a second
way, as 29 instructions of the ISA `gs-pixel`, from which a GPU's graph and
the processor's code are to be made
([#3954](https://github.com/scarletnx/xspe/issues/3954)); until then
`gs-shade` and `gs-pixel` draw, and are the judge. The form:

```lisp
(defgspixel pabe #x30 PABE "blended only where the source alpha's top bit is set"
  (set-registers (mix (if (and (= pabe 1) (< (reg c 3) 128)) 0 (reg mix)))))
```

The word is the stage (8 bits) above the register's own 64 bits: `TEST` is
the word of `atest`, `date` and `ztest`, `TEX0` of `texsize`, `texel` and
`tfx`. An instruction makes all its values before it writes one
(`set-registers`). The filter's four texels are four stages (`clamp0` to `clamp3`,
`filter0` to `filter3`). The memories are register files: `vram`, `clut`,
`target` (FRAME's buffer) and `depth` (ZBUF's); all but `clut` are local
memory, so what is written by one name may be read by another.
`gs-pixel-program` lists a state's words and leaves out a stage that its
register switches off.

## A triangle as instructions (`prim.lisp`)

Which pixels a triangle covers, and their depth and colour, is said in three
programs, one for each rate, on one state: a register that one writes is
read by the next by its name.

| Program | Runs | Gives |
| --- | --- | --- |
| `gs-setup` | once a triangle | its rows, each edge's bound as a line of the row, each value as a plane |
| `gs-row` | once a row | the row's first and last pixel (`first`, `past`), each value at the first |
| `gs-pixel` | once a pixel | `cover`, `depth`, `gouraud`, then the pixel's own rules |

Only the last becomes a GPU's graph; the other two run on the processor and
divide in numbers as wide as they need. The pixel's three stages stay in 32
bits: a value is the exact quotient by twice the triangle's area, guessed in
20 bits of fraction and put right by the sign of its remainder
(`isel_gsplane` has the solver prove it, for every area and every place in a
row). That holds up to an area of 2^31 in square sixteenths, about 2900
pixels each way.

A triangle that the programs do not describe is refused: `refused` says why, and
it has no rows, so nothing is drawn of it. `gs-triangle-refusal` names the reason:

| `refused` | The triangle has |
| --- | --- |
| 1 | an area of 2^31 or more |
| 2 | a texture, whose coordinates are not described yet |
| 3 | fog, which is not described yet |

Whoever runs the programs gives such a triangle to what draws today: on the
processor `gs-triangle`, on a GPU the shader `gs-triangle-frag`
(`src/isel/guest-gs.lisp`), which has the area in 64 bits and takes every
triangle. So that shader can only go once no triangle is refused.

Not described yet: sprites, lines and points.

## What a presenter is told

A machine that keeps local memory on a GPU (src/sys/ps2/show.lisp, with
src/sys/ps2/gsqueue.lisp) defines these functions again (state.lisp, notinline,
nothing by default): `gs-written`, the rectangle of a buffer the reference
wrote (each primitive's bounding box within the scissor, for FRAME and for
ZBUF when depth is written; a local to local transfer's destination);
`gs-transfer-begun`, a host to local transfer starts (BITBLTBUF, TRXPOS and
TRXREG hold it); a presenter that stores its pixels itself sets the
machine's `xfer-there` to 1, and the reference then only counts them
(`gs-hwreg`: the transfer ends where it would, local memory is not
written); `gs-transfer-word`, its next 64 bits, before the reference
stores them; `gs-reading`, the pixels the reference is about to read (a
CLUT load, a local to host transfer, a copy's source and destination), so
a presenter that has them newer gives them back first; `gs-drawn-elsewhere`,
the primitive `gs-state` said is about to be drawn: 1 when the presenter
drew it and the reference does not, 0 when the reference draws it, 2 when
both do (a check); `gs-clut-loaded-elsewhere`, a CLUT load about to read
its entries (CSM, CBP, the width, CPSM, CSM2's first pixel, 16 or 256
entries, the first entry): 1 when the presenter loaded them from its own
copy of local memory and the reference does not, 0 when the reference
loads them, 2 when both do. While the presenter holds the CLUT, the
reference's is behind: `gs-clut-back` brings it back through
`gs-clut-wanted` before the reference draws with it (and before a machine
saves a state). `gs-state` also says the CLUT buffer (the abstract
state's `clut` group) when an indexed texture reads it and a load changed
it, and the reference has it.

## Tests

`gs_gs` (`tests/isa/gs/gs.lisp`): known addresses of each layout, every
format's page a permutation of its bytes, round trips of all 13 formats;
GIF PACKED, REGLIST and IMAGE packets; transfers each way; a sprite, two
triangles sharing an edge (each pixel drawn once, counted by additive
blending), a CLUT texture, alpha and depth tests; the display size and
pixel, VSYNC and IMR.

`gs_insns`, `lower_gs_insns` (`insns.lisp`): what each command writes,
against values worked out by hand: masks and wraps, the queue of each
primitive type, CLD, the transfers' start and end, events, CSR, the GIF's
packed places. Evaluated, each `definsn`'s own function also runs against
the executor (`run.lisp`).

`gs_pixel`, `lower_gs_pixel` (`pixel.lisp`): the pixel's instructions
against `gs-shade` and `gs-pixel` on random states of 64 pixels
(`tests/grv/judge.lisp`; 1000 of them evaluated, 100000 compiled), the words of FRAME's and ZBUF's pixel compared;
then with each instruction left out, which some pixel must show.

`gs_triangle`, `lower_gs_triangle` (`prim.lisp`): a triangle's three programs
against `gs-triangle`, on 40 random triangles evaluated and 20000 compiled,
every pixel of a window of 64 x 32 tried; then with each instruction of the
set-up, the row, and the pixel's cover, depth and colour left out.
