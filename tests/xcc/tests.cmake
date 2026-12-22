# SPDX-License-Identifier: GPL-3.0-or-later
# tools/xcc (-DXSPE_BUILD_XCC=ON), against golden files: the tree of a program of
# ours, a node a line with each expression's C type; a program it refuses;
# what each target decides (sizes, alignment, char, the types of the
# built-in headers), one file a target; and programs lowered to the C
# bitcode and run, each also built by the C compiler of the build.
if(XSPE_BUILD_XCC AND TARGET xcc)
    set(cc_t ${CMAKE_CURRENT_LIST_DIR})
    function(xspe_cc_test name mode input)
        add_test(NAME ${name}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:xcc> "-DMODE=${mode}" -DINPUT=${cc_t}/${input}
                -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/${name}.out
                -DSRC=${PROJECT_SOURCE_DIR} -DBIN=${PROJECT_BINARY_DIR} -DACCEPT=${XSPE_ACCEPT}
                -P ${PROJECT_SOURCE_DIR}/tests/golden.cmake)
        set_tests_properties(${name} PROPERTIES LABELS golden)
    endfunction()
    xspe_cc_test(xcc_tree --tree tree.c)
    xspe_cc_test(xcc_refuse --tree refuse.c)
    xspe_cc_test(xcc_options "-D WIDTH=3 -DFLAG -I ${cc_t}/inc --tree" options.c)
    # the POSIX declarations of ctil's unix path: each call a name no file defines
    xspe_cc_test(xcc_posix "-t x86_64-sysv -k --bitcode" posix.c)
    add_test(NAME xcc_posix_resolute
        COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${PROJECT_SOURCE_DIR}
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_posix_resolute -P ${cc_t}/posix_resolute.cmake)
    add_test(NAME xcc_packed
        COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCC=${CMAKE_C_COMPILER}
            "-DCORE=${XSPE_CORE}" "-DCBC=${XSPE_CBC}" -DSRC=${PROJECT_SOURCE_DIR}
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_packed -P ${cc_t}/packed.cmake)
    foreach(target x86_64-sysv aarch64-aapcs mipsel-o32 arm-aapcs i386-sysv)
        string(REPLACE "-" "_" cc_target_id ${target})
        xspe_cc_test(xcc_layout_${cc_target_id} "-t ${target} --tree" layout.c)
    endforeach()
    # the lowering: a small program's words, a word a line; a program it
    # refuses; and lower.c run by the C bitcode's interpreter for each target,
    # from the image xcc writes at build time (the values are those a C
    # compiler gives for the same file)
    xspe_cc_test(xcc_bitcode "-t x86_64-sysv --bitcode" small.c)
    xspe_cc_test(xcc_lower_refuse --bitcode nolower.c)
    # -k: every refusal and every name no file defines, then the count;
    # one file given twice is two that define the same names
    xspe_cc_test(xcc_keep_going "-k --bitcode" nolower.c)
    xspe_cc_test(xcc_undefined "-k --bitcode" undef.c)
    xspe_cc_test(xcc_defined_twice "--bitcode ${cc_t}/undef.c" undef.c)
    set(cc_images)
    foreach(target x86_64-sysv aarch64-aapcs mipsel-o32 arm-aapcs)
        string(REPLACE "-" "_" cc_target_id ${target})
        set(cc_image ${CMAKE_CURRENT_BINARY_DIR}/xcc_run_${cc_target_id}.lisp)
        add_custom_command(OUTPUT ${cc_image}
            COMMAND xcc -t ${target} --lisp -o ${cc_image} ${cc_t}/lower.c
            DEPENDS xcc ${cc_t}/lower.c
            COMMENT "xcc: tests/xcc/lower.c as bitcode for ${target}"
            VERBATIM)
        list(APPEND cc_images ${cc_image})
        xspe_eval_test(xcc_run_${cc_target_id} ${XSPE_CORE} ${XSPE_CBC} ${cc_image} ${cc_t}/lower.lisp)
    endforeach()
    # the same program with each object in the frame (--frame): the lowering
    # without the assignment of registers gives the same answers
    set(cc_image ${CMAKE_CURRENT_BINARY_DIR}/xcc_run_frame.lisp)
    add_custom_command(OUTPUT ${cc_image}
        COMMAND xcc --frame --lisp -o ${cc_image} ${cc_t}/lower.c
        DEPENDS xcc ${cc_t}/lower.c
        COMMENT "xcc: tests/xcc/lower.c as bitcode, objects in the frame"
        VERBATIM)
    list(APPEND cc_images ${cc_image})
    xspe_eval_test(xcc_run_frame ${XSPE_CORE} ${XSPE_CBC} ${cc_image} ${cc_t}/lower.lisp)
    find_package(Threads REQUIRED)
    # a program of one or more files, x86_64-sysv, run two ways against one
    # golden file: check(k) in the C bitcode's interpreter (run.lisp), and
    # the same files built by the C compiler of the build with driver.c, on
    # an x86-64 build machine (whose ABI is the target's)
    # a file named libc/F is xcc's C library's tools/xcc/libc/F, lowered with
    # the program; the native build takes the host's C library instead.
    # XCC_ONLY: no native build (the program calls the bitcode's own sys)
    # NO_KIT: no run on the kit of XSPE_MACHINE=cbc (the program stands in for a part of the library)
    # NATIVE_ONLY: only the native build and the ahead-of-time one (the program calls the host by name, which only
    # --native lowers)
    macro(xcc_program name)
        set(cc_srcs)
        set(cc_lib)
        set(cc_native ON)
        set(cc_kit ON)
        set(cc_lowered ON)
        foreach(f ${ARGN})
            if(f STREQUAL "XCC_ONLY")
                set(cc_native OFF)
            elseif(f STREQUAL "NO_KIT")
                set(cc_kit OFF)
            elseif(f STREQUAL "NATIVE_ONLY")
                set(cc_lowered OFF)
            elseif(f MATCHES "^libc/")
                list(APPEND cc_lib ${PROJECT_SOURCE_DIR}/tools/xcc/${f})
            else()
                list(APPEND cc_srcs ${cc_t}/${f})
            endif()
        endforeach()
        if(cc_lowered)
            set(cc_image ${CMAKE_CURRENT_BINARY_DIR}/xcc_${name}.lisp)
            add_custom_command(OUTPUT ${cc_image} ${CMAKE_CURRENT_BINARY_DIR}/xcc_${name}.bin
                COMMAND xcc --lisp -o ${cc_image} --image ${CMAKE_CURRENT_BINARY_DIR}/xcc_${name}.bin
                    ${cc_srcs} ${cc_lib}
                DEPENDS xcc ${cc_srcs} ${cc_lib}
                COMMENT "xcc: tests/xcc ${ARGN} as bitcode"
                VERBATIM)
            list(APPEND cc_images ${cc_image})
            # lowered to C by ctil and run, the words read from their file: the
            # evaluator runs the bitcode at some 20,000 instructions a second,
            # which the library's tests outgrow
            xspe_lower_run(xcc_${name} xcc_${name} ${XSPE_CORE} ${XSPE_CBC}
                ${PROJECT_SOURCE_DIR}/src/lib/package.lisp ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp
                ${cc_image} ${cc_t}/runfile.lisp NO_ECL)
        endif()
        if(cc_native AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
            add_executable(xcc_${name}_cc ${cc_t}/driver.c ${cc_srcs})
            target_compile_options(xcc_${name}_cc PRIVATE -w)
            target_link_libraries(xcc_${name}_cc PRIVATE m Threads::Threads)
            # FreeBSD's C library answers some cases another way than glibc and ours: these programs, built with
            # it, have a golden of their own there, with every line. The differences are the library's to
            # choose (errno after a strtol that converts nothing, qsort's order of equal keys, the first digit
            # of %a, the payload of nan(chars), strerror's texts and numbers) but for one of scanf's: its
            # golden holds FreeBSD's bug, so that a fixed FreeBSD shows as a failure. C11 7.21.6.2p9 makes an
            # input item the longest matching sequence; its vfscanf.c cuts a number at 512 characters
            # (BUF 513), so check 7's field of 606 is read as two.
            set(cc_golden ${XSPE_GOLDEN_DIR}/xcc_${name}.out)
            if(CMAKE_SYSTEM_NAME STREQUAL "FreeBSD" AND "${name}" MATCHES "^(libc|printf|strtod|scanf|unistd)$")
                set(cc_golden ${XSPE_GOLDEN_DIR}/xcc_${name}.freebsd.out)
            endif()
            add_test(NAME xcc_${name}_cc
                COMMAND ${CMAKE_COMMAND} -DPROG=$<TARGET_FILE:xcc_${name}_cc>
                    -DEXPECTED=${cc_golden} -P ${cc_t}/native.cmake)
            set_tests_properties(xcc_${name}_cc PROPERTIES LABELS golden)
        endif()
        # in a build of the C bitcode's own machine (XSPE_MACHINE=cbc), a third way: the files with
        # driver.c and the library's start, stdio and system calls as one program (xcc --exe), run by
        # the kit, recompiled
        if(cc_kit AND cc_lowered AND XSPE_MACHINE STREQUAL "cbc" AND TARGET ${XSPE_PREFIX})
            set(cc_kit_lib ${cc_lib})
            foreach(f start.c stdio.c sys.c malloc.c string.c ctype.c stdlib.c)
                list(APPEND cc_kit_lib ${PROJECT_SOURCE_DIR}/tools/xcc/libc/${f})
            endforeach()
            list(REMOVE_DUPLICATES cc_kit_lib)
            set(cc_exe ${CMAKE_CURRENT_BINARY_DIR}/xcc_${name}.exe)
            add_custom_command(OUTPUT ${cc_exe}
                COMMAND xcc --exe ${cc_exe} ${cc_t}/driver.c ${cc_srcs} ${cc_kit_lib}
                DEPENDS xcc ${cc_t}/driver.c ${cc_srcs} ${cc_kit_lib}
                COMMENT "xcc: tests/xcc ${ARGN} with driver.c as a program for the kit"
                VERBATIM)
            list(APPEND cc_images ${cc_exe})
            add_test(NAME xcc_${name}_kit
                COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DIMAGE=${cc_exe}
                    -DEXPECTED=${XSPE_GOLDEN_DIR}/xcc_${name}.out -P ${cc_t}/kit.cmake)
            set_tests_properties(xcc_${name}_kit PROPERTIES LABELS golden TIMEOUT 600)
        endif()
        # ahead of time (tools/cbcaot): the kit's program made with --native, its blocks an object that
        # links with the runtime, run as a binary of its own
        if(cc_kit AND TARGET cbcaot)
            set(cc_aot_lib ${cc_lib})
            foreach(f start.c stdio.c sys.c malloc.c string.c ctype.c stdlib.c)
                list(APPEND cc_aot_lib ${PROJECT_SOURCE_DIR}/tools/xcc/libc/${f})
            endforeach()
            list(REMOVE_DUPLICATES cc_aot_lib)
            set(cc_aot ${CMAKE_CURRENT_BINARY_DIR}/xcc_${name}_aot.exe)
            add_custom_command(OUTPUT ${cc_aot}
                COMMAND xcc --native --exe ${cc_aot} ${cc_t}/driver.c ${cc_srcs} ${cc_aot_lib}
                DEPENDS xcc ${cc_t}/driver.c ${cc_srcs} ${cc_aot_lib}
                COMMENT "xcc: tests/xcc ${ARGN} with driver.c as a native program for cbcaot"
                VERBATIM)
            list(APPEND cc_images ${cc_aot})
            add_test(NAME xcc_${name}_aot
                COMMAND ${CMAKE_COMMAND} -DCBCAOT=$<TARGET_FILE:cbcaot> -DRT=$<TARGET_FILE:cbcaot_rt>
                    -DCC=${CMAKE_C_COMPILER} -DIMAGE=${cc_aot} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_${name}_aot
                    -DEXPECTED=${XSPE_GOLDEN_DIR}/xcc_${name}.out "-DEXEC_REFUSED=${cc_exec_refused_${name}}"
                    -P ${cc_t}/aot.cmake)
            set_tests_properties(xcc_${name}_aot PROPERTIES LABELS golden TIMEOUT 300)
        endif()
    endmacro()
    # an image the host enters through its thunks (tools/cbcaot): aotlib.c with aothost.c, a resolute whose
    # main calls the image's kit_main, as a kit's C would be
    if(TARGET cbcaot)
        if(WIN32 OR XSPE_PLATFORM STREQUAL "win32")
            add_library(xcc_aot_resolute STATIC ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/win32/win32.c
                ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix/media.c)
            target_include_directories(xcc_aot_resolute PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common
                ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/win32 ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix
                ${XSPE_GEN_DIR})
        else()
            add_library(xcc_aot_resolute STATIC ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix/unix.c
                ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix/media.c ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix/oss.c)
            target_include_directories(xcc_aot_resolute PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common
                ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix ${XSPE_GEN_DIR})
        endif()
        target_compile_definitions(xcc_aot_resolute PRIVATE CTIL_PREFIX=${XSPE_PREFIX}
            "CTIL_ENV_PREFIX=\"${xspe_env_prefix}_\"")
        add_test(NAME xcc_aotlib
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot>
                -DLIB=$<TARGET_FILE:cbcaot_lib> -DRESOLUTE=$<TARGET_FILE:xcc_aot_resolute> -DCC=${CMAKE_C_COMPILER}
                -DSRC=${cc_t} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_aotlib -DNM=${CMAKE_NM}
                -DEXPECTED=${XSPE_GOLDEN_DIR}/xcc_aotlib.out -P ${cc_t}/aotlib.cmake)
        set_tests_properties(xcc_aotlib PROPERTIES LABELS golden TIMEOUT 300)
        # the same with a function of seven integer arguments given to the host, whose call is refused by name
        add_test(NAME xcc_aotlib_noway
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot>
                -DLIB=$<TARGET_FILE:cbcaot_lib> -DRESOLUTE=$<TARGET_FILE:xcc_aot_resolute> -DCC=${CMAKE_C_COMPILER}
                -DSRC=${cc_t} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_aotlib_noway -DDEFINE=AOT_NO_WAY -DSTATUS=3
                "-DMATCH=pointer to one word 2\ncbcaot: the host called aot_sum7 at 0x[0-9a-f]+, whose signature [iw]:iiiiiii passes the seventh of its 7 integer arguments on the stack, which no way in reads\n$"
                -P ${cc_t}/aotlib.cmake)
        set_tests_properties(xcc_aotlib_noway PROPERTIES LABELS golden TIMEOUT 300)
        # the unix resolute's header built by xcc, its image entered by the resolute's own main: the host's
        # thread-local objects a kit's C reaches, from host threads at once, and a host function that takes
        # and gives structs (resolute.c)
        add_test(NAME xcc_resolute
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot>
                -DLIB=$<TARGET_FILE:cbcaot_lib> -DRESOLUTE=$<TARGET_FILE:xcc_aot_resolute> -DCC=${CMAKE_C_COMPILER}
                -DSRC=${cc_t} -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DGEN=${XSPE_GEN_DIR}
                -DPREFIX=${XSPE_PREFIX} -DENV=${xspe_env_prefix}_ -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_resolute
                -DEXPECTED=${XSPE_GOLDEN_DIR}/xcc_resolute.out -P ${cc_t}/resolute.cmake)
        set_tests_properties(xcc_resolute PROPERTIES LABELS golden TIMEOUT 300)
        add_test(NAME xcc_runtime_dispatch
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot>
                -DRT=$<TARGET_FILE:cbcaot_rt> -DLIB=$<TARGET_FILE:cbcaot_lib> -DCC=${CMAKE_C_COMPILER}
                -DSRC=${PROJECT_SOURCE_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_runtime_dispatch
                -P ${cc_t}/runtime_dispatch.cmake)
        set_tests_properties(xcc_runtime_dispatch PROPERTIES TIMEOUT 300)
        # programs ahead of time alone, with the library (their memory is the host's, past what the
        # bitcode's own machine and its interpreter have): xcc_<name>_aot against golden/xcc_<name>.out, any
        # further arguments given to xcc
        macro(xcc_aot_only name file)
            set(cc_only_files ${cc_t}/${file})
            foreach(f start.c stdio.c sys.c malloc.c string.c ctype.c stdlib.c)
                list(APPEND cc_only_files ${PROJECT_SOURCE_DIR}/tools/xcc/libc/${f})
            endforeach()
            set(cc_only ${CMAKE_CURRENT_BINARY_DIR}/xcc_${name}_aot.exe)
            add_custom_command(OUTPUT ${cc_only}
                COMMAND xcc --native --exe ${cc_only} ${ARGN} ${cc_only_files}
                DEPENDS xcc ${cc_only_files}
                COMMENT "xcc: tests/xcc/${file} as a native program for cbcaot"
                VERBATIM)
            list(APPEND cc_images ${cc_only})
            add_test(NAME xcc_${name}_aot
                COMMAND ${CMAKE_COMMAND} -DCBCAOT=$<TARGET_FILE:cbcaot> -DRT=$<TARGET_FILE:cbcaot_rt>
                    -DCC=${CMAKE_C_COMPILER} -DIMAGE=${cc_only} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_${name}_aot
                    -DEXPECTED=${XSPE_GOLDEN_DIR}/xcc_${name}.out "-DEXEC_REFUSED=${cc_exec_refused_${name}}"
                    -P ${cc_t}/aot.cmake)
            set_tests_properties(xcc_${name}_aot PROPERTIES LABELS golden TIMEOUT 300)
        endmacro()
        # a freed large block's memory goes back to the host (unmap.c reads Linux's /proc)
        if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
            xcc_aot_only(unmap unmap.c)
        endif()
        # middle-sized blocks taken and freed by the million within the addresses map has
        xcc_aot_only(churn churn.c)
        # floats worked out right before a call of the host, whose functions --exec has no linker to give
        set(cc_exec_refused_host_float floorf floor fmodf)
        xcc_aot_only(host_float host_float.c)
        # the allocator's slab table at a small limit
        xcc_aot_only(mallocmax mallocmax.c -DXCC_MALLOC_SLABS=8)
    endif()
    xcc_program(agg agg.c)
    xcc_program(builtins builtins.c)
    xcc_program(flt flt.c)
    xcc_program(vararg vararg.c libc/string.c)
    xcc_program(statics statics.c)
    # what cbcaot's aotopt (src/rec/aot.lisp) changes in a block, each answer the C compiler's
    xcc_program(aotopt aotopt.c)
    # calls lowered in place (lower.c, "inlining"), each answer a call's; the listing without the call
    xcc_program(inline inline.c)
    if(TARGET cbcaot)
        add_test(NAME xcc_inline_few
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCC=${CMAKE_C_COMPILER} -DSRC=${cc_t}/inline_few.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_inline_few -P ${cc_t}/inline_few.cmake)
    endif()
    add_test(NAME xcc_inline_listing
        COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t} -P ${cc_t}/inline.cmake)
    # offsets taken by the loads and stores, constants folded, masks as zero-extensions (lower.c, addr_off and
    # gen), each answer the C compiler's; the listing with the folded words
    xcc_program(fold fold.c)
    add_test(NAME xcc_fold_listing
        COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t} -P ${cc_t}/fold.cmake)
    xcc_program(link link_a.c link_b.c)
    xcc_program(libc libc.c libc/string.c libc/ctype.c libc/stdlib.c)
    xcc_program(libc_ext libc_ext.c libc/proc.c libc/pthread.c libc/stdio.c libc/sys.c libc/malloc.c libc/string.c
        libc/ctype.c libc/stdlib.c)
    # NO_KIT: its own __xcc_pages stands for libc/sys.c's, which the kit's program holds
    xcc_program(malloc malloc.c libc/malloc.c libc/string.c libc/ctype.c libc/stdlib.c NO_KIT)
    xcc_program(sys sys.c libc/sys.c libc/stdio.c libc/malloc.c libc/string.c libc/ctype.c libc/stdlib.c XCC_ONLY)
    xcc_program(printf printf.c libc/stdio.c libc/sys.c libc/malloc.c libc/string.c libc/ctype.c libc/stdlib.c)
    xcc_program(strtod strtod.c libc/strtod.c libc/string.c libc/ctype.c libc/stdlib.c)
    xcc_program(scanf scanf.c libc/scanf.c libc/strtod.c libc/stdio.c libc/sys.c libc/malloc.c libc/string.c
        libc/ctype.c libc/stdlib.c)
    xcc_program(errno errno.c libc/stdio.c libc/sys.c libc/malloc.c libc/string.c libc/ctype.c libc/stdlib.c
        NATIVE_ONLY)
    xcc_program(fork fork.c libc/stdio.c libc/sys.c libc/malloc.c libc/string.c libc/ctype.c libc/stdlib.c NATIVE_ONLY)
    xcc_program(unistd unistd.c libc/sys.c libc/stdio.c libc/malloc.c libc/string.c libc/ctype.c libc/stdlib.c)
    xcc_program(jmp jmp.c)
    # 1 MiB and 8000 bytes nothing initialises: the image file stays under 64 KiB
    xcc_program(bss bss.c)
    # calls of the host with --native: hcall and the host table, a second
    # signature refused by name, no host without --native
    add_test(NAME xcc_hostcall
        COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${PROJECT_SOURCE_DIR} -P ${cc_t}/hostcall.cmake)
    # the cc command line (tools/xcc/README.md, "The cc command line"): -c objects read as one program give the
    # files' words, -E, -std=, -U, -MD, and each flag that xcc does not take yet refused by name
    add_test(NAME xcc_ccline
        COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${PROJECT_SOURCE_DIR}
            -DINC=${PROJECT_BINARY_DIR}/tools/xcc/gen
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_ccline -P ${cc_t}/ccline.cmake)
    add_test(NAME xcc_warn
        COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${PROJECT_SOURCE_DIR}
            -DGEN=${PROJECT_BINARY_DIR}/tools/xcc/gen -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_warn -P ${cc_t}/warn.cmake)
    # the link (tools/xcc/README.md, "The link"): a program and xcc's C library to the image cbcaot --exec takes,
    # with cbcstub.sh for that cbcaot (xcc_exec runs the real one)
    if(NOT WIN32)
        add_test(NAME xcc_cclink
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSTUB=${cc_t}/cbcstub.sh -DSRC=${PROJECT_SOURCE_DIR}
                -DAR=${CMAKE_AR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_cclink -P ${cc_t}/cclink.cmake)
    endif()
    # xcc -o with the real cbcaot (L1): an executable that cbcaot writes, with no linker and no C compiler
    if(TARGET cbcaot)
        if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|amd64|AMD64)$")
            add_test(NAME xcc_fence
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot> -DSRC=${cc_t}/fence.c
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_fence -P ${cc_t}/fence.cmake)
        endif()
        add_test(NAME xcc_cas128_wait
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}/cas128_wait.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_cas128_wait -P ${cc_t}/cas128_wait.cmake)
        if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
            set(cc_consttab_cross)
            if(TARGET cbcaot_a64)
                list(APPEND cc_consttab_cross "-DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64>")
            endif()
            if(TARGET cbcaot_rv64)
                list(APPEND cc_consttab_cross "-DCBCAOT_RV64=$<TARGET_FILE:cbcaot_rv64>")
            endif()
            add_test(NAME xcc_consttab_lut
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> ${cc_consttab_cross}
                    -DSRC=${PROJECT_SOURCE_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_consttab_lut
                    -P ${cc_t}/consttab_lut.cmake)
        endif()
        if(NOT WIN32)
            add_test(NAME xcc_dead_gc
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSTUB=${cc_t}/cbcstub.sh
                    -DINC=${PROJECT_SOURCE_DIR}/tools/cbcaot -DSRC=${cc_t}/dead_gc.c
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_dead_gc -P ${cc_t}/dead_gc.cmake)
        endif()
        set(cc_dwarf_extra)
        if(TARGET cbcaot_a64)
            list(APPEND cc_dwarf_extra "-DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64>" "-DREPO_SRC=${PROJECT_SOURCE_DIR}")
        endif()
        add_test(NAME xcc_dwarf
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}/dwarf.c
                ${cc_dwarf_extra} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_dwarf -P ${cc_t}/dwarf.cmake)
        if(CMAKE_SYSTEM_NAME STREQUAL "Linux" AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|amd64|AMD64)$")
            foreach(mode custom system)
                add_test(NAME xcc_dynelf_${mode}
                    COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCC=${CMAKE_C_COMPILER}
                        -DMODE=${mode} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_dynelf_${mode}
                        -P ${cc_t}/dynelf.cmake)
            endforeach()
        endif()
        add_test(NAME xcc_exec
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}/exec.c -DSTART=${cc_t}/start.c
                -DDATAPAGE=${cc_t}/datapage.c -DPOSIX=${cc_t}/process.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_exec -P ${cc_t}/exec.cmake)
        if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
            set(cc_fpres_cross)
            if(TARGET cbcaot_a64)
                list(APPEND cc_fpres_cross "-DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64>")
            endif()
            if(TARGET cbcaot_rv64)
                list(APPEND cc_fpres_cross "-DCBCAOT_RV64=$<TARGET_FILE:cbcaot_rv64>")
            endif()
            # a register that is a float in a loop and an integer word's result after it
            set(cc_float_home)
            if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|amd64|AMD64)$")
                list(APPEND cc_float_home -DBASELINE=x86-64)
            endif()
            add_test(NAME xcc_float_home
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> ${cc_float_home} -DSRC=${cc_t}/float_home.c
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_float_home -P ${cc_t}/float_home.cmake)
            # random words of the bitcode through cbcaot, against words.py's own evaluation of them, and random programs of
            # floats with host calls and loop idioms, against the build's C compiler (randfloat.py): for the build's
            # processor and for the baseline one (SSE2, two-address float words)
            find_package(Python3 COMPONENTS Interpreter QUIET)
            if(Python3_Interpreter_FOUND AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|amd64|AMD64)$")
                foreach(cpu host baseline)
                    set(cc_words_cpu --march=native)
                    if(cpu STREQUAL "baseline")
                        set(cc_words_cpu --march=x86-64)
                    endif()
                    add_test(NAME xcc_words_${cpu}
                        COMMAND ${Python3_EXECUTABLE} -B ${cc_t}/words.py $<TARGET_FILE:xcc>
                            ${PROJECT_SOURCE_DIR}/tools/xcc/libc $<TARGET_FILE:cbcaot> $<TARGET_FILE:cbcaot_rt>
                            ${CMAKE_C_COMPILER} ${CMAKE_CURRENT_BINARY_DIR}/xcc_words_${cpu} 40 ${cc_words_cpu})
                    add_test(NAME xcc_randfloat_${cpu}
                        COMMAND ${Python3_EXECUTABLE} -B ${cc_t}/randfloat.py $<TARGET_FILE:xcc>
                            ${PROJECT_SOURCE_DIR}/tools/xcc/libc $<TARGET_FILE:cbcaot> $<TARGET_FILE:cbcaot_rt>
                            ${CMAKE_C_COMPILER} ${CMAKE_CURRENT_BINARY_DIR}/xcc_randfloat_${cpu} 1 30 ${cc_words_cpu})
                endforeach()
                # and of small structs and unions, whose code does not depend on the processor
                add_test(NAME xcc_randstruct
                    COMMAND ${Python3_EXECUTABLE} -B ${cc_t}/randstruct.py $<TARGET_FILE:xcc>
                        ${PROJECT_SOURCE_DIR}/tools/xcc/libc $<TARGET_FILE:cbcaot> $<TARGET_FILE:cbcaot_rt>
                        ${CMAKE_C_COMPILER} ${CMAKE_CURRENT_BINARY_DIR}/xcc_randstruct 1 40 --march=native)
            endif()
            add_test(NAME xcc_fp_loop_res
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> ${cc_fpres_cross}
                    -DLIBC=${PROJECT_SOURCE_DIR}/tools/xcc/libc -DSRC=${cc_t}/fp_loop_res.c
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_fp_loop_res -P ${cc_t}/fp_loop_res.cmake)
            set(cc_idiom_extra "-DCBCAOT=$<TARGET_FILE:cbcaot>")
            if(TARGET cbcaot_a64)
                list(APPEND cc_idiom_extra "-DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64>")
            endif()
            if(TARGET cbcaot_rv64)
                list(APPEND cc_idiom_extra "-DCBCAOT_RV64=$<TARGET_FILE:cbcaot_rv64>")
            endif()
            get_filename_component(cc_c_dir "${CMAKE_C_COMPILER}" DIRECTORY)
            find_program(XSPE_LLVM_OBJDUMP NAMES llvm-objdump llvm-objdump-23 HINTS "${cc_c_dir}")
            if(XSPE_LLVM_OBJDUMP)
                list(APPEND cc_idiom_extra "-DOBJDUMP=${XSPE_LLVM_OBJDUMP}")
            endif()
            add_test(NAME xcc_idiom_synth
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> ${cc_idiom_extra}
                    -DLIBC=${PROJECT_SOURCE_DIR}/tools/xcc/libc -DSRC=${cc_t}/idiom_synth.c
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_idiom_synth -P ${cc_t}/idiom_synth.cmake)
        endif()
        add_test(NAME xcc_goto_loop
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCC=${CMAKE_C_COMPILER} -DSRC=${cc_t}/goto_loop.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_goto_loop -P ${cc_t}/goto_loop.cmake)
        add_test(NAME xcc_itimer_stat_dir
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}/itimer_stat_dir.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_itimer_stat_dir -P ${cc_t}/itimer_stat_dir.cmake)
        if(CMAKE_SYSTEM_NAME STREQUAL "Linux" AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|amd64|AMD64)$")
            set(cc_callargs_extra)
            if(XSPE_LLVM_OBJDUMP)
                list(APPEND cc_callargs_extra "-DOBJDUMP=${XSPE_LLVM_OBJDUMP}")
            endif()
            add_test(NAME xcc_callargs
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot> ${cc_callargs_extra}
                    -DLIBC=${PROJECT_SOURCE_DIR}/tools/xcc/libc -DSRC=${cc_t}/callargs.c
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_callargs -P ${cc_t}/callargs.cmake)
            if(XSPE_LLVM_OBJDUMP)
                add_test(NAME xcc_chains
                    COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot> -DCC=${CMAKE_C_COMPILER}
                        -DOBJDUMP=${XSPE_LLVM_OBJDUMP} -DPYTHON=${Python3_EXECUTABLE} -DLIBC=${PROJECT_SOURCE_DIR}/tools/xcc/libc
                        -DSRC=${cc_t}/chains.c -DCHECK=${cc_t}/chains.py -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_chains
                        -P ${cc_t}/chains.cmake)
                if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|amd64|AMD64)$")
                    add_test(NAME xcc_callresult
                        COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot> -DCC=${CMAKE_C_COMPILER}
                            -DOBJDUMP=${XSPE_LLVM_OBJDUMP} -DLIBC=${PROJECT_SOURCE_DIR}/tools/xcc/libc -DSRC=${cc_t}/callresult.c
                            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_callresult -P ${cc_t}/callresult.cmake)
                    set(cc_switches_cross)
                    if(TARGET cbcaot_a64)
                        list(APPEND cc_switches_cross "-DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64>")
                    endif()
                    add_test(NAME xcc_switches
                        COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot> -DCC=${CMAKE_C_COMPILER}
                            -DOBJDUMP=${XSPE_LLVM_OBJDUMP} -DPYTHON=${Python3_EXECUTABLE}
                            -DLIBC=${PROJECT_SOURCE_DIR}/tools/xcc/libc -DSRC=${cc_t}/switches.c -DCHECK=${cc_t}/switches.py
                            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_switches ${cc_switches_cross} -P ${cc_t}/switches.cmake)
                    add_test(NAME xcc_switchgen
                        COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCC=${CMAKE_C_COMPILER} -DPYTHON=${Python3_EXECUTABLE}
                            -DGEN=${cc_t}/switchgen.py -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_switchgen -P ${cc_t}/switchgen.cmake)
                endif()
            endif()
            set(cc_callframe_cross)
            if(TARGET cbcaot_a64)
                list(APPEND cc_callframe_cross "-DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64>")
            endif()
            if(TARGET cbcaot_rv64)
                list(APPEND cc_callframe_cross "-DCBCAOT_RV64=$<TARGET_FILE:cbcaot_rv64>")
            endif()
            add_test(NAME xcc_callframe
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot> ${cc_callframe_cross}
                    -DLIBC=${PROJECT_SOURCE_DIR}/tools/xcc/libc -DSRC=${cc_t}/callframe.c
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_callframe -P ${cc_t}/callframe.cmake)
            set_tests_properties(xcc_callframe PROPERTIES TIMEOUT 300)
        endif()
        add_test(NAME xcc_kit_subleq
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot>
                -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DSRC=${PROJECT_SOURCE_DIR}
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_kit_subleq -P ${cc_t}/kit_subleq.cmake)
        add_test(NAME xcc_frame
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}/frame.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_frame -P ${cc_t}/frame.cmake)
        if(XSPE_LLVM_OBJDUMP AND CMAKE_SYSTEM_NAME STREQUAL "Linux" AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64)$")
            add_test(NAME xcc_coldblocks
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot> -DOBJDUMP=${XSPE_LLVM_OBJDUMP}
                    -DLIBC=${PROJECT_SOURCE_DIR}/tools/xcc/libc -DSRC=${cc_t}/coldblocks.c
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_coldblocks -P ${cc_t}/coldblocks.cmake)
        endif()
        add_test(NAME xcc_frame_values
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCC=${CMAKE_C_COMPILER} -DSRC=${cc_t}/frame_values.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_frame_values -P ${cc_t}/frame_values.cmake)
        add_test(NAME xcc_tail
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCC=${CMAKE_C_COMPILER} -DSRC=${cc_t}/tail.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_tail -P ${cc_t}/tail.cmake)
        add_test(NAME xcc_constant_saves
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCC=${CMAKE_C_COMPILER} -DSRC=${cc_t}/constant_saves.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_constant_saves -P ${cc_t}/constant_saves.cmake)
        add_test(NAME xcc_noreturn
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DLIBC=${PROJECT_SOURCE_DIR}/tools/xcc/libc
                -DSRC=${cc_t}/noreturn.c -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_noreturn -P ${cc_t}/noreturn.cmake)
        add_test(NAME xcc_ldsink
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCC=${CMAKE_C_COMPILER} -DSRC=${cc_t}
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_ldsink -P ${cc_t}/ldsink.cmake)
        add_test(NAME xcc_mainret
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}/mainret.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_mainret -P ${cc_t}/mainret.cmake)
        find_package(Python3 COMPONENTS Interpreter QUIET)
        if(Python3_Interpreter_FOUND)
            add_test(NAME xcc_randprog
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCC=${CMAKE_C_COMPILER}
                    -DPYTHON=${Python3_EXECUTABLE} -DGEN=${cc_t}/randprog.py
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_randprog -P ${cc_t}/randprog.cmake)
        endif()
        add_test(NAME xcc_local_color
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}/local_color.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_local_color -P ${cc_t}/local_color.cmake)
        if(CMAKE_SYSTEM_NAME STREQUAL "Linux" AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64)$")
            set(cc_cost_extra)
            if(XSPE_LLVM_OBJDUMP)
                list(APPEND cc_cost_extra "-DOBJDUMP=${XSPE_LLVM_OBJDUMP}")
            endif()
            add_test(NAME xcc_native_cost
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot> ${cc_cost_extra}
                    -DLIBC=${PROJECT_SOURCE_DIR}/tools/xcc/libc -DSRC=${cc_t}/native_cost.c
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_native_cost -P ${cc_t}/native_cost.cmake)
        endif()
        add_test(NAME xcc_range
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCC=${CMAKE_C_COMPILER} -DSRC=${cc_t}/range.c
                -DFRAME=${cc_t}/range_frame.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_range -P ${cc_t}/range.cmake)
        add_test(NAME xcc_switch
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCC=${CMAKE_C_COMPILER} -DSRC=${cc_t}/switch.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_switch -P ${cc_t}/switch.cmake)
        add_test(NAME xcc_thread
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCC=${CMAKE_C_COMPILER} -DSRC=${cc_t}/thread.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_thread -P ${cc_t}/thread.cmake)
        if(CMAKE_SYSTEM_NAME STREQUAL "Linux" AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64)$")
            set(cc_regs_extra)
            if(XSPE_LLVM_OBJDUMP)
                list(APPEND cc_regs_extra "-DOBJDUMP=${XSPE_LLVM_OBJDUMP}")
            endif()
            add_test(NAME xcc_native_regs
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot> ${cc_regs_extra}
                    -DLIBC=${PROJECT_SOURCE_DIR}/tools/xcc/libc -DSRC=${cc_t}/native_regs.c
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_native_regs -P ${cc_t}/native_regs.cmake)
        endif()
        add_test(NAME xcc_opt
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCC=${CMAKE_C_COMPILER}
                -DSRC=${cc_t}/opt.c -DSMALL=${cc_t}/small.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_opt -P ${cc_t}/opt.cmake)
        if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
            find_package(Python3 COMPONENTS Interpreter QUIET)
            if(Python3_Interpreter_FOUND)
                set(cc_p1_r3_a64)
                if(TARGET cbcaot_a64)
                    list(APPEND cc_p1_r3_a64 "-DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64>")
                endif()
                add_test(NAME xcc_p1_r3_standalone
                    COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot>
                        ${cc_p1_r3_a64} -DLIBC=${PROJECT_SOURCE_DIR}/tools/xcc/libc
                        -DSRC=${cc_t}/p1_r3_standalone.c -DPYTHON=${Python3_EXECUTABLE}
                        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_p1_r3_standalone -P ${cc_t}/p1_r3_standalone.cmake)
            endif()
            set(cc_divwidths_a64)
            if(TARGET cbcaot_a64 AND XSPE_XCC_A64_RUN)
                list(APPEND cc_divwidths_a64 "-DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64>" "-DRUN=${XSPE_XCC_A64_RUN}"
                    -DLIBC=${PROJECT_SOURCE_DIR}/tools/xcc/libc)
            endif()
            add_test(NAME xcc_divwidths
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCC=${CMAKE_C_COMPILER} -DSRC=${cc_t}/divwidths.c
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_divwidths ${cc_divwidths_a64} -P ${cc_t}/divwidths.cmake)
            add_test(NAME xcc_qsort_malloc
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}/qsort_malloc.c
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_qsort_malloc -P ${cc_t}/qsort_malloc.cmake)
            add_test(NAME xcc_r2_cbcaot_lib
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc>
                    -DCBCAOT_LIB_C=${PROJECT_BINARY_DIR}/tools/cbcaot/cbcaot_lib.c
                    -DCBCAOT_RT_C=${PROJECT_BINARY_DIR}/tools/cbcaot/cbcaot_rt.c
                    -DGEN=${XSPE_GEN_DIR} -DSRC=${PROJECT_SOURCE_DIR}
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_r2_cbcaot_lib -P ${cc_t}/r2_cbcaot_lib.cmake)
            add_test(NAME xcc_start_dispatch
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}/start_dispatch.c
                    -DINC=${PROJECT_SOURCE_DIR}/tools/cbcaot
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_start_dispatch -P ${cc_t}/start_dispatch.cmake)
            add_test(NAME xcc_stream_lex
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc>
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_stream_lex -P ${cc_t}/stream_lex.cmake)
        endif()
        add_test(NAME xcc_sys_ext
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}/sys_ext.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_sys_ext -P ${cc_t}/sys_ext.cmake)
        add_test(NAME xcc_threads_sockets
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}/threads_sockets.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_threads_sockets -P ${cc_t}/threads_sockets.cmake)
        add_test(NAME xcc_tls_align
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}/tls_align.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_tls_align -P ${cc_t}/tls_align.cmake)
        add_test(NAME xcc_weak
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_weak -P ${cc_t}/weak.cmake)
        if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
            find_package(Python3 COMPONENTS Interpreter QUIET)
            if(Python3_Interpreter_FOUND)
                add_test(NAME xcc_x1_nostdlib
                    COMMAND ${CMAKE_COMMAND} -DRUNTIME=$<TARGET_FILE:cbcaot_exe>
                        -DPYTHON=${Python3_EXECUTABLE} -P ${cc_t}/x1_nostdlib.cmake)
            endif()
        endif()
    endif()
    # the same for AArch64 (cbcaot_a64 and its runtime, XSPE_XCC_A64_CC: N3, N6): the executable and its headers
    # here; with XSPE_XCC_A64_RUN, a command that runs an AArch64 executable with its arguments
    # (tests/xcc/a64run-adb.sh SERIAL, qemu-aarch64), its run, the start's and the data page's (as xcc_exec's)
    set(XSPE_XCC_A64_RUN "" CACHE STRING
        "a command that runs an AArch64 executable of xcc's (tests/xcc/a64run-adb.sh SERIAL, qemu-aarch64): xcc_a64_exec")
    if(TARGET cbcaot_a64_runtime)
        add_test(NAME xcc_a64_exehead
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}/exec.c -DXCC_TARGET=aarch64-aapcs
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_a64_exehead -P ${cc_t}/exec.cmake)
        if(XSPE_XCC_A64_RUN)
            separate_arguments(cc_a64_run UNIX_COMMAND "${XSPE_XCC_A64_RUN}")
            add_test(NAME xcc_a64_exec
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${cc_t}/exec.c -DSTART=${cc_t}/start.c
                    -DDATAPAGE=${cc_t}/datapage.c -DXCC_TARGET=aarch64-aapcs "-DRUN=${cc_a64_run}"
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_a64_exec
                    -P ${cc_t}/exec.cmake)
            set_tests_properties(xcc_a64_exec PROPERTIES RUN_SERIAL ON)
        endif()
    endif()
    if(TARGET cbcaot_a64)
        find_package(Python3 COMPONENTS Interpreter QUIET)
        if(Python3_Interpreter_FOUND)
            set(cc_a64_shared_args)
            if(TARGET cbcaot)
                list(APPEND cc_a64_shared_args "-DCBCAOT=$<TARGET_FILE:cbcaot>")
            endif()
            if(TARGET cbcaot_lib_a64)
                list(APPEND cc_a64_shared_args "-DLIBRT=$<TARGET_FILE:cbcaot_lib_a64>" ${XSPE_CC_ARG})
            endif()
            add_test(NAME xcc_a64_shared
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64>
                    ${cc_a64_shared_args} -DPYTHON=${Python3_EXECUTABLE} -DSRC=${PROJECT_SOURCE_DIR}
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_a64_shared -P ${cc_t}/a64shared.cmake)
            # its loads and stores are the host's, not calls of the interpreter's step
            add_test(NAME xcc_a64_native
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64>
                    -DPYTHON=${Python3_EXECUTABLE} -DSRC=${PROJECT_SOURCE_DIR}
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_a64_native -P ${cc_t}/a64native.cmake)
        endif()
        if(XSPE_PLATFORM STREQUAL "unix" AND NOT WIN32)
            add_test(NAME cbcaot_a64_veneer
                COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DPREFIX=${XSPE_PREFIX}
                    ${XSPE_CC_ARG} -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/cbcaot_a64_veneer
                    "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/src/lib/package.lisp;${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp;${PROJECT_SOURCE_DIR}/src/run/package.lisp;${PROJECT_SOURCE_DIR}/src/run/hosts.lisp;${PROJECT_SOURCE_DIR}/src/rec/elfout.lisp;${PROJECT_SOURCE_DIR}/src/rec/elfexe.lisp;${PROJECT_SOURCE_DIR}/tools/cbcaot/elfso.lisp;${cc_t}/a64veneer.lisp"
                    -P ${cc_t}/a64veneer.cmake)
        endif()
    endif()
    if(TARGET cbcaot AND TARGET cbcaot_a64)
        add_test(NAME xcc_cross_obj
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot>
                -DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64> -DSRC=${PROJECT_SOURCE_DIR}
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_cross_obj -P ${cc_t}/cross_obj.cmake)
        find_package(Python3 COMPONENTS Interpreter QUIET)
        if(Python3_Interpreter_FOUND)
            get_filename_component(cc_clang_dir "${CMAKE_C_COMPILER}" DIRECTORY)
            find_program(cc_llvm_objdump NAMES llvm-objdump HINTS "${cc_clang_dir}")
            find_program(cc_llvm_readobj NAMES llvm-readobj HINTS "${cc_clang_dir}")
            set(cc_macho_args)
            if(TARGET cbcaot_rv64)
                list(APPEND cc_macho_args "-DCBCAOT_RV64=$<TARGET_FILE:cbcaot_rv64>")
            endif()
            if(cc_llvm_objdump)
                list(APPEND cc_macho_args "-DOBJDUMP=${cc_llvm_objdump}")
            endif()
            if(cc_llvm_readobj)
                list(APPEND cc_macho_args "-DREADOBJ=${cc_llvm_readobj}")
            endif()
            if(NOT WIN32)
                list(APPEND cc_macho_args "-DSTUB=${cc_t}/cbcstub.sh")
            endif()
            add_test(NAME xcc_macho
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot>
                    -DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64> ${cc_macho_args} -DPYTHON=${Python3_EXECUTABLE}
                    -DSRC=${PROJECT_SOURCE_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_macho
                    -P ${cc_t}/macho.cmake)
        endif()
    endif()
    if(TARGET cbcaot)
        find_package(Python3 COMPONENTS Interpreter QUIET)
        if(Python3_Interpreter_FOUND)
            set(cc_dosexe_args)
            if(TARGET cbcaot_a64)
                list(APPEND cc_dosexe_args "-DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64>")
            endif()
            add_test(NAME xcc_dosexe
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot>
                    ${cc_dosexe_args} -DPYTHON=${Python3_EXECUTABLE} -DSRC=${PROJECT_SOURCE_DIR}
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_dosexe -P ${cc_t}/dosexe.cmake)
            set(cc_pe_exec_args)
            if(TARGET cbcaot_a64)
                list(APPEND cc_pe_exec_args "-DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64>")
            endif()
            if(TARGET cbcaot_win64_runtime)
                list(APPEND cc_pe_exec_args "-DWIN64_RT=${PROJECT_BINARY_DIR}/tools/cbcaot/cbcaot_exe_win64.exe")
            endif()
            if(TARGET cbcaot_winarm64_runtime)
                list(APPEND cc_pe_exec_args "-DWINARM64_RT=${PROJECT_BINARY_DIR}/tools/cbcaot/cbcaot_exe_winarm64.exe")
            endif()
            if(NOT WIN32)
                list(APPEND cc_pe_exec_args "-DSTUB=${cc_t}/cbcstub.sh")
            endif()
            add_test(NAME xcc_pe_exec
                COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot>
                    ${cc_pe_exec_args} -DPYTHON=${Python3_EXECUTABLE} -DCC=${CMAKE_C_COMPILER}
                    -DSRC=${PROJECT_SOURCE_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_pe_exec
                    -P ${cc_t}/peexec.cmake)
        endif()
    endif()
    if(TARGET cbcaot_rv64)
        add_test(NAME xcc_rv64_obj
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT_RV64=$<TARGET_FILE:cbcaot_rv64>
                -DSRC=${PROJECT_SOURCE_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_rv64_obj
                -P ${cc_t}/rv64obj.cmake)
    endif()
    # xcc with no system C compiler (nocc.cmake): a dist's xcc (no xcc-libc-dir, no xcc-cbcaot) links with the
    # library and cbcaot beside it, and answers cmake/hostcpu.cmake as hostcpu.c does
    if(TARGET cbcaot AND CMAKE_SYSTEM_NAME STREQUAL "Linux")
        set(cc_nodirs_rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute)
        if(XSPE_TOOLS_CC STREQUAL "xcc")
            set(cc_nodirs_ctil ctil2)
        else()
            set(cc_nodirs_ctil ctil)
        endif()
        add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/xcc_nodirs.c
            COMMAND $<TARGET_FILE:${cc_nodirs_ctil}> --set xcc-host-target=${XCC_HOST_TARGET_INDEX}
                --set xcc-host-linux=1 --emit ${CMAKE_CURRENT_BINARY_DIR}/xcc_nodirs.c --prefix xcc ${XCC_LISP_SRCS}
            DEPENDS ${cc_nodirs_ctil} ${XCC_LISP_SRCS}
            COMMENT "ctil: xcc_nodirs (Lisp, no build-tree paths) to C"
            VERBATIM)
        add_executable(xcc_nodirs ${CMAKE_CURRENT_BINARY_DIR}/xcc_nodirs.c ${cc_nodirs_rt}/unix/unix.c
            ${cc_nodirs_rt}/unix/media.c ${cc_nodirs_rt}/unix/oss.c)
        set_target_properties(xcc_nodirs PROPERTIES C_STANDARD 99 C_STANDARD_REQUIRED ON C_EXTENSIONS OFF)
        target_compile_options(xcc_nodirs PRIVATE -ffp-contract=off -w)
        target_compile_definitions(xcc_nodirs PRIVATE CTIL_PREFIX=xcc "CTIL_ENV_PREFIX=\"XCC_\"")
        target_include_directories(xcc_nodirs PRIVATE ${cc_nodirs_rt}/common ${cc_nodirs_rt}/unix)
        target_link_libraries(xcc_nodirs PRIVATE m Threads::Threads)
        add_test(NAME xcc_nocc
            COMMAND ${CMAKE_COMMAND} -DNODIRS=$<TARGET_FILE:xcc_nodirs> -DCBCAOT=$<TARGET_FILE:cbcaot>
                -DRUNTIME=$<TARGET_FILE:cbcaot_exe> -DCC=${CMAKE_C_COMPILER} -DSRC=${PROJECT_SOURCE_DIR}
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_nocc -P ${cc_t}/nocc.cmake)
        set_tests_properties(xcc_nocc PROPERTIES TIMEOUT 900)
    endif()
    # -march, -mtune, -mcpu, -m32 and -m64 (tools/xcc/README.md, "The CPU of the link"): each level's macros, the
    # queries of cmake/hostcpu.cmake, and the CPU that the link gives cbcaot
    if(NOT WIN32)
        add_test(NAME xcc_march
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSTUB=${cc_t}/cbcstub.sh -DSRC=${PROJECT_SOURCE_DIR}
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_march -P ${cc_t}/march.cmake)
    endif()
    # C7: cbcaot --march, --features and --mtune lowering, runtime feature gating and baseline cbcaot_exe
    if(TARGET cbcaot AND TARGET cbcaot_exe)
        set(cc_c7_args)
        if(TARGET cbcaot_a64)
            list(APPEND cc_c7_args "-DCBCAOT_A64=$<TARGET_FILE:cbcaot_a64>")
        endif()
        if(CMAKE_OBJDUMP)
            list(APPEND cc_c7_args "-DOBJDUMP=${CMAKE_OBJDUMP}")
        endif()
        add_test(NAME xcc_c7_march
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot>
                -DRUNTIME=$<TARGET_FILE:cbcaot_exe> ${cc_c7_args} -DSRC=${PROJECT_SOURCE_DIR}
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_c7_march -P ${cc_t}/c7march.cmake)
    endif()
    # Q1: /proc/cpuinfo fallback when host-cpuid-ok is 0 (simulated with --set xcc-no-cpuid=1)
    if(CMAKE_SYSTEM_NAME STREQUAL "Linux" AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
        add_test(NAME xcc_proccpu
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DXCC=$<TARGET_FILE:xcc>
                -DCC=${CMAKE_C_COMPILER} -DSRC=${PROJECT_SOURCE_DIR}
                -DGEN=${PROJECT_BINARY_DIR}/tools/xcc/gen
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_proccpu -P ${cc_t}/proccpu.cmake)
    endif()
    # cmake/xcc.cmake, the compiler module (tools/xcc/README.md, "CMake"): a small project configured with xcc as
    # its C compiler and built by Ninja into xcc's objects
    find_program(xspe_cc_ninja ninja)
    add_test(NAME xcc_ar
        COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSTUB=${cc_t}/cbcstub.sh -DSRC=${PROJECT_SOURCE_DIR}
            -DAR=${CMAKE_AR} -DNINJA=${xspe_cc_ninja} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_ar -P ${cc_t}/ar.cmake)
    if(xspe_cc_ninja AND NOT WIN32)
        add_test(NAME xcc_cmake
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> -DSRC=${PROJECT_SOURCE_DIR}
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/xcc_cmake -DNINJA=${xspe_cc_ninja} -P ${cc_t}/cmkxcc.cmake)
    endif()
    add_test(NAME xcc_bss_size
        COMMAND ${CMAKE_COMMAND} -DIMAGE=${CMAKE_CURRENT_BINARY_DIR}/xcc_bss.bin -DMAX=65536 -P ${cc_t}/imagesize.cmake)
    xcc_program(math math.c libc/math.c libc/stdlib.c libc/string.c libc/ctype.c)
    # stage 3 of #214, in a build of the C bitcode's machine: ctil's C and the
    # library built by xcc, run by the kit, lower lower_cbc's files to the C
    # the ctil of the build's C compiler writes, byte for byte
    if(XSPE_MACHINE STREQUAL "cbc" AND TARGET ${XSPE_PREFIX})
        file(GLOB cc_ctil_srcs ${PROJECT_SOURCE_DIR}/tools/btil/src/*.c)
        list(SORT cc_ctil_srcs)
        set(cc_ctil_lib)
        # proc.c and scanf.c: btil's prof.c (--profile) sets its timer with sigaction and reads its samples with sscanf
        foreach(f start.c stdio.c scanf.c sys.c malloc.c string.c ctype.c stdlib.c strtod.c math.c proc.c)
            list(APPEND cc_ctil_lib ${PROJECT_SOURCE_DIR}/tools/xcc/libc/${f})
        endforeach()
        set(cc_ctil_exe ${CMAKE_CURRENT_BINARY_DIR}/xcc_ctil.exe)
        set(cc_lisp_dir ${PROJECT_SOURCE_DIR}/tools/ctil/lisp)
        add_custom_command(OUTPUT ${cc_ctil_exe}
            COMMAND xcc --exe ${cc_ctil_exe} "-DCTIL_PRELUDE=\"${cc_lisp_dir}/prelude.lisp\""
                "-DCTIL_CLSYMS=\"${cc_lisp_dir}/clsyms.lisp\"" ${cc_ctil_srcs} ${cc_ctil_lib}
            DEPENDS xcc ${cc_ctil_srcs} ${cc_ctil_lib}
            WORKING_DIRECTORY ${PROJECT_SOURCE_DIR}/tools/btil/src
            COMMENT "xcc: tools/btil/src with the library, a program for the kit (stage 3)"
            VERBATIM)
        list(APPEND cc_images ${cc_ctil_exe})
        add_test(NAME xcc_stage3
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/xcc_stage3.rsp -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
                -DEXE=${cc_ctil_exe} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/stage3
                "-DINPUT=${XSPE_CORE};${XSPE_CBC};${PROJECT_SOURCE_DIR}/tests/isa/cbc/prog.lisp" -P ${cc_t}/stage3.cmake)
        set_tests_properties(xcc_stage3 PROPERTIES TIMEOUT 1800)
        # an image with a host table: refused by the kit, which calls no host
        add_test(NAME xcc_kithost
            COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DXCC=$<TARGET_FILE:xcc>
                -DSRC=${PROJECT_SOURCE_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR} -P ${cc_t}/kithost.cmake)
    endif()
    # xcc builds ctil (#967): the ctil target's own C by xcc -o, with xcc's library and no system cc or linker (L1,
    # B3 to B9), into a binary that lowers this tree's machine to the kit.c the build's ctil wrote, byte for byte.
    # With __unix__: the worker processes and the run cache are the unix path (#967 item 8)
    if(TARGET cbcaot AND TARGET ctil_objs AND kit_c)
        get_target_property(cc_ctil_objs ctil_objs SOURCES)
        get_target_property(cc_ctil_engines ctil_engines3 SOURCES)
        # the engines' include directories (tools/btil/src and the resolutes' common headers) serve every file
        get_target_property(cc_ctil_incs ctil_engines3 INCLUDE_DIRECTORIES)
        set(cc_ctil_aot_srcs)
        foreach(f ${cc_ctil_objs} ${cc_ctil_engines} ${PROJECT_SOURCE_DIR}/tools/btil/src/paths.c)
            if(f MATCHES "\\.c$")
                if(NOT IS_ABSOLUTE ${f})
                    set(f ${PROJECT_SOURCE_DIR}/tools/ctil/${f})
                endif()
                list(APPEND cc_ctil_aot_srcs ${f})
            endif()
        endforeach()
        file(GLOB cc_ctil_aot_lib ${PROJECT_SOURCE_DIR}/tools/xcc/libc/*.c)
        # cbcaot_exe places its runtime at 0x70000000, so the AOT ctil image must stay below ~1.72 GiB
        # (default CTIL_MAX_CONS=(3u<<24) reaches 0x72EBA000 for nx/hle headroom under native cc's 2 GiB model)
        set(cc_ctil_aot_defs "CTIL_PRELUDE=\"${PROJECT_SOURCE_DIR}/tools/ctil/lisp/prelude.lisp\""
            "CTIL_CLSYMS=\"${PROJECT_SOURCE_DIR}/tools/ctil/lisp/clsyms.lisp\""
            "CTIL_MAX_CONS=33554432")
        if(NOT CMAKE_BUILD_TYPE STREQUAL "Debug")
            list(APPEND cc_ctil_aot_defs NDEBUG)
        endif()
        # what the build's C compiler defines on a unix host, xcc does not: ctil's worker processes and run cache,
        # and on Linux the workers' end with ctil
        if(UNIX)
            list(APPEND cc_ctil_aot_defs __unix__)
        endif()
        if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
            list(APPEND cc_ctil_aot_defs __linux__)
        endif()
        set(cc_ctil_aot ${CMAKE_CURRENT_BINARY_DIR}/xcc_ctil_aot)
        add_custom_command(OUTPUT ${cc_ctil_aot}
            COMMAND ${CMAKE_COMMAND} -DXCC=$<TARGET_FILE:xcc> "-DDEFS=${cc_ctil_aot_defs}"
                "-DINCS=${cc_ctil_incs}" "-DSRCS=${cc_ctil_aot_srcs}" -DOUT=${cc_ctil_aot} -P ${cc_t}/ctilaot.cmake
            DEPENDS xcc cbcaot ${cc_ctil_aot_srcs} ${cc_ctil_aot_lib} ${cc_t}/ctilaot.cmake
            COMMENT "xcc: ctil's C by xcc -o, with xcc's library and no system cc"
            VERBATIM)
        list(APPEND cc_images ${cc_ctil_aot})
        # a run cache of its own (ctilkit.cmake), none of the build's (-DRUN_CACHE=OFF)
        add_test(NAME xcc_ctil_kit
            COMMAND ${CMAKE_COMMAND} -DCTIL=${cc_ctil_aot} -DRUN_CACHE=OFF -DKITC=${kit_c} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/ctil_kit
                -DSEARCH=${xspe_search_cache} -DWORKERS=${XSPE_CTIL_WORKERS}
                "-DARGS=-R;${xspe_resolutes};--prefix;${XSPE_PREFIX};${kit_lisp};${XSPE_MAIN}"
                -P ${cc_t}/ctilkit.cmake)
        # ctil by xcc is slow yet (#967 item 4): ten times clang's on the ps1 kit, its search cache warm or not
        set_tests_properties(xcc_ctil_kit PROPERTIES TIMEOUT 14400)
        # its workers end with it when it is killed (tools/btil/src/worker.c), as clang's ctil's (core_workkill)
        if(UNIX)
            add_test(NAME xcc_ctil_workkill
                COMMAND sh ${PROJECT_SOURCE_DIR}/tests/core/workkill.sh ${cc_ctil_aot} ${XSPE_CORE}
                    ${PROJECT_SOURCE_DIR}/tests/core/workkill.lisp)
            set_tests_properties(xcc_ctil_workkill PROPERTIES TIMEOUT 120)
        endif()
    endif()
    add_custom_target(xcc_run_images ALL DEPENDS ${cc_images})
endif()
include(${CMAKE_CURRENT_LIST_DIR}/kitc.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/kitcc.cmake)
# the EBNF parser generator of xcc's front ends (tools/xcc/ebnf), which needs only ctil: small grammars run in
# the evaluator with what it refuses (xcc_ebnf), and lowered to C and run (lower_ebnf)
set(xcc_ebnf_lisp ${PROJECT_SOURCE_DIR}/src/core/package.lisp ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/bits.lisp ${PROJECT_SOURCE_DIR}/src/core/host.lisp
    ${PROJECT_SOURCE_DIR}/src/core/console.lisp ${PROJECT_SOURCE_DIR}/tools/xcc/ebnf/package.lisp
    ${PROJECT_SOURCE_DIR}/tools/xcc/ebnf/read.lisp ${PROJECT_SOURCE_DIR}/tools/xcc/ebnf/first.lisp
    ${PROJECT_SOURCE_DIR}/tools/xcc/ebnf/emit.lisp)
xspe_eval_test(xcc_ebnf ${xcc_ebnf_lisp} ${CMAKE_CURRENT_LIST_DIR}/ebnfgram.lisp ${CMAKE_CURRENT_LIST_DIR}/ebnf.lisp)
xspe_lower_test(ebnf ${xcc_ebnf_lisp} ${CMAKE_CURRENT_LIST_DIR}/ebnfgram.lisp ${CMAKE_CURRENT_LIST_DIR}/ebnflow.lisp)
