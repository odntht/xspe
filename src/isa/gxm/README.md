<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/isa/gxm: the PS Vita's GPU as SceGxm drives it

Package `ISA.GXM`, a guest of the Vita (`XSPE_GUESTS a32 gxm`). The Vita's
GPU (an SGX543MP4+) is driven by command streams that the firmware's driver
writes and that nothing public describes. This area describes the GPU's state
in the units of the SceGxm interface instead: what a scene and a draw hold.
The driver (the HLE's SceGxm, `src/sys/vita/hle/gxm.lisp`) writes it; the
machine (`src/sys/vita/gpu.lisp`) derives each draw and gives it to the
presenter (`src/present/gxm.lisp`). Nothing here depends on the HLE.

| File | What |
|---|---|
| `package.lisp` | `ISA.GXM` |
| `gxp.lisp` | a GXP program in guest memory: its header and parameters; an attribute's vertex input location (its rank among the attributes), a uniform buffer's size (the end of its last uniform) |
| `format.lisp` | texture, colour surface, depth/stencil surface and vertex attribute formats as the core's texel formats (codes #x15000 up), texture swizzles as view mappings, refused formats named |
| `layout.lisp` | swizzled (`morton-yx`) and tiled (`tile32`) element indices, each one integer form: a Lisp function and the presenter's compute shader; mip levels' offsets, strides and spans; cube faces |
| `texture.lisp` | SceGxmTexture's four control words |
| `state.lisp` | the machine `sgx` (`*sgx*`): the scene's surfaces, the programs, vertex streams, textures, uniform buffers, the fixed-function state, the draw; `gxm-event`, the hook a consumer defines again |
| `cmd.lisp` | SceGxm's calls as instructions (DEFGXM): each call's parameters, their domains from gxm.h, its body on the state; the HLE's setters run these bodies |
| `plan.lisp` | the planner's SceGxm names, loaded where the SGX is the GPU host: the calls that give wanted gfx places, found by running each command and deriving (probes, enumeration, affine solve); refused places named. The planner is every described API's: `src/core/callplan.lisp` (`defcallapi`, `defapicmd`, `call-state-plan`, `define-api-calls`) |
| `host.lisp` | where the SGX is the GPU host: a host function for each command (`host-gxm-<name>`, made from DEFGXM's table), `host-gxm-finish`; the reference bodies run the command on `*sgx-ref*` |
| `ref.lisp` | the reference SGX: a draw's vertices through the vertex GXP on the USSE interpreter, triangles at pixel centres, the fragment GXP per pixel, the colour in the surface's format; on the device memory (src/isa/usse/dev.lisp) |
| `blend.lisp` | the SGX's blend of a channel (SceGxmBlendInfo's functions and factors, F32 steps *(unverified)*) as one form: the reference draws it, the presenter's search matches it |
| `derive.lisp` | a draw's abstract graphics state (docs/gfx.md): targets, programs, topology, viewport, region clip, depth, stencil faces, cull, polygon modes, blend, samples; a texture unit and its sampler |

## The GPU host (`-DXSPE_GPU=sgx`)

`XSPE_GPU_ISAS` is `usse gxm`; the presenter is src/present/sg*.lisp (the
same interface as the Vulkan one); the machines described for it say so in
`XSPE_MACHINE_GPUS` (the PS1 now). The parts:

* `plan.lisp`, `define-gxm-calls`: the calls that give a presenter's wanted
  gfx places, planned when the presenter is built; each argument affine in
  the run-time values (checked at the domains' ends), else the build stops.
* `host.lisp`: each command a host function. A Vita's resolute would call
  sceGxm (not written: no Vita toolchain here; its mapping from these
  arguments to sceGxm's objects is the gap). Without it, the reference.
* `ref.lisp`: the reference SGX on the device memory, a block of its own
  (the maintainer's answer B; src/isa/usse/dev.lisp, the USSE's bus in this
  build). Refused by name, counted, said once: other topologies than a
  triangle list, attributes and fragment inputs other than F32, texture
  reads, depth and stencil, surfaces not linear or not of unorm fields.
  Blending is blend.lisp's form on the stored pixel.
* src/present/sgraster.lisp: the PS1's primitives. The surface format is
  found by TEXFMT-SELECT, the programs are covered by the USSE's tiles, the
  state by the planner. Semi-transparency: for each declared combine
  equation and forced mask bit, a SceGxm blend configuration (functions,
  factors, the vertex alpha, the source's offset) is searched when the
  presenter is built (CONFIG-MATCH, the PICA's mechanism; proved by
  exhaustion on the 2^14 inputs). Found: B+F, B-F, B+F/4, and B/2+F/2 with
  the mask bit not forced. Refused by name (+SP-BLEND+): B/2+F/2 with the
  mask bit forced (its colour needs the vertex alpha 0.5, and no alpha
  configuration stores 1 from 0.5). Textures: the 15-bit texels are
  U1U5U5U5 with the bytes swapped (TEXFMT-SELECT); the texture read, window
  and modulation are not described yet (+SP-TEXTURED+). A CLUT has no SGX
  form: a palette's entries are U8U8U8U8 (+SP-CLUT+). The mask test is the
  CPU side (the caller uploads the reference's pixels), named.
  *(unverified)*: the SGX's sub-pixel precision (1/16), its fill rule
  (top-left), which winding SceGxm's clockwise is.

## Sources

* vita-headers `include/psp2/gxm.h` [VITAHEADERS]: the enumerations.
* ScarletNX `src/vita/gpu` [SCARLETNX]: the layouts, levels, cube faces,
  control words and GXP layout, after Vita3K [VITA3K].

## Not done

* The GPU's own command streams (an lle driver's): not described anywhere public.
* MSAA targets are drawn at one sample; YUV420 and YUV422 textures are not
  converted; PVRTC, ETC1, BC4 and BC5, X8U24, SE5M9M9M9, U2F10F10F10 are refused.
* Visibility queries: every primitive counts as visible.
* *(unverified)*: the bit layouts of U8U3U3U2, S5S5U6, X8S8S8U8, F32M; the
  LOD bias's scale; the place this driver keeps a texture's gamma mode.

## Tests (`tests/isa/gxm`)

| Test | What |
|---|---|
| `gxm_layout` | swizzled and tiled indices (each a permutation), level offsets, cube faces, format codes and swizzles, each checked by hand |
| `gxm_plan` | ten wants planned into calls, the calls run again on a fresh state, each want checked |
