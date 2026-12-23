<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# `src/dev/bus/css` — the channels of an IBM System/370

The channels between the CPU's I/O instructions ([src/isa/s390/io.lisp](../../../isa/s390/io.lisp)) and the
devices, from [S370POP] chapters 12 and 13. Package `:dev.bus.css`.

| File | What it holds |
| --- | --- |
| `package.lisp` | the package and its exports |
| `css.lisp` | the device table, the channel programs (CAW, CCWs, data and command chaining, TIC, SKIP, SLI, IDA, the status modifier, the storage keys), the CSW, the condition codes of START I/O, TEST I/O, HALT I/O, CLEAR I/O, TEST CHANNEL and STORE CHANNEL ID, the pending interruptions |

## Rules

- **The ISA calls the channels through its hooks.** The CPU's I/O instructions are `defs390` bodies. The machine
  defines their hooks (`s390-io-start` and the others) again, onto `css-sio` and the others.
- **The machine defines the channels' hooks again.** `css-device-start`, `css-device-ccw` and `css-device-halt` give
  the commands to the machine's devices (for example `src/dev/storage/ckd`). `css-check-block` checks the storage keys,
  `css-caw`, `css-store-csw`, `css-store-status` and `css-store-chanid` read and write the assigned locations, and
  `css-now` gives the machine's time.
- **A channel program runs at START I/O.** Its ending status is an I/O interruption `*css-latency*` units of the
  machine's time later. A device that waits (a console read with no line) answers `+css-wait+`. The program stays
  busy in the device until the machine calls `css-resume`. A program of more than `*css-turn*` commands stays busy too,
  and goes on when the machine calls `css-go-on`: one with no end leaves the CPU its turn to halt it. 256 chained
  commands without data are a program check ([S370POP] 13-71).
- **A channel is installed by a device or by the machine.** `css-attach` installs the device's channel, and
  `css-install` installs a channel with no device described on it. TEST CHANNEL gives 3 only for a channel that is not
  installed.
- **An immediate command moves no data.** A device marks one with `+css-immed+` (channel end at initiation,
  [S370POP] 13-55): its CCW's count is left, CD is ignored and incorrect length is not indicated. First and not
  chained, START I/O stores the CSW's status portion with condition code 1 and leaves no interruption.
- **Fixed tables.** The table holds 512 devices and one data chain holds 64 CCWs and 65535 bytes. A longer chain ends
  with a program check, counted in `*css-checks*`.
- **Not described.** The multiplexer channel's interleaving, logout, a PCI interruption of its own (the PCI flag
  shows in the ending CSW), read backward with data chaining, data read into the later CCWs of their own data chain,
  and the deferred condition code of START I/O FAST RELEASE (it is START I/O but for an immediate first command).

Tests: `tests/dev/bus/css` (`dev_css`).
