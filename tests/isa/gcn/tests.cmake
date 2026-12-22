# SPDX-License-Identifier: GPL-3.0-or-later
# GCN: the committed gen/ against a fresh gcngen run (REGEN mode only); the generated multiply-highs against
# exact arithmetic (gcn_sem); every ALU opcode against a second reading of the guides (gcn_bodies: vectors.lisp is
# what ref.py prints).
set(gcn_t ${CMAKE_CURRENT_LIST_DIR})
xspe_eval_test(gcn_sem ${XSPE_CORE} ${XSPE_GCN} ${gcn_t}/sem.lisp)
xspe_eval_test(gcn_sem_ext ${XSPE_CORE} ${XSPE_GCN} ${gcn_t}/semext.lisp)
xspe_eval_test(gcn_bodies ${XSPE_CORE} ${XSPE_GCN} ${gcn_t}/vectors.lisp ${gcn_t}/bodies.lisp)
if(XSPE_REGEN AND TARGET gcngen)
    add_test(NAME gcn_regen
        COMMAND ${CMAKE_COMMAND} -DGCNGEN=$<TARGET_FILE:gcngen> -DPDFTOTEXT=${XSPE_PDFTOTEXT} -DPDF=${XSPE_GCN_PDF}
            -DSHA=${XSPE_GCN_SHA256}
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gcn_regen -DREF=${PROJECT_SOURCE_DIR}/src/isa/gcn/gen -P ${gcn_t}/regen.cmake)
endif()
