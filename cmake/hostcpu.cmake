# SPDX-License-Identifier: GPL-3.0-or-later
# The building CPU (README, "Builds are specific to the building system"):
# its features are build-time facts, like the Vulkan limits
# (vklimits.cmake). Resolved at configure time; constants of the generated
# code (docs/cost.md, "The build CPU").
#
#   XSPE_X86_FEATURES  native: the features cmake/hostcpu.c reads with CPUID
#                      on the building CPU (the default; xcc --host-cpu where
#                      the C compiler is xcc); or a list of the
#                      x86 forms' :cpuid keywords (sse2;avx;avx2;fma;...);
#                      all: every feature (no CPU can run every form chosen)
#   XSPE_A64_FEATURES  native: the features cmake/hostcpu.c reads from
#                      AT_HWCAP/AT_HWCAP2 on the building CPU (the default);
#                      or a list of the A64 model's feature keywords
#                      (dotprod;i8mm;sve2;bf16;mte;...), as
#                      tools/android/hostfacts.sh prints them for a device;
#                      all: every feature.
#
# The ISA is the kit's CPU host: the building CPU's on a native build
# (CMAKE_SYSTEM_PROCESSOR), the Android ABI's on an Android build
# (XSPE_ANDROID_ABI, as src/files.cmake resolves XSPE_HOST; cmake/androidapi.cmake).
# A cross build cannot run the target's probe: it takes the ABI's baseline
# unless XSPE_A64_FEATURES names the device's features.
#
# Writes <build>/gen/hostcpu.lisp (XSPE_HOST_CPU_LISP: (defmodel host ...),
# loaded by src/isa/x86/files.cmake or src/isa/arm/files.cmake; instruction
# selection uses only forms whose :cpuid/:feature it lists) and
# <build>/gen/hostcpu.h (the same as C #defines, XSPE_GEN_DIR). Sets
# XSPE_HOST_COST_CPU on x86: the cost model of src/isa/x86/cost that matches
# the building CPU's core, or generic (core's generic-cpu,
# src/core/cost/generic.lisp) when it is none of theirs, for
# XSPE_COST_CPU=auto (src/isa/x86/files.cmake).
include_guard(GLOBAL)
set(XSPE_X86_FEATURES native CACHE STRING
    "x86-64 features instruction selection may use: native (CPUID of the building CPU), all, or a list")
set(XSPE_A64_FEATURES native CACHE STRING
    "A64 host features instruction selection may use: native (HWCAP of the building CPU), all, or a list")

# the ISA of the kit's CPU host, before src/files.cmake resolves XSPE_HOST
set(xspe_hc_proc "${CMAKE_SYSTEM_PROCESSOR}")
if(XSPE_PLATFORM STREQUAL "android" AND XSPE_ANDROID_ABI)
    # the ABI's CPU host (cmake/androidapi.cmake, xspe_android_host)
    if(XSPE_ANDROID_ABI STREQUAL "arm64-v8a")
        set(xspe_hc_proc aarch64)
    elseif(XSPE_ANDROID_ABI MATCHES "^x86")
        set(xspe_hc_proc x86_64)
    endif()
endif()
set(xspe_hc_isa x86)
if(xspe_hc_proc MATCHES "^(arm64|ARM64|aarch64|AARCH64)$")
    set(xspe_hc_isa a64)
elseif(xspe_hc_proc MATCHES "^(i[3-6]86|x86)$")
    set(xspe_hc_isa i386)
endif()
set(xspe_hc_build_proc "${CMAKE_SYSTEM_PROCESSOR}")
set(xspe_hc_can_run OFF)
if((xspe_hc_isa STREQUAL "a64" AND xspe_hc_build_proc MATCHES "^(arm64|ARM64|aarch64|AARCH64)$")
   OR (xspe_hc_isa STREQUAL "x86" AND xspe_hc_build_proc MATCHES "^(x86_64|amd64|AMD64)$")
   OR (xspe_hc_isa STREQUAL "i386" AND xspe_hc_build_proc MATCHES "^(i[3-6]86|x86|x86_64|amd64|AMD64)$"))
    set(xspe_hc_can_run ON)
endif()

set(xspe_hc_vendor unknown)
set(xspe_hc_family 0)
set(xspe_hc_model 0)
set(xspe_hc_features)
set(xspe_hc_hwcap "")
set(xspe_hc_hwcap2 "")
set(xspe_hc_sve_vl "")
set(xspe_hc_tagged "")
set(xspe_hc_probe_out "")
set(xspe_hc_source "")
if(xspe_hc_isa STREQUAL "x86" AND XSPE_X86_FEATURES STREQUAL "native" AND xspe_hc_can_run)
    set(xspe_hc_source "${XSPE_X86_FEATURES}")
    if(CMAKE_C_COMPILER_ID STREQUAL "XCC")
        # xcc (with no other C compiler, tools/xcc/README.md): its program cannot read CPUID, xcc can, and
        # writes what hostcpu.c writes
        execute_process(COMMAND ${CMAKE_C_COMPILER} --host-cpu OUTPUT_VARIABLE xspe_hc_probe_out RESULT_VARIABLE rc
            ERROR_VARIABLE err)
        if(NOT rc EQUAL 0)
            message(FATAL_ERROR "hostcpu: ${CMAKE_C_COMPILER} --host-cpu: ${err}")
        endif()
    else()
        # the probe runs here: in a cross build, made by the building machine's compiler (cmake/buildcc.cmake)
        include(${CMAKE_CURRENT_LIST_DIR}/buildcc.cmake)
        set(xspe_hc_bin ${PROJECT_BINARY_DIR}/CMakeFiles/hostcpu)
        execute_process(COMMAND ${xspe_build_cc} -O1 -o ${xspe_hc_bin} ${CMAKE_CURRENT_LIST_DIR}/hostcpu.c
            RESULT_VARIABLE rc ERROR_VARIABLE err)
        if(NOT rc EQUAL 0)
            message(FATAL_ERROR "hostcpu: cannot compile cmake/hostcpu.c: ${err}")
        endif()
        execute_process(COMMAND ${xspe_hc_bin} OUTPUT_VARIABLE xspe_hc_probe_out RESULT_VARIABLE rc)
        if(NOT rc EQUAL 0)
            message(FATAL_ERROR "hostcpu: the probe failed")
        endif()
    endif()
elseif(xspe_hc_isa STREQUAL "a64" AND XSPE_A64_FEATURES STREQUAL "native" AND xspe_hc_can_run)
    set(xspe_hc_source "${XSPE_A64_FEATURES}")
    set(xspe_hc_bin ${PROJECT_BINARY_DIR}/CMakeFiles/hostcpu)
    execute_process(COMMAND ${CMAKE_C_COMPILER} -O1 -o ${xspe_hc_bin} ${CMAKE_CURRENT_LIST_DIR}/hostcpu.c
        RESULT_VARIABLE rc ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "hostcpu: cannot compile cmake/hostcpu.c: ${err}")
    endif()
    execute_process(COMMAND ${xspe_hc_bin} OUTPUT_VARIABLE xspe_hc_probe_out RESULT_VARIABLE rc)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "hostcpu: the probe failed")
    endif()
elseif(xspe_hc_isa STREQUAL "x86" AND XSPE_X86_FEATURES STREQUAL "all")
    set(xspe_hc_source "${XSPE_X86_FEATURES}")
    set(xspe_hc_features all)
elseif(xspe_hc_isa STREQUAL "a64" AND XSPE_A64_FEATURES STREQUAL "all")
    set(xspe_hc_source "${XSPE_A64_FEATURES}")
    set(xspe_hc_features all)
elseif(xspe_hc_isa STREQUAL "x86")
    set(xspe_hc_source "${XSPE_X86_FEATURES}")
    set(xspe_hc_features ${XSPE_X86_FEATURES})
elseif(xspe_hc_isa STREQUAL "a64")
    if(XSPE_A64_FEATURES STREQUAL "native")
        # the kit is for another CPU than the building one: the probe cannot run here. The
        # arm64-v8a baseline is FP and AdvSIMD (NEON), which the A64 model needs no keyword for.
        set(xspe_hc_source "baseline (cross build: pass XSPE_A64_FEATURES from tools/android/hostfacts.sh)")
        message(STATUS "hostcpu: an A64 kit built on ${xspe_hc_build_proc}: the probe cannot run here, so the "
            "arm64-v8a baseline; pass -DXSPE_A64_FEATURES=<features> (tools/android/hostfacts.sh) for the device's")
    else()
        set(xspe_hc_source "${XSPE_A64_FEATURES}")
        set(xspe_hc_features ${XSPE_A64_FEATURES})
    endif()
endif()
if(NOT xspe_hc_probe_out STREQUAL "")
    string(REPLACE "\n" ";" lines "${xspe_hc_probe_out}")
    foreach(l ${lines})
        if(l MATCHES "^vendor (.*)$")
            set(xspe_hc_vendor ${CMAKE_MATCH_1})
        elseif(l MATCHES "^family ([0-9]+)$")
            set(xspe_hc_family ${CMAKE_MATCH_1})
        elseif(l MATCHES "^model ([0-9]+)$")
            set(xspe_hc_model ${CMAKE_MATCH_1})
        elseif(l MATCHES "^hwcap 0x([0-9a-fA-F]+)$")
            set(xspe_hc_hwcap "0x${CMAKE_MATCH_1}")
        elseif(l MATCHES "^hwcap2 0x([0-9a-fA-F]+)$")
            set(xspe_hc_hwcap2 "0x${CMAKE_MATCH_1}")
        elseif(l MATCHES "^sve-vl ([0-9]+)$")
            set(xspe_hc_sve_vl ${CMAKE_MATCH_1})
        elseif(l MATCHES "^tagged-addr (.*)$")
            set(xspe_hc_tagged ${CMAKE_MATCH_1})
        elseif(l MATCHES "^feature (.*)$")
            list(APPEND xspe_hc_features ${CMAKE_MATCH_1})
        endif()
    endforeach()
endif()

set(xspe_hc_march "")
if(xspe_hc_isa STREQUAL "x86")
    # The core the C compiler resolves the build's -march to (clang: -target-cpu of
    # -###; gcc: -march= of -Q --help=target), for the cost model: -march=native,
    # or the level XSPE_CPU_MODEL names (cmake/buildmodel.cmake).
    execute_process(COMMAND ${CMAKE_C_COMPILER} ${XSPE_NATIVE_CFLAGS} "-###" -x c -c /dev/null
        OUTPUT_VARIABLE o1 ERROR_VARIABLE o2 RESULT_VARIABLE rc)
    if("${o1}${o2}" MATCHES "\"-target-cpu\" \"([^\"]+)\"")
        set(xspe_hc_march ${CMAKE_MATCH_1})
    else()
        execute_process(COMMAND ${CMAKE_C_COMPILER} ${XSPE_NATIVE_CFLAGS} -Q --help=target
            OUTPUT_VARIABLE o1 ERROR_QUIET RESULT_VARIABLE rc)
        if(o1 MATCHES "-march=[ \t]+([a-z0-9_.-]+)")
            set(xspe_hc_march ${CMAKE_MATCH_1})
        endif()
    endif()
    # that core's cost model (src/isa/x86/cost/<model>.lisp, cmake/costauto.cmake):
    # the closest microarchitecture a model of the same core exists for; generic
    # when none
    include(${CMAKE_CURRENT_LIST_DIR}/costauto.cmake)
    xspe_cost_cpu_for(XSPE_HOST_COST_CPU "${xspe_hc_march}")
else()
    # a host ISA with no x86 cost models of its own: the core's generic one
    set(xspe_hc_march "${xspe_hc_proc}")
    set(XSPE_HOST_COST_CPU generic)
endif()
set(XSPE_HOST_MARCH "${xspe_hc_march}")
# what the probe says of the processor this build is made on and for, a fact each (cmake/hostisa.cmake); none when the
# kit is for another one
set(XSPE_HOST_FACTS)
if(NOT xspe_hc_probe_out STREQUAL "")
    set(xspe_hc_name "")
    if(EXISTS /proc/cpuinfo)
        file(STRINGS /proc/cpuinfo xspe_hc_name REGEX "^model name" LIMIT_COUNT 1)
        string(REGEX REPLACE "^[^:]*: *" "" xspe_hc_name "${xspe_hc_name}")
        string(STRIP "${xspe_hc_name}" xspe_hc_name)
    endif()
    set(XSPE_HOST_FACTS "system=${CMAKE_SYSTEM_NAME}" "march=${xspe_hc_march}" "name=${xspe_hc_name}")
endif()

# ---- the files: rewritten only when they change ----
set(XSPE_HOST_CPU_LISP ${XSPE_GEN_DIR}/hostcpu.lisp)
file(MAKE_DIRECTORY ${XSPE_GEN_DIR})
if(xspe_hc_features STREQUAL "all")
    set(feat_lisp ":all")
else()
    list(TRANSFORM xspe_hc_features PREPEND ":" OUTPUT_VARIABLE kw)
    list(JOIN kw " " feat_lisp)
    set(feat_lisp "(${feat_lisp})")
endif()
if(xspe_hc_isa STREQUAL "a64")
    if(xspe_hc_vendor STREQUAL "unknown")
        set(xspe_hc_vendor Arm)
    endif()
    # the device facts as model properties: the HWCAP words, the SVE vector length in bytes and the
    # tagged-address control (bit 0 enabled, bits 2:1 the MTE check mode)
    set(props "")
    if(NOT xspe_hc_hwcap STREQUAL "")
        string(APPEND props "  :hwcap ${xspe_hc_hwcap} :hwcap2 ${xspe_hc_hwcap2}\n")
    endif()
    if(NOT xspe_hc_sve_vl STREQUAL "")
        string(APPEND props "  :sve-vl ${xspe_hc_sve_vl}\n")
    endif()
    if(NOT xspe_hc_tagged STREQUAL "")
        string(APPEND props "  :tagged-addr ${xspe_hc_tagged}\n")
    endif()
    set(lisp ";;;; hostcpu.lisp - the building CPU (cmake/hostcpu.cmake). GENERATED at configure time.
(in-package :isa.a64)
(defmodel host :family a64 :isa a64 :role :host :vendor \"${xspe_hc_vendor}\"
${props}  :source \"${xspe_hc_source}\"
  :features ${feat_lisp})
")
else()
    set(lisp ";;;; hostcpu.lisp - the building CPU (cmake/hostcpu.cmake). GENERATED at configure time.
(in-package :isa.x86)
(defmodel host :family x86 :isa x86 :role :host :vendor \"${xspe_hc_vendor}\"
  :cpu-family ${xspe_hc_family} :cpu-model ${xspe_hc_model}
  :march \"${xspe_hc_march}\" :source \"${xspe_hc_source}\"
  :features ${feat_lisp})
")
endif()
string(TOUPPER "${XSPE_PREFIX}_${xspe_hc_isa}_" cpre)
set(h "/* hostcpu.h - the building CPU's ${xspe_hc_isa} features (cmake/hostcpu.cmake). GENERATED. */\n")
string(APPEND h "#ifndef ${cpre}HOSTCPU_H\n#define ${cpre}HOSTCPU_H\n")
foreach(f ${xspe_hc_features})
    string(TOUPPER "${f}" F)
    string(REPLACE "-" "_" F "${F}")
    string(APPEND h "#define ${cpre}HAS_${F} 1\n")
endforeach()
string(APPEND h "#endif\n")
foreach(pair "hostcpu.lisp;lisp" "hostcpu.h;h")
    list(GET pair 0 name)
    list(GET pair 1 var)
    set(old "")
    if(EXISTS ${XSPE_GEN_DIR}/${name})
        file(READ ${XSPE_GEN_DIR}/${name} old)
    endif()
    if(NOT old STREQUAL "${${var}}")
        file(WRITE ${XSPE_GEN_DIR}/${name} "${${var}}")
    endif()
endforeach()
list(LENGTH xspe_hc_features nfeat)
set(xspe_hc_cost ${XSPE_HOST_COST_CPU})
if(DEFINED XSPE_COST_CPU AND NOT XSPE_COST_CPU STREQUAL "auto")
    set(xspe_hc_cost "${XSPE_COST_CPU} (XSPE_COST_CPU)")
endif()
list(JOIN XSPE_NATIVE_CFLAGS " " xspe_hc_flags)
if(xspe_hc_isa STREQUAL "a64")
    message(STATUS "Build CPU: ${xspe_hc_vendor} family ${xspe_hc_family} model ${xspe_hc_model}, "
        "${xspe_hc_isa}, ${nfeat} features (XSPE_A64_FEATURES=${XSPE_A64_FEATURES}), cost model ${xspe_hc_cost}")
else()
    message(STATUS "Build CPU: ${xspe_hc_vendor} family ${xspe_hc_family} model ${xspe_hc_model}, ${xspe_hc_flags} is "
        "'${xspe_hc_march}', ${nfeat} x86 features (XSPE_X86_FEATURES=${XSPE_X86_FEATURES}), cost model ${xspe_hc_cost}")
endif()
