# SPDX-License-Identifier: GPL-3.0-or-later
# XSPE_CCACHE: the C compiler through ccache, which keeps each compilation by its inputs and gives the
# object back to a build that compiles the same.
#   ON       through ccache (default when ccache is installed and no CMAKE_C_COMPILER_LAUNCHER is set);
#            an error when it is not installed, or when another launcher is set
#   (empty)  auto: through ccache when it is installed and no CMAKE_C_COMPILER_LAUNCHER is set (one that is set
#            stays as it is)
#   OFF      no launcher from here: the build as without ccache
# The launcher gives ccache the build tree as its base directory, so that a compilation whose paths are
# all in the tree reads the same in every tree. The C that comes from the source tree is named by a link in
# the build tree (xspe_ccache_dir: the resolutes, btil), in the compiles of the kit, ctil and its engines,
# and the tools: a new tree of sources another tree built takes its objects. With debug information ccache
# keeps a tree's objects for that tree (its hash_dir): the objects name it.
# XSPE_CCACHE_DIR: ccache's folder for this build, as XSPE_SEARCH_CACHE and XSPE_CTIL_CACHE name theirs.
#   (empty)        the environment variable CCACHE_DIR at the first configure when it is set, else ccache's
#                  own (its configuration's, ~/.cache/ccache)
#   /an/abs/path   that folder; any other value stops the configure, named
# The kit's ThinLTO link compiles its parts again, whole programs at a time: lld keeps the objects of that
# in <XSPE_CCACHE_DIR>/thinlto by the bytes of what went in, not by a path, and at most 4 GiB of them (without
# XSPE_CCACHE_DIR, or without ccache, in <build>/thinlto, for the tree's own links).

# xspe_ccache_launcher(<out> <ccache> <build tree> <ccache's folder, or empty>): the compiler launcher of a
# build in <build tree>
function(xspe_ccache_launcher out ccache tree dir)
    set(env "CCACHE_BASEDIR=${tree}")
    if(dir)
        list(APPEND env "CCACHE_DIR=${dir}")
    endif()
    set(${out} ${CMAKE_COMMAND} -E env ${env} ${ccache} PARENT_SCOPE)
endfunction()

# xspe_lto_cache(<out> <folder>): the options that make lld keep a ThinLTO link's objects in FOLDER
function(xspe_lto_cache out folder)
    set(${out} "-Wl,--thinlto-cache-dir=${folder}" "-Wl,--thinlto-cache-policy=cache_size_bytes=4g" PARENT_SCOPE)
endfunction()

# xspe_ccache_dir(<out> <folder> <name>): FOLDER, of the source tree, as the project's compiles name it: through
# ccache on a unix host the link <build>/NAME, a path every tree has; else FOLDER itself
function(xspe_ccache_dir out folder name)
    set(${out} ${folder} PARENT_SCOPE)
    if(CMAKE_C_COMPILER_LAUNCHER MATCHES "ccache" AND CMAKE_HOST_UNIX)
        file(CREATE_LINK ${folder} ${CMAKE_BINARY_DIR}/${name} SYMBOLIC)
        set(${out} ${CMAKE_BINARY_DIR}/${name} PARENT_SCOPE)
    endif()
endfunction()

# xspe_ccache_setup(): XSPE_CCACHE, and the launcher when it is ours (xspe_ccache then holds ccache's path)
macro(xspe_ccache_setup)
    set(_xspe_ccache_default "")
    if(NOT DEFINED XSPE_CCACHE AND NOT CMAKE_C_COMPILER_LAUNCHER)
        find_program(XSPE_CCACHE_PROGRAM ccache)
        if(XSPE_CCACHE_PROGRAM)
            set(_xspe_ccache_default "ON")
        endif()
    endif()
    set(XSPE_CCACHE "${_xspe_ccache_default}" CACHE STRING
        "compile through ccache (ON when ccache is installed and no CMAKE_C_COMPILER_LAUNCHER is set; OFF; empty: auto)")
    set(XSPE_CCACHE_DIR "$ENV{CCACHE_DIR}" CACHE STRING
        "ccache's folder for this build (empty: the environment's CCACHE_DIR at the first configure, else ccache's own)")
    if(XSPE_CCACHE_DIR AND NOT IS_ABSOLUTE "${XSPE_CCACHE_DIR}")
        message(FATAL_ERROR "XSPE_CCACHE_DIR=${XSPE_CCACHE_DIR} is not an absolute path (empty takes the "
            "environment's CCACHE_DIR at the first configure, else ccache's own folder)")
    endif()
    set(xspe_ccache "")
    if(NOT XSPE_CCACHE STREQUAL "" AND NOT XSPE_CCACHE STREQUAL "ON" AND NOT XSPE_CCACHE STREQUAL "OFF")
        message(FATAL_ERROR "XSPE_CCACHE=${XSPE_CCACHE} is none of ON, OFF and empty (empty: through ccache when "
            "it is installed and no CMAKE_C_COMPILER_LAUNCHER is set)")
    endif()
    if(XSPE_CCACHE STREQUAL "OFF")
        message(STATUS "ccache: OFF (XSPE_CCACHE)")
    elseif(CMAKE_C_COMPILER_LAUNCHER)
        if(XSPE_CCACHE STREQUAL "ON")
            message(FATAL_ERROR "XSPE_CCACHE=ON with CMAKE_C_COMPILER_LAUNCHER=${CMAKE_C_COMPILER_LAUNCHER}: "
                "one launcher or the other")
        endif()
        message(STATUS "ccache: not set from here, CMAKE_C_COMPILER_LAUNCHER is ${CMAKE_C_COMPILER_LAUNCHER}")
    else()
        find_program(XSPE_CCACHE_PROGRAM ccache)
        if(XSPE_CCACHE_PROGRAM)
            set(xspe_ccache ${XSPE_CCACHE_PROGRAM})
            # not in the cache: a later configure sets it again, and one given on the command line stays the user's
            xspe_ccache_launcher(CMAKE_C_COMPILER_LAUNCHER ${xspe_ccache} ${CMAKE_BINARY_DIR} "${XSPE_CCACHE_DIR}")
            list(JOIN CMAKE_C_COMPILER_LAUNCHER " " xspe_ccache_text)
            message(STATUS "ccache: ${xspe_ccache_text}")
        elseif(XSPE_CCACHE STREQUAL "ON")
            message(FATAL_ERROR "XSPE_CCACHE=ON and no ccache on the PATH (XSPE_CCACHE_PROGRAM=${XSPE_CCACHE_PROGRAM})")
        else()
            message(STATUS "ccache: not installed, the build compiles without it")
        endif()
    endif()
    if(xspe_ccache AND XSPE_CCACHE_DIR)
        xspe_lto_cache(xspe_lto_cache_opts ${XSPE_CCACHE_DIR}/thinlto)
    else()
        xspe_lto_cache(xspe_lto_cache_opts ${CMAKE_BINARY_DIR}/thinlto)
    endif()
endmacro()
