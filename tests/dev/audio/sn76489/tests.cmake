# SPDX-License-Identifier: GPL-3.0-or-later
# The SN76489 PSG and the one in Sega's VDPs (src/dev/audio/sn76489), standalone in every build: the registers and
# the tone channels (dev_sn76489), and each model's first 64 noise bits (dev_sn76489_noise, dev_segapsg_noise).
set(xspe_sn_saved_lisp ${XSPE_LISP})
set(xspe_sn_saved_model ${XSPE_SN76489_MODEL})
foreach(m sn76489 segapsg)
    set(XSPE_LISP)
    set(XSPE_SN76489_MODEL ${m})
    include(${PROJECT_SOURCE_DIR}/src/dev/audio/sn76489/files.cmake)
    set(xspe_sn_files ${XSPE_LISP})
    if(m STREQUAL "sn76489")
        xspe_eval_test(dev_sn76489 ${XSPE_CORE} ${xspe_sn_files} ${CMAKE_CURRENT_LIST_DIR}/sn76489.lisp)
    endif()
    xspe_eval_test(dev_${m}_noise ${XSPE_CORE} ${xspe_sn_files} ${CMAKE_CURRENT_LIST_DIR}/noise.lisp)
endforeach()
set(XSPE_LISP ${xspe_sn_saved_lisp})
set(XSPE_SN76489_MODEL ${xspe_sn_saved_model})
