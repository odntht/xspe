<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/nds: Nintendo DS

The DS as xspe runs it: the ARM9 (an ARM946E-S, `src/isa/a32`'s model `arm946e`,
recompiled to x86-64 by default, the pair a32x86, a block at a time on the interpreter's clock:
`src/sys/gbads/cpu.lisp`; `--interp` interprets) runs a game's card image from the state the
firmware leaves it in (a direct boot). The ARM7 (an ARM7TDMI, the model `arm7tdmi`, the build's second: `XSPE_A32_MODELS`
is `arm946e arm7tdmi`) runs the card's own program when the card has no SDK's module parameters
(homebrew: calico's or libnds' ARM7 program, beside the ARM9 as the PS2's IOP beside its EE);
an SDK's card has its ARM7 side answered by an HLE in the mode `hle`, and its own ARM7 program
run in the mode `mle` (`-DXSPE_MODE=mle`). A port of [SCARLETNX-NDS]'s
`src/nds` (`docs/refs.md`). Build with `-DXSPE_MACHINE=nds`; run
`build-nds/kit.nds.arm946e.hle [--bios7 FILE] [--saves] IMAGE.nds`.

The mode `lle` (`-DXSPE_MODE=lle`) has neither HLE: both CPUs start at their reset vectors in the user's own
BIOSes and firmware, `kit.nds.arm946e.lle --bios9 FILE --bios7 FILE --firmware FILE [IMAGE.nds]`. The firmware
starts the card by itself, from its reset through its KEY1 commands; without an IMAGE the slot is empty.
The CPUs run in step there, one bus cycle at a time: 11.0 s of a firmware's start take 14.2 s, where a slice of 32
cycles takes 9.9 s (measured on one PC, four runs at once).
A save state of an `lle` run holds the guest's memory, the user's BIOSes and firmware with it: do not share one.

## Areas

| Area | Files | What |
|---|---|---|
| `sys/gbads` (the base) | | what the DS shares with the GBA ([README](../gbads/README.md)): the board's clock, events and IE/IF/IME, the run loop, the four timers, the BIOS's IRQ stub, waits and the calls both have, the run interface's functions |
| `sys/nds` (the machine) | `base.lisp` | the DS's parameters of `sys/gbads`: two CPUs (each its timers, IME, IE and IF), 14 event slots, IE and IF of 32 bits, the BIOS from FFFF0000h on, two instructions a bus cycle, the ARM7 catching up every 32 bus cycles (in `lle`, each one) |
| | `params.lisp`, `sched.lisp` | the board's constants, its event slots and interrupt bits, the hooks of the HLE ARM7 |
| | `vram.lisp` | the nine VRAM banks, their mapping from VRAMCNT, the GPU's view (`nds-vram-read`, `-write`, `nds-pal-read`, `nds-oam-read`) |
| | `bus.lisp` | the ARM9's memory map (`src/isa/a32/bus.lisp`, the a32-bus switch): ITCM, DTCM, main memory, the shared WRAM by WRAMCNT, the registers, palettes, VRAM, OAM |
| | `dma.lisp` | the four DMA channels and their start modes (the four timers are `sys/gbads/timers.lisp`'s) |
| | `key1.lisp`, `card.lisp` | the card image's loader (the header, the two programs, the backwards LZ, the module parameters, the overlays and the FAT checked, the secure area: KEY1 only with `--bios7`), the card slot (ROMCTRL, the commands B7h, B8h, 90h, in `lle` those of the card's start too, the data port) |
| | `save.lisp` | the card's save memory: its file (`--saves`), and its chip on AUXSPI ([MELONDS]'s: EEPROMs and flash, their pages, the EEPROMs' block protection; which one by `--save-size`, the game's own request block, or the file's size; a guess writes no file); in `lle` the file of the firmware's settings |
| | `gbaslot.lisp` | the GBA cartridge of `--gba-card` in the second slot ([MELONDS]'s): its ROM, its SRAM or flash by the image's tag, its save file |
| | `spu.lisp` | the sound hardware: 16 channels (PCM8, PCM16, IMA-ADPCM, square, noise), the mixer at 32728.5 Hz, out to the host at 48 kHz (`host-audio-block`); the two capture units, the mixer's sides to memory |
| | `lcd.lisp` | 2130 cycles a line, 263 lines: DISPSTAT, VCOUNT, their interrupts, the DMA starts, `nds-gpu-line`, `nds-gpu-vblank`, `nds-gpu-draw` |
| | `io.lisp` | the registers: keys, the divider, the square root, the IPC sync and FIFO, VRAMCNT, WRAMCNT, POSTFLG, EXMEMCNT; the GPU's ranges go to `nds-gpu-io-read`, `-write`; no$gba's debug port, a line for each CPU |
| | `ipc.lisp` | the IPC port's two sides for an ARM7 that runs its program ([MELONDS]'s): the sync registers, two FIFOs of 16 words, their interrupts and the error bit |
| | `dma7.lisp` | the ARM7's four DMA channels, DMA 4-7 ([MELONDS]'s): at once, at the vertical blank and from the card, on the ARM7's bus |
| | `arm7cpu.lisp`, `bus7.lisp`, `io7.lisp` | the ARM7 that runs its program: its steps on the model `arm7tdmi`, the build's second (an instruction a bus cycle), interrupts, HALTCNT and start state; its memory map (main memory, the shared WRAM by WRAMCNT, its own 64 KiB); its registers (DISPSTAT, the timers, the keys, the IPC side, IME/IE/IF, HALTCNT, POWCNT2, the sound; DMA 4-7 kept, nothing copied) |
| | `wifi.lisp` | the Wi-Fi's registers, RAM and ports for an ARM7 that runs its program ([MELONDS]'s), with nobody in the air: its interrupts, the transceiver's power, resets, the microsecond and beacon counters, the baseband's and RF chip's serial ports, and frames sent, which go nowhere |
| | `spi.lisp`, `rtc.lisp` | the ARM7's SPI bus ([MELONDS]'s): the power chip (its power off ends the run), the firmware's flash, the touch screen; the RTC chip's serial port, its interrupts (the alarms, each minute, 1 to 16 Hz) and its date set, and the clock both it and the HLE ARM7 read (the host's in UTC; `--deterministic`: 2026-01-01) |
| | `gpu.lisp`, `gpushow.lisp` | the display's glue: the board's calls to the 2D and 3D engines (src/isa/nds2d, src/isa/ndsgx), both screens to the presenter (gpushow.lisp is part of XSPE_MACHINE_MAIN) |
| | `bands.lisp` | `--check-bands`: each frame's 2D made a second time from the marks of what changed between its lines (`vram.lisp`), in bands as a GPU would draw it, and compared; at the end what differed, and how many bands and draws the frames took |
| | `cpu.lisp`, `boot.lisp`, `main.lisp` | the CP15 hook (`arm-cp15-written`: the TCMs, the vectors, the wait for interrupt), the events the board's loop runs (a frame until line 192) and the run's summary, the direct boot, the program (options, frame hashes of the pixels, the state hash, `--watch ADDR`: the ARM9's writes to a word) |
| | `coldboot.lisp` | the run's start: the direct boot, or in `lle` the user's BIOSes and firmware loaded and both CPUs at their reset vectors |
| `sys/nds/bios` (service: `hle`, `mle`) | `bios7.lisp` | the ARM7 BIOS, for an ARM7 that runs its program: the IRQ stub and waits at its places (the handler at 0380FFFCh), its SWIs (WaitByLoop, IntrWait, VBlankIntrWait, Halt, CustomHalt, SoundBias, the sound tables GetSineTable, GetPitchTable and GetVolumeTable (`bios7tab.lisp`), IsDebugger, GetCRC16 shared with the ARM9's; Div, CpuSet, CpuFastSet, Sqrt, BitUnPack and the decompressors are `sys/gbads/bios.lisp`'s) |
| | `bios.lisp` | the ARM9 BIOS: its places and addresses for `sys/gbads/bios.lisp`'s IRQ stub and waits (the handler at the DTCM's end), the SWIs (GetCRC16, WaitByLoop, Halt, IntrWait, VBlankIntrWait, IsDebugger, CustomPost; Div, Sqrt, CpuSet, CpuFastSet, BitUnPack, LZ77, Huffman, RL and the diff filters are `sys/gbads/bios.lisp`'s, the GBA's too) |
| `sys/nds/arm7` (HLE: `hle` only) | `pxi.lisp`, `sndtab.lisp`, `seq.lisp`, `sound.lisp`, `hooks.lisp` | the ARM7's services over the FIFO: the handshake, the firmware's flash, the RTC (the host's clock, UTC), touch, power, mic (silent), the save memory (`--saves`), the SDK's sound driver (its commands, alarms, the sequence player with its tracks, instruments, envelopes, sweeps and LFOs); wireless gets no answer |

The machine calls the HLE only through the hooks `sys/gbads/board.lisp` and `sched.lisp` declare (`bios-call`,
`arm7-send`, ...): in a build without an area they say what is missing, once.

## Choices

The maintainer chose:

- B (a): the card's save memory goes to a file only with `--saves`, as `FS-ROOT/nds/<game code>.sav`.
- C (a): the clock (RTC) is the host's in UTC (the platform gives no time zone); `--deterministic`
  starts it at 2026-01-01 00:00:00. A date the ARM7's program writes to the RTC holds for the run.
- D (a): the sound driver's commands 04h, 1Ah, 1Bh and 1Eh-20h stay described from the games'
  own arguments, marked *(unverified)* until a primary source says what they are.
- E: VRAM banks mapped over one another read as their OR, and WRAMCNT=3 leaves the ARM9 no
  shared WRAM (it reads 0), as [SCARLETNX-NDS] has them.
- The SDK split (a): SDK 2.0 builds from step 7532h number the sound driver's commands two short
  from 2 on, those from 4000h to 7531h three short, as the games' traces show; the line moves if a
  game contradicts it. *(unverified)*
- Power request 61h (a): the later SDKs' utility, answered 0300E100h as melonDS's melonHLE has it in
  a branch it does not take. *(unverified)*

## Not described yet

- A sound capture unit's other sources (SNDCAPCNT bit 1, channel 0 or 2 instead of the mixer, and bit 0, the unit's
  output added to that channel; the mixer's samples are taken): melonDS does not describe them.
- In `lle`: the firmware file is never written, and what the firmware writes of its flash below 3FA00h lasts for the
  run only; a page write's wrap at 256 bytes and its time. Both CPUs share one ROMCTRL, AUXSPICNT and card command,
  where the console has each its own; a card's block is there at once.
- HALTCNT's GBA mode: the DS ends there, as the console's does until its power goes off; this is said and the run
  ends. No GBA is in this build to go on with. The serial port's transfers: its registers only keep what is written.
- The Wi-Fi's radio: reception, a network, melonDS's access point and multiplayer, and WEP (a WEP frame sent gets
  melonDS's fixed check word). A CMD frame's clients never reply. melonDS's 8 microsecond step is not kept: what it
  does at a step happens at its own microsecond.
- The lid: there is no input for it, so it stays open and its opening never wakes a sleeping console. Sleep
  (HALTCNT's mode 3) wakes on the ARM7's keypad and RTC interrupts.
- The save chip's status bits kept over runs (BP0, BP1, SRWD) and its /W pin, a write's time, and the 8 MiB chips and
  more (NAND).
- The ARM7's DMA at a wireless interrupt or from the GBA slot (such a channel is said once and copies nothing), the RTC's 32 kHz
  output, the wireless in `hle`.
- The GBA cartridge's EEPROM and what else it has in its ROM's space (the GPIO port): a 16- or 32-bit write there
  is said once and lost.
- The protection unit's checks, the caches, wait states (the cycle counts are flat).

## Inputs

Card images, and the ARM7 BIOS for an encrypted secure area, are the user's: no game, BIOS,
firmware or key goes into git; tests take them through `xspe_test_input` (`tests/input.cmake`,
`tests/sys/nds/tests.cmake`).

## The command line

`kit [options] IMAGE`. The options and settings of every machine, what the
command line refuses and what a run says first are in
[docs/run.md](../../../docs/run.md#options-of-every-machine). This page has
the machine's own.

<!-- modes -->
Modes: `hle`, `mle`, `lle` (the first is the default; `-DXSPE_MODE`).

<!-- options -->
| Option | Default | |
|---|---|---|
| `--bios7 FILE` | none | the DS's ARM7 BIOS (16 KiB): it decrypts a card image's encrypted secure area; `lle` runs it |
| `--bios9 FILE` | none | `lle`: the DS's ARM9 BIOS (4 KiB), which the ARM9 starts in |
| `--firmware FILE` | none | `lle`: the DS's firmware (256 KiB), which the ARM7's BIOS starts |
| `--gba-card FILE` | none | a GBA cartridge image in the second slot (at most 32 MiB): its ROM at 08000000h, its SRAM (32 KiB) or flash (64 or 128 KiB) at 0A000000h, by the tag in the image; with `--saves` in `FS-ROOT/nds/<GBA game code>.gba.sav`; what that file has past the chip's bytes stays in it |
| `--watch ADDR` | 0: none | say each write of the ARM9 to the word at ADDR: its width, value, frame and pc |
| `--saves` | off: kept in memory for the run | the card's save memory in a file: `FS-ROOT/nds/<game code>.sav`; in `lle` also the firmware's settings (the flash from 3FA00h, 1536 bytes: Wi-Fi and user settings) in `FS-ROOT/nds/firmware-<ID>.sav`, a file for each firmware, the firmware file unchanged |
| `--save-size BYTES` | the game's own word, else its file's size, else 8192 and no file | the save memory's size, the card's own (with a wrong one the game's writes land wrong in the save), for a program that drives its chip (`mle`, `lle`, homebrew): 512, 8192, 65536, 131072 (EEPROM), 262144, 524288, 1048576 (flash) |
| `--frame-hashes` | off | say each frame's hash (its pixels, both screens) |
| `--check-bands` | off | make each frame a second time from the marks of what changed between its lines, as a GPU would, and compare; at the end what differed, and how many bands and draws the frames took (`bands.lisp`) |
| `--state-hash` | off | at the end: a hash of the ARM9's registers and of main memory |
