<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/midway8080: Midway 8080 B&W Arcade Board

Zilog Z80 (`src/isa/z80`, executing the 8080 instruction subset in IM 0) at 1.996800 MHz,
8 KiB Program ROM (`0000h`–`1FFFh`), 1 KiB Work RAM (`2000h`–`23FFh`), 7 KiB 1-bpp Video RAM
(`2400h`–`3FFFh`, mirrored at `4000h`–`5FFFh`, rotated 90 degrees CCW to 224x256 portrait
output), dedicated 16-bit hardware barrel shifter (ports `2`/`3`/`4`), dual raster IM 0
interrupts (`RST 1` at scanline 96, `RST 2` at scanline 224), coin/player/DIP input ports
(`0`/`1`/`2`), discrete sound trigger ports (`3`/`5`) with 48 kHz audio output, and watchdog
reset (port `6`).

## Layout

| File | Role |
|---|---|
| `machine.cmake` | Selects `z80`, `vk`/`sw` presenter, and binary entry |
| `files.cmake` | Load order for the machine description |
| `package.lisp` | `:sys.midway8080` package and exports |
| `sched.lisp` | 1.9968 MHz timing (127 cycles/line, 262 lines/frame) and memory regions |
| `audio.lisp` | Discrete sound trigger ports (`3`/`5`) synthesized to 48 kHz stereo f32 |
| `mem.lisp` | 8 KiB ROM / 8 KiB mirrored RAM+VRAM, 16-bit barrel shifter, inputs, watchdog |
| `video.lisp` | The 7 KiB of 1-bpp VRAM kept at VBlank; a pixel out of them is `src/isa/mw8080`'s |
| `loader.lisp` | 8 KiB Program ROM loader |
| `present.lisp`, `show.lisp` | 224x256 picture hashing and presenter hook; the graphics chip makes the picture from the same rules, or the processor on a host without a compute rasterizer and with `--no-gpu` |
| `loop.lisp`, `main.lisp` | Power-on reset, dual IM 0 `RST 1`/`RST 2` raster loop, and CLI entry |

## Options

The shared options are in [docs/run.md](../../../docs/run.md#options-of-every-machine).

<!-- modes -->
Modes: `hle` (the first is the default; `-DXSPE_MODE`).

<!-- options -->
| Option | Default | |
|---|---|---|
| `--frame-hash N` | 0: never | print a hash of the screen every N frames |
| `--overlay` | off: B&W | apply classic horizontal colour-gel overlay to the 1-bpp portrait display |

## Gaps

- Exact Intel 8080 parity-vs-overflow flag distinction on arithmetic ops (runs on the Z80 8080-compatible core until a dedicated `i8080` model is added) and analogue SN76477/LM3900 discrete sound circuit modelling.

## Tests

In a `midway8080` build (`tests/sys/midway8080/tests.cmake`):

- `midway8080_dev`: 16-bit barrel shifter ports (`2`/`4`/`3`), RAM/VRAM mirroring (`2000h`/`4000h`), rotated 1-bpp pixel mapping, DIP/control ports, and watchdog counter.
- `midway8080_low` / `lower_midway8080_low`: executes a synthetic 8080-subset ROM that uses the hardware barrel shifter to draw shifted sprite patterns into VRAM `2400h`, handles both mid-screen `RST 1` (`0008h`) and VBlank `RST 2` (`0010h`) IM 0 interrupts, triggers discrete sound port `3`, kicks watchdog port `6`, and verifies rotated 224x256 pixels, frame hash, and non-zero audio.
- `midway8080_kit`: runs a generated ROM image in the `midway8080` binary and checks `--frame-hash 1` and `--peek`.
