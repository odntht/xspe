#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Ban new bespoke M x N guest/host pairing files in src/isel/ and src/rec/.

Why this exists:
  xspe formalizes ISAs once in src/isa/<isa>/ as input to a generalized solver,
  not as an M x N matrix of ~1,000 hand-written guest/host combination files.
  Graphics routes through the abstract core:gfx state (mxgfx, src/present/) and
  shared grv RVSDG lowering; audio routes through core:audio; input routes through
  lib:hid. CPU instruction selection and code generation belong in single-ISA
  descriptions (src/isa/<isa>/), single-ISA host layers (src/isel/<host>.lisp,
  guest-<isa>.lisp, host-<family>.lisp, src/rec/emit<family>.lisp), and the
  generic solver (src/isel/, src/rec/).

Rules enforced across src/isel/ and src/rec/:
  1. No new bespoke <guest><host>*.lisp pairing files outside LEGACY_PAIRING_FILES.
     Any proposed exception requires strong architectural justification.
  2. Monotonic shrinking: every entry in LEGACY_PAIRING_FILES must still exist
     and still match the pairing guard; stale entries fail with a removal prompt.
"""
import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

LEGACY_PAIRING_FILES = frozenset({
    'src/isel/a32x86.lisp',
    'src/isel/a32x86p.lisp',
    'src/isel/a64x86.lisp',
    'src/isel/amdspv.lisp',
    'src/isel/amdspvt.lisp',
    'src/isel/cbcsq.lisp',
    'src/isel/cbcuxn.lisp',
    'src/isel/cbcx86.lisp',
    'src/isel/cudasm89.lisp',
    'src/isel/cudaspv.lisp',
    'src/isel/dx12rdna.lisp',
    'src/isel/dx12vk.lisp',
    'src/isel/dxbcspv.lisp',
    'src/isel/dxilrdna.lisp',
    'src/isel/dxilspv.lisp',
    'src/isel/gcnspv.lisp',
    'src/isel/gxmvk.lisp',
    'src/isel/gxmvktx.lisp',
    'src/isel/gxvk.lisp',
    'src/isel/m68kx86.lisp',
    'src/isel/mipsi386.lisp',
    'src/isel/mipsx86.lisp',
    'src/isel/mxdx12.lisp',
    'src/isel/nv2aspv.lisp',
    'src/isel/picaspv.lisp',
    'src/isel/picaspvt.lisp',
    'src/isel/picavk.lisp',
    'src/isel/pm4vk.lisp',
    'src/isel/pm4vktx.lisp',
    'src/isel/pm4vkwg.lisp',
    'src/isel/ppca64.lisp',
    'src/isel/ppci386.lisp',
    'src/isel/ppcx86.lisp',
    'src/isel/ppcx86e.lisp',
    'src/isel/ppcx86p.lisp',
    'src/isel/ppcx86s.lisp',
    'src/isel/psxgpuvd.lisp',
    'src/isel/rdnaspv.lisp',
    'src/isel/rdnavk.lisp',
    'src/isel/rdpvd.lisp',
    'src/isel/rsxrdna.lisp',
    'src/isel/rsxrdnat.lisp',
    'src/isel/rsxspv.lisp',
    'src/isel/rsxspvshape.lisp',
    'src/isel/rsxspvt.lisp',
    'src/isel/rsxvk.lisp',
    'src/isel/rsxvkpg.lisp',
    'src/isel/rsxvksf.lisp',
    'src/isel/rsxvktx.lisp',
    'src/isel/rsxvkvx.lisp',
    'src/isel/sm86spv.lisp',
    'src/isel/sm86vk.lisp',
    'src/isel/sm89cuda.lisp',
    'src/isel/spua64.lisp',
    'src/isel/spui386.lisp',
    'src/isel/spuspv.lisp',
    'src/isel/spuspvp.lisp',
    'src/isel/spux86.lisp',
    'src/isel/spvcuda.lisp',
    'src/isel/spvdxbc.lisp',
    'src/isel/spvdxil.lisp',
    'src/isel/spvi915.lisp',
    'src/isel/ussespv.lisp',
    'src/isel/ussespvt.lisp',
    'src/isel/ussespvx.lisp',
    'src/isel/vkdx12.lisp',
    'src/isel/vux86.lisp',
    'src/rec/a32x86.lisp',
    'src/rec/a32x86m.lisp',
    'src/rec/a64x86.lisp',
    'src/rec/mipsi386m.lisp',
    'src/rec/n64x86.lisp',
    'src/rec/n64x86m.lisp',
    'src/rec/ppca64m.lisp',
    'src/rec/ppci386m.lisp',
    'src/rec/ps2x86.lisp',
    'src/rec/ps2x86m.lisp',
    'src/rec/spua64.lisp',
    'src/rec/spua64m.lisp',
    'src/rec/spui386.lisp',
    'src/rec/spui386m.lisp',
    'src/rec/spux86.lisp',
})

# Built-in guest/host/pair tokens so checks also catch pairings in small synthetic test trees.
KNOWN_GUEST_TOKENS = frozenset({
    'a32', 'a64', 'adreno', 'agc', 'agx', 'air', 'alpha', 'amd', 'amd29k', 'arc',
    'avm1', 'avm2', 'avr', 'bf', 'bfin', 'bpf', 'c12', 'c16', 'c48', 'c60', 'c6x',
    'cbc', 'cdc12', 'cdc16', 'cdc48', 'cdc60', 'clipper', 'cris', 'crusoe', 'crx', 'csky', 'cuda',
    'cy180', 'cy200', 'dex', 'dx12', 'dxbc', 'dxil', 'epiphany', 'ez80', 'f8',
    'frv', 'gbsm83', 'gcdsp', 'gcn', 'gs', 'gx', 'gxm', 'h8300', 'hexagon', 'hppa',
    'hps', 'i386', 'i432', 'i915', 'ia64', 'ip2k', 'iq2000', 'jvm', 'lm32',
    'loongarch', 'm32r', 'm65', 'm6502', 'm6800', 'm6809', 'm68k', 'malbolge',
    'mali', 'mcs48', 'microblaze', 'mips', 'mn10300', 'msp430', 'mtl',
    'mx', 'n64', 'nds2d', 'nds32', 'ndsgx', 'nios2', 'ns32k', 'nv2a', 'nvmme', 'nvsass', 'or1k',
    'p11', 'pdp11', 'pic', 'pica', 'pm4', 'ppc', 'prop1', 'ps2', 'psxgpu', 'r700', 'rdna',
    'rdp', 'rogue', 'rsx', 'rv64', 'rx', 's2650', 's390', 'saturn', 'score', 'sh',
    'sm86', 'sm89', 'sparc', 'spc700', 'spirv', 'spu', 'spv', 'sq', 'stm8', 'subleq',
    'tile', 'tms9900', 'tpu', 'tricore', 'u1100', 'u1219', 'ucom4', 'univac1',
    'usse', 'uxn', 'v810', 'vax', 'vd', 'videocore', 'vivante', 'vk', 'voodoo', 'vu', 'wasm', 'x86',
    'xstormy16', 'xtensa', 'z80',
})

KNOWN_HOST_TOKENS = frozenset({
    'a32', 'a64', 'adreno', 'agx', 'air', 'alpha', 'c12', 'c16', 'c48', 'c60',
    'cuda', 'dx12', 'dxbc', 'dxil', 'f8', 'hps', 'i386', 'i915', 'jvm', 'm65',
    'm68k', 'mali', 'mips', 'mtl', 'p11', 'ppc', 'rdna', 'rv64', 'sh', 'sm89',
    'spu', 'spv', 'sq', 'uxn', 'vd', 'vk', 'x86',
})

SINGLE_ISA_SUFFIXES = (
    'vec', 'lane', 'lanes', 'flags', 'class', 'forms', 'xl', 'xlf',
)

GENERIC_SOLVER_STEMS = frozenset({
    'aot', 'autopair', 'block', 'branchsel', 'carrysh', 'cellvec', 'd3d8',
    'devirt', 'egcore', 'egraph', 'elfexe', 'elfout', 'emit', 'explore',
    'feg', 'fegcore', 'fexact', 'ffnan', 'flagarith', 'flagfuse', 'flagview',
    'fmodelexact', 'fmodelunsafe', 'fnan', 'fpflags', 'front', 'frontflow',
    'frontmem', 'frontwide', 'fuse', 'fusecore', 'gen', 'glue', 'guest',
    'handles', 'holecore', 'holes', 'host', 'hostisa', 'hosts', 'ir3',
    'ir3forms', 'joincover', 'lanes', 'lcode', 'liveness', 'match', 'mca',
    'mcacore', 'mxgfx', 'opmatch', 'package', 'pair', 'permute', 'place',
    'placesat', 'plancore', 'poly', 'port', 'prove', 'recplans', 'regclass',
    'regcore', 'region', 'regmap', 'rsxgrv', 'rules', 'satcore', 'scoreboard',
    'search', 'seeds', 'slotmodel', 'sm89grv', 'softf', 'space', 'spillsat',
    'split', 'stoke', 'stokecore', 'struct', 'subadd', 'symexec', 'synth',
    'tile', 'vec', 'verify', 'writeplan', 'zeroreg',
})

REC_HOST_FAMILY_RE = re.compile(r'^(?:emit|gen|space|vec)[a-z0-9]+$')

PAIR_NAME_RE = re.compile(
    r'set\s*\(\s*XSPE_(?:PAIR_NAME|ISEL_(?:GUEST_)?FAMILY)_[A-Za-z0-9_]+\s+([A-Za-z0-9_]+)\s*\)',
    re.IGNORECASE,
)
CPU_HOST_NAMES_RE = re.compile(
    r'set\s*\(\s*XSPE_CPU_HOST_NAMES\s+([^)]+)\)',
    re.IGNORECASE,
)


class Failures:
    def __init__(self):
        self.items = []

    def add(self, path, line, text):
        self.items.append((str(path), line, text))

    def __bool__(self):
        return bool(self.items)

    def __len__(self):
        return len(self.items)

    def __iter__(self):
        return (f'{p}:{n}: {t}' if n else f'{p}: {t}' for p, n, t in self.items)


def in_order(paths):
    return sorted(paths, key=lambda p: p.parts)


def collect_isa_tokens(root):
    """Collect guest and host ISA/pair/family/machine tokens from the checkout."""
    guests = set(KNOWN_GUEST_TOKENS)
    hosts = set(KNOWN_HOST_TOKENS)

    isa_dir = root / 'src' / 'isa'
    if isa_dir.is_dir():
        for d in isa_dir.iterdir():
            if not d.is_dir() or d.name == 'sample':
                continue
            name = d.name.lower()
            guests.add(name)
            fc = d / 'files.cmake'
            if fc.is_file():
                txt = fc.read_text(encoding='utf-8', errors='replace')
                for m in PAIR_NAME_RE.finditer(txt):
                    tok = m.group(1).lower()
                    guests.add(tok)
                    if tok in KNOWN_HOST_TOKENS or name in KNOWN_HOST_TOKENS:
                        hosts.add(tok)
            ch = d / 'cpuhost.cmake'
            if ch.is_file():
                hosts.add(name)
                txt = ch.read_text(encoding='utf-8', errors='replace')
                for m in CPU_HOST_NAMES_RE.finditer(txt):
                    for tok in m.group(1).split():
                        tok = tok.strip().lower()
                        if tok:
                            guests.add(tok)
                            hosts.add(tok)

    sys_dir = root / 'src' / 'sys'
    if sys_dir.is_dir():
        for pat in ('*/machine.cmake', '*/*/machine.cmake'):
            for mc in sys_dir.glob(pat):
                guests.add(mc.parent.name.lower())

    guests.discard('grv')
    hosts.discard('grv')
    return sorted(guests, key=len, reverse=True), sorted(hosts, key=len, reverse=True)


def detect_pairing(stem, area, guest_tokens, host_tokens):
    """Return (guest, host) if STEM names a bespoke guest/host pairing file, else None."""
    s = stem.lower()
    if s in GENERIC_SOLVER_STEMS:
        return None
    if s.startswith(('guest-', 'host-', 'grv')):
        return None
    if area == 'rec' and REC_HOST_FAMILY_RE.match(s):
        return None

    single_tokens = set(guest_tokens) | set(host_tokens)
    if s in single_tokens:
        return None
    for tok in single_tokens:
        for suf in SINGLE_ISA_SUFFIXES:
            if s == tok + suf:
                return None

    for g in guest_tokens:
        if not s.startswith(g):
            continue
        rest = s[len(g):]
        if rest.startswith(('-', '_')):
            rest = rest[1:]
        if not rest:
            continue
        for h in host_tokens:
            if rest.startswith(h):
                return g, h

    # Catch separated bespoke names even if the guest prefix is unfamiliar (e.g. foo_vk.lisp).
    for sep in ('_', '-'):
        if sep in s:
            left, right = s.split(sep, 1)
            for h in host_tokens:
                if right == h or right.startswith(h):
                    return left, h

    return None


def _pairing_message(area, guest, host):
    return (
        f'bespoke M x N guest/host pairing file ({guest} -> {host}) in src/{area}/; '
        'xspe avoids 1,000 combination files — put semantics in src/isa/<isa>/, '
        'single-ISA layers in guest-<isa>.lisp / <host>.lisp, generic rules in the '
        'generalized solver (src/isel/, src/rec/), and graphics/audio/input through '
        'abstract core:gfx (+ shared grv RVSDG), core:audio, and lib:hid; any new '
        'pairing requires strong architectural justification'
    )


def check(root, *, legacy_pairing_files=LEGACY_PAIRING_FILES, check_stale=True):
    failures = Failures()
    guest_tokens, host_tokens = collect_isa_tokens(root)

    for area in ('isel', 'rec'):
        area_dir = root / 'src' / area
        if not area_dir.is_dir():
            continue
        for path in in_order(area_dir.rglob('*.lisp')):
            rel = path.relative_to(root).as_posix()
            hit = detect_pairing(path.stem, area, guest_tokens, host_tokens)
            if hit and rel not in legacy_pairing_files:
                guest, host = hit
                failures.add(rel, 0, _pairing_message(area, guest, host))

    if check_stale:
        for rel in sorted(legacy_pairing_files):
            path = root / rel
            if not path.is_file():
                failures.add(rel, 0, 'stale LEGACY_PAIRING_FILES entry (file removed; drop from allowlist)')
            else:
                parts = Path(rel).parts
                area = parts[1] if len(parts) >= 2 else ''
                if not detect_pairing(path.stem, area, guest_tokens, host_tokens):
                    failures.add(
                        rel,
                        0,
                        'stale LEGACY_PAIRING_FILES entry (filename no longer triggers pairing guard; '
                        'drop from allowlist)',
                    )

    return failures


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--root', type=Path, default=ROOT, help="the checkout (default: this script's)")
    ap.add_argument('--no-stale', action='store_true', help='skip stale-allowlist checks (for partial test trees)')
    args = ap.parse_args()
    failures = check(args.root.resolve(), check_stale=not args.no_stale)
    for line in failures:
        print(line)
    if failures:
        print(f'{len(failures)} failures', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
