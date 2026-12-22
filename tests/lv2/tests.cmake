# SPDX-License-Identifier: GPL-3.0-or-later
# A kit's host side on a PS3 (tools/ctil/resolute/lv2, tools/lv2; docs/ps3-host.md).
# lv2_imports: the import table of the firmware modules' functions a C file declares: an entry a library, its
# functions' ids in the entry's order, a word and a stub for each. lv2_imports_unknown: a function that no library has
# stops the build.
set(lv2_imp ${PROJECT_SOURCE_DIR}/tools/isagen/core/package.lisp ${PROJECT_SOURCE_DIR}/tools/isagen/core/text.lisp
    ${PROJECT_SOURCE_DIR}/tools/lv2/lv2imp.lisp ${PROJECT_SOURCE_DIR}/src/sys/ps3/gen/funcs.lisp)
foreach(t imports unknown)
    set(name lv2_imports)
    if(t STREQUAL "unknown")
        set(name lv2_imports_unknown)
    endif()
    ctil_golden(${name} --eval ${CMAKE_CURRENT_LIST_DIR}/${t}.out ${lv2_imp})
    xspe_ctil_opts(TESTS ${name} OPTS --set callers=${CMAKE_CURRENT_LIST_DIR}/${t}.c)
endforeach()
