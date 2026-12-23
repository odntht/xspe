# SPDX-License-Identifier: GPL-3.0-or-later
# System/360, System/370, S/370-XA, ESA/390 and z/Architecture (src/isa/s390):
# encoding/decoding round-trips against gen/opcodes.lisp, concrete semantics
# across all five CPU models, the S/370 decimal instructions against the
# examples of the Principles of Operation, and a program evaluated and lowered to C99.
set(s390_t ${CMAKE_CURRENT_LIST_DIR})
xspe_eval_test(s390_enc ${XSPE_CORE} ${XSPE_S390} ${s390_t}/enc.lisp)
xspe_eval_test(s390_sem ${XSPE_CORE} ${XSPE_S390} ${s390_t}/sem.lisp)
xspe_eval_test(s390_decimal ${XSPE_CORE} ${XSPE_S390} ${s390_t}/decimal.lisp)
xspe_eval_test(s390_hfp ${XSPE_CORE} ${XSPE_S390} ${s390_t}/hfp.lisp)
xspe_eval_test(s390_prog ${XSPE_CORE} ${XSPE_S390} ${s390_t}/prog.lisp ${s390_t}/main.lisp)
xspe_s390_files(s390_zarch_files "zarch")
xspe_lower_test(s390_zarch ${XSPE_CORE} ${s390_zarch_files} ${s390_t}/prog.lisp)
# gen/opcodes.lisp against a fresh run of tools/isagen/s390.lisp: s390_regen (tools/isagen/sources.cmake)
# the S/370's system architecture: keys, the BC/EC PSW, interruptions, DAT, control and I/O instructions
xspe_eval_test(s390_sys370 ${XSPE_CORE} ${XSPE_S390} ${s390_t}/sys370.lisp)
# the instructions on a machine's storage (bus.lisp), as the s390 machine has them: page faults leave nothing half done
set(s390_bus_saved ${XSPE_S390_BUS})
set(XSPE_S390_BUS ON)
xspe_s390_files(s390_bus_files "s370")
set(XSPE_S390_BUS ${s390_bus_saved})
xspe_eval_test(s390_bus370 ${XSPE_CORE} ${s390_bus_files} ${s390_t}/bus370.lisp)
