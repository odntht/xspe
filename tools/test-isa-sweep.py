#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Unit tests for tools/isa-sweep.py (pure stdlib, fast, no full sweep required)."""

import importlib.util
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
import unittest.mock
from pathlib import Path

sys.dont_write_bytecode = True

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT = REPO_ROOT / "tools" / "isa-sweep.py"


def load_module():
    spec = importlib.util.spec_from_file_location("isa_sweep", str(SCRIPT))
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    sys.modules["isa_sweep"] = mod
    spec.loader.exec_module(mod)
    return mod


SW = load_module()


SAMPLE_SWEEP_STDOUT = """\
rv64 -> x86: 8 of 12 instructions with a proved plan (11 variants), 1 of them partial; 1 with only plans that write nothing (1 variants); 2 refused
  1 no covering: the host's tiles cover none of its cases: remw
  1 no case: the front takes none of its effects: ecall
  1 partial: no covering of one of its cases: a write to (:GPR RD): div
  1 trivial: no covering of one of its cases: a write to (:WIDER-THAN-HOST (:GPR RD)): ld
SWEEP_META guest_isa=ISA.RV64::RV64 guest_insns=12 host_isa=ISA.X86::X86 host_source=isel-host:x86 host_tiles=420
SWEEP_COUNTS total=12 proved=8 variants=11 partial=1 trivial=1 trivial_variants=1 refused=2 warned=0
SWEEP_PROVED add sub and or xor sll srl div
SWEEP_REFUSAL remw\tno covering: the host's tiles cover none of its cases
SWEEP_REFUSAL ecall\tno case: the front takes none of its effects
SWEEP_REFUSAL div\tpartial: no covering of one of its cases: a write to (:GPR RD)
SWEEP_REFUSAL ld\ttrivial: no covering of one of its cases: a write to (:WIDER-THAN-HOST (:GPR RD))
SWEEP_MEMO_FAIL div\tplan did not read back identically (same-plans-p mismatch)
SWEEP_MEMO_SUMMARY checked=9 ok=8 failed=1
SWEEP_STATUS ok
"""

SAMPLE_RAW_AUTOPAIR_STDOUT = """\
m6502 -> cdc6600: 15 of 20 instructions with a proved plan (18 variants), 2 of them partial; 1 with only plans that write nothing (1 variants); 4 refused
  2 not proved: unknown (solver limit): adc sbc
  1 past the effort budget of 40000000 search steps: brk
  1 the cons container is full (its search or proof): rti
  2 partial: not proved: refuted: rol ror
  1 trivial: not proved: refuted: nop
"""


class TestDiscoveryAndFiltering(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.isas = SW.discover_isas(REPO_ROOT)
        cls.by_name = {i.name: i for i in cls.isas}

    def test_discovers_all_repo_isas(self):
        self.assertGreaterEqual(len(self.isas), 130)
        self.assertNotIn("sample", self.by_name)
        with_sample = SW.discover_isas(REPO_ROOT, include_sample=True)
        self.assertEqual(len(with_sample), len(self.isas) + 1)
        self.assertIn("sample", {i.name for i in with_sample})

    def test_unified_family_expansions(self):
        for name in ("a32", "t32", "t16", "a64", "x86", "i386", "sm53", "sm86", "sm89"):
            self.assertIn(name, self.by_name, f"missing expanded ISA {name}")
        self.assertEqual(self.by_name["a64"].cmake_var, "XSPE_A64")
        self.assertEqual(self.by_name["a32"].cmake_var, "XSPE_A32")
        self.assertEqual(self.by_name["t32"].cmake_var, "XSPE_A32")
        self.assertEqual(self.by_name["i386"].cmake_var, "XSPE_I386")
        self.assertEqual(self.by_name["sm86"].cmake_var, "XSPE_NVSASS_SM86")

    def test_categories_and_metadata(self):
        self.assertEqual((self.by_name["a64"].kind, self.by_name["a64"].category), ("cpu", "cpu"))
        self.assertEqual((self.by_name["m6502"].kind, self.by_name["m6502"].category), ("cpu", "mcu"))
        self.assertEqual((self.by_name["hexagon"].kind, self.by_name["hexagon"].category), ("cpu", "dsp"))
        self.assertEqual((self.by_name["wasm"].kind, self.by_name["wasm"].category), ("cpu", "vm"))
        self.assertEqual((self.by_name["rdna"].kind, self.by_name["rdna"].category), ("gpu", "gpu"))
        self.assertEqual((self.by_name["vk"].kind, self.by_name["vk"].category), ("gpu", "cmd"))
        self.assertEqual(self.by_name["m6502"].pair_name, "m65")
        self.assertEqual(self.by_name["cdc60"].pair_name, "c60")
        self.assertEqual(self.by_name["spirv"].pair_name, "spv")
        self.assertTrue(self.by_name["x86"].has_isel_host)
        self.assertTrue(self.by_name["rv64"].has_isel_host)
        self.assertFalse(self.by_name["or1k"].has_isel_host)

    def test_filtering_and_pair_counts(self):
        subset = SW.filter_isas(self.isas, patterns=["m6502", "rv64", "x86", "a64"])
        self.assertEqual([i.name for i in subset], ["a64", "m6502", "rv64", "x86"])

        directed = SW.build_pairs(subset, subset, include_self=False, unordered=False)
        self.assertEqual(len(directed), 4 * 3)
        self.assertTrue(all(g.name != h.name for g, h in directed))

        with_self = SW.build_pairs(subset, subset, include_self=True, unordered=False)
        self.assertEqual(len(with_self), 4 * 4)

        unordered = SW.build_pairs(subset, subset, include_self=False, unordered=True)
        self.assertEqual(len(unordered), 4 * 3 // 2)

        n = len(self.isas)
        all_unord = SW.build_pairs(self.isas, self.isas, include_self=False, unordered=True)
        self.assertEqual(len(all_unord), n * (n - 1) // 2)

    def test_sharding_partitions_disjointly(self):
        subset = SW.filter_isas(self.isas, patterns=["a64", "m6502", "mips", "rv64", "x86", "z80"])
        full = SW.build_pairs(subset, subset)
        seen = []
        for k in range(1, 5):
            part = SW.build_pairs(subset, subset, shard=(k, 4))
            seen.extend((g.name, h.name) for g, h in part)
        self.assertEqual(len(seen), len(full))
        self.assertEqual(set(seen), {(g.name, h.name) for g, h in full})

        limited = SW.build_pairs(subset, subset, limit=5)
        self.assertEqual(len(limited), 5)

        for bad in ("0/4", "5/4", "abc", "1/0"):
            with self.assertRaises(ValueError):
                SW.parse_shard(bad)

    def test_kind_filters(self):
        cpus = SW.filter_isas(self.isas, kind="cpu")
        gpus = SW.filter_isas(self.isas, kind="gpu")
        self.assertEqual(len(cpus) + len(gpus), len(self.isas))
        self.assertTrue(all(i.kind == "cpu" for i in cpus))
        self.assertTrue(all(i.kind == "gpu" for i in gpus))
        host_layers = SW.filter_isas(self.isas, only_host_layers=True)
        self.assertGreater(len(host_layers), 15)
        self.assertTrue(all(i.has_isel_host for i in host_layers))


class TestParsingAndClassification(unittest.TestCase):
    def test_parse_structured_sweep_output(self):
        rec = SW.parse_pair_output("rv64", "x86", SAMPLE_SWEEP_STDOUT, "", 0, 1.234)
        self.assertEqual(rec["status"], "ok")
        self.assertEqual(rec["guest_isa"], "ISA.RV64::RV64")
        self.assertEqual(rec["host_isa"], "ISA.X86::X86")
        self.assertEqual(rec["host_source"], "isel-host:x86")
        self.assertEqual(rec["host_tiles"], 420)
        self.assertEqual(rec["total_insns"], 12)
        self.assertEqual(rec["proved_insns"], 8)
        self.assertEqual(rec["proved_variants"], 11)
        self.assertEqual(rec["partial_insns"], 1)
        self.assertEqual(rec["trivial_insns"], 1)
        self.assertEqual(rec["refused_insns"], 2)
        self.assertAlmostEqual(rec["coverage_pct"], 66.67, places=2)
        # ecall is classified as trap/sys refusal -> non_trap_total = 11, proved = 8 -> 72.73%
        self.assertEqual(rec["non_trap_total"], 11)
        self.assertAlmostEqual(rec["non_trap_coverage_pct"], 72.73, places=2)
        self.assertEqual(rec["memoize_checked"], 9)
        self.assertEqual(rec["memoize_ok"], 8)
        self.assertEqual(rec["memoize_failed_count"], 1)
        self.assertEqual(len(rec["memoize_failures"]), 1)
        self.assertEqual(rec["memoize_failures"][0]["insn"], "div")
        self.assertIn("wider_than_host", rec["refusal_clusters"])
        self.assertIn("missing_host_tile", rec["refusal_clusters"])

    def test_parse_raw_autopair_transcript(self):
        rec = SW.parse_pair_output("m6502", "cdc60", SAMPLE_RAW_AUTOPAIR_STDOUT, "", 0, 2.5)
        self.assertEqual(rec["status"], "ok")
        self.assertEqual(rec["total_insns"], 20)
        self.assertEqual(rec["proved_insns"], 15)
        self.assertEqual(rec["coverage_pct"], 75.0)
        self.assertEqual(rec["refusal_clusters"]["sat_unknown_or_timeout"], 2)
        self.assertEqual(rec["refusal_clusters"]["effort_budget"], 1)
        self.assertEqual(rec["refusal_clusters"]["container_full"], 1)
        self.assertEqual(rec["refusal_clusters"]["partial_not_proved"], 2)
        self.assertEqual(rec["refusal_clusters"]["trivial_sat_refuted"], 1)

    def test_parse_memoize_error_in_stderr(self):
        stderr = "Error: isel: the a64 -> x86 plans do not read back as they print: the search cache cannot keep them\n"
        rec = SW.parse_pair_output("a64", "x86", "", stderr, 1, 0.8)
        self.assertEqual(rec["status"], "error")
        self.assertEqual(rec["memoize_failed_count"], 1)
        self.assertIn("search cache cannot keep them", rec["memoize_failures"][0]["reason"])
        self.assertIsNotNone(rec["error"])

    def test_parse_timeout_and_crash(self):
        t_rec = SW.parse_pair_output("spu", "m6502", "", "", -1, 30.0, timed_out=True)
        self.assertEqual(t_rec["status"], "timeout")
        self.assertIn("timed out", t_rec["error"])

        c_rec = SW.parse_pair_output("spu", "m6502", "", "Segmentation fault\n", -11, 0.2)
        self.assertEqual(c_rec["status"], "crash")
        self.assertIn("Segmentation fault", c_rec["error"])

    def test_classify_refusal_reasons(self):
        cases = {
            "no covering: the host's tiles cover none of its cases": "missing_host_tile",
            "no covering: a shift by a register count, which the host's tiles do not cover": "register_count_shift",
            "past the effort budget of 40000000 search steps": "effort_budget",
            "the cons container is full (its search or proof)": "container_full",
            "not proved: refuted": "sat_refuted",
            "not proved: unknown (timeout)": "sat_unknown_or_timeout",
            "not proved: unsupported (float)": "sat_unsupported",
            "a sample disagrees (3 of 8 hold)": "sample_mismatch",
            "unsatisfiable guard": "unsatisfiable_guard",
            "no case: unsourced: [KEY]: name and encoding only": "unsourced",
            "partial: unsourced: [KEY]: clamp on an integer is not said": "partial_unsourced",
            "plan did not read back identically (same-plans-p mismatch)": "memoize_failure",
            "no case: two or more calls of the ISA's functions in one instruction": "multi_call_effect",
            "no case: the front takes none of its effects": "unsupported_effect_or_trap",
            "trivial: no covering of one of its cases: a write to (:WIDER-THAN-HOST (:GPR RD))": "wider_than_host",
        }
        for reason, expected in cases.items():
            self.assertEqual(SW.classify_refusal_reason(reason), expected, f"reason={reason!r}")


    def test_count_unsourced(self):
        text = """
        (definsn x a "0001 rd:3" (unsourced "[KEY]: name (and \\"encoding\\") only"))
        (definsn x b "0010 rd:3" (:doc "b") ; (unsourced "a comment")
          (unsourced "[KEY]: name only") )
        (definsn x c "0011 rd:3 m:1" (if (= m 1) (unsourced "[KEY]: m 1 is not said") (set-reg gpr rd 0)))
        (definsn x d "0100 rd:3 m:1" (if (= m 0) (set-reg gpr rd 0) (unsourced "[KEY]: m 1 is not said")))
        (definsn x e "0101 rd:3" (set-reg gpr rd 0))
        """
        self.assertEqual(SW.count_unsourced(text), 2)


class TestResumeAndAggregation(unittest.TestCase):
    def test_resume_skips_completed_and_merges_reports(self):
        with tempfile.TemporaryDirectory() as td:
            td_p = Path(td)
            state = td_p / "sweep.jsonl"
            md_out = td_p / "report.md"
            json_out = td_p / "report.json"

            # Pre-seed 2 pairs: (m6502 -> rv64) already ok, (m6502 -> x86) previously timed out
            seed_ok = SW.parse_pair_output("m6502", "rv64", SAMPLE_SWEEP_STDOUT, "", 0, 1.5)
            seed_to = SW.parse_pair_output("m6502", "x86", "", "", -1, 30.0, timed_out=True)
            state.write_text(
                json.dumps(seed_ok) + "\n" + json.dumps(seed_to) + "\n",
                encoding="utf-8",
            )

            called_pairs: list[tuple[str, str]] = []

            def fake_run(resolver, ctil_path, g, h, **kwargs):
                called_pairs.append((g.name, h.name))
                return SW.parse_pair_output(g.name, h.name, SAMPLE_RAW_AUTOPAIR_STDOUT, "", 0, 0.9)

            fake_ctil = td_p / "fake-ctil"
            fake_ctil.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            fake_ctil.chmod(0o755)

            # Pass 1: --resume without --retry-errors skips both existing pairs and runs only (rv64 -> x86)
            with unittest.mock.patch.object(SW, "run_one_pair", side_effect=fake_run), \
                 unittest.mock.patch.object(SW.FileListResolver, "ensure_ready", return_value=None):
                rc = SW.main([
                    "--guests", "m6502,rv64",
                    "--hosts", "rv64,x86",
                    "--ctil", str(fake_ctil),
                    "--resume", str(state),
                    "--markdown", str(md_out),
                    "--json", str(json_out),
                ])
            self.assertEqual(rc, 0)
            self.assertEqual(called_pairs, [("rv64", "x86")])

            agg = json.loads(json_out.read_text(encoding="utf-8"))
            self.assertEqual(agg["overview"]["pairs_total"], 3)
            self.assertEqual(agg["overview"]["status_counts"]["ok"], 2)
            self.assertEqual(agg["overview"]["status_counts"]["timeout"], 1)
            self.assertEqual(agg["overview"]["memoize_failures_total"], 1)
            md_text = md_out.read_text(encoding="utf-8")
            self.assertIn("# xspe M x N ISA Pairing Sweep Report", md_text)
            self.assertIn("## Memoize Failures", md_text)
            self.assertIn("## Per-Guest Coverage Leaderboard", md_text)
            self.assertIn("## Per-Host Coverage Leaderboard", md_text)
            self.assertIn("`div`", md_text)

            # Pass 2: --resume --retry-errors re-runs only (m6502 -> x86) and replaces timeout with ok
            called_pairs.clear()
            with unittest.mock.patch.object(SW, "run_one_pair", side_effect=fake_run), \
                 unittest.mock.patch.object(SW.FileListResolver, "ensure_ready", return_value=None):
                rc2 = SW.main([
                    "--guests", "m6502,rv64",
                    "--hosts", "rv64,x86",
                    "--ctil", str(fake_ctil),
                    "--resume", str(state),
                    "--retry-errors",
                    "--json", str(json_out),
                ])
            self.assertEqual(rc2, 0)
            self.assertEqual(called_pairs, [("m6502", "x86")])
            agg2 = json.loads(json_out.read_text(encoding="utf-8"))
            self.assertEqual(agg2["overview"]["status_counts"].get("ok"), 3)
            self.assertEqual(agg2["overview"]["status_counts"].get("timeout", 0), 0)

            # Pass 3: --report-only regenerates Markdown without touching ctil
            md_only = td_p / "only.md"
            rc3 = SW.main(["--report-only", str(state), "--markdown", str(md_only)])
            self.assertEqual(rc3, 0)
            self.assertIn("Succeeded (`ok`) | 3", md_only.read_text(encoding="utf-8"))


class TestCLISubprocessAndResolver(unittest.TestCase):
    def test_cli_list_and_dry_run(self):
        r_list = subprocess.run(
            [sys.executable, str(SCRIPT), "--list", "--kind", "cpu"],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(r_list.returncode, 0, r_list.stderr)
        self.assertIn("Discovered ", r_list.stdout)
        self.assertIn("unordered (termial)", r_list.stdout)
        self.assertRegex(r_list.stdout, r"DEFINSN +UNSOURCED +HOST_LYR")

        r_dry = subprocess.run(
            [sys.executable, str(SCRIPT), "--guests", "m6502,rv64", "--hosts", "x86,a64", "--dry-run"],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(r_dry.returncode, 0, r_dry.stderr)
        self.assertIn("Dry run: 4 planned pairs", r_dry.stdout)
        self.assertIn("m6502 -> x86", r_dry.stdout)
        self.assertIn("rv64 -> a64", r_dry.stdout)

    @unittest.skipUnless(shutil.which("cmake"), "cmake required for file-list resolution test")
    def test_cmake_file_list_resolver(self):
        isas = {i.name: i for i in SW.discover_isas(REPO_ROOT)}
        with SW.FileListResolver(REPO_ROOT) as resolver:
            self.assertGreater(len(resolver.core_files), 30)
            self.assertGreater(len(resolver.isel_core_files), 50)
            for name in ("m6502", "rv64", "a64", "a32", "x86", "i386", "or1k", "sm86"):
                files = resolver.get_isa_files(isas[name])
                self.assertGreater(len(files), 0, f"no files resolved for {name}")

            cmd = resolver.build_pair_command(
                Path("/usr/bin/ctil"), isas["m6502"], isas["x86"], gpu_cal="/tmp/gpucal.txt"
            )
            self.assertIn("--eval", cmd)
            self.assertIn("--gpu-cal", cmd)
            self.assertEqual(cmd[cmd.index("--gpu-cal") + 1], "/tmp/gpucal.txt")
            self.assertLess(cmd.index("--gpu-cal"), cmd.index("--eval"))
            self.assertIn("sweep-guest=m6502", cmd)
            self.assertIn("sweep-host=x86", cmd)
            # No duplicate Lisp files in command
            lisp_args = [a for a in cmd if a.endswith(".lisp")]
            self.assertEqual(len(lisp_args), len(set(lisp_args)))


if __name__ == "__main__":
    unittest.main()
