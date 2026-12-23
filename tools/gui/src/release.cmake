# SPDX-License-Identifier: GPL-3.0-or-later
# XSPE_XMB_RELEASE=windows: the Lisp menu as C for another system than this build's, for the compilers of the releases
# (tools/dist/dist.sh): the C is one for every CPU of the system, so a release needs its compiler and no CMake of its own.
#   cmake -S . -B BUILD -DXSPE_MACHINE=cbc -DXSPE_XMB_RELEASE=windows && cmake --build BUILD --target xspe_xmb_release
#   x86_64-w64-mingw32-clang -O2 @BUILD/xmb-windows/menu.rsp -o xspe.exe
#   x86_64-w64-mingw32-clang -O2 @BUILD/xmb-windows/builder.rsp -o xmbtools.exe
# Each .rsp has the C files, their flags and the system's libraries. The builder has no libgit2 in it: the caller adds
# -DXSPE_HAVE_LIBGIT2 and what its own one needs.
include(${CMAKE_CURRENT_LIST_DIR}/files.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/builder.cmake)

include(${PROJECT_SOURCE_DIR}/cmake/inputhost.cmake)

# a system: ctil's resolute, its window host, its input host, its files under tools/ctil/resolute, their switches beside
# the input host's own (those that cmake/kit.cmake and cmake/window.cmake give for the same hosts), what the linker takes
set(xmb_windows win32 win_raw rawinput_xinput_dll
    "win32/win32.c|unix/media.c|screen/screen.c|window/winwin.c|win32/hidraw.c|win32/hidxinput.c"
    "CTIL_WINDOW_WIN|CTIL_WINDOW_WIN_RAW|CTIL_XINPUT|CTIL_XINPUT_DLL"
    "-static|-mwindows|-luser32|-lgdi32|-lwinmm|-lws2_32")
set(xmb_windows_builder "win/winport.c" "-static|-lws2_32")

add_custom_target(xspe_xmb_release)
foreach(system IN LISTS XSPE_XMB_RELEASE)
    if(NOT DEFINED xmb_${system})
        message(FATAL_ERROR "XSPE_XMB_RELEASE=${XSPE_XMB_RELEASE}: ${system} is not described in tools/gui/src/release.cmake (windows is)")
    endif()
    list(GET xmb_${system} 0 resolute)
    list(GET xmb_${system} 1 window)
    list(GET xmb_${system} 2 input)
    foreach(k 3 4 5)
        list(GET xmb_${system} ${k} v)
        string(REPLACE "|" ";" xmb_${k} "${v}")
    endforeach()
    set(dir ${CMAKE_BINARY_DIR}/xmb-${system})
    file(MAKE_DIRECTORY ${dir})
    xspe_gui_program(program SYSTEM ${system} WINDOW ${window} PRESENTER sw DIR ${dir} TARGET xspe_xmb_program_${system})
    set(lisp ${XSPE_CORE} ${XSPE_LIB} ${PROJECT_SOURCE_DIR}/src/run/package.lisp ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp
        ${XSPE_PRESENT_SW} ${XSPE_GUI} ${program} ${CMAKE_CURRENT_LIST_DIR}/present.lisp)
    xspe_write_rsp(${dir}/lisp.rsp ${lisp})
    add_custom_command(OUTPUT ${dir}/xmb.c
        COMMAND $<TARGET_FILE:ctil> @${xspe_ctilw_rsp} --emit ${dir}/xmb.c ${xspe_ctil_cache_args} -R ${resolute},screen --prefix xmb
            @${dir}/lisp.rsp
        DEPENDS ctil ${dir}/lisp.rsp ${xspe_ctilw_rsp} ${lisp} VERBATIM)
    set(rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute)
    xspe_input_defs(defs ${input})
    list(APPEND xmb_4 ${defs})
    list(TRANSFORM xmb_3 PREPEND ${rt}/)
    list(TRANSFORM xmb_4 PREPEND -D)
    set(menu -std=gnu99 -ffp-contract=off -DCTIL_PREFIX=xmb -DCTIL_AUDIO_NONE -DCTIL_WINDOW_NO_VULKAN "-DCTIL_WINDOW_HOST=\\\"${window}\\\"" ${xmb_4}
        -I${rt}/common -I${rt}/unix -I${rt}/${resolute} -I${rt}/screen -I${rt}/window -I${rt}/android ${dir}/xmb.c ${xmb_3} ${xmb_5})
    list(JOIN menu "\n" menu)
    file(CONFIGURE OUTPUT ${dir}/menu.rsp CONTENT "${menu}\n")
    # what makes emulators from the menu
    xspe_gui_builder_files(files ${dir})
    list(GET xmb_${system}_builder 0 more)
    list(GET xmb_${system}_builder 1 libs)
    string(REPLACE "|" ";" libs "${libs}")
    get_filename_component(gui ${CMAKE_CURRENT_LIST_DIR}/.. ABSOLUTE)
    get_filename_component(own ${gui}/${more} DIRECTORY)
    set(builder -std=c99 "-DGUI_SRC=\\\"\\\"" -DGUI_VERSION=\\\"release\\\" -I${own} -I${gui} -I${rt}/common ${files} ${gui}/${more} ${libs})
    list(JOIN builder "\n" builder)
    file(CONFIGURE OUTPUT ${dir}/builder.rsp CONTENT "${builder}\n")
    add_custom_target(xspe_xmb_release_${system} DEPENDS ${dir}/xmb.c ${dir}/builder-ui.c)
    add_dependencies(xspe_xmb_release_${system} xspe_xmb_program_${system})
    add_dependencies(xspe_xmb_release xspe_xmb_release_${system})
endforeach()
