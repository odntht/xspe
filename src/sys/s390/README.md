<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# `src/sys/s390` — an IBM System/370

One CPU of the S/370 model (`src/isa/s390`, model `s370`) with its storage, its channels
(`src/dev/bus/css`), a 3215 console, printers, a card reader and punch, CKD DASDs
(`src/dev/storage/ckd`) and 3705 communications controllers that run an NCP (`src/dev/net/c3705`). A Hercules configuration file says what the machine has. The machine boots
MVS 3.8j (TK4-, [TK4]). It has no firmware, so `lle` is its only mode. The CPU runs in its interpreter.

| File | What it holds |
| --- | --- |
| `machine.cmake` | the machine: its ISA model, `XSPE_S390_BUS`, its device areas |
| `package.lisp` | the package `:sys.s390` |
| `cpu.lisp` | the CPU, its storage, its CPU ID, the power-on, the TOD clock, CPU timer and interval timer in the machine's time |
| `ur.lisp` | the 3215 console (and its reply rules), the 1403 and 3211 printers, the 3505 reader, the 3525 punch |
| `chan.lisp` | the hooks of the channels and of the ISA's I/O instructions, the DASDs, the 3705s' time |
| `conf.lisp` | the Hercules configuration statements the machine reads |
| `loop.lisp` | the IPL and the run: instructions, interruptions, the wait state |
| `main.lisp` | the options, the boot, the run and the summary |

## Run

```sh
cd tk4                        # the TK4- tree, outside git
kit --ipl 0x148 --reply 'IEA101A=' conf/tk4-.cnf
```

Each 3705 takes one Telnet or TN3270 client on its `lport` (TK4- has 3705s at 660 and 661, ports 37051
and 37052). With the default `--net loop` only the kit can connect. `--net lan` opens the ports on the host, at
127.0.0.1: a terminal emulator on this machine can connect, and nobody else. To let other machines in, give the
statement an `lhost`: an address of the host, or `*` for all of them. Telnet is not encrypted and the guest's
logon is the only lock (TK4-'s users and passwords are in its manual), so do that only on a network you trust.
VTAM must activate the NCP first (TK4-'s `N07` and `N10`). A run is paced (the default) for a person at a
terminal: `--unpaced` lets the guest's clock run ahead, and a session that waits for its user is soon ended.

The console's lines go to the terminal. `--reply TEXT=REPLY` types REPLY on the console each time the console
writes a line that holds TEXT (rules split by `;`). The DASDs' writes go to their overlays (`IMAGE.xov` beside each
image).

A 3505 and a 3525 take one word that Hercules has not: `codepage=037`, which they have without it, or
`codepage=1047`. It is the EBCDIC of their cards. A C source has its brackets and its circumflex elsewhere in the two,
and MVS's GCC reads 1047.

<!-- modes -->
Modes: `lle` (`-DXSPE_MODE`).

<!-- options -->
| Option | Default | |
|---|---|---|
| `--ipl ADDR` | none: refused | the device to IPL from, a channel address (`0x148`) |
| `--reply RULES` | none | `TEXT=REPLY` rules, split by `;`, 16 at most: REPLY is typed when a line of the console holds TEXT |
| `--insn-time UNITS` | 1024 | the TOD clock's units an instruction takes, 4096 a microsecond |

## Rules

- **Every instruction is the ISA's.** The I/O instructions, SSK, ISK, RRB and the others are `defs390` bodies. The
  machine defines only the hooks they call.
- **The channel and the DASD are shared devices.** The machine joins them to its storage keys and its devices in
  `chan.lisp`.
- **Time is the machine's.** Each instruction is `--insn-time` units of the TOD clock.

## Not described

The machine-check interruption, the restart key, more than one CPU, the 3270 terminals and printers, tapes, the
channel-to-channel adapters (3088 CTCT, which TK4- has at 610 and 611), the 2703 transmission control (start-stop
and BSC lines; TK4- has four BSC lines at 670 to 673): their devices are not operational. Hercules describes the
3088 over TCP in `ctcadpt.c` and the 2703 in `commadpt.c` ([HYPERION]). The 3705's limits are in
[src/dev/net/c3705](../../dev/net/c3705/README.md). Typed
input from the terminal (the console reads only the reply rules' lines). The ESA/390 and z channel subsystem.
