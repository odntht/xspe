# SPDX-License-Identifier: GPL-3.0-or-later
# A save state holds the machine's sound channels (docs/run.md, "Save states"). IMAGE starts a channel, writes the
# sound's status register to PEEK's word at each frame, and turns the channel off after some thirty frames; so the
# word is ON early and OFF later. A state saved early and loaded late must give ON again: a state without the sound
# device leaves the running game's, OFF. Then the state's version is changed in the file: the kit refuses it.
# cmake -DKIT=<kit> -DIMAGE=<cartridge> -DPEEK=<address> -DON=<8 digits> -DOFF=<8 digits> -DPYTHON=... -DOUT=dir
#       -P statesnd.cmake
cmake_minimum_required(VERSION 3.28)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT})
# control(VAR COMMANDS): the run's stdout and stderr under these control commands
function(control var commands)
    file(WRITE ${OUT}/commands.txt "${commands}quit\n")
    execute_process(COMMAND ${KIT} --headless --no-gpu --deterministic --control --peek ${PEEK} ${IMAGE}
        WORKING_DIRECTORY ${OUT} INPUT_FILE ${OUT}/commands.txt
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 120)
    set(${var} "${out}${err}" PARENT_SCOPE)
endfunction()
string(REGEX REPLACE "^0x" "" at "${PEEK}")
function(want what got value)
    if(NOT got MATCHES "peek 0*${at} ${value}")
        message(FATAL_ERROR "${what}: the word at ${PEEK} is not ${value}:\n${got}")
    endif()
endfunction()
control(early "run 10\nsave early.state\n")
want("early, the channel plays" "${early}" ${ON})
control(late "run 50\n")
want("late, the image turned the channel off" "${late}" ${OFF})
control(back "run 50\nload early.state\nrun 5\n")
want("late, then the early state loaded" "${back}" ${ON})
# the version is a 32-bit global of the state: its name, a zero-free length before it, then its size (8 bytes) and value
execute_process(COMMAND ${PYTHON} -c "
import sys
b = bytearray(open('early.state', 'rb').read())
i = b.lower().find(b'state_version'); n = b'\\x04' + bytes(7)
j = b.find(n, i)
if i < 0 or j < 0 or j - i > 40: sys.exit('the state holds no version')
b[j + 8] += 1
open('other.state', 'wb').write(b)" WORKING_DIRECTORY ${OUT} RESULT_VARIABLE rc ERROR_VARIABLE err)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "the version was not found in the state: ${err}")
endif()
control(other "run 5\nload other.state\n")
if(NOT other MATCHES "saved by another version of this machine's kit and is not loaded.*it is of version [0-9]+, this kit loads version [0-9]+")
    message(FATAL_ERROR "a state of another version was not refused by name:\n${other}")
endif()
message("the sound channel comes back with the state; another version is refused")
