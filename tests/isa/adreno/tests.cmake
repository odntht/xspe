# SPDX-License-Identifier: GPL-3.0-or-later
# Adreno (src/isa/adreno): the tables, ir3's decoder and encoder, the packet headers, on the a610 model (a6xx)
# and on the a830 (a8xx), whatever XSPE_ADRENO_MODEL the build loads. In REGEN mode (Mesa's tarball fetched):
# the committed gen/ against a fresh run of its generator, and everything judged by Mesa's own reference decodes of
# real command streams and its a6xx format table; with XSPE_MESA_IR3_DISASM, by its ir3-disasm on a word of
# every instruction too; with XSPE_MESA_NIR_BUILD, ir3's ALU semantics by NIR's constant folding.
set(adreno_t ${CMAKE_CURRENT_LIST_DIR})
set(adreno_src ${PROJECT_SOURCE_DIR}/src/isa/adreno)
foreach(m a610 a830)
    string(TOUPPER ${m} M)
    set(XSPE_ADRENO_${M} ${adreno_src}/package.lisp ${adreno_src}/model/${m}.lisp ${adreno_src}/defregs.lisp
        ${adreno_src}/gen/regs.lisp ${adreno_src}/defir3.lisp ${adreno_src}/gen/ir3.lisp ${adreno_src}/pm4.lisp
        ${adreno_src}/ir3.lisp ${adreno_src}/alu.lisp ${adreno_src}/ir3sem.lisp ${adreno_src}/format.lisp ${adreno_src}/ubwc.lisp ${adreno_src}/cost.lisp ${adreno_src}/host.lisp
        ${adreno_src}/kmd.lisp ${adreno_src}/wait.lisp ${adreno_src}/present.lisp ${adreno_src}/compute.lisp
        ${adreno_src}/draw.lisp ${adreno_src}/tex.lisp)
    xspe_eval_test(adreno_tables_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/tables.lisp)
    xspe_eval_test(adreno_ir3_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/ir3.lisp)
    xspe_eval_test(adreno_host_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${XSPE_ISEL_CORE} ${XSPE_ISEL_ADRENO}
        ${adreno_t}/host.lisp)
    xspe_eval_test(adreno_kmd_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/kmd.lisp)
    xspe_eval_test(adreno_formats_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/formats.lisp)
    # the UBWC layout against Mesa's fd6 cases and gralloc's buffers on the POCO F8 Pro
    xspe_eval_test(adreno_ubwc_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/ubwc.lisp)
endforeach()
# hardware-calibrated Adreno GPU cost models (SM6115 a610 and SM8750 a830, Amberlith soccost)
xspe_eval_test(adreno_cost ${XSPE_CORE} ${XSPE_ADRENO_A610} ${adreno_t}/cost.lisp)
foreach(m a610 a830)
    string(TOUPPER ${m} M)
    # the present's frame on the command-ISA solver (docs/hostisa.md): the model's measured KGSL calls, android_sc's show,
    # the threads and waits of Android's platform table (measured on the F8)
    xspe_eval_test(adreno_hostisa_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
        ${XSPE_ISEL_GRV} ${XSPE_ISEL_HOSTISA} ${PROJECT_SOURCE_DIR}/src/hostisa/cpu.lisp ${PROJECT_SOURCE_DIR}/src/hostisa/platform/android.lisp
        ${PROJECT_SOURCE_DIR}/src/hostisa/gpu/adreno.lisp ${PROJECT_SOURCE_DIR}/src/hostisa/window/android_sc.lisp
        ${PROJECT_SOURCE_DIR}/tests/hostisa/adreno.lisp)
    # the raw present writer's stream against turnip's own on the a830 (its capture), word for word; the a610 refused
    xspe_eval_test(adreno_present_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/present.lisp)
    # ir3's ALU semantics: what is described, values arithmetic fixes, Mesa's two ways of writing an operation
    xspe_eval_test(adreno_alu_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/alumap.lisp ${adreno_t}/alu.lisp)
    # the ISA's ALU and mov instructions (DEFINSN) on encoded words, against values worked out in Python (insnvec.py)
    xspe_eval_test(adreno_insn_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/insnvec.lisp ${adreno_t}/insn.lisp)
    # ir3's non-ALU semantics (cat0/1/2-interp/3-wmm/5/6/7) and ir3exec execution of assembled words
    xspe_eval_test(adreno_ir3sem_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_src}/ir3exec.lisp ${adreno_t}/ir3sem.lisp)
endforeach()
# what the lookups refuse, each with the value given and what the chip has (a610); a source's modifier and a
# conversion's type that alu.lisp has none for, a semantics at a width the encoding has not
foreach(r field enum chip fit mod cov width)
    xspe_eval_test(adreno_refuse_${r} ${XSPE_CORE} ${XSPE_ADRENO_A610} ${adreno_t}/refuse-${r}.lisp)
endforeach()
xspe_eval_test(adreno_refuse_plan ${XSPE_CORE} ${XSPE_ADRENO_A610} ${XSPE_ISEL_CORE} ${XSPE_ISEL_ADRENO}
    ${adreno_t}/refuse-plan.lisp)
# a place whose element the registers' values choose (a binding's rate): every register that could write it named
xspe_eval_test(adreno_refuse_rate ${XSPE_CORE} ${XSPE_ADRENO_A610} ${XSPE_ISEL_CORE} ${XSPE_ISEL_ADRENO}
    ${adreno_t}/refuse-rate.lisp)
# the judge of the device runs' quotients (rcpbound.lisp): a reciprocal within its bound taken, no other
xspe_eval_test(adreno_rcpjudge ${XSPE_CORE} ${XSPE_ADRENO_A610} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/present/a8pkg.lisp ${adreno_t}/rcpbound.lisp ${adreno_t}/rcpjudge.lisp)
# the decoder and the headers lowered to C
xspe_lower_test(adreno ${XSPE_CORE} ${XSPE_ADRENO_A610} ${adreno_t}/lower.lisp)
# the kernel's steps lowered with the adreno resolute, on this host (no Adreno): the refusals (Linux only: elsewhere
# every open says ENOSYS)
if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    set(adreno_rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/adreno)
    xspe_lower_run(lower_adreno_kmd adreno_kmd NO_ECL ${XSPE_CORE} ${XSPE_ADRENO_A610} ${adreno_t}/lowerkmd.lisp
        ${adreno_rt}/adreno.h ${adreno_rt}/adreno.c)
endif()
# the device run's program as C (not built: src/isa/adreno/README.md, "Running on a device", compiles it for a phone)
foreach(m a610 a830)
    string(TOUPPER ${m} M)
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/adreno_devrun_${m}.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/adreno_devrun_${m}.c --prefix ${XSPE_PREFIX} -R unix,adreno ${XSPE_CORE}
            ${XSPE_ADRENO_${M}} ${adreno_t}/devrun.lisp
        DEPENDS ctil ${XSPE_ADRENO_${M}} ${adreno_t}/devrun.lisp
        COMMENT "the Adreno device run's C for the ${m} model")
    add_custom_target(adreno_devrun_${m} DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/adreno_devrun_${m}.c)
    # the raw present writer's device run (presentrun.lisp, with ahbcheck.c on the phone)
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/adreno_presentrun_${m}.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/adreno_presentrun_${m}.c --prefix ${XSPE_PREFIX} -R unix,adreno
            ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/devargs.lisp ${adreno_t}/presentrun.lisp
        DEPENDS ctil ${XSPE_ADRENO_${M}} ${adreno_t}/devargs.lisp ${adreno_t}/presentrun.lisp
        COMMENT "the raw present writer's device run's C for the ${m} model")
    add_custom_target(adreno_presentrun_${m} DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/adreno_presentrun_${m}.c)
    # the raw compute dispatch against turnip's on the a830 (its capture): the CS registers, the descriptor, the
    # instructions both programs share; the a610 refused
    xspe_eval_test(adreno_compute_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/csprog.lisp ${adreno_t}/compute.lisp)
    # the dispatch on a device: our own ir3 program through KGSL (not a ctest: README.md, "The raw compute dispatch")
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/adreno_computerun_${m}.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/adreno_computerun_${m}.c --prefix ${XSPE_PREFIX} -R unix,adreno
            ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/devargs.lisp ${adreno_t}/csprog.lisp ${adreno_t}/computerun.lisp
        DEPENDS ctil ${XSPE_ADRENO_${M}} ${adreno_t}/devargs.lisp ${adreno_t}/csprog.lisp ${adreno_t}/computerun.lisp
        COMMENT "the raw compute dispatch's device run's C for the ${m} model")
    add_custom_target(adreno_computerun_${m} DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/adreno_computerun_${m}.c)
    # the raw draw (draw.lisp) against turnip's own (its capture's 282 or 236 registers), and its bary.f
    xspe_eval_test(adreno_draw_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/csprog.lisp ${adreno_t}/drawprog.lisp
        ${adreno_t}/tudraw-${m}.lisp ${adreno_t}/draw.lisp)
    # a texture's and a sampler's descriptors (tex.lisp), read back field by field
    xspe_eval_test(adreno_tex_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/tex.lisp)
    # the raw draw (draw.lisp): a target-wide quad through KGSL, our programs (drawprog.lisp), every pixel checked
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/adreno_drawrun_${m}.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/adreno_drawrun_${m}.c --prefix ${XSPE_PREFIX} -R unix,adreno
            ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/devargs.lisp ${adreno_t}/csprog.lisp ${adreno_t}/drawprog.lisp
            ${adreno_t}/drawrun.lisp
        DEPENDS ctil ${XSPE_ADRENO_${M}} ${adreno_t}/devargs.lisp ${adreno_t}/csprog.lisp ${adreno_t}/drawprog.lisp
            ${adreno_t}/drawrun.lisp
        COMMENT "the raw draw's device run's C for the ${m} model")
    add_custom_target(adreno_drawrun_${m} DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/adreno_drawrun_${m}.c)
    # the depth buffer and blending (draw.lisp's ZB): four quads chained, every pixel checked
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/adreno_drawzrun_${m}.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/adreno_drawzrun_${m}.c --prefix ${XSPE_PREFIX} -R unix,adreno
            ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/devargs.lisp ${adreno_t}/csprog.lisp ${adreno_t}/drawprog.lisp
            ${adreno_t}/drawzrun.lisp
        DEPENDS ctil ${XSPE_ADRENO_${M}} ${adreno_t}/devargs.lisp ${adreno_t}/csprog.lisp ${adreno_t}/drawprog.lisp
            ${adreno_t}/drawzrun.lisp
        COMMENT "the depth and blending device run's C for the ${m} model")
    add_custom_target(adreno_drawzrun_${m} DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/adreno_drawzrun_${m}.c)
    # grv on the Adreno (src/isel/grvadreno.lisp): its plans on the model's ir3 forms (src/isel/grvrules.lisp, proved
    # by SAT), written once a build as a kit's would be; the shared kernels (tests/grv/kernels.lisp) through it, run
    # on the guest Adreno (src/isa/adreno/ir3exec.lisp); and on a device (adreno_grvkdev_${m}: README.md)
    set(adreno_grvplans_${m} ${CMAKE_CURRENT_BINARY_DIR}/grvadrenopl_${m}.lisp)
    set(adreno_grvplans_in_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/ir3.lisp ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp)
    # the GPU's plans under the unsafe float model, as the kit's (cmake/kit.cmake)
    list(TRANSFORM adreno_grvplans_in_${m} REPLACE "/fmodelexact\\.lisp$" "/fmodelunsafe.lisp")
    add_custom_command(OUTPUT ${adreno_grvplans_${m}}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${adreno_grvplans_in_${m}}"
            -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvadreno.lisp -DOUT=${adreno_grvplans_${m}}
            -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        DEPENDS ctil ${adreno_grvplans_in_${m}} ${PROJECT_SOURCE_DIR}/cmake/grvadreno.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        COMMENT "isel: grv's plans on the ${m}'s ir3"
        VERBATIM)
    add_custom_target(adreno_grvplans_${m} ALL DEPENDS ${adreno_grvplans_${m}})
    set(adreno_grv_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp ${adreno_grvplans_${m}}
        ${PROJECT_SOURCE_DIR}/src/present/a8pkg.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
        ${PROJECT_SOURCE_DIR}/tests/grv/kernels.lisp)
    # they read the plans adreno_grvplans_${m} writes: tools/ci/run-tests.py builds what a selected test reads
    xspe_eval_test(adreno_grv_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_src}/ir3exec.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp ${adreno_grvplans_${m}} ${PROJECT_SOURCE_DIR}/src/present/a8pkg.lisp
        ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/tests/grv/kernels.lisp ${adreno_t}/grvk.lisp)
    xspe_eval_test(adreno_grvtheta_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_src}/ir3exec.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp ${adreno_grvplans_${m}} ${PROJECT_SOURCE_DIR}/src/present/a8pkg.lisp
        ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/tests/grv/kernels.lisp ${adreno_t}/grvtheta.lisp)
    # the float kernels, judged by the flushed meaning (fkref.lisp)
    xspe_eval_test(adreno_grvfk_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_src}/ir3exec.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp ${adreno_grvplans_${m}} ${PROJECT_SOURCE_DIR}/src/present/a8pkg.lisp
        ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/tests/grv/kernels.lisp ${adreno_t}/rcpbound.lisp ${adreno_t}/fkref.lisp
        ${adreno_t}/grvfk.lisp)
    # the fragment stage (grvadreno-compile-fs): graphics graphs on the guest's quads against grvrun.lisp
    xspe_eval_test(adreno_grvfs_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_src}/ir3exec.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp
        ${adreno_grvplans_${m}} ${PROJECT_SOURCE_DIR}/src/present/a8pkg.lisp ${adreno_t}/fsgraphs.lisp
        ${adreno_t}/grvfs.lisp)
    # the vertex stage (grvadreno-compile-vs): graphs on the guest's lanes against grvrun.lisp, their inputs in registers
    xspe_eval_test(adreno_grvvs_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_src}/ir3exec.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp
        ${adreno_grvplans_${m}} ${PROJECT_SOURCE_DIR}/src/present/a8pkg.lisp ${adreno_t}/vsgraphs.lisp ${adreno_t}/grvvs.lisp)
    # newly unlocked grv ops (f2i/f2u/i2f/u2f/fpow/fsub/clz/unorm8/atomic-and/or), cbank folding, 4-MRT, sync
    xspe_eval_test(adreno_grvops_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_src}/ir3exec.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp
        ${adreno_grvplans_${m}} ${PROJECT_SOURCE_DIR}/src/present/a8pkg.lisp ${adreno_t}/grvops.lisp)
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/adreno_grvkdev_${m}.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/adreno_grvkdev_${m}.c --prefix ${XSPE_PREFIX} -R unix,adreno
            ${adreno_grv_${m}} ${adreno_t}/rcpbound.lisp ${adreno_t}/fkref.lisp ${adreno_t}/grvkdev.lisp
        DEPENDS ctil ${adreno_grv_${m}} ${adreno_t}/rcpbound.lisp ${adreno_t}/fkref.lisp ${adreno_t}/grvkdev.lisp
        COMMENT "the grv kernels' device run's C for the ${m} model")
    add_custom_target(adreno_grvkdev_${m} DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/adreno_grvkdev_${m}.c)
    # the fragment stage's graphs (fsgraphs.lisp) drawn on a device, every pixel against grvrun.lisp (README.md)
    set(adreno_grvfsdev_in_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp ${adreno_grvplans_${m}} ${PROJECT_SOURCE_DIR}/src/present/a8pkg.lisp
        ${adreno_t}/csprog.lisp ${adreno_t}/drawprog.lisp ${adreno_t}/fsgraphs.lisp ${adreno_t}/rcpbound.lisp
        ${adreno_t}/grvfsdev.lisp)
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/adreno_grvfsdev_${m}.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/adreno_grvfsdev_${m}.c --prefix ${XSPE_PREFIX} -R unix,adreno
            ${adreno_grvfsdev_in_${m}}
        DEPENDS ctil ${adreno_grvfsdev_in_${m}}
        COMMENT "the fragment stage's device run's C for the ${m} model")
    add_custom_target(adreno_grvfsdev_${m} DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/adreno_grvfsdev_${m}.c)
    # the vertex stage's (vsgraphs.lisp): drawn with their vertices ready made and by the chip, the pictures compared
    set(adreno_grvvsdev_in_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp ${adreno_grvplans_${m}} ${PROJECT_SOURCE_DIR}/src/present/a8pkg.lisp
        ${adreno_t}/csprog.lisp ${adreno_t}/drawprog.lisp ${adreno_t}/vsgraphs.lisp ${adreno_t}/grvvsdev.lisp)
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/adreno_grvvsdev_${m}.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/adreno_grvvsdev_${m}.c --prefix ${XSPE_PREFIX} -R unix,adreno
            ${adreno_grvvsdev_in_${m}}
        DEPENDS ctil ${adreno_grvvsdev_in_${m}}
        COMMENT "the vertex stage's device run's C for the ${m} model")
    add_custom_target(adreno_grvvsdev_${m} DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/adreno_grvvsdev_${m}.c)
    # the slow function unit's instructions, each drawn alone, against core's functions (sfudev.lisp)
    set(adreno_sfudev_in_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp ${adreno_grvplans_${m}}
        ${PROJECT_SOURCE_DIR}/src/present/a8pkg.lisp ${adreno_t}/csprog.lisp ${adreno_t}/drawprog.lisp ${adreno_t}/sfudev.lisp)
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/adreno_sfudev_${m}.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/adreno_sfudev_${m}.c --prefix ${XSPE_PREFIX} -R unix,adreno
            ${adreno_sfudev_in_${m}}
        DEPENDS ctil ${adreno_sfudev_in_${m}}
        COMMENT "the slow function unit's device run's C for the ${m} model")
    add_custom_target(adreno_sfudev_${m} DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/adreno_sfudev_${m}.c)
    # the presenter's texture formats and colour targets, each drawn alone and read back (texdev.lisp)
    set(adreno_texdev_in_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/ir3forms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvadreno.lisp ${adreno_grvplans_${m}}
        ${PROJECT_SOURCE_DIR}/src/present/a8pkg.lisp ${adreno_t}/csprog.lisp ${adreno_t}/drawprog.lisp ${adreno_t}/texdev.lisp)
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/adreno_texdev_${m}.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/adreno_texdev_${m}.c --prefix ${XSPE_PREFIX} -R unix,adreno
            ${adreno_texdev_in_${m}}
        DEPENDS ctil ${adreno_texdev_in_${m}}
        COMMENT "the texture formats' device run's C for the ${m} model")
    add_custom_target(adreno_texdev_${m} DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/adreno_texdev_${m}.c)
    # the whole present in an app's window (bringup/presentapk.sh builds its APK)
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/adreno_presentwin_${m}.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/adreno_presentwin_${m}.c --prefix ${XSPE_PREFIX} -R unix,adreno
            ${XSPE_CORE} ${XSPE_LIB} ${XSPE_ADRENO_${M}} ${adreno_t}/devargs.lisp ${adreno_t}/presentwin.lisp
        DEPENDS ctil ${XSPE_LIB} ${XSPE_ADRENO_${M}} ${adreno_t}/devargs.lisp ${adreno_t}/presentwin.lisp
        COMMENT "the raw present in an app's window, C for the ${m} model")
    add_custom_target(adreno_presentwin_${m} DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/adreno_presentwin_${m}.c)
endforeach()
if(XSPE_REGEN AND XSPE_MESA_DIR)
    # gen/ against a fresh run of its generator: adreno_<part>_regen (tools/isagen/sources.cmake)
    # Mesa's reference decodes: a630 and a640 streams for the a6xx, a840 ones for the a8xx
    set(adreno_ref ${XSPE_MESA_DIR}/src/freedreno/tests/reference)
    set(adreno_logs_a610 ${adreno_ref}/fd-clouds.log
        ${adreno_ref}/dEQP-VK.draw.indirect_draw.indexed.indirect_draw_count.triangle_list.log)
    set(adreno_logs_a830 ${adreno_ref}/dEQP-VK.ray_query.multiple_ray_queries.compute_shader-a840.log
        ${adreno_ref}/dEQP-VK.ycbcr.plane_view.image_view.g8_b8_r8_3plane_420_unorm_plane_0-a840.log)
    add_executable(adreno_mesalog ${adreno_t}/mesalog.c)
    target_compile_options(adreno_mesalog PRIVATE -Wall -Wextra)
    # the formats read from the names, judged by Mesa's fd6_format_table.c and Gallium's u_format.yaml
    add_executable(adreno_mesafmt ${adreno_t}/mesafmt.c)
    target_compile_options(adreno_mesafmt PRIVATE -Wall -Wextra)
    set(adreno_fmt_data ${CMAKE_CURRENT_BINARY_DIR}/adreno_mesafmt.lisp)
    add_custom_command(OUTPUT ${adreno_fmt_data}
        COMMAND adreno_mesafmt ${adreno_fmt_data} ${XSPE_MESA_DIR}/src/freedreno/fdl/fd6_format_table.c
            ${XSPE_MESA_DIR}/src/util/format/u_format.yaml
        DEPENDS adreno_mesafmt COMMENT "Mesa's a6xx format table for adreno_fmtjudge_*")
    add_custom_target(adreno_mesafmt_data ALL DEPENDS ${adreno_fmt_data})
    foreach(m a610 a830)
        string(TOUPPER ${m} M)
        xspe_eval_test(adreno_fmtjudge_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/fmtjudge.lisp ${adreno_fmt_data}
            ${adreno_t}/fmtjudge-end.lisp)
    endforeach()
    # kmd.lisp's structs and numbers against Mesa's msm_drm.h and its copy of KGSL's msm_kgsl.h
    add_test(NAME adreno_kmd_layout
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/adreno_kmd_layout.rsp ${XSPE_CC_ARG} -DDRMINC=${XSPE_MESA_DIR}/include/drm-uapi
            -DKGSLINC=${XSPE_MESA_DIR}/src/freedreno/vulkan "-DINPUT=${XSPE_CORE};${XSPE_ADRENO_A610};${adreno_t}/kmdlayout.lisp"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/adreno_kmd_layout -P ${adreno_t}/kmdlayout.cmake)
    add_executable(adreno_mkrd ${adreno_t}/mkrd.c)
    target_compile_options(adreno_mkrd PRIVATE -Wall -Wextra)
    set(XSPE_MESA_CFFDUMP "" CACHE FILEPATH
        "Mesa's cffdump, built from the tarball cpmfile.json pins (src/isa/adreno/README.md), for adreno_plan_*")
    set(XSPE_MESA_IR3_DISASM "" CACHE FILEPATH
        "Mesa's ir3-disasm, built from the tarball cpmfile.json pins (src/isa/adreno/README.md), for adreno_disasm_*")
    # ir3's ALU semantics judged by NIR's constant folding (tests/isa/nirjudge.cmake, XSPE_MESA_NIR_BUILD), as
    # turnip runs shaders: 32-bit denormals flushed, 16-bit ones up to the a7xx (the models' :f16-denormals)
    include(${adreno_t}/../nirjudge.cmake)
    set(adreno_f16_flush_a610 1)
    set(adreno_f16_flush_a830 0)
    foreach(m a610 a830)
        string(TOUPPER ${m} M)
        xspe_nir_judge(adreno_alujudge_${m} ${adreno_t}/nirops.txt 1 ${adreno_f16_flush_${m}} ${XSPE_CORE}
            ${XSPE_ADRENO_${M}} ${adreno_t}/alumap.lisp JUDGE ${adreno_t}/alujudge.lisp FOLDS ${adreno_t}/alujudge-end.lisp)
    endforeach()
    set(adreno_chip_a610 0x06010000)
    set(adreno_chip_a830 0x44050001)
    foreach(m a610 a830)
        string(TOUPPER ${m} M)
        set(data ${CMAKE_CURRENT_BINARY_DIR}/adreno_mesa_${m}.lisp)
        add_custom_command(OUTPUT ${data} COMMAND adreno_mesalog ${data} ${adreno_logs_${m}}
            DEPENDS adreno_mesalog ${adreno_logs_${m}} COMMENT "Mesa's reference decodes for adreno_mesa_${m}")
        add_custom_target(adreno_mesa_${m}_data ALL DEPENDS ${data})
        xspe_eval_test(adreno_mesa_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/mesa.lisp ${data}
            ${adreno_t}/mesa-end.lisp)
        if(XSPE_MESA_CFFDUMP)
            # isel's search's stream decoded by cffdump, judged as the reference decodes are
            set(plan ${CMAKE_CURRENT_BINARY_DIR}/adreno_plan_${m}.lisp)
            add_test(NAME adreno_plan_stream_${m}
                COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/adreno_plan_stream_${m}.rsp
                    "-DINPUT=${XSPE_CORE};${XSPE_ADRENO_${M}};${XSPE_ISEL_CORE};${XSPE_ISEL_ADRENO};${adreno_t}/planstream.lisp"
                    -DMKRD=$<TARGET_FILE:adreno_mkrd> -DCFFDUMP=${XSPE_MESA_CFFDUMP} -DMESALOG=$<TARGET_FILE:adreno_mesalog>
                    -DOUT=${plan} -P ${adreno_t}/plan.cmake)
            set_tests_properties(adreno_plan_stream_${m} PROPERTIES FIXTURES_SETUP adreno_plan_${m})
            xspe_eval_test(adreno_plan_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/mesa.lisp ${plan}
                ${adreno_t}/mesa-end.lisp)
            set_tests_properties(adreno_plan_${m} PROPERTIES FIXTURES_REQUIRED adreno_plan_${m})
        endif()
        if(XSPE_MESA_IR3_DISASM)
            set(words ${CMAKE_CURRENT_BINARY_DIR}/adreno_disasm_${m}.lisp)
            add_test(NAME adreno_disasm_words_${m}
                COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/adreno_disasm_words_${m}.rsp
                    "-DINPUT=${XSPE_CORE};${XSPE_ADRENO_${M}};${adreno_t}/words.lisp" -DDISASM=${XSPE_MESA_IR3_DISASM}
                    -DCHIP=${adreno_chip_${m}} -DOUT=${words} -P ${adreno_t}/disasm.cmake)
            set_tests_properties(adreno_disasm_words_${m} PROPERTIES FIXTURES_SETUP adreno_disasm_${m})
            xspe_eval_test(adreno_disasm_${m} ${XSPE_CORE} ${XSPE_ADRENO_${M}} ${adreno_t}/mesa.lisp ${words}
                ${adreno_t}/mesa-end.lisp)
            set_tests_properties(adreno_disasm_${m} PROPERTIES FIXTURES_REQUIRED adreno_disasm_${m})
        endif()
    endforeach()
endif()
