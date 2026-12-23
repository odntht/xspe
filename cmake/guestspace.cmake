# SPDX-License-Identifier: GPL-3.0-or-later
# guestspace.cmake: the bits of a guest's 64-bit address space, for a host that cannot give the console's.
#
# Horizon's programs live in a space of 39 bits, 512 GiB, which the kit reserves whole (host-wmem-reserve). A host
# whose processes have 39 bits of addresses themselves (many ARM64 kernels: Android's, a Raspberry Pi 4's) has less
# than that free, and one with a limit on it too. Such a build takes the least space that its machine's regions fit in
# (XSPE_MACHINE_SPACE_LEAST, machine.cmake), and the guest is told the end of the space it has (GetInfo, params.lisp).
#
#   XSPE_GUEST_SPACE_BITS   auto (the default), or a number from the machine's least to 39
#   XSPE_HOST_SPACE_BITS    auto: what the building system gives (hostspace.c) for a native build, not known for a
#                           cross build; or a number: the largest N of which the host gives 2^N bytes and a page
#
# auto takes 39 where the host gives it. It takes the least where the host gives that and not 39, and on Android,
# whose kernels are not known when the kit is built. A cross build for another system keeps 39.
set(XSPE_GUEST_SPACE_FULL 39)
# the way out of a refusal by what the building system gives: the kit may run on another one
set(xspe_space_elsewhere "(for a kit that runs on another machine: XSPE_HOST_SPACE_BITS=${XSPE_GUEST_SPACE_FULL})")

# the bits a build takes -> OUT, and why -> OUT_why; or, refused, OUT_error (OUT is then 0).
# ASKED: auto or a number; LEAST: the machine's; HOST: the host's bits, or 0 when they are not known; PLATFORM
function(xspe_guest_space out asked least host platform)
    set(full ${XSPE_GUEST_SPACE_FULL})
    set(${out} 0 PARENT_SCOPE)
    set(${out}_error "" PARENT_SCOPE)
    set(${out}_why "" PARENT_SCOPE)
    if(NOT asked STREQUAL "auto")
        if(NOT asked MATCHES "^[1-9][0-9]*$" OR asked LESS least OR asked GREATER full)
            set(${out}_error "XSPE_GUEST_SPACE_BITS=${asked}: auto, or a number of bits from ${least} (the machine's regions fit in no less) to ${full} (the console's)" PARENT_SCOPE)
            return()
        endif()
        if(host GREATER 0 AND host LESS asked)
            set(${out}_error "XSPE_GUEST_SPACE_BITS=${asked}: this host gives a space of ${host} bits at most ${xspe_space_elsewhere}" PARENT_SCOPE)
            return()
        endif()
        set(${out} ${asked} PARENT_SCOPE)
        set(${out}_why "XSPE_GUEST_SPACE_BITS" PARENT_SCOPE)
        return()
    endif()
    if(host EQUAL 0 AND NOT platform STREQUAL "android")
        set(${out} ${full} PARENT_SCOPE)
        set(${out}_why "the console's; what the host gives is not known" PARENT_SCOPE)
    elseif(host EQUAL 0)
        set(${out} ${least} PARENT_SCOPE)
        set(${out}_why "the least the machine's regions fit in, not the console's ${full}: many Android kernels have ${full} bits for the whole process" PARENT_SCOPE)
    elseif(NOT host LESS full)
        set(${out} ${full} PARENT_SCOPE)
        set(${out}_why "the console's" PARENT_SCOPE)
    elseif(NOT host LESS least)
        set(${out} ${least} PARENT_SCOPE)
        set(${out}_why "the least the machine's regions fit in, not the console's ${full}: this host gives ${host}" PARENT_SCOPE)
    else()
        set(${out}_error "the guest's address space takes ${least} bits at the least, and this host gives ${host} ${xspe_space_elsewhere}" PARENT_SCOPE)
    endif()
endfunction()

# the largest N of which the building system gives 2^N bytes and a page -> OUT, 0 when nothing can say
function(xspe_host_space out)
    set(${out} 0 PARENT_SCOPE)
    if(NOT XSPE_PLATFORM STREQUAL "unix" OR CMAKE_CROSSCOMPILING)
        return()
    endif()
    set(cc ${CMAKE_C_COMPILER})
    if(CMAKE_C_COMPILER_ID STREQUAL "XCC" AND XSPE_BUILD_CC)
        set(cc ${XSPE_BUILD_CC})
    endif()
    set(bin ${CMAKE_BINARY_DIR}/gen/hostspace)
    file(MAKE_DIRECTORY ${CMAKE_BINARY_DIR}/gen)
    execute_process(COMMAND ${cc} -O1 -o ${bin} ${CMAKE_CURRENT_FUNCTION_LIST_DIR}/hostspace.c
        RESULT_VARIABLE rc ERROR_VARIABLE err OUTPUT_QUIET)
    if(rc EQUAL 0)
        execute_process(COMMAND ${bin} OUTPUT_VARIABLE n RESULT_VARIABLE rc OUTPUT_STRIP_TRAILING_WHITESPACE)
    endif()
    if(NOT rc EQUAL 0 OR NOT n MATCHES "^[1-9][0-9]*$")
        message(WARNING "hostspace.c did not say what address space this system gives (${rc}: ${n}${err}): not known")
        return()
    endif()
    set(${out} ${n} PARENT_SCOPE)
endfunction()
