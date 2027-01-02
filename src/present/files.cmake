# SPDX-License-Identifier: GPL-3.0-or-later
# The presenter: the abstract graphics state on the build's GPU host, whatever
# GPU wrote it (src/present/README.md). On Vulkan (XSPE_GPU=vk) it needs the
# Vulkan and SPIR-V areas only; a GPU's own lowering is its pair with vk
# (src/isel/<gpu>vk*.lisp, loaded after it: the RSX's). On a 3dfx Voodoo
# (XSPE_GPU=voodoo) the same interface, its operations planned onto the card
# and the CPU host (vd*.lisp), loaded after src/isel; its planned state baked
# by bake.lisp, as the PICA's is. The texture cache
# (texcache.lisp) names no GPU and no host: both lists load it.
if(NOT DEFINED XSPE_CORE_CODEC)
    include(${CMAKE_CURRENT_LIST_DIR}/../lib/texfmt/files.cmake)
endif()
if(NOT DEFINED XSPE_TEXDEC_SPV_LISP)
    set(XSPE_TEXDEC_SPV_LISP ${XSPE_GEN_DIR}/texdecspv.lisp)
endif()
if(NOT DEFINED XSPE_GRVSPV_PLANS)
    set(XSPE_GRVSPV_PLANS ${XSPE_GEN_DIR}/grvspvpl.lisp)
endif()
set(XSPE_PRESENT_VK
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/rtcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpuown.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpuuma.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/bufplan.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/fmodelunsafe.lisp
    ${XSPE_GEN_DIR}/grvfound.lisp
    ${PROJECT_SOURCE_DIR}/src/core/grv.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/covshade.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/envshade.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/gxtev.lisp
    ${PROJECT_SOURCE_DIR}/src/core/grvexp.lisp
    ${PROJECT_SOURCE_DIR}/src/core/grvpass.lisp
    ${PROJECT_SOURCE_DIR}/src/core/grvcbfold.lisp
    ${PROJECT_SOURCE_DIR}/src/core/grvcover.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp
    ${XSPE_GRVSPV_PLANS}
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/prof.lisp
    ${CMAKE_CURRENT_LIST_DIR}/hosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/shader.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gfxcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/state.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vkstate.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/memwritten.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/statekey.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/common.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/pbufcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/winmode.lisp
    ${CMAKE_CURRENT_LIST_DIR}/conc.lisp
    ${XSPE_CORE_DEVREG}
    ${XSPE_CORE_UNIT}
    ${CMAKE_CURRENT_LIST_DIR}/frame.lisp
    ${CMAKE_CURRENT_LIST_DIR}/envshade.lisp
    ${CMAKE_CURRENT_LIST_DIR}/envgx.lisp
    ${CMAKE_CURRENT_LIST_DIR}/spvadapt.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vkhook.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/pairtab.lisp
    ${CMAKE_CURRENT_LIST_DIR}/paircache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/picture.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sxgrv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/raster.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sxspr.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/texcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/progs.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/progscbfold.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/input.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/detilebody.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/idxrepackbody.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/querybody.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vicgrv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rtwbgrv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/texrepackgrv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dmagrv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/detile.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pdraw.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vkcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/covshade.lisp
    ${CMAKE_CURRENT_LIST_DIR}/depthpack.lisp
    ${XSPE_CORE_CODEC}
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/texdeck.lisp
    ${XSPE_TEXDEC_SPV_LISP}
    ${CMAKE_CURRENT_LIST_DIR}/texup.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/rows.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vkgfx.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/replay.lisp)
set(XSPE_PRESENT_VD
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/rtcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpuown.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vdpkg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vdhosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/bake.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/line.lisp
    ${CMAKE_CURRENT_LIST_DIR}/winmode.lisp
    ${CMAKE_CURRENT_LIST_DIR}/conc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vdframe.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vdraster.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/texcache.lisp)
# on the PICA200 (XSPE_GPU=pica): the same interface, planned onto the PICA (pc*.lisp); the screen's
# defhosts are vdhosts.lisp's, the baking of planned state bake.lisp's
set(XSPE_PRESENT_PC
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/rtcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpuown.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pcpkg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vdhosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/bake.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/line.lisp
    ${CMAKE_CURRENT_LIST_DIR}/winmode.lisp
    ${CMAKE_CURRENT_LIST_DIR}/conc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pcframe.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pcraster.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/texcache.lisp)
# on Direct3D 12 (XSPE_GPU=dx12): dedicated presenter over dx12/dxil and tools/ctil/resolute/dx12
set(XSPE_PRESENT_DX12
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/rtcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpuown.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dx12pkg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/prof.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dx12hosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gfxcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/state.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dx12state.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/memwritten.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/statekey.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/common.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/pbufcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/texcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/progs.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/texdeck.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../lib/texfmt/bc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../lib/texfmt/astc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../lib/texfmt/bc7enc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../lib/texfmt/etc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dx12shader.lisp
    ${CMAKE_CURRENT_LIST_DIR}/winmode.lisp
    ${CMAKE_CURRENT_LIST_DIR}/conc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dx12frame.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dx12hook.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/pairtab.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/rows.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dx12gfx.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/replay.lisp)
set(XSPE_PRESENT_DX12_GRV
    ${CMAKE_CURRENT_LIST_DIR}/sxgrv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sxcd.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sxgcd.lisp
    ${CMAKE_CURRENT_LIST_DIR}/texdecg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vicgrv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rtwbgrv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/texrepackgrv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dmagrv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/detilebody.lisp
    ${CMAKE_CURRENT_LIST_DIR}/depthpack.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/querybody.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/idxrepackbody.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/progscbfold.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dx12grv.lisp)
# on an Intel GPU (XSPE_GPU=i915): the GPU's fills of guest memory through the freebsd-drm host (i9frame.lisp),
# shared 4 KiB page/range tracker and N-in-flight ring (../core/gfx/gputrack.lisp), pictures to the platform's screen
# (vdhosts.lisp's); SX's forms built as grv graphs (sxgrv.lisp: the build's choice of sink, SPIR-V's sx.lisp on Vulkan)
set(XSPE_PRESENT_I9
    ${XSPE_CORE_ERRATA}
    ${CMAKE_CURRENT_LIST_DIR}/../isa/i915/errata.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/i915/gpustate.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpuown.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/bufplan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gputrack.lisp
    ${CMAKE_CURRENT_LIST_DIR}/i9pkg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vdhosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/winmode.lisp
    ${CMAKE_CURRENT_LIST_DIR}/conc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/i9frame.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rastring.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../lib/texfmt/bc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swshade.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/rows.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swraster.lisp)
# on an AMD GPU (XSPE_GPU=amdgpu): the GPU's fills and compute rasterizer on the compute ring through
# Linux's amdgpu driver (amframe.lisp, amraster.lisp, am3d.lisp), shared 4 KiB page/range tracker and
# N-in-flight ring (../core/gfx/gputrack.lisp), software vertex/setup front-end (lib/texfmt/bc.lisp, swshade.lisp, swraster.lisp),
# pictures to the platform's screen (vdhosts.lisp's); the picture's flow to the screen derived by core's zero-copy
# solver (../core/gfx/bufplan.lisp, the facts in amraster.lisp)
set(XSPE_PRESENT_AMPKG ${XSPE_CORE_ERRATA}
    ${CMAKE_CURRENT_LIST_DIR}/../isa/rdna/errata.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/gpustate.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpucard.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../hostisa/amdgpu/package.lisp ${CMAKE_CURRENT_LIST_DIR}/../hostisa/amdgpu/card.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ampkg.lisp)
set(XSPE_PRESENT_AM
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpuown.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/bufplan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gputrack.lisp
    ${XSPE_PRESENT_AMPKG}
    ${CMAKE_CURRENT_LIST_DIR}/vdhosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/winmode.lisp
    ${CMAKE_CURRENT_LIST_DIR}/conc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/amframe.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rastring.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../lib/texfmt/bc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swshade.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/rows.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swraster.lisp)
# on an Adreno (XSPE_GPU=adreno): the software rasterizer's vertices and triangles, drawn by the Adreno where it takes
# them (a8raster.lisp), shared 4 KiB page/range tracker and N-in-flight ring (../core/gfx/gputrack.lisp), the pictures shown
# through KGSL by the 2D engine into the window's scanout buffers (a8hosts.lisp in vdhosts.lisp's place)
set(XSPE_PRESENT_A8
    ${PROJECT_SOURCE_DIR}/src/isa/adreno/gpustate.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpuown.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/bufplan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gputrack.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swpkg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/prof.lisp
    ${CMAKE_CURRENT_LIST_DIR}/a8hosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vdhosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/winmode.lisp
    ${CMAKE_CURRENT_LIST_DIR}/conc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swframe.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rastring.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../lib/texfmt/bc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swshade.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/rows.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swraster.lisp
    ${CMAKE_CURRENT_LIST_DIR}/a8raster.lisp)
# on the CPU (XSPE_GPU=sw): the software rasterizer over the abstract state (swraster.lisp), shared 4 KiB page/range
# tracker and N-in-flight ring (../core/gfx/gputrack.lisp), the machine's programs on core's shading machine (swshade.lisp),
# block-compressed texels by core's decoders (lib/texfmt/bc.lisp), pictures to the platform's screen (vdhosts.lisp's)
set(XSPE_PRESENT_SW
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpuown.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gputrack.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swpkg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/prof.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vdhosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/winmode.lisp
    ${CMAKE_CURRENT_LIST_DIR}/conc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swframe.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rastring.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../lib/texfmt/bc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swshade.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/rows.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swraster.lisp)
# on the RSX (XSPE_GPU=rsx): the software rasterizer's assembled triangles drawn by the RSX (rsxraster.lisp),
# using the declarative FIFO builder (src/isa/rsx/hostdraw.lisp) and grvrsx-compiled VP/FP programs
set(XSPE_PRESENT_RSX
    ${XSPE_PRESENT_SW}
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/line.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rsxraster.lisp)
# and behind it, before pixelpicture.lisp, for a machine's picture from its own rules: a pixel's graph as a fragment
# program in floats (sxfrag.lisp, of no card) and the RSX's side of the calls (rsxpixel.lisp)
set(XSPE_PRESENT_RSX_PIXELS
    ${CMAKE_CURRENT_LIST_DIR}/../core/grvwhole.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sxgrv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sxfrag.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rsxpixel.lisp)
# a machine's programs as the CPU's vector code on the software rasterizer's lanes (swlanes.lisp): its pair appends it
# after its programs' grv translator, where the build has the CPU back end (XSPE_GRVX64), and defines its hooks
set(XSPE_PRESENT_SWLANES ${CMAKE_CURRENT_LIST_DIR}/swlanes.lisp)
# on Metal 4 (XSPE_GPU=mtl): Metal presenter over mtl/air and tools/ctil/resolute/metal, sharing ../core/gfx/common.lisp
set(XSPE_PRESENT_MTL
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/rtcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpuown.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/bufplan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mtlpkg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/prof.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mtlhosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mtlshade.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gfxcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/state.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mtlstate.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/memwritten.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/statekey.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/common.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/pbufcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mtlplan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/winmode.lisp
    ${CMAKE_CURRENT_LIST_DIR}/conc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mtlframe.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/texcache.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/input.lisp)
# on direct NVIDIA D3DKMT (XSPE_GPU=d3dkmt_nv): NVIDIA WDDM adapter via tools/ctil/resolute/{d3dkmt,d3dkmt_nv}
# and src/hostisa/d3dkmt/{wddm,nv}.lisp, pictures shown on the platform's screen (vdhosts.lisp). The machine's draws are
# the software rasterizer's, on the CPU, as on nvrm (nvsw.lisp)
set(XSPE_PRESENT_D3DKMT_NV
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpuown.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpucard.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../hostisa/d3dkmt/card.lisp
    ${CMAKE_CURRENT_LIST_DIR}/d3dkmtpkg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vdhosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvcommon.lisp
    ${CMAKE_CURRENT_LIST_DIR}/d3dkmtframe.lisp
    ${CMAKE_CURRENT_LIST_DIR}/winmode.lisp
    ${CMAKE_CURRENT_LIST_DIR}/conc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvframe.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../lib/texfmt/bc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swshade.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/rows.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swraster.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvsw.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sidl.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/gen/sidl-sm61.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nv3d.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvgrv.lisp)
set(XSPE_PRESENT_D3DKMT_GRV ${CMAKE_CURRENT_LIST_DIR}/nvgrv.lisp)
# on direct Linux NVIDIA RM (XSPE_GPU=nvrm): /dev/nvidiactl + /dev/nvidia* via tools/ctil/resolute/nvrm
# and src/hostisa/nvrm/, sharing the presenter, nvframe.lisp, with d3dkmt_nv and showing pictures on vdhosts.lisp. The machine's draws
# are the software rasterizer's (lib/texfmt/bc.lisp, swshade.lisp, swraster.lisp), all on the CPU (nvsw.lisp); the card
# runs the compute programs (nvgrv.lisp)
set(XSPE_PRESENT_NVRM
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpuown.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/gpucard.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../hostisa/nvrm/card.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvrmpkg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vdhosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvcommon.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvrmframe.lisp
    ${CMAKE_CURRENT_LIST_DIR}/winmode.lisp
    ${CMAKE_CURRENT_LIST_DIR}/conc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvframe.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../lib/texfmt/bc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swshade.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/rows.lisp
    ${CMAKE_CURRENT_LIST_DIR}/swraster.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvsw.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sidl.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/gen/sidl-sm61.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nv3d.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvgrv.lisp)
set(XSPE_PRESENT_NVRM_GRV ${CMAKE_CURRENT_LIST_DIR}/nvgrv.lisp)
set(XSPE_PRESENT_MTL_GRV
    ${XSPE_CORE_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sxgrv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/idxrepackbody.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mtlgrv.lisp)
set(XSPE_PRESENT_GX_GRV)
set(XSPE_PRESENT_GX_BRIDGE)
if("gx" IN_LIST XSPE_GUESTS)
    set(XSPE_PRESENT_GX_BRIDGE ${CMAKE_CURRENT_LIST_DIR}/gxgrv.lisp)
    set(XSPE_PRESENT_GX_GRV ${XSPE_CORE_GRV} ${XSPE_PRESENT_GX_BRIDGE})
endif()
if(XSPE_GPU STREQUAL "voodoo")
    list(APPEND XSPE_LISP ${XSPE_PRESENT_VD})
elseif(XSPE_GPU STREQUAL "i915")
    list(APPEND XSPE_LISP ${XSPE_PRESENT_I9})
    if(XSPE_I915_GEN EQUAL 90)
        list(APPEND XSPE_LISP
            ${CMAKE_CURRENT_LIST_DIR}/sxgrv.lisp
            ${CMAKE_CURRENT_LIST_DIR}/i9raster.lisp
            ${CMAKE_CURRENT_LIST_DIR}/i9fragment.lisp
            ${CMAKE_CURRENT_LIST_DIR}/sxspr.lisp)
    endif()
elseif(XSPE_GPU STREQUAL "amdgpu")
    list(APPEND XSPE_LISP ${XSPE_PRESENT_AM} ${XSPE_PRESENT_GX_GRV})
elseif(XSPE_GPU STREQUAL "sw")
    list(APPEND XSPE_LISP ${XSPE_PRESENT_SW} ${XSPE_PRESENT_GX_GRV})
elseif(XSPE_GPU STREQUAL "rsx")
    list(APPEND XSPE_LISP ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/rsxfp.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/grvrsx.lisp
        ${XSPE_RSX_HOST} ${XSPE_PRESENT_RSX} ${XSPE_PRESENT_GX_BRIDGE})
elseif(XSPE_GPU STREQUAL "adreno")
    list(APPEND XSPE_LISP ${XSPE_PRESENT_A8} ${XSPE_PRESENT_GX_GRV} ${CMAKE_CURRENT_LIST_DIR}/sxgrv.lisp)
    if(XSPE_GPU_HAS_RASTER)
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/swgrvraster.lisp ${CMAKE_CURRENT_LIST_DIR}/sxspr.lisp)
    endif()
elseif(XSPE_GPU STREQUAL "pica")
    list(APPEND XSPE_LISP ${XSPE_PRESENT_PC})
elseif(XSPE_GPU STREQUAL "dx12")
    list(APPEND XSPE_LISP ${XSPE_PRESENT_DX12})
elseif(XSPE_GPU STREQUAL "mtl")
    list(APPEND XSPE_LISP ${XSPE_PRESENT_MTL} ${XSPE_PRESENT_MTL_GRV})
elseif(XSPE_GPU STREQUAL "d3dkmt_nv")
    list(APPEND XSPE_LISP ${XSPE_PRESENT_D3DKMT_NV} ${XSPE_PRESENT_GX_GRV})
elseif(XSPE_GPU STREQUAL "nvrm")
    list(APPEND XSPE_LISP ${XSPE_PRESENT_NVRM} ${XSPE_PRESENT_GX_GRV})
else()
    list(APPEND XSPE_LISP ${XSPE_PRESENT_VK})
    if(XSPE_GPU_MULTI)
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/multislot.lisp)
    endif()
endif()
# What a machine's pair can take of the presenter: its files.cmake reads these, never XSPE_GPU (check-sys.py)
#   XSPE_PRESENT_SWRASTER      the shared software rasterizer takes the machine's draws (swraster.lisp, swshade.lisp's
#                              hooks): on the CPU (with nvrm and d3dkmt_nv too), and where an AMD GPU or an Adreno draws its triangles
#   XSPE_PRESENT_GRV_FP        the GPU compiles the pair's fragment programs from its grv graphs (swshade.lisp's
#                              PRESENT-GRV-FP-*: am3d.lisp, a8raster.lisp); the CPU's lanes are XSPE_GRVX64's (src/isel)
#   XSPE_PRESENT_CLEARS_ONLY   the neutral interface's clears and pictures, no draw run (PRESENT-CLEAR, PRESENT-SKIP)
#   XSPE_PRESENT_GUEST_MEMORY  the GPU writes the machine's surfaces where the guest has them (PRESENT-GUEST-*)
set(XSPE_PRESENT_SWRASTER OFF)
set(XSPE_PRESENT_GRV_FP OFF)
set(XSPE_PRESENT_CLEARS_ONLY OFF)
set(XSPE_PRESENT_GUEST_MEMORY OFF)
if(XSPE_GPU MATCHES "^(sw|amdgpu|adreno|rsx|i915|nvrm|d3dkmt_nv)$")
    set(XSPE_PRESENT_SWRASTER ON)
endif()
if(XSPE_GPU_DRAWS_GRV)
    set(XSPE_PRESENT_GRV_FP ON)
endif()
if(XSPE_GPU STREQUAL "mtl")
    set(XSPE_PRESENT_CLEARS_ONLY ON)
endif()
if(XSPE_GPU STREQUAL "adreno")
    set(XSPE_PRESENT_GUEST_MEMORY ON)
endif()
if(NOT XSPE_GPU_HAS_RASTER AND NOT XSPE_GPU MATCHES "^(voodoo|pica|rsx)$")
    list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/../core/gfx/noraster.lisp)
endif()
if(XSPE_VOODOO_GPU)
    list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/vdgfx.lisp)
    if("rdp" IN_LIST XSPE_GUESTS)
        list(APPEND XSPE_LISP ${PROJECT_SOURCE_DIR}/src/sys/n64/rdppair.lisp)
    endif()
endif()
if(XSPE_PLATFORM STREQUAL "dos" AND NOT XSPE_GPU STREQUAL "voodoo")
    list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/vddisp.lisp)
endif()
