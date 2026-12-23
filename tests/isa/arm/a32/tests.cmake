# SPDX-License-Identifier: GPL-3.0-or-later
# AArch32 (docs/a32-from-sail.md): A32, T32 and T16 on words llvm-mc encoded, and a
# program evaluated and lowered to C. The tests pin the model they were written for,
# whatever the build's XSPE_A32_MODELS (cmake/models.cmake, xspe_isa_with_models): a57 (the Cortex-A57's ARMv8
# AArch32), a9 (the Cortex-A9's ARMv7-A) for a32_a9, a9sys (PL1/PL0) for a32_a9sys, arm7di (ARMv3) for a32_v3, arm7tdmi (ARMv4T with every
# processor mode) for a32_v4t, arm946e (ARMv5TE, its CP15) for a32_v5, arm926ej (ARMv5TEJ, BXJ, its MMU CP15) for
# a32_v5tej, arm11 (ARMv6K, its CP15, VFPv2-D16) for a32_v6.
set(a32_t ${CMAKE_CURRENT_LIST_DIR})
set(a32_d ${PROJECT_SOURCE_DIR}/src/isa/arm/a32)
foreach(m a57 a9 a9sys arm7di arm7tdmi arm946e arm926ej arm11)
    xspe_isa_with_models(a32_${m} a32 ${a32_d} ${m} ${XSPE_A32})
endforeach()
xspe_eval_test(a32_sem ${XSPE_CORE} ${a32_a57} ${a32_t}/sem.lisp)
xspe_eval_test(a32_prog ${XSPE_CORE} ${a32_a57} ${a32_t}/prog.lisp ${a32_t}/run.lisp)
xspe_lower_test(a32 ${XSPE_CORE} ${a32_a57} ${a32_t}/prog.lisp)
xspe_eval_test(a32_sync ${XSPE_CORE} ${a32_a57} ${a32_t}/tdefs.lisp ${a32_t}/sync.lisp)
# what the barriers order where the guest's threads run at once: ARMv8's options, and ARMv7's, which has no LD
set(a32_orderbuild ${PROJECT_SOURCE_DIR}/tests/core/orderbuild.lisp)
xspe_eval_test(a32_order ${XSPE_CORE} ${a32_orderbuild} ${a32_a57} ${a32_t}/tdefs.lisp ${a32_t}/order.lisp)
xspe_eval_test(a32_order_v7 ${XSPE_CORE} ${a32_orderbuild} ${a32_a9} ${a32_t}/tdefs.lisp ${a32_t}/order.lisp)
xspe_eval_test(a32_vfp ${XSPE_CORE} ${a32_a57} ${a32_t}/tdefs.lisp ${a32_t}/vfp.lisp)
xspe_eval_test(a32_neonint ${XSPE_CORE} ${a32_a57} ${a32_t}/tdefs.lisp ${a32_t}/neonint.lisp)
xspe_eval_test(a32_neonfp ${XSPE_CORE} ${a32_a57} ${a32_t}/tdefs.lisp ${a32_t}/neonfp.lisp)
xspe_eval_test(a32_neonmem ${XSPE_CORE} ${a32_a57} ${a32_t}/tdefs.lisp ${a32_t}/neonmem.lisp)
xspe_eval_test(a32_a9 ${XSPE_CORE} ${a32_a9} ${a32_t}/tdefs.lisp ${a32_t}/a9.lisp)
xspe_eval_test(a32_a9sys ${XSPE_CORE} ${a32_a9sys} ${a32_t}/tdefs.lisp ${a32_t}/a9sys.lisp)
xspe_eval_test(a32_v3 ${XSPE_CORE} ${a32_arm7di} ${a32_t}/tdefs.lisp ${a32_t}/v3.lisp)
xspe_eval_test(a32_v3_prog ${XSPE_CORE} ${a32_arm7di} ${a32_t}/v3prog.lisp ${a32_t}/run.lisp)
xspe_lower_test(a32_v3 ${XSPE_CORE} ${a32_arm7di} ${a32_t}/v3prog.lisp)
xspe_eval_test(a32_v4t ${XSPE_CORE} ${a32_arm7tdmi} ${a32_t}/tdefs.lisp ${a32_t}/v4t.lisp)
xspe_eval_test(a32_v5 ${XSPE_CORE} ${a32_arm946e} ${a32_t}/tdefs.lisp ${a32_t}/v5.lisp)
xspe_eval_test(a32_v5tej ${XSPE_CORE} ${a32_arm926ej} ${a32_t}/tdefs.lisp ${a32_t}/v5tej.lisp)
xspe_eval_test(a32_v5tej_prog ${XSPE_CORE} ${a32_arm926ej} ${a32_t}/v5tejprog.lisp ${a32_t}/run.lisp)
xspe_lower_test(a32_v5tej ${XSPE_CORE} ${a32_arm926ej} ${a32_t}/v5tejprog.lisp)
xspe_eval_test(a32_v6 ${XSPE_CORE} ${a32_arm11} ${a32_t}/tdefs.lisp ${a32_t}/v6.lisp)
# two models in one build, arm946e first and arm7tdmi second (cmake/models.cmake): each instruction defined under
# both models' ISAs, each model its step (ARM-STEP, ARM-STEP-OF), the same words giving each model's results
xspe_isa_with_models(a32_two a32 ${a32_d} "arm946e;arm7tdmi" ${XSPE_A32})
xspe_eval_test(a32_two ${XSPE_CORE} ${a32_two} ${a32_t}/two.lisp)
# arm11 first and arm946e second, as the 3DS's lle has them: each with its own CP15 and exception entry
xspe_isa_with_models(a32_two_cp15 a32 ${a32_d} "arm11;arm946e" ${XSPE_A32})
xspe_eval_test(a32_two_cp15 ${XSPE_CORE} ${a32_two_cp15} ${a32_t}/twonine.lisp)
