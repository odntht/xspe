<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/os/horizon: Horizon, the Switch's operating system

Package `OS.HORIZON`: what the Switch's machines (`src/sys/nx` and the
Switch 2's `src/sys/ounce`) share, as `src/os/orbis` is for the PS4 and the
PS5. The machine loads it first (`XSPE_MACHINE_BASE`); its parameters are
`params.lisp` (`XSPE_HORIZON_PARAMS`, this one, the Switch's, by default;
`src/sys/ounce/params.lisp` for the Switch 2). It is the first step of the
port of ScarletNX's HLE (docs/refs.md, [SCARLETNX]).

| File | What |
|---|---|
| `package.lisp` | `OS.HORIZON` |
| `params.lisp` | the address space (39 bits, the core's wide space; fewer in a build whose host cannot give them, cmake/guestspace.cmake), the code region from 0x08000000, the threads' TLS blocks, the NPDM defaults, the offset of the ACID's magic (and the other machine's, refused), an NRR's header and if ldr:ro checks its certification's mask and pattern |
| `loader/lz4.lisp` | the wide space's accesses (`wr8` ... `ww64`), LZ4 blocks decoded from the flat staging area into it |
| `loader/nso.lisp` | the module table (with `DT_INIT_ARRAY`/`DT_FINI_ARRAY` and 32-byte build IDs) and a row for a module that ldr:ro maps at run time: `module-place`; an NSO's non-overlapping segments below 4 GiB placed, LZ4, ZBIC or raw (the SHA-256s not checked yet) |
| `loader/nro.lisp` | an NRO's image, build ID, and optional `control.nacp` asset span (`nro-assets`) |
| `loader/npdm.lisp` | main.npdm: 64-bit, the address space, the main thread's priority, core and stack, the program id; the ACID's magic at this machine's offset (`*npdm-ounce*` at 0x300), the other machine's NPDM refused by name |
| `loader/mod0.lisp` | MOD0, the dynamic table (`DT_INIT_ARRAY`/`DT_FINI_ARRAY`), bounds-checked image/hash parsing, the symbol count |
| `loader/relocate.lisp` | what rtld does: RELA, REL, RELR and the jump slots of every module, RELATIVE, ABS64, ABS32, GLOB_DAT, JUMP_SLOT, symbol visibility (`st_other`), weak undefined handling, symbols bound across modules in load order; called when an ExeFS has no rtld and module 0 starts with UDF, and with a journal (`relocate-journal`, `relocate-undo`) for the RTTI reader, every word written put back |
| `loader/rtti.lisp` | the Switch's RTTI reader (`define-rtti` of aapcs64, `src/core/rtti.lisp`) fed from every module: its segments, its text, the vtable symbols of its dynamic symbol table, each range checked (`define-rtti-symbols`, `src/lib/rttisym.lisp`), else its vtables by shape in its data segment; read relocated, and put back where the program relocates itself |
| `loader/pfs.lisp` | a partition's file table, PFS0 (an NSP's, an ExeFS's) or HFS0 (a gamecard's), staged |
| `loader/keys.lisp` | the user's prod.keys and title.keys, read in place (the options, else where ScarletNX reads them: `host-nx-keys-path`), a key by its name or made from the master keys and sources; the common tickets' title keys; a file's bytes zeroed after the load, no key ever said |
| `loader/nca.lisp` | an NCA: its header decrypted (AES-XTS, NCA3 and NCA2; a decrypted one as it is), its key (the key area's, or a title key), its sections decrypted as they are read (AES-CTR); an NCZ (one stream or blocks) read as the NCA it was; a sparse section, its holes read as zeros; an NCA0, a section of AES-XTS and a table that is not valid refused by name |
| `loader/dump.lisp` | an NSP or an XCI read in place: its program's NCA (the lowest title of the Program NCAs that are not an update's), its ExeFS, its RomFS; an update's (`--update`, or in the dump) laid over it, its RomFS through its relocation and AES-CTR-EX tables (LibHac's bucket trees, as ScarletNX ports them) |
| `loader/program.lisp` | a program: an NRO, an ExeFS (main.npdm, rtld, main, subsdk0-9, sdk), or the ExeFS of an NSP's or XCI's program (`program-load-image`: the machine's IMAGE, any of them); NROs and rtld ExeFSs relocate themselves, while a multi-module ExeFS with no rtld (UDF at module 0 +0) is relocated and bootstrapped with `DT_INIT`/`DT_INIT_ARRAY`/`DT_FINI_ARRAY`/`DT_FINI` into `nn::init::Start`; then the RTTI reader fed (`rtti.lisp`) |

A loader reads each file into the flat space's staging area (lib's
`stage-alloc`, `host-file-read`) and writes the program into the wide
space, where A64 code runs.

The kernel's threads and their synchronization are a service area of their
own (`XSPE_MACHINE_SERVICE_AREAS`: in the mle and hle modes), on the thread
machinery (`kernel/`, kernel/README.md). IPC and the
first services load inside it: `ipc/` (ipc/README.md) and `service/`
with sm, set and fsp-srv (service/README.md), after `fs/`, the storage of
fsp-srv (fs/README.md).

Not done yet: the SDK's imports bound to hle's hooks; in a dump, the
content meta (a title of several programs runs its first), the hashes
below a section's master hash, a DLC.

Tests (`tests/os/horizon`): `horizon_dump` reads mknsp.c's synthetic
dumps (made-up keys, the fixtures' ExeFS: NSPs, XCIs, an update) as their
folder is read, lib's AES-XTS and CTR first against known answers, and their
refusals; `horizon_dump_run` reads their RomFS from A64 code through fsp-srv;
`kit_nx_dump` (and `kit_ounce_nsp`) runs the binary on them.
`horizon_load` loads an NRO and an ExeFS
(a test rtld, main and subsdk0) that `mkfix.cmake` makes from the
directory's assembly (llvm-mc, ld.lld, `nxpack.c`: no game content),
checks the module table, and runs each program in the A64 interpreter to
its `svc #0x7`. Each relocates itself: the NRO's crt0 applies its RELR
table, as libnx's does, and the rtld (`rtld.s`) relocates and binds each
module. The test checks that each word gets the base one time, and that
`relocate.lisp` writes the same words as the rtld. `horizon_nortld` (and
`kit_nx_nortld` in `nx` builds) loads an ExeFS with no `rtld` whose
`main` starts with `UDF #1` and whose `sdk` exports `nn::init::Start`,
checking BSS zeroing, cross-module relocations, and `DT_INIT`/`DT_FINI`
callback ordering. `horizon_zbic` (and `kit_nx_zbic`, `ounce_zbic`,
`kit_ounce_zbic`) checks `zbic-frame-wide` on a compressed ZBIC frame
with `-1` counts and loads a ZBIC-compressed ExeFS (`nxpack nso-zbic`,
flags `0xBF`) through `rtld` to `svc #0x7`.
