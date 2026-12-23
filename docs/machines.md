<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Machines

## Index

* [Machines with code](#machines-with-code)
* [Directory layout and OS layers](#directory-layout-and-os-layers)
* [Skeletons](#skeletons)
* [The names](#the-names)
* [Shared work across the skeletons](#shared-work-across-the-skeletons)

Every machine of `src/sys`, and how far it is. A **skeleton** is future planning work: a
README that says what the machine is, what xspe has for it and where work can start, and a
`machine.cmake` that stops a build of it and names what is missing (`tests/sys/skeleton.cmake`
checks that it does). Replace both when the machine's first area is written.

## Machines with code

| Machine | `XSPE_MACHINE` | Where |
|---|---|---|
| PlayStation | `ps1` | `src/sys/ps1` |
| PlayStation 2 | `ps2` | `src/sys/ps2` |
| PlayStation 3 | `ps3` | `src/sys/ps3` |
| PlayStation 4 | `ps4` | `src/sys/ps4`, `src/os/orbis` |
| PlayStation 5 (CPU-drawn programs; no GPU) | `ps5` | `src/sys/ps5`, `src/os/orbis` |
| Microsoft Xbox Series X\|S (PE32+ titles load and run on the CPU; XMem and XGameRuntime's start; no GPU) | `xsx` | `src/sys/xsx`, `src/os/xbox` |
| Microsoft Xbox One (Gen8 profile on `src/os/xbox` and `src/sys/x64`: PE32+ titles, XMem and XGameRuntime HLE; no GPU) | `xone` | `src/sys/xone`, `src/os/xbox` |
| Windows x64 (WIP: PE32+ programs load with the virtual DLLs and DLL overrides; transpiles, not yet run or tested) | `win32` | `src/sys/win32`, `src/os/win32` |
| PlayStation Vita | `vita` | `src/sys/vita` |
| PlayStation Portable (programs load and run their threads; files, the GE, the display and audio not described yet) | `psp` | `src/sys/psp` |
| Nintendo Switch | `nx` | `src/sys/nx`, `src/os/horizon` |
| Nintendo Switch 2 (Cortex-A78C at EL0, GA10F GPU model with `mme2` and `sm86`, GPU presenter and NVN HLE hooks) | `ounce` | `src/sys/ounce`, `src/os/horizon` |
| Nintendo 64 | `n64` | `src/sys/n64` |
| Nintendo GameCube (a DOL as the IPL leaves one; `gx` described with a reference rasterizer) | `gc` | `src/sys/gc` |
| Nintendo Wii (Broadway with 8 BATs, 64 MiB MEM2, Hollywood MMIO and minimal synchronous IOS HLE on `src/sys/gc`) | `wii` | `src/sys/wii`, `src/sys/gc` |
| Nintendo Wii U (tri-core Espresso, MEM1/MEM2/MEM0, Latte/Hollywood MMIO, Cafe OS HLE and RPX/RPL + ELF32 loader) | `wiiu` | `src/sys/wiiu` |
| Nintendo DS | `nds` | `src/sys/nds` |
| Nintendo Game Boy Advance | `gba` | `src/sys/gba` |
| Nintendo Game Boy | `gb` | `src/sys/gb` |
| Nintendo Game Boy Color (on the Game Boy's machine) | `gbc` | `src/sys/gbc` |
| Nintendo Entertainment System (NTSC) | `nes` | `src/sys/nes` |
| Nintendo 3DS | `ctr` | `src/sys/ctr` |
| Nokia N-Gage (ARMv4T, 176x208 LCD, keypad/audio MMIO, Symbian OS 6.1 SWI HLE and E32/ELF32 loader) | `ngage` | `src/sys/ngage` |
| Apple iOS (AArch64 EL0 HLE on `src/os/darwin`: 24 MHz counter, 39-bit wide space, Darwin TLS `TPIDRRO_EL0`/`x18`, Mach-O 64-bit & `LC_DYLD_CHAINED_FIXUPS` loader, Darwin/XNU `svc #0x80` BSD/Mach traps and `libSystem` stubs) | `ios` | `src/sys/ios`, `src/os/darwin` |
| Android arm64 (AArch64 EL0 on `src/os/android`: 39-bit guest address space, bionic `TPIDR_EL0` TLS, ELF64/`ET_DYN` dynamic loader, Linux AArch64 SVC and bionic HLE hooks) | `android/arm64` (`arm64`) | `src/sys/android/arm64`, `src/os/android` |
| Atari 2600 | `a2600` | `src/sys/a2600` |
| Atari ST (MC68000 with 24-bit bus errors, ST Shifter low/med/high planar video, MC68901 MFP timers/IRQs, YM2149 stubs, GEMDOS `.PRG` loader) | `st` | `src/sys/st` |
| Atari Jaguar (MC68000 at 13.295 MHz, 2 MiB DRAM, Tom Object Processor RGB16/CRY16 320x240, Blitter, VI/PIT IRQs, Jerry timers/joypad, JRISC GPU/DSP clean refusal, Cartridge/ABS/binary loader) | `jaguar` | `src/sys/jaguar` |
| Commodore 64 (MOS 6510 with PLA banking, VIC-II text/bitmap/sprites and raster IRQ, CIA1/CIA2, PRG loader) | `c64` | `src/sys/c64` |
| Commodore Amiga (500, OCS: 68000, Agnus Copper/Blitter, Denise bitplanes/RGB444, Paula IRQs, CIA-A/B, Hunk loader) | `amiga` | `src/sys/amiga` |
| Apple Macintosh Quadra 800 (MC68040, 8 MiB DRAM, ROM overlay, DAFB 1/8/16/32bpp video & RAMDAC CLUT, dual 6522 VIA1/VIA2) | `mac/quadra800` (`quadra800`) | `src/sys/mac/quadra800` |
| Sega Mega Drive / Genesis | `md` | `src/sys/md` |
| Sega Saturn (dual SH-2, SH7604 DIVU/FRT, SCU DMA/IRQs, SMPC, VDP1/VDP2 compositor, binary/ELF32 loader) | `saturn` | `src/sys/saturn` |
| Sega Dreamcast (SH-4 + AICA ARM7DI/PCM/ADPCM + Holly IRQs/DMAs + PowerVR2 TA/3D rasterizer + Maple controller + GD-ROM SPI/DMA) | `dreamcast` | `src/sys/dreamcast` |
| Panasonic 3DO Interactive Multiplayer (ARM60 `arm7di`, 2 MiB DRAM, 1 MiB VRAM, MADAM/SPORT, CLIO timers/IRQs, VDL RGB555 scan-out, AIF/Opera loader) | `threedo` | `src/sys/threedo` |
| Zeebo (ARM11 `arm11`, 32 MiB SDRAM, 2 MiB MDP VRAM, Adreno 130/MSM MMIO, BREW vtable/SWI HLE, `.MOD`/ELF32 loader) | `zeebo` | `src/sys/zeebo` |
| SNK Neo Geo (MVS / AES: 68000 + Z80, LSPC2 fix and sprite layers, `.neo` / P-ROM loader) | `neogeo` | `src/sys/neogeo` |
| MSX1 (Z80, TMS9918A VDP, AY-3-8910 PSG + joystick, i8255A PPI slot banking, 64 KiB RAM, `AB`-header cartridge loader) | `msx1` | `src/sys/msx1` |
| ColecoVision (Z80, TMS9918A VDP with VBlank NMI, SN76489 PSG, 1 KiB mirrored RAM, dual-mode controllers, cartridge loader) | `coleco` | `src/sys/coleco` |
| Sinclair ZX Spectrum 48K (Z80, ULA 320x240 bitmap/attribute/border video, 1-bit EAR beeper, 8x5 keyboard, Kempston, `.sna` loader) | `zxspec` | `src/sys/zxspec` |
| Midway 8080 B&W arcade board (Z80/8080 subset in IM 0, 16-bit barrel shifter, rotated 224x256 1-bpp VRAM, `RST 1`/`RST 2` raster IRQs, discrete sound triggers) | `midway8080` | `src/sys/midway8080` |
| SG-1000 / SC-3000 (Z80, TMS9918A VDP with VBlank IRQ, SN76489 PSG, i8255A PPI joysticks, 1 KiB mirrored RAM, cartridge loader) | `sg1000` | `src/sys/sg1000` |
| Amstrad CPC 464/6128 (Z80, MC6845 CRTC, Gate Array 27-colour Modes 0/1/2 640x200 & 52-line HSync IRQ, AY-3-8912 PSG via i8255A PPI, 128 KiB RAM banking, `.sna` loader) | `cpc` | `src/sys/cpc` |
| Apple II / II+ (MOS 6502, 48 KiB RAM + Language Card, `C000h`–`C0FFh` soft-switches, 280x192 Text/Lo-Res/Hi-Res/Mixed video, 1-bit `C030h` speaker, binary loader) | `apple2` | `src/sys/apple2` |
| BBC Micro Model B (MOS 6502, MC6845 CRTC, Video ULA 640x256 Modes 0/1/2/4/5, SN76489 PSG via System VIA slow bus, dual 6522 VIAs with VSync CA1 IRQ, sideways ROM, binary loader) | `bbcmicro` | `src/sys/bbcmicro` |
| CPS-1 arcade board (68000 + Z80, YM2151 OPM FM, OKI MSM6295 ADPCM, CPS-A/B 384x224 Scroll 1/2/3 & OBJ PPU, 192 KiB GFX RAM, JAMMA inputs, `CPS1` bundle / P-ROM loader) | `cps1` | `src/sys/cps1` |
| Williams 6809 arcade board (MC6809, dual MC6821 PIAs, 304x256 4-bpp column-major bitmap, 16-entry `BBGGGRRR` palette, SC2 DMA blitter, VBlank/4ms PIA IRQs, watchdog, PIA0 sound DAC, banked ROM loader) | `williams` | `src/sys/williams` |
| Vectrex (MC6809, MOS 6522 VIA, AY-3-8912 PSG, DAC/integrator 256x320 phosphor vector rasterizer, 1 KiB RAM, cartridge & optional BIOS loader) | `vectrex` | `src/sys/vectrex` |
| Atari 800 (MOS 6502, POKEY 4-ch poly audio/RNG/timers, MC6821 PIA, ANTIC Display List DMA & GTIA 128-colour 320x192 renderer, VBI NMI, 48 KiB RAM, `.XEX` / cartridge ROM loader) | `atari800` | `src/sys/atari800` |
| TRS-80 Color Computer (MC6809E, dual MC6821 PIAs with Field Sync IRQ & 6-bit DAC, MC6883 SAM, MC6847 VDG 256x192 9-colour renderer, 64 KiB RAM, `.BIN` / Program Pak ROM loader) | `coco` | `src/sys/coco` |
| TKG4 dual-CPU arcade board (Z80 + Intel 8035 MCS-48 sound MCU, i8255A PPI, 224x256 2-bpp tilemap + 128 sprites + RGB palette PROM, 8-bit sound DAC, VBlank NMI, flat / `DKG4` bundle loader) | `dkong` | `src/sys/dkong` |
| Magnavox Odyssey 2 / Philips Videopac G7000 (Intel 8048 MCS-48, Intel 8244/8245 VDC 160x200 grid/characters/sprites & 24-bit shift-register sound, 128 B external RAM, banked cartridge / `O2RM` loader) | `odyssey2` | `src/sys/odyssey2` |
| Taito F2 System arcade board (68000 + Z80, Yamaha YM2610 OPNB FM/SSG/ADPCM-A/B, TC0100SCN 320x224 2-scroll + FG0 tilemap, TC0200OBJ 16x16 sprites, 4096-colour RGB555 palette RAM, `TF2!` / P-ROM loader) | `taitof2` | `src/sys/taitof2` |
| Galaxian-class Z80 arcade hardware (Z80, 224x256 LFSR scrolling colour starfield + column-scroll tilemap + 8 sprites + 8 bullets, 32-entry `BBGGGRRR` colour PROM, AY-3-8910 PSG, VBlank NMI, flat / `GALX` loader) | `galaxian` | `src/sys/galaxian` |
| Sega Master System (Z80, Sega 315-5124 Mode 4 VDP 256x192 64-colour scrolling tilemap & 64 sprites, SN76489 PSG, Sega 3-slot ROM/SRAM mapper, 8 KiB RAM, `.sms` ROM loader) | `sms` | `src/sys/sms` |
| Namco Z80 arcade board (Z80, Namco 3-voice WSG wavetable PSG, 224x288 8x8 tilemap, 8 16x16 hardware sprites, 32-entry `BBGGGRRR` colour PROM, IM 2 VBlank IRQ, `PACM`/ROM loader) | `pacman` | `src/sys/pacman` |
| Sega System 16B arcade board (68000 + Z80, YM2151 OPM FM, dual 320x224 scrolling tilemap planes, hardware sprites, 15-bit `sBGR555` Palette RAM, Level 4 VBlank IRQ, `S16B`/ROM loader) | `segas16` | `src/sys/segas16` |
| TRS-80 MC-10 (MC6803 with 128-byte internal RAM & 16-bit timer/OCF IRQ, MC6847 VDG 256x192 9-colour renderer, 1-bit sound DAC, 20 KiB RAM, `MC10`/ROM loader) | `mc10` | `src/sys/mc10` |
| Texas Instruments TI-99/4A (TMS9900 16-bit workspace CPU, TMS9918A VDP 256x192, SN76489 PSG, TMS5220 LPC-10 speech synthesizer, 256 B scratchpad + 32 KiB expansion RAM, TMS9901 CRU I/O, flat / `TI99` loader) | `ti99` | `src/sys/ti99` |
| Emerson Arcadia 2001 (Signetics 2650, Signetics 2637 UVI 128x208 8-colour tile/UDG/sprite renderer & 3-channel tone/noise audio, VRLE VBlank Sense & IRQ, 4/8 KiB cartridge ROM loader) | `arcadia` | `src/sys/arcadia` |
| Toaplan 1 arcade board (68000 + Z80, Yamaha YM2151 OPM 8-ch 4-op FM, 320x240 4-layer scrolling tilemaps + 128 16x16 sprites + 1024-colour RGB555 palette, flat / `TP1!` loader) | `toaplan1` | `src/sys/toaplan1` |
| CAVE 1st-Generation arcade board (16 MHz 68000, Yamaha YM2413 OPLL 9-ch FM + OKI MSM6295 4-ch ADPCM, 320x240 3-layer scrolling tilemaps + 256 16x16 sprites + 16384-colour RGB555 palette, flat / `CAVE` loader) | `cave` | `src/sys/cave` |
| NEC TurboGrafx-16 / PC Engine (HuC6280 with 21-bit MPR MMU, HuC6270 VDC tiles/sprites/DMA, HuC6260 VCE palette, `.pce` HuCard loader) | `pce` | `src/sys/pce` |
| NEC PC-FX (V810 with separate memory/I/O bus, 2 MiB RAM, dual HuC6270 VDCs, HuC6261 YUV compositor, HuC6272 KING KRAM, priority ICU/Timer, BIOS/ELF32/flat loader) | `pcfx` | `src/sys/pcfx` |
| Nintendo Virtual Boy (V810 VUE at 20 MHz, 64 KiB WRAM, 64 KiB SRAM, VIP stereo 384x224 dual-eye Worlds/BGs/Affine/OBJ, VSU 6-ch wavetable+noise audio, Timer, dual-D-pad controller, `.vb` ROM loader) | `vb` | `src/sys/vb` |
| Microsoft Xbox (the machine, the XBE loader and the kernel's exports, mle; the guest stops at IA-32 forms not described yet; NV2A not connected) | `xbox` | `src/sys/xbox` |
| Microsoft Xbox 360 (tri-core IBM Xenon `xenon`, 512 MiB unified big-endian memory, XEX2/ELF64 loader, `xboxkrnl.exe`/`xam.xex` ordinal HLE, `VdSwap` display scan-out) | `x360` | `src/sys/x360` |
| Fujitsu FM Towns Marty (IA-32 system mode, 4 MiB RAM, two-layer GRB555/paletted VRAM, 16x16 sprites, I/O ports, Towns OS/Phar Lap `.EXP`/ELF32 HLE) | `towns` | `src/sys/towns` |
| Java (JVM) | `jvm` | `src/sys/jvm` |
| Adobe Flash Player (AVM1 and AVM2) | `flash` | `src/sys/flash` |
| SUBLEQ (number files, [SQRUN]'s form; the console's output, a file as input) | `subleq` | `src/sys/subleq` |
| WebAssembly (a binary module, a WASI command: fd_write, proc_exit, the arguments and the monotonic clock of preview 1) | `wasm` | `src/sys/wasm` |
| Varvara (Uxn ROMs: System, Console, Screen, Controller, Mouse, File and Datetime; no Audio yet) | `varvara` | `src/sys/varvara` |
| Snapdragon aDSP, the QCS6490's (six Hexagon threads in system mode, an ELF32 image, semihosting; no L2VIC or QTimer yet) | `adsp` | `src/sys/adsp` |
| Snapdragon cDSP, the QCS6490's as QEMU's qcs6490-cdsp (the aDSP's machine with its facts: a V68 of six threads, HVX of 128 bytes, its integer instructions as QEMU's) | `cdsp` | `src/sys/cdsp` |
| CDC 6600 (ten PPs, the CP, the 6612 console, 669 tapes; deadstarts KRONOS 2.1 to ENTER DATE and ENTER TIME; no disks yet) | `cdc6600` | `src/sys/cdc6600`, `src/sys/cyber` |
| CDC Cyber 175 (twenty PPs, the CP; deadstarts NOS 2.8.7's tape to CTI's menu on the console; no disks yet) | `cy175` | `src/sys/cy175`, `src/sys/cyber` |
| CDC Cyber 170-865 and 875 (170 state: twenty PPs, `cyber865` CP with 21-bit RA/FL, 865 SCR model/memory bits and maintenance channel 17) | `cy865` | `src/sys/cy865`, `src/sys/cyber` |
| CDC Cyber 180 (64-bit Virtual State CPU, 48-bit segmented PVA MMU with ring brackets and 4 KiB page tables, Segment 15 console/maintenance channel MMIO, monitor traps and hex image loader) | `cy180` | `src/sys/cy180` |
| CDC Cyber 18 (the 1700 line; a core image, the 1711/1713 teletypewriter; no MSOS: no disks yet) | `cy18` | `src/sys/cy18` |
| CDC 1604 (48-bit central processor, 32K core, six buffered I/O channels, console typewriter and paper tape) | `cdc1604` | `src/sys/cdc1604` |
| CDC 3600 (48-bit central processor, 262K 8-bank core, OB/IB bank registers, storage-protect bounds, six 18-bit data channels, typewriter, paper tape and card reader) | `cdc3600` | `src/sys/cdc3600` |
| CDC 3300 (24-bit central processor, 262K 24-bit core, 16x2K Page Index File relocation and write-protect, six 18-bit data channels, typewriter, paper tape and card reader) | `cdc3300` | `src/sys/cdc3300` |
| CDC Cyber 200 model 205 (64-bit STAR-100 lineage scalar and memory-to-memory vector processor, 256 registers, bit-addressed 64-bit word memory with 4 KiB page tables, control-vector masking, gather/scatter/compress, station processor channel MMIO and monitor `EXJ`) | `cy205` | `src/sys/cy205` |
| IBM System/370 (one S/370 CPU in the BC and EC modes with DAT, keys and prefixing; the channels, a 3215 console, printers, a card reader and punch, CKD DASDs; configured from a Hercules configuration; IPLs MVS 3.8j TK4-) | `s390` | `src/sys/s390` |
| Generic Q35 machine (x86-64, SeaBIOS and OVMF boot to the UEFI shell) | `q35` | `src/sys/q35` |
| Dell Dimension XPS H266 (Pentium II, 440FX and PIIX3, PC87307; lle: Dell's BIOS boots FreeDOS from the IDE disk) | `xpsh266` | `src/sys/xpsh266` |
| C bitcode (`src/isa/cbc` runner for `tools/xcc` programs) | `cbc` | `src/sys/cbc` |

## Directory layout and OS layers

`cmake/machine.cmake` discovers machines in both the flat 1-level layout and the 2-level family layout, so hardware
families can be grouped incrementally without moving unrelated boards:

- **1-level board:** `src/sys/<board>/machine.cmake` (selected with `-DXSPE_MACHINE=<board>`).
- **2-level family board:** `src/sys/<family>/<board>/machine.cmake` (for example `src/sys/mac/quadra800/`
  and `src/sys/android/arm64/`). Select explicitly with
  `-DXSPE_MACHINE=<family>/<board>`, or by unique short alias `-DXSPE_MACHINE=<board>`. If two families share a
  `<board>` name, the short alias is refused with the list of `<family>/<board>` choices and each colliding board must
  opt in with `set(XSPE_MACHINE_QUALIFIED ON)` (`tools/ci/check-sys.py`).
- **Derived CMake variables:** `xspe_resolve_machine` exposes `XSPE_MACHINE_PATH` (relative to `src/sys`),
  `XSPE_MACHINE_DIR`, `XSPE_MACHINE_CMAKE`, `XSPE_MACHINE_FAMILY`, `XSPE_MACHINE_BOARD`, `XSPE_MACHINE_ALIAS`, and a
  flat C/Lisp/binary-safe `XSPE_MACHINE_ID` (`<board>` when unique across `src/sys`, or `<family>_<board>` when a board
  name is shared).
- **ISA-parametric OS/HLE layers:** OS personalities live in `src/os/<os>/` (see
  [src/os/README.md](../src/os/README.md)), exposed via `XSPE_OS_DIR`, `xspe_os_dir(<out> <os>)`, and
  `XSPE_MACHINE_OS` so physical hardware boards in `src/sys/` compose with OS layers declaratively.

## Skeletons

None — every machine under `src/sys` is active.

## The names

Each `machine.cmake` names its machine for the front ends (`tools/gui`: `xmb`), before anything
that can stop a build, so that a skeleton has its names too:

| Variable | What it is | Example |
|---|---|---|
| `XSPE_MACHINE_NAME` | the short name: the name only, without a model list or another name in brackets | `"Atari 2600"` |
| `XSPE_MACHINE_MAKER` | the maker, when there is one | `"Atari"` |
| `XSPE_MACHINE_KIND` | `home`, `handheld`, `arcade`, `computer`, `phone`, `program` or `chip`: the group that a front end shows it in | `home` |

The long name stays the README's first heading. A front end shows the short name in its lists, and the long
name in the details. The build does not read these variables.

`cmake/kinds.cmake` declares the kinds: their order, the words of each kind's group, and the group's icon
(`program` and `chip` are one group, "Miscellaneous"). `xmb` shows each group that has a machine as a category
of its bar. A new kind goes in that file, not in a front end. A machine of a kind that the file does not declare
is in the last group, and `xmb` says so.

## Shared work across the skeletons

Work that more than one skeleton waits on, so it is worth doing once:

- **ARM models of `src/isa/arm/a32`:** ARMv3 (`arm7di`: `threedo`, `dreamcast` AICA), ARMv4T (`arm7tdmi`: `gba`, `nds`
  ARM7), ARMv5TE (`arm946e`: `nds`/`ctr` ARM9), ARMv5TEJ (`arm926ej`: `wii` Starlet, `wiiu` Starbuck, `zeebo`)
  and ARMv6K (`arm11`: `ctr`) are there; ARM920T (`ngage`) and ARM1136EJ-S (`zeebo`) remain to come.
- **The 32-bit PowerPC 750 of `src/isa/ppc`** (paired singles and OEA) has `gekko` (`src/sys/gc`), `broadway`
  (`wii`, 8 IBAT/8 DBAT) and `espresso` (`wiiu`, tri-core, HID5/PIR); `src/sys/gc`'s devices are the `wii` base.
- **The x86's system level** (real mode, segments, paging, interrupts): FM Towns Marty, Q35, the Xbox's LLE
  (`src/sys/xbox` is mle).
- **New ISAs** ([processors.md](processors.md) lists every processor and its public source): the
  Jaguar's RISC is not described yet; V810 (`src/isa/v810`), Z80 (`src/isa/z80`) and Allegrex with its VFPU (`src/isa/mips`) are in xspe,
  and HuC6280 is a model of `src/isa/m6502`, not a new ISA.
- **OS HLE:** BREW (Zeebo), Symbian (N-Gage), bionic (Android), the 3DS's Horizon, IOS and Cafe OS,
  the Xbox 360's kernel (the Xbox's is in `src/sys/xbox/kernel`); the Vita's NID machinery (`src/sys/vita/hle`) is the pattern for the PSP.
- **Phone GPUs by SoC** (`android`, `ios`): on Android, a Snapdragon has an Adreno (`src/isa/adreno`: the S20+'s
  Snapdragon 865 an Adreno 650, the 8 Elite an Adreno 830). An Exynos up to the 990 (the international
  S20+) has an Arm Mali (the 990 a Mali-G77, Valhall, not yet a model of `src/isa/mali`); the Exynos 2200
  and later have a Samsung Xclipse, which is AMD RDNA with a gfx11 shader core behind Samsung's sgpu
  driver, amdgpu's interface (`src/isa/rdna`, models `xclipse920` for the 2200, `xclipse940` for the
  2400, `xclipse950` for the 2500; README.md "Samsung Xclipse"). The mid-range Exynos 1480 and later
  have smaller Xclipses (530, 540, 550), not modelled.
