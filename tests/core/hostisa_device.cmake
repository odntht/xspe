# SPDX-License-Identifier: GPL-3.0-or-later
# hostisa_device.cmake: XSPE_HOSTISA_DEVICE must match at least one override file
# (src/hostisa/<option>/<host>-<device>.lisp) when non-empty, or fail configure cleanly (#2920).
# cmake -DSRC=<source tree> -DOUT=<scratch dir> -P hostisa_device.cmake
cmake_minimum_required(VERSION 3.28)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT})

set(proj ${OUT}/proj)
file(MAKE_DIRECTORY ${proj})
file(WRITE ${proj}/empty.c "int dummy_hostisa_test(void) { return 0; }\n")
file(WRITE ${proj}/CMakeLists.txt "cmake_minimum_required(VERSION 3.28)
project(hostisadev C)
set(XSPE_PLATFORM \"\${TEST_PLAT}\")
set(XSPE_GPU sw)
set(XSPE_WINDOW_HOST_IS none)
set(XSPE_INPUT_HOST_IS none)
set(XSPE_AUDIO_HOST_IS none)
set(XSPE_WAIT_HOST_IS poll)
set(XSPE_ON_WINDOWS OFF)
set(XSPE_HOST x86)
set(XSPE_GEN_DIR \"\${CMAKE_BINARY_DIR}/gen\")
file(MAKE_DIRECTORY \"\${XSPE_GEN_DIR}\")
set(XSPE_CORE)
set(XSPE_ISEL_GRV)
set(XSPE_ISEL_HOSTISA)
add_executable(ctil IMPORTED)
set_target_properties(ctil PROPERTIES IMPORTED_LOCATION /bin/true)
add_library(dummy OBJECT empty.c)
include(\"\${XSPE_SRC}/cmake/hostisa.cmake\")
set(PROJECT_SOURCE_DIR \"\${XSPE_SRC}\")
xspe_hostisa_table(dummy)
")

# 1. Unknown XSPE_HOSTISA_DEVICE fails configure naming the value
set(d_bad ${OUT}/bad)
execute_process(COMMAND ${CMAKE_COMMAND} -S ${proj} -B ${d_bad}
        -DXSPE_SRC=${SRC} -DTEST_PLAT=unix -DXSPE_HOSTISA_DEVICE=bogus-device
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
set(all "${out}${err}")
if(rc EQUAL 0)
    message(FATAL_ERROR "unknown XSPE_HOSTISA_DEVICE=bogus-device unexpectedly succeeded:\n${all}")
endif()
if(NOT all MATCHES "XSPE_HOSTISA_DEVICE=bogus-device matched no override file")
    message(FATAL_ERROR "unexpected error for unknown XSPE_HOSTISA_DEVICE:\n${all}")
endif()

# 2. Known override (android + tensor-g4 -> src/hostisa/platform/android-tensor-g4.lisp) succeeds
set(d_ok ${OUT}/ok)
execute_process(COMMAND ${CMAKE_COMMAND} -S ${proj} -B ${d_ok}
        -DXSPE_SRC=${SRC} -DTEST_PLAT=android -DXSPE_HOSTISA_DEVICE=tensor-g4
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
set(all "${out}${err}")
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "known XSPE_HOSTISA_DEVICE=tensor-g4 failed (${rc}):\n${all}")
endif()
if(NOT all MATCHES "hostisa: android \\(platform\\) with the device's rows: tensor-g4")
    message(FATAL_ERROR "missing override status line for tensor-g4:\n${all}")
endif()

# 3. Known override (unix + znver2 -> src/hostisa/platform/unix-znver2.lisp) succeeds
set(d_unix ${OUT}/unix)
execute_process(COMMAND ${CMAKE_COMMAND} -S ${proj} -B ${d_unix}
        -DXSPE_SRC=${SRC} -DTEST_PLAT=unix -DXSPE_HOSTISA_DEVICE=znver2
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
set(all "${out}${err}")
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "known XSPE_HOSTISA_DEVICE=znver2 failed (${rc}):\n${all}")
endif()
if(NOT all MATCHES "hostisa: unix \\(platform\\) with the device's rows: znver2")
    message(FATAL_ERROR "missing override status line for znver2:\n${all}")
endif()

# 4. Known override (unix + znver1 -> src/hostisa/platform/unix-znver1.lisp) succeeds
set(d_unix_z1 ${OUT}/unix-znver1)
execute_process(COMMAND ${CMAKE_COMMAND} -S ${proj} -B ${d_unix_z1}
        -DXSPE_SRC=${SRC} -DTEST_PLAT=unix -DXSPE_HOSTISA_DEVICE=znver1
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
set(all "${out}${err}")
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "known XSPE_HOSTISA_DEVICE=znver1 failed (${rc}):\n${all}")
endif()
if(NOT all MATCHES "hostisa: unix \\(platform\\) with the device's rows: znver1")
    message(FATAL_ERROR "missing override status line for znver1:\n${all}")
endif()

# 5. Known override (unix + znver4 -> src/hostisa/platform/unix-znver4.lisp) succeeds
set(d_unix_z4 ${OUT}/unix-znver4)
execute_process(COMMAND ${CMAKE_COMMAND} -S ${proj} -B ${d_unix_z4}
        -DXSPE_SRC=${SRC} -DTEST_PLAT=unix -DXSPE_HOSTISA_DEVICE=znver4
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
set(all "${out}${err}")
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "known XSPE_HOSTISA_DEVICE=znver4 failed (${rc}):\n${all}")
endif()
if(NOT all MATCHES "hostisa: unix \\(platform\\) with the device's rows: znver4")
    message(FATAL_ERROR "missing override status line for znver4:\n${all}")
endif()

# 6. Known override (unix + vangogh -> src/hostisa/platform/unix-vangogh.lisp) succeeds
set(d_unix_vg ${OUT}/unix-vangogh)
execute_process(COMMAND ${CMAKE_COMMAND} -S ${proj} -B ${d_unix_vg}
        -DXSPE_SRC=${SRC} -DTEST_PLAT=unix -DXSPE_HOSTISA_DEVICE=vangogh
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
set(all "${out}${err}")
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "known XSPE_HOSTISA_DEVICE=vangogh failed (${rc}):\n${all}")
endif()
if(NOT all MATCHES "hostisa: unix \\(platform\\) with the device's rows: vangogh")
    message(FATAL_ERROR "missing override status line for vangogh:\n${all}")
endif()

# 7. Nothing given: the rows of the processor that the build is made on and for (XSPE_HOST_FACTS, cmake/hostcpu.cmake)
function(own what want facts)
    set(d ${OUT}/own-${what})
    execute_process(COMMAND ${CMAKE_COMMAND} -S ${proj} -B ${d} -DXSPE_SRC=${SRC} -DTEST_PLAT=unix "-DXSPE_HOST_FACTS=${facts}" ${ARGN}
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
    set(got none)
    if("${out}${err}" MATCHES "with the rows measured on this processor: ([a-z0-9-]+) ")
        set(got ${CMAKE_MATCH_1})
    endif()
    if(NOT rc EQUAL 0 OR NOT got STREQUAL want)
        message(FATAL_ERROR "${what}: the rows of ${got}, not of ${want} (${rc}):\n${out}${err}")
    endif()
    # the table's inputs have that file and no other device's
    file(STRINGS ${d}/build.ninja in REGEX "unix-[a-z0-9]+\\.lisp")
    string(REGEX MATCHALL "/unix-[a-z0-9]+\\.lisp" in "${in}")
    list(REMOVE_DUPLICATES in)
    if(want STREQUAL none)
        set(only "")
    else()
        set(only /unix-${want}.lisp)
    endif()
    if(NOT "${in}" STREQUAL "${only}")
        message(FATAL_ERROR "${what}: the table is made from ${in}, not from ${only}")
    endif()
endfunction()
set(proj_ninja -G Ninja)
own(zen4 znver4 "system=Linux;march=znver4;name=AMD Ryzen 5 7500F 6-Core Processor" ${proj_ninja})
own(zen2 znver2 "system=Linux;march=znver2;name=AMD Ryzen 7 3700X 8-Core Processor" ${proj_ninja})
own(deck vangogh "system=Linux;march=znver2;name=AMD Custom APU 0932" ${proj_ninja})
own(another none "system=Linux;march=raptorlake;name=another" ${proj_ninja})
own(freebsd none "system=FreeBSD;march=znver4;name=AMD Ryzen 5 7500F 6-Core Processor" ${proj_ninja})
own(cross none "" ${proj_ninja})
own(refused none "system=Linux;march=znver4;name=x" ${proj_ninja} -DXSPE_HOSTISA_DEVICE=none)

message(STATUS "cmake_hostisa_device: passed")
