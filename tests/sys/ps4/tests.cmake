# SPDX-License-Identifier: GPL-3.0-or-later
# The PS4's display and GPU (src/os/orbis/display.lisp, src/sys/ps4/display.lisp,
# gpu.lisp) without the rest of the Orbis area (stub.lisp): a GPU-cleared, CPU-drawn tiled buffer and a linear
# one flipped and shown offscreen on the real device (pixels against flip.out).
set(ps4_t ${CMAKE_CURRENT_LIST_DIR})
find_library(XSPE_VULKAN_LIB vulkan)
# the PS4's GPU on the presenter: GCN -> core:grv -> SPIR-V through guest-agnostic vkgfx (src/present/vkgfx.lisp)
set(ps4_inputs "${XSPE_CORE};${XSPE_LIB};${XSPE_GCN};${XSPE_PM4};${XSPE_SPIRV};${XSPE_VK};${XSPE_PRESENT};${XSPE_ISEL_CORE};${XSPE_ISEL_SPV};${XSPE_ISEL_GCNGRV};${ps4_t}/stub.lisp;${PROJECT_SOURCE_DIR}/src/os/orbis/display.lisp;${PROJECT_SOURCE_DIR}/src/sys/ps4/display.lisp;${PROJECT_SOURCE_DIR}/src/sys/ps4/gpu.lisp;${ps4_t}/asm.lisp")
set(ps4_spec_inputs "${XSPE_CORE};${XSPE_LIB};${XSPE_GCN};${XSPE_PM4};${XSPE_SPIRV};${XSPE_VK_PINNED};${XSPE_PRESENT};${XSPE_ISEL_CORE};${XSPE_ISEL_SPV};${XSPE_ISEL_GCNGRV};${ps4_t}/stub.lisp;${PROJECT_SOURCE_DIR}/src/os/orbis/display.lisp;${PROJECT_SOURCE_DIR}/src/sys/ps4/display.lisp;${PROJECT_SOURCE_DIR}/src/sys/ps4/gpu.lisp;${ps4_t}/asm.lisp")
if(XSPE_PRESENT)
    add_test(NAME ps4_spec_lower
        COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/ps4_spec_lower.rsp --emit ${CMAKE_CURRENT_BINARY_DIR}/ps4_spec.c ${xspe_ctil_cache_args} -R unix,vulkan
            --prefix ${XSPE_PREFIX} ${ps4_spec_inputs} ${ps4_t}/draw.lisp)
endif()
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB AND XSPE_PRESENT)
    add_test(NAME ps4_flip
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/ps4_flip.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${ps4_inputs};${ps4_t}/flip.lisp"
            -DEXPECTED=${ps4_t}/flip.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/flip -DVALIDATE=ON -P ${PROJECT_SOURCE_DIR}/tests/present/gpu.cmake)
    set_tests_properties(ps4_flip PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # a GCN-shaded full-screen triangle and a fetched quad drawn on the device (draw.lisp)
    add_test(NAME ps4_draw
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/ps4_draw.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${ps4_inputs};${ps4_t}/draw.lisp"
            -DEXPECTED=${ps4_t}/draw.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/draw -DVALIDATE=ON -P ${PROJECT_SOURCE_DIR}/tests/present/gpu.cmake)
    set_tests_properties(ps4_draw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # structured control flow: if/else on VCC, a per-lane loop, a uniform loop, a loop with a break (flow.lisp)
    add_test(NAME ps4_flow
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/ps4_flow.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${ps4_inputs};${ps4_t}/flow.lisp"
            -DEXPECTED=${ps4_t}/flow.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/flow -DVALIDATE=ON
            -DUNORM_TOL=1 "-DUNORM_LINES=^loops " -P ${PROJECT_SOURCE_DIR}/tests/present/gpu.cmake)  # the loops' colours
    set_tests_properties(ps4_flow PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # textures: a tiled 8_8_8_8 texture and a linear BC1 one sampled (image_sample; tex.lisp)
    add_test(NAME ps4_tex
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/ps4_tex.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${ps4_inputs};${ps4_t}/tex.lisp"
            -DEXPECTED=${ps4_t}/tex.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/tex -DVALIDATE=ON -P ${PROJECT_SOURCE_DIR}/tests/present/gpu.cmake)
    set_tests_properties(ps4_tex PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # rectangle lists: a direct and an indexed rectangle, their fourth corners implied (rect.lisp)
    add_test(NAME ps4_rect
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/ps4_rect.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${ps4_inputs};${ps4_t}/rect.lisp"
            -DEXPECTED=${ps4_t}/rect.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rect -DVALIDATE=ON
            # the ramps, the clear's colour, and their copies in guest memory
            -DUNORM_TOL=1 "-DUNORM_LINES=^(r1|r2|r3|guest) " -P ${PROJECT_SOURCE_DIR}/tests/present/gpu.cmake)
    set_tests_properties(ps4_rect PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # compute: workgroup ids, image_store, the image sampled after; LDS, s_barrier, buffer stores read back
    # from guest memory, image_load under EXEC, DISPATCH_INDIRECT (cs.lisp)
    # state: VOP3 OMOD/clamp, a tiled (Thin1DThin) BC1 texture, the window offset and scissors, stencil,
    # HTILE fast clears (state.lisp)
    add_test(NAME ps4_state
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/ps4_state.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${ps4_inputs};${ps4_t}/state.lisp"
            -DEXPECTED=${ps4_t}/state.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/state -DVALIDATE=ON
            # OMOD's products, BC1's interpolated colours, the depth and resinfo scaled into the colour
            -DUNORM_TOL=1 "-DUNORM_LINES=^(omod|block|depth|resinfo) " -P ${PROJECT_SOURCE_DIR}/tests/present/gpu.cmake)
    set_tests_properties(ps4_state PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    add_test(NAME ps4_cs
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/ps4_cs.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${ps4_inputs};${ps4_t}/cs.lisp"
            -DEXPECTED=${ps4_t}/cs.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/cs -DVALIDATE=ON
            -DUNORM_TOL=1 "-DUNORM_LINES=^texel " -P ${PROJECT_SOURCE_DIR}/tests/present/gpu.cmake)  # the RGBA16F image's colours
    set_tests_properties(ps4_cs PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()

# the Orbis HLE's writable files lowered with the unix resolute, in a build of the PS4 with its HLE: "/data" below
# the fs root (orbisfs.lisp)
if(XSPE_MACHINE STREQUAL "ps4" AND XSPE_MODE STREQUAL "hle")
    xspe_lower_run(ps4_orbisfs orbisfs NO_ECL ${XSPE_LISP} ${ps4_t}/orbisfs.lisp
        ARGS --fs-root ${CMAKE_CURRENT_BINARY_DIR}/orbisfs)
    # a writable mount's directory opened and listed by getdents (orbisdir.lisp)
    xspe_lower_run(ps4_orbisdir orbisdir NO_ECL ${XSPE_LISP} ${ps4_t}/orbisdir.lisp
        ARGS --fs-root ${CMAKE_CURRENT_BINARY_DIR}/orbisdir)
    # libkernel's calls a homebrew C library makes (orbiskernel.lisp)
    xspe_lower_run(ps4_orbiskernel orbiskernel NO_ECL ${XSPE_LISP} ${ps4_t}/orbiskernel.lisp)
    # libkernel's BSD sockets on the network state's loopback (orbisnet.lisp); a build with the host's network
    # (XSPE_NET_HOST_ON) loads the Lisp host sockets layer (src/hostisa/netbody.lisp)
    set(ps4_net_lisp)
    if(XSPE_NET_HOST_ON)
        include(${PROJECT_SOURCE_DIR}/cmake/hostos.cmake)
        set(ps4_net_hostos ${CMAKE_CURRENT_BINARY_DIR}/orbisnet_hostos.lisp)
        xspe_write_hostos(${ps4_net_hostos} "${XSPE_NET_HOST_IS}")
        set(ps4_net_lisp ${PROJECT_SOURCE_DIR}/src/hostisa/body.lisp ${ps4_net_hostos}
            ${PROJECT_SOURCE_DIR}/src/hostisa/netbody.lisp)
    endif()
    xspe_lower_run(ps4_orbisnet orbisnet NO_ECL ${XSPE_LISP} ${ps4_net_lisp} ${ps4_t}/orbisnet.lisp)
endif()
