# src/isa/rdp: the N64's RDP, described as an ISA

The Reality Display Processor of the N64's RCP reads a list of 64-bit
command words from RDRAM (or the RSP's DMEM) and draws into RDRAM:
triangles that the RSP has set up as edges, rectangles, fills and copies,
textured from its 4 KiB TMEM, through a colour combiner, a blender and a
Z buffer ([N64BREW] "Reality Display Processor"). This is the behaviour
model of [AETHER64]'s software rasteriser (src/rdp: rdp.c, rdp_raster.c,
rdp_tmem.c, rdp_render.c's tail; include/aether64/rdp.h,
src/rdp/rdp_internal.h, src/memory/rdram.c), translated: what it writes to
RDRAM, bit for bit. Its Vulkan renderer, its upscaling and widescreen
layout, its texture packs and its threads are not translated.

Package `ISA.RDP` (uses `CL` and `CORE`). Pair name: `rdp`.

| File | Role |
|---|---|
| `package.lisp` | the package and its exports |
| `state.lisp` | the machine (`rdp`): render state, the eight tiles (SoA), TMEM, the command buffer, the counters, RDRAM's hidden bits and their accessors; the per-primitive context (`rpx`); the tables (coverage, blender divider, Z format, dither) |
| `tmem.lisp` | Load Block, Load Tile, Load TLUT one 64-bit word a step; the texture unit: shift, clamp, mirror, mask, every format and size, TLUT, point and bilinear (three-tap) filter, mid-texel, the convert unit (YUV); copy mode's texels |
| `pixel.lisp` | the pixel pipeline: colour and Z image access, Z compress and test (the four Z modes), the combiner (one or two cycles), chroma key, coverage and alpha, alpha compare, the blender and its divider, dither (magic square, Bayer, noise) |
| `raster.lisp` | the rasteriser: the edge walker (quarter rows, the chip's bit tests), coverage, attribute setup and correction, spans; triangles, fill and texture rectangles, fill and copy mode; the fill-mode triangle queue (LLE) |
| `cmd.lisp` | `defisa rdp`, `defrdp` (an encoding plus the words the command takes), every command |
| `exec.lisp` | `rdp-words`, `rdp-execute`, `rdp-run`, `rdp-process`, `rdp-sync-full`, `rdp-flush`; the tail (LLE) |
| `rules.lisp` | the pixel's rules as an ISA (`defisa rdp-pixel`): one instruction a rule, its word the command that rules it; `rdp-pixel-program`, a primitive's words |
| `loops.lisp` | those rules as loops over a line of pixels (`src/core/pixelloops.lisp`); the kit's build writes out what it defines (`XSPE_MACHINE_LOOPS`) |
| `line.lisp` | a primitive's pixels drawn in such lines; in the kit alone, for the machine's one RDP (`src/sys/n64/rdplines.lisp`) |

## The command form

```lisp
(defrdp triangle "..001 shade:1 tex:1 zbuf:1 lft:1 . level:3 tile:3 .. yl:14 .. ym:14 .. yh:14"
    (:words (+ 4 (* 8 shade) (* 8 tex) (* 2 zbuf)))
  (:doc "Triangle (08h-0Fh) ...")
  (px-init cpu tile (rdp-seq cpu))
  (draw-triangle cpu ...))       ; CPU the rdp, INSN the first word, (word i) word I
```

The encoding is the first word's, MSB first; bits 63-62 are not decoded.
`:words` is a form over the fields (as `src/isa/psxgpu`'s `defgp0`).
`rdp-words` and `rdp-execute` are decision trees built from the table.
An opcode that no command has is refused (the gap `+gap-opcode+`, below).

## The interface for the machine

```lisp
(make-rdp)                       ; one per machine; set (rdp-rdram-size r) to 4 or 8 MiB
(rdp-reset r)                    ; power-on: render state, tiles, TMEM; keeps RDRAM's hidden bits
(rdp-process r start end xbus)   ; -> the new DPC_CURRENT (u32)
(rdp-flush r)                    ; draw what the RDP still holds (vertical blank, before RDRAM is read)
(rdp-sync-full)                  ; notinline, empty: define it again (below)
(rdp-hidden-write32 r addr word mask) (rdp-hidden-read32 r addr)
(rdp-hidden-ref r addr) (rdp-hidden-set r addr v)
(rdp-commands r) (rdp-pixels r)  ; commands run, pixels written (u64)
(rdp-gap-count r gap)            ; how many times a gap (below) was met
(rdp-span-read r reg) (rdp-span-write r reg v)   ; DPS_*: refused, the gap +gap-span+
```

`rdp-process` reads the words from START up to END: from RDRAM at
physical `addr & FFFFF8h` (0 past RDRAM), or with XBUS 1 from SP DMEM at
`0400_0000h + (addr & FF8h)`, through `mem-read` (big-endian guest
memory). Each complete command runs; the words of a command not yet
complete stay in the buffer (`rdp-cmd-len`) for the next call, so a list
can be split anywhere. The result is the new CURRENT. It never goes
back: an END below START reads nothing. Drawing writes RDRAM through
`mem-write` at `address & FFFFFFh`.

The DP command registers (DPC_START, END, CURRENT, STATUS, CLOCK,
BUFBUSY, PIPEBUSY, TMEM) belong to the machine. [AETHER64] rdp.c
`rdp_reg_write`, which the machine follows:

- START: taken only when STATUS.START_VALID is clear (`value &
  FFFFF8h`); START_VALID is then set.
- END: `value & FFFFF8h`; if START_VALID, CURRENT = START and
  START_VALID is cleared; PIPE_BUSY and START_GCLK are set; then, unless
  STATUS.FREEZE, `CURRENT = (rdp-process r CURRENT END XBUS_DMEM_DMA)`.
- STATUS writes: bits 0/1 clear/set XBUS_DMEM_DMA, 2/3 FREEZE (clearing
  it runs the list again), 4/5 FLUSH; 6, 7, 8 zero the TMEM, PIPEBUSY,
  BUFBUSY counters; 9 zeroes CLOCK (cycles of the 62.5 MHz RCP clock
  since then, 24 bits).
- `rdp-sync-full`: the machine defines it again (`defun` after this
  package) to clear PIPE_BUSY and START_GCLK and raise MI_INTR_DP.

The span registers (DPS_*, the span buffer test) are not described:
the machine sends their reads and writes to `rdp-span-read` and
`rdp-span-write`, which refuse them (a read gives 0).

### The hidden bits

RDRAM's bytes have nine bits; the RDP uses the ninth bits of each 16-bit
word (a 16-bit pixel's low coverage bits, a Z entry's low depth-range
bits). They are stored in guest memory at `+rdp-hidden-base+` (0500_0000h) +
`addr >> 1`, one byte for each 16-bit word of RDRAM (bit 1 the word's
first byte, bit 0 its second), 4 MiB for 8 MiB of RDRAM; the machine
keeps them at the same place (`SYS.N64`'s `+hidden-base+`). The guest
memory of core has eight bits a byte. Other writers of RDRAM (CPU, RSP DMA, PI DMA,
SI DMA) must call `rdp-hidden-write32` for each 32-bit word they write
(each byte written takes the lowest bit of its 16-bit lane, as
rdram_hidden_write32 does); `rdp-hidden-read32` gives what a read that
sees them sees. `rdp-reset` keeps them.

## HLE and LLE

What commercial games use is in both modes. These parts are LLE only
(`build-case (:hle ...) (t ...)`, each with a `;; LLE:` comment):

- **The tail** (cmd.lisp, exec.lisp, raster.lisp `window-row`): the
  pixel pipeline runs behind the command decoder, so a Set Env Color right
  after a fill rectangle in 1- or 2-cycle mode (no Sync Pipe between)
  colours the rectangle's last pixels. The rectangle waits; each Set Env
  Color cuts a piece off its end; the next other command (or
  `rdp-flush`) draws the pieces. Measured with snapper64 on a console
  (as [AETHER64] reports it). No game is known to depend on it.
- **The fill-mode triangle queue** (raster.lisp `fill-span-queued`):
  right-major fill-mode triangles into a 32-bit image write their spans
  from a queue of byte masks, which leaves gaps and delayed lines. HLE
  fills every pixel of each span.

The shade of a triangle without a shade block (every shade word reads as
the command's first) is in both modes: it costs nothing.

## The pixel as instructions (`rules.lisp`)

What a pixel goes through is described a second time, as instructions of
the ISA `rdp-pixel`, from which a GPU's graph and the processor's code are
made (docs/plan.md, "Every machine's graphics as grv graphs, both ways").
A kit draws a primitive's pixels with it in lines of 64 (`line.lisp`): each
instruction goes over a whole line before the next one, as a loop that a
compiler makes vectors of. `shade-pixel` is the judge, and draws what a line
will not do: fewer than 6 pixels, a primitive whose images lie over each other
or whose rows go on past the image's width, a state without a rule. The form:

```lisp
(defrdpixel unread unread (set-other-modes (imread "0"))
    "without image read the coverage there counts as full"
  (set-regs (mcvg 7)))
```

The word is the 64-bit command that set the state, with the stage's number
in the place of its opcode (the top byte). Its fields are the command's
own, by the names that `cmd.lisp` gives them, and those written with bits
choose the instruction. `set-regs` makes all values before it writes one.

| Command | Stages |
|---|---|
| Set Other Modes | `attributes`, `divide`, `single`, `entry0` to `entry3`, `filter`, `first-texel`, `second-filter` (both filters also `-yuv`), `noise`, `between`, `clamp`, `dither`, `first-alpha`, `alpha`, `unread`, `overflow`, `depth-test`, `alpha-test`, `covered`, `first-blend`, `pass`, `round`, `coverage` |
| Set Combine | `combine`; `combine-first`, `combine-second`; `keyed`, `keyed-second` |
| Set Tile | `shift`, `wrap`; for each of the four texels `stored` and `texel`, or with a palette `number` |
| Set Tile Size | `origin` |
| Set Color Image | `index`, `target`, `put-colour` |
| Set Z Image | `stored-depth`, `put-depth` |
| Set Prim Depth | `prim-depth` |

In 2-cycle mode a program has the texel's stages twice, the second time
with the next tile's commands.

A register says the bits it holds, a signed one in two's complement. The
memories are register files: `tmem`, and RDRAM as `rdram` (halfwords) and
`hidden` (their two ninth bits); the colour image and the Z image are views
of both, since a machine may put the two at one place. A place past
`rdp-rdram-size` reads 0 and is not written.

Described: 1-cycle and 2-cycle mode; every texel format, but of YUV only
the one of 16 bits and that without a palette; palettes; point sampling,
the three-tap filter, the colour convert unit; the chroma key; every
colour image; the four Z modes; antialiasing and the blender, its divider
a memory of its own (`divider`), as the perspective's table is
(`reciprocal`). Copy mode into images of 8 and 16 bits, and fill
mode, are short programs of their own. A state that is not described has
a word that is no instruction: `rdp-pixel-step` counts it
(`rdpx-refused`) and says the first.

## Not described: the gaps

What the description does not do has a name, `+gap-...+` (state.lisp).
Each time a command meets a gap, `rdp-gap` counts it (`rdp-gap-count`);
the first time it also writes one line, `rdp: ...`, to the console. The
counts stay over `rdp-reset`.

| Gap | When | What is done instead |
|---|---|---|
| `+gap-opcode+` | an opcode that is no command (01h-07h, 10h-23h, 31h) | refused: nothing |
| `+gap-field+` | Set Scissor with its interlace field on | every row of the box is drawn |
| `+gap-span+` | a span register read or written | refused: a read gives 0 |
| `+gap-noise+` | a primitive that reads noise: the combiner's NOISE, RGB or alpha dither 2, the dithered alpha compare (also in copy mode) | a stand-in: a formula of ours, of the command number and the pixel, in numbers below 2^24 (`noise-of`) |
| `+gap-lod+` | other modes bits 48-50 (texture LOD, sharpen, detail), or the combiner's LOD fraction | the primitive's tile; the LOD fraction is 0 |
| `+gap-image4+` | a colour image of 4-bit pixels | drawn as 16-bit pixels |
| `+gap-copy32+` | copy mode into a 32-bit colour image | nothing is written |
| `+gap-beyond+` | a read or write past `rdp-rdram-size` | a read gives 0, a write is dropped |

The stand-ins are there because no source here describes the hardware:
[N64BREW] "Reality Display Processor/Pipeline" names the copy pipeline's
random threshold but not how the chip makes it, and the test-ROM sources
(snapper64, RDP-Timing-Tests) do not measure it. No source is known that
does: [PARALLELRDP]'s noise is a formula of its author's choice too.

The perspective divide is the chip's as [PARALLELRDP] has it (`over-w`): a
table of reciprocals, a straight line between two of them, one product, and
the result held to 16 bits. It is not measured on a console here.

Timing (the DP's counters, how long a list takes) is the machine's, and
is not described here.

## Tests

`tests/isa/rdp`: `asm.lisp` builds the command words; `draw.lisp` runs
command lists through `rdp-process` and checks pixels against values
derived by hand from [N64BREW] and against [AETHER64]'s tests/test_rdp.c
(some measured on a console); each image is hashed into the golden file.
`rdp_draw` evaluates it, `lower_rdp_draw` runs it lowered to C;
`rdp_hle` and `lower_rdp_hle` do the same in a build with `:hle`.
`gaps.lisp` (`rdp_gaps`, `lower_rdp_gaps`) meets each gap with its own
list and checks its count and its one console line.
`pixel.lisp` (`rdp_pixel`, `lower_rdp_pixel`) holds the instructions of
`rules.lisp` against `shade-pixel` on random states of 64 pixels
(tests/grv/judge.lisp; 400 of them evaluated, 100000 compiled), the two
images' halfwords with their hidden bits compared; the compiled test then
leaves out each instruction, which some pixel must show. States that are
not described yet must be refused.
`vd_rdp` sends the same lists through the Voodoo2 presenter
(src/present/vdgfx.lisp, src/sys/n64/rdppair.lisp) into the reference Voodoo. It compares the result
with the rasteriser, case by case (src/isa/voodoo/README.md, "The Voodoo2 fixed-function presenter").
