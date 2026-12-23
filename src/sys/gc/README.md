<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/gc: Nintendo GameCube

The GameCube machine (`-DXSPE_MACHINE=gc`): the Gekko (`src/isa/ppc`, model `gekko`) runs a DOL
as the IPL leaves one, on the hardware around it. A program built with devkitPPC and libogc
boots, writes its picture to the XFB, reads the controllers and takes the VI's, the
decrementer's and the devices' interrupts. GX, the graphics processor, draws through its
reference rasterizer (`src/isa/gx`): the program's commands into the EFB and its copies to the
XFB and to textures; the presenter's Vulkan path for it is the next piece (below).

The facts are [DOLPHIN]'s (`docs/refs.md`: the files each device's header names) and the 32-bit
PowerPC manual's ([PPC32PEM]); each file says which it takes and what it leaves out.

## The hardware

- CPU: IBM Gekko (a PowerPC 750 with paired singles) at 486 MHz; its time base at 40.5 MHz
- Memory: 24 MiB MEM1, 16 MiB ARAM (behind the DSP's DMA), 16 KiB of locked cache
- GPU: ATI Flipper (GX, the TEV), the VI scanning out an XFB in Y'CbCr 4:2:2
- Audio: a 16-bit DSP (its ISA is `src/isa/gcdsp`, not run here yet), the AI

## Files

| File | What |
|---|---|
| `machine.cmake` | the build: the guest `ppc` (model `gekko`), recompiled to x86-64 by default (the pair ppcx86 searched for the model; `--interp` interprets), its accesses through the memory map (`ppc-bus`), the mode `hle` |
| `sched.lisp` | the clock (core cycles, `--cpi`), the devices' event slots (`src/lib/sched.lisp`), the time base (cycles / 12) and the decrementer's exception, the report of what no device describes |
| `pi.lisp` | the processor interface: the interrupt causes and mask, the CPU's FIFO registers, the Flipper's revision |
| `vi.lisp` | the video interface: its registers, the half-lines of each field, DI0-DI3, the beam's position, the XFB's address, width, stride and weave |
| `exi.lisp` | the expansion interface: three channels, immediate and DMA transfers, the IPL device's RTC, SRAM and UART |
| `si.lisp` | the serial interface: four channels, the poll, the communication buffer, a standard controller on each connected host pad |
| `dsp.lisp` | the DSP's interface: the mailboxes, the control register, the init microcode's mail (no DSP runs), ARAM and its DMA, the audio DMA's registers |
| `ai.lisp` | the audio interface: its control, the stream's sample counter and interrupt |
| `rvz.lisp` | WIA and RVZ headers, group lookup, Zstandard decoding and packed junk reconstruction |
| `di.lisp` | the disc interface: cover status, disc image mounting, DI commands (`INQUIRY`, `READ`, `READ_DISC_ID`, `SEEK`, `REQUEST_ERROR`) and DMA reads into RAM |
| `gx.lisp` | the write-gather pipe into GX (`src/isa/gx`), the CP's and PE's registers, the pixel engine's finish and token interrupts, the EFB at 08000000h for the CPU |
| `bus.lisp` | the memory map behind the BATs: MEM1, the locked cache, the devices' registers by width; the CPU's accesses (`ppc-bus-*`) |
| `dol.lisp` | the DOL and disc loader (HLE apploader boot of the main DOL, FST and `bi2.bin`), and the CPU and low memory as the IPL leaves them |
| `present.lisp` | the picture: the XFB to RGB (BT.601), its hash (`src/lib/picture.lisp`), each field's end |
| `loop.lisp` | the run loop (`run-until-frame-end` from `src/lib/sched.lisp`): interrupts, the Gekko's steps, exceptions to their vectors, events |
| `show.lisp`, `main.lisp` | the binary only: the picture through the presenter (`src/lib/picture.lisp`); the entry, its options and its summary (the run interface, `src/run/machine.lisp`) |

## What it shares

The Gekko is the PowerPC description's `gekko` model (`src/isa/ppc`, the PS3's Cell's instructions
with a 32-bit width, the 750's operating environment and paired singles), its accesses through the
`ppc-bus` switch as the MIPS and AArch32 machines' are. The event slots, the frame run loop (`run-until-frame-end`), the picture's hash, its
showing and a frame's end are `src/lib`'s, which the N64 and the PS1 use too; the command line, the run loop, save
states and the summary's line of times are the run interface's (`src/run`); the window, the pads and
the picture are the presenter's (`src/present`). The DSP's instructions are `src/isa/gcdsp`
(not run yet). What is the GameCube's own: its devices' registers and the DOL.

## The command line

`kit [options] IMAGE`. The options and settings of every machine, what the
command line refuses and what a run says first are in
[docs/run.md](../../../docs/run.md#options-of-every-machine). This page has
the machine's own.

<!-- modes -->
Modes: `hle` (the only one; `-DXSPE_MODE`).

<!-- options -->
| Option | Default | |
|---|---|---|
| `--frame-hash N` | 0: never | print `frame F hash H size WxH` every N frames: an FNV-1a hash of the VI's picture (needs no GPU) |
| `--cpi N` | 1 | the core cycles (486 MHz) an instruction takes, 1 to 64 |
| `--raster-check N` | 0: never | every N-th EFB copy or CPU read of the EFB after a draw, the GPU's EFB read back and compared with the reference rasterizer's, which draws beside it (`raster check copy C: EFB equal`, or `N of M pixels differ, the first (x,y) gpu RRGGBB, reference RRGGBB`); the GPU's EFB then carries on from the reference's; refused with `--no-gpu` |
| `--keys FILE` | none: an encrypted disc is refused | the Wii only: the common key, from your own console ([wii](../wii/README.md), "The common key") |
| `--nand FILE` | none: one erased block | the Wii's `lle` kit only: the console's flash with its spare bytes, 21000000h bytes, or 400h more with the console's keys ([wii](../wii/README.md), "The flash") |
| `--nand-rw` | off: what is written goes to `FILE.xov` | the flash's file is written in place |
| `--otp FILE` | a made-up console's | the Wii's `lle` kit only: the console's one-time memory, 128 bytes, or the 1024 of keys of a flash dump |
| `--make-nand FILE` | off | the Wii's `lle` kit only: makes the flash `FILE` from the titles of `--titles` and runs with it; never over a file that is there |
| `--titles DIR` | none: `/dev/es` knows the running title alone | the Wii only: the console's titles, from your own console, each in `DIR/TITLE/VERSION` ([wii](../wii/README.md), "The titles") |

`IMAGE` is a DOL or a GameCube disc image (`.iso`, `.gcm`, `.rvz` or `.wia`). Frames are the VI's fields (60 a second in NTSC). The pad is controller 1 on
SI channel 0 (any connected host pad is the controller on its channel): A is Cross, B Square, X
Circle, Y Triangle, Start Start, L L2, R R2, Z R1, the d-pad the d-pad, the stick the left stick
and the C stick the right one (`si.lisp`).

## What runs and what does not

- The IPL is not run (the only mode is `hle`): `dol.lisp` puts the CPU, its BATs, HID0-2 and
  low memory where the IPL leaves them.
- The 750's caches, pipeline and latencies are not described: each instruction takes `--cpi`
  cycles, a cache instruction acts on memory directly.
- The page table walk is not described: an address no BAT maps stops the run, said.
- The DSP does not run: the interface answers the IPL's init microcode's mail (as [DOLPHIN]'s
  DSP HLE does) and takes the CPU's mails unread (said once). ARAM and its DMA work; the audio
  DMA and the AI's stream make no sound.
- GX runs each command when it arrives, on the CPU (`src/isa/gx`, its gaps in its README): no
  lighting, lines, points, clipping, fog or indirect texturing yet, each said once; the picture
  shown is still the XFB from memory.
- [WIA and RVZ 1.0](https://github.com/dolphin-emu/dolphin/blob/master/docs/WiaAndRvz.md)
  containers are recognized by magic. The reader verifies both header hashes, loads the two
  indexes and caches one decoded group for boot and DI reads. It accepts stored WIA and RVZ
  groups, RVZ Zstandard and packed junk, with chunks up to 16 MiB, 4096 raw regions and
  131072 groups. Partitioned Wii images and other compression methods are unsupported.
- Logical disc images are detected by the DVD magic (`C2339F3Dh` at `1Ch`), mounted in DI with the
  cover closed, and HLE-booted via the `0420h` main DOL offset, FST and `bi2.bin` (no guest apploader
  code runs); DI `INQUIRY`, `READ`, `READ_DISC_ID`, `SEEK` and `REQUEST_ERROR` answer synchronously and
  raise PI's DI interrupt. With no disc mounted (a standalone DOL), the cover reads open and a DI command
  stops the run (said). No memory cards, no IPL ROM image (its bytes read 0, said once).
- Any register or address no device describes is said once (64 places at most), counted, and
  reads 0.

## What is missing, in order

1. GX on the presenter's Vulkan path (`src/isa/gx` is its reference): the TEV through
   `src/present/envshade.lisp`, the EFB in Vulkan images; then GX's gaps (lighting, clipping, lines
   and points, fog, indirect texturing)
2. The recompiler: the ppcx86 pair for the 32-bit model and its paired singles
3. The DSP: its microcodes run (`src/isa/gcdsp`, with a DSP ROM given locally) or in HLE; the
   audio DMA and the AI's sound out
4. The disc interface's audio streaming and real guest apploader execution (disc DMA reads and HLE apploader boot work)
5. The page table walk; memory cards on EXI

## Quirks to keep in mind

- Paired singles round to single precision on each operation; ps_ instructions see the FPR's two
  halves (`src/isa/ppc/ps.lisp`)
- Programs write GX commands to the write-gather pipe at 0C008000h; the CPU reads the EFB at
  08000000h (libogc's GX_PeekARGB)

## Inputs

- A DOL: a program built with devkitPPC and libogc (the tests use one of their own, assembled
  from the description). The IPL, game images and DSP ROMs stay local.
- No game, ROM, BIOS, firmware or key goes into git; tests take them through `xspe_test_input`
  (`tests/input.cmake`) or are left out (`docs/tests.md`).

## Tests

In a gc build (`tests/sys/gc/tests.cmake`): `gc_dev` (the devices on hand-made cases: PI, VI's
timing and interrupts, the XFB's pixels, EXI's SRAM, RTC and UART, SI's controller and poll, the
DSP's init mail, an ARAM DMA both ways, AI, DI), `gc_disc` (a synthetic `.gcm` disc image: header
detection, HLE apploader boot of its main DOL/FST/`bi2.bin`, cover-closed status, DI `INQUIRY`,
`READ_DISC_ID`, `READ` DMA, `SEEK`, `REQUEST_ERROR`, interrupts and live Gekko execution performing DI
DMA), `gc_rvz` and `lower_gc_rvz` (the same logical disc read as raw, WIA, stored RVZ and
Zstandard RVZ, including a cross-group FST and packed junk), and `gc_low` with `lower_gc_low` (a DOL of ours
boots, draws its XFB and takes the VI's and the decrementer's interrupts; evaluated and lowered
to C). The CPU's own are `tests/isa/ppc` (`ppu_g32`, `ppu_oea`, `ppu_ps`).
