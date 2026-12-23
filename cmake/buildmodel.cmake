# SPDX-License-Identifier: GPL-3.0-or-later
# Build models (docs/build-models.md): what a build knows of the host it runs on.
#
# A build bakes facts of its host into the generated code: the CPU's features
# and cost model, the GPU's Vulkan limits, features and extensions and its cost
# model, the window system's answers. Each family of facts has one key,
#
#   XSPE_<FAMILY>_MODEL = native | <baseline> | dynamic
#
#   native      probe this machine at configure time and bake what it says
#               (the default: the build is for the system that builds it)
#   <baseline>  bake a declared model, with no probe: the code uses nothing
#               above it, and the cost models are tuned for it
#   dynamic     bake only the floor (the spec's minimum, the ISA's first
#               level); the run checks the rest, and the paths of optional
#               features are compiled in behind those checks
#
# and XSPE_BUILD_MODEL = native | dynamic | <preset> gives every family its
# default. A preset is a row of data below: a value for some families, native
# for the others. A build may mix them (a partial build): the CPU at
# x86-64-v2 and the GPU dynamic.
#
# The families (xspe_model_families) and their values:
#   CPU     native, x86-64-v1 .. x86-64-v4 (the x86-64 psABI's levels [X86PSABI]),
#           znver4, znver5 (one processor each),
#           armv8.0-a, armv8.2-a, armv9.0-a, apple-m1, dynamic
#   GPU     native, vk-1.3-desktop (VP_KHR_roadmap_2022), vk-1.3-mobile
#           (VP_ANDROID_15_minimums), apple-m1, dynamic
#   WINDOW  native, dynamic (the window system's facts: the X11 probe)
#
# The finer keys of a family (XSPE_NATIVE_CFLAGS, XSPE_X86_FEATURES,
# XSPE_COST_CPU, XSPE_VK_LIMITS, XSPE_VK_PROFILE, XSPE_COST_GPU) take their
# default from it with xspe_model_key: a key keeps following its family until
# someone sets it to another value, and it is then an override, said at every
# configure.
#
# Writes <build>/gen/buildmodel.h (<PREFIX>_MODEL_<FAMILY> the value as a
# string, <PREFIX>_MODEL_<FAMILY>_NATIVE and _DYNAMIC 0 or 1) and
# <build>/gen/buildmodel.lisp (core's (defmodel host-facts ...), read by
# HOST-MODEL, src/core/model.lisp) with xspe_model_write, once XSPE_PREFIX
# and XSPE_GEN_DIR are known.
include_guard(GLOBAL)

# ---- the data ----
set(xspe_model_families CPU GPU WINDOW)
set(xspe_model_values_CPU native x86-64-v1 x86-64-v2 x86-64-v3 x86-64-v4 znver4 znver5 armv8.0-a armv8.2-a armv9.0-a apple-m1
    dynamic)
set(xspe_model_values_GPU native vk-1.3-desktop vk-1.3-mobile apple-m1 dynamic)
set(xspe_model_values_WINDOW native dynamic)
set(xspe_model_doc_CPU "the CPU the build is for: native (probe), a level (x86-64-v2, armv8.2-a ...), or dynamic")
set(xspe_model_doc_GPU "the GPU the build is for: native (probe), a profile (vk-1.3-desktop ...), or dynamic")
set(xspe_model_doc_WINDOW "the window system's facts: native (probe at configure time) or dynamic (asked at run time)")

# presets: XSPE_BUILD_MODEL=<name> -> FAMILY=value pairs; a family not named is native
set(xspe_model_presets portable desktop mobile apple-m1)
set(xspe_model_preset_portable CPU=x86-64-v2 GPU=dynamic WINDOW=dynamic)
set(xspe_model_preset_desktop CPU=x86-64-v3 GPU=vk-1.3-desktop WINDOW=dynamic)
set(xspe_model_preset_mobile CPU=armv8.2-a GPU=vk-1.3-mobile WINDOW=dynamic)
set(xspe_model_preset_apple-m1 CPU=apple-m1 GPU=apple-m1 WINDOW=dynamic)

# ---- the global key ----
set(XSPE_BUILD_MODEL native CACHE STRING
    "the default of every XSPE_<FAMILY>_MODEL: native, dynamic, or a preset (${xspe_model_presets})")
set_property(CACHE XSPE_BUILD_MODEL PROPERTY STRINGS native dynamic ${xspe_model_presets})
if(NOT XSPE_BUILD_MODEL MATCHES "^(native|dynamic)$" AND NOT XSPE_BUILD_MODEL IN_LIST xspe_model_presets)
    list(JOIN xspe_model_presets ", " xspe_l)
    message(FATAL_ERROR "XSPE_BUILD_MODEL=${XSPE_BUILD_MODEL}: native, dynamic or a preset (${xspe_l}; "
        "cmake/buildmodel.cmake)")
endif()

# OUT: the default of FAMILY under XSPE_BUILD_MODEL
function(xspe_model_default out family)
    set(v native)
    if(XSPE_BUILD_MODEL STREQUAL "dynamic")
        set(v dynamic)
    elseif(NOT XSPE_BUILD_MODEL STREQUAL "native")
        foreach(p ${xspe_model_preset_${XSPE_BUILD_MODEL}})
            if(p MATCHES "^${family}=(.*)$")
                set(v ${CMAKE_MATCH_1})
            endif()
        endforeach()
    endif()
    set(${out} ${v} PARENT_SCOPE)
endfunction()

# xspe_model_key(<var> <value> <doc>): cache key VAR (a string or a list) at VALUE, the value its
# family's model gives it, unless it was set to another value: then it is an override, kept and said.
# XSPE_MODEL_FROM_<VAR> (internal) remembers the value the model last gave, which tells the two apart.
function(xspe_model_key var value doc)
    set(from "$CACHE{XSPE_MODEL_FROM_${var}}")
    if(NOT DEFINED CACHE{${var}})
        set(${var} "${value}" CACHE STRING "${doc}")
    elseif(from STREQUAL "<probe>" OR (DEFINED CACHE{XSPE_MODEL_FROM_${var}} AND "$CACHE{${var}}" STREQUAL "${from}"))
        if(NOT "$CACHE{${var}}" STREQUAL "${value}")
            set(${var} "${value}" CACHE STRING "${doc}" FORCE)
            message(STATUS "Build model: ${var} follows its family, now ${value} (was ${from})")
        endif()
    elseif(NOT "$CACHE{${var}}" STREQUAL "${value}")
        message(STATUS "Build model: ${var}=$CACHE{${var}}, set by hand (the default here: ${value})")
    endif()
    if(NOT DEFINED CACHE{XSPE_MODEL_FROM_${var}} AND NOT "$CACHE{${var}}" STREQUAL "${value}")
        # set before this mechanism (an old cache): an override from now on
        set(value "<override>")
    endif()
    set(XSPE_MODEL_FROM_${var} "${value}" CACHE INTERNAL "the value build model last gave ${var}")
    set(${var} "$CACHE{${var}}" PARENT_SCOPE)
endfunction()

# xspe_model_key_or_probe(<var> <value> <doc>): kept as a thin wrapper around xspe_model_key;
# XSPE_VK_LIMITS and XSPE_MTL_LIMITS now default to "auto" under native instead of unsetting cache.
function(xspe_model_key_or_probe var value doc)
    if(value STREQUAL "")
        set(value auto)
    endif()
    xspe_model_key(${var} "${value}" "${doc}")
    set(${var} "${${var}}" PARENT_SCOPE)
endfunction()

# ---- the families ----
foreach(f ${xspe_model_families})
    xspe_model_default(xspe_d ${f})
    xspe_model_key(XSPE_${f}_MODEL ${xspe_d} "${xspe_model_doc_${f}}")
    set_property(CACHE XSPE_${f}_MODEL PROPERTY STRINGS ${xspe_model_values_${f}})
    if(NOT XSPE_${f}_MODEL IN_LIST xspe_model_values_${f})
        list(JOIN xspe_model_values_${f} ", " xspe_l)
        message(FATAL_ERROR "XSPE_${f}_MODEL=${XSPE_${f}_MODEL}: one of ${xspe_l} (cmake/buildmodel.cmake)")
    endif()
endforeach()
# the window family's old key on branch x11 (XSPE_X11_PROBE=ON/OFF), read once into the family
if(DEFINED CACHE{XSPE_X11_PROBE})
    if(XSPE_X11_PROBE)
        set(xspe_w native)
    else()
        set(xspe_w dynamic)
    endif()
    message(NOTICE "XSPE_X11_PROBE=${XSPE_X11_PROBE} is read as XSPE_WINDOW_MODEL=${xspe_w}; it leaves the cache")
    set(XSPE_WINDOW_MODEL ${xspe_w} CACHE STRING "${xspe_model_doc_WINDOW}" FORCE)
    unset(XSPE_X11_PROBE CACHE)
endif()

# ---- the CPU family's keys ----
# The levels of the x86-64 psABI [X86PSABI] as the x86 forms' :cpuid features (cmake/hostcpu.c's names);
# CMPXCHG16B, LAHF/SAHF, OSXSAVE and the v1 base (CMOV, CX8, FXSR, MMX, SCE) have no form that asks for them.
set(xspe_x86_level_1 sse sse2)
set(xspe_x86_level_2 ${xspe_x86_level_1} sse3 ssse3 sse4-1 sse4-2 popcnt)
set(xspe_x86_level_3 ${xspe_x86_level_2} avx avx2 bmi1 bmi2 f16c fma lzcnt movbe xsave)
set(xspe_x86_level_4 ${xspe_x86_level_3} avx512f avx512bw avx512cd avx512dq avx512vl)
# one processor and its cost model, with what hostcpu.c reads on it (znver5: what clang's -march=znver5 has beside znver4):
# a build made elsewhere has its plans at its prices (cmake/planset.cmake)
set(xspe_x86_processors znver4 znver5)
set(xspe_x86_znver4 ${xspe_x86_level_4} avx512vbmi avx512vbmi2 avx512vnni avx512bitalg avx512vpopcntdq aes pclmulqdq vaes
    vpclmulqdq gfni sha sse4a adx rdrand rdseed clwb rdpid prefetchw)
set(xspe_x86_znver5 ${xspe_x86_znver4} avx-vnni movdiri)

set(xspe_cpu ${XSPE_CPU_MODEL})
if(xspe_cpu STREQUAL "dynamic")
    # the floor of the build's processor; no run-time dispatch (docs/build-models.md, "CPU")
    if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(arm64|ARM64|aarch64|AARCH64)$")
        set(xspe_cpu armv8.0-a)
    else()
        set(xspe_cpu x86-64-v1)
    endif()
endif()
set(XSPE_CPU_LEVEL ${xspe_cpu})
if(xspe_cpu STREQUAL "native")
    set(xspe_cflags -march=native -mtune=native)
    set(xspe_x86 native)
    set(xspe_ccost auto)
elseif(xspe_cpu MATCHES "^x86-64-v([1-4])$")
    set(xspe_n ${CMAKE_MATCH_1})
    if(xspe_n EQUAL 1)
        set(xspe_cflags -march=x86-64 -mtune=generic)
        set(xspe_ccost generic)
    else()
        set(xspe_cflags -march=x86-64-v${xspe_n} -mtune=generic)
        set(xspe_ccost x86v${xspe_n})
    endif()
    set(xspe_x86 ${xspe_x86_level_${xspe_n}})
elseif(xspe_cpu IN_LIST xspe_x86_processors)
    set(xspe_cflags -march=${xspe_cpu})
    set(xspe_x86 ${xspe_x86_${xspe_cpu}})
    set(xspe_ccost ${xspe_cpu})
else()
    # AArch64: no x86 forms; the A64 host prices with core's generic-cpu (src/isa/arm/a64/cost.lisp)
    if(xspe_cpu STREQUAL "apple-m1")
        set(xspe_cflags -mcpu=apple-m1)
    else()
        set(xspe_cflags -march=${xspe_cpu} -mtune=generic)
    endif()
    set(xspe_x86 ${xspe_x86_level_1})
    set(xspe_ccost generic)
endif()
xspe_model_key(XSPE_NATIVE_CFLAGS "${xspe_cflags}" "C flags for the CPU the build is for (XSPE_CPU_MODEL)")
xspe_model_key(XSPE_X86_FEATURES "${xspe_x86}"
    "x86-64 features instruction selection may use: native (CPUID of the building CPU), all, or a list")
xspe_model_key(XSPE_COST_CPU ${xspe_ccost} "x86-64 cost model: src/isa/x86/cost/<model>.lisp, generic, or auto")

# ---- the GPU family's keys ----
# a profile baseline: Khronos's Vulkan Profiles [VKPROF-BASE], committed in src/isa/vk/profiles
set(xspe_gpu_profile_vk-1.3-desktop VP_KHR_roadmap_2022)
set(xspe_gpu_profile_vk-1.3-mobile VP_ANDROID_15_minimums)
# the generic cost model of each (src/isa/spirv/cost/generic/<name>.lisp, tools/isagen/costmean.lisp)
set(xspe_gpu_cost_vk-1.3-desktop vkdesk)
set(xspe_gpu_cost_vk-1.3-mobile vkmobile)
set(xspe_gpu_cost_apple-m1 applegpu)
set(xspe_gpu_cost_dynamic generic)
set(xspe_gprofile "")
if(XSPE_GPU_MODEL STREQUAL "native")
    # auto: try device (vulkaninfo), fall back cleanly to spec without ending the build
    set(xspe_vkl auto)
    set(xspe_gcost auto)
elseif(XSPE_GPU_MODEL STREQUAL "dynamic")
    set(xspe_vkl dynamic)
    set(xspe_gcost ${xspe_gpu_cost_dynamic})
elseif(DEFINED xspe_gpu_profile_${XSPE_GPU_MODEL})
    set(xspe_vkl profile)
    set(xspe_gprofile ${xspe_gpu_profile_${XSPE_GPU_MODEL}})
    set(xspe_gcost ${xspe_gpu_cost_${XSPE_GPU_MODEL}})
else()
    # apple-m1: the Metal family apple7 (cmake/mtllimits.cmake); through Vulkan the spec's floor
    set(xspe_vkl spec)
    set(xspe_gcost ${xspe_gpu_cost_${XSPE_GPU_MODEL}})
endif()
xspe_model_key(XSPE_VK_LIMITS "${xspe_vkl}"
    "where the Vulkan limits come from: auto (device when vulkaninfo succeeds, else spec), device, spec, profile (XSPE_VK_PROFILE) or dynamic (run time)")
# Metal (a build with the Metal host): a baseline or dynamic takes the spec tables of family apple7, the
# M1's (MTLGPUFamilyApple7) [MTLFST]; the AIR cost model of the only Apple GPU measured for apple-m1
set(xspe_mtl auto)
set(xspe_air generic)
if(NOT XSPE_GPU_MODEL STREQUAL "native")
    set(xspe_mtl spec)
endif()
if(XSPE_GPU_MODEL STREQUAL "apple-m1")
    set(xspe_air apple-m5)
endif()
xspe_model_key(XSPE_MTL_LIMITS "${xspe_mtl}"
    "where the Metal limits come from: auto (device when mtldevice probe succeeds, else spec), device or spec")
xspe_model_key(XSPE_COST_AIR ${xspe_air} "AIR GPU cost model: generic or apple-m5")
xspe_model_key(XSPE_VK_PROFILE "${xspe_gprofile}" "the Vulkan profile of XSPE_VK_LIMITS=profile (src/isa/vk/profiles)")
xspe_model_key(XSPE_COST_GPU ${xspe_gcost}
    "SPIR-V cost model: a chip's (src/isa/spirv/cost/<vendor>/<family>/<chip>.lisp), generic, or auto")

# ---- the files ----
# xspe_model_write(): <build>/gen/buildmodel.{h,lisp}, rewritten only when they change
function(xspe_model_write)
    string(TOUPPER "${XSPE_PREFIX}_MODEL" cpre)
    set(h "/* buildmodel.h - this build's models of its host (cmake/buildmodel.cmake). GENERATED. */\n")
    string(APPEND h "#ifndef ${cpre}_H\n#define ${cpre}_H\n")
    set(lisp ";;;; buildmodel.lisp - this build's models of its host (cmake/buildmodel.cmake). GENERATED.\n")
    string(APPEND lisp "(in-package :core)\n(defmodel host-facts :role :facts :build-model \"${XSPE_BUILD_MODEL}\"")
    set(say)
    foreach(f ${xspe_model_families})
        set(v ${XSPE_${f}_MODEL})
        string(TOLOWER ${f} lf)
        set(n 0)
        set(d 0)
        if(v STREQUAL "native")
            set(n 1)
        elseif(v STREQUAL "dynamic")
            set(d 1)
        endif()
        string(APPEND h "#define ${cpre}_${f} \"${v}\"\n#define ${cpre}_${f}_NATIVE ${n}\n#define ${cpre}_${f}_DYNAMIC ${d}\n")
        string(APPEND lisp "\n  :${lf} :${v}")
        list(APPEND say "${f} ${v}")
    endforeach()
    string(APPEND h "#endif\n")
    string(APPEND lisp ")\n")
    foreach(pair "buildmodel.h;h" "buildmodel.lisp;lisp")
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
    set(XSPE_BUILD_MODEL_LISP ${XSPE_GEN_DIR}/buildmodel.lisp PARENT_SCOPE)
    list(JOIN say ", " say)
    message(STATUS "Build model: ${XSPE_BUILD_MODEL} (${say})")
endfunction()
