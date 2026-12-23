# SPDX-License-Identifier: GPL-3.0-or-later
# A save state of a picture that is on the GPU alone (docs/run.md "Save states"): ASM, our own program, draws once
# through the machine's graphics processor and loops; a run with the GPU presenter shows it and saves a state
# (--control), a run from the state (--load-state) shows the same picture. What the save leaves on the device
# is lost at the load. DREW is a line of the first run's summary that says the device held it. DEVICE is the
# presenter's line for a device it opened (default: Vulkan's); prints "SKIP: ..." without one, and where OFF, the
# presenter's line for a device it does not draw on, is said. OTHER: options that a
# run from the same state is given besides, a list of "OPTIONS|REGEX": the same picture again, and REGEX in its output.
# cmake -DKIT=<kit> -DMC=<llvm-mc> -DOBJCOPY=<llvm-objcopy> -DASM=<file.s> -DTRIPLE=<triple> [-DMCPU=<cpu>]
#       -DDREW=<regex> [-DDEVICE=<regex>] [-DOFF=<regex>] [-DOTHER=<options|regex>;...] -DOUT=dir -P gpustate.cmake
cmake_minimum_required(VERSION 3.28)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT}/data)
set(ENV{XDG_DATA_HOME} ${OUT}/data)
function(run)
    execute_process(COMMAND ${ARGN} RESULT_VARIABLE rc OUTPUT_VARIABLE out ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "${ARGN}: ${rc}\n${out}${err}")
    endif()
endfunction()
if(NOT DEVICE)
    set(DEVICE "present: Vulkan device")
endif()
if(MCPU)
    set(mcpu -mcpu=${MCPU})
endif()
run(${MC} --triple=${TRIPLE} ${mcpu} -filetype=obj -o ${OUT}/image.o ${ASM})
run(${OBJCOPY} -O binary --only-section=.text ${OUT}/image.o ${OUT}/image)
# session(NAME COMMANDS ARGS...): KIT ARGS... image in the control mode, its output in NAME
function(session name commands)
    file(WRITE ${OUT}/${name}.txt "${commands}")
    execute_process(COMMAND ${KIT} --headless --deterministic --input-dev none --control ${ARGN} image
        WORKING_DIRECTORY ${OUT} INPUT_FILE ${OUT}/${name}.txt OUTPUT_VARIABLE out ERROR_VARIABLE err
        RESULT_VARIABLE rc TIMEOUT 300)
    if(NOT rc EQUAL 0 OR NOT EXISTS ${OUT}/kit-shot.ppm)
        message(FATAL_ERROR "${KIT} ${ARGN} (${name}): ${rc}\n${out}${err}")
    endif()
    file(RENAME ${OUT}/kit-shot.ppm ${OUT}/${name}.ppm)
    set(${name} "${out}${err}" PARENT_SCOPE)
endfunction()
session(before "run 4\nshot\nsave a.state\nquit\n")
if(NOT before MATCHES "${DEVICE}")
    message("SKIP: no device (no line \"${DEVICE}\"):\n${before}")
    return()
endif()
if(OFF AND before MATCHES "${OFF}")
    message("SKIP: \"${OFF}\":\n${before}")
    return()
endif()
if(NOT before MATCHES "${DREW}")
    message(FATAL_ERROR "the device did not hold the picture (no line \"${DREW}\"):\n${before}")
endif()
foreach(o "|" ${OTHER})
    string(REGEX MATCH "^([^|]*)[|](.*)$" o "${o}")
    set(says "${CMAKE_MATCH_2}")
    separate_arguments(options UNIX_COMMAND "${CMAKE_MATCH_1}")
    session(after "run 1\nshot\nquit\n" --load-state a.state ${options})
    execute_process(COMMAND ${CMAKE_COMMAND} -E compare_files ${OUT}/before.ppm ${OUT}/after.ppm RESULT_VARIABLE differ)
    if(differ)
        message(FATAL_ERROR "the picture after the load (${options}) is not the one before the save: ${OUT}/before.ppm, "
            "after.ppm\n${before}\n${after}")
    endif()
    if(NOT after MATCHES "${says}")
        message(FATAL_ERROR "the run from the state does not follow its options (${options}: no \"${says}\"):\n${after}")
    endif()
    message(STATUS "the same picture before the save and after the load: ${options}")
endforeach()
