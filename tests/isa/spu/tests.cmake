# SPDX-License-Identifier: GPL-3.0-or-later
# SPU and MFC: short assembled programs (ctil --eval, golden output).
set(spu_t ${CMAKE_CURRENT_LIST_DIR})
set(spu_lisp ${PROJECT_SOURCE_DIR}/src/isa/spu)

xspe_eval_test(spu_isa ${XSPE_CORE} ${XSPE_SPU} ${spu_t}/isa.lisp)
xspe_eval_test(spu_alu ${XSPE_CORE} ${XSPE_SPU} ${spu_t}/util.lisp ${spu_t}/alu.lisp)
xspe_eval_test(spu_branch ${XSPE_CORE} ${XSPE_SPU} ${spu_t}/util.lisp ${spu_t}/branch.lisp)
# (the model with the optional double compares and dftsv, which its program runs)
xspe_eval_test(spu_float ${XSPE_CORE} ${XSPE_SPU_PXC8I} ${spu_t}/util.lisp ${spu_t}/float.lisp)
# SPU ISA 1.2's five optional instructions under each model: on a PS3's (cbe) each word is no instruction and
# halts the SPU invalid, its pc past the word; on pxc8i each runs
foreach(m cbe pxc8i)
    xspe_isa_with_models(spu_model_files spu ${spu_lisp} ${m} ${XSPE_SPU})
    xspe_eval_test(spu_model_${m} ${XSPE_CORE} ${spu_model_files} ${spu_t}/util.lisp ${spu_t}/model.lisp)
endforeach()
# the double-precision instructions, fesd and frds against a console's answers (console.lisp's head)
xspe_eval_test(spu_console ${XSPE_CORE} ${XSPE_SPU} ${spu_t}/util.lisp ${spu_t}/console.lisp)
# the float instructions on the IEEE primitives and the FPSCR flags
xspe_eval_test(spu_fpscr ${XSPE_CORE} ${XSPE_SPU} ${spu_t}/util.lisp ${spu_t}/fpscr.lisp)
# an hle build: the single-precision FPSCR flags left out (src/isa/spu/float.lisp, fpscr-or)
xspe_eval_test(spu_fpscr_hle ${XSPE_CORE} ${spu_t}/hlebuild.lisp ${XSPE_SPU} ${spu_t}/util.lisp ${spu_t}/fpscrhle.lisp)
xspe_eval_test(spu_dma ${XSPE_CORE} ${XSPE_SPU} ${spu_t}/util.lisp ${spu_t}/dma.lisp)
# the channels and commands as facts, with the manual's page at each row, against that executor
xspe_eval_test(spu_channels ${XSPE_CORE} ${XSPE_SPU} ${spu_t}/channels.lisp)
# getllar, putllc and putlluc in their line's stripe (the spu-cas switch,
# XSPE_THREADS_HOST): with one thread, the same results
ctil_golden(spu_dma_cas --eval ${XSPE_GOLDEN_DIR}/spu_dma.out
    ${XSPE_CORE} ${xspe_tests}/core/casmode.lisp ${XSPE_SPU} ${spu_t}/util.lisp ${spu_t}/dma.lisp)
# every write into the LS from the SPU's side through the write hook, with its range
xspe_eval_test(spu_lswrite ${XSPE_CORE} ${XSPE_SPU} ${spu_t}/util.lisp ${spu_t}/lswrite.lisp)
# interrupts, the list stall-and-notify and the decrementer
xspe_eval_test(spu_intr ${XSPE_CORE} ${XSPE_SPU} ${spu_t}/util.lisp ${spu_t}/intr.lisp)
# declarative Cell SPU (SPE) & MFC DMA cost model: even/odd pipes, 256 KiB LS residency, 16 KiB DMA lists
xspe_eval_test(spu_cost ${XSPE_CORE} ${XSPE_SPU} ${spu_t}/cost.lisp)
