# SPDX-License-Identifier: GPL-3.0-or-later
# lv2prog.cmake: a program for the PS3's GameOS, as clang and ld.lld make one: the flags the kit
# (cmake/lv2plat.cmake) and the tests' programs (tests/lv2) share, and the header of LV2's numbers.
# The code is big-endian 64-bit PowerPC of the ELFv2 ABI, freestanding, for the PPU: clang has no model of it (it
# takes -mcpu=ppc-cell-be and then ignores it), and the 970 has its instructions, VMX included. The program is a
# static ELF at the addresses of tools/ctil/resolute/lv2/lv2.ld, whose entry is start.c's. ld.lld links it, which
# takes ELFv1 objects too but branches to their descriptors (tools/ctil/resolute/lv2/lv2sc.h). No header of the
# building system's C library is read (-nostdlibinc): they are another machine's.
#   XSPE_LV2_CFLAGS             the compile flags
#   xspe_lv2_ldflags(OUT LD)    ld.lld's own flags, LD the linker script
#   xspe_lv2_nums(OUT SRC)      the files tools/isagen/buildgen.cmake reads to write lv2nums.h (tools/lv2/lv2nums.lisp)
#   xspe_lv2_lisp_host(OUT SRC)   the host functions in Lisp over LV2's calls, a host layer (src/os/lv2/host.lisp), and
#                               what it loads: for the C with -DCTIL_LV2_LISP_HOST
#   xspe_lv2_imports(OUT_INPUT SRC)   the files it reads to write lv2imp.S, the firmware functions that the program's C
#                               files declare (LV2_PRX), those files its setting callers (tools/lv2/lv2imp.lisp)
#   xspe_lv2_program(OUT CTIL CTIL_OPTS CC LLD SRC CFLAGS... -- SOURCES...)   in a script: OUT from SOURCES and
#                               start.c, lv2nums.h and lv2imp.S made beside it
# There is no C library, which __STDC_HOSTED__ 0 says to the files that ask, but not by -ffreestanding: that takes from
# the compiler what it knows of memcpy, trunc and the others too, and each word of guest memory is a memcpy of 4 bytes,
# which was then a call that copied byte by byte
set(XSPE_LV2_CFLAGS --target=powerpc64-unknown-none-elf -mabi=elfv2 -mcpu=970 -U__STDC_HOSTED__ -D__STDC_HOSTED__=0
    -Wno-builtin-macro-redefined -fno-pic -fno-stack-protector -ftls-model=local-exec -nostdlibinc)

function(xspe_lv2_ldflags out ld)
    # LV2 maps a program's segments in pages of 64 KiB
    set(${out} -static -nostdlib -T ${ld} -z max-page-size=0x10000 --orphan-handling=error PARENT_SCOPE)
endfunction()

function(xspe_lv2_nums out src)
    set(${out}
        ${src}/src/core/package.lisp ${src}/src/core/types.lisp ${src}/src/core/bits.lisp
        ${src}/src/lib/package.lisp ${src}/src/core/crypto/sha1.lisp
        ${src}/src/os/svcdef.lisp ${src}/src/os/lv2/package.lisp ${src}/src/os/lv2/svc.lisp
        ${src}/tools/lv2/lv2nums.lisp ${src}/src/sys/ps3/lv2/nid.lisp ${src}/src/sys/ps3/gen/funcs.lisp PARENT_SCOPE)
endfunction()

function(xspe_lv2_lisp_host out src)
    set(${out} ${src}/src/os/svcdef.lisp ${src}/src/os/lv2/package.lisp ${src}/src/os/lv2/svc.lisp
        ${src}/src/os/lv2/struct.lisp ${src}/src/hostisa/body.lisp ${src}/src/os/lv2/host.lisp PARENT_SCOPE)
endfunction()

function(xspe_lv2_imports out_input src)
    set(${out_input}
        ${src}/tools/isagen/core/package.lisp ${src}/tools/isagen/core/text.lisp
        ${src}/tools/lv2/lv2imp.lisp ${src}/src/sys/ps3/gen/funcs.lisp PARENT_SCOPE)
endfunction()

# one generated file in a script: OUT by buildgen.cmake from the files INPUT, with the setting NAME, a list of files, when
# NAME is not empty
function(xspe_lv2_generate out ctil ctil_opts src name files input)
    list(JOIN input "|" input)
    list(JOIN files "," files)
    set(sets)
    if(name)
        set(sets "-DSETS=${name}=${files}")
    endif()
    execute_process(COMMAND ${CMAKE_COMMAND} -DCTIL=${ctil} -DCTIL_OPTS=${ctil_opts} "-DINPUT=${input}"
            ${sets} -DOUT=${out} -P ${src}/tools/isagen/buildgen.cmake
        ERROR_VARIABLE err RESULT_VARIABLE rc)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "making ${out} failed (${rc}): ${err}")
    endif()
endfunction()

function(xspe_lv2_program out ctil ctil_opts cc lld src)
    set(flags)
    set(srcs ${src}/tools/ctil/resolute/lv2/start.c)
    set(in_src FALSE)
    foreach(a ${ARGN})
        if(a STREQUAL "--")
            set(in_src TRUE)
        elseif(in_src)
            list(APPEND srcs ${a})
        else()
            list(APPEND flags ${a})
        endif()
    endforeach()
    get_filename_component(dir ${out} DIRECTORY)
    xspe_lv2_nums(input ${src})
    xspe_lv2_generate(${dir}/lv2nums.h "${ctil}" "${ctil_opts}" ${src} "" "" "${input}")
    xspe_lv2_imports(input ${src})
    xspe_lv2_generate(${dir}/lv2imp.S "${ctil}" "${ctil_opts}" ${src} callers "${srcs}" "${input}")
    set(objs)
    foreach(s ${srcs} ${dir}/lv2imp.S)
        get_filename_component(b ${s} NAME_WE)
        set(o ${out}.${b}.o)
        execute_process(COMMAND ${cc} ${XSPE_LV2_CFLAGS} -std=c99 -O2 -Wall -Wextra -Werror ${flags}
                -I${src}/tools/ctil/resolute/lv2 -I${dir} -c ${s} -o ${o}
            OUTPUT_VARIABLE cout ERROR_VARIABLE cerr RESULT_VARIABLE rc)
        if(NOT rc EQUAL 0)
            message(FATAL_ERROR "compiling ${s} for LV2 failed (${rc}): ${cerr}${cout}")
        endif()
        list(APPEND objs ${o})
    endforeach()
    xspe_lv2_ldflags(ld ${src}/tools/ctil/resolute/lv2/lv2.ld)
    execute_process(COMMAND ${lld} ${ld} -o ${out} ${objs}
        OUTPUT_VARIABLE lout ERROR_VARIABLE lerr RESULT_VARIABLE rc)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "linking ${out} failed (${rc}): ${lerr}${lout}")
    endif()
    # whether a console takes it: the packer's question
    find_program(XSPE_PYTHON3 python3)
    if(XSPE_PYTHON3)
        execute_process(COMMAND ${XSPE_PYTHON3} ${src}/tools/lv2/lv2pack.py check ${out} RESULT_VARIABLE rc ERROR_VARIABLE err)
        if(NOT rc EQUAL 0)
            message(FATAL_ERROR "a console does not take it: ${err}")
        endif()
    endif()
endfunction()
