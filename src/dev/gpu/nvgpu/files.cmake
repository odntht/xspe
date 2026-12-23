# SPDX-License-Identifier: GPL-3.0-or-later
# Shared NVIDIA GPU device core (src/dev/gpu/nvgpu): model metadata (GM20B, GA10F),
# host GPFIFO/pushbuffer headers, GPU memory bounds, host1x syncpoints, and
# block-linear GOB layout. Zero shader ISA or host-backend dependencies.

file(GLOB xspe_nvgpu_models RELATIVE ${CMAKE_CURRENT_LIST_DIR}/model ${CMAKE_CURRENT_LIST_DIR}/model/*.lisp)
list(TRANSFORM xspe_nvgpu_models REPLACE "\\.lisp$" "")
if(DEFINED XSPE_SM53_MODEL AND NOT DEFINED CACHE{XSPE_DEV_GPU_NVGPU_MODEL})
    set(XSPE_DEV_GPU_NVGPU_MODEL ${XSPE_SM53_MODEL} CACHE STRING
        "NVIDIA GPU model: src/dev/gpu/nvgpu/model/<model>.lisp (gm20b, ga10f)")
endif()
set(XSPE_DEV_GPU_NVGPU_MODEL gm20b CACHE STRING
    "NVIDIA GPU model: src/dev/gpu/nvgpu/model/<model>.lisp (gm20b, ga10f)")
mark_as_advanced(XSPE_DEV_GPU_NVGPU_MODEL)
set_property(CACHE XSPE_DEV_GPU_NVGPU_MODEL PROPERTY STRINGS ${xspe_nvgpu_models})
if(NOT XSPE_DEV_GPU_NVGPU_MODEL IN_LIST xspe_nvgpu_models)
    message(FATAL_ERROR "XSPE_DEV_GPU_NVGPU_MODEL=${XSPE_DEV_GPU_NVGPU_MODEL}: no such model (${xspe_nvgpu_models})")
endif()

foreach(m ${xspe_nvgpu_models})
    foreach(p methods qmd macro)
        file(STRINGS ${CMAKE_CURRENT_LIST_DIR}/model/${m}.lisp xspe_nvgpu_${p} REGEX ":${p} :[a-z0-9]+")
        string(REGEX MATCH ":${p} :[a-z0-9]+" xspe_nvgpu_${p} "${xspe_nvgpu_${p}}")
        string(REPLACE ":${p} :" "" xspe_nvgpu_${p} "${xspe_nvgpu_${p}}")
        if(p STREQUAL "macro")
            set(f macro-${xspe_nvgpu_${p}}.lisp)
        else()
            set(f gen/${xspe_nvgpu_${p}}.lisp)
        endif()
        if(NOT xspe_nvgpu_${p} OR NOT EXISTS ${CMAKE_CURRENT_LIST_DIR}/${f})
            message(FATAL_ERROR "NVIDIA GPU model ${m} names :${p} ${f}, which is not there")
        endif()
    endforeach()
    string(TOUPPER ${m} M)
    set(XSPE_DEV_GPU_NVGPU_${M}
        ${CMAKE_CURRENT_LIST_DIR}/package.lisp
        ${CMAKE_CURRENT_LIST_DIR}/model/${m}.lisp
        ${CMAKE_CURRENT_LIST_DIR}/host.lisp
        ${CMAKE_CURRENT_LIST_DIR}/params.lisp
        ${CMAKE_CURRENT_LIST_DIR}/syncpt.lisp
        ${CMAKE_CURRENT_LIST_DIR}/gob.lisp
        ${CMAKE_CURRENT_LIST_DIR}/gen/gmmu.lisp
        ${CMAKE_CURRENT_LIST_DIR}/mmu.lisp
        ${CMAKE_CURRENT_LIST_DIR}/stream.lisp
        ${CMAKE_CURRENT_LIST_DIR}/fmtdef.lisp
        ${CMAKE_CURRENT_LIST_DIR}/gen/formats.lisp
        ${CMAKE_CURRENT_LIST_DIR}/format.lisp
        ${CMAKE_CURRENT_LIST_DIR}/puller.lisp
        ${CMAKE_CURRENT_LIST_DIR}/regs.lisp
        ${CMAKE_CURRENT_LIST_DIR}/mxcls.lisp
        ${CMAKE_CURRENT_LIST_DIR}/defmx.lisp
        ${CMAKE_CURRENT_LIST_DIR}/gen/${xspe_nvgpu_methods}.lisp
        ${CMAKE_CURRENT_LIST_DIR}/gen/${xspe_nvgpu_qmd}.lisp
        ${CMAKE_CURRENT_LIST_DIR}/gen/tex.lisp
        ${CMAKE_CURRENT_LIST_DIR}/gen/sph.lisp
        ${CMAKE_CURRENT_LIST_DIR}/fmtname.lisp
        ${CMAKE_CURRENT_LIST_DIR}/fmtgfx.lisp
        ${CMAKE_CURRENT_LIST_DIR}/upload.lisp
        ${CMAKE_CURRENT_LIST_DIR}/m3d.lisp
        ${CMAKE_CURRENT_LIST_DIR}/macro-${xspe_nvgpu_macro}.lisp
        ${CMAKE_CURRENT_LIST_DIR}/cbuf.lisp
        ${CMAKE_CURRENT_LIST_DIR}/state3d.lisp
        ${CMAKE_CURRENT_LIST_DIR}/draw.lisp
        ${CMAKE_CURRENT_LIST_DIR}/report.lisp
        ${CMAKE_CURRENT_LIST_DIR}/tic.lisp
        ${CMAKE_CURRENT_LIST_DIR}/sph.lisp
        ${CMAKE_CURRENT_LIST_DIR}/blit.lisp
        ${CMAKE_CURRENT_LIST_DIR}/compute.lisp
        ${CMAKE_CURRENT_LIST_DIR}/dma.lisp
        ${CMAKE_CURRENT_LIST_DIR}/dispatch.lisp)
endforeach()

string(TOUPPER ${XSPE_DEV_GPU_NVGPU_MODEL} xspe_nvgpu_m)
if("dev/gpu/nvgpu" IN_LIST XSPE_MACHINE_DEV_AREAS)
    file(STRINGS ${CMAKE_CURRENT_LIST_DIR}/model/${XSPE_DEV_GPU_NVGPU_MODEL}.lisp _xspe_nvgpu_macro_line REGEX ":macro :[a-z0-9]+")
    string(REGEX MATCH ":macro :[a-z0-9]+" _xspe_nvgpu_macro_match "${_xspe_nvgpu_macro_line}")
    string(REPLACE ":macro :" "" _xspe_nvgpu_active_macro "${_xspe_nvgpu_macro_match}")
    if(NOT "nvmme" IN_LIST XSPE_GUESTS)
        message(FATAL_ERROR "dev/gpu/nvgpu model ${XSPE_DEV_GPU_NVGPU_MODEL} requires nvmme in XSPE_GUESTS (${XSPE_GUESTS})")
    endif()
    if(NOT XSPE_NVMME_MODEL STREQUAL _xspe_nvgpu_active_macro)
        message(FATAL_ERROR "dev/gpu/nvgpu model ${XSPE_DEV_GPU_NVGPU_MODEL} requires XSPE_NVMME_MODEL=${_xspe_nvgpu_active_macro} (got ${XSPE_NVMME_MODEL})")
    endif()
endif()
list(APPEND XSPE_LISP ${XSPE_DEV_GPU_NVGPU_${xspe_nvgpu_m}})
