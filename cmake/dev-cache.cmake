# SPDX-License-Identifier: GPL-3.0-or-later
# Preload script with what a developer's build wants beside the defaults: the published plans, CPM's sources once for
# every tree, ccache:
#   cmake -C cmake/dev-cache.cmake -S <src> -B <build> -G Ninja ...
# Command-line -D overrides take precedence because none of these entries use FORCE. The caches of ctil's runs, of the
# plan searches and of FFmpeg's builds are the user's by default (cmake/usercache.cmake) and need nothing here.
include(${CMAKE_CURRENT_LIST_DIR}/usercache.cmake)

find_program(_xspe_dev_ccache ccache)
if(_xspe_dev_ccache)
    set(XSPE_CCACHE "ON" CACHE STRING
        "compile through ccache (ON when ccache is installed and no CMAKE_C_COMPILER_LAUNCHER is set; OFF; empty: auto)")
endif()
unset(_xspe_dev_ccache CACHE)

if(NOT "$ENV{CPM_SOURCE_CACHE}" STREQUAL "")
    cmake_path(SET _xspe_dev_cpm NORMALIZE "$ENV{CPM_SOURCE_CACHE}")
else()
    xspe_user_cache(_xspe_dev_cpm cpm)
endif()
if(_xspe_dev_cpm)
    set(CPM_SOURCE_CACHE "${_xspe_dev_cpm}" CACHE PATH "Directory to download CPM dependencies")
endif()
unset(_xspe_dev_cpm)

# a kit's plans from the published set of the nearest commit, each proved here, instead of searched (cmake/planset.cmake)
set(XSPE_PLAN_SET "auto" CACHE STRING
    "the plan set that the kit's plans are taken from and proved again: OFF, auto or a set's folder (cmake/planset.cmake)")
