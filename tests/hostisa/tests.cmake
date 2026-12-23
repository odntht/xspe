# SPDX-License-Identifier: GPL-3.0-or-later
# A DEFHOST answered in Lisp (src/hostisa/body.lisp): the values as the evaluator and ECL have them, and what the forms
# refuse, each by its name
set(hostisa_body ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/body.lisp ${PROJECT_SOURCE_DIR}/src/hostisa/body.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/gpu/none.lisp ${CMAKE_CURRENT_LIST_DIR}/bodylayer.lisp)
xspe_lower_run(hostisa_body body ${hostisa_body})
# and the C of it: what only the driver's answer would reach is not there, nor a call of a function that a layer has
add_test(NAME hostisa_body_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/hostisa_body_c.rsp
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=hostisa_body_c "-DINPUT=${hostisa_body}"
        "-DMATCH=no GPU" "-DNOMATCH=dead;kit_host_vk;kit_host_mtl;kit_host_body" -P ${xspe_tests}/cmatch.cmake)
foreach(t nohost twice count norule result)
    ctil_golden(hostisa_body_${t} --eval ${CMAKE_CURRENT_LIST_DIR}/bodyerr/${t}.out
        ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/hostisa/body.lisp ${CMAKE_CURRENT_LIST_DIR}/bodyerr/${t}.lisp)
endforeach()
# DEFINE-HOST-VAR shared C/Lisp state, struct layout header (--emit-host-h), TLS, volatile and DEFHOST-IF
set(hostisa_hostvar_in ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/hostisa/body.lisp
    ${CMAKE_CURRENT_LIST_DIR}/hostvar_c.h ${CMAKE_CURRENT_LIST_DIR}/hostvar_c.c ${CMAKE_CURRENT_LIST_DIR}/hostvar.lisp)
add_test(NAME hostisa_hostvar
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/hostisa_hostvar.rsp
        -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG} -DHOST_H=ON
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${hostisa_hostvar_in}" -DNAME=hostvar
        -DEXPECTED=${XSPE_GOLDEN_DIR}/hostisa_hostvar.out
        ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(hostisa_hostvar PROPERTIES LABELS golden)
add_test(NAME hostisa_hostvar_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/hostisa_hostvar_c.rsp
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=hostisa_hostvar_c
        "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/src/hostisa/body.lisp;${CMAKE_CURRENT_LIST_DIR}/hostvar.lisp"
        "-DMATCH=kit_probe_rec;kit_probe_sig;const: folded"
        "-DNOMATCH=dead: unfolded;kit_host_probe_count;kit_host_probe_total;kit_host_probe_flag;kit_host_probe_sig;kit_host_probe_const"
        -P ${xspe_tests}/cmatch.cmake)
# Direct OS / ABI calls (CORE:DEFOS-CALL) and raw host memory primitives (HOST-BUF-ADDR, HOST-PEEK*/POKE*, HOST-ATOMIC-*)
set(hostisa_oscall ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/oscall.lisp)
xspe_lower_run(hostisa_oscall oscall ${hostisa_oscall})
add_test(NAME hostisa_oscall_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/hostisa_oscall_c.rsp
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=hostisa_oscall_c
        "-DINPUT=${hostisa_oscall}"
        "-DMATCH=extern int32_t memcmp;ctil_atomic_store32;ctil_atomic_load32"
        "-DNOMATCH=kit_host_os_test_memcmp"
        -P ${xspe_tests}/cmatch.cmake)
ctil_golden(hostisa_oscall_conflict "--emit ${CMAKE_CURRENT_BINARY_DIR}/lower/oscall_conflict.c"
    ${CMAKE_CURRENT_LIST_DIR}/bodyerr/oscall_conflict.out
    ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/bodyerr/oscall_conflict.lisp)
# The kit's frame wait (tools/ctil/resolute/unix/framewait.h, docs/hostisa.md "Wait hosts") in each wait host this
# host builds (XSPE_WAIT_HOST's rows, each available or not as configure found it), with a table of its own
# (tests/hostisa/framekit.h): deadline waits never early, a watched fd's wake, and on io_uring an fd not open left out
# and the refusal said under a seccomp filter (tests/hostisa/framewait.c).
if(NOT WIN32 AND XSPE_PLATFORM STREQUAL "unix")
    if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
        include(${PROJECT_SOURCE_DIR}/cmake/linux.cmake)
        set(hostisa_waits io_uring epoll poll select)
        add_test(NAME hostisa_linux_version COMMAND ${CMAKE_COMMAND} -P ${CMAKE_CURRENT_LIST_DIR}/linux.cmake)
        block()
            if(NOT DEFINED XSPE_HOST_AVAIL_XSPE_WAIT_HOST_io_uring OR XSPE_HOST_AVAIL_XSPE_WAIT_HOST_io_uring)
                foreach(version 5.15 5.19 6.0 6.1 6.12)
                    xspe_linux_version(${version})
                    set(test hostisa_drm_uring_${version})
                    add_executable(${test} ${CMAKE_CURRENT_LIST_DIR}/drm_uring.c)
                    target_compile_definitions(${test} PRIVATE CTIL_WAIT_IO_URING CTIL_LINUX_VERSION_CODE=${XSPE_LINUX_VERSION_CODE})
                    target_include_directories(${test} PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix)
                    add_test(NAME ${test} COMMAND ${test})
                    set_tests_properties(${test} PROPERTIES TIMEOUT 5)
                endforeach()
            endif()
        endblock()
    elseif(CMAKE_SYSTEM_NAME MATCHES "^(FreeBSD|DragonFly|NetBSD|OpenBSD|Darwin)$")
        set(hostisa_waits kevent poll select)
    else()
        set(hostisa_waits poll select)
    endif()
    foreach(wh ${hostisa_waits})
        if(NOT DEFINED XSPE_HOST_AVAIL_XSPE_WAIT_HOST_${wh} OR XSPE_HOST_AVAIL_XSPE_WAIT_HOST_${wh})
            string(TOUPPER ${wh} wh_u)
            add_executable(hostisa_framewait_${wh} ${CMAKE_CURRENT_LIST_DIR}/framewait.c)
            target_compile_definitions(hostisa_framewait_${wh} PRIVATE CTIL_WAIT_${wh_u}
                CTIL_LINUX_VERSION_CODE=${XSPE_LINUX_VERSION_CODE}
                "CTIL_HOSTISA_TABLE=\"framekit.h\"")
            target_include_directories(hostisa_framewait_${wh} PRIVATE ${CMAKE_CURRENT_LIST_DIR}
                ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix)
            target_link_libraries(hostisa_framewait_${wh} PRIVATE Threads::Threads)
            add_test(NAME hostisa_framewait_${wh} COMMAND hostisa_framewait_${wh})
            set_tests_properties(hostisa_framewait_${wh} PROPERTIES TIMEOUT 60)
        endif()
    endforeach()
    # a batch's end as a file, and what wakes on it, on this machine's Intel GPU and driver (tests/hostisa/drmfence.c):
    # how late GEM_WAIT, poll and kevent are. Skips where there is no i915 or no libdrm header
    if(CMAKE_SYSTEM_NAME MATCHES "^(Linux|FreeBSD)$")
        find_path(XSPE_I915_DRM_H i915_drm.h PATH_SUFFIXES libdrm drm)
        mark_as_advanced(XSPE_I915_DRM_H)
        if(XSPE_I915_DRM_H)
            add_executable(hostisa_drmfence_hw ${CMAKE_CURRENT_LIST_DIR}/drmfence.c)
            target_compile_options(hostisa_drmfence_hw PRIVATE -std=gnu99 -O2 -Wall -Wextra -Werror)
            target_include_directories(hostisa_drmfence_hw SYSTEM PRIVATE ${XSPE_I915_DRM_H})
            target_link_libraries(hostisa_drmfence_hw PRIVATE Threads::Threads)
            add_test(NAME hostisa_drmfence_hw COMMAND hostisa_drmfence_hw)
            set_tests_properties(hostisa_drmfence_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE TIMEOUT 60)
        endif()
    endif()
    if(CMAKE_SYSTEM_NAME MATCHES "^(Linux|FreeBSD)$")
        add_executable(hostisa_ntsync ${CMAKE_CURRENT_LIST_DIR}/ntsync.c)
        target_compile_options(hostisa_ntsync PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
        target_include_directories(hostisa_ntsync PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix)
        target_link_libraries(hostisa_ntsync PRIVATE Threads::Threads)
        add_test(NAME hostisa_ntsync COMMAND hostisa_ntsync)
        set_tests_properties(hostisa_ntsync PROPERTIES TIMEOUT 30)
    endif()
elseif(WIN32)
    add_executable(hostisa_framewait_win32 ${CMAKE_CURRENT_LIST_DIR}/framewait_win32.c)
    target_compile_definitions(hostisa_framewait_win32 PRIVATE CTIL_WAIT_NATIVE "CTIL_HOSTISA_TABLE=\"framekit.h\"")
    target_compile_options(hostisa_framewait_win32 PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
    target_include_directories(hostisa_framewait_win32 PRIVATE ${CMAKE_CURRENT_LIST_DIR}
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/win32 ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common)
    add_test(NAME hostisa_framewait_win32 COMMAND hostisa_framewait_win32)
    set_tests_properties(hostisa_framewait_win32 PROPERTIES TIMEOUT 60)

    add_executable(hostisa_framewait_win32_nt_raw ${CMAKE_CURRENT_LIST_DIR}/framewait_win32.c)
    target_compile_definitions(hostisa_framewait_win32_nt_raw PRIVATE CTIL_WAIT_NT_RAW "CTIL_HOSTISA_TABLE=\"framekit.h\"")
    target_compile_options(hostisa_framewait_win32_nt_raw PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
    target_include_directories(hostisa_framewait_win32_nt_raw PRIVATE ${CMAKE_CURRENT_LIST_DIR}
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/win32 ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common)
    add_test(NAME hostisa_framewait_win32_nt_raw COMMAND hostisa_framewait_win32_nt_raw)
    set_tests_properties(hostisa_framewait_win32_nt_raw PROPERTIES TIMEOUT 60)

    add_executable(hostisa_nt_raw ${CMAKE_CURRENT_LIST_DIR}/nt_raw.c)
    target_compile_options(hostisa_nt_raw PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
    target_include_directories(hostisa_nt_raw PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/win32)
    add_test(NAME hostisa_nt_raw COMMAND hostisa_nt_raw)
    set_tests_properties(hostisa_nt_raw PROPERTIES TIMEOUT 30)

    add_executable(hostisa_win32_unicode ${CMAKE_CURRENT_LIST_DIR}/win32_unicode.c)
    target_compile_options(hostisa_win32_unicode PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
    target_include_directories(hostisa_win32_unicode PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/win32)
    add_test(NAME hostisa_win32_unicode COMMAND hostisa_win32_unicode)
    set_tests_properties(hostisa_win32_unicode PROPERTIES TIMEOUT 30)

    add_test(NAME hostisa_dx12_present
        COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DT=${CMAKE_CURRENT_LIST_DIR}
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/dx12present -P ${CMAKE_CURRENT_LIST_DIR}/dx12present.cmake)
    set_tests_properties(hostisa_dx12_present PROPERTIES RUN_SERIAL TRUE TIMEOUT 120)
endif()
