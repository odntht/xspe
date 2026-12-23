# src/isa/i915: Intel GPUs (gen 4 to Xe3P)

Package `ISA.I915`. Intel's integrated GPUs, described below their API: the command streamer's commands
(what a batch buffer holds), the MMIO registers, and the EU shader ISA's encodings. The goal is a GPU host
with no Mesa in between on FreeBSD and Linux: the kit writes the batch buffers and the shader words itself,
and the freebsd-drm host hands them to the kernel's driver, i915 or xe. The tables cover every generation
Mesa's genxml describes, gen 4 to Xe3P; the EU's encodings every generation Mesa's compilers write.

There is a model for each generation, and `kbl` beside `cfl` for gen 9.5; `XSPE_I915_MODEL` selects one
(default `cfl`, the UHD 630 of fbsd-srv's i5-9400). What the build loads for it follows the model's `:gen`
(`model.cmake` reads it into `XSPE_I915_GEN`): on gen 9 (90) the EU's encoder, semantics and guest, the grv
back end and the compute rasterizer. The ids are from Mesa's PCI tables ([MESAPCI]: `crocus_pci_ids.h` to gen 7.5,
`iris_pci_ids.h` from gen 8):

| Model | GPU | Device | :gen | :eu-encoding |
|---|---|---|---|---|
| `i965` | Broadwater, 965G | 29A2 | 40 | Gen4 |
| `g4x` | Eaglelake, G45/G43 | 2E22 | 45 | Gen45 |
| `ilk` | Ironlake, HD Graphics | 0042 | 50 | Gen5 |
| `snb` | Sandy Bridge GT2, HD 3000 | 0126 | 60 | Gen6 |
| `ivb` | Ivy Bridge GT2, HD 4000 | 0162 | 70 | Gen7 |
| `hsw` | Haswell GT2, HD 4600 | 0412 | 75 | Gen75 |
| `bdw` | Broadwell GT2, HD 5500 | 1616 | 80 | Gen8 |
| `kbl` | Kaby Lake GT2, HD 620 | 5921 | 90 | Pre_Xe |
| `cfl` | Coffee Lake GT2, UHD 630 | 3E98 | 90 | Pre_Xe |
| `icl` | Ice Lake GT2, Iris Plus | 8A52 | 110 | Pre_Xe |
| `tgl` | Tiger Lake GT2, Iris Xe | 9A49 | 120 | Xe |
| `mtl` | Meteor Lake U | 7D40 | 125 | Xe |
| `lnl` | Lunar Lake (Xe2) | 64A0 | 200 | Xe2 |
| `ptl` | Panther Lake (Xe3), Arc B390 | B080 | 300 | Xe2 |
| `nvl` | Nova Lake P (Xe3P) | D750 | 350 | Xe3P |

`cfl`, `kbl` and `tgl` also have Mesa's topology (slices, EUs, threads); `cfl` and `kbl` take the threads
per EU, the GRF's size, the timestamp's clock and the thread limits from gen 9's entry in `devinfo.lisp`
(Mesa's GFX9_FEATURES and GFX9_MAX_THREADS, which KBL_CONFIG and CFL_CONFIG share) and declare their own
id, GT and topology. The others give the generation, the encoding, the id and, where the xe driver runs them (`tgl` on), `:pat-wc`, the PAT index a VM_BIND of a
write-combined buffer takes.

The name: "i915" is the kernel driver of gens 4 to 12.5; Xe2 and later run on the xe driver only, and
Intel calls the generations "Gfx" (Mesa: `GFX_VER`) or "Xe". The name fits the newer parts badly; it
is kept until decision (f) is taken.

Nothing here is typed from a manual. The facts come from Mesa's Intel driver ([MESAINTEL], MIT): genxml
for the commands, registers, enums and structs, and the JSON encodings and opcode table of its EU
compiler. `tools/isagen/i915.lisp` reads them and writes `gen/`.

| File | What |
|---|---|
| `package.lisp` | `ISA.I915` |
| `model.cmake` | `XSPE_I915_MODEL` and `XSPE_I915_GEN`, the model file's `:gen`, which decides the gen 9 files below and the GPU host's back end and rasterizer |
| `devinfo.lisp` | `*i915-gen-facts*`, what a generation's devices share (gen 9's from Mesa's GFX9_FEATURES and GFX9_MAX_THREADS), and `defi915-model`: core's `defmodel` of role `:gpu` with the model's properties, then its generation's that it does not give |
| `model/<name>.lisp` | the models (core `defmodel` or `defi915-model`, role `:gpu`), one a generation and `kbl` beside `cfl`: `:gen` (genxml's generation as Mesa's verx10: 40 to 350), `:eu-encoding`, the device ID, `:pat-wc` (gen 12 on) and, for `cfl`, `kbl` and `tgl`, Mesa's device properties |
| `genxml.lisp` | `defi915-enum`, `-struct`, `-cmd`, `-reg`, their registries, the lookups on the model's generation (`i915-cmd-spec`, `i915-field-spec`, `i915-pack-dword`, `i915-cmd-opcode`, `i915-cmd-of` ...); the run-time macros `i915-emit` (every dword of a command or struct, run-time values of any width), `i915-cmd-header`, `i915-cmd-length`, `i915-dword`, `i915-reg`, `i915-field`, `i915-enum-value` |
| `gen/structs.lisp` | the enums and structs (generated): 29 enum forms, 163 struct forms |
| `gen/cmds.lisp` | the commands (generated): 774 forms |
| `gen/mmio.lisp` | the MMIO registers (generated): 159 forms |
| `defeu.lisp` | `defi915-encoding`, `defi915-op`, the lookups (`i915-encoding-spec`, `i915-eu-field-spec`, `i915-op-hw`, `i915-op-of-hw`), `i915-eu-put` / `i915-eu-get` (fields to and from the 128-bit word as two 64-bit halves); the run-time macros `i915-eu-word`, `i915-eu-opcode` |
| `gen/eu.lisp` | the EU (generated): 12 encodings (elk's Gen4, Gen45, Gen5, Gen6, Gen7, Gen75, Gen8; Pre_Xe, Xe, Xe2, Xe3P, Xe3P_64bit) with their fields, sub-fields and compact fields, 92 opcodes with each encoding's number, format, sources and properties |
| `euenc.lisp` | whole EU instructions of the Pre_Xe encoding as gen 9 reads it, written at run time: operands (file, register, subregister, type, region), the ALU forms of one and two sources, send, the branches (if, else, endif, while, break, continue); the sub-fields' places by path, as Mesa's encoder names them (`gen_encoding_pre_xe.cpp`). Loaded for a gen 9 model (`cfl`, `kbl`) |
| `eusem.lisp` | EU instruction semantics across all 92 opcodes of `gen/eu.lisp`: gen 9's scalar host forms (add, mul, logic, shifts, sel, math, cmp, floats, conversions) exposed as tiles in `src/isel/i915.lisp` (`isel_spvi915`: SPIR-V's 34 integer operations through grv, proved by SAT), plus bit-manipulation (`bfrev`, `fbl`, `fbh`, `rol`, `ror`, `bfi1`, `bfi2`, `bfe`), float/dot/plane (`frc`, `rndu`, `lrp`, `madm`, `cmpn`, `csel`, `dp2`–`dph`, `line`, `pln`), accumulator/Xe/Xe2/Xe3P (`avg`, `addc`, `subb`, `mac`, `mach`, `macl`, `mullh`, `add3`, `bfn`, `dp4a`, `srnd`, `dpas`), control-flow, send/sync, and legacy ELK forms |
| `euexec.lisp` | gen 9's EU as a guest: the Pre_Xe decoder (gen/eu.lisp's fields by euenc's paths), a thread of SIMD8 and SIMD16 lanes on eusem's forms, flags, predication, per-channel control flow, untyped surface messages to the general state (stateless) or a raw buffer of the binding table (past its end a read gives 0, a write is dropped), typed surface messages (SIMD8 halves) to its linear 2D R32_UINT surfaces, EOT; the reference kernel's GPGPU_WALKER run on it. Loaded for a gen 9 model |
| `gpgpu.lisp` | a compute dispatch on gen 9 (`cfl`, `kbl`): the kernel, the interface descriptor and the CURBE in a state buffer, a batch of PIPELINE_SELECT GPGPU, STATE_BASE_ADDRESS (the general state at the data buffer: stateless A32 offsets are the data buffer's), MEDIA_VFE_STATE, the media loads, GPGPU_WALKER of one SIMD8 or SIMD16 thread a group, the flushes; the surfaces of a dispatch (`i915-cs-surface`, `i915-cs-buffer`): a RENDER_SURFACE_STATE each (linear 2D R32_UINT, or a raw buffer) and the binding table the interface descriptor points at |
| `kmd.lisp` | the kernel's drivers, i915 and xe: 41 argument structs (drm.h's version and gem_close are core's), 32 request numbers (Linux and FreeBSD), the constants; over core's `defkmd-struct` and `kmd-ioc` (src/core/kmd.lisp) |
| `bcheck.lisp` | the batch check: every batch I915-DRM-EXEC is given is first walked in Lisp (allowed commands only, lengths, address fields inside our buffers, no global-GTT write, MI_LOAD_REGISTER_IMM to allowed registers only, STATE_BASE_ADDRESS and the media loads inside our buffers, each interface descriptor's binding table and surface states inside the surface state, each surface linear 2D or a raw buffer and its bytes inside one buffer, GPGPU_WALKER bounded, an MI_BATCH_BUFFER_END); a refused batch is not submitted |
| `drm.lisp` | the freebsd-drm host: the driver's steps on i915 or xe, picked by its name (open the render node, check the device, a context or a VM and a queue, buffers mapped write-combined at addresses of their own (cached, one that the processor reads too and whose GPU shares the last-level cache), a batch, a wait of one second at most) over core's `host-dev-*` primitives (the unix resolute's open, ioctl, mmap and clock); Linux's request numbers, re-encoded by the resolute on the BSDs; a reference kernel for `ctil --eval` of either driver that runs MI_STORE_DATA_IMM and, on gen 9, GPGPU_WALKER on the EU guest |

Each generated form carries `:gens`, the generations on which it reads the same. The forms per generation:

| Gen | command | register | enum | struct |
|---|---|---|---|---|
| 40 (BW) | 29 | 0 | 8 | 15 |
| 45 (G4X) | 30 | 0 | 8 | 15 |
| 50 (ILK) | 33 | 0 | 8 | 16 |
| 60 (SNB) | 95 | 13 | 8 | 19 |
| 70 (IVB) | 136 | 45 | 8 | 22 |
| 75 (HSW) | 163 | 52 | 9 | 25 |
| 80 (BDW) | 177 | 50 | 11 | 28 |
| 90 (SKL, CFL) | 228 | 55 | 12 | 46 |
| 110 (ICL) | 230 | 48 | 12 | 53 |
| 120 (TGL) | 260 | 72 | 12 | 57 |
| 125 (DG2, MTL) | 278 | 82 | 16 | 65 |
| 200 (Xe2) | 283 | 83 | 19 | 65 |
| 300 (Xe3) | 283 | 83 | 21 | 65 |
| 350 (Xe3P) | 291 | 83 | 23 | 69 |
| all, distinct forms | 774 | 159 | 29 | 163 |

Gen 12.5 and later count the structs of their ray-tracing file (`gen125_rt.xml` ...: 6 at 12.5 to Xe3,
10 at Xe3P).

The EU, opcodes and fields (sub-fields, compact fields) per encoding:

| Encoding | Generations | Opcodes | Fields | Sub-fields | Compact |
|---|---|---|---|---|---|
| Gen4 | 4 | 48 | 149 | 0 | 14 |
| Gen45 | 4.5 | 51 | 148 | 0 | 15 |
| Gen5 | 5 | 50 | 150 | 0 | 15 |
| Gen6 | 6 | 51 | 147 | 0 | 15 |
| Gen7 | 7 | 62 | 151 | 0 | 14 |
| Gen75 | 7.5 | 64 | 151 | 0 | 14 |
| Gen8 | 8 | 65 | 158 | 0 | 29 |
| Pre_Xe | 9 to 11 | 68 | 83 | 61 | 28 |
| Xe | 12, 12.5 | 64 | 86 | 1 | 22 |
| Xe2 | Xe2, Xe3 | 66 | 86 | 1 | 22 |
| Xe3P | Xe3P | 64 | 88 | 1 | 22 |
| Xe3P_64bit | Xe3P (a second form) | 66 | 92 | 1 | 22 |

Gen4 to Gen8 are elk's (`src/intel/compiler/elk`, the compiler Mesa keeps for them): its field names, not
the JSON's. Gen75's fields are Gen7's (elk reads ver >= 7 for both); it is an encoding of its own because
its opcodes differ (`dim`, `calla`).

## Generating the tables

`tools/isagen/i915.lisp` (Lisp, run by ctil only with `-DXSPE_REGEN=ON`) reads Mesa's release tarball, which
`cpmfile.json` pins (`mesa`, 26.3.1, SHA-512), through its own XML reader:

* `src/intel/genxml/gen40.xml` to `xe3p.xml`, every generation `meson.build` lists, each with what it
  imports, merged as `intel_genxml.py` merges them: a local item replaces an imported one of the same
  tag and name, an `exclude` drops one; from gen 12.5 on with its ray-tracing file (`gen125_rt.xml` ...,
  structs only, no name in both). Every enum, struct, instruction and register, as `defi915-*` forms;
  one form for the generations where it is the same text. A file's `gen` attribute is checked against
  the verx10 that its generator gives it.
* `src/intel/compiler/gen/pre_xe.json` and `xe.json`: each encoding's fields, flattened as
  `gen_inst_info.py` flattens an import (the encoding's own fields first, an imported field it sets to
  null dropped).
* `src/intel/compiler/gen/gen_opcodes.py`: each opcode's numbers per encoding (a missing key takes the
  one before, as `normalize_hw_opcode` does), its format, sources and properties.
* `src/intel/compiler/elk/elk_inst.h`: gens 4 to 8, the macro calls at the start of a line (F, FC, FJ,
  F8, FF, ELK_IA1_ADDR_IMM, ELK_IA16_ADDR_IMM) with their arguments evaluated for each generation (a
  number, MD(n), `devinfo->ver`, `devinfo->verx10`, the comparisons, `&&`, `||`): a range of -1 or a
  false condition is a field the generation does not have. The compact fields are those after the
  `#define` that writes `elk_compact_inst`. `elk_eu.c`'s `opcode_descs` give the opcodes, their
  generations read through `intel_gfx_ver_enum.h`'s bits; an opcode is gen_opcodes.py's when its IR
  name is that one's enum name (elk's `cont` is `continue`), else one of format `ELK`.

It reads data only. Every tag and attribute of genxml is known to it: a new one stops it with the file,
the line and the name. It checks that a field's type is a builtin, a fixed-point type or an enum or
struct of the same generation. A field or group past its element's length is kept, marked `:outside`,
and listed at the end of `gen/cmds.lisp` (Mesa's pack writes the length only; these are mostly video
commands and the variable-length MI commands).

Regenerate: `cmake -S . -B build -DXSPE_REGEN=ON && cmake --build build --target i915-regen`; the test
`i915_regen` (REGEN mode) requires identical files.

## Tests (tests/isa/i915)

| Test | What |
|---|---|
| `i915_tables_<model>` (15) | the forms per kind; every command's header read back to the command on its engines (`i915-cmd-of`); the headers, opcodes, lengths and engines of the common commands; every register by offset; the macros, where the generation has the command |
| `i915_eu_<model>` (15) | the model's encoding: its fields, its opcodes (each number names one opcode), every field written and read back (a field whose ranges share a bit named, not written) |
| `i915_kmd` | every request number on Linux and FreeBSD, every struct's layout |
| `i915_devioc` | every request of `kmd.lisp`, one of no argument and the BSDs' size bound as the unix resolute hands them to this OS (`unix/devioc.h`), against the OS's own `_IO`/`_IOR`/`_IOW`/`_IOWR`; the BSDs' re-encoding against KMD-IOC's `:freebsd`; 8192 bytes refused there |
| `i915_chip` | the model `kbl` as the host reads it (its own properties and gen 9's from `devinfo.lisp`) and the chip check against the reference kernel: its own device 5921 taken, `cfl`'s 3E98 refused with both ids named; the chip's own subslices and EUs (23 of the model's 24) in place of the model's, and a driver that gives no count named |
| `i915_drm`, `i915_drm_xe` | the smoke program's steps against the reference kernel, on i915 (`cfl`) and on xe (`lnl`) |
| `i915_euenc` | the encoder against fourteen instructions of Mesa's own EU tests (`src/intel/compiler/gen/tests`, the lines of `skl`): ALU forms with registers, regions, immediates (`:v` too), negation, the condition modifier, WE_all, a predicate, sends to the data port and the thread spawner with EOT, if, else, endif, while and break |
| `i915_euexec` | the EU guest (`euexec.lisp`): the fill kernel thread by thread, and the SIMD16 kernel of control flow (`tests/isa/i915/csflow.lisp`: if and else, a loop with break, integer division in SIMD8 halves, lane 15 not dispatched), each lane against Lisp; a refused instruction (Align16) |
| `i915_cs` | the fill kernel (`tests/isa/i915/csfill.lisp`) and its dispatch against the reference kernel: the kernel's words, the batch checked, its commands, and the data buffer after the reference ran GPGPU_WALKER's threads on the EU guest |
| `i915_csdev` (target, not a ctest) | on the device: the fill kernel (15 words, 512 x 512, 1280 x 720, each read back whole), then the control-flow kernel, its lanes against the EU guest's |
| `i915_grv` | grv lowered by `src/isel/grvi915.lisp` (`tests/isa/i915/grvk.lisp`), run on the EU guest, each word against Lisp: kernel 1 (SX: division, remainder, min and max, loads, a parameter loaded at run time), kernel 2 (grv's θ, uniform and not, and a divergent γ with a store in it), kernel 3 (images: typed messages through the binding table, a texel past the edge read as 0), kernel 4 (a load, a store to its word, a load again: one binding's order), kernel 5 (atomic adds, to a lane's word and to one word of every lane, then a barrier: a memory fence), then bindings that are raw buffers of the binding table, one after the other in one buffer: a load past its own gives 0, a store or an atomic past it is dropped |
| `i915_grvdev` (target, not a ctest) | the same on the device: kernels 1 and 2 over 37, 4096 and 1000000 lanes, kernel 3 of 23 x 9 and 1280 x 720 texels, kernels 4 and 5 over 37 and 1000000 lanes |
| `i915_grvdet` | the block linear detile shader (`src/core/gfx/detilebody.lisp` from MX-BL-OFFSET) as grv, on the EU guest: `tests/present/mxdetile.lisp`'s two cases, whose digests must be the Vulkan device's (`present_mxdetile.out`) |
| `i915_grvtd` | the texture decoders (`src/present/texdecg.lisp`: `lib/texfmt/bc.lisp` and `lib/texfmt/astc.lisp` through `sxgcd.lisp`) as grv, on the EU guest: `tests/present/texdecgpu.lisp`'s cases, each texel against core's decoder (the Vulkan device's lines are `present_texdecgpu.out`'s); the float outputs not built yet |
| `i915_grvdetdev` (target, not a ctest) | the same on the device |
| `isel_grvi915` | the i915 plans grv's kinds and fusions take, proved by SAT at build time (`src/isel/grvrules.lisp`) |
| `i915_bufs` | the buffers a batch is given and which of them it writes, as the kernel gets them; an address in another buffer refused; a buffer over 16 MiB, one past the addresses, the 33rd; the kernel's answer on the shared cache |
| `i915_share` | what units share with no copy: the CPU's own pages, a buffer of another context by its dma-buf, a batch after another's sync file, the CPU's wait; what is refused (a buffer not made to be shared, half a page, a descriptor or fence of nothing, the sync file of a batch that leaves its writes in the data cache, a batch in a buffer with no map) |
| `i915_sharedev` (target, not a ctest) | the same program on the device: a long batch on the render engine, then the blitter's, with and without the first's sync file |
| `i915_bcheck` | the batch check: good batches pass, one bad batch for each rule is refused, and I915-DRM-EXEC does not submit it |
| `i915_refuse_cmd`, `_field`, `_fit`, `_enum`, `_op` | the refusals: a command not on the generation, an unknown field, a value too wide, an unknown enum value, an opcode not in the encoding |
| `i915_regen` (REGEN) | `gen/` regenerated is identical |
| `i915_kmd_layout` (REGEN) | `kmd.lisp` against Mesa's `i915_drm.h`, `xe_drm.h` and `drm.h`: sizes, offsets, request numbers (the OS the test runs on), constants |
| `i915_pack_<model>` (15, REGEN) | the tables against Mesa's own pack and unpack functions (`gen_pack_header.py` on the same genxml files): lengths, biases, offsets, each command's header, each field packed alone (where it starts) and unpacked from all ones (where it ends); on `ivb` and `hsw` the pack alone (Mesa's `--unpack` fails there) |

## The freebsd-drm host

`drm.lisp` talks to the kernel's i915 driver (Linux's drm/i915, FreeBSD's drm-kmod `i915kms`) with no Mesa and no Vulkan
between, through core's device primitives (`src/core/kmd.lisp`: `host-dev-open`, `-ioctl`, `-map` ...,
which the unix resolute gives on every POSIX host). It is not a resolute of its own: the steps are Lisp,
the request numbers Linux's, which the unix resolute re-encodes on FreeBSD (and the other BSDs and macOS) as
`sys/ioccom.h` makes them (`tools/ctil/resolute/unix/devioc.h`: the direction bits swapped, no argument as
IOC_VOID, an argument over 8191 bytes refused). The test `i915_devioc` checks every request against the
OS's own macros.

The driver is picked by its name (DRM_IOCTL_VERSION): the first render node whose driver is `i915` or
`xe`. On xe the same steps take its own ioctls: the device id from DEVICE_QUERY's CONFIG, a VM, the
system memory's placement (MEM_REGIONS), a queue on the render engine, each buffer bound in the VM at its
address with the model's `:pat-wc`, DRM_XE_EXEC, and a syncobj (drm.h) signalled by each bind and batch
and waited for with an absolute timeout one second ahead (`host-dev-now-ns`, CLOCK_MONOTONIC). xe is not
run on a device here: FreeBSD's drm-kmod has no xe driver, and fbsd-srv's UHD 630 is i915's. The test
`i915_drm_xe` runs the steps against the reference kernel.

The smoke run (`tests/isa/i915/smoke.lisp`) writes a batch of MI_STORE_DATA_IMM (C0FFEE15 to a second
buffer) and MI_BATCH_BUFFER_END, runs it on the render engine and reads the value back. The test
`i915_drm` runs it against the reference kernel. On the device:

```sh
cmake --build build --target i915_smoke && build/tests/i915_smoke    # "i915: PASS"
```

The GPU also runs the desktop, so a batch of ours must not hang it or write outside our buffers. The
context is made not recoverable and bannable (I915_CONTEXT_PARAM_RECOVERABLE 0, _BANNABLE 1): a hang
resets this context only, and the driver then refuses it. Every batch is checked first (`bcheck.lisp`),
and every wait has a timeout of one second.

The render node (`/dev/dri/renderD128`) is `root:video 0660`: the user that runs it must be in the
group `video`.

The programs for the device (the targets `i915_smoke`, `_filldev`, `_csdev` and `_grv*dev`) are built for
the build's model, whose device id they check: `-DXSPE_I915_MODEL=kbl` for an HD 620 (8086:5921). Those of
gen 9's EU take `cfl` when the build's model is of another generation, said at configure.

The reference kernel refuses a command that the genxml tables do not name, an MI_STORE_DATA_IMM whose
length does not agree with its "Store Qword" bit, and a qword store that is not 8-aligned. Every batch
that the device is given is first run there.

## Compute on gen 9

The first EU kernel (`tests/isa/i915/csfill.lisp`) is written with `euenc.lisp` and dispatched by
`gpgpu.lisp`: thread group g (one SIMD8 thread) writes a value to words 8g to 8g + 7 of a region of the
data buffer, those below the count (a predicated untyped surface write, stateless), then ends. On
fbsd-srv's UHD 630 (2026-12-09) it fills 15, 262144 and 921600 words, each read back whole with the
words around it untouched; dmesg shows no GPU hang or reset:

```sh
cmake --build build --target i915_csdev && build/tests/i915_csdev    # "i915: compute PASS"
```

## The EU as a guest (euexec.lisp)

Gen 9's EU is a guest as the other GPU ISAs are: `euexec.lisp` decodes the Pre_Xe encoding with the
field paths of `gen/eu.lisp` that `euenc.lisp` writes with, and runs one hardware thread (128 GRFs, f0
and f1, 32 channels) in the static subset. The ALU forms are `eusem.lisp`'s bodies, the ones the isel
pairs are proved with (EU-SEM-LANE is generated from them); around them the operands as Mesa's encoder
lays them out (regions, immediates, abs and negate, the destination's type), the condition modifier's
flag, predication, NoMask and quarter control. Control flow is a per-channel instruction pointer with
Mesa's JIP and UIP (`gen_control_flow.cpp`): if, else, endif, while, break, continue. Sends: EOT to the
thread spawner, data port 1's untyped surface read and write (SIMD8, SIMD16) and untyped atomics, to the
stateless binding table indices (the general state) or a raw buffer of the binding table, typed surface read
and write, and data port 0's memory fence, against maps of the reference kernel's buffers. What it does not
take (compact instructions, Align16, indirect addressing, floats other than a copy, other messages, a form
wider than eusem's `:max-exec`) stops the thread with a reason.

The reference kernel (`drm.lisp`) keeps the state of a batch and runs GPGPU_WALKER's threads on the guest
(`drm-ref-walk`): the kernel from the instruction base, r0 the group's ids, r1 the CURBE, the right
execution mask. So the eval tests check what a kernel writes without the device.

The device is the guest's oracle. `i915_csdev` runs `csflow.lisp`'s kernel on the UHD 630 and compares
each lane with the guest's model: if, else, while and break in SIMD16 with a channel not dispatched agree
(2026-12-09, dmesg clean). The first run found that integer division is SIMD8 only (the hardware gave
lanes 8 to 15 other lanes' quotients; Mesa's `brw_lower_simd_width.cpp` says so), now eusem's `:max-exec`
for the math forms, which the guest refuses wider and a code generator must split. The guest also caught
a send whose destination had a horizontal stride: on a send, that bit is SEND_EX_DESC_IS_REG.

## The way to a GPU host of its own

The goal is a host that replaces Vulkan (ANV) for xspe's work on fbsd-srv. A build has one GPU host,
as with every other back end: `XSPE_GPU=i915` or `XSPE_GPU=vk`, never both in a kit and no switch at run
time; "the default" is which one fbsd-srv's build configures. Done: the safe submission (`bcheck.lisp`, a
bannable context), the gen 9 encoder (`euenc.lisp`), a compute dispatch (`gpgpu.lisp`) that runs kernels
of ours on the device, the EU guest (`euexec.lisp`), and EU forms proved against SPIR-V's integer
operations through grv (`eusem.lisp`, `src/isel/i915.lisp`, `src/isel/grvop.lisp`; `isel_spvi915`).

No shader reaches the EU through SPIR-V: SPIR-V is the Vulkan host's only. `isel_spvi915` stays as a
cross-check of the forms (each plan proved by SAT), not a shader path. The shader path is to be an
RVSDG of the target's own nodes, in shared code (`src/isel`, for every GPU back end and, later, the
CPU's P3 of docs/meta.md): the presenter's kernels (SX) and the guests' shaders build it; e-graph and
peephole rules proved at build time, as tables, rewrite it; the i915 back end allocates GRFs, predicates
or branches, and writes sends. What the build decides (the kinds' tables and switches, the rules, the
costs) and what the run time does (linear passes that look them up) is docs/meta.md's "Build time pays,
run time does not".

### grv and its i915 back end

* `src/isel/grv.lisp`: declared node kinds, an arena of SoA nodes, hash-consing (visible across enclosing
  regions), folding, dead nodes and uniformity; γ and θ regions ([RVSDG20]), with a state edge for each
  binding (a barrier or an atomic takes them all). A γ whose predicate is not uniform makes its outputs
  non-uniform. `grv_bench` measures 29 ns a node.
* `src/isel/grvrules.lisp` (build time): each kind's plan on the host's tiles and the fusions of two
  kinds into one EU form (a compare into sel, a negated compare, `ult(a, a - b)` as `cmp.g`, compares
  with 0 as `cmp.nz`/`cmp.z`), each proved by SAT (`src/isel/opmatch.lisp`).
  They are printed as `define-grv-host-plans`, which expands to the back end's switches; generating them
  takes about 17 s.
* `src/present/sxgrv.lisp`: SX's sink where the GPU host is not Vulkan; the build picks it
  (`XSPE_GPU=i915`).
* `src/isel/grvi915.lisp`: the back end, in two linear walks.
  * Uniform values go in scalar regions `<0;1,0>`; vectors take two GRFs.
  * Linear-scan GRF allocation over a slot bitmap.
  * SIMD16, split into SIMD8 halves (quarter control) where `:max-exec` says.
  * A γ becomes a predicated `sel` when it is small and pure, or if/else/endif otherwise.
  * A θ becomes a loop ending in `while`.
  * Loads and stores are untyped SIMD16 sends to the binding's binding table index (`*be-binding*`): a raw
    buffer, or 253, the general state. Images are typed SIMD8 sends, one per half, through the binding table.

Kernel sizes: grvk's kernels are 35, 45 and 41 instructions; the detile shader is 339.

Not yet:

* barrier and atomic-add are grv kinds the back end refuses; texdec needs floats, i64 and loops from
  sxgrv (detile is done: byte for byte the Vulkan device's);
* the float forms (eusem.lisp has integers only), the three-source forms of the encoder;
* the 3D pipeline of gen 9 (VS and PS, vertex fetch, SF, clip, viewport, WM, render targets with
  tiling, depth, blend, samplers and surface states), and the present_ and ps4_ tests on it;
* COMPUTE_WALKER and the Xe encodings (gen 12 on), behind the model.

## The PS3's RSX on the i915 (XSPE_GPU=i915)

With `-DXSPE_GPU=i915` a machine's presenter is `src/present/i9frame.lisp`. It opens the render node
(and only the render node: no mode setting, no register of the device written) and has two buffers of
16 MiB, the batch and the fill target. `present-i9-fill-guest` fills a rectangle of guest memory with one
value: MI_STORE_DATA_IMM commands of a qword each (two pixels), at most 262144 pixels a batch, each batch
waited for (1 s at most), each row then copied to guest memory. A failed batch or wait turns the GPU off
for the rest of the run; no batch is submitted again.

A machine's clears and draws are the software rasterizer's (`src/sys/ps3/raster.lisp`,
`src/present/swraster.lisp`), whose surfaces are in the CPU's memory until they are written back: a clear is
one store there and sends no batch. On gen 9 the fragment programs run on the EU
(`src/present/i9fragment.lisp`).

| Test | What |
|---|---|
| `i915_fill` | the presenter's fill against the reference kernel: a 5 x 3 fill (an odd count, so a dword store ends the batch) and a 7 x 5 fill in three batches; guest memory read back |
| `i915_clear` | a machine's clear: no batch, the surface holds the colour, guest memory gets it at the write-back |
| `i915_filldev` (target, not a ctest) | the same fill on the device in steps (5 x 3, 512 x 512, 1280 x 720), each step only when the one before held its value |

```sh
cmake -S . -B build-ps3i9 -G Ninja -DXSPE_MACHINE=ps3 -DXSPE_GPU=i915 -DXSPE_MACHINE_INTERP=ON
timeout 900 build-ps3i9/kit.ps3.cell.hle --shot --frames 120 --deterministic game.iso
```

## Not yet described

* The EU's semantics, a decoder, the compaction tables, and an encoder of whole instructions for the
  encodings other than gen 9's Pre_Xe (euenc.lisp); its three-source, branch and split-send forms.
* What Mesa does not describe as data: the MI commands of gens 4 to 5 (no MI_NOOP or
  MI_BATCH_BUFFER_END in `gen40.xml` to `gen50.xml`: crocus writes them as constants) and their MMIO
  registers (none before gen 6); elk's message descriptor (`elk_inst_send_desc`) and immediates, written
  as C functions, not field macros; the topology of the models other than `cfl` and `tgl`.
* What Mesa describes oddly, kept as it is: Xe3P's and Xe3P_64bit's UNCOMP_2SRC_DATATYPE has bit 39
  twice (`xe.json`; listed at the end of `gen/eu.lisp`); elk's 3-source fields exist on gens 4 and 5
  too (elk_inst.h asserts nothing there); `gen_pack_header.py --unpack` fails on `gen70.xml` and
  `gen75.xml` (a field of no name) and writes a call to a missing `_mbo_unpack` for `gen110.xml`'s
  3DSTATE_3D_MODE.Mask; its pack writes one address a dword (xe2.xml's RENDER_SURFACE_STATE: Append
  Counter Address is under Auxiliary Surface Base Address).
* A 3D pipeline (the RSX's draws): on Gen9 a clear or a draw needs EU shaders. Gen9 has no blitter
  fill command in genxml (XY_COLOR_BLT and the like are in the Gen12 files only).
