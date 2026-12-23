# SPDX-License-Identifier: GPL-3.0-or-later
# cmake -DROOT=<source> -DBIN=<dir> -P host_ctil.cmake: the ctil that a step of the build runs
# (tools/ctil/host.cmake, docs/ctil.md "Cross builds"), in the project tests/cmake/host_ctil/, configured, and
# its commands asked for (ninja -t commands):
#   native               ctil's three stages, and the step runs <ctil>/ctil
#   cross                no stage; ctil_host (the external project) is made before the step, which runs its ctil
#   cross, XSPE_HOST_CTIL no stage and no ctil_host; the step runs the given program
#   cross, XSPE_BUILD_CC  a value of two words is a program and its argument, as CC_FOR_BUILD's is
#   android              ctil's own objects take no header of the kit's: cmake/android.cmake leaves the NDK's folder
#                        in XSPE_VULKAN_INCLUDE, which the second configure of a tree finds in its cache
cmake_minimum_required(VERSION 3.28)
find_program(NINJA ninja REQUIRED)
function(configure dir)
    execute_process(COMMAND ${CMAKE_COMMAND} -S ${ROOT}/tests/cmake/host_ctil -B ${dir} -G Ninja -DROOT=${ROOT}
                            ${ARGN}
                    OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE r)
    if(NOT r EQUAL 0)
        message(FATAL_ERROR "configuring ${dir} ${ARGN}: exit ${r}\n${o}\n${e}")
    endif()
    set(configured "${o}" PARENT_SCOPE)
endfunction()
# the commands a build of the step would run, in order. Not by a dry run (ninja -n): tools/ctil has a glob that each build
# looks at again (CONFIGURE_DEPENDS), and a dry run takes it for changed, says that it would configure, and ends there
function(dry dir out)
    execute_process(COMMAND ${NINJA} -C ${dir} -t commands lowered OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE r)
    if(NOT r EQUAL 0)
        message(FATAL_ERROR "ninja -t commands in ${dir}: exit ${r}\n${o}\n${e}")
    endif()
    set(${out} "${o}" PARENT_SCOPE)
endfunction()
function(expect what)
    if(NOT (${ARGN}))
        message(FATAL_ERROR "${what}: no")
    endif()
    message("ok ${what}")
endfunction()
file(REMOVE_RECURSE ${BIN}/native ${BIN}/cross ${BIN}/given ${BIN}/split ${BIN}/android)

configure(${BIN}/native)
dry(${BIN}/native o)
string(FIND "${o}" "engine-egcore-2.c" stage2)
string(FIND "${o}" "${BIN}/native/ctil/ctil --read" step)
string(FIND "${o}" "ctil_host" host)
expect("native: the stages, the step runs the build's ctil, no ctil_host"
    ${stage2} GREATER -1 AND ${step} GREATER ${stage2} AND ${host} EQUAL -1)

configure(${BIN}/cross -DCROSS=ON)
dry(${BIN}/cross o)
string(FIND "${o}" "engine-egcore-2.c" stage2)
string(FIND "${o}" "--target ctil ctil2 ctil_moved" built)
string(FIND "${o}" "${BIN}/cross/ctil/host/ctil/ctil --read" step)
expect("cross: no stage, ctil_host made before the step, which runs its ctil"
    ${stage2} EQUAL -1 AND ${built} GREATER -1 AND ${step} GREATER ${built})

file(WRITE ${BIN}/given-ctil "")
configure(${BIN}/given -DCROSS=ON -DXSPE_HOST_CTIL=${BIN}/given-ctil)
dry(${BIN}/given o)
string(FIND "${o}" "engine-egcore-2.c" stage2)
string(FIND "${o}" "ctil_host" host)
string(FIND "${o}" "${BIN}/given-ctil --read" step)
expect("cross, XSPE_HOST_CTIL: no stage, no ctil_host, the step runs the given ctil"
    ${stage2} EQUAL -1 AND ${host} EQUAL -1 AND ${step} GREATER -1)

find_program(ENV_PROGRAM env REQUIRED)
configure(${BIN}/split -DCROSS=ON "-DXSPE_BUILD_CC=${ENV_PROGRAM} cc")
string(FIND "${configured}" "C compiler is ${ENV_PROGRAM} cc (XSPE_BUILD_CC)" said)
# ctil_host is given the program and its argument as a list, not one name with a space
file(READ ${BIN}/split/build.ninja ninja)
string(FIND "${ninja}" "CMAKE_C_COMPILER=${ENV_PROGRAM};cc" split)
expect("cross, XSPE_BUILD_CC of two words: split as CC_FOR_BUILD is" ${said} GREATER -1 AND ${split} GREATER -1)

configure(${BIN}/android -DXSPE_PLATFORM=android -DXSPE_VULKAN_INCLUDE=${BIN}/ndk-sysroot/usr/include)
dry(${BIN}/android o)
string(FIND "${o}" "engine-egcore-2.c" stage2)
string(FIND "${o}" "${BIN}/ndk-sysroot" ndk)
expect("android: the build's ctil compiled without the kit's XSPE_VULKAN_INCLUDE" ${stage2} GREATER -1 AND ${ndk} EQUAL -1)
