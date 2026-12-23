# Virtual networks

The console's sockets are on the network state (`src/lib/net.lisp`, docs/run.md, "Network"). This document plans
what goes between that state and the host: the back end that carries the host's sockets, and a virtual network
(a VNet) of nodes between the console's network card and the world. A VNet keeps a game in a "firejail", gives
false DNS answers and a MAC address of its own, and taps the game's packets for an external tool.

## Index

* [The decisions](#the-decisions)
* [Back ends](#back-ends)
* [A VNet](#a-vnet)
  * [Nodes](#nodes)
  * [Static and dynamic](#static-and-dynamic)
  * [Cards](#cards)
  * [The tap](#the-tap)
* [Examples](#examples)
* [Steps](#steps)
* [For the maintainer](#for-the-maintainer)

## The decisions

The user decided these on 2026-12-11:

* The network back end is a host option of the build, never a switch at run time: `auto`, `sockets`, `raw`,
  `io_uring` (the Linux default), and on Windows `iocp`, `rio` and `wsapoll`. `io_uring` is `io_uring_raw` (the
  raw system calls, a stable interface of Linux).
* "Raw sockets" is two back ends. `sockets` maps the console's sockets to the host's BSD sockets. `raw` carries the
  console's L2 frames on a TAP device, AF_PACKET or BPF.
* A VNet's topology goes into the global Lisp file that configure writes, `<build>/gen/build.lisp`, and the build
  reads it from there.
* The topology is static (configure bakes it into the kit's tables) or dynamic (the run reads it). The dynamic
  form costs more at run time: it is an option of the build, off by default and on in CI. The run names its file
  with `--vnet FILE` (the maintainer chose (a)).
* A node that refuses traffic gives the console ENETUNREACH, as `--net lan` does (the maintainer chose (a)).
* The tap writes a pcapng file and a live local socket (a Unix-domain socket, or a named pipe on Windows).
* q35 can have more than one network card, each with its own back end. A console usually has one card. A build of
  one card pays nothing for more cards.

## Back ends

`-DXSPE_NET_HOST` names the back end (`cmake/switch.cmake`, an `xspe_host_option`):

| Value | Platforms | What it is | State |
| --- | --- | --- | --- |
| `none` | all | no host network: a run has `--net loop` and `off` alone | written |
| `sockets` | unix | BSD sockets, non-blocking, polled by `poll(2)`/`ppoll(2)` on the machine's tick (`src/hostisa/netbody.lisp`) | written |
| `io_uring_raw` | Linux | the sockets' polls as one-shot `POLL_ADD` on io_uring's rings, one `io_uring_enter` a tick, by the raw system calls `io_uring_setup` and `io_uring_enter` (`src/hostisa/netbody.lisp`). Sends and receives stay non-blocking system calls | written |
| `io_uring` | Linux | alias for `io_uring_raw` | |
| `raw` | Linux, FreeBSD, macOS | the console's L2 frames on a TAP device, AF_PACKET or BPF: a MAC of its own, an emulated stack | declared |
| `wsapoll` | Windows | Winsock sockets, non-blocking, `WSAPoll` on the tick (`src/hostisa/netbody.lisp`) | written |
| `iocp` | Windows | Winsock with I/O completion ports | declared |
| `rio` | Windows 8 and later | Winsock's Registered I/O: completion queues and registered buffers | declared |
| `auto` | | the platform's best that builds: on native Linux `io_uring` (raw system calls) when the kernel and headers allow it, then `sockets`; on non-native/CI Linux and other unix systems `sockets`; on Windows `iocp` then `wsapoll`; on DOS/Android/i386 `none` | |

The kernel allows io_uring when `kernel.io_uring_disabled` (Linux 6.6) is 0 or absent. On the `native` build
model configure reads it from this machine: 1 (privileged users and `io_uring_group` alone) and 2 (no one) leave
io_uring out, as a run must not need privileges. On another build model the kit carries it, and its run refuses it
with a message where the kernel does.

A declared back end is refused at configure until it is written, and `auto` then takes the next one. The build's
`net-host` switch is on when the back end is not `none`. The old values `ON` and `OFF` are `auto` and `none`.

Each back end is a command ISA (docs/hostisa.md): its calls, their kinds (issue, poll, wait), what a call blocks on
and its cost. The frame's solver then places the network's poll with the frame's other waits (the `io_uring`
back end is to share the ring of the `io_uring` wait host).

Two gaps of the `io_uring` back end, as written now: the poll is in the host layer (`src/hostisa/netbody.lisp`), not yet a
command table that the solver reads, and its ring is its own, not the wait host's. A socket's poll is one-shot: a
socket that closes with a poll in flight gets a new generation, so that a completion of the old socket never
reaches the handle's next socket (`lib_net_host_io_uring_raw`).

## A VNet

### Nodes

A VNet is a graph. The console's network card is one end, and the back end (the world) is the other. Between them
are nodes, each declared as data:

| Node | What it does |
| --- | --- |
| `card` | the console's network card: its MAC address (the console's, or a false one), its addresses |
| `switch` | an L2 switch between cards and links (Crossbow's virtual switch) |
| `allow` | a firewall: only the listed addresses, ports and protocols pass. Other traffic is refused with ENETUNREACH, as `--net lan` refuses it |
| `dns` | a DNS table: a name gives the listed address, and the other names give the console's "no connection" answer or go to the next node |
| `nat` | the console's addresses to the host's, as a router does |
| `tap` | a copy of each frame or packet to a pcapng file or a live local socket |
| `ipc` | a link to another process on this host (another kit, a server) by a local socket, with no host network |
| `stack` | an emulated TCP/IP stack: the console's frames end here, and the stack opens host sockets or IPC links. Needed with `raw`, or for a MAC of its own |
| `uplink` | the back end: the host's network |

A node changes only what it declares. A VNet of `card` and `uplink` alone is the network of today.

### Static and dynamic

* **Static** (the `native` build model, or a named baseline): configure appends the VNet's forms to
  `<build>/gen/build.lisp`. The build turns them into constants: each node a step of one straight path, each
  allow list a table that the build sorts. A node that the VNet does not have is not in the kit. A build with no
  VNet has the path of today and pays nothing.
* **Dynamic** (`-DXSPE_VNET_DYNAMIC=ON`: off by default, on in CI, as the `dynamic` build model is): the same
  forms, read by the run from the file of `--vnet FILE`. The kit then carries every node kind and walks the graph
  at run time. This costs more, and a build without the option never pays for it: its `--vnet` is refused, with
  the reason.

### Cards

A machine declares its cards. Most consoles have one: their network state has one card, and its path has no
choice in it. q35 can declare more cards, each with its own VNet and back end. Only a build with two cards or more
carries the multiplexer, as `XSPE_GPU_MULTI` does for the GPUs (docs/multigpu.md).

### The tap

A `tap` node writes pcapng: a section header, an interface for each card, and each frame with the time of the
emulated clock, so a `--deterministic` run gives the same file. The file goes to a path, and the live form to a
Unix-domain socket (a named pipe on Windows) that Wireshark reads with `-i`. A device of no Ethernet (the NES's
modem) declares its link type and its frames' bytes as data, and its tap writes that link type.

## Examples

**A game that sees only its own server.** One PS3 game whose multiplayer mod has a server, that server on this
host: `card`, `dns` (the server's name to 127.0.0.1, every other name "no connection"), `allow` (127.0.0.1, the
server's ports, UDP), `uplink`. The game reaches the server and nothing else.

**The packets of a game, to a tool.** `card`, `tap` (a live socket), `uplink`: the tool reads each packet as the
game sends it.

**Two kits with no network.** Each kit: `card`, `ipc` (a local socket with the other kit's name). The consoles
see one LAN, and no host socket opens.

## Steps

1. **The back end's choice** (done): `XSPE_NET_HOST` is a host option, its values the table above. `sockets` and
   `wsapoll` are the back ends of today. The others are declared and refused.
2. **The VNet's forms and the static path**: `defvnet` and its nodes in core's vocabulary, configure's append to
   `gen/build.lisp`, and `card`, `allow`, `dns` and `tap` (a pcapng file) on the path of today.
3. **The tap's live socket**, and `ipc` between two kits.
4. **`io_uring`**, the Linux default: the polls on the resolute's ring (done). Then the command table, the wait
   host's shared ring, and the sends and receives on the ring.
5. **The dynamic VNet**: `-DXSPE_VNET_DYNAMIC`, `--vnet FILE`, every node kind in the kit.
6. **`raw` and `stack`**: L2 frames, a MAC of the console's own, the emulated stack.
7. **`iocp` and `rio`** on Windows.
8. **More cards** for q35, each with its own VNet and back end.

## For the maintainer

The answers of 2026-12-11:

1. The file of a dynamic VNet: (a) `--vnet FILE`, an option of the binary. The maintainer chose (a). The dynamic
   VNet is an option of the build, off by default and on in CI.
2. What a node that refuses traffic gives the console: (a) ENETUNREACH, as `--net lan` does. The maintainer chose
   (a).
