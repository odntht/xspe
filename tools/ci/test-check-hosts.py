#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Unit tests for tools/ci/check-hosts.py (test ci_check_hosts)."""

import importlib.util
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location('check_hosts', HERE / 'check-hosts.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)

LAYER = '''(in-package :core)
;; (defhost-body host-in-a-comment () 0)
(defhost-bodies ("HOST-GPU") :signed -1 :unsigned 0)
(defhost-body present:host-clock () *clock*)
'''
GPU_C = 'int CTIL_N(host_gpu_open)(int (*f)(void))\n{\n\treturn f();\n}\n'
UNIX_C = '''/* uint64_t CTIL_N(host_clock)(void) { } */
uint64_t CTIL_N(host_clock)(void);
uint64_t CTIL_N(host_clock_real)(void)
{
	return CTIL_N(host_clock)() + 1;
}
'''
ROW = {'src/hostisa/x.lisp': {'not': ('gpu',)}}
BESIDE = {'src/hostisa/x.lisp': {'beside': ('unix',), 'off': 'LISP'}}
TREE = {'src/hostisa/x.lisp': LAYER, 'tools/ctil/resolute/gpu/gpu.c': GPU_C, 'tools/ctil/resolute/unix/unix.c': UNIX_C}


def said(files, replaces):
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        for rel, text in {**TREE, **files}.items():
            (root / rel).parent.mkdir(parents=True, exist_ok=True)
            (root / rel).write_text(text, encoding='utf-8')
        return checker.check(root, replaces)


def main():
    both = 'uint64_t CTIL_N(host_clock)(void)\n{\n\treturn 0;\n}\n'
    off = '#ifndef LISP\n' + '#if X\n' + both + '#endif\n#endif\n'
    guarded = '#ifndef CTIL_HOST_BODY_HOST_CLOCK\nuint64_t CTIL_N(host_clock)(void)\n{\n\treturn 0;\n}\n#endif\n'
    wrong_guard = '#ifndef CTIL_HOST_BODY_HOST_OTHER\nuint64_t CTIL_N(host_clock)(void)\n{\n\treturn 0;\n}\n#endif\n'
    if_layer = LAYER + '(defhost-if "HOST-FLAG" () 0)\n'
    flag_c = 'int CTIL_N(host_flag)(void)\n{\n\treturn 0;\n}\n'
    cases = (
        # name, files changed, rows, what each line said must have
        ('clean: declared, called or in a comment is no definition', {}, ROW, ()),
        ('clean: guarded standalone fallback matching CTIL_HOST_BODY_<NAME>',
         {'tools/ctil/resolute/unix/unix.c': UNIX_C + guarded}, ROW, ()),
        ('wrong guard name still refused',
         {'tools/ctil/resolute/unix/unix.c': UNIX_C + wrong_guard}, ROW,
         ('unix/unix.c:8: host_clock is answered by src/hostisa/x.lisp',)),
        ('defhost-if and unguarded C refused',
         {'src/hostisa/x.lisp': if_layer, 'tools/ctil/resolute/unix/unix.c': UNIX_C + flag_c}, ROW,
         ('unix/unix.c:7: host_flag is answered by src/hostisa/x.lisp',)),
        ('a body by name and C', {'tools/ctil/resolute/unix/unix.c': UNIX_C + both}, ROW,
         ('unix/unix.c:7: host_clock is answered by src/hostisa/x.lisp',)),
        ('a body by the rule and C', {'tools/ctil/resolute/dos/dos.c': GPU_C}, ROW, ('dos/dos.c:1: host_gpu_open',)),
        ('the replaced resolute is not beside it', {}, {'src/hostisa/x.lisp': {'not': ()}}, ('gpu/gpu.c:1: host_gpu_open',)),
        ('another system has the function in C', {'tools/ctil/resolute/dos/dos.c': both}, BESIDE, ()),
        ('its own has it too', {'tools/ctil/resolute/unix/unix.c': UNIX_C + both}, BESIDE, ('unix/unix.c:7: host_clock',)),
        ('left out by the macro', {'tools/ctil/resolute/unix/unix.c': UNIX_C + off}, BESIDE, ()),
        ('left in by the macro', {'tools/ctil/resolute/unix/unix.c': UNIX_C + off.replace('ifndef', 'ifdef')}, BESIDE,
         ('unix/unix.c:9: host_clock',)),
        ('the other side of an #else', {'tools/ctil/resolute/unix/unix.c': UNIX_C + '#ifdef LISP\n#if X\n#endif\n#else\n'
                                        + both + '#endif\n'}, BESIDE, ()),
        ('a layer with no row', {}, {}, ('src/hostisa/x.lisp: a host layer with no row',)),
        ('a row with no layer', {}, {**ROW, 'src/hostisa/y.lisp': {'not': ()}}, ('names src/hostisa/y.lisp',)),
        ('a row with no resolute', {}, {'src/hostisa/x.lisp': {'not': ('gpu', 'gone')}}, ('no tools/ctil/resolute/gone',)),
    )
    fails = 0
    for name, files, rows, wanted in cases:
        got = said(files, rows)
        if len(got) != len(wanted) or not all(w in g for w, g in zip(wanted, got)):
            print(f'FAIL: {name}: wanted {wanted}, got {got}', file=sys.stderr)
            fails += 1
    print(f'test-check-hosts: {len(cases) - fails}/{len(cases)} passed')
    return 1 if fails else 0


if __name__ == '__main__':
    sys.exit(main())
