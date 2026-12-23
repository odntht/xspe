# SPDX-License-Identifier: GPL-3.0-or-later
# An IBM System/370 (src/sys/s390/README.md): one CPU of the S/370 model (src/isa/s390,
# s370) in the EC and BC modes with DAT, keys and prefixing on its own storage (XSPE_S390_BUS),
# the channels (src/dev/bus/css) with a 3215 console, printers, a card reader and punch
# (ur.lisp), CKD DASDs (src/dev/storage/ckd) and 3705 communications controllers
# (src/dev/net/c3705), configured from a Hercules configuration file.
# It boots MVS 3.8j (TK4-). The machine has no firmware: the IPL is the operator's, and lle is
# its only mode. The CPU runs in its interpreter.
# the machine's short name, its maker and its kind, for the front ends (docs/machines.md, "The names")
set(XSPE_MACHINE_NAME "IBM System/370")
set(XSPE_MACHINE_MAKER "IBM")
set(XSPE_MACHINE_KIND computer)
set(XSPE_GUESTS s390)
xspe_machine_models(s390 s370 REQUIRE s370)
set(XSPE_S390_BUS ON)
set(XSPE_MACHINE_MODES lle)
set(XSPE_MACHINE_CPU s370)
set(XSPE_MACHINE_DEVICE_AREAS dev/dev dev/storage/blk dev/storage/ckd dev/bus/css dev/net/c3705)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
set(XSPE_MACHINE_ABI none)
