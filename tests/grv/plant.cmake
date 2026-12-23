# SPDX-License-Identifier: GPL-3.0-or-later
# plant.py on a test's files: each fault it plants and whether the judges find it, against the golden file EXPECTED.
# cmake -DPYTHON=... -DCTIL=... -DCC=... "-DINPUT=files" -DPLANT=path:names -DOUT=dir -DEXPECTED=... [-DACCEPT=ON] -P plant.cmake
cmake_minimum_required(VERSION 3.28)
include(${CMAKE_CURRENT_LIST_DIR}/../goldcmp.cmake)
file(MAKE_DIRECTORY ${OUT})
list(JOIN INPUT "\n" files)
file(WRITE ${OUT}/files "${files}\n")
list(GET CC 0 cc)
execute_process(COMMAND ${PYTHON} ${CMAKE_CURRENT_LIST_DIR}/plant.py --inputs ${OUT}/files --ctil ${CTIL} --cc ${cc} --out ${OUT}
        --plant ${PLANT} --all
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "plant.py failed (${rc}): ${out}${err}")
endif()
golden_check("${out}" ${EXPECTED})
