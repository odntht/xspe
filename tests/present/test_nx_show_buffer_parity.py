#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Cross-backend parity checks for Switch MX-SHOW-BUFFER in src/sys/nx/gpucomp.lisp."""

from __future__ import annotations

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
GPUCOMP = ROOT / "src" / "sys" / "nx" / "gpucomp.lisp"
PRESENT_DIR = ROOT / "src" / "present"


def _strip_lisp_comments_and_strings(text: str) -> str:
    out: list[str] = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if ch == ";":
            while i < n and text[i] != "\n":
                i += 1
        elif ch == '"':
            i += 1
            while i < n and text[i] != '"':
                if text[i] == "\\" and i + 1 < n:
                    i += 2
                else:
                    i += 1
            i += 1
        else:
            out.append(ch)
            i += 1
    return "".join(out)


class TestNxShowBufferParity(unittest.TestCase):
    def test_gpucomp_balanced_parens(self) -> None:
        code = _strip_lisp_comments_and_strings(GPUCOMP.read_text(encoding="utf-8"))
        depth = 0
        for ch in code:
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                self.assertGreaterEqual(depth, 0, "unmatched closing parenthesis in gpucomp.lisp")
        self.assertEqual(depth, 0, "unclosed parenthesis in gpucomp.lisp")

    def test_mx_show_buffer_gates_present_frame_end_behind_macro(self) -> None:
        text = GPUCOMP.read_text(encoding="utf-8")
        macro_idx = text.find("(defmacro mx-rtcache-present-cpu ")
        self.assertGreater(macro_idx, 0, "mx-rtcache-present-cpu macro missing")
        show_idx = text.find("(defun mx-show-buffer ")
        self.assertGreater(show_idx, macro_idx, "mx-show-buffer must follow mx-rtcache-present-cpu")
        macro_body = text[macro_idx:show_idx]
        show_body = text[show_idx:]

        self.assertIn('(find-symbol "RTCACHE-FIND-FOR-CPU" :present)', macro_body)
        self.assertIn('(find-symbol "PRESENT-FRAME-END" :present)', macro_body)
        self.assertIn("(fboundp rt-sym)", macro_body)
        self.assertIn("(fboundp end-sym)", macro_body)

        self.assertIn("(mx-rtcache-present-cpu ", show_body)
        self.assertNotIn("present:present-frame-end", show_body)

    def test_one_arg_present_frame_end_backends_do_not_export_rtcache_find_for_cpu(self) -> None:
        one_arg_re = re.compile(r"\(defun\s+present-frame-end\s+\(\s*p\s*\)")
        for path in sorted(PRESENT_DIR.glob("*.lisp")):
            text = path.read_text(encoding="utf-8")
            if one_arg_re.search(text):
                pkg_prefix = path.name.replace("frame.lisp", "pkg.lisp")
                pkg_path = PRESENT_DIR / pkg_prefix
                if pkg_path.exists():
                    self.assertNotIn(
                        "rtcache-find-for-cpu",
                        pkg_path.read_text(encoding="utf-8").lower(),
                        f"{pkg_path.name} exports rtcache-find-for-cpu while {path.name} has 1-arg present-frame-end",
                    )

    def test_nvidia_frame_end_takes_the_image(self) -> None:
        # core exports RTCACHE-FIND-FOR-CPU and :present uses core, so the macro's call is there whatever the packages export
        text = (PRESENT_DIR / "nvframe.lisp").read_text(encoding="utf-8")
        self.assertRegex(text, r"\(defun\s+present-frame-end\s+\(p image\)")


if __name__ == "__main__":
    unittest.main()
