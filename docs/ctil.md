# ctil

## Index

* [Memory](#memory)
* [Names](#names)
* [Workers](#workers)
* [The input digest](#the-input-digest)
* [The run cache](#the-run-cache)
* [Engines](#engines)
* [Cross builds](#cross-builds)
* [Usage](#usage)
* [Lowering](#lowering)
  * [Integers: exact, or trap](#integers-exact-or-trap)
  * [Floats](#floats)
  * [Partial evaluation](#partial-evaluation)
  * [Data and control](#data-and-control)
  * [Weak sections](#weak-sections)
  * [Weak waits](#weak-waits)
  * [Calls once for each page](#calls-once-for-each-page)
  * [Counted loops](#counted-loops)
  * [Independent loops](#independent-loops)
  * [Recognised loops](#recognised-loops)
  * [GPU kernels](#gpu-kernels)
  * [Text](#text)
  * [The C prefix](#the-c-prefix)
  * [Resolutes](#resolutes)

ctil (Clisp TranspILer) is the build-time tool that turns the description
into C99. It is C99 itself (`tools/btil/src`).

| File | Role |
|---|---|
| `lisp.h` | Object model (conses, symbols, 1024-bit integers, floats, strings, vectors, packed vectors, structs, hash tables, streams) and the GC interface |
| `ival.c` | Exact 1024-bit integer arithmetic for transpile-time constants |
| `obj.c` | Cells, symbols, lists, errors, and the mark-and-sweep garbage collector |
| `reader.c` | The standard CL reader: `#+`/`#-` (feature `:ctil`), radix integers, backquote, `#n=` and `#n#` (no circular object), `#.` (evaluated as read; refused under `*read-eval*` nil) |
| `print.c` | `prin1` / `princ`, with `*print-circle*` labels and `*print-readably*` (an error for an object that does not read back) |
| `worker.c` | Worker processes for a long search (below) |
| `digest.c` | The digest of what an evaluation read, for the search cache (below) |
| `runcache.c` | A whole run kept in a cache outside the tree, `--cache` (below) |
| `engine.c`, `engine.h` | The engines: ctil's own parts written in the static subset, lowered into ctil and run as C (below) |
| `paths.c` | Where the build's tree has the prelude and the symbols' file |
| `eval.c` | The evaluator: special operators, non-local exits, lambda lists, multiple values |
| `builtin.c` | Built-in functions: numbers, lists, strings, hash tables, structs, `format`, streams |
| `lower.c` | Lowering of the static subset to C99 |
| `../lisp/prelude.lisp` | The standard CL macros and functions written in Lisp (`setf`, `loop`, `defstruct`, ...) |
| `../resolute/` | C99 implementations of the host interfaces, per platform |

## Memory

Every Lisp object is a cell of a mark-and-sweep heap. The roots are the
symbol table, registered static variables, and a conservative scan of the C
stack and registers. Strings, vectors, struct slots and hash arrays are
malloc'd and freed with their cell. The small integers -256..1023 are shared.
The evaluator caches macro expansions per form, and the cache is cleared at
each collection.

`make-array` makes a packed vector (`K_PVEC`) for these element types,
after their deftypes:

* an integer type of 64 bits or less (`u8`, `u32`, `s64`, `bit`, `(mod n)`)
* `single-float` and `double-float`

A packed vector keeps each element at its own width: 1, 2, 4 or 8 bytes, or
a C float or double. It does not keep a 4-byte handle for each element, and
the collector does not scan the elements. When the initial element is 0 or
+0.0, or when there is no initial element, the memory comes from `calloc`.
Thus a page that the Lisp does not write costs no memory. A store of 33M
`(unsigned-byte 32)` elements costs nothing until the Lisp writes to it.

* `aref` of a packed vector gives the same value as a simple-vector does: an
  integer, or a float of the element type.
* `(setf aref)`, `(setf elt)`, `fill`, `replace` and `:initial-contents`
  signal an error when the value is not of the element type, as a safe CL
  does.
* `svref` takes only a simple-vector, as in CL: use `aref`.
* `typep` reads the element type of `(simple-array et (n))`, `(vector et)`
  and `(array et)`: it compares the array's element type with
  `(upgraded-array-element-type et)`. `type-of` gives
  `(simple-array et (n))`, and `array-element-type` gives the element type.
* The printer writes a packed vector as `#(...)`, and the reader makes a
  simple-vector from it.
* `lower.c` writes a global's packed vector as the same C as a
  simple-vector of the same values.

The conses an evaluation needs only while it runs (a call's argument list,
the bindings of a lambda list, LET and MULTIPLE-VALUE-BIND, the entries of
BLOCK and TAGBODY) are not heap cells: they come from the evaluator's stack
and go back when their form returns or is left by a non-local exit. What
could keep one past that copies it to the heap first: a closure (its
environment), a &rest list, LIST and VALUES. A collection that finds one held
by a heap object or a root stops ctil with an internal error.

* `ctil --gc-stats` prints each collection.
* `ctil --gc-stress N` collects every N allocations (to test the GC).

## Names

A symbol's name, and a package's, is a view `{pos: u32, size: u32}` into one pool of
names (`names.c`, `names.h`), not a string of its own:

* The pool keeps each byte string once: a hash set of `u32` positions over records of
  `[hash u32][size u32][bytes][NUL]`, in chunks of 1 MiB that never move. Two equal names
  have the same view, so `NV_EQ` is one compare of integers, with no `strcmp`.
* `pos` 0 is no name (`NV_NONE`), and its bytes are `""`. An empty slot of the set is 0.
* The pool frees nothing: a gensym's name stays for the run, and the sweep frees no name.
* The names that ctil's C tests for are in `names.def`, `NM(id, "NAME")`, interned once at
  the start: `sym_is(x, NV(LET_star))`, `core_sym(op, NV(FADD))`. A table of names
  (`nv_member`) keeps their views after its first call.
* A lookup of a name that the pool does not have finds no symbol at once.

## Workers

The evaluator keeps its state in globals with no locks, so a long search
runs on more cores in copies of ctil, not in threads (`worker.c`).
`worker-map` (`src/core/worker.lisp`) forks the workers after the setup.
The items wait in one pipe that every worker reads, so a worker that ends
an item early takes the next. A worker prints each item's result when the
item ends, with `*print-circle*` labels (`#1=`, `#1#`) for what the result
holds more than once, so the result that ctil reads back has the same
sharing; two items' results share nothing, whichever worker took them. A
result must read back (`*print-readably*`): a hash table, a struct or a
function in it is the item's error. ctil puts the results in item order,
writes what each item printed in that order, and adds the counts of
`*worker-counts*`. A worker that fails stops the others, and ctil stops
with the item and the worker's error. A function that leaves the map in a
worker (a `throw` or a `return-from` to a place outside it) is such an
error. When ctil itself ends (killed, a timeout, a crash), the system ends
each worker with it at once, in the middle of its item (Linux's
`PR_SET_PDEATHSIG`, FreeBSD's `PROC_PDEATHSIG_CTL`), so none is left at work;
elsewhere (macOS) each worker stops at the item under way and says so on
stderr.

* `ctil --workers N` (1 to 256) gives the count. The default is 1. With one
  worker, a map with `:failed` starts a worker to isolate errors and give
  each failed item its own result. An error in `with-run-errors` ends the
  run all the same: a search's error is a refusal, which the search cache
  keeps, and one of the cache itself must not be. Other maps run in ctil
  itself.
  Where there is no `fork` or Win32 worker spawning
  (MS-DOS), the count is always 1. It is 1 in a worker too: a map inside a
  map runs in the worker that meets it. The build's searches take
  `XSPE_CTIL_WORKERS` (the build's `ctilw.rsp`, below); a test takes its
  count from its own response file (`xspe_ctil_opts`, `tests/CMakeLists.txt`).
* The plans are the same with any count only when a search gives an item
  the same result whatever items it did before it (`isel_workers`).
* A worker repeats the work that a cache of the search shares between
  items (the prices of the plans, the lane tiles), so the time does not
  fall as 1/N.
* A worker is a copy of ctil, and the memory that it fills is its own: about
  0.3 GiB for an SPU or PPU worker, 1.2 GiB for an AArch32 worker.

## The input digest

A search's result follows from what ctil read before it, and from ctil
itself. `digest.c` notes each input in order: the bytes of each file loaded,
the path and the bytes of each file opened for reading, the path of a probed
file and whether it is there, each setting the Lisp reads (`%setting`,
ctil's `--set`), once however often it is read. Not where a plan set is
(`plan-set`: [isel.md](isel.md#plan-sets)), and not the
path of a file loaded: the same bytes from another file are the same input.

* `(%input-digest NAME)` is SHA-256 of ctil's identity, the notes so far and
  NAME, as 64 hex digits. Two evaluations that read the same things before
  they ask give the same digest.
* The identity is that of ctil's sources (`cmake/ctilid.cmake`): its C, the
  Lisp it loads first, its engines' Lisp and the containers' bounds a flag
  gives. One commit has one identity on every machine, so a search that one
  machine did serves the others. The compiler, its flags and the build CPU's
  cost model (which picks how an engine's loop runs) are not in it: they
  change the time of a result and not the result. A build that makes no
  identity (`tools/gui`) has the binary's digest in its place. `eval_digest`
  checks it with another build of the same sources.
* `(%ctil-build)` names the build that runs: the first digits of the
  binary's own digest, the system and the processor. An entry of
  the search cache ends with a line of it for each build that found it. One
  in 20 of the entries that another build wrote is searched again, once by
  each build, and held to what it finds; another plan is an error that names
  the file and both builds ([isel.md](isel.md#the-search-cache)).
* The run cache keeps the binary's digest in its key: ctil's own tests run
  through it, and a ctil that a compiler made wrong must not be given the
  results of a right one. The binary counts without the paths of the prelude
  and of the symbols' file, the only bytes in it that say where it was built
  (`paths.c` holds them in a field of a fixed length). Debug information
  holds paths too: a build with it (`RelWithDebInfo`, `Debug`) shares its
  runs with the trees of its own folders alone.
* `(%form-digest NAME TAG)` is `%input-digest` of one tag: of each file
  loaded with a tagged form (`(%form-tag TAG OWNED...)`, which core's
  `REGISTER-INSN` gives each instruction with its function), only the forms
  of TAG, the untagged ones and those that define a symbol their tags do not
  own (a function, macro, variable or property: `ctil_form_def`), each with
  its place among them. An edit of another tag's form leaves it the same.
* `(%cache-read PATH)` gives the file PATH as a string, NIL when there is
  none, and `(%cache-write PATH STRING)` writes it through a temporary file
  renamed over PATH, so that a reader gets the whole file or none. Neither
  is an input: a search that ran and one that a cache gave back leave the
  same notes for what comes after.
* `ctil --workers` is not an input: the plans are the same with any count
  (`isel_workers`).

PAIR-SEARCH keeps a pair's plans under that digest in the build's search
cache ([isel.md](isel.md#the-search-cache)); `eval_digest` tests the notes.

## The run cache

`--cache DIR` keeps whole runs in the folder DIR, as ccache keeps
compilations (`runcache.c`). What a run gives (what it prints on both
streams, and the file `--emit` writes) follows from ctil itself, the mode and
its options, the files it was started with, and whatever the Lisp reads
besides: a setting (`--set`), a file that it opens, loads or probes.

* The first four are known before anything is evaluated, and their digest is
  the run's key: ctil as the input digest has it, `--eval` or `--emit`, the
  resolutes and the prefix, and of each file its bytes and its name after the
  last `/` (the emitted C says `name:line` where a check may fail). The
  folders of the files are no input. The key also holds every option of
  every mode with its last value, in one order (`main.c`'s `key_option`), but `--workers`,
  `--time`, `--profile`, `--profile-us` (their values the output does not
  show) and `--set` (an input when the Lisp reads it): `--gc-stats`,
  `--gc-stress`, `--independent` (the C `--emit` writes), `--indep-debug`,
  `--plan-debug`, and an option added later, until `unkeyed_options` names
  it.
* `DIR/<key>.inputs` lists, for each run kept under the key, what that run
  read besides (a line for each: its kind, how it read, its name) and the
  name of its result, then how the run was started, which is no input: its
  time, the plan searches it took from their cache, its folder and its
  arguments (`cmd` lines). `DIR/<result>.run` is a result: the emitted file,
  then stdout, then stderr.
* A run whose key has a kept run that read besides what reads the same now
  takes that result: it writes the file, prints both streams, says on stderr
  `ctil: the run cache had this run: <file>`, and evaluates nothing. Any other
  run goes on as without `--cache`, its streams copied on their way out, and
  is kept when it ends well (`ctil: this run is kept in the run cache:
  <file>`).
* Not kept, each said on stderr with why: a run whose Lisp opened a file for
  writing (a run taken from the cache would not write it), one that read
  something two ways, one whose files changed while it ran. A run that fails
  is not kept, and says nothing more than its error.
* A run that names a folder of its files in what it gives (a warning's
  `path:line`) is kept for the runs started with the same paths alone:
  another tree runs its own and is kept beside it. `(%say text)` writes
  `ctil: text` on stderr, with no path.
* `--cache-verify` runs a kept run again: a run whose key has a kept run that
  reads the same now evaluates all the same, takes no plan search from its
  cache (`%cache-read` gives NIL, `%cache-write` writes nothing; the kept
  answers of the prover's solver are read, and each is solved again and
  compared), and holds
  what it gives to the kept result: the emitted file and stdout byte for
  byte (stderr is not held, as between two kept runs), and what it read
  besides line for line. Either one that differs stops ctil (exit 1) with
  both named, this run's bytes in `DIR/<kept>.differs`: an input of the run
  is not in its key, a false green. A run with no kept run of its inputs
  exits 3 before it evaluates anything, and one whose inputs changed while
  it ran (another tree's checkout) exits 3 at its end. It keeps nothing. `tools/ci/cache-verify.py` starts a few kept
  runs again this way, from their `cmd` lines (`ci_cache_verify`, docs/tests.md).
* What a run reads that is in neither, and why it cannot change the bytes:
  * `ctil --workers`: the plans are the same with any count (`isel_workers`),
    and what the workers read is noted as what ctil reads.
  * The clock (`get-internal-real-time`): it bounds a plan search, and a
    search past its limit ends the run with an error, which is never kept;
    and it times the proofs under the setting `prove-times` (`--set
    prove-times=1`), which the Lisp reads, so one in the run's list.
  * What `%cache-read` reads: a kept search is the search's own result
    (`isel_searchcache`). A run that is taken writes nothing to the search
    cache.
  * The folders of the files it was started with, unless the run names one
    in what it gives (below).
  * The process: its id names temporary files only; objects are indices
    into containers, never addresses, and STOKE's chains start from fixed
    seeds.
  * The host's CPU reaches ctil as a file (`gen/hostcpu.lisp`), and ctil
    compiled for it is another binary: both in the key.
* A file that the build generates holds no path of its tree, for its bytes are
  in both digests: a driver of `(load "/a/tree/...")` forms makes its run and
  each plan search in it that tree's alone. The files of a run are its
  arguments, in order (`cmake/isplans.cmake`; `ctil_bulkcache`).
* The folder of the search cache is in the list of a run that searches
  (the setting `search-cache`, which the Lisp reads): trees that
  share the run cache share the search cache too, or the runs that search
  are kept apart.
* Two runs with the same inputs give the same bytes. A result that differs
  from the one kept under its name (the file, or stdout) stops ctil with
  both named: the second is left in `DIR/<result>.differs`.
* `--cache-max MIB` is the most DIR's files may take (0, the default: no
  limit), counted in the blocks they take on the disk: a file system that
  compresses (ZFS, btrfs, NTFS) keeps a result, C text, in a fraction of its
  size, and a sparse file's holes take nothing. A file written in the last
  minute counts its size, as such a file system gives its blocks only once
  they reach the disk. Past it, a run that keeps a result removes the files
  taken or kept longest ago, and what a run that died left a day ago or more
  (`*.tmp`). Nothing else is removed: delete the folder to empty it.
* The copy of the streams is a process of its own (or threads of its own on
  Windows): where there is neither (MS-DOS) `--cache` is refused.

The build passes `XSPE_CTIL_CACHE` and `XSPE_CTIL_CACHE_MAX`
(`cmake/ctilcache.cmake`) to the runs that cost the most: the machine's C
(`kit.c`) and the plans and tables of `cmake/isplans.cmake`; and to every
test that runs ctil ([tests.md](tests.md#the-run-cache-and-ccache)).

* empty (the default): `<build>/ctil-cache`, so each tree
  keeps its own: a branch switched back, a change taken back;
* an absolute path: a folder that trees share. A new tree of sources that
  another tree built takes its runs and runs no ctil step;
* `OFF`: nothing kept, every run runs. Any other value stops the configure,
  named.

`XSPE_CTIL_CACHE_MAX` (8192) is the folder's limit in MiB. `eval_runcache`
tests the cache against runs without one, and `kit_runcache` emits the
build's `kit.c` again without it and compares the bytes.

The C that ctil emits is compiled through ccache when it is installed, in the
build and in the tests
(`XSPE_CCACHE`, `cmake/ccache.cmake`: empty for that, `ON` to require it,
`OFF` for none; a `CMAKE_C_COMPILER_LAUNCHER` that is set stays). ccache's
base directory is the build tree, and `kit.c`'s compile names no path outside
it (the resolutes' headers by the link `<build>/resolute`), so a tree whose
`kit.c` and headers hold the bytes another tree compiled takes its
`kit.c.o`. `XSPE_CCACHE_DIR` is ccache's folder for the build: empty for
`CCACHE_DIR` of the environment at the first configure, else ccache's own;
or an absolute path. `build_ccache` tests the launcher on two trees.

## Engines

An engine is a part of ctil written in the description's static subset
([lisp.md](lisp.md#the-static-subset)) instead of C: the Lisp is the one
definition, ctil lowers it into itself, and the evaluator runs that C in
place of the Lisp. The engines are the e-graph's store
(`src/isel/egcore.lisp`, which `src/isel/egraph.lisp` uses), the prover's
and-inverter graph and CDCL solver (`src/isel/satcore.lisp`, which
`src/isel/prove.lisp` uses), the flat e-graph of equality saturation
(`src/isel/fegcore.lisp`, which `src/isel/feg.lisp` uses), the fusion cover (`src/isel/fusecore.lisp`,
which `src/isel/fuse.lisp`'s `fuse-cover` uses), the light tests of
disjoint regions (`src/isel/regcore.lisp`, which `src/isel/region.lisp`
uses), the term bank, the snippet DBs and the
constant-hole solvers (`src/isel/holecore.lisp`, which `src/isel/rules.lisp`
and `src/isel/holes.lisp` use), STOKE's MCMC chains
(`src/isel/stokecore.lisp`, which `src/isel/stoke.lisp`'s `%stoke-search`
uses), and MCA's analytic price of a block (`src/isel/mcacore.lisp`, which
`src/isel/mca.lisp`'s `mca-dag-cost` uses: the x86-64 cover prices each
candidate with it), the cover's match batch (`src/core/matchcore.lisp` and `src/core/grvcover.lisp`, which
`src/isel/tile.lisp`'s `batch-match` and cover frontier batching use), the declarative multi-target GPU kernel compiler engine
(`tools/ctil/src/kernplan.lisp`, sharing `tools/ctil/src/kernbase.lisp` and driving the shared RVSDG core in `src/core/grv*.lisp` across all proved compute ISAs in `*KERN-TARGETS*`: `grvspv` for `"vk"` SPIR-V, `grvrdna` for raw Linux `"amdgpu"` GFX10.3 wave32 RDNA2, `grvsm89` for raw Windows `"d3dkmt_nv"` SM89 Ada SASS, `grvadreno` for `"adreno"` Qualcomm ir3, and `grvi915` for `"i915"` Intel Gen9 EU), the sibling GCN 5.1 / Vega GFX9 wave64 kernel engine (`tools/ctil/src/kerngfx9.lisp`, prefix `krng9`, compiling `grvrdna` under `src/isa/rdna/model/gfx90c.lisp` `[VEGAISA]` for raw Linux `"amdgpu_gfx9"`),
and ctil in Lisp (`tools/btil/README.md`): its heap
(`tools/ctil/src/heap.lisp`), its reader into the heap (`read.lisp`) and its
printer (`print.lisp`) and its evaluator (`eval.lisp`, `evprim.lisp`), the engine `ctilcore`. An engine keeps its state in one store
(`defstore`, `src/core/host.lisp`): a struct of counters and fixed-size
typed arrays, whose capacities the engine's file gives.

* An engine's entries are `(define-engine-entry engine name c-name
  lambda-list body...)` (`src/core/host.lisp`): a `define-entry` of their
  own list, `*ctil-engines*`, so a kit that loads the file lowers none of
  it. Every argument has a declared integer type, of 64 bits at most, and so
  has the result.
* The file ends with `#+ctil (%engine 'name)`. That names the file as the
  engine's, and from there on the evaluator runs the entries as the C this
  ctil was built with, when the file is byte for byte the one the C was
  lowered from (its SHA-256 is in the C). Another file of that name (an
  experiment's copy) runs as Lisp, and ctil says so on stderr. A ctil built
  without the engine runs the Lisp and says nothing: that is the first
  stage, below. ECL runs the Lisp.
* `ctil --emit OUT.c --engine NAME --prefix P FILES...` lowers the entries
  of engine NAME instead of the kit's, with no resolute (`-R` adds some), and
  writes after them `P_trap` and a table of the entries for the evaluator
  (`engine.h`: each entry's symbol, its arguments' and result's types, and
  a call through one signature).
* A call whose argument is not an integer of the entry's type is an error
  that names the value and the type. A trap of the lowered code (an index
  out of its array, an integer that does not fit) is an error of the call
  that ran it: the engine's state is then of no use until it starts again.
* `(%engine-digest 'entry n)` is the SHA-256 of the numbers the entry gives
  for 0 to N - 1, of the engine's C and of what compiled it
  (`CTIL_ENGINE_BUILD`, `tools/ctil/CMakeLists.txt`): a name for what the
  engine answers from those numbers alone, which the ctil of a later commit
  gives too while the engine's C is the same. NIL when the entry runs as
  Lisp, and in a ctil made by xcc, whose build says no flags.
* `(%natives nil)` turns the engines off with the other natives: the Lisp
  runs, on the Lisp's own copy of the engine's globals. `isel_egnative` runs
  the same random e-graphs both ways and compares every answer, as
  `isel_satnative` and `isel_fegnative` do for the other engines.
* A loop of an engine whose iterations are independent (each reads the
  store's inputs and writes only its own slots) has its iteration as a
  function of the index (STOKE's chain, `stkk-chain-item`; the bank's items,
  `hlk-try-item`; the cover's candidates, `mtck-item`). ctil recognises such a
  loop from its accesses ([Recognised loops](#recognised-loops)) and plans it
  as an independent loop: STOKE's chains, the bank's items, and the
  multi-subject cover batch (`MTCG-RUN` in `src/core/matchcore.lisp` /
  `src/core/grvcover.lisp`) are all proved independent automatically without
  `(declare (independent))` and lower to multi-backend GPU kernels ([GPU
  kernels](#gpu-kernels)).

ctil is built in three stages (`tools/ctil/CMakeLists.txt`), as a compiler
that compiles itself: `ctil1` has no engine and lowers them into `ctil2`;
`ctil2` lowers them again into `ctil`, the one every other step runs. The
lowering asks one engine, plancore, for the plan of each independent loop
(declared or recognised, below), which `ctil1` does not have: its C differs
there, and the third stage is the one built with the engines' plans. `ctil`
lowers each engine again, and its C must be the bytes `ctil2` gave (the
fixed point; `ctil_stages_<engine>`, `tools/ctil/stages.cmake`). The engines
are lowered with `--recognise` (below); a kit is not yet. `kernplan` and `kerngfx9` are lowered only in stage
2->3 (after `ctil2` proves each compute target's `core:grv` plans), leaving `ctil1` and `ctil2`
free of them. The build lists the stage-2/3 engines with each one's C prefix
and the files it is lowered from (`ctil_engines`, `ctil_engine_prefix_<name>`,
`ctil_engine_lisp_<name>`).

## Cross builds

ctil runs during the build: every step that lowers Lisp to C (the kit,
the plans, the tables, the tests' ctil) runs `$<TARGET_FILE:ctil>`. In a
cross build (a toolchain file, `CMAKE_CROSSCOMPILING`) the build's C
compiler makes programs for the target, which the building machine cannot
run. There `ctil`, `ctil2` and `ctil_moved` are imported targets, programs
of the building machine (`tools/ctil/host.cmake`), and the steps name them
as in a native build. A native build does not change: it makes ctil in
its three stages, as above.

* By default the build makes them in the external project `ctil_host`
  (`tools/ctil/host`, in `<build>/tools/ctil/host`): ctil's three stages,
  made by the building machine's C compiler, before the first step that
  runs ctil. That compiler (`cmake/buildcc.cmake`) is the first of
  `-DXSPE_BUILD_CC`, `CC_FOR_BUILD`, `HOSTCC` (the variables
  `tools/dist/dist.sh` and `tools/gui/Makefile` take), and `cc`, `gcc` or
  `clang` on the PATH. Its flags are `-DXSPE_BUILD_CFLAGS` and
  `-DXSPE_BUILD_LDFLAGS`: the environment's `CFLAGS` and `LDFLAGS` are the
  target's. Configure says which compiler it found
  (`-- Cross build: ...`). `cmake/hostcpu.cmake`'s probe of the building
  CPU is made by it too.
* `-DXSPE_HOST_CTIL=<ctil>` gives a ctil of the building machine that is
  already built, from the same revision (another tree's `ctil`): the build
  makes none, and runs it for `ctil`, `ctil2` and `ctil_moved`.
* A cross build makes no ctil for the target, and not the tests
  `tools/ctil/CMakeLists.txt` adds (`ctil_stages_*`, `ctil_value`,
  `present_handover`). `XSPE_TOOLS_CC=xcc` is refused: xcc would make
  ctil for the target.

```sh
cmake -S . -B build-aarch64 -G Ninja -DCMAKE_TOOLCHAIN_FILE=aarch64.cmake
CC_FOR_BUILD=clang cmake -S . -B build-sun -G Ninja -DCMAKE_TOOLCHAIN_FILE=sun.cmake
cmake -S . -B build-sun2 -G Ninja -DCMAKE_TOOLCHAIN_FILE=sun.cmake -DXSPE_HOST_CTIL=$PWD/build/tools/ctil/ctil
```

`cmake_host_ctil` checks the three: a native build's stages, a cross
build's `ctil_host`, and a given `XSPE_HOST_CTIL`.

## Usage

```
ctil --read FILE...                print every form read
ctil --eval [--cache DIR [--cache-max MIB] [--cache-verify]] [-P PRELUDE] FILE...
                                   evaluate files after the prelude
ctil --check [--cache DIR [--cache-max MIB] [--cache-verify]] [-P PRELUDE] FILE...
                                   evaluate, then type-check and lower every
                                   function reachable from the entries without
                                   emitting C
ctil --emit OUT.c [--cache DIR [--cache-max MIB] [--cache-verify]] [-P PRELUDE]
     [-R unix,...] [--prefix NAME] [--engine ENGINE] FILE...
                                   evaluate, then lower every function
                                   reachable from the entries to C99;
                                   NAME (default kit) is the C prefix;
                                   ENGINE: the entries of that engine
                                   instead, with its table (Engines)
```

Options of every mode, before the mode or after it. ctil reads no
environment variable: each setting is on its command line, or in a
response file it names (`@FILE`).

Positional directives interleaved with `FILE...` (in load order; also
allowed inside `@FILE` and included in the run cache key and
`%INPUT-DIGEST`):

```
--package-alias FROM=TO  alias package FROM to TO (case-insensitive,
                         uppercased) for subsequent files. Active aliases
                         are snapshotted per loaded file so deferred macro
                         expansions and lowering resolve against the
                         aliases of the file they came from. Chains
                         (A=B with B=C or X=A) and rings (A=B with B=A)
                         are rejected; A=A clears any alias on A
--package-alias FROM=    clear the alias for FROM for subsequent files
--package-alias-clear    clear all active package aliases for subsequent files
```

```
--workers N        the most worker processes of a WORKER-MAP (default 1)
--set NAME=VALUE   a setting the Lisp reads with (%setting "NAME"), NIL when
                   not given; a later --set of a name wins. A kept run's key
                   holds each setting its Lisp read (The run cache)
--time             each file's own time and the lowering's, the dearest
                   first, on stderr when ctil ends
--gc-stats         each collection on stderr
--gc-stress N      a collection every N allocations (to test the GC)
--independent P    the plans an independent loop may have: serial,
                   workers, lanes or all (default)
--indep-debug      each independent loop's checks on stderr
--multi-target     emit machine-independent CPU+GPU blobs with dynamic runtime passplan
--plan-debug       each independent loop's facts and plan on stderr
--profile FILE     the Lisp functions' CPU time, sampled (SIGPROF, each ms)
                   in ctil and in its workers, to FILE: SELF (the function
                   on top of the stack) and TOTAL (anywhere in it), the
                   dearest first. A sample weighs the CPU time since the
                   last one (CLOCK_PROCESS_CPUTIME_ID), not the interval
                   asked: FreeBSD gives one at each tick at most. An
                   engine's entry and a native count as their function. A
                   run with it does not take its output from the run
                   cache. Not on Windows
--profile-us N     the interval of the samples that ctil asks, in
                   microseconds (1000)
```

The build writes its options in response files: `<build>/ctil.rsp` (`--set
search-cache=DIR`, none when `XSPE_SEARCH_CACHE` is `OFF`) and
`<build>/ctilw.rsp` (that and `--workers XSPE_CTIL_WORKERS`), which its
steps name first (`ctil @<build>/ctilw.rsp --emit kit.c ...`). A test names
its own, `<build>/tests/ctilopts/<test>.rsp`: the build's `ctil.rsp`, then
what `xspe_ctil_opts(TESTS ... OPTS ...)` gave it; a script that runs ctil
takes it as `-DCTIL_OPTS=@FILE`.

The settings the description reads: `search-cache` (the plan searches'
cache, [isel.md](isel.md#the-search-cache)), `prove-times` (the proofs
timed) and `synth-trace` (why CEGIS synthesises nothing).

## Lowering

Every function reachable from the `define-entry` entries is lowered to C99,
specialised for the types of its arguments. ctil finds the entries and the host
interfaces (`*ctil-entries*`, `*ctil-hosts*`, `src/core/host.lisp`) in the
package `CORE` (or `CL-USER`).

### Integers: exact, or trap

* Each integer expression has an exact type `(unsigned-byte N)` or
  `(signed-byte N)`.
* Up to 64 bits a value is a C integer. From 65 to 128 bits (either sign) it
  is a `kit_u128` (`<prefix>_u128`), two's complement for signed types. That covers v128
  registers, `(+ u64 u64)`, 64x64 products and soft-float mantissas. From
  129 to 256 bits it is a `kit_u256` (two 128-bit halves): ymm registers,
  128x128 products, the signed 128-bit values of a 64-bit division. The
  helpers of the two wide classes are twins (`add128`, `add256`, ...).
* Under `(ldb (byte N P) ...)`, `(logand MASK ...)`, `wrap` and
  `(the (unsigned-byte N) ...)`, the operands of `+ - * logand logior logxor
  lognot ash` are computed modulo 2^N, in 64, 128 or 256 bits.
* An exact result whose inferred width exceeds its operands' class (128
  bits, or 256 when an operand is 256-bit) is computed with checked
  operations of that class: `(+ u128 u128)` stays checked 128-bit
  arithmetic, and `(wrap 256 (* a b))` is how a 256-bit product of
  narrower values is asked for. A join of values of at most 128 bits stays
  within 128. Narrowing a value into a smaller variable, slot or parameter
  is checked too. Checks trap only on a real overflow, where a safe CL
  signals an error; `CTIL_UNCHECKED` removes them.
* `(the (signed-byte N) x)` and `(the (unsigned-byte N) x)` are trusted, as
  SBCL trusts them at safety 0. This is how `sext` stays cheap.
* Shifts by a run-time count whose type is small (a 5-bit field, say) get
  a bounded result width. `ldb`/`dpb` accept run-time positions and sizes,
  checked to stay within 64, 128 or 256 bits.
* A rotate, `(logior (ash v s) (ash v (- s K)))` modulo at most 2^K (CORE's
  `rotl` and `rotr`), is one `kit_rotl` or `kit_rotl128` when K is at most
  64 or is 128, `v` an unsigned variable of at most K bits and `s` an
  unsigned variable no greater than K: no sign test on either count.
* Constants up to 256 bits have a run-time value (`kit_mk256`); a constant
  expression whose steps are wider is folded. CORE's `sext` of more than
  128 bits complements the complement's field instead of subtracting
  2^n, a constant of n + 1 bits.

### Floats

* `single-float`/`double-float` values are C `float`/`double`.
* CORE's IEEE primitives (`fadd`, `fmul`, ... on bit patterns,
  [float.md](float.md)) are recognized by name before they expand: in round
  to nearest even (a constant `:rne`) on `:f32`/`:f64`, the arithmetic, the
  f32/f64 conversions, `int-to-f` and the quiet comparisons lower to the
  host's C float operations (`ctilrt.h`), everything else to their exact
  reference in Lisp. Generated C is compiled with `-ffp-contract=off` (and
  `ctilrt.h` says `#pragma STDC FP_CONTRACT OFF`), and requires
  `FLT_EVAL_METHOD` 0.

### Partial evaluation

* Constant arguments specialise the callee (at most 8 specialisations per
  function). Variables bound to constants and never assigned are
  propagated. Arithmetic on constants is folded. A test known at compile
  time lowers only its live branch.
* A call of a function whose body is one constant (an integer, `t`, `nil`, or
  a form that folds to one: a hook that does nothing) is that constant where
  it is called, when its arguments have no effect to keep
  (`const_call`, `lower.c`; `tests/lower/constfn.lisp`). A name that ctil's
  C knows (`names.def`, as `par-worker`) is lowered as its own rule says.
* Closures remember the package they were defined in, and macros in their
  bodies expand with `*package*` bound to it, as if compiled with their file.

### Data and control

* Struct and array values are pointers to their storage. Struct and array
  slots are embedded, so they cannot be replaced at run time. A struct with
  `:include` embeds its parent as the first member `base`.
* Globals (`defvar`/`defparameter`) become C data initialised from their
  compile-time values (trailing zeros left implicit). A global of 65536
  leaves or more whose nonzero leaves come to at most 4096 stores has no
  initialiser: it is zero storage, and a constructor stores those leaves,
  a run of 64 or more equal ones in an array as one loop. A table filled
  with one value is a loop, not one initialiser per element.
* A global's type is its declaim. Without a declaim, its value gives the
  type:
  * an integer: 64 bits, signed when negative
  * a float, a boolean or a struct
  * a simple-vector of structs of one name or of integers (64 bits)
  * a packed vector: its element type

  A declaimed `(simple-vector N)` takes the element type from the value
  too. A struct element is stored in the array: a vector that holds one
  struct twice is refused (`tests/lower/gvec.lisp`, `tests/reject/svtwice.lisp`).
* One struct or array in two places of the globals is refused, by the names of both: two globals that are one
  object, a global that is a slot of another's struct, one array in two slots. `--eval` has one object there and
  the C would have two storages, so that a write to one would not be seen in the other. A macro that names the
  place is the way to write it: `(defmacro the-inner () '(outer-i *o*))` (`tests/reject/gshare*.lisp`,
  `tests/lower/gplace.lisp`).
* The types of `let` variables and `block` results grow to a fixpoint. A
  variable that keeps growing is widened to 64 (or 128) bits and frozen.
  Expansions are memoised per form, so each pass sees the same forms.
* `(%slot-offset 'type 'slot)` lowers to `offsetof()` of the slot in the C
  struct, `(%entry-address 'name)` to the address of an entry's C function
  (entry prototypes come before every function); the evaluator gives 0. Use
  them through `slot-offset` and `entry-address` (`src/core/native.lisp`).
* A keyword is a value at run time: a number (`uint32_t`, from 1 in the
  order the lowering meets them) in variables, parameters, struct slots and
  globals of type `keyword`. `eq`, `eql` and `case` compare them; a
  constant keyword argument specialises its callee as an integer does, so
  its tests fold. A keyword is never nil: a value that is a keyword or nil
  has no run-time type, and comparing it is refused
  (`tests/lower/keyword.lisp`, `tests/reject/kwnil.lisp`).
* `&optional`/`&key` are resolved at the call site. A function whose value
  is always `nil` becomes `void`.
* `flet` and `labels` lift each local function to a function of its own:
  its first parameters are the variables of the function around it that
  its body may read, then its own; the forms call it through a local macro
  with those values, bound where the `flet` starts. A `labels` function
  calls its siblings the same way. Refused: a captured variable assigned in
  a local function or in the forms (the lifted function has a copy), and
  `#'f` of a local function (`tests/lower/flet.lisp`,
  `tests/reject/flet*.lisp`).
* Multiple values: `(values a b ...)` of two or more is a C struct whose
  members are the values (an integer in its 64-bit class), defined once
  per list of member types. They pass through the tail of the form that
  gives them (`progn`, `if`, `let`, `block` and `return-from`, a macro's
  expansion) and out of a function; `multiple-value-bind` and `nth-value`
  take them, and anywhere else the first is taken. Under
  `multiple-value-bind`, `floor` and `truncate` of two integers give the
  quotient and the remainder. Values whose types do not join are refused
  (`tests/lower/mvalues.lisp`, `tests/reject/mvmix.lisp`).
* Not yet: closures as values, special bindings,
  `catch`/`throw`/`unwind-protect`.

### Weak sections

ctil knows the description's host locks (`deflock`, `src/core/lock.lisp`). A
lock is always taken (the stripes of the 128-byte lines, the guest hardware's
own atomicity) unless it names a weakening (`:weakening machine-lock`, the
machine lock of `src/core/sched`; [relaxations.md](relaxations.md), "The machine
lock"). A build where that counts (hle with the `weak-locks` switch: docs/design.md,
"Build switches") runs `(weak-section (LOCK) form else)` as FORM
without the lock; any other build lowers ELSE and FORM is not in the program.

* A function is written once. What it does before a `(strongly (LOCK) ...)`
  is its uncontended path; reaching a `strongly` without the lock takes it
  (the lock's `:upgrade` function), and it stays taken to the section's end.
* Before lowering FORM, ctil walks every function it reaches, every branch
  taken, and refuses the program when code outside a `strongly` calls a host
  function that `lock-free-hosts` does not list (the lock's own take,
  release and waits among them), refers to a global that no `weak-globals`
  declares (`:frozen`: changes only while no weak section runs; `:own`: an
  array by thread), or assigns a `:frozen` one. The error names the chain of
  calls and the global or host function (`tests/reject/weak*.lisp`).
* The check is lexical: code after an `if` one of whose branches is a
  `strongly` counts as outside it.
* Not checked, the author's to keep: that an `:own` element is the running
  thread's, that a `:frozen` array is not stored into through `setf`, that
  guest memory is changed by compare-and-swap or in fields a compare-and-swap
  made the thread's own, and that a `strongly` body checks again under the
  lock what was read before it.

### Weak waits

ctil knows the description's waits (`defwait`, `src/core/wait.lisp`): each is
`:strong` (lowered as written: the clock read where the form is, the full
wait) or `:weak` (the HLE's: it may start before the work before it and end
late). In a body, the first `(wait-for (W) usec)` of a weak wait has its
clock read moved to the head of the body when the forms before it read no
clock, wait for nothing and call no host function but those
`lock-free-hosts` lists (W's clock excepted), going into the functions they
call, every branch taken: the wait then overlaps that work. Anything else
lowers as written (`tests/lower/wait.lisp`). How a wait spends its time
(the OS's sleep, a spin on the time-stamp counter with PAUSE or MWAITX, or a
sleep then a spin) is `wait-plan`'s choice, priced from the host's cost
model.

### Calls once for each page

`(define-paged fn arg bits)` (`src/core/host.lisp`) declares that FN keeps
the low BITS bits of its argument ARG (from 0) in its result, that the other
bits depend only on the other bits of that argument (its page), on FN's
other arguments and on memory, and that a call may be skipped when the same
call of the page was made and no memory changed since. An SMMU's
translation is such a function (`tmc-translate`, `src/dev/soc/tegra/mc.lisp`).
A `dotimes` that stores nothing then computes FN once for each page:

- the loop stores nothing when it, and each function it calls, makes no
  `setq` of a global, no store into a slot or an element, no byte copy, and
  calls no host function but those `storeless-hosts` lists (the reads of
  memory, the presenter's upload buffer); the paged functions' own effects
  do not count (the declaration says that they may be skipped). The loop
  must also leave only by its end (no `return-from` or `go` out of it), and
  have no result form;
- such a loop opens FN's scope for its time (`%paged-scope`; a loop in a
  loop keeps the outer one's). A new scope starts a new generation;
- each call of FN (in the loop or in a function it calls) looks in a table
  of 1024 entries of its specialisation, by the page's low bits: an entry of
  this generation with the same page and the same other arguments gives the
  result, its page's bits and the argument's offset. Out of a scope, FN is
  called each time.

The table's size is fixed at 1024 entries until a case needs another size
(the maintainer chose this). Measured on the Switch's lle boot to frame
1900 (fbsd-srv, two runs each, the same picture): 132.8 and 133.1 s of user
time with the scope, 130.3 and 132.1 s without; no gain is measured on this
run, where the translation is a small part. The mechanism stays: the
description says what the hardware does (a translation for each fetch),
and ctil derives the cheap form.

ECL calls FN each time: the values are the same (`tests/lower/paged.lisp`;
`lower_paged_c` checks the C). The scope and the tables are each thread's
own (`__thread`): another thread, which may store, is not in the scope.

### Counted loops

A `DOTIMES` over a contiguous byte array (plain `(aref a (+ base i))` or power-of-two wrapping
`(aref a (logand (+ base i) mask))`) or with a loop-invariant branch is lowered through general
rewrites in `lower.c` so the description keeps its byte-wise form:

* **Loop unswitching** (`loop_unswitch_rewrite`): when a `DOTIMES` body within 256 conses has no
  raw `TAGBODY` labels and contains an `IF`, `WHEN`, or `UNLESS` whose test is pure, trap-free,
  non-constant, and reads only lexical variables, globals, or struct slots provably unmodified by
  the loop body (and every callee for globals or struct slots), ctil hoists the test outside the
  loop behind a `count > 0` guard into two specialised loops (and drops an empty side when there
  is no result form). Each specialised loop is marked so unswitching never blows up code size,
  and may then trigger the byte-copy, fission, or widening rewrites below.
* **Bulk byte copy** (`byte_copy_rewrite`): a single-sink contiguous byte copy between a plain or
  wrapping byte array and guest memory (`host-mem-read8` / `host-mem-write8`) lowers to
  `host_mem_get` / `host_mem_put` behind an overflow-free bounds guard, falling back to the byte
  loop when the array wraps or would go out of bounds.
* **Loop fission** (`loop_fission_rewrite`): a `DOTIMES` reading contiguous `(mem-read 8 (+ ea i))`
  into two to four byte-array sinks that are provably disjoint (distinct globals, distinct
  embedded struct array slots resolved through `:include`, distinct local `make-array` bindings,
  or across those storage classes; unknown or parameter arrays are treated as may-alias) splits
  into the first sink's guest-memory read loop (which `byte_copy_rewrite` lowers to
  `host_mem_get`) followed by array-to-array byte copy loops.
* **Loop widening** (`loop_widen_rewrite`): a read-only `DOTIMES` comparing a contiguous byte
  array against `(mem-read 8 (+ ea i))` with early `RETURN` or `RETURN-FROM` on mismatch (where
  neither the mismatch value nor the loop result depends on the loop index) widens to 64-bit word
  loads (`%be-word64` / `be_word64` against `host-mem-read64`) plus a byte tail loop (folded away
  when the count is a constant multiple of 8), falling back to the byte loop when the count is
  below 8 or the array wraps.

Tests: `lower_memcopy`, `lower_memcopy_c`, `lower_loopopts`, `lower_loopopts_c`,
`lower_spu_loopopts_c`, `lower_rsx_loopopts_c`.

### Independent loops

```lisp
(dotimes (tile ntiles)
  (declare (independent))     ; no iteration reads what another writes; the body leaves only by its end
  (draw-tile tile))
```

`(declare (independent))` (`src/core/par.lisp`) is a fact of the algorithm, not a plan: the
tiles of a picture, the pixels of a row. The evaluator and ECL run the loop as the `DOTIMES`
it is. ctil's planner (`lw_independent`, `lower.c`) maps it onto the host:

| Plan | When | C |
|---|---|---|
| lanes | a leaf body: no loop, no call of a Lisp or host function (arithmetic, arrays, slots, floats) | one loop under `CTIL_LANES` (`ctilrt.h`): clang's `vectorize(assume_safety)`, GCC's `ivdep`. The C compiler vectorises it at the width of the build's `-march` (AVX2: 8 lanes of 32 bits, SSE2 and NEON: 4) |
| workers | the outermost other one | the body becomes a C function of (context, i), the context a struct of the outer variables the body names, copied by value; `CTIL_PAR_FOR` runs the iterations on the resolute's workers |
| serial | a non-leaf one lexically inside another | the ordinary loop |

* The loop variable is as wide as the count (as the prelude's `(%below n)`), so that ctil
  proves the indices and narrowings it can. A check that ctil cannot remove (an index, a
  narrowing: [Integers: exact, or trap](#integers-exact-or-trap)) keeps a lanes loop scalar;
  `-Rpass-missed=loop-vectorize` names it. Bound the values with their types (a per-worker
  row of 2^k elements indexed by `(+ (* 2^k (par-worker)) i)`), and the loop vectorises.
* `(declare (independent :lanes))` keeps the loop from the workers and the GPU, whatever its body costs: the short inner
  part of a loop that runs often.
* What the body wants modulo 2^32 (`(wrap 32 ...)`) is computed in `uint32_t` there, a shift by a count below 32 too, where
  the ordinary C computes the low half of a `uint64_t`. The value is the same. A C compiler does not always narrow the
  arithmetic back, and on a host whose vectors have no lanes of 64 bits (VMX) it then takes each vector apart.
* `(par-worker)` is the number of the worker that runs the iteration, 0 to
  `+par-workers-max+` - 1 (32): the index of the state each worker keeps of its own. Two
  iterations on one worker run one after the other. It is 0 outside a loop.
* The unix resolute's pool (`host_par_for`, `unix.c`): `<PREFIX>_PAR_WORKERS` threads with the
  caller (default: the online CPUs, at most 32), made at the first loop; the iterations are
  taken one at a time from a shared counter, so a long one does not hold the others. One loop
  runs at a time; a loop met inside a worker runs there, serially. A resolute without a pool
  (dos) gets a C loop.
* Refused, with the form: a body that assigns an outer variable (a worker would change a copy;
  lanes would carry it), and a body that leaves the loop (`RETURN-FROM`, `GO`).
* `ctil --independent serial|workers|lanes` (default `all`) limits the plans: to measure a plan
  against the ordinary loop.
* The choice is plancore's (`tools/ctil/src/plancore.lisp`), a passplan solve (`src/core/passplan.lisp`):
  each plan is a domain of a `pp-rt-table` priced from measured facts, the plan of one thread (serial or
  lanes) from the build CPU's cost model, the workers from the pool's measured costs
  (`src/core/cost/pool.lisp`), and with `--gpu-plan` one domain for each calibrated GPU slot ([GPU
  kernels](#gpu-kernels)). A constant count gets the domain `pp-rt-pick-items` prices least; a count
  known at run time gets the lower envelope of the domains' prices over its type's range
  (`pp-rt-envelope`), lowered as a cascade of tests of the count (`if (n < T1) ... else if (n < T2)
  ...`). Of the CPU alone that is the split: one thread below the count where the workers' start pays,
  the workers from it.

Tests: `lower_indep`, `lower_indep_c`, `lower_narrow`, `lower_narrow_c`, `reject_indepset`, `reject_indepexit`, `lower_passplan` (an
envelope against the pick of every count), `isel_gpudispatch`.

### Recognised loops

With `ctil --recognise` (the engines' build has it; a kit's not yet), a `DOTIMES` with no
`(declare (independent))` is walked before it is lowered (`tools/btil/src/recog.inc`): its body
and the functions it calls, as an abstract interpreter over integers. A value is `A x i + (terms
the iterations share) + [LO, HI]`, i the loop's variable; an array is known by where it lives (a
struct slot of a global, a global, or an array the iteration makes, which is its own). Every read
and write of an element is logged with its index, and the loop is independent when no iteration
writes an element another iteration reads or writes. The ranges are those ctil enforces: a declared
variable's type (a narrowing traps), `THE`'s and a struct slot's (computed modulo), an element's, a
branch's comparison of a variable, `LOOP`'s `FOR ... FROM ... TO`, a `DOTIMES`'s count.

| Answer | When | Lowered as |
|---|---|---|
| static | proved for every count | the independent loop |
| hybrid | proved while the count is at most D, or a value the loop reads and does not write (a store's counter, a global, a variable around it) is within [L, K] | `(if guards (the independent loop) (the ordinary loop))`, the guards before the loop |
| dependent | a value every iteration writes (a global, a counter), a write of an unknown array, an element two iterations may touch, an outer variable assigned, a host function called, an exit | the ordinary loop |

A variable around the loop that the body only accumulates into (`(setq s (op s e))` or `INCF`, with `op`
one of `+`, `LOGIOR`, `LOGXOR`, `LOGAND`, `MIN`, `MAX`, `e` free of `s`, a sum's terms at least 0) is a
reduction, not an assignment that makes the loop dependent. Each worker accumulates its iterations
into a part of its own, from the op's identity, and the parts are merged into the variable after the
loop in the workers' order, lowered as the body's own `(setq s (op s part))`: the ops are associative
and commutative on integers, so the variable ends the same for any number of workers, and no part
passes a bound the whole does not. Any other mention of the variable in the body, its macros'
expansions included, makes it no reduction. A loop with a reduction is not planned on a GPU. A write
of a global (an effort counter, a statistic) or of a memo table stays dependent.

The hybrid's bounds are a search: every value the loop reads starts at its least, the count's is
raised first, then each other's, to the largest that still proves the loop (a bisection: a proof
under a bound holds under a smaller one); a bound that pins a value to one point, or lets the loop
run once at most, is not kept. Nothing here chooses a plan: the loop goes to the plan engine as a
declared one does. `--indep-debug` says each loop's answer (`ctil: recognise FN:LINE: ...`), and for a
declared loop the analysis cannot prove, "a missed proof or a wrong mark": a finding, the loop stays
as declared. The walk is bounded (`RG_BUDGET` forms, `RG_MAXCALL` calls deep); past it the loop is
dependent.

Tests: `lower_recog` (the sums as the ordinary loops'), `lower_recog_c` (the plans, the count's guard
and each answer of `--indep-debug`).

### GPU kernels

With a GPU's prices (`ctil --gpu-plan` calibrates the building machine's GPU; `PLNG-GPU-CAL` gives them from
Lisp) or via dynamic runtime selection (`ctil_passplan_pick`), plancore may plan an independent loop on a GPU
(`+PLNK-GPU+`). The body becomes a compute kernel, one invocation an iteration, which `kernplan`
(`tools/ctil/src/kernplan.lisp`) and `kerngfx9` (`tools/ctil/src/kerngfx9.lisp`), sharing the RVSDG graph
builder in `tools/ctil/src/kernbase.lisp`, lower from the arch-neutral RVSDG core (`src/core/grv.lisp`,
`src/core/grvpass.lisp`, `src/core/grvpeep.lisp`) across each engine's declarative `*KERN-TARGETS*` table
(enumerated in `ctil_engines[]` order by `tools/btil/src/kern.inc`) into multi-target blobs:

* **`"vk"` (`src/isel/grvspv.lisp`):** GLCompute SPIR-V with specialization-constant workgroup
  size (`SpecId 0`), dispatched through Vulkan 1.x compute with `DEVICE_LOCAL` VRAM buffers and persistent
  host-visible staging under an OS mutex (`tools/btil/src/gpudisp.c`).
* **`"amdgpu"` (`src/isel/grvrdna.lisp`):** raw Linux AMDGPU DRM ioctl compute on GFX10.3
  wave32 RDNA2, compiled via SAT-proved RDNA2 tiles.
* **`"amdgpu_gfx9"` (`src/isel/grvrdna.lisp`, `kerngfx9`):** raw Linux AMDGPU DRM ioctl compute on
  GCN 5.1 / Vega GFX9 wave64 (`src/isa/rdna/model/gfx90c.lisp` `[VEGAISA]`, 2-word `'GFX9'` header,
  6-body-dword `PKT3_ACQUIRE_MEM` `[MESADEV]`, 4-VGPR / 8-SGPR `COMPUTE_PGM_RSRC1` granules, no
  `COMPUTE_PGM_RSRC3`, reusing `grvrdnapl.lisp`).
* **`"d3dkmt_nv"` (`src/isel/grvnv.lisp`):** raw Windows NVIDIA D3DKMT compute on SM89
  Ada SASS (`grvsm89-compile-static`).
* **`"adreno"` (`src/isel/grvadreno.lisp`):** raw Qualcomm Adreno ir3 compute, compiled via SAT-proved ir3 tiles.
* **`"i915"` (`src/isel/grvi915.lisp`):** raw Intel Gen9 EU SIMD16 compute, compiled via SAT-proved EU tiles.

Generated engine C stays machine-independent: each GPU-eligible loop carries its available backend blobs in
`ctil_gpu_kernel_desc.blobs` (`tools/btil/src/gpudisp.h`). At run time `ctil_passplan_pick` selects among
`CTIL_PLAN_SERIAL`, `CTIL_PLAN_WORKERS` (`tools/btil/src/pool.c`, Unix and Win32 parity), and `CTIL_PLAN_GPU`
from probed or cached (`ctil_gpu_load_cal`) device and CPU facts, fast-pathing small batches with zero Vulkan
initialization. The dispatcher (`ctil_gpu_for` in `tools/btil/src/gpudisp.c`) runs the kernel on the winning
calibrated backend slot through `ctil_gpu_backend_ops` or falls back cleanly to the CPU worker function.

Which back ends may open a device is the build's `XSPE_CTIL_GPU_BACKENDS` (`all`, the default, `none`, or a list with
commas of `vk`, `amdgpu`, `amdgpu_gfx9` and `d3dkmt_nv`), compiled into ctil, so that a ctil started by hand and a
test have it too; `ctil --gpu-backends LIST` is one run's own. An unknown name stops the configure or the run, named
with the known ones. A back end that is left out opens no device and loads no library (`gpudisp.c` asks at the three
places that open one), so it has no slot and shadows none: with `vk` alone, a device that a raw back end would shadow
runs through its Vulkan driver. A ctil probes at run time with no option given (a loop priced past the probe's floor,
STOKE's chains with no pin), so on a machine whose GPU also draws a desktop and must take no command buffer of
ctil's own, configure with `-DXSPE_CTIL_GPU_BACKENDS=vk` or `none`. The list is in no name of a kept search: a plan
that is proved is the same whoever proposed it. A
calibration names slots by their number: make it and plan from it with one list.

What a device is asked for has limits, since it may draw a screen and may hang. A Vulkan wait ends after 5 s, as the raw
AMD one does. Then ctil says so, does the work on the CPU, and asks no Vulkan device again in that run. It takes none
down either: a device's end waits for its work. A batch goes to a Vulkan device in parts of about 16 ms
(`vkCmdDispatchBase`), the first by its price, each next by the time that the last one took. A loop with an iteration
that takes more than 100 ms in a lane stays on the CPU: such a batch lasts as long in parts as at once. The raw back
ends send a batch at once. Tests: `isel_gpuwait` (an endless kernel, on lavapipe only) and `isel_gpukern` (each kernel
in parts of one work group).

`ctil --gpu-stats` says at the end of ctil and of each worker what a GPU did for it: the batches whose results it took,
their time, and those that stayed on the CPU, with the reason.

A device is one process's. `gpudisp.c` closes each before a `fork` (`pthread_atfork`), so ctil and its workers each open
their own at their next dispatch, from the prices probed once: a copied one would be one mapped command buffer that
two processes write. The test `ctil_gpubackends` runs `gpudisp.c` on a machine of its own, with no GPU: the lists, and a
fork.

The price, plancore's and the dispatcher's again with the running machine's probe: a kernel runs an iteration in
one lane, its operations one after another. The probe (`ctil_gpu_probe`) discovers available `"vk"`, `"amdgpu"`,
`"amdgpu_gfx9"`, and `"d3dkmt_nv"` slots (`ctil_gpu_discover`, with tiers `SOFTWARE` < `WRAPPER` < `NATIVE` < `RAW` and shadow
marking) and measures an operation's time over all the device's lanes (`op_fs`) and in a lane that runs alone
(`lane_fs`: one subgroup, a chain of dependent operations timed at two lengths), while `ctil_cpu_probe` measures
the host CPU's exact core cycle time (`cycle_fs`) to convert femtoseconds into model thousandths of a cycle. n
iterations of ops operations cost the launch, the copies, and the larger of n × ops × `op_fs` and ops × `lane_fs`:
fewer iterations than lanes still each pay a lane's whole chain. A probe with no lane price calibrates nothing. In
plancore's table each calibrated slot is a domain of its own (its launch, its memory and the copies to it at the
rate the dispatcher takes, `op_fs` as the per-item price and ops × `lane_fs` as the item latency), so a cascade
may give the GPU a run of counts. The plans of a `--gpu-plan` run are its probes', which no run cache key has:
such a run takes nothing from the cache and keeps nothing there.

Transfer amortization and VRAM residency (`tools/btil/src/gpudisp.h`, `tools/btil/src/kern.inc`):

* **Slice-N transfers (`CTIL_GPU_BUF_SLICE_N`):** when every kernel access to a buffer indexes the exact iteration
  `gid` (`0..n-1`), the dispatcher stages and reads back only `min(n, len)` elements instead of the full fixed
  array capacity, and prices transfers on the sliced byte count.
* **Epoch-resident read-only VRAM pools (`epoch_ptr`):** read-only pattern and table arrays tagged with an epoch
  pointer upload once per epoch into a VRAM-resident arena (`ro_resident_hits` / `ro_resident_uploads` in
  `ctil_gpu_stats`), avoiding redundant per-dispatch host-to-device copies and pricing steady-state transfers as
  zero.
* **Multi-subject cover-batch offload (`src/core/grvcover.lisp`, `src/core/matchcore.lisp`):** independent cover
  frontiers across multiple subjects (`MTCG-RUN`) are batched into one `DEVICE_LOCAL` dispatch to amortize launch
  latency across subjects while keeping results byte-identical to serial CPU execution.

A calibration makes them the same from run to run. `ctil --gpu-calibrate FILE` writes the CPU's probe and each usable
slot's (with its device, driver, and the warm-up and runs of its launch: the probe runs 16 dispatches of the whole
device first, then takes the least of 15 timings of a noop dispatch); `ctil --gpu-cal FILE` plans from FILE instead
of probing, and FILE is one of the run cache key's files. The lane probe is a lower bound of a real kernel's
iteration (its memory accesses, its 64-bit arithmetic, the divergence of a wave's lanes are not in it), so a
calibration also measures kernels: `tests/isel/gpucal.cmake` (the target `ctil_gpucal`, which writes the build's
`tools/ctil/gpucal.txt`) runs the searches of `tests/isel/gpukern.lisp` with each kernel on each slot and appends a
`kernel` line for each, its key (`ctil_gpu_kernel_key`: the SPIR-V less its specialisation constants' defaults)
with an iteration alone (the longest dispatch's kernel time) and an iteration at the largest count. A loop whose
kernel has such a line is priced by it on that slot (`PLNG-GPU-KERNEL`), any other by the lane probe;
`--plan-debug` says which, "the kernel's measures" or "the lane probe's: a lower bound". The measures are kept as
they are: calibrate on a quiet machine (`lock.sh measure`).

STOKE's chains are a count the solve picks (`ISEL-STOKE-CHAINS`, core's `PASSPLAN-LOOP-COUNT` in
`src/core/passplan.lisp`). With the engines lowered
from a calibration that prices an effort step (its `step` line: `tests/isel/gpucal_step.lisp` times the cover's
searches, core's `EFFORT-CHECK` steps over their time), ctil carries the chain loop's table (`%LOOP-PRICES`, the
engine's `struct ctil_loop_prices`), and a search gets the largest count up to 256 whose least price over the domains
is within the effort the pass has spent on the instruction so far (`EFFORT-SPENT`) at that price
(`pp-rt-items-within`, the same solve). A build with no calibration has the table too: ctil's own, with the
processor's prices. A slot that a run probes itself is not in it. The table is part of the name of each kept search
that the count can change, and a run's own timings would give each run other names. The dispatcher may still run the
chains on that slot. `--set isel-stoke-chains=N` pins the count (the CMake option
`XSPE_ISEL_STOKE_CHAINS` puts it in the build's options); outside a pass's budget it is 8, the option's default. Every test's options pin 8 (`isel_stokepin` fails without it), so that a test's output is the
same on every machine; with one calibration and one pin it is the same with any count of workers
(`isel_stokeworkers`, `isel_stokeworkers_w4`). `--plan-debug` says each search's count and why.

The engines' C has no plan fixed on a GPU by default: it carries the kernels, and the dispatcher picks at run time
(above). With `-DXSPE_CTIL_GPU_CAL=FILE` (a calibration), `ctil3` (the third
stage, the first with kernplan) lowers the engines again with `--gpu-cal FILE` into a fourth stage, `ctil`, the one
every other step runs, and `ctil_stages_<engine>` holds the fourth's C to `ctil`'s with the same file: like with
like, whatever the probes say on another run. The dispatcher runs every
iteration on one side, so it compares the whole batch on each slot that can run the kernel, and takes the
cheapest, with the whole batch on the CPU.

The kernel lowering (`tools/btil/src/kern.inc`) walks the body into kernplan's graph:

* A call of a function of the program is inlined, with the types of the specialisation the C lowering made
  for such arguments; a form the C lowered rewritten (a recognised loop) is walked as the C lowered it. A
  function that calls itself, a host function, a closure and `&optional`, `&key` or `&rest` parameters are
  refused.
* `DOTIMES`, `LOOP` and `DO` become θ regions of the variables the body assigns, `IF` (and the macros that
  expand to it) γ regions. A `RETURN-FROM`, or a `GO` to a loop's end, sets a flag: the forms after one that
  may leave run under a γ of the flags, and a θ stops on them.
* An array is a buffer: a global's, a slot of the struct a global holds (an engine's store), or a variable
  around the loop. A value the body only reads (a variable around the loop, a global, a store's counter) is a
  parameter word.
* Every value is the C's: an integer exact in 32 or 64 bits, or, under a modulus its consumer takes (`LOGAND`
  of a constant, `LDB`, `THE`, `WRAP`), its low bits. A sum or a difference of 65 bits traps where it passes
  64; another value that may need more than 64 bits where it is needed exactly is refused.
* Where the C checks (an index against its array, a narrowing into a variable, a parameter or an element, a
  divisor of 0), the kernel checks too. An iteration that fails a check sets bit 31 of the dispatch's counter
  word; the dispatcher then drops the GPU's results and runs the loop on the CPU, which traps where the C does
  (`trap_fallbacks` of its statistics). The GPU's results are the CPU's, or the CPU's trap.

The walk runs once to learn the kernel's buffers and parameters and whether kernplan takes the body, for
plancore to price (`+PLNK-FLAG-KERNEL+`, or `+PLNK-FLAG-NO-KERNEL+` and why: `ctil: GPU refused: ...`), and
again to make the kernel of a loop planned on the GPU. A kernel's calls count in its price as the C's facts
count them. `ctil --independent gpu` plans on the GPU every loop the price alone keeps off it, to test the
kernels; `ctil_gpu_force_gpu` (gpudisp.h) runs them there whatever the dispatcher's price.

Tests: `isel_gpudispatch`, `isel_gpudispatch_gpu`, `isel_gpukern` (STOKE's chains, the hole lookup's fits,
and a body of calls and loops of the test's own, each on the CPU and on the GPU, compared bit for bit; an
iteration that traps), `isel_gpucal` (a calibration: its kernels measured, and two lowerings from it the same C,
STOKE's chains priced by their kernel), `isel_grvcover`, `isel_grvcover_gpu` (multi-subject cover-batch GPU/CPU
byte-identical parity), `isel_stoke_elastic`, `isel_stokepin`, `isel_stokeworkers`, `isel_stokeworkers_w4`,
`core_passplan`, `core_passplan_hybrid`.
### Text

```lisp
(format t "slices ~D pc ~8,'0X~%" n pc)
(host-write-string "tid ") (host-write-dec tid) (host-newline)
```

`WRITE-STRING`, `WRITE-LINE`, `WRITE-CHAR`, `TERPRI`, `FRESH-LINE`, `PRINC` and `FORMAT` to
`*standard-output*` (or `T`) are in the static subset, with a static control string. ECL runs
them as they are. ctil (`text_rewrite`, `lower.c`) joins each run of them in one body into one
form:

* The constant parts become one `memcpy` into a buffer on the stack. A run with no variable
  part becomes one literal.
* An integer directive (`~D`, `~X`, `~O`, `~B`, `~R`, with a column and a pad character) asks
  the hook `core::%text-directive` for its form. Its meaning is `text-put-int`
  (`src/core/console.lisp`): the digits into the buffer, with no call of the C library.
* `~A` of a string writes the buffer, then the string. `~A` of an integer is `~D`.
* The buffer's size is the largest segment, as a class of 64, 256, 1024 or 4096 bytes. A
  segment that would pass 4096 bytes is written first.
* The run ends with one `host_write_buf`. The console's calls are cold (`CTIL_COLD`).
* The text hosts (`host-write-string`, `host-write-dec`, `host-write-hex`, ...) join a run
  through their reference bodies: `(text-hosts ...)` names them, a declared rewrite.
* Refused, with the directive: the `:` and `@` modifiers, and each directive not in the list.

* An argument that may print (a walk of the functions it calls finds an output form)
  keeps the order of Common Lisp: the run writes what it holds, then the form's arguments
  are bound in their order, then its text goes into the buffer. An argument that cannot
  print stays in place.
* A run is in one body only: a form that is not an output form ends the run.
* **Execution character set** (`-DXSPE_KIT_CHARSET=ebcdic`, `resolute/common/charset.h`):
  guest memory and Lisp integer character codes remain ASCII/UTF-8, while generated C
  literals (`kit.c`) may use IBM-1047 EBCDIC (either via `-fexec-charset=IBM1047` on an
  ASCII host or on a native EBCDIC host such as s390/z/OS). `%text-byte`, and `%text-code`
  for a byte on its own, lower through `CTIL_EXEC_BYTE`, `%text-fresh` uses `(uint8_t)'\n'`,
  and resolutes translate only at boundaries whose character sets differ (zero overhead when
  kit and host share an encoding, whether native UTF-8, UTF-16, MS-DOS code pages or
  native EBCDIC).

Tests: `lower_text`, `lower_text_ecl`, `lower_text_ebcdic`, `lower_ebcdic`.

### The C prefix

Every name the generated C shares with the resolutes starts with
`<prefix>_` (`--prefix`; the CMake setting `XSPE_PREFIX`; default `kit`):
the helpers and types of `resolute/common/ctilrt.h` (`kit_u128`,
`kit_add128`, `kit_trap`), the host functions (`kit_host_mem_read32`) and the
entries (`(define-entry main "main" ...)` is `kit_main`). The generated file
starts with `#define CTIL_PREFIX kit` and `#define CTIL_ENV_PREFIX "KIT_"`;
the resolutes spell the shared names `CTIL_N(name)`. A setting the run was
given (an option of the binary, `host-arg-setting`) is read from the
platform's store, `CTIL_N(setting)("FS_ROOT")`
(`resolute/common/setting.h`), not from the environment. A resolute compiled on its
own takes the same `-DCTIL_PREFIX=... -DCTIL_ENV_PREFIX=...` (or the
defaults). Names private to the generated file (`f_core__wrap_3`, `g_...`,
`s_...`) are static or struct tags and carry no prefix.

### Resolutes

A resolute is a directory `tools/ctil/resolute/<name>/` with `<name>.h`,
which declares (or defines inline) every host function it provides as
`CTIL_N(host_<name>)` (a leading `host-` is dropped), and C files with the
rest. The generated C includes `ctilrt.h` and each selected resolute's
header. `unix` provides the console, the guest memory (4 GiB mapped at
start-up), the trap handler and `main`, which calls the entry `kit_main`,
plus, in their own sections, the host interfaces of the machines'
firmware and loaders (`src/sys/ps3/lv2`, `src/sys/ps3/loader`). Nothing
else in ctil or its resolutes knows a machine.

A host function whose answer is no call of the system (a constant, a global,
a field) can have a body in Lisp instead, in a **host layer**: a file that the
kit alone loads, after the description and before its main.
`(defhost-body name (params) body)` (`src/hostisa/body.lisp`) gives the
`DEFHOST` NAME's function in this kit, with the types its declaration says, and
`(defhost-bodies (starts of names) :signed -1 :unsigned 0)` one answer for a
whole interface. ctil compiles such a function as any other of the description,
so the C compiler sees through it, and so does each walk of ctil's that stops
at a host function. `src/hostisa/gpu/none.lisp` answers the presenter's API in a kit with no
driver behind it (`XSPE_WITH_VULKAN=OFF`, `XSPE_WITH_METAL=OFF`), and the
platform/GPU body layers (`src/hostisa/platform/{unix,win,dos,lv2}body.lisp`,
`src/hostisa/gpu/{vk,dx12}body.lisp`) fold trivial constants and no-ops and
declare state shared with C resolutes once in Lisp via `(define-host-var sym
"c_name" :tls ... :volatile ...)`. With `--emit-host-h FILE`, ctil emits the
matching C struct layouts, `extern` declarations (`CTIL_HAVE_HOST_VAR_*`),
and `CTIL_HOST_BODY_*` guards so both sides read the same storage directly
without crossing a C getter boundary. What loads the description without a
layer (the tests, a plan search) keeps the `DEFHOST`'s own body. A body and
an unguarded C function in one kit are refused by `tools/ci/check-hosts.py`;
neither, by the C compiler, at the function's name.

The resolutes, each described in the comment at the top of its header:

| Resolute | What it implements |
|---|---|
| `common` | `ctilrt.h`, the support code of every C file ctil generates; not selected by name |
| `unix` | the host interfaces on POSIX (FreeBSD, Linux): the console, guest memory, the trap handler, `main`, the media decoders and the host network |
| `win32` | the same interfaces on Windows |
| `dos` | the same interfaces on MS-DOS, under the loader `XSPE.COM` (`tools/dosload`), with guest memory as one window |
| `lv2` | the same interfaces on the PS3's GameOS, by its syscalls and firmware modules with no SDK (`tools/lv2`, [ps3-host.md](ps3-host.md)), guest memory a window |
| `vulkan` | Vulkan commands as host interfaces, the presenter's device layer and the driver table |
| `metal` | Metal 4 commands and the presenter's device layer |
| `dx12` | Direct3D 12 commands and the presenter's device layer |
| `sdl3` | SDL 3's audio out, its event queue drained for the input back end (hidsdl.c), the icon |
| `window` | the abstract window state (docs/window.md) and its back end, XSPE_WINDOW_HOST's: included by the platform resolutes, not given to `-R` |
| `screen` | a picture in memory shown on the platform: the output of a build whose GPU host has no window of its own |
| `voodoo` | a 3dfx Voodoo's functions (`src/isa/voodoo/host.lisp`) on a unix build; the dos resolute has its own |
| `adreno` | the system calls an Adreno's kernel driver takes (`src/isa/adreno/kmd.lisp`) |
| `hsa` | an AMD GPU through ROCm's HSA runtime (`src/isa/rdna/host.lisp`) |
| `d3dkmt` | shared Windows `gdi32.dll` `D3DKMT*` WDDM thunks, adapter queries, and escape transport (`src/hostisa/d3dkmt/wddm.lisp`) |
| `d3dkmt_nv` | NVIDIA Windows D3DKMT escapes and RM channels on top of `d3dkmt` (`src/hostisa/d3dkmt/nv.lisp`) |
| `nvrm` | Linux `/dev/nvidia*` RM ioctls, QMD v2.01/v2.03/v3.00, the SASS compute channel and its 3D class (`src/hostisa/nvrm/linux.lisp`) |
| `pica` | a PICA200 through the 3DS's GSP (`src/isa/pica/host.lisp`); on unix every call answers that there is none |
