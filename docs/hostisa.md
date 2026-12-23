# Host APIs as command ISAs

## Index

* [The idea](#the-idea)
* [A command ISA, as data](#a-command-isa-as-data)
  * [Commands](#commands)
  * [Resources: the state edges](#resources-the-state-edges)
  * [Events and what blocks](#events-and-what-blocks)
  * [Costs](#costs)
  * [Splits: finer commands](#splits-finer-commands)
  * [Examples](#examples)
* [Ways to wait: block, helper thread, fiber, interleaved polls](#ways-to-wait-block-helper-thread-fiber-interleaved-polls)
  * [Fibers and thin switches](#fibers-and-thin-switches)
* [What the solver decides at build time](#what-the-solver-decides-at-build-time)
  * [The frame around vsync](#the-frame-around-vsync)
  * [The objective](#the-objective)
  * [The search](#the-search)
* [What stays at run time](#what-stays-at-run-time)
  * [The running CPU's tiers](#the-running-cpus-tiers)
* [The RVSDG: grv with host node sets](#the-rvsdg-grv-with-host-node-sets)
* [What each back end declares, and where](#what-each-back-end-declares-and-where)
* [The prototype: x11_xcb + the software rasterizer on Xvfb](#the-prototype-x11_xcb--the-software-rasterizer-on-xvfb)
  * [Xvfb's vsync](#xvfbs-vsync)
  * [The costs (calibrate, fbsd-srv, 2026-12-09)](#the-costs-calibrate-fbsd-srv-2026-12-09)
  * [What the solver chose](#what-the-solver-chose)
  * [Measured (600 frames, the first 10 left out; ms)](#measured-600-frames-the-first-10-left-out-ms)
  * [The guest's frame time as a dynamic input](#the-guests-frame-time-as-a-dynamic-input)
  * [Fiber switches' code forms](#fiber-switches-code-forms)
  * [Audio hosts' waits (the audio agent's question)](#audio-hosts-waits-the-audio-agents-question)
* [The boundary: src/isa or src/hostisa](#the-boundary-srcisa-or-srchostisa)
* [What raw means in a back end's name](#what-raw-means-in-a-back-ends-name)
* [The kit's table (cmake/hostisa.cmake)](#the-kits-table-cmakehostisacmake)
  * [A back end's choices (`:choices`)](#a-back-ends-choices-choices)
  * [What the device's facts let the present aim at, and its paths](#what-the-devices-facts-let-the-present-aim-at-and-its-paths)
* [The run time: one deadline wait a frame](#the-run-time-one-deadline-wait-a-frame)
* [Wait hosts (XSPE_WAIT_HOST)](#wait-hosts-xspe_wait_host)
* [Syncpoint hosts (XSPE_SYNC_HOST)](#syncpoint-hosts-xspe_sync_host)
* [Measured in kits (tests/hostisa/kitrun.sh)](#measured-in-kits-testshostisakitrunsh)
* [The back ends: measured, declared, missing](#the-back-ends-measured-declared-missing)
  * [What the android branch must expose](#what-the-android-branch-must-expose)
  * [Input back ends as hostisas](#input-back-ends-as-hostisas)
* [Resolutes as hostisas: a survey](#resolutes-as-hostisas-a-survey)
* [Open questions](#open-questions)

## The idea

Every host back end (window, GPU present, audio, input) is a **command
ISA**: its API calls are the instructions of a "CPU" (the X server, the GPU
queue, the display controller, the sound card, the kernel), each with
operands, effects, a price and, for some, a wait. A Vulkan present is then
not one opaque call but a short program (acquire, submit, present), and a
build-time solver can schedule it the way an instruction scheduler orders
instructions: reorder what does not depend, hoist work before a blocking
call, split a blocking call into its issue and its wait, and choose for each
wait how it is spent (in place, on a helper thread, on a fiber, or folded
into polls between other work).

The point of it is the scanout. A frame should reach the display just
before the vertical blank that shows it: not early (the input it read is
older than it had to be, a frame of latency), not late (a missed blank, a
frame shown twice), and with no thread spinning or blocked in the API while
there was work to do.

**Build time pays, run time does not** ([meta.md](meta.md)): the command
descriptions, the costs and the choices are all build-time data, one back
end a build (`xspe_host_option`, cmake/switch.cmake). The run time follows a
table. Its dynamic inputs are the display's measured refresh period and
vsync phase, and (measured to pay, below) the guest's frame time fed back
into the lead ("What stays at run time").

A higher-level API (SDL's `SDL_RenderPresent`, GDI's `BitBlt` + `DwmFlush`,
an old console SDK's "swap buffers") is a **strict primitive**: one command
that blocks, with no finer form. The solver can still move work around it
and put it on a helper thread or a fiber; it cannot split it. A lower-level
API (DRM, KGSL, Vulkan, XCB, ALSA's mmap) describes its parts, and the
solver gets every choice.

## A command ISA, as data

One file a back end, Lisp, loaded only in builds of that back end
(`src/hostisa/<option>/<host>.lisp`, below). The forms
(`src/isel/hostisa.lisp`):

```lisp
(defhostisa x11-xcb
  :row ("XSPE_WINDOW_HOST" "x11_xcb")          ; the host row it belongs to
  :clock :monotonic                            ; the clock its stamps are on
  :resources ((conn :queue) (window :surface) (pic :slots 2))
  :sources ((server :round-trip) (vblank :periodic)))

(defhostcmd x11-xcb present-pixmap
  :operands ((pic :slot) (target-msc :u64))
  :reads (pic) :writes (conn window)
  :kind :issue                                 ; returns at once
  :cost (:cpu (:a 2100) :per ((:pixels 0)))    ; ns on the calling thread
  :gives (complete :source vblank)             ; the event it will produce
  :holds (pic :until idle))                    ; PIC is the server's until IDLE

(defhostcmd x11-xcb wait-complete
  :takes complete :kind :wait :on vblank
  :cost (:cpu (:a 900)))                       ; the wake-up's own price
(defhostcmd x11-xcb poll-complete
  :takes complete :kind :poll
  :cost (:cpu (:a 350)))
```

### Commands

A command has:

| Field | What |
|---|---|
| `:operands` | its operands, each a kind: a resource's slot, a count (`:bytes`, `:pixels`, `:frames`, `:commands`), a value another command gave (a cookie, a fence, an image index) |
| `:reads`, `:writes` | the resources whose state it reads and writes (the state edges) |
| `:kind` | `:issue` (returns at once, may give an event), `:wait` (blocks until an event), `:poll` (asks whether an event came, never blocks), `:sync` (an issue and its wait as one call that cannot be split: a strict primitive), `:work` (the kit's own CPU work: the guest's frame, the rasterizer, the mixer) |
| `:gives` | the event an issue produces, and the source it comes from |
| `:takes` | the event a wait or a poll is for |
| `:on` | what a wait or a sync blocks on: `:vblank`, `:fence` (a GPU's), `:period` (an audio device's), `:round-trip` (a server's reply), `:kernel` (a syscall that sleeps), `:queue` (room in a bounded queue) |
| `:holds` | a resource the command lends to the device until an event (a picture until the server's IdleNotify, a swapchain image until it is acquired again, an audio period until it is played) |
| `:cost` | below |
| `:splits` | the finer commands it is made of, below |
| `:fd` | for an event source, whether its wait is a file descriptor (the XCB connection, a DRM fd, a sync file, a KGSL timestamp's sync file, an eventfd): then it can join a multiplexed wait (`kevent`, `poll`) with others |

### Resources: the state edges

A resource is anything whose order matters: the X connection's request
stream, a picture's MIT-SHM segment, a swapchain, a queue, an audio ring's
period, the window's contents. Each has a **state**, as grv's memory has a
state a binding ([meta.md](meta.md), "Run time: an RVSDG per region"): a
command that writes it takes its state and gives the next; one that reads it
takes its state. Two commands with no path between them through values or
states may run in either order, or at once. `:slots N` makes N independent
states (double buffering: picture 0 and picture 1 do not order each other).

### Events and what blocks

An issue gives an **event**, a value that a wait or a poll takes. An event
comes from a **source** with a price of its own (below): a server's reply
(a round trip), a GPU fence, the display's vblank, the audio device's
period. A source with `:fd` can be waited for together with others in one
kernel wait.

### Costs

Every price is in nanoseconds on the build's host model, as the Vulkan
command costs are ([cost.md](cost.md), "The interface": `defvkcost`'s
terms):

* **`:cpu`**: the time the calling thread spends in the call: a fixed term
  `:a` and terms per count (`:bytes`, `:pixels` ...), each `(value stderr)`.
* **`:latency`**: for an issue, the time from the call to its event, on the
  source: a fixed term and terms per count. A vblank's event has no fixed
  latency: it is the next vblank at or after the time the request is ready
  in the server, plus the server's own delay (`:after`).
* **`:through`**: a source's throughput where it is a queue (a GPU queue's
  commands a second, a server's requests).

Where the numbers come from: measured on the build's host as
[cost.md](cost.md)'s are (`tests/hostisa/calibrate`), each with its
standard error, the date and the machine. A wait's price is its wake-up
(the kernel's scheduling of the thread back) plus its lateness, as
`src/core/wait.lisp` prices a wait's ways (sleep, spin, sleep + spin): the
same model, reused.

### Splits: finer commands

A command that is not a strict primitive names its parts, in order, with
the values between them:

```lisp
(defhostcmd vk queue-present-fifo
  :splits ((acquire-issue (img) :gives acquired)       ; vkAcquireNextImageKHR, timeout 0, a fence
           (wait-acquired acquired)                    ; the fence (or a poll of it)
           (submit-copy img)                           ; vkQueueSubmit: the copy, signals RENDERED
           (queue-present img rendered)                ; vkQueuePresentKHR: an issue on the queue
           (wait-presented :optional t)))              ; VK_KHR_present_wait: the vblank it was shown at
```

The meaning of a split is the coarse command: the solver may use either.
When it uses the parts, each is a node of its own, and the wait in it is a
choice of the solver's.

### Examples

| Back end | Its commands |
|---|---|
| Vulkan (`vulkan/present.c`) | `acquire` (an issue with timeout 0 + a fence; or `:sync` with a timeout: blocks for a free image, FIFO), `submit` (an issue: CPU per command buffer, `defvkcost`'s `vkQueueSubmit`), `queue-present` (an issue on the queue; in FIFO a full queue makes it block on some drivers: `:on :queue`), `wait-fence` / `poll-fence` (`vkGetFenceStatus`), `wait-presented` (VK_KHR_present_wait, the vblank's stamp; or VK_GOOGLE_display_timing's past timings) |
| X11, XCB (window `winx11.c`) | every request is an issue (a cookie); `flush` (an issue: one `writev`); a reply's `wait` (`xcb_wait_for_reply`) or `poll` (`xcb_poll_for_reply`); MIT-SHM `put-image` / `copy-area` of a SHM pixmap (an issue, the segment held until the server's reply or completion event); Present's `present-pixmap` (an issue with a target MSC; `CompleteNotify` the vblank's UST/MSC, `IdleNotify` the pixmap back) |
| DRM / KMS (i915 raw, android_kms) | `atomic-commit` with NONBLOCK + PAGE_FLIP_EVENT (an issue; the event on the DRM fd, its stamp the vblank's), `execbuffer2` (an issue giving a syncobj or a sync file), `syncobj-wait` (a wait, `:fd` through a sync file) |
| KGSL (Adreno raw) | `gpu-command` (an issue giving a timestamp), `wait-timestamp` (a wait, `:on :fence`), the timestamp's sync file (`:fd`) |
| Mali kbase | `job-submit` (an issue), the event read on the fd (`:fd`) |
| Android (branch android) | `ASurfaceTransaction` set-buffer with an acquire fence + `setDesiredPresentTime` + `apply` (issues; the release fence an event), `AChoreographer` frame callback (the vblank's source and stamp) |
| ALSA mmap | `avail` (a poll), `mmap-begin` / `mmap-commit` (issues: the period written in place), `wait` (a wait on a period, `:fd` through `snd_pcm_poll_descriptors`) |
| OSS mmap (unix `oss.c`) | `getoptr` (a poll: where the card reads), `write` (`:sync`, `:on :period`, unmapped) |
| PulseAudio, PipeWire | the server's round trips (issues with callbacks: their events come on the main loop's fd) |
| ASIO, AAudio | the driver's callback thread: a **forced helper thread** (`:thread :driver`): the solver cannot move it, only what it does |
| SDL 3 (window, audio, input) | `SDL_RenderPresent` with vsync (`:sync :on :vblank`, a strict primitive), `SDL_PutAudioStreamData` (an issue into a queue), `SDL_PumpEvents` (a poll) |
| The software rasterizer (`screen`) | `:work`, divisible by rows or tiles (each a node), so the rows a scanout needs first can be drawn first |
| Input (hid) | `hidb_pump` (a poll), an evdev read (a poll, `:fd`) |
| DOS hosts | the Sound Blaster's DMA position (a poll: one port read), its IRQ (an event), the VGA's retrace bit (a poll: the only vblank there is) |

## Ways to wait: block, helper thread, fiber, interleaved polls

A wait in a frame's program is spent one of these ways, each priced from
the commands' and the thread model's costs:

| Way | What it costs | When it pays |
|---|---|---|
| **block** in place | the wake-up; the thread does nothing until the event | nothing else is ready (the frame's work is done) |
| **helper thread**: the wait (or the whole tail after it) moved to a thread of its own | a hand-off (a mutex, a condition, the other thread's wake-up), measured; a thread's memory; the resources it touches shared, so ordered by the hand-off | the wait is long and the work after it does not need its event (present.c's display thread today: the vblank's wait off the machine's thread) |
| **fiber**: the wait's tail on a fiber of the same thread, switched to when the event comes | a fiber switch, priced from the two sides' footprints (below), plus the poll that finds the event | as the helper thread, where the hand-off's price matters, or where the API wants the calls on one thread (X11, Android's Choreographer) |
| **interleaved polls**: the wait replaced by polls between later work | the polls' CPU, times how many; lateness up to the gap between two polls | the event's arrival is not on the critical path and the gaps are short |
| **multiplexed**: several `:fd` waits and the next scheduled time as one `kevent` with a timeout | one wake-up for all | the frame's idle time: the pump |

A strict `:sync` command can only be blocked on, or moved to a helper
thread or fiber with all of its wait.

### Fibers and thin switches

A fiber is a stack and a context on a host thread; a switch saves what one
side uses and loads what the other uses. A **generic switch** keeps the
whole of a thread's context: the callee-saved registers (x86-64 SysV: rbx,
rbp, r12-r15, rsp; Win64 also rsi, rdi and xmm6-xmm15), the FP control
word and MXCSR, the TLS pointer (fs base, set by the kernel), the signal
mask (a syscall: `swapcontext` pays it, a hand switch does not), errno,
the stack-guard canary when the fibers' stacks have their own.

The solver knows each fiber's code at build time, so it knows its
**footprint**: which of those it touches. A switch only keeps the union of
the two sides' footprints:

* **declared or derived.** ctil derives a fiber's footprint from the code
  it lowers for it: the registers its functions use across the switch point
  (the switch is a call, so the callee-saved registers the function at the
  switch keeps live), whether any function it reaches touches a TLS
  variable, the floating point (an `f32`/`f64` operation or a call into
  libm: MXCSR, x87's control word), vector registers, `errno` (a host call
  ctil knows sets it), the signal mask (none of the kit's code changes it).
  A host call ctil cannot see into (a driver, libc) is declared in the
  back end's table: its footprint is all unless the table says less
  (`xcb_poll_for_event` touches errno and nothing of the FPU).
* **pinned.** A fiber is pinned to one host thread (`:thread`), and never
  migrates. TLS then needs no switch at all: the TLS pointer is the
  thread's, the same for every fiber on it. Only TLS *variables* whose
  value must differ per fiber need saving, and only by fibers that touch
  them. When only fibers 1 and 2 (each on its own host thread) touch TLS,
  every other fiber on those threads ignores it.
* **the price** of a switch from A to B: a fixed term (the jump and the
  stack pointer) plus each resource in footprint(A) ∪ footprint(B) at its
  own price (a callee-saved register a store and a load; MXCSR `stmxcsr` /
  `ldmxcsr`; the x87 control word; a vector register; errno a load and a
  store; a TLS variable a load and a store; the signal mask a syscall). The
  prices are the host cost model's (`x86-form-cost` of each store, load,
  `ldmxcsr`), so the solver compares "a fiber with a thin switch" with "a
  helper thread" and "interleaved polls" in the same units.

**The switch code's form** is a choice too, priced the same way: a pad a
footprint pair (exactly thin, more code), a few shared pads (footprints
rounded up to the nearest pad: less code, fatter switches), or the switch
inlined at each site (no call and return, the saves merged with the code
around). A save form that takes many registers (s390x STMG/LMG, ARM32
PUSH/POP and LDM/STM, VPUSH/VPOP, AArch64 STP/LDP pairs, 32-bit PowerPC
stmw/lmw) makes inlining and exact pads cheap; x86-64's one store a
register makes them dear. The prices are the host cost model's (the
stores', loads' and branches' classes; [cost.md](cost.md)), the forms the
CPU's (`defhostcpu`), so the choice falls out per host ISA. Size counts
twice: a switch run a few times a frame is cold code, each 64-byte line a
miss from L2 a frame (in the CPU term), and bytes break ties after it.
The prototype's numbers are in its section.

In a frame program the fibers are few and their code is the kit's: the
machine's loop (the guest's frame, the mixer) and the present's tail. A
present's tail that touches only the X connection's state and errno
switches with rsp, rip, the callee-saved registers its frame keeps live
and errno: tens of cycles, against a condition variable's microseconds.

Where a switch is emitted: ctil, as it lowers the fiber's entry and each
switch point (a `(fiber-switch to)` form, a host form of the resolute's
common layer), writes the save and load of exactly the footprint's union;
the resolute gives the stacks and the first entry (`tools/ctil/resolute/
common`: one assembly stub a host ISA, x86-64 and arm64 first). The repo has
no host fiber or coroutine yet: SceFiber (`src/sys/vita/hle/fiber.lisp`)
is a guest's, switched as guest registers in tables, and the deterministic
scheduler (`src/core/sched`) switches guest threads as table rows on one host
thread. Both are the same idea at the guest's level, and show the cost
model's shape; the host's is new work.

## What the solver decides at build time

The program of a frame is a graph: the kit's work (the guest's frame, which
samples its input at its own poll [hid.md, branch hid]; the mixer's
periods; the rasterizer's rows or the GPU's command recording) and the back
ends' commands, with value edges (events, cookies, images) and state edges
(resources). The solver chooses:

1. **the order** of commands with no path between them (a mix before or
   after the present's issue; two flushes made one);
2. **hoisting**: work moved before a blocking call, so that the wait finds
   nothing left to do (the mix of the next audio period before the vblank's
   wait, not after);
3. **splits**: a blocking command used as its issue and its wait where its
   API allows, and the wait put as late as its event's first reader;
4. **each wait's way**: block, helper thread, fiber (and its switch's
   footprint), interleaved polls, or the multiplexed wait;
5. **the frame's schedule around vsync**: the offset before the vblank at
   which the frame's program starts, so that the scanout's issue reaches the
   device in time for the blank (its latency and the server's delay
   included) and no sooner than the margin needs; the input sampled by the
   guest's frame as late as that allows; the mixer's periods put in the
   slack (before the frame's start or after the present's issue), never on
   the critical path; and what the thread does between the present's issue
   and the next frame's start (sleep with a deadline, with the event fds
   in the same wait).

### The frame around vsync

With the refresh period T and the critical path C (the guest's frame, the
rasterizer, the present's issue, the device's latency until the request is
ready for the blank) and a margin m, the frame starts at

    start = vblank(n) - (C + m)

and the scanout lands on vblank(n). The thread sleeps (a deadline, not a
spin, not an API's block) from the present's issue and the slack's work
until the next start. A guest at another rate than the display (50 Hz on 60)
makes some vblanks show the last frame again: the schedule is per guest
frame, aimed at the vblank after its end, and nothing waits for a vblank it
does not use.

### The objective

Lexicographic, in this order:

1. no missed vblank, with the margin from the costs' standard errors (a
   deadline that the costs make likely to miss is refused);
2. the least **latency**: from the frame's start (its input's sample) to
   the vblank that shows it;
3. the least **wasted wait**: time a thread is blocked in an API or spins
   while a node of the graph was ready, plus the polls' CPU;
4. the least CPU in all (hand-offs, switches).

### The search

A frame's program is small: a few blocking commands, a few independent
works. The choices multiply to tens or hundreds: the solver enumerates
them, computes each one's timeline by the costs (a list schedule over the
threads and the sources) and keeps the best. The enumeration is complete,
so the choice is proved best for the model, not sampled
([meta.md](meta.md): proofs, not sampling). A program too large for that
(a GPU host's per-draw commands) goes to the same e-graph and costs the
isel uses (`egraph.lisp`), with SAT for the orderings' constraints; none is
that large yet.

## What stays at run time

| Input | Why it cannot be decided at build time | How it is used |
|---|---|---|
| the display's refresh period T | the display, its mode, a mode switch, VRR, a compositor; Xvfb's own | measured from the completion events' stamps (X Present's CompleteNotify UST/MSC; VK_KHR_present_wait or VK_GOOGLE_display_timing; DRM's page-flip event; Android's Choreographer; DXGI's frame statistics): the mean interval |
| the vsync phase | when the display's blanks are, on the host's clock | the last completion's stamp: the next vblank is that plus k T |
| the guest's frame's measured time | a game's frame costs what it costs, scene by scene | the schedule's C is the build's estimate; fed back, the last frame's when it is more, else an average falling by 1/8 a frame, replaces the guest's term. Measured on the prototype: 11 % less latency than the worst case's table for one or two late frames more in 600 (below) |
| the server's kind of CRTC (a fact, not a measure) | Xvfb's fake CRTC latches half a period early, a real one a few hundred microseconds | a γ between two tables the build made |
| the running CPU's core tiers (big.LITTLE) | a cross build does not know its device's CPU, and one kit runs on several | read once at the host mode's start ([below](#the-running-cpus-tiers)) |

Everything else (the order, each wait's way, the threads and fibers, the
switches' footprints, the offsets as a function of T and C) is a table the
build emits. The run time does one add a step (the phase plus the row's
offset) and one kernel wait a frame.

### The running CPU's tiers

In a run on host threads, `sched-conc-topology` ([src/core/sched/conc.lisp](../src/core/sched/conc.lisp)) asks the
host for its CPU's clusters once, before the first guest thread starts (`host-cputopo-probe`,
[src/lib/hosts.lisp](../src/lib/hosts.lisp): Linux's and Android's sysfs; 0 clusters elsewhere):

* **A tier is the cores of one capacity** (`cpu_capacity`, Arm's relative speed of a core). Where the cores have two
  capacities or more, the tiers, fastest first by capacity times clock, replace the build's clusters in the
  scheduler's table. Where they have one, or the host does not tell, the build's table stays.
* **A host thread keeps to the fast tiers while they have room** (`sched-conc-pin-thread`): from the cluster the solver
  picks for its role (`cc-rt-pick-cluster`) to the next slower ones, until those clusters have a core for each host
  thread of the run, the run loop's included. When they never do, or when that is every CPU, the thread gets no
  affinity and the system places it. So the first guest thread of a 1 + 3 + 4 core phone has the 4 fast cores, not
  the prime core alone, and from the fifth host thread on a guest thread has every CPU.
* A thread's CPUs are chosen as it starts, and stay.

The deterministic scheduler has one thread and reads none of this.

## The RVSDG: grv with host node sets

**Recommendation: yes**, the same RVSDG, with a back end's command ISA as
a node set (`:set x11-xcb`), for the representation; a build-time graph,
not grv's run-time arena, for the scheduling.

* What fits as it is: a command is an effectful node; a resource is a state
  value per binding, exactly grv's memory state a binding; `:slots N` is N
  bindings; an event (a cookie, a fence, an image index) is a value edge;
  the frame loop is a θ; a back end's conditional path (a swapchain out of
  date, a picture whose size changed) a γ. Two commands with no path
  between them are free to reorder, as grv's nodes are.
* A split is an extension the other way round from the isel's: there, an
  extension token's meaning is a subgraph of base tokens, proved equal; here
  a coarse command's meaning is the subgraph of its parts, and the solver
  picks a cover, as the fusion picks between a fused node and its parts.
* What is new: nodes carry time (CPU cost, latency, the source they wait on)
  instead of a fold's meaning, and the scheduling is a timeline over
  threads and sources, not a register allocation. grv's declarations
  (`defgrv-kind` with `:effect t :fold nil :set <host>`) take the commands,
  with the times in a table beside them indexed by the kind's number.
* Why not grv's arena: the frame's program is fixed for a build, so it is
  scheduled once, at build time; nothing about it is built at run time.

## What each back end declares, and where

One file a host-only back end, beside its host row: `src/hostisa/<option>/<host>.lisp`
(`window/x11_xcb.lisp`, `gpu/vk.lisp`, `wait/kevent.lisp`), loaded by
`cmake/hostisa.cmake` for each host `xspe_host_option` resolved; an API
that src/isa describes adds only its waits there (below, "The boundary"). It declares:

1. its `defhostisa`: the row, the clock, the resources, the event sources
   (and which are fds);
2. its commands (`defhostcmd`), each with operands, reads and writes, kind,
   events, holds, costs, and splits where the API has them;
3. its measured costs, with how they were measured (a `calibrate` test in
   `tests/hostisa`);
4. what calls of its own the solver's table calls at run time (the
   resolute's functions, one a command, `CTIL_N(<host>_<cmd>)`), and the
   completion stamps it gives for the refresh's feedback;
5. for a host call ctil cannot see into, its footprint for fiber switches.

| Back end | Must add |
|---|---|
| window x11_xcb | done in winx11.c: Present's `present-pixmap` at the target MSC of the vblank the frame aims at, the `CompleteNotify` / `IdleNotify` events (a special event queue) in place of `CopyArea` + `GetInputFocus`, the completion's UST as the vsync stamp and `frame_vblank`'s; still missing: the connection's fd in the frame's deadline wait (`frame_watch_fd`), so the completions are taken at the machine's pump |
| window sdl3 | strict primitives only; the refresh from `SDL_GetCurrentDisplayMode` |
| window win | DXGI's present (`:sync` with a waitable object: `:fd`-like through `WaitForMultipleObjects`), frame statistics as the stamp |
| Vulkan present (`vulkan/present.c`) | acquire with timeout 0 + a fence (split), present with VK_KHR_present_id/present_wait where the device has them (the stamp), FIFO vs MAILBOX as a resource property (MAILBOX: the queue never blocks, a frame may replace another) |
| i915 raw, android_kms | atomic commit NONBLOCK + PAGE_FLIP_EVENT, the DRM fd; execbuffer2's sync file |
| Adreno raw, Mali raw | the submit's timestamp or event, its sync file or fd |
| Android (branch android) | ASurfaceTransaction's set-buffer + desired present time + apply, the release fences, Choreographer as the vsync source |
| audio (unix: oss, alsa, pulse, pipewire; aaudio, asio, SDL 3) | each host's poll (`taken`, `avail`), its wait's fd, its period as an event source; ASIO and AAudio's callback as a forced thread |
| input (hid) | `hidb_pump` as a poll with its price; nothing to schedule beyond that, the guest's own poll samples |

## The prototype: x11_xcb + the software rasterizer on Xvfb

The scanout of one window/GPU pair, end to end, headless:

| File | What |
|---|---|
| `src/isel/hostisa.lisp` | the forms (`defhostisa`, `defhostcmd`, `defhostcpu`, `defhostframe`), the solver (`hostisa-solve`), the C table (`hostisa-emit-c`), the fiber switches' prices and code forms (`hostisa-switch`, `hostisa-pads`) |
| `src/hostisa/window/x11_xcb.lisp` | x11_xcb as commands: `present-pixmap`, `wait-complete`, `poll-events`, `copy-area` (the show on a server without Present, with its split), the vblank's latch |
| `src/hostisa/gpu/sw.lisp` | the software rasterizer's picture as work, per pixel |
| `src/hostisa/platform/unix.lisp` | a helper's hand-off, a kernel wait's CPU, the deadline wait's lateness; five host CPUs for fiber switches |
| `tests/hostisa/x11.lisp` | the frame (the guest's frame, the mixer's period, the raster, the present), solved for a guest of 6 ms and one of 11 ms; the fiber switches' forms. The ctest `isel_hostisa` checks its output |
| `tests/hostisa/frameloop.c` | the frame loop on Xvfb: `calibrate` (the tables' numbers), `block`, `thread`, `sched` (the solver's table, `-F 1` with the frame's time fed back) |
| `tests/hostisa/run.sh BUILD [DISPLAY]` | the tables, frameloop built with each, every mode on an Xvfb of its own (`:93`) |

The picture is shown with Present's `PresentPixmap` of a MIT-SHM pixmap at a
target MSC (`CopyArea` + `GetInputFocus`, the show without Present, has no vblank to
aim at); its `CompleteNotify` gives the vblank's UST and MSC, the refresh's
feedback (`frameloop.c`'s `vblank_at`: the period over the longest
baseline, the phase the lower envelope of the last 32 stamps, since a stamp
is never early); its `IdleNotify` gives the pixmap back.

### Xvfb's vsync

Xvfb has no display: Present runs on its **fake CRTC**, a server timer
every 16666 us (set in whole milliseconds) on CLOCK_MONOTONIC, the clock
the frame loop reads too. What that means for the numbers:

* the refresh is exact and steady, and nothing is ever scanned out: "shown"
  is the server's copy into the window at the timer;
* its MSC counter turns half a period *before* the copy (it is the rounded
  quotient of the time by the period). A `PresentPixmap` aimed at MSC n must
  reach the server before n's counter turns, 8.3 ms before the copy, plus
  the timer's millisecond rounding: measured, 100 % of presents issued
  9.15 ms or more before the copy made it, 15-17 of 20 at 8.6-9.0 ms, none
  at 8 ms. The table's **latch** is 9.7 ms. A real CRTC's latch is the
  driver's vblank evasion, a few hundred microseconds, so **on real
  hardware each latency below that ends in the latch is about 9 ms
  shorter**; the comparisons between the modes hold;
* the completion event arrives 181 us after its UST (median; p99 246 us),
  the timer's and the server's delay;
* fbsd-srv was loaded (load average 4.6-5.7 from other agents' builds) during
  the runs: the rare late frames are the host's scheduling.

Which latch is in force is a fact of the server, not of the build: a γ at
run time between two tables the build made (fake CRTC or a real one; Present
says which through RandR's CRTCs), not a measured number.

### The costs (calibrate, fbsd-srv, 2026-12-09)

| Command | Median | p99 |
|---|---|---|
| `present-pixmap` (+ `xcb_flush`) | 2.8 us CPU | 17.7 us |
| `poll-events` (none there) | 0.48 us | 0.50 us |
| `wait-complete`: the event after its UST | 181 us | 246 us |
| the deadline wait (`ppoll`) late by | 135 us | 170 us |
| a kernel wait's CPU on the waiting thread | 1.35 us | |
| a helper thread's hand-off (signal to wake) | 2.7 us | 6.4 us |
| the raster, 640 x 480 | 33.7 us | |

### What the solver chose

For each guest, 30 choices (3 anchors x 2 places for the mixer x 5 ways
to wait); `tests/golden/isel_hostisa.out` lists them priced. For both:
**anchored at the vblank, the mixer's period after the present's issue,
the completion's wait in the frame's one deadline wait (`:mux`)**. The
lead is the critical path (guest + raster + issue) + the latch + the
margin (the commands' p99 beyond their medians and the deadline wait's
p99 lateness: 185 us). A fiber prices the same as `:mux` here (a 3 ns
switch: the present's tail touches errno and two registers); a helper
thread costs 8.1 us a frame (two hand-offs and their kernel waits);
blocking costs 1.8 us and, with the 11 ms guest, 0.18 ms of wasted wait
(the event's p99 comes after the next frame's start). The leads: 15.9 ms
(the 6 ms guest) and 20.9 ms (the 11 ms one); a measured latency a little
under its lead is the fake timer's millisecond rounding (a copy can fire
early).

### Measured (600 frames, the first 10 left out; ms)

| Guest | Mode | Latency mean | p50 | p99 | Repeated vblanks | Late | Blocked in the API | Asleep by plan |
|---|---|---|---|---|---|---|---|---|
| 6 ms | block (FIFO's order) | 16.66 | 16.74 | 17.55 | 7 | 5 | 6102 | 0 |
| 6 ms | thread (today's: pace + display thread) | 26.41 | 26.03 | 42.36 | 1 | 1 | 37 | 5984 |
| 6 ms | **sched** | **16.20** | 15.67 | 21.00 | 2 | 2 | 9 | 6002 |
| 11 ms | block | 33.16 | 32.84 | 34.91 | **590** | 590 | 12952 | 0 |
| 11 ms | thread | 31.40 | 31.28 | 32.61 | 0 | 0 | 0.3 | 3037 |
| 11 ms | **sched** | **20.65** | 20.39 | 21.76 | 0 | 0 | 10 | 3054 |

* **11 ms**: the fixed blocking order starts each frame at the completion,
  so its issue (11.5 ms later) misses the latch and every frame is shown
  twice (30 fps on a 60 Hz display, 33 ms); today's paced order keeps 60
  but at a random phase plus the display thread's queue (31 ms); the
  table starts the frame 20.9 ms before the vblank it aims at: 60 fps,
  20.7 ms, and 37 % less latency than today's.
* **6 ms**: the latch (9.7 ms of Xvfb's) dominates; the table is 0.5 ms
  better than blocking and 10 ms better than today's. On a real CRTC
  (latch ~0.5 ms) the table's lead would be ~7 ms against blocking's
  16.7.
* **Wasted wait**: blocking spends 37-78 % of the thread's time blocked in
  `xcb_wait_for_special_event`; the table spends it asleep to a deadline,
  with the connection's fd in the same `ppoll` (9 ms blocked in 10 s: the
  picture's idle waits at start-up).

### The guest's frame time as a dynamic input

The user's rule: a dynamic input only where it measurably helps. Scenes of
6 ms and 11 ms alternating every 120 frames, with 0.5 ms of jitter:

| Mode | Latency mean | p50 | p99 | Repeated | Late |
|---|---|---|---|---|---|
| block | 23.37 | 16.95 | 34.81 | 242 | 243 |
| thread (today's) | 28.13 | 28.13 | 29.54 | 0 | 0 |
| sched, table of the 6 ms guest | 22.71 | 16.57 | 34.04 | 4 | 241 |
| sched, table of the worst case (11 ms) | 21.09 / 21.20 / 20.57 | 20.58 | 29.61 | 1 | 1 |
| **sched + the frame's time fed back** (up at once, down by 1/8 a frame) | **18.84 / 18.71 / 18.46** | 17.06 | 24.33 | 2-4 | 2-3 |

(Three runs where three numbers are given.) The feedback gives **2.3 ms
less latency on average (11 %) than the worst case's table**, for one or
two late frames more in 600 (the first heavy frame of a scene). A
symmetric average (by 1/8 both ways) was worse: 16 late frames at the
transitions. On a real CRTC the share would be larger (the latch no
longer hides it). It is justified: **recommended**, asymmetric, its
margin still the build's.

### Fiber switches' code forms

`tests/hostisa/x11.lisp` prices a frame's five switches between three
fibers (the machine's: six registers, vectors, MXCSR, errno, the canary,
its own TLS variable; the present's tail: two registers and errno; the
mixer's: four registers, vectors, MXCSR) on five host CPUs, each priced
by the build's cost model (core's generic-cpu for every host here: only
x86 has models of its own, docs/cost.md) and its save forms (one register
an instruction on x86-64, pairs on arm64, one STMG/LMG for all on s390x,
one PUSH/POP or VPUSH/VPOP on arm32, one stmw/lmw on ppc32). The switch
code runs a few times a frame, so it is cold: each 64-byte line it has costs
a miss from L2 a frame, which is what code size costs at run time; bytes
then break ties.

| CPU | Best | then | Inline |
|---|---|---|---|
| x86-64 | one shared pad, 28 ns a frame, 150 B | a pad a pair 31 ns, 225 B | 45 ns, 550 B |
| arm64 | shared 56 ns, 128 B | pads 65 ns | 81 ns |
| s390x | shared 34 ns, 204 B | pads 39 ns | 59 ns |
| arm32 | **a pad a pair**, 75 ns, 116 B | shared 78 ns, 80 B | 82 ns |
| ppc32 | shared 145 ns | pads 151 ns | 191 ns |

The choice falls out per CPU (arm32's one-instruction saves make exact pads
pay); inlining loses everywhere at a few switches a frame because its copies
are cold. A switch run thousands of times a frame (a guest's fibers) is hot,
and there inlining wins. A present tail's switch is 3 ns on x86-64 against a
helper's 2.7 us hand-off.

### Audio hosts' waits (the audio agent's question)

PulseAudio's and PipeWire's waits are timers. A pipe written from the pa
loop's write callback would give the frame loop's `ppoll` an fd, at one
`write` (about 1 us, a syscall like the kernel wait's 1.35 us) per request
on the pa loop's thread. It pays only where the audio paces the frame loop,
when the loop must wake for a period, not at its own deadline. The
server hosts never pace (`HOST-AUDIO-INFO` 6 is 0), and the mixer's period
sits in the frame's slack, read by a `taken()` poll (0.5 us) at the frame's
deadline wake. So the pipe never pays for pulse. PipeWire's RT thread gets
no syscall in any case. **Recommended: no pipe.** ALSA's and OSS's wait fds
join the deadline wait as they are.

## The boundary: src/isa or src/hostisa

**hostisa covers the things that could be in src/isa/ but we don't
necessarily care to make guests for.** An API that src/isa already
describes (its commands generated or declared there, its costs and
meanings) is not declared again: only how its calls block is added, in
that ISA's own `wait.lisp`, and the frame's table reads it through
`defhostisa ... :api :<api>`. Everything else is a host-only API, one
table a host in `src/hostisa/<option>/<host>.lisp`.

| Host API | Where |
|---|---|
| Vulkan (the swapchain, fences, present_id/present_wait) | `src/isa/vk` (`gen/cmds.lisp` from vk.xml; `wait.lisp`); the present path's resources and scanout `src/hostisa/gpu/vk.lisp` |
| Metal (`presentDrawable:atTime:`, `commit`) | `src/isa/mtl/wait.lisp`; CAMetalLayer's `nextDrawable` (QuartzCore) `src/hostisa/gpu/mtl.lisp` |
| i915 submission (execbuffer2, GEM_WAIT, syncobj) | `src/isa/i915/wait.lisp` |
| Adreno submission (KGSL, msm) | `src/isa/adreno/wait.lisp` |
| Mali submission (panfrost, kbase) | `src/isa/mali/wait.lisp` |
| DX12, CUDA, DXIL, SPIR-V, Voodoo | their src/isa dirs (no present waits annotated yet) |
| DRM/KMS (atomic commit, page-flip event) | `src/hostisa/gpu/i915.lisp` |
| D3DKMT (Windows WDDM thunks, NVIDIA WDDM escapes/RM) | `src/hostisa/d3dkmt/` and `src/hostisa/gpu/d3dkmt_nv.lisp` |
| NVRM (Linux `/dev/nvidia*` ioctls, QMD v2.01/v2.03/v3.00, shared SASS kernels) | `src/hostisa/nvrm/` and `src/hostisa/gpu/nvrm.lisp` |
| X11 (XCB, Present, MIT-SHM) | `src/hostisa/window/x11_xcb.lisp` |
| SDL 3's window, offscreen, Android's surface control | `src/hostisa/window/{sdl3,none,android}.lisp` |
| Windows 98's window (win_gdi: StretchBlt, PeekMessage) | `src/hostisa/window/win_gdi.lisp` (measured by `tests/hostisa/gdical.c`) |
| Direct3D 8 (Windows 98's DirectX 8.1: LockRect, Present, DrawPrimitiveUP) | `src/hostisa/gpu/dx8.lisp` (measured by `tests/hostisa/d3d8cal.c`); its fixed-function calls in `src/hostisa/d3d8/` (`defcallapi`: the shared planner, `src/core/callplan.lisp`, inverts them for an abstract state; facts asked of the device by `tests/hostisa/d3d8clip.c`) |
| the platforms' threads and waits (pthreads, fibers) | `src/hostisa/platform/{unix,dos,win32}.lisp` (DOS: VBE and the retrace; win32: Windows 98, measured by `tests/hostisa/w32cal.c`) |
| kevent, epoll, io_uring, poll, select, event ports, /dev/poll, pollset | `src/hostisa/wait/<host>.lisp` |
| input back ends | `src/hostisa/input/<host>.lisp` |
| ALSA, OSS, PulseAudio, PipeWire, ASIO, FFmpeg, Win32 windowing (win_raw) | host-only, no table yet |

**One vocabulary.** A call's waits are the same fields wherever it is
described: `src/core/cost.lisp`'s `defapicall` (`*api-call-fields*`:
`:kind :on :operands :reads :writes :gives :takes :holds :fd :splits
:on-mode :cost :price :p99 :after :late`). `defhostcmd` is `defapicall`
under the host ISA's API, plus a grv node kind (`defgrv-kind "isa.cmd"
:set :isa :effect t`); a src/isa API's call says `:price (MODEL GROUP)`,
its CPU a cost model's measured `defvkcost` fit (lavapipe's:
`src/isa/spirv/cost/mesa/lavapipe.lisp`, loaded by the solver alone).
`hostcmd-cpu` reads `:cost`, else `:price`, else the sum of `:splits`.

## What raw means in a back end's name

A `raw` row (`x11_raw`, `wayland_raw`, `io_uring_raw`) has no library of
the API it speaks between the kit and the other side. What it calls
instead depends on the host:

| Host | A raw row calls | Not |
|---|---|---|
| Windows | the Nt functions, by the names ntdll exports | the Win32 functions over them, nor `syscall` with a number of ours: the numbers change from one Windows to the next |
| Linux, FreeBSD | the system calls | the library over them (liburing) |
| A protocol (X11, Wayland) | the C library's `open`, `read`, `write` and sockets, with the protocol written by us | the protocol's library (Xlib, XCB, libwayland) |

Three older names say something else: `win_raw` is a window by plain
Win32 calls, `rawinput` is the name of a Win32 API, and `raw` of
`XSPE_NET_HOST` means the console's layer 2 frames.

## The kit's table (cmake/hostisa.cmake)

Each host the build resolved (`XSPE_PLATFORM`, `XSPE_GPU`,
`XSPE_WINDOW_HOST`, `XSPE_INPUT_HOST`, `XSPE_AUDIO_HOST`,
`XSPE_WAIT_HOST`) loads `src/hostisa/<option>/<host>.lisp` where it
exists; a Vulkan build also loads `src/isa/vk` and the lavapipe model.
A build for one device sets `XSPE_HOSTISA_DEVICE` (`tensor-g4` for the
Pixel 9, `vangogh` for the Steam Deck, `znver1`, `znver2` or `znver4` for a Zen 1, Zen 2 or Zen 4 Linux host): its rows `src/hostisa/<option>/<host>-<device>.lisp` load
after the host's table, and a call they declare again replaces that
call's props (a later `DEFHOSTCMD`). A build that is made on a processor
for itself takes that processor's rows without being told, where a file
says that it was measured on one (`;;;; for: system=Linux march=znver4`),
and prints which; `none` keeps the host's table alone. A phone has to be
named, as the build runs elsewhere.
`cmake/hostisa-kit.lisp` makes the kit's frame: the guest's (its host time
`XSPE_HOSTISA_GUEST_US`, 4 ms, until the run measures it), the GPU host's
`:work` calls, and the present path's scanout calls in order (a GPU host
with `:presents`, else the window's `:shows-picture`, else the
platform's). The solver runs twice, with a fake CRTC's latch and a real
one's, and `<gen>/hostisa_kit.h` gets both rows; the kit is compiled
with `CTIL_HOSTISA_TABLE` and `CTIL_WAIT_<HOST>`.

### A back end's choices (`:choices`)

A back end that can do one thing in more than one way declares the ways
as a choice: `(CHOICE (ALT :needs (FACT ...) :copies N :degrades D
:refuses R :polls P) ...)`. A FACT is a keyword of a probe of the host
(tools/wlprobe for wayland_raw). The prices: `:copies`, the pictures
copied a frame on that way; `:degrades` 1, less than was asked (a present
mode not honoured); `:refuses` 1, the operation refused, said; `:polls`
1, an event seen only when the run asks again (a syscall a check, and no
wake of the frame loop's wait). `hostisa-choose` takes the cheapest
alternative whose needs the facts hold, by (refuses, copies, degrades,
polls, the declaration's order). Each choice must have a floor, an
alternative that needs no fact, or the table is refused. The facts come
from `XSPE_WINDOW_FACTS` (`*kit-facts*`): a list, the probe's (window model
native), or `:dynamic` (every alternative compiled, cheapest first, and the
run takes the first whose facts it finds). `hostisa_kit.h` gets
`HC_<ISA>_<CHOICE>_<ALT>` (the alternative's number),
`HOSTISA_<ISA>_<CHOICE>` (the one chosen, 0 for the run) and
`HOSTISA_<ISA>_<CHOICE>_ORDER`. The ISA of the build's window host also
gets aliases by its family, `HC_WINDOW_<CHOICE>_<ALT>` and
`HOSTISA_WINDOW_<CHOICE>`, so that a resolute which serves every window
host (the screen, the unix resolute) asks for a way without the host's
name: the screen shows display memory in place when
`HOSTISA_WINDOW_GUEST` is not `copy` (docs/window.md). The header is
guarded, so that more than one file of a build can include it. Test:
`isel_hostisa_choose`.

A table can extend another (`:extends PARENT`): wayland_lease is
wayland_raw with one more choice, `display` (`lease` needs
`:wl-drm-lease`; `toplevel` is the floor). It has the parent's calls,
sources and other properties where it gives none, and its own `:row` and
`:choices`. cmake/hostisa.cmake loads the parent's file first, and
`hostisa_kit.h` gets the parent's choices under the parent's names, then
the table's own.

### What the device's facts let the present aim at, and its paths

A vblank source may need facts of the host: Vulkan's `presented` (the stamps of VK_KHR_present_wait) has
`:needs ("VK_KHR_present_id" "VK_KHR_present_wait")`. The kit takes a Vulkan build's facts from its
`gen/vklimits.lisp`: the device's extensions (`XSPE_VK_LIMITS` device or profile), none for `spec` (no
extension is guaranteed), `:dynamic` for `dynamic`. Where they lack a need, the scanout has no source and no
completion (`hostisa-scanout-held`): no `:vblank` or `:completion` row, the frame paces, and `hostisa_kit.h`
says which extensions were lacking. A dynamic build keeps the source: the run's device decides (without
present_wait it gives no stamps, and the frame paces with no grid). Lavapipe has neither, so a build for it
no longer aims at a vblank it can never see.

A present that has more than one way to the display declares them as `:paths`: each its scanout's calls
in order, the pictures it copies a frame and `:degrades` 1 where a frame may go unshown. A call may be
`(CALL :group G :p99 NS)`: priced by its cost model's group G, the path's own measure of the call
(`hostisa-cmd-ns`). The kit makes a frame of each path and `hostisa-path-choose` orders them by their
best choices, by the frame's objective (repeats, latency, waste, CPU), then by (copies, degrades), then
the declaration's order: the measures first. `hostisa_kit.h` gets `HC_<ISA>_PATH_<PATH>` and
`HOSTISA_<ISA>_PATH`, each path's best row in a comment. Vulkan's two (docs/window.md, "Present paths"),
for a run in MAILBOX or IMMEDIATE (FIFO is always copied):

| path | calls | copies | its present on lavapipe | taken |
|---|---|---|---|---|
| `copied` | acquire (timeout 0, a fence), the fence, the copy's submit, present | 2 | 189 us (the call's median, --frame-stats 2) | yes, on lavapipe |
| `direct` | acquire (timeout 0), the frame's submit, present; a frame with no free image not shown | 1 | 21 ms (--present-timing's average, its most 46 ms: docs/todo/gpu.md) | no: its frame misses a vblank |

A path's prices are its device's own: each cost model of the paths' calls says the device it was measured
on (`:vk-device (VENDOR DEVICE)` in its `defcostmodel` `:props`; lavapipe's is Mesa's `10005:0`), and the
paths are chosen only for a build of that device (`hostisa-paths-unpriced`). Any other build (RADV, Turnip,
a spec or dynamic build) gets `HOSTISA_VULKAN_PATH 0` and `HOSTISA_VULKAN_PATH_UNPRICED`, its device's
name: the run keeps the path its present mode gives and says once "present path unpriced for <device>:
<path> kept". present.c reads the constants (the header's constants only, `HOSTISA_CONSTANTS_ONLY`: the
rows are framewait.h's): a MAILBOX or IMMEDIATE run whose table took `copied` copies its frames, and says
so once. Test: `isel_hostisa_vkpath`. The frame's rows are still priced by lavapipe's calls for every
device (cmake/hostisa.cmake).

## The run time: one deadline wait a frame

`src/run/machine.lisp`'s `run-until`: with the table on
(`host-frame-on`), a guest frame runs at once from its start to its end
(the virtual clock may run `*frame-ahead*`, 100 ms, ahead within it), and
the loop waits only between two frames, in `host-frame-wait`
(`tools/ctil/resolute/unix/framewait.h`, included by unix.c):

* the guest's frame just measured is fed back (up at once, down by 1/8);
* the back ends' polls run (`frame_on_wake`: a pending Vulkan present,
  the stamps);
* the next start: `HA_VBLANK`, the vblank it aims at less the lead
  (guest + the rest of the critical path + latch + margin), never two
  frames on one vblank; with no grid yet (no stamps), or `HA_PACE`, the
  virtual clock's due time (`pace-due`);
* one kernel wait to that deadline with the back ends' fds
  (`frame_watch_fd`); each timeout is asked 1/16 short and waited again,
  because FreeBSD lets a timeout be late by 5 %
  (`kern.timecounter.alloweddeviation`: 300 us of 4.7 ms); io_uring's
  absolute `TIMEOUT` is asked for the deadline itself.

The grid: `frame_vblank(seq, ns, msc)` from a presenter's stamps (the
period over the longest baseline, the phase the lower envelope of the
last 32). The row: `frame_crtc(real)` from the window back end, or
`--frame-crtc fake|real`; until a back end says, row 0 (fake) is
assumed and the statistics say "(assumed)". x11_xcb and x11_xlib
(winx11.c) say it from RandR 1.4's providers beside their display
query (a display's server has one, a GPU's driver; Xvfb none), and
refuse by name where the server has no RandR 1.4; window 0's Present
completions (not skipped) are `frame_vblank`'s stamps, each of the
frame it showed (`frame_next` at its PresentPixmap, under its serial),
and a FIFO show of window 0 targets the MSC of the vblank its frame
aims at (`frame_aimed`: the last completion's MSC plus the periods
since its UST, never before FIFO's next). `win_raw` (`winwin.c`) reports
`frame_crtc` from the DXGI output window 0 is on (distinguishing DWM-composited desktop `0` from exclusive
or independent-flip `1`) and stamps `frame_vblank` (tagged via `frame_next`) from DXGI `GetFrameStatistics`
(`PresentCount`, `SyncQPCTime` converted to monotonic QPC nanoseconds) or `D3DKMTWaitForVerticalBlankEvent` on the
active present path, refusing clearly by name when neither is available. `--frame-table 0` keeps
today's order (pace-wait, the display thread) to compare;
`--frame-stats 1` (2: each Vulkan call too) says at the exit the
latency from a frame's start to the vblank that showed it (its present's
return where there is no stamp), late frames, the time blocked in an API
and asleep by plan. Without the table, a frame's "start" is the last
present's return (the machine goes on at once, paced).

Vulkan (`present.c`, functions `show_present`, `show_try`, `show_drain`,
`show_wake`, `stamp_thread`, `stamp_start`, `stamp_stop`, `show_run`,
`show_stop`, `show_thread`'s body, `make_device`'s present_id/wait, and
the window branch of `host_vkp_frame_end`): with the table and a way
other than `:helper`, the frame's end copies into SHOW and shows it on
the machine's thread: `vkAcquireNextImageKHR` with timeout 0 and the
fence, `vkGetFenceStatus`, the copy, `vkQueuePresentKHR` with a present
id; an image not free is retried at the wakes. Where the device has
VK_KHR_present_id + present_wait, a stamp thread waits for each id and
reads the clock; nothing but (frame, ns) pairs comes back. Without the
table, the display thread as before. FIFO or MAILBOX stays the
swapchain's property (the window state's present want).

## Wait hosts (XSPE_WAIT_HOST)

One a build (`cmake/switch.cmake`), `auto` the platform's best: Linux
io_uring, epoll, poll; the BSDs and macOS kevent, poll; Solaris port,
devpoll, poll; AIX pollset, poll; elsewhere poll, select. Windows keeps
its waits and DOS its polling (`native`). Written: kevent, io_uring,
epoll, poll, select (`tests/hostisa/framewait.c` checks each one this
host builds: `hostisa_framewait_<host>`). Declared only (refused at
build): port, devpoll, pollset. Each row's fds: any fd (the X connection,
OSS's and ALSA's poll descriptors, a DRM fd, evdev); select below
FD_SETSIZE.

io_uring (`framewait.h` by `uring.h`'s system calls, the ring the file
and network hosts use too): each watched fd a one-shot `POLL_ADD`, queued
again once it completed, and one `TIMEOUT` to the absolute deadline
(`IORING_TIMEOUT_ABS`, not 1/16 short: an hrtimer with no slack), all in
the one `io_uring_enter` that waits. The native model builds it where
`<linux/io_uring.h>` has `IORING_TIMEOUT_ABS`, `kernel.io_uring_disabled`
is 0 and the kernel is 5.5 or newer, else `auto` goes on to epoll and an
explicit `XSPE_WAIT_HOST=io_uring` is refused naming what it needs.
Android's `auto` leaves it out (epoll from API 35, else poll), and says
so at configure: its app seccomp filter refuses io_uring (Android 13 and
later), and a refused run loses the table; an explicit
`XSPE_WAIT_HOST=io_uring` builds it there, for a run outside an app's
filter (`android_wait_configure`). A
run whose kernel refuses it (no io_uring, a seccomp filter, a kernel
before 5.5) says so once at its start, naming the build's wait host, the
step and the errno, and runs with the table off (pace-wait's order, as
`--frame-table 0`); a run never changes the wait host.

`XSPE_LINUX_VERSION` sets the target kernel as `MAJOR.MINOR`. Its default
`auto` takes the running kernel on native Linux and 6.12 for dynamic or
cross builds. The frame and DRM wait rings request cooperative task work
from 5.19, a single issuer from 6.0 and deferred task work from 6.1, where
the headers provide the flags. Setup retries without them on `EINVAL`.
The network and file rings keep their existing issuer rules.

A presenter's batch joins the same wait by its sync file
(`host-dev-watch`, `src/isa/i915/drm.lisp`): watched for one wake, on every
wait host, after which its place is free. The wait then calls the kit's
entry `present_look`, which retires what the GPU has done and shows its
picture, and goes on to the frame's deadline. The raw Intel presenter does
this (`src/present/i9raster.lisp`). Without the frame table, or where the
kernel gives no sync file or refuses to watch it, the presenter looks at
each frame's end only.

With the io_uring wait host and a target of 5.19 or later, a submitted
binary DRM syncobj can be exported as a sync_file for a one-shot poll.
From 6.6 the driver can instead bind it to a reusable eventfd. The same
completion ring polls the descriptor and reads the counter. The ring
belongs to the render node, separate from the frame timer queue.
A refused ring or unsupported export leaves the original syncobj wait
available with its original absolute deadline. Command submission and
plain sequence waits stay on the driver's ioctls.

| Wait | Late median | p99 | Wake by an fd | Where |
|---|---|---|---|---|
| kevent (asked 1/16 short) | 3.6 us | 28 us | | fbsd-srv, load 20 |
| kevent (plain) | 299 us | 423 us | | fbsd-srv |
| poll (ms, the rest nanosleep) | 1.8 us | 1.19 ms | | fbsd-srv |
| select (asked 1/16 short) | 3.1 us | 0.75-1.04 ms | | fbsd-srv |
| io_uring (raw syscalls, absolute TIMEOUT) | 29 us | 108 us | 28 us | the Linux launchpad (6.12, idle) |
| epoll_pwait2 | 77 us | 161 us | 26 us | the Linux launchpad |
| poll | 64 us | 105 us | 24 us | the Linux launchpad |
| CreateWaitableTimerExW (CREATE_WAITABLE_TIMER_HIGH_RESOLUTION) | 311 us | 485 us | | Windows 11, AMD Ryzen 7 9800X3D (0 early) |

(`tests/hostisa/waitlate.c` on fbsd-srv; `waitlinux.c` on the Linux
launchpad, 500 waits of 4.7 ms each. Linux's 50 us timer slack is fixed,
not a share; FreeBSD's is 5 %.)

## Syncpoint hosts (XSPE_SYNC_HOST)

One a build (`cmake/switch.cmake`), chosen at configure time alongside
the futex/condvar wait path (`futex` always keeps single-object waits;
`core:concplan` decides where multi-object waits use `ntsync`). `auto`
picks `ntsync` on native Linux (with `<linux/ntsync.h>` and
`/dev/ntsync`) and FreeBSD (with `<dev/ntsync/ntsync.h>` and
`/dev/ntsync`) when `XSPE_THREADS_HOST` is on, and `futex` elsewhere;
`-DXSPE_SYNC_HOST=ntsync` builds it explicitly where the headers and
host threads are present, setting the `:sync-ntsync` build switch and
loading `src/hostisa/wait/ntsync.lisp` into the build's concurrency
profile. At startup in host mode, `sched-conc-calibrate` runs one shared
two-thread cross-thread wake probe for both `pthread_cond` and (when
built with `:sync-ntsync`) `/dev/ntsync` to feed `*sched-conc-table*`.
On Windows NT (`unix:Windows`, `win32>=500`), `-DXSPE_SYNC_HOST=nt_raw`
(and `-DXSPE_WAIT_HOST=nt_raw`) selects direct `ntdll.dll` calls
(`NtWaitForMultipleObjects` for scheduler per-slot semaphores, multi-object
syncpoint waits, and frame waits, plus `NtAlertThreadByThreadId` /
`NtWaitForAlertByThreadId` helpers in `tools/ctil/resolute/win32/nt_raw.h`),
loading `src/hostisa/wait/nt_raw.lisp` and falling back cleanly to
`CONDITION_VARIABLE` if `NtWaitForMultipleObjects` is unavailable or fails.

## Measured in kits (tests/hostisa/kitrun.sh)

The NES kit, an image that turns rendering on and spins, 600 frames on
an Xvfb of its own; Vulkan on lavapipe alone (the log names `llvmpipe`);
fbsd-srv loaded by other agents' builds (load 15-23). Latency in ms.

| Kit | Order | Mean | p50 | p99 | Late | Blocked in the API | Asleep by plan |
|---|---|---|---|---|---|---|---|
| sw + x11_xcb | before (pace-wait) | 16.64 | 16.64 | 17.03 | 0 | 36.6 ms | 0 |
| sw + x11_xcb | **table** | **1.74** | 1.72 | 2.50 | 0 | 26.8 ms | 8.9 s |
| vk (lavapipe) + x11_xcb | before (display thread) | 14.95 | 16.63 | 55.1 | 0 | (on its thread) | 0 |
| vk (lavapipe) + x11_xcb | **table** | **2.95** | 2.04 | 42.6 | 0 | | 6.5 s |
| vk (lavapipe), after the window multiplexer | before | 16.64 | 16.64 | 16.98 | 0 | (on its thread) | 0 |
| vk (lavapipe), after the window multiplexer | **table (HW_HELPER)** | **2.05** | 1.96 | 3.05 | 0 | (on its thread) | 8.8 s |

The guest's frame (the NES interpreter's host time) measured 1.75-2.5 ms.
"Before" is the frame spread over its 16.6 ms of virtual time by the
pace; with the table the frame runs at once and waits after its present.
On the multiplexer's present.c the lavapipe-priced table's fake row picks
`HA_COMPLETION` with a display thread (`HW_HELPER`): the present's p99
makes a machine-thread present cost more than a handoff; the frame still
starts at once after the wait. The machine-thread show is kept for one
copied window; direct (MAILBOX, IMMEDIATE) presents acquire with no wait
on the machine's thread already. Neither path had a vblank stamp in these
runs: winx11.c showed by CopyArea (no Present yet; the sw kit's rows were
`HA_PACE`), and lavapipe has neither present_id nor present_wait, so
both ran on the virtual clock's due time (the HA_VBLANK row falls back
with no grid). winx11.c now shows by Present and gives its completions
to `frame_vblank`: the sw + x11_xcb kit's rows anchor at the vblank
(`HA_VBLANK`); the table above predates that. Vulkan's p99 is lavapipe's: its X11 software WSI does the
copy inside `vkQueuePresentKHR` (median 189 us) and in FIFO blocks for
the server now and then (p99 68 ms), on whichever thread presents.

The present's calls on lavapipe (--frame-stats 2): acquire with timeout
0 1.8 us (p99 5.6), the fence 0.22 us, the submit 0.57 us, the present
189 us (p99 68 ms). x11_xcb's CopyArea + GetInputFocus 61 us (mean).

## The back ends: measured, declared, missing

| Back end | State |
|---|---|
| sw + x11_xcb | measured before Present (above); table-driven, aimed at Present's vblanks (`HA_VBLANK`) |
| Vulkan | measured on lavapipe; table-driven; present_wait stamps written, not exercised (lavapipe lacks it: its builds have no vblank anchor); copied against direct priced as paths for the device their prices were measured on (lavapipe: copied taken; other devices keep their path) |
| i915 raw (KMS) | declared (`gpu/i915.lisp`, `src/isa/i915/wait.lisp`); never driven here |
| Adreno raw (KGSL) | measured on two phones (`src/isa/adreno/wait.lisp`, the model's `:kgsl-calls`; `gpu/adreno.lisp`) |
| Mali raw | declared (`src/isa/mali/wait.lisp`) |
| Metal | declared (`src/isa/mtl/wait.lisp`, `gpu/mtl.lisp`); compiled nowhere here |
| DOS VBE / retrace | declared (`platform/dos.lisp`); dos.c has no frame wait yet |
| Android (android_sc) | the show measured as one call (`window/android_sc.lisp`) |
| sdl3 window, none | declared (`window/{sdl3,none}.lisp`) |
| input none, sdl3 | declared (`input/*.lisp`), costs estimates |
| Direct3D 8 (dx8) | measured on the D600 (`gpu/dx8.lisp`, `tests/hostisa/d3d8cal.c`); XSPE_GPU=dx8 (win32 only): `src/hostisa/d3d8/` describes the calls and the shared planner finds them (`d3d8_plan`), `src/isel/d3d8.lisp` matches the measured blend (`d3d8_blend`), `src/hostisa/d3d8/cost.lisp` declares `d3d8-baseline` (`d3d8_cost`), `tests/hostisa/d3d8tex.c` asks the device's texel path, and `tools/ctil/resolute/dx8` makes the calls (the DX8 VRAM presenter was retired; its show of a CPU picture cost more than win_gdi's StretchBlt, 1.38 ms against 0.57 ms at 2x, so pictures go to the screen resolute) |

### What the android branch must expose

The window back end `android_sc` (`XSPE_WINDOW_HOST=android_sc`,
`window/android_sc.lisp`) has `ASurfaceTransaction_setBuffer` with the
frame's acquire fence, `setDesiredPresentTime` and `apply`, and the
OnComplete's release fence (winand.c, its show measured on two phones).
Still to expose: the looper's fd for the deadline wait
(`frame_watch_fd`), or its own wait that takes a deadline; the
schedule's target given to `setDesiredPresentTime` (a CLOCK_MONOTONIC
ns); the OnComplete's present fence or latch time as `frame_vblank`;
`AChoreographer_postVsyncCallback`'s frame time and next expected
vsyncs as the grid; `frame_crtc(1)`.

### Input back ends as hostisas

Each input back end is a table in `src/hostisa/input/<host>.lisp`: its
calls as commands (`:kind` poll / issue / wait, `:cost`, `:fd`), its pump
(`:pump`), a call that blocks until input comes where there is one
(`:blocking-read`: evdev's read), what it delivers, and what the platform
forces:

| Input host | Pump's calls | Delivers | Forced | Cost a pump |
|---|---|---|---|---|
| none | hidb-pump | pad :sample | | 40 ns (estimate) |
| sdl3 | sdl-pump-events, pad-read | keyboard :events :usage, pointer, pad :sample | SDL's event thread where SDL has one (Android, web): `:thread (:forced nil)` on unix | 6.5 us (SDL_PumpEvents 6 us, the coordinator's figure) |
| evdev | read-device a device (non-blocking; `:blocking-read` for a helper) | keyboard :events :linux-key, pointer, pad | | 2 us (estimate) |
| x11_raw, x11_xinput, x11_core | the parse alone: the read is the window's (`:shares-read (:window win-pump)`) | keyboard :events :x-keycode, pointer | | 0.3 us (estimate) |
| ainput | drain-queue (hasEvents, getEvent, preDispatch, finish) | keyboard :android-keycode, touch, pad :android-axis | | 4 us (estimate) |
| rawinput (declared) | get-raw-input-buffer on the window's pump thread | keyboard :pc-set1, pointer, pad :stream :hid-report | `:thread (:forced :helper)` | 3 us (estimate) |
| dos | kbd-ring-read, joy-buttons, joy-axes (the RC timing loop) | keyboard :stream :pc-set1, keyboard :events :usage, pad :sample | IRQ 1 fills the ring: `:producer (:irq 1 ...)` | 0.6 ms, the axes' loop (estimate) |

`:delivers` (the shape proposed to hidsolve, which moves its
`*HID-SOURCES*` rows here):

    :delivers ((DEVICE :form :stream|:events|:sample :encoding ENC :by CALL :cost (:ops N)) ...)

DEVICE keyboard, pointer, touch, pad; ENC :pc-set1, :usage, :abstract,
:linux-key, :x-keycode, :android-keycode, :hid-report ...; CALL the
command that reads it (so the schedule and the representation meet at a
command); `:cost (:ops N)` hidsolve's per-event C cost. Nothing says
where the data is written: hidsolve chooses that.

The solver (`hostisa-input-solve`, src/isel/hostisa.lisp) places the
sample (after the deadline wait, before it, or at the guest's own poll)
and the way (inline, a fiber, a helper thread where there is a blocking
read or it is forced), priced by an event's mean delay until the guest
reads it (half a period, plus the read's distance from the newest
sample, or the handoff for a helper), then the CPU. The kit's header gets
`HOSTISA_INPUT_PLACE`, `HOSTISA_INPUT_WAY`. On every unix host it
chooses **the guest's poll, inline**: a sample's age is then only the
pump's own time, where after the wait it is the guest's whole frame (the
NES reads at its frame's end). A helper thread (evdev) loses by its
handoff (4 us against 2). Several samples a frame (polls interleaved)
only help a guest that reads several times: not offered until a machine
declares its polls. Not wired yet: hid.c's pump runs where the guest's
poll runs today, which is what the solver chose; the header is not read.

## Resolutes as hostisas: a survey

| Resolute | Lines | Describable | Would become | Stays hand-written |
|---|---|---|---|---|
| unix/oss.c | 458 | most: open, ioctls, mmap, GETOPTR polls | `src/hostisa/audio/oss.lisp` | the mmap'd ring's pointer arithmetic |
| unix/alsa.c, pulse.c, pipewire.c | ~1500 | the call sequences, waits | `audio/<host>.lisp` | callbacks' bodies (pulse, pipewire) |
| unix/unix.c | ~4300 | the waits, files, sockets' calls | `platform/unix.lisp`, `wait/*` | signals, the wide space's mmap, main |
| unix/net.c, media.c | ~1200 | net's calls; media is FFmpeg | `net/unix.lisp`; `media/ffmpeg.lisp` | FFmpeg's frame conversions |
| window/winx11.c, winsdl.c | ~1170 | requests, events, replies | `window/x11_xcb.lisp`, `sdl3.lisp` | event decoding into the state |
| hid, sdl3/hidsdl.c | ~1050 | pumps, reads | `input/<host>.lisp` | usage maps |
| vulkan/present.c, vulkan.c | ~7000 | the present, the swapchain, submission order | `src/isa/vk` (wait.lisp, emit) | pipeline caches, records |
| dx12, metal | ~5900 | as Vulkan's | `src/isa/dx12`, `src/isa/mtl` | COM / Objective-C glue |
| adreno, mali, amdgpu, hsa | ~1360 | ioctls' sequences | their `src/isa` | none much |
| dos/*.c | ~4400 | port I/O (VGA, VBE, SB, GUS, OPL, 8042, gameport) | `platform/dos.lisp`, `audio/sb.lisp`... | IRQ handlers, the DPMI entry |
| win32/*.c | ~4800 | Win32 calls, ASIO | `window/win_raw.lisp`, `audio/asio.lisp` | the pump thread, SEH |
| screen, pica, voodoo | ~990 | small | `gpu/<host>.lisp` | the picture copies |

Recommended order: the DOS port I/O (VBE, retrace, 8042, gameport: pure
`in`/`out` sequences), then OSS, then the X11 requests, then the audio
servers, then Vulkan's present into `src/isa/vk`'s emitter. The proof
(one piece generated by ctil from its table, behaviour unchanged) is not
done yet: it needs a ctil form that emits a call sequence from a table's
commands.

## Open questions

Decisions for the user:

1. **The real CRTC's latch** stays declared (`:latch-real`, unverified):
   it needs a display that may be driven. Recommended: measure it on a
   spare display or a VM with a real KMS driver before trusting row 1.
2. **lavapipe's blocking present**: its software WSI copies and blocks
   inside `vkQueuePresentKHR` (p99 68 ms). Done in part: a build whose
   device lacks present_wait has no vblank anchor ("What the device's facts
   let the present aim at"); the frame's calls are still priced by
   lavapipe's for every device until another is measured.
3. **io_uring in the kit**: measured in a harness (29 us late against
   epoll's 77). Recommended: write framewait.h's branch from
   tests/hostisa/waitlinux.c when a Linux kit can be tested.
4. **The NES samples its pads at the frame's end** (before the wait):
   with the table that adds the wait to input latency. Recommended: the
   machine samples at its frame's start (after the wait), or the input
   hostisas' sample point is placed there.
