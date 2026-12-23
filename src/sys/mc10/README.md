<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/mc10: TRS-80 MC-10 Micro Color Computer

8-bit Motorola MC6803 home computer with MC6847 VDG graphics (`XSPE_MACHINE=mc10`, package `:sys.mc10`).

## Architecture

| Subsystem | Implementation |
|---|---|
| CPU | Motorola MC6803 at 0.894886 MHz (`src/isa/m6800`): 128-byte internal RAM (`0080h–00FFh`), internal Ports 1/2 (`0000h–0003h`), 16-bit free-running timer & Output Compare (`0008h–000Eh`, `FFF4h` OCF vector, `FFF2h` TOF vector) |
| Video | Motorola MC6847 VDG: 256×192 9-colour palette (SG4/Alphanumeric, CG2, CG3, CG6, RG6) reading VRAM from `4000h`, controlled by `BFFFh` latch. `vdg.lisp` keeps what each line sees; a pixel out of it is `src/isa/mc6847`'s, made by the graphics chip (`show.lisp`) or by the processor on a host without a compute rasterizer and with `--no-gpu` |
| Audio | 1-bit sound DAC (`BFFFh` bit 7), resampled to 48 kHz stereo `f32` |
| Memory & I/O | 20 KiB RAM (`4000h–8FFFh`: 4 KiB internal + 16 KiB expansion pack), 8×7 keyboard matrix (`BFFFh` read / Port 1 row select), 8 KiB System ROM (`E000h–FFFFh`, mirrored at `C000h–DFFFh`) |
| Loader | `MC10` binary image (6-byte header: magic `"MC10"` + u16 BE load/entry address) or raw 8 KiB ROM |

## Tests

In `tests/sys/mc10/tests.cmake`:
- `mc10_dev`: MC6803 internal RAM & timer OCF IRQ, `BFFFh` VDG/sound latch, MC6847 SG4/CG6/RG6 rendering
- `mc10_low` / `lower_mc10_low`: MC6803 program using `LDD`/`STD`/`MUL`/`ABX`, drawing MC6847 graphics, toggling 1-bit audio and servicing MC6803 Output Compare (`FFF4h`) timer IRQs
- `mc10_mkrom` / `mc10_kit`: end-to-end executable kit run verifying deterministic 256×192 frame hash and internal RAM peek

<!-- modes -->
Modes: `hle` (`-DXSPE_MODE`).

<!-- options -->
| Option | Default | |
|---|---|---|
| `--frame-hash N` | 0: never | print a hash of the screen every N frames |
