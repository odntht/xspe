<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/isa/mc6847: Motorola MC6847

The picture of Motorola's MC6847 video display generator (`package :isa.mc6847`), as instructions: the chip of the
TRS-80 Color Computer (`src/sys/coco`) and the MC-10 (`src/sys/mc10`).

| File | Role |
|---|---|
| `files.cmake` | Area file list (`XSPE_MC6847`) |
| `package.lisp` | `:isa.mc6847` package and exports |
| `pixel.lisp` | `defisa vdg`: five instructions, the program that a line's pins give, the colours |

A pixel is a function of its place, the chip's pins, where its line's bytes begin, and the memory, in three steps, each an
instruction of the program: the byte, the number of its colour, the colour. The word is the step's number above the pins
(A/G, GM2 to GM0, CSS: bits 7 to 3), so the pins choose the instruction as an opcode does. The processor's code (`vdg-step`)
and the graph that a graphics chip runs come from the same bodies.

Where a line's bytes begin is the machine's to count: the CoCo's address chip (the SAM) does it by its own mode bits, and in
the MC-10 this chip by its pins. A mode that changes in the middle of the picture goes on from there.

## Not described

- The letters of a cell of text, and the external character set (INT/EXT).
- The modes 0, 1, 3 and 5, which have 16 bytes a line and are drawn as mode 2; the border.

## Tests

In `tests/isa/mc6847/tests.cmake`:

- `mc6847_pixel`, `lower_mc6847_pixel`: the instructions and their graph against the text that drew the picture
  before, on random pins, memories and starts; each instruction left out in turn is missed.
