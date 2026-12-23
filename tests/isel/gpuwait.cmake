# SPDX-License-Identifier: GPL-3.0-or-later
# A wait for a GPU that never ends (gpuwait_run.c): built with gpudisp.c and run on lavapipe, Mesa's Vulkan on the CPU, whose
# driver file is the only one that the loader is given. No such driver: skipped, never another device.
# cmake -DRUNNER=<gpuwait_run.c> -DBTIL=<dir> -DRT=<dir> -DVKRES=<dir> -DVKINC=<dir> -DOUT=<dir> -P gpuwait.cmake
cmake_minimum_required(VERSION 3.28)
include(${CMAKE_CURRENT_LIST_DIR}/../caches.cmake)
file(GLOB icds /usr/share/vulkan/icd.d/lvp_icd*.json /usr/local/share/vulkan/icd.d/lvp_icd*.json)
if(NOT icds)
    message("SKIP: no lavapipe (lvp_icd*.json)")
    return()
endif()
# all of them: a machine may have a 32-bit one too, and the loader passes by what is not this program's
list(JOIN icds ":" icds)
set(ENV{VK_DRIVER_FILES} "${icds}")
set(ENV{VK_ICD_FILENAMES} "${icds}")
unset(ENV{VK_ADD_DRIVER_FILES})
file(MAKE_DIRECTORY ${OUT})
xspe_cc_build(${OUT}/gpuwait_run
    FLAGS -std=gnu99 -O2 -Wall -Wextra -Werror -Wno-unused-parameter -Wno-unused-function -DCTIL_HAVE_VULKAN_H=1
          "-DCTIL_GPU_BACKENDS=\"vk\"" -I${VKINC} -I${BTIL} -I${RT} -I${VKRES}
    SOURCES ${RUNNER} ${BTIL}/gpudisp.c
    LINK -lm -ldl -lpthread)
string(TIMESTAMP t0 "%s")
execute_process(COMMAND ${OUT}/gpuwait_run OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 50)
string(TIMESTAMP t1 "%s")
math(EXPR took "${t1} - ${t0}")
message("${out}${err}exit ${rc} after ${took} s")
if(out MATCHES "SKIP: ")
    return()
endif()
if(NOT rc EQUAL 0 OR NOT err MATCHES "a GPU did not answer within 0.3 s: its work is done on the CPU")
    message(FATAL_ERROR "gpuwait_run: ${rc}")
endif()
