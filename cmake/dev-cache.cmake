# SPDX-License-Identifier: GPL-3.0-or-later
# Preload script for warm shared per-user build and test caches across trees:
#   cmake -C cmake/dev-cache.cmake -S <src> -B <build> -G Ninja ...
# Command-line -D overrides take precedence because none of these entries use FORCE.

if(CMAKE_HOST_WIN32)
    if(DEFINED ENV{LOCALAPPDATA} AND NOT "$ENV{LOCALAPPDATA}" STREQUAL "")
        set(_xspe_dev_cache_root "$ENV{LOCALAPPDATA}/xspe")
    elseif(DEFINED ENV{USERPROFILE} AND NOT "$ENV{USERPROFILE}" STREQUAL "")
        set(_xspe_dev_cache_root "$ENV{USERPROFILE}/.cache/xspe")
    else()
        set(_xspe_dev_cache_root "")
    endif()
else()
    if(DEFINED ENV{XDG_CACHE_HOME} AND NOT "$ENV{XDG_CACHE_HOME}" STREQUAL "")
        set(_xspe_dev_cache_root "$ENV{XDG_CACHE_HOME}/xspe")
    elseif(DEFINED ENV{HOME} AND NOT "$ENV{HOME}" STREQUAL "")
        set(_xspe_dev_cache_root "$ENV{HOME}/.cache/xspe")
    else()
        set(_xspe_dev_cache_root "")
    endif()
endif()

if(_xspe_dev_cache_root)
    cmake_path(SET _xspe_dev_cache_root NORMALIZE "${_xspe_dev_cache_root}")
endif()

find_program(_xspe_dev_ccache ccache)
if(_xspe_dev_ccache)
    set(XSPE_CCACHE "ON" CACHE STRING
        "compile through ccache (ON when ccache is installed and no CMAKE_C_COMPILER_LAUNCHER is set; OFF; empty: auto)")
endif()
unset(_xspe_dev_ccache CACHE)

if(_xspe_dev_cache_root)
    set(XSPE_CTIL_CACHE "${_xspe_dev_cache_root}/ctil-cache" CACHE STRING
        "the folder of ctil's run cache (empty: <build>/ctil-cache; OFF: none)")
    set(XSPE_SEARCH_CACHE "${_xspe_dev_cache_root}/search-cache" CACHE STRING
        "the folder of the plan searches' cache (empty: <build>/search-cache; OFF: none)")
    set(XSPE_DEPS_CACHE "${_xspe_dev_cache_root}/deps" CACHE PATH
        "Folder where FFmpeg, once built, is kept for every build tree to reuse (OFF: none)")
    if(DEFINED ENV{CPM_SOURCE_CACHE} AND NOT "$ENV{CPM_SOURCE_CACHE}" STREQUAL "")
        set(_xspe_dev_cpm "$ENV{CPM_SOURCE_CACHE}")
        cmake_path(SET _xspe_dev_cpm NORMALIZE "${_xspe_dev_cpm}")
    else()
        set(_xspe_dev_cpm "${_xspe_dev_cache_root}/cpm")
    endif()
    set(CPM_SOURCE_CACHE "${_xspe_dev_cpm}" CACHE PATH "Directory to download CPM dependencies")
    unset(_xspe_dev_cpm)
endif()

# a kit's plans from the published set of the nearest commit, each proved here, instead of searched (cmake/planset.cmake)
set(XSPE_PLAN_SET "auto" CACHE STRING
    "the plan set that the kit's plans are taken from and proved again: OFF, auto or a set's folder (cmake/planset.cmake)")

set(XSPE_CTIL_CACHE_MAX "8192" CACHE STRING "the most ctil's run cache may take, in MiB (0: no limit)")
unset(_xspe_dev_cache_root)
