# SPDX-License-Identifier: GPL-3.0-or-later
# The Nintendo Switch 2 (README.md), "Ounce" in ScarletNX ([SCARLETNX]
# docs/platforms/nx/ounce.md). Its system is Horizon, as the Switch's: the
# shared area (src/os/horizon: the loader, the kernel, IPC, the services)
# comes first, XSPE_MACHINE_BASE, with this machine's parameters
# (params.lisp, XSPE_HORIZON_PARAMS).
#
# The CPU is a Cortex-A78C: the A64 model a78c (src/isa/arm/a64/model/a78c.lisp),
# the Cortex-A78C's instructions at EL0, in mle and hle. The Switch 2's GPU
# device is Ampere (GA10F, src/dev/gpu/nvgpu/model/ga10f.lisp), its macro unit
# is Turing's (src/isa/nvmme, model mme2), and its shaders are SM86
# (src/isa/nvsass, model sm86). -DXSPE_DEV_GPU_NVGPU_MODEL=gm20b switches to
# GM20B on MME + SM53.
# the machine's short name, its maker and its kind, for the front ends (docs/machines.md, "The names")
set(XSPE_MACHINE_NAME "Nintendo Switch 2")
set(XSPE_MACHINE_MAKER "Nintendo")
set(XSPE_MACHINE_KIND home)
if(NOT DEFINED CACHE{XSPE_DEV_GPU_NVGPU_MODEL})
    if(DEFINED CACHE{XSPE_SM53_MODEL})
        set(XSPE_DEV_GPU_NVGPU_MODEL $CACHE{XSPE_SM53_MODEL} CACHE STRING "NVIDIA GPU model: src/dev/gpu/nvgpu/model/<model>.lisp (gm20b, ga10f)")
    elseif(DEFINED CACHE{XSPE_MAXWELL_MODEL})
        set(XSPE_DEV_GPU_NVGPU_MODEL $CACHE{XSPE_MAXWELL_MODEL} CACHE STRING "NVIDIA GPU model: src/dev/gpu/nvgpu/model/<model>.lisp (gm20b, ga10f)")
    else()
        set(XSPE_DEV_GPU_NVGPU_MODEL ga10f CACHE STRING "NVIDIA GPU model: src/dev/gpu/nvgpu/model/<model>.lisp (gm20b, ga10f)")
    endif()
endif()
if(NOT DEFINED CACHE{XSPE_SM53_MODEL})
    set(XSPE_SM53_MODEL ${XSPE_DEV_GPU_NVGPU_MODEL} CACHE STRING "SM53/Maxwell GPU model: src/dev/gpu/nvgpu/model/<model>.lisp (gm20b, ga10f)")
endif()
set(XSPE_MACHINE_DEV_AREAS dev/gpu/nvgpu)
# the GA10F has no fine GMMU description yet (src/dev/gpu/nvgpu/mmu.lisp): default gmmu=sparse so
# -DXSPE_MACHINE=ounce -DXSPE_MODE=mle builds out of the box; only an explicit -DXSPE_PT_FORMS=gmmu=fine is refused
if(XSPE_DEV_GPU_NVGPU_MODEL STREQUAL "ga10f" AND NOT DEFINED CACHE{XSPE_PT_FORMS})
    set(XSPE_PT_FORMS gmmu=sparse CACHE STRING "the page tables whose form is not pt-sparse's: name=fine|sparse;... (src/core/pt.lisp)")
endif()
if(XSPE_DEV_GPU_NVGPU_MODEL STREQUAL "gm20b")
    if(NOT DEFINED CACHE{XSPE_NVMME_MODEL})
        set(XSPE_NVMME_MODEL mme CACHE STRING "NVIDIA macro unit model: src/isa/nvmme/model/<model>.lisp (mme, mme2)")
    endif()
    if(NOT DEFINED CACHE{XSPE_NVSASS_MODEL})
        set(XSPE_NVSASS_MODEL sm53 CACHE STRING "NVIDIA SASS shader ISA model: src/isa/nvsass/model/<model>.lisp (sm53, sm75..sm121f)")
    endif()
    set(XSPE_GUESTS arm nvmme nvsass)
    set(XSPE_ARM_MODES a64)
else()
    if(NOT DEFINED CACHE{XSPE_NVMME_MODEL})
        set(XSPE_NVMME_MODEL mme2 CACHE STRING "NVIDIA macro unit model: src/isa/nvmme/model/<model>.lisp (mme, mme2)")
    endif()
    if(NOT DEFINED CACHE{XSPE_NVSASS_MODEL})
        set(XSPE_NVSASS_MODEL sm86 CACHE STRING "NVIDIA SASS shader ISA model: src/isa/nvsass/model/<model>.lisp (sm53, sm86, sm89)")
    endif()
    set(XSPE_GUESTS arm nvmme nvsass)
    set(XSPE_ARM_MODES a64)
endif()
set(XSPE_MACHINE_GPUS vk dx12)
# the guest whose recompiler runs the CPU (cmake/switch.cmake): A64's, as on the Switch (src/sys/nx/machine.cmake,
# src/rec/a64x86.lisp); -DXSPE_MACHINE_INTERP=ON or --interp interprets
set(XSPE_MACHINE_REC a64)
# the CPU's model (src/isa/arm/a64/model/a78c.lisp): the Cortex-A78C's
# instructions at EL0, unless the user's -DXSPE_A64_MODEL says otherwise
if(NOT DEFINED CACHE{XSPE_A64_MODEL})
    set(XSPE_A64_MODEL a78c CACHE STRING "AArch64 CPU model: src/isa/arm/a64/model/<model>.lisp (el0, a78c, a57)")
endif()
set(XSPE_MACHINE_OS horizon)
set(XSPE_HORIZON_PARAMS ${CMAKE_CURRENT_LIST_DIR}/params.lisp)
# the least address space a program's regions fit in, in bits (cmake/guestspace.cmake): one more than the Switch's, for
# the alias region twice as large
set(XSPE_MACHINE_SPACE_LEAST 38)
# the modes (cmake/switch.cmake): mle runs a program on Horizon's kernel and
# SwIPC services as xspe answers them; hle adds the nn hooks of a game's SDK
# functions on those. hle stays the default. No lle: xspe has no description
# of the T239 and no boot chain to run on it.
set(XSPE_MACHINE_MODES hle mle)
# the main CPU's model, which a window's title names after the machine
# (cmake/switch.cmake): the Cortex-A78C (above)
set(XSPE_MACHINE_CPU a78c)
# the network state's sockets (src/lib/net.lisp): bsd's descriptors of all sessions, 256
set(XSPE_MACHINE_NET_SOCKETS 256)
# the render-target cache capacity (src/core/gfx/state.lisp, src/core/gfx/rtcache.lisp): 512
set(XSPE_MACHINE_RT_TARGETS 512)
# the system counter (CNTFRQ_EL0 and CNTPCT_EL0, src/isa/a64/sys.lisp): 31.25
# MHz. The SDK's nn::os::GetSystemTickFrequency returns 31,250,000 as a
# constant and never reads CNTFRQ_EL0 ([SCARLETNX] docs/platforms/nx/
# ounce.md, src/nx/runtime/clock.c, clock_rate). That CNTFRQ_EL0 reads the
# same on the console is a GUESS: no source says what it holds
set(XSPE_A64_CNTFRQ 31250000)
# the PAC keys that Horizon gives a program (src/isa/a64/pauth.lisp, cmake/switch.cmake): Horizon is EL1, so in
# mle and hle xspe is the system that sets APIAKeyHi_EL1 .. APGAKeyLo_EL1 and SCTLR_EL1's EnIA .. EnDB before the
# program runs. No source says which values Horizon on the Switch 2 sets, so they are a parameter of the user's,
# empty by default: no keys, PAuth as ScarletNX runs it (Maty's answer (a) to Q4). Keys stay on this machine, as
# every key does (CLAUDE.md)
set(XSPE_A64_PAC_KEYS "" CACHE STRING
    "PAC keys Horizon gives: APIAKeyHi_EL1 APIAKeyLo_EL1 .. APGAKeyHi_EL1 APGAKeyLo_EL1, ten in hex; empty: none")
set(XSPE_A64_PAC_ENABLE "" CACHE STRING "SCTLR_EL1's PAC enable bits Horizon sets: of EnIA EnIB EnDA EnDB")
# the kernel, IPC, the services and the file system (src/os/horizon/kernel)
# in mle and hle; the nn hooks (src/os/horizon/nn, which loads the NVN hooks
# of XSPE_NN_HOOK_AREAS, src/sys/nx/nvn, before its dispatch) on them in hle
set(XSPE_MACHINE_AREAS os/horizon/kernel os/horizon/nn)
set(XSPE_MACHINE_SERVICE_AREAS os/horizon/kernel)
set(XSPE_MACHINE_HLE_AREAS os/horizon/nn)
set(XSPE_NN_HOOK_AREAS sys/nx/nvn)
# the kernel's threads on host threads, unless a run is --deterministic (src/core/sched)
set(XSPE_THREADS_HOST ON)
# the binary only: the entry
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
# the calling convention its programs are compiled to (src/core/abi.lisp: the HLE's arguments, the stack's facts)
set(XSPE_MACHINE_ABI aapcs64)
