# SPDX-License-Identifier: GPL-3.0-or-later
# Host options (XSPE_WINDOW_HOST, XSPE_INPUT_HOST, XSPE_AUDIO_HOST, XSPE_MEDIA_HOST, XSPE_NET_HOST, XSPE_FILE_HOST,
# XSPE_WAIT_HOST) default to auto: raw/lightweight first on native builds (e.g. FreeBSD x11_raw + x11_raw_xi2 + oss +
# kevent), widest coverage on CI/dynamic builds, never ending the build when optional libraries are missing.
# cmake -DSRC=<source tree> -DOUT=<scratch dir> -P hostauto.cmake
cmake_minimum_required(VERSION 3.28)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT})

set(proj ${OUT}/proj)
file(MAKE_DIRECTORY ${proj})
file(WRITE ${proj}/CMakeLists.txt "cmake_minimum_required(VERSION 3.28)
project(hostauto NONE)
if(DEFINED TEST_SYS)
    set(CMAKE_SYSTEM_NAME \"\${TEST_SYS}\")
endif()
if(TEST_SYS STREQUAL \"Windows\")
    set(WIN32 TRUE)
    set(APPLE FALSE)
elseif(TEST_SYS STREQUAL \"Darwin\")
    set(WIN32 FALSE)
    set(APPLE TRUE)
else()
    set(WIN32 FALSE)
    set(APPLE FALSE)
endif()
set(XSPE_MACHINE test)
set(XSPE_HOST \"\${TEST_CPU}\")
set(XSPE_GPU \"\${TEST_GPU}\")
set(XSPE_MACHINE_MODES hle)
set(XSPE_BUILD_MODEL \"\${TEST_MODEL}\")
set(XSPE_WINDOW_MODEL \"\${TEST_WIN_MODEL}\")
set(XSPE_CPU_MODEL \"\${TEST_MODEL}\")
if(DEFINED TEST_CC_ID)
    set(CMAKE_C_COMPILER_ID \"\${TEST_CC_ID}\")
endif()
if(DEFINED TEST_KIT_CC)
    set(XSPE_KIT_CC \"\${TEST_KIT_CC}\")
endif()
include(\"\${XSPE_SRC}/cmake/switch.cmake\")
message(STATUS \"HOSTS: win=\${XSPE_WINDOW_HOST_IS} in=\${XSPE_INPUT_HOST_IS} aud=\${XSPE_AUDIO_HOST_IS} med=\${XSPE_MEDIA_HOST_IS} net=\${XSPE_NET_HOST_IS} file=\${XSPE_FILE_HOST_IS} wait=\${XSPE_WAIT_HOST_IS}\")
message(STATUS \"CACHE: win=\${XSPE_WINDOW_HOST} in=\${XSPE_INPUT_HOST} aud=\${XSPE_AUDIO_HOST} med=\${XSPE_MEDIA_HOST} net=\${XSPE_NET_HOST} file=\${XSPE_FILE_HOST} wait=\${XSPE_WAIT_HOST}\")
")

set(fake_sdl_inc ${OUT}/sdl/include)
set(fake_sdl_lib ${OUT}/sdl/libSDL3.a)
file(MAKE_DIRECTORY ${fake_sdl_inc}/SDL3)
file(WRITE ${fake_sdl_inc}/SDL3/SDL.h "")
file(WRITE ${fake_sdl_lib} "")

set(failed "")
macro(check_hosts name args want)
    set(dir ${OUT}/${name})
    file(REMOVE_RECURSE ${dir})
    file(MAKE_DIRECTORY ${dir})
    execute_process(COMMAND ${CMAKE_COMMAND} -E env --unset=DISPLAY --unset=WAYLAND_DISPLAY
            ${CMAKE_COMMAND} -S ${proj} -B ${dir} -DXSPE_SRC=${SRC} ${args}
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
    set(all "${out}${err}")
    if(NOT rc EQUAL 0)
        string(APPEND failed "\n  ${name}: configure failed (${rc}): ${all}")
    elseif(NOT all MATCHES "${want}")
        string(APPEND failed "\n  ${name}: missing \"${want}\" in:\n${all}")
    elseif(NOT all MATCHES "CACHE: win=auto in=auto aud=auto med=auto net=auto file=auto wait=auto")
        string(APPEND failed "\n  ${name}: defaults are not all auto:\n${all}")
    endif()
    message(STATUS "${name}: ok")
endmacro()

# a configure that must stop, saying WANT (its line breaks read as spaces)
macro(check_refused name args want)
    set(dir ${OUT}/${name})
    file(REMOVE_RECURSE ${dir})
    file(MAKE_DIRECTORY ${dir})
    execute_process(COMMAND ${CMAKE_COMMAND} -E env --unset=DISPLAY --unset=WAYLAND_DISPLAY
            ${CMAKE_COMMAND} -S ${proj} -B ${dir} -DXSPE_SRC=${SRC} ${args}
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
    string(REGEX REPLACE "[ \n]+" " " all "${out}${err}")
    if(rc EQUAL 0)
        string(APPEND failed "\n  ${name}: configured, where \"${want}\" was due")
    elseif(NOT all MATCHES "${want}")
        string(APPEND failed "\n  ${name}: missing \"${want}\" in:\n${all}")
    endif()
    message(STATUS "${name}: refused")
endmacro()

set(no_sdl "-DXSPE_SDL3_INCLUDE=XSPE_SDL3_INCLUDE-NOTFOUND;-DXSPE_SDL3_LIBRARY=XSPE_SDL3_LIBRARY-NOTFOUND")
set(yes_sdl "-DXSPE_SDL3_INCLUDE=${fake_sdl_inc};-DXSPE_SDL3_LIBRARY=${fake_sdl_lib}")
set(fake_wl_lib ${OUT}/wl/libwayland-client.so)
file(MAKE_DIRECTORY ${OUT}/wl)
file(WRITE ${fake_wl_lib} "")
set(no_wl "-DXSPE_WAYLAND_CLIENT_LIB=XSPE_WAYLAND_CLIENT_LIB-NOTFOUND")
set(yes_wl "-DXSPE_WAYLAND_CLIENT_LIB=${fake_wl_lib}")

# FreeBSD native (raw GPU: x11_raw + x11_raw_xi2 + oss + kevent, even when SDL3/Wayland are installed)
check_hosts(fbsd-native
    "-DTEST_SYS=FreeBSD;-DTEST_CPU=x86;-DTEST_GPU=amdgpu;-DTEST_MODEL=native;-DTEST_WIN_MODEL=native;${yes_sdl};${yes_wl}"
    "HOSTS: win=x11_raw in=x11_raw_xi2 aud=oss med=lisp net=sockets file=mmap wait=kevent")

# FreeBSD native with Vulkan: prefers WSI-capable X11 host (x11_xcb/x11_xlib/sdl3) over no-WSI x11_raw
check_hosts(fbsd-native-vk
    "-DTEST_SYS=FreeBSD;-DTEST_CPU=x86;-DTEST_GPU=vk;-DTEST_MODEL=native;-DTEST_WIN_MODEL=native;${yes_sdl}"
    "HOSTS: win=(x11_xcb|x11_xlib|sdl3) in=(x11_xinput|x11_core|sdl3) aud=oss med=lisp net=sockets file=mmap wait=kevent")

# FreeBSD CI (dynamic): sdl3 window+input when SDL3 exists, oss audio (universal on FreeBSD)
check_hosts(fbsd-ci-sdl
    "-DTEST_SYS=FreeBSD;-DTEST_CPU=x86;-DTEST_GPU=vk;-DTEST_MODEL=dynamic;-DTEST_WIN_MODEL=dynamic;${yes_sdl}"
    "HOSTS: win=sdl3 in=sdl3 aud=oss med=lisp net=sockets file=mmap wait=kevent")

# Linux native with Wayland present: prioritizes wayland_raw over X11 on Linux auto (even when SDL3 is installed)
check_hosts(linux-native-wayland
    "-DTEST_SYS=Linux;-DTEST_CPU=x86;-DTEST_GPU=amdgpu;-DTEST_MODEL=native;-DTEST_WIN_MODEL=native;${yes_sdl};${yes_wl}"
    "HOSTS: win=wayland_raw in=(evdev|none) aud=(pipewire|alsa|tinyalsa) med=lisp net=(io_uring_raw|sockets) file=(io_uring_raw|mmap) wait=(io_uring|epoll)")

# Linux native without Wayland library: falls back to x11_raw + x11_raw_xi2
check_hosts(linux-native-nowayland
    "-DTEST_SYS=Linux;-DTEST_CPU=x86;-DTEST_GPU=amdgpu;-DTEST_MODEL=native;-DTEST_WIN_MODEL=native;${yes_sdl};${no_wl}"
    "HOSTS: win=x11_raw in=x11_raw_xi2 aud=(pipewire|alsa|tinyalsa) med=lisp net=(io_uring_raw|sockets) file=(io_uring_raw|mmap) wait=(io_uring|epoll)")

# Linux native with Intel i915 GPU (no Wayland): XSPE_MEDIA_HOST=auto selects native HW MFX (i915) ahead of lisp
check_hosts(linux-native-i915
    "-DTEST_SYS=Linux;-DTEST_CPU=x86;-DTEST_GPU=i915;-DTEST_MODEL=native;-DTEST_WIN_MODEL=native;${yes_sdl};${no_wl}"
    "HOSTS: win=x11_raw in=x11_raw_xi2 aud=(pipewire|alsa|tinyalsa) med=i915 net=(io_uring_raw|sockets) file=(io_uring_raw|mmap) wait=(io_uring|epoll)")

# Linux native with Vulkan: prefers WSI-capable X11 host (x11_xcb/x11_xlib/sdl3) so present.c has a surface
check_hosts(linux-native-vk
    "-DTEST_SYS=Linux;-DTEST_CPU=x86;-DTEST_GPU=vk;-DTEST_MODEL=native;-DTEST_WIN_MODEL=native;${yes_sdl}"
    "HOSTS: win=(x11_xcb|x11_xlib|sdl3) in=(x11_xinput|x11_core|sdl3) aud=(pipewire|alsa|tinyalsa) med=lisp net=(io_uring_raw|sockets) file=(io_uring_raw|mmap) wait=(io_uring|epoll)")

# Linux CI (dynamic) with SDL3: widest coverage (sdl3 window/input/audio, sockets, mmap, poll; never ffmpeg by default)
check_hosts(linux-ci-sdl
    "-DTEST_SYS=Linux;-DTEST_CPU=x86;-DTEST_GPU=vk;-DTEST_MODEL=dynamic;-DTEST_WIN_MODEL=dynamic;${yes_sdl}"
    "HOSTS: win=sdl3 in=sdl3 aud=sdl3 med=lisp net=sockets file=mmap wait=poll")

# Linux CI (dynamic) without SDL3: falls back cleanly to WSI-capable X11 (or x11_raw if no XCB/Xlib) and never fails
check_hosts(linux-ci-nosdl
    "-DTEST_SYS=Linux;-DTEST_CPU=x86;-DTEST_GPU=vk;-DTEST_MODEL=dynamic;-DTEST_WIN_MODEL=dynamic;${no_sdl}"
    "HOSTS: win=(x11_xcb|x11_xlib|x11_raw) in=(x11_xinput|x11_core|x11_raw) aud=(pipewire|pulse|alsa|tinyalsa|none) med=lisp net=sockets file=mmap wait=poll")

# Windows native (dx12): raw Win32 window + rawinput + iocp + wsapoll + native wait
check_hosts(win-native-dx12
    "-DTEST_SYS=Windows;-DTEST_CPU=x86;-DTEST_GPU=dx12;-DTEST_MODEL=native;-DTEST_WIN_MODEL=native;${no_sdl}"
    "HOSTS: win=win_raw in=rawinput_xinput_dll aud=asio med=lisp net=wsapoll file=iocp wait=native")

# Windows CI (vk, with SDL3): widest coverage
check_hosts(win-ci-vk-sdl
    "-DTEST_SYS=Windows;-DTEST_CPU=x86;-DTEST_GPU=vk;-DTEST_MODEL=dynamic;-DTEST_WIN_MODEL=dynamic;${yes_sdl}"
    "HOSTS: win=sdl3 in=sdl3 aud=sdl3 med=lisp net=wsapoll file=iocp wait=native")

# macOS native (mtl with SDL3)
check_hosts(mac-native-mtl
    "-DTEST_SYS=Darwin;-DTEST_CPU=a64;-DTEST_GPU=mtl;-DTEST_MODEL=native;-DTEST_WIN_MODEL=native;${yes_sdl}"
    "HOSTS: win=sdl3 in=sdl3 aud=sdl3 med=lisp net=sockets file=mmap wait=kevent")

# macOS without SDL3: falls back cleanly to none (never ends the build)
check_hosts(mac-native-nosdl
    "-DTEST_SYS=Darwin;-DTEST_CPU=a64;-DTEST_GPU=sw;-DTEST_MODEL=native;-DTEST_WIN_MODEL=native;${no_sdl}"
    "HOSTS: win=none in=none aud=none med=lisp net=sockets file=mmap wait=kevent")

# MS-DOS: direct display, dos input, pcm audio, no media/net, int21 file, native wait
check_hosts(dos-native
    "-DTEST_SYS=Linux;-DTEST_CPU=i386;-DTEST_GPU=sw;-DTEST_MODEL=native;-DTEST_WIN_MODEL=native;-DXSPE_PLATFORM=dos;${no_sdl}"
    "HOSTS: win=none in=dos aud=pcm med=none net=none file=int21 wait=native")

# the PS3's GameOS: its own files and waits; its window through cellGcmSys; the others are declared, not written, so
# auto passes them by, and asked for by name each is refused by its name and its file
set(lv2 "-DTEST_SYS=Linux;-DTEST_CPU=ppc;-DTEST_GPU=sw;-DTEST_MODEL=native;-DTEST_WIN_MODEL=native;-DXSPE_PLATFORM=lv2;${no_sdl}")
check_hosts(lv2-native "${lv2}"
    "HOSTS: win=lv2_gcm in=none aud=none med=lisp net=none file=lv2_fs wait=native")
check_refused(lv2-rsx "${lv2};-DXSPE_WINDOW_HOST=lv2_rsx" "XSPE_WINDOW_HOST=lv2_rsx needs its back end.*winlv2.c")
check_refused(lv2-pad "${lv2};-DXSPE_INPUT_HOST=lv2_pad" "XSPE_INPUT_HOST=lv2_pad needs its back end.*padlv2.c")
check_refused(lv2-audio "${lv2};-DXSPE_AUDIO_HOST=lv2_audio" "XSPE_AUDIO_HOST=lv2_audio needs its back end.*audlv2.c")
check_refused(lv2-threads "${lv2};-DXSPE_THREADS_HOST=ON" "XSPE_PLATFORM=lv2 has no host threads yet")
check_refused(lv2-cpu "${lv2};-DTEST_CPU=x86" "XSPE_PLATFORM=lv2 needs XSPE_HOST=ppc.*not x86")
check_refused(lv2-gpu "${lv2};-DTEST_GPU=vk" "XSPE_PLATFORM=lv2 needs XSPE_GPU=sw, not vk")

# Linux with CMAKE_C_COMPILER_ID=XCC (Wayland present): selects raw wayland_raw (no libwayland linked) + self-contained hosts (pure-Lisp media!)
check_hosts(linux-xcc-raw
    "-DTEST_SYS=Linux;-DTEST_CPU=x86;-DTEST_GPU=amdgpu;-DTEST_MODEL=native;-DTEST_WIN_MODEL=native;-DTEST_CC_ID=XCC;${yes_sdl};${yes_wl}"
    "HOSTS: win=wayland_raw in=(evdev|none) aud=(tinyalsa|oss|none) med=lisp net=(io_uring_raw|sockets) file=(io_uring_raw|mmap) wait=(io_uring|poll)")

# Linux with XSPE_KIT_CC=xcc (dynamic model with SDL3 installed, no Wayland): still resolves exclusively to self-contained backends
check_hosts(linux-kitcc-xcc-raw
    "-DTEST_SYS=Linux;-DTEST_CPU=x86;-DTEST_GPU=sw;-DTEST_MODEL=dynamic;-DTEST_WIN_MODEL=dynamic;-DTEST_KIT_CC=xcc;${yes_sdl};${no_wl}"
    "HOSTS: win=x11_raw in=x11_raw aud=(tinyalsa|oss|none) med=lisp net=sockets file=mmap wait=poll")

if(failed)
    message(FATAL_ERROR "hostauto:${failed}")
endif()
message(STATUS "cmake_host_auto: all 17 platform/model cases and 6 refusals passed")
