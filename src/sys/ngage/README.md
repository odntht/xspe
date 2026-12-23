<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/ngage: N-Gage

The N-Gage machine built on `src/isa/a32` (ARMv4T `arm7tdmi` model, routed through `XSPE_A32_BUS`).

## What is described

- **CPU (`sched.lisp`, `loop.lisp`):** 104 MHz ARMv4T (A32 + T16 Thumb-1) with 60 Hz LCD refresh
  scheduling (`src/lib/sched.lisp`'s `define-event-slots` and `run-until-frame-end`) and
  `+exc-syscall+` interception for Symbian OS 6.1 (EKA1) executive `SWI` calls.
- **Memory map & MMIO (`bus.lisp`, `hw.lisp`):** 16 MiB SDRAM (`00000000h`), 1 MiB LCD framebuffer
  RAM (`04000000h`), 16 MiB E32 code/XIP window (`10000000h`), Symbian HLE thunk area (`0F000000h`),
  and hardware MMIO (`FF000000h`: LCD control/format/VBL, keypad state, 64 Hz tick counter, audio
  PCM status, machine UID `101F8C19h`).
- **Symbian OS 6.1 HLE (`symbian.lisp`):** Declarative `:aapcs32` executive `SWI` hooks
  (`defsymbian` / `define-swi-dispatch` on `src/core/hook.lisp`) for `UserExit`, `TickCount`,
  `UserAfter`, `HalGet`, `ChunkCreate`/`User::Alloc`, `ScreenFlush`, `KeypadRead`, `DebugPrint`,
  `AudioOpen`/`AudioWrite`, `ScreenSetPixel`, and `ScreenClear`.
- **Display (`present.lisp`, `show.lisp`):** 176x208 LCD scan-out supporting 12-bit RGB444,
  16-bit RGB565, and 32-bit XRGB8888 formats with FNV-1a frame hashing. A pixel is
  `src/isa/scanout`'s, made by the graphics card or by the processor.
- **Loader (`loader.lisp`, `main.lisp`):** Symbian E32 images (`"EPOC"` header, `.text`/`.data`/`.bss`,
  base relocations, UID1/UID3), little-endian ARM `ELF32` (`EM_ARM`), and raw ARMv4T binaries.

## What is not described yet

- Full Symbian client-server IPC (`RSessionBase`), Window Server (`RWsSession`), and File Server (`RFs`)
- E32 inflate/byte-pair compressed executables and multi-DLL ordinal import linking
- Audio playback synthesis and Bluetooth multiplayer transport

## Building and testing

```sh
cmake -B build-ngage -G Ninja -DXSPE_MACHINE=ngage -DXSPE_ENABLE_TESTING=ON
cmake --build build-ngage --target kit.ngage.arm7tdmi.hle
ctest --test-dir build-ngage -R '^(ngage_.*|lower_ngage_.*)$' --output-on-failure
```

<!-- modes -->
Modes: `hle` (`-DXSPE_MODE`).

<!-- options -->
| Option | Default | |
|---|---|---|
| `--frame-hash N` | 0: never | print a hash of the 176x208 LCD every N frames |
