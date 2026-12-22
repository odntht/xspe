# src/sys/ps3/lv2 - the HLE firmware

LV2 syscalls and the PRX libraries (sysPrxForUser, cellSysutil, sys_fs, ...)
written in Lisp. No firmware files are used: the font files of the firmware's
flash open as open stand-ins (`flash.lisp`). Function bodies are runtime
code (static subset, `docs/lisp.md`); the tables, NIDs and dispatchers are
built at compile time.

Package `SYS.PS3.LV2` (uses `CORE`, `ISA.PPC`, `ISA.RSX`, names `ISA.SPU`'s exports; imports SHA-1 and
the guest structs from `LIB`, src/core/crypto/sha1.lisp and gstruct.lisp, and
exports the latter again). `plat.lisp` is the PS3 machine's glue (RSX,
vblank, audio, handlers on the scheduler's clock); the machine's other glue
is `src/sys/ps3/present.lisp` (the RSX's events to the presenter).

| File | Contents |
|---|---|
| `nid.lisp` | `compute-nid`, `(nid "name")`, the module/function/syscall tables |
| `abi.lisp` | calling convention, `defhle`, `deflv2` (a call that [src/os/lv2](../../../os/lv2/README.md) declares takes its number, arguments and result from there), `-todo` forms, import binding, guest memory helpers (guest structs: `src/lib/gstruct.lisp`) |
| `error.lisp` | `CELL_E*` codes, `*hle-unimplemented-result*` |
| `hosts.lisp` | the `defhost`s (log, tty, time, exit, pad, files) with deterministic references |
| `alloc.lisp` | guest memory arenas (user memory, HLE objects, stacks) |
| `lv2.lisp` | syscalls: process, tty, timebase frequency, memory |
| `thread.lisp` | LV2's part of the PPU thread table (the thread machinery's, src/core/sched, has the rest), the wake result in r3, the thread syscalls |
| `sync.lisp` | the LV2 object table; lwmutex, lwcond, mutex, cond, semaphore, rwlock, event flag |
| `event.lisp` | event queues and ports |
| `timer.lisp` | current time, `sys_timer_usleep`/`sleep`, timers |
| `mmapper.lisp` | the mmapper: address areas, memory objects mapped into them (syscalls and sysPrxForUser's wrappers) |
| `pgfault.lisp` | page faults (`sys_mmapper_enable_page_fault_notification`, 327): a PPU thread at an address of a watched area where nothing is mapped waits in the host's fault handler, its event in the queue, until `sys_ppu_thread_recover_page_fault` (57); `sys_ppu_thread_get_page_fault_context` (58) gives its registers. No access pays for it: the pages lose their rights (core's `host-mem-guard`). On the deterministic scheduler the other threads take their turns inside the access, one waiting thread at a time |
| `prx4user.lisp` | sysPrxForUser: TLS, lwmutex, lwcond, spinlocks, threads, atexit, once, exit(spawn), libc bits |
| `timeline.lisp` | the kit's `--flip-log`: a line per flip, its times and the RSX's counts |
| `linelog.lisp` | the kit's `--line-log`: the last 64 stores into each reservation line and signals to each SPU thread, and each SPU's last getllar, printed by the watchdog's dump |
| `watch.lisp` | the kit's `--watch`: each write to a few bytes of guest memory, its writer and pc |
| `sched.lisp` | LV2's policy for the thread machinery (src/core/sched): the pick, the timeouts, the calls, the SPUs; `sched-run`; `os-code-gone`, code that went (PRX unload or patched relocations), which the recompiler defines again to drop its blocks; the watchdog's dump (each thread's state and wait, an lwmutex or lwcond with its struct's guest address) |
| `sysutil.lisp` | cellSysutil callbacks + system params, cellSysmodule |
| `vidout.lisp`, `pad.lisp`, `gcmsys.lisp`, `fs.lisp` | cellVideoOut, cellPad (sys_io), cellGcmSys, cellFs (sys_fs) |
| `kbmouse.lisp` | cellKb and cellMouse (sys_io): no keyboard or mouse connected (a keyboard's configuration is CELL_KB_ERROR_NO_DEVICE) |
| `rtc.lisp` | cellRtc: the current clock, ticks and dates, time_t, weekdays |
| `net.lisp` | sys_net (libnet) and cellNetCtl: no network, the state Disconnected (cellNetCtlGetInfo: a made-up ethernet address, every other piece not connected); libnet's BSD calls on the network state (src/lib/net.lisp, loop by default), inet_addr, inet_pton and gethostbyname through its resolver (src/lib/netdns.lisp) |
| `nodevice.lisp` | cellCamera, libgem and cellMic with no camera, motion controller or microphone plugged in |
| `np.lisp` | sceNp, sceNp2 (Init and Term, sceNp under it) and sceNpCommerce2: signed out of PSN (SCE_NP_MANAGER_STATUS_OFFLINE) |
| `spu.lisp` | the SPU pool: SPU contexts (src/isa/spu, interpreted) the libraries and the SPU thread groups start, run by the scheduler beside the PPU threads |
| `flash.lisp` | the firmware's flash: with a firmware dump (`--flash`, by default `FS-ROOT/dev_flash`), `/dev_flash` is a read-only mount whose fonts win over the stand-ins; and the firmware's fonts, `/dev_flash/data/font/SCE-PS3-*.TTF`, for a program that reads them as files: each of the 17 font files opens read-only as the open font of its script ([NOTOFONTS]: Noto Sans for `-LATIN` and `-LATIN2`, Noto Sans JP for `-JPN`, Noto Sans SC for `-CGB`, Noto Sans KR for `-KOR`), one regular face for every family and weight; the build fetches the four files (cmake/ps3.cmake), and one it could not fetch has its fonts refused by name. A descriptor holds no host file (each read opens and closes it), so a save state keeps it |
| `codec.lisp` | the firmware's flashMP3.pic: an SPU ELF of ours whose entry stops into the HLE, which decodes the MP3 frame through the media layer (src/lib/media.lisp) into the caller's PCM area |
| `spurs.lisp` | cellSpurs: instances, tasksets, each task on an SPU of the pool, the taskset's system calls, signals, SPU events to LV2 queues, the PPU's side of LF queues (ANY2ANY and version 1) and SPURS queues, event flags a PPU thread waits on |
| `spurswkl.lisp` | cellSpurs workloads: the workload table in the game's CellSpurs (a taskset and a job chain take their ids there), and a workload with the game's own policy module (`_cellSpursWorkloadAttributeInitialize`, `cellSpursWorkloadAttributeSetName`, `cellSpursAddWorkloadWithAttribute`, `cellSpursReadyCountStore`, `cellSpursRequestIdleSpu`, `cellSpursSetPriorities`, `cellSpursGetWorkloadFlag`, `_cellSpursWorkloadFlagReceiver`, `cellSpursGetInfo`, `cellSpursGetWorkloadInfo`, `cellSpursSetExceptionEventHandler`, `cellSpursShutdownWorkload`, `cellSpursWaitForWorkloadShutdown`, `cellSpursRemoveWorkload`): the HLE is the kernel of each SPU of the instance, on an SPU of the pool it keeps, selects the workload by the kernel's weights, enters the policy module at LS 0xA00 and answers its poll and its exit. Not modelled: the second version's 32 workloads, the trace, the handler threads and the SPU thread group's ids, the shutdown completion hook and the exception handler (kept, never called), `cellSpursAddWorkload`, `cellSpursReadyCountSwap/CompareAndSwap/Add`, `cellSpursSendWorkloadSignal`, `cellSpursSetMaxContention`, `cellSpursWakeUp` |
| `spursjob.lisp` | cellSpurs job chains: the job manager's commands, guards, each job on an SPU of the pool |
| `csync.lisp` | cellSync (libsync): the mutex, a ticket lock in one word of the game's memory, each change a compare-and-swap in the line's stripe; a lock that must wait makes its call again |
| `prx.lisp` | PRX modules a game loads: `_sys_prx_load_module` (480), a list of them (`_sys_prx_load_module_list`, 465) and `_sys_prx_start_module` (481), sysPrxForUser's `sys_prx_load_module` and `sys_prx_start_module` (module_start through a tail call), the module table and the PRX arena's place, the linker of a started module's exports into the import stubs of the executable and of the other modules; the image itself is the loader's (`src/sys/ps3/loader/prx.lisp`); in mle, liblv2.sprx for the boot and the firmware's modules the host answers ("The firmware's libraries") |
| `sputhr.lisp` | SPU thread groups: create, initialize, start, terminate, join, destroy, the thread's exit status, cooperative victim masks, the group's RUN and SYSTEM_MODULE connections (no system takeover) and the threads' SPU ports to event queues; each thread on an SPU of the pool, a group started when there is one for each of its threads; what the SPU asks (send and throw events, event flag bits, yield, thread and group exit); what the PPU sends a thread (a word for its inbound mailbox, a signal notification value, overwritten or or'd as `sys_spu_thread_set_spu_cfg` says); sysPrxForUser's `sys_spu_image_import` (DIRECT, and PROTECT: a kernel image, LV2's copy of the ELF, with `_sys_spu_image_import`, `_close`, `_get_information` and `_get_segments`), `sys_spu_image_close`, `sys_spu_elf_get_information` and `_segments` |
| `dispatch.lisp` | generated `hle-call`, `hle-call-index`, `hle-resolve`, `hle-find-module`, `lv2-syscall`; `hle-reset`. Loads last. |

## The firmware's libraries (mle)

An mle build (`-DXSPE_MODE=mle`) runs the firmware's own libraries, from a
dump's `/dev_flash/sys/external` (`--flash`), as the console does: the boot
loads `liblv2.sprx` and the process enters through its start
(`src/sys/ps3/loader/boot.lisp`), and liblv2 loads the other modules
through `_sys_prx_load_module` (480) and `_sys_prx_start_module` (481),
`libsysmodule.sprx` and through it the libraries a game asks for. A started
module's exports take every import slot that names them, the HLE's binding
included: the firmware's function wins. LV2's syscalls are xspe's in both
modes. A module of the flash that the console's system software or
hardware answers stays xspe's: `_sys_prx_load_module` of its file gives a
module with nothing in it and no module_start, so the HLE keeps answering
the imports of its libraries. Those are (`*prx-host-modules*` and
`*prx-host-prefixes*` in `prx.lisp`):

| Files | What the host answers |
|---|---|
| `libsysutil*.sprx` | the system software's services: the video out and its configuration, callbacks, dialogs, save and game data, trophies, NP (the system software that answers them is not run) |
| `libgcm_sys.sprx` | the RSX's driver: the RSX is answered at cellGcmSys (`gcmsys.lisp`) |
| `libaudio.sprx` | the audio out (`audio.lisp`) |
| `libio.sprx` | the pads, keyboard and mouse (`pad.lisp`, `kbmouse.lisp`) |
| `libfs.sprx` | the files (`fs.lisp`, `fsdir.lisp`) |
| `libnet.sprx`, `libnetctl.sprx` | the network (`net.lisp`) |
| `libcamera.sprx`, `libgem.sprx`, `libmic.sprx` | the camera, the motion controller, the microphone |

These follow xspe #535: the build's mode decides (one mode for every
library), the firmware's export wins over the HLE's function, and the host
keeps only the libraries above. An mle build needs the dump: without
`liblv2.sprx` it does not boot, and says so; with a dump, `liblv2.sprx`,
`libsysmodule.sprx` and all firmware PRX modules load, link exported
functions and variables, start, stop and unload with zero unknown syscalls
(verified on Amberlith PS3 1.32.0: 60/60 PS3 suite cases pass, 0 todo
calls, 0 unknown calls). An hle build loads only what a game asks for, and
its `cellSysmodule` tracks loaded module IDs (`CELL_SYSMODULE_LOADED` vs
`CELL_SYSMODULE_ERROR_UNLOADED`).

## ABI

64-bit PowerPC ELF, as the PS3 uses it: integer/pointer arguments in r3..r10,
then the parameter save area at r1 + 48 + 8i; float arguments in f1..f13,
counted separately; result in r3 (an s32 error code sign-extended) or f1;
return through LR; r2 TOC, r13 TLS. A function pointer is an OPD
`{entry, toc}`.

## Adding a function

```lisp
(defhle "sysPrxForUser" "sys_lwmutex_trylock" ((lwmutex u32))
  (lwmutex-take cpu lwmutex))            ; returns s32 by default

(defhle "sysPrxForUser" "sys_time_get_system_time" ()
  (:returns u64)                         ; s32 u32 s64 u64 f32 f64 void
  (host-time-usec 0))

(deflv2 403 "sys_tty_write" ((ch s32) (buf u32) (len u32) (pwritelen u32))
  ...)

(defhle-todo "cellGcmSys" "cellGcmSetFlipMode")  ; known, no body yet
;; an entry (nid "label") registers a NID whose name is unknown
(deflv2-todo (402 "sys_tty_read"))
```

The NID comes from the name; `(:nid #x...)` only for a function whose name
is unknown. `cpu` is the `ppu` struct; `(return-from hle v)` returns early.
Call another body with `(call-hle "mod" "name" cpu args...)` /
`(call-lv2 "name" cpu args...)`. Guest structs:
`(define-guest-struct name (:pack 4) (field type [count]) ...)` with
`guest-ref`, `guest-set`, `guest-offset`, `guest-sizeof`. Add the file to
`files.cmake` (before `dispatch.lisp`) and a check to `tests/sys/ps3/lv2/`.

`(:lock :weak)` among a `defhle`'s options: the function, on the console,
does not enter the kernel when nothing contends, so here its one body runs
without the machine lock on host threads (an hle build; src/core/sched/README.md,
"Calls without the machine lock"). Before a `(strongly (machine) ...)` it
may read guest memory, change it by compare-and-swap, write fields that a
compare-and-swap made its thread's own, and use the thread's own registers;
the thread is `(ppu-thread-self-id)`, never `*thr-current*`; it never asks
to be called again (`hle-retry`). What needs the kernel (the object table,
a wait, a wake) goes inside the `strongly`, which checks again what was
read before it. ctil refuses the build otherwise. `sys_lwmutex_lock`,
`_trylock`, `_unlock`, `sys_ppu_thread_get_id`, `sys_time_get_system_time`,
`sys_process_is_stack`, `sys_spinlock_initialize`, `_trylock`, `_lock`,
`_unlock`, `sys_ppu_thread_once`, `_sys_memset`, `_sys_memcpy`, and
`_sys_strlen` are such functions; a `deflv2` refuses the option: a syscall is
the kernel.

## Binding imports

Function index k (definition order) has a thunk at `*hle-thunk-base*` + 8k
(the trap word `0x04000000 | k`, primary opcode 1, then `blr`) and an OPD at
`*hle-opd-base*` + 8k. `(hle-install-thunks)` writes them. The loader, for
each import stub (library name + FNID): `(hle-find-module name-ea len)`,
`(hle-resolve module nid)`, then stores `(hle-opd-address k)` in the stub's
slot; an unknown NID gets `(hle-bind-unknown module nid)`, which logs it
when called. The PPU executor runs `(hle-call-index cpu k)` on the trap word
(`hle-trap-index`); the function returns by NPC = LR. `sc` runs
`(lv2-syscall cpu)`.

Unknown NIDs and TODO functions log through `host-hle-log` and return
`*hle-unimplemented-result*` (CELL_OK by default); unknown syscalls return
CELL_ENOSYS.

## Threads and the scheduler

The threads, the clock, blocking and waking and the run loop are the
thread machinery's (src/core/sched/README.md), which Horizon's kernel uses too;
LV2 gives it its policy through the machinery's hooks (`sched.lisp`). Every
PPU thread is a slot of the machinery's thread table: thread id
0x01000000 + slot, slot 0 the main thread. The machinery keeps its state
(free, created, ready, waiting, zombie), priority and the wait record of a
blocked thread; LV2 keeps beside it, as parallel arrays (`thread.lisp`),
the thread's `ppu` struct (`*thr-cpu*`, an array of 64 embedded structs),
entry OPD, arguments, stack, r13, join state and exit value. LV2 objects (`sync.lisp`)
share one table of 8192 (a full table answers CELL_EAGAIN, said once): kind, protocol, attribute and six words the kind names
with accessor macros; an id is `(tag << 24) | (slot + 1)` with LV2's tags
(0x85 mutex, 0x86 cond, 0x88 rwlock, 0x8D event queue, 0x0E event port,
0x95 lwmutex, 0x96 semaphore, 0x97 lwcond, 0x98 event flag, 0x11 timer).

**Blocking.** A body running in `*thr-current*` that must wait calls
`(sched-block slot kind obj timeout)` (and fills WARG0..2, its context)
and returns anything; the wrapper stores that in r3 and the call
completes, so the thread resumes after it. Whoever ends the wait calls
`(sched-wake slot result)`, which writes the real result to that thread's
r3 (an event receive also fills r4..r7) and makes it ready. Waiters are not
queued: waking scans the table for threads waiting on (kind, object) and
takes the first in protocol order (FIFO: blocking order; priority: lowest
LV2 priority number, then blocking order). Mutexes and lwmutexes are
handed over: unlocking with waiters makes the first one the owner, with
the lock count it asked for. A condition waiter that is signalled (or
times out) is requeued on its mutex without a deadline and gets its count
back with it. Priority inheritance is not modelled.

**Scheduling** (`sched.lisp` on src/core/sched/run.lisp). `(sched-run boot max)` runs the process for
at most MAX instructions in all; `*sched-stop*` says why it stopped (the
loader's `run-` codes 0..6, plus 7 deadlock). The first call copies BOOT,
the ppu the loader prepared, into slot 0. One slice runs one ready thread
for up to `*sched-quantum*` (10000) instructions, and ends early when it
blocks, yields, exits, starts or wakes a thread of higher priority, or the
next deadline comes. The next thread is the ready one of highest priority,
least recently run among equals, but never the thread of the last slice
when another is ready: the best two ready threads share the time like the
Cell PPU's two hardware threads, lower ones wait as on LV2. HLE traps and
`sc` are dispatched by the run loop, as `ldr-run` does, to stop at missing
functions; calling `sched-run` again goes on. A thread's entry function
returns to the `sys_ppu_thread_exit` thunk, which runs the registered
atexit functions (tail calls back into itself), frees the TLS and exits.
Spinlocks give the slice up and re-run their thunk.

**Time.** The virtual clock (`clock-now`, microseconds) advances one
microsecond per `*clock-ipus*` (100) instructions run by any thread, and
jumps to the next deadline (a timed wait, a sleep, a timer) when no
thread is ready; with no deadline the run stops (deadlock, or exit when no
thread is left). `sys_time_get_system_time`, `sys_time_get_current_time`
(the date at the reset + the clock: 2026-01-01 00:00:00 UTC on the
deterministic scheduler, the host's on host threads), timeouts, sleeps and
timers all read it, so runs are deterministic. The PPU's `mftb` reads it
too (`ppu-timebase`, at the model's 79.8 MHz); on host threads it reads
the host's `host-timebase`, as the clock is then the host's. A wait or a
timer counts from the clock rounded up to a whole microsecond
(`clock-now-up`), so none ends before its time by `mftb`; on the
deterministic scheduler the clock counts in instructions' time, and a
jump to a deadline (every thread asleep) lands on it exactly. The vertical
blank comes at the refresh rate of the video output's mode
(`video-refresh-rate`): 59.94 Hz (60000 in 1001 s), 50 Hz at 576.

**Host threads later.** The design keeps all per-thread state in the
thread's `ppu` and its slot, so threads could run on host threads with: a
lock around the HLE and the tables (or per-object locks) and wake-ups that
signal the sleeping host thread instead of flipping a state byte;
`sched-block` making the host thread wait (its body returning only once
woken) instead of returning at once; a clock that is real or kept in step
across threads (then runs are no longer deterministic); the PPU's
reservation (`lwarx`/`stwcx.`) and guest memory accesses made atomic
across host threads; and `*thr-current*`, `*sched-switch*` and the other
run-loop globals becoming thread-local.

## Coverage

Working: SHA-1/NIDs; dispatch, binding, trap; syscalls 1, 14 (where an SPU
may take a lock line reservation), 22, 41, 43-49,
52, 53, 56 (threads), 57, 58, 327 (page faults, on host threads), 70-76 (timers), 82, 83, 85-87, 118, 132, 139 (event
flags), 90-94, 114 (semaphores), 95-99, 111-113, 115, 116 (lwmutex, lwcond; the raw lwcond calls are
liblv2's, `sync.lisp` says how they hand the lwmutex over),
100-110 (mutex, cond), 120-127 (rwlock), 128-131, 133-138, 140 (event
queues and ports), 141, 142, 144, 145, 147 (time), 329-332, 334, 335,
337 (mmapper; the areas skip the loader's staging area at 0xA0000000 on a full map,
one mapping of a memory object at a time), 324, 325, 341-343 (memory containers:
made, destroyed and their size; 324 and 325 the same calls as 341 and 342), 348, 349, 350 (a block of a container's
bytes; 349 gives it back to that container, and a container with a block is busy), 351 (a page's attributes: its size
from what holds it), 352 (its total leaves out the containers), 403,
988 (the process's PPU exception handler: answered, never called);
165, 170-173, 177, 178, 185, 186, 191, 192, 250-252 (SPU thread groups); 461, 462, 465, 466, 480, 481, 482, 483, 484, 485, 486, 487, 494, 495, 496, 497 (PRX
modules: 64 at once; 482 and 483 stop a started module in liblv2's two commands and unload it; 465 and 466 load a list of them, given back whole when one fails; 486 and 487 register and unregister a library of the process's own; 461, 494, 495 and 496 query loaded modules by address, list, metadata and name; 462 and 956 answer `CELL_ENOSYS` as on a retail console; exported functions, function references (`0x2000`) and variables (`num-var`) link and unlink across modules; module prologues and epilogues are returned in `entry2`; one whose `module_start` does not stay resident is unloaded, its exports leaving the
slots they took); 834 (`sys_fs_chmod`); 865 (random numbers, `sys_get_random_number`'s sequence); 871 (the process's program authority
ID);
the scheduler; sysPrxForUser TLS, lwmutex, lwcond, spinlocks, thread
create/exit/get_id/once/atexit, process exit, exitspawn (ends the
process), system time, `_sys_memset/memcpy/strlen`, `sys_get_random_number`
(a SplitMix64 sequence seeded with the guest's date, said once); cellSysutil callbacks (delivered
by tail calls that re-enter the checker), system params and the system's
background music (never playing); cellSysmodule; cellSync's mutex;
sceNp's manager callback and basic handler (kept, never called while
signed out), its score board's start and end, the upgrade licence of a
trial (never there, said once);
cellVideoOut state/resolution/configure; cellPad init/data/info2, the press and sensor modes (set and asked; a standard pad has both); cellGcmSys
(the RSX's driver: init, the system mode's IO space of 256 or 512 MiB, IO map, labels and reports, the command buffer
and its wrap or guest `context->callback`, display buffers, flips and flip status, handlers, tiles,
z-cull; `gcm-service` runs the FIFO, see src/isa/rsx/README.md); cellFs
open/read/write/lseek/close/stat/fstat/mkdir with a sandboxed path check
(a path on no mount is refused with CELL_ENOTMOUNTED and said, with the mounts).

TODO: interrupt threads,
`_sys_lwmutex_unlock2`, priority inheritance, printf family, the scheduler calling
gcm-service / gcm-vblank / gcm-next-handler, pad pressure/sensors from the
host, everything registered with `-todo`.

## Libraries for BLES02219 (and host interfaces in the unix resolute)

| File | Module(s) | Implemented | TODO (`defhle-todo`) |
|---|---|---|---|
| `fsdir.lisp`, `fs.lisp` | sys_fs | `cellFsOpendir/Readdir/Closedir` and `cellFsGetDirectoryEntries` (`.`, `..`, then `/dev_bdvd` ISO 9660/Joliet or host entries with stat/mtime), `Stat`/`Fstat` timestamps (ISO 9660 recording time or `host-fs-mtime`), `Unlink`, `Rmdir`, `Rename`, `Truncate`, `Ftruncate`, `Chmod` (syscall 834), `Fsync` (syscall 820), `GetFreeSize` (each device's free blocks as LV2 reports them), `SdataOpen` (read decrypted, as `sys_fs_open`'s SDATA option reads it), `AioInit/Finish/Read/Write/Cancel` (an AIO thread takes the requests in order); the HLE path scratch | `Utime`, block sizes, `SdataOpenByFd` |
| `game.lisp` | cellGame, cellSysutil | `BootCheck` (a disc game, or a game installed on the HDD: type HDD, its directory, the paths below `/dev_hdd0/game/<dir>`), `PatchCheck` (never a patch), `DataCheck` (disc, `/dev_hdd0/game/<dir>`), `CreateGameData` (a temporary `_GDATA_<n>` directory), `ContentPermit` (which makes it the data's, with its PARAM.SFO), `GetParamInt/String` (PARAM.SFO), `GetSizeKB`, `GetDiscContentInfoUpdatePath`, `ContentErrorDialog` (its message to the log; an `_EXIT` type asks the game to end); `cellSysCacheMount/Clear`; a PARAM.SFO reader and writer (`sfo-find`, `sfo-build`) | `DeleteGameData`, `SetParamString`, themes, web paths |
| `audio.lisp` | cellAudio | `Init/Quit`, `PortOpen/Start/Stop/Close`, `GetPortConfig`, `GetPortTimestamp`, `GetPortBlockTag`, `SetPortLevel`, `AddData`; the mixer period; notify event queues (`CreateNotifyEventQueue(Ex)`, `SetNotifyEventQueue(Ex)`, `RemoveNotifyEventQueue(Ex)`: an event at the end of each period, thinned out or stopped by the flags), `SendAck` | `Add2chData`, `Add6chData`, personal devices, the HEADPHONE event |
| `avconf.lisp` | cellSysutil, cellSysutilAvconfExt | `cellAudioOutGetState/Configure/GetConfiguration/GetSoundAvailability(2)/GetNumberOfDevice/GetDeviceInfo`; `cellVideoOutSetGamma/GetGamma/GetScreenSize`, available audio in/out device lists (empty) | device registration, `Configure2`, XV colour, cursor colour, copy control |
| `sync2.lisp` | cellSync2 | all four objects (mutex, cond, semaphore, queue): attributes, buffer sizes, init/finalize, lock/trylock/unlock, wait/signal/signal-all (FIFO waiter slots, recursive mutex depth preserved), acquire/tryacquire/release/count, push/trypush/pop/trypop/size/depth, PPU contention via `hle-retry` | SPURS task/job waiters |
| `savedata.lisp` | cellSysutil, cellSaveData | `cellSaveDataListSave/Load(2)`, `AutoSave/Load(2)`, `ListDelete`, and those whose save funcFixed names: `FixedSave/Load(2)`, `ListAutoSave/Load`, `FixedDelete` (option NONE taken as a yes, no dialog); a refusal with `CELL_SAVEDATA_ERROR_PARAM` says the check that failed and the values it read | user, delete, import/export, list items, overlay |
| `trophy.lisp` | sceNpTrophy | `Init/Term`, contexts and handles, `RegisterContext` (installs the game's `TROPDIR/<comm id>/TROPHY.TRP`, the SFM of the system language, then the status callbacks), `GetRequiredDiskSpace` (0), `UnlockTrophy` (the platinum when its last linked trophy unlocks), `GetTrophyInfo`, `GetGameInfo` and `GetTrophyUnlockState` from the set; unlocks last the run | TROPUSR.DAT, icons, progress, sound level, network sync |
| `imgdec.lisp` | (shared) | shared handle table, `sys_fs` file-source reader (`imgdec-read-file`) and `Create/Destroy/Open/Close` scaffolding (`define-imgdec-common`) for `pngdec.lisp` and `jpgdec.lisp` | — |
| `pngdec.lisp` | cellPngDec | `Create/Destroy`, `Open` (a file, read whole through sys_fs, or a buffer), `ReadHeader`, `SetParameter` (8-bit RGBA or ARGB), `DecodeData` (any PNG: `src/lib/png.lisp`), `Close`; every refusal printed with its value | the `Ext` calls (partial decoding, SPURS), the chunk getters, other output colour spaces, depths and packing |
| `jpgdec.lisp` | cellJpgDec | `Create/Destroy`, `Open` (a file, read whole through sys_fs, or a buffer), `ReadHeader` (size, components and colour space from the decoded picture), `SetParameter` (RGBA, ARGB, RGB, grey), `DecodeData`, `Close`, over the media layer (`src/lib/media.lisp`, FFmpeg's mjpeg) | the `Ext` calls, `downScale` other than 1, YCbCr and grey-to-alpha outputs |
| `rec.lisp` | cellRec | `QueryMemSize` (by video format and quality, with the options that change it) | the recorder: `Open`, `Close`, `Start`, `Stop`, `GetInfo`, `SetInfo` |

**Guest callbacks.** cellSaveData and `sceNpTrophyRegisterContext` call the
game back several times and go on afterwards. The function tail-calls the
callback with its own thunk as the return address (`hle-tail-call`), records
its stage and the caller's LR, and returns; the callback's `blr` lands on
the thunk, which calls the same function again, now at the next stage. The
operation ends by setting NPC to the saved LR and r3 to its result. A call
from anywhere else meanwhile is told it is busy. cellSysutilCheckCallback and
cellSail's calls refuse nobody: several threads can be in one at a time, so
what the call has to remember is in a frame on its thread's stack
(`hle-frame-push`, `abi.lisp`).

**Audio.** A period is 256 samples at 48 kHz (16000/3 us). `audio-update`
runs the periods due by the clock (`clock-now`). On the deterministic
scheduler a late update is the game asleep on the virtual clock, and every
period due runs at once, 32 at most. On host threads it is the run loop held
up and the game's mixer with it, its port holding only the blocks it had
written ahead: there a period due runs when its block is written (a started
port's has a sample that is not zero), and one whose block is empty only
half a period after the last. The periods past the 32 owed are forgotten
(`*audio-forgotten*`; the run's summary says how many, `run: audio: N of M
periods forgotten ...`). In a period each started port's current block goes
to `host-audio-block` and is cleared, `host-audio-period` ends the period,
the port moves to its next block and stores its number in its read index
(u64, which games poll), and each notify event queue the game set gets its
event (a full queue loses it). Every cellAudio call runs `audio-update`; the
run loop must call it too (exported), since a game waiting on the read index
calls nothing. Port buffers (256 KiB each) and read indices live in one HLE
arena block.

**cellGame.** The game's PARAM.SFO comes from `(hle-set-game-sfo ea size)`
(exported for the loader, which has read it from the disc) or else from
`/dev_bdvd/PS3_GAME/PARAM.SFO` through the host. A game installed on the
HDD is booted from `<fs root>/dev_hdd0/game/<dir>/USRDIR/EBOOT.BIN`: the
loader sees it by that path and gives the directory with
`(hle-set-game-dir ea len)`; its PARAM.SFO is then
`/dev_hdd0/game/<dir>/PARAM.SFO`, and argv[0] its path on the console.

**Save data** is kept in `/dev_hdd0/home/00000001/savedata/<dir>/`: the
game's files plus a PARAM.SFO written with `sfo-build` (ATTRIBUTE, CATEGORY
"SD", DETAIL, PARENTAL_LEVEL, SAVEDATA_DIRECTORY, SAVEDATA_LIST_PARAM,
SUB_TITLE, TITLE). There is no dialog: the focused entry of a list is the
user's choice (the new-data entry when focused), an empty choice is
`CELL_CANCEL`. A callback's error result ends the operation with
`CELL_SAVEDATA_ERROR_CBRESULT` (out-of-range results: `..._PARAM`). Writes
go to the host at once (not committed atomically at the end), secure files
are plain files, `RECREATE_YES` does not delete old files yet.

### Host interfaces

| defhost | |
|---|---|
| `host-fs-unlink (path len) -> s32`, `host-fs-rmdir (path len) -> s32` | remove a file / an empty directory (`host-fs-enotempty` -9) |
| `host-fs-rename (from flen to tlen) -> s32` | POSIX rename; directories move with their contents |
| `host-fs-dirent (path len index name max) -> s32` | entry INDEX of a directory by name, without `.`/`..`: its name at guest NAME, its length + `#x10000` for a directory; `host-fs-enoent` past the end |
| `host-fs-mtime (path len) -> s64` | seconds since the epoch |
| `host-fs-ftruncate (h size) -> s32` | `host-fs-ebadf` on a read-only handle |
| `host-audio-block (port ea channels level)` | one port's 256 frames of big-endian f32 for this period, LEVEL the bits of an f32 |
| `host-audio-period (counter)` | the period's mix is complete |

The unix resolute (`tools/ctil/resolute/unix/unix.c`) implements these and
the interfaces of `hosts.lisp`: the log and tty on stdout (as the
references print them), clock 0 monotonic from the first query and clock 1
the real time, `host-process-exit` prints and returns (the run loop stops
on `*hle-stop*`), pad 0 connected with nothing pressed (input belongs to
sdl3), and the file system below `--fs-root` (default `./kit-fs`,
mount directories created on first use; `/app_home` from `--app-home`
when set; `/dev_flash`, read-only, from `--flash`, else `FS-ROOT/dev_flash`
when that is a directory, a firmware dump). `/dev_bdvd` is the disc image the game booted from, read through
the loader's ISO reader (fs.lisp `disc-lookup`/`disc-read`, redefined in
src/sys/ps3/loader/iso.lisp); booted from a host file, it is a host directory
(`--bdvd DIR` when given). Audio is mixed to stereo (centre and surrounds
folded in at -3 dB) at 48 kHz s16le and played through SDL3 (the sdl3
resolute, a build with `CTIL_HAVE_SDL3`), or appended raw to
`--audio-out` when that is set, or dropped (`--audio none`, or no
SDL3). The SDL queue keeps what piled up while the device opened and drops
a block over 200 ms. With `--audio-queue adaptive` it is a cushion whose
target starts at 40 ms, goes up each time the device finds the queue short
(160 ms at most) and comes down
2 ms a second otherwise; the device starts with the first block, and
the stream's frequency ratio (0.97 to 1.05) brings the queue to the target,
so what piles up while the device opens or after the emulator was held up
is played, a little faster, not thrown away. A block is dropped only over
200 ms, and a run that lost sound or changed the rate says so at its end
(`kit: audio out: ...`). `lower_hle` (tests/lower/hle.lisp) compares the
lowered C against golden output.
