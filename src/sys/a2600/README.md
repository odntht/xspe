<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/a2600: Atari 2600 (Video Computer System)

The machine: the MOS 6507 (a 6502 with 13 address lines and no interrupt pins,
`src/isa/m6502`, model `mos6507`) at 1.19 MHz, the TIA (the picture and the
sound) and the 6532 RIOT (128 bytes of RAM, two I/O ports, an interval timer).
A build with `-DXSPE_MACHINE=a2600` runs it (`build-a2600/kit.a2600.mos6507.hle`, docs/run.md).

The 6507 runs in its interpreter (the interp switch: no 6502 -> x86-64
recompiler yet) and every bus cycle goes through the machine's memory map
(`XSPE_M6502_BUS`, `src/isa/m6502/bus.lisp`), which is where the devices are
stepped: the TIA's three colour clocks a cycle and the RIOT's one. The machine
has no firmware and no services, so hle, mle and lle are the same machine
(`machine.cmake` lists the three modes with no areas for any of them).

## The areas

| File | What it holds |
|---|---|
| `sched.lisp` | the clock: the CPU's cycles, the colour clocks, the frames and the 400-line guard, power on, reset, the virtual clock |
| `cart.lisp` | the cartridge: a 2 KiB or a 4 KiB board, a CommaVid board, their windows and the reset vector |
| `riot.lisp` | the 6532: its RAM, its two ports, the timer and its flags, the console switches and the joystick and paddle wiring |
| `pal.lisp` | the TIA's palette: a colour byte to a pixel, on NTSC and on PAL |
| `tia.lisp` | the TIA: the horizontal counter, WSYNC, RSYNC, VSYNC and VBLANK, the five
  movable objects (their position counters, their serialisers, HMOVE's motion clocks), the
  line drawn one colour clock at a time (the playfield, the objects, the priority encoder and
  the fifteen collision latches) and the input ports |
| `audio.lisp` | the TIA's sound on the colour clock: its two channels (`src/dev/audio/tiasound`), resampled to 48 kHz |
| `mem.lisp` | the memory map: the 13-bit decode with its mirrors, the bus cycles, the WSYNC halt, the floating bus |
| `loop.lisp` | the run loop: one instruction at a time, a frame at a time |
| `main.lisp` | the binary's entry: its options, boot, a frame's run, the status and the summary |

## The facts and where they come from

Each fact is cited in `docs/refs.md`; the files name the key they used.

- The clocks: the TIA divides its colour clock by three and gives it to the
  CPU, so one cycle is three colour clocks, and the line is 228 of them, 76
  cycles [SPG TIA 1A 2.D; SPG 3.1, 3.2; VCSFACTS region.md].
- The two-phase clocks: the horizontal counter's and the five objects', with
  the objects clocked by MOTCK only while horizontal blank is off, 160 rises a
  line [TIAHWNOTES; VCSFACTS tia.md, section 9].
- The decode: A12 selects the cartridge, A7 low the TIA, A9 the RIOT's RAM or
  its ports; A8, A10 and A11 are decoded by nothing, so every mirror the chips
  list comes from the decode [VCSFACTS bus.md; 2K6SPECS "Memory mirrors"].
- The RIOT's registers and its timer, and the data sheet's own readings
  [MCS6532; SPG PIA 2; VCSFACTS riot.md].
- WSYNC and the 6502's RDY, which holds a read and never a write
  [MCS6500 "Ready"; VCSFACTS bus.md].
- The floating bus: each line keeps the last byte driven onto it, and the TIA
  drives only some [VCSFACTS bus.md].
- The input ports: the two fire latches and the four dumped paddle ports
  [SPG TIA 1A 8; SPG 12; VCSFACTS tia.md].
- The console switches and the joystick ports' wiring [FSM; SPG PIA 5].

## Choices this description makes

Where no source gave a value, the model chose one, and says so:

- The write lands at the end of the CPU cycle, so all three of the cycle's
  colour clocks run before the access [VCSFACTS tia.md].
- RSYNC restarts the line three colour clocks after its write, and releases a
  pending WSYNC (a fit to the sources, not a reading of the schematic)
  [VCSFACTS tia.md].
- A read of the timer on the cycle its flag sets does not re-arm the divider
  (the data sheet's own readings of 52 to TIM8T; VCSFACTS riot.md).
- The power-on values no source gives: the RAM, the TIA's registers, the bus
  residue and the dumped ports' capacitors are zero, the fire latches start
  disabled and at true, and the timer's count falls once a cycle from power
  on, as it does after its underflow, for the chip's RC releases before the
  CPU's does and it counts phase two meanwhile [VCSFACTS bus.md, riot.md].
- The pads are read once a frame (the joystick ports are read once a field in
  practice); the paddles' charge time is in proportion to the pot, its full
  scale the 380 scanlines 2K6SPECS measured [FSM; 2K6SPECS "Controllers:
  Paddles"].
- The picture window is 160 x 228 on NTSC and 160 x 264 on PAL, of a 262 or
  312 line frame: the window's first row is line 19 on NTSC and line 27 on
  PAL, which leaves 19 lines above it and 15 below on NTSC, and 27 above and
  21 below on PAL (no source gives the lines a television shows)
  [VCSFACTS region.md].

## What is not described yet

Named here so that a run says what it cannot do, and not silently:

- One of the suite's cases, a race that needs the die's decap photo to read:
  `collision/merge-delivery-replant` measures when a motion step merged into
  a moving object reaches that object while a reset strobe replants it,
  and `tia-timing/hmove-strobe-line` and `tia-timing/hmove-values` measure
  the same race on the strobe's own line. `collision/merge-delivery` passes:
  a strobe's level grips the START decode from the write's bus cycle, so a
  decode that wraps inside that grip is neither retimed nor delivered. The
  rest of the suite's `collision/`, `tia-render` and `tia-timing` cases
  pass. The suite is not a test of this repository: its ROMs stay in a local
  cache and a run by hand of all six groups (375 ROMs, 300 frames each)
  gives 159 cases that pass, 6 that fail and 210 with no verdict. The six
  are the three `cartridge/ram-cv` ROMs, which pass with `--mapper 1`, and
  the three `collision/merge-delivery-replant` ROMs (above). 132 of the
  no-verdicts are the bankswitching boards this refuses (below); the rest
  are ROMs whose verdict is the picture and not a byte at $80.
- The bankswitching boards (F8, F6, F4, E0, 3F, ...): an image whose size
  names one is refused, with the name of what is needed (`cart.lisp`).

## Quirks to keep in mind

- The program times itself to the TIA's colour clocks: the CPU and the TIA
  are cycle-exact together, and the bus cycles (the dummy reads and writes
  included) are what the program races.
- The stack is the RIOT's RAM through the $0100 page's mirror, and a push
  below $0130 writes TIA registers [VCSFACTS bus.md].

## Options

The options of every machine are in
[docs/run.md](../../../docs/run.md#options-of-every-machine). This page has
the machine's own.

<!-- modes -->
Modes: `hle`, `mle`, `lle` (the first is the default; `-DXSPE_MODE`). They are the same machine: it has no firmware
and no services.

<!-- options -->
| Option | Default | |
|---|---|---|
| `--mapper N` | 0: by the image's size | the cartridge board: 1 CommaVid, 2 F8, 3 F6, 4 F4, 5 FA, 6 E0, 7 3F, 8 E7, 9 FE |
| `--tv N` | 1 | the TV standard: 1 NTSC, 2 PAL, 3 SECAM |
| `--difficulty N` | 0 | the console's difficulty switches: bit 0 player 0, bit 1 player 1; a bit set is pro (A) |
| `--bw` | off: colour | the colour / black and white switch at black and white |
| `--p0 N` | 0 | the left port's controller: 0 joystick, 1 paddles |
| `--p1 N` | 0 | the right port's controller: 0 joystick, 1 paddles |

## Inputs

- Cartridge images, 2 KiB or 4 KiB (local only). No game, ROM, BIOS, firmware
  or key goes into git; the game runs take them through `xspe_test_input`
  (`tests/sys/a2600/tests.cmake`) or are left out (docs/tests.md).

## Tests

`tests/sys/a2600/dev.lisp` (a2600_dev): the hardware on hand-made programs
this area assembles itself, with the sources' worked examples as their
expected values.
