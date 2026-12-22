#!/usr/bin/env python3
"""Analyze SPU/lcode JIT block dump, exact execution counts, and perf cycle samples.

Usage:
  1. Run 1 (unperturbed JIT + perf):
       XSPE_SPU_PROF=spu_blocks1.bin perf record -F 2000 -e cycles:u -o perf.data -- ./kit ...
  2. Run 2 (exact per-instance block counts):
       XSPE_SPU_PROF=spu_blocks2.bin XSPE_SPU_COUNT=spu_counts2.bin ./kit ...
  3. Analyze:
       python3 tools/spu-prof/analyze_spu_prof.py spu_blocks1.bin perf.data spu_blocks2.bin spu_counts2.bin
"""

import glob
import os
import re
import struct
import subprocess
import sys
import tempfile
from bisect import bisect_right
from collections import Counter, defaultdict

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
SPU_ISA_DIR = os.path.join(REPO_ROOT, "src", "isa", "spu")


def load_spu_decoder(isa_dir=SPU_ISA_DIR):
    """Parse defspu and definsn from src/isa/spu/*.lisp into (mask, val, name, form)."""
    form_bits = {
        ":rr": 11,
        ":ri7": 11,
        ":ri8": 10,
        ":ri10": 8,
        ":ri16": 9,
        ":ri18": 7,
        ":rrr": 4,
    }
    rules = [
        (0xFFE00000, 0x00000000, "stop", ":stop"),
        (0xFFE00000, 0x00200000, "lnop", ":lnop"),
    ]
    pat = re.compile(r"\(defspu\s+([^\s()]+)\s+(:[a-z0-9]+)\s+(#x[0-9a-fA-F]+|\d+)")
    for path in sorted(glob.glob(os.path.join(isa_dir, "*.lisp"))):
        with open(path, "r") as f:
            text = f.read()
        for m in pat.finditer(text):
            name, form, op_s = m.group(1).lower(), m.group(2).lower(), m.group(3)
            if form not in form_bits:
                continue
            nb = form_bits[form]
            op = int(op_s[2:], 16) if op_s.startswith("#x") else int(op_s)
            shift = 32 - nb
            mask = ((1 << nb) - 1) << shift
            val = op << shift
            rules.append((mask, val, name, form))
    rules.sort(key=lambda r: bin(r[0]).count("1"), reverse=True)
    return rules


def make_decode_fn(rules):
    cache = {}
    buckets = [[] for _ in range(16)]
    for r in rules:
        mask, val, name, form = r
        top_mask = (mask >> 28) & 0xF
        top_val = (val >> 28) & 0xF
        for t in range(16):
            if (t & top_mask) == top_val:
                buckets[t].append(r)

    def decode(word):
        k = word >> 21
        hit = cache.get(k)
        if hit is not None:
            return hit
        for mask, val, name, form in buckets[word >> 28]:
            if (word & mask) == val:
                cache[k] = (name, form)
                return name, form
        cache[k] = (f"unk_{k:03x}", ":unk")
        return cache[k]

    return decode


def fmt_spu_insn(word, decode):
    name, form = decode(word)
    rt = word & 0x7F
    ra = (word >> 7) & 0x7F
    rb = (word >> 14) & 0x7F
    if form == ":rr":
        return f"{name} ${rt},${ra},${rb}"
    if form == ":rrr":
        rc = word & 0x7F
        ra = (word >> 7) & 0x7F
        rb = (word >> 14) & 0x7F
        rt = (word >> 21) & 0x7F
        return f"{name} ${rt},${ra},${rb},${rc}"
    if form == ":ri7":
        i7 = (word >> 14) & 0x7F
        return f"{name} ${rt},${ra},{i7}"
    if form == ":ri8":
        i8 = (word >> 14) & 0xFF
        return f"{name} ${rt},${ra},{i8}"
    if form == ":ri10":
        i10 = (word >> 14) & 0x3FF
        if i10 >= 512:
            i10 -= 1024
        return f"{name} ${rt},{i10}(${ra})"
    if form == ":ri16":
        i16 = (word >> 7) & 0xFFFF
        if i16 >= 32768:
            i16 -= 65536
        return f"{name} ${rt},{i16}"
    if form == ":ri18":
        i18 = (word >> 7) & 0x3FFFF
        return f"{name} ${rt},0x{i18:x}"
    return f"{name} 0x{word:08x}"


def read_blocks(path):
    blocks = []
    with open(path, "rb") as f:
        magic = f.read(8)
        assert magic == b"SPUPROF1", f"bad magic: {magic!r}"
        (code_base,) = struct.unpack("<Q", f.read(8))
        while True:
            raw = f.read(7 * 4 + 8)
            if not raw:
                break
            assert len(raw) == 36
            bid, slot, pc, n, region_off, entry_off, total_bytes, mask = struct.unpack("<7IQ", raw)
            ipos = struct.unpack(f"<{n+1}I", f.read(4 * (n + 1)))
            words = struct.unpack(f"<{n}I", f.read(4 * n))
            code = f.read(total_bytes)
            blocks.append({
                "bid": bid,
                "slot": slot,
                "pc": pc,
                "n": n,
                "region_off": region_off,
                "entry_off": entry_off,
                "total_bytes": total_bytes,
                "mask": mask,
                "ipos": ipos,
                "words": words,
                "code": code,
            })
    return code_base, blocks


def read_counts(path):
    with open(path, "rb") as f:
        (nb,) = struct.unpack("<I", f.read(4))
        counts = struct.unpack(f"<{nb}Q", f.read(8 * nb))
    return counts


def disasm_slices(slices):
    """Batch disassemble unique x86-64 byte slices via objdump -> {bytes: (insn_count, [asm_lines])}."""
    uniq = list(set(slices))
    if not uniq:
        return {}
    offsets = []
    buf = bytearray()
    for b in uniq:
        start = len(buf)
        buf.extend(b)
        end = len(buf)
        offsets.append((start, end))
        pad = 16 + ((16 - (len(buf) % 16)) % 16)
        buf.extend(b"\xcc" * pad)

    with tempfile.NamedTemporaryFile(suffix=".bin", delete=False) as tf:
        tf.write(buf)
        tf_path = tf.name
    try:
        out = subprocess.check_output(
            ["objdump", "-D", "--no-show-raw-insn", "-b", "binary", "-m", "i386:x86-64", "-M", "intel", tf_path],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    finally:
        os.unlink(tf_path)

    line_re = re.compile(r"^\s*([0-9a-f]+):\s+(.+)$")
    parsed = []
    for line in out.splitlines():
        m = line_re.match(line)
        if m:
            addr = int(m.group(1), 16)
            asm = m.group(2).strip()
            if asm:
                parsed.append((addr, asm))

    res = {}
    pidx = 0
    np = len(parsed)
    for b, (start, end) in zip(uniq, offsets):
        while pidx < np and parsed[pidx][0] < start:
            pidx += 1
        lines = []
        j = pidx
        while j < np and parsed[j][0] < end:
            lines.append(parsed[j][1])
            j += 1
        pidx = j
        res[b] = (len(lines), lines)
    return res


def load_perf_samples(perf_data):
    """Return list of (cycles, ip) for /memfd:xspe-code samples, plus total cycles summary."""
    proc = subprocess.Popen(
        ["perf", "script", "-i", perf_data, "-F", "period,ip,dso"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        text=True,
    )
    jit_samples = []
    total_cycles = 0
    jit_cycles = 0
    dso_cycles = Counter()
    for line in proc.stdout:
        parts = line.split()
        if len(parts) < 3:
            continue
        try:
            period = int(parts[0])
            ip = int(parts[1], 16)
        except ValueError:
            continue
        dso = " ".join(parts[2:])
        total_cycles += period
        dso_cycles[dso] += period
        if "xspe-code" in dso:
            jit_cycles += period
            jit_samples.append((period, ip))
    proc.wait()
    return total_cycles, jit_cycles, dso_cycles, jit_samples


def main():
    if len(sys.argv) != 5:
        print(f"usage: {sys.argv[0]} spu_blocks1.bin perf.data spu_blocks2.bin spu_counts2.bin", file=sys.stderr)
        sys.exit(2)
    prof1_path, perf_path, prof2_path, counts2_path = sys.argv[1:5]

    rules = load_spu_decoder()
    decode = make_decode_fn(rules)
    print(f"Loaded {len(rules)} SPU decode rules.")

    base1, blocks1 = read_blocks(prof1_path)
    print(f"Run 1 (unperturbed): {len(blocks1)} SPU blocks, code_base=0x{base1:x}")

    _, blocks2 = read_blocks(prof2_path)
    counts2 = read_counts(counts2_path)
    assert len(blocks2) == len(counts2), f"{len(blocks2)} vs {len(counts2)}"
    key_counts = defaultdict(int)
    total_spu_exec_r2 = 0
    for b, c in zip(blocks2, counts2):
        key_counts[(b["pc"], b["words"])] += c
        total_spu_exec_r2 += c * b["n"]
    print(f"Run 2 (exact counts): {len(blocks2)} blocks, sum(runs * n) = {total_spu_exec_r2:,} SPU insns")

    matched_keys = set()
    for b in blocks1:
        k = (b["pc"], b["words"])
        if k not in matched_keys:
            b["runs"] = key_counts.get(k, 0)
            matched_keys.add(k)
        else:
            b["runs"] = 0
    matched_spu_insns = sum(b["runs"] * b["n"] for b in blocks1)
    print(f"Matched Run 1 <-> Run 2: {matched_spu_insns:,} / {total_spu_exec_r2:,} "
          f"({100.0*matched_spu_insns/max(1,total_spu_exec_r2):.2f}%)")

    total_cycles, jit_cycles, dso_cycles, jit_samples = load_perf_samples(perf_path)
    print(f"\nPerf total cycles: {total_cycles:,} | /memfd:xspe-code: {jit_cycles:,} "
          f"({100.0*jit_cycles/max(1,total_cycles):.2f}%)")
    for dso, cyc in dso_cycles.most_common(6):
        print(f"  DSO {dso}: {100.0*cyc/max(1,total_cycles):.2f}%")

    by_off = sorted(blocks1, key=lambda b: b["region_off"])
    starts = [b["region_off"] for b in by_off]

    spu_jit_cycles = 0
    ppu_jit_cycles = 0
    spu_prologue_cycles = 0
    spu_epilogue_cycles = 0
    spu_body_cycles = 0
    op_cycles = Counter()

    for b in blocks1:
        b["cycles"] = 0
        b["insn_cycles"] = [0] * b["n"]

    for period, ip in jit_samples:
        if ip < base1:
            ppu_jit_cycles += period
            continue
        off = ip - base1
        idx = bisect_right(starts, off) - 1
        if idx < 0:
            ppu_jit_cycles += period
            continue
        b = by_off[idx]
        rel = off - b["region_off"]
        if rel < 0 or rel >= b["total_bytes"]:
            ppu_jit_cycles += period
            continue
        spu_jit_cycles += period
        b["cycles"] += period
        ipos = b["ipos"]
        n = b["n"]
        if rel < ipos[0]:
            spu_prologue_cycles += period
        elif rel >= ipos[n]:
            spu_epilogue_cycles += period
        else:
            spu_body_cycles += period
            ii = bisect_right(ipos, rel, 0, n + 1) - 1
            if 0 <= ii < n:
                b["insn_cycles"][ii] += period
                op_name, _ = decode(b["words"][ii])
                op_cycles[op_name] += period

    print(f"JIT split: SPU blocks = {100.0*spu_jit_cycles/max(1,total_cycles):.2f}% of total CPU "
          f"(body {100.0*spu_body_cycles/max(1,spu_jit_cycles):.1f}%, "
          f"prologue {100.0*spu_prologue_cycles/max(1,spu_jit_cycles):.1f}%, "
          f"epilogue+link+cold {100.0*spu_epilogue_cycles/max(1,spu_jit_cycles):.1f}%) | "
          f"other JIT = {100.0*ppu_jit_cycles/max(1,total_cycles):.2f}%")

    active_blocks = [b for b in blocks1 if b["runs"] > 0 or b["cycles"] > 0]
    print(f"\nActive SPU blocks to disassemble: {len(active_blocks)} / {len(blocks1)}")
    slices = []
    for b in active_blocks:
        code = b["code"]
        ipos = b["ipos"]
        n = b["n"]
        slices.append(code[b["entry_off"]:ipos[0]])
        for i in range(n):
            slices.append(code[ipos[i]:ipos[i + 1]])
    dis = disasm_slices(slices)
    print(f"Disassembled {len(dis)} unique x86-64 code slices.")

    op_dyn_spu = Counter()
    op_dyn_host = Counter()
    op_host_min = {}
    op_host_max = {}
    op_sample_asm = {}
    op_sample_weight = Counter()

    total_dyn_host_body = 0
    total_dyn_host_pro = 0
    total_dyn_spu = 0

    for b in active_blocks:
        code = b["code"]
        ipos = b["ipos"]
        n = b["n"]
        runs = b["runs"]
        pro_n = dis[code[b["entry_off"]:ipos[0]]][0]
        h_list = []
        for i in range(n):
            sl = code[ipos[i]:ipos[i + 1]]
            hc, lines = dis[sl]
            h_list.append(hc)
            op_name, _ = decode(b["words"][i])
            if runs > 0:
                op_dyn_spu[op_name] += runs
                op_dyn_host[op_name] += runs * hc
                if op_name not in op_host_min or hc < op_host_min[op_name]:
                    op_host_min[op_name] = hc
                if op_name not in op_host_max or hc > op_host_max[op_name]:
                    op_host_max[op_name] = hc
                w = runs * hc
                if w > op_sample_weight[op_name]:
                    op_sample_weight[op_name] = w
                    op_sample_asm[op_name] = (hc, fmt_spu_insn(b["words"][i], decode), lines, (b["mask"] >> i) & 1)
        b["pro_host"] = pro_n
        b["insn_host"] = h_list
        b["body_host"] = sum(h_list)
        b["dyn_host"] = runs * b["body_host"]
        total_dyn_host_body += runs * b["body_host"]
        total_dyn_host_pro += runs * pro_n
        total_dyn_spu += runs * n

    print(f"Total dynamic SPU insns: {total_dyn_spu:,}")
    print(f"Total dynamic host insns (SPU body only): {total_dyn_host_body:,} "
          f"({total_dyn_host_body/max(1,total_dyn_spu):.2f} host/SPU)")
    print(f"Total dynamic host insns (prologue): {total_dyn_host_pro:,} "
          f"({total_dyn_host_pro/max(1,total_dyn_spu):.2f} host/SPU)")

    print("\n" + "=" * 100)
    print("TOP 20 HOTTEST SPU BLOCKS (ranked by perf cycles)")
    print("=" * 100)
    top20 = sorted(active_blocks, key=lambda b: b["cycles"], reverse=True)[:20]
    top20_cyc = sum(b["cycles"] for b in top20)
    print(f"Top 20 blocks account for {100.0*top20_cyc/max(1,spu_jit_cycles):.2f}% of all SPU JIT cycles "
          f"({100.0*sum(b['dyn_host'] for b in top20)/max(1,total_dyn_host_body):.2f}% of dynamic body host insns)\n")
    print(f"{'#':>2} {'PC':>7} {'SPU%':>6} {'Tot%':>5} {'Runs':>11} {'SPU':>4} {'Host':>5} {'H/S':>5} {'DynHost(M)':>10}  Top opcodes")
    for rank, b in enumerate(top20, 1):
        op_h = Counter()
        for w, hc in zip(b["words"], b["insn_host"]):
            op_h[decode(w)[0]] += hc
        top_ops = ", ".join(f"{k}:{v}" for k, v in op_h.most_common(5))
        print(f"{rank:2d} 0x{b['pc']:05x} {100.0*b['cycles']/max(1,spu_jit_cycles):5.2f}% "
              f"{100.0*b['cycles']/max(1,total_cycles):4.2f}% {b['runs']:11,d} {b['n']:4d} "
              f"{b['body_host']:5d} {b['body_host']/max(1,b['n']):5.1f} "
              f"{b['dyn_host']/1e6:10.1f}  {top_ops}")

    print("\n" + "=" * 100)
    print("SPU OPCODES RANKED BY DYNAMIC HOST INSTRUCTIONS (host_insns/SPU * dynamic_runs)")
    print("=" * 100)
    print(f"{'#':>2} {'Opcode':<10} {'Runs(M)':>9} {'H/SPU':>6} {'Min':>4} {'Max':>4} {'DynHost(M)':>11} {'Host%':>6} {'Cyc%':>6} {'SPU%':>6}")
    op_rows = sorted(op_dyn_host.keys(), key=lambda k: op_dyn_host[k], reverse=True)
    for rank, op in enumerate(op_rows[:25], 1):
        runs = op_dyn_spu[op]
        dh = op_dyn_host[op]
        avg = dh / max(1, runs)
        hp = 100.0 * dh / max(1, total_dyn_host_body)
        cp = 100.0 * op_cycles[op] / max(1, spu_body_cycles)
        sp = 100.0 * runs / max(1, total_dyn_spu)
        print(f"{rank:2d} {op:<10s} {runs/1e6:9.2f} {avg:6.2f} {op_host_min[op]:4d} {op_host_max[op]:4d} "
              f"{dh/1e6:11.1f} {hp:5.2f}% {cp:5.2f}% {sp:5.2f}%")


if __name__ == "__main__":
    main()
