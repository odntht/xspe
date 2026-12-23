#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Check the sys/, os/, and dev/ architecture boundary and layout.

Rules enforced across src/sys/, src/os/, and src/dev/:
  1. No new host-backend-named .lisp files outside LEGACY_BACKEND_FILES.
  2. No new CMake conditionals (if/elseif) testing XSPE_GPU or XSPE_HOST outside
     LEGACY_CMAKE_BRANCHES (declarative XSPE_MACHINE_GPUS, comments, and generic
     capability variables such as XSPE_GPU_HAS_RASTER are allowed).
  3. No new hand-rolled *frame-done*/*slice-done* loops or multi-frame *stop* loops
     in src/sys/**/loop.lisp outside LEGACY_FRAME_LOOP_FILES; use
     lib:run-until-frame-end, lib:run-frames and lib:run-slice (src/lib/sched.lisp)
     and declarative hooks (define-hook, src/core/hook.lisp).
  4. Monotonic shrinking: every entry in the legacy allowlists must still exist
     and still trigger the rule that exempted it; stale entries fail with a
     removal prompt.
  5. Directory layout: machines live at 1-level src/sys/<board>/machine.cmake or
     2-level src/sys/<family>/<board>/machine.cmake (family container dirs are
     valid); 3+ level machine nesting, empty skeleton dirs, and unqualified
     duplicate short board names are rejected; src/os/ and each src/os/<os>/
     must carry a non-empty README.md and never contain machine.cmake.
  6. Shared devices layout: src/dev/dev/ holds the baseline :dev package; every
     other device lives at 2-level src/dev/<category>/<chip>/ under an approved
     functional category (DEV_CATEGORIES), carries files.cmake and package.lisp
     declaring (defpackage :dev.<category>.<chip> ...), never contains
     machine.cmake, and obeys the host-backend boundary.
  7. Save states: a device that a machine.cmake names and that keeps globals is in the machine's define-state
     :packages, or in STATE_LEFT_OUT with the reason; a state without it loads with the running game's device.
  8. Machine hooks: a (defun machine-... in a src/sys/**/main.lisp or runmain.lisp is a symbol that run
     exports. One that is not makes a symbol of the machine's own package and run's default stays. A helper
     of the machine's own passes: run does not define the name and the machine's directory calls it.
  9. State names: a variable that define-state or define-run-variables names is one that its file's package sees. A name
     of a used package that does not give it out makes a new symbol, which names nothing: an exception then has no
     effect, and a load takes over what the saving run had there.

No rule names an ISA or API package as host-only: any of them (an AMDGPU, a Voodoo2, SPIR-V, ...) may be a
guest that a machine or device runs, or a host that a pair targets, and the pair or machine picks the direction.
"""
import argparse
import bisect
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

LEGACY_BACKEND_FILES = frozenset()


LEGACY_CMAKE_BRANCHES = frozenset()

LEGACY_FRAME_LOOP_FILES = frozenset()

DEV_CATEGORIES = frozenset({
    'audio',
    'bus',
    'coproc',
    'crypto',
    'gpu',
    'input',
    'io',
    'irq',
    'mem',
    'misc',
    'net',
    'soc',
    'storage',
    'timer',
    'usb',
    'video',
})

DEFPACKAGE_RE = re.compile(r'\(\s*defpackage\s+(?::|\')?([A-Za-z0-9_.*+-]+)', re.IGNORECASE)

BACKEND_STEM_RE = re.compile(
    r'(?:'
    r'(?:vk|dx12|dxil|spirv|spv|mtl|metal|i915|amdgpu|voodoo|adreno|d3dkmt|nvrm|swgrv|grvx64)$'
    r'|^(?:vk|dx12|dxil|spirv|mtl|i915|amdgpu|voodoo|adreno|d3dkmt|nvrm)[_-]'
    r'|^(?:present|show)(?:a8|a8mem|am|i9|sw|swgrv|vd)$'
    r')'
)


CMAKE_IF_START_RE = re.compile(r'(?<![A-Za-z0-9_])(?:if|elseif)\s*\(', re.IGNORECASE)
CMAKE_GPU_HOST_RE = re.compile(r'\b(?:XSPE_GPU|XSPE_HOST)\b')
MACHINE_QUALIFIED_RE = re.compile(
    r'(?<![A-Za-z0-9_])set\s*\(\s*XSPE_MACHINE_QUALIFIED\s+(?:ON|TRUE|1)\s*\)',
    re.IGNORECASE,
)

FRAME_DONE_RE = re.compile(r'(?<![A-Za-z0-9_.*+-])\*(?:frame|slice)-done\*(?![A-Za-z0-9_.*+-])', re.IGNORECASE)
LISP_LOOP_RE = re.compile(r'\(\s*loop(?:\s|$|\()', re.IGNORECASE)
RUN_UNTIL_FRAME_END_RE = re.compile(
    r'(?<![A-Za-z0-9_.*+-])(?:lib:+)?run-(?:until-frame-end|slice)(?![A-Za-z0-9_.*+-])',
    re.IGNORECASE,
)
STOP_WHILE_LOOP_RE = re.compile(
    r'\(\s*loop\s+while\s+\(\s*=\s+\*[A-Za-z0-9_-]*stop\*\s+0\s*\)',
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


def is_backend_lisp_stem(stem):
    return bool(BACKEND_STEM_RE.search(stem.lower()))


def _line_starts(text):
    starts = [0]
    for i, ch in enumerate(text):
        if ch == '\n':
            starts.append(i + 1)
    return starts


def _line_of(starts, offset):
    return bisect.bisect_right(starts, offset)


def strip_lisp_comments_and_strings(text):
    """Replace Lisp comments, strings, and character literals with spaces, preserving newlines."""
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
                nxt = text[i + 1]
                out.append(' ')
                out.append('\n' if nxt == '\n' else ' ')
                i += 2
            elif ch == '"':
                in_string = False
                out.append(' ')
                i += 1
            else:
                out.append('\n' if ch == '\n' else ' ')
                i += 1
        else:
            if ch == '#' and i + 1 < n and text[i + 1] == '|':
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



def find_handrolled_frame_loop(text):
    """Return line_no of the first (loop ...) if text hand-rolls a *frame-done* loop without run-until-frame-end."""
    stripped = strip_lisp_comments_and_strings(text)
    if RUN_UNTIL_FRAME_END_RE.search(stripped):
        return 0
    if not FRAME_DONE_RE.search(stripped):
        return 0
    m = LISP_LOOP_RE.search(stripped)
    if not m:
        return 0
    starts = _line_starts(stripped)
    return _line_of(starts, m.start())


def find_handrolled_multi_frame_loop(text):
    """Return line_no of the first (loop while (= *...stop* 0) ...) hand-rolling lib:run-frames."""
    stripped = strip_lisp_comments_and_strings(text)
    m = STOP_WHILE_LOOP_RE.search(stripped)
    if not m:
        return 0
    starts = _line_starts(stripped)
    return _line_of(starts, m.start())


def strip_cmake_comments(text):
    """Replace CMake # and #[[...]] comments outside double-quoted strings with spaces, preserving newlines."""
    out = []
    i = 0
    n = len(text)
    in_string = False
    while i < n:
        ch = text[i]
        if in_string:
            if ch == '\\' and i + 1 < n:
                nxt = text[i + 1]
                out.append(ch)
                out.append(nxt)
                i += 2
            else:
                if ch == '"':
                    in_string = False
                out.append(ch)
                i += 1
        else:
            if ch == '"':
                in_string = True
                out.append(ch)
                i += 1
            elif ch == '#':
                m = re.match(r'#\[(=*)\[', text[i:])
                if m:
                    close = ']' + m.group(1) + ']'
                    end = text.find(close, i + len(m.group(0)))
                    end = n if end < 0 else end + len(close)
                    while i < end:
                        out.append('\n' if text[i] == '\n' else ' ')
                        i += 1
                else:
                    while i < n and text[i] != '\n':
                        out.append(' ')
                        i += 1
            else:
                out.append(ch)
                i += 1
    return ''.join(out)


def find_cmake_gpu_host_branches(text):
    """Return [(line_no, var_name), ...] for if/elseif conditionals testing XSPE_GPU or XSPE_HOST."""
    stripped = strip_cmake_comments(text)
    starts = _line_starts(stripped)
    hits = []
    n = len(stripped)
    for m in CMAKE_IF_START_RE.finditer(stripped):
        i = m.end()
        depth = 1
        in_string = False
        while i < n and depth > 0:
            ch = stripped[i]
            if in_string:
                if ch == '\\' and i + 1 < n:
                    i += 2
                    continue
                if ch == '"':
                    in_string = False
            else:
                if ch == '"':
                    in_string = True
                elif ch == '(':
                    depth += 1
                elif ch == ')':
                    depth -= 1
            i += 1
        cond_start = m.end()
        cond_end = i - 1 if depth == 0 else n
        cond = stripped[cond_start:cond_end]
        for vm in CMAKE_GPU_HOST_RE.finditer(cond):
            hits.append((_line_of(starts, cond_start + vm.start()), vm.group(0)))
    return hits


# Devices with globals that a machine's save state leaves out: (machine, device) -> why. The list may only shrink: an
# entry whose device is in the state now, or keeps no global, fails as stale. "to repair" marks state that is lost.
_BLK = 'no state: the --commit option and whether it named a disk'
_NX = 'to repair: state, lost in a build without the services (with them machine-state-check refuses every state)'
_PCI = 'to repair: the messages waiting for the CPU (*pci-msg-n* and its three arrays)'
_KBC = 'to repair: *kbc-keys-seen*, the keys held; the other two are tables'
STATE_LEFT_OUT = {
    ('ctr', 'bus.i2c'): 'no state: the power chip of another machine (parts.lisp)',
    ('ctr', 'storage.blk'): _BLK,
    ('nx', 'bus.i2c'): _NX,
    ('nx', 'gpu.nvgpu'): _NX,
    ('nx', 'soc.tegra'): _NX,
    ('nx', 'storage.blk'): _BLK,
    ('ounce', 'gpu.nvgpu'): _NX,
    ('q35', 'audio.sb16'): 'no state: tables; the card is a struct in the machine',
    ('q35', 'bus.pci'): _PCI,
    ('q35', 'input.ps2'): _KBC,
    ('q35', 'storage.blk'): _BLK,
    ('s390', 'storage.blk'): _BLK,
    ('xpsh266', 'bus.pci'): _PCI,
    ('xpsh266', 'input.ps2'): _KBC,
    ('xpsh266', 'storage.blk'): _BLK,
}
_DEVICE_RE = re.compile(r'(?<![\w/])dev/([a-z0-9_]+)/([a-z0-9_]+)(?![\w/])')
_GLOBAL_RE = re.compile(r'^\s*\((?:defparameter|defvar|defglobal)\s+\*', re.M | re.I)
_STATE_RE = re.compile(r'\(define-state\s[^()]*:packages\s*\(([^()]*)\)', re.I)


def _check_state_devices(root, failures, left_out, check_stale):
    """Rule 7. A machine with no define-state (none, or a form of its own) is not checked."""
    used = set()
    for rel in discover_machines(root):
        mdir = root / 'src' / 'sys' / rel
        states = [
            m.group(1).lower()
            for f in sorted(mdir.glob('*.lisp'))
            for m in _STATE_RE.finditer(strip_lisp_comments_and_strings(f.read_text(encoding='utf-8', errors='replace')))
        ]
        if not states:
            continue
        cmake = strip_cmake_comments((mdir / 'machine.cmake').read_text(encoding='utf-8', errors='replace'))
        saved = set(' '.join(states).split())
        for cat, chip in sorted(set(_DEVICE_RE.findall(cmake))):
            files = sorted((root / 'src' / 'dev' / cat / chip).glob('*.lisp'))
            keeps = any(
                _GLOBAL_RE.search(strip_lisp_comments_and_strings(f.read_text(encoding='utf-8', errors='replace')))
                for f in files
            )
            if not keeps or f':dev.{cat}.{chip}' in saved:
                continue
            if (rel, f'{cat}.{chip}') in left_out:
                used.add((rel, f'{cat}.{chip}'))
                continue
            failures.add(
                f'src/sys/{rel}/machine.cmake',
                0,
                f'the device dev/{cat}/{chip} keeps globals and the machine\'s define-state does not name '
                f':dev.{cat}.{chip}: a save state would load without it',
            )
    for key in sorted(set(left_out) - used) if check_stale else ():
        failures.add(f'src/sys/{key[0]}/machine.cmake', 0, f'stale STATE_LEFT_OUT entry for {key[1]}; drop it')


_VAR_DEF_RE = re.compile(r'^\s*\((in-package|def[a-z-]*)\s+\(?([^\s()]+)', re.M | re.I)
_STATE_NAMES_RE = re.compile(r'\((?:define-state|define-run-variables)(?=[\s)])', re.I)


def _form_end(text, start):
    """The offset past the form that opens at START; TEXT has no comments and no strings."""
    depth = 0
    for i in range(start, len(text)):
        depth += (text[i] == '(') - (text[i] == ')')
        if depth == 0:
            return i + 1
    return len(text)


def _check_state_names(root, failures):
    """Rule 9. A variable that a macro defines is not found by its text: a name that another file of the package has, or
    another place of this one, or that another file calls by the package, is taken for one."""
    src = root / 'src'
    raw = {p: p.read_text(encoding='utf-8', errors='replace').lower() for p in sorted(src.rglob('*.lisp'))}
    homes, uses, exports, files = {}, {}, {}, {}
    for path, text in raw.items():
        if '(defpackage' in text:
            clean = strip_lisp_comments_and_strings(text)
            for m in re.finditer(r'\(defpackage\s+#?:?([^\s()]+)', clean):
                form = clean[m.start():_form_end(clean, m.start())]
                uses[m.group(1)] = [u.lstrip('#:') for f in re.findall(r'\(:use\s([^()]*)\)', form) for u in f.split()]
                exports[m.group(1)] = {n for f in re.findall(r'\(:export\s([^()]*)\)', form) for n in re.findall(r'#?:([^\s()]+)', f)}
        package = ''
        for m in _VAR_DEF_RE.finditer(text):
            if m.group(1) == 'in-package':
                package = m.group(2).lstrip('#:')
                files.setdefault(package, set()).add(path)
            elif m.group(2).startswith('*'):
                homes.setdefault(m.group(2), set()).add(package)
    for path, text in raw.items():
        if '(define-state' not in text and '(define-run-variables' not in text:
            continue
        clean = strip_lisp_comments_and_strings(text)
        starts = _line_starts(clean)
        for m in _STATE_NAMES_RE.finditer(clean):
            form = clean[m.start():_form_end(clean, m.start())]
            package = ([p for p in re.findall(r'\(in-package\s+#?:?([^\s()]+)', clean[:m.start()])] or [''])[-1]
            for n in re.finditer(r'(?<![^\s()])(?:([^\s():*]+)::?)?(\*[^\s():]+\*)(?=[\s()])', form):
                qualifier, name = n.group(1), n.group(2)
                if not (qualifier or package):
                    continue
                where = homes.get(name, set())
                seen = {qualifier} if qualifier else {package} | {u for u in uses.get(package, ()) if name in exports.get(u, ())}
                if where & seen:
                    continue
                mine = files.get(qualifier or package, set())
                full = f'{qualifier or package}::{name}'
                if any(name in raw[p] for p in mine if p != path) or any(full in raw[p] for p in raw if p != path) or (path in mine and name in clean[:m.start()] + clean[m.start() + len(form):]):
                    continue
                failures.add(
                    path.relative_to(root).as_posix(),
                    _line_of(starts, m.start() + n.start(2)),
                    f'{name} here is a name of {qualifier or package} that no variable has'
                    + (f' ({", ".join(sorted(where))} defines one, and does not give it out)' if where else '')
                    + ': a save state would treat the variable as if it were not named',
                )


_HOOK_RE = re.compile(r'^\s*\(defun\s+(machine-[^\s()]+)', re.M | re.I)


def _check_machine_hooks(root, failures):
    """Rule 8. A tree with no src/run/package.lisp is not checked."""
    package = root / 'src' / 'run' / 'package.lisp'
    if not package.is_file():
        return

    def code(path):
        return strip_lisp_comments_and_strings(path.read_text(encoding='utf-8', errors='replace')).lower()

    exported = set(re.findall(r'#:(machine-[^\s()]+)', code(package)))
    of_run = {name for f in package.parent.glob('*.lisp') for name in _HOOK_RE.findall(code(f))}
    sys_dir = root / 'src' / 'sys'
    for path in sorted([*sys_dir.rglob('main.lisp'), *sys_dir.rglob('runmain.lisp')]):
        text = code(path)
        for m in _HOOK_RE.finditer(text):
            name = m.group(1)
            if name in exported:
                continue
            call = re.compile(r"(?:(?<!defun )\(|#')" + re.escape(name) + r'(?=[\s()])')
            if name not in of_run and any(call.search(code(f)) for f in sorted(path.parent.glob('*.lisp'))):
                continue
            failures.add(
                path.relative_to(root).as_posix(),
                _line_of(_line_starts(text), m.start(1)),
                f'{name} is not a symbol that run exports (src/run/package.lisp): this defines one of the '
                f"machine's own package, and run calls its own",
            )


def discover_machines(root):
    """Return sorted relative machine paths ('board' or 'family/board') under src/sys/."""
    sys_dir = root / 'src' / 'sys'
    if not sys_dir.is_dir():
        return []
    found = []
    for pat in ('*/machine.cmake', '*/*/machine.cmake'):
        for p in sys_dir.glob(pat):
            found.append(p.parent.relative_to(sys_dir).as_posix())
    return sorted(found)


def _dir_has_code(path):
    if (path / 'machine.cmake').is_file() or (path / 'files.cmake').is_file():
        return True
    return any(path.rglob('*.lisp'))


def _is_qualified_machine(cmake_path):
    text = strip_cmake_comments(cmake_path.read_text(encoding='utf-8', errors='replace'))
    return bool(MACHINE_QUALIFIED_RE.search(text))


def _check_layout(root, failures):
    sys_dir = root / 'src' / 'sys'
    l1_machines = set()
    l2_machines = {}
    family_dirs = set()
    board_owners = {}

    for mc in in_order(sys_dir.rglob('machine.cmake')):
        rel_parts = mc.parent.relative_to(sys_dir).parts
        rel_file = mc.relative_to(root).as_posix()
        if len(rel_parts) == 0:
            failures.add(
                rel_file,
                0,
                'machine.cmake directly in src/sys/; place in src/sys/<machine>/ or '
                'src/sys/<family>/<board>/',
            )
        elif len(rel_parts) == 1:
            board = rel_parts[0]
            l1_machines.add(board)
            board_owners.setdefault(board, []).append(board)
        elif len(rel_parts) == 2:
            family, board = rel_parts
            mrel = f'{family}/{board}'
            l2_machines[mrel] = mc
            family_dirs.add(family)
            board_owners.setdefault(board, []).append(mrel)
        else:
            failures.add(
                rel_file,
                0,
                'machine.cmake nested 3+ levels under src/sys/; use src/sys/<machine>/ '
                'or src/sys/<family>/<board>/',
            )

    for family in sorted(family_dirs & l1_machines):
        for mrel in sorted(l2_machines):
            if mrel.startswith(f'{family}/'):
                failures.add(
                    f'src/sys/{mrel}/machine.cmake',
                    0,
                    f'machine.cmake nested inside 1-level machine src/sys/{family}/',
                )

    for board, owners in sorted(board_owners.items()):
        if len(owners) <= 1:
            continue
        unqualified = [o for o in owners if not _is_qualified_machine(sys_dir / o / 'machine.cmake')]
        if not unqualified:
            continue
        report = unqualified if len(unqualified) < len(owners) else owners[1:]
        for owner in report:
            others = ', '.join(f'src/sys/{o}' for o in owners if o != owner)
            failures.add(
                f'src/sys/{owner}/machine.cmake',
                0,
                f'duplicate short board name {board!r} (also in {others}); rename board or '
                'declare set(XSPE_MACHINE_QUALIFIED ON) in each to require <family>/<board>',
            )

    for d in in_order(p for p in sys_dir.iterdir() if p.is_dir()):
        if d.name in l1_machines:
            continue
        if d.name in family_dirs:
            for sub in in_order(p for p in d.iterdir() if p.is_dir()):
                sub_rel = f'{d.name}/{sub.name}'
                if sub_rel in l2_machines or _dir_has_code(sub):
                    continue
                failures.add(
                    f'src/sys/{sub_rel}',
                    0,
                    f'empty or skeleton directory under family src/sys/{d.name}/ '
                    '(no machine.cmake, files.cmake, or .lisp files)',
                )
            continue
        if not _dir_has_code(d):
            failures.add(
                f'src/sys/{d.name}',
                0,
                'empty or skeleton directory under src/sys/ (no machine.cmake, '
                'files.cmake, or 2-level machines)',
            )


def _check_area_boundary(
    root,
    area_dir,
    area_label,
    failures,
    *,
    legacy_backend_files,
    legacy_cmake_branches,
    legacy_frame_loop_files,
    check_frame_loop,
):
    for path in in_order(area_dir.rglob('*.lisp')):
        rel = path.relative_to(root).as_posix()
        if is_backend_lisp_stem(path.stem) and rel not in legacy_backend_files:
            failures.add(
                rel,
                0,
                f'host-backend-named .lisp file under {area_label}/; place host lowering in '
                'src/isel/ or src/present/',
            )
        text = None
        if check_frame_loop and path.name == 'loop.lisp' and rel not in legacy_frame_loop_files:
            if text is None:
                text = path.read_text(encoding='utf-8', errors='replace')
            loop_line = find_handrolled_frame_loop(text)
            if loop_line:
                failures.add(
                    rel,
                    loop_line,
                    'hand-rolls a *frame-done* loop in src/sys/; use lib:run-until-frame-end '
                    '(src/lib/sched.lisp)',
                )
            mf_line = find_handrolled_multi_frame_loop(text)
            if mf_line:
                failures.add(
                    rel,
                    mf_line,
                    'hand-rolls a multi-frame *stop* loop in src/sys/; use lib:run-frames '
                    '(src/lib/sched.lisp)',
                )

    for path in in_order(area_dir.rglob('*.cmake')):
        rel = path.relative_to(root).as_posix()
        if rel not in legacy_cmake_branches:
            text = path.read_text(encoding='utf-8', errors='replace')
            hits = find_cmake_gpu_host_branches(text)
            if hits:
                line, var = hits[0]
                failures.add(
                    rel,
                    line,
                    f'branches on {var} inside {area_label}/; declare capabilities instead '
                    'of host backend conditionals',
                )


def _check_os_dir(root, failures):
    os_dir = root / 'src' / 'os'
    if not os_dir.is_dir():
        return
    top_readme = os_dir / 'README.md'
    if not top_readme.is_file() or not top_readme.read_text(encoding='utf-8', errors='replace').strip():
        failures.add('src/os/README.md', 0, 'missing or empty README.md documenting the src/os/ OS/HLE contract')
    for mc in in_order(os_dir.rglob('machine.cmake')):
        failures.add(
            mc.relative_to(root).as_posix(),
            0,
            'machine.cmake is not allowed under src/os/; hardware boards belong in src/sys/',
        )
    for d in in_order(p for p in os_dir.iterdir() if p.is_dir()):
        readme = d / 'README.md'
        if not readme.is_file() or not readme.read_text(encoding='utf-8', errors='replace').strip():
            failures.add(
                f'src/os/{d.name}/README.md',
                0,
                f'missing or empty README.md for OS/HLE layer src/os/{d.name}/',
            )
    _check_area_boundary(
        root,
        os_dir,
        'src/os',
        failures,
        legacy_backend_files=frozenset(),
        legacy_cmake_branches=frozenset(),
        legacy_frame_loop_files=frozenset(),
        check_frame_loop=False,
    )


def _check_dev_pkg(root, chip_dir, want_pkg, failures):
    rel = chip_dir.relative_to(root).as_posix()
    if not (chip_dir / 'files.cmake').is_file():
        failures.add(f'{rel}/files.cmake', 0, f'missing files.cmake in {rel}/')
    pkg_file = chip_dir / 'package.lisp'
    if not pkg_file.is_file():
        failures.add(f'{rel}/package.lisp', 0, f'missing package.lisp in {rel}/')
        return
    stripped = strip_lisp_comments_and_strings(pkg_file.read_text(encoding='utf-8', errors='replace'))
    pkgs = [m.group(1).lower() for m in DEFPACKAGE_RE.finditer(stripped)]
    if want_pkg not in pkgs:
        got = ', '.join(pkgs) if pkgs else 'none'
        failures.add(
            f'{rel}/package.lisp',
            0,
            f'expected (defpackage :{want_pkg} ...) matching 2-level layout (found: {got})',
        )


def _check_dev_dir(root, failures):
    dev_dir = root / 'src' / 'dev'
    if not dev_dir.is_dir():
        return
    for mc in in_order(dev_dir.rglob('machine.cmake')):
        failures.add(
            mc.relative_to(root).as_posix(),
            0,
            'machine.cmake is not allowed under src/dev/; hardware boards belong in src/sys/',
        )
    for d in in_order(p for p in dev_dir.iterdir() if p.is_dir()):
        if d.name == 'dev':
            _check_dev_pkg(root, d, 'dev', failures)
            continue
        if d.name not in DEV_CATEGORIES:
            cats = ', '.join(sorted(DEV_CATEGORIES))
            failures.add(
                f'src/dev/{d.name}',
                0,
                f'uncategorised or unknown src/dev/ directory {d.name!r}; place chips in '
                f'src/dev/<category>/<chip>/ (approved categories: {cats})',
            )
            continue
        chips = [p for p in in_order(d.iterdir()) if p.is_dir()]
        if not chips:
            failures.add(
                f'src/dev/{d.name}',
                0,
                f'empty category directory src/dev/{d.name}/ (no chip subdirectories)',
            )
            continue
        for fc in in_order(d.glob('*.cmake')):
            failures.add(
                fc.relative_to(root).as_posix(),
                0,
                f'CMake file directly in category directory src/dev/{d.name}/; place inside '
                f'src/dev/{d.name}/<chip>/',
            )
        for lp in in_order(d.glob('*.lisp')):
            failures.add(
                lp.relative_to(root).as_posix(),
                0,
                f'Lisp file directly in category directory src/dev/{d.name}/; place inside '
                f'src/dev/{d.name}/<chip>/',
            )
        for chip in chips:
            _check_dev_pkg(root, chip, f'dev.{d.name}.{chip.name}', failures)
            for nested in in_order(chip.rglob('files.cmake')):
                if nested.parent != chip:
                    failures.add(
                        nested.relative_to(root).as_posix(),
                        0,
                        'files.cmake nested 3+ levels under src/dev/; keep chips at '
                        'src/dev/<category>/<chip>/',
                    )
    _check_area_boundary(
        root,
        dev_dir,
        'src/dev',
        failures,
        legacy_backend_files=frozenset(),
        legacy_cmake_branches=frozenset(),
        legacy_frame_loop_files=frozenset(),
        check_frame_loop=False,
    )


def check(
    root,
    *,
    legacy_backend_files=LEGACY_BACKEND_FILES,
    legacy_cmake_branches=LEGACY_CMAKE_BRANCHES,
    legacy_frame_loop_files=LEGACY_FRAME_LOOP_FILES,
    check_stale=True,
    state_left_out=STATE_LEFT_OUT,
):
    failures = Failures()
    sys_dir = root / 'src' / 'sys'
    if not sys_dir.is_dir():
        failures.add('src/sys', 0, 'directory does not exist')
        return failures

    _check_layout(root, failures)
    _check_area_boundary(
        root,
        sys_dir,
        'src/sys',
        failures,
        legacy_backend_files=legacy_backend_files,
        legacy_cmake_branches=legacy_cmake_branches,
        legacy_frame_loop_files=legacy_frame_loop_files,
        check_frame_loop=True,
    )
    _check_os_dir(root, failures)
    _check_dev_dir(root, failures)
    _check_state_devices(root, failures, state_left_out, check_stale)
    _check_machine_hooks(root, failures)
    _check_state_names(root, failures)

    if check_stale:
        for rel in sorted(legacy_backend_files):
            path = root / rel
            if not path.is_file():
                failures.add(rel, 0, 'stale LEGACY_BACKEND_FILES entry (file removed; drop from allowlist)')
            elif not is_backend_lisp_stem(path.stem):
                failures.add(rel, 0, 'stale LEGACY_BACKEND_FILES entry (filename no longer triggers guard; drop from allowlist)')

        for rel in sorted(legacy_cmake_branches):
            path = root / rel
            if not path.is_file():
                failures.add(rel, 0, 'stale LEGACY_CMAKE_BRANCHES entry (file removed; drop from allowlist)')
            else:
                text = path.read_text(encoding='utf-8', errors='replace')
                if not find_cmake_gpu_host_branches(text):
                    failures.add(rel, 0, 'stale LEGACY_CMAKE_BRANCHES entry (no XSPE_GPU/XSPE_HOST branch remains; drop from allowlist)')

        for rel in sorted(legacy_frame_loop_files):
            path = root / rel
            if not path.is_file():
                failures.add(rel, 0, 'stale LEGACY_FRAME_LOOP_FILES entry (file removed; drop from allowlist)')
            else:
                text = path.read_text(encoding='utf-8', errors='replace')
                if not find_handrolled_frame_loop(text):
                    failures.add(rel, 0, 'stale LEGACY_FRAME_LOOP_FILES entry (uses run-until-frame-end or no longer hand-rolls *frame-done* loop; drop from allowlist)')

    return failures


def check_allowlists_locked():
    """Refuse re-populating any of the retired LEGACY_* allowlists in this module."""
    failures = Failures()
    for name, entries in (
        ('LEGACY_BACKEND_FILES', LEGACY_BACKEND_FILES),
        ('LEGACY_CMAKE_BRANCHES', LEGACY_CMAKE_BRANCHES),
        ('LEGACY_FRAME_LOOP_FILES', LEGACY_FRAME_LOOP_FILES),
    ):
        for rel in sorted(entries):
            failures.add(
                'tools/ci/check-sys.py',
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
