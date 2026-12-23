# SPDX-License-Identifier: GPL-3.0-or-later
# ctil's C is btil's (tools/btil/src, the bootstrap in C99), until ctil in Lisp passes the tests: this
# file builds it with ctil's Lisp files (lisp/), engines and resolutes, and the target ctil is its binary.
# serialize bulk ctil plan invocations under Ninja so parallel build steps never contend on CPU/GPU: here, for the
# build and for a project that is ctil alone (host/), whose steps name the pool too
set_property(GLOBAL APPEND PROPERTY JOB_POOLS isel_plan=1)
# XSPE_CTIL_GPU_BACKENDS: the back ends by which this build's ctil may open a GPU, in ctil itself (gpudisp.c), so that each
# of its runs has them: the build's steps, the tests, one by hand. ctil --gpu-backends LIST is one run's own
set(XSPE_CTIL_GPU_BACKENDS all CACHE STRING
    "the back ends ctil may open a GPU by: all, none, or a list with commas of vk,amdgpu,amdgpu_gfx9,d3dkmt_nv")
if(NOT XSPE_CTIL_GPU_BACKENDS MATCHES "^(all|none|(vk|amdgpu|amdgpu_gfx9|d3dkmt_nv)(,(vk|amdgpu|amdgpu_gfx9|d3dkmt_nv))*)$")
    message(FATAL_ERROR "XSPE_CTIL_GPU_BACKENDS=${XSPE_CTIL_GPU_BACKENDS} is none of all, none, or a list with commas of "
        "vk,amdgpu,amdgpu_gfx9,d3dkmt_nv")
endif()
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
    ${btil_src}/lower_cbc.c
    ${btil_src}/engine.c
    ${btil_src}/worker.c
    ${btil_src}/pool.c
    ${btil_src}/gpudisp.c
    ${btil_src}/prof.c
    ${btil_src}/digest.c
    ${btil_src}/runcache.c)
target_compile_options(ctil_objs PRIVATE -Wall -Wextra -Wno-unused-parameter)
set_property(SOURCE ${btil_src}/gpudisp.c APPEND PROPERTY COMPILE_DEFINITIONS "CTIL_GPU_BACKENDS=\"${XSPE_CTIL_GPU_BACKENDS}\"")
# pool.c: the pool of the resolutes' common ctilpool.h, on POSIX threads, and on Windows' own threads
target_include_directories(ctil_objs PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/resolute/common
    ${CMAKE_CURRENT_SOURCE_DIR}/resolute/vulkan)
if(NOT XSPE_TOOLS_CC STREQUAL "xcc")
    # ctil runs on the building system and takes its headers. In a build for Android XSPE_VULKAN_INCLUDE is the kit's,
    # the NDK's sysroot (cmake/android.cmake), in the cache from the second configure on: its libc headers refuse the
    # building system's compiler
    set(ctil_vk XSPE_VULKAN_INCLUDE)
    if(XSPE_PLATFORM STREQUAL "android")
        set(ctil_vk XSPE_CTIL_VULKAN_INCLUDE)
    endif()
    find_path(${ctil_vk} vulkan/vulkan.h HINTS "$ENV{VULKAN_SDK}/Include")
    if(${ctil_vk} AND (NOT DEFINED CACHE{XSPE_WITH_VULKAN} OR XSPE_WITH_VULKAN))
        target_include_directories(ctil_objs PRIVATE ${${ctil_vk}})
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
    target_compile_definitions(${name} PRIVATE CTIL_PRELUDE="${dir}/prelude.lisp" CTIL_CLSYMS="${dir}/clsyms.lisp" CTIL_HAVE_ID)
    target_include_directories(${name} PRIVATE ${CMAKE_CURRENT_BINARY_DIR})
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
set(ctil_engines egcore satcore fegcore fusecore regcore holecore stokecore mcacore matchcore covercore plancore ctilcore)
# XSPE_CTIL_GPU_CAL: a calibration of this machine's GPUs (ctil --gpu-calibrate FILE, or the target ctil_gpucal: its
# tools/ctil/gpucal.txt); the engines are lowered with GPU plans from it (below). Empty, the default: none
set(XSPE_CTIL_GPU_CAL "" CACHE FILEPATH "a calibration (ctil --gpu-calibrate) the engines' GPU plans come from; empty: none")
if(XSPE_CTIL_GPU_CAL AND XSPE_TOOLS_CC STREQUAL "xcc")
    message(FATAL_ERROR "XSPE_CTIL_GPU_CAL=${XSPE_CTIL_GPU_CAL} with XSPE_TOOLS_CC=xcc: an xcc ctil has no GPU plans")
endif()
set(ctil_engine_prefix_egcore egc)
set(ctil_engine_prefix_satcore satc)
set(ctil_engine_prefix_fegcore fegc)
set(ctil_engine_prefix_fusecore fusc)
set(ctil_engine_prefix_regcore regc)
set(ctil_engine_prefix_holecore hlc)
set(ctil_engine_prefix_stokecore stk)
set(ctil_engine_prefix_mcacore mcac)
set(ctil_engine_prefix_matchcore mtcc)
set(ctil_engine_prefix_covercore cvrc)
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
    ${PROJECT_SOURCE_DIR}/src/core/satfraig.lisp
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
    ${PROJECT_SOURCE_DIR}/src/core/matchcore.lisp)
set(ctil_engine_lisp_covercore
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${PROJECT_SOURCE_DIR}/src/core/covercore.lisp)
# plancore, the plan of an independent loop (lower.c's lw_independent asks it), prices with the cost model
# of the BUILD CPU, the one that runs ctil: cmake/hostcpu.cmake's XSPE_HOST_COST_CPU (not XSPE_COST_CPU,
# the model of the kit's host, which another build can set to another CPU), the model file as it is,
# with what it needs of core, and the pool's measured costs (src/core/cost/pool.lisp); its domains are a
# passplan table (src/core/passplan.lisp)
if(XSPE_HOST_COST_CPU STREQUAL "generic" OR NOT XSPE_HOST_COST_CPU)
    set(ctil_plan_model ${PROJECT_SOURCE_DIR}/src/core/cost/generic.lisp)
else()
    set(ctil_plan_model ${PROJECT_SOURCE_DIR}/src/isa/x86/package.lisp
        ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/${XSPE_HOST_COST_CPU}.lisp)
endif()
cmake_host_system_information(RESULT ctil_host_threads QUERY NUMBER_OF_LOGICAL_CORES)
if(NOT ctil_host_threads GREATER 0)
    set(ctil_host_threads 1)
endif()
set(ctil_engine_opts_plancore --set plnk-host-threads=${ctil_host_threads})
set(ctil_engine_lisp_plancore
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${PROJECT_SOURCE_DIR}/src/core/model.lisp
    ${PROJECT_SOURCE_DIR}/src/core/regs.lisp
    ${PROJECT_SOURCE_DIR}/src/core/regplace.lisp
    ${PROJECT_SOURCE_DIR}/src/core/cost.lisp
    ${ctil_plan_model}
    ${PROJECT_SOURCE_DIR}/src/core/cost/pool.lisp
    ${PROJECT_SOURCE_DIR}/src/core/passplan.lisp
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
# ctil's identity in the names of its caches (cmake/ctilid.cmake, docs/ctil.md "The input digest"): its C, the Lisp it
# loads first and its engines' Lisp, and the containers' bounds that a flag gives. Not in it, for they change no result:
# the compiler and its flags, the build CPU's cost model (plancore's, which picks a loop's plan) and the GPU's kernels
file(GLOB ctil_id_files CONFIGURE_DEPENDS ${btil_src}/*.c ${btil_src}/*.h ${btil_src}/*.inc ${btil_src}/*.def)
list(APPEND ctil_id_files ${CMAKE_CURRENT_SOURCE_DIR}/resolute/common/ctilrt.h ${CMAKE_CURRENT_SOURCE_DIR}/resolute/common/ctilpool.h
    ${CMAKE_CURRENT_SOURCE_DIR}/lisp/prelude.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lisp/clsyms.lisp)
foreach(engine ${ctil_engines})
    list(APPEND ctil_id_files ${ctil_engine_lisp_${engine}})
endforeach()
list(REMOVE_ITEM ctil_id_files ${ctil_plan_model})
list(REMOVE_DUPLICATES ctil_id_files)
set_property(GLOBAL PROPERTY xspe_ctil_id_files "${ctil_id_files}") # for eval_digest
string(TOUPPER "${CMAKE_BUILD_TYPE}" ctil_id_type)
string(REGEX MATCHALL "-DCTIL_[^ ;]+" ctil_id_options "${CMAKE_C_FLAGS} ${CMAKE_C_FLAGS_${ctil_id_type}}")
set(ctil_id ${CMAKE_CURRENT_BINARY_DIR}/ctilid.h)
add_custom_command(OUTPUT ${ctil_id}
    COMMAND ${CMAKE_COMMAND} "-DFILES=${ctil_id_files}" "-DOPTIONS=${ctil_id_options}" -DOUT=${ctil_id}
        -P ${PROJECT_SOURCE_DIR}/cmake/ctilid.cmake
    DEPENDS ${ctil_id_files} ${PROJECT_SOURCE_DIR}/cmake/ctilid.cmake
    COMMENT "ctil: its identity, from its sources"
    VERBATIM)
set_property(SOURCE ${btil_src}/paths.c APPEND PROPERTY OBJECT_DEPENDS ${ctil_id})
add_library(ctil_engines1 OBJECT ${btil_src}/engines0.c)
ctil_program(ctil1 ${CMAKE_CURRENT_SOURCE_DIR}/lisp ctil_engines1)
set(ctil_engines2_list "")
set(ctil_engines2_decl "")
foreach(engine ${ctil_engines})
    string(APPEND ctil_engines2_decl "extern const struct ctil_engine ctil_engine_${engine};\n")
    string(APPEND ctil_engines2_list "&ctil_engine_${engine}, ")
endforeach()
# the solver's identity in the names of its kept answers: its C with each loop serial, as the first stage lowers it, so
# with no plan of a loop, which the build's CPU prices
set(ctil_solver_c ${CMAKE_CURRENT_BINARY_DIR}/satcore-serial.c)
set(ctil_solver_id ${CMAKE_CURRENT_BINARY_DIR}/solverid.h)
add_custom_command(OUTPUT ${ctil_solver_id}
    COMMAND ctil1 --emit ${ctil_solver_c} --engine satcore --prefix satc --recognise --independent serial ${ctil_engine_lisp_satcore}
    COMMAND ${CMAKE_COMMAND} -DENGINE=${ctil_solver_c} -DOUT=${ctil_solver_id} -P ${PROJECT_SOURCE_DIR}/cmake/ctilid.cmake
    DEPENDS ctil1 ${ctil_engine_lisp_satcore} ${CMAKE_CURRENT_SOURCE_DIR}/lisp/prelude.lisp
        ${CMAKE_CURRENT_SOURCE_DIR}/lisp/clsyms.lisp ${PROJECT_SOURCE_DIR}/cmake/ctilid.cmake
    COMMENT "ctil: the solver's identity, from its serial C"
    VERBATIM)
set(ctil_solver_line "#include \"solverid.h\"\nconst char ctil_solver_id[] = CTIL_SOLVER_ID;\n")
set_property(SOURCE ${CMAKE_CURRENT_BINARY_DIR}/engines2.c ${CMAKE_CURRENT_BINARY_DIR}/engines3.c APPEND PROPERTY
    OBJECT_DEPENDS ${ctil_solver_id})
file(CONFIGURE OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/engines2.c CONTENT
    "/* Generated by tools/ctil/CMakeLists.txt: the engines of ctil's second stage. */\n#include \"engine.h\"\n\n${ctil_engines2_decl}\nconst struct ctil_engine *const ctil_engines[] = {${ctil_engines2_list}0};\n${ctil_solver_line}")
set(ctil_engines3_decl "${ctil_engines2_decl}extern const struct ctil_engine ctil_engine_kernplan;\nextern const struct ctil_engine ctil_engine_kerngfx9;\n")
set(ctil_engines3_list "${ctil_engines2_list}&ctil_engine_kernplan, &ctil_engine_kerngfx9, ")
file(CONFIGURE OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/engines3.c CONTENT
    "/* Generated by tools/ctil/CMakeLists.txt: the engines of ctil's third stage (including kernplan and kerngfx9). */\n#include \"engine.h\"\n\n${ctil_engines3_decl}\nconst struct ctil_engine *const ctil_engines[] = {${ctil_engines3_list}0};\n${ctil_solver_line}")
# CTIL_ENGINE_BUILD (engine.h): what turns an engine's C into code, for the names of answers kept past this ctil
# (%ENGINE-DIGEST): the compiler, the system, every flag, and the headers of the runtime. The tree's own folders are
# not in it, so that two trees built the same name an answer the same
set(ctil_engine_headers ${btil_src}/engine.h ${btil_src}/gpudisp.h ${CMAKE_CURRENT_SOURCE_DIR}/resolute/common/ctilrt.h)
get_directory_property(ctil_engine_flags COMPILE_OPTIONS)
get_directory_property(ctil_engine_defs COMPILE_DEFINITIONS)
string(TOUPPER "${CMAKE_BUILD_TYPE}" ctil_engine_config)
set(ctil_engine_build "${CMAKE_C_COMPILER_ID} ${CMAKE_C_COMPILER_VERSION} ${CMAKE_C_COMPILER_TARGET}
${CMAKE_SYSTEM_NAME} ${CMAKE_SYSTEM_PROCESSOR} ${CMAKE_SIZEOF_VOID_P} C${CMAKE_C_STANDARD} ${CMAKE_C_EXTENSIONS}
${CMAKE_C_FLAGS} ${CMAKE_C_FLAGS_${ctil_engine_config}} ${ctil_engine_flags} ${ctil_engine_defs} ${CMAKE_INTERPROCEDURAL_OPTIMIZATION}")
string(REPLACE "${PROJECT_BINARY_DIR}" "<build>" ctil_engine_build "${ctil_engine_build}")
string(REPLACE "${PROJECT_SOURCE_DIR}" "<source>" ctil_engine_build "${ctil_engine_build}")
foreach(header ${ctil_engine_headers})
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${header})
    file(SHA256 ${header} digest)
    string(APPEND ctil_engine_build "\n${digest}")
endforeach()
string(SHA256 ctil_engine_build "${ctil_engine_build}")
# ctil_stage(n lowerer table [extra...] [OPTS options... DEPS files...]): the engines' C as LOWERER lowers them (with
# OPTS, which read DEPS), the object library ctil_engines<n>
function(ctil_stage n lowerer table)
    cmake_parse_arguments(PARSE_ARGV 3 st "" "" "OPTS;DEPS")
    set(sources ${CMAKE_CURRENT_BINARY_DIR}/${table} ${st_UNPARSED_ARGUMENTS})
    foreach(engine ${ctil_engines})
        set(c ${CMAKE_CURRENT_BINARY_DIR}/engine-${engine}-${n}.c)
        add_custom_command(OUTPUT ${c}
            COMMAND $<TARGET_FILE:${lowerer}> --emit ${c} --engine ${engine} --prefix ${ctil_engine_prefix_${engine}}
                --recognise ${st_OPTS} ${ctil_engine_opts_${engine}} ${ctil_engine_lisp_${engine}}
            DEPENDS ${lowerer} ${ctil_engine_lisp_${engine}} ${CMAKE_CURRENT_SOURCE_DIR}/lisp/prelude.lisp
                ${CMAKE_CURRENT_SOURCE_DIR}/lisp/clsyms.lisp ${st_DEPS}
            COMMENT "ctil: engine ${engine} lowered by ${lowerer}, for stage ${n}"
            VERBATIM)
        # the lowered code's unused labels and the like, as a kit's (cmake/kit.cmake)
        set_source_files_properties(${c} PROPERTIES COMPILE_OPTIONS
            "-Wno-unused-variable;-Wno-unused-label;-Wno-unused-parameter;-Wno-unused-function;-Wno-unused-but-set-variable")
        list(APPEND sources ${c})
    endforeach()
    add_library(ctil_engines${n} OBJECT ${sources})
    target_compile_definitions(ctil_engines${n} PRIVATE "CTIL_ENGINE_BUILD=\"${ctil_engine_build}\"")
    target_include_directories(ctil_engines${n} PRIVATE ${btil_src} ${CMAKE_CURRENT_BINARY_DIR}
        ${CMAKE_CURRENT_SOURCE_DIR}/resolute/common)
endfunction()
ctil_stage(2 ctil1 engines2.c)
ctil_program(ctil2 ${CMAKE_CURRENT_SOURCE_DIR}/lisp ctil_engines2)

# kernplan (stage 2->3 only): ctil2 proves each compute target's core:grv plans once (cmake/grv*.lisp, cached via
# xspe_isplans_cache) and lowers tools/ctil/src/kernplan.lisp into engine-kernplan-3.c for ctil (leaving ctil1 /
# engines0.c and ctil2 untouched).
set(kernplan_lisp_base
    ${PROJECT_SOURCE_DIR}/src/core/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/bits.lisp
    ${PROJECT_SOURCE_DIR}/src/core/rules.lisp
    ${PROJECT_SOURCE_DIR}/src/core/float.lisp
    ${PROJECT_SOURCE_DIR}/src/core/fmode.lisp
    ${PROJECT_SOURCE_DIR}/src/core/decflt.lisp
    ${PROJECT_SOURCE_DIR}/src/core/fwide.lisp
    ${PROJECT_SOURCE_DIR}/src/core/vec.lisp
    ${PROJECT_SOURCE_DIR}/src/core/dag.lisp
    ${PROJECT_SOURCE_DIR}/src/core/flagbits.lisp
    ${PROJECT_SOURCE_DIR}/src/core/lanebits.lisp
    ${PROJECT_SOURCE_DIR}/src/core/crypto/aes.lisp
    ${PROJECT_SOURCE_DIR}/src/core/crypto/crc.lisp
    ${PROJECT_SOURCE_DIR}/src/core/undef.lisp
    ${PROJECT_SOURCE_DIR}/src/core/refusal.lisp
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
    ${PROJECT_SOURCE_DIR}/src/core/regplace.lisp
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
    ${PROJECT_SOURCE_DIR}/src/core/fmodelexact.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/egcore.lisp
    ${PROJECT_SOURCE_DIR}/src/core/satfraig.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/satcore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/fegcore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/fusecore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/regcore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/holecore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/stokecore.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/mcacore.lisp
    ${PROJECT_SOURCE_DIR}/src/core/matchcore.lisp
    ${PROJECT_SOURCE_DIR}/src/core/coverbatch.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/match.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/mca.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/placesat.lisp
    ${PROJECT_SOURCE_DIR}/src/core/laneplan.lisp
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
    ${PROJECT_SOURCE_DIR}/src/isel/carrysh.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/split.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/frontwide.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/glue.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/autopair.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/handles.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/host-gpu.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/spv.lisp
    ${PROJECT_SOURCE_DIR}/src/core/grv.lisp
    ${PROJECT_SOURCE_DIR}/src/core/grvexp.lisp
    ${PROJECT_SOURCE_DIR}/src/core/grvpass.lisp)
set(kernplan_spv_plans ${CMAKE_CURRENT_BINARY_DIR}/grvspvpl.lisp)
set(kernplan_isplans_args)
if(DEFINED xspe_isplans_cache)
    list(APPEND kernplan_isplans_args ${xspe_isplans_cache})
endif()
if(DEFINED XSPE_CTIL_WORKERS)
    list(APPEND kernplan_isplans_args -DWORKERS=${XSPE_CTIL_WORKERS})
endif()
set(kernplan_rdna_rt
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/model/gfx1036.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/state.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/defrdna.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/gen/fmt-rdna2.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/formats.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/gen/rdna2.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/encode.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/gfx.lisp)
set(kernplan_rdna_plans ${CMAKE_CURRENT_BINARY_DIR}/grvrdnapl.lisp)
set(kernplan_rdna_extra
    ${kernplan_rdna_rt}
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/decode.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/sem.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/gen/sem-rdna2.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/gen/unread-rdna2.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/cost.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/cost/amd/rdna2/navi22.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/rdna.lisp)
set(kernplan_sm89_rt
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/model/sm89.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sass128-state.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sass128-defsm.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/gen/sm89-enc.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sm89-enc64.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sasssch.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sm89-emit.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sassseq.lisp)
set(kernplan_adreno_rt
    ${PROJECT_SOURCE_DIR}/src/isa/adreno/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/adreno/model/a610.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/adreno/defregs.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/adreno/defir3.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/adreno/gen/ir3.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/adreno/ir3.lisp)
set(kernplan_adreno_plans ${CMAKE_CURRENT_BINARY_DIR}/grvadrenopl.lisp)
set(kernplan_adreno_extra
    ${kernplan_adreno_rt}
    ${PROJECT_SOURCE_DIR}/src/isa/adreno/alu.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/adreno/ir3sem.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/ir3.lisp)
set(kernplan_i915_rt
    ${PROJECT_SOURCE_DIR}/src/isa/i915/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/i915/devinfo.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/i915/model/cfl.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/i915/genxml.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/i915/defeu.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/i915/gen/eu.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/i915/euenc.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/i915/eusem.lisp)
set(kernplan_i915_plans ${CMAKE_CURRENT_BINARY_DIR}/grvi915pl.lisp)
set(kernplan_i915_extra
    ${kernplan_i915_rt}
    ${PROJECT_SOURCE_DIR}/src/isel/i915.lisp)
set(kernplan_nv_plans ${CMAKE_CURRENT_BINARY_DIR}/grvnvpl.lisp)
set(kernplan_nv_extra
    ${kernplan_sm89_rt}
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sass128-int.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sass128-pred.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sass128-io.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sass128-fpu.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sass128-fp64.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sass128-fp16.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sass128-ldst.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sass128-tex.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sass128-flow.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sass128-warp.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/sass128-tensor.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/cost/sm89.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/nvsass/cost.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/sm89.lisp)
# Generate all four kernplan grv back-end plan files in a single bulk ctil2 invocation:
# exact-float targets (SPIR-V, i915) first, then switch *grv-float-model* to :unsafe for RDNA and Adreno.
set(kernplan_bulk_base ${kernplan_lisp_base} ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp)
set(kernplan_bulk_manifest ${CMAKE_CURRENT_BINARY_DIR}/kernplan-plans.bulk)
set(_kp_m "")
string(APPEND _kp_m "OUT|${kernplan_spv_plans}\n")
string(APPEND _kp_m "LOAD|${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp\n")
string(APPEND _kp_m "SCRIPT|${PROJECT_SOURCE_DIR}/cmake/grvspv.lisp\n")
string(APPEND _kp_m "END\n")
string(APPEND _kp_m "OUT|${kernplan_i915_plans}\n")
foreach(_f IN LISTS kernplan_i915_extra)
    string(APPEND _kp_m "LOAD|${_f}\n")
endforeach()
string(APPEND _kp_m "SCRIPT|${PROJECT_SOURCE_DIR}/cmake/grvi915.lisp\n")
string(APPEND _kp_m "END\n")
string(APPEND _kp_m "OUT|${kernplan_nv_plans}\n")
foreach(_f IN LISTS kernplan_nv_extra)
    string(APPEND _kp_m "LOAD|${_f}\n")
endforeach()
string(APPEND _kp_m "SCRIPT|${PROJECT_SOURCE_DIR}/cmake/grvnv.lisp\n")
string(APPEND _kp_m "END\n")
string(APPEND _kp_m "OUT|${kernplan_rdna_plans}\n")
string(APPEND _kp_m "RELOAD|${PROJECT_SOURCE_DIR}/src/core/fmodelunsafe.lisp\n")
foreach(_f IN LISTS kernplan_rdna_extra)
    string(APPEND _kp_m "LOAD|${_f}\n")
endforeach()
string(APPEND _kp_m "SCRIPT|${PROJECT_SOURCE_DIR}/cmake/grvrdna.lisp\n")
string(APPEND _kp_m "END\n")
string(APPEND _kp_m "OUT|${kernplan_adreno_plans}\n")
foreach(_f IN LISTS kernplan_adreno_extra)
    string(APPEND _kp_m "LOAD|${_f}\n")
endforeach()
string(APPEND _kp_m "SCRIPT|${PROJECT_SOURCE_DIR}/cmake/grvadreno.lisp\n")
string(APPEND _kp_m "END\n")
set(_kp_prev "")
if(EXISTS "${kernplan_bulk_manifest}")
    file(READ "${kernplan_bulk_manifest}" _kp_prev)
endif()
if(NOT _kp_prev STREQUAL "${_kp_m}")
    file(WRITE "${kernplan_bulk_manifest}" "${_kp_m}")
endif()
add_custom_command(
    OUTPUT ${kernplan_spv_plans} ${kernplan_i915_plans} ${kernplan_nv_plans} ${kernplan_rdna_plans} ${kernplan_adreno_plans}
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil2> "-DBASE=${kernplan_bulk_base}"
        -DBULK=${kernplan_bulk_manifest} ${kernplan_isplans_args}
        -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    DEPENDS ctil2 ${kernplan_bulk_base}
        ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp
        ${kernplan_i915_extra} ${kernplan_nv_extra} ${kernplan_rdna_extra} ${kernplan_adreno_extra}
        ${PROJECT_SOURCE_DIR}/src/core/fmodelunsafe.lisp
        ${PROJECT_SOURCE_DIR}/cmake/grvspv.lisp ${PROJECT_SOURCE_DIR}/cmake/grvi915.lisp
        ${PROJECT_SOURCE_DIR}/cmake/grvnv.lisp
        ${PROJECT_SOURCE_DIR}/cmake/grvrdna.lisp ${PROJECT_SOURCE_DIR}/cmake/grvadreno.lisp
        ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake ${CMAKE_CURRENT_SOURCE_DIR}/lisp/prelude.lisp
        ${kernplan_bulk_manifest}
    COMMENT "ctil: grv plans for kernplan (spv, i915, rdna, adreno; bulk ctil2)"
    JOB_POOL isel_plan
    VERBATIM)
set(ctil_engine_lisp_kernplan
    ${kernplan_lisp_base}
    ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp
    ${kernplan_spv_plans}
    ${kernplan_rdna_rt}
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp
    ${kernplan_rdna_plans}
    ${kernplan_sm89_rt}
    ${PROJECT_SOURCE_DIR}/src/core/grvalloc.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvnv.lisp
    ${kernplan_nv_plans}
    ${kernplan_adreno_rt}
    ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp
    ${kernplan_adreno_plans}
    ${kernplan_i915_rt}
    ${PROJECT_SOURCE_DIR}/src/isel/grvi915.lisp
    ${kernplan_i915_plans}
    ${CMAKE_CURRENT_SOURCE_DIR}/src/kernbase.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/kernplan.lisp)
include(${PROJECT_SOURCE_DIR}/cmake/rsp.cmake)
set(kernplan_rsp ${CMAKE_CURRENT_BINARY_DIR}/kernplan.rsp)
xspe_write_rsp(${kernplan_rsp} ${ctil_engine_lisp_kernplan})
set(kernplan_c ${CMAKE_CURRENT_BINARY_DIR}/engine-kernplan-3.c)
add_custom_command(OUTPUT ${kernplan_c}
    COMMAND $<TARGET_FILE:ctil2> --emit ${kernplan_c} --engine kernplan --prefix krnp @${kernplan_rsp}
    DEPENDS ctil2 ${kernplan_rsp} ${ctil_engine_lisp_kernplan}
        ${CMAKE_CURRENT_SOURCE_DIR}/lisp/prelude.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lisp/clsyms.lisp
    COMMENT "ctil: engine kernplan lowered by ctil2, for stage 3"
    VERBATIM)
set_source_files_properties(${kernplan_c} PROPERTIES COMPILE_OPTIONS
    "-Wno-unused-variable;-Wno-unused-label;-Wno-unused-parameter;-Wno-unused-function;-Wno-unused-but-set-variable")

# kerngfx9 (stage 2->3 only): shares kernbase.lisp and ${kernplan_rdna_plans} with kernplan, compiled under
# src/isa/rdna/model/gfx90c.lisp (wave64) with prefix krng9 to avoid C symbol collision with kernplan.
set(kernplan_gfx9_rt
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/model/gfx90c.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/state.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/defrdna.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/gen/fmt-gfx9.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/formats.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/gen/gfx9.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/encode.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/gfx.lisp)
set(ctil_engine_lisp_kerngfx9
    ${kernplan_lisp_base}
    ${kernplan_gfx9_rt}
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp
    ${kernplan_rdna_plans}
    ${CMAKE_CURRENT_SOURCE_DIR}/src/kernbase.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/kerngfx9.lisp)
set(kerngfx9_rsp ${CMAKE_CURRENT_BINARY_DIR}/kerngfx9.rsp)
xspe_write_rsp(${kerngfx9_rsp} ${ctil_engine_lisp_kerngfx9})
set(kerngfx9_c ${CMAKE_CURRENT_BINARY_DIR}/engine-kerngfx9-3.c)
add_custom_command(OUTPUT ${kerngfx9_c}
    COMMAND $<TARGET_FILE:ctil2> --emit ${kerngfx9_c} --engine kerngfx9 --prefix krng9 @${kerngfx9_rsp}
    DEPENDS ctil2 ${kerngfx9_rsp} ${ctil_engine_lisp_kerngfx9}
        ${CMAKE_CURRENT_SOURCE_DIR}/lisp/prelude.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lisp/clsyms.lisp
    COMMENT "ctil: engine kerngfx9 lowered by ctil2, for stage 3"
    VERBATIM)
set_source_files_properties(${kerngfx9_c} PROPERTIES COMPILE_OPTIONS
    "-Wno-unused-variable;-Wno-unused-label;-Wno-unused-parameter;-Wno-unused-function;-Wno-unused-but-set-variable")

ctil_stage(3 ctil2 engines3.c ${kernplan_c} ${kerngfx9_c})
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
    set(ctil_incs ${btil_src} ${CMAKE_CURRENT_SOURCE_DIR}/resolute/common ${CMAKE_CURRENT_BINARY_DIR})
    add_custom_target(ctil_ids DEPENDS ${ctil_id} ${ctil_solver_id})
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
            DEFS "CTIL_PRELUDE=\"${dir}/prelude.lisp\"" "CTIL_CLSYMS=\"${dir}/clsyms.lisp\"" CTIL_NO_POOL CTIL_NO_GPU CTIL_HAVE_ID ${ctil_unix})
        add_dependencies(${name} ctil_ids)
    endforeach()
elseif(XSPE_CTIL_GPU_CAL)
    # the engines with build-time calibrated GPU plans, from XSPE_CTIL_GPU_CAL (ctil --gpu-calibrate, ctil_gpucal)
    ctil_program(ctil3 ${CMAKE_CURRENT_SOURCE_DIR}/lisp ctil_engines3)
    ctil_stage(4 ctil3 engines3.c ${kernplan_c} ${kerngfx9_c} OPTS --gpu-cal ${XSPE_CTIL_GPU_CAL} DEPS ${XSPE_CTIL_GPU_CAL})
    ctil_program(ctil ${CMAKE_CURRENT_SOURCE_DIR}/lisp ctil_engines4)
    ctil_program(ctil_moved ${CMAKE_CURRENT_BINARY_DIR}/moved ctil_engines4)
else()
    # Machine-independent multi-target engines (Phase 1.5 ruling 2(b)): ctil3 (which has kernplan and kerngfx9)
    # lowers the engines with --multi-target (no GPU probe at build time) into stage 4 so engine C is
    # bit-reproducible across machines while carrying CPU + multi-target GPU kernel blobs and loop facts for
    # dynamic runtime passplan.
    ctil_program(ctil3 ${CMAKE_CURRENT_SOURCE_DIR}/lisp ctil_engines3)
    ctil_stage(4 ctil3 engines3.c ${kernplan_c} ${kerngfx9_c} OPTS --multi-target)
    ctil_program(ctil ${CMAKE_CURRENT_SOURCE_DIR}/lisp ctil_engines4)
    ctil_program(ctil_moved ${CMAKE_CURRENT_BINARY_DIR}/moved ctil_engines4)
endif()

if(XSPE_ENABLE_TESTING)
    # the engines as the penultimate and final ctil stages lower them: the same C, the fixed point of a compiler
    # that compiles itself (ctil2 vs ctil on xcc; ctil3 vs ctil stage 4 under --multi-target or --gpu-cal).
    if(XSPE_TOOLS_CC STREQUAL "xcc")
        set(stages_ref 3)
        set(stages_opts)
    elseif(XSPE_CTIL_GPU_CAL)
        set(stages_ref 4)
        set(stages_opts --gpu-cal ${XSPE_CTIL_GPU_CAL})
    else()
        set(stages_ref 4)
        set(stages_opts --multi-target)
    endif()
    # (no run cache: the fixed point is a lowering that runs, not one kept from an earlier ctil's run)
    foreach(engine ${ctil_engines})
        # the stage's options and the engine's own (plancore's thread count), as ctil_stage gives them
        set(opts ${stages_opts} ${ctil_engine_opts_${engine}})
        add_test(NAME ctil_stages_${engine}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF -DENGINE=${engine}
                -DPREFIX=${ctil_engine_prefix_${engine}}
                "-DINPUT=${ctil_engine_lisp_${engine}}" -DREF=${CMAKE_CURRENT_BINARY_DIR}/engine-${engine}-${stages_ref}.c
                "-DOPTS=${opts}" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/stages/engine-${engine}-next.c
                -P ${CMAKE_CURRENT_SOURCE_DIR}/stages.cmake)
    endforeach()

    # the value word's encoding (tools/btil/src/value.h, config.h): each range's ends and a stride both ways
    add_executable(ctil_value_test tests/value_test.c)
    target_include_directories(ctil_value_test PRIVATE ${btil_src})
    add_test(NAME ctil_value COMMAND ctil_value_test)

    # the back ends that may open a GPU (ctil --gpu-backends): gpudisp.c against a machine of the test's own (open, ioctl
    # and dlopen are the test's), so it needs no GPU and touches none; and an unknown name is refused, named
    if(CMAKE_SYSTEM_NAME STREQUAL "Linux" AND NOT XSPE_TOOLS_CC STREQUAL "xcc")
        add_executable(ctil_gpubackends_test tests/gpubackends_test.c)
        target_include_directories(ctil_gpubackends_test PRIVATE ${btil_src} $<TARGET_PROPERTY:ctil_objs,INCLUDE_DIRECTORIES>)
        target_compile_definitions(ctil_gpubackends_test PRIVATE $<TARGET_PROPERTY:ctil_objs,COMPILE_DEFINITIONS>)
        target_link_libraries(ctil_gpubackends_test PRIVATE m Threads::Threads ${CMAKE_DL_LIBS})
        add_test(NAME ctil_gpubackends COMMAND ctil_gpubackends_test)
    endif()
    # (no mode after it: the option is refused before one is read, and a mode would want the run cache)
    add_test(NAME ctil_gpubackends_unknown COMMAND $<TARGET_FILE:ctil> --gpu-backends vk,glide)
    set_tests_properties(ctil_gpubackends_unknown PROPERTIES PASS_REGULAR_EXPRESSION
        "--gpu-backends vk,glide: 'glide' is none of all, none, or a list of vk,amdgpu,amdgpu_gfx9,d3dkmt_nv")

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
