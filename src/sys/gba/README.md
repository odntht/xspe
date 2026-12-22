<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/gba: Nintendo Game Boy Advance

The GBA as xspe runs it: the ARM7TDMI (`src/isa/a32`'s model `arm7tdmi`, recompiled to x86-64 by
default, the pair a32x86, a block at a time with the interpreter's clock: `src/sys/gbads/cpu.lisp`;
`--interp` interprets) runs a cartridge from the state the BIOS's boot leaves it in; no BIOS image runs, its calls
are answered by an HLE. A port of [SCARLETNX-AGB]'s `src/agb` (`docs/refs.md`): its own
files' behaviour; the files it took from mGBA (MPL-2.0) are read for facts only, the
behaviour written from those facts and [NBA]. Build with `-DXSPE_MACHINE=gba`; run
`build-gba/kit.gba.arm7tdmi.hle IMAGE.gba`.

## The hardware

- CPU: ARM7TDMI (ARMv4T) at 16.777216 MHz.
- Memory: the BIOS 16 KiB, EWRAM 256 KiB (a 16-bit bus, 2 wait states), IWRAM 32 KiB, VRAM
  96 KiB, the palette 1 KiB, the OAM 1 KiB; the cartridge's ROM up to 32 MiB and its save
  memory.
- Video: 240 x 160, tile modes 0-2 and bitmap modes 3-5, 128 objects, affine backgrounds; a
  line 1232 cycles, a frame 228 lines (59.7275 a second).
- Also: 4 DMA channels, 4 timers, the Game Boy's four sound channels and two DMA sound
  channels, the serial port, the keypad.

## Areas

| Area | Files | What |
|---|---|---|
| `sys/gbads` (the base) | | what the GBA shares with the DS ([README](../gbads/README.md)): the board's clock, events and IE/IF/IME, the run loop, the four timers, the BIOS's IRQ stub, waits and the calls both have, the run interface's functions |
| `sys/gba` (the machine) | `base.lisp` | the GBA's parameters of `sys/gbads`: 7 event slots, IE and IF of 14 bits, the BIOS at 0-3FFFh, its fetch a cycle, the bus counting each access's cycles |
| | `params.lisp`, `sched.lisp` | the board's constants, its event slots and interrupt bits, the cartridge's extent, the BIOS's last fetched opcode |
| | `bus.lisp` | the memory map (`src/isa/a32/bus.lisp`, the a32-bus switch) with each access's cycles: WAITCNT's wait states, sequential accesses, the open bus, the BIOS read from outside it, VRAM's mirror and the bitmap modes' hole, byte writes to the palette, VRAM and the OAM; for the recompiler, the code a block may hold, its fetches' cycles, and the lines of the work RAMs a store drops its blocks from |
| | `save.lisp` | the save memory (its tags, SRAM and flash: [gbads](../gbads/README.md)'s `savemem.lisp`): the EEPROM of 512 bytes or 8 KiB, its requests a bit a halfword and its busy time; its file with `--saves` |
| | `gpio.lisp` | the cartridge's GPIO port at C4h-C9h of each window and the real-time clock on it (the ROM's SIIRTC_V tag): its serial protocol, the date and time in BCD from the host's clock in UTC, or from 2026-01-01 with `--deterministic` |
| | `cart.lisp` | the cartridge: the ROM image, its header's checks (the entry branch, the fixed byte, the complement check), a 1 MiB image's mirror |
| | `apu.lisp` | the sound ([NBA]'s): the PSG's two square channels (the first with its sweep), wave channel and noise channel, with their length counters and envelopes on the 512 Hz frame sequencer, are `src/dev/audio/psg`'s (the Game Boy's APU makes them too), at 060h-084h; FIFOs A and B fed by their DMA at their timer's overflows; the mixer at 32768 << SOUNDBIAS's resolution Hz with the PSG's and the FIFOs' volumes and the bias, out to the host at 48 kHz |
| | `dma.lisp` | the four DMA channels: their starts (at once, the blanks, the sound FIFOs, the video capture), steps, repeat, interrupts, the bus time the CPU waits out, the latch of a read of nothing |
| | `lcd.lisp` | the display's timing: lines, the blanks, DISPSTAT, VCOUNT and their interrupts, the DMA starts |
| | `io.lisp` | the registers: what each read gives (the registers that read back, those that read 0 or the open bus), the keypad and its interrupt, WAITCNT, POSTFLG, HALTCNT, the internal memory control; the devices' registers kept as written |
| | `gpu.lisp`, `gpushow.lisp` | the display: src/isa/nds2d's 2D engine as the GBA's (an engine made with `:agb 1`: 240 dots, BG modes 0-5, its 5-bit colour effects, its objects' mapping), over the board's VRAM, palette and OAM; a line made at its horizontal blank; the frame through the presenter, 240 x 160 (gpushow.lisp is part of XSPE_MACHINE_MAIN) |
| | `cpu.lisp`, `boot.lisp`, `main.lisp` | the events the board's loop runs and the run's summary, the boot's state (the stacks, the registers, the display at line 126), the program (options, the state hash) |
| `sys/gba/bios` (HLE) | `bios.lisp` | the BIOS's places and addresses for `sys/gbads/bios.lisp`'s IRQ stub and waits (the handler at 03007FFCh, its last fetched opcode), the SWI vector (each call's number and registers; Div, DivArm, Sqrt, CpuSet, CpuFastSet, BitUnPack, LZ77, Huffman, run length and the difference unfilters are `sys/gbads/bios.lisp`'s), Halt, Stop, IntrWait and VBlankIntrWait as the BIOS waits |
| | `calls.lisp` | the GBA's own calls that end at once: ArcTan, ArcTan2, GetBiosChecksum, BgAffineSet, ObjAffineSet, RegisterRamReset, SoftReset, SoundBias, MidiKey2Freq, MultiBoot (no cable), SoundDriverGetJumpList; the BIOS's sound driver said once, not described |

The machine calls the HLE only through the hooks `sys/gbads/board.lisp` declares (`bios-call`, ...):
without the hle mode they say what is missing, once.

## Not described yet

- The serial port: its registers are kept as written.
- The sound's analog filter; a test of the mixer's samples (gba_sound checks the channels'
  states and the FIFOs' DMA, not what reaches the host).
- The display within a line (a register written during a line takes effect at the next), its hold
  on VRAM, the palette and the OAM, the objects' limit of cycles a line, the green swap, the
  console's unlit screen's colours.
- The CPU's pipeline: an instruction stored over one of the next two that the CPU fetched
  already runs as stored, not as fetched (jsmolka's nes ROM checks it; it fails its test 1).
- A DMA channel of higher priority taking the bus from one that runs, the two cycles before a
  channel starts, the cartridge's DMA request.
- The BIOS's own time for a call, its sound driver (the games' own players run without it),
  HardReset.
- MultiBoot images; a rumble cartridge's motor (its pin kept, no host rumble); the clock's alarm
  and a write of its date.
- The cartridge's prefetch unit, the PPU's hold on VRAM; the three
  cycles an interrupt's line takes to rise.
- An LLE mode (the BIOS image run).

## Inputs

Cartridges are the user's: no game, BIOS or firmware goes into git. The tests run programs of
ours assembled from `tests/sys/gba` (`docs/tests.md`), and jsmolka's gba-tests from a local
checkout (`XSPE_GBA_TESTS_DIR`, [GBATESTS]).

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
| `--saves` | off: kept in memory for the run | the cartridge's save memory in a file: `FS-ROOT/gba/<game code>.sav` |
| `--frame-hashes` | off | say each frame's hash (its pixels) |
| `--state-hash` | off | at the end: a hash of the CPU's registers and of the work RAMs |
