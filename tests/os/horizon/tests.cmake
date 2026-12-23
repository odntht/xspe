# SPDX-License-Identifier: GPL-3.0-or-later
# Horizon's loader (src/os/horizon): an NRO, and an ExeFS of an NPDM and two
# NSOs behind a test rtld, made from this directory's assembly (mkfix.cmake:
# llvm-mc, ld.lld, nxpack.c), loaded and run by the A64 interpreter to their
# SVC. Each relocates itself, as on the console: the NRO in its crt0, the
# ExeFS in its rtld.
# Without llvm-mc or ld.lld the tests are not added.
set(hz_t ${CMAKE_CURRENT_LIST_DIR})
# the shared area's tests run with the Switch's parameters in every build,
# the Switch 2's too (its own are tests/sys/ounce's); the build's again at
# the end of this file
set(hz_params_build ${XSPE_HORIZON_PARAMS})
set(XSPE_HORIZON_PARAMS ${PROJECT_SOURCE_DIR}/src/os/horizon/params.lisp)
set(hz_files ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0})
set(XSPE_LISP_SAVED ${XSPE_LISP})
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/files.cmake)
set(hz_area ${XSPE_LISP})
set(XSPE_LISP ${XSPE_LISP_SAVED})
# LZ4 edge-case suite (src/os/horizon/loader/lz4.lisp): wide and flat decoders across literals 0..600,
# overlapping distances 1..7 and non-overlapping 8..128, multi-byte extensions, canaries and corrupt refusals.
xspe_eval_test(horizon_lz4_edge ${hz_files} ${hz_area} ${hz_t}/lz4_edge.lisp ${hz_t}/wmaliasr.lisp)
xspe_lower_run(lower_horizon_lz4_edge horizon_lz4_edge ${hz_files} ${hz_area} ${hz_t}/lz4_edge.lisp)
# Missing host image paths vs an existing directory without ExeFS modules (#969):
# missing paths report fmt-e-io (-1), an existing empty folder reports fmt-e-notfound (-8).
xspe_eval_test(horizon_missing ${hz_files} ${hz_area} ${hz_t}/missing.lisp ${hz_t}/missingr.lisp)
xspe_lower_run(lower_horizon_missing horizon_missing ${hz_files} ${hz_area} ${hz_t}/missing.lisp)
xspe_eval_test(horizon_reloc_scale ${hz_files} ${hz_area} ${hz_t}/reloc_scale.lisp)
xspe_eval_test(horizon_patch ${hz_files} ${hz_area} ${hz_t}/patch.lisp)
xspe_eval_test(horizon_fs_block_lru ${hz_files} ${hz_area} ${hz_t}/fs_block_lru.lisp)
find_program(XSPE_LLVM_MC llvm-mc)
find_program(XSPE_LD_LLD ld.lld)
if(XSPE_LLVM_MC AND XSPE_LD_LLD)
    set(hz_out ${CMAKE_CURRENT_BINARY_DIR}/horizon)
    add_test(NAME horizon_fixtures
        COMMAND ${CMAKE_COMMAND} -DMC=${XSPE_LLVM_MC} -DLD=${XSPE_LD_LLD} -DCC=${CMAKE_C_COMPILER}
            -DSRC=${hz_t} -DOUT=${hz_out} -P ${hz_t}/mkfix.cmake)
    set_tests_properties(horizon_fixtures PROPERTIES FIXTURES_SETUP horizon_fix)
    xspe_eval_test(horizon_load ${hz_files} ${hz_area} ${hz_out}/paths.lisp ${hz_t}/load.lisp)
    set_tests_properties(horizon_load PROPERTIES FIXTURES_REQUIRED horizon_fix)
    xspe_eval_test(horizon_nortld ${hz_files} ${hz_area} ${hz_out}/paths.lisp ${hz_t}/nortld.lisp)
    set_tests_properties(horizon_nortld PROPERTIES FIXTURES_REQUIRED horizon_fix)
    # the RTTI reader fed by the loader (src/os/horizon/loader/rtti.lisp): an ExeFS whose program relocates itself,
    # read relocated and put back, its vtable symbols found or refused by name
    xspe_eval_test(horizon_rtti ${hz_files} ${hz_area} ${hz_out}/paths.lisp ${hz_t}/rtti.lisp)
    set_tests_properties(horizon_rtti PROPERTIES FIXTURES_REQUIRED horizon_fix)
    xspe_eval_test(horizon_zbic ${hz_files} ${hz_area} ${hz_out}/paths.lisp ${hz_t}/zbic.lisp)
    set_tests_properties(horizon_zbic PROPERTIES FIXTURES_REQUIRED horizon_fix)
    # a game's NSP or XCI read in place (src/os/horizon/loader/dump.lisp): lib's AES-XTS and CTR against known
    # answers, then mknsp.c's synthetic dumps (made-up keys) loaded as the folder's ExeFS is, their RomFS read
    # through the NCA, an update laid over one, and the refusals, each naming the key or file it lacks
    xspe_eval_test(horizon_dump ${hz_files} ${hz_area} ${hz_out}/paths.lisp ${hz_t}/dump.lisp)
    set_tests_properties(horizon_dump PROPERTIES FIXTURES_REQUIRED horizon_fix)
endif()
# In a build of the Switch (XSPE_MACHINE=nx): the emulator binary loads the
# NRO and the ExeFS and relocates them. With the kernel (the services switch) the
# step that boots it launches the file system and the main thread, which runs
# on the kernel to its ExitProcess; without, the A64 interpreter runs it to
# that SVC, where the run ends. An lle binary (boot-direct) takes a payload
# for the BPMP instead: no program to load.
# a state is refused by name in a build with the kernel, or with the board (tests/sys/nx/stateopt.cmake)
if(TARGET ${XSPE_PREFIX} AND XSPE_MACHINE MATCHES "^(nx|ounce)$" AND (XSPE_SERVICES OR XSPE_DEVICES))
    if(XSPE_SERVICES)
        set(nx_state_lacks "the kernel's, the services', IPC's and the file system's")
    else()
        set(nx_state_lacks "the board's")
    endif()
    add_test(NAME nx_state_refused COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DWANT=${nx_state_lacks}"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nx_state_refused -P ${PROJECT_SOURCE_DIR}/tests/sys/nx/stateopt.cmake)
    set_tests_properties(nx_state_refused PROPERTIES TIMEOUT 120)
endif()
if(XSPE_LLVM_MC AND XSPE_LD_LLD AND TARGET ${XSPE_PREFIX} AND XSPE_MACHINE STREQUAL "nx" AND NOT XSPE_BOOT_DIRECT)
    if(XSPE_SERVICES)
        set(hz_kit_nro "the program relocates itself, as on the console\nfs: an NRO has no game folder: no RomFS\nnx: the process exited")
        set(hz_kit_exefs "the program relocates itself, as on the console\nfs: the game has no RomFS [^\n]*\nnx: the process exited")
    else()
        set(hz_kit_nro "the program relocates itself, as on the console\nnx: svc #07 ExitProcess at [0-9A-F]+: no kernel in this build")
        set(hz_kit_exefs "${hz_kit_nro}")
    endif()
    foreach(p hello.nro exefs)
        string(REPLACE "." "_" pn ${p})
        add_test(NAME kit_nx_${pn} COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu
            --fs-root ${hz_out}/kitfs ${hz_out}/${p})
        set_tests_properties(kit_nx_${pn} PROPERTIES FIXTURES_REQUIRED horizon_fix
            PASS_REGULAR_EXPRESSION "${hz_kit_${pn}}")
    endforeach()
    # the same ExeFS with a Switch 2 NPDM (exefs2/, its ACID's magic at 0x300): refused by name
    add_test(NAME kit_nx_ounce_refused COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu
        --fs-root ${hz_out}/kitfs ${hz_out}/exefs2)
    set_tests_properties(kit_nx_ounce_refused PROPERTIES FIXTURES_REQUIRED horizon_fix PASS_REGULAR_EXPRESSION
        "npdm: refused: the NPDM is a Switch 2 program's [^\n]*XSPE_MACHINE=ounce runs it\nrun: [^\n]*exefs2 did not boot: -7, a valid file this loader cannot handle yet")
    if(XSPE_SERVICES)
        set(hz_kit_nortld "relocated by the loader \\(no rtld\\)\nfs: the game has no RomFS [^\n]*\nnx: the process exited")
    else()
        set(hz_kit_nortld "relocated by the loader \\(no rtld\\)\nnx: svc #07 ExitProcess at [0-9A-F]+: no kernel in this build")
    endif()
    add_test(NAME kit_nx_nortld COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu
        --fs-root ${hz_out}/kitfs ${hz_out}/exefs_nortld)
    set_tests_properties(kit_nx_nortld PROPERTIES FIXTURES_REQUIRED horizon_fix
        PASS_REGULAR_EXPRESSION "${hz_kit_nortld}")
    add_test(NAME kit_nx_zbic COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu
        --fs-root ${hz_out}/kitfs ${hz_out}/exefs_zbic)
    set_tests_properties(kit_nx_zbic PROPERTIES FIXTURES_REQUIRED horizon_fix
        PASS_REGULAR_EXPRESSION "${hz_kit_exefs}")
    add_test(NAME kit_nx_peek COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu
        --peek 0x08000000 --fs-root ${hz_out}/kitfs ${hz_out}/hello.nro)
    set_tests_properties(kit_nx_peek PROPERTIES FIXTURES_REQUIRED horizon_fix
        PASS_REGULAR_EXPRESSION "peek 08000000 14000020")
    # vi's frames are the run's (src/sys/nx/main.lisp, NX-FRAMES): viframe.s queues three frames on the shown
    # layer, each with a fence that is reached, and the summary counts them
    if(XSPE_SERVICES)
        add_test(NAME kit_nx_vi_frames COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu
            --fs-root ${hz_out}/kitfs ${hz_out}/viframe.nro)
        set_tests_properties(kit_nx_vi_frames PROPERTIES FIXTURES_REQUIRED horizon_fix
            PASS_REGULAR_EXPRESSION "nx: the process exited.*run: instructions [0-9]+, frames 3\n")
        # the services the kit does not serve are named in the run's summary however the run ended:
        # nothere.s asks for one and never exits, so the run ends at --insns, and the line comes before the summary's
        add_test(NAME kit_nx_nothere COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic
            --insns 3M --fs-root ${hz_out}/kitfs_nothere ${hz_out}/nothere.nro)
        set_tests_properties(kit_nx_nothere PROPERTIES FIXTURES_REQUIRED horizon_fix TIMEOUT 300 PASS_REGULAR_EXPRESSION
            "\nnx: the kit does not serve this service the program asked for: dbg:none\nrun: instructions [0-9]+, frames 0\n")
        # the heap the program set is given in the run's summary however the run ended: heap.s sets 64 MiB and
        # never exits, so the run ends at --insns, and the line comes before the summary's
        add_test(NAME kit_nx_heap COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic
            --insns 3M --fs-root ${hz_out}/kitfs_heap ${hz_out}/heap.nro)
        set_tests_properties(kit_nx_heap PROPERTIES FIXTURES_REQUIRED horizon_fix TIMEOUT 300 PASS_REGULAR_EXPRESSION
            "\nnx: the heap the program set: 64 MiB of the 3285 MiB it was told[;] [0-9]+ MiB( [0-9]+ KiB)? of that total left for its physical memory\nrun: instructions [0-9]+, frames 0\n")
        # hooks judged by the program's own code: nnverify.s's, two of them wrong on purpose, in the kit
        if(XSPE_HLE)
            add_test(NAME kit_nx_hook_verify COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --hook-verify
                --fs-root ${hz_out}/kitfs_verify ${hz_out}/nnverify.nro)
            set_tests_properties(kit_nx_hook_verify PROPERTIES FIXTURES_REQUIRED horizon_fix TIMEOUT 300
                PASS_REGULAR_EXPRESSION "hooks: 8 calls of 8 functions judged by the program's own code: 6 agreed, 2 differed\n")
        endif()
    endif()
    # the step that boots the kernel mounts the game folder's RomFS and empties
    # the temporary storage (kitgame.cmake)
    if(XSPE_SERVICES)
        add_test(NAME kit_nx_game
            COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DFIX=${hz_out} -DOUT=${hz_out}/kitgame
                -P ${hz_t}/kitgame.cmake)
        set_tests_properties(kit_nx_game PROPERTIES FIXTURES_REQUIRED horizon_fix PASS_REGULAR_EXPRESSION "PASS")
    endif()
    # the same ExeFS from mknsp.c's NSPs and XCIs, read in place with their made-up keys, an update laid over one,
    # and the refusals (kitdump.cmake)
    if(XSPE_SERVICES)
        set(hz_services ON)
    else()
        set(hz_services OFF)
    endif()
    add_test(NAME kit_nx_dump
        COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DFIX=${hz_out} -DOUT=${hz_out}/kitdump
            -DSERVICES=${hz_services} -P ${hz_t}/kitdump.cmake)
    set_tests_properties(kit_nx_dump PROPERTIES FIXTURES_REQUIRED horizon_fix PASS_REGULAR_EXPRESSION "PASS")
endif()
# The SVC table (src/os/horizon/gen/svc.lisp, made from ScarletNX's hos.svc and committed: cmake/horizon.cmake)
set(XSPE_LISP_SAVED ${XSPE_LISP})
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/files.cmake)
set(hz_area_svc ${XSPE_LISP})
set(XSPE_LISP ${XSPE_LISP_SAVED})
xspe_eval_test(horizon_svc ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_t}/svc.lisp)
# a real NSP or XCI read in place against its extraction, file by file (dumpchk.lisp, dumpchk.cmake): a target,
# not a test, as it needs the user's keys and dump
include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
xspe_test_input(XSPE_TEST_NX_DUMP FILEPATH "a game's NSP or XCI, which gamerun_nx_dump reads in place" gamerun_nx_dump)
xspe_test_input(XSPE_TEST_NX_EXTRACT PATH
    "that dump's extraction (ScarletNX's -x: exefs/, romfs/), which gamerun_nx_dump compares it with" gamerun_nx_dump)
set(XSPE_TEST_NX_KEYS "" CACHE FILEPATH "the prod.keys gamerun_nx_dump reads (empty: where ScarletNX keeps it)")
set(XSPE_TEST_NX_UPDATE "" CACHE FILEPATH "an update's NSP or XCI that gamerun_nx_dump lays over the dump (empty: none)")
# ... and its program lowered and run with no dump in every build, so that it keeps building where no dump is
xspe_lower_run(lower_horizon_dumpchk horizon_dumpchk ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc}
    ${hz_t}/dumpchk.lisp NO_ECL)
if(XSPE_TEST_NX_DUMP_GIVEN AND XSPE_TEST_NX_EXTRACT_GIVEN)
    add_custom_target(gamerun_nx_dump
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/dumpchk
            "-DDUMP=${XSPE_TEST_NX_DUMP}" "-DEXTRACT=${XSPE_TEST_NX_EXTRACT}" "-DKEYS=${XSPE_TEST_NX_KEYS}" "-DUPDATE=${XSPE_TEST_NX_UPDATE}"
            "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_A64_EL0};${hz_area_svc};${hz_t}/dumpchk.lisp"
            -P ${hz_t}/dumpchk.cmake
        DEPENDS ctil USES_TERMINAL VERBATIM)
endif()
# two views of the same pages of the wide space (src/core/mem.lisp, HOST-WMEM-ALIAS: the hle mode's map of a shared
# memory): the reference evaluated, and the unix resolute's memory with no file behind it, mapped at both places
set(hz_alias ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_t}/wmalias.lisp)
xspe_eval_test(horizon_alias ${hz_alias} ${hz_t}/wmaliasr.lisp)
xspe_lower_run(lower_horizon_alias horizon_alias ${hz_alias})
# HOST-WMEM-ZERO past the end of the wide space: the unix resolute stops with the size and the address
xspe_lower_run(lower_horizon_wzpast horizon_wzpast ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc}
    ${hz_t}/wzpast.lisp NO_ECL)
set_tests_properties(lower_horizon_wzpast PROPERTIES
    PASS_REGULAR_EXPRESSION "a[ \n]+zeroing[ \n]+of[ \n]+0x2000[ \n]+bytes[ \n]+at[ \n]+0x7ffffff000[ \n]+is[ \n]+outside[ \n]+the[ \n]+wide[ \n]+space")
# Horizon's kernel on the thread machinery (src/os/horizon/kernel, with IPC inside it): kern.s's
# threads, mutexes, condition variables, address arbitration and exclusives,
# in the deterministic mode (evaluated) and in the host mode (lowered, a host
# thread for each guest thread; no ECL oracle: the reference has no threads)
set(XSPE_LISP_SAVED ${XSPE_LISP})
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/kernel/files.cmake)
set(hz_kernel ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B} ${XSPE_LISP})
# the nn hooks (src/os/horizon/nn, the hle area) after the kernel, for the tests of the hooks
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/nn/files.cmake)
set(hz_nn ${XSPE_LISP})
set(XSPE_LISP ${XSPE_LISP_SAVED})
if(XSPE_LLVM_MC AND XSPE_LD_LLD)
    xspe_eval_test(horizon_kernel ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel}
        ${hz_out}/kpaths.lisp ${hz_t}/kernprog.lisp ${hz_t}/kernel.lisp)
    set_tests_properties(horizon_kernel PROPERTIES FIXTURES_REQUIRED horizon_fix)
    add_test(NAME lower_horizon_kernel_host
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_horizon_kernel_host.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_BINARY_DIR}/tests/lower
            "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/tests/sched/hostmode.lisp;${XSPE_LIB};${XSPE_A64_EL0};${hz_area_svc};${hz_kernel};${hz_out}/kpaths.lisp;${hz_t}/kernprog.lisp;${hz_t}/kernhost.lisp"
            -DNAME=horizon_kernel_host -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_horizon_kernel_host.out ${xspe_golden_args}
            ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(lower_horizon_kernel_host PROPERTIES LABELS golden TIMEOUT 300 FIXTURES_REQUIRED horizon_fix)
    add_test(NAME lower_horizon_kernel_weak
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_horizon_kernel_weak.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_BINARY_DIR}/tests/lower
            "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/tests/sched/hostweak.lisp;${XSPE_LIB};${XSPE_A64_EL0};${hz_area_svc};${hz_kernel};${hz_out}/kpaths.lisp;${hz_t}/kernprog.lisp;${hz_t}/kernweak.lisp"
            -DNAME=horizon_kernel_weak -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_horizon_kernel_weak.out ${xspe_golden_args}
            ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(lower_horizon_kernel_weak PROPERTIES LABELS golden TIMEOUT 300 FIXTURES_REQUIRED horizon_fix)
    add_test(NAME lower_horizon_nn_weak
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_horizon_nn_weak.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_BINARY_DIR}/tests/lower
            "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/tests/sched/hostweak.lisp;${XSPE_LIB};${XSPE_A64_EL0};${hz_area_svc};${hz_kernel};${hz_nn};${hz_out}/npaths.lisp;${hz_t}/nnweak.lisp"
            -DNAME=horizon_nn_weak -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_horizon_nn_weak.out ${xspe_golden_args}
            ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(lower_horizon_nn_weak PROPERTIES LABELS golden TIMEOUT 300 FIXTURES_REQUIRED horizon_fix)
    # kern.s's part 6 in the host mode, in short runs through horizon-run as the kit runs the kernel
    # (stophost.lisp): no call runs while the run is stopped, and the services' tick has the machine lock
    add_test(NAME lower_horizon_stop_host
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_horizon_stop_host.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_BINARY_DIR}/tests/lower
            "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/tests/sched/hostmode.lisp;${XSPE_LIB};${XSPE_A64_EL0};${hz_area_svc};${hz_kernel};${hz_out}/kpaths.lisp;${hz_t}/kernprog.lisp;${hz_t}/stophost.lisp"
            -DNAME=horizon_stop_host -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_horizon_stop_host.out ${xspe_golden_args}
            ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(lower_horizon_stop_host PROPERTIES LABELS golden TIMEOUT 300 FIXTURES_REQUIRED horizon_fix)
    # A64's atomics (FEAT_LSE, src/isa/a64/lse.lisp) from four threads of lse.s, on the same kernel: in the
    # deterministic mode (evaluated), and in the host mode (lowered, a host thread for each guest thread, the
    # atomics host atomics: the a64-cas switch), where an atomic that another thread splits loses a count. On the
    # a78c model, which has FEAT_LSE (el0, the Switch's, has not)
    xspe_eval_test(a64_lse_kernel ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_A78C} ${hz_area_svc} ${hz_kernel}
        ${hz_out}/kpaths.lisp ${hz_t}/lsekern.lisp ${hz_t}/lserun.lisp)
    set_tests_properties(a64_lse_kernel PROPERTIES FIXTURES_REQUIRED horizon_fix)
    add_test(NAME a64_lse_host
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/a64_lse_host.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_BINARY_DIR}/tests/lower
            "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/tests/sched/hostmode.lisp;${XSPE_LIB};${XSPE_A64_A78C};${hz_area_svc};${hz_kernel};${hz_out}/kpaths.lisp;${hz_t}/lsekern.lisp;${hz_t}/lsehost.lisp"
            -DNAME=a64_lse_host -DEXPECTED=${XSPE_GOLDEN_DIR}/a64_lse_host.out ${xspe_golden_args}
            ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(a64_lse_host PROPERTIES LABELS golden TIMEOUT 300 FIXTURES_REQUIRED horizon_fix)
    # IPC from A64 code (src/os/horizon/ipc): ipc.s's main thread opens sm
    # through svcConnectToNamedPort and sends requests to sm and set
    xspe_eval_test(horizon_ipc_run ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel}
        ${hz_out}/ipaths.lisp ${hz_t}/ipcrun.lisp)
    set_tests_properties(horizon_ipc_run PROPERTIES FIXTURES_REQUIRED horizon_fix)
    # fsp-srv from A64 code (src/os/horizon/service/fsp.lisp): fsread.s's main
    # thread opens a synthetic RomFS through sm and fsp-srv, and reads a file of it
    xspe_eval_test(horizon_fs_run ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel}
        ${hz_out}/ipaths.lisp ${hz_t}/fsrun.lisp)
    set_tests_properties(horizon_fs_run PROPERTIES FIXTURES_REQUIRED horizon_fix)
    # the same from the RomFS of mknsp.c's game.nsp, decrypted from its NCA as fsp-srv reads it, then with
    # update.nsp laid over it
    xspe_eval_test(horizon_dump_run ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel}
        ${hz_out}/paths.lisp ${hz_out}/ipaths.lisp ${hz_t}/dumprun.lisp)
    set_tests_properties(horizon_dump_run PROPERTIES FIXTURES_REQUIRED horizon_fix)
    # am and hid from A64 code (src/os/horizon/service/am.lisp, hid.lisp): amhid.s's main thread opens the
    # application proxy and its message event, then hid's applet resource and shared memory, and reads Npad No1
    xspe_eval_test(horizon_amhid_run ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel}
        ${hz_out}/ipaths.lisp ${hz_t}/amhid.lisp)
    set_tests_properties(horizon_amhid_run PROPERTIES FIXTURES_REQUIRED horizon_fix)
    # the nn hooks from A64 code (src/os/horizon/nn): nn.s exports functions the table declares, with bodies that
    # answer wrong; the install traps the described ones, and the hooks answer
    xspe_eval_test(horizon_nn_run ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel} ${hz_nn}
        ${hz_out}/npaths.lisp ${hz_t}/nnrun.lisp)
    set_tests_properties(horizon_nn_run PROPERTIES FIXTURES_REQUIRED horizon_fix)
    # nn::os's locks and waits (src/os/horizon/nn/os.lisp, light.lisp): two threads of nnos.s hand a critical
    # section, a condition variable, a semaphore, a message queue and an event to each other
    xspe_eval_test(horizon_nnos_run ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel} ${hz_nn}
        ${hz_out}/npaths.lisp ${hz_t}/nnosrun.lisp)
    set_tests_properties(horizon_nnos_run PROPERTIES FIXTURES_REQUIRED horizon_fix)
    # the nn hooks' allocator (src/os/horizon/nn/alloc.lisp): nnalloc.s's malloc, realloc, calloc,
    # posix_memalign, strdup, free and operator delete, and a free of a pointer of its own
    xspe_eval_test(horizon_nnalloc_run ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel} ${hz_nn}
        ${hz_out}/npaths.lisp ${hz_t}/nnallocr.lisp)
    set_tests_properties(horizon_nnalloc_run PROPERTIES FIXTURES_REQUIRED horizon_fix)
    # the conditions of InvalidCurrentMemory that differed from ScarletNX's: check_word's order, WaitForAddress
    # of a doubleword, and malloc's pages in the memory map (svcfix.lisp, with the nn hooks' allocator)
    xspe_eval_test(horizon_svc_fixes ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel} ${hz_nn}
        ${hz_t}/svcfix.lisp)
    # per-thread hook resume state past thread slot 63 (nnhookthr.lisp, src/os/horizon/nn/hook.lisp)
    xspe_eval_test(horizon_nn_hook_threads ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel} ${hz_nn}
        ${hz_t}/nnhookthr.lisp)
    # the nn hooks' memory functions (src/os/horizon/nn/libc.lisp): nnlibc.s's memcpy and memmove, with
    # ranges that overlap both ways, and memset
    xspe_eval_test(horizon_nnlibc_run ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel} ${hz_nn}
        ${hz_out}/npaths.lisp ${hz_t}/nnlibcr.lisp)
    set_tests_properties(horizon_nnlibc_run PROPERTIES FIXTURES_REQUIRED horizon_fix)
    # the nn hooks' string and memory functions (src/os/horizon/nn/libcstr.lisp): nnstr.s's 55 calls of
    # the comparisons, searches, copies, memset_s, strtok and strtok_r
    xspe_eval_test(horizon_nnstr_run ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel} ${hz_nn}
        ${hz_out}/npaths.lisp ${hz_t}/nnstrr.lisp)
    set_tests_properties(horizon_nnstr_run PROPERTIES FIXTURES_REQUIRED horizon_fix)
    # the nn hooks' character classes, number conversions and integer arithmetic
    # (src/os/horizon/nn/libcnum.lisp): nnnum.s's calls, with the strtol cases that run their own code
    xspe_eval_test(horizon_nnnum_run ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel} ${hz_nn}
        ${hz_out}/npaths.lisp ${hz_t}/nnnumr.lisp)
    set_tests_properties(horizon_nnnum_run PROPERTIES FIXTURES_REQUIRED horizon_fix)
    # hooks judged by the program's own code (src/os/horizon/nn/verify.lisp, --hook-verify): nnverify.s's own functions,
    # right and wrong
    xspe_eval_test(horizon_nnverify_run ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel} ${hz_nn}
        ${hz_out}/npaths.lisp ${hz_t}/nnverifyr.lisp)
    set_tests_properties(horizon_nnverify_run PROPERTIES FIXTURES_REQUIRED horizon_fix)
    xspe_lower_run(lower_horizon_nnverify horizon_nnverify ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc}
        ${hz_kernel} ${hz_nn} ${hz_out}/npaths.lisp ${hz_t}/nnverifyh.lisp NO_ECL)
    set_tests_properties(lower_horizon_nnverify PROPERTIES FIXTURES_REQUIRED horizon_fix TIMEOUT 300)
endif()
# Horizon's IPC (src/os/horizon/ipc): CMIF and TIPC messages written into
# guest memory, served, and the replies of sm, set and set:sys, the kernel's
# refusals and sf's, the control requests and a domain
set(XSPE_LISP_SAVED ${XSPE_LISP})
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/kernel/files.cmake)
set(hz_kernel_ipc ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B} ${XSPE_LISP})
set(XSPE_LISP ${XSPE_LISP_SAVED})
# the IPC declarations as an outside tool collects them (tools/ipclist) against ctil's table of them
find_program(XSPE_PYTHON3 python3)
add_test(NAME horizon_ipclist
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/horizon_ipclist.rsp -DPYTHON=${XSPE_PYTHON3}
        -DIPCLIST=${PROJECT_SOURCE_DIR}/tools/ipclist/ipclist.py -DDIR=${PROJECT_SOURCE_DIR}/src/os/horizon
        "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_A64_EL0};${hz_area_svc};${hz_kernel_ipc};${hz_t}/ipclist.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR} -P ${hz_t}/ipclist.cmake)
set_tests_properties(horizon_ipclist PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
xspe_eval_test(horizon_ipc ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/ipc.lisp)
# the services sm has no service for (src/os/horizon/service/sm.lisp): a stand-in answers their commands, and
# the end of the run names them, once each, in the order the program asked for them
xspe_eval_test(horizon_nothere ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/nothere.lisp)
# Atmosphere sm_user_service.hpp extensions to nn::sm::detail::IUserInterface:
# HasService, WaitService, and Mitm commands over CMIF and TIPC
xspe_eval_test(horizon_sm_ams ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/sm_ams.lisp)
# Homebrew service additions: ns:vm NeedsUpdateVulnerability, ldn:u 65000 probe, usb:ds 5.0+ root cmds
xspe_eval_test(horizon_hb_services ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/hb_services.lisp)
# SwitchBrew Homebrew ABI LoaderConfig for standalone NRO boot:
# verifies ConfigEntry records, path string, and main-thread registers
xspe_eval_test(horizon_hbl_config ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/hbl_config.lisp)
# the heap a program sets, and the line the end of a run gives it (src/os/horizon/kernel/vmem.lisp, VM-SAY-HEAP):
# the heap apart from the total it was told, and nothing printed for a launch that set none
xspe_eval_test(horizon_heap ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/heap.lisp)
# the trace at --log 4 (*horizon-trace*): a line for each IPC request and its reply, and for each svcBreak
# with the bytes at its info
xspe_eval_test(horizon_ipc_trace ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/iptrace.lisp)
# the trace at --log 4 of the SVCs that fail, of a wait that ends with a failure, of an exception (x30's module and
# the registers) and of the imports that no module defines or whose slot holds 0
xspe_eval_test(horizon_svc_trace ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/svctrace.lisp)
# the kernel's events and shared memory (src/os/horizon/kernel/event.lisp, shmem.lisp), which the
# services keep and hand out: their handles, the waits and the maps, with the refusals
xspe_eval_test(horizon_kobj ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/kobj.lisp)
# the same in an hle build (hlebuild.lisp, right after core): the map a second view of the pages, with no copy
# (the shm-alias switch)
xspe_eval_test(horizon_kobj_hle ${XSPE_CORE} ${hz_t}/hlebuild.lisp ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc}
    ${hz_kernel_ipc} ${hz_t}/kobj.lisp)
# local IPC session pairs and ports (src/os/horizon/kernel/session.lisp)
xspe_eval_test(horizon_session ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/session.lisp)
# UNVERIFIED batch test for new kernel SVCs, light sessions/named ports, loader init/fini arrays & relocs, and FS saves
xspe_eval_test(horizon_kern_fs_ldr_batch ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/kern_fs_ldr_batch.lisp)
# Relocated A64 PC-relative first-instruction hook trampolines (src/os/horizon/nn/dispatch.lisp, hook.lisp)
xspe_eval_test(horizon_nn_pcrel ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel} ${hz_nn}
    ${hz_t}/nnpcrel.lisp)
# Pattern hooks, :check predicates (alloc-vector-shape, alloc-new-shape), and alloc-kept disabling alloc hooks
xspe_eval_test(horizon_nn_alloc_check ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel} ${hz_nn}
    ${hz_t}/nnallocchk.lisp)
# GetInfo (src/os/horizon/kernel/info.lisp) with the Switch's parameters: the regions and the memory, each
# against ScarletNX's value (infonx.lisp), the refusals, and an id with no answer here (ounce_getinfo, in
# tests/sys/ounce, has the Switch 2's)
xspe_eval_test(horizon_getinfo ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/infonx.lisp ${hz_t}/getinfo.lisp)
# a build whose host cannot give 512 GiB (cmake/guestspace.cmake, space37.lisp right after core): GetInfo and the
# memory map of a space of 37 bits
xspe_eval_test(horizon_getinfo_space ${XSPE_CORE} ${hz_t}/space37.lisp ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc}
    ${hz_kernel_ipc} ${hz_t}/infonx.lisp ${hz_t}/infospace.lisp ${hz_t}/getinfo.lisp)
xspe_eval_test(horizon_vmem_space ${XSPE_CORE} ${hz_t}/space37.lisp ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc}
    ${hz_kernel_ipc} ${hz_t}/vmem.lisp)
# ... and the space itself, lowered, under a limit of 2^39 bytes of address space, which is what a process has on a
# kernel of 39 bits: 37 bits are there, the console's 39 are refused with both values. The limit is Linux's and
# FreeBSD's; an address sanitizer's shadow does not fit under it
if(CMAKE_HOST_SYSTEM_NAME MATCHES "^(Linux|FreeBSD)$" AND NOT CMAKE_C_FLAGS MATCHES "fsanitize")
    set(hz_limit sh -c "ulimit -v 536870912 && exec \"\$@\"" sh)
    xspe_lower_run(lower_horizon_space37 horizon_space37 ${XSPE_CORE} ${hz_t}/space37.lisp ${XSPE_LIB}
        ${XSPE_A64_EL0} ${hz_area_svc} ${hz_t}/spacerun.lisp NO_ECL RUN ${hz_limit})
    xspe_lower_run(lower_horizon_space39 horizon_space39 ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc}
        ${hz_t}/spacerun.lisp NO_ECL RUN ${hz_limit})
    set_tests_properties(lower_horizon_space39 PROPERTIES PASS_REGULAR_EXPRESSION
        "39[ \n]+bits[ \n]+.512[ \n]+GiB.[ \n]+in[ \n]+one[ \n]+piece.*most[ \n]+it[ \n]+gives[ \n]+is[ \n]+38[ \n]+bits[ \n]+.256[ \n]+GiB")
endif()
# the process's memory map (src/os/horizon/kernel/vmem.lisp): a module, the main stack and the TLS blocks at
# the boot, then QueryMemory, SetMemoryPermission, SetMemoryAttribute and SetHeapSize with their refusals and
# the account of GetInfo 7 and 22, each against ScarletNX's value; then the physical memory, the GPU's attributes,
# an IPC user buffer, the views of the process's memory, code memory (codemem.lisp), a thread's pause and context,
# and the resource limit's values
xspe_eval_test(horizon_vmem ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/vmem.lisp)
# fsp-srv and its storage (src/os/horizon/service/fsp.lisp, src/os/horizon/fs): a
# synthetic RomFS and save folder, through IStorage, IFileSystem, IFile and IDirectory
xspe_eval_test(horizon_fs ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/fs.lisp)
# game folder and RomFS resolution from ExeFS paths with '/' and '\' (loader/program.lisp, fs/romfs.lisp)
xspe_eval_test(horizon_gamedir ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/gamedir.lisp)
# LayeredFS RomFS overlay (fs/romfs.lisp): extracted romfs/, romfs.bin image, size changes, new files/dirs, multi-mod
xspe_eval_test(horizon_layeredfs ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/layeredfs.lisp)
# the system data by its id (src/os/horizon/fs/sysdata.lisp): the MiiModel's RomFS image, its six files, and an
# empty archive for another id; lowered only (the MiiModel takes minutes evaluated)
xspe_lower_run(lower_horizon_sysdata horizon_sysdata ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc}
    ${hz_kernel_ipc} ${hz_t}/sysdata.lisp NO_ECL)
# a RomFS of more than 4096 files, its tables sized when the folder is read
xspe_eval_test(horizon_fs_big ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/fsbig.lisp)
# bulk flat<->wide copy, wide zeroing, and open-file size cache (src/core/mem.lisp, src/os/horizon/fs/)
xspe_eval_test(horizon_fs_bulk ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/fs_bulk.lisp)
# the services a program opens at its boot (src/os/horizon/service): time, acc, am and hid through
# sm, each answer checked against ScarletNX's (svcmsg.lisp's CHECK lines); bsd's sockets on the network state's
# loop backend; ldn and mii as Amberlith asks them; apm, nfp, aoc and pctl (misc); nifm and sfdnsres offline (net);
# nifm offline (nifm); sfdnsres's numbers and localhost (dns); pl's shared fonts, the reference's small stand-ins;
# ldr:ro's NRRs and NROs, each command with good input and its refusals (ldr); ssl and ssl:s's contexts,
# connections, built-in CAs, PKI, socket binding, options, ALPN, and TLS I/O refusals (ssl)
# hid's controller solved onto the abstract HID state, its transform proved (hidpad.lisp)
xspe_eval_test(horizon_hidpad ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_HID_PROVE} ${hz_t}/hidpad.lisp)
foreach(svc time acc am hid bsd ldn mii misc spl audio audout net pl nifm dns ldr ssl)
    xspe_eval_test(horizon_${svc} ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
        ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/${svc}svc.lisp)
endforeach()
xspe_eval_test(horizon_audren_split_bq ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/audren_split_bq.lisp)
# time:u in host mode (tests/sched/hostmode.lisp): steady clock and shared memory agree with CNTPCT_EL0
xspe_eval_test(horizon_time_host ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/sched/hostmode.lisp ${XSPE_LIB} ${XSPE_A64_EL0}
    ${hz_area_svc} ${hz_kernel_ipc} ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/timehost.lisp)
# nifm online: a build with net-host (tests/lib/netbld.lisp, right after core) on `--net host', with an interface
# that the test gives in place of the host's
xspe_eval_test(horizon_nifm_host ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/lib/netbld.lisp ${XSPE_LIB} ${XSPE_A64_EL0}
    ${hz_area_svc} ${hz_kernel_ipc} ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/nifmhost.lisp)
# ldn on the LAN: two consoles in one process on `--net lan', on a host with several loopback addresses that the
# test gives
xspe_eval_test(horizon_ldn_lan ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/lib/netbld.lisp ${XSPE_LIB} ${XSPE_A64_EL0}
    ${hz_area_svc} ${hz_kernel_ipc} ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/ldnlan.lisp)
# sfdnsres on `--net host' (and `lan'), with a host's resolver that the test gives
xspe_eval_test(horizon_dns_host ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/lib/netbld.lisp ${XSPE_LIB} ${XSPE_A64_EL0}
    ${hz_area_svc} ${hz_kernel_ipc} ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/dnshost.lisp)
# the shared area with the Switch 2's parameters (src/sys/ounce/params.lisp), for the tests of what only the Switch 2
# has
set(XSPE_LISP_SAVED ${XSPE_LISP})
set(XSPE_LISP)
set(XSPE_HORIZON_PARAMS ${PROJECT_SOURCE_DIR}/src/sys/ounce/params.lisp)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/files.cmake)
set(XSPE_HORIZON_PARAMS ${PROJECT_SOURCE_DIR}/src/os/horizon/params.lisp)
set(hz_area_ounce ${XSPE_LISP})
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/nn/files.cmake)
set(hz_nn_s2 ${XSPE_LISP})
set(XSPE_LISP ${XSPE_LISP_SAVED})
# the Switch 2's graphics supervisor (src/os/horizon/service/gsv.lisp) through am's GetGraphicsSupervisor: its
# sessions, native memories, images and video pools, and am's resolution with the TV at 3840x2160 (horizon_gsv);
# the camera's session, with no camera plugged in (horizon_camera). Each answer checked against ScarletNX's. With
# the Switch's parameters, am refuses command 2000 by name, as a command that the Switch does not have
# (horizon_gsv_nx)
xspe_eval_test(horizon_gsv ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_ounce} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/gsvsvc.lisp)
xspe_eval_test(horizon_camera ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_ounce} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/camsvc.lisp)
xspe_eval_test(horizon_gsv_nx ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/gsvnx.lisp)
# the Switch 2 SDK's hooks of nn::pl and nn::audio's audio ins (src/os/horizon/nn/pl.lisp, audio.lisp), with the
# Switch 2's parameters (horizon_nn_s2: the microphone) and the Switch's (horizon_nn_s2_nx: none)
xspe_eval_test(horizon_nn_s2 ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_ounce} ${hz_kernel_ipc}
    ${hz_nn_s2} ${hz_t}/nns2.lisp)
set(XSPE_LISP_SAVED ${XSPE_LISP})
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/nn/files.cmake)
xspe_eval_test(horizon_nn_s2_nx ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/nns2.lisp)
xspe_eval_test(horizon_nn_batch ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/nnbatch.lisp)
xspe_eval_test(horizon_nn_coremask_sync ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/nncoremask.lisp)
xspe_eval_test(horizon_nn_fs ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/nnfs.lisp)
xspe_eval_test(horizon_fs_lru_cache ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/fs_lru_cache.lisp)
xspe_eval_test(horizon_fs_path_cache ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/fs_path_cache.lisp)
# journaled save commit/rollback, WriteModeFileNotClosed, cache storage index isolation,
# save delete/exists, NACP SaveDataOwnerId fallback, and custom save root override
xspe_eval_test(horizon_save_journal ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/save_journal.lisp)
# a save when the kit dies, or the host refuses, at each change that a commit, an open or a delete makes to its files
xspe_eval_test(horizon_save_kill ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/save_kill.lisp)
# ... and its renames of whole folders as the host makes them, below a root of the test's own
xspe_lower_run(lower_horizon_save_host horizon_save_host ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc}
    ${hz_kernel_ipc} ${hz_t}/save_host.lisp NO_ECL ARGS --fs-root ${CMAKE_CURRENT_BINARY_DIR}/save_host_fs)
xspe_eval_test(horizon_nn_ro_time ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel}
    ${XSPE_LISP} ${hz_t}/nnrotime.lisp)
xspe_eval_test(horizon_nn_skyline ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/nnskyline.lisp)
xspe_eval_test(horizon_nn_audio_ren ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/nnaudioren.lisp)
xspe_eval_test(horizon_nn_audio_fmt ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/nnaudiofmt.lisp)
xspe_eval_test(horizon_nn_codec_hwopus ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/nn_codec_hwopus.lisp)
# the C++ library's mutexes and condition variable (src/os/horizon/nn/condvar.lisp): two threads on a std::mutex
# and a condition variable whose first word is the SDK's 1, by the table of the mutexes held, the bytes untouched
xspe_eval_test(horizon_nn_cond ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/nncond.lisp)
xspe_eval_test(horizon_bringup ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/bringup.lisp)
xspe_eval_test(horizon_bringup_w2 ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/bringup_w2.lisp)
xspe_eval_test(horizon_bringup_w4 ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${XSPE_LISP} ${hz_t}/bringup_w4.lisp)
set(XSPE_LISP ${XSPE_LISP_SAVED})
# nvdrv (src/os/horizon/service/nvdrv.lisp, nvmem.lisp) through sm, with the cases and values of ScarletNX's
# nvdrv_service.c, and a pushbuffer that a GPU channel of src/dev/gpu/nvgpu runs
xspe_eval_test(horizon_nvdrv ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/nvdrvsvc.lisp)
# the same in an hle build (hlebuild.lisp, right after core): the choices of nvdrv that differ by mode
xspe_eval_test(horizon_nvdrv_hle ${XSPE_CORE} ${hz_t}/hlebuild.lisp ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc}
    ${hz_kernel_ipc} ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/nvdrvsvc.lisp)
# nvdrv of the Switch 2 (the GPU model ga10f, src/dev/gpu/nvgpu/model/ga10f.lisp, and the Switch 2's parameters,
# src/sys/ounce/params.lisp) in every build: the TSG, the Ampere's characteristics and the GPU addresses below the
# end of the guest's space, with the cases and values of ScarletNX's nvdrv_service.c
set(XSPE_LISP_SAVED ${XSPE_LISP})
set(XSPE_LISP)
set(XSPE_HORIZON_PARAMS ${PROJECT_SOURCE_DIR}/src/sys/ounce/params.lisp)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/files.cmake)
set(hz_area_ounce ${XSPE_LISP})
set(XSPE_HORIZON_PARAMS ${PROJECT_SOURCE_DIR}/src/os/horizon/params.lisp)
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/kernel/files.cmake)
set(hz_kernel_ounce ${XSPE_NVMME_MME2} ${XSPE_DEV_GPU_NVGPU_GA10F} ${XSPE_LISP})
set(XSPE_LISP ${XSPE_LISP_SAVED})
xspe_eval_test(horizon_nvdrv_ounce ${XSPE_CORE} ${hz_t}/hlebuild.lisp ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_ounce}
    ${hz_kernel_ounce} ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/nvounce.lisp)
# consolidated Batch A-F checks across nx and ounce (UNVERIFIED)
xspe_eval_test(horizon_svc_batch ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/svcbatch.lisp)
xspe_eval_test(horizon_svc_batch_ounce ${XSPE_CORE} ${hz_t}/hlebuild.lisp ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_ounce}
    ${hz_kernel_ounce} ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/svcbatch.lisp)
# consolidated Batch G and gsv 314 checks across nx and ounce (UNVERIFIED)
xspe_eval_test(horizon_svc_batch_g ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/svcbatch_g.lisp)
xspe_eval_test(horizon_svc_batch_g_ounce ${XSPE_CORE} ${hz_t}/hlebuild.lisp ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_ounce}
    ${hz_kernel_ounce} ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/svcbatch_g.lisp)
# consolidated Batch H checks across nx and ounce (UNVERIFIED)
xspe_eval_test(horizon_svc_batch_h ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/svcbatch_h.lisp)
xspe_eval_test(horizon_svc_batch_h_ounce ${XSPE_CORE} ${hz_t}/hlebuild.lisp ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_ounce}
    ${hz_kernel_ounce} ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/svcbatch_h.lisp)
# consolidated Batch I checks across nx and ounce (UNVERIFIED)
xspe_eval_test(horizon_svc_batch_i ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/svcbatch_i.lisp)
xspe_eval_test(horizon_svc_batch_i_ounce ${XSPE_CORE} ${hz_t}/hlebuild.lisp ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_ounce}
    ${hz_kernel_ounce} ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/svcbatch_i.lisp)
# vi (src/os/horizon/service/vi.lisp) through sm: the display, a layer's native window and its buffer queue's binder
# transactions, with the cases and values of ScarletNX's vi_service.c, then a DEQUEUE that parks
xspe_eval_test(horizon_vi ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/visvc.lisp)
xspe_eval_test(horizon_bringup_w3 ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/bringup_w3.lisp)
xspe_eval_test(horizon_bringup_w6 ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/bringup_w6.lisp)
xspe_eval_test(horizon_w5_batch ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/w5batch.lisp)
xspe_eval_test(horizon_vishow ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/vishow.lisp)
xspe_eval_test(horizon_w7_batch ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/w7batch.lisp)
xspe_eval_test(horizon_w8_batch ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/w8batch.lisp)
xspe_eval_test(horizon_w10_batch ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/ipcmsg.lisp ${hz_t}/svcmsg.lisp ${hz_t}/w10batch.lisp)
# HID's shared memory layout (src/os/horizon/service/hidlay.lisp), and its golden file against
# ScarletNX's hid_layout.h (hidlay.cmake)
xspe_eval_test(horizon_hid_layout ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel_ipc}
    ${hz_t}/hidlay.lisp)
# (with XSPE_REGEN: a check against another project's sources, as the tables' *_regen tests are)
if(XSPE_REGEN AND XSPE_SCARLETNX_DIR)
    add_test(NAME horizon_hid_layout_scarletnx
        COMMAND ${CMAKE_COMMAND} -DGOLDEN=${XSPE_GOLDEN_DIR}/horizon_hid_layout.out
            -DHEADER=${XSPE_SCARLETNX_DIR}/src/nx/hle/services/hid_layout.h -P ${hz_t}/hidlay.cmake)
    set_tests_properties(horizon_hid_layout_scarletnx PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
endif()
xspe_eval_test(horizon_svc_debug ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel}
    ${hz_t}/svcdebug.lisp)
xspe_eval_test(horizon_cv_requeue ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${hz_area_svc} ${hz_kernel}
    ${hz_t}/cv_requeue.lisp)
# the SVC table (src/os/horizon/gen/svc.lisp) against a fresh run of its generator: horizon_svc_regen
# (tools/isagen/sources.cmake)
set(XSPE_HORIZON_PARAMS ${hz_params_build})
