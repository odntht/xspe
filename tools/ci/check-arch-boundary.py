#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Check the architecture boundaries of src/core/ and src/present/ in Lisp code (comments and strings left out).

Rules:
  1. src/core/ is architecture-neutral: no file names a package isa.<x> (a qualified symbol isa.<x>:sym or
     isa.<x>::sym, or a package designator such as (:use ... :isa.<x>), (:import-from :isa.<x> ...),
     (in-package :isa.<x>), 'isa.<x>).
  2. src/present/ knows no machine: no file names a package sys.<x>, dev.<x> or os.<x>.
  3. src/present/ is guest-agnostic: a file names the ISAs of one GPU host at most (GPU_ISA_FAMILY: the parts of
     one host interface, as Vulkan's vk and spirv, count as one), so no presenter pairs a guest GPU with a host GPU
     (an M x N pair). Every isa.<x> a presenter names must be in GPU_ISA_FAMILY, so a GPU the table lacks cannot
     slip past rule 3; and every ISA the table names must exist under src/isa/.
  4. Monotonic shrinking: an entry of LEGACY_GPU_PAIR_FILES must still exist and still name more than one family.

Usage: check-arch-boundary.py [--root DIR]. Prints each failure as path:line: message, and exits 1 on any.
"""
import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

# The GPU ISAs of src/isa/ and the host interface each belongs to. The parts of one host's interface share a family
# (its API and its shader ISA); every other GPU is a family of its own, so a guest GPU and a host GPU of one vendor
# (the PS4's gcn and an AMD host's rdna) stay two.
GPU_ISA_FAMILY = {
    'vk': 'vulkan', 'spirv': 'vulkan',
    'dx12': 'd3d12', 'dxil': 'd3d12', 'dxbc': 'd3d12',
    'mtl': 'metal', 'air': 'metal',
    'adreno': 'adreno', 'agx': 'agx', 'cuda': 'cuda', 'gcn': 'gcn', 'gs': 'gs', 'gx': 'gx', 'gxm': 'gxm',
    'i915': 'i915', 'mali': 'mali', 'mc6847': 'mc6847', 'mw8080': 'mw8080', 'nds2d': 'nds2d', 'ndsgx': 'ndsgx', 'nv2a': 'nv2a', 'nvmme': 'nvmme',
    'nvsass': 'nvsass', 'pica': 'pica', 'pm4': 'pm4', 'psxgpu': 'psxgpu', 'r700': 'r700', 'rdna': 'rdna',
    'rdp': 'rdp', 'tms9918a': 'tms9918a', 'rogue': 'rogue', 'rsx': 'rsx', 'scanout': 'scanout', 'usse': 'usse', 'videocore': 'videocore', 'vivante': 'vivante',
    'voodoo': 'voodoo',
}

# Presenters that pair more than one GPU family: they may only leave (rule 4); none is left
LEGACY_GPU_PAIR_FILES = frozenset()

SYM_CHARS = r"A-Za-z0-9_.*+\-%<>=/!?$&^~"
# isa.<x>, sys.<x>, dev.<x>, os.<x> as a package: before a package marker (sym:) or as a designator token (:isa.x,
# #:isa.x, 'isa.x, isa.x), the token's own dots kept (sys.ps3.present)
PACKAGE_RE = re.compile(
    r"(?<![" + SYM_CHARS + r"])(?:#?:|')?(isa|sys|dev|os)\.([A-Za-z0-9\-]+)((?:\.[A-Za-z0-9\-]+)*)"
    r"(?=::?[" + SYM_CHARS + r"]|[^" + SYM_CHARS + r":]|$)",
    re.IGNORECASE,
)


def strip_lisp_comments_and_strings(text):
    """Lisp comments (; and #| |#, nested), strings and character literals as spaces, newlines kept."""
    out = []
    i = 0
    n = len(text)
    in_string = False
    block_depth = 0
    while i < n:
        ch = text[i]
        if block_depth > 0:
            if ch == '#' and i + 1 < n and text[i + 1] == '|':
                block_depth += 1
                out.extend((' ', ' '))
                i += 2
            elif ch == '|' and i + 1 < n and text[i + 1] == '#':
                block_depth -= 1
                out.extend((' ', ' '))
                i += 2
            else:
                out.append('\n' if ch == '\n' else ' ')
                i += 1
        elif in_string:
            if ch == '\\' and i + 1 < n:
                out.append(' ')
                out.append('\n' if text[i + 1] == '\n' else ' ')
                i += 2
            elif ch == '"':
                in_string = False
                out.append(' ')
                i += 1
            else:
                out.append('\n' if ch == '\n' else ' ')
                i += 1
        elif ch == '#' and i + 1 < n and text[i + 1] == '|':
            block_depth = 1
            out.extend((' ', ' '))
            i += 2
        elif ch == '#' and i + 1 < n and text[i + 1] == '\\':
            out.extend((' ', ' '))
            i += 2
            if i < n:
                out.append('\n' if text[i] == '\n' else ' ')
                i += 1
        elif ch == ';':
            while i < n and text[i] != '\n':
                out.append(' ')
                i += 1
        elif ch == '"':
            in_string = True
            out.append(' ')
            i += 1
        else:
            out.append(ch)
            i += 1
    return ''.join(out)


def package_refs(text):
    """the packages isa.<x>, sys.<x>, dev.<x>, os.<x> the code of TEXT names -> [(area, name, line)], each a
    lower-case area (isa, sys, dev, os) and the first name after it (isa.vk, sys.ps3)"""
    code = strip_lisp_comments_and_strings(text)
    refs = []
    for m in PACKAGE_RE.finditer(code):
        line = code.count('\n', 0, m.start()) + 1
        refs.append((m.group(1).lower(), m.group(2).lower(), line))
    return refs


class Failures:
    def __init__(self):
        self.items = []

    def add(self, path, line, text):
        self.items.append((path, line, text))

    def __bool__(self):
        return bool(self.items)

    def __iter__(self):
        return (f'{p}:{n}: {t}' if n else f'{p}: {t}' for p, n, t in self.items)


def lisp_files(root, area):
    d = root / area
    return sorted(d.rglob('*.lisp'), key=lambda p: p.parts) if d.is_dir() else []


def check(root, gpu_isa_family=None, legacy_gpu_pair_files=None):
    """the failures of the tree at ROOT"""
    family = GPU_ISA_FAMILY if gpu_isa_family is None else gpu_isa_family
    legacy = LEGACY_GPU_PAIR_FILES if legacy_gpu_pair_files is None else legacy_gpu_pair_files
    failures = Failures()

    for path in lisp_files(root, 'src/core'):
        rel = path.relative_to(root).as_posix()
        for area, name, line in package_refs(path.read_text(encoding='utf-8', errors='replace')):
            if area == 'isa':
                failures.add(rel, line, f'src/core/ names the package isa.{name}: core is architecture-neutral; '
                             'the ISA code belongs in src/isa/ or src/isel/')

    families_of = {}
    for path in lisp_files(root, 'src/present'):
        rel = path.relative_to(root).as_posix()
        seen = {}
        for area, name, line in package_refs(path.read_text(encoding='utf-8', errors='replace')):
            if area in ('sys', 'dev', 'os'):
                failures.add(rel, line, f'src/present/ names the package {area}.{name}: a presenter knows no '
                             'machine, device or OS; the machine gives it hooks (src/sys/<machine>/)')
            elif area == 'isa':
                if name not in family:
                    failures.add(rel, line, f'src/present/ names isa.{name}, which GPU_ISA_FAMILY '
                                 '(tools/ci/check-arch-boundary.py) does not list: a presenter takes GPU ISAs '
                                 'only; add it there if it is one')
                else:
                    seen.setdefault(family[name], (name, line))
        families_of[rel] = seen
        if len(seen) > 1 and rel not in legacy:
            names = ', '.join(f'isa.{n} ({fam}, line {ln})' for fam, (n, ln) in sorted(seen.items()))
            first_line = min(ln for _, ln in seen.values())
            failures.add(rel, first_line, f'names the ISAs of {len(seen)} GPU families: {names}; a presenter '
                         'draws for one host and takes a machine through hooks, never a guest GPU x host GPU pair')

    for rel in sorted(legacy):
        if not (root / rel).is_file():
            failures.add(rel, 0, 'stale LEGACY_GPU_PAIR_FILES entry (file removed; drop it from the allowlist)')
        elif len(families_of.get(rel, {})) <= 1:
            failures.add(rel, 0, 'stale LEGACY_GPU_PAIR_FILES entry (names one GPU family now; drop it from the '
                         'allowlist)')

    isa_dir = root / 'src/isa'
    if isa_dir.is_dir():
        for name in sorted(family):
            if not (isa_dir / name).is_dir():
                failures.add('tools/ci/check-arch-boundary.py', 0, f'GPU_ISA_FAMILY lists {name}, which src/isa/ '
                             'has no folder of: drop or rename it')
    return failures


def check_allowlists_locked():
    """Refuse re-populating the retired LEGACY_GPU_PAIR_FILES allowlist in this module."""
    failures = Failures()
    for rel in sorted(LEGACY_GPU_PAIR_FILES):
        failures.add(
            'tools/ci/check-arch-boundary.py',
            0,
            f'LEGACY_GPU_PAIR_FILES is permanently locked at 0; do not re-populate legacy allowlists (found {rel})',
        )
    return failures


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--root', type=Path, default=ROOT, help='the repository to check (default: this one)')
    args = ap.parse_args(argv)
    lines = list(check_allowlists_locked()) + list(check(args.root.resolve()))
    for line in lines:
        print(line)
    return 1 if lines else 0


if __name__ == '__main__':
    sys.exit(main())
