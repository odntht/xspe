# The window

## Index

* [The state](#the-state)
* [Back ends](#back-ends)
* [wayland_lease: a connector leased from the compositor](#wayland_lease-a-connector-leased-from-the-compositor)
* [Present paths, copies and latency](#present-paths-copies-and-latency)
* [Blocking points (the calls as a command ISA)](#blocking-points-the-calls-as-a-command-isa)
* [Several screens: the multiplexer](#several-screens-the-multiplexer)
* [Layout](#layout)
* [The direct display (`none`)](#the-direct-display-none)
* [x11_raw: the wire protocol of our own](#x11_raw-the-wire-protocol-of-our-own)
* [wayland_raw: the wire protocol of our own](#wayland_raw-the-wire-protocol-of-our-own)
* [Build-time Wayland facts](#build-time-wayland-facts)
* [Build-time X11 facts](#build-time-x11-facts)
* [Vulkan on x11_raw](#vulkan-on-x11_raw)
* [Scanout buffers](#scanout-buffers)
* [Adding a back end](#adding-a-back-end)
* [Tests](#tests)
* [The frame's deadline wait (docs/hostisa.md)](#the-frames-deadline-wait-docshostisamd)

The abstract window state (src/lib/window.lisp, tools/ctil/resolute/window) is what a run knows of its window(s):
their size in logical units and in pixels, scale and DPI, mode (windowed, full screen, borderless), focus,
minimised, close asked, refresh rate, present mode, cursor hidden or captured, and the events that changed them,
each with its stamp. One back end writes it, chosen when the build is configured (`XSPE_WINDOW_HOST`); the
description and the device layers read it in place. As with the audio and the HID state, the build pays and the
run does not: no back end table, no indirection, only the chosen back end's file compiled in.

## The state

`struct ctil_window_state` (window.h) is a structure of arrays. Each per-window field is an array of `CTIL_WIN_N`
(flags, mode, size, pixels, scale, DPI, refresh, present, resizes, the close/resize/focus stamps, the wants, the
title), so one field of all the windows sits together. `CTIL_WIN_N` is 1 unless the build multiplexes a machine's
screens (below). With 1, `CTIL_WIN_I(w)` folds every index to the constant 0, so the multiplexer leaves no index
and no loop in the code.

- **Events**: the back end calls `win_note(w, kind, arg, ns)`. win_note applies the transition (window.c) and,
  when the event changed something, writes a ring entry: `kind | w << 8`, the argument, the stamp. A ConfigureNotify
  for a move, a repeated close, or a focus that did not change writes nothing. `head` counts every entry. A reader
  keeps its own count, so readers never race each other. The run loop's reader (`window-events`, src/lib/window.lisp)
  counts the entries it lost when it falls more than the ring's 64 entries behind. The close and resize stamps
  also stay in the state, so a lost entry loses no close.
- **Wants**: the run's requests (mode, present mode, cursor, fit to a logical size, title) are inline stores of a
  value plus a serial. The next pump applies them. A pump where nothing changed costs one compare.
- **Stamps** are the back end's monotonic nanoseconds (`host-win-now`). sdl3 uses SDL's own event timestamps. x11
  uses CLOCK_MONOTONIC at the pump that takes the event; X's timestamps are server milliseconds on another clock,
  and not every event carries one. A run that ends on a close says at `--log 1` how long after the close it stopped.
- **The vsync stamp** (`host-win-stamp` with `win-stamp-vsync`, `win-stamp-msc`): where the window system says
  when a shown picture reached the display, the back end records that vblank's time and count. x11_raw, x11_xcb
  and x11_xlib take them from Present's CompleteNotify (UST in microseconds on the server's CLOCK_MONOTONIC, made
  nanoseconds; MSC). It is separate from the event stamps, which stay the pump's CLOCK_MONOTONIC. It writes no
  ring entry (it changes every frame). Where RandR gives no refresh (Xvfb), the refresh is measured from the
  completions (vblanks over time since the window's first) and noted when it moves by more than 1%.
- **The reference** (src/lib/window.lisp) models two windows and the none back end's obedient window system. The
  eval and lowered tests (`window_state`, `lower_window_state`) share one transition script and one golden.

## Back ends

| `XSPE_WINDOW_HOST` | is | file | Vulkan | picture in memory |
|---|---|---|---|---|
| `sdl3` | SDL 3's window | winsdl.c | SDL_Vulkan_CreateSurface | streaming texture, locked |
| `x11_raw` | X11, the wire protocol spoken by us (no Xlib, no XCB) | winxraw.c, xraw.c | none (no WSI): exported dma-bufs, DRI3 + Present | MIT-SHM pixmaps shown by Present |
| `x11_raw_iouring` | X11, the same wire protocol driven by Linux `io_uring` via raw syscalls (`io_uring_setup`, `io_uring_enter`, no liburing) | winxraw.c, xraw.c, unix/uring.h | none (no WSI): exported dma-bufs, DRI3 + Present | MIT-SHM pixmaps shown by Present |
| `x11_xcb` | X11 via XCB | winx11.c | VK_KHR_xcb_surface | MIT-SHM pixmaps shown by Present (else CopyArea) |
| `x11_xlib` | X11 on Xlib's connection, XCB's paths | winxlib.c (winx11.c) | VK_KHR_xlib_surface | as x11_xcb |
| `wayland_raw` | a Wayland xdg_toplevel, the wire protocol spoken by us (no libwayland) | winwlraw.c, wlraw.c | none (no WSI); a GPU's dma-bufs (win_dmabuf_*) | 3 slots of one memfd: a udmabuf through linux-dmabuf (no copy), else wl_shm; scaled by wp_viewporter |
| `wayland_raw_iouring` | a Wayland xdg_toplevel, the same wire protocol and release eventfd driven by Linux `io_uring` via raw syscalls (`io_uring_setup`, `io_uring_enter`, no liburing) | winwlraw.c, wlraw.c, unix/uring.h | none (no WSI); a GPU's dma-bufs (win_dmabuf_*) | as `wayland_raw` |
| `win_raw` | Win32 on its own pump thread | winwin.c | VK_KHR_win32_surface | DIB section |
| `win_gdi` | Win32 with the GDI alone, Windows 95's calls: Windows 98's window (`XSPE_PLATFORM=win32`) | winwin.c (`CTIL_WINDOW_GDI`) | — | DIB section, StretchBlt, no wait |
| `android_sc` | an Android app's window with a child ASurfaceControl (API 29+) | winand.c | VK_KHR_android_surface | the window's buffer, locked; scanout: 3 AHardwareBuffers |
| `android_ndk` | an Android app's ANativeWindow (API 21+) | winand.c | VK_KHR_android_surface | the window's buffer, locked |
| `android_kms` | rooted Android: the display through atomic KMS (API 21+) | winkms.c | — | dumb buffers, also the scanout buffers |
| `android_fbdev` | rooted Android: the framebuffer (every level) | winkms.c | — | the framebuffer, two pages panned |
| `lv2_gcm` | a PS3 under GameOS: the video output, 720p, else 480p, else 576p, the RSX brought up by the firmware's `cellGcmSys` ([ps3-host.md](ps3-host.md)) | winlv2.c, lv2gcm.c | — | main memory, scaled by a whole number into two display buffers in the RSX's memory |
| `lv2_rsx` | the same with LV2's `sys_rsx_*` syscalls and the RSX's commands for a flip, no `cellGcmSys` | winlv2.c, lv2rsx.c | — | as lv2_gcm |
| `wayland_lease` | a connector leased from the Wayland compositor (wp_drm_lease_device_v1), through atomic KMS, else wayland_raw's window (Linux) | winlease.c, wllease.c, winkms.c, kmsat.c, winwlraw.c, wlraw.c | — | dumb buffers on the lease's fd, also the scanout buffers; the toplevel's, as wayland_raw |
| `none` | no window system | window.c | — | the platform's direct display, or the screen's own buffer |
| `auto` | default: raw/lightweight first on native builds (`x11_raw` on Unix/BSD, `wayland_raw` on pure Wayland with a raw/sw GPU, `win_raw` on Windows, `win_gdi` on Windows 98, `sdl3` on Apple, `android` on Android, `none` on DOS), widest coverage (`sdl3` first) on non-native/CI builds, always falling back cleanly to `none` | | | |
| `sdl` | alias: `sdl3` | | | |
| `x11` | alias: `x11_raw`, then `x11_xcb`, then `x11_xlib` | | | |
| `wayland` | alias: `wayland_raw` | | | |
| `win` | alias: `win_raw`, then `win_gdi` (Windows 98) | | | |
| `android` | alias: `android_sc`, `android_ndk` (app); `android_kms`, `android_fbdev` (rooted), by API level | | | |

The rows are `xspe_host_option`'s (cmake/switch.cmake). An alias resolves at configure time to the first
candidate that builds and whose library pkg-config finds, and configure prints the result
(`XSPE_WINDOW_HOST=auto resolves to x11_raw`). A concrete name can always be given. A host that cannot build here
is refused, never swapped. The default is `auto`: on native builds it picks the most raw and lightweight compatible
host (`x11_raw` on Unix/BSD, `wayland_raw` on a pure Wayland session with a raw/sw GPU, `win_raw` on Windows,
`sdl3` on Apple, `android` on Android, `none` on MS-DOS); on non-native/CI builds (`XSPE_BUILD_MODEL` or
`XSPE_WINDOW_MODEL` not `native`) it prefers `sdl3` for maximum runtime coverage and falls back cleanly if SDL 3 is
absent. Metal needs `sdl3`, because its layer is SDL's view.

x11_raw is preferred, then XCB, then Xlib:
- x11_raw allocates nothing per event or reply (XCB mallocs each), keeps every request in our own ring with no
  lock (XCB takes a mutex a call), and never waits inside a library: each wait is one of ours, named below. Its
  extension facts can be baked at build time (below), and the code of an absent extension is not compiled.
- XCB's requests are sent without waiting for their replies, and the replies are taken when wanted (cookies);
  `xcb_poll_for_event` hands over the buffer it read the event into. Each event is still a malloc.
- Xlib's XNextEvent copies every event into the caller's XEvent and keeps its own queue beside the connection's.
  So x11_xlib takes Xlib's connection (XOpenDisplay), the XCB connection under it (XGetXCBConnection), and gives
  the event queue to XCB (XSetEventQueueOwner(XCBOwnsEventQueue)): every path is x11_xcb's (winxlib.c is
  winx11.c with CTIL_WINDOW_X11_XLIB), and Vulkan's surface is VK_KHR_xlib_surface. It is there for a program
  that must hold a Display.

The input back ends follow the window: x11_raw's input reads x11_raw's (or x11_raw_iouring's) connection, XCB's input (x11_xinput,
x11_core) the XCB connection of x11_xcb or x11_xlib. Configure refuses the other pairs (docs/hid.md).

## wayland_lease: a connector leased from the compositor

`XSPE_WINDOW_HOST=wayland_lease` shows the picture full screen on a connector that the Wayland compositor leases
to us [DRMLEASE], and where it leases nothing, in a window of the compositor, as wayland_raw. It is never
chosen by an alias: give it by name. The KMS part is android_kms's (winkms.c, on kmsat.c's core): atomic commits
of dumb buffers, the flip event read in the pump, the vsync stamps from the flip and sequence events. Only the DRM
fd comes from elsewhere: wllease.c asks the compositor for it, on wayland_raw's connection.

- **A way of the solver's.** src/hostisa/window/wayland_lease.lisp extends wayland_raw.lisp with the choice
  `display`: `lease` needs `:wl-drm-lease` (tools/wlprobe: a lease device that offers a connector), `toplevel`
  is the floor. A native build bakes the probe's choice: `toplevel` compiles no KMS and binds no lease device,
  and `lease` refuses a compositor that offers no connector, or a lease that fails. A dynamic build chooses at
  the connect (the connector that `--wl-lease` names must be offered), and takes the toplevel when the lease
  fails at the open; each fallback is said once. winlease.c is one unit: winwlraw.c and winkms.c with their
  window API renamed, and each call sent to the way's.

- **The session is not touched.** We never open a card: the compositor stays the DRM master. A compositor offers
  for lease only connectors that it does not show its desktop on (a head-mounted display, or one that its
  configuration sets aside) *(unverified: wlroots's rule, from memory)*. The lease's fd sees only the leased
  connector, its CRTC and its planes: the kernel refuses an ioctl on any other object.
- **The connector**: `--wl-lease` names it (as the compositor names it, DP-2); else the first one offered. A
  name not offered, a compositor with no lease device, or no connector to lease, is said, with the names
  offered: then the toplevel, or a refusal where the build chose the lease.
- **The lease**: create_lease_request, request_connector, submit, then lease_fd, waited for 2 s at most. finished
  (refused) is said. During the run, finished (the compositor took the connector back) closes the window, said
  once. At the close, the lease is destroyed: the connector goes back to the compositor.
- **Not here yet**: input (none or evdev, as wayland_raw), more than one window, Vulkan (no WSI).

`window_wayland_lease` runs it against servers of ours: the connector that `--wl-lease` names is asked for,
the lease fd is taken and given to KMS (which refuses /dev/null, as there is no device in the test), and the lease
and the connectors are destroyed. After that, a refused lease, a name not offered and no lease device, the run
opens a toplevel and shows a picture in it. `window_wayland_leasebaked` (a build of `lease`) refuses each of the
four cases, and `window_wayland_leasefloor` (a build of `toplevel`) binds no lease device and opens the toplevel.
`window_wayland_probe` checks the probe's `:wl-drm-lease`. The KMS
commits on a real lease are not tested: no test may lease a connector of this machine's compositor.

## Present paths, copies and latency

| path | CPU copies | GPU/server copies | waits |
|---|---|---|---|
| Vulkan, FIFO ("copied") | 0 | 2: the presenter's blit into its show image, then the show thread's copy into the swapchain image | a vblank, on the show thread |
| Vulkan, MAILBOX or IMMEDIATE ("direct") | 0 | 1: the presenter's blit straight into the acquired swapchain image | none: the acquire's timeout is 0, and a frame with no free image is not shown |
| sdl3, picture | 0: the stores go into the locked texture | 1: the texture's upload (SDL or the driver), plus the scaling draw | SDL_RenderPresent with vsync: a vblank |
| x11_raw, x11_xcb, x11_xlib, picture, Present | 0: the stores go into the SHM segment | 1: Present's copy at the vblank (the server's; a flip where it can), +1 for RENDER's Composite into a window-sized pixmap when scaled (+1 with a compositor) | none at the show; at the next begin, only when both segments are still held (no IdleNotify yet: the display's pace) |
| x11_raw, x11_xcb, picture, no Present | 0 | 1: CopyArea, or Composite when scaled | at the next begin, only when both segments are in flight (GetInputFocus's reply) |
| x11_raw, Vulkan (DRI3) | 0 | 0 past the frame's own: the GPU writes the exported image the server shows | the acquire sync file, before the PresentPixmap; a buffer's IdleNotify before it is written again |
| none, offscreen (`--headless`, `--shot`) | 0: the screen's own buffer | — | none |
| win_raw, picture | 0: the stores go into the DIB section | 1: StretchBlt to the window (the compositor's copy after it) | `D3DKMTWaitForVerticalBlankEvent` (fallback `DwmFlush`) under FIFO, else none |
| win_gdi, picture | 0: the stores go into the DIB section | 1: StretchBlt to the window | none: no compositor and no vblank (the schedule paces) |
| none, MS-DOS VBE | 0: the stores go into the linear framebuffer | — | none (no flip: the stores can tear) |
| wayland_raw, display memory in place (`guest` `dmabuf`) | 0: the compositor samples the guest's display buffer, a udmabuf of guest memory's own pages | 0 past the compositor's own (a flip where it can scan the buffer out) | none: a buffer that the window holds still is not shown in place, and that frame is copied (counted, said once) |

**The present copy.** Under FIFO the frame blits into a show image, and the show thread acquires, copies and
presents, so the frame never waits for a vblank. Under MAILBOX or IMMEDIATE on every window (`P.direct`), where the
build's table did not price the copied path better (`HOSTISA_VULKAN_PATH`, docs/hostisa.md: on a lavapipe build
it does, and the frames are copied, said once; a device with no measured paths keeps this path, said once), the frame
acquires each window's image with a timeout of 0, blits into it in the frame's command buffer, and presents all the
windows with one vkQueuePresentKHR on the frame's thread. A window with no free image skips that frame (counted).
`--present-timing 1` prints, at the end, the time from the frame's end to the present's return, average and
most, and the path ("direct" or "copied"). [VK-WSI]

**Display memory in place.** A machine names the guest memory that holds its display buffers with
`host-fmem-display` (src/core/mem.lisp: the PS3's RSX local memory, at boot and again after a state load). Where
the build can show it in place, the unix resolute backs that range with a sealed memfd (MFD_ALLOW_SEALING,
F_SEAL_SHRINK [LNXFCNTL]) mapped shared, as `host-fmem-share` does. The presenter then shows a flipped buffer with
`host-scr-guest`: the screen makes a udmabuf of the buffer's pages, page-aligned with the buffer's offset in it
[UDMABUF], and the window imports it once (linux-dmabuf, the buffer's DRM format: the PS3's X8R8G8B8 is
DRM_FORMAT_BGRX8888 [DRMFOURCC], the machine's `XSPE_MACHINE_DISPLAY_FOURCC`, which the build gives the Lisp as
`:display-fourcc`). Each later flip of that buffer is a commit, with no copy. A buffer is imported
again only when it moves, or when guest memory is mapped again (`host-fmem-gen`). `host-scr-guest-held` tells the
guest when the window gave a buffer back. A buffer that the window still holds is not shown in place: the caller
copies that frame, counted and said once. The way is the window's `guest` choice (docs/hostisa.md): `dmabuf` needs
the facts `:udmabuf` and `:wl-dmabuf-display-linear`, `copy` is the floor.

The window is then the display, so the guest's flip is done when the window takes it: when it gives back the buffer
shown before (until then it may read that buffer, and the game must not write it). The RSX's flip sets
`rsx-flip-latch` (src/isa/rsx/nv406e.lisp), and the flip is done (`rsx-flip-done`: the flip status, label 1, the flip
handler) at the first vblank after the release. A flip waits at most 6 vblanks: a window can hold a buffer as long
as it wants (a hidden surface is not drawn). After that, the flip is done anyway, counted and said once. A flip
before the last one was taken completes the last one first. Test: `rsx_latch`. A dynamic build checks /dev/udmabuf when the machine
declares its display memory. Only a build of one window has this way. A multiplexer's windows show pictures.

The sw rasterizer's flip stores each pixel through `host-scr-put`, an inline store into the back end's memory in
its pixel order (`CTIL_WIN_PIC`: B G R X for X11 and Win32 DIBs, R G B A for SDL). The swizzle happens at the
store, with no pass of its own and no picture of its own.

## Blocking points (the calls as a command ISA)

Each window-system call is kept separate, and whether it blocks is explicit, so a build-time scheduler can order
the calls later (docs/hostisa.md on branch cmdisa: a back end's calls as priced commands, in
`src/hostisa/window/<host>.lisp`).
The table lists every call that can wait and what it waits on. All other calls only issue.

| back end | call | waits on | when |
|---|---|---|---|
| all | `win_pump` | nothing (non-blocking drain) | each frame / poll |
| x11_raw | `xr_connect` | the socket's connect, the setup reply (a round trip) | the first `win_open` |
| x11_raw | the atoms (`xr_wait`) | one round trip; with the facts dynamic, the same one as the facts' first | the first `win_open` |
| x11_raw | `xr_query_facts` (dynamic only) | two round trips: the QueryExtensions, then the versions, RandR's modes, RENDER's formats, BIG-REQUESTS | the first `win_open` |
| x11_raw | `_NET_SUPPORTING_WM_CHECK` | its reply, only for a window opened full screen | `win_open` |
| x11_raw | `win_pic_begin` (`pic_wait`) | the IdleNotify of the older picture (or its GetInputFocus without Present), only when both are held | each picture: the display's pace |
| x11_raw | `pic_free` | a round trip before `shmdt` | a size change, a close |
| x11_raw | `xr_req` (`xr_room`) | POLLOUT, only when the 256 KiB ring is full and the server takes nothing | never in practice |
| x11_raw | `win_dmabuf_show` | the acquire sync file (poll), then the buffer's IdleNotify if it is still held | each GPU frame |
| x11_raw | `xr_flush`, `xr_read`, every request, `_NET_WM_STATE`'s GetProperty, RandR's resources on a change | nothing: issues, and completions taken by the pump | |
| x11_xcb, x11_xlib | `xcb_connect` / `XOpenDisplay`, the atoms, `_NET_SUPPORTING_WM_CHECK`, Render's formats (dynamic only), XCB's own QueryExtension the first time each extension's request is made | round trips | the first `win_open` |
| x11_xcb, x11_xlib | RandR `get_screen_resources_current` | a round trip | open (dynamic only), and on RRScreenChangeNotify |
| x11_xcb, x11_xlib | `read_state` (`_NET_WM_STATE`) | a round trip | a PropertyNotify of that atom |
| x11_xcb, x11_xlib | `win_pic_begin` | the older show's IdleNotify (Present) or GetInputFocus reply | only when both segments are held |
| x11_xcb, x11_xlib | `pic_free` | a round trip before `shmdt` | a size change, a close |
| android_* | see [docs/android.md](android.md#blocking-points) | the transaction's OnComplete (android_sc), a free buffer (android_ndk's lock), a pending flip (android_kms), the vblank (android_fbdev's pan) | per show |
| lv2_gcm, lv2_rsx | `win_pic_show` (`lw_wait`) | the flip before it, a second at most, said when it is late | each picture: the display's pace |
| lv2_gcm, lv2_rsx | `win_open` (`lw_configure`) | the video output on again after its mode is set, a second at most | the first `win_open` |
| sdl3 | `SDL_RenderPresent` with vsync | the vblank | each picture shown |
| sdl3 | SDL's own Win32 move/size loop | the user's drag (DefWindowProc's modal loop) | on Windows only |
| Vulkan, copied (FIFO) | `vkAcquireNextImageKHR`, `vkQueuePresentKHR` | the present mode | the show thread, not the run's |
| Vulkan, direct (MAILBOX, IMMEDIATE) | `vkAcquireNextImageKHR` (timeout 0) | nothing: VK_NOT_READY skips the frame | the frame's thread |
| Vulkan, direct | `vkQueuePresentKHR` | the driver's queue submission (no vblank in these modes) | the frame's thread, once for all windows |
| win_raw | `win_open`, `win_close` | the pump thread's answer (the window made or destroyed) | open and close only |
| win_raw | the pump thread's `GetMessage` | the next message | the pump thread only: DefWindowProc's modal move/size loop (SC_MOVE, SC_SIZE) also blocks only that thread [W32-SIZEMOVE] |
| win_raw | `win_pic_show` under FIFO | `D3DKMTWaitForVerticalBlankEvent` on the output's adapter (fallback `DwmFlush` [W32-DWM]) | each picture shown |
| MS-DOS VBE | X_VBE (the loader's real-mode int 10h 4F00/4F01/4F02) | the BIOS | the first picture, and a size change |

**x11_raw as a command ISA.** Every request is an issue: `xr_req` encodes it into the ring and returns at once, and
`X.seq` is the 32-bit sequence number its answer will carry. A request with a reply also calls `xr_expect(kind,
arg)`, a row of the pending table. Every reply, event and error is a completion: `xr_read` parses it in place and
widens its 16-bit sequence against the last issued (fewer than 65536 requests are ever in flight). Replies and
errors find their row in order, with no search; events go to the window's handler, and device events go to the
input back end. `X.issued` and `X.completed` count both sides. The issues of a frame are: PresentPixmap (with its
target MSC), RENDER's SetPictureTransform + Composite when scaled, the wants' ConfigureWindow / SendEvent /
ChangeWindowAttributes / XFIXES Hide/ShowCursor / GrabPointer, the title's ChangeProperty, and one `xr_flush` (one
`sendmsg`). The completions of a frame are: CompleteNotify (the vsync stamp), IdleNotify (a segment free), the
window's events and the device events. The waits are the table's. The connection's fd
(`win_native(w, CTIL_WIN_NATIVE_FD)`, the fd + 1) lets the frame loop put it in its one `kevent` with its other
fds and the next deadline; x11_xcb and x11_xlib give theirs the same way.

The per-frame order (pump, wants, title, begin, stores, show) belongs to the callers: the screen resolute and
present.c. It is not fixed inside the back ends. Each step is its own entry point.

## Several screens: the multiplexer

A machine declares its screens in its machine.cmake: `XSPE_MACHINE_SCREENS` (2 for nds and ctr) and
`XSPE_MACHINE_SCREEN_RECTS`, each screen's place in its native picture (nds `0,0,256,192;0,192,256,192`, ctr
`0,0,400,240;40,240,320,240`). These give `CTIL_SCREENS` and `CTIL_SCREEN_RECTS` in every build of the machine.
`XSPE_WINDOW_MUX` defaults to on for these machines and off for the rest. When it is on with a window system,
`CTIL_WIN_N` is the screen count and the `window-mux` build switch is on. Each window has its own slot of the
state. They share the one non-blocking pump, and the ring tells their events apart by the window bits.
- **Closing any window ends the run** (the user's decision): `window-events` treats any window's close as the
  run's.
- **Present targets**: each window has its own target. present.c has a surface and a swapchain for each window,
  with one acquire and one present for all of them. screen.c has a picture for each window (an SHM pair, a
  texture, a DIB section); the stores go into each window's memory by spans (one per screen).
- **With mux off, or on none**: one picture holds all the screens, arranged as the layout says (below).
- **The mouse as a touch panel**: `win_point` turns a window's pixel into a place in the native picture, through
  whichever window and layout shows that screen. hidsdl.c and hidraw.c use it.

## Layout

The arrangement of the screens is picked at run time from the display's usable area (`win_display`: SDL's usable
bounds, Win32's work area, X11's primary RandR CRTC, the loader's VBE modes on MS-DOS).
- **The candidates**: native (the machine's own rectangles), row (side by side, centred vertically) and column
  (stacked, centred horizontally).
- **The pick**: the arrangement with the largest integer scale that fits on the display. When no arrangement fits
  at scale 1, the largest fractional scale wins. On a tie, native wins. With the display unknown, native.
- **Asked for**: `--screens native`, `row` or `column` takes that arrangement on every display.
- **Where it is used**: a multiplexer's windows are placed by it (`win_place`, centred on the display) when no
  window manager places them. With one picture (mux off, or a host without windows: MS-DOS VBE, UEFI GOP later),
  the screens are stitched into that picture by it. On MS-DOS each arrangement is tried against its smallest VBE
  mode, and the largest fill wins.
- **The presenters**: each screen is scaled by the arrangement's integer scale (NEAREST), or by its fraction
  (LINEAR) when it is less than 1. The rest of the window is black.
- **The run says it** on stderr, once: `window: 2 screens in N windows, layout K WxH (display DWxDH, scale S): ...`.

## The direct display (`none`)

On a platform without a window system, a picture in memory is the platform's own framebuffer.

- **MS-DOS (done for XSPE_GPU=sw, `CTIL_DOS_VBE`)**: tools/ctil/resolute/dos/dosscr.c [VBE3].
  - The loader's X_VBE (tools/dosload/dosload.S) takes a size, reads the VBE 2.0+ modes (4F00h, 4F01h), and keeps
    the smallest linear-framebuffer mode of direct colour that holds it: 32 bpp before 16, 16 before 15. It sets
    the mode (4F02h with bit 14) and gives back the physical base, the pitch, the size and the depth. At the end
    the loader sets text mode 03h again.
  - The resolute maps the framebuffer uncached (X_MAPPHYS), clears it, and places each screen per the layout
    (centred). The rasterizer's stores go straight into it, packed to 565 or 555 at the store when the depth is
    16 or 15. There is no intermediate picture.
  - **Not done: the banked window** (VBE 1.2, 4F05h). Every store would need a bank check and a switch through
    int 10h or the window function, which is a per-pixel cost. A card without a VBE 2.0 linear framebuffer (the
    486 board's GD5430) shows no picture, and the run says so once.
  - **Not done: the flip** (4F07h at the vertical retrace). The stores go into the shown page, so they can tear.
- **UEFI GOP (not built)**: the same resolute with the GOP's base, pitch and format in place of X_VBE's. Where the
  firmware has several GOP framebuffers, one per window; otherwise one, arranged by the layout.
- **Headless and `--shot`** use the screen's malloc'd buffer on every back end.

## x11_raw: the wire protocol of our own

xraw.c speaks the X11 protocol [XPROTO] on the socket. winxraw.c is the window on it, and hidxraw.c is the input.

- **The connection**: DISPLAY's `[host]:n[.s]`. With no host or `unix`, the Unix socket `/tmp/.X11-unix/Xn`;
  otherwise TCP to port 6000 + n, with TCP_NODELAY. The authority is the MIT-MAGIC-COOKIE-1 record of XAUTHORITY
  (or ~/.Xauthority) for the family and address: FamilyLocal with the host's name for a local connection,
  FamilyInternet with the address for TCP, and FamilyWild for any. The byte order is the host's, so every field
  after the setup is native.
- **Sending**: a 256 KiB ring, preallocated. A request is encoded in place (`xr_req`: opcode, data byte, length).
  `xr_flush` sends the unsent bytes in one non-blocking `sendmsg`, and what the socket does not take stays. fds
  (DRI3's dma-bufs) ride as SCM_RIGHTS with the first unsent byte.
- **Receiving**: a 256 KiB buffer that grows only once, for a reply larger than it. `xr_read` takes what the socket
  has, and dispatches every complete packet (32 bytes, or 32 + 4 x length for a reply or a GenericEvent) in place.
- **Extensions**: BIG-REQUESTS (enabled per connection), MIT-SHM, Present, RANDR, XFIXES (Hide/ShowCursor),
  XInputExtension (XI2's raw events, for the input), DRI3, RENDER (scaling).

- **x11_raw_iouring** (Linux, `XSPE_WINDOW_HOST=x11_raw_iouring`): the same wire protocol and request/receive
  buffers (`winxraw.c`, `xraw.c`), with every socket operation and wait driven through a dedicated `io_uring`
  opened by raw Linux syscalls (`unix/uring.h`: `__NR_io_uring_setup`, `__NR_io_uring_enter`, no `liburing`):
  - Setup uses `IORING_OP_CONNECT`, `IORING_OP_SEND` and `IORING_OP_RECV`.
  - Steady-state flushes submit `IORING_OP_SENDMSG` (with `SCM_RIGHTS` fds held alive until CQE completion) without
    blocking.
  - Receiving keeps an asynchronous `IORING_OP_RECV` armed into the receive buffer, so an idle `xr_read()` reaps
    zero completions with zero syscalls, and `win_native(w, CTIL_WIN_NATIVE_FD)` returns the ring's fd (which
    becomes `POLLIN`-readable as soon as any CQE arrives).
  - Blocking waits (`xr_wait`, `xr_room`, `pic_wait`, `win_dmabuf_show`) use `IORING_OP_TIMEOUT` /
    `IORING_OP_TIMEOUT_REMOVE` instead of `poll(2)`, and DRI3 acquire fences wait via linked `IORING_OP_POLL_ADD` +
    `IORING_OP_LINK_TIMEOUT`.
  - Gated at configure on Linux, `<linux/io_uring.h>`, and `kernel.io_uring_disabled` 0 on native builds (matching
    `XSPE_NET_HOST=io_uring_raw` and `XSPE_FILE_HOST=io_uring_raw`). If the kernel or a seccomp filter refuses
    `io_uring_setup` at run time, the refusal is reported once and the connection fails without falling back.
  - Chosen explicitly by name (not by `auto` or `x11`), and pairs with the `x11_raw*` input back ends.

**Pictures** are two MIT-SHM pixmaps a window. A picture of the window's size is shown by PresentPixmap. When the
sizes differ, it is first composited by RENDER (nearest) into a window-sized pixmap of its own, and that pixmap is
presented. The target MSC follows the present mode:
- FIFO: the vblank after the last target and after the last completed, so each picture gets its own;
- MAILBOX: 0, the next vblank, where a newer request replaces an older one;
- IMMEDIATE: PresentOptionAsync.

A segment is free again at the IdleNotify of the pixmap it was shown through. Without Present, the show is
CopyArea / Composite into the window, and a GetInputFocus reply is the free signal, as x11_xcb did before Present.

## wayland_raw: the wire protocol of our own

wlraw.c speaks the Wayland protocol [WAYLAND] on the socket, and winwlraw.c is the window on it, an xdg_toplevel
[XDGSHELL]. No library: a Unix socket with SCM_RIGHTS, and a memfd (else a POSIX shared memory object).

- **The connection**: WAYLAND_SOCKET (an fd already connected; unset once taken), else WAYLAND_DISPLAY (an absolute
  path, or a name in XDG_RUNTIME_DIR). One round trip for the globals (wl_display.sync) and one for their first
  events. It binds wl_compositor 4, wl_shm, xdg_wm_base, the first wl_output (its current mode: the display's size
  and the refresh), and wp_presentation and wp_viewporter where they are. It also binds the globals of the ways that
  the build compiled (below), and reads zwp_linux_dmabuf_v1's default feedback. A compositor without the first
  three is refused, with a message.
- **Sending**: a 64 KiB buffer; a request is written in place (`wl_req`), and `wl_flush` sends it with its fds.
- **Receiving**: `wl_read` takes what the socket has without a wait, and hands each whole message on in place.
- **Pictures**: three slots a window in one memfd, made at the window's open at the display's size (3840 x 2160
  when the output gives none). XRGB8888 (B G R X in memory, as x11_raw's). A size change makes only new wl_buffer
  objects, no memory. A show is attach, damage_buffer, a presentation feedback and commit. The viewport scales a
  picture to the window when the sizes differ. A slot is free again at its wl_buffer.release. When the compositor
  holds all three, the picture is dropped and counted: never a wait. A picture larger than the window's memory is
  refused and counted. The counts are said at the disconnect.
- **Stamps**: wp_presentation_feedback.presented gives the vblank's time (CLOCK_MONOTONIC, from clock_id) and its
  sequence, as Present's CompleteNotify does on X11.
- **Round trips**: the globals, and a window's first configure at its open, with the dma-buf probe. None in a
  frame.
- **The ways** (src/hostisa/window/wayland_raw.lisp, `:choices`): each thing that the compositor or the kernel can
  do in more than one way is a choice of the solver (src/isel/hostisa.lisp, `hostisa-choose`). The price is
  lexicographic: (refuses, copies, degrades, polls, the declaration's order). Each choice has a floor that needs no
  fact. With the window model native, tools/wlprobe gives the facts at configure (below) and the kit has only the
  ways chosen (`HOSTISA_WAYLAND_RAW_<CHOICE>`, a constant). If the compositor of the run does not have a fact that
  the build baked, the connect is refused, with the way out. With the model dynamic, every way is compiled and the
  run takes the cheapest way whose facts it finds at the connect.
  - picture: `dmabuf` (the window's memfd as a udmabuf, each slot a zwp_linux_dmabuf_v1 buffer, XR24 LINEAR: the
    compositor samples our pages, no copy; CPU writes in DMA_BUF_IOCTL_SYNC brackets) or `shm` (one copy: the
    compositor's upload). At the open, two `create` requests (rows of 260 and of 256 bytes) find the compositor's
    pitch rule. A width that it refuses shows through wl_shm, said.
  - latch, for a GPU's dma-buf with a fence: `syncobj` (an acquire point on a linux-drm-syncobj timeline of ours:
    the sync file imported, then moved onto the point), `import` (the fence put into the dma-buf,
    DMA_BUF_IOCTL_IMPORT_SYNC_FILE: the compositor's implicit sync waits) or `none` (such a show is refused). We
    never wait for the fence.
  - release, with the syncobj latch: `eventfd` (each release point signals an eventfd, DRM_IOCTL_SYNCOBJ_EVENTFD;
    the eventfd and the connection are in one epoll fd, which `win_native` gives the frame loop, so a release wakes
    the loop's one wait, the pump drains it, and win_dmabuf_idle reads a flag) or `query` (SYNCOBJ_QUERY at each
    idle check: it polls).
  - fifo: `barrier` (wp_fifo_v1: wait_barrier and set_barrier on each commit) or `mailbox` (FIFO is shown as
    mailbox, said). tearing: `hint` (IMMEDIATE by the async hint) or `vsync`. timing: `timer`
    (wp_commit_timer_v1: the commit not applied before the vblank that the frame aims at, `frame_aimed`) or `none`.
- **Several screens** (the multiplexer, `CTIL_WIN_N` > 1): each window is a toplevel of its own on the one
  connection. It has its own surface, pictures, viewport, configures and presentation stamps. The pump, the
  feedback ring and the globals are shared. A client cannot place a toplevel [XDGSHELL], so the compositor places
  them, and `win_place` is not used. A window's close sets CLOSE on that window only (window-events ends the run).
  The direct paths (a dma-buf of the GPU, scanout) are for a build of one window only (`WL_DIRECT`, a constant of
  the build). A multiplexer's windows show through pictures in memory, and the build says so one time. A build of
  one window pays nothing for the multiplexer: each loop over the windows has the constant 1.

- **wayland_raw_iouring** (Linux, `XSPE_WINDOW_HOST=wayland_raw_iouring`): the same wire protocol, buffers and
  solver ways (`src/hostisa/window/wayland_raw_iouring.lisp`, extending `wayland_raw.lisp`), with every socket
  operation, wait, and optional syncobj release eventfd read driven through a dedicated `io_uring` opened by raw
  Linux syscalls (`unix/uring.h`: `__NR_io_uring_setup`, `__NR_io_uring_enter`, no `liburing`):
  - Connecting by socket path uses `IORING_OP_CONNECT` (`WAYLAND_SOCKET` adopts the passed fd).
  - Flushes submit non-blocking `IORING_OP_SENDMSG` with `SCM_RIGHTS` fds held alive until CQE completion.
  - Receiving keeps an asynchronous `IORING_OP_RECVMSG` (`MSG_CMSG_CLOEXEC`) armed into the receive buffer so an
    idle `wl_read()` makes zero syscalls.
  - Round-trip and configure waits use `IORING_OP_TIMEOUT` / `IORING_OP_TIMEOUT_REMOVE` instead of `poll(2)`.
  - The DRM syncobj release eventfd (`release` `eventfd` way) is watched via an armed `IORING_OP_READ` on the
    same ring instead of `epoll_create1`, so `win_native(w, CTIL_WIN_NATIVE_FD)` returns `WL.ring.fd` for both
    Wayland messages and GPU buffer releases with zero syscalls on idle pumps.
  - Gated at configure on Linux, `<linux/io_uring.h>`, and `kernel.io_uring_disabled` 0 on native builds. If the
    kernel or a seccomp filter refuses `io_uring_setup` at run time, the refusal is reported once and the
    connection fails without falling back. Chosen explicitly by name (not by `auto` or `wayland`).

It does not interfere with the session: it binds nothing that changes another client (no layer shell, no output
management, no screen capture), and its window is a toplevel as any client's.

What it does not do yet, each refused and said once:
- **Scanout**: win_scanout_show must give the release fence of the buffer before it, and the compositor does not
  give it at the show. A GPU host's dma-bufs go through win_dmabuf_* (an idle check, no fence). win_dmabuf_present
  is refused: win_dmabuf_import makes each buffer once. Configure refuses wayland_raw with Vulkan, Metal or
  Direct3D 12.
- **Vulkan**: no WSI. VK_KHR_wayland_surface takes libwayland-client's wl_display and wl_surface.
- **Input**: no wl_seat. The input default is none with wayland_raw, and configure refuses an input host that
  reads another window (only none and evdev are taken).
- **The scale**: the buffer scale is 1.

## Build-time Wayland facts

With the window build model native and the window host wayland_raw, configure probes the compositor
(cmake/wlprobe.cmake, tools/wlprobe): `XSPE_WAYLAND_DISPLAY` (a name in XDG_RUNTIME_DIR or a path), else
`WAYLAND_DISPLAY`. The probe binds globals, reads the dma-buf feedback and disconnects; it makes no surface. It
also asks the kernel: /dev/udmabuf, the dma-buf sync file ioctls, and the timeline syncobjs and the syncobj eventfd
of the feedback's main device. The machine's display format (`XSPE_MACHINE_DISPLAY_FOURCC` in its machine.cmake,
BX24 for the PS3) is given to the probe, which reports `:wl-dmabuf-display-linear` when that format with the
modifier LINEAR is in a tranche of the feedback. The `guest` way needs that fact. Its facts become
`XSPE_WINDOW_FACTS`, from which the solver chooses the ways. With no compositor named, the facts are `:dynamic` and
the configure says so. A compositor named that cannot be probed is an error that gives the way out. It is probed
again when the display, the display format, wlprobe.c or wlraw.c changes.

## Build-time X11 facts

With the window build model native (`XSPE_WINDOW_MODEL=native`, the default of `XSPE_BUILD_MODEL=native`;
docs/build-models.md), configure probes the target X server and the kit bakes what it
finds:
- **The target**: `XSPE_X11_DISPLAY`, else `DISPLAY`. With neither (a headless machine, CI) the tree's facts are
  dynamic, as with `XSPE_WINDOW_MODEL=dynamic`, and the configure says so; a server named that cannot be probed is an
  error.
- **The probe**: tools/x11probe, xraw.c's own code. It opens no window: it connects, asks and disconnects.
- **What is baked** (`<build>/gen/x11facts.h`):
  - each extension's presence, major opcode, first event, first error and agreed version;
  - the vendor and release;
  - the root visual and depth, and depth 24's pixmap format;
  - RandR's refresh;
  - RENDER's format of the root visual;
  - BIG-REQUESTS' maximum.
- **When it probes again**: when the display, the probe or xraw.c changes, or the file is deleted.

The C sees `KIT_MODEL_WINDOW_DYNAMIC` 0 (native) or 1 (dynamic). xfacts.h has one `struct xraw_facts` either way:
- **native**: a const struct initialised from the header. `XRAW_CAN(EXT)` is a constant, so the code of an absent
  extension is not compiled.
- **dynamic**: a variable filled at run time.

The ON/OFF paths share every field name, so the struct can move into the shared build-model mechanism.

| | native (`XSPE_WINDOW_MODEL=native`) | dynamic (`XSPE_WINDOW_MODEL=dynamic`: CI, a build for another machine) |
|---|---|---|
| x11_raw at start | the setup, the atoms: 1 round trip after the setup | the setup, then 2 (the atoms ride with the first) |
| the check | folded into the setup reply read anyway: the vendor, the release, the root visual and depth must be the probed ones, else the connection is refused and the message says how to rebuild. The version requests a connection needs anyway (XIQueryVersion, XFixesQueryVersion, BigReqEnable) are issued with the baked opcodes and never waited for. Their replies are compared when they come, and an error against a baked opcode refuses the connection too | every fact asked, every extension's code compiled and tested by its presence |
| x11_xcb, x11_xlib | RENDER's format and RandR's refresh baked: their two round trips at the first open are gone (XCB still sends its own QueryExtension) | as before |

An x11_raw_xi2 build against a probed server without XI 2.0 is refused at configure.

Measured on the tests' Xvfb (xorg-vfbserver 21.1.26): x11probe finds BIG-REQUESTS, MIT-SHM 1.2, Present 1.2, RANDR
1.6, XFIXES 6.0, XInputExtension 2.4 and RENDER 0.11, and no DRI3. RandR's refresh is 0 there (its mode has no dot
clock); the completions measure Xvfb's timer at 58 to 64 Hz.

## Vulkan on x11_raw

VK_KHR_xcb_surface and VK_KHR_xlib_surface take those libraries' connections, so x11_raw has no WSI surface
(`win_vk_surface` refuses and says so). The GPU host shows its own images instead, with no copy past the frame's
own:

1. **Export** (vulkan/vkdmabuf.c, [VK-DMABUF]): a B8G8R8A8 image with tiling DRM_FORMAT_MODIFIER and the modifier
   list {LINEAR}. Its memory is dedicated and exported as a dma-buf (VK_KHR_external_memory_fd,
   VK_EXT_external_memory_dma_buf, VK_EXT_image_drm_format_modifier). Plane 0's offset and pitch are asked of the
   driver.
2. **Import**: `win_dmabuf_import(w, i, fd, ...)` sends DRI3PixmapFromBuffers with the fd as SCM_RIGHTS (DRI3 1.2;
   PixmapFromBuffer for 1.0, linear only). The result is pixmap i of the window [DRI3PROTO].
3. **Show**: `win_dmabuf_show(w, i, acquire)` takes the frame submit's semaphore exported as a sync file, polls it,
   and sends PresentPixmap. The buffer is held until its IdleNotify (`win_dmabuf_idle`).

Status:
- **What ran**: the import is refused on Xvfb, which has no DRI3 (window_x11_raw_dmabuf).
- **What was only compiled**: the export, the import with DRI3 and the show. lavapipe here has neither
  VK_EXT_external_memory_dma_buf nor VK_EXT_image_drm_format_modifier, and Xvfb has no DRI3. The test runs the
  whole path, with a readback, wherever both exist.
- **Not wired**: the device layer (present.c) does not use it yet. Its show thread would call the X connection
  from a second thread, and xraw.c has no lock (a decision).

## Scanout buffers

`win_scanout_get(w, i, width, height, fourcc, &fd, &stride, &offset)` gives buffer i (0 to 2) of window w as a
dma-buf that the back end owns. `win_scanout_show(w, i, acquire_fence)` shows it once the acquire fence signals
and returns the previous buffer's release fence (or `-1` on deferred back ends where `win_scanout_release(w, i)`
gives buffer i's release fence before reuse). These are for android_kms, the Android SurfaceControl, and i915. Every back end refuses them
for now. x11_raw allocates no buffers (it has no GBM), so on X11 the GPU host exports its own and imports them
(`win_dmabuf_import`, above). `win_dxgi_hwnd` (dx12) and `win_dmabuf_present` are declared and refused outside their back ends.
`win_metal_layer` works on sdl3 on Apple.

## Adding a back end

1. Add a row to `xspe_host_option(XSPE_WINDOW_HOST ...)` in cmake/switch.cmake. Set its availability
   (`XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_<name>`) from a library check, and add it to an alias's candidates if it
   has a generic name.
2. In cmake/window.cmake (`xspe_window_target`), add its file, its `CTIL_WINDOW_<NAME>` and family define, and its
   libraries.
3. In the file, define what window.h's "back end's side" declares:
   - `win_now_ns`, `win_available`, `win_open`, `win_close`, `win_pump`;
   - `win_pic_begin` and `win_pic_show`, `win_native`;
   - `win_vk_extensions` and `win_vk_surface`;
   - the refused hooks.

   The pump must never wait. It calls `win_note_injected()` first, notes events through `win_note`, applies the
   wants once per serial, and gives the title once per title serial.
4. Add the back end to tests/window/tests.cmake's `window_backends`. backend.c runs it with 1 and 2 windows.

## Tests

- `window_state`, `lower_window_state`: the transitions, eval and lowered, one golden.
- `window_x11_raw_{1,2}`, `window_x11_raw_iouring_{1,2}`, `window_x11_xlib_{1,2}`: as x11_xcb's, below. x11_raw
  and x11_raw_iouring run without Vulkan (no WSI); all check Present's completions (the vsync stamp, the MSC rising
  by one a FIFO show) and the connection fd (`X.ring.fd` on x11_raw_iouring).
- `window_x11_{raw,raw_iouring,xcb,xlib}_probe_1`: the same with the facts baked. tools/x11probe runs first on an
  Xvfb of its own; the run is on another, the same server binary. `window_x11_raw_probe_mismatch` and
  `window_x11_raw_iouring_probe_mismatch` bake a wrong release and must be refused at connect, with the message.
- `window_x11_raw_iouring_refuse`: compiles `x11_raw_iouring` and verifies refusal under a seccomp filter returning
  `EPERM` on `io_uring_setup`.
- `window_hid_*`: the input back ends with their windows (docs/hid.md).
- `window_x11_raw_dmabuf`, `window_x11_raw_iouring_dmabuf`: Vulkan on x11_raw / x11_raw_iouring (above); compiled
  only here.
- `window_wayland_raw`: wayland_raw against a server of the test's own (tests/window/wayland.c), a child process
  on a socketpair given as WAYLAND_SOCKET: never the session's compositor, and no socket path. The server checks
  each request as a compositor does (no buffer before the configure is acknowledged), reads the pictures back from
  the pool's memfd, answers each commit with a release and a presentation feedback, and sends a ping, the full
  screen's configure and a close. A second server with no xdg_wm_base must be refused.
- `window_wayland_raw_mux`: the same with `CTIL_WIN_N` 2, then a case of two windows on one connection. Each has
  its size, FOCUS, pictures (the server tells window 1's pattern apart), presentation stamps (MSC 1002 each) and
  title. The close of window 1 sets CLOSE on it only, window 0 shows again after it (MSC 1003), and a dma-buf is
  refused. With the feedback ring's window forced to 0, this test fails and window_wayland_raw passes.
- In `window_wayland_raw`, after those, two cases of the ways. First, a server with every protocol (linux-dmabuf
  with the pitch rule of 256 bytes, tearing-control, fifo, commit-timing, and linux-drm-syncobj on a render node of
  this machine): pictures by dma-buf, read back through the server's own map of the client's udmabuf (no copy), a
  picture 720 wide by wl_shm, the probe's two answers, the barriers, the async hint, a commit timed 10 s on, and a
  GPU dma-buf (a udmabuf with a signalled fence) shown on an acquire point and freed by its release point's
  eventfd. Second, a server with linux-dmabuf only: the fence goes into the dma-buf, and FIFO is mailbox. Without
  /dev/udmabuf or a render node, those parts are skipped and said. Each of these faults makes the test fail: no
  transfer onto the acquire point, the probe ignored, no wait_barrier, no eventfd registered, no drain.
- `window_wayland_raw_floor`: a build of the floor's ways on a server with every protocol: none of them is bound or
  used, and a show with a fence is refused.
- `window_wayland_raw_baked`: a build that baked dma-buf pictures: refused by a server without linux-dmabuf, with the
  message; pictures by dma-buf on one with it.
- `window_dispmem`: tests/window/dispmem.lisp, lowered and compiled with the unix and screen resolutes and
  wayland_raw (the `guest` choice is left to the run), as the child of the test's own server. The program declares
  its display memory, paints two buffers of 64 x 32 BX24, and shows each in place. It then waits until the window
  gives buffer 0 back, paints it again with other pixels, and shows it again. The server checks each pixel, and
  checks that the second show of buffer 0 has the new pixels through the first import: only the guest's own pages
  can give that. A show of a buffer that the window holds must be refused and counted. Skipped with no
  /dev/udmabuf. Guest memory mapped private, no display memory declared, or no held check: each fails the test.
- `window_wayland_raw_iouring`, `window_wayland_raw_iouring_mux`, `window_wayland_raw_iouring_{floor,baked}`: the
  same suite against `wayland_raw_iouring`. `window_wayland_raw_iouring_refuse` verifies refusal under a seccomp
  filter returning `EPERM` on `io_uring_setup`.
- `window_wayland_raw_probe`: tools/wlprobe against servers of the test's own: every fact, none, and fifo only. The
  kernel's facts are this machine's.
- `window_wayland_proto`: each opcode and value of wlraw.c against the protocol XML files of the system
  (tests/window/wlproto.py; skipped without them).
- `window_x11_xcb_{1,2}`:
  - runs on an Xvfb of its own (tests/window/xvfb.sh: the first free display from :90, a fresh cookie, TCP off,
    stopped after);
  - the pictures are read back with GetImage, unscaled and scaled 2x;
  - fit, full screen and back;
  - a Vulkan surface on lavapipe;
  - a close sent by another client (WM_DELETE_WINDOW), checked in the state and the ring.
- `window_sdl3_{1,2}`: the same on SDL's offscreen driver (no readback).
- `window_win_raw_{1,2}`: the same for win_raw, built by winegcc and run by wine on an Xvfb of its own
  (`XSPE_TEST_WIN_WINEPREFIX`; without it, compiled only). The GDI's pixels are read back (GetPixel), the close is a
  WM_CLOSE from another thread, and 1000 pumps after an SC_MOVE must each return within 1 ms. No Vulkan check.
- `window_win_gdi_{1,2}`: the same for win_gdi, built by mingw-w64's gcc as a Windows 98 program and run by wine
  as win_raw is (without wine, compiled only). On Windows 98 itself (the D600, docs/run.md, "Windows 98") both
  pass: the pictures read back at 1x and 2x, full screen at 1024 x 768, the pumps within 37.7 us.
- `window_win_frame`, `window_win_frame_refuse` (`WIN32` only): `tests/window/winframe.c` tests `win_raw`'s
  `frame_crtc` (DXGI output + DWM-composited vs exclusive / independent-flip) and `frame_vblank` (live
  `D3DKMTWaitForVerticalBlankEvent`, live D3D11/DXGI `IDXGISwapChain::GetFrameStatistics`, and mock COM
  transitions), plus named refusal in `win_gdi` (`CTIL_WINDOW_GDI`) and when `GetFrameStatistics` fails.
- tests/window/screens.py: the DS card tests/sys/nds/show9.s (a gradient on the top screen, magenta on the bottom)
  headless, then in windows on an Xvfb of its own. Each window's pixels (xwd) must equal the headless picture at the
  places the layout gives, and black elsewhere: mux on and mux off show the same pixels for each screen.
- `dos_vbe_one`, `dos_vbe_two`: tests/dos/vbe.lisp on 86Box's Bochs VBE card [BOCHSVBE], one screen and the DS's
  two. 86Box's screenshot is compared with the picture at the places the resolute printed (tests/dos/vbeshot.py).
- `present_sdl3`, `present_swgpu`, `run_*`: the presenters and the run loop on the state.

Vulkan in these tests is lavapipe only (`VK_DRIVER_FILES`), never the desktop's GPU.

## The frame's deadline wait (docs/hostisa.md)

With a kit's frame table the window back end shows on the machine's
thread between frames (screen.c's `win_pic_show`, timed into the frame's
statistics as blocked time), and the run loop's one deadline wait watches
its connection's fd. A back end that learns the display's kind says it
with `frame_crtc(real)` (row 1, a real CRTC's latch), and one that gets a
vblank's stamp gives it to `frame_vblank(seq, ns, msc)`. x11_xcb and
x11_xlib do both: the kind from RandR 1.4's providers (GetProviders),
asked once beside the display's query (a display's server has a
provider, a GPU's driver; Xvfb has none, its CRTC Present's timer), and
refused by name where the server has no RandR 1.4 (the row then stays
the assumed one); each Present completion of window 0 (the machine's
frames) that showed a picture (not skipped) is the stamp of the frame it
showed, whose number
(`frame_next`, the one screen.c's `frame_shown` gives the show) the
PresentPixmap keeps under its serial. The kit's table aims its frames
at those vblanks (x11_xcb's scanout is Present's, its rows
`HA_VBLANK`), and a FIFO show of window 0 targets the MSC of the vblank
its frame aims at (`frame_aimed`: the last completion's MSC plus the
periods since its UST), never before FIFO's next. A server without
Present shows by CopyArea with no stamp: the frames then start at the
virtual clock's due time, said once on stderr. `win_raw` (`winwin.c`) does both too: `frame_crtc` identifies the DXGI
output window 0 is on (`IDXGIFactory1` / `IDXGISwapChain::GetContainingOutput`) and distinguishes a
DWM-composited desktop (`0`, `DwmIsCompositionEnabled`) from exclusive fullscreen (`GetFullscreenState` /
`IDXGIOutput::GetFrameStatistics`) or independent-flip mode (`IDXGISwapChainMedia::GetFrameStatisticsMedia`, `1`);
`frame_vblank` stamps each frame tagged via `frame_next` from `IDXGISwapChain::GetFrameStatistics` (`PresentCount`,
`SyncQPCTime` in monotonic QPC nanoseconds, `SyncRefreshCount`) when a swapchain is attached (`win_dxgi_swapchain` /
`win_dxgi_presented`), or `D3DKMTWaitForVerticalBlankEvent` on the `win_pic_show` FIFO path, refusing by name on
stderr when neither is available (including `win_gdi`).

[XPROTO] [XCB] [ICCCM] [EWMH] [MIT-SHM] [RENDER] [RANDR] [PRESENT] [DRI3PROTO] [XI2PROTO] [XFIXES] [BIGREQ]
[XLIB-XCB] [VK-WSI] [VK-DMABUF] [SDL3] [XVFB] [VK-WIN32] [VBE3] [BOCHSVBE] [W32-MSG]
[W32-SIZEMOVE] [W32-DIB] [W32-DWM] [W32-SPI] [W32-RAW]
