# SPDX-License-Identifier: GPL-3.0-or-later
# A test program of the lv2 resolute's core (<NAME>.c, the machine of a small kit), made with tools/ctil/resolute/lv2
# as the kit is and run in the PS3 kit of this build.
# cmake -DNAME=<name> -DWANT=<regular expression of the log's end> -DSTATUS=<n> [-DDEFS=<-D...>] [-DTXT=<xspe.txt>]
#       -DCTIL=<ctil> [-DCTIL_OPTS=@<file>] -DCC=<clang> -DLLD=<ld.lld> -DSRC=<source> -DOUT=<dir> -DKIT=<PS3 kit>
#       [-DFLASH=<a PS3's dev_flash>] -P core.cmake
cmake_minimum_required(VERSION 3.28)
include(${SRC}/tools/lv2/lv2prog.cmake)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT}/fs/app_home)
if(TXT)
    file(WRITE ${OUT}/fs/app_home/xspe.txt "${TXT}")
endif()
set(rt ${SRC}/tools/ctil/resolute)
# guest memory as the GBA's, less of it
file(WRITE ${OUT}/lv2parts.h "#define CTIL_LV2_PARTS \\
	{0x0u,1u},{0x02000000u,1u},{0x03000000u,1u},{0x08000000u,4u},{0x0E000000u,1u},{0x20000000u,2u}\n")
xspe_lv2_program(${OUT}/${NAME}.elf ${CTIL} "${CTIL_OPTS}" ${CC} ${LLD} ${SRC}
    -isystem ${rt}/common/inc -I${rt}/unix -I${rt}/common -I${CMAKE_CURRENT_LIST_DIR} -fno-builtin
    -DCTIL_PREFIX=kit "-DCTIL_ENV_PREFIX=\"KIT_\"" -DCTIL_ONE_THREAD -DCTIL_WINDOW_NO_VULKAN -DCTIL_AUDIO_NONE
    -DCTIL_INPUT_NONE -DCTIL_MEM_WINDOW=0x40000000u ${DEFS}
    -- ${rt}/lv2/lv2.c ${rt}/lv2/lv2rt.c ${CMAKE_CURRENT_LIST_DIR}/${NAME}.c)
set(flash)
if(FLASH)
    set(flash --flash ${FLASH})
endif()
execute_process(COMMAND ${CMAKE_COMMAND} -E env --unset=DISPLAY --unset=WAYLAND_DISPLAY XDG_DATA_HOME=${OUT}/data
        ${KIT} --no-gpu --deterministic --fs-root ${OUT}/fs ${flash} --tty ${OUT}/tty.log ${OUT}/${NAME}.elf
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
if(NOT log MATCHES "${WANT}\nkit: exit status ${STATUS}\n$")
    message(FATAL_ERROR "the log does not end as it does when all is right:\n${log}")
endif()
if(NOT "${out}${err}" MATCHES "process exit ${STATUS}\n")
    message(FATAL_ERROR "the program did not end with status ${STATUS}; see ${OUT}/log.txt")
endif()
message("${log}PASS")
