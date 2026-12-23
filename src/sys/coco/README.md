<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/coco: TRS-80 Color Computer (CoCo 2)

Motorola MC6809E (`src/isa/m6809`) at 0.895 MHz, dual Motorola MC6821 PIAs
(`src/dev/io/m6821`, `FF00h`–`FF03h` Field Sync IRQ + `FF20h`–`FF23h` 6-bit sound
DAC and VDG mode pins), MC6883 SAM (`FFC0h`–`FFDFh` display base, VDG mode, and
64 KiB RAM map), Motorola MC6847 VDG 256x192 9-colour renderer
(`SG4`/`CG2`/`CG3`/`CG6`/`RG6`), 64 KiB RAM, and CoCo `.BIN` / Program Pak ROM
loader.

## Layout

| File | Role |
|---|---|
| `machine.cmake` | Selects `m6809`, `dev/io/m6821`, `vk`/`sw` presenter |
| `files.cmake` | Load order for the machine description |
| `package.lisp` | `:sys.coco` package and exports |
| `sched.lisp` | NTSC 0.895 MHz timing (57 cycles/line, 262 lines/frame) and memory layout |
| `audio.lisp` | PIA1 6-bit DAC (with CB2 sound enable) resampled to 48 kHz stereo f32 |
| `vdg.lisp` | What the MC6847 sees as each line begins: the pins, the SAM's row counter, the RAM. A pixel out of it is `src/isa/mc6847`'s |
| `mem.lisp` | 64 KiB memory map, dual MC6821 PIAs, MC6883 SAM control bits, and `m6809` bus hooks |
| `loader.lisp` | CoCo Disk BASIC `.BIN` chunked binary and Program Pak ROM loader |
| `present.lisp`, `show.lisp` | 256x192 picture hashing and presenter hook; the graphics chip makes the picture from the lines that `vdg.lisp` keeps, or the processor on a host without a compute rasterizer and with `--no-gpu` |
| `loop.lisp`, `main.lisp` | Power-on reset, Field Sync VSync IRQ loop, and CLI entry |

## Options

The shared options are in [docs/run.md](../../../docs/run.md#options-of-every-machine).

<!-- modes -->
Modes: `hle` (the first is the default; `-DXSPE_MODE`).

<!-- options -->
| Option | Default | |
|---|---|---|
| `--frame-hash N` | 0: never | print a hash of the screen every N frames |

## Gaps

- CoCo 3 GIME MMU/palette, cassette bit-banger, and WD1793 floppy controller are not described yet.

## Tests

In a `coco` build (`tests/sys/coco/tests.cmake`):

- `coco_dev`: MC6883 SAM video base & mode bits, MC6847 VDG CG6/RG6/SG4 rendering, PIA0 Field Sync CB1 IRQ, and PIA1 6-bit DAC output.
- `coco_low` / `lower_coco_low`: runs a synthetic MC6809 `.BIN` configuring SAM display base (`0600h`) and VDG CG6 mode via PIA1, drawing 4-colour pixels, driving PIA1 6-bit DAC audio, handling PIA0 FS VSync IRQs, and verifying pixels, frame hash, and audio output.
- `coco_kit`: runs a generated `.BIN` in the `coco` binary and checks `--frame-hash 1` and `--peek`.
