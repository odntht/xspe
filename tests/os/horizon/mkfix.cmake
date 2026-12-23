# SPDX-License-Identifier: GPL-3.0-or-later
# The loader tests' programs, made from this directory's assembly: llvm-mc
# assembles, ld.lld links with module.ld, nxpack (nxpack.c) makes the NRO,
# the NSOs and the NPDMs (exefs/: the Switch's, exefs2/: the Switch 2's,
# each rtld, main and subsdk0). Each program relocates itself, as on the
# console: hello.nro in its crt0, an ExeFS in its rtld (rtld.s). mknsp
# (mknsp.c) makes NSPs and XCIs of the ExeFSs (nsp/, nsp2/).
# -DMC= -DLD= -DCC= -DSRC= -DOUT=; writes OUT/paths.lisp, which names them
# for the tests.
cmake_minimum_required(VERSION 3.28)
function(run)
    execute_process(COMMAND ${ARGN} RESULT_VARIABLE rc OUTPUT_VARIABLE out ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "${ARGN}: ${rc}\n${out}${err}")
    endif()
endfunction()
file(MAKE_DIRECTORY ${OUT}/exefs)
foreach(m hello rtld main sub nortld_main nortld_sdk rtti_main rtti_sdk kern lse ipc fsread amhid viframe nothere heap nn nnos nnalloc nnlibc nnstr nnnum nnweak nnverify)
    run(${MC} --triple=aarch64 -filetype=obj -o ${OUT}/${m}.o ${SRC}/${m}.s)
endforeach()
set(ld ${LD} -m aarch64elf -shared -T ${SRC}/module.ld -z max-page-size=0x1000)
# An NRO and an rtld relocate themselves (the loader applies nothing):
# -Bsymbolic binds each symbol to the module itself, so that no relocation
# by symbol is left. hello.s applies its RELR table; the others have no
# relocation. main and subsdk0 keep theirs, for the test rtld.
set(self_ld ${ld} -Bsymbolic)
run(${self_ld} -z pack-relative-relocs -o ${OUT}/hello.elf ${OUT}/hello.o)
foreach(m rtld kern lse ipc fsread amhid viframe nothere heap nn nnos nnalloc nnlibc nnstr nnnum nnweak nnverify)
    run(${self_ld} -o ${OUT}/${m}.elf ${OUT}/${m}.o)
endforeach()
run(${ld} -o ${OUT}/sub.elf ${OUT}/sub.o)
run(${ld} -o ${OUT}/main.elf ${OUT}/main.o ${OUT}/sub.elf)
run(${CC} -std=c99 -Wall -Wextra -Werror -O1 -o ${OUT}/nxpack ${SRC}/nxpack.c)
run(${OUT}/nxpack nro ${OUT}/hello.elf ${OUT}/hello.nro)
run(${OUT}/nxpack nro ${OUT}/kern.elf ${OUT}/kern.nro)
run(${OUT}/nxpack nro ${OUT}/lse.elf ${OUT}/lse.nro)
run(${OUT}/nxpack nro ${OUT}/ipc.elf ${OUT}/ipc.nro)
run(${OUT}/nxpack nro ${OUT}/fsread.elf ${OUT}/fsread.nro)
run(${OUT}/nxpack nro ${OUT}/amhid.elf ${OUT}/amhid.nro)
run(${OUT}/nxpack nro ${OUT}/viframe.elf ${OUT}/viframe.nro)
run(${OUT}/nxpack nro ${OUT}/nothere.elf ${OUT}/nothere.nro)
run(${OUT}/nxpack nro ${OUT}/heap.elf ${OUT}/heap.nro)
run(${OUT}/nxpack nro ${OUT}/nn.elf ${OUT}/nn.nro)
run(${OUT}/nxpack nro ${OUT}/nnos.elf ${OUT}/nnos.nro)
run(${OUT}/nxpack nro ${OUT}/nnalloc.elf ${OUT}/nnalloc.nro)
run(${OUT}/nxpack nro ${OUT}/nnlibc.elf ${OUT}/nnlibc.nro)
run(${OUT}/nxpack nro ${OUT}/nnstr.elf ${OUT}/nnstr.nro)
run(${OUT}/nxpack nro ${OUT}/nnnum.elf ${OUT}/nnnum.nro)
run(${OUT}/nxpack nro ${OUT}/nnweak.elf ${OUT}/nnweak.nro)
run(${OUT}/nxpack nro ${OUT}/nnverify.elf ${OUT}/nnverify.nro)
run(${OUT}/nxpack nso ${OUT}/rtld.elf ${OUT}/exefs/rtld)
run(${OUT}/nxpack nso ${OUT}/main.elf ${OUT}/exefs/main)
run(${OUT}/nxpack nso ${OUT}/sub.elf ${OUT}/exefs/subsdk0)
run(${OUT}/nxpack npdm ${OUT}/exefs/main.npdm)
# the same ExeFS with a Switch 2 NPDM (its ACID's magic at 0x300), for the
# Switch 2's loader (tests/sys/ounce) and the Switch's refusal of it
file(MAKE_DIRECTORY ${OUT}/exefs2)
run(${OUT}/nxpack nso ${OUT}/rtld.elf ${OUT}/exefs2/rtld)
run(${OUT}/nxpack nso ${OUT}/main.elf ${OUT}/exefs2/main)
run(${OUT}/nxpack nso ${OUT}/sub.elf ${OUT}/exefs2/subsdk0)
run(${OUT}/nxpack npdm2 ${OUT}/exefs2/main.npdm)
# an ExeFS with no rtld (main starting with UDF #1, and sdk exporting nn::init::Start), Switch and Switch 2
run(${ld} -init=main_init -fini=main_fini -o ${OUT}/nortld_main.elf ${OUT}/nortld_main.o)
run(${ld} --hash-style=gnu -init=sdk_init -fini=sdk_fini -o ${OUT}/nortld_sdk.elf ${OUT}/nortld_sdk.o)
file(MAKE_DIRECTORY ${OUT}/exefs_nortld ${OUT}/exefs2_nortld)
run(${OUT}/nxpack nso ${OUT}/nortld_main.elf ${OUT}/exefs_nortld/main)
run(${OUT}/nxpack nso ${OUT}/nortld_sdk.elf ${OUT}/exefs_nortld/sdk)
run(${OUT}/nxpack npdm ${OUT}/exefs_nortld/main.npdm)
run(${OUT}/nxpack nso ${OUT}/nortld_main.elf ${OUT}/exefs2_nortld/main)
run(${OUT}/nxpack nso ${OUT}/nortld_sdk.elf ${OUT}/exefs2_nortld/sdk)
run(${OUT}/nxpack npdm2 ${OUT}/exefs2_nortld/main.npdm)
# the RTTI reader's ExeFS (rtti.lisp): rtld, a main whose vtables are exported with their sizes, and an sdk that
# exports the type_info classes' vtables; every pointer a relocation by symbol, applied by the rtld
run(${ld} -o ${OUT}/rtti_sdk.elf ${OUT}/rtti_sdk.o)
run(${ld} -o ${OUT}/rtti_main.elf ${OUT}/rtti_main.o ${OUT}/rtti_sdk.elf)
file(MAKE_DIRECTORY ${OUT}/exefs_rtti)
run(${OUT}/nxpack nso ${OUT}/rtld.elf ${OUT}/exefs_rtti/rtld)
run(${OUT}/nxpack nso ${OUT}/rtti_main.elf ${OUT}/exefs_rtti/main)
run(${OUT}/nxpack nso ${OUT}/rtti_sdk.elf ${OUT}/exefs_rtti/sdk)
run(${OUT}/nxpack npdm ${OUT}/exefs_rtti/main.npdm)
# an ExeFS whose main is ZBIC-compressed (nso-zbic, flags 0xBF), Switch and Switch 2
file(MAKE_DIRECTORY ${OUT}/exefs_zbic ${OUT}/exefs2_zbic)
run(${OUT}/nxpack nso ${OUT}/rtld.elf ${OUT}/exefs_zbic/rtld)
run(${OUT}/nxpack nso-zbic ${OUT}/main.elf ${OUT}/exefs_zbic/main)
run(${OUT}/nxpack nso ${OUT}/sub.elf ${OUT}/exefs_zbic/subsdk0)
run(${OUT}/nxpack npdm ${OUT}/exefs_zbic/main.npdm)
run(${OUT}/nxpack nso ${OUT}/rtld.elf ${OUT}/exefs2_zbic/rtld)
run(${OUT}/nxpack nso-zbic ${OUT}/main.elf ${OUT}/exefs2_zbic/main)
run(${OUT}/nxpack nso ${OUT}/sub.elf ${OUT}/exefs2_zbic/subsdk0)
run(${OUT}/nxpack npdm2 ${OUT}/exefs2_zbic/main.npdm)
# the synthetic dumps of the dump loader's tests (mknsp.c, with tools/emummc's ciphers; made-up keys): nsp/ of
# the Switch's ExeFS, nsp2/ of the Switch 2's
set(emummc ${SRC}/../../../tools/emummc)
run(${CC} -std=c99 -Wall -Wextra -Werror -O1 -D_POSIX_C_SOURCE=200809L -I${emummc} -o ${OUT}/mknsp ${SRC}/mknsp.c
    ${emummc}/crypt.c -lm)
file(MAKE_DIRECTORY ${OUT}/nsp ${OUT}/nsp2)
run(${OUT}/mknsp ${OUT}/exefs ${OUT}/nsp)
run(${OUT}/mknsp ${OUT}/exefs2 ${OUT}/nsp2)
file(WRITE ${OUT}/paths.lisp
    ";; generated by tests/os/horizon/mkfix.cmake\n(in-package :os.horizon)\n"
    "(defparameter *fix-dir* \"${OUT}\")\n")
# the kernel's tests (kernprog.lisp) and the atomics' (lsekern.lisp): kern.nro's and lse.nro's paths, staged by
# a macro, so that a lowered program has it as a literal
string(LENGTH "${OUT}/kern.nro" kern_len)
string(LENGTH "${OUT}/lse.nro" lse_len)
file(WRITE ${OUT}/kpaths.lisp
    ";; generated by tests/os/horizon/mkfix.cmake\n(in-package :os.horizon.kernel)\n"
    "(defconstant +kern-nro-len+ ${kern_len})\n"
    "(defmacro stage-kern-nro () '(let ((p (stage-alloc ${kern_len}))) (put-literal p \"${OUT}/kern.nro\") p))\n"
    "(defmacro kern-nro-path () \"${OUT}/kern.nro\")\n"
    "(defconstant +lse-nro-len+ ${lse_len})\n"
    "(defmacro stage-lse-nro () '(let ((p (stage-alloc ${lse_len}))) (put-literal p \"${OUT}/lse.nro\") p))\n"
    "(defmacro lse-nro-path () \"${OUT}/lse.nro\")\n")
# IPC from A64 code (ipcrun.lisp, fsrun.lisp, amhid.lisp): ipc.nro's, fsread.nro's and amhid.nro's paths,
# as kern.nro's
string(LENGTH "${OUT}/ipc.nro" ipc_len)
string(LENGTH "${OUT}/fsread.nro" fs_len)
string(LENGTH "${OUT}/amhid.nro" amhid_len)
file(WRITE ${OUT}/ipaths.lisp
    ";; generated by tests/os/horizon/mkfix.cmake\n(in-package :os.horizon.ipc)\n"
    "(defconstant +ipc-nro-len+ ${ipc_len})\n"
    "(defmacro stage-ipc-nro () '(let ((p (stage-alloc ${ipc_len}))) (put-literal p \"${OUT}/ipc.nro\") p))\n"
    "(defmacro ipc-nro-path () \"${OUT}/ipc.nro\")\n"
    "(defconstant +fs-nro-len+ ${fs_len})\n"
    "(defmacro stage-fs-nro () '(let ((p (stage-alloc ${fs_len}))) (put-literal p \"${OUT}/fsread.nro\") p))\n"
    "(defmacro fs-nro-path () \"${OUT}/fsread.nro\")\n"
    "(defconstant +amhid-nro-len+ ${amhid_len})\n"
    "(defmacro stage-amhid-nro () '(let ((p (stage-alloc ${amhid_len}))) (put-literal p \"${OUT}/amhid.nro\") p))\n"
    "(defmacro amhid-nro-path () \"${OUT}/amhid.nro\")\n")
# the nn hooks from A64 code (nnrun.lisp, nnosrun.lisp, nnallocr.lisp, nnlibcr.lisp, nnstrr.lisp,
# nnnumr.lisp, nnverifyr.lisp): nn.nro's, nnos.nro's, nnalloc.nro's, nnlibc.nro's, nnstr.nro's, nnnum.nro's and nnverify.nro's paths, as
# kern.nro's
string(LENGTH "${OUT}/nn.nro" nn_len)
string(LENGTH "${OUT}/nnos.nro" nnos_len)
string(LENGTH "${OUT}/nnalloc.nro" nnalloc_len)
string(LENGTH "${OUT}/nnlibc.nro" nnlibc_len)
string(LENGTH "${OUT}/nnstr.nro" nnstr_len)
string(LENGTH "${OUT}/nnnum.nro" nnnum_len)
string(LENGTH "${OUT}/nnweak.nro" nnweak_len)
string(LENGTH "${OUT}/nnverify.nro" nnverify_len)
file(WRITE ${OUT}/npaths.lisp
    ";; generated by tests/os/horizon/mkfix.cmake\n(in-package :os.horizon.nn)\n"
    "(defconstant +nn-nro-len+ ${nn_len})\n"
    "(defmacro stage-nn-nro () '(let ((p (stage-alloc ${nn_len}))) (put-literal p \"${OUT}/nn.nro\") p))\n"
    "(defmacro nn-nro-path () \"${OUT}/nn.nro\")\n"
    "(defconstant +nnos-nro-len+ ${nnos_len})\n"
    "(defmacro stage-nnos-nro () '(let ((p (stage-alloc ${nnos_len}))) (put-literal p \"${OUT}/nnos.nro\") p))\n"
    "(defmacro nnos-nro-path () \"${OUT}/nnos.nro\")\n"
    "(defconstant +nnalloc-nro-len+ ${nnalloc_len})\n"
    "(defmacro stage-nnalloc-nro () '(let ((p (stage-alloc ${nnalloc_len}))) (put-literal p \"${OUT}/nnalloc.nro\") p))\n"
    "(defmacro nnalloc-nro-path () \"${OUT}/nnalloc.nro\")\n"
    "(defconstant +nnlibc-nro-len+ ${nnlibc_len})\n"
    "(defmacro stage-nnlibc-nro () '(let ((p (stage-alloc ${nnlibc_len}))) (put-literal p \"${OUT}/nnlibc.nro\") p))\n"
    "(defmacro nnlibc-nro-path () \"${OUT}/nnlibc.nro\")\n"
    "(defconstant +nnstr-nro-len+ ${nnstr_len})\n"
    "(defmacro stage-nnstr-nro () '(let ((p (stage-alloc ${nnstr_len}))) (put-literal p \"${OUT}/nnstr.nro\") p))\n"
    "(defmacro nnstr-nro-path () \"${OUT}/nnstr.nro\")\n"
    "(defconstant +nnnum-nro-len+ ${nnnum_len})\n"
    "(defmacro stage-nnnum-nro () '(let ((p (stage-alloc ${nnnum_len}))) (put-literal p \"${OUT}/nnnum.nro\") p))\n"
    "(defmacro nnnum-nro-path () \"${OUT}/nnnum.nro\")\n"
    "(defconstant +nnweak-nro-len+ ${nnweak_len})\n"
    "(defmacro stage-nnweak-nro () '(let ((p (stage-alloc ${nnweak_len}))) (put-literal p \"${OUT}/nnweak.nro\") p))\n"
    "(defmacro nnweak-nro-path () \"${OUT}/nnweak.nro\")\n"
    "(defconstant +nnverify-nro-len+ ${nnverify_len})\n"
    "(defmacro stage-nnverify-nro () '(let ((p (stage-alloc ${nnverify_len}))) (put-literal p \"${OUT}/nnverify.nro\") p))\n"
    "(defmacro nnverify-nro-path () \"${OUT}/nnverify.nro\")\n")
