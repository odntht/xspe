# SPDX-License-Identifier: GPL-3.0-or-later
# The Switch 2 machine (README.md), after Horizon's shared area
# (src/os/horizon, with this machine's params.lisp: XSPE_HORIZON_PARAMS).
# The entry (main.lisp) is XSPE_MACHINE_MAIN.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../nx/gpucomp.lisp)
if(XSPE_NVSASS_MODEL STREQUAL "sm53")
    list(APPEND XSPE_LISP ${XSPE_NVSASS_SM53_SURF} ${CMAKE_CURRENT_LIST_DIR}/../nx/gpucomp-sm53.lisp)
endif()
if(XSPE_GPU_HAS_VK)
    if(XSPE_NVSASS_MODEL STREQUAL "sm53")
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/../nx/gpuvk-sm53.lisp)
    elseif(XSPE_NVSASS_MODEL STREQUAL "sm86")
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/gpuvk-sm86.lisp)
    endif()
    list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/../nx/gpuwb.lisp ${CMAKE_CURRENT_LIST_DIR}/../nx/gpudraw.lisp
        ${CMAKE_CURRENT_LIST_DIR}/../nx/gpuvk-prog.lisp)
elseif(XSPE_GPU_HAS_DX12)
    list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/../nx/gpuwb.lisp ${CMAKE_CURRENT_LIST_DIR}/../nx/gpupresent.lisp)
else()
    list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/../nx/presentgen.lisp)
endif()
