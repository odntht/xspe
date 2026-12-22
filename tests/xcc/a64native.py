#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""a64native.py memory|order OBJECT: the calls of aot_rec_step, the interpreter's step, in an AArch64 object of
cbcaot_a64's. With memory, a program of loads and stores and one system call, more than one call is a load or store that
is none of AArch64's. With order, a program of an acquire and a release of each width and three atomic changes, each
acquire has its DMB ISHLD and each release its DMB ISH, for the step has no barrier; and a DMB ISH comes after each
change's STLXR, which lets a later LDR go first."""

import struct
import sys

R_AARCH64_CALL26 = 283


def sections(elf):
    shoff, = struct.unpack_from("<Q", elf, 0x28)
    size, count, _ = struct.unpack_from("<HHH", elf, 0x3A)
    # type, flags, address, offset, size, link, info, alignment, entry size
    return [struct.unpack_from("<IQQQQIIQQ", elf, shoff + size * k + 4) for k in range(count)]


def main():
    what, path = sys.argv[1:3]
    elf = open(path, "rb").read()
    secs = sections(elf)
    steps = 0
    for kind, _, _, off, size, link, _, _, _ in secs:
        if kind != 4:  # SHT_RELA
            continue
        symtab = secs[link]
        names = secs[symtab[5]][3]
        for at in range(off, off + size, 24):
            _, info, _ = struct.unpack_from("<QQq", elf, at)
            name, = struct.unpack_from("<I", elf, symtab[3] + 24 * (info >> 32))
            end = elf.index(b"\0", names + name)
            steps += elf[names + name:end] == b"aot_rec_step" and (info & 0xFFFFFFFF) == R_AARCH64_CALL26
    code = b"".join(elf[off:off + size] for kind, flags, _, off, size, *_ in secs if kind == 1 and flags & 4)
    words = struct.unpack(f"<{len(code) // 4}I", code)
    ishld = words.count(0xD50339BF)
    ish = words.count(0xD5033BBF)
    stlxr = [k for k, w in enumerate(words) if w & 0x3FE0FC00 == 0x0800FC00]
    bare = sum(0xD5033BBF not in words[k + 1:k + 6] for k in stlxr)
    print(f"{what}: {steps} calls of the interpreter's step, {ishld} DMB ISHLD, {ish} DMB ISH, {len(stlxr)} STLXR")
    calls = 2 if what == "order" else 1  # a compare-and-swap's two ways each have the program's end
    if steps > calls:
        sys.exit(f"{steps} calls of the interpreter's step where the program has {calls} system calls: loads and stores with no plan")
    if what == "order" and (ishld < 4 or ish < 4):
        sys.exit(f"{ishld} DMB ISHLD and {ish} DMB ISH where the program has 4 acquires and 4 releases")
    if what == "order" and (len(stlxr) < 3 or bare):
        sys.exit(f"{bare} of {len(stlxr)} STLXR have no DMB ISH behind them; the program has 3 atomic changes")


main()
