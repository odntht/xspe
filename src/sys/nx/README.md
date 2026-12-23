<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/sys/nx: the Nintendo Switch

`XSPE_MACHINE=nx`. Packages `SYS.NX` (the machine) and `SYS.NX.MAIN` (the
binary's entry), on Horizon's shared area (`OS.HORIZON`,
src/os/horizon/README.md), which the build loads first
(`XSPE_MACHINE_BASE`).

Guests: `a64` (the CPU, src/isa/a64; in mle and hle recompiled onto x86-64,
docs/rec.md "A64", and interpreted with `-DXSPE_MACHINE_INTERP=ON` or `--interp`),
`nvmme` model `mme` (the 3D macro unit, src/isa/nvmme), and `sm53` (the GPU's channels,
engines, address space and SM53 shaders; src/isa/sm53).

The modes (`XSPE_MODE`, docs/design.md "HLE, MLE and LLE"):

| Mode | What runs | Areas |
|---|---|---|
| `lle` | the console's own software on the modelled T210: Hekate, Atmosphère's fusee, then (with the CCPLEX) Exosphère, Horizon's kernel and its system modules | the `devices` and `boot-direct` switches: src/dev, sys/nx/soc, sys/nx/bpmp |
| `mle` | a program (a game or homebrew) on Horizon's kernel and SwIPC services as xspe answers them, as a traditional emulator | the `services` switch: src/os/horizon/kernel (IPC, the services, the file system inside it) |
| `hle` (the default) | as mle, with the nn hooks of the game's SDK functions (src/os/horizon/nn: nn::os, the allocators, the C library), commercial games only | the `services` and `hle` switches: src/os/horizon/nn after the kernel |

In mle and hle the binary takes an NRO, a game's NSP or XCI, or an ExeFS
folder and loads it in the wide space (the program relocates itself, as on
the console: an NRO in its crt0, an ExeFS in its rtld); the step that boots
the kernel resets the kernel, IPC and the services, launches the file system
(the temporary storage emptied, the RomFS: the dump's, else the game
folder's, the parent of the ExeFS folder) and runs the main thread on the
kernel.

A dump (an NSP or an XCI, a decrypted DNSP or DXCI too) is read in place,
never extracted (src/os/horizon/loader/dump.lisp): its program's NCA is
decrypted as it is read, the ExeFS's files into the staging area, the
RomFS's bytes as fsp-srv reads them, with the user's keys (`--keys`,
`--title-keys`; by default prod.keys and title.keys where ScarletNX reads
them, its data folder, then `~/.switch`), read where they are and never
said. An update's NSP or XCI (`--update`, or one in the dump itself) is
laid over the game: its ExeFS is the program's, its RomFS reads the game's
through its tables.

    build-nx/kit.nx.a57.hle --headless game.nsp
    build-nx/kit.nx.a57.hle --headless --keys prod.keys --update update.nsp game.xci

A program's address space is the console's 39 bits (512 GiB) where the host
gives them. A host that cannot, or an Android build, gets 37 bits, and the
kit says so (`XSPE_GUEST_SPACE_BITS`, cmake/guestspace.cmake;
docs/android.md, "A console with 512 GiB of addresses").

With `-DXSPE_SERVICES=OFF`
(no kernel, no hardware) the main thread runs in the A64 interpreter until
its first SVC, where it stops; the recompiler runs the kernel's threads, so
that build needs `-DXSPE_MACHINE_INTERP=ON` too (without it the build is
refused, with that reason). A build with the kernel refuses to save or
load a state: it would not hold the kernel's part of the machine yet. An lle
build refuses too, for the board's part.

## The lle mode: the T210 and the board

`-DXSPE_MODE=lle` (the `devices` and `boot-direct` switches): no Horizon
program, but the hardware a payload such as Hekate's drives, with no boot
ROM run (the T210's boot ROM is not described: the payload starts as its
RCM leaves one). `SYS.NX.SOC` (soc/soc.lisp) is the T210 as a bus: IRAM and DRAM
in the wide space at their physical addresses, the devices of src/dev in
their windows (Tegra's blocks, src/dev/soc/tegra: I2C1-6, SPI1-4, GPIO, MC and EMC,
SDMMC1-4, DC, DSI, SE, TSEC; TMR, the RTC, CAR, APB_MISC, PMC, PINMUX and
FUSE as baseline devices with what their drivers wait for), and the board
around them (the SD card in SDMMC1 with its detect pin PZ1, the charger,
fuel gauge and temperature sensor on I2C1, the PMIC, its RTC and the CPU
and GPU regulators on I2C5, the LSM6DS3H six-axis sensor on SPI4's chip
select 0, src/dev/bus/spi). The binary takes a payload and `--sd FILE`
(the card's backing image: a raw disk image or an Android sparse image,
`img2simg`, so a large card needs no large file): soc/boot.lisp places the payload in IRAM at
4001_0000h, as RCM does, with the SoC at reset.

The BPMP (sys/nx/bpmp) runs the payload: an ARM7TDMI (src/isa/a32, the
model arm7tdmi, with the a32-bus switch) whose every access goes through the
soc's bus, the machine's time following its instructions; a frame of the
run is the display's, and the DC's window A goes to the presenter. A device
page with no block described holds what is written to it, named once with
`--log 1`. Hekate 6.5.5's payload brings up the clocks, DRAM's controllers,
the PMIC over I2C, the display (DSI, the panel's id, the DC) and the SD card
(SDMMC1, FAT32 through its MBR), and shows its console; with an SD card
without its `bootloader` folder it says the LP0 and Minerva libraries are
missing; with Hekate's release on the card it trains DRAM (Minerva), shows
its splash, writes its blocks (the overlay) and goes on into DRAM, where it
polls the UART (7000_6000h). The picture turns as the
console's panel is mounted (720 x 1280 on its side): 1280 x 720. A jump
from code to the low page and a stack fallen below IRAM are said once,
with the registers.

Atmosphère 1.12.2's fusee, from Hekate (`hekate_ipl.ini`: `autoboot=1`,
`bootwait=0`, an entry with `payload=bootloader/payloads/fusee.bin`) or
run directly, with the release on the card and `--keys`: it brings up
the PMIC, DRAM (its memory training), the display (its framebuffer at
C040_0000h), mounts the card, reads `atmosphere/package3`, runs the
TSEC's keygen (the HLE answer above) and derives its keys, its master
key test vector passing. Without an emuMMC it stops at the eMMC (SDMMC4
has no card), its fatal screen saying so. With the synthetic emuMMC of
tools/emummc on the card (docs/run.md, "A synthetic emuMMC": made from a
firmware's NCAs, 23.0.0's tried) it reads emummc.ini, package1 from
BOOT0 (the firmware's version), the BootConfig and package2 from
BCPKG2-1, decrypts package2, loads Stratosphère and configures Exosphère,
its splash on the screen; it powers the CCPLEX on (the PMC's partitions,
the flow controller's RAM repair), sets the reset vector and takes core 0
out of reset at Exosphère's start, 4003_0000h (said with --log 1).

The CCPLEX (sys/nx/ccplex) runs there: four Cortex-A57s of src/isa/a64's
a57 model, beside the BPMP, an instruction of each running core for each
of the BPMP's, on the same bus (the GIC-400, src/dev/irq/gic, with their
timers on its PPIs; the flow controller, SB, SysCtr0 as their counter).
Exosphère's loader stub asks for a warm reset (RMR_EL3) and starts again;
the secure monitor says `OHAYO` on UART A (said as `nx uart:` lines: UART
A, B, C and E are consoles with nothing on their far end; UART-D, at
interrupt 90, has the Bluetooth controller, a BCM4356A3 of src/dev/net/bt,
behind it, held in reset while PH4 is low), makes the SE's secure reference
key, checks its sticky bits, releases cores 1 to 3 and enters Horizon's
kernel at EL1; it starts the system modules at EL0 (SVCs from EL0 are
seen; `--log 2` says each SVC, SMC, IPC request and abort from EL0, and
each SD-MMC command). With `--emmc @SECTOR` the eMMC in SDMMC4 is the
emuMMC that tools/emummc puts on the SD card (src/dev/storage/sdcard: the card
speaking MMC, its BOOT0, BOOT1 and user area a window of the card's
image): FS brings it up and mounts SYSTEM. The MC's SMMU translates the
SD-MMC controllers' and the SE's DMA addresses with the tables Horizon's
kernel makes (src/dev/soc/tegra/mc.lisp); the SE's addresses below DRAM (the
secure monitor's IRAM and TZRAM) are not translated, a model's choice.
Key slot 14 holds the SBK from `--keys`' `secure_boot_key`, zeros
without one: the console is then one of its own, whose device and BIS
keys differ from the keys file's, and tools/emummc encrypts SYSTEM and
USER with the BIS key it derives the same way. ncm builds the content
meta database from SYSTEM's NCAs, and boot (Atmosphère's) reads
SystemVersion through FS. Boot's I2C driver waits for the controllers'
interrupts (src/dev/soc/tegra/i2c.lisp: INTERRUPT_STATUS and _MASK, the
FIFOs' DATA_REQ levels, a long read streamed through the RX FIFO; the
lines on the GIC's SPIs 38, 84, 92, 120, 53 and 63); boot checks the USB
clocks that the boot ROM leaves in CAR (PLLU and UTMIP) and reboots to
the payload when they differ. Boot shows its splash: the DC reads its
window through the MC's SMMU (the DC's client, MC_SMMU_DC_ASID): as
the hardware does, each fetch of a pixel is translated (TDC-FETCH).
The cheap form, one translation for each 4 KiB page, is the
transpiler's: the translation is DEFINE-PAGED (src/dev/soc/tegra/mc.lisp),
so a loop of fetches that stores nothing translates each page once
(docs/ctil.md, "Calls once for each page"). Measured to frame 1900
(fbsd-srv, two runs each, the same picture hash E2E2D1F2): 132.8 and
133.1 s of user time with it, 130.3 and 132.1 s without; the wall
times (137.0, 158.8 s with; 160.4, 139.9 s without) vary more than
that. No gain is measured on this run: the translation is a small
part of it, and the earlier 136.9 s against 128.7 s (one run each) were
noise. Boot's splash shows at frame 1900. Boot then waits for
5 frames on host1x's sync point 9, which the DC increments at each
frame (src/dev/soc/tegra/host1x.lisp: only the sync points of host1x), and
tells pm that boot is done. pm launches boot2's system modules. pcv
(the module that registers pcv, clkrst, rgltr, rtc and bpc) sets its
clocks through CAR's CLK_ENB_x_SET registers and reads them back, then
moves the CPU's clock to the DFLL (src/dev/soc/tegra/dfll.lisp: the
loop's samples, 32 x DIV cycles of the 51 MHz reference, 80 us for
pcv's DIV; the closed loop locked in one sample; the monitor's NEW
flag, which pcv polls; the I2C status; no voltage sent).
pcv then puts PLLX in IDDQ and reads PLLX_HW_CTRL_CFG (CAR 548h): its
reset value, SWCTL set ([T210TRM] 5.2.207; the CPU clock's registers in
CAR start at their reset values, src/sys/nx/soc). pcv goes on: it sets
EMC's clock and polls the MC's CLIENT_HOTRESET_STATUS registers (204h,
974h), which read FLUSH_DONE (src/dev/soc/tegra/mc.lisp, [T210TRM]
18.11.1.57). Boot stops later: FS sets the SD card up again through
pcv (clkrst 25 MHz; rgltr 3.3 V, then 1.8 V for the card's signals) and
the pad calibration of SDMMC1; then the process that serves gpio and
pinmux gets 0x000FA602 from FS (FS 2003, in SdCardAccessFailed,
2000-2499 [AMS]) and aborts. Atmosphère copies its report to IRAM (spl)
and asks Exosphère for a reboot to its fatal payload; the reboot is not
described, and the BPMP stops on an undefined instruction. The cause of
2003 is not found yet. With
`--log 2` each I2C transfer is said (`i2c:` lines) and each SPI command
(`spi:` lines), with `--log 3` each
device access of a core at EL0. The end of a
run says each core's pc, EL,
wait, instructions and ELR/ESR at EL3 and EL1. The fuses read as
an Icosa in production (RESERVED_ODM4 204h).

    build-nxlle/kit.nx.a57.lle --headless --shot --deterministic --frames 600 hekate.bin --sd ams.img --keys prod.keys
    build-nxlle/tools/emummc/emummc --fw FIRMWARE --keys prod.keys --sd ams.img -o sd.simg
    build-nxlle/kit.nx.a57.lle --headless --shot --deterministic --frames 1500 hekate.bin --sd sd.simg --emmc @0x200000 --keys prod.keys

    build-nxlle/kit.nx.a57.lle --headless --shot --deterministic --frames 180 hekate.bin --sd sd.img

The TSEC's Falcon is not described (its ISA, and the
signed firmware it runs): STARTCPU halts it at once. **Open issue: the
TSEC as HLE.** For now, with `--keys FILE` (a keys file, `name = hex`, as
Lockpick_RCM writes one; it stays outside the tree) holding `tsec_key`
and a `tsec_root_key_0N`, STARTCPU is answered as a keygen firmware
succeeds: MAILBOX1 B0B0B0B0h, the Falcon halted, and the SE's key slots
12 and 13 holding the two keys ([AMS]). The firmware is not run or
checked. Whether the TSEC stays HLE, or its Falcon is described and its
firmware run, is not decided. The XUSB host's Falcon is HLE in the same way
(src/dev/soc/tegra/xusb.lisp): usb loads its firmware into the L2IMEM and starts
it; the start is answered as the firmware comes up (the xHCI's USBSTS drops
CNR, its capability registers set), and its mailbox is not answered yet. The SE does AES (ECB,
CBC, OFB, CTR, key slots), SHA-256 and a random source of its own; RSA, the
SRK and the context save are refused. SD writes go to an overlay in the
wide space (sparse: memory only for the blocks written), for the run:
the backing image is never written. The devices are tested without a CPU
(tests/dev/soc/tegra), driven as Hekate's drivers drive them.

## Plan

The port of ScarletNX's HLE (its kernel and SwIPC services are mle's here;
its nn hooks hle's), in the order of the port plan: the kernel
(threads on the thread machinery and their sync are in
src/os/horizon/kernel, which the binary runs; handles of other
objects, memory SVCs, TLS) on the
SVC table that the build generates from ScarletNX's `hos.svc`; IPC and the
first services (src/os/horizon/ipc: HIPC, CMIF, domains; src/os/horizon/service: sm, set and
fsp-srv, run by the binary); the file system; hid, time, am, acc; the nn hooks; nvdrv
and GPFIFO; the Maxwell ISA; SM53 to SPIR-V; vi, present and NVN.

## The command line

`kit [options] IMAGE`. The options and settings of every machine, what the
command line refuses and what a run says first are in
[docs/run.md](../../../docs/run.md#options-of-every-machine). This page has
the machine's own.

<!-- modes -->
Modes: `hle`, `mle`, `lle` (the first is the default; `-DXSPE_MODE`).

In `hle` and `mle` a build takes `--keys`, `--title-keys` and `--update`, for a dump, and `--ldn-addr`; `--sd`,
`--emmc` and an `lle` `--keys` are an `lle` build's.

<!-- options -->
| Option | Default | |
|---|---|---|
| `--keys FILE` | hle, mle: ScarletNX's prod.keys; lle: none | a keys file (`name = hex`, as Lockpick_RCM writes prod.keys), read in place. In `hle` and `mle`: the keys of a dump's NCAs (`header_key`, `key_area_key_*`, `titlekek_*`, or the master keys and sources they are made from); without it, prod.keys in ScarletNX's data folder (`$XDG_DATA_HOME/scarletnx`, else `~/.local/share/scarletnx`), else in `~/.switch`. In `lle`: with `tsec_key` and `tsec_root_key_0N` the TSEC answers its keygen firmware as HLE; `secure_boot_key` is the SBK in key slot 14 (zeros without it: a console of its own) |
| `--title-keys FILE` | title.keys found as prod.keys is | only in `hle` and `mle`: lines `<rights ID> = <title key>`, for an NCA whose ticket the dump lacks |
| `--update FILE` | the update the dump holds, if any | only in `hle` and `mle`: an update's NSP or XCI, laid over IMAGE's game |
| `--mod DIR` | none | only in `hle` and `mle`: a mod folder (`exefs/`, `romfs/`) laid over the game's ExeFS and RomFS; given again, the later one wins |
| `--mods-dir DIR` | none | only in `hle` and `mle`: a folder of mod folders, applied in sorted order |
| `--save DIR` | `/nx/save` | only in `hle` and `mle`: the root folder of the save data |
| `--sd FILE` | no card | only in an `lle` build: the SD card's backing image, raw or Android sparse (`img2simg`), in SDMMC1's slot; what the guest writes lasts for the run |
| `--emmc FILE\|@SECTOR` | no eMMC | only in an `lle` build: the eMMC in SDMMC4; a file laid out as an emuMMC (BOOT0, BOOT1, the user area; its writes refused), or `@SECTOR` (decimal, or hex after `0x`): the SD card's image from that sector, its writes the card's |
| `--bootrom FILE` | none | only in an `lle` build: the T210's internal boot ROM (up to 96 KiB), mapped at 0010_0000h and at the vectors' alias 0; the BPMP starts there |
| `--fuse FILE` | none | only in an `lle` build: a T210 fuse dump (a raw image of 1024 bytes, or lines `name = hex`), loaded at the cold boot |
| `--watch VA` | 0: none | only in an `lle` build: each CPU write to the 64 bytes from virtual address VA, any process's, said with its pc (with `--log 1`) |
| `--watch-pa PA` | 0: none | only in an `lle` build: each CPU write to the 64 bytes from physical address PA, at any EL, said |
| `--hook-verify` | off | only in an `hle` build: each call of a hook that says what it may touch (`:effects`: the C library's) runs the program's own code too, and the two are compared (src/os/horizon/nn/README.md, "The judge"). The threads run on the deterministic scheduler. The end of the run says how many calls agreed |
| `--ldn-addr WHERE` | iface | only in an `hle` or `mle` build: the address of local play (ldn) on `--net lan` and `host`: `iface`, the host's interface's (127.0.0.N when it has none); `loop`, 127.0.0.N with the first N that no other console on this host has, for several consoles on one host (`src/os/horizon/service/ldnlan.lisp`) |

