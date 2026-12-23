# SPDX-License-Identifier: GPL-3.0-or-later
# xspe_input_defs(<out> <host>): the switches that the name of an input host gives (XSPE_INPUT_HOST, cmake/switch.cmake;
# docs/hid.md, "Back ends"), for the kit and for tests/cmake/input_hosts.cmake
#   CTIL_INPUT_<HOST>    its own
#   CTIL_INPUT_EXTERN    a back end in a file of its own: hid.c's none functions are left out. none has no file
#   CTIL_INPUT_RAWINPUT  every host whose name begins with rawinput: the keyboard and the mouse are hidraw.c's, whatever has
#                        the pads, and win_raw's window registers them and passes WM_INPUT on for this switch (winwin.c)
function(xspe_input_defs out host)
    string(TOUPPER ${host} name)
    set(defs CTIL_INPUT_${name})
    if(NOT host STREQUAL "none")
        list(APPEND defs CTIL_INPUT_EXTERN)
    endif()
    if(host MATCHES "^rawinput")
        list(APPEND defs CTIL_INPUT_RAWINPUT)
    endif()
    list(REMOVE_DUPLICATES defs)
    set(${out} ${defs} PARENT_SCOPE)
endfunction()
