# src/sys/ps1: the PlayStation (PS1)

The PS1 as a machine of the kit (`-DXSPE_MACHINE=ps1`): its CPU is the
R3000A of `src/isa/mips` (model `r3000a`, with the GTE), its GPU the ISA of
`src/isa/psxgpu`; this area is the hardware around them, and
`src/sys/ps1/bios` its BIOS, high-level emulated. Facts from [PSXSPX] (the
pinned psx-spx, docs/refs.md), chapter by chapter in each file; behaviour
compared with [XPS1EMU] (xps1emu, built on the host).

```sh
cmake -S . -B build-ps1 -DXSPE_MACHINE=ps1 && cmake --build build-ps1 --target kit
build-ps1/kit.ps1.r3000a.hle "/tank/ps1/Vib Ribbon (Europe) (En,Fr,De,Es,It)/Vib-Ribbon (Europe) (En,Fr,De,Es,It).cue"
```

([docs/run.md](../../../docs/run.md), "The PS1", has the options.)

Package `SYS.PS1` (uses `CL`, `CORE`, `LIB`, `ISA.MIPS`, `ISA.PSXGPU`);
the BIOS is `SYS.PS1.BIOS`, the binary's entry `SYS.PS1.MAIN`.

| File | Role |
|---|---|
| `machine.cmake` | the build: guests `mips` and `psxgpu`, mode `hle` only, the switches `interp` and `mips-bus` (docs/design.md, "Build switches"), the BIOS area (an HLE area), `main.lisp` |
| `package.lisp` | the package and its exports |
| `hosts.lisp` | the host interfaces it calls: pads, audio, the Vulkan device layer (declared again: the PS3's areas and the RSX presenter are not loaded) |
| `sched.lisp` | the clock (CPU cycles), device events, video timing (lines, hblank, vblank), the interrupt controller, the run loop and the HLE trap range |
| `disc.lisp` | disc images: CUE sheets and their BIN tracks, raw sectors, the ISO 9660 file system through `src/lib/iso.lisp` |
| `rcnt.lisp` | the three root counters (timers): a bank of src/dev/timer/rcnt, with the PS1's clocks, gates and IRQs |
| `dma.lisp` | the DMA controller: seven channels, block and linked-list modes, OTC, DICR and IRQ3 |
| `cdrom.lisp` | the CD-ROM controller: commands, responses, queued interrupts, reads, CD-DA play, XA-ADPCM routing |
| `card.lisp` | memory cards: the SIO sequences (read, write, get ID), blank cards, their files (`--cards`) |
| `sio.lisp` | SIO0: the controller and memory card ports, a digital pad on port 1 |
| `spu.lisp` | the SPU: its 24 voices a bank of src/dev/audio/spu (ADPCM, ADSR, noise, pitch modulation: shared with the PS2's SPU2), SPU RAM and transfers, IRQ9, the capture buffers, reverb, CD audio (CD-DA, XA-ADPCM) mixing, audio out through the audio state at the host's rate |
| `mdec.lisp` | the MDEC: run-length decoding, IDCT, YUV to RGB, monochrome; DMA0/DMA1 |
| `bus.lisp` | the memory map: RAM mirrors, scratchpad, I/O ports, the BIOS ROM, bus errors, cache isolation; the CPU's loads, stores and fetches (`mips-bus-*`) |
| `present.lisp` | showing the display area of VRAM through Vulkan at each vblank; frame hashes |
| `main.lisp` | the emulator binary's entry: options, boot, the run, the summary |
| `bios/` | the HLE BIOS (below) |

## The machine

* **Memory.** The core's flat guest memory holds the PS1's physical
  space: RAM at 0 (2 MiB, mirrored to 8 MiB), the scratchpad at 1F800000h,
  the ROM's range at 1FC00000h; staging buffers of the loaders live past
  them (60000000h, `src/lib/util.lisp`). KUSEG, KSEG0 and KSEG1 map to it
  by masking (KSEG2: the cache control register only). Every load, store
  and fetch of the CPU goes through `bus.lisp` (src/isa/mips/bus.lisp
  routes them there in this build); I/O accesses of 8, 16 and 32 bits go
  to the devices' ports. Bus errors (DBE) for unmapped addresses; stores
  are dropped while SR.Isc isolates the cache, and clear their line in the
  instruction cache.
* **Time.** CPU cycles in `*now*`. An instruction costs its fetch: 1 from
  the instruction cache (src/isa/mips/icache3k.lisp, 4 KiB, KUSEG and KSEG0
  while FFFE0130h's bit 11 has it on), plus a miss's refilled words at a
  cycle each from RAM or at the ROM's access time; uncached, 1 and its
  region's access time (RAM's 6 waitstates, the ROM's and expansion 1's
  Delay/Size). A load waits on top: 6 cycles from RAM, none from the
  scratchpad, the BIOS ROM's, expansion 1's, the CD-ROM's and the SPU's
  access time less a cycle, 2 from another port (DuckStation's figure: no
  document gives one); a store waits for nothing (the write queue's 4 words;
  how fast it empties no document gives). MFHI and MFLO wait for a multiply
  (6, 9 or 13 cycles by rs's size) or a divide (36) to end, and a GTE read
  or command for the running command (its cycles from [PSXSPX]'s list;
  src/isa/mips/timing3k.lisp). `--cpi N` makes every instruction N instead.
  Devices keep event slots; the run loop runs
  them when due. Video: 3413/3406 GPU clocks a line (NTSC/PAL), 263/314
  lines, vblank (IRQ0) at line 240, as [XPS1EMU]; GPU clocks to CPU cycles
  by the exact ratio of 53.693175/53.203425 MHz to 33.8688 MHz. A run is a
  function of the image and the input only.
* **Interrupts.** I_STAT/I_MASK drive Cause.IP2; the CPU takes them in
  `r3000a-sys-step` (src/isa/mips/cop0r3k.lisp).
* **Timers.** Counted lazily (brought up to now when read, written or at
  their event); sources system clock, /8, hblank, dotclock; target and
  overflow IRQs, one-shot/repeat, pulse/toggle. Synchronisation modes:
  timer 2's stop modes, timer 1's reset at vblank; the others run free.
* **DMA.** A transfer moves its words at once and completes after one
  cycle a word (at least 64; the SPU's by its access time, the MDEC's
  output by the decoder's, 16 to 64): CHCR.24 clears, DICR's flag and IRQ3.
  Channels: MDEC in and out (DMA1 waits for the decoder's output), GPU
  (block, linked list, VRAM reads), CD-ROM, SPU, OTC.
* **CD-ROM.** Command acknowledgement after 50401 cycles (Init 81102),
  second responses after the documented delays, reads at 75 or 150
  sectors a second, queued interrupts (INT1 replaced by a newer sector),
  BFRD into the data FIFO (800h or 924h bytes), GetlocL/GetlocP,
  GetTN/GetTD from the CUE, GetID with the region of the disc's license
  sector, Play (CD-DA) with report and auto-pause, XA filter and
  routing.
* **SIO0.** Port 1 is a digital pad (the platform's pad 0); port 2 has
  none. Memory cards with `--cards` (files in the platform's file system,
  written back a frame at a time), else none.
* **SPU.** Voices, envelopes, noise, pitch modulation, the CD input, the
  capture buffers (CD left/right, voices 1 and 3, with their IRQ: what
  Vib-Ribbon builds its levels from), reverb (at 22050 Hz, without the
  FIR resampling; silent without ATTR.7; dev/audio/spu's network), the main
  volume. Output: the audio state's (docs/audio.md): the 44.1 kHz mix to
  the host's ring at `--audio-rate` by `--audio-resample`'s rule, in
  place (`--audio-out` writes it raw; 44100 gives the SPU's own frames).
* **MDEC.** Colour and monochrome macroblocks by psx-spx's algorithms
  (real IDCT with the scale table), compared with xps1emu's decoder.
* **GPU.** `src/isa/psxgpu`; GPUSTAT's odd-line and field bits come from the
  video timing. The picture: the display area converted to RGBA8 and
  shown by the vulkan resolute's device layer (a window, or offscreen: PPMs
  with `--dump-frames`; with `--width`/`--height` the display's size, they
  are its exact pixels).

## The HLE BIOS (`bios/`)

No BIOS image is needed. The kernel's RAM (0000h-FFFFh) is laid out as the
real one's ([PSXSPX] "BIOS Memory Map"): vectors at 80h/A0h/B0h/C0h jump
into a trap range of the ROM's addresses (BFC10000h-BFC1FFFFh) that the run
loop hands to the HLE; the A, B and C tables in RAM point there (games
patch them). Functions are Lisp (`calls.lisp`): the C library (strings,
memory, numbers, heap, printf to the console), files on the disc's ISO
9660 (cdrom: paths), PS-X EXE loading and Exec, events (EvCBs in RAM:
open, enable, test, wait, deliver), threads (TCBs), root counters, the
pads (InitPAD/StartPAD buffers at vblank), the GPU helpers, interrupt
chains (SysEnqIntRP), SetCustomExitFromException, memory cards
(_card_info and the sector functions on the cards of `--cards`, and their
files on "bu00:" and "bu10:": open and make, read, write, lseek, close,
firstfile2/nextfile, erase, rename, format, `bu.lisp`), and the exception
handler (interrupts, syscalls 1-3, breaks). `--bios FILE` runs a real
BIOS image instead (untried: no image at hand).

The ROM's Kanji font, which Japanese programs draw their text from
(B(51h) Krom2RawAdd gives a Shift-JIS code's glyph address): charsets 2
and 3 at BFC66000h and BFC69D68h as [PSXSPX] "BIOS Character Sets" places
them, with OpenBIOS's glyphs, the public domain Shinonome 14-dot font in
the BIOS's 16x15 format ([OPENBIOSFONT]), which `cmake/ps1.cmake` fetches
at configure time; the boot puts them there (`kanji.lisp`). A build that
could not fetch them says so at boot, and Krom2RawAdd answers -1. The
8x15 charsets past them (ASCII, BFC7F8DEh) are not there.

Guest functions the BIOS calls (event callbacks, interrupt handlers,
qsort's comparison) run on the machine as the real BIOS's do: the HLE sets
the CPU up to call one with its return address at BFC1FFF0h, and resumes
from a continuation frame when it returns (`kernel.lisp`); the host never
recurses into the machine.

The boot: the hardware as the BIOS leaves it, SYSTEM.CNF's BOOT, TCB, EVENT
and STACK, the executable loaded and started in kernel mode with
interrupts off. `--exe` side-loads a PS-X EXE instead.

## State

Vib-Ribbon (Europe) boots and plays: its loader reads its files through
the CD-ROM controller and Execs the title program, which shows the "Sony
Computer Entertainment Europe" screens, the NanaOn-Sha logo and the
title's animations with its XA-ADPCM music; its frames 100 to 700 equal
[XPS1EMU]'s byte for byte (frame 300 differs by a step of its fade), later
ones show the same scenes at other animation phases (the two time the CPU
differently). With a pad (tests/sys/ps1/game.pad) the title menu's GAME
loads the game program, whose menus lead to the first stage: Vibri runs
along the ribbon with its obstacles while the CD-DA track plays (the game
reads the music through the SPU's capture buffers to build the level;
[XPS1EMU] stops at that point, "LOADING").

Speed (the host's one core): interpreted, 40-110 M instructions a
second; a frame runs about 560 000 of them (an instruction a cycle from the
cache), so 70-250 frames a second (PAL needs 50). Recompiled on x86-64
(docs/rec.md, "The R3000A on x86-64"), a game from boot for 3000 frames
(`--no-gpu --deterministic`, 3 rounds of each, the machine to itself):
222 frames a second interpreted, 411 recompiled (57 and 107 M instructions
a second), 1.83 to 2.28 times as fast in each scene after the boot (a
logo, a movie, a title screen).

Missing or approximate: the write queue's stalls, the GPU's drawing
time and texture cache, timers' synchronisation modes but two, the
CD-ROM's exact timings and the sound map, the XA decoder's interpolation
(samples repeated, not the 7-tap filter), the SPU's reverb resampling and
sweep phase, undelete on the memory card files of the HLE, lightguns, analog
pads, multitaps, SIO1, the expansion port.

## Tests (`tests/sys/ps1`, in a ps1 build)

| Test | What |
|---|---|
| `ps1_dev` | the devices on hand-made cases: the interrupt controller, a timer's target IRQ and prescaler, DMA6 (OTC) and DICR, the CD-ROM without a disc, the pad's SIO sequence, a memory card read and written, an SPU voice, the reverb |
| `ps1_spuvoice` | the SPU's voices through its ports: five voices over eight phases of 512 samples (every ADPCM filter, the ADSR's modes, pitch modulation, noise, the flags), every sample of the two captured voices hashed |
| `ps1_mdecdiff`, `lower_ps1_mdecdiff` | random colour macroblocks decoded by [XPS1EMU]'s mdec.c (built on the host, `mdecdiff.c`) and here: every output word |
| `ps1_kanji` | the Kanji font in the ROM after the boot: B(53h) Krom2Offset and B(51h) Krom2RawAdd for the first and last codes of both charsets, a digit, Latin, kana and the kanji around a JIS row's trail byte 7Fh, each glyph drawn in the golden file; without the font's files, or one of the wrong size, the boot's message and -1; fails in a build without them |
| `ps1_disc` (label `disc`) | `XSPE_TEST_PS1_CUE` (Vib-Ribbon) booted in the binary, headless, deterministic, 1000 frames: the hashes of every 100th frame and the run's counts against `tests/golden/ps1_disc.out`; skipped without the image |
| `ps1_game` (label `disc`) | the same for 3000 frames with `game.pad`: the menus, then the first stage playing |

## The command line

`kit [options] IMAGE`. The options and settings of every machine, what the
command line refuses and what a run says first are in
[docs/run.md](../../../docs/run.md#options-of-every-machine). This page has
the machine's own.

<!-- modes -->
Modes: `hle` (the first is the default; `-DXSPE_MODE`).

<!-- options -->
| Option | Default | |
|---|---|---|
| `--exe` | off | IMAGE is a PS-X EXE, side-loaded with the HLE BIOS; refused with `--bios` |
| `--bios FILE` | the HLE BIOS | a BIOS image (512 KiB) in the ROM, which boots the disc itself |
| `--cards` | off: no cards | memory cards in both slots: `FS-ROOT/ps1/card1.mcd` and `card2.mcd`, made blank when absent |
| `--frame-hash N` | 0: never | print `frame F hash H size WxH draws D` every N frames: an FNV-1a hash of the displayed picture's RGB (what the tests compare; needs no GPU) |
| `--present-every N` | 1 | show one frame in N (headless: write one PPM in N), 1 or more |
| `--show-vram` | off | show all of VRAM (1024 x 512) instead of the display area |
| `--raster N` | 0 | 1: the GPU's primitives also drawn on Vulkan, exactly (src/present/raster.lisp), and VRAM shown from there; the machine's VRAM stays the reference's; 0 or 1, and 1 is refused with `--no-gpu` |
| `--raster-check N` | 0: never | every N frames shown, the Vulkan VRAM read back and compared with the reference's (`raster check frame F: VRAM equal`); refused without `--raster 1` |
| `--raster-check-draws N` | 0: never | with `--raster 1`: after each primitive the GPU host drew, its rectangle against the reference's; the first N that differ are named with their state |
| `--cpi N` | the R3000A's costs | every instruction N cycles, 1 to 64, instead of the R3000A's costs: 1 from the instruction cache, a miss's words refilled on top, an uncached fetch at its region's access time (RAM 7, the BIOS ROM from its Delay/Size), a load's wait for its memory |
| `--cd-read-speed SPEED` | 1 | a double-speed data read's sectors and seeks: `1` the console's pace, `2`, `4` or `8` times as fast, or `max` (each next sector 2000 cycles after the program read the last one's data); single speed, XA-ADPCM, CD-DA and real-time sectors keep the console's pace, and above 1 a program that relies on the drive's fixed rate breaks (docs/run.md, "The PS1's CD drive speed") |
| `--video-aspect ASPECT` | 4:3 | the window's shape for the picture: `4:3`, `16:9`, or `stretch` (it fills the window); the PS1 tells the game nothing, so `--video-out auto` changes nothing in the machine (docs/run.md, "Video out") |
| `--gpu-record FILE` | none written | every GPU port word to FILE as a Lisp form `(w PORT WORD)`, for a replay |

Its own settings (environment variables; the Option cell has the option that sets one):

<!-- settings -->
| Variable | Option | |
|---|---|---|
| `KIT_PS1_GPU_RECORD` | `--gpu-record` | a file every GPU port word is written to, as a Lisp form `(w PORT WORD)`, for a replay |
