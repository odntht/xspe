#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""check-machines.py - light multi-machine ctil syntax, macro, and type/lowering check.

Reuses a single existing ctil binary (no per-machine CMake build trees and no C
compilation) to resolve each representative machine's exact Lisp file list from
src/files.cmake via `cmake -P`, then runs `ctil --check` to parse, macroexpand,
evaluate top-level forms, and lower/type-check every reachable function, struct,
and global declaration without emitting C.

Catches reader/syntax errors, missing packages, bad macroexpansions, invalid
runtime types (e.g. `(type i64 ...)`), and lowering/type-inference failures
across machines and GPU configurations (both Vulkan `vk` and no-Vulkan `sw`)
from any build tree.
"""

import argparse
import concurrent.futures
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

# Representative (machine, gpu, exclude_basenames) combinations covering major
# OS/HLE layers, guest CPUs, and both Vulkan (vk) and no-Vulkan (sw) hosts.
# Machines whose heavy GPU shader SAT translators run at load time exclude only
# the SAT-searching translator file so the OS/HLE/CPU/service Lisp still lowers
# in seconds. The Switch 2 (ounce) has no sw case: its machine.cmake declares vk and
# dx12 alone.
DEFAULT_CASES = (
    ('ps3', 'vk', ()),
    ('ps3', 'sw', ()),
    ('ps3', 'i915', ()),
    ('ps4', 'vk', ()),
    ('ps5', 'vk', ()),
    ('nx', 'vk', ('gpuvk-sm53.lisp', 'gpudraw.lisp', 'gpuvk-prog.lisp')),
    ('nx', 'sw', ()),
    ('nx', 'i915', ()),
    ('ps2', 'vk', ()),
    ('ps2', 'sw', ()),
    ('n64', 'vk', ()),
    ('n64', 'sw', ()),
    ('md', 'sw', ()),
    ('ps1', 'vk', ()),
    ('ps1', 'sw', ()),
    ('psp', 'vk', ()),
    ('ctr', 'vk', ()),
    ('gc', 'vk', ()),
    ('wii', 'vk', ()),
    ('android/arm64', 'sw', ()),
)

RESOLVE_CMAKE = r"""cmake_minimum_required(VERSION 3.28)
set(CMAKE_SOURCE_DIR "${SRC}")
set(CMAKE_BINARY_DIR "${BIN}")
set(PROJECT_SOURCE_DIR "${SRC}")
set(PROJECT_BINARY_DIR "${BIN}")
set(CMAKE_CURRENT_SOURCE_DIR "${SRC}")
set(CMAKE_CURRENT_BINARY_DIR "${BIN}")
set(CMAKE_SYSTEM_PROCESSOR "x86_64")
set(CMAKE_SYSTEM_NAME "Linux")
set(CMAKE_DISABLE_FIND_PACKAGE_PkgConfig TRUE)
set(XSPE_GEN_DIR "${BIN}/gen")
file(MAKE_DIRECTORY "${XSPE_GEN_DIR}")
set(XSPE_MACHINE "${MACHINE}")
set(XSPE_GPU "${GPU}")
set(XSPE_HOST "x86")
set(XSPE_INTERP ON)
set(XSPE_MACHINE_INTERP ON)
set(XSPE_WITH_EXPLORE OFF)
set(XSPE_GPU_MODEL "generic")
set(XSPE_CPU_MODEL "generic")
set(XSPE_WINDOW_MODEL "generic")
set(XSPE_COST_CPU "generic")
set(XSPE_HOST_COST_GPU "generic")
set(XSPE_COST_GPU "generic")
set(XSPE_WINDOW_HOST "none")
set(XSPE_INPUT_HOST "none")
set(XSPE_AUDIO_HOST "none")
set(XSPE_MEDIA_HOST "none")
set(XSPE_NET_HOST "none")
set(XSPE_FILE_HOST "pread")
set(XSPE_WAIT_HOST "poll")

function(_cm_write_if_changed path content)
    if(EXISTS "${path}")
        file(READ "${path}" cur)
        if("${cur}" STREQUAL "${content}")
            return()
        endif()
    endif()
    file(WRITE "${path}" "${content}")
endfunction()

set(XSPE_HOST_CPU_LISP "${XSPE_GEN_DIR}/hostcpu.lisp")
_cm_write_if_changed("${XSPE_HOST_CPU_LISP}"
    "(in-package :isa.x86)\n(defmodel host :family x86 :isa x86 :role :host :march \"generic\" :source \"check\" :features (:sse :sse2))\n")
set(XSPE_TEXDEC_SPV_LISP "${XSPE_GEN_DIR}/texdecspv.lisp")
_cm_write_if_changed("${XSPE_TEXDEC_SPV_LISP}"
    "(in-package :present)\n(declaim (type (simple-array u32 (1)) *texdec-spv-data*) (type (simple-array u32 (40)) *texdec-spv-off* *texdec-spv-len*))\n(defparameter *texdec-spv-data* (make-array 1 :element-type 'u32 :initial-element 0))\n(defparameter *texdec-spv-off* (make-array 40 :element-type 'u32 :initial-element 0))\n(defparameter *texdec-spv-len* (make-array 40 :element-type 'u32 :initial-element 0))\n")
set(XSPE_GRVSPV_PLANS "${XSPE_GEN_DIR}/grvspvpl.lisp")
_cm_write_if_changed("${XSPE_GRVSPV_PLANS}"
    "(in-package :isel)\n(define-grvspv-plans :spv () ())\n")

if(MACHINE STREQUAL "ps3")
    set(XSPE_PS3_FONT_LISP "${XSPE_GEN_DIR}/ps3font.lisp")
    _cm_write_if_changed("${XSPE_PS3_FONT_LISP}"
        "(in-package :sys.ps3.lv2)\n(defun flash-font-path (which ea)\n  (declare (type (unsigned-byte 32) which ea) (ignorable which ea))\n  0)\n")
elseif(MACHINE STREQUAL "ps1")
    set(XSPE_PS1_FONT_LISP "${XSPE_GEN_DIR}/ps1font.lisp")
    _cm_write_if_changed("${XSPE_PS1_FONT_LISP}"
        "(in-package :sys.ps1.bios)\n(defun kanji-font-path (ea n)\n  (declare (type u32 ea n) (ignorable ea n))\n  0)\n")
elseif(MACHINE STREQUAL "ctr")
    set(XSPE_CTR_FONT_LISP "${XSPE_GEN_DIR}/ctrfont.lisp")
    _cm_write_if_changed("${XSPE_CTR_FONT_LISP}"
        "(in-package :sys.ctr.hle)\n(defun shared-font-path (ea)\n  (declare (type u32 ea) (ignorable ea))\n  0)\n")
endif()

include("${SRC}/src/files.cmake")
set(all ${XSPE_LISP} ${XSPE_MAIN})
list(REMOVE_DUPLICATES all)

# Supply empty grv plan-switch stubs when a kit loads a grv backend without build-time SAT plans
foreach(_grv_spec
        "grvx64;define-grvx64-plans;:x64"
        "grvspv;define-grvspv-plans;:spv"
        "grvrdna;define-grvrdna-plans;:rdna"
        "grvadreno;define-grvadreno-plans;:adreno"
        "grvi915;define-grv-host-plans;:i915"
        "grvdxil;define-grvdxil-plans;:dxil"
        "grvdxbc;define-grvdxbc-plans;:dxbc"
        "grvcuda;define-grvcuda-plans;:cuda")
    list(GET _grv_spec 0 _grv_name)
    list(GET _grv_spec 1 _grv_macro)
    list(GET _grv_spec 2 _grv_host)
    list(FIND all "${SRC}/src/isel/${_grv_name}.lisp" _grv_at)
    set(_grv_stub "${XSPE_GEN_DIR}/${_grv_name}pl.lisp")
    list(FIND all "${_grv_stub}" _grv_has)
    if(_grv_at GREATER_EQUAL 0 AND _grv_has LESS 0)
        _cm_write_if_changed("${_grv_stub}"
            "(in-package :isel)\n(${_grv_macro} ${_grv_host} () ())\n")
        math(EXPR _grv_at "${_grv_at} + 1")
        list(INSERT all ${_grv_at} "${_grv_stub}")
    endif()
endforeach()

string(JOIN "\n" out ${all})
_cm_write_if_changed("${OUT}" "${out}\n")
"""


def write_if_changed(path: Path, text: str) -> None:
    if path.exists() and path.read_text(encoding='utf-8') == text:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding='utf-8')


def run_case(
    *,
    root: Path,
    ctil: Path,
    cmake: str,
    work_dir: Path,
    resolve_script: Path,
    machine: str,
    gpu: str,
    exclude: tuple[str, ...],
    cache: str | None,
    cache_max: str | None,
    timeout: int,
):
    t0 = time.monotonic()
    tag = f'{machine.replace("/", "_")}_{gpu}'
    mdir = work_dir / tag
    mdir.mkdir(parents=True, exist_ok=True)
    files_out = mdir / 'files.txt'

    r = subprocess.run(
        [
            cmake,
            f'-DSRC={root}',
            f'-DBIN={mdir}',
            f'-DMACHINE={machine}',
            f'-DGPU={gpu}',
            f'-DOUT={files_out}',
            '-P',
            str(resolve_script),
        ],
        cwd=str(mdir),
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    t1 = time.monotonic()
    if r.returncode != 0:
        msg = (r.stderr or r.stdout or '').strip()
        return (machine, gpu, False, 0, t1 - t0, 0.0, f'cmake -P resolve failed:\n{msg}')

    files = [line.strip() for line in files_out.read_text(encoding='utf-8').splitlines() if line.strip()]
    if exclude:
        files = [f for f in files if os.path.basename(f) not in exclude]

    rsp = mdir / 'check.rsp'
    write_if_changed(rsp, '\n'.join(files) + '\n')

    cmd = [str(ctil), '--check']
    if cache and cache.upper() != 'OFF':
        cmd.extend(['--cache', cache])
        if cache_max:
            cmd.extend(['--cache-max', cache_max])
    cmd.append(f'@{rsp}')

    try:
        c = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        return (machine, gpu, False, len(files), t1 - t0, float(timeout), f'ctil --check timed out after {timeout}s')
    t2 = time.monotonic()
    if c.returncode != 0:
        msg = (c.stderr or c.stdout or '').strip()
        return (machine, gpu, False, len(files), t1 - t0, t2 - t1, msg)
    return (machine, gpu, True, len(files), t1 - t0, t2 - t1, '')


def parse_case_arg(spec: str):
    parts = spec.split(':')
    machine = parts[0]
    gpu = parts[1] if len(parts) > 1 and parts[1] else 'vk'
    for m, g, ex in DEFAULT_CASES:
        if m == machine and g == gpu:
            return (m, g, ex)
    return (machine, gpu, ())


def main() -> int:
    ap = argparse.ArgumentParser(description='Light multi-machine ctil syntax/type/lowering check')
    ap.add_argument('--ctil', required=True, type=Path, help='Path to existing ctil binary')
    ap.add_argument('--root', type=Path, default=ROOT, help='Repository source root')
    ap.add_argument('--cmake', default='cmake', help='Path to cmake executable')
    ap.add_argument('--cache', default=None, help='ctil run cache directory (or OFF)')
    ap.add_argument('--cache-max', default=None, help='ctil run cache limit in MiB')
    ap.add_argument('--work-dir', type=Path, default=None, help='Persistent scratch dir for stable stub paths')
    ap.add_argument('--jobs', type=int, default=min(6, os.cpu_count() or 1), help='Parallel machine workers')
    ap.add_argument('--timeout', type=int, default=90, help='Per-machine timeout in seconds')
    ap.add_argument('cases', nargs='*', help='Optional machine[:gpu] filters (default: representative matrix)')
    args = ap.parse_args()

    root = args.root.resolve()
    ctil = args.ctil.resolve()
    if not ctil.is_file():
        print(f'check-machines: ctil binary not found: {ctil}', file=sys.stderr)
        return 2

    cases = tuple(parse_case_arg(c) for c in args.cases) if args.cases else DEFAULT_CASES
    jobs = max(1, min(args.jobs, len(cases)))

    tmp_ctx = None
    if args.work_dir is not None:
        work_dir = args.work_dir.resolve()
        work_dir.mkdir(parents=True, exist_ok=True)
    else:
        tmp_ctx = tempfile.TemporaryDirectory(prefix='xspe-check-machines-')
        work_dir = Path(tmp_ctx.name)

    try:
        resolve_script = work_dir / 'resolve.cmake'
        write_if_changed(resolve_script, RESOLVE_CMAKE)

        t_start = time.monotonic()
        failures = []
        with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as pool:
            futs = [
                pool.submit(
                    run_case,
                    root=root,
                    ctil=ctil,
                    cmake=args.cmake,
                    work_dir=work_dir,
                    resolve_script=resolve_script,
                    machine=m,
                    gpu=g,
                    exclude=ex,
                    cache=args.cache,
                    cache_max=args.cache_max,
                    timeout=args.timeout,
                )
                for m, g, ex in cases
            ]
            for fut in futs:
                machine, gpu, ok, nfiles, t_res, t_chk, err = fut.result()
                tag = 'PASS' if ok else 'FAIL'
                print(
                    f'{tag} {machine:14s} gpu={gpu:3s} ({nfiles:3d} files, resolve {t_res:.2f}s, check {t_chk:.2f}s)',
                    flush=True,
                )
                if not ok:
                    failures.append((machine, gpu, err))
                    for line in err.splitlines()[:20]:
                        print(f'  {line}', flush=True)

        total = time.monotonic() - t_start
        passed = len(cases) - len(failures)
        print(f'check-machines: {passed}/{len(cases)} passed in {total:.2f}s (jobs={jobs})', flush=True)
        return 1 if failures else 0
    finally:
        if tmp_ctx is not None:
            tmp_ctx.cleanup()


if __name__ == '__main__':
    sys.exit(main())
