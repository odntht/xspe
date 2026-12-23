<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# Shared hardware devices (`src/dev`)

`src/dev/` holds **reusable hardware peripheral and SoC device descriptions** shared across machines in `src/sys/`.

## Layout and package convention

`src/dev/` uses a 2-level functional category layout, enforced by `tools/ci/check-sys.py`:

- **`src/dev/dev/`** (`:dev`): the baseline modelled device struct, register-file helpers, IRQ state, and DMA helpers
  that other devices derive from.
- **`src/dev/<category>/<chip>/`** (`:dev.<category>.<chip>`): each hardware peripheral or chip family lives under its
  functional category, with its Lisp package named `:dev.<category>.<chip>`, its file list in `files.cmake`, and its
  unit tests mirrored under `tests/dev/<category>/<chip>/`. Each approved category also carries an instructional
  `src/dev/<category>/sample/` template (`README.md`, `files.cmake`, `package.lisp`, `sample.lisp`) showing how to
  model a device in that category over `:dev` and `core`/`lib` abstract interfaces.

### Approved categories

| Category | Scope |
| --- | --- |
| `audio/` | PSGs, shared FM core (`fm`) and FM synthesizers, wavetable / ADPCM / speech chips, sound cards, SPUs |
| `bus/` | System and serial buses and bridges (`css`, `i2c`, `isa`, `pci`, `spi`, `virtio`) |
| `coproc/` | Shared coprocessors and DSP blocks |
| `crypto/` | Cryptographic engines and security accelerators |
| `gpu/` | Shared discrete or integrated GPU device blocks |
| `input/` | Keyboard, mouse, and HID controllers (`ps2`) |
| `io/` | Parallel I/O, GPIO, VIAs/PIAs, UARTs, serial lines (`gpio`, `i8255`, `m6522`, `m6821`, `serial`, `uart`) |
| `irq/` | Interrupt controllers (`gic`, `i8259`, `ioapic`, `lapic`) |
| `mem/` | Memory controllers, mappers, and SRAM/DRAM subsystems |
| `misc/` | Firmware configuration and miscellaneous board glue (`fwcfg`) |
| `net/` | Network, wireless, and Bluetooth controllers, communications controllers (`bt`, `c3705`) |
| `soc/` | Multi-block SoC device collections (`tegra`) |
| `storage/` | Block media, ATA/AHCI, NVMe, SD/SDHCI, CKD DASDs, and parallel flash (`ahci`, `ata`, `blk`, `ckd`, `nvme`, `pflash`, `sdcard`, `sdhci`) |
| `timer/` | System timers, counters, RTCs, and power-management timers (`acpipm`, `hpet`, `i8254`, `rcnt`, `rtc`) |
| `usb/` | Shared USB host controller core (`core`) and host controllers (`ehci`, `ohci`, `xhci`) |
| `video/` | Display scanout, CRTCs, VDPs, and VGA (`fb`, `fbpicture`, `mc6845`, `tms9918`, `vga`) |

## Contract

1. **2-level functional placement:** every device directory (other than the baseline `src/dev/dev/`) lives at
   `src/dev/<category>/<chip>/` under one of the approved categories above, with `files.cmake` and `package.lisp`.
2. **Matching Lisp package:** `src/dev/<category>/<chip>/package.lisp` declares `(defpackage :dev.<category>.<chip> ...)`
   (and `src/dev/dev/package.lisp` declares `(defpackage :dev ...)`).
3. **No `machine.cmake`:** runnable machines belong in `src/sys/`, never in `src/dev/`.
4. **No host-backend specifics:** no `XSPE_GPU`/`XSPE_HOST` CMake conditionals, no host-backend-named `.lisp` files,
   and no references to host graphics/compute API packages (`isa.vk`, `isa.spirv`, etc.).
