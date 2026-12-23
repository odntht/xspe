<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/ios: Apple iOS (AArch64 EL0 HLE)

**Active HLE bring-up.** Builds with `-DXSPE_MACHINE=ios` (`kit.ios.el0.hle`).
Composes the AArch64 EL0 board wiring (`src/isa/a64`, model `el0`, 24 MHz generic timer counter) with
the shared ISA-parametric Darwin/XNU OS/HLE layer ([src/os/darwin](../../os/darwin/README.md) via
`XSPE_MACHINE_OS=darwin`).

## Implemented

- **CPU & Address Space (`sched.lisp`, `abi.lisp`, `loop.lisp`, `src/os/darwin/mem.lisp`):**
  - `src/isa/a64` (`el0` model, `XSPE_A64_CNTFRQ=24000000`, `aapcs64` ABI).
  - 39-bit wide little-endian guest space (`+default-image-base+ = 0x100000000`, stub page at
    `0x200000000`, Darwin TLS/TSD page at `0x300000000`, 320x240 XRGB8888 display framebuffer at
    `0x400000000`, heap at `0x1000000000`, anonymous `mmap` arena at `0x2000000000`, stack top at
    `0x7F00000000`).
  - Deterministic virtual 24 MHz counter (`a64-counter` override feeding `CNTPCT_EL0`/`CNTVCT_EL0`
    and `mach_absolute_time`).
- **Darwin TLS & Platform ABI (`abi.lisp`, `src/os/darwin/darwin.lisp`):**
  - `TPIDRRO_EL0` initialised to `+tls-base+` with standard Darwin `libpthread` TSD slot layout
    (`pthread_self`, `errno`, `mig_reply_port`, `mach_thread_self`, stack top, stack guard) (`[XNU-ARM64]`).
  - `x18` Darwin platform register initialised and preserved across all syscalls and `libSystem` HLE stubs.
- **Mach-O 64-bit Loader (`src/os/darwin/loader.lisp`):**
  - Parses `MH_MAGIC_64` (`0xFEEDFACF`) ARM64 (`CPU_TYPE_ARM64 = 0x0100000C`) executables (`[MACHO-SPEC]`).
  - Supports `LC_SEGMENT_64` (skipping `__PAGEZERO`, copying `filesize` and zeroing BSS tail),
    `LC_MAIN`, `LC_UNIXTHREAD` (`ARM_THREAD_STATE64`), `LC_SYMTAB`, and `LC_DYLD_CHAINED_FIXUPS`
    (`DYLD_CHAINED_PTR_64`, `DYLD_CHAINED_PTR_64_OFFSET`, `DYLD_CHAINED_PTR_ARM64E*` rebase and
    bind onto `libSystem` HLE stubs).
  - Cleanly refuses Fat/Universal Mach-O, 32-bit ARMv7 Mach-O, big-endian Mach-O, non-ARM64
    cputypes, and FairPlay-encrypted Mach-O (`LC_ENCRYPTION_INFO*` with `cryptid != 0`) by name.
- **Darwin/XNU `svc #0x80` & `libSystem` HLE (`abi.lisp`, `src/os/darwin/darwin.lisp`):**
  - Positive `X16` BSD syscalls with Darwin `PSTATE.C` carry-flag error convention: `exit` (1),
    `read` (3), `write` (4), `getpid` (20), `munmap` (73), `gettimeofday` (116), `mmap` (197),
    `bsdthread_register` (366), `thread_selfid` (372) (`[XNU-SYSCALLS]`).
  - Negative `X16` Mach traps: `mach_absolute_time` (-3), `mach_continuous_time` (-4),
    `mach_reply_port` (-26), `mach_thread_self` (-27), `mach_task_self` (-28),
    `mach_host_self` (-29), `mach_timebase_info` (-89) (`[XNU-ARM64]`).
  - Bound `libSystem` HLE stubs (`SVC #0x1000+id; RET`): `_puts`, `_write`, `_malloc`, `_calloc`,
    `_free`, `_memcpy`, `_memset`, `_exit`/`__exit`, `_mach_absolute_time`, `_getpid`, `_pthread_self`.
- **Display & Presenter (`src/os/darwin/present.lisp`, `show.lisp`, `main.lisp`):**
  - 320x240 XRGB8888 display scan-out by the graphics card or by the processor, with `src/isa/scanout`'s rules, and
    frame hashing (`--frame-hash`).

## Still to describe

- Fat/Universal Mach-O slice selection and `dyld` shared cache resolution
- Objective-C / Swift runtime (`objc_msgSend`, class realisation) and Core frameworks (`Foundation`, `UIKit`)
- Metal / AGX guest command stream bridge (`src/isa/agx`, `src/isa/mtl`)
- LLE (AArch64 EL1–EL3, AIC interrupt controller, DART IOMMU, NVMe/ANS)

## Inputs

- Local decrypted ARM64 Mach-O executables or raw AArch64 binaries (local only; never committed).
- Tests generate synthetic ARM64 Mach-O executables at test time (`tests/sys/ios/`).

<!-- modes -->
Modes: `hle` (`-DXSPE_MODE`).

<!-- options -->
| Option | Default | |
|---|---|---|
| `--frame-hash N` | 0: never | print a hash of the 320x240 display every N frames |
