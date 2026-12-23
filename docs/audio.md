# The audio state

## Index

* [What it is](#what-it-is)
* [The vocabulary](#the-vocabulary)
* [Time and events](#time-and-events)
* [Resampling](#resampling)
* [The output: the host's ring](#the-output-the-hosts-ring)
  * [Pacing](#pacing)
* [Hosts](#hosts)
  * [Which calls block](#which-calls-block)
  * [Copies and latency](#copies-and-latency)
  * [ASIO](#asio)
  * [The Sound Blaster 16](#the-sound-blaster-16)
  * [The Gravis UltraSound](#the-gravis-ultrasound)
  * [A real OPL](#a-real-opl)
  * [Synth hosts](#synth-hosts)
* [A guest's buffer played in place](#a-guests-buffer-played-in-place)
* [FM voices](#fm-voices)
* [Wavetable voices](#wavetable-voices)
* [Sources at their own rates](#sources-at-their-own-rates)
* [The PC's sound cards](#the-pcs-sound-cards)
* [Machines](#machines)
* [Cross-verification](#cross-verification)
* [Settings](#settings)

## What it is

The audio counterpart of the abstract graphics state ([gfx.md](gfx.md)).
A machine's sound hardware or its system's audio library is described by
what it puts into one audio state (`src/core/audio/audio.lisp`), and each audio
host lowers that state. Before it, each machine mixed to final PCM itself,
at a 48 kHz fixed in the interface (`audio-put`, `host-audio-block`), and
the platform copied the frames three times on their way to SDL.

| Graphics | Audio |
|---|---|
| `src/core/gfx/gfx.lisp`: the fields a draw sees, canonical enumerations | `src/core/audio/audio.lisp`: voices, buses, effects, streams, the output stage, canonical enumerations |
| a GPU's commands write the state (`gs`) | a sound chip's registers write its voices (`defaudbank`), a library's ports write streams |
| hosts: Vulkan, Metal, DX12, Voodoo, SGX, PICA, i915 | hosts: the reference on the CPU, SDL 3's mixer, the Sound Blaster and the GUS on DOS |
| the reference rasterizer, the presenter checked against it (`raster.lisp`) | the reference's rules, SDL 3's resampler checked against them (`tests/audio`) |
| `src/present` | `src/lib/audout.lisp` (the output), the rules in core |

The state is in the core because machines and hosts share it. Every rule
is integer arithmetic with its rounding named, or single-float arithmetic
in a stated order: two hosts that run the rules give the same frames,
bit for bit. A host that lowers a rule to its own (SDL's resampler) is
checked against the rule within a stated tolerance.

## The vocabulary

Enumerations are canonical (`defaudenum`, codes from 0; `(aud-code kind
name)` at transpile time).

| Kind | Names | What |
|---|---|---|
| `aud-format` | `s16le s16be s8 u8 s32le f32le f32be spu-adpcm xa-adpcm level` | a voice's or a stream's samples. Core decodes the ADPCM kinds (`aud-adpcm-predict`: the four filters of [PSXSPX] "SPU ADPCM Samples", XA's the same). `level`: a value held between events, which the output samples (the Game Boy's channels) |
| `aud-interp` | `hold nearest linear gauss-spu sinc` | the resampling rules ([Resampling](#resampling)) |
| `aud-env` | `none linear exponential spu-adsr psg-step` | an envelope segment's law: `aud-env-linear`, `aud-env-exp`; `spu-adsr` is dev/audio/spu's `env-step` ([PSXSPX] "Envelope Operation"), `psg-step` dev/audio/psg's |
| `aud-pan` | `q15-pair equal-power` | a volume's law: a Q15 gain a side (`aud-q15`), or a pan position through a cosine table baked at transpile time (`aud-pan-gain`) |
| `aud-clamp` | `sat16 sat32 wrap16 none` | what a bus does past its range |
| `aud-fx` | `none one-pole biquad delay echo reverb-spu reverb-i3dl2` | effects: `aud-one-pole`, `aud-biquad-step` (direct form I, Q14, [RBJ-EQ]), `aud-delay-step`, `aud-echo-step`; reverb as a network of stages (below) |
| `aud-ev` | `key-on key-off pitch volume-l volume-r envelope gain` | events ([Time and events](#time-and-events)) |

The arithmetic: `aud-q15` is `(x * g) >> 15`, an arithmetic shift (a
floor), the chips' multiply; `aud-sat16` saturates; `aud-f32-s16` takes an
f32 source to s16 as the platform did (x * 32767 in single precision,
truncated, saturated), so the machines on `audio-put` give the same frames.

Voices. `defaudbank` makes a chip's bank as a structure of arrays: the
core fields every voice has (`addr`, `repeat` its loop's start, `counter`
its position with 12 fraction bits, `env` and `envctr`, `phase` off,
attack, decay, sustain, release, `out`), then the chip's own. The PS SPU's
bank (`src/dev/audio/spu`) is one, of format `spu-adpcm`, interpolation
`gauss-spu`, envelope `spu-adsr`.

Reverb is a network of stages over a work memory the chip owns (its reads
and writes masked as its hardware masks them): `aud-rv-refl` (a
reflection), `aud-rv-apf-in` and `aud-rv-apf-out` (an all-pass stage, its
output reading its delayed sample again after its write). The PS SPU's
network ([PSXSPX] "SPU Reverb Formula") is dev/audio/spu's `spu-reverb-net`: the
chip names its registers by [PSXSPX]'s names and gives its work area's
accessors, so the PS2's SPU2 can make the same network. I3DL2's listener
reverb ([I3DL2], the Xbox's DirectSound, OpenAL's EFX) has its parameters
described (`aud-i3dl2`) and no network yet: a machine that asks for one is
refused with the name `aud-i3dl2-refused`, not given a wrong reverb.

## Time and events

The state has one clock, the voice clock: the machine's mix rate (the
PS1's 44100 Hz, a sample every 768 CPU cycles). Its sample S at the
machine's time T (cycles of a clock of HZ) is `floor(T * rate / HZ)`
(`aud-clock-sample`). An event is stamped with the sample it takes effect
at and applies before that sample is made (`aud-ev-post`, `aud-ev-due`: a
queue of 64 in stamp order; one stamped before the last, or past 64, is
refused and counted).

A machine whose sound reads back what it played renders in step with its
own clock, on its thread: the PS1's SPU (ENVX, ENDX, the capture buffers,
the reverb's writes into its RAM, the IRQ address) catches up to the CPU's
time at each register access, in batches of 32 samples, as before. Such a
state lowers only on the reference host; what comes after it (the output
stage, the streams) lowers elsewhere. A state nobody reads back (a
library's ports: cellAudio, audren, sceAudioOut) can be lowered whole.

## Resampling

The last stage takes a stream from the state's rate IN to the host's OUT
(`aud-rs-feed`; the struct `aud-rs`). Output frame k sits at input
position k * IN / OUT. At equal rates every rule is the identity. The
state starts with silence before its first frame. Each side is its own
channel with the same rule.

* **hold**: the accumulator rule. Each input frame adds OUT to a sum;
  while the sum reaches IN, IN is taken off and the input frame goes out.
  No look-ahead. This is the rule the PS1 and the Game Boy had before the
  audio state, and the one a held level (the Game Boy's channels, sampled
  at the output's instants over the dot clock: `aud-rs-hold-ticks`) needs.
* The others keep a history of 8 frames (x_n the newest) and POS, the next
  output's place after frame n-1 in 1/OUT of a frame: while POS < OUT an
  output is made, then POS += IN; after the frame, POS -= OUT.
  * **nearest**: x_n when 2 POS >= OUT, else x_(n-1). One frame late.
  * **linear**: x_(n-1) + floor((x_n - x_(n-1)) * POS / OUT). One frame late.
  * **gauss-spu**: the PS SPU's 4-point Gaussian ([PSXSPX] "4-Point
    Gaussian Interpolation", `aud-gauss4`: each of the four products
    floored / 32768, then summed) of x_(n-3)..x_n at the phase
    floor(256 POS / OUT). Two frames late. Its table sums to about 32640:
    a constant comes out 0.4% low, as on the SPU.
  * **sinc**: 8 taps of phase floor(256 POS / OUT) over x_(n-7)..x_n,
    summed in 64 bits, floored / 32768. The taps are a Blackman-windowed
    sinc ([SMITH-DSP]) centred between taps 3 and 4, each phase scaled to
    sum to 32768 exactly (the rounding's rest on its largest tap), baked
    at transpile time. Its cut-off is the input's Nyquist: it is for
    upsampling, and a host that downsamples with it aliases. Four frames
    late.
  * linear, gauss-spu and sinc saturate to 16 bits.

The delays are whole input frames; a host that lowers the stage to a
resampler of its own (SDL's, no delay) is compared after the same delay.

## The output: the host's ring

`src/lib/audout.lisp`. The host chooses the output: its rate, its ring of
stereo frames, their sample format and the ring's period. The mixer writes
each frame straight into the ring where the host plays it from, in the
host's format: no pass converts it after.

The ring's formats: `s16le` (the default), `s16be`, `s8` and `u8` (an
8-bit card's: a Sound Blaster's 8-bit DMA). The mixer makes s16; the 8-bit
formats take its high byte, floored (`aud-s16-s8`: x >> 8; `aud-s16-u8`:
(x >> 8) + 128, silence 128). A host that asks for another format gets
s16le, said once. `lib_audout` checks every sample of each format.

| Host function | What |
|---|---|
| `host-audio-info what` | 0 the ring's rate (after the open), 1 the ring's frames, 2 a period's frames, 3 the channels (2), 4 the resampling rule the host asks for (255: none, so the machine's own: `aout-rule`; `--audio-resample` unset), 5 the ring's sample format (a code of `aud-format`), 6 1 when the host paces the machine |
| `host-audio-open ea rate` | the mixer offers a ring at guest EA and says its own rate (0: none) -> the guest address of the ring it must write: EA, or the host's own buffer mapped into the guest's space; 0: no output (the audio off). A host that keeps the ring is offered 0 and answers 1 |
| `host-audio-begin at frames` | a host that keeps the ring: the period whose first frame in the ring is AT starts; the host takes its buffer for it (the device's); it never waits: the wait for room is `host-audio-wait`'s |
| `host-audio-commit ea frames end` | a period is written: from now it is the host's -> the frames the host has given back (played or dropped), in all |
| `host-audio-played` | -> the same, asked again |
| `host-audio-wait frames` | a host that paces: return when it has given back FRAMES frames in all -> the frames given back |
| `host-audio-store i l r` | a host that keeps the ring: the stereo s16 frame L R into frame I of the period begun, in the device's format and layout; inline in the resolute's header |

A host whose device's buffers cannot be in guest memory keeps the ring
itself. The device or the server gives its buffers, at addresses it
chooses, a period at a time: ASIO's driver (a buffer a channel), ALSA's
`snd_pcm_mmap_begin`, PulseAudio's `pa_stream_begin_write`, a dequeued
PipeWire buffer. Such a host is "store" in the host table of
`cmake/switch.cmake`, and the build has the switch `audio-store`: one
mechanism for all of them, chosen when the kit is built (no run-time
test). The mixer allocates no ring; `host-audio-open` is offered EA 0 and
answers 1. At the start of each period (after the wait, and when the
period is not dropped) the mixer calls `host-audio-begin`: the host takes
its buffer for the period. Each frame goes to `host-audio-store` by its
place in the period, which writes it in the device's sample format and
layout straight into that buffer: inline (the resolute's header; the unix
resolute's `pcmput.h`), so the mixer's write is a store, not a call, and
nothing is copied. `host-audio-commit` gives the period to the host (its
EA is the period's first frame in the ring). Formats 5 and channels 3 are
the host's own business. `lib_audout_store` runs the reference host that
way (the frames those of the s16le ring, at once and paced),
`lower_audstore` the lowered C with a test header's begin and store.

Ownership: the period being filled is the mixer's; a committed one is the
host's until the frames it gave back pass it. The mixer starts a period
only where the host gave it back. Else the ring is full (the machine ran
ahead of the device). Then:

* **A host that is a real card paces the machine** (`host-audio-info 6`
  is 1): the mixer waits (`host-audio-wait`) until the card gives the
  period back, and drops nothing. The machine then runs at the card's
  speed. This is the rule for every host whose device reads the ring
  itself (a Sound Blaster's DMA, an OSS or ALSA buffer mapped into
  memory). Most machines do not run faster than real time, so the wait
  is short or never happens; when the machine is faster, the card is its
  clock.
* **A host behind an OS mixer does not pace** (0: the unix resolute with
  SDL 3, win32): the machine keeps the run's own pace, and that period's
  frames are dropped, counted and said once (`audio: the ring was full`).

So the mixer runs at most the ring's frames ahead of the device.

### Pacing

The wait for the device is a build option, `XSPE_AUDIO_PACE`
(`cmake/switch.cmake`):

* `device`: as above. A host whose device paces makes the machine wait in
  `host-audio-wait`. The default when `XSPE_ENABLE_TESTING` is OFF.
* `free`: no wait is compiled (the switch `audio-free`: the mixer has no
  call to `aout-wait`; the unix resolute's `CTIL_AUDIO_PACE_FREE`). A full
  ring drops the period, as with an OS mixer; `host-audio-info` 6 is 0. A
  device host opens its device only when `--audio` names it; else the
  kit writes `--audio-out` alone. A host that keeps the ring and has no
  room for a period stores it in a period of the resolute's own, drops
  it, and says the count at the exit. The default when
  `XSPE_ENABLE_TESTING` is ON: the tests' kits (the build folder's own
  kit, which the `run_*` and `auto_*` tests use, and the DOS kits of
  `tests/doskit.cmake`) run at the machine's speed and never wait for a
  sound card.

The tests about pacing need `device`: `nes_pcm_bits` (nothing dropped
because the mixer waits) runs only in such a build, and says it is
skipped in a free build. `lib_audout_free` runs the reference with no
wait (a host that paces, and a card: the periods dropped, no wait). The
DOS card tests (`dos_sbout_*`, `dos_gusout_*`) build their programs with
ctil directly, not through a kit, so they are paced as before.

`audio-put` (one 48 kHz stereo f32 frame) is the simplest stream over the
ring, for the machines not converted: its frames to s16 by `aud-f32-s16`,
then to the ring's rate by the host's rule. At 48 kHz their files are the
same as before. `host-audio-block` and `host-audio-period` stay for the
machines that give f32 blocks of their own (the PS3's ports, the PS2, the
N64, ...).

## Hosts

The audio host is chosen when the kit is built, one a build, never at run
time, as the GPU host is: `XSPE_AUDIO_HOST` (cmake/switch.cmake), whose
table says the platforms each value builds on.

| `XSPE_AUDIO_HOST` | Platforms | The host |
|---|---|---|
| `auto` (the default) | all | raw/lightweight first on native builds (FreeBSD/DragonFly `oss`, NetBSD `oss`, Linux `pipewire`/`alsa`/`tinyalsa`/`pulse`/`oss`/`sdl3`, Windows `sdl3`/`asio`, macOS `sdl3`, DOS `pcm`, Android `aaudio`/`opensles`/`tinyalsa`), widest coverage on non-native/CI builds (`oss` on FreeBSD/DragonFly, `sdl3` first on Linux/Windows/macOS/NetBSD/OpenBSD), always falling back cleanly to `none` |
| `pcm` | all | alias for the platform's PCM hosts (on DOS, runtime-detected Sound Blaster or GUS) |
| `sdl3` | unix | SDL 3's stream (`sdl3.c`): its queue, its resampler, behind the OS mixer; does not pace |
| `oss` | FreeBSD, DragonFly, Linux, NetBSD | an OSS device (`oss.c`), its buffer the ring |
| `alsa` | Linux, FreeBSD, DragonFly | an ALSA PCM (`alsa.c`), mmap'd; its buffer the ring, kept by the host |
| `pulse` | Linux, the BSDs | a PulseAudio stream (`pulse.c`), the asynchronous API; the stream's buffer the ring, kept by the host |
| `pipewire` | Linux, FreeBSD, DragonFly | a PipeWire stream (`pipewire.c`); its queued buffers the ring, kept by the host |
| `asio` | Windows | an ASIO driver (the win32 resolute's `asio.c`), its double buffers the ring, kept by the host ([ASIO](#asio)) |
| `lv2_audio` | the PS3's GameOS | a stereo port of the firmware's `cellAudio` (the lv2 resolute's `audlv2.c`): 16 blocks of floats in the program's memory, which hold the ring of 8, kept by the host |
| `sb`, `gus` | DOS | that card alone ([Synth hosts](#synth-hosts)) |
| `opl2`, `opl3`, `speaker` | DOS | a sound chip playing the audio state as partials on its voices ([Synth hosts](#synth-hosts)) |
| `aaudio` | Android 8.0 (API 26) and later, an app | an AAudio stream (`android/aaudio.c`), exclusive and low latency, MMAP NOIRQ where the HAL has it; its data callback reads the ring ([docs/android.md](android.md#audio)) |
| `opensles` | Android API 21 to 25, an app | an OpenSL ES buffer queue (`android/opensles.c`) whose buffers are the ring's periods, enqueued in place |
| `tinyalsa` | rooted Android (every level), Linux | an ALSA PCM on the kernel's ioctls alone (`unix/tinyalsa.c`), no alsa-lib; the PCM's buffer mapped as the ring |
| `none` | all | no device: `--audio-out`'s file alone |

Only the chosen host's file is compiled into the kit (`CTIL_AUDIO_<HOST>`),
and the unix resolute calls its functions by name with no indirection
(`tools/ctil/resolute/unix/pcmhost.h`: `PCM(open)` is `alsa_open` in an
ALSA build; the win32 resolute's ASIO host is compiled in the same way,
under its CTIL_AUDIO_ASIO); SDL 3's device code is left out of a build whose host is
another (its window stays; its converter, which `--audio-mix os` with
`--audio-out` uses, too). A host the platform or the build lacks (its
library, its header) is refused when the build is configured, never
swapped for another. A library that pkg-config finds counts only when a
program for the target compiles and links with it (`cmake/switch.cmake`,
`xspe_lib_usable`): in a cross build, pkg-config can find the build
machine's library. The `audio_<host>_*` tests are built only for a host
that is available so. At run time `--audio none` turns the sound off,
`--audio-out` writes a file instead of playing, and `--audio` naming the
build's host plays and writes the file both (a check); `--audio-dev`
names the host's device. The switches `audio-sdl3`, `audio-oss`,
`audio-alsa`, `audio-pulse`, `audio-pipewire`, `audio-asio` and `audio-none` tell the
builds apart in `gen/build.lisp`; `audio-store` is on for the hosts that
keep the ring (alsa, pulse, pipewire, asio, lv2_audio), and `audio-free` in a build
with no wait ([Pacing](#pacing)).

Every device host (OSS, ALSA, PulseAudio, PipeWire) paces the machine
(`host-audio-info` 6 is 1, in a build with `XSPE_AUDIO_PACE=device`) and
drops nothing; each says what it was
granted, counts its underruns and says them at the exit, and gives the
same answers to the same calls, so the resolute's audio code is one.

* **The reference** (the default, `--audio-mix ref`): the rules above,
  run by the mixer on the machine's thread, into the ring at
  `--audio-rate`. The unix resolute writes each period from the ring to
  `--audio-out`, or hands it to SDL 3 by reference
  (`SDL_PutAudioStreamDataNoCopy`, [SDL3AUDIO]): SDL gives it back through
  its callback when the device has taken it. In the ctil evaluator (the
  tests) the reference host hashes each period (`*ref-aout-hash*`).
  The per-sample loops are written as loops over voices and frames
  (`dotimes`, `aud-rs-feed`). None of them is an independent loop yet
  (ctil's `(declare (independent))`, [ctil.md](ctil.md), "Independent
  loops", which the software rasterizer's work added): the resampler
  carries a history from frame to frame, a PS SPU voice's pitch reads the
  voice before it, a sum is a reduction. The next step is a period at a
  time: output frame k of a period from the input positions k * IN / OUT
  directly, each frame independent (lanes), and a chip's voices into
  per-voice rows summed after (workers), where no voice reads another.
* **SDL 3's mixer** (`--audio-mix os`): the ring is at the machine's own
  rate (`host-audio-open`'s RATE: the PS1's 44100, `audio-put`'s 48000), so
  the reference does not resample, and SDL's stream converts it to the
  device's format and rate, its resampler in place of the rule. With
  `--audio-out`, an SDL stream with no device converts it to
  `--audio-rate` into the file (the cross-verification's second host). A
  machine with no rate of its own (the Game Boy's held level) is sampled
  at `--audio-rate` by the reference in both modes. Why the OS mixer and
  not a GPU-compute mix: the voices that matter most (the PS SPU's) are
  read back by the machine sample by sample, so no host but the reference
  can render them; what a host can take is the output stage and open-loop
  streams, and an OS stream does both with no device memory to manage, on
  every platform SDL runs on. A GPU mix would add a round trip for a
  stage that is a few operations a frame.
* **OSS** (`XSPE_AUDIO_HOST=oss`, the unix resolute's `oss.c`, where
  `<sys/soundcard.h>` is: FreeBSD's sound(4) [FBSD-SOUND]): the ring IS the
  device's buffer. At the first `host-audio-info` the resolute opens
  `--audio-dev` (`/dev/dsp`) write-only and asks for fragments of
  `--audio-period` frames, `--audio-periods` of them
  (SNDCTL_DSP_SETFRAGMENT), s16le, 2 channels, and the rate:
  `--audio-rate` when it is set, else the rate the unit's vchans mix at
  (`dev.pcm.N.play.vchanrate`, read only), so the driver does not convert;
  the ring's rate, period and size are then what the driver granted
  (GETOSPACE), and a rate other than the one asked is resampled to by the
  reference. At `host-audio-open` it maps the buffer (mmap, `PROT_WRITE`,
  `MAP_SHARED`, `MAP_FIXED`) over the ring's pages in guest memory: the
  mixer allocates the ring on a 16 KiB boundary (`stage-alloc-page`) for
  this. The device starts (SETTRIGGER) when the ring is full and is
  followed by GETOPTR's ptr. It paces the machine (`host-audio-info` 6 is
  1): with the ring full the mixer waits in `host-audio-wait`, which sleeps
  for the frames still to go (a fragment's time at most) and looks again,
  and drops nothing. An underrun (the machine slower than the device, which
  in a mapped buffer never stops and plays what is there) is counted and
  said at the exit: the device's place skips whole rings to stay behind the
  mixer, and the frames between are made silence. A device that takes
  nothing for 4 rings (1 s at least) is called stopped, said, and not
  waited for again. Where the map is refused, each period is written
  (`write(2)`, blocking, which paces). With `--audio-out` each period is
  also written to the file as the device's buffer holds it (a check:
  `nes_pcm_bits`). With `--audio-mix os` the ring is at the machine's rate
  and the driver's feeder converts it.

  What sound(4) does to the stream ([FBSD-SRC]): FreeBSD 15.1 maps a vchan
  too (the soft buffer is the vchan's own), so mmap works on all four units
  here. A vchan's chain is `feeder_root -> feeder_volume`, then the vchans'
  `feeder_mixer` into the hardware's buffer; at the flat volume (0 dB, set
  at each open) feeder_volume passes the samples through, and one stream
  summed into silence is itself. At the vchans' format and rate (s16le,
  48000 Hz on all four units, `bitperfect` 0) the frames reach the
  hardware's buffer unchanged; at another rate the feeder's rate converter
  is added. `dev.pcm.N.bitperfect` (with the vchans off) would skip the
  feeders; the kit does not change it.
* **The Sound Blaster** (DOS, `tools/ctil/resolute/dos/sbhost.c`) and **the
  Gravis UltraSound** (`gushost.c`): below.
* **ALSA** (`XSPE_AUDIO_HOST=alsa`, `alsa.c`, alsa-lib's PCM API
  [ALSA-PCM]): the PCM `--audio-dev` (`default`) is opened for playback
  with mmap'd interleaved access (plain `snd_pcm_writei` where a PCM refuses
  it), the ring's format (a format the PCM refuses gives s16le), 2
  channels, the rate (`--audio-rate`, else 48000), a period of
  `--audio-period`, a whole number of periods
  (`snd_pcm_hw_params_set_periods_integer`), and a buffer of
  `--audio-periods` of them; the device starts when its buffer is full
  (the start threshold) and a wait wakes at a period free (`avail_min`).
  The host keeps the ring: ALSA's buffer is the ring. `host-audio-begin`
  takes the area `snd_pcm_mmap_begin` gives for the next period (no wait:
  `host-audio-wait` waited in `snd_pcm_wait` before), the mixer stores each frame
  there, and `host-audio-commit` is `snd_pcm_mmap_commit`: no byte moved
  by us, on every PCM. On a hw PCM (Linux, `hw:N`) that area is the
  kernel's DMA buffer; on a plugin PCM (`plug`, `dmix`, `pulse`,
  `pipewire`, and on FreeBSD alsa-plugins' OSS bridge `oss:/dev/dspN`
  [ALSA-PLUGINS], which the `default` PCM is there) it is alsa-lib's
  buffer, and the plugin's own pass follows (the OSS bridge's `write(2)`,
  as SDL's). An xrun (`-EPIPE`: the machine slower than the device) is
  recovered by `snd_pcm_recover` and counted; the device starts again
  when its buffer is full. After a recover the next begin pads with
  silence until ALSA's place is on a period again. The frames given back
  are those committed less those ALSA still holds (its buffer less
  `snd_pcm_avail_update`).
* **PulseAudio** (`XSPE_AUDIO_HOST=pulse`, `pulse.c`, libpulse's
  asynchronous API [PA-API], not `pa_simple`): a threaded main loop, a
  context on the user's server (never one spawned: `PA_CONTEXT_NOAUTOSPAWN`),
  a playback stream on the sink `--audio-dev` (the default sink) in the
  ring's format (PulseAudio has no s8: s16le for it), asked a target length
  of `--audio-period` x `--audio-periods` frames and a minimum request
  of a period with `PA_STREAM_ADJUST_LATENCY`, so the target is the whole
  latency (the server sizes the sink's buffer to it); the prebuffer is the
  default, so the stream starts full. The host keeps the ring: the
  stream's buffer is the ring, of the target's periods (the granted
  target over a period). `host-audio-begin` (no wait: `host-audio-wait`
  slept until the stream could take a period) is `pa_stream_begin_write`, which gives memory
  of the server's pool (the shared memory the server reads); the mixer
  stores the period there, and `host-audio-commit` is `pa_stream_write`
  with that same pointer, which hands the block over by reference: no copy
  by us. A block smaller than a period is refused, said, and that period
  written. The frames given back are those committed less those the
  stream holds (the target less `pa_stream_writable_size`). Underruns are
  the server's (`pa_stream_set_underflow_callback`).
* **PipeWire** (`XSPE_AUDIO_HOST=pipewire`, `pipewire.c`, `pw_stream`
  [PW-STREAM]): a thread loop and a playback stream (media.role Game, its
  target `--audio-dev` when set), connected with
  `PW_STREAM_FLAG_AUTOCONNECT | MAP_BUFFERS | RT_PROCESS`, in the ring's
  format, its `node.latency` the period over the rate, so the graph's
  quantum is the period. Its `SPA_PARAM_Buffers` asks for
  `--audio-periods` + 2 buffers of one period each; the ring is the
  buffers granted less 2 (3 at least are needed). The host keeps the
  ring, and the handoff is PipeWire's own queues: `host-audio-begin`, on
  the machine's thread, is `pw_stream_dequeue_buffer` (no wait:
  `host-audio-wait` slept until a buffer was free); the mixer stores the period in
  that buffer's memory; `host-audio-commit` sets the chunk (offset 0, the
  period's bytes, the stride) and `pw_buffer.size` and calls
  `pw_stream_queue_buffer`. The stream's header allows this: "It is also
  possible to dequeue, process and queue a buffer from a helper thread"
  [PW-STREAM]. In PipeWire 1.6.9 the two queues are single-producer
  single-consumer rings (`spa_ringbuffer`, `queue_push` and `queue_pop` in
  `src/pipewire/stream.c` [PW-SRC]), with no lock. The graph's thread takes
  queued buffers itself; the process callback is called only when it has
  none, and then it adds 1 to the underrun count (one C11 atomic): no
  lock, no system call, nothing copied on the real-time thread. The stream
  is not INACTIVE: PipeWire 1.6.9 gives the buffers only to a stream that
  runs (measured: none while paused), and the first begin needs one, so
  the graph plays silence until the first period is queued; underruns
  count from the ring's first fill. `ASYNC` is not set. The frames given
  back are those committed less those queued (`pw_stream_get_time_n`'s
  `queued`). The graph's clock (the device's, or a null sink's timer)
  paces the machine.
* **SDL 3** cannot be given a buffer to write in: SDL 3.4.16's device
  thread (`SDL_PlaybackAudioThreadIterate` in `src/audio/SDL_audio.c`
  [SDL3-SRC]) takes the device's buffer from the back end
  (`device->GetDeviceBuf`) and fills it itself, on its simple path by
  `SDL_GetAudioStreamDataAdjustGain(stream, device_buffer, ...)` from the
  stream, so the stream's data is always converted or copied once by SDL
  into that buffer. The public API gives no pointer to the device's buffer
  (`SDL_PutAudioStreamData` copies; a postmix callback sees the f32 mix
  only on the mixing path). The kit hands each period by reference
  (`SDL_PutAudioStreamDataNoCopy` [SDL3AUDIO]): no copy of ours, and SDL's
  one pass is the least there can be.
* **ASIO** (Windows, `XSPE_AUDIO_HOST=asio`, the win32 resolute's
  `asio.c`): the ring is the driver's double buffers, which the host keeps
  (the switch `audio-store`; its `host-audio-begin` does nothing, as its
  ring is one period: the half the next switch plays), and the machine is
  paced by the driver's buffer switches. [Which calls block](#which-calls-block)
  lists each host's blocking calls. [ASIO](#asio), below.
* win32 without ASIO writes the ring to `--audio-out` (no device); dos with no
  Sound Blaster (no BLASTER variable) has no output (`host-audio-open`
  answers 0).

### Which calls block

The wait and the write are separate calls. Only `host-audio-wait` waits
for the device; `host-audio-begin`, `host-audio-store` and
`host-audio-commit` never wait for room (a solver that orders host calls
can put other work before the wait, and none after it in the same
period). In a build with no wait (`XSPE_AUDIO_PACE=free`) the mixer never
calls `host-audio-wait`. A device thread of the host's own (a server's
loop, PipeWire's graph, ASIO's driver thread) is not the mixer's and is
listed apart.

| Host | `host-audio-wait` blocks on | begin | store | commit | The host's own thread |
|---|---|---|---|---|---|
| OSS (mapped) | `nanosleep` for the frames still to go (a fragment at most), then `SNDCTL_DSP_GETOPTR` | none (the ring is mapped) | a store into guest memory | none (the device starts by `SNDCTL_DSP_SETTRIGGER` when the ring is full) | none: the kernel's DMA |
| OSS (written) | the same | none | a store into guest memory | `write(2)`: blocks while the kernel's buffer is full (the only blocking write) | none |
| ALSA | `snd_pcm_wait` (poll on the PCM's descriptors), a period at most a call | `snd_pcm_avail_update` and `snd_pcm_mmap_begin`: no wait; NULL with no room | inline store into the area | `snd_pcm_mmap_commit`; on a plugin PCM the plugin's own transfer runs here (the OSS bridge: `write(2)` to the OSS device, which can block when its buffer is full) | the plugin's, if it has one |
| PulseAudio | `nanosleep` a minimum request's time, then `pa_stream_writable_size` under the threaded main loop's lock | the loop's lock, `pa_stream_writable_size`, `pa_stream_begin_write`: no wait; NULL with no room | inline store into the pool's memory | the loop's lock and `pa_stream_write` (a reference to the block, sent by the loop thread) | libpulse's loop thread (the lock is the only contact) |
| PipeWire | `nanosleep` for the frames still to go (a period at most), then `pw_stream_get_time_n` (no lock) | `pw_stream_dequeue_buffer`: lock-free, no wait; NULL with no buffer | inline store into the buffer | `pw_stream_queue_buffer`: lock-free | the graph's real-time thread: the process callback, called only with no buffer queued, adds 1 to an atomic counter; no lock, no system call |
| ASIO | `WaitForSingleObject` on the event that the driver's `bufferSwitch` sets, 20 ms a call | none (the half the next switch plays) | inline store into the driver's buffers | `ASIOOutputReady` when the driver has it | the driver's: `bufferSwitch` counts the switch (an atomic store) and sets the event |
| SDL 3 | never called (SDL does not pace) | none | a store into guest memory | `SDL_PutAudioStreamDataNoCopy` (the stream's lock) | SDL's device thread: its one pass into the device's buffer |
| Sound Blaster, GUS (DOS) | polls the 8237's DMA count (with `X_IRQ`, the card's IRQ as the period's end, IF set) | none | a store into the DMA buffer | none | none: the card's DMA |
| lv2_audio | `sys_timer_usleep` of 1 ms until the port's read index has moved far enough; a port that does not move for 200 ms is said and no longer waited for | the port's next block | two floats into it | nothing: the block counts | none (the system's audio server) |

The position poll and the wait are separate calls of each device host
(`pcmhost.h`): `taken` gives the frames given back now, with no wait;
`wait` blocks until enough are; `wait_fds` gives the descriptors that
`wait` blocks on, with their poll events, so a frame loop can put them in
one multiplexed wait (a kevent or a poll with its own deadline) with its
other events, then ask `taken`:

| Host | `wait_fds` |
|---|---|
| ALSA | `snd_pcm_poll_descriptors` (what `snd_pcm_wait` polls; on a plugin PCM, `snd_pcm_poll_descriptors_revents` tells the real event). `audio_alsa_play_*` poll them with the ring full: ready while the device plays |
| OSS, written | the device's descriptor, `POLLOUT` (room for a fragment) |
| OSS, mapped | none: a timer (the frames still to go at the rate; `GETOPTR` after it) |
| PulseAudio | none: the threaded main loop's descriptors belong to its thread, and libpulse gives no descriptor that is ready when the stream can take a request; a timer |
| PipeWire | none: a buffer comes back free on the graph's real-time thread, which signals nothing (a write to a descriptor there would be a system call on it); a timer |
| ASIO | no descriptor: a forced driver thread, its `bufferSwitch` sets a Windows event (a HANDLE for `WaitForMultipleObjects`) |

A host that keeps the ring and finds no buffer at begin after the wait
(it should not: the mixer's free count is the host's own room: ALSA's
avail, PulseAudio's writable size, PipeWire's buffers less two) stores
that period in a period of the resolute's own and writes it at commit,
blocking (one copy), said once; in a build with no wait it drops it,
counted. `audio_<host>_play_*` check that this does not happen ("0
refused").

### Copies and latency

A copy is a pass that moves samples without making them. The mixer's
write into the ring makes them, so it is not counted; the device's DMA is
the hardware's.

| Path | Copies, machine to speaker | Latency (frames, at most) |
|---|---|---|
| before: `audio-put` / `host-audio-block` to SDL | 4: the f32 staging block, the f32 mix, the s16 block, SDL's queue (then SDL's pass into the device buffer) | SDL's queue, up to 200 ms (9600 at 48 kHz), plus the device's buffer |
| reference, `--audio-out` | 0 (`fwrite` from the ring) | none: a period is written when it ends |
| reference, SDL 3 | 0 of ours; SDL's one pass from the ring into the device's buffer (its conversion; SDL 3.4.16 gives no way to write the device's buffer: [Hosts](#hosts)) | the ring: `--audio-period` x `--audio-periods` (2048, 42.7 ms at 48 kHz, by default), plus the device's buffer. Measured on pcm2 with SDL's dsp driver: SDL's channel 2 x 4096 bytes, 1181 frames in it on average and 512 in the hardware's buffer (35 ms in the kernel), after what SDL queues (not measured: up to the ring) |
| SDL 3's mixer (`os`) | the same: SDL resamples in its one pass | the same, at the machine's rate (2048 at 44.1 kHz: 46.4 ms) |
| reference, OSS mapped (`XSPE_AUDIO_HOST=oss`) | 0: the mixer writes the device's buffer (the kernel's vchan mixer then reads it into the hardware's buffer: the driver's pass, as SDL's) | the ring, which the mixer keeps nearly full while it waits, plus the hardware's buffer. Measured on pcm2 (the NES kit, /dev/sndstat): 1792 + 512 frames, 48 ms, with the default ring; 768 + 512, 26.7 ms, with `--audio-periods 4` |
| reference, OSS written (the map refused; a ring smaller than a page) | 1: `write(2)` into the kernel's soft buffer | the same: GETODELAY 38 ms on average with the default ring (`audio_oss_play_write`); 470 + 512 frames, 20.5 ms, with 4 x 128 frames, where the driver counted an underrun under load |
| reference, ALSA, hw PCM (Linux) | 0: the mixer stores into the device's DMA buffer (`snd_pcm_mmap_begin`'s area) | ALSA's buffer (the ring) plus the codec's FIFO; *not measured: no ALSA hardware on the FreeBSD host* |
| reference, ALSA, a plugin PCM | 0 of ours: the mixer stores into alsa-lib's buffer (`snd_pcm_mmap_begin`'s area); then the plugin's own pass | `snd_pcm_delay`, which counts ALSA's buffer (the ring). Measured through the OSS bridge on pcm2 (`audio_alsa_play_*`, silence, a second): 256 x 4 frames: 16.7 to 21.3 ms; 128 x 4: 18.2 to 19.2 ms (the bridge keeps 1024 frames in the OSS buffer at the least). Before (a ring of 2 periods in guest memory, copied once): 27.4 and 23.5 ms |
| reference, PulseAudio | 0: the mixer stores into the server's pool (`pa_stream_begin_write`), handed over by reference | `pa_stream_get_latency` (the stream's buffer, which is the ring, and the sink's). Measured on a null sink of a user server (`audio_pulse_play_*`): 256 x 4: 13.1 ms (the server granted a target of 768 frames for 1024); 128 x 4: 9.3 ms. Before (2 periods in guest memory, copied once): 24.4 and 14.6 ms |
| reference, PipeWire | 0: the mixer stores into a dequeued buffer, queued as it is | the queued buffers (the ring) plus the graph's (`pw_stream_get_time_n`'s delay: 0 on a null sink, which has no device). Measured on a null sink (`audio_pipewire_play_*`): 256 x 4: 20.4 to 21.2 ms; 128 x 4: 10.3 to 10.7 ms; the same as before (a ring in guest memory copied in the process callback: 20.9 and 10.5 ms). Underruns on a loaded machine (load 8 to 10: the waiting thread's sleeps run late), as before |
| ASIO (win32) | 0: the mixer writes the driver's buffers, in the driver's format, one a channel (`host-audio-store`, inline) | two buffers: the period being filled and the one sounding (the driver's `getLatencies` output latency, said at the open: one buffer when it writes to its DMA buffer directly; the stub driver of the tests, 1024 frames: 21.3 ms at 48 kHz) |
| win32, `--audio-out` | 1 (through `host_mem_read8`: the resolute has no pointer into guest memory) | none |
| Sound Blaster (DOS) | 0: the mixer writes the DMA buffer (X_DMAMAP), in the card's format | the ring: 4096 frames (93 ms at 44100 Hz) |
| GUS (DOS) | 0 by the CPU: the mixer writes the DMA buffer; the GF1's DMA copies each period to DRAM | the ring: 4096 frames (93 ms at 44100 Hz) |

What ran, and where. On the FreeBSD 15.1 host: `audio_alsa_*` through
alsa-plugins' OSS bridge on pcm2 (`oss:/dev/dsp2`), `audio_pulse_*` against
a user pulseaudio 17.0 with a null sink, `audio_pipewire_*` against a user
pipewire 1.6.9 and wireplumber 0.5.17 (the `policy` profile, no hardware
monitors) with a null sink, the servers' runtime directory under `~/.cache`.
`nes_pcm_bits` in a NES kit of each host: the frames as the host took them
are the reference's, bit for bit. The pace of that kit over 5 s of a tone
(300 frames, `--deterministic`; with no audio it runs at 690 frames a
second): OSS and ALSA 4.94 to 5.09 s, PipeWire 4.97 s; PulseAudio 5.05 s on
a fresh server, 6.9 s after its null sink went idle (it sleeps at a 2 s
latency and takes nothing for up to 2 s before it lowers it for the new
stream: why a server has ten seconds before it is called stopped); SDL 3
0.54 s, unpaced, periods dropped. ALSA's hw path (the mixer storing into the
device's DMA buffer) is Linux's: compiled here, never run. After the
change to one store mechanism (the hosts that keep the ring), on
2026-12-09: `nes_pcm_bits` passed again in a paced NES kit
(`XSPE_AUDIO_PACE=device`) of each of `oss`, `alsa` (`oss:/dev/dsp2`),
`pulse` and `pipewire` (95232 bytes each, the reference's); the
`audio_*_play_*` latencies above were measured again; the 5 s pace of the
kit was not measured again. ASIO: `audio_asio_build` and `lower_audstore`
passed; its wine tests (`audio_asio_play_*`, `audio_asio_kit`) were not
run (no wine prefix configured).

### ASIO

`tools/ctil/resolute/win32/asio.c`, `asio.h` and `asioput.h`: ASIO 2
([ASIO-SDK]) hosted in plain C, with no C++ and none of the SDK's host
classes. Built with `XSPE_AUDIO_HOST=asio` (Windows only; its row of
`cmake/switch.cmake`'s table, CTIL_AUDIO_ASIO), and then the only audio host compiled in; which driver
is a run-time setting within it (`--asio-driver`).

* The licence. Steinberg's SDK has been dual-licensed since 2.3.4
  (2025-10-15): its proprietary licence, or the GPL version 3 ([ASIO-SDK]'s
  `LICENSE.txt`, [ASIO-PR]). xspe is GPL-3.0-or-later, so the SDK's facts may
  be used under the GPLv3. They are written here as our own declarations,
  with the SDK cited, and no SDK file is copied into the tree: the SDK's
  files are GPL-3.0 only, and one of them in the tree would make every
  build with it GPL-3.0 only, where the tree is GPL-3.0-or-later; and the
  host needs only facts (a vtable's order, structures, codes), which a few
  lines of our own C hold. The ASIO name is used only to name the
  interface; no logo.
* The drivers are the keys of `HKEY_LOCAL_MACHINE\SOFTWARE\ASIO`, each
  with its `CLSID` (a 32-bit build on 64-bit Windows reads the 32-bit view,
  where 32-bit drivers register). After `CoInitialize`, the one chosen is
  made by `CoCreateInstance` with its CLSID as both the class and the
  interface (a driver answers its own CLSID as IASIO's IID), and called
  through a struct of function pointers in IASIO's vtable order: IUnknown's
  three, then `init` to `outputReady` (`asio.h`).
* Calling conventions. On x86-64 Windows there is one. On 32-bit x86
  IASIO's own methods are C++ virtual functions declared without
  STDMETHODCALLTYPE, so `__thiscall` (this in ECX, callee pops), and
  IUnknown's `__stdcall`; clang and gcc take `__attribute__((thiscall))` on
  a function pointer type (`ASIO_THISCALL`), so no shim is needed with
  them. MSVC's C has no thiscall pointer: an MSVC build would need a thunk
  a method (a few instructions moving the first argument into ECX). The
  callbacks (`ASIOCallbacks`) are plain C (cdecl).
* The open: `init` (the desktop window as the system handle),
  `getChannels`, the rate (`--audio-rate` when `canSampleRate` and
  `setSampleRate` take it, else the driver's own, else 48000 or 44100), the
  buffer size (`--audio-period` within `getBufferSize`'s minimum,
  maximum and granularity, -1 meaning powers of two; else the preferred),
  `getChannelInfo` for the first two outputs' sample type, `createBuffers`
  on those two (one, on a mono device: (L + R) / 2 floored, as the mixer's
  mono ring), both halves made silence, `outputReady` once (ASE_OK: the
  driver takes it, and it is called at each period's end), `getLatencies`.
  What was granted is said: `audio: ASIO granted "<driver>" (<its name>,
  version N): 2 of M outputs, Int32LSB, 48000 Hz, buffers of 512 frames (64
  to 4096, preferred 256, granularity -1), output latency 512 frames (10.7
  ms), outputReady`, as the OSS host says its own.
* The sample types written: Int16LSB, Int24LSB (3 bytes), Int32LSB,
  Float32LSB, Float64LSB and Int32LSB16/18/20/24 (`asioput.h`): the s16
  sample at the top of the integer's width, the floats x / 32768 (exact).
  The MSB types (big-endian; no Windows driver gives them) and DSD are
  refused by name.
* The ring. The driver allocates its buffers, and nothing maps them into
  guest memory, where the mixer writes rings; so the host keeps the ring
  itself (`host-audio-info` 7 is 1: [The output](#the-output-the-hosts-ring)),
  and the mixer gives each frame to `host-audio-store`, inline in the kit
  (`win32.h`, `asioput.h`): a switch on the channel's type and one store
  into the driver's buffer. The mixer's ring is one period (the buffer
  size). Its period k goes to the half of request k: request 0 is half B
  (1), which the host fills before `start` as the SDK's scheme has it
  (`start` is called when that period is committed), and request r is the
  r-th buffer switch, whose half is (r - 1) & 1. The driver's thread only
  counts its switches and wakes the writer (an event); the mixer may fill a
  period when its request has come, and waits for the switch otherwise:
  the switches pace the machine (`host-audio-info` 6 is 1), the latency is
  the two halves.
* A period committed after its half began to sound (the next switch came
  first) is an underrun: counted, said at the exit, and the next period
  goes to the latest request, so the writer is behind by no more than that
  half. Under a non-real-time writer a period finished between the switch
  and its callback is lost unseen: the count is a floor.
* `asioMessage`: kAsioSelectorSupported says yes to the selectors below;
  kAsioEngineVersion is 2; kAsioResetRequest (1) closes and opens the driver
  again on the writer's thread, as before (a driver that comes back with
  another size, rate or channels stops the audio, said: the ring's size is
  the mixer's for the run); kAsioBufferSizeChange answers 0 (the SDK's way
  to ask the driver for a reset instead); kAsioResyncRequest (1) moves the
  next period to the latest request; kAsioLatenciesChanged (1) reads them
  again and says them; kAsioSupportsTimeInfo is 1, `bufferSwitchTimeInfo`
  being `bufferSwitch` here (the time is not read); kAsioOverload is
  counted. `sampleRateDidChange` is said (the ring keeps its rate).
* A driver that stops switching for 4 rings (1 s at least) is called
  stopped, said, and not waited for again. At the exit the driver is
  stopped, its buffers disposed and it is released.
* The f32 blocks of the machines not on the audio state yet
  (`host-audio-block`) are not played by this host (said once).
* Tests (`tests/audio/tests.cmake`, no kit, on FreeBSD through [WINE]):
  `tests/audio/asio.c` drives `asio.c` as the mixer does, and
  `tests/audio/asiostub.c` is an ASIO driver of our own (a COM in-process
  server: a class a sample type, registered by `regsvr32`; its timer
  thread switches at the buffer's rate and plays each half that begins to
  sound into a file). `audio_asio_play_<type>`: 300 periods of 1024 frames
  of a signal of our own in Int16LSB, Int24LSB, Int32LSB, Float32LSB,
  Int32LSB24 and Float64LSB, compared byte for byte with the signal in the
  type, period by period, in order (under wine at most 1 in 20 may be lost
  to a late writer; measured: none or a few in 300), and the time within
  the periods' (100 %); `_mono`, `_noready`, `_reset` (the driver asks for
  a reset at its 50th switch: opened again, the stream goes on), `_stall`.
  `audio_asio_kit`: the mixer itself, lowered by ctil with the win32
  resolute and this host (`tests/audio/asiokit.lisp`, 2 s of
  `audio-put`), built by winegcc and run on the stub in Int24LSB: each
  period played is the unix resolute's ring's (`--audio-out`), in order
  (measured: 187 of 187).
  Checked once by hand, not in the tests: Steinberg's own sample driver
  (`driver/asiosample` of [ASIO-SDK], C++, built with wineg++ outside the
  tree) hosted by `asio.c`, x86-64 and 32-bit x86 (thiscall), 200 periods
  paced, so the vtable's order and the conventions are the SDK's and not
  only our stub's; and the 32-bit host against the 32-bit stub. No real
  device or vendor driver was tried.

### The Sound Blaster 16

`tools/ctil/resolute/dos/sbhost.c`, over the host's ISA layer (`isa.c`:
port I/O, the 8237 pair, the 8259s' masks). The card is the BLASTER
variable's; its DSP version chooses the mode ([SB16HW], *unverified*):

* 4.xx: 16-bit signed stereo at 44100 Hz on the 16-bit channel (41h, then
  B6h with mode 30h); 3.xx (the Pro): 8-bit unsigned stereo, high-speed
  auto-initialised (the mixer's 0Eh bit 1, time constant 234: 22727 Hz);
  2.01 and up: 8-bit unsigned mono, high-speed (time constant 233: 43478
  Hz); 1.xx is refused by name (no auto-initialised DMA).
* `host-audio-info` 5 is the card's format: `s16le` on the SB16, `u8` on
  the 8-bit cards; 3 is 1 on the mono 2.0 (the mixer then writes (L + R) /
  2, floored). The ring is 4096 frames of the loader's X_DMABUF in periods
  of 1024, played by auto-initialised DMA. At `host-audio-open` the loader
  maps the DMA buffer's frames over the mixer's ring (X_DMAMAP, whole
  pages), so the mixer writes the card's samples into the DMA buffer: no
  copy. (A loader without X_DMAMAP: each period is copied in, and said.)
* The card's IRQ paces: the loader's X_IRQ opens it (IRQ 3-7) and its stub
  reads the card's acknowledge port (2xFh for 16-bit DMA, 2xEh for 8-bit),
  counts and sends the EOI; `host-audio-wait` sets IF and waits for the
  count to move (X_IRQN), then reads the DMA count for the frames played.
  The DMA count is the stall guard (and paces when X_IRQ refuses: IRQ 2, 9
  or 10 a card on the slave 8259, not opened yet). BLASTER's I must be the
  card's IRQ (86Box's Pro v2 is on 7, the SB16 and 2.0 on 5).
* The Pro's stereo: one byte of silence by single-cycle DMA (14h) before
  the stereo transfer, so the ring's first byte goes left (*unverified*
  until a real Pro is tested).
* The card paces (`host-audio-info` 6 is 1): with the ring full the mixer
  calls `host-audio-wait`, which waits until the card has played the
  frames asked (above: the IRQ, then the DMA count). No period is
  dropped; the card starts at the first wait, so the latency is the ring.
  A card that overtakes the mixer plays old frames again, counted as an
  underrun.
* `dos_sbout_sb16`, `_sbprov2`, `_sb20` (86Box, its card muted): 2 s of a
  square wave, no frame dropped, the time taken within 10 % of the frames'
  time at the card's rate. What the card plays is not compared (86Box gives
  no recording here).

### The Gravis UltraSound

`tools/ctil/resolute/dos/gushost.c`, for a classic GF1. `dosaud.c` takes
it when the ULTRASND variable (base, play DMA, record DMA, GF1 IRQ, MIDI
IRQ) names a card whose DRAM answers, else the Sound Blaster. The
registers, the latches, the reset and the DRAM DMA are [GUS-SDK]'s.

* 14 voices: 617400 / 14 = 44100 Hz. The ring (4096 frames, s16le
  stereo, `host-audio-info` 5 `s16le`) is at DRAM 0. Voice 0 plays it from
  sample 0 and voice 1 from sample 1, both looped at the frequency control
  2.0, so each takes every other sample: its own channel's, panned 0 and
  15. At an integer frequency control the samples are taken, not
  interpolated ([86BOX] interpolates below 1.0 only; *unverified* on a real
  GF1).
* Each committed period goes into DRAM by the GF1's DMA from the 8237,
  single-cycle, from the ISA DMA buffer, which the loader maps over the
  mixer's ring (X_DMAMAP): the mixer writes it there, the card copies.
* Voice 2, silent, loops over one period with its wave IRQ: the card's IRQ
  at each period's end. X_IRQ's stub writes 8Fh to 3X3 and reads 3X5,
  which clears it; `host-audio-wait` waits for the count, then reads voice
  0's accumulator for the frames played (the stall guard as the Sound
  Blaster's).
* `dos_gusout` (86Box's GUS, muted, ULTRASND=220,1,1,5,5): the program of
  `dos_sbout_*`; 40 IRQs in 2 s, no frame dropped, paced.

### A real OPL

A machine's OPL can play on the host's own chip instead of the reference:
`host-synth-open` (1 when the host has a chip for the model, reset), then
each register write the program makes goes to `host-synth-write` with the
output frame it belongs to (`aout-pos`). The machine chooses the one OPL
(`opl-use-host`: on the q35, the AdLib's, else the Sound Blaster's); that
chip's samples are then silence in the mix, its timers and status still
the description's (the timers' registers 2-4 are not sent).

On DOS (`tools/ctil/resolute/dos/oplhost.c`) the chip is the one at 388h,
found by its timer 1 and told apart by its status bits 2:1 ([ADLIBPG],
[86BOX]); a YMF262 plays either model, a YM3812 the YM3812 only. A write
is kept until the card plays its frame (each poll of the frames played
makes those due), so the FM and the PCM made at the same machine time
sound together, both a ring late. With no card output, a write is made at
once. The other hosts have no chip (`host-synth-open` is 0). `dos_fmout_sb16`
and `_sb20`: the YMF262 and the YM3812 found, a note's writes kept until
played. What the chip plays is not compared.

### Synth hosts

A synth host is a sound chip that plays voices, not samples: an OPL2, an
OPL3 or the PC speaker. The build chooses the audio host, not the run:

| `XSPE_AUDIO_HOST` | The host | Platforms |
|---|---|---|
| `pcm` (the default) | a ring of samples: the OS's mixer; on DOS a GUS or a Sound Blaster, the one found | all |
| `sb` | a Sound Blaster (by `BLASTER`) alone | DOS |
| `gus` | a Gravis UltraSound (by `ULTRASND`) alone | DOS |
| `opl2` | an OPL2 (or an OPL3) at 388h | DOS |
| `opl3` | an OPL3 at 388h | DOS |
| `speaker` | the PC speaker (the 8254's channel 2) | DOS |
| `none` | no output | all |

`cmake/switch.cmake` makes the switches `audio-synth` (a chip) and
`audio-opl2`, `audio-opl3`, `audio-speaker` or `audio-none`. Only the
chosen chip's tables, solver and writer are in the kit: there is no
dispatch over chips at run time, and `aout-synth-chip` is a constant. On
DOS the build compiles only that host's files
(`tools/dosload/dosprog.cmake` `dos_audio`). In a `pcm` build the GUS or
the Sound Blaster is still chosen by detection: a test of one variable in
each host call, nothing in the mixer's loop; an `sb` or `gus` build has
that card's code alone. At start the host finds the
chip and its ports. When it does not have the chip the build is for (an
`opl3` build on an AdLib), the run says so and has no audio.

**The chips as data.** `src/lib/synchip.lisp` describes each chip once
(`defsynth`): its voices, the frequency of a pitch code (an OPL's block and
F-number, f = fnum × 49716 / 2^(20 − block) [YMF262]; the speaker's
divisor, 1193182 / divisor Hz [8254]), its level codes in dB, its patches,
the cost of a write, the analysis's bin count and its register writes. At
build time it gives:

* a pitch table: for each 1/16 semitone of MIDI 0-127, the code nearest in
  cents (bisection in each monotonic range), none beyond 50 cents;
* a level table: for each quarter dB of attenuation, the nearest level code;
* for the OPLs, a patch for each instrument class (sine, piano, organ,
  strings, bass, brass, flute, pluck): an exhaustive search over the
  modulator's multiple (1-8), the connection and the modulator's level,
  for the 2-op spectrum (Bessel functions J_n(β), β = 25.06 rad at level 0
  [NUKED-OPL3], 0.75 dB a step) nearest the class's harmonics; the
  envelope rates nearest the class's times (the YM3812's rate times,
  *unverified*).

The patch search is exhaustive over its whole grid (8 multiples, 2
connections, 8 levels: 128 candidates a class), so its choice is the
optimum of its distance on that grid; no solver can do better on the same
question, and a SAT or e-graph search would only find the same argmin.

The tables are proved, not sampled (`tests/lib/synprove.lisp`,
`lib_synprove_opl2`, `_opl3`, `_spkr`): each table becomes an expression
of its index, the description gives its law as an integer expression
(`:key`, in proportion to the frequency or its inverse; `:level-q`), and
`src/isel/prove.lisp` (SAT) proves for every index and code that the
pitch table rises, that each playable pitch's code is within 50 cents,
that no code is within 50 cents of an unplayable pitch, that the level
table rises and that each level code is the nearest. (The nearest pitch
code is not proved: its distance in cents is a logarithm.) The
completeness proof found that the speaker's divisor 65535 was the table's
"none"; the divisors stop at 65534. `tests/lib/synth.lisp` (`lib_synth_*`)
checks the same against the floating-point law.

**The partials.** The solver's input is a set of partials: a pitch, an
attenuation, a source and an instrument class. A machine's keynote voices
(`src/core/audio/audwt.lisp`) give them directly (`aout-synth-notes`: one partial
a keyed voice, a key-on when its ADSR enters its attack). The mixed PCM
gives them by analysis: in a synth build `aout-frame` writes no samples and
gives each frame to the analysis: 16 frames summed (2756.25 Hz), Goertzel
resonators on the semitones from A3 (32 by default, to E6) over blocks of
128 (46 ms), in 32-bit arithmetic; a block's peaks within 12 dB of the
loudest and above −40 dB, at most 4, are sine partials. A machine's own
OPL on an OPL host is forwarded to the chip instead (`opl-use-host`), and
the solver gives the chip up (`syn-release`).

**The solve** (`syn-solve`, at each block and each `aout-synth-notes`) is
greedy and table-driven: the partials ranked by attenuation plus an offset
(a new key-on, a partial a voice plays, the rest), as many as the chip has
voices. The offsets are the chip's, chosen at build time
(`syn-pick-weights`): the argmin over a grid of a cost on a build-time
scene of random notes, solved as the solve does (the amplitude of each
partial not played, 4 times for a note that misses its onset, and the
time of a voice's writes when it changes source). For the speaker (one
voice) it gives a new note 12 dB of priority and no stickiness: the
loudest note plays, a new one when it is within 12 dB. For 9 and 18 voices,
a playing partial keeps its voice ahead of a new one. A voice keeps its
source; the other partials take the free voices, then those keyed
longest; a voice without a partial is keyed off. A register is written
only when its value changes, at most the chip's budget a solve (2 ms of
its writes). Each write goes to `host-synth-write` with its output frame,
and the host makes it when its clock reaches that frame.

**On DOS** (`tools/ctil/resolute/dos/synhost.c`) the ring has no card: the
clock paces it, 44100 frames a second from the first wait, never ahead of
the frames committed. The OPLs' writes go through `oplhost.c`; the
speaker's are 43h B6h, 42h low and high (the divisor), and port 61h bits
0-1 (on or off; off when the run ends).

**The analysis's cost.** On 86Box's i486DX2-66 (the Intel Classic/PCI,
dynarec), 1 s of frames through the analysis takes 114 ms of the CPU
(`tests/dos/gcost.lisp`: 183 ms against 69 ms for the same loop without
it), about 11%. The first version (64-bit products, 36 bins at 5512.5 Hz)
took 91%. A chip's `:bins` sets its bin count; the cost is in proportion.
To measure it, build `tests/dos/gcost.lisp` as `dos_synout_opl2` is built,
with it in place of `synout.lisp` (`tests/doscmp.cmake -DACCEPT=ON`, the
output to a file of one's own).

Tests: `lib_synth_*` (the writes for a keynote sequence, a 440 Hz sine, a
440 + 659 Hz chord and silence on each chip); `dos_synout_opl2` (an
`opl2` build on an AdLib alone), `_opl3` (on the SB16's OPL3), `_opl3ad`
(an `opl3` build refused on an AdLib), `_spkr` (a `speaker` build with no
card), in 86Box: the writes kept until their frame, then made, and the
clock's pacing; `dos_sbout_sbonly` and `dos_gusout_gusonly` (an `sb` and
a `gus` build), `dos_sbout_none` (a `none` build: no output);
`doskit_opl2`, `_opl3`, `_speaker` (label `kit`): the N64's
DOS kit built for each chip (`XSPE_KIT_GATE` the command that holds a
build slot).

## A guest's buffer played in place

Where a machine's PCM is already in guest memory in a format the host
takes (the N64's AI: s16 big-endian stereo at the AI's rate; the PS3's
cellAudio ports), the host can play it from there with no copy
(`SDL_PutAudioStreamDataNoCopy` with SDL's format `SDL_AUDIO_S16BE`, the
rate the AI's). The conditions:

* the format is one the host's device or stream takes (width, order,
  channels, rate), and the frames are whole frames (4-byte aligned for
  stereo s16);
* the host gives the buffer back before the guest may write it again. The
  machine says when that is (the N64's AI: when the next buffer starts and
  its interrupt is raised; cellAudio: the port's read index passing the
  block), so the host's queue must be shorter than the machine's own
  buffering. A host that holds it longer (SDL's queue plus the device's
  buffer, against the AI's two buffers) cannot, and the stream goes
  through the ring: one pass, which is its conversion to the ring's rate;
* no effect of the state applies to it after the stream (else the ring's
  pass makes it).

Not built, and why. The N64's AI raises its interrupt when a buffer
starts; the game may then write any buffer that is not playing or
queued, and libultra's audio keeps three in turn, so a buffer can be
written again one buffer's time (about 16 ms) after it ended. SDL's queue
and the device's buffer hold more than that, and the machine runs ahead
of the device by up to the pace limit, so the host could read a buffer
after the game wrote it. The AI is therefore a stream through the ring
(below): its one pass reads the guest's buffer and writes the ring at the
ring's rate, which is the resampling; there is no other copy. In place
needs a host that plays a buffer within the AI's own time (a card that
paces the machine, whose latency is the period), and then the interface
is a stream's open with its format and rate, its put with a guest
address and frames, and the machine's release point as the time the
host must give it back by.

## FM voices

`src/core/audio/audfm.lisp`: the YMF262's (OPL3's) 36 operators and 18
channels as the state's FM voices, SoA, bit for bit as [NUKED-OPL3] (its
slot order, its envelope's rate tables and timer, its log-sin and exp
ROMs, made at transpile time from their formulas and checked by their
sums, the 8 waveforms, feedback, the 2-op and 4-op connections, rhythm,
tremolo and vibrato, the noise LFSR). `aud-fm-write` takes a register
(bit 8 the second bank), `aud-fm-sample` one sample at 49716 Hz of the four
outputs A-D; with 18 slots it is an OPL2's (the YM3812's own differences,
[NUKED-OPL2]: its envelope's mute, its delayed channel parameters, its
DAC, are not described yet: dev/audio/opl says so once). The chip's ports,
timers and status are `src/dev/audio/opl`'s.

## Wavetable voices

`src/core/audio/audwt.lisp`: up to 64 voices playing samples from a bank's
memory, as a GUS's GF1 drives them register by register and as a sequence
player or a MIDI synthesizer drives them by notes. Integers only:

| Part | Rule |
|---|---|
| position | a sample index with 16 bits of fraction (the GF1's 20.9 times 2^7) |
| fetch | 8-bit (signed, or unsigned) shifted left 8, 16-bit little-endian; the GF1's 16-bit addressing as a mode |
| between | linear by the fraction's top 9 bits, floored; hold; or linear only below one sample a frame (the GF1's) |
| ends | loop (the overshoot from the other end), bidirectional (reflected), or stop; an IRQ flag at the end |
| volume | a ramp of a level in the GF1's 12-bit log scale ((256 + m) x 2^e / 2^9, floored: [GUS-SDK]'s table) or linear Q15; its increment every 1, 8, 64 or 512 frames |
| pan, mix | a Q15 gain a side; sample x volume x side by `aud-q15`, summed in s32, saturated once |
| pitch | the sample's rate over the bank's, times 2^(cents/1200) (a Q16 table of 1200, rounded at transpile time; products floored) |
| notes | an instrument (sample, loop, root, fine tune, rate, ADSR in linear Q15 a frame); key-on, key-off, bend, velocity |
| LFO | a triangle a voice, on pitch (cents) and volume (level) |

The N64's sequenced audio (libultra's sequence player over its
synthesizer; *not yet described in xspe*) maps as: an ALWaveTable is a
sample (its ADPCM decoded once into the bank's memory as 16-bit, its loop
the loop), an ALSound an instrument (the keymap's keybase and detune the
root and fine tune, its ALEnvelope the ADSR, its pan the pan), the
player's note on and off `aud-wt-key-on` and `-key-off`, its pitch bend
the bend, vibrato and tremolo the LFO. That is a high-level path: it
renders the notes here instead of running the audio microcode, whose own
resampler and envelope mixer the microcode HLE keeps.

## Sources at their own rates

`src/core/audio/audmix.lisp`: a machine with several sources (a PC's DSP at the
rate its program set, an OPL at 49716 Hz, a GUS at 617400 / voices Hz)
gives each an `aud-src`: the source's frames through the state's
resampler (the host's rule, hold by default) into a FIFO at the output's
rate. Each output frame takes one frame of each source (`aud-src-take`)
and sums them; a source behind gives its last frame (counted as an
underrun).

## The PC's sound cards

The ISA side of the q35 board (`src/sys/q35/isa.lisp`), cards by QEMU's
`-device`:

| Card | Option | What is described |
|---|---|---|
| Sound Blaster 1.x, 2.0, Pro, Pro 2, 16 (`src/dev/audio/sb16`) | `-device sb1`/`sb2`/`sbpro`/`sbpro2`/`sb16,iobase=,irq=,dma=,dma16=,mpu=` | the DSP (1.05 to 4.05): 8/16-bit single and auto-initialised DMA, high speed, ADPCM 2/2.6/4-bit, direct DAC, rates, pause, speaker, identification; the CT1345 and CT1745 mixers as gains; the OPL2 or OPL3; the SB16's MPU-401 UART (MIDI out counted: no synthesizer yet). The first Pro's right OPL2 is not described |
| AdLib (`src/dev/audio/opl`) | `-device adlib` | a YM3812 at 388h; without one a Sound Blaster answers 388h with its FM |
| Gravis UltraSound (`src/dev/audio/gus`) | `-device gus,iobase=,irq=,dma=,ram=` | the GF1: 32 voices over its DRAM (poke, DMA from the host), wave and ramp IRQs, timers 1 and 2, the voice count's rate. Not described: DMA to the host, sampling, the rollover bit |

The 8237 pair (`src/dev/bus/isa`) moves the cards' bytes: pages, 64 KiB and
128 KiB boundaries, auto-initialisation, the terminal count. Each card is
brought to the machine's time at each access and each slice; its next IRQ
is an event of the board, so a halted CPU wakes for it.

## Machines

On the audio state:

* **The PS1** (`src/sys/ps1/spu.lisp`, `src/dev/audio/spu`): the voices as a
  `defaudbank` with core's ADPCM, Gaussian table and dev/audio/spu's ADSR law;
  the reverb as `spu-reverb-net`; the mix at 44.1 kHz to the ring by the
  host's rule. Bit for bit: Vib-Ribbon's 3000 frames give the same samples
  as before, the old step from s16 to the file (f32 x 32767, truncated)
  aside, which lost a value in two (`gamerun_ps1_audio_*`, `ps1_reverb`).
* **The Game Boy** (`src/sys/gb/apu.lisp`, `src/dev/audio/psg`): the channels
  as a held level sampled by HOLD over the dot clock at the ring's rate,
  level x 8 into the ring. The stream is the same as before, its step to
  s16 aside (`gb_audio`).
* **The N64** (`src/sys/n64/interfaces.lisp`): each buffer that starts is an
  `s16be` stream at the AI's rate (AI_DACRATE; a change sets the
  resampler again, from silence) into the ring by the host's rule, or
  LINEAR when the host asks for none, as before. Before, the AI made its
  own 16.16 phase (its step truncated, so its pitch was about 20 ppm low
  and its phase fell behind) into f32 blocks. `n64_audio`: the new frames
  are the AI's interpolation with the exact phase in every sample.
* The machines on `audio-put`, as its stream: the NES, the Mega Drive,
  Horizon's audout and audren (the Switch).

Not yet, and what each needs:

| Machine | Today | What it needs |
|---|---|---|
| GBA (`sys/gba/apu.lisp`) | its own 48 kHz blocks: the PSG channels and the two DMA FIFOs | the PSG as the Game Boy's held level; the FIFOs as `s8` streams at their timers' rates |
| NES (`sys/nes/apu.lisp`) | `audio-put` | its channels as a held level over the CPU clock (as the Game Boy), its non-linear mixer as a rule |
| Mega Drive (`sys/md/ym.lisp`) | `audio-put` | the YM2612's operators as voices (an FM law in core), the PSG as a held level |
| Atari 2600 (`sys/a2600/audio.lisp`) | f32 blocks | the TIA's two channels as a held level |
| PS2 (`sys/ps2/spu2io.lisp`, `dev/audio/spu2`) | f32 blocks | the two cores' banks are dev/audio/spu's already: the mix and its reverb as the PS1's (`spu-reverb-net` on the SPU2's registers) |
| DS (`sys/nds/spu.lisp`) | f32 blocks | 16 voices (PCM8, PCM16, IMA-ADPCM: a core format to add, PSG) with their capture units: read back, so the reference |
| 3DS (`sys/ctr/audio`) | f32 blocks | the DSP's voices (its firmware's mixer) as voices, its effects as the state's |
| PS3 (`sys/ps3/lv2/audio.lisp`) | ports as f32 blocks, mixed by the platform | each port an f32 stream: open-loop, so the OS mixer can take it whole |
| PS4, PS5 (`os/orbis`) | sceAudioOut ports | as the PS3's |
| Vita (`sys/vita/hle/audio.lisp`) | f32 blocks | sceAudioOut ports as streams |
| Switch (`os/horizon`) | `audio-put` | audren's voices (ADPCM, PCM, its biquads, its reverb and I3DL2 reverb) as the state's voices and effects; open-loop, so lowerable whole |
| Xbox (`sys/xbox`) | the APU not described | the APU's voice processor as voices, its global processor's I3DL2 reverb: needs the I3DL2 network |
| GameCube (`sys/gc`) | the AI's counter, no sound | the DSP's AX voices, the AI's streaming input |

## Cross-verification

* `core_audio`: each rule against values worked by hand from its
  definition.
* `audio_xvgen` (golden: each stream's FNV-1a) and `audio_xverify_*`: a
  signal of our own through each rule and through SDL 3's
  `SDL_AudioStream` (`tests/audio/xverify.c`, no device), compared after
  the rule's delay. Measured: SINC agrees with SDL to 61.2 dB (largest
  difference 20 of 32768) at 48 and 32 kHz, the floor 55 dB; LINEAR 32.1
  dB (floor 30), GAUSS-SPU 27.4 (25), NEAREST 18.8 (16), HOLD 14.0 (12):
  those floors are the rules' own error. At equal rates SDL gives the
  frames unchanged, as every rule does (`audio_xverify_identity`, exact).
* `gamerun_ps1_audio_{48k,44k,sinc}` (Vib-Ribbon, with the disc): the
  stream's SHA-256 at 48 kHz by HOLD, at 44.1 kHz (the SPU's own frames)
  and at 48 kHz by SINC. On the same run, `--audio-mix os` gives the
  frames of SDL converting the 44.1 kHz file at once, exactly, and they
  agree with the reference's SINC to 62.1 dB (largest difference 64).
* `lower_audfm`: 8 scripts of OPL3 register writes (77000 samples), each
  stream's FNV-1a equal to [NUKED-OPL3]'s (commit 765ec962, run outside the
  tree), the log-sin and exp ROMs by their sums.
* `dev_sb16`: DSP command sequences driven by the ports; the 4-bit ADPCM
  stream equal to a replay of [86BOX]'s decode. `dev_gus`: DRAM, DMA, a
  voice to its end and IRQ, a ramp, the timers. `core_audwt`: each
  wavetable rule against values worked by hand. `dev_isa_dma`: the 8237s.
* Never a game's sound in the tree: only hashes and counts
  ([tests.md](tests.md), "Game content").

## Settings

`--audio-rate`, `--audio-period`, `--audio-periods`,
`--audio-resample`, `--audio-format`, `--audio-mix`, `--audio-stretch`, with `--audio-out`,
`--audio` (`none`, or the build's host by name) `--audio-dev` and `--asio-driver`: [run.md](run.md), "Settings".
The host itself is the build's: `XSPE_AUDIO_HOST` ([Hosts](#hosts)).
