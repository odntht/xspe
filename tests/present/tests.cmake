# SPDX-License-Identifier: GPL-3.0-or-later
# The presenter: a hand-built RSX frame through it, against the reference
# device and Vulkan (golden output), and lowered with the vulkan resolute
# on the real device (pixels of the shown frame against gpu.out); the PS1
# GPU's primitives through its exact rasterizer against the reference.
set(present_t ${CMAKE_CURRENT_LIST_DIR})
# the device layer's byte-swapping copy against its byte-by-byte reference (no device needed)
add_test(NAME present_swapcopy
    COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DT=${present_t}
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/present -P ${present_t}/swapcopy.cmake)
# the driver table (tools/ctil/resolute/vulkan/bans.h) against stand-in devices (no device needed)
add_test(NAME present_bans
    COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DT=${present_t}
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/present -P ${present_t}/bans.cmake)
# the GPU a run opens (tools/ctil/resolute/vulkan/gpupick.h) among stand-in devices (no device needed)
add_test(NAME present_gpupick
    COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DT=${present_t}
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gpupick -P ${present_t}/gpupick.cmake)
# the build's GPU found among two drivers' and pinned to its own (cmake/vkgpuid.cmake), on a stand-in vulkaninfo
if(NOT WIN32)
    add_test(NAME hostgpu_vkgpuid
        COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/vkgpuid
            -P ${present_t}/vkgpuid.cmake)
endif()
# configure-time bans checked at run time against stand-in devices (and present.c on a live GPU when Vulkan exists,
# XSPE_VULKAN_INCLUDE and XSPE_VULKAN_LIB as cmake/kit.cmake found them)
add_test(NAME present_bans_runtime
    COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX} -DSRC=${PROJECT_SOURCE_DIR}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DT=${present_t} -DGEN=${XSPE_GEN_DIR}
        -DSPEC=${PROJECT_SOURCE_DIR}/src/isa/vk/gen/limits.lisp -DAPI=1.3
        -DVKDEVICE=${PROJECT_SOURCE_DIR}/cmake/vkdevice.cmake -DBANS=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/vulkan/bans.h
        -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/bans_runtime -P ${present_t}/bans_runtime.cmake)
set_tests_properties(present_bans_runtime PROPERTIES RUN_SERIAL TRUE)  # its live part opens the GPU
# XSPE_VK_LIMITS=dynamic floor refusal (<prefix>_vk_rt_fill against stand-in devices, and present.c against a
# raised-floor dynamic vklimits.h on a live GPU when Vulkan exists)
add_test(NAME present_vk_floor_refusal
    COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX} -DSRC=${PROJECT_SOURCE_DIR}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DT=${present_t} -DGEN=${XSPE_GEN_DIR}
        -DSPEC=${PROJECT_SOURCE_DIR}/src/isa/vk/gen/limits.lisp -DAPI=1.3
        -DVKDEVICE=${PROJECT_SOURCE_DIR}/cmake/vkdevice.cmake -DBANS=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/vulkan/bans.h
        -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/floor_refusal -P ${present_t}/floor_refusal.cmake)
set_tests_properties(present_vk_floor_refusal PROPERTIES RUN_SERIAL TRUE)
# gpu.cmake's UNORM_TOL=1 pixel-probe comparison helper: interior +-1 allowed, exact/bounds/count mismatches fail
add_test(NAME present_unorm_check
    COMMAND ${CMAKE_COMMAND} -DGPU_CMAKE=${present_t}/gpu.cmake -DOUT=${CMAKE_CURRENT_BINARY_DIR}/unorm_check
        -P ${present_t}/unorm_check.cmake)
# a picture's place for the console's mode: the largest of its aspect, centred; told to the device layer once
xspe_eval_test(present_fit ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/fit.lisp)
# a shader with 64-bit integers on a device without shaderInt64: refused, counted and said once (vkgfx.lisp)
xspe_eval_test(present_int64_refusal ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/int64_refusal.lisp)
# presenter profiling hooks (lib:prof-present, prof-record-finish, prof-record-upload) with zero-overhead disabled path
xspe_eval_test(present_prof ${XSPE_CORE} ${XSPE_LIB} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/prof.lisp)
# unread page buckets skipped on writes while asked buckets invalidate readers (texcache.lisp, progs.lisp)
xspe_eval_test(present_texcache_unread ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/texcache_unread.lisp)
# persistent progs disk shader cache keys, pack/unpack round-trip, and corruption rejection (progs.lisp)
xspe_eval_test(present_progs_disk_cache ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/progs_disk_cache.lisp)
# the key of a kept shader changes with anything that makes it, read after the cache itself too (shader_cache_id.cmake)
add_test(NAME present_shader_cache_id
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} "-DINPUT=${XSPE_CORE};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT}"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/shader_cache_id -P ${present_t}/shader_cache_id.cmake)
# dirty byte-range to 2D Y-row band conversion, clamping, and full-upload fallback (texcache.lisp)
xspe_eval_test(present_texcache_dirty_band ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/texcache_dirty_band.lisp)
# Vulkan present-tex-cache-sync partial dirty-band upload parity (texup.lisp)
xspe_eval_test(present_vk_dirty_band ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/vk_dirty_band.lisp)
# rtcache-occupied-p counter transitions and do-rtcache-overlapping empty fast path lowered to C
xspe_lower_test(rtcache_occupied ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_RTCACHE} ${present_t}/rtcache_occupied.lisp)
# present-paged-put-wmem contiguous page coalescing and unmapped hole zeroing (vkcache.lisp)
xspe_eval_test(present_paged_wmem ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/paged_wmem.lisp)
# pdraw.lisp topology/restart/divisor handling, bounds checks, and frame.lisp upload headroom auto-flush
xspe_eval_test(present_pdraw ${XSPE_CORE} ${present_t}/pdrawfmt.lisp ${XSPE_SPIRV} ${XSPE_VK_PINNED} ${XSPE_PRESENT} ${present_t}/pdraw.lisp)
# staged-buffer cache, cbuf intra-draw dedup / continuation cache, and dynamic-state dirty bitmask
xspe_eval_test(present_bufcache_draw ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/bufcache_draw.lisp)
# deferred LOAD_OP_CLEAR target visibility, pr-sampled reset, skip clearing, and present-pass fast-path count sync
xspe_eval_test(present_deferclear ${XSPE_CORE} ${present_t}/deferclearfmt.lisp ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT}
    ${present_t}/deferclear.lisp)
# PR 10 Vulkan hazard-driven barriers (:vk-pages bufplan-barrier, sx write classification, pre-pass barrier trace)
xspe_eval_test(present_vk_barriers ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/vk_barriers.lisp)
# Vk descriptor bind deduplication in vkcache.lisp
xspe_eval_test(present_vk_desc_dedup ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/vk_desc_dedup.lisp)
# O(1) presenter pipeline HT, target MRU, and paircache view/texture HT lookup, eviction, and retirement parity
xspe_eval_test(present_o1_caches ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/o1_caches.lisp)
# backend-neutral present-replay-* facade delegation parity with vkgfx
xspe_eval_test(present_replay_api ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/replay_api.lisp)
# backend-neutral present-replay-async-* facade checks (enable, sync bypass, dedup, pump, poll, stats, reset)
xspe_eval_test(present_replay_async ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/replay_async.lisp)
# the shared refusal accounting on a synthetic guest format: a format is said once, eight fit, a reset clears
# (texrefusal.lisp). The synthetic format does not depend on the machine's format tables.
xspe_eval_test(present_texrefusal ${XSPE_CORE} ${present_t}/texrefmt.lisp
    ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${present_t}/texrefusal.lisp)
# the RSX frame tests load the PS3 machine's Vulkan glue (src/sys/ps3/present.lisp): in a PS3 build only; src/lib
# before them, whose SAY-ON says the glue's status line
if(XSPE_MACHINE STREQUAL "ps3")
    set(present_rsx ON)
else()
    set(present_rsx OFF)
endif()
set(present_rsx_grv ${XSPE_CORE_FMODEL_UNSAFE} ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp)
set(present_lisp ${XSPE_CORE} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV}
    ${present_rsx_grv} ${PROJECT_SOURCE_DIR}/src/sys/ps3/present.lisp)
if(present_rsx)
    set(present_lisp_pinned ${XSPE_CORE} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_SPIRV} ${XSPE_VK_PINNED} ${XSPE_PRESENT}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${present_rsx_grv} ${PROJECT_SOURCE_DIR}/src/sys/ps3/present.lisp)
    set(present_lisp_dyn ${XSPE_CORE} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_SPIRV} ${XSPE_VK_PINNED_DYN} ${XSPE_PRESENT}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${present_rsx_grv} ${PROJECT_SOURCE_DIR}/src/sys/ps3/present.lisp)
    xspe_eval_test(present_trace ${present_lisp_pinned} ${present_t}/frame.lisp ${present_t}/trace.lisp)
    # frame.lisp's arrays interleaved: each array to the upload buffer in one call (interleave.lisp)
    xspe_eval_test(present_interleave ${present_lisp_pinned} ${present_t}/interleave.lisp ${present_t}/trace.lisp)
    # an array drawn again in the same RSX run is not copied again; in the next run it is (reuse.lisp)
    xspe_eval_test(present_reuse ${present_lisp_pinned} ${present_t}/reuse.lisp ${present_t}/trace.lisp)
    # a target's memory written by the CPU or a copy after it, and the other way round: a texture there reads what
    # was written last (rttreuse.lisp)
    xspe_eval_test(present_rttreuse ${present_lisp_pinned} ${present_t}/rttreuse.lisp ${present_t}/rttreusetrace.lisp)
    # a display buffer over 64 KiB the CPU writes: a change of one word is uploaded, wherever it lies (cpuflip.lisp)
    xspe_eval_test(present_cpuflip ${present_lisp_pinned} ${present_t}/cpuflip.lisp ${present_t}/cpufliptrace.lisp)
    # each draw puts the RSX's constant bank in one call, the constants it had then (consts.lisp)
    xspe_eval_test(present_consts ${present_lisp_pinned} ${present_t}/consts.lisp ${present_t}/trace.lisp)
    # index arrays in one call each, the largest index found there, the restart index not counted (indices.lisp)
    xspe_eval_test(present_indices ${present_lisp_pinned} ${present_t}/indices.lisp ${present_t}/trace.lisp)
    # a target whose surface format has no Vulkan format, named (noformat.lisp)
    xspe_eval_test(present_noformat ${present_lisp_pinned} ${present_t}/noformat.lisp)
    # a texture the CPU goes on writing after its first use: each word seen in the next frame (texatlas.lisp)
    xspe_eval_test(present_texatlas ${present_lisp_pinned} ${present_t}/texatlas.lisp ${present_t}/cpufliptrace.lisp)
    # each draw's textures bound without push descriptors (textrace.lisp)
    xspe_eval_test(present_textrace ${present_lisp_pinned} ${present_t}/texgpu.lisp ${present_t}/textrace.lisp)
    # a masked colour clear: a draw with a colour write mask (clearmask.lisp)
    xspe_eval_test(present_cleartrace ${present_lisp_pinned} ${present_t}/clearmask.lisp ${present_t}/clearmasktrace.lisp)
    # a texture whose format has no Vulkan format: drawn without it, counted, said once (notexformat.lisp)
    xspe_eval_test(present_notexformat ${present_lisp_pinned} ${present_t}/notexformat.lisp)
    # a depth format of the spec's "one of", the device's picked at open (depthpick.lisp)
    xspe_eval_test(present_depthpick ${present_lisp_pinned} ${present_t}/depthpick.lisp)
    # the pipeline cache: retired pipelines destroyed when the next frame begins
    xspe_eval_test(present_cache ${present_lisp_pinned} ${present_t}/cache.lisp)
    # RSX samplers stay normalised in Vulkan even on unnormalised textures (SPIR-V divides by size)
    xspe_eval_test(present_rsxsampler ${present_lisp_pinned} ${present_t}/rsxsampler.lisp)
endif()
# the software rasterizer (XSPE_GPU=sw) on swscene.lisp's frame, its output against the golden, and the frame
# against the Vulkan presenter's on the ICD XSPE_TEST_VK_ICD names (lavapipe's by default: a CPU device; give
# NVIDIA's to compare with it): swgpu.cmake. Any build of the PS3 registers it: its lists name their files
if(present_rsx)
    set(xspe_lvp_icd "")
    foreach(d /usr/local/share/vulkan/icd.d /usr/share/vulkan/icd.d)
        if(NOT xspe_lvp_icd AND EXISTS ${d}/lvp_icd.x86_64.json)
            set(xspe_lvp_icd ${d}/lvp_icd.x86_64.json)
        endif()
    endforeach()
    set(XSPE_TEST_VK_ICD "${xspe_lvp_icd}" CACHE FILEPATH
        "the Vulkan ICD (a JSON manifest) present_swgpu compares the software rasterizer with: lavapipe or NVIDIA, never a desktop's GPU")
    set(present_sw_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_PRESENT_SW}
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/raster.lisp)
    set(present_sw_vkin "")
    if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
        set(present_sw_vkin ${present_lisp_pinned} ${present_t}/swscene.lisp ${present_t}/swscene_vk.lisp)
    endif()
    add_test(NAME present_swgpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_swgpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DT=${present_t}
            "-DSWINPUT=${present_sw_lisp};${present_t}/swscene.lisp;${present_t}/swscene_sw.lisp"
            "-DVKINPUT=${present_sw_vkin}" -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            -DVK_ICD=${XSPE_TEST_VK_ICD} -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_swgpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/swgpu -P ${present_t}/swgpu.cmake)
    set_tests_properties(present_swgpu PROPERTIES RUN_SERIAL TRUE)
    # the same frame with the programs as AVX2 code on the lanes (src/present/swlanes.lisp, the RSX's hooks
    # src/sys/ps3/rastergrv.lisp), where the
    # build has the CPU back end: the interpreter's output, byte for byte (its plans: the kit's, target kit)
    if(XSPE_GRVX64)
        set(present_swgrv_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_X86_BUILD} ${XSPE_PRESENT_SW}
            ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp
            ${PROJECT_SOURCE_DIR}/src/isel/x86class.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvx64.lisp
            ${XSPE_GEN_DIR}/grvx64pl.lisp ${PROJECT_SOURCE_DIR}/src/sys/ps3/raster.lisp
            ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp ${XSPE_PRESENT_SWLANES} ${PROJECT_SOURCE_DIR}/src/sys/ps3/rastergrv.lisp)
        add_test(NAME present_swgpu_grv
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_swgpu_grv.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DT=${present_t}
                "-DSWINPUT=${present_swgrv_lisp};${present_t}/swscene.lisp;${present_t}/swscene_sw.lisp"
                -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_swgpu.out
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/swgrv -P ${present_t}/swgpu.cmake)
        set_tests_properties(present_swgpu_grv PROPERTIES RUN_SERIAL TRUE)
        # the frame twice, the code region reset between (the recompiler's reset): the programs compiled again
        add_test(NAME present_swgpu_grv_reset
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_swgpu_grv_reset.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DT=${present_t}
                "-DSWINPUT=${present_swgrv_lisp};${present_t}/swscene.lisp;${present_t}/swscene_swreset.lisp"
                -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_swgpu_grv_reset.out
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/swgrvreset -P ${present_t}/swgpu.cmake)
        set_tests_properties(present_swgpu_grv_reset PROPERTIES RUN_SERIAL TRUE)
    endif()
endif()

if(WIN32)
    find_library(XSPE_VULKAN_LIB NAMES vulkan-1 vulkan HINTS "$ENV{VULKAN_SDK}/Lib")
else()
    find_library(XSPE_VULKAN_LIB vulkan)
endif()
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB AND present_rsx)
    add_test(NAME present_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/frame.lisp" -DEXPECTED=${present_t}/gpu.out
            # the device opened is the build's (cmake/vkgpuid.cmake): its name, said by the presenter
            "-DWANT_DEVICE=${XSPE_VK_DEVICE_NAME}"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/present -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the same frame with its arrays interleaved: the same pixels (interleave.lisp)
    add_test(NAME present_interleavegpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_interleavegpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/interleave.lisp" -DEXPECTED=${present_t}/gpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/interleavegpu -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_interleavegpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the arrays reused in a run and copied again in the next: the next run's new colours (reuse.lisp)
    add_test(NAME present_reusegpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_reusegpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/reuse.lisp" -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_reusegpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/reusegpu -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_reusegpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # a target and the memory under it, the newer sampled: the pixels (rttreuse.lisp)
    add_test(NAME present_rttreusegpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_rttreusegpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/rttreuse.lisp" -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_rttreusegpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rttreusegpu -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_rttreusegpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the pixels of the words the CPU changed in a display buffer (cpuflip.lisp)
    add_test(NAME present_cpuflipgpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_cpuflipgpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/cpuflip.lisp" -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_cpuflipgpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/cpuflipgpu -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_cpuflipgpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # more targets than the table holds, each sampled: none shows a target whose image was freed (targetevict.lisp)
    add_test(NAME present_targetevictgpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_targetevictgpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/targetevict.lisp" -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_targetevictgpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/targetevictgpu -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_targetevictgpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # a cube map whose faces are render targets: made of them, again when one was drawn (cubetarget.lisp)
    xspe_eval_test(present_cubetarget ${present_lisp_pinned} ${present_t}/cubetarget.lisp ${present_t}/cpufliptrace.lisp)
    # its pixels; a validation layer's message fails it (cubetarget.lisp)
    add_test(NAME present_cubetargetgpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_cubetargetgpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/cubetarget.lisp" -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_cubetargetgpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/cubetargetgpu -DACCEPT=${XSPE_ACCEPT} -DVALIDATE=ON -P ${present_t}/gpu.cmake)
    set_tests_properties(present_cubetargetgpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the pixels of what the CPU wrote into a texture between its uses (texatlas.lisp)
    add_test(NAME present_texatlasgpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_texatlasgpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/texatlas.lisp" -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_texatlasgpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/texatlasgpu -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_texatlasgpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the colours of the constants each draw had, the bank put in one call (consts.lisp)
    add_test(NAME present_constsgpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_constsgpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/consts.lisp" -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_constsgpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/constsgpu -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_constsgpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the same frame from index arrays: the same pixels, more commands (indices.lisp)
    add_test(NAME present_indicesgpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_indicesgpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/indices.lisp" -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_indicesgpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/indicesgpu -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_indicesgpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # textures, vertex formats, render to texture, write-back (texgpu.lisp)
    add_test(NAME present_texgpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_texgpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/texgpu.lisp" -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_texgpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/texgpu -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_texgpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # a dynamic build (XSPE_VK_LIMITS=dynamic, docs/build-models.md): the presenter fills vklimits.h's struct from
    # the device and asks it at run time (the sampler's anisotropy, mirror clamp, custom border). The frame of
    # present_gpu and the textures of present_texgpu: the pixels of the spec-pinned runs, as the plans are the
    # spec's (present_texgpu_dyn.out differs from present_texgpu.out only in the no-format line's source)
    foreach(t gpu texgpu)
        if(t STREQUAL "gpu")
            set(in ${present_t}/frame.lisp)
            set(want ${present_t}/gpu.out)
        else()
            set(in ${present_t}/texgpu.lisp)
            set(want ${PROJECT_SOURCE_DIR}/tests/golden/present_texgpu_dyn.out)
        endif()
        add_test(NAME present_${t}_dyn
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_${t}_dyn.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_DYN_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
                "-DINPUT=${present_lisp_dyn};${in}" -DEXPECTED=${want}
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/${t}_dyn -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
        set_tests_properties(present_${t}_dyn PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    endforeach()
    # the same textures with the device's BC formats and sampler anisotropy turned off as a driver table line
    # does (--vk-off): the DXT textures take the decode plan, the run's facts lose the feature (the driver
    # table at run time, kit_vk_rt_bans); the pixels of present_texgpu_dyn
    add_test(NAME present_texgpu_dynoff
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_texgpu_dynoff.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_DYN_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_dyn};${present_t}/texgpu.lisp"
            -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_texgpu_dynoff.out
            "-DARGS=--vk-off;VK_FORMAT_BC1_RGBA_UNORM_BLOCK,VK_FORMAT_BC2_UNORM_BLOCK,VK_FORMAT_BC3_UNORM_BLOCK,samplerAnisotropy"
            "-DEXPECT_ERR=VK_FORMAT_BC1_RGBA_UNORM_BLOCK off [(]--vk-off[)].*samplerAnisotropy taken as absent"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/texgpu_dynoff -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_texgpu_dynoff PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the DXT formats with random interpolated blocks: the GPU decode under the pinned spec limits with BC turned off
    # via --vk-off, bit-exact (texbc.lisp; present_texgpu samples BC1..3 natively on endpoint-only blocks)
    add_test(NAME present_texbc
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_texbc.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/texbc.lisp;${present_t}/texgpu.lisp"
            "-DARGS=--vk-off;VK_FORMAT_BC1_RGBA_UNORM_BLOCK,VK_FORMAT_BC2_UNORM_BLOCK,VK_FORMAT_BC3_UNORM_BLOCK"
            -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_texbc.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/texbc -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_texbc PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the same blocks sampled natively (VK_FORMAT_BC1..3 on, as on any device with BC): the device's own decoder
    # rounds the interpolated texels its way within the Khronos Data Format / D3D10-D3D12 BC1-BC3 spec bound
    # (3% of UNORM8 range: 0.03 * 255 = 7.65, so TEXEL_TOL=8; measured maxima: 1 on lavapipe, 2 on RADV,
    # 3/4/5 for BC1/BC2/BC3 on NVIDIA GeForce RTX 4090 driver 621.1.00, 10de:2684, 73/84/89 of 128 texels
    # differing, 246/384 total). Its golden is present_texbc.out without the three decode lines, never a run's
    # output (gpu.cmake refuses ACCEPT with TEXEL_TOL); a device without BC prints those lines and fails, as
    # present_texgpu
    add_test(NAME present_texbc_native
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_texbc_native.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/texbc.lisp;${present_t}/texgpu.lisp"
            -DTEXEL_TOL=8 -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_texbc_native.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/texbc_native -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_texbc_native PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the masked clear's pixels: the channels it masks keep the first clear's (clearmask.lisp)
    add_test(NAME present_cleargpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_cleargpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/clearmask.lisp" -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_cleargpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/cleargpu -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_cleargpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # a viewport over a space of its own: positions outside [-1, 1] drawn, cut at the clip (viewport.lisp)
    add_test(NAME present_viewgpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_viewgpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/viewport.lisp" -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_viewgpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/viewgpu -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_viewgpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # persistent on-disk SPIR-V shader cache in vkgfx/PS3: cold compile+save, warm disk hit skipping grv/grvspv
    # with bit-identical SPIR-V and inline FP constants, shader invalidation, and --shader-cache off opt-out
    add_test(NAME present_vkgfx_disk_cache
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_vkgfx_disk_cache.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_lisp_pinned};${present_t}/vkgfx_disk_cache.lisp"
            -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_vkgfx_disk_cache.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/vkgfx_disk_cache -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_vkgfx_disk_cache PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()
# gpu.cmake starts the presenter with no shader an earlier run kept in its folder (gpu_shader_cache.cmake; no device)
add_test(NAME present_gpu_shader_cache
    COMMAND ${CMAKE_COMMAND} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gpu_shader_cache -P ${present_t}/gpu_shader_cache.cmake)
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    # pipeline records and standalone replay (tools/ctil/resolute/vulkan/pipeline_record.*)
    add_test(NAME present_pipeline_records
        COMMAND ${CMAKE_COMMAND} -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DT=${present_t}
            -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/pipeline_records -P ${present_t}/pipeline_records.cmake)
    set_tests_properties(present_pipeline_records PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # persistent VkPipelineCache seeding, saving, and corrupt-blob recovery (present.c + vulkan.c + blobcache.h)
    add_test(NAME present_vk_pipeline_cache
        COMMAND ${CMAKE_COMMAND} -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DT=${present_t}
            -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/vk_pipeline_cache -P ${present_t}/vk_pipeline_cache.cmake)
    set_tests_properties(present_vk_pipeline_cache PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the PS1 GPU's random command streams drawn by the exact compute rasterizer against its
    # reference rasterizer, VRAM compared (raster.lisp); a validation layer's message fails it
    add_test(NAME present_raster
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_raster.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_PSXGPU};${present_t}/raster.lisp"
            -DEXPECTED=${present_t}/raster.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/raster -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_raster PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # sx's 64-bit integers, bulk data (UP) and atomics on a 32-bit raster memory, against Lisp's
    # arithmetic word for word (sxgpu.lisp); a validation layer's message fails it
    add_test(NAME present_sxgpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_sxgpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${present_t}/sxgpu.lisp"
            -DEXPECTED=${present_t}/sxgpu.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/sxgpu -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_sxgpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the GS's local memory on the device (src/sys/ps2/gsqueue.lisp): random transfers of every format, copies and
    # sprites, memory and pictures against the reference's (gsgpu.lisp); a validation layer's message fails it
    add_test(NAME present_gsgpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gsgpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gsgpu.lisp"
            -DEXPECTED=${present_t}/gsgpu.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gsgpu -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gsgpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the GS's primitives on the device against the reference (gsraster.lisp): random states and primitives,
    # memory compared with HLE's float bounds; a validation layer's message fails it
    add_test(NAME present_gsraster
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gsraster.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gsraster.lisp"
            -DEXPECTED=${present_t}/gsraster.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gsraster -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gsraster PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the GS's CLUT on the device (gsclut.lisp): sprites sharing a CLUT take a copy of it, made once a change
    # (and once a frame), not 1 KiB of it each dispatch; the upload space's bytes and the copies counted, the
    # memory equal to the reference's
    add_test(NAME present_gsclut
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gsclut.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gsclut.lisp"
            -DEXPECTED=${present_t}/gsclut.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gsclut -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gsclut PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # a CLUT loaded from pages the device drew (gsclutd.lisp, the hooks of --gs gpu): loaded there, in the
    # queue's order, with no read back; the CLUT brought back and the device's memory hashed
    add_test(NAME present_gsclutd
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gsclutd.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gsclutd.lisp"
            -DEXPECTED=${present_t}/gsclutd.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gsclutd -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gsclutd PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the GS's primitives queued and drawn in batches (gsbatch.lisp): overlapping ones with the depth test and
    # blending, 32- and 16-bit frames, points, a sprite sampling pages the batch wrote; the memory equal to the
    # reference's, 801 primitives in 3 dispatches
    add_test(NAME present_gsbatch
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gsbatch.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gsbatch.lisp"
            -DEXPECTED=${present_t}/gsbatch.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gsbatch -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gsbatch PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the GS's CLUT loads into a ring of rows (gsring.lisp): loads and indexed sprites in turn, the batch kept
    # queued but before a load of pages it writes and a load into a row it reads; the memory equal to the
    # reference's, 1201 loads and 3 batches
    add_test(NAME present_gsring
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gsring.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gsring.lisp"
            -DEXPECTED=${present_t}/gsring.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gsring -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gsring PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the GS's host to local transfers queued and dispatched together (gsxfer.lisp): back to back ones, some on
    # the page of the one before, CLUT loads of pages just sent, words cut into chunks; the memory equal to the
    # reference's, 210 transfers in 65 dispatches
    add_test(NAME present_gsxfer
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gsxfer.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gsxfer.lisp"
            -DEXPECTED=${present_t}/gsxfer.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gsxfer -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gsxfer PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # a primitive's pages listed once each (gspages.lisp): GSVK-PAGE-MARK against GSVK-PAGES-OF on random
    # rectangles; a batch drawn for the reason of its lowest page, a sampled one or one of two buffers; the
    # memory equal to the reference's
    add_test(NAME present_gspages
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gspages.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gspages.lisp"
            -DEXPECTED=${present_t}/gspages.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gspages -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gspages PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # every PSM a primitive may name drawn on the device (gspsm.lisp): FRAME in the Z and texture formats and in
    # PSMs the GS does not name, ZBUF and the texture in such PSMs; the memory equal to the reference's, none
    # declined
    add_test(NAME present_gspsm
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gspsm.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gspsm.lisp"
            -DEXPECTED=${present_t}/gspsm.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gspsm -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gspsm PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # primitives whose FRAME and ZBUF share pages (gsshare.lisp): a clear of all of local memory through both at
    # one base, an indexed sprite, random ones over each pair of formats, drawn page by page in the reference's
    # order; the memory equal to the reference's; a ZBUF a page past FRAME's and a line still declined
    add_test(NAME present_gsshare
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gsshare.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gsshare.lisp"
            -DEXPECTED=${present_t}/gsshare.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gsshare -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gsshare PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # primitives that sample pages they write (gsfeed.lisp): a scaled sprite of its own buffer, a PSMT8H texture
    # of its frame's alpha, triangles and sprites copying from their own buffer, random ones moved a few pixels;
    # the texels as they are or from a copy where the reference's order allows it; the memory equal to the
    # reference's
    add_test(NAME present_gsfeed
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gsfeed.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gsfeed.lisp"
            -DEXPECTED=${present_t}/gsfeed.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gsfeed -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gsfeed PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # a transfer's words into the upload buffer in one copy (gsspan.lisp): HOST-VKP-PUT-SPAN64's words low half
    # first, nothing past its span; 24-bit transfers across frame ends (a pixel's bits held) and across the upload
    # buffer's chunks of 32 MB; the memory equal to the reference's. Opened with mode 16: the buffer in device
    # memory the host writes where the device has resizable BAR (said either way)
    add_test(NAME present_gsspan
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gsspan.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gsspan.lisp"
            -DEXPECTED=${present_t}/gsspan.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gsspan -DVALIDATE=ON
            "-DARGS=--vk-upload-chunk;32"
            "-DEXPECT_ERR=the upload buffer is 8 allocations of 32 MB.*the upload buffer is in (device memory the host writes|host memory)"
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gsspan PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the same with the upload buffer kept in host memory (--vk-upload-host): the same words, the same memory
    add_test(NAME present_gsspanhost
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gsspanhost.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gsspan.lisp"
            -DEXPECTED=${present_t}/gsspan.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gsspanhost -DVALIDATE=ON
            "-DARGS=--vk-upload-host;1" "-DEXPECT_ERR=the upload buffer is in host memory [(]memory type [0-9]+[)]: --vk-upload-host"
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gsspanhost PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # host to local transfers the device takes stored there alone (gsmirror.lisp): the machine's memory not
    # written, each transfer ended where the reference's does, one read back for a local to host transfer of
    # one, a transfer read back in its middle newer on the device again; then all of it equal to the reference's
    add_test(NAME present_gsmirror
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gsmirror.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gsmirror.lisp"
            -DEXPECTED=${present_t}/gsmirror.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gsmirror -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gsmirror PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # headless frames not waited for at their end (frdefer.lisp): two in flight, the shown frame's pixels the
    # last frame's when read
    add_test(NAME present_frdefer
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_frdefer.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/frdefer.lisp"
            -DEXPECTED=${present_t}/frdefer.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/frdefer -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_frdefer PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the device's picture hashed by the device layer in one call (gshash.lisp): each frame's hash, and a row's
    # alone, the FNV-1a the CPU makes of the same picture
    add_test(NAME present_gshash
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gshash.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gshash.lisp"
            -DEXPECTED=${present_t}/gshash.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gshash -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gshash PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the device's picture hashed once its frame has run, not waited for (gshashlater.lisp): two frames in flight,
    # the hashes made at their slots' next waits, in the frames' order, each the CPU's; one hashed at once
    add_test(NAME present_gshashlater
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gshashlater.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_GS};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_GS_RASTER};${present_t}/gshashlater.lisp"
            -DEXPECTED=${present_t}/gshashlater.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gshashlater -DVALIDATE=ON
            -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_gshashlater PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # GX's draws through the shared Vulkan presenter (src/present/vkgfx.lisp + src/sys/gc/gpupresent.lisp), each compared
    # with the reference rasterizer's (--raster-check 1: "raster check copy C: EFB equal") (gxgpu.lisp)
    if(XSPE_GX)
        set(xspe_gc_present ${PROJECT_SOURCE_DIR}/src/sys/gc/gpupresent.lisp)
        add_test(NAME present_gxgpu
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gxgpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
                "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_GX};${XSPE_SPIRV};${XSPE_VK_PINNED};${XSPE_PRESENT};${XSPE_ISEL_CORE};${xspe_gc_present};${present_t}/gxgpu.lisp"
                -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_gxgpu.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gxgpu
                -DVALIDATE=ON -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
        set_tests_properties(present_gxgpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
        # GX's copies kept on the GPU against the same copies made on the CPU's side: each format's bytes once
        # written back, a kept copy sampled, a display copy's image, a CPU write inside a kept copy (gxcopy.lisp)
        add_test(NAME present_gxcopy
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_gxcopy.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
                "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_GX};${XSPE_SPIRV};${XSPE_VK_PINNED};${XSPE_PRESENT};${XSPE_ISEL_CORE};${xspe_gc_present};${present_t}/gxcopy.lisp"
                -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_gxcopy.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gxcopy
                -DVALIDATE=ON -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
        set_tests_properties(present_gxcopy PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    endif()
    # a PICA200 triangle through the shared Vulkan presenter (src/present/vkgfx.lisp + src/sys/ctr/present.lisp),
    # written back to guest memory in 8x8 tiles (picagpu.lisp)
    if(XSPE_PICA)
        set(xspe_ctr_present ${PROJECT_SOURCE_DIR}/src/sys/ctr/present.lisp)
        add_test(NAME present_picagpu
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_picagpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
                "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_PICA};${XSPE_SPIRV};${XSPE_VK_PINNED};${XSPE_PRESENT};${XSPE_ISEL_CORE};${xspe_ctr_present};${present_t}/picagpu.lisp"
                -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_picagpu.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/picagpu
                # the float-to-UNORM conversions: the vertex colours interpolated, the lit colour; the texture's
                # texels come through exact
                -DVALIDATE=ON -DUNORM_TOL=1 "-DUNORM_LINES=^(inside|lit) " -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
        set_tests_properties(present_picagpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
        # a D24S8 depth buffer loaded from and written back to guest memory, texture levels (picadep.lisp)
        add_test(NAME present_picadep
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_picadep.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
                "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_PICA};${XSPE_SPIRV};${XSPE_VK_PINNED};${XSPE_PRESENT};${XSPE_ISEL_CORE};${xspe_ctr_present};${present_t}/picadep.lisp"
                -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_picadep.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/picadep
                -DVALIDATE=ON -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
        set_tests_properties(present_picadep PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
        # the procedural texture against its description (picaproc.lisp)
        add_test(NAME present_picaproc
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_picaproc.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
                "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_PICA};${XSPE_SPIRV};${XSPE_VK_PINNED};${XSPE_PRESENT};${XSPE_ISEL_CORE};${xspe_ctr_present};${present_t}/picaproc.lisp"
                -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_picaproc.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/picaproc
                -DVALIDATE=ON -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
        set_tests_properties(present_picaproc PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
        # cube, projected and shadow textures (picacube.lisp)
        add_test(NAME present_picacube
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_picacube.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
                "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_PICA};${XSPE_SPIRV};${XSPE_VK_PINNED};${XSPE_PRESENT};${XSPE_ISEL_CORE};${xspe_ctr_present};${present_t}/picacube.lisp"
                -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_picacube.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/picacube
                -DVALIDATE=ON -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
        set_tests_properties(present_picacube PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
        # fragment lighting's shadow and bump map (picalit.lisp)
        add_test(NAME present_picalit
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_picalit.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
                "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_PICA};${XSPE_SPIRV};${XSPE_VK_PINNED};${XSPE_PRESENT};${XSPE_ISEL_CORE};${xspe_ctr_present};${present_t}/picalit.lisp"
                -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_picalit.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/picalit
                -DVALIDATE=ON -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
        set_tests_properties(present_picalit PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    endif()
    # the device layer with the SDL3 window compiles; SDL3 audio out plays
    find_path(XSPE_SDL3_INCLUDE SDL3/SDL.h)
    find_library(XSPE_SDL3_LIBRARY SDL3)
    find_program(XSPE_RSVG_CONVERT rsvg-convert)
    if(XSPE_SDL3_INCLUDE AND XSPE_SDL3_LIBRARY)
        get_filename_component(sdl3_libdir ${XSPE_SDL3_LIBRARY} DIRECTORY)
        add_test(NAME present_sdl3
            COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX} -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
                -DVKINC=${XSPE_VULKAN_INCLUDE} -DSDLINC=${XSPE_SDL3_INCLUDE} -DSDLLIB=${sdl3_libdir}
                -DT=${present_t} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/present -DRSVG=${XSPE_RSVG_CONVERT}
                -DSVG=${PROJECT_SOURCE_DIR}/dist/mascot.svg -DICON=${PROJECT_SOURCE_DIR}/cmake/icon.cmake
                -P ${present_t}/sdl3.cmake)
    endif()
endif()
if(APPLE)
    find_path(XSPE_SDL3_INCLUDE SDL3/SDL.h)
    find_library(XSPE_SDL3_LIBRARY SDL3)
    if(XSPE_SDL3_INCLUDE AND XSPE_SDL3_LIBRARY)
        get_filename_component(mtl_sdl3_libdir ${XSPE_SDL3_LIBRARY} DIRECTORY)
        add_test(NAME present_mtl_sdl3
            COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX} -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
                -DSDLINC=${XSPE_SDL3_INCLUDE} -DSDLLIB=${mtl_sdl3_libdir}
                -DT=${present_t} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/present_mtl
                -P ${present_t}/mtl_sdl3.cmake)
        set_tests_properties(present_mtl_sdl3 PROPERTIES RUN_SERIAL TRUE)
    endif()
endif()
# the Switch's 3D engine through the presenter (src/sys/nx/gpudraw.lisp): two clears, one of some channels, and a
# draw that is refused (mxgpu.lisp); in ctil --eval against the reference device and model (mxtrace.lisp), and on the
# real device
set(present_mx_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_BUILD_MODEL_LISP} ${XSPE_LIB} ${XSPE_NVMME_MME}
    ${XSPE_DEV_GPU_NVGPU_GM20B} ${XSPE_NVSASS_SM53} ${XSPE_NVSASS_SM53_SURF} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_VK_PINNED} ${XSPE_PRESENT}
    ${XSPE_ISEL_GRVXL} ${XSPE_ISEL_MXGFX} ${PROJECT_SOURCE_DIR}/src/sys/nx/gpucomp.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpucomp-sm53.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpuvk-sm53.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpuwb.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpudraw.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/nx/gpuvk-prog.lisp)
set(present_mx_dev_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_BUILD_MODEL_LISP} ${XSPE_LIB} ${XSPE_NVMME_MME}
    ${XSPE_DEV_GPU_NVGPU_GM20B} ${XSPE_NVSASS_SM53} ${XSPE_NVSASS_SM53_SURF} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_VK} ${XSPE_PRESENT}
    ${XSPE_ISEL_GRVXL} ${XSPE_ISEL_MXGFX} ${PROJECT_SOURCE_DIR}/src/sys/nx/gpucomp.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpucomp-sm53.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpuvk-sm53.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpuwb.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpudraw.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/nx/gpuvk-prog.lisp)
# Shared ctil --eval fixture for the 5 reference-model trace tests (mxtrace, mxdrawt, mxcleart, mxinput, mxreadytrace):
# evaluates present_mx_lisp (Maxwell/mxgfx/gpuvk) once and splits per-case outputs for golden comparison.
set(present_mx_trace_kit_dir ${CMAKE_CURRENT_BINARY_DIR}/mx-trace-kit)
set(present_mx_trace_kit_cases present_mxtrace present_mxdrawt present_mxcleart present_mxinput present_mxreadytrace)
set(present_mx_trace_kit_input
    ${present_mx_lisp}
    ${present_t}/mxgpu.lisp
    ${present_t}/mxdraw.lisp
    ${present_t}/mxclear.lisp
    ${present_t}/mxready.lisp
    ${present_t}/mxtrace.lisp
    ${present_t}/mxdrawt.lisp
    ${present_t}/mxcleart.lisp
    ${present_t}/mxinput.lisp
    ${present_t}/mxreadytrace.lisp
    ${present_t}/mxtracekit.lisp)
add_test(NAME present_mx_trace_kit
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/present_mx_trace_kit.rsp
        "-DINPUT=${present_mx_trace_kit_input}" "-DCASES=${present_mx_trace_kit_cases}"
        -DOUT=${present_mx_trace_kit_dir} ${xspe_lowcmp_cache} -DRUN_KIT=ON -P ${present_t}/tracekit.cmake)
set_tests_properties(present_mx_trace_kit PROPERTIES
    FIXTURES_SETUP present_mx_trace_kit
    PROCESSORS ${XSPE_CTIL_WORKERS})
set_property(GLOBAL PROPERTY xspe_input_present_mx_trace_kit "${present_mx_trace_kit_input}")
xspe_ctil_opts(TESTS present_mx_trace_kit OPTS --workers ${XSPE_CTIL_WORKERS} --set mx-trace-kit=1)
function(_present_mx_trace_test name expected)
    add_test(NAME ${name}
        COMMAND ${CMAKE_COMMAND} -DCHECK_CASE=ON -DGOT_FILE=${present_mx_trace_kit_dir}/${name}.out
            -DEXPECTED=${expected} -DGOT=${name}.out ${xspe_golden_args} -P ${present_t}/tracekit.cmake)
    set_tests_properties(${name} PROPERTIES
        LABELS golden
        FIXTURES_REQUIRED present_mx_trace_kit)
    if(XSPE_ECL_ORACLE)
        add_test(NAME ${name}_ecl
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/${name}_ecl.rsp -DECL=${XSPE_ECL}
                "-DINPUT=${ARGN}" -P ${xspe_tests}/eclcmp.cmake)
        set_tests_properties(${name}_ecl PROPERTIES LABELS oracle)
    endif()
endfunction()
_present_mx_trace_test(present_mxtrace ${XSPE_GOLDEN_DIR}/present_mxtrace.out
    ${present_mx_lisp} ${present_t}/mxgpu.lisp ${present_t}/mxtrace.lisp)
# the first draws (step 9f): SM53 programs translated at run time, cached, drawn; a dual vertex program; a program
# with a bad branch refused (mxdraw.lisp); in ctil --eval against the reference device and model (mxdrawt.lisp), and
# on the real device
_present_mx_trace_test(present_mxdrawt ${XSPE_GOLDEN_DIR}/present_mxdrawt.out
    ${present_mx_lisp} ${present_t}/mxdraw.lisp ${present_t}/mxdrawt.lisp)
_present_mx_trace_test(present_mxcleart ${XSPE_GOLDEN_DIR}/present_mxcleart.out
    ${present_mx_lisp} ${present_t}/mxclear.lisp ${present_t}/mxcleart.lisp)
# cube textures, mip levels > 0, and integer vertex attributes / colour targets / textures (mxcubemipint.lisp)
xspe_eval_test(present_mxcubemipintt ${present_mx_lisp} ${present_t}/mxcubemipint.lisp ${present_t}/mxcubemipintt.lisp)
xspe_eval_test(present_clearintt ${XSPE_CORE} ${present_t}/clearintfmt.lisp ${XSPE_SPIRV} ${XSPE_VK_PINNED} ${XSPE_PRESENT_VK} ${present_t}/clearintt.lisp)
# local only: the build's SM53 translator on a folder of ScarletNX corpus files, counts only (sm53corp.lisp); the
# programs come from games, so the test runs only where XSPE_TEST_SM53_CORPUS names such a folder, and nothing of it
# goes into git
find_program(XSPE_SPIRV_VAL spirv-val)
set(XSPE_TEST_SM53_CORPUS "" CACHE PATH "a folder of ScarletNX shader corpus files (*.snxs) for sm53spv_corpus")
if(XSPE_TEST_SM53_CORPUS)
    add_test(NAME sm53spv_corpus
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/sm53spv_corpus.rsp -DVAL=${XSPE_SPIRV_VAL} -DCORPUS=${XSPE_TEST_SM53_CORPUS}
            "-DINPUT=${present_mx_lisp};${present_t}/sm53corp.lisp" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/sm53corp
            -P ${present_t}/corpus.cmake)
    set_property(GLOBAL PROPERTY xspe_input_sm53spv_corpus "${present_mx_lisp};${present_t}/sm53corp.lisp")
endif()
# the generic texture cache: keys, hits, the GPU engines' writes over an entry, the bound (texcache.lisp)
xspe_eval_test(present_texcache ${present_mx_lisp} ${present_t}/texcache.lisp)
# a draw's vertex and constant buffers staged by GPU address, page by page (input.lisp, cbuf.lisp)
_present_mx_trace_test(present_mxinput ${XSPE_GOLDEN_DIR}/present_mxinput.out
    ${present_mx_lisp} ${present_t}/mxinput.lisp)
# a draw's textures and buffers made ready, the draw refused, on the reference device (mxready.lisp)
_present_mx_trace_test(present_mxreadytrace ${XSPE_GOLDEN_DIR}/present_mxreadytrace.out
    ${present_mx_lisp} ${present_t}/mxready.lisp ${present_t}/mxreadytrace.lisp)
set(present_mx_eval_tests present_mxcubemipintt)
set_property(TEST ${present_mx_eval_tests} PROPERTY PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS ${present_mx_eval_tests} OPTS --workers ${XSPE_CTIL_WORKERS})
set(present_nx_search_tests present_mx_trace_kit present_mxcubemipintt present_texcache)
if(XSPE_TEST_SM53_CORPUS)
    list(APPEND present_nx_search_tests sm53spv_corpus)
endif()
# the C compiler's launcher, as xspe_test_caches gives it (tests/CMakeLists.txt): empty for none
set(present_cc_launcher_arg "-DCC_LAUNCHER=${xspe_cc_launcher_esc}")
# RES_TARGET: the target that builds RES_DIR's objects (xspe_vk_resolute_objs), which the test declares with the label
# build:<target> so that tools/ci/run-tests.py builds it first
function(_present_vk_gpu_test name cc_arg res_dir res_target input expected out)
    add_test(NAME ${name}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/${name}.rsp
            -DPREFIX=${XSPE_PREFIX} ${cc_arg} ${present_cc_launcher_arg}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${input}" -DEXPECTED=${expected} -DOUT=${out} -DVALIDATE=ON
            -DRES_DIR=${res_dir} ${xspe_lowcmp_cache} ${ARGN} -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(${name} PROPERTIES
        SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    set_property(TEST ${name} APPEND PROPERTY LABELS build:${res_target})
    set_property(GLOBAL PROPERTY xspe_input_${name} "${input}")
endfunction()
# _present_mx_kit_test(name case expected out [-D...] [SETTINGS option value...]): the kit run with CASE, then the
# settings' options (src/core/setting.lisp)
function(_present_mx_kit_test name case expected out)
    cmake_parse_arguments(PARSE_ARGV 4 mx "" "" "SETTINGS")
    add_test(NAME ${name}
        COMMAND ${CMAKE_COMMAND} -DRUN_ONLY=ON -DBIN=${present_mx_kit_bin} "-DARGS=${case};${mx_SETTINGS}"
            -DEXPECTED=${expected} -DOUT=${out} -DVALIDATE=ON ${mx_UNPARSED_ARGUMENTS} -DACCEPT=${XSPE_ACCEPT}
            -P ${present_t}/gpu.cmake)
    set_tests_properties(${name} PROPERTIES
        SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE FIXTURES_REQUIRED present_mx_kit)
endfunction()
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    # the resolute objects the GPU tests link, built (and built again when their C files or headers change) by the
    # build: with the pinned vklimits.h and with the build's (tests/present/resolute.cmake). A test that links them
    # carries the label build:<target> (tools/ci/affected-tests.py, run-tests.py)
    include(${present_t}/resolute.cmake)
    set(present_vk_res_pinned_dir ${CMAKE_CURRENT_BINARY_DIR}/vk-resolute-pinned)
    xspe_vk_resolute_objs(xspe_vk_resolute_pinned ${present_vk_res_pinned_dir} "${XSPE_VK_PINNED_CC_ARG}")
    set(present_vk_res_dir ${CMAKE_CURRENT_BINARY_DIR}/vk-resolute)
    xspe_vk_resolute_objs(xspe_vk_resolute ${present_vk_res_dir} "${XSPE_CC_ARG}")
    set(present_mx_kit_dir ${CMAKE_CURRENT_BINARY_DIR}/mx-kit)
    if(WIN32)
        set(present_mx_kit_bin ${present_mx_kit_dir}/present.exe)
    else()
        set(present_mx_kit_bin ${present_mx_kit_dir}/present)
    endif()
    set(present_mx_kit_input
        ${present_mx_lisp}
        ${present_t}/mxgpu.lisp
        ${present_t}/mxvi.lisp
        ${present_t}/mxdraw.lisp
        ${present_t}/mxbindless.lisp
        ${present_t}/mxdetile.lisp
        ${present_t}/mxready.lisp
        ${present_t}/mxresident.lisp
        ${present_t}/mxcont.lisp
        ${present_t}/mxclear.lisp
        ${present_t}/mxwriteback.lisp
        ${present_t}/mxdecgpu.lisp
        ${present_t}/mxcorner.lisp
        ${present_t}/mxtopo.lisp
        ${present_t}/mxvid.lisp
        ${present_t}/mxldg.lisp
        ${present_t}/mxops.lisp
        ${present_t}/mxkit.lisp)
    add_test(NAME present_mx_kit
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/present_mx_kit.rsp
            -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG} ${present_cc_launcher_arg}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${present_mx_kit_input}" -DOUT=${present_mx_kit_dir}
            -DRES_DIR=${present_vk_res_pinned_dir} ${xspe_lowcmp_cache} -DBUILD_ONLY=ON -P ${present_t}/gpu.cmake)
    set_tests_properties(present_mx_kit PROPERTIES
        FIXTURES_SETUP present_mx_kit
        PROCESSORS ${XSPE_CTIL_WORKERS})
    set_property(TEST present_mx_kit APPEND PROPERTY LABELS build:xspe_vk_resolute_pinned)
    set_property(GLOBAL PROPERTY xspe_input_present_mx_kit "${present_mx_kit_input}")
    xspe_ctil_opts(TESTS present_mx_kit OPTS --workers ${XSPE_CTIL_WORKERS})
    list(APPEND present_nx_search_tests present_mx_kit)
    _present_mx_kit_test(present_mxgpu mxgpu ${PROJECT_SOURCE_DIR}/tests/golden/present_mxgpu.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxgpu -DUNORM_TOL=1 "-DUNORM_LINES=^(masked half|other half) ")  # the clears' colours
    _present_mx_kit_test(present_mxvi mxvi ${PROJECT_SOURCE_DIR}/tests/golden/present_mxvi.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxvi -DUNORM_TOL=1 "-DUNORM_LINES=^gpu target ")
    _present_mx_kit_test(present_mxdraw mxdraw ${PROJECT_SOURCE_DIR}/tests/golden/present_mxdraw.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxdraw
        # the bank's colour and draw 3's varying converted; draw 5's texel comes through exact
        -DUNORM_TOL=1 "-DUNORM_LINES=^(corner|middle) ")
    # bindless SM53 textures (TEX.B via MOV.C / LOP.C OR pair / updated cbuf, TLD.B via LDC)
    _present_mx_kit_test(present_mxbindless mxbindless ${PROJECT_SOURCE_DIR}/tests/golden/present_mxbindless.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxbindless)
    # the block linear detile shader, written from mx-bl-offset, against the CPU walk of mx-bl-offset (mxdetile.lisp)
    _present_mx_kit_test(present_mxdetile mxdetile ${PROJECT_SOURCE_DIR}/tests/golden/present_mxdetile.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxdetile)
    # the T239 (GA10F) block linear detile shader on the device against the CPU walk of mx-bl-offset (mxdetile.lisp)
    _present_vk_gpu_test(present_mxdetile_ga10f "${XSPE_VK_PINNED_CC_ARG}" ${present_vk_res_pinned_dir} xspe_vk_resolute_pinned
        "${XSPE_CORE};${PROJECT_SOURCE_DIR}/tests/dev/gpu/nvgpu/hlebuild.lisp;${XSPE_LIB};${XSPE_NVMME_MME2};${XSPE_DEV_GPU_NVGPU_GA10F};${XSPE_SPIRV};${XSPE_VK_PINNED};${XSPE_PRESENT_VK};${present_t}/t239def.lisp;${present_t}/mxdetile.lisp"
        ${PROJECT_SOURCE_DIR}/tests/golden/present_mxdetile_ga10f.out ${CMAKE_CURRENT_BINARY_DIR}/mxdetile-ga10f)
    # a draw's textures and buffers made ready, the draw refused; the images checked against the CPU (mxready.lisp)
    _present_mx_kit_test(present_mxready mxready ${PROJECT_SOURCE_DIR}/tests/golden/present_mxready.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxready)
    # GPU-resident render targets skipped on sync flush, written back on before-read / flush-all (mxresident.lisp)
    _present_mx_kit_test(present_mxresident mxresident ${PROJECT_SOURCE_DIR}/tests/golden/present_mxresident.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxresident)
    # kept draw resolves, pass/index continuations, and vertex-texture parts (mxcont.lisp)
    _present_mx_kit_test(present_mxcont mxcont ${PROJECT_SOURCE_DIR}/tests/golden/present_mxcont.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxcont -DUNORM_TOL=1 "-DUNORM_LINES=^p[12] ")
    # layered clears and partial stencil-mask clears (mxclear.lisp)
    _present_mx_kit_test(present_mxclear mxclear ${PROJECT_SOURCE_DIR}/tests/golden/present_mxclear.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxclear -DUNORM_TOL=1 "-DUNORM_LINES=^layer 0 ")
    # render target writeback to guest RAM (pitch, block-linear, BGRA, and mx-wrote invalidation)
    _present_mx_kit_test(present_mxwriteback mxwriteback ${PROJECT_SOURCE_DIR}/tests/golden/present_mxwriteback.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxwriteback)
    # masked colour clears on UINT and SINT targets (UINT/SINT shader pair & Flat varyings)
    add_test(NAME present_clearint
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_clearint.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${present_t}/clearintfmt.lisp;${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT_VK};${present_t}/clearint.lisp"
            -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/present_clearint.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/clearint -DVALIDATE=ON -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_clearint PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # GPU compute decode shaders (src/present/texdec.lisp): execute BC1..BC7, E5B9G9R9 and ASTC on the device
    add_test(NAME present_texdec_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_texdec_gpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_SPIRV};${XSPE_VK_PINNED};${XSPE_PRESENT_VK};${present_t}/texdecgpu.lisp"
            -DEXPECTED=${XSPE_GOLDEN_DIR}/present_texdecgpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/texdecgpu -DVALIDATE=ON -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_texdec_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # live Vulkan ETC1/ETC2/EAC optional-format pick (native when supported, GPU decode fallback when absent or off)
    add_test(NAME present_etc2_dyn
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_etc2_dyn.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_DYN_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/tests/isa/vk/etc2fmt.lisp;${XSPE_SPIRV};${XSPE_VK_PINNED_DYN};${XSPE_PRESENT_VK};${present_t}/etc2pick.lisp"
            -DEXPECTED=${XSPE_GOLDEN_DIR}/present_etc2_dyn.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/etc2_dyn -DVALIDATE=ON -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_etc2_dyn PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    add_test(NAME present_etc2_dynoff
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_etc2_dynoff.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_DYN_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/tests/isa/vk/etc2fmt.lisp;${XSPE_SPIRV};${XSPE_VK_PINNED_DYN};${XSPE_PRESENT_VK};${present_t}/etc2pick.lisp"
            "-DARGS=--vk-off;textureCompressionETC2"
            "-DEXPECT_ERR=textureCompressionETC2 off [(]--vk-off[)]"
            -DEXPECTED=${XSPE_GOLDEN_DIR}/present_etc2_dyn.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/etc2_dynoff -DVALIDATE=ON -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_etc2_dynoff PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    add_test(NAME present_dsaspect
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_dsaspect.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_VK_PINNED_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${XSPE_SPIRV};${XSPE_VK_PINNED};${XSPE_PRESENT_VK};${present_t}/dsaspect.lisp"
            -DEXPECTED=${XSPE_GOLDEN_DIR}/present_dsaspect.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/dsaspect -DVALIDATE=ON -DACCEPT=${XSPE_ACCEPT} -P ${present_t}/gpu.cmake)
    set_tests_properties(present_dsaspect PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # Switch (Maxwell/SM53) compressed texture upload path (mx-vk-texture -> mx-bl-detile -> texdec-dispatch-block);
    # disable native optional BC4/BC6H picking so texdec-dispatch-block decodes to R32_SFLOAT / RGBA16F
    _present_mx_kit_test(present_mxdec_gpu mxdecgpu ${XSPE_GOLDEN_DIR}/present_mxdecgpu.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxdecgpu
        SETTINGS --vk-off VK_FORMAT_BC6H_UFLOAT_BLOCK,VK_FORMAT_BC4_UNORM_BLOCK)
    _present_mx_kit_test(present_mxcorner mxcorner ${XSPE_GOLDEN_DIR}/present_mxcorner.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxcorner)
    _present_mx_kit_test(present_mxtopo mxtopo ${XSPE_GOLDEN_DIR}/present_mxtopo.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxtopo -DUNORM_TOL=1 "-DUNORM_LINES=^p[12] ")
    _present_mx_kit_test(present_mxvid mxvid ${XSPE_GOLDEN_DIR}/present_mxvid.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxvid -DUNORM_TOL=1 "-DUNORM_LINES=^(inst|pair) ")
    _present_mx_kit_test(present_mxldg mxldg ${XSPE_GOLDEN_DIR}/present_mxldg.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxldg)
    _present_mx_kit_test(present_mxops mxops ${XSPE_GOLDEN_DIR}/present_mxops.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxops)
    _present_vk_gpu_test(present_mxcubemipint "${XSPE_CC_ARG}" ${present_vk_res_dir} xspe_vk_resolute
        "${present_mx_dev_lisp};${present_t}/mxcubemipint.lisp" ${XSPE_GOLDEN_DIR}/present_mxcubemipint.out
        ${CMAKE_CURRENT_BINARY_DIR}/mxcubemipint)
    set(present_mx_gpu_tests present_mxdetile_ga10f present_mxcubemipint)
    set_property(TEST ${present_mx_gpu_tests} PROPERTY PROCESSORS ${XSPE_CTIL_WORKERS})
    xspe_ctil_opts(TESTS ${present_mx_gpu_tests} OPTS --workers ${XSPE_CTIL_WORKERS})
endif()
# Shared SM53 -> SPIR-V plan search (src/sys/nx/gpuvk-sm53.lisp, MX-DEFINE-SPV) warmed once for all present_mx_lisp tests
xspe_search_fixture(present_nx_search TESTS ${present_nx_search_tests} INPUT ${present_mx_lisp})
# the T239 (GA10F) block linear detile shader (src/present/detile.lisp from mx-bl-offset): SPIR-V module built and
# checked, and the exact T239 GOB swizzle verified against GM20B (t239det.lisp)
xspe_eval_test(present_mxdetile_ga10f_spv ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/dev/gpu/nvgpu/hlebuild.lisp
    ${XSPE_LIB} ${XSPE_NVMME_MME2} ${XSPE_DEV_GPU_NVGPU_GA10F} ${XSPE_SPIRV} ${XSPE_VK_PINNED} ${XSPE_PRESENT_VK}
    ${present_t}/t239det.lisp)
# GPU compute decode shaders (src/present/texdec.lisp): SPIR-V modules for BC1..BC7, E5B9G9R9, ASTC + spirv-val
add_test(NAME present_texdec
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_texdec.rsp -DVAL=${XSPE_SPIRV_VAL}
        "-DINPUT=${XSPE_CORE};${XSPE_SPIRV};${XSPE_VK_PINNED};${XSPE_PRESENT_VK};${present_t}/texdec.lisp"
        -DEXPECTED=${XSPE_GOLDEN_DIR}/present_texdec.out
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/texdec -P ${present_t}/texdec.cmake)
# the PICA200 presenter (src/present/pcraster.lisp, XSPE_GPU=pica): the PS1's primitives of our own planned onto the
# reference PICA200 or uploaded from the PS1's reference, the VRAMs compared. The presenter's planning (the state
# planner, the bake, the vertex program's cover) runs in the evaluator first: about 15 minutes
xspe_eval_test(present_pcraster ${XSPE_CORE} ${XSPE_PSXGPU} ${XSPE_PICA} ${XSPE_PICA_GPU_HOST} ${XSPE_ISEL_CORE}
    ${XSPE_ISEL_PICA} ${PROJECT_SOURCE_DIR}/src/present/pcpkg.lisp ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/bake.lisp ${PROJECT_SOURCE_DIR}/src/core/gfx/line.lisp
    ${PROJECT_SOURCE_DIR}/src/present/pcframe.lisp
    ${PROJECT_SOURCE_DIR}/src/present/pcraster.lisp ${present_t}/pcraster.lisp)
set_tests_properties(present_pcraster PROPERTIES TIMEOUT 2400)

# dedicated Direct3D 12 presenter (src/present/dx12*.lisp): eval/trace and live D3D12 GPU
xspe_eval_test(present_dx12_trace ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/surface.lisp ${XSPE_DX12} ${XSPE_DXIL} ${XSPE_PRESENT_DX12} ${present_t}/dx12trace.lisp)
xspe_eval_test(present_dx12_skip_units ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/surface.lisp ${XSPE_DX12} ${XSPE_DXIL} ${XSPE_PRESENT_DX12} ${present_t}/dx12_skip_units.lisp)
xspe_eval_test(present_dx12_refusal ${XSPE_CORE} ${present_t}/texrefmt.lisp ${PROJECT_SOURCE_DIR}/src/lib/surface.lisp ${XSPE_DX12} ${XSPE_DXIL} ${XSPE_PRESENT_DX12} ${present_t}/dx12_refusal.lisp)
# DX12 staged-buffer cache, cbuf dedup/continuation/elision, and dynamic-state dirty bitmask parity
xspe_eval_test(present_dx12_opt_parity ${XSPE_CORE} ${present_t}/mtlvfmt.lisp ${PROJECT_SOURCE_DIR}/src/lib/surface.lisp ${XSPE_DX12} ${XSPE_DXIL} ${XSPE_PRESENT_DX12} ${present_t}/dx12_opt_parity.lisp)
if(WIN32)
    add_test(NAME present_dx12_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/present_dx12_gpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG} ${present_cc_launcher_arg}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
            "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/src/lib/surface.lisp;${XSPE_DX12};${XSPE_DXIL};${XSPE_PRESENT_DX12};${present_t}/dx12gpu.lisp"
            -DEXPECTED=${XSPE_GOLDEN_DIR}/present_dx12_gpu.out
            -DACCEPT=${XSPE_ACCEPT} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/present_dx12_gpu
            ${xspe_lowcmp_cache} -P ${present_t}/dx12gpu.cmake)
    set_tests_properties(present_dx12_gpu PROPERTIES LABELS golden RUN_SERIAL TRUE)
    add_executable(present_dx12_cmd_root_guard
        ${present_t}/dx12_cmd_root_guard.c
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/win32/win32.c
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/dx12/dx12.c
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/dx12/present.c)
    target_compile_definitions(present_dx12_cmd_root_guard PRIVATE
        CTIL_PREFIX=${XSPE_PREFIX} "CTIL_ENV_PREFIX=\"${XSPE_ENV_PREFIX}_\"")
    target_include_directories(present_dx12_cmd_root_guard PRIVATE
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/win32
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/dx12)
    target_compile_options(present_dx12_cmd_root_guard PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
    target_link_libraries(present_dx12_cmd_root_guard PRIVATE d3d12 dxgi dxguid)
    add_test(NAME present_dx12_cmd_root_guard COMMAND present_dx12_cmd_root_guard --dx12-debug 1)
    set_tests_properties(present_dx12_cmd_root_guard PROPERTIES RUN_SERIAL TRUE TIMEOUT 60)
endif()
# shared grv -> DXIL presenter shader bridge (src/present/dx12grv.lisp)
set(present_dx12_grv_lisp ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/surface.lisp ${XSPE_DX12} ${XSPE_DXIL} ${XSPE_ISEL_CORE} ${XSPE_ISEL_DXIL}
    ${XSPE_ISEL_FMODEL_EXACT} ${PROJECT_SOURCE_DIR}/src/core/grv.lisp ${PROJECT_SOURCE_DIR}/src/core/grvexp.lisp
    ${PROJECT_SOURCE_DIR}/src/core/grvpass.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvdxil.lisp
    ${CMAKE_CURRENT_BINARY_DIR}/grvdxilpl_exact.lisp ${XSPE_PRESENT_DX12} ${XSPE_PRESENT_DX12_GRV})
xspe_eval_test(present_dx12_grv_trace ${present_dx12_grv_lisp} ${present_t}/dx12grvtrace.lisp)
xspe_eval_test(present_dx12_disk_cache ${present_dx12_grv_lisp} ${present_t}/dx12_disk_cache.lisp)
xspe_eval_test(present_dx12_replay_api ${present_dx12_grv_lisp} ${present_t}/dx12_replay_api.lisp)
add_test(NAME present_dx12_grv_shader_retire
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/present_dx12_grv_shader_retire.rsp --eval ${xspe_ctil_cache_args}
        ${present_dx12_grv_lisp} ${present_t}/dx12grvretire.lisp)
set_tests_properties(present_dx12_grv_shader_retire PROPERTIES
    PASS_REGULAR_EXPRESSION "PASS: present_dx12_grv_shader_retire part1=2053/2053 part2=1029/1029 live=0 dbl=0")
if(WIN32)
    add_test(NAME present_dx12_grv_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/present_dx12_grv_gpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG} ${present_cc_launcher_arg}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
            "-DINPUT=${present_dx12_grv_lisp};${present_t}/dx12grvgpu.lisp"
            -DEXPECTED=${XSPE_GOLDEN_DIR}/present_dx12_grv_gpu.out
            -DACCEPT=${XSPE_ACCEPT} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/present_dx12_grv_gpu
            ${xspe_lowcmp_cache} -P ${present_t}/dx12gpu.cmake)
    xspe_ctil_opts(TESTS present_dx12_grv_gpu OPTS --workers ${XSPE_CTIL_WORKERS})
    set_tests_properties(present_dx12_grv_gpu PROPERTIES LABELS golden RUN_SERIAL TRUE PROCESSORS ${XSPE_CTIL_WORKERS})
endif()
# gated on the Maxwell device and mxgfx: gpucomp.lisp and gpupresent.lisp read their symbols, and the xsx build lists
# dx12 as a guest without them ('MXGFX-READ8 is not external in package ISEL')
if(XSPE_DEV_GPU_NVGPU_GM20B AND XSPE_ISEL_MXGFX)
# Switch / Maxwell 3D over Direct3D 12 + DXIL (src/present/dx12gfx.lisp + src/sys/nx/gpupresent.lisp)
set(present_mx_dx12_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_BUILD_MODEL_LISP} ${XSPE_LIB} ${XSPE_NVMME_MME}
    ${XSPE_DEV_GPU_NVGPU_GM20B} ${XSPE_NVSASS_SM53} ${XSPE_NVSASS_SM53_SURF} ${XSPE_DX12} ${XSPE_DXIL} ${XSPE_ISEL_CORE} ${XSPE_ISEL_DXIL}
    ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvdxil.lisp ${CMAKE_CURRENT_BINARY_DIR}/grvdxilpl_exact.lisp ${XSPE_ISEL_GRVXL} ${XSPE_PRESENT_DX12}
    ${XSPE_ISEL_MXGFX} ${PROJECT_SOURCE_DIR}/src/sys/nx/gpucomp.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpucomp-sm53.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpuwb.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpupresent.lisp)
xspe_eval_test(present_mxdx12_trace ${present_mx_dx12_lisp} ${present_t}/mxdx12.lisp ${present_t}/mxdx12trace.lisp)
xspe_ctil_opts(TESTS present_mxdx12_trace OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(present_mxdx12_trace PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_eval_test(present_dx12_sync_targets ${present_mx_dx12_lisp} ${present_t}/dx12synctargets.lisp)
xspe_ctil_opts(TESTS present_dx12_sync_targets OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(present_dx12_sync_targets PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
set(present_mx_dx12_mle_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${PROJECT_SOURCE_DIR}/tests/sys/nx/mode_mle.lisp
    ${XSPE_BUILD_MODEL_LISP} ${XSPE_LIB} ${XSPE_NVMME_MME}
    ${XSPE_DEV_GPU_NVGPU_GM20B} ${XSPE_NVSASS_SM53} ${XSPE_NVSASS_SM53_SURF} ${XSPE_DX12} ${XSPE_DXIL} ${XSPE_ISEL_CORE} ${XSPE_ISEL_DXIL}
    ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvdxil.lisp ${CMAKE_CURRENT_BINARY_DIR}/grvdxilpl_exact.lisp ${XSPE_ISEL_GRVXL} ${XSPE_PRESENT_DX12}
    ${XSPE_ISEL_MXGFX} ${PROJECT_SOURCE_DIR}/src/sys/nx/gpucomp.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpucomp-sm53.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpuwb.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpupresent.lisp)
xspe_eval_test(present_mxdx12_hosts_mle ${present_mx_dx12_mle_lisp} ${present_t}/mxdx12_hosts.lisp)
xspe_ctil_opts(TESTS present_mxdx12_hosts_mle OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(present_mxdx12_hosts_mle PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
if(WIN32)
    add_test(NAME present_mxdx12_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/present_mxdx12_gpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG} ${present_cc_launcher_arg}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
            "-DINPUT=${present_mx_dx12_lisp};${present_t}/mxdx12.lisp;${present_t}/mxdx12gpu.lisp"
            -DEXPECTED=${XSPE_GOLDEN_DIR}/present_mxdx12_gpu.out
            -DACCEPT=${XSPE_ACCEPT} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/present_mxdx12_gpu
            ${xspe_lowcmp_cache} -P ${present_t}/dx12gpu.cmake)
    xspe_ctil_opts(TESTS present_mxdx12_gpu OPTS --workers ${XSPE_CTIL_WORKERS})
    set_tests_properties(present_mxdx12_gpu PROPERTIES LABELS golden RUN_SERIAL TRUE PROCESSORS ${XSPE_CTIL_WORKERS})
endif()
endif()  # XSPE_DEV_GPU_NVGPU_GM20B AND XSPE_ISEL_MXGFX

# Metal 4 presenter (src/present/mtl*.lisp): eval/trace on all hosts and live Apple GPU under MTL_DEBUG_LAYER=1
xspe_mtl_pinned(present_mtl_pinned spec)
xspe_eval_test(present_mtl_trace ${XSPE_CORE} ${present_t}/mtlvfmt.lisp ${XSPE_AIR} ${present_mtl_pinned} ${XSPE_PRESENT_MTL}
    ${present_t}/mtltrace.lisp)
# Metal dynamic-state dirty bitmask, shared bufcache, and dirty-band texture upload parity
xspe_eval_test(present_mtl_opt_parity ${XSPE_CORE} ${present_t}/mtlvfmt.lisp ${XSPE_AIR} ${present_mtl_pinned} ${XSPE_PRESENT_MTL}
    ${present_t}/mtl_opt_parity.lisp)
if(APPLE AND xspe_mtl_probe_ok)
    add_test(NAME present_mtl_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_mtl_gpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
            "-DINPUT=${XSPE_CORE};${present_t}/mtlvfmt.lisp;${XSPE_AIR};${XSPE_MTL};${XSPE_PRESENT_MTL};${present_t}/mtlgpu.lisp"
            -DEXPECTED=${XSPE_GOLDEN_DIR}/present_mtl_gpu.out
            -DACCEPT=${XSPE_ACCEPT} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/present_mtl_gpu
            -P ${present_t}/mtlgpu.cmake)
    set_tests_properties(present_mtl_gpu PROPERTIES LABELS golden RUN_SERIAL TRUE)
    add_test(NAME present_mtl_cleargpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/present_mtl_cleargpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
            "-DINPUT=${XSPE_CORE};${XSPE_AIR};${XSPE_MTL};${XSPE_PRESENT_MTL};${present_t}/mtlcleargpu.lisp"
            -DEXPECTED=${XSPE_GOLDEN_DIR}/present_mtl_cleargpu.out
            -DACCEPT=${XSPE_ACCEPT} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/present_mtl_cleargpu
            -P ${present_t}/mtlgpu.cmake)
    set_tests_properties(present_mtl_cleargpu PROPERTIES LABELS golden RUN_SERIAL TRUE)
endif()

# PS2 GS shaders (src/isel/guest-gs.lisp) built as grv graphs through sxgrv.lisp and run on grvrun against the CPU GS reference (no GPU needed)
xspe_eval_test(present_gsgrv ${XSPE_CORE} ${XSPE_GS} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/present/swpkg.lisp
    ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/src/isel/guest-gs.lisp
    ${present_t}/gsgrv.lisp)
# the work of the compressed texture codecs' decoders, counted from their rows (src/core/gfx/texdeck.lisp) as the graphs
# run on sample blocks, each texel against core's codec (no GPU needed)
xspe_eval_test(present_texdecw ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${XSPE_CORE_GRVWORK} ${XSPE_CORE_CODEC}
    ${PROJECT_SOURCE_DIR}/src/present/swpkg.lisp ${PROJECT_SOURCE_DIR}/src/present/sxcd.lisp
    ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgcd.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/texdeck.lisp ${PROJECT_SOURCE_DIR}/src/present/texdecg.lisp
    ${PROJECT_SOURCE_DIR}/src/present/texdecw.lisp ${present_t}/texdecw.lisp)
# host-neutral PS1 SX compute rasterizer (sxspr.lisp) over sxgrv + grvrun + swgrvraster (no GPU needed)
xspe_eval_test(present_ps1sw ${XSPE_CORE} ${XSPE_PSXGPU} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${XSPE_PRESENT_SW}
    ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/src/present/swgrvraster.lisp
    ${PROJECT_SOURCE_DIR}/src/present/sxspr.lisp ${present_t}/ps1sw.lisp)
# full PS2 GS compute rasterizer (guest-gs.lisp + src/sys/ps2/gsqueue.lisp) over sxgrv + grvrun + swgrvraster (no GPU needed)
xspe_eval_test(present_gssw ${XSPE_CORE} ${XSPE_GS} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${XSPE_PRESENT_SW}
    ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/src/present/swgrvraster.lisp
    ${XSPE_GS_RASTER} ${present_t}/gssw.lisp)
# Switch (Maxwell 3D + SM53) through shared swraster (src/sys/nx/raster.lisp, no GPU needed)
xspe_eval_test(present_nxsw ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_NVMME_MME}
    ${XSPE_DEV_GPU_NVGPU_GM20B} ${XSPE_NVSASS_SM53} ${XSPE_PRESENT_SW}
    ${PROJECT_SOURCE_DIR}/src/sys/nx/swshow.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/raster.lisp ${present_t}/nxsw.lisp)
# the Switch 2's neutral events (src/sys/nx/presentgen.lisp) on the hosts whose draws swraster takes: a clear in the
# surface, a DRAW_TEXTURE counted; on the CPU, on the i915 over its reference kernel, and on nvrm without a device
# (no GPU needed)
set(present_mxgen_lisp ${XSPE_LIB} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B})
xspe_eval_test(present_mxgen ${XSPE_CORE} ${XSPE_BUILD_LISP} ${present_mxgen_lisp} ${XSPE_PRESENT_SW}
    ${PROJECT_SOURCE_DIR}/src/sys/nx/presentgen.lisp ${present_t}/mxgen.lisp)
xspe_eval_test(present_mxgen_i9 ${XSPE_CORE} ${XSPE_BUILD_LISP} ${present_mxgen_lisp} ${XSPE_I915_CFL} ${XSPE_PRESENT_I9}
    ${PROJECT_SOURCE_DIR}/src/sys/nx/presentgen.lisp ${present_t}/mxgen.lisp)
# (the host's 3D class tables name files of the guest's NVIDIA GPU too: each once)
set(present_mxgen_nvrm_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${present_mxgen_lisp} ${XSPE_HOSTISA_NVRM} ${XSPE_PRESENT_NVRM})
list(REMOVE_DUPLICATES present_mxgen_nvrm_lisp)
xspe_eval_test(present_mxgen_nvrm ${present_mxgen_nvrm_lisp}
    ${PROJECT_SOURCE_DIR}/src/sys/nx/presentgen.lisp ${present_t}/mxgen.lisp)
# the software path's surface table: a colour and a depth target at one address, the depth unused and used (no GPU needed)
xspe_eval_test(present_sw_alias ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isa/rsx/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rsx/format.lisp ${XSPE_PRESENT_SW} ${present_t}/swalias.lisp)
# an indexed draw's vertices: each one through the vertex program once, however often it is named (no GPU needed)
xspe_eval_test(present_sw_vertex ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isa/rsx/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rsx/format.lisp ${XSPE_PRESENT_SW} ${present_t}/swvertex.lisp)
# a depth test, a blend and a texture, their pixels known beforehand (nvrm_present_draw: the same over nvrm; no GPU needed)
xspe_eval_test(present_sw_draw ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isa/rsx/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rsx/format.lisp ${XSPE_PRESENT_SW} ${present_t}/swdraw.lisp)
# a value from 0 to 1 as an unorm: to nearest, 1.0 never past the format (no GPU needed)
xspe_eval_test(present_sw_unorm ${XSPE_CORE} ${XSPE_PRESENT_SW} ${present_t}/swunorm.lisp)
# swgrvraster over gputrack: N=2/3 ring slot rotation, deferred FIFO RGB hashing, poll-complete, and 4 KiB dirty coalescing (no GPU needed)
xspe_eval_test(sw_raster_ring ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${XSPE_PRESENT_SW}
    ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/src/present/swgrvraster.lisp
    ${present_t}/swring.lisp)
# what a picture from a machine's rules refuses (pixelpicture.lisp): a store, a register that nothing gives, a value or a
# memory's word too wide, a memory too small (no GPU needed)
xspe_eval_test(present_pixelrefuse ${XSPE_CORE} ${XSPE_LIB} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${XSPE_PRESENT_SW}
    ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/src/present/swgrvraster.lisp
    ${XSPE_PIXEL_SEARCH} ${PROJECT_SOURCE_DIR}/src/present/pixelpicture.lisp ${present_t}/pixelrefuse.lisp)
# pictures whose registers, program and memories change between the lines (src/lib/picrows.lisp), by the processor and by
# the software host from the same rows
xspe_eval_test(present_picrows ${XSPE_CORE} ${XSPE_LIB} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${XSPE_PRESENT_SW}
    ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/src/present/swgrvraster.lisp
    ${XSPE_PIXEL_SEARCH} ${PROJECT_SOURCE_DIR}/src/present/pixelpicture.lisp ${present_t}/picrows.lisp)
# Step 6: full PS2 GS compute rasterizer (guest-gs.lisp + src/sys/ps2/gsqueue.lisp) over sxgrv + grvrdna + amraster + rdnaexec (no GPU needed)
xspe_eval_test(present_gsam ${XSPE_CORE} ${XSPE_GS} ${XSPE_RDNA_GFX1036}
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp
    ${CMAKE_CURRENT_BINARY_DIR}/grvrdnapl.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/bufplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
    ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp ${PROJECT_SOURCE_DIR}/src/present/amraster.lisp
    ${XSPE_GS_RASTER} ${present_t}/gsam.lisp)
# host-neutral PS1 SX compute rasterizer (sxspr.lisp) over sxgrv + grvrdna + amraster + rdnaexec (no GPU needed)
xspe_eval_test(present_ps1am ${XSPE_CORE} ${XSPE_PSXGPU} ${XSPE_RDNA_GFX1036}
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp
    ${CMAKE_CURRENT_BINARY_DIR}/grvrdnapl.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/bufplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
    ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp ${PROJECT_SOURCE_DIR}/src/present/amraster.lisp
    ${PROJECT_SOURCE_DIR}/src/present/sxspr.lisp ${present_t}/ps1am.lisp)
# amraster over gputrack: N=2/3 ring slot rotation, deferred FIFO RGB hashing, poll-complete, and 4 KiB dirty coalescing (no GPU needed)
xspe_eval_test(am_raster_ring ${XSPE_CORE} ${XSPE_RDNA_GFX1036}
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp
    ${CMAKE_CURRENT_BINARY_DIR}/grvrdnapl.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/bufplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
    ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp ${PROJECT_SOURCE_DIR}/src/present/amraster.lisp
    ${present_t}/amring.lisp)
# PS3 RSX 3D draws on XSPE_GPU=amdgpu: raster + rsxgrv + rastergrv + grvrdna + am3d + rdnaexec (no GPU needed)
if(present_rsx)
    # a Vega's kit's files: gfx1036's with its own model and tables
    set(XSPE_RDNA_GFX902_KIT ${XSPE_RDNA_GFX1036})
    list(TRANSFORM XSPE_RDNA_GFX902_KIT REPLACE "/model/gfx1036\\.lisp$" "/model/gfx902.lisp")
    list(TRANSFORM XSPE_RDNA_GFX902_KIT REPLACE "/gen/(fmt-|sem-|unread-|)rdna2\\.lisp$" "/gen/\\1gfx9.lisp")
    xspe_eval_test(present_ps3am ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_RDNA_GFX1036}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp
        ${CMAKE_CURRENT_BINARY_DIR}/grvrdnapl.lisp
        ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
        ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp
        ${PROJECT_SOURCE_DIR}/src/lib/texfmt/bc.lisp ${PROJECT_SOURCE_DIR}/src/present/swshade.lisp
        ${PROJECT_SOURCE_DIR}/src/present/swraster.lisp ${PROJECT_SOURCE_DIR}/src/present/am3d.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/raster.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/rastergrv.lisp
        ${present_t}/rsxscene.lisp ${present_t}/ps3am.lisp)
    # the same on a Vega's model: wave64, GFX9's register counts and start bits
    xspe_eval_test(present_ps3am_gfx902 ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_RDNA_GFX902_KIT}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp
        ${CMAKE_CURRENT_BINARY_DIR}/grvrdnapl.lisp
        ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
        ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp
        ${PROJECT_SOURCE_DIR}/src/lib/texfmt/bc.lisp ${PROJECT_SOURCE_DIR}/src/present/swshade.lisp
        ${PROJECT_SOURCE_DIR}/src/present/swraster.lisp ${PROJECT_SOURCE_DIR}/src/present/am3d.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/raster.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/rastergrv.lisp
        ${present_t}/rsxscene.lisp ${present_t}/ps3am.lisp)
    # the clears alone, on this machine's Vega: one, then two (am3dclear.lisp)
    foreach(step 1 2)
        file(WRITE ${CMAKE_CURRENT_BINARY_DIR}/am3dclear-${step}.lisp "(in-package :present)\n(defconstant +am3dclear-step+ ${step})\n")
        set(am3dclear_in ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_RDNA_GFX902_KIT} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
            ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${CMAKE_CURRENT_BINARY_DIR}/grvrdnapl.lisp
            ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
            ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp
            ${PROJECT_SOURCE_DIR}/src/lib/texfmt/bc.lisp ${PROJECT_SOURCE_DIR}/src/present/swshade.lisp
            ${PROJECT_SOURCE_DIR}/src/present/swraster.lisp ${PROJECT_SOURCE_DIR}/src/present/am3d.lisp
            ${PROJECT_SOURCE_DIR}/src/sys/ps3/raster.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp
            ${PROJECT_SOURCE_DIR}/src/sys/ps3/rastergrv.lisp ${CMAKE_CURRENT_BINARY_DIR}/am3dclear-${step}.lisp ${present_t}/am3dclear.lisp)
        add_test(NAME amdgpu_clear_hw_gfx902_${step}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/amdgpu_clear_hw_gfx902_${step}.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DNAME=amdgpu_clear_hw "-DRES=amdgpu;screen" "-DINPUT=${am3dclear_in}"
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/amdgpu_clear_hw_${step} -P ${PROJECT_SOURCE_DIR}/tests/hostisa/gpu/hw.cmake)
        set_tests_properties(amdgpu_clear_hw_gfx902_${step} PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    endforeach()
    # RDNA 3D presenter (am3d.lisp) wired to core:gpustate (:rdna state-shadow, PM4/GTT dedup,
    # disjoint-bbox parallelism, fast-clear gpumeta, single fused IB, 0-pixel-diff parity)
    xspe_eval_test(present_am3d_gpustate ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_RDNA_GFX1036}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp
        ${CMAKE_CURRENT_BINARY_DIR}/grvrdnapl.lisp
        ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
        ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp
        ${PROJECT_SOURCE_DIR}/src/lib/texfmt/bc.lisp ${PROJECT_SOURCE_DIR}/src/present/swshade.lisp
        ${PROJECT_SOURCE_DIR}/src/present/swraster.lisp ${PROJECT_SOURCE_DIR}/src/present/am3d.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/raster.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/rastergrv.lisp
        ${present_t}/am3d_gpustate.lisp)
    # Native RDNA GFX10.3 hardware 3D pipeline (grvrdna VS/PS FP16_ABGR RB+ lowering, GFX PM4 packets,
    # core:gpustate context-roll elimination, gpumeta fast-clear elision, deferred stencil, 3-slot async ring)
    xspe_eval_test(present_am3d_gfx ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_RDNA_GFX1036}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp
        ${CMAKE_CURRENT_BINARY_DIR}/grvrdnapl.lisp
        ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
        ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp
        ${PROJECT_SOURCE_DIR}/src/lib/texfmt/bc.lisp ${PROJECT_SOURCE_DIR}/src/present/swshade.lisp
        ${PROJECT_SOURCE_DIR}/src/present/swraster.lisp ${PROJECT_SOURCE_DIR}/src/present/am3d.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/raster.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/rastergrv.lisp
        ${present_t}/am3d_gfx.lisp)
    # Native RDNA 3 (GFX11 / gfx1103) hardware 3D pipeline (NGG HW_GS + Attribute Ring, WQM lds_param_load +
    # VINTERP/DPP PS, GFX11 MIMG/CB/DB/PM4 without PKT3_CLEAR_STATE or MISSING_IN_GFX11 registers)
    xspe_eval_test(present_am3d_gfx11 ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_RSX}
        ${XSPE_RDNA_GFX1103_COMPUTE}
        ${PROJECT_SOURCE_DIR}/src/isa/rdna/cost.lisp
        ${PROJECT_SOURCE_DIR}/src/isa/rdna/cost/amd/rdna3/phoenix.lisp
        ${PROJECT_SOURCE_DIR}/src/isa/rdna/rop.lisp
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp
        ${CMAKE_CURRENT_BINARY_DIR}/grvrdnapl.lisp
        ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
        ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp
        ${PROJECT_SOURCE_DIR}/src/lib/texfmt/bc.lisp ${PROJECT_SOURCE_DIR}/src/present/swshade.lisp
        ${PROJECT_SOURCE_DIR}/src/present/swraster.lisp ${PROJECT_SOURCE_DIR}/src/present/am3d.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/raster.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/rastergrv.lisp
        ${present_t}/am3d_gfx11.lisp)
    # Solver-driven GPU VP+FP placement (core:passplan :shade-vp -> :shade-fp), DRAW_INDEX_2 topologies,
    # hardware culling, and inline compute SH register deduplication on RDNA
    xspe_eval_test(present_am3d_vp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_RDNA_GFX1036}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp
        ${CMAKE_CURRENT_BINARY_DIR}/grvrdnapl.lisp
        ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
        ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp
        ${PROJECT_SOURCE_DIR}/src/lib/texfmt/bc.lisp ${PROJECT_SOURCE_DIR}/src/present/swshade.lisp
        ${PROJECT_SOURCE_DIR}/src/present/swraster.lisp ${PROJECT_SOURCE_DIR}/src/present/am3d.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/raster.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/rastergrv.lisp
        ${present_t}/am3d_vp.lisp)
    # Generalised RDNA presenter optimisations: RSX serial caching, hoisted active-mask vertex fetcher,
    # indexed primitive restart + O(1) vertex dedup, 16-unit HW TMU + BC1..3 parity, direct SW_64KB_Z_X
    # depth RTT TMU binding, inline GFX 2D rtt2tex for FP16 RTTs, and negative PS refusal caching
    xspe_eval_test(present_am3d_opt ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_RDNA_GFX1036}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp
        ${CMAKE_CURRENT_BINARY_DIR}/grvrdnapl.lisp
        ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
        ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp
        ${PROJECT_SOURCE_DIR}/src/lib/texfmt/bc.lisp ${PROJECT_SOURCE_DIR}/src/present/swshade.lisp
        ${PROJECT_SOURCE_DIR}/src/present/swraster.lisp ${PROJECT_SOURCE_DIR}/src/present/am3d.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/raster.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/rastergrv.lisp
        ${present_t}/am3d_opt.lisp)
endif()
# Adreno raw 3D presenter (a8raster.lisp) wired to core:gpustate (:adreno state-shadow, 9-dword zero-roll
# fast-path draws, fast-clear gpumeta, batched KGSL IB submission) on both A610 and A830 (no GPU needed)
foreach(m a610 a830)
    string(TOUPPER ${m} M)
    xspe_eval_test(present_a8_gpustate_${m} ${XSPE_CORE} ${XSPE_LIB} ${XSPE_ADRENO_${M}}
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp
        ${XSPE_PRESENT_A8} ${present_t}/a8_gpustate.lisp)
    xspe_eval_test(present_a8_gfx3d_${m} ${XSPE_CORE} ${XSPE_LIB} ${XSPE_ADRENO_${M}}
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp
        ${XSPE_PRESENT_A8} ${present_t}/a8_gfx3d.lisp)
    # a picture the machine's CPU wrote, copied from guest memory by the 2D engine, on the reference KGSL
    xspe_eval_test(present_a8_guestpic_${m} ${XSPE_CORE} ${XSPE_LIB} ${XSPE_ADRENO_${M}}
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp
        ${XSPE_PRESENT_A8} ${present_t}/a8_guestpic.lisp)
    # drawing in place, in guest memory (a8_inplace.lisp): each draw's descriptors in its own batch's segment of the ring
    set(present_a8_inplace ${XSPE_CORE} ${XSPE_LIB} ${XSPE_ADRENO_${M}}
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp
        ${PROJECT_SOURCE_DIR}/src/isa/rsx/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/rsx/format.lisp
        ${XSPE_PRESENT_A8} ${present_t}/a8_inplace.lisp)
    xspe_eval_test(present_a8_ring_${m} ${present_a8_inplace} ${present_t}/a8_ring.lisp)
    # z clipped by the chip as the guest's clip volume has it
    xspe_eval_test(present_a8_clipz_${m} ${present_a8_inplace} ${present_t}/a8_clipz.lisp)
    # each fragment program where the chip begins one, and none written over while a draw may read it
    xspe_eval_test(present_a8_programs_${m} ${present_a8_inplace} ${present_t}/a8_programs.lisp)
    # a draw's corners as indices, each of its vertices in the buffer once
    xspe_eval_test(present_a8_index_${m} ${present_a8_inplace} ${present_t}/a8_index.lisp)
    # none of its targets read back for want of a window, however many there are
    xspe_eval_test(present_a8_windows_${m} ${present_a8_inplace} ${present_t}/a8_windows.lisp)
    # a vertex carries the varyings the draw's fragment program reads, and the program finds them there
    xspe_eval_test(present_a8_reads_${m} ${XSPE_CORE} ${XSPE_LIB} ${XSPE_ADRENO_${M}} ${PROJECT_SOURCE_DIR}/src/isa/adreno/ir3exec.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp ${CMAKE_CURRENT_BINARY_DIR}/grvadrenopl_${m}.lisp ${XSPE_PRESENT_A8}
        ${present_t}/a8_reads.lisp)
    # an RSX draw's vertices by the chip's vertex stage: the program, inputs and constants it is given, run on the
    # reference Adreno, against the RSX's interpreter
    xspe_eval_test(present_a8_vp_${m} ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_ADRENO_${M}}
        ${PROJECT_SOURCE_DIR}/src/isa/adreno/ir3exec.lisp ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp
        ${CMAKE_CURRENT_BINARY_DIR}/grvadrenopl_${m}.lisp ${XSPE_PRESENT_A8} ${PROJECT_SOURCE_DIR}/src/sys/ps3/raster.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp ${PROJECT_SOURCE_DIR}/src/sys/ps3/rastergrv.lisp ${present_t}/a8_vp.lisp)
    # the PS3's texture formats as the chip samples them, against the software path's texels
    xspe_eval_test(present_a8_texplan_${m} ${XSPE_CORE} ${XSPE_LIB} ${XSPE_ADRENO_${M}}
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp
        ${PROJECT_SOURCE_DIR}/src/isa/rsx/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/rsx/format.lisp
        ${XSPE_PRESENT_A8} ${present_t}/a8_texplan.lisp)
endforeach()
# Adreno O(1) 1,024-entry program/texture caches and shared block-level BC1/BC2/BC3 decode parity
xspe_eval_test(present_a8_opt ${XSPE_CORE} ${XSPE_LIB} ${XSPE_ADRENO_A610}
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rsx/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/rsx/format.lisp
    ${XSPE_PRESENT_A8} ${present_t}/a8_opt.lisp)
# shared raw-GPU 4 KiB page/range tracker, static/dynamic splitter, budget predictor, and N-in-flight ring (gputrack.lisp)
xspe_eval_test(present_gputrack ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp
    ${present_t}/gputrack.lisp ${PROJECT_SOURCE_DIR}/tests/core/run.lisp)
xspe_lower_test(gputrack ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp
    ${present_t}/gputrack.lisp)
# host-neutral PS1 SX compute rasterizer (sxspr.lisp) over sxgrv + grvi915 + i9raster + euexec (no GPU needed)
xspe_eval_test(present_ps1i9 ${XSPE_CORE} ${XSPE_PSXGPU} ${XSPE_I915_CFL}
    ${PROJECT_SOURCE_DIR}/src/isa/i915/euenc.lisp ${PROJECT_SOURCE_DIR}/src/isa/i915/eusem.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/i915/gpgpu.lisp ${PROJECT_SOURCE_DIR}/src/isa/i915/euexec.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvi915.lisp ${CMAKE_CURRENT_BINARY_DIR}/grvi915pl.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/bufplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${PROJECT_SOURCE_DIR}/src/present/i9pkg.lisp
    ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/src/present/i9frame.lisp ${PROJECT_SOURCE_DIR}/src/present/i9raster.lisp
    ${PROJECT_SOURCE_DIR}/src/present/sxspr.lisp ${present_t}/ps1i9.lisp)
if(present_rsx)
    # The shared scene includes both interpolated colour and unsupported texture draws.
    xspe_eval_test(present_ps3i9 ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_I915_CFL}
        ${PROJECT_SOURCE_DIR}/src/isa/i915/euenc.lisp ${PROJECT_SOURCE_DIR}/src/isa/i915/eusem.lisp
        ${PROJECT_SOURCE_DIR}/src/isa/i915/gpgpu.lisp ${PROJECT_SOURCE_DIR}/src/isa/i915/euexec.lisp
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvi915.lisp
        ${CMAKE_CURRENT_BINARY_DIR}/grvi915pl.lisp ${XSPE_PRESENT_I9}
        ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/src/present/i9raster.lisp
        ${PROJECT_SOURCE_DIR}/src/present/i9fragment.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/raster.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/rastergrv.lisp
        ${present_t}/rsxscene.lisp ${present_t}/ps3i9.lisp)
    # Intel Gen9 i9fragment O(1) negative refusal caching across repeated unsupported fragment shaders
    xspe_eval_test(present_i9f_refcache ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_I915_CFL}
        ${PROJECT_SOURCE_DIR}/src/isa/i915/euenc.lisp ${PROJECT_SOURCE_DIR}/src/isa/i915/eusem.lisp
        ${PROJECT_SOURCE_DIR}/src/isa/i915/gpgpu.lisp ${PROJECT_SOURCE_DIR}/src/isa/i915/euexec.lisp
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvi915.lisp
        ${CMAKE_CURRENT_BINARY_DIR}/grvi915pl.lisp ${XSPE_PRESENT_I9}
        ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/src/present/i9raster.lisp
        ${PROJECT_SOURCE_DIR}/src/present/i9fragment.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/raster.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/rastergrv.lisp
        ${present_t}/rsxscene.lisp ${present_t}/i9f_refcache.lisp)
    # a draw's chunks in flight together: the same pixels as the processor's, also when the GPU is lost between them
    xspe_eval_test(present_i9f_lanes ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_RSX} ${XSPE_I915_CFL}
        ${PROJECT_SOURCE_DIR}/src/isa/i915/euenc.lisp ${PROJECT_SOURCE_DIR}/src/isa/i915/eusem.lisp
        ${PROJECT_SOURCE_DIR}/src/isa/i915/gpgpu.lisp ${PROJECT_SOURCE_DIR}/src/isa/i915/euexec.lisp
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvi915.lisp
        ${CMAKE_CURRENT_BINARY_DIR}/grvi915pl.lisp ${XSPE_PRESENT_I9}
        ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/src/present/i9raster.lisp
        ${PROJECT_SOURCE_DIR}/src/present/i9fragment.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/raster.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/ps3/rastergrv.lisp
        ${present_t}/i9f_scene.lisp ${present_t}/rsxscene.lisp ${present_t}/i9f_lanes.lisp)
endif()
# i9raster over gputrack: N=2/3 ring slot rotation, deferred FIFO RGB hashing, poll-complete, 4 KiB dirty coalescing, and dispatch cap (no GPU needed)
xspe_eval_test(i9_raster_ring ${XSPE_CORE} ${XSPE_I915_CFL}
    ${PROJECT_SOURCE_DIR}/src/isa/i915/euenc.lisp ${PROJECT_SOURCE_DIR}/src/isa/i915/eusem.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/i915/gpgpu.lisp ${PROJECT_SOURCE_DIR}/src/isa/i915/euexec.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvi915.lisp ${CMAKE_CURRENT_BINARY_DIR}/grvi915pl.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/bufplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${PROJECT_SOURCE_DIR}/src/present/i9pkg.lisp
    ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/src/present/i9frame.lisp ${PROJECT_SOURCE_DIR}/src/present/i9raster.lisp
    ${present_t}/i9ring.lisp)
