# SPDX-License-Identifier: GPL-3.0-or-later
# XSPE_CTIL_CACHE: the folder where ctil keeps whole runs (ctil --cache, tools/btil/src/runcache.c), as ccache
# keeps compilations: the machine's C (kit.c) and the plans and tables the build makes with ctil --eval
# (cmake/isplans.cmake). A run is named by the digest of ctil, of its options and of the bytes of the files it
# was started with, and kept with what it read besides: a build that would read the same takes the bytes
# and runs nothing. A change to any input is another name, run whole.
#   (empty)        the user's own folder, xspe/ctil-cache beside the other caches (cmake/usercache.cmake): every tree of
#                  the user shares it, within one limit
#   BUILD          <build>/ctil-cache:
#                  each tree keeps its own (a branch switched back, a change taken back)
#   /an/abs/path   another folder that trees share: a new tree of sources another tree has built takes its runs
#                  (the trees' ctil binaries the same but for where their sources are: the same sources,
#                  compiler and flags, no debug information, which holds paths)
#   OFF            nothing kept: every run runs
# XSPE_CTIL_CACHE_MAX: the most the folder's results may take on the disk, in MiB (0: no limit): their blocks,
# a fraction of their size where the file system compresses. Past it, a run that keeps a result removes the
# ones taken or kept longest ago.
# ctil copies a run's streams through a process of its own (or threads on Windows): a host with neither
# keeps none.
include(${CMAKE_CURRENT_LIST_DIR}/usercache.cmake)
set(XSPE_CTIL_CACHE "" CACHE STRING
    "the folder of ctil's run cache (empty: the user's, xspe/ctil-cache; BUILD: <build>/ctil-cache; OFF: none)")
set(XSPE_CTIL_CACHE_MAX 8192 CACHE STRING "the most ctil's run cache may take, in MiB (0: no limit)")
if(NOT XSPE_CTIL_CACHE_MAX MATCHES "^[0-9]+$")
    message(FATAL_ERROR "XSPE_CTIL_CACHE_MAX=${XSPE_CTIL_CACHE_MAX} is not a count of MiB from 0 (0: no limit)")
endif()
if(XSPE_CTIL_CACHE STREQUAL "OFF")
    set(xspe_ctil_cache "")
elseif(NOT CMAKE_HOST_UNIX AND NOT CMAKE_HOST_WIN32)
    if(NOT XSPE_CTIL_CACHE STREQUAL "")
        message(FATAL_ERROR "XSPE_CTIL_CACHE=${XSPE_CTIL_CACHE}: ctil keeps no runs on this host; "
            "only OFF or empty here")
    endif()
    set(xspe_ctil_cache "")
elseif(XSPE_CTIL_CACHE STREQUAL "BUILD")
    set(xspe_ctil_cache ${CMAKE_BINARY_DIR}/ctil-cache)
elseif(XSPE_CTIL_CACHE STREQUAL "")
    xspe_user_cache(xspe_ctil_cache ctil-cache)
    if(NOT xspe_ctil_cache)
        message(STATUS "ctil's run cache: not the user's, as ${xspe_ctil_cache_WHY}: this tree keeps its own")
        set(xspe_ctil_cache ${CMAKE_BINARY_DIR}/ctil-cache)
    endif()
elseif(IS_ABSOLUTE "${XSPE_CTIL_CACHE}")
    set(xspe_ctil_cache ${XSPE_CTIL_CACHE})
else()
    message(FATAL_ERROR "XSPE_CTIL_CACHE=${XSPE_CTIL_CACHE} is neither an absolute path nor BUILD nor OFF "
        "(empty: the user's folder; BUILD: ${CMAKE_BINARY_DIR}/ctil-cache)")
endif()
# ctil's arguments, and cmake/isplans.cmake's
if(xspe_ctil_cache)
    file(MAKE_DIRECTORY ${xspe_ctil_cache})
    set(xspe_ctil_cache_args --cache ${xspe_ctil_cache} --cache-max ${XSPE_CTIL_CACHE_MAX})
    set(xspe_isplans_cache -DCACHE=${xspe_ctil_cache} -DCACHE_MAX=${XSPE_CTIL_CACHE_MAX})
    message(STATUS "ctil's run cache: ${xspe_ctil_cache} (at most ${XSPE_CTIL_CACHE_MAX} MiB, -DXSPE_CTIL_CACHE_MAX=, 0: no limit; -DXSPE_CTIL_CACHE=OFF: none)")
else()
    set(xspe_ctil_cache_args)
    set(xspe_isplans_cache)
    if(CMAKE_HOST_UNIX OR CMAKE_HOST_WIN32)
        message(STATUS "ctil's run cache: OFF (every run runs)")
    else()
        message(STATUS "ctil's run cache: OFF (ctil keeps no runs on this host)")
    endif()
endif()
