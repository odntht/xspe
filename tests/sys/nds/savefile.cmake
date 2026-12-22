# SPDX-License-Identifier: GPL-3.0-or-later
# nds_save_file: save.nds and its variants (save7.s) run with --saves: a new file; a file of each chip's size, which
# keeps its size and every byte but the one the program counts in; the files a chip does not fit, which stay as they
# are; a file that cannot be opened or read, which stops the run; and a game code that can be in no file's name, which
# runs and keeps none. -DKIT= -DCARDS= -DFS=
cmake_minimum_required(VERSION 3.28)
file(REMOVE_RECURSE ${FS})
file(MAKE_DIRECTORY ${FS}/nds)
set(sav ${FS}/nds/XSPE.sav)

# CARD run with the options after it: its exit code in rc, what it said in said
macro(play card)
    execute_process(COMMAND ${KIT} --headless --no-gpu --deterministic --frames 10 --saves --fs-root ${FS}
        --peek 0x02300000 ${ARGN} ${CARDS}/${card}.nds RESULT_VARIABLE rc OUTPUT_VARIABLE said ERROR_VARIABLE err)
    string(APPEND said "${err}")
endmacro()
macro(expect_count what count)
    if(NOT rc EQUAL 0 OR NOT said MATCHES "peek 02300000 000000${count}\npeek 02300004 600D600D")
        message(FATAL_ERROR "${what}: exit ${rc}, not the count ${count}\n${said}")
    endif()
endmacro()
# SIZE bytes, "ABCDEFGH" again and again
function(pattern var size)
    math(EXPR n "${size} / 8 + 1")
    string(REPEAT "ABCDEFGH" ${n} s)
    string(SUBSTRING "${s}" 0 ${size} s)
    set(${var} "${s}" PARENT_SCOPE)
endfunction()
# the file is TEXT, or TEXT with the counted byte one up (a B for its A), and SIZE bytes long
function(expect_file what text size)
    file(SIZE ${sav} have)
    string(LENGTH "${text}" n)
    file(READ ${sav} got LIMIT ${n})
    if(NOT have EQUAL size OR NOT got STREQUAL text)
        message(FATAL_ERROR "${what}: the file has ${have} bytes (want ${size}), or other bytes than it should")
    endif()
endfunction()
function(counted var text)
    string(SUBSTRING "${text}" 0 16 a)
    string(SUBSTRING "${text}" 17 -1 b)
    set(${var} "${a}B${b}" PARENT_SCOPE)
endfunction()

# no file and nobody to name the chip: none is made, and the run says what is wanted; with --save-size it is made, and
# read again
play(save)
expect_count("no file" 01)
if(EXISTS ${sav} OR NOT said MATCHES "none is written; --save-size")
    message(FATAL_ERROR "no file, no --save-size: a file was made, or nothing said\n${said}")
endif()
play(save --save-size 8192)
expect_count("a new file" 01)
play(save)
expect_count("its second run" 02)
file(SIZE ${sav} size)
if(NOT size EQUAL 8192)
    message(FATAL_ERROR "the new save file has ${size} bytes, not 8192")
endif()

# a file of each size
foreach(c 512:save1 8192:save 65536:save 131072:save3 262144:savef 524288:savef 1048576:savef)
    string(REPLACE ":" ";" c ${c})
    list(GET c 0 size)
    list(GET c 1 card)
    pattern(text ${size})
    file(WRITE ${sav} "${text}")
    play(${card})
    expect_count("a file of ${size} bytes" 42)
    counted(text "${text}")
    expect_file("a file of ${size} bytes" "${text}" ${size})
endforeach()

# 3000 bytes, no chip's size: the chip is a guess, the file stays; --save-size says it, and the file grows
pattern(text 3000)
file(WRITE ${sav} "${text}")
play(save)
expect_count("3000 bytes" 42)
if(NOT said MATCHES "the file is not written in this run")
    message(FATAL_ERROR "3000 bytes: the guess is not said\n${said}")
endif()
expect_file("3000 bytes, guessed" "${text}" 3000)
play(save --save-size 512)
if(rc EQUAL 0 OR NOT said MATCHES "has 3000 bytes, the save memory 512")
    message(FATAL_ERROR "3000 bytes for a chip of 512: exit ${rc}\n${said}")
endif()
expect_file("3000 bytes for a chip of 512" "${text}" 3000)
play(save --save-size 65536)
expect_count("3000 bytes, --save-size 65536" 42)
counted(text "${text}")
expect_file("3000 bytes, --save-size 65536" "${text}" 65536)

# longer than any chip
pattern(text 1048577)
file(WRITE ${sav} "${text}")
play(savef)
if(rc EQUAL 0 OR NOT said MATCHES "has more than 1048576 bytes")
    message(FATAL_ERROR "1048577 bytes: exit ${rc}\n${said}")
endif()
expect_file("1048577 bytes" "${text}" 1048577)

# a save that is there and cannot be opened, a link to itself: nothing is run, and it stays
file(REMOVE ${sav})
file(CREATE_LINK XSPE.sav ${sav} SYMBOLIC)
play(save --save-size 8192)
if(rc EQUAL 0 OR NOT IS_SYMLINK ${sav} OR NOT said MATCHES "is there and cannot be opened")
    message(FATAL_ERROR "a save that cannot be opened: exit ${rc}\n${said}")
endif()

# one that is opened and then cannot be read (the kit's own memory, whose address 0 is no memory): the same
if(EXISTS /proc/self/mem)
    file(REMOVE ${sav})
    file(CREATE_LINK /proc/self/mem ${sav} SYMBOLIC)
    play(save --save-size 8192)
    if(rc EQUAL 0 OR NOT IS_SYMLINK ${sav} OR NOT said MATCHES "is there and cannot be read")
        message(FATAL_ERROR "a save that cannot be read: exit ${rc}\n${said}")
    endif()
endif()

# a game code of four zeros, as homebrew may have it, can be in no file's name: the card runs, that is said once, and
# no file is made
file(REMOVE_RECURSE ${FS})
file(MAKE_DIRECTORY ${FS})
file(COPY_FILE ${CARDS}/save.nds ${FS}/nocode.nds)
execute_process(COMMAND dd if=/dev/zero of=${FS}/nocode.nds bs=1 seek=12 count=4 conv=notrunc
    RESULT_VARIABLE rc ERROR_QUIET)
set(CARDS ${FS})
play(nocode --save-size 8192)
expect_count("a game code of zeros" 01)
string(REGEX MATCHALL "the game's code \\(00000000h\\) can be in no file's name" told "${said}")
list(LENGTH told n)
file(GLOB made ${FS}/nds/*)
if(NOT n EQUAL 1 OR made)
    message(FATAL_ERROR "a game code of zeros: said ${n} times, files ${made}\n${said}")
endif()
