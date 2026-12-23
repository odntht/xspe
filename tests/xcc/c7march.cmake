# SPDX-License-Identifier: GPL-3.0-or-later
# C7 (tools/xcc/README.md): cbcaot --march, --features and --mtune lowering and feature gating:
# - xcc -march=M compiles and links standalone executables cleanly (no "past --features" warning) for
#   x86-64, x86-64-v2, x86-64-v3, x86-64-v4, core2, znver4, and native, and each executable runs to
#   the exact expected result;
# - cbcaot with no CPU given, --march=x86-64, --features=sse,sse2, --features=, and --march=x86-64-v4
#   --features=sse,sse2 produce byte-for-byte identical baseline objects (SSE2 movq/movd, zero VEX/EVEX/BMI): the
#   machine that runs cbcaot does not choose for those that run what it writes;
# - cbcaot --march=x86-64-v3 gates EVEX (vcvtusi2*/vcvt*2usi, a zmm or an opmask register) out while emitting VEX
#   vmovq/vmovd when built on an AVX host; --march=x86-64-v4 emits EVEX when built on an AVX-512F host;
# - cbcaot_exe itself is compiled for baseline x86-64 (zero VEX/EVEX/BMI/POPCNT/LZCNT/MOVBE/CRC32);
# - unknown features, unknown standalone --march=, and empty --march=/--mtune= are refused (status 2);
# - cbcaot_a64 accepts --march=armv8-a --mtune=generic --features= and refuses --march=x86-64.
# cmake -DXCC=... -DCBCAOT=... -DRUNTIME=<cbcaot_exe> [-DCBCAOT_A64=...] [-DOBJDUMP=...]
#       -DSRC=<source tree> -DOUT=<dir> -P c7march.cmake
cmake_minimum_required(VERSION 3.28)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT})
set(bad)

set(prog "${OUT}/c7prog.c")
file(WRITE "${prog}"
    "#include <stdio.h>\n"
    "double fp_mix(double a, double b, unsigned long u) {\n"
    "    double du = (double)u;\n"
    "    return a * b + du;\n"
    "}\n"
    "unsigned long fp_to_u64(double x) {\n"
    "    return (unsigned long)x;\n"
    "}\n"
    "float f32_mix(float a, unsigned int u) {\n"
    "    return a + (float)u;\n"
    "}\n"
    "unsigned int f32_to_u32(float x) {\n"
    "    return (unsigned int)x;\n"
    "}\n"
    "unsigned long f32_to_u64(float x) {\n"
    "    return (unsigned long)x;\n"
    "}\n"
    "float u64_to_f32(unsigned long u) {\n"
    "    return (float)u;\n"
    "}\n"
    "int main(void) {\n"
    "    unsigned long u = 1234567890123UL;\n"
    "    double d = fp_mix(1.5, 2.0, u);\n"
    "    unsigned long r = fp_to_u64(d);\n"
    "    unsigned long hi = 0xC000000000000800UL;\n"
    "    double dhi = fp_mix(0.0, 0.0, hi);\n"
    "    unsigned long rhi = fp_to_u64(dhi);\n"
    "    float f = f32_mix(3.5f, 40000U);\n"
    "    unsigned int ru = f32_to_u32(f);\n"
    "    float fhi = u64_to_f32(0xC000000000000000UL);\n"
    "    unsigned long rfhi = f32_to_u64(fhi);\n"
    "    printf(\"d=%.1f r=%lu rhi=%lx f=%.1f ru=%u rfhi=%lx\\n\", d, r, rhi, f, ru, rfhi);\n"
    "    return (r == 1234567890126UL && rhi == hi && ru == 40003U && rfhi == 0xC000000000000000UL) ? 0 : 1;\n"
    "}\n")

set(want_out "d=1234567890126.0 r=1234567890126 rhi=c000000000000800 f=40003.5 ru=40003 rfhi=c000000000000000\n")

# 1. End-to-end xcc -march=M -> executable -> run
foreach(m x86-64 x86-64-v2 x86-64-v3 x86-64-v4 core2 znver4 native)
    set(exe "${OUT}/run_${m}")
    execute_process(COMMAND ${XCC} -march=${m} -o "${exe}" "${prog}"
        OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc)
    if(NOT rc EQUAL 0)
        string(APPEND bad "xcc -march=${m} failed (${rc}):\n${o}${e}\n")
        continue()
    endif()
    if(e MATCHES "past --features")
        string(APPEND bad "xcc -march=${m} still emitted C7 stub warning:\n${e}\n")
    endif()
    execute_process(COMMAND "${exe}" OUTPUT_VARIABLE ro ERROR_VARIABLE re RESULT_VARIABLE rrc)
    if(NOT rrc EQUAL 0 OR NOT ro STREQUAL "${want_out}")
        string(APPEND bad "${exe} (${rrc}) gave '${ro}' (err '${re}'), want '${want_out}'\n")
    endif()
endforeach()

# 2. Build a native .img for direct cbcaot object inspection
set(img "${OUT}/c7prog.img")
set(libc_files)
foreach(f start.c stdio.c sys.c malloc.c string.c ctype.c stdlib.c)
    list(APPEND libc_files "${SRC}/tools/xcc/libc/${f}")
endforeach()
execute_process(COMMAND ${XCC} --native --exe "${img}" "${prog}" ${libc_files}
    OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "xcc --native --exe failed (${rc}):\n${o}${e}")
endif()

function(run_cbcaot_obj out_file)
    execute_process(COMMAND ${CBCAOT} ${ARGN} "${img}"
        OUTPUT_FILE "${out_file}" ERROR_VARIABLE e RESULT_VARIABLE rc)
    if(NOT rc EQUAL 0)
        string(APPEND bad "cbcaot ${ARGN} failed (${rc}):\n${e}\n")
        set(bad "${bad}" PARENT_SCOPE)
    endif()
endfunction()

run_cbcaot_obj("${OUT}/obj_default.o")
run_cbcaot_obj("${OUT}/obj_v1.o" --march=x86-64)
run_cbcaot_obj("${OUT}/obj_v2.o" --march=x86-64-v2)
run_cbcaot_obj("${OUT}/obj_v3.o" --march=x86-64-v3)
run_cbcaot_obj("${OUT}/obj_v4.o" --march=x86-64-v4)
run_cbcaot_obj("${OUT}/obj_native.o" --march=native)
run_cbcaot_obj("${OUT}/obj_f_base.o" --features=sse,sse2)
run_cbcaot_obj("${OUT}/obj_f_empty.o" --features=)
run_cbcaot_obj("${OUT}/obj_f_override.o" --march=x86-64-v4 --features=sse,sse2)
run_cbcaot_obj("${OUT}/obj_f_rev.o" --features=sse,sse2 --march=x86-64-v4)
run_cbcaot_obj("${OUT}/obj_core2.o" --march=core2 --features=sse,sse2,sse3,ssse3 --mtune=core2)

# Baseline equivalence checks
file(SHA256 "${OUT}/obj_v1.o" h_v1)
foreach(f obj_default.o obj_f_base.o obj_f_empty.o obj_f_override.o obj_f_rev.o obj_core2.o)
    file(SHA256 "${OUT}/${f}" h_cur)
    if(NOT h_cur STREQUAL h_v1)
        string(APPEND bad "${f} differs from baseline --march=x86-64 object (${h_cur} != ${h_v1})\n")
    endif()
endforeach()

# 3. Disassembly checks (if objdump / llvm-objdump is available)
if(NOT OBJDUMP)
    find_program(OBJDUMP NAMES llvm-objdump objdump)
endif()
if(OBJDUMP)
    # one symbol's listing: GNU's --disassemble=SYMBOL, LLVM's (FreeBSD's objdump is one) --disassemble-symbols=SYMBOL
    execute_process(COMMAND ${OBJDUMP} --version OUTPUT_VARIABLE od_version ERROR_QUIET)
    set(od_symbol --disassemble)
    if(od_version MATCHES "LLVM")
        set(od_symbol --disassemble-symbols)
    endif()

    # 3a. cbcaot_exe's own runtime functions must contain zero post-baseline x86-64 instructions
    #     (static libc.a may contain CPUID-dispatched IFUNC variants, so check cbcaot's own symbols)
    set(past_baseline "\t(v[a-z0-9]+|bzhi|mulx|rorx|sarx|shlx|shrx|pdep|pext|tzcnt|lzcnt|andn|bextr|blsi|blsmsk|blsr|popcnt|movbe|crc32)[ \t]")
    if(RUNTIME AND EXISTS "${RUNTIME}")
        foreach(sym main aot_main aot_rec_step cbc_aot_call cbc_aot_enter)
            execute_process(COMMAND ${OBJDUMP} ${od_symbol}=${sym} "${RUNTIME}"
                OUTPUT_VARIABLE d_rt ERROR_VARIABLE e_rt RESULT_VARIABLE rc_rt)
            if(NOT rc_rt EQUAL 0)
                string(APPEND bad "objdump ${od_symbol}=${sym} ${RUNTIME} failed (${rc_rt}): ${e_rt}\n")
            elseif(NOT d_rt MATCHES "<${sym}>:")
                string(APPEND bad "objdump ${od_symbol}=${sym} ${RUNTIME} did not find <${sym}>\n")
            else()
                string(REGEX MATCHALL "${past_baseline}" rt_bad "${d_rt}")
                if(rt_bad)
                    list(LENGTH rt_bad rt_n)
                    string(APPEND bad "cbcaot_exe <${sym}> contains ${rt_n} non-baseline instructions: ${rt_bad}\n")
                endif()
            endif()
        endforeach()
    endif()

    # 3b. Baseline objects (x86-64, x86-64-v2) must have zero VEX/EVEX (x86-64: nothing past it), emit SSE2
    #     movq/movd xmm, and lower all 4 unsigned float<->u64 conversions natively without calling aot_rec_step
    foreach(tag v1 v2)
        execute_process(COMMAND ${OBJDUMP} -dr "${OUT}/obj_${tag}.o" OUTPUT_VARIABLE d_o RESULT_VARIABLE rc_o)
        if(NOT rc_o EQUAL 0)
            string(APPEND bad "objdump -dr obj_${tag}.o failed (${rc_o})\n")
        else()
            string(REGEX MATCHALL "\tv[a-z0-9]+[ \t]" vex_hits "${d_o}")
            if(vex_hits)
                string(APPEND bad "obj_${tag}.o emitted VEX/EVEX instructions: ${vex_hits}\n")
            endif()
            string(REGEX MATCHALL "${past_baseline}" past_hits "${d_o}")
            if(tag STREQUAL "v1" AND past_hits)
                string(APPEND bad "obj_v1.o emitted instructions past x86-64: ${past_hits}\n")
            endif()
            if(NOT d_o MATCHES "\tmov[qd][ \t]+[^\n]*xmm")
                string(APPEND bad "obj_${tag}.o missing expected SSE2 movq/movd xmm marshaling\n")
            endif()
            foreach(fn fp_mix fp_to_u64 f32_mix f32_to_u32 f32_to_u64 u64_to_f32)
                execute_process(COMMAND ${OBJDUMP} -dr "${od_symbol}=${fn}.cbc" "${OUT}/obj_${tag}.o"
                    OUTPUT_VARIABLE d_fn RESULT_VARIABLE rc_fn)
                if(NOT rc_fn EQUAL 0 OR NOT d_fn MATCHES "<${fn}\\.cbc>:")
                    string(APPEND bad "obj_${tag}.o missing <${fn}.cbc> (${rc_fn})\n")
                elseif(d_fn MATCHES "aot_rec_step")
                    string(APPEND bad "obj_${tag}.o <${fn}.cbc> fell back to aot_rec_step instead of baseline SSE2\n")
                endif()
            endforeach()
        endif()
    endforeach()

    # 3c. x86-64-v3 must have zero EVEX (vcvtusi2*/vcvt*2usi, zmm, opmasks: strlen's scan has an AVX-512 tier) and zero aot_rec_step in the FP functions
    execute_process(COMMAND ${OBJDUMP} -dr "${OUT}/obj_v3.o" OUTPUT_VARIABLE d_v3 RESULT_VARIABLE rc_v3)
    execute_process(COMMAND ${OBJDUMP} -d "${OUT}/obj_v4.o" OUTPUT_VARIABLE d_v4 RESULT_VARIABLE rc_v4)
    execute_process(COMMAND ${OBJDUMP} -d "${OUT}/obj_native.o" OUTPUT_VARIABLE d_nat RESULT_VARIABLE rc_nat)
    if(NOT rc_v3 EQUAL 0 OR NOT rc_v4 EQUAL 0 OR NOT rc_nat EQUAL 0)
        string(APPEND bad "objdump -d v3/v4/native failed (${rc_v3}/${rc_v4}/${rc_nat})\n")
    else()
        string(REGEX MATCHALL "\tvcvt(usi2|s[sd]2usi)[ \t]|%?zmm[0-9]+|%k[0-7]" v3_evex "${d_v3}")
        if(v3_evex)
            string(APPEND bad "obj_v3.o emitted AVX-512 EVEX instructions: ${v3_evex}\n")
        endif()
        foreach(fn fp_mix fp_to_u64 f32_mix f32_to_u32 f32_to_u64 u64_to_f32)
            execute_process(COMMAND ${OBJDUMP} -dr "${od_symbol}=${fn}.cbc" "${OUT}/obj_v3.o"
                OUTPUT_VARIABLE d_fn RESULT_VARIABLE rc_fn)
            if(NOT rc_fn EQUAL 0 OR NOT d_fn MATCHES "<${fn}\\.cbc>:")
                string(APPEND bad "obj_v3.o missing <${fn}.cbc> (${rc_fn})\n")
            elseif(d_fn MATCHES "aot_rec_step")
                string(APPEND bad "obj_v3.o <${fn}.cbc> fell back to aot_rec_step instead of SSE2\n")
            endif()
        endforeach()
        # Positive gating: if native build host has AVX vmovq/vmovd, v3 and v4 must emit them too
        if(d_nat MATCHES "\tvmov[qd][ \t]")
            if(NOT d_v3 MATCHES "\tvmov[qd][ \t]")
                string(APPEND bad "obj_v3.o did not emit VEX vmovq/vmovd on an AVX build host\n")
            endif()
            if(NOT d_v4 MATCHES "\tvmov[qd][ \t]")
                string(APPEND bad "obj_v4.o did not emit VEX vmovq/vmovd on an AVX build host\n")
            endif()
        endif()
        # Positive gating: if native build host has AVX-512F vcvt*usi*, v4 must emit them too
        if(d_nat MATCHES "\tvcvtusi2sd[ \t]")
            if(NOT d_v4 MATCHES "\tvcvtusi2sd[ \t]")
                string(APPEND bad "obj_v4.o did not emit AVX-512F vcvtusi2sd on an AVX-512F build host\n")
            endif()
        endif()
    endif()
endif()

# 4. Negative CLI checks
foreach(case
        "--features=bogus_ext|unknown CPU feature"
        "--march=bogus|unknown --march= CPU"
        "--march=|--march= requires a CPU name"
        "--mtune=|--mtune= requires a core name")
    string(REPLACE "|" ";" parts "${case}")
    list(GET parts 0 arg)
    list(GET parts 1 want)
    execute_process(COMMAND ${CBCAOT} "${arg}" "${img}" OUTPUT_QUIET ERROR_VARIABLE e RESULT_VARIABLE rc)
    string(FIND "${e}" "${want}" at)
    if(NOT rc EQUAL 2 OR at EQUAL -1)
        string(APPEND bad "cbcaot ${arg} gave rc=${rc}, err='${e}', want rc=2 with '${want}'\n")
    endif()
endforeach()

# 5. cbcaot_a64 CLI checks
if(CBCAOT_A64 AND EXISTS "${CBCAOT_A64}")
    execute_process(COMMAND ${CBCAOT_A64} --march=armv8-a --mtune=generic --features= "${img}"
        OUTPUT_FILE "${OUT}/a64_ok.o" ERROR_VARIABLE e RESULT_VARIABLE rc)
    file(SIZE "${OUT}/a64_ok.o" a64_sz)
    if(NOT rc EQUAL 0 OR a64_sz LESS 64)
        string(APPEND bad "cbcaot_a64 --march=armv8-a failed (rc=${rc}, size=${a64_sz}):\n${e}\n")
    endif()
    execute_process(COMMAND ${CBCAOT_A64} --march=x86-64 "${img}" OUTPUT_QUIET ERROR_VARIABLE e RESULT_VARIABLE rc)
    string(FIND "${e}" "unknown --march= CPU" at)
    if(NOT rc EQUAL 2 OR at EQUAL -1)
        string(APPEND bad "cbcaot_a64 --march=x86-64 gave rc=${rc}, err='${e}', want rc=2\n")
    endif()
endif()

if(bad)
    message(FATAL_ERROR "${bad}")
endif()
