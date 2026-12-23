#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""imagesize.py CTIL [NM]: ctil's containers are static arrays, and Windows starts no program whose image is 0x77000000 bytes
or more ("Access is denied"). Measured on Windows Server 2025 with empty programs: a SizeOfImage of 1,995,517,952 runs, the
next size tried does not. The image of an ELF or Mach-O ctil is held to the same size: the same sources make about the same
one everywhere, so a host that is not Windows sees it first. ROOM is what the containers may still grow by before somebody
has to look at them."""
import struct
import subprocess
import sys

LIMIT = 0x77000000
ROOM = 32 << 20


def image_size(d):
    """the bytes of address space that the program D takes when it is loaded"""
    if d[:2] == b'MZ':
        return struct.unpack_from('<I', d, struct.unpack_from('<I', d, 0x3C)[0] + 24 + 56)[0]
    if d[:4] == b'\x7fELF':
        e = '<' if d[5] == 1 else '>'
        wide = d[4] == 2
        off = struct.unpack_from(e + ('Q' if wide else 'I'), d, 32 if wide else 28)[0]
        size, count = struct.unpack_from(e + 'HH', d, 54 if wide else 42)
        lo, hi = None, 0
        for i in range(count):
            p = off + i * size
            if struct.unpack_from(e + 'I', d, p)[0] != 1:
                continue
            at, mem = (struct.unpack_from(e + 'Q', d, p + 16)[0], struct.unpack_from(e + 'Q', d, p + 40)[0]) if wide else \
                      (struct.unpack_from(e + 'I', d, p + 8)[0], struct.unpack_from(e + 'I', d, p + 20)[0])
            lo, hi = at if lo is None else min(lo, at), max(hi, at + mem)
        return hi - (lo or 0)
    if d[:4] == b'\xcf\xfa\xed\xfe':
        total, p = 0, 32
        for _ in range(struct.unpack_from('<I', d, 16)[0]):
            cmd, size = struct.unpack_from('<II', d, p)
            if cmd == 0x19 and d[p + 8:p + 24].rstrip(b'\0') != b'__PAGEZERO':
                total += struct.unpack_from('<Q', d, p + 32)[0]
            p += size
        return total
    sys.exit('imagesize.py: %s is no PE, ELF or 64-bit Mach-O program' % sys.argv[1])


def tables(program, nm):
    """the largest static objects, a line each, where nm tells their sizes"""
    try:
        out = subprocess.run([nm, '-S', '--size-sort', program], capture_output=True, text=True, check=True).stdout
    except (OSError, subprocess.CalledProcessError):
        return ['(%s does not tell the tables\' sizes)' % nm]
    rows = [r.split() for r in out.splitlines()]
    return ['%13s  %s' % (format(int(r[1], 16), ','), r[3]) for r in rows[-12:][::-1] if len(r) == 4]


size = image_size(open(sys.argv[1], 'rb').read())
if size > LIMIT - ROOM:
    sys.exit('ctil\'s image takes %s bytes; Windows starts none of %s or more, and %s of room are to be left, so at most %s. '
             'Its largest tables (the containers\' bounds: tools/btil/src/config.h, the engines\' DEFSTOREs):\n%s' %
             (format(size, ','), format(LIMIT, ','), format(ROOM, ','), format(LIMIT - ROOM, ','),
              '\n'.join(tables(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else 'nm'))))
print('ctil\'s image: %s bytes, %s under the limit of Windows\' loader' % (format(size, ','), format(LIMIT - size, ',')))
