<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# `src/dev/storage/ckd`: a count-key-data DASD

Package `DEV.STORAGE.CKD`. A DASD control unit and up to 32 disks (2314, 3330, 3340, 3350, 3375, 3380, 3390), each
over a Hercules CKD image, as the S/370 machine (`src/sys/s390`) needs them to boot MVS 3.8j. The machine's channel
calls it; the channel's own commands (TIC, the CAW, the CSW, data chaining) are the channel's.

## Sources

Hercules SDL Hyperion ([HYPERION] in `docs/refs.md`), read for facts only: it is under the Q Public Licence, and no
line of it is copied or translated. The behaviour is written again in Lisp. `ckddasd.c` gives the commands, their
checks, status and sense; `dasdtab.c` gives the devices' geometry, Sense ID and Read Device Characteristics;
`cckd.h`, `cckddasd.c` and `dasdblks.h` give the image formats (`src/lib/cckd.lisp`). The IBM DASD manuals were not
at hand, so every DASD fact here is Hercules'. The unit status bits are [S370POP]'s.

## Files

| File | Contents |
| --- | --- |
| `tab.lisp` | `*CKD-BUF*`, the data buffer the channel shares; the device and control unit tables; the Sense ID and RDC bytes |
| `ckd.lisp` | the control unit's struct (`*CKD*`), a unit's medium, orientation and flags, the sense bytes, the track's fields read and written, the attachment |
| `ccw.lisp` | `CKD-START`, `CKD-CCW` and the commands |

## The interface

- `(ckd-attach u path len)`: unit U over the image named by LEN bytes at flat PATH (as `ata-set-disk`), then
  `(ckd-set-overlay u base)` and `(ckd-store u k path len rw)` (as `ata-set-overlay` and `ata-store`).
- `(ckd-start u)` at each channel program; `(ckd-ccw u cmd count chained)` at each command: bits 0-7 the unit
  status, bits 8-23 the residual count. A write reads COUNT bytes of `*CKD-BUF*`; a read or sense writes
  `(ckd-avail u)` bytes there, of which the channel stores COUNT minus the residual.
- `(ckd-devtype u)`, `(ckd-sense-byte u i)`, `(ckd-set-devnum u n)` (sense byte 4), `(ckd-forget)` after a state
  is loaded.

## What is described

Read IPL, No-operation, Sense, Sense ID, Read Device Characteristics (3380, 3390), Seek, Seek Cylinder, Seek Head,
Recalibrate, Restore, Set File Mask, Read and Set Sector, Search ID, Search Key and Search HA Equal (and the
multitrack forms), Read Data, Read Key and Data, Read Count, Read Count Key and Data, Read R0, Read Home Address, Read
Multiple CKD, Write Data, Write Key and Data, Write CKD, Write R0, Write Home Address (its bytes taken, nothing
written), Erase, Device Reserve, Unconditional Reserve and Device Release (one system: each is a Sense), Read and
Reset Buffered Log. The orientation, the index marker and its second pass (no record found), the multitrack advance
(end of cylinder), the file mask, the write chaining rules, and the 3880 and 2107 control units' rule that a read
follows a seek.

Writes go to the medium's overlay (`src/dev/storage/blk`), a whole track at the end of the command that wrote it.
A unit with no overlay, or one that takes no writes, gives unit check with equipment check and write inhibited.

## What is refused

Each is said once and ends with command reject:

- the ECKD commands (Define Extent, Locate Record and its extended form, Prefix, Read Track, Write CKD Next Track,
  the Write Update commands): MVS 3.8 does not use them;
- track overflow: Write Special CKD, and a record whose count has the overflow bit (an equipment check);
- Space Count: Hercules does not have it, and no other source of its facts was at hand;
- the diagnostic commands (Diagnostic Read Home Address, Diagnostic Control);
- the subsystem and path group commands (Perform Subsystem Function, Read Subsystem Data, Sense and Set Path Group
  ID, Reset Allegiance, Suspend Multipath Reconnection, Read Message ID, Set Subsystem Mode, Define Subsystem
  Operation, Read Configuration Data).

A compressed image is not written in place and its overlay is not committed (`src/dev/storage/blk`). The images
that `src/lib/cckd.lisp` refuses (shadow files, 64-bit images, multi-file images, bzip2 tracks) are not attached.
The incomplete-domain check after a Read IPL (Hercules' command reject when the domain's commands are not chained)
is not made: the interface does not say whether a command chains to the next.

## Tests

`dev_ckd` and `lower_dev_ckd` (`tests/dev/storage/ckd`): images made by the test itself.
