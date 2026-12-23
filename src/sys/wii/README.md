<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/wii: Wii

Broadway (`src/isa/ppc`, model `broadway`: 32-bit PowerPC 750CL at 729 MHz with paired singles and 8 IBAT/8 DBAT)
and Hollywood built on `src/sys/gc` (`XSPE_MACHINE_BASE`), loading DOL executables into MEM1 or MEM2 with
Hollywood MMIO and minimal synchronous IOS HLE over IPC.

## Layout

| File | Role |
|---|---|
| `machine.cmake` | Selects `broadway` (`src/isa/ppc`), `gx`, `XSPE_MACHINE_BASE sys/gc`, `XSPE_GC_MODEL`, and the shared binary entry |
| `model.lisp` | Sets `+gc-wii+` to `1` for `src/sys/gc` |
| `files.cmake` | Loads `hollywood.lisp` after `src/sys/gc` |
| `hollywood.lisp` | Hollywood registers (`0D000000h` / `0D800000h`), IPC and minimal synchronous IOS HLE (`/dev/es`, `/dev/stm/*`, `/dev/fs`, `/dev/di`, `/dev/sha`, `/dev/aes`), plus Broadway's `HID4`/IBAT4/DBAT4/DBAT5 and low-memory boot setup |

## What is described

- **CPU:** Broadway (`src/isa/ppc`, model `broadway`, PVR `#x00087102`, 729 MHz core clock, 60.75 MHz time base),
  interpreted (`--interp`) or recompiled (`XSPE_MACHINE_REC ppc`).
- **Memory map:** 24 MiB MEM1 (`00000000h-017FFFFFh`), 64 MiB MEM2 (`10000000h-13FFFFFFh`, mapped at `90000000h`
  cached via IBAT4/DBAT4 and `D0000000h` uncached/guarded via DBAT5), 16 KiB locked L1 cache (`E0000000h`), shared
  Flipper/Hollywood legacy MMIO (`0C000000h-0C008FFFh`, plus `0D006000h` mirror of DI/SI/EXI/AI), and Hollywood
  registers (`0D000000h` / `0D800000h`).
- **Video & graphics:** Shared `src/sys/gc` VI (scaled to Broadway's 729 MHz clock, scanning XFB from MEM1 or MEM2),
  GX (`src/isa/gx`), and presenter (`src/sys/gc/gpuvk.lisp`, `show.lisp`).
- **Hollywood IPC & IOS HLE:** Synchronous IPC over `HW_IPC_PPCMSG` (`0D000000h`), `HW_IPC_PPCCTRL` (`0D000004h`),
  `HW_IPC_ARMMSG` (`0D000008h`), and Hollywood IRQ routing (`HW_PPCIRQFLAG`/`HW_PPCIRQMASK` bit 30 -> PI bit 14
  `+int-acr+`). Minimal stubs for `/dev/es`, `/dev/stm/immediate`, `/dev/stm/eventhook`, `/dev/fs`, `/dev/di`,
  `/dev/sha`, and `/dev/aes`; unimplemented devices return `IPC_ENOENT` (`-6`) and unimplemented ioctls return
  `IPC_EINVAL` (`-1017`), logged once.

## A program for Starlet

In the `lle` kit (`XSPE_MODE=lle`) `IMAGE` may be a program for the console's other CPU: its second boot stage, or an
open firmware such as mini, in the form in which the first boot stage takes it (`lle/run.lisp`). The user gives it by
its path, from his own console or built from source. It starts as the first stage would leave it, with Broadway in
reset until it lets it go; the two CPUs then share the time, 729 to 243 MHz. `--log 2` shows the program's own log,
and the summary says where Starlet stands. Any other `IMAGE` runs as in `hle`: Broadway alone, over the high-level
services.

## The flash

The console's own firmware reads its file system from a 512 MiB flash. In the `lle` kit `--nand FILE` gives it one:
`FILE` is the flash as it is stored, 40000h pages of 2048 bytes and 64 spare ones, with the console's keys at its end
or not. What the machine writes goes to `FILE.xov` beside it, or into it with `--nand-rw` (docs/run.md, "Disks").

`--make-nand FILE` makes one from the titles of `--titles` (`lle/sffs.lisp`), for the console whose one-time memory
the run has: a made-up one, or the user's with `--otp FILE`. It takes the titles as a whole or makes nothing, never
goes over a file that is there, and needs 528 MiB. A file that a stopped run left is shorter, and is refused by name.

## The titles

`--titles DIR` names the folder of the console's titles: the system menu, the system versions, the channels, each in
`DIR/TITLE/VERSION` with its metadata (`tmd`), its ticket (`tik`) and its contents, decrypted (`.app`) or as they were
sent, which needs the common key (below). They are the user's own, from his console, and are read in place
(`title.lisp`). `/dev/es` then answers from them (`es_titles.lisp`): the lists of titles and tickets, a title's
metadata, its ticket's view, its contents, and the contents that titles share. Without the folder it knows one title,
the running one, with made-up metadata and no content to open. A title that is started has to be the image that is given: `/dev/es` does not
start another one yet.

## The common key

A disc's partitions are encrypted, each with a title key that lies in its ticket, itself encrypted with the
console's common key. That key is the user's, from their own console, and is read from the file that `--keys` names:

- a line `wii_common_key = 32 hex digits`, in a file as the other machines' keys files are (`src/lib/keyfile.lisp`:
  a name's case and other lines do not matter);
- or a file of the key's 16 bytes and nothing more, as a console's own tools write it.

Without it an encrypted disc is refused before anything past its header is read; only the check of a `.wbfs` container
looks at the partition table before that, which is not encrypted. A disc whose header says that it is not encrypted, and a DOL, need no key. The key is never printed, is in no save state,
and the file's text is zeroed once it is read.

## Gaps

- NAND filesystem backing, Bluetooth/USB/Wi-Fi resource managers and hardware AES/SHA engines are not
  described yet.
- `lle`: Starlet (`lle/`, `src/isa/arm/a32`, model `arm926ej`) is described for the evaluator tests: its CPU,
  big-endian, its MMU, its memory map and part of its devices. The console's own firmware needs a flash with its
  file system, and devices that are not described yet.
- The flash (`flash.lisp`, `lle/nand.lisp`): what a command takes in time is not described, nor a block that goes bad.
  An image made here has no certificates (`/sys/cert.sys`), no console settings and none of the first two boot stages.

## Tests

In a `wii` build (`tests/sys/wii/tests.cmake`):

- `wii_dev`: MEM2 accesses, Broadway high-BAT translation, Hollywood timer/revision/IRQ routing to PI `+int-acr+`,
  and synchronous IOS IPC (`/dev/es` open, `ES_GETDEVICEID` ioctlv, close, unknown device `-6`).
- `wii_disc`, `wii_wbfs`: a made-up encrypted disc, its key given in each of the two forms, booted and read.
- `wii_keys`: the key's file in both forms, files that hold none (each said with its reason), and an encrypted disc
  refused without the key.
- `wii_low` / `lower_wii_low`: a Broadway DOL assembled with `ppu-assemble` that verifies Broadway PVR, executes
  code in MEM2 through IBAT4, performs IOS IPC with external IRQ handling, and renders a 4-bar XFB in MEM2
  scanned out by VI.
- `wii_rec` / `wii_rec_same`: an assembled `.dol` run through the `wii` binary (verifying Broadway PVR, MEM2,
  and IOS IPC via `--peek 0x10200000`, and checking identical frame hashes between interpreted and recompiled runs).

Sources: `[DOLPHIN]` (`docs/refs.md`).

<!-- modes -->
Modes: `hle`, `lle` (the first is the default; `-DXSPE_MODE`).
