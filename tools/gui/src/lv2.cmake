# SPDX-License-Identifier: GPL-3.0-or-later
# The bar on the PS3 (XSPE_PLATFORM=lv2, docs/ps3-host.md): the menu of a folder with the machines' kits, whose EBOOT.BIN
# it is. It shares the kit's window, pads and files; its host functions over LV2's calls are the Lisp ones, which have what
# a menu needs (src/os/lv2/host.lisp), whatever the kit has. Guest memory is staging alone, 16 MiB: the slots,
# the picture, the wave's table, the letters and their fonts.
if(NOT TARGET ${XSPE_PREFIX} OR NOT XSPE_WINDOW_HOST_IS MATCHES "^lv2_" OR NOT XSPE_INPUT_HOST_IS STREQUAL "lv2_pad")
    message(FATAL_ERROR "The bar on LV2 needs the kit's window (${XSPE_WINDOW_HOST_IS}) and pads (${XSPE_INPUT_HOST_IS})")
endif()
xspe_lv2_lisp_host(layer ${PROJECT_SOURCE_DIR})
xspe_gui_program(program)
# (the build's description behind core: the window's size, where staging is)
set(lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_BUILD_MODEL_LISP} ${XSPE_LIB} ${PROJECT_SOURCE_DIR}/src/run/package.lisp ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp
    ${XSPE_PRESENT_SW} ${XSPE_GUI} ${program} ${CMAKE_CURRENT_LIST_DIR}/present.lisp ${layer})
set(out ${CMAKE_CURRENT_BINARY_DIR}/xmb.c)
xspe_write_rsp(${out}.rsp ${lisp})
add_custom_command(OUTPUT ${out}
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctilw_rsp} --emit ${out} ${xspe_ctil_cache_args} -R lv2,screen --prefix xmb @${out}.rsp
    DEPENDS ctil ${out}.rsp ${xspe_ctilw_rsp} ${lisp} VERBATIM)
# staging is the window's top sixteenth (src/lib/util.lisp)
math(EXPR at "${XSPE_HOST_MEM_WINDOW} - ${XSPE_HOST_MEM_WINDOW} / 16" OUTPUT_FORMAT HEXADECIMAL)
file(CONFIGURE OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/lv2parts.h CONTENT "#define CTIL_LV2_PARTS {0u,1u},{${at}u,16u}\n")
lv2_program_target(xspe_xmb_lisp xmb xspe_xmb_lisp ${out} ON ${CMAKE_CURRENT_BINARY_DIR})
# the files that the kit's rules make (lv2nums.h, lv2imp.S)
add_dependencies(xspe_xmb_lisp ${XSPE_PREFIX})
