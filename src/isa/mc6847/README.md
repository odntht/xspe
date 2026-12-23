<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/isa/mc6847: Motorola MC6847

The picture of Motorola's MC6847 video display generator (`package :isa.mc6847`), as instructions: the chip of the
TRS-80 Color Computer (`src/sys/coco`) and the MC-10 (`src/sys/mc10`).

| File | Role |
|---|---|
| `files.cmake` | Area file list (`XSPE_MC6847`) |
| `package.lisp` | `:isa.mc6847` package and exports |
| `pixel.lisp` | `defisa vdg`: ten instructions, the program that a picture's pins give, the colours |

A pixel is a function of its place, the chip's pins and the memory, in four steps, each an instruction of the program:
where its byte lies, the byte, the number of its colour, the colour. The word is the step's number above the pins (A/G,
GM2 to GM0, CSS: bits 7 to 3), so the pins choose the instruction as an opcode does. The processor's code (`vdg-step`)
and the graph that a graphics chip runs come from the same bodies.

## Not described

- The letters of a cell of text, and the external character set (INT/EXT).
- The rows of the modes 0, 1, 3 and 5, which are drawn with mode 2's; the border.

## Tests

In `tests/isa/mc6847/tests.cmake`:

- `mc6847_pixel`, `lower_mc6847_pixel`: the instructions and their graph against the pixel of the two machines, on
  random pins, memories and starts; each instruction left out in turn is missed.
