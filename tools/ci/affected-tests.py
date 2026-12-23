#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""affected-tests.py: the tests of a build tree a commit range reaches (docs/tests.md, "The tests a change reaches").

  affected-tests.py --build DIR [--base-build DIR] RANGE

RANGE is A..B or A...B (what B changed since the merge base of A and B), or B alone (since its merge base with
origin/main). DIR is a tree configured from B: its source's HEAD is B, configured after B's last change to a
file the configure step reads (ninja -t query build.ninja).

A test reaches a changed file when it reads it:
- a file or folder its command line names (a -D value's list too, and its ENVIRONMENT and WORKING_DIRECTORY):
  its golden file, its Lisp files (ctil loads only the files it is given), a cmake -P script and what that
  script includes or names under the source tree; a script that hands the source tree on whole (-S ${SRC},
  -DXSPE_SRC=${SRC}) reads all of it;
- for a file the build makes (ctil, the kit, the tiles and plans): what ninja reads to make it (ninja -t
  inputs), the headers each object of it was compiled with (ninja -t deps, once the tree is built) and the
  source files its compile definitions name (ctil's prelude.lisp and clsyms.lisp);
- a build target it names with a label build:<target> (a test that reads the target's outputs through a folder
  its command line names, which this map cannot place: tests/present/resolute.cmake's objects): what ninja reads
  to make it, as above; run-tests.py builds that target before the test runs;
- what the setup tests of a fixture it requires read (a gate fixture's aside: GATE_FIXTURES).
A changed file the configure step reads (CMakeLists.txt, a .cmake file, cpmfile.json): a change to its comments
or layout alone reaches nothing; any other reaches the tests that are new, or whose command line, build inputs
or configure-written files differ from a tree configured from the merge base (suite-set.py's comparison). That
tree is made by this script in DIR/affected-base (a detached worktree and a configure-only build, with DIR's
cache keys) and kept for the next run; --base-build names one instead. When DIR's XSPE_MACHINE has no
src/sys/<machine>/machine.cmake at the merge base, that configure is skipped and every test of DIR is new. A changed file no test reads and the
configure step does not read is said, with the tests that run its folder's targets in another configuration
(a generator's regen tests under XSPE_REGEN=ON).

Prints the ctest command, each test with the changed files that reach it, how many tests reach none, and each
changed file that reaches no test, with why. Exit 0; 1 when git, cmake, ctest or ninja fails (its words); 2 on
an argument refused (named, with the value given and the one in effect)."""
import argparse, hashlib, importlib.util, json, ntpath, os, re, shlex, subprocess, sys, tempfile, time

sys.dont_write_bytecode = True  # the source tree stays as it is
_spec = importlib.util.spec_from_file_location(
    'suite_set', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'suite-set.py'))
ss = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ss)

# -D values that name an output, the build tree or a mode, not something the test reads
NOT_INPUTS = {'OUT', 'BIN', 'ACCEPT', 'MODE', 'PREFIX', 'NAME', 'GOT'}
# commands of a -P script whose arguments are text, not files it reads
TEXT_COMMANDS = {'message', 'string'}
# the cache keys of the build itself a base tree takes from DIR (the rest of CMAKE_* is CMake's own)
CMAKE_KEYS = {'CMAKE_C_COMPILER', 'CMAKE_BUILD_TYPE', 'CMAKE_C_FLAGS', 'CMAKE_MAKE_PROGRAM'}
BASE_DIR = 'affected-base'


# fixtures whose setup only decides whether the run goes on, and writes nothing a test reads
GATE_FIXTURES = {'xspe_ctest_scope'}
# a test's label that names a build target it needs (Reads.load)
BUILD_LABEL = 'build:'


class Refused(Exception):
    """an argument refused: exit 2"""


class Failed(Exception):
    """git, cmake, ctest or ninja failed: exit 1"""


def run(cmd, cwd=None, env=None):
    r = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True)
    if r.returncode != 0:
        raise Failed('%s failed (%d): %s' % (' '.join(cmd), r.returncode, (r.stderr or r.stdout).strip()[-600:]))
    return r.stdout


def expand_rsp(cmd):
    """CMD with each @FILE argument (a response file: xspe_search_fixture's input list, a test's ctil options) followed
    by the arguments its lines hold, so the files a test reads through one are read too; the @FILE stays, as the file
    the configure step wrote"""
    out = []
    for a in cmd:
        out.append(a)
        if a.startswith('@') and os.path.isfile(a[1:]):
            with open(a[1:], encoding='utf-8', errors='replace') as f:
                for line in f:
                    try:
                        out += shlex.split(line)
                    except ValueError:
                        out += line.split()
    return out


def cache_entries(build):
    """CMakeCache.txt's entries: name -> (type, value)"""
    out = {}
    for line in open(os.path.join(build, 'CMakeCache.txt'), encoding='utf-8', errors='replace'):
        m = re.match(r'^([^#/][^:=]*):([A-Z_]+)=(.*)$', line.rstrip('\n'))
        if m:
            out[m.group(1)] = (m.group(2), m.group(3))
    return out


# --- CMake's language, as far as this script needs it: tokens, commands, variables

_BRACKET = re.compile(r'\[(=*)\[')


def cmake_tokens(text):
    """TEXT's tokens with (line, token): the comments and the space between tokens left out (cmake-language(7)):
    a quoted or bracket argument whole, an unquoted one, a parenthesis"""
    toks, i, n, line = [], 0, len(text), 1
    while i < n:
        c = text[i]
        if c == '\n':
            line += 1
            i += 1
            continue
        if c.isspace():
            i += 1
            continue
        if c == '#':
            m = _BRACKET.match(text, i + 1)
            if m:
                end = text.find(']' + m.group(1) + ']', m.end())
                j = n if end < 0 else end + len(m.group(1)) + 2
            else:
                j = text.find('\n', i)
                j = n if j < 0 else j
            line += text.count('\n', i, j)
            i = j
            continue
        start = i
        if c in '()':
            j = i + 1
        elif c == '"':
            j = i + 1
            while j < n and text[j] != '"':
                j += 2 if text[j] == '\\' else 1
            j += 1
        else:
            m = _BRACKET.match(text, i)
            if m:
                end = text.find(']' + m.group(1) + ']', m.end())
                j = n if end < 0 else end + len(m.group(1)) + 2
            else:
                j = i
                while j < n and not text[j].isspace() and text[j] not in '()#"':
                    j += 2 if text[j] == '\\' else 1
        toks.append((line, text[start:j]))
        line += text.count('\n', start, j)
        i = j
    return toks


def cmake_commands(text):
    """TEXT's command invocations: (name in lower case, line, argument tokens, the enclosing if() conditions)"""
    toks = cmake_tokens(text)
    cmds, conds, i = [], [], 0
    while i < len(toks):
        line, name = toks[i]
        if i + 1 < len(toks) and toks[i + 1][1] == '(' and re.match(r'^[A-Za-z_][A-Za-z0-9_]*$', name):
            depth, j, args = 1, i + 2, []
            while j < len(toks) and depth:
                t = toks[j][1]
                depth += (t == '(') - (t == ')')
                if depth:
                    args.append(t)
                j += 1
            lname = name.lower()
            cmds.append((lname, line, args, list(conds)))
            if lname == 'if':
                conds.append(' '.join(args))
            elif lname == 'endif' and conds:
                conds.pop()
            i = j
        else:
            i += 1
    return cmds


def unquote(tok):
    if tok.startswith('"') and tok.endswith('"') and len(tok) >= 2:
        return tok[1:-1]
    m = _BRACKET.match(tok)
    if m:
        return tok[m.end():len(tok) - len(m.group(1)) - 2]
    return tok


def code_of(text):
    """what CMake runs of TEXT: its tokens, comments and layout aside"""
    return [t for _, t in cmake_tokens(text)]


def cache_keys_declared(text):
    """the cache variables TEXT declares (option(K ...), set(K ... CACHE ...))"""
    keys = set()
    for name, _, args, _ in cmake_commands(text):
        if name == 'option' and args:
            keys.add(unquote(args[0]))
        elif name == 'set' and 'CACHE' in args[1:]:
            keys.add(unquote(args[0]))
    return keys


# --- the trees

def is_abs(p):
    return p.startswith('/') or bool(re.match(r'^[A-Za-z]:[\\/]', p)) or os.path.isabs(p)


class _Tree(ss.Tree):
    """suite-set.py's Tree with Windows drive-letter and separator normalization"""

    def __init__(self, build, src):
        self._win = os.name == 'nt' or bool(re.match(r'^[A-Za-z]:[\\/]', src)) or bool(re.match(r'^[A-Za-z]:[\\/]', build))
        self._pm = ntpath if self._win else os.path
        self.build, self.src = build, src
        self._build_nc = self._nc(self._pm.normpath(build))
        self._src_nc = self._nc(self._pm.normpath(src))
        if self._win:
            pats = [(build, '$B'), (build.replace('\\', '/'), '$B'),
                    (src, '$S'), (src.replace('\\', '/'), '$S')]
            self._norm_pats = [(re.compile(re.escape(p), re.I), repl) for p, repl in pats]
        else:
            self._norm_pats = None

    def _nc(self, p):
        return p.replace('/', '\\').lower() if self._win else os.path.normcase(p)

    def inbuild(self, p):
        pn = self._nc(self._pm.normpath(p))
        sep = '\\' if self._win else os.sep
        return pn == self._build_nc or pn.startswith(self._build_nc + sep) or pn.startswith(self._build_nc + '/')

    def rel(self, p):
        p = self._pm.normpath(p if is_abs(p) else self._pm.join(self.build, p))
        if self.inbuild(p):
            return None
        pn = self._nc(p)
        sep = '\\' if self._win else os.sep
        if pn == self._src_nc or pn.startswith(self._src_nc + sep) or pn.startswith(self._src_nc + '/'):
            return self._pm.relpath(p, self.src).replace('\\', '/')
        return None

    def norm(self, text):
        if self._norm_pats is None:
            return text.replace(self.build, '$B').replace(self.src, '$S')
        for pat, repl in self._norm_pats:
            text = pat.sub(repl, text)
        return text


class Reads:
    """what each test of one configured build tree reads: per test its command line ($S and $B for the trees),
    the source files and folders it reads, and the configure-written files it reads (their text)"""

    def __init__(self, build):
        self.build = os.path.realpath(build)
        if not os.path.isfile(os.path.join(self.build, 'CMakeCache.txt')):
            raise Refused('%s is not a configured build tree: it has no CMakeCache.txt' % build)
        self.cache = cache_entries(self.build)
        home = self.cache.get('CMAKE_HOME_DIRECTORY')
        if not home:
            raise Refused('%s has no CMAKE_HOME_DIRECTORY in its CMakeCache.txt' % build)
        self.src = os.path.realpath(home[1])
        gen = self.cache.get('CMAKE_GENERATOR', ('', ''))[1]
        if 'Ninja' not in gen:
            raise Refused('%s was generated for %s: this script reads ninja\'s graph (cmake -G Ninja)'
                          % (build, gen or 'no generator'))
        self.ninja_exe = self.cache.get('CMAKE_MAKE_PROGRAM', ('', 'ninja'))[1]
        self.ctest_exe = self.cache.get('CMAKE_CTEST_COMMAND', ('', 'ctest'))[1]
        self.tree = _Tree(self.build, self.src)
        self.tests = None
        self._cmake_cmds = {}

    def ninja(self, *args):
        # -n: a tool run keeps the logs of a build that may be running in the tree as they are
        return run([self.ninja_exe, '-n', '-C', self.build] + list(args))

    def stale(self):
        """why the tree's configure step is older than what it read, or None: ninja's own answer, nothing run.
        A tree with a CONFIGURE_DEPENDS glob re-checks its globs on every run, so its dry run always says it would
        re-run CMake: there the files the configure step read are held to build.ninja's time here, and the globs
        are run again apart, the stamp file they touch on a change left alone"""
        out = self.ninja('build.ninja')
        if 'no work to do' in out:
            return None
        steps = {re.sub(r'^\[\d+/\d+\]\s*', '', x).strip() for x in out.splitlines() if re.match(r'^\[\d+/\d+\]', x)}
        _, newest = self.configure_inputs()
        when = time.strftime('%H:%M:%S', time.localtime(newest[0])) if newest[1] else 'no time'
        plain = 'ninja would re-run CMake; the newest file it read is %s, from %s' % (newest[1], when)
        if 'Re-checking globbed directories...' not in steps or steps - {'Re-checking globbed directories...',
                                                                         'Re-running CMake...'}:
            return plain
        built = os.path.getmtime(os.path.join(self.build, 'build.ninja'))
        for line in self.ninja('-t', 'query', 'build.ninja').splitlines()[1:]:
            p = line.strip()
            if p == 'outputs:':
                break
            p = p.lstrip('|').strip()
            if not p or p.startswith('input:'):
                continue
            q = p if os.path.isabs(p) else os.path.join(self.build, p)
            if os.path.isfile(q) and os.path.getmtime(q) > built:
                return '%s changed after it (%s against build.ninja\'s %s)' % (
                    self.tree.rel(q) or os.path.relpath(q, self.build).replace('\\', '/'),
                    time.strftime('%H:%M:%S', time.localtime(os.path.getmtime(q))),
                    time.strftime('%H:%M:%S', time.localtime(built)))
        return self._globs_changed()

    def _globs_changed(self):
        """CMake's own glob check (CMakeFiles/VerifyGlobs.cmake) run apart, with the touch of its stamp turned into
        an error: what it added or removed, or None"""
        path = os.path.join(self.build, 'CMakeFiles', 'VerifyGlobs.cmake')
        text = open(path, encoding='utf-8', errors='replace').read() if os.path.isfile(path) else ''
        # CMake <3.31 prints only "-- GLOB mismatch!" without listing the added/removed paths;
        # compute the diff from NEW_GLOB / OLD_GLOB before stopping when the script does not print it.
        if 'NEW_ONLY' in text:
            repl = 'message(FATAL_ERROR "affected-tests: a glob changed")'
        else:
            repl = (
                'set(_at_new ${NEW_GLOB})\n'
                '  set(_at_old ${OLD_GLOB})\n'
                '  if(_at_new AND OLD_GLOB)\n'
                '    list(REMOVE_ITEM _at_new ${OLD_GLOB})\n'
                '  endif()\n'
                '  if(_at_old AND NEW_GLOB)\n'
                '    list(REMOVE_ITEM _at_old ${NEW_GLOB})\n'
                '  endif()\n'
                '  foreach(_f IN LISTS _at_new)\n'
                '    message("  +${_f}")\n'
                '  endforeach()\n'
                '  foreach(_f IN LISTS _at_old)\n'
                '    message("  -${_f}")\n'
                '  endforeach()\n'
                '  message(FATAL_ERROR "affected-tests: a glob changed")'
            )
        check, n = re.subn(r'file\(TOUCH_NOCREATE "[^"]*"\)', repl, text)
        if not n:
            return ('ninja re-checks its globs on every run, and %s has no touch of its stamp this script can turn '
                    'into an answer' % path)
        cmake = self.cache.get('CMAKE_COMMAND', ('', 'cmake'))[1]
        fd, tmp = tempfile.mkstemp(suffix='.cmake')
        try:
            with os.fdopen(fd, 'w') as f:
                f.write(check)
            r = subprocess.run([cmake, '-P', tmp], capture_output=True, text=True)
        finally:
            os.remove(tmp)
        said = r.stdout + r.stderr
        if r.returncode == 0:
            return None
        if 'GLOB mismatch' not in said:
            raise Failed('%s -P (a copy of %s) failed (%d): %s' % (cmake, path, r.returncode, said.strip()[-400:]))
        moved = [x.strip() for x in said.splitlines() if re.match(r'^\s+[+-](?:/|[A-Za-z]:[\\/])', x)]
        return 'a CONFIGURE_DEPENDS glob changed: %s' % (' '.join(self.tree.norm(m) for m in moved[:6]) +
                                                          (' ...' if len(moved) > 6 else '') or 'its list differs')

    def configure_inputs(self):
        """the files the configure step read, as source paths, and the newest one's (mtime, path)"""
        got, newest = set(), (0, None)
        for line in self.ninja('-t', 'query', 'build.ninja').splitlines():
            p = line.strip().lstrip('|').strip()
            if is_abs(p):
                r = self.tree.rel(p)
                if r is not None:
                    got.add(r)
                    if os.path.exists(p):
                        newest = max(newest, (os.path.getmtime(p), r))
        return got, newest

    def load(self):
        """read every test's command and what it reads"""
        self.configure, _ = self.configure_inputs()
        self._parse_ninja()
        j = json.loads(run([self.ctest_exe, '--test-dir', self.build, '--show-only=json-v1']))
        # the cmake lines this tree's tests were registered from (every frame of their backtraces)
        graph = j.get('backtraceGraph', {})
        files = graph.get('files', [])
        self.sites = {(os.path.normcase(os.path.realpath(files[n['file']])), n.get('line'))
                      for n in graph.get('nodes', [])
                      if 'file' in n and n['file'] < len(files)}
        self._built = {}
        tests, written = {}, None
        for t in j['tests']:
            props = {p['name']: p['value'] for p in t.get('properties', [])}
            cmd = expand_rsp(t.get('command') or [])
            if not cmd:
                # ctest leaves out the command of a test whose program is not built yet (ctil, a C test, every test
                # of the base tree, which is never built): CTestTestfile.cmake's, its response files read as ctest's
                written = self._ctest_files() if written is None else written
                cmd = expand_rsp(written.get(t['name'], []))
            r = {'argv': [self.tree.norm(a) for a in cmd], 'files': set(), 'prefixes': set(), 'written': {},
                 'hfiles': set(), 'hprefixes': set(), 'unbuilt': set(), 'whole': [],
                 'built_outs': set(), 'lisp_inputs': set(),
                 'setup': props.get('FIXTURES_SETUP') or [], 'requires': props.get('FIXTURES_REQUIRED') or [],
                 'disabled': bool(props.get('DISABLED'))}
            dvars = {}
            # a -P script names what it reads under a folder it is given (_script): the folder is not all read
            script = cmd[cmd.index('-P') + 1] if (cmd and os.path.basename(cmd[0]).lower().startswith('cmake')
                                                  and '-P' in cmd[:-1]) else None
            for i, a in enumerate(cmd):
                key, vals = None, [a]
                if a.startswith('-D') and '=' in a:
                    key, v = a[2:].split('=', 1)
                    key = key.split(':', 1)[0]
                    vals = v.split(';')
                    dvars[key] = v
                elif i > 0 and a.startswith('-') and '=' in a:
                    vals = a.split('=', 1)[1].split(';')
                if key in NOT_INPUTS:
                    continue
                for v in vals:
                    if not (script and key and os.path.isdir(v)):
                        self._arg(v, r, root_ok=False)
            if script:
                self._script(script, dvars, r, set())
            for e in props.get('ENVIRONMENT') or []:
                if '=' in e:
                    for v in re.split(r';|:(?![\\/])', e.split('=', 1)[1]):
                        self._arg(v, r, root_ok=False)
            wd = props.get('WORKING_DIRECTORY')
            if wd:
                self._arg(wd, r, root_ok=False)
            # a build target the test declares (LABELS build:<target>): it reads what the target makes; a name that is
            # no output of build.ninja stays as it is, and resolve_targets makes the whole build for it
            for lab in props.get('LABELS') or []:
                if lab.startswith(BUILD_LABEL):
                    tgt = lab[len(BUILD_LABEL):]
                    if tgt in self.outputs:
                        self._built_reads(os.path.join(self.build, tgt), r)
                    else:
                        r['built_outs'].add(tgt)
            # a script run by its interpreter reads what it opens, which its command line does not say
            if cmd and re.match(r'^(python[0-9.]*|sh|bash|dash|perl)(\.exe)?$', os.path.basename(cmd[0]), re.I):
                own = [self.tree.rel(a) for a in cmd[1:] if is_abs(a) and os.path.isfile(a)]
                own = [x for x in own if x is not None]
                if own:
                    r['whole'].append('%s runs in its interpreter and reads what it opens' % own[0])
                    r['prefixes'].add('')
            r['lisp_inputs'] |= {f for f in r['files'] if f.endswith('.lisp')} - self.ctil_inputs_only(r)
            r['uses_read_mode'] = '--read' in r['argv'] or '-DMODE=--read' in r['argv']
            r['is_lisp_runner'] = any(
                'ctil' in os.path.basename(a).lower() or 'ecl' in os.path.basename(a).lower()
                or a.startswith('-DCTIL=') or a.startswith('-DECL=')
                for a in r['argv']
            )
            r['own'] = {'files': r['files'] | r['hfiles'], 'prefixes': r['prefixes'] | r['hprefixes']}
            tests[t['name']] = r
        # a fixture's setup tests write what the tests that require it read: those read what the setups read. A gate
        # fixture's setup writes nothing a test reads (xspe_ctest_scope: it only stops a ctest run that names no
        # tests, cmake/ctestscope.cmake): the tests that require it do not read what it reads
        changed = True
        while changed:
            changed = False
            for r in tests.values():
                for f in r['requires']:
                    if f in GATE_FIXTURES:
                        continue
                    for s in tests.values():
                        if f in s['setup'] and s is not r:
                            before = sum(len(r[k]) for k in ('files', 'prefixes', 'written', 'hfiles', 'hprefixes', 'built_outs', 'lisp_inputs'))
                            for k in ('files', 'prefixes', 'hfiles', 'hprefixes', 'unbuilt', 'built_outs', 'lisp_inputs'):
                                r[k] |= s[k]
                            r['written'].update(s['written'])
                            changed |= before != sum(len(r[k]) for k in ('files', 'prefixes', 'written', 'hfiles',
                                                                          'hprefixes', 'built_outs', 'lisp_inputs'))
        self.tests = tests
        return self

    def ctil_inputs_only(self, r):
        """source files pulled in exclusively via ctil/ctil_moved binaries (not via test INPUT or kit.c)"""
        if not self.ctil_inputs:
            return set()
        # Any .lisp file that was NOT directly named as a test's own non-ctil input
        direct = set()
        for out in r['built_outs']:
            if out not in self.ctil_outs and out in self._built:
                direct |= self._built[out]['files']
        return (self.ctil_inputs - direct) - r.get('direct_src_files', set())

    def _ctest_files(self):
        """each test's command as the CTestTestfile.cmake files of the tree write it: name -> argv"""
        out = {}
        for root, dirs, files in os.walk(self.build):
            dirs[:] = [d for d in dirs if d != BASE_DIR and not d.startswith('.')]
            if 'CTestTestfile.cmake' not in files:
                continue
            text = open(os.path.join(root, 'CTestTestfile.cmake'), encoding='utf-8', errors='replace').read()
            for name, _, args, _ in cmake_commands(text):
                if name == 'add_test' and len(args) >= 2:
                    out.setdefault(unquote(args[0]), [re.sub(r'\\([\\"$])', r'\1', unquote(x)) for x in args[1:]])
        return out

    # what one value of a command line reads
    def _arg(self, v, r, root_ok):
        for pre in ('-I', '-L'):
            if v.startswith(pre) and is_abs(v[len(pre):]):
                v = v[len(pre):]
        if not is_abs(v):
            return
        p = os.path.normpath(v)
        if self.tree.inbuild(p):
            if os.path.normcase(p) == self.tree._build_nc or os.path.isdir(p):
                return
            self._built_reads(p, r)
            return
        rel = self.tree.rel(p)
        if rel is None:
            return
        if rel == '.':
            # the source root itself: a script decides what it reads of it (_script); elsewhere all of it
            if root_ok:
                r['prefixes'].add('')
            return
        if os.path.isdir(p):
            r['prefixes'].add(rel.rstrip('/') + '/')
        else:
            r['files'].add(rel)
            r.setdefault('direct_src_files', set()).add(rel)

    @staticmethod
    def _ninja_paths(text):
        """the paths of a build line's part, ninja's escapes ($ , $:, $$) undone"""
        return [re.sub(r'\$(.)', r'\1', o) for o in re.split(r'(?<!\$) +', text.strip()) if o]

    def _parse_ninja(self):
        """build.ninja's outputs; for each object, the source files its compile definitions name and the folders
        it may take headers from (its sources' and its INCLUDES' under the source tree); the headers each object
        was compiled with (ninja -t deps), where the tree has been built; and output -> CMake target map"""
        self.outputs, self.defines, self.objdirs = set(), {}, {}
        self.target_map, self.ctil_outs, self.ctil_inputs = {}, set(), set()
        util_pending, util_cf, phony_alias = None, {}, {}
        out = None
        for line in open(os.path.join(self.build, 'build.ninja'), encoding='utf-8', errors='replace'):
            um = re.match(r'^# Utility command for (\S+)', line)
            if um:
                util_pending = um.group(1)
                continue
            m = re.match(r'^build ((?:[^:$]|\$.)*):', line)
            if m:
                outs = [o.replace('\\', '/') for o in self._ninja_paths(m.group(1)) if o != '|']
                self.outputs.update(outs)
                out = outs[0] if outs else None
                rest = self._ninja_paths(line[m.end():])
                if out and rest:
                    rule = rest[0]
                    explicit = []
                    for t in rest[1:]:
                        if t in ('|', '||'):
                            break
                        explicit.append(t)
                    if '_COMPILER__' in rule:
                        self.objdirs[out] = {os.path.dirname(x) for x in map(self.tree.rel, explicit) if x is not None}
                    elif '_LINKER__' in rule:
                        lm = re.search(r'_LINKER__(.+?)_(?:Debug|Release|RelWithDebInfo|MinSizeRel|)$', rule)
                        if lm:
                            # CMake writes a character that a rule's name may not have as .xx, its code: 5.15 is 5.2e15
                            name = re.sub(r'\.([0-9a-f]{2})', lambda x: chr(int(x.group(1), 16)), lm.group(1))
                            for o in outs:
                                self.target_map.setdefault(o, name)
                    elif rule == 'phony':
                        exp_norm = [x.replace('\\', '/') for x in explicit]
                        if util_pending and (out == util_pending or out.endswith('/' + util_pending)):
                            if exp_norm and exp_norm[0].endswith('CMakeFiles/' + util_pending):
                                util_cf[exp_norm[0]] = util_pending
                            util_pending = None
                        elif out in util_cf:
                            tname = util_cf[out]
                            for d in exp_norm:
                                if not d.startswith('CMakeFiles/') and '/CMakeFiles/' not in d:
                                    self.target_map.setdefault(d, tname)
                        elif ('/' not in out and not out.startswith('cmake_')
                              and not out.endswith(('.exe', '.util'))
                              and out not in ('all', 'default', 'test', 'edit_cache',
                                              'rebuild_cache', 'clean', 'help')):
                            if len(exp_norm) == 1:
                                phony_alias[exp_norm[0]] = out
                                self.target_map.setdefault(exp_norm[0], out)
            elif out and line.startswith('  DEFINES = '):
                self.defines[out] = {self.tree.rel(p) for p in re.findall(r'((?:[A-Za-z]:)?[\\/][^\s"\\]+)', line)} - {None}
            elif out in self.objdirs and line.startswith('  INCLUDES = '):
                for d in re.findall(r'-I((?:[A-Za-z]:[\\/]|/)\S+)', line):
                    rel = self.tree.rel(d)
                    if rel is not None:
                        self.objdirs[out].add(rel)
            elif not line.startswith('  '):
                out = None
        for k, v in list(self.target_map.items()):
            if v in phony_alias:
                self.target_map[k] = phony_alias[v]
        self.ctil_outs = {
            o for o in self.outputs
            if self.target_map.get(o) in ('ctil', 'ctil1', 'ctil2', 'ctil_moved')
            or os.path.basename(o) in ('ctil', 'ctil.exe', 'ctil_moved', 'ctil_moved.exe')
        }
        self.deps = {}
        cur = None
        for line in self.ninja('-t', 'deps').splitlines():
            if line and not line.startswith(' '):
                cur = re.split(r':(?:\s|$)', line, maxsplit=1)[0].replace('\\', '/')
                self.deps[cur] = set()
            elif cur and line.strip():
                rel = self.tree.rel(line.strip())
                if rel is not None:
                    self.deps[cur].add(rel)

    def resolve_targets(self, outs):
        """CMake --target names for built outputs OUTS, falling back to 'all' if any cannot be resolved"""
        targets = set()
        for out in outs:
            if out in self.target_map:
                targets.add(self.target_map[out])
            elif out in self.outputs:
                targets.add(out)
            else:
                return ['all']
        return sorted(targets)

    def _built_reads(self, path, r):
        """what reading the build-tree file PATH reads: ninja's inputs to make it, the source files its objects'
        compile definitions name, and its objects' headers (from the deps log, or for an object not built yet
        its header folders, kept apart: a configure-only tree has no deps log to compare); a file the build does
        not make is the configure step's (its text kept)"""
        relb = os.path.relpath(path, self.build).replace('\\', '/')
        if relb not in self._built:
            got = {'files': set(), 'written': {}, 'hfiles': set(), 'hprefixes': set(), 'unbuilt': set()}
            if relb in self.outputs:
                for line in self.ninja('-t', 'inputs', relb).splitlines():
                    line = line.strip()
                    if not line:
                        continue
                    if is_abs(line):
                        rel = self.tree.rel(line)
                        if rel is not None:
                            got['files'].add(rel)
                            continue
                        if not self.tree.inbuild(line):
                            continue
                        line = os.path.relpath(line, self.build).replace('\\', '/')
                    if line in self.outputs:
                        got['files'] |= self.defines.get(line, set())
                        if line in self.deps:
                            got['hfiles'] |= self.deps[line]
                        elif line in self.objdirs:
                            got['unbuilt'].add(line)
                            got['hprefixes'] |= {d + '/' if d else '' for d in self.objdirs[line]}
                    elif os.path.isfile(os.path.join(self.build, line)):
                        got['written']['$B/' + line] = self.tree._digest(os.path.join(self.build, line))
            elif os.path.isfile(path):
                got['written']['$B/' + relb] = self.tree._digest(path)
            self._built[relb] = got
            if relb in self.ctil_outs:
                self.ctil_inputs |= got['files']
        got = self._built[relb]
        r['files'] |= got['files']
        if relb in self.outputs:
            r['built_outs'].add(relb)
        r['written'].update(got['written'])
        for k in ('hfiles', 'hprefixes', 'unbuilt'):
            r[k] |= got[k]

    def _script(self, script, dvars, r, seen):
        """a cmake -P script: itself, what it includes, the source files and folders it names through a
        variable that holds a source path; one that hands the source root itself on reads the whole tree"""
        p = os.path.normpath(script)
        rel = self.tree.rel(p)
        if rel is None or p in seen or not os.path.isfile(p):
            return
        seen.add(p)
        r['files'].add(rel)
        vars_ = dict(dvars)
        vars_['CMAKE_CURRENT_LIST_DIR'] = os.path.dirname(p)
        vars_['CMAKE_CURRENT_LIST_FILE'] = p
        if p not in self._cmake_cmds:
            self._cmake_cmds[p] = cmake_commands(open(p, encoding='utf-8', errors='replace').read())
        for name, line, args, _ in self._cmake_cmds[p]:
            if name == 'set' and len(args) >= 2 and re.match(r'^\w+$', args[0]) and 'CACHE' not in args:
                v = ';'.join(unquote(a) for a in args[1:] if a != 'PARENT_SCOPE')
                v = self._subst(v, vars_)
                if v is not None:
                    vars_[args[0]] = v
                    if v == vars_['CMAKE_CURRENT_LIST_DIR']:
                        continue    # its own folder kept under a name reads nothing: what it names under it does
            if name == 'include' and args:
                v = self._subst(unquote(args[0]), vars_)
                if v is None:
                    r['whole'].append('%s:%d includes %s, which this script cannot resolve' % (rel, line, args[0]))
                    r['prefixes'].add('')
                elif is_abs(v):
                    self._script(v, dvars, r, seen)
                continue
            if name in TEXT_COMMANDS:
                continue
            for a in args:
                for m in re.finditer(r'\$\{(\w+)\}((?:[\\/][A-Za-z0-9_.+\-/\\]*)?)', unquote(a)):
                    val = vars_.get(m.group(1))
                    if val is None:
                        continue
                    for item in val.split(';'):
                        if not is_abs(item) or self.tree.rel(item) is None:
                            continue
                        if not m.group(2) and os.path.normcase(os.path.normpath(item)) == self.tree._src_nc:
                            r['whole'].append('%s:%d hands on the source tree (%s)' % (rel, line, m.group(0)))
                            r['prefixes'].add('')
                            continue
                        q = os.path.normpath(item + m.group(2))
                        tail = a[a.index(m.group(0)) + len(m.group(0)):] if m.group(0) in a else ''
                        if tail[:1] in ('*', '?', '['):
                            q = os.path.dirname(q) if not os.path.isdir(q) else q
                        if os.path.isfile(q) and q.endswith('.cmake'):
                            self._script(q, dvars, r, seen)
                        else:
                            self._arg(q, r, root_ok=True)

    @staticmethod
    def _subst(text, vars_):
        """TEXT with its ${V} from VARS_, or None where one is not known"""
        miss = []

        def sub(m):
            if m.group(1) in vars_:
                return vars_[m.group(1)]
            miss.append(m.group(1))
            return ''
        out = re.sub(r'\$\{(\w+)\}', sub, text)
        return None if miss else out


HEADER = re.compile(r'\.(h|hh|hpp|inc|def)$')


def hits(path, r, whole=True):
    """does R (a test's reads) read PATH: one of its files or headers, a file under one of its folders, or a header
    under one of the header folders of an object not built yet; with WHOLE false, not through the whole tree"""
    if path in r['files'] or path in r.get('hfiles', ()):
        return True
    if any(path.startswith(p) for p in r['prefixes'] if p or whole):
        return True
    return bool(HEADER.search(path)) and any(path.startswith(p) for p in r.get('hprefixes', ()) if p or whole)


# --- git

class Range:
    def __init__(self, src, spec):
        self.src, self.spec = src, spec
        if '...' in spec:
            a, b = spec.split('...', 1)
        elif '..' in spec:
            a, b = spec.split('..', 1)
        else:
            a, b = 'origin/main', spec
        if not a or not b:
            raise Refused('RANGE %s needs a revision on each side (A..B, A...B, or B alone against origin/main)'
                          % spec)
        self.a, self.b = self._commit(a), self._commit(b)
        self.a_name, self.b_name = a, b
        r = subprocess.run(['git', '-C', src, 'merge-base', self.a, self.b], capture_output=True, text=True)
        if r.returncode != 0:
            raise Refused('%s and %s have no merge base in %s' % (a, b, src))
        self.base = r.stdout.strip()
        self.changes = []  # (status, path)
        out = run(['git', '-C', src, 'diff', '--name-status', '--no-renames', '-z', self.base, self.b])
        parts = out.split('\0')
        for i in range(0, len(parts) - 1, 2):
            self.changes.append((parts[i][:1], parts[i + 1]))

    def _commit(self, rev):
        r = subprocess.run(['git', '-C', self.src, 'rev-parse', '--verify', '--quiet', rev + '^{commit}'],
                           capture_output=True, text=True)
        if r.returncode != 0:
            raise Refused('%s is not a commit of %s' % (rev, self.src))
        return r.stdout.strip()

    def text(self, rev, path):
        r = subprocess.run(['git', '-C', self.src, 'show', '%s:%s' % (rev, path)], capture_output=True)
        return r.stdout.decode('utf-8', 'replace') if r.returncode == 0 else ''

    def has(self, rev, path):
        return subprocess.run(['git', '-C', self.src, 'cat-file', '-e', '%s:%s' % (rev, path)],
                              capture_output=True).returncode == 0

    def has_machine(self, rev, machine):
        """True if MACHINE exists at REV as src/sys/<machine>/machine.cmake (1- or 2-level) or as a unique
        2-level short alias src/sys/*/<machine>/machine.cmake."""
        if not machine:
            return False
        if self.has(rev, 'src/sys/%s/machine.cmake' % machine):
            return True
        if '/' not in machine:
            r = subprocess.run(
                ['git', '-C', self.src, 'ls-tree', '-r', '--name-only', rev, '--', 'src/sys'],
                capture_output=True, text=True,
            )
            if r.returncode == 0:
                suffix = '/%s/machine.cmake' % machine
                matches = [
                    p for p in r.stdout.splitlines()
                    if p.startswith('src/sys/') and p.endswith(suffix) and p.count('/') == 3
                ]
                if len(matches) == 1:
                    return True
        return False


# --- the base tree

def base_keys(head, declared):
    """-D arguments for a base tree from HEAD's cache: the user's keys and the build's, paths moved to the base's
    trees later; the keys DECLARED in a changed configure file stay out (the base takes its own default)"""
    keys, left = {}, []
    for k, (typ, val) in sorted(head.cache.items()):
        if typ in ('INTERNAL', 'STATIC'):
            continue
        if k.startswith('CMAKE_') and k not in CMAKE_KEYS:
            continue
        if k in declared:
            left.append(k)
            continue
        keys[k] = (typ, val)
    return keys, left


def make_base(head, rng, declared):
    """the merge base's configure-only tree in HEAD's build tree (BASE_DIR), made or brought to the merge base;
    returns its Reads and what was done"""
    top = os.path.join(head.build, BASE_DIR)
    src, build = os.path.join(top, 'src'), os.path.join(top, 'build')
    keys, left = base_keys(head, declared)
    t0 = time.time()
    if os.path.isdir(src):
        if not os.path.exists(os.path.join(src, '.git')):
            raise Refused('%s is not a worktree of %s: move it aside' % (src, head.src))
        dirty = run(['git', '-C', src, 'status', '--porcelain', '--untracked-files=no']).split('\n')
        dirty = [d for d in dirty if d.strip()]
        if dirty:
            raise Refused('%s, the base tree this script keeps, has changes of its own (%s): move it aside'
                          % (src, ' '.join(d[3:] for d in dirty[:4])))
        if run(['git', '-C', src, 'rev-parse', 'HEAD']).strip() != rng.base:
            run(['git', '-C', src, 'checkout', '-q', '--detach', rng.base])
    else:
        os.makedirs(top, exist_ok=True)
        run(['git', '-C', head.src, 'worktree', 'add', '-q', '--detach', src, rng.base])
    src_r, build_r = os.path.realpath(src), os.path.realpath(build)
    args = []
    for k, (typ, val) in keys.items():
        val = head.tree.norm(val).replace('$B', build_r.replace('\\', '/')).replace('$S', src_r.replace('\\', '/'))
        # a key given on the command line and never declared has no type of its own
        args.append('-D%s=%s' % (k, val) if typ == 'UNINITIALIZED' else '-D%s:%s=%s' % (k, typ, val))
    key = hashlib.sha256(('\n'.join([rng.base] + args)).encode()).hexdigest()
    stamp = os.path.join(build, 'affected-base.key')
    fresh = not (os.path.isfile(stamp) and open(stamp).read().strip() == key)
    if not fresh:
        fresh = Reads(build).stale() is not None
    if fresh:
        gen = head.cache.get('CMAKE_GENERATOR', ('', 'Ninja'))[1]
        cmake = head.cache.get('CMAKE_COMMAND', ('', 'cmake'))[1]
        env = dict(os.environ, GIT_TERMINAL_PROMPT='0')
        if os.path.isfile(stamp):
            os.remove(stamp)
        run([cmake, '--fresh', '-S', src, '-B', build, '-G', gen] + args, env=env)
        with open(stamp, 'w') as f:
            f.write(key + '\n')
    what = '%s in %s (%.0f s)' % ('configured' if fresh else 'reused, already at the merge base', build_r,
                                 time.time() - t0)
    return Reads(build).load(), what, left


def compare(head, base):
    """the tests a configure change reaches: test -> why; and the tests it removed. A test with no command in one tree
    (in neither ctest's list nor CTestTestfile.cmake) has nothing to compare: it is reached only by the files it
    reads"""
    out = {}
    for n, h in head.tests.items():
        b = base.tests.get(n)
        if b is None:
            out[n] = 'new'
        elif not h['argv'] or not b['argv']:
            continue
        elif h['argv'] != b['argv']:
            out[n] = 'its command line changed'
        elif h['files'] != b['files'] or h['prefixes'] != b['prefixes']:
            more = sorted((h['files'] - b['files']) | (h['prefixes'] - b['prefixes']))
            less = sorted((b['files'] - h['files']) | (b['prefixes'] - h['prefixes']))
            out[n] = 'what it reads changed (%s)' % ', '.join(['+' + x for x in more[:3]] + ['-' + x for x in less[:3]])
        elif h['written'] != b['written']:
            keys = set(h['written']) | set(b['written'])
            moved = sorted(k for k in keys if h['written'].get(k) != b['written'].get(k))
            out[n] = 'a file the configure step writes for it changed (%s)' % ', '.join(moved[:3])
    return out, sorted(set(base.tests) - set(head.tests))


# --- a file nothing reads: the tests other configurations register for its folder

_registrations = {}


def registrations(src):
    """every add_test() of the source tree's cmake files, whatever the configuration: (file, line, arguments, the
    enclosing if() conditions)"""
    if src not in _registrations:
        out = []
        for root, dirs, files in os.walk(src):
            dirs[:] = sorted(d for d in dirs if not d.startswith('.') and d != BASE_DIR)
            for f in sorted(files):
                if f.endswith('.cmake') or f == 'CMakeLists.txt':
                    fp = os.path.join(root, f)
                    for name, line, args, conds in cmake_commands(open(fp, encoding='utf-8', errors='replace').read()):
                        if name == 'add_test':
                            out.append((fp, line, args, conds))
        _registrations[src] = out
    return _registrations[src]


def other_configurations(tree, path):
    """for a changed file of a folder that builds a target (tools/<x>/): the tests registered for that target
    in another configuration (a registration this tree's tests did not come from), as [(name or file:line,
    condition)]"""
    src = tree.src
    parts = path.split('/')
    if len(parts) < 3 or parts[0] != 'tools':
        return []
    folder = os.path.join(src, parts[0], parts[1])
    targets = set()
    lists = os.path.join(folder, 'CMakeLists.txt')
    if os.path.isfile(lists):
        for name, _, args, _ in cmake_commands(open(lists, encoding='utf-8', errors='replace').read()):
            if name == 'add_executable' and args:
                targets.add(unquote(args[0]))
    targets.add(parts[1])
    pat = re.compile(r'TARGET_FILE:(%s)>|\bTARGET\s+(%s)\b' % ('|'.join(map(re.escape, targets)),
                                                                '|'.join(map(re.escape, targets))))
    found = []
    for fp, line, args, conds in registrations(src):
        if (os.path.normcase(os.path.realpath(fp)), line) in tree.sites:
            continue
        if pat.search(' '.join(args)) or any(pat.search(c) for c in conds):
            tname = unquote(args[1]) if len(args) > 1 and args[0] == 'NAME' else ''
            if not tname or '${' in tname:
                tname = '%s:%d' % (os.path.relpath(fp, src).replace('\\', '/'), line)
            found.append((tname, ' and '.join('if(%s)' % c for c in conds) or 'no condition'))
    return found


# --- Lisp definition-level reach

_LISP_PURE_OPS = frozenset({
    'QUOTE', 'LIST', 'LIST*', 'VECTOR', 'CONS', 'APPEND', 'VALUES',
    '+', '-', '*', '/', '1+', '1-', 'ASH', 'LOGIOR', 'LOGAND', 'LOGXOR', 'LOGNOT', 'EXPT', 'MOD', 'REM',
})
_LISP_SKIP_ROOT_OPS = frozenset({'DEFPACKAGE', 'IN-PACKAGE', 'EXPORT', 'DECLAIM', 'PROCLAIM'})
_LISP_SAFE_CONST_OPS = frozenset({'DEFCONSTANT', 'DEFPARAMETER', 'DEFVAR'})
_LISP_EW_SITUATIONS = {
    ':COMPILE-TOPLEVEL': ':COMPILE-TOPLEVEL', 'COMPILE': ':COMPILE-TOPLEVEL',
    ':LOAD-TOPLEVEL': ':LOAD-TOPLEVEL', 'LOAD': ':LOAD-TOPLEVEL',
    ':EXECUTE': ':EXECUTE', 'EVAL': ':EXECUTE',
}


class _LispParseError(Exception):
    pass


def _lisp_sym_local(tok):
    if ':' in tok:
        tok = tok.rsplit(':', 1)[-1]
    return tok.upper()


def _lisp_tokenize(text):
    tokens = []
    i, n = 0, len(text)
    delims = set('() \t\r\n";\'`,')
    while i < n:
        c = text[i]
        if c in ' \t\r\n':
            i += 1
            continue
        if c == ';':
            j = text.find('\n', i)
            i = n if j < 0 else j + 1
            continue
        if c == '(' or c == ')':
            tokens.append(c)
            i += 1
            continue
        if c in ("'", '`'):
            tokens.append(c)
            i += 1
            continue
        if c == ',':
            if i + 1 < n and text[i + 1] == '@':
                tokens.append(',@')
                i += 2
            else:
                tokens.append(',')
                i += 1
            continue
        if c == '"':
            j = i + 1
            while j < n:
                if text[j] == '\\':
                    j += 2
                elif text[j] == '"':
                    break
                else:
                    j += 1
            if j >= n:
                raise _LispParseError('unterminated string')
            tokens.append(('LIT', text[i + 1:j]))
            i = j + 1
            continue
        if c == '#':
            if i + 1 >= n:
                raise _LispParseError('trailing #')
            nx = text[i + 1]
            if nx == '|':
                depth, j = 1, i + 2
                while j < n - 1 and depth > 0:
                    if text[j] == '#' and text[j + 1] == '|':
                        depth += 1
                        j += 2
                    elif text[j] == '|' and text[j + 1] == '#':
                        depth -= 1
                        j += 2
                    else:
                        j += 1
                if depth > 0:
                    raise _LispParseError('unterminated #|')
                i = j
                continue
            if nx == '\\':
                if i + 2 >= n:
                    raise _LispParseError('trailing #\\')
                j = i + 3
                if text[i + 2].isalpha():
                    while j < n and (text[j].isalnum() or text[j] in '-_+'):
                        j += 1
                tokens.append(('LIT', text[i:j]))
                i = j
                continue
            if nx == "'":
                tokens.append("#'")
                i += 2
                continue
            if nx == ':':
                j = i + 2
                if j < n and text[j] == '|':
                    j += 1
                    while j < n and text[j] != '|':
                        if text[j] == '\\':
                            j += 2
                        else:
                            j += 1
                    if j >= n:
                        raise _LispParseError('unterminated #:|...|')
                    j += 1
                else:
                    while j < n and text[j] not in delims:
                        j += 1
                tokens.append(('LIT', '#:' + text[i + 2:j].upper()))
                i = j
                continue
            if nx == '(':
                tokens.append('#(')
                i += 2
                continue
            if nx == '.':
                tokens.append('#.')
                i += 2
                continue
            if nx in ('+', '-'):
                tokens.append('#' + nx)
                i += 2
                continue
            if nx in 'xXoObB*':
                j = i + 2
                while j < n and text[j] not in delims:
                    j += 1
                tokens.append(('LIT', text[i:j].upper()))
                i = j
                continue
            m = re.match(r'^#(\d+)[rR]([0-9A-Za-z+-]+)', text[i:])
            if m:
                tokens.append(('LIT', m.group(0).upper()))
                i += len(m.group(0))
                continue
            raise _LispParseError('unsupported dispatch #%s' % nx)
        if c == '|':
            j = i + 1
            while j < n and text[j] != '|':
                if text[j] == '\\':
                    j += 2
                else:
                    j += 1
            if j >= n:
                raise _LispParseError('unterminated |...|')
            tokens.append(('SYM', text[i + 1:j].upper()))
            i = j + 1
            continue
        j = i
        buf = []
        while j < n and text[j] not in delims:
            if text[j] == '|':
                j += 1
                while j < n and text[j] != '|':
                    if text[j] == '\\' and j + 1 < n:
                        buf.append(text[j + 1])
                        j += 2
                    else:
                        buf.append(text[j])
                        j += 1
                if j >= n:
                    raise _LispParseError('unterminated |')
                j += 1
            elif text[j] == '\\' and j + 1 < n:
                buf.append(text[j + 1])
                j += 2
            else:
                buf.append(text[j])
                j += 1
        tok = ''.join(buf)
        i = j
        if re.match(r'^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eEdDsSfFlL][+-]?\d+)?$', tok) or re.match(r'^[+-]?\d+/\d+$', tok):
            tokens.append(('LIT', tok.upper()))
        elif tok.startswith(':'):
            tokens.append(('KW', tok.upper()))
        else:
            local = _lisp_sym_local(tok)
            if local and local != '.':
                tokens.append(('SYM', local))
    return tokens


def lisp_parse(text):
    tokens = _lisp_tokenize(text)
    pos = [0]
    n = len(tokens)

    def parse_one():
        if pos[0] >= n:
            raise _LispParseError('unexpected EOF')
        t = tokens[pos[0]]
        pos[0] += 1
        if t == '(':
            items = []
            while pos[0] < n and tokens[pos[0]] != ')':
                items.append(parse_one())
            if pos[0] >= n:
                raise _LispParseError('unclosed (')
            pos[0] += 1
            return items
        if t == '#(':
            items = []
            while pos[0] < n and tokens[pos[0]] != ')':
                items.append(parse_one())
            if pos[0] >= n:
                raise _LispParseError('unclosed #(')
            pos[0] += 1
            return ('#(', tuple(items))
        if t == ')':
            raise _LispParseError('unexpected )')
        if t in ("'", "#'"):
            return ('Q', parse_one())
        if t in ('`', ',', ',@'):
            return (t, parse_one())
        if t == '#.':
            return ('#.', parse_one())
        if t in ('#+', '#-'):
            return (t, parse_one(), parse_one())
        return t

    forms = []
    while pos[0] < n:
        forms.append(parse_one())
    return forms


def _lisp_has_read_eval(form):
    if isinstance(form, list):
        return any(_lisp_has_read_eval(x) for x in form)
    if isinstance(form, tuple):
        if form[0] == '#.':
            return True
        if form[0] in ('Q', '`', ',', ',@', '#+', '#-'):
            return any(_lisp_has_read_eval(x) for x in form[1:])
        if form[0] == '#(':
            return any(_lisp_has_read_eval(x) for x in form[1])
    return False


def _lisp_is_pure_const(form):
    if isinstance(form, tuple):
        if form[0] in ('LIT', 'KW', 'SYM'):
            return True
        if form[0] == 'Q':
            return not _lisp_has_read_eval(form[1])
        if form[0] == '#(':
            return all(_lisp_is_pure_const(x) for x in form[1])
        return False
    if isinstance(form, list):
        if not form or not isinstance(form[0], tuple) or form[0][0] != 'SYM':
            return False
        if form[0][1] not in _LISP_PURE_OPS:
            return False
        return all(_lisp_is_pure_const(x) for x in form[1:])
    return False


def _lisp_collect_syms(form, out):
    if isinstance(form, list):
        for x in form:
            _lisp_collect_syms(x, out)
    elif isinstance(form, tuple):
        tag = form[0]
        if tag == 'SYM':
            out.add(form[1])
        elif tag in ('Q', '`', ',', ',@', '#.', '#+', '#-'):
            for x in form[1:]:
                _lisp_collect_syms(x, out)
        elif tag == '#(':
            for x in form[1]:
                _lisp_collect_syms(x, out)


def _lisp_unwrap_top(forms, sit_ctx=()):
    """Yield (sit_ctx, form) flattening top-level PROGN and load/execute EVAL-WHEN wrappers."""
    for f in forms:
        if isinstance(f, list) and f and isinstance(f[0], tuple) and f[0][0] == 'SYM':
            op = f[0][1]
            if op == 'PROGN':
                yield from _lisp_unwrap_top(f[1:], sit_ctx)
                continue
            if op == 'EVAL-WHEN' and len(f) >= 2 and isinstance(f[1], list):
                if all(isinstance(s, tuple) and s[0] in ('KW', 'SYM') and s[1] in _LISP_EW_SITUATIONS
                       for s in f[1]):
                    sits = frozenset(_LISP_EW_SITUATIONS[s[1]] for s in f[1])
                    if ':LOAD-TOPLEVEL' in sits or ':EXECUTE' in sits:
                        yield from _lisp_unwrap_top(f[2:], sit_ctx + (tuple(sorted(sits)),))
                        continue
        yield (sit_ctx, f)


def _lisp_def_name(f, allow_macro=False):
    """Return ('def'|'const', symbol_name) for a sound definition/constant form, or None for whole-file/root."""
    if _lisp_has_read_eval(f):
        return None
    if not isinstance(f, list) or len(f) < 2:
        return None
    head, name = f[0], f[1]
    if not (isinstance(head, tuple) and head[0] == 'SYM' and isinstance(name, tuple) and name[0] == 'SYM'):
        return None
    op = head[1]
    if op == 'DEFUN':
        if len(f) < 3 or not isinstance(f[2], list):
            return None
        return ('def', name[1])
    if op in ('DEFGENERIC', 'DEFMETHOD'):
        if len(f) < 3:
            return None
        return ('def', name[1])
    if allow_macro and op == 'DEFMACRO':
        return ('def', name[1])
    if op in _LISP_SAFE_CONST_OPS:
        if len(f) > 4:
            return None
        if len(f) >= 3 and not _lisp_is_pure_const(f[2]):
            return None
        if len(f) == 4 and not (isinstance(f[3], tuple) and f[3][0] == 'LIT'):
            return None
        return ('const', name[1])
    return None


def lisp_changed_defs(old_text, new_text):
    """Return set of uppercased local symbol names for pure defun/defgeneric/defmethod or pure-const
    defvar|defparameter|defconstant changes (including inside top-level progn and load/execute eval-when),
    or None when any macro/package/struct/read-eval/eval-when-situation/unknown form changed (whole-file reach)."""
    try:
        old_items = list(_lisp_unwrap_top(lisp_parse(old_text)))
        new_items = list(_lisp_unwrap_top(lisp_parse(new_text)))
    except _LispParseError:
        return None
    from collections import Counter
    old_c = Counter((ctx, repr(f)) for ctx, f in old_items)
    new_c = Counter((ctx, repr(f)) for ctx, f in new_items)
    if old_c == new_c:
        return set()
    syms = set()
    old_ctxs, new_ctxs = {}, {}
    seen = set()
    for is_new, items in ((False, old_items), (True, new_items)):
        ctxs = new_ctxs if is_new else old_ctxs
        for ctx, f in items:
            key = (ctx, repr(f))
            if old_c[key] != new_c[key]:
                info = _lisp_def_name(f, allow_macro=False)
                if info is None:
                    return None
                sname = info[1]
                ctxs.setdefault(sname, set()).add(ctx)
                if key not in seen:
                    seen.add(key)
                    syms.add(sname)
    for sname in syms:
        if sname in old_ctxs and sname in new_ctxs and old_ctxs[sname] != new_ctxs[sname]:
            return None
    return syms


class LispIndex:
    """Lazy per-file Lisp symbol dependency graph for transitive reachability from top-level roots."""
    def __init__(self, src):
        self.src = src
        self._cache = {}

    def _file_graph(self, rel):
        if rel in self._cache:
            return self._cache[rel]
        p = os.path.join(self.src, rel)
        try:
            text = open(p, encoding='utf-8', errors='replace').read()
            forms = lisp_parse(text)
        except (OSError, _LispParseError):
            self._cache[rel] = None
            return None
        roots = set()
        defs = {}
        for _, f in _lisp_unwrap_top(forms):
            if isinstance(f, list) and f and isinstance(f[0], tuple) and f[0][0] == 'SYM':
                if f[0][1] in _LISP_SKIP_ROOT_OPS:
                    continue
                info = _lisp_def_name(f, allow_macro=True)
                if info is not None:
                    refs = defs.setdefault(info[1], set())
                    for item in f[2:]:
                        _lisp_collect_syms(item, refs)
                    continue
            _lisp_collect_syms(f, roots)
        rev = {}
        for caller, targets in defs.items():
            for tgt in targets:
                rev.setdefault(tgt, set()).add(caller)
        self._cache[rel] = (roots, defs, rev)
        return self._cache[rel]

    def reaches(self, lisp_inputs, changed_syms):
        if not changed_syms:
            return False
        graphs = []
        roots = set()
        for rel in lisp_inputs:
            g = self._file_graph(rel)
            if g is None:
                return True
            graphs.append(g)
            roots |= g[0]
        if roots & changed_syms:
            return True
        seen = set(changed_syms)
        work = list(changed_syms)
        while work:
            cur = work.pop()
            for _, _, f_rev in graphs:
                for caller in f_rev.get(cur, ()):
                    if caller in roots:
                        return True
                    if caller not in seen:
                        seen.add(caller)
                        work.append(caller)
        return False


# --- the answer

def ctest_regex(names):
    return '^(' + '|'.join(re.sub(r'([.+*?\[\]()|^$\\])', r'\\\1', n) for n in names) + ')$'


def main(argv):
    ap = argparse.ArgumentParser(prog='affected-tests.py', description=__doc__.splitlines()[0],
                                 formatter_class=argparse.RawDescriptionHelpFormatter,
                                 epilog='\n'.join(__doc__.splitlines()[2:]))
    ap.add_argument('--build', required=True, help='a build tree configured from the end of RANGE')
    ap.add_argument('--base-build', help='a tree configured from the merge base (default: made in BUILD/%s when '
                                         'the range changes a file the configure step reads)' % BASE_DIR)
    ap.add_argument('--targets', action='store_true',
                    help='also print the minimal cmake --build --target list needed by the affected tests')
    ap.add_argument('range', metavar='RANGE', help='A..B, A...B, or B (against origin/main)')
    a = ap.parse_args(argv)
    try:
        return answer(a)
    except Refused as e:
        print('affected-tests.py: %s' % e, file=sys.stderr)
        return 2
    except Failed as e:
        print('affected-tests.py: %s' % e, file=sys.stderr)
        return 1


def answer(a):
    head = Reads(a.build)
    rng = Range(head.src, a.range)
    at = run(['git', '-C', head.src, 'rev-parse', 'HEAD']).strip()
    if at != rng.b:
        raise Refused('%s is configured from %s, whose HEAD is %s; the range ends at %s (%s): configure a tree of '
                      'it, or give the range that ends at %s' % (a.build, head.src, at[:12], rng.b[:12], rng.b_name,
                                                                 at[:12]))
    configure, _ = head.configure_inputs()
    why = head.stale()
    if why:
        raise Refused('%s needs its configure step again (%s): run cmake on it first' % (a.build, why))
    head.load()
    names = sorted(head.tests)
    reach = {n: [] for n in names}  # test -> [changed files it reads]
    cfgwhy = {}  # test -> why the configure step's change reaches it
    notes, unread, comments, def_pruned = [], [], [], []
    cfg_changed, declared = [], set()
    lisp_idx = LispIndex(head.src)
    for st, path in rng.changes:
        is_cfg = path in configure or (st == 'D' and (path.endswith('.cmake') or path.endswith('CMakeLists.txt')))
        changed_syms = None
        if is_cfg:
            old, new = rng.text(rng.base, path), rng.text(rng.b, path)
            # only CMake's own language has comments this script knows: a template, a Lisp file or JSON the
            # configure step copies or reads changes whatever changed in it
            cmake_lang = path.endswith('.cmake') or os.path.basename(path) == 'CMakeLists.txt'
            if cmake_lang and code_of(old) == code_of(new):
                comments.append(path)
                continue
            cfg_changed.append(path)
            if cmake_lang:
                declared |= cache_keys_declared(old) | cache_keys_declared(new)
        elif st == 'M' and path.endswith('.lisp') and path not in head.ctil_inputs:
            old, new = rng.text(rng.base, path), rng.text(rng.b, path)
            changed_syms = lisp_changed_defs(old, new)
        hit = broad = False
        pruned_count = 0
        for n in names:
            r = head.tests[n]
            if hits(path, r):
                if (changed_syms is not None and path in r['files'] and not r['whole']
                        and not r['uses_read_mode'] and r['is_lisp_runner']
                        and path in r['lisp_inputs']
                        and not lisp_idx.reaches(r['lisp_inputs'], changed_syms)):
                    pruned_count += 1
                    continue
                via = '' if hits(path, r['own']) else ' (through fixture %s)' % ', '.join(r['requires'])
                reach[n].append(path + via)
                if hits(path, r, whole=False):
                    hit = True
                else:
                    broad = True
        if pruned_count:
            def_pruned.append((path, sorted(changed_syms), pruned_count))
        if not hit and not is_cfg:
            unread.append((st, path, broad))
    removed, base_note = [], None
    if cfg_changed:
        machine = head.cache.get('XSPE_MACHINE', ('', ''))[1]
        if a.base_build:
            base = Reads(a.base_build).load()
            bat = run(['git', '-C', base.src, 'rev-parse', 'HEAD']).strip()
            base_note = 'given, %s, its source at %s%s' % (base.build, bat[:12], '' if bat == rng.base else
                                                         ' (the merge base is %s: what main changed between them '
                                                         'counts too)' % rng.base[:12])
            left = []
        elif machine and not rng.has_machine(rng.base, machine):
            base, left = None, []
            base_note = ('not configured: XSPE_MACHINE=%s has no src/sys/%s/machine.cmake at the merge base %s '
                         '(every test is new)' % (machine, machine, rng.base[:12]))
        else:
            base, base_note, left = make_base(head, rng, declared)
        if base is None:
            moved, removed = {n: 'new' for n in names}, []
        else:
            for k in left:
                bv, hv = base.cache.get(k, ('', None))[1], head.cache.get(k, ('', None))[1]
                # a path into each tree's own source or build folder is the same value
                if (bv is None) != (hv is None) or (bv is not None and base.tree.norm(bv) != head.tree.norm(hv)):
                    notes.append('%s is %s in the tree and %s in the base tree, which takes its own default (the range '
                                 'changes a file that declares it): the tests that differ by it count'
                                 % (k, hv, bv if bv is not None else 'not set'))
            moved, removed = compare(head, base)
        for n, why in moved.items():
            cfgwhy[n] = 'the configure step (%s): %s' % (', '.join(cfg_changed[:3]) +
                                                          (' ...' if len(cfg_changed) > 3 else ''), why)
    hit = [n for n in names if (reach[n] or n in cfgwhy) and not head.tests[n]['disabled']]
    disabled = [n for n in names if (reach[n] or n in cfgwhy) and head.tests[n]['disabled']]
    print('affected-tests: %s, %d file(s) changed since the merge base %s; %s, %d tests'
          % (a.range, len(rng.changes), rng.base[:12], head.build, len(names)))
    if hit:
        print("ctest --test-dir %s -R '%s'" % (head.build, ctest_regex(hit)))
    if a.targets:
        outs = set()
        for n in hit:
            outs |= head.tests[n]['built_outs']
        targets = head.resolve_targets(outs) if outs else []
        if targets:
            print('cmake --build %s --target %s' % (head.build, ' '.join(targets)))
            print('targets: %s' % ' '.join(targets))
        else:
            print('targets: none')
    for n in hit + disabled:
        why = []
        if cfgwhy.get(n):
            why.append(cfgwhy[n])
        files = reach[n]
        if head.tests[n]['whole'] and files:
            why.append('every changed file (it reads the whole source tree: %s)' % head.tests[n]['whole'][0])
        elif files:
            why.append(', '.join(files[:3]) + (' +%d more' % (len(files) - 3) if len(files) > 3 else ''))
        line = '%s: %s' % (n, '; '.join(why))
        if n in disabled:
            print('disabled, not run: ' + line)
        else:
            print('  ' + line)
    print('reached: %d of %d tests; %d reach none of the changed files'
          % (len(hit), len(names), len(names) - len(hit) - len(disabled)))
    for path, syms, count in def_pruned:
        shown = ', '.join(syms[:6]) + (' +%d more' % (len(syms) - 6) if len(syms) > 6 else '') if syms else 'comments only'
        print('definition-level reach (%s: %s): pruned %d test(s)' % (path, shown, count))
    if cfg_changed:
        print('configure: %s changed; base tree %s' % (', '.join(cfg_changed), base_note))
    if removed:
        print('removed by the range: %s' % ', '.join(removed))
    if comments:
        print('comments only: %s (what CMake runs of it is the merge base\'s: no test)' % ', '.join(comments))
    unbuilt = set()
    for n in names:
        unbuilt |= head.tests[n]['unbuilt']
    wholes = [n for n in names if head.tests[n]['whole']]
    for st, path, broad in unread:
        others = other_configurations(head, path)
        if broad:
            why = 'no other test of this tree reads it'
        elif st == 'D':
            why = 'deleted; no test of this tree read it'
        else:
            why = 'no test of this tree reads it'
        if others:
            regen = any('XSPE_REGEN' in c for _, c in others)
            named = ', '.join('%s (under %s)' % o for o in others[:6]) + (' ...' if len(others) > 6 else '')
            why += '; %s: %s' % ('XSPE_REGEN=ON runs the regen' if regen else 'another configuration runs it', named)
        else:
            why += ', nor its configure step'
            if HEADER.search(path) and unbuilt:
                why += (' (%d objects of the tests\' inputs have no header list yet: build the tree, then run this '
                        'again)' % len(unbuilt))
        print('%s: %s: %s' % ('read only by the %d tests that read the whole tree' % len(wholes) if broad
                              else 'not reached', path, why))
    for n in notes:
        print('note: %s' % n)
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
