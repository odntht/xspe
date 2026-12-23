<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# `src/dev/net/c3705` — an IBM 3705 communications controller running an NCP

A 3705 on an S/370 channel (`src/dev/bus/css`), as VTAM sees it when the 3705 runs an NCP. The controller runs
no 3705 code: it answers VTAM as an NCP would, as Hercules' 3705 does ([HYPERION] `comm3705.c`, facts only). One
Telnet or TN3270 client at a time on its port is the remote NCP's switched PU and its LU. Package
`:dev.net.c3705`.

| File | What it holds |
| --- | --- |
| `package.lisp` | the package and its exports |
| `piu.lisp` | the NCP's state, its queue of PIUs for the host, the FID1 TH and the RH, the PIUs it sends unasked (REQCONT, INOP, the client's input, SIG) |
| `tn.lisp` | the client: the port, the Telnet negotiation, the records, the host's data to the client |
| `ncp.lisp` | the answers to VTAM's PIUs: ACTPU, ACTLU, BIND, CONTACT and the others, all positive |
| `ca.lisp` | the channel adapter's commands ([C3705POO] chapter 10), attention, the controllers' time, the settings |

## Rules

- **The machine attaches the controller and gives it the commands.** `c3705-attach` puts a controller on the
  channels at an address with the machine's device kind. The machine's `css-device-ccw` calls `c3705-ccw` for that
  kind. The setters take Hercules' keywords: `c3705-set-subareas` (LOCSUBA, RMTSUBA), `c3705-set-name` (LOCNCPNM,
  RMTNCPNM), `c3705-set-station` (IDBLK, IDNUM), `c3705-set-unitsz`, `c3705-set-ackspeed`, `c3705-set-listen`
  (LHOST, LPORT).
- **The machine gives the controllers their time.** `c3705-poll` takes the machine's time in microseconds and
  gives the next time a controller is due. Attention and the client's bytes happen only at a poll.
- **The sockets are the run's.** The port opens through `src/lib/net.lisp`. With `--net loop` only the kit can
  connect, and with `--net lan` or `--net host` a terminal emulator can. `--net off` refuses the port.
- **This host alone, until the configuration says more.** The port opens at LHOST, which is 127.0.0.1 when none is
  given (`c3705-attach`; Hercules listens on every address then). Telnet hides nothing and asks nothing: whoever
  reaches the port is at the guest's logon. LHOST=`*` opens it on every address of the host, and the run says so.
- **VTAM says when the line is open.** The port takes a client only after VTAM's ACTCONNIN for the remote NCP's
  link, and the next one only after its ABCONN for the last. A client that comes sooner waits in the port's backlog.
- **One attention for one Read.** To VTAM a Read that finds nothing is an error of the line, and a few of them take
  the NCP out of service. An attention is repeated only when no Read came for 150 ms and more.
- **The client is a stranger.** Its input leaves 8 of the queue's 64 PIUs to the NCP's answers. A record goes to
  the host whole or not at all. One record goes at each poll, and what came with it waits. When a client leaves,
  its LU goes with it: the next client has one only after VTAM's next ACTLU, so it gets neither the output nor the
  session of the one before.
- **FID1 only.** The controller reads and writes FID1 PIUs alone, as Hercules does.

## Not described

- **The 3705's own code.** Write IPL's load text is not run. The NCP is "loaded" because its ACTPU response names
  the module that VTAM would load.
- **A real remote NCP.** The remote NCP (RMTSUBA, RMTNCPNM) is in the same controller, as in Hercules. No link
  goes to another controller over a socket. Hercules reads RPORT, RHOST, DIAL, RTO, PTO, ETO, SWITCHED, LNCTL and
  DEBUG and does nothing with them. The machine reads them and says that they are not used.
- **The 3791 mode** (`emu3791`, FID2 PIUs): refused by the machine.
- **More than one LU for each controller,** pacing, segmenting, and the negative responses. Every request that
  asks a definite response gets a positive one.
- **The NCP's handling of the nonstandard commands** (Write Start, Read Start, Restart Reset). They end at once.

Tests: `tests/dev/net/c3705` (`dev_c3705`: VTAM's side, `dev_c3705_client`: the client's).
