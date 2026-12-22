#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# besys.sh ZIG OUT: a C library for 64-bit big-endian PowerPC Linux (musl, ELFv2) with nothing installed, to build
# and run xspe's C on a big-endian computer under qemu-ppc64 (user mode). ZIG is the zig program (0.17.1 tested):
# its package has musl's sources and headers. OUT gets include/ and lib/ as a compiler's --sysroot wants them.
#   clang --target=powerpc64-linux-musl --sysroot=OUT -static -fuse-ld=lld a.c -o a && qemu-ppc64 a
# tests/lowcmp.cmake takes such a compiler and runner (-DCC, -DRUN); a kit takes them as CMAKE_C_COMPILER_TARGET,
# CMAKE_SYSROOT and CMAKE_CROSSCOMPILING_EMULATOR.
set -eu
[ $# = 2 ] || { sed -n 3,9p "$0" >&2; exit 2; }
zig=$1 out=$2 t="powerpc64-linux-musl -mcpu=970"   # zig's own default is a POWER8, whose instructions no PPU has
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
echo 'int main(void) { return 0; }' > "$tmp/a.c"
# zig builds the library at its first link and says the files it links (-v)
link=$("$zig" cc -target $t -O2 -v "$tmp/a.c" -o "$tmp/a" -lm -lpthread 2>&1 | grep '^ld.lld ')
"$zig" cc -target $t -E -v "$tmp/a.c" 2>&1 > /dev/null |
    sed -n '/^#include <...> search starts here:/,/^End of search list/s/^ //p' > "$tmp/inc"
mkdir -p "$out/include" "$out/lib"
# the first folder of the list wins, so it is copied last; zig's own compiler headers (lib/include) stay out
sed '1!G;h;$!d' "$tmp/inc" | grep /libc/include/ | while read -r d; do cp -R "$d/." "$out/include/"; done
for f in $link; do
    case $f in
    */crt1.o | */libzigc.a) cp "$f" "$out/lib/" ;;
    */libc.a) cp "$f" "$out/lib/libmusl.a" ;;
    */libcompiler_rt.a) cp "$f" "$out/lib/libgcc.a" ;;
    esac
done
for f in crt1.o libmusl.a libzigc.a libgcc.a; do
    [ -f "$out/lib/$f" ] || { echo "besys.sh: $zig linked no $f: $link" >&2; exit 1; }
done
echo 'GROUP(-lmusl -lzigc -lgcc)' > "$out/lib/libc.a"   # zig has some of musl's functions in its own library
# zig's compiler library has no __clear_cache for PowerPC, which __builtin___clear_cache calls: each line written
# back and thrown out of the instruction cache (32 bytes a step: no line is shorter)
cat > "$tmp/icache.c" <<'EOF'
void __clear_cache(void *from, void *to)
{
	char *p, *a = (char *)((unsigned long)from & -32UL);
	for (p = a; p < (char *)to; p += 32)
		__asm__ __volatile__("dcbst 0,%0" : : "r"(p));
	__asm__ __volatile__("sync");
	for (p = a; p < (char *)to; p += 32)
		__asm__ __volatile__("icbi 0,%0" : : "r"(p));
	__asm__ __volatile__("isync");
}
EOF
"$zig" cc -target $t -O2 -c "$tmp/icache.c" -o "$tmp/icache.o"
"$zig" ar r "$out/lib/libgcc.a" "$tmp/icache.o"
# what a compiler's driver names besides: musl has libm, libpthread and the rest in libc.a, and a static C program
# needs nothing of crti, crtbegin and their like
: > "$tmp/e.c"
"$zig" cc -target $t -c "$tmp/e.c" -o "$tmp/e.o"
for f in crti crtn crtbegin crtbeginT crtend; do cp "$tmp/e.o" "$out/lib/$f.o"; done
for l in m pthread dl rt gcc_eh; do rm -f "$out/lib/lib$l.a"; "$zig" ar rc "$out/lib/lib$l.a" "$tmp/e.o"; done
