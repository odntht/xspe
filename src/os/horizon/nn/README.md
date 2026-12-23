<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# src/os/horizon/nn: the nn hooks

Package `OS.HORIZON.NN`. A hook takes a function that a program's module
exports (nn::os's locks, the C library's, the allocators') at its entry,
and does what the function does, on the guest's own data. Each
function is declared once, by a `defhook` form with its prototype and,
if it has one, its body ("Declarations" below); the declarations were
first taken from ScarletNX's `src/nx/nn/hooks.hook`, `pl.hook`, `audio.hook`
and `src/nx/gpu/nvn/nvn.hook` ([SCARLETNX]). The hooks are the Switch's hle
(`XSPE_MACHINE_HLE_AREAS`, the `hle` switch: docs/design.md "HLE, MLE and
LLE"): an area of its own, loaded after the kernel's, in the hle mode only;
an mle build runs the SDK's own code on the kernel and services. The
kernel's `horizon-boot` calls `hook-install`, which `dispatch.lisp` defines
again (the kernel's does nothing), as it does the trap `hook-trap`.

| File | What |
|---|---|
| `package.lisp` | `OS.HORIZON.NN` |
| `hook.lisp` | the forms (`defhook-family`, `defhook-struct`, `defhook`), the sites and the threads in a hook, a body's helpers: `hook-tag`, `hook-block`, `hook-block-resume`, `hook-original`, `hook-attach-event`, `hook-attach-handle`, `hook-destroy-event` |
| `structs.lisp` | the families and the layouts of the structs that the hooks read, for each range of versions |
| `stubs/` | the functions declared with no body yet, one file for each family |
| `core.lisp` | os_core: GetCurrentCoreNumber, the thread's core |
| `os.lisp` | os_sync: SleepThread and the yields, InternalCriticalSection and InternalConditionVariable, SdkMutexType, SdkRecursiveMutexType, SdkConditionVariableType: the SDK's words with the kernel's waits (svcArbitrateLock's and Unlock's, svcWaitProcessWideKeyAtomic's, svcSignalProcessWideKey's) |
| `light.lisp` | os_light: LightEvent (both layouts), LightSemaphore, LightMessageQueue: their waiter words with the kernel's address arbiter |
| `alloc.lisp` | alloc: malloc, calloc, realloc, free, aligned_alloc, memalign, posix_memalign, strdup, strndup, every operator delete, and the SDK heap's GetSizeOf, Free, FreeWithSize, Realloc and Shrink for a block of malloc's: a block of a power of two, with a header, in the window `+alloc-lo+` to `+alloc-hi+` (params.lisp). A pointer from outside the window, or with no live header, goes to the function's own code; a second free is refused and counted |
| `libc.lisp` | libc: memcpy and memmove (one body, memmove's: the source's bytes as they were before the copy, also when the ranges overlap), memset (the value's low 8 bits) |
| `libcstr.lisp` | libc_str: the string and memory functions (memcmp, memchr, memset_s, the str* functions, strtok and strtok_r), as the SDK's musl does them in the C locale: a comparison gives the difference of the first bytes that differ |
| `libcnum.lisp` | libc_str: the character classes, tolower and toupper, atoi and its kin, strtol and its kin (errno's cases run the function's own code), abs, div and ldiv, ffs, htonl and htons, rand, srand and rand_r, as musl does them in the C locale |
| `libcwide.lisp` | libc_wide: 32-bit UTF-32 wide strings, wide memory, ASCII wide character classes and case, wcstol and its kin (`wcstod`/`wcstof` live in `libcfp.lisp`) (`UNVERIFIED`) |
| `libcfp.lisp` | libc_str / libc_wide: IEEE-754 float math (`fabs`, `frexp`, `ldexp`, `modf`), `__fpclassifyf`, `strtod`/`strtof`/`atof`, `wcstod`/`wcstof`, and `qsort`/`bsearch` via `hook-call-guest` (`UNVERIFIED`) |
| `libcfmt.lisp` | libc_fmt: `snprintf`, `sprintf`, `vsnprintf`, `vsprintf`, `printf`, `vprintf`, `puts`, `perror`, `sscanf`, and `vsscanf` via AAPCS64 varargs/`va_list` (`putchar` stays in `stubs/libc-fmt.lisp`) (`UNVERIFIED`) |
| `libcxxstr.lisp` | string: 64-bit libc++ `std::__1::basic_string<char>` construction, SSO/long buffer management via `_Znwm`/`_ZdlPv`, assignment, edits, comparison, and search (`UNVERIFIED`) |
| `condvar.lisp` | cond_var: `std::__1::mutex`, `std::__1::recursive_mutex`, `std::__1::condition_variable`, and `pthread_cond_*` on Horizon kernel waits, each mutex held in a table by its address, the guest object's bytes the SDK's own and untouched, as ScarletNX's family (`UNVERIFIED`) |
| `pl.lisp` | nn_pl: `GetBuiltInFontData`, `GetBuiltInFontDataSet`, `RequestSharedFontLoad`, `GetSharedFontLoadState`, `GetSharedFontSize`, `GetSharedFontAddress`, `GetSharedFontInOrderOfPriority`, `GetSharedFontInOrderOfPriorityForSystem`, and `GetSharedFont`, mapping the kernel's shared fonts via `shm-map-free` (`kernel/shmem.lisp`) and falling back to `hook-original` when no font backing is present (`UNVERIFIED`) |
| `ngc.lisp` | nn_ngc: `nn::ngc::ProfanityFilter` without an `ngc:u` session or word lists, validating UTF-8 and UTF-16 text (`UNVERIFIED`) |
| `pctl.lisp` | nn_pctl: `nn::pctl` without a `pctl` session, answering unrestricted parental control queries (`UNVERIFIED`) |
| `nsd.lisp` | nn_nsd: `nn::nsd` without an `nsd:u` session, resolving `%` to retail environment `"lp1"` (`UNVERIFIED`) |
| `prepo.lisp` | nn_prepo: `nn::prepo` `PlayReport` validation, clearing, `AddSessionId` (via `PlayReport::Add`), and 900-per-90-minute rate limit without `prepo:u` (`UNVERIFIED`) |
| `audio.lisp` | nn_audio_in: ListAudioIns names the Switch 2's built-in "Microphone" (`+audio-in-microphone+`, params.lisp; none on the Switch); OpenAudioIn, its form with an event and OpenDefaultAudioIn fail with audio's NotFound (153-1), as the service answered |
| `audioapplet.lisp` | nn_audio_applet: applet sound registration, volume, fade/event (`SystemEventType*`), summary, and DSP usage queries (`UNVERIFIED`) |
| `audiodev.lisp` | nn_audio_device: `"AudioTvOutput"` device enumeration, active device/channel queries, output volume, auto-tune state, and `SystemEvent*` notifications (`UNVERIFIED`) |
| `audioout.lisp` | nn_audio_out: native `AudioOut` pool (48 kHz s16le `"DeviceOut"`, guest struct layout, buffer ring, `RegisterBufferEvent` via `hook-attach-event`/`hook-attach-handle`, host `audio-put` mixing on `nn-audio-tick`) (`UNVERIFIED`) |
| `audiostream.lisp` | audio_stream: Switch 2 virtual device queries (`"VirtualAudioIn"`/`"VirtualAudioOut"`), `OutputStreamType` format 1..5 playback via `aud-rs` and `audio-put`, and silent `InputStreamType` recording (`UNVERIFIED`) |
| `audioren.lisp` | nn_audio_renderer: native `nn::audio` renderer (`OpenAudioRenderer`, `Start`/`Stop`/queries, `QueryAudioRendererSystemEvent`, `ExecuteAudioRendererRendering`, `RequestUpdateAudioRenderer` via SDK manager callbacks and `:os.horizon.service`'s `audren-update`/`audrdsp`) (`UNVERIFIED`) |
| `gs.lisp` | gs: Switch 2 `nn::gs::sdk::ReadUserImageNv12` copying pitch-linear NV12 (`0xA`) rectangles using the four 16-bit stack arguments, returning `0x100F3` on non-`0xA` descriptors (`UNVERIFIED`) |
| `diag.lisp` | diag: logs `nn::diag::detail::VAbortImpl` condition, function, file, line, Result (`2xxx-xxxx`), and message format before running `hook-original` (`UNVERIFIED`) |
| `sync.lisp` | sync: `std::chrono::steady_clock::now` (`clock-now * 1000`), `std::chrono::system_clock::now` (deterministic epoch or host UTC microseconds), and `std::this_thread::sleep_for` via `hook-block` (`UNVERIFIED`) |
| `codec.lisp` | codec: Switch 2 `nn::codec` hwacod `HardwareOpusDecoderManager` and `HardwareOpusDecoder` pool decoding packets via `lib.opus` into completion rings, signaling the attached manager event (`hook-attach-event`), with `hook-original` fallback for non-hwacod `Reset`/`Finalize` (`UNVERIFIED`) |
| `fs.lisp` | nn_fs: `nn::fs` native mounts (`MountRom`, saves, SD card, cache/temp storage), RomFS & host-folder files/directories, fallback via `hook-original` for non-native mounts and SDK handles (`UNVERIFIED`) |
| `ro.lisp` | nn_ro: `nn::ro` NRR registration, NRO loading/unloading via code views (`cm-map-code`), module table placement/relocation, and `LookupSymbol` / `LookupNextSymbol` / `LookupModuleSymbol` (`UNVERIFIED`) |
| `time.lisp` | nn_time: `nn::time` standard/adjustable/ephemeral clocks, `ClockSnapshot` generation and diffs, fixed-offset `Etc/GMT` timezone rules, and calendar conversions without `time:u` (`UNVERIFIED`) |
| `dispatch.lisp` | made from the table and the bodies at transpile time: the lookup of a symbol by its FNV-1a hash, the choice of the variant of a module's version, the run of a body (`X0-X7`, `V0-V7`, and `:stack` arguments); the SDK version of a module's middleware label; the install (including `AttachReadableHandleToSystemEvent`, `DestroySystemEvent`, and `_Znwm`/`_ZdlPv` lookup); `ext_skyline` detour invalidation (`hook-restore`) and trampoline takeover (`hook-trampoline-p`, `hook-trampoline-attach`, `UNVERIFIED`); the trap |
| `verify.lisp` | the judge, `--hook-verify` ("The judge", below): a call of a hook with declared `:effects` runs the program's own code too, and the two are compared |

## Declarations

Each hooked function is one top-level `defhook` form (hook.lisp), which an
outside tool reads without Lisp (`tools/ipclist`, the test
`horizon_ipclist`): the handler and the symbol, literal, then a keyword
plist of the prototype, then the body, if the form gives it:

```lisp
(defhook HANDLER "SYMBOL"
  :family F :ret TYPE :args ((NAME TYPE) ...)
  [:key :sdk|:nvn|:movie :lo #xMMmmpp :hi #xMMmmpp] [:layouts ((STRUCT INDEX) ...)]
  [:effects E] [:pattern 1] [:a32 1] [:check NAME] [:via :patch|:import|:none]
  BODY...)
```

The prototype's grammar, its formal types, the tables and the AAPCS64
layout of the arguments are core's, shared with the other HLE platforms
(src/core/hook.lisp); `:key`, `:lo`, `:hi`, `:pattern`, `:a32` and
`:check` are the Switch's own. `:via` is how the hook is installed: the
default `:any` both at a module's export (`:patch`, the trap at its entry)
and through the stub a lookup gives (`:import`, NVN's procedures); `:none`
neither.

A handler's body is given by one of its forms (its `:args` name the
body's variables); the handler's other forms (another symbol, or another
range of versions with other layouts) have none. A form with no body
declares a function whose own code runs: `stubs/` by family, and the NVN
functions' in src/sys/nx/nvn/decls.lisp (an NVN function is declared in
the NVN area only, so a machine without it, the Ounce, has no NVN entry).
The table is sorted by symbol, a symbol's entries by their first version.

## The mechanism

At the install, each function a module exports whose entry is described
(a body, no pattern, no `:check`) gets `svc #(0x8001 + site)` at its
entry, and its first instruction goes into the site's trampoline in the
hook area (`+hook-base+`, params.lisp). The kernel gives each SVC of
0x8000 or above to the hooks (`os-call`, kernel/thread.lisp): the body runs
with the arguments read from `X0-X7`, `V0-V7`, and `:stack` slots above
`X31` (`SP`) ([AAPCS64]), its result goes to `X0` or `V0`, and the
thread returns to X30. A body that waits uses the kernel's wait, with no
SVC: `hook-block` returns from the function when the thread is woken,
and `hook-block-resume` runs the body again (`svc #0x8000`, the hook
area's resume word). `hook-retry` calls the function again after the
other threads' turn (a spinlock that the SDK's own code holds). `hook-original` runs the function's own code through
its 48-byte trampoline in `+hook-base+`, relocating PC-relative entry instructions (`ADR`/`ADRP`, `B`/`BL`, `B.cond`, `CBZ`/`CBNZ`, `TBZ`/`TBNZ`, and GPR/SIMD literal `LDR`/`PRFM`) using `X17` (and `X16` if literal `LDR` targets `X17`).

Each refusal is counted, and said once: a symbol none of whose variants
holds for the module's version (`*hook-missed*`), a declared function with
no body here (`*hook-undescribed*`: its own code runs), a second symbol of
a hooked function (`*hook-aliases*`), an unallocated literal encoding
(`*hook-no-original*`), more than 2048 sites (`*hook-full*`).

## The judge

A hook replaces code that the program carries with it, so that code can say
whether the hook is right. `--hook-verify` runs both for each call of a
function whose declaration says what it may touch (`:effects`,
src/core/hook.lisp): the program's own code first, through the trampoline,
then, with the memory and the registers put back, the hook. The two must
return the same bits and leave the same bytes in all the memory that the
declaration lets the call write (verify.lisp). The first sixteen
differences are said as they happen, with the caller and the arguments, and
the run's end has a line for each function judged:

```
hooks:   memcpy: 1 agreed, 0 differed
hooks:   memset: 0 agreed, 1 differed
hooks: 2 calls of 2 functions judged by the program's own code: 1 agreed, 1 differed
```

It is off by default: a judged call costs both. It judges functions that
change nothing but their result and memory that their arguments name, so
the C library's families have declarations (104 of them) and the locks,
waits and services' clients have none. A hook gets `:effects` from its
function's definition, never from what a run showed. An answer that the C
standard leaves open (`strcmp` promises a sign, not a value) is compared as
it is: the program was tested with its own library's.

## Not ported yet

Operator new (`_Znam`/`_Znwm`) and the vector allocator patterns in `stubs/alloc.lisp` (with a check line or `:pattern 1`), `putchar` in `stubs/libc-fmt.lisp` (runs its own code for `horizon_nn_run`), the hooks of a 32-bit program, the families' checks against the module (ScarletNX's `check` lines), and the hooks of the other `.hook` files.
