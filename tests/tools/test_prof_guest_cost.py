#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""tools/prof/guest_cost.py's reading of a run: no kit, no perf and no ptrace here, values worked out by hand."""
import collections
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[2] / "tools" / "prof"))
import guest_cost as gc  # noqa: E402


class GuestCost(unittest.TestCase):
    def test_tls_places_align_as_c_does(self):
        with tempfile.TemporaryDirectory() as d:
            h = pathlib.Path(d) / "kit_shared.h"
            h.write_text("typedef struct ctil_tls_state {\n\tuint8_t a;\n\tuint32_t b[3];\n\tuint8_t c[5];\n"
                         "\tuint64_t d;\n\tuint16_t e;\n} ctil_tls_state_t;\n")
            self.assertEqual(gc.tls_places(h), ({"a": (0, 1), "b": (4, 4), "c": (16, 1), "d": (24, 8), "e": (32, 2)}, 40))

    def test_executions(self):
        # mov; cmp+je over one mov; mov; ret: the skipped mov ran half as often. A compare and its branch are one op
        insns = [(0, 3, "mov", None), (3, 3, "cmp", None), (6, 2, "je", 11), (8, 3, "mov", None), (11, 3, "mov", None), (14, 1, "ret", None)]
        ops = collections.Counter({0: 98, 3: 60, 6: 42, 8: 50, 11: 100, 14: 200})
        e = gc.executions(insns, ops)
        self.assertEqual((e[0], e[3], e[6]), (100, 100, 100))
        self.assertEqual(e[8], 50)
        self.assertEqual((e[11], e[14]), (100, 100))    # ret is more than one op: its block's count is the mov's

    def test_access(self):
        st = "%rbx"
        self.assertEqual(gc.access("mov", "0x10(%rbx),%eax", st), "state load")
        self.assertEqual(gc.access("vmovdqu", "%xmm0,0x210(%rbx)", st), "state store")
        self.assertEqual(gc.access("movl", "$0x0,0x8(%rbx)", st), "state store")
        self.assertEqual(gc.access("add", "0x10(%rbx),%eax", st), "state in place")
        self.assertEqual(gc.access("mov", "(%r12,%rax,1),%ecx", st), "other memory")
        self.assertIsNone(gc.access("lea", "0x4(%rbx),%rax", st))
        self.assertIsNone(gc.access("add", "%eax,%ecx", st))

    def test_translations(self):
        # two threads' marks mixed; a mark: thread, hit (N 1, I 2, P 4, B 8, X 16), index, pos, pc, word, region used, extra
        def n(tid, index, pos, pc): return (tid, 1, index, pos, pc, 7, 0x1001 if tid == 1 else 0x2000, tid - 1)
        ev = [n(1, 0, 40, 0x100), n(2, 0, 16, 0x900), n(1, 1, 52, 0x104), n(1, 1, 90, 0x104), n(2, 0, 20, 0x900)]
        self.assertEqual(gc.translations(ev), [
            (0x100, [(40, 0x100, 7, 0, ""), (52, 0x104, 7, 1, "")], 90, 0x1010, 0, 2),
            (0x900, [(16, 0x900, 7, 0, "")], 20, 0x2000, 1, 1)])

    def test_translations_of_vu_pairs(self):
        # begins (B at 0), pair 0 (B, B to 0, its upper P, its lower X P X), pair 1 (B, no upper's plan, X X); then an EE block
        def m(hit, pos, pc, extra): return (1, hit, 9, pos, pc, 0, 0x30, extra)
        ev = [m(8, 10, 1, 0), m(8, 12, 1, 1), m(8, 20, 1, 0), m(4, 30, 0x80, 0), m(16, 50, 0x80, 0), m(4, 51, 0x80, 0), m(16, 60, 0x80, 0),
              m(8, 70, 0x80, 1), m(16, 75, 0x80, 1), m(16, 80, 0x80, 1), (1, 1, 0, 45, 0x4000, 0, 0x200, 0), (1, 1, 0, 60, 0x4000, 0, 0x200, 0)]
        vu, ee = gc.translations(ev)
        self.assertEqual([(x[0], x[3], x[4]) for x in vu[1]], [(12, 0, "timing"), (30, 0, "upper"), (50, 0, "lower"), (51, 0, "lower"), (60, 0, "timing"),
                                                                (70, 1, "timing"), (75, 1, "lower"), (80, 1, "timing")])
        self.assertEqual({(x[3], x[4]) for x in vu[1] if x[2]}, {(0, "upper"), (0, "lower")})      # pair 1's lower is a call
        self.assertEqual((vu[0], vu[2:]), (0x80, (None, 0x30, 0, 2)))
        self.assertEqual((ee[0], ee[2], ee[5]), (0x4000, 60, 1))

    def test_names(self):
        for n in ("beq", "bc1tl", "b-a1", "t.bx-t1", "jal", "jr", "bclr", "ret", "cbz", "brsl", "bi"): self.assertTrue(gc.BRANCH.match(n), n)
        for n in ("bic-r-a1", "bfi", "add", "sll"): self.assertFalse(gc.BRANCH.match(n), n)
        for n in ("lw", "lqc2", "ldr-i-a1", "t.str-r-t1", "sq", "swc1", "sdl", "stw", "lwarx", "t.push-t1", "ldm-a1", "stqd"): self.assertTrue(gc.LOADS.match(n), n)
        for n in ("sll", "sub", "slt", "lui", "lsl-i-t1", "sra", "xor", "sltu", "shufb"): self.assertFalse(gc.LOADS.match(n), n)

    def test_events_of_a_file_still_written(self):
        # records of thread, hit, index, pos, pc, word, region used, extra; the file grows by half a record while it is read
        import struct
        meta = {"marks": "N", "reads": [4, 4, 8, 8, 4, 1], "absent": []}
        rec = lambda i: struct.pack("<IBIIQQIB", 7, 1, i, 10 * i, 0x100 + 4 * i, i, 0, 0)
        with tempfile.TemporaryDirectory() as d:
            path = pathlib.Path(d) / "marks.bin"; whole = b"".join(rec(i) for i in range(5)); path.write_bytes(whole[:3 * len(rec(0)) + 11])
            got, it = [], gc.events(d, meta)
            got.append(next(it))
            with open(path, "ab") as f: f.write(whole[3 * len(rec(0)) + 11:])
            got += it
        self.assertEqual([(e[2], e[4]) for e in got], [(i, 0x100 + 4 * i) for i in range(5)])

    def test_barriers_by_what_they_order(self):
        dec = gc.Decoder({"A64": ([(0xFFFFF0FF, 0xD50330BF, "dmb", [])], [])}, ["A64"])
        self.assertEqual([gc.name_of(dec, 4, w, 0) for w in (0xD5033BBF, 0xD5033FBF, 0xD50339BF, 0xD5033ABF)], ["dmb.full", "dmb.full", "dmb.ld", "dmb.st"])

    def test_kinds(self):
        for n, k in (("f_rec__rec_run_block_12", "run loop and links"), ("f_rec__rec_account_3", "run loop and links"), ("f_rec__spu_rec_run_9", "run loop and links"),
                     ("f_rec__rec_emit_one_4", "translator"), ("f_x86__x86_emit_1", "translator"), ("f_mips__r3000a_decode_7", "interpreter"),
                     ("kit_rec_step_12", "interpreter"), ("f_spu__spuv_decode_1", "machine (HLE, devices)"), ("f_spu__spu_wrch_1", "interpreter"), ("f_gsvk__gsvk_draw_2", "presenter and GPU"),
                     ("f_ps1__run_events_5", "machine (HLE, devices)")):
            self.assertEqual(gc.kind_of(n), k, n)

    def test_decoder_takes_the_most_specific(self):
        isas = {"X": (sorted([(0xF0, 0x10, "add", []), (0xFF, 0x1F, "nop", []), (0xF0, 0x20, "sub", [(0x0F, 0x03)])],
                             key=lambda e: -bin(e[0]).count("1")), [])}
        d = gc.Decoder(isas, ["X"])
        self.assertEqual([d(w) for w in (0x12, 0x1F, 0x21, 0x23)], ["add", "nop", "sub", "unknown"])


if __name__ == "__main__":
    unittest.main()
