# SPDX-License-Identifier: GPL-3.0-or-later
# nds_cold_settings: lle with fwset7.s as the ARM7's BIOS: with --saves what it writes of the flash from 3FA00h on is
# kept in nds/firmware.sav from one run to the next, the rest and a run without --saves keep nothing, a file of another
# size stays as it is, and the firmware's file is never written. -DKIT= -DIMAGES= -DFS=
cmake_minimum_required(VERSION 3.28)
file(REMOVE_RECURSE ${FS})
file(MAKE_DIRECTORY ${FS})
set(sav ${FS}/nds/firmware.sav)
set(fw ${FS}/firm.bin)
file(COPY ${IMAGES}/firm.bin DESTINATION ${FS})
file(SHA256 ${fw} fw_before)

# the ARM7's BIOS run with the options after it: what it said in said
macro(play bios7)
    execute_process(COMMAND ${KIT} --headless --no-gpu --deterministic --frames 5 --fs-root ${FS}
        --bios9 ${IMAGES}/bios9.bin --bios7 ${IMAGES}/${bios7}.bin --firmware ${fw} --peek 0x02000080 ${ARGN}
        RESULT_VARIABLE rc OUTPUT_VARIABLE said ERROR_VARIABLE err)
    string(APPEND said "${err}")
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "${bios7} ${ARGN}: exit ${rc}\n${said}")
    endif()
endmacro()
# the bytes read before: the settings', 3F9FFh's, 3FA00h's, 100h's
macro(expect_read what set below first low)
    set(want "peek 02000080 000000${set}\npeek 02000084 000000${below}\npeek 02000088 000000${first}\n")
    string(APPEND want "peek 0200008C 000000${low}\npeek 02000090 000000${set}\npeek 02000094 00000002\n")
    string(APPEND want "peek 02000098 00000000\n")
    string(FIND "${said}" "${want}" at)
    if(at EQUAL -1 OR NOT said MATCHES "peek 020000A0 600D600D")
        message(FATAL_ERROR "${what}: not the bytes ${set} ${below} ${first} ${low}, or the latch is wrong\n${said}")
    endif()
endmacro()
# the file: the firmware's bytes from 3FA00h (260608) on, its bytes 0 and 464h made N
function(expect_file what n)
    file(SIZE ${sav} size)
    if(NOT size EQUAL 1536)
        message(FATAL_ERROR "${what}: the file has ${size} bytes, not 1536")
    endif()
    file(READ ${fw} want OFFSET 260608 HEX)
    string(SUBSTRING "${want}" 2 2246 a)      # bytes 1 to 1123
    string(SUBSTRING "${want}" 2250 -1 b)     # byte 1125 on
    file(READ ${sav} got HEX)
    if(NOT got STREQUAL "${n}${a}${n}${b}")
        message(FATAL_ERROR "${what}: the file's bytes are not the firmware's with ${n} at 0 and 464h")
    endif()
endfunction()

play(fwset)
expect_read("without --saves" 00 00 00 00)
if(EXISTS ${sav})
    message(FATAL_ERROR "without --saves: a file was made")
endif()

# the run ends by the power off, before a vertical blank; the next one's writes go out at a vertical blank
play(fwoff --saves)
expect_read("a new file" 00 00 00 00)
if(NOT said MATCHES "turned the power off")
    message(FATAL_ERROR "the power was not turned off\n${said}")
endif()
expect_file("a new file, at the power off" 01)
string(REGEX MATCHALL "below 3FA00h" told "${said}")
list(LENGTH told n)
if(NOT n EQUAL 1)
    message(FATAL_ERROR "the write below 3FA00h is said ${n} times, not once\n${said}")
endif()
play(fwset --saves)
expect_read("the second run" 01 00 01 00)
expect_file("the second run, at a vertical blank" 02)
play(fwoff --saves)
expect_read("the third run" 02 00 02 00)

# another size: said, read neither, and left
foreach(size 1535 1537)
    string(REPEAT "A" ${size} text)
    file(WRITE ${sav} "${text}")
    foreach(bios7 fwset fwoff)
        play(${bios7} --saves)
        expect_read("a file of ${size} bytes" 00 00 00 00)
        string(REGEX MATCHALL "firmware\\.sav has ${size} bytes" told "${said}")
        list(LENGTH told n)
        file(READ ${sav} got)
        if(NOT n EQUAL 1 OR NOT got STREQUAL text)
            message(FATAL_ERROR "a file of ${size} bytes: said ${n} times, or the file was written\n${said}")
        endif()
    endforeach()
endforeach()

file(SHA256 ${fw} fw_after)
if(NOT fw_after STREQUAL fw_before)
    message(FATAL_ERROR "the firmware's file was written")
endif()
