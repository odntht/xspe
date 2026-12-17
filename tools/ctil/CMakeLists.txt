# SPDX-License-Identifier: GPL-3.0-or-later
# ctil's C is btil's (tools/btil/src, the bootstrap in C99), until ctil in Lisp passes the tests: this
# file builds it with ctil's Lisp files (lisp/), engines and resolutes, and the target ctil is its binary.
if(CMAKE_CROSSCOMPILING)
    # a cross build runs a ctil of the building machine (host.cmake) and makes none for the target
    include(${CMAKE_CURRENT_SOURCE_DIR}/host.cmake)
    return()
endif()
set(btil_src ${PROJECT_SOURCE_DIR}/tools/btil/src)
# Every source but the one that says where the tree's Lisp files are (paths.c), compiled once: ctil is
# these and its paths, and ctil_moved the same ctil with the Lisp files somewhere else, as another tree's
# ctil is (eval_digest, eval_runcache: a cache serves both)
add_library(ctil_objs OBJECT
    ${btil_src}/main.c
    ${btil_src}/obj.c
    ${btil_src}/names.c
    ${btil_src}/ival.c
    ${btil_src}/reader.c
    ${btil_src}/print.c
    ${btil_src}/eval.c
    ${btil_src}/builtin.c
    ${btil_src}/lower.c
    ${btil_src}/engine.c
    ${btil_src}/worker.c
    ${btil_src}/pool.c
    ${btil_src}/gpudisp.c
    ${btil_src}/prof.c
    ${btil_src}/digest.c
    ${btil_src}/runcache.c)
target_compile_options(ctil_objs PRIVATE -Wall -Wextra -Wno-unused-parameter)
# pool.c: the pool of the resolutes' common ctilpool.h, on POSIX threads, and on Windows' own threads
target_include_directories(ctil_objs PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/resolute/common
    ${CMAKE_CURRENT_SOURCE_DIR}/resolute/vulkan)
if(NOT XSPE_TOOLS_CC STREQUAL "xcc")
    find_path(XSPE_VULKAN_INCLUDE vulkan/vulkan.h HINTS "$ENV{VULKAN_SDK}/Include")
    if(XSPE_VULKAN_INCLUDE AND (NOT DEFINED CACHE{XSPE_WITH_VULKAN} OR XSPE_WITH_VULKAN))
        target_include_directories(ctil_objs PRIVATE ${XSPE_VULKAN_INCLUDE})
        target_compile_definitions(ctil_objs PRIVATE CTIL_HAVE_VULKAN_H=1)
    endif()
endif()
if(UNIX)
    set(THREADS_PREFER_PTHREAD_FLAG ON)
    find_package(Threads REQUIRED)
endif()
# ctil_program(name dir engines): the ctil that loads DIR's prelude.lisp and clsyms.lisp first, with the
# engines of the object library ENGINES
function(ctil_program name dir engines)
    add_executable(${name} $<TARGET_OBJECTS:ctil_objs> $<TARGET_OBJECTS:${engines}> ${btil_src}/paths.c)
    target_compile_options(${name} PRIVATE -Wall -Wextra)
    target_compile_definitions(${name} PRIVATE CTIL_PRELUDE="${dir}/prelude.lisp" CTIL_CLSYMS="${dir}/clsyms.lisp")
    if(WIN32)
        # Match POSIX 8 MiB default stack; Windows defaults to 1 MiB, which
        # overflows during deep recursive tree-cover searches (e.g. SPU FREST).
        if(MSVC)
            target_link_options(${name} PRIVATE /STACK:8388608)
        else()
            target_link_options(${name} PRIVATE -Wl,--stack,8388608)
        endif()
    else()
        target_link_libraries(${name} PRIVATE m Threads::Threads ${CMAKE_DL_LIBS})
    endif()
endfunction()

# The engines (docs/ctil.md, "Engines"): ctil's own parts written in the static subset, which ctil lowers into
# itself. ctil1 has none and lowers them into ctil2; ctil2 lowers them into ctil, the one every other step runs
# (an unoptimised ctil is molasses to run, so ctil gives itself its own optimisations). Each engine: its
# name, the C prefix of its lowered code and the Lisp files it is lowered from, in load order.
set(ctil_engines egcore satcore fegcore fusecore regcore holecore stokecore mcacore matchcore plancore ctilcore)
set(ctil_engine_prefix_egcore egc)
set(ctil_engine_prefix_satcore satc)
set(ctil_engine_prefix_fegcore fegc)
set(ctil_engine_prefix_fusecore fusc)
set(ctil_engine_prefix_regcore regc)
set(ctil_engine_prefix_holecore hlc)
set(ctil_engine_prefix_stokecore stk)
set(ctil_engine_prefix_mcacore mcac)
set(ctil_engine_prefix_matchcore mtcc)
set(ctil_engine_prefix_plancore plnc)
set(ctil_engine_prefix_ctilcore ctc)
set(ctil_engine_lisp_egcore
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/egcore.lisp)
set(ctil_engine_lisp_satcore
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${PROJECT_SOURCE_DIR}/src/core/par.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/satcore.lisp)
set(ctil_engine_lisp_fegcore
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/fegcore.lisp)
set(ctil_engine_lisp_fusecore
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/fusecore.lisp)
set(ctil_engine_lisp_regcore
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/regcore.lisp)
set(ctil_engine_lisp_holecore
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/holecore.lisp)
set(ctil_engine_lisp_stokecore
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/stokecore.lisp)
set(ctil_engine_lisp_mcacore
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/mcacore.lisp)
set(ctil_engine_lisp_matchcore
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${PROJECT_SOURCE_DIR}/src/core/par.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/matchcore.lisp)
# plancore, the plan of an independent loop (lower.c's lw_independent asks it), prices with the cost model
# of the BUILD CPU, the one that runs ctil: cmake/hostcpu.cmake's XSPE_HOST_COST_CPU (not XSPE_COST_CPU,
# the model of the kit's host, which another build can set to another CPU), the model file as it is,
# with what it needs of core, and the pool's measured costs (src/core/cost/pool.lisp)
if(XSPE_HOST_COST_CPU STREQUAL "generic" OR NOT XSPE_HOST_COST_CPU)
    set(ctil_plan_model ${PROJECT_SOURCE_DIR}/src/core/cost/generic.lisp)
else()
    set(ctil_plan_model ${PROJECT_SOURCE_DIR}/src/isa/x86/package.lisp
        ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/${XSPE_HOST_COST_CPU}.lisp)
endif()
set(ctil_engine_lisp_plancore
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${PROJECT_SOURCE_DIR}/src/core/model.lisp
    ${PROJECT_SOURCE_DIR}/src/core/regs.lisp
    ${PROJECT_SOURCE_DIR}/src/core/cost.lisp
    ${ctil_plan_model}
    ${PROJECT_SOURCE_DIR}/src/core/cost/pool.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/plancore.lisp)
# ctil in Lisp (tools/ctil/src): its heap, its reader into it and its printer
set(ctil_engine_lisp_ctilcore
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/package.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/heap.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/ival.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/read.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/rdnum.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/print.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/eval.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/evprim.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/evseq.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/evfmt.lisp)
add_library(ctil_engines1 OBJECT ${btil_src}/engines0.c)
ctil_program(ctil1 ${CMAKE_CURRENT_SOURCE_DIR}/lisp ctil_engines1)
set(ctil_engines2_list "")
set(ctil_engines2_decl "")
foreach(engine ${ctil_engines})
    string(APPEND ctil_engines2_decl "extern const struct ctil_engine ctil_engine_${engine};\n")
    string(APPEND ctil_engines2_list "&ctil_engine_${engine}, ")
endforeach()
file(CONFIGURE OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/engines2.c CONTENT
    "/* Generated by tools/ctil/CMakeLists.txt: the engines of ctil's second stage. */\n#include \"engine.h\"\n\n${ctil_engines2_decl}\nconst struct ctil_engine *const ctil_engines[] = {${ctil_engines2_list}0};\n")
set(ctil_engines3_decl "${ctil_engines2_decl}extern const struct ctil_engine ctil_engine_grvkern;\n")
set(ctil_engines3_list "${ctil_engines2_list}&ctil_engine_grvkern, ")
file(CONFIGURE OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/engines3.c CONTENT
    "/* Generated by tools/ctil/CMakeLists.txt: the engines of ctil's third stage (including grvkern). */\n#include \"engine.h\"\n\n${ctil_engines3_decl}\nconst struct ctil_engine *const ctil_engines[] = {${ctil_engines3_list}0};\n")
# ctil_stage(n lowerer table [extra...]): the engines' C as LOWERER lowers them, the object library ctil_engines<n>
function(ctil_stage n lowerer table)
    set(sources ${CMAKE_CURRENT_BINARY_DIR}/${table} ${ARGN})
    foreach(engine ${ctil_engines})
        set(c ${CMAKE_CURRENT_BINARY_DIR}/engine-${engine}-${n}.c)
        add_custom_command(OUTPUT ${c}
            COMMAND $<TARGET_FILE:${lowerer}> --emit ${c} --engine ${engine} --prefix ${ctil_engine_prefix_${engine}}
                ${ctil_engine_lisp_${engine}}
            DEPENDS ${lowerer} ${ctil_engine_lisp_${engine}} ${CMAKE_CURRENT_SOURCE_DIR}/lisp/prelude.lisp
                ${CMAKE_CURRENT_SOURCE_DIR}/lisp/clsyms.lisp
            COMMENT "ctil: engine ${engine} lowered by ${lowerer}, for stage ${n}"
            VERBATIM)
        # the lowered code's unused labels and the like, as a kit's (cmake/kit.cmake)
        set_source_files_properties(${c} PROPERTIES COMPILE_OPTIONS
            "-Wno-unused-variable;-Wno-unused-label;-Wno-unused-parameter;-Wno-unused-function;-Wno-unused-but-set-variable")
        list(APPEND sources ${c})
    endforeach()
    add_library(ctil_engines${n} OBJECT ${sources})
    target_include_directories(ctil_engines${n} PRIVATE ${btil_src}
        ${CMAKE_CURRENT_SOURCE_DIR}/resolute/common)
endfunction()
ctil_stage(2 ctil1 engines2.c)
ctil_program(ctil2 ${CMAKE_CURRENT_SOURCE_DIR}/lisp ctil_engines2)

# grvkern (stage 2->3 only): ctil2 proves grvspv's plans once (cmake/grvspv.lisp) and lowers tools/ctil/src/grvkern.lisp
# into engine-grvkern-3.c for ctil (leaving ctil1 / engines0.c and ctil2 untouched).
set(grvkern_lisp_base
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/bits.lisp
    ${PROJECT_SOURCE_DIR}/src/core/rules.lisp
    ${PROJECT_SOURCE_DIR}/src/core/float.lisp
    ${PROJECT_SOURCE_DIR}/src/core/fmode.lisp
    ${PROJECT_SOURCE_DIR}/src/core/decflt.lisp
    ${PROJECT_SOURCE_DIR}/src/core/fwide.lisp
    ${PROJECT_SOURCE_DIR}/src/core/vec.lisp
    ${PROJECT_SOURCE_DIR}/src/core/crypto/aes.lisp
    ${PROJECT_SOURCE_DIR}/src/core/crypto/crc.lisp
    ${PROJECT_SOURCE_DIR}/src/core/undef.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${PROJECT_SOURCE_DIR}/src/core/native.lisp
    ${PROJECT_SOURCE_DIR}/src/core/console.lisp
    ${PROJECT_SOURCE_DIR}/src/core/worker.lisp
    ${PROJECT_SOURCE_DIR}/src/core/par.lisp
    ${PROJECT_SOURCE_DIR}/src/core/mem.lisp
    ${PROJECT_SOURCE_DIR}/src/core/isa.lisp
    ${PROJECT_SOURCE_DIR}/src/core/model.lisp
    ${PROJECT_SOURCE_DIR}/src/core/abi.lisp
    ${PROJECT_SOURCE_DIR}/src/core/regs.lisp
    ${PROJECT_SOURCE_DIR}/src/core/lock.lisp
    ${PROJECT_SOURCE_DIR}/src/core/exc.lisp
    ${PROJECT_SOURCE_DIR}/src/core/flow.lisp
    ${PROJECT_SOURCE_DIR}/src/core/call.lisp
    ${PROJECT_SOURCE_DIR}/src/core/analysis.lisp
    ${PROJECT_SOURCE_DIR}/src/core/rtti.lisp
    ${PROJECT_SOURCE_DIR}/src/core/hook.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sigmatch.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/gfx.lisp
    ${PROJECT_SOURCE_DIR}/src/core/callplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/audio/audio.lisp
    ${PROJECT_SOURCE_DIR}/src/core/audio/audfm.lisp
    ${PROJECT_SOURCE_DIR}/src/core/audio/audmix.lisp
    ${PROJECT_SOURCE_DIR}/src/core/audio/audwt.lisp
    ${PROJECT_SOURCE_DIR}/src/core/texfmt.lisp
    ${PROJECT_SOURCE_DIR}/src/core/shade.lisp
    ${PROJECT_SOURCE_DIR}/src/core/cost.lisp
    ${PROJECT_SOURCE_DIR}/src/core/cost/generic.lisp
    ${PROJECT_SOURCE_DIR}/src/core/passplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/gpustate.lisp
    ${PROJECT_SOURCE_DIR}/src/core/bus.lisp
    ${PROJECT_SOURCE_DIR}/src/core/wait.lisp
    ${PROJECT_SOURCE_DIR}/src/core/pt.lisp
    ${PROJECT_SOURCE_DIR}/src/core/kmd.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/grammar.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/gen/kinds.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/gen/insts.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/gen/glsl450.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/sem.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/int.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/flt.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/comp.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/mem.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/ext450.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/math.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/env.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/glsl.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/module.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/group.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/image.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/device.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/coop.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/ray.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/vendor.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/avc.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/emit.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/opt.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/shade.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/cost/generic.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/cost.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/costk.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/fmodelexact.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/egcore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/satcore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/fegcore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/fusecore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/regcore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/holecore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/stokecore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/mcacore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/matchcore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/match.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/mca.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/regclass.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/placesat.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/scoreboard.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/tile.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/subadd.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/flagarith.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/fclass.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/symexec.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/guest.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/host.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/joincover.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/zeroreg.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/poly.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/fexact.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/fnan.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/ffnan.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/fpflags.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/prove.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/lanes.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/permute.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/slotmodel.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/opmatch.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/feg.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/fuse.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/region.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/rules.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/holes.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/bytefn.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/gf2.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/stoke.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/verify.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/port.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/egraph.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/synth.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/branchsel.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/search.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/pair.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/flagview.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/front.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/frontflow.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/frontmem.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/seeds.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/writeplan.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/liveness.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/carrysh.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/flagfuse.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/split.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/frontwide.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/glue.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/autopair.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/handles.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/host-gpu.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/spv.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grv.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvexp.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvpass.lisp)
set(grvkern_plans ${CMAKE_CURRENT_BINARY_DIR}/grvspvpl.lisp)
set(grvkern_plans_in ${grvkern_lisp_base}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp)
set(grvkern_isplans_args)
if(DEFINED xspe_isplans_cache)
    list(APPEND grvkern_isplans_args ${xspe_isplans_cache})
endif()
if(DEFINED XSPE_CTIL_WORKERS)
    list(APPEND grvkern_isplans_args -DWORKERS=${XSPE_CTIL_WORKERS})
endif()
add_custom_command(OUTPUT ${grvkern_plans}
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil2> "-DINPUT=${grvkern_plans_in}"
        -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvspv.lisp -DOUT=${grvkern_plans}
        ${grvkern_isplans_args} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    DEPENDS ctil2 ${grvkern_plans_in} ${PROJECT_SOURCE_DIR}/cmake/grvspv.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    COMMENT "ctil: grvspv plans for grvkern (ctil2)"
    VERBATIM)
set(ctil_engine_lisp_grvkern
    ${grvkern_lisp_base}
    ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp
    ${grvkern_plans}
    ${CMAKE_CURRENT_SOURCE_DIR}/src/grvkern.lisp)
include(${PROJECT_SOURCE_DIR}/cmake/rsp.cmake)
set(grvkern_rsp ${CMAKE_CURRENT_BINARY_DIR}/grvkern.rsp)
xspe_write_rsp(${grvkern_rsp} ${ctil_engine_lisp_grvkern})
set(grvkern_c ${CMAKE_CURRENT_BINARY_DIR}/engine-grvkern-3.c)
add_custom_command(OUTPUT ${grvkern_c}
    COMMAND $<TARGET_FILE:ctil2> --emit ${grvkern_c} --engine grvkern --prefix grvk @${grvkern_rsp}
    DEPENDS ctil2 ${grvkern_rsp} ${ctil_engine_lisp_grvkern}
        ${CMAKE_CURRENT_SOURCE_DIR}/lisp/prelude.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lisp/clsyms.lisp
    COMMENT "ctil: engine grvkern lowered by ctil2, for stage 3"
    VERBATIM)
set_source_files_properties(${grvkern_c} PROPERTIES COMPILE_OPTIONS
    "-Wno-unused-variable;-Wno-unused-label;-Wno-unused-parameter;-Wno-unused-function;-Wno-unused-but-set-variable")

ctil_stage(3 ctil2 engines3.c ${grvkern_c})
configure_file(lisp/prelude.lisp moved/prelude.lisp COPYONLY)
configure_file(lisp/clsyms.lisp moved/clsyms.lisp COPYONLY)
if(XSPE_TOOLS_CC STREQUAL "xcc")
    # XSPE_TOOLS_CC=xcc (cmake/kitcc.cmake): ctil and ctil_moved are the third stage's C made by xcc
    # (cmake/toolscc.cmake); ctil2, the same program by the build's C compiler, lowers what they are made with
    # (tools/cbcaot)
    include(${PROJECT_SOURCE_DIR}/cmake/toolscc.cmake)
    get_target_property(srcs ctil_objs SOURCES)
    get_target_property(engines ctil_engines3 SOURCES)
    set(ctil_c)
    foreach(f ${srcs} ${engines} ${btil_src}/paths.c)
        if(f MATCHES "\\.c$")
            cmake_path(ABSOLUTE_PATH f BASE_DIRECTORY ${CMAKE_CURRENT_SOURCE_DIR})
            list(APPEND ctil_c ${f})
        endif()
    endforeach()
    set(ctil_incs ${btil_src} ${CMAKE_CURRENT_SOURCE_DIR}/resolute/common)
    # what the build's C compiler defines on a unix host, xcc does not: ctil's worker processes and run cache,
    # and on Linux the workers' end with ctil
    set(ctil_unix)
    if(UNIX)
        list(APPEND ctil_unix __unix__)
    endif()
    if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
        list(APPEND ctil_unix __linux__)
    endif()
    foreach(name ctil ctil_moved)
        if(name STREQUAL "ctil")
            set(dir ${CMAKE_CURRENT_SOURCE_DIR}/lisp)
        else()
            set(dir ${CMAKE_CURRENT_BINARY_DIR}/moved)
        endif()
        xspe_tools_cc_program(${name} xcc SRCS ${ctil_c} INCS ${ctil_incs}
            DEFS "CTIL_PRELUDE=\"${dir}/prelude.lisp\"" "CTIL_CLSYMS=\"${dir}/clsyms.lisp\"" CTIL_NO_POOL ${ctil_unix})
    endforeach()
else()
    ctil_program(ctil ${CMAKE_CURRENT_SOURCE_DIR}/lisp ctil_engines3)
    ctil_program(ctil_moved ${CMAKE_CURRENT_BINARY_DIR}/moved ctil_engines3)
endif()

if(XSPE_ENABLE_TESTING)
    # the engines as ctil1 and ctil2 lower them: the same C while the lowering itself uses no engine
    foreach(engine ${ctil_engines})
        add_test(NAME ctil_stages_${engine}
            COMMAND ${CMAKE_COMMAND} -E compare_files ${CMAKE_CURRENT_BINARY_DIR}/engine-${engine}-2.c
                ${CMAKE_CURRENT_BINARY_DIR}/engine-${engine}-3.c)
    endforeach()

    # the value word's encoding (tools/btil/src/value.h, config.h): each range's ends and a stride both ways
    add_executable(ctil_value_test tests/value_test.c)
    target_include_directories(ctil_value_test PRIVATE ${btil_src})
    add_test(NAME ctil_value COMMAND ctil_value_test)

    # a frame's hand-over to the display's thread (resolute/vulkan/handover.h): a put never waits for the display,
    # and the frames put while one is shown are one show
    find_package(Threads)
    if(Threads_FOUND)
        add_executable(present_handover_test ${PROJECT_SOURCE_DIR}/tests/present/handover_test.c)
        target_include_directories(present_handover_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/resolute/vulkan)
        target_link_libraries(present_handover_test PRIVATE Threads::Threads)
        add_test(NAME present_handover COMMAND present_handover_test)
    endif()
endif()
