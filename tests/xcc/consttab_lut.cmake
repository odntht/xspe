# SPDX-License-Identifier: GPL-3.0-or-later
# End-to-end test of xcc constant-table-to-bit-hack lowering (lexpr.lisp):
# 1. Verify bitcode of synthesized static const LUT functions contains ZERO memory loads (ld8/ld16/ld32).
# 2. Compile & run under xcc -O2 and xcc -O0 and check exact output.
# 3. Verify cross-target lowering on AArch64 and RV64 via cbcaot_a64 / cbcaot_rv64.
cmake_minimum_required(VERSION 3.28)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT})

# 1. Inspect -O2 bitcode: fn_etc2, fn_popcnt, fn_prime, fn_bits64, fn_twoval, fn_signed, fn_scaled
#    must be lowered to pure register bit-hacks with ZERO ld8/ld16/ld32/ld64 loads!
file(GLOB libc_srcs "${SRC}/tools/xcc/libc/*.c")
execute_process(COMMAND ${XCC} -O2 --bitcode -o ${OUT}/consttab.cbc.txt
    ${SRC}/tests/xcc/consttab_lut.c ${libc_srcs}
    OUTPUT_VARIABLE bc_out ERROR_VARIABLE bc_err RESULT_VARIABLE rc TIMEOUT 60)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "xcc -O2 --bitcode failed (${rc}):\n${bc_out}${bc_err}")
endif()
file(READ ${OUT}/consttab.cbc.txt bc_txt)
function(extract_fn_body text name out_var)
    string(FIND "${text}" "${name}:\n" start_pos)
    if(start_pos EQUAL -1)
        message(FATAL_ERROR "could not locate ${name} in bitcode")
    endif()
    string(SUBSTRING "${text}" ${start_pos} -1 tail)
    string(FIND "${tail}" "jr r254" end_pos)
    if(end_pos EQUAL -1)
        message(FATAL_ERROR "could not locate jr r254 for ${name}")
    endif()
    math(EXPR blen "${end_pos} + 7")
    string(SUBSTRING "${tail}" 0 ${blen} body)
    set(${out_var} "${body}" PARENT_SCOPE)
endfunction()

foreach(fn fn_etc2 fn_popcnt fn_prime fn_bits64 fn_twoval fn_affine fn_rev fn_signed fn_scaled fn_oddstride fn_local_static fn_constidx)
    extract_fn_body("${bc_txt}" "${fn}" fn_body)
    # Ignore only the prologue/epilogue ld64 r254, 0(r255) if present; there must be ZERO data loads!
    string(REGEX REPLACE "ld64 r254, 0\\(r255\\)" "" fn_clean "${fn_body}")
    if(fn_clean MATCHES " ld(8|16|32|64) ")
        message(FATAL_ERROR "${fn} still emitted a memory load instead of a bit-hack:\n${fn_body}")
    endif()
endforeach()

# Mutable & volatile functions MUST retain their memory loads
foreach(fn fn_mutable fn_vol)
    extract_fn_body("${bc_txt}" "${fn}" fn_body)
    if(NOT fn_body MATCHES " ld8 ")
        message(FATAL_ERROR "${fn} lost its required memory load:\n${fn_body}")
    endif()
endforeach()

# 2. Compile and execute with xcc -O2 and xcc -O0
foreach(opt -O2 -O0)
    set(bin ${OUT}/consttab${opt})
    execute_process(COMMAND ${CMAKE_COMMAND} -E env PATH=/nonexistent
        ${XCC} ${opt} -o ${bin} ${SRC}/tests/xcc/consttab_lut.c
        OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 60)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "xcc ${opt} failed (${rc}):\n${o}${e}")
    endif()
    execute_process(COMMAND ${bin} OUTPUT_VARIABLE ro ERROR_VARIABLE re RESULT_VARIABLE rc TIMEOUT 30)
    if(NOT rc EQUAL 0 OR NOT "${ro}" STREQUAL "consttab_lut ok\n")
        message(FATAL_ERROR "consttab${opt} failed (${rc}): '${ro}' '${re}'")
    endif()
endforeach()

# 3. Cross-compile check for AArch64 and RV64
if(EXISTS "${CBCAOT_A64}" AND EXISTS "${CBCAOT_RV64}")
    execute_process(COMMAND ${XCC} -O2 -t aarch64-aapcs --native --exe ${OUT}/ct_a64.img
        ${SRC}/tests/xcc/consttab_lut.c ${libc_srcs}
        OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 60)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "xcc -t aarch64-aapcs failed (${rc}):\n${o}${e}")
    endif()
    execute_process(COMMAND ${CBCAOT_A64} ${OUT}/ct_a64.img
        OUTPUT_FILE ${OUT}/ct_a64.o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 60)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "cbcaot_a64 failed (${rc}): ${e}")
    endif()
    execute_process(COMMAND ${CBCAOT_RV64} ${OUT}/ct_a64.img
        OUTPUT_FILE ${OUT}/ct_rv64.o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 60)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "cbcaot_rv64 failed (${rc}): ${e}")
    endif()
endif()
