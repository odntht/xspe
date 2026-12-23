# SPDX-License-Identifier: GPL-3.0-or-later
# xspe_gui_builder(TARGET): the C menu's builder as a program with no window, xmbtools, in the folder of the caller. Its
# sources are those that tools/gui/Makefile makes xmbtools of, read out of its lists.
function(xspe_gui_builder target)
    get_filename_component(gui ${CMAKE_CURRENT_FUNCTION_LIST_DIR}/.. ABSOLUTE)
    set(rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common)
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${gui}/Makefile)
    file(STRINGS ${gui}/Makefile lists REGEX "^(CORE|CLIOBJS|XMBCORE|XMBTOBJS) = ")
    string(REGEX MATCHALL "[a-z0-9]+[.]o" objects "${lists}")
    list(REMOVE_DUPLICATES objects)
    list(REMOVE_ITEM objects ui.o)
    if(NOT build.o IN_LIST objects OR NOT cli.o IN_LIST objects OR NOT nofe.o IN_LIST objects)
        message(FATAL_ERROR "tools/gui/Makefile: xmbtools is made of ${objects}, read out of CORE, CLIOBJS, XMBCORE and XMBTOBJS")
    endif()
    list(TRANSFORM objects REPLACE "^(.*)[.]o$" "${gui}/\\1.c")
    # its logic in Lisp (ui/), as the Makefile lowers it
    set(ui ${CMAKE_CURRENT_BINARY_DIR}/builder-ui.c)
    set(lisp ${PROJECT_SOURCE_DIR}/src/core/package.lisp ${PROJECT_SOURCE_DIR}/src/core/types.lisp
        ${PROJECT_SOURCE_DIR}/src/core/bits.lisp ${PROJECT_SOURCE_DIR}/src/core/host.lisp ${gui}/ui/package.lisp ${gui}/ui/edit.lisp)
    add_custom_command(OUTPUT ${ui}
        COMMAND $<TARGET_FILE:ctil> --emit ${ui} --prefix gui -R ui/xmbhost ${lisp}
        WORKING_DIRECTORY ${gui} DEPENDS ctil ${gui}/ui/xmbhost.h ${lisp} VERBATIM)
    add_executable(${target} ${objects} ${ui})
    set_source_files_properties(${ui} PROPERTIES COMPILE_OPTIONS -w)
    set_target_properties(${target} PROPERTIES OUTPUT_NAME xmbtools C_STANDARD 99 C_EXTENSIONS OFF)
    target_compile_definitions(${target} PRIVATE GUI_SRC="${PROJECT_SOURCE_DIR}" GUI_VERSION="cmake")
    target_include_directories(${target} PRIVATE ${gui} ${rt})
    target_link_libraries(${target} PRIVATE m)
    # the update of the sources (sync.c), where libgit2 is here, as in the Makefile
    find_package(PkgConfig QUIET)
    if(PkgConfig_FOUND)
        pkg_check_modules(XSPE_LIBGIT2 QUIET libgit2)
    endif()
    if(XSPE_LIBGIT2_FOUND)
        target_compile_definitions(${target} PRIVATE XSPE_HAVE_LIBGIT2)
        target_include_directories(${target} PRIVATE ${XSPE_LIBGIT2_INCLUDE_DIRS})
        target_link_libraries(${target} PRIVATE ${XSPE_LIBGIT2_LINK_LIBRARIES})
    endif()
endfunction()
