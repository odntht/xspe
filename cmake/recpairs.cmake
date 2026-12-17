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
include(${CMAKE_CURRENT_LIST_DIR}/pairplans.cmake)

set(XSPE_REC_PAIR_MODELS_mipsx86 vr4300 r5900 r3000a allegrex)
set(XSPE_REC_PAIR_MODELS_mipsi386 vr4300 r3000a)
set(XSPE_REC_PAIR_MODELS_m68kx86 m68000)
function(xspe_rec_pairs out recdir host cpu)
    set(pairs)
    foreach(guest ${ARGN})
        if(EXISTS ${recdir}/${guest}${host}m.lisp
                OR (EXISTS ${recdir}/guest.lisp
                    AND (EXISTS ${recdir}/../isel/${guest}${host}.lisp
                         OR DEFINED XSPE_AUTO_PAIR_${guest}${host})))
            if(NOT DEFINED XSPE_REC_PAIR_MODELS_${guest}${host} OR cpu IN_LIST XSPE_REC_PAIR_MODELS_${guest}${host})
                list(APPEND pairs ${guest}${host})
            endif()
        endif()
    endforeach()
    set(${out} ${pairs} PARENT_SCOPE)
endfunction()

# Secondary ISA models of a machine whose recompiler glue runs alongside its CPU (the N64's RSP on x86-64:
# src/rec/n64x86.lisp, src/isel/mipsx86.lisp's "rspx86"): finds each auto pair declared in a guest's isel file
# when the machine's host glue exists, and records its guest ISA in XSPE_REC_MODEL_GUEST_<pair>.
function(xspe_rec_model_pairs out recdir iseldir machine host guests)
    set(pairs)
    if(EXISTS ${recdir}/${machine}${host}.lisp)
        foreach(model ${ARGN})
            foreach(guest ${guests})
                if(EXISTS ${iseldir}/${guest}${host}.lisp)
                    file(STRINGS ${iseldir}/${guest}${host}.lisp _decl
                         REGEX "^\\(define-auto-pair \"${model}${host}\"")
                    if(_decl)
                        list(APPEND pairs ${model}${host})
                        set(XSPE_REC_MODEL_GUEST_${model}${host} ${guest} PARENT_SCOPE)
                    endif()
                endif()
            endforeach()
        endforeach()
    endif()
    set(${out} ${pairs} PARENT_SCOPE)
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
    set(_path "${gen_dir}/${guest}${host}m.lisp")
    xspe_rec_write_if_changed("${_path}" "(in-package :rec)\n(define-auto-regmap :${guest} :${host})\n")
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
