# SPDX-License-Identifier: GPL-3.0-or-later
# the ISA's name in pair file names (src/isel/spuspv.lisp ...)
set(XSPE_PAIR_NAME_spirv spv)
# XSPE_COST_GPU: the SPIR-V cost model the build loads (cost/<vendor>/<family>/<chip>.lisp, a chip's, or
# cost/generic.lisp; docs/cost.md) when SPIR-V is a GPU host of the build, or when it is named (not auto); else gp108.
# auto (the default): the model of the build's Vulkan GPU (cmake/hostgpu.cmake),
# generic (the median of the measured cards) when it has none
include(${CMAKE_CURRENT_LIST_DIR}/../../../cmake/costauto.cmake)
xspe_cost_gpu_models(xspe_gpu_models ${CMAKE_CURRENT_LIST_DIR}/../../..)
set(xspe_spirv_cost gp108)
# a model named explicitly holds in a build without SPIR-V as a GPU host too (the tests pin theirs in a variable,
# tests/CMakeLists.txt): their printed GPU prices must not depend on whether the testing machine has a Vulkan GPU
if(NOT "spirv" IN_LIST XSPE_GPU_ISAS AND DEFINED XSPE_COST_GPU AND NOT XSPE_COST_GPU STREQUAL "auto"
   AND NOT XSPE_COST_GPU STREQUAL "")
    set(xspe_spirv_cost ${XSPE_COST_GPU})
    xspe_cost_gpu_known(${xspe_spirv_cost} ${CMAKE_CURRENT_LIST_DIR}/../../..)
endif()
if("spirv" IN_LIST XSPE_GPU_ISAS)
    set(XSPE_COST_GPU auto CACHE STRING
        "SPIR-V cost model: a chip's (src/isa/spirv/cost/<vendor>/<family>/<chip>.lisp), generic, or auto")
    set_property(CACHE XSPE_COST_GPU PROPERTY STRINGS auto ${xspe_gpu_models})
    set(xspe_spirv_cost ${XSPE_COST_GPU})
    if(xspe_spirv_cost STREQUAL "auto")
        if(NOT XSPE_HOST_COST_GPU)
            message(FATAL_ERROR "src/isa/spirv/files.cmake: no XSPE_HOST_COST_GPU (cmake/hostgpu.cmake)")
        endif()
        set(xspe_spirv_cost ${XSPE_HOST_COST_GPU})
    endif()
    xspe_cost_gpu_known(${xspe_spirv_cost} ${CMAKE_CURRENT_LIST_DIR}/../../..)
    # the build's own choice (the cache's; the tests pin theirs in a variable) said once, beside auto's
    get_property(xspe_gpu_said GLOBAL PROPERTY XSPE_COST_GPU_SAID)
    if(NOT xspe_gpu_said AND NOT "$CACHE{XSPE_COST_GPU}" STREQUAL "auto"
       AND NOT "$CACHE{XSPE_COST_GPU}" STREQUAL "${XSPE_HOST_COST_GPU}")
        set_property(GLOBAL PROPERTY XSPE_COST_GPU_SAID TRUE)
        message(STATUS "GPU cost model: $CACHE{XSPE_COST_GPU} (XSPE_COST_GPU); auto would take "
            "${XSPE_HOST_COST_GPU} (${XSPE_HOST_COST_GPU_WHY})")
    endif()
endif()
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/grammar.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gen/kinds.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gen/insts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gen/glsl450.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/int.lisp
    ${CMAKE_CURRENT_LIST_DIR}/flt.lisp
    ${CMAKE_CURRENT_LIST_DIR}/comp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ext450.lisp
    ${CMAKE_CURRENT_LIST_DIR}/math.lisp
    ${CMAKE_CURRENT_LIST_DIR}/env.lisp
    ${CMAKE_CURRENT_LIST_DIR}/glsl.lisp
    ${CMAKE_CURRENT_LIST_DIR}/module.lisp
    ${CMAKE_CURRENT_LIST_DIR}/group.lisp
    ${CMAKE_CURRENT_LIST_DIR}/image.lisp
    ${CMAKE_CURRENT_LIST_DIR}/device.lisp
    ${CMAKE_CURRENT_LIST_DIR}/coop.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ray.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vendor.lisp
    ${CMAKE_CURRENT_LIST_DIR}/avc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/emit.lisp
    ${CMAKE_CURRENT_LIST_DIR}/opt.lisp
    ${CMAKE_CURRENT_LIST_DIR}/shade.lisp
    ${CMAKE_CURRENT_LIST_DIR}/cost/${xspe_gpu_models_${xspe_spirv_cost}}
    ${CMAKE_CURRENT_LIST_DIR}/cost.lisp
    ${CMAKE_CURRENT_LIST_DIR}/costk.lisp
    ${CMAKE_CURRENT_LIST_DIR}/departures.lisp
    ${CMAKE_CURRENT_LIST_DIR}/decode.lisp)
# the host layer's family (src/isel/files.cmake): the scalar GPU hosts share the guest view of src/isel/host-gpu.lisp
set(XSPE_ISEL_FAMILY_spirv gpu)
