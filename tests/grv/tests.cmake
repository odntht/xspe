# SPDX-License-Identifier: GPL-3.0-or-later
# Machines' pictures judged (judge.lisp): on random states, today's pixel against the code and the graph made from the
# picture's instructions, a graph run by src/isel/grvrun.lisp; the first pixel that differs named.
set(grv_t ${CMAKE_CURRENT_LIST_DIR})
set(grv_judge ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${grv_t}/judge.lisp)
# the judge on a small machine with a fault planted in each place where it looks
xspe_eval_test(grv_judge_faults ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${grv_judge}
    ${grv_t}/faults.lisp ${grv_t}/run.lisp)
xspe_lower_test(grv_judge_faults ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${grv_judge}
    ${grv_t}/faults.lisp)
# what a judge cannot see (plant.py): faults planted in the small machine of planted.lisp, one rule of which no state reaches
find_package(Python3 COMPONENTS Interpreter QUIET)
if(Python3_FOUND)
    add_test(NAME grv_judge_plant
        COMMAND ${CMAKE_COMMAND} -DPYTHON=${Python3_EXECUTABLE} -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF ${XSPE_CC_ARG}
            "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/src/isel/package.lisp;${grv_judge};${grv_t}/planted.lisp"
            -DPLANT=tests/grv/planted.lisp:planted-pixel,halved,planted-even-p -DOUT=${CMAKE_CURRENT_BINARY_DIR}/grv_judge_plant
            -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/grv_judge_plant.out -DACCEPT=${XSPE_ACCEPT}
            -DBIN=${PROJECT_BINARY_DIR} -DSRC=${PROJECT_SOURCE_DIR} -P ${grv_t}/plant.cmake)
endif()
# the same on RDNA (onrdna.lisp): each graph lowered by src/isel/grvrdna.lisp with the build's plans of it and run by the
# executor of src/isa/rdna; what it refuses is said, and the undefined shift that GRVRUN reads as 0 is seen to differ
if(rdna_grvplans)
    set(grv_rdna ${XSPE_CORE} ${XSPE_RDNA_GFX1036} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${grv_judge}
        ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${rdna_grvplans}
        ${grv_t}/onrdna.lisp)
    xspe_eval_test(grv_judge_rdna ${grv_rdna} ${grv_t}/faults.lisp ${grv_t}/run.lisp)
    xspe_lower_test(grv_judge_rdna ${grv_rdna} ${grv_t}/faults.lisp)
endif()
# and on the guest Adreno (onir3.lisp): grvadreno's code of each model run by src/isa/adreno/ir3exec.lisp, which is evaluated only
foreach(m a610 a830)
    if(adreno_grvplans_${m})
        string(TOUPPER ${m} M)
        xspe_eval_test(grv_judge_ir3_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${PROJECT_SOURCE_DIR}/src/isa/adreno/ir3exec.lisp
            ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${grv_judge} ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp
            ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp ${adreno_grvplans_${m}} ${grv_t}/onir3.lisp
            ${grv_t}/faults.lisp ${grv_t}/run.lisp)
    endif()
endforeach()
# and as SPIR-V on a Vulkan device, lavapipe (onspv.lisp): every module valid, every line drawn by tests/isel/gpurun.c, the
# planted faults found there and no other; a shift by 32 or more has no value in SPIR-V, so its lines may differ
if(grvspv_plans_exact AND grvspv_td_lvp_icd)
    set(grv_spv ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${grvspv_grv_exact}
        ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp ${grvspv_plans_exact}
        ${grv_t}/judge.lisp ${grv_t}/onspv.lisp)
    add_test(NAME grv_judge_spv
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/grv_judge_spv.rsp
            ${XSPE_CC_ARG} -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB} -DVAL=${XSPE_SPIRV_VAL}
            -DICD=${grvspv_td_lvp_icd} -DPLANS=${grvspv_plans_exact} "-DINPUT=${grv_spv};${grv_t}/faults.lisp;${grv_t}/run.lisp"
            -DRUNNER=${PROJECT_SOURCE_DIR}/tests/isel/gpurun.c -DDIFFER=^wrong- -DANY=^undefined-decides
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/grv_judge_spv -P ${PROJECT_SOURCE_DIR}/tests/isel/grvspv.cmake)
endif()
