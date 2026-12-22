# SPDX-License-Identifier: GPL-3.0-or-later
# The Xbox Series X|S machine (src/sys/xsx), in a build of it (XSPE_MACHINE=xsx): the binary loads PE32+
# executables that mkxsx.c writes, rebases them, binds their imports (by name, by ordinal, an unknown one)
# and runs them to their exit, whose code says every check passed (load.cmake). No console's, game's or
# Microsoft's file.
# - xsx_load: XGameRuntimeInitialize, XMemAlloc and XMemFree, an unknown export, a stub by ordinal, the
#   relocation of a pointer
# - xsx_xmem: XMemSetAllocationHooks and XMemGetAllocationHooks (their errors), the default allocator
#   called through the pointers they give, a freed block given again
# - xsx_taskqueue: XTaskQueue's dispatch modes, delays, termination and the process's queue; XAsyncRun,
#   XAsyncBegin with a provider of the program's; XUser offline; XSystem, XPackage, the title id
# - xsx_xmem_virtual: XMemVirtualAlloc, Query and Free; the physical pages allocated, mapped (twice: an
#   alias), unmapped, freed; the working set statistics; XMemTransferMemory; the default allocator's blocks
# - xsx_lifecycle: InitializeApiImplEx and the app state notifications' tokens; XMemAllocatePhysical, XMemMapVirtual,
#   XMemUnmapVirtual, XMemFreePhysical and the statistics (by id, their errors, a write seen through a second mapping)
# - xsx_user: XUser's gamer picture, token and signature (8-bit and 16-bit), resolves with no UI, the sign-out
#   deferral, the change events' tokens
# - xsx_queryapi: QueryApiImpl's COM objects, their slots, the errors, a second interface of one API
# - xsx_gamesave: XGameSave's in-memory store (providers, containers, updates, blob data, the table's slot 13)
# - xsx_areas: the offline areas of QueryApiImpl (network, store, game UI, local storage, display, speech)
# - xsx_xbl: XSAPI's Xbl calls offline (profile, presence, achievements, a statistic, a multiplayer session)
# - xsx_thread: two CreateThread threads (ids, TLS pointers, exit codes), Sleep rounds, CloseHandle (xthread.exe)
# - xsx_state: the control mode's save and load, refused on host threads, done with --deterministic (state.cmake)
# - xsx_sync: a manual event and a worker waiting on it, a mutex handed to a worker, a semaphore of maximum 2,
#   TlsAlloc and TlsFree, WaitForMultipleObjects (xsync.exe)
# - xsx_xfile: the title's files on G: (read only): kernel32's file and find calls, the CRT's fopen, fread, _open,
#   _read, _wstat64, remove; the refused writes, another drive and a missing name by their Win32 errors
# - xsx_hookdecl: the syntax check of the HLE declarations (tests/os/orbis/hookdecl.cmake): every file of the
#   machine read and expanded by ctil with no kit, and each declaration tools/ipclist collects from the forms
#   (defxdll, defxhle, defxhle-todo) in ctil's table
if(XSPE_MACHINE STREQUAL "xsx")
    find_program(XSPE_PYTHON3 python3)
    set(xsx_hookdecl_in ${XSPE_LISP})
    list(FILTER xsx_hookdecl_in EXCLUDE REGEX "/src/rec/|/src/isel/(recplans|synth|stoke|search|egraph)")
    add_test(NAME xsx_hookdecl
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/xsx_hookdecl.rsp -DPYTHON=${XSPE_PYTHON3}
            -DIPCLIST=${PROJECT_SOURCE_DIR}/tools/ipclist/ipclist.py
            "-DDIR=${PROJECT_SOURCE_DIR}/src/os/xbox/hle;${PROJECT_SOURCE_DIR}/src/os/xbox/gen"
            "-DINPUT=${xsx_hookdecl_in};${PROJECT_SOURCE_DIR}/tests/os/orbis/hookdecl.lisp"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR} -P ${PROJECT_SOURCE_DIR}/tests/os/orbis/hookdecl.cmake)
    set_tests_properties(xsx_hookdecl PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
endif()
if(XSPE_MACHINE STREQUAL "xsx" AND TARGET ${XSPE_PREFIX})
    add_test(NAME xsx_load
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_load -DNAME=xload.exe
            "-DWANT=xsx: entry 00401000 of 1 modules;imports: 0 from modules, 4 HLE, 1 unknown;hle: unknown xgameruntime.dll!XNoSuchExportForTheTest;hle: TODO xaudio2_9.dll!Xma2DecodePacket;hle todo calls 1, unknown calls 1"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_load PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_xmem
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_xmem -DNAME=xmem.exe
            "-DWANT=imports: 0 from modules, 2 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_xmem PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_xmem_virtual
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_xmem_virtual -DNAME=xvirt.exe
            "-DWANT=imports: 0 from modules, 14 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_xmem_virtual PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_taskqueue
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_taskqueue -DNAME=xtask.exe
            "-DWANT=imports: 0 from modules, 22 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_taskqueue PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_xfile
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_xfile -DNAME=xfile.exe
            "-DWANT=imports: 0 from modules, 18 HLE, 0 unknown;xfile: refused a write, create or truncate on the title's read-only drive;xfile: refused a drive other than the title's G:;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_xfile PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_dstorage_file
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_dstorage_file -DNAME=dstor.exe
            "-DWANT=imports: 0 from modules, 7 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_dstorage_file PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_lifecycle
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_lifecycle -DNAME=xlife.exe
            "-DWANT=imports: 0 from modules, 11 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_lifecycle PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_user
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_user -DNAME=xuser.exe
            "-DWANT=imports: 0 from modules, 17 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_user PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_queryapi
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_queryapi -DNAME=xapi.exe
            "-DWANT=imports: 0 from modules, 1 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_queryapi PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_gamesave
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_gamesave -DNAME=xsave.exe
            "-DWANT=imports: 0 from modules, 21 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_gamesave PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_areas
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_areas -DNAME=xmisc.exe
            "-DWANT=imports: 0 from modules, 1 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_areas PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_xbl
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_xbl -DNAME=xbl.exe
            "-DWANT=imports: 0 from modules, 25 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_xbl PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_xwinrt
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_xwinrt -DNAME=xwinrt.exe
            "-DWANT=imports: 0 from modules, 9 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_xwinrt PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_apu
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_apu -DNAME=apu.exe
            "-DWANT=imports: 0 from modules, 7 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_apu PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_shims
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_shims -DNAME=shim.exe
            "-DWANT=imports: 0 from modules, 5 HLE, 0 unknown"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_shims PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_d3d12_xs
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_d3d12_xs -DNAME=d3d12.exe
            "-DWANT=imports: 0 from modules, 9 HLE, 0 unknown;d3d12_xs: D3D12XboxAcquireShadow refused"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_d3d12_xs PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_xg_xs
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_xg_xs -DNAME=xgxs.exe
            "-DWANT=imports: 0 from modules, 3 HLE, 0 unknown;xg_xs: a mip chain is refused"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_xg_xs PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_net
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_net -DNAME=xnet.exe
            "-DWANT=imports: 0 from modules, 5 HLE, 0 unknown;xwnet: no WinHTTP session offline"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_net PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_registry_uuid
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_registry_uuid -DNAME=xreg.exe
            "-DWANT=imports: 0 from modules, 7 HLE, 0 unknown"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_registry_uuid PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_dstorage_zlib
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_dstorage_zlib -DNAME=xdstor.exe
            "-DWANT=imports: 0 from modules, 9 HLE, 0 unknown"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_dstorage_zlib PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_opus
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_opus -DNAME=opus.exe
            "-DWANT=imports: 0 from modules, 1 HLE, 0 unknown"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_opus PROPERTIES TIMEOUT 120)
    # fails until the decode reads the packet from guest memory: LIB.OPUS reads the wide space (wmem-read), which
    # the xsx machine does not reserve, so the host segfaults (see the xsx_opus_decode report)
    add_test(NAME xsx_opus_decode
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_opus_decode -DNAME=opus_decode.exe
            "-DWANT=imports: 0 from modules, 1 HLE, 0 unknown"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_opus_decode PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_thread
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_thread -DNAME=xthread.exe
            "-DWANT=imports: 0 from modules, 6 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_thread PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_state
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DHOST=${XSPE_THREADS_HOST}
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_state -DNAME=xthread.exe
            -P ${CMAKE_CURRENT_LIST_DIR}/state.cmake)
    set_tests_properties(xsx_state PROPERTIES TIMEOUT 120)
    add_test(NAME xsx_sync
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_sync -DNAME=xsync.exe
            "-DWANT=imports: 0 from modules, 15 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_sync PROPERTIES TIMEOUT 120)
endif()
# A homebrew input, the user's: Tiramisu (a UWP Dev Mode app, a "Windows PE runtime", not a GDK title), its
# package Tiramisu.msix named by XSPE_XSX_TIRAMISU and unpacked by the test into the build folder (nothing of
# it in git; tiramisu.cmake):
# - xsx_guest_hello: guest_hello.exe (it imports tiramisu_host.dll's TiramisuHostLogU32 and
#   TiramisuHostQueryBuild, unknown imports: 0) run to its exit; the code it computes from them
# - xsx_tiramisu_map: tiramisu.exe (13 MB, Win32 through API sets) mapped and bound (--insns 1), every API
#   set's import table bound to a host DLL of pe.lisp's table
if(XSPE_MACHINE STREQUAL "xsx")
    include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
    xspe_test_input(XSPE_XSX_TIRAMISU FILEPATH "Tiramisu.msix, the user's Tiramisu package (a UWP Dev Mode app)"
        xsx_guest_hello xsx_tiramisu_map)
    if(TARGET ${XSPE_PREFIX} AND XSPE_XSX_TIRAMISU_GIVEN)
        add_test(NAME xsx_guest_hello
            COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DMSIX=${XSPE_XSX_TIRAMISU}
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_guest_hello -DNAME=guest_hello.exe -DRC=207
                "-DWANT=imports: 0 from modules, 0 HLE, 2 unknown;hle: unknown tiramisu_host.dll!TiramisuHostLogU32;xsx: the program exited (3828113359);unknown calls 2"
                -P ${CMAKE_CURRENT_LIST_DIR}/tiramisu.cmake)
        set_tests_properties(xsx_guest_hello PROPERTIES TIMEOUT 180)
        add_test(NAME xsx_tiramisu_map
            COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DMSIX=${XSPE_XSX_TIRAMISU}
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_tiramisu_map -DNAME=tiramisu.exe -DARGS=--insns\;1 -DRC=0
                "-DWANT=pe: module 0 tiramisu.exe at 00400000-028C0000;API sets: 43 import tables resolved, 0 with no host DLL"
                -P ${CMAKE_CURRENT_LIST_DIR}/tiramisu.cmake)
        set_tests_properties(xsx_tiramisu_map PROPERTIES TIMEOUT 180)
    endif()
endif()
# The FidelityFX upscaler (src/os/xbox/hle/xffx.lisp, src/lib/fxup.lisp): ffx.exe makes a context, dispatches a flat
# 2x2 image to 4x4 (every output pixel flat, the frame hash the flat image's), asks a render size, and destroys the
# context (a second destroy is E_PARAMETER); a configure with sharpness 1.0 and sharpening on, then a dispatch,
# is refused (RUNTIME_ERROR, 3)
if(XSPE_MACHINE STREQUAL "xsx" AND TARGET ${XSPE_PREFIX})
    add_test(NAME xsx_ffx
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_ffx -DNAME=ffx.exe
            "-DWANT=imports: 0 from modules, 5 HLE, 0 unknown"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_ffx PROPERTIES TIMEOUT 120)
endif()
# A GDeflate tile stream (one stored block, mkxsx.c's dstor.exe) through DStorage's request path: the factory,
# a queue, a request with the GDeflate option (bit 24), a submit, and the destination's first and last words
if(XSPE_MACHINE STREQUAL "xsx")
    add_test(NAME xsx_dstorage_gdeflate
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_dstorage_gdeflate -DNAME=dsgd.exe
            "-DWANT=imports: 0 from modules, 4 HLE, 0 unknown"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_dstorage_gdeflate PROPERTIES TIMEOUT 120)
endif()
# kernel32's virtual calls over the XMem granules (mkxsx.c kvirt, xkvirt.exe): VirtualAlloc's reservation and
# commit, VirtualQuery's region, VirtualProtect of whole granules (a part of one is FALSE), the placeholder
# release (TRUE, the granule stays committed) and the release of the reservation
if(XSPE_MACHINE STREQUAL "xsx" AND TARGET ${XSPE_PREFIX})
    add_test(NAME xsx_kvirt
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_kvirt -DNAME=xkvirt.exe
            "-DWANT=imports: 0 from modules, 4 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_kvirt PROPERTIES TIMEOUT 120)
    # the .pdata and the unwinder (mkxsx.c xseh, xseh.exe): RtlLookupFunctionEntry's hit and miss, RtlVirtualUnwind over a
    # frame of PUSH_NONVOL and ALLOC_SMALL, RaiseException through an EHANDLER: disposition 0 resumes, 1 searches on
    add_test(NAME xsx_seh
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_seh -DNAME=xseh.exe
            "-DWANT=imports: 0 from modules, 3 HLE, 0 unknown;hle todo calls 0, unknown calls 0"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_seh PROPERTIES TIMEOUT 120)
endif()
# The bridge's command queue, command list and fence objects (src/os/xbox/hle/xd3d12.lisp, mkxsx.c d3dq, d3dq.exe): the
# fence's value and Signal, a queue's signal and waits on that fence, a list's Close and Reset, and the refusals (a second
# queue, a list with an initial state, SetEventOnCompletion)
if(XSPE_MACHINE STREQUAL "xsx" AND TARGET ${XSPE_PREFIX})
    add_test(NAME xsx_d3d12_queue
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_d3d12_queue -DNAME=d3dq.exe
            "-DWANT=imports: 0 from modules, 1 HLE, 0 unknown;d3d12_xs: CreateCommandList refused (E_NOTIMPL): an initial pipeline state;d3d12_xs: ID3D12Fence::SetEventOnCompletion refused (E_NOTIMPL)"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_d3d12_queue PROPERTIES TIMEOUT 120)
endif()
# The bridge's resources, heaps, views and copies (src/os/xbox/hle/xd3d12r.lisp, mkxsx.c d3dr, d3dr.exe): a descriptor heap
# and its start handles, a buffer, a texture refused without the swizzle mode, a clear value refused, a null view
# destination refused, and a copy of ranges that differ in size refused and a matching copy served
if(XSPE_MACHINE STREQUAL "xsx" AND TARGET ${XSPE_PREFIX})
    add_test(NAME xsx_d3d12_resource
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_d3d12_resource -DNAME=d3dr.exe
            "-DWANT=imports: 0 from modules, 1 HLE, 0 unknown;d3d12_xs: CreateCommittedResource refused (E_NOTIMPL): a texture needs the swizzle mode;d3d12_xs: CreateCommittedResource with an optimized clear value refused (E_NOTIMPL);d3d12_xs: CopyDescriptors refused (E_NOTIMPL): ranges that differ in count or size"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_d3d12_resource PROPERTIES TIMEOUT 120)
endif()
# The bridge's render target clears and the flip (src/os/xbox/hle/xd3gfx.lisp, mkxsx.c d3dc, d3dc.exe): the swizzle mode
# (1 kept, 2 refused), a texture and a buffer with their RTVs, a command list, ClearRenderTargetView of the texture (whole,
# and over a rectangle), a refused handle and a refused format, DrawInstanced refused, Close, and the flip of the clear
if(XSPE_MACHINE STREQUAL "xsx" AND TARGET ${XSPE_PREFIX})
    add_test(NAME xsx_d3d12_clear
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xsx_d3d12_clear -DNAME=d3dc.exe
            "-DWANT=imports: 0 from modules, 3 HLE, 0 unknown;d3d12_xs: D3D12XboxSetTextureSwizzleMode refused (-1): the surface layouts hold the modes 1, 5 and 9 only;d3d12_xs: a command list method refused (void, ignored);d3d12_xs: ClearRenderTargetView of a handle that is no render target view;d3d12_xs: ClearRenderTargetView of a format other than DXGI_FORMAT_R8G8B8A8_UNORM refused;d3d12_xs: D3D12XboxPresentX shows the last cleared render target"
            -P ${CMAKE_CURRENT_LIST_DIR}/load.cmake)
    set_tests_properties(xsx_d3d12_clear PROPERTIES TIMEOUT 120)
endif()
