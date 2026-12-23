# Android as a host

xspe builds a kit for Android with `-DXSPE_PLATFORM=android`. Every choice is made when the kit is built: the API
level, the ABI, rooted or not, and the window, audio and input back ends. Nothing is chosen at run time.

## Index

* [Building](#building)
* [A console with 512 GiB of addresses](#a-console-with-512-gib-of-addresses)
* [The device's CPU facts](#the-devices-cpu-facts)
* [Level bands](#level-bands)
* [Rooted and non-rooted](#rooted-and-non-rooted)
* [Back ends by level](#back-ends-by-level)
* [Window](#window)
* [Audio](#audio)
* [Input](#input)
* [App](#app)
  * [The app's folders](#the-apps-folders)
* [A kit on a phone](#a-kit-on-a-phone)
* [Raw GPU present](#raw-gpu-present)
* [Blocking points](#blocking-points)
* [No Vulkan loader](#no-vulkan-loader)
* [Tests](#tests)
* [What needs a device](#what-needs-a-device)

## Building

The DOS pattern (cmake/android.cmake): the build is a native build, and only the kit target is compiled by the
NDK's clang. The generator tools and ctil run on the build host. cmake/android.cmake writes
`<build>/android-cc.sh`, which is the kit's C compiler and linker launcher. The native `-march` flags are removed
from the kit.

```
cmake -S . -B build-android -G Ninja -DXSPE_PLATFORM=android \
  -DXSPE_ANDROID_NDK=$HOME/.cache/android/ndk-r30 -DXSPE_ANDROID_API=30 -DXSPE_ANDROID_ROOTED=OFF \
  -DXSPE_MACHINE=<machine>
~/.cache/xspe-kitgate.sh ninja -C build-android kit
```

| Cache variable | Default | Meaning |
|---|---|---|
| `XSPE_ANDROID_NDK` | (required) | the NDK folder; never hard-coded |
| `XSPE_ANDROID_API` | 30 | the device's lowest API level, 1 to 37 |
| `XSPE_ANDROID_ABI` | arm64-v8a | arm64-v8a, armeabi-v7a, armeabi (ARMv5TE), x86, x86_64 |
| `XSPE_ANDROID_ROOTED` | ON below API 21, else OFF | ON: an executable that `adb shell` runs as root; OFF: an app |
| `XSPE_ANDROID_CPU` | empty | the device's core (`-mcpu` on ARM ABIs, `-march` on x86/x86_64; for example `cortex-a76`, `oryon-1` or `skylake`) |
| `XSPE_ANDROID_LD_LIBRARY_PATH` | empty | for the old NDKs' clang (r10e, r14b): a folder with libncurses.so.5 |

`XSPE_HOST` follows the ABI (arm64-v8a a64, x86_64 x86, x86 i386). armeabi and armeabi-v7a have no host ISA in
xspe yet, so only the back ends build for them, not a kit.

When `XSPE_ANDROID_CPU` is set, `cmake/androidapi.cmake` (`xspe_android_cpu_flags`) adds `-mcpu=<cpu>` on the ARM ABIs
(dropping any baseline `-march`/`-mtune`) or `-march=<cpu>` on x86 and x86_64, and `cmake/android.cmake` checks it
against the NDK's clang at configure time so an unknown core fails before the build starts. Examples: `cortex-a73`
(Snapdragon 662), `cortex-a76`, `oryon-1` (Snapdragon 8 Elite), `skylake` (`x86_64`), `silvermont` (`x86`).

SDL 3 and FFmpeg are off on Android (they are refused if given ON).

## A console with 512 GiB of addresses

A program of the machines `nx` and `ounce` lives in an address space of 39 bits, which the kit reserves in one piece.
Many Android kernels give a whole process 39 bits, so there is no such piece. A build for Android therefore takes the
least space that the machine's regions fit in (`XSPE_MACHINE_SPACE_LEAST` in its `machine.cmake`): 37 bits (128 GiB) for
`nx` and 38 (256 GiB) for `ounce`. The program is told the end of the space it has, and the kit says it when it starts.

| Option | Default | |
|---|---|---|
| `XSPE_GUEST_SPACE_BITS` | auto | `auto`, or a number from the machine's least to 39 |
| `XSPE_HOST_SPACE_BITS` | auto | the largest space the host gives in one piece, in bits: asked of the building system for a native build, not known for a cross build |

A native build on a host of that kind (some ARM64 Linux kernels) does the same, by what `cmake/hostspace.c` finds;
elsewhere `auto` keeps the console's 39 bits. A kit whose host refuses its space stops with the bits it asked for and
the most that the host gives. The choice is `cmake/guestspace.cmake`. *(Not run on a phone yet.)*

A smaller space protects the kit less. A guest block takes an address to 39 bits, so with 39 every access stays in the
space. With fewer, a wild address of the program can reach the kit's own memory, which the host may put right behind the
space, and write there (issue #4297).

## The device's CPU facts

`XSPE_HOST` follows the ABI, but a cross build cannot run the target's probe: the kit's CPU features are the ABI's
baseline unless the device's are given. `tools/android/hostfacts.sh` builds `cmake/hostcpu.c` for the device with
the NDK, runs it there, and prints the arguments:

```sh
cmake -S . -B build-android -G Ninja -DXSPE_PLATFORM=android -DXSPE_ANDROID_NDK=... \
  -DXSPE_MACHINE=<machine> $(tools/android/hostfacts.sh)
```

| Cache variable | Meaning |
|---|---|
| `XSPE_A64_FEATURES` | the A64 host's features: `native` (AT_HWCAP/AT_HWCAP2 of the building CPU, on a native A64 build), `all`, or a list such as the script's `fp16;...;sve2;i8mm;bf16;mte` |
| `XSPE_CPU_SYSFS` | where `cmake/cputopo.cmake` reads the processor's clusters: empty (the building CPU), a pulled tree's path, or `adb` (the attached device) |
| `XSPE_HOSTISA_DEVICE` | a device's measured rows over its host's table (`src/hostisa/<option>/<host>-<device>.lisp`), e.g. `tensor-g4` |

On the Pixel 9 the script reports HWCAP `0xefffffff`, HWCAP2 `0x805ef3ff`, SVE at a 128-bit vector length, three
clusters (Cortex-A520 at 1.95 GHz, A720 at 2.6, X4 at 3.105) and the Tensor G4 rows.

## Level bands

Each API level is built by the NDK of its band. cmake/androidapi.cmake (`xspe_android_ndk_for`) picks it.

| API levels | Android | NDK | ABIs | Link | Rooted | Non-rooted (app) |
|---|---|---|---|---|---|---|
| 1 to 2 | 1.0, 1.1 | r10e, android-3's static libc | armeabi | static, non-PIE | yes (only) | no |
| 3 to 8 | 1.5 to 2.2 | r10e | armeabi | static, non-PIE | yes (only) | no |
| 9 to 15 | 2.3 to 4.0.4 | r14b | armeabi, armeabi-v7a, x86 | static, non-PIE | yes (only) | no |
| 16 to 20 | 4.1 to 4.4W | r23c | armeabi-v7a, x86 | static, non-PIE | yes (only) | no |
| 21 to 37 | 5.0 to 16 | r30 | arm64-v8a, armeabi-v7a, x86, x86_64 | rooted: PIE; app: shared | yes | yes |

Why these NDKs [NDK-CHANGES]:
- r11 says that Froyo (API 8) and older will be dropped. r10e is the last NDK with android-3.
- r15 drops Gingerbread (its lowest level is 14). r14b is the last NDK with android-9.
- r16 deprecates armeabi, and r17 removes it (ARMv5) and MIPS.
- r18 removes API 14 and 15 (its lowest level is 16). r23 says that 16 to 18 will be dropped. r24's lowest is 19.
  r23c is the last NDK with API 16.
- r25 says that 19 and 20 will be dropped. r26's lowest is 21. r30 is the current LTS.

API 1 and 2 had no NDK. Their kit is a static executable built against r10e's android-3 libc (a static binary
does not use the system's libc). It runs through `adb shell`.

PIE [BIONIC-PIE]: the dynamic linker takes PIE executables from Android 4.1 (API 16). From Android 5.0 (API 21) it
refuses a dynamic executable that is not PIE. A static executable goes through no linker, so neither rule applies
to it. Below 21 the kit is static and non-PIE (the old clangs do not know `-no-pie`; `-static` alone gives
ET_EXEC). From 21 a rooted kit is a dynamic PIE executable; an app kit is a shared library.

## Rooted and non-rooted

Below Android 5.0 (API 21) only rooted kits are built. `XSPE_ANDROID_ROOTED=OFF` with an API below 21 is refused at
configure time: an app needs NativeActivity and the NDK's app libraries, and the levels below 21 are only kept for
the devices that a rooted executable can drive directly.

A rooted kit is an executable that `adb shell` (as root) runs. It uses the kernel's devices: KMS or the
framebuffer for the display, ALSA ioctls for the sound, evdev for input. SurfaceFlinger must be stopped
(`adb shell stop`) for the display back ends.

A non-rooted kit is an app: a shared library loaded by `android.app.NativeActivity` in an APK.

Rows that need an app (aaudio, opensles, ainput, android_sc, android_ndk) are refused when
`XSPE_ANDROID_ROOTED=ON`. Rows that need root (tinyalsa, evdev, android_kms, android_fbdev) are refused when it is
OFF. The refusal says which: for example `XSPE_AUDIO_HOST=tinyalsa needs a rooted device (XSPE_ANDROID_ROOTED=ON:
...)`.

OpenSL ES is kept for apps at API 21 to 25 only (it is the only low-latency path before AAudio there). Below 21 it
is dropped entirely, because there are no apps below 21.

## Back ends by level

A host row (cmake/switch.cmake) names its platforms with these tokens (cmake/hostrow.cmake):
`android`, `android>=<api>`, `android+root`, `android+app`, and both (`android>=26+app`). The aliases resolve with
both the API level and ROOTED. Each kind of host has an `android` alias that takes the first row that builds:
audio `android` is `aaudio`, `opensles` or `tinyalsa` (so an app at API 26 or more gets AAudio, an app at 21 to 25
OpenSL ES, a rooted build tinyalsa); input `android` is `ainput` or `evdev`; window `android` is resolved the same
way, by API and ROOTED.

| Row | Minimum API | Rooted / app | Source of the number |
|---|---|---|---|
| audio `aaudio` | 26 | app | AAudio's functions are `__INTRODUCED_IN(26)` in r30's AAudio.h [NDK-AAUDIO] |
| audio `opensles` | 21 (9 in the NDK) | app | libOpenSLES first in android-9 (r10e); apps only from 21 here |
| audio `tinyalsa` | 1 | rooted | kernel ioctls only [LINUX-ASOUND] |
| input `ainput` | 21 (9 in the NDK) | app | AInputQueue_getEvent in android-9's libandroid; AMotionEvent_getAxisValue android-13 |
| input `evdev` | 1 | rooted | kernel only [LINUX-INPUT] |
| window `android_sc` | 29 | app | ASurfaceControl_createFromWindow, ASurfaceTransaction_* `__INTRODUCED_IN(29)` [NDK-SC] |
| window `android_ndk` | 21 (9 in the NDK) | app | ANativeWindow_lock in android-9's libandroid |
| window `android_kms` | 21 | rooted | r30's drm headers; atomic KMS needs a kernel from 4.2 [LINUX-KMS] |
| window `android_fbdev` | 1 | rooted | linux/fb.h in every NDK |

The aliases:

| Alias | Rooted OFF (app) | Rooted ON |
|---|---|---|
| `XSPE_WINDOW_HOST=android` (default) | android_sc from 29, else android_ndk | android_kms from 21, else android_fbdev |
| `XSPE_AUDIO_HOST=pcm` (default) | aaudio from 26, else opensles | tinyalsa |
| `XSPE_INPUT_HOST=android` (default) | ainput | evdev |

Other numbers that the back ends use: AHardwareBuffer_allocate, _describe and _sendHandleToUnixSocket 26
[NDK-AHB]; ASurfaceTransaction_setFrameRate 30; AChoreographer_getInstance 24, postFrameCallback64 29
[NDK-CHOREO]; View.requestUnbufferedDispatch(int) 30, requestUnbufferedDispatch(MotionEvent) 21
[ANDROID-VIEW]; libvulkan in the NDK from 24; AAudio's MMAP path from Android 8.1 (API 27) [AAUDIO].

## Window

| Back end | Picture in memory (copies) | Scanout buffers (raw GPU) | Vsync source |
|---|---|---|---|
| `android_sc` | 0: ANativeWindow_lock'd buffer (1 when its stride is not the width) | 3 AHardwareBuffers, dma-buf through a socket | AChoreographer's frame time |
| `android_ndk` | the same | none (refused) | AChoreographer from API 24; none below |
| `android_kms` | 0: 3 dumb buffers, mapped | the same 3 dumb buffers, PRIME-exported | the page-flip event |
| `android_fbdev` | 0: the framebuffer, mapped; 2 pages panned where the driver gives them | none (refused) | FBIOPAN_DISPLAY with FB_ACTIVATE_VBL |

android_sc: a show is one transaction: `setBuffer` with the GPU's acquire fence, `setDesiredPresentTime` one
measured choreographer period after the last frame time, `setOnComplete`, `apply`. The OnComplete gives the
release fence of the buffer shown before (`ASurfaceTransactionStats_getPreviousReleaseFenceFd`). The pictures are
`XB24` (R G B X bytes), the pictures' order in window.h, so there is no swizzle.

The composer's overlay: the buffers ask `AHARDWAREBUFFER_USAGE_COMPOSER_OVERLAY`, so the hardware composer can scan
them out with no GPU composition pass. When SurfaceFlinger composes them with the GPU instead (a rotated display,
too many layers, an unsupported format), that is one more GPU read and write per frame, about one frame of latency.
This cannot be seen from the app.

UBWC: Qualcomm's gralloc lays a scanout buffer out UBWC-compressed when it is asked with its private usage
`AHARDWAREBUFFER_USAGE_VENDOR_0` (PRIVATE_ALLOC_UBWC), linear otherwise (the POCO F8 Pro's and the Poco M3's,
measured: tests/isa/adreno/ahbprobe.c). The writer asks the layout its GPU's model bakes (`:scanout-ubwc`,
src/isa/adreno/present.lisp) through `win_scanout_get`'s modifier (`DRM_FORMAT_MOD_QCOM_COMPRESSED` or linear);
android_sc asks VENDOR_0 for UBWC alone, reads what gralloc gave from the handle's flags (bit 0x08000000) and gives it
back, with the buffer's size; the writer follows what it got, and a layout other than the one asked is said. UBWC
is the faster on the M3 (58 frames a second against 47 linear in the window, 1080x2340), the same on the F8 (60:
the display's pace).

android_kms: the first connected connector, its preferred mode, a CRTC its encoders can drive, the CRTC's primary
plane. All through the DRM ioctls, no libdrm. A show is an atomic commit with `DRM_MODE_ATOMIC_NONBLOCK |
DRM_MODE_PAGE_FLIP_EVENT`, the plane's `IN_FENCE_FD` (the GPU's acquire fence) and the CRTC's `OUT_FENCE_PTR`
(the release fence). The flip event is read from the DRM fd in the pump.

## Audio

| Host | Copies, mixer to DSP | Latency | Notes |
|---|---|---|---|
| `aaudio` | 1: the data callback reads the ring into AAudio's buffer (the DSP's own buffer on the MMAP path) | 2 bursts (MMAP: a burst is often 1 or 2 ms) | exclusive + low latency; describe says if the MMAP path was granted |
| `opensles` | 1: AudioTrack copies the enqueued period (the ring itself) into its shared memory | 2 periods + the fast mixer's | the fast track only when the rate and period match the device's (AudioManager's PROPERTY_OUTPUT_SAMPLE_RATE and _FRAMES_PER_BUFFER) |
| `tinyalsa` | 0 when the buffer is whole pages: the ring is mapped over the PCM's buffer; else 1 | the PCM's buffer (its least period x 2) | rooted; the mixer routes of the phone's codec are not set by us |

tinyalsa does not set the mixer controls (the codec's routes). On most phones the speaker path must be enabled
first (for example with tinymix from the vendor's mixer_paths.xml). This is a device-specific step.
Each device's routes are documented in the table below, one row a device, as people test them. xspe adds no
mixer path of its own.

| Device | SoC | Mixer controls to set before a run | Tested by |
|---|---|---|---|
| (none yet) | | | |

AAudio's public API gives no address of the MMAP buffer. So the one copy in the callback is the least there is.
The mixer's store directly into the callback's period (the store mode, docs/audio.md) is a later step.

## Input

| Back end | Copies | Latency | Notes |
|---|---|---|---|
| `ainput` | the event's fields read in place by the AInputEvent getters | one frame below API 30 (the input is batched per frame); none from 30 (unbuffered dispatch asked through JNI) | the back, home and volume keys stay the system's |
| `evdev` | `read` of 64 events at a time | the kernel's | stamps on CLOCK_MONOTONIC (EVIOCSCLOCKID); `--input-grab 1` takes the devices alone |

Keys are HID usages (page 07h). Gamepad buttons are mapped by place (south = cross, east = circle) [LINUX-GAMEPAD].

## App

`tools/ctil/resolute/android/app.c` defines `ANativeActivity_onCreate`. It does not use android_native_app_glue
(its pipe and looper hop are a copy and a wake-up per callback). Each activity callback stores into one struct
(app.h) and increments a serial; the window and input pumps read it without waiting. The kit's `main` runs on a
thread of its own, with the arguments from the intent's string extra `args`:

```
adb shell am start -n <package>/android.app.NativeActivity --es args '--headless ...'
```

The kit's stdout and stderr go to `<external files>/kit.log`.

### The app's folders

An app is started in `/`, which it cannot write. Before the kit's `main`, the app takes the two folders that the
system gives the activity (`internalDataPath` and `externalDataPath`, [AOSP-APPDIRS]) as its own
(`tools/ctil/resolute/android/state.c`):

| Kind | Folder | What is there |
|---|---|---|
| data | external files, `/sdcard/Android/data/<package>/files` | the kit's working folder: each relative path of its options, `./kit-fs` (`--fs-root`'s default), `kit-shot.ppm` |
| log | external files | `kit.log` |
| runtime | internal cache | `TMPDIR`, where the system set none: from Android 13 it sets it there itself, but not for an ARM app that the x86-64 emulator translates (measured, Android 16) |
| config | internal files | nothing yet: a kit has no settings file |
| cache | external cache | nothing yet |

* **No permission**: the app's own folders need none, and `tools/android/apk.sh`'s manifest asks for none.
* **The external folder is not private**: `adb` reads and writes it. Other apps cannot (the manifest targets API 35:
  scoped storage). What must be private goes to the internal one.
* **No external folder** (a card that is out): every kind is internal, and the log says so once. `adb shell run-as
  <package> cat files/kit.log` reads it there.
* **The paths may change between two runs**, when the app moves to another storage device: a file that outlives the
  run keeps relative names only. The system deletes all of it with the app.
* A folder that `adb shell` made is owned by the shell, and the app is refused in it (the kit says so: `fs: the root
  ... cannot be made`): let the kit make `--fs-root`'s.

## A kit on a phone

The PS3 kit ran Amberlith 1.32.0 on the POCO F8 Pro (2026-12-09): the PPU and the SPUs interpreted (no A64
recompiler: `cpu interpreted (no recompiler for this machine on a64)`), the RSX drawn by the software rasterizer.
Two GPU hosts:

| `XSPE_GPU` | The picture | On the F8 |
|---|---|---|
| `sw` | the window's own CPU buffer (`ANativeWindow_lock`), a buffer of the window's aspect with the picture centred | 721 cases passed, 0 failed, in the first minutes |
| `adreno` | a KGSL buffer the CPU writes, copied by the 2D engine into the window's UBWC scanout buffers (src/present/a8hosts.lisp), the composer scaling them in their aspect | the start, running and results screens; its window lost behind an overlay and taken again |

```
cmake -S . -B build-android-ps3 -G Ninja -DXSPE_PLATFORM=android -DXSPE_ANDROID_NDK=$HOME/Android/Sdk/ndk/<version> \
  -DXSPE_ANDROID_API=33 -DXSPE_ANDROID_ROOTED=OFF -DXSPE_MACHINE=ps3 -DXSPE_GPU=adreno -DXSPE_ADRENO_MODEL=a830
ninja -C build-android-ps3 kit
tools/android/apk.sh build-android-ps3/libkit.ps3.cell.hle.so ps3adreno out
adb install -r out/ps3adreno.apk
adb push amberlith-ps3.iso /sdcard/Android/data/dev.xspe.ps3adreno/files/
adb shell am start -n dev.xspe.ps3adreno/android.app.NativeActivity \
  --es args amberlith-ps3.iso
```

apk.sh's app opens in landscape (`sensorLandscape`), as consoles are; touches are read on the picture, not the
window (app.h's `pic_rect`).

## Raw GPU present

The present path for a raw GPU on Android (Adreno first, KGSL):

1. `win_scanout_get` gives buffer I as a dma-buf (android_sc: an AHardwareBuffer's handle; android_kms: a dumb
   buffer by PRIME), in the layout asked when the back end has it (android_sc: UBWC or linear; android_kms: linear),
   with the layout it has and its size. A program reaches it through `HOST-WIN-SCANOUT-GET` (src/lib/window.lisp).
2. `kmd-import-dmabuf` (src/isa/adreno/kmd.lisp) imports it with `IOCTL_KGSL_GPUOBJ_IMPORT`
   (`KGSL_USER_MEM_TYPE_DMABUF`) and reads its GPU address with `IOCTL_KGSL_GPUOBJ_INFO`.
3. The GPU host's submission writes it: the 2D engine's copy (src/isa/adreno/present.lisp), submitted with the
   display's release fence of that buffer as its syncpoint (`kmd-submit-after`: `KGSL_CMD_SYNCPOINT_TYPE_FENCE`,
   msm's `MSM_SUBMIT_FENCE_FD_IN`), so the GPU waits for the display, not the CPU.
4. `kmd-fence-fd` turns the submission's timestamp into a sync file (`IOCTL_KGSL_TIMESTAMP_EVENT`,
   `KGSL_TIMESTAMP_EVENT_FENCE`).
5. `win_scanout_show` takes that sync file as the acquire fence.

The CPU never waits between the GPU's last write and the display's read. msm DRM (the upstream kernel) refuses
both steps for now.

The AHardwareBuffer's dma-buf: `AHardwareBuffer_sendHandleToUnixSocket` writes the buffer's native handle to a
socket, with its fds as SCM_RIGHTS [AOSP-AHB-SOCKET]. The first fd is the dma-buf on Qualcomm's gralloc; the
others (metadata) are closed.

## Blocking points

Each call that can wait is kept apart as issue, wait or poll (docs/hostisa.md). Every other call only issues.

| Back end | Call | Kind | Waits on | Levels |
|---|---|---|---|---|
| android_sc | `ASurfaceTransaction_apply` | issue | nothing | 29+ |
| android_sc | `win_scanout_show` after apply | wait | the transaction's OnComplete (a futex, 100 ms at most): it carries the release fence of the buffer before | 29+ |
| android_sc, android_ndk | `ALooper_pollOnce(0)` in the pump | poll | nothing (the choreographer's callbacks run) | 24+ |
| android_ndk | `ANativeWindow_lock` | wait | a free buffer of the window's queue (BufferQueue's dequeue) | 21+ |
| android_ndk | `ANativeWindow_unlockAndPost` | issue | nothing (queues the buffer) | 21+ |
| android_kms | `DRM_IOCTL_MODE_ATOMIC` (NONBLOCK) | issue | nothing; EBUSY when a flip is pending | 21+ |
| android_kms | the commit after EBUSY | wait | the pending flip's event (poll on the DRM fd, 50 ms at most) | 21+ |
| android_kms | flip events in the pump | poll | nothing | 21+ |
| android_fbdev | `FBIOPAN_DISPLAY` (FB_ACTIVATE_VBL) | wait | the next vblank, on most drivers | 1+ |
| aaudio | the data callback | forced driver thread | AAudio's thread calls it each burst; it never blocks | 26+ |
| aaudio | `aao_wait` | wait | a futex the callback wakes, a period at most | 26+ |
| opensles | the buffer queue's callback | forced driver thread | AudioTrack's thread | 21-25 |
| opensles | `sles_wait` | wait | a futex the callback wakes | 21-25 |
| tinyalsa | `tna_wait` | wait | `poll(POLLOUT)` on the PCM fd, or a nanosleep for the NO_PERIOD_WAKEUP case | 1+ |
| tinyalsa | the position read | poll | nothing (the mmap'd status page; SYNC_PTR where it is not mapped) | 1+ |
| evdev, ainput | the pump | poll | nothing (non-blocking reads) | all |
| app.c | `onNativeWindowDestroyed` (UI thread) | wait | the window back end's release (a futex, 1 s at most) | 21+ |
| KGSL | `IOCTL_KGSL_GPUOBJ_IMPORT`, `IOCTL_KGSL_TIMESTAMP_EVENT` | issue | nothing | 21+ |

The descriptors that a multiplexed wait would poll: the DRM fd (flip events), the PCM fd (tinyalsa), the evdev
fds (`evdev_fds`).

At low levels (below 21, rooted only), the only waits are tinyalsa's `poll` and fbdev's pan. All other back ends
there are pure issues and polls.

An open cost: android_sc's show waits for its transaction's completion (up to one frame) to return the release
fence of the buffer before. This is FIFO-like pacing. `ASurfaceTransaction_setOnCommit` (API 31) fires earlier
(at latch) and may be enough; this is not tried yet.

## No Vulkan loader

With a raw GPU (`XSPE_GPU_RAW`: voodoo, sgx, pica, i915, sw, adreno; mali when it exists), the kit must not
load libvulkan. The test `kit_no_vulkan_loader` (tests/run/novk.cmake) checks that the kit has no libvulkan in its
NEEDED entries and no "libvulkan" string (a dlopen name). On a unix build it also looks at the libraries' closure
and reports (not fails) a library that names libvulkan for its own dlopen (libSDL3 does; it loads it only for
SDL_WINDOW_VULKAN, which a raw GPU build does not ask for).

A finding: in an app's process, libvulkan is probably already loaded by the framework (libhwui links libvulkan,
and the zygote can preload the graphics driver) *(unverified)*. So only the rooted executable path can meet
"libvulkan never loaded" in the process. The app path meets "the kit does not load it".

## Tests

| Test | Needs | What |
|---|---|---|
| `android_hostrow` | nothing | the row tokens, the bands, the link kinds, `XSPE_ANDROID_CPU` flags, the aliases by API and ROOTED, the refusals and their words (script mode) |
| `android_state` | nothing | an app's folders: each kind's, no external one, the folders entered, a missing one named (on the building system) |
| `android_apk_refuse` | nothing | tools/android/apk.sh's refusals, and a manifest that asks for no permission |
| `android_levels` | `XSPE_TEST_ANDROID_NDKS` | every back end compiled at API 3, 9, 16, 19, 21, 26 and 30 by its band's NDK where its row allows it; a probe linked from the rooted back ends at each rooted level; the static x86 probes run under FreeBSD's linuxulator |
| `android_refuse_*` | `XSPE_TEST_ANDROID_NDKS` | configure refusals: aaudio at API 25, aaudio rooted, tinyalsa in an app, an app at API 16, arm64-v8a at API 19, an unknown or malformed `XSPE_ANDROID_CPU` |
| `kit_no_vulkan_loader` | a kit with a raw GPU | see above |
| `adreno_kmd_*` | ctil | the KGSL import and sync-file steps against the Lisp reference kernel |

The x86 probes: a static Android executable runs under FreeBSD's linuxulator (no linker is needed). The probe
feeds evdev events through a pipe and checks the state, and checks that tinyalsa refuses a missing device. 32-bit
bionic from API 19 aborts when the process id is above 65535 (its `pthread_mutex_t` holds 16 bits of pid); the
test then says it was not run.

The old NDKs' clangs (r10e's clang 3.6, r14b's 3.8) need libncurses.so.5. A folder with libncurses.so.5 and
libtinfo.so.5 linked to the linuxulator's .so.6 files, given as `XSPE_ANDROID_LD_LIBRARY_PATH` (and
`XSPE_TEST_ANDROID_LD_LIBRARY_PATH`), makes them run.

## What needs a device

The app ran (above, "A kit on a phone"), and the raw present's own APK (tests/isa/adreno/presentwin.lisp, packed
by tests/isa/adreno/bringup/presentapk.sh through tools/android/apk.sh) on the F8 and the M3, UBWC and linear. A
device is still needed for:
- AAudio's MMAP grant, OpenSL ES's fast track, the latencies in the tables above;
- android_sc's overlay, the release fence timing;
- the rooted back ends: KMS on the phone's display (SurfaceFlinger stopped), tinyalsa's routes, evdev's devices;
- KGSL's import of an AHardwareBuffer's dma-buf and the timestamp fence.
