<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/sms: Sega Master System

8-bit Z80 home console built around the Sega 315-5124 Mode 4 VDP and SN76489 PSG (`XSPE_MACHINE=sms`, package `:sys.sms`).

## Architecture

| Subsystem | Implementation |
|---|---|
| CPU | Zilog Z80 at 3.579545 MHz (`src/isa/z80`), 228 T-states/line, 262 NTSC lines/frame |
| Video | Sega 315-5124 VDP Mode 4 (`vdp.lisp`): 16 KiB VRAM, 32-byte RGB222 CRAM (64 colours), 256×192 4-bpp scrolling tilemap (H/V flip, palette bank, priority), 64 sprites (8×8 / 8×16), VBlank & Line IRQs |
| Audio | The VDP's PSG: shared `src/dev/audio/sn76489`, model `segapsg` (16-bit noise register), ports `40h–7Fh`, resampled to 48 kHz stereo `f32` |
| Memory & Mapper | 8 KiB mirrored Work RAM (`C000h–FFFFh`), Sega mapper (`FFFCh–FFFFh`: 3×16 KiB ROM slots + optional 16 KiB cartridge SRAM at `8000h–BFFFh`) |
| Input | Active-low dual-pad ports `DCh` / `DDh` |
| Loader | `.sms` / `.rom` up to 1 MiB (automatically strips 512-byte copier headers) |

## Files

- `machine.cmake`, `files.cmake`, `package.lisp`: build & package definitions
- `sched.lisp`: clocks, flat guest memory layout, CPU & scanline counters
- `vdp.lisp`: Sega 315-5124 VDP registers, CRAM/VRAM ports, Mode 4 scanline renderer
- `audio.lisp`: SN76489 48 kHz stereo mixer
- `mem.lisp`: Sega mapper banking, Z80 memory & I/O bus callbacks
- `loader.lisp`: cartridge ROM loader
- `present.lisp`, `show.lisp`, `loop.lisp`, `main.lisp`: deterministic frame loop, frame hashing, presenter & kit entry

## Tests

In `tests/sys/sms/tests.cmake`:
- `sms_dev`: VDP CRAM/VRAM, Mode 4 tile/sprite rendering, Sega mapper banking, SN76489 I/O
- `sms_low` / `lower_sms_low`: Z80 ROM programming CRAM, Mode 4 tiles, sprites, H-scroll, VBlank IRQ and SN76489 audio
- `sms_mkrom` / `sms_kit`: end-to-end executable kit check with deterministic frame hash and RAM peek

<!-- modes -->
Modes: `hle` (`-DXSPE_MODE`).

<!-- options -->
| Option | Default | |
|---|---|---|
| `--frame-hash N` | 0: never | print a hash of the screen every N frames |
