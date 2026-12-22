<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# More than one GPU in a build

A build can share its work among the processor and every GPU of the machine: an RX 9060 XT and the Radeon 610M of
the same Ryzen, with the Ryzen's cores; an Intel iGPU and an AMD dGPU; Metal and the processor; or four Voodoo2
cards. Each device is a **slot**, with its host, its model and its cost model. The build's dispatches are shared
among the slots by their prices. By default (`auto`) a build takes the processor and every GPU of the machine. A
build of one slot pays nothing for this: no slot table, no test, no indirection ([design.md](design.md), "Zero
cost").

## Index

* [The slots](#the-slots)
* [The processor's clusters](#the-processors-clusters)
* [The links](#the-links)
* [Prices](#prices)
* [Sharing a dispatch](#sharing-a-dispatch)
* [Contention](#contention)
  * [Affinity](#affinity)
* [What a build of one slot keeps](#what-a-build-of-one-slot-keeps)
* [Runtime `ctil` multi-silicon dispatch](#runtime-ctil-multi-silicon-dispatch)
* [Safety](#safety)
* [Steps](#steps)

## The slots

`XSPE_GPUS` lists the slots ([cmake/gpuslots.cmake](../cmake/gpuslots.cmake)). Its default is `auto`, the most
efficient set for the machine that builds:

| build model (`XSPE_GPU_MODEL`, [build-models.md](build-models.md)) | `auto` gives |
|---|---|
| `native` | `sw` (the processor) and the `XSPE_GPU` host (`auto` picks raw GPUs first where probed and supported by the machine, e.g. `amdgpu` on Linux RDNA or `i915` on FreeBSD Intel, then the platform GPU API `dx12`/`mtl`/`vk`, falling back to `sw`) on each display controller of the machine (PCI class `0x03`, from sysfs); a raw host takes only its vendor's devices |
| `dynamic` (CI) | `sw` and the `XSPE_GPU` host (`auto` picks the widest-coverage GPU API per platform: `mtl` on Apple, `vk` on Linux/BSD/Windows/Android, `dx12` on Windows without Vulkan, falling back to `sw`), both priced at run time |
| a named baseline | `sw` (priced at run time) and the `XSPE_GPU` host on the preset's cost model |

A kit for another platform (`XSPE_PLATFORM` `win32`, `dos` or `android`: built here, run there) gets one slot,
the `XSPE_GPU` host, whatever the build model: this machine's GPUs and clusters are not the kit's (the Windows 98
kit of a Linux machine would otherwise price this machine's Radeons as Direct3D 8 devices).

On this machine `auto` gives `sw;vk@0000:03:00.0;vk@0000:11:00.0`, and `sw` becomes its two clusters: `sw:0` (the
X3D CCD) and `sw:1` (the other CCD), the RX 9060 XT on `navi44` and the Radeon 610M on `raphael`. A list names the slots itself; the first GPU slot presents (the window's, the scanout's):

```sh
cmake -B build-2gpu -DXSPE_GPUS="amdgpu:gfx1200@0000:03:00.0;amdgpu:gfx1036@0000:11:00.0"
cmake -B build-mix  -DXSPE_GPUS="sw;i915:tgl@0000:00:02.0;amdgpu:gfx1201@0000:03:00.0"
cmake -B build-mac  -DXSPE_GPUS="sw;mtl"
cmake -B build-sli  -DXSPE_GPUS="voodoo:voodoo2;voodoo:voodoo2;voodoo:voodoo2;voodoo:voodoo2"
cmake -B build-one  -DXSPE_GPUS=vk
```

A slot is `HOST[:MODEL][@DEVICE][=COST]`:

| part | what | default |
|---|---|---|
| `HOST` | an `XSPE_GPU` host; `sw` is the processor | (none) |
| `MODEL` | the model of the host's ISA (`src/isa/<isa>/model/<model>.lisp`); for `sw`, its cluster of cores | the host's default model; a plain `sw` is one slot a cluster |
| `DEVICE` | the PCI address (`DDDD:BB:DD.F`) of the device the slot opens | the host's own choice, in the slot's order |
| `COST` | its cost model: any `defcostmodel` of `src/isa` (a SPIR-V model, an AIR model, a Voodoo's) | the device's model in `src/isa/vk/gpus.lisp` (by the PCI address's vendor and device IDs), else the host's generic one; `sw` always takes the build's CPU model (`XSPE_COST_CPU`) |

Configure checks the list. The GPU slots are all raw hosts, or all API hosts (Vulkan, Metal, Direct3D 12): a build
is never both ([CLAUDE.md](../CLAUDE.md), "GPU back ends"); `sw` goes with either. `XSPE_GPU` is the first GPU
slot's host. Configure writes the table into `<build>/gen/gpuslots.lisp`, one `defgpuslot` a slot, with its
resolved model, cost model, device, and for `sw` its cores and clock (`cpuinfo_max_freq`, a native build only).

[tools/gui](../tools/gui/README.md) selects `auto` by default ("Automatic: the processor and every GPU of this
computer"); a back end chosen there is that back end alone (`-D XSPE_GPUS=VALUE`, one slot).

## The processor's clusters

A processor is not one pool of equal cores: big.LITTLE and DynamIQ clusters (Cortex-X, A7xx, A5xx), Intel's P and E
cores, AMD's CCDs (a 9950X3D has 96 MiB of L3 on one CCD and 32 MiB on the other). A **cluster** is the logical CPUs
of one kind of core (Intel's `cpu_core` or `cpu_atom`, an Arm MIDR's implementer and part), one top clock
(`cpuinfo_max_freq`), one last-level cache (`cache/index3`'s id) and one capacity (`cpu_capacity`, Arm's relative
speed of a core). [cmake/cputopo.cmake](../cmake/cputopo.cmake) reads them from sysfs (`XSPE_CPU_SYSFS`: the
building CPU's, a pulled tree, or `adb` for an attached Android device, where the kit runs on the phone and the
cross build cannot read its sysfs directly) and writes `<build>/gen/cputopo.lisp`, one `defcpucluster` a cluster
([src/core/cputopo.lisp](../src/core/cputopo.lisp)).

Each cluster is an `sw` slot, priced at its own clock and cores, by its kind's own cost model when one exists (no E
core or Arm core has one yet: such a cluster is priced by the build's CPU model, and configure names it).

The solver places the run's threads on the clusters (`topo-place`, at build time): each thread asks for cores and
says what it wants, `:fast` (a guest's CPU: the fastest cores, the largest L3 to break a tie), `:work` (an `sw`
slot's workers: every core left, one a physical core, as an SMT sibling shares its core's vector units) or `:slow`
(a thread that waits). A thread gets an affinity, a cluster and its cores, across clusters when the first has
fewer; when no core is left it becomes a fiber on the last thread of its cluster. `gpu-slots-place` gives each `sw`
slot the cores its workers got. A PS3's 8 guest threads on the 9950X3D take the X3D CCD, the audio and the 7 workers
the other one, and the thread of I/O is a fiber on the workers; on a 14900K the guest takes the P cores and the
work the E cores. On a dynamic build the clusters are read at run time (step 2).

## The links

The topology is one graph: its nodes are the processor's clusters and the GPUs, its edges the links between them.
A GPU is near the CPU or far from it:

* An **integrated GPU** shares the CPU's memory (`defgpumemory CHIP :shared` in
  [src/isa/vk/gpus.lisp](../src/isa/vk/gpus.lisp); the Radeon 610M here, RADV's `INTEGRATED_GPU`). It reads the
  CPU's data in place: no copy, and its round trip does not cross a PCIe link.
* A **discrete GPU** has its own memory behind PCIe. Configure reads its path to the root port in sysfs and takes
  the narrowest link: `current_link_speed` times `current_link_width`, with 128b/130b encoding from 8 GT/s and
  8b/10b below. The RX 9060 XT here: PCIe 5.0 x16, 63015 MB/s (`:link-mbps`).

A work item says how many bytes of the CPU's memory it reads and writes (`:bytes`). On a slot of the CPU's memory
(`sw`, an integrated GPU) its model's `:load` and `:store` price them; on a slot of its own memory they also cross
the link. The launch adds the CPU's round trip of a submit and its wait, measured by `tools/vkcost`
(`vkWaitForFences`' "submit+wait round trip": 60.8 us on an RX 6700 XT). So a small dispatch, or one that reads
the CPU's data, goes to the CPU or the iGPU, and a large one whose data is the dGPU's own goes to the dGPU.

The gaps: a model's `:load` is a cache hit, not DRAM's bandwidth; the round trips of the 610M and the 9060 XT are
not measured yet (the 610M's with its vkcost run, the 9060 XT's later: its runs are limited); a GPU with its own
memory whose link sysfs does not give has its bytes priced 0, named. The links between the clusters (a CCD to the
other) are the placement's: it keeps a guest's threads on one cluster.

## Prices

The solver prices a dispatch on each slot in femtoseconds, from the slot's cost model and the dispatch's facts (its
operations, its items, its bytes in and out). One rule serves every host, the processor's included (`gpu-slot-price`
in [src/core/gpuslot.lisp](../src/core/gpuslot.lisp)): the item's rows in the model's unit, times the time of that
unit.

An item is written once, in core's kinds (`*cost-sem-kinds*`: `:fadd`, `:mul`, `:div32` ...). Each ISA's
`defcostkinds` (`src/isa/<isa>/costk.lisp`) gives the class of each kind, and for a vector class the bits of one
item: SPIR-V and AIR take ucas's classes one to one, x86 one lane of its vector classes, at the cheapest width the
model's `:features` allow (`cost-kind-units`; on Zen 5 an fadd is 1/16 of a 512-bit `:vfadd`, 0.0625 cycles). A
model whose ISA has no map prices a kind as the class of its name (core's generic CPU model; a Voodoo's `:pixel`).
The gaps: SPIR-V's and AIR's classes have no fused multiply-add (priced as `:fmul`), no division by width, and the
f64 factor is not applied to `:fdiv64` and `:fsqrt64`.

* **work**: the item's operations priced by the slot's rows (in fadds), times the device's time of one fadd over
  the whole device, `:fadd-fs` (femtoseconds, the reference test of the model's run: 134 for the RX 9060 XT, 3526
  for the Radeon 610M). A card with no such run may have it derived, marked `:fadd-from` (152 for the RX 6700 XT: the
  Radeon 610M's times the ratio of one kernel's time on the two, tools/costgen's `fadd_sources`). The processor's model is in cycles: a cycle is the slot's clock over its physical cores (an
  SMT thread shares its core's vector units). A Voodoo's model is in clocks: its item is a pixel (`:pixel`), its launch a triangle's
  setup (`:setup`), and a clock is `:clock-mhz`'s. A model without the time of its unit (the generic model) or
  without a class of the item cannot price the work: its slot takes no share, and the plan names why.
* **launch**: the measured fit of the dispatch command (`vkCmdDispatch`'s `:a` and `:groups-of-64`,
  `tools/vkcost`), plus the item list `:launch` in the model's classes. A model with neither is priced 0 and named
  once: a cost in speed, never a wrong result.
* **move** (step 2): the bytes that another slot owns, at the bus's measured rate (`vkCmdCopyBuffer`'s fit from
  host-visible memory).

A host that cannot run a dispatch has no price for it: a Voodoo has no compute, so only the rasterizer's spans go to
it.

## Sharing a dispatch

Two ways, which the plan chooses for each pass:

* **Static.** The build knows the pass and its size (a constant, or a bound): the solver at build time fixes the
  pass to one slot, or to fixed shares of its items. The generated code calls each slot's dispatch with its share as
  constants.
* **Dynamic.** The size is known only at run time: the build bakes each slot's line, `launch + items * per-item`, and
  the run splits the items by them, so that all slots end together (`gpu-split`, in the static subset). It is one
  linear pass over at most 8 slots, in double precision, after an insertion sort by launch (a slot whose launch is
  later than the end of the slots before it does not take part). The shares are whole groups, and the rest goes to
  the fastest slot. A slot's per-item price
  changes at run time only where a measurement shows that the run is better for it ([CLAUDE.md](../CLAUDE.md),
  "Use a dynamic value at run time only when a measurement shows that it makes the run better").

The shares are whole groups (a workgroup, a Voodoo's scanline pair). A Voodoo2 SLI pair interleaves scanlines, its
own hardware split; four cards are two SLI pairs, and the solver splits the frame between the pairs.

## Contention

Jobs that run at once share resources: the CPU's DRAM (the clusters and an integrated GPU read it, and a dGPU's
copies too), a dGPU's link, and on a guest machine its buses. A host or a machine declares them with `defcontend`
([src/core/contend.lisp](../src/core/contend.lisp)): an algorithm, and each resource's capacity in MB/s and its
efficiency under contention (in thousandths: bank and row conflicts, thrashed caches). The algorithm is the
description's, because the machines differ: `:share` (bandwidth that the jobs divide) or `:exclusive` (one job at a
time, as a single bus that one master owns).

The model is pessimistic. A resource whose capacity is not known is exclusive: the jobs on it never overlap. A slot's
`:uses` names its resources (each slot `:dram`, a dGPU also its `:link-N`); a job with no bytes on a resource does
not use it.

* **Static**: `contend-schedule` puts the build's jobs into phases. Jobs that do not contend run together in one
  phase; a job joins a phase only when the phase with it ends no later than the phase and the job one after the
  other. The jobs that contend get phases of their own: the solver micromanages them.
* **Planned split**: `gpu-plan` prices its split with the slots at once. When one slot alone ends sooner (their
  memory contends), the plan is that slot alone, with a note that says so.
* **Dynamic**: `contend-together-p` is the same test of a pair in the static subset (lowered, `lower_gsplit`), for
  the run's scheduler. A hybrid plan uses the build's phases with the run's test inside them.

Configure declares the host's model in `gen/gpuslots.lisp`: the DRAM with no capacity (sysfs does not give the
DIMMs' speed without root, named at configure) and each dGPU's link at its `:link-mbps`. So today a kernel that
reads the CPU's memory runs on one slot, and a kernel with no such bytes is split.

### Affinity

The placement (`topo-place`) gives a thread a set of cores. The resolutes pin it with `host-sched-affinity`
([src/core/sched/hosts.lisp](../src/core/sched/hosts.lisp)): Linux's `sched_setaffinity` system call, FreeBSD's
`cpuset_setaffinity`, Windows' `SetThreadAffinityMask` (one processor group). DOS (an i486) and macOS have none: the
build's `*cpu-affinity*` is nil, and the placement leaves the threads to the system (`:os`). Inside a GPU, the
affinity is the host's (`*gpu-host-affinity*` in [src/core/gpuslot.lisp](../src/core/gpuslot.lisp)): a set of
compute units on ROCm (*unverified*), none on Vulkan, Metal, Direct3D 12, a DRM context or a Voodoo: there the
device as a whole is the placement's unit.

The gaps: the DRAM's bandwidth and efficiency are not measured (a vkcost-like run of the CPU's streams, one cluster
and two, gives both); no guest machine declares its buses yet (a 2600's bus shared by the 6507 and the TIA, a PS3's
EIB and XDR); the run's scheduler does not call `contend-together-p` yet (step 2). It calls `host-sched-affinity` for
its own host threads, on the running CPU's tiers ([hostisa.md](hostisa.md#the-running-cpus-tiers)), not on
`topo-place`'s placement.

## What a build of one slot keeps

With one slot (`-DXSPE_GPUS=vk`, or `auto` on a machine whose `XSPE_GPU` is `sw`) the build is as before:
`XSPE_GPU_MULTI` is off, configure writes no `gen/gpuslots.lisp`, the table and the solver are not loaded, and a
dispatch expands to the host's own call. The test `gpu_multi_zero` runs `cmake/gpuslots.cmake` alone: one slot loads
nothing, and `auto` on the dynamic build model gives `sw` and `vk`, both priced at run time.

## Runtime `ctil` multi-silicon dispatch

Alongside the build-time `XSPE_GPUS` table for emulator binaries, `ctil` drives multi-silicon dispatch at run time
for its own engine loops ([ctil.md](ctil.md#gpu-kernels)):

* **Dynamic slot discovery (`ctil_gpu_discover` in [tools/btil/src/gpudisp.c](../tools/btil/src/gpudisp.c)):**
  enumerates available `"vk"` (Vulkan 1.x compute), `"amdgpu"` (raw Linux GFX10.3 RDNA2 DRM ioctl), and
  `"d3dkmt_nv"` (raw Windows NVIDIA SM89 Ada D3DKMT) compute slots with hardware tiers (`SOFTWARE` < `WRAPPER` <
  `NATIVE` < `RAW`), shadow marking when a raw backend covers the same `(vendor, device)` as an API backend, and
  clean zero-slot degradation in `nogpu`/`xcc`/headless builds.
* **Probed pricing & runtime `passplan` (`ctil_gpu_probe`, `ctil_cpu_probe`, `ctil_passplan_pick`):** measures
  per-slot launch round-trip (`launch_fs`), ALU throughput (`op_fs`), single-lane chain latency (`lane_fs`),
  staging/copy rates, and CPU `cycle_fs`, selecting between `CTIL_PLAN_SERIAL`, `CTIL_PLAN_WORKERS`
  ([tools/btil/src/pool.c](../tools/btil/src/pool.c)), and `CTIL_PLAN_GPU` from probed or cached
  (`ctil_gpu_load_cal`) facts.
* **Generalized multi-device multiplexing ([src/core/passplan.lisp](../src/core/passplan.lisp)):** the same
  cost-driven solver handles hybrid CPU + GPU, fixed-function (`src/isa/voodoo`) + CPU, and NPU (`src/isa/tpu`) +
  CPU domains (`core_passplan`, `core_passplan_hybrid`).
* **VRAM residency & transfer amortization:** `DEVICE_LOCAL` compute buffers, persistent staging, slice-N
  (`CTIL_GPU_BUF_SLICE_N`) transfers, and epoch-resident read-only pools (`epoch_ptr`) keep steady-state dispatch
  overhead low while preserving byte-identical CPU/GPU output (`isel_gpudispatch`, `isel_gpudispatch_gpu`,
  `isel_gpukern`, `isel_grvcover`, `isel_grvcover_gpu`).

## Safety

A slot opens only its own device: the PCI address, and for amdgpu the model's family (`:amdgpu-family`), as
`amdgpu-open` checks today. A test never opens a device it did not name. On a machine whose dGPU is in use, the
tests run their raw slots on the iGPU only (two slots on one device are two contexts, which tests the sharing).

## Steps

1. The table and the prices: `XSPE_GPUS` and `auto` ([cmake/gpuslots.cmake](../cmake/gpuslots.cmake)),
   `gen/gpuslots.lisp`, `:fadd-fs` from costgen, the kind maps (`defcostkinds`), the solver, `auto` in
   `tools/gui`, and the tests with no GPU (`core_gpuslot`, `lower_gsplit`, `gpu_multi_zero`). Done for the build
   table; runtime `ctil` multi-silicon discovery, probing, and multi-backend compute dispatch (`vk`, `amdgpu`,
   `d3dkmt_nv`, CPU workers, and hybrid `passplan` models) have also landed (above). Emulator-binary (`kit`)
   multi-slot driving remains Step 2.
2. The run-time split, the `sw` slot's work on the CPU's workers, Vulkan slots (one `VkDevice` a slot), and two
   amdgpu slots: per-slot devices and kernels for two RDNA models. The prices of a `:dynamic` slot measured at run
   time.
3. i915 with amdgpu; the Voodoo's SLI pairs; Metal and Direct3D 12 slots.
4. Contention on the guest side: each machine's buses and memories as `defcontend` data, from its documents, and
   the scheduler of its units under that model.

The decisions (the user, 2026-12-11): a job can go to `sw`, `mtl`, `dx12` and the other hosts; `XSPE_GPUS=auto`
(the processor and every GPU of the machine) is the default, and `tools/gui`'s; CI builds `sw` with a dynamic cost
model and its platform's API host; the processor's topology (big.LITTLE, P and E cores, CCDs) is multiplexed too,
and the solver uses it to give threads an affinity or to make them fibers.

For the maintainer:
1. The list's syntax. (a) `XSPE_GPUS`, one list of slots, as above. (b) `XSPE_GPU` takes a list. I suggest (a):
   `XSPE_GPU` keeps one meaning, and it names the host that `auto` puts on each GPU.
2. The cost models of E cores and Arm cores. (a) Measure each kind with `tools/isameas` (x86-64 and A64),
   one model a kind. (b) Scale the build's model by `cpu_capacity` and the clock. I suggest (a): (b) is a guess,
   and the rules want measured facts.
