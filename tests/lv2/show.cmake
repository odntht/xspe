# SPDX-License-Identifier: GPL-3.0-or-later
# A PS3's window by one of its two ways (show.c over tools/ctil/resolute/window/winlv2.c), run headless in the PS3 kit of
# this build: each picture it shows is a frame of the kit, all different, and the last is the one kept here.
# cmake -DCTIL=<ctil> [-DCTIL_OPTS=@<file>] -DCC=<clang> -DLLD=<ld.lld> -DSRC=<source> -DOUT=<dir> -DKIT=<PS3 kit>
#       -DWAY=gcm|rsx [-DFLASH=<a PS3's dev_flash>] -P show.cmake
cmake_minimum_required(VERSION 3.28)
include(${SRC}/tools/lv2/lv2prog.cmake)
set(pictures 24)
set(last bd51f84df1ebe7307e882e8e307f7176a6c8592af34bfdc76df91b90eca30b9c)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT}/fs ${OUT}/frames)
set(rt ${SRC}/tools/ctil/resolute)
file(WRITE ${OUT}/lv2parts.h "#define CTIL_LV2_PARTS {0u,1u}\n")
xspe_lv2_program(${OUT}/show.elf ${CTIL} "${CTIL_OPTS}" ${CC} ${LLD} ${SRC}
    -DCTIL_PREFIX=kit -DCTIL_ONE_THREAD -DCTIL_INPUT_NONE -DCTIL_WINDOW_LV2 -DCTIL_WINDOW_NO_VULKAN
    -DCTIL_MEM_WINDOW=0x100000u -DSHOW_PICTURES=${pictures} -fno-builtin -I${rt}/common -I${rt}/unix
    -isystem ${rt}/common/inc
    -- ${rt}/lv2/lv2.c ${rt}/lv2/lv2rt.c ${rt}/lv2/scrlv2.c ${rt}/window/winlv2.c ${rt}/window/lv2${WAY}.c
    ${CMAKE_CURRENT_LIST_DIR}/show.c)
set(flash)
if(FLASH)
    set(flash --flash ${FLASH})
endif()
execute_process(COMMAND ${CMAKE_COMMAND} -E env --unset=DISPLAY --unset=WAYLAND_DISPLAY XDG_DATA_HOME=${OUT}/data
        ${KIT} --headless --deterministic --audio none --fs-root ${OUT}/fs ${flash} --tty ${OUT}/tty.log
        --dump-frames ${OUT}/frames ${OUT}/show.elf
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 100)
file(WRITE ${OUT}/log.txt "${out}${err}")
set(tty "")
if(EXISTS ${OUT}/tty.log)
    file(READ ${OUT}/tty.log tty)
endif()
if(NOT rc EQUAL 0 OR NOT "${out}${err}" MATCHES "process exit 0\n" OR NOT tty MATCHES "show: PASS\n")
    message(FATAL_ERROR "the program did not end well (${rc}); see ${OUT}/log.txt\n${tty}")
endif()
file(GLOB frames ${OUT}/frames/*.ppm)
set(sums)
foreach(f ${frames})
    file(SHA256 ${f} s)
    list(APPEND sums ${s})
endforeach()
list(LENGTH frames n)
list(REMOVE_DUPLICATES sums)
list(LENGTH sums d)
if(NOT n EQUAL pictures OR NOT d EQUAL pictures)
    message(FATAL_ERROR "${pictures} pictures gave ${n} frames, ${d} of them different (${OUT}/frames)")
endif()
list(GET sums -1 s)
if(NOT s STREQUAL last)
    message(FATAL_ERROR "the last frame is not the one kept: ${s}, awaited ${last} (${OUT}/frames)")
endif()
message("${tty}PASS")
