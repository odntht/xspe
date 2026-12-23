<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Host-Only APIs and Command ISAs (`src/hostisa`)

`src/hostisa/` models **host-only OS, platform, driver, windowing, wait, and submission bindings** as declarative command ISAs and wire-layout/thunk packages ([docs/hostisa.md](../../docs/hostisa.md)).

## Strict boundary: `src/hostisa/` vs `src/isa/`

> **CRITICAL RULE:** `src/hostisa/` is **strictly for host-only OS, platform, driver, windowing, and submission bindings that are NEVER guest ISAs** (for example X11/XCB, Wayland, Win32 GDI/D3DKMT, Direct3D 8 fixed-function calls, `kevent`/`epoll`/`io_uring`, DRM/KMS page flips, ALSA/PulseAudio/PipeWire, FFmpeg, evdev).
>
> **If an architecture or API can EVER be used as a guest too** (such as `x86`, `a64`, `rv64`, `vk`, `spirv`, `dxil`, `mtl`, `rdna`, `i915`, `adreno`, `cuda`, `voodoo`), **it MUST go in [`src/isa/`](../isa/README.md)** — never here. Duplicate descriptions are forbidden: ISAs in `src/isa/` annotate their waits in `src/isa/<isa>/wait.lisp` and are referenced via `:api :<isa>`.

## Layout

- **`cpu.lisp`:** Host CPU callee-saved register footprints and save costs for fiber switches (`defhostcpu` in `:isel`).
- **`conc.lisp`:** Declarative bridge wiring `platform/*.lisp`, `wait/*.lisp`, `cpu.lisp`, and `src/core/cputopo.lisp` into `core:concplan` (`src/core/concplan.lisp`).
- **`body.lisp`:** `DEFHOST-BODY`, `DEFHOST-IF`, `DEFHOST-BODIES` and shared `HOST-CODE-CHAIN` layout: a host function's Lisp body in a kit, in the place of a resolute's C ([docs/ctil.md](../../docs/ctil.md#resolutes)).
- **`netbody.lisp`:** Unified Lisp host sockets layer answering all 18 `HOST-NET-*` functions over direct OS syscalls (Linux `sockets` and `io_uring_raw`) and direct OS ABI entries (POSIX libc, Winsock2 `wsapoll`, IPHlpApi) via `CORE:DEFOS-CALL`, replacing `unix/net.c`, `unix/netaddr.h`, `unix/netpoll.h`, and `win32/net.c`.
- **`gpu/none.lisp`, `gpu/vkbody.lisp`, `gpu/dx12body.lisp`:** GPU host body layers (no-driver rule, Vulkan and Direct3D 12 shared telemetry/constants).
- **`platform/unixbody.lisp`, `winbody.lisp`, `dosbody.lisp`, `lv2body.lisp`:** Platform host body layers declaring shared C/Lisp state via `core:define-host-var` (`stop_signal`, `sched_held`, `code_chain`, `dev_last_errno`, `control_arg`) and folding platform constants and no-ops.
- **`<option>/<host>.lisp`:** Per-back-end command ISA schedules (`defhostisa`, `defhostcmd` in `:isel`, loaded by `cmake/hostisa.cmake` for `platform`, `gpu`, `window`, `input`, `audio`, `wait`, `media`).
- **`<binding>/` (`d3d8/`, `d3dkmt/`, `nvrm/`, [`sample/`](sample/README.md)):** Multi-file host-only wire-struct/thunk/planner packages (`package.lisp`, `files.cmake`, `*.lisp`) using `core` (`defkmd-struct`, `defhost`, `defcallapi`) without guest ISA state. `nvrm/linux.lisp` also allocates buffers in video and system memory with GPU addresses (`nvrm-linux-mem-alloc`, `-free`) and puts programs in one (`nvrm-linux-prog-put`).
