# SPDX-License-Identifier: GPL-3.0-or-later
# Compiles GRVSM89 shaders into nvgrv loaders, emits C with present_grv_hw.lisp,
# and verifies live Linux SM75/SM86/SM89 GPU execution via present-nv-dispatch-grv-bytes (skipping on Pascal
# until its SASS encodings are described).
cmake_minimum_required(VERSION 3.28)
if(CTIL_OPTS)
    list(APPEND CTIL ${CTIL_OPTS})
endif()
include(${CMAKE_CURRENT_LIST_DIR}/../../caches.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/../../prefix.cmake)
file(MAKE_DIRECTORY "${OUT}")
separate_arguments(GEN_INPUT)
separate_arguments(INPUT)
# the kernels for SM75 and later (GEN_INPUT), then for Pascal (GEN61_INPUT): the runner takes the device's
separate_arguments(GEN61_INPUT)
foreach(g GEN GEN61)
    execute_process(COMMAND ${CTIL} --eval ${ctil_cache_args} ${CTIL_GEN_OPTS} ${${g}_INPUT}
        OUTPUT_FILE ${OUT}/present_grv_kernels_${g}.lisp ERROR_VARIABLE gen_err RESULT_VARIABLE rc)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "present_grv_hw ${g} failed (${rc}): ${gen_err}")
    endif()
endforeach()
execute_process(COMMAND ${CTIL} --emit ${OUT}/nvrm_present_grv_hw.c ${ctil_cache_args} ${ctil_prefix}
    -R ${host_res},nvrm,screen ${INPUT} ${OUT}/present_grv_kernels_GEN.lisp ${OUT}/present_grv_kernels_GEN61.lisp ${RUNNER}
    OUTPUT_VARIABLE emit_out ERROR_VARIABLE emit_err RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "ctil --emit nvrm_present_grv_hw.c failed (${rc}): ${emit_err}${emit_out}")
endif()
xspe_cc_build(${OUT}/nvrm_present_grv_hw${host_exe}
    FLAGS -std=c99 -O2 -Wall -Wextra -Werror ${cc_prefix} -DCTIL_WIN_SYSTEM=0 -DCTIL_WIN_N=1 -DCTIL_SCREENS=1
        ${host_inc} -I${RT}/nvrm -I${RT}/screen -I${RT}/window -Wno-unused-variable
        -Wno-unused-label -Wno-unused-parameter -Wno-unused-function -Wno-unused-but-set-variable
    SOURCES ${RT}/nvrm/nvrm.c ${RT}/screen/screen.c ${host_src}
        ${OUT}/nvrm_present_grv_hw.c
    LINK ${host_libs})
execute_process(COMMAND ${OUT}/nvrm_present_grv_hw${host_exe} OUTPUT_VARIABLE run_out ERROR_VARIABLE run_err RESULT_VARIABLE rc)
message(STATUS "${run_out}${run_err}")
if(NOT rc EQUAL 0 OR "${run_out}" MATCHES "nvrm_present_grv_hw: FAIL")
    message(FATAL_ERROR "nvrm_present_grv_hw failed (${rc}):\n${run_out}${run_err}")
endif()
if(NOT "${run_out}" MATCHES "SKIP: " AND NOT "${run_out}" MATCHES "nvrm_present_grv_hw: PASS")
    message(FATAL_ERROR "nvrm_present_grv_hw unexpected output:\n${run_out}${run_err}")
endif()
