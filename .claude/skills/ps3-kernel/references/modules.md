# Modules, NIDs, executables and boot

The facts come from xspe's `src/sys/ps3/lv2/nid.lisp`, `abi.lisp`, `src/sys/ps3/loader/*.lisp` and the README
files. These cite RPCS3's `PPUModule.cpp`, `sys_process.h` and `key_vault` as facts. Some facts come from the
public knowledge of the PS3 developer wiki. The mark *(unverified)* shows a detail from memory only.

## Contents

1. NIDs
2. Library imports (libstub) and how the binding works
3. Library exports (libent) and module info
4. The process parameter segments
5. SELF containers and decryption
6. Discs, PARAM.SFO, paths
7. Boot: from EBOOT.BIN to main
8. TLS
9. Exit, atexit, exitspawn
10. Guest memory map

## 1. NIDs

- A NID is the first 4 bytes of `SHA-1(name ‖ suffix)`, read **little-endian**. The suffix is the fixed 16 bytes
  `67 59 65 99 04 25 04 90 56 64 27 49 94 89 74 1A` (`*nid-suffix*`).
- For example, `(nid "sys_initialize_tls")` is `#x744680A2`.
- Functions (FNID) and variables (VNID) use the same hash. The hash of a C++ function uses its mangled name.
- A NID identifies a symbol **in one library**. The same NID can occur in two libraries. xspe indexes
  `(module, nid)`, and it refuses two functions with the same NID in one module.
- For some symbols, only the NID is available, because their names never became public. Register them with
  `(:nid #x...)` and a descriptive label. Write a comment that tells where the NID came from.
- Some late SDK libraries possibly use a different hash *(unverified)*. If the NID of a believed name does not agree
  with the import, do not force it. Register the NID that you see.
- Reserved module NIDs *(unverified)*: `module_start` `0xBC9A0086`, `module_stop` `0xAB779874`, `module_info`
  `0xD7F43016`.

## 2. Imports (libstub)

`sys_process_prx_param` (segment `0x60000002`, magic `0x1B434CEC`) gives `libstub_start`..`libstub_end`. This is an
array of import records (`ppu_prx_module_info`, 0x2C bytes). In xspe it is `define-guest-struct libstub` in
`src/sys/ps3/loader/elf.lisp`.

| Field | Type | |
|---|---|---|
| size | u8 | 0x2C |
| unk0 | u8 | |
| version | u16 | |
| attributes | u16 | |
| num-func / num-var / num-tlsvar | u16 each | |
| info-hash, info-tlshash | u8 each | |
| unk1 | u8[2] | |
| name | u32 | the EA of the library name string ("sysPrxForUser", "cellGcmSys", "sys_fs" and others) |
| fnids | u32 | the EA of `num-func` u32 FNIDs |
| fstubs | u32 | the EA of `num-func` u32 slots. Each slot gets the **address of the OPD of the function**. |
| vnids, vstubs | u32 | variable imports: the NIDs and the lists of references to patch |
| unk4, unk5 | u32 | TLS variable imports |

The call stub of the game loads the slot, then the entry and the TOC of the OPD. It saves r2 and does a `bctr`.

xspe binds an import in these steps:

1. `(hle-find-module name-ea len)` gives the module index.
2. `(hle-resolve module nid)` gives the function index, or `(hle-bind-unknown module nid)` gives one.
3. The loader writes `(hle-opd-address k)` to the slot.

The loader only logs variable and TLS variable imports (TODO). A game can read an imported variable, for example
the global struct of a library. For such a game, these imports need guest data and a relocation of each reference.

## 3. Exports (libent) and module info

- `libent_start`..`libent_end` holds the export records *(layout unverified)*. For the main executable, the range
  is in `sys_process_prx_param`. For a PRX, it is in the module info.
- An export record starts with: size u8 (0x1C), u8, version u16 and attributes u16.
- Then it has num-func, num-var and num-tlsvar (u16), info-hash and info-tlshash (u8), and 2 bytes.
- Then it has the u32 EAs of the name, of the NID table and of the address table. The address table holds the
  function OPDs, then the variable addresses.
- An entry with attribute `0x8000` and no name lists the module's own `module_start`, `module_stop` and
  `module_info`.
- A PRX also has a `module_info` record (name, version, TOC, libent and libstub ranges). It also has relocations
  (`PT_SCE_PPURELA`, segment type `0x700000A4` *(unverified)*).
- The load of a PRX is TODO in xspe.

## 4. Process parameters (segment `0x60000001`, magic `0x13BCC5F6`)

`sys_process_param` holds these fields: size, magic, version, `sdk_version`, `primary_prio` (s32, for example
1001), `primary_stacksize`, `malloc_pagesize` (64 KiB or 1 MiB) and `ppc_seg`. Newer SDKs add more fields, for
example the parameters of a crash dump.

The loader reads it into `*proc-sdk-version*`, `*proc-prio*`, `*proc-stack-size*` and `*proc-malloc-pagesize*`
(`src/sys/ps3/loader/elf.lisp`).

## 5. SELF containers

- The SCE header has `"SCE\0"`, the version, the **key revision** (u16) and the header type (1 = SELF). It also
  has the metadata offset, and the header and data lengths.
- An extended header has the offsets to these parts:
  - The app info: the auth id, the vendor id, the version and the **program type**. The program types are 1 LV0,
    2 LV1, 3 LV2, **4 APP**, 5 ISO module, 6 secure loader, **8 NPDRM**.
  - The ELF header, and the program and section headers.
  - The section info: the offset, the size, and a compressed and an encrypted flag for each segment.
  - The SCE version info and the control infos.
- Control info type 3 is the **NPD** header. It has the magic `"NPD\0"` and the license type (1 network, 2 local,
  3 free). It also has the app type, a content id of 48 bytes and digests.
- The metadata info (key and IV, 0x40 bytes) has **AES-256-CBC** encryption. The key is the ERK and RIV of the
  program type and key revision.
- NPDRM adds a first layer: **AES-128-CBC** with the klicensee. `NP_KLIC_KEY` decrypts the klicensee.
- Free content uses `NP_KLIC_FREE`. Licensed content uses the `.rap` file of the user, or a klicensee that the
  host derives from `act.dat` and the IDPS.
- A fixed procedure of AES and permutation changes a `.rap` file into the klicensee.
- The metadata header, the section headers and the section keys use **AES-128-CTR** with the metadata key and IV.
- Each section uses AES-128-CTR with its own key and IV. Then it is possibly **zlib** data.
- Debug SELFs (revision bit `0x8000`) have no encryption.
- In xspe: `src/sys/ps3/loader/self.lisp`, `keys.lisp`, `src/core/crypto/aes-modes.lisp` and `inflate.lisp`. The key tables
  are data from RPCS3's `key_vault`.
- The host interfaces supply the disc key (`host-disc-key`, `KIT_DISC_KEY`). They also supply the licenses
  (`host-npdrm-license`, `$KIT_RAP_DIR`, `KIT_KLICENSEE`).
- xspe does not check the section hashes (HMAC-SHA1) yet.

## 6. Discs, PARAM.SFO and paths

- The disc layout: `PS3_DISC.SFB`, `PS3_GAME/PARAM.SFO`, `PS3_GAME/USRDIR/EBOOT.BIN`, `PS3_GAME/LICDIR/LIC.DAT`.
- An encrypted disc image has plain and encrypted regions, in the order of the region table in sectors 0..1.
- An encrypted sector uses AES-128-CBC, with the disc key, and the sector number as the IV
  (`src/sys/ps3/loader/disc.lisp`, over `src/lib/iso.lisp`).
- A decrypted image keeps the table. Thus the loader examines the contents of `LIC.DAT` and `EBOOT.BIN` to find
  the type of the image.
- PARAM.SFO (PSF) is **little-endian**. It has the magic `"\0PSF"`, the version, the offsets of the key and data
  tables, and the entry count.
- Each entry has: the key offset (u16), the format (u16), the length, the maximum length and the data offset. The
  formats are `0x0004` utf8-special, `0x0204` utf8 and `0x0404` int32.
- The keys: `TITLE`, `TITLE_ID`, `CATEGORY`, `APP_VER`, `VERSION`, `PS3_SYSTEM_VER`, `ATTRIBUTE`, `BOOTABLE`,
  `PARENTAL_LEVEL`, `RESOLUTION`, `SOUND_FORMAT`.
- The categories: `DG` disc game, `HG` HDD game, `GD` game data, `SD` save data.
- `src/lib/psf.lisp` reads PARAM.SFO (`psf-entry`; `psf-entry-bounded` for a file that is not trusted) and writes it
  (`psf-build`; `sfo-build` in `src/sys/ps3/lv2/game.lisp` is the same macro).
- The mount points that games use:
  - `/dev_bdvd` (the disc, `/dev_bdvd/PS3_GAME/USRDIR/...`)
  - `/dev_hdd0/game/<TITLE_ID>/USRDIR` (installed data and patches)
  - `/dev_hdd0/home/00000001/savedata/<dir>`
  - `/dev_hdd1` (the system cache, through `cellSysCacheMount`)
  - `/app_home` (the directory of the host on dev kits, many games try it)
  - `/dev_usb000`.
- The cellFs of xspe keeps all paths below the root of the host (`--fs-root`).

## 7. Boot

This is what LV2 and liblv2 do. `ldr-boot` (`src/sys/ps3/loader/boot.lisp`) does the same with no liblv2.sprx:

1. Read `EBOOT.BIN` and decrypt the SELF to an ELF. From an ISO, the loader shows PARAM.SFO first.
2. Load the `PT_LOAD` segments, and set the remainder of memsz to zero.
3. Record `PT_TLS` (7) and the two parameter segments. Bind each import (section 2).
4. Make the primary PPU thread with a stack of `primary_stacksize`, from the HLE stack arena at `0xD0000000`. Put
   argv and envp at its top, and set **r1 to 0x70 below them**.
5. Run `sys_initialize_tls` on the PT_TLS segment (r13).
6. Set the registers as the table below shows.
7. The CRT of the game (`_start`) runs `.init` and the C++ constructors, and calls `main(argc, argv)`.

| Register | Value |
|---|---|
| r3, r4, r5, r6, r7 | argc, argv, envp, envc, the thread id |
| r8, r9, r10 | the TLS address, the file size and the memory size |
| r11, r12 | the entry OPD, the malloc page size |
| pc, r2 | from the entry OPD |
| LR | **the thunk of `sys_process_exit`** |

On hardware, the start code of liblv2 also runs the `module_start` of the PRX dependencies of the game. It also
calls `sys_initialize_tls` itself. With HLE libraries, no firmware module starts are necessary.

## 8. TLS

- `sys_initialize_tls(main_thread_id, tls_seg_addr, tls_seg_size, tls_mem_size)` (sysPrxForUser) records the TLS
  image.
- The block of each thread (xspe `prx4user.lisp`) has a system area of 0x30 bytes, then the file bytes of the
  image. Zeros fill the remainder, up to the memory size.
- **r13 points 0x7000 bytes after the start of the image.** This is the TLS bias of PowerPC.
- A thread that starts later gets a new block.
- `__tls_get_addr` is the slow path for dynamic TLS (TODO).

## 9. Exit, atexit, exitspawn

- `exit(status)` (libc in the game) runs the `atexit` handlers and the static destructors. Then it calls
  `sys_process_exit(status)` (sysPrxForUser).
- `sys_process_exit` runs the own exit handlers of the library and calls `_sys_process_exit` (syscall 22).
- A return from `main` gets to the same path. xspe also sets LR of the primary thread to the `sys_process_exit`
  thunk.
- Exit handlers for each thread: `sys_ppu_thread_register_atexit` and `sys_ppu_thread_unregister_atexit`
  (sysPrxForUser). They run when a thread exits.
- In `prx4user.lisp`, the entry of the thread returns to the `sys_ppu_thread_exit` thunk. That thunk tail-calls
  each handler, then frees the TLS.
- **exitspawn**: `sys_game_process_exitspawn` and `sys_game_process_exitspawn2` (sysPrxForUser) stop the process
  and start a different executable. They use `_sys_process_exit2` (26).
- Their arguments are a path, argv, envp, a data block, a priority and flags. Games with more than one EBOOT and
  launchers use them.
- `_sys_process_atexitspawn` and `_sys_process_at_Exitspawn` register hooks around it.
  `sys_prx_exitspawn_with_level` is also in sysPrxForUser. In xspe these three do nothing.
- A game that calls `cellSysutilCheckCallback` can get `CELL_SYSUTIL_REQUEST_EXITGAME` (0x0101). Then the game
  must clean up and exit in a few seconds.

## 10. Guest memory map

| Range | Use |
|---|---|
| `0x00010000`.. | the segments of the executable (text at `0x10000`, data after it) |
| `0x20000000`.. | PRX modules on hardware *(unverified)* |
| `0x2DF00000` / `0x2DF80000` | xspe HLE thunks / OPDs (8 bytes for each function) |
| `0x2E000000` (16 MiB) | xspe HLE objects (the TLS area, the GCM context and others) |
| `0x30000000` (213 MiB) | user memory (`sys_memory_allocate`, heaps) |
| `0x40000000`..`0xBFFFFFFF` | `sys_mmapper` reservations *(unverified bounds)* |
| `0x60000000`..`0x7FFFFFFF` | xspe loader staging (`stage-base`, `src/lib/util.lisp`). It holds the files that the loader reads and decrypts. The PS3 process never sees it. |
| (staging, caution) | The staging is in the mmapper range. Examine it again when you implement `sys_mmapper_*`. |
| `0xC0000000` | RSX local memory (a window of 256 MiB, 249 MiB usable) |
| `0xD0000000` | PPU thread stacks |
| `0xE0000000` | raw SPU MMIO *(unverified)* |
| `0xF0000000` | SPU thread local stores and SPU mappings *(unverified)* |

Effective addresses are 32-bit. The unix resolute maps all 4 GiB at the start. The Lisp only decides which
addresses go to the guest.
