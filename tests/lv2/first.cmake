# SPDX-License-Identifier: GPL-3.0-or-later
# The smallest program for the PS3's GameOS (first.c), made as the kit for LV2 is (tools/lv2/lv2prog.cmake: clang and
# ld.lld, no SDK) and run in the PS3 kit of this build: its lines on the TTY, the file it writes and its status.
# Then a save state of it (docs/run.md, "Save states"): the kit loads what it saved, and refuses another version's.
# cmake -DCTIL=<ctil> [-DCTIL_OPTS=@<file>] -DCC=<clang> -DLLD=<ld.lld> -DSRC=<source> -DOUT=<dir> -DKIT=<PS3 kit>
#       [-DFLASH=<a PS3's dev_flash>] [-DPYTHON=<python3>] -P first.cmake
# FLASH: an mle kit enters the program through the firmware's liblv2, as the console does.
cmake_minimum_required(VERSION 3.28)
include(${SRC}/tools/lv2/lv2prog.cmake)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT})
xspe_lv2_program(${OUT}/first.elf ${CTIL} "${CTIL_OPTS}" ${CC} ${LLD} ${SRC} -DFIRST_WAIT_S=0
    -- ${CMAKE_CURRENT_LIST_DIR}/first.c)
set(flash)
if(FLASH)
    set(flash --flash ${FLASH})
endif()
# the ELF, and packed: a SELF by itself, and the package that installs it (tools/lv2/lv2pack.py)
set(forms elf)
if(PYTHON)
    set(pack ${PYTHON} ${SRC}/tools/lv2/lv2pack.py)
    list(APPEND forms self pkg)
    execute_process(COMMAND ${pack} self ${OUT}/first.elf ${OUT}/first.self COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND ${pack} pkg --id XSPE00001 --title first ${OUT}/first.elf ${OUT}/first.pkg
        COMMAND_ERROR_IS_FATAL ANY)
endif()
foreach(form ${forms})
    set(d ${OUT}/${form})
    file(MAKE_DIRECTORY ${d}/fs/dev_hdd0)
    execute_process(COMMAND ${CMAKE_COMMAND} -E env --unset=DISPLAY --unset=WAYLAND_DISPLAY XDG_DATA_HOME=${d}/data
            ${KIT} --no-gpu --deterministic --insns 100M --fs-root ${d}/fs ${flash} --tty ${d}/tty.log ${OUT}/first.${form}
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
    file(WRITE ${d}/log.txt "${out}${err}")
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "${form}: the PS3 kit failed (${rc}); see ${d}/log.txt\n${err}")
    endif()
    set(tty "")
    if(EXISTS ${d}/tty.log)
        file(READ ${d}/tty.log tty)
    endif()
    if(NOT tty MATCHES "^first: started\nfirst: argument [^\n]+\nfirst: done\n$")
        message(FATAL_ERROR "${form}: the program's lines on the TTY are not what it says when all is right:\n${tty}")
    endif()
    if(NOT "${out}${err}" MATCHES "process exit 3\n")
        message(FATAL_ERROR "${form}: the program did not end with status 3; see ${d}/log.txt")
    endif()
    set(text "")
    if(EXISTS ${d}/fs/dev_hdd0/first.txt)
        file(READ ${d}/fs/dev_hdd0/first.txt text)
    endif()
    if(NOT text STREQUAL "written on LV2\n")
        message(FATAL_ERROR "${form}: /dev_hdd0/first.txt is not what the program wrote: \"${text}\"")
    endif()
    foreach(stage "1-started;started" "2-opened;its checks are right, and first.txt is open" "3-ends;ends with status 3")
        list(GET stage 0 name)
        list(GET stage 1 want)
        set(text "")
        if(EXISTS ${d}/fs/dev_hdd0/first-${name}.txt)
            file(READ ${d}/fs/dev_hdd0/first-${name}.txt text)
        endif()
        if(NOT text STREQUAL "${want}\n")
            message(FATAL_ERROR "${form}: /dev_hdd0/first-${name}.txt is \"${text}\"")
        endif()
    endforeach()
    message("${form}: PASS")
endforeach()
# control(VAR COMMANDS): what the kit says to these control commands, the program not run yet
function(control var commands)
    file(WRITE ${OUT}/commands.txt "${commands}quit\n")
    execute_process(COMMAND ${CMAKE_COMMAND} -E env --unset=DISPLAY --unset=WAYLAND_DISPLAY XDG_DATA_HOME=${OUT}/elf/data
            ${KIT} --no-gpu --deterministic --control --fs-root ${OUT}/elf/fs ${flash} ${OUT}/first.elf
        WORKING_DIRECTORY ${OUT} INPUT_FILE ${OUT}/commands.txt
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
    set(${var} "${out}${err}" PARENT_SCOPE)
endfunction()
control(own "save own.state\nload own.state\n")
if(NOT own MATCHES "ok saved frame 0\n" OR NOT own MATCHES "ok loaded frame 0\n")
    message(FATAL_ERROR "the kit does not load the state it saved:\n${own}")
endif()
if(PYTHON)
    # the version is a 32-bit global of the state: its name, its size (8 bytes) and its value
    execute_process(COMMAND ${PYTHON} -c "
import sys
b = bytearray(open('own.state', 'rb').read())
i = b.lower().find(b'state_version'); j = b.find(b'\\x04' + bytes(7), i)
if i < 0 or j < 0 or j - i > 40: sys.exit('the state holds no version')
b[j + 8] += 1
open('other.state', 'wb').write(b)" WORKING_DIRECTORY ${OUT} RESULT_VARIABLE rc ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "the version was not found in the state: ${err}")
    endif()
    control(other "load other.state\n")
    if(NOT other MATCHES "saved by another version of this machine's kit and is not loaded.*it is of version [0-9]+, this kit loads version [0-9]+")
        message(FATAL_ERROR "a state of another version was not refused by name:\n${other}")
    endif()
endif()
message("state: PASS")
