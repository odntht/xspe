#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""plant.py: what a machine's judge cannot see.

A judge (judge.lisp) that finds no difference says little unless its random states reach every choice of the code it
compares. This plants a fault at each one, in the code named, and runs the machine's own judges with each fault on in
turn. A fault that no judge finds is printed with its place: either it changes no pixel, or the judge misses it. A person
reads those; the tool does not know which it is.

  plant.py --inputs FILE --ctil C --cc CC --plant PATH:NAME,NAME ... [--out DIR -j N --all]
  plant.py --build DIR --test lower_psxgpu_pixel --plant tests/isa/psxgpu/before.lisp:plot,texel,gpu-blend ...

--inputs    the Lisp files of the machine's lowered test in order, one a line, or
--build     a configured build tree and --test the name of that test there: its files, ctil and compiler are taken
--plant     where: a file (its path's end) and the names of its functions, macros and instructions; * all, -NAME not it.
            Today's code and the instructions are two questions: ask them in two runs
--whole     heads of forms to leave as they are, NAME,NAME: a macro whose number ctil must know, and refuses another
--all       print each fault, and whether it was found

A fault is one of: a comparison turned, or taken with or without equality; a condition that always holds or never; one
part of an AND or an OR left out; a clause of a CASE or a COND never taken; + for -, MIN for MAX, LOGIOR for LOGAND and
the reverse; a number one more or one less; an assignment or an early return not done. In a macro only the code it gives
is planted in, not the code that makes it. All faults are in one program, each behind a switch (plant.lisp), so that a
machine is compiled once. A run that stops, or does not end, has found its fault. A form that both sides of a judge use
(a macro of the machine, core) has its fault on both sides, and stays hidden: plant in it as well, to see that.
"""
import argparse, concurrent.futures, json, os, re, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
TURNED = {'<': ['<=', '>='], '<=': ['<', '>'], '>': ['>=', '<='], '>=': ['>', '<'], '=': ['/='], '/=': ['='],
          '+': ['-'], '-': ['+'], 'min': ['max'], 'max': ['min'], 'logior': ['logand'], 'logand': ['logior'],
          'logxor': ['logior']}
# their numbers are widths, not values
KEPT = {'wrap', 'sext', 'satu', 'byte', 'lognot'}
WHOLE = {'declare', 'the', 'type', 'quote', 'function', 'declaim', 'gfx-code', 'texfmt-code', 'gs-field', 'gs',
         'format', 'host-write-string', 'error', 'eval-when'}
NOT_CODE = {'defpackage', 'defstruct', 'defregs', 'defisa', 'defvar', 'defparameter', 'defconstant', 'define-executor',
            'define-entry', 'declaim', 'deftype', 'deftexfmt'}
NUMBER = re.compile(r'[+-]?\d+|#[xX][0-9A-Fa-f]+|#[bB][01]+')


class List(list):
    """a form (a ...): the text before each part and before its end, and its line"""


class Prefixed:
    """'form, `form, ,form, ,@form, #'form"""
    def __init__(self, mark, form):
        self.mark, self.form = mark, form


def read_forms(text):
    """[(text before, form)], the last with form None"""
    i, n = 0, len(text)

    def blank():
        nonlocal i
        a = i
        while i < n:
            if text[i].isspace():
                i += 1
            elif text[i] == ';':
                i = text.find('\n', i)
                i = n if i < 0 else i
            elif text.startswith('#|', i):
                i = text.index('|#', i) + 2
            else:
                break
        return text[a:i]

    def form():
        nonlocal i
        a, c = i, text[i]
        if c == '(':
            f = List()
            f.before, f.line = [], text.count('\n', 0, i) + 1
            i += 1
            while True:
                gap = blank()
                if text[i] == ')':
                    i += 1
                    f.end = gap
                    return f
                f.before.append(gap)
                f.append(form())
        if c == '"':
            i += 1
            while text[i] != '"':
                i += 2 if text[i] == '\\' else 1
            i += 1
            return text[a:i]
        for mark in ("'", '`', ',@', ',', "#'"):
            if text.startswith(mark, i):
                i += len(mark)
                gap = blank()
                return Prefixed(mark + gap, form())
        if text.startswith('#\\', i):
            i += 3
        elif text.startswith(('#+', '#-'), i):
            i += 2
            first = form()
            gap = blank()
            return Prefixed(text[a:a + 2] + show(first) + gap, form())
        elif text.startswith('#(', i):
            i += 1
            return Prefixed('#', form())
        while i < n and not text[i].isspace() and text[i] not in '()";\'`,':
            i += 1
        if i == a:
            raise SystemExit(f'plant.py: line {text.count(chr(10), 0, i) + 1}: {text[i:i + 20]!r} is not read')
        return text[a:i]

    out = []
    while True:
        gap = blank()
        if i >= n:
            return out + [(gap, None)]
        out.append((gap, form()))


def show(f):
    if isinstance(f, str):
        return f
    if isinstance(f, Prefixed):
        return f.mark + show(f.form)
    return '(' + ''.join(b + show(x) for b, x in zip(f.before, f)) + f.end + ')'


def short(f, width=90):
    s = re.sub(r'\s+', ' ', re.sub(r';[^\n]*', '', show(f)))
    return s if len(s) <= width else s[:width - 3] + '...'


def is_number(f):
    return isinstance(f, str) and NUMBER.fullmatch(f) is not None


def value(t):
    return int(t[2:], {'x': 16, 'b': 2}[t[1].lower()]) if t[0] == '#' else int(t)


class Planter:
    """the files with faults in them; FAULTS: (path, line, what, form), fault K at K - 1"""
    def __init__(self):
        self.faults = []

    def held(self, what, form, other, same):
        self.faults.append((self.path, form.line, what, short(form)))
        k = len(self.faults)
        return f'(plant:mut-if {k} {other} {same})' if other else f'(plant:mut-do {k} {same})'

    def code(self, f, level):
        """the form F with faults in it. LEVEL: the backquotes less the commas around it; at RUNS it is code that runs"""
        if isinstance(f, str):
            return f
        if isinstance(f, Prefixed):
            m = f.mark.strip()
            if m == '`':
                return f.mark + self.code(f.form, level + 1)
            if m in (',', ',@'):
                return f.mark + self.code(f.form, level - 1)
            # a form that a macro hands on, quoted: '(logand c (- n 1))
            if m == "'" and level == 0 and self.runs == 1 and isinstance(f.form, List) and f.form \
                    and f.form[0] in (*TURNED, 'if', 'cond', 'ash'):
                return f.mark + self.code(f.form, 1)
            return show(f)
        if not f:
            return '()'
        walk = lambda x: self.code(x, level)
        if level != self.runs:
            return '(' + ' '.join(walk(x) for x in f) + ')'
        head = f[0] if isinstance(f[0], str) else None
        rest = lambda k: ' '.join(walk(x) for x in f[k:])
        number = lambda x, around: self.held(f'{x} -> {value(x) + 1}', around, str(value(x) + 1), x) if is_number(x) else walk(x)
        if head in WHOLE or 'insn' in f[1:]:         # a part of an instruction's word: ctil itself refuses a wrong one
            return show(f)
        if head is None:                            # ((FILE 0) value) of a machine's own macro: a place, then what goes there
            return '(' + ' '.join([show(f[0])] + [number(x, f) for x in f[1:]]) + ')'
        if head in ('let', 'let*') and isinstance(f[1], List):
            bind = ' '.join('(' + show(b[0]) + ' ' + ' '.join(number(x, b) for x in b[1:]) + ')' if isinstance(b, List) and b
                            else show(b) for b in f[1])
            return f'({head} ({bind}) {rest(2)})'
        if head in ('flet', 'labels'):
            own = ' '.join('(' + show(b[0]) + ' ' + show(b[1]) + ' ' + ' '.join(walk(x) for x in b[2:]) + ')' for b in f[1])
            return f'({head} ({own}) {rest(2)})'
        if head == 'loop':                          # its words and numbers as they are, the forms between them planted in
            return '(' + rest(0) + ')'
        if head in ('dotimes', 'dolist', 'multiple-value-bind', 'macrolet', 'symbol-macrolet'):
            return f'({head} {show(f[1])} {rest(2)})'
        if head == 'return-from':
            return self.held('not done', f, None, f'({head} ' + ' '.join([show(f[1])] + [number(x, f) for x in f[2:]]) + ')')
        if head in ('setq', 'setf'):
            parts = ' '.join(show(x) if k % 2 == 0 else number(x, f) for k, x in enumerate(f[1:]))
            return self.held('not done', f, None, f'({head} {parts})')
        if head == 'set-reg':
            return self.held('not done', f, None, f'({head} ' + ' '.join(show(x) for x in f[1:-1]) + ' ' + number(f[-1], f) + ')')
        if head == 'cond' and all(isinstance(c, List) for c in f[1:]):
            clauses = []
            for c in f[1:]:
                test = show(c[0]) if isinstance(c[0], str) else self.held('clause never taken', c, 'nil', walk(c[0]))
                clauses.append('(' + ' '.join([test] + [number(x, c) for x in c[1:]]) + ')')
            return '(cond ' + ' '.join(clauses) + ')'
        if head == 'case' and all(isinstance(c, List) for c in f[2:]):
            labels, clauses = [], []
            for c in f[2:]:
                for one in c[0] if isinstance(c[0], List) else [c[0]]:
                    if is_number(one):
                        self.faults.append((self.path, c.line, f'{one} not taken', f'(case {short(f[1], 60)} ...)'))
                        labels.append(f'({len(self.faults)} {one})')
                clauses.append('(' + ' '.join([show(c[0])] + [number(x, c) for x in c[1:]]) + ')')
            return f'(case (plant:mut-key {walk(f[1])} {" ".join(labels)}) ' + ' '.join(clauses) + ')'
        if head in ('when', 'unless', 'if'):
            test = walk(f[1])
            if not isinstance(f[1], str):
                yes, no = ('nil', 't') if head == 'unless' else ('t', 'nil')
                test = self.held('always', f, yes, self.held('never', f, no, test))
            return f'({head} {test} ' + (' '.join(number(x, f) for x in f[2:]) if head == 'if' else rest(2)) + ')'
        body = f'({head} {rest(1)})'
        like = lambda k, t: '(' + ' '.join(show(x) if j != k else t for j, x in enumerate(f)) + ')'
        if head in ('and', 'or'):
            for k in range(1, len(f)):
                body = self.held(f'without {short(f[k], 50)}', f, like(k, 't' if head == 'and' else 'nil'), body)
            return body
        for other in TURNED.get(head, []) if len(f) > 2 else []:
            body = self.held(f'{head} -> {other}', f, like(0, other), body)
        for k in range(1, len(f)) if head not in KEPT else []:
            if is_number(f[k]):
                v = value(f[k])
                for w in (v + 1, v - 1) if v > 1 else (v + 1,):
                    body = self.held(f'{f[k]} -> {w}', f, like(k, str(w)), body)
            elif head in ('ldb', 'dpb') and isinstance(f[k], List) and f[k][0] == 'byte' and is_number(f[k][-1]):
                w = value(f[k][-1]) + 1
                body = self.held(f'{short(f[k])} -> {w}', f, like(k, f'(byte {show(f[k][1])} {w})'), body)
        return body

    def file(self, path, text, names):
        self.path = path
        out, seen = [], set()
        for gap, f in read_forms(text):
            out.append(gap)
            if f is None:
                break
            head, name = (f[0], f[1]) if isinstance(f, List) and len(f) > 2 and isinstance(f[1], str) else (None, None)
            seen.add(name)
            if head is None or not head.startswith('def') or head in NOT_CODE or '-' + name in names \
                    or not (name in names or '*' in names):
                out.append(show(f))
                continue
            self.runs = 1 if head == 'defmacro' else 0
            at = 3 if head in ('defun', 'defmacro') else 2
            parts = [show(x) for x in f[:at]]
            for x in f[at:]:
                code = isinstance(x, (List, Prefixed)) and not (isinstance(x, List) and x and isinstance(x[0], str)
                                                                and (x[0][0] == ':' or x[0] == 'declare'))
                parts.append('\n' + self.code(x, 0) if code else show(x))
            out.append('(' + ' '.join(parts) + ')')
        lost = sorted(n for n in names if n != '*' and n.removeprefix('-') not in seen)
        if lost:
            raise SystemExit(f'plant.py: {path} has no {", ".join(lost)}')
        return ''.join(out)


def from_build(build, test):
    """(files, ctil, cc) of the lowered TEST of the configured tree BUILD"""
    r = subprocess.run(['ctest', '--test-dir', build, '--show-only=json-v1', '-R', f'^{re.escape(test)}$'], capture_output=True, text=True)
    tests = [t for t in json.loads(r.stdout)['tests'] if t['name'] == test] if r.returncode == 0 else []      # not its fixtures
    if not tests:
        raise SystemExit(f'plant.py: {build} has no test {test}: {r.stderr.strip()[:200]}')
    given = dict(a[2:].split('=', 1) for a in tests[0]['command'] if a.startswith('-D') and '=' in a)
    return given['INPUT'].split(';'), given['CTIL'], given['CC'].split(';')[0]


def compile_planted(files, where, ctil, cc, out):
    """the test's program with the faults in it -> (its path, the faults); it has run once with none on, and passed"""
    planter, given, entries, switch = Planter(), [], 0, False
    for k, f in enumerate(files):
        text = open(f, encoding='utf8').read()
        if f in where:
            if not switch:
                given.append(os.path.join(HERE, 'plant.lisp'))
                switch = True
            text = planter.file(where[f][0], text, where[f][1])
        # the test's entry as a function, and one that turns the fault on and says what the function gives
        text, n = re.subn(r'\(define-entry (\S+) "main" \(\)', r"""(define-entry \1 "main" ()
  (setq plant:*fault* (isel::judge-short))
  (let ((n (plant::judges)))
    (declare (type (unsigned-byte 32) n))
    (core:host-write-string "planted: ") (core:host-write-udec n) (core:host-newline))
  0)
(defun plant::judges ()""", text)
        entries += n
        if n or f in where:
            f = os.path.join(out, f'{k}-{os.path.basename(f)}')
            open(f, 'w', encoding='utf8').write(text)
        given.append(f)
    if entries != 1 or not planter.faults:
        raise SystemExit(f'plant.py: {entries} entries (define-entry NAME "main" ()) and {len(planter.faults)} faults; 1 and some are needed')
    said = os.path.join(out, 'none.out')
    if os.path.exists(said):
        os.remove(said)
    r = subprocess.run(['cmake', f'-DCTIL={ctil}', '-DPREFIX=xspe', f'-DCC={cc}', f'-DRT={ROOT}/tools/ctil/resolute', f'-DOUT={out}',
                        '-DINPUT=' + ';'.join(given), '-DNAME=plant', f'-DEXPECTED={said}', f'-DSRC={ROOT}', f'-DBIN={out}',
                        '-DACCEPT=ON', '-P', f'{ROOT}/tests/lowcmp.cmake'], capture_output=True, text=True)
    if r.returncode != 0:
        raise SystemExit(f'plant.py: the planted program does not compile (--whole leaves a form as it is), or fails with no fault on:\n{(r.stdout + r.stderr)[-3000:]}')
    return os.path.join(out, 'plant'), planter.faults


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    for x in ('--inputs', '--build', '--test', '--ctil', '--cc'):
        ap.add_argument(x)
    ap.add_argument('--plant', action='append', required=True)
    ap.add_argument('--whole', default='')
    ap.add_argument('--out', default='plant.out')
    ap.add_argument('-j', type=int, default=1)
    ap.add_argument('--all', action='store_true')
    a = ap.parse_args()
    if bool(a.build) == bool(a.inputs) or (a.build and not a.test) or (a.inputs and not (a.ctil and a.cc)):
        ap.error('--build and --test, or --inputs with --ctil and --cc, are needed')
    WHOLE.update(a.whole.split(','))
    files, ctil, cc = from_build(a.build, a.test) if a.build else ([l.strip() for l in open(a.inputs) if l.strip()], a.ctil, a.cc)
    out = os.path.abspath(a.out)
    os.makedirs(out, exist_ok=True)
    where = {}
    for p in a.plant:
        path, _, names = p.rpartition(':')
        hit = [f for f in files if path and (f.endswith('/' + path) or f == path)]
        if len(hit) != 1:
            raise SystemExit(f'plant.py: --plant {p}: {len(hit)} of the test\'s files end in {path!r}; PATH:NAME,NAME with 1 is needed')
        where.setdefault(hit[0], (path, set()))[1].update(names.split(','))
    program, faults = compile_planted(files, where, a.ctil or ctil, a.cc or cc, out)
    limit, began = 600.0, time.monotonic()

    def ask(k):
        try:
            r = subprocess.run([program, str(k)], capture_output=True, text=True, errors='replace', timeout=limit)
        except subprocess.TimeoutExpired:
            return 'does not end'
        gave = re.findall(r'^planted: (\d+)$', r.stdout, re.M)
        return 'stops' if r.returncode != 0 or not gave else 'found' if gave[-1] != '0' else None

    if ask(0) is not None:
        raise SystemExit('plant.py: with no fault on, a judge finds a difference')
    limit = max(10.0, 20 * (time.monotonic() - began))
    with concurrent.futures.ThreadPoolExecutor(a.j) as pool:
        said = list(pool.map(ask, range(1, len(faults) + 1)))
    for (path, line, what, form), s in zip(faults, said):
        if s is None or a.all:
            print(f'{s or "hidden"}: {path}:{line}: {what}: {form}')
    count = lambda x: sum(s == x for s in said)
    print(f'{len(faults)} faults planted: {len(faults) - count(None)} found ({count("stops")} stop the program, '
          f'{count("does not end")} do not end), {count(None)} hidden')


if __name__ == '__main__':
    main()
