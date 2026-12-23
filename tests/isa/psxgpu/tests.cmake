# SPDX-License-Identifier: GPL-3.0-or-later
# The PS1 GPU (src/isa/psxgpu): its commands on hand-made cases against
# what [PSXSPX] says (psxgpu_cmd), and random command streams against an
# independent GPU, xps1emu's (psxgpu_rastdiff, evaluated and lowered: every
# polygon, line and rectangle flag, the environment commands, fills and
# copies, VRAM compared at checkpoints).
set(psxgpu_t ${CMAKE_CURRENT_LIST_DIR})
xspe_eval_test(psxgpu_cmd ${XSPE_CORE} ${XSPE_PSXGPU} ${psxgpu_t}/cmd.lisp)
# the span rule as a function (GPU-COVERS) against the triangles that are drawn
xspe_eval_test(psxgpu_spans ${XSPE_CORE} ${XSPE_PSXGPU} ${psxgpu_t}/spans.lisp)
# a pixel's instructions (pixel.lisp) against the same drawn by hand (before.lisp) on random states: pixels alone, polygons,
# rectangles, lines
set(psxgpu_judge ${XSPE_CORE} ${XSPE_PSXGPU} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/tests/grv/judge.lisp ${psxgpu_t}/before.lisp ${psxgpu_t}/pixel.lisp)
xspe_eval_test(psxgpu_pixel ${psxgpu_judge} ${psxgpu_t}/run.lisp)
xspe_lower_test(psxgpu_pixel ${psxgpu_judge})
# the machine's drawing by those rules (draw.lisp) against the same by hand on random commands: a pixel at a time, and in lines of
# pixels (loops.lisp, line.lisp)
set(psxgpu_draws ${psxgpu_t}/before.lisp ${psxgpu_t}/any.lisp ${psxgpu_t}/draw.lisp)
xspe_eval_test(psxgpu_draw ${XSPE_CORE} ${XSPE_PSXGPU} ${psxgpu_draws} ${psxgpu_t}/run.lisp)
xspe_lower_test(psxgpu_draw ${XSPE_CORE} ${XSPE_PSXGPU} ${psxgpu_draws})
xspe_lower_test(psxgpu_lines ${XSPE_CORE} ${XSPE_PSXGPU} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${XSPE_PIXEL_SEARCH} ${XSPE_PIXEL_LOOPS}
    ${PROJECT_SOURCE_DIR}/src/isa/psxgpu/loops.lisp ${PROJECT_SOURCE_DIR}/src/isa/psxgpu/line.lisp ${psxgpu_draws})

# rastdiff.c builds against xps1emu's gpu.c, gpu_raster.c and gpu_defer.c
# (XSPE_XPS1EMU_DIR, tests/isa/mips/tests.cmake) and writes the cases
if(EXISTS ${XSPE_XPS1EMU_DIR}/gpu_raster.c)
    set(cases ${CMAKE_CURRENT_BINARY_DIR}/psxgpu/rastcases.lisp)
    set(srcs ${psxgpu_t}/rastdiff.c ${XSPE_XPS1EMU_DIR}/gpu.c ${XSPE_XPS1EMU_DIR}/gpu_raster.c
        ${XSPE_XPS1EMU_DIR}/gpu_defer.c)
    add_test(NAME psxgpu_rastdiff_cases
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DXPS1EMU=${XSPE_XPS1EMU_DIR}
            "-DSRCS=${srcs}" "-DARGS=100;1;25" -DOUT=${cases} -P ${PROJECT_SOURCE_DIR}/tests/isa/mips/refcases.cmake)
    set_tests_properties(psxgpu_rastdiff_cases PROPERTIES FIXTURES_SETUP psxgpu_rastcases)
    xspe_eval_test(psxgpu_rastdiff ${XSPE_CORE} ${XSPE_PSXGPU} ${cases} ${psxgpu_t}/rastdiff.lisp ${psxgpu_t}/run.lisp)
    xspe_lower_test(psxgpu_rastdiff ${XSPE_CORE} ${XSPE_PSXGPU} ${cases} ${psxgpu_t}/rastdiff.lisp)
    set_tests_properties(psxgpu_rastdiff lower_psxgpu_rastdiff PROPERTIES FIXTURES_REQUIRED psxgpu_rastcases)
endif()
