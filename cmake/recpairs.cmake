# SPDX-License-Identifier: GPL-3.0-or-later
# The recompiler pairs of a machine onto a CPU host (cmake/switch.cmake, docs/rec.md): of the guests its
# machine.cmake names in XSPE_MACHINE_REC, each one whose register map onto the host is in src/rec
# (<guest><host>m.lisp, its DEFINE-REGMAP: what declares the pair to the recompiler, and the file src/rec/files.cmake
# always loads for it) is a pair, <guest><host>. The pair's glue may be its own file (<guest><host>.lisp) or the
# guest's for every host (mips.lisp): neither says whether the pair is there.
#   xspe_rec_pairs(OUT RECDIR HOST CPU GUEST...)  OUT: the pairs, in the guests' order; CPU: the machine's
#   XSPE_MACHINE_CPU (empty when it names none)
# A guest ISA with models runs the machine's CPU model in its glue (MIPS: src/rec/mips.lisp), and a register map
# holds the registers of the models it names: XSPE_REC_PAIR_MODELS_<pair> below, which the map refuses any other
# model with. A machine whose CPU is not among them has no such pair.
# The test cmake_rec_pairs (tests/cmake/rec_pairs.cmake) runs it on every machine that names XSPE_MACHINE_REC.
include_guard(GLOBAL)
include(${CMAKE_CURRENT_LIST_DIR}/pairplans.cmake)

set(XSPE_REC_PAIR_MODELS_mipsx86 vr4300 r5900 r3000a allegrex)
set(XSPE_REC_PAIR_MODELS_mipsi386 vr4300 r3000a)
set(XSPE_REC_PAIR_MODELS_mipsa64 vr4300)
set(XSPE_REC_PAIR_MODELS_mipsppc vr4300 r5900 r3000a)
set(XSPE_REC_PAIR_MODELS_m68kx86 m68000)
set(XSPE_REC_AUTO_REGMAP_a32x86
    ":key :a32 :pins ((:vec-scratch (xmm0) \"the AArch32 bring-up's one vector temporary\") (:vec-alias (xmm1 xmm2 xmm3 xmm4 xmm5 xmm6 xmm7 xmm8 xmm9 xmm10 xmm11 xmm12 xmm13 xmm14 xmm15) \"the AArch32 bring-up's vector aliases\")) :keys ((:gpr-bits 32) (:pc-bits 32) (:slot-shift 1))")
# the direct guest stack (:stack-host) has no PowerPC form yet: its accesses take the generic way
set(XSPE_REC_AUTO_REGMAP_mipsppc ":stack-host nil")
set(XSPE_REC_AUTO_REGMAP_a32ppc ":key :a32 :keys ((:gpr-bits 32) (:pc-bits 32) (:slot-shift 1))")
set(XSPE_REC_MACHINE_REGMAP_n64x86 "rsp :key :rsp")
set(XSPE_REC_MACHINE_REGMAP_n64a64 "rsp :key :rsp")
set(XSPE_REC_MACHINE_REGMAP_n64ppc "rsp :key :rsp :stack-host nil")
# VU1 (src/rec/vu.lisp): its VI in the derived GPR aliases but r12, which holds a block's first cycle
# (rec-sched-frame-begin), the callee-saved first (a call keeps them; the hottest VI takes the first); its VF
# in vector aliases (:vec-files), as ACC, a 128-bit state slot, is
set(XSPE_REC_MACHINE_REGMAP_ps2x86
    "vu :key :vu1 :pins ((:gpr-alias (r13 r14 r15 r11) \"r12 holds a VU1 block's first cycle (rec-sched-frame-begin)\")) :keys ((:pc-bits 32) (:vec-files vf))")
function(xspe_rec_pairs out recdir host cpu)
    set(pairs)
    foreach(guest ${ARGN})
        if(EXISTS ${recdir}/${guest}${host}m.lisp
                OR EXISTS ${recdir}/${guest}${host}.lisp
                OR (EXISTS ${recdir}/guest.lisp
                    AND (EXISTS ${recdir}/../isel/${guest}${host}.lisp
                         OR DEFINED XSPE_AUTO_PAIR_${guest}${host}
                         OR (EXISTS ${recdir}/../isel/guest-${guest}.lisp
                             AND DEFINED XSPE_REC_PAIR_MODELS_${guest}${host}))))
            if(NOT DEFINED XSPE_REC_PAIR_MODELS_${guest}${host} OR cpu IN_LIST XSPE_REC_PAIR_MODELS_${guest}${host})
                list(APPEND pairs ${guest}${host})
            endif()
        endif()
    endforeach()
    set(${out} ${pairs} PARENT_SCOPE)
endfunction()

# xspe_rec_spu_default(OUT PLATFORM INTERP GLUE)  whether a kit's recompiler also writes a guest's code for one of the
# Cell's SPUs, when nobody says (the switch rec-spu, cmake/switch.cmake): ON where the kit runs beside SPUs of its own (LV2),
# recompiles, and its machine names the guest's glue there (XSPE_MACHINE_REC_SPU, src/rec/<glue>.lisp)
function(xspe_rec_spu_default out platform interp glue)
    if(platform STREQUAL "lv2" AND NOT interp AND NOT glue STREQUAL "")
        set(${out} ON PARENT_SCOPE)
    else()
        set(${out} OFF PARENT_SCOPE)
    endif()
endfunction()

function(xspe_rec_write_if_changed path content)
    set(_existing "")
    if(EXISTS "${path}")
        file(READ "${path}" _existing)
    endif()
    if(NOT _existing STREQUAL "${content}")
        get_filename_component(_dir "${path}" DIRECTORY)
        file(MAKE_DIRECTORY "${_dir}")
        file(WRITE "${path}" "${content}")
    endif()
endfunction()

function(xspe_rec_auto_regmap out gen_dir guest host)
    set(_extra "")
    if(DEFINED XSPE_REC_AUTO_REGMAP_${guest}${host})
        set(_extra " ${XSPE_REC_AUTO_REGMAP_${guest}${host}}")
    endif()
    set(_path "${gen_dir}/${guest}${host}m.lisp")
    xspe_rec_write_if_changed("${_path}" "(in-package :rec)\n(define-auto-regmap :${guest} :${host}${_extra})\n")
    set(_list "${${out}}")
    list(APPEND _list "${_path}")
    set(${out} "${_list}" PARENT_SCOPE)
endfunction()

function(xspe_rec_machine_auto_regmap out gen_dir machine host)
    if(NOT DEFINED XSPE_REC_MACHINE_REGMAP_${machine}${host})
        message(FATAL_ERROR "xspe_rec_machine_auto_regmap: unknown machine regmap ${machine}${host}")
    endif()
    set(_spec "${XSPE_REC_MACHINE_REGMAP_${machine}${host}}")
    string(REGEX MATCH "^([^ ]+)(.*)$" _ "${_spec}")
    set(_guest "${CMAKE_MATCH_1}")
    set(_extra "${CMAKE_MATCH_2}")
    set(_path "${gen_dir}/${machine}${host}m.lisp")
    xspe_rec_write_if_changed("${_path}" "(in-package :rec)\n(define-auto-regmap :${_guest} :${host}${_extra})\n")
    set(_list "${${out}}")
    list(APPEND _list "${_path}")
    set(${out} "${_list}" PARENT_SCOPE)
endfunction()

function(xspe_rec_auto_guest out gen_dir guest host)
    set(_path "${gen_dir}/${guest}${host}.lisp")
    xspe_rec_write_if_changed("${_path}" "(in-package :rec)\n(define-rec-auto-guest :${guest} :${host})\n")
    set(_list "${${out}}")
    list(APPEND _list "${_path}")
    set(${out} "${_list}" PARENT_SCOPE)
endfunction()
