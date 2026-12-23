# SPDX-License-Identifier: GPL-3.0-or-later
# Horizon's nn hooks (README.md), in load order: an area of its own, the hle
# switch's (src/sys/nx/machine.cmake's XSPE_MACHINE_HLE_AREAS), after the
# kernel's, whose HOOK-TRAP and HOOK-INSTALL dispatch.lisp defines again. The families and the structs
# first (structs.lisp), then the DEFHOOK forms, the ones with no body last (stubs/), and
# dispatch.lisp, made from the declarations and the bodies, after them; verify.lisp, which judges its calls, last.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/hook.lisp
    ${CMAKE_CURRENT_LIST_DIR}/structs.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core.lisp
    ${CMAKE_CURRENT_LIST_DIR}/os.lisp
    ${CMAKE_CURRENT_LIST_DIR}/light.lisp
    ${CMAKE_CURRENT_LIST_DIR}/alloc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/libc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/libcstr.lisp
    ${CMAKE_CURRENT_LIST_DIR}/libcnum.lisp
    ${CMAKE_CURRENT_LIST_DIR}/libcwide.lisp
    ${CMAKE_CURRENT_LIST_DIR}/libcfp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/libcfmt.lisp
    ${CMAKE_CURRENT_LIST_DIR}/libcxxstr.lisp
    ${CMAKE_CURRENT_LIST_DIR}/condvar.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pl.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ngc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pctl.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nsd.lisp
    ${CMAKE_CURRENT_LIST_DIR}/prepo.lisp
    ${CMAKE_CURRENT_LIST_DIR}/audio.lisp
    ${CMAKE_CURRENT_LIST_DIR}/audioapplet.lisp
    ${CMAKE_CURRENT_LIST_DIR}/audiodev.lisp
    ${CMAKE_CURRENT_LIST_DIR}/audioout.lisp
    ${CMAKE_CURRENT_LIST_DIR}/audiostream.lisp
    ${CMAKE_CURRENT_LIST_DIR}/audioren.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gs.lisp
    ${CMAKE_CURRENT_LIST_DIR}/diag.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sync.lisp
    ${CMAKE_CURRENT_LIST_DIR}/codec.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fs.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ro.lisp
    ${CMAKE_CURRENT_LIST_DIR}/time.lisp)
include(${CMAKE_CURRENT_LIST_DIR}/stubs/files.cmake)
# the machine's own hooks (XSPE_NN_HOOK_AREAS, from its machine.cmake or a test,
# src/<area>): their DEFHOOK bodies come before the dispatch. The Switch's is
# its NVN layer (src/sys/nx/nvn).
foreach(area ${XSPE_NN_HOOK_AREAS})
    include(${CMAKE_CURRENT_LIST_DIR}/../../../${area}/files.cmake)
endforeach()
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/dispatch.lisp
    ${CMAKE_CURRENT_LIST_DIR}/verify.lisp)
