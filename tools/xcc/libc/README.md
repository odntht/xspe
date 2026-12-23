# tools/xcc/libc

xcc's C library: the parts of the C library that run in user space, written
here in C and compiled by xcc into the program that calls them, as more files
of its one image (the maintainer's choice on #214: no host C library, no
`libc.a`; builds are unity builds). What needs the system (files, the clock,
memory pages, the end of the program) goes through the bitcode's `sys` call,
which each host's resolute answers (`tools/xcc/libc/sys.c`, `<xcc/sys.h>`).

Every file here is ours. Where exactness decides a result (the printing and
reading of floating numbers) the method is a published one, credited in
`docs/refs.md`; the mathematical functions are within the error the C
standard and IEEE 754 allow, not bit for bit another library's.

| File | What it gives |
| --- | --- |
| `string.c` | `<string.h>`: the `mem*` and `str*` functions (`strdup` and `strndup` are in `malloc.c`), `strtok_r`, `memmem`, `strerror` (glibc's texts) |
| `ctype.c` | `<ctype.h>` in the "C" locale, the only one: ASCII |
| `stdlib.c` | `strtol` and its family (C23's `0b` too), `atoi`, `abs`, `qsort`, `bsearch`, `errno` (with `--native` the host's, which the resolute gives) |
| `malloc.c` | `malloc`, `free`, `calloc`, `realloc`: size classes in slabs of 64 KiB, no header on a small block |
| `sys.c` | the page source of `malloc` (the sys call map), `exit`, `_Exit`, `atexit`, `abort`, `getpid`, `getenv`, `clock_gettime`, `time`, and `open`, `read`, `write`, `close`, `lseek`, `unlink` over the sys call's files |
| `start.c` | a program's start: its arguments, `main`, `exit` (only a program with a `main` takes it) |
| `math.c` | the `<math.h>` functions ctil calls, within the error the file states |
| `stdio.c` | `<stdio.h>`: streams over the sys call's files, and the printf family, its floating conversions exact |
| `scanf.c` | `sscanf` and `vsscanf`, every C23 conversion but `long double`'s (no value in the bitcode: the scan stops there); it calls `strtod.c` |
| `strtod.c` | `strtod`, `strtof`, `atof`, correctly rounded ([CLINGER90]) |
| `proc.c` | POSIX's calls of a process over the sys calls 14 to 32: `fork` (with `pthread_atfork`'s handlers), `execv`, `execvp`, `waitpid`, `umask`, `chmod`, `fchmod`, `getcwd`, pipes, `dup2`, `kill`, `poll`, `alarm`, `signal` and `sigaction` (a handler is a function of the image), the signal sets, `prctl`'s `PR_SET_PDEATHSIG`, `sysconf`'s processors, `stat`, a directory's names, `realpath`, `futimens`, `_exit` ([POSIX]) |
| `pthread.c` | `<pthread.h>` of one thread: `pthread_create` gives `EAGAIN` (B3 in `tools/xcc/README.md`), a mutex is a word, a wait that could never end ends the program with 134 and a line |

A program takes the library by naming its files with its own:
`xcc --bitcode prog.c tools/xcc/libc/*.c`. The declarations are xcc's
built-in headers (`tools/xcc/src/ppdata.lisp`).

## Choices

* `qsort` is stable and sorts in place: insertion sort on runs of 16, then
  merges by rotations (SymMerge, [SYMMERGE] in `docs/refs.md`), O(n log^2 n)
  comparisons and no memory. A stable sort's order is unique, so it is the
  order of any other stable sort (glibc's merge sort's) whatever the ties.
* `malloc` keeps no header on a block up to 16 KiB: a slab of 64 KiB,
  aligned to its size, holds one size class and says which in its first 16
  bytes, with the slab's index, so `free` finds both from the address. It
  asks the page source `__xcc_pages` for slabs, never gives a small slab
  back, and serves a larger request with slabs of its own, which `free`
  keeps for a later request they fit (up to twice its size) while the kept
  ones span at most 16 MiB, then gives back. Its state is tables (index 0
  is none): a slab is a u32 index, a block a u32 handle (the slab's index
  and its place in it), a class's free blocks a list of handles. Its limits,
  each refused with ENOMEM and a line on stderr naming the request and the
  limit: 524,287 slabs at once (`XCC_MALLOC_SLABS`; 32 GiB of small slabs),
  2^32 slabs in one block, addresses below 2^48. The page source never
  gives an address twice (the sys call `map`): xcc built by xcc, on the nx
  kit's C, asked it for 4.6 million single slabs (290 GiB of addresses)
  while each block over 2048 bytes had its own, 8 GiB with the classes to
  16 KiB. A block is aligned as C asks for its size (8 bytes up to 8, 16
  above). Why: ctil, the first program, makes about 200,000 requests a run
  of its isel tests, 64% of them for 8 bytes or less, and frees a quarter
  (counted with an `LD_PRELOAD` counter on ctil built by gcc, 2026-12-07).
  One thread only, for now.
* `realloc(p, 0)`, which C23 leaves undefined, frees `p` and returns `NULL`,
  as glibc does.
* The printf family writes a double's exact value in base 10^9 (at most 767
  digits) and rounds it once, to nearest with ties to even, to the digits
  asked: every conversion is correctly rounded, so the text is glibc's.
  `%a` is exact too. `long double` has no value in the bitcode: `%Lf` writes
  `<long double>`.
* `strtod` and `strtof` start from the first 19 digits and step one unit at a
  time, comparing the exact value with the halfway point in big integers
  ([CLINGER90]); 800 digits and a 1 for any after them decide every case.

## Tests

`tests/xcc/libc.c` and `tests/xcc/malloc.c`, each lowered with the library and
run by the bitcode's interpreter, and built by the build's C compiler with
the host's C library: one golden file for both (`xcc_libc`, `xcc_malloc`).
`tests/xcc/printf.c`, `tests/xcc/scanf.c`, `tests/xcc/strtod.c` and `tests/xcc/unistd.c` (the file calls,
`time`, `strerror`) the same way, against glibc;
`tests/xcc/math.c` checks each function within its bound of a table of
glibc's values.
`tests/xcc/sys.c` (`xcc_sys`) is lowered only: its calls go to the unix
resolute.

## Not done

* What a kit and the resolutes need of the library that it does not have
  (B1 to B8: the files, `mmap`, threads, signals, `ioctl`, sockets):
  `tools/xcc/README.md`, "The C library of xcc for a kit".

* `scanf` and `fscanf` (only the string's are done), the rest of `<math.h>`,
  `pow`'s error for an exponent that is not an integer (it grows with
  |y log x|).
