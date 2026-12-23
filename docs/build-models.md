# Build models: what a build knows of its host

## Index

* [The rule](#the-rule)
* [The keys](#the-keys)
* [Presets and partial builds](#presets-and-partial-builds)
* [CPU](#cpu)
* [GPU](#gpu)
* [Window](#window)
* [The other facts of a build](#the-other-facts-of-a-build)
* [Cost when baked, cost when dynamic](#cost-when-baked-cost-when-dynamic)
* [Open questions](#open-questions)

## The rule

xspe pays at build time so that the run does not: a fact of the host the kit runs on (the CPU's instructions, the
GPU's limits, features and extensions, the cost of each instruction) is a constant of the generated code, and
ctil folds every test of it. Until now every build was for the machine that built it (README, "Builds are specific
to the building system").

A **build model** says where those constants come from. Each family of host facts has one key,

```
XSPE_<FAMILY>_MODEL = native | <baseline> | dynamic
```

| Value | The build | The run |
|---|---|---|
| `native` (the default) | probes this machine at configure time and bakes what it says | tests nothing |
| a baseline (`x86-64-v2`, `vk-1.3-desktop` ...) | bakes a declared model, with no probe; uses nothing above it; its cost models are tuned for it | tests nothing |
| `dynamic` | bakes only the floor (the spec's minimum, the ISA's first level), and compiles in the paths of optional features | fills the facts at start and takes each optional path behind a check |

A baseline build runs on every machine of the baseline. A dynamic build runs on every machine of the floor, and
uses what the run's machine has where the build compiled a path for it. A value of the run (the dynamic case) is
allowed only where it makes the run better (the user's rule): the floor alone is correct, and a check that buys
nothing stays out.

`cmake/buildmodel.cmake` holds the mechanism and the data. It writes `<build>/gen/buildmodel.h`
(`KIT_MODEL_<FAMILY>` the value as a string, `KIT_MODEL_<FAMILY>_NATIVE` and `KIT_MODEL_<FAMILY>_DYNAMIC`, 0 or 1)
and `<build>/gen/buildmodel.lisp`, core's model `host-facts`. In the description:

```lisp
(host-model :gpu)                       ; :native, :dynamic or the baseline's keyword, a constant
(host-dynamic-p :gpu)                   ; t or nil, a constant
(host-model-case :gpu (:dynamic ...) (t ...))
```

They fold as `build-case` does (`src/core/model.lisp`). A family's own code (the Vulkan limits below) usually needs
none of them: its forms read the same data.

## The keys

| Key | Values | What it sets (the finer keys keep working as overrides) |
|---|---|---|
| `XSPE_BUILD_MODEL` | `native`, `dynamic`, a preset | the default of every family |
| `XSPE_CPU_MODEL` | `native`, `x86-64-v1`..`x86-64-v4`, `znver4`, `znver5`, `armv8.0-a`, `armv8.2-a`, `armv9.0-a`, `apple-m1`, `dynamic` | `XSPE_NATIVE_CFLAGS`, `XSPE_X86_FEATURES`, `XSPE_COST_CPU` |
| `XSPE_GPU_MODEL` | `native`, `vk-1.3-desktop`, `vk-1.3-mobile`, `apple-m1`, `dynamic` | `XSPE_VK_LIMITS`, `XSPE_VK_PROFILE`, `XSPE_COST_GPU`, `XSPE_MTL_LIMITS`, `XSPE_COST_AIR`, `XSPE_RDNA_MODEL` (under `XSPE_GPU=amdgpu`) |
| `XSPE_WINDOW_MODEL` | `native`, `dynamic` | the window system's facts (the X11 probe, docs/window.md; an old cache's `XSPE_X11_PROBE=ON/OFF` is read once as `native`/`dynamic`) |

A finer key follows its family (`xspe_model_key`): the cache remembers the value the family gave
(`XSPE_MODEL_FROM_<KEY>`), and when the family changes, a key that still has that value takes the new one, said
once. A key set to another value is an override: it is kept, and every configure says so. Under `native`,
`XSPE_VK_LIMITS` and `XSPE_MTL_LIMITS` default to `auto` (trying `device` and falling back cleanly to `spec`
without ending the build if `vulkaninfo` or the Metal probe is absent or fails).

**Not a build model: `XSPE_FLOAT_MODEL`** (`exact` or `unsafe`, `docs/float.md`). It looks like a family, a key
with models under `src/isel/fmodel<model>.lisp`, but it chooses the guest's semantics, not what the build knows
of its host: `unsafe` gives other results. No preset sets it, and `XSPE_BUILD_MODEL` never changes it: a build is
`exact` unless someone asks for `unsafe` by name. It stays a plain option.

## Presets and partial builds

A preset is a row of data in `cmake/buildmodel.cmake`; a family it does not name is `native`.

| `XSPE_BUILD_MODEL` | CPU | GPU | Window |
|---|---|---|---|
| `native` | native | native | native |
| `dynamic` | dynamic | dynamic | dynamic |
| `portable` | x86-64-v2 | dynamic | dynamic |
| `desktop` | x86-64-v3 | vk-1.3-desktop | dynamic |
| `mobile` | armv8.2-a | vk-1.3-mobile | dynamic |
| `apple-m1` | apple-m1 | apple-m1 | dynamic |

A **partial** build mixes the kinds: each family is set on its own, and the preset only gives defaults.

```sh
# tuned for x86-64-v2, any conforming Vulkan 1.3 GPU decided at run time
cmake -S . -B build-part -G Ninja -DXSPE_CPU_MODEL=x86-64-v2 -DXSPE_GPU_MODEL=dynamic
# the same, as a preset
cmake -S . -B build-part -G Ninja -DXSPE_BUILD_MODEL=portable
```

`XSPE_FLOAT_MODEL` stays `exact` in every preset.

## CPU

The levels of x86-64 are the psABI's microarchitecture levels [X86PSABI], cumulative:

| Level | CPUID features [X86PSABI] | `-march` | x86 forms' features | Cost model |
|---|---|---|---|---|
| `x86-64-v1` | CMOV, CX8, FPU, FXSR, MMX, OSFXSR, SCE, SSE, SSE2 | `x86-64` | `sse sse2` | `generic` (generic-cpu) |
| `x86-64-v2` | + CMPXCHG16B, LAHF-SAHF, POPCNT, SSE3, SSE4_1, SSE4_2, SSSE3 | `x86-64-v2` | + `sse3 ssse3 sse4-1 sse4-2 popcnt` | `x86v2` |
| `x86-64-v3` | + AVX, AVX2, BMI1, BMI2, F16C, FMA, LZCNT, MOVBE, OSXSAVE | `x86-64-v3` | + `avx avx2 bmi1 bmi2 f16c fma lzcnt movbe xsave` | `x86v3` |
| `x86-64-v4` | + AVX512F, AVX512BW, AVX512CD, AVX512DQ, AVX512VL | `x86-64-v4` | + `avx512f avx512bw avx512cd avx512dq avx512vl` | `x86v4` |

`znver4` and `znver5` are each one processor, not a level: its `-march`, its features as `cmake/hostcpu.c` reads them
there, and its own cost model. A build made on another machine then has the plans that a `native` build has on it
([isel.md](isel.md#plan-sets)).

CMPXCHG16B, LAHF-SAHF, OSXSAVE and the base features other than SSE and SSE2 have no form that asks for them, so
the forms' lists leave them out. `-mtune=generic` goes with each level. The `x86v2`..`x86v4` models were in the
repo before this work: each is the worst of Skylake, Golden Cove and Zen 4 per class (`docs/cost.md`, "The generic
models"); `x86-64-v1` has no level model, so it takes core's generic-cpu (the median of ucas's eight cores).

AArch64: `armv8.0-a`, `armv8.2-a`, `armv9.0-a` set `-march=<level> -mtune=generic` [ARMARM]; `apple-m1` sets
`-mcpu=apple-m1`. The A64 host has no cost model of its own yet (`src/isa/arm/a64/cost.lisp`: generic-cpu), so the
level changes only the C compiler's code for now.

**Dynamic CPU** is the processor's first level (`x86-64-v1`, or `armv8.0-a` on AArch64), with **no run-time
dispatch**. The recompilers' x86 forms gated by AVX2 or AVX-512, and the C of the kit, are compiled for the floor.
Dispatch (a form behind CPUID, or a kit compiled per level and picked at start) is left out until a measurement
shows it makes the run better; see [Open questions](#open-questions).

grv's CPU back end (`src/isel/grvx64.lisp`, the software presenter's shaders) follows the level with no back end
per level: `src/isel/x86class.lisp` takes the class of vector forms the level runs at the lowest price a lane in
the level's cost model (AVX2's VEX.256 forms, eight lanes, from `x86-64-v3`; the legacy SSE forms, four lanes,
at `x86-64-v1` and `v2`; a VEX.128 class for AVX without AVX2), and maps the back end's forms to it. The integer
kinds' plans are proved by SAT on that class's forms at build time (`cmake/grvx64.lisp`); a float kind takes the
cheapest of its declared plans whose forms the class has, and a kind with none is answered by the driver (FMA
and F16C below `v3`; the per-lane shifts below `v3`; the 32-bit multiply at `v1`). `x86-64-v4` takes the AVX2
class with its own prices (AVX-512's EVEX forms and sixteen lanes are not read yet). `isel_grvx64` has a golden
per level where the call outs differ (`tests/golden/isel_grvx64.<level>.out`).

## GPU

**Vulkan** (`cmake/vklimits.cmake`, `cmake/vkdevice.cmake`, `src/isa/vk/limits.lisp`). `XSPE_VK_LIMITS`:

| Value | Family value | Lisp (the plans) | `vklimits.h` |
|---|---|---|---|
| `auto` (default) | native | tries `device` via `vulkaninfo`; falls back cleanly to `spec` if absent or failing, but stops when the build has a driver (`XSPE_VK_ICD`) and that gives no device | the device's constants, else the spec's |
| `device` | explicit | the device's values (strict: fails without `vulkaninfo`) | the device's constants |
| `spec` | `apple-m1` (or explicit) | the spec's requirement at `XSPE_VK_API` | the same constants |
| `profile` | `vk-1.3-desktop`, `vk-1.3-mobile` | the profile's requirement, or the spec's where it names none or is weaker | the same constants |
| `dynamic` | `dynamic` | the spec's requirement (a plan holds on any conforming device) | a struct filled at device creation, the same names reading it |

The profiles are Khronos's [VKPROF-BASE], copied unchanged into `src/isa/vk/profiles` (README there):
`vk-1.3-desktop` is `VP_KHR_roadmap_2022` (Vulkan 1.3.204), `vk-1.3-mobile` is `VP_ANDROID_15_minimums` on
`VP_ANDROID_baseline_2022` (Vulkan 1.3.273). A profile's alternatives take the first; its formats are not read (the
build keeps the spec's format table). `apple-m1` through Vulkan (MoltenVK) has no profile in the repo, so it takes
the spec's floor.

In a **dynamic** build, `vklimits.h` (`cmake/vkdynamic.cmake`) has:

* `KIT_VK_DYNAMIC 1`, and the constants as `KIT_VK_FLOOR_<NAME>`;
* `static struct kit_vk_rt_s kit_vk_rt`: one field per limit, `feature_<name>` per feature, `extension_<name>` per
  extension the code asks about; `KIT_VK_<LIMIT>`, `KIT_VK_FEATURE_<F>`, `KIT_VK_EXTENSION_<E>` read it;
* `kit_vk_rt_fill(pd, ext, n)`: `vkGetPhysicalDeviceFeatures2` and `Properties2`, with the Vulkan 1.1..1.4 structs
  the device's version has and the extension structs of the extensions it has, then every value against the
  floor. A device below the floor is refused, each shortfall named on stderr.

`tools/ctil/resolute/vulkan/present.c` calls the fill before it makes the device. The features it enables
(depth bounds, anisotropy, BC, mirror clamp, clip distance) are then the device's, and the paths of
`VK_EXT_custom_border_color` and `VK_KHR_shader_fma` are compiled in (where the build's Vulkan headers declare them,
below), each taken when the device has the extension and its features. In the description, three forms are the constant in a baked build and the run's answer in a
dynamic one:

```lisp
(vk-feature-rt sampler-anisotropy)              ; (= (host-vk-feature I) 1)
(vk-extension-rt "VK_EXT_custom_border_color")  ; (= (vk-on "...") 1)
(vk-limit-rt max-sampler-anisotropy)            ; (bits-f32 (host-vk-limit-f32 I 0))
```

Use them in run-time bodies only (in a macro's own code they are forms, not values); a path a dynamic build may
take must hold at the floor too. The sampler (`src/isa/vk/sampler.lisp`: anisotropy, its maximum, mirror clamp,
the custom border) uses them. `vk-limit`, `vk-feature` and `vk-extension` stay constants: the plans
(`src/isel/rsxvkpg.lisp`'s uniform alignment, `src/isel/pm4vkwg.lisp`'s shared memory) are made at build time for
the floor.

**Formats: the device's native format first, in every build.** A device build plans each guest texture format on the
formats its own device has, a native BC, ASTC, or ETC2/EAC format before the decode on the GPU, and checks nothing
at run time. Every build whose table is the spec's or a profile's — `spec`, a profile, and `dynamic` — compiles both
plans of each block-compressed guest format: the native one on an optional BC, ASTC LDR, or ETC2/EAC format, and the
decode. When the presenter opens, `present-pick-formats` (`src/present/frame.lisp`) asks the device for each optional
format it can use (sampled and a copy destination, and no driver table line or `--vk-off` turning it or its feature
off) and sets `*vk-format-on*`; `vk-format-of`, `vk-texture-channel` and the upload read it. The pick is said on
stderr only when `*present-format-verbose*` is not 0 ("sampled natively", or "decoded on the GPU"). A format turned
off is always said there (`present.c`: "off (--vk-off)", or the driver table line), and the first texture of a guest
format that takes the decode says on stdout that its blocks are decoded on the GPU. Checked on lavapipe and RADV with
the present tests' pinned `spec` and `dynamic` limits and with `VP_KHR_roadmap_2022`'s: DXT1, DXT3 and DXT5 are
sampled on `VK_FORMAT_BC1..3`, the same pixels as the decode.

**The Vulkan headers** (`cmake/vkexts.cmake`). An extension whose types a path of the Vulkan resolute needs is
tested in the source as `XSPE_VK_HAS_<VENDOR>_<NAME>` (`XSPE_VK_HAS_KHR_DYNAMIC_RENDERING_LOCAL_READ`). At
configure, each one the sources test is checked against the build's `vulkan/vulkan.h` (`XSPE_VULKAN_INCLUDE`): the
macro `VK_KHR_dynamic_rendering_local_read`, which the headers define for an extension they declare. The answers go
to `<build>/gen/vkexts.h`; with headers older than an extension (Vulkan-Headers before 1.3.276 have no
`VK_KHR_dynamic_rendering_local_read`) its paths are compiled out and the presenter takes the device as one without
it, as the device check (`vulkaninfo`, the run's extension list) would for a device that lacks it. Configure says
which extensions the headers lack, and warns when the build's device (`vulkaninfo`, a device build) has one of
them; the run says it once on stderr when its device has one (`present: warning: the device has ..., which this
build's Vulkan headers (VK_HEADER_VERSION N) lack ...`). `XSPE_VK_EXT_OFF` (`VK_KHR_shader_fma;...`) takes
extensions out as if the headers lacked them, a test of those paths; `run_vkexts_lack` builds the presenter with
such a `vkexts.h` and runs it on the build's GPU.

**Cost models.** A baseline takes the generic model of its API family (`src/isa/spirv/cost/generic`,
`docs/cost.md`, "The generic models"): `vkdesk` for `vk-1.3-desktop`, `vkmobile` for `vk-1.3-mobile`, `applegpu` for
`apple-m1`. A dynamic GPU takes `generic` (generic-gpu, the median of five cards of all kinds), as the family of
the run's GPU is not known.

**Metal.** A baseline or a dynamic GPU sets `XSPE_MTL_LIMITS=spec`, the tables of `XSPE_MTL_FAMILY` (apple7, the
M1's, by default) [MTLFST]; `apple-m1` also sets `XSPE_COST_AIR=apple-m5`, the only Apple GPU measured. Metal has
no dynamic form yet: the run does not ask the device.

## Window

`XSPE_WINDOW_MODEL` is the key for the window system's facts. The X11 probe (cmake/x11probe.cmake, docs/window.md "Build-time X11 facts") keys on it: `native`
probes the X server at configure time and bakes the answers (with no server named, the facts are dynamic and the
configure says so); `dynamic` asks at run time (`KIT_MODEL_WINDOW_DYNAMIC` in C). The Wayland probe
(cmake/wlprobe.cmake, docs/window.md "Build-time Wayland facts") keys on it too: `native` probes the compositor and
the kernel and gives the facts to the solver, which compiles only the ways of wayland_raw that it chooses;
`dynamic` compiles every way, and the run chooses at its connect. `XSPE_X11_PROBE` is read once as the family's value and leaves the cache.

## The other facts of a build

Every configure-time probe of `cmake/`, `tools/` and `CMakeLists.txt` (`execute_process`, `try_run`,
`vulkaninfo`, `sysctl`, CPUID):

| Probe | Fact | Family or reason |
|---|---|---|
| `cmake/hostcpu.cmake`, `cmake/hostcpu.c` (CPUID, XGETBV; `cc -march=native -###`) | the CPU's features and core | CPU |
| `CMakeLists.txt` `XSPE_NATIVE_CFLAGS` | `-march=native` | CPU |
| `cmake/vklimits.cmake`, `cmake/vkdevice.cmake` (`vulkaninfo --json`) | Vulkan limits, features, extensions, formats | GPU |
| `cmake/hostgpu.cmake`, `cmake/costauto.cmake` (from vkdevice's `vkgpu.cmake`) | the GPU's cost model | GPU |
| `cmake/mtllimits.cmake`, `cmake/mtldevice.cmake` (`mtldevice.m`) | Metal limits and family | GPU (no dynamic form yet) |
| `cmake/vkbans.cmake` (driver bans at configure time) | features, limits and formats a driver gets wrong | GPU: in a dynamic build there is no build driver; `vk_bans_apply()` reads the table for the run's driver, and `kit_vk_rt_bans()` (cmake/vkdynamic.cmake) then takes a banned feature out of `kit_vk_rt`, gives a banned limit the spec's requirement and a banned extension 0, as a device build does at configure time; a banned optional format is not picked |
| the X11 probe (branch x11) | the X server's answers | WINDOW |
| `CMakeLists.txt` `sysctl -n hw.physmem` | the building machine's memory | none: it sizes the build's own search workers, not the kit |
| `cmake/compilercheck.cmake` | the C compiler's known bugs | none: a fact of the build's tools |
| `cmake/commit.cmake` (git) | the commit | none: a fact of the source |
| `cmake/deps_cache.cmake`, `cmake/ffmpeg.cmake` (nasm), `cmake/ccache.cmake` | the build's tools | none: build tools |
| `tools/mtlgen` (`xcrun --show-sdk-*`) | the Apple SDK | none: the SDK the build compiles with, not the run's GPU |
| `cmake/kitcc-aot.cmake` (xcc) | an ahead-of-time image's C | none: the guest program, not the host |
| `XSPE_ANDROID_API` (branch android) | the Android API level | an OS baseline already (minSdk); a later `XSPE_OS_MODEL=dynamic` would be minSdk plus run-time `android_get_device_api_level()` checks. Not changed here |

Audio and input have no configure-time probe: their facts are already asked at run time.

## Cost when baked, cost when dynamic

**Baked builds cost nothing at run time, and do not change.** A native configure of nes on fbsd-srv (lavapipe as
GPU 1) has the cache values and the `gen/` files of main, plus `buildmodel.{h,lisp}`. `present.c` compiled with
the native `vklimits.h`, and with the spec-pinned one, is byte-identical to main's object.

**A dynamic build pays once, at device creation**, and a load where it asks: `present.c`'s object grows from 65563
to 96202 bytes of text (the fill and its tables); the generated C of `present_texgpu` has 13 run-time reads, each a
load from the struct where the baked build has a constant. The tests `present_gpu_dyn` and `present_texgpu_dyn`
(lavapipe) draw the pixels of the spec-pinned runs.

## Open questions

* **CPU dispatch.** A dynamic CPU now builds for the first level only. Two ways to use more where the run has it:
  (a) a form behind CPUID at each use, which costs a branch per use; (b) the kit compiled once per level and the
  level picked at start, which costs nothing per use and four compiles. Neither until a measurement shows the gain.
* **The CPU levels' cost models** are the worst of three cores per class (x86v2..x86v4, costgen). The GPU baselines
  use a weighted geometric mean. Making the CPU levels a mean of their cores too is a change to costgen and ucas's
  data.
* **Metal dynamic** and **mobile and Apple cost models** from more than one GPU each (vkmobile is the Mali-G715
  alone, applegpu the M5 alone; no Adreno model is measured).
