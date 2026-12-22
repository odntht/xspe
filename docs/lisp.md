# Writing the description

## Index

* [The static subset](#the-static-subset)
* [The core vocabulary (`src/core`)](#the-core-vocabulary-srccore)
* [Instruction sets](#instruction-sets)
* [Host interfaces](#host-interfaces)
* [Packages](#packages)
* [Variants chosen at build time](#variants-chosen-at-build-time)
* [File conventions](#file-conventions)

The description is Common Lisp in two layers.

* **Compile time**: macros, `eval-when`, tables, generators. Any Common Lisp
  that ctil's evaluator supports (lists, hash tables, closures, `loop`,
  `format`, structs). This code runs only inside ctil (and in ECL, when the
  tests' optional oracle checks it).
* **Run time**: the bodies that become C, such as instruction semantics, HLE
  functions and device logic. These must stay inside the **static subset**
  below.

Every file must load and behave identically in ECL and in `ctil --eval`:
the tests compare ctil with golden files, and `-DXSPE_ECL_ORACLE=ON`
checks the same files against ECL ([tests.md](tests.md)).
Use `#+ctil` / `#-ctil` only inside `src/core`.

## The static subset

* Values: integers of a known width, `single-float` / `double-float`,
  booleans (`t` / `nil` as truth values), structs (`defstruct` with a
  `:type` on every slot) and fixed-size typed arrays
  (`(simple-array u32 (128))`). The ctil evaluator keeps the elements of
  such an array packed. A write of a value of another type is an error
  ([ctil.md](ctil.md#memory)).
* Local arrays: `(make-array N :element-type 'T :initial-element K)` in a
  run-time body, T an integer or float type and K a constant (0 when not
  given). A constant N gives a fixed array in the C block of the form; an N
  known only at run time gives a C99 variable-length array, whose size is
  kept in a constant of its own, bounds each index check and `length`, and
  is checked at run time (1 to 65536 bytes, a trap else). The array's
  storage ends with its block: a function that returns it is refused
  (tests/lower/localarr.lisp, tests/reject/localret.lisp).
* No conses, lists, strings, closures or symbols as runtime values. String
  literals are allowed only as arguments of host functions.
* Integers keep their exact CL meaning. Wrap register-width results
  explicitly: `(wrap 64 (+ a b))`. An exact result that does not fit 64 bits
  outside a `wrap`/`ldb`/`logand mask` traps at run time, as a safe CL
  signals an error. A value that may be `nil` cannot be used as a number.
* Declare parameter and slot types with `(declare (type u32 x))` or the
  `deftype`s of `src/core/types.lisp`.
* Control: `let`, `let*`, `setq`/`setf`, `if`/`when`/`unless`/`cond`/`case`,
  `block`/`return-from`, `tagbody`/`go`, `dotimes`, `loop` without
  accumulation (`loop-finish` in a clause goes to its epilogue), calls to other runtime functions, `defhost` calls.
* `defvar`/`defparameter` globals hold static state. Their initial value
  is computed at compile time and emitted as C data; declare their type with
  `(declaim (type ...))`.

## The core vocabulary (`src/core`)

Every semantics body (guest ISAs **and** host helper ISAs) uses the same
forms, so ctil can match the meaning of a guest operation against host
operations. One meaning gets one spelling.

| File | Forms |
|---|---|
| `types.lisp` | `u1`..`u128`, `s8`..`s64`, `f32`, `f64` |
| `bits.lisp` | `wrap`, `sext`, `bit-field`, `bit-at`, `b2i`, `rotl`, `rotr`, `bswap`, `clz`, `ctz`, `popcnt`, `ones`, `carry-out`, `add-overflow`, `saturate`; the helpers moved from the ISAs: `borrow-out`, `sub-overflow`, `even-parity`, `sats`, `satu`, `sats-p`, `satu-p`, `avgr`, `absdiff`, `cls`, `bitrev`, `mulh`, `lut3` ([norm.md](norm.md), topic 7) |
| `undef.lisp` | `undefined`, `undefined-behavior`, `model-choice` (topic 6) |
| `regs.lisp` | register files and flags: `defregs`, `reg`, `reg0`, `set-reg`, `set-reg-ext`, `reg-field`, `set-reg-field`, `set-reg-fields` (topics 1, 2) |
| `exc.lisp` | `raise`, `defexceptions` (topic 3) |
| `flow.lisp` | `defcontrol`, `insn-pc`, `branch-to`, `pc-rel`, `link-address`, `nullify`, `set-reg-load`, `end-block`, `step-begin`, `step-end` (topic 4) |
| `model.lisp` | CPU models: `defmodel`, `model-case`, `feature-case`, `model-value`, `model-has`, `with-model` (topic 9) |
| `float.lisp` | the IEEE 754 primitives on bit patterns ([float.md](float.md)): `fadd`, `fsub`, `fmul`, `fdiv`, `fsqrt`, `ffma`, `frem`, `fround-int`, `fmin`, `fmax`, `fminnum`, `fmaxnum`, `fcvt`, `fcvt-to-int`, `int-to-f`, `feq`, `flt`, `fle`, `funord`, `fcmp-signals`, `fneg`, `fabs`, `fcopysign`, `fnan-p`, `fsnan-p`, `finf-p`, `fzero-p`, `fsubnormal-p`, `fsign`, `fquiet`, `fdefault-nan`, `fdaz`, `fftz`, `fflags` [IEEE754]; the bit views `f32-bits`, `bits-f32`, `f64-bits`, `bits-f64` (CL floats: for what is not a guest's or host's float semantics) |
| `vec.lisp` | `v128`, `lane-le`, `set-lane-le`, `vlanes-le` (canonical: lane 0 least significant), `lane-be`, `set-lane-be`, `vlanes-be` (the big-endian view), `vmap`, `vsplat`; `lane`, `set-lane`, `vlanes` are the deprecated big-endian spellings (topic 5) |
| `mem.lisp` | `mem-read`, `mem-write` with a byte order (guest main memory, a host interface); `defmem`, `mem`, `set-mem`, `ea`, `mem-order`, the ISA's own order and address width (topic 8) |
| `pt.lisp` | page tables described, not written by hand: `defptentry` (an entry's fields), `defptfmt` (a format: the levels, their index bits, the page sizes, the fields' classes, the walk order, the permission rule, whether its faults are recoverable), `defpt` (a table: its formats, storage, bounds and hooks; the build fixes its size); `pt-read`, `pt-write`, `pt-translate`, `pt-span` (the contiguous run, one u128), `pt-map`, `pt-unmap`, `pt-protect`, `pt-entry`, `pt-field`, `pt-reset`, `pt-invalidate`, `pt-layout`, `pt-set-layout`, `pt-full-count`, `pt-form`. Each table has the fine form (each level walked, each permission checked) or the sparse form (an index by u32 of the small page, no checks), from the build switch `pt-sparse` and `XSPE_PT_FORMS`; a format, a table or a build that ctil cannot keep is a transpile-time error (`tests/reject/pt*.lisp`) |
| `kmd.lisp` | a kernel driver's interface for a GPU host with no Vulkan or Mesa between (src/isa/adreno, src/isa/i915): `defkmd-struct` (an ioctl's argument struct, laid out as C lays it out, LP64), `kmd-struct`, `kmd-field`, `kmd-sizeof`, `kmd-off`, `kmd-ioc` (a request number, `:linux` or `:freebsd`: their direction bits differ); drm.h's `drm_version` and `drm_gem_close`; the unix resolute's device primitives `host-dev-*` (open, ioctl, mmap over an argument block) and the reference kernel's block for `ctil --eval` (`dev-ref-open`, `dev-ref-ioctl`, which a driver's host defines again) |
| `host.lisp` | `defhost`, `define-entry` |
| `native.lisp` | `slot-offset`, `entry-address`: a C struct slot's offset and an entry's address, for code that writes machine code (0 in a Lisp, which runs none) |
| `isa.lisp` | `defisa`, `definsn` (its body has its ISA in scope), `with-isa`, `define-executor`, `define-decoder`, `define-index-executor` (the semantics of a decoder's index, for a decode cache), `isa-encode`, `isa-fields-of`; for an ISA that is a table of registers `fields-encoding` (the encoding of a layout) and `insn-field-byte` (a field of a register's value by its name); `defsemantics` (semantics several instructions share, which a tool reads in the body); `defun-in-place` (the same for a function that takes no machine) |
| `gfx.lisp` | the abstract graphics state: `defgfxstate`, `defgfxenum`, `gs`, `gfx-draw`, `gfx-clear` (RSX and Vulkan) |
| `cost.lisp` | cost models (compile time, not semantics): `defcostmodel`, `cost-class-entry`, `cost-units`, `*cost-cpu*`, `*cost-gpu*`; `cost-sem-kinds`, `cost-sem-entry` (a form priced by what its semantics do, under `cost/generic.lisp`'s `generic-cpu`) ([cost.md](cost.md)) |

Bit positions in the core are LSB-0. An ISA whose manuals number bits MSB-0
(PowerPC, SPU) converts inside its own helpers, and its encoding strings are
written MSB first anyway.

## Instruction sets

```lisp
(defisa ppu :width 32 :endian :big :state ppu)

(definsn ppu addi "001110 rt:5 ra:5 si:16"
  (:asm "addi" rt ra si)
  (:doc "Add Immediate")
  (setf (gpr rt) (wrap 64 (+ (if (= ra 0) 0 (gpr ra)) (sext 16 si)))))

(define-executor ppu-execute ppu :illegal ppu-illegal)
(define-decoder ppu-decode ppu)
```

An encoding string lists the instruction word MSB first: `0`/`1` fixed bits,
`.` or `-` bits not decoded, `name:width` a field. In the body, `cpu` is the
state (the ISA's `:state` struct), `insn` the word, and each field is bound as
`(unsigned-byte width)`. The semantics function is `ISA/NAME`, for example
`PPU/ADDI`. Decoders are decision trees generated at compile time.

## Host interfaces

```lisp
(defhost host-mem-read32 ((ea u32)) u32
  ...reference implementation in CL...)
```

A `defhost` is the only way to reach the platform. ctil resolves each call to
the selected resolute's C. The Lisp body is the reference that ECL runs and
that every resolute must match.

## Packages

Each area is a Common Lisp package, named for what it is, never for a
machine unless it is one:

| Package | Area |
|---|---|
| `CORE` | `src/core`: the whole vocabulary, including `cpu` and `insn`, the variables of every `definsn` body |
| `LIB` | `src/lib`: file formats and codecs, guest structs |
| `ISA.<NAME>` | `src/isa/<isa>`: one per ISA, whatever its role in a build (the list below the table) |
| `SYS.FLASH` | `src/sys/flash`: SWF loader, AVM1/AVM2 runtime, and its HLE |
| `SYS.PS3.LV2`, `SYS.PS3.LOADER` | `src/sys/ps3/lv2`, `src/sys/ps3/loader`: the PS3's firmware and loader |
| `SCHED` | `src/core/sched`: the thread machinery that LV2 and Horizon's kernel use (src/core/sched/README.md) |
| `OS.HORIZON.KERNEL` | `src/os/horizon/kernel`: Horizon's kernel, its threads and their synchronization |
| `OS.HORIZON.IPC` | `src/os/horizon/ipc`: Horizon's IPC (HIPC, CMIF, domains, sessions), loaded inside the kernel's area |
| `OS.HORIZON.SERVICE` | `src/os/horizon/service`: Horizon's services (sm, set), their IPC commands, each declared with its body (`defipc-command`) |
| `OS.XBOX` | `src/os/xbox`: the Xbox One's and Series X|S's shared memory map, title start and console DLL HLE |
| `OS.ORBIS`, `SYS.PS4` | `src/os/orbis`: the PS4's and PS5's shared loader and kernel HLE; `src/sys/ps4`: the PS4 |
| `PRESENT`, `ISEL`, `REC` | the presenter, instruction selection, the recompiler |

The ISA packages, one a line in alphabetical order (a new ISA adds its own line):

- `ISA.ADRENO`
- `ISA.AGC`
- `ISA.ALPHA`
- `ISA.AVM1`
- `ISA.AVM2`
- `ISA.AVR`
- `ISA.BFIN`
- `ISA.BF`
- `ISA.BPF`
- `ISA.CBC`
- `ISA.CLIPPER`
- `ISA.CRIS`
- `ISA.CUDA`
- `ISA.DEX`
- `ISA.DX12`
- `ISA.DXBC`
- `ISA.DXIL`
- `ISA.EPIPHANY`
- `ISA.EZ80`
- `ISA.F8`
- `ISA.FRV`
- `ISA.FT32`
- `ISA.HEXAGON`
- `ISA.IA64`
- `ISA.JVM`
- `ISA.M32R`
- `ISA.M6502`
- `ISA.MALBOLGE`
- `ISA.M68K`
- `ISA.MICROBLAZE`
- `ISA.MEP`
- `ISA.MIPS`
- `ISA.MN10300`
- `ISA.MTL`
- `ISA.NDS2D`
- `ISA.NDSGX`
- `ISA.NIOS2`
- `ISA.NV2A`
- `ISA.OR1K`
- `ISA.PDP11`
- `ISA.PICA`
- `ISA.PPC`
- `ISA.PROP1`
- `ISA.PRU`
- `ISA.RDNA`
- `ISA.RSX`
- `ISA.RV64`
- `ISA.S390`
- `ISA.SATURN`
- `ISA.SCORE`
- `ISA.SH`
- `ISA.SM53`
- `ISA.NVSASS`
- `ISA.SPIRV`
- `ISA.SPU`
- `ISA.SUBLEQ`
- `ISA.TILE`
- `ISA.TRICORE`
- `ISA.USSE`
- `ISA.UXN`
- `ISA.TPU`
- `ISA.I432`
- `ISA.U1100`
- `ISA.U1219`
- `ISA.UNIVAC1`
- `ISA.VAX`
- `ISA.VK`
- `ISA.WASM`
- `ISA.X86`
- `ISA.XTENSA`

Every package uses `CL` and `CORE`. An area that needs another uses it:
`SYS.PS3.LV2` uses `ISA.PPC` for the PPU state contract and imports SHA-1
and the guest structs from `LIB`; `SYS.PS3.LOADER` uses `LIB`. A pair's
front-end works in its generic area's package (`ISEL`, `REC`) and exports
its own entry points; `src/rec/ppc.lisp` makes `REC` use `ISA.PPC`.

* Each area's first file is `package.lisp`, with its `defpackage` and
  `:export` list. Export only what other areas use, plus the public entry
  points.
* Every other file, tests included, starts with `(in-package :<package>)`.
* ctil gives C names of description symbols the last component of their
  package: `ISA.PPC::GPR` becomes `ppc__gpr`, `CORE::WRAP` `core__wrap`.
* A name has one definition (#798). ctil refuses a `defun` of a name that
  another file defined, unless the name is declaimed `notinline`: the mark
  of a generic hook a machine (or a test) defines again, such as
  `iso-read` or `rsx-event`, declared `(declaim (notinline ...))` before
  the generic's default, since a compiler may call a function of the same
  file directly. A `defvar`, `defparameter` or `defconstant` of a name that
  another file defined is refused, and so is a `declaim` of a variable's
  type that says another type than an earlier one; each message names both
  places. A file may define its own names again. A file that sets another
  file's variable before that file loads does it with
  `(setf (symbol-value ...))`: a second `defvar` would not have set it.
* A macro is defined in one file only: ctil refuses a `defmacro` of a name
  whose macro another file defined, also one inherited through `:use`, and
  names both definitions, since the first file's expansions would take the
  second with no word (#382). A file may define its own macro again.

## Variants chosen at build time

What differs between builds is decided at transpile time, never tested at
run time. The selected file is loaded (`model/<name>.lisp`, `cost/<name>.lisp`),
and macros expand to the selected branch. The core's mechanism
(`model.lisp`, [norm.md](norm.md) topic 9: `defmodel`, `model-case`,
`feature-case`, `model-value`, `model-has`) replaces the per-ISA spellings,
which are aliases until their ISA converts:

```lisp
(feature-case
  (:estimate-tables (fres-estimate cpu b))          ; the Cell
  (t (fp-div-op cpu 1 #x3FF0000000000000 b)))       ; another PowerPC model
(model-case ((:gekko :broadway) ...) (t ...))
(model-value :cache-line)                           ; a constant
```

## File conventions

* ISAs live in `src/isa/<isa>`, machines in `src/sys/<machine>`, file
  formats in `src/lib`. Each area has a `files.cmake` that appends its
  files, in load order, to `XSPE_LISP` (`package.lisp` first);
  `src/files.cmake` picks the areas of the build (docs/design.md).
* Generated Lisp lives in `<area>/gen/` with a header naming its generator
  and input (with version). It is committed.
* Each file starts with `;;;; name.lisp - one line` and the SPDX line.
