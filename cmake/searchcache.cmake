# SPDX-License-Identifier: GPL-3.0-or-later
# XSPE_SEARCH_CACHE: the folder where a pair's plan search keeps its plans (src/isel/front.lisp,
# PAIR-SEARCH), as CPM_SOURCE_CACHE keeps CPM's sources. Each entry is named by the digest of ctil and of
# everything ctil read before the search (ctil's %INPUT-DIGEST, docs/ctil.md): a build or a test that
# read the same takes the plans from there, and a change to any input is a new entry, searched whole.
#   (empty)        <build>/search-cache: each tree keeps its own
#   /an/abs/path   a folder that trees share (an entry serves the trees whose ctil is the same but for where
#                  its sources are: the same sources, compiler and flags, docs/ctil.md)
#   OFF            nothing kept: every search runs
# Nothing is ever removed from it; delete the folder to empty it.
set(XSPE_SEARCH_CACHE "" CACHE STRING
    "the folder of the plan searches' cache (empty: <build>/search-cache; OFF: none)")
if(XSPE_SEARCH_CACHE STREQUAL "")
    set(xspe_search_cache ${CMAKE_BINARY_DIR}/search-cache)
elseif(XSPE_SEARCH_CACHE STREQUAL "OFF")
    set(xspe_search_cache "")
elseif(IS_ABSOLUTE "${XSPE_SEARCH_CACHE}")
    set(xspe_search_cache ${XSPE_SEARCH_CACHE})
else()
    message(FATAL_ERROR "XSPE_SEARCH_CACHE=${XSPE_SEARCH_CACHE} is neither an absolute path nor OFF "
        "(empty: ${CMAKE_BINARY_DIR}/search-cache)")
endif()
if(xspe_search_cache)
    file(MAKE_DIRECTORY ${xspe_search_cache})
    message(STATUS "the plan searches' cache: ${xspe_search_cache}")
else()
    message(STATUS "the plan searches' cache: OFF (every search runs)")
endif()

# ctil's options of the build, which it reads from no environment variable (docs/ctil.md, "Usage"): a
# response file that each step and test that runs ctil names first, "ctil @<build>/ctil.rsp --eval ...", or
# gives a script as -DCTIL_OPTS=@<build>/ctil.rsp (the scripts add CTIL_OPTS to CTIL). ctil.rsp has the
# search cache (--set search-cache=DIR; none when OFF); ctilw.rsp also the build's workers (--workers
# XSPE_CTIL_WORKERS), for the steps and tests that search in them
set(xspe_ctil_rsp ${CMAKE_BINARY_DIR}/ctil.rsp)
set(xspe_ctilw_rsp ${CMAKE_BINARY_DIR}/ctilw.rsp)
if(xspe_search_cache)
    set(xspe_ctil_rsp_text "--set \"search-cache=${xspe_search_cache}\"\n")
else()
    set(xspe_ctil_rsp_text "")
endif()
# STOKE's chains in the build's searches (src/isel/port.lisp, ISEL-STOKE-CHAINS): XSPE_ISEL_STOKE_CHAINS pins
# them (--set isel-stoke-chains=N); empty, the default: the solve's within the effort that a pass has spent, at the
# processor's prices, or at those of a calibration (XSPE_CTIL_GPU_CAL). The tests pin 8 whatever it is
# (tests/CMakeLists.txt), so that their outputs are the same on every machine
set(XSPE_ISEL_STOKE_CHAINS "" CACHE STRING "STOKE's chains in the build's searches, 1 to 256 (empty: the solve's, within the effort spent)")
if(NOT XSPE_ISEL_STOKE_CHAINS STREQUAL "")
    if(NOT XSPE_ISEL_STOKE_CHAINS MATCHES "^[0-9]+$" OR XSPE_ISEL_STOKE_CHAINS LESS 1 OR XSPE_ISEL_STOKE_CHAINS GREATER 256)
        message(FATAL_ERROR "XSPE_ISEL_STOKE_CHAINS=${XSPE_ISEL_STOKE_CHAINS}: STOKE's chains are an integer from 1 to 256")
    endif()
    string(APPEND xspe_ctil_rsp_text "--set \"isel-stoke-chains=${XSPE_ISEL_STOKE_CHAINS}\"\n")
    message(STATUS "STOKE's chains: ${XSPE_ISEL_STOKE_CHAINS} (XSPE_ISEL_STOKE_CHAINS)")
elseif(XSPE_CTIL_GPU_CAL)
    message(STATUS "STOKE's chains: the solve's, from the calibration ${XSPE_CTIL_GPU_CAL} when it prices an effort step")
else()
    message(STATUS "STOKE's chains: the solve's, from the effort spent and the processor's prices (8 outside a pass)")
endif()
file(CONFIGURE OUTPUT ${xspe_ctil_rsp} CONTENT "${xspe_ctil_rsp_text}")
file(CONFIGURE OUTPUT ${xspe_ctilw_rsp} CONTENT "${xspe_ctil_rsp_text}--workers ${XSPE_CTIL_WORKERS}\n")
