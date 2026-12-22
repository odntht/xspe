#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""guest_cost.py - where a recompiled guest's time goes, for every guest of a kit, on a kit that exists.

  guest_cost.py run --out DIR [--after S | --when REGEX] [--seconds S] [--stdin FILE] -- KIT ARGS...
  guest_cost.py report DIR [--top N]

Linux on x86-64 with an AMD core that has IBS (perf's ibs_op with swfilt, Linux 6.14 and later); no root. The kit is not
changed: its block tables (src/rec/block.lisp, lcode.lisp), code region and run counters are symbols of the program,
read from the running process. Three measurements, one run:

  - what ran, and how often: IBS tags one host op in N and names its exact address, with no skid (cnt_ctl=1: N counts
    ops, not time). A block's executions are the ops found in the part of it that every pass runs, over that part's
    length; their sum times the blocks' lengths is checked against the kit's own count of guest instructions run.
  - whose it is: hardware watchpoints (ptrace, marks.c) on *REC-NATIVE-BEFORE*, which
    the translators set as each guest instruction starts and once at the body's end, where *REC-POS* is read. Prologue, each instruction's body, and the exit with its link are told apart as they were
    written, not fitted. It needs the build's kit_shared.h, which gives those variables' places in the thread.
  - time: cycles:u, sampled by the core's counter (it lands an instruction or two late: good for a block's parts, less
    so for a guest instruction of two host ones).

A guest's instructions get their names from its ISA's DEFINSNs: ctil reads the kit's own list of files up to the ISA's
(gen/kit.rsp beside the kit) and tools/prof/isadump.lisp prints them.
"""
import argparse, bisect, collections, json, os, pathlib, pickle, re, shutil, signal, struct, subprocess, sys, threading, time

HERE = pathlib.Path(__file__).resolve().parent
OPS_EVENT = 'ibs_op/cnt_ctl=1,swfilt=1,period={}/u'       # the period in the event: perf's -c is one for all events
RATE = 15000                              # samples of each event a CPU second, and three times that a second: the kernel throttles at some 65000
LEAST = 250_000                           # the shortest period: a second in which the kit waited says too little, and 5 G ops a second at 250,000 are 20000 samples
FIELDS = ('insn_index', 'pos', 'insn_pc', 'insn_word')     # what a mark reads of the translating thread; then the region's bytes and a byte or word
# The marks: writes of these stop the thread (one debug register each). N: *REC-NATIVE-BEFORE*, set as each instruction starts
# and once at the body's end. I: *REC-INSN-INDEX*, for the RSP's translator, which has no N. For VU1's (src/rec/vu.lisp): B
# *VU-REC-BK-OWED*, each pair's timing begins; P *REC-INSN-PC*, its upper's plan begins; X *REC-PC-EXACT*, its lower begins, and ends
MARKS = {'N': 'g_rec__Srec_native_beforeS', 'I': 'g_rec__Srec_insn_indexS', 'P': 'g_rec__Srec_insn_pcS', 'B': 'g_rec__Svu_rec_bk_owedS',
         'X': 'g_rec__Srec_pc_exactS'}
COUNTERS = {0: 'entered', 1: 'ran', 2: 'ran_native', 6: 'local_entered', 7: 'local_ran', 8: 'local_ran_native',
            9: 'linked', 10: 'local_linked', 12: 'probed', 13: 'local_probed'}   # block.lisp, lcode.lisp

# ---- the kit's symbols and its thread state ------------------------------------------------------------------------

def symbols(kit):
    """name -> (value, size) of the kit's symbols, and the sorted list of its functions"""
    out = subprocess.run(['nm', '-S', str(kit)], capture_output=True, text=True, check=True).stdout
    table, funcs = {}, []
    for line in out.splitlines():
        f = line.split()
        if len(f) == 4:
            table[f[3]] = (int(f[0], 16), int(f[1], 16))
            if f[2] in 'tTwW': funcs.append((int(f[0], 16), int(f[1], 16), f[3]))
    funcs.sort()
    return table, funcs


def tls_places(header):
    """field -> (offset, bytes) in struct ctil_tls_state, from the build's kit_shared.h (scalars and arrays of them), and its size"""
    text = pathlib.Path(header).read_text()
    m = re.search(r'typedef struct ctil_tls_state \{(.*?)\} ctil_tls_state_t;', text, re.S)
    if not m: sys.exit(f'guest_cost: {header} declares no struct ctil_tls_state')
    at, places, most = 0, {}, 1
    for typ, name, n in re.findall(r'(\w+) (\w+)(?:\[(\d+)\])?;', m[1]):
        w = {'uint8_t': 1, 'int8_t': 1, 'uint16_t': 2, 'int16_t': 2, 'uint32_t': 4, 'int32_t': 4, 'float': 4}.get(typ, 8)
        at = (at + w - 1) // w * w
        places[name] = (at, w); at += w * int(n or 1); most = max(most, w)
    return places, (at + most - 1) // most * most


def tp_offset(kit, value):
    """a TLS symbol's place from the thread pointer (the program's own block lies below it)"""
    for line in subprocess.run(['readelf', '-lW', str(kit)], capture_output=True, text=True, check=True).stdout.splitlines():
        f = line.split()
        if f and f[0] == 'TLS':
            size, align = int(f[5], 16), int(f[-1], 16)
            return value - (size + align - 1) // align * align
    sys.exit(f'guest_cost: {kit} has no thread-local block')


def stat_lines(path):
    """the counted lines of perf stat -x, : [count, unit, event, nanoseconds counted, ...]"""
    return [f for f in (l.split(',') for l in open(path)) if len(f) > 3 and f[0].replace('.', '').isdigit()]


# ---- the run -------------------------------------------------------------------------------------------------------

class Run:
    def __init__(self, a, cmd):
        self.a, self.cmd = a, cmd
        self.kit = pathlib.Path(shutil.which(cmd[0]) or cmd[0]).resolve()
        self.sym, _ = symbols(self.kit)
        self.out = pathlib.Path(a.out); self.out.mkdir(parents=True, exist_ok=True)
        self.g = guest_of(a, self.kit); build = pathlib.Path(a.build or self.kit.parent); header = build / 'kit_shared.h'
        self.meta = {'machine': self.g['machine'], 'build': str(build.resolve())}
        self.marks, self.reads, self.absent = [], [], []
        if a.no_map: print('guest_cost: --no-map: the bodies are not told apart by guest instruction')
        else:                                           # a kit of before the thread-state struct has each variable by its name
            p, tls = {}, 0
            if 'ctil_tls' in self.sym:
                if not header.is_file(): sys.exit(f'guest_cost: no {header} (--build DIR, the tree this kit was built in, or --no-map)')
                (p, end), tls = tls_places(header), tp_offset(self.kit, self.sym['ctil_tls'][0])
                if end != self.sym['ctil_tls'][1]: sys.exit(f"guest_cost: {header} is not of this kit: its thread state has {end} bytes, the kit's {self.sym['ctil_tls'][1]}")
            own = re.findall(r'([0-9a-f]+)\s+(\d+) TLS .* (g_rec__\w+)$', subprocess.run(['readelf', '-sW', str(self.kit)], capture_output=True, text=True).stdout, re.M)
            p.update({n: (tp_offset(self.kit, int(v, 16)) - tls, int(w)) for v, w, n in own})
            place = lambda n: f't{tls + p[n][0]}:{p[n][1]}' if n in p else f'{self.sym[n][0]:x}:{self.sym[n][1]}' if n in self.sym else None
            self.marks = [(k, place(MARKS[k])) for k in self.g.get('marks', 'N') if place(MARKS[k])]
            if self.marks[:1] != [('N', place(MARKS['N']))]: sys.exit(f'guest_cost: {header} has no *REC-NATIVE-BEFORE*')
            pos = place('g_rec__Srec_posS')
            for k in FIELDS[:3]:
                if not place(f'g_rec__Srec_{k}S'): sys.exit(f'guest_cost: {self.kit} keeps no *REC-{k.upper().replace("_", "-")}*: --no-map, or a newer kit')
            # a guest through the hooks has no *REC-INSN-WORD*, and most no byte of their own: a place to read there, and 0 kept (EVENTS)
            self.absent = [k for k, n in (('word', 'g_rec__Srec_insn_wordS'), ('extra', self.g.get('extra'))) if not place(n)]
            self.reads = [place(f'g_rec__Srec_{k}S') or pos for k in FIELDS] + [f"{self.sym['code_used'][0]:x}:4", place(self.g.get('extra')) or pos]
        self.counts_at = tp_offset(self.kit, self.sym['kit_rec_counts_mine'][0]) if 'kit_rec_counts_mine' in self.sym else None
        self.base, self.pid, self.go = 0, 0, threading.Event()

    def start(self):
        """the kit under marks.c, its output through a pipe to kit.log"""
        tracer = self.out / 'marks'
        subprocess.run(['cc', '-O2', '-o', str(tracer), str(HERE / 'marks.c')], check=True)
        cmd = [tracer, self.out / 'marks.bin', self.out / 'threads', f"{self.sym['main'][0]:x}", *(m for _, m in self.marks), '--', *self.reads, '--', self.kit, *self.cmd[1:]]
        self.proc = subprocess.Popen(['stdbuf', '-oL', '-eL', *map(str, cmd)], stdin=open(self.a.stdin or os.devnull), stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        while not self.base:
            if self.proc.poll() is not None: sys.exit(f'guest_cost: {self.kit} ended with {self.proc.returncode} before it ran')
            time.sleep(0.02)
            first = (self.out / 'threads').read_text().splitlines()[:1] if (self.out / 'threads').is_file() else []
            if first: self.pid, self.base = int(first[0].split()[0]), int(first[0].split()[1], 16)

    def threads(self):
        """thread -> its thread pointer, of those that run now: an ended one's memory is another's by now"""
        now = {int(d) for d in os.listdir(f'/proc/{self.pid}/task')}
        return {t: fs for t, fs in ((int(l.split()[0]), int(l.split()[1], 16)) for l in (self.out / 'threads').read_text().splitlines()[1:] if len(l.split()) == 2) if t in now}

    def ended(self): return self.proc.poll() is not None

    # what is read from the process
    def mem(self, at, n):
        with open(f'/proc/{self.pid}/mem', 'rb', 0) as f:
            f.seek(at); parts = []
            while n:
                b = f.read(min(n, 1 << 26))
                if not b: raise OSError(f'short read at {at:x}')
                parts.append(b); n -= len(b)
        return b''.join(parts)

    def var(self, name, n=None):
        s = self.sym.get(name)
        return self.mem(self.base + s[0], n or s[1]) if s else None

    def word(self, name): b = self.var(name); return int.from_bytes(b, 'little') if b else 0

    def counters(self):
        """the kit's own counts: the running threads', and those of the threads that ended (unix.c's rec_counts_gone)"""
        c = collections.Counter(); gone = self.var('rec_counts_gone')
        parts = [gone[:112]] if gone else []
        for fs in self.threads().values() if self.counts_at is not None else []:
            try: parts.append(self.mem(fs + self.counts_at, 112))
            except OSError: continue                    # it ended since
        for v in (struct.unpack('<14Q', b) for b in parts):
            for k, n in COUNTERS.items(): c[n] += v[k]
        for g in ('ran', 'ran_native', 'entered'): c['g_' + g] = self.word(f'g_rec__Srec_{g}S')      # an older kit's
        return dict(c)

    def cpu(self):
        t = {}
        for d in os.listdir(f'/proc/{self.pid}/task'):
            try: s = open(f'/proc/{self.pid}/task/{d}/stat').read()
            except OSError: continue
            f = s[s.rindex(')') + 2:].split(); t[int(d)] = (s[s.index('(') + 1:s.rindex(')')], int(f[11]), int(f[12]))
        return t

    def record(self): return {'marks': ''.join(k for k, _ in self.marks), 'reads': [int(r.split(':')[1]) for r in self.reads], 'absent': self.absent}

    def snapshot(self):
        s = {'base': self.base, 'kit': str(self.kit)}
        for m in ('tag', 'entry', 'len', 'held', 'held_at'):
            s['rec_' + m] = self.var(f'g_rec__Srec_{m}S')
        for m in ('tag', 'at', 'len', 'entry', 'held', 'held_at', 'pool'):
            s['lcode_' + m] = self.var(f'g_rec__Slcode_{m}S')
        s['used'] = self.word('code_used'); s['code_base'] = self.word('code_base'); s['resets'] = self.word('code_resets')
        s['code'] = self.mem(s['code_base'], s['used']) if s['code_base'] else b''
        s['maps'] = open(f'/proc/{self.pid}/maps').read()
        # the words of the blocks found by address: guest memory's, each guest's own way (FETCH)
        if s['rec_tag'] and self.g['fetch']:
            membase, words, held = self.word('kit_mem'), {}, int.from_bytes(s['rec_held'], 'little')
            want = {(struct.unpack_from('<Q', s['rec_tag'], 8 * x)[0] - 1, s['rec_len'][x]) for x in struct.unpack_from(f'<{held}I', s['rec_held_at'])}
            if self.marks:                              # and of the blocks dropped since, as memory is now
                want |= {(t[0] | (t[4] << 32 if self.g['address'][2] == 0 else 0), t[5]) for t in translations(events(self.out, self.record())) if t[0] is not None}
            for key, n in want:
                if key > 0 and n:
                    try: words[key, n] = self.g['fetch'](self, membase, key, n)
                    except OSError: words[key, n] = None
            s['words'] = words
        return s

    def window(self):
        """wait for the window's start, count, sample, and read the tables at its end"""
        a, t0, pid = self.a, time.monotonic(), str(self.pid)
        while a.when and not self.go.wait(0.2):
            if self.ended(): sys.exit(f'guest_cost: the kit ended and no line matched {a.when!r}')
        end = time.monotonic() + a.after
        while time.monotonic() < end:
            if self.ended(): sys.exit(f'guest_cost: the kit ended with {self.proc.returncode} before the window')
            time.sleep(0.1)
        if a.period: period, cper = a.period // 16 * 16, a.period
        else:                                           # a CPU second's ops give the period of RATE samples
            self.child(['perf', 'stat', '-x,', '-e', 'ex_ret_ops:u,cycles:u', '-p', pid, '-o', str(self.out / 'rate'), '--', 'sleep', '1'])
            rate = {f[2].split(':')[0]: (float(f[0]), float(f[3]) / 1e9) for f in stat_lines(self.out / 'rate') if float(f[3])}
            if 'ex_ret_ops' not in rate: sys.exit(f'guest_cost: perf stat gave no ops: {open(self.out / "rate").read()}')
            period, cper = (max(least, int(n / cpus / min(RATE, 3 * RATE / cpus))) for least, (n, cpus) in ((LEAST, rate['ex_ret_ops']), (LEAST, rate['cycles'])))
            period = period // 16 * 16
        meta = {**self.meta, **self.record(), 'cmd': self.cmd, 'started_after_s': round(time.monotonic() - t0, 1), 'ops_period': period, 'cycles_period': cper,
                'load_before': os.getloadavg(), 'resets_before': self.word('code_resets')}
        c0, u0, w0, f0 = self.counters(), self.cpu(), time.monotonic(), self.frames
        self.child(['perf', 'record', '-m', '128', '-e', OPS_EVENT.format(period), '-e', f'cycles/period={cper}/u', '-p', pid, '-o', str(self.out / 'perf.data'), '--',
                    'perf', 'stat', '-x,', '-e', 'ex_ret_ops:u,instructions:u,cycles:u', '-p', pid, '-o', str(self.out / 'stat'), '--', 'sleep', str(a.seconds)])
        if self.ended(): sys.exit('guest_cost: the kit ended inside the window: fewer --seconds or more frames')
        c1, u1, w1, f1 = self.counters(), self.cpu(), time.monotonic(), self.frames
        snap = self.snapshot()
        meta.update(window_s=w1 - w0, frames=f1 - f0, counters={k: c1[k] - c0.get(k, 0) for k in c1}, load_after=os.getloadavg(),
                    threads={t: (n, u - u0.get(t, (0, 0, 0))[1], k - u0.get(t, (0, 0, 0))[2]) for t, (n, u, k) in u1.items()})
        pickle.dump(snap, open(self.out / 'snap.pickle', 'wb')); (self.out / 'meta.json').write_text(json.dumps(meta, indent=1))
        print(f"guest_cost: window of {w1 - w0:.1f} s done, {(self.out / 'marks.bin').stat().st_size >> 20} MiB of marks, {snap['used']} bytes of code", flush=True)

    def child(self, cmd):
        r = subprocess.run(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=open(self.out / 'perf.err', 'a'))
        if r.returncode: sys.exit(f"guest_cost: {' '.join(cmd[:2])} ended with {r.returncode}: {open(self.out / 'perf.err').read()[-900:]}")

    def main(self):
        self.frames = 0; rx = re.compile(self.a.when) if self.a.when else None
        self.start()

        def reader():
            with open(self.out / 'kit.log', 'w') as log:
                for line in self.proc.stdout:
                    line = line.decode(errors='replace'); log.write(line); log.flush()
                    if line.startswith('frame '): self.frames += 1                      # --frame-hashes
                    elif m := re.match(r'ok frame (\d+)$', line): self.frames = int(m[1])      # the control mode's run N
                    if rx and rx.search(line): self.go.set()
        threading.Thread(target=reader, daemon=True).start()
        try: self.window()
        finally:
            if not self.ended(): os.kill(self.pid, signal.SIGKILL)
            self.proc.wait(30)


def events(out, meta):
    """marks.c's records -> (thread, hit, index, pos, pc, word, region used, extra): HIT's bits as TRANSLATIONS takes them"""
    st = struct.Struct('<IB' + ''.join({1: 'B', 4: 'I', 8: 'Q'}[n] for n in meta['reads'])); marks = meta['marks']
    word, extra = ('word' not in meta['absent']) * 1, ('extra' not in meta['absent']) * 1
    hits = [sum(1 << 'NIPBX'.index(k) for i, k in enumerate(marks) if h >> i & 1) for h in range(16)]
    with open(pathlib.Path(out) / 'marks.bin', 'rb') as f:
        rest = b''                                      # the tracer may still write: a record cut at the file's end is read with what follows
        while b := f.read(st.size * 65536):
            b = rest + b; whole = len(b) // st.size * st.size; rest = b[whole:]
            for r in st.iter_unpack(b[:whole]): yield r[0], hits[r[1]], r[2], r[3], r[4], r[5] * word, r[6], r[7] * extra


# ---- the report ----------------------------------------------------------------------------------------------------

FUSE = re.compile(r'(cmp|test|add|sub|and|or|xor|inc|dec)[bwlq]?$'); JCC = re.compile(r'j(?!mp)\w+$')
MANY = re.compile(r'(call|ret|i?div|mul|xchg|lock|rep|cpuid|leave|pushf|popf|rdtsc|mfence|v?p?gather|v?pscatter|vzero|bnd|cmpxchg)')


def disassemble(code, spans):
    """[(start, end)] of the region -> {start: [(at, bytes, mnemonic, jump target or None, operands)]}; each span padded, so that data after
    one block's code does not shift the next one's reading"""
    image, where = bytearray(), []
    for a, b in spans:
        where.append((len(image), a)); image += code[a:b] + b'\x90' * 32
    path = pathlib.Path(os.environ.get('TMPDIR', '/tmp')) / f'guest_cost-{os.getpid()}.bin'; path.write_bytes(image)
    try: text = subprocess.run(['objdump', '-D', '-b', 'binary', '-m', 'i386:x86-64', '--insn-width=16', str(path)], capture_output=True, text=True, check=True).stdout
    finally: path.unlink()
    out, k = {a: [] for a, _ in spans}, 0
    for line in text.splitlines():
        f = line.split('\t')
        if len(f) < 3: continue
        at = int(f[0].strip()[:-1], 16)
        while k + 1 < len(where) and where[k + 1][0] <= at: k += 1
        off, a = where[k]; at = at - off + a
        if at >= spans[k][1]: continue
        w = f[2].split(); m = w[0]
        while m in ('lock', 'rep', 'repz', 'repnz', 'data16', 'cs', 'ds', 'notrack', '{evex}', '{vex}') and len(w) > 1: w = w[1:]; m = m + ' ' + w[0]
        t = None
        if m[0] == 'j' and len(w) > 1 and w[1].startswith('0x'): t = int(w[1], 16) - off + a
        out[a].append((at, len(f[1].split()), m, t, w[1] if len(w) > 1 else ''))
    return out


def executions(insns, ops):
    """{address: how often it ran, in samples} of a block's instructions: each run of them with one entry and one exit has one
    count, the mean of the samples over its ops (a compare and its branch are one op; an instruction of several is left out)"""
    leaders = {insns[0][0]} if insns else set()
    for at, n, m, t, *_ in insns:
        if m[0] == 'j' or m.startswith('ret'):
            leaders.add(at + n)
            if t is not None: leaders.add(t)
    runs, cur = {}, []
    def close():
        if not cur: return
        units, i = [], 0
        while i < len(cur):
            at, _, m = cur[i][:3]
            if i + 1 < len(cur) and FUSE.match(m) and JCC.match(cur[i + 1][2]):
                units.append(ops.get(at, 0) + ops.get(cur[i + 1][0], 0)); i += 2; continue
            if not MANY.match(m): units.append(ops.get(at, 0))
            i += 1
        e = sum(units) / len(units) if units else sum(ops.get(x[0], 0) for x in cur) / len(cur)
        for x in cur: runs[x[0]] = e
    for x in insns:
        if x[0] in leaders: close(); cur = []
        cur.append(x)
    close()
    return runs


BRANCH = re.compile(r'(t\.)?(b(?!ic|f[a-z]|it|if|rev|sl\b|sl-)|j|ret|cbn?z|tbn?z|u\.)')         # by the ISAs' own names
LOADS = re.compile(r'(t\.)?(l(?!sl|sr|ui|og|nop)|s(?=[bhwdq](\b|[lr]\b|c[12]|-)|wc|dc|qc|t[^o])|push|pop|stm|psq_)')
MOVE = re.compile(r'(v?mov\w*|v?pmov[sz]x\w*|v?lddqu|kmov\w)$'); MEMORY = re.compile(r'(-?0x[0-9a-f]+)?\(([^)]*)\)')


def access(m, operands, state):
    """what a host instruction of a body does with memory: moves the guest's STATE (its register) to or from a register,
    computes with it in place, reaches other memory, or None"""
    x = MEMORY.search(operands)
    if not x or m.startswith(('lea', 'nop')): return None
    base = x[2].split(',')
    if base[0] != state: return 'other memory'
    if not MOVE.match(m): return 'state in place'
    return 'state store' if operands.endswith(')') else 'state load'


def isa_table(a, g, out):
    """ISA name -> its encodings, the most specific first, and its instructions' names in definition order"""
    cache = pathlib.Path(out) / 'isa.txt'
    if not cache.is_file():
        rsp = pathlib.Path(a.build or '.') / 'gen/kit.rsp'
        if not rsp.is_file(): sys.exit(f'guest_cost: no {rsp} (--build DIR, a tree of this machine)')
        files = []
        for f in rsp.read_text().replace('"', '').split():
            files.append(f)
            if re.search(g['files'], f): break
        ctil = a.ctil or str(rsp.parent.parent / 'tools/ctil/ctil')
        r = subprocess.run([ctil, '--workers', '2', '--eval', *files, str(HERE / 'isadump.lisp')], capture_output=True, text=True)
        if r.returncode: sys.exit(f'guest_cost: {ctil} on the ISAs of {rsp}: {r.stderr[-600:]}')
        cache.write_text(r.stdout)
    isas, cur = {}, None
    for line in cache.read_text().splitlines():
        f = line.split()
        if f and f[0] == 'isa': cur = isas[f[1]] = ([], [])
        elif f and f[0] == 'i':
            m, v = int(f[1], 16), int(f[2], 16)
            cur[0].append((m, v, f[3].lower(), [tuple(int(x, 16) for x in e.split('/')) for e in f[4:]])); cur[1].append(f[3].lower())
    for enc, _ in isas.values(): enc.sort(key=lambda e: -bin(e[0]).count('1'))
    return isas


class Decoder:
    def __init__(self, isas, names):
        self.enc = [isas[n][0] for n in names]; self.memo = {}

    def __call__(self, word, k=0):
        r = self.memo.get((word, k))
        if r is None:
            r = next((n for m, v, n, ex in self.enc[k] if word & m == v and not any(word & a == b for a, b in ex)), 'unknown')
            self.memo[word, k] = r
        return r


def translations(events, wanted=None):
    """the marks the watchpoints left -> [(guest pc of the first instruction, [(pos, pc, word, which, part)], end pos, where in the
    region it goes if its thread commits next, an A32 guest's T bit, its instructions)] in order. WHICH counts the instructions;
    PART is '' for one, and for a VU's pair each of 'timing', 'upper' and 'lower' as they come, WORD 1 where its own code begins. WANTED: the first pcs kept (None: all)"""
    N, I, P, B, X = 1, 2, 4, 8, 16; per, out = {}, []

    class Block:
        def __init__(self, used, extra, vu):
            self.at, self.extra, self.vu, self.marks, self.last, self.seen = used + 15 & ~15, extra, vu, [], -1, False
            self.x, self.n, self.pc = 0, 0, None        # a VU block's: the pair's X marks so far, its pairs, its first pc

    def close(tid, end):
        b = per.pop(tid, None)
        if b and b.marks and (wanted is None or b.vu or b.marks[0][1] & 0xFFFFFFFF in wanted): out.append((b.pc if b.vu else b.marks[0][1], b.marks, end, b.at, 0 if b.vu else b.extra, b.n if b.vu else len(b.marks)))

    for tid, hit, index, pos, pc, word, used, extra in events:
        b = per.get(tid)
        if hit & (B | X | P) and not hit & (N | I):
            if hit & B:
                if not b or not b.vu or extra == 0 and pos < b.last: close(tid, None); b = per[tid] = Block(used, 0, True)
                if extra: b.marks.append((pos, None, 0, b.n, 'timing')); b.x = 0; b.n += 1
                b.last = pos
            elif b and b.vu and b.marks:
                if hit & P and b.x < 2:                 # a plan's code begins: one the block only calls has no such mark
                    b.marks.append((pos, pc, 1, b.n - 1, 'lower' if b.x else 'upper')); b.pc = pc - 8 * (b.n - 1) if b.pc is None else b.pc
                elif hit & X: b.x += 1; b.marks.append((pos, pc, 0, b.n - 1, 'lower' if b.x == 1 else 'timing'))
                b.last = pos
            continue
        if hit & I and index == 0 or hit & N and index == 0 and not (b and not b.vu and b.last == 0): close(tid, None); b = per[tid] = Block(used, extra, False)
        if not b or b.vu: continue
        if hit & I: b.marks.append((pos, pc, word, index, '')); b.last, b.seen = index, False
        elif b.last == index and b.seen: close(tid, pos)
        elif b.last == index: b.marks[-1] = (pos, pc, word, index, ''); b.seen = True      # the same instruction's I came before
        else: b.marks.append((pos, pc, word, index, '')); b.last, b.seen = index, True
    return out


PACKAGES = [                                            # a function's C name -> what it is; the first that matches
    ('machine (HLE, devices)', r'f_spu__spuv_'),         # the sound chip's voices (src/dev/audio/spu), not the CPU of the same name
    ('run loop and links', r'f_rec__(rec|\w+_rec)_(run|account)'),
    ('interpreter', r'f_mips__\w+_decode'),            # its own step's; a translator decodes too, a small part
    ('translator', r'f_x86__(?!x86_step)|f_rec_emit|f_rec__.*(emit|translat|compile|_native|count_one|choose|vbegin|insn_|block_|commit|insert|idiom|plan|ends|'
                   r'prologue|pool|_fields|field_|form|link_guard|temp|x86|alias|flush|patch|mov|state_|need_|flag|note|vreg|xmm|probe_stub|jid)|f_\w+__(peek|code_mark)|f_(a32|a64|ppc|spu|vu)__\w*decode'),
    ('run loop and links', r'f_rec__|f_lcode_|kit_rec_(board|link|counts|space)|kit_host_(code|rec|lcode)|f_\w+__(cpu_(steps|block|run)|lcode_|code_drop|r\w+_run\b)'),
    ('interpreter', r'kit_\w*rec_\w*step|kit_vu_rec|f_(mips|ppu|spu|arm|a32|a64|vu|ppc|sh4?|z80|m68k)__'),
    ('presenter and GPU', r'f_(gfx|present|gsvk|grv\w*|isel|vk|spirv|win|sdl|gxvk|rsxvk|\w*vk)__|kit_\w*(vk|gfx|present|win)_'),
]


def kind_of(name):
    for k, rx in PACKAGES:
        if re.match(rx, name): return k
    return 'machine (HLE, devices)'


def report(a):
    out = pathlib.Path(a.dir); snap = pickle.load(open(out / 'snap.pickle', 'rb')); meta = json.loads((out / 'meta.json').read_text())
    kit = snap['kit']; a.machine = a.machine or meta.get('machine'); a.build = a.build or meta.get('build'); g = guest_of(a, kit)
    isas = isa_table(a, g, out); code, P = snap['code'], meta['ops_period']
    # the samples, by place
    maps = []
    for l in snap['maps'].splitlines():
        f = l.split(None, 5); lo, hi = (int(x, 16) for x in f[0].split('-'))
        if 'x' in f[1]: maps.append((lo, hi, int(f[2], 16), f[5] if len(f) > 5 else '?'))
    los = [m[0] for m in maps]; _, funcs = symbols(kit); fat = [f[0] for f in funcs]
    txt = subprocess.run(['perf', 'script', '-i', str(out / 'perf.data'), '-F', 'tid,event,ip'], capture_output=True, text=True).stdout
    hot = {'o': collections.Counter(), 'c': collections.Counter()}; total = collections.Counter(); elsewhere = {'o': collections.Counter(), 'c': collections.Counter()}
    cb, used = snap['code_base'], snap['used']
    for l in txt.splitlines():
        f = l.split()
        if len(f) < 3: continue
        e, ip = 'o' if 'ibs_op' in l else 'c', int(f[-1], 16); total[e] += 1
        if cb <= ip < cb + used: hot[e][ip - cb] += 1
        else: elsewhere[e][ip] += 1
    # the blocks: (region entry, guest, table slot)
    blocks = []
    for pre, which in (('rec', 'address'), ('lcode', 'local')):
        if not snap[pre + '_tag'] or not g[which]: continue
        held = int.from_bytes(snap[pre + '_held'], 'little'); w = 'Q' if pre == 'rec' else 'I'; sz = 8 if pre == 'rec' else 4
        for slot in struct.unpack_from(f'<{held}I', snap[pre + '_held_at']):
            tag = struct.unpack_from('<' + w, snap[pre + '_tag'], sz * slot)[0]; n = snap[pre + '_len'][slot]
            blocks.append((struct.unpack_from('<I', snap[pre + '_entry'], 4 * slot)[0], which, slot, tag - 1, n))
    blocks.sort()
    # the marks of the blocks that ran, and the one before each (its samples may be this one's epilogue); all, where dropped blocks ran
    entry = [b[0] for b in blocks]; ran = {bisect.bisect_right(entry, at) - 1 for e in 'oc' for at in hot[e]}; ran |= {k + 1 for k in ran}
    keys = {blocks[k][3] for k in ran if 0 <= k < len(blocks)}
    trans = translations(events(out, meta), None if min(keys, default=0) <= 0 else {k & 0xFFFFFFFF for k in keys}); bypc = collections.defaultdict(list)
    for t in trans:
        if t[0] is not None: bypc[t[0] & 0xFFFFFFFF, t[5]].append(t)
    # where a block's code starts, before its entry: one distance for all blocks of a guest, seen where the region ended as a block's thread
    # began it (another thread's block may come between, so the most frequent). VU1's blocks save as many registers as they hold: each
    # has its own distance, and one thread makes them
    begun, top = {}, 0
    for t in trans:
        if t[3] + (1 << 20) < top: begun = {}           # the region was emptied since: what began before is gone
        begun[t[3]] = t; top = t[3] if not begun or t[3] + (1 << 20) < top else max(top, t[3])
    def same(t, key, n): return bool(t) and t[5] == n and (t[0] is None or key <= 0 or (t[0] ^ key) & 0xFFFFFFFF == 0)
    dist = [next((o for o in range(e % 16, min(512, e + 1), 16) if same(begun.get(e - o), key, n)), None) for e, which, slot, key, n in blocks]
    most = {w: collections.Counter(d for d, b in zip(dist, blocks) if b[1] == w and d is not None).most_common(1) for w in ('address', 'local')}
    starts = [b[0] - (d if d is not None and g[b[1]][2] == 8 else most[b[1]][0][0] if most[b[1]] else 0) for d, b in zip(dist, blocks)]
    ends = starts[1:] + [used]
    per_block = {k: collections.Counter() for k in 'oc'}; lost = collections.Counter()
    for e in 'oc':
        for at, n in hot[e].items():
            k = bisect.bisect_right(starts, at) - 1
            if k < 0: lost[e] += n
            else: per_block[e][k] += n
    live = sorted(set(per_block['o']) | set(per_block['c']))
    dis = disassemble(code, [(starts[k], ends[k]) for k in live])
    res, entries = {}, {snap['base'] + v for v, _, n in funcs if re.match(r'kit_\w*rec_\w*step', n)}
    for which in ('address', 'local'):
        if not g[which]: continue
        name, isanames, ib, order = g[which]; dec = Decoder(isas, isanames)
        R = dict(name=name, codes=[], ops=0, insns=0.0, guest=0.0, passes=0.0, blocks=0, nomap=0.0, op=collections.defaultdict(lambda: [0.0, 0.0, 0.0, 0.0, 0]),
                 **{k: collections.Counter() for k in ('partc', 'parti', 'last', 'ends', 'hist', 'state', 'access')})
        for k in live:
            e, wh, slot, key, n = blocks[k]
            if wh != which: continue
            o = per_block['o'][k]; s = starts[k]; ins = dis[s]
            ex = executions(ins, hot['o']); R['ops'] += o; R['blocks'] += 1
            t = begun.get(s)                            # its own marks, if its thread was the next to commit
            if key <= 0 and t and t[0]: key = t[0] | (t[4] << 32 if g[which][2] == 0 else 0)     # a dropped block: a tombstone's slot, its marks say what it was
            words = snap.get('words', {}).get((key, n)) if which == 'address' else None
            if which == 'local':
                at = struct.unpack_from('<I', snap['lcode_at'], 4 * slot)[0]; w = 8 if ib == 8 else 4
                ws = struct.unpack_from(f'<{n}' + ('Q' if w == 8 else 'I'), snap['lcode_pool'], w * at) if n else ()
                ws = [(x, 0) for x in ws]
                own = [x[0] & 0xFFFFFFFF for x in ws]
            else: ws, own = decode_words(words, key, n, ib, order), None
            if not same(t, key, n) or own and ib == 4 and t[1][0][2] and [x[2] & 0xFFFFFFFF for x in t[1]] != own:      # else the last of the same block's
                t = next((t for t in reversed(bypc.get((key & 0xFFFFFFFF, n), ()))
                          if not own or ib != 4 or not t[1][0][2] or [x[2] & 0xFFFFFFFF for x in t[1]] == own), None)
            if not ws and t and any(x[2] for x in t[1]): ws = [(x[2] & 0xFFFFFFFF, 0) for x in t[1]]     # as the translator had them
            names = [name_of(dec, ib, w, i) for w, i in ws] if ws else ['?'] * n
            marks = [s + x[0] for x in t[1]] if t else None
            fell = [0.0] * n                            # how often each instruction's interpreter entry was called: whole, or its slow way
            for x in ins:
                if marks and x[2] == 'movabs' and x[0] >= marks[0] and x[4].startswith('$') and int(x[4][1:].split(',')[0], 16) in entries:
                    i = t[1][bisect.bisect_right(marks, x[0]) - 1][3]; fell[i] += ex.get(x[0], 0.0)
            pro = [x[0] for x in ins if e <= x[0] < (marks[0] if marks else e + 1)]      # a linked entry jumps past the pushes: the prologue's end counts
            passes = max(ex.get(pro[-1], 0.0) if pro else 0.0, ex.get(marks[0], 0.0) if marks else 0.0); R['passes'] += passes; R['hist'][n] += passes
            nat = lambda i: fell[i] < passes / 2
            if n:
                last, at = names[n - 1], n - 1
                if g.get('delay') and n > 1 and isinstance(names[n - 2], str) and BRANCH.match(names[n - 2]): last, at = names[n - 2], n - 2
                ld = isinstance(last, str) and LOADS.match(last)
                R['ends']['a branch or a call' if isinstance(last, tuple) or BRANCH.match(last) else ('a load or store' if ld else 'another instruction') + ' that the interpreter runs' if not nat(at)
                          else 'the most a block holds' if n >= 64 else 'the next instruction starts a block of its own'] += passes
                last = ' + '.join(filter(None, last)) if isinstance(last, tuple) else last
                R['last'][('' if nat(at) else 'interpreted ') + last + (' (64, the most)' if n == 64 else '')] += passes
            end = s + t[2] if t and t[2] else None
            if not marks: R['nomap'] += o
            cur = passes
            seg = collections.defaultdict(lambda: [0, 0.0])
            for x in ins:                               # the state's register: the prologue moves the first argument there
                if x[0] >= e and x[2].startswith('mov') and x[4].startswith('%rdi,%'): R['state'][x[4][5:]] += 1; break
            state = R['state'].most_common(1)[0][0] if R['state'] else None
            for at, ln, m, tt, opnds in ins:
                if marks is None: p = 'unmarked'
                elif at < e: p = 'epilogue'
                elif at < marks[0]: p = 'prologue'
                elif end is not None and at >= end: p = 'exit and links'
                else: p = t[1][bisect.bisect_right(marks, at) - 1][3:]
                if not isinstance(p, str) or p == 'unmarked': R['access'][access(m, opnds, state)] += ex.get(at, 0.0)
                x = seg[p]; x[0] += hot['c'].get(at, 0); x[1] += ex.get(at, 0.0)
            for p, (sc, si) in seg.items():
                q = p if isinstance(p, str) else "the pairs' timing" if p[1] == 'timing' else 'body'
                R['partc'][q] += sc; R['parti'][q] += si
            first = {}                                  # each instruction's first host instruction, where it has one
            for j, x in enumerate(t[1] if t else ()):
                if j + 1 == len(marks) or marks[j + 1] > marks[j]: first.setdefault(x[3], marks[j])
            for j, x in enumerate(t[1] if t and a.code else ()):         # the hottest host code of the instruction --code names
                nm = names[x[3]]; nm = nm[x[4] == 'lower'] if isinstance(nm, tuple) else nm
                hi = marks[j + 1] if j + 1 < len(marks) else end or marks[j]
                if x[4] != 'timing' and nm and re.fullmatch(a.code, nm):
                    R['codes'].append((sum(hot['o'].get(y[0], 0) for y in ins if marks[j] <= y[0] < hi), nm, key + x[3] * (ib or 4), [y for y in ins if marks[j] <= y[0] < hi]))
            own_code = {(x[3], x[4]) for x in t[1] if x[2]} if t and ib == 8 else ()
            for i in range(n):
                cur = ex.get(first.get(i), cur); R['guest'] += cur
                for part in ('upper', 'lower') if ib == 8 else ('',):
                    nm = names[i] if i < len(names) else '?'
                    if part: nm = nm[part == 'lower'] if isinstance(nm, tuple) else nm
                    if nm is None: continue
                    x = R['op'][nm]; y = seg.get((i, part), (0, 0.0)); x[0] += cur; x[1] += y[1]; x[2] += y[0]
                    x[4] += o; x[3] += fell[i] if ib != 8 else cur if t and (i, part) not in own_code and nm not in ('u.nop', 'l.nop') else 0
        R['insns'] = sum(R['parti'].values()); res[which] = R
    show(a, out, meta, snap, res, hot, total, elsewhere, lost, P, maps, los, funcs, fat)


def decode_words(words, key, n, ib, order):
    """the block's instruction words and, for a guest of several instruction sets, which one each is of"""
    if not words: return ()
    if ib: return [(w, 0) for w in struct.unpack(('<' if order == 'little' else '>') + f'{n}I', words[:4 * n])]
    if not key >> 32 & 1: return [(w, 0) for w in struct.unpack(f'<{n}I', words[:4 * n])]
    hw, out, i = struct.unpack(f'<{2 * n}H', words[:4 * n]), [], 0
    while len(out) < n:                                 # Thumb: a 32-bit instruction where the core has them (BL's halves are T16 before)
        if hw[i] >> 11 in (0x1D, 0x1E, 0x1F) and ib is None: out.append((hw[i] << 16 | hw[i + 1], 2)); i += 2
        else: out.append((hw[i], 1)); i += 1
    return out


def name_of(dec, ib, w, k):
    if ib == 8:                                         # the VU's pair: lower | upper << 32
        lo, up = w & 0xFFFFFFFF, w >> 32
        return 'u.' + dec(up, 1), None if up >> 31 else 'l.' + dec(lo, 0)
    n = dec(w, k)
    if n in ('dmb', 'dsb'): n += ('.full', '.ld', '.st', '.full')[w >> 8 & 3]      # A64's barriers by what they order: CRm's low two bits
    return ('t.' if k == 1 else '') + n


def show(a, out, meta, snap, res, hot, total, elsewhere, lost, P, maps, los, funcs, fat):
    pc = lambda x, y: f'{100 * x / y:.1f}%' if y else '-'
    T, C = total['o'], total['c']; k = collections.Counter(); kf = collections.defaultdict(collections.Counter)
    for ip, n in elsewhere['c'].items():
        i = bisect.bisect_right(los, ip) - 1
        if ip >> 63: name, kind = 'kernel entries', 'kernel'
        elif i < 0 or ip >= maps[i][1]: name, kind = '?', 'unknown'
        else:
            path = maps[i][3]
            if path == snap['kit']:
                j = bisect.bisect_right(fat, ip - snap['base']) - 1; name = funcs[j][2] if j >= 0 else '?'; kind = kind_of(name)
            elif 'xspe-stub' in path: name, kind = 'the table probe', 'run loop and links'
            else:
                name = os.path.basename(path.replace(' (deleted)', '')); kind = 'presenter and GPU' if re.search(r'vulkan|radeon|drm|LLVM|SDL|X11|wayland|lvp|gallium', name) else 'libraries'
        k[kind] += n; kf[kind][re.sub(r'_\d+$', '', name)] += n
    st = {f[2].split(':')[0]: float(f[0]) for f in stat_lines(out / 'stat')}
    print(f"kit {snap['kit']}\nwindow {meta['window_s']:.1f} s, frames {meta['frames']}, load {meta['load_before'][0]:.0f} to {meta['load_after'][0]:.0f} on {os.cpu_count()} CPUs; "
          f"samples {T} ops (1 in {P}), {C} cycles (1 in {meta['cycles_period']}); resets {meta['resets_before']} to {snap['resets']}")
    if st.get('ex_ret_ops'): print(f"the ops samples stand for {100 * T * P / st['ex_ret_ops']:.0f}% of the ops counted" + (': the kernel throttled them, counts are low by the rest' if T * P < 0.9 * st['ex_ret_ops'] else ''))
    if st: print(f"user: {st.get('instructions', 0) / 1e9:.2f} G instructions, {st.get('ex_ret_ops', 0) / 1e9:.2f} G ops, {st.get('cycles', 0) / 1e9:.2f} G cycles")
    th = sorted(meta['threads'].values(), key=lambda x: -x[1] - x[2])[:10]; u, s = (sum(x[i] for x in meta['threads'].values()) for i in (1, 2))
    print(f'CPU time: user {u / 100:.1f} s, kernel {s / 100:.1f} s; threads: ' + ', '.join(f'{n} {(x + y) / 100:.1f}' for n, x, y in th if x + y))
    print('\nShare of the user cycles')
    rows = [(f"{R['name']}: {q}", n) for R in res.values() for q, n in R['partc'].most_common()] + list(k.items())
    for name, n in sorted(rows, key=lambda x: -x[1]): print(f'  {pc(n, C):>6}  {name}' + ('   ' + ', '.join(f'{x} {pc(y, C)}' for x, y in kf[name].most_common(a.top)) if name in kf else ''))
    if lost['c']: print(f"  {pc(lost['c'], C):>6}  code of no block")
    c = meta['counters']
    for which, R in res.items():
        if not R['ops']: print(f"\n{R['name']}: no block ran in the window"); continue
        ran = c.get('local_ran' if which == 'local' else 'ran', 0) or (c.get('g_ran', 0) if which == 'address' else 0)
        nat = c.get('local_ran_native' if which == 'local' else 'ran_native', 0)
        f = ran / (R['guest'] * P) if ran and R['guest'] else 1         # IBS tags some ops likelier than others: runs are the kit's count, shared out
        said = f"the kit counts them; the samples say {R['guest'] * P / 1e6:.1f}" if ran else 'by the samples: this kit counts none'
        print(f"\n{R['name']}: {R['blocks']} blocks ran, {R['passes'] * P * f / 1e6:.1f} M passes, {R['guest'] * P * f / 1e6:.1f} M guest instructions ({said}), "
              f"{R['guest'] / max(R['passes'], 1e-9):.2f} a block; {pc(R['nomap'], R['ops'])} of its ops in blocks with no marks")
        print(f"  host instructions a guest instruction: " + ', '.join(f"{q} {n / R['guest']:.2f}" for q, n in R['parti'].most_common()) + f"; all {R['insns'] / R['guest']:.2f}")
        body = sum(R['access'].values())
        print("  a body's host instructions, by what they do with memory: "
              + ', '.join(f"{q or 'none'} {pc(n, body)} ({n / R['guest']:.2f} a guest instruction)" for q, n in R['access'].most_common()))
        tot = R['passes']; cum = 0; h = []
        for n in sorted(R['hist']):
            cum += R['hist'][n]
            for q in (25, 50, 75, 90):
                if len(h) < 4 and cum >= tot * (25, 50, 75, 90)[len(h)] / 100: h.append(n)
        print(f"  block length, quarter/half/three quarters/nine tenths of the passes: {'/'.join(map(str, h))}")
        print('  what ends a block: ' + ', '.join(f'{x} {pc(n, tot)}' for x, n in R['ends'].most_common()))
        print('  its last instruction: ' + ', '.join(f'{x} {pc(n, tot)}' for x, n in R['last'].most_common(14)))
        allc = sum(R['partc'].values())
        if a.count:                                     # the opcodes asked for by name: how often, and how many samples say so
            hit = {n: x for n, x in R['op'].items() if re.search(a.count, n)}; fr = meta['frames']
            print(f'  runs of /{a.count}/ in the window' + (f' and a frame ({fr} frames)' if fr else '') + ', with the samples of their blocks behind each: '
                  + (', '.join(f"{n} {x[0] * P * f:.0f}" + (f' ({x[0] * P * f / fr:.1f})' if fr else '') + f' [{x[4]}]' for n, x in sorted(hit.items(), key=lambda i: -i[1][0])) or 'none ran'))
        print(f"  {'opcode':28} {'runs M':>9} {'of runs':>8} {'host each':>9} {'of host':>8} {'of cycles':>9} {'fell back':>9}")
        vu = R['name'] == 'VU1'                         # host each: of those with their own code, where the others are a call in the pair's timing
        for n, x in sorted(R['op'].items(), key=lambda i: -i[1][1])[:a.top]:
            print(f"  {n:28} {x[0] * P * f / 1e6:9.1f} {pc(x[0], R['guest']):>8} {x[1] / max(x[0] - vu * x[3], 1e-9):9.1f} {pc(x[1], R['insns']):>8} {pc(x[2], allc):>9} {pc(x[3], x[0]):>9}")
        for seen, nm, at, code in sorted(R['codes'], key=lambda i: -i[0])[:1]:
            print(f"  the hottest {nm} of {len(R['codes'])}, in the block near {at & 0xFFFFFFFFFF:X}: {len(code)} host instructions, {seen} ops samples (samples, offset, instruction)")
            for y in code: print(f"    {hot['o'].get(y[0], 0):5} {y[0] - code[0][0]:5x}  {y[2]} {y[4]}")
        fb = sorted(((x[3], n) for n, x in R['op'].items() if x[3]), reverse=True)[:a.top]; t = sum(x[3] for x in R['op'].values())
        said = f' (the kit counts {(ran - nat) / 1e6:.2f} M)' if ran and nat else ''
        print(f"  interpreter calls (whole or an instruction's slow way): {t * P * f / 1e6:.2f} M, {pc(t, R['guest'])} of its instructions{said}: "
              + ', '.join(f'{n} {pc(x, t)}' for x, n in fb))


# ---- the guests ----------------------------------------------------------------------------------------------------

def flat(mask):
    """FETCH of a guest whose address AND MASK is its word's place in guest memory"""
    return lambda run, base, key, n: run.mem(base + (key & mask), 4 * n)


def gba_fetch(run, base, key, n):
    """the GBA's: each region at its own address in guest memory, its mirrors folded (src/sys/gba/bus.lisp, PEEK)"""
    a = key & 0xFFFFFFFE; page = a >> 24 & 15
    a = 0x02000000 | a & 0x3FFFF if page == 2 else 0x03000000 | a & 0x7FFF if page == 3 else 0x08000000 | a & 0x1FFFFFF if page >= 8 else a
    return run.mem(base + a, 4 * n)


def nds_fetch(run, base, key, n):
    return run.mem(base + (key & 0xFFFFFFFE), 4 * n)


def wide_fetch(run, base, key, n):
    """the wide space's (src/rec/space.lisp): an address is its place from the space's base. For a kit whose translator keeps no word"""
    return run.mem(run.word('kit_wmem') + (key & (1 << 48) - 1), 4 * n)


# machine -> its guest found by address and its guest found by content: (name, ISA names, instruction bytes, byte order), the
# last file its ISAs need in the kit's list, and how the first's words are read
GUESTS = {
    'ps2': dict(delay=1, address=('R5900', ['R5900'], 4, 'little'), local=('VU1', ['VU-LOWER', 'VU-UPPER'], 8, 'little'),
                files=r'isa/vu/fpmode\.lisp$', fetch=flat(0x1FFFFFF), marks='NPBX', extra='g_rec__Svu_rec_bk_owedS'),
    'ps1': dict(delay=1, address=('R3000A', ['R3000A'], 4, 'little'), local=None, files=r'isa/mips/asm\.lisp$', fetch=flat(0x1FFFFF)),
    'psp': dict(delay=1, address=('Allegrex', ['ALLEGREX'], 4, 'little'), local=None, files=r'isa/mips/asm\.lisp$', fetch=flat(0x1FFFFFFF)),
    'n64': dict(delay=1, address=('VR4300', ['VR4300'], 4, 'big'), local=('RSP', ['RSP'], 4, 'big'), files=r'isa/mips/asm\.lisp$', fetch=flat(0x7FFFFF), marks='NI'),
    # an A32 guest's key: bit 32 the T bit (src/rec/a32.lisp, REC-KEY)
    'gba': dict(address=('ARM7TDMI', ['A32', 'T16', 'T32'], 0, 'little'), local=None, files=r'isa/arm/a32/exec\.lisp$', fetch=gba_fetch, extra='g_rec__Srec_thumbS'),
    'nds': dict(address=('ARM946E-S and ARM7TDMI', ['A32', 'T16', 'T32'], 0, 'little'), local=None, files=r'isa/arm/a32/exec\.lisp$', fetch=nds_fetch, extra='g_rec__Srec_thumbS'),
    # a guest made by DEFINE-REC-GUEST: its words are the translator's own (*REC-INSN-WORD*), none is read from memory
    'ps3': dict(address=('PPU', ['PPU'], 4, 'big'), local=('SPU', ['SPU'], 4, 'big'), files=r'isa/spu/asm\.lisp$', fetch=None),
    'gc': dict(address=('Gekko', ['PPU'], 4, 'big'), local=None, files=r'isa/ppc/asm\.lisp$', fetch=None),
    'wii': dict(address=('Broadway', ['PPU'], 4, 'big'), local=None, files=r'isa/ppc/asm\.lisp$', fetch=None),
    'nx': dict(address=('A64', ['A64'], 4, 'little'), local=None, files=r'isa/arm/a64/exec\.lisp$', fetch=wide_fetch),
    'ounce': dict(address=('A64', ['A64'], 4, 'little'), local=None, files=r'isa/arm/a64/exec\.lisp$', fetch=wide_fetch),
}


def guest_of(a, kit):
    """the entry of GUESTS for --machine, else for the machine the kit's name says"""
    m = re.search(r'kit[^/]*?\.(\w+)\.\w+\.[hml]le', pathlib.Path(kit).name); m = a.machine or (m[1] if m else None)
    if m not in GUESTS: sys.exit(f'guest_cost: --machine {m}: none of {", ".join(GUESTS)} (the kit is {kit})')
    return {**GUESTS[m], 'machine': m}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest='what', required=True)
    r = sub.add_parser('run'); r.add_argument('--out', required=True); r.add_argument('--after', type=float, default=0)
    r.add_argument('--when'); r.add_argument('--seconds', type=float, default=30); r.add_argument('--stdin')
    r.add_argument('--period', type=int, help='ops, and cycles, a sample, instead of what the first second gives')
    r.add_argument('--no-map', action='store_true', help='no tracer: bodies are not told apart by guest instruction')
    r.add_argument('cmd', nargs=argparse.REMAINDER)
    q = sub.add_parser('report'); q.add_argument('dir'); q.add_argument('--top', type=int, default=10)
    q.add_argument('--count', metavar='REGEX', help='also: how often each guest instruction whose name matches ran')
    q.add_argument('--code', metavar='REGEX', help='also: the host code of the hottest guest instruction of that name')
    q.add_argument('--ctil', help="a ctil to print the ISAs with (default the build's)")
    for x in (r, q):
        x.add_argument('--machine', help='one of ' + ', '.join(GUESTS) + " (default: as the kit's name says)")
        x.add_argument('--build', help='the tree the kit was built in, for kit_shared.h, gen/kit.rsp and ctil (default: where the kit is)')
    a = ap.parse_args()
    if a.what == 'report': report(a)
    if a.what == 'run':
        cmd = a.cmd[1:] if a.cmd[:1] == ['--'] else a.cmd
        if not cmd: ap.error('no kit given after --')
        Run(a, cmd).main()


if __name__ == '__main__':
    main()
