# SPDX-License-Identifier: GPL-3.0-or-later
# Compiles GRVSM89 shaders into nvgrv loaders, emits C with present_grv_hw.lisp,
# and verifies live RTX 4090 GPU execution via present-nv-dispatch-grv-bytes.
cmake_minimum_required(VERSION 3.28)
if(CTIL_OPTS)
    list(APPEND CTIL ${CTIL_OPTS})
endif()
include(${CMAKE_CURRENT_LIST_DIR}/../../caches.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/../../prefix.cmake)
file(MAKE_DIRECTORY "${OUT}")
separate_arguments(GEN_INPUT)
separate_arguments(INPUT)
execute_process(COMMAND ${CTIL} --eval ${ctil_cache_args} ${CTIL_GEN_OPTS} ${GEN_INPUT}
    OUTPUT_FILE ${OUT}/present_grv_kernels.lisp ERROR_VARIABLE gen_err RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "present_grv_hw_gen failed (${rc}): ${gen_err}")
endif()
execute_process(COMMAND ${CTIL} --emit ${OUT}/d3dkmt_present_grv_hw.c ${ctil_cache_args} ${ctil_prefix}
    -R ${host_res},d3dkmt,d3dkmt_nv,screen ${INPUT} ${OUT}/present_grv_kernels.lisp ${RUNNER}
    OUTPUT_VARIABLE emit_out ERROR_VARIABLE emit_err RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "ctil --emit present_grv_hw.c failed (${rc}): ${emit_err}${emit_out}")
endif()
xspe_cc_build(${OUT}/d3dkmt_present_grv_hw${host_exe}
    FLAGS -std=c99 -O2 -Wall -Wextra -Werror ${cc_prefix} -DCTIL_WIN_SYSTEM=0 -DCTIL_WIN_N=1 -DCTIL_SCREENS=1
        ${host_inc} -I${RT}/d3dkmt -I${RT}/d3dkmt_nv -I${RT}/screen -I${RT}/window -Wno-unused-variable
        -Wno-unused-label -Wno-unused-parameter -Wno-unused-function -Wno-unused-but-set-variable
    SOURCES ${RT}/d3dkmt/d3dkmt.c ${RT}/d3dkmt_nv/d3dkmt_nv.c ${RT}/screen/screen.c ${host_src}
        ${OUT}/d3dkmt_present_grv_hw.c
    LINK ${host_libs})
execute_process(COMMAND ${OUT}/d3dkmt_present_grv_hw${host_exe} OUTPUT_VARIABLE run_out ERROR_VARIABLE run_err RESULT_VARIABLE rc)
message(STATUS "${run_out}${run_err}")
if(NOT rc EQUAL 0 OR "${run_out}" MATCHES "d3dkmt_nv_present_grv_hw: FAIL")
    message(FATAL_ERROR "d3dkmt_nv_present_grv_hw failed (${rc}):\n${run_out}${run_err}")
endif()
if(NOT "${run_out}" MATCHES "SKIP: " AND NOT "${run_out}" MATCHES "d3dkmt_nv_present_grv_hw: PASS")
    message(FATAL_ERROR "d3dkmt_nv_present_grv_hw unexpected output:\n${run_out}${run_err}")
endif()
