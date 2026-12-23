# SPDX-License-Identifier: GPL-3.0-or-later
# cmake -DROOT=<source> -P guest_space.cmake: the bits of a guest's address space that a build takes
# (cmake/guestspace.cmake), from what is asked, the machine's least, what the host gives and the platform. A refusal
# names both values.
cmake_minimum_required(VERSION 3.28)
include(${ROOT}/cmake/guestspace.cmake)
set(bad 0)
# asked, least, host, platform: the bits wanted, or the refusal's text
macro(want asked least host platform bits)
    xspe_guest_space(got "${asked}" ${least} ${host} ${platform})
    if(got_error)
        set(got "${got_error}")
    endif()
    if(NOT "${got}" STREQUAL "${bits}")
        message(SEND_ERROR "asked ${asked}, least ${least}, host ${host}, ${platform}: '${got}', not '${bits}'")
        math(EXPR bad "${bad} + 1")
    endif()
endmacro()
# a host of 47 bits (x86-64) or 48 gives the console's
want(auto 37 47 unix 39)
want(auto 38 39 unix 39)
# a host whose processes have 39 bits gives 2^38 at the most in one piece: the machine's least
want(auto 37 38 unix 37)
want(auto 38 38 unix 38)
want(auto 38 37 unix "the guest's address space takes 38 bits at the least, and this host gives 37 (for a kit that runs on another machine: XSPE_HOST_SPACE_BITS=39)")
# not known: Android's least, elsewhere the console's as before
want(auto 37 0 android 37)
want(auto 37 0 win32 39)
# asked by the user
want(37 37 47 unix 37)
want(39 37 0 android 39)
want(39 37 38 unix "XSPE_GUEST_SPACE_BITS=39: this host gives a space of 38 bits at most (for a kit that runs on another machine: XSPE_HOST_SPACE_BITS=39)")
set(range "auto, or a number of bits from 37 (the machine's regions fit in no less) to 39 (the console's)")
want(36 37 47 unix "XSPE_GUEST_SPACE_BITS=36: ${range}")
want(40 37 47 unix "XSPE_GUEST_SPACE_BITS=40: ${range}")
want(all 37 47 unix "XSPE_GUEST_SPACE_BITS=all: ${range}")
# each machine that says a least says one that the choice can take
file(GLOB machines ${ROOT}/src/sys/*/machine.cmake)
foreach(m ${machines})
    file(STRINGS ${m} least REGEX "^ *set\\(XSPE_MACHINE_SPACE_LEAST ")
    foreach(l ${least})
        if(NOT l MATCHES "LEAST ([0-9]+)\\)" OR CMAKE_MATCH_1 LESS 33 OR CMAKE_MATCH_1 GREATER 39)
            message(SEND_ERROR "${m}: ${l}")
            math(EXPR bad "${bad} + 1")
        endif()
    endforeach()
endforeach()
if(bad EQUAL 0)
    message(STATUS "guest_space: PASS")
endif()
