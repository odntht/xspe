# src/sys/n64: the Nintendo 64

The N64 as a machine of the kit (`-DXSPE_MACHINE=n64`). Its CPU is the NEC
VR4300 of `src/isa/mips` (model `vr4300`, MIPS III, big-endian). The RCP's
signal processor, the RSP, is the MIPS model `rsp` of the same ISA, with its
vector unit as coprocessor 2. The RCP's display processor, the RDP, is the
ISA of `src/isa/rdp`. This area is the hardware around them: the memory map,
the RCP's interfaces (MI, VI, AI, PI, RI, SI), the PIF and its joybus, the
cartridge and its saves, the boot, the clock, the picture.

The behaviour is written from [AETHER64] (an accurate N64 emulator in C23,
used with its author's permission: its code may be translated), checked
against [N64BREW] and [VR4300UM] (docs/refs.md). Of [AETHER64] only the
behaviour model is taken: the interpreters, the RCP, the interfaces. Its
recompilers, its GPU (Vulkan) RDP, its frontend, texture packs, upscaling,
widescreen, frames in between and cheats are not.

This file is the plan and the contract of the areas, written before them;
each area keeps its part up to date.

## HLE and LLE

The machine supports both modes (`XSPE_MACHINE_MODES hle lle`,
cmake/switch.cmake; `hle` is the default). The rule: **what commercial games
use is in both modes; what only test programs, homebrew or the boot ROM see
is LLE only.** An LLE-only behaviour is written with core's build forms, so
an HLE build has none of its code and no run-time test:

```lisp
;; LLE: the data cache's lines (no commercial game depends on them)
(build-case (:hle <the relaxed behaviour, or nothing>)
            (t <the exact behaviour>))
```

Each such place starts with a comment `;; LLE: <what, and why it is not
needed by games>`, and each file lists its LLE-only parts in its header, so
`grep -rn ';; LLE:' src/isa/mips src/isa/rdp src/sys/n64` is the list.
Examples (each area decides from [AETHER64] and the rule above):

| In both modes | LLE only |
|---|---|
| the TLB, kseg0/kseg1, exceptions, interrupts, Count/Compare | the caches' lines and the CACHE instruction's effects ([AETHER64]'s `--cpu-caches`; a no-op in HLE) |
| the FPU's IEEE results, FCR31 causes, flags and enables, unimplemented-operation exceptions | 64-bit addressing (KX/SX/UX, xkseg, xkphys), reverse endian (SR.RE) |
| RDRAM's hidden ninth bits as the RDP uses them (coverage) | RDRAM's registers and sizing as the PIF ROM and IPL3 probe them, open bus |
| the RSP and its microcode, run as the hardware does (LLE RSP) | DMA corner cases no game uses (misaligned PI DMA's partial words, SI DMA's PIF timing) |
| the PIF's joybus commands, saves (EEPROM, SRAM, FlashRAM), the Controller Pak | the PIF ROM itself (boot IPL1/IPL2 from a user's file: `--pif FILE`) |
| HLE boot: IPL1/IPL2 skipped, the cartridge's own IPL3 run from DMEM | |

High-level emulated microcode is an HLE area of its own
(`XSPE_MACHINE_HLE_AREAS`): `src/sys/n64/gfx` does the graphics tasks of
the F3DEX2 family in Lisp instead of on the RSP, in an HLE build with the
`n64-gfx` switch (on in HLE, off in LLE; cmake/switch.cmake). An LLE
build always runs the RSP. Audio tasks run on the RSP in both modes
(gfx/README.md "Audio"). See src/sys/n64/gfx/README.md.

## Memory

The core's guest memory (src/core/mem.lisp) is big-endian, as the N64 is:
no byte swaps. Everything that is memory lives there at its **physical**
address; the registers are the machine's (Lisp variables).

| Physical | Size | What | In guest memory |
|---|---|---|---|
| `0000_0000h` | 4 or 8 MiB | RDRAM (8 MiB with the Expansion Pak) | yes |
| `03F0_0000h` | | RDRAM registers | no |
| `0400_0000h` | 4 KiB | SP DMEM | yes |
| `0400_1000h` | 4 KiB | SP IMEM | yes |
| `0404_0000h`, `0408_0000h` | | SP registers, SP PC | no |
| `0410_0000h`, `0420_0000h` | | DP command and span registers | no |
| `0430_0000h` ... `0480_0000h` | | MI, VI, AI, PI, RI, SI | no |
| `0500_0000h` | | the 64DD's registers and IPL (cartridge domains) | no; the machine's own memory is at these addresses, which no access of the guest reaches there: the RDP's hidden bits (4 MiB), then the saves, the Controller Paks and the IS-Viewer |
| `0800_0000h` | | SRAM / FlashRAM (cartridge domain 2) | no (the save's buffer) |
| `1000_0000h` | up to 64 MiB | cartridge ROM | yes |
| `1FC0_0000h` | 1984 B | PIF ROM (only with `--pif`) | yes |
| `1FC0_07C0h` | 64 B | PIF RAM | yes |

## The areas and their contracts

### `src/isa/mips`, model `vr4300` (the CPU)

- A model of the one MIPS description (`model/vr4300.lisp`: MIPS III,
  `:xlen 64`, big-endian). Encodings from binutils (`tools/isagen/mips.lisp`, target
  `vr4300:3`). The partial loads and stores (lwl/lwr/ldl/ldr, swl/swr/sdl/
  sdr) follow the model's byte order.
- Address translation is the ISA's (the VR4300's COP0 architects it): kseg0
  and kseg1, kuseg/kseg2 through the 32-entry TLB, the TLB exceptions. So,
  in an `XSPE_MIPS_BUS` build, `mips-bus-read8 ... -write64` receive
  **physical** addresses from both N64 models.
- A narrow store gives the bus the data lines (src/isa/mips/README.md, "A
  machine's bus"): `(mips-bus-write8 pa lines)` and `(mips-bus-write16 pa
  lines)` receive the 32-bit word the VR4300 drives, its register shifted
  to the access's byte lanes (big-endian: an SB at offset 1 of 12345678h
  drives 56780000h). RDRAM takes the access's lanes; the RCP's devices
  latch all 32 lines, so an SB or SH to SP memory, PIF RAM, the cartridge,
  a register or MI's repeat mode writes the whole word ([AETHER64]
  phys_store8, [N64SYSTEMTEST]).
- COP0 (`cop0r4k.lisp`): the registers, mfc0/mtc0/dmfc0/dmtc0, eret, the
  TLB instructions, `vr4300-take-exception` (vectors, EPC, Cause.BD,
  SR.EXL/ERL, BEV), `vr4300-reset`, Count/Compare (`vr4300-count` advances
  Count by cycles, IP7 on a match), Random, and the interrupt lines: the
  machine sets Cause.IP2 (the MI's line) with `vr4300-set-ip` and checks
  `vr4300-interrupt-p` before a step (then `vr4300-take-interrupt`).
  The signatures: `(vr4300-reset cpu)`, `(vr4300-set-ip cpu line on)` (ON
  1 or 0, an integer: Cause bit 8+LINE), `(vr4300-interrupt-p cpu)` (t or
  nil), `(vr4300-take-interrupt cpu)`, `(vr4300-count cpu cycles)`
  (PClocks), `(vr4300-take-exception cpu)` after a step that left
  `mips-exc` set (nothing when none; `+exc-unsupported+`, a thing the
  description refuses, stays: the machine stops, `mips-why` names the
  gap, src/isa/mips/README.md), and `(vr4300-vtop cpu va)`: the
  physical address of a virtual one without side effects, #x100000000
  when it has none (for HLE). `mips-pc` holds the low 32 bits of the
  virtual address (#xA4000040 for `mips-reset`); in an LLE build the pc
  is 64 bits, its upper word in `mips-pcx` XORed with the sign extension
  (0 for a 32-bit address; src/isa/mips/README.md, "The VR4300").
- COP1 (`fpu4k.lisp`): MIPS III's FPU, single, double, word and long, FR=0
  and FR=1, FCR31, the VR4300's unimplemented-operation rules.
- The run: `vr4300-step`, `vr4300-run` (exec.lisp's `define-mips-cpu`).

### `src/isa/mips`, model `rsp` (the RSP)

- A model of the same description: 32-bit, big-endian, no HI/LO, no
  multiply or divide, no 64-bit instructions, no exceptions; ADD and ADDI
  never trap; the PC is 12 bits.
- Its loads and stores reach DMEM at `0400_0000h + (address & FFFh)` in the
  guest memory directly (not through the machine's bus), may be misaligned,
  and wrap at 4 KiB; its fetches read IMEM at `0400_1000h + (pc & FFCh)`.
- COP0 is the SP's and DP's registers: `(rsp-cop0-read n)` and
  `(rsp-cop0-write n v)`, declared notinline in the ISA (a store of 16
  registers there, for its tests) and defined again by the machine.
- COP2, the vector unit (`rspvu.lisp`): 32 vector registers of 8 lanes, the
  48-bit accumulators, VCO, VCC, VCE, every computational instruction, the
  LWC2/SWC2 forms, the reciprocal and square-root tables.
- BREAK leaves `+exc-break+` in `mips-exc`: the machine halts the RSP
  (SP_STATUS.HALT and BROKE, the SP interrupt when enabled).
- The run: `rsp-step`, `rsp-run`.

### `src/isa/rdp` (the RDP)

- Package `ISA.RDP`, state `rdp`. `(rdp-process rdp start end xbus)` reads
  the command words from guest memory (RDRAM, or DMEM when XBUS is 1),
  executes the complete commands and keeps a partial one for the next call;
  it returns the new current address.
- Every command: the triangles (shade, texture, Z), rectangles, fill and
  copy, the tile and TMEM commands (LOAD_BLOCK, LOAD_TILE, LOAD_TLUT,
  SET_TILE, SET_TILE_SIZE), the colour and other modes, the combiner, the
  blender, Z, dither, chroma key, coverage, scissor, the syncs.
- It draws into RDRAM (guest memory, big-endian) as the hardware does, with
  the hidden ninth bits kept where the RDP reads them back.
- SYNC_FULL calls `(rdp-sync-full)`, notinline, which the machine defines
  again to raise the DP interrupt.

### `src/sys/n64` (this area)

- `machine.cmake`: guests `mips` (models `vr4300` and `rsp`) and `rdp`,
  modes `hle lle`, the switch `mips-bus`, and `XSPE_MACHINE_REC mips`: the
  VR4300 recompiled by default, and on x86-64 the RSP's scalar unit too
  (docs/rec.md), `--interp` for a run; interpreted in lle, for its caches
  and its 64-bit pc.
- The bus (`mips-bus-*`, physical), RDRAM, the RCP's interfaces, the PIF,
  the cartridge (ROM images .z64, .n64 and .v64 to big-endian; the header;
  the CIC from the IPL3's checksum), the saves, the clock and events, the
  boot (HLE: the state IPL1/IPL2 leave, then the cartridge's IPL3 runs from
  DMEM), VI's picture through the presenter and frame hashes, audio out
  (the AI's buffers a stream of the audio state, docs/audio.md),
  `main.lisp`.
- The RSP on a host thread of its own (`rspthr.lisp`, the `threads-host`
  switch, on except on MS-DOS): a unit of `src/core/sched`, given the PClocks
  the CPU ran at each edge (16384 PClocks apart) and running them while the
  CPU runs the next window. The CPU waits for the RSP's window before it
  touches the SP, DP or MI registers or DMEM and IMEM, and takes at the
  edge what the RSP left it: MI lines, the RDRAM lines its DMA wrote, the
  graphics HLE's take of a task. The RDP runs where DPC_END is written, on
  the RSP's thread for an LLE microcode's lists. `--deterministic` keeps
  the RSP in step on the CPU's thread (every test's way); a run on its own
  thread is the same each time unless the game has the CPU and the RSP race
  on RDRAM inside a window. An RSP interrupt reaches the CPU up to two
  windows after the RSP raised it. A build without host threads (the PS3's)
  has the RSP take turns with the CPU: the same windows on one thread, the
  same run each time, an interrupt at most one window late. Save states need
  the RSP on the CPU's thread, in step or in turns.
- The RSP on an SPU, in a PS3 kit that writes code for them (`rspspu.lisp`,
  the `rec-spu` switch, `docs/ps3-host.md`): an SPU thread takes each run of
  the RSP in its turn, up to an instruction that is the PPU's, on by itself.

### `src/sys/n64/gfx` (the graphics microcode in HLE, an HLE area)

- Package `SYS.N64.GFX`. It defines again the notinline hooks of
  `sp.lisp` (`rsp-hle-start`, `rsp-hle-booted`, `rsp-hle-finish`) and, in a
  build with the `n64-gfx-check` switch, of `dp.lisp` (`dp-capture`) and
  `sp.lisp` (`sp-dma-written`).
- The task's end is the scheduler's event `ev-sp-task` (`sched.lisp`).
- Its RDP lists go through DPC_START and DPC_END to `dp-process`, as the
  RSP's do: the RDP, and a presenter or the Voodoo2 path after it, see one
  stream.

Tests are our own programs, assembled from the description; no game or
firmware goes into git (CLAUDE.md).

## The command line

`kit [options] IMAGE`. The options and settings of every machine, what the
command line refuses and what a run says first are in
[docs/run.md](../../../docs/run.md#options-of-every-machine). This page has
the machine's own.

<!-- modes -->
Modes: `hle`, `lle` (the first is the default; `-DXSPE_MODE`).

<!-- options -->
| Option | Default | |
|---|---|---|
| `--frame-hash N` | 0: never | print `frame F hash H size WxH` every N frames: an FNV-1a hash of the VI's picture (needs no GPU) |
| `--present-every N` | 1 | show one frame in N (headless: write one PPM in N), 1 or more |
| `--cpi N` | 1 | the PClocks (93.75 MHz) an instruction takes, 1 to 64 |
| `--rdram MIB` | 8 | RDRAM's size: 8 (with the Expansion Pak) or 4 |
| `--cic N` | from the IPL3 | the CIC: 1 6101, 2 6102, 3 6103, 4 6105, 5 6106, 6 7102, 7 8303 |
| `--tv N` | from the country | the TV standard: 1 PAL, 2 NTSC, 3 MPAL |
| `--saves` | off: kept in memory for the run | the cartridge's save and the Controller Paks in files: `FS-ROOT/n64/<CRC1>.sra` (SRAM or FlashRAM), `.eep`, `.mpk` |
| `--no-audio` | off: the AI's samples played | no audio out |
| `--vi-shot` | off | at the end, the VI's picture to `FS-ROOT/n64/vi-shot.ppm` (needs no presenter) |
| `--no-rsp-spu` | off: the RSP on an SPU, in a PS3 kit that writes code for them (`rec-spu`) | the RSP on the PPU there |
| `--rsp-spu-check N` | 0: never | in such a kit, up to field N the PPU runs each of the SPU's jobs again and what differs is said |
| `--trace N` | 0: none | print the CPU's next N instructions (count, pc, word, Status, Cause, BadVAddr, ra) |
| `--trace-at N` | 0: the first | start `--trace` at the Nth instruction |
| `--no-idle-skip` | off: an idle loop's turns up to the next event at once | run an idle loop (a branch to itself with the nop in its delay slot) instruction by instruction, in the interpreter |
| `--pif FILE` | the HLE boot | only in an `lle` build: a PIF ROM image (1984 bytes), run from the reset vector |
| `--rdp-software` | off: through the Voodoo2 | only in a build with the Voodoo2 pair: the RDP draws with its own rasteriser |
| `--rdp-record FILE` | none written | the RDP's lists to FILE as Lisp forms, for a replay |
| `--rdp-frames A-B` | 0-0 | with `--rdp-record`: the frames recorded |

Its own settings (environment variables; the Option cell has the option that sets one):

<!-- settings -->
| Variable | Option | |
|---|---|---|
| `KIT_N64_RDP_RECORD` | `--rdp-record` | a file the RDP's lists are written to as Lisp forms, for a replay (`src/isa/voodoo/README.md`) |
| `KIT_N64_RDP_FRAMES` | `--rdp-frames` | with `KIT_N64_RDP_RECORD`: the frames recorded, `A-B` (default `0-0`) |
