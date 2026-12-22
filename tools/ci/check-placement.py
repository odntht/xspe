#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Fast (<0.5 s) static placement gate for xspe (tools/ci/check-placement.py).

Enforces architectural placement before running slow ctest suites:
  1. Architecture-neutral src/core/: composes with tools/ci/check-arch-boundary.py
     and rejects architecture/vendor tokens in src/core/**/*.lisp code outside the
     declarative catalog files (abi, gfx, gpustate, gpuslot, passplan).
  2. Thin-only host-isel ceiling: src/isel/{tile,x86,x86vec,a64,a64vec,dxil}.lisp
     must never exceed their line ceilings (tree mode) or grow net lines (diff mode),
     and src/isel/ net delta across a PR diff must be <= 0. The new files of DERIVED_FILES
     may add lines, which count for no other file; each entry says what they are derived from.
  3. Arch-free defun placement (--base <ref> diff mode): flags newly added defuns in
     src/isel/*.lisp whose body names no ISA, host, tile, or selector IR symbol
     (pure bit/float/algebra/AST helpers belong in src/core/, with src/isel/ only
     wiring them).
  4. Shared rec offset ownership: only src/rec/emit.lisp may define rec-gpr-off,
     rec-fpr-off, rec-pc-off, or rec-npc-off; guest glue files supply layout through
     the rec context instead.

Usage:
    python3 tools/ci/check-placement.py [--root DIR]
    python3 tools/ci/check-placement.py --base origin/main [--root DIR]
"""
import argparse
import importlib.util
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def _load_arch_boundary():
    path = Path(__file__).resolve().parent / 'check-arch-boundary.py'
    spec = importlib.util.spec_from_file_location('check_arch_boundary', str(path))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


CAB = _load_arch_boundary()

# Thin host/tiler files that must only shrink (never grow).
THIN_ONLY_CEILINGS = {
    'src/isel/tile.lisp': 4973,
    'src/isel/x86.lisp': 1533,
    'src/isel/x86vec.lisp': 1037,
    'src/isel/a64.lisp': 1131,
    'src/isel/a64vec.lisp': 1922,
    'src/isel/dxil.lisp': 337,
}

# New files of src/isel/ that may add lines, each with one sentence that says what they are derived from (never tables
# typed in). A file goes on this list only when the maintainer has said yes to it; the day of that yes stands in the
# entry. Its lines, added or removed, count for no other file of src/isel/; it needs no file yet. Code moved into a listed
# file pays for as many new lines in the file it left: no count of lines tells that from a derived file, so the reader of
# such a PR has to look for it.
DERIVED_FILES = {
    'src/isel/grvrsx.lisp': "Its instructions are grvrules.lisp's proved plans, its words the encodings of src/isa/rsx "
                            '(agreed 2026-12-22).',
    'src/isel/rsxfp.lisp': 'Its tiles are read from the DEFINSNs of src/isa/rsx (agreed 2026-12-22).',
}

# Declarative ABI / GPU profile / slot / domain catalogs in src/core/ that legitimately name
# architecture or backend keywords in data declarations (never in algorithmic helpers).
CORE_CATALOG_FILES = frozenset({
    'src/core/abi.lisp',
    'src/core/gfx/gfx.lisp',
    'src/core/gfx/gpustate.lisp',
    'src/core/gpuslot.lisp',
    'src/core/passplan.lisp',
})

ARCH_TOKENS_RE = re.compile(
    r'(?<![A-Za-z0-9_\-])('
    r'x86-64|amd64|aarch64|arm64|armv7|rdna|adreno|maxwell|hopper|ada|'
    r'sm53|sm86|sm89|rsx|spu|ppu|vr4300|r3000a|r5900|m68k|m68000|'
    r'pica200|usse|gcn|nvsass|spirv|dxil|dx12|vulkan|metal'
    r')(?![A-Za-z0-9_\-])',
    re.IGNORECASE,
)

DEFUN_RE = re.compile(
    r'\(\s*defun\s+([A-Za-z0-9_.*+\-%<>=/!?$&^~]+)',
    re.IGNORECASE,
)

# Shared rec offset functions owned exclusively by src/rec/emit.lisp.
REC_SHARED_OFFSET_OWNER = 'src/rec/emit.lisp'
REC_SHARED_OFFSET_RE = re.compile(
    r'\(\s*(?:defun|defmacro)\s+(rec-(?:gpr|fpr|pc|npc)-off)(?![A-Za-z0-9_\-])',
    re.IGNORECASE,
)

# Symbols/keywords that indicate a defun genuinely operates on ISA/host/tile/selector IR
# rather than being an arch-free bit/float/algebra/AST helper belonging in src/core/.
SELECTOR_IR_RE = re.compile(
    r'(?<![A-Za-z0-9_\-:])('
    r'isa\.[a-z0-9\-]+::?|'
    r':(?:reg|rf|slot|fpr|flag|gpr|gpr-then|gpr-seq|op|leaf|static|call|call-arg|call-result|'
    r'store|sstore|trap|branch|jump-reg|keep|i64|i32|v128|effect|proved|refuted|unsupported|'
    r'unknown|none|cc|cfout1|ofout1|smem|wmem|mem|fixed|tied|imm|rkind|okinds|params|tiles|'
    r'search-tiles|narrow-tiles|trap-tiles|projections|operand|memory|fenv|host|guest|'
    r'x86|a64|i386|ppc|spu|rv64|mips|m68k|spv|gcn|rdna|adreno|dxil|sm53|sm89)|'
    r'\*(?:isel-host|tile-source|tile-cost|plan-cost|prove-isa|prove-host|assume|field-widths|'
    r'uwidth-leaf|uwidth-memo|const-range-memo|pure-fns|write-contract|trap-guests|trap-place|'
    r'guest-trap-place|sx-[a-z0-9\-]+|static-[a-z0-9\-]+|simp-[a-z0-9\-]+|perm-[a-z0-9\-]+|'
    r'port-cover-memo|synth-cache|eg-[a-z0-9\-]+|p2-[a-z0-9\-]+|search-[a-z0-9\-]+|'
    r'guest-effects-[a-z0-9\-]+|verify-[a-z0-9\-]+|memo-limit|mentions-memo|host-trapped|'
    r'grv-[a-z0-9\-]+|grx-[a-z0-9\-]+|stoke-[a-z0-9\-]+|hole-[a-z0-9\-]+)\*|'
    r'(?:host|tile|cover|unify|plan|prove|blast|aig|sat|bv|verify|guest|insn|symexec|sx|'
    r'egraph|eg|feg|stoke|hole|grv|perm|uwidth|const-range|static|simp|match|op-match|'
    r'fexact|fp-mode|target|write-order|write-kind|canon|search|worker|effort|state-access|'
    r'state-width|state-reads|state-fields|state-function|field-position|register-field|'
    r'gpr-file|join-view|operand-file|file-kind|dead-fields|contract|seed|x86|a64|i386|'
    r'ppc|spu|rv64|mips|m68k|spv|gcn|rdna|adreno|rsxfp|grx|dxil|sm53|vd|mx|vu|r3k|r5900|a32)[a-z0-9\-]*|'
    r'find-(?:insn|isa|regs|control|exceptions|predicate|call|tile|specifier)|'
    r'define-(?:isel-host|host-tiles|auto-pair|pair-plans)|'
    r'with-isel-host|definsn|vmap|vlanes|vlanes-le|mem-read|mem-write|wmem-read|wmem-write|'
    r'smem-read|smem-write|mentions-p'
    r')(?![A-Za-z0-9_\-])',
    re.IGNORECASE,
)


def _extract_balanced_form(code: str, open_idx: int) -> str:
    depth = 0
    n = len(code)
    for i in range(open_idx, n):
        ch = code[i]
        if ch == '(':
            depth += 1
        elif ch == ')':
            depth -= 1
            if depth == 0:
                return code[open_idx:i + 1]
    return code[open_idx:]


FAST_LISP_STRIP_RE = re.compile(r'"(?:\\.|[^"\\])*"|;[^\n]*|#\\.', re.DOTALL)


def strip_lisp(text: str) -> str:
    """Fast regex-backed Lisp comment/string/char stripper preserving newlines (exact nested #| |# fallback)."""
    if '#|' in text:
        return CAB.strip_lisp_comments_and_strings(text)
    return FAST_LISP_STRIP_RE.sub(lambda m: '\n' * m.group(0).count('\n'), text)


def parse_defuns(text: str) -> dict[str, tuple[int, str]]:
    """Return {lower_name: (1-based line, stripped_form_body)} for every top/nested defun in TEXT."""
    code = strip_lisp(text)
    out: dict[str, tuple[int, str]] = {}
    for m in DEFUN_RE.finditer(code):
        name = m.group(1).lower()
        line = code.count('\n', 0, m.start()) + 1
        form = _extract_balanced_form(code, m.start())
        out[name] = (line, form)
    return out


def is_arch_free_defun(form: str) -> bool:
    """True when a stripped (defun NAME ARGS BODY...) form names no ISA/host/tile/selector-IR symbol."""
    # Drop the '(defun NAME' header so the function name itself does not mask an arch-free body.
    m = DEFUN_RE.match(form)
    body = form[m.end():] if m else form
    return SELECTOR_IR_RE.search(body) is None


def check_core_text(rel: str, text: str) -> list[str]:
    """Check one src/core/*.lisp file for isa.<x> packages (always) and arch tokens (outside catalogs)."""
    errors: list[str] = []
    code = strip_lisp(text)
    for m in CAB.PACKAGE_RE.finditer(code):
        if m.group(1).lower() == 'isa':
            ln = code.count('\n', 0, m.start()) + 1
            errors.append(
                f'{rel}:{ln}: src/core/ names package isa.{m.group(2).lower()}; '
                'core must stay architecture-neutral'
            )
    if rel not in CORE_CATALOG_FILES:
        for m in ARCH_TOKENS_RE.finditer(code):
            ln = code.count('\n', 0, m.start()) + 1
            errors.append(
                f'{rel}:{ln}: src/core/ names architecture token "{m.group(0)}"; '
                'keep src/core/ architecture-neutral'
            )
    return errors


def check_rec_offsets_text(rel: str, text: str) -> list[str]:
    """Reject redefinitions of shared rec-*-off functions in src/rec/*.lisp outside emit.lisp."""
    if rel == REC_SHARED_OFFSET_OWNER:
        return []
    errors: list[str] = []
    code = strip_lisp(text)
    for m in REC_SHARED_OFFSET_RE.finditer(code):
        ln = code.count('\n', 0, m.start()) + 1
        errors.append(
            f'{rel}:{ln}: redefines shared {m.group(1).lower()} outside {REC_SHARED_OFFSET_OWNER}; '
            'set layout through the rec context instead'
        )
    return errors


def check_derived_files() -> list[str]:
    """DERIVED_FILES itself: Lisp files of src/isel/ with no ceiling, each with its sentence (the file may still be missing)."""
    errors: list[str] = []
    for rel, why in sorted(DERIVED_FILES.items()):
        if not (rel.startswith('src/isel/') and rel.endswith('.lisp')):
            errors.append(f'DERIVED_FILES: {rel} is no Lisp file of src/isel/')
        elif rel in THIN_ONLY_CEILINGS:
            errors.append(f'DERIVED_FILES: {rel} has a line ceiling, and may only shrink')
        elif len((why or '').split()) < 4 or not why.rstrip().endswith('.'):
            errors.append(f'DERIVED_FILES: {rel} has no sentence that says what its lines are derived from')
    return errors


def check_tree(root: Path) -> list[str]:
    """Static whole-tree checks (<0.2 s): src/core neutrality, rec offset ownership, thin-only ceilings."""
    errors = check_derived_files()
    core_dir = root / 'src/core'
    if core_dir.is_dir():
        for path in sorted(core_dir.rglob('*.lisp'), key=lambda p: p.parts):
            rel = path.relative_to(root).as_posix()
            errors.extend(check_core_text(rel, path.read_text(encoding='utf-8', errors='replace')))

    rec_dir = root / 'src/rec'
    if rec_dir.is_dir():
        for path in sorted(rec_dir.glob('*.lisp'), key=lambda p: p.parts):
            rel = path.relative_to(root).as_posix()
            errors.extend(check_rec_offsets_text(rel, path.read_text(encoding='utf-8', errors='replace')))

    for rel, ceiling in sorted(THIN_ONLY_CEILINGS.items()):
        p = root / rel
        if p.is_file():
            nlines = len(p.read_text(encoding='utf-8', errors='replace').splitlines())
            if nlines > ceiling:
                errors.append(
                    f'{rel}:1: thin-only file has {nlines} lines (ceiling {ceiling}); '
                    'lift shared logic into src/core/ or a new host-neutral file'
                )
    return errors


def _parse_diff_stats(diff_text: str):
    """Parse unified diff -> (stats, added_defuns, deleted_defuns, renames, core_added_lines)."""
    stats: dict[str, list[int]] = {}
    added_defuns: dict[str, set[str]] = {}
    deleted_defuns: set[str] = set()
    renames: list[tuple[str, str]] = []
    core_touched: set[str] = set()
    rec_touched: set[str] = set()
    cur_file = ''
    rename_from = ''

    for line in diff_text.splitlines():
        if line.startswith('diff --git '):
            m = re.match(r'^diff --git a/(.+?) b/(.+)$', line)
            cur_file = m.group(2) if m else ''
            rename_from = ''
            if cur_file:
                stats.setdefault(cur_file, [0, 0])
                if cur_file.startswith('src/core/') and cur_file.endswith('.lisp'):
                    core_touched.add(cur_file)
                if cur_file.startswith('src/rec/') and cur_file.endswith('.lisp') and '/' not in cur_file[len('src/rec/'):]:
                    rec_touched.add(cur_file)
            continue
        if line.startswith('rename from '):
            rename_from = line[len('rename from '):].strip()
            continue
        if line.startswith('rename to '):
            rename_to = line[len('rename to '):].strip()
            if rename_from:
                renames.append((rename_from, rename_to))
            continue
        if not cur_file or line.startswith(('+++ ', '--- ', '@@ ')):
            continue
        if line.startswith('+'):
            stats[cur_file][0] += 1
            if cur_file.startswith('src/isel/') and cur_file.endswith('.lisp'):
                code = line[1:].split(';', 1)[0]
                for m in DEFUN_RE.finditer(code):
                    added_defuns.setdefault(cur_file, set()).add(m.group(1).lower())
        elif line.startswith('-'):
            stats[cur_file][1] += 1
            if cur_file.startswith('src/isel/') and cur_file.endswith('.lisp'):
                code = line[1:].split(';', 1)[0]
                for m in DEFUN_RE.finditer(code):
                    deleted_defuns.add(m.group(1).lower())
    return stats, added_defuns, deleted_defuns, renames, core_touched, rec_touched


def check_diff(root: Path, diff_text: str, file_reader=None) -> list[str]:
    """PR diff placement checks: src/core tokens, rec offset ownership, thin-only lock, src/isel net <= 0, arch-free defuns."""
    if file_reader is None:
        def file_reader(rel: str) -> str:
            p = root / rel
            return p.read_text(encoding='utf-8', errors='replace') if p.is_file() else ''

    errors = check_derived_files()
    stats, added_defuns, deleted_defuns, renames, core_touched, rec_touched = _parse_diff_stats(diff_text)

    for src, dst in renames:
        if src.startswith('src/isel/') and not dst.startswith('src/isel/'):
            errors.append(
                f'{dst}:0: relocation from {src} out of src/isel/ is not a retirement; '
                'separate guest semantics, host presentation, and machine wiring instead'
            )

    for rel in sorted(core_touched):
        text = file_reader(rel)
        if text:
            errors.extend(check_core_text(rel, text))

    for rel in sorted(rec_touched):
        text = file_reader(rel)
        if text:
            errors.extend(check_rec_offsets_text(rel, text))

    counted = [v for p, v in stats.items() if p.startswith('src/isel/') and p not in DERIVED_FILES]
    isel_add = sum(v[0] for v in counted)
    isel_del = sum(v[1] for v in counted)
    isel_net = isel_add - isel_del
    if isel_net > 0:
        apart = ''.join(f', {p} not counted' for p in sorted(stats) if p in DERIVED_FILES)
        errors.append(
            f'src/isel/: net growth +{isel_net} (+{isel_add}/-{isel_del}{apart}); '
            'keep src/isel/ net <= 0 by lifting shared logic into src/core/'
        )

    for rel, (add, dele) in sorted(stats.items()):
        if rel in THIN_ONLY_CEILINGS and add > dele:
            errors.append(
                f'{rel}:1: thin-only file grew by +{add - dele} (+{add}/-{dele}); '
                'lift shared helpers into src/core/ or a new host-neutral file'
            )

    # Phee's arch-free defun detector on newly added defuns in src/isel/*.lisp
    for rel, names in sorted(added_defuns.items()):
        if rel == 'src/isel/package.lisp':
            continue
        text = file_reader(rel)
        if not text:
            continue
        parsed = parse_defuns(text)
        for name in sorted(names):
            if name in deleted_defuns:
                continue  # moved/edited existing defun
            hit = parsed.get(name)
            if hit is None:
                continue
            ln, form = hit
            if is_arch_free_defun(form):
                errors.append(
                    f'{rel}:{ln}: newly added defun {name} names no ISA, host, tile, or selector IR symbol; '
                    'lift pure arch-free helpers into src/core/ (bits.lisp, float.lisp, rules.lisp, analysis.lisp, cost.lisp)'
                )
    return errors


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--root', type=Path, default=ROOT, help='repository root (default: this checkout)')
    ap.add_argument('--base', default='', help='git base ref for PR diff checks (e.g. origin/main)')
    args = ap.parse_args(argv)
    root = args.root.resolve()

    if args.base:
        diff_text = subprocess.check_output(
            ['git', '-C', str(root), 'diff', f'{args.base}...HEAD'],
            text=True,
        )
        wt_diff = subprocess.check_output(['git', '-C', str(root), 'diff', args.base], text=True)
        errors = check_diff(root, wt_diff if wt_diff != diff_text else diff_text)
    else:
        errors = check_tree(root)

    if errors:
        for e in errors:
            print(e)
        return 1
    print('OK: placement checks passed')
    return 0


if __name__ == '__main__':
    sys.exit(main())
