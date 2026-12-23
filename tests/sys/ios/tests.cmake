# SPDX-License-Identifier: GPL-3.0-or-later
# The Apple iOS AArch64 EL0 HLE machine (src/sys/ios + src/os/darwin), in a build of it (XSPE_MACHINE=ios):
# - os_darwin_dev: standalone OS.DARWIN layer test with no guest ISA loaded;
# - ios_dev: wide memory, Darwin TLS (TPIDRRO_EL0 & x18), BSD/Mach svc #0x80 dispatch, libSystem stubs,
#            Mach-O 64-bit & LC_DYLD_CHAINED_FIXUPS loader + Fat/32-bit/encrypted refusals;
# - ios_low / lower_ios_low: real AArch64 EL0 code reads TPIDRRO_EL0, calls Darwin BSD/Mach svc #0x80
#            and bound libSystem stubs, verifies x18 preservation, prints console text, and exits cleanly;
# - ios_mkbin / ios_kit: runs a generated ARM64 Mach-O 64-bit executable (LC_SEGMENT_64, LC_MAIN,
#            LC_SYMTAB, LC_DYLD_CHAINED_FIXUPS) through kit.ios.el0.hle.
if(XSPE_MACHINE STREQUAL "ios")
    set(ios_t ${CMAKE_CURRENT_LIST_DIR})
    set(os_darwin_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_SCANOUT} ${XSPE_FBPICTURE} ${XSPE_DARWIN})
    set(ios_lisp ${os_darwin_lisp} ${XSPE_A64_EL0} ${XSPE_IOS})
    xspe_eval_test(os_darwin_dev ${os_darwin_lisp} ${ios_t}/os_dev.lisp)
    xspe_eval_test(ios_dev ${ios_lisp} ${ios_t}/dev.lisp)
    xspe_eval_test(ios_low ${ios_lisp} ${ios_t}/low.lisp ${ios_t}/run.lisp)
    xspe_lower_test(ios_low ${ios_lisp} ${ios_t}/low.lisp)
endif()
if(XSPE_MACHINE STREQUAL "ios" AND TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS)
    find_package(Python3 COMPONENTS Interpreter QUIET)
    if(Python3_Interpreter_FOUND)
        set(ios_out ${CMAKE_CURRENT_BINARY_DIR}/ios)
        add_test(NAME ios_mkbin
            COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_LIST_DIR}/mkbin.py ${ios_out}/test.macho)
        set_tests_properties(ios_mkbin PROPERTIES FIXTURES_SETUP ios_mkbin)
        add_test(NAME ios_kit
            COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 2
                --peek 0x00004000 ${ios_out}/test.macho)
        set_tests_properties(ios_kit PROPERTIES FIXTURES_REQUIRED ios_mkbin
            PASS_REGULAR_EXPRESSION "ios console: Hello iOS!\nChained fixup OK.*bsd 4, mach 4, libsys 4, exit 0.*peek 00004000 105A6401\npeek 00004004 00000103\npeek 00004008 00000203\npeek 0000400C 00000303\npeek 00004010 00000013\npeek 00004014 000003E8\npeek 00004018 5A5A5A5A\npeek 0000401C 600D600D")
    endif()
endif()
