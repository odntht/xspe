# SPDX-License-Identifier: GPL-3.0-or-later
# RDNA (src/isa/rdna): the decoder on the RDNA 2 table (the gfx1030 model's) and on RDNA 1's with the BVH
# instructions (gfx1013's), whatever XSPE_RDNA_MODEL the build loads, against itself and against llvm-mc's words;
# the committed gen/ against a fresh gcngen run (the families and opcodes from AMD's XML, RDNA 1's and RDNA 2's
# semantics from their guides), and every instruction of each model against llvm-mc's
# disassembler for that gfx (REGEN mode only).
set(rdna_t ${CMAKE_CURRENT_LIST_DIR})
set(rdna_src ${PROJECT_SOURCE_DIR}/src/isa/rdna)
set(XSPE_RDNA_GFX1030 ${rdna_src}/package.lisp ${rdna_src}/model/gfx1030.lisp ${rdna_src}/state.lisp
    ${rdna_src}/defrdna.lisp ${rdna_src}/gen/fmt-rdna2.lisp ${rdna_src}/formats.lisp ${rdna_src}/gen/rdna2.lisp
    ${rdna_src}/add/atc.lisp ${rdna_src}/decode.lisp
    ${rdna_src}/encode.lisp ${rdna_src}/elf.lisp ${rdna_src}/sem.lisp ${rdna_src}/gen/sem-rdna2.lisp ${rdna_src}/gen/unread-rdna2.lisp
    ${PROJECT_SOURCE_DIR}/src/lib/amdsrc.lisp ${rdna_src}/rdnaexec.lisp ${rdna_src}/definsn.lisp
    ${rdna_src}/cost.lisp ${rdna_src}/cost/amd/rdna2/navi22.lisp ${rdna_src}/rop.lisp
    ${rdna_src}/kmd.lisp ${rdna_src}/sgpu.lisp ${rdna_src}/pm4.lisp ${rdna_src}/gfx.lisp)
set(XSPE_RDNA_GFX1033 ${rdna_src}/package.lisp ${rdna_src}/model/gfx1033.lisp ${rdna_src}/state.lisp
    ${rdna_src}/defrdna.lisp ${rdna_src}/gen/fmt-rdna2.lisp ${rdna_src}/formats.lisp ${rdna_src}/gen/rdna2.lisp
    ${rdna_src}/add/atc.lisp ${rdna_src}/decode.lisp
    ${rdna_src}/encode.lisp ${rdna_src}/elf.lisp ${rdna_src}/sem.lisp ${rdna_src}/gen/sem-rdna2.lisp ${rdna_src}/gen/unread-rdna2.lisp
    ${PROJECT_SOURCE_DIR}/src/lib/amdsrc.lisp ${rdna_src}/rdnaexec.lisp ${rdna_src}/definsn.lisp
    ${rdna_src}/cost.lisp ${rdna_src}/cost/amd/rdna2/navi22.lisp ${rdna_src}/rop.lisp
    ${rdna_src}/kmd.lisp ${rdna_src}/sgpu.lisp ${rdna_src}/pm4.lisp ${rdna_src}/gfx.lisp)
# Raphael and Granite Ridge's integrated GPU (gfx1036): the raw AMD host's default model (XSPE_GPU=amdgpu)
set(XSPE_RDNA_GFX1036 ${XSPE_RDNA_GFX1033})
list(TRANSFORM XSPE_RDNA_GFX1036 REPLACE "/model/gfx1033\\.lisp$" "/model/gfx1036.lisp")
# RDNA 3 (gfx11): the table and the decoder (no semantics are read for it yet)
set(XSPE_RDNA_GFX1100 ${rdna_src}/package.lisp ${rdna_src}/model/gfx1100.lisp ${rdna_src}/state.lisp
    ${rdna_src}/defrdna.lisp ${rdna_src}/gen/fmt-rdna3.lisp ${rdna_src}/formats.lisp ${rdna_src}/gen/rdna3.lisp
    ${rdna_src}/decode.lisp ${rdna_src}/encode.lisp)
# RDNA 3 APU (gfx1103, Phoenix / Radeon 780M): model, empirical cost model, KMD and PM4
set(XSPE_RDNA_GFX1103 ${rdna_src}/package.lisp ${rdna_src}/model/gfx1103.lisp ${rdna_src}/state.lisp
    ${rdna_src}/defrdna.lisp ${rdna_src}/gen/fmt-rdna3.lisp ${rdna_src}/formats.lisp ${rdna_src}/gen/rdna3.lisp
    ${rdna_src}/decode.lisp ${rdna_src}/encode.lisp
    ${rdna_src}/cost.lisp ${rdna_src}/cost/amd/rdna3/phoenix.lisp
    ${rdna_src}/kmd.lisp ${rdna_src}/sgpu.lisp ${rdna_src}/pm4.lisp ${rdna_src}/gfx.lisp)
# RDNA 3 (gfx1103) full compute stack: KMD, GFX11 PM4, wave executor (using RDNA 2 ALU semantics by opcode name)
set(XSPE_RDNA_GFX1103_COMPUTE ${rdna_src}/package.lisp ${rdna_src}/model/gfx1103.lisp ${rdna_src}/state.lisp
    ${rdna_src}/defrdna.lisp ${rdna_src}/gen/fmt-rdna3.lisp ${rdna_src}/formats.lisp ${rdna_src}/gen/rdna3.lisp
    ${rdna_src}/decode.lisp ${rdna_src}/encode.lisp
    ${rdna_src}/sem.lisp ${rdna_src}/gen/sem-rdna2.lisp ${rdna_src}/gen/unread-rdna2.lisp
    ${PROJECT_SOURCE_DIR}/src/lib/amdsrc.lisp ${rdna_src}/rdnaexec.lisp ${rdna_src}/definsn.lisp ${rdna_src}/kmd.lisp ${rdna_src}/sgpu.lisp ${rdna_src}/pm4.lisp ${rdna_src}/gfx.lisp)
# RDNA 4 (gfx12): the table, decoder and encoder (no semantics are read for it yet)
set(XSPE_RDNA_GFX1201 ${rdna_src}/package.lisp ${rdna_src}/model/gfx1201.lisp ${rdna_src}/state.lisp
    ${rdna_src}/defrdna.lisp ${rdna_src}/gen/fmt-rdna4.lisp ${rdna_src}/formats.lisp ${rdna_src}/gen/rdna4.lisp
    ${rdna_src}/decode.lisp ${rdna_src}/encode.lisp)
# RDNA 4 (gfx1201) full compute stack: KMD, GFX12 PM4, wave executor (using RDNA 2 ALU semantics by opcode name)
set(XSPE_RDNA_GFX1201_COMPUTE ${XSPE_RDNA_GFX1201}
    ${rdna_src}/sem.lisp ${rdna_src}/gen/sem-rdna2.lisp ${rdna_src}/gen/unread-rdna2.lisp
    ${PROJECT_SOURCE_DIR}/src/lib/amdsrc.lisp ${rdna_src}/rdnaexec.lisp ${rdna_src}/definsn.lisp ${rdna_src}/kmd.lisp ${rdna_src}/sgpu.lisp ${rdna_src}/pm4.lisp ${rdna_src}/gfx.lisp)
# GCN 5.1 / Vega (gfx90c, wave64) full compute stack: Vega ISA tables, semantics, KMD, GFX9 PM4, ELF, wave64 executor
set(XSPE_RDNA_GFX90C ${rdna_src}/package.lisp ${rdna_src}/model/gfx90c.lisp ${rdna_src}/state.lisp
    ${rdna_src}/defrdna.lisp ${rdna_src}/gen/fmt-gfx9.lisp ${rdna_src}/formats.lisp ${rdna_src}/gen/gfx9.lisp
    ${rdna_src}/decode.lisp ${rdna_src}/encode.lisp ${rdna_src}/elf.lisp
    ${rdna_src}/sem.lisp ${rdna_src}/gen/sem-gfx9.lisp ${rdna_src}/gen/unread-gfx9.lisp
    ${PROJECT_SOURCE_DIR}/src/lib/amdsrc.lisp ${rdna_src}/rdnaexec.lisp ${rdna_src}/definsn.lisp ${rdna_src}/kmd.lisp ${rdna_src}/sgpu.lisp ${rdna_src}/pm4.lisp ${rdna_src}/gfx.lisp)
# GCN 5.0 / Vega (gfx902, Raven Ridge / Picasso, wave64)
set(XSPE_RDNA_GFX902 ${XSPE_RDNA_GFX90C})
list(TRANSFORM XSPE_RDNA_GFX902 REPLACE "/model/gfx90c\\.lisp$" "/model/gfx902.lisp")
set(XSPE_RDNA_GFX1013 ${rdna_src}/package.lisp ${rdna_src}/model/gfx1013.lisp ${rdna_src}/state.lisp
    ${rdna_src}/defrdna.lisp ${PROJECT_SOURCE_DIR}/src/lib/surface.lisp ${rdna_src}/tile.lisp ${rdna_src}/desc.lisp ${rdna_src}/gen/fmt-rdna1.lisp ${rdna_src}/formats.lisp ${rdna_src}/gen/rdna1.lisp
    ${rdna_src}/add/bvh.lisp
    ${rdna_src}/decode.lisp ${rdna_src}/encode.lisp ${rdna_src}/sem.lisp ${rdna_src}/gen/sem-rdna1.lisp
    ${rdna_src}/gen/unread-rdna1.lisp ${PROJECT_SOURCE_DIR}/src/lib/amdsrc.lisp ${rdna_src}/rdnaexec.lisp ${rdna_src}/definsn.lisp)
xspe_eval_test(rdna_decode ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/dectable.lisp ${rdna_t}/decode.lisp)
# RDNA 1's semantics (the PS5's) on sample values worked out from the guide's rows (sem.lisp)
xspe_eval_test(rdna_sem ${XSPE_CORE} ${XSPE_RDNA_GFX1013} ${rdna_t}/sem.lisp)
# RDNA core:definsn oracle value-comparison against DEFRDNASEM
xspe_eval_test(rdna_definsn ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/definsn.lisp)
# expanded RDNA 2/3/4 ALU semantics (f64, f16, carry/borrow, bitops, packed, dot, dual) on concrete spec vectors
xspe_eval_test(rdna_sem_ext ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/semext.lisp)
# the lane semantics of RDNA 1, RDNA 2 and Vega against the guide's worked examples, a second reading of the opcodes
# GCN has too (tests/isa/gcn), and values worked out by hand
foreach(m GFX1013 GFX1030 GFX90C)
    string(TOLOWER ${m} n)
    xspe_eval_test(rdna_bodies_${n} ${XSPE_CORE} ${XSPE_RDNA_${m}} ${PROJECT_SOURCE_DIR}/src/isa/gcn/package.lisp
        ${PROJECT_SOURCE_DIR}/tests/isa/gcn/vectors.lisp ${PROJECT_SOURCE_DIR}/tests/isa/gcn/examples.lisp
        ${rdna_t}/bodies.lisp)
endforeach()
# the opcodes with a 16-bit result, both halves, and the binary32 ones against what a card gave (our own measurements)
xspe_eval_test(rdna_halfcard ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/halfcard.lisp ${rdna_t}/floatcard.lisp
    ${rdna_t}/halfcheck.lisp)
# what each opcode's sources and result are, src/lib/amdsrc.lisp's word against AMD's machine-readable files (kinds.lisp, by kinds.py)
foreach(m GFX1013 GFX1030)
    string(TOLOWER ${m} n)
    xspe_eval_test(rdna_kinds_${n} ${XSPE_CORE} ${XSPE_GCN} ${XSPE_RDNA_${m}} ${rdna_t}/kinds.lisp ${rdna_t}/kindcheck.lisp)
endforeach()
# RDNA 2 wave32 executor (rdnaexec.lisp): deckrun, amframe fill/copy, EXEC-mask control flow, i64/f64, atomics
xspe_eval_test(rdna_exec ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/exec.lisp)
xspe_lower_test(rdna_exec ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/execlow.lisp)
# the descriptors' FORMAT as GCN's pair, each sample by its name in Mesa's enumeration (desc.lisp)
xspe_eval_test(rdna_desc ${XSPE_CORE} ${XSPE_RDNA_GFX1013} ${rdna_t}/desc.lisp)
# the standard swizzles' offsets (tile.lisp, STD-TILE-OFFSET) on samples worked out from KytyPS5's masks (tile.lisp)
xspe_eval_test(rdna_tile ${XSPE_CORE} ${XSPE_RDNA_GFX1013} ${rdna_t}/tile.lisp)
xspe_eval_test(rdna_decode_gfx1013 ${XSPE_CORE} ${XSPE_RDNA_GFX1013} ${rdna_t}/dectable.lisp ${rdna_t}/decode.lisp)
# RDNA 3 (gfx11): the gfx1100 model's table (gen/rdna3.lisp) against itself and llvm-mc's gfx1100 words
xspe_eval_test(rdna_decode_gfx1100 ${XSPE_CORE} ${XSPE_RDNA_GFX1100} ${rdna_t}/dectable.lisp ${rdna_t}/decode11.lisp)
# RDNA 4 (gfx12): the gfx1201 model's table (gen/rdna4.lisp) against itself and llvm-mc's gfx1201 words
xspe_eval_test(rdna_decode_gfx1201 ${XSPE_CORE} ${XSPE_RDNA_GFX1201} ${rdna_t}/dectable.lisp ${rdna_t}/decode12.lisp)
# GCN 5.1 / Vega (gfx90c): table, llvm-mc vectors, KMD/PM4/ELF/wave64 executor, and C99 lowering
xspe_eval_test(rdna_decode_gfx90c ${XSPE_CORE} ${XSPE_RDNA_GFX90C} ${rdna_t}/dectable.lisp ${rdna_t}/decode9.lisp)
xspe_eval_test(rdna_gfx9 ${XSPE_CORE} ${XSPE_RDNA_GFX90C} ${rdna_t}/gfx9.lisp)
xspe_lower_test(rdna_exec_gfx90c ${XSPE_CORE} ${XSPE_RDNA_GFX90C} ${rdna_t}/execlow9.lisp)
# the decoder lowered to C, with the build's machine's RDNA model replaced by gfx1030
xspe_lower_test(rdna ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/lower.lisp)
if(XSPE_REGEN AND TARGET gcngen AND XSPE_RDNA1_TEXT AND XSPE_RDNA2_TEXT AND XSPE_VEGA_TEXT
        AND XSPE_MRISA_RDNA1_XML AND XSPE_MRISA_RDNA2_XML AND XSPE_MRISA_RDNA3_XML AND XSPE_MRISA_RDNA4_XML)
    add_test(NAME rdna_regen
        COMMAND ${CMAKE_COMMAND} -DGCNGEN=$<TARGET_FILE:gcngen> -DXML1=${XSPE_MRISA_RDNA1_XML}
            -DXSHA1=${XSPE_MRISA_RDNA1_SHA256} -DXML2=${XSPE_MRISA_RDNA2_XML} -DXSHA2=${XSPE_MRISA_RDNA2_SHA256}
            -DXML3=${XSPE_MRISA_RDNA3_XML} -DXSHA3=${XSPE_MRISA_RDNA3_SHA256}
            -DXML4=${XSPE_MRISA_RDNA4_XML} -DXSHA4=${XSPE_MRISA_RDNA4_SHA256}
            -DTEXT1=${XSPE_RDNA1_TEXT} -DSHA1=${XSPE_RDNA1_SHA256} -DTEXT2=${XSPE_RDNA2_TEXT} -DSHA2=${XSPE_RDNA2_SHA256}
            -DTEXT9=${XSPE_VEGA_TEXT} -DSHA9=${XSPE_VEGA_SHA256}
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rdna_regen -DREF=${rdna_src}/gen -P ${rdna_t}/regen.cmake)
endif()
# the ROCm host's combinations (rop.lisp): both modes' roles and who runs the pixel output, a set that is none refused
xspe_eval_test(rdna_rop ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/rop.lisp)
# the cost model (cost.lisp, cost/amd/rdna2/navi22.lisp): each tile opcode's class and units
xspe_eval_test(rdna_cost ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/cost.lisp)
# Phoenix / Radeon 780M (gfx1103, RDNA 3 APU) empirical opcode, hazard, occupancy, memory, PM4, KMD & passplan model
xspe_eval_test(rdna_cost_phoenix ${XSPE_CORE} ${XSPE_SPIRV} ${PROJECT_SOURCE_DIR}/src/isa/spirv/cost/amd/rdna3/phoenix.lisp
    ${XSPE_RDNA_GFX1103} ${rdna_t}/cost_phoenix.lisp)
xspe_eval_test(rdna_cost_gfx9 ${XSPE_CORE}
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/cost.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/cost/amd/gfx9/barcelo.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/cost/amd/gfx9/picasso.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/cost/amd/rdna2/vangogh.lisp
    ${rdna_t}/cost_gfx9.lisp)
# the encoder (encode.lisp): the instructions it writes, and a value its field cannot hold refused with both named
xspe_eval_test(rdna_encode ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/encode.lisp)
xspe_eval_test(rdna_encode_refuse ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/encerr.lisp)
get_filename_component(xspe_cc_dir ${CMAKE_C_COMPILER} DIRECTORY)
find_program(XSPE_LLVM_MC NAMES llvm-mc llvm-mc19 HINTS ${xspe_cc_dir})
# gfx1100: LLVM 19 does not disassemble all of RDNA 3 (v_swap_b16, s_endpgm_ordered_ps_done); a newer llvm-mc does
find_program(XSPE_LLVM_MC_NEW NAMES llvm-mc23 llvm-mc22 llvm-mc21 llvm-mc20)
# the same instructions judged by llvm-mc's disassembler: its text for each bytes must be the encoder's
add_test(NAME rdna_encode_llvm
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/rdna_encode_llvm.rsp -DLLVM_MC=${XSPE_LLVM_MC} -DMCPU=gfx1030
        "-DINPUT=${XSPE_CORE};${XSPE_RDNA_GFX1030};${rdna_t}/encode.lisp" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rdna_encode_llvm
        -P ${rdna_t}/encode.cmake)
set_tests_properties(rdna_encode_llvm PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: ")
set(xspe_mc12 ${XSPE_LLVM_MC})
if(XSPE_LLVM_MC_NEW)
    set(xspe_mc12 ${XSPE_LLVM_MC_NEW})
endif()
add_test(NAME rdna_encode_llvm_gfx1201
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/rdna_encode_llvm_gfx1201.rsp -DLLVM_MC=${xspe_mc12} -DMCPU=gfx1201
        "-DINPUT=${XSPE_CORE};${XSPE_RDNA_GFX1201};${rdna_t}/encode12.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rdna_encode_llvm_gfx1201 -P ${rdna_t}/encode.cmake)
set_tests_properties(rdna_encode_llvm_gfx1201 PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: ")
add_test(NAME rdna_encode_llvm_gfx902
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/rdna_encode_llvm_gfx902.rsp -DLLVM_MC=${XSPE_LLVM_MC} -DMCPU=gfx902
        "-DINPUT=${XSPE_CORE};${XSPE_RDNA_GFX902};${rdna_t}/encode9.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rdna_encode_llvm_gfx902 -P ${rdna_t}/encode.cmake)
set_tests_properties(rdna_encode_llvm_gfx902 PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: ")
add_test(NAME rdna_encode_llvm_gfx90c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/rdna_encode_llvm_gfx90c.rsp -DLLVM_MC=${XSPE_LLVM_MC} -DMCPU=gfx90c
        "-DINPUT=${XSPE_CORE};${XSPE_RDNA_GFX90C};${rdna_t}/encode9.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rdna_encode_llvm_gfx90c -P ${rdna_t}/encode.cmake)
set_tests_properties(rdna_encode_llvm_gfx90c PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: ")
if(XSPE_REGEN AND XSPE_LLVM_MC)
    foreach(m gfx902 gfx90c gfx1030 gfx1013 gfx1100 gfx1201)
        string(TOUPPER ${m} M)
        set(xspe_mc ${XSPE_LLVM_MC})
        if((m STREQUAL gfx1100 OR m STREQUAL gfx1201) AND XSPE_LLVM_MC_NEW)
            set(xspe_mc ${XSPE_LLVM_MC_NEW})
        endif()
        add_test(NAME rdna_llvm_${m}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/rdna_llvm_${m}.rsp -DLLVM_MC=${xspe_mc} -DMCPU=${m}
                "-DINPUT=${XSPE_CORE};${XSPE_RDNA_${M}};${rdna_t}/llvm.lisp" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rdna_llvm_${m}
                -P ${rdna_t}/llvm.cmake)
        set_tests_properties(rdna_llvm_${m} PROPERTIES TIMEOUT 900)
    endforeach()
endif()
# The ROCm host's device (tests/isel/rocmgpu.cmake, hsarun.c): ROCm's HSA runtime from XSPE_ROCM_DIR (a prefix with
# lib/libhsa-runtime64.so.1 and include/hsa/hsa.h), kernels written by the encoder into code objects of our own
# (elf.lisp) for the agent's processor. rdna_hsa: a kernel against its formula (hsasmoke.lisp); rdna_sem_gpu: every
# 32-bit integer VALU semantics on the device against the semantics (semgpu.lisp). Without the runtime, /dev/kfd
# or a GPU they print SKIP and the option or the device that is missing (XSPE_ROCM_DIR: src/files.cmake).
if(NOT XSPE_ROCM_DIR)
    message(STATUS "the ROCm host's GPU tests (rdna_hsa, rdna_sem_gpu, rdna_half_gpu, isel_sm53rdna_gpu) will SKIP: "
        "XSPE_ROCM_DIR is not set")
endif()
set(xspe_rocm_args -DCC=${CMAKE_C_COMPILER} -DROCM=${XSPE_ROCM_DIR} -DCTIL=$<TARGET_FILE:ctil> "${xspe_test_caches}"
    -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DRUNNER=${PROJECT_SOURCE_DIR}/tests/isel/hsarun.c)
add_test(NAME rdna_hsa
    COMMAND ${CMAKE_COMMAND} ${xspe_rocm_args} -DSMOKE=ON "-DINPUT=${XSPE_CORE};${XSPE_RDNA_GFX1030};${rdna_t}/hsasmoke.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rdna_hsa -P ${PROJECT_SOURCE_DIR}/tests/isel/rocmgpu.cmake)
add_test(NAME rdna_sem_gpu
    COMMAND ${CMAKE_COMMAND} ${xspe_rocm_args}
        "-DINPUT=${XSPE_CORE};${XSPE_RDNA_GFX1030};${rdna_t}/semgpu.lisp" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rdna_sem_gpu
        -P ${PROJECT_SOURCE_DIR}/tests/isel/rocmgpu.cmake)
# the opcodes with a 16-bit result, both halves of the register (halfgpu.lisp)
add_test(NAME rdna_half_gpu
    COMMAND ${CMAKE_COMMAND} ${xspe_rocm_args}
        "-DINPUT=${XSPE_CORE};${XSPE_RDNA_GFX1030};${rdna_t}/halfgpu.lisp" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rdna_half_gpu
        -P ${PROJECT_SOURCE_DIR}/tests/isel/rocmgpu.cmake)
set_tests_properties(rdna_hsa rdna_sem_gpu rdna_half_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE TIMEOUT 600)
# the code object writer (elf.lisp): a file's header, segments, symbols, descriptor and metadata read back, and
# a processor it refuses; with an llvm-readelf beside the compiler, its reading of the same file (the processor,
# both symbol tables, the metadata note)
xspe_eval_test(rdna_elf ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/elf.lisp)
xspe_eval_test(rdna_elf_refuse ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/elferr.lisp)
# the same writer lowered to C, as a kit runs it: each file's size and hash, and what it refuses (elflow.lisp)
xspe_lower_test(rdna_elf ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/elflow.lisp)
find_program(XSPE_LLVM_READELF NAMES llvm-readelf HINTS ${xspe_cc_dir})
add_test(NAME rdna_elf_llvm
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/rdna_elf_llvm.rsp -DREADELF=${XSPE_LLVM_READELF}
        "-DINPUT=${XSPE_CORE};${XSPE_RDNA_GFX1030};${rdna_t}/elf.lisp" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rdna_elf_llvm
        -P ${rdna_t}/elf.cmake)
set_tests_properties(rdna_elf_llvm PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: ")
# the Linux amdgpu DRM kernel interface (kmd.lisp, pm4.lisp; resolute amdgpu): reference-kernel trace,
# struct/ioctl layout verification against <drm/amdgpu_drm.h>, and C target for real hardware runs (deckrun.lisp)
xspe_eval_test(rdna_kmd ${XSPE_CORE} ${XSPE_RDNA_GFX1033} ${rdna_t}/kmd.lisp)
# Surgical PKT3_ACQUIRE_MEM (GL2_WB, GL2_DISCARD, GL2_RANGE=2, 64-bit VA/size) & WAIT_REG_MEM(GE) across GFX9-12
xspe_eval_test(rdna_pm4_inval_gfx9 ${XSPE_CORE} ${XSPE_RDNA_GFX90C} ${rdna_t}/pm4_inval.lisp)
xspe_eval_test(rdna_pm4_inval_gfx10 ${XSPE_CORE} ${XSPE_RDNA_GFX1030} ${rdna_t}/pm4_inval.lisp)
xspe_eval_test(rdna_pm4_inval_gfx11 ${XSPE_CORE} ${XSPE_RDNA_GFX1103} ${rdna_t}/pm4_inval.lisp)
xspe_eval_test(rdna_pm4_inval_gfx12 ${XSPE_CORE} ${XSPE_RDNA_GFX1201_COMPUTE} ${rdna_t}/pm4_inval.lisp)
# XSPE_RDNA_MODEL native auto-detection (cmake/costauto.cmake, src/isa/rdna/files.cmake)
add_test(NAME rdna_model_auto
    COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rdna_model_auto
        -P ${rdna_t}/modelauto.cmake)
# Samsung's Xclipse (src/isa/rdna/sgpu.lisp, model/xclipse*.lisp): sgpu against amdgpu on a model that is not an
# Xclipse; each Xclipse model with its table, on the reference kernel's :sgpu answers; the steps lowered with the
# amdgpu resolute on a host with no Xclipse (not where an amdgpu GPU is: /dev/kfd)
xspe_eval_test(rdna_sgpu ${XSPE_CORE} ${XSPE_RDNA_GFX1033} ${rdna_t}/sgpu.lisp)
foreach(m 920 940 950)
    set(XSPE_RDNA_XCLIPSE${m} ${rdna_src}/package.lisp ${rdna_src}/model/xclipse${m}.lisp ${rdna_src}/state.lisp
        ${rdna_src}/defrdna.lisp ${rdna_src}/gen/fmt-rdna3.lisp ${rdna_src}/formats.lisp ${rdna_src}/gen/rdna3.lisp
        ${rdna_src}/decode.lisp ${rdna_src}/encode.lisp ${rdna_src}/kmd.lisp ${rdna_src}/sgpu.lisp ${rdna_src}/pm4.lisp)
    xspe_eval_test(rdna_xclipse${m} ${XSPE_CORE} ${XSPE_RDNA_XCLIPSE${m}} ${rdna_t}/dectable.lisp ${rdna_t}/xclipse.lisp)
endforeach()
if(NOT EXISTS /dev/kfd)
    set(amdgpu_rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/amdgpu)
    xspe_lower_run(lower_sgpu_kmd sgpu_kmd NO_ECL ${XSPE_CORE} ${XSPE_RDNA_XCLIPSE920} ${rdna_t}/lowsgpu.lisp
        ${amdgpu_rt}/amdgpu.h ${amdgpu_rt}/amdgpu.c)
endif()
add_test(NAME rdna_kmd_layout
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/rdna_kmd_layout.rsp ${XSPE_CC_ARG}
        "-DINPUT=${XSPE_CORE};${XSPE_RDNA_GFX1033};${rdna_t}/kmdlayout.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rdna_kmd_layout -P ${rdna_t}/kmdlayout.cmake)
set_tests_properties(rdna_kmd_layout PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: ")
add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/rdna_deckrun.c
    COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/rdna_deckrun.c --prefix ${XSPE_PREFIX} -R unix,amdgpu
        ${XSPE_CORE} ${XSPE_RDNA_GFX1033} ${rdna_t}/deckrun.lisp
    DEPENDS ctil ${XSPE_RDNA_GFX1033} ${rdna_t}/deckrun.lisp
    COMMENT "the direct amdgpu DRM hardware test C for gfx1033")
add_custom_target(rdna_deckrun DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/rdna_deckrun.c)
# the same program for gfx1036: AMDGPU-OPEN keeps the render node of family 149 (the integrated GPU), whatever
# GPU renderD128 is
add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/rdna_igpurun.c
    COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/rdna_igpurun.c --prefix ${XSPE_PREFIX} -R unix,amdgpu
        ${XSPE_CORE} ${XSPE_RDNA_GFX1036} ${rdna_t}/deckrun.lisp
    DEPENDS ctil ${XSPE_RDNA_GFX1036} ${rdna_t}/deckrun.lisp
    COMMENT "the direct amdgpu DRM hardware test C for gfx1036")
add_custom_target(rdna_igpurun DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/rdna_igpurun.c)
# the amdgpu presenter's fill (src/present/amframe.lisp, XSPE_GPU=amdgpu) against the reference kernel: the node
# of the model's family, the fill kernel's words, a job's indirect buffer, the jobs of whole rows, the copy back
set(rdna_present ${XSPE_PRESENT_AMPKG} ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp
    ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp)
xspe_eval_test(rdna_fill ${XSPE_CORE} ${XSPE_RDNA_GFX1036} ${rdna_present} ${rdna_t}/fill.lisp)
set(rdna_rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute)
if(WIN32)
    set(rdna_plat_res win32)
    set(rdna_plat_src ${rdna_rt}/win32/win32.c)
    set(rdna_plat_inc ${rdna_rt}/common ${rdna_rt}/unix ${rdna_rt}/win32 ${rdna_rt}/amdgpu ${rdna_rt}/screen)
    set(rdna_plat_defs CTIL_PREFIX=${XSPE_PREFIX} CTIL_SDL3_NO_VULKAN)
    set(rdna_plat_libs pthread gdi32)
else()
    set(rdna_plat_res unix)
    set(rdna_plat_src ${rdna_rt}/unix/unix.c ${rdna_rt}/unix/media.c ${rdna_rt}/unix/oss.c)
    set(rdna_plat_inc ${rdna_rt}/common ${rdna_rt}/unix ${rdna_rt}/amdgpu ${rdna_rt}/screen)
    # screen.c reads the clock (clock_gettime): POSIX.1-2008 asked for, as -std=c99 gives none
    set(rdna_plat_defs CTIL_PREFIX=${XSPE_PREFIX} CTIL_SDL3_NO_VULKAN _POSIX_C_SOURCE=200809L)
    set(rdna_plat_libs m pthread)
endif()
if(WIN32)
    add_executable(amdgpu_wddm_test ${rdna_t}/amdgpu_wddm_test.c)
    target_include_directories(amdgpu_wddm_test PRIVATE ${rdna_rt}/amdgpu ${rdna_rt}/common ${rdna_rt}/unix)
    target_compile_options(amdgpu_wddm_test PRIVATE -std=c11 -O2 -Wall -Wextra -Werror)
    target_link_libraries(amdgpu_wddm_test PRIVATE gdi32)
    add_test(NAME amdgpu_wddm_test COMMAND amdgpu_wddm_test)
    set_tests_properties(amdgpu_wddm_test PROPERTIES TIMEOUT 30)
endif()
if(UNIX AND CMAKE_SYSTEM_NAME STREQUAL "Linux")
    # Concurrent threads on the amdgpu resolute's argument block, errno and map table (#4208).
    add_executable(amdgpu_threads ${rdna_t}/amdgpu_threads.c ${rdna_rt}/amdgpu/amdgpu.c)
    target_compile_definitions(amdgpu_threads PRIVATE CTIL_PREFIX=amdgput)
    target_include_directories(amdgpu_threads PRIVATE ${rdna_rt}/amdgpu ${rdna_rt}/unix ${rdna_rt}/common)
    target_link_libraries(amdgpu_threads PRIVATE Threads::Threads)
    if(CMAKE_C_COMPILER_ID MATCHES "Clang|GNU")
        target_compile_options(amdgpu_threads PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
    endif()
    add_test(NAME amdgpu_threads COMMAND amdgpu_threads)
    set_tests_properties(amdgpu_threads PROPERTIES TIMEOUT 60 PROCESSORS 6)
endif()
# the same on this machine's card, every pixel read back; skipped where it is of another model (filldev.lisp)
foreach(m GFX902 GFX1033 GFX1036)
    string(TOLOWER ${m} n)
    add_test(NAME rdna_fill_hw_${n}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/rdna_fill_hw_${n}.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
            -DRT=${rdna_rt} -DNAME=rdna_fill_hw "-DRES=amdgpu;screen" "-DINPUT=${XSPE_CORE};${XSPE_RDNA_${m}};${rdna_present};${rdna_t}/filldev.lisp"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rdna_fill_hw_${n} -P ${PROJECT_SOURCE_DIR}/tests/hostisa/gpu/hw.cmake)
    set_tests_properties(rdna_fill_hw_${n} PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endforeach()
# grv on RDNA 2 (src/isel/grvrdna.lisp): SAT-proved plans and fusions on gfx1036's forms (cmake/grvrdna.lisp)
set(rdna_grvplans ${CMAKE_CURRENT_BINARY_DIR}/grvrdnapl.lisp)
set(rdna_grvplans_in ${XSPE_CORE} ${XSPE_RDNA_GFX1036} ${XSPE_ISEL_CORE}
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/rdna.lisp
    ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp)
list(TRANSFORM rdna_grvplans_in REPLACE "/fmodelexact\\.lisp$" "/fmodelunsafe.lisp")
add_custom_command(OUTPUT ${rdna_grvplans}
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${rdna_grvplans_in}"
        -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvrdna.lisp -DOUT=${rdna_grvplans}
        -DWORKERS=${XSPE_CTIL_WORKERS}
        -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    DEPENDS ctil ${rdna_grvplans_in} ${PROJECT_SOURCE_DIR}/cmake/grvrdna.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    COMMENT "isel: grv's plans on gfx1036 RDNA"
    VERBATIM)
add_custom_target(rdna_grvplans ALL DEPENDS ${rdna_grvplans})
set(rdna_grv_base ${XSPE_CORE} ${XSPE_RDNA_GFX1036} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${rdna_grvplans}
    ${XSPE_PRESENT_AMPKG} ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/tests/grv/kernels.lisp)
xspe_eval_test(isel_grvrdna ${rdna_grv_base} ${rdna_t}/grvk.lisp)
xspe_eval_test(rdna_grvtheta ${rdna_grv_base} ${rdna_t}/grvtheta.lisp)
# tests/grv/kernels.lisp's 15 float kernels on rdnaexec against GRV-FOLD; fdiv (v_rcp_f32, v_mul_f32) to its stated bound
xspe_eval_test(rdna_grvfk ${rdna_grv_base} ${rdna_t}/grvfk.lisp)
xspe_lower_test(grvrdna ${rdna_grv_base} ${rdna_t}/grvlow.lisp)
set(rdna_grv_gs ${XSPE_CORE} ${XSPE_GS} ${XSPE_RDNA_GFX1036}
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${rdna_grvplans}
    ${PROJECT_SOURCE_DIR}/src/present/swpkg.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/guest-gs.lisp)
add_test(NAME isel_grvrdna_llvm
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvrdna_llvm.rsp -DLLVM_MC=${XSPE_LLVM_MC} -DMCPU=gfx1036
        "-DINPUT=${rdna_grv_gs};${PROJECT_SOURCE_DIR}/tests/grv/kernels.lisp;${rdna_t}/grvllvm.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_grvrdna_llvm
        -P ${rdna_t}/grvllvm.cmake)
set_tests_properties(isel_grvrdna_llvm PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: ")
# All 9 PS2 GS shaders (guest-gs.lisp -> sxgrv.lisp -> grvrdna.lisp) executed on rdnaexec.lisp against CPU GS
xspe_eval_test(grvrdna_exec ${rdna_grv_gs} ${rdna_t}/grvgs.lisp)
# Step 5: amdgpu compute rasterizer (src/present/amraster.lisp) against reference kernel + PM4 IB execution on rdnaexec.lisp
set(rdna_am_raster ${XSPE_CORE} ${XSPE_RDNA_GFX1036} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${rdna_grvplans}
    ${PROJECT_SOURCE_DIR}/src/core/gfx/bufplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
    ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp ${PROJECT_SOURCE_DIR}/src/present/amraster.lisp)
xspe_eval_test(am_raster_inval ${rdna_am_raster} ${rdna_t}/am_inval.lisp)
xspe_eval_test(am_raster_trace ${rdna_am_raster} ${rdna_t}/amraster.lisp)
# C99 lowering check of amframe.lisp + amraster.lisp + grvrdna.lisp (compiles with amdgpu + screen resolutes)
add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/am_raster_dev.c
    COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/am_raster_dev.c --prefix ${XSPE_PREFIX} -R ${rdna_plat_res},amdgpu,screen
        ${rdna_am_raster} ${rdna_t}/amrasterlow.lisp
    DEPENDS ctil ${rdna_am_raster} ${rdna_t}/amrasterlow.lisp
    COMMENT "the amdgpu rasterizer's lowered C99")
add_executable(am_raster_dev EXCLUDE_FROM_ALL ${CMAKE_CURRENT_BINARY_DIR}/am_raster_dev.c
    ${rdna_plat_src} ${rdna_rt}/amdgpu/amdgpu.c ${rdna_rt}/screen/screen.c)
target_include_directories(am_raster_dev PRIVATE ${rdna_plat_inc})
target_compile_definitions(am_raster_dev PRIVATE ${rdna_plat_defs})
target_compile_options(am_raster_dev PRIVATE -w)
target_link_libraries(am_raster_dev PRIVATE ${rdna_plat_libs})
# the same on this machine's card, against the processor's sums; skipped where it is of another model (rasterdev.lisp). The
# plans are gfx1036's, whose instructions gfx1033 has
foreach(m GFX1033 GFX1036)
    string(TOLOWER ${m} n)
    string(REPLACE "${XSPE_RDNA_GFX1036}" "${XSPE_RDNA_${m}}" rdna_am_raster_m "${rdna_am_raster}")
    add_test(NAME amdgpu_raster_hw_${n}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/amdgpu_raster_hw_${n}.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
            -DRT=${rdna_rt} -DNAME=amdgpu_raster_hw "-DRES=amdgpu;screen" "-DINPUT=${rdna_am_raster_m};${rdna_t}/rasterdev.lisp"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/amdgpu_raster_hw_${n} -P ${PROJECT_SOURCE_DIR}/tests/hostisa/gpu/hw.cmake)
    set_tests_properties(amdgpu_raster_hw_${n} PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endforeach()
# RDNA 3 (gfx1103, family 148) compute PM4, KMD, built-in fill/copy/rect-copy kernels, and grvrdna
set(rdna_gfx11_base ${XSPE_CORE} ${XSPE_RDNA_GFX1103_COMPUTE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${rdna_grvplans}
    ${PROJECT_SOURCE_DIR}/src/core/gfx/bufplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
    ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp ${PROJECT_SOURCE_DIR}/src/present/amraster.lisp
    ${PROJECT_SOURCE_DIR}/tests/grv/kernels.lisp)
xspe_eval_test(rdna_gfx11 ${rdna_gfx11_base} ${rdna_t}/gfx11.lisp)
# Step 8: RDNA 4 (gfx1201, family 152) compute PM4, KMD, built-in fill/copy/rect-copy kernels, grvrdna, and llvm-mc -mcpu=gfx1201
set(rdna_gfx12_base ${XSPE_CORE} ${XSPE_RDNA_GFX1201_COMPUTE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${rdna_grvplans}
    ${PROJECT_SOURCE_DIR}/src/core/gfx/bufplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
    ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp ${PROJECT_SOURCE_DIR}/src/present/amraster.lisp
    ${PROJECT_SOURCE_DIR}/tests/grv/kernels.lisp)
xspe_eval_test(rdna_gfx12 ${rdna_gfx12_base} ${rdna_t}/gfx12.lisp)
xspe_lower_test(grvrdna_gfx1201 ${XSPE_CORE} ${XSPE_RDNA_GFX1201_COMPUTE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${rdna_grvplans}
    ${XSPE_PRESENT_AMPKG} ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/tests/grv/kernels.lisp ${rdna_t}/grvlow.lisp)
set(rdna_gfx12_gs ${XSPE_CORE} ${XSPE_GS} ${XSPE_RDNA_GFX1201_COMPUTE}
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${rdna_grvplans}
    ${PROJECT_SOURCE_DIR}/src/core/gfx/bufplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
    ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp ${PROJECT_SOURCE_DIR}/src/present/amraster.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/guest-gs.lisp ${PROJECT_SOURCE_DIR}/tests/grv/kernels.lisp)
add_test(NAME isel_grvrdna_llvm_gfx1201
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvrdna_llvm_gfx1201.rsp -DLLVM_MC=${xspe_mc12} -DMCPU=gfx1201
        "-DINPUT=${rdna_gfx12_gs};${rdna_t}/grvllvm12.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_grvrdna_llvm_gfx1201
        -P ${rdna_t}/grvllvm.cmake)
set_tests_properties(isel_grvrdna_llvm_gfx1201 PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: ")
# GCN 5.1 / Vega (gfx90c, wave64): grvrdna, built-in fill/copy/rect-copy kernels, C99 lowering, and llvm-mc -mcpu=gfx90c
set(rdna_gfx9_base ${XSPE_CORE} ${XSPE_RDNA_GFX90C} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${rdna_grvplans}
    ${PROJECT_SOURCE_DIR}/src/core/gfx/bufplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
    ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp ${PROJECT_SOURCE_DIR}/src/present/amraster.lisp
    ${PROJECT_SOURCE_DIR}/tests/grv/kernels.lisp)
xspe_eval_test(rdna_gfx9_grv ${rdna_gfx9_base} ${rdna_t}/grv9.lisp)
xspe_lower_test(grvrdna_gfx90c ${XSPE_CORE} ${XSPE_RDNA_GFX90C} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${rdna_grvplans}
    ${XSPE_PRESENT_AMPKG} ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/tests/grv/kernels.lisp ${rdna_t}/grvlow.lisp)
set(rdna_gfx9_gs ${XSPE_CORE} ${XSPE_GS} ${XSPE_RDNA_GFX90C}
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${rdna_grvplans}
    ${PROJECT_SOURCE_DIR}/src/core/gfx/bufplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/gputrack.lisp ${XSPE_PRESENT_AMPKG}
    ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp ${PROJECT_SOURCE_DIR}/src/present/amraster.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/guest-gs.lisp ${PROJECT_SOURCE_DIR}/tests/grv/kernels.lisp)
add_test(NAME isel_grvrdna_llvm_gfx90c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvrdna_llvm_gfx90c.rsp -DLLVM_MC=${XSPE_LLVM_MC} -DMCPU=gfx90c
        "-DINPUT=${rdna_gfx9_gs};${rdna_t}/grvllvm9.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_grvrdna_llvm_gfx90c
        -P ${rdna_t}/grvllvm.cmake)
set_tests_properties(isel_grvrdna_llvm_gfx90c PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: ")
