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

# lv2_first: the smallest program, made as the kit for LV2 is and run in this build's PS3 kit (first.cmake):
# registered in a build of the PS3 whose kit runs here, with clang and ld.lld.
include(${xspe_tests}/input.cmake)
find_program(XSPE_LLD NAMES ld.lld ld.lld-23)
if(XSPE_MACHINE STREQUAL "ps3" AND NOT XSPE_MODE STREQUAL "lle" AND TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS
        AND CMAKE_C_COMPILER_ID STREQUAL "Clang" AND XSPE_LLD)
    set(lv2_flash_given TRUE)
    if(XSPE_MODE STREQUAL "mle")
        # an mle kit runs the firmware's own liblv2
        xspe_test_input(XSPE_TEST_PS3_FLASH PATH "a PS3's dev_flash folder, of the user's own firmware" lv2_first)
        set(lv2_flash_given ${XSPE_TEST_PS3_FLASH_GIVEN})
    endif()
    if(lv2_flash_given)
        add_test(NAME lv2_first
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lv2_first.rsp
                -DCC=${CMAKE_C_COMPILER} -DLLD=${XSPE_LLD} -DSRC=${PROJECT_SOURCE_DIR} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
                -DFLASH=${XSPE_TEST_PS3_FLASH} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lv2_first -P ${xspe_tests}/lv2/first.cmake)
        set_tests_properties(lv2_first PROPERTIES TIMEOUT 200)
        # lv2_show_gcm, lv2_show_rsx: the window by each of its two ways, its pictures the frames of the kit (show.cmake)
        if(XSPE_GPU STREQUAL "vk")
            foreach(way gcm rsx)
                add_test(NAME lv2_show_${way}
                    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lv2_show_${way}.rsp
                        -DCC=${CMAKE_C_COMPILER} -DLLD=${XSPE_LLD} -DSRC=${PROJECT_SOURCE_DIR}
                        -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DFLASH=${XSPE_TEST_PS3_FLASH} -DWAY=${way}
                        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lv2_show_${way} -P ${xspe_tests}/lv2/show.cmake)
                set_tests_properties(lv2_show_${way} PROPERTIES TIMEOUT 200)
            endforeach()
        endif()
    endif()
endif()
