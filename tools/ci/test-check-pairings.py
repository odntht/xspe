#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""tools/ci/check-pairings.py on the real repo and synthetic trees (test ci_check_pairings)."""
import importlib.util
import os
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True  # the source tree stays as it is
CI_DIR = Path(__file__).resolve().parent
REPO_ROOT = CI_DIR.parents[1]
CHECK_PATH = CI_DIR / 'check-pairings.py'
spec = importlib.util.spec_from_file_location('check_pairings', str(CHECK_PATH))
check_pairings = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_pairings)

CLEAN_TREE = {
    'src/isel/egraph.lisp': '(in-package :isel)\n',
    'src/isel/autopair.lisp': '(in-package :isel)\n',
    'src/isel/grv.lisp': '(in-package :isel)\n',
    'src/isel/grvi915.lisp': '(in-package :isel)\n',
    'src/isel/grvrdna.lisp': '(in-package :isel)\n',
    'src/isel/grvx64.lisp': '(in-package :isel)\n',
    'src/isel/rsxgrv.lisp': '(in-package :isel)\n',
    'src/isel/grvnv.lisp': '(in-package :isel)\n',
    'src/isel/ip2k.lisp': '(in-package :isel)\n',
    'src/isel/x86.lisp': '(in-package :isel)\n',
    'src/isel/x86vec.lisp': '(in-package :isel)\n',
    'src/isel/x86lane.lisp': '(in-package :isel)\n',
    'src/isel/guest-a32.lisp': '(in-package :isel)\n',
    'src/isel/host-x86.lisp': '(in-package :isel)\n',
    'src/rec/emit.lisp': '(in-package :rec)\n',
    'src/rec/emitx86.lisp': '(in-package :rec)\n',
    'src/rec/gena64.lisp': '(in-package :rec)\n',
    'src/rec/mips.lisp': '(in-package :rec)\n',
}


def write_tree(root, files):
    for rel, content in files.items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content, encoding='utf-8')


def run_cli(root, *extra):
    done = subprocess.run(
        [sys.executable, '-B', str(CHECK_PATH), '--root', str(root), *extra],
        capture_output=True,
        text=True,
        timeout=30,
    )
    return done.returncode, [l for l in done.stdout.splitlines() if l.strip()]


def expect_case(name, files, want_substr, *, allow=(), allow_host=(), cli_no_stale=False):
    with tempfile.TemporaryDirectory() as d:
        root = Path(d)
        write_tree(root, CLEAN_TREE)
        write_tree(root, files)
        if cli_no_stale:
            rc, lines = run_cli(root, '--no-stale')
        else:
            failures = check_pairings.check(
                root,
                legacy_pairing_files=frozenset(allow),
                legacy_host_emitting_files=frozenset(allow_host),
            )
            lines = list(failures)
            rc = 1 if failures else 0
    if not want_substr:
        if rc != 0 or lines:
            return f'FAIL {name}: expected pass, got rc={rc} lines={lines}'
        return ''
    if rc == 0 or not any(want_substr in line for line in lines):
        return f'FAIL {name}: expected failure containing {want_substr!r}, got rc={rc} lines={lines}'
    return ''


def main():
    bad = []

    # 1. Real repository passes with current LEGACY_PAIRING_FILES
    rc, lines = run_cli(REPO_ROOT)
    if rc != 0 or lines:
        bad.append(f'FAIL real repo: expected pass, got rc={rc} lines={lines}')

    cases = [
        expect_case('clean synthetic tree (API)', {}, ''),
        expect_case('clean synthetic tree (CLI --no-stale)', {}, '', cli_no_stale=True),
        expect_case(
            'new single-ISA and generic solver files pass',
            {
                'src/isa/newcpu/files.cmake': 'list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/sample.lisp)\n',
                'src/isel/newcpu.lisp': '(in-package :isel)\n',
                'src/isel/guest-newcpu.lisp': '(in-package :isel)\n',
                'src/isel/host-newcpu.lisp': '(in-package :isel)\n',
                'src/isel/grvnewgpu.lisp': '(in-package :isel)\n',
                'src/rec/newcpu.lisp': '(in-package :rec)\n',
                'src/rec/emitnewcpu.lisp': '(in-package :rec)\n',
            },
            '',
        ),
        expect_case(
            'new bespoke guest-host pairing in src/isel fails with justification',
            {'src/isel/rv64x86.lisp': '(in-package :isel)\n'},
            'strong architectural justification',
            cli_no_stale=True,
        ),
        expect_case(
            'new bespoke gpu-host pairing in src/isel fails',
            {'src/isel/sm86dx12.lisp': '(in-package :isel)\n'},
            'bespoke M x N guest/host pairing file (sm86 -> dx12)',
        ),
        expect_case(
            'new separator-named pairing in src/isel fails',
            {'src/isel/newgpu_vk.lisp': '(in-package :isel)\n'},
            'bespoke M x N guest/host pairing file (newgpu -> vk)',
        ),
        expect_case(
            'new dynamic ISA pairing in src/isel fails',
            {
                'src/isa/myisa/files.cmake': 'set(XSPE_PAIR_NAME_myisa myi)\n',
                'src/isel/myia64.lisp': '(in-package :isel)\n',
            },
            'bespoke M x N guest/host pairing file (myi -> a64)',
        ),
        expect_case(
            'new bespoke pairing in src/rec fails',
            {'src/rec/rv64x86m.lisp': '(in-package :rec)\n'},
            'bespoke M x N guest/host pairing file (rv64 -> x86)',
        ),
        expect_case(
            'grandfathered pairing passes when present',
            {'src/isel/rv64x86.lisp': '(in-package :isel)\n'},
            '',
            allow=('src/isel/rv64x86.lisp',),
        ),
        expect_case(
            'stale allowlist entry (removed file) fails',
            {},
            'stale LEGACY_PAIRING_FILES entry (file removed; drop from allowlist)',
            allow=('src/isel/removedvk.lisp',),
        ),
        expect_case(
            'stale allowlist entry (non-pairing file) fails',
            {'src/isel/notapair.lisp': '(in-package :isel)\n'},
            'stale LEGACY_PAIRING_FILES entry (filename no longer triggers pairing guard',
            allow=('src/isel/notapair.lisp',),
        ),
        expect_case(
            'new guest file in src/rec emitting x86 form fails with file, family, and line',
            {
                'src/rec/newguest.lisp': (
                    '(in-package :rec)\n'
                    '(defun f ()\n'
                    '  (rec-x86 (rec-form mov.r64.imm64) 0 0 0 0))\n'
                ),
            },
            'src/rec/newguest.lisp:3: non-host-layer file in src/rec/ directly emits x86 instructions',
        ),
        expect_case(
            'new guest file in src/rec with bare x86 form symbol fails',
            {
                'src/rec/newguest.lisp': '(in-package :rec)\n(defparameter *op* \'cmp.r/m32.imm32)\n',
            },
            'src/rec/newguest.lisp:2: non-host-layer file in src/rec/ directly emits x86 instructions',
        ),
        expect_case(
            'new guest file in src/rec with rec-host-case fails',
            {
                'src/rec/newguest.lisp': (
                    '(in-package :rec)\n'
                    '(defun f () (rec-host-case :x86-64 ((rec-x86 (rec-form jne.rel32) 0 0 0 0)) :i386 (nil)))\n'
                ),
            },
            'src/rec/newguest.lisp:2: non-host-layer file in src/rec/ directly emits x86 instructions',
        ),
        expect_case(
            'new guest file in src/rec emitting a64 instruction fails',
            {
                'src/rec/newguest.lisp': '(in-package :rec)\n(defun f () (rec-a64 (a64w add-addsub-imm-64 :rd 0)))\n',
            },
            'src/rec/newguest.lisp:2: non-host-layer file in src/rec/ directly emits a64 instructions',
        ),
        expect_case(
            'new non-host file in src/isel with x86 form fails',
            {
                'src/isel/guest-foo.lisp': '(in-package :isel)\n(defparameter *op* \'isa.x86::lea.r64.m)\n',
            },
            'src/isel/guest-foo.lisp:2: non-host-layer file in src/isel/ directly emits x86 instructions',
        ),
        expect_case(
            'host layers emitting x86 and a64 forms pass',
            {
                'src/rec/emitx86.lisp': '(in-package :rec)\n(rec-x86 (rec-form mov.r64.imm64) 0 0 0 0)\n',
                'src/rec/emita64.lisp': '(in-package :rec)\n(rec-a64 (a64w add-addsub-imm-64 :rd 0))\n',
                'src/isel/x86.lisp': '(in-package :isel)\n(defparameter *op* \'mov.r64.imm64)\n',
                'src/isel/host-x86.lisp': '(in-package :isel)\n(defparameter *op* \'cmp.r/m32.imm32)\n',
                'src/isel/grvx64.lisp': '(in-package :isel)\n(defparameter *op* \'vsubps.ymm.ymm.ymm/m256)\n',
            },
            '',
        ),
        expect_case(
            'host-neutral vec.lisp emitting x86 forms fails',
            {
                'src/rec/vec.lisp': '(in-package :rec)\n(rec-x86 (rec-form vmovdqu.xmm.xmm/m128) 0 0 0 0)\n',
            },
            'src/rec/vec.lisp:2: non-host-layer file in src/rec/ directly emits x86 instructions',
        ),
        expect_case(
            'retired per-host vec<arch> file emitting a64 forms fails',
            {
                'src/rec/veca64.lisp': '(in-package :rec)\n(rec-a64 (a64w add-addsub-imm-64 :rd 0))\n',
            },
            'src/rec/veca64.lisp:2: non-host-layer file in src/rec/ directly emits a64 instructions',
        ),
        expect_case(
            'retired per-host aot<arch> file emitting x86 forms fails',
            {
                'src/rec/aotx86.lisp': '(in-package :rec)\n(rec-x86 (rec-form jne.rel32) 0 0 0 0)\n',
            },
            'src/rec/aotx86.lisp:2: non-host-layer file in src/rec/ directly emits x86 instructions',
        ),
        expect_case(
            'allowlisted host-emitting file passes',
            {
                'src/rec/legacyguest.lisp': '(in-package :rec)\n(rec-x86 (rec-form mov.r64.imm64) 0 0 0 0)\n',
            },
            '',
            allow_host=('src/rec/legacyguest.lisp',),
        ),
        expect_case(
            'stale host-emitting allowlist entry (removed file) fails',
            {},
            'stale LEGACY_HOST_EMITTING_FILES entry (file removed; drop from allowlist)',
            allow_host=('src/rec/gone.lisp',),
        ),
        expect_case(
            'stale host-emitting allowlist entry (cleaned file) fails',
            {'src/rec/cleaned.lisp': '(in-package :rec)\n(defun f () 42)\n'},
            'stale LEGACY_HOST_EMITTING_FILES entry (file no longer emits host instructions directly',
            allow_host=('src/rec/cleaned.lisp',),
        ),
        expect_case(
            'forms in line comments, block comments, and docstrings do not count',
            {
                'src/rec/clean.lisp': (
                    ';; emits mov.r64.imm64 via (rec-x86 (rec-form jne.rel32)) and (a64w add-addsub-imm-64)\n'
                    '(in-package :rec)\n'
                    '#| (rec-host-case :x86-64 ((rec-x86 (rec-form cmp.r/m32.imm32)))) |#\n'
                    '(defun helper (c)\n'
                    '  "Docstring mentioning mov.r64.imm64, (rec-x86 ...), and (rec-a64 (a64w ldr-64-uimm))."\n'
                    '  (declare (ignore c))\n'
                    '  #\\; #\\" 0)\n'
                ),
            },
            '',
        ),
    ]

    bad.extend(c for c in cases if c)

    # Hard-lock: all three retired module-level allowlists must stay empty and reject re-population.
    # rule 4: a list of the recompiler's files without the one its x86 layer reads
    lists = {
        'src/rec/files.cmake': 'list(APPEND L ${D}/emit${family}.lisp)\n',
        'tests/rec/good.cmake': '# emitx86 alone in a comment\nforeach(f hosts emit ../isa/x86/shortwords emitx86 vec)\n'
                                'set(rec_emitx86 ${S}/isa/x86/shortwords.lisp ${R}/emitx86.lisp)\nset(a ${rec_emitx86} emitx86idiom)\n',
    }
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        write_tree(root, {**CLEAN_TREE, **lists})
        got = list(check_pairings.check(root, check_stale=False))
        if got:
            bad.append(f'FAIL lists with the file: expected none, got {got}')
        write_tree(root, {'tests/rec/bad.cmake': 'set(x a)\nforeach(f hosts emit emitx86 vec)\n',
                          'tools/t/CMakeLists.txt': 'set(y ${R}/emitx86.lisp ${S}/isa/x86/shortwords.lisp)\n'})
        got = [str(line) for line in check_pairings.check(root, check_stale=False)]
        if len(got) != 2 or 'tests/rec/bad.cmake:2' not in got[0] or 'tools/t/CMakeLists.txt:1' not in got[1]:
            bad.append(f'FAIL lists without the file: expected bad.cmake line 2 and CMakeLists.txt line 1, got {got}')

    if list(check_pairings.check_allowlists_locked()):
        bad.append(f'FAIL allowlist lock: expected empty module allowlists, got {list(check_pairings.check_allowlists_locked())}')
    for attr in ('LEGACY_PAIRING_FILES', 'LEGACY_HOST_EMITTING_FILES', 'REC_LEGACY_HOST_LAYERS'):
        orig = getattr(check_pairings, attr)
        try:
            setattr(check_pairings, attr, frozenset({'src/isel/fakex86.lisp'}))
            got = list(check_pairings.check_allowlists_locked())
            if not any(f'{attr} is permanently locked at 0' in line for line in got):
                bad.append(f'FAIL allowlist lock ({attr}): expected lock failure, got {got}')
        finally:
            setattr(check_pairings, attr, orig)

    if bad:
        for line in bad:
            print(line)
        return 1
    print('OK')
    return 0


if __name__ == '__main__':
    sys.exit(main())
