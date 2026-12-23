# SPDX-License-Identifier: GPL-3.0-or-later
# The virtual DLLs (src/sys/win32), in any build:
# - win32_spec_regen: tools/winspec on the Wine tree XSPE_WINE_DIR names would change none of the committed
#   files (XSPE_REGEN, cmake/win32.cmake)
if(XSPE_REGEN AND XSPE_WINSPEC)
    add_test(NAME win32_spec_regen COMMAND ${XSPE_WINSPEC} --check)
endif()
# - win32_decls: ctil reads and expands the area (no kit; the packages it uses, not their files): every DLL's form accepted, the tables' counts
#   (decls.lisp), the declarations in core's hook grammar
set(win32_decls_in ${PROJECT_SOURCE_DIR}/src/core/package.lisp ${PROJECT_SOURCE_DIR}/src/core/abi.lisp
    ${PROJECT_SOURCE_DIR}/src/core/hook.lisp
    ${PROJECT_SOURCE_DIR}/src/lib/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/package.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/x64/package.lisp)
block(SCOPE_FOR VARIABLES PROPAGATE win32_decls_in)
    set(XSPE_LISP)
    include(${PROJECT_SOURCE_DIR}/src/os/win32/files.cmake)
    list(APPEND win32_decls_in ${XSPE_LISP} ${CMAKE_CURRENT_LIST_DIR}/decls.lisp)
endblock()
add_test(NAME win32_decls COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args} ${win32_decls_in})
set_tests_properties(win32_decls PROPERTIES PASS_REGULAR_EXPRESSION "PASS: 649 DLLs")
# - win32_except: ctil evaluates nt/except.lisp: the exception layout's place and the floating-point codes
add_test(NAME win32_except COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
         ${PROJECT_SOURCE_DIR}/src/core/package.lisp ${PROJECT_SOURCE_DIR}/src/core/types.lisp
         ${win32_decls_in} ${PROJECT_SOURCE_DIR}/src/os/win32/nt/except.lisp ${CMAKE_CURRENT_LIST_DIR}/except.lisp)
set_tests_properties(win32_except PROPERTIES PASS_REGULAR_EXPRESSION "PASS: exceptions" FAIL_REGULAR_EXPRESSION "FAIL:")
# - win32_vdll: the virtual DLLs' image tables (nt/vdll.lisp): names in byte order, each export's thunk the dispatch's
#   (its keys are the core's hash, src/core/gfx/gfx.lisp's GFX-MIX, which src/sys/x64/pe.lisp takes)
add_test(NAME win32_vdll COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
         ${XSPE_CORE} ${win32_decls_in}
         ${PROJECT_SOURCE_DIR}/src/lib/gstruct.lisp ${PROJECT_SOURCE_DIR}/src/sys/win32/params.lisp
         ${PROJECT_SOURCE_DIR}/src/sys/x64/pe.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/dlls.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/vdll.lisp ${CMAKE_CURRENT_LIST_DIR}/vdll.lisp)
set_tests_properties(win32_vdll PROPERTIES PASS_REGULAR_EXPRESSION "PASS: virtual DLL images" FAIL_REGULAR_EXPRESSION "FAIL:")
# - win32_vtable: the DXGI factory's and adapter's vtables (d3d/d3dvt.lisp) in the order of Wine's, IDXGIFactory7 and
#   IDXGIAdapter4, each slot a dxgi.dll export
add_test(NAME win32_vtable COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
         ${win32_decls_in} ${CMAKE_CURRENT_LIST_DIR}/vtpre.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3dvt.lisp
         ${CMAKE_CURRENT_LIST_DIR}/vtable.lisp)
set_tests_properties(win32_vtable PROPERTIES PASS_REGULAR_EXPRESSION "PASS: DXGI vtables" FAIL_REGULAR_EXPRESSION "FAIL:")
# - win32_feature: ID3D12Device::CheckFeatureSupport's OPTIONS and OPTIONS5 (d3d/d3ddev.lisp) answered from the fl12_0
#   model, memory and the log replaced by records (featpre.lisp)
add_test(NAME win32_feature COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
         ${PROJECT_SOURCE_DIR}/src/core/package.lisp ${PROJECT_SOURCE_DIR}/src/core/types.lisp
         ${PROJECT_SOURCE_DIR}/src/core/regs.lisp ${PROJECT_SOURCE_DIR}/src/core/model.lisp ${win32_decls_in}
         ${PROJECT_SOURCE_DIR}/src/isa/dx12/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/dx12/model/fl12_0.lisp
         ${CMAKE_CURRENT_LIST_DIR}/featpre.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3dobj.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3ddev.lisp ${CMAKE_CURRENT_LIST_DIR}/feature.lisp)
set_tests_properties(win32_feature PROPERTIES PASS_REGULAR_EXPRESSION "PASS: feature support" FAIL_REGULAR_EXPRESSION "FAIL:")
# - win32_lists: queues, allocators and lists of each type and Map of an upload buffer (d3d/d3ddev.lisp, d3dlist.lisp)
#   on the dx12 reference state (src/isa/dx12/defdx12.lisp) and the core's guest memory (listpre.lisp)
set(win32_dx12 ${PROJECT_SOURCE_DIR}/src/lib/surface.lisp ${XSPE_DX12})
list(TRANSFORM win32_dx12 REPLACE "/model/${XSPE_DX12_MODEL}\\.lisp$" "/model/fl12_0.lisp")
add_test(NAME win32_lists COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
         ${XSPE_CORE} ${win32_decls_in} ${PROJECT_SOURCE_DIR}/src/lib/util.lisp ${win32_dx12} ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3dobj.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3d11.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3dres.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3ddev.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3ddesc.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3dlist.lisp
         ${CMAKE_CURRENT_LIST_DIR}/listpre.lisp ${CMAKE_CURRENT_LIST_DIR}/lists.lisp)
set_tests_properties(win32_lists PROPERTIES PASS_REGULAR_EXPRESSION "PASS: queues, lists and maps" FAIL_REGULAR_EXPRESSION "FAIL:")
# - win32_descs, win32_cmds, win32_roots, win32_psos: the bridge's descriptor records (d3d/d3ddesc.lisp), recorded command
#   lists run at ExecuteCommandLists (d3dcmd.lisp), root signatures and their blobs, heaps, placed resources and query heaps
#   (d3droot.lisp), and pipeline state records (d3dpso.lisp), on the same reference state and guest memory
set(win32_d3d_in ${XSPE_CORE} ${win32_decls_in} ${PROJECT_SOURCE_DIR}/src/lib/util.lisp ${win32_dx12}
    ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3dobj.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3d11.lisp
    ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3dres.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3ddev.lisp
    ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3ddesc.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3droot.lisp
    ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3dpso.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3dlist.lisp
    ${PROJECT_SOURCE_DIR}/src/os/win32/d3d/d3dcmd.lisp ${CMAKE_CURRENT_LIST_DIR}/listpre.lisp)
foreach(t descs:descriptor\ heaps\ and\ views cmds:recorded\ command\ lists roots:root\ signatures psos:pipeline\ state\ objects)
    string(REPLACE ":" ";" tp "${t}")
    list(GET tp 0 tn)
    list(GET tp 1 tpass)
    add_test(NAME win32_${tn} COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
             ${win32_d3d_in} ${CMAKE_CURRENT_LIST_DIR}/${tn}.lisp)
    set_tests_properties(win32_${tn} PROPERTIES PASS_REGULAR_EXPRESSION "PASS: ${tpass}" FAIL_REGULAR_EXPRESSION "FAIL:")
endforeach()
# - win32_thrctx: another thread's CONTEXT read and written (nt/thread.lisp, THREAD-CONTEXT-OTHER) on the x86 CPU
add_test(NAME win32_thrctx COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
         ${XSPE_CORE} ${XSPE_X86} ${win32_decls_in} ${PROJECT_SOURCE_DIR}/src/lib/util.lisp
         ${PROJECT_SOURCE_DIR}/src/sys/win32/params.lisp ${PROJECT_SOURCE_DIR}/src/sys/x64/cpu.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/layout.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/thread.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/context.lisp ${CMAKE_CURRENT_LIST_DIR}/thrctx.lisp)
set_tests_properties(win32_thrctx PROPERTIES PASS_REGULAR_EXPRESSION "PASS: thread contexts" FAIL_REGULAR_EXPRESSION "FAIL:")
# - win32_stdhand: the standard handles on the kit's console (nt/file.lisp, FILE-STD-HANDLES): a write reaches it
add_test(NAME win32_stdhand COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
         ${XSPE_CORE} ${XSPE_X86} ${win32_decls_in} ${PROJECT_SOURCE_DIR}/src/lib/util.lisp ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp
         ${PROJECT_SOURCE_DIR}/src/sys/win32/params.lisp ${PROJECT_SOURCE_DIR}/src/sys/x64/cpu.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/layout.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/object.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/thread.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/context.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/vm.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/sync.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/file.lisp ${CMAKE_CURRENT_LIST_DIR}/stdhand.lisp)
set_tests_properties(win32_stdhand PROPERTIES PASS_REGULAR_EXPRESSION "console line from the guest.*PASS: standard handles"
                     FAIL_REGULAR_EXPRESSION "FAIL:")
# - win32_alert: a thread's alert set by another (nt/sync.lisp, SY-ALERT-THREAD) and a yield (nt/thread.lisp, THREAD-YIELD)
add_test(NAME win32_alert COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
         ${XSPE_CORE} ${XSPE_X86} ${win32_decls_in} ${PROJECT_SOURCE_DIR}/src/lib/util.lisp
         ${PROJECT_SOURCE_DIR}/src/sys/win32/params.lisp ${PROJECT_SOURCE_DIR}/src/sys/x64/cpu.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/layout.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/object.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/thread.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/context.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/vm.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/sync.lisp
         ${CMAKE_CURRENT_LIST_DIR}/alert.lisp)
set_tests_properties(win32_alert PROPERTIES PASS_REGULAR_EXPRESSION "PASS: alerts and yields" FAIL_REGULAR_EXPRESSION "FAIL:")
# - win32_tlsblk: TLS blocks larger than a thread's block get a region of their own (nt/process.lisp, THREAD-ENV)
add_test(NAME win32_tlsblk COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
         ${XSPE_CORE} ${XSPE_X86} ${win32_decls_in} ${PROJECT_SOURCE_DIR}/src/lib/util.lisp ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp
         ${PROJECT_SOURCE_DIR}/src/sys/win32/params.lisp ${PROJECT_SOURCE_DIR}/src/sys/x64/cpu.lisp
         ${PROJECT_SOURCE_DIR}/src/lib/gstruct.lisp ${PROJECT_SOURCE_DIR}/src/sys/x64/pe.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/layout.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/object.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/thread.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/context.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/vm.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/sync.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/file.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/pipe.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/reg.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/sysinfo.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/dlls.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/process.lisp
         ${CMAKE_CURRENT_LIST_DIR}/tlsblk.lisp)
set_tests_properties(win32_tlsblk PROPERTIES PASS_REGULAR_EXPRESSION "PASS: TLS blocks" FAIL_REGULAR_EXPRESSION "FAIL:")
# - win32_sysrand: SystemInterruptInformation (23), the bytes of Wine's RtlGenRandom (nt/sysinfo.lisp)
add_test(NAME win32_sysrand COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
         ${XSPE_CORE} ${XSPE_X86} ${win32_decls_in} ${PROJECT_SOURCE_DIR}/src/lib/util.lisp ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp
         ${PROJECT_SOURCE_DIR}/src/sys/win32/params.lisp ${PROJECT_SOURCE_DIR}/src/sys/x64/cpu.lisp
         ${PROJECT_SOURCE_DIR}/src/lib/gstruct.lisp ${PROJECT_SOURCE_DIR}/src/sys/x64/pe.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/layout.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/object.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/thread.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/context.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/vm.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/sync.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/file.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/pipe.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/reg.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/sysinfo.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/dlls.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/process.lisp
         ${CMAKE_CURRENT_LIST_DIR}/sysrand.lisp)
set_tests_properties(win32_sysrand PROPERTIES PASS_REGULAR_EXPRESSION "PASS: system random bytes" FAIL_REGULAR_EXPRESSION "FAIL:")
# - win32_thrstart: a thread's start RSP, StackBase - 28h (nt/thread.lisp, THREAD-START-RSP)
add_test(NAME win32_thrstart COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
         ${XSPE_CORE} ${XSPE_X86} ${win32_decls_in} ${PROJECT_SOURCE_DIR}/src/lib/util.lisp
         ${PROJECT_SOURCE_DIR}/src/sys/win32/params.lisp ${PROJECT_SOURCE_DIR}/src/sys/x64/cpu.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/layout.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/object.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/thread.lisp ${CMAKE_CURRENT_LIST_DIR}/thrstart.lisp)
set_tests_properties(win32_thrstart PROPERTIES PASS_REGULAR_EXPRESSION "PASS: thread start" FAIL_REGULAR_EXPRESSION "FAIL:")
# - win32_systz: the time zones (44, 102) and the machines (181) (nt/sysinfo.lisp)
add_test(NAME win32_systz COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
         ${XSPE_CORE} ${XSPE_X86} ${win32_decls_in} ${PROJECT_SOURCE_DIR}/src/lib/util.lisp ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp
         ${PROJECT_SOURCE_DIR}/src/sys/win32/params.lisp ${PROJECT_SOURCE_DIR}/src/sys/x64/cpu.lisp
         ${PROJECT_SOURCE_DIR}/src/lib/gstruct.lisp ${PROJECT_SOURCE_DIR}/src/sys/x64/pe.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/layout.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/object.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/thread.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/context.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/vm.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/sync.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/file.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/pipe.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/reg.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/sysinfo.lisp
         ${CMAKE_CURRENT_LIST_DIR}/systz.lisp)
set_tests_properties(win32_systz PROPERTIES PASS_REGULAR_EXPRESSION "PASS: time zones and machines" FAIL_REGULAR_EXPRESSION "FAIL:")
# - win32_lastthr: ThreadAmILastThread from the live threads (nt/thread.lisp, THREAD-LAST-P)
add_test(NAME win32_lastthr COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
         ${XSPE_CORE} ${XSPE_X86} ${win32_decls_in} ${PROJECT_SOURCE_DIR}/src/lib/util.lisp
         ${PROJECT_SOURCE_DIR}/src/sys/win32/params.lisp ${PROJECT_SOURCE_DIR}/src/sys/x64/cpu.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/layout.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/object.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/thread.lisp ${CMAKE_CURRENT_LIST_DIR}/lastthr.lisp)
set_tests_properties(win32_lastthr PROPERTIES PASS_REGULAR_EXPRESSION "PASS: last thread" FAIL_REGULAR_EXPRESSION "FAIL:")
# - win32_vmpage: each load, store and fetch checked against the region table's rights (nt/vmpage.lisp) through the x86
#   bus (src/isa/x86/bus.lisp, after state.lisp as the machine loads it): a #PF, its address and access, no write-back.
#   A build whose guest is no x86-64 has the forms and not the guest's step (guest.lisp), which is then loaded after them
set(win32_x86_bus ${XSPE_X86})
list(FIND win32_x86_bus ${PROJECT_SOURCE_DIR}/src/isa/x86/state.lisp win32_state_at)
math(EXPR win32_state_at "${win32_state_at} + 1")
list(INSERT win32_x86_bus ${win32_state_at} ${PROJECT_SOURCE_DIR}/src/isa/x86/bus.lisp)
if(NOT "${PROJECT_SOURCE_DIR}/src/isa/x86/guest.lisp" IN_LIST win32_x86_bus)
    list(APPEND win32_x86_bus ${PROJECT_SOURCE_DIR}/src/isa/x86/guest.lisp)
endif()
add_test(NAME win32_vmpage COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/win32_decls.rsp --eval ${xspe_ctil_cache_args}
         ${XSPE_CORE} ${win32_x86_bus} ${win32_decls_in} ${PROJECT_SOURCE_DIR}/src/lib/util.lisp ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp
         ${PROJECT_SOURCE_DIR}/src/sys/win32/params.lisp ${PROJECT_SOURCE_DIR}/src/sys/x64/cpu.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/layout.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/object.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/thread.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/context.lisp
         ${PROJECT_SOURCE_DIR}/src/os/win32/nt/vm.lisp ${PROJECT_SOURCE_DIR}/src/os/win32/nt/vmpage.lisp
         ${CMAKE_CURRENT_LIST_DIR}/vmpage.lisp)
set_tests_properties(win32_vmpage PROPERTIES PASS_REGULAR_EXPRESSION "PASS: page rights" FAIL_REGULAR_EXPRESSION "FAIL:")
