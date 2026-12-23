# SPDX-License-Identifier: GPL-3.0-or-later
# XSPE_PPC_MODEL: the PowerPC model the build loads (model/<name>.lisp, a
# core defmodel); a machine sets its default before this (the PS3's: cell)
file(GLOB xspe_ppc_models RELATIVE ${CMAKE_CURRENT_LIST_DIR}/model ${CMAKE_CURRENT_LIST_DIR}/model/*.lisp)
list(TRANSFORM xspe_ppc_models REPLACE "\\.lisp$" "")
set(XSPE_PPC_MODEL cell CACHE STRING "PowerPC CPU model: src/isa/ppc/model/<model>.lisp")
set_property(CACHE XSPE_PPC_MODEL PROPERTY STRINGS ${xspe_ppc_models})
# its vector lanes as a host (VMX) are in the file of the Cell's two vector units (src/isel/files.cmake)
set(XSPE_ISEL_VEC_ppc cellvec)
if(NOT XSPE_PPC_MODEL IN_LIST xspe_ppc_models)
    message(FATAL_ERROR "XSPE_PPC_MODEL=${XSPE_PPC_MODEL}: no such model (${xspe_ppc_models})")
endif()
# xspe_ppc_files(<var> <model> <bus>): the description's files for MODEL in
# load order, with the machine's memory map under the loads, stores and
# fetches (bus.lisp, the ppc-bus switch: XSPE_PPC_BUS) when BUS is true. The 750 family (the features :oea and :paired-singles) loads its
# operating environment (oea.lisp: MSR, the SPRs, BATs, exceptions
# delivered) before the instructions, and its paired singles (psenc.lisp
# and gen/ps.lisp, the encodings tools/isagen/ppc.lisp writes from binutils, and
# ps.lisp) after the FPU's. The tests of another model call it for that model
# (tests/isa/ppc/tests.cmake: gekko's).
set(xspe_ppc_750_models gekko broadway espresso)
# the models with the feature :oea64 (the Cell's 64-bit operating environment, Book III: oea64.lisp, slb.lisp)
set(xspe_ppc_64hv_models cellhv)
function(xspe_ppc_files var model bus)
    set(d ${CMAKE_CURRENT_FUNCTION_LIST_DIR})
    set(l ${d}/package.lisp ${d}/model/${model}.lisp ${d}/state.lisp ${d}/util.lisp)
    if(bus)
        list(APPEND l ${d}/bus.lisp)
    endif()
    if(model IN_LIST xspe_ppc_750_models)
        list(APPEND l ${d}/oea.lisp)
    endif()
    if(model IN_LIST xspe_ppc_64hv_models)
        list(APPEND l ${d}/oea64.lisp ${d}/slb.lisp)
    endif()
    list(APPEND l ${d}/alu.lisp ${d}/branch.lisp ${d}/ldst.lisp ${d}/fpu.lisp)
    if(model IN_LIST xspe_ppc_750_models)
        list(APPEND l ${d}/psenc.lisp ${d}/gen/ps.lisp ${d}/ps.lisp)
    endif()
    list(APPEND l ${d}/vmx.lisp ${d}/exec.lisp ${d}/asm.lisp ${d}/cost.lisp)
    set(${var} ${l} PARENT_SCOPE)
endfunction()
xspe_ppc_files(xspe_ppc_model_files ${XSPE_PPC_MODEL} "${XSPE_PPC_BUS}")
list(APPEND XSPE_LISP ${xspe_ppc_model_files})
