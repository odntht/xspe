# Input: described sources, guest devices, and the paths the build solves

## Index

* [Paths](#paths)
  * [The PS/2 keyboard (Q35's i8042, src/dev/input/ps2/feed.lisp)](#the-ps2-keyboard-q35s-i8042-srcdevinputps2feedlisp)
  * [The NES controller from a PC keyboard (src/sys/nes/pad.lisp)](#the-nes-controller-from-a-pc-keyboard-srcsysnespadlisp)
  * [The pad (sdl3 + GameCube, PS1, Switch)](#the-pad-sdl3--gamecube-ps1-switch)
  * [Injection and scripts](#injection-and-scripts)
  * [Porting a shim guest](#porting-a-shim-guest)
* [The state (the :struct path)](#the-state-the-struct-path)
* [Guest pads: solved at build time](#guest-pads-solved-at-build-time)
* [Latency](#latency)
* [Back ends](#back-ends)
  * [Writing a back end](#writing-a-back-end)
  * [The X11 back ends](#the-x11-back-ends)
  * [The dos back end](#the-dos-back-end)
  * [The rawinput back end](#the-rawinput-back-end)
  * [The winmm back end](#the-winmm-back-end)
* [The pad script](#the-pad-script)
* [The keyboard as a pad](#the-keyboard-as-a-pad)

Every machine reads its controllers, keyboard, mouse and touch panel through a path that the build
solves for its host and guest (src/lib/hidpath.lisp). The abstract HID state (src/lib/hid.lisp,
tools/ctil/resolute/hid) is one such path, not the only one. Nothing about the host is in a machine,
and nothing about a guest is in a back end.

```
host device --(back end: sdl3, dos, ...)--> what it delivers --(the solved path)--> guest's device or memory
   delivers:  a raw :stream (dos: the 8042's set-1 bytes), usage :events, the abstract :sample row
   paths:     :struct (ctil_hid_state, then the guest pad's transform), :event (usage events into the device's
              reference consumer), :decode (raw bytes decoded in the description), :direct (raw bytes into
              the guest's device in its own encoding, through a table composed at build time)
```

## Paths

**What is described where.**

| Side | Where | What |
|---|---|---|
| Host | `*HID-SOURCES*` (src/lib/hidpath.lisp) | For each input host and device: the form (`:stream`, `:events`, `:sample`), the encoding (`:pc-set1`, `:usage`, `:abstract`), the host function that reads it, and its host-side work per event (`:ops`). These rows are data for the input hostisas (src/hostisa/input/<host>.lisp, docs/hostisa.md), which schedule the pump. |
| Encodings | src/lib/hidpc.lisp | A PC keyboard's set 1 (`*HID-SET1*`, its inverse `HID-SET1-INVERSE`, the replies, `HID-SET1-STEP`'s prefix decode). The host and the guest read one table. |
| Guest | the device's description | What it consumes and its candidate paths: dev.input.ps2's `*KBC-PATHS*` (feed.lisp), the NES's `*NES-PAD-PATHS*` (pad.lisp), and a pad's `DEFHID-PAD`. |
| Build | `<build>/gen/build.lisp` | `:platform`, `:input-host` and `:hid-paths` (cmake/switch.cmake; `XSPE_HID_PATHS` forces a path, for example `keyboard=event`). |

**The solver** (`HID-PATH-CHOOSE`, at the macroexpansion of the device's feed form: `KBC-HOST-KEYS`,
`PAD-FEED`). A candidate is `(:path P :needs (form encoding) [:from device] :ops ... :mem bytes :hops n
[:script-ok t] [:refused why])`. The solver drops a candidate in these cases: the host does not deliver
what the candidate needs, a forced path excludes it, the platform has the pad script's layer and the
candidate cannot take it, or the composition was refused. Then it prices each remaining candidate: the
host row's `:ops` and the candidate's `:ops` (instructions for 10 key events, by class), summed and
priced on the build's CPU cost model (`*COST-CPU*`: intel486 for an i486 DOS host). The classes that
the models do not price are `*HID-EXTRA-CYCLES*`. It takes the cheapest; ties go to the least memory,
then to the fewest queue hops. The choice is a constant of the build, and the code of the other paths
is not generated. `HID-PATH-REPORT` prints the decisions.

**The `:ops` data are measured, not estimated.** Each path's `:ops` counts were measured by lowering the
paths with `-R dos`, compiling for the i486 (`clang -O2 -march=i486`), linking against `hiddos.c` and
`hid.c`, and single-stepping the FreeBSD/i386 program (`ptrace PT_STEP`) to classify each executed
instruction from its disassembly (a branch is taken or not by the next EIP; ALU on memory counts as a load,
plus a store when memory is the destination) and attribute it to the host or guest side by function
(the one-off i486 measurement harness has since been retired).

**Proofs.** As for `DEFHID-PAD`, the proofs are in the tests, by SAT (src/isel/prove.lisp, which reads
a constant table as a mux tree):
- `dev_ps2_path`: for each identity mode, over E0h seen (1 bit), the host's byte (8 bits) and the
  modifiers held (6 bits), where the table's class is not SLOW: the direct path's bytes (packed with
  their count) and its modifiers equal the reference. The reference is the host's decode, then the
  keyboard's encode (`*HID-SET2*` or `*HID-SET1*`, `*XLATE*`, F0h as the next byte's bit 7), written from
  the tables alone. A table that passes FAh is refuted. The test also runs `KBC-HID` against the
  solver's reference for each key (534 events) and runs `KBC-HOST-BYTE` against `KBC-SET1-BYTE` on raw
  bytes in four modes (4072 cases).
- `nes_hidpad`: the pad's transform equals its rule and the mapping before the port. Over E0h seen, the
  byte and the eight buttons before, the table's step equals the composition through the abstract state:
  the host's decode, `HID-KEYPAD-BITS` (the keyboard as a pad), and the pad's own transform on that one
  button. A table with A's key on B's bit is refuted. The step is incremental, so it equals the
  state-function reference only while each guest bit has at most one key: `HID-PAD-KBD-REFUSAL` checks
  this and also refuses active-low bits and controls served by an axis.

### The PS/2 keyboard (Q35's i8042, src/dev/input/ps2/feed.lisp)

The keyboard consumes a byte stream whose encoding is its run-time mode. Its reference consumer is
`KBC-HID`. For each `(E0h seen, byte)`, the direct table (`*KBC-DIRECT*`, 512 bytes) records one of
three things:
- **PASS**: the reference gives the host's own bytes in both identity modes (translated set 2, which
  SeaBIOS, DOS and Linux leave, and untranslated set 1). The table also holds the modifier's bit.
- **DROP**: the reference gives nothing (a reply, a code with no usage).
- **SLOW**: anything else (Pause, Print Screen, Hangul, Hanja, a key with no code, which the reference
  refuses and reports once). This byte goes through the reference.

The counts are 214 PASS, 242 DROP and 56 SLOW. `KBC-HOST-BYTE` puts a PASS byte (and E0h before it) into
the keyboard's queue. In other modes, while scanning is off, and inside a prefix, every byte goes
through `KBC-SET1-BYTE` (the host decoder's rules, then `KBC-HID`).

| Host | Choice | Prices (intel486, a key event, guest and host) |
|---|---|---|
| dos | `:direct` | direct 334, decode 445, event 1031, struct 2109 |
| sdl3, x11, evdev, ainput, none | `:event` | event 359 (+ the host's), struct 2109; no raw stream |

Of the measured 1031 cycles, 669 were on the host's side: hiddos.c's decode, its queue, and the clock stamp
of each key (`hid_clock_ns`: two 64-bit divisions, plus the loader's X_CLOCK interrupt, which the trace
does not count). `hiddos.c` now stamps keys in raw clock ticks (`dos_clock`) and converts to nanoseconds
only when `hidb_stamp` is read, removing the per-key 64-bit divisions. The guest's floor (the queue and
the guest's reads at port 60h, which every path pays) is 196.

**In 86Box** (`dos_kbdpath`, 486DX2-66, 12000 key events, the guest's reads included): direct 5.8 us,
decode 7.6 us, event 30.2 us an event. The typed keys A, B, Up and Enter reach the guest's port 60h as
1E 9E 30 B0 E0 48 E0 C8 1C 9C.

### The NES controller from a PC keyboard (src/sys/nes/pad.lisp)

`PAD-FEED`, once a frame:
- `:struct` samples slots 0 and 1 and applies `NES-PAD`'s transform.
- `:direct` (dos) first takes the raw bytes through `*PAD-KBD-TABLE*`. A make sets one of the eight
  bits and a break clears it. The table is the keyboard-as-pad solve composed with the pad's solve:
  L A, K B, Backspace Select, Enter Start, and the arrows. It then ORs in slot 0's row (on dos only the
  gameport: the raw reads claim the keyboard).

No usage decode and no abstract slot are used for the keys. Priced on intel486 (six events a frame, the
frame's sample and the game's read included): direct 343, struct 814 cycles an event.

### The pad (sdl3 + GameCube, PS1, Switch)

sdl3 delivers a pad only as the abstract row (`hidb_pad`, SDL_GetGamepadButton for each button), and the
pad script's layer merges in abstract space on slot 0. So a unix build keeps `:struct`, the defhid-pad
transform. A direct pad path needs a back end that delivers a raw report (a HID report or evdev's
events) as a `:stream` row.

### Injection and scripts

- `--pad-script`, the control mode and `--pad-live` are hid.c's script layer (`CTIL_HID_SCRIPT`: unix
  and win32). On those platforms the solver allows only paths that take the script's usage events or
  its abstract slot 0 (`:script-ok`). The script forces `:event` or `:struct`, and the tests keep
  working unchanged.
- dos has no script layer. Its tests type keys into 86Box (dos86.py `--keys`), or call `host-kbd-feed`,
  which puts a byte into the back end's own decoder.
- `XSPE_HID_PATHS` forces a path for a test build.
- The dos back end's first raw read claims its keyboard ring. After that, `hidb_pump` decodes no
  keyboard bytes, so a byte never goes to two decoders.

### Porting a shim guest

1. Describe the device's input:
   - A pad: `DEFHID-PAD` (place, kind, bit, form).
   - A keyboard: its reference consumer (usage, down -> its codes).
2. Write its feed macro. It lists the candidates and calls `HID-PATH-CHOOSE`:
   - `:struct`: `HOST-HID-SAMPLE`, then `HID-PAD-BUTTONS`.
   - `:direct`: for a pad fed by a PC keyboard, `HID-PAD-KBD-TABLE` and `HID-PAD-KBD-BYTE`. For a
     keyboard, a composed table as in feed.lisp.
3. Measure the candidates' `:ops` by tracing the lowered i486 code for each path.
4. Add a test that proves the transform against the old mapping (`hid-check-pad`) and proves each
   composed table by SAT. Use the NES's tests/sys/nes/hidpad.lisp as the example.

Still on the shims: the Cyber console's keyboard (`host-key-event`, no `:direct` path yet); touch
panels and mice still use `host-pointer` (src/lib/hosts.lisp). All guest pads are ported onto
`DEFHID-PAD` and `HOST-HID-SAMPLE`.

## The state (the :struct path)

`struct ctil_hid_state` (tools/ctil/resolute/hid/hid.h), a structure of
arrays, integer ids only, nothing allocated per event:

| Field | What |
|---|---|
| `buttons[8]` | each player slot's abstract buttons, a u32 (below) |
| `axis[8][8]` | s16 axes by axis then slot: 0 lx, 1 ly, 2 rx, 3 ry (-32768..32767, x right, y down: [HID-UT] 4.2), 4 lt, 5 rt (0..32767) |
| `connected[8]` | 1 when the slot has a device or the pad script drives it (none: slot 0 always) |
| `stamp_ns[8]` | the host's newest input event for the slot, ns on the back end's clock |
| `read_ns[8]` | the guest's last sample of the slot |
| `keys` | the back end's own key array by usage ([HID-UT] page 07h), 512 bytes, read in place (sdl3: `SDL_GetKeyboardState`) |
| `script_keys[512]` | the keys the pad script holds down |

The abstract buttons, in the order of the DualShock's / CellPadData's
switches so that the PS1, PS2 and PS3 are the identity:

| Bit | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 | 13 | 14 | 15 | 16 | 17 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| | select | l3 | r3 | start | up | right | down | left | l2 | r2 | l1 | r1 | north | east | south | west | home | misc1 |

Each abstract control is a row of `*HID-CONTROLS*`: its name, kind
(`:button`, `:trigger`, `:axis`, or `:dir`, a stick's direction read as a
button past 16384), what it reads, its HID usage, its place on a pad
(tenths of a centimetre from the pad's centre, x right, y down: the
arrangement of [W3CPAD]'s Standard Gamepad; the distances are
*unverified*) and its role (`:start`, `:select`, `:home`, `:misc`, `:press`).

The Lisp side reads the state through four host functions (src/lib/hid.lisp),
each with a reference body for `ctil --eval`:

| Host function | C | What |
|---|---|---|
| `(host-hid-sample slot)` | `host_hid_sample` | samples the slot now: buttons, bit 32 connected |
| `(host-hid-axis slot axis)` | inline load | an axis as last sampled |
| `(host-hid-key usage)` | inline load | 1 while the key is down (the back end's or the script's) |
| `(host-hid-stamp slot)` | inline load | the slot's newest host event |

The older interfaces of src/lib/hosts.lisp (`host-pad-state`,
`host-pad-axes`, `host-pointer`, `host-key-event`) are shims over the same
state, for the machines not yet ported.

## Guest pads: solved at build time

A machine describes its controller with `defhid-pad`: each control's kind,
place, bit (and `:low t` for an active-low wire) and form. At macroexpansion
the solver assigns each guest control to an abstract one, and the machine's
reads expand into straight-line code:

* **Cost.** The squared distance of the two places, plus a kind cost
  (button←button 0, button←trigger 50, button←stick direction 150,
  trigger←trigger 0, trigger←button 300, axis←axis 0 in the same direction
  only), plus 400 when the roles differ. A pair over 2000 is left unmapped.
* **Assignment.** The Hungarian method, O(n²m) with potentials
  ([KUHN55], [MUNKRES57]: `hid-assign`); ties go to the lower column.
* **Transform.** `(hid-pad-buttons NAME B SLOT)` groups the controls by
  the distance their bits move and emits one `(ash (logand b mask) shift)` per
  group, OR'd, then one XOR for the active-low bits. Directions become
  compares of the axis. `(hid-pad-axis NAME CONTROL SLOT B)` reads an axis in
  the control's form: `:s16`, `:u8` (a stick: `(ash (+ v 32768) -8)`; a
  trigger: `(ash v -7)`) or `:u8-up` (y up). A trigger served by a button
  is 32767 or 0.
* **Proof.** The tests prove each emitted transform equal to its per-control
  rule and to the machine's hand-written mapping before the port, by SAT
  (src/isel/prove.lisp, tests/lib/hidprove.lisp `hid-check-pad`).

The machines ported: the PS1's SIO and HLE BIOS pad (`ps1-pad`, src/sys/ps1/sio.lisp and
src/sys/ps1/bios/kernel.lisp: identity, active low), the PS2's DualShock 2 (`ps2-pad`,
src/sys/ps2/iop.lisp and ds2.lisp), the PS3's cellPad (`ps3-pad`, src/sys/ps3/lv2/pad.lisp), the
Orbis pad (`orbis-pad`, src/os/orbis/hle/pad.lisp), the Vita's SceCtrl (`vita-pad`,
src/sys/vita/hle/sys.lisp), the GameCube's SI controller (`gc-pad`, src/sys/gc/si.lisp), the
Switch's hid service (`nx-pad`, src/os/horizon/service/hid.lisp), the NES's controller (`nes-pad`,
src/sys/nes/pad.lisp), the Game Boy (`gb-pad`, src/sys/gb/joypad.lisp), the GBA (`gba-pad`,
src/sys/gba/io.lisp), the Mega Drive (`md-pad`, src/sys/md/io.lisp), the DS (`nds-pad`,
src/sys/nds/io.lisp), the 3DS (`ctr-pad`, src/sys/ctr/service/hid.lisp), the N64 (`n64-pad`,
src/sys/n64/interfaces.lisp), and the Atari 2600 (`a2600-pad`, src/sys/a2600/riot.lisp). Their SAT-proved
tests: `ps1_hidpad`, `ps2_hidpad`, `ps3_hidpad`, `orbis_hidpad`, `vita_hidpad`, `gc_hidpad`,
`horizon_hidpad`, `nes_hidpad`, `gb_hidpad`, `gba_hidpad`, `md_hidpad`, `nds_hidpad`, `ctr_hidpad`,
`n64_hidpad`, `a2600_hidpad`.

To port another, see "Porting a shim guest" above.

## Latency

The path, from a press to the guest's read:

1. The device reports; the OS queues the event.
2. The guest polls its pad (the PS1 at SIO's address byte, the GameCube at
   SI's poll or command, the Switch at hid's sample). Only then does
   `host_hid_sample` run: the back end pumps the OS's events (sdl3:
   `SDL_PumpEvents`, the event's stamp kept per slot), reads its device
   state in place, merges the pad script on slot 0 (a handheld, which has
   one player, all the host's pads too: `CTIL_HID_ONE_PLAYER`, from the
   machine's kind), and writes the slot's row of the arrays.
3. The machine's transform (a few ALU ops) gives the guest's word.

No queue is kept between the host and the guest: a state change is seen by
the first sample after it. The only queue is the key events'
(`host_key_event`), as a guest's keyboard controller is a FIFO itself.

Each sample that finds a newer event than the slot's last sample adds the
time from the event's stamp to the sample to `ctil_hid_latency` (count, sum,
least, most).

Measured (`hid_latency_sdl3`, tests/lib/hidlat.c, label `bench`: an SDL
virtual gamepad, 2000 changes of a button, each read at once through the
GameCube's transform; fbsd-srv, SDL 3.4.16, 2026-12-09):

| | min | median | p99 | max | mean |
|---|---|---|---|---|---|
| change to the guest's word | 6.4 us | 6.4 us | 8.3 us | 28.5 us | 6.6 us |
| event stamp to the read | 5.9 us | | | 28.0 us | 6.1 us |

Every change was seen by the first read after it (`queued: 0`). The time
is SDL's pump; the rest is a few loads. A real device adds its own report
interval (USB polling, 1-8 ms) before step 1, which xspe cannot change;
what xspe adds is at most the time to the guest's next poll, as the
guest's own hardware would.

## Back ends

The back end is chosen when the kit is built, by `-DXSPE_INPUT_HOST`; only
its code is compiled in:

| Name | Platforms | What |
|---|---|---|
| `sdl3` | unix | SDL 3's gamepads (every one a slot), the keyboard (by scancode = usage, in place) and the keyboard as pad 0 when there is a window |
| `dos` | dos | the PC keyboard through the 8042 and the loader's IRQ 1, set 1 to usages; the gameport at 201h (below) |
| `x11_raw` | unix | the x11_raw window's own connection (one socket, one pump): XI2's raw events where the server has XI 2.0, else the core events; both compiled in (hid/hidxraw.c) |
| `x11_raw_xi2` | unix | the same, XI2's raw events only: RawKeyPress/Release, RawButtonPress/Release, RawMotion |
| `x11_raw_core` | unix | the same, the core events only: KeyPress/Release, ButtonPress/Release, MotionNotify |
| `x11_xinput` | unix | the x11_xcb (or x11_xlib) window's XCB connection, XI2's raw events through xcb-xinput (hid/hidxcb.c) |
| `x11_core` | unix | the x11_xcb (or x11_xlib) window's XCB connection, the core events |
| `ainput` | Android app (API 21+) | the activity's AInputQueue drained in the pump; unbuffered dispatch from API 30 (`android/ainput.c`, [docs/android.md](android.md#input)) |
| `evdev` | rooted Android, Linux, FreeBSD | `/dev/input/event*` (or `--input-dev`), non-blocking reads, CLOCK_MONOTONIC stamps, `--input-grab 1` to grab (`unix/evdev.c`) |
| `rawinput` | Windows | Win32's raw input with the win_raw window host: the keyboard (set 1 to usages), the keyboard as pad 0, and the mouse as the touch panels (`win32/hidraw.c`, below) |
| `rawinput_xinput` | Windows | the same plus direct-linked XInput gamepads in slots 0..3 (`win32/hidraw.c`, `win32/hidxinput.c`, below) |
| `rawinput_xinput_dll` | Windows | the same plus dynamically loaded XInput gamepads (`xinput1_4.dll` → `xinput1_3.dll` → `xinput9_1_0.dll`) with Guide button support (`CTIL_XINPUT_DLL`, below) |
| `winmm` | Windows, Windows 98 (`win32`) | the win_gdi or win_raw window's keystroke and mouse button messages, and winmm's joysticks in slots 0 and 1: Windows 95's calls (`win32/hidmsg.c`, below) |
| `lv2_pad` | lv2 (a PS3's GameOS) | the console's pads through the firmware's `cellPad`, player K in slot K, the sticks, L2 and R2 as triggers where the pad has the press mode; the XMB's menu takes them and lets their buttons go (`lv2/padlv2.c`) |
| `none` | unix, dos, android, win32 | nothing connected but slot 0, nothing pressed: tests and headless runs; the pad script still drives slot 0 |
| `sdl` | | an alias: `sdl3` |
| `android` | | an alias: `ainput` in an app, `evdev` rooted |
| `x11` | | an alias: `x11_raw`, then `x11_xinput`, then `x11_core` (the first that pairs with the window) |
| `auto` | | the default: pairs with `XSPE_WINDOW_HOST` — raw/lightweight first on native builds (`x11_raw_xi2` -> `x11_raw_core` -> `x11_raw` with `x11_raw`, `sdl3` -> `rawinput_xinput` -> `rawinput_xinput_dll` -> `rawinput` with `win_raw`, `winmm` with `win_gdi`, `evdev` with Wayland, `dos` on DOS, `ainput`/`evdev` on Android, `sdl3` with `sdl3`), broadest coverage on non-native/CI builds (`x11_raw` with `x11_raw`, `sdl3` -> `rawinput_xinput_dll` with `win_raw`, `sdl3` with `sdl3`), falling back to `none` |

Default: `auto` on every platform. An X11 input back end reads its window's connection, and the `rawinput*` back ends read `win_raw`'s window messages, so configure refuses a mismatched pair: the
`x11_raw*` input needs the `x11_raw` or `x11_raw_iouring` window, and `x11_xinput` / `x11_core` need `x11_xcb` or `x11_xlib` (XCB's
connection, through XGetXCBConnection for Xlib). Configure prints what a
name resolves to. A row is added to `cmake/switch.cmake`'s
`xspe_host_option(XSPE_INPUT_HOST ...)` table, as `name|platforms|doc` or,
for an alias, `name|=candidate,candidate|doc`; a back end that cannot be
built sets `XSPE_HOST_AVAIL_XSPE_INPUT_HOST_<name>` OFF. cmake/kit.cmake
then defines `CTIL_INPUT_<NAME>` and, for every back end but none,
`CTIL_INPUT_EXTERN`, and adds the back end's C file.

### Writing a back end

A back end is one C file that defines these (hid.h), with
`CTIL_INPUT_EXTERN` set so that hid.c leaves out the none back end's:

| Function | Contract |
|---|---|
| `hidb_pump()` | take the host's input now; keep each slot's newest event stamp. Called from `host_hid_sample`, so at the guest's poll |
| `hidb_pad(slot, *buttons, axis[6])` | the slot's abstract buttons and axes lx ly rx ry lt rt as the device has them → 0, or -1 with no device |
| `hidb_keys()` | the back end's own array of keys down, by usage, 512 bytes, valid for the whole run → read in place; or NULL |
| `hidb_key_event(*event)` | the next key event, oldest first, `host_key_event`'s word → 0, or -1 |
| `hidb_pointer(panel, *x, *y)` | the touch panel's point → 0, or -1 when not touched |
| `hidb_now()` | the back end's monotonic clock, ns |
| `hidb_stamp(slot)` | the newest event of the slot's device, on `hidb_now`'s clock |

These stay stable for other back ends (the window work's xi2, x11 and
rawinput): `host_hid_sample` and its order (pump, pad, script merge, write,
stamp), the `keys` array by usage read in place, and the script layer
(below).

### The X11 back ends

hid/hidx11.c is shared by hidxraw.c and hidxcb.c. Each back end's `hidb_pump` is the window's non-blocking pump
(`host_win_pump`), which hands it the device events in place: x11_raw's from its own receive buffer, XCB's from
`xcb_poll_for_event`'s buffer.
- **Keys**: an X keycode is the evdev code + 8 on servers with the evdev keycodes (xkeyboard-config's
  keycodes/evdev: Xorg with libinput or evdev, Xvfb, Xwayland [XKB-EVDEV]). A table takes the evdev code
  ([EVDEV-CODES]) to its usage on page 07h ([HID-UT], the pairs as [KEYCODEMAPDB] has them). The keys down are an
  array by usage, read in place (`hidb_keys`), and the key events are queued with the modifiers held after them.
- **Focus**: XI2's raw events go to the root, whichever window has the focus [XI2PROTO]. So keys and buttons are
  taken only while a window of ours has it, and every key is let go when the focus leaves.
- **Mode**: with XI2 selected (x11_raw, x11_raw_xi2, x11_xinput), the keys and buttons come from the raw events.
  The core events then only place the pointer, and XIKeyRepeat's repeats are dropped. RawMotion's valuators 0
  and 1 are summed (relative motion, for a captured cursor).
- **Pointer**: button 1 (touch panel 0) or button 3 (panel 1) held, at its place in window 0, 0..65535.
- **Slot 0** is the keyboard as a pad (`ctil_hid_keypad`), as sdl3's.

**Latency** (`window_hid_*`, tests/window/input.c: XTEST fakes A 300 times down and up on the tests' Xvfb, and
each change is read by a loop of `host_hid_sample`; the clock is read before the XTEST request is encoded, so the
server's handling is counted; fbsd-srv, xorg-vfbserver 21.1.26, 2026-12-09):

| window / input | min | median | p99 | max |
|---|---|---|---|---|
| x11_raw / x11_raw (XI2 raw) | 6.7 us | 6.9 us | 7.7 us | 25.1 us |
| x11_raw / x11_raw_xi2 | 6.8 us | 6.9 us | 8.0 us | 28.0 us |
| x11_raw / x11_raw_core | 2.8 us | 5.1 us | 11.3 us | 1122.7 us |
| x11_xcb / x11_xinput (XI2 raw) | 7.6 us | 7.8 us | 8.9 us | 29.3 us |
| x11_xcb / x11_core | 6.5 us | 6.7 us | 7.7 us | 30.7 us |
| x11_xlib / x11_xinput | 7.7 us | 8.0 us | 9.7 us | 48 ms (one) |
| x11_xlib / x11_core | 6.9 us | 7.1 us | 7.9 us | 190 us |
| sdl3 (SDL 3.4.16's x11 driver) / sdl3 | 12.7 us | 13.1 us | 20.2 us | 95 ms (one) |

Most of each figure is the server's: XTEST's request, the event's delivery and its write.
- **Raw against XCB**: on the same path, x11_raw reads 0.9 us sooner than XCB, a malloc and a lock less.
- **Against SDL**: x11_raw is about half SDL's time, because SDL_PumpEvents does more per pump.
- **XI2 raw against core**: the raw events cost the server more than the core ones (5.1 against 6.9 us
  median on x11_raw), but they carry no autorepeat and come whichever window has the pointer.
- **The single maxima**: Xvfb's first keymap work, once.

### The dos back end

tools/ctil/resolute/dos/hiddos.c, which dos.c includes unless the build
names `none`.

**Keyboard.** The loader opens IRQ 1 (`X_IRQ(1, 0x60, 0)`, tools/dosload):
its stub moves every byte the 8042 holds (status bit 0 set, bit 5, the
mouse's, clear: [QEMU-PC]'s pckbd.c, *unverified*: no IBM or Intel
document read yet, and QEMU is not always right) into a 256-byte ring. At the guest's
poll `hidb_pump` takes them (`X_KBREAD`, which empties the 8042 first, so
it also works polled and takes the bytes a real-mode call left there).
The bytes are set 1, as the BIOS leaves the 8042 translating: each code's
usage comes from `hidset1.h`, the inverse of src/dev/input/ps2's `*HID-SET1*`
([KEYCODEMAPDB]), so the guest's keyboard and the host's use one table;
it is made by tools/isagen/set1.lisp and committed, and `lib_hidset1`
requires it to be what the generator makes. E0h selects the second
array; Pause (E1h 1Dh 45h, E1h 9Dh C5h) is usage 48h; Print Screen is
E0h 37h with fake shifts E0h 2Ah / E0h AAh that have no usage. A usage
goes straight into the state's `keys` array and the key event queue.
At the end the loader gives IRQ 1 back to the BIOS.

**Gameport** [IBMGCA]. An IN from 201h gives the buttons in bits 7-4 (0
pressed) and the four one-shots in bits 3-0; an OUT fires the one-shots,
each high for 24.2 us + 0.011 us per ohm of its 0-100 kOhm pot. The
buttons are read before the fire (86Box reads them as released while a
one-shot runs [86BOX]); the axes are timed on the loader's clock (the
TSC, or the PIT), the loop bounded by 3 ms; an axis still high then, or
low at the first read, has no pot. A measure costs up to 1.2 ms, so the
axes are timed at most every `--joy-ms` ms (default 8) while the
buttons are read at every poll. Calibration: the centre is averaged over
four measures at start (the stick let go), the ends come from the pot's
model (`hid-gameport-lo`, `-hi`: 24.2 and 1124.2 us about 574.2) and
widen with what is seen; `--joy-cal` gives all three. The conversion
is `hid-gameport-axis` (src/lib/hid.lisp) and the same C in hid.h;
`lib_hidgame` and `lib_hidgame_c` print the same cases from each against
one golden. The forms are a table (`joy_layouts`): `2x2`, two joysticks
(A slot 0, B slot 1; button 1 south, 2 east), and `4axis`, one stick of
four axes (B's axes the right stick) and four buttons (south, east, west,
north), as the CH Flightstick and ThrustMaster FCS; `--joy` picks one.
Not decoded yet: the CH Flightstick Pro's hat (button combinations) and
the ThrustMaster's hat on axis 3 (read as the right stick's y).

**The gameport's cost.** A measure busy-waits until the slowest axis's
one-shot ends, in wall time whatever the CPU: 24.2 + 0.011 us per ohm
[IBMGCA], so about 0.57 ms with the sticks centred and 1.12 ms at an end
(86Box's one-shot: 24 to 1133 us [86BOX]). At one measure every 8 ms that
is about 7 % of the time with the sticks centred and up to 14 % at the
ends, taken from the guest. This is computed from those timings, not
measured: 86Box here has no host joystick behind its gameport, so its axes
read as absent and `dos_hid` measures nothing. The i486 suffers most: the
guest has no time to spare there, and with no TSC each step of the loop is
a call to the loader's PIT clock. `--joy-ms` trades the axes' latency for
that time. **The remedy, not done yet:** time the axes from an interrupt
instead. The loader's IRQ 0 stub would fire the one-shots and read 201h
at a raised PIT rate (or note the PIT count at each bit's fall), so that
the back end only reads the last times, with no wait in the guest's poll.

**Mouse.** Not yet (`hidb_pointer` gives none): INT 33h, or the 8042's
aux port whose bytes the IRQ 1 stub drops today.

**Test.** `dos_hid` (tests/dos/hid.lisp) runs in 86Box: dos86.py types A,
B, Up and Enter through 86Box's keyboard once the program says it is
ready, and the program prints the 8 events (usages 04, 05, 52, 28, down and
up), slot 1 (no stick) and slot 0 connected.

### The rawinput back end

tools/ctil/resolute/win32/hidraw.c (`XSPE_INPUT_HOST=rawinput`, `rawinput_xinput`, or `rawinput_xinput_dll`;
`auto` with `win_raw` resolves to `sdl3` when SDL3 is available — pairing `hidraw.c` keyboard/mouse with SDL3
gamepads — and falls back to `rawinput_xinput` when an XInput library is found, else `rawinput`). It needs the `win_raw`
window host (configure refuses another): `WM_INPUT` comes to winwin.c's window procedure, on its pump thread
[W32-RAW].
- **The devices**: the keyboard (usage page 01h, usage 06h) and the mouse (02h), registered for window 0 with
  neither RIDEV_INPUTSINK nor RIDEV_NOLEGACY. The input is the run's only while one of its windows has the focus,
  as SDL's is. The legacy messages stay, so the window menu, Alt+F4 and the cursor's place still work.
- **The keyboard**: MakeCode is the set-1 code, with RI_KEY_E0, RI_KEY_E1 and RI_KEY_BREAK. The dos back end's
  hidset1.h gives the usage. The pump thread writes the key array in place and queues the events (one writer, one
  reader, release and acquire order); `hidb_pump` has nothing to do in `rawinput` alone.
- **The mouse**: the left button is panel 0, the right button panel 1. The place is the cursor's, through
  window.c's `win_point` (the screen under the cursor, in any window).
- **The gamepads** (`rawinput_xinput` and `rawinput_xinput_dll`, `win32/hidxinput.c`, `CTIL_XINPUT`): slots `0..3`
  polled in `hidb_pump` through XInput. `rawinput_xinput` links the XInput library directly (`<xinput.h>`,
  `XInputGetState`); `rawinput_xinput_dll` defines `CTIL_XINPUT_DLL` and loads `xinput1_4.dll` → `xinput1_3.dll` →
  `xinput9_1_0.dll` via `LoadLibraryA`, trying ordinal 100 (`XInputGetStateEx`) first for the Guide button before
  falling back to `XInputGetState`. Stick Y axes invert from XInput's Y-up to Y-down (clamping `-32768`), triggers
  scale `0..255` to `0..32767` (with `> 16384` setting `L2`/`R2`), `dwPacketNumber` changes update `hidb_stamp(slot)`,
  and slot 0 merges `ctil_hid_keypad` over any controller (in `rawinput` alone, slot 0 uses `ctil_hid_keypad`
  alone and slots `1..3` stay disconnected). Checked on Windows by `hid_win32_rawinput`, `hid_win32_xinput`, and
  `hid_win32_xinput_dll` (`tests/lib/hidwin32.c`).

### The winmm back end

tools/ctil/resolute/win32/hidmsg.c (`XSPE_INPUT_HOST=winmm`; `auto` with the `win_gdi` window, so Windows 98's
input). It needs the `win_gdi` or `win_raw` window host (configure refuses another): the messages come to winwin.c's
window procedure, on its pump thread. Its calls are Windows 95's, which Windows 98 has. The key array, the queue and
the touch panels are hidraw.c's, shared through `win32/hidwin.h`.
- **The keyboard**: WM_KEYDOWN, WM_KEYUP, WM_SYSKEYDOWN and WM_SYSKEYUP, which then go to DefWindowProc too (Alt+F4
  and the window menu stay). lParam bits 16-23 are the set-1 make code and bit 24 its E0h prefix [W32-KEYMSG], and
  hidset1.h gives the usage. Pause and Num Lock are not as set 1 has them (both make code 45h, Num Lock with the
  extended flag [W32-KEYMSG]), so they are taken by their virtual keys. A repeat (bit 30 set on a key down) is not
  queued.
- **The mouse**: WM_LBUTTONDOWN/UP is panel 0, WM_RBUTTONDOWN/UP panel 1; the place is the cursor's, as rawinput's.
- **The joysticks**: `joyGetPosEx` [W32-JOY] for JOYSTICKID1 and JOYSTICKID2, slots 0 and 1, at each pump. An axis
  is scaled from `joyGetDevCapsA`'s range to -32768 to 32767 (Y down, as the state has it): X and Y the left stick,
  Z and R the right. Buttons 1 to 4 are south, east, west and north (the dos back end's `4axis` form), 5 to 8 L1,
  R1, Select and Start; the hat (JOY_RETURNPOV, hundredths of a degree) the directions, in eight sectors. An
  unplugged joystick is asked again once a second. Slot 0 merges the keyboard's pad over its joystick.

`win32_hidmsg` (tests/win32/hidmsgtest.c) builds the back end on a win_gdi window as a Windows 98 program, posts
keystroke and button messages as the system makes them, and reads the state back; under wine with
`XSPE_TEST_WIN_WINEPREFIX`, else compiled only. On the D600 (Windows 98 SE) its 9 cases pass. No joystick was on
that machine: the joystick path is checked there only as unplugged (slot 1 off).

## The pad script

`--pad-script`, the control mode's pad commands and `--pad-live` (docs/run.md,
"Scripted input") write slot 0 of the same state, in hid.c, whichever
back end is built. A live press holds its button whatever the script says;
a stick off its centre wins: the device's, then the hand's, then the
script's. A script's stick byte b is the axis `b*256 - 32768`, so a guest
reading 8 bits gets b back. Key commands set `script_keys` and queue key
events.

`--input-dev none` turns the host's devices off for a run
(`(host-hid-devices 0)`, src/run/machine.lisp): hid.c then never asks the
back end, whichever is built, and the state is what the back end `none`
gives with the script's layer over it. Test: `run_hand` (an input back end
that answers something else at every read, tests/run/handdev.c).

## The keyboard as a pad

The sdl3 and dos back ends serve slot 0 from the keyboard with one table
(hid.h `ctil_hid_keypad`), solved from the keys' places by
src/lib/hidkeys.lisp: an ANSI keyboard, the hands on F and J. The pad's
four-control clusters take disjoint inverted-T blocks of keys, each
costing the squared distance of its centre from the cluster's place,
except two conventions that cost 0: the arrow keys the d-pad and W A S D
the left stick (`*hid-key-conventions*`). The single controls take the
remaining keys by `hid-assign`, a key's role first (Enter start,
Backspace select). tools/isagen/keypad.lisp writes the result as
tools/ctil/resolute/hid/hidkeypad.h, which is committed;
`lib_hidkeypad` solves again and requires the committed table to be
exactly the solver's.

| Controls | Keys |
|---|---|
| d-pad | arrows (convention) |
| north west south east | I J K L (the block nearest the face buttons' place) |
| left stick | W A S D (convention) |
| right stick | T F G H |
| L1 R1, L2 R2, L3 R3 | R U, 4 8, V N |
| start, select | Enter, Backspace |

Against the table written by hand before (arrows, X C Z V, Q E, 1 3,
F H, W A S D, I J K L), 10 of 24 controls are on the same keys: the d-pad,
the left stick, start and select. `lib_hidkeys` lists the rest.
