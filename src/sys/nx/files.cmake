# SPDX-License-Identifier: GPL-3.0-or-later
# The Switch machine (README.md), after Horizon's shared area
# (src/os/horizon). The entry (main.lisp) is XSPE_MACHINE_MAIN.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${XSPE_NVSASS_SM53_SURF}
    ${CMAKE_CURRENT_LIST_DIR}/gpucomp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gpucomp-sm53.lisp)
# the 3D engine's events on the presenter the build has (src/files.cmake's declarative XSPE_GPU_HAS_VK, as the
# Switch 2's files.cmake reads it): on the Vulkan presenter, gpudraw.lisp's draws (over the presenter's neutral
# entries) with SM53's programs translated to SPIR-V (gpuvk-sm53.lisp, gpuvk-prog.lisp); else the DirectX 12
# presenter's (DXIL; the machine's GPU hosts are vk and dx12, machine.cmake)
if(XSPE_GPU_HAS_VK)
    list(APPEND XSPE_LISP
        ${CMAKE_CURRENT_LIST_DIR}/gpuvk-sm53.lisp
        ${CMAKE_CURRENT_LIST_DIR}/gpuwb.lisp
        ${CMAKE_CURRENT_LIST_DIR}/gpudraw.lisp
        ${CMAKE_CURRENT_LIST_DIR}/gpuvk-prog.lisp)
elseif(XSPE_GPU_HAS_DX12)
    list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/gpuwb.lisp ${CMAKE_CURRENT_LIST_DIR}/gpupresent.lisp)
elseif(XSPE_PRESENT_SWRASTER)
    list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/raster.lisp)
else()
    list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/presentgen.lisp)
endif()
