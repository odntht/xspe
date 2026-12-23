#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""check-hosts.py - a host function has one implementation in a kit: a layer's Lisp body or a resolute's C, not both.

A host layer answers a DEFHOST in Lisp (DEFHOST-BODY, DEFHOST-IF and DEFHOST-BODIES, src/hostisa/body.lisp). ctil then makes no call
of the C function of that name, so a C one that is left in the same kit is dead, and the two can differ with nobody told.
This check reads every such form under src/ and every definition CTIL_N(host_...) under tools/ctil/resolute/, and
refuses a C function that a layer answers in a kit that has both. LAYERS has a row for each layer, which says what else
its kit has (cmake/kit.cmake, cmake/lv2plat.cmake):
  not     the resolutes that it takes the place of: any other can be beside it
  beside  or the resolutes that are beside it: no other is
  off     the macro that its kit defines, which leaves functions out of those resolutes (#ifdef, #ifndef)

A C function in #ifndef CTIL_HOST_BODY_<its name> is left out where a layer answers it (ctil --emit-host-h), and is refused by
no row.

A layer with no row fails, and so does a row with no layer or with a resolute that is not there.

Usage: check-hosts.py [--root DIR]
"""

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RESOLUTES = 'tools/ctil/resolute'

LAYERS = {
    'src/hostisa/netbody.lisp': {'not': ()},
    'src/hostisa/gpu/none.lisp': {'not': ('vulkan', 'metal')},
    'src/hostisa/gpu/vkbody.lisp': {'not': ('metal', 'dx12')},
    'src/hostisa/gpu/dx12body.lisp': {'not': ('vulkan', 'metal')},
    'src/hostisa/platform/unixbody.lisp': {'not': ('win32', 'dos', 'lv2')},
    'src/hostisa/platform/winbody.lisp': {'not': ('unix', 'dos', 'lv2')},
    'src/hostisa/platform/dosbody.lisp': {'not': ('unix', 'win32', 'lv2')},
    'src/hostisa/platform/lv2body.lisp': {'not': ('unix', 'win32', 'dos', 'screen')},
    'src/os/lv2/host.lisp': {'beside': ('lv2', 'common', 'hid', 'screen', 'window'), 'off': 'CTIL_LV2_LISP_HOST'},
}

FORMS_FILE = 'src/hostisa/body.lisp'  # defines the forms: no layer
C_FILES = ('.c', '.h', '.m', '.inc')
ONE = re.compile(r'\(defhost-body\s+(?:[^\s():]+::?)?([^\s()]+)', re.I)
ONE_IF = re.compile(r'\(defhost-if\s+"([^"]+)"', re.I)
RULE = re.compile(r'\(defhost-bodies\s+\(([^()]*)\)', re.I)
C_FUNCTION = re.compile(r'CTIL_N\((host_\w+)\)\s*\(')
IFNDEF_BODY = re.compile(r'^\s*#\s*ifndef\s+CTIL_HOST_BODY_(HOST_\w+)\b')
ENDIF_LINE = re.compile(r'^\s*#\s*endif\b')
IF_LINE = re.compile(r'^\s*#\s*if(?:def|ndef)?\b')


def lisp_code(text):
    """TEXT without its comments; a string stays"""
    return re.sub(r'("(?:\\.|[^"\\])*")|;[^\n]*|#\|.*?\|#', lambda m: m.group(1) or ' ', text, flags=re.S)


def c_code(text):
    """TEXT without its comments, its lines kept"""
    return re.sub(r'/\*.*?\*/|//[^\n]*', lambda m: '\n' * m.group().count('\n'), text, flags=re.S)


def c_name(name):
    """the C name of the host function NAME, or of a start of one, without the prefix (docs/ctil.md, "The C prefix")"""
    return name.lower().replace('-', '_')


def layers(root):
    """{file: (names, starts of names)} of the layers under src/, as C names"""
    out = {}
    for path in sorted((root / 'src').rglob('*.lisp')):
        text = path.read_text(encoding='utf-8', errors='replace')
        rel = path.relative_to(root).as_posix()
        if '(defhost-' not in text.lower() or rel == FORMS_FILE:
            continue
        code = lisp_code(text)
        names = {c_name(n) for n in ONE.findall(code)} | {c_name(n) for n in ONE_IF.findall(code)}
        starts = {c_name(p) for r in RULE.findall(code) for p in re.findall(r'"([^"]+)"', r)}
        if names or starts:
            out[rel] = (names, starts)
    return out


def guarded_host_bodies(code):
    """{line_1based: set of lower-case host_* names guarded by #ifndef CTIL_HOST_BODY_<NAME>}"""
    out = {}
    stack = []
    for lineno, line in enumerate(code.splitlines(), 1):
        m = IFNDEF_BODY.match(line)
        if m:
            stack.append(m.group(1).lower())
        elif IF_LINE.match(line):
            stack.append(None)
        elif ENDIF_LINE.match(line) and stack:
            stack.pop()
        active = {g for g in stack if g}
        if active:
            out[lineno] = active
    return out


def without(code, macro):
    """CODE as a compiler that has MACRO defined sees it, its lines kept: of an #ifdef or #ifndef of MACRO alone, one side"""
    out, stack = [], []  # of each #if that is open: None for another one, else whether the side is left out
    for line in code.split('\n'):
        m = re.match(r'\s*#\s*(ifdef|ifndef|if|else|elif|endif)\b\s*(\w*)', line)
        if m and m[1] in ('ifdef', 'ifndef', 'if'):
            stack.append((m[1] == 'ifndef') if m[1] != 'if' and m[2] == macro else None)
        elif m and m[1] == 'else' and stack and stack[-1] is not None:
            stack[-1] = not stack[-1]
        elif m and m[1] == 'endif' and stack:
            stack.pop()
        out.append('' if any(stack) else line)
    return '\n'.join(out)


def definitions(root, macro=None):
    """[(resolute, file:line, name)] of the unguarded host functions defined in C, in a kit that defines MACRO"""
    out = []
    base = root / RESOLUTES
    for path in sorted(p for p in base.rglob('*') if p.suffix in C_FILES):
        code = c_code(path.read_text(encoding='utf-8', errors='replace'))
        if macro:
            code = without(code, macro)
        guarded = guarded_host_bodies(code)
        for m in C_FUNCTION.finditer(code):
            i, depth = m.end(), 1
            while depth and i < len(code):
                depth += {'(': 1, ')': -1}.get(code[i], 0)
                i += 1
            if code[i:].lstrip().startswith('{'):
                line = code.count('\n', 0, m.start()) + 1
                name = m.group(1)
                if name in guarded.get(line, ()):
                    continue
                rel = path.relative_to(base)
                out.append((rel.parts[0], f'{RESOLUTES}/{rel.as_posix()}:{line}', name))
    return out


def check(root, rows):
    """what is wrong, a line each"""
    found, bad = layers(root), []
    for rel in sorted(set(rows) - set(found)):
        bad.append(f'check-hosts.py: LAYERS names {rel}, which has no DEFHOST-BODY, DEFHOST-IF or DEFHOST-BODIES')
    for rel, (names, starts) in found.items():
        if rel not in rows:
            bad.append(f'{rel}: a host layer with no row in LAYERS (tools/ci/check-hosts.py): what else does its kit have?')
            continue
        row = rows[rel]
        for r in (*row.get('not', ()), *row.get('beside', ())):
            if not (root / RESOLUTES / r).is_dir():
                bad.append(f'check-hosts.py: the row of {rel} names {r}, and there is no {RESOLUTES}/{r}')
        for resolute, where, name in definitions(root, row.get('off')):
            both = resolute in row['beside'] if 'beside' in row else resolute not in row['not']
            if both and (name in names or name.startswith(tuple(starts))):
                bad.append(f'{where}: {name} is answered by {rel} too: remove the C function or the body')
    return bad


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--root', type=Path, default=ROOT, help='the source tree (default: this one)')
    root = ap.parse_args().root.resolve()
    bad = check(root, LAYERS)
    for line in bad:
        print(line, file=sys.stderr)
    if not bad:
        print(f'check-hosts: {len(LAYERS)} layer(s), no host function with a body and a C function in one kit')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main())
