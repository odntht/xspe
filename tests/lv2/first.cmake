# SPDX-License-Identifier: GPL-3.0-or-later
# The smallest program for the PS3's GameOS (first.c), made as the kit for LV2 is (tools/lv2/lv2prog.cmake: clang and
# ld.lld, no SDK) and run in the PS3 kit of this build: its lines on the TTY, the file it writes and its status.
# cmake -DCTIL=<ctil> [-DCTIL_OPTS=@<file>] -DCC=<clang> -DLLD=<ld.lld> -DSRC=<source> -DOUT=<dir> -DKIT=<PS3 kit>
#       [-DFLASH=<a PS3's dev_flash>] -P first.cmake
# FLASH: an mle kit enters the program through the firmware's liblv2, as the console does.
cmake_minimum_required(VERSION 3.28)
include(${SRC}/tools/lv2/lv2prog.cmake)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT}/fs/dev_hdd0)
xspe_lv2_program(${OUT}/first.elf ${CTIL} "${CTIL_OPTS}" ${CC} ${LLD} ${SRC} -- ${CMAKE_CURRENT_LIST_DIR}/first.c)
set(flash)
if(FLASH)
    set(flash --flash ${FLASH})
endif()
execute_process(COMMAND ${CMAKE_COMMAND} -E env --unset=DISPLAY --unset=WAYLAND_DISPLAY XDG_DATA_HOME=${OUT}/data
        ${KIT} --no-gpu --deterministic --insns 100M --fs-root ${OUT}/fs ${flash} --tty ${OUT}/tty.log ${OUT}/first.elf
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 100)
file(WRITE ${OUT}/log.txt "${out}${err}")
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "the PS3 kit failed (${rc}); see ${OUT}/log.txt\n${err}")
endif()
set(tty "")
if(EXISTS ${OUT}/tty.log)
    file(READ ${OUT}/tty.log tty)
endif()
if(NOT tty MATCHES "^first: started\nfirst: argument [^\n]+\nfirst: done\n$")
    message(FATAL_ERROR "the program's lines on the TTY are not what it says when all is right:\n${tty}")
endif()
if(NOT "${out}${err}" MATCHES "process exit 3\n")
    message(FATAL_ERROR "the program did not end with status 3; see ${OUT}/log.txt")
endif()
set(text "")
if(EXISTS ${OUT}/fs/dev_hdd0/first.txt)
    file(READ ${OUT}/fs/dev_hdd0/first.txt text)
endif()
if(NOT text STREQUAL "written on LV2\n")
    message(FATAL_ERROR "/dev_hdd0/first.txt is not what the program wrote: \"${text}\"")
endif()
message("${tty}PASS")
