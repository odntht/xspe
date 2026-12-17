# src/isa/gs: the PS2's Graphics Synthesizer, described as an ISA

The GS is driven by 64-bit writes to its general registers (through the
GIF's packets) and by the EE's accesses to its privileged registers. Its
instructions are those register writes, as the RSX's are method writes
(`src/isa/rsx`). Package `ISA.GS` (uses `CL` and `CORE`).

| File | Role |
|---|---|
| `package.lisp` | the package and its exports |
| `state.lisp` | the machine (`gsm`): 4 MiB local memory, registers, the vertex queue, transfers, the CLUT, counters; `gs-reset`; the PSM codes |
| `lmem.lisp` | local memory through the core's layouts (`texfmt-gs-addr32/16/8/4`): `gs-read-pixel`, `gs-write-pixel`, `gs-color32` |
| `regs.lisp` | `defgsreg`: every general register's address(es), fields and semantics; `gs-write`, generated from the table |
| `draw.lisp` | the vertex kick, primitives as the abstract state (`gs-state`), the reference rasterizer and pixel pipeline, the CLUT load |
| `xfer.lisp` | transfers: host to local (HWREG), local to host, local to local |
| `gif.lisp` | GIF packets: GIFtags, PACKED, REGLIST, IMAGE (`gif-qword`) |
| `priv.lisp` | privileged registers (PMODE ... BGCOLOR, CSR, IMR, SIGLBLID), VSYNC, the interrupt, the picture the display circuits read |

## The register form

```lisp
(defgsreg TEST (#x47 #x48) ((ate 0 1) (atst 1 3) (alpha-ref 4 8) (afail 12 2) ...)
  "Pixel tests: alpha, destination alpha, depth")
(defgsreg TRXDIR #x53 ((xdir 0 2))
  "Transfer activation: ..."
  (gs-xfer-start g xdir))
```

A register has one address, or two for the drawing contexts' pairs
(`_1`, `_2`: `ctx` is bound to 0 or 1); its fields are `(name lsb size)`
and are bound in the body, with `g` the GS and `value` the 64 bits. The
value is stored in `(gsm-reg g address)` before the body runs, so
`(greg NAME [ctx])` reads any register's last value (drawing decodes the
context's registers once per primitive, `gs-setup`). `gs-reg-name`,
`gs-reg-fields` and `gs-reg-addresses` give the table at compile time.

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
x1)` rounded up. The pixel pipeline: scissor, SCANMSK, texture (all
PSMs, CLAMP's four wrap modes, CLUT CSM1/CSM2, TEXA), the four texture
functions, nearest or (TEX1.MMAG) bilinear texels, fog, alpha test with
AFAIL, destination alpha test, depth test (Z32/24/16/16S), blending with
PABE, DIMX dithering on 16-bit buffers, COLCLAMP, FBA, FBMSK. Not yet:
minification by the LOD and mipmaps (MMAG's filter serves every size), AA1, the
hardware's exact texel and line rules.

## What a presenter is told

A machine that keeps local memory on a GPU (src/sys/ps2/show.lisp, with
src/present/gsvk.lisp) defines these functions again (state.lisp, notinline,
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
