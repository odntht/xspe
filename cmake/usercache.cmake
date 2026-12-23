# SPDX-License-Identifier: GPL-3.0-or-later
# xspe_user_cache(OUT NAME): the folder NAME of xspe's caches of the user who builds, as ccache has its own:
#   Windows             %LOCALAPPDATA%\xspe\NAME, else %USERPROFILE%\.cache\xspe\NAME
#   any other system    $XDG_CACHE_HOME/xspe/NAME, else $HOME/.cache/xspe/NAME
# "" when the environment names neither, or the folder cannot be made and written (a build with no home of its own);
# <OUT>_WHY then says which.
# Every tree of the user shares it: cmake/ctilcache.cmake, cmake/searchcache.cmake, cmake/deps_cache.cmake.
include_guard(GLOBAL)

function(xspe_user_cache out name)
    if(CMAKE_HOST_WIN32)
        set(places "LOCALAPPDATA=" "USERPROFILE=/.cache")
    else()
        set(places "XDG_CACHE_HOME=" "HOME=/.cache")
    endif()
    set(dir "")
    set(why "")
    foreach(p IN LISTS places)
        string(REGEX MATCH "^([^=]+)=(.*)$" _ "${p}")
        list(APPEND why ${CMAKE_MATCH_1})
        if(dir STREQUAL "" AND NOT "$ENV{${CMAKE_MATCH_1}}" STREQUAL "")
            set(dir "$ENV{${CMAKE_MATCH_1}}${CMAKE_MATCH_2}/xspe/${name}")
        endif()
    endforeach()
    list(JOIN why " and " why)
    if(dir STREQUAL "")
        set(why "${why} are not set")
    else()
        cmake_path(SET dir NORMALIZE "${dir}")
        set(why "")
        set(probe "${dir}/.writable")
        execute_process(COMMAND ${CMAKE_COMMAND} -E make_directory ${dir} RESULT_VARIABLE rc OUTPUT_QUIET ERROR_QUIET)
        if(rc EQUAL 0)
            execute_process(COMMAND ${CMAKE_COMMAND} -E touch ${probe} RESULT_VARIABLE rc OUTPUT_QUIET ERROR_QUIET)
        endif()
        if(NOT rc EQUAL 0)
            set(why "${dir} cannot be written")
            set(dir "")
        endif()
    endif()
    set(${out} "${dir}" PARENT_SCOPE)
    set(${out}_WHY "${why}" PARENT_SCOPE)
endfunction()
