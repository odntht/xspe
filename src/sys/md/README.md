<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/md: Sega Mega Drive / Genesis

The machine: the Motorola 68000 (src/isa/m68k's `m68000` model), the Zilog Z80 sound
CPU (`src/isa/z80`), the 315-5313 VDP, the I/O chip with 6-button controllers on ports
1 and 2, the YM2612 FM/DAC synthesizer and timers, the SN76489 PSG, and the cartridge.
A build with `-DXSPE_MACHINE=md` runs it (`build-md/kit`,
[docs/run.md](../../../docs/run.md#the-mega-drive)).

The 68000 runs in recompiled x86-64 blocks by default (`XSPE_AUTO_PAIR_m68kx86`,
`src/rec/guest.lisp`, `src/rec/md.lisp`; `--interp` or `-DXSPE_MACHINE_INTERP=ON`
interprets it), on the machine's bus (`XSPE_M68K_BUS`, `src/isa/m68k/bus.lisp`): each
bus cycle moves the master clock by 28 clocks (4 68000 clocks of 7) and runs the VDP's
line and HBlank events (`mem.lisp`, `vdp.lisp`). The Z80 catches up at master clock / 15 on every scanline and on 68000 accesses to Z80
space (`z80bus.lisp`). The console has no firmware the games call (a TMSS boot ROM
only shows a licence screen): the machine starts the cartridge from the 68000's reset
vectors at 0 and 4.

## The areas

| File | What it holds |
|---|---|
| `sched.lisp` | the master clock, the 68000's bus cycles, where each memory sits in guest memory, the event slots |
| `cart.lisp` | the cartridge ROM image read in, its header (regions, battery RAM), `--saves` persistence |
| `present.lisp` | BGR333 and shadow/highlight to RGB, the screen's hash (`--frame-hash`), a frame's end |
| `vdp.lisp` | the 315-5313 VDP's registers, data and control ports, DMA (68000 transfer, fill, copy), status register, HV counter, H and V interrupts |
| `render.lisp` | the line-by-line reference renderer: planes A and B, scroll modes, window, sprites (H40/H32 limits, collision, overflow, X=0 masking), priority, shadow/highlight |
| `io.lisp` | the I/O chip: version register, ports 1 and 2, 3-button and 6-button TH protocol |
| `psg.lisp` | the PSG in the VDP: the shared device `src/dev/audio/sn76489`, model `segapsg`, on the machine's clock |
| `ym.lisp` | the YM2612: status register, timers A and B, 6-channel 4-op FM synthesis (with DT1, KSR, SSG-EG, Channel 3 special mode and LFO AM/PM), DAC, and the 48 kHz stereo mixer |
| `mem.lisp` | the 68000's memory map, mirrors, Z80 window and control registers, TMSS, SRAM, the bus functions and interrupt acknowledge |
| `z80bus.lisp` | the Z80's memory map (`defbusmap`), 9-bit serial bank register, VBlank IRQ, and catch-up loop |
| `boot.lisp` | power on and 68000/Z80 reset |
| `loop.lisp` | the run loop |
| `show.lisp` | the screen through the presenter (the binary's) |
| `main.lisp` | the binary's entry: its options, region choice, boot, a frame's run, status and summary |

## The facts and where they come from

Each fact is cited in [docs/refs.md](../../../docs/refs.md#sega-mega-drive--genesis-srcsysmd):
Sega's Genesis Software Manual (`[GENSOFT]`), Charles MacDonald's VDP documentation
(`[MDVDP]`), Plutiedev (`[PLUTIEDEV]`), SpritesMind (`[SPRITESMIND]`), Nemesis's
YM2612 hardware notes (`[NEMESIS-YM2612]`), and Zilog's Z80 CPU User Manual (`[Z80UM]`). Genesis Plus GX (`[GPGX]`) and MAME (`[MAME]`) are
read as facts references only, never translated.

## Choices this description makes

- The console is a version 0 model without TMSS (`A10001h` bits 3-0 = 0); writes to
  `A14000h` are kept and do not lock the VDP.
- Work RAM and Z80 RAM start at 0 at power on.
- Each 68000 bus cycle takes 28 master clocks (4 CPU clocks); internal instruction cycles
  are not modelled (`src/isa/m68k` has no cycle model yet).
- Each active line is drawn whole at its start from the VDP's state then; the V counter
  steps at the line's start.
- VDP DMA completes at once when triggered and holds the 68000 for the VDP's transfer
  bandwidth time; the DMA busy bit and FIFO are not modelled.
- Colour levels use a linear 3-bit DAC scale (and linear half/half+half for shadow and
  highlight); the console's non-linear DAC curve is not modelled yet.

## What is not described yet

- **YM2612 details:** CSM auto-key-on on Timer A overflow, busy flag timing, and ladder
  distortion.
- **I/O details:** external TH interrupt (level 2) and serial port transfers.
- **VDP features:** mode 4 (Master System), interlace mode 2 (double resolution), NTSC
  V30 rolling, HV counter latch (register 0 bit 1), mid-line register/CRAM changes, VDP
  FIFO and DMA busy polling, and the SAT internal cache.
- **Cartridge features:** interleaved `.smd` images and mappers larger than 4 MiB
  (SSF2 bankswitching).
- **68000 cycle model and broader recompiler coverage:** `src/isa/m68k` uses bus-cycle
  timing only; instructions with effective-address calls (`mcall ea`) or wide shift flag
  trees run through the interpreter entry inside recompiled blocks until the matcher
  covers them.

## Options

The options of every machine are in
[docs/run.md](../../../docs/run.md#options-of-every-machine). This page has
the machine's own.

<!-- modes -->
Modes: `hle` (the default; `-DXSPE_MODE`). The console has no firmware the games call.

<!-- options -->
| Option | Default | |
|---|---|---|
| `--saves` | off: none kept | battery RAM kept in `FS-ROOT/md/NAME.sav`, NAME the image's file name |
| `--frame-hash N` | 0: never | print `frame F hash H size WxH` every N frames: an FNV-1a hash of the screen's RGB, row by row |
| `--region R` | `auto`: from the header | the console: `auto` (the Americas, else Europe, else Japan), `us` (NTSC, export), `eu` (PAL, export) or `jp` (NTSC, Japan) |

## Inputs

- Cartridge ROM images (`.md`, `.bin`, local only). No game, ROM, BIOS, firmware or key
  goes into git; `gamerun_md_game` takes the image through `xspe_test_input`
  (`XSPE_TEST_MD_GAME`, `tests/input.cmake`) and is not registered when absent
  ([docs/tests.md](../../../docs/tests.md)).
