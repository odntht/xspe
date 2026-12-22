# SPDX-License-Identifier: GPL-3.0-or-later
# gba_save_whole: eeprom.s with --saves on a save that is there (src/lib/savefile.lisp): when the new one cannot be
# written the old one stays, and the run says so; a full disk is noticed and the next try works; a file that a stop left
# beside it is written over; a save that is a symbolic link stays one; a save that is read-only stays as it is; one that
# is there and cannot be opened or read stops the run; a game code that can be in no file's name runs and keeps none.
# -DKIT= -DROM= -DFS=
cmake_minimum_required(VERSION 3.28)
set(sav ${FS}/gba/XSPE.sav)
file(REMOVE_RECURSE ${FS})
file(MAKE_DIRECTORY ${FS}/gba)
string(REPEAT "ABCDEFGH" 64 old)
file(WRITE ${sav} "${old}")
macro(play)
    execute_process(COMMAND ${KIT} --headless --no-gpu --deterministic --frames 10 --saves --fs-root ${FS} ${ROM}
        RESULT_VARIABLE rc OUTPUT_VARIABLE out ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "the kit: exit ${rc}\n${out}${err}")
    endif()
endmacro()
# no file can be made beside it, a directory has its name: said, tried again as the run ends, and said again
file(MAKE_DIRECTORY ${sav}.new)
play()
file(READ ${sav} now)
if(NOT now STREQUAL old)
    message(FATAL_ERROR "the save could not be written and did not stay as it was\n${out}${err}")
endif()
if(NOT "${out}${err}" MATCHES "save: cannot write /gba/XSPE.sav: the file stays as it was"
        OR NOT "${out}${err}" MATCHES "cannot write /gba/XSPE.sav at the end of the run")
    message(FATAL_ERROR "the save could not be written, and that is not said, then and at the end\n${out}${err}")
endif()
file(REMOVE_RECURSE ${sav}.new)
# no room, once: the file beside it leads to /dev/full. The bytes are counted, the file is removed, the next try works
file(CREATE_LINK /dev/full ${sav}.new SYMBOLIC)
play()
if(NOT "${out}${err}" MATCHES "cannot write /gba/XSPE.sav: .*save: /gba/XSPE.sav is written again")
    message(FATAL_ERROR "a full disk is not noticed, or nothing says that the next try worked\n${out}${err}")
endif()
file(WRITE ${sav} "${old}")
# one that a stop left, longer than a save: written over, not read
string(REPEAT "left" 300 left)
file(WRITE ${sav}.new "${left}")
play()
file(SIZE ${sav} size)
file(READ ${sav} block OFFSET 8 LIMIT 8 HEX)
if(NOT size EQUAL 512 OR NOT block STREQUAL "0123456789abcdef" OR EXISTS ${sav}.new)
    message(FATAL_ERROR "with room: ${size} bytes, block 1 ${block}, or a file left beside it\n${out}${err}")
endif()

# the save a symbolic link: the link stays, and the file it names is the new save; on this file system and, where
# /dev/shm is another, on that one
set(other /dev/shm/xspe-savewhole-$ENV{USER})
foreach(real ${FS}/real.sav ${other}.sav)
    if(real MATCHES "^/dev/shm/" AND NOT EXISTS /dev/shm)
        continue()
    endif()
    file(REMOVE ${sav} ${real})
    file(WRITE ${real} "${old}")
    file(CREATE_LINK ${real} ${sav} SYMBOLIC)
    play()
    file(READ ${real} block OFFSET 8 LIMIT 8 HEX)
    set(left "")
    if(EXISTS ${real}.new OR EXISTS ${sav}.new)
        set(left ", and a file is left beside it")
    endif()
    file(REMOVE ${real})
    if(NOT IS_SYMLINK ${sav} OR NOT block STREQUAL "0123456789abcdef" OR left)
        message(FATAL_ERROR "a link to ${real}: the link is gone or its file is the old save${left}\n${out}${err}")
    endif()
endforeach()

# the link's folder is not there, as on a drive that is away: the link stays, and the run says that nothing was written
file(REMOVE_RECURSE ${sav} ${FS}/away)
file(CREATE_LINK ${FS}/away/real.sav ${sav} SYMBOLIC)
play()
if(NOT IS_SYMLINK ${sav} OR EXISTS ${sav}.new
        OR NOT "${out}${err}" MATCHES "cannot write /gba/XSPE.sav at the end of the run")
    message(FATAL_ERROR "a link to a folder that is away: the link is gone, or nothing is said\n${out}${err}")
endif()
# the folder is there and the file is not: it is made there
file(MAKE_DIRECTORY ${FS}/away)
play()
if(NOT IS_SYMLINK ${sav} OR NOT EXISTS ${FS}/away/real.sav)
    message(FATAL_ERROR
        "a link to a file that is not there yet: the link is gone, or the file is not made\n${out}${err}")
endif()
file(SIZE ${FS}/away/real.sav size)
if(NOT size EQUAL 512)
    message(FATAL_ERROR "a link to a file that is not there yet: ${size} bytes\n${out}${err}")
endif()

# a save that only its user may read stays so
file(REMOVE ${sav})
file(WRITE ${sav} "${old}")
file(CHMOD ${sav} PERMISSIONS OWNER_READ OWNER_WRITE)
play()
execute_process(COMMAND ls -l ${sav} OUTPUT_VARIABLE mode)
if(NOT mode MATCHES "^-rw-------")
    message(FATAL_ERROR "a private save is not private any more: ${mode}")
endif()

# a save that is read-only is not replaced, though its folder would let it: it stays, and that is said. Root may write
# any file, so nothing refuses root there
execute_process(COMMAND id -u OUTPUT_VARIABLE uid OUTPUT_STRIP_TRAILING_WHITESPACE)
if(uid STREQUAL "0")
    message(STATUS "gba_save_whole: the read-only save is skipped, this run is root's")
else()
    foreach(link "" "a link to ")
        file(REMOVE ${sav} ${FS}/real.sav)
        set(real ${sav})
        if(link)
            set(real ${FS}/real.sav)
            file(CREATE_LINK ${real} ${sav} SYMBOLIC)
        endif()
        file(WRITE ${real} "${old}")
        file(CHMOD ${real} PERMISSIONS OWNER_READ)
        play()
        file(READ ${real} now)
        if(NOT now STREQUAL old OR EXISTS ${sav}.new
                OR NOT "${out}${err}" MATCHES "cannot write /gba/XSPE.sav at the end of the run")
            message(FATAL_ERROR "${link}a read-only save: it was replaced, or nothing is said\n${out}${err}")
        endif()
    endforeach()
endif()

# a save that is there and cannot be opened, a link to itself: nothing is run, and it stays
file(REMOVE ${sav})
file(CREATE_LINK XSPE.sav ${sav} SYMBOLIC)
execute_process(COMMAND ${KIT} --headless --no-gpu --deterministic --frames 10 --saves --fs-root ${FS} ${ROM}
    RESULT_VARIABLE rc OUTPUT_VARIABLE out ERROR_VARIABLE err)
if(rc EQUAL 0 OR NOT IS_SYMLINK ${sav} OR NOT "${out}${err}" MATCHES "is there and cannot be opened")
    message(FATAL_ERROR "a save that cannot be opened: exit ${rc}\n${out}${err}")
endif()

# one that is opened and then cannot be read (the kit's own memory, whose address 0 is no memory): the same
if(EXISTS /proc/self/mem)
    file(REMOVE ${sav})
    file(CREATE_LINK /proc/self/mem ${sav} SYMBOLIC)
    execute_process(COMMAND ${KIT} --headless --no-gpu --deterministic --frames 10 --saves --fs-root ${FS} ${ROM}
        RESULT_VARIABLE rc OUTPUT_VARIABLE out ERROR_VARIABLE err)
    if(rc EQUAL 0 OR NOT IS_SYMLINK ${sav} OR NOT "${out}${err}" MATCHES "is there and cannot be read")
        message(FATAL_ERROR "a save that cannot be read: exit ${rc}\n${out}${err}")
    endif()
endif()

# a game code of four zeros, as homebrew has it, can be in no file's name: the game runs, that is said once, no file
file(REMOVE_RECURSE ${FS})
file(MAKE_DIRECTORY ${FS})
file(COPY_FILE ${ROM} ${FS}/nocode.gba)
execute_process(COMMAND dd if=/dev/zero of=${FS}/nocode.gba bs=1 seek=172 count=4 conv=notrunc
    RESULT_VARIABLE rc ERROR_QUIET)
set(ROM ${FS}/nocode.gba)
play()
string(REGEX MATCHALL "the game's code \\(00000000h\\) can be in no file's name" told "${out}${err}")
list(LENGTH told n)
file(GLOB made ${FS}/gba/*)
if(NOT n EQUAL 1 OR made)
    message(FATAL_ERROR "a game code of zeros: said ${n} times, files ${made}\n${out}${err}")
endif()
