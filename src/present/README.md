# src/present: the abstract graphics state on the GPU host, shown

(On a 3dfx Voodoo, `-DXSPE_GPU=voodoo`, the same interface is vdpkg.lisp,
vdhosts.lisp, vdframe.lisp and vdraster.lisp: src/isa/voodoo/README.md,
"The GPU host". On Direct3D 12, `-DXSPE_GPU=dx12`, it is dx12pkg.lisp,
dx12hosts.lisp, dx12shader.lisp and dx12frame.lisp. On Metal 4,
`-DXSPE_GPU=mtl`, it is
mtlpkg.lisp, mtlhosts.lisp, mtlshade.lisp, state.lisp, mtlstate.lisp, common.lisp
and mtlframe.lisp. On the CPU, `-DXSPE_GPU=sw`, it is swpkg.lisp, vdhosts.lisp,
swframe.lisp, swshade.lisp and swraster.lisp: "On the CPU" below. On an Adreno,
`-DXSPE_GPU=adreno`, the same with a8hosts.lisp in vdhosts.lisp's place: the
pictures through KGSL, src/isa/adreno/README.md, "The Adreno screen".)

The presenter draws what the abstract graphics state says
(`src/core/gfx/gfx.lisp`, [docs/gfx.md](../../docs/gfx.md)), whatever GPU
wrote it, with Vulkan commands recorded by the emitter of `src/isa/vk`,
and shows each frame in an SDL3 window or offscreen. Every machine uses
it: the device layer's host interfaces are declared once, here
(`hosts.lisp`), and nothing in it names a GPU. What only one GPU needs is
that GPU's pair with Vulkan: the RSX's draws from guest memory, its
programs, textures and surfaces are `src/isel/rsxvk*.lisp` (package
`RSXVK`), loaded when the build's guests include the RSX.

Package `PRESENT` (uses `CL`, `CORE`, `ISA.VK`; the SPIR-V builder of
`ISA.SPIRV` by qualified names). It loads after the Vulkan and SPIR-V
areas, before `src/isel` (whose pairs use it).

| File | Role |
|---|---|
| `package.lisp` | the Vulkan package and its exports |
| `hosts.lisp` | the Vulkan device layer as `defhost`s (`host-vkp-*`): open, images, upload buffer, frames, pixels, dump |
| `shader.lisp` | the placeholder SPIR-V vertex and fragment shaders, built at run time (kept as a fallback and for tests) |
| `state.lisp` | the `define-present-state` macro defining the 54 shared `present` slots across GPU hosts |
| `vkstate.lisp` | the Vulkan `present` state struct and scratch objects |
| `common.lisp` | backend-neutral presenter core shared across GPU hosts (`present-mix`, `define-present-key-fn`, `present-copy-gfx`, `present-surface-name`, upload chunk tracking, target/pipeline cache lookup and eviction, `present-fit-rect`, `present-align`, `present-skip`, `present-note-no-format`) |
| `frame.lisp` | the Vulkan presenter: frames, renderings to the state's targets, clears, pipelines (`present-pass`, `present-clear`, `present-pipeline`, `present-frame-end`); `present-gpu-open`/`-close`, which a GPU's pair defines again |
| `mtlpkg.lisp`, `mtlhosts.lisp`, `mtlshade.lisp`, `mtlstate.lisp`, `mtlframe.lisp` | the Metal 4 presenter (`XSPE_GPU=mtl`) over `ISA.MTL`, binary AIR 2.9 (`ISA.AIR`), and `tools/ctil/resolute/metal`, sharing `state.lisp`, `common.lisp`, and `texcache.lisp` |
| `picture.lisp` | pictures a machine makes itself (a display area read on the CPU), uploaded and shown (`present-picture`, `present-show`) |
| `sx.lisp` | integer shader expressions: Lisp forms written as SPIR-V instructions when a shader is built (`sx`, `define-sx`, `define-sx-params`), and the bodies of a machine's lane functions (`deflane`) |
| `sxgrv.lisp` | the non-Vulkan sink for `sx`: builds the same shader forms as `grv` RVSDG nodes (`src/isel/grv.lisp`) for raw GPU and CPU compute hosts (`amdgpu`, `i915`, `sw`, `adreno`) |
| `texcache.lisp` | the generic texture cache, for every GPU and both hosts: entries by key (address, format, size, levels, layout, tile mode, pitch), a fixed bound of 256 taken over in turn, and page buckets whose write serials make an entry invalid, skipping bumps on unread buckets (`texcache-find`, `-uploaded`, `-wrote`, `-range-now`) |
| `input.lisp` | the generic vertex input and constant buffers: a draw's buffers, named by guest address in the abstract state, staged into the upload space (`present-stage-inputs`) through `present-guest-put`, which a machine defines over its memory; at most 64 KiB a buffer |
| `detile.lisp` | a texture layout's detile compute shader, written through SX from the machine's own offset lane function, as the Vita's layouts are (`docs/texfmt.md`, "Layouts"; `define-detile`; the Switch's from `mx-bl-offset`), a word path and a byte path; blocks of at most 16 MiB (`detile-reserve`) |
| `raster.lisp` | Vulkan compute rasterizer primitives (`present-raster-memory`, `-module-pipeline`, `-block`, `-block-data`, `-dispatch`, `-upload*`, `-read`, `-output`, `-hash-*`) over `host-vkp-raster-*` |
| `sxspr.lisp` | host-neutral PS1 SX compute rasterizer (`psx-spans`): shaders, primitive setup (`present-raster-open`, `-draw`, `-show`) shared across Vulkan, `amdgpu`, `sw`, `adreno`, and `i915` |
| `gputrack.lisp` | shared raw-GPU 4 KiB page/range tracker, static/dynamic splitter, budget predictor, and N-in-flight submission ring (`:GPUTRACK`) |
| `amraster.lisp` | `amdgpu` compute rasterizer backend (`XSPE_GPU=amdgpu`): VRAM local memory, `gputrack` N-in-flight submission ring (disjoint per-slot IB/kernarg/upload/output slices, per-submit dispatch & wave32 work caps), 4 KiB dirty-chunk upload hash-skip and coalescing, `grvrdna` wave32 pipelines, PM4 2D dispatches, built-in 16/32-bit rect-copy kernels, readback, and pipelined deferred FNV-1a RGB hashes |
| `swgrvraster.lisp` | CPU compute rasterizer backend (`XSPE_GPU=sw`, `adreno`): flat Data-Oriented snapshots of `grv` graphs executed on 8-lane `grvrun-wave` compute waves (`*GRV-GROUP-LOG2* = 3`), `gputrack` N-in-flight ring (disjoint per-slot upload/output slices), 4 KiB dirty-chunk upload hash-skip and coalescing, and pipelined deferred FNV-1a RGB hashes |
| `i9raster.lisp` | Intel gen 9 compute rasterizer backend (`XSPE_GPU=i915`, `cfl`): `gputrack` N-in-flight submission ring (disjoint per-slot batch BOs, CURBE/upload/output slices), 4 KiB dirty-chunk upload hash-skip and coalescing, SIMD16 `grvi915` pipelines (`*GRV-GROUP-LOG2* = 4`), batched 2D `GPGPU_WALKER` dispatches with per-submit cap (`*i9r-max-submit-dispatches*`), stateless A32 bindings, and pipelined deferred FNV-1a RGB hashes |
| `noraster.lisp` | fallback `present-raster-*` surface (`present-raster-open` -> `-1`) for hosts without a compute rasterizer (`mtl`, `d3dkmt_nv`, `dx12`, non-`cfl` `i915`) |
| `gxvk.lisp` | GameCube/Wii GX presenter bridge (`:gxvk`) on Vulkan: batched triangles, EFB coherence, GPU-kept copies (`XSPE_PRESENT_GX`, loaded when `gx` and Vulkan are present) |

| The RSX's pair (`src/isel`) | Role |
|---|---|
| `rsxvk.lisp` | the package `RSXVK`; draws (`present-draw`: arrays, indices, quads, the pipeline state, dynamic state) and flips (`present-flip`) |
| `rsxvkpg.lisp` | the RSX's vertex and fragment programs as shader modules: translated (`src/isel/rsxspvt.lisp`), cached by code and key, their constants uploaded and bound per draw ([docs/shade.md](../../docs/shade.md)) |
| `rsxvktx.lisp` | the texture cache: images, views, samplers, pushed bindings, render to texture ([docs/texfmt.md](../../docs/texfmt.md)) |
| `rsxvkvx.lisp` | every RSX vertex array as vertex input, converted by its format's plan |
| `rsxvksf.lisp` | write-back of display buffers, CPU-drawn display buffers |

| The GS's pair (`src/isel`) | Role |
|---|---|
| `gsvk.lisp` | the package `GSVK`: the GS's 4 MiB local memory as the raster memory 32 bits wide, the gs-swizzle layouts as `sx` forms, host to local transfers unpacked by a shader from their words (bulk data), pages uploaded from the machine's copy, the display circuits' picture made into the output image, read backs; the primitives the abstract state holds (`gs-corners`) queued and drawn in batches (sprites, triangles, points: `gsvk-flush`, a pixel walking the batch's primitives in order) or by a dispatch each (lines, primitives drawn in bands), the reference's pixel pipeline in `sx` with the GPU's floats for its float steps (`gsvk-open`, `gsvk-xfer-*`, `gsvk-upload-pages`, `gsvk-draw`, `gsvk-picture`, `gsvk-read`) |

| The Maxwell's DX12 pair (`src/isel`) | Role |
|---|---|
| `mxdx12.lisp` | the package `MXDX12` (`XSPE_GPU=dx12`): SM53-to-DXIL shader translation (`isel:define-dxil-translator mxdxil`), bindless handle tracking, dedicated VS/PS root signature, target/texture/sampler caches, CBV/vertex/index staging, and draws/clears onto `dx12*.lisp`, wired by thin machine event hooks in `src/sys/nx/gpudx12.lisp` |

The PS3 machine defines `rsx-event` again over `present-clear`,
`present-draw` and `present-flip` (`src/sys/ps3/present.lisp`); the PS1
and the PS2 show the pictures their display circuits make
(`src/sys/ps1/show.lisp`, `src/sys/ps2/show.lisp`).

### Textures for the shader translation

Set 0 of the pipeline layout holds the textures: 20 combined image
samplers, put there by the cheapest plan of the gfx DESCRIPTOR op the
device takes (src/isa/vk/sampler.lisp `vk-emit-descriptors`, VK-OP-CASE):
pushed per draw (vkCmdPushDescriptorSet, `VK_KHR_push_descriptor`) or,
where that is off (no extension, the driver table, `KIT_VK_OFF`), written
to a set of a per-frame pool (4096 sets, emptied when the frame begins)
and bound per draw (vkAllocateDescriptorSets, vkUpdateDescriptorSets,
vkCmdBindDescriptorSets); binding u
is RSX texture unit u (0..15 fragment, 16..19 vertex). An unset unit is a
1 x 1 (0, 0, 0, 0) dummy of its kind (a plain 2D one for kind none). A
texture, depth or not, is sampled in SHADER_READ_ONLY_OPTIMAL; a depth
render target read as a texture in DEPTH_STENCIL_READ_ONLY_OPTIMAL.

| Form | What |
|---|---|
| `(present-texture-kind rsx u)` | the canonical `texture-kind`: none 0, d2 1, d3 2, cube 3, d2-shadow 4, cube-shadow 5 (1D is d2; shadow: Depth=1 images, `OpImageSampleDref*`) |
| `(present-texture-control rsx u)` | bits 0..3 BX2 (x*2-1) of R G B A, 4..7 signed, 8..11 sRGB to linear (what no view format does), 12 unnormalised coordinates (divide by the size), 13 alpha kill |
| `(present-prepare-textures p rsx mask)` | before the rendering: uploads, layouts of the units in MASK, those the programs sample (present-draw calls it) |
| `(present-bind-textures p rsx mask)` | after the pipeline: set 0's units in MASK (present-draw passes #xFFFFF until the programs give their mask) |
| `(present-texture-view u)`, `(present-texture-sampler u)` | this draw's handles |

## Using it

```lisp
(present-open 1280 720 0)     ; 0 window if there is a display, else offscreen; 1 window; 2 offscreen
...                           ; run the GPU: its events are presented
(present-poll)                ; 1 once the window was asked to close
(host-vkp-pixel x y)          ; offscreen: the shown frame's pixel, R G B A from the top byte
(host-vkp-dump "frame.ppm")   ; offscreen: the shown frame as a PPM
(present-close)
```

`KIT_PRESENT_DUMP=<dir>` makes the device layer write every offscreen
frame as `<dir>/frame-NNNNN.ppm`; `KIT_VK_DEVICE=<n>` picks a physical
device (default: the first discrete GPU).

## What an event becomes

| Event | Vulkan |
|---|---|
| first event of a frame | `host-vkp-frame-begin`: a command buffer (the last frame waited for) |
| clear, draw for other surfaces | end the rendering, a barrier, `vkCmdBeginRendering` to the surfaces' images (the planner's `:pass :restart`) |
| clear | `vkCmdClearAttachments`, clamped to the rendering |
| clear of some colour channels | a draw of the clear rectangle with that colour write mask (`present-clear-masked`) |
| draw | pipeline (cached), dynamic state, vertex/index data, `vkCmdDraw[Indexed]` |
| flip | end the rendering; `host-vkp-frame-end` shows the display buffer's image |

* **Images.** A surface (colour or depth) is an image per guest address,
  width, height and VkFormat, made on first use (`host-vkp-image`, 32 in a
  cache). Colour images stay in `COLOR_ATTACHMENT_OPTIMAL`, depth images
  in `DEPTH_(STENCIL_)ATTACHMENT_OPTIMAL`. The guest memory behind a
  surface is not read or written yet: a frame the CPU draws shows black.
* **Pipelines.** The RSX state is copied to a scratch state and adjusted:
  the placeholder shaders, one viewport and scissor, Vulkan's topology,
  one sample, arrays 0 and 3 only (each its own binding), the formats of
  the rendering. The key is an FNV-1a hash of every baked field that none
  of the presenter's dynamic states covers (derived at expansion time
  from `gfx-baked-fields` and `vk-field-dynamic-mask`, as `vk-pipeline-apply`
  derives what a pipeline overrides); 64 pipelines in a cache.
* **Dynamic state.** Viewport, scissor, cull mode, front face, depth
  test/write/compare, stencil reference, blend constants: set before every
  draw (TODO: only what changed, with `vk-state-change-plan`). The viewport
  is the whole pass: the RSX puts a position at position / w * scale +
  offset and clips to its viewport clip, where Vulkan clips to [-w, w], so
  the translated vertex program applies the RSX's scale and offset itself
  (`rsxspv-vp-window`, its A and B in c[513] and c[514]) and the scissor,
  the RSX's within its viewport clip, does the clipping.
* **Data.** Vertex arrays 0 and 3 are copied from guest memory into a 16
  MiB host-visible buffer (reset each frame), each component swapped to
  little-endian by its size (`rsx-vertex-component-bytes`); without array 3
  a white constant (stride 0) is bound. Indices become u32, the restart
  index all ones (the planner's `:data` route), quads two triangles each.
  Topologies: quad strips draw as triangle strips, polygons as fans, line
  loops as line strips (without the closing line).

### The programs

Every draw uses the RSX's own programs, translated to SPIR-V
(`src/isel/rsxvkpg.lisp`, [docs/shade.md](../../docs/shade.md)): `present-draw`
calls `present-programs` first (modules from the cache or translated, the
constant banks into the upload buffer and bound as set 1), then prepares
and binds only the textures they sample (`present-program-texture-mask`).
A draw whose programs cannot be translated is skipped.

### The placeholder shaders

Before the RSX programs were translated, every draw used one pair built with
`spv-op` (SPIR-V 1.0, validated by `spirv-val`); it is still made at open:

* vertex: location 0 (array 0) to `Position` unchanged (the arrays are
  taken to hold clip coordinates), location 3 (array 3, the diffuse
  colour) to output location 0;
* fragment: input location 0 to colour attachment 0.

It drew a game's geometry as untextured, untransformed, vertex-coloured
triangles.

### Texture-environment stages (`envshade.lisp`)

A GPU whose fragments are coloured by fixed-function combiner stages (the
3DS's six TEV stages) says them in the abstract state: `env-stage`,
`env-buffer`, `fog` of source `depth-lut` with `fog-lut` and `fog-depth`,
`alpha-test`, textures 0-2. `present-env-module` writes the vertex shader
(location 0 to `Position` with y and z negated, locations 1-3 through) or
the fragment shader of a state from those fields: each stage's sources,
operands and operation as SPIR-V instructions, then the fog and the alpha
test. `present-env-key` is the hash of the fields the fragment shader is
written from, for a cache. What varies per draw (the stages' constants, the
buffer's first colour, the fog colour and table, the alpha reference) is
read from the draw's data block (set 1, binding 2). The file's header has
the binding contract. The pair `src/isel/picavk.lisp` uses it.

GX's stages (the GameCube's TEV: `tev-stage`, `tev-swap`, `tev-alpha`) have
a mode of their own, in integers (`envgx.lisp`): `present-gx-fragment-shader`
writes each stage as `src/isa/gx/raster.lisp` computes it, bit for bit (8-bit
operands, 11-bit registers, the scale's shifts and rounding, the compares,
the swap tables, the constants, the two-compare alpha test), so a draw on the
GPU gives the reference's pixels; `present-gx-key` hashes the mode with the
fields; `present-gx-vertex-shader` passes the CPU's clip position, two
colours and eight texture coordinates. The GX presenter bridge `src/present/gxvk.lisp` uses it.

### Skipped

Counted in `pr-skipped`: a draw without a fragment program or whose
programs fail to translate, arrays with no VkFormat (CMP), a zero viewport
or scissor, surfaces with no format, more data than the upload buffer
holds.

A colour clear with a partial channel mask (the RSX's NV4097_CLEAR_SURFACE
with some of R G B A) has no Vulkan command: `vk-op-plan` gives
`clear-masked` to the presenter. `present-clear-masked` draws the clear
rectangle as two triangles of the clear colour, through the placeholder
vertex shader and a fragment shader that writes every attachment of the
rendering. The pipeline's colour write mask is the clear's on its
attachment and 0 on the others.

## The device layer (resolute vulkan: `present.c`; resolute sdl3)

`tools/ctil/resolute/vulkan/present.c` holds what is platform, not command:
the Vulkan 1.3 instance and device (dynamic rendering, separate
depth/stencil layouts, and the extensions the emitter's pipeline chains
name: depth clip enable, provoking vertex, colour write enable, line
rasterization), the command pool, two frames in flight with a fence
each, the images, the upload buffer, an empty pipeline layout, and showing
a frame:

* offscreen: the image is blitted to an RGBA8 image and copied to a
  host-visible buffer; the frame's end does not wait for it, so the next
  frame records while the device runs it. The slot's next frame, a read
  back (`host-vkp-wait`), `host-vkp-pixel` and `host-vkp-dump` wait for it
  first. A read back's pixels are hashed in one call, `host-vkp-hash-rgb`
  (the PS2's picture hash, the FNV-1a of each pixel's R G B as the CPU makes
  it), not read a `host-vkp-get` a pixel. `host-vkp-hash-later` hashes a
  picture without a wait: the frame copies it into its slot's area of the
  write-back buffer (the upper half; a read back uses the lower), and the
  hash is made when that slot's fence is next waited for (its next frame's
  begin, `host-vkp-wait`, which waits for the older slot first), so the
  hashes come in their frames' order; `host-vkp-hashes` and
  `host-vkp-hash-take` give them (`--frame-hashes` on the PS2's `--gs gpu`);
* window (built with `-DCTIL_HAVE_SDL3` and `tools/ctil/resolute/sdl3`):
  SDL3 opens the window and gives the instance extensions and the surface;
  `host-vkp-poll` handles the window's events. The end of a frame blits
  the image to a picture of the swapchain's size and says so
  (`handover.h`); the display's thread (`show_thread`) waits for the
  swapchain's next image (FIFO present mode: a vertical blank away),
  copies the picture to it and presents. So the end of a frame never
  waits for the display: its caller holds the machine lock of `src/core/sched`,
  and the run loop that ends the guest's sleeps would stand still with it.
  Frames ended while one is shown are one frame to the display, the last.
  The queue has two users then, and each submit, present and wait of it
  takes a lock of its own for the call.

The description never calls SDL; the window is a mode of `host-vkp-open`.

The upload buffer is 256 MB of offsets. It is one allocation when the
device gives one that large; else it is split into chunks of a power of
two (at least 32 MB), each its own buffer: when the driver's maximum
allocation size is smaller, when the heap is less than 4 GB, or when an
allocation is refused (the NVIDIA GT 1030's driver 580 refuses 256 MB from
its 18 GB system heap; it gets two of 128 MB). `KIT_VK_UPLOAD_CHUNK=<MB>`
forces chunks for a test. Its memory is host memory the device reads over
the bus, unless the description opens with mode 16 (it never reads the
buffer back: `host-vkp-upload-to-guest` then refuses; the PS2 does, through
`machine-upload-write-only-p`) and the device has a DEVICE_LOCAL |
HOST_VISIBLE | HOST_COHERENT memory type on a heap of 4 GB or more
(resizable BAR, or an integrated GPU's one heap): the buffer is then device
memory the host writes, write-combined, which the shaders read locally.
Which one it got is said at open; a 256 MB BAR is not taken, and a refused
allocation falls back to host memory. `KIT_VK_UPLOAD_HOST=1` keeps it in
host memory for a test. A range the description uses lies in one chunk:
`pr-upload-size` is the end of the chunk being filled, so a range that
does not fit fails as before; `present-frame` moves to the next chunk when
a draw begins with less than a quarter of a chunk (at most 32 MB) left, and
`present-upload-room` when a range needs more. A buffer is bound by
`present-upload-buffer-of` and `present-upload-local`; `present.c` finds
the chunk of every offset it is given (set 1 and the rasterizers' set are
made once per chunk).

## A rasterizer's memory, drawn exactly (`raster.lisp`)

A GPU that keeps its frame buffer and textures in one memory of its own
(the PS1's VRAM) says each primitive in the abstract state: immediate
vertices, the rasterization `rules`, texture 0 and sampler 0, the combine
equation, the mask bit, dithering, scissor 0, colour target 0. The
presenter keeps that memory as a storage image (the device layer's raster
memory, `host-vkp-raster-*`): R16_UINT for the PS1's halfwords, or R32_UINT
for a memory of words (`present-raster-memory 1024 1024 32`: the GS's 4 MiB,
word i at (i mod 1024, i div 1024)), one a run; and draws each primitive with
a compute shader over the pixels it may cover; every pixel is computed as
the rules say, integer for integer, so the image equals the memory the
GPU's reference rasterizer draws. A barrier follows each dispatch. The
PS1's primitives are one dispatch each. The GS's are queued and drawn in
batches (src/isel/gsvk.lisp, `gsvk-flush`), one dispatch each, whose
invocation for a pixel walks the batch's primitives in the queue's order:
each pixel gets them in the reference's order with no barrier between them.
A batch holds only primitives whose pixels own their words (the pages it
reaches through FRAME and ZBUF are reached through one buffer each, and no
page it samples is written in it); the next one that does not fit, a line,
a primitive drawn in bands, and every other command on the memory (a
transfer, an upload, a CLUT put, a read back, the picture, a frame's end)
draw the batch first. A CLUT load makes the next row of a ring of CLUT rows
and each queued primitive reads its own row, so a load draws the batch
first only when the batch writes a page the load reads, or reads the row
the load makes. Host to local transfers are queued as chunks and
dispatched together, one invocation a pixel: a transfer that may write
bits a queued one writes (on its page through another buffer, or on its
pixels) dispatches the queue first, and the queue is dispatched
before each batch, before a CLUT load of one of its pages and before every
other command. The device is then the only holder of what it took: the
PS2's machine copy does not store those pixels under `--gs gpu`, and has
the pages back through a read back when it reads them
(src/sys/ps2/show.lisp).

Why not Vulkan's own rasterization: its coverage (pixel centres, its edge
arithmetic), its attribute interpolation and its blending (no 5-bit
channels as stored, no `(A - B) * C >> 7` on them) cannot reproduce the
PS1's. The compute shaders do (the triangle's spans are the reference's
16.16 DDA rows, the colours and texel coordinates its 20.12 planes from
the first vertex, recomputed per pixel from the per-primitive set-up the
CPU makes: `present-raster-triangle` repeats `src/isa/psxgpu/raster.lisp`'s).

Exact except: a primitive that samples texels it draws itself (its
pixels run in parallel; the reference draws rows in order, and the
hardware has a texture cache that neither models). Drawn: the rules
`psx-spans` into an `a1b5g5r5` target at 0, pitch 2048, textures
`index4`, `index8`, `a1b5g5r5` in the same memory. The GS's (`gs-corners`,
local memory layouts) are counted as skipped (TODO).

The shaders are built once at `present-raster-open` with `sx`
(`sx.lisp` on Vulkan, `sxgrv.lisp` on raw GPU and CPU hosts). `sxspr.lisp`
holds the host-neutral PS1 `psx-spans` shaders and primitive setup over the
`present-raster-*` compute surface implemented by `raster.lisp` (Vulkan),
`amraster.lisp` (`amdgpu`), `swgrvraster.lisp` (`sw` and `adreno`), and
`i9raster.lisp` (`i915` `cfl`); `src/isel/gsvk.lisp` uses the same surface for
the PS2 GS. Declarative host capabilities (`XSPE_GPU_HAS_VK` and
`XSPE_GPU_HAS_RASTER` in `src/files.cmake`) select these layers without
per-backend name lists, and hosts without a compute rasterizer load
`noraster.lisp`.
Their parameters are blocks of the upload buffer (`define-sx-params`
names the words), bound at a dynamic offset. Bulk data (a transfer's words)
follows its block in the same chunk (`present-raster-block-data`; a block
with no data takes 512 bytes). It goes in by spans, one host call each:
`host-vkp-put-span` for 32-bit words (records gathered over many calls),
`host-vkp-put-span64` for 64-bit ones, each its low half first (a GS
transfer's words as they came, held in `gsvk.lisp`'s buffer until their
dispatch). A shader reads it as `(up k)`: binding 3 is
the whole chunk, or its first maxStorageBufferRange bytes when the device's
range is less (lavapipe: 128 MiB of 256). A CLUT is not bulk data: the
PS1's is in its VRAM, and a GS CLUT load is a dispatch that reads the GS's
memory there into a row of the memory past the GS's words
(src/isel/gsvk.lisp). Values are i32 or i64 (`(i64 x)`, `(u64 x)`, `(i32 x)`; an
operation on both is an i64), so a form computes what Lisp computes on the
same integers; the 64-bit type and capability are declared at their first
use, on a device with shaderInt64 (`host-vkp-shader-int64`), and a module
that asks for them elsewhere is not built (said once). In a 32-bit memory
`sx-mem-and` and `sx-mem-or` change a word atomically, so two pixels that
share a word (the GS's 16-bit formats) are each written whole.
`present-raster-module-pipeline` makes a compute pipeline of the module
just built; `present-raster-dispatch` runs it.

## On the CPU (`-DXSPE_GPU=sw`: `swpkg.lisp`, `swframe.lisp`, `swshade.lisp`, `swraster.lisp`)

The software rasterizer is a GPU host whose GPU is the CPU, for cross-verification above all: the
abstract state drawn by the rules of the Vulkan specification, so that a frame drawn on it and on a
Vulkan device can be compared pixel by pixel (`tests/present/swgpu.cmake`). It opens no GPU and links
no Vulkan; its pictures go to the screen resolute (a window, or offscreen for `--shot`,
`--headless` and `KIT_PRESENT_DUMP`), as the SGX's and the i915's do.

- **The algorithm, not its mapping.** `swraster.lisp` says what is computed: the draw's vertices,
  then its triangles assembled, clipped and set up, then the tiles (32 x 32 pixels) of the area
  drawn. The vertex loop and the tile loop are `(declare (independent))` loops, and so are a tile
  row's edge functions and a clear's rows: ctil plans each onto the host ([docs/ctil.md](../../docs/ctil.md#independent-loops)),
  the outer ones onto its worker threads (`KIT_PAR_WORKERS`), the leaf ones onto its SIMD lanes
  (AVX2 where the build's ISA has it). Nothing here names a thread or a vector. A tile's
  triangles are taken in the draw's order, and the tiles do not overlap, so a frame is the same on
  any number of workers.
- **The rules** (the file's header names the specification's sections): positions on a 1/256-pixel
  grid, edge functions exact in 64-bit integers, one sample at the pixel centre with the top-left
  rule, depth linear and varyings perspective-correct, depth converted to the attachment's format
  before the compare, blending in float, logic ops on unorm channels, a channel stored as its
  format's field (`TEXFMT` fields of the target's format, made at build time). Points are the
  pixels whose centre is in the point's square; lines follow the Bresenham rule of
  `VK_EXT_line_rasterization` (the GL-era rule the consoles' GPUs drew by), wide lines that many
  pixels across, with the line stipple; the polygon modes line and point draw a polygon's own
  edges or vertices.
- **Surfaces** are the host's own, one for each guest address, size and format, as Vulkan's images
  are: a flip shows the surface at the display buffer's address. A colour surface drawn since it
  was last written back is stored into guest memory when the machine asks (`present-sw-write-back`:
  the PS3's at each flip and at a sync, as its Vulkan host), each pixel through `TEXFMT-STORE-FORM`.
- **Programs** (`swshade.lisp`): the machine's own, run on core's shading machine (`SHADE`) by the
  machine's reference interpreter. The pair defines three hooks again: `present-sw-program-begin`,
  `present-sw-vertex` and `present-sw-fragment`; each worker has its own `SHADE` and rows
  (`(par-worker)`). The PS3's pair is `src/sys/ps3/presentsw.lisp` (the RSX's `VP-RUN` and `FP-RUN`).
  Not SPIR-V on the CPU: the GPU hosts translate a machine's programs into their own language, and
  the reference interpreters are what those translations are checked against already, so the CPU
  runs the guest's semantics without a second translation of its own to trust.
- **Textures** (`swshade.lisp`): core's `SHADE-SAMPLE` hook over a snapshot of the texture units,
  texels through `TEXFMT-TEXEL`, BC1, BC2 and BC3 blocks through core's decoders (`codec/bc.lisp`), the
  machine's layouts and levels (the hook `present-sw-texel-offset`: the PS3's from
  `src/isa/rsx/texture.lisp`), the level of detail of the specification (explicit, gradients, the
  biases, the sampler's clamp; mipmap modes nearest and linear), nearest and bilinear filters, every
  address mode, the swizzle and the unit's sRGB and expand controls.
- **Named gaps**, each said once and counted in the closing summary: the implicit level of detail
  (a quad's derivatives: the interpreters run one fragment at a time; the compiled programs will
  run quads in lanes), cube and 3D textures, BC4 to BC7 and other codecs, other layouts, instances
  after the first, depth bias, the RSX's signed blend operations, MSAA; not in the abstract state,
  so drawn without: smooth points, lines and polygons, polygon stipple, point sprites.

## On an AMD GPU (`-DXSPE_GPU=amdgpu`: `ampkg.lisp`, `amframe.lisp`, `amraster.lisp`, `am3d.lisp`)

The raw AMD host: the GPU's render node through Linux's amdgpu driver (`src/isa/rdna/kmd.lisp`, the
amdgpu resolute's system calls), with no Mesa, libdrm, ROCm or Vulkan. It provides:

- Guest-memory fills and compute kernels (`amframe.lisp`, wave32 kernels on the compute ring),
  and flips shown on the platform's screen (a window, or offscreen with `--headless`, `--shot`
  and `KIT_PRESENT_DUMP`).
- The SX compute rasterizer for PS1 and PS2 (`amraster.lisp`, over `sxgrv.lisp`, `grvrdna.lisp`,
  and `gputrack.lisp`).
- The 3D wave32 compute rasterizer (`am3d.lisp`): mirrors `a8raster.lisp`'s architecture over
  `swraster.lisp`, executing colour/depth clears directly in VRAM and splicing each fragment program
  (`rsxgrv.lisp` on PS3 via `src/sys/ps3/presentam.lisp`) into a fused RDNA 2 / RDNA 4 wave32 compute
  triangle rasterizer compiled by `grvrdna.lisp` (exact 1/256 subpixel top-left edge tests,
  perspective/flat/noperspective interpolation, 2D nearest/bilinear textures, kill, alpha test, depth
  test/write, blending, write mask, and 64x64 coarse tile binning for large meshes), with seamless
  CPU fallback for any unsupported state or shader.

The render target is in VRAM. A frame is one submission: each clear records a fill dispatch over its own
region of the target, and the flip (before its display buffer is read) adds one copy dispatch of all the
regions to a readback in GTT, submits, and waits once. Then each clear's rows go to guest memory. Both
copies are counted: the GPU's (the target to the readback) and the CPU's (the readback to guest memory).
A frame whose clears do not fit (128 clears, the 64 KiB indirect buffer, the 16 MiB target) submits early,
counted. Every buffer is made when the GPU opens. A clear lands in guest memory at its frame's end, so a
guest that reads or writes the cleared pixels with its CPU before the flip sees the old pixels, or loses its
writes. Nothing fences that yet (a question for the maintainer in the commit).

The SX rasterizer's picture goes to the screen as core's zero-copy solver plans it (`src/core/gfx/bufplan.lisp`,
from the facts at the top of `amraster.lisp`): the picture shader writes the byte order the window takes (B G R X
in an X11, Win32 or Wayland window, else R G B X), and when its frame retires the out slice is copied once into the
window's picture memory, with no swap, in one call (`host-amdgpu-map-to-host`). With `--frame-hashes` the same read
makes the frame's hash. That copy (the CPU's) is the one that stays: the window's import of the slice as a dma-buf
is not written. The picture array of `amframe.lisp` is not used on this way.

It does not touch the desktop. The node is the build model's (gfx1036 by default: Raphael's and
Granite Ridge's integrated GPU, which on a desktop usually drives no screen); a GPU of another family,
such as the discrete GPU a Wayland compositor draws with, is closed as soon as its family is read.
Nothing is shown through the GPU: no mode setting, no scanout buffer, no dma-buf to the compositor;
with `--headless` the screen resolute opens no window and no connection to the display server. The
context has the priority LOW, and every wait has a timeout of one second.

## On an Adreno (`-DXSPE_GPU=adreno`: the software path, `a8raster.lisp`)

The software path takes the state, shades the vertices and assembles the triangles as on the CPU; where the draw is
one the Adreno takes, `a8raster.lisp` draws those triangles through KGSL (`src/isa/adreno/draw.lisp`) in place of
the CPU's tiles (`present-sw-gpu-draw`). It knows no machine: the surfaces are the software path's, mirrored in GPU
memory (RGBA8 copies of the 8-bit colour formats, D32 depth buffers) and brought back whenever the CPU reads or writes
them (`present-sw-gpu-sync`: its tiles, a clear, a write-back, a flip, a pixel asked); the draw's state (depth,
blending, viewport, scissor) is the software path's; the textures are its units' texels (`sw-texel`: every format it
reads) uploaded as RGBA8 with their samplers (`src/isa/adreno/tex.lisp`). What it does not take (each reason counted in
the closing summary) the CPU draws.

A machine joins with its pair (the PS3's: `src/sys/ps3/presenta8.lisp`), four hooks:

| Hook | What it gives |
|---|---|
| `present-a8-fragment-hash` | the draw's fragment program's identity (0: none, the CPU draws) |
| `present-a8-fragment-compile` | that program as a grv graph lowered by `grvadreno-compile-fs`, its inputs placed by `*ad-inloc*` at the draw's varyings |
| `present-a8-constants` | the program's constant words (`*ad-cb-src*`'s keys), made once a draw |
| `present-a8-varying` | the software varying at each of the draw's 15 varying slots |

A machine whose shading is fixed function builds the graph from its state (as `sxgrv.lisp` builds SX's forms); the
graph, its kinds and the rest are shared with the CPU's lanes (`presentswgrv.lisp`), so a pair's table of inputs (the
PS3's `ps3sw-attr-varying`) serves every path.

## Tests (`tests/present`)

| Test | What |
|---|---|
| `present_trace` | `frame.lisp` (a clear of colour and depth/stencil, a red triangle, a green quad, a flip) against the reference device and the reference Vulkan (the `defvk` model): every device call and Vulkan command with its structs (golden output) |
| `present_gpu` | the same lowered with the unix and vulkan resolutes, run offscreen on the real device: the counts and six pixels of the shown frame against `gpu.out`; the frame is left in `build/tests/present/present.ppm`. Skipped without a device |
| `present_swgpu` | `swscene.lisp`'s frame (depth, perspective, clipping, the top-left rule, blending, scissor, flat shading) on the software rasterizer: its output and frame hash against `tests/golden/present_swgpu.out`; then, with the ICD `XSPE_TEST_VK_ICD` names (lavapipe by default), the same frame on the Vulkan presenter, `ppmdiff.c` comparing them: no pixel more than 1 apart, the coverage the same |
| `present_cleartrace` | `clearmask.lisp` (a clear, then a clear of green and alpha on the left half) against the reference device and model: the first clear is `vkCmdClearAttachments`, the second a draw of 6 vertices whose attachment 0 writes only green and alpha |
| `present_cleargpu` | the same on the real device: the left half keeps the first clear's red and blue (`20338011` against `204080FF`). Skipped without a device |
| `present_gxgpu` | `gxgpu.lisp`: GX's draws through `src/present/gxvk.lisp` with `--raster-check 1`: a rectangle, the TEV's add, lerp and sixteen stages, an I8 and a CMPR texture, each compared with the reference rasterizer's EFB (`raster check copy C: EFB equal`) and read by the CPU; then the CPU's writes of a colour and of a depth under a rectangle drawn with the depth test, on the GPU alone and with the reference beside it, read back; against `present_gxgpu.out`. In a build with GX and Vulkan; skipped without a device |
| `present_gxcopy` | `gxcopy.lisp`: GX's copies drawn on the GPU and kept there (`src/present/gxvk.lisp`) against the same copies made on the CPU's side from one EFB: every texture copy format and the intensity ones, a halving copy, a copy through a three-line filter and a display copy, each kept copy's bytes once written back (read through GX's reads); a kept copy sampled as a texture against the CPU's bytes decoded; a display copy's image against the VI's colours of the CPU's bytes; a copy twice to one place; a byte the CPU writes inside a kept copy; against `present_gxcopy.out`. In a build with GX and Vulkan; skipped without a device |
| `present_picagpu` | `picagpu.lisp`: a PICA200 triangle (src/isel/picavk.lisp) over a grey RGBA8 colour buffer in guest memory, written back in 8x8 tiles; five pixels read from memory against `present_picagpu.out`. In a build with the PICA and Vulkan; skipped without a device |
| `present_sdl3` | the device layer with the window and the sdl3 resolute compile |
| `present_raster` | 3000 random PS1 GP0 commands (every polygon, line and rectangle flag, the drawing environment, fills, copies, transfers) through the PS1 GPU, each primitive also drawn by `raster.lisp` on the real device; at 7 checkpoints all of VRAM read back and compared with the reference rasterizer's, then a quarter of it read right after (`raster.out`). Skipped without a device |
| `present_sxgpu` | `sxgpu.lisp`: a shader of 64 x 64 invocations mixing 64-bit products, quotients, remainders, shifts, a zero-extension and a 64-bit constant of a word of bulk data and a word of a 32-bit raster memory, then the two 16-bit halves of words written by pairs of invocations with `sx-mem-and`/`sx-mem-or`; the memory read back against the same arithmetic in Lisp (`sxgpu.out`). Skipped without a device or without shaderInt64 |

The frame of `present_gpu`, 64 x 32: the top left half red (the
triangle), the bottom right 16 x 8 green (the quad), the rest the clear
colour `#204080`. Run with `VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation`
it reports nothing.

To run a frame in a window by hand, compile like `gpu.cmake` with
`-DCTIL_HAVE_SDL3 -I<SDL3 include> sdl3/sdl3.c -lSDL3` added and open
with mode 1 (or 0 with `DISPLAY` set).
