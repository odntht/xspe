#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""tools/ci/check-sys.py on synthetic trees (test ci_check_sys): passes on clean trees and
detects host-backend filenames, CMake XSPE_GPU/XSPE_HOST branches and stale allowlist entries, and
lets any ISA or API package be named (an ISA may be a guest or a host). Prints OK, or each case that differs."""
import importlib.util
import os
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True  # the source tree stays as it is
CHECK_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'check-sys.py')
spec = importlib.util.spec_from_file_location('check_sys', CHECK_PATH)
check_sys = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check_sys)

CLEAN_TREE = {
    'src/sys/foo/machine.cmake': (
        '# (on MS-DOS with no presenter, XSPE_GPU=vk)\n'
        'set(XSPE_MACHINE_GPUS vk mtl)\n'
        'if(XSPE_GPU_HAS_RASTER)\n'
        '    set(xspe_foo_show show.lisp)\n'
        'endif()\n'
    ),
    'src/sys/foo/files.cmake': (
        'list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/gpu.lisp)\n'
    ),
    'src/sys/foo/gpu.lisp': (
        ';;;; generic machine GPU glue\n'
        ';;; commented ref: (isa.vk:vk-cmd x)\n'
        '#| nested block comment (isa.spirv::sps-iface x) |#\n'
        '(defun say-info ()\n'
        '  (say 0 "XSPE_GPU isa.vk:not-code #\\; still-string"))\n'
    ),
    'src/sys/foo/present.lisp': '(defun foo-present () nil)\n',
    'src/sys/foo/presentgen.lisp': '(defun foo-present-gen () nil)\n',
    'src/sys/foo/service/am.lisp': '(defun am-stub () nil)\n',
    'src/sys/win32/dll/nvcuda.lisp': '(defwin32-dll "nvcuda.dll")\n',
}


def write_tree(root, files):
    for rel, content in files.items():
        p = root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content, encoding='utf-8')


def run_cli(root, *extra):
    done = subprocess.run(
        [sys.executable, '-B', CHECK_PATH, '--root', str(root), *extra],
        capture_output=True,
        text=True,
        timeout=30,
    )
    return done.returncode, [l for l in done.stdout.splitlines() if l.strip()]


def expect_case(
    name,
    files,
    want_substr,
    *,
    allow_backend=(),
    allow_cmake=(),
    allow_frame_loop=(),
    state_left_out=None,
    cli_no_stale=False,
):
    with tempfile.TemporaryDirectory() as d:
        root = Path(d)
        write_tree(root, CLEAN_TREE)
        write_tree(root, files)
        if cli_no_stale:
            rc, lines = run_cli(root, '--no-stale')
        else:
            failures = check_sys.check(
                root,
                legacy_backend_files=frozenset(allow_backend),
                legacy_cmake_branches=frozenset(allow_cmake),
                legacy_frame_loop_files=frozenset(allow_frame_loop),
                state_left_out=state_left_out or {},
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


# a machine with a sound device that keeps a global, and what its save state names
def state_tree(packages, device='(defparameter *beep-on* 0)\n'):
    return {
        'src/sys/foo/machine.cmake': '# dev/audio/other in a comment\nset(XSPE_MACHINE_BASE dev/audio/beep)\n',
        'src/sys/foo/main.lisp': f'(define-state :packages ({packages}) :variables (*state-version*))\n',
        'src/dev/dev/package.lisp': '(defpackage :dev)\n',
        'src/dev/dev/files.cmake': '# none\n',
        'src/dev/audio/beep/package.lisp': '(defpackage :dev.audio.beep (:use :cl))\n',
        'src/dev/audio/beep/files.cmake': '# none\n',
        'src/dev/audio/beep/beep.lisp': ';; (defvar *said* 1)\n' + device,
    }


# run with one hook, and a machine that defines MAIN
def hook_tree(main, exports='#:machine-before-save'):
    return {
        'src/run/package.lisp': f'(defpackage :run (:export {exports}))\n',
        'src/run/machine.lisp': '(defun machine-before-save () nil)\n',
        'src/sys/foo/machine.cmake': '# none\n',
        'src/sys/foo/main.lisp': main,
    }


# a machine whose variables are in the package foo, and whose state is described in NAMES, in the file and package HOME
def names_tree(names, exports='', home='foo.main', more=''):
    return {
        'src/sys/foo/machine.cmake': '# none\n',
        'src/sys/foo/package.lisp': f'(defpackage :foo (:use :cl) (:export #:run {exports}))\n(defpackage :foo.main (:use :cl :foo))\n',
        'src/sys/foo/disc.lisp': '(in-package :foo)\n(defparameter *disc-buffer* 0)\n' + more,
        'src/sys/foo/main.lisp': f'(in-package :{home})\n(define-state :packages (:foo) :except ({names}))\n',
    }


def main():
    cases = [
        expect_case('a state name of the own package', names_tree('*disc-buffer*', home='foo'), ''),
        expect_case('a state name that its package gives out', names_tree('*disc-buffer*', exports='#:*disc-buffer*'), ''),
        expect_case(
            'a state name that its package does not give out',
            names_tree('*disc-buffer*'),
            'src/sys/foo/main.lisp:2: *disc-buffer* here is a name of foo.main that no variable has (foo defines one',
        ),
        expect_case('a state name with its package', names_tree('foo::*disc-buffer*'), ''),
        expect_case('a state name misspelled', names_tree('foo::*disc-bufer*'), '*disc-bufer* here is a name of foo that no variable has'),
        expect_case(
            'a state name that a macro defines',
            names_tree('foo::*code-lines*', more='(define-code-lines foo)\n(defun mark () (setq *code-lines* 1))\n'),
            '',
        ),
        expect_case('a hook that run exports', hook_tree('(defun machine-before-save () nil)\n'), ''),
        expect_case(
            'a hook that run does not export',
            hook_tree('(defun machine-before-save () nil)\n', exports=''),
            'src/sys/foo/main.lisp:1: machine-before-save is not a symbol that run exports',
        ),
        expect_case(
            'a hook of run that the machine calls itself, not exported',
            hook_tree('(defun machine-before-save () nil)\n(defun go () (machine-before-save))\n', exports=''),
            'src/sys/foo/main.lisp:1: machine-before-save is not',
        ),
        expect_case(
            'a name nobody calls, in runmain.lisp',
            {**hook_tree(''), 'src/sys/foo/runmain.lisp': ';; (machine-befor-save)\n(defun machine-befor-save () nil)\n'},
            'src/sys/foo/runmain.lisp:2: machine-befor-save is not',
        ),
        expect_case(
            'a helper of the machine',
            hook_tree('(defun machine-helper () nil)\n(defun go () (machine-helper))\n'),
            '',
        ),
        expect_case('a device in the save state', state_tree(':dev.audio.beep :sys.foo'), ''),
        expect_case(
            'a device the save state leaves out',
            state_tree(':sys.foo'),
            "src/sys/foo/machine.cmake: the device dev/audio/beep keeps globals and the machine's define-state",
        ),
        expect_case(
            'a device left out for a reason',
            state_tree(':sys.foo'),
            '',
            state_left_out={('foo', 'audio.beep'): 'tables'},
        ),
        expect_case(
            'a reason for a device that is in the state now',
            state_tree(':dev.audio.beep :sys.foo'),
            'src/sys/foo/machine.cmake: stale STATE_LEFT_OUT entry for audio.beep',
            state_left_out={('foo', 'audio.beep'): 'tables'},
        ),
        expect_case('a device with no global of its own', state_tree(':sys.foo', '(defun beep () 0)\n'), ''),
        expect_case('clean synthetic tree (API)', {}, ''),
        expect_case('clean synthetic tree (CLI --no-stale)', {}, '', cli_no_stale=True),
        expect_case(
            'backend-named vk lisp file',
            {'src/sys/foo/barvk.lisp': '(defun noop () nil)\n'},
            'src/sys/foo/barvk.lisp: host-backend-named .lisp file',
            cli_no_stale=True,
        ),
        expect_case(
            'backend-named dx12 lisp file',
            {'src/sys/foo/present_dx12.lisp': '(defun noop () nil)\n'},
            'src/sys/foo/present_dx12.lisp: host-backend-named .lisp file',
        ),
        expect_case(
            'cmake XSPE_GPU branch in files.cmake',
            {'src/sys/foo/files.cmake': 'if(XSPE_GPU STREQUAL "vk")\nendif()\n'},
            'src/sys/foo/files.cmake:1: branches on XSPE_GPU',
            cli_no_stale=True,
        ),
        expect_case(
            'cmake multiline XSPE_HOST branch in machine.cmake',
            {'src/sys/foo/machine.cmake': 'if(\n  DEFINED XSPE_HOST\n)\nendif()\n'},
            'src/sys/foo/machine.cmake:2: branches on XSPE_HOST',
        ),
        expect_case(
            'an ISA package in src/sys is allowed (any ISA may be a guest or a host)',
            {'src/sys/foo/gpu.lisp': '(defun ok () (isa.vk:vk-cmd 1) (isa.amdgpu::op 2) (isa.voodoo:fbi 3))\n'},
            '',
            cli_no_stale=True,
        ),
        expect_case(
            'a SPIR-V guest in src/sys is allowed',
            {'src/sys/foo/gpu.lisp': '(defun ok (x) (isa.spirv::sps-iface x))\n'},
            '',
        ),
        expect_case(
            'a D3DKMT API package in src/sys is allowed (a guest may call it too)',
            {'src/sys/foo/gpu.lisp': '(defun ok () (hostisa.d3dkmt:d3dkmt-const 0))\n'},
            '',
        ),
        expect_case(
            'stale LEGACY_BACKEND_FILES entry (missing file)',
            {},
            'src/sys/gone/gpuvk.lisp: stale LEGACY_BACKEND_FILES entry',
            allow_backend=('src/sys/gone/gpuvk.lisp',),
        ),
        expect_case(
            'stale LEGACY_CMAKE_BRANCHES entry (clean cmake)',
            {},
            'src/sys/foo/files.cmake: stale LEGACY_CMAKE_BRANCHES entry',
            allow_cmake=('src/sys/foo/files.cmake',),
        ),
        expect_case(
            'hand-rolled *frame-done* loop in loop.lisp',
            {'src/sys/foo/loop.lisp': '(defun foo-run ()\n  (loop (when (/= *frame-done* 0) (return))))\n'},
            'src/sys/foo/loop.lisp:2: hand-rolls a *frame-done* loop',
            cli_no_stale=True,
        ),
        expect_case(
            'loop.lisp using run-until-frame-end passes',
            {
                'src/sys/foo/loop.lisp': (
                    '(defun foo-run ()\n'
                    '  (run-until-frame-end (*stop* *frame-done* *insns* *insn-limit* *frames* *frame-limit*)\n'
                    '    (foo-step)))\n'
                )
            },
            '',
        ),
        expect_case(
            'hand-rolled multi-frame *stop* loop in loop.lisp',
            {
                'src/sys/foo/loop.lisp': (
                    '(defun foo-run-frame ()\n'
                    '  (run-until-frame-end (*foo-stop* *frame-done* *insns* *insn-limit* *frames* *frame-limit*)\n'
                    '    (foo-step)))\n'
                    '(defun foo-run ()\n'
                    '  (loop while (= *foo-stop* 0) do (foo-run-frame)))\n'
                )
            },
            'src/sys/foo/loop.lisp:5: hand-rolls a multi-frame *stop* loop',
            cli_no_stale=True,
        ),
        expect_case(
            'loop.lisp using run-frames passes',
            {
                'src/sys/foo/loop.lisp': (
                    '(defun foo-run-frame ()\n'
                    '  (run-until-frame-end (*foo-stop* *frame-done* *insns* *insn-limit* *frames* *frame-limit*)\n'
                    '    (foo-step)))\n'
                    '(defun foo-run ()\n'
                    '  (run-frames (*foo-stop* *frames* *frame-limit*) (foo-run-frame)))\n'
                )
            },
            '',
        ),
        expect_case(
            'hand-rolled *slice-done* loop in loop.lisp',
            {'src/sys/foo/loop.lisp': '(defun foo-run ()\n  (loop (when (/= *slice-done* 0) (return))))\n'},
            'src/sys/foo/loop.lisp:2: hand-rolls a *frame-done* loop',
            cli_no_stale=True,
        ),
        expect_case(
            'loop.lisp using run-slice passes',
            {
                'src/sys/foo/loop.lisp': (
                    '(defun foo-run (n)\n'
                    '  (run-slice (*stop* *slice-done* *insns* *insn-limit* *slices* *slice-limit* n)\n'
                    '    nil nil (foo-step)))\n'
                )
            },
            '',
        ),
        expect_case(
            'stale LEGACY_FRAME_LOOP_FILES entry (migrated loop.lisp)',
            {
                'src/sys/foo/loop.lisp': (
                    '(defun foo-run ()\n'
                    '  (run-until-frame-end (*stop* *frame-done* *insns* *insn-limit* *frames* *frame-limit*)\n'
                    '    (foo-step)))\n'
                )
            },
            'src/sys/foo/loop.lisp: stale LEGACY_FRAME_LOOP_FILES entry',
            allow_frame_loop=('src/sys/foo/loop.lisp',),
        ),
        expect_case(
            'valid 2-level src/dev layout with baseline src/dev/dev',
            {
                'src/dev/dev/files.cmake': 'list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/package.lisp)\n',
                'src/dev/dev/package.lisp': '(defpackage :dev (:use :cl))\n',
                'src/dev/audio/ym2151/files.cmake': 'list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/package.lisp)\n',
                'src/dev/audio/ym2151/package.lisp': '(defpackage :dev.audio.ym2151 (:use :cl :core))\n',
                'src/dev/soc/tegra/files.cmake': 'list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/package.lisp)\n',
                'src/dev/soc/tegra/package.lisp': '(defpackage :dev.soc.tegra (:use :cl :core))\n',
                'src/dev/soc/tegra/gen/xusb.lisp': '(in-package :dev.soc.tegra)\n',
            },
            '',
        ),
        expect_case(
            'uncategorised 1-level chip under src/dev rejected',
            {
                'src/dev/ym2151/files.cmake': 'list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/package.lisp)\n',
                'src/dev/ym2151/package.lisp': '(defpackage :dev.ym2151 (:use :cl))\n',
            },
            "src/dev/ym2151: uncategorised or unknown src/dev/ directory 'ym2151'",
            cli_no_stale=True,
        ),
        expect_case(
            'mismatched 1-level defpackage under 2-level src/dev rejected',
            {
                'src/dev/audio/ym2151/files.cmake': 'list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/package.lisp)\n',
                'src/dev/audio/ym2151/package.lisp': '(defpackage :dev.ym2151 (:use :cl))\n',
            },
            'src/dev/audio/ym2151/package.lisp: expected (defpackage :dev.audio.ym2151 ...)',
        ),
        expect_case(
            '3-level nested files.cmake under src/dev rejected',
            {
                'src/dev/audio/ym2151/files.cmake': 'list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/package.lisp)\n',
                'src/dev/audio/ym2151/package.lisp': '(defpackage :dev.audio.ym2151 (:use :cl))\n',
                'src/dev/audio/ym2151/sub/files.cmake': 'list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/x.lisp)\n',
            },
            'src/dev/audio/ym2151/sub/files.cmake: files.cmake nested 3+ levels under src/dev/',
        ),
        expect_case(
            'machine.cmake under src/dev rejected',
            {
                'src/dev/audio/ym2151/files.cmake': 'list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/package.lisp)\n',
                'src/dev/audio/ym2151/package.lisp': '(defpackage :dev.audio.ym2151 (:use :cl))\n',
                'src/dev/audio/ym2151/machine.cmake': 'set(XSPE_GUESTS z80)\n',
            },
            'src/dev/audio/ym2151/machine.cmake: machine.cmake is not allowed under src/dev/',
        ),
        expect_case(
            'an ISA package inside src/dev is allowed',
            {
                'src/dev/video/vga/files.cmake': 'list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/package.lisp)\n',
                'src/dev/video/vga/package.lisp': '(defpackage :dev.video.vga (:use :cl))\n',
                'src/dev/video/vga/vga.lisp': '(defun ok () (isa.vk:vk-cmd 1))\n',
            },
            '',
        ),
    ]
    bad = [c for c in cases if c]

    # Hard-lock: all three retired module-level allowlists must stay empty and reject re-population.
    if list(check_sys.check_allowlists_locked()):
        bad.append(f'FAIL allowlist lock: expected empty module allowlists, got {list(check_sys.check_allowlists_locked())}')
    for attr in ('LEGACY_BACKEND_FILES', 'LEGACY_CMAKE_BRANCHES', 'LEGACY_FRAME_LOOP_FILES'):
        orig = getattr(check_sys, attr)
        try:
            setattr(check_sys, attr, frozenset({'src/sys/foo/fake.lisp'}))
            got = list(check_sys.check_allowlists_locked())
            if not any(f'{attr} is permanently locked at 0' in line for line in got):
                bad.append(f'FAIL allowlist lock ({attr}): expected lock failure, got {got}')
        finally:
            setattr(check_sys, attr, orig)

    for b in bad:
        print(b)
    if bad:
        return 1
    print(f'OK: {len(cases)} sys-boundary cases')
    return 0


if __name__ == '__main__':
    sys.exit(main())
