# SPDX-License-Identifier: GPL-3.0-or-later
# End-to-end verification of building and running a real xspe kit (subleq) 100% with xcc:
# 1. Configure xspe with -DCMAKE_C_COMPILER=${XCC} (zero system C compiler), verifying XSPE_WAIT_HOST=auto -> poll.
# 2. Emit subleq's kit.c and generated headers/plans with ${CTIL}.
# 3. Compile kit.c + unix.c + media.c + screen.c and link standalone kit.subleq with PATH=/nonexistent ${XCC}.
# 4. Run kit.subleq on cat.num, mul.num, and an address-fault program and check exact outputs.
# 5. Also verify XSPE_KIT_CC=xcc's AOT object path (cmake/kitcc-aot.cmake: kit.c -> kit.img -> kit.aot.o).
# cmake -DXCC=... -DCBCAOT=... -DCTIL=... -DRUN_CACHE=... [-DRUN_CACHE_MAX=...] -DSRC=... -DOUT=... -P kit_subleq.cmake
# The inner tree keeps ctil's runs where the outer one does (tests/caches.cmake): OUT is removed at each start, so a
# cache of its own would always be empty.
cmake_minimum_required(VERSION 3.28)
include(${CMAKE_CURRENT_LIST_DIR}/../caches.cmake)
if(ctil_cache_args)
    set(inner_ctil_cache -DXSPE_CTIL_CACHE=${RUN_CACHE} -DXSPE_CTIL_CACHE_MAX=${RUN_CACHE_MAX})
else()
    set(inner_ctil_cache -DXSPE_CTIL_CACHE=OFF)
endif()
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT})

# 1. Configure subleq with CMAKE_C_COMPILER=${XCC}
execute_process(COMMAND ${CMAKE_COMMAND} -S ${SRC} -B ${OUT}/cfg -G Ninja
    -DCMAKE_C_COMPILER=${XCC}
    -DXSPE_MACHINE=subleq
    -DXSPE_GPU=sw
    -DXSPE_AUDIO_HOST=none
    -DXSPE_WINDOW_HOST=none
    -DXSPE_INPUT_HOST=none
    -DXSPE_MEDIA_HOST=none
    -DXSPE_ISEL_SUPEROPT=OFF
    -DXSPE_ENABLE_TESTING=OFF
    -DXSPE_CCACHE=OFF
    ${inner_ctil_cache}
    OUTPUT_VARIABLE cfg_out ERROR_VARIABLE cfg_err RESULT_VARIABLE rc TIMEOUT 120)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "cmake configure with CMAKE_C_COMPILER=xcc failed (${rc}):\n${cfg_out}${cfg_err}")
endif()
if(NOT cfg_out MATCHES "XSPE_WAIT_HOST=auto resolves to poll")
    message(FATAL_ERROR "expected XSPE_WAIT_HOST=auto to resolve to poll under XCC:\n${cfg_out}")
endif()

# 2. Generate commit header, plans, hostisa table, and kit.c using the build's ctil
execute_process(COMMAND ${CMAKE_COMMAND} -DSRC=${SRC} -DOUT=${OUT}/cfg/gen/xspe_commit.h
    -P ${SRC}/cmake/commit.cmake RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "commit.cmake failed (${rc})")
endif()
file(READ ${OUT}/cfg/build.ninja ninja_txt)
file(READ ${OUT}/cfg/gen/kit.rsp kit_rsp_txt)
string(REGEX MATCHALL "${OUT}/cfg/(gen/[^ \t\r\n]+\\.lisp)" gen_matches "${kit_rsp_txt}")
set(gen_targets)
foreach(m ${gen_matches})
    string(REPLACE "${OUT}/cfg/" "" rel "${m}")
    # a rule may write several outputs (cmake/isplans.cmake's bulk runs): the file named anywhere among them
    string(REGEX MATCH "\nbuild ([^:|\n]* )?${rel}[ |:][^\n]*\n(  [^\n]+\n)+" has_rule "${ninja_txt}")
    if(has_rule)
        list(APPEND gen_targets "${rel}")
    endif()
endforeach()
list(REMOVE_DUPLICATES gen_targets)
list(APPEND gen_targets gen/hostisa_kit.h kit.c)
set(ran_cmds)
foreach(tgt ${gen_targets})
    string(REGEX MATCH "\nbuild ([^:|\n]* )?${tgt}[ |:][^\n]*\n(  [^\n]+\n)+" block "${ninja_txt}")
    if(NOT block)
        message(FATAL_ERROR "could not find ninja rule for ${tgt}")
    endif()
    string(REGEX MATCH "  COMMAND = ([^\n]+)" _ "${block}")
    set(cmd "${CMAKE_MATCH_1}")
    # one run of a rule writes all its outputs
    string(SHA1 cmd_id "${cmd}")
    if(cmd_id IN_LIST ran_cmds)
        continue()
    endif()
    list(APPEND ran_cmds ${cmd_id})
    string(REPLACE "${OUT}/cfg/tools/ctil/ctil" "${CTIL}" cmd "${cmd}")
    execute_process(COMMAND /bin/sh -c "${cmd}"
        OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 180)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "generating ${tgt} failed (${rc}):\n${o}${e}")
    endif()
endforeach()

# 3. Compile kit.c and all unix+screen resolutes and link standalone kit.subleq with PATH=/nonexistent xcc
set(defs
    -DCTIL_AUDIO_HOST=\"none\" -DCTIL_AUDIO_NONE -DCTIL_ENV_PREFIX=\"KIT_\" -DCTIL_FILE_MMAP
    -DCTIL_HOSTISA_TABLE=\"hostisa_kit.h\" -DCTIL_INPUT_NONE -DCTIL_PREFIX=kit
    -DCTIL_SDL3_NO_VULKAN -DCTIL_WAIT_POLL -DCTIL_WINDOW_HOST=\"none\" -DCTIL_WINDOW_NONE
    -DCTIL_WINDOW_NO_VULKAN)
set(incs
    -I${SRC}/tools/ctil/resolute/common
    -I${SRC}/tools/ctil/resolute/unix
    -I${SRC}/tools/ctil/resolute/screen
    -I${SRC}/tools/ctil/resolute/window
    -I${OUT}/cfg/gen)
set(objs)
foreach(src
        ${OUT}/cfg/kit.c
        ${SRC}/tools/ctil/resolute/unix/unix.c
        ${SRC}/tools/ctil/resolute/unix/media.c
        ${SRC}/tools/ctil/resolute/screen/screen.c)
    get_filename_component(base ${src} NAME)
    set(obj ${OUT}/${base}.o)
    execute_process(COMMAND ${CMAKE_COMMAND} -E env PATH=/nonexistent
        ${XCC} -c -O2 -DNDEBUG -std=c99 -pthread ${defs} ${incs} ${src} -o ${obj}
        OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 120)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "xcc -c ${base} failed (${rc}):\n${o}${e}")
    endif()
    list(APPEND objs ${obj})
endforeach()

set(kit_bin ${OUT}/kit.subleq)
execute_process(COMMAND ${CMAKE_COMMAND} -E env PATH=/nonexistent
    ${XCC} -o ${kit_bin} ${objs} -static -lm -lpthread
    OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 180)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "xcc -o ${kit_bin} failed (${rc}):\n${o}${e}")
endif()

# 4. Run the xcc-built kit on cat.num, mul.num, and bad.num
file(WRITE ${OUT}/in.txt "abc\nxyz")
execute_process(COMMAND ${kit_bin} --no-gpu --deterministic --log 1 --input ${OUT}/in.txt
    ${SRC}/tests/sys/subleq/cat.num
    OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 60)
if(NOT rc EQUAL 0 OR NOT "${o}${e}" MATCHES "cells loaded\nabc\nxyzrun: the program ended\nrun: instructions 38\n")
    message(FATAL_ERROR "kit.subleq cat.num failed (${rc}):\n${o}${e}")
endif()

execute_process(COMMAND ${kit_bin} --no-gpu --deterministic --log 1 ${SRC}/tests/sys/subleq/mul.num
    OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 60)
if(NOT rc EQUAL 0 OR NOT "${o}${e}" MATCHES "run: the program ended\nrun: instructions 250000000\n")
    message(FATAL_ERROR "kit.subleq mul.num failed (${rc}):\n${o}${e}")
endif()

file(WRITE ${OUT}/bad.num "0 0 3 0 0 99999999\n")
execute_process(COMMAND ${kit_bin} --no-gpu --deterministic --log 1 ${OUT}/bad.num
    OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 60)
if(NOT "${o}${e}" MATCHES "address error at pc 99999999: address 99999999 is outside")
    message(FATAL_ERROR "kit.subleq bad.num unexpected output (${rc}):\n${o}${e}")
endif()

# 5. Also verify XSPE_KIT_CC=xcc AOT object path (cmake/kitcc-aot.cmake)
string(JOIN "|" aot_defs
    "CTIL_AUDIO_HOST=\"none\"" CTIL_AUDIO_NONE "CTIL_ENV_PREFIX=\"KIT_\"" CTIL_FILE_MMAP
    "CTIL_HOSTISA_TABLE=\"hostisa_kit.h\"" CTIL_INPUT_NONE CTIL_PREFIX=kit
    CTIL_SDL3_NO_VULKAN CTIL_WAIT_POLL "CTIL_WINDOW_HOST=\"none\"" CTIL_WINDOW_NONE
    CTIL_WINDOW_NO_VULKAN)
string(JOIN "|" aot_incs
    ${SRC}/tools/ctil/resolute/common
    ${SRC}/tools/ctil/resolute/unix
    ${SRC}/tools/ctil/resolute/screen
    ${SRC}/tools/ctil/resolute/window
    ${OUT}/cfg/gen)
execute_process(COMMAND ${CMAKE_COMMAND}
    -DXCC=${XCC} -DCBCAOT=${CBCAOT} -DKITC=${OUT}/cfg/kit.c
    -DIMAGE=${OUT}/kit.img -DOUT=${OUT}/kit.aot.o
    "-DDEFS=${aot_defs}" "-DINCS=${aot_incs}"
    -P ${SRC}/cmake/kitcc-aot.cmake
    OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 180)
if(NOT rc EQUAL 0 OR NOT EXISTS ${OUT}/kit.aot.o)
    message(FATAL_ERROR "kitcc-aot.cmake failed (${rc}):\n${o}${e}")
endif()
