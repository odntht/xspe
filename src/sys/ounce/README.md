<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/ounce: the Nintendo Switch 2

`XSPE_MACHINE=ounce`. Packages `SYS.OUNCE` (the machine) and
`SYS.OUNCE.MAIN` (the binary's entry), on Horizon's shared area
(`OS.HORIZON`, src/os/horizon/README.md), which the build loads first
(`XSPE_MACHINE_BASE`) with this machine's parameters (`params.lisp`,
`XSPE_HORIZON_PARAMS`), as the PS5 loads `src/os/orbis` with its own
(`XSPE_ORBIS_PARAMS`). "Ounce" is the name of the Switch 2 in ScarletNX
([SCARLETNX] `docs/platforms/nx/ounce.md`), the reference for each of its
facts here (docs/refs.md).

The Switch 2 machine (`ounce`) runs Horizon's loader and system
parameters (`params.lisp`: regions, GetInfo values, 31.25 MHz counter),
the Cortex-A78C CPU model (`a78c`, below), the GA10F/MME2 GPU and
Switch presenter (`gpudraw.lisp` with `gpuvk-prog.lisp` / `gpupresent.lisp`), and the NVN HLE hooks
(`src/sys/nx/nvn` in `hle`). A Switch 2 program loads and runs on Horizon's
kernel as a Switch program does on `nx`.

```sh
cmake -S . -B build-ounce -G Ninja -DXSPE_MACHINE=ounce && cmake --build build-ounce
build-ounce/kit.ounce.a78c.hle --headless --no-gpu game/exefs
build-ounce/kit.ounce.a78c.hle --headless --no-gpu game.nsp
```

A game's NSP or XCI is read in place, with the user's keys, as on `nx`
(src/sys/nx/README.md; src/os/horizon/loader/dump.lisp).

A host that cannot give the console's 512 GiB of address space, or an
Android build, gets 38 bits (256 GiB): one more than the Switch's least,
for the larger alias region (docs/android.md, "A console with 512 GiB of
addresses").

| File | What |
|---|---|
| `machine.cmake`, `files.cmake` | the guests, the CPU model, `XSPE_MACHINE_GPUS` (`vk`, `dx12`), `XSPE_NN_HOOK_AREAS` (`sys/nx/nvn`), and the areas; Horizon's area first (`XSPE_MACHINE_BASE os/horizon`) with this machine's `params.lisp` (`XSPE_HORIZON_PARAMS`), then `../nx/gpudraw.lisp` and `../nx/gpuvk-prog.lisp` (or `../nx/gpupresent.lisp` when `-DXSPE_GPU=dx12`) |
| `params.lisp` | the Switch 2's constants of the shared area (in `OS.HORIZON`): the ACID's magic at 0x300 and the Switch's at 0x200 refused, an NRR's fields 0x180 bytes further on, the regions and the application pool that GetInfo gives; the other values are the Switch's for now |
| `package.lisp` | `SYS.OUNCE` and its exports |
| `main.lisp` | the binary's entry, from `src/sys/nx/main.lisp` with no lle mode: an NRO, an NSP or XCI, or an ExeFS loaded, then run on the kernel, reporting presented frames (`*VI-SHOWN*`) and `--log 4` NVN lookups (`nvn-lookups-say`) |

## The machine

The modes (`XSPE_MODE`, docs/design.md "HLE, MLE and LLE"):

| Mode | What runs | Areas |
|---|---|---|
| `mle` | a program (a game or homebrew) on Horizon's kernel and SwIPC services as xspe answers them | the `services` switch: src/os/horizon/kernel |
| `hle` (the default) | as mle, with the nn hooks of the game's SDK functions (including `sys/nx/nvn`), commercial games only | the `services` and `hle` switches: src/os/horizon/nn (`XSPE_NN_HOOK_AREAS sys/nx/nvn`) after the kernel |

There is no `lle` mode: xspe has no description of the T239 and no boot
chain to run on it.

**The CPU is the Cortex-A78C:** the mle and hle builds load the A64 model
`a78c` (src/isa/a64/model/a78c.lisp), and `a78c` is the CPU's name in a
window's title. It has the A78C's instructions at EL0 and no more: LSE, RDM,
DotProd, FlagM, ESB, the ordered accesses after ARMv8.0 and pointer
authentication with the keys disabled, as ScarletNX runs them; FP16 comes in
the next step. A Switch build loads `el0`, the Cortex-A57's instructions, so
that each build gives UNDEF where its console does (`a64_undef_a78c`,
`a64_undef_el0`).

**The GPU's guests and presenter:**
`nvmme` (`mme2`, the Turing macro unit, which the model `ga10f` names; `mme`
with `-DXSPE_DEV_GPU_NVGPU_MODEL=gm20b`), `dev/gpu/nvgpu` (standalone NVIDIA GPU device core),
and `nvsass` (`sm86`). `machine.cmake` declares
`XSPE_MACHINE_GPUS` (`vk` `dx12`) and `XSPE_NN_HOOK_AREAS sys/nx/nvn`, and
`files.cmake` loads `../nx/gpuwb.lisp` with `../nx/gpudraw.lisp` and `../nx/gpuvk-prog.lisp` (or with
`../nx/gpupresent.lisp` when `-DXSPE_GPU=dx12`) so GPU channels and NVN calls drive presentation and
count frames via `*VI-SHOWN*`. The Switch 2 has an Ampere GPU (GA10F)
with SM86 shaders and Turing's macro unit ([SCARLETNX]). `src/isel/guest-sm86.lisp`
and `src/sys/ounce/gpuvk-sm86.lisp` lower SM86 shaders onto SPIR-V through `dev/gpu/nvgpu`
without loading SM53.

## The NPDM: which machine a program is for

A Switch 2 ACID has a signature and a key of 0x180 bytes each, where a
Switch ACID's are 0x100 bytes, so its magic "ACID" is at 0x300 of the
ACID, not at 0x200 ([SCARLETNX] `src/nx/loader/ounce.h`; [SWITCHBREW]
"NPDM"). The offset is a parameter (`+acid-magic+`), not a run-time
test: the `ounce` build reads the magic at 0x300 and refuses a Switch
NPDM by name, and the `nx` build reads it at 0x200 and refuses a Switch 2
NPDM by name (src/os/horizon/loader/npdm.lisp):

```
npdm: refused: the NPDM is a Switch program's (its ACID's magic at 0x200): XSPE_MACHINE=nx runs it
run: exefs did not boot: -7, a valid file this loader cannot handle yet
```

An NPDM with no ACID tells no machine, and each build reads it as its own.
An NRO has no NPDM, so each build loads it.

An NRR has its fields 0x180 bytes further on than a Switch NRR, for the
same reason ([SCARLETNX] `src/nx/hle/services/ldr.c`): `+nrr-header-size+`
and `+nrr-size-at+` in `params.lisp`. ldr:ro reads it, and does not check the
program id mask and pattern of its certification (`+nrr-pattern-check+` 0):
no source gives the layout of that certification.

## The system's parameters

What GetInfo gives a Switch 2 program ([SCARLETNX]
`docs/platforms/nx/ounce.md`, `src/nx/memory/mem.c`,
`src/nx/hle/svc/svc_mem.c`), in `params.lisp`:

| GetInfo | Switch | Switch 2 |
|---|---|---|
| 2, 3: the alias region | 64 GiB at 0x100000000 | 128 GiB at 0x100000000 |
| 4, 5: the heap region | 8 GiB at 0x1100000000 | 12 GiB at 0x2100000000 |
| 14, 15: the stack region | 2 GiB at 0x1300000000 | 2 GiB at 0x2400000000 |
| 6: the total memory (the application pool) | 3285 MiB | 9152 MiB |
| 12, 13: the ASLR region | 0x8000000 to 512 GiB | the same |

The system counter counts at 31.25 MHz, and CNTFRQ_EL0 reads the same:
the SDK's `nn::os::GetSystemTickFrequency` returns 31,250,000 as a
constant ([SCARLETNX] `src/nx/runtime/clock.c`). The A64 ISA reads it,
which loads before this area, so it is the build model's
(`XSPE_A64_CNTFRQ` in `machine.cmake`), not a constant of `params.lisp`.
What CNTFRQ_EL0 holds on the console is not known (GUESS).

The PAC keys. Horizon is EL1, so in mle and hle this machine is the system
that sets APIAKeyHi_EL1 .. APGAKeyLo_EL1 and SCTLR_EL1's EnIA .. EnDB
before a program runs. No source says which values Horizon on the Switch
2 sets, so they are the user's parameter: `-DXSPE_A64_PAC_KEYS="hi;lo;..."`
(ten values in hex, APIAKey to APGAKey, Hi then Lo) and
`-DXSPE_A64_PAC_ENABLE="EnIA;EnIB;EnDA;EnDB"` (`machine.cmake`). They are
constants of the build, which src/isa/a64/pauth.lisp folds. Empty (the
default): no keys, and PAuth runs as ScarletNX runs it (the pointer kept).
Keys stay on this machine.

The shared kernel's messages start with `nx:` in this build too
(src/os/horizon/kernel/boot.lisp).

## The GPU model and nvdrv

`machine.cmake` sets the GPU model `ga10f` (`XSPE_DEV_GPU_NVGPU_MODEL`,
src/dev/gpu/nvgpu/model/ga10f.lisp; question 5 of the plan, answer a): the
`dev/gpu/nvgpu` device of this build has the Ampere's class tables (AMPERE_B,
AMPERE_COMPUTE_B, AMPERE_DMA_COPY_B, the GPFIFO class 0xC76F) and the
launch descriptor QMD 3.0, from NVIDIA's headers ([OPENGPUDOC]). In
Vulkan builds (`src/sys/ounce/gpuvk-sm86.lisp`), draws route `gpuvk.lisp`'s
shader translation step to SM86 -> SPIR-V (`isel:sm86spv`, instantiated from
`src/isel/guest-sm86.lisp`) by reading 32-word SPH v4 headers and 128-bit
SM86 instructions and emitting modules through the presenter while
reusing `gpudraw.lisp`'s clears, targets, constant data blocks, and
unit/bindless binding; the 3D engine's
macros run on the Turing macro unit (src/isa/nvmme model `mme2`, with its data RAM and
the MME DMA methods: src/dev/gpu/nvgpu/macro-mme2.lisp). With the model, nvdrv answers as ScarletNX's
does for the Switch 2 ([SCARLETNX] `src/nx/hle/services/nvdrv.c`): the
characteristics of 0xD0 bytes (the request 0xC0E04705), six TPCs, twelve
SMs, the engine info, `/dev/nvhost-tsg-gpu` and its binds, and the GPU
addresses below the end of the guest's space free for a map at a fixed
offset (the allocator's own start past it). The test is
`horizon_nvdrv_ounce` (tests/os/horizon), in every build.

## Tests

`tests/sys/ounce`: `ounce_load` (in every build) loads the NRO and the
ExeFS of `tests/os/horizon` with this machine's parameters, the ExeFS
with a Switch 2 NPDM (`nxpack npdm2`, its ACID's magic at 0x300), checks
the module table, runs each program in the A64
interpreter to its `svc #0x7`, and checks that the Switch's NPDM is
refused. In a build of this machine, `kit_ounce_nro`, `kit_ounce_exefs`,
`kit_ounce_nortld`, and `kit_ounce_zbic` run them in the binary to their exit (`ounce_nortld`
runs the no-`rtld` bootstrap test in every build, `ounce_zbic` the ZBIC-compressed NSO test), and `kit_ounce_nx_refused` checks
the refusal of the Switch's ExeFS by name; a build of `nx` has
`kit_nx_ounce_refused` for the other way (tests/os/horizon).
`ounce_getinfo` (in every build) checks GetInfo's answers with this
machine's parameters against ScarletNX's values (`info.lisp`;
`horizon_getinfo` has the Switch's), and `ounce_counter` and
`lower_ounce_counter` read CNTFRQ_EL0 and the counter with the build model
of this machine (`ouncebuild.lisp`), evaluated and lowered; `ounce_sm86vk`
drives Switch 2 clears and draws (`ga10f`, `mme2`, SM86 shaders,
SPH v4 dual vertex programs, bindless textures, and refusals) through
`src/sys/ounce/gpuvk-sm86.lisp` on the reference Vulkan device.

## Plan

The Switch 2's plan, after this step: LSE (done: src/isa/a64/lse.lisp),
the A78C's EL0 model and its features (done: the a78c model), nvdrv and
the Ampere GPU model (done: `ga10f`), the Turing macros (done:
src/isa/nvmme), GPU presenter and NVN hooks wiring (done: `gpudraw.lisp` /
`gpupresent.lisp` and `XSPE_NN_HOOK_AREAS sys/nx/nvn`), FP16 (done: `a78c.lisp`),
SM86 to SPIR-V core and `ounce` draw wiring (done: `src/isel/guest-sm86.lisp` and
`src/sys/ounce/gpuvk-sm86.lisp`, expanded with Wave 4 FP16x2 `HADD2`/`HADD2.F32`/`HFMA2.MMA`/`F2F-IR`,
Wave 5 `F2IP`/`PSETP`/`BMOV`/`LEPC`/non-RZ `SHF` verification and watchdog stall diagnostics,
and Wave 6 non-MMA `HFMA2`/`F2I64`/`I2F64`/`S2R`/`S2UR` (`SRZ`) and `machine-peek` `--peek`
support; retail Switch 2 hardware capture `UNVERIFIED`), the T239's fine GMMU, the Switch 2's remaining
services, and any NVN2 extensions.

## The command line

`kit [options] IMAGE`. The options and settings of every machine, what the
command line refuses and what a run says first are in
[docs/run.md](../../../docs/run.md#options-of-every-machine). This page has
the machine's own.

<!-- modes -->
Modes: `hle`, `mle` (the first is the default; `-DXSPE_MODE`).

<!-- options -->
| Option | Default | |
|---|---|---|
| `--keys FILE` | ScarletNX's prod.keys | the keys of a dump's NCAs (`name = hex`, as Lockpick_RCM writes prod.keys), read in place; without it, prod.keys in ScarletNX's data folder (`$XDG_DATA_HOME/scarletnx`, else `~/.local/share/scarletnx`), else in `~/.switch` |
| `--title-keys FILE` | title.keys found as prod.keys is | lines `<rights ID> = <title key>`, for an NCA whose ticket the dump lacks |
| `--update FILE` | the update the dump holds, if any | an update's NSP or XCI, laid over IMAGE's game |
| `--mod DIR` | none | a mod folder (`exefs/`, `romfs/`) laid over the game's ExeFS and extracted RomFS; repeatable, later wins |
| `--mods-dir DIR` | none | a parent folder of mod subdirectories (ScarletNX `mods/` layout), applied in sorted order |
| `--save DIR` | `/nx/save` | save data root directory |
| `--tv-resolution R` | 1080 | the picture am tells the game the TV in the dock shows: `1080` (1920x1080) or `2160` (3840x2160); in the handheld mode, 1280x720 |
| `--hook-verify` | off | only in an `hle` build: each call of a hook that says what it may touch (`:effects`: the C library's) runs the program's own code too, and the two are compared (src/os/horizon/nn/README.md, "The judge"). The threads run on the deterministic scheduler. The end of the run says how many calls agreed |
| `--ldn-addr WHERE` | iface | the address of local play (ldn) on `--net lan` and `host`: `iface`, the host's interface's (127.0.0.N when it has none); `loop`, 127.0.0.N with the first N that no other console on this host has, as the Switch's ([its page](../nx/README.md#the-command-line)) |

