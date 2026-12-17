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
#
# A guest of a family (XSPE_ISEL_GUEST_FAMILY_<isa>: GCN's and RDNA's is
# amd) has its pairs between what its family's pairs onto that host share:
# <family><host>.lisp before (amdspv.lisp, the lane compiler) and
# <family><host>t.lisp after (amdspvt.lisp, the run-time translator, which
# reads every ISA of the family that the build has: those ISAs' pair files
# all come before it).
#
# XSPE_ISEL_CORE is the generic part, XSPE_ISEL_<HOST> a host layer and
# XSPE_ISEL_<PAIR> each pair's files (XSPE_ISEL_SPUSPV, XSPE_ISEL_RSXSPV,
# XSPE_ISEL_PPCX86, XSPE_ISEL_RV64RV64...), for tests that load one pair:
# they are set for every host layer and pair in src/isel, whatever the build
# selects. xspe_isel_host_pairs: the build's pairs onto its CPU host.
# the float model of every grv back end (docs/float.md, "The float model"): exact, each float kind its core
# meaning; unsafe, the non-primitive kinds (:approx-ok) the host's fastest form and FP contraction free.
# fmodel<model>.lisp, first of XSPE_ISEL_GRV: what grv.lisp and its back ends read (*GRV-FLOAT-MODEL*)
set(XSPE_FLOAT_MODEL exact CACHE STRING "grv's float model: exact (each float kind its core meaning) or unsafe")
set_property(CACHE XSPE_FLOAT_MODEL PROPERTY STRINGS exact unsafe)
if(NOT XSPE_FLOAT_MODEL MATCHES "^(exact|unsafe)$")
    message(FATAL_ERROR "XSPE_FLOAT_MODEL is exact or unsafe, not ${XSPE_FLOAT_MODEL}")
endif()
set(XSPE_ISEL_FMODEL_EXACT ${CMAKE_CURRENT_LIST_DIR}/fmodelexact.lisp)
set(XSPE_ISEL_FMODEL_UNSAFE ${CMAKE_CURRENT_LIST_DIR}/fmodelunsafe.lisp)
# the run-time RVSDG (grv.lisp, docs/meta.md): loaded by the back ends that build it, after XSPE_ISEL_CORE's
# package.lisp: an i915 kit's (below)
set(XSPE_ISEL_GRV ${CMAKE_CURRENT_LIST_DIR}/fmodel${XSPE_FLOAT_MODEL}.lisp ${CMAKE_CURRENT_LIST_DIR}/grv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/grvexp.lisp ${CMAKE_CURRENT_LIST_DIR}/grvpass.lisp
    ${CMAKE_CURRENT_LIST_DIR}/grvcover.lisp)
# host APIs as command ISAs (docs/hostisa.md): the declarations and the frame's solver, after XSPE_ISEL_CORE's
# package.lisp; each back end's table is src/hostisa/<option>/<host>.lisp
set(XSPE_ISEL_HOSTISA ${CMAKE_CURRENT_LIST_DIR}/hostisa.lisp)
# IEEE 754 primitives lowered to integer tile plans for hosts without hardware IEEE float tiles (softf.lisp)
set(XSPE_ISEL_SOFTF ${CMAKE_CURRENT_LIST_DIR}/softf.lisp)
# Cell BE (SPU & PPU VMX/AltiVec) 128-bit SIMD host tiles and shared lane cover (cellvec.lisp)
set(XSPE_ISEL_CELLVEC ${CMAKE_CURRENT_LIST_DIR}/cellvec.lisp)
# Backend-neutral Maxwell/Ampere 3D -> core:gfx bridge (mxgfx.lisp)
set(XSPE_ISEL_MXGFX ${CMAKE_CURRENT_LIST_DIR}/mxgfx.lisp)
set(XSPE_ISEL_CORE
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fmodel${XSPE_FLOAT_MODEL}.lisp
    ${CMAKE_CURRENT_LIST_DIR}/egcore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/satcore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fegcore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fusecore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/regcore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/holecore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/stokecore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mcacore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/matchcore.lisp
    ${CMAKE_CURRENT_LIST_DIR}/match.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mca.lisp
    ${CMAKE_CURRENT_LIST_DIR}/regclass.lisp
    ${CMAKE_CURRENT_LIST_DIR}/placesat.lisp
    ${CMAKE_CURRENT_LIST_DIR}/scoreboard.lisp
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
    ${CMAKE_CURRENT_LIST_DIR}/slotmodel.lisp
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
    ${CMAKE_CURRENT_LIST_DIR}/liveness.lisp
    ${CMAKE_CURRENT_LIST_DIR}/carrysh.lisp
    ${CMAKE_CURRENT_LIST_DIR}/flagfuse.lisp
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

include(${CMAKE_CURRENT_LIST_DIR}/../../cmake/pairplans.cmake)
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
set(xspe_isel_hosts ${xspe_isel_isas})
foreach(h ${xspe_cpu_hosts})
    if(NOT h IN_LIST xspe_isel_hosts)
        list(APPEND xspe_isel_hosts ${h})
    endif()
endforeach()
foreach(host ${xspe_isel_hosts})
    xspe_pair_name(${host} h)
    if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${h}.lisp)
        string(TOUPPER ${h} name)
        set(XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${h}.lisp)
        # what the host layers of its family share (host-<family>.lisp), first
        set(family ${h})
        if(DEFINED XSPE_ISEL_FAMILY_${host})
            set(family ${XSPE_ISEL_FAMILY_${host}})
        endif()
        if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/host-${family}.lisp)
            list(INSERT XSPE_ISEL_${name} 0 ${CMAKE_CURRENT_LIST_DIR}/host-${family}.lisp)
        endif()
        # the reading of its semantics that its guest role shares (guest-<isa>.lisp), first: one
        # description, matched in both directions
        # (guest-pica.lisp: the PICA's lane maps; guest-usse.lisp: the USSE's)
        if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/guest-${h}.lisp)
            list(INSERT XSPE_ISEL_${name} 0 ${CMAKE_CURRENT_LIST_DIR}/guest-${h}.lisp)
        endif()
        # the forms that move a lane between its vector registers of two widths (lanes.lisp's
        # :lane-forms), when they have a file of their own (x86lane.lisp)
        if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${h}lane.lisp)
            list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${h}lane.lisp)
        endif()
        # its lane bodies, when they have a file of their own (x86vec.lisp)
        if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${h}vec.lisp)
            list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${h}vec.lisp)
        endif()
        # its float flag tiles, when they have a file of their own (x86flags.lisp)
        if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${h}flags.lisp)
            list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${h}flags.lisp)
        endif()
        # the run-time translator that it makes for a guest from the guest's description and its
        # table, when it has one (spvxl.lisp: DEFINE-SPV-TRANSLATOR; rdnaxl.lisp:
        # DEFINE-RDNA-TRANSLATOR), after the structurizer that its control flow uses (struct.lisp,
        # for any guest and host) and with that flow (spvxlf.lisp)
        if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${h}xl.lisp)
            list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/struct.lisp)
            # what the translators of its family's hosts share (<family>xl.lisp: gpuxl.lisp; their control
            # flow's walk and blocks, <family>xlf.lisp: gpuxlf.lisp), before its own
            if(NOT family STREQUAL h AND EXISTS ${CMAKE_CURRENT_LIST_DIR}/${family}xl.lisp)
                list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${family}xl.lisp)
                if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${family}xlf.lisp)
                    list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${family}xlf.lisp)
                endif()
            endif()
            list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${h}xl.lisp)
            if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${h}xlf.lisp)
                list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${h}xlf.lisp)
            endif()
        endif()
    endif()
    foreach(guest ${xspe_isel_isas})
        xspe_pair_name(${guest} g)
        file(GLOB pair RELATIVE ${CMAKE_CURRENT_LIST_DIR} ${CMAKE_CURRENT_LIST_DIR}/${g}${h}*.lisp)
        list(SORT pair)
        if(pair OR DEFINED XSPE_AUTO_PAIR_${g}${h})
            string(TOUPPER ${g}${h} name)
            set(XSPE_ISEL_${name})
            # the guest side its pairs share (guest-<isa>.lisp), first
            if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/guest-${g}.lisp)
                list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/guest-${g}.lisp)
            endif()
            if(g STREQUAL "mx" AND EXISTS ${XSPE_ISEL_MXGFX})
                list(APPEND XSPE_ISEL_${name} ${XSPE_ISEL_MXGFX})
            endif()
            if(pair)
                foreach(f ${pair})
                    list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${f})
                endforeach()
            else()
                xspe_auto_pair(XSPE_ISEL_${name} "${xspe_isel_gen_dir}" "${g}${h}")
            endif()
            # its family's shared pair files around it (amdspv.lisp, amdspvt.lisp)
            if(DEFINED XSPE_ISEL_GUEST_FAMILY_${guest})
                set(gf ${XSPE_ISEL_GUEST_FAMILY_${guest}})
                if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${gf}${h}.lisp)
                    list(INSERT XSPE_ISEL_${name} 0 ${CMAKE_CURRENT_LIST_DIR}/${gf}${h}.lisp)
                endif()
                if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${gf}${h}t.lisp)
                    list(APPEND XSPE_ISEL_${name} ${CMAKE_CURRENT_LIST_DIR}/${gf}${h}t.lisp)
                    list(APPEND xspe_isel_family_tails ${CMAKE_CURRENT_LIST_DIR}/${gf}${h}t.lisp)
                endif()
            endif()
        endif()
    endforeach()
endforeach()

set(xspe_isel_host_pairs)
set(xspe_isel_before ${XSPE_LISP})
foreach(host ${XSPE_GPU_ISAS} ${XSPE_HOST})
    xspe_pair_name(${host} h)
    string(TOUPPER ${h} name)
    list(APPEND XSPE_LISP ${XSPE_ISEL_${name}})
endforeach()
# on non-Vulkan hosts with a compute rasterizer where present loads before isel (amdgpu, sw),
# the PS2 GS uses the same host-neutral SX shaders and gsvk queue over sxgrv + PRESENT-RASTER-*
# (adreno and i915 load isel before present, so src/present/files.cmake appends XSPE_ISEL_GSVK after present)
if(XSPE_GPU_HAS_RASTER AND NOT XSPE_GPU_HAS_VK AND NOT XSPE_GPU STREQUAL "adreno" AND NOT XSPE_GPU STREQUAL "i915"
   AND "gs" IN_LIST XSPE_GUESTS AND XSPE_ISEL_GSVK)
    list(APPEND XSPE_LISP ${XSPE_ISEL_GSVK})
endif()
# a pair that needs another guest of the build too: XSPE_ISEL_NEEDS_<PAIR>, those guests (pm4vk is
# Liverpool's command processor with its GCN programs: the PS5's PM4, with RDNA, goes without it; rdnavk
# is the PS5's draws, RDNA's programs with gfx10's PM4; sm86vk reads Switch 2 SM86 shaders through dev/gpu/nvgpu's GMMU)
set(XSPE_ISEL_NEEDS_PM4VK gcn)
set(XSPE_ISEL_NEEDS_RDNAVK pm4)
# vux86: VU's arithmetic is the EE's (src/isa/vu/files.cmake), ISA.MIPS's files before VU's
set(XSPE_ISEL_NEEDS_VUX86 mips)
# Load mxgfx.lisp whenever dev/gpu/nvgpu (or sm53) is present, before pair files and sys/nx/gpuvk.lisp
# (xspe_isel_added deduplicates if XSPE_ISEL_MXDX12 also includes mxgfx.lisp).
if("dev/gpu/nvgpu" IN_LIST XSPE_MACHINE_DEV_AREAS)
    list(APPEND XSPE_LISP ${XSPE_ISEL_MXGFX})
endif()
foreach(guest ${XSPE_GUESTS})
    xspe_pair_name(${guest} g)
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
        endif()
    endforeach()
endforeach()
# secondary model auto pairs declared inside a guest's pair file (the N64's RSP on x86-64: "rspx86" in
# mipsx86.lisp) so cmake/pairplans.cmake pre-dumps their plans into the kit alongside the guest's
if(NOT XSPE_MACHINE_INTERP)
    foreach(p ${XSPE_MACHINE_REC_MODEL_PAIRS})
        set(_g ${XSPE_REC_MODEL_GUEST_${p}})
        xspe_pair_name(${_g} _gn)
        xspe_pair_name(${XSPE_HOST} _hn)
        string(TOUPPER ${_gn}${_hn} _pname)
        string(TOUPPER ${p} _mname)
        if(XSPE_ISEL_${_pname} AND NOT p IN_LIST xspe_isel_host_pairs)
            list(APPEND xspe_isel_host_pairs ${p})
            set(XSPE_ISEL_${_mname} ${XSPE_ISEL_${_pname}})
            set(XSPE_ISEL_PAIR_ISAS_${p} ${_g} ${XSPE_HOST})
        endif()
    endforeach()
endif()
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
            foreach(guest ${XSPE_GUESTS})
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
