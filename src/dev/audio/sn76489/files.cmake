# SPDX-License-Identifier: GPL-3.0-or-later
# Texas Instruments SN76489 / SN76496 Digital Complex Sound Generator (sn76489.lisp) and the PSG that Sega put in
# its VDPs: 3x 10-bit square-wave tone channels + 1x LFSR noise channel (white/periodic), 4-bit logarithmic
# attenuation (2 dB/step), latch/data write protocol. The two differ in the noise register's length and taps:
# model/<model>.lisp, which the machine names (machine.cmake, XSPE_SN76489_MODEL; TI's when it names none).
file(GLOB _sn_models RELATIVE ${CMAKE_CURRENT_LIST_DIR}/model ${CMAKE_CURRENT_LIST_DIR}/model/*.lisp)
list(TRANSFORM _sn_models REPLACE "\\.lisp$" "")
set(_sn_model sn76489)
if(XSPE_SN76489_MODEL)
    set(_sn_model ${XSPE_SN76489_MODEL})
endif()
if(NOT _sn_model IN_LIST _sn_models)
    message(FATAL_ERROR "XSPE_SN76489_MODEL=${_sn_model}: no such model in src/dev/audio/sn76489/model (${_sn_models})")
endif()
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/model/${_sn_model}.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sn76489.lisp)
