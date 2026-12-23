# SPDX-License-Identifier: GPL-3.0-or-later
# Each form of devregslips.lisp alone after the devices of devregbox.lisp: ctil stops with its reason.
#   cmake -DCTIL=... "-DFILES=a.lisp|b.lisp" -DSLIPS=devregslips.lisp -DGOLDEN=... -DOUT=DIR -P devregslips.cmake
string(REPLACE "|" ";" files "${FILES}")
file(STRINGS ${SLIPS} slips REGEX "^\\(")
file(MAKE_DIRECTORY ${OUT})
set(got "")
foreach(slip IN LISTS slips)
    file(WRITE ${OUT}/slip.lisp "(in-package :core)\n${slip}\n")
    execute_process(COMMAND ${CTIL} --eval ${files} ${OUT}/slip.lisp RESULT_VARIABLE rc OUTPUT_VARIABLE o ERROR_VARIABLE e)
    if(rc EQUAL 0)
        set(e "NOT REFUSED")
    endif()
    # the reason alone: not the file, not the form of the call
    string(REGEX REPLACE "^ctil: [^:]*:[0-9]+: " "" e "${e}")
    string(REGEX REPLACE ": \\([A-Z%-]+ .*" "" e "${e}")
    string(STRIP "${e}" e)
    string(APPEND got "${slip}\n  ${e}\n")
endforeach()
file(WRITE ${OUT}/slips.out "${got}")
execute_process(COMMAND ${CMAKE_COMMAND} -E compare_files ${GOLDEN} ${OUT}/slips.out RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "${OUT}/slips.out is not ${GOLDEN}:\n${got}")
endif()
