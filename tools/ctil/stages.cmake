# SPDX-License-Identifier: GPL-3.0-or-later
# ctil_stages_<engine> (tools/ctil/CMakeLists.txt): engine ENGINE lowered by ctil (stage 3) as ctil2 lowered it
# for ctil (REF, engine-<engine>-3.c), with the same options; the two C files must be the same bytes.
# cmake -DCTIL=<ctil> -DENGINE=<name> -DPREFIX=<prefix> -DINPUT="a.lisp;b.lisp" -DREF=<c> -DOUT=<c> [-DOPTS=...] -P stages.cmake
# OPTS: the stage's other options (--multi-target; --gpu-cal FILE with XSPE_CTIL_GPU_CAL) and the engine's own
cmake_minimum_required(VERSION 3.28)
get_filename_component(dir "${OUT}" DIRECTORY)
file(MAKE_DIRECTORY "${dir}")
execute_process(COMMAND ${CTIL} --emit ${OUT} --engine ${ENGINE} --prefix ${PREFIX} --recognise ${OPTS} ${INPUT}
    ERROR_VARIABLE err RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "ctil --emit of engine ${ENGINE} failed (exit ${rc}): ${err}")
endif()
execute_process(COMMAND ${CMAKE_COMMAND} -E compare_files ${REF} ${OUT} RESULT_VARIABLE same)
if(NOT same EQUAL 0)
    message(FATAL_ERROR "engine ${ENGINE}: ctil lowers it to ${OUT}, which differs from ctil2's ${REF}")
endif()
