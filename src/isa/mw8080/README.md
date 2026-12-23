<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/isa/mw8080: the picture of Midway's 8080 boards

The picture of Midway's 8080 arcade boards (package `:isa.mw8080`), as instructions. The machine is `src/sys/midway8080`.
The boards have no video chip; their logic shifts 7 KiB of memory out, a bit a dot.

| File | Role |
|---|---|
| `files.cmake` | Area file list (`XSPE_MW8080`) |
| `package.lisp` | `:isa.mw8080` package and exports |
| `pixel.lisp` | `defisa screen`: three instructions, the program of a picture |

A pixel is a function of its place and that memory, in two steps, each an instruction: its byte, and the colour of its
bit. Bit 0 of the second one's word says whether the strips of coloured film lie on the glass (`--overlay`). The
processor's code (`screen-step`) and the graph that a graphics chip runs come from the same bodies.

## Tests

In `tests/isa/mw8080/tests.cmake`:

- `mw8080_pixel`, `lower_mw8080_pixel`: the instructions and their graph against the text that drew the picture before,
  on random memories, with the films and without; each instruction left out in turn is missed.
