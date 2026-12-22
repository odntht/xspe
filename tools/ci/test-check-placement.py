#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Unit tests for tools/ci/check-placement.py (test ci_check_placement)."""
import importlib.util
import os
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
CHECK_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'check-placement.py')
spec = importlib.util.spec_from_file_location('check_placement', CHECK_PATH)
cp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cp)

fails = []


def check(name, cond, detail=''):
    if not cond:
        fails.append(f'{name}: {detail}')


def write_tree(root: Path, files: dict[str, str]):
    for rel, content in files.items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content, encoding='utf-8')


def main():
    with tempfile.TemporaryDirectory() as td:
        root = Path(td)
        write_tree(root, {
            'src/core/bits.lisp': (
                ';; Comments mentioning x86-64, rdna, vulkan, and isa.a64::add are fine.\n'
                '(in-package :core)\n'
                '(defun popcount-u32 (x) (say 0 "x86-64 vulkan") (logcount (logand x #xffffffff)))\n'
            ),
            'src/core/abi.lisp': (
                '(in-package :core)\n'
                '(defabi-isa x86-64 :word 64)\n'
            ),
            'src/isel/tile.lisp': '(in-package :isel)\n(defun cover (x) x)\n',
        })

        # 1. Clean tree passes (module + CLI)
        errs = cp.check_tree(root)
        check('clean_tree', errs == [], f'unexpected errors: {errs}')
        r = subprocess.run([sys.executable, CHECK_PATH, '--root', str(root)], capture_output=True, text=True)
        check('cli_clean_rc', r.returncode == 0, f'rc={r.returncode} out={r.stdout} err={r.stderr}')

        # 2. Arch token in src/core/ fails
        (root / 'src/core/badtok.lisp').write_text('(in-package :core)\n(defun f () (eq k :rdna))\n', encoding='utf-8')
        errs = cp.check_tree(root)
        check('core_arch_token', any('rdna' in e and 'badtok.lisp' in e for e in errs), f'got {errs}')
        (root / 'src/core/badtok.lisp').unlink()

        # 3. isa.<x> package in src/core/ fails
        (root / 'src/core/badpkg.lisp').write_text('(in-package :core)\n(defun f () (isa.a64::add 1 2))\n', encoding='utf-8')
        errs = cp.check_tree(root)
        check('core_isa_pkg', any('isa.a64' in e and 'badpkg.lisp' in e for e in errs), f'got {errs}')
        (root / 'src/core/badpkg.lisp').unlink()

        # 4. Thin-only ceiling violation fails in tree mode
        (root / 'src/isel/dxil.lisp').write_text('(in-package :isel)\n' * 400, encoding='utf-8')
        errs = cp.check_tree(root)
        check('thin_ceiling', any('dxil.lisp' in e and 'ceiling' in e for e in errs), f'got {errs}')
        r = subprocess.run([sys.executable, CHECK_PATH, '--root', str(root)], capture_output=True, text=True)
        check('cli_fail_rc', r.returncode == 1, f'rc={r.returncode}')
        (root / 'src/isel/dxil.lisp').unlink()

        # 4b. Shared rec-*-off definitions are allowed only in src/rec/emit.lisp (comments/strings ignored)
        write_tree(root, {
            'src/rec/emit.lisp': (
                '(in-package :rec)\n'
                '(defun rec-gpr-off (g) g)\n'
                '(defun rec-fpr-off (f) f)\n'
                '(defun rec-pc-off () 0)\n'
                '(defun rec-npc-off () 0)\n'
            ),
            'src/rec/ok.lisp': (
                ';; (defun rec-gpr-off (g) g)\n'
                '(in-package :rec)\n'
                '(defun rec-nnpc-off () 0)\n'
                '(defun rec-note () "(defun rec-pc-off () 0)")\n'
            ),
        })
        errs = cp.check_tree(root)
        check('rec_off_emit_allowed', errs == [], f'unexpected errors: {errs}')

        for bad_name, bad_body in (
            ('rec-gpr-off', '(in-package :rec)\n(defun rec-gpr-off (g) g)\n'),
            ('rec-fpr-off', '(in-package :rec)\n(defun rec-fpr-off (f) f)\n'),
            ('rec-pc-off', '(in-package :rec)\n(defmacro wrap-offs () `(progn (defun rec-pc-off () 0)))\n'),
            ('rec-npc-off', '(in-package :rec)\n(defmacro rec-npc-off () 0)\n'),
        ):
            bad_path = root / 'src/rec/badguest.lisp'
            bad_path.write_text(bad_body, encoding='utf-8')
            errs = cp.check_tree(root)
            check(f'rec_off_tree_{bad_name}', any(bad_name in e and 'badguest.lisp' in e for e in errs), f'got {errs}')
            bad_path.unlink()

    # 5. Diff mode: pre-refactor #2803 arch-free defuns in src/isel/fexact.lisp are caught
    bad_fexact = (
        '(in-package :isel)\n'
        '(defun fexact-nan-blind-helper (x)\n'
        '  (when (consp x)\n'
        '    (case (car x)\n'
        '      (fcvt-to-int (and (= (length x) 6) (nth 3 x)))\n'
        '      (fflags (and (eq (second x) \'fcvt-to-int) (= (length x) 7) (nth 4 x))))))\n'
        '(defun fexact-cvt-as-rtz (x)\n'
        '  (when (and (consp x) (eq (car x) \'fcvt-to-int) (= (length x) 6))\n'
        '    (list `(fcvt-to-int ,(second x) :rtz (fround-int ,@(subseq x 1 4))))))\n'
    )
    bad_diff = (
        'diff --git a/src/isel/fexact.lisp b/src/isel/fexact.lisp\n'
        '--- a/src/isel/fexact.lisp\n'
        '+++ b/src/isel/fexact.lisp\n'
        '@@ -1,8 +1,8 @@\n'
        '-old1\n-old2\n-old3\n-old4\n-old5\n-old6\n-old7\n-old8\n'
        '+(defun fexact-nan-blind-helper (x)\n'
        '+  (when (consp x)\n'
        '+    (case (car x)\n'
        '+      (fcvt-to-int (and (= (length x) 6) (nth 3 x))))))\n'
        '+(defun fexact-cvt-as-rtz (x)\n'
        '+  (when (and (consp x) (eq (car x) \'fcvt-to-int) (= (length x) 6))\n'
        '+    (list x)))\n'
    )
    errs = cp.check_diff(Path('.'), bad_diff, file_reader=lambda r: bad_fexact)
    check('catch_arch_free_1', any('fexact-nan-blind-helper' in e for e in errs), f'got {errs}')
    check('catch_arch_free_2', any('fexact-cvt-as-rtz' in e for e in errs), f'got {errs}')

    # 6. Diff mode: refactored #2803 thin wiring defun passes (0 false positives)
    good_fexact = (
        '(in-package :isel)\n'
        '(defun fexact-nan-blind (expr &optional w)\n'
        '  (loop for (op . rebuild) in (core::fnan-blind-reads expr (lambda (x fmt) (core::ffinite-operand-p x fmt #\'uwidth #\'const-range)))\n'
        '        for tile = (and (fp-mode-operands op) (host-exact-fmt-inst op))\n'
        '        when tile collect (funcall rebuild tile)))\n'
    )
    good_diff = (
        'diff --git a/src/isel/fexact.lisp b/src/isel/fexact.lisp\n'
        '--- a/src/isel/fexact.lisp\n'
        '+++ b/src/isel/fexact.lisp\n'
        '@@ -1,5 +1,5 @@\n'
        '-old1\n-old2\n-old3\n-old4\n-old5\n'
        '+(defun fexact-nan-blind (expr &optional w)\n'
        '+  (loop for (op . rebuild) in (core::fnan-blind-reads expr (lambda (x fmt) (core::ffinite-operand-p x fmt #\'uwidth #\'const-range)))\n'
        '+        for tile = (and (fp-mode-operands op) (host-exact-fmt-inst op))\n'
        '+        when tile collect (funcall rebuild tile)))\n'
    )
    errs = cp.check_diff(Path('.'), good_diff, file_reader=lambda r: good_fexact)
    check('pass_thin_wiring', errs == [], f'got {errs}')

    # 7. Diff mode: moved defun (e.g. mentions-p moved to package.lisp) passes
    move_diff = (
        'diff --git a/src/isel/match.lisp b/src/isel/match.lisp\n'
        '--- a/src/isel/match.lisp\n'
        '+++ b/src/isel/match.lisp\n'
        '@@ -1,2 +1,0 @@\n'
        '-(defun mentions-p (form syms)\n'
        '-  (consp form))\n'
        'diff --git a/src/isel/package.lisp b/src/isel/package.lisp\n'
        '--- a/src/isel/package.lisp\n'
        '+++ b/src/isel/package.lisp\n'
        '@@ -1,0 +1,2 @@\n'
        '+(defun mentions-p (form syms)\n'
        '+  (consp form))\n'
    )
    errs = cp.check_diff(Path('.'), move_diff, file_reader=lambda r: '(defun mentions-p (form syms) (consp form))\n')
    check('pass_moved_defun', errs == [], f'got {errs}')

    # 8. Diff mode: net src/isel/ growth, thin-only growth, and relocation all fail
    grow_diff = (
        'diff --git a/src/isel/tile.lisp b/src/isel/tile.lisp\n'
        '--- a/src/isel/tile.lisp\n'
        '+++ b/src/isel/tile.lisp\n'
        '@@ -1,1 +1,3 @@\n'
        '+;; extra1\n+;; extra2\n'
    )
    errs = cp.check_diff(Path('.'), grow_diff, file_reader=lambda r: '')
    check('catch_isel_growth', any('net growth' in e for e in errs), f'got {errs}')
    check('catch_thin_growth', any('tile.lisp' in e and 'thin-only' in e for e in errs), f'got {errs}')

    reloc_diff = (
        'diff --git a/src/isel/oldpair.lisp b/src/present/oldpair.lisp\n'
        'similarity index 95%\n'
        'rename from src/isel/oldpair.lisp\n'
        'rename to src/present/oldpair.lisp\n'
    )
    errs = cp.check_diff(Path('.'), reloc_diff, file_reader=lambda r: '')
    check('catch_relocation', any('relocation' in e for e in errs), f'got {errs}')

    # 9. Diff mode: redefining shared rec-*-off in a touched src/rec/*.lisp fails
    rec_off_diff = (
        'diff --git a/src/rec/a32.lisp b/src/rec/a32.lisp\n'
        '--- a/src/rec/a32.lisp\n'
        '+++ b/src/rec/a32.lisp\n'
        '@@ -1,1 +1,2 @@\n'
        '+(defun rec-npc-off () 4)\n'
    )
    errs = cp.check_diff(Path('.'), rec_off_diff, file_reader=lambda r: '(defun rec-npc-off () 4)\n')
    check('catch_rec_off_diff', any('rec-npc-off' in e and 'a32.lisp' in e for e in errs), f'got {errs}')

    # 10. The list of new files that may add lines: what they add or lose counts for no other file of src/isel/
    listed = 'src/isel/newhost.lisp'
    real = cp.DERIVED_FILES
    cp.DERIVED_FILES = {listed: 'Its tiles are read from the DEFINSNs of src/isa/newhost.'}
    try:
        cases = (
            # name, {file: (lines added, lines removed)}, the net growth that is said (0: the PR passes)
            ('listed_alone', {listed: (50, 0)}, 0),
            ('listed_and_tile', {listed: (50, 0), 'src/isel/tile.lisp': (10, 0)}, 10),
            ('listed_and_other', {listed: (50, 0), 'src/isel/fexact.lisp': (3, 1)}, 2),
            ('listed_and_even', {listed: (50, 0), 'src/isel/fexact.lisp': (4, 4)}, 0),
            ('listed_shrinks', {listed: (0, 50), 'src/isel/fexact.lisp': (10, 0)}, 10),
            ('not_listed', {'src/isel/newpair.lisp': (50, 0)}, 50),
            ('longer_name', {listed.replace('.lisp', '2.lisp'): (50, 0)}, 50),
        )
        for name, files, net in cases:
            diff = ''.join(
                f'diff --git a/{f} b/{f}\n--- a/{f}\n+++ b/{f}\n@@ -1,{dele} +1,{add} @@\n' + '-;; old\n' * dele + '+;; new\n' * add
                for f, (add, dele) in files.items())
            errs = cp.check_diff(Path('.'), diff, file_reader=lambda r: '')
            grown = [e for e in errs if 'net growth' in e]
            check(name, (not errs) if net == 0 else (len(grown) == 1 and f'net growth +{net} ' in grown[0]), f'got {errs}')
            check(f'{name}_thin', any('tile.lisp' in e and 'thin-only' in e for e in errs) == ('src/isel/tile.lisp' in files), f'got {errs}')
            # the message says whose lines are left out
            check(f'{name}_said', all((listed in e) == (listed in files) for e in grown), f'got {errs}')

        # a listed file keeps every other rule
        free = '(in-package :isel)\n(defun pick-second (x)\n  (second x))\n'
        diff = (f'diff --git a/{listed} b/{listed}\n--- /dev/null\n+++ b/{listed}\n@@ -0,0 +1,3 @@\n'
                + ''.join(f'+{ln}\n' for ln in free.splitlines()))
        errs = cp.check_diff(Path('.'), diff, file_reader=lambda r: free)
        check('listed_arch_free', len(errs) == 1 and 'pick-second' in errs[0], f'got {errs}')

        # the list itself, in both modes: a name with no file yet is no fault, an entry without its sentence is one
        with tempfile.TemporaryDirectory() as td:
            check('listed_not_there', cp.check_tree(Path(td)) == [], f'got {cp.check_tree(Path(td))}')
            for name, rel, why, said in (
                ('no_sentence', listed, '', 'no sentence'),
                ('none', listed, None, 'no sentence'),
                ('blank', listed, '  \n', 'no sentence'),
                ('a_word', listed, 'Derived.', 'no sentence'),
                ('no_stop', listed, 'Its tiles are read from the DEFINSNs', 'no sentence'),
                ('has_a_ceiling', 'src/isel/tile.lisp', 'Its tiles are read from the DEFINSNs of the host.', 'ceiling'),
                ('elsewhere', 'src/rec/newhost.lisp', 'Its forms are read from the DEFINSNs of the host.', 'src/isel/'),
                ('a_folder', 'src/isel/', 'Its tiles are read from the DEFINSNs of the host.', 'src/isel/'),
            ):
                cp.DERIVED_FILES = {rel: why}
                for mode, errs in (('tree', cp.check_tree(Path(td))), ('diff', cp.check_diff(Path(td), ''))):
                    check(f'list_{name}_{mode}', len(errs) == 1 and rel in errs[0] and said in errs[0], f'got {errs}')
    finally:
        cp.DERIVED_FILES = real

    if fails:
        for f in fails:
            print('FAIL:', f)
        return 1
    print('OK')
    return 0


if __name__ == '__main__':
    sys.exit(main())
