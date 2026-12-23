# SPDX-License-Identifier: GPL-3.0-or-later
# A test program of the lv2 resolute's core (<NAME>.c, the machine of a small kit), made with tools/ctil/resolute/lv2
# as the kit is and run in the PS3 kit of this build.
# cmake -DNAME=<name> -DWANT=<regular expression of the log's end> -DSTATUS=<n> [-DDEFS=<-D...>] [-DTXT=<xspe.txt>]
#       -DCTIL=<ctil> [-DCTIL_OPTS=@<file>] -DCC=<clang> -DLLD=<ld.lld> -DSRC=<source> -DOUT=<dir> -DKIT=<PS3 kit>
#       [-DFLASH=<a PS3's dev_flash>] [-DMORE=<more sources, under tools/ctil/resolute>] [-DSOUND=<sha256>]
#       [-DSAID=<file>] [-DREAL=ON] [-DHOST=<n>] [-DLISP=<Lisp files> [-DHOSTDEF=<-D...>] [-DHOST_H=ON]]
#       ["-DSPU=<the files of the core and of the SPU's description>"] -P core.cmake
# SAID: the log has the lines of this file, one after the other but for the "TRYING" lines (probe.h).
# It runs on the deterministic scheduler; with REAL on host threads and in real time instead; with HOST, then N times
# more on host threads, where the host says who comes first.
# SOUND: what the console played (the kit's --audio-out, stereo s16le) is of this hash.
cmake_minimum_required(VERSION 3.28)
include(${SRC}/tools/lv2/lv2prog.cmake)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT}/fs/app_home)
if(TXT)
    file(WRITE ${OUT}/fs/app_home/xspe.txt "${TXT}")
endif()
set(rt ${SRC}/tools/ctil/resolute)
list(TRANSFORM MORE PREPEND ${rt}/ OUTPUT_VARIABLE more)
# guest memory as the GBA's, less of it, and the code region that a kit has (code.c fills it)
file(WRITE ${OUT}/lv2parts.h "#define CTIL_LV2_PARTS \\
	{0x0u,1u},{0x02000000u,1u},{0x03000000u,1u},{0x08000000u,4u},{0x0E000000u,1u},{0x20000000u,2u}\n#define CTIL_LV2_CODE_MIB 64\n")
# LISP: a host layer's files after the description's, lowered and linked with the program, whose C leaves out what the
# layer has (HOSTDEF). HOST_H: the C has what the two share from ctil --emit-host-h, as a kit's
set(lisp_c)
set(host_h)
if(LISP)
    set(lisp_c ${OUT}/lisp.c)
    if(HOST_H)
        set(host_h --emit-host-h ${OUT}/lisp_host.h)
        list(APPEND DEFS "-DCTIL_HOST_H=\"lisp_host.h\"")
    endif()
    execute_process(COMMAND ${CTIL} ${CTIL_OPTS} --emit ${lisp_c} ${host_h} -R lv2 ${LISP} RESULT_VARIABLE rc ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "ctil --emit of the host layer failed (${rc}): ${err}")
    endif()
    list(APPEND DEFS ${HOSTDEF} -Wno-unused-variable -Wno-unused-label -Wno-unused-parameter -Wno-unused-function
        -Wno-unused-but-set-variable)
endif()
# SPU: the program's own for an SPU, <NAME>code.lisp, printed as <NAME>code.h
if(SPU)
    xspe_lv2_generate(${OUT}/${NAME}code.h ${CTIL} "${CTIL_OPTS}" ${SRC} "" "" "${SPU};${CMAKE_CURRENT_LIST_DIR}/${NAME}code.lisp")
endif()
xspe_lv2_program(${OUT}/${NAME}.elf ${CTIL} "${CTIL_OPTS}" ${CC} ${LLD} ${SRC}
    -isystem ${rt}/common/inc -I${rt}/unix -I${rt}/common -I${CMAKE_CURRENT_LIST_DIR} -fno-builtin
    -DCTIL_PREFIX=kit "-DCTIL_ENV_PREFIX=\"KIT_\"" -DCTIL_ONE_THREAD -DCTIL_WINDOW_NO_VULKAN -DCTIL_AUDIO_NONE
    -DCTIL_INPUT_NONE -DCTIL_MEM_WINDOW=0x40000000u ${DEFS}
    -- ${rt}/lv2/lv2.c ${rt}/lv2/lv2rt.c ${more} ${lisp_c} ${CMAKE_CURRENT_LIST_DIR}/${NAME}.c)
set(flash)
if(FLASH)
    set(flash --flash ${FLASH})
endif()
set(mode --deterministic)
if(REAL)
    set(mode)
endif()
set(sound)
if(SOUND)
    set(sound --audio-out ${OUT}/sound.raw)
endif()
if(NOT HOST)
    set(HOST 0)
endif()
foreach(i RANGE ${HOST})
    set(how)
    if(i EQUAL 0)
        set(how ${mode})
    endif()
    file(REMOVE ${OUT}/fs/app_home/xspe.log)
    execute_process(COMMAND ${CMAKE_COMMAND} -E env --unset=DISPLAY --unset=WAYLAND_DISPLAY XDG_DATA_HOME=${OUT}/data
            ${KIT} --no-gpu ${how} --fs-root ${OUT}/fs ${flash} ${sound} --tty ${OUT}/tty.log ${OUT}/${NAME}.elf
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 100)
    file(WRITE ${OUT}/log.txt "${out}${err}")
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "the PS3 kit failed (${rc}); see ${OUT}/log.txt\n${err}")
    endif()
    # what the program said is in its log, which is what a console leaves; the TTY has the same
    set(log "")
    if(EXISTS ${OUT}/fs/app_home/xspe.log)
        file(READ ${OUT}/fs/app_home/xspe.log log)
    endif()
    # each of its lines has the seconds since the start before it, once: what follows looks at the lines without them
    set(second "\\[ *[0-9]+\\.[0-9][0-9][0-9]\\] ")
    string(REGEX REPLACE "(^|\n)${second}" "\\1" said_alone "${log}")
    string(REGEX MATCHALL "\n" lines "${log}")
    string(REGEX MATCHALL "(^|\n)${second}" seconds "${log}")
    list(LENGTH lines lines)
    list(LENGTH seconds seconds)
    if(NOT lines EQUAL seconds OR said_alone MATCHES "${second}")
        message(FATAL_ERROR "${lines} lines of the log, and ${seconds} of them begin with the seconds since the start:\n${log}")
    endif()
    set(log "${said_alone}")
    if(NOT log MATCHES "${WANT}\nkit: exit status ${STATUS}\n$")
        message(FATAL_ERROR "the log does not end as it does when all is right:\n${log}")
    endif()
    if(NOT "${out}${err}" MATCHES "process exit ${STATUS}\n")
        message(FATAL_ERROR "the program did not end with status ${STATUS}; see ${OUT}/log.txt")
    endif()
    if(SAID)
        file(READ ${SAID} said)
        string(REGEX REPLACE "probe: TRYING [^\n]*\n" "" plain "${log}")
        string(FIND "${plain}" "${said}" at)
        if(at LESS 0)
            message(FATAL_ERROR "the log does not have the lines of ${SAID}:\n${plain}")
        endif()
    endif()
endforeach()
if(SOUND)
    file(SHA256 ${OUT}/sound.raw s)
    if(NOT s STREQUAL SOUND)
        message(FATAL_ERROR "the sound is not the one kept: ${s}, awaited ${SOUND} (${OUT}/sound.raw)")
    endif()
endif()
message("${log}PASS")
