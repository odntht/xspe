# SPDX-License-Identifier: GPL-3.0-or-later
# Intel's GPUs (src/isa/i915): the genxml tables and the EU's encodings on every model (one a generation, gen 4 to
# Xe3P), and the kernel's interface, whatever XSPE_I915_MODEL the build loads. In REGEN mode (Mesa's tarball
# fetched): the committed gen/ against a fresh run of its generator, every command's, struct's and register's packing
# against Mesa's own pack functions (gen_pack_header.py's), and kmd.lisp against Mesa's i915_drm.h.
set(i915_t ${CMAKE_CURRENT_LIST_DIR})
set(i915_src ${PROJECT_SOURCE_DIR}/src/isa/i915)
# each model and its genxml files (the generation's, its ray-tracing one where it has one)
set(i915_models i965 g4x ilk snb ivb hsw bdw kbl cfl icl tgl mtl lnl ptl nvl)
set(i915_xml_i965 gen40.xml)
set(i915_xml_g4x gen45.xml)
set(i915_xml_ilk gen50.xml)
set(i915_xml_snb gen60.xml)
set(i915_xml_ivb gen70.xml)
set(i915_xml_hsw gen75.xml)
set(i915_xml_bdw gen80.xml)
set(i915_xml_kbl gen90.xml)
set(i915_xml_cfl gen90.xml)
set(i915_xml_icl gen110.xml)
set(i915_xml_tgl gen120.xml)
set(i915_xml_mtl gen125.xml gen125_rt.xml)
set(i915_xml_lnl xe2.xml xe2_rt.xml)
set(i915_xml_ptl xe3.xml xe3_rt.xml)
set(i915_xml_nvl xe3p.xml xe3p_rt.xml)
foreach(m ${i915_models})
    string(TOUPPER ${m} M)
    set(XSPE_I915_${M} ${i915_src}/package.lisp ${i915_src}/devinfo.lisp ${i915_src}/model/${m}.lisp
        ${i915_src}/genxml.lisp ${i915_src}/gen/structs.lisp ${i915_src}/gen/cmds.lisp ${i915_src}/gen/mmio.lisp
        ${i915_src}/defeu.lisp ${i915_src}/gen/eu.lisp ${i915_src}/kmd.lisp ${i915_src}/drm.lisp ${i915_src}/bcheck.lisp)
    xspe_eval_test(i915_tables_${m} ${XSPE_CORE} ${XSPE_I915_${M}} ${i915_t}/tables.lisp)
    xspe_eval_test(i915_eu_${m} ${XSPE_CORE} ${XSPE_I915_${M}} ${i915_t}/eu.lisp)
endforeach()
# the programs for the device (not ctests: the targets i915_smoke, _filldev, _csdev, _grvdev, _grvfdev, _grvdetdev,
# _grvtddev) are for the GPU the build describes (XSPE_I915_MODEL, src/isa/i915/model.cmake): the device id they
# check is its. Those of gen 9's EU (csdev and the grv kernels) need a model of gen 9: with one of another
# generation they take cfl, said here, and a device that is not cfl's is refused by its id
string(TOUPPER ${XSPE_I915_MODEL} i915_M)
if(NOT DEFINED XSPE_I915_${i915_M})
    message(FATAL_ERROR "XSPE_I915_MODEL=${XSPE_I915_MODEL}: no such model in tests/isa/i915/tests.cmake's i915_models "
        "(${i915_models})")
endif()
set(i915_dev ${XSPE_I915_${i915_M}})
if(XSPE_I915_GEN EQUAL 90)
    set(i915_dev9 ${i915_dev})
else()
    set(i915_dev9 ${XSPE_I915_CFL})
    message(STATUS "i915: the device programs of gen 9's EU take the model cfl (gen 90): XSPE_I915_MODEL="
        "${XSPE_I915_MODEL} is gen ${XSPE_I915_GEN}")
endif()
# the kernel's interface does not depend on the model
xspe_eval_test(i915_kmd ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_t}/kmd.lisp)
# the model kbl as the host reads it (its properties, gen 9's from devinfo.lisp) and the chip check: its own device
# taken, cfl's (3E98) refused with both ids named
xspe_eval_test(i915_chip ${XSPE_CORE} ${XSPE_I915_KBL} ${i915_t}/chip.lisp)
# the request numbers (Linux's, kmd.lisp's) as the unix resolute hands them to this OS's kernel (unix/devioc.h):
# each against this OS's own ioctl macros, the BSDs' re-encoding against KMD-IOC's :freebsd, 8192 bytes refused there
if(NOT WIN32)
    add_test(NAME i915_devioc
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/i915_devioc.rsp ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute "-DINPUT=${XSPE_CORE};${XSPE_I915_CFL};${i915_t}/devioc.lisp"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/i915_devioc -P ${i915_t}/devioc.cmake)
endif()
# the freebsd-drm host's steps against the reference kernel: the smoke batch (MI_STORE_DATA_IMM) run and read back
xspe_eval_test(i915_drm ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_t}/smoke.lisp ${i915_t}/drm.lisp)
# the same on the xe driver (the model lnl, Xe2): DEVICE_QUERY, a VM, a queue, binds, syncobj waits
xspe_eval_test(i915_drm_xe ${XSPE_CORE} ${XSPE_I915_LNL} ${i915_t}/smoke.lisp ${i915_t}/drmxe.lisp)
# a batch with the sync file of its own end: i915's by the batch, xe's from the syncobj that all batches share
xspe_eval_test(i915_execfile ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_t}/smoke.lisp ${i915_t}/execfile.lisp)
xspe_eval_test(i915_execfile_xe ${XSPE_CORE} ${XSPE_I915_LNL} ${i915_t}/smoke.lisp ${i915_t}/execfilexe.lisp ${i915_t}/execfile.lisp)
# the Pre_Xe encoder (src/isa/i915/euenc.lisp) against the words of Mesa's EU tests (skl)
xspe_eval_test(i915_euenc ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_src}/euenc.lisp ${i915_t}/euenc.lisp)
# EU semantics across all 92 opcodes of gen/eu.lisp (src/isa/i915/eusem.lisp)
xspe_eval_test(i915_eusem ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_src}/eusem.lisp ${i915_t}/eusem.lisp)
# a compute dispatch (src/isa/i915/gpgpu.lisp) of the fill kernel (csfill.lisp) against the reference kernel
xspe_eval_test(i915_cs ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_src}/euenc.lisp ${i915_src}/eusem.lisp ${i915_src}/euexec.lisp
    ${i915_src}/gpgpu.lisp ${i915_t}/csflow.lisp ${i915_t}/csfill.lisp
    ${i915_t}/cs.lisp)
# the EU as a guest (src/isa/i915/euexec.lisp): csfill.lisp's kernel and a SIMD16 kernel of control flow run and checked
xspe_eval_test(i915_euexec ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_src}/euenc.lisp ${i915_src}/eusem.lisp
    ${i915_src}/euexec.lisp ${i915_src}/gpgpu.lisp ${i915_t}/csfill.lisp ${i915_t}/csflow.lisp ${i915_t}/euexec.lisp)
# the batch check (src/isa/i915/bcheck.lisp): good batches pass, a bad one for each rule is refused and not submitted
xspe_eval_test(i915_bcheck ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_t}/bcheck.lisp)
# the buffers a batch is given and which it writes, an address in another refused, their number and size
xspe_eval_test(i915_bufs ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_t}/bufs.lisp)
# memory and fences shared: the CPU's pages, a buffer of another context, a batch after another's sync file; refusals
xspe_eval_test(i915_share ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_t}/share.lisp ${i915_t}/sharee.lisp)
# the presenter's fill (src/present/i9frame.lisp) against the reference kernel: its batches checked and run
xspe_eval_test(i915_fill ${XSPE_CORE} ${XSPE_I915_CFL} ${PROJECT_SOURCE_DIR}/src/present/i9pkg.lisp
    ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/i9frame.lisp ${i915_t}/fill.lisp)
# a machine's clear is the software rasterizer's store in the surface: no batch, guest memory at the write-back
xspe_eval_test(i915_clear ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/present/deferclearfmt.lisp ${XSPE_I915_CFL}
    ${XSPE_PRESENT_I9} ${i915_t}/clear.lisp)
# the same program as C with the unix resolute, for the device (not a ctest: src/isa/i915/README.md, "The
# freebsd-drm host", runs it): build the target i915_smoke, run build/tests/i915_smoke
add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/i915_smoke.c
    COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/i915_smoke.c --prefix ${XSPE_PREFIX} -R unix ${XSPE_CORE}
        ${i915_dev} ${i915_t}/smoke.lisp
    DEPENDS ctil ${XSPE_CORE} ${i915_dev} ${i915_t}/smoke.lisp
    COMMENT "the i915 smoke run's C")
set(i915_rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute)
add_executable(i915_smoke EXCLUDE_FROM_ALL ${CMAKE_CURRENT_BINARY_DIR}/i915_smoke.c ${i915_rt}/unix/unix.c
    ${i915_rt}/unix/media.c ${i915_rt}/unix/oss.c)
target_include_directories(i915_smoke PRIVATE ${i915_rt}/common ${i915_rt}/unix)
target_compile_definitions(i915_smoke PRIVATE CTIL_PREFIX=${XSPE_PREFIX})
target_compile_options(i915_smoke PRIVATE -w)
target_link_libraries(i915_smoke PRIVATE m pthread)
# the presenter's fill on the device, in growing steps (not a ctest): build the target i915_filldev
set(i915_present ${PROJECT_SOURCE_DIR}/src/present/i9pkg.lisp ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp
    ${PROJECT_SOURCE_DIR}/src/present/i9frame.lisp)
add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/i915_filldev.c
    COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/i915_filldev.c --prefix ${XSPE_PREFIX} -R unix,screen ${XSPE_CORE}
        ${i915_dev} ${i915_present} ${i915_t}/filldev.lisp
    DEPENDS ctil ${XSPE_CORE} ${i915_dev} ${i915_present} ${i915_t}/filldev.lisp
    COMMENT "the i915 fill run's C")
add_executable(i915_filldev EXCLUDE_FROM_ALL ${CMAKE_CURRENT_BINARY_DIR}/i915_filldev.c ${i915_rt}/unix/unix.c
    ${i915_rt}/unix/media.c ${i915_rt}/unix/oss.c ${i915_rt}/screen/screen.c)
target_include_directories(i915_filldev PRIVATE ${i915_rt}/common ${i915_rt}/unix ${i915_rt}/screen)
target_compile_definitions(i915_filldev PRIVATE CTIL_PREFIX=${XSPE_PREFIX} CTIL_SDL3_NO_VULKAN)
target_compile_options(i915_filldev PRIVATE -w)
target_link_libraries(i915_filldev PRIVATE m pthread)
# the share program on the device (not a ctest): build the target i915_sharedev, run build/tests/i915_sharedev
add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/i915_sharedev.c
    COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/i915_sharedev.c --prefix ${XSPE_PREFIX} -R unix ${XSPE_CORE}
        ${i915_dev} ${i915_t}/share.lisp
    DEPENDS ctil ${XSPE_CORE} ${i915_dev} ${i915_t}/share.lisp
    COMMENT "the i915 share run's C")
add_executable(i915_sharedev EXCLUDE_FROM_ALL ${CMAKE_CURRENT_BINARY_DIR}/i915_sharedev.c ${i915_rt}/unix/unix.c
    ${i915_rt}/unix/media.c ${i915_rt}/unix/oss.c)
target_include_directories(i915_sharedev PRIVATE ${i915_rt}/common ${i915_rt}/unix)
target_compile_definitions(i915_sharedev PRIVATE CTIL_PREFIX=${XSPE_PREFIX})
target_compile_options(i915_sharedev PRIVATE -w)
target_link_libraries(i915_sharedev PRIVATE m pthread)
# what the lookups refuse, each with the value given and what the generation has (cfl)
foreach(r cmd field fit enum op)
    xspe_eval_test(i915_refuse_${r} ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_t}/refuse-${r}.lisp)
endforeach()
if(XSPE_REGEN AND XSPE_MESA_DIR)
    # gen/ against a fresh run of its generator: i915_<part>_regen (tools/isagen/sources.cmake)
    # kmd.lisp's structs, numbers and constants against Mesa's i915_drm.h and drm.h, on this host's OS
    add_test(NAME i915_kmd_layout
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/i915_kmd_layout.rsp ${XSPE_CC_ARG} -DDRMINC=${XSPE_MESA_DIR}/include/drm-uapi
            "-DINPUT=${XSPE_CORE};${XSPE_I915_CFL};${i915_t}/kmdlayout.lisp"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/i915_kmd_layout -P ${i915_t}/kmdlayout.cmake)
    # every command's, struct's and register's length, header, MMIO offset and top-level field bits against
    # Mesa's pack functions (gen_pack_header.py run on the generation's genxml)
    find_program(XSPE_PYTHON3 python3)
    if(XSPE_PYTHON3)
        include(CheckIncludeFile)
        check_include_file(endian.h XSPE_HAVE_ENDIAN_H)
        if(XSPE_HAVE_ENDIAN_H)
            set(i915_endian_arg -DHAVE_ENDIAN_H=1)
        else()
            set(i915_endian_arg)
        endif()
        foreach(m ${i915_models})
            string(TOUPPER ${m} M)
            string(REPLACE ";" "," xml "${i915_xml_${m}}")
            add_test(NAME i915_pack_${m}
                COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/i915_pack_${m}.rsp ${XSPE_CC_ARG} -DPYTHON=${XSPE_PYTHON3}
                    -DMESA=${XSPE_MESA_DIR} -DXML=${xml} ${i915_endian_arg}
                    "-DINPUT=${XSPE_CORE};${XSPE_I915_${M}};${i915_t}/packjudge.lisp"
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/i915_pack_${m} -P ${i915_t}/packjudge.cmake)
        endforeach()
    endif()
endif()
# the fill kernel on the device in steps, then the control-flow kernel (not a ctest): build the target i915_csdev, run build/tests/i915_csdev
add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/i915_csdev.c
    COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/i915_csdev.c --prefix ${XSPE_PREFIX} -R unix ${XSPE_CORE}
        ${i915_dev9} ${i915_src}/euenc.lisp ${i915_src}/gpgpu.lisp ${i915_t}/csflow.lisp ${i915_t}/csfill.lisp
    DEPENDS ctil ${XSPE_CORE} ${i915_dev9} ${i915_src}/euenc.lisp ${i915_src}/gpgpu.lisp ${i915_t}/csflow.lisp
        ${i915_t}/csfill.lisp
    COMMENT "the i915 compute fill's C")
add_executable(i915_csdev EXCLUDE_FROM_ALL ${CMAKE_CURRENT_BINARY_DIR}/i915_csdev.c ${i915_rt}/unix/unix.c
    ${i915_rt}/unix/media.c ${i915_rt}/unix/oss.c)
target_include_directories(i915_csdev PRIVATE ${i915_rt}/common ${i915_rt}/unix)
target_compile_definitions(i915_csdev PRIVATE CTIL_PREFIX=${XSPE_PREFIX})
target_compile_options(i915_csdev PRIVATE -w)
target_link_libraries(i915_csdev PRIVATE m pthread)
# grv's plans on gen 9's EU (src/isel/grvrules.lisp, proved by SAT), written once a build as the kit's
# would be: the back end (src/isel/grvi915.lisp) loads them. They are the generation's EU forms, no model's:
# the device programs of any gen 9 model (i915_dev9) load the same
if(DEFINED XSPE_ISEL_I915)
    set(i915_grvplans ${CMAKE_CURRENT_BINARY_DIR}/grvi915pl.lisp)
    set(i915_grvplans_in ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_src}/eusem.lisp ${XSPE_ISEL_CORE} ${XSPE_ISEL_I915}
        ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp)
    add_custom_command(OUTPUT ${i915_grvplans}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${i915_grvplans_in}"
            -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvi915.lisp -DOUT=${i915_grvplans} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        DEPENDS ctil ${i915_grvplans_in} ${PROJECT_SOURCE_DIR}/cmake/grvi915.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        COMMENT "isel: grv's plans on gen 9's EU"
        VERBATIM)
    add_custom_target(i915_grvplans ALL DEPENDS ${i915_grvplans})
    # the guest tests below read the plans i915_grvplans writes: tools/ci/run-tests.py builds what a selected test reads
    # the back end's files after the plans: the EU's, grv's, the SX sink's
    # (the run time needs isel's package, not its core: the plans are the build's)
    set(i915_grv ${i915_src}/euenc.lisp ${i915_src}/eusem.lisp ${i915_src}/gpgpu.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvi915.lisp
        ${i915_grvplans} ${PROJECT_SOURCE_DIR}/src/present/i9pkg.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
        ${PROJECT_SOURCE_DIR}/tests/grv/kernels.lisp ${i915_t}/grvk.lisp)
    # two kernels (SX and grv's regions) lowered to the EU, the batch checked, run on the EU guest
    xspe_eval_test(i915_grv ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_src}/euexec.lisp ${i915_grv} ${i915_t}/grv.lisp)
    xspe_eval_test(i915_grvtheta ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_src}/euexec.lisp ${i915_grv} ${i915_t}/grvtheta.lisp)
    # the same kernels on the device (not a ctest): build the target i915_grvdev, run build/tests/i915_grvdev
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/i915_grvdev.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/i915_grvdev.c --prefix ${XSPE_PREFIX} -R unix ${XSPE_CORE}
            ${i915_dev9} ${i915_grv} ${i915_t}/grvdev.lisp
        DEPENDS ctil ${XSPE_CORE} ${i915_dev9} ${i915_grv} ${i915_t}/grvdev.lisp
        COMMENT "the i915 grv kernels' C")
    add_executable(i915_grvdev EXCLUDE_FROM_ALL ${CMAKE_CURRENT_BINARY_DIR}/i915_grvdev.c ${i915_rt}/unix/unix.c
        ${i915_rt}/unix/media.c ${i915_rt}/unix/oss.c)
    target_include_directories(i915_grvdev PRIVATE ${i915_rt}/common ${i915_rt}/unix)
    target_compile_definitions(i915_grvdev PRIVATE CTIL_PREFIX=${XSPE_PREFIX})
    target_compile_options(i915_grvdev PRIVATE -w -O1)
    target_link_libraries(i915_grvdev PRIVATE m pthread)
    # grv's float kinds (tests/isa/i915/grvfk.lisp) against GRV-FOLD: on the EU guest, and on the device
    # (the target i915_grvfdev: build it, run build/tests/i915_grvfdev, "i915: grvf PASS")
    xspe_eval_test(i915_grvf ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_src}/euexec.lisp ${i915_grv} ${i915_t}/grvfk.lisp
        ${i915_t}/grvfe.lisp)
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/i915_grvfdev.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/i915_grvfdev.c --prefix ${XSPE_PREFIX} -R unix ${XSPE_CORE}
            ${i915_dev9} ${i915_grv} ${i915_t}/grvfk.lisp ${i915_t}/grvfdev.lisp
        DEPENDS ctil ${XSPE_CORE} ${i915_dev9} ${i915_grv} ${i915_t}/grvfk.lisp ${i915_t}/grvfdev.lisp
        COMMENT "the i915 grv float kernels' C")
    add_executable(i915_grvfdev EXCLUDE_FROM_ALL ${CMAKE_CURRENT_BINARY_DIR}/i915_grvfdev.c ${i915_rt}/unix/unix.c
        ${i915_rt}/unix/media.c ${i915_rt}/unix/oss.c)
    target_include_directories(i915_grvfdev PRIVATE ${i915_rt}/common ${i915_rt}/unix)
    target_compile_definitions(i915_grvfdev PRIVATE CTIL_PREFIX=${XSPE_PREFIX})
    target_compile_options(i915_grvfdev PRIVATE -w -O1)
    target_link_libraries(i915_grvfdev PRIVATE m pthread)
    # the block linear detile shader (src/core/gfx/detilebody.lisp from gob.lisp's MX-BL-OFFSET) as grv: on the
    # EU guest, and on the device (i915_grvdetdev), whose lines must be present_mxdetile.out's (Vulkan's)
    set(i915_det ${XSPE_LIB} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B} ${PROJECT_SOURCE_DIR}/src/core/gfx/detilebody.lisp
        ${PROJECT_SOURCE_DIR}/src/present/detilegrv.lisp ${i915_t}/grvdet.lisp)
    xspe_eval_test(i915_grvdet ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_src}/euexec.lisp ${i915_grv} ${i915_det}
        ${i915_t}/grvdete.lisp)
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/i915_grvdetdev.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/i915_grvdetdev.c --prefix ${XSPE_PREFIX} -R unix ${XSPE_CORE}
            ${i915_dev9} ${i915_grv} ${i915_det} ${i915_t}/grvdetdev.lisp
        DEPENDS ctil ${XSPE_CORE} ${i915_dev9} ${i915_grv} ${i915_det} ${i915_t}/grvdetdev.lisp
        COMMENT "the i915 detile kernel's C")
    add_executable(i915_grvdetdev EXCLUDE_FROM_ALL ${CMAKE_CURRENT_BINARY_DIR}/i915_grvdetdev.c ${i915_rt}/unix/unix.c
        ${i915_rt}/unix/media.c ${i915_rt}/unix/oss.c)
    target_include_directories(i915_grvdetdev PRIVATE ${i915_rt}/common ${i915_rt}/unix)
    target_compile_definitions(i915_grvdetdev PRIVATE CTIL_PREFIX=${XSPE_PREFIX})
    target_compile_options(i915_grvdetdev PRIVATE -w -O1)
    target_link_libraries(i915_grvdetdev PRIVATE m pthread)
    # the texture decoders (src/present/texdecg.lisp from lib/texfmt/bc.lisp and astc.lisp) as grv: on the EU
    # guest, each texel against core's; the cases are tests/present/texdecgpu.lisp's (Vulkan's)
    set(i915_td ${XSPE_CORE_CODEC}
        ${PROJECT_SOURCE_DIR}/src/present/sxcd.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgcd.lisp
        ${PROJECT_SOURCE_DIR}/src/core/gfx/texdeck.lisp ${PROJECT_SOURCE_DIR}/src/present/texdecg.lisp
        ${i915_t}/grvtdk.lisp)
    xspe_eval_test(i915_grvtd ${XSPE_CORE} ${XSPE_I915_CFL} ${i915_src}/euexec.lisp ${i915_grv} ${i915_td}
        ${i915_t}/grvtde.lisp)
    # on the device (not a ctest): build the target i915_grvtddev, run build/tests/i915_grvtddev
    add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/i915_grvtddev.c
        COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/i915_grvtddev.c --prefix ${XSPE_PREFIX} -R unix ${XSPE_CORE}
            ${i915_dev9} ${i915_grv} ${i915_td} ${i915_t}/grvtddev.lisp
        DEPENDS ctil ${XSPE_CORE} ${i915_dev9} ${i915_grv} ${i915_td} ${i915_t}/grvtddev.lisp
        COMMENT "the i915 texture decoders' C")
    add_executable(i915_grvtddev EXCLUDE_FROM_ALL ${CMAKE_CURRENT_BINARY_DIR}/i915_grvtddev.c ${i915_rt}/unix/unix.c
        ${i915_rt}/unix/media.c ${i915_rt}/unix/oss.c)
    target_include_directories(i915_grvtddev PRIVATE ${i915_rt}/common ${i915_rt}/unix)
    target_compile_definitions(i915_grvtddev PRIVATE CTIL_PREFIX=${XSPE_PREFIX})
    target_compile_options(i915_grvtddev PRIVATE -w -O1)
    target_link_libraries(i915_grvtddev PRIVATE m pthread)
endif()
