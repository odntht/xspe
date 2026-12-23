# Cost models

## Index

* [RDNA opcodes](#rdna-opcodes)
* [The generic models](#the-generic-models)
  * [Branch odds and branch cost (`src/core/branch.lisp`)](#branch-odds-and-branch-cost-srccorebranchlisp)
* [The build CPU](#the-build-cpu)
* [Where the numbers come from](#where-the-numbers-come-from)
* [Measuring your host (one command)](#measuring-your-host-one-command)
* [The interface](#the-interface)
* [Coverage (x86v4, generic GPU; printed by the tests `x86_cost` and `spirv_cost`)](#coverage-x86v4-generic-gpu-printed-by-the-tests-x86_cost-and-spirv_cost)
* [Known gaps (ucas data as it is)](#known-gaps-ucas-data-as-it-is)

The matcher ([isel.md](isel.md)) picks the cheapest host translation of each
guest operation. A **cost model** gives the price of every host instruction
class on one machine. The build loads one model per host ISA:

| CMake cache variable | Default | Models | Files |
|---|---|---|---|
| `XSPE_COST_CPU` | `auto` | `znver1`..`znver5`, `skl`, `skx`, `glc`, `rpl`, `x86v2`..`x86v4`, `core2`, `nocona`; `generic` | `src/isa/x86/cost/<model>.lisp`; `src/core/cost/generic.lisp` |
| `XSPE_COST_GPU` | `auto` | `gp108`, `gp107`, `sm75`, `ga104`, `ad102`, `raven`, `renoir`, `vangogh`, `navi22`, `raphael`, `navi44`, `g715`, `m5`; `generic`; `vkdesk`, `vkmobile`, `applegpu` | `src/isa/spirv/cost/<vendor>/<family>/<chip>.lisp`; `src/isa/spirv/cost/generic.lisp`; `src/isa/spirv/cost/generic/<name>.lisp` |

A build model ([build-models.md](build-models.md)) sets both defaults: `auto` for a native CPU or GPU, the level's
model for a CPU baseline (`x86v2`..`x86v4`, `generic` for `x86-64-v1` and AArch64), the API family's generic
model for a GPU baseline (below), `generic` for a dynamic GPU.

```sh
cmake -S . -B build -G Ninja -DXSPE_COST_CPU=znver2 -DXSPE_COST_GPU=ad102
```

Only the selected model's file goes into `XSPE_LISP`, plus core's generic
CPU model, which core always loads (a host with no model of its own prices
with it; a CPU model loaded after it is still the build's). Lisp sees the
choice as `*cost-cpu*` and `*cost-gpu*` (symbols, set by the model's
`defcostmodel`). The generic models are `generic-cpu` and `generic-gpu` in
Lisp, `generic` in CMake: a CPU and a GPU model share one registry by name.
The choice is a build-time constant: nothing tests the model at run time
([design.md](design.md), "Zero cost").

| Model | Machine | Data |
|---|---|---|
| `znver4` | AMD Zen 4 | ucas: AMD's Zen 4 Software Optimization Guide and uops.info |
| `znver5` | AMD Zen 5 (Ryzen 9 9950X3D) | `tools/x86meas` (now `tools/isameas`): the latency and the reciprocal throughput of 88 of Zen 4's 185 rows measured on the core, from the description's own encodings; the uops, the ports and the rest Zen 4's |
| `znver1`..`znver3` | Zen+ (Ryzen 5 3550H), Zen 2 (Ryzen 5 3600, Steam Deck), Zen 3 (Ryzen 7 5825U) | ucas: Zen 4's rows plus about ten latencies measured per core; the rest estimates |
| `skl`, `skx`, `glc`, `rpl` | Intel Skylake client, Skylake-X, Golden Cove, Raptor Lake | ucas: uops.info, Agner Fog, Intel's optimization manual, measured on an i5-9400 |
| `x86v2`..`x86v4` | the x86-64-v2/v3/v4 levels | ucas: per class the worst of the cores that implement the level |
| `core2`, `nocona` | Intel Core 2 of 65 nm (Merom), Pentium 4 with EM64T (Prescott) | Agner Fog's tables [AGNER], by hand (not costgen's): a class the table gives no throughput for has no row; no simulated block. Chosen only by `-DXSPE_COST_CPU`, not by `auto` |
| `generic` (CPU) | a core none of the above is | the median of ucas's eight cores, per kind of operation (below) |
| `gp108` | NVIDIA GT 1030 (GP108, sm_61) | ucas's prelude `gt1030`, measured on the card (`tests/gt1030`) |
| `ga104` | NVIDIA RTX 3060 Ti (GA104, sm_86) | ucas's prelude `ga104 : sm86`, measured on the card (`tests/ga104`); sm86's estimates where the fit gives nothing |
| `vangogh` | AMD Steam Deck GPU (VanGogh, RDNA2) | ucas's prelude `vangogh : rdna2`, measured on the device (`tests/vangogh`, the mean of two runs); rdna2's estimates where the fit gives nothing |
| `ad102` | NVIDIA RTX 4090 (AD102, sm_89) | ucas's fitted block `tests/rtx4090`, on the prelude's `sm86` |
| `m5` | Apple M5 GPU (applegpu_g17g, Metal's Apple10) | ucas's fitted block `tests/apple-m5`, measured through MoltenVK |
| `raphael` | AMD Radeon 610M of a Ryzen 9 9950X3D (Granite Ridge, RAPHAEL_MENDOCINO, gfx1036, RDNA2) | ucas's `tests/raphael`, measured on the device in three parts of less than five minutes (the compute corpus); rdna2's estimates where the fit gives nothing |
| `navi44` | AMD RX 9060 XT (Navi 44, GFX1200, RDNA4) | ucas's `tests/rx9060xt`: the median of 25 passes of the compute corpus on one machine, the latencies of a pass on a second machine's card (`2026-12-11-xspe`; its classes within 15% of the median but for `diverge`); no RDNA4 estimate, so a class the runs did not measure is not listed |
| `navi22` | AMD RX 6700 XT (NAVI22, RDNA2) | `vangogh`'s shader rows, latencies included (no ucas run measured the card); its own Vulkan commands (`tools/vkcost/results/amd/rdna2/navi22/73df-c5/radv/v2`); its fadd time derived from `raphael`'s |
| `gp107` | NVIDIA GTX 1050 3 GB (GP107, sm_61) | measured: ucas's prelude `gp107`, on the card (`tests/gp107`, PCI 10de:1c91) |
| `raven` | AMD Radeon Vega 8 of a Ryzen 5 3550H (Picasso, Mesa's RAVEN; GCN5, LLVM's gfx902) | measured: ucas's prelude `gfx902`, on the device (`tests/gfx902`, PCI 1002:15d8) |
| `renoir` | AMD Radeon Vega 8 of a Ryzen 7 5825U (Barcelo, Mesa's RENOIR; GCN5.1, LLVM's gfx90c) | measured: ucas's prelude `gfx90c`, on the device (`tests/gfx90c`, PCI 1002:15e7) |
| `g715` | ARM Mali-G715 (Pixel 9, Valhall) | measured: ucas's prelude `mali_g715`, on the phone (`tests/mali-g715`, the run of 2026-11-11) |
| `sm75` | NVIDIA Turing (sm_75), no card of it | **estimated**: ucas's prelude `sm75 : gt1030`, the CUDA C++ Programming Guide's throughput table as ratios to an fp32 add; division, select, memory, branches, barriers, atomics and subgroups are the GT 1030's measurements |
| `d3d8-baseline` | Direct3D 8 (`XSPE_GPU=dx8`), any DX8-class device | **a baseline, not measured** (`src/hostisa/d3d8/cost.lisp`): nanoseconds per draw call, state call, pixel, decoded texel and copied pixel, set low on purpose to favour the device over the CPU side; a measured model of the D600's 855GM replaces it |
| `generic` (GPU) | a GPU none of the above is | the median of five measured cards (`gp108`, `ga104`, `vangogh`, `ad102`, `m5`), per class (below) |

Measured or estimated, model by model: `gp108`, `gp107`, `raven`, `renoir`,
`g715`, `m5` and `navi44` are measured on the device, every row (a class their run did
not measure is not listed: "Known gaps"); `ga104`, `vangogh`, `raphael` and `ad102` are
measured where their fit gives a class and take ucas's estimates (`sm86`,
`rdna2`) for the rest, row by row (`:listed` or `:inherited` in the file);
`navi22` is another chip's measurement (`vangogh`'s); `sm75` is an estimate;
`d3d8-baseline` is neither, a starting price that favours the device.

Like the Vulkan limits and `-march=native`, the cost models make a build
specific to the system it is made for (README, [design.md](design.md)).
`auto` takes the model of the building system's CPU core and GPU; the
mappings are functions in `cmake/costauto.cmake` (test `cost_auto`).

**CPU.** `cmake/hostcpu.cmake` asks the C compiler what `-march=native`
resolves to (clang's `-target-cpu` in `-###`, gcc's `-march=` in `-Q
--help=target`) and maps it:

| `-march=native` resolves to | Model |
|---|---|
| `skylake`, `kabylake`, `coffeelake`, `cometlake`, `whiskeylake`, `amberlake` | `skl` |
| `skylake-avx512`, `cascadelake`, `cooperlake` | `skx` |
| `alderlake`, `sapphirerapids`, `emeraldrapids`, `goldencove` | `glc` |
| `raptorlake`, `meteorlake` | `rpl` |
| `znver1` .. `znver5` | the same; `znver6` and later: `znver5` |
| anything else (Haswell, Ice Lake, Bulldozer, an unknown name, none) | `generic` |

Configuring prints the CPU, the core and the model (`-- Build CPU:
GenuineIntel family 6 model 158, -march=native is 'skylake', 22 x86 features
..., cost model skl` on the i5-9400 this was written on).

**GPU.** `cmake/vkdevice.cmake`'s `vulkaninfo --json` query of
`XSPE_VK_GPU` (the one the Vulkan limits come from) also writes
`<build>/gen/vkgpu.cmake`: the device's `deviceName`, `vendorID` and
`deviceID`. A GPU is known by its vendorID and deviceID, and
`src/isa/vk/gpus.lisp` gives a device's chip (NAVI22, GA104, AD102...), a
chip's family (RDNA2, Ampere, Ada...) and the model each takes. The build GPU
takes, in this order:

1. the model measured on that very device;
2. else its chip's: a model measured on another device of the same chip. A
   device the table lacks gets its chip from its name: RADV and NVK write the
   chip after their own name, `(RADV NAVI21)`, `(NVK AD103)` [MESADEV], and a
   few names of the measured cards give theirs;
3. else its family's: a measured chip of the same architecture, or, for
   Turing, which has none, ucas's estimate of the architecture (`sm75`);
4. else `generic`, the median of the measured cards; also with no device
   (`XSPE_VK_LIMITS=spec`) or no vulkaninfo.

| | device (model measured on it) | chip's model | family's model |
|---|---|---|---|
| AMD GCN5 (Mesa's GFX9) | 1002:15d8, Picasso and Raven 2 (`raven`); 1002:15e7, Barcelo (`renoir`) | RAVEN `raven`, RENOIR `renoir` (Renoir, Lucienne, Cezanne, Barcelo) | `raven`: VEGA10, VEGA12, VEGA20, RAVEN2 |
| AMD RDNA2 | 1002:73df, RX 6700 XT (`navi22`); 1002:1435, the Steam Deck OLED's VanGogh (`vangogh`); 1002:13c0, Granite Ridge's Radeon 610M (`raphael`) | NAVI22 `navi22`, VANGOGH `vangogh`, RAPHAEL_MENDOCINO `raphael` | `navi22`: NAVI21, NAVI23, NAVI24, REMBRANDT |
| AMD RDNA4 | 1002:7590, RX 9060 XT (`navi44`) | GFX1200 `navi44` | `navi44`: GFX1201 |
| NVIDIA Pascal | 10de:1d01, GT 1030 (`gp108`); 10de:1c91, GTX 1050 3 GB (`gp107`) | GP108 `gp108`, GP107 `gp107` | `gp108`: GP100 to GP106 |
| NVIDIA Turing | | | `sm75` (an estimate): TU102, TU104, TU106, TU116, TU117 |
| NVIDIA Ampere | | GA104 `ga104` (an RTX 3060 Ti) | `ga104`: GA100, GA102, GA103, GA106, GA107 |
| NVIDIA Ada | 10de:2684, RTX 4090 (`ad102`) | AD102 `ad102` | `ad102`: AD103 to AD107 |
| Apple Apple10 | | M5 `m5`, by its name | `m5`: none other yet |
| ARM Valhall | | G715 `g715`, by the start of its name, `Mali-G715` (Arm's driver gives no PCI deviceID) | `g715`: none other yet |
| RDNA1, RDNA3, RDNA3.5, RDNA4, Blackwell, Apple7 to 9 and 11 (the M1 to M4, the M6), any other | | | `generic` |

The table lists every device of the families that have a model, from the
Linux amdgpu driver's PCI table [LNXAMDGPU] and pci.ids [PCIIDS] (502
devices; GCN5's and Turing's by their pci.ids names); another family's
chips are there for their names. Configuring
prints the model and why: `-- Build GPU: Vulkan GPU 0, AMD Radeon RX 6700
XT (RADV NAVI22), cost model navi22 (deviceID 1002:73df -> model navi22,
measured on this device)`; an RX 6800 XT says `deviceID 1002:73bf -> chip
NAVI21 (no model) -> family RDNA2 -> model navi22`. A new GPU needs a new
configure.

The choice is xspe's too: `vk-gpu-cost-model` in `src/isa/vk/gpus.lisp`
resolves the same table in the same order, and `cmake/costauto.cmake` reads
the table's forms (one a line) to choose the model's file at configure time.
`<build>/gen/gpumodel.lisp` gives the Lisp what CMake took for the build's
device, and the build stops, both answers named, when the Lisp takes
another. The kit's `--help` says it: `gpu cost model: navi22, this GPU's
(deviceID 1002:73df -> model navi22, measured on this device)`, or, with an
explicit `-DXSPE_COST_GPU`, the model chosen and the one this GPU would take.
The tests `cost_auto` (CMake) and `vk_gpus` (Lisp) hold both to the cases of
`tests/isa/vk/gpucases.lisp`, model and why; `vk_gpus` also checks that every
model the table names is committed.

An explicit `-DXSPE_COST_CPU=<model>` or `-DXSPE_COST_GPU=<model>` wins
(configuring says the GPU model chosen and the one `auto` would take). A
build directory configured before `auto` existed keeps its cached value
(`znver4`, `gp108`): `-DXSPE_COST_CPU=auto -DXSPE_COST_GPU=auto` resets it.
A GPU model is named by its chip; a name it is not refuses the configure,
with the value given and the models there are (test `cost_auto_table`).

**Why these models.** `znver4` was the user's first default. It has the best
data: ucas transcribed its rows from AMD's Zen 4 Software Optimization Guide
and uops.info. ucas derives Zen 1 to 3 from those rows plus about ten latencies
measured per core (Ryzen 5 3550H, Ryzen 5 3600 and the Steam Deck, Ryzen 7
5825U), and marks the rest as estimates. `gp108`, `ga104`, `vangogh` and
`ad102` are the GPU models ucas has measured on the card, each named by its
chip. `ad102` (NVIDIA AD102, sm_89) is ucas's fitted block for the RTX 4090
(`tests/rtx4090`): 26 classes measured by the GT 1030 corpus. It goes in on
the prelude's `sm86` (itself on ucas's `gt1030`), as ucas's README for the run
says it should, so whatever the fit does not give comes from there: the signed
divisions and remainders, the dot forms (sm86's estimates), the memory
kinds, the subgroup operations and the fusions (the GT 1030's measurements).
Those rows say `:inherited`. `ga104` and `vangogh` are ucas's prelude blocks
of the same kind (24 and 21 classes fitted), on `sm86` and on `rdna2`
(AMD's published RDNA2 rates, estimates) respectively.

## RDNA opcodes

The ROCm host's tiles are RDNA opcodes (`src/isel/rdna.lisp`), and ucas
prices classes of operation, not opcodes. `costgen --rdna` writes a GPU
model's class prices by opcode, `src/isa/rdna/cost/<vendor>/<family>/<chip>.lisp`
(`amd/rdna2/navi22.lisp`: the model `navi22-rdna`, the RX 6700 XT's, on the
SPIR-V model `navi22`'s rows): one row for each opcode whose semantics are
read (`src/isa/rdna/gen/sem-rdna2.lisp`, and `sem.lisp`'s hand-written ones),
`(opcode (:x latency cost nil nil class))`, the class read off what the
opcode's D computes, the dearest datapath first, as one instruction is one
issue:

| Class | The opcode |
|---|---|
| `cmp` | is of the family VOPC or SOPC (the opcode table): its D is a compare's bit |
| `fmul` | multiplies (no factor a constant) factors that are all 24 bits of a source: the float multiplier's, which the guide gives as "as efficient as basic single-precision opcodes" |
| `imul` | multiplies otherwise |
| `shift` | shifts by a count that reads a source |
| `select` | chooses on VCC or SCC |
| `minmax` | chooses on a comparison of its sources |
| `iadd` | adds or subtracts two or more terms |
| `logic` | does what is left: bitwise operations, a move |

An opcode whose semantics hold an operator the reader does not class (the
float ones) has no row and is named at the end of the file; the host prices
it out. The model is `:isa :rdna`, role `:gpu`, but it does not become
`*cost-gpu*`: that one prices the build's SPIR-V, which a build with both
hosts still writes; the ROCm host reads `isa.rdna:*rdna-cost*`
(`-DXSPE_RDNA_COST=<vendor>/<family>/<chip>`, `amd/rdna2/navi22` by
default). Against the table by name this replaced, one price moved:
`v_bfi_b32` is `logic` (1000 units), not a shift (1005), as its D is three
bitwise operations.

## The generic models

A build for a machine none of the models was measured on still needs
prices. The generic models give it the middle of what was measured, not a
guess: every number is a median of ucas's data, and costgen generates both
(`tools/costgen`, test `cost_regen`).

**CPU** (`src/core/cost/generic.lisp`, `generic-cpu`). It prices **kinds of
operation**, not one ISA's classes, so that any CPU host can use it:

| Kind | ucas x86-64 classes | Kind | ucas x86-64 classes |
|---|---|---|---|
| `alu` (add, logic, compare, move) | ALU, LEA | `fadd` `fmul` `fma` | VFADD, VFMUL, VFMA |
| `shift` | SHIFT, SHIFTX, SHIFTCL | `fdiv32` `fdiv64` | VFDIVS, VFDIVD |
| `mul`, `mulh` | IMUL, MULX | `fsqrt32` `fsqrt64` | VFSQRTS, VFSQRTD |
| `div32`, `div64` | DIV32, DIV64 | `frcp` `fround` `fminmax` `fcmp` | VRCP, VROUND, VFMINMAX, VFCMP |
| `select`, `setcc`, `carry` | CMOV, SETCC, ADC | `fcvt` (float widths) | VCVTW |
| `bitcnt`, `bitmanip`, `bitdeposit` | BITCNT, BMI, PDEP | `valu`, `vcmp` | VALU; VALU01, VPCMPQ |
| `load`, `store`, `atomic` | LOAD, STORE, LOCK | `vshift`, `vmul`, `vmul32`, `vmul64` | VSHIFT, VSHIFTX; VMUL; VMULLD; VMULLQ |
| `branch` | BR | `vshuf`, `vperm`, `vblend`, `vselect` | VSHUF, VPERM, VBLEND, VBLENDV |
| `crc` | CRC32 | `vextract`, `vinsert`, `vmovmsk`, `vtest` | VEXTR, VINSR, VMOVMSK, VTEST |
| `libm` (a call to a sequence) | LIBM | `vwiden`, `vhadd`, `vsad`, `vcvt`, `vbitcnt` | VPMOVX, VHADD, VSAD, VCVT; VPOPCNT, VLZCNT |
| `cvt-i2f`, `cvt-f2i` | CVTI2F, CVTF2I | `vload`, `vstore`, `vmaskload`, `vmaskstore` | VLOAD, VSTORE, VMASKLD, VMASKST |
| `mov-f2i`, `mov-i2f` | MOVX2G, MOVG2X | `clmul`, `crypto`, `gf2p8`, `kmov`, `kop`, `mpsad` | PCLMUL, AES, VGF2P8, KMOV, KOP, VMPSAD |

Where ucas's own x86 prelude (`model_text()` in its `src/x86data.c`) prices
one of its ISA-neutral classes by an x86 class, the kind takes that class
(iadd, logic and cmp by ALU, imul by IMUL, idiv by DIV64, select by CMOV,
fadd by VFADD ...). Every class an xspe x86 form has is in one kind; the
AVX-512-only classes are in none. A kind's latency, reciprocal throughput
and uops are each the **median over the (core, class) pairs** that have an
entry, of ucas's eight cores `skl skx glc rpl znver1 znver2 znver3 znver4`
(`xcost_get()`, the numbers of the x86 model files; not the x86-64-vN
levels, which are each the worst of three of these). Of an even count the
median is the mean of the middle two. The source `:median-N` says how many
pairs gave the row: 8 for most, 16 for `alu`, 24 for `shift`, 6 for `gf2p8`
(Skylake and Skylake-X lack GFNI). Width `:x` and, for vector kinds, `:y`;
no ports (they belong to one core). Samples (latency / reciprocal
throughput, cycles): `alu` 1.5 / 0.375, `mul` 3 / 1, `div64` 15 / 9.5,
`load` 4.5 / 0.33, `fadd` 3 / 0.5, `fdiv64` 13 / 4.5 (ymm 13 / 8), `valu`
1 / 0.29.

Each host maps its forms onto kinds:

* **x86** by class: a form's ucas class is priced as the kind the model's
  `:kinds` lists it under (`x86-class-kind`). The generic model has no
  `:features`, so it never refuses a form: which forms the build may use is
  the build CPU's question (below). `x86_costgeneric` prints a sample beside
  znver4: `add.r/m64.r64` 377 units (znver4 251), `div.r/m64` 9515 (9014),
  `vpmulld.ymm` 757 (503), `vdivpd.ymm` 8013 (8013).
* **RV64, and any later host without models**, by its semantics:
  `cost-sem-kinds` (`src/core/cost.lisp`) reads the kinds of the operations
  a DEFINSN body performs (`*cost-sem-kinds*`: `+` and the logic operations
  `alu`, `ash` `shift`, `*` `mul`, `truncate` `div32` under a 32-bit wrap or
  sign extension and `div64` otherwise, `mem` `load`, `set-mem` `store`,
  `branch-to` `branch`, `fdiv :f64` `fdiv64` ...), and `cost-sem-entry`
  prices the form as the dearest of them other than `alu`, or as an `alu`
  when that is all it does. A RISC instruction is one operation plus
  plumbing that its own unit does (the address add of a load, the compare
  of a branch), so the dearest operation is the price; a sum would count
  the plumbing twice. This needs no per-ISA table, so an instruction is
  priced as soon as it has semantics (`rv64-insn-cost`, test `rv64_cost`:
  `add` 377 units, `sll` 501, `ld` 334, `bne` 501). RV64's isel tiles do
  not use it yet (they still cost 1).

### Branch odds and branch cost (`src/core/branch.lisp`)

Branch predictability and mispredict cost are modelled by two facts and one
cost (`src/core/branch.lisp`):

* **Branch odds (`branch-odds`)** carry their taken probability and provenance
  (`:measured`, `:counted`, `:guessed`) in priority order: measured counts,
  counted loop turns `(N - 1) / N`, known rare guards (`1/256`), guest hints
  (`7/8` or `1/8`, `:guessed` because the manual documents the bit meaning
  rather than the probability), and branch direction (`7/8` backward, `1/2`
  forward). Invalid counts, turns, hints, or directions signal an error.
* **Core `:branch` fact (`model-branch-info`)** gives `:miss`, `:taken` (or
  `nil` when unknown), `:expects` (`:falls`, `:back`, or `:learns`), `:hint`
  (`nil`, `:in-word`, or `(:ahead :insns I :cycles C :reach-fwd RF :reach-bwd RB)`),
  separate `:miss-source` and `:taken-source`, and `:ref`. A model with no
  branch penalty signals an error unless `:errorp nil` is given. Hint-capable
  instructions declare `:branch-hint` in their `definsn` `:props`.
* **One cost (`branch-cost`, `choose-branch-form`)** computes
  `issue + surprise(p) * miss + p * taken + amortised hint issue` (marking
  `min(p, 1 - p)` on `:learns` cores as an `:upper` bound and unknown `:taken`
  with `:taken-known nil`) and selects among `:as-is`, `:inverted` (forward or
  undirected branches only; backward loops would need a jump back each turn),
  `:hinted` (checked against `:ahead` distance and reach), and `:select`
  (omitting `:select` on `:learns` cores).

**GPU** (`src/isa/spirv/cost/generic.lisp`, `generic-gpu`). Per ucas class,
the **median of five cards** ucas measured, each as costgen writes it
(ucas's model with its parent chain): `gp108`, `ga104`, `vangogh`,
`ad102`, `m5` (`generic_gpus[]` in costgen.c). The measured models added
after them (`gp107`, `raven`, `renoir`, `g715`) are not in the median, nor
is the estimate `sm75`. A class some models lack (an unavailable dot form, an
RDNA2-only subgroup exchange, a memory kind `m5` does not list) is the
median of those that have it; the source `:median-N` says how many (5 for
the ALU classes, `load`, `store`, the branches and the two plain atomics;
4 for the other memory kinds, the subgroup operations and `dot4x8`; 3 for
`sudot4x8`, which vangogh lacks; 1 for rdna2's `udot8x4`, `sg-shuffle-xor`,
`sg-quad`, `fdot2`). The latency is the median of the latencies the
models' reports measured (SM clocks of each card; a comment says how many).
Parameters, fusions and folds are kept only where all five agree, which is
none: `m5`'s block gives no parameter and no fusion. Samples (issue cost
relative to fadd): `iadd` 1.02, `imul` 2.02, `logic` 1, `idiv` 27.49, `f64`
32.375, `load` 6.875, `store` 18.71 (the test `spirv_costall` prints every
row). `ad102` takes the GT 1030's memory kinds, subgroup operations and
signed divisions through `sm86`, so gp108's measurements count twice in
those medians.

**GPU, per API family** (`src/isa/spirv/cost/generic/<name>.lisp`, `tools/isagen/costmean.lisp`, tests
`cost_mean_regen`). A GPU baseline ([build-models.md](build-models.md)) is tuned for its kind of GPU, not for the
median of every card:

| Model | Baseline | Members (weight) |
|---|---|---|
| `vkdesk` | `vk-1.3-desktop` | `gp108` `gp107` (1/2 each, Pascal), `ga104` (1), `ad102` (1), `navi22` `vangogh` (1/2 each, RDNA2), `raven` `renoir` (1/2 each, GCN5) |
| `vkmobile` | `vk-1.3-mobile` | `g715` (the only mobile GPU measured) |
| `applegpu` | `apple-m1` | `m5` (the only Apple GPU measured) |

Per class, the **weighted geometric mean** of the members' cost, and of their latency. Each microarchitecture
family (a `<vendor>/<family>` directory) weighs 1, shared by its chips, so two cards of one design do not count
twice; `sm75` is an estimate and stays out. Why the geometric mean: a price is a ratio, the class's issue cost
over an fadd's on the same card. For weights w_i (sum 1), G(r) = prod r_i^w_i has G(r/s) = G(r)/G(s), so the mean
of the prices over fadd is the mean cost over the mean fadd: the result does not depend on the class the unit is
taken from. The arithmetic mean does not have this (A(1/r) differs from 1/A(r)), and the median moves by whole
members. The geometric mean is also the m that makes sum w_i (log m - log r_i)^2 least, the error a ranking cares
about (a factor of 2 too high is as wrong as a factor of 2 too low). A class only some members price is the mean of
those that do (`:gmean-N`); a price of 0 (free on that card) has no logarithm, so the class is 0 when members of
half the weight or more price it 0, else the mean of the others. Folds and fusions are those every member has.
Samples (`spirv_costall`, units of 1/1000 fadd): `vkdesk` iadd 953, imul 2774, logic 1192, udiv 27338, load 7676,
store 22576; `vkmobile` and `applegpu` equal `g715` and `m5`. The UHD 630 and an Adreno have no SPIR-V model yet, so
they are not members.

## The build CPU

Which forms exist is a different question from what they cost. The cost model
prices a core; the **build CPU** says which instructions the machine the build
is for can run. `cmake/hostcpu.cmake` compiles and runs `cmake/hostcpu.c` at
configure time: CPUID leaves 1, 7 (sub-leaves 0 and 1) and 80000001H, with
XGETBV for the OS's AVX state (XCR0[2:1] = 11b, without which VEX forms
raise #UD) [SDM], name each feature as the x86
forms' `(:cpuid ...)` keywords do (`:avx2`, `:fma`, `:bmi2`, `:movbe` ...).
It writes `<build>/gen/hostcpu.lisp`, one `(defhostcpu ... :features (...))`
form (`src/isa/x86/hostcpu.lisp`), and `<build>/gen/hostcpu.h` (`KIT_X86_HAS_AVX2`
...). Instruction selection takes a form only when `x86-form-host-p`: every
feature its `:cpuid` lists is the build CPU's; the recompiler's emitters refuse
any other at build time. So the build never emits an instruction the CPU
lacks, whatever the cost model prices (znver4 prices AVX-512 classes an i5
does not have). Like the cost model, it is a transpile-time constant: the
generated code tests nothing at run time.

`XSPE_X86_FEATURES` is `native` by default; `all` (every feature), or a list
of keywords (`sse2;sse4-1;avx;avx2;fma;bmi1;bmi2;movbe`), builds for another
CPU. `XSPE_CPU_MODEL` sets it, with `-march` and the cost model, for an x86-64
level of the psABI [X86PSABI] ([build-models.md](build-models.md), "CPU"):
`x86-64-v2` is `sse sse2 sse3 ssse3 sse4-1 sse4-2 popcnt`, `-march=x86-64-v2`,
`x86v2`.

**Tests.** Golden tests that print plans or costs (`isel_*`, `rec_enc`,
`x86_cost`, `spirv_cost` ...) pin `znver4`, `gp108` and a CPU with every
feature (`src/isa/x86/hostall.lisp`), so their output does not change with
the machine. What runs the recompiled code (the test `rec_diff`, the targets `rec_bench`
and `gamerun_rec_disc`) uses the build's own selection, as the kit does.

## Where the numbers come from

Both are generated from ucas (the same author's programmer CAS,
GPL-3.0-or-later) by `tools/costgen` (C99), and the output is committed. Each
file's header names its ucas sources and commit.

* **x86-64**: `costgen` is compiled with ucas's `src/x86data.c` and reads
  `xcost_get()`, so it gets the numbers exactly as ucas computes them. Each
  (µarch, class, width) entry has a latency, a reciprocal throughput, uops,
  ports and a source letter (uops.info, Agner Fog, AMD/Intel guides,
  measured, estimated, derived). `cost/xclass.lisp` lists the classes:
  ucas's name for each, ucas's description of the forms it holds, and the
  mnemonic stems of that description. Two classes are costgen's own, as
  ucas has no class for them: `:ldmxcsr` and `:stmxcsr` (MXCSR loaded and
  stored, the float flag tiles of `src/isel/x86flags.lisp`). Their rows
  (`own_classes[]` in costgen.c) take the uops, the reciprocal throughput and
  the ports from uops.info [UOPSINFO] and the latency from [AGNER], and the
  levels and the generic model derive from them as from ucas's rows.
  `core2` and `nocona` have their [AGNER] rows by hand.
* **Measured on the core** (`znver5`): `tools/isameas` (`tools/x86meas`
  before it measured more than x86-64). From the ISA's description
  (x86-64, A64) it writes `bench.c`, the kernels of each class's forms (a
  latency chain and a throughput block, the bytes from the description's
  encoder, the frame from the ABI's facts) and their table, data only and
  the same on every system. A runner times them: `tools/isameas/harness.c`
  on a POSIX system, Amberlith's cost probe on phones, consoles and PCs,
  where the same `bench.c` is linked into its runner and the results come
  back through isameas's model writer (`tools/cost-manifest.lisp`); a
  runner for a host without POSIX (MS-DOS) is to come. The model writer
  puts the medians on a base model's rows: latency and reciprocal
  throughput only, the uops and ports stay the base's
  ([tools/isameas/README.md](../tools/isameas/README.md)).
* **GPUs**: these models exist only as ucas-language text, `model NAME
  [: PARENT] { ... }`. `gp108` (the prelude's `gt1030`), `ga104` (`: sm86`)
  and `vangogh` (`: rdna2`) are the prelude's (a C string in ucas's
  `src/parse.c`); `ad102` is the fitted block
  `tests/rtx4090/results/2026-12-01.model.ucas` on the prelude's `sm86`
  (`gpu_models[]` in costgen.c lists each model's block, parent and report).
  `gp107`, `raven` (the prelude's `gfx902`), `renoir` (`gfx90c`) and `g715`
  (`mali_g715`) are the prelude's measured-only blocks, with no parent;
  `sm75` is its estimate `sm75 : gt1030`, with no report.
  `costgen` transliterates them using the class names in `src/model.c` and
  ucas's rules for inheritance (`parse_model()`: a child starts from its
  parent's classes, parameters, fusions and folds, and only a model without
  a parent derives its stores and signed divisions) and for classes a model
  does not list. Prices are issue cost per warp
  instruction relative to an fadd, measured at full occupancy (throughput).
  The blocks have no latencies. Where a test of the card's calibration
  report (`tests/gt1030/results/2026-11-11.md`,
  `tests/rtx4090/results/2026-12-01.md`) is a single operation of one class,
  its measured latency in SM clocks is added (the reports of `ga104` and
  `vangogh` are `tests/<gpu>/results/2026-11-16/2026-11-16.md`); latencies
  are never inherited; the runs of `gp107`, `raven`, `renoir` and `g715`
  measured none, and `sm75` has no run. The prelude's fusions (`lop3`,
  `imad`, `ffma`...) and
  its `folds` are kept under `:props`.
* **The generic models** come from the same data (above): `generic-gpu`
  from five GPU models as costgen reads them, `generic-cpu` from
  `xcost_get()`.
* **Vulkan commands** (xspe's own data, not ucas's): a GPU model can also
  price the commands that record its work. `tools/vkcost` measures them on
  the card ([its README](../tools/vkcost/README.md)), and `fit.py` fits
  `cost = A + B1*C1 + B2*C2 ...` in ns for each command and group, for the
  GPU time and the CPU time. costgen reads that `fits.csv`
  (`--vkcost tools/vkcost/results`, the `vk` of `gpu_models[]`) and writes
  one `defvkcost` form for each command and group after the model's
  `defcostmodel`. `ad102` and `navi22` have them, from the reference runs of
  `tools/vkcost/results/nvidia/ada/ad102/2684-a1/nvidia/v1` and
  `amd/rdna2/navi22/73df-c5/radv/v1` (results by vendor, family, chip, device,
  driver and case set, [their index](../tools/vkcost/results/README.md); `report.md` in
  each gives the machine, the clocks and the main numbers).
  `navi22` is a card ucas did not measure: its shader rows are `vangogh`'s,
  the RDNA2 chip ucas measured (`gpu_models[]` names `vangogh`'s block for it,
  and the file's header says so).

Regenerate with
`cmake -S . -B build -DXSPE_REGEN=ON -DXSPE_UCAS_DIR=$HOME/ucas && cmake --build build --target cost_gen`
(it writes `src/isa/x86/cost`, `src/isa/spirv/cost` and `src/core/cost`).
In that mode the test `cost_regen` requires the committed files to match a
fresh run.

## Measuring your host (one command)

To measure all missing cost rows for your machine in one command (thread pool
costs via `tools/ctil/tests/poolbench.c`, `N` shuffled `tools/vkcost` runs +
`aggregate.py` + `fit.py`, POSIX platform thread/wait costs via
`tests/hostisa/platprobe.c`, and `tools/isameas` when your CPU model is not yet
committed), run:

```sh
python3 tools/measure-host.py --out measure-host-out
```

Preview the detected host, planned steps, and exact commands without running
any measurements using `--dry-run`, or select specific steps with `--only` /
`--skip`:

```sh
python3 tools/measure-host.py --dry-run
python3 tools/measure-host.py --only pool,platform --out /tmp/host-cost
python3 tools/measure-host.py --only vkcost --seeds 5 --device 0000:0c:00.0
```

When finished, `measure-host-out/SUMMARY.md` collects every ready-to-paste
S-expression row (`src/core/cost/pool.lisp`, `src/hostisa/platform/`), the
suggested `tools/vkcost/results/.../reference` folder path, and the exact
`cost_gen` regeneration and verification commands.

## The interface

`src/core/cost.lisp` (package `CORE`) holds the models:

```lisp
(defcostmodel znver4 :isa :x86 :role :cpu :unit :cycle :doc "..." :props (:features (...) ...)
  :rows ((:alu (:x 1 0.25 1 "ALU0 ALU1 ALU2 ALU3" :d)) ...))

(cost-class-entry 'znver4 :valu :y)  ; -> a cost-entry: cost-lat cost-rtp cost-uops cost-ports cost-src
(cost-units entry)                    ; -> the integer the matcher sums
(cost-sem-entry '((set-reg gpr rd (mem 64 (+ (reg gpr rs1) (i-imm))))))
                                      ; -> generic-cpu's :load entry, :load
```

A GPU model's Vulkan commands (above), in ns:

```lisp
(defvkcost ad102 "vkCmdDraw" "trivial, blend off, depth off"
  :gpu (:points 8 :resid 0.035 :terms ((:a 2.15903 0.0482) (:vertices 0.0301369 0.000309)
                                        (:pixels 0.00230618 3.56e-05)))
  :cpu (:points 8 :resid 0.027 :terms ((:a 15.8112 0.155) ...)))

(cost-command-price 'ad102 "vkCmdDraw" :group "trivial, blend off, depth off"
                    :counts '(:vertices 3 :pixels 0))           ; -> 2.2, the GPU ns
(cost-command-price 'ad102 "vkCmdDraw" :counts '(:vertices 3)) ; no group: the median of the groups
(cost-command-price 'ad102 "vkQueueSubmit" :group "empty"
                    :counts '(:command-buffers 8) :metric :cpu) ; -> 6670.9, the CPU ns
(cost-command-groups 'ad102 "vkCmdCopyBuffer")                ; -> ("src device-local" "src host-visible")
```

A term is `(category value-ns stderr-ns)`, A's category `:a`; a category
missing from `:counts` counts 0. A command or group the model did not
measure, or a metric it has no fit of, gives nil. The test `spirv_vkcost`
prints some of them. The relative classes of `src/isa/vk/cost.lisp`
(`vk-cost`, `*vk-cost-hook*`) are separate, and unchanged.

**The scalar cost**: `units = round(1000 * reciprocal throughput) + round(latency)`.
Throughput decides. Latency breaks ties at one unit per cycle (a thousandth
of a throughput cycle), so of two forms with the same throughput, the one with
the shorter dependency chain wins. An unknown latency adds 0.

Each target maps its own forms onto classes:

```lisp
(x86-form-cost 'vpaddd.ymm.ymm.ymm/m256)   ; -> entry, :valu, :y   (units 251 on znver4)
(x86-form-cost 'div.r/m64 'znver2)         ; -> entry, :div64, :x  (lat 41, rtp 9)
(x86-form-cost 'div.r/m64 'generic-cpu)    ; -> the :div64 kind's entry, :div64, :x (lat 15, rtp 9.5)
(rv64-insn-cost 'ld)                       ; -> generic-cpu's :load entry, :load (units 334)
(spv-op-cost "OpIMul" 'i32)                ; -> entry, :imul, :ucas (cost 3, lat 13.6)
(spv-op-cost "OpFAdd" 'f64)                ; -> 32.375: fadd times the model's f64 factor
(spv-op-cost '(glsl Sqrt) 'v4f32)          ; -> 16: fsqrt times 4 components
(spv-op-cost "OpUDiv" 'u32 :const t)       ; -> idivk, a division by a constant
```

* **x86** (`src/isa/x86/cost.lisp`): ucas has no mnemonic-to-class table,
  only each class's description. The table `*x86-form-classes*` is
  xspe's own. `x86-mnemonic-source` separates the mnemonics that ucas's
  description names from the ones placed here. Operand rules refine the
  class (shift by CL, one-operand IMUL, 64-bit DIV, vector shift by an
  immediate, MOVD to a GPR, a store form). PUSH and POP are a store and a
  load through RSP, CALL, RET and JMP branches: a recompiled block's
  interpreter call is priced by them (`src/rec/place.lisp`). The width is
  `:y` for 256-bit forms. A form with no class costs ucas's `:libm` estimate, 12 cycles of
  throughput on Zen 4, which is dear on purpose. A form that the model's core
  cannot run (a class it lacks, or a CPUID feature missing from its
  `:features`) has no entry.
* **SPIR-V** (`src/isa/spirv/cost.lisp`): the class is ucas's own,
  transliterated from `cost_class()` in ucas's `src/spirv.c`. The price is
  the class's cost, times the factor (3 for `Length`, 2 for a clamp), times
  the result's component count, times `f64` for a 64-bit float. ucas prices
  loads, stores, atomics, barriers, branches and subgroup operations
  elsewhere (by memory kind or control flow). xspe gives them the plain
  class (`:added`). Composites and copies are free, as in ucas. Anything else
  costs `:idiv` (28.5).
* **RV64** (`src/isa/rv64/cost.lisp`): no model of its own; each
  instruction is priced under `generic-cpu` by what its semantics do
  (`cost-sem-entry`, "The generic models" above). x86 under `generic-cpu`
  maps its class to a kind the same way it maps a form to a class.
* **Cell Broadband Engine & RSX** (`src/isa/ppc/cost.lisp`,
  `src/isa/spu/cost.lisp`, `src/isa/rsx/cost.lisp`): declarative models
  `cell-ppu` (3.2 GHz dual-issue PPE + VMX, L1/L2/XDR tiers, GDDR3 readback
  penalty), `cell-spu` (6× 3.2 GHz even/odd dual-pipe SPEs, strict 256 KiB
  Local Store residency & tiling, 16 KiB MFC DMA chunking/lists), and
  `rsx-nv47` (500 MHz NV47/G71, 8 VP / 24 FP / 8 ROP, 256 MiB GDDR3,
  asymmetric FlexIO XDR↔GDDR3 transfers, `define-pass-host :rsx`), composed
  by `cell-topology-cost`, `cell-register-pass-host` (first-class
  heterogeneous `:cell` passplan host), and `cell-bus` contention without
  replacing the build's `*cost-cpu*` or `*cost-gpu*`, lowered to executable
  PPU/SPU/RSX machine code and a C99 runtime dispatcher by
  `src/sys/ps3/cellplan.lisp`, with a reproducible PS3 hardware benchmark
  harness in `tests/sys/ps3/cellbench/` (tests `ppu_cost`, `spu_cost`,
  `rsx_bidir`, `rsx_cost`, `ps3_cell_dispatch`, `ps3_cellbench_export`,
  `lower_cell_dispatch`).

## Coverage (x86v4, generic GPU; printed by the tests `x86_cost` and `spirv_cost`)

* x86: 2066 of 2569 forms have a class, including 2064 of the 2500 with
  semantics; 35 of them are priced but lacking in x86v4. 594 mnemonics are
  named by ucas's class descriptions and 260 are added here. The forms without a class are x87, system, string, SHA,
  VNNI/IFMA and similar, mostly `:unread`. `x86_costall` prints a sample
  from every model and how many priced forms each cannot run.
* SPIR-V: ucas gives a class to 90 of the 877 core instructions, all of them
  with semantics. 25 more get an added class.
* Under `generic-cpu` every x86 form with a class is priced (1549 of 1840,
  `x86_costgeneric`); `spirv_costall` prints a sample from every GPU model
  and the generic one's rows.

## Known gaps (ucas data as it is)

* The generic CPU model is the middle of eight x86 cores. On a RISC-V or
  Arm core it is only an order of magnitude: no such core is measured in
  ucas. Its kinds lose what one class of a kind costs more than another
  (a shift by CL or RCL is priced as a shift).
* The generic GPU model's latencies mix the clocks of different cards, and
  it does not hold the cards measured after its five (above).
* `sm75` is an estimate: no Turing card is measured in ucas. `auto` gives it
  to a Turing GPU all the same: the architecture's published rates and the
  GT 1030's measurements, where `generic` is the median of cards of three
  vendors. Which of the two is nearer to a Turing card is not measured.
* The measured-only models list only what their run measured, and ucas
  prices the rest by its defaults: `raven` and `renoir` have `branch` at 1
  (`:default`; their runs give no branch price), `g715` has `f64` at 1 though
  the Mali has no fp64, and none of `gp107`, `raven`, `renoir`, `g715` lists a
  dot form, so those are unavailable under them. `g715`, like `m5`, gives no
  `warp` (its subgroups are 16 lanes, which ucas's block does not say): a
  build that places code on the GPU (`define-placement`) stops under either,
  naming the model.
* `raven` is measured on a Picasso, and its deviceID 1002:15d8 is also Raven
  2's (Mesa tells them apart by revision; the table does not): a Raven 2
  takes `raven` as measured on the device.
* The Zen 1 and Zen 3 tables keep Zen 4's AVX-512-only classes (`:vmullq`,
  `:vternlog`...), because ucas strips them only for Zen 2 and Raptor Lake.
  No xspe form uses those classes (there are no EVEX forms).
* gp108 lists no 64-bit integer classes (`iadd64`...), so 64-bit integer
  operations are priced at their 32-bit class, as ucas does. The calibration
  measured `x_i64add` at 2.02 and `x_i64mul` at 15.5, but the model does not
  use them.
* An instruction whose time is a sum over its operands' addressing modes
  (the PDP-11's SRC Time + DST Time + EF Time, [PDP11PH] Appendix B) has
  no form in core's cost model: the generic CPU model prices a body by
  its kinds of operation, and COST-SEM-KINDS does not see an operand's
  mode. src/isa/pdp11/cost.lisp keeps each model's table as facts of its
  own (`pdp11-insn-time`, nanoseconds); core is unchanged (the
  maintainer's decision).
