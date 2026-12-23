# SPDX-License-Identifier: GPL-3.0-or-later
# The Nintendo Switch (README.md): its CPU runs A64 and AArch32 (src/isa/arm as a guest,
# recompiled to x86-64 in hle and mle: the pair a64x86 below), its GPU's channels, engines and
# SM53 shaders live in src/isa/sm53, and the 3D engine's macro unit runs
# macros (src/isa/nvmme, before sm53, which uses it). Horizon's shared
# area (src/os/horizon: the loader, later the kernel and the services) comes
# first, XSPE_MACHINE_BASE, with its parameters (src/os/horizon/params.lisp, XSPE_HORIZON_PARAMS).
# the machine's short name, its maker and its kind, for the front ends (docs/machines.md, "The names")
set(XSPE_MACHINE_NAME "Nintendo Switch")
set(XSPE_MACHINE_MAKER "Nintendo")
set(XSPE_MACHINE_KIND home)
if(NOT DEFINED CACHE{XSPE_DEV_GPU_NVGPU_MODEL})
    set(XSPE_DEV_GPU_NVGPU_MODEL gm20b CACHE STRING "NVIDIA GPU model: src/dev/gpu/nvgpu/model/<model>.lisp (gm20b, ga10f)")
endif()
if(NOT DEFINED CACHE{XSPE_NVMME_MODEL})
    set(XSPE_NVMME_MODEL mme CACHE STRING "NVIDIA macro unit model: src/isa/nvmme/model/<model>.lisp (mme, mme2)")
endif()
if(NOT DEFINED CACHE{XSPE_NVSASS_MODEL})
    set(XSPE_NVSASS_MODEL sm53 CACHE STRING "NVIDIA SASS shader ISA model: src/isa/nvsass/model/<model>.lisp (sm53, sm75..sm121f)")
endif()
set(XSPE_GUESTS arm nvmme nvsass)
set(XSPE_ARM_MODES a32 a64)
set(XSPE_MACHINE_DEV_AREAS dev/gpu/nvgpu)
set(XSPE_MACHINE_GPUS vk dx12 mtl i915 amdgpu d3dkmt_nv nvrm sw adreno)
set(XSPE_MACHINE_AUTO_GPUS vk dx12 sw)
# the guest whose recompiler runs the CPU (cmake/switch.cmake): A64's, src/rec/a64<host>m.lisp, the program's
# EL0 code under Horizon (src/rec/a64x86.lisp); an instruction with no plan through its interpreter.
# -DXSPE_MACHINE_INTERP=ON or --interp interprets. Not in lle (below): the a57 model's exception levels, MMU
# and interrupts are not translated
set(XSPE_MACHINE_REC a64)
set(XSPE_MACHINE_OS horizon)
# the build fixes the machine's layout, and the list of the devices that can
# hotplug with the bound of each: *hotplug* in the Horizon parameters
# (src/os/horizon/params.lisp), now the controllers on the Npads (No1 to No8
# and Handheld), later USB. The kernel's event table is sized from the
# devices there too. Nothing else hotplugs.
# the modes (cmake/switch.cmake): lle runs the console's own software on the
# modelled T210 (Hekate, Atmosphère, then Horizon's kernel); mle runs a
# program on Horizon's kernel and SwIPC services as xspe answers them; hle adds
# the nn hooks of a game's SDK functions on those. hle stays the default.
set(XSPE_MACHINE_MODES hle mle lle)
# the main CPU's model, which a window's title names after the machine (cmake/switch.cmake): the Cortex-A57, whichever model of it the mode loads
set(XSPE_MACHINE_CPU a57)
# the network state's sockets (src/lib/net.lisp): bsd's descriptors of all sessions, 256
set(XSPE_MACHINE_NET_SOCKETS 256)
# the render-target cache capacity (src/core/gfx/state.lisp, src/core/gfx/rtcache.lisp): 512
set(XSPE_MACHINE_RT_TARGETS 512)
# mle and hle: the kernel's threads and their synchronization, on the thread
# machinery (src/os/horizon/kernel, with the SVC table only), IPC, the
# services and the file system: the binary boots the program on them
# (main.lisp)
# hle: the nn hooks (src/os/horizon/nn, which loads the NVN hooks of
# XSPE_NN_HOOK_AREAS, src/sys/nx/nvn, before its dispatch)
set(XSPE_MACHINE_AREAS os/horizon/kernel os/horizon/nn)
set(XSPE_MACHINE_SERVICE_AREAS os/horizon/kernel)
set(XSPE_MACHINE_HLE_AREAS os/horizon/nn)
set(XSPE_NN_HOOK_AREAS sys/nx/nvn)
# the kernel's threads on host threads, unless a run is --deterministic (src/core/sched)
set(XSPE_THREADS_HOST ON)
# lle: the hardware (the devices switch): the devices of src/dev the T210 has,
# its bus and board (sys/nx/soc); the BPMP, an ARM7TDMI (src/isa/a32 as a
# guest, the model arm7tdmi), every access of it through the T210's bus (the
# a32-bus switch, sys/nx/bpmp); the APE's audio DSP, a Cortex-A9 (the model
# a9sys, sys/nx/adsp), on the APE's bus. The T210's boot ROM is not run: a payload
# starts in IRAM as its RCM leaves one (the boot-direct switch,
# sys/nx/soc/boot.lisp)
set(XSPE_MACHINE_DEVICE_AREAS dev/dev dev/irq/gic dev/bus/i2c dev/bus/spi dev/io/serial dev/net/bt dev/io/gpio dev/video/fb dev/storage/blk dev/storage/sdcard dev/storage/sdhci dev/soc/tegra sys/nx/soc)
if(XSPE_MODE STREQUAL "lle")
    set(XSPE_MACHINE_REC)
    set(XSPE_A32_BUS ON)
    set(XSPE_BOOT_DIRECT ON)
    # the ADSP's model first: the code shared by the models outside an instruction (CP15, the exception entry,
    # src/isa/arm/a32/README.md) is the first's, and only the a9sys has CP15; the BPMP steps as ARM-STEP-OF arm7tdmi.
    # A build directory that cached the list before the ADSP (arm7tdmi alone) takes the new one
    if(DEFINED CACHE{XSPE_A32_MODELS} AND "$CACHE{XSPE_A32_MODELS}" STREQUAL "arm7tdmi")
        message(STATUS "XSPE_A32_MODELS: arm7tdmi -> a9sys;arm7tdmi (the APE's ADSP)")
        unset(XSPE_A32_MODELS CACHE)
    endif()
    if(NOT DEFINED CACHE{XSPE_A32_MODELS})
        set(XSPE_A32_MODELS a9sys arm7tdmi CACHE STRING "AArch32 CPU models: src/isa/arm/a32/model/<model>.lisp, a list (cmake/models.cmake)")
    endif()
    xspe_isa_old_model(a32 XSPE_A32_MODEL)
    if(NOT XSPE_A32_MODELS STREQUAL "a9sys;arm7tdmi")
        string(REPLACE ";" " " xspe_nx_models "${XSPE_A32_MODELS}")
        message(FATAL_ERROR "XSPE_A32_MODELS=${xspe_nx_models}: the Switch's lle needs a9sys (the ADSP) first and "
            "arm7tdmi (the BPMP) after it (-DXSPE_A32_MODELS=\"a9sys;arm7tdmi\")")
    endif()
    list(APPEND XSPE_MACHINE_DEVICE_AREAS sys/nx/ccplex sys/nx/adsp sys/nx/bpmp)
    # the CCPLEX's four Cortex-A57s privileged, EL0 to EL3 (src/isa/arm/a64, the model a57; mle and hle: el0)
    if(NOT DEFINED CACHE{XSPE_A64_MODEL})
        set(XSPE_A64_MODEL a57 CACHE STRING "AArch64 CPU model: src/isa/arm/a64/model/<model>.lisp (el0, a78c, a57)")
    endif()
else()
    # 32-bit Horizon programs (NPDM is64 = 0) run AArch32 EL0 on the Cortex-A57 in the low 32 bits of the wide space
    set(XSPE_A32_WIDE ON)
    # the least address space a program's regions fit in, in bits (cmake/guestspace.cmake; params.lisp holds it to the
    # regions). An lle build has none: its wide space is the board's physical memory
    set(XSPE_MACHINE_SPACE_LEAST 37)
endif()
# the binary only: the entry
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
# the calling convention its programs are compiled to (src/core/abi.lisp: the HLE's arguments, the stack's facts)
set(XSPE_MACHINE_ABI aapcs64)
