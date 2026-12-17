# SPDX-License-Identifier: GPL-3.0-or-later
# The emulator binary (docs/run.md): ctil lowers the build's machine, the
# recompiler, the presenter and the machine's entry (XSPE_MAIN) to one C
# file, compiled with the unix and vulkan resolutes (and sdl3 when SDL 3 is
# installed: the window, input, audio). The target is named after the C
# prefix (XSPE_PREFIX, default kit); the binary is XSPE_KIT_NAME below.
include(${PROJECT_SOURCE_DIR}/src/files.cmake)
string(TOUPPER ${XSPE_PREFIX} xspe_env_prefix)
# The binary's name (docs/run.md, "The binary's name"): <prefix>.<console>.<model>.<mode> in lower case,
# kit.ps3.cell.hle. The console is XSPE_MACHINE and the mode XSPE_MODE. The model is the machine's main CPU,
# XSPE_MACHINE_CPU in its machine.cmake (the model its window's title gives); a machine that names none takes
# the first model of its first guest's XSPE_<ISA>_MODELS (the 2600's mos6507, the JVM's se21), and a guest
# without models gives its ISA's name (the PS4's x86). Several builds then sit in one folder without a clash.
# The target stays ${XSPE_PREFIX}: ninja's target, $<TARGET_FILE:kit> in the tests and the custom targets keep
# their names. On MS-DOS the binary has the same name and no suffix: DOS sees its 8.3 part, KIT.PS3.
set(xspe_kit_model ${XSPE_MACHINE_CPU})
if(NOT xspe_kit_model AND XSPE_GUESTS)
    list(GET XSPE_GUESTS 0 xspe_kit_guest)
    string(TOUPPER ${xspe_kit_guest} xspe_kit_isa)
    if(XSPE_${xspe_kit_isa}_MODELS)
        list(GET XSPE_${xspe_kit_isa}_MODELS 0 xspe_kit_model)
    else()
        set(xspe_kit_model ${xspe_kit_guest})
    endif()
endif()
if(NOT xspe_kit_model)
    message(FATAL_ERROR "the binary's name has no model: src/sys/${XSPE_MACHINE_PATH}/machine.cmake sets no "
        "XSPE_MACHINE_CPU and no XSPE_GUESTS")
endif()
string(TOLOWER "${XSPE_PREFIX}.${XSPE_MACHINE_ID}.${xspe_kit_model}.${XSPE_MODE}" XSPE_KIT_NAME)
set(xspe_rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute)
# the compiler of kit.c: the build's (cc) or tools/xcc with tools/cbcaot (xcc)
include(${PROJECT_SOURCE_DIR}/cmake/kitcc.cmake)

# a kit for Android takes the NDK's Vulkan alone (cmake/android.cmake set both entries, NOTFOUND where the NDK has
# none): a NOTFOUND entry makes find_path and find_library search again, and they would take the building system's
if(NOT XSPE_PLATFORM STREQUAL "android")
    find_path(XSPE_VULKAN_INCLUDE vulkan/vulkan.h HINTS "$ENV{VULKAN_SDK}/Include")
    if(WIN32)
        find_library(XSPE_VULKAN_LIB NAMES vulkan-1 vulkan HINTS "$ENV{VULKAN_SDK}/Lib")
    else()
        find_library(XSPE_VULKAN_LIB vulkan)
    endif()
endif()
find_path(XSPE_SDL3_INCLUDE SDL3/SDL.h)
find_library(XSPE_SDL3_LIBRARY SDL3)
find_program(XSPE_RSVG_CONVERT rsvg-convert)
include(${PROJECT_SOURCE_DIR}/cmake/window.cmake)
option(XSPE_WITH_SDL3 "the binary opens a window, reads input and plays audio with SDL 3" ON)
# the OSS header (the oss audio host, XSPE_AUDIO_HOST in cmake/switch.cmake, and its tests)
if(NOT WIN32)
    include(CheckIncludeFile)
    check_include_file(sys/soundcard.h XSPE_HAVE_OSS)
endif()
# the media host (XSPE_MEDIA_HOST, cmake/switch.cmake; docs/media.md): ffmpeg, from the source cpmfile.json pins
# (cmake/ffmpeg.cmake), i915 (the GPU's video engine, no library), or none

option(XSPE_WITH_VULKAN "the binary has the Vulkan presenter (OFF: tools/ctil/resolute/nogpu, runs with --no-gpu only)" ON)
if(XSPE_PLATFORM STREQUAL "android")
    xspe_android_vulkan_refuse("${XSPE_GPU}" "${XSPE_GPU_HAS_VK}" "${XSPE_WITH_VULKAN}" "${XSPE_ANDROID_API}"
        "${XSPE_VULKAN_INCLUDE}" "${XSPE_VULKAN_LIB}" "${xspe_android_vk_err}" xspe_android_vk_refusal)
    if(NOT xspe_android_vk_refusal STREQUAL "")
        message(FATAL_ERROR "${xspe_android_vk_refusal}")
    endif()
endif()
option(XSPE_WITH_METAL "the binary has the Metal presenter (OFF: tools/ctil/resolute/nogpu/nogpu_mtl.c, runs with --no-gpu only)" ON)
set(XSPE_HOST_C_FLAGS)
set(XSPE_HOST_LINK_FLAGS)
if(XSPE_HOST STREQUAL "i386")
    include(${PROJECT_SOURCE_DIR}/cmake/i386host.cmake)
endif()
# MS-DOS (XSPE_PLATFORM=dos): the dos resolute, a freestanding ELF for the loader XSPE.COM
# The GPU host's resolutes: vulkan (the device layer, with sdl3's window), or on the Voodoo
# (XSPE_GPU=voodoo) voodoo (the card through PCI: on MS-DOS the dos resolute's) and screen (the
# reference's picture in a window or offscreen, tools/ctil/resolute/screen)
if(XSPE_GPU STREQUAL "voodoo")
    set(xspe_gpu_resolutes voodoo,screen)
    set(xspe_dos_gpu_resolutes "")
elseif(XSPE_GPU STREQUAL "i915")
    # an Intel GPU: its kernel driver through the unix resolute's device primitives (src/isa/i915/drm.lisp),
    # pictures on screen
    set(xspe_gpu_resolutes screen)
elseif(XSPE_GPU STREQUAL "amdgpu")
    # an AMD GPU: its render node through the amdgpu resolute's system calls (src/isa/rdna/kmd.lisp), pictures on
    # screen (a window, or offscreen with --headless)
    if(NOT CMAKE_SYSTEM_NAME STREQUAL "Linux")
        message(FATAL_ERROR "XSPE_GPU=amdgpu requires Linux (the amdgpu DRM driver)")
    endif()
    set(xspe_gpu_resolutes amdgpu,screen)
elseif(XSPE_GPU STREQUAL "sw")
    # the CPU: the software rasterizer's pictures on screen (a window, or offscreen)
    set(xspe_gpu_resolutes screen)
elseif(XSPE_GPU STREQUAL "adreno")
    # an Adreno through KGSL (tools/ctil/resolute/adreno): the rasterizer's pictures copied by its 2D engine into the
    # window's scanout buffers (src/present/a8hosts.lisp), no screen resolute
    set(xspe_gpu_resolutes adreno)
elseif(XSPE_GPU STREQUAL "sgx")
    # the SGX: no resolute of a Vita yet, the reference SGX (src/isa/gxm/ref.lisp), its pictures on screen
    set(xspe_gpu_resolutes screen)
elseif(XSPE_GPU STREQUAL "dx8")
    # Direct3D 8 (tools/ctil/resolute/dx8: the planned calls made on the device), pictures on screen
    set(xspe_gpu_resolutes dx8,screen)
    set(xspe_dos_gpu_resolutes "")
elseif(XSPE_GPU STREQUAL "pica")
    # the PICA200 (tools/ctil/resolute/pica: no GPU on unix) and screen, as on the Voodoo
    set(xspe_gpu_resolutes pica,screen)
    set(xspe_dos_gpu_resolutes "")
elseif(XSPE_GPU STREQUAL "mtl")
    if(XSPE_WITH_METAL AND NOT APPLE)
        message(FATAL_ERROR "XSPE_GPU=mtl with XSPE_WITH_METAL=ON requires an Apple platform")
    endif()
    set(xspe_gpu_resolutes metal)
    set(xspe_dos_gpu_resolutes "")
elseif(XSPE_GPU STREQUAL "dx12")
    if(NOT WIN32)
        message(FATAL_ERROR "XSPE_GPU=dx12 requires Windows")
    endif()
    set(xspe_gpu_resolutes dx12)
    set(xspe_dos_gpu_resolutes "")
elseif(XSPE_GPU STREQUAL "d3dkmt_nv")
    if(NOT WIN32)
        message(FATAL_ERROR "XSPE_GPU=d3dkmt_nv requires Windows")
    endif()
    set(xspe_gpu_resolutes d3dkmt,d3dkmt_nv,screen)
    set(xspe_dos_gpu_resolutes "")
else()
    set(xspe_gpu_resolutes vulkan)
    set(xspe_dos_gpu_resolutes ,vulkan)
endif()
# The ROCm host (XSPE_GPU=vk-rocm, rocm): the hsa resolute beside the others (src/isa/rdna/host.lisp's calls: ROCm's
# HSA runtime by dlopen, compiled against the headers of XSPE_ROCM_DIR)
set(xspe_rocm_rt OFF)
if(XSPE_GPU STREQUAL "vk-rocm" OR XSPE_GPU STREQUAL "rocm")
    if(NOT EXISTS "${XSPE_ROCM_DIR}/include/hsa/hsa.h")
        message(FATAL_ERROR "XSPE_GPU=${XSPE_GPU}: the kit's hsa resolute needs ROCm's headers, and XSPE_ROCM_DIR="
            "'${XSPE_ROCM_DIR}' has no include/hsa/hsa.h (give -DXSPE_ROCM_DIR=<a ROCm prefix>)")
    endif()
    set(xspe_rocm_rt ON)
    string(APPEND xspe_gpu_resolutes ,hsa)
endif()
if(XSPE_PLATFORM STREQUAL "dos" AND XSPE_WITH_EXPLORE)
    # --explore reads its FILE with the C library (host-arg-file-read), which the dos resolute has not
    message(FATAL_ERROR "XSPE_WITH_EXPLORE=ON on MS-DOS: the dos resolute does not read --explore's FILE "
        "(host-arg-file-read, src/run/explore.lisp); -DXSPE_WITH_EXPLORE=OFF")
endif()
# (the abstract window state, tools/ctil/resolute/window, is every platform resolute's: their headers include it)
if(XSPE_PLATFORM STREQUAL "dos")
    include(${PROJECT_SOURCE_DIR}/cmake/dosplat.cmake)
    set(xspe_resolutes dos${xspe_dos_gpu_resolutes})
elseif(XSPE_ON_WINDOWS)
    set(xspe_resolutes win32,${xspe_gpu_resolutes})
else()
    set(xspe_resolutes unix,${xspe_gpu_resolutes})
endif()

if(XSPE_HOST_MISSING)
    # src/files.cmake warned what the host lacks
    message(STATUS "XSPE_HOST=${XSPE_HOST} is incomplete: the emulator binary is not built")
elseif(XSPE_GPU STREQUAL "voodoo" OR XSPE_GPU STREQUAL "sgx" OR XSPE_GPU STREQUAL "pica" OR XSPE_GPU STREQUAL "i915" OR XSPE_GPU STREQUAL "amdgpu" OR XSPE_GPU STREQUAL "d3dkmt_nv" OR XSPE_GPU STREQUAL "sw" OR XSPE_GPU STREQUAL "dx8" OR XSPE_GPU STREQUAL "adreno" OR XSPE_GPU STREQUAL "dx12" OR (XSPE_GPU STREQUAL "mtl" AND (APPLE OR NOT XSPE_WITH_METAL)) OR NOT XSPE_WITH_VULKAN OR (XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB))
    set(kit_c ${CMAKE_BINARY_DIR}/${XSPE_PREFIX}.c)
    set(kit_lisp ${XSPE_LISP})
    # the plans of each pair onto the CPU host that declares them ahead (DEFINE-PAIR-PLANS, src/isel/pair.lisp), one
    # rule for every pair (cmake/pairplans.cmake): searched once per change of what they depend on, with the host's
    # tiles file when the host declares one (DEFINE-HOST-TILES), and loaded right before src/isel/recplans.lisp,
    # which keeps the recompiler's plans before the machine's own areas. kit_plans_<pair>: a pair's files
    include(${PROJECT_SOURCE_DIR}/cmake/pairplans.cmake)
    xspe_host_tiles(kit_tiles ${XSPE_HOST})
    set(kit_pair_plans)
    foreach(pair ${xspe_isel_host_pairs})
        xspe_pair_plans(kit_plans_${pair} ${pair} "${kit_tiles}")
        list(APPEND kit_pair_plans ${kit_plans_${pair}})
    endforeach()
    if(kit_pair_plans)
        list(FIND kit_lisp ${PROJECT_SOURCE_DIR}/src/isel/recplans.lisp at)
        if(at LESS 0)
            message(FATAL_ERROR "kit.cmake: no src/isel/recplans.lisp in XSPE_LISP")
        endif()
        list(INSERT kit_lisp ${at} ${kit_pair_plans})
    endif()
    # grv's plans on gen 9's EU (src/isel/grvrules.lisp, cmake/grvi915.lisp), proved once per change of what
    # they depend on and loaded right after the back end that turns them into its switches
    if(XSPE_GPU STREQUAL "i915" AND XSPE_I915_GEN EQUAL 90)
        set(kit_grvplans ${XSPE_GEN_DIR}/grvi915pl.lisp)
        set(kit_grvplans_in ${XSPE_CORE} ${XSPE_I915} ${XSPE_ISEL_CORE} ${XSPE_ISEL_I915} ${XSPE_ISEL_GRV}
            ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp)
        add_custom_command(OUTPUT ${kit_grvplans}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${kit_grvplans_in}"
                -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvi915.lisp -DOUT=${kit_grvplans}
                -DWORKERS=${XSPE_CTIL_WORKERS} ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
            DEPENDS ctil ${kit_grvplans_in} ${PROJECT_SOURCE_DIR}/cmake/grvi915.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
            COMMENT "isel: grv's plans on gen 9's EU"
            VERBATIM)
        list(FIND kit_lisp ${PROJECT_SOURCE_DIR}/src/isel/grvi915.lisp at)
        if(at LESS 0)
            message(FATAL_ERROR "kit.cmake: no src/isel/grvi915.lisp in XSPE_LISP")
        endif()
        math(EXPR at "${at} + 1")
        list(INSERT kit_lisp ${at} ${kit_grvplans})
    endif()
    # grv's plans on AVX2's lanes (src/isel/x86lanes.lisp, cmake/grvx64.lisp), the same way, after grvx64.lisp
    if(XSPE_GRVX64)
        set(kit_grvx64plans ${XSPE_GEN_DIR}/grvx64pl.lisp)
        set(kit_grvx64plans_in ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_GRV}
            ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp ${PROJECT_SOURCE_DIR}/src/isel/x86class.lisp
            ${PROJECT_SOURCE_DIR}/src/isel/x86lanes.lisp)
        add_custom_command(OUTPUT ${kit_grvx64plans}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${kit_grvx64plans_in}"
                -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvx64.lisp -DOUT=${kit_grvx64plans}
                -DWORKERS=${XSPE_CTIL_WORKERS} ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
            DEPENDS ctil ${kit_grvx64plans_in} ${PROJECT_SOURCE_DIR}/cmake/grvx64.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
            COMMENT "isel: grv's plans on AVX2's lanes"
            VERBATIM)
        list(FIND kit_lisp ${PROJECT_SOURCE_DIR}/src/isel/grvx64.lisp at)
        if(at LESS 0)
            message(FATAL_ERROR "kit.cmake: no src/isel/grvx64.lisp in XSPE_LISP")
        endif()
        math(EXPR at "${at} + 1")
        list(INSERT kit_lisp ${at} ${kit_grvx64plans})
    endif()
    # grv's plans on the Adreno's ir3 (src/isel/grvrules.lisp, cmake/grvadreno.lisp), the same way, after grvadreno.lisp:
    # searched with the model's own files (the kit's src/isa/adreno ones)
    if(XSPE_GPU STREQUAL "adreno")
        set(kit_grvadrenoplans ${XSPE_GEN_DIR}/grvadrenopl.lisp)
        set(kit_adreno_files)
        foreach(f ${kit_lisp})
            if(f MATCHES "/src/isa/adreno/")
                list(APPEND kit_adreno_files ${f})
            endif()
        endforeach()
        set(kit_grvadrenoplans_in ${XSPE_CORE} ${kit_adreno_files} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp
            ${PROJECT_SOURCE_DIR}/src/isel/ir3.lisp ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp)
        # the GPU's draws native (DraVee, 09/12: "Tudo nativo, de preferencia pra GPU"): its plans under the unsafe float
        # model whatever XSPE_FLOAT_MODEL is, so the SFU's approximate functions serve; the CPU keeps the build's
        list(TRANSFORM kit_grvadrenoplans_in REPLACE "/fmodelexact\\.lisp$" "/fmodelunsafe.lisp")
        add_custom_command(OUTPUT ${kit_grvadrenoplans}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${kit_grvadrenoplans_in}"
                -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvadreno.lisp -DOUT=${kit_grvadrenoplans}
                -DWORKERS=${XSPE_CTIL_WORKERS} ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
            DEPENDS ctil ${kit_grvadrenoplans_in} ${PROJECT_SOURCE_DIR}/cmake/grvadreno.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
            COMMENT "isel: grv's plans on the Adreno's ir3"
            VERBATIM)
        list(FIND kit_lisp ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp at)
        if(at LESS 0)
            message(FATAL_ERROR "kit.cmake: no src/isel/grvadreno.lisp in XSPE_LISP")
        endif()
        math(EXPR at "${at} + 1")
        list(INSERT kit_lisp ${at} ${kit_grvadrenoplans})
    endif()
    # grv's plans on RDNA (src/isel/grvrules.lisp, cmake/grvrdna.lisp), the same way, after grvrdna.lisp:
    # searched with the model's own files (the kit's src/isa/rdna ones)
    if(XSPE_GPU STREQUAL "amdgpu")
        set(kit_grvrdnaplans ${XSPE_GEN_DIR}/grvrdnapl.lisp)
        set(kit_rdna_files)
        foreach(f ${kit_lisp})
            if(f MATCHES "/src/isa/rdna/")
                list(APPEND kit_rdna_files ${f})
            endif()
        endforeach()
        set(kit_grvrdnaplans_in ${XSPE_CORE} ${kit_rdna_files} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp
            ${PROJECT_SOURCE_DIR}/src/isel/rdna.lisp ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp)
        list(TRANSFORM kit_grvrdnaplans_in REPLACE "/fmodelexact\\.lisp$" "/fmodelunsafe.lisp")
        add_custom_command(OUTPUT ${kit_grvrdnaplans}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${kit_grvrdnaplans_in}"
                -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvrdna.lisp -DOUT=${kit_grvrdnaplans}
                -DWORKERS=${XSPE_CTIL_WORKERS} ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
            DEPENDS ctil ${kit_grvrdnaplans_in} ${PROJECT_SOURCE_DIR}/cmake/grvrdna.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
            COMMENT "isel: grv's plans on RDNA"
            VERBATIM)
        list(FIND kit_lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp at)
        if(at LESS 0)
            message(FATAL_ERROR "kit.cmake: no src/isel/grvrdna.lisp in XSPE_LISP")
        endif()
        math(EXPR at "${at} + 1")
        list(INSERT kit_lisp ${at} ${kit_grvrdnaplans})
    endif()
    # grv's plans on SPIR-V (cmake/grvspv.lisp), under the unsafe float model so GPU transcendentals serve
    list(FIND kit_lisp ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp grvspv_at)
    if(grvspv_at GREATER_EQUAL 0)
        set(kit_grvspvplans ${XSPE_GEN_DIR}/grvspvpl.lisp)
        set(kit_grvspvplans_in ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV}
            ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp)
        list(TRANSFORM kit_grvspvplans_in REPLACE "/fmodelexact\\.lisp$" "/fmodelunsafe.lisp")
        add_custom_command(OUTPUT ${kit_grvspvplans}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${kit_grvspvplans_in}"
                -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvspv.lisp -DOUT=${kit_grvspvplans}
                -DWORKERS=${XSPE_CTIL_WORKERS} ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
            DEPENDS ctil ${kit_grvspvplans_in} ${PROJECT_SOURCE_DIR}/cmake/grvspv.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
            COMMENT "isel: grv's plans on SPIR-V"
            VERBATIM)
        math(EXPR grvspv_at "${grvspv_at} + 1")
        list(INSERT kit_lisp ${grvspv_at} ${kit_grvspvplans})
    endif()
    # the Voodoo2 pair's table of the units (src/isel/rdpvd.lisp), made once per change of what it
    # depends on (cmake/rdpvdkeys.lisp) and loaded before rdpvd.lisp
    list(FIND kit_lisp ${PROJECT_SOURCE_DIR}/src/isel/rdpvd.lisp at)
    if(at GREATER_EQUAL 0)
        set(kit_keys ${XSPE_GEN_DIR}/rdpvdkeys.lisp)
        set(kit_keys_in ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_RDP} ${XSPE_VOODOO} ${PROJECT_SOURCE_DIR}/src/isel/rdpvd.lisp)
        add_custom_command(OUTPUT ${kit_keys}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${kit_keys_in}"
                -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/rdpvdkeys.lisp -DOUT=${kit_keys}
                ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
            DEPENDS ctil ${kit_keys_in} ${PROJECT_SOURCE_DIR}/cmake/rdpvdkeys.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
                ${PROJECT_SOURCE_DIR}/tools/ctil/lisp/prelude.lisp
            COMMENT "isel: the Voodoo2 pair's table of the units"
            VERBATIM)
        list(INSERT kit_lisp ${at} ${kit_keys})
    endif()
    # the Voodoo's PCI and window (src/isa/voodoo/host.lisp): the dos resolute has them, on unix
    # the voodoo resolute
    if(XSPE_VOODOO_GPU AND NOT XSPE_PLATFORM STREQUAL "dos" AND NOT XSPE_GPU STREQUAL "voodoo")
        set(xspe_resolutes ${xspe_resolutes},voodoo)
    endif()
    if(XSPE_GPU STREQUAL "mtl")
        set(xspe_gpu_limits_target mtl_limits)
    else()
        set(xspe_gpu_limits_target vk_limits)
    endif()
    set(kit_rsp ${XSPE_GEN_DIR}/kit.rsp)
    include(${PROJECT_SOURCE_DIR}/cmake/rsp.cmake)
    xspe_write_rsp(${kit_rsp} ${kit_lisp} ${XSPE_MAIN})
    add_custom_command(OUTPUT ${kit_c}
        COMMAND $<TARGET_FILE:ctil> @${xspe_ctilw_rsp} --emit ${kit_c} ${xspe_ctil_cache_args} -R ${xspe_resolutes}
            --prefix ${XSPE_PREFIX} @${kit_rsp}
        DEPENDS ctil ${xspe_gpu_limits_target} ${xspe_ctilw_rsp} ${kit_rsp} ${kit_lisp} ${XSPE_MAIN} ${PROJECT_SOURCE_DIR}/tools/ctil/lisp/prelude.lisp
        COMMENT "ctil: the ${XSPE_MACHINE_PATH} machine to C"
        VERBATIM)
    if(XSPE_PLATFORM STREQUAL "dos")
        dos_kit_target(${kit_c})
        return()
    endif()
    if(XSPE_GPU STREQUAL "voodoo")
        set(xspe_gpu_rt ${xspe_rt}/voodoo/voodoo.c ${xspe_rt}/screen/screen.c)
    elseif(XSPE_GPU STREQUAL "sgx" OR XSPE_GPU STREQUAL "i915" OR XSPE_GPU STREQUAL "sw")
        set(xspe_gpu_rt ${xspe_rt}/screen/screen.c)
    elseif(XSPE_GPU STREQUAL "amdgpu")
        set(xspe_gpu_rt ${xspe_rt}/amdgpu/amdgpu.c ${xspe_rt}/screen/screen.c)
    elseif(XSPE_GPU STREQUAL "adreno")
        set(xspe_gpu_rt ${xspe_rt}/adreno/adreno.c)
    elseif(XSPE_GPU STREQUAL "pica")
        set(xspe_gpu_rt ${xspe_rt}/pica/pica.c ${xspe_rt}/screen/screen.c)
    elseif(XSPE_GPU STREQUAL "dx8")
        set(xspe_gpu_rt ${xspe_rt}/dx8/dx8.c ${xspe_rt}/screen/screen.c)
    elseif(XSPE_GPU STREQUAL "mtl")
        if(XSPE_WITH_METAL)
            set(xspe_gpu_rt ${xspe_rt}/metal/metal.m ${xspe_rt}/metal/present.m ${xspe_rt}/metal/guest.c)
            set_source_files_properties(${xspe_rt}/metal/metal.m ${xspe_rt}/metal/present.m
                PROPERTIES COMPILE_OPTIONS "-fno-objc-arc")
        else()
            set(xspe_gpu_rt ${xspe_rt}/nogpu/nogpu_mtl.c)
        endif()
    elseif(XSPE_GPU STREQUAL "dx12")
        set(xspe_gpu_rt ${xspe_rt}/dx12/dx12.c ${xspe_rt}/dx12/present.c)
    elseif(XSPE_GPU STREQUAL "d3dkmt_nv")
        set(xspe_gpu_rt ${xspe_rt}/d3dkmt/d3dkmt.c ${xspe_rt}/d3dkmt_nv/d3dkmt_nv.c ${xspe_rt}/screen/screen.c)
    elseif(XSPE_WITH_VULKAN)
        set(xspe_gpu_rt ${xspe_rt}/vulkan/vulkan.c ${xspe_rt}/vulkan/present.c)
    else()
        set(xspe_gpu_rt ${xspe_rt}/nogpu/nogpu.c)
    endif()
    if(XSPE_VOODOO_GPU AND NOT XSPE_GPU STREQUAL "voodoo")
        list(APPEND xspe_gpu_rt ${xspe_rt}/voodoo/voodoo.c)
    endif()
    if(xspe_rocm_rt)
        list(APPEND xspe_gpu_rt ${xspe_rt}/hsa/hsa.c)
    endif()
    if(XSPE_ON_WINDOWS)
        set(xspe_os_rt ${xspe_rt}/win32/win32.c ${xspe_rt}/unix/media.c)
        # the host network (XSPE_NET_HOST): Winsock's, else net.c's none of the resolute
        if(NOT XSPE_NET_HOST_IS STREQUAL "none" OR NOT XSPE_PLATFORM STREQUAL "win32")
            list(APPEND xspe_os_rt ${xspe_rt}/win32/net.c)
        endif()
    else()
        set(xspe_os_rt ${xspe_rt}/unix/unix.c ${xspe_rt}/unix/media.c ${xspe_rt}/unix/net.c)
        # the network host's poll (XSPE_NET_HOST, unix/netpoll.h): io_uring by its system calls or by liburing
        if(XSPE_NET_HOST_IS STREQUAL "io_uring_raw")
            set(xspe_net_defs CTIL_NET_IO_URING_RAW)
        elseif(XSPE_NET_HOST_IS STREQUAL "io_uring_lib")
            set(xspe_net_defs CTIL_NET_IO_URING_LIB)
        endif()
        # the audio host's one file (XSPE_AUDIO_HOST, cmake/switch.cmake): oss.c, alsa.c, pulse.c or pipewire.c
        if(XSPE_AUDIO_HOST_IS MATCHES "^(oss|alsa|pulse|pipewire|tinyalsa)$")
            list(APPEND xspe_os_rt ${xspe_rt}/unix/${XSPE_AUDIO_HOST_IS}.c)
        elseif(XSPE_AUDIO_HOST_IS MATCHES "^(aaudio|opensles)$")
            list(APPEND xspe_os_rt ${xspe_rt}/android/${XSPE_AUDIO_HOST_IS}.c)
        endif()
        # an Android app: the activity's glue (ANativeActivity_onCreate, the kit's main on a thread of its own)
        if(XSPE_PLATFORM STREQUAL "android" AND NOT XSPE_ANDROID_ROOTED)
            list(APPEND xspe_os_rt ${xspe_rt}/android/app.c)
        endif()
    endif()
    # a cc build with tools/xcc, where tools/cbcaot builds: the kit's twin beside it, kit.c by xcc (below)
    set(kit_twin OFF)
    if(XSPE_KIT_CC STREQUAL "cc" AND XSPE_BUILD_XCC AND xspe_kit_cc_aot_here)
        set(kit_twin ON)
    endif()
    if(XSPE_KIT_CC STREQUAL "xcc" OR kit_twin)
        # kit.c by xcc and cbcaot (cmake/kitcc-aot.cmake): the object of its image's blocks in its place, made
        # with the definitions and include directories the C compiler would have given it
        set(kit_aot ${CMAKE_BINARY_DIR}/${XSPE_PREFIX}.aot.o)
        file(GLOB kit_rt_headers ${xspe_rt}/*/*.h)
        add_custom_command(OUTPUT ${kit_aot}
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot> -DKITC=${kit_c}
                -DIMAGE=${CMAKE_BINARY_DIR}/${XSPE_PREFIX}.img -DOUT=${kit_aot}
                "-DDEFS=$<JOIN:$<TARGET_PROPERTY:${XSPE_PREFIX},COMPILE_DEFINITIONS>,|>"
                "-DINCS=$<JOIN:$<TARGET_PROPERTY:${XSPE_PREFIX},INCLUDE_DIRECTORIES>,|>"
                -P ${PROJECT_SOURCE_DIR}/cmake/kitcc-aot.cmake
            DEPENDS xcc cbcaot ${kit_c} ${kit_rt_headers} ${PROJECT_SOURCE_DIR}/cmake/kitcc-aot.cmake
            COMMENT "xcc and cbcaot: the ${XSPE_MACHINE} machine's C to an object"
            VERBATIM)
    endif()
    if(XSPE_KIT_CC STREQUAL "xcc")
        add_executable(${XSPE_PREFIX} ${kit_aot} ${xspe_os_rt} ${xspe_gpu_rt})
        target_link_libraries(${XSPE_PREFIX} PRIVATE cbcaot_lib)
    elseif(XSPE_PLATFORM STREQUAL "android" AND NOT XSPE_ANDROID_ROOTED)
        # an app: the kit is the activity's library (cmake/android.cmake), lib<name>.so in the APK
        add_library(${XSPE_PREFIX} SHARED ${kit_c} ${xspe_os_rt} ${xspe_gpu_rt})
        target_link_libraries(${XSPE_PREFIX} PRIVATE android log)   # app.c: the activity, __android_log_print
    else()
        add_executable(${XSPE_PREFIX} ${kit_c} ${xspe_os_rt} ${xspe_gpu_rt})
    endif()
    if(XSPE_PLATFORM STREQUAL "android")
        xspe_android_kit(${XSPE_PREFIX})
    elseif(XSPE_PLATFORM STREQUAL "win32")
        xspe_win32_kit(${XSPE_PREFIX})
    endif()
    set_target_properties(${XSPE_PREFIX} PROPERTIES OUTPUT_NAME ${XSPE_KIT_NAME})
    # the frame's schedule (docs/hostisa.md): the build's hosts' command tables solved, the table the run loop's
    # deadline wait follows
    include(${PROJECT_SOURCE_DIR}/cmake/hostisa.cmake)
    xspe_hostisa_table(${XSPE_PREFIX})
    # Through ccache (cmake/ccache.cmake), kit.c's compile names no path outside the build tree: the resolutes'
    # headers by a link in the tree, so that the object is the same compilation in every tree whose kit.c
    # and headers hold the same bytes, and a tree takes the one another tree compiled
    set(xspe_rt_inc ${xspe_rt})
    if(xspe_ccache AND CMAKE_HOST_UNIX)
        file(CREATE_LINK ${xspe_rt} ${CMAKE_BINARY_DIR}/resolute SYMBOLIC)
        set(xspe_rt_inc ${CMAKE_BINARY_DIR}/resolute)
    endif()
    # the files the binary reads at run time from the build folder (the 3DS's shared font: cmake/ctr.cmake)
    if(TARGET ctr_shared_font)
        add_dependencies(${XSPE_PREFIX} ctr_shared_font)
    endif()
    # Horizon's shared fonts (cmake/plfont.cmake): their bytes, which the unix resolute copies (unix.h)
    if(XSPE_PL_FONTS_C)
        target_sources(${XSPE_PREFIX} PRIVATE ${XSPE_PL_FONTS_C})
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_PL_FONTS)
    endif()
    target_compile_options(${XSPE_PREFIX} PRIVATE ${XSPE_HOST_C_FLAGS})
    target_link_options(${XSPE_PREFIX} PRIVATE ${XSPE_HOST_LINK_FLAGS})
    # the generated C: functions and variables it does not use are normal
    set_source_files_properties(${kit_c} PROPERTIES COMPILE_OPTIONS
        "-Wno-unused-variable;-Wno-unused-label;-Wno-unused-parameter;-Wno-unused-function;-Wno-unused-but-set-variable")
    target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_PREFIX=${XSPE_PREFIX}
        "CTIL_ENV_PREFIX=\"${xspe_env_prefix}_\"")
    target_include_directories(${XSPE_PREFIX} PRIVATE ${xspe_rt_inc}/common ${xspe_rt_inc}/unix ${xspe_rt_inc}/android ${xspe_rt_inc}/win32
        ${xspe_rt_inc}/vulkan ${xspe_rt_inc}/dx12 ${xspe_rt_inc}/metal ${xspe_rt_inc}/voodoo ${xspe_rt_inc}/screen
        ${xspe_rt_inc}/pica ${xspe_rt_inc}/dx8 ${xspe_rt_inc}/hsa ${xspe_rt_inc}/d3dkmt ${xspe_rt_inc}/amdgpu ${xspe_rt_inc}/d3dkmt_nv ${xspe_rt_inc}/adreno
        ${xspe_rt_inc}/window ${XSPE_GEN_DIR})
    if(xspe_rocm_rt)
        target_include_directories(${XSPE_PREFIX} PRIVATE ${XSPE_ROCM_DIR}/include)
        target_link_libraries(${XSPE_PREFIX} PRIVATE ${CMAKE_DL_LIBS})
    endif()
    # the checkout's commit for the window's title, looked up at each build (cmake/commit.cmake)
    add_custom_target(${XSPE_PREFIX}_commit
        COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -DOUT=${XSPE_GEN_DIR}/xspe_commit.h
            -P ${PROJECT_SOURCE_DIR}/cmake/commit.cmake
        BYPRODUCTS ${XSPE_GEN_DIR}/xspe_commit.h VERBATIM)
    add_dependencies(${XSPE_PREFIX} ${XSPE_PREFIX}_commit)
    if(XSPE_GPU STREQUAL "voodoo" OR XSPE_GPU STREQUAL "sgx" OR XSPE_GPU STREQUAL "pica" OR XSPE_GPU STREQUAL "i915" OR XSPE_GPU STREQUAL "amdgpu" OR XSPE_GPU STREQUAL "d3dkmt_nv" OR XSPE_GPU STREQUAL "sw" OR XSPE_GPU STREQUAL "dx8" OR XSPE_GPU STREQUAL "adreno" OR XSPE_GPU STREQUAL "mtl" OR XSPE_GPU STREQUAL "dx12"
            OR xspe_gpu_rt MATCHES "/nogpu/")
        # the window without a Vulkan surface (also with no presenter at all: XSPE_WITH_VULKAN=OFF) (tools/ctil/resolute/sdl3/sdl3.c, tools/ctil/resolute/window)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_SDL3_NO_VULKAN CTIL_WINDOW_NO_VULKAN)
        if(XSPE_GPU STREQUAL "mtl" AND XSPE_WITH_METAL)
            target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_SDL3_METAL)
        endif()
    elseif(XSPE_WITH_VULKAN)
        target_include_directories(${XSPE_PREFIX} PRIVATE ${XSPE_VULKAN_INCLUDE})
    endif()
    # XSPE_NATIVE_CFLAGS come with add_compile_options (a build is for the system it is made on)
    target_compile_options(${XSPE_PREFIX} PRIVATE -O2 -Wall -Wextra)
    # the GPU the build's limits come from is the one the binary opens: by its identity in <build>/gen/vkgpu.h
    # (cmake/hostgpu.cmake, tools/ctil/resolute/vulkan/gpupick.h)
    add_dependencies(${XSPE_PREFIX} ${xspe_gpu_limits_target})
    # the unix resolute's host threads (src/core/sched, XSPE_THREADS_HOST)
    find_package(Threads REQUIRED)
    if(XSPE_GPU STREQUAL "mtl")
        if(XSPE_WITH_METAL)
            if(CMAKE_SYSTEM_NAME STREQUAL "iOS")
                target_link_libraries(${XSPE_PREFIX} PRIVATE "-framework Metal" "-framework QuartzCore"
                    "-framework Foundation" "-framework UIKit")
            else()
                target_link_libraries(${XSPE_PREFIX} PRIVATE "-framework Metal" "-framework QuartzCore"
                    "-framework Foundation" "-framework AppKit")
            endif()
        endif()
    elseif(XSPE_GPU STREQUAL "dx12")
        target_link_libraries(${XSPE_PREFIX} PRIVATE d3d12 dxgi dxguid)
    elseif(XSPE_WITH_VULKAN AND NOT XSPE_GPU STREQUAL "voodoo" AND NOT XSPE_GPU STREQUAL "sgx" AND NOT XSPE_GPU STREQUAL "pica" AND NOT XSPE_GPU STREQUAL "i915" AND NOT XSPE_GPU STREQUAL "amdgpu" AND NOT XSPE_GPU STREQUAL "d3dkmt_nv" AND NOT XSPE_GPU STREQUAL "sw" AND NOT XSPE_GPU STREQUAL "dx8" AND NOT XSPE_GPU STREQUAL "adreno")
        target_link_libraries(${XSPE_PREFIX} PRIVATE ${XSPE_VULKAN_LIB})
    endif()
    if(WIN32 OR (XSPE_PLATFORM STREQUAL "win32" AND NOT XSPE_NET_HOST_IS STREQUAL "none"))
        target_link_libraries(${XSPE_PREFIX} PRIVATE ws2_32 iphlpapi)
    endif()
    target_link_libraries(${XSPE_PREFIX} PRIVATE m Threads::Threads)
    if(xspe_net_defs)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE ${xspe_net_defs})
    endif()
    # the file host's reads (XSPE_FILE_HOST, unix/filerd.h and win32/filerd.h)
    string(TOUPPER "${XSPE_FILE_HOST_IS}" xspe_file_u)
    target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_FILE_${xspe_file_u})
    if(XSPE_NET_HOST_IS STREQUAL "io_uring_lib" OR XSPE_FILE_HOST_IS STREQUAL "io_uring_lib")
        target_include_directories(${XSPE_PREFIX} PRIVATE ${XSPE_LIBURING_INCLUDE_DIRS})
        target_link_libraries(${XSPE_PREFIX} PRIVATE ${XSPE_LIBURING_LINK_LIBRARIES})
    endif()
    if(XSPE_MEDIA_HOST_IS STREQUAL "ffmpeg")
        # the media state's ffmpeg back end (tools/ctil/resolute/media/medffm.c, through unix/media.c)
        if(NOT DEFINED CPM_SOURCE_CACHE AND DEFINED ENV{CPM_SOURCE_CACHE})
            set(CPM_SOURCE_CACHE "$ENV{CPM_SOURCE_CACHE}" CACHE PATH "Directory to download CPM dependencies")
        endif()
        list(APPEND CMAKE_MODULE_PATH "${PROJECT_SOURCE_DIR}/cmake/cpmutil")
        include(CPMUtil)
        AddJsonPackage(NAME ffmpeg DOWNLOAD_ONLY FORCE_BUNDLED_PACKAGE ON)
        include(${PROJECT_SOURCE_DIR}/cmake/ffmpeg.cmake)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_MEDIA_FFMPEG)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_MEDIA_SLICE_THREADS=${XSPE_MEDIA_SLICE_THREADS})
        if(XSPE_MEDIA_UNSAFE_DECODE)
            target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_MEDIA_UNSAFE_DECODE=1)
        endif()
        target_link_libraries(${XSPE_PREFIX} PRIVATE FFmpeg::avcodec FFmpeg::swscale)
    endif()
    if(XSPE_MEDIA_HOST_IS STREQUAL "i915")
        # the media state's i915 back end (tools/ctil/resolute/media/medmfx.c, through unix/media.c): H.264 and
        # JPEG on the model's video engine, its headers made from the descriptions (tools/isagen/mfxgen.cmake); no
        # library
        include(${PROJECT_SOURCE_DIR}/tools/isagen/mfxgen.cmake)
        xspe_mfxgen(${XSPE_GEN_DIR}/mfx kit_mfxgen)
        add_dependencies(${XSPE_PREFIX} kit_mfxgen)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_MEDIA_I915)
        target_include_directories(${XSPE_PREFIX} PRIVATE ${XSPE_GEN_DIR}/mfx)
    endif()
    set(xspe_want_sdl3 ${XSPE_WITH_SDL3})
    if(NOT XSPE_WINDOW_HOST_IS STREQUAL "sdl3" AND NOT XSPE_INPUT_HOST_IS STREQUAL "sdl3" AND NOT XSPE_AUDIO_HOST_IS STREQUAL "sdl3")
        if(NOT XSPE_SDL3_INCLUDE OR NOT XSPE_SDL3_LIBRARY)
            # native/raw window, input and audio hosts need no SDL 3: avoid a misleading "no window, input or audio" warning
            set(xspe_want_sdl3 OFF)
        endif()
    endif()
    xspe_window_check(xspe_sdl3 xspe_icon xspe_window_warnings "${xspe_want_sdl3}" "${XSPE_SDL3_INCLUDE}"
        "${XSPE_SDL3_LIBRARY}" "${XSPE_RSVG_CONVERT}")
    foreach(w IN LISTS xspe_window_warnings)
        message(WARNING "${w}")
    endforeach()
    if(xspe_sdl3)
        target_sources(${XSPE_PREFIX} PRIVATE ${xspe_rt}/sdl3/sdl3.c)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_HAVE_SDL3)
        target_include_directories(${XSPE_PREFIX} PRIVATE ${xspe_rt_inc}/sdl3 ${XSPE_SDL3_INCLUDE})
        target_link_libraries(${XSPE_PREFIX} PRIVATE ${XSPE_SDL3_LIBRARY})
    endif()
    # the input host (XSPE_INPUT_HOST, cmake/switch.cmake; docs/hid.md, "Back ends"): its file alone, and
    # CTIL_INPUT_<HOST>; none has no file (the platform's hid.c has its functions). One that cannot be built here
    # is refused, never swapped
    string(TOUPPER ${XSPE_INPUT_HOST_IS} xspe_ih_u)
    target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_INPUT_${xspe_ih_u})
    if(NOT XSPE_INPUT_HOST_IS STREQUAL "none")
        # a back end in a file of its own: hid.c's none functions left out
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_INPUT_EXTERN)
    endif()
    if(XSPE_INPUT_HOST_IS STREQUAL "sdl3")
        if(NOT xspe_sdl3)
            message(FATAL_ERROR "XSPE_INPUT_HOST=sdl3: this build has no SDL 3 (XSPE_WITH_SDL3, SDL3/SDL.h, a "
                "display or not): -DXSPE_INPUT_HOST=none")
        endif()
        target_sources(${XSPE_PREFIX} PRIVATE ${xspe_rt}/sdl3/hidsdl.c)
    elseif(XSPE_INPUT_HOST_IS STREQUAL "evdev")
        target_sources(${XSPE_PREFIX} PRIVATE ${xspe_rt}/unix/evdev.c)
    elseif(XSPE_INPUT_HOST_IS STREQUAL "ainput")
        target_sources(${XSPE_PREFIX} PRIVATE ${xspe_rt}/android/ainput.c)
    elseif(XSPE_INPUT_HOST_IS MATCHES "^x11_raw")
        # the x11_raw window's connection (cmake/switch.cmake refuses another window host): the core events, XI2's
        # raw events, or both
        target_sources(${XSPE_PREFIX} PRIVATE ${xspe_rt}/hid/hidxraw.c)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_XRAW_INPUT)
        if(NOT XSPE_INPUT_HOST_IS STREQUAL "x11_raw_core")
            target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_XRAW_XI2)
        endif()
        if(XSPE_INPUT_HOST_IS STREQUAL "x11_raw_xi2")
            target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_XRAW_XI2_ONLY)
        endif()
    elseif(XSPE_INPUT_HOST_IS STREQUAL "x11_xinput" OR XSPE_INPUT_HOST_IS STREQUAL "x11_core")
        # the x11_xcb (or x11_xlib) window's XCB connection
        target_sources(${XSPE_PREFIX} PRIVATE ${xspe_rt}/hid/hidxcb.c)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_XCB_INPUT)
        if(XSPE_INPUT_HOST_IS STREQUAL "x11_xinput")
            target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_XCB_XI2)
        endif()
    endif()
    if(XSPE_INPUT_HOST_IS STREQUAL "winmm")
        target_sources(${XSPE_PREFIX} PRIVATE ${xspe_rt}/win32/hidmsg.c)
        target_link_libraries(${XSPE_PREFIX} PRIVATE user32 winmm)
    endif()
    if(XSPE_INPUT_HOST_IS MATCHES "^rawinput")
        target_sources(${XSPE_PREFIX} PRIVATE ${xspe_rt}/win32/hidraw.c)
        target_link_libraries(${XSPE_PREFIX} PRIVATE user32)
        if(XSPE_INPUT_HOST_IS STREQUAL "rawinput_xinput")
            target_sources(${XSPE_PREFIX} PRIVATE ${xspe_rt}/win32/hidxinput.c)
            target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_XINPUT)
            target_link_libraries(${XSPE_PREFIX} PRIVATE ${XSPE_XINPUT_LIB})
        elseif(XSPE_INPUT_HOST_IS STREQUAL "rawinput_xinput_dll")
            target_sources(${XSPE_PREFIX} PRIVATE ${xspe_rt}/win32/hidxinput.c)
            target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_XINPUT CTIL_XINPUT_DLL)
        endif()
    endif()
    # the window host (XSPE_WINDOW_HOST, cmake/switch.cmake; docs/window.md): window.c, and the back end's one file
    # with its CTIL_WINDOW_<HOST> and its family's (CTIL_WINDOW_SDL, _X11, _WIN), its libraries linked; a host that
    # cannot be built here is refused, never swapped
    xspe_window_target(${XSPE_PREFIX} ${xspe_rt} ${xspe_rt_inc} "${xspe_sdl3}")
    # the audio host (XSPE_AUDIO_HOST, cmake/switch.cmake; docs/audio.md, "Hosts"): CTIL_AUDIO_HOST and its own
    # CTIL_AUDIO_<HOST>, its library linked; a host that cannot be built here is refused, never swapped
    string(TOUPPER ${XSPE_AUDIO_HOST_IS} xspe_ah_u)
    target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_AUDIO_HOST="${XSPE_AUDIO_HOST_IS}" CTIL_AUDIO_${xspe_ah_u})
    # XSPE_AUDIO_PACE=free (the switch audio-free): the resolute neither paces nor opens a device unasked
    if(XSPE_AUDIO_FREE)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_AUDIO_PACE_FREE)
    endif()
    if(XSPE_AUDIO_HOST_IS STREQUAL "sdl3" AND NOT xspe_sdl3 AND NOT WIN32)
        message(FATAL_ERROR "XSPE_AUDIO_HOST=sdl3: this build has no SDL 3 (XSPE_WITH_SDL3, SDL3/SDL.h): another host "
            "(oss, alsa, pulse, pipewire) or none")
    elseif(XSPE_AUDIO_HOST_IS STREQUAL "oss")
        if(NOT XSPE_HAVE_OSS)
            message(FATAL_ERROR "XSPE_AUDIO_HOST=oss: <sys/soundcard.h> is not here")
        endif()
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_HAVE_OSS)
    elseif(XSPE_AUDIO_HOST_IS MATCHES "^(alsa|pulse|pipewire)$")
        string(REPLACE "pulse" "PULSE" v ${xspe_ah_u})
        if(NOT TARGET PkgConfig::XSPE_PC_${v})
            message(FATAL_ERROR "XSPE_AUDIO_HOST=${XSPE_AUDIO_HOST_IS}: pkg-config does not find its library "
                "(alsa, libpulse, libpipewire-0.3)")
        endif()
        target_link_libraries(${XSPE_PREFIX} PRIVATE PkgConfig::XSPE_PC_${v})
    elseif(XSPE_AUDIO_HOST_IS STREQUAL "aaudio")
        target_link_libraries(${XSPE_PREFIX} PRIVATE aaudio)
    elseif(XSPE_AUDIO_HOST_IS STREQUAL "opensles")
        target_link_libraries(${XSPE_PREFIX} PRIVATE OpenSLES)
    elseif(XSPE_AUDIO_HOST_IS STREQUAL "asio")
        # win32.c's ring functions the driver's, win32.h's HOST-AUDIO-STORE the mixer's write into its buffers;
        # COM (CoCreateInstance, CLSIDFromString), the registry, GetDesktopWindow
        target_sources(${XSPE_PREFIX} PRIVATE ${xspe_rt}/win32/asio.c)
        target_link_libraries(${XSPE_PREFIX} PRIVATE ole32 advapi32 user32)
    endif()
    if(xspe_icon)
        # the window's icon: dist/mascot.svg drawn when the binary is built (cmake/icon.cmake)
        add_custom_command(OUTPUT ${XSPE_GEN_DIR}/xspe_icon.h
            COMMAND ${CMAKE_COMMAND} -DRSVG=${XSPE_RSVG_CONVERT} -DSVG=${PROJECT_SOURCE_DIR}/dist/mascot.svg -DSIZE=256
                -DOUT=${XSPE_GEN_DIR}/xspe_icon.h -P ${PROJECT_SOURCE_DIR}/cmake/icon.cmake
            DEPENDS ${PROJECT_SOURCE_DIR}/dist/mascot.svg ${PROJECT_SOURCE_DIR}/cmake/icon.cmake VERBATIM)
        target_sources(${XSPE_PREFIX} PRIVATE ${XSPE_GEN_DIR}/xspe_icon.h)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_SDL3_ICON)
    endif()
    # The twin (docs/run.md, "The kit's compiler"): ${XSPE_PREFIX}_xcc, <binary>.xcc, the kit with kit.c's
    # object made by xcc and cbcaot, every other source, definition, include directory, option, library and
    # dependency the kit's own; xcc_kit_twin runs both and wants the same answers
    if(kit_twin)
        get_target_property(kit_srcs ${XSPE_PREFIX} SOURCES)
        list(FIND kit_srcs ${kit_c} at)
        list(REMOVE_AT kit_srcs ${at})
        add_executable(${XSPE_PREFIX}_xcc ${kit_aot} ${kit_srcs})
        set_target_properties(${XSPE_PREFIX}_xcc PROPERTIES OUTPUT_NAME ${XSPE_KIT_NAME}.xcc)
        foreach(p COMPILE_DEFINITIONS COMPILE_OPTIONS INCLUDE_DIRECTORIES LINK_OPTIONS LINK_LIBRARIES
                MANUALLY_ADDED_DEPENDENCIES)
            get_target_property(v ${XSPE_PREFIX} ${p})
            if(NOT v)
                continue()
            elseif(p STREQUAL "MANUALLY_ADDED_DEPENDENCIES")
                add_dependencies(${XSPE_PREFIX}_xcc ${v})
            else()
                set_property(TARGET ${XSPE_PREFIX}_xcc PROPERTY ${p} "${v}")
            endif()
        endforeach()
        target_link_libraries(${XSPE_PREFIX}_xcc PRIVATE cbcaot_lib)
    endif()
    # the kit compile report (tools/xcc/kitreport.py, tools/xcc/README.md): this kit.c by xcc and cbcaot, clang
    # -O2 and gcc -O2, with the kit's definitions, include directories and C flags, into <build>/kitcc-report
    if(XSPE_BUILD_XCC AND xspe_kit_cc_aot_here)
        find_program(XSPE_PYTHON3 python3)
        if(CMAKE_C_COMPILER_ID STREQUAL "Clang")
            set(kit_report_clang ${CMAKE_C_COMPILER})
        else()
            find_program(kit_report_clang clang)
        endif()
        if(CMAKE_C_COMPILER_ID STREQUAL "GNU")
            set(kit_report_gcc ${CMAKE_C_COMPILER})
        else()
            find_program(kit_report_gcc gcc)
        endif()
        add_custom_target(kit_cc_report
            COMMAND ${XSPE_PYTHON3} ${PROJECT_SOURCE_DIR}/tools/xcc/kitreport.py --kitc ${kit_c}
                --xcc $<TARGET_FILE:xcc> --cbcaot $<TARGET_FILE:cbcaot> --clang ${kit_report_clang}
                --gcc ${kit_report_gcc} --out ${CMAKE_BINARY_DIR}/kitcc-report --label ${XSPE_MACHINE_ID}
                "-D$<JOIN:$<TARGET_PROPERTY:${XSPE_PREFIX},COMPILE_DEFINITIONS>,;-D>"
                "-I$<JOIN:$<TARGET_PROPERTY:${XSPE_PREFIX},INCLUDE_DIRECTORIES>,;-I>"
                --flag=-std=c99 --flag=-ffp-contract=off "$<LIST:TRANSFORM,${XSPE_NATIVE_CFLAGS},PREPEND,--flag=>"
            DEPENDS xcc cbcaot ${kit_c}
            COMMENT "the ${XSPE_MACHINE} kit's C by xcc, clang -O2 and gcc -O2: kitcc-report/report.md"
            COMMAND_EXPAND_LISTS VERBATIM)
    endif()
else()
    message(STATUS "no Vulkan headers or loader: the emulator binary is not built")
endif()
