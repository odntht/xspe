<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/zeebo: Zeebo

The Zeebo machine (`-DXSPE_MACHINE=zeebo`, target `kit.zeebo.arm11.hle`), built on the
`arm11` (ARMv6K + VFPv2-D16) model in `src/isa/a32` with `XSPE_A32_BUS`.

## Implemented hardware and HLE

- **CPU (`machine.cmake`, `sched.lisp`, `loop.lisp`):** `arm11` (ARM1136EJ-S class, 528 MHz,
  60 Hz frame cadence driven by `src/lib/sched.lisp`'s `define-event-slots` and
  `run-until-frame-end`) over `XSPE_A32_BUS`, entering modules with `R0 = IShell*` and
  `R1 = classId`.
- **Memory map (`bus.lisp`):**
  - `00000000h..01FFFFFFh`: 32 MiB application SDRAM (code at `00100000h`, heap at `00800000h`,
    stack at `01EF0000h`, BREW interface objects/vtables at `01F00000h`, ARM trampolines at `01F10000h`)
  - `10000000h..101FFFFFh`: 2 MiB MDP framebuffer VRAM (`RGB565` / `XRGB8888`, up to 640x480)
  - `A0000000h..A000FFFFh`: 64 KiB MSM7201A / MDP / Gamepad / Timer / VIC / Audio / Adreno 130 MMIO
- **Display & MMIO (`hw.lisp`, `present.lisp`, `show.lisp`):** MDP scan-out (320x240 default,
  configurable up to 640x480, `RGB565` and `XRGB8888`) by the graphics card or by the processor, with
  `src/isa/scanout`'s rules, gamepad button and
  analogue stick registers, monotonic microsecond timer, VIC status/mask/acknowledge, PCM audio
  sample tracking, and Adreno 130 identification/status registers.
- **BREW vtable & SWI HLE (`brew.lisp`, `loader.lisp`):**
  - COM-style vtables sized from the hook selectors and backed by ARM `SWI; BX LR` trampolines, with declarative
    `:aapcs32` syscall-like hooks (`defbrew` / `define-swi-dispatch` on `src/core/hook.lisp`) for
    `IShell` (`CreateInstance`, `GetDeviceInfo`, `GetUpTimeMS`, `CloseApplet`), `IDisplay`
    (`GetDeviceBitmap`, `ClearScreen`, `FillRect`, `Update`), `IHeap` (`Malloc`, `Free`),
    `ISound` (`WritePCM`), and `IGLES` (`glClearColor`, `glClear`, `glDrawRect`, `eglSwapBuffers`).
  - Loaders for BREW `.MOD` (`BREW` container), little-endian ARM `ELF32`, and raw flat ARMv6 images.

## Tests

- `zeebo_dev`: unit tests for SDRAM/VRAM/MMIO, RGB565/XRGB8888 scan-out, BREW vtables, and `.MOD` loader.
- `zeebo_low` & `lower_zeebo_low`: ARMv6 code calling real BREW vtable methods (`IShell->CreateInstance`,
  `IHeap->Malloc`, `IGLES->glClearColor`/`glClear`/`glDrawRect`/`eglSwapBuffers`, `IShell->CloseApplet`)
  and reading Adreno 130 MMIO ID, verifying deterministic frame hash and pixels.
- `zeebo_mkimg`, `zeebo_kit_mod`, `zeebo_kit_elf`: builds both a BREW `.mod` and an ARM `ELF32` image
  and runs them end-to-end through `kit.zeebo.arm11.hle`.

<!-- modes -->
Modes: `hle` (`-DXSPE_MODE`).

<!-- options -->
| Option | Default | |
|---|---|---|
| `--frame-hash N` | 0: never | print a hash of the display picture every N frames |
