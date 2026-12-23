# SPDX-License-Identifier: GPL-3.0-or-later
# The N64 RDP (src/isa/rdp): command lists of our own (asm.lisp builds the
# words) drawn into RDRAM, checked against hand-derived values and the
# expectations of aether64's tests, each image hashed (rdp_draw evaluated,
# lower_rdp_draw the same lowered to C).
set(rdp_t ${CMAKE_CURRENT_LIST_DIR})
xspe_eval_test(rdp_draw ${XSPE_CORE} ${XSPE_RDP} ${rdp_t}/asm.lisp ${rdp_t}/draw.lisp ${rdp_t}/run.lisp)
xspe_lower_test(rdp_draw ${XSPE_CORE} ${XSPE_RDP} ${rdp_t}/asm.lisp ${rdp_t}/draw.lisp)

# The same in an hle build (hlebuild.lisp first): the LLE parts left out
# (rdp_hle, lower_rdp_hle).
xspe_eval_test(rdp_hle ${XSPE_CORE} ${rdp_t}/hlebuild.lisp ${XSPE_RDP} ${rdp_t}/asm.lisp ${rdp_t}/draw.lisp
    ${rdp_t}/hle.lisp ${rdp_t}/run.lisp)
xspe_lower_test(rdp_hle ${XSPE_CORE} ${rdp_t}/hlebuild.lisp ${XSPE_RDP} ${rdp_t}/asm.lisp ${rdp_t}/draw.lisp
    ${rdp_t}/hle.lisp)

# What the description does not do: each gap met by its own list, counted
# and said one time (rdp_gaps, lower_rdp_gaps).
xspe_eval_test(rdp_gaps ${XSPE_CORE} ${XSPE_RDP} ${rdp_t}/asm.lisp ${rdp_t}/draw.lisp ${rdp_t}/gaps.lisp
    ${rdp_t}/run.lisp)
xspe_lower_test(rdp_gaps ${XSPE_CORE} ${XSPE_RDP} ${rdp_t}/asm.lisp ${rdp_t}/draw.lisp ${rdp_t}/gaps.lisp)

# A pixel's rules as instructions (src/isa/rdp/rules.lisp) against the reference (pixel.lisp) on random states, and
# each one left out in turn (tests/grv/judge.lisp); no GPU
set(rdp_pixel ${XSPE_CORE} ${XSPE_RDP} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/tests/grv/judge.lisp)
xspe_eval_test(rdp_pixel ${rdp_pixel} ${rdp_t}/pixel.lisp ${rdp_t}/pixelrun.lisp ${PROJECT_SOURCE_DIR}/tests/grv/run.lisp)
xspe_lower_test(rdp_pixel ${rdp_pixel} ${rdp_t}/pixelall.lisp ${rdp_t}/pixel.lisp ${rdp_t}/pixelrun.lisp)
# the same instructions as loops over a line of pixels (src/isa/rdp/loops.lisp), on the same states; and random triangles drawn
# in such lines (src/isa/rdp/line.lisp) against the same drawn a pixel at a time
set(rdp_loops ${XSPE_CORE} ${XSPE_RDP} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp
    ${PROJECT_SOURCE_DIR}/tests/grv/judge.lisp ${XSPE_PIXEL_SEARCH} ${XSPE_PIXEL_LOOPS} ${PROJECT_SOURCE_DIR}/src/isa/rdp/loops.lisp)
xspe_eval_test(rdp_loops ${rdp_loops} ${rdp_t}/pixel.lisp ${rdp_t}/pixelloops.lisp ${PROJECT_SOURCE_DIR}/tests/grv/run.lisp)
xspe_lower_test(rdp_loops ${rdp_loops} ${rdp_t}/pixelall.lisp ${rdp_t}/pixel.lisp ${rdp_t}/pixelloops.lisp)
xspe_lower_test(rdp_lines ${rdp_loops} ${PROJECT_SOURCE_DIR}/src/isa/rdp/line.lisp ${rdp_t}/asm.lisp ${rdp_t}/pixel.lisp ${rdp_t}/lines.lisp)
# the same drawing in a build whose card has the RDP's triangles: the card hears of what the processor draws for it
set(rdp_linespair ${rdp_loops})
list(REMOVE_ITEM rdp_linespair ${XSPE_CORE})
xspe_eval_test(rdp_linespair ${XSPE_CORE} ${XSPE_BUILD_LISP} ${PROJECT_SOURCE_DIR}/tests/sys/n64/rdpgrvsw.lisp ${rdp_linespair}
    ${PROJECT_SOURCE_DIR}/src/isa/rdp/line.lisp ${rdp_t}/linesrdp.lisp ${PROJECT_SOURCE_DIR}/src/sys/n64/rdplines.lisp ${rdp_t}/asm.lisp
    ${rdp_t}/linespair.lisp)

# The RDP wired onto the guest-agnostic Voodoo2 presenter (src/present/vdgfx.lisp,
# src/sys/n64/rdppair.lisp) in an hle build: draw.lisp's lists drawn into the reference Voodoo
# and by the rasteriser, compared, with counts of what mapped, approximated and refused (vd_rdp).
if("voodoo" IN_LIST XSPE_ISAS)
    # the Voodoo2 combiner table, made once per build (cmake/vdgfxkeys.lisp)
    # and loaded before vdgfx.lisp, as the kit's is (cmake/kit.cmake)
    set(vdgfx_keys ${CMAKE_CURRENT_BINARY_DIR}/vdgfxkeys.lisp)
    set(vdgfx_keys_in ${XSPE_CORE} ${rdp_t}/vdbuild.lisp ${XSPE_RTCACHE} ${XSPE_VOODOO} ${PROJECT_SOURCE_DIR}/src/present/vdgfx.lisp)
    add_custom_command(OUTPUT ${vdgfx_keys}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${vdgfx_keys_in}"
            -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/vdgfxkeys.lisp -DOUT=${vdgfx_keys}
            ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        DEPENDS ctil ${vdgfx_keys_in} ${PROJECT_SOURCE_DIR}/cmake/vdgfxkeys.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        COMMENT "present: the Voodoo2 combiner table, for the tests"
        VERBATIM)
    add_custom_target(vdgfx_keys ALL DEPENDS ${vdgfx_keys})
    set(rdpvd_in ${XSPE_CORE} ${rdp_t}/vdbuild.lisp ${XSPE_RTCACHE} ${XSPE_RDP} ${XSPE_VOODOO} ${vdgfx_keys}
        ${PROJECT_SOURCE_DIR}/src/present/vdgfx.lisp ${PROJECT_SOURCE_DIR}/src/sys/n64/rdppair.lisp)
    # the adapter lowered: the draw cases through it, the C against the evaluator
    set(vd_rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/voodoo)
    xspe_eval_test(vd_rdp_low ${rdpvd_in} ${rdp_t}/asm.lisp ${rdp_t}/draw.lisp
        ${PROJECT_SOURCE_DIR}/tests/isel/rdpvdlow.lisp ${rdp_t}/run.lisp)
    xspe_lower_test(vd_rdp ${rdpvd_in} ${rdp_t}/asm.lisp ${rdp_t}/draw.lisp
        ${PROJECT_SOURCE_DIR}/tests/isel/rdpvdlow.lisp ${vd_rt}/voodoo.h ${vd_rt}/voodoo.c)
    xspe_eval_test(vd_rdp ${rdpvd_in}
        ${rdp_t}/asm.lisp ${rdp_t}/draw.lisp ${PROJECT_SOURCE_DIR}/tests/isel/rdpvd.lisp)
    set_tests_properties(vd_rdp PROPERTIES TIMEOUT 600)
endif()
