# src/isa/rsx: the RSX, described as an ISA

The RSX (the PS3's GPU, an NV47) is translated the way the CPUs are: as a
match problem ([docs/isel.md](../../../docs/isel.md)). Its instructions are
**methods**: the command processor (the FIFO) writes 32-bit values to
method addresses. Each method's semantics is written as effects on the
**abstract graphics state** of the core (`src/core/gfx/gfx.lisp`), in the same
spelling as the Vulkan commands of `src/isa/vk`. ctil can then match an
RSX state change against the cheapest Vulkan commands with the same effect
(`vk-state-change-plan`, `src/isa/vk/cost.lisp`).

Package `ISA.RSX` (uses `CL` and `CORE`).

| File | Role |
|---|---|
| `package.lisp` | the package and its exports |
| `defrsx.lisp` | `defmethod-rsx` and friends, the method table, RSX enumerants to canonical codes, RSX formats to VkFormat, guest-memory fields to host fields |
| `state.lisp` | the machine: method registers, the abstract state, memory windows and the IO map, FIFO and draw state, transform program and constants, display buffers and flips, `rsx-reset`, the event sink `rsx-event` |
| `stream.lisp` | live RSX FIFO bridge into `core:stream-exec` / `core:streamplan`: records NV4097 draws/clears/backend-syncs, NV406E semaphores, NV0039/NV3089 transfers, and `WAIT_FOR_IDLE` barriers into zero-allocation batches resolved at flip/FIFO boundaries |
| `nv406e.lisp` | NV406E (the channel): reference, semaphores; the GCM driver's flip methods |
| `nv4097.lisp` | NV4097 (3D): surfaces, viewport, scissor, depth/stencil, alpha test, blending, raster, vertex and index arrays, draws, clears, programs, semaphores |
| `vp.lisp`, `fp.lisp` | the vertex and fragment programs as ISAs: encodings, decoders, semantics on the shading machine (`src/core/shade.lisp`), interpreters, assemblers ([docs/shade.md](../../../docs/shade.md)) |
| `xfer.lisp` | NV0039 (memory to memory), NV3062/NV309E (2D surfaces), NV308A (image from CPU), NV3089 (scaled image): scaffold |
| `dispatch.lisp` | `rsx-method`, generated from the table: store the register, run the body |
| `fifo.lisp` | `rsx-command`, `rsx-run` (the command processor); `rsx-assemble` / `rsx-disassemble-fifo` / `rsx-decode-command` (bidirectional command buffers); `rsx-emit-*` (static-subset host pushbuffer emitters) |
| `cost.lisp` | declarative NV47/G71 cost model (`rsx-nv47`, `*rsx-cost*`, `defcostkinds :rsx`), `define-pass-host :rsx`, first-class heterogeneous `cell-register-pass-host` (`:cell`), bidirectional `rsx-state-change-plan` / `rsx-op-plan`, Cell bus contention (`cell-bus`), and `cell-topology-cost` / `cell-best-domain` composition over `:ppu`, `:spu`, `:rsx`, `:mfc-dma` |

## The method form

```lisp
(defmethod-rsx NV4097_SET_DEPTH_FUNC #x0A6C (value)
  (setf (gs depth compare) (rsx->gfx compare-op value)))

(defmethod-rsx NV4097_SET_VERTEX_DATA_ARRAY_FORMAT (#x1740 16 4) (value i)
  (let ((type (ldb (byte 4 0) value)) (size (ldb (byte 4 4) value)))
    (setf (gs vertex-attribute i enable) (b2i (/= size 0))
          (gs vertex-attribute i format) (rsx-vertex-vk-format (+ (* 16 type) size))
          (gs vertex-binding i stride) (ldb (byte 8 8) value) ...)))

(define-rsx-registers (NV4097_SET_SURFACE_PITCH_Z #x022C) ...)   ; stored, read with REG

(defrsx-derive rsx-derive-cull ()                                ; shared by several methods
  (setf (gs raster cull-mode)
        (if (= (mreg NV4097_SET_CULL_FACE_ENABLE) 0)
            (gfx-code cull-mode none)
            (rsx->gfx cull-mode (mreg NV4097_SET_CULL_FACE)))))
(defmethods-rsx ((NV4097_SET_CULL_FACE_ENABLE #x183C) (NV4097_SET_CULL_FACE #x1830)) (value)
  (rsx-derive-cull rsx))
```

* The name is the GCM spelling; the class is its prefix (`NV4097`,
  `NV406E`, `NV0039`, `NV3062`, `NV309E`, `NV308A`, `NV3089`, `GCM`).
* The address is the byte address in the 64 KiB method space, or `(base
  count stride)` for an arrayed method (blend per target, viewport scale
  and offset, vertex arrays, textures, transform program and constants).
  Overlaps are errors.
* Every write is stored in its register **before** the body runs, so
  `(mreg NAME [i])` reads any method's last value. Abstract fields that
  several registers make up (a surface's DMA object, offset and pitch;
  cull enable and face; two-sided stencil) are recomputed by a
  `defrsx-derive` helper from all of them.
* `rsx-sem-body` returns the recorded body; `rsx-writes` the `(group
  field)` pairs it assigns, including those of the helpers it calls.
  `rsx-method-at` / `rsx-method-name-at` decode an address.
* Enumerants: `define-rsx-enum` lists the GL-style values of each
  canonical name (`(less #x201)`), and `rsx->gfx` expands to a `case`.
  Formats are core texel formats with guest codes (`format.lisp`); a host
  derives its own from them ([docs/texfmt.md](../../../docs/texfmt.md)), and
  `rsx_plan` prints the Vulkan plan of each.

## The machine (`state.lisp`)

`(make-rsx)` holds the registers (16384 words), `gfx`, the memory windows
the HLE sets, the command processor's status and call return, the draw
being collected, the transform program (544 instructions) and constants
(468), flip and transfer counters.

| Location | DMA object | Effective address |
|---|---|---|
| local (`CELL_GCM_LOCATION_LOCAL` 0) | `#xFEED0000` | `local-base` (`#xC0000000`) + offset |
| main (`CELL_GCM_LOCATION_MAIN` 1) | `#xFEED0001` | through the IO map (`rsx-io`) |
| semaphores | `#x66606660`, `#x66616661` | `label-base` + offset |
| reports | `#x66626660` | `label-base` + `#x1400` + offset |

IO map: `io-map` holds the effective 1 MiB page of each of the 512 IO
pages (`#xFFFF` unmapped), filled by `rsx-map-io` / `rsx-unmap-io`. Until
the first page is mapped (`io-mapped` 0) IO offset 0 is at `io-base` and
the space is linear, which is what the hand-built tests use.

Display: `display-offset/pitch/width/height` (8 buffers, offsets in local
memory) and `display-count` are set by `cellGcmSetDisplayBuffer`. A flip
method (`GCM_FLIP_COMMAND`, `GCM_FLIP_HEAD`) calls `rsx-flip`: the buffer
becomes `flip-buffer`, `flips` counts it, `flip-status` becomes 0
(`CELL_GCM_DISPLAY_FLIP_STATUS_DONE`), label 1 (16 bytes at `label-base` +
#x10, what `cellGcmSetWaitFlip` waits on) is cleared, and `flip-handlers`
counts a flip handler call the HLE owes the PPU. With `flip-sync` 1 (the
HLE's `CELL_GCM_DISPLAY_VSYNC` flip mode) the picture is still the one the
FIFO passes the flip method with, but the flip is done, label, status and
handler, only at the display's next vertical blank, when the HLE calls
`rsx-vblank`. Meanwhile (`flip-wait` 1) label 1 holds -1 and the FIFO goes
on: a command list waits for the flip only where it waits for label 1. A
second flip method in that time takes the first one's place ("Flips on a
console", below). `shown-buffer` is the buffer of the last flip that is
done. Before the event the buffer's bytes are hashed: `first-content` keeps the first flip showing more
than one colour, and `cpu-frames` counts the flips whose bytes changed since
that buffer's previous flip with no RSX write into it (`display-written`,
which `rsx-display-wrote` sets for copies, uploads and the presenter's
write-back). Every byte counts (`rsx-picture-hash`, `nv406e.lisp`:
0.16 ms for 1280 x 720 on a Ryzen 5 7500F), and the presenter takes the hash
over (`display-hashed`) to see whether the picture must be uploaded; a buffer
above 64 KiB that the RSX wrote is not hashed here. `transfers` counts NV0039 copies, `blits` NV308A uploads and
NV3089 blits, `draws` and `clears` the 3D engine's, presenter or not, and
`first-draw` the frame of the first draw. `texture-formats` keeps a bit
for each texture format a fragment unit was on with. `GCM_SET_USER_COMMAND`
raises the user interrupt: its cause joins `user-causes` (16 at most, the
FIFO waits beyond), one user handler call owed for each
(`rsx-take-user-cause` hands the oldest out).

Events: after each `gfx-clear` (one per surface of a `CLEAR_SURFACE`),
each `gfx-draw` and each flip, the RSX calls `(rsx-event rsx kind)` with
`+rsx-event-clear+`, `+rsx-event-draw+` or `+rsx-event-flip+`, while the
state is that of the event. The definition here does nothing. The
presenter (`src/present`) defines it again: the last definition loaded is
the one ECL calls and ctil lowers. Builds without the presenter (the HLE
and loader tests, the disc test) keep the empty one.

Guest-memory objects in the abstract state are **addresses**
(`attachment address/pitch`, `depth-attachment`, `vertex-buffer
address`, `index address`); a run-time cache turns them into host
objects. `rsx-host-fields` maps a changed memory field to the host fields
it resolves to (`vertex-buffer address` to `buffer` and `offset`), which
is what `vk-state-change-plan` takes.

### Flips on a console

Measured on a PS3 with system software 4.92, in the VSYNC flip mode at
1920x1080: 40 rounds, each begun 2 ms after a vertical blank, of label 100,
`cellGcmSetFlip` once or twice with no wait between, and label 101. Times in
us from the flush, least / middle / most; "here" is the middle of an mle kit
on a PC.

| | One flip | here | Two flips | here |
|---|---|---|---|---|
| label 100 | 6.6 / 6.7 / 7.2 | 4.2 | 6.5 / 6.7 / 8.8 | 4.3 |
| label 1 becomes -1 | 162 / 292 / 5419 | 4.2 | 268 / 297 / 553 | 4.3 |
| label 101 | 193 / 325 / 5459 | 8.0 | 970 / 1147 / 1333 | 8.9 |
| label 1 is 0 again | 14551 / 14606 / 14664 | 14865 | 14563 / 14608 / 14660 | 14285 |
| flip handler calls | 1 in each round | 1 | 1 in each round | 1 |

So the FIFO goes on past a flip that waits for the vblank, and past a second
one too, and two flips have one end and one handler call.

Two more programs, on the same console and in the same mode, read the display
buffer's id (`cellGcmGetCurrentDisplayBufferId`) from 2 ms after a vertical
blank on, 40 rounds each, from buffer 0. All 40 rounds of a row are alike,
and none shows a buffer between:

| Within one vertical blank | Buffer after it | Handler calls |
|---|---|---|
| one, two, three flips of the FIFO, to 1, 2, 3 | the last one's | 1 |
| an immediate flip to 2 (`cellGcmSetFlipImmediate`) | 2 | 1 |
| the FIFO's flip to 1, 1 ms later an immediate one to 2 | 1 | 1 |
| an immediate flip to 2, 1 ms later the FIFO's to 1 | 1 | 1 |
| an immediate flip to 2, 1 ms later one to 3 | 3 | 1 |

A flip of the FIFO that waits stands whatever comes beside it, and the
immediate one is lost: its call gives 0 all the same. Between two of one kind
the later one stands. `gcm-flip-immediate-vsync` and `gcm-service`
(`gcmsys.lisp`) do this, and `hle_gcm` has the rows.

The commands that the console's library writes for a flip, as the last
program printed them: the queue method (`#xE944` 1); through the semaphore
memory `#x56616661`, 0 to offset `#x30` and the wait for 1 there; a call to
offset 0; label 1's -1 (offset `#x10`); and the flip method (`#xE924`
`#x80000101`). By the differences of the middles in the first table, what
stands before label 1 takes about 285 us, label 1 to label 101 about 33 us,
and the second pair about 820 us. The queue method alone takes 35 us
(middle), so most of the 285 us lies in what follows it; how it divides was
not measured. The display sets the 1 (below). Here the library writes one flip
method and none of this takes time. That is not modelled: the order of what a
program sees is the same, and no program is known to count on the delay.

#### When a flip is shown

The wait between the queue method and label 1 is for the display: the memory
`#x56616661` is the device area (`sys_rsx_device_map`), and the display
answers the 0 at `#x30` with 1.
Programs that open the RSX by LV2's syscalls, filmed on a PS3 with system
software 4.92, 1280x720, 300 flips or more each, all of them done and counted:

| Set-up | Flips by command | The other flips | The screen |
|---|---|---|---|
| syscalls | none | `sys_rsx_context_attribute` `#x102` | black |
| libgcm's | 300, without the wait | `#x102` | black |
| syscalls | 1, with the wait | `#x102` | black |
| syscalls | 2, with the wait, of one buffer | `#x102`, both buffers | shows |
| syscalls | 60 or 300, with the wait | `#x102` | shows |

So nothing is shown before the second flip that waits, and everything after
it. Why the first does not do is not known. `rsx-display-waits` models that:
the flips of a dark display are done, and the presenter is not told of them.

### Kills and textures of a draw of our own

`src/isel/grvrsx.lisp` writes grv's `sample` as the instruction whose `DEFINSN` gives `FP-SAMPLE` the same level and flags
(TEX, TXP, TXL, TXB), at coordinates that are one register's or are moved into one. How many dimensions the texture has,
whether its texel is compared with the third coordinate and whether its coordinates are normalised is the unit's state, so
the instruction does not say it. Refused are a sample with gradients (TXD), one in a vertex program, one of a layer of a
texture, and what is no plain sample (a fetch, a gather, a size), for which the chip has no instruction.

`DEFINE-RSX-FIELDS` names the parts of a method's value once: `RSX-PART` reads one where the method's effect on the abstract
state is derived (`texture.lisp`), `RSX-WORD` puts a value together where commands are made.

`tests/lv2/texture.c` ran on a PS3 with system software 4.92 on 2026-12-23. Each draw covers 64 x 64 pixels with an 8 x 8
texture of A8R8G8B8 in the chip's own memory, so every texture is enlarged, by eight:

| Asked | The console |
|---|---|
| KIL by a varying, with bit 7 of `SET_SHADER_CONTROL` | right in each pixel |
| TEX, the nearest texel, a texture in rows of 64 bytes | right in each pixel |
| the same without LN in its format: Morton's order, x the lowest bit | right in each pixel |
| TEX at coordinates that the program worked out | right in each pixel |
| KIL by the alpha that TEX has just given | right in each pixel: the chip waited for the texel by itself |
| TXP, with r and q both 2 | right in each pixel |
| TXL at level 1, which lies behind level 0 with the same pitch | right in each pixel |
| the filter between the texels of an enlarged texture | at most 2 of 255 from the exact mean |

That shows these parts of a unit's words as `texture.lisp` has them: the offset and the location, LN against Morton's order,
the pitch, the remap `AAE4h` as a whole, two levels, the nearest texel and the filter for enlarging. What no draw could tell
apart, and what is therefore still by reading:

- **the size:** width and height were both 8, so their halves could be the other way round; no size was other than a power of 2;
- **a texture made smaller:** its filter was never used, nor the level that the chip chooses by itself;
- **TXP:** that the chip divides, but not that it does so by q and not by r. Nor that TEX does not divide: q was 1 there;
- **the depth,** always 1, and **the address modes:** one of eight, clamp to edge, reached in the last draw alone;
- **`INVALIDATE_L2`:** no texture changed after the chip had read it;
- **bit 7 of `SET_SHADER_CONTROL`:** no kill was tried without it;
- **a unit without the state that the firmware's library sends first** (`SET_TEXTURE_CONTROL2` among it): each list began with it.

The draws of `texture.c` after those eight ask for each of these but the last, and `texture.c` works out what is right from the
address modes and levels as this directory describes them. **No console has run them yet**; our software rasterizer gives all
of them.

Between the texels our rasterizer gives the exact mean and the chip does not. Weights cut down to 8 or 9 bits give 231 of the
256 channels of the row that was logged, and the others 1 away; that is a fit, not the rule.

### A machine's screen from its own rules

The RSX has floats alone and a machine's pixel is whole numbers, so a pixel's program goes through three passes that know
nothing of the RSX but its limit: the rules' bodies become a graph (`src/core/grvpixel.lisp`), each number a float that is it
exactly (`src/core/grvwhole.lisp`), the graph a fragment program (`src/isel/grvrsx.lisp`). A word that a rule reads is a
sample at the middle of its texel. `tests/lv2/screen.c` does that for the MC6847 (`src/isa/mc6847`): eight settings of its pins
are programs of 90 to 147 instructions with 5 registers, and in our software rasterizer all 49152 pixels of each are the
processor's. **No console has run it yet.**

What is missing for a machine that draws many primitives: a pixel that reads its own target, and a memory larger than one
texture.

### The ways of a real picture's draws

`tests/lv2/path.c` asks for vertex arrays and indices in the RSX's memory and in main memory, constants of both programs changed
between two draws, blending and depth, each pixel against what it has to be, and then which vertex's colour a flat primitive
has. For the last our own answer is no measure: on 2026-12-23 our renderer gave a triangle, of a strip and a fan too, its last
vertex's, a quad its first, a strip's quad its last, and drew a polygon as a fan of triangles, each with its last. **No console
has run it yet.**

### A draw on a console

What a PS3 with system software 4.92 showed on 2026-12-22, by lists of a program that opens the RSX with LV2's syscalls
(`tests/lv2/draw.c`, `whole.c`); each cost a standstill of the chip or a wrong picture before it was known:

- **Every memory that the 3D class reads or writes through is named first,** all of `SET_CONTEXT_DMA_*`. A state with a
  fragment program and without `CONTEXT_DMA_A` and `B` stopped the chip; with all of them named it is taken. (Which of
  its methods stopped it was not seen.)
- **A flip changes the 3D state.** After one, a clear and a triangle went into the display's buffer, 1280 x 720, with the
  programs and corners of the list before it and neither its surface nor its viewport. So a draw's state is given anew
  after each flip. That the system draws its own menu there is a guess.
- **Nothing that waits stands between `SET_BEGIN_END` and its end.** The reference counter behind a triangle's third corner
  never came, though the triangle was on the screen; behind the first and the second it had come, and behind the end it does.

A standstill lasts beyond the program: `sys_rsx_context_free` answers 0 and wakes nothing, and the console has to be
switched off. LV2's page for the program (`sys_rsx_context_allocate`) then had 7 at `0DD8h`, 1 at `12F0h` and `103h` at
`12F4h`, and FFFFh in 15 words 18h apart from `0C5Ch` on. What they say is not known.

With that, two triangles were drawn by programs that `src/isel/grvrsx.lisp` made. The one of a single colour is ours in
each of the 16384 pixels. The one with a colour a corner has the same shape, and in the row compared 7 of 60 pixels are
one step lower in one colour.

### The fragment program's floats on a console

The exact bits from a surface of four 32-bit floats (`whole.c`), the same day:

| What | The console | Seen |
|---|---|---|
| ADD, MUL, FLR, SLT, SGE, SEQ on whole numbers up to 2^24 | exact | 68 of 68 |
| ADD where the sum has more than 24 bits | cut off, toward zero | the 6 that can tell |
| MUL where the product has more | the nearest, but of two ties one was odd (4097 * 4097 is 4B801001) | 1 of 10 is another than the nearest even |
| MAD | rounded twice | 4 of 4 |
| RCP of 3, 7, 4096, 16777215 | the nearest | 4 of 4 |
| a number below 2^-126 | 0 in ADD and MUL, as an operand and as a result; MOV keeps its bits | 2 and 2 |
| a varying with one value at all corners | that value in each pixel, up to 2^24 | 16 of 16 |
| a varying that grows by 1 a pixel | a little low in each pixel (3F7FFFFE for 1); with FLR(v + 0.5) right | 4 of 4 |

Our interpreter (`fp.lisp`) rounds sums to the nearest and keeps small numbers, and our rasterizer loses the last bit of
a varying from some 2^18 on: both differ from the console there.

## The command processor (`fifo.lisp`)

`(rsx-run rsx limit)` runs commands from GET to PUT (IO offsets in the
`CellGcmControl` registers at `control`: PUT +0, GET +4, REF +8), writes
GET back after each, and leaves the reason it stopped in `rsx-status`:

| Status | When |
|---|---|
| `+rsx-idle+` | GET reached PUT, or a command's arguments are not all before PUT yet |
| `+rsx-spin+` | a jump to itself (libgcm's idle loop) |
| `+rsx-blocked+` | `NV406E_SEMAPHORE_ACQUIRE` does not hold; the command runs again next time |
| `+rsx-limit+` | LIMIT commands ran |
| `+rsx-error+` | an invalid header, a call within a call, a return without a call, a GET that is not mapped, a label whose memory was never named |

Headers: increment and non-increment (bit 30) method writes with an
11-bit count (count 0 is a NOP), the old (`001` + 29 bits) and new (`..01`)
jumps, call (`..10`, one level, as the RSX) and return (`0x00020000`).
The method field includes the subchannel bits, and the classes sit one per
subchannel, so the address alone names the method.

Draws: `SET_BEGIN_END(prim)` sets the topology; each `DRAW_ARRAYS` /
`DRAW_INDEX_ARRAY` value is a range of up to 256; contiguous ranges are
merged (a long strip is sent in pieces) and become one `gfx-draw` at a gap
or at `SET_BEGIN_END(0)`. Indexed draws take `SET_VERTEX_DATA_BASE_INDEX`
as the vertex offset. Immediate vertex data: every `SET_VERTEX_DATA*_M`
method sets its attribute's current value (four floats in the
`SET_VERTEX_DATA4F_M` registers, which an attribute with no array reads);
in a batch, the write that completes attribute 0 makes a vertex of the 16
current values (`rsx-immediate`). A run of them is a direct `gfx-draw` of
its own, in order with the batch's ranges; `INLINE_ARRAY`'s vertices, in
the arrays' formats, join the same run. `rsx-immediate-count` is its
vertex count while its `rsx-event` runs, and the presenter takes every
attribute from those vertices. `ARRAY_ELEMENT16` and
`ARRAY_ELEMENT32` are indices in the command's words: a run of them is one
indexed `gfx-draw`, in order with the rest, and the RSX keeps them as an
index array of 32-bit indices in memory its machine gives it
(`rsx-element-base`; 65536 of them), so a presenter reads them as any
other. `CLEAR_SURFACE` makes one `gfx-clear-masked` per
active colour surface and one depth/stencil `gfx-clear`.

`rsx-assemble` builds command buffers at compile time:

```lisp
(rsx-assemble #x1000
  '((NV4097_SET_DEPTH_FUNC #x203 1 1)               ; incrementing: FUNC, MASK, TEST
    (:ni NV4097_DRAW_ARRAYS #xFF000000 #x2B000100)  ; non-incrementing
    (:call sub) done (:jump done)
    sub (NV4097_SET_BEGIN_END 0) (:return)))
```

## RSX to Vulkan

`tests/isa/rsx/plan.lisp` runs a frame through the FIFO, takes the fields that
change between draws, and plans them for a Vulkan 1.3 pipeline with every
core dynamic state, and for one with extended dynamic state 3 as well:

```
draw 2 changes ((raster cull-mode) (raster front-face) (depth compare))
  1.3:  (:COST 3 :COMMANDS ("vkCmdSetCullMode" "vkCmdSetFrontFace" "vkCmdSetDepthCompareOp") :PIPELINE NIL)
draw 3 changes ((blend enable) (blend src-color) (blend dst-color) (blend src-alpha) (blend dst-alpha) (blend write-mask))
  1.3:  (:COST 25 :COMMANDS NIL :PIPELINE :SWITCH)
  eds3: (:COST 3 :COMMANDS ("vkCmdSetColorBlendEnableEXT" "vkCmdSetColorBlendEquationEXT" "vkCmdSetColorWriteMaskEXT") :PIPELINE NIL)
draw 5 changes ((primitive topology) (vertex-buffer address) (index address))
  1.3:  (:COST 5 :COMMANDS ("vkCmdSetPrimitiveTopology" "vkCmdBindVertexBuffers2" "vkCmdBindIndexBuffer2") :PIPELINE NIL)
draw 6 changes ((alpha-test enable) (alpha-test compare) (alpha-test reference))
  1.3:  (:COST 25 :COMMANDS NIL :PIPELINE :SWITCH)
```

The alpha test has no Vulkan state; it becomes part of the fragment
shader, so a change is a pipeline switch.

## The abstract state: what the RSX added (`src/core/gfx/gfx.lisp`)

* `topology` `line-loop`; `blend-op` `add-signed`, `reverse-add-signed`,
  `reverse-subtract-signed`; `shade-model` (`smooth`, `flat`).
* `raster` `shade-model`, `point-size`; group `alpha-test` (`enable`,
  `compare`, `reference`).
* `address` (and `pitch`) of `attachment`, `depth-attachment`,
  `vertex-buffer`, `index`: guest memory.
* `clear` `write-mask` (`gfx-clear` writes `#xF`, `gfx-clear-masked`
  another mask); `gfx-collect-writes` for matchers.

## How the HLE drives it (`src/sys/ps3/lv2/gcmsys.lisp`)

The HLE owns one machine, `*gcm-rsx*` (`SYS.PS3.LV2` uses `ISA.RSX`).

* `_cellGcmInitBody(context, cmdSize, ioSize, ioAddress)` resets it, maps
  the IO region at IO offset 0, allocates the control registers
  (`cellGcmGetControlRegister`; PUT = GET = #x1000, REF = #xFFFFFFFF),
  the label area (256 labels of 16 bytes, each holding LV2's four words
  1337C0D3 1337BABE 1337BEEF 1337F001 until the program writes it, label 1,
  the flip's, holding 0; reports at +#x1400, 2048 of 16 bytes), the offset table, display/tile/z-cull info, and sets the
  registers the real init leaves set (DMA objects of the semaphores,
  reports, surfaces; default surface format and pitches). The default
  context is the IO region in 32 KiB segments, the first 4 KiB reserved:
  begin = ioAddress + #x1000, end = ioAddress + #x8000 - 4, and its
  callback is the OPD of the HLE function `cellGcmCallback`.
* `cellGcmCallback` (the context is full): PUT to current, an old-style
  jump to the next segment (the first after the last) written at current,
  the context moved there, the FIFO run (`gcm-service`). Since the RSX runs
  synchronously, it has left the next segment once it caught up with PUT.
* IO map: `cellGcmMapMainMemory` (first free run of pages), `MapEaIoAddress`
  (`WithFlags`), `UnmapIoAddress`, `UnmapEaIoAddress`, `AddressToOffset`,
  `IoOffsetToAddress`, `GetOffsetTable` (the guest's u16 tables mirror the
  RSX's IO -> EA pages and the HLE's EA -> IO pages), `Reserve/
  UnreserveIoMapSize`, `GetMaxIoMapSize`.
* Labels and reports: `GetLabelAddress(i)` = `label-base` + 16 i;
  `GetReportDataAddressLocation` (local: `label-base` + #x1400 + 16 i; main:
  IO offset #x0E000000 + 16 i), `GetReport*`, `GetTimeStamp*`.
* Display and flips: `SetDisplayBuffer`, `GetDisplayInfo`; `SetFlip` (the
  flip command, then PUT to current and the FIFO run), `SetPrepareFlip`
  (the buffer queued under a flip index, which it returns, and the queue
  method `GCM_DRIVER_QUEUE` in the FIFO: nothing shows),
  `_cellGcmSetFlipCommand` (no flush), `...WithWaitLabel` (a semaphore
  acquire first), `SetWaitFlip` (acquire label 1 == 0), `Get/Reset/
  SetFlipStatus` (`GetFlipStatus` runs the FIFO first), `SetFlipMode`,
  `SetFlipImmediate` (the buffer queued under a flip index: `rsx-flip` at
  once without the FIFO, or at the next vblank in VSYNC),
  `GetDisplayBufferByFlipIndex`, the handlers, `GetLastFlipTime`,
  `GetVBlankCount`.
* Tiles and z-cull: `SetTile` and `SetTileInfo` (checked, packed into the guest's tile
  info as the real library packs it; the RSX does not untile yet),
  `BindZcull`/`SetZcull`, `GetTiledPitchSize` (the table of pitches).

### Who runs the FIFO: `gcm-service`

The game moves PUT with a plain store (`cellGcmFlush` is inline), so the
RSX runs when someone calls `(gcm-service)` (exported by `SYS.PS3.LV2`): it
runs the FIFO from GET towards PUT (up to #x100000 commands) and returns
`rsx-status`; it costs a few loads when GET = PUT. The GCM functions that
need the RSX call it (`SetFlip`, `GetFlipStatus`, the callback, the
report reads). **The PPU scheduler must call it** whenever a thread
yields, sleeps (`sys_timer_usleep`, `sys_ppu_thread_yield`, lwmutex and
event waits) and when every thread waits: games wait for the RSX by
polling REF or a label between sleeps (BLES02219 does: see below).

`(gcm-vblank)` is a vertical blank: the platform's timer should call it
60 times a second (the scheduler, until there is a timer). It counts
`cellGcmGetVBlankCount` and owes the vblank handler a call.
`(gcm-next-handler)` returns the OPD of a handler the RSX owes the PPU (0
for none), flip handlers first (their argument in `*gcm-handler-arg*` is
the head, 1), then user handlers (the user command's cause), then vblank
handlers (the head); the scheduler runs it as the interrupt thread would:
`handler(arg)` on a stack of its own, to completion, before the threads
continue.

`*gcm-trace*` 1 prints each call that configures the RSX.

### BLES02219

With `XSPE_CONTINUE=2` and `gcm-service` after every 200000 instructions:
`_cellGcmInitBody(ctx, cmdSize #x100000, ioSize #x400000, ioAddress
#x30200000)`, `cellGcmMapMainMemory(#x30700000, 1 MiB)` -> IO #x400000,
`cellGcmBindZcull(0, #x300000, 1280, 768)`, display buffers 0 and 1 at
local #x6C0000 and #xA44000 (1280 x 720, pitch 5120), another 1 MiB at IO
#x500000, `cellGcmSetFlipMode(1)` (hsync), then `cellGcmSetFlip(ctx, 0)`:
the RSX runs 59 commands (a call into the second mapped region and back,
then colour mask, blend, depth test less, smooth shading, back-face
culling, DMA objects, the surface: A8R8G8B8 + Z24S8 at local #x6C0000 /
#x300000, pitch 5120) and the first flip, to buffer 0. Then BLES02219 sets its
vblank and flip handlers, calls a dozen functions of libraries the HLE
does not have yet, and loops on `sys_timer_usleep` (syscall 141, the
scheduler's, not in this branch) with PUT = GET: no clear or draw is sent
before that loop ends.

## Coverage

All 394 RSX forms (282 methods/registers across NV4097, NV406E, GCM, NV0039, NV3062, NV309E, NV308A,
NV3089; 45 vertex program opcodes including `PSH`/`POP`; 67 fragment program opcodes including
`TEXBEM`/`TXPBEM`/`BEMLUM`/`TIMESWTEX`/`CAL`) have semantics (100%):

* Textures (16 fragment, 4 vertex): decoded into the abstract `texture` and `sampler` groups
  (`texture.lisp`, [docs/texfmt.md](../../../docs/texfmt.md)), including `NV4097_SET_TEXTURE_CONTROL2`;
  formats are core texel formats (`format.lisp`).
* Transfers (`xfer.lisp`): `NV0039` strided/contiguous memory copies with DMA notifications, `NV308A` CPU
  uploads and `NV3089` scaled/unscaled 2D blits to both linear (`NV3062`) and Morton-swizzled (`NV309E`)
  destinations.
* 3D state (`nv4097.lisp`): surfaces, viewport/window offset, scissor/window clip rectangles, depth/stencil,
  fill/line/point polygon offset, 8-bit and FP16 (`SET_BLEND_COLOR2`) blend constants, conditional rendering
  (`SET_RENDER_ENABLE`), report counters (`CLEAR_REPORT_VALUE`/`GET_REPORT`), notifications, cache/ZCULL
  invalidation, and auxiliary fixed-function/shader state decoders.
* Byte order: vertex and index data are big-endian in guest memory; the VkFormats name the component layout
  only.
* Program formats: the transform (vertex) program is 4-word instructions
  in RSX memory (uploaded through `SET_TRANSFORM_PROGRAM`); the fragment
  program is 4-word instructions in guest memory at the shader address
  (halfword-swapped, with inline constants). Both are ISAs of their own,
  `vp.lisp` (`RSX-VPV`, `RSX-VPS`) and `fp.lisp` (`RSX-FP`), with
  interpreters, translated to SPIR-V by `src/isel/rsxspv*.lisp`
  ([docs/shade.md](../../../docs/shade.md)); their identities are recorded in
  the state (`program` of the vertex stage: upload count and start slot; of
  the fragment stage: the guest address).

## Tests

| Test | What |
|---|---|
| `rsx_fifo` | a hand-built command buffer in steps of PUT: state, draws and clears, a call, labels, a blocking acquire, a flip, a copy, an error |
| `rsx_viewportz` | the RSX viewport's Z range (plain, offset and reflected depth-negative-one) and default last-vertex provoking vertex |
| `rsx_bidir` | bidirectional RSX guest/host round-trips: all 10 enumerations (`rsx->gfx` <-> `gfx->rsx`), explicit `:gddr3`/`:xdr`/`:label`/`:report` memory spaces and `rsx-ea-to-io`, FIFO assemble/disassemble, runtime `rsx-emit-*` executed by `rsx-run`, VP/FP 4-word encode/decode, `rsx-state-change-plan`/`rsx-op-plan`, and `passplan-solve`/`:rsx` |
| `rsx_cost` | declarative RSX (`rsx-nv47`) and Cell heterogeneous topology cost composition (`cell-topology-cost`, `cell-bus`, `cell-best-domain`): PPU vs SPU vs RSX placement, 256 KiB LS residency/tiling, and asymmetric GDDR3 readback penalty |
| `rsx_frames` | what makes a frame with no presenter: copies, an upload, a scaled blit, a draw, a clear, and the flips showing bytes the CPU wrote |
| `rsx_plan` | the method table, format tables against the Vulkan registry, per-method and per-draw Vulkan plans |
| `lower_rsx` | the FIFO and methods through `ctil --emit` and `cc`, against golden output |
| `hle_gcm` | cellGcmSys: init, the IO map, labels, the command buffer and its wrap, flips, flip status, handlers, tiles |
| `present_trace`, `present_gpu` | a frame through the presenter (`src/present/README.md`) |
