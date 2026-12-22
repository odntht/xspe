# SPDX-License-Identifier: GPL-3.0-or-later
# A state of a Switch or a Switch 2 in a build with the kernel, or of a Switch in one with the board (lle), would not be
# whole (machine-state-lacks-p): --load-state is refused by name with the options, exit 2, before the image is read (none
# is needed), also with --deterministic. WANT is what the state lacks, as the line says it.
# cmake -DKIT=<kit> -DOUT=<folder> "-DWANT=..." -P stateopt.cmake
cmake_minimum_required(VERSION 3.28)
file(MAKE_DIRECTORY ${OUT})
execute_process(COMMAND ${KIT} --no-gpu --headless --deterministic --load-state none.state no-such-image.nsp
    WORKING_DIRECTORY ${OUT} OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
string(FIND "${out}${err}" "--load-state: a state does not hold ${WANT} part of the machine yet" at)
if(at LESS 0 OR NOT rc EQUAL 2)
    message(FATAL_ERROR "--load-state was not refused by name with exit 2, but ${rc}:\n${out}${err}")
endif()
message("a state is refused by name")
