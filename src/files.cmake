# SPDX-License-Identifier: GPL-3.0-or-later
# The kit's files in load order, for one build: a machine (its guest ISAs
# and its system), a CPU host and a GPU host (docs/design.md, "Guests,
# hosts and machines"). Each area lists its own files in <area>/files.cmake
# (appending to XSPE_LISP); core comes first.
set(XSPE_MACHINE ps3 CACHE STRING "the machine: src/sys/<machine> or src/sys/<family>/<board>")
include(${PROJECT_SOURCE_DIR}/cmake/hostdefault.cmake)
xspe_default_host(xspe_default_cpu_host "${CMAKE_SYSTEM_PROCESSOR}")
# an Android build's CPU host is its ABI's (cmake/androidapi.cmake; arm64-v8a, the default ABI, is a64)
if(XSPE_PLATFORM STREQUAL "android")
    include(${CMAKE_CURRENT_LIST_DIR}/../cmake/androidapi.cmake)
    if(XSPE_ANDROID_ABI)
        xspe_android_host("${XSPE_ANDROID_ABI}" xspe_default_cpu_host)
    else()
        set(xspe_default_cpu_host a64)
    endif()
elseif(XSPE_PLATFORM STREQUAL "lv2")
    set(xspe_default_cpu_host ppc) # the PS3's PPU
endif()
set(XSPE_HOST ${xspe_default_cpu_host} CACHE STRING "the CPU host ISA: src/isa/<host>")
# the CPU hosts: the ISAs with a cpuhost.cmake, their facts (cmake/hostdefault.cmake)
xspe_cpu_hosts(xspe_cpu_hosts)
set_property(CACHE XSPE_HOST PROPERTY STRINGS ${xspe_cpu_hosts})
set(XSPE_GPU auto CACHE STRING "the GPU host: auto (raw GPUs first on native builds, widest API on non-native/CI, falling back to sw), vk (Vulkan + SPIR-V), mtl (Metal 4 + AIR), vk-cuda (Vulkan + SPIR-V + CUDA), cuda (CUDA standalone, emulated ROPs), vk-cuda-rop (Vulkan + CUDA only, emulated ROPs), vk-rocm (Vulkan + SPIR-V + ROCm: RDNA code objects for compute, Vulkan's ROPs), rocm (ROCm standalone, emulated ROPs), d3dkmt_nv (Windows NVIDIA WDDM D3DKMT + nvlddmkm.sys), nvrm (Linux NVIDIA RM /dev/nvidia*: raw compute, the pictures drawn by the CPU's software rasterizer), voodoo (a 3dfx Voodoo), sgx (the Vita's SGX: SceGxm and USSE), pica (the 3DS's PICA200), dx12 (Direct3D 12 + DXIL), i915 (an Intel GPU through the freebsd-drm host: src/isa/i915/drm.lisp), amdgpu (an AMD GPU through Linux's amdgpu driver, no Mesa, libdrm or ROCm: src/isa/rdna/kmd.lisp), sw (the CPU: the software rasterizer, src/present/swraster.lisp), dx8 (Direct3D 8 on Windows: its fixed-function calls planned, src/hostisa/d3d8), adreno or agx")
set_property(CACHE XSPE_GPU PROPERTY STRINGS auto vk mtl vk-cuda cuda vk-cuda-rop vk-rocm rocm d3dkmt_nv nvrm voodoo sgx pica dx12 i915 amdgpu sw dx8 adreno agx)
if(XSPE_GPU STREQUAL "auto")
    # fallback resolution when src/files.cmake is included standalone without cmake/gpuslots.cmake
    include(${CMAKE_CURRENT_LIST_DIR}/../cmake/gpudefault.cmake)
    set(xspe_f_plat unix)
    if(DEFINED XSPE_PLATFORM AND NOT XSPE_PLATFORM STREQUAL "")
        set(xspe_f_plat "${XSPE_PLATFORM}")
    endif()
    set(xspe_f_model native)
    if(DEFINED XSPE_GPU_MODEL AND NOT XSPE_GPU_MODEL STREQUAL "")
        set(xspe_f_model "${XSPE_GPU_MODEL}")
    endif()
    set(xspe_f_kgsl /dev/kgsl-3d0)
    if(xspe_f_plat STREQUAL "android" AND DEFINED CACHE{XSPE_ADRENO_MODEL} AND NOT "$CACHE{XSPE_ADRENO_MODEL}" STREQUAL "")
        set(xspe_f_kgsl "XSPE_ADRENO_MODEL=$CACHE{XSPE_ADRENO_MODEL}") # the phone's Adreno (cmake/gpudefault.cmake)
    endif()
    xspe_default_gpu(XSPE_GPU xspe_f_gpu_why "${xspe_f_plat}" "${CMAKE_SYSTEM_NAME}" "${xspe_f_model}"
        /sys/bus/pci/devices "${xspe_f_kgsl}" ON "${APPLE}" "${WIN32}" "" "" "${CMAKE_CURRENT_LIST_DIR}/..")
endif()
set(XSPE_OS_DIR ${CMAKE_CURRENT_LIST_DIR}/os)
include(${CMAKE_CURRENT_LIST_DIR}/../cmake/machine.cmake)
xspe_resolve_machine(${CMAKE_CURRENT_LIST_DIR}/sys "${XSPE_MACHINE}")
set(xspe_host_isa ${XSPE_HOST})
if(DEFINED XSPE_CPU_HOST_ISA_${XSPE_HOST})
    set(xspe_host_isa ${XSPE_CPU_HOST_ISA_${XSPE_HOST}})
endif()
if(NOT EXISTS ${CMAKE_CURRENT_LIST_DIR}/isa/${xspe_host_isa}/files.cmake)
    message(FATAL_ERROR "XSPE_HOST=${XSPE_HOST}: no src/isa/${xspe_host_isa}")
endif()
# the GPU host's ISAs: Vulkan with its shaders' SPIR-V, Metal 4 with AIR, or the Voodoo (src/isa/voodoo), on which the
# presenter plans its operations with the CPU host as an assist (src/present/README.md, "On a Voodoo")
if(XSPE_GPU STREQUAL "vk")
    set(XSPE_GPU_ISAS spirv vk)
elseif(XSPE_GPU STREQUAL "mtl")
    set(XSPE_GPU_ISAS air mtl)
elseif(XSPE_GPU STREQUAL "vk-cuda")
    # compound GPU host: Vulkan (hardware ROPs) + SPIR-V + CUDA
    set(XSPE_GPU_ISAS spirv vk cuda)
elseif(XSPE_GPU STREQUAL "cuda")
    # compound GPU host: CUDA standalone (compute shaders + emulated ROPs)
    set(XSPE_GPU_ISAS cuda)
elseif(XSPE_GPU STREQUAL "vk-cuda-rop")
    # compound GPU host: Vulkan (presentation/surfaces) + CUDA only (emulated ROPs)
    set(XSPE_GPU_ISAS vk cuda)
elseif(XSPE_GPU STREQUAL "vk-rocm")
    # compound GPU host: Vulkan (hardware ROPs, presentation) + SPIR-V + RDNA through ROCm (src/isa/rdna/rop.lisp)
    set(XSPE_GPU_ISAS spirv vk rdna)
    message(STATUS "XSPE_GPU=vk-rocm: the pixel output on Vulkan's hardware ROPs, as the build has Vulkan; ROCm for the shaders' arithmetic and the compute dispatches")
elseif(XSPE_GPU STREQUAL "rocm")
    # compound GPU host: ROCm standalone (RDNA compute, emulated ROPs)
    set(XSPE_GPU_ISAS rdna)
    message(STATUS "XSPE_GPU=rocm: the pixel output in compute with emulated ROPs, as the build has no Vulkan; ROCm for everything")
elseif(XSPE_GPU STREQUAL "voodoo")
    set(XSPE_GPU_ISAS voodoo)
elseif(XSPE_GPU STREQUAL "sgx")
    # the SGX543MP4+: its shaders' ISA, the USSE, and SceGxm's commands (src/isa/usse, src/isa/gxm)
    set(XSPE_GPU_ISAS usse gxm)
elseif(XSPE_GPU STREQUAL "pica")
    set(XSPE_GPU_ISAS pica)
elseif(XSPE_GPU STREQUAL "dx12")
    set(XSPE_GPU_ISAS spirv dx12 dxil)
elseif(XSPE_GPU STREQUAL "d3dkmt_nv")
    # direct proprietary NVIDIA Windows kernel path (D3DKMT + nvlddmkm.sys escapes:
    # src/hostisa/d3dkmt/{wddm,nv}.lisp, tools/ctil/resolute/{d3dkmt,d3dkmt_nv}; covers sm53, sm86, sm89+)
    set(XSPE_GPU_ISAS "")
elseif(XSPE_GPU STREQUAL "nvrm")
    # direct Linux NVIDIA RM kernel path (/dev/nvidiactl + /dev/nvidia*:
    # src/hostisa/nvrm/, tools/ctil/resolute/nvrm; covers sm86 and sm89)
    set(XSPE_GPU_ISAS "")
elseif(XSPE_GPU STREQUAL "i915")
    # an Intel GPU through its kernel driver, no Mesa (src/isa/i915: genxml's commands, the freebsd-drm host)
    set(XSPE_GPU_ISAS i915)
elseif(XSPE_GPU STREQUAL "amdgpu")
    # an AMD GPU's render node through Linux's amdgpu driver, no Mesa, libdrm or ROCm (src/isa/rdna: kmd.lisp's
    # steps, pm4.lisp's packets, RDNA code of our own)
    set(XSPE_GPU_ISAS rdna)
elseif(XSPE_GPU STREQUAL "dx8")
    # Direct3D 8 (a Windows 98 machine's DirectX 8.1): no GPU ISA, its fixed-function device calls a host API
    # (src/hostisa/d3d8, the shared planner)
    if(NOT XSPE_PLATFORM STREQUAL "win32")
        message(FATAL_ERROR "XSPE_GPU=dx8 requires XSPE_PLATFORM=win32 (Direct3D 8: tools/ctil/resolute/dx8)")
    endif()
    set(XSPE_GPU_ISAS "")
elseif(XSPE_GPU STREQUAL "sw")
    # the CPU as the GPU host: no GPU ISA, the machine's programs on core's shading machine
    set(XSPE_GPU_ISAS "")
elseif(XSPE_GPU STREQUAL "adreno")
    # a Qualcomm Adreno through KGSL, no Vulkan (src/isa/adreno): the software rasterizer's pictures shown by the
    # 2D engine into the window's scanout buffers (src/present/a8hosts.lisp)
    set(XSPE_GPU_ISAS adreno)
elseif(XSPE_GPU STREQUAL "agx")
    # an Apple GPU through Linux's asahi driver, no Mesa (src/isa/agx: kmd.lisp's uAPI, drm.lisp's steps, the
    # control stream and USC words of cmds.lisp). The steps run on the AGX guest (tests/isa/agx: agx_host); a
    # kit cannot use them yet: no presenter draws through them, and grv has no AGX lowerer (src/isel has no
    # host layer of AGX tiles), so no machine's programs become AGX code. UNVERIFIED on Apple hardware.
    message(FATAL_ERROR "XSPE_GPU=agx: refused: the AGX host has no presenter and no grv lowerer yet "
                        "(src/isa/agx/README.md, \"The raw host\"); only its DRM steps exist, tested on the AGX guest")
else()
    message(FATAL_ERROR "XSPE_GPU=${XSPE_GPU}: vk, mtl, vk-cuda, cuda, vk-cuda-rop, vk-rocm, rocm, d3dkmt_nv, nvrm, voodoo, sgx, pica, dx12, i915, amdgpu, sw, dx8, adreno or agx")
endif()
# a raw GPU host: the kernel's device driven with no Vulkan, Metal or Direct3D between (and the CPU, sw). Such a build
# never loads the Vulkan loader: kit.cmake links no libvulkan and compiles no vulkan resolute, and the test
# kit_no_vulkan_loader (tests/run/novk.cmake) checks the binary (docs/android.md, "No Vulkan loader")
if(XSPE_GPU MATCHES "^(voodoo|sgx|pica|i915|amdgpu|d3dkmt_nv|nvrm|sw|adreno|agx)$")
    set(XSPE_GPU_RAW ON)
else()
    set(XSPE_GPU_RAW OFF)
endif()
# the Intel GPU model and its generation (XSPE_I915_MODEL, XSPE_I915_GEN), read by the capabilities below and by
# every build's src/isa/i915 (its tables are loaded for the tests whatever the GPU host)
include(${CMAKE_CURRENT_LIST_DIR}/isa/i915/model.cmake)
# Declarative GPU host capabilities (used by src/isel/files.cmake and machines instead of per-backend name lists):
#   XSPE_GPU_HAS_VK     Vulkan presenter + isa.vk pairs are loaded
#   XSPE_GPU_HAS_DX12   Direct3D 12 presenter + DXIL pairs are loaded
#   XSPE_GPU_HAS_RASTER host provides the PRESENT-RASTER-* SX compute rasterizer surface (PS1, PS2)
#   XSPE_GPU_DRAWS_GRV  the GPU draws a machine's triangles, its fragment programs compiled from grv graphs (am3d.lisp,
#                       a8raster.lisp, the i915's of generation 9)
if("vk" IN_LIST XSPE_GPU_ISAS)
    set(XSPE_GPU_HAS_VK ON)
else()
    set(XSPE_GPU_HAS_VK OFF)
endif()
if("dx12" IN_LIST XSPE_GPU_ISAS)
    set(XSPE_GPU_HAS_DX12 ON)
else()
    set(XSPE_GPU_HAS_DX12 OFF)
endif()
if(XSPE_GPU MATCHES "^(vk|vk-cuda|cuda|vk-cuda-rop|vk-rocm|rocm|amdgpu|sw|adreno)$"
   OR (XSPE_GPU STREQUAL "i915" AND XSPE_I915_GEN EQUAL 90))
    set(XSPE_GPU_HAS_RASTER ON)
else()
    set(XSPE_GPU_HAS_RASTER OFF)
endif()
if(XSPE_GPU MATCHES "^(amdgpu|adreno)$" OR (XSPE_GPU STREQUAL "i915" AND XSPE_I915_GEN EQUAL 90))
    set(XSPE_GPU_DRAWS_GRV ON)
else()
    set(XSPE_GPU_DRAWS_GRV OFF)
endif()
# ROCm's prefix: a kit with the ROCm host (vk-rocm, rocm) compiles the hsa resolute against its headers
# (cmake/kit.cmake); the ROCm host's GPU tests run with its runtime (tests/isa/rdna/tests.cmake)
set(XSPE_ROCM_DIR "" CACHE PATH "a ROCm prefix with lib/libhsa-runtime64.so.1 and include/hsa/hsa.h (the ROCm host's kit and GPU tests)")

set(XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/core/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/types.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/bits.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/rules.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/float.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/dioph.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/dtree.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/fmode.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/decflt.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/fwide.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/vec.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/dag.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/flagbits.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/lanebits.lisp)
include(${CMAKE_CURRENT_LIST_DIR}/core/crypto/files.cmake)
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/core/undef.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/refusal.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/host.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/native.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/console.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/worker.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/par.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/mem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/isa.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/model.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/branch.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/setting.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/abi.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/reloc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/pmove.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/regs.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/regplace.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/weaken.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/lock.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/order.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/atomic.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/exc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/flow.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/call.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/covercore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/analysis.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/rtti.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/hook.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/sigmatch.lisp)
include(${CMAKE_CURRENT_LIST_DIR}/core/gfx/files.cmake)
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/core/callplan.lisp)
include(${CMAKE_CURRENT_LIST_DIR}/core/audio/files.cmake)
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/core/texfmt.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/shade.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/cost.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/cost/generic.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/portcost.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/lperm.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/uarch.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/idiom.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/loopres.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/consttab.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/ucasopt.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/passplan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/concplan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/decompplan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/streamplan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/gfx/gpustate.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/gfx/streamexec.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/bus.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/wait.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/pt.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/kmd.lisp)
set(XSPE_CORE ${XSPE_LISP})
# the registers of devices, each declared once (core/devreg.lisp): the machines and devices that use it name it, and no
# plan search reads it
set(XSPE_CORE_DEVREG ${CMAKE_CURRENT_LIST_DIR}/core/devreg.lisp)
# a program that only waits, for a machine whose devices are declared so: its turns counted (core/waitturn.lisp)
set(XSPE_CORE_WAITTURN ${CMAKE_CURRENT_LIST_DIR}/core/waitturn.lisp)
# Compressed texture block decoders (package CORE, not loaded into XSPE_CORE directly; XSPE_CORE_CODEC):
include(${CMAKE_CURRENT_LIST_DIR}/lib/texfmt/files.cmake)
# Arch-neutral run-time RVSDG (grv) IR core, expansions, shared passes, and solver-derived peephole hook
# (package CORE, re-exported into ISEL when loaded; XSPE_CORE_GRV, not loaded into XSPE_CORE directly
# because XSPE_FLOAT_MODEL / fmodel<model>.lisp selects build-time exact vs unsafe float contraction):
set(XSPE_FLOAT_MODEL exact CACHE STRING "grv's float model: exact (each float kind its core meaning) or unsafe")
set_property(CACHE XSPE_FLOAT_MODEL PROPERTY STRINGS exact unsafe)
if(NOT XSPE_FLOAT_MODEL MATCHES "^(exact|unsafe)$")
    message(FATAL_ERROR "XSPE_FLOAT_MODEL is exact or unsafe, not ${XSPE_FLOAT_MODEL}")
endif()
set(XSPE_CORE_FMODEL_EXACT ${CMAKE_CURRENT_LIST_DIR}/core/fmodelexact.lisp)
set(XSPE_CORE_FMODEL_UNSAFE ${CMAKE_CURRENT_LIST_DIR}/core/fmodelunsafe.lisp)
set(XSPE_CORE_GRV
    ${CMAKE_CURRENT_LIST_DIR}/core/fmodel${XSPE_FLOAT_MODEL}.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/grv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/grvexp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/grvpass.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/grvpeep.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/grvcover.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/grvalloc.lisp)
# the work of a grv program in the cost models' kinds: build time only, loaded after XSPE_CORE_GRV by what prices one
set(XSPE_CORE_GRVWORK ${CMAKE_CURRENT_LIST_DIR}/core/grvwork.lisp)
# a machine's pixel as instructions -> its graph (core/grvpixel.lisp, all of it a kit has), and what makes the graph's
# function once for a build: the pass over a rule's body, the search's cover, and the script that writes the function
set(XSPE_CORE_GRVPIXEL ${CMAKE_CURRENT_LIST_DIR}/core/grvpixel.lisp)
set(XSPE_PIXEL_SEARCH
    ${CMAKE_CURRENT_LIST_DIR}/core/bodysteps.lisp ${CMAKE_CURRENT_LIST_DIR}/core/bodyplan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core/bodycut.lisp ${CMAKE_CURRENT_LIST_DIR}/core/pixelcuts.lisp ${XSPE_CORE_GRVPIXEL}
    ${CMAKE_CURRENT_LIST_DIR}/isel/grvop.lisp ${PROJECT_SOURCE_DIR}/cmake/pixelnodes.lisp)
# the same instructions as loops over a line of pixels, the processor's code: what makes them, after XSPE_PIXEL_SEARCH
set(XSPE_PIXEL_LOOPS ${CMAKE_CURRENT_LIST_DIR}/core/pixelloops.lisp)

# the machine: XSPE_GUESTS (its guest ISAs, src/isa/<isa>),
# XSPE_MACHINE_AREAS (its system, src/sys/<machine>/...), of which
# XSPE_MACHINE_SERVICE_AREAS are the system's kernel and services answered by
# xspe, XSPE_MACHINE_HLE_AREAS hooks of a game's functions (XSPE_NN_HOOK_AREAS: the
# machine's own hook bodies, which src/os/horizon/nn loads before its dispatch), XSPE_MACHINE_DEVICE_AREAS
# the modelled hardware (src/dev/<device>, or the machine's own bus),
# XSPE_MACHINE_MODES, and the
# switches it sets (cmake/switch.cmake). A second inclusion (the tests pin
# other selections) starts the switches over, so that the machine's are told
# apart from the defaults again.
foreach(s ${XSPE_SWITCHES})
    unset(${XSPE_SWITCH_VAR_${s}})
endforeach()
set(XSPE_MACHINE_MODES)
set(XSPE_MACHINE_HLE_AREAS)
set(XSPE_NN_HOOK_AREAS)
set(XSPE_MACHINE_SERVICE_AREAS)
set(XSPE_MACHINE_DEV_AREAS)
set(XSPE_MACHINE_DEVICE_AREAS)
set(XSPE_MACHINE_BASE)
set(XSPE_MACHINE_OS)
set(XSPE_MACHINE_GPUS)
set(XSPE_MACHINE_MEM_PARTS)
# the machine's pictures that a graphics chip makes from its rules (src/present/pixelpicture.lisp): <isa>:<instruction
# set> of each (the ISA is one of XSPE_GUESTS), whose nodes' function core::<isa>-<set>-nodes the kit's build writes
# (cmake/kit.cmake)
set(XSPE_MACHINE_PIXELS)
# the pixels that the machine's processor draws in lines: <isa>:<name>:<file>, the file, from the source's root, with the
# (DEFINE-PIXEL-LOOPS isa.<isa>::<name> ...) form (src/core/pixelloops.lisp), whose code the kit's build writes (cmake/kit.cmake)
set(XSPE_MACHINE_LOOPS)
# why a build for a host has the machine's recompiler only when it asks for it, one reason for a host (cmake/switch.cmake)
foreach(h ${xspe_cpu_hosts})
    unset(XSPE_MACHINE_REC_ON_REQUEST_${h})
endforeach()
# and why a mode of the machine has none at all
unset(XSPE_MACHINE_NO_REC_WHY)
# a family's models of the build (cmake/models.cmake): a machine's machine.cmake sets its list's default, and
# every ISA's files.cmake reads it
include(${PROJECT_SOURCE_DIR}/cmake/models.cmake)
include(${XSPE_MACHINE_CMAKE})
# the GPU hosts the machine is described for (XSPE_MACHINE_GPUS, default vk): a machine whose GPU
# reaches the presenter through Vulkan pairs only (src/isel/<gpu>vk*.lisp) has no other
if(NOT XSPE_MACHINE_GPUS)
    set(XSPE_MACHINE_GPUS vk)
endif()
if("vk" IN_LIST XSPE_MACHINE_GPUS)
    list(APPEND XSPE_MACHINE_GPUS vk-cuda cuda vk-cuda-rop vk-rocm rocm i915 amdgpu adreno d3dkmt_nv nvrm sw)
    list(REMOVE_DUPLICATES XSPE_MACHINE_GPUS)
endif()
if(NOT XSPE_GPU IN_LIST XSPE_MACHINE_GPUS)
    message(FATAL_ERROR "XSPE_GPU=${XSPE_GPU}: the machine ${XSPE_MACHINE_PATH} is described for ${XSPE_MACHINE_GPUS} only "
        "(XSPE_MACHINE_GPUS in src/sys/${XSPE_MACHINE_PATH}/machine.cmake: its GPU reaches the presenter through Vulkan pairs)")
endif()
# one RDNA model a build (src/isa/rdna/files.cmake): the machine's guest and the ROCm host cannot both be RDNA yet
if("rdna" IN_LIST XSPE_GUESTS AND XSPE_GPU MATCHES "^(vk-rocm|rocm|amdgpu)$")
    message(FATAL_ERROR "XSPE_GPU=${XSPE_GPU}: the machine ${XSPE_MACHINE} has RDNA as a guest ISA (${XSPE_GUESTS}), "
        "and a build holds one RDNA model: an RDNA GPU host is for a machine with no RDNA guest for now")
endif()
# with the Voodoo as the GPU host, the Voodoo2 fixed-function presenter (src/present/vdgfx.lisp) is on unless the
# user or the machine says otherwise (the voodoo switch)
if(XSPE_GPU STREQUAL "voodoo" AND NOT DEFINED XSPE_VOODOO_GPU)
    set(XSPE_VOODOO_GPU ON)
endif()
# the build's switches, decided now: each switch's variable ON or OFF, and
# <build>/gen/build.lisp, the build as a model (docs/design.md, "Build switches")
include(${CMAKE_CURRENT_LIST_DIR}/../cmake/switch.cmake)
list(APPEND XSPE_LISP ${XSPE_BUILD_LISP} ${XSPE_BUILD_MODEL_LISP})
# Generic render-target cache (sized from :rt-targets in build.lisp; loaded via XSPE_PRESENT_* after XSPE_BUILD_LISP).
set(XSPE_RTCACHE ${CMAKE_CURRENT_LIST_DIR}/core/gfx/rtcache.lisp)
# the voodoo switch: the Voodoo a GPU host beside Vulkan (its files and src/present/vdgfx.lisp)
if(XSPE_VOODOO_GPU)
    list(APPEND XSPE_GPU_ISAS voodoo)
    list(REMOVE_DUPLICATES XSPE_GPU_ISAS)
endif()
# the ISAs of the slots whose cost model needs its ISA's files (a Voodoo's, cmake/gpuslots.cmake)
if(XSPE_GPU_MULTI AND XSPE_GPU_SLOT_ISAS)
    list(APPEND XSPE_GPU_ISAS ${XSPE_GPU_SLOT_ISAS})
    list(REMOVE_DUPLICATES XSPE_GPU_ISAS)
endif()

# XSPE_<ISA>: every ISA's own files (src/isa/<isa>/files.cmake), whether or
# not the build gives it a role: tests load an ISA outside the build's roles
# (the x86 tests in a build for another host, a new ISA's tests in every
# build). XSPE_ISAS lists them. Only the ISAs with a role go into XSPE_LISP.
file(GLOB xspe_isa_dirs RELATIVE ${CMAKE_CURRENT_LIST_DIR}/isa ${CMAKE_CURRENT_LIST_DIR}/isa/*/files.cmake)
set(XSPE_ISAS)
set(xspe_lisp_saved ${XSPE_LISP})
foreach(f ${xspe_isa_dirs})
    get_filename_component(isa ${f} DIRECTORY)
    list(APPEND XSPE_ISAS ${isa})
    set(XSPE_LISP)
    include(${CMAKE_CURRENT_LIST_DIR}/isa/${isa}/files.cmake)
    string(TOUPPER ${isa} ISA)
    set(XSPE_${ISA} ${XSPE_LISP})
endforeach()
# the ISAs of the guests' programs (cmake/guests.cmake: Direct3D 12's DXIL), before their guests
include(${PROJECT_SOURCE_DIR}/cmake/guests.cmake)
xspe_guests_expand(XSPE_GUESTS ${XSPE_GUESTS})
xspe_guests_sub_isas(XSPE_ISEL_GUESTS ${XSPE_GUESTS})
# XSPE_OPUS: the Opus decoder (src/lib/opus), which uses LIB. Not an area of every build: the machines and the
# tests that decode Opus load it after XSPE_LIB.
set(XSPE_LISP)
include(${CMAKE_CURRENT_LIST_DIR}/lib/opus/files.cmake)
set(XSPE_OPUS ${XSPE_LISP})
# XSPE_MII: the Mii (src/lib/mii), which uses LIB: the machines with Miis and their tests load it after XSPE_LIB.
set(XSPE_LISP)
include(${CMAKE_CURRENT_LIST_DIR}/lib/mii/files.cmake)
set(XSPE_MII ${XSPE_LISP})
# XSPE_FDT: the flattened devicetree (src/lib/fdt), which uses LIB: the machines that boot a kernel with a
# devicetree, the tools of tools/fdt and the tests load it after XSPE_LIB.
set(XSPE_LISP)
include(${CMAKE_CURRENT_LIST_DIR}/lib/fdt/files.cmake)
set(XSPE_FDT ${XSPE_LISP})
# XSPE_ACPI: ACPI tables and AML, parsed and generated (src/lib/acpi), which uses LIB: the machines with ACPI, the
# tools in tools/acpi and their tests load it after XSPE_LIB
set(XSPE_LISP)
include(${CMAKE_CURRENT_LIST_DIR}/lib/acpi/files.cmake)
set(XSPE_ACPI ${XSPE_LISP})
# XSPE_CFI: DWARF call frame information and LSDAs (src/lib/cfi.lisp), which uses LIB; XSPE_X86_FRAME: an x86-64
# guest function's frame from it (src/isa/x86/frame.lisp), loaded after XSPE_LIB, XSPE_CFI and the x86 guest's
# files. No kit loads them yet: they are the facts an ahead-of-time recompiler of the x86-64 guest takes
# (docs/rec.md, "Frames from .eh_frame"); their tests and tools load them
set(XSPE_CFI ${CMAKE_CURRENT_LIST_DIR}/lib/cfi.lisp)
set(XSPE_X86_FRAME ${CMAKE_CURRENT_LIST_DIR}/isa/x86/frame.lisp)
set(XSPE_LISP)
include(${CMAKE_CURRENT_LIST_DIR}/hostisa/nvrm/files.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/hostisa/d3dkmt/files.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/hostisa/amdgpu/files.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/hostisa/d3d8/files.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/dev/gpu/nvgpu/files.cmake)
set(XSPE_LISP ${xspe_lisp_saved})

# XSPE_<AREA>: the files one area adds (tests load core + their area + its
# dependencies only, see tests/<area>/tests.cmake). Guests and hosts are
# roles of a build: every ISA lives in src/isa/<isa>, whichever it plays.
set(xspe_areas lib)
foreach(isa ${XSPE_GUESTS} ${XSPE_HOST} ${XSPE_GPU_ISAS})
    list(APPEND xspe_areas isa/${isa})
endforeach()
# MS-DOS (XSPE_PLATFORM=dos) shows the pictures on a 3dfx Voodoo2 (src/isa/voodoo/display.lisp)
if(XSPE_PLATFORM STREQUAL "dos")
    list(APPEND xspe_areas isa/voodoo)
endif()
list(REMOVE_DUPLICATES xspe_areas)
foreach(area ${XSPE_MACHINE_DEV_AREAS})
    list(APPEND xspe_areas ${area})
endforeach()
list(REMOVE_DUPLICATES xspe_areas)
if(XSPE_GPU STREQUAL "d3dkmt_nv")
    list(APPEND XSPE_LISP ${XSPE_HOSTISA_D3DKMT_NV})
endif()
if(XSPE_GPU STREQUAL "dx8")
    list(APPEND XSPE_LISP ${XSPE_HOSTISA_D3D8} ${XSPE_HOSTISA_D3D8_HOST})
endif()
# the presenter (src/present: the abstract graphics state on Vulkan, for
# every machine) before isel, whose GPU pairs with vk lower a GPU's own
# commands onto it (src/isel/rsxvk*.lisp: the RSX's)
# the machine's HLE areas only in a build with the hle switch on
set(xspe_machine_areas ${XSPE_MACHINE_AREAS})
if(NOT XSPE_HLE AND XSPE_MACHINE_HLE_AREAS)
    list(REMOVE_ITEM xspe_machine_areas ${XSPE_MACHINE_HLE_AREAS})
endif()
# its service areas only in a build with the services switch on (the mle and hle modes)
if(NOT XSPE_SERVICES AND XSPE_MACHINE_SERVICE_AREAS)
    list(REMOVE_ITEM xspe_machine_areas ${XSPE_MACHINE_SERVICE_AREAS})
endif()
# the machine's device areas only in a build with the devices switch on (the lle mode): the
# shared devices (dev/<device>) right after the machine's base, its own (sys/<machine>/...) with its areas
set(xspe_device_shared)
if(XSPE_DEVICES)
    foreach(area ${XSPE_MACHINE_DEVICE_AREAS})
        if(area MATCHES "^dev/")
            list(APPEND xspe_device_shared ${area})
        else()
            list(APPEND xspe_machine_areas ${area})
        endif()
    endforeach()
endif()
# XSPE_MACHINE_BASE: areas a machine shares with others of its family, loaded
# before the machine's own and before its OS layer, which may use them (src/dev/video/fbpicture: iOS)
# (on the Voodoo the presenter comes after isel: it plans with src/isel/vd.lisp's combine match,
# and no pair of isel uses it; on the SGX it covers its programs with src/isel/usse.lisp;
# on the PICA200 the presenter's vertex program is covered by src/isel/pica.lisp; on Direct3D 8 it plans
# its blends with src/isel/d3d8.lisp; on an Intel GPU its
# shaders are grv graphs that src/isel/grvi915.lisp lowers; the Adreno's, src/isel/grvadreno.lisp)
if(XSPE_GPU STREQUAL "voodoo" OR XSPE_GPU STREQUAL "sgx" OR XSPE_GPU STREQUAL "pica" OR XSPE_GPU STREQUAL "i915"
   OR XSPE_GPU STREQUAL "adreno" OR XSPE_GPU STREQUAL "dx8")
    set(xspe_present_isel isel present)
else()
    set(xspe_present_isel present isel)
endif()
# a build of more than one GPU device: its slots after the ISAs, before the presenter (cmake/gpuslots.cmake,
# docs/multigpu.md)
if(XSPE_GPU_MULTI)
    list(APPEND xspe_areas gpuslots)
endif()
# XSPE_MACHINE_OS: ISA-parametric OS/HLE layers under src/os/<os>/ (src/os/README.md)
set(xspe_machine_os_areas)
foreach(os_layer ${XSPE_MACHINE_OS})
    xspe_os_dir(_xspe_os_checked ${os_layer})
    list(APPEND xspe_machine_os_areas os/${os_layer})
endforeach()
list(APPEND xspe_areas ${xspe_present_isel} ${XSPE_MACHINE_BASE} ${xspe_machine_os_areas} ${xspe_device_shared} sys/${XSPE_MACHINE_PATH} ${xspe_machine_areas} rec run)
foreach(area ${xspe_areas})
    get_filename_component(name ${area} NAME)
    string(TOUPPER ${name} AREA)
    if(area STREQUAL "gpuslots")
        # a slot's model that the build loads already (its XSPE_COST_GPU) is not loaded twice
        set(xspe_slot_new ${XSPE_GPU_SLOT_FILES})
        if(XSPE_LISP)
            list(REMOVE_ITEM xspe_slot_new ${XSPE_LISP})
        endif()
        list(APPEND XSPE_LISP ${xspe_slot_new})
    elseif(area MATCHES "^isa/")
        list(APPEND XSPE_LISP ${XSPE_${AREA}})
        # an ISA's files for the GPU host role only (XSPE_<ISA>_GPU_HOST: its defhosts, src/isa/pica)
        if(name IN_LIST XSPE_GPU_ISAS)
            list(APPEND XSPE_LISP ${XSPE_${AREA}_GPU_HOST})
        endif()
        list(REMOVE_DUPLICATES XSPE_LISP)
    elseif(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${area}/files.cmake)
        set(before ${XSPE_LISP})
        include(${CMAKE_CURRENT_LIST_DIR}/${area}/files.cmake)
        set(added ${XSPE_LISP})
        list(REMOVE_ITEM added ${before})
        list(REMOVE_DUPLICATES XSPE_LISP)
        # an area with an ISA's name (dev/audio/spu, the sound chips' voices, beside isa/spu, the Cell's SPU)
        # takes its folder's name in front, XSPE_DEV_AUDIO_SPU: XSPE_SPU stays the ISA's files
        if(name IN_LIST XSPE_ISAS)
            get_filename_component(parent ${area} DIRECTORY)
            string(REPLACE "/" "_" parent "${parent}")
            string(TOUPPER ${parent}_${name} AREA)
        endif()
        set(XSPE_${AREA} ${added})
    endif()
    # the nvrm back end after the first area, lib: the tables of its 3D class (src/dev/gpu/nvgpu/hostcls.cmake) need
    # LIB's package, and XSPE_LIB, what the area added, must have it too
    if(area STREQUAL "lib" AND XSPE_GPU STREQUAL "nvrm")
        list(APPEND XSPE_LISP ${XSPE_HOSTISA_NVRM})
        list(REMOVE_DUPLICATES XSPE_LISP)
    endif()
endforeach()

# XSPE_PRESENT: the Vulkan presenter's files, whatever the build's GPU host (the tests of
# tests/present load it); XSPE_PRESENT_VD the Voodoo's (src/present/files.cmake)
set(XSPE_PRESENT ${XSPE_PRESENT_VK})

# What the CPU host lacks of what a build needs from it (docs/isa.md, "As
# a host"): a host ISA may be described before it is complete. The build
# then still configures, the description and its tests still run, but the
# parts that need what is missing (the emulator binary) are left out, with
# this list as the reason.
set(XSPE_HOST_MISSING)
# prices for its forms: models of its own (cost/<model>.lisp, or ia32/cost/<model>.lisp for IA-32),
# or its forms priced by core's generic CPU model (cost.lisp, as RV64 and a64/cost.lisp do)
file(GLOB xspe_host_costs ${CMAKE_CURRENT_LIST_DIR}/isa/${xspe_host_isa}/cost/*.lisp
    ${CMAKE_CURRENT_LIST_DIR}/isa/${xspe_host_isa}/cost.lisp
    ${CMAKE_CURRENT_LIST_DIR}/isa/${xspe_host_isa}/ia32/cost/*.lisp
    ${CMAKE_CURRENT_LIST_DIR}/isa/${xspe_host_isa}/a64/cost.lisp)
if(NOT xspe_host_costs)
    list(APPEND XSPE_HOST_MISSING
        "a cost model (src/isa/${XSPE_HOST}/cost/<model>.lisp, or cost.lisp pricing its forms by core's generic model, docs/cost.md)")
endif()
# A machine with no recompiler onto the CPU host (no guest of its
# XSPE_MACHINE_REC with glue there: a new machine, before its pairs and
# recompiler exist, the PS2) has the interp switch
# (XSPE_MACHINE_INTERP) on by default (cmake/switch.cmake): its binary needs
# no isel pair and no recompiler onto the CPU host.
if(NOT xspe_isel_host_pairs AND NOT XSPE_MACHINE_INTERP)
    string(REPLACE ";" " " xspe_guest_names "${XSPE_GUESTS}")
    list(APPEND XSPE_HOST_MISSING
        "an isel pair for a guest of ${XSPE_MACHINE} (src/isel/<guest>${XSPE_HOST}.lisp, guests: ${xspe_guest_names}, docs/isel.md)")
endif()
if(NOT XSPE_REC AND NOT XSPE_MACHINE_INTERP)
    list(APPEND XSPE_HOST_MISSING
        "a recompiler (its host layer, and src/rec/<guest>${XSPE_HOST}m.lisp and <guest>${XSPE_HOST}.lisp, docs/rec.md)")
endif()
get_property(xspe_host_reported GLOBAL PROPERTY XSPE_HOST_REPORTED)
if(XSPE_HOST_MISSING AND NOT xspe_host_reported)
    set_property(GLOBAL PROPERTY XSPE_HOST_REPORTED TRUE)
    list(JOIN XSPE_HOST_MISSING "\n  - " xspe_missing_text)
    message(WARNING "XSPE_HOST=${XSPE_HOST} is not a complete CPU host yet; it lacks\n  - ${xspe_missing_text}\n"
        "The emulator binary is not built; the descriptions and their tests are. See docs/isa.md.")
endif()

# the machine's entry for the emulator binary (src/CMakeLists.txt): loaded
# after everything else, and only by the binary
set(XSPE_MAIN ${XSPE_MACHINE_MAIN})
# --explore's run (src/run/explore.lisp) after it, in a build with the explore switch and a recompiler (src/rec's
# share of it, rec/explore.lisp, is loaded with the recompiler): the binary's alone, so that a test that loads
# src/run reads none of src/rec
if(XSPE_WITH_EXPLORE AND xspe_rec_pairs)
    list(APPEND XSPE_MAIN ${CMAKE_CURRENT_LIST_DIR}/run/explore.lisp)
endif()
