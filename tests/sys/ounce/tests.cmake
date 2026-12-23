# SPDX-License-Identifier: GPL-3.0-or-later
# The Switch 2 machine (src/sys/ounce). ounce_load, in every build: Horizon's
# loader with the Switch 2's parameters (src/sys/ounce/params.lisp) on the
# programs of tests/os/horizon (its horizon_fix fixture, mkfix.cmake): the
# NRO, the ExeFS with a Switch 2 NPDM (exefs2/) loaded and run to their SVC,
# the ExeFS with a Switch NPDM (exefs/) refused. Without llvm-mc or ld.lld
# the tests are not added.
if(XSPE_LLVM_MC AND XSPE_LD_LLD)
    set(oz_t ${CMAKE_CURRENT_LIST_DIR})
    set(oz_fix ${CMAKE_CURRENT_BINARY_DIR}/horizon)
    set(XSPE_LISP_SAVED ${XSPE_LISP})
    set(oz_params_build ${XSPE_HORIZON_PARAMS})
    set(XSPE_LISP)
    set(XSPE_HORIZON_PARAMS ${PROJECT_SOURCE_DIR}/src/sys/ounce/params.lisp)
    include(${PROJECT_SOURCE_DIR}/src/os/horizon/files.cmake)
    set(oz_area ${XSPE_LISP})
    set(XSPE_LISP ${XSPE_LISP_SAVED})
    set(XSPE_HORIZON_PARAMS ${oz_params_build})
    xspe_eval_test(ounce_load ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_A78C} ${oz_area} ${oz_fix}/paths.lisp
        ${oz_t}/load.lisp)
    set_tests_properties(ounce_load PROPERTIES FIXTURES_REQUIRED horizon_fix)
    xspe_eval_test(ounce_nortld ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_A78C} ${oz_area} ${oz_fix}/paths.lisp
        ${PROJECT_SOURCE_DIR}/tests/os/horizon/nortld.lisp)
    set_tests_properties(ounce_nortld PROPERTIES FIXTURES_REQUIRED horizon_fix)
    xspe_eval_test(ounce_zbic ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_A78C} ${oz_area} ${oz_fix}/paths.lisp
        ${PROJECT_SOURCE_DIR}/tests/os/horizon/zbic.lisp)
    set_tests_properties(ounce_zbic PROPERTIES FIXTURES_REQUIRED horizon_fix)
endif()
# ounce_counter and lower_ounce_counter, in every build: the 31.25 MHz counter of the build model
# ouncebuild.lisp gives (XSPE_A64_CNTFRQ in a build of this machine), evaluated and lowered to C with the unix
# resolute's counter
set(oz_counter ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/ouncebuild.lisp ${XSPE_A64_EL0}
    ${CMAKE_CURRENT_LIST_DIR}/counter.lisp)
xspe_eval_test(ounce_counter ${oz_counter} ${PROJECT_SOURCE_DIR}/tests/isa/arm/a64/run.lisp)
xspe_lower_run(lower_ounce_counter ounce_counter ${oz_counter})
# ounce_getinfo, in every build: GetInfo with this machine's parameters (src/sys/ounce/params.lisp), each
# answer against ScarletNX's (info.lisp), on the kernel files of tests/os/horizon (hz_kernel_ipc) and its
# driver (tests/os/horizon/getinfo.lisp); horizon_getinfo has the Switch's
set(XSPE_LISP_SAVED ${XSPE_LISP})
set(oz_params_build ${XSPE_HORIZON_PARAMS})
set(XSPE_LISP)
set(XSPE_HORIZON_PARAMS ${PROJECT_SOURCE_DIR}/src/sys/ounce/params.lisp)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/files.cmake)
set(oz_area_svc ${XSPE_LISP})
set(XSPE_LISP ${XSPE_LISP_SAVED})
set(XSPE_HORIZON_PARAMS ${oz_params_build})
xspe_eval_test(ounce_getinfo ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${oz_area_svc} ${hz_kernel_ipc}
    ${CMAKE_CURRENT_LIST_DIR}/info.lisp ${PROJECT_SOURCE_DIR}/tests/os/horizon/getinfo.lisp)
# ... and with the least address space (space38.lisp right after core, cmake/guestspace.cmake)
xspe_eval_test(ounce_getinfo_space ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/space38.lisp ${XSPE_LIB} ${XSPE_A64_EL0}
    ${oz_area_svc} ${hz_kernel_ipc} ${CMAKE_CURRENT_LIST_DIR}/info.lisp
    ${PROJECT_SOURCE_DIR}/tests/os/horizon/infospace.lisp ${PROJECT_SOURCE_DIR}/tests/os/horizon/getinfo.lisp)
xspe_eval_test(ounce_mod_save ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${oz_area_svc}
    ${CMAKE_CURRENT_LIST_DIR}/mod_save.lisp)
# ounce_nvn, in every build: NVN hooks (src/sys/nx/nvn through src/os/horizon/nn with
# XSPE_NN_HOOK_AREAS sys/nx/nvn) on ounce's parameters, Cortex-A78C, MME2 and GA10F GPU model
set(XSPE_LISP_SAVED ${XSPE_LISP})
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/kernel/files.cmake)
set(oz_nvn_kern ${XSPE_LISP})
set(XSPE_LISP)
set(XSPE_NN_HOOK_AREAS_SAVED ${XSPE_NN_HOOK_AREAS})
set(XSPE_NN_HOOK_AREAS sys/nx/nvn)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/nn/files.cmake)
set(XSPE_NN_HOOK_AREAS ${XSPE_NN_HOOK_AREAS_SAVED})
set(oz_nvn_nn ${XSPE_LISP})
set(XSPE_LISP ${XSPE_LISP_SAVED})
xspe_eval_test(ounce_nvn ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/dev/gpu/nvgpu/hlebuild.lisp ${XSPE_LIB}
    ${XSPE_A64_A78C} ${XSPE_NVMME_MME2} ${XSPE_DEV_GPU_NVGPU_GA10F} ${oz_area_svc} ${oz_nvn_kern} ${oz_nvn_nn}
    ${PROJECT_SOURCE_DIR}/tests/sys/nx/nvnhelp.lisp ${CMAKE_CURRENT_LIST_DIR}/nvn.lisp)
xspe_eval_test(ounce_nvn_push ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/dev/gpu/nvgpu/hlebuild.lisp ${XSPE_LIB}
    ${XSPE_A64_A78C} ${XSPE_NVMME_MME2} ${XSPE_DEV_GPU_NVGPU_GA10F} ${oz_area_svc} ${oz_nvn_kern} ${oz_nvn_nn}
    ${PROJECT_SOURCE_DIR}/tests/sys/nx/nvnhelp.lisp ${CMAKE_CURRENT_LIST_DIR}/nvn_push.lisp)
xspe_eval_test(ounce_nvn_devinfo ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/dev/gpu/nvgpu/hlebuild.lisp ${XSPE_LIB}
    ${XSPE_A64_A78C} ${XSPE_NVMME_MME2} ${XSPE_DEV_GPU_NVGPU_GA10F} ${oz_area_svc} ${oz_nvn_kern} ${oz_nvn_nn}
    ${PROJECT_SOURCE_DIR}/tests/sys/nx/nvnhelp.lisp ${CMAKE_CURRENT_LIST_DIR}/nvn_devinfo.lisp)
xspe_eval_test(ounce_nvn_compute_sync ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/dev/gpu/nvgpu/hlebuild.lisp ${XSPE_LIB}
    ${XSPE_A64_A78C} ${XSPE_NVMME_MME2} ${XSPE_DEV_GPU_NVGPU_GA10F} ${oz_area_svc} ${oz_nvn_kern} ${oz_nvn_nn}
    ${PROJECT_SOURCE_DIR}/tests/sys/nx/nvnhelp.lisp ${CMAKE_CURRENT_LIST_DIR}/nvn_compute_sync.lisp)
xspe_eval_test(ounce_horizon_services ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/dev/gpu/nvgpu/hlebuild.lisp ${XSPE_LIB}
    ${XSPE_A64_A78C} ${XSPE_NVMME_MME2} ${XSPE_DEV_GPU_NVGPU_GA10F} ${oz_area_svc} ${oz_nvn_kern} ${oz_nvn_nn}
    ${CMAKE_CURRENT_LIST_DIR}/horizon_services.lisp)
# ounce_sm86vk, in every build: GA10F / SM86 shaders wired onto the Vulkan presenter
# (src/sys/ounce/gpuvk-sm86.lisp before src/sys/nx/gpudraw.lisp and gpuvk-prog.lisp, matching kit load order), clearing, drawing,
# caching, dual VertexA+B, bindless texture tracking, and SPH4 / translator refusals against the
# reference Vulkan device.
xspe_eval_test(ounce_sm86vk ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/dev/gpu/nvgpu/hlebuild.lisp ${XSPE_LIB}
    ${XSPE_NVMME_MME2} ${XSPE_DEV_GPU_NVGPU_GA10F} ${XSPE_NVSASS_SM86} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV}
    ${PROJECT_SOURCE_DIR}/src/isel/guest-sm86.lisp ${XSPE_VK_PINNED} ${XSPE_PRESENT_VK} ${XSPE_ISEL_GRVXL}
    ${XSPE_ISEL_MXGFX} ${PROJECT_SOURCE_DIR}/src/sys/ounce/gpuvk-sm86.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpucomp.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpuwb.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpudraw.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/nx/gpuvk-prog.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sm86vk.lisp)
xspe_ctil_opts(TESTS ounce_sm86vk OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(ounce_sm86vk PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
# ounce_sm86dx12_trace, in every build: the same GA10F / SM86 programs drawn through the Direct3D 12 presenter
# (src/present/dx12gfx.lisp + src/sys/nx/gpupresent.lisp: SPH v4 headers and 128-bit code through the GMMU, MXDXIL from
# DEFINE-SM86-TRANSLATOR :ir :dxil), a dual VertexA+B, and a translator and a header refusal, on the eval host
xspe_eval_test(ounce_sm86dx12_trace ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/dev/gpu/nvgpu/hlebuild.lisp ${XSPE_LIB}
    ${XSPE_NVMME_MME2} ${XSPE_DEV_GPU_NVGPU_GA10F} ${XSPE_NVSASS_SM86} ${XSPE_SPIRV} ${XSPE_DX12} ${XSPE_DXIL}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_DXIL} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvdxil.lisp
    ${CMAKE_CURRENT_BINARY_DIR}/grvdxilpl_exact.lisp ${XSPE_ISEL_GRVXL} ${PROJECT_SOURCE_DIR}/src/isel/guest-sm86.lisp ${XSPE_PRESENT_DX12}
    ${XSPE_ISEL_MXGFX} ${PROJECT_SOURCE_DIR}/src/sys/nx/gpucomp.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/nx/gpuwb.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/gpupresent.lisp ${CMAKE_CURRENT_LIST_DIR}/sm86dx12.lisp)
xspe_ctil_opts(TESTS ounce_sm86dx12_trace OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(ounce_sm86dx12_trace PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_eval_test(ounce_sm86_comp ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/dev/gpu/nvgpu/hlebuild.lisp ${XSPE_LIB}
    ${XSPE_NVMME_MME2} ${XSPE_DEV_GPU_NVGPU_GA10F} ${XSPE_NVSASS_SM86} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_VK_PINNED} ${XSPE_PRESENT_VK}
    ${XSPE_ISEL_MXGFX} ${PROJECT_SOURCE_DIR}/src/sys/nx/gpucomp.lisp ${CMAKE_CURRENT_LIST_DIR}/sm86_comp.lisp)
# In a build of the Switch 2 (XSPE_MACHINE=ounce): the emulator binary loads
# the NRO and the Switch 2 ExeFS, which run on the kernel to their
# ExitProcess (without the kernel, the A64 interpreter runs them to that
# SVC), and refuses the Switch's ExeFS by name. A build of the Switch has the
# other refusal (kit_nx_ounce_refused, tests/os/horizon).
if(XSPE_LLVM_MC AND XSPE_LD_LLD AND TARGET ${XSPE_PREFIX} AND XSPE_MACHINE STREQUAL "ounce")
    if(XSPE_SERVICES)
        set(oz_kit_nro "the program relocates itself, as on the console\nfs: an NRO has no game folder: no RomFS\nnx: the process exited")
        set(oz_kit_exefs2 "the program relocates itself, as on the console\nfs: the game has no RomFS [^\n]*\nnx: the process exited")
    else()
        set(oz_kit_nro "the program relocates itself, as on the console\nounce: svc #07 ExitProcess at [0-9A-F]+: no kernel in this build")
        set(oz_kit_exefs2 "${oz_kit_nro}")
    endif()
    set(oz_kit_exefs "npdm: refused: the NPDM is a Switch program's [^\n]*XSPE_MACHINE=nx runs it\nrun: [^\n]*exefs did not boot: -7, a valid file this loader cannot handle yet")
    foreach(p hello.nro exefs2 exefs)
        string(REPLACE "." "_" pn ${p})
        set(name kit_ounce_${pn})
        if(p STREQUAL "exefs2")
            set(name kit_ounce_exefs)
        elseif(p STREQUAL "exefs")
            set(name kit_ounce_nx_refused)
        endif()
        add_test(NAME ${name} COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu
            --fs-root ${CMAKE_CURRENT_BINARY_DIR}/horizon/kitfs ${CMAKE_CURRENT_BINARY_DIR}/horizon/${p})
        set_tests_properties(${name} PROPERTIES FIXTURES_REQUIRED horizon_fix
            PASS_REGULAR_EXPRESSION "${oz_kit_${pn}}")
    endforeach()
    # the Switch 2 ExeFS in an NSP (mknsp.c's nsp2/, made-up keys), read in place; the Switch's NSP (nsp/) is
    # refused by its NPDM after it is read
    add_test(NAME kit_ounce_nsp COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu
        --fs-root ${CMAKE_CURRENT_BINARY_DIR}/horizon/kitfs --keys ${CMAKE_CURRENT_BINARY_DIR}/horizon/nsp2/nsp.keys
        ${CMAKE_CURRENT_BINARY_DIR}/horizon/nsp2/game.nsp)
    if(XSPE_SERVICES)
        set(oz_kit_nsp "the program relocates itself, as on the console\nfs: the RomFS: the dump's, 529 bytes, read in place\nnx: the process exited")
    else()
        set(oz_kit_nsp "${oz_kit_nro}")
    endif()
    set_tests_properties(kit_ounce_nsp PROPERTIES FIXTURES_REQUIRED horizon_fix PASS_REGULAR_EXPRESSION "${oz_kit_nsp}")
    add_test(NAME kit_ounce_nsp_nx_refused COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu
        --fs-root ${CMAKE_CURRENT_BINARY_DIR}/horizon/kitfs --keys ${CMAKE_CURRENT_BINARY_DIR}/horizon/nsp/nsp.keys
        ${CMAKE_CURRENT_BINARY_DIR}/horizon/nsp/game.nsp)
    set(oz_kit_nsp_nx_refused "npdm: refused: the NPDM is a Switch program's [^\n]*XSPE_MACHINE=nx runs it\nrun: [^\n]*nsp/game\\.nsp did not boot: -7, a valid file this loader cannot handle yet")
    set_tests_properties(kit_ounce_nsp_nx_refused PROPERTIES FIXTURES_REQUIRED horizon_fix
        PASS_REGULAR_EXPRESSION "${oz_kit_nsp_nx_refused}")
    if(XSPE_SERVICES)
        set(oz_kit_nortld "relocated by the loader \\(no rtld\\)\nfs: the game has no RomFS [^\n]*\nnx: the process exited")
    else()
        set(oz_kit_nortld "relocated by the loader \\(no rtld\\)\nounce: svc #07 ExitProcess at [0-9A-F]+: no kernel in this build")
    endif()
    add_test(NAME kit_ounce_nortld COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu
        --fs-root ${CMAKE_CURRENT_BINARY_DIR}/horizon/kitfs ${CMAKE_CURRENT_BINARY_DIR}/horizon/exefs2_nortld)
    set_tests_properties(kit_ounce_nortld PROPERTIES FIXTURES_REQUIRED horizon_fix
        PASS_REGULAR_EXPRESSION "${oz_kit_nortld}")
    add_test(NAME kit_ounce_zbic COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu
        --fs-root ${CMAKE_CURRENT_BINARY_DIR}/horizon/kitfs ${CMAKE_CURRENT_BINARY_DIR}/horizon/exefs2_zbic)
    set_tests_properties(kit_ounce_zbic PROPERTIES FIXTURES_REQUIRED horizon_fix
        PASS_REGULAR_EXPRESSION "${oz_kit_exefs2}")
    add_test(NAME kit_ounce_peek COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu
        --peek 0x08000000 --fs-root ${CMAKE_CURRENT_BINARY_DIR}/horizon/kitfs ${CMAKE_CURRENT_BINARY_DIR}/horizon/hello.nro)
    set_tests_properties(kit_ounce_peek PROPERTIES FIXTURES_REQUIRED horizon_fix
        PASS_REGULAR_EXPRESSION "peek 08000000 14000020")
endif()
