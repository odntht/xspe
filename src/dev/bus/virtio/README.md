# src/dev/bus/virtio

The shared virtio core, package `dev.bus.virtio`: one description of a
virtio device's common part, of every revision from the 0.9.5 draft
([VIRTIO095]) to 1.3 ([VIRTIO13]), its virtqueues and its transports. A
device type (net, blk, console, ...) is its own package that declares itself
with `defvirtio` and handles its requests; none is here yet. No machine wires
this area yet.

| File | What |
| --- | --- |
| `package.lisp` | The package and its exports. |
| `types.lisp` | The device types (ID, name, the revisions that list and specify each, the transitional PCI ID), `+vio-id-<name>+`, the device-independent feature bits. |
| `virtio.lisp` | The device struct `vio` (it includes `dev`), the machine's hooks, features and their negotiation by revision, the configuration space and its generation, status and reset, queue state, `defvirtio`. |
| `ring.lisp` | The split ring (indirect descriptors, EVENT_IDX, NOTIFY_ON_EMPTY) and the packed ring (wrap counters, event suppression); the request API. |
| `pci.lisp` | virtio over PCI: legacy (I/O BAR 0), transitional and modern (the vendor capabilities, PCI_CFG, shared memory, VENDOR_CFG), MSI-X and INTx through `src/dev/bus/pci`. |
| `mmio.lisp` | virtio-mmio version 1 (GuestPageSize, QueuePFN, QueueAlign) and version 2. |
| `ccw.lisp` | virtio-ccw revisions 0, 1 and 2 as a device-side command handler. Not wired (see below). |
| `xport.lisp` | Notifications and the reset sent to the device's transport. |

## Rules

- Revisions are numbers: 9 (0.9.5), 10 to 13 (1.0 to 1.3). A device offers
  only the features its revision and its transport have
  (`vio-offer-transport`). A type's feature carries the revision that added
  it in `defvirtio`.
- The modern interface is little-endian. The legacy interface (no
  VERSION_1) uses the guest's order: the machine says it with the hook
  `vio-legacy-be`. The order applies to the rings and to the multi-byte
  fields of the configuration space.
- **Every address is the guest's word.** The machine says where the guest's
  memory is, `(vio-memory d base len)` after `NAME-SETUP`, for each region. The
  package tests every ring, table, buffer and indicator against it before it
  calls a hook, with no sum that can wrap. What is not all in one region is a
  driver error: it is said once, DEVICE_NEEDS_RESET is set, and nothing is read
  or written. A device that was given no memory reaches none. A type that finds
  an address in a request's own data uses `vio-rd` and `vio-wr`, or asks
  `vio-mem-p` first; it never calls a hook with it.
- A length is the guest's word too. A chain has 2^32 bytes at most
  ([VIRTIO13] 2.7.5.2), and its buffers may all be the same memory, so a type
  bounds the work of one request by itself.
- Every table has a fixed size: 64 queues of 1024 entries at most, 1024
  buffers in a chain, 256 bytes of configuration space, 3 shared memory
  regions, 4 regions of guest memory, 32 MSI-X vectors. A device beyond these is refused, said once.
- A driver error that the device cannot recover from (a bad chain, an idx
  too far ahead) sets DEVICE_NEEDS_RESET and sends the configuration change
  notification ([VIRTIO13] 2.1.2). Other errors are refused, said once,
  and ignored.
- A transport register returns an event: a queue's index (a notification),
  or `+vio-ev-config+`, `+vio-ev-reset+`, `+vio-ev-live+`, or
  `+vio-ev-qreset+` plus the queue. The machine gives the event to the
  type's `NAME-EVENT`. The device handles a queue when the machine calls
  `NAME-EVENT`, not inside the register access.
- One notification has at most as many chains taken as the ring has entries.
  What a request writes may make the next chain available, so a guest could
  hold the machine for ever otherwise. When more is available, `NAME-EVENT`
  gives the event back instead of `+vio-ev-none+`, and the machine passes it on
  again at its next turn: not in a loop, and not never, since with EVENT_IDX the
  driver need not notify again.
- A chain ends with the reset of its device or its queue. `vio-push` leaves out
  one that was taken before it ([VIRTIO13] 2.4.1, 2.6.1.1.1). A type that keeps
  chains for later forgets them, and every guest address with them, in `:reset`
  and `:queue-reset`: the driver may use that memory for something else.
- **The device runs on the thread of the guest's processor, or while the
  processors stand still.** The rings are read and written a byte at a time
  through the hooks, in the order that the specification asks for, with no
  barrier. A processor on another host thread could see half of an index, or an
  index before what it stands for, and the device could take half of the
  available index for a driver error. A machine that runs its processors beside
  its devices first needs hooks that read and write 16 bits at once, in order.
  There are none yet.
- The transport is a field of the device, not a build choice: one machine
  can have virtio devices on PCI and on MMIO. `xport.lisp` branches on it.

## The machine's hooks

Declared `notinline` with defaults. A machine or a test defines them again.

- `(vio-dma-read8 d a)`, `(vio-dma-write8 d a v)`: one byte of guest physical
  memory (default `dev-dma-read8` and `dev-dma-write8`). They only move it: `a`
  is always in a region of `vio-memory`. They reach memory and never a register:
  a guest could lay a buffer over the device's own notify register otherwise,
  and one request would run inside another. Address translation (ACCESS_PLATFORM,
  an IOMMU) belongs in them. The regions are then those of the bus addresses, and
  the hook has to test what it translates them to.
- `(vio-legacy-be d)`: 1 when the guest is big-endian.
- `(vio-signal d)`: the interrupt state changed (MMIO's `dev-irq` bit 0,
  PCI's INTx level, MSI-X messages queued in `src/dev/bus/pci`).
- `(vio-ccw-irq d)`, `(vio-ccw-adapter-irq d isc)`: the I/O and adapter
  interruptions of CCW.

## A device type

```lisp
(defvirtio echo :type :rng :queues 1 :queue-size 16
  :config ((word 0 4 :rw t :init #x11223344))
  :request echo-req)
```

This defines `ECHO-SETUP (d rev)`, `ECHO-EVENT (d ev)`, `+ECHO-CFG-WORD+`,
`ECHO-CFG-WORD` and `ECHO-CFG-SET-WORD`. The machine calls `ECHO-SETUP`,
`vio-memory`, then `vio-pci-init`, `vio-mmio-init` or `vio-ccw-init`. A request handler
`(fn d q)` reads the chain with `vio-in8` .. `vio-in64` (`vio-vin16` ..
in the device's order), writes with `vio-out8` .. `vio-out64`, and returns
the bytes it wrote, or `+vio-later+` to push the chain itself later with
`vio-push` and `vio-flush` (what it keeps for that is `vio-chain`, one 64-bit
word; the buffers are there only until the next chain is taken). FFFFFFFFh is
`+vio-later+`, so a request writes fewer bytes than that. A queue that the device fills (a receive queue) uses
`:kick` and calls `vio-pop`, `vio-push` and `vio-flush` when it has data.

## Not described

- Administration virtqueues (ADMIN_VQ, [VIRTIO13] 2.13) and SR-IOV: not
  offered, refused by name if a type offers them.
- Shared memory regions have a place (PCI BAR 2, MMIO SHMBase) but no
  memory behind them: the type maps that memory.
- **CCW is not wired.** virtio-ccw needs the subchannels of an ESA/390 or
  z/Architecture channel subsystem (START SUBCHANNEL, ORB, SCHIB, IRB,
  adapter interruptions, DIAGNOSE 500h). xspe does not describe that
  subsystem: `src/dev/bus/css` is the System/370 channels only. A machine
  must not wire `ccw.lisp` until that layer exists.
- `ccw.lisp` gives the commands only. It has no subchannel layer.

## Tests

`tests/dev/bus/virtio/virtio.lisp` (`dev_virtio`): an echo device on
modern and legacy PCI, MMIO version 1 and 2, and CCW revisions 2 and 0,
with the split and packed rings in the test's own guest memory. The
tests of the wrap counters, of the event in the lap before, and of the
16-bit indices across 2^16 fail when their rule is removed.
