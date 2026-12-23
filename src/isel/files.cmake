# SPDX-License-Identifier: GPL-3.0-or-later
# The generic matcher, then, for each host ISA of the build, its host layer
# if it has one (<host>.lisp: its tiles, for every guest; <host>vec.lisp:
# its vector lanes), then the
# front-end of each guest/host pair of the build that has one:
# <guest><host>.lisp, then the pair's other files (<guest><host>*.lisp, e.g.
# rsxspvt.lisp, the run-time translator), after the guest side its pairs
# share when it has one (guest-<guest>.lisp). An ISA is named in a file name by
# its pair name, XSPE_PAIR_NAME_<isa> when its files.cmake sets one (SPIR-V:
# spv), else its directory name.
#
# A host layer comes after what the layers of its family share, when they
# share something (host-<family>.lisp; the family is the ISA's own name
# unless its files.cmake sets XSPE_ISEL_FAMILY_<isa>: IA-32's is x86).
# A host whose vector lanes are in another layer's file names it: XSPE_ISEL_VEC_<isa> (PowerPC's VMX: cellvec).
#
# A guest of a family (XSPE_ISEL_GUEST_FAMILY_<isa>: GCN's and RDNA's is
# amd) has its pairs between what its family's pairs onto that host share:
# <family><host>.lisp before (amdspv.lisp, the lane compiler) and
# <family><host>t.lisp after (amdspvt.lisp, the run-time translator, which
# reads every ISA of the family that the build has: those ISAs' pair files
# all come before it).
#
# XSPE_ISEL_CORE is the generic part, XSPE_ISEL_<HOST> a host layer and
# XSPE_ISEL_<PAIR> each pair's files (XSPE_ISEL_RSXSPV,
# XSPE_ISEL_PPCX86, XSPE_ISEL_RV64RV64...), for tests that load one pair:
# they are set for every host layer and pair in src/isel, whatever the build
# selects. xspe_isel_host_pairs: the build's pairs onto its CPU host.
# the float model and arch-neutral run-time RVSDG core (src/core/grv*.lisp, XSPE_CORE_GRV in src/files.cmake):
# XSPE_ISEL_FMODEL_* and XSPE_ISEL_GRV keep backwards-compatible variables for isel back ends and tests
set(XSPE_ISEL_FMODEL_EXACT ${XSPE_CORE_FMODEL_EXACT})
set(XSPE_ISEL_FMODEL_UNSAFE ${XSPE_CORE_FMODEL_UNSAFE})
set(XSPE_ISEL_GRV ${XSPE_CORE_GRV})
# unified host-neutral GPU shader translator front end (gpuxl/gpuxlf -> core:grv RVSDG graphs)
set(XSPE_ISEL_GRVXL
    ${CMAKE_CURRENT_LIST_DIR}/grvop.lisp
    ${CMAKE_CURRENT_LIST_DIR}/struct.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gpuxl.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gpuxlf.lisp
    ${CMAKE_CURRENT_LIST_DIR}/grvxl.lisp)
# host APIs as command ISAs (docs/hostisa.md): the declarations and the frame's solver, after XSPE_ISEL_CORE's
# package.lisp; each back end's table is src/hostisa/<option>/<host>.lisp
set(XSPE_ISEL_HOSTISA ${CMAKE_CURRENT_LIST_DIR}/hostisa.lisp)
# IEEE 754 primitives lowered to integer tile plans for hosts without hardware IEEE float tiles (softf.lisp)
set(XSPE_ISEL_SOFTF ${CMAKE_CURRENT_LIST_DIR}/softf.lisp)
# Cell BE (SPU & PPU VMX/AltiVec) 128-bit SIMD host tiles and shared lane cover (cellvec.lisp)
set(XSPE_ISEL_CELLVEC ${CMAKE_CURRENT_LIST_DIR}/cellvec.lisp)
# Backend-neutral Maxwell/Ampere 3D -> core:gfx bridge (mxgfx.lisp)
set(XSPE_ISEL_MXGFX ${CMAKE_CURRENT_LIST_DIR}/mxgfx.lisp)
# PS4 GCN / PS5 RDNA shader programs -> core:grv RVSDG graphs (lowered by grvspv or any grv back end)
set(XSPE_ISEL_GCNGRV ${CMAKE_CURRENT_LIST_DIR}/grvop.lisp ${CMAKE_CURRENT_LIST_DIR}/guest-gcn.lisp
    ${CMAKE_CURRENT_LIST_DIR}/amdgrv.lisp)
set(XSPE_ISEL_RDNAGRV ${CMAKE_CURRENT_LIST_DIR}/grvop.lisp ${CMAKE_CURRENT_LIST_DIR}/guest-rdna.lisp
    ${CMAKE_CURRENT_LIST_DIR}/amdgrv.lisp)
# PICA200 shader programs -> core:grv RVSDG graphs (lowered by grvspv or any grv back end)
set(XSPE_ISEL_PICAGRV ${CMAKE_CURRENT_LIST_DIR}/guest-pica.lisp ${CMAKE_CURRENT_LIST_DIR}/picagrv.lisp)
# SPU 32-bit lane maps -> core:grv RVSDG nodes (lowered by grvspv or any grv back end)
set(XSPE_ISEL_SPUGRV ${CMAKE_CURRENT_LIST_DIR}/spugrv.lisp)
# PS Vita USSE shader programs -> core:grv RVSDG graphs (lowered by grvspv or any grv back end)
set(XSPE_ISEL_USSEGRV ${CMAKE_CURRENT_LIST_DIR}/guest-usse.lisp ${CMAKE_CURRENT_LIST_DIR}/ussegrv.lisp)
# Xbox NV2A vertex program lane maps and grv lowering (guest-nv2a.lisp)
set(XSPE_ISEL_NV2A ${CMAKE_CURRENT_LIST_DIR}/guest-nv2a.lisp)
# Five optimisation passes that no kit calls yet are not in it: regclass.lisp, scoreboard.lisp, slotmodel.lisp,
# liveness.lisp and flagfuse.lisp (which reads liveness.lisp); each is loaded by its tests alone until the
# recompiler calls it (docs/plan.md, "Five solver passes wired to the recompiler").
set(XSPE_ISEL_CORE
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/fmodel${XSPE_FLOAT_MODEL}.lisp
    ${CMAKE_CURRENT_LIST_DIR}/egcore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/satcore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fegcore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fusecore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/regcore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/holecore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/stokecore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mcacore.lisp
    ${PROJECT_SOURCE_DIR}/src/core/matchcore.lisp
    ${PROJECT_SOURCE_DIR}/src/core/coverbatch.lisp
    ${CMAKE_CURRENT_LIST_DIR}/match.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mca.lisp
    ${CMAKE_CURRENT_LIST_DIR}/placesat.lisp
    ${CMAKE_CURRENT_LIST_DIR}/tile.lisp
    ${CMAKE_CURRENT_LIST_DIR}/subadd.lisp
    ${CMAKE_CURRENT_LIST_DIR}/flagarith.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fclass.lisp
    ${CMAKE_CURRENT_LIST_DIR}/symexec.lisp
    ${CMAKE_CURRENT_LIST_DIR}/guest.lisp
    ${CMAKE_CURRENT_LIST_DIR}/host.lisp
    ${CMAKE_CURRENT_LIST_DIR}/joincover.lisp
    ${CMAKE_CURRENT_LIST_DIR}/zeroreg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/poly.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fexact.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fnan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ffnan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fpflags.lisp
    ${CMAKE_CURRENT_LIST_DIR}/prove.lisp
    ${CMAKE_CURRENT_LIST_DIR}/lanes.lisp
    ${CMAKE_CURRENT_LIST_DIR}/permute.lisp
    ${CMAKE_CURRENT_LIST_DIR}/opmatch.lisp
    ${CMAKE_CURRENT_LIST_DIR}/feg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fuse.lisp
    ${CMAKE_CURRENT_LIST_DIR}/region.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rules.lisp
    ${CMAKE_CURRENT_LIST_DIR}/holes.lisp
    ${CMAKE_CURRENT_LIST_DIR}/bytefn.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gf2.lisp
    ${CMAKE_CURRENT_LIST_DIR}/stoke.lisp
    ${CMAKE_CURRENT_LIST_DIR}/verify.lisp
    ${CMAKE_CURRENT_LIST_DIR}/port.lisp
    ${CMAKE_CURRENT_LIST_DIR}/egraph.lisp
    ${CMAKE_CURRENT_LIST_DIR}/synth.lisp
    ${CMAKE_CURRENT_LIST_DIR}/branchsel.lisp
    ${CMAKE_CURRENT_LIST_DIR}/search.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pair.lisp
    ${CMAKE_CURRENT_LIST_DIR}/flagview.lisp
    ${CMAKE_CURRENT_LIST_DIR}/front.lisp
    ${CMAKE_CURRENT_LIST_DIR}/frontflow.lisp
    ${CMAKE_CURRENT_LIST_DIR}/frontmem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/seeds.lisp
    ${CMAKE_CURRENT_LIST_DIR}/writeplan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/carrysh.lisp
    ${CMAKE_CURRENT_LIST_DIR}/split.lisp
    ${CMAKE_CURRENT_LIST_DIR}/frontwide.lisp
    ${CMAKE_CURRENT_LIST_DIR}/glue.lisp
    ${CMAKE_CURRENT_LIST_DIR}/autopair.lisp
    ${CMAKE_CURRENT_LIST_DIR}/handles.lisp)
list(APPEND XSPE_LISP ${XSPE_ISEL_CORE})
# a raw GPU host builds its shaders as grv graphs (no SPIR-V): grv.lisp and the back end; its plans are the
# build's (cmake/kit.cmake runs grvrules.lisp, cmake/grvi915.lisp) and come right after the back end
if(XSPE_GPU STREQUAL "i915" AND XSPE_I915_GEN EQUAL 90)
    list(APPEND XSPE_LISP ${XSPE_ISEL_GRV} ${CMAKE_CURRENT_LIST_DIR}/grvi915.lisp)
endif()
# on an Adreno (XSPE_GPU=adreno) a machine's fragment programs are grv graphs lowered to ir3 (grvadreno.lisp, its forms
# ir3forms.lisp); its plans the build's (cmake/kit.cmake runs cmake/grvadreno.lisp), right after it; grvrun.lisp backs
# the compute rasterizer (swgrvraster.lisp, loaded with present)
# on Direct3D 8 (XSPE_GPU=dx8) the presenter's blends are matched by d3d8.lisp (after src/hostisa/d3d8)
set(XSPE_ISEL_D3D8 ${CMAKE_CURRENT_LIST_DIR}/d3d8.lisp)
if(XSPE_GPU STREQUAL "dx8")
    list(APPEND XSPE_LISP ${XSPE_ISEL_D3D8})
endif()
if(XSPE_GPU STREQUAL "adreno")
    list(APPEND XSPE_LISP ${XSPE_ISEL_GRV} ${CMAKE_CURRENT_LIST_DIR}/grvrun.lisp
        ${CMAKE_CURRENT_LIST_DIR}/ir3forms.lisp ${CMAKE_CURRENT_LIST_DIR}/grvadreno.lisp)
endif()
# on an AMD GPU (XSPE_GPU=amdgpu) a machine's compute shaders are grv graphs lowered to RDNA 2 wave32 (grvrdna.lisp,
# its forms rdnaforms.lisp); its plans the build's (cmake/kit.cmake runs cmake/grvrdna.lisp), right after it, followed
# by SX's grv sink, the amdgpu compute rasterizer (amraster.lisp), and the 3D wave32 compute rasterizer (am3d.lisp)
if(XSPE_GPU STREQUAL "amdgpu")
    list(APPEND XSPE_LISP ${XSPE_ISEL_GRV} ${CMAKE_CURRENT_LIST_DIR}/rdnaforms.lisp ${CMAKE_CURRENT_LIST_DIR}/grvrdna.lisp
        ${CMAKE_CURRENT_LIST_DIR}/grvop.lisp
        ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/src/present/amraster.lisp
        ${PROJECT_SOURCE_DIR}/src/present/am3d.lisp ${PROJECT_SOURCE_DIR}/src/present/sxspr.lisp)
endif()
# the software presenter runs SX compute shaders through grvrun.lisp (swgrvraster.lisp + sxspr.lisp) on every CPU host;
# on x86-64 it also loads the AVX2 fragment back end (grvx64.lisp), whose plans come right after it
if(XSPE_GPU STREQUAL "sw")
    list(APPEND XSPE_LISP ${XSPE_ISEL_GRV} ${CMAKE_CURRENT_LIST_DIR}/grvrun.lisp)
    if(XSPE_HOST STREQUAL "x86")
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/x86class.lisp ${CMAKE_CURRENT_LIST_DIR}/grvx64.lisp)
        set(XSPE_GRVX64 ON)
    endif()
    list(APPEND XSPE_LISP ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
        ${PROJECT_SOURCE_DIR}/src/present/swgrvraster.lisp
        ${PROJECT_SOURCE_DIR}/src/present/sxspr.lisp)
endif()

include(${CMAKE_CURRENT_LIST_DIR}/../../cmake/recpairs.cmake)
if(XSPE_GEN_DIR)
    set(xspe_isel_gen_dir "${XSPE_GEN_DIR}/isel")
else()
    set(xspe_isel_gen_dir "${CMAKE_CURRENT_BINARY_DIR}/gen/isel")
endif()

set(xspe_isel_family_tails)
function(xspe_pair_name isa out)
    if(DEFINED XSPE_PAIR_NAME_${isa})
        set(${out} ${XSPE_PAIR_NAME_${isa}} PARENT_SCOPE)
    else()
        set(${out} ${isa} PARENT_SCOPE)
    endif()
endfunction()

set(xspe_isel_isas ${XSPE_ISAS})
foreach(isa ${XSPE_ISAS})
    if(DEFINED XSPE_PAIR_MODELS_${isa})
        foreach(m ${XSPE_PAIR_MODELS_${isa}})
            if(NOT m IN_LIST xspe_isel_isas)
                list(APPEND xspe_isel_isas ${m})
            endif()
        endforeach()
    endif()
endforeach()
set(xspe_isel_hosts ${xspe_isel_isas} ${xspe_cpu_hosts})
list(REMOVE_DUPLICATES xspe_isel_hosts)
file(GLOB xspe_isel_all_lisp RELATIVE ${CMAKE_CURRENT_LIST_DIR} ${CMAKE_CURRENT_LIST_DIR}/*.lisp)
list(SORT xspe_isel_all_lisp)
get_cmake_property(xspe_isel_pair_vars VARIABLES)
list(FILTER xspe_isel_pair_vars INCLUDE REGEX "^XSPE_(AUTO_PAIR|REC_PAIR_MODELS)_")
foreach(guest ${xspe_isel_isas})
    set(xspe_isel_g_${guest} ${guest})
    if(DEFINED XSPE_PAIR_NAME_${guest})
        set(xspe_isel_g_${guest} ${XSPE_PAIR_NAME_${guest}})
    endif()
endforeach()
foreach(host ${xspe_isel_hosts})
    set(h ${host})
    if(DEFINED XSPE_PAIR_NAME_${host})
        set(h ${XSPE_PAIR_NAME_${host}})
    endif()
    if("${h}.lisp" IN_LIST xspe_isel_all_lisp)
        string(TOUPPER ${h} name)
        set(XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${h}.lisp)
        set(family ${h})
        if(DEFINED XSPE_ISEL_FAMILY_${host})
            set(family ${XSPE_ISEL_FAMILY_${host}})
        endif()
        if("${family}carry.lisp" IN_LIST xspe_isel_all_lisp)
            list(INSERT XSPE_ISEL_${name} 0 ${CMAKE_CURRENT_LIST_DIR}/${family}carry.lisp)
        endif()
        if("host-${family}.lisp" IN_LIST xspe_isel_all_lisp)
            list(INSERT XSPE_ISEL_${name} 0 ${CMAKE_CURRENT_LIST_DIR}/host-${family}.lisp)
        endif()
        if("guest-${h}.lisp" IN_LIST xspe_isel_all_lisp)
            list(INSERT XSPE_ISEL_${name} 0 ${CMAKE_CURRENT_LIST_DIR}/guest-${h}.lisp)
        endif()
        foreach(xspe_suf lane vec flags)
            if("${h}${xspe_suf}.lisp" IN_LIST xspe_isel_all_lisp)
                list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${h}${xspe_suf}.lisp)
            endif()
        endforeach()
        if(DEFINED XSPE_ISEL_VEC_${host})
            list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${XSPE_ISEL_VEC_${host}}.lisp)
        endif()
        if("${h}xl.lisp" IN_LIST xspe_isel_all_lisp)
            list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/struct.lisp)
            if(NOT family STREQUAL h AND "${family}xl.lisp" IN_LIST xspe_isel_all_lisp)
                list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${family}xl.lisp)
                if("${family}xlf.lisp" IN_LIST xspe_isel_all_lisp)
                    list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${family}xlf.lisp)
                endif()
            endif()
            list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${h}xl.lisp)
            if("${h}xlf.lisp" IN_LIST xspe_isel_all_lisp)
                list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${h}xlf.lisp)
            endif()
        endif()
    endif()
    set(xspe_isel_h_files ${xspe_isel_all_lisp})
    list(FILTER xspe_isel_h_files INCLUDE REGEX "${h}.*\\.lisp$")
    set(xspe_isel_h_vars ${xspe_isel_pair_vars})
    list(FILTER xspe_isel_h_vars INCLUDE REGEX "${h}$")
    if(NOT xspe_isel_h_files AND NOT xspe_isel_h_vars)
        continue()
    endif()
    foreach(guest ${xspe_isel_isas})
        set(g ${xspe_isel_g_${guest}})
        set(pair ${xspe_isel_h_files})
        if(pair)
            list(FILTER pair INCLUDE REGEX "^${g}${h}.*\\.lisp$")
        endif()
        if(pair OR DEFINED XSPE_AUTO_PAIR_${g}${h} OR DEFINED XSPE_REC_PAIR_MODELS_${g}${h})
            string(TOUPPER ${g}${h} name)
            set(XSPE_ISEL_${name})
            if("guest-${g}.lisp" IN_LIST xspe_isel_all_lisp)
                list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/guest-${g}.lisp)
            endif()
            if(g STREQUAL "mx" AND EXISTS ${XSPE_ISEL_MXGFX})
                list(APPEND XSPE_ISEL_${name} ${XSPE_ISEL_MXGFX})
            endif()
            if(pair)
                list(TRANSFORM pair PREPEND "${CMAKE_CURRENT_LIST_DIR}/")
                list(APPEND XSPE_ISEL_${name} ${pair})
            elseif(DEFINED XSPE_AUTO_PAIR_${g}${h})
                xspe_auto_pair(XSPE_ISEL_${name} "${xspe_isel_gen_dir}" "${g}${h}")
            endif()
            if(DEFINED XSPE_ISEL_GUEST_FAMILY_${guest})
                set(gf ${XSPE_ISEL_GUEST_FAMILY_${guest}})
                if("${gf}${h}.lisp" IN_LIST xspe_isel_all_lisp)
                    list(INSERT XSPE_ISEL_${name} 0 ${CMAKE_CURRENT_LIST_DIR}/${gf}${h}.lisp)
                endif()
                if("${gf}${h}t.lisp" IN_LIST xspe_isel_all_lisp)
                    list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${gf}${h}t.lisp)
                    list(APPEND xspe_isel_family_tails ${CMAKE_CURRENT_LIST_DIR}/${gf}${h}t.lisp)
                endif()
            endif()
        endif()
    endforeach()
endforeach()
# DXIL's programs on SPIR-V have no dxilspv pair: they go through grv (tests/isel/dx12guest.cmake's rule), so the
# pair is grv's run-time RVSDG, the DXIL layer's lambdas (dxil.lisp), grvspv.lisp (its plans the build's:
# cmake/kit.cmake runs cmake/grvspv.lisp, right after it) and grvop.lisp's plans of the DXIL operations;
# dx12vk.lisp compiles its kernels with them
if(NOT XSPE_ISEL_DXILSPV)
    set(XSPE_ISEL_DXILSPV ${XSPE_CORE_GRV} ${CMAKE_CURRENT_LIST_DIR}/dxil.lisp ${CMAKE_CURRENT_LIST_DIR}/grvrun.lisp
        ${CMAKE_CURRENT_LIST_DIR}/grvspv.lisp ${CMAKE_CURRENT_LIST_DIR}/grvop.lisp)
endif()

set(xspe_isel_host_pairs)
set(xspe_isel_before ${XSPE_LISP})
foreach(host ${XSPE_GPU_ISAS} ${XSPE_HOST})
    xspe_pair_name(${host} h)
    string(TOUPPER ${h} name)
    list(APPEND XSPE_LISP ${XSPE_ISEL_${name}})
endforeach()
# on Direct3D 12 (XSPE_GPU=dx12), GPU shader translators route through core:grv -> grvdxil.lisp
# (cmake/kit.cmake inserts grvdxilpl.lisp right after grvdxil.lisp)
if(XSPE_GPU STREQUAL "dx12" AND "dxil" IN_LIST XSPE_GPU_ISAS)
    list(APPEND XSPE_LISP ${XSPE_ISEL_GRV} ${CMAKE_CURRENT_LIST_DIR}/grvdxil.lisp ${XSPE_ISEL_GRVXL})
endif()
# on Vulkan (XSPE_GPU=vk) when nvgpu (SM53/SM86) is present, shader translators route through core:grv -> grvspv.lisp
# (cmake/kit.cmake inserts grvspvpl.lisp right after grvspv.lisp)
if(XSPE_GPU STREQUAL "vk" AND "spirv" IN_LIST XSPE_GPU_ISAS AND "dev/gpu/nvgpu" IN_LIST XSPE_MACHINE_DEV_AREAS)
    list(APPEND XSPE_LISP ${XSPE_ISEL_GRV} ${CMAKE_CURRENT_LIST_DIR}/grvspv.lisp ${XSPE_ISEL_GRVXL})
endif()
# on Vulkan (XSPE_GPU=vk) when RSX is a guest, RSX shaders route through core:grv (rsxgrv.lisp -> grvspv.lisp,
# after XSPE_ISEL_SPV; cmake/kit.cmake inserts grvspvpl.lisp right after grvspv.lisp)
if(XSPE_GPU STREQUAL "vk" AND "rsx" IN_LIST XSPE_GUESTS)
    list(APPEND XSPE_LISP ${XSPE_ISEL_GRV} ${CMAKE_CURRENT_LIST_DIR}/grvspv.lisp
        ${CMAKE_CURRENT_LIST_DIR}/rsxgrv.lisp)
endif()
# on Vulkan (XSPE_GPU=vk) when USSE is a guest (PS Vita), USSE shaders route through core:grv (ussegrv.lisp -> grvspv.lisp)
if(XSPE_GPU STREQUAL "vk" AND "usse" IN_LIST XSPE_GUESTS)
    list(APPEND XSPE_LISP ${XSPE_ISEL_GRV} ${CMAKE_CURRENT_LIST_DIR}/grvop.lisp
        ${CMAKE_CURRENT_LIST_DIR}/grvspv.lisp ${XSPE_ISEL_USSEGRV})
endif()
# on Vulkan (XSPE_GPU=vk) when GCN or RDNA is a guest (PS4 / PS5), AMD shaders route through core:grv (amdgrv.lisp -> grvspv.lisp)
if(XSPE_GPU STREQUAL "vk" AND ("gcn" IN_LIST XSPE_GUESTS OR "rdna" IN_LIST XSPE_GUESTS))
    list(APPEND XSPE_LISP ${XSPE_ISEL_GRV} ${CMAKE_CURRENT_LIST_DIR}/grvop.lisp ${CMAKE_CURRENT_LIST_DIR}/grvspv.lisp)
    if("gcn" IN_LIST XSPE_GUESTS)
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/guest-gcn.lisp)
    endif()
    if("rdna" IN_LIST XSPE_GUESTS)
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/guest-rdna.lisp)
    endif()
    list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/amdgrv.lisp)
endif()
# PS2 GS compute-raster shaders (guest-gs.lisp) + host-neutral queue/batcher (src/sys/ps2/gsqueue.lisp):
# shared identically across every compute-raster host (Vulkan, amdgpu, sw, adreno, i915) over sxgrv + PRESENT-RASTER-*.
# Hosts where present loads before isel (vk, amdgpu, sw) append XSPE_GS_RASTER here;
# adreno and i915 load isel before present, so src/present/files.cmake appends XSPE_GS_RASTER after present.
set(XSPE_GS_RASTER
    ${CMAKE_CURRENT_LIST_DIR}/guest-gs.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/ps2/gsqueue.lisp)
if(XSPE_GPU_HAS_RASTER AND NOT XSPE_GPU STREQUAL "adreno" AND NOT XSPE_GPU STREQUAL "i915"
   AND "gs" IN_LIST XSPE_GUESTS)
    list(APPEND XSPE_LISP ${XSPE_GS_RASTER})
endif()
# a pair that needs another guest of the build too: XSPE_ISEL_NEEDS_<PAIR>, those guests
# vux86: VU's arithmetic is the EE's (src/isa/vu/files.cmake), ISA.MIPS's files before VU's
set(XSPE_ISEL_NEEDS_VUX86 mips)
# Load mxgfx.lisp whenever dev/gpu/nvgpu (or sm53) is present, before pair files and sys/nx/gpu*.lisp.
if("dev/gpu/nvgpu" IN_LIST XSPE_MACHINE_DEV_AREAS)
    list(APPEND XSPE_LISP ${XSPE_ISEL_MXGFX})
endif()
foreach(guest ${XSPE_ISEL_GUESTS})
    xspe_pair_name(${guest} g)
    if(NOT g STREQUAL "gs" AND EXISTS ${CMAKE_CURRENT_LIST_DIR}/guest-${g}.lisp)
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/guest-${g}.lisp)
    endif()
    foreach(host ${XSPE_GPU_ISAS} ${XSPE_HOST})
        xspe_pair_name(${host} h)
        string(TOUPPER ${g}${h} name)
        set(xspe_pair_has_needs TRUE)
        foreach(need ${XSPE_ISEL_NEEDS_${name}})
            if(NOT need IN_LIST XSPE_GUESTS)
                set(xspe_pair_has_needs FALSE)
            endif()
        endforeach()
        # a build whose guests run in their interpreters only needs no pair onto the CPU host
        if(XSPE_ISEL_${name} AND xspe_pair_has_needs AND NOT (XSPE_MACHINE_INTERP AND host STREQUAL XSPE_HOST))
            list(APPEND XSPE_LISP ${XSPE_ISEL_${name}})
            if(host STREQUAL XSPE_HOST)
                list(APPEND xspe_isel_host_pairs ${g}${h})
                # its ISAs, whose files its plans are searched with (cmake/pairplans.cmake)
                set(XSPE_ISEL_PAIR_ISAS_${g}${h} ${guest} ${host})
            endif()
        elseif(host STREQUAL XSPE_HOST AND NOT XSPE_MACHINE_INTERP AND xspe_pair_has_needs
               AND EXISTS ${CMAKE_CURRENT_LIST_DIR}/guest-${g}.lisp
               AND (EXISTS ${PROJECT_SOURCE_DIR}/src/rec/${g}${h}m.lisp OR EXISTS ${PROJECT_SOURCE_DIR}/src/rec/${g}${h}.lisp))
            list(APPEND xspe_isel_host_pairs ${g}${h})
            set(XSPE_ISEL_PAIR_ISAS_${g}${h} ${guest} ${host})
        endif()
    endforeach()
endforeach()
# a guest side that a host layer also loads (guest-<isa>.lisp, the ISA in both roles) once, where it first comes
set(xspe_isel_added ${XSPE_LISP})
list(REMOVE_ITEM xspe_isel_added ${xspe_isel_before})
list(REMOVE_DUPLICATES xspe_isel_added)
# a family's shared tail after the last of its guests' pairs (of a build with GCN and RDNA both)
if(xspe_isel_family_tails)
    list(REMOVE_DUPLICATES xspe_isel_family_tails)
endif()
foreach(tail ${xspe_isel_family_tails})
    list(FIND xspe_isel_added ${tail} at)
    if(NOT at EQUAL -1)
        get_filename_component(tn ${tail} NAME_WE)
        string(REGEX REPLACE "t$" "" head ${tn})
        list(REMOVE_ITEM xspe_isel_added ${tail})
        set(last -1)
        set(i 0)
        foreach(f ${xspe_isel_added})
            foreach(guest ${XSPE_ISEL_GUESTS})
                if(DEFINED XSPE_ISEL_GUEST_FAMILY_${guest})
                    xspe_pair_name(${guest} g)
                    get_filename_component(fn ${f} NAME)
                    string(REGEX REPLACE "^${XSPE_ISEL_GUEST_FAMILY_${guest}}" "" hs ${head})
                    if(fn MATCHES "^${g}${hs}.*\\.lisp$")
                        set(last ${i})
                    endif()
                endif()
            endforeach()
            math(EXPR i "${i} + 1")
        endforeach()
        math(EXPR last "${last} + 1")
        list(INSERT xspe_isel_added ${last} ${tail})
    endif()
endforeach()
set(XSPE_LISP ${xspe_isel_before} ${xspe_isel_added})
# XSPE_ISEL_RECPLANS: the plans the recompiler takes from the pairs onto the CPU host, searched after
# them and before the machine's own areas (recplans.lisp), in a build that has such pairs
set(XSPE_ISEL_RECPLANS)
if(xspe_isel_host_pairs)
    set(XSPE_ISEL_RECPLANS ${CMAKE_CURRENT_LIST_DIR}/recplans.lisp)
    list(APPEND XSPE_LISP ${XSPE_ISEL_RECPLANS})
endif()
