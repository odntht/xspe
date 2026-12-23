#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""kit-c-compare.py - does a change of the Lisp leave a kit's C as it was?

  kit-c-compare.py --ctil CTIL A B MACHINE[:GPU[+OPTION...]]...
  kit-c-compare.py A B

A and B are two commits, or two source trees: the C of each MACHINE is made from both with one ctil, no build tree
and no C compiler, over the file lists that check-machines.py resolves (its GPUs and options: sw, vk, +rec with the
recompiler and a few sampled plans, +lle, +mle or +hle for the mode, ...). Or they are two C files, or two build
folders with a kit's C (kit.c, or its parts): then no MACHINE is named and no ctil is needed.

A file that is merged, moved or renamed changes the C in one way that means nothing: a checked access carries the
place of its form as a string ("si.lisp:42"). Those places are masked. For each machine one line says

  SAME     the C is the same, every byte or all but the places
  ORDER    the same types, variables and functions, but some stand in another place in the C, have another number
           (ctil numbers a function when an entry first reaches it: f_sys__step_812) or lie in another section (ctil
           puts the hottest functions in one, up to a size it reckons from the letters of their C, places and all, so
           a longer file name can push one out). What the kit does is the same, its speed may move a little. A save
           state finds its variables by name, so it loads all the same
  DIFFERS  how many types, variables and functions are not the same, and the first of them: its form in both trees,
           and the first line of C that is not the same

A function is the same as another when its text is, and every function it names is. Exit 0: SAME or ORDER for every
machine; 1: one DIFFERS; 2: one could not be compared.

What it does not see: what no entry reaches (check-machines.py --names walks it), a plan that +rec does not sample,
and the C of the resolutes.
"""

import argparse
import bisect
import collections
import hashlib
import importlib.util
import re
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CTIL_SOURCES = ('tools/btil', 'tools/ctil')
TREE_FOLDERS = ('src', 'cmake', 'tools')  # what resolving and lowering a machine reads

PLACE = re.compile(r'"[^"\\\s]+\.lisp:\d+"')
NUMBERED = re.compile(r'\b[A-Za-z]\w*_\d+\b')
ATTRIBUTE = re.compile(r'__attribute__\s*\(\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)\)\s*')
# the items that list the variables one after another: their lines follow the variables' order
SECTION = re.compile(r'(?:CTIL_HOT_SECTION|CTIL_COLD_FN) ')
LISTS = re.compile(r'\b(\w*state\[\]|ctil_tls_state\b|ctil_tls\b|ctil_globals_init\b)')
KINDS = ('type', 'variable', 'function')
SHOWN = 12  # the names that one line lists


class CannotCompare(Exception):
    pass


# a top-level piece of C, places as they stand; a function's section stands apart from its text
Item = collections.namedtuple('Item', 'kind name line text section', defaults=('',))


def items_of(text: str):
    """the top-level pieces of the C in TEXT, in order. ctil begins each in the first column and indents what is inside"""
    out, start, lines = [], None, text.split('\n')
    for i, line in enumerate(lines):
        first = line[:1]
        if start is None:
            if first in ('', ' ', '\t'):
                continue
            if first == '#' or line.startswith('/*'):
                out.append(Item('preamble', line, i + 1, line))
            elif line.endswith(';'):
                out.append(item_of(lines, i, i))
            else:
                start = i
        # the last line of a body or a struct, or of an initialiser of several lines
        elif first == '}' or (line.endswith('};') and '=' in lines[start]):
            out.append(item_of(lines, start, i))
            start = None
    if start is not None:
        raise CannotCompare(f'the C ends inside what begins at line {start + 1}: {lines[start][:80]}')
    return out


def item_of(lines, start: int, end: int) -> Item:
    text = '\n'.join(lines[start:end + 1])
    head = ATTRIBUTE.sub('', lines[start])
    before = re.split(r'[=;{]', head, maxsplit=1)[0]
    struct = re.match(r'(?:typedef\s+)?struct\s+(\w+)\s*\{', head)
    if struct:
        return Item('type', struct.group(1), start + 1, text)
    if '(' in before:
        name = re.search(r'(\w+)\s*\(', before).group(1)
        section = SECTION.match(text)
        return Item('prototype' if head.endswith(';') else 'function', name, start + 1, text[section.end():] if section else text,
                    section.group().strip() if section else '')
    names = re.findall(r'\w+', re.sub(r'\[[^\]]*\]', '', before))
    return Item('variable', names[-1] if names else before, start + 1, text)


def masked(text: str) -> str:
    return PLACE.sub('"@"', text)


def digest(*parts) -> str:
    return hashlib.blake2b('\0'.join(parts).encode(), digest_size=16).hexdigest()


class Side:
    """one kit's C, its items read for a comparison"""

    def __init__(self, text: str):
        items = items_of(text)
        defined = {i.name for i in items if i.kind == 'function'}
        # a prototype says nothing that its function does not
        self.items = [i for i in items if not (i.kind == 'prototype' and i.name in defined)]
        self.numbered = {i.name for i in items if i.kind in ('function', 'prototype') and NUMBERED.fullmatch(i.name)}
        self.of_name, self.plain, self.refs = {}, [], []
        for k, i in enumerate(self.items):
            self.of_name.setdefault(i.name, k)
            refs = []

            def bare(m, refs=refs):
                if m.group() not in self.numbered:
                    return m.group()
                refs.append(m.group())
                return self.base(m.group())

            plain = NUMBERED.sub(bare, masked(i.text))
            if i.kind != 'preamble' and LISTS.search(plain.split('\n', 1)[0]):
                plain = '\n'.join(sorted(plain.split('\n')))
            self.plain.append(plain)
            self.refs.append(refs)
        self.key = [digest(i.kind, self.shown(k), p) for k, (i, p) in enumerate(zip(self.items, self.plain))]
        self.label = self.key

    @staticmethod
    def base(name: str) -> str:
        return name.rsplit('_', 1)[0]

    def refine(self):
        """each item's label from its text and the labels of the functions it names"""
        known = {n: self.label[k] for n, k in self.of_name.items()}
        self.label = [digest(key, *(known.get(r, r) for r in refs)) for key, refs in zip(self.key, self.refs)]

    def shown(self, k: int) -> str:
        """item K's name as a reader compares it: a function's without its number"""
        name = self.items[k].name
        return self.base(name) if name in self.numbered else name


def only_in(a: Side, b: Side, what: str):
    """the items of A, by index, whose WHAT (key or label) B has less often"""
    left = collections.Counter(getattr(b, what))
    out = []
    for k, x in enumerate(getattr(a, what)):
        if left[x] > 0:
            left[x] -= 1
        else:
            out.append(k)
    return out


def moved(a: Side, b: Side, kind: str):
    """(how many items of KIND, all the same in A and B, must move for A's order to be B's, how many have another name,
    a function's number, those that lie in another section)"""
    at = collections.defaultdict(collections.deque)
    for k, i in enumerate(b.items):
        if i.kind == kind:
            at[b.label[k]].append(k)
    order, renamed, elsewhere = [], 0, []
    for k, i in enumerate(a.items):
        if i.kind == kind:
            order.append(at[a.label[k]].popleft())
            renamed += i.name != b.items[order[-1]].name
            if i.section != b.items[order[-1]].section:
                elsewhere.append(a.shown(k))
    tails = []  # the longest run that stands in both orders (patience sorting)
    for x in order:
        k = bisect.bisect_left(tails, x)
        tails[k:k + 1] = [x]
    return len(order) - len(tails), renamed, elsewhere


def plural(n: int, kind: str) -> str:
    return f'{n} {kind}{"" if n == 1 else "s"}'


def listed(names) -> str:
    return ', '.join(names[:SHOWN]) + (f' and {len(names) - SHOWN} more' if len(names) > SHOWN else '')


def counted(items) -> str:
    c = collections.Counter(i.kind for i in items)
    return ', '.join(plural(c[k], k) for k in (*KINDS, 'prototype') if c[k]) or 'the preamble'


# ---- the form behind a C name ----------------------------------------------------------------------------------------


def lisp_name(c_name: str):
    """the symbol's name as Lisp has it, of a C name ctil made (lower.c, mangle), or None"""
    m = re.fullmatch(r'[a-z]_(?:[a-z0-9_]*?__)?(\w+)', c_name)
    if not m:
        return None
    rest = re.sub(r'X([0-9a-f]{2})', lambda h: chr(int(h.group(1), 16)), m.group(1))
    return rest.translate(str.maketrans({'S': '*', 'P': '+', 'Q': '%'})).replace('__', '/').replace('_', '-')


def form_of(c_name: str, tree):
    """'file:line  text' of the last definition of C_NAME's symbol in TREE's files (root, files in load order), or None"""
    named = lisp_name(c_name)
    if not named or not tree:
        return None
    root, files = tree
    setf = re.fullmatch(r'\(setf (.+)\)', named)
    name = re.escape(setf.group(1) if setf else named).replace(r'\-', '[-_]').replace('/', '(?:/|[-_]{2})')
    opened = r'\(setf\s+' if setf else r'\(?'
    want = re.compile(rf'^[ \t]*\(def[a-z0-9-]*\s+{opened}(?:[a-z0-9.*+-]+::?)?{name}(?=[\s()]|$)', re.I | re.M)
    for f in reversed(files):
        text = Path(f).read_text(encoding='utf-8', errors='replace')
        m = want.search(text)
        if m:
            line = text.count('\n', 0, m.start())
            path = Path(f)
            where = path.relative_to(root).as_posix() if path.is_relative_to(root) else path.name
            return f'{where}:{line + 1}  {text.splitlines()[line].strip()[:110]}'
    return None


def place_near(text: str, line: int):
    """the source place that stands in TEXT at its line LINE, else the last one before, else the first after"""
    lines = text.split('\n')
    for n in (*range(min(line, len(lines) - 1), -1, -1), *range(line + 1, len(lines))):
        found = PLACE.findall(lines[n])
        if found:
            return found[-1].strip('"')
    return None


def window(line: str, col: int, width: int = 150) -> str:
    start = max(0, col - width // 2)
    return ('...' if start else '') + line[start:start + width].strip('\t') + ('...' if len(line) > start + width else '')


def first_difference(a: Side, b: Side, ka, kb, trees):
    """the lines that show item KA of A beside KB of B (None: that side has none)"""
    side, k = (a, ka) if ka is not None else (b, kb)
    out = [f'the first: {side.items[k].kind} {side.shown(k)}']
    lines = [s.plain[x].split('\n') if x is not None else [] for s, x in ((a, ka), (b, kb))]
    n = 0
    while n < min(map(len, lines)) and lines[0][n] == lines[1][n]:
        n += 1
    for tag, s, x, tree in zip('AB', (a, b), (ka, kb), trees):
        if x is None:
            out.append(f'  {tag}: none')
            continue
        form = form_of(s.shown(x), tree)
        near = place_near(s.items[x].text, n)
        said = [form or ('no definition of that name in a file: a macro made it' if tree else ''), f'near {near}' if near else '']
        out.append(f'  {tag}: C line {s.items[x].line + n}' + ''.join(f', {t}' for t in said if t))
    if ka is None or kb is None:
        return [*out, f'  {"-" if kb is None else "+"} {window((lines[0] or lines[1])[0], 0)}']
    if lines[0] == lines[1]:
        other = next(((r, q) for r, q in zip(a.refs[ka], b.refs[kb])
                      if a.label[a.of_name[r]] != b.label[b.of_name[q]]), None) if len(a.refs[ka]) == len(b.refs[kb]) else None
        return [*out, f'  the same text, but it calls another {a.base(other[0]) if other else "function of the same name"}']
    texts = [x[n] if n < len(x) else '(the end)' for x in lines]
    col = next((c for c, (p, q) in enumerate(zip(*texts)) if p != q), min(map(len, texts)))
    if n:
        out.append(f'    {window(lines[0][n - 1], 0)}')
    return [*out, f'  - {window(texts[0], col)}', f'  + {window(texts[1], col)}']


# ---- the comparison --------------------------------------------------------------------------------------------------


def compare(ta: str, tb: str, trees=(None, None)):
    """('SAME' | 'ORDER' | 'DIFFERS', what is said of it, the lines that show it) for two kits' C"""
    size = f'{ta.count(chr(10))} lines of C'
    if ta == tb:
        return 'SAME', f'every byte ({size})', []
    if masked(ta) == masked(tb):
        pa, pb = PLACE.findall(ta), PLACE.findall(tb)
        return 'SAME', f'all but {sum(x != y for x, y in zip(pa, pb))} of {plural(len(pa), "source place")} ({size})', []
    a, b = Side(ta), Side(tb)
    seen = 0
    while True:  # until a round tells no more items apart: then equal labels are equal functions, calls and all
        a.refine()
        b.refine()
        apart = len({*a.label, *b.label})
        if apart == seen:
            break
        seen = apart
    if not only_in(a, b, 'label') and not only_in(b, a, 'label'):
        said = []
        for k in KINDS:
            away, renamed, elsewhere = moved(a, b, k)
            said += [f'{plural(away, k)} moved'] if away else []
            said += [f'{plural(renamed, k)} numbered otherwise'] if renamed else []
            said += [f'{plural(len(elsewhere), k)} in another section ({listed(elsewhere)})'] if elsewhere else []
        return 'ORDER', f'the same {counted(i for i in a.items if i.kind in KINDS)}; {", ".join(said) or "the preamble moved"}', []
    # what differs in its own text; what only calls something else counts when nothing does
    what = 'key' if only_in(a, b, 'key') or only_in(b, a, 'key') else 'label'
    da, db = only_in(a, b, what), only_in(b, a, what)
    free = collections.defaultdict(collections.deque)
    for k in db:
        free[b.items[k].kind, b.shown(k)].append(k)
    pairs = []
    for k in da:
        same_name = free[a.items[k].kind, a.shown(k)]
        pairs.append((k, same_name.popleft() if same_name else None))
    paired = {y for _, y in pairs}
    pairs += [(None, k) for k in db if k not in paired]
    rank = {'function': 0, 'variable': 1, 'type': 2}

    def order(p):
        i = a.items[p[0]] if p[0] is not None else b.items[p[1]]
        return p[0] is None or p[1] is None, rank.get(i.kind, 3), i.line

    pairs.sort(key=order)
    either = [(a, x) if x is not None else (b, y) for x, y in pairs]
    show = first_difference(a, b, *pairs[0], trees)
    names = [f'{s.shown(k)}{" (only in A)" if y is None else " (only in B)" if x is None else ""}'
             for (s, k), (x, y) in zip(either[1:], pairs[1:])]
    if names:
        show.append(f'then: {listed(names)}')
    return 'DIFFERS', counted(s.items[k] for s, k in either), show


# ---- where the C comes from ------------------------------------------------------------------------------------------


def c_text(path: Path):
    """the C of a kit in PATH, a C file or a build folder, or None"""
    if path.is_file() and path.suffix == '.c':
        return path.read_text(encoding='utf-8')
    if path.is_dir():
        whole = path / 'kit.c'
        if whole.is_file():
            return whole.read_text(encoding='utf-8')
        parts = sorted(path.glob('kit_p*.c'), key=lambda p: int(re.search(r'\d+', p.stem).group()))
        if parts:
            return '\n'.join(p.read_text(encoding='utf-8') for p in (path / 'kit_shared.h', *parts))
    return None


def git(repo: Path, *args) -> str:
    r = subprocess.run(['git', '-C', str(repo), *args], capture_output=True, text=True)
    if r.returncode:
        raise CannotCompare(f'git {" ".join(args)}: {r.stderr.strip() or f"exit {r.returncode}"}')
    return r.stdout


def tree_of(what: str, repo: Path, work: Path):
    """the source tree of WHAT, a folder with src/files.cmake or a commit of REPO, which is written below WORK"""
    if (Path(what) / 'src/files.cmake').is_file():
        return Path(what).resolve()
    commit = git(repo, 'rev-parse', '--verify', f'{what}^{{commit}}').strip()
    tree, done = work / commit[:12], work / f'{commit[:12]}.whole'
    if not done.exists():
        have = git(repo, 'ls-tree', '--name-only', commit).split()
        archive = work / f'{commit[:12]}.tar'
        git(repo, 'archive', '-o', str(archive), commit, *(f for f in TREE_FOLDERS if f in have))
        with tarfile.open(archive) as t:
            t.extractall(tree, filter='data')
        archive.unlink()
        done.touch()
    return tree


def machines_check():
    spec = importlib.util.spec_from_file_location('check_machines', Path(__file__).resolve().parent / 'check-machines.py')
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def lowered(cm, tree: Path, case, work: Path, args):
    """(the C of CASE's kit from TREE, its Lisp files)"""
    machine, gpu, exclude = case
    work.mkdir(exist_ok=True)
    script = work / 'resolve.cmake'
    cm.write_if_changed(script, cm.RESOLVE_CMAKE)
    folder, files, why = cm.resolve(tree, args.cmake, work, script, machine, gpu, args.timeout)
    if why:
        raise CannotCompare(why)
    files = [f for f in files if Path(f).name not in exclude]
    rsp, kit_c = folder / 'kit.rsp', folder / 'kit.c'
    rsp.write_text('\n'.join(files) + '\n', encoding='utf-8')
    kit_c.unlink(missing_ok=True)
    cmd = [str(args.ctil), '--emit', str(kit_c), '-R', 'unix', '--workers', '2', *(['--cache', args.cache] if args.cache else [])]
    try:
        r = subprocess.run([*cmd, f'@{rsp}'], capture_output=True, text=True, timeout=args.timeout)
    except subprocess.TimeoutExpired:
        raise CannotCompare(f'ctil --emit ran for {args.timeout} s without an end (--timeout)') from None
    if r.returncode or not kit_c.is_file():
        raise CannotCompare(f'{tree.name}: ctil --emit: {(r.stderr or r.stdout).strip() or f"exit {r.returncode}"}')
    return kit_c.read_text(encoding='utf-8'), files


def ctil_differs(trees) -> bool:
    """whether ctil's own sources are not the same in the two TREES"""
    def files(t):
        return {p.relative_to(t).as_posix(): p.read_bytes() for f in CTIL_SOURCES for p in (t / f).rglob('*') if p.is_file()}
    return files(trees[0]) != files(trees[1])


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('a', metavar='A', help='a commit, a source tree, a C file or a build folder')
    ap.add_argument('b', metavar='B', help='the same, after the change')
    ap.add_argument('machines', nargs='*', metavar='MACHINE[:GPU[+OPTION...]]', help='as check-machines.py takes them (default GPU: vk)')
    ap.add_argument('--ctil', type=Path, help='the ctil that makes the C of commits and source trees')
    ap.add_argument('--repo', type=Path, default=ROOT, help='the repository of the commits (default: this one)')
    ap.add_argument('--cmake', default='cmake')
    ap.add_argument('--cache', help="ctil's run cache")
    ap.add_argument('--work-dir', type=Path, help='where the trees and the C go and stay (default: a folder that is removed)')
    ap.add_argument('--timeout', type=int, default=600, help='seconds for one kit (default 600)')
    args = ap.parse_args()
    differs = failed = False

    def say(name, result):
        nonlocal differs
        verdict, what, show = result
        differs |= verdict == 'DIFFERS'
        print(f'{verdict:7s} {name}: {what}', flush=True)
        for line in show:
            print(f'  {line}', flush=True)

    try:
        if not args.machines:
            texts = [c_text(Path(x)) for x in (args.a, args.b)]
            for x, t in zip((args.a, args.b), texts):
                if t is None:
                    raise CannotCompare(f"{x} is no C file and no build folder with a kit's C; for a commit or a source tree name a machine")
            say(f'{args.a} {args.b}', compare(*texts))
            return int(differs)
        if args.ctil is None or not args.ctil.is_file():
            raise CannotCompare(f'--ctil {args.ctil}: no ctil there, and the C of a machine is made with one')
        args.ctil = args.ctil.resolve()
        cm = machines_check()
        with tempfile.TemporaryDirectory(prefix='xspe-kit-c-compare-') as td:
            work = (args.work_dir or Path(td)).resolve()
            work.mkdir(parents=True, exist_ok=True)
            trees = [tree_of(x, args.repo, work) for x in (args.a, args.b)]
            if ctil_differs(trees):
                print(f"ctil's own sources differ between A and B: both kits are made with {args.ctil}", flush=True)
            for case in map(cm.parse_case_arg, args.machines):
                try:
                    made = [lowered(cm, tree, case, work / tag, args) for tag, tree in zip('ab', trees)]
                    say(f'{case[0]} {case[1]}', compare(made[0][0], made[1][0], [(t, files) for t, (_, files) in zip(trees, made)]))
                except CannotCompare as e:
                    print(f'kit-c-compare: {case[0]} {case[1]}: {e}', file=sys.stderr)
                    failed = True
    except CannotCompare as e:
        print(f'kit-c-compare: {e}', file=sys.stderr)
        return 2
    return 2 if failed else int(differs)


if __name__ == '__main__':
    sys.exit(main())
