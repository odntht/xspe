# xcc

C source to the C bitcode of `src/isa/cbc`. It lets a test build its program
with no toolchain for the guest. Built by default on native hosts
(`-DXSPE_BUILD_XCC=ON`; `-DXSPE_BUILD_XCC=OFF` skips it). The binary is `xcc`.

```
xcc [-t TARGET] --tree FILE.c    the tree, a node a line, no handles
xcc [-t TARGET] --bitcode FILE.c...   the bitcode, a word a line (below)
xcc [-t TARGET] --lisp -o OUT FILE.c...   the same as a Lisp file for tests
xcc [-t TARGET] --exe OUT FILE.c...   a program the kit of XSPE_MACHINE=cbc runs
xcc --targets                    the targets it knows
xcc [-t TARGET] -c|-E [-o OUT] [-MD] FILE.c...   a C compiler's command line (below)
xcc [-nostdlib] [-o OUT] FILE.c|FILE.o...   the link (below)
```

`-D NAME[=VALUE]` and `-I DIR` are a C compiler's. Several files are one
program, one image: a name with external linkage in one file stands for its
one definition in another (two definitions are refused, with both files),
and a `static` name is each file's own. `-k` lowers every function and
object it can, says each one it refuses and every name that no file
defines, and writes no words: what a program still needs of xcc.

`#line N "name"` and a preprocessor's line marker (`# N "name"`) set what
`__LINE__` and `__FILE__` give from there on; messages keep the file's own
lines.

## What is here

| File | What it does |
| --- | --- |
| `src/ppdata.lisp`, `src/pp.lisp`, `src/ppexpr.lisp`, `src/ppdir.lisp` | The preprocessor and the lexer: macros, conditions, `#include` of the user's files, and built-in texts for the standard headers |
| `src/ctype.lisp`, `src/ast.lisp`, `src/parse.lisp`, `src/pdecl.lisp`, `src/pwarn.lisp` | The parser, type checker, and warnings: the tree, each expression with its C type, constants folded where C wants a constant |
| `src/lower.lisp`, `src/lobj.lisp`, `src/lreg.lisp`, `src/lexpr.lisp`, `src/linl.lisp`, `src/lstmt.lisp`, `src/lout.lisp` | The tree to the bitcode of `src/isa/cbc`: words, data, listings, and `--exe` images |
| `src/text.lisp`, `src/str.lisp`, `src/target.lisp`, `src/cpu.lisp`, `src/ar.lisp` | Static stores, interned names, derived targets, CPU cost models and feature flags, and `ar(5)` archives |
| `src/main.lisp` | The command line and link driver (`-E`, `-c`, `--tree`, `--bitcode`, `--lisp`, `--image`, `--exe`, and `-o` via `cbcaot --exec`) |
| `ebnf/` | The EBNF parser generator of the front ends, in Lisp ([ebnf/README.md](ebnf/README.md)): the C parser in Lisp, and later Rust and C++, are built on it |
| `libc/` | xcc's C library (`start.c`, `stdio.c`, `scanf.c`, `sys.c`, `malloc.c`, `string.c`, `ctype.c`, `stdlib.c`, `strtod.c`, `math.c`, `proc.c`, `pthread.c`) |

The preprocessor and the parser come from ucas's cfront ([UCAS-CFRONT] in
`docs/refs.md`), without the parts that rewrite C into C.

## Data

Each table is a structure of arrays (`cc.h`): the tokens, the types and their
fields, the tree and its child lists, the symbols. A handle is a `uint32_t`
index into its table. Handle 0 is no handle in every table: entry 0 of each
table is reserved, so a zeroed field holds nothing.

## Targets

The C standard leaves the sizes of the types, their alignment, the sign of
`char` and the byte order to the implementation. `struct cc_target` holds them,
and `-t` chooses one at run time. The built-in `<stdint.h>`, `<stddef.h>` and
`<limits.h>` are written with macros that the target defines (`__INT64_TYPE__`,
`__SIZE_TYPE__`, `__LONG_MAX__`, as GCC names them), so one text serves all
targets.

| Target | Data model | `char` | `long double` |
| --- | --- | --- | --- |
| `x86_64-sysv` | LP64 | signed | 16 bytes |
| `aarch64-aapcs` | LP64 | unsigned | 16 bytes |
| `mipsel-o32` | ILP32, `long long` and `double` aligned to 8 | signed | 8 bytes |
| `arm-aapcs` | ILP32, `long long` and `double` aligned to 8 | unsigned | 8 bytes |

`tests/xcc` holds what each target gives for `layout.c`. The sizes, the
alignment and the sign of `char` of `x86_64-sysv` and `mipsel-o32` agree with
GCC 15.2 for those targets on the same file. Those of `aarch64-aapcs` and
`arm-aapcs` are from memory of their ABI documents *(unverified)*.

## The lowering

`xcc --bitcode FILE.c` prints the words, one a line, with its address and
its mnemonic, then the data and the names that are not `static`.
`xcc --lisp -o OUT FILE.c` writes the same words as a Lisp file for the
tests of `src/isa/cbc`; with `--image BIN` the words go to the file BIN, 8
bytes each, little-endian, and the Lisp file names it (a large program:
`tests/xcc/runfile.lisp` reads it at run time). `--base` gives the address
of the first word (`0x10000`). The image is the code, then the data.

`xcc --exe OUT FILE.c...` writes a program for the C bitcode's machine
(`src/sys/cbc`, `kit [options] OUT [-- ARGS]`): fourteen 64-bit little-endian
words, the magic `CBCEXE04`, the base, the entry, the number of words, the
flags (bit 0, `--native`: the native memory mode of an ahead-of-time image,
C's own, not the bitcode's, and bit 1 with it: the data from the page after
the code; 0 unless asked), the size of the TLS block and
the address and size of its initial values (below), the bytes after the words
that start as zeros, the host table's address and its number of entries
(`--native`, "Calls of the host"), the number of code words, the place in the
file of the symbol table and its number of entries, then the words, then the
symbol table, which is not loaded: for each name that is not static, and
each static function, its value, its flags (bit 0 a function, bit 1 a static
one), its length, its signature's length (a function's, in the host table's
letters, 0 for one they cannot say), then its bytes and the signature's,
each to a multiple of 8 (what an ahead-of-time object exports, and the
signature by which a host calls a function whose address it was given). With
`--native` the data starts on the 4096-byte page after the code's last word,
zeros between (flags bit 1), so that no data shares a page with code. An object with static storage that nothing
initialises has its place in those zeroed bytes, from a 64-byte boundary after
the words: the image holds their size, not their zeros (an object aligned to
more than 64 bytes there is refused). The entry is `__xcc_start` (`libc/start.c`, which calls
`main` and `exit`), so the files must hold it; without it the program is
refused, but with `--native`, where the entry is then 0: an image the host
enters through its functions ("Ahead of time"). `--exe` takes no `--tree`,
`--lisp`, `--image` or `-o`.

The convention is `lower.c`'s. The ISA knows only `r254`.

| Register | Use |
| --- | --- |
| `r0` to `r7` | The first eight named arguments. `r0` also holds the result. Each is zero-extended from the width of its C type. |
| `r8` | Where the caller wants a struct or union result: the callee copies it there and returns this address in `r0`. |
| `r9` | The address of the arguments that are not in registers: the named ones after the eighth, then the variable ones, in an area of the caller's frame. |
| `r16` to `r79` | The values of the expression that is worked out: the value at depth d is in r(16 + d). A call keeps the values below its depth in the frame. |
| `r252` | The thread pointer: the host sets it in each thread, and no instruction writes it |
| `r253` | In a frame above 32752 bytes, each place's offset, added to `r255` (a big frame's words are the same in every pass of the lowering: the offset in `li` and `lih`, then `add`) |
| `r254` | The return address |
| `r255` | The stack pointer. A frame is a multiple of 16 bytes: the return address, the kept values, then each parameter and local object. |

A call with nothing after it but the function's end is a `tail` at `-O1` and
`-O2` (`src/opttail.lisp`): the kept registers, `r254` and `r255` go back
first, and the callee returns to this function's caller. Where an address of
the frame is about, every call of the function stays a call.

A scalar parameter or local object whose address is not taken can live in
a register, `r80` to `r251`, for as long as it is live. The analysis is in
`lower.c`, "objects in registers":

- Each node of a function has a position, in the order in which the code
  works the expressions out. An object is live from its declaration to its
  last use. A use in a loop keeps an object that is declared before the loop
  live to the loop's end. A `goto` back to a label is such a loop: what is
  used after the label and declared before it stays live to the `goto`.
- A use counts 8 times more for each loop around it. A call in the live
  range costs a store and a load with the same weight: the callee has the
  same registers, and the caller keeps what is live in the frame.
- The objects with the largest gain get registers first. Two objects share
  a register when their live ranges do not meet. An object with no gain
  stays in the frame, as does each array, struct and object whose address is
  taken.

An operator reads an object's register directly where that is safe. Other
expressions still copy the value to an expression register first.

A load or a store takes a member's offset and a constant index (-32768 to
32767 bytes in all) as its own offset, so `p->x` and `a[-1]` are one word,
and a larger one is added first. An integer constant expression is one
constant (`li`, then `lih` past 32 bits), however C writes it (`-1`, `1 << 4`,
`(unsigned char)300`). `x & 0xff`, `0xffff` or `0xffffffff` in a wider type
is a zero-extension (`zext8`, `zext16`, `zext32`): no mask in a register
(`xcc_fold_listing`).
`--frame` keeps each object in the frame.

A conversion is `zext` (to a narrower type) or `sext` (from a signed type to
a wider one). A value of type `bool` is 0 or 1 in 8 bits.

A `float` or `double` is its bits, binary32 or binary64 (`FLT_EVAL_METHOD` 0),
worked on with the bitcode's floating instructions. An integer becomes a
float from its value at 64 bits (`itof`, `utof`), a float an integer at 64
bits toward zero (`ftoi`, `ftou`) and then the type's low bits. Unary minus
flips the sign bit, and a float is true where it is not equal to zero (a NaN
is). A `float` argument with no parameter's type is passed as a `double`.
A static object's floating initialiser is worked out when xcc runs, rounded
at each step as the program would round it.

A struct or union is a value by its address. An argument of such a type is
the address of a copy that the callee owns (the caller makes it, unless the
argument is a call's result or a compound literal, which are copies
already), and the parameter's slot holds that address. A copy above 128
bytes is a loop, below it the widest loads and stores that the type's
alignment allows.

A call of `__xcc_sys(K, ...)` (`<xcc/sys.h>`, for xcc's C library) is the
bitcode's `sys K`: K a constant, the other arguments in `r0` to `r5`, the
values below the call kept as across a call. `__xcc_sqrt(x)` is `fsqrt64`.
`setjmp(b)`, which no file defines, keeps in `b` the stack pointer and the
address of the code after it, the values a call keeps kept in the frame;
`longjmp(b, v)` puts the stack pointer back and goes there with `v` (1 for
0). Objects in registers come back as they were at the `setjmp`.

`<math.h>`'s `isgreater` ... `isunordered` are `__builtin_isgreater` ...
`__builtin_isunordered`: each operand worked out once, both in the type of
their usual arithmetic conversions, then the floating comparisons, which
raise nothing; an integer pair is refused. `__builtin_bswap16`, `32` and `64`
swap ever wider halves with shifts and masks (the bitcode has no byte swap).

GCC's `__atomic` built-ins are the bitcode's atomic instructions
(`src/isa/cbc`), on an integer or a pointer of 1 to 8 bytes, the memory
order a constant that the operation takes (`__ATOMIC_RELAXED` 0 to
`__ATOMIC_SEQ_CST` 5):

| Built-in | Words |
| --- | --- |
| `__atomic_load_n`, `__atomic_load` | `ld` when relaxed, else `lda` |
| `__atomic_store_n`, `__atomic_store` | `st` when relaxed, `stl` when release, `stl` then `fence` when seq_cst |
| `__atomic_exchange_n`, `__atomic_exchange` | `amoxchg` |
| `__atomic_fetch_OP`, `__atomic_OP_fetch` | `amoadd`, `amoand`, `amoor`, `amoxor`; sub the `amoadd` of the negation; nand a `cas` loop |
| `__atomic_compare_exchange_n`, `__atomic_compare_exchange` | the expected value loaded, `cas`, stored back when it failed; a weak one is the strong one |
| `__atomic_thread_fence`, `__atomic_signal_fence` | `fence` above relaxed, nothing for relaxed |
| `__atomic_test_and_set`, `__atomic_clear` | `amoxchg8` with 1; a store of 0 |
| `__atomic_always_lock_free`, `__atomic_is_lock_free` | 1 for 1, 2, 4 or 8 bytes |

The `amo*` and `cas` are sequentially consistent whatever order is asked.

An object declared `_Thread_local`, `thread_local` or `__thread` is each
thread's own: its address is `r252` plus its place in the thread's block.
The block holds the objects with an initialiser, then the others; the image
ends with the first ones' initial values, which a new thread's block starts
from, the rest zero (`--bitcode` says the block's size, its alignment and
where the values are). Such an object's address is no constant, so no static
initialiser holds it.

A function with `__attribute__((constructor))` or `constructor(N)` is a
constructor. xcc defines `__xcc_ctors`, an array of their addresses in the
order a program's start calls them (a lower N first, those without one
last, then in the order of the files and of their definitions), ended by a
null pointer. An attribute that changes nothing a correct program computes
(`always_inline`, `unused`, `noreturn`, `format` ...; `attr_kept` in
`parse.c`) is accepted; any other is refused with its name.

A call of a function the same file defines is lowered in place when the
function has `always_inline`, is `static inline` with a body of at most 40
nodes of the tree (`INL_SMALL`), or `static` with one of at most 40
(`INL_STATIC`); `noinline` keeps the call. The arguments are worked out to the
registers its parameters then are, its scalar objects take the next registers,
a static object of the body stays one object, its labels and `goto`s are its
own (a name the caller uses too is another place), and a `return` gives the
call's value and goes to the body's end. It stays a call when the body calls
`setjmp`, when the function takes variable arguments or more than
eight, when it is two deep in its own bodies or bodies are eight deep, or
when its registers would pass the deepest value; for an `always_inline`
function a note on stderr says which and why (`xcc_inline_listing`). The
function stays callable through its address. An `asm`
statement with an empty template and no operands is no instruction, nor is
one of `yield` or `pause` alone, the hint of a loop that waits; any other
`asm` is refused.

In the area that `r9` points to, each named argument after the eighth takes
8 bytes, as its register would; each variable argument takes its size
rounded up to 8 bytes, a struct or union its bytes. `<stdarg.h>`'s `va_list`
is a `char *` into that area, and `va_arg(ap, T)` reads a `T` and steps past
its slot.

An initialiser of a static object is an integer constant or an address
constant: of a string, an object, a member, an element or a function, plus or
minus a constant.

A designator (`.member`, `[index]`, nested) places the element it starts,
and the next ones follow it; each element has the type of what it
initialises. An element without braces for an array, struct or union (`= {0}`
for a struct whose first member is an array) initialises its first scalar,
and the elements after it the next ones, leaving the aggregate once all of
it is given (braces left out, [C23] 6.7.11).

`lower.c` refuses, with a message that names the function and the reason:
`long double`, bit-fields, a string literal with a prefix (`L""`), a
function or object that no file defines, an offset past 16 bits from a register other than the stack
pointer, and a big-endian target.

## Calls of the host

With `--native` (an ahead-of-time image, or a `--bitcode` listing of what it
would hold), a call of a function that no file defines is the bitcode's
`hcall K` (`src/isa/cbc/sys.lisp`): K is the function's entry in the image's
host table, in the order of the first calls. The header gives the table's
address and its number of entries; each entry is three words, the address of
the name, the address of the signature and 0. The signature is the result's
class, a colon, then each argument's: `i` an integer or a pointer of up to 8
bytes, `f` a float, `d` a double, `v` no result; a result narrower than 8
bytes says its width and sign, as SysV leaves the bits above it unset and
the caller extends it: `b` and `B` a signed and unsigned byte, `h` and `H`
two bytes, `w` and `W` four (`int host_put(const char *, int)` is `w:ii`). An ahead-of-time object calls the function by the SysV
convention from it. A function called with two signatures is refused by name,
with both. Host calls accept up to 12 scalar arguments on x86-64 SysV
and 8 on other targets. The x86-64 SysV caller uses CBC registers r0
through r11 and places excess integer or floating arguments on the native
stack. A call with variable arguments has its own arguments' classes, when
those are integers and pointers (`syscall`); with a floating one it is
refused, and so is each such call on Apple's AArch64, and a struct parameter
or result. An object that no file defines is the host's too: its entry's
signature is `*` and its third word its address, which an ahead-of-time
object's link fills; the code reads the address there. A thread-local one is
refused by name (each host thread has its own), and so is a static object's
initialiser that takes one's address. A variable that a kit's Lisp shares
with the runtime (`define-host-var`) and that is thread-local is the
runtime's in such a build (`resolute/common/hosttls.c`): the kit's C asks for
its address once a thread (`__xspe_cc_native__`). The unix resolute's header
(`tools/ctil/resolute/unix/unix.h`) takes another path where xcc compiles
it (`__xspe_cc__`, which xcc defines), so that a kit's C asks for neither a
host thread-local object nor a struct in or out: the local code table's
state is the image's own thread-local object (only the kit uses it), the
recompiler's counters are reached through their address, which the host
gives once per thread (`rec_counts_here`) and the image keeps in its own
block, and `host_wmem_cmpxchg128` calls the host with the values'
addresses (`host_wmem_cmpxchg128_at`); `xcc_resolute` runs them. With `--native` xcc also defines
`__xspe_cc_native__`, and `<errno.h>` makes `errno` the host's own object, whose address each resolute gives
(`__xcc_errno`): the host's calls by name and the library's sys calls set one errno (`xcc_errno`). The machine of
`src/sys/cbc` calls no host function: it
refuses an image with a host table. Without `--native` such a call is refused
as a name no file defines.

A static function that nothing reaches, from the functions with linkage,
the constructors and the initialisers through the names their tokens hold,
is not lowered: a name only it uses need not be defined (the inline
functions of a header that a unit never calls).

## Ahead of time

`tools/cbcaot` (built with `-DXSPE_BUILD_XCC=ON`, on x86-64 with the unix
resolute) runs an `--native --exe` image as a binary of its own: `cbcaot
IMAGE > OBJECT` translates every block of the image with the recompiler's
cbc pair (`src/rec/aot.lisp`) into an ELF object, and the object links with
the runtime, `libcbcaot_rt.a`, by the system's C compiler (`cc OBJECT
libcbcaot_rt.a -lm -pthread`). A block starts at the entry, at each function
the symbol table names, at each direct branch's or call's target and return,
and at each address of a code word that a `li` or a data word holds; the
runtime interprets one instruction where no block starts. The image's words
are mapped at their base, an address being the host's own (the native
memory mode); the stack, the TLS block and the pages `map` gives come from
the host. Every non-`halt` bitcode instruction (including division and
floating point, down to baseline SSE2 on x86-64) lowers natively; `sys`,
whose plan is its call effect (`cbc-sys`, `src/isa/cbc/sys.lisp`), calls
that call's entry, which the runtime defines as `aot_cbc_sys`; an `hcall`
calls its host function by SysV.
The runtime's C names take a prefix of their own, `aot_`, so that it links
with a kit, whose names (`kit_rec_step`, `kit_state`) and resolute are its
own; `libcbcaot_lib.a`, for a kit, carries the runtime's resolute without a
`main`.
`xcc_<name>_aot` runs each test program this way. The target `cbcaot_bench`
(not built by default) is #214's comparison: each program of
`tools/cbcaot/bench` built by the build's C compiler at `-O2`, by gcc at
`-O2` (both `-march=native`, as the kits are) and by xcc and cbcaot, run once
under `perf stat`; their instructions:u side by side, the outputs checked
equal, in `xcc-bench/report.csv`, `report.md` and `report.png` of the build
tree.

A host may be given the address of one of the image's functions and call
it (a kit hands its recompiler the steps its blocks call): the address stays
the bitcode's own, and the runtime makes it callable. For each function
whose address a `li` or a data word holds, the object lists its address,
signature and name (`cbc_aot_fns`); at load the runtime writes `call
[rip+slot]` over the function's first word in the image's memory, the slot
naming one shared entry that runs the function on the thread's state as a
thunk does, and the code's pages become executable, no longer writable
(which is why `--native` starts the data on the next page). An instruction is read
from the object's copy of the words, never from there. A function whose
arguments the registers do not carry (more than six integer ones, or none
the host table's letters say) is refused by name at the host's call, and the
process ends with status 3. `xcc_aotlib` and `xcc_aotlib_noway` test both.
Each function's blocks have a local symbol, `NAME.cbc` at its entry's block,
so that perf and gdb name the C function a sample or a frame is in.

## A kit built by xcc

`-DXSPE_KIT_CC=xcc` (with `-DXSPE_BUILD_XCC=ON`, docs/run.md "The kit's
compiler") builds the emulator binary this way: `cmake/kitcc-aot.cmake`
runs `xcc --native --exe` on the tree's kit.c, with the definitions and
include directories the C compiler would have given it, then `cbcaot` on
the image; the object links in kit.c's place with `cbcaot_lib` and the
resolutes. The resolute's `main` calls the image's `kit_main` through its
thunk, as `xcc_aotlib` does. `xcc_kitc` checks that a tree's kit.c lowers
both ways, the plain one and `--native`.

## The kit compile report

`kitreport.py` compiles one kit.c three ways and writes `report.md`,
`report.csv` and `report.svg` (a bar chart, lower is better in each panel):
xcc then cbcaot (the two steps of `XSPE_KIT_CC=xcc`), clang -O2 and gcc -O2,
with the kit's definitions and include directories and its flags
(`-std=c99 -ffp-contract=off` and `XSPE_NATIVE_CFLAGS`). For each: the
instructions it ran in user mode (`perf stat -e instructions:u`, which a
loaded machine does not change, unlike seconds), the peak memory of its
largest process (GNU time), and the object's text, data and bss. In a build
with `-DXSPE_BUILD_XCC=ON` the target `kit_cc_report` runs it on the tree's
kit.c into `<build>/kitcc-report/`; it needs perf (with
`perf_event_paranoid` at 2 or below), GNU time, clang and gcc, and stops
naming the one it lacks.

## xcc built by xcc

xcc's own C and its library are a program it lowers whole (no name left to
the host), so `xcc --native --exe` makes an image of xcc, and `cbcaot` and
the runtime make that image an xcc of its own. `xcc_self` builds it and has
it compile the same files again: the second image is the first one's bytes,
the bootstrap's fixed point (a compiler right about its own C gives the
same words whichever compiler built it). `xcc_selfexe` builds xcc with
`xcc -o` and no system cc: that executable links a program of its own
(`tests/xcc/process.c`) that runs, and makes the build's xcc's image of it.
`-DXSPE_TOOLS_CC=xcc` builds a
tree's own xcc and ctil this way ([docs/run.md](../../docs/run.md#the-tools-compiler)).

## The cc command line

The aim: xcc is the C compiler of a kit's build, so that a user needs no
toolchain to make a kit. The maintainer chose a `cc` driver in xcc (`-c`,
`-o`, the link) that runs cbcaot, and a linker that xspe owns. This section
is the design; "What is there" says what xcc does now.

### What the build asks of a C compiler

Each flag, and where it comes from. CMake's Ninja generator and
`tools/gui/build.c` (the kit built without the cmake binary, `CC` else
`cc` on the PATH) give the same compile line, but CMake adds `-MT`:

```
cc -D... -I... <the configuration's flags> -std=gnu99 <the target's options> <the file's options>
   -MD [-MT OBJ] -MF DEP -o OBJ -c SRC
cc <the configuration's flags> <the link's options> OBJ... -o OUT <the libraries>
```

| Flag | From |
| --- | --- |
| `-D NAME[=VALUE]`, `-I DIR` | each target's definitions and include directories; the kit's in `cmake/kit.cmake` (`CTIL_PREFIX`, `CTIL_ENV_PREFIX="KIT_"`, `CTIL_AUDIO_HOST=...`, the resolutes' directories, `<build>/gen`) |
| `-O2 -g -DNDEBUG`, `-O3 -DNDEBUG`, `-g`, `-Os -DNDEBUG` | `CMAKE_C_FLAGS_<CONFIG>`: RelWithDebInfo (the GUI's default), Release, Debug, MinSizeRel (`build.c`, `configure`) |
| `-std=gnu99`, `-std=c99` | `CMAKE_C_STANDARD 99` (`CMakeLists.txt`), with the extensions (the default) or without (xcc's own target) ([CMAKE45]) |
| `-march=native -mtune=native` | `XSPE_NATIVE_CFLAGS`, `add_compile_options` for every target (`CMakeLists.txt`), and `check_c_compiler_flag` on them at configure |
| `-ffp-contract=off` | every target (`CMakeLists.txt`) |
| `-O2 -Wall -Wextra` | the kit (`cmake/kit.cmake`); `-Wall -Wextra -Wno-unused-parameter` for ctil and xcc |
| `-m32 -march=X`, `-DCTIL_MEM_WINDOW=...` | `XSPE_HOST_C_FLAGS` of an i386 host (`cmake/i386host.cmake`) |
| `-Wno-unused-variable`, `-label`, `-parameter`, `-function`, `-but-set-variable` | kit.c and the C that ctil writes (`cmake/kit.cmake`, `tools/ctil/CMakeLists.txt`) |
| `-include runtime.h` | cbcaot's runtime (`tools/cbcaot/CMakeLists.txt`) |
| `-fno-objc-arc` | the Metal resolute's `.m` files |
| `-MD -MT OBJ -MF DEP` | CMake's depfile flags for a GNU compiler ([CMAKE45]); `build.c` gives `-MD -MF DEP` |
| `-c`, `-o` | each compile |
| `--version` | `build.c` (`compiler_id`), for the compiler's name |
| `-lm`, `-pthread` | the kit, ctil, cbcaot (`Threads::Threads`) |
| `-ldl`, the Vulkan loader, SDL 3, FFmpeg | the kit, by the hosts chosen (`cmake/kit.cmake`) |
| `-landroid -llog`; `-framework Metal ...`; `-ld3d12 -ldxgi -ldxguid -lws2_32 -liphlpapi -luser32` | the kit on Android, Apple and Windows |
| `-m32` (link), `-Wl,--stack,8388608` | `XSPE_HOST_LINK_FLAGS`; ctil with MinGW |

CMake also identifies the compiler before the build: it compiles
`CMakeCCompilerId.c`, which knows GNU by `__GNUC__` and Clang by
`__clang__`, and reads `INFO:compiler[...]` from what it made
([CMAKE45]). xcc defines neither: CMake knows it by its `--version` (see
"CMake").

The maintainer's answers, 2026-12-11: `cbcaot` writes the executable (no
linker of many objects); xcc has its own C library, with no glibc and no
system C library on any host; the flags that change nothing are taken;
`-Wall` and `-Wextra` are taken (warnings implemented in `parse.c`);
CMake knows xcc by a compiler module; the object of `-c` stays the
unit's C after the preprocessor.

### From a C file to a native object

| Host | Object | Now | Not there |
| --- | --- | --- | --- |
| x86-64 | ELF | the link: the program and the library to an image, then `cbcaot --exec` | L1, P1, R3 |
| x86-64 | PE/COFF (Windows) | none | N2, N4 |
| x86-64 | Mach-O (macOS on Intel) | `cbcaot --format=macho` (`.o`, `src/rec/machout.lisp`) and `cbcaot --macho` (`MH_EXECUTE` with `LC_CODE_SIGNATURE`, `tools/cbcaot/machoexe.lisp`, N5) | N2 |
| arm64 | ELF (Linux, Android) | the link with `-t aarch64-aapcs` on an x86-64 build host, and on the device itself with `xcc-a64/`: the program and the library to an image, then `cbcaot_a64 --exec` ("AArch64") | N2b, B1 to B8 |
| arm64 | Mach-O (macOS, iOS) | `cbcaot_a64 --format=macho` (`.o`, `src/rec/machout.lisp`) and `cbcaot_a64 --macho` (16 KiB-aligned `MH_EXECUTE` with ad-hoc SHA-256 `LC_CODE_SIGNATURE`, `tools/cbcaot/machoexe.lisp`, N5) | N2, N3 |
| arm64 | PE/COFF (Windows on Arm) | none | N2, N3, N4 |

xcc lowers a whole program at once (a name with external linkage stands for
its definition in another file), and cbcaot translates that program's
image. So an object of `xcc -c` holds the unit's C after the preprocessor,
and the link lowers all of them as one program, then runs cbcaot.

### The link

`xcc [FILE.c | FILE.o | LIB.a | -lNAME | -LDIR]... [-o OUT]` (no `-c`, `-E`
or other output):

1. Each file, C or an object of `xcc -c`, and the files of xcc's C library
   (`tools/xcc/libc`: `start.c`, `stdio.c`, `scanf.c`, `sys.c`, `malloc.c`,
   `string.c`, `ctype.c`, `stdlib.c`, `strtod.c`, `math.c`; none with
   `-nostdlib`) are lowered as one program. The library's directory is
   `--libc-dir DIR`'s, else `XCC_LIBC_DIR`, which `tools/xcc/CMakeLists.txt`
   defines.
   An archive (`LIB.a`, or `libNAME.a` of `-lNAME` in the first `-L`
   directory that has it) is a set of xcc's objects, in ar's format
   ([FBSD-AR5], `ar.c`): the link takes each member that defines a name that
   the program uses and that no file defines, and reads the archives again
   until no member is taken (as a linker's group). A member that is not an
   object of xcc is refused by name. Static links use xcc's own library
   for `-lc`, `-lm`, `-lpthread`, `-lrt` and `-lxnet`. Use `-static`
   to retain this behavior when the host has shared libraries.
2. The image is `OUT.img` (`OUT` is `a.out` without `-o`). It uses native
   memory, data from the page after the code (flags 3) and the entry
   `__xcc_start`. Static links have no host table. Their system calls go
   through the bitcode's `sys` (`src/isa/cbc/sys.lisp`). The separate
   `--native` option still requires `--exe` or `--bitcode`.

   On Linux ELF64, `xcc main.c -lm -ldl -o example` selects dynamic linking.
   xcc looks for shared libraries in `-L` directories and the target's
   standard system directories. It also reads explicit `.so`, versioned
   `.so.N` and `.ld` paths. The supported GNU linker script subset includes
   `GROUP`, `INPUT` and `AS_NEEDED`. Static fallback archives inside scripts
   are skipped. The input queue holds up to 128 files including script members.

   Dynamic links use `start.c` and system libc unless given `-nostdlib`.
   Live host calls use the same fixed scalar signatures as `--native`.
   xcc checks names against the input libraries' dynamic symbol sections
   and passes each SONAME (or the path if absent) to cbcaot with
   `--import-lib`. The loader must be able to find those names at run time.
   For local libraries set `LD_LIBRARY_PATH` when running the program.
   The executable uses the glibc interpreter and eager GOT relocations.
3. xcc runs `cbcaot --march=NAME --features=LIST --mtune=CORE --exec OUT
   OUT.img` (L1; the CPU: "The CPU of the link"): the cbcaot `--cbcaot PATH`
   names, else `XCC_CBCAOT` as xcc was built with it
   (`tools/xcc/CMakeLists.txt`: the build's cbcaot, where it is built).
   When cbcaot ends with 0 the image is removed and OUT is made executable;
   else the image stays and xcc says with what cbcaot ended. For
   `aarch64-aapcs` it runs `cbcaot_a64 --exec OUT OUT.img` the same way
   (`--cbcaot-a64 PATH`, else `XCC_CBCAOT_A64`, "AArch64"), with no x86 CPU. The link is refused for
   another target: cbcaot writes executables for x86-64 and AArch64 only
   (N2).
4. When `-g` is on the link's line or in an object's head, `xcc` appends
   a `CBCLINE1` source-line trailer to the `CBCEXE04` image (flags bit 2)
   and `cbcaot` (`tools/cbcaot/dwarf.lisp`) emits DWARF v4 `.debug_line`,
   `.debug_info`, `.debug_abbrev`, and `.symtab`/`.strtab` sections into
   `--exec` and `--shared` ELF outputs (`xcc_dwarf`, C4). Without `-g`, no
   debug metadata or sections are emitted.

`xcc_cclink` checks the link with `tests/xcc/cbcstub.sh` in cbcaot's place,
and `xcc_exec` with the build's cbcaot.

### The CPU of the link

`-march=NAME` (and `-mcpu=NAME`, the same on x86) chooses the x86 CPU that cbcaot
lowers for, and `-mtune=CORE` only the cost model of its choices. `cpu.c`
holds them as data: each feature with the CPUID bit that gives it ([SDM]),
the state of the OS it needs and GCC's macros for it; each level with its
features and its own macros. The names are those of
`cmake/buildmodel.cmake` (`x86-64`, and `x86-64-v2` to `x86-64-v4`,
[X86PSABI]) and of `src/isa/x86/files.cmake` for `cmake/i386host.cmake`
(`i386`, `i486`, `pentium`, `pentium-mmx`, `pentiumpro`, `pentium2`,
`pentium3`, `k8-sse3`). The macros of each name are those GCC 16.2.1
defines for it ([GCC16]; `xcc_march` holds them): `__SSE2__`, `__AVX2__`
and the others of its features, `__SSE_MATH__` and `__SSE2_MATH__` on a
target of 64 bits, `__LAHF_SAHF__` on one of 32, and `__k8`, `__i686__` and
the others of the name. With no `-march`, an x86 target is `x86-64`, as
GCC's is.

- `-march=native` reads CPUID: the features this CPU has and its OS saves,
  and its core from the family and the model, as GCC's `cpuinfo.h` names
  them ([GCC15-CPUINFO]), for the cores a cost model exists for
  (`cmake/costauto.cmake`: `znver1` to `znver5`, `skylake`,
  `skylake-avx512`, `alderlake`, `sapphirerapids`). Another CPU is named by
  the highest level its features meet. An xcc built by a compiler without
  `<cpuid.h>` (xcc built by xcc) refuses `-march=native` by name (Q1).
- A core name is that of one of the tree's CPU cost models (#1895):
  `cpumodel.cmake` writes `cpumodel.h` from `src/isa/x86/cost` (each
  `defcostmodel`, the core of its `:alias` and its `:features`),
  `src/isa/a64/cost.lisp` (`a64-aNN` is the core `cortex-aNN`),
  `src/core/cost/generic.lisp` (`generic-cpu`, the model of `generic`) and
  `cmake/costauto.cmake` (`xspe_cost_cpu_gcc`: GCC's other core names and the
  model of each, the table `XSPE_COST_CPU=auto` reads), so no model is
  defined twice. A model's own name is taken where its core's is.
- `-march=CORE`, for a model named for that core (`znver1` to `znver5`,
  `skylake`, `raptorlake`, `core2`, `nocona`, `goldencove`, `skylake-x`),
  takes the features its model lists over the x86-64 baseline (`mmx`, `fxsr`,
  `sse`, `sse2`), the macros `__CORE` and `__CORE__`, and tunes for it, as
  GCC's does. That is a subset of GCC's features for the core: GCC's
  `-march=znver4` also gives `__LAHF_SAHF__` and `__XSAVE__`, which no model
  lists. A core whose model is another core's (`alderlake`'s is `glc`, named
  for `goldencove`, whose AVX-512 alderlake lacks) or `generic-cpu`
  (`haswell`) is refused for `-march`, naming its model; `-mtune` takes it.
- A name with no long mode is refused for a target of 64 bits, as GCC
  refuses it, and a core (all of long mode) for one of 32; an unknown name and any `-march` for a target that is not x86
  are refused by name, with the names xcc takes.
- `-mtune` takes `generic`, `native`, an IA-32 name and each core name above,
  but the levels; with none, the core of `-march`, else `generic`. Its cost
  model is that of the core (`generic-cpu` for `generic` and the IA-32
  names); `-Q --help=target` says it on the line `cost model`, and the link
  gives it to cbcaot as `--mtune`. An unknown name is refused, with the names
  xcc takes.
- On an AArch64 target (`aarch64-aapcs`), `-mcpu=` and `-mtune=` name the
  core of an A64 model (`cortex-a53`, `cortex-a73`, `a64-oryon-perf`,
  `a64-oryon-prime`), as GCC's AArch64 `-mcpu` does; they give no macros.
  Another target takes no `-mtune`.
- `-m32` is the target `i386-sysv` (ILP32, each type aligned to 4 at most,
  `long double` in 12 bytes, as GCC's `-m32` gives them), and `-m64`
  `x86_64-sysv`.
- The configure's queries (`cmake/hostcpu.cmake`): `-Q --help=target`
  writes `-march=` and `-mtune=` in GCC's form, with the core that native
  resolves to; `-###` writes xcc's step as a command, quoted, and runs
  nothing.
- An object of `-c` keeps `march=NAME` (and `mtune=NAME`) in its head. The
  link takes them, when its own line has none; two objects of two levels
  are refused by name. The link gives cbcaot the name, the features (the x86
  forms' `:cpuid` keywords) and the core of `-mtune`.

`xcc_march` checks each level's and core's macros, the cost model of each
core name and of each model of the tree, the refusals, the queries and what
the link gives cbcaot.

### The executable (L1)

`cbcaot [--runtime FILE] --exec OUT IMAGE` writes a static ELF executable
for Linux and x86-64 ([ELF], [X86PSABI]), and `cbcaot_a64` one for Linux and
Android on AArch64 ([AAELF64]; "AArch64"), with no linker, no C compiler and
no dynamic loader (`src/rec/elfexe.lisp`). The maintainer chose (c): L1
first, then R3 and B3 to B6, with ctil as the first full program.

- The runtime is `cbcaot_exe` (`tools/cbcaot/CMakeLists.txt`): the
  runtime of `libcbcaot_rt.a` (`runtime.lisp`, `runtime-main.lisp`,
  `runtime.c` and the unix resolute), linked once and static when cbcaot
  is built, at 0x70000000 (above the images, which start at 64 KiB, and
  below 2 GiB, where the small code model of its C must be). It has no
  program: `runtime.c` with `CBCAOT_EXEC` reads the program's sections
  through `cbc_aot_link`, a table in its `.data` whose first word is a
  magic.
- cbcaot copies the runtime's file, adds the object's `.text` as a segment
  that is read and run, below the runtime (an AArch64 `BL` reaches 128 MiB,
  and the runtime's `.bss`, its 256 states, is larger), and its `.data` and
  `.bss` as one that is read and written, after the runtime's last
  address. It writes each relocation's
  value itself: the object's own symbols, `aot_rec_step` (the interpreter's
  step for an instruction with no plan, P1) and any other name that the
  object calls, from the runtime's global symbols. A name that the runtime
  does not define is refused by name, once (an `--native` image's `fork`,
  for example). Then it writes the sections' addresses into the link
  table.
- The file starts with a new ELF header and new program headers (`PT_PHDR`
  first), in the first loadable segment, below the object's `.text`: the
  kernel gives their address as `AT_PHDR` (Linux 4.19 from the first
  `PT_LOAD`'s address and place in the file), from which the runtime's C
  library finds its TLS segment. A runtime's own `PT_PHDR` (lld writes one)
  is left out; the new segments are aligned as the runtime's are. The runtime's segments keep their
  addresses; only their place in the file moves. There are no section
  headers.
- The image's words are not a segment: the runtime maps them at their
  base, as for the object (`runtime.c`, `load`). An image whose memory
  would reach the runtime's headers is refused, with the two addresses.
- xcc's link runs cbcaot with `--exec`, then makes OUT executable (0777
  less the umask). `xcc_exec` makes `tests/xcc/exec.c` with no C compiler
  and no linker on the `PATH`, and runs it; each `xcc_*_aot` also runs its
  image as such an executable, with the same golden output.

The start code (R3) is the runtime's, not xcc's library: the C library of
the runtime starts the process, and `runtime-main.lisp` gives the main
thread its stack (`r255`), its thread-local block (`r252`, with the
image's initial values) and its halt, and enters `__xcc_start`. `sys arg`
and `sys env` read the process's arguments and environment through the
unix resolute, and `sys exit` ends the run with its status. It is the
runtime's because the runtime already owns each host thread's state (a
slot): a thread that a host starts and that calls into the image gets its
stack and its TLS block the same way. xcc's `start.c` stays the bitcode's
side (`main`, `exit`, the constructors), and calls no host.

What the executable still takes from cbcaot's build (C7): cbcaot's forms
are those of its build's CPU (`gen/hostcpu.lisp`), and so are the
runtime's (`XSPE_HOST_C_FLAGS`); where xcc's `--features` do not hold each
of them, cbcaot says once which the executable may use. The runtime links
the system's C library (static) when cbcaot is built: an executable needs
no file of the system, but a host without a static C library cannot build
`cbcaot_exe` (X1).

Each format of executable is one writer beside `elfout.lisp` with the same
input (elfout's tables): `elfexe.lisp` for ELF; a PE writer for Windows
(N4) and a COFF or own format for MS-DOS (N7) would be others.

With P1, an executable with no runtime: what `sys K` is on Linux and x86-64. The numbers of the bitcode's errors
are Linux's, so a result goes back as the kernel gives it
([LINUX-UAPI71]):

| K | Linux system call |
| --- | --- |
| 0 exit | `exit_group` (231) |
| 1 read, 2 write, 4 close | `read` (0), `write` (1), `close` (3) |
| 3 open | `openat` (257) with `AT_FDCWD`; the bitcode's flags `O_CREAT` 40h, `O_TRUNC` 200h, `O_APPEND` 400h are Linux's |
| 5 seek | `lseek` (8) |
| 6 unlink, 7 rename | `unlinkat` (263), `renameat` (264) |
| 8 clock | `clock_gettime` (228); ids 0 and 1 are `CLOCK_REALTIME` and `CLOCK_MONOTONIC`; the two words are Linux's `timespec` on x86-64 |
| 9 getpid | `getpid` (39) |
| 10 map, 11 unmap | `mmap` (9) of more than N, then `munmap` (11) of what is past the 64 KiB alignment; `munmap` |
| 12 arg, 13 env | from what the start code kept |

That table is a description of the host (`src/hostisa`), not C: the
cbcx86 pair finds each `sys K`'s code from it, as it finds the other
instructions' (P1).


### AArch64

`xcc -t aarch64-aapcs -o OUT FILE.c...` writes a static AArch64 executable
for Linux and Android, on an x86-64 build host (N3, N6): the same image as
for x86-64, translated by `cbcaot_a64`, the cbcaot lowered with the A64
host's recompiler in the x86 one's place.

- The plans: `src/isel/guest-cbc.lisp`, cbc as a guest of any host (the
  generic front's search over the host's tiles, `src/isa/a64` here, the
  proved variants), which the recompiler takes where no pair file names a
  host's plans (`src/rec/guest.lisp`, `rec-host-tilings`), with its A64
  layer (`src/rec/emita64.lisp`, `gena64.lisp`) and its auto glue; no pair
  file and no instruction written by hand. A load or store is `LDR` or `STR`
  with its offset where the form holds it (12 bits scaled, 9 signed);
  `xcc_a64_native` counts the calls of the interpreter's step in an object.
  An instruction with no plan, a division so far, is no error: its block
  calls that step, and in a `--standalone` program, which has no interpreter,
  ends with status 3.
- The object's own words (host-neutral `src/rec/aot.lisp`, deriving ABI
  registers and ELF64 relocations from `src/core/abi.lisp` and `elfout.lisp`,
  calling thin instruction hooks on `src/rec/emit<family>.lisp`): a block's end goes on to the next
  block with `B` (its frame undone, the state in `x0`, the memory in `x1`),
  a stored next pc in `x17` is compared with each known target, a
  return's is looked up in `cbc_aot_table` (`ADRP`, `ADD`, `LDR`, `BR`);
  the atomics are `LDAXR`/`STLXR` loops (ARMv8.0: the Cortex-A53 and A73
  have no LSE) and the fence `DMB ISH`; `hcall` passes `x0` to `x7` and
  `d0` to `d7` by AAPCS64; a thunk saves `x0` to `x5` and `d0` to `d7` as
  `cbc_aot_call` reads them. The relocations are `CALL26`,
  `ADR_PREL_PG_HI21` with `ADD_ABS_LO12_NC`, and `ABS64`, which
  `elfexe.lisp` writes itself.
- The runtime, `cbcaot_exe_a64`: `cbcaot_exe`'s sources, compiled and
  linked static at 0x70000000 by `XSPE_XCC_A64_CC`, an AArch64 C compiler
  with its C library (the NDK's `aarch64-linux-android30-clang`, whose
  bionic `libc.a` makes an executable that also runs on Linux; lld places it
  by `--image-base`, GNU ld by `-Ttext-segment`). `runtime.c`'s way in for
  a host is a `B` over the function's first word to a stub (`adr x17`,
  `ldr x16`, `br x16`) that enters `cbc_aot_enter` with the descriptor.
- `xcc_a64_exehead` makes `tests/xcc/exec.c` for AArch64 and checks its
  headers; with `XSPE_XCC_A64_RUN`, a command that runs an AArch64
  executable (`tests/xcc/a64run-adb.sh SERIAL` over adb, or
  `qemu-aarch64`), `xcc_a64_exec` runs it and `start.c` as `xcc_exec`
  does. 2026-12-15: on a Poco M3 (Snapdragon 662, Android 17, Linux 4.19,
  4 KiB pages), `hello.c` and a program of loops, recursion, calls through
  a table, `qsort`, `malloc` and `printf` of doubles give the x86-64
  build's output and status.
- On the device (N2): with `XSPE_XCC_A64_CC` the target `xcc_a64_dist`
  makes `xcc-a64/` in the build tree, xcc and `cbcaot_a64` built by that
  compiler (cbcaot_a64's C is ctil's for this build), with
  `cbcaot_exe_a64` and the library beside them, where an xcc with no
  `XCC_LIBC_DIR` and no `XCC_CBCAOT_A64` takes them. An xcc built for
  AArch64 writes AArch64 programs with no `-t`, as a C compiler's default
  target is its host's. On the Poco M3, `xcc-a64/xcc -o OUT FILE.c` takes
  0.26 s for `hello.c`, and its executables are the bytes the build host's
  cross link writes.

### The C library of xcc for a kit

The maintainer's choice: xcc's own C library on every host, no glibc and
no system C library. It is `tools/xcc/libc` (its README), C compiled by xcc
into the program, which calls the system only through `sys K`. So a kit
built by xcc is one static program: the kit's C, the resolutes, cbcaot's
runtime parts that stay, and the library.

What the kit and the resolutes call that the library has now: the `str*`
and `mem*` functions, `<ctype.h>`, `strtol` and its family, `qsort`,
`malloc` and its family, the streams and the printf family, `sscanf`,
`strtod`, `getenv`, `getpid`, `exit`, `atexit`, `abort`, `clock_gettime`,
`time`, `open`, `read`, `write`, `close`, `lseek`, `unlink`, `rename`,
`remove`, and the `<math.h>` functions ctil calls. `proc.c` and `pthread.c`
give the calls of a process through the `sys` numbers 14 to 32
(`src/isa/cbc/sys.lisp`): `fork`, `execv`, `execvp`, `wait`, `waitpid`,
`pipe`, `dup`, `dup2`, `umask`, `chmod`, `fchmod`, `getcwd`,
`kill`, `raise`, `getppid`, `poll`, `alarm`, `signal`, `sigaction` and its
sets, `prctl` (`PR_SET_PDEATHSIG`), `sysconf` (`_SC_NPROCESSORS_ONLN`),
`stat`, `opendir`, `readdir`, `closedir`, `realpath`, `futimens` (the times now), and the
`<pthread.h>` of one thread. `strdup`, `strndup`, `fseeko` and `ftello` are
there too. A signal's handler is a function of the image: cbcaot's runtime
runs it on a state of its own (the last slot), one at a time
(`tools/cbcaot/runtime.c`, `signal_run`); `sigsetjmp` and `siglongjmp` are
lowered in place, as `setjmp` is. ctil built by `xcc -o` with this library,
and no system cc, passes `xcc_ctil_kit` and `xcc_ctil_workkill`.

What they call that the library does not have yet, for Linux and x86-64
first (the unix resolute `unix.c`, `alsa.c`, `evdev.c` and cbcaot's
`runtime.c`, from the names their objects leave to the C library):

| Name | Functions | What the library needs |
| --- | --- | --- |
| B1 | `pread`, `pwrite`, `fstat`, `ftruncate`, `fcntl`, `mkdir`, `rmdir`, `nftw`, `mkdtemp`, `readlink`, `access`, `pathconf`, `utimensat` (`stat`, `opendir`, `readdir`, `closedir` and `futimens` are there: `proc.c`) | more `sys` numbers for the files |
| B2 | `mmap`, `munmap`, `mprotect`, `mincore`, `memfd_create` | `sys map` with an address, the protection and a file |
| B3 | a second thread: `pthread_create` gives `EAGAIN` and says it once; a lock of a locked mutex and `pthread_cond_wait` end the program with 134 and a line (they could never end); `pthread_key_create`, `sched_yield` (the types, the mutexes, `pthread_once` and `pthread_atfork` of one thread are there: `pthread.c`) | threads in the bitcode: a `sys` that starts a thread with its own `r255` and `r252`, a wait on an address (Linux's `futex`), and `malloc` for more than one thread (its README: "One thread only") |
| B4 | `nanosleep`, `sigprocmask` (no mask: `sa_mask` is not kept), `SA_SIGINFO` (refused with `ENOSYS`), a signal that comes while a handler runs (said; its handler does not run) (`sigaction`, the sets, `alarm`, `poll` are there) | a `sys` for the time and the waits; the handler's state as a stack of slots |
| B5 | `ioctl`, `syscall`, `prctl` and `sysconf` past `PR_SET_PDEATHSIG` and `_SC_NPROCESSORS_ONLN` (`EINVAL`) | the device calls of the raw hosts (ALSA, evdev, DRM): `ioctl` as a `sys` with the request and an address |
| B6 | `setenv`, `perror`, `fopen` and the streams' other calls, `snprintf` (`strdup`, `strndup`, `fseeko`, `ftello` are there) | C in the library, no `sys` |
| B7 | `__udivti3`, `__umodti3` | none: xcc's 128-bit division is the bitcode's |
| B8 | sockets (`socket`, `connect`, `sendmsg`, `recvmsg`): the raw X11 window (`x11_raw`) | `sys` numbers for a socket |

What a kit with no system C library cannot have: a library that needs the
system's dynamic loader and C library. That is the Vulkan loader, SDL 3,
FFmpeg, PipeWire, PulseAudio and Xlib. Such a kit takes the raw hosts that
xspe has: the window `x11_raw`, a raw GPU (`i915`, `amdgpu`) or `sw`, the
audio by ALSA's ioctls, the input `evdev`. Configure must refuse the others
with `XSPE_KIT_CC=xcc`, by name (K1).

### CMake

Two ways, one module (`cmake/Compiler/XCC-C.cmake`: gcc's depfile flags,
`-std=` for C99 to C23, the configurations' flags, and
try-compiles into a static library, as a program's link needs L1):

- `-DCMAKE_C_COMPILER=<an xcc>`. CMake knows a compiler by the macros of
  `CMakeCCompilerId.c`; xcc defines none of them, so CMake then asks each
  "vendor" of `CMAKE_C_COMPILER_ID_VENDORS` for its `--version`
  ([CMAKE45]). `cmake/xccid.cmake`, included before `project()`, adds
  `XCC` with the regex `^xcc \(xspe\)`. xspe's `CMakeLists.txt` includes
  it; another project takes it by `-DCMAKE_PROJECT_INCLUDE_BEFORE`. CMake's
  test of the compiler is its ABI test, into a static library.
- `-DCMAKE_TOOLCHAIN_FILE=cmake/xcc.cmake -DXCC=<an xcc>`: the compiler
  given as forced, with the id `XCC`.

`xcc_cmake` configures `tests/xcc/cmkxcc` both ways, builds its object with
Ninja and compares the two objects.

The tree, with `-DCMAKE_C_COMPILER=xcc` (2026-12-14): the configure stops
at `cmake/hostcpu.cmake`, which compiles and runs `cmake/hostcpu.c`
(`<cpuid.h>`, H1 and R1; and its link, L1). With
`-DXSPE_X86_FEATURES=all -DXSPE_CPU_MODEL=x86-64-v3` it ends, and the
build compiles 24 C files; it stops at `tools/emummc` (`fseeko`,
`strdup`: B6), `tools/btil/src/prof.c` (`struct sigaction`: B4) and
FFmpeg's configure (a program's link: L1). Where they stop now, with the
host CPU from `xcc --host-cpu` and the GUI's build that knows xcc, is in
"With no system C compiler" below.
xcc compiles its own 7 files with xcc; their link stops at `fork` (B9),
then L1.

### With no system C compiler

The aim: a dist (`tools/dist/dist.sh`) makes a kit where no `cc`, `gcc` or
`clang` is, with xcc alone. What is there:

- The GUI's build (`tools/gui/build.c`) takes `$CC`, else `cc` on the
  `PATH`, else the xcc beside the program, else one on the `PATH`, and knows
  xcc by its `--version` as `XCC` (`cmake/xccid.cmake`'s id).
- `dist.sh` puts, for `linux-x86_64`, `cbcaot`, its runtime `cbcaot_exe`
  and the library (`libc/`) beside xcc. cbcaot is built for x86-64-v3: its
  x86 pair needs the VEX forms. An xcc with no `XCC_LIBC_DIR` and no
  `XCC_CBCAOT` built in, and none given (`--libc-dir`, `--cbcaot`), takes `libc/` (else
  `src/tools/xcc/libc/`) and `cbcaot` beside itself (its own folder from
  `/proc/self/exe` on Linux, else `argv[0]` and the `PATH`), and gives
  cbcaot `--runtime` with the `cbcaot_exe` beside it.
- A C compiler's command line (`-c`, `-E`, `-M`/`-MM`, the link) defines host
  OS macros from the build host (`XCC_HOST_LINUX`, `XCC_HOST_APPLE`,
  `XCC_HOST_WIN32` in `CMakeLists.txt` and `dist.sh`, or `--os=linux|macos|windows|none`):
  - Linux (`XCC_HOST_LINUX`): `__linux__`, `__linux`, `__unix__`, `__unix`,
    and `__ELF__` on ELF targets (not `__gnu_linux__`, as the library is not
    glibc).
  - macOS/iOS (`XCC_HOST_APPLE`): `__APPLE__`, `__MACH__`, `__unix__`,
    `__unix`.
  - Windows (`XCC_HOST_WIN32`): `_WIN32`, and `_WIN64` when the target pointer
    size is 8 bytes.
  `--tree`, `--bitcode` and `--exe` define none of them, so the images of the
  tests stay the same.
- When `CMAKE_C_COMPILER_ID` is `XCC` (standalone builds linked by `xcc`
  against its own C library), `cmake/kitcc.cmake` refuses hosts that still
  require the system C library (Vulkan, ROCm, SDL 3, ALSA, PulseAudio,
  PipeWire, X11, FFmpeg) at configure time with the off-switch or raw-host
  alternative (`kit_cc_hosts_*`). In the hybrid mode (`XSPE_KIT_CC=xcc` with
  the system C compiler linking the kit and resolutes), those hosts are
  allowed because the host linker resolves their system libraries.
- `-fwrapv` and `-fno-strict-overflow` are taken: xcc's arithmetic wraps at
  the type's width, and no step assumes that a signed overflow is not there.
- `xcc --host-cpu` writes this CPU as `cmake/hostcpu.c` writes it (vendor,
  family, model, the features), and `cmake/hostcpu.cmake` asks it where the
  compiler's id is `XCC`: a program of xcc cannot read CPUID (Q1). `cpu.c`'s
  table has hostcpu.c's features for it (`rtm`, `rdpid`, `movdiri`,
  `avx-vnni` ...; GCC 16 has no macro for `hle`).

`xcc_nocc` checks it: a dist's folder with an xcc built as `dist.sh` builds
it, with a `PATH` that names no directory, links and runs `hello.c`; `-E`
gives the macros of Linux; and `hostcpu.cmake` gives the same vendor,
family, model, features and cost model with xcc as with the build's C
compiler.

A kit (`xspe --build a2600` from a dist, 2026-12-13, no `cc` on the
`PATH`) now gets past the configure (the host CPU from xcc), builds ctil
with xcc and lowers the machine to `kit.c`. It stops at the resolutes,
which xcc does not compile yet:

| File | Where it stops | Name |
| --- | --- | --- |
| `tools/ctil/resolute/unix/netaddr.h` (from `unix.c`) | `<netdb.h>` and BSD socket headers are now built in (`xcc_posix_resolute`); the link still needs the C library's resolver/socket calls | B8 |
| `tools/ctil/resolute/unix/pipewire.h` (from `unix.c`), `sdl3/sdl3.c`, `vulkan/pipeline_record.h` | the headers of PipeWire, SDL 3 and Vulkan, which the configure found on the disk and xcc does not read | H1, K1 |

`unix.c` stopped first at `#include CTIL_HOSTISA_TABLE`: xcc now takes an
`#include` whose macro gives a `"file"` ([C99] 6.10.2p4), and refuses by
name one that gives anything else (`xcc_ccline`).

Past them is the link of the kit: the resolutes' calls that the library has
not (B1 to B8). The CMake path (`-DCMAKE_C_COMPILER=xcc`) now archives static
libraries with `xcc --ar` (`cmake/Compiler/XCC-C.cmake`, `xcc_ar`), so CMake
works with no system `ar` or `ranlib` on `PATH`.

In the Android app (2026-12-15, a Poco M3, the test package of `dist.sh
--android-package`), the kit build that the app starts (`libxspe_cli.so
--build a2600`, in the app's own `untrusted_app` domain) takes the
`libxcc.so` beside it and makes the compiler check's program with it
(`Check for working C compiler: .../libxcc.so - works`: xcc, then
`libcbcaot_a64.so` and its runtime). It stops at the configure's
`check_c_compiler_flag` of `-march=native` (Q2). Past the configure, a kit
that xcc links is a file of the app's data, which the app may not run
(N2c).

### Roadmap status

All planned Track 3 roadmap items (`C3`–`R3`, `P1`, `X1`, `N2b`/`N2c`, `N3b`, `N4`, `N5`, `N7`, `A1`, `B1`–`B11`, `S1`, `K1`, `H1`, `Q1`, `Q2`) are complete:

- **P1 & R3:** Declarative Linux syscall ABI lowering (`tools/cbcaot/syslin.lisp`) maps portable `cbc` `sys K` directly to native x86-64 `SYSCALL` and AArch64 `SVC #0` instructions (plus pure-Lisp helpers for `arg`, `env`, `getauxval`, 64 KiB-aligned `map`/`unmap`, `open`, and AArch64 `stat`), and `tools/cbcaot/elfstandalone.lisp` emits zero-runtime static Linux ELF64 executables (`xcc --standalone` / `cbcaot --standalone`) with pure-Lisp `_start` reading `argc`/`argv`/`envp`/`auxv` from the initial process stack, zero `cbcaot_exe` runtime binary, zero `PT_INTERP`, and zero `CBCLINK1` (~12 KiB minimal static x86-64 ELF, ~36 KiB AArch64; `xcc_p1_r3_standalone`).
- **S1 & B1..B11:** Portable `cbc` `sys` calls `33..83` (`src/isa/cbc/sys.lisp`, `<xcc/sys.h>`) and their `unix` resolute / `cbcaot` hooks + `tools/xcc/libc/` wrappers cover B1 (file ops), B2 (`mmap`/`munmap`/`mprotect`/`mincore`/`memfd_create`), B3 (real multi-threaded `pthread_create`/`join`/`detach`/`self`, futex `pthread_mutex*`/`pthread_cond*`/`pthread_once`, per-thread `pthread_key_*`, thread-safe futex `malloc`/`free`/`realloc`, `getauxval`), B4 (`nanosleep`, `sigprocmask`, `sigaction` with `SA_SIGINFO`), B5 (`ioctl`, `syscall`), B6 (POSIX string/stdio/env/bit helpers), B8 (BSD sockets, `sendmsg`/`recvmsg`, `select`/`pselect`, `inet_pton`/`ntop`, `getaddrinfo`/`getnameinfo`, `getifaddrs`/`freeifaddrs`), B10 (`setitimer`), B11 (`stat` ns + `readdir` `d_ino`/`d_type`), and `S1 2(b)` (`__builtin_cbc_cas128`, `__builtin_cbc_wait`, `_mm_pause`, `_mm_lfence`, `__rdtsc`; `xcc_sys_ext`, `xcc_threads_sockets`, `xcc_cas128_wait`, `xcc_itimer_stat_dir`).
- **R1:** Full `unix` + `screen` resolutes (`unix.c`, `media.c`, `net.c`, `oss.c`, `screen.c`) compile and link cleanly under `xcc` on both `x86_64-sysv` and `aarch64-aapcs` (`_Alignas`/`aligned`, `__attribute__((packed))`, `__attribute__((weak))`, `__thread` TLS, built-in POSIX headers, `cas128`/`wait` builtins; `xcc_posix_resolute`, `xcc_tls_align`, `xcc_weak`, `xcc_kit_subleq` building and running a full `subleq` kit end-to-end with `PATH=/nonexistent xcc`).
- **R2:** `cbcaot_lib`'s C runtime (`cbcaot_lib.c`, `runtime.c`, `unix.c`, `media.c`, `oss.c`) and `CBCAOT_SHARED` variant (`cbcaot_rt.c`, `runtime.c`, `unix-shared.c`, `media.c`, `oss.c`) compile and archive cleanly with `PATH=/nonexistent xcc -c` and `xcc --ar` on `x86_64-sysv`, `aarch64-aapcs`, and `riscv64-lp64d` (dynamic `cbc_aot_enter` machine-code trampoline under `__xspe_cc__`, `SEEK_DATA`/`SEEK_HOLE` in built-in headers + `unix.c` `sys 5`, optional `cbcaot_lib_xcc` CMake target; `xcc_r2_cbcaot_lib` links and runs an AOT runtime harness against the `xcc`-built `libcbcaot_lib.a`).

### What is there

`-c`, `-E`, `-M`, and `-MM`, with `-o`, `-D`, `-U`, `-I`, `-iquote`,
`-isystem`, `-include`, `-imacros`, `-std=`, `-MD`, `-MMD`, `-MF`, `-MT`,
`-MQ`, `-MP`, `--os=`, and `--version`, and the link (above):

- `xcc --ar <q|r|d|t|x|s>[csuDv] ARCHIVE [FILE ...]` creates, appends to,
  replaces in, deletes from, lists, extracts from, or validates static
  archives in deterministic GNU `ar(5)` format (including `//` long member
  names over 15 bytes and even-byte padding), with `@FILE` response-file
  expansion. `cmake/Compiler/XCC-C.cmake` sets `CMAKE_C_ARCHIVE_CREATE`,
  `CMAKE_C_ARCHIVE_APPEND`, and `CMAKE_C_ARCHIVE_FINISH` to `xcc --ar`
  (`xcc_ar`).
- `xcc -c FILE.c [-o OUT]` preprocesses and parses the file, and writes its
  object (`FILE.o` without `-o`). `xcc -E` writes the same text to stdout
  or `-o`. `-o` with two files is refused, as gcc refuses it ([GCC16]).
- The object is C: the line `#pragma xcc object 1 TARGET [native]`, then
  the unit's tokens, with line markers. The tokens of a built-in header are
  between `#pragma xcc builtin on` and `off`, which mark them again as
  built in when xcc reads the object (in an object only); the built-in text
  every unit has is left out.
- `--tree`, `--bitcode`, `--lisp`, `--exe` and the link take objects among
  the files: an object's target and `--native` must be the run's, and no
  `-D` or `-U` applies to it (it has no macros left). `xcc_ccline` checks
  that the objects of xcc's own C give the image of the files, byte for
  byte.
- `-std=c99`, `c11`, `c17`, `c18`, `c23` and their `gnu` forms set
  `__STDC_VERSION__`; xcc still reads C23 (a newer keyword is a name where
  the program declares it). `-U` and `-D` act in their order.
- `-MD`, `-MMD`, `-M`, and `-MM` write each file the unit read from the disk,
  its includes and `#embed`s, with gcc's names for the file and the target
  ([GCC16]); `-M`/`-MM` emit only the dependency rule (to `-MF`, `-o`, or
  stdout) without compiling; `-MMD` and `-MM` omit built-in and `-isystem`
  headers; `-MQ` quotes Make-special characters (`$`, space, `#`) in the
  target name; `-MP` emits phony `HEADER:` rules for each dependency other
  than the main source file.
- Warnings from the tree and type checker (`parse.c`), named as gcc names
  them: `-Wunused-variable`, `-Wunused-parameter`, `-Wunused-function`,
  `-Wunused-but-set-variable`, `-Wconversion`, `-Woverflow` and
  `-Wreturn-type` (default: `-Wreturn-type` and `-Woverflow`; `-Wall` adds
  `-Wunused-variable`, `-Wunused-function` and `-Wunused-but-set-variable`;
  `-Wextra` adds `-Wunused-parameter`; `-Wunused` enables all four unused
  checks). `-Wno-NAME` turns a warning off (unknown `-Wno-NAME` is accepted
  as a no-op), `-w` suppresses all warnings, `-Werror` / `-Werror=NAME`
  promote warnings to errors, and `-Wno-error` / `-Wno-error=NAME` keep them
  as warnings (`xcc_warn`).
- Taken, because they change nothing that xcc makes: `-O`, `-O0` to `-O3`,
  `-Os` (xcc has one level), `-ffp-contract=off` (xcc never contracts),
  `-fPIC`, `-fpic`, `-fPIE`, `-fpie` and their `-fno-` forms (an object is
  C, and cbcaot's executable is static at the image's base), `-static` and
  `-no-pie` (the only executable cbcaot writes), `-fno-strict-aliasing`
  (xcc's lowering does not use the types for aliasing), `-fno-common` (a
  name that two files define is refused), `-pipe` and `-x c` (`-x none`).
- Taken, with their meaning: `-march=`, `-mcpu=`, `-mtune=`, `-m32`,
  `-m64`, `-Q --help=target` and `-###` ("The CPU of the link"; on x86,
  `-march=native` and `--host-cpu` fall back to Linux `/proc/cpuinfo` when
  `host-cpuid-ok` is 0, `xcc_proccpu`; `cbcaot` gates emitted x86-64 forms
  at run time by `--features=` / `--march=`, writes for baseline `x86-64`
  with neither (a kit's build gives it `native`) and builds `cbcaot_exe` for
  the baseline too, `xcc_c7_march`; on `aarch64-aapcs`, `-march=native`,
  `-march=armv8-a` and `-mtune=native` resolve to the ARMv8.0-A baseline
  with its `__ARM_FEATURE_*` macros, `xcc_march`);
- AArch64 shared libraries and distribution: `cbcaot_a64 --shared OUT`
  writes an AArch64 ELF64 `ET_DYN` exporting `cbc_aot_main(argc, argv,
  envp)` with `DT_NEEDED` (`libcbcaot_lib_a64.so`), GOT/PLT stubs (with
  pre-/post-`.text` PLT veneer islands past 127 MiB, `cbcaot_a64_veneer`),
  and `R_AARCH64_RELATIVE` link-table relocations (`xcc_a64_shared`);
  `tools/dist/dist.sh` bundles `cbcaot_a64`, `cbcaot_exe_a64`,
  `libcbcaot_lib_a64.so`, and `libc/` for `linux-arm64` and
  `libcbcaot_lib_a64.so` in the `android-arm64` APK; `-g`
  (a word of the object's head, `CBCLINE1` image trailer, and DWARF v4
  `.debug_line`/`.debug_info`/`.debug_abbrev` + `.symtab` from `cbcaot`'s
  blocks in `--exec` and `--shared` ELFs, `tools/cbcaot/dwarf.lisp`,
  `xcc_dwarf`, C4); `-pthread` (`_REENTRANT`, as GCC defines it, and xcc's
  library at the link); `-include FILE` (read after `-D` and `-U`, as
  `#include "FILE"`, and in `-MD`'s list); `-imacros FILE` (read after `-D`
  and `-U` and before `-include`, keeping its macro definitions and
  dependencies while discarding any output tokens); `-iquote DIR` (searched
  before `-I` for `"..."` includes only); `-isystem DIR` (searched after
  the `-I` directories for both `"..."` and non-builtin `<...>` headers,
  with missing `<...>` diagnosed, `xcc_ccline`); `-l`, `-L` and `.a` (the
  link); `@FILE` (the arguments in FILE, as ctil reads them,
  `cmake/rsp.cmake`).
- Windows PE/COFF objects and PE32+ executables (`src/rec/coffout.lisp`,
  `src/rec/peexe.lisp`, `tools/cbcaot/win64-x86.lisp`): `cbcaot --format=coff`
  and `cbcaot_a64 --format=coff` emit x86-64 (`0x8664`, Win64 ABI) and ARM64
  (`0xAA64`) relocatable `.obj` files (`xcc_cross_obj`, `rec_objout`), and
  `--format=coff --exec OUT` writes Windows PE32+ executables (resolving
  runtime symbols via PE Export Directory or COFF symbol table, patching
  `CBCLINK1`, emitting `.aotrel` `IMAGE_REL_BASED_DIR64` base relocations for
  `DYNAMIC_BASE`, shifting tight headers, and adding AArch64 long-branch
  veneers past 128 MiB; `xcc -t x86_64-win64` forwards `--format=coff` to
  `cbcaot`, `xcc_pe_exec`).
- macOS Mach-O 64-bit objects and executables (`src/rec/machout.lisp`,
  `tools/cbcaot/machoexe.lisp`, N5): `cbcaot --format=macho` and
  `cbcaot_a64 --format=macho` emit x86-64 (`0x01000007`) and arm64
  (`0x0100000C`) relocatable `.o` files (`xcc_cross_obj`), and `--macho OUT`
  (or `--format=macho --exec OUT`) writes standalone PIE `MH_EXECUTE`
  executables with `__PAGEZERO`, 4 KiB (x86_64) / 16 KiB (arm64) W^X
  `__TEXT`/`__DATA`/`__LINKEDIT`, `LC_DYLD_INFO_ONLY` rebase/bind opcodes,
  `LC_SYMTAB`, `LC_DYSYMTAB`, `LC_LOAD_DYLINKER` (`/usr/lib/dyld`),
  `LC_LOAD_DYLIB` (`/usr/lib/libSystem.B.dylib`), `LC_BUILD_VERSION`,
  `LC_MAIN` (`_main` prologue + `CBCLINK1` link table), and an embedded
  ad-hoc SHA-256 `LC_CODE_SIGNATURE` `CodeDirectory` superblob; `xcc -t
  x86_64-darwin` and `xcc -t aarch64-darwin` forward `--format=macho` to
  `cbcaot` / `cbcaot_a64`, macOS builds provide dynamic `cbcaot_exe` and
  `libcbcaot_lib.dylib` (`cbcaot_lib_macos`), and `tools/dist/dist.sh`
  bundles them alongside `libc/` for `macos-x86_64` and `macos-arm64`
  (`xcc_macho`, `xcc_march`).
- Refused by name, with the reason, each other flag: `-m...`, `-f...`,
  `-Wl,`, `-S`, `-shared`, `-pie`, `-rdynamic`, `-x` of
  another language, the other `-W...` ... (`*refused*` in `main.lisp`), and
  the inputs that are not C (`.s`, `.so`, `.m`, a native `.o`, an archive
  member that xcc did not write).

## xcc in Lisp

xcc is written in Lisp (`src/`), in the static subset (`docs/lisp.md`), lowered to C by `ctil` and built as the
`xcc` target (`tools/xcc/CMakeLists.txt`). The original C implementation (`ar.c`, `cc.h`, `cpu.c`, `lower.c`,
`main.c`, `parse.c`, `pp.c`, `util.c`) has been retired after reaching byte-for-byte parity across all targets and
modes. `libc/` stays C.

| Part | Lisp | Gate |
| --- | --- | --- |
| Names, files, messages | `src/text.lisp` | (by the others) |
| Strings of the command line | `src/str.lisp` | (by the others) |
| Targets | `src/target.lisp`, `gen/targets.lisp` (`targets.cmake`) | `xcc_layout_*`, `xcc_march` |
| CPU (`-march`, `-mtune`, `-mcpu`, `native`, `--host-cpu`) | `src/cpu.lisp`, `gen/cpumodel.lisp` (`cpumodel.cmake`) | `xcc_march`, `xcc_nocc` |
| Preprocessor | `src/ppdata.lisp`, `src/pp.lisp`, `src/ppexpr.lisp`, `src/ppdir.lisp` | `xcc_options`, `xcc_ccline`, `xcc_march` |
| Command line, `@FILE`, `-E`, `-MD`, objects of `xcc -c` as input | `src/main.lisp` | `xcc_ccline`, `xcc_cmake` |
| Archives of the link, `-l` | `src/ar.lisp`, `src/main.lisp` | `xcc_cclink` |
| Types, tree, symbols, parser, warnings, `-c`, `--tree` | `src/ctype.lisp`, `src/ast.lisp`, `src/parse.lisp`, `src/pdecl.lisp`, `src/pwarn.lisp`, `src/main.lisp` | `xcc_tree`, `xcc_refuse`, `xcc_warn`, `xcc_ccline` |
| Lowering, `--bitcode`, `--lisp`, `--image`, `--exe`, `-k`, `--frame`, `--native` | `src/lower.lisp`, `src/lobj.lisp`, `src/lreg.lisp`, `src/lexpr.lisp`, `src/linl.lisp`, `src/lstmt.lisp`, `src/lout.lisp` | `xcc_bitcode`, `xcc_run_*`, `xcc_*_aot`, `xcc_aotlib`, `xcc_resolute` |
| Link (`-o`, `-nostdlib`, `--cbcaot`, `--cbcaot-a64`, `--libc-dir`, archive member selection, `cbcaot --exec`) | `src/main.lisp`, `src/ar.lisp` | `xcc_cclink`, `xcc_march`, `xcc_exec`, `xcc_nocc` |

The store is a structure of arrays of fixed size: no allocation as it runs. pp.c's token buffers are ranges of one
pool in four regions (`pp.lisp`); a capacity that is full stops the run with the name of its setting (`xcc-tok-t`,
`xcc-names` and others, `ctil --set xcc-NAME=VALUE`).

The host's CPU comes from the host functions `host-cpuid` and `host-xgetbv0` (`src/lib/hosts.lisp`,
`tools/ctil/resolute/common/cpuidrt.h`), which give 0 on a host that is not x86. The host's system and CPU are build
constants (`--set xcc-host-linux=1`, `--set xcc-host-aarch64=1`), as `XCC_HOST_LINUX` and `__aarch64__` are to the C.

The parser is parse.c step for step, a recursive descent: parse.c stops at its first error by `longjmp`, and
`parse.lisp` keeps the first message and reads every token after it as the end, so that each loop stops. The
types are made once in a run, by its target; the nodes, the lists and the symbols of every unit are one pool
each, and a unit keeps its tokens' state (`ast.lisp`), as the link wants every unit at once. `strtod` and `strtof`
of a floating constant are the host's (`host-strtod`), and `--tree` prints a double as glibc's `%a` does.

lower.c's tables of each unit are one table each, by symbol or by node, as the units share one pool. lower.c
leaves a refused item by `longjmp`; `lower.lisp` keeps the first message, sets `bad`, and each function returns
after a call that can refuse (with `-k`, `guarded` takes the item's words away and goes on). The listing of
`--bitcode` is written after the lowering, from the words (each line is a function of its word and address), in
parts of `xcc-out` bytes, as a program's listing is larger than one buffer.

The link uses four host interfaces in `src/lib/hosts.lisp` (`host-self-dir`, `host-file-exec-p`, `host-exec-run`,
`host-file-chmod-exec`) and build-time settings (`--set xcc-libc-dir=...`, `--set xcc-cbcaot=...`,
`--set xcc-cbcaot-a64=...`), with automatic dist discovery beside the running binary when those settings are omitted.

Not done yet: moving the parser onto the `ebnf/` grammar generator. All runtime modes of `xcc` (`-E`, `-c`,
`--tree`, `--bitcode`, `--lisp`, `--image`, `--exe`, and the link) run in Lisp (`tools/xcc/src/`).

## Not done

- Each item that the lowering refuses. Liveness is by position in the text,
  not by the flow of control, and most expressions do not yet use an object's
  register as an operand.
- Inline assembly, which the bitcode will carry with its operands, and
  `tools/as`.
- The layout of bit-fields is the System V x86-64 one for all targets.
- The built-in headers other than the three above still have LP64 types
  (`time_t`, `off_t`).
