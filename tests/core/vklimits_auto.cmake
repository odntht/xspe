# SPDX-License-Identifier: GPL-3.0-or-later
# XSPE_VK_LIMITS=auto falls back cleanly to spec when vulkaninfo is missing or fails; explicit device stays strict, and
# so does auto with a driver of the build's (XSPE_VK_ICD) that gives no device.
# cmake -DSRC=<source tree> -DOUT=<scratch dir> -P vklimits_auto.cmake
cmake_minimum_required(VERSION 3.28)
# ctest gives each test the build's own driver (cmake/vkgpuid.cmake), and a configure takes one that it finds here for an
# XSPE_VK_ICD that was asked for, which has no fallback: each case below says itself whether it has one
unset(ENV{VK_DRIVER_FILES})
unset(ENV{VK_ICD_FILENAMES})
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT})

set(proj ${OUT}/proj)
file(MAKE_DIRECTORY ${proj})
file(WRITE ${proj}/CMakeLists.txt "cmake_minimum_required(VERSION 3.28)
project(vklimits_auto NONE)
if(TEST_HIDE_VI)
    set(CMAKE_IGNORE_PATH /usr/bin /usr/local/bin /bin /sbin /usr/sbin /opt/homebrew/bin)
    set(CMAKE_SYSTEM_IGNORE_PATH /usr/bin /usr/local/bin /bin /sbin /usr/sbin /opt/homebrew/bin)
    set(CMAKE_FIND_USE_SYSTEM_ENVIRONMENT_PATH FALSE)
    set(CMAKE_FIND_USE_CMAKE_SYSTEM_PATH FALSE)
endif()
set(PROJECT_SOURCE_DIR \"\${XSPE_SRC}\")
set(XSPE_PREFIX kit)
include(\"\${XSPE_SRC}/cmake/vklimits.cmake\")
message(STATUS \"RESOLVED=\${XSPE_VK_LIMITS_IS} CACHE=\${XSPE_VK_LIMITS}\")
")

# A stand-in vulkaninfo that always fails (simulates broken ICD / headless container)
set(bad_vi ${OUT}/bad-vulkaninfo.sh)
file(WRITE ${bad_vi} "#!/bin/sh\necho 'ERROR: Cannot create Vulkan instance' >&2\nexit 1\n")
if(UNIX)
    file(CHMOD ${bad_vi} PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE)
endif()

# one that runs and finds no GPU (the driver's device is hidden), and a manifest for it to be asked with
set(no_vi ${OUT}/no-gpu-vulkaninfo.sh)
file(WRITE ${no_vi} "#!/bin/sh\necho 'Devices:'\n")
if(UNIX)
    file(CHMOD ${no_vi} PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE)
endif()
set(icd ${OUT}/some_icd.json)
file(WRITE ${icd} "{}")

set(failed "")
macro(check_vk name args ok want)
    set(dir ${OUT}/${name})
    file(REMOVE_RECURSE ${dir})
    file(MAKE_DIRECTORY ${dir})
    execute_process(COMMAND ${CMAKE_COMMAND} -S ${proj} -B ${dir} -DXSPE_SRC=${SRC} ${args}
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
    set(all "${out}${err}")
    string(REGEX REPLACE "[ \t\n]+" " " flat "${all}")
    if(${ok} AND NOT rc EQUAL 0)
        string(APPEND failed "\n  ${name}: configure failed (${rc}): ${all}")
    elseif(NOT ${ok} AND rc EQUAL 0)
        string(APPEND failed "\n  ${name}: configured, expected failure: ${all}")
    elseif(NOT flat MATCHES "${want}")
        string(APPEND failed "\n  ${name}: missing \"${want}\" in: ${all}")
    endif()
    message(STATUS "${name}: rc=${rc}")
endmacro()

check_vk(auto-missing-vi "-DTEST_HIDE_VI=ON" 1
    "XSPE_VK_LIMITS=auto falls back to spec.*RESOLVED=spec CACHE=auto")
check_vk(device-missing-vi "-DXSPE_VK_LIMITS=device;-DTEST_HIDE_VI=ON" 0
    "XSPE_VK_LIMITS=device needs vulkaninfo")
check_vk(spec-explicit "-DXSPE_VK_LIMITS=spec;-DTEST_HIDE_VI=ON" 1
    "RESOLVED=spec CACHE=spec")
if(UNIX)
    check_vk(auto-failing-vi "-DXSPE_VULKANINFO=${bad_vi}" 1
        "XSPE_VK_LIMITS=auto falls back to spec.*RESOLVED=spec CACHE=auto")
    check_vk(device-failing-vi "-DXSPE_VK_LIMITS=device;-DXSPE_VULKANINFO=${bad_vi}" 0
        "vulkaninfo")
    check_vk(auto-no-gpu "-DXSPE_VULKANINFO=${no_vi}" 1
        "falls back to spec .vulkaninfo found 0 GPU.*RESOLVED=spec CACHE=auto")
    set(gone "GPU 0 of XSPE_VK_ICD=${icd}, and there is none now")
    check_vk(auto-icd-no-gpu "-DXSPE_VK_ICD=${icd};-DXSPE_VULKANINFO=${no_vi}" 0 "Error.*${gone} .vulkaninfo found 0 GPU")
    check_vk(auto-icd-failing-vi "-DXSPE_VK_ICD=${icd};-DXSPE_VULKANINFO=${bad_vi}" 0 "Error.*${gone} .vulkaninfo --summary failed")
    check_vk(auto-icd-missing-vi "-DXSPE_VK_ICD=${icd};-DTEST_HIDE_VI=ON" 1 "RESOLVED=spec.*Warning.*${gone} .vulkaninfo not found")
    check_vk(spec-icd-no-gpu "-DXSPE_VK_LIMITS=spec;-DXSPE_VK_ICD=${icd};-DXSPE_VULKANINFO=${no_vi}" 1 "RESOLVED=spec CACHE=spec")
endif()

if(failed)
    message(FATAL_ERROR "vklimits_auto:${failed}")
endif()
message(STATUS "cmake_vklimits_auto: all cases passed")
