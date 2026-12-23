# SPDX-License-Identifier: GPL-3.0-or-later
# XSPE_SPU_MODELS: the SPU's model (model/<name>.lisp, cmake/models.cmake), cbe (the Cell Broadband Engine's, the
# PS3's) by default; pxc8i has SPU ISA 1.2's optional double-precision instructions. A build has one: the SPU's
# instructions are one ISA, spu, and every SPU of a machine is the same.
xspe_isa_models(spu ${CMAKE_CURRENT_LIST_DIR} cbe)
list(LENGTH XSPE_SPU_MODELS xspe_spu_nmodels)
if(NOT xspe_spu_nmodels EQUAL 1)
    string(REPLACE ";" " " xspe_spu_shown "${XSPE_SPU_MODELS}")
    message(FATAL_ERROR "XSPE_SPU_MODELS=${xspe_spu_shown}: a build has one SPU model, one of cbe and pxc8i")
endif()
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${XSPE_SPU_MODEL_FILES}
    ${CMAKE_CURRENT_LIST_DIR}/state.lisp
    ${CMAKE_CURRENT_LIST_DIR}/alu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/float.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ls.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ctl.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mfc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/chan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/exec.lisp
    ${CMAKE_CURRENT_LIST_DIR}/asm.lisp
    ${CMAKE_CURRENT_LIST_DIR}/cost.lisp
    ${CMAKE_CURRENT_LIST_DIR}/wait.lisp)
