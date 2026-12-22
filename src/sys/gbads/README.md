# The Game Boy Advance and the DS: what they share

`src/sys/gbads` is the base area of two machines, `XSPE_MACHINE=gba` and `nds` (their `XSPE_MACHINE_BASE`, as
`src/os/orbis` is the PS4's and the PS5's). Both run one AArch32 CPU through their memory maps (the a32-bus switch),
recompiled a block at a time (`src/rec/a32x86.lisp`, `cpu.lisp`; the DS's ARM7 interpreted), on a board whose
clock and interrupts work the same way, and both have the same BIOS calls for arithmetic, copies and decompression.
Each machine keeps only its own: its memory map, its devices,
its event slots and interrupt bits, its BIOS's addresses and call numbers, its options. Each machine's LCD stays
its own: around the same DISPSTAT and VCOUNT, what a line starts differs (the DMA starts, the DS's ARM7 and
geometry FIFO; on the GBA the DMA that captures the picture, the save file's flush), and VCOUNT's match has 9 bits on the DS, 8 on the GBA.

| File | What |
|---|---|
| `package.lisp` | the SYS.GBADS package, which SYS.GBA and SYS.NDS use: a function a machine defines with one of its names is that hook |
| the machine's `base.lisp` | its parameters of this area (`XSPE_GBADS_PARAMS`), loaded right after the package: its name and its CPU's in messages, its event slots' count, the bits of IE and IF, the BIOS's range, the clock of an instruction and of the BIOS's code, an idle IRQ's cycles, IntrWait's flags' width, the registers the BIOS leaves at its waits ([gba](../gba/base.lisp), [nds](../nds/base.lisp)) |
| `board.lisp` | the CPU's state, the clock (`*CYCLES*`), the event slots and `BOARD-SCHEDULE`, IME/IE/IF and the IRQ line, `ONCE`, `--saves` and `--deterministic` as the devices read them; the hooks the machine and its HLE BIOS define again (the bus's reads and writes, the registers, `BOARD-EVENT`, `BIOS-CALL`, `BOARD-SLEEP`); sleep (`*board-asleep*`, the DS's: the clock stopped until the second CPU's interrupt); with more than one CPU (`+board-cpus+`, the DS's ARM9 and ARM7) each has its IME, IE and IF, kept while another runs (`board-cpu-switch`, `board-irq-raise-cpu`); the recompiler's lines of code: what a store to code drops, the queue it waits in |
| `cpu.lisp` | the CPU's privileged state for the machine and its BIOS, the trail and a stop's report, the run loop: a frame of events, halts, interrupts and instructions, a pc in the BIOS's range given to the BIOS; the board's side of a recompiled block: where its instructions may start, their count and trail |
| `timers.lisp` | each CPU's four timers, the GBA's and the DS's ARM9's (the same hardware): their prescalers on the board's clock, count-up, interrupts, a write landing a cycle after the store, a started timer's first count ([SCARLETNX-AGB] and [NBA]'s timing, the GBA's: no test on a DS has checked it); the GBA's sound FIFOs take their samples at timers 0 and 1's overflows (`timer-fifo`) |
| `bios.lisp` | what both BIOSes do: the IRQ stub's entry and return, the frames of the calls that wait, IntrWait's check (the handler's slot, R0, the flags' place and the returns are the machine's hooks; the GBA's BIOS alone leaves R11, R0 and R2 as mGBA's tests saw them), and the calls both have: Div, Sqrt, CpuSet, CpuFastSet, BitUnPack, LZ77, Huffman, run length, the difference unfilters (the GBA's behaviours, which the DS's BIOS is taken to share: no test on a DS has checked it) |
| `runmain.lisp` | the run interface's functions (boot, a frame, the clock, the summary), loaded with the machine's entry after its `main.lisp` |

Each machine's `cpu.lisp` runs its events (`BOARD-EVENT`) and says its summary; its `main.lisp` has its options, its
screen's size, what a save state keeps, its clock rate (`+BOARD-HZ+`), its image's loader and its state hash.
