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
  2. No new non-host-layer files that emit a host family's instructions directly
     outside LEGACY_HOST_EMITTING_FILES (content guard for pairs in all but name).
  3. Monotonic shrinking: every entry in LEGACY_PAIRING_FILES and
     LEGACY_HOST_EMITTING_FILES must still exist and still trigger its guard;
     stale entries fail with a removal prompt.
  4. A CMake list that names a file of src/rec/ which reads one outside it (READ_BEFORE) names that one too, before
     it. src/rec/files.cmake lists the recompiler for the kits; the tests and tools write their own lists, and one
     that lacks the file stops only when somebody builds it, at an undefined function.
"""
import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

LEGACY_PAIRING_FILES = frozenset()

# Non-host-layer files whose filename is not a <guest><host> pair, but whose code
# directly emits one host family's instructions. May only shrink (now empty).
LEGACY_HOST_EMITTING_FILES = frozenset()

# Built-in guest/host/pair tokens so checks also catch pairings in small synthetic test trees.
KNOWN_GUEST_TOKENS = frozenset({
    'a32', 'a64', 'adreno', 'agc', 'agx', 'air', 'alpha', 'amd', 'amd29k', 'arc', 'arm',
    'avm1', 'avm2', 'avr', 'bf', 'bfin', 'bpf', 'c12', 'c16', 'c48', 'c60', 'c6x',
    'cbc', 'cdc12', 'cdc16', 'cdc48', 'cdc60', 'clipper', 'cris', 'crusoe', 'crx', 'csky', 'cuda',
    'cy180', 'cy200', 'dex', 'dx12', 'dxbc', 'dxil', 'epiphany', 'ez80', 'f8',
    'frv', 'gbsm83', 'gcdsp', 'gcn', 'gs', 'gx', 'gxm', 'h8300', 'hexagon', 'hppa',
    'hps', 'i386', 'i432', 'i915', 'ia64', 'ip2k', 'iq2000', 'jvm', 'lm32',
    'loongarch', 'm32r', 'm65', 'm6502', 'm6800', 'm6809', 'm68k', 'malbolge',
    'mali', 'mc6847', 'mcs48', 'microblaze', 'mips', 'mn10300', 'msp430', 'mtl',
    'mw8080', 'mx', 'n64', 'nds2d', 'nds32', 'ndsgx', 'nios2', 'ns32k', 'nv2a', 'nvmme', 'nvsass', 'or1k',
    'p11', 'pdp11', 'pic', 'pica', 'pm4', 'ppc', 'prop1', 'ps2', 'psxgpu', 'r700', 'rdna',
    'rdp', 'risc86', 'rogue', 'rsx', 'rv64', 'rx', 's2650', 's390', 'saturn', 'scanout', 'score', 'sh',
    'sm86', 'sm89', 'sparc', 'spc700', 'spirv', 'spu', 'spv', 'sq', 'stm8', 'subleq',
    'tile', 'tms9900', 'tms9918a', 'tpu', 'tricore', 'u1100', 'u1219', 'ucom4', 'univac1',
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
    'aot', 'autopair', 'block', 'branchsel', 'carrysh', 'cellvec', 'coffout', 'd3d8',
    'devirt', 'egcore', 'egraph', 'elfexe', 'elfout', 'emit', 'explore',
    'feg', 'fegcore', 'fexact', 'ffnan', 'flagarith', 'flagfuse', 'flagview',
    'fmodelexact', 'fmodelunsafe', 'fnan', 'fpflags', 'front', 'frontflow',
    'frontmem', 'frontwide', 'fuse', 'fusecore', 'gen', 'glue', 'guest',
    'handles', 'holecore', 'holes', 'host', 'hostisa', 'hosts', 'ir3',
    'ir3forms', 'joincover', 'lanes', 'lcode', 'liveness', 'machout', 'match', 'mca',
    'mcacore', 'mxgfx', 'opmatch', 'package', 'pair', 'peexe', 'permute', 'place',
    'placesat', 'plancore', 'poly', 'port', 'prove', 'recplans', 'regclass',
    'regcore', 'region', 'regmap', 'rsxgrv', 'rules', 'satcore', 'scoreboard',
    'search', 'seeds', 'slotmodel', 'softf', 'space', 'spillsat',
    'split', 'stoke', 'stokecore', 'struct', 'subadd', 'symexec', 'synth',
    'tile', 'vec', 'verify', 'writeplan', 'zeroreg',
})

REC_HOST_FAMILY_RE = re.compile(r'^(?:emit|gen)[a-z0-9]+$')
# Legacy-named x86 host layers loaded under xspe_rec_family == "x86" (src/rec/files.cmake). Both space.lisp
# and vec.lisp are host-neutral: their host forms are hooks of emitx86.lisp and emita64.lisp.
REC_LEGACY_HOST_LAYERS = frozenset()

# Host-family instruction-form spellings and direct emitter calls (used in code, not comments/strings).
X86_FORM_RE = re.compile(
    r'^(?:isa\.(?:x86|i386)::?)?[a-z][a-z0-9_]*\.(?:'
    r'r/m(?:8|16|32|64)|r(?:8|16|32|64)|m(?:8|16|32|64|128|256|512)?|'
    r'imm(?:8|16|32|64)|rel(?:8|32)|'
    r'[xyz]mm(?:/m(?:32|64|128|256|512))?|k[0-7]?|al|ax|eax|rax|cl|dx|st'
    r')(?:\.(?:r/m(?:8|16|32|64)|r(?:8|16|32|64)|m(?:8|16|32|64|128|256|512)?|'
    r'imm(?:8|16|32|64)|rel(?:8|32)|'
    r'[xyz]mm(?:/m(?:32|64|128|256|512))?|k[0-7]?|al|ax|eax|rax|cl|dx|1|st))*$'
)
A64_FORM_RE = re.compile(
    r'^(?:isa\.a64::?)?(?:'
    r'[a-z][a-z0-9_]*-(?:addsub|log)-(?:imm|shift)-(?:32|64)|'
    r'(?:ldr|str)-(?:32|64|v-(?:bhsd|q))-(?:reg|uimm)|'
    r'(?:ldp|stp)-(?:32|64)-(?:off|pre|post)|'
    r'(?:ubfm|sbfm|bfm|cbz|cbnz|ldaxr|stlxr|lslv|lsrv|asrv)-(?:32|64)|'
    r'fmov-float-gen-[a-z0-9]+'
    r')$'
)
X86_EMIT_CALLS = frozenset({
    'rec-x86', 'rec-x86-byte', 'rec-x86-ctx', 'rec-x86-at', 'rec-x86-mem', 'rec-x86-ctx-imm',
    'rec-form', 'rec-form-exact', 'rec-emit-r', 'rec-emit-m', 'rec-host-case',
    'x86-emit', 'x86-emit-mem', 'i386-emit', 'i386-emit-mem',
})
A64_EMIT_CALLS = frozenset({
    'rec-a64', 'a64w', 'rec-a64-ctx', 'rec-a64-fctx', 'rec-a64-vctx',
    'rec-a64-mem', 'rec-a64-vmem', 'rec-a64-space', 'rec-a64-b', 'rec-a64-bcond',
    'rec-a64-imm64-fixed', 'rec-a64-record-add', 'rec-a64-shift7', 'rec-a64-rev16',
    'a64-branch-if', 'a64-copy-word', 'a64-add-word', 'a64-wide-word',
    'a64-access', 'a64-narrow', 'a64-insert', 'a64-skip', 'a64-emit',
})

PAIR_NAME_RE = re.compile(
    r'set\s*\(\s*XSPE_(?:PAIR_NAME|ISEL_(?:GUEST_)?FAMILY)_[A-Za-z0-9_]+\s+([A-Za-z0-9_]+)\s*\)',
    re.IGNORECASE,
)
CPU_HOST_NAMES_RE = re.compile(
    r'set\s*\(\s*XSPE_CPU_HOST_NAMES\s+([^)]+)\)',
    re.IGNORECASE,
)


# A file of src/rec/ (its stem in a list) and the file it reads, which is not isel's nor an ISA's own list's: whoever
# names the first in a CMake list names the second before it (rule 4).
READ_BEFORE = {
    'emitx86': 'x86/shortwords',
}
CMAKE_CALL_RE = re.compile(r'\b[A-Za-z_]\w*\s*\(([^()]*)\)')


def lists_without(text, stem, before):
    """the lines of CMake TEXT whose call names the file STEM and not BEFORE ahead of it"""
    code = re.sub(r'#[^\n]*', lambda m: ' ' * len(m[0]), text)
    name = re.compile(r'(?:^|(?<=[\s/;"]))' + re.escape(stem) + r'(?:\.lisp)?(?=[\s;")]|$)')
    lines = []
    for call in CMAKE_CALL_RE.finditer(code):
        hit = name.search(call[1])
        if hit and before not in call[1][:hit.start()]:
            lines.append(code.count('\n', 0, call.start(1) + hit.start()) + 1)
    return lines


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


def tokenize_lisp(text):
    """Yield (lineno, token, is_call_head) for Lisp code outside comments and string literals."""
    i, n, line = 0, len(text), 1
    after_lparen = False
    while i < n:
        c = text[i]
        if c == '\n':
            line += 1
            i += 1
        elif c in ' \t\r\f\v':
            i += 1
        elif c == ';':
            while i < n and text[i] != '\n':
                i += 1
        elif c == '"':
            after_lparen = False
            i += 1
            while i < n:
                ch = text[i]
                if ch == '\\':
                    i += 2
                    continue
                if ch == '\n':
                    line += 1
                if ch == '"':
                    i += 1
                    break
                i += 1
        elif c == '#' and i + 1 < n and text[i + 1] == '|':
            depth = 1
            i += 2
            while i < n and depth > 0:
                if text[i] == '\n':
                    line += 1
                    i += 1
                elif text[i] == '#' and i + 1 < n and text[i + 1] == '|':
                    depth += 1
                    i += 2
                elif text[i] == '|' and i + 1 < n and text[i + 1] == '#':
                    depth -= 1
                    i += 2
                else:
                    i += 1
        elif c == '#' and i + 1 < n and text[i + 1] == '\\':
            after_lparen = False
            i += 2
            if i < n:
                if text[i] == '\n':
                    line += 1
                i += 1
                while i < n and text[i].isalnum():
                    i += 1
        elif c == '(':
            after_lparen = True
            i += 1
        elif c == '#' and i + 1 < n and text[i + 1] == '(':
            after_lparen = True
            i += 2
        elif c in ")'`,":
            after_lparen = False
            i += 1
        else:
            start_line = line
            start = i
            while i < n and text[i] not in ' \t\r\n\f\v()";\'`,':
                if text[i] == '\\' and i + 1 < n:
                    i += 2
                else:
                    i += 1
            tok = text[start:i]
            if tok:
                yield start_line, tok, after_lparen
                after_lparen = False


def is_host_layer(stem, area, host_tokens):
    """Return True when STEM in src/AREA/ is a legitimate host layer allowed to emit host code."""
    s = stem.lower()
    if area == 'rec':
        return bool(REC_HOST_FAMILY_RE.match(s)) or s in REC_LEGACY_HOST_LAYERS
    if area == 'isel':
        if s.startswith(('host-', 'grv')):
            return True
        host_set = set(host_tokens)
        if s in host_set:
            return True
        for tok in host_set:
            for suf in SINGLE_ISA_SUFFIXES:
                if s == tok + suf:
                    return True
    return False


def detect_host_emit(text):
    """Scan Lisp TEXT for direct host-family instruction emission -> {family: (count, first_line, first_tok)}."""
    found = {}

    def note(family, lineno, tok):
        cur = found.get(family)
        if cur is None:
            found[family] = [1, lineno, tok]
        else:
            cur[0] += 1

    for lineno, tok, is_head in tokenize_lisp(text):
        tl = tok.lower()
        base = tl.split('::')[-1].split(':')[-1]
        if is_head and base in X86_EMIT_CALLS:
            note('x86', lineno, tok)
        elif is_head and base in A64_EMIT_CALLS:
            note('a64', lineno, tok)
        elif X86_FORM_RE.match(tl):
            note('x86', lineno, tok)
        elif A64_FORM_RE.match(tl):
            note('a64', lineno, tok)

    return {fam: (v[0], v[1], v[2]) for fam, v in found.items()}


def _pairing_message(area, guest, host):
    return (
        f'bespoke M x N guest/host pairing file ({guest} -> {host}) in src/{area}/; '
        'xspe avoids 1,000 combination files — put semantics in src/isa/<isa>/, '
        'single-ISA layers in guest-<isa>.lisp / <host>.lisp, generic rules in the '
        'generalized solver (src/isel/, src/rec/), and graphics/audio/input through '
        'abstract core:gfx (+ shared grv RVSDG), core:audio, and lib:hid; any new '
        'pairing requires strong architectural justification'
    )


def _host_emit_message(area, family, count, first_tok):
    return (
        f'non-host-layer file in src/{area}/ directly emits {family} instructions '
        f'({count} host-emit tokens, first `{first_tok}`); move host-specific emission '
        'into a host layer (src/rec/emit<family>.lisp, src/isel/<host>.lisp, '
        'src/isel/host-<family>.lisp) or add it to LEGACY_HOST_EMITTING_FILES only if '
        'grandfathered'
    )


def check(
    root,
    *,
    legacy_pairing_files=LEGACY_PAIRING_FILES,
    legacy_host_emitting_files=LEGACY_HOST_EMITTING_FILES,
    check_stale=True,
):
    failures = Failures()
    guest_tokens, host_tokens = collect_isa_tokens(root)

    for area in ('isel', 'rec'):
        area_dir = root / 'src' / area
        if not area_dir.is_dir():
            continue
        for path in in_order(area_dir.rglob('*.lisp')):
            rel = path.relative_to(root).as_posix()
            hit = detect_pairing(path.stem, area, guest_tokens, host_tokens)
            if hit:
                if rel not in legacy_pairing_files:
                    guest, host = hit
                    failures.add(rel, 0, _pairing_message(area, guest, host))
                continue
            if rel in legacy_pairing_files or is_host_layer(path.stem, area, host_tokens):
                continue
            emits = detect_host_emit(path.read_text(encoding='utf-8', errors='replace'))
            if emits and rel not in legacy_host_emitting_files:
                for family, (count, lineno, first_tok) in sorted(emits.items()):
                    failures.add(rel, lineno, _host_emit_message(area, family, count, first_tok))

    for area in ('src', 'cmake', 'tests', 'tools'):
        area_dir = root / area
        if not area_dir.is_dir():
            continue
        for path in in_order(p for g in ('*.cmake', 'CMakeLists.txt') for p in area_dir.rglob(g)):
            text = path.read_text(encoding='utf-8', errors='replace')
            for stem, before in sorted(READ_BEFORE.items()):
                for line in lists_without(text, stem, before) if stem in text else ():
                    failures.add(path.relative_to(root).as_posix(), line,
                                 f'the list names {stem} without {before}.lisp before it, which it reads')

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
        for rel in sorted(legacy_host_emitting_files):
            path = root / rel
            if not path.is_file():
                failures.add(
                    rel,
                    0,
                    'stale LEGACY_HOST_EMITTING_FILES entry (file removed; drop from allowlist)',
                )
            else:
                parts = Path(rel).parts
                area = parts[1] if len(parts) >= 2 else ''
                if is_host_layer(path.stem, area, host_tokens) or not detect_host_emit(
                    path.read_text(encoding='utf-8', errors='replace')
                ):
                    failures.add(
                        rel,
                        0,
                        'stale LEGACY_HOST_EMITTING_FILES entry (file no longer emits host instructions '
                        'directly; drop from allowlist)',
                    )

    return failures


def check_allowlists_locked():
    """Refuse re-populating any of the retired LEGACY_* allowlists in this module."""
    failures = Failures()
    for name, entries in (
        ('LEGACY_PAIRING_FILES', LEGACY_PAIRING_FILES),
        ('LEGACY_HOST_EMITTING_FILES', LEGACY_HOST_EMITTING_FILES),
        ('REC_LEGACY_HOST_LAYERS', REC_LEGACY_HOST_LAYERS),
    ):
        for rel in sorted(entries):
            failures.add(
                'tools/ci/check-pairings.py',
                0,
                f'{name} is permanently locked at 0; do not re-populate legacy allowlists (found {rel})',
            )
    return failures


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--root', type=Path, default=ROOT, help="the checkout (default: this script's)")
    ap.add_argument('--no-stale', action='store_true', help='skip stale-allowlist checks (for partial test trees)')
    args = ap.parse_args()
    lines = list(check_allowlists_locked()) + list(check(args.root.resolve(), check_stale=not args.no_stale))
    for line in lines:
        print(line)
    if lines:
        print(f'{len(lines)} failures', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
