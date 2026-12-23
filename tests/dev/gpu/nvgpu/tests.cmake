# SPDX-License-Identifier: GPL-3.0-or-later
# Standalone NVIDIA GPU device core tests (src/dev/gpu/nvgpu), loading only CORE + LIB + NVGPU
# (zero src/isa/sm53 or nvmme dependencies).
set(nvgpu_t ${CMAKE_CURRENT_LIST_DIR})
xspe_eval_test(nvgpu_gm20b ${XSPE_CORE} ${XSPE_LIB} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B} ${nvgpu_t}/core.lisp)
xspe_eval_test(nvgpu_ga10f ${XSPE_CORE} ${XSPE_LIB} ${XSPE_NVMME_MME2} ${nvgpu_t}/gmmusparse.lisp ${XSPE_DEV_GPU_NVGPU_GA10F} ${nvgpu_t}/core.lisp)

set(nvgpu_gm20b ${XSPE_LIB} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B})
set(nvgpu_ga10f ${XSPE_LIB} ${XSPE_NVMME_MME2} ${XSPE_DEV_GPU_NVGPU_GA10F})
# GPU host, puller, GMMU, formats and engines
xspe_eval_test(maxwell_puller ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/puller.lisp)
# the same in an hle build (hlebuild.lisp, right after core): the GPU's page tables in the sparse form
xspe_eval_test(maxwell_puller_hle ${XSPE_CORE} ${nvgpu_t}/hlebuild.lisp ${nvgpu_gm20b} ${nvgpu_t}/puller.lisp)
xspe_eval_test(maxwell_engines ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/engines.lisp)
# the report semaphore of the 3D engine and compute (report.lisp): releases, reports, an acquire that waits, what is
# not done; SET_ZPASS_PIXEL_COUNT only stores
xspe_eval_test(maxwell_report ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/report.lisp)
add_test(NAME maxwell_report_flush
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/maxwell_report_flush.rsp
        --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/report_flush.lisp)
# batched mx-wrote in 2D blit & I2M upload, sync-point flushes on partial uploads, and maxwell-reset cleanup
add_test(NAME maxwell_write_batch
    COMMAND $<TARGET_FILE:ctil> --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/write_batch.lisp)
# the GPU's page tables (src/dev/gpu/nvgpu/mmu.lisp on src/core/pt.lisp, gen/gmmu.lisp): the fine form with no build model, its PDE
# and PTE words against nouveau's; the sparse form in an hle build
xspe_eval_test(maxwell_gmmu ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/gmmu.lisp)
xspe_eval_test(maxwell_gmmu_hle ${XSPE_CORE} ${nvgpu_t}/hlebuild.lisp ${nvgpu_gm20b} ${nvgpu_t}/gmmu.lisp)
# the GA10F's GMMU (src/dev/gpu/nvgpu/model/ga10f.lisp, src/dev/gpu/nvgpu/mmu.lisp): keeps the sparse form in hle and in ounce's mle (gmmu=sparse),
# and refuses an explicit gmmu=fine by name
xspe_eval_test(maxwell_gmmu_ga10f_hle ${XSPE_CORE} ${nvgpu_t}/hlebuild.lisp ${nvgpu_ga10f} ${nvgpu_t}/gmmu.lisp)
ctil_golden(maxwell_gmmu_ga10f_mle --eval ${XSPE_GOLDEN_DIR}/maxwell_gmmu_ga10f_hle.out
    ${XSPE_CORE} ${nvgpu_t}/gmmusparse.lisp ${nvgpu_ga10f} ${nvgpu_t}/gmmu.lisp)
ctil_golden(maxwell_gmmu_ga10f_refused --eval ${XSPE_GOLDEN_DIR}/maxwell_gmmu_ga10f_refused.out
    ${XSPE_CORE} ${nvgpu_t}/gmmufine.lisp ${nvgpu_ga10f})
# the block linear layout (src/dev/gpu/nvgpu/gob.lisp): a GOB's offsets and random surfaces' bytes, against the lines
# blref.c prints from ScarletNX's block linear code (with XSPE_REGEN and a checkout, as the *_regen tests are)
xspe_eval_test(maxwell_blocklinear ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/blocklin.lisp)
# the T239's GOB (model/ga10f.lisp, bits 5 and 6 swapped), against ScarletNX's blocklinear.h with g_gob_native = 1
xspe_eval_test(maxwell_gob_t239 ${XSPE_CORE} ${nvgpu_t}/hlebuild.lisp ${nvgpu_ga10f} ${nvgpu_t}/blocklin.lisp)
# ... and lowered to C, with the same lines (its golden file maxwell_blocklinear's lines but the last)
xspe_lower_test(maxwell_gob ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/bllow.lisp)
if(XSPE_REGEN AND XSPE_SCARLETNX_DIR)
    add_test(NAME maxwell_blocklinear_scarletnx
        COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DSRC=${nvgpu_t}/blref.c -DSCARLETNX=${XSPE_SCARLETNX_DIR}
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/blref -DGOLDEN=${XSPE_GOLDEN_DIR}/maxwell_blocklinear.out
            -P ${nvgpu_t}/blref.cmake)
    set_tests_properties(maxwell_blocklinear_scarletnx PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
    add_test(NAME maxwell_gob_t239_scarletnx
        COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DGOB_NATIVE=1 -DSRC=${nvgpu_t}/blref.c
            -DSCARLETNX=${XSPE_SCARLETNX_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/blref-t239
            -DGOLDEN=${XSPE_GOLDEN_DIR}/maxwell_gob_t239.out -P ${nvgpu_t}/blref.cmake)
    set_tests_properties(maxwell_gob_t239_scarletnx PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
endif()
# the formats (src/dev/gpu/nvgpu/format.lisp, gen/formats.lisp): each format's block, against the sizes ScarletNX's
# renderer gives the same codes
xspe_eval_test(maxwell_formats ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/fmts.lisp)
# the colour and depth target formats as texel formats (src/dev/gpu/nvgpu/format.lisp, DEFINE-MX-SURFACE-FORMATS): their words from the
# header's names, the Vulkan format of each under the specification's limits, and whether ScarletNX's renderer takes a
# Vulkan format with the same bytes for the same code
xspe_eval_test(maxwell_rtvk ${XSPE_CORE} ${nvgpu_gm20b} ${XSPE_SPIRV} ${XSPE_VK_PINNED} ${nvgpu_t}/rtvk.lisp)
# every TIC texture format (BC1..BC7, all 14 ASTC 2D footprints, Y8_VIDEO, E5B9G9R9) and its fallback Vulkan plan
xspe_eval_test(maxwell_ticfmt ${XSPE_CORE} ${nvgpu_gm20b} ${XSPE_SPIRV} ${XSPE_VK_PINNED} ${nvgpu_t}/ticfmt.lisp)
# the registers a channel starts from (m3d.lisp, mx-3d-reset); rsref.c prints ScarletNX's reset_3d the same way
# (maxwell_reset_scarletnx.out, with a checkout): the two differ only in the colour write words
xspe_eval_test(maxwell_reset ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/reset.lisp)
if(XSPE_REGEN AND XSPE_SCARLETNX_DIR)
    add_test(NAME maxwell_reset_scarletnx
        COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DSRC=${nvgpu_t}/rsref.c -DSCARLETNX=${XSPE_SCARLETNX_DIR}
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rsref -DGOLDEN=${XSPE_GOLDEN_DIR}/maxwell_reset_scarletnx.out
            -P ${nvgpu_t}/rsref.cmake)
    set_tests_properties(maxwell_reset_scarletnx PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
endif()
# the 3D engine's draws and clears (draw.lisp): the abstract state of each event, from hand-built pushbuffers;
# dsref.c prints ScarletNX's draw state for the same register words (with a checkout), which must be the first
# state of maxwell_draw3d.out but its "x" lines
xspe_eval_test(maxwell_draw3d ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/draw3d.lisp)
if(XSPE_REGEN AND XSPE_SCARLETNX_DIR)
    add_test(NAME maxwell_draw3d_scarletnx
        COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DSRC=${nvgpu_t}/dsref.c -DLISP=${nvgpu_t}/draw3d.lisp
            -DSCARLETNX=${XSPE_SCARLETNX_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/dsref
            -DGOLDEN=${XSPE_GOLDEN_DIR}/maxwell_draw3d.out -P ${nvgpu_t}/dsref.cmake)
    set_tests_properties(maxwell_draw3d_scarletnx PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
endif()
# the 3D class's methods as places of the graphics state (state3d.lisp), the colour output and
# the depth, stencil and alpha tests and the rasterizer: against the functions it
# replaced, and from a state back to methods; the host's class tables beside the guest's
include(${PROJECT_SOURCE_DIR}/src/dev/gpu/nvgpu/hostcls.cmake)
set(nvgpu_state3d ${XSPE_CORE} ${nvgpu_gm20b} ${xspe_nvhost_c797} ${nvgpu_t}/state3d.lisp ${nvgpu_t}/tests3d.lisp
    ${nvgpu_t}/raster3d.lisp ${PROJECT_SOURCE_DIR}/src/dev/gpu/nvgpu/input3d.lisp ${nvgpu_t}/input3d.lisp)
xspe_eval_test(maxwell_state3d ${nvgpu_state3d} ${nvgpu_t}/state3dev.lisp)
xspe_lower_test(maxwell_state3d ${nvgpu_state3d} ${nvgpu_t}/state3dlow.lisp)
# the 2D engine's blit (blit.lisp): seven blits (pitch and block linear, a 2D array's layer, a 3D slice, scaled with
# the corner origin and a cut rectangle, float conversions), then what is not done; f2ref.c runs ScarletNX's
# fermi2d.c with its CPU reference fermi2d_ref.c as the renderer on the same words (with a checkout), which must give
# the lines of maxwell_blit2d.out before "kit:"
xspe_eval_test(maxwell_blit2d ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/blit2d.lisp)
if(XSPE_REGEN AND XSPE_SCARLETNX_DIR)
    add_test(NAME maxwell_blit2d_scarletnx
        COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DSRC=${nvgpu_t}/f2ref.c -DLISP=${nvgpu_t}/blit2d.lisp
            -DSCARLETNX=${XSPE_SCARLETNX_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/f2ref
            -DGOLDEN=${XSPE_GOLDEN_DIR}/maxwell_blit2d.out -P ${nvgpu_t}/f2ref.cmake)
    set_tests_properties(maxwell_blit2d_scarletnx PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
endif()
# one class number registered for the guest's GPU and for the host's card (mxcls.lisp, DEFINE-MX-HOST-CLASS)
xspe_eval_test(maxwell_hostcls ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/hostcls.lisp)
# the GA10F's compute launch (compute.lisp, model/ga10f.lisp, gen/qmd3.lisp): the model's classes, a QMD 3.0 with
# the values of maxwell_launch's, SEND_SIGNALING_PCAS2_B's scheduling actions, NOP and the dependence counter down and up
xspe_eval_test(maxwell_qmd3 ${XSPE_CORE} ${nvgpu_t}/hlebuild.lisp ${nvgpu_ga10f} ${nvgpu_t}/qmd3.lisp)
# GA10F root-table push constants (0x141/0x142 on 3D and compute) and Ounce 0xC9 compute packed c[0] (kind 1)
xspe_eval_test(maxwell_root_c0 ${XSPE_CORE} ${nvgpu_t}/hlebuild.lisp ${nvgpu_ga10f} ${nvgpu_t}/root_c0.lisp)
# the GA10F's 3D engine with the Turing macro unit (macro-mme2.lisp, src/isa/nvmme): the upload, the calls, the
# data RAM and its DMA methods, the barrier of MME_DMA_READ_FIFOED, the sends past 0xFFF and the parameters past the
# last, each result worked out by hand (Mesa's state simulator's rules, [MESAMME])
xspe_eval_test(maxwell_macro2 ${XSPE_CORE} ${nvgpu_t}/hlebuild.lisp ${nvgpu_ga10f}
    ${PROJECT_SOURCE_DIR}/tests/isa/nvmme/mme2_asm.lisp ${nvgpu_t}/macro2.lisp)
# GA10F synchronization & boot blockers: NVC76F host semaphores (0x17..0x1B), I2M completion semaphore release
# (0x6C/0x77..0x79), MME2 16K-word IRAM (> #x2000/3) + barrier FIFO draining into call params, and QMD v3.0 null guard
xspe_eval_test(nvgpu_ga10f_sync ${XSPE_CORE} ${nvgpu_t}/hlebuild.lisp ${nvgpu_ga10f}
    ${PROJECT_SOURCE_DIR}/tests/isa/nvmme/mme2_asm.lisp ${nvgpu_t}/ga10f_sync.lisp)
# MME2 256-slot start table, multi-call MME_DMA_READ_FIFOED queue, split-packet CALL_MME_MACRO+DATA, and mme2-insn fixes
xspe_eval_test(nvgpu_mme2_fixes ${XSPE_CORE} ${nvgpu_t}/hlebuild.lisp ${nvgpu_ga10f}
    ${PROJECT_SOURCE_DIR}/tests/isa/nvmme/mme2_asm.lisp ${nvgpu_t}/mme2_fixes.lisp)
# the compute launch (compute.lisp, gen/qmd.lisp): a QMD and the registers, the launch as an event; cxref.c runs
# ScarletNX's mx_dispatch_state on the same words (with a checkout), which must give the lines of maxwell_launch.out
# before "kit:"
xspe_eval_test(maxwell_launch ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/launch.lisp)
if(XSPE_REGEN AND XSPE_SCARLETNX_DIR)
    add_test(NAME maxwell_launch_scarletnx
        COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DSRC=${nvgpu_t}/cxref.c -DLISP=${nvgpu_t}/launch.lisp
            -DSCARLETNX=${XSPE_SCARLETNX_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/cxref
            -DGOLDEN=${XSPE_GOLDEN_DIR}/maxwell_launch.out -P ${nvgpu_t}/cxref.cmake)
    set_tests_properties(maxwell_launch_scarletnx PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
endif()
# block linear operands (upload.lisp, dma.lisp): an upload to a 2D array's slice, copies pitch to block linear and
# back with the remap, block linear to a 3D surface, one line through a block linear PTE kind and back; bxref.c runs
# ScarletNX's inline-to-memory engine (gpu.c) and the decode of a copy (dma.c) with its CPU reference dma_ref.c on
# the same words (with a checkout), which must give the lines of maxwell_blcopy.out before "kit:"
xspe_eval_test(maxwell_blcopy ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/blcopy.lisp)
if(XSPE_REGEN AND XSPE_SCARLETNX_DIR)
    add_test(NAME maxwell_blcopy_scarletnx
        COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DSRC=${nvgpu_t}/bxref.c -DLISP=${nvgpu_t}/blcopy.lisp
            -DSCARLETNX=${XSPE_SCARLETNX_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/bxref
            -DGOLDEN=${XSPE_GOLDEN_DIR}/maxwell_blcopy.out -P ${nvgpu_t}/bxref.cmake)
    set_tests_properties(maxwell_blcopy_scarletnx PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
endif()
# the shader program header (sph.lisp, gen/sph.lisp): our own headers of both types, their fields, the attribute
# words their maps name, a dual vertex program's header
xspe_eval_test(maxwell_sph ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/sph.lisp)
# the texture headers and samplers (tic.lisp, gen/tex.lisp): hand-built words, their fields and the abstract state's
# units; txref.c prints ScarletNX's tic_decode and tsc_decode of the same words (with a checkout), which must give the
# lines of maxwell_tex.out before "kit:"
xspe_eval_test(maxwell_tex ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/tic.lisp)
xspe_eval_test(maxwell_tic_array ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/tic_array.lisp)
xspe_eval_test(maxwell_tic_bounds ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/tic_bounds.lisp)
xspe_eval_test(maxwell_ticred ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/ticred.lisp)
# shader cache invalidation methods (3D 0x369/0x087, compute 0x5A6/0x087) -> progs invalidation,
# and mx-derive-texture per-unit TIC/TSC memoization (hit, changed word miss, refused unit)
xspe_eval_test(maxwell_shader_cache ${XSPE_CORE} ${nvgpu_gm20b} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${nvgpu_t}/shader_cache.lisp)
if(XSPE_REGEN AND XSPE_SCARLETNX_DIR)
    add_test(NAME maxwell_tex_scarletnx
        COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DSRC=${nvgpu_t}/txref.c -DLISP=${nvgpu_t}/tic.lisp
            -DSCARLETNX=${XSPE_SCARLETNX_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/txref
            -DGOLDEN=${XSPE_GOLDEN_DIR}/maxwell_tex.out -P ${nvgpu_t}/txref.cmake)
    set_tests_properties(maxwell_tex_scarletnx PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
endif()
# the block linear detile shader (src/present/detile.lisp from mx-bl-offset, present_mxdetile on the device) against
# ScarletNX's blocklinear.glsl run on the CPU through its glsl.hpp, for the same surfaces (with a checkout and clang++)
if(XSPE_REGEN AND XSPE_SCARLETNX_DIR)
    find_program(XSPE_CXX NAMES clang++)
    if(XSPE_CXX)
        add_test(NAME maxwell_detile_scarletnx
            COMMAND ${CMAKE_COMMAND} -DCXX=${XSPE_CXX} -DSRC=${nvgpu_t}/dtref.cpp -DSCARLETNX=${XSPE_SCARLETNX_DIR}
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/dtref -DGOLDEN=${XSPE_GOLDEN_DIR}/present_mxdetile.out
                -P ${nvgpu_t}/dtref.cmake)
        set_tests_properties(maxwell_detile_scarletnx PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
    endif()
endif()
# live GPFIFO -> core:stream-exec / core:streamplan bridge (src/dev/gpu/nvgpu/stream.lisp): syncpoint elision, coalescing, bubble hoisting, CPU/GPU multiplexing on both GM20B and GA10F + lowered C99
xspe_eval_test(nvgpu_stream_gm20b ${XSPE_CORE} ${nvgpu_gm20b} ${nvgpu_t}/stream.lisp)
xspe_eval_test(nvgpu_stream_ga10f ${XSPE_CORE} ${nvgpu_t}/gmmusparse.lisp ${nvgpu_ga10f} ${nvgpu_t}/stream.lisp)
xspe_lower_test(nvgpu_stream ${XSPE_CORE} ${nvgpu_gm20b} ${CMAKE_CURRENT_SOURCE_DIR}/lower/nvgpu_stream.lisp)
# gen/ (the open-gpu-doc and nvgpu tables) against a fresh run of its generator: maxwell_regen and maxwell_<part>_regen (tools/isagen/sources.cmake)
