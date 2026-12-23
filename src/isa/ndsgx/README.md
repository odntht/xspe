# src/isa/ndsgx: the Nintendo DS's 3D engine, described as an ISA

The DS's 3D engine ([GBATEK] "DS 3D Video") has two parts. The geometry
engine takes commands: a command byte (10h-72h) and 0 to 32 parameter
words, through the GXFIFO port (4000400h: up to four packed command bytes
a word, then their parameters) or a port for each command
(4000440h-40005CBh). It keeps the projection, position, vector and texture
matrices and their stacks, lights the vertices, clips the polygons and
projects them into a polygon RAM and a vertex RAM of two banks. The banks
swap at the vertical blank after SWAP_BUFFERS. The rendering engine draws
the swapped bank's polygons into a 256 x 192 picture, which engine A shows
as BG0 (src/isa/nds2d).

The command set is an ISA, as the PS1's GP0 is (src/isa/psxgpu): `defisa
gx` on the command byte, `defgx` a command and the parameters it takes.
Each polygon of the rendering engine is a draw of the abstract graphics
state (src/core/gfx/gfx.lisp, docs/gfx.md), and the reference rasterizer
(raster.lisp) draws what the state says.

Package `ISA.NDSGX` (uses `CL` and `CORE`). Pair name: `ndsgx`.

| File | Role |
|---|---|
| `package.lisp` | the package and its exports |
| `state.lisp` | the machine (`gx`): matrices, stacks, the command port, the vertex store and polygon RAM (SoA), the rendering registers, the picture; the hooks `gx-tex-read`, `gx-texpal-read`; the gaps |
| `mat.lisp` | the matrix arithmetic (20.12, the 64-bit sums) |
| `poly.lisp` | vertices, polygon modes and strips, culling, clipping, the viewport, polygon RAM; lighting; the box, position and vector tests |
| `format.lisp` | the seven texture formats (`deftexfmt`, codes #x16000 and up where core has none) and `gx-texel` |
| `raster.lisp` | the reference rasterizer: spans, perspective-correct interpolation, textures, the texture functions, depth, translucency by polygon ID, shadows, the rear plane, edge marking, fog |
| `render.lisp` | each polygon said in the abstract state and drawn (`gx-render`); the picture's hash |
| `cmd.lisp` | `defisa gx`, `defgx`, every command, `gx-execute`, `gx-params`; the FIFO and the ports; the registers (`gx-io-read`, `gx-io-write`); the swap and `gx-vblank` |
| `pixel.lisp` | `defisa px`, `defpx`: the rules of a pixel as instructions, and the program a polygon's registers give |
| `pass.lisp` | `defisa pass`, `defpass`: the passes over the whole picture as instructions: the rear plane, edge marking, fog |

## The interface for the machine

```lisp
(make-gx) (gx-reset g)                 ; power on
(gx-io-read g width addr)              ; addr: offset from 4000000h (060h, 320h-6A3h)
(gx-io-write g width addr value)
(setf (gx-powcnt g) v)                 ; POWCNT1: bit 2 rendering, bit 3 geometry
(gx-vblank g)                          ; line 192: the swap, the picture drawn again when it changed
(gx-irq-level g)                       ; 1 while GXSTAT's FIFO interrupt condition holds (IRQ 21)
(gx-wants-dma g)                       ; 1 while a geometry FIFO DMA is to send
(gx-line-rgba g x y)                   ; the picture's pixel: R G B 6 bits, alpha 5 (byte 3)
(gx-tex-read g width offset)           ; the machine defines these again over its VRAM
(gx-texpal-read g width offset)
```

## The geometry engine

From [SCARLETNX-NDSGPU]'s gpu3d.c, a port of melonDS's GPU3D.cpp: the
console's fixed point, which a game reads back (the clip matrix at
4000640h, the vector matrix at 4000680h, the tests' results, GXSTAT, the
RAM counts). Commands run when they arrive (the FIFO is always empty),
except after SWAP_BUFFERS: the commands after it wait in a queue for the
swap, and the queue is the FIFO's level in GXSTAT. The engine takes no
time.

## The rendering engine in the abstract state

| DS | Abstract state |
|---|---|
| the polygon's vertices | `immediate` 0..n-1 (up to 10: the clipped polygon): screen x y, z (or the W-buffer's w), `w` normalised to 16 bits, colour (each 9-bit channel c as c >> 1; alpha the polygon's), u v (12.4); topology `polygon` |
| TEXIMAGE_PARAM, PLTT_BASE | `texture 0` (format, address, size, `clut-address`, `zero-discard`), `sampler 0` (repeat, mirrored repeat or clamp per axis; nearest) |
| polygon mode, DISP3DCNT bit 1 | `texture 0 function`: `modulate`, `decal`, `toon`, `toon-highlight` |
| DISP3DCNT bits 2, 3, 7, ALPHA_TEST_REF, FOG_COLOR | `alpha-test`, `blend 0`, `fog` (source `depth-table`) |
| POLYGON_ATTR bits 11, 14 | `depth compare` (less, equal), `depth write` |
| the rasterization | `raster rules` `nds-spans`, `coordinates` (uv-fraction 4, perspective) |

The DS's own concepts, which the state has no group for, stay in the
polygon's attributes and the rendering registers that the rasterizer
reads: polygon IDs, shadows, the toon, edge and fog tables, the rear
plane. The texture-function enumerants `toon` and `toon-highlight`, the
fog source `depth-table`, the rules `nds-spans`, the immediate field `w`
and 10 immediate vertices were added to core for it.

## A pixel as instructions (`pixel.lisp`)

What the rendering engine does to one pixel is a chain of rules, and each
is an instruction of the ISA `px`: 31 of them in 15 stages. They are the
text from which the processor's code and a GPU's graph are to be generated
(docs/plan.md, "Every machine's graphics as grv graphs, both ways"); today
`raster.lisp` draws, and the test `ndsgx_pixel` holds the two equal. The
word is the stage's number above a register of the machine, as the machine
holds it:

| Stage | Register | Instructions |
|---|---|---|
| `depth` | POLYGON_ATTR 14 | `depth-less`, `depth-equal` |
| `shadow` | POLYGON_ATTR 4-5, 24-29 | `shadow-mask`, `shadow-draw` |
| `alpha` | POLYGON_ATTR 16-20 | `solid`, `wireframe` |
| `colour` | none of its bits | `vertex-colour` |
| `toon`, `light` | DISP3DCNT 1 | `toon-table`, `toon-grey`; `highlight` |
| `place-s`, `place-t` | TEXIMAGE_PARAM 16-25 | `clamp`, `repeat` and `mirror` on each axis |
| `texel` | TEXIMAGE_PARAM 0-15, 20-22, 26-29 | one for each of the seven formats |
| `function` | POLYGON_ATTR 4-5 | `modulate`, `decal` |
| `visible`, `alpha-test` | none, ALPHA_TEST_REF | `visible`, `alpha-test` |
| `layer` | POLYGON_ATTR 16-20, 24-29 | `layer`, `layer-wireframe` |
| `blend` | DISP3DCNT 3 | `blend` |
| `put` | POLYGON_ATTR 11, 15, 24-29 | `put` |

A `pixel` is a `gx` with the pixel's registers (`defregs`). Its memories
are register files too, each under the name of its use: `target`,
`target-z` and `target-att` (the picture), `texture`, `palette`, `toon`.
`px-assemble` makes a polygon's program; `px-step` runs one instruction.
Shadows write `target-att` in the middle of a program, and later
instructions read it: the order of the instructions counts.

The passes over the whole picture are an ISA of their own on the same
state (`pass.lisp`, 10 instructions), run once for each pixel of the
picture. Before the polygons, `pass-assemble-rear`: `rear` and `rear-depth`
(CLEAR_COLOR, CLEAR_DEPTH) or `rear-image` (CLRIMAGE_OFFSET), `store-all`.
After them, `pass-assemble-end`: `load`, `edge` (DISP3DCNT 5), `density`
(DISP3DCNT 8-11), `fog-all` or `fog-alone` (DISP3DCNT 6), `store`. A place
in the picture is said by X and Y, `(place x y)`, a neighbour's as well,
behind the test that it is in the picture. No instruction reads at another
place what its pass writes, so all pixels of a pass may run at once.

Not instructions yet: which pixels a polygon covers and the interpolation
of its values (the spans, which are not the console's: below).

## Not described: the gaps

| Gap | When | What is done instead |
|---|---|---|
| `+gap-command+` | a command byte that is no command | ignored ([SCARLETNX-NDSGPU] does the same) |
| `+gap-queue+` | more than 65536 commands wait for the swap | the rest are dropped |
| `+gap-antialias+` | DISP3DCNT bit 4 | edges are drawn whole, without coverage |

Not exact, not refused: the console's edge slopes (x-major edges, their
rounding), its interpolation's precision, the 1-dot polygons' depth, the
timing of the engine and of the FIFO, the lines drawn ahead
(RDLINES_COUNT reads 46). The picture is drawn at once at the vertical
blank, not line by line through the next frame.

## Tests (`tests/isa/ndsgx`)

| Test | What |
|---|---|
| `ndsgx_cmd` | hand-made cases, each label with the value worked out by hand: matrices, stacks and the error bit, the packed FIFO, the tests, lighting, the viewport, the RAM counts, the swap's queue, the pixels of a triangle, a textured quad and a translucent triangle |
| `ndsgx_frame`, `lower_ndsgx_frame` | one frame through every part (strips, clipping, the seven formats, toon, translucency, a shadow, edge marking, fog; then the W-buffer), evaluated and lowered: the same counts and picture hash |
| `ndsgx_pixel`, `lower_ndsgx_pixel` | the instructions of a pixel against `plot` on random states: colour, depth and attributes, with each of the 31 instructions left out in turn, which must be missed; and what the instructions share with the reference (a channel's 5 bits as 6, a register from its bytes) against the manual's values |
| `ndsgx_pass`, `lower_ndsgx_pass` | the passes' instructions on random pictures and registers: the rear plane and the clear image against `raster-clear`, edges and fog against `raster-edges` and `raster-fog`, with each of the 10 instructions left out in turn, which must be missed |
| `ndsgx_place` | the places the reference draws at, over 400 random polygons with corners on and past the screen's edges: none outside the picture, which the instructions' `at` takes for granted |
