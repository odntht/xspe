# SPDX-License-Identifier: GPL-3.0-or-later
# The Atari 2600 machine (src/sys/a2600), in a build of it (XSPE_MACHINE=a2600: the 6507's
# bus cycles go through the machine's memory map, src/isa/m6502/bus.lisp): the hardware on
# hand-made programs this area assembles itself, evaluated (a2600_dev; the ECL oracle
# loads the same file, <name>_ecl). The cases print with FORMAT, as the N64's do
# (tests/sys/n64): they are a load-time check of the machine's globals, not a lowered
# program -- the machine's lowered code is the binary this build makes
# (build/kit.a2600.mos6507.hle), which docs/run.md runs.
if(XSPE_MACHINE STREQUAL "a2600")
    set(a2600_t ${CMAKE_CURRENT_LIST_DIR})
    set(a2600_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_M6502} ${XSPE_TIASOUND}
        ${XSPE_A2600})
    xspe_eval_test(a2600_dev ${a2600_lisp} ${a2600_t}/dev.lisp)
    # the pad's solve onto the abstract HID state, its transform proved (hidpad.lisp)
    xspe_eval_test(a2600_hidpad ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_M6502} ${XSPE_TIASOUND}
        ${PROJECT_SOURCE_DIR}/src/sys/a2600/package.lisp ${PROJECT_SOURCE_DIR}/src/sys/a2600/sched.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/a2600/cart.lisp ${PROJECT_SOURCE_DIR}/src/sys/a2600/riot.lisp
        ${XSPE_HID_PROVE} ${a2600_t}/hidpad.lisp)
endif()

# a cartridge the user has (never in git): the binary boots it and runs FRAMES
# frames with no presenter. Passes when the run ends with its summary; prints
# only the run's own lines (no byte of the image).
include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
if(XSPE_MACHINE STREQUAL "a2600")
    xspe_test_input(XSPE_TEST_A2600_CART FILEPATH
        "an Atari 2600 cartridge image (2 KiB or 4 KiB) for the game run gamerun_a2600_cart"
        gamerun_a2600_cart)
endif()
if(XSPE_MACHINE STREQUAL "a2600" AND TARGET ${XSPE_PREFIX} AND XSPE_TEST_A2600_CART_GIVEN
        AND XSPE_KIT_RUNS)
    add_custom_target(gamerun_a2600_cart
        COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DCART=${XSPE_TEST_A2600_CART}"
            -DFRAMES=60 -P ${CMAKE_CURRENT_LIST_DIR}/cart.cmake
        DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
endif()

# a cartridge the user has (never in git): the binary boots it and runs FRAMES
# frames with no presenter. Passes when the run ends with its summary; prints
# only the run's own lines (no byte of the image).
include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
if(XSPE_MACHINE STREQUAL "a2600")
    xspe_test_input(XSPE_TEST_A2600_CART FILEPATH
        "an Atari 2600 cartridge image (2 KiB or 4 KiB) for the game run gamerun_a2600_cart"
        gamerun_a2600_cart)
endif()
if(XSPE_MACHINE STREQUAL "a2600" AND TARGET ${XSPE_PREFIX} AND XSPE_TEST_A2600_CART_GIVEN
        AND XSPE_KIT_RUNS)
    add_custom_target(gamerun_a2600_cart
        COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DCART=${XSPE_TEST_A2600_CART}"
            -DFRAMES=60 -P ${CMAKE_CURRENT_LIST_DIR}/cart.cmake
        DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
endif()
