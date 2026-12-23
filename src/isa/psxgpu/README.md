# src/isa/psxgpu: the PS1's GPU, described as an ISA

The PlayStation's GPU (CXD8514Q/CXD8561Q) takes 32-bit words on two ports:
GP0 (1F801810h), rendering and VRAM transfer commands of 1 to 12 words, and
GP1 (1F801814h), one-word display control commands ([PSXSPX] "Graphics
Processing Unit (GPU)"). Both command sets are described as ISAs with the
kit's `defisa`/`definsn` (`src/core/isa.lisp`), their semantics as effects
on the **abstract graphics state** (`src/core/gfx/gfx.lisp`) where it has the
concept, and on the GPU's own 1 MiB VRAM.

Package `ISA.PSXGPU` (uses `CL` and `CORE`). Pair name: `psxgpu`.

| File | Role |
|---|---|
| `package.lisp` | the package and its exports |
| `state.lisp` | the machine (`gpu`): VRAM, GPUSTAT, the command FIFO, transfers, the display registers; `gpu-status`, the display's size and format, `display-rgb`, `gpu-vram-hash` |
| `defgpu.lisp` | `defisa gp0`, `defgp0` (a command's first-word encoding and the number of words it takes), the generated `gp0-words` |
| `raster.lisp` | fills and copies |
| `gp0.lisp` | the GP0 commands, `gp0-execute`, the GP0 port (`gp0-write`, polylines, CPU-to-VRAM data), GPUREAD (`gpu-read`) |
| `gp1.lisp` | `defisa gp1`, the GP1 commands, `gpu-reset`, `gp1-write` |
| `pixel.lisp` | `defisa px`, `defpx`: the rules of a pixel as instructions, and the program a primitive's registers give |
| `prim.lisp` | `defisa px-setup`, `defisa px-row`: what is worked out once for a primitive, and once for each of its rows |
| `draw.lisp` | `gpu-draw`: a primitive into VRAM by those rules, and the time it takes |
| `loops.lisp`, `line.lisp` | the pixel's rules as loops over lines of 64 pixels, and `px-draw-part` through them, for a kit |

## The command form

```lisp
(defgp0 polygon "001 iip:1 vtx:1 tme:1 abe:1 tge:1 color:24"
    (:words (+ 1 (* (if (= vtx 1) 4 3) (+ 1 tme)) (* iip (if (= vtx 1) 3 2))))
  (:doc "GP0(20h-3Fh) Render Polygon ...")
  ...)                                   ; (word i): parameter word i, CPU the GPU, GFX its state

(defgp0 draw-mode "11100001 .......... flip:2 tbx2:1 dfe:1 dtd:1 tpf:2 abr:2 tby:1 tbx:4" ()
  (gpu-set-texpage cpu insn) ...)        ; GP0(E1h): the abstract state's texture 0 and combine
```

The encoding is the first word's (MSB first, as every ISA's); `:words` is
a form over its fields. `gp0-write` collects that many words and runs the
command (`gp0-execute`, a decision tree like a CPU's decoder). Words
that match no encoding are the NOPs of "GP0(04h..1Eh,E0h,E7h..EFh)".
Polylines (after their first vertex) and CPU-to-VRAM data stream in two
modes of the port: each vertex draws a segment until the 5xxx5xxxh
terminator; each data word stores two pixels.

## The abstract graphics state

Every command says what it means in the core's abstract graphics state
([docs/gfx.md](../../../docs/gfx.md), `src/core/gfx/gfx.lisp`), the one model
of rasterization the RSX and the GS write too; `gpu-draw` draws what the
state says, and so does a presenter (`src/present`):

| PS1 | Abstract state |
|---|---|
| drawing area (E3h, E4h) | `scissor 0` (inclusive corners to x, y, width, height) |
| drawing offset (E5h) | `coordinates offset-x`, `offset-y` (already added to the vertices) |
| texture page (E1h, a polygon's) | `texture 0`: address (64-halfword and 256-line steps), format `index4`, `index8` or `a1b5g5r5`, linear, pitch 2048, 256 x 256; `zero-discard` (texel 0000h) |
| CLUT (a textured primitive's) | `texture 0 clut-address`, `clut-format` `a1b5g5r5` |
| texture window (E2h) | `sampler 0`: `region-repeat`, `region-u0` = NOT mask, `region-u1` = offset AND mask |
| semi-transparency (E1h bits 5-6) | `combine`: ((A - B) * C >> 7) + D on 5-bit channels; B/2+F/2, B+F, B-F, B+F/4 are its cases; `select` `source-alpha-msb` for textured primitives (the texel's bit 15) |
| mask set and check (E6h) | `mask-bit force`, `test` (`pass` 0) |
| dithering (E1h bit 9) | `raster dither` for a primitive that is shaded or modulated; `dither-matrix` the 4x4 matrix |
| VRAM | `color-target 0` `a1b5g5r5`, `attachment 0` at 0, pitch 2048, linear |
| a primitive | `immediate` vertices (x y with the offset, colour, u v), `primitive topology` (triangle list; a quad a strip; line list; `rectangle-list` of two corners), `texture 0 enable` and `function` (`decal` raw, `modulate`), `raster shade-model`, `combine enable`; then `gfx-draw` |

`gpu-primitive` writes a primitive's part, `gpu-init-gfx` (at GP1(00h))
what never changes. GPUSTAT keeps the bits that are not drawing state
(drawing to the display area, texture disable); GP1(10h) reads the texture
window back as written (`gpu-window`).

## Drawing (`draw.lisp`, `line.lisp`, `raster.lisp`)

Every drawing command draws at once into VRAM (`gpu-draw`), by the
instructions of the next two sections: the set-up once, a row's covered
pixels, then each pixel's program, in the GPU's order. A machine's kit has
the program as loops over lines of 64 pixels (`loops.lisp`, written out
once a build; `line.lisp`); a primitive that can read texels which it draws
itself (`px-reach`) goes a pixel at a time there too. `px-row-time` gives
the drawing time from a row's width.

The rules are those of [PSXSPX] "GPU Render Polygon/Line/Rectangle
Commands" and "GPU Rendering Attributes". Colours and texture coordinates
are interpolated over the triangle's plane in 20.12 fixed point, as
[XPS1EMU]'s gpu_raster.c does: the two compare exactly (test
`psxgpu_rastdiff`). The hardware's own interpolator differs from both in
the last bit at places (not modelled).

Fills ignore the drawing area, offset and mask; copies and CPU-to-VRAM
transfers honour the mask bits and wrap at VRAM's edges ("Wrapping",
"Masking for COPY Commands parameters"). xps1emu clips copies at the
edges and does not apply the mask bits to them: the differential test
avoids those cases.

## A pixel as instructions (`pixel.lisp`)

What the GPU does to one pixel is a chain of rules, and each is an
instruction of the ISA `px`, in 12 stages. They are the text from which
the processor's code and a GPU's graph are made (docs/plan.md, "Every
machine's graphics as grv graphs, both ways"). The word is the stage's number above a register of the machine, as
the machine holds it:

| Stage | Register | Instructions |
|---|---|---|
| `cover` | the command's first word | `cover-span`, `cover-line` |
| `colour` | the command's first word | `colour-flat`, `colour-gouraud`, `colour-line` |
| `place` | the command's first word | `place-plane`, `place-rectangle` |
| `window` | GP0(E2h) | `window` |
| `texel` | GPUSTAT 0-4, 7-8 | `texel-4`, `texel-8`, `texel-15` |
| `function` | the command's first word | `untextured`, `modulate`, `raw` |
| `dither` | GPUSTAT 9 | `dither` |
| `narrow` | none of its bits | `narrow` |
| `blend` | GPUSTAT 5-6 | `blend`, its mode a field (made from `*psx-semi-modes*`) |
| `mask-test`, `mask-set` | GPUSTAT 12, 11 | `mask-test`, `mask-set` |
| `put` | none of its bits | `put` |

A `pixel` is a `gpu` with the pixel's registers (`defregs`). Its memories
are register files too, each under the name of its use: `vram` (texture
pages), `clut`, and `target`, a view of `vram`. `px-assemble` makes a
primitive's program from the command, GPUSTAT and the window; `px-step`
runs one instruction. Its last argument says who asks: 1, every pixel of a
box, so that `cover` decides; 0, only the row's pixels, `first` to `past`.

## A primitive as instructions (`prim.lisp`)

Which pixels a primitive covers, and what they start from, is said in
three programs on one state (`prim`, which includes `pixel`), one for each
rate. What a slower one writes, a faster one reads by its register's name.
The PS2's triangle has the same form (src/isa/gs/README.md).

| Program | Runs | Gives | Instructions |
|---|---|---|---|
| `px-setup` | once a primitive | its rows (`row0`, `row1`), its edges, the first vertex's values (`at`) and their steps (`dx`, `dy`) | `order-polygon`, `order-rectangle`, `order-line`, `start`, `edge0` to `edge2`, `step0` to `step4`, `run0` to `run2` |
| `px-row` | once a row | the pixels covered there, `first` to `past` | `row-polygon`, `row-rectangle`, `row-line` |
| `px` | once a pixel | the pixel | above |

A quad is two triangles, each with its own set-up: `i0`, `i1` and `i2` name
the vertices. `px-setup-run` runs a primitive's set-up, without the steps of
values that no pixel reads.

The cuts are part of the rule. An edge's slope is cut to 16.16 and added row
by row, a value's step to 20.12 and added pixel by pixel; an exact quotient
would cover other pixels and colour them differently. So this machine does
not share the PS2's exact plane.

`psxgpu_pixel` draws random triangles, rectangles and lines both ways and
compares every pixel around them.

Not instructions yet: fills, copies and transfers; the display's reading
of VRAM.

## GPUSTAT and GP1

`gpu-stat` keeps GPUSTAT's stored bits; `gpu-status` adds the computed
ones: 26 (ready for a command) and 28 (ready for a DMA block) always set
between commands (commands complete at once), 27 while a VRAM-to-CPU
transfer has data, 25 by the DMA direction (GP1(04h)), 24 IRQ1 (GP0(1Fh)
to GP1(02h)). The machine adds 31 (odd line) and 13 (interlace field)
from its video timing (src/sys/ps1/bus.lisp). GP1(05h) counts a change of
the display start as a flip (`gpu-flips`). GP1(10h) answers 2-5 (texture
window, drawing area, offset) and 7 (version 2).

## Tests (`tests/isa/psxgpu`)

| Test | What |
|---|---|
| `psxgpu_cmd` | hand-made cases: transfers (wrapping, the download's packing), fills (masking, rounding), copies with the mask bits, GPUSTAT's bits, GP1(10h), display modes, IRQ1, the words of every command |
| `psxgpu_pixel`, `lower_psxgpu_pixel` | the instructions of a pixel against the same drawn by hand (`before.lisp`, the text that drew before them) on random states: pixels alone against `plot`, with each of the 18 instructions left out in turn (which must be missed), then polygons, rectangles and lines; and what the instructions share with that text (the dither matrix, the blends' table, the narrowing) against the manual's values. Not in it: a primitive that draws over its own texels or CLUT |
| `psxgpu_draw`, `lower_psxgpu_draw`, `lower_psxgpu_lines` | 400 random primitives drawn by `gpu-draw` and by hand, half of them with their texture where they draw: VRAM, the counters and the drawing time are the same. A pixel at a time, compiled, and in lines. A colour table under its own primitive is the one thing in which the two are meant to differ, and has its case |
| `psxgpu_rastdiff`, `lower_psxgpu_rastdiff` | random command streams (every polygon, line and rectangle flag; environment commands; fills; copies) from `rastdiff.c`, run on xps1emu's GPU built on the host from `XSPE_XPS1EMU_DIR` and through `gp0-write`; all of VRAM compared at checkpoints. Larger runs: `rastdiff N SEED EVERY` (2000 commands over five seeds, a checkpoint after each, match) |

## Not described yet

The texture cache (GP0(01h) does nothing, so self-modifying textures
show at once), interlaced drawing (GP1(08h) bit 5 does not skip lines),
24-bit drawing, the v2 GPU's 2 MiB VRAM and texture flips.
