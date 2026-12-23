<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/os/horizon/fs: the storage of Horizon's file system service

Package `OS.HORIZON.FS`. What fsp-srv (src/os/horizon/service/fsp.lisp)
serves, and later the SDK's `nn::fs` functions that the kit answers with
no IPC. The behaviour is ScarletNX's `src/nx/hle/filesystem/fs.c` and
`src/common/filesystem/tree.c` at the commit before its fsp-srv went
(3e55ae45, [SCARLETNX]); its RomFS builder is Eden's
`fsmitm_romfsbuild.cpp` ([EDEN]).

| File | What |
|---|---|
| `package.lisp` | `OS.HORIZON.FS` |
| `host.lisp` | the platform's file system (the `host-fs-` interfaces, as the PS3's lv2 declares them, and `host-fs-name-max`), with a reference in memory for the tests |
| `path.lisp` | fs's results; a guest's path read from its buffer and normalized (separators, `.`, `..`, the refusals) into one of two slots |
| `romfs.lisp` | the game's RomFS: a dump's, decrypted from its NCA as it is read (src/os/horizon/loader/dump.lisp), an NRO's, among its assets, read in place from the NRO's file (`romfs-init-nro`), its folder's `romfs.bin` read in place, or an image made from its `romfs/` folder (the header and tables in the staging area, sized when the folder is read; each file's data read from its host file) |
| `sysdata.lisp` | the system data a program opens by its id (fsp-srv's OpenDataStorageByDataId): the MiiModel (0100000000000802, `src/lib/mii`'s six files) in a RomFS image made at its first open, any other id an archive with no file |
| `files.lisp` | the file systems of folders: the saves (`/nx/save/<title>/<kind>`, with explicit `SaveDataAttribute` `program_id` / `system_save_data_id` support) and the SD card (`/nx/sdmc`) below the platform's file system root, their open files, clipped directory entry reads, and I/O errors |

The RomFS's tables are sized when its folder is read: a first walk counts
the folders, the files and the bytes of their names, then one region of
the staging area holds them (48 bytes for each folder or file, the names,
the header and tables). The other tables are fixed: 16 file systems, 32
files and 16 directories open; a full table refuses the next open with
OutOfHandles, said once.

### A save's commit

A save's folder holds `0/`, the last commit, `1/`, the working copy that
the program sees, and `.journaled`. An open makes `1/` a copy of `0/`. A
commit copies `1/` to `syncing/`, renames `0/` to `_/` and `syncing/` to
`0/`, then removes `_/`. No file of `0/` is removed while it has that
name, so a kit that dies at any moment leaves the last commit whole or
the new one: with `0/` there, `syncing/` and `_/` are leftovers, which
the next open removes; with none, it died between the two renames, and
the open finishes the commit from `1/`. A rename that the host refuses
(on Windows, while a file in `0/` is open through a read-only mount)
fails the commit, and `0/` stays what it was. A save whose working copy
cannot be made whole (a full disk) is not opened, since the program would
commit what is missing. A deleted save leaves by one rename as well, to
`_` beside it. `_/` is the name ScarletNX uses.

Nothing is synced to the disk. A rename is one step for every program,
but what a power cut leaves is the file system's order: ZFS keeps the
order of the changes, others can lose the new files' bytes and keep the
renames. A sync of each file and the folders before `_/` goes would
close that, and it is a stall. Measured on 2026-12-23 on this project's
workstation (ZFS on an SSD, other work running), a commit without and
with it: 3 files of 4 KiB 0.4 and 16 ms, 3 of 1 MiB 1.0 and 14 ms, 20 of
64 KiB 1.6 and 110 ms (medians of 30), the longest 270 ms, while the
guest's threads wait.

The save folders' names fit the host: `host-fs-name-max` tells the
longest name. On a host with 8.3 names (MS-DOS), each 16-digit id is two
folders of 8 digits, and a user's save is `user/` and four folders of 8
digits: `/nx/save/01000000/000ab000/user/01234567/89abcdef/...`. The map is
the same on each run, and no two ids share a path.

A save has a journal (`fss-open-save`, `fss-commit`, files.lisp). Its
folder holds `0/`, the last commit, `1/`, the copy that the program works
in, and the mark `.journaled`; opening it for writing makes `1/` from
`0/` again, so what a run wrote and did not commit is gone. A commit
copies `1/` to `syncing/`, removes `0/` and gives `syncing/` its name; it
is refused while a file of the save is open for writing. A save folder
that already holds files and no mark is an older one, written in place,
its Commit with nothing to do. The temporary storage has no journal.
Read-only saves (`OpenReadOnlySaveDataFileSystem`) refuse writes with
`WriteUnpermitted`.

Not ported yet: a save's quota (the free space is a constant), and its
extra data kept between runs (what is read is made from the attribute,
the owner and the sizes: `fsp-extra-byte`, service/fsp.lisp).

The launch (`fs-launch`, files.lisp): the step that boots the kernel in the
kit binary (src/os/horizon/kernel/boot.lisp, from src/sys/nx/main.lisp)
empties the program's temporary storage, as the console does at each
launch, then mounts the RomFS: a dump's (`romfs-init-dump`, read from its
NCA), else the game folder's (`romfs-init`): the parent of the ExeFS folder,
as the extraction leaves it. An NRO has no game folder: its RomFS is the one
among its assets, after its image (`romfs-init-nro`, its place kept by
src/os/horizon/loader/nro.lisp), read in place from the NRO's file; an NRO
with none has no RomFS (said once). The game folder is the maintainer's
choice (PR #119, answer 6).

Not done: the names that a game gives its own files in a save are kept
as they are, also on an 8.3 host. The maintainer chose this for now (PR
#119, answer 8). A map of them, with a map file in each save, is open
work: issue #156.

Tests: `horizon_save_kill`, a save when the kit dies, or the host refuses,
at each change that a commit, an open or a delete makes; `horizon_fs` and
`horizon_fs_run` (tests/os/horizon,
src/os/horizon/service/README.md); `horizon_fs_big`, a RomFS of 4201
files, checked by a reader in the test; `kit_nx_game`, the binary on a game
folder (its RomFS mounted, its temporary storage emptied); `horizon_kern_fs_ldr_batch` covers explicit `SaveDataAttribute` id resolution.
