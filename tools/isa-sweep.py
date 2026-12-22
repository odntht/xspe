#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""isa-sweep.py - M x N guest/host ISA pairing validation sweep driver for xspe.

Discovers every ISA under src/isa/ (including unified-family sub-ISAs such as
ARM a32/t32/t16/a64, x86 x86/i386, and NVIDIA SASS sm53/sm86/sm89), executes
live (guest -> host) pairings through ctil and src/isel/autopair.lisp
(guest-plans + generalized insn-host fallback), verifies per-instruction
search-cache memoization round-trips, and aggregates coverage %, clustered
missing solver features, refusal histograms, and memoize failures.

Examples:
  # Inspect all discovered ISAs and total directed / unordered pair counts:
  python3 tools/isa-sweep.py --list

  # Preview a filtered subset without running ctil:
  python3 tools/isa-sweep.py --guests rv64,m6502 --hosts x86,a64 --dry-run

  # Run a small smoke sweep with live summary + Markdown & JSON reports:
  python3 tools/isa-sweep.py --guests m6502,rv64 --hosts rv64,x86 \\
      --timeout 60 --out sweep.jsonl --markdown sweep.md --json sweep.json

  # Run the full unordered (~9,453 pairs) sweep incrementally with resume:
  python3 tools/isa-sweep.py --unordered --jobs 4 --timeout 120 \\
      --resume sweep-all.jsonl --markdown sweep-all.md --json sweep-all.json

  # Split the full directed M x N sweep across 8 shards:
  python3 tools/isa-sweep.py --shard 1/8 --jobs 4 --resume shard1.jsonl

  # Re-render reports from an existing JSONL checkpoint without running ctil:
  python3 tools/isa-sweep.py --report-only sweep-all.jsonl \\
      --markdown sweep-all.md --json sweep-all.json --top-missing 30
"""

from __future__ import annotations

import argparse
import collections
import concurrent.futures
import dataclasses
import datetime
import fnmatch
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import Any, Iterable

REPO_ROOT = Path(__file__).resolve().parent.parent

# ---- ISA classification tables (supplemented dynamically from README/Lisp) ----

GPU_SHADER_ISAS = frozenset({
    "adreno", "agx", "air", "cuda", "dxbc", "dxil", "gcn", "i915", "mali",
    "nvsass", "pica", "r700", "rdna", "rogue", "sm53", "sm86", "sm89",
    "spirv", "usse", "videocore", "vivante",
})

GPU_CMD_ISAS = frozenset({
    "dx12", "gs", "gx", "gxm", "mtl", "nds2d", "ndsgx", "nv2a", "nvmme",
    "pm4", "psxgpu", "rdp", "rsx", "vk", "voodoo",
})

DSP_ISAS = frozenset({
    "bfin", "c6x", "ceva", "gcdsp", "hexagon",
})

VM_ISAS = frozenset({
    "avm1", "avm2", "beam", "bf", "bpf", "cbc", "cil", "dex", "jvm",
    "malbolge", "subleq", "uxn", "wasm",
})

MCU_ISAS = frozenset({
    "avr", "ez80", "f8", "gbsm83", "h8300", "i4004", "ip2k", "m6502",
    "m6800", "m6809", "mcs48", "mep", "msp430", "pic", "prop1", "pru",
    "s2650", "saturn", "spc700", "stm8", "tms9900", "ucom4", "xstormy16",
    "z80",
})

# Multi-ISA directories that expand into distinct logical ISAs in xspe.
# Each tuple: (isa_name, cmake_var, pair_name, category_override_or_None)
UNIFIED_ISA_EXPANSIONS: dict[str, list[tuple[str, str, str, str | None]]] = {
    "arm": [
        ("a32", "XSPE_A32", "a32", "cpu"),
        ("t32", "XSPE_A32", "a32", "cpu"),
        ("t16", "XSPE_A32", "a32", "cpu"),
        ("a64", "XSPE_A64", "a64", "cpu"),
    ],
    "x86": [
        ("x86", "XSPE_X86", "x86", "cpu"),
        ("i386", "XSPE_I386", "i386", "cpu"),
    ],
    "nvsass": [
        ("sm53", "XSPE_NVSASS_SM53", "mx", "gpu"),
        ("sm86", "XSPE_NVSASS_SM86", "sm86", "gpu"),
        ("sm89", "XSPE_NVSASS_SM89", "sm89", "gpu"),
    ],
}

# Pure non-grv CPU guest helper layers in src/isel/guest-<pair>.lisp.
SAFE_GUEST_LAYERS = frozenset({"a32", "cbc", "mips", "ppc"})

# Host table keywords registered by src/isel/<pair>.lisp via define-isel-host.
PREFERRED_HOST_KEYS: dict[str, list[str]] = {
    "x86": ["x86"],
    "i386": ["i386"],
    "a64": ["a64"],
    "ppc": ["ppc"],
    "rv64": ["rv64"],
    "ceva": ["ceva"],
    "ft32": ["ft32"],
    "ip2k": ["ip2k"],
    "mep": ["mep"],
    "pru": ["pru"],
    "sm89": ["sm89"],
    "pica": ["pica"],
    "spirv": ["spv-int", "spv-scalar"],
    "spv": ["spv-int", "spv-scalar"],
    "rdna": ["rdna-scalar"],
    "cuda": ["cuda-int", "cuda-scalar"],
    "dxbc": ["dxbc-int", "dxbc-scalar"],
    "dxil": ["dxil-scalar", "dxil-gpu"],
    "i915": ["i915-scalar"],
    "adreno": ["ir3-scalar"],
}

# Custom host constructor functions in src/isel/<pair>.lisp -> (fn_name, arity_kind)
# arity_kind: "isa" = (fn host-isa), "zero" = (fn), "a32" = (a32-host host-isa :a32)
HOST_CONSTRUCTORS: dict[str, tuple[str, str]] = {
    "a32": ("a32-host", "a32"),
    "t32": ("a32-host", "a32"),
    "t16": ("a32-host", "a32"),
    "agc": ("agc-host", "zero"),
    "alpha": ("alpha-host", "isa"),
    "beam": ("beam-host", "isa"),
    "cdc12": ("c12-host", "isa"),
    "c12": ("c12-host", "isa"),
    "cdc16": ("c16-host", "isa"),
    "c16": ("c16-host", "isa"),
    "cdc48": ("c48-host", "isa"),
    "c48": ("c48-host", "isa"),
    "cdc60": ("c60-host", "isa"),
    "c60": ("c60-host", "isa"),
    "cil": ("cil-host", "isa"),
    "clipper": ("clipper-host", "zero"),
    "f8": ("f8-host", "isa"),
    "saturn": ("hps-host", "isa"),
    "hps": ("hps-host", "isa"),
    "i4004": ("i4004-host", "isa"),
    "jvm": ("jvm-host", "isa"),
    "m6502": ("m65-host", "zero"),
    "m65": ("m65-host", "zero"),
    "m68k": ("m68k-host", "isa"),
    "mips": ("mips-host", "isa"),
    "pdp11": ("p11-host", "isa"),
    "p11": ("p11-host", "isa"),
    "prop1": ("prop1-host", "zero"),
    "sh": ("sh-host", "isa"),
    "usse": ("usse-host", "zero"),
}

PAIR_NAME_RE = re.compile(
    r"set\s*\(\s*XSPE_PAIR_NAME_([A-Za-z0-9_]+)\s+([^\s)]+)\s*\)",
    re.IGNORECASE,
)
DEFISA_RE = re.compile(r"\(\s*defisa\b", re.IGNORECASE)
DEFINSN_RE = re.compile(
    r"\(\s*(?:definsn|defop|define-insn|defx86|defi386|defa32|defa64|defsm|defia64|defjvm|defcil)\b",
    re.IGNORECASE,
)


# an instruction whose whole body is the core's (unsourced "why"): the last form of its DEFINSN
UNSOURCED_RE = re.compile(r'\(\s*unsourced\s+"(?:[^"\\]|\\.)*"\s*\)\s*\Z', re.IGNORECASE)
LISP_TOKEN_RE = re.compile(r'"(?:[^"\\]|\\.)*"|;[^\n]*|#\\.|[()]')


def count_unsourced(text: str) -> int:
    """The DEFINSN forms of Lisp TEXT whose last form is (unsourced "why"): no source says what they do."""
    n = 0
    for m in DEFINSN_RE.finditer(text):
        depth = 0
        for t in LISP_TOKEN_RE.finditer(text, m.start()):
            depth += {"(": 1, ")": -1}.get(t.group(), 0)
            if depth == 0:
                n += UNSOURCED_RE.search(text, m.end(), t.start()) is not None
                break
    return n


@dataclasses.dataclass(frozen=True)
class ISAInfo:
    name: str
    dir_name: str
    cmake_var: str
    pair_name: str
    kind: str         # "cpu" or "gpu"
    category: str     # "cpu", "mcu", "dsp", "vm", "gpu", "cmd"
    has_defisa: bool
    has_definsn: bool
    unsourced: int    # its DEFINSNs whose whole body is (unsourced "why"), in the text
    has_isel_host: bool
    has_cpuhost: bool
    models: tuple[str, ...]
    summary: str

    def to_dict(self) -> dict[str, Any]:
        return dataclasses.asdict(self)


def _read_readme_summary(isa_dir: Path) -> str:
    rm = isa_dir / "README.md"
    if not rm.is_file():
        return ""
    for line in rm.read_text(encoding="utf-8", errors="replace").splitlines():
        s = line.strip()
        if s and not s.startswith("<!--"):
            return s.lstrip("#").strip()
    return ""


def _classify_category(name: str, dir_name: str, summary: str) -> tuple[str, str]:
    """Return (kind, category) for an ISA."""
    for key in (name, dir_name):
        if key in GPU_SHADER_ISAS:
            return "gpu", "gpu"
        if key in GPU_CMD_ISAS:
            return "gpu", "cmd"
        if key in DSP_ISAS:
            return "cpu", "dsp"
        if key in VM_ISAS:
            return "cpu", "vm"
        if key in MCU_ISAS:
            return "cpu", "mcu"
    low = summary.lower()
    if any(w in low for w in ("gpu", "shader", "vulkan", "direct3d", "directx", "metal ", "graphics", "raster")):
        return "gpu", "gpu"
    if "dsp" in low:
        return "cpu", "dsp"
    if "virtual machine" in low or "bytecode" in low:
        return "cpu", "vm"
    if "microcontroller" in low or "mcu" in low:
        return "cpu", "mcu"
    return "cpu", "cpu"


def _scan_dir_declarations(isa_dir: Path) -> tuple[bool, bool, int]:
    """Whether any non-generated Lisp file in ISA_DIR defines defisa/definsn, and COUNT_UNSOURCED of every file."""
    has_defisa = False
    has_definsn = False
    unsourced = 0
    for p in isa_dir.rglob("*.lisp"):
        txt = p.read_text(encoding="utf-8", errors="replace")
        if "(unsourced " in txt:
            unsourced += count_unsourced(txt)
        if "/gen/" in p.as_posix():
            continue
        if not has_defisa and DEFISA_RE.search(txt):
            has_defisa = True
        if not has_definsn and DEFINSN_RE.search(txt):
            has_definsn = True
    return has_defisa, has_definsn, unsourced


def _find_models(isa_dir: Path, sub_dir: Path | None = None) -> tuple[str, ...]:
    mdir = (sub_dir or isa_dir) / "model"
    if not mdir.is_dir():
        return ()
    return tuple(sorted(p.stem for p in mdir.glob("*.lisp")))


def discover_isas(repo_root: Path = REPO_ROOT, *, include_sample: bool = False) -> list[ISAInfo]:
    """Discover every ISA in src/isa/ automatically."""
    isa_root = repo_root / "src" / "isa"
    isel_root = repo_root / "src" / "isel"
    if not isa_root.is_dir():
        return []

    isel_files = {p.stem.lower() for p in isel_root.glob("*.lisp")} if isel_root.is_dir() else set()
    out: list[ISAInfo] = []

    for d in sorted(isa_root.iterdir(), key=lambda p: p.name):
        if not d.is_dir():
            continue
        if d.name == "sample" and not include_sample:
            continue
        fc = d / "files.cmake"
        if not fc.is_file():
            continue

        fc_text = fc.read_text(encoding="utf-8", errors="replace")
        pair_names: dict[str, str] = {}
        for m in PAIR_NAME_RE.finditer(fc_text):
            val = m.group(2).strip()
            if not val.startswith("${"):
                pair_names[m.group(1).lower()] = val.lower()

        summary = _read_readme_summary(d)
        has_cpuhost = (d / "cpuhost.cmake").is_file()

        if d.name in UNIFIED_ISA_EXPANSIONS:
            for isa_name, cmake_var, pname, cat_override in UNIFIED_ISA_EXPANSIONS[d.name]:
                sub_dir = None
                if d.name == "arm":
                    sub_dir = d / ("a64" if isa_name == "a64" else "a32")
                elif d.name == "x86" and isa_name == "i386":
                    sub_dir = d / "ia32"
                scan_dir = sub_dir if (sub_dir and sub_dir.is_dir()) else d
                has_defisa, has_definsn, unsourced = _scan_dir_declarations(scan_dir)
                if d.name == "nvsass":
                    has_defisa = True
                    has_definsn = True
                if cat_override:
                    kind = "gpu" if cat_override in ("gpu", "cmd") else "cpu"
                    category = cat_override
                else:
                    kind, category = _classify_category(isa_name, d.name, summary)
                has_isel_host = (
                    pname in isel_files
                    or isa_name in isel_files
                    or isa_name in PREFERRED_HOST_KEYS
                    or isa_name in HOST_CONSTRUCTORS
                )
                sub_summary = _read_readme_summary(scan_dir) or summary
                out.append(ISAInfo(
                    name=isa_name,
                    dir_name=d.name,
                    cmake_var=cmake_var,
                    pair_name=pname,
                    kind=kind,
                    category=category,
                    has_defisa=has_defisa,
                    has_definsn=has_definsn,
                    unsourced=unsourced,
                    has_isel_host=has_isel_host,
                    has_cpuhost=has_cpuhost and isa_name in ("a32", "a64", "x86", "i386"),
                    models=_find_models(d, sub_dir),
                    summary=sub_summary,
                ))
        else:
            pname = pair_names.get(d.name.lower(), d.name.lower())
            has_defisa, has_definsn, unsourced = _scan_dir_declarations(d)
            kind, category = _classify_category(d.name, d.name, summary)
            has_isel_host = (
                pname in isel_files
                or d.name.lower() in isel_files
                or d.name.lower() in PREFERRED_HOST_KEYS
                or d.name.lower() in HOST_CONSTRUCTORS
            )
            out.append(ISAInfo(
                name=d.name,
                dir_name=d.name,
                cmake_var=f"XSPE_{d.name.upper()}",
                pair_name=pname,
                kind=kind,
                category=category,
                has_defisa=has_defisa,
                has_definsn=has_definsn,
                unsourced=unsourced,
                has_isel_host=has_isel_host,
                has_cpuhost=has_cpuhost,
                models=_find_models(d),
                summary=summary,
            ))

    out.sort(key=lambda x: x.name)
    return out


def match_patterns(name: str, patterns: list[str] | None) -> bool:
    if not patterns:
        return True
    return any(fnmatch.fnmatchcase(name, pat) for pat in patterns)


def parse_patterns(raw: str | None) -> list[str] | None:
    if not raw:
        return None
    pats = [p.strip() for p in raw.split(",") if p.strip()]
    return pats or None


def filter_isas(
    isas: list[ISAInfo],
    *,
    kind: str = "all",
    patterns: list[str] | None = None,
    only_host_layers: bool = False,
) -> list[ISAInfo]:
    out = []
    for isa in isas:
        if kind != "all":
            if kind in ("cpu", "gpu"):
                if isa.kind != kind:
                    continue
            elif isa.category != kind:
                continue
        if only_host_layers and not isa.has_isel_host:
            continue
        if not match_patterns(isa.name, patterns):
            continue
        out.append(isa)
    return out


def parse_shard(raw: str) -> tuple[int, int]:
    m = re.fullmatch(r"\s*(\d+)\s*/\s*(\d+)\s*", raw)
    if not m:
        raise ValueError(f"invalid --shard {raw!r}: expected K/N (1-indexed, e.g. 1/8)")
    k, n = int(m.group(1)), int(m.group(2))
    if n < 1 or k < 1 or k > n:
        raise ValueError(f"invalid --shard {raw!r}: require 1 <= K <= N")
    return k, n


def build_pairs(
    guests: list[ISAInfo],
    hosts: list[ISAInfo],
    *,
    include_self: bool = False,
    unordered: bool = False,
    shard: tuple[int, int] | None = None,
    limit: int | None = None,
) -> list[tuple[ISAInfo, ISAInfo]]:
    """Build deterministic list of (guest, host) pairs with optional sharding and limit."""
    pairs: list[tuple[ISAInfo, ISAInfo]] = []
    seen_unordered: set[tuple[str, str]] = set()
    for g in guests:
        for h in hosts:
            if not include_self and g.name == h.name:
                continue
            if unordered:
                key = (g.name, h.name) if g.name <= h.name else (h.name, g.name)
                if key in seen_unordered:
                    continue
                seen_unordered.add(key)
            pairs.append((g, h))

    if shard is not None:
        k, n = shard
        pairs = [p for idx, p in enumerate(pairs) if (idx % n) == (k - 1)]

    if limit is not None:
        if limit < 0:
            raise ValueError("--limit must be >= 0")
        pairs = pairs[:limit]

    return pairs


# ---- Embedded Lisp markers and sweep driver ---------------------------------

MARK_INIT_LISP = """\
;;;; sweep-init.lisp - snapshot core::*isas* before loading guest/host ISAs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :core)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *sweep-isas-before* nil)
  (defparameter *sweep-guest-isas* nil)
  (defparameter *sweep-host-isas* nil)
  (maphash (lambda (k v) (declare (ignore v)) (push k *sweep-isas-before*)) *isas*))
"""

MARK_GUEST_LISP = """\
;;;; sweep-mark-guest.lisp - record ISAs registered by guest files.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :core)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (let ((found nil))
    (maphash (lambda (k v)
               (declare (ignore v))
               (unless (member k *sweep-isas-before*)
                 (push k found)))
             *isas*)
    (setq *sweep-guest-isas* (nreverse found))
    (setq *sweep-isas-before* (append *sweep-guest-isas* *sweep-isas-before*))))
"""

MARK_HOST_LISP = """\
;;;; sweep-mark-host.lisp - record ISAs registered by host files.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :core)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (let ((found nil))
    (maphash (lambda (k v)
               (declare (ignore v))
               (unless (member k *sweep-isas-before*)
                 (push k found)))
             *isas*)
    (setq *sweep-host-isas* (if found (nreverse found) *sweep-guest-isas*))))
"""

SWEEP_DRIVER_LISP = """\
;;;; sweep-driver.lisp - generalized (guest -> host) autopair + memoize validation driver.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(let* ((guest-name (%setting "sweep-guest"))
       (host-name (%setting "sweep-host"))
       (host-keys-raw (%setting "sweep-host-keys"))
       (host-ctor-name (%setting "sweep-host-ctor"))
       (host-ctor-mode (%setting "sweep-host-ctor-mode"))
       (budget-str (%setting "sweep-budget"))
       (limit-str (%setting "sweep-limit"))
       (samples-str (%setting "sweep-samples"))
       (strategy-str (%setting "sweep-strategy"))
       (max-insns-str (%setting "sweep-max-insns"))
       (memo-check-str (%setting "sweep-memo-check"))
       (budget (if (and budget-str (> (length budget-str) 0)) (parse-integer budget-str) *auto-pair-budget*))
       (limit (if (and limit-str (> (length limit-str) 0)) (parse-integer limit-str) 30))
       (samples (if (and samples-str (> (length samples-str) 0)) (parse-integer samples-str) *auto-pair-samples*))
       (max-insns (if (and max-insns-str (> (length max-insns-str) 0)) (parse-integer max-insns-str) 0))
       (memo-check (not (and memo-check-str (string= memo-check-str "0"))))
       (strategy (cond ((and strategy-str (string-equal strategy-str "best")) :best)
                       ((and strategy-str (string-equal strategy-str "egraph")) :egraph)
                       (t :cover))))
  (labels ((split-csv (s)
             (let ((out nil) (start 0) (n (length s)))
               (loop for i from 0 to n
                     when (or (= i n) (char= (char s i) #\\,))
                       do (let ((part (subseq s start i)))
                            (when (> (length part) 0) (push part out))
                            (setq start (1+ i))))
               (nreverse out)))
           (pick-isa (target candidates)
             (let ((exact (find-if (lambda (sym) (string-equal (symbol-name sym) target)) candidates)))
               (or exact
                   (let ((best nil) (best-n -1))
                     (dolist (sym candidates best)
                       (let ((n (length (core:isa-insn-list sym))))
                         (when (> n best-n)
                           (setq best sym best-n n))))))))
           (resolve-host-table (host-isa)
             ;; 1. Registered *isel-hosts* key matching preferred host keys
             (let ((tbl nil) (src nil))
               (when (and host-keys-raw (> (length host-keys-raw) 0))
                 (dolist (kname (split-csv host-keys-raw))
                   (let* ((ksym (intern (string-upcase kname) :keyword))
                          (hit (assoc ksym *isel-hosts*)))
                     (when (and hit (not tbl))
                       (setq tbl (cdr hit) src (format nil "isel-host:~(~A~)" ksym))))))
               ;; 2. Custom *-host constructor in :isel
               (when (and (not tbl) host-ctor-name (> (length host-ctor-name) 0))
                 (let ((fn (find-symbol (string-upcase host-ctor-name) :isel)))
                   (when (and fn (fboundp fn))
                     (cond ((string= host-ctor-mode "zero")
                            (setq tbl (funcall (symbol-function fn))
                                  src (format nil "ctor:~(~A~)" fn)))
                           ((and (string= host-ctor-mode "a32") host-isa)
                            (setq tbl (funcall (symbol-function fn) host-isa :a32)
                                  src (format nil "ctor:~(~A~)" fn)))
                           (host-isa
                            (setq tbl (funcall (symbol-function fn) host-isa)
                                  src (format nil "ctor:~(~A~)" fn)))))))
               ;; 3. Automatic generalized DEFINSN host via insn-host
               (when (and (not tbl) host-isa (> (length (core:isa-insn-list host-isa)) 0))
                 (let* ((info (core:find-isa host-isa))
                        (endian (or (and info (core::isa-endian info)) :le))
                        (ord (if (eq endian :big) :be :le))
                        (w (or (host-gpr-width host-isa) 64))
                        (aw (min 64 (max 16 w))))
                   (setq tbl (insn-host host-isa
                                        :memory (list :order ord :read 'le-mem :write 'le-store
                                                      :address-width aw))
                         src "insn-host")))
               (values tbl src))))
    (let* ((guest-isa (pick-isa guest-name core::*sweep-guest-isas*))
           (host-isa (pick-isa host-name
                               (or core::*sweep-host-isas*
                                   (and (string-equal guest-name host-name) core::*sweep-guest-isas*)))))
      (unless (and guest-isa (> (length (core:isa-insn-list guest-isa)) 0))
        (format t "SWEEP_META guest_isa=~A guest_insns=0 host_isa=~A host_source=none host_tiles=0~%"
                (or guest-isa "none") (or host-isa "none"))
        (format t "SWEEP_STATUS no_definsn_guest~%")
        (return-from nil nil))
      (let* ((all-insns (core:isa-insn-list guest-isa))
             (all-names (mapcar #'core:insn-name all-insns))
             (todo-names (if (and (> max-insns 0) (< max-insns (length all-names)))
                             (subseq all-names 0 max-insns)
                             all-names)))
        (multiple-value-bind (host-tbl host-src) (resolve-host-table host-isa)
          (unless host-tbl
            (format t "SWEEP_META guest_isa=~S guest_insns=~D host_isa=~A host_source=none host_tiles=0~%"
                    guest-isa (length todo-names) (or host-isa "none"))
            (format t "SWEEP_STATUS no_host_table~%")
            (return-from nil nil))
          (let* ((tiles-fn (host-entry host-tbl :tiles nil))
                 (tile-count (if tiles-fn (length (funcall tiles-fn)) 0)))
            (format t "SWEEP_META guest_isa=~S guest_insns=~D host_isa=~A host_source=~A host_tiles=~D~%"
                    guest-isa (length todo-names) (or host-isa "none") host-src tile-count)
            (when (= tile-count 0)
              (format t "SWEEP_STATUS no_host_tiles~%")
              (return-from nil nil))
            (let ((*auto-pair-budget* budget)
                  (*auto-pair-limit* limit)
                  (*auto-pair-samples* samples))
              (multiple-value-bind (plans refusals)
                  (guest-plans guest-isa host-tbl
                               :names (if (= (length todo-names) (length all-names)) nil todo-names)
                               :strategy strategy
                               :limit limit)
                (let* ((total (length todo-names))
                       (partial (count-if (lambda (r) (eql 0 (search "partial: " (second r)))) refusals))
                       (trivial-names (loop for r in refusals
                                            when (eql 0 (search "trivial: " (second r)))
                                              collect (first r)))
                       (real-plans (remove-if (lambda (p) (member (first p) trivial-names)) plans))
                       (warned (count-if (lambda (r) (eql 0 (search "warning: " (second r)))) refusals))
                       (real-variants (reduce #'+ real-plans :key (lambda (p) (length (cdr p))) :initial-value 0))
                       (all-variants (reduce #'+ plans :key (lambda (p) (length (cdr p))) :initial-value 0))
                       (triv-variants (- all-variants real-variants))
                       (refused-only (- (length refusals) partial (length trivial-names) warned)))
                  (print-auto-pair (format nil "~A -> ~A" guest-name host-name) guest-isa plans refusals)
                  (format t "SWEEP_COUNTS total=~D proved=~D variants=~D partial=~D trivial=~D trivial_variants=~D refused=~D warned=~D~%"
                          total (length real-plans) real-variants partial (length trivial-names)
                          triv-variants refused-only warned)
                  (format t "SWEEP_PROVED~{ ~(~A~)~}~%" (mapcar #'first real-plans))
                  (dolist (r refusals)
                    (format t "SWEEP_REFUSAL ~(~A~)~C~A~%" (first r) #\\Tab (second r)))
                  (if (and memo-check plans)
                      (let* ((mres (core:worker-map
                                     (lambda (p)
                                       (let* ((txt (core::search-cache-text (list p)))
                                              (back (core::search-cache-plans txt)))
                                         (if (core::same-plans-p back (list p))
                                             (list :memo-ok (first p))
                                             (list :memo-fail (first p)
                                                   "plan did not read back identically (same-plans-p mismatch)"))))
                                     plans
                                     :what "sweep memoize check"
                                     :name #'first
                                     :limit limit
                                     :failed (lambda (p msg) (list :memo-fail (first p) msg))))
                             (mok (count-if (lambda (x) (eq (first x) :memo-ok)) mres))
                             (mfails (remove-if-not (lambda (x) (eq (first x) :memo-fail)) mres)))
                        (dolist (mf mfails)
                          (format t "SWEEP_MEMO_FAIL ~(~A~)~C~A~%" (second mf) #\\Tab (third mf)))
                        (format t "SWEEP_MEMO_SUMMARY checked=~D ok=~D failed=~D~%"
                                (length mres) mok (length mfails)))
                      (format t "SWEEP_MEMO_SUMMARY checked=0 ok=0 failed=0~%"))
                  (format t "SWEEP_STATUS ok~%"))))))))))
"""


# ---- CMake-backed file-list resolver ----------------------------------------

class FileListResolver:
    """Resolve exact Lisp load lists for XSPE_CORE, XSPE_ISEL_CORE, ISAs, and host layers."""

    def __init__(self, repo_root: Path = REPO_ROOT):
        self.repo_root = repo_root.resolve()
        self._tmpdir_obj: tempfile.TemporaryDirectory[str] | None = None
        self.tmpdir: Path | None = None
        self.core_files: list[str] = []
        self.isel_core_files: list[str] = []
        self.isa_files: dict[str, list[str]] = {}
        self.isel_host_files: dict[str, list[str]] = {}
        self.marker_init: Path | None = None
        self.marker_guest: Path | None = None
        self.marker_host: Path | None = None
        self.driver_lisp: Path | None = None
        self._initialized = False

    def __enter__(self) -> "FileListResolver":
        self.ensure_ready()
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()

    def close(self) -> None:
        if self._tmpdir_obj is not None:
            self._tmpdir_obj.cleanup()
            self._tmpdir_obj = None
            self.tmpdir = None
        self._initialized = False

    def ensure_ready(self) -> None:
        if self._initialized:
            return
        self._tmpdir_obj = tempfile.TemporaryDirectory(prefix="xspe-isa-sweep-")
        self.tmpdir = Path(self._tmpdir_obj.name)
        self.marker_init = self.tmpdir / "sweep-init.lisp"
        self.marker_guest = self.tmpdir / "sweep-mark-guest.lisp"
        self.marker_host = self.tmpdir / "sweep-mark-host.lisp"
        self.driver_lisp = self.tmpdir / "sweep-driver.lisp"
        self.marker_init.write_text(MARK_INIT_LISP, encoding="utf-8")
        self.marker_guest.write_text(MARK_GUEST_LISP, encoding="utf-8")
        self.marker_host.write_text(MARK_HOST_LISP, encoding="utf-8")
        self.driver_lisp.write_text(SWEEP_DRIVER_LISP, encoding="utf-8")

        gen_dir = self.tmpdir / "gen"
        gen_dir.mkdir(parents=True, exist_ok=True)
        self._resolve_via_cmake(gen_dir)
        self._initialized = True

    def _extract_core_cmake_block(self) -> str:
        """Extract the XSPE_CORE block from src/files.cmake verbatim."""
        fc = self.repo_root / "src" / "files.cmake"
        text = fc.read_text(encoding="utf-8", errors="replace")
        start = text.find("set(XSPE_LISP\n")
        end = text.find("set(XSPE_CORE ${XSPE_LISP})", start)
        if start < 0 or end < 0:
            raise RuntimeError("could not locate XSPE_CORE block in src/files.cmake")
        block = text[start:end + len("set(XSPE_CORE ${XSPE_LISP})")]
        src_dir = (self.repo_root / "src").as_posix()
        return block.replace("${CMAKE_CURRENT_LIST_DIR}", src_dir)

    def _resolve_via_cmake(self, gen_dir: Path) -> None:
        assert self.tmpdir is not None
        cmake_bin = shutil.which("cmake")
        if not cmake_bin:
            raise RuntimeError("cmake not found in PATH; required to resolve src/isa/*/files.cmake")

        core_block = self._extract_core_cmake_block()
        repo_posix = self.repo_root.as_posix()
        tmp_posix = self.tmpdir.as_posix()
        gen_posix = gen_dir.as_posix()

        probe = self.tmpdir / "resolve-all.cmake"
        probe.write_text(
            f"""\
set(PROJECT_SOURCE_DIR "{repo_posix}")
set(PROJECT_BINARY_DIR "{tmp_posix}")
set(CMAKE_BINARY_DIR "{tmp_posix}")
set(CMAKE_CURRENT_BINARY_DIR "{tmp_posix}")
set(XSPE_GEN_DIR "{gen_posix}")
set(XSPE_FLOAT_MODEL "exact")
set(XSPE_HOST "x86")
set(XSPE_HOST_COST_CPU "generic")
set(XSPE_HOST_COST_GPU "generic")
set(XSPE_HOST_CPU_LISP "{repo_posix}/src/isa/x86/hostall.lisp")
set(XSPE_GUESTS "")
set(XSPE_GPU "vk")
set(XSPE_GPU_ISAS "spirv;vk")
set(XSPE_WITH_EXPLORE OFF)
set(XSPE_CORE_FMODEL_EXACT "{repo_posix}/src/core/fmodelexact.lisp")
set(XSPE_CORE_FMODEL_UNSAFE "{repo_posix}/src/core/fmodelunsafe.lisp")
set(XSPE_CORE_GRV "")
set(xspe_cpu_hosts a64 a32 i386 ppc rv64 x86)
macro(set_property)
endmacro()
{core_block}
include("{repo_posix}/cmake/models.cmake")
file(GLOB _isa_fcs RELATIVE "{repo_posix}/src/isa" "{repo_posix}/src/isa/*/files.cmake")
list(SORT _isa_fcs)
set(XSPE_ISAS)
foreach(_f ${{_isa_fcs}})
    get_filename_component(_isa "${{_f}}" DIRECTORY)
    list(APPEND XSPE_ISAS "${{_isa}}")
    set(XSPE_LISP)
    include("{repo_posix}/src/isa/${{_isa}}/files.cmake")
    string(TOUPPER "${{_isa}}" _ISA)
    set(XSPE_${{_ISA}} ${{XSPE_LISP}})
endforeach()
include("{repo_posix}/src/isel/files.cmake")

function(_emit_list tag)
    set(_vals ${{ARGN}})
    string(JOIN "|" _joined ${{_vals}})
    message(STATUS "LIST|${{tag}}|${{_joined}}")
endfunction()

_emit_list("XSPE_CORE" ${{XSPE_CORE}})
_emit_list("XSPE_ISEL_CORE" ${{XSPE_ISEL_CORE}})
foreach(_isa ${{XSPE_ISAS}})
    string(TOUPPER "${{_isa}}" _ISA)
    _emit_list("ISA:XSPE_${{_ISA}}" ${{XSPE_${{_ISA}}}})
endforeach()
foreach(_sub XSPE_A32 XSPE_A64 XSPE_I386 XSPE_NVSASS_SM53 XSPE_NVSASS_SM86 XSPE_NVSASS_SM89)
    _emit_list("ISA:${{_sub}}" ${{${{_sub}}}})
endforeach()
get_cmake_property(_all_vars VARIABLES)
foreach(_v ${{_all_vars}})
    if(_v MATCHES "^XSPE_ISEL_[A-Z0-9_]+$")
        _emit_list("ISEL:${{_v}}" ${{${{_v}}}})
    endif()
endforeach()
""",
            encoding="utf-8",
        )
        proc = subprocess.run([cmake_bin, "-P", str(probe)], capture_output=True, text=True, check=False)
        if proc.returncode != 0:
            raise RuntimeError(
                f"cmake -P file-list resolution failed (rc={proc.returncode}):\n{proc.stderr.strip()}"
            )

        for line in proc.stdout.splitlines():
            if not line.startswith("-- LIST|"):
                continue
            rest = line[len("-- LIST|"):]
            parts = rest.split("|", 1)
            tag = parts[0]
            items = [x for x in (parts[1].split("|") if len(parts) > 1 and parts[1] else []) if x]
            if tag == "XSPE_CORE":
                self.core_files = items
            elif tag == "XSPE_ISEL_CORE":
                self.isel_core_files = items
            elif tag.startswith("ISA:"):
                self.isa_files[tag[4:]] = items
            elif tag.startswith("ISEL:"):
                self.isel_host_files[tag[5:]] = items

    def get_isa_files(self, isa: ISAInfo, *, as_host: bool = False) -> list[str]:
        files = list(self.isa_files.get(isa.cmake_var, ()))
        if as_host and isa.name == "i386":
            # Ensure IA-32 host cost tables are loaded when i386 acts as a host.
            p6 = str(self.repo_root / "src" / "isa" / "x86" / "ia32" / "cost" / "p6.lisp")
            cost = str(self.repo_root / "src" / "isa" / "x86" / "ia32" / "cost.lisp")
            for extra in (p6, cost):
                if extra not in files and Path(extra).is_file():
                    files.append(extra)
        return files

    def get_host_isel_files(self, host: ISAInfo) -> list[str]:
        candidates = [
            f"XSPE_ISEL_{host.pair_name.upper()}",
            f"XSPE_ISEL_{host.name.upper()}",
            f"XSPE_ISEL_{host.dir_name.upper()}",
        ]
        for key in candidates:
            if key in self.isel_host_files and self.isel_host_files[key]:
                return list(self.isel_host_files[key])
        # Direct check for single-file host layer src/isel/<pair_name>.lisp
        for stem in (host.pair_name, host.name):
            p = self.repo_root / "src" / "isel" / f"{stem}.lisp"
            if p.is_file():
                return [str(p)]
        return []

    def get_guest_isel_files(self, guest: ISAInfo) -> list[str]:
        for stem in (guest.pair_name, guest.name, guest.dir_name):
            if stem in SAFE_GUEST_LAYERS:
                p = self.repo_root / "src" / "isel" / f"guest-{stem}.lisp"
                if p.is_file():
                    return [str(p)]
        return []

    def build_pair_command(
        self,
        ctil_path: Path,
        guest: ISAInfo,
        host: ISAInfo,
        *,
        ctil_workers: int = 1,
        budget: int | None = None,
        insn_limit: int = 30,
        samples: int = 8,
        strategy: str = "cover",
        max_insns: int = 0,
        memo_check: bool = True,
        search_cache: str | None = None,
        ctil_cache: str | None = None,
        gpu_cal: str | None = None,
    ) -> list[str]:
        """Build the exact ctil --eval command for one (guest -> host) pair."""
        self.ensure_ready()
        assert self.marker_init and self.marker_guest and self.marker_host and self.driver_lisp

        cmd: list[str] = [str(ctil_path), "--workers", str(max(1, ctil_workers))]
        if ctil_cache:
            cmd.extend(["--cache", ctil_cache])
        if gpu_cal:
            cmd.extend(["--gpu-cal", gpu_cal])
        cmd.append("--eval")

        # Settings consumed by sweep-driver.lisp
        host_keys = PREFERRED_HOST_KEYS.get(host.name) or PREFERRED_HOST_KEYS.get(host.pair_name) or [host.pair_name, host.name]
        ctor = HOST_CONSTRUCTORS.get(host.name) or HOST_CONSTRUCTORS.get(host.pair_name)

        settings = [
            ("sweep-guest", guest.name),
            ("sweep-host", host.name),
            ("sweep-host-keys", ",".join(dict.fromkeys(host_keys))),
            ("sweep-host-ctor", ctor[0] if ctor else ""),
            ("sweep-host-ctor-mode", ctor[1] if ctor else ""),
            ("sweep-limit", str(insn_limit)),
            ("sweep-samples", str(samples)),
            ("sweep-strategy", strategy),
            ("sweep-max-insns", str(max_insns)),
            ("sweep-memo-check", "1" if memo_check else "0"),
        ]
        if budget is not None:
            settings.append(("sweep-budget", str(budget)))
        if search_cache:
            settings.append(("search-cache", search_cache))

        for k, v in settings:
            cmd.extend(["--set", f"{k}={v}"])

        # Ordered, deduplicated Lisp load list (keeping markers at exact boundaries)
        seen: set[str] = set()

        def add_unique(paths: Iterable[str]) -> None:
            for p in paths:
                if p not in seen:
                    seen.add(p)
                    cmd.append(p)

        add_unique(self.core_files)
        cmd.append(str(self.marker_init))
        add_unique(self.get_isa_files(guest, as_host=False))
        cmd.append(str(self.marker_guest))
        add_unique(self.get_isa_files(host, as_host=True))
        cmd.append(str(self.marker_host))
        add_unique(self.isel_core_files)
        add_unique(self.get_guest_isel_files(guest))
        add_unique(self.get_host_isel_files(host))
        cmd.append(str(self.driver_lisp))
        return cmd


# ---- Refusal classification & output parsing --------------------------------

AUTO_PAIR_SUMMARY_RE = re.compile(
    r":\s*(\d+)\s+of\s+(\d+)\s+instructions(?:\s+\(\d+\s+in\s+all\))?\s+with\s+a\s+proved\s+plan\s+"
    r"\((\d+)\s+variants\),\s+(\d+)\s+of\s+them\s+partial;\s+"
    r"(\d+)\s+with\s+only\s+plans\s+that\s+write\s+nothing\s+\((\d+)\s+variants\);\s+"
    r"(\d+)\s+refused"
)
AUTO_PAIR_REASON_RE = re.compile(r"^\s{2}(\d+)\s+(.+):\s+(.+?)\s*$")
SWEEP_KV_RE = re.compile(r"([a-zA-Z0-9_]+)=([^\s]+)")

TRAP_OR_SYS_INSN_RE = re.compile(
    r"^(?:svc|hvc|smc|brk|hlt|udf|ud[0-9]|int|int3|into|syscall|sysret|sysenter|sysexit|"
    r"ecall|ebreak|break|trap|tge|tlt|teq|tne|sc|tw|twi|td|tdi|halt|stop|reset|wait|"
    r"wfi|wfe|sev|sevl|yield|nop|fence|dmb|dsb|isb|sync|isync|eieio|mrs|msr|mfspr|mtspr|"
    r"csrr.*|eret|reti|iret|rfe|rti|swi|bkpt|ill|illegal)(?:[._-].*)?$",
    re.IGNORECASE,
)


def classify_refusal_reason(reason: str) -> str:
    """Cluster a raw solver refusal reason into a canonical missing-feature category."""
    low = reason.lower().strip()
    if any(k in low for k in (
        "search cache cannot keep", "do not read back", "did not read back",
        "same-plans-p", "memoiz", "memo fail", "not readable", "print-readably",
    )):
        return "memoize_failure"
    if "container is full" in low:
        return "container_full"
    if "past the effort budget" in low:
        return "effort_budget"
    if low.startswith("warning:"):
        return "warning_unsampled"
    if ":wider-than-host" in low or "wider than host" in low:
        return "wider_than_host"
    if "unsourced: " in low:
        return "partial_unsourced" if low.startswith("partial:") else "unsourced"
    if low.startswith("trivial:"):
        inner = low[len("trivial:"):].strip()
        if "no covering" in inner:
            return "trivial_missing_tile"
        if "not proved:" in inner:
            if "refuted" in inner:
                return "trivial_sat_refuted"
            if "unsupported" in inner:
                return "trivial_sat_unsupported"
            return "trivial_not_proved"
        return "trivial_write"
    if low.startswith("partial:"):
        inner = low[len("partial:"):].strip()
        if "no covering" in inner:
            return "partial_missing_tile"
        if "not proved" in inner:
            return "partial_not_proved"
        return "partial_coverage"
    if "a sample disagrees" in low:
        return "sample_mismatch"
    if "unsatisfiable guard" in low:
        return "unsatisfiable_guard"
    if "not proved:" in low:
        if "refuted" in low:
            return "sat_refuted"
        if "unsupported" in low:
            return "sat_unsupported"
        return "sat_unknown_or_timeout"
    if "ran past" in low or "timed out" in low or "timeout" in low:
        return "timeout"
    if "shift by a register count" in low:
        return "register_count_shift"
    if "no covering" in low:
        return "missing_host_tile"
    if "no case:" in low or "takes none of its effects" in low:
        if "two or more calls" in low:
            return "multi_call_effect"
        if "two or more stores" in low:
            return "multi_store_effect"
        if "branch" in low or "jump" in low or "control" in low:
            return "unsupported_control_flow"
        if "width" in low or "wide" in low or "limb" in low:
            return "width_or_type_mismatch"
        return "unsupported_effect_or_trap"
    if any(k in low for k in ("width", "wide", "limb", "narrow", "vector", "float", "ieee")):
        return "width_or_type_mismatch"
    if any(k in low for k in ("flag", "register", "alias", "slot")):
        return "flag_or_reg_mismatch"
    if any(k in low for k in ("error", "undefined", "no host table", "unknown isa")):
        return "load_or_compile_error"
    return "other"


def is_trap_or_system_refusal(insn: str, reason: str) -> bool:
    """Heuristic distinguishing non-computational trap/system instructions from computational ones."""
    low = reason.lower()
    if "no case:" in low or "takes none of its effects" in low:
        if TRAP_OR_SYS_INSN_RE.match(insn):
            return True
        if any(k in low for k in ("trap", "raise", "halt", "system", "exception", "privileged")):
            return True
    return False


def _parse_kv_line(line: str) -> dict[str, str]:
    return {m.group(1): m.group(2) for m in SWEEP_KV_RE.finditer(line)}


def parse_pair_output(
    guest: str,
    host: str,
    stdout: str,
    stderr: str,
    exit_code: int,
    elapsed_s: float,
    *,
    timed_out: bool = False,
) -> dict[str, Any]:
    """Parse structured SWEEP_* or raw print-auto-pair output into a JSON-ready record."""
    rec: dict[str, Any] = {
        "guest": guest,
        "host": host,
        "guest_isa": None,
        "host_isa": None,
        "host_source": None,
        "host_tiles": 0,
        "status": "timeout" if timed_out else "error",
        "elapsed_s": round(elapsed_s, 3),
        "exit_code": exit_code,
        "total_insns": 0,
        "proved_insns": 0,
        "proved_variants": 0,
        "partial_insns": 0,
        "trivial_insns": 0,
        "trivial_variants": 0,
        "refused_insns": 0,
        "warned_insns": 0,
        "non_trap_total": 0,
        "non_trap_proved": 0,
        "coverage_pct": 0.0,
        "non_trap_coverage_pct": 0.0,
        "memoize_checked": 0,
        "memoize_ok": 0,
        "memoize_failed_count": 0,
        "memoize_failures": [],
        "refusal_reasons": {},
        "refusal_clusters": {},
        "refused_details": [],
        "error": None,
    }

    saw_sweep_counts = False
    saw_sweep_refusals = False
    saw_sweep_status = False
    refused_details: list[dict[str, Any]] = []
    memoize_failures: list[dict[str, str]] = []
    memo_seen: set[tuple[str, str]] = set()

    def add_memo_fail(insn: str, reason: str) -> None:
        key = (insn, reason)
        if key not in memo_seen:
            memo_seen.add(key)
            memoize_failures.append({"insn": insn, "reason": reason})

    for line in stdout.splitlines():
        if line.startswith("SWEEP_META "):
            kv = _parse_kv_line(line[len("SWEEP_META "):])
            rec["guest_isa"] = None if kv.get("guest_isa") == "none" else kv.get("guest_isa")
            rec["host_isa"] = None if kv.get("host_isa") == "none" else kv.get("host_isa")
            rec["host_source"] = kv.get("host_source")
            if "guest_insns" in kv and kv["guest_insns"].isdigit():
                rec["total_insns"] = int(kv["guest_insns"])
            if "host_tiles" in kv and kv["host_tiles"].isdigit():
                rec["host_tiles"] = int(kv["host_tiles"])
        elif line.startswith("SWEEP_COUNTS "):
            saw_sweep_counts = True
            kv = _parse_kv_line(line[len("SWEEP_COUNTS "):])
            rec["total_insns"] = int(kv.get("total", 0))
            rec["proved_insns"] = int(kv.get("proved", 0))
            rec["proved_variants"] = int(kv.get("variants", 0))
            rec["partial_insns"] = int(kv.get("partial", 0))
            rec["trivial_insns"] = int(kv.get("trivial", 0))
            rec["trivial_variants"] = int(kv.get("trivial_variants", 0))
            rec["refused_insns"] = int(kv.get("refused", 0))
            rec["warned_insns"] = int(kv.get("warned", 0))
        elif line.startswith("SWEEP_REFUSAL "):
            saw_sweep_refusals = True
            payload = line[len("SWEEP_REFUSAL "):]
            if "\t" in payload:
                insn, reason = payload.split("\t", 1)
            else:
                parts = payload.split(None, 1)
                insn = parts[0] if parts else "?"
                reason = parts[1] if len(parts) > 1 else ""
            insn = insn.strip()
            reason = reason.strip()
            cluster = classify_refusal_reason(reason)
            refused_details.append({
                "insn": insn,
                "reason": reason,
                "cluster": cluster,
                "is_trap_or_sys": is_trap_or_system_refusal(insn, reason),
            })
            if cluster == "memoize_failure":
                add_memo_fail(insn, reason)
        elif line.startswith("SWEEP_MEMO_FAIL "):
            payload = line[len("SWEEP_MEMO_FAIL "):]
            if "\t" in payload:
                insn, reason = payload.split("\t", 1)
            else:
                parts = payload.split(None, 1)
                insn = parts[0] if parts else "?"
                reason = parts[1] if len(parts) > 1 else "memoize failure"
            add_memo_fail(insn.strip(), reason.strip())
        elif line.startswith("SWEEP_MEMO_SUMMARY "):
            kv = _parse_kv_line(line[len("SWEEP_MEMO_SUMMARY "):])
            rec["memoize_checked"] = int(kv.get("checked", 0))
            rec["memoize_ok"] = int(kv.get("ok", 0))
            rec["memoize_failed_count"] = int(kv.get("failed", 0))
        elif line.startswith("SWEEP_STATUS "):
            saw_sweep_status = True
            rec["status"] = line[len("SWEEP_STATUS "):].strip()

    # Fallback parser for raw print-auto-pair transcripts without SWEEP_* lines
    if not saw_sweep_counts:
        for line in stdout.splitlines():
            m = AUTO_PAIR_SUMMARY_RE.search(line)
            if m:
                rec["proved_insns"] = int(m.group(1))
                rec["total_insns"] = int(m.group(2))
                rec["proved_variants"] = int(m.group(3))
                rec["partial_insns"] = int(m.group(4))
                rec["trivial_insns"] = int(m.group(5))
                rec["trivial_variants"] = int(m.group(6))
                rec["refused_insns"] = int(m.group(7))
                if not saw_sweep_status and not timed_out and exit_code == 0:
                    rec["status"] = "ok"
                break

    if not saw_sweep_refusals:
        for line in stdout.splitlines():
            m = AUTO_PAIR_REASON_RE.match(line)
            if m:
                reason = m.group(2).strip()
                insns = m.group(3).split()
                cluster = classify_refusal_reason(reason)
                for insn in insns:
                    refused_details.append({
                        "insn": insn,
                        "reason": reason,
                        "cluster": cluster,
                        "is_trap_or_sys": is_trap_or_system_refusal(insn, reason),
                    })
                    if cluster == "memoize_failure":
                        add_memo_fail(insn, reason)

    # Scan combined output for global memoize/search-cache failures (e.g. auto-pair-plans error)
    combined_err = "\n".join(x for x in (stderr, stdout) if x)
    for line in combined_err.splitlines():
        low = line.lower()
        if any(tok in low for tok in (
            "search cache cannot keep them",
            "do not read back as they print",
            "did not read back",
            "memoize fail",
        )):
            if not line.startswith(("SWEEP_MEMO_FAIL ", "SWEEP_REFUSAL ")):
                add_memo_fail("*", line.strip()[:240])

    # Aggregate refusal histograms
    reason_counts: collections.Counter[str] = collections.Counter()
    cluster_counts: collections.Counter[str] = collections.Counter()
    trap_refused_insns: set[str] = set()
    for d in refused_details:
        reason_counts[d["reason"]] += 1
        cluster_counts[d["cluster"]] += 1
        if d["is_trap_or_sys"] and not d["reason"].startswith(("partial:", "warning:")):
            trap_refused_insns.add(d["insn"])

    rec["refusal_reasons"] = dict(reason_counts.most_common())
    rec["refusal_clusters"] = dict(cluster_counts.most_common())
    rec["refused_details"] = refused_details
    rec["memoize_failures"] = memoize_failures
    if len(memoize_failures) > rec["memoize_failed_count"]:
        rec["memoize_failed_count"] = len(memoize_failures)

    total = rec["total_insns"]
    proved = rec["proved_insns"]
    rec["coverage_pct"] = round((100.0 * proved / total), 2) if total > 0 else 0.0
    non_trap_total = max(proved, total - len(trap_refused_insns))
    rec["non_trap_total"] = non_trap_total
    rec["non_trap_proved"] = proved
    rec["non_trap_coverage_pct"] = round((100.0 * proved / non_trap_total), 2) if non_trap_total > 0 else 0.0

    # Diagnostics on failure / timeout
    if timed_out:
        rec["status"] = "timeout"
        rec["error"] = f"pair timed out after {elapsed_s:.1f}s"
    elif exit_code != 0 and rec["status"] not in ("no_definsn_guest", "no_host_table", "no_host_tiles"):
        rec["status"] = "crash" if exit_code < 0 else "error"
        err_lines = [l.strip() for l in stderr.splitlines() if l.strip()]
        if not err_lines:
            err_lines = [l.strip() for l in stdout.splitlines() if l.strip()]
        tail = " | ".join(err_lines[-3:]) if err_lines else f"exit code {exit_code}"
        rec["error"] = tail[:400]

    return rec


# ---- Execution & JSONL checkpointing ----------------------------------------

def auto_detect_ctil(repo_root: Path = REPO_ROOT) -> Path | None:
    candidates = [
        repo_root / "build" / "tools" / "ctil" / "ctil",
        repo_root / "build" / "ctil",
    ]
    for bdir in sorted(repo_root.glob("build-*")):
        if bdir.is_dir():
            candidates.append(bdir / "tools" / "ctil" / "ctil")
            candidates.append(bdir / "ctil")
    for c in candidates:
        if c.is_file() and os.access(c, os.X_OK):
            return c
    found = shutil.which("ctil")
    return Path(found) if found else None


def load_jsonl_state(path: Path) -> dict[tuple[str, str], dict[str, Any]]:
    """Load existing JSONL sweep results keyed by (guest, host); later lines win."""
    records: dict[tuple[str, str], dict[str, Any]] = {}
    if not path.is_file():
        return records
    with path.open("r", encoding="utf-8", errors="replace") as fh:
        for lineno, line in enumerate(fh, 1):
            s = line.strip()
            if not s:
                continue
            try:
                obj = json.loads(s)
            except json.JSONDecodeError as exc:
                print(f"isa-sweep: warning: skipping malformed JSONL line {lineno} in {path}: {exc}", file=sys.stderr)
                continue
            g = obj.get("guest")
            h = obj.get("host")
            if isinstance(g, str) and isinstance(h, str):
                records[(g, h)] = obj
    return records


def run_one_pair(
    resolver: FileListResolver,
    ctil_path: Path,
    guest: ISAInfo,
    host: ISAInfo,
    *,
    timeout: float = 120.0,
    ctil_workers: int = 1,
    budget: int | None = None,
    insn_limit: int = 30,
    samples: int = 8,
    strategy: str = "cover",
    max_insns: int = 0,
    memo_check: bool = True,
    search_cache: str | None = None,
    ctil_cache: str | None = None,
    gpu_cal: str | None = None,
) -> dict[str, Any]:
    cmd = resolver.build_pair_command(
        ctil_path,
        guest,
        host,
        ctil_workers=ctil_workers,
        budget=budget,
        insn_limit=insn_limit,
        samples=samples,
        strategy=strategy,
        max_insns=max_insns,
        memo_check=memo_check,
        search_cache=search_cache,
        ctil_cache=ctil_cache,
        gpu_cal=gpu_cal,
    )
    t0 = time.monotonic()
    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        elapsed = time.monotonic() - t0
        return parse_pair_output(
            guest.name,
            host.name,
            proc.stdout,
            proc.stderr,
            proc.returncode,
            elapsed,
            timed_out=False,
        )
    except subprocess.TimeoutExpired as exc:
        elapsed = time.monotonic() - t0
        out = exc.stdout.decode("utf-8", errors="replace") if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        err = exc.stderr.decode("utf-8", errors="replace") if isinstance(exc.stderr, bytes) else (exc.stderr or "")
        return parse_pair_output(
            guest.name,
            host.name,
            out,
            err,
            -1,
            elapsed,
            timed_out=True,
        )


# ---- Aggregation & report generation ----------------------------------------

def aggregate_results(records: list[dict[str, Any]], *, top_missing: int = 20) -> dict[str, Any]:
    """Compute global summary, per-guest/per-host leaderboards, refusal clusters, and memoize failures."""
    status_counts: collections.Counter[str] = collections.Counter()
    cluster_insn_counts: collections.Counter[str] = collections.Counter()
    cluster_pair_sets: dict[str, set[tuple[str, str]]] = collections.defaultdict(set)
    cluster_examples: dict[str, list[str]] = collections.defaultdict(list)
    reason_insn_counts: collections.Counter[str] = collections.Counter()
    reason_pair_sets: dict[str, set[tuple[str, str]]] = collections.defaultdict(set)
    reason_sample_insns: dict[str, list[str]] = collections.defaultdict(list)

    guest_stats: dict[str, dict[str, Any]] = {}
    host_stats: dict[str, dict[str, Any]] = {}
    memoize_table: list[dict[str, Any]] = []
    memoize_by_pair: collections.Counter[tuple[str, str]] = collections.Counter()
    problem_pairs: list[dict[str, Any]] = []

    total_insns_all = 0
    proved_insns_all = 0
    non_trap_total_all = 0
    non_trap_proved_all = 0
    ok_covs: list[float] = []
    ok_nontrap_covs: list[float] = []
    total_elapsed = 0.0

    for rec in records:
        g = rec["guest"]
        h = rec["host"]
        st = rec.get("status", "error")
        status_counts[st] += 1
        total_elapsed += float(rec.get("elapsed_s", 0.0))

        gs = guest_stats.setdefault(g, {
            "isa": g, "pairs_total": 0, "pairs_ok": 0, "total_insns": 0, "proved_insns": 0,
            "non_trap_total": 0, "non_trap_proved": 0, "covs": [], "memoize_fails": 0,
        })
        hs = host_stats.setdefault(h, {
            "isa": h, "host_source": rec.get("host_source") or "none",
            "host_tiles_sum": 0, "host_tiles_n": 0,
            "pairs_total": 0, "pairs_ok": 0, "total_insns": 0, "proved_insns": 0,
            "non_trap_total": 0, "non_trap_proved": 0, "covs": [], "memoize_fails": 0,
        })
        gs["pairs_total"] += 1
        hs["pairs_total"] += 1
        if rec.get("host_source") and hs["host_source"] == "none":
            hs["host_source"] = rec["host_source"]
        if rec.get("host_tiles", 0) > 0:
            hs["host_tiles_sum"] += int(rec["host_tiles"])
            hs["host_tiles_n"] += 1

        if st == "ok":
            t_in = int(rec.get("total_insns", 0))
            p_in = int(rec.get("proved_insns", 0))
            nt_t = int(rec.get("non_trap_total", t_in))
            nt_p = int(rec.get("non_trap_proved", p_in))
            cov = float(rec.get("coverage_pct", 0.0))
            nt_cov = float(rec.get("non_trap_coverage_pct", 0.0))

            total_insns_all += t_in
            proved_insns_all += p_in
            non_trap_total_all += nt_t
            non_trap_proved_all += nt_p
            ok_covs.append(cov)
            ok_nontrap_covs.append(nt_cov)

            gs["pairs_ok"] += 1
            gs["total_insns"] += t_in
            gs["proved_insns"] += p_in
            gs["non_trap_total"] += nt_t
            gs["non_trap_proved"] += nt_p
            gs["covs"].append(cov)

            hs["pairs_ok"] += 1
            hs["total_insns"] += t_in
            hs["proved_insns"] += p_in
            hs["non_trap_total"] += nt_t
            hs["non_trap_proved"] += nt_p
            hs["covs"].append(cov)
        else:
            problem_pairs.append({
                "guest": g,
                "host": h,
                "status": st,
                "elapsed_s": rec.get("elapsed_s", 0.0),
                "error": rec.get("error") or st,
            })

        mf_list = rec.get("memoize_failures") or []
        gs["memoize_fails"] += len(mf_list)
        hs["memoize_fails"] += len(mf_list)
        for mf in mf_list:
            memoize_by_pair[(g, h)] += 1
            memoize_table.append({
                "guest": g,
                "host": h,
                "insn": mf.get("insn", "?"),
                "reason": mf.get("reason", "memoize failure"),
            })

        for det in rec.get("refused_details") or []:
            reason = det["reason"]
            cluster = det.get("cluster") or classify_refusal_reason(reason)
            insn = det.get("insn", "?")
            cluster_insn_counts[cluster] += 1
            cluster_pair_sets[cluster].add((g, h))
            if len(cluster_examples[cluster]) < 3 and reason not in cluster_examples[cluster]:
                cluster_examples[cluster].append(reason)
            reason_insn_counts[reason] += 1
            reason_pair_sets[reason].add((g, h))
            if len(reason_sample_insns[reason]) < 6:
                tag = f"{g}:{insn}"
                if tag not in reason_sample_insns[reason]:
                    reason_sample_insns[reason].append(tag)

    def finalize_board(raw: dict[str, dict[str, Any]], include_host_meta: bool = False) -> list[dict[str, Any]]:
        rows = []
        for entry in raw.values():
            covs = entry["covs"]
            t_in = entry["total_insns"]
            p_in = entry["proved_insns"]
            nt_t = entry["non_trap_total"]
            nt_p = entry["non_trap_proved"]
            row: dict[str, Any] = {
                "isa": entry["isa"],
                "pairs_total": entry["pairs_total"],
                "pairs_ok": entry["pairs_ok"],
                "total_insns": t_in,
                "proved_insns": p_in,
                "weighted_coverage_pct": round(100.0 * p_in / t_in, 2) if t_in > 0 else 0.0,
                "non_trap_coverage_pct": round(100.0 * nt_p / nt_t, 2) if nt_t > 0 else 0.0,
                "mean_coverage_pct": round(sum(covs) / len(covs), 2) if covs else 0.0,
                "min_coverage_pct": round(min(covs), 2) if covs else 0.0,
                "max_coverage_pct": round(max(covs), 2) if covs else 0.0,
                "memoize_fails": entry["memoize_fails"],
            }
            if include_host_meta:
                row["host_source"] = entry["host_source"]
                n = entry["host_tiles_n"]
                row["avg_host_tiles"] = round(entry["host_tiles_sum"] / n, 1) if n > 0 else 0.0
            rows.append(row)
        rows.sort(key=lambda r: (-r["weighted_coverage_pct"], -r["pairs_ok"], r["isa"]))
        return rows

    top_clusters = [
        {
            "cluster": cl,
            "insn_count": cnt,
            "pair_count": len(cluster_pair_sets[cl]),
            "example_reasons": cluster_examples[cl],
        }
        for cl, cnt in cluster_insn_counts.most_common(top_missing)
    ]

    top_reasons = [
        {
            "reason": r,
            "cluster": classify_refusal_reason(r),
            "insn_count": cnt,
            "pair_count": len(reason_pair_sets[r]),
            "sample_insns": reason_sample_insns[r],
        }
        for r, cnt in reason_insn_counts.most_common(top_missing)
    ]

    memoize_pair_summary = [
        {"guest": g, "host": h, "failed_count": cnt}
        for (g, h), cnt in memoize_by_pair.most_common()
    ]

    return {
        "generated_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "overview": {
            "pairs_total": len(records),
            "status_counts": dict(status_counts),
            "total_insns": total_insns_all,
            "proved_insns": proved_insns_all,
            "weighted_coverage_pct": round(100.0 * proved_insns_all / total_insns_all, 2) if total_insns_all > 0 else 0.0,
            "non_trap_total": non_trap_total_all,
            "non_trap_proved": non_trap_proved_all,
            "non_trap_coverage_pct": round(100.0 * non_trap_proved_all / non_trap_total_all, 2) if non_trap_total_all > 0 else 0.0,
            "mean_pair_coverage_pct": round(sum(ok_covs) / len(ok_covs), 2) if ok_covs else 0.0,
            "mean_pair_non_trap_coverage_pct": round(sum(ok_nontrap_covs) / len(ok_nontrap_covs), 2) if ok_nontrap_covs else 0.0,
            "memoize_failures_total": len(memoize_table),
            "memoize_failed_pairs": len(memoize_by_pair),
            "total_elapsed_s": round(total_elapsed, 2),
        },
        "guest_leaderboard": finalize_board(guest_stats, include_host_meta=False),
        "host_leaderboard": finalize_board(host_stats, include_host_meta=True),
        "top_refusal_clusters": top_clusters,
        "top_refusal_reasons": top_reasons,
        "memoize_pair_summary": memoize_pair_summary,
        "memoize_failures": memoize_table,
        "problem_pairs": problem_pairs,
    }


def format_summary_text(agg: dict[str, Any], *, max_rows: int = 15) -> str:
    ov = agg["overview"]
    lines = [
        "=== xspe M x N ISA Sweep Summary ===",
        f"Pairs: {ov['pairs_total']} total | statuses: {ov['status_counts']} | wall sum: {ov['total_elapsed_s']:.1f}s",
        (
            f"Coverage (ok pairs): {ov['proved_insns']}/{ov['total_insns']} insns "
            f"({ov['weighted_coverage_pct']:.2f}% weighted, {ov['mean_pair_coverage_pct']:.2f}% pair mean) | "
            f"non-trap: {ov['non_trap_proved']}/{ov['non_trap_total']} ({ov['non_trap_coverage_pct']:.2f}%)"
        ),
        f"Memoize failures: {ov['memoize_failures_total']} across {ov['memoize_failed_pairs']} pairs",
    ]
    if agg["top_refusal_clusters"]:
        lines.append("\nTop missing solver features / refusal clusters:")
        for row in agg["top_refusal_clusters"][:max_rows]:
            lines.append(f"  {row['insn_count']:6d} insns ({row['pair_count']:4d} pairs)  {row['cluster']}")
    if agg["top_refusal_reasons"]:
        lines.append("\nTop raw refusal reasons:")
        for row in agg["top_refusal_reasons"][:max_rows]:
            lines.append(f"  {row['insn_count']:6d} insns ({row['pair_count']:4d} pairs)  {row['reason']}")
    if agg["memoize_failures"]:
        lines.append("\nMemoize failures (first 20):")
        for row in agg["memoize_failures"][:20]:
            lines.append(f"  {row['guest']} -> {row['host']}  {row['insn']}: {row['reason']}")
    return "\n".join(lines)


def format_markdown_report(agg: dict[str, Any], *, top_missing: int = 20) -> str:
    ov = agg["overview"]
    out: list[str] = [
        "<!-- SPDX-License-Identifier: GPL-3.0-or-later -->",
        "# xspe M x N ISA Pairing Sweep Report",
        "",
        f"Generated: `{agg['generated_at']}`",
        "",
        "## Overview",
        "",
        "| Metric | Value |",
        "| --- | ---: |",
        f"| Total pairs | {ov['pairs_total']} |",
        f"| Succeeded (`ok`) | {ov['status_counts'].get('ok', 0)} |",
        f"| No DEFINSN guest | {ov['status_counts'].get('no_definsn_guest', 0)} |",
        f"| No host table / 0 tiles | {ov['status_counts'].get('no_host_table', 0) + ov['status_counts'].get('no_host_tiles', 0)} |",
        f"| Timed out | {ov['status_counts'].get('timeout', 0)} |",
        f"| Errors / crashes | {ov['status_counts'].get('error', 0) + ov['status_counts'].get('crash', 0)} |",
        f"| Instructions proved / total | {ov['proved_insns']} / {ov['total_insns']} ({ov['weighted_coverage_pct']:.2f}%) |",
        f"| Non-trap computational coverage | {ov['non_trap_proved']} / {ov['non_trap_total']} ({ov['non_trap_coverage_pct']:.2f}%) |",
        f"| Mean pair coverage | {ov['mean_pair_coverage_pct']:.2f}% |",
        f"| Memoize failures (insns / pairs) | {ov['memoize_failures_total']} / {ov['memoize_failed_pairs']} |",
        f"| Sum of pair wall time | {ov['total_elapsed_s']:.1f}s |",
        "",
    ]

    out.extend([
        "## Top Global Missing Solver Features (Refusal Clusters)",
        "",
        "| Cluster | Refused Insns | Affected Pairs | Representative Reason |",
        "| --- | ---: | ---: | --- |",
    ])
    if agg["top_refusal_clusters"]:
        for r in agg["top_refusal_clusters"][:top_missing]:
            ex = (r["example_reasons"][0] if r["example_reasons"] else "").replace("|", "\\|")
            out.append(f"| `{r['cluster']}` | {r['insn_count']} | {r['pair_count']} | {ex} |")
    else:
        out.append("| *(none)* | 0 | 0 | — |")
    out.append("")

    out.extend([
        "## Top Raw Refusal Reasons",
        "",
        "| Count | Pairs | Cluster | Reason | Sample Instructions |",
        "| ---: | ---: | --- | --- | --- |",
    ])
    if agg["top_refusal_reasons"]:
        for r in agg["top_refusal_reasons"][:top_missing]:
            reason_esc = r["reason"].replace("|", "\\|")
            samples_str = ", ".join(f"`{s}`" for s in r["sample_insns"][:4])
            out.append(f"| {r['insn_count']} | {r['pair_count']} | `{r['cluster']}` | {reason_esc} | {samples_str} |")
    else:
        out.append("| 0 | 0 | — | *(none)* | — |")
    out.append("")

    out.extend([
        "## Memoize Failures",
        "",
        "| Guest | Host | Instruction | Reason |",
        "| --- | --- | --- | --- |",
    ])
    if agg["memoize_failures"]:
        for mf in agg["memoize_failures"][:100]:
            reason_esc = mf["reason"].replace("|", "\\|")
            out.append(f"| `{mf['guest']}` | `{mf['host']}` | `{mf['insn']}` | {reason_esc} |")
    else:
        out.append("| *(none)* | — | — | 0 memoize failures recorded |")
    out.append("")

    out.extend([
        "## Per-Guest Coverage Leaderboard",
        "",
        "| Guest | Ok / Total Pairs | Proved / Total Insns | Weighted % | Non-Trap % | Pair Min–Max % | Memoize Fails |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: |",
    ])
    for r in agg["guest_leaderboard"]:
        out.append(
            f"| `{r['isa']}` | {r['pairs_ok']}/{r['pairs_total']} | "
            f"{r['proved_insns']}/{r['total_insns']} | {r['weighted_coverage_pct']:.2f}% | "
            f"{r['non_trap_coverage_pct']:.2f}% | {r['min_coverage_pct']:.1f}–{r['max_coverage_pct']:.1f}% | "
            f"{r['memoize_fails']} |"
        )
    out.append("")

    out.extend([
        "## Per-Host Coverage Leaderboard",
        "",
        "| Host | Source | Avg Tiles | Ok / Total Pairs | Proved / Total Insns | Weighted % | Non-Trap % | Memoize Fails |",
        "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |",
    ])
    for r in agg["host_leaderboard"]:
        out.append(
            f"| `{r['isa']}` | `{r['host_source']}` | {r['avg_host_tiles']:.0f} | "
            f"{r['pairs_ok']}/{r['pairs_total']} | {r['proved_insns']}/{r['total_insns']} | "
            f"{r['weighted_coverage_pct']:.2f}% | {r['non_trap_coverage_pct']:.2f}% | {r['memoize_fails']} |"
        )
    out.append("")

    out.extend([
        "## Non-OK Pairs (Timeouts, Errors, Non-DEFINSN)",
        "",
        "| Guest | Host | Status | Elapsed | Diagnostic |",
        "| --- | --- | --- | ---: | --- |",
    ])
    if agg["problem_pairs"]:
        for p in agg["problem_pairs"][:200]:
            diag = str(p["error"]).replace("|", "\\|")[:160]
            out.append(f"| `{p['guest']}` | `{p['host']}` | `{p['status']}` | {p['elapsed_s']:.1f}s | {diag} |")
    else:
        out.append("| *(none)* | — | — | — | All pairs completed cleanly |")
    out.append("")

    return "\n".join(out)


# ---- CLI --------------------------------------------------------------------

def build_arg_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="isa-sweep.py",
        description="Run M x N guest/host ISA pairing sweeps through xspe's generalized solver.",
    )
    p.add_argument("--root", type=Path, default=REPO_ROOT, help="xspe checkout root (default: this script's repo)")
    p.add_argument("--list", action="store_true", help="list discovered ISAs, categories, and pair counts, then exit")
    p.add_argument("--dry-run", action="store_true", help="print planned pairs without invoking ctil")
    p.add_argument("--verbose", action="store_true", help="print full ctil commands in --dry-run or extra diagnostics")

    # Selection & sharding
    p.add_argument(
        "--kind",
        choices=("all", "cpu", "gpu", "mcu", "dsp", "vm", "cmd"),
        default="all",
        help="filter both guests and hosts by ISA kind/category (default: all)",
    )
    p.add_argument("--guests", help="comma-separated guest ISA names or globs (e.g. m65*,z80,rv64)")
    p.add_argument("--hosts", help="comma-separated host ISA names or globs (e.g. x86,a64,rv64)")
    p.add_argument("--only-host-layers", action="store_true", help="restrict hosts to ISAs with a src/isel/<host>.lisp layer")
    p.add_argument("--include-sample", action="store_true", help="include instructional src/isa/sample")
    self_grp = p.add_mutually_exclusive_group()
    self_grp.add_argument("--include-self", action="store_true", help="include (X -> X) self-pairings")
    self_grp.add_argument("--skip-self", action="store_true", help="skip (X -> X) self-pairings (default)")
    p.add_argument(
        "--unordered",
        action="store_true",
        help="test each unordered pair {A, B} once (N*(N-1)/2 ~= 9,453 pairs) instead of directed M x N",
    )
    p.add_argument("--shard", help="deterministic 1-indexed shard K/N (e.g. 1/8)")
    p.add_argument("--limit", type=int, default=None, help="maximum number of pairs to schedule after filtering/sharding")

    # Execution
    p.add_argument("--ctil", type=Path, default=None, help="path to ctil binary (auto-detected from build/ by default)")
    p.add_argument("-j", "--jobs", type=int, default=1, help="parallel pair worker processes (default: 1)")
    p.add_argument("--ctil-workers", type=int, default=1, help="ctil --workers value per pair (default: 1)")
    p.add_argument("--timeout", type=float, default=120.0, help="per-pair wall-clock timeout in seconds (default: 120)")
    p.add_argument("--insn-limit", type=int, default=30, help="per-instruction clock safety cap in seconds (default: 30)")
    p.add_argument("--budget", type=int, default=None, help="override *auto-pair-budget* search/check effort steps")
    p.add_argument("--samples", type=int, default=8, help="random verification samples per variant (default: 8)")
    p.add_argument("--strategy", choices=("cover", "best", "egraph"), default="cover", help="isel search strategy (default: cover)")
    p.add_argument("--max-insns", type=int, default=0, help="cap guest instructions tested per pair (0 = all)")
    p.add_argument("--no-memo-check", action="store_true", help="skip per-instruction search-cache memoize round-trip check")
    p.add_argument("--search-cache", default=None, help="optional directory passed to ctil --set search-cache=DIR")
    p.add_argument("--ctil-cache", default=None, help="optional directory passed to ctil --cache DIR")
    p.add_argument(
        "--gpu-cal",
        default=None,
        help="optional calibration file from `ctil --gpu-calibrate FILE` passed to `ctil --gpu-cal FILE` for runtime passplan GPU multiplexing",
    )

    # State & reports
    p.add_argument("--out", type=Path, default=None, help="append per-pair JSONL records to this path")
    p.add_argument("--resume", type=Path, default=None, help="resume from and append to this JSONL state file")
    p.add_argument("--retry-errors", action="store_true", help="with --resume, re-run pairs that previously errored or timed out")
    p.add_argument("--report-only", type=Path, default=None, help="generate reports from an existing JSONL file without running ctil")
    p.add_argument("--summary", action="store_true", help="print text summary to stdout (default when running or --report-only)")
    p.add_argument("--markdown", type=Path, default=None, help="write Markdown report to OUT.md")
    p.add_argument("--json", type=Path, default=None, help="write aggregated JSON report to OUT.json")
    p.add_argument("--top-missing", type=int, default=20, help="top-K refusal clusters/reasons to include in reports (default: 20)")
    return p


def _print_list(
    all_isas: list[ISAInfo],
    guests: list[ISAInfo],
    hosts: list[ISAInfo],
    pairs: list[tuple[ISAInfo, ISAInfo]],
    args: argparse.Namespace,
) -> None:
    cat_counts = collections.Counter(i.category for i in all_isas)
    kind_counts = collections.Counter(i.kind for i in all_isas)
    n_all = len(all_isas)
    print(f"Discovered {n_all} ISAs in {args.root / 'src' / 'isa'}")
    print(
        f"  Kinds: cpu={kind_counts['cpu']} gpu={kind_counts['gpu']} | "
        f"Categories: " + ", ".join(f"{k}={v}" for k, v in sorted(cat_counts.items()))
    )
    print(
        f"  Full matrix: {n_all * (n_all - 1)} directed (no self) | "
        f"{n_all * (n_all - 1) // 2} unordered (termial) | {n_all * n_all} directed (with self)"
    )
    print(
        f"  Selected: {len(guests)} guests x {len(hosts)} hosts -> {len(pairs)} pairs"
        + (f" (shard {args.shard})" if args.shard else "")
        + (" [unordered]" if args.unordered else " [directed]")
    )
    print()
    print(f"{'ISA':<14} {'KIND':<5} {'CAT':<5} {'PAIR':<10} {'DEFINSN':<8} {'UNSOURCED':<9} {'HOST_LYR':<9} {'CPUHOST':<8} {'MODELS'}")
    print("-" * 90)
    shown_names = {x.name for x in guests} | {x.name for x in hosts}
    for isa in all_isas:
        if isa.name not in shown_names:
            continue
        models_str = ",".join(isa.models[:4]) + (f",+{len(isa.models) - 4}" if len(isa.models) > 4 else "")
        print(
            f"{isa.name:<14} {isa.kind:<5} {isa.category:<5} {isa.pair_name:<10} "
            f"{'yes' if isa.has_definsn else 'no':<8} {isa.unsourced or '-':<9} "
            f"{'yes' if isa.has_isel_host else 'auto':<9} "
            f"{'yes' if isa.has_cpuhost else 'no':<8} {models_str}"
        )


def _emit_reports(records: list[dict[str, Any]], args: argparse.Namespace) -> None:
    agg = aggregate_results(records, top_missing=args.top_missing)
    if args.summary or (not args.markdown and not args.json):
        print(format_summary_text(agg, max_rows=args.top_missing))
    if args.markdown:
        args.markdown.parent.mkdir(parents=True, exist_ok=True)
        args.markdown.write_text(format_markdown_report(agg, top_missing=args.top_missing), encoding="utf-8")
        print(f"Wrote Markdown report: {args.markdown}", file=sys.stderr)
    if args.json:
        args.json.parent.mkdir(parents=True, exist_ok=True)
        args.json.write_text(json.dumps(agg, indent=2, sort_keys=False) + "\n", encoding="utf-8")
        print(f"Wrote JSON report: {args.json}", file=sys.stderr)


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    if args.jobs < 1:
        parser.error("--jobs must be >= 1")
    if args.ctil_workers < 1:
        parser.error("--ctil-workers must be >= 1")
    if args.timeout <= 0:
        parser.error("--timeout must be > 0")
    if args.top_missing < 1:
        parser.error("--top-missing must be >= 1")

    if args.report_only is not None:
        if not args.report_only.is_file():
            print(f"isa-sweep: report file not found: {args.report_only}", file=sys.stderr)
            return 2
        records = list(load_jsonl_state(args.report_only).values())
        _emit_reports(records, args)
        return 0

    shard = None
    if args.shard:
        try:
            shard = parse_shard(args.shard)
        except ValueError as exc:
            parser.error(str(exc))

    repo_root = args.root.resolve()
    all_isas = discover_isas(repo_root, include_sample=args.include_sample)
    guest_pats = parse_patterns(args.guests)
    host_pats = parse_patterns(args.hosts)

    guests = filter_isas(all_isas, kind=args.kind, patterns=guest_pats)
    hosts = filter_isas(all_isas, kind=args.kind, patterns=host_pats, only_host_layers=args.only_host_layers)

    if guest_pats and not guests:
        print(f"isa-sweep: no guest ISAs matched {args.guests!r}", file=sys.stderr)
        return 2
    if host_pats and not hosts:
        print(f"isa-sweep: no host ISAs matched {args.hosts!r}", file=sys.stderr)
        return 2

    pairs = build_pairs(
        guests,
        hosts,
        include_self=args.include_self,
        unordered=args.unordered,
        shard=shard,
        limit=args.limit,
    )

    if args.list:
        _print_list(all_isas, guests, hosts, pairs, args)
        return 0

    state_path = args.resume or args.out
    existing: dict[tuple[str, str], dict[str, Any]] = {}
    if args.resume and args.resume.is_file():
        existing = load_jsonl_state(args.resume)

    pending: list[tuple[ISAInfo, ISAInfo]] = []
    skipped = 0
    for g, h in pairs:
        prev = existing.get((g.name, h.name))
        if prev is not None:
            if args.retry_errors and prev.get("status") in ("error", "crash", "timeout"):
                pending.append((g, h))
            else:
                skipped += 1
        else:
            pending.append((g, h))

    if args.dry_run:
        ctil_preview = args.ctil or auto_detect_ctil(repo_root) or Path("<build/tools/ctil/ctil>")
        print(
            f"Dry run: {len(pairs)} planned pairs ({skipped} already in resume state, {len(pending)} to run) | "
            f"ctil={ctil_preview} jobs={args.jobs} timeout={args.timeout}s"
        )
        resolver = FileListResolver(repo_root) if args.verbose else None
        try:
            if resolver:
                resolver.ensure_ready()
            for idx, (g, h) in enumerate(pending, 1):
                print(f"  [{idx}/{len(pending)}] {g.name} -> {h.name} (guest={g.cmake_var}, host={h.cmake_var})")
                if resolver:
                    cmd = resolver.build_pair_command(
                        ctil_preview, g, h,
                        ctil_workers=args.ctil_workers,
                        budget=args.budget,
                        insn_limit=args.insn_limit,
                        samples=args.samples,
                        strategy=args.strategy,
                        max_insns=args.max_insns,
                        memo_check=not args.no_memo_check,
                        search_cache=args.search_cache,
                        ctil_cache=args.ctil_cache,
                        gpu_cal=args.gpu_cal,
                    )
                    print(f"      cmd: {' '.join(cmd[:12])} ... ({len(cmd)} args)")
        finally:
            if resolver:
                resolver.close()
        return 0

    ctil_path = args.ctil or auto_detect_ctil(repo_root)
    if ctil_path is None or not ctil_path.is_file():
        print(
            "isa-sweep: could not find ctil binary; build it with `cmake --build build --target ctil` "
            "or pass `--ctil PATH`",
            file=sys.stderr,
        )
        return 2

    if state_path:
        state_path.parent.mkdir(parents=True, exist_ok=True)

    print(
        f"isa-sweep: running {len(pending)} pairs ({skipped} resumed) | "
        f"ctil={ctil_path} jobs={args.jobs} ctil_workers={args.ctil_workers} timeout={args.timeout}s",
        file=sys.stderr,
    )

    records_by_pair: dict[tuple[str, str], dict[str, Any]] = dict(existing)
    write_lock = threading.Lock()
    done_count = 0
    total_pending = len(pending)

    with FileListResolver(repo_root) as resolver:
        out_fh = state_path.open("a", encoding="utf-8") if state_path else None
        try:
            def _handle_result(rec: dict[str, Any]) -> None:
                nonlocal done_count
                with write_lock:
                    done_count += 1
                    records_by_pair[(rec["guest"], rec["host"])] = rec
                    if out_fh is not None:
                        out_fh.write(json.dumps(rec, separators=(",", ":")) + "\n")
                        out_fh.flush()
                    print(
                        f"[{done_count}/{total_pending}] {rec['guest']} -> {rec['host']}: "
                        f"{rec['status']} {rec['proved_insns']}/{rec['total_insns']} "
                        f"({rec['coverage_pct']:.1f}%) memo_fail={rec['memoize_failed_count']} "
                        f"{rec['elapsed_s']:.1f}s"
                        + (f" [{rec['error'][:80]}]" if rec.get("error") else ""),
                        file=sys.stderr,
                    )

            if args.jobs == 1:
                for g, h in pending:
                    rec = run_one_pair(
                        resolver, ctil_path, g, h,
                        timeout=args.timeout,
                        ctil_workers=args.ctil_workers,
                        budget=args.budget,
                        insn_limit=args.insn_limit,
                        samples=args.samples,
                        strategy=args.strategy,
                        max_insns=args.max_insns,
                        memo_check=not args.no_memo_check,
                        search_cache=args.search_cache,
                        ctil_cache=args.ctil_cache,
                        gpu_cal=args.gpu_cal,
                    )
                    _handle_result(rec)
            else:
                with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
                    futs = [
                        pool.submit(
                            run_one_pair,
                            resolver, ctil_path, g, h,
                            timeout=args.timeout,
                            ctil_workers=args.ctil_workers,
                            budget=args.budget,
                            insn_limit=args.insn_limit,
                            samples=args.samples,
                            strategy=args.strategy,
                            max_insns=args.max_insns,
                            memo_check=not args.no_memo_check,
                            search_cache=args.search_cache,
                            ctil_cache=args.ctil_cache,
                            gpu_cal=args.gpu_cal,
                        )
                        for g, h in pending
                    ]
                    for fut in concurrent.futures.as_completed(futs):
                        _handle_result(fut.result())
        finally:
            if out_fh is not None:
                out_fh.close()

    # Order records deterministically for reporting (selected pairs first if present)
    ordered_keys = [(g.name, h.name) for g, h in pairs if (g.name, h.name) in records_by_pair]
    extra_keys = [k for k in records_by_pair if k not in set(ordered_keys)]
    ordered_records = [records_by_pair[k] for k in ordered_keys + sorted(extra_keys)]
    _emit_reports(ordered_records, args)
    return 0


if __name__ == "__main__":
    sys.exit(main())
