# src/isa/nds2d: the Nintendo DS's two 2D engines

Engines A (registers at 4000000h) and B (4001000h): four backgrounds and
128 objects each, windows, colour effects, mosaic, the display modes and
the master brightness ([GBATEK] "DS Video" *(unverified)*; the rules as
[SCARLETNX-NDSGPU]'s `compose.comp` has them, from melonDS's
GPU2D_Soft.cpp). Engine A also shows the 3D picture (src/isa/ndsgx) as
BG0, the large bitmap (BG mode 6), the VRAM and main memory display modes,
and captures (cap.lisp).

An area of its own, not machine glue: the PS1's display control and
display reading are in its GPU area too (src/isa/psxgpu, GP1 and
display-rgb), the 2D engine is the GBA's as well, and it is tested
without the nds machine. The GBA's display, which the DS's engines grew
from, is this engine made with `:agb 1` (src/sys/gba): 240 dots
a line, BG modes 0-5 (3-5 BG2 a bitmap through its affine transform), its
colour effects at 5 bits with no rounding, the objects' 1D mapping at
DISPCNT bit 6 and tiles 0-511 hidden in the bitmap modes, none of the
DS's additions (`AGB-OR` in the files; a line's functions are compiled for each
kind the machine has, `DEFUN-KINDS`, so one build can hold both, no pixel
tests it, and a machine of one kind has no code of the other). It is not an ISA (no
commands, only registers): a machine as psxgpu's state is.

Package `ISA.NDS2D` (uses `CL` and `CORE`). Pair name: `nds2d`.

| File | Role |
|---|---|
| `package.lisp` | the package and its exports |
| `state.lisp` | the engine (`e2d`): its registers, BG2's and BG3's reference points, the main memory display's frame; the hooks; `e2d-io-read`, `e2d-io-write`, `e2d-frame-start` |
| `obj.lisp` | the objects of a line: normal, affine and double-size, 16 and 256 colours (extended palettes), bitmap objects, the object window, mosaic |
| `cap.lisp` | engine A's display capture: its graphics or the 3D picture, VRAM or the main memory display, or the two blended, into an LCDC bank |
| `line.lisp` | `e2d-line`: each shown background's line made once (text, affine, extended map and bitmap, large, the 3D BG0), the windows' masks once a line, then at each pixel the two front layers by priority, the blends and BLDCNT's effects; the display modes, the master brightness |
| `pixel.lisp` | `defisa p2`: the rules of a pixel as instructions, every kind of background among them, and the program a line's registers give, for the DS and the GBA; nothing draws by them yet |

## The interface for the machine

```lisp
(make-e2d) (e2d-reset e id)            ; id 0 engine A, 1 engine B
(e2d-io-read e width addr)             ; addr: offset from the engine's base, 00h-6Fh
(e2d-io-write e width addr value)
(setf (e2d-on e) bit)                  ; POWCNT1 bit 1 (A) or 9 (B)
(e2d-frame-start e)                    ; before line 0
(e2d-line e line)                      ; each line 0-191, at its drawing: e2d-out holds it (#x00BBGGRR, 6 bits)
(e2d-vblank e)                         ; at line 192's start: engine A's capture done
;; the hooks the machine defines again:
(e2d-vram e width space offset)        ; space +sp-bg+ +sp-obj+ +sp-bgext+ +sp-objext+ +sp-lcdc+
(e2d-vram-write e width space offset value)
(e2d-pal e width offset) (e2d-oam e width offset)
(e2d-3d e x y)                         ; the 3D picture: R G B 6 bits, alpha 5 bits in byte 3
```

## Not described

The vertical window's state machine (a window is the lines Y1 <= y < Y2,
compared each line), the limit of object pixels a line, the timing within
a line (a register change takes effect at the next line), the 3D
picture's anti-aliased edges (src/isa/ndsgx's gap).

## Tests (`tests/isa/nds2d`)

`nds2d_agb`, `lower_nds2d_agb` (agb.lisp): the GBA's
display, lines whose labels hold the value worked out by hand (the
bitmap modes, a frame of mode 4, mode 5's size, the 240th dot, alpha,
brighten and darken at 5 bits, forced blank, an object's 1D and 2D
mapping, its tiles in a bitmap mode), then a frame hashed.


`nds2d_line`, `lower_nds2d_line`: lines whose labels hold the value worked
out by hand (text BGs and scroll, an object, a window, alpha, brighten,
master brightness, the 3D BG0 and its alpha, the VRAM and main memory
display modes, engine B, a capture into bank B), then a frame of every part (a rotated extended
bitmap, an affine BG, an affine object, mosaic, both windows, darken)
hashed; evaluated and lowered, the same output.

`lower_nds2d_random` (random.lisp, the DS's engines and then the GBA's
display, in one program): 64 frames of pseudo-random registers, palette,
OAM and VRAM, some registers written again between lines, each frame's
hash of what the engine shows and of its graphics before the master
brightness. No label is worked out by hand: they hold the engine's
pixels, so that a rewrite of how a line is made shows any pixel it
changes. Lowered only (an evaluated frame takes seconds).

`nds2d_pixel` and `lower_nds2d_pixel` (pixel.lisp): the rules of
`pixel.lisp`, run as instructions and as a graph, against `e2d-line` on
random registers and memories. The compiled one leaves out each
instruction in turn, which has to be missed. The graph reads the
registers' values from a table, as a pipeline does: one graph for each
program, whatever the values. `tests/grv/plant.py` finds 604 of 636
faults planted in the rules; of the other 32 two were the test's (the
lower edge of a rotated background, the effects bit of the objects'
window; both are found now), and the rest change no pixel: a bit that
nothing reads, a limit that no value reaches.
