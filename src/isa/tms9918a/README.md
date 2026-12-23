<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/isa/tms9918a: Texas Instruments TMS9918A

The picture of the TMS9918A video display processor (package `:isa.tms9918a`), as instructions: the chip of MSX1, the
ColecoVision, the SG-1000 and the TI-99/4A. Its ports, its registers and its status are `src/dev/video/tms9918`.

| File | Role |
|---|---|
| `files.cmake` | Area file list (`XSPE_TMS9918A`) |
| `package.lisp` | `:isa.tms9918a` package and exports |
| `pixel.lisp` | `defisa vdp`: eleven instructions, the program that a line's mode gives |

A pixel is a function of its place, its line's registers and the chip's 16 KiB, in six steps, each an instruction of the
program: the background's colour number (one instruction for each of the four modes, one for a display that is off, and one for
the mode bits M1 and M2 together), the
line's sprites 0 to 3, the colour. A line's registers are what the chip works out before it draws the line: where its names,
patterns and colours lie, and each sprite's place, colour and row of dots. The processor's code (`vdp-step`) and the graph
that a graphics chip runs come from the same bodies.

## Not described

- The border.
- Two sprites that meet left or right of the screen: only their visible dots count (#4180).
- The sprite's number in the status register while no line has a fifth one: the old one stays (#4180).

## Tests

In `tests/isa/tms9918a/tests.cmake`:

- `tms9918a_pixel`, `lower_tms9918a_pixel`: the lines, the instructions and their graph against another text of the
  same rules (`before.lisp`), on random registers and memories that change between the lines; the status register after each line; each
  instruction left out in turn is missed.
